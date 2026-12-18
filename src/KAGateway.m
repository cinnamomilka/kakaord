#import "KAGateway.h"
#import "KARestClient.h"
#import "KAWebSocket.h"
#import "KAModels.h"
#include <stdlib.h>

NSString * const KAGatewayErrorDomain = @"KAGatewayErrorDomain";
const uint64_t KAGatewayDefaultIntents = (1ULL << 0) | (1ULL << 9) | (1ULL << 12) | (1ULL << 15);

typedef NS_ENUM(NSInteger, KAGatewayErrorCode) {
    KAGatewayErrorInvalidPayload = 1,
    KAGatewayErrorMissingToken = 2,
    KAGatewayErrorInvalidGatewayURL = 3,
    KAGatewayErrorPayloadTooLarge = 4,
    KAGatewayErrorFatalClose = 5,
    KAGatewayErrorHeartbeat = 6,
    KAGatewayErrorProtocol = 7,
    KAGatewayErrorNetwork = 8
};

static NSError *KAGatewayMakeError(NSInteger code, NSString *message)
{
    return [NSError errorWithDomain:KAGatewayErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Gateway error"}];
}

static BOOL KAGatewayIsValidWebSocketURLString(NSString *string)
{
    if (![string isKindOfClass:[NSString class]] || [string length] == 0) return NO;
    NSURL *url = [NSURL URLWithString:string];
    if (!url) return NO;
    NSString *scheme = [[url scheme] lowercaseString];
    if (![scheme isEqualToString:@"wss"] && ![scheme isEqualToString:@"ws"]) return NO;
    NSString *host = [url host];
    if (![host isKindOfClass:[NSString class]] || [host length] == 0) return NO;
    return YES;
}

static NSString *KAGatewayURLWithGatewayQuery(NSString *base)
{
    if (![base isKindOfClass:[NSString class]]) return nil;
    if ([base rangeOfString:@"v=10"].location != NSNotFound &&
        [base rangeOfString:@"encoding=json"].location != NSNotFound) {
        return base;
    }
    if ([base rangeOfString:@"?"].location != NSNotFound) {
        return [base stringByAppendingString:@"&v=10&encoding=json"];
    }
    if ([base hasSuffix:@"/"]) {
        return [base stringByAppendingString:@"?v=10&encoding=json"];
    }
    return [base stringByAppendingString:@"/?v=10&encoding=json"];
}

@interface KAGateway () <KAWebSocketDelegate>
@end

@implementation KAGateway {
    NSString *_token;
    KARestClient *_restClient;
    KAWebSocket *_webSocket;
    KAGatewayStatus _status;
    NSString *_sessionID;
    NSString *_resumeGatewayURL;
    NSNumber *_sequence;
    NSString *_statusMessage;
    NSString *_baseGatewayURL;
    NSTimer *_heartbeatInitialTimer;
    NSTimer *_heartbeatTimer;
    NSTimer *_reconnectTimer;
    double _heartbeatInterval;
    BOOL _awaitingHeartbeatACK;
    BOOL _resumePending;
    NSUInteger _reconnectAttempts;
    NSUInteger _generation;
    BOOL _userDisconnected;
    BOOL _stopped;
}

@synthesize delegate = _delegate;

- (instancetype)initWithToken:(NSString *)token delegate:(id<KAGatewayDelegate>)delegate
{
    self = [super init];
    if (self) {
        _token = [token isKindOfClass:[NSString class]] ? [token copy] : @"";
        _delegate = delegate;
        _status = KAGatewayStatusDisconnected;
        _heartbeatInterval = 0.0;
    }
    return self;
}

- (void)dealloc
{
    [_heartbeatInitialTimer invalidate];
    [_heartbeatTimer invalidate];
    [_reconnectTimer invalidate];
}

- (KAGatewayStatus)status
{
    return _status;
}

- (NSString *)sessionID
{
    return _sessionID;
}

- (NSString *)resumeGatewayURL
{
    return _resumeGatewayURL;
}

- (NSNumber *)sequence
{
    return _sequence;
}

#pragma mark - Status and timers

- (void)setGatewayStatus:(KAGatewayStatus)status message:(NSString *)message
{
    if (![NSThread isMainThread]) {
        __weak KAGateway *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf setGatewayStatus:status message:message];
        });
        return;
    }
    NSString *cleanMessage = [message isKindOfClass:[NSString class]] ? [message copy] : @"";
    if (_status == status && ((_statusMessage == nil && [cleanMessage length] == 0) ||
                              [_statusMessage isEqualToString:cleanMessage])) {
        return;
    }
    _status = status;
    _statusMessage = [cleanMessage copy];
    id<KAGatewayDelegate> d = self.delegate;
    if (d && [d respondsToSelector:@selector(gateway:didChangeStatus:message:)]) {
        [d gateway:self didChangeStatus:status message:_statusMessage];
    }
}

