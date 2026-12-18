#import <Cocoa/Cocoa.h>
#import "KASession.h"

@interface KAMainWindowController : NSWindowController
@property (nonatomic, copy) void (^onLogout)(void);
- (instancetype)initWithSession:(KASession *)session;
@end
