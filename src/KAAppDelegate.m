#import "KAAppDelegate.h"
#import "KALog.h"

@implementation KAAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification
{
    (void)notification;
    [self installMenuBar];
    self.session = [[KASession alloc] initWithDelegate:self];
    [self showLoginWindowWithStatus:nil busy:NO error:NO];
    if ([self.session hasStoredToken]) {
        [self.loginWindowController setBusy:YES status:@"Signing in with saved token..." isError:NO];
        __weak KAAppDelegate *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            KAAppDelegate *strong = weakSelf;
            if (strong) [strong.session restoreTokenAndConnect];
        });
    } else {
        [self.loginWindowController setBusy:NO status:@"Enter a Discord bot token to continue." isError:NO];
        [self.loginWindowController focusTokenField];
    }
    KALogInfo(@"Kakaord launched");
}

- (void)installMenuBar
{
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"MainMenu"];

    NSMenuItem *appMenuItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:appMenuItem];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"Kakaord"];
    [appMenu addItemWithTitle:@"About Kakaord" action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Hide Kakaord" action:@selector(hide:) keyEquivalent:@"h"];
    NSMenuItem *hideOthers = [appMenu addItemWithTitle:@"Hide Others" action:@selector(hideOtherApplications:) keyEquivalent:@"h"];
    [hideOthers setKeyEquivalentModifierMask:(NSCommandKeyMask | NSAlternateKeyMask)];
    [appMenu addItemWithTitle:@"Show All" action:@selector(unhideAllApplications:) keyEquivalent:@""];
    [appMenu addItem:[NSMenuItem separatorItem]];
    [appMenu addItemWithTitle:@"Quit Kakaord" action:@selector(terminate:) keyEquivalent:@"q"];
    [appMenuItem setSubmenu:appMenu];

    NSMenuItem *editMenuItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:editMenuItem];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"Edit"];
    [editMenu addItemWithTitle:@"Cut" action:@selector(cut:) keyEquivalent:@"x"];
    [editMenu addItemWithTitle:@"Copy" action:@selector(copy:) keyEquivalent:@"c"];
    [editMenu addItemWithTitle:@"Paste" action:@selector(paste:) keyEquivalent:@"v"];
    [editMenu addItemWithTitle:@"Select All" action:@selector(selectAll:) keyEquivalent:@"a"];
    [editMenuItem setSubmenu:editMenu];

    NSMenuItem *channelMenuItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:channelMenuItem];
    NSMenu *channelMenu = [[NSMenu alloc] initWithTitle:@"Channel"];
    NSMenuItem *older = [[NSMenuItem alloc] initWithTitle:@"Load Older Messages" action:@selector(loadOlderMessages:) keyEquivalent:@""];
    [older setTarget:self];
    [channelMenu addItem:older];
    NSMenuItem *logout = [[NSMenuItem alloc] initWithTitle:@"Logout" action:@selector(logout:) keyEquivalent:@""];
    [logout setTarget:self];
    [channelMenu addItem:logout];
    [channelMenuItem setSubmenu:channelMenu];

    NSMenuItem *windowMenuItem = [[NSMenuItem alloc] init];
    [mainMenu addItem:windowMenuItem];
    NSMenu *windowMenu = [[NSMenu alloc] initWithTitle:@"Window"];
    [windowMenu addItemWithTitle:@"Minimize" action:@selector(performMiniaturize:) keyEquivalent:@"m"];
    [windowMenu addItemWithTitle:@"Zoom" action:@selector(performZoom:) keyEquivalent:@""];
    [windowMenu addItem:[NSMenuItem separatorItem]];
    [windowMenu addItemWithTitle:@"Bring All to Front" action:@selector(arrangeInFront:) keyEquivalent:@""];
    [windowMenuItem setSubmenu:windowMenu];

    [[NSApplication sharedApplication] setMainMenu:mainMenu];
    [[NSApplication sharedApplication] setWindowsMenu:windowMenu];
}

- (void)showLoginWindowWithStatus:(NSString *)status busy:(BOOL)busy error:(BOOL)isError
{
    if (self.loginWindowController) {
        [[self.loginWindowController window] close];
    }
    KALoginWindowController *login = [[KALoginWindowController alloc] init];
    self.loginWindowController = login;
    __weak KAAppDelegate *weakSelf = self;
    login.onSubmitToken = ^(NSString *token) {
        KAAppDelegate *strong = weakSelf;
        if (!strong) return;
        [strong.session loginWithToken:token completion:^(NSError *loginError) {
            KAAppDelegate *inner = weakSelf;
            if (!inner || !loginError) return;
            [inner.loginWindowController setBusy:NO
                                           status:[loginError localizedDescription] ?: @"Sign in failed."
                                          isError:YES];
            [inner.loginWindowController focusTokenField];
        }];
    };
    [login showWindow:nil];
    [login setBusy:busy status:status ?: @"Enter a Discord bot token." isError:isError];
    [[login window] makeKeyAndOrderFront:nil];
    [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
}

- (void)presentLoginWithError:(NSError *)error
{
    if (![NSThread isMainThread]) {
        __weak KAAppDelegate *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            KAAppDelegate *strong = weakSelf;
            if (strong) [strong presentLoginWithError:error];
        });
        return;
    }
    if (self.mainWindowController) {
        [[self.mainWindowController window] close];
        self.mainWindowController = nil;
    }
    if (!self.loginWindowController || ![[self.loginWindowController window] isVisible]) {
        [self showLoginWindowWithStatus:[error localizedDescription] ?: @"Authentication failed." busy:NO error:YES];
    } else {
        [self.loginWindowController setBusy:NO
                                      status:[error localizedDescription] ?: @"Authentication failed."
                                     isError:YES];
        [self.loginWindowController focusTokenField];
    }
}

