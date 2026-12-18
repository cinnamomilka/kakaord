#import "KALoginWindowController.h"

@interface KALoginWindowController ()
@property (nonatomic, strong) NSSecureTextField *tokenField;
@property (nonatomic, strong) NSButton *signInButton;
@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic) BOOL busy;
@end

@implementation KALoginWindowController

- (instancetype)init
{
    NSRect frame = NSMakeRect(0, 0, 468, 286);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask)
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setTitle:@"Kakaord Sign In"];
    [window center];
    self = [super initWithWindow:window];
    if (!self) return nil;

    NSView *content = [window contentView];

    NSTextField *title = [self labelWithFrame:NSMakeRect(26, 230, 416, 30)
                                         text:@"Kakaord"
                                         font:[NSFont boldSystemFontOfSize:24.0]];
    [content addSubview:title];

    NSTextField *subtitle = [self labelWithFrame:NSMakeRect(26, 206, 416, 20)
                                            text:@"Native Discord client for OS X Mavericks"
                                            font:[NSFont systemFontOfSize:13.0]];
    [subtitle setTextColor:[NSColor darkGrayColor]];
    [content addSubview:subtitle];

    NSTextField *instructions = [self labelWithFrame:NSMakeRect(26, 154, 416, 44)
                                                text:@"Enter a Discord bot token. Enable Message Content Intent for the bot in the Discord Developer Portal."
                                                font:[NSFont systemFontOfSize:12.0]];
    [[instructions cell] setLineBreakMode:NSLineBreakByWordWrapping];
    [[instructions cell] setWraps:YES];
    [[instructions cell] setScrollable:NO];
    [instructions setTextColor:[NSColor darkGrayColor]];
    [content addSubview:instructions];

    NSSecureTextField *tokenField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(26, 112, 416, 28)];
    [[tokenField cell] setPlaceholderString:@"Bot token"];
    [tokenField setTarget:self];
    [tokenField setAction:@selector(signIn:)];
    [tokenField setAutoresizingMask:NSViewWidthSizable];
    self.tokenField = tokenField;
    [content addSubview:tokenField];

    NSButton *signInButton = [[NSButton alloc] initWithFrame:NSMakeRect(332, 66, 110, 32)];
    [signInButton setTitle:@"Sign In"];
    [signInButton setBezelStyle:NSRoundedBezelStyle];
    [signInButton setKeyEquivalent:@"\r"];
    [signInButton setTarget:self];
    [signInButton setAction:@selector(signIn:)];
    [signInButton setAutoresizingMask:(NSViewMinXMargin)];
    self.signInButton = signInButton;
    [content addSubview:signInButton];

    NSTextField *status = [self labelWithFrame:NSMakeRect(26, 22, 416, 36)
                                          text:@"Tokens are stored in Keychain. They are never written to logs."
                                          font:[NSFont systemFontOfSize:11.0]];
    [[status cell] setLineBreakMode:NSLineBreakByWordWrapping];
    [[status cell] setWraps:YES];
    [[status cell] setScrollable:NO];
    [status setTextColor:[NSColor darkGrayColor]];
    self.statusLabel = status;
    [content addSubview:status];

    return self;
}

- (NSTextField *)labelWithFrame:(NSRect)frame text:(NSString *)text font:(NSFont *)font
{
    NSTextField *label = [[NSTextField alloc] initWithFrame:frame];
    [label setStringValue:text ?: @""];
    [label setFont:font];
    [label setEditable:NO];
    [label setSelectable:NO];
    [label setBezeled:NO];
    [label setDrawsBackground:NO];
    [label setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    return label;
}

- (void)setBusy:(BOOL)busy status:(NSString *)message isError:(BOOL)isError
{
    self.busy = busy;
    [self.tokenField setEnabled:!busy];
    [self.signInButton setEnabled:!busy];
    if ([message length]) [self.statusLabel setStringValue:message];
    [self.statusLabel setTextColor:isError ? [NSColor redColor] : [NSColor darkGrayColor]];
}

- (void)clearTokenField
{
    [self.tokenField setStringValue:@""];
}

- (void)focusTokenField
{
    [[self window] makeFirstResponder:self.tokenField];
}

- (void)signIn:(id)sender
{
    (void)sender;
    if (self.busy) return;
    NSString *token = [[self.tokenField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([token length] == 0) {
        [self setBusy:NO status:@"Enter a Discord bot token." isError:YES];
        [self focusTokenField];
        return;
    }
    void (^handler)(NSString *) = self.onSubmitToken;
    if (!handler) return;
    [self setBusy:YES status:@"Validating token..." isError:NO];
    handler(token);
}
@end
