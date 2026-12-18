#import <Foundation/Foundation.h>

extern NSString * const KAKakaordErrorDomain;

typedef NS_ENUM(NSInteger, KAKakaordErrorCode) {
    KAKakaordErrorInvalidResponse = 1,
    KAKakaordErrorHTTP = 2,
    KAKakaordErrorMissingField = 3,
    KAKakaordErrorNotAuthenticated = 4,
    KAKakaordErrorUnsupported = 5,
    KAKakaordErrorRateLimited = 6,
    KAKakaordErrorCancelled = 7
};

@interface KAUser : NSObject
@property (nonatomic, copy) NSString *userID;
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *discriminator;
@property (nonatomic, copy) NSString *avatar;
@property (nonatomic) BOOL bot;
+ (instancetype)userFromJSON:(id)json error:(NSError **)error;
- (NSString *)displayName;
@end

@interface KAGuild : NSObject
@property (nonatomic, copy) NSString *guildID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *icon;
+ (instancetype)guildFromJSON:(id)json error:(NSError **)error;
@end

@interface KAChannel : NSObject
@property (nonatomic, copy) NSString *channelID;
@property (nonatomic, copy) NSString *guildID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic) NSInteger type;
@property (nonatomic) NSInteger position;
@property (nonatomic, copy) NSString *parentID;
+ (instancetype)channelFromJSON:(id)json guildID:(NSString *)guildID error:(NSError **)error;
- (BOOL)isTextChannel;
@end

@interface KAAttachment : NSObject
@property (nonatomic, copy) NSString *attachmentID;
@property (nonatomic, copy) NSString *filename;
@property (nonatomic, copy) NSString *urlString;
@property (nonatomic, copy) NSString *proxyURLString;
@property (nonatomic, copy) NSString *contentType;
@property (nonatomic) long long size;
+ (instancetype)attachmentFromJSON:(id)json error:(NSError **)error;
@end

@interface KAMessage : NSObject
@property (nonatomic, copy) NSString *messageID;
@property (nonatomic, copy) NSString *channelID;
@property (nonatomic, copy) NSString *guildID;
@property (nonatomic, strong) KAUser *author;
@property (nonatomic, copy) NSString *content;
@property (nonatomic, strong) NSDate *timestamp;
@property (nonatomic, strong) NSDate *editedTimestamp;
@property (nonatomic, copy) NSArray *attachments;
@property (nonatomic) BOOL isPending;
@property (nonatomic) BOOL isFailed;
+ (instancetype)messageFromJSON:(id)json channelID:(NSString *)channelID guildID:(NSString *)guildID error:(NSError **)error;
@end

NSDate *KAParseISOTimestamp(NSString *string);
