#import "KASession.h"
#import "KAKeychain.h"
#import "KARestClient.h"
#import "KAGateway.h"
#import "KALog.h"
#import <stdlib.h>

static NSError *KASessionError(KAKakaordErrorCode code, NSString *message)
{
    return [NSError errorWithDomain:KAKakaordErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Kakaord session error"}];
}

static unsigned long long KAMessageIDNumber(NSString *identifier)
{
    if (![identifier isKindOfClass:[NSString class]] || [identifier length] == 0) return 0;
    return strtoull([identifier UTF8String], NULL, 10);
}

static NSArray *KASortedUniqueMessages(NSArray *messages)
{
    NSArray *sorted = [messages sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
        unsigned long long a = KAMessageIDNumber([left messageID]);
        unsigned long long b = KAMessageIDNumber([right messageID]);
        if (a < b) return NSOrderedAscending;
        if (a > b) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray *unique = [NSMutableArray arrayWithCapacity:[sorted count]];
    NSMutableSet *seen = [NSMutableSet setWithCapacity:[sorted count]];
    for (KAMessage *message in sorted) {
        NSString *identifier = message.messageID;
        if (![identifier length] || [seen containsObject:identifier]) continue;
        [seen addObject:identifier];
        [unique addObject:message];
    }
    return [unique copy];
}

static NSArray *KASortedChannels(NSArray *channels)
{
    return [channels sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
        KAChannel *a = left;
        KAChannel *b = right;
        if (a.position < b.position) return NSOrderedAscending;
        if (a.position > b.position) return NSOrderedDescending;
        return [a.name localizedCaseInsensitiveCompare:b.name];
    }];
}

static NSInteger KAIndexOfMessage(NSArray *messages, NSString *messageID)
{
    NSUInteger index = 0;
    for (KAMessage *message in messages) {
        if ([message.messageID isEqualToString:messageID]) return (NSInteger)index;
        index++;
    }
    return NSNotFound;
}

static NSInteger KAIndexOfChannel(NSArray *channels, NSString *channelID)
{
    NSUInteger index = 0;
    for (KAChannel *channel in channels) {
        if ([channel.channelID isEqualToString:channelID]) return (NSInteger)index;
        index++;
    }
    return NSNotFound;
}

@interface KASession () <KAGatewayDelegate>
@property (nonatomic, readwrite, strong) KAUser *currentUser;
@property (nonatomic, readwrite, copy) NSArray *guilds;
@property (nonatomic, readwrite, copy) NSString *selectedGuildID;
@property (nonatomic, readwrite, copy) NSString *selectedChannelID;
@property (nonatomic, readwrite) KASessionConnectionState connectionState;
@property (nonatomic, strong) KARestClient *restClient;
@property (nonatomic, strong) KAGateway *gateway;
@property (nonatomic, strong) NSMutableDictionary *channelsByGuild;
@property (nonatomic, strong) NSMutableDictionary *messagesByChannel;
@property (nonatomic, strong) NSMutableDictionary *messageLoadGenerations;
@property (nonatomic) NSUInteger guildLoadGeneration;
@property (nonatomic) NSUInteger loginGeneration;
@property (nonatomic) BOOL loadingOlderMessages;
@property (nonatomic) BOOL authenticated;
@property (nonatomic, readwrite, strong) NSError *lastTokenStorageError;
@end

@implementation KASession

- (instancetype)initWithDelegate:(id<KASessionDelegate>)delegate
{
    self = [super init];
    if (!self) return nil;
    _delegate = delegate;
    _guilds = @[];
    _channelsByGuild = [NSMutableDictionary dictionary];
    _messagesByChannel = [NSMutableDictionary dictionary];
    _messageLoadGenerations = [NSMutableDictionary dictionary];
    _connectionState = KASessionConnectionStateDisconnected;
    return self;
}

- (void)dealloc
{
    [_restClient cancelAllRequests];
    [_gateway disconnect];
}

- (BOOL)hasStoredToken
{
    NSString *token = [KAKeychain tokenWithError:NULL];
    return [token isKindOfClass:[NSString class]] && [token length] > 0;
}

- (void)notifyAuthenticate:(KAUser *)user
{
    if ([self.delegate respondsToSelector:@selector(sessionDidAuthenticate:user:)]) {
        [self.delegate sessionDidAuthenticate:self user:user];
    }
}

- (void)notifyAuthenticationFailure:(NSError *)error
{
    if ([self.delegate respondsToSelector:@selector(session:didFailAuthentication:)]) {
        [self.delegate session:self didFailAuthentication:error];
    }
}

- (void)notifyTokenStorageWarning:(NSError *)error
{
    if ([self.delegate respondsToSelector:@selector(session:didWarnTokenStorage:)]) {
        [self.delegate session:self didWarnTokenStorage:error];
    }
}

- (void)notifyConnectionStateMessage:(NSString *)message
{
    if ([self.delegate respondsToSelector:@selector(sessionDidChangeConnectionState:message:)]) {
        [self.delegate sessionDidChangeConnectionState:self message:message ?: @""];
    }
}

- (void)restoreTokenAndConnect
{
    NSError *error = nil;
    NSString *token = [KAKeychain tokenWithError:&error];
    if (error) {
        KALogError(@"Keychain token read unavailable: %@", [error localizedDescription] ?: @"unknown error");
        self.lastTokenStorageError = error;
        self.connectionState = KASessionConnectionStateDisconnected;
        return;
    }
    if (![token isKindOfClass:[NSString class]] || [token length] == 0) {
        self.connectionState = KASessionConnectionStateDisconnected;
        return;
    }
    [self loginWithToken:token completion:nil];
}

- (void)loginWithToken:(NSString *)token completion:(void (^)(NSError *error))completion
{
    NSString *trimmed = [[token isKindOfClass:[NSString class]] ? token : @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        NSError *error = KASessionError(KAKakaordErrorNotAuthenticated, @"Enter a Discord bot token.");
        [self notifyAuthenticationFailure:error];
        if (completion) completion(error);
        return;
    }
    self.loginGeneration++;
    NSUInteger generation = self.loginGeneration;
    KARestClient *client = [[KARestClient alloc] initWithToken:trimmed];
    __weak KASession *weakSelf = self;
    [client fetchCurrentUser:^(KAUser *user, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong || generation != strong.loginGeneration) return;
        if (error || !user) {
            NSError *failure = error ?: KASessionError(KAKakaordErrorInvalidResponse, @"Discord did not return the bot account.");
            [strong notifyAuthenticationFailure:failure];
            if (completion) completion(failure);
            return;
        }
        NSError *keychainError = nil;
        BOOL storedToken = [KAKeychain storeToken:trimmed error:&keychainError];
        strong.lastTokenStorageError = storedToken ? nil : (keychainError ?: KASessionError(KAKakaordErrorInvalidResponse, @"Could not save the token in Keychain."));
        if (!storedToken) {
            KALogError(@"Token validated, but Keychain storage is unavailable; continuing for this session: %@", [strong.lastTokenStorageError localizedDescription] ?: @"unknown error");
        }
        [strong.gateway disconnect];
        strong.restClient = client;
        strong.currentUser = user;
        strong.authenticated = YES;
        strong.selectedGuildID = nil;
        strong.selectedChannelID = nil;
        strong.guilds = @[];
        [strong.channelsByGuild removeAllObjects];
        [strong.messagesByChannel removeAllObjects];
        [strong.messageLoadGenerations removeAllObjects];
        strong.gateway = [[KAGateway alloc] initWithToken:trimmed delegate:strong];
        strong.connectionState = KASessionConnectionStateConnecting;
        [strong notifyConnectionStateMessage:@"Connecting to Gateway"];
        [strong.gateway connect];
        [strong reloadGuilds];
        [strong notifyAuthenticate:user];
        if (!storedToken && strong.lastTokenStorageError) {
            [strong notifyTokenStorageWarning:strong.lastTokenStorageError];
        }
        if (completion) completion(nil);
    }];
}

