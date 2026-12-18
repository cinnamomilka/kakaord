#import "KAWebSocket.h"
#import <CFNetwork/CFNetwork.h>
#import <Security/Security.h>
#import <CommonCrypto/CommonDigest.h>
#include <stdlib.h>
#include <string.h>

NSString * const KAWebSocketErrorDomain = @"KAWebSocketErrorDomain";

static const NSUInteger KAWSMaxMessageSize = 16 * 1024 * 1024;
static const NSUInteger KAWSMaxHandshakeSize = 16384;
static const NSTimeInterval KAWSHandshakeTimeout = 15.0;
static const NSTimeInterval KAWSCloseTimeout = 3.0;

typedef NS_ENUM(NSInteger, KAWSState) {
    KAWSStateIdle = 0,
    KAWSStateConnecting = 1,
    KAWSStateOpen = 2,
    KAWSStateClosing = 3,
    KAWSStateClosed = 4
};

typedef NS_ENUM(NSInteger, KAWSProtocolCloseCode) {
    KAWSCloseNormal = 1000,
    KAWSCloseGoingAway = 1001,
    KAWSCloseProtocolError = 1002,
    KAWSCloseUnsupportedData = 1003,
    KAWSCloseInvalidPayload = 1007,
    KAWSCloseMessageTooBig = 1009
};

static NSString *KAWSTrim(NSString *value)
{
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSError *KAWSError(NSInteger code, NSString *message, NSError *underlying)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    [info setObject:(message ?: @"WebSocket error") forKey:NSLocalizedDescriptionKey];
    if (underlying) [info setObject:underlying forKey:NSUnderlyingErrorKey];
    return [NSError errorWithDomain:KAWebSocketErrorDomain code:code userInfo:info];
}

static BOOL KAWSSecureRandomBytes(uint8_t *buffer, size_t length)
{
    int result = SecRandomCopyBytes(kSecRandomDefault, length, buffer);
    return result == errSecSuccess;
}

static BOOL KAWSTokenListContains(NSString *headerValue, NSString *token)
{
    if (![headerValue isKindOfClass:[NSString class]]) return NO;
    NSArray *parts = [headerValue componentsSeparatedByString:@","];
    for (NSString *part in parts) {
        if ([KAWSTrim(part) caseInsensitiveCompare:token] == NSOrderedSame) return YES;
    }
    return NO;
}

