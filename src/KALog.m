#import "KALog.h"
#import <dispatch/dispatch.h>

static void KALogWritable(NSString *level, NSString *format, va_list arguments)
{
    NSString *message = [[NSString alloc] initWithFormat:format arguments:arguments];
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", level, message];
    fprintf(stderr, "%s", [line UTF8String]);
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    @synchronized (@"KakaordLogLock") {
        @try {
            NSString *directory = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
            NSString *path = [directory stringByAppendingPathComponent:@"Kakaord.log"];
            NSFileManager *manager = [NSFileManager defaultManager];
            if (![manager fileExistsAtPath:directory]) {
                [manager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
            }
            if (![manager fileExistsAtPath:path]) {
                [manager createFileAtPath:path contents:nil attributes:nil];
            }
            NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
            [handle seekToEndOfFile];
            [handle writeData:data];
            [handle closeFile];
        } @catch (NSException *exception) {
            (void)exception;
        }
    }
}

void KALogInfo(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    KALogWritable(@"info", format, arguments);
    va_end(arguments);
}

void KALogError(NSString *format, ...)
{
    va_list arguments;
    va_start(arguments, format);
    KALogWritable(@"error", format, arguments);
    va_end(arguments);
}
