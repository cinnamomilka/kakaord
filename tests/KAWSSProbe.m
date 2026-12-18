#import <Foundation/Foundation.h>
#import <CFNetwork/CFNetwork.h>

@interface KAWSSProbe : NSObject <NSStreamDelegate>
@property (nonatomic, strong) NSInputStream *input;
@property (nonatomic, strong) NSOutputStream *output;
@property (nonatomic, strong) NSData *request;
@property (nonatomic, strong) NSMutableData *received;
@property (nonatomic) NSUInteger offset;
@property (nonatomic) BOOL running;
@property (nonatomic) BOOL success;
@end

@implementation KAWSSProbe
- (void)start
{
    NSInputStream *input = nil;
    NSOutputStream *output = nil;
    NSString *host = @"gateway.discord.gg";
    [NSStream getStreamsToHost:[NSHost hostWithName:host] port:443 inputStream:&input outputStream:&output];
    self.input = input;
    self.output = output;
    self.received = [NSMutableData data];
    self.running = YES;
    NSString *request = @"GET /?v=10&encoding=json HTTP/1.1\r\nHost: gateway.discord.gg\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n";
    self.request = [request dataUsingEncoding:NSUTF8StringEncoding];
    NSDictionary *settings = @{(id)kCFStreamSSLLevel: (id)kCFStreamSocketSecurityLevelNegotiatedSSL,
                               (id)kCFStreamSSLPeerName: host};
    CFReadStreamSetProperty((__bridge CFReadStreamRef)input, kCFStreamPropertySSLSettings, (__bridge CFDictionaryRef)settings);
    CFWriteStreamSetProperty((__bridge CFWriteStreamRef)output, kCFStreamPropertySSLSettings, (__bridge CFDictionaryRef)settings);
    input.delegate = self;
    output.delegate = self;
    [input scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [output scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
    [input open];
    [output open];
}

- (void)stream:(NSStream *)stream handleEvent:(NSStreamEvent)event
{
    if (event == NSStreamEventHasSpaceAvailable && stream == self.output && self.offset < self.request.length) {
        NSInteger written = [self.output write:(const uint8_t *)self.request.bytes + self.offset
                                     maxLength:self.request.length - self.offset];
        if (written > 0) self.offset += (NSUInteger)written;
    } else if (event == NSStreamEventHasBytesAvailable && stream == self.input) {
        uint8_t buffer[4096];
        NSInteger count = [self.input read:buffer maxLength:sizeof(buffer)];
        if (count > 0) [self.received appendBytes:buffer length:(NSUInteger)count];
        NSString *text = [[NSString alloc] initWithData:self.received encoding:NSISOLatin1StringEncoding];
        BOOL upgraded = [text rangeOfString:@"HTTP/1.1 101"].location != NSNotFound;
        BOOL hello = [text rangeOfString:@"\"heartbeat_interval\""].location != NSNotFound;
        if (upgraded && hello) {
            printf("PASS: certificate-validated WSS upgrade and Gateway Hello (%lu bytes)\n",
                   (unsigned long)self.received.length);
            fflush(stdout);
            self.success = YES;
            self.running = NO;
        }
    } else if (event == NSStreamEventErrorOccurred) {
        fprintf(stderr, "FAIL: stream error: %s\n", [[[stream streamError] description] UTF8String]);
        self.running = NO;
    } else if (event == NSStreamEventEndEncountered) {
        fprintf(stderr, "FAIL: stream ended before Hello (%lu bytes)\n", (unsigned long)self.received.length);
        self.running = NO;
    }
}
@end

static void KAPrintProbeTail(NSData *data)
{
    if (![data length]) return;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    NSUInteger start = [data length] > 180 ? [data length] - 180 : 0;
    fprintf(stderr, "tail-hex:");
    for (NSUInteger i = start; i < [data length]; i++) fprintf(stderr, " %02x", bytes[i]);
    fprintf(stderr, "\n");
    NSString *text = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(start, [data length] - start)]
                                            encoding:NSISOLatin1StringEncoding];
    if (text) fprintf(stderr, "tail-text: %s\n", [text UTF8String]);
}

int main(void)
{
    int exitCode = 1;
    @autoreleasepool {
        KAWSSProbe *probe = [[KAWSSProbe alloc] init];
        [probe start];
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:15];
        while (probe.running && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        }
        if (probe.running) {
            fprintf(stderr, "FAIL: timed out after %lu bytes\n", (unsigned long)probe.received.length);
            KAPrintProbeTail(probe.received);
        }
        if (probe.success) exitCode = 0;
        [probe.input close];
        [probe.output close];
    }
    return exitCode;
}