- (void)notifyFailure:(NSError *)error fatal:(BOOL)fatal
{
    if (![NSThread isMainThread]) {
        __weak KAGateway *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf notifyFailure:error fatal:fatal];
        });
        return;
    }
    id<KAGatewayDelegate> d = self.delegate;
    if (d && [d respondsToSelector:@selector(gateway:didFailWithError:fatal:)]) {
        [d gateway:self didFailWithError:error fatal:fatal];
    }
}

- (NSTimer *)scheduledTimerWithInterval:(NSTimeInterval)interval selector:(SEL)selector repeats:(BOOL)repeats
{
    NSTimer *timer = [NSTimer timerWithTimeInterval:interval target:self selector:selector userInfo:nil repeats:repeats];
    [[NSRunLoop mainRunLoop] addTimer:timer forMode:NSRunLoopCommonModes];
    return timer;
}

- (void)invalidateHeartbeatTimers
{
    [_heartbeatInitialTimer invalidate];
    _heartbeatInitialTimer = nil;
    [_heartbeatTimer invalidate];
    _heartbeatTimer = nil;
    _awaitingHeartbeatACK = NO;
}

- (void)invalidateReconnectTimer
{
    [_reconnectTimer invalidate];
    _reconnectTimer = nil;
}

- (void)clearSessionState
{
    _sessionID = nil;
    _resumeGatewayURL = nil;
    _sequence = nil;
    _resumePending = NO;
}

- (void)cancelRestClient
{
    if (_restClient) {
        [_restClient cancelAllRequests];
        _restClient = nil;
    }
}

- (void)detachWebSocketWithCode:(NSInteger)code reason:(NSString *)reason
{
    KAWebSocket *webSocket = _webSocket;
    _webSocket = nil;
    if (webSocket) {
        webSocket.delegate = nil;
        [webSocket closeWithCode:code reason:reason];
    }
}

#pragma mark - Connection lifecycle

- (void)connect
{
    if (![NSThread isMainThread]) {
        __weak KAGateway *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf connect];
        });
        return;
    }
    if (_status != KAGatewayStatusDisconnected) return;
    if (![_token isKindOfClass:[NSString class]] || [_token length] == 0) {
        NSError *error = KAGatewayMakeError(KAGatewayErrorMissingToken, @"Bot token is required to connect to the Gateway");
        _stopped = YES;
        [self setGatewayStatus:KAGatewayStatusDisconnected message:@"Disconnected"];
        [self notifyFailure:error fatal:YES];
        return;
    }

    _userDisconnected = NO;
    _stopped = NO;
    _generation++;
    [self invalidateHeartbeatTimers];
    [self invalidateReconnectTimer];
    [self cancelRestClient];
    [self detachWebSocketWithCode:1000 reason:@"Reconnect requested"];
    [self clearSessionState];
    _baseGatewayURL = nil;
    _reconnectAttempts = 0;

    [self setGatewayStatus:KAGatewayStatusConnecting message:@"Connecting to Discord Gateway"];
    [self fetchGatewayURLForGeneration:_generation];
}

