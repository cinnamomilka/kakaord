#import <Foundation/Foundation.h>
#import "KAModels.h"

static int failures = 0;

#define CHECK(condition, message) do { \
    if (!(condition)) { \
        fprintf(stderr, "FAIL: %s\n", message); \
        failures++; \
    } \
} while (0)

static NSDictionary *JSON(NSString *text)
{
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}

static void testUser(void)
{
    NSError *error = nil;
    KAUser *user = [KAUser userFromJSON:JSON(@"{\"id\":\"90071992547409931234\",\"username\":\"bot\",\"discriminator\":\"0\",\"bot\":true}") error:&error];
    CHECK(user != nil, "valid user parses");
    CHECK([user.userID isEqualToString:@"90071992547409931234"], "snowflake string preserved");
    CHECK([user.displayName isEqualToString:@"bot"], "modern display name");
    CHECK(user.bot, "bot flag preserved");
    error = nil;
    CHECK([KAUser userFromJSON:JSON(@"{\"username\":\"missing-id\"}") error:&error] == nil, "user missing id rejected");
    CHECK(error != nil, "user missing id reports error");
}

static void testGuildAndChannel(void)
{
    NSError *error = nil;
    KAGuild *guild = [KAGuild guildFromJSON:JSON(@"{\"id\":\"42\",\"name\":\"Controlled Guild\",\"icon\":null}") error:&error];
    CHECK(guild != nil && [guild.guildID isEqualToString:@"42"], "guild parses");
    CHECK(guild.icon == nil, "null icon becomes nil");
    KAChannel *text = [KAChannel channelFromJSON:JSON(@"{\"id\":\"77\",\"name\":\"general\",\"type\":0,\"position\":3}") guildID:@"42" error:&error];
    CHECK(text != nil && [text.guildID isEqualToString:@"42"], "channel inherits guild id");
    CHECK([text isTextChannel], "text channel recognized");
    KAChannel *voice = [KAChannel channelFromJSON:JSON(@"{\"id\":\"78\",\"name\":\"voice\",\"type\":2,\"position\":4}") guildID:@"42" error:&error];
    CHECK(voice != nil && ![voice isTextChannel], "voice channel filtered by isTextChannel");
}

static void testMessage(void)
{
    NSDate *timestamp = KAParseISOTimestamp(@"2024-01-02T03:04:05.123456+00:00");
    CHECK(timestamp != nil, "ISO timestamp parses");
    NSDictionary *payload = JSON(@"{\"id\":\"123456789012345678\",\"channel_id\":\"77\",\"author\":{\"id\":\"5\",\"username\":\"alice\",\"discriminator\":\"1234\"},\"content\":\"hello\",\"timestamp\":\"2024-01-02T03:04:05.123456+00:00\",\"edited_timestamp\":null,\"attachments\":[{\"id\":\"a1\",\"filename\":\"image.png\",\"url\":\"https://cdn.discordapp.com/attachments/1/2/image.png?ex=abc\",\"size\":1234}]}");
    NSError *error = nil;
    KAMessage *message = [KAMessage messageFromJSON:payload channelID:@"77" guildID:@"42" error:&error];
    CHECK(message != nil, "message parses");
    CHECK([message.messageID isEqualToString:@"123456789012345678"], "message snowflake preserved");
    CHECK([message.content isEqualToString:@"hello"], "message content preserved");
    CHECK([message.author.displayName isEqualToString:@"alice#1234"], "legacy discriminator displayed");
    CHECK(message.timestamp != nil && message.editedTimestamp == nil, "message timestamps parsed");
    CHECK([message.attachments count] == 1, "attachment parsed");
    KAAttachment *attachment = [message.attachments objectAtIndex:0];
    CHECK([attachment.urlString rangeOfString:@"?ex=abc"].location != NSNotFound, "attachment signed URL preserved");
    error = nil;
    CHECK([KAMessage messageFromJSON:JSON(@"{\"id\":\"1\",\"content\":\"x\",\"timestamp\":\"not-a-date\"}") channelID:@"77" guildID:@"42" error:&error] == nil, "bad timestamp rejected");
}

int main(void)
{
    @autoreleasepool {
        testUser();
        testGuildAndChannel();
        testMessage();
        if (failures) {
            fprintf(stderr, "%d test(s) failed\n", failures);
            return 1;
        }
        printf("KATests: all model tests passed\n");
    }
    return 0;
}