- (void)reloadGuilds
{
    if (!self.restClient) return;
    self.guildLoadGeneration++;
    NSUInteger generation = self.guildLoadGeneration;
    __weak KASession *weakSelf = self;
    [self.restClient fetchGuilds:^(NSArray *guilds, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong || generation != strong.guildLoadGeneration) return;
        if (error) {
            KALogError(@"Failed to load guilds: %@", [error localizedDescription]);
            return;
        }
        NSArray *sorted = [guilds sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
            return [[left name] localizedCaseInsensitiveCompare:[right name]];
        }];
        strong.guilds = sorted ?: @[];
        if ([strong.delegate respondsToSelector:@selector(sessionDidLoadGuilds:)]) {
            [strong.delegate sessionDidLoadGuilds:strong];
        }
    }];
}

- (void)logout
{
    self.loginGeneration++;
    self.guildLoadGeneration++;
    self.authenticated = NO;
    self.lastTokenStorageError = nil;
    [self.restClient cancelAllRequests];
    self.restClient = nil;
    [self.gateway disconnect];
    self.gateway = nil;
    [KAKeychain removeTokenWithError:NULL];
    self.currentUser = nil;
    self.guilds = @[];
    self.selectedGuildID = nil;
    self.selectedChannelID = nil;
    [self.channelsByGuild removeAllObjects];
    [self.messagesByChannel removeAllObjects];
    [self.messageLoadGenerations removeAllObjects];
    self.loadingOlderMessages = NO;
    self.connectionState = KASessionConnectionStateDisconnected;
    [self notifyConnectionStateMessage:@"Signed out"];
}