- (void)disconnect
{
    if (![NSThread isMainThread]) {
        __weak KAGateway *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakSelf disconnect];
        });
        return;
    }
    _userDisconnected = YES;
    _stopped = YES;
    _generation++;
    [self invalidateHeartbeatTimers];
    [self invalidateReconnectTimer];
    [self cancelRestClient];
    [self detachWebSocketWithCode:1000 reason:@"Client disconnect"];
    [self clearSessionState];
    _baseGatewayURL = nil;
    _reconnectAttempts = 0;
    [self setGatewayStatus:KAGatewayStatusDisconnected message:@"Disconnected"];
}

- (void)stopWithFatalError:(NSError *)error
{
    [self invalidateHeartbeatTimers];
    [self invalidateReconnectTimer];
    _stopped = YES;
    _generation++;
    [self cancelRestClient];
    [self detachWebSocketWithCode:1000 reason:@"Fatal gateway error"];
    [self clearSessionState];
    _baseGatewayURL = nil;
    _reconnectAttempts = 0;
    [self setGatewayStatus:KAGatewayStatusDisconnected message:@"Disconnected"];
    [self notifyFailure:error fatal:YES];
}

- (void)failWithoutReconnectWithError:(NSError *)error
{
    [self invalidateHeartbeatTimers];
    [self invalidateReconnectTimer];
    _stopped = YES;
    _generation++;
    [self cancelRestClient];
    [self detachWebSocketWithCode:1000 reason:@"Gateway setup failed"];
    [self clearSessionState];
    _reconnectAttempts = 0;
    [self setGatewayStatus:KAGatewayStatusDisconnected message:@"Disconnected"];
    [self notifyFailure:error fatal:NO];
}

- (void)fetchGatewayURLForGeneration:(NSUInteger)generation
{
    if (!_restClient) {
        _restClient = [[KARestClient alloc] initWithToken:_token];
    }
    __weak KAGateway *weakSelf = self;
    [_restClient requestMethod:@"GET" path:@"/gateway" query:nil body:nil completion:^(id object, NSError *error) {
        KAGateway *strongSelf = weakSelf;
        if (!strongSelf) return;
        if (![NSThread isMainThread]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [strongSelf handleGatewayURLResponse:object error:error generation:generation];
            });
            return;
        }
        [strongSelf handleGatewayURLResponse:object error:error generation:generation];
    }];
}

- (void)handleGatewayURLResponse:(id)object error:(NSError *)error generation:(NSUInteger)generation
{
    if (_stopped || _userDisconnected || generation != _generation) return;
    if (error) {
        [self failWithoutReconnectWithError:error];
        return;
    }
    if (![object isKindOfClass:[NSDictionary class]]) {
        [self failWithoutReconnectWithError:KAGatewayMakeError(KAGatewayErrorInvalidGatewayURL, @"Gateway URL response is not a JSON object")];
        return;
    }
    id urlValue = [(NSDictionary *)object objectForKey:@"url"];
    if (![urlValue isKindOfClass:[NSString class]] || [(NSString *)urlValue length] == 0) {
        [self failWithoutReconnectWithError:KAGatewayMakeError(KAGatewayErrorInvalidGatewayURL, @"Gateway URL response is missing url")];
        return;
    }
    NSString *baseURL = [(NSString *)urlValue copy];
    if (!KAGatewayIsValidWebSocketURLString(baseURL)) {
        [self failWithoutReconnectWithError:KAGatewayMakeError(KAGatewayErrorInvalidGatewayURL, @"Gateway URL is not a WebSocket URL")];
        return;
    }
    _baseGatewayURL = baseURL;
    [self openWebSocketWithBaseURL:baseURL];
}

