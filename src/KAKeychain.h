#import <Foundation/Foundation.h>

extern NSString * const KAKeychainService;
extern NSString * const KAKeychainAccount;

@interface KAKeychain : NSObject
+ (NSString *)tokenWithError:(NSError **)error;
+ (BOOL)storeToken:(NSString *)token error:(NSError **)error;
+ (BOOL)removeTokenWithError:(NSError **)error;
@end