static NSString *KAWSBase64Encode(const uint8_t *bytes, NSUInteger length)
{
    static const char table[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    NSMutableString *out = [NSMutableString stringWithCapacity:((length + 2) / 3) * 4];
    for (NSUInteger i = 0; i < length; i += 3) {
        uint32_t value = ((uint32_t)bytes[i]) << 16;
        BOOL hasSecond = (i + 1 < length);
        BOOL hasThird = (i + 2 < length);
        if (hasSecond) value |= ((uint32_t)bytes[i + 1]) << 8;
        if (hasThird) value |= (uint32_t)bytes[i + 2];
        [out appendFormat:@"%c", table[(value >> 18) & 0x3F]];
        [out appendFormat:@"%c", table[(value >> 12) & 0x3F]];
        [out appendFormat:@"%c", hasSecond ? table[(value >> 6) & 0x3F] : '='];
        [out appendFormat:@"%c", hasThird ? table[value & 0x3F] : '='];
    }
    return out;
}

static NSString *KAWSWebSocketAcceptForKey(NSString *key)
{
    NSString *input = [key stringByAppendingString:@"258EAFA5-E914-47DA-95CA-C5AB0DC85B11"];
    NSData *data = [input dataUsingEncoding:NSASCIIStringEncoding];
    unsigned char digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(data.bytes, (CC_LONG)data.length, digest);
    return KAWSBase64Encode(digest, CC_SHA1_DIGEST_LENGTH);
}

static BOOL KAWSValidReceivedCloseCode(uint16_t code)
{
    if (code == 1000 || code == 1001 || code == 1002 || code == 1003) return YES;
    if (code >= 1007 && code <= 1014) return YES;
    if (code >= 3000 && code <= 4999) return YES;
    return NO;
}

static BOOL KAWSValidSendCloseCode(NSInteger code)
{
    if (code == 1000 || code == 1001 || code == 1002 || code == 1003) return YES;
    if (code >= 1007 && code <= 1014) return YES;
    if (code >= 3000 && code <= 4999) return YES;
    return NO;
}

@interface KAWebSocket () <NSStreamDelegate>
@end

@implementation KAWebSocket {
    NSURL *_url;
    NSString *_host;
    NSInteger _port;
    BOOL _secure;
    NSString *_requestTarget;
    NSString *_hostHeader;

    KAWSState _state;
    NSMutableArray *_outgoingTexts;
    BOOL _closeRequested;
    NSInteger _requestedCloseCode;
    NSString *_requestedCloseReason;
    CFRunLoopRef _workerRunLoop;
    NSThread *_workerThread;

    NSInputStream *_inputStream;
    NSOutputStream *_outputStream;
    NSMutableData *_readBuffer;
    NSUInteger _readOffset;
    NSMutableData *_writeBuffer;
    NSUInteger _writeOffset;
    BOOL _handshakeComplete;
    NSString *_expectedAccept;
    NSDate *_handshakeStart;
    NSMutableData *_fragmentData;
    BOOL _fragmented;
    uint8_t _fragmentOpcode;
    BOOL _closeFrameSent;
    NSDate *_closeSentTime;
    NSInteger _sentCloseCode;
    NSString *_sentCloseReason;
    BOOL _peerCloseReceived;
    NSInteger _peerCloseCode;
    NSString *_peerCloseReason;
    NSError *_pendingError;
    BOOL _terminalNotified;
    BOOL _loopFinished;
}

- (instancetype)initWithURL:(NSURL *)url
{
    self = [super init];
    if (self) {
        _url = [url copy];
        _state = KAWSStateIdle;
        _outgoingTexts = [[NSMutableArray alloc] init];
        _port = 0;
    }
    return self;
}

- (void)dealloc
{
    if (_workerRunLoop) {
        CFRelease(_workerRunLoop);
        _workerRunLoop = NULL;
    }
}

- (BOOL)isOpen
{
    @synchronized (self) {
        return _state == KAWSStateOpen;
    }
}

- (void)wakeWorker
{
    CFRunLoopRef runLoop = NULL;
    @synchronized (self) {
        if (_workerRunLoop) {
            runLoop = _workerRunLoop;
            CFRetain(runLoop);
        }
    }
    if (runLoop) {
        CFRunLoopWakeUp(runLoop);
        CFRelease(runLoop);
    }
}

- (void)connect
{
    NSThread *thread = nil;
    @synchronized (self) {
        if (_state != KAWSStateIdle) return;
        _state = KAWSStateConnecting;
        thread = [[NSThread alloc] initWithTarget:self selector:@selector(threadMain:) object:nil];
        [thread setName:@"KAWebSocket"];
        _workerThread = thread;
    }
    [thread start];
}

- (void)sendText:(NSString *)text
{
    if (![text isKindOfClass:[NSString class]]) return;
    BOOL queued = NO;
    @synchronized (self) {
        if (_state == KAWSStateOpen || _state == KAWSStateConnecting) {
            [_outgoingTexts addObject:[text copy]];
            queued = YES;
        }
    }
    if (queued) [self wakeWorker];
}

- (void)closeWithCode:(NSInteger)code reason:(NSString *)reason
{
    if (code <= 0) code = KAWSCloseNormal;
    NSString *cleanReason = [reason isKindOfClass:[NSString class]] ? [reason copy] : @"";
    BOOL notifyImmediately = NO;
    @synchronized (self) {
        if (_state == KAWSStateClosed || _state == KAWSStateClosing) return;
        _requestedCloseCode = code;
        _requestedCloseReason = cleanReason;
        if (_state == KAWSStateIdle) {
            _state = KAWSStateClosed;
            notifyImmediately = YES;
        } else {
            _state = KAWSStateClosing;
            _closeRequested = YES;
        }
    }
    if (notifyImmediately) {
        [self notifyDidCloseCode:code reason:cleanReason];
    } else {
        [self wakeWorker];
    }
}

#pragma mark - Delegate notifications

- (void)notifyDidOpen
{
    dispatch_async(dispatch_get_main_queue(), ^{
        id<KAWebSocketDelegate> delegate = self.delegate;
        if (delegate && [delegate respondsToSelector:@selector(webSocketDidOpen:)]) {
            [delegate webSocketDidOpen:self];
        }
    });
}

- (void)notifyText:(NSString *)text
{
    NSString *copy = [text copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        id<KAWebSocketDelegate> delegate = self.delegate;
        if (delegate && [delegate respondsToSelector:@selector(webSocket:didReceiveText:)]) {
            [delegate webSocket:self didReceiveText:copy];
        }
    });
}

- (void)notifyDidCloseCode:(NSInteger)code reason:(NSString *)reason
{
    NSString *copy = [reason isKindOfClass:[NSString class]] ? [reason copy] : @"";
    dispatch_async(dispatch_get_main_queue(), ^{
        id<KAWebSocketDelegate> delegate = self.delegate;
        if (delegate && [delegate respondsToSelector:@selector(webSocket:didCloseWithCode:reason:)]) {
            [delegate webSocket:self didCloseWithCode:code reason:copy];
        }
    });
}

- (void)notifyDidFailWithError:(NSError *)error
{
    NSError *copy = [error copy];
    dispatch_async(dispatch_get_main_queue(), ^{
        id<KAWebSocketDelegate> delegate = self.delegate;
        if (delegate && [delegate respondsToSelector:@selector(webSocket:didFailWithError:)]) {
            [delegate webSocket:self didFailWithError:copy];
        }
    });
}