- (void)openWebSocketWithBaseURL:(NSString *)baseURL
{
    NSString *fullURLString = KAGatewayURLWithGatewayQuery(baseURL);
    if (!KAGatewayIsValidWebSocketURLString(fullURLString)) {
        [self failWithoutReconnectWithError:KAGatewayMakeError(KAGatewayErrorInvalidGatewayURL, @"Gateway WebSocket URL is invalid")];
        return;
    }
    NSURL *url = [NSURL URLWithString:fullURLString];
    if (!url) {
        [self failWithoutReconnectWithError:KAGatewayMakeError(KAGatewayErrorInvalidGatewayURL, @"Could not construct Gateway WebSocket URL")];
        return;
    }
    [self detachWebSocketWithCode:1000 reason:@"Replacing connection"];
    KAWebSocket *webSocket = [[KAWebSocket alloc] initWithURL:url];
    webSocket.delegate = self;
    _webSocket = webSocket;
    [webSocket connect];
}

- (NSTimeInterval)reconnectDelayForAttempt:(NSUInteger)attempt
{
    double delay = 1.0;
    for (NSUInteger i = 1; i < attempt; i++) {
        delay *= 2.0;
        if (delay >= 30.0) {
            delay = 30.0;
            break;
        }
    }
    return delay;
}

- (void)beginReconnectWithReason:(NSString *)reason
{
    if (_stopped || _userDisconnected) return;
    [self invalidateHeartbeatTimers];
    [self invalidateReconnectTimer];
    [self detachWebSocketWithCode:1002 reason:reason];
    [self cancelRestClient];
    _generation++;
    _reconnectAttempts++;
    NSTimeInterval delay = [self reconnectDelayForAttempt:_reconnectAttempts];
    [self setGatewayStatus:KAGatewayStatusReconnecting message:(reason ?: @"Reconnecting to Discord Gateway")];
    _reconnectTimer = [self scheduledTimerWithInterval:delay selector:@selector(reconnectTimerFired:) repeats:NO];
}

- (void)reconnectTimerFired:(NSTimer *)timer
{
    if (timer != _reconnectTimer) return;
    _reconnectTimer = nil;
    if (_stopped || _userDisconnected) return;
    _generation++;
    [self setGatewayStatus:KAGatewayStatusReconnecting message:@"Reconnecting to Discord Gateway"];

    BOOL hasSession = ([_sessionID isKindOfClass:[NSString class]] && [_sessionID length] > 0);
    NSString *targetBase = nil;
    if (hasSession) {
        if ([_resumeGatewayURL isKindOfClass:[NSString class]] && [_resumeGatewayURL length] > 0) {
            targetBase = _resumeGatewayURL;
        } else if ([_baseGatewayURL isKindOfClass:[NSString class]] && [_baseGatewayURL length] > 0) {
            targetBase = _baseGatewayURL;
        }
    } else if ([_baseGatewayURL isKindOfClass:[NSString class]] && [_baseGatewayURL length] > 0) {
        targetBase = _baseGatewayURL;
    }
    if (targetBase) {
        [self openWebSocketWithBaseURL:targetBase];
    } else {
        [self fetchGatewayURLForGeneration:_generation];
    }
}

#pragma mark - Gateway protocol

- (BOOL)sendJSONObject:(NSDictionary *)object maxPayload:(NSUInteger)maxPayload fatalOnError:(BOOL)fatal
{
    NSError *error = nil;
    if (![object isKindOfClass:[NSDictionary class]] || ![NSJSONSerialization isValidJSONObject:object]) {
        error = KAGatewayMakeError(KAGatewayErrorInvalidPayload, @"Gateway payload is not valid JSON");
        if (fatal) [self stopWithFatalError:error]; else [self notifyFailure:error fatal:NO];
        return NO;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:&error];
    if (!data) {
        NSError *payloadError = KAGatewayMakeError(KAGatewayErrorInvalidPayload, @"Could not encode Gateway payload");
        if (fatal) [self stopWithFatalError:payloadError]; else [self notifyFailure:payloadError fatal:NO];
        return NO;
    }
    if (maxPayload > 0 && data.length >= maxPayload) {
        NSError *sizeError = KAGatewayMakeError(KAGatewayErrorPayloadTooLarge,
            [NSString stringWithFormat:@"Gateway payload is too large (%lu bytes)", (unsigned long)data.length]);
        if (fatal) [self stopWithFatalError:sizeError]; else [self notifyFailure:sizeError fatal:NO];
        return NO;
    }
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        NSError *encodingError = KAGatewayMakeError(KAGatewayErrorInvalidPayload, @"Could not encode Gateway JSON as UTF-8");
        if (fatal) [self stopWithFatalError:encodingError]; else [self notifyFailure:encodingError fatal:NO];
        return NO;
    }
    if (!_webSocket || !_webSocket.isOpen) return NO;
    [_webSocket sendText:text];
    return YES;
}

