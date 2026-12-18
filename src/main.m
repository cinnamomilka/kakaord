#import <Cocoa/Cocoa.h>
#import "KAAppDelegate.h"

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
