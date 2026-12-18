#import <Foundation/Foundation.h>
#import <stdint.h>

extern NSString * const KAGatewayErrorDomain;
extern const uint64_t KAGatewayDefaultIntents;

typedef NS_ENUM(NSInteger, KAGatewayStatus) {
    KAGatewayStatusDisconnected = 0,
    KAGatewayStatusConnecting = 1,
    KAGatewayStatusConnected = 2,
    KAGatewayStatusReconnecting = 3
};

@class KAGateway;

@protocol KAGatewayDelegate <NSObject>
- (void)gateway:(KAGateway *)gateway didChangeStatus:(KAGatewayStatus)status message:(NSString *)message;
- (void)gateway:(KAGateway *)gateway didDispatch:(NSString *)eventName data:(NSDictionary *)data sequence:(NSNumber *)sequence;
- (void)gateway:(KAGateway *)gateway didFailWithError:(NSError *)error fatal:(BOOL)fatal;
@end

@interface KAGateway : NSObject
@property (nonatomic, weak) id<KAGatewayDelegate> delegate;
@property (nonatomic, readonly) KAGatewayStatus status;
@property (nonatomic, readonly, copy) NSString *sessionID;
@property (nonatomic, readonly, copy) NSString *resumeGatewayURL;
@property (nonatomic, readonly, strong) NSNumber *sequence;
- (instancetype)initWithToken:(NSString *)token delegate:(id<KAGatewayDelegate>)delegate;
- (void)connect;
- (void)disconnect;
@end