- (void)sendHeartbeat
{
    if (!_webSocket || !_webSocket.isOpen) return;
    id sequenceValue = _sequence ? (id)_sequence : (id)[NSNull null];
    NSDictionary *payload = @{@"op": @1, @"d": sequenceValue};
    if ([self sendJSONObject:payload maxPayload:4096 fatalOnError:NO]) {
        _awaitingHeartbeatACK = YES;
    }
}

- (void)sendIdentify
{
    NSDictionary *properties = @{
        @"os": @"Mac OS X",
        @"browser": @"Kakaord",
        @"device": @"Kakaord"
    };
    NSDictionary *data = @{
        @"token": (_token ?: @""),
        @"properties": properties,
        @"intents": [NSNumber numberWithUnsignedLongLong:KAGatewayDefaultIntents]
    };
    NSDictionary *payload = @{@"op": @2, @"d": data};
    _resumePending = NO;
    [self sendJSONObject:payload maxPayload:4096 fatalOnError:YES];
}

- (void)sendResume
{
    id sequenceValue = _sequence ? (id)_sequence : (id)[NSNull null];
    NSDictionary *data = @{
        @"token": (_token ?: @""),
        @"session_id": (_sessionID ?: @""),
        @"seq": sequenceValue
    };
    NSDictionary *payload = @{@"op": @6, @"d": data};
    _resumePending = YES;
    [self sendJSONObject:payload maxPayload:4096 fatalOnError:YES];
}

- (void)handleHello:(NSDictionary *)payload
{
    id data = [payload objectForKey:@"d"];
    if (![data isKindOfClass:[NSDictionary class]]) {
        [self handleProtocolErrorWithMessage:@"Gateway Hello data is not an object"];
        return;
    }
    id intervalValue = [(NSDictionary *)data objectForKey:@"heartbeat_interval"];
    double interval = 0.0;
    if ([intervalValue isKindOfClass:[NSNumber class]]) {
        interval = [intervalValue doubleValue];
    } else if ([intervalValue isKindOfClass:[NSString class]]) {
        interval = [intervalValue doubleValue];
    } else {
        [self handleProtocolErrorWithMessage:@"Gateway Hello heartbeat_interval is invalid"];
        return;
    }
    if (!(interval > 0.0) || interval > 1.0e12) {
        [self handleProtocolErrorWithMessage:@"Gateway Hello heartbeat_interval is invalid"];
        return;
    }
    _heartbeatInterval = interval;
    [self invalidateHeartbeatTimers];
    double jitterFraction = (double)arc4random() / (double)UINT32_MAX;
    NSTimeInterval initialDelay = (interval / 1000.0) * jitterFraction;
    if (initialDelay < 0.0) initialDelay = 0.0;
    _heartbeatInitialTimer = [self scheduledTimerWithInterval:initialDelay
                                                   selector:@selector(heartbeatInitialTimerFired:)
                                                    repeats:NO];
    if ([_sessionID isKindOfClass:[NSString class]] && [_sessionID length] > 0) {
        [self sendResume];
    } else {
        [self sendIdentify];
    }
}