- (void)selectGuild:(NSString *)guildID completion:(void (^)(NSError *error))completion
{
    if (![guildID isKindOfClass:[NSString class]] || [guildID length] == 0) {
        NSError *error = KASessionError(KAKakaordErrorInvalidResponse, @"No guild selected.");
        if (completion) completion(error);
        return;
    }
    if (!self.restClient) {
        NSError *error = KASessionError(KAKakaordErrorNotAuthenticated, @"Sign in before loading a guild.");
        if (completion) completion(error);
        return;
    }
    self.guildLoadGeneration++;
    NSUInteger generation = self.guildLoadGeneration;
    __weak KASession *weakSelf = self;
    [self.restClient fetchChannelsForGuild:guildID completion:^(NSArray *channels, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong || generation != strong.guildLoadGeneration) return;
        if (error) {
            KALogError(@"Failed to load channels for guild: %@", [error localizedDescription]);
            if (completion) completion(error);
            return;
        }
        NSArray *sorted = KASortedChannels(channels ?: @[]);
        [strong.channelsByGuild setObject:sorted forKey:guildID];
        strong.selectedGuildID = guildID;
        if (strong.selectedChannelID && KAIndexOfChannel(sorted, strong.selectedChannelID) == NSNotFound) {
            strong.selectedChannelID = nil;
            strong.loadingOlderMessages = NO;
        }
        if ([strong.delegate respondsToSelector:@selector(session:didLoadChannels:forGuild:)]) {
            [strong.delegate session:strong didLoadChannels:sorted forGuild:guildID];
        }
        if ([strong.delegate respondsToSelector:@selector(sessionDidUpdateChannels:)]) {
            [strong.delegate sessionDidUpdateChannels:strong];
        }
        if (completion) completion(nil);
    }];
}

- (NSArray *)channelsForGuild:(NSString *)guildID
{
    NSArray *channels = [self.channelsByGuild objectForKey:guildID];
    return channels ?: @[];
}