#pragma mark - Worker thread

- (void)threadMain:(id)unused
{
    @autoreleasepool {
        CFRunLoopRef runLoop = CFRunLoopGetCurrent();
        @synchronized (self) {
            _workerRunLoop = runLoop;
            CFRetain(_workerRunLoop);
        }
        BOOL aborted = NO;
        @synchronized (self) {
            aborted = _closeRequested;
        }
        if (!aborted) [self threadOpenStreams];

        while (!_loopFinished) {
            @autoreleasepool {
                BOOL closeReq = NO;
                @synchronized (self) { closeReq = _closeRequested; }
                if (closeReq && !_handshakeComplete) break;
                if (_pendingError) break;

                [self threadDrainOutgoingTexts];
                [self threadFlushWrites];
                if (_pendingError) break;

                if (!_handshakeComplete) {
                    [self threadProcessHandshake];
                    if (_pendingError) break;
                    if (!_handshakeComplete && _handshakeStart &&
                        [[NSDate date] timeIntervalSinceDate:_handshakeStart] > KAWSHandshakeTimeout) {
                        _pendingError = KAWSError(5, @"WebSocket handshake timed out", nil);
                        break;
                    }
                }

                if (_handshakeComplete && !_pendingError) {
                    [self threadProcessFrames];
                    if (_pendingError) break;
                    if (_peerCloseReceived) break;
                    [self threadFlushWrites];
                    if (!_closeFrameSent) {
                        @synchronized (self) { closeReq = _closeRequested; }
                        if (closeReq) [self threadInitiateClose];
                    }
                    if (_pendingError) break;
                    if (_closeFrameSent && !_peerCloseReceived && _closeSentTime &&
                        [[NSDate date] timeIntervalSinceDate:_closeSentTime] >= KAWSCloseTimeout) {
                        break;
                    }
                }

                if (!_loopFinished && !_peerCloseReceived && !_pendingError) {
                    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
                }
            }
        }

        [self threadCloseStreams];
        [self threadNotifyTerminal];
        @synchronized (self) {
            if (_workerRunLoop) {
                CFRelease(_workerRunLoop);
                _workerRunLoop = NULL;
            }
            _state = KAWSStateClosed;
            _workerThread = nil;
        }
    }
}

- (void)threadNotifyTerminal
{
    if (_terminalNotified) return;
    _terminalNotified = YES;
    if (_pendingError) {
        [self notifyDidFailWithError:_pendingError];
        return;
    }
    if (_peerCloseReceived) {
        [self notifyDidCloseCode:_peerCloseCode reason:_peerCloseReason ?: @""];
        return;
    }
    NSInteger code = _sentCloseCode;
    NSString *reason = _sentCloseReason ?: @"";
    @synchronized (self) {
        if (code <= 0) code = _requestedCloseCode;
        if ([reason length] == 0 && _requestedCloseReason) reason = [_requestedCloseReason copy];
    }
    if (code <= 0) code = KAWSCloseNormal;
    [self notifyDidCloseCode:code reason:reason];
}