- (void)heartbeatInitialTimerFired:(NSTimer *)timer
{
    if (timer != _heartbeatInitialTimer) return;
    _heartbeatInitialTimer = nil;
    if (_stopped || _userDisconnected || !_webSocket) return;
    [self sendHeartbeat];
    NSTimeInterval intervalSeconds = _heartbeatInterval / 1000.0;
    if (intervalSeconds > 0.0) {
        _heartbeatTimer = [self scheduledTimerWithInterval:intervalSeconds
                                                  selector:@selector(heartbeatTimerFired:)
                                                   repeats:YES];
    }
}

- (void)heartbeatTimerFired:(NSTimer *)timer
{
    if (timer != _heartbeatTimer) return;
    if (_stopped || _userDisconnected) return;
    if (_awaitingHeartbeatACK) {
        NSError *error = KAGatewayMakeError(KAGatewayErrorHeartbeat, @"Gateway heartbeat ACK was not received");
        [self notifyFailure:error fatal:NO];
        [self beginReconnectWithReason:@"Heartbeat ACK timeout"];
        return;
    }
    [self sendHeartbeat];
}

- (void)handleDispatch:(NSDictionary *)payload
{
    id eventNameValue = [payload objectForKey:@"t"];
    id dataValue = [payload objectForKey:@"d"];
    if (![eventNameValue isKindOfClass:[NSString class]] || [(NSString *)eventNameValue length] == 0) {
        [self handleProtocolErrorWithMessage:@"Gateway dispatch event name is missing"];
        return;
    }
    if (![dataValue isKindOfClass:[NSDictionary class]]) {
        [self handleProtocolErrorWithMessage:@"Gateway dispatch data is not an object"];
        return;
    }
    NSString *eventName = (NSString *)eventNameValue;
    NSDictionary *data = (NSDictionary *)dataValue;

    if ([eventName isEqualToString:@"READY"]) {
        id sessionValue = [data objectForKey:@"session_id"];
        if ([sessionValue isKindOfClass:[NSString class]] && [(NSString *)sessionValue length] > 0) {
            _sessionID = [(NSString *)sessionValue copy];
        }
        id resumeValue = [data objectForKey:@"resume_gateway_url"];
        if ([resumeValue isKindOfClass:[NSString class]] && [(NSString *)resumeValue length] > 0) {
            _resumeGatewayURL = [(NSString *)resumeValue copy];
        }
        _resumePending = NO;
        _reconnectAttempts = 0;
        [self setGatewayStatus:KAGatewayStatusConnected message:@"Connected"];
    } else if ([eventName isEqualToString:@"RESUMED"]) {
        _resumePending = NO;
        _reconnectAttempts = 0;
        [self setGatewayStatus:KAGatewayStatusConnected message:@"Resumed"];
    }

    id<KAGatewayDelegate> d = self.delegate;
    if (d && [d respondsToSelector:@selector(gateway:didDispatch:data:sequence:)]) {
        [d gateway:self didDispatch:eventName data:data sequence:_sequence];
    }
}

- (void)handleInvalidSession:(id)data
{
    BOOL resumable = NO;
    if ([data isKindOfClass:[NSNumber class]] || [data isKindOfClass:[NSString class]]) {
        resumable = [data boolValue];
    }
    if (!resumable) {
        _sessionID = nil;
        _resumeGatewayURL = nil;
        _sequence = nil;
        _resumePending = NO;
        [self beginReconnectWithReason:@"Invalid gateway session; identifying"];
    } else {
        [self beginReconnectWithReason:@"Invalid gateway session; attempting resume"];
    }
}

- (void)handleGatewayPayload:(NSDictionary *)payload
{
    id sequenceValue = [payload objectForKey:@"s"];
    if ([sequenceValue isKindOfClass:[NSNumber class]]) {
        _sequence = [(NSNumber *)sequenceValue copy];
    }
    id opValue = [payload objectForKey:@"op"];
    if (![opValue isKindOfClass:[NSNumber class]]) {
        [self handleProtocolErrorWithMessage:@"Gateway payload op is missing or invalid"];
        return;
    }
    NSInteger op = [opValue integerValue];
    switch (op) {
        case 0:
            [self handleDispatch:payload];
            break;
        case 1:
            [self sendHeartbeat];
            break;
        case 7:
            [self beginReconnectWithReason:@"Gateway requested reconnect"];
            break;
        case 9:
            [self handleInvalidSession:[payload objectForKey:@"d"]];
            break;
        case 10:
            [self handleHello:payload];
            break;
        case 11:
            _awaitingHeartbeatACK = NO;
            break;
        default:
            break;
    }
}

