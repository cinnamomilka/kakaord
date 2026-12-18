#import <Foundation/Foundation.h>

@class KAWebSocket;

@protocol KAWebSocketDelegate <NSObject>
- (void)webSocketDidOpen:(KAWebSocket *)webSocket;
- (void)webSocket:(KAWebSocket *)webSocket didReceiveText:(NSString *)text;
- (void)webSocket:(KAWebSocket *)webSocket didCloseWithCode:(NSInteger)code reason:(NSString *)reason;
- (void)webSocket:(KAWebSocket *)webSocket didFailWithError:(NSError *)error;
@end

@interface KAWebSocket : NSObject
@property (nonatomic, weak) id<KAWebSocketDelegate> delegate;
@property (nonatomic, readonly, getter=isOpen) BOOL open;
- (instancetype)initWithURL:(NSURL *)url;
- (void)connect;
- (void)sendText:(NSString *)text;
- (void)closeWithCode:(NSInteger)code reason:(NSString *)reason;
@end