- (void)threadOpenStreams
{
    NSString *scheme = [[_url scheme] lowercaseString];
    if ([scheme isEqualToString:@"wss"]) {
        _secure = YES;
        _port = 443;
    } else if ([scheme isEqualToString:@"ws"]) {
        _secure = NO;
        _port = 80;
    } else {
        _pendingError = KAWSError(1, @"Unsupported WebSocket URL scheme", nil);
        return;
    }
    NSString *host = [_url host];
    if (![host isKindOfClass:[NSString class]] || [host length] == 0) {
        _pendingError = KAWSError(1, @"WebSocket URL has no host", nil);
        return;
    }
    _host = [host copy];
    NSNumber *portNumber = [_url port];
    if (portNumber) {
        NSInteger port = [portNumber integerValue];
        if (port <= 0 || port > 65535) {
            _pendingError = KAWSError(1, @"WebSocket URL has an invalid port", nil);
            return;
        }
        _port = port;
    }
    NSString *path = [_url path];
    if (![path isKindOfClass:[NSString class]] || [path length] == 0) path = @"/";
    NSString *query = [_url query];
    _requestTarget = ([query isKindOfClass:[NSString class]] && [query length] > 0)
        ? [NSString stringWithFormat:@"%@?%@", path, query]
        : [path copy];
    NSString *displayHost = [_host rangeOfString:@":"].location != NSNotFound
        ? [NSString stringWithFormat:@"[%@]", _host] : _host;
    BOOL defaultPort = (_secure && _port == 443) || (!_secure && _port == 80);
    _hostHeader = defaultPort ? [displayHost copy] : [NSString stringWithFormat:@"%@:%ld", displayHost, (long)_port];

    uint8_t keyBytes[16];
    if (!KAWSSecureRandomBytes(keyBytes, sizeof(keyBytes))) {
        _pendingError = KAWSError(2, @"Could not generate WebSocket handshake key", nil);
        return;
    }
    NSString *key = KAWSBase64Encode(keyBytes, sizeof(keyBytes));
    _expectedAccept = KAWSWebSocketAcceptForKey(key);

    NSHost *nsHost = [NSHost hostWithName:_host];
    if (!nsHost) {
        _pendingError = KAWSError(3, @"Could not resolve WebSocket host", nil);
        return;
    }
    NSInputStream *input = nil;
    NSOutputStream *output = nil;
    [NSStream getStreamsToHost:nsHost port:_port inputStream:&input outputStream:&output];
    if (!input || !output) {
        _pendingError = KAWSError(3, @"Could not create WebSocket streams", nil);
        return;
    }
    _inputStream = input;
    _outputStream = output;

    if (_secure) {
        NSDictionary *settings = @{
            (id)kCFStreamSSLLevel: (id)kCFStreamSocketSecurityLevelNegotiatedSSL,
            (id)kCFStreamSSLPeerName: _host
        };
        Boolean inputOK = CFReadStreamSetProperty((__bridge CFReadStreamRef)input,
                                                  kCFStreamPropertySSLSettings,
                                                  (__bridge CFDictionaryRef)settings);
        Boolean outputOK = CFWriteStreamSetProperty((__bridge CFWriteStreamRef)output,
                                                    kCFStreamPropertySSLSettings,
                                                    (__bridge CFDictionaryRef)settings);
        if (!inputOK || !outputOK) {
            _pendingError = KAWSError(3, @"Could not configure TLS for WebSocket", nil);
            return;
        }
    }

    input.delegate = self;
    output.delegate = self;
    [input scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [output scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [input open];
    [output open];

    NSString *request = [NSString stringWithFormat:
        @"GET %@ HTTP/1.1\r\n"
         "Host: %@\r\n"
         "Upgrade: websocket\r\n"
         "Connection: Upgrade\r\n"
         "Sec-WebSocket-Key: %@\r\n"
         "Sec-WebSocket-Version: 13\r\n\r\n",
        _requestTarget, _hostHeader, key];
    NSData *requestData = [request dataUsingEncoding:NSASCIIStringEncoding];
    if (!requestData) {
        _pendingError = KAWSError(4, @"Could not encode WebSocket handshake", nil);
        return;
    }
    [self threadAppendWriteData:requestData];
    _handshakeStart = [NSDate date];
}

- (void)threadCloseStreams
{
    if (_inputStream) {
        _inputStream.delegate = nil;
        [_inputStream removeFromRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        [_inputStream close];
        _inputStream = nil;
    }
    if (_outputStream) {
        _outputStream.delegate = nil;
        [_outputStream removeFromRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        [_outputStream close];
        _outputStream = nil;
    }
}

- (void)threadAppendWriteData:(NSData *)data
{
    if (!data || data.length == 0) return;
    if (!_writeBuffer) _writeBuffer = [[NSMutableData alloc] init];
    [_writeBuffer appendData:data];
}

- (void)threadFlushWrites
{
    if (!_outputStream || !_writeBuffer) return;
    if (_writeOffset > _writeBuffer.length) {
        _writeOffset = 0;
        [_writeBuffer setLength:0];
        return;
    }
    while (_writeOffset < _writeBuffer.length) {
        if (![_outputStream hasSpaceAvailable]) break;
        const uint8_t *bytes = (const uint8_t *)_writeBuffer.bytes + _writeOffset;
        NSUInteger remaining = _writeBuffer.length - _writeOffset;
        NSInteger written = [_outputStream write:bytes maxLength:remaining];
        if (written > 0) {
            _writeOffset += (NSUInteger)written;
        } else if (written == 0) {
            break;
        } else {
            if (!_pendingError && !_closeRequested && !_closeFrameSent) {
                NSError *streamError = [_outputStream streamError];
                _pendingError = KAWSError(3, @"WebSocket write failed", streamError);
            }
            break;
        }
    }
    if (_writeOffset >= _writeBuffer.length) {
        _writeOffset = 0;
        [_writeBuffer setLength:0];
    }
}

- (void)threadDrainOutgoingTexts
{
    if (!_handshakeComplete || _state == KAWSStateClosing || _state == KAWSStateClosed) return;
    NSArray *texts = nil;
    @synchronized (self) {
        if (_state == KAWSStateClosing || _state == KAWSStateClosed) return;
        if ([_outgoingTexts count] > 0) {
            texts = [NSArray arrayWithArray:_outgoingTexts];
            [_outgoingTexts removeAllObjects];
        }
    }
    for (NSString *text in texts) {
        NSData *payload = [text dataUsingEncoding:NSUTF8StringEncoding];
        if (!payload) continue;
        if (payload.length > KAWSMaxMessageSize) {
            [self threadFailWithError:KAWSError(7, @"Outgoing WebSocket message is too large", nil)
                         sendCloseCode:KAWSCloseMessageTooBig
                                reason:@"Message too big"];
            return;
        }
        NSData *frame = [self threadFrameWithOpcode:0x1 payload:payload];
        [self threadAppendWriteData:frame];
    }
}

- (NSData *)threadFrameWithOpcode:(uint8_t)opcode payload:(NSData *)payload
{
    NSUInteger payloadLength = payload ? payload.length : 0;
    NSMutableData *frame = [NSMutableData dataWithCapacity:payloadLength + 14];
    uint8_t firstByte = (uint8_t)(0x80 | (opcode & 0x0F));
    [frame appendBytes:&firstByte length:1];
    if (payloadLength <= 125) {
        uint8_t lengthByte = (uint8_t)(0x80 | (payloadLength & 0x7F));
        [frame appendBytes:&lengthByte length:1];
    } else if (payloadLength <= 0xFFFF) {
        uint8_t lengthBytes[3];
        lengthBytes[0] = 0x80 | 126;
        lengthBytes[1] = (uint8_t)((payloadLength >> 8) & 0xFF);
        lengthBytes[2] = (uint8_t)(payloadLength & 0xFF);
        [frame appendBytes:lengthBytes length:3];
    } else {
        uint8_t lengthBytes[9];
        lengthBytes[0] = 0x80 | 127;
        uint64_t length64 = (uint64_t)payloadLength;
        for (int i = 0; i < 8; i++) {
            lengthBytes[1 + i] = (uint8_t)((length64 >> (56 - i * 8)) & 0xFF);
        }
        [frame appendBytes:lengthBytes length:9];
    }
    uint8_t maskKey[4];
    if (!KAWSSecureRandomBytes(maskKey, sizeof(maskKey))) {
        maskKey[0] = (uint8_t)arc4random();
        maskKey[1] = (uint8_t)arc4random();
        maskKey[2] = (uint8_t)arc4random();
        maskKey[3] = (uint8_t)arc4random();
    }
    [frame appendBytes:maskKey length:4];
    if (payloadLength > 0) {
        const uint8_t *source = (const uint8_t *)payload.bytes;
        NSMutableData *masked = [NSMutableData dataWithLength:payloadLength];
        uint8_t *destination = (uint8_t *)masked.mutableBytes;
        for (NSUInteger i = 0; i < payloadLength; i++) {
            destination[i] = (uint8_t)(source[i] ^ maskKey[i % 4]);
        }
        [frame appendData:masked];
    }
    return frame;
}

- (void)threadSendControlFrameOpcode:(uint8_t)opcode payload:(NSData *)payload
{
    NSData *frame = [self threadFrameWithOpcode:opcode payload:payload];
    [self threadAppendWriteData:frame];
}

- (NSData *)threadClosePayloadWithCode:(NSInteger)code reason:(NSString *)reason
{
    if (!KAWSValidSendCloseCode(code)) code = KAWSCloseNormal;
    NSMutableData *payload = [NSMutableData dataWithCapacity:125];
    uint8_t codeBytes[2];
    codeBytes[0] = (uint8_t)(((uint16_t)code >> 8) & 0xFF);
    codeBytes[1] = (uint8_t)((uint16_t)code & 0xFF);
    [payload appendBytes:codeBytes length:2];
    NSString *cleanReason = [reason isKindOfClass:[NSString class]] ? reason : @"";
    NSData *reasonData = [cleanReason dataUsingEncoding:NSUTF8StringEncoding];
    if (reasonData.length > 123) {
        NSString *truncated = cleanReason;
        while (truncated.length > 0 && [[truncated dataUsingEncoding:NSUTF8StringEncoding] length] > 123) {
            truncated = [truncated substringToIndex:truncated.length - 1];
        }
        reasonData = [truncated dataUsingEncoding:NSUTF8StringEncoding];
    }
    if (reasonData.length > 0) [payload appendData:reasonData];
    if (payload.length > 125) [payload setLength:125];
    return payload;
}

- (void)threadInitiateClose
{
    NSInteger code = 0;
    NSString *reason = @"";
    @synchronized (self) {
        code = _requestedCloseCode;
        reason = [_requestedCloseReason copy] ?: @"";
    }
    if (code <= 0) code = KAWSCloseNormal;
    _sentCloseCode = code;
    _sentCloseReason = [reason copy];
    NSData *payload = [self threadClosePayloadWithCode:code reason:reason];
    NSData *frame = [self threadFrameWithOpcode:0x8 payload:payload];
    [self threadAppendWriteData:frame];
    _closeFrameSent = YES;
    _closeSentTime = [NSDate date];
    [self threadFlushWrites];
}

- (void)threadFailWithError:(NSError *)error sendCloseCode:(NSInteger)closeCode reason:(NSString *)reason
{
    if (!_pendingError) _pendingError = error;
    if (closeCode > 0 && _handshakeComplete && !_closeFrameSent && _outputStream) {
        NSData *payload = [self threadClosePayloadWithCode:closeCode reason:reason];
        NSData *frame = [self threadFrameWithOpcode:0x8 payload:payload];
        [self threadAppendWriteData:frame];
        _closeFrameSent = YES;
        _closeSentTime = [NSDate date];
        [self threadFlushWrites];
    }
}

- (void)threadFailProtocolWithCode:(NSInteger)closeCode message:(NSString *)message
{
    [self threadFailWithError:KAWSError(6, message, nil) sendCloseCode:closeCode reason:message];
}

#pragma mark - Handshake

- (void)threadProcessHandshake
{
    if (_handshakeComplete || !_readBuffer || _pendingError) return;
    NSUInteger available = _readBuffer.length - _readOffset;
    if (available < 4) return;
    const uint8_t *bytes = (const uint8_t *)_readBuffer.bytes + _readOffset;
    NSUInteger headerEnd = NSNotFound;
    for (NSUInteger i = 0; i + 3 < available; i++) {
        if (bytes[i] == '\r' && bytes[i + 1] == '\n' && bytes[i + 2] == '\r' && bytes[i + 3] == '\n') {
            headerEnd = i;
            break;
        }
    }
    if (headerEnd == NSNotFound) {
        if (available > KAWSMaxHandshakeSize) {
            _pendingError = KAWSError(4, @"WebSocket handshake response headers are too large", nil);
        }
        return;
    }
    if (headerEnd > KAWSMaxHandshakeSize) {
        _pendingError = KAWSError(4, @"WebSocket handshake response headers are too large", nil);
        return;
    }
    NSData *headerData = [_readBuffer subdataWithRange:NSMakeRange(_readOffset, headerEnd)];
    NSString *headerText = [[NSString alloc] initWithData:headerData encoding:NSUTF8StringEncoding];
    if (!headerText) headerText = [[NSString alloc] initWithData:headerData encoding:NSISOLatin1StringEncoding];
    _readOffset += headerEnd + 4;
    [self threadCompactReadBuffer];
    if (!headerText) {
        _pendingError = KAWSError(4, @"Could not decode WebSocket handshake response", nil);
        return;
    }

    NSArray *lines = [headerText componentsSeparatedByString:@"\r\n"];
    if ([lines count] == 0) {
        _pendingError = KAWSError(4, @"Empty WebSocket handshake response", nil);
        return;
    }
    NSArray *statusPartsRaw = [[lines objectAtIndex:0] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray *statusParts = [NSMutableArray array];
    for (NSString *part in statusPartsRaw) {
        if ([part length] > 0) [statusParts addObject:part];
    }
    if ([statusParts count] < 2) {
        _pendingError = KAWSError(4, @"Malformed WebSocket handshake status line", nil);
        return;
    }
    NSString *version = [statusParts objectAtIndex:0];
    NSString *codeString = [statusParts objectAtIndex:1];
    if ([version caseInsensitiveCompare:@"HTTP/1.1"] != NSOrderedSame) {
        _pendingError = KAWSError(4, @"WebSocket handshake did not use HTTP/1.1", nil);
        return;
    }
    NSInteger statusCode = [codeString integerValue];
    if (statusCode != 101) {
        NSString *message = (statusCode >= 300 && statusCode < 400)
            ? @"WebSocket handshake redirect rejected"
            : [NSString stringWithFormat:@"WebSocket handshake failed with HTTP status %@", codeString];
        _pendingError = KAWSError(4, message, nil);
        return;
    }

    NSMutableDictionary *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < [lines count]; i++) {
        NSString *line = [lines objectAtIndex:i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *name = KAWSTrim([line substringToIndex:colon.location]);
        NSString *value = KAWSTrim([line substringFromIndex:colon.location + 1]);
        if ([name length] == 0) continue;
        NSString *lowerName = [name lowercaseString];
        NSString *existing = [headers objectForKey:lowerName];
        if (existing) value = [NSString stringWithFormat:@"%@, %@", existing, value];
        [headers setObject:value forKey:lowerName];
    }

    NSString *upgrade = [headers objectForKey:@"upgrade"];
    NSString *connection = [headers objectForKey:@"connection"];
    NSString *accept = KAWSTrim([headers objectForKey:@"sec-websocket-accept"]);
    NSString *extensions = [headers objectForKey:@"sec-websocket-extensions"];
    if (!KAWSTokenListContains(upgrade, @"websocket")) {
        _pendingError = KAWSError(4, @"WebSocket handshake missing Upgrade: websocket", nil);
        return;
    }
    if (!KAWSTokenListContains(connection, @"upgrade")) {
        _pendingError = KAWSError(4, @"WebSocket handshake missing Connection: Upgrade", nil);
        return;
    }
    if ([accept length] == 0 || [accept isEqualToString:_expectedAccept] == NO) {
        _pendingError = KAWSError(4, @"WebSocket handshake Sec-WebSocket-Accept mismatch", nil);
        return;
    }
    if ([extensions length] > 0) {
        _pendingError = KAWSError(4, @"WebSocket server selected an unrequested extension", nil);
        return;
    }

    _handshakeComplete = YES;
    _handshakeStart = nil;
    @synchronized (self) {
        if (_state == KAWSStateConnecting) _state = KAWSStateOpen;
    }
    [self notifyDidOpen];
}

#pragma mark - Frame processing

- (void)threadCompactReadBuffer
{
    if (!_readBuffer) {
        _readOffset = 0;
        return;
    }
    if (_readOffset == 0) return;
    if (_readOffset >= _readBuffer.length) {
        [_readBuffer setLength:0];
        _readOffset = 0;
        return;
    }
    if (_readOffset >= 65536 && _readOffset * 2 >= _readBuffer.length) {
        [_readBuffer replaceBytesInRange:NSMakeRange(0, _readOffset) withBytes:NULL length:0];
        _readOffset = 0;
    }
}

- (void)threadEmitTextData:(NSData *)data
{
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        [self threadFailProtocolWithCode:KAWSCloseInvalidPayload message:@"Invalid UTF-8 in WebSocket text message"];
        return;
    }
    [self notifyText:text];
}

- (void)threadHandleClosePayload:(NSData *)payload
{
    if (payload.length == 1) {
        [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"WebSocket close frame payload is one byte"];
        return;
    }
    NSInteger code = KAWSCloseNormal;
    NSString *reason = @"";
    if (payload.length >= 2) {
        const uint8_t *bytes = (const uint8_t *)payload.bytes;
        uint16_t rawCode = (uint16_t)(((uint16_t)bytes[0] << 8) | (uint16_t)bytes[1]);
        if (!KAWSValidReceivedCloseCode(rawCode)) {
            [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Invalid WebSocket close code"];
            return;
        }
        code = (NSInteger)rawCode;
        if (payload.length > 2) {
            NSData *reasonData = [payload subdataWithRange:NSMakeRange(2, payload.length - 2)];
            NSString *decoded = [[NSString alloc] initWithData:reasonData encoding:NSUTF8StringEncoding];
            if (!decoded) {
                [self threadFailProtocolWithCode:KAWSCloseInvalidPayload message:@"Invalid UTF-8 in WebSocket close reason"];
                return;
            }
            reason = decoded;
        }
    }
    _peerCloseReceived = YES;
    _peerCloseCode = code;
    _peerCloseReason = [reason copy] ?: @"";
    if (!_closeFrameSent) {
        NSData *replyPayload = [self threadClosePayloadWithCode:code reason:@""];
        NSData *frame = [self threadFrameWithOpcode:0x8 payload:replyPayload];
        [self threadAppendWriteData:frame];
        _closeFrameSent = YES;
        _closeSentTime = [NSDate date];
        [self threadFlushWrites];
    }
}

- (void)threadProcessFrames
{
    if (!_handshakeComplete || _peerCloseReceived || _pendingError) return;
    while (!_peerCloseReceived && !_pendingError) {
        NSUInteger available = _readBuffer.length - _readOffset;
        if (available < 2) break;
        const uint8_t *bytes = (const uint8_t *)_readBuffer.bytes + _readOffset;
        uint8_t first = bytes[0];
        uint8_t second = bytes[1];
        BOOL fin = (first & 0x80) != 0;
        uint8_t rsv = (uint8_t)(first & 0x70);
        uint8_t opcode = (uint8_t)(first & 0x0F);
        BOOL masked = (second & 0x80) != 0;
        uint8_t length7 = (uint8_t)(second & 0x7F);
        if (rsv != 0) {
            [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"WebSocket frame has reserved bits set"];
            return;
        }
        if (masked) {
            [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Server WebSocket frame must not be masked"];
            return;
        }
        NSUInteger headerLength = 2;
        uint64_t payloadLength = length7;
        if (length7 == 126) {
            if (available < 4) break;
            payloadLength = ((uint64_t)bytes[2] << 8) | (uint64_t)bytes[3];
            headerLength = 4;
            if (payloadLength < 126) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"WebSocket frame used non-minimal length encoding"];
                return;
            }
        } else if (length7 == 127) {
            if (available < 10) break;
            uint64_t value = 0;
            for (int i = 0; i < 8; i++) value = (value << 8) | (uint64_t)bytes[2 + i];
            if ((value & 0x8000000000000000ULL) != 0) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"WebSocket frame length has high bit set"];
                return;
            }
            if (value <= 0xFFFFULL) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"WebSocket frame used non-minimal length encoding"];
                return;
            }
            payloadLength = value;
            headerLength = 10;
        }
        BOOL isControl = (opcode & 0x08) != 0;
        if (isControl) {
            if (!fin || payloadLength > 125) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Invalid WebSocket control frame"];
                return;
            }
            if (opcode != 0x8 && opcode != 0x9 && opcode != 0xA) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Unknown WebSocket control opcode"];
                return;
            }
        } else if (opcode != 0x0 && opcode != 0x1 && opcode != 0x2) {
            [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Unknown WebSocket data opcode"];
            return;
        }
        if (payloadLength > KAWSMaxMessageSize) {
            [self threadFailWithError:KAWSError(7, @"WebSocket message exceeds maximum size", nil)
                         sendCloseCode:KAWSCloseMessageTooBig
                                reason:@"Message too big"];
            return;
        }
        NSUInteger totalLength = headerLength + (NSUInteger)payloadLength;
        if (available < totalLength) break;
        NSData *payload = [NSData dataWithBytes:bytes + headerLength length:(NSUInteger)payloadLength];
        _readOffset += totalLength;

        if (opcode == 0x8) {
            [self threadHandleClosePayload:payload];
        } else if (opcode == 0x9) {
            [self threadSendControlFrameOpcode:0xA payload:payload];
        } else if (opcode == 0xA) {
            // Pong frames are accepted and ignored.
        } else if (opcode == 0x1) {
            if (_fragmented) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"New WebSocket text frame during fragmented message"];
                return;
            }
            if (fin) {
                [self threadEmitTextData:payload];
            } else {
                _fragmented = YES;
                _fragmentOpcode = 0x1;
                _fragmentData = [[NSMutableData alloc] initWithData:payload];
            }
        } else if (opcode == 0x0) {
            if (!_fragmented) {
                [self threadFailProtocolWithCode:KAWSCloseProtocolError message:@"Unexpected WebSocket continuation frame"];
                return;
            }
            if (_fragmentData.length + payload.length > KAWSMaxMessageSize) {
                [self threadFailWithError:KAWSError(7, @"WebSocket fragmented message exceeds maximum size", nil)
                             sendCloseCode:KAWSCloseMessageTooBig
                                    reason:@"Message too big"];
                return;
            }
            [_fragmentData appendData:payload];
            if (fin) {
                NSData *complete = [NSData dataWithData:_fragmentData];
                _fragmented = NO;
                _fragmentData = nil;
                _fragmentOpcode = 0;
                [self threadEmitTextData:complete];
            }
        } else if (opcode == 0x2) {
            [self threadFailProtocolWithCode:KAWSCloseUnsupportedData message:@"Binary WebSocket frames are not supported"];
            return;
        }
        [self threadCompactReadBuffer];
    }
    [self threadFlushWrites];
    [self threadCompactReadBuffer];
}

