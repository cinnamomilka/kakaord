#import <Foundation/Foundation.h>
#import "KAModels.h"

typedef void (^KARestObjectCompletion)(id object, NSError *error);

@interface KARestClient : NSObject
@property (nonatomic, copy) NSString *token;
- (instancetype)initWithToken:(NSString *)token;
- (void)cancelAllRequests;
- (void)requestMethod:(NSString *)method
                 path:(NSString *)path
                query:(NSDictionary *)query
                 body:(id)body
           completion:(KARestObjectCompletion)completion;
- (void)fetchCurrentUser:(void (^)(KAUser *user, NSError *error))completion;
- (void)fetchGuilds:(void (^)(NSArray *guilds, NSError *error))completion;
- (void)fetchChannelsForGuild:(NSString *)guildID
                   completion:(void (^)(NSArray *channels, NSError *error))completion;
- (void)fetchMessagesForChannel:(NSString *)channelID
                         before:(NSString *)messageID
                          limit:(NSUInteger)limit
                     completion:(void (^)(NSArray *messages, NSError *error))completion;
- (void)sendMessage:(NSString *)content
          toChannel:(NSString *)channelID
              nonce:(NSString *)nonce
         completion:(void (^)(KAMessage *message, NSError *error))completion;
@end
