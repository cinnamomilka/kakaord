#import <Cocoa/Cocoa.h>

@interface KALoginWindowController : NSWindowController
@property (nonatomic, copy) void (^onSubmitToken)(NSString *token);
- (instancetype)init;
- (void)setBusy:(BOOL)busy status:(NSString *)message isError:(BOOL)isError;
- (void)clearTokenField;
- (void)focusTokenField;
@end
