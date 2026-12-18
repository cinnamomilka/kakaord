#import "KAModels.h"

NSString * const KAKakaordErrorDomain = @"KAKakaordErrorDomain";

static NSError *KAModelError(KAKakaordErrorCode code, NSString *message)
{
    return [NSError errorWithDomain:KAKakaordErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"Invalid Discord payload"}];
}

static NSString *KARequiredString(NSDictionary *object, NSString *key, NSError **error)
{
    id value = [object objectForKey:key];
    if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
        return value;
    }
    if (error) {
        *error = KAModelError(KAKakaordErrorMissingField,
                              [NSString stringWithFormat:@"Missing or invalid string field '%@'", key]);
    }
    return nil;
}

static NSString *KAOptionalString(NSDictionary *object, NSString *key)
{
    id value = [object objectForKey:key];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

NSDate *KAParseISOTimestamp(NSString *string)
{
    if (![string isKindOfClass:[NSString class]] || [string length] == 0) return nil;
    NSArray *formats = @[@"yyyy-MM-dd'T'HH:mm:ss.SSSSSSZZZZZ",
                         @"yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ",
                         @"yyyy-MM-dd'T'HH:mm:ssZZZZZ",
                         @"yyyy-MM-dd'T'HH:mm:ss.SSSSSS'Z'",
                         @"yyyy-MM-dd'T'HH:mm:ss'Z'"];
    for (NSString *format in formats) {
        NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
        [formatter setLocale:[[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"]];
        [formatter setTimeZone:[NSTimeZone timeZoneForSecondsFromGMT:0]];
        [formatter setDateFormat:format];
        NSDate *date = [formatter dateFromString:string];
        if (date) return date;
    }
    return nil;
}

@implementation KAUser
+ (instancetype)userFromJSON:(id)json error:(NSError **)error
{
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"User payload is not an object");
        return nil;
    }
    NSDictionary *object = json;
    NSString *userID = KARequiredString(object, @"id", error);
    NSString *username = KARequiredString(object, @"username", error);
    if (!userID || !username) return nil;
    KAUser *user = [[KAUser alloc] init];
    user.userID = userID;
    user.username = username;
    user.discriminator = KAOptionalString(object, @"discriminator") ?: @"0";
    user.avatar = KAOptionalString(object, @"avatar");
    user.bot = [[object objectForKey:@"bot"] respondsToSelector:@selector(boolValue)] && [[object objectForKey:@"bot"] boolValue];
    return user;
}
- (NSString *)displayName
{
    if ([self.discriminator length] > 0 && ![self.discriminator isEqualToString:@"0"]) {
        return [NSString stringWithFormat:@"%@#%@", self.username, self.discriminator];
    }
    return self.username ?: @"unknown";
}
@end

@implementation KAGuild
+ (instancetype)guildFromJSON:(id)json error:(NSError **)error
{
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"Guild payload is not an object");
        return nil;
    }
    NSDictionary *object = json;
    NSString *guildID = KARequiredString(object, @"id", error);
    NSString *name = KARequiredString(object, @"name", error);
    if (!guildID || !name) return nil;
    KAGuild *guild = [[KAGuild alloc] init];
    guild.guildID = guildID;
    guild.name = name;
    guild.icon = KAOptionalString(object, @"icon");
    return guild;
}
@end

@implementation KAChannel
+ (instancetype)channelFromJSON:(id)json guildID:(NSString *)guildID error:(NSError **)error
{
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"Channel payload is not an object");
        return nil;
    }
    NSDictionary *object = json;
    NSString *channelID = KARequiredString(object, @"id", error);
    NSString *name = KAOptionalString(object, @"name") ?: @"";
    if (!channelID) return nil;
    KAChannel *channel = [[KAChannel alloc] init];
    channel.channelID = channelID;
    channel.guildID = KAOptionalString(object, @"guild_id") ?: guildID;
    channel.name = name;
    id type = [object objectForKey:@"type"];
    channel.type = [type respondsToSelector:@selector(integerValue)] ? [type integerValue] : 0;
    id position = [object objectForKey:@"position"];
    channel.position = [position respondsToSelector:@selector(integerValue)] ? [position integerValue] : 0;
    channel.parentID = KAOptionalString(object, @"parent_id");
    return channel;
}
- (BOOL)isTextChannel
{
    return self.type == 0 || self.type == 5 || self.type == 15 || self.type == 16;
}
@end

@implementation KAAttachment
+ (instancetype)attachmentFromJSON:(id)json error:(NSError **)error
{
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"Attachment payload is not an object");
        return nil;
    }
    NSDictionary *object = json;
    NSString *attachmentID = KARequiredString(object, @"id", error);
    NSString *filename = KARequiredString(object, @"filename", error);
    NSString *urlString = KARequiredString(object, @"url", error);
    if (!attachmentID || !filename || !urlString) return nil;
    KAAttachment *attachment = [[KAAttachment alloc] init];
    attachment.attachmentID = attachmentID;
    attachment.filename = filename;
    attachment.urlString = urlString;
    attachment.proxyURLString = KAOptionalString(object, @"proxy_url");
    attachment.contentType = KAOptionalString(object, @"content_type");
    id size = [object objectForKey:@"size"];
    attachment.size = [size respondsToSelector:@selector(longLongValue)] ? [size longLongValue] : 0;
    return attachment;
}
@end

@implementation KAMessage
+ (instancetype)messageFromJSON:(id)json channelID:(NSString *)channelID guildID:(NSString *)guildID error:(NSError **)error
{
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"Message payload is not an object");
        return nil;
    }
    NSDictionary *object = json;
    NSString *messageID = KARequiredString(object, @"id", error);
    NSString *channel = KAOptionalString(object, @"channel_id") ?: channelID;
    if (!messageID || !channel) {
        if (error && !*error) *error = KAModelError(KAKakaordErrorMissingField, @"Message has no channel id");
        return nil;
    }
    KAUser *author = nil;
    id authorJSON = [object objectForKey:@"author"];
    if (authorJSON && ![authorJSON isKindOfClass:[NSNull class]]) {
        author = [KAUser userFromJSON:authorJSON error:error];
        if (!author) return nil;
    }
    NSString *timestampString = KARequiredString(object, @"timestamp", error);
    if (!timestampString) return nil;
    NSDate *timestamp = KAParseISOTimestamp(timestampString);
    if (!timestamp) {
        if (error) *error = KAModelError(KAKakaordErrorInvalidResponse, @"Message timestamp is not valid ISO 8601");
        return nil;
    }
    KAMessage *message = [[KAMessage alloc] init];
    message.messageID = messageID;
    message.channelID = channel;
    message.guildID = KAOptionalString(object, @"guild_id") ?: guildID;
    message.author = author;
    id content = [object objectForKey:@"content"];
    message.content = [content isKindOfClass:[NSString class]] ? content : @"";
    message.timestamp = timestamp;
    NSString *edited = KAOptionalString(object, @"edited_timestamp");
    message.editedTimestamp = edited ? KAParseISOTimestamp(edited) : nil;
    NSMutableArray *attachments = [NSMutableArray array];
    id attachmentsJSON = [object objectForKey:@"attachments"];
    if ([attachmentsJSON isKindOfClass:[NSArray class]]) {
        for (id item in attachmentsJSON) {
            NSError *attachmentError = nil;
            KAAttachment *attachment = [KAAttachment attachmentFromJSON:item error:&attachmentError];
            if (attachment) [attachments addObject:attachment];
        }
    }
    message.attachments = attachments;
    return message;
}
@end
