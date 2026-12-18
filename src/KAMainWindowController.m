#import "KAMainWindowController.h"
#import "KALog.h"

@interface KAMessageCellView : NSTableCellView
@property (nonatomic, strong) NSTextField *headerField;
@property (nonatomic, strong) NSTextField *contentField;
- (void)configureWithMessage:(KAMessage *)message formatter:(NSDateFormatter *)formatter;
@end

@implementation KAMessageCellView

- (NSTextField *)textFieldWithFrame:(NSRect)frame font:(NSFont *)font selectable:(BOOL)selectable
{
    NSTextField *field = [[NSTextField alloc] initWithFrame:frame];
    [field setFont:font];
    [field setEditable:NO];
    [field setSelectable:selectable];
    [field setBezeled:NO];
    [field setDrawsBackground:NO];
    [[field cell] setLineBreakMode:NSLineBreakByWordWrapping];
    [[field cell] setWraps:YES];
    [[field cell] setScrollable:NO];
    return field;
}

- (instancetype)initWithFrame:(NSRect)frame
{
    self = [super initWithFrame:frame];
    if (!self) return nil;
    self.headerField = [self textFieldWithFrame:NSMakeRect(8, frame.size.height - 22, frame.size.width - 16, 18)
                                           font:[NSFont boldSystemFontOfSize:12.0]
                                     selectable:NO];
    [self.headerField setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [self.headerField setTextColor:[NSColor darkGrayColor]];
    [self addSubview:self.headerField];

    self.contentField = [self textFieldWithFrame:NSMakeRect(8, 4, frame.size.width - 16, frame.size.height - 30)
                                            font:[NSFont systemFontOfSize:13.0]
                                      selectable:YES];
    [self.contentField setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [self addSubview:self.contentField];
    return self;
}

- (void)configureWithMessage:(KAMessage *)message formatter:(NSDateFormatter *)formatter
{
    NSString *author = [[message author] displayName] ?: @"Unknown";
    NSString *timestamp = message.timestamp ? [formatter stringFromDate:message.timestamp] : @"";
    NSString *suffix = @"";
    if (message.isFailed) suffix = @"  [failed]";
    else if (message.isPending) suffix = @"  [sending]";
    else if (message.editedTimestamp) suffix = @"  (edited)";
    [self.headerField setStringValue:[NSString stringWithFormat:@"%@  %@%@", author, timestamp, suffix]];
    NSMutableString *body = [NSMutableString stringWithString:message.content ?: @""];
    if ([message.attachments count] > 0) {
        NSMutableArray *names = [NSMutableArray array];
        for (KAAttachment *attachment in message.attachments) {
            if ([attachment.filename length]) [names addObject:attachment.filename];
        }
        if ([names count] > 0) {
            if ([body length] > 0) [body appendString:@"\n"];
            [body appendFormat:@"Attachments: %@", [names componentsJoinedByString:@", "]];
        }
    }
    [self.contentField setStringValue:body];
}
@end

@interface KAMainWindowController () <NSOutlineViewDataSource, NSOutlineViewDelegate, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate, NSWindowDelegate>
@property (nonatomic, strong) KASession *session;
@property (nonatomic, strong) NSArray *guilds;
@property (nonatomic, strong) NSMutableDictionary *channelsByGuild;
@property (nonatomic, strong) NSArray *messages;
@property (nonatomic, strong) NSDateFormatter *timestampFormatter;
@property (nonatomic, strong) NSOutlineView *outlineView;
@property (nonatomic, strong) NSTableView *messageTable;
@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSTextField *composerField;
@property (nonatomic, strong) NSButton *sendButton;
@property (nonatomic, strong) NSButton *loadOlderButton;
@property (nonatomic, strong) NSButton *logoutButton;
@property (nonatomic, copy) NSString *connectionMessage;
@property (nonatomic, copy) NSString *anchorMessageID;
@property (nonatomic) BOOL programmaticSelection;
@end

@implementation KAMainWindowController

- (instancetype)initWithSession:(KASession *)session
{
    NSRect frame = NSMakeRect(0, 0, 960, 640);
    NSWindow *window = [[NSWindow alloc] initWithContentRect:frame
                                                   styleMask:(NSTitledWindowMask | NSClosableWindowMask | NSMiniaturizableWindowMask | NSResizableWindowMask)
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
    [window setTitle:@"Kakaord"];
    [window setMinSize:NSMakeSize(720, 460)];
    [window center];
    self = [super initWithWindow:window];
    if (!self) return nil;
    self.session = session;
    self.guilds = @[];
    self.channelsByGuild = [NSMutableDictionary dictionary];
    self.messages = @[];
    self.timestampFormatter = [[NSDateFormatter alloc] init];
    [self.timestampFormatter setLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"]];
    [self.timestampFormatter setDateFormat:@"yyyy-MM-dd HH:mm"];
    [window setDelegate:self];

    NSView *content = [window contentView];
    NSRect bounds = [content bounds];

    NSSplitView *splitView = [[NSSplitView alloc] initWithFrame:bounds];
    [splitView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [splitView setVertical:YES];
    [splitView setDividerStyle:NSSplitViewDividerStyleThin];

    NSView *leftView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 236, bounds.size.height)];
    [leftView setAutoresizingMask:NSViewHeightSizable];
    NSView *rightView = [[NSView alloc] initWithFrame:NSMakeRect(237, 0, bounds.size.width - 237, bounds.size.height)];
    [rightView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [splitView addSubview:leftView];
    [splitView addSubview:rightView];
    [splitView adjustSubviews];
    [splitView setPosition:236 ofDividerAtIndex:0];
    [content addSubview:splitView];

    NSScrollView *sidebarScroll = [[NSScrollView alloc] initWithFrame:[leftView bounds]];
    [sidebarScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [sidebarScroll setBorderType:NSNoBorder];
    [sidebarScroll setHasVerticalScroller:YES];
    [sidebarScroll setHasHorizontalScroller:NO];
    [sidebarScroll setAutohidesScrollers:YES];
    NSOutlineView *outlineView = [[NSOutlineView alloc] initWithFrame:NSMakeRect(0, 0, 232, 400)];
    NSTableColumn *sidebarColumn = [[NSTableColumn alloc] initWithIdentifier:@"SidebarColumn"];
    [sidebarColumn setWidth:230];
    [sidebarColumn setResizingMask:NSTableColumnAutoresizingMask];
    [outlineView addTableColumn:sidebarColumn];
    [outlineView setOutlineTableColumn:sidebarColumn];
    [outlineView setHeaderView:nil];
    [outlineView setDataSource:self];
    [outlineView setDelegate:self];
    [outlineView setRowHeight:22];
    [outlineView setIndentationPerLevel:12];
    [outlineView setAllowsMultipleSelection:NO];
    [outlineView setAllowsEmptySelection:YES];
    [outlineView setAutoresizingMask:NSViewWidthSizable];
    self.outlineView = outlineView;
    [sidebarScroll setDocumentView:outlineView];
    [leftView addSubview:sidebarScroll];

    CGFloat rightWidth = [rightView bounds].size.width;
    CGFloat rightHeight = [rightView bounds].size.height;
    NSTextField *status = [[NSTextField alloc] initWithFrame:NSMakeRect(12, rightHeight - 29, rightWidth - 202, 22)];
    [status setAutoresizingMask:(NSViewWidthSizable | NSViewMinYMargin)];
    [status setFont:[NSFont systemFontOfSize:12.0]];
    [status setEditable:NO];
    [status setSelectable:NO];
    [status setBezeled:NO];
    [status setDrawsBackground:NO];
    [[status cell] setLineBreakMode:NSLineBreakByTruncatingTail];
    [status setTextColor:[NSColor darkGrayColor]];
    self.statusLabel = status;
    [rightView addSubview:status];

    NSButton *loadOlder = [[NSButton alloc] initWithFrame:NSMakeRect(rightWidth - 182, rightHeight - 30, 86, 24)];
    [loadOlder setTitle:@"Load Older"];
    [loadOlder setBezelStyle:NSRoundedBezelStyle];
    [loadOlder setFont:[NSFont systemFontOfSize:11.0]];
    [loadOlder setTarget:self];
    [loadOlder setAction:@selector(loadOlderAction:)];
    [loadOlder setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
    [loadOlder setEnabled:NO];
    self.loadOlderButton = loadOlder;
    [rightView addSubview:loadOlder];

    NSButton *logout = [[NSButton alloc] initWithFrame:NSMakeRect(rightWidth - 88, rightHeight - 30, 76, 24)];
    [logout setTitle:@"Logout"];
    [logout setBezelStyle:NSRoundedBezelStyle];
    [logout setFont:[NSFont systemFontOfSize:11.0]];
    [logout setTarget:self];
    [logout setAction:@selector(logoutAction:)];
    [logout setAutoresizingMask:(NSViewMinXMargin | NSViewMinYMargin)];
    self.logoutButton = logout;
    [rightView addSubview:logout];

    NSScrollView *messageScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 58, rightWidth, rightHeight - 92)];
    [messageScroll setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [messageScroll setBorderType:NSNoBorder];
    [messageScroll setHasVerticalScroller:YES];
    [messageScroll setHasHorizontalScroller:NO];
    [messageScroll setAutohidesScrollers:YES];
    NSTableView *table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, rightWidth - 2, 400)];
    NSTableColumn *messageColumn = [[NSTableColumn alloc] initWithIdentifier:@"MessageColumn"];
    [messageColumn setWidth:rightWidth - 2];
    [messageColumn setResizingMask:NSTableColumnAutoresizingMask];
    [table addTableColumn:messageColumn];
    [table setHeaderView:nil];
    [table setDataSource:self];
    [table setDelegate:self];
    [table setRowHeight:54];
    [table setIntercellSpacing:NSMakeSize(0, 4)];
    [table setUsesAlternatingRowBackgroundColors:YES];
    [table setColumnAutoresizingStyle:NSTableViewLastColumnOnlyAutoresizingStyle];
    [table setAllowsMultipleSelection:NO];
    [table setAllowsEmptySelection:YES];
    [table setAutoresizingMask:NSViewWidthSizable];
    self.messageTable = table;
    [messageScroll setDocumentView:table];
    [rightView addSubview:messageScroll];

    NSTextField *composer = [[NSTextField alloc] initWithFrame:NSMakeRect(12, 13, rightWidth - 126, 32)];
    [composer setAutoresizingMask:NSViewWidthSizable];
    [[composer cell] setPlaceholderString:@"Select a channel"];
    [composer setFont:[NSFont systemFontOfSize:13.0]];
    [composer setDelegate:self];
    [composer setTarget:self];
    [composer setAction:@selector(sendMessageAction:)];
    [composer setEnabled:NO];
    self.composerField = composer;
    [rightView addSubview:composer];

    NSButton *send = [[NSButton alloc] initWithFrame:NSMakeRect(rightWidth - 104, 12, 92, 34)];
    [send setTitle:@"Send"];
    [send setBezelStyle:NSRoundedBezelStyle];
    [send setTarget:self];
    [send setAction:@selector(sendMessageAction:)];
    [send setAutoresizingMask:NSViewMinXMargin];
    [send setEnabled:NO];
    self.sendButton = send;
    [rightView addSubview:send];

    [self updateStatusLabel];
    [self reloadSidebar];
    if ([self.session.guilds count] > 0) {
        [self performSelector:@selector(loadExistingSessionData) withObject:nil afterDelay:0];
    }
    return self;
}

- (void)loadExistingSessionData
{
    [self sessionDidLoadGuilds:self.session];
}

- (NSTextField *)placeholderFieldWithFrame:(NSRect)frame
{
    NSTextField *field = [[NSTextField alloc] initWithFrame:frame];
    [field setEditable:NO];
    [field setSelectable:NO];
    [field setBezeled:NO];
    [field setDrawsBackground:NO];
    return field;
}

- (KAGuild *)guildWithID:(NSString *)guildID
{
    for (KAGuild *guild in self.guilds) {
        if ([guild.guildID isEqualToString:guildID]) return guild;
    }
    return nil;
}

- (KAChannel *)channelWithID:(NSString *)channelID
{
    if (![channelID length]) return nil;
    for (NSString *guildID in self.channelsByGuild) {
        NSArray *channels = [self.channelsByGuild objectForKey:guildID];
        for (KAChannel *channel in channels) {
            if ([channel.channelID isEqualToString:channelID]) return channel;
        }
    }
    return nil;
}

- (void)reloadSidebar
{
    [self.outlineView reloadData];
    for (KAGuild *guild in self.guilds) {
        if ([self.channelsByGuild objectForKey:guild.guildID] != nil) {
            [self.outlineView expandItem:guild];
        }
    }
    NSString *selectedChannel = self.session.selectedChannelID;
    KAChannel *channel = [self channelWithID:selectedChannel];
    if (channel) {
        for (KAGuild *guild in self.guilds) {
            NSArray *channels = [self.channelsByGuild objectForKey:guild.guildID];
            if ([channels containsObject:channel]) {
                [self.outlineView expandItem:guild];
                break;
            }
        }
        NSInteger row = [self.outlineView rowForItem:channel];
        if (row >= 0) {
            self.programmaticSelection = YES;
            [self.outlineView selectRowIndexes:[NSIndexSet indexSetWithIndex:(NSUInteger)row] byExtendingSelection:NO];
            self.programmaticSelection = NO;
        }
    }
}

- (void)selectGuildID:(NSString *)guildID
{
    if (![guildID length]) return;
    [self.statusLabel setTextColor:[NSColor darkGrayColor]];
    [self.statusLabel setStringValue:@"Loading channels..."];
    __weak KAMainWindowController *weakSelf = self;
    [self.session selectGuild:guildID completion:^(NSError *error) {
        KAMainWindowController *strong = weakSelf;
        if (!strong) return;
        if (error) {
            [strong.statusLabel setTextColor:[NSColor redColor]];
            [strong.statusLabel setStringValue:[NSString stringWithFormat:@"Could not load channels: %@", [error localizedDescription] ?: @"unknown error"]];
        } else {
            [strong updateStatusLabel];
        }
    }];
}

- (void)updateStatusLabel
{
    NSString *state = @"Disconnected";
    switch (self.session.connectionState) {
        case KASessionConnectionStateDisconnected: state = @"Disconnected"; break;
        case KASessionConnectionStateConnecting: state = @"Connecting..."; break;
        case KASessionConnectionStateReady: state = @"Connected"; break;
        case KASessionConnectionStateReconnecting: state = @"Reconnecting..."; break;
    }
    NSString *detail = [self.connectionMessage length] ? self.connectionMessage : state;
    NSString *user = [[self.session.currentUser displayName] length] ? [self.session.currentUser displayName] : @"Discord";
    [self.statusLabel setTextColor:[NSColor darkGrayColor]];
    [self.statusLabel setStringValue:[NSString stringWithFormat:@"%@ - %@", user, detail]];
}

- (void)showOlderActionState
{
    [self.loadOlderButton setEnabled:(self.session.selectedChannelID != nil && [self.messages count] > 0)];
}

- (void)updateChannelPresentation
{
    NSString *channelID = self.session.selectedChannelID;
    KAChannel *channel = [self channelWithID:channelID];
    if ([channelID length]) {
        NSString *name = [channel.name length] ? channel.name : channelID;
        [[self window] setTitle:[NSString stringWithFormat:@"Kakaord - #%@", name]];
        [[self.composerField cell] setPlaceholderString:[NSString stringWithFormat:@"Message #%@", name]];
        [self.composerField setEnabled:YES];
        [self.sendButton setEnabled:YES];
    } else {
        [[self window] setTitle:@"Kakaord"];
        [[self.composerField cell] setPlaceholderString:@"Select a channel"];
        [self.composerField setEnabled:NO];
        [self.sendButton setEnabled:NO];
    }
    [self showOlderActionState];
}

- (NSInteger)indexOfMessageID:(NSString *)messageID
{
    if (![messageID length]) return NSNotFound;
    NSUInteger index = 0;
    for (KAMessage *message in self.messages) {
        if ([message.messageID isEqualToString:messageID]) return (NSInteger)index;
        index++;
    }
    return NSNotFound;
}

- (NSString *)displayTextForMessage:(KAMessage *)message
{
    NSMutableString *body = [NSMutableString stringWithString:message.content ?: @""];
    if ([message.attachments count] > 0) {
        NSMutableArray *names = [NSMutableArray array];
        for (KAAttachment *attachment in message.attachments) {
            if ([attachment.filename length]) [names addObject:attachment.filename];
        }
        if ([names count] > 0) {
            if ([body length] > 0) [body appendString:@"\n"];
            [body appendFormat:@"Attachments: %@", [names componentsJoinedByString:@", "]];
        }
    }
    return body;
}

#pragma mark - NSOutlineView

- (NSInteger)outlineView:(NSOutlineView *)outlineView numberOfChildrenOfItem:(id)item
{
    (void)outlineView;
    if (!item) return (NSInteger)[self.guilds count];
    if ([item isKindOfClass:[KAGuild class]]) {
        NSArray *channels = [self.channelsByGuild objectForKey:[(KAGuild *)item guildID]];
        return (NSInteger)[channels count];
    }
    return 0;
}

- (id)outlineView:(NSOutlineView *)outlineView child:(NSInteger)index ofItem:(id)item
{
    (void)outlineView;
    if (!item) return [self.guilds objectAtIndex:(NSUInteger)index];
    if ([item isKindOfClass:[KAGuild class]]) {
        NSArray *channels = [self.channelsByGuild objectForKey:[(KAGuild *)item guildID]];
        return [channels objectAtIndex:(NSUInteger)index];
    }
    return nil;
}

- (BOOL)outlineView:(NSOutlineView *)outlineView isItemExpandable:(id)item
{
    (void)outlineView;
    if (![item isKindOfClass:[KAGuild class]]) return NO;
    NSArray *channels = [self.channelsByGuild objectForKey:[(KAGuild *)item guildID]];
    return [channels count] > 0;
}

- (NSView *)outlineView:(NSOutlineView *)outlineView viewForTableColumn:(NSTableColumn *)tableColumn item:(id)item
{
    (void)tableColumn;
    NSTableCellView *cell = [outlineView makeViewWithIdentifier:@"SidebarCell" owner:self];
    if (!cell) {
        cell = [[NSTableCellView alloc] initWithFrame:NSMakeRect(0, 0, 200, 20)];
        [cell setIdentifier:@"SidebarCell"];
        NSTextField *label = [self placeholderFieldWithFrame:NSMakeRect(4, 1, 192, 18)];
        [label setAutoresizingMask:NSViewWidthSizable];
        [[label cell] setLineBreakMode:NSLineBreakByTruncatingTail];
        [label setFont:[NSFont systemFontOfSize:13.0]];
        cell.textField = label;
        [cell addSubview:label];
    }
    if ([item isKindOfClass:[KAGuild class]]) {
        [cell.textField setFont:[NSFont boldSystemFontOfSize:13.0]];
        [cell.textField setStringValue:[(KAGuild *)item name] ?: @"Server"];
    } else if ([item isKindOfClass:[KAChannel class]]) {
        [cell.textField setFont:[NSFont systemFontOfSize:13.0]];
        NSString *name = [(KAChannel *)item name];
        [cell.textField setStringValue:[NSString stringWithFormat:@"# %@", [name length] ? name : @"unnamed"]];
    }
    return cell;
}

- (void)outlineViewSelectionDidChange:(NSNotification *)notification
{
    (void)notification;
    if (self.programmaticSelection) return;
    NSInteger row = [self.outlineView selectedRow];
    if (row < 0) return;
    id item = [self.outlineView itemAtRow:row];
    if ([item isKindOfClass:[KAGuild class]]) {
        [self.outlineView expandItem:item];
        [self selectGuildID:[(KAGuild *)item guildID]];
    } else if ([item isKindOfClass:[KAChannel class]]) {
        [self.session selectChannel:[(KAChannel *)item channelID]];
    }
}

#pragma mark - NSTableView

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView
{
    (void)tableView;
    return (NSInteger)[self.messages count];
}

- (CGFloat)tableView:(NSTableView *)tableView heightOfRow:(NSInteger)row
{
    if (row < 0 || row >= (NSInteger)[self.messages count]) return 48.0;
    KAMessage *message = [self.messages objectAtIndex:(NSUInteger)row];
    NSString *body = [self displayTextForMessage:message];
    CGFloat width = MAX(180.0, [tableView bounds].size.width - 36.0);
    NSRect rect = [body boundingRectWithSize:NSMakeSize(width, CGFLOAT_MAX)
                                     options:(NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading)
                                  attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:13.0]}];
    CGFloat height = ceil(rect.size.height) + 34.0;
    return MAX(48.0, MIN(height, 640.0));
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)tableColumn row:(NSInteger)row
{
    (void)tableColumn;
    if (row < 0 || row >= (NSInteger)[self.messages count]) return nil;
    KAMessageCellView *cell = [tableView makeViewWithIdentifier:@"MessageCell" owner:self];
    if (!cell) {
        cell = [[KAMessageCellView alloc] initWithFrame:NSMakeRect(0, 0, 600, 54)];
        [cell setIdentifier:@"MessageCell"];
    }
    KAMessage *message = [self.messages objectAtIndex:(NSUInteger)row];
    [cell configureWithMessage:message formatter:self.timestampFormatter];
    return cell;
}

- (void)windowDidResize:(NSNotification *)notification
{
    (void)notification;
    [self.messageTable reloadData];
}

#pragma mark - Session delegate

- (void)sessionDidLoadGuilds:(KASession *)session
{
    if (session != self.session) return;
    self.guilds = [session.guilds copy] ?: @[];
    NSMutableSet *ids = [NSMutableSet set];
    for (KAGuild *guild in self.guilds) [ids addObject:guild.guildID];
    NSArray *keys = [self.channelsByGuild allKeys];
    for (NSString *key in keys) {
        if (![ids containsObject:key]) [self.channelsByGuild removeObjectForKey:key];
    }
    [self reloadSidebar];
    if ([self.guilds count] > 0 && ![session.selectedGuildID length]) {
        KAGuild *first = [self.guilds objectAtIndex:0];
        [self selectGuildID:first.guildID];
    }
}

- (void)session:(KASession *)session didLoadChannels:(NSArray *)channels forGuild:(NSString *)guildID
{
    if (session != self.session) return;
    NSMutableArray *textChannels = [NSMutableArray array];
    for (KAChannel *channel in channels) {
        if ([channel isTextChannel]) [textChannels addObject:channel];
    }
    [self.channelsByGuild setObject:[textChannels copy] forKey:guildID];
    [self reloadSidebar];
    KAGuild *guild = [self guildWithID:guildID];
    if (guild) [self.outlineView expandItem:guild];
    if ([session.selectedGuildID isEqualToString:guildID]) {
        if (![session.selectedChannelID length] && [textChannels count] > 0) {
            KAChannel *first = [textChannels objectAtIndex:0];
            [session selectChannel:first.channelID];
        } else {
            [self updateChannelPresentation];
        }
    }
}

- (void)sessionDidUpdateChannels:(KASession *)session
{
    if (session != self.session) return;
    [self reloadSidebar];
    [self updateChannelPresentation];
}

- (void)session:(KASession *)session didSelectChannel:(NSString *)channelID
{
    if (session != self.session) return;
    self.anchorMessageID = nil;
    if ([channelID length]) {
        self.messages = [[session messagesForChannel:channelID] copy] ?: @[];
    } else {
        self.messages = @[];
    }
    [self.messageTable reloadData];
    [self updateChannelPresentation];
    if ([self.messages count] > 0) {
        [self.messageTable scrollRowToVisible:(NSInteger)[self.messages count] - 1];
    }
    [self reloadSidebar];
}

- (void)session:(KASession *)session didReplaceMessages:(NSArray *)messages forChannel:(NSString *)channelID
{
    if (session != self.session || ![session.selectedChannelID isEqualToString:channelID]) return;
    self.messages = [messages copy] ?: @[];
    [self.messageTable reloadData];
    [self showOlderActionState];
    if ([self.anchorMessageID length]) {
        NSInteger anchor = [self indexOfMessageID:self.anchorMessageID];
        if (anchor != NSNotFound) [self.messageTable scrollRowToVisible:anchor];
        else if ([self.messages count] > 0) [self.messageTable scrollRowToVisible:(NSInteger)[self.messages count] - 1];
        self.anchorMessageID = nil;
    } else if ([self.messages count] > 82) {
        [self.messageTable scrollRowToVisible:0];
    } else if ([self.messages count] > 0) {
        [self.messageTable scrollRowToVisible:(NSInteger)[self.messages count] - 1];
    }
}

- (void)session:(KASession *)session didUpsertMessage:(KAMessage *)message channelID:(NSString *)channelID
{
    if (session != self.session || ![session.selectedChannelID isEqualToString:channelID]) return;
    (void)message;
    self.anchorMessageID = nil;
    self.messages = [[session messagesForChannel:channelID] copy] ?: @[];
    [self.messageTable reloadData];
    [self showOlderActionState];
    if ([self.messages count] > 0) {
        [self.messageTable scrollRowToVisible:(NSInteger)[self.messages count] - 1];
    }
}

- (void)session:(KASession *)session didRemoveMessageID:(NSString *)messageID channelID:(NSString *)channelID
{
    if (session != self.session || ![session.selectedChannelID isEqualToString:channelID]) return;
    (void)messageID;
    self.messages = [[session messagesForChannel:channelID] copy] ?: @[];
    [self.messageTable reloadData];
    [self showOlderActionState];
}

- (void)sessionDidChangeConnectionState:(KASession *)session message:(NSString *)message
{
    if (session != self.session) return;
    self.connectionMessage = message;
    [self updateStatusLabel];
}

#pragma mark - Actions

- (void)sendMessageAction:(id)sender
{
    (void)sender;
    if (![self.session.selectedChannelID length]) return;
    NSString *text = [[self.composerField stringValue] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([text length] == 0) return;
    [self.composerField setEnabled:NO];
    [self.sendButton setEnabled:NO];
    __weak KAMainWindowController *weakSelf = self;
    [self.session sendMessage:text completion:^(NSError *error) {
        KAMainWindowController *strong = weakSelf;
        if (!strong) return;
        [strong.composerField setEnabled:(strong.session.selectedChannelID != nil)];
        [strong.sendButton setEnabled:(strong.session.selectedChannelID != nil)];
        if (error) {
            [strong.statusLabel setTextColor:[NSColor redColor]];
            [strong.statusLabel setStringValue:[NSString stringWithFormat:@"Send failed: %@", [error localizedDescription] ?: @"unknown error"]];
        } else {
            [strong.composerField setStringValue:@""];
            [strong updateStatusLabel];
        }
    }];
}

- (void)loadOlderAction:(id)sender
{
    (void)sender;
    if ([self.messages count] == 0) return;
    KAMessage *oldest = [self.messages objectAtIndex:0];
    self.anchorMessageID = oldest.messageID;
    [self.session loadOlderMessages];
}

- (void)logoutAction:(id)sender
{
    (void)sender;
    if (self.onLogout) self.onLogout();
}
@end
