#import <Foundation/Foundation.h>
#import "KAModels.h"

typedef NS_ENUM(NSInteger, KASessionConnectionState) {
    KASessionConnectionStateDisconnected = 0,
    KASessionConnectionStateConnecting = 1,
    KASessionConnectionStateReady = 2,
    KASessionConnectionStateReconnecting = 3
};

@class KASession;

@protocol KASessionDelegate <NSObject>
@optional
- (void)sessionDidAuthenticate:(KASession *)session user:(KAUser *)user;
- (void)session:(KASession *)session didFailAuthentication:(NSError *)error;
- (void)session:(KASession *)session didWarnTokenStorage:(NSError *)error;
- (void)sessionDidChangeConnectionState:(KASession *)session message:(NSString *)message;
- (void)sessionDidLoadGuilds:(KASession *)session;
- (void)session:(KASession *)session didLoadChannels:(NSArray *)channels forGuild:(NSString *)guildID;
- (void)session:(KASession *)session didSelectChannel:(NSString *)channelID;
- (void)session:(KASession *)session didReplaceMessages:(NSArray *)messages forChannel:(NSString *)channelID;
- (void)session:(KASession *)session didUpsertMessage:(KAMessage *)message channelID:(NSString *)channelID;
- (void)session:(KASession *)session didRemoveMessageID:(NSString *)messageID channelID:(NSString *)channelID;
- (void)sessionDidUpdateChannels:(KASession *)session;
@end

@interface KASession : NSObject
@property (nonatomic, weak) id<KASessionDelegate> delegate;
@property (nonatomic, readonly, strong) KAUser *currentUser;
@property (nonatomic, readonly, copy) NSArray *guilds;
@property (nonatomic, readonly, copy) NSString *selectedGuildID;
@property (nonatomic, readonly, copy) NSString *selectedChannelID;
@property (nonatomic, readonly) KASessionConnectionState connectionState;
@property (nonatomic, readonly) BOOL hasStoredToken;
@property (nonatomic, readonly, strong) NSError *lastTokenStorageError;
- (instancetype)initWithDelegate:(id<KASessionDelegate>)delegate;
- (void)restoreTokenAndConnect;
- (void)loginWithToken:(NSString *)token completion:(void (^)(NSError *error))completion;
- (void)logout;
- (void)selectGuild:(NSString *)guildID completion:(void (^)(NSError *error))completion;
- (void)selectChannel:(NSString *)channelID;
- (void)loadOlderMessages;
- (void)sendMessage:(NSString *)content completion:(void (^)(NSError *error))completion;
- (NSArray *)channelsForGuild:(NSString *)guildID;
- (NSArray *)messagesForChannel:(NSString *)channelID;
@end
