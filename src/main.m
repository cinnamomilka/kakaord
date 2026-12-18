#import <Cocoa/Cocoa.h>
#import "KALog.h"

@interface KAAppDelegate : NSObject <NSApplicationDelegate>
@property (nonatomic, strong) NSWindowController *windowController;
@end

@implementation KAAppDelegate
- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    (void)notification;
    NSMenu *menuBar = [[NSMenu alloc] init];
    NSMenuItem *appItem = [[NSMenuItem alloc] init];
    [menuBar addItem:appItem];
    NSMenu *appMenu = [[NSMenu alloc] init];
    [appMenu addItemWithTitle:@"Quit Kakaord" action:@selector(terminate:) keyEquivalent:@"q"];
    [appItem setSubmenu:appMenu];
    [[NSApplication sharedApplication] setMainMenu:menuBar];

    NSRect frame = NSMakeRect(0, 0, 760, 480);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setTitle:@"Kakaord"];
    [window center];
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSMakeRect(24, 206, 712, 68)];
    [label setAlignment:NSCenterTextAlignment];
    [label setFont:[NSFont systemFontOfSize:18.0]];
    [label setStringValue:@"Kakaord\nNative Cocoa Discord client scaffold"];
    [label setEditable:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setSelectable:NO];
    [label setAutoresizingMask:(NSViewMinXMargin | NSViewMaxXMargin | NSViewMinYMargin | NSViewMaxYMargin)];
    [[window contentView] addSubview:label];
    self.windowController = [[NSWindowController alloc] initWithWindow:window];
    [self.windowController showWindow:self];
    [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
    KALogInfo(@"Kakaord scaffold launched on macOS %@", [[NSProcessInfo processInfo] operatingSystemVersionString]);
}
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    (void)sender;
    return YES;
}
@end

int main(int argc, const char *argv[])
{
    (void)argc;
    (void)argv;
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        [application setActivationPolicy:NSApplicationActivationPolicyRegular];
        KAAppDelegate *delegate = [[KAAppDelegate alloc] init];
        [application setDelegate:delegate];
        [application run];
    }
    return 0;
}