#pragma mark - Stream delegate

- (void)stream:(NSStream *)stream handleEvent:(NSStreamEvent)eventCode
{
    if (stream == _inputStream) {
        if (eventCode == NSStreamEventHasBytesAvailable) {
            uint8_t buffer[8192];
            while ([_inputStream hasBytesAvailable]) {
                NSInteger count = [_inputStream read:buffer maxLength:sizeof(buffer)];
                if (count > 0) {
                    if (!_readBuffer) _readBuffer = [[NSMutableData alloc] init];
                    [_readBuffer appendBytes:buffer length:(NSUInteger)count];
                } else if (count == 0) {
                    break;
                } else {
                    if (!_pendingError && !_closeFrameSent) {
                        _pendingError = KAWSError(3, @"WebSocket read failed", [_inputStream streamError]);
                    }
                    break;
                }
            }
        } else if (eventCode == NSStreamEventErrorOccurred) {
            if (!_pendingError && !_closeFrameSent) {
                _pendingError = KAWSError(3, @"WebSocket stream error", [_inputStream streamError]);
            }
        } else if (eventCode == NSStreamEventEndEncountered) {
            [self threadInputEnded];
        }
    } else if (stream == _outputStream) {
        if (eventCode == NSStreamEventHasSpaceAvailable) {
            [self threadFlushWrites];
        } else if (eventCode == NSStreamEventErrorOccurred) {
            if (!_pendingError && !_closeFrameSent) {
                _pendingError = KAWSError(3, @"WebSocket stream error", [_outputStream streamError]);
            }
        } else if (eventCode == NSStreamEventEndEncountered) {
            [self threadInputEnded];
        }
    }
}

- (void)threadInputEnded
{
    if (_peerCloseReceived) return;
    if (_closeRequested || _closeFrameSent) {
        _peerCloseReceived = YES;
        if (_sentCloseCode > 0) {
            _peerCloseCode = _sentCloseCode;
            _peerCloseReason = _sentCloseReason ?: @"";
        } else {
            @synchronized (self) {
                _peerCloseCode = _requestedCloseCode > 0 ? _requestedCloseCode : KAWSCloseNormal;
                _peerCloseReason = [_requestedCloseReason copy] ?: @"";
            }
        }
        return;
    }
    if (!_pendingError) {
        _pendingError = KAWSError(8, _handshakeComplete ? @"WebSocket connection closed unexpectedly"
                                                         : @"WebSocket connection closed during handshake", nil);
    }
}

@end