- (void)handleProtocolErrorWithMessage:(NSString *)message
{
    NSError *error = KAGatewayMakeError(KAGatewayErrorProtocol, message ?: @"Gateway protocol error");
    [self notifyFailure:error fatal:NO];
    [self beginReconnectWithReason:@"Gateway protocol error"];
}

#pragma mark - KAWebSocketDelegate

- (void)webSocketDidOpen:(KAWebSocket *)webSocket
{
    if (webSocket != _webSocket) return;
    if (_stopped || _userDisconnected) return;
}

- (void)webSocket:(KAWebSocket *)webSocket didReceiveText:(NSString *)text
{
    if (webSocket != _webSocket) return;
    if (_stopped || _userDisconnected) return;
    if (![text isKindOfClass:[NSString class]] || [text length] == 0) {
        [self handleProtocolErrorWithMessage:@"Gateway received empty text payload"];
        return;
    }
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) {
        [self handleProtocolErrorWithMessage:@"Gateway payload is not valid UTF-8"];
        return;
    }
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![root isKindOfClass:[NSDictionary class]]) {
        [self handleProtocolErrorWithMessage:@"Gateway payload is not a JSON object"];
        return;
    }
    [self handleGatewayPayload:(NSDictionary *)root];
}

- (BOOL)isFatalCloseCode:(NSInteger)code
{
    if (code == 4004) return YES;
    if (code >= 4010 && code <= 4014) return YES;
    return NO;
}

- (void)webSocket:(KAWebSocket *)webSocket didCloseWithCode:(NSInteger)code reason:(NSString *)reason
{
    if (webSocket != _webSocket) return;
    _webSocket = nil;
    if (_stopped || _userDisconnected) return;
    [self invalidateHeartbeatTimers];

    if ([self isFatalCloseCode:code]) {
        NSString *description = [NSString stringWithFormat:@"Discord Gateway closed with fatal code %ld%@%@",
            (long)code,
            ([reason isKindOfClass:[NSString class]] && [reason length] > 0) ? @": " : @"",
            ([reason isKindOfClass:[NSString class]] && [reason length] > 0) ? reason : @""];
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        [info setObject:description forKey:NSLocalizedDescriptionKey];
        [info setObject:[NSNumber numberWithInteger:code] forKey:@"KAGatewayCloseCode"];
        if ([reason isKindOfClass:[NSString class]]) [info setObject:reason forKey:@"KAGatewayCloseReason"];
        NSError *error = [NSError errorWithDomain:KAGatewayErrorDomain code:KAGatewayErrorFatalClose userInfo:info];
        [self stopWithFatalError:error];
        return;
    }

    if (code == 1000 || code == 1001) {
        [self invalidateReconnectTimer];
        [self setGatewayStatus:KAGatewayStatusDisconnected message:@"Gateway connection closed"];
        return;
    }

    if (code == 4007 || code == 4009) {
        _sessionID = nil;
        _resumeGatewayURL = nil;
        _sequence = nil;
        _resumePending = NO;
    }
    [self beginReconnectWithReason:[NSString stringWithFormat:@"Gateway closed (%ld)", (long)code]];
}

- (void)webSocket:(KAWebSocket *)webSocket didFailWithError:(NSError *)error
{
    if (webSocket != _webSocket) return;
    _webSocket = nil;
    if (_stopped || _userDisconnected) return;
    [self invalidateHeartbeatTimers];
    [self notifyFailure:error ?: KAGatewayMakeError(KAGatewayErrorNetwork, @"Gateway connection failed") fatal:NO];
    [self beginReconnectWithReason:@"Gateway network error"];
}

@end