- (NSArray *)messagesForChannel:(NSString *)channelID
{
    NSArray *messages = [self.messagesByChannel objectForKey:channelID];
    return messages ?: @[];
}

- (void)selectChannel:(NSString *)channelID
{
    if (![channelID isKindOfClass:[NSString class]] || [channelID length] == 0) return;
    if (!self.restClient) return;
    self.selectedChannelID = channelID;
    self.loadingOlderMessages = NO;
    NSUInteger generation = [[self.messageLoadGenerations objectForKey:channelID] unsignedIntegerValue] + 1;
    [self.messageLoadGenerations setObject:@(generation) forKey:channelID];
    if ([self.delegate respondsToSelector:@selector(session:didSelectChannel:)]) {
        [self.delegate session:self didSelectChannel:channelID];
    }
    __weak KASession *weakSelf = self;
    [self.restClient fetchMessagesForChannel:channelID before:nil limit:50 completion:^(NSArray *messages, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong) return;
        NSUInteger current = [[strong.messageLoadGenerations objectForKey:channelID] unsignedIntegerValue];
        if (current != generation || ![strong.selectedChannelID isEqualToString:channelID]) return;
        if (error) {
            KALogError(@"Failed to load channel history: %@", [error localizedDescription]);
            return;
        }
        NSArray *sorted = KASortedUniqueMessages(messages ?: @[]);
        [strong.messagesByChannel setObject:sorted forKey:channelID];
        if ([strong.delegate respondsToSelector:@selector(session:didReplaceMessages:forChannel:)]) {
            [strong.delegate session:strong didReplaceMessages:sorted forChannel:channelID];
        }
    }];
}

- (void)loadOlderMessages
{
    if (self.loadingOlderMessages || !self.restClient) return;
    NSString *channelID = self.selectedChannelID;
    NSArray *existing = [self.messagesByChannel objectForKey:channelID];
    if (![channelID length] || [existing count] == 0) return;
    KAMessage *oldest = [existing objectAtIndex:0];
    NSUInteger generation = [[self.messageLoadGenerations objectForKey:channelID] unsignedIntegerValue];
    self.loadingOlderMessages = YES;
    __weak KASession *weakSelf = self;
    [self.restClient fetchMessagesForChannel:channelID before:oldest.messageID limit:50 completion:^(NSArray *messages, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong) return;
        strong.loadingOlderMessages = NO;
        NSUInteger current = [[strong.messageLoadGenerations objectForKey:channelID] unsignedIntegerValue];
        if (error || current != generation || ![strong.selectedChannelID isEqualToString:channelID]) {
            if (error) KALogError(@"Failed to load older messages: %@", [error localizedDescription]);
            return;
        }
        NSArray *currentMessages = [strong.messagesByChannel objectForKey:channelID] ?: @[];
        NSMutableArray *combined = [NSMutableArray arrayWithArray:currentMessages];
        [combined addObjectsFromArray:(messages ?: @[])];
        NSArray *sorted = KASortedUniqueMessages(combined);
        [strong.messagesByChannel setObject:sorted forKey:channelID];
        if ([strong.delegate respondsToSelector:@selector(session:didReplaceMessages:forChannel:)]) {
            [strong.delegate session:strong didReplaceMessages:sorted forChannel:channelID];
        }
    }];
}