#pragma mark - KASessionDelegate

- (void)sessionDidAuthenticate:(KASession *)session user:(KAUser *)user
{
    if (![NSThread isMainThread]) {
        __weak KAAppDelegate *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            KAAppDelegate *strong = weakSelf;
            if (strong) [strong sessionDidAuthenticate:session user:user];
        });
        return;
    }
    if (session != self.session) return;
    if (self.loginWindowController) {
        [self.loginWindowController clearTokenField];
        [[self.loginWindowController window] close];
        self.loginWindowController = nil;
    }
    if (self.mainWindowController) {
        [[self.mainWindowController window] close];
        self.mainWindowController = nil;
    }
    KAMainWindowController *mainController = [[KAMainWindowController alloc] initWithSession:session];
    self.mainWindowController = mainController;
    __weak KAAppDelegate *weakSelf = self;
    mainController.onLogout = ^{
        KAAppDelegate *strong = weakSelf;
        if (strong) [strong logout:nil];
    };
    [mainController showWindow:nil];
    [[mainController window] makeKeyAndOrderFront:nil];
    [[NSApplication sharedApplication] activateIgnoringOtherApps:YES];
    KALogInfo(@"Authenticated as %@", [user displayName] ?: @"unknown user");
}

- (void)session:(KASession *)session didFailAuthentication:(NSError *)error
{
    (void)session;
    [self presentLoginWithError:error];
}

- (void)session:(KASession *)session didWarnTokenStorage:(NSError *)error
{
    if (session != self.session) return;
    if (![NSThread isMainThread]) {
        __weak KAAppDelegate *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            KAAppDelegate *strong = weakSelf;
            if (strong) [strong session:session didWarnTokenStorage:error];
        });
        return;
    }
    NSString *detail = [error localizedDescription] ?: @"Keychain unavailable";
    KALogError(@"Keychain warning: %@", detail);
    if (!self.mainWindowController) return;
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setAlertStyle:NSWarningAlertStyle];
    [alert setMessageText:@"Signed in, but the token was not saved"];
    [alert setInformativeText:[NSString stringWithFormat:@"Kakaord could not save the token in Keychain (%@). You are signed in for this session only; enter the token again after relaunch. If the Mac login keychain is locked, unlock it in Keychain Access before signing in again.", detail]];
    [alert addButtonWithTitle:@"Continue"];
    [alert runModal];
}

- (void)sessionDidChangeConnectionState:(KASession *)session message:(NSString *)message
{
    if (session != self.session) return;
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if ([target respondsToSelector:@selector(sessionDidChangeConnectionState:message:)]) {
        [target sessionDidChangeConnectionState:session message:message];
    }
}

- (void)sessionDidLoadGuilds:(KASession *)session
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(sessionDidLoadGuilds:)]) {
        [target sessionDidLoadGuilds:session];
    }
}

- (void)session:(KASession *)session didLoadChannels:(NSArray *)channels forGuild:(NSString *)guildID
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(session:didLoadChannels:forGuild:)]) {
        [target session:session didLoadChannels:channels forGuild:guildID];
    }
}

- (void)sessionDidUpdateChannels:(KASession *)session
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(sessionDidUpdateChannels:)]) {
        [target sessionDidUpdateChannels:session];
    }
}

- (void)session:(KASession *)session didSelectChannel:(NSString *)channelID
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(session:didSelectChannel:)]) {
        [target session:session didSelectChannel:channelID];
    }
}

- (void)session:(KASession *)session didReplaceMessages:(NSArray *)messages forChannel:(NSString *)channelID
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(session:didReplaceMessages:forChannel:)]) {
        [target session:session didReplaceMessages:messages forChannel:channelID];
    }
}

- (void)session:(KASession *)session didUpsertMessage:(KAMessage *)message channelID:(NSString *)channelID
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(session:didUpsertMessage:channelID:)]) {
        [target session:session didUpsertMessage:message channelID:channelID];
    }
}

- (void)session:(KASession *)session didRemoveMessageID:(NSString *)messageID channelID:(NSString *)channelID
{
    id<KASessionDelegate> target = (id<KASessionDelegate>)self.mainWindowController;
    if (session == self.session && [target respondsToSelector:@selector(session:didRemoveMessageID:channelID:)]) {
        [target session:session didRemoveMessageID:messageID channelID:channelID];
    }
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender
{
    (void)sender;
    return YES;
}

#pragma mark - Actions

- (IBAction)logout:(id)sender
{
    (void)sender;
    if (![self.session currentUser]) {
        if (self.mainWindowController) {
            [[self.mainWindowController window] close];
            self.mainWindowController = nil;
        }
    }
    [self.session logout];
    if (self.mainWindowController) {
        [[self.mainWindowController window] close];
        self.mainWindowController = nil;
    }
    [self showLoginWindowWithStatus:@"Signed out. Enter a Discord bot token." busy:NO error:NO];
    [self.loginWindowController focusTokenField];
}

- (IBAction)loadOlderMessages:(id)sender
{
    (void)sender;
    if (self.mainWindowController) {
        [self.session loadOlderMessages];
    }
}
@end
