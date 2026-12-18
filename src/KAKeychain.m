#import "KAKeychain.h"
#import <Security/Security.h>

NSString * const KAKeychainService = @"com.kakaord.Kakaord";
NSString * const KAKeychainAccount = @"discord-bot-token";

static NSError *KAKeychainError(OSStatus status, NSString *operation)
{
    NSString *hint = (status == errSecInteractionNotAllowed) ? @" (login keychain is locked or unavailable)" : @"";
    NSString *message = [NSString stringWithFormat:@"Keychain %@ failed (OSStatus %ld)%@", operation, (long)status, hint];
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSMutableDictionary *KAKeychainBaseQuery(void)
{
    return [NSMutableDictionary dictionaryWithObjectsAndKeys:
            (__bridge id)kSecClassGenericPassword, (__bridge id)kSecClass,
            KAKeychainService, (__bridge id)kSecAttrService,
            KAKeychainAccount, (__bridge id)kSecAttrAccount,
            nil];
}

@implementation KAKeychain
+ (NSString *)tokenWithError:(NSError **)error
{
    NSMutableDictionary *query = KAKeychainBaseQuery();
    [query setObject:(__bridge id)kCFBooleanTrue forKey:(__bridge id)kSecReturnData];
    [query setObject:(__bridge id)kSecMatchLimitOne forKey:(__bridge id)kSecMatchLimit];
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) return nil;
    if (status != errSecSuccess) {
        if (error) *error = KAKeychainError(status, @"read");
        return nil;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    if (![data isKindOfClass:[NSData class]]) {
        if (error) *error = KAKeychainError(errSecDecode, @"decode");
        return nil;
    }
    NSString *token = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!token) {
        if (error) *error = KAKeychainError(errSecDecode, @"decode");
    }
    return token;
}

+ (BOOL)storeToken:(NSString *)token error:(NSError **)error
{
    if (![token isKindOfClass:[NSString class]] || [token length] == 0) {
        if (error) *error = KAKeychainError(errSecParam, @"store");
        return NO;
    }
    NSData *data = [token dataUsingEncoding:NSUTF8StringEncoding];
    NSMutableDictionary *query = KAKeychainBaseQuery();
    NSDictionary *changes = @{(__bridge id)kSecValueData: data,
                              (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)changes);
    if (status == errSecItemNotFound) {
        NSMutableDictionary *item = KAKeychainBaseQuery();
        [item addEntriesFromDictionary:changes];
        status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    }
    if (status != errSecSuccess) {
        if (error) *error = KAKeychainError(status, @"store");
        return NO;
    }
    return YES;
}

+ (BOOL)removeTokenWithError:(NSError **)error
{
    NSDictionary *query = KAKeychainBaseQuery();
    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
    if (status == errSecSuccess || status == errSecItemNotFound) return YES;
    if (error) *error = KAKeychainError(status, @"remove");
    return NO;
}
@end
