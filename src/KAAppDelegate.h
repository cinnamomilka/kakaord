#import <Cocoa/Cocoa.h>
#import "KASession.h"
#import "KALoginWindowController.h"
#import "KAMainWindowController.h"

@interface KAAppDelegate : NSObject <NSApplicationDelegate, KASessionDelegate>
@property (nonatomic, strong) KASession *session;
@property (nonatomic, strong) KALoginWindowController *loginWindowController;
@property (nonatomic, strong) KAMainWindowController *mainWindowController;
- (IBAction)logout:(id)sender;
- (IBAction)loadOlderMessages:(id)sender;
@end