- (void)sendMessage:(NSString *)content completion:(void (^)(NSError *error))completion
{
    NSString *trimmed = [[content isKindOfClass:[NSString class]] ? content : @"" stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([trimmed length] == 0) {
        if (completion) completion(KASessionError(KAKakaordErrorInvalidResponse, @"Message cannot be empty."));
        return;
    }
    if ([trimmed length] > 2000) {
        if (completion) completion(KASessionError(KAKakaordErrorInvalidResponse, @"Message must be 2000 characters or fewer."));
        return;
    }
    NSString *channelID = self.selectedChannelID;
    if (![channelID length] || !self.restClient) {
        if (completion) completion(KASessionError(KAKakaordErrorNotAuthenticated, @"Select a channel and sign in before sending."));
        return;
    }
    NSString *rawNonce = [[[NSUUID UUID] UUIDString] stringByReplacingOccurrencesOfString:@"-" withString:@""];
    NSString *nonce = [rawNonce substringToIndex:MIN((NSUInteger)25, [rawNonce length])];
    __weak KASession *weakSelf = self;
    [self.restClient sendMessage:trimmed toChannel:channelID nonce:nonce completion:^(KAMessage *message, NSError *error) {
        KASession *strong = weakSelf;
        if (!strong) return;
        if (error || !message) {
            NSError *failure = error ?: KASessionError(KAKakaordErrorInvalidResponse, @"Discord did not return the sent message.");
            KALogError(@"Failed to send message: %@", [failure localizedDescription]);
            if (completion) completion(failure);
            return;
        }
        if (![message.channelID length]) message.channelID = channelID;
        [strong upsertMessage:message notifyDelegate:YES];
        if (completion) completion(nil);
    }];
}

- (void)upsertMessage:(KAMessage *)message notifyDelegate:(BOOL)notify
{
    if (!message || ![message.messageID length] || ![message.channelID length]) return;
    NSString *channelID = message.channelID;
    NSArray *existing = [self.messagesByChannel objectForKey:channelID];
    if (!existing && ![channelID isEqualToString:self.selectedChannelID]) return;
    NSMutableArray *list = existing ? [existing mutableCopy] : [NSMutableArray array];
    NSInteger index = KAIndexOfMessage(list, message.messageID);
    if (index == NSNotFound) [list addObject:message];
    else [list replaceObjectAtIndex:(NSUInteger)index withObject:message];
    NSArray *sorted = KASortedUniqueMessages(list);
    [self.messagesByChannel setObject:sorted forKey:channelID];
    if (notify && [self.delegate respondsToSelector:@selector(session:didUpsertMessage:channelID:)]) {
        [self.delegate session:self didUpsertMessage:message channelID:channelID];
    }
}

- (NSString *)guildIDForChannelID:(NSString *)channelID
{
    for (NSString *guildID in self.channelsByGuild) {
        NSArray *channels = [self.channelsByGuild objectForKey:guildID];
        if (KAIndexOfChannel(channels, channelID) != NSNotFound) return guildID;
    }
    return nil;
}

- (void)applyChannelUpdate:(NSDictionary *)data removed:(BOOL)removed
{
    if (![data isKindOfClass:[NSDictionary class]]) return;
    NSString *channelID = [data objectForKey:@"id"];
    if (![channelID isKindOfClass:[NSString class]]) return;
    NSString *guildID = [data objectForKey:@"guild_id"];
    if (![guildID isKindOfClass:[NSString class]]) guildID = [self guildIDForChannelID:channelID];
    if (![guildID isKindOfClass:[NSString class]]) return;
    NSArray *existing = [self.channelsByGuild objectForKey:guildID];
    if (!existing && !removed) return;
    NSMutableArray *channels = existing ? [existing mutableCopy] : [NSMutableArray array];
    NSInteger index = KAIndexOfChannel(channels, channelID);
    if (removed) {
        if (index != NSNotFound) [channels removeObjectAtIndex:(NSUInteger)index];
        if ([self.selectedChannelID isEqualToString:channelID]) {
            self.selectedChannelID = nil;
            self.loadingOlderMessages = NO;
            if ([self.delegate respondsToSelector:@selector(session:didSelectChannel:)]) {
                [self.delegate session:self didSelectChannel:nil];
            }
            if ([self.delegate respondsToSelector:@selector(session:didReplaceMessages:forChannel:)]) {
                [self.delegate session:self didReplaceMessages:@[] forChannel:channelID];
            }
        }
        [self.messagesByChannel removeObjectForKey:channelID];
    } else {
        NSError *error = nil;
        KAChannel *channel = [KAChannel channelFromJSON:data guildID:guildID error:&error];
        if (!channel) return;
        if (index == NSNotFound) [channels addObject:channel];
        else [channels replaceObjectAtIndex:(NSUInteger)index withObject:channel];
    }
    NSArray *sorted = KASortedChannels(channels);
    [self.channelsByGuild setObject:sorted forKey:guildID];
    if ([self.delegate respondsToSelector:@selector(session:didLoadChannels:forGuild:)]) {
        [self.delegate session:self didLoadChannels:sorted forGuild:guildID];
    }
    if ([self.delegate respondsToSelector:@selector(sessionDidUpdateChannels:)]) {
        [self.delegate sessionDidUpdateChannels:self];
    }
}

- (void)gateway:(KAGateway *)gateway didChangeStatus:(KAGatewayStatus)status message:(NSString *)message
{
    (void)gateway;
    switch (status) {
        case KAGatewayStatusDisconnected:
            self.connectionState = KASessionConnectionStateDisconnected;
            break;
        case KAGatewayStatusConnecting:
            self.connectionState = KASessionConnectionStateConnecting;
            break;
        case KAGatewayStatusConnected:
            self.connectionState = KASessionConnectionStateReady;
            break;
        case KAGatewayStatusReconnecting:
            self.connectionState = KASessionConnectionStateReconnecting;
            break;
    }
    [self notifyConnectionStateMessage:message];
}

- (void)gateway:(KAGateway *)gateway didDispatch:(NSString *)eventName data:(NSDictionary *)data sequence:(NSNumber *)sequence
{
    (void)gateway;
    (void)sequence;
    if (![eventName isKindOfClass:[NSString class]] || ![data isKindOfClass:[NSDictionary class]]) return;
    if ([eventName isEqualToString:@"READY"]) {
        id userJSON = [data objectForKey:@"user"];
        if (userJSON) {
            NSError *error = nil;
            KAUser *user = [KAUser userFromJSON:userJSON error:&error];
            if (user) self.currentUser = user;
        }
    } else if ([eventName isEqualToString:@"MESSAGE_CREATE"]) {
        NSString *channelID = [data objectForKey:@"channel_id"];
        NSString *guildID = [data objectForKey:@"guild_id"];
        if (![guildID isKindOfClass:[NSString class]]) guildID = [self guildIDForChannelID:channelID];
        NSError *error = nil;
        KAMessage *message = [KAMessage messageFromJSON:data channelID:channelID guildID:guildID error:&error];
        if (message) [self upsertMessage:message notifyDelegate:YES];
        else KALogError(@"Ignored MESSAGE_CREATE payload: %@", [error localizedDescription]);
    } else if ([eventName isEqualToString:@"MESSAGE_UPDATE"]) {
        NSString *channelID = [data objectForKey:@"channel_id"];
        if (![channelID isKindOfClass:[NSString class]]) return;
        NSString *guildID = [data objectForKey:@"guild_id"];
        if (![guildID isKindOfClass:[NSString class]]) guildID = [self guildIDForChannelID:channelID];
        NSError *error = nil;
        KAMessage *message = [KAMessage messageFromJSON:data channelID:channelID guildID:guildID error:&error];
        if (!message) {
            NSString *messageID = [data objectForKey:@"id"];
            NSArray *existing = [self.messagesByChannel objectForKey:channelID];
            NSInteger index = KAIndexOfMessage(existing, messageID);
            if (index != NSNotFound) {
                message = [existing objectAtIndex:(NSUInteger)index];
                id content = [data objectForKey:@"content"];
                if ([content isKindOfClass:[NSString class]]) message.content = content;
                id edited = [data objectForKey:@"edited_timestamp"];
                if ([edited isKindOfClass:[NSString class]]) message.editedTimestamp = KAParseISOTimestamp(edited);
            }
        }
        if (message) [self upsertMessage:message notifyDelegate:YES];
        else KALogError(@"Ignored MESSAGE_UPDATE payload: %@", [error localizedDescription]);
    } else if ([eventName isEqualToString:@"MESSAGE_DELETE"]) {
        NSString *channelID = [data objectForKey:@"channel_id"];
        NSString *messageID = [data objectForKey:@"id"];
        if (![channelID isKindOfClass:[NSString class]] || ![messageID isKindOfClass:[NSString class]]) return;
        NSArray *existing = [self.messagesByChannel objectForKey:channelID];
        NSMutableArray *updated = existing ? [existing mutableCopy] : nil;
        NSInteger index = KAIndexOfMessage(updated, messageID);
        if (index != NSNotFound) [updated removeObjectAtIndex:(NSUInteger)index];
        if (updated) [self.messagesByChannel setObject:[updated copy] forKey:channelID];
        if ([self.delegate respondsToSelector:@selector(session:didRemoveMessageID:channelID:)]) {
            [self.delegate session:self didRemoveMessageID:messageID channelID:channelID];
        }
    } else if ([eventName isEqualToString:@"CHANNEL_CREATE"] || [eventName isEqualToString:@"CHANNEL_UPDATE"]) {
        [self applyChannelUpdate:data removed:NO];
    } else if ([eventName isEqualToString:@"CHANNEL_DELETE"]) {
        [self applyChannelUpdate:data removed:YES];
    } else if ([eventName isEqualToString:@"GUILD_CREATE"] || [eventName isEqualToString:@"GUILD_UPDATE"]) {
        NSError *error = nil;
        KAGuild *guild = [KAGuild guildFromJSON:data error:&error];
        if (guild) {
            NSMutableArray *guilds = [self.guilds mutableCopy];
            NSInteger index = NSNotFound;
            NSUInteger i = 0;
            for (KAGuild *existing in guilds) {
                if ([existing.guildID isEqualToString:guild.guildID]) { index = (NSInteger)i; break; }
                i++;
            }
            if (index == NSNotFound) [guilds addObject:guild];
            else [guilds replaceObjectAtIndex:(NSUInteger)index withObject:guild];
            self.guilds = [guilds sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
                return [[left name] localizedCaseInsensitiveCompare:[right name]];
            }];
            if ([self.delegate respondsToSelector:@selector(sessionDidLoadGuilds:)]) {
                [self.delegate sessionDidLoadGuilds:self];
            }
        }
    } else if ([eventName isEqualToString:@"GUILD_DELETE"]) {
        NSString *guildID = [data objectForKey:@"id"];
        if (![guildID isKindOfClass:[NSString class]]) return;
        NSMutableArray *guilds = [self.guilds mutableCopy];
        NSPredicate *predicate = [NSPredicate predicateWithFormat:@"guildID != %@", guildID];
        self.guilds = [guilds filteredArrayUsingPredicate:predicate];
        [self.channelsByGuild removeObjectForKey:guildID];
        if ([self.selectedGuildID isEqualToString:guildID]) {
            self.selectedGuildID = nil;
            self.selectedChannelID = nil;
        }
        if ([self.delegate respondsToSelector:@selector(sessionDidLoadGuilds:)]) {
            [self.delegate sessionDidLoadGuilds:self];
        }
        if ([self.delegate respondsToSelector:@selector(sessionDidUpdateChannels:)]) {
            [self.delegate sessionDidUpdateChannels:self];
        }
    }
}

- (void)gateway:(KAGateway *)gateway didFailWithError:(NSError *)error fatal:(BOOL)fatal
{
    (void)gateway;
    KALogError(@"Gateway error%@: %@", fatal ? @" (fatal)" : @"", [error localizedDescription]);
    if (fatal) {
        self.connectionState = KASessionConnectionStateDisconnected;
        [self notifyAuthenticationFailure:error];
    } else {
        [self notifyConnectionStateMessage:[error localizedDescription]];
    }
}
@end
