#import "KARestClient.h"
#import "KAModels.h"
#import "KALog.h"

static NSString * const KARestBaseURL = @"https://discord.com/api/v10";
static NSString * const KAHTTPStatusCodeKey = @"KAHTTPStatusCode";
static NSString * const KARetryAfterKey = @"KARetryAfter";
static const NSUInteger KARestMaxAttempts = 4;

static NSError *KARestError(KAKakaordErrorCode code, NSString *message, NSError *underlying)
{
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    [info setObject:(message ?: @"Discord request failed") forKey:NSLocalizedDescriptionKey];
    if (underlying) [info setObject:underlying forKey:NSUnderlyingErrorKey];
    return [NSError errorWithDomain:KAKakaordErrorDomain code:code userInfo:info];
}

static NSString *KAPercentEncode(NSString *value)
{
    if (![value isKindOfClass:[NSString class]]) value = value ? [value description] : @"";
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) return @"";
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSMutableString *out = [NSMutableString stringWithCapacity:data.length];
    for (NSUInteger i = 0; i < data.length; i++) {
        unsigned char c = bytes[i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '.' || c == '_' || c == '~') {
            [out appendFormat:@"%c", c];
        } else {
            [out appendFormat:@"%%%02X", c];
        }
    }
    return out;
}

static BOOL KADataLooksLikeJSONContainer(NSData *data)
{
    if (![data isKindOfClass:[NSData class]] || data.length == 0) return NO;
    const unsigned char *bytes = (const unsigned char *)data.bytes;
    NSUInteger i = 0;
    if (data.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) i = 3;
    while (i < data.length) {
        unsigned char c = bytes[i];
        if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
            i++;
            continue;
        }
        return c == '{' || c == '[';
    }
    return NO;
}

static id KAHeaderValue(NSHTTPURLResponse *response, NSString *name)
{
    NSDictionary *headers = [response allHeaderFields];
    for (id key in headers) {
        if ([key isKindOfClass:[NSString class]] && [(NSString *)key caseInsensitiveCompare:name] == NSOrderedSame) {
            return [headers objectForKey:key];
        }
    }
    return nil;
}

static double KADoubleValue(id value)
{
    if ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) {
        return [value doubleValue];
    }
    return 0.0;
}

static BOOL KAZeroOrMissing(id value)
{
    if (!value) return NO;
    if (![value isKindOfClass:[NSNumber class]] && ![value isKindOfClass:[NSString class]]) return NO;
    return KADoubleValue(value) <= 0.0;
}

@interface KARestRequest : NSObject
@property (nonatomic, copy) NSString *method;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSDictionary *query;
@property (nonatomic, strong) id body;
@property (nonatomic, copy) KARestObjectCompletion completion;
@property (nonatomic) NSUInteger attempts;
@property (nonatomic) NSTimeInterval notBefore;
@property (atomic) BOOL cancelled;
@property (atomic) NSUInteger generation;
@end

@implementation KARestRequest
@end

@interface KARestClient ()
@property (atomic) NSUInteger cancelGeneration;
@end

@implementation KARestClient {
    dispatch_queue_t _stateQueue;
    NSMutableArray *_pending;
    KARestRequest *_active;
    NSURLSessionDataTask *_activeTask;
    NSURLSession *_session;
    NSTimeInterval _blockedUntil;
    NSUInteger _timerToken;
}

- (instancetype)initWithToken:(NSString *)token
{
    self = [super init];
    if (self) {
        _token = [token copy];
        _stateQueue = dispatch_queue_create("com.kakaord.rest", DISPATCH_QUEUE_SERIAL);
        _pending = [[NSMutableArray alloc] init];
        _blockedUntil = 0.0;
        _timerToken = 0;
        self.cancelGeneration = 0;
    }
    return self;
}

- (void)dealloc
{
    if (_session) [_session invalidateAndCancel];
}

- (NSURLSession *)sessionOnStateQueue
{
    if (!_session) {
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration defaultSessionConfiguration];
        configuration.timeoutIntervalForRequest = 30.0;
        configuration.timeoutIntervalForResource = 60.0;
        _session = [NSURLSession sessionWithConfiguration:configuration];
    }
    return _session;
}

- (NSURL *)URLForPath:(NSString *)path query:(NSDictionary *)query
{
    NSString *cleanPath = [path isKindOfClass:[NSString class]] ? path : @"";
    if (![cleanPath hasPrefix:@"/"]) cleanPath = [@"/" stringByAppendingString:cleanPath];
    NSMutableString *string = [NSMutableString stringWithFormat:@"%@%@", KARestBaseURL, cleanPath];
    if ([query isKindOfClass:[NSDictionary class]] && [query count] > 0) {
        NSArray *keys = [[query allKeys] sortedArrayUsingSelector:@selector(compare:)];
        NSMutableArray *pairs = [NSMutableArray array];
        for (id rawKey in keys) {
            id value = [query objectForKey:rawKey];
            if (value == nil || value == [NSNull null]) continue;
            NSString *keyString = [rawKey isKindOfClass:[NSString class]] ? rawKey : [rawKey description];
            NSString *valueString = [value isKindOfClass:[NSString class]] ? value : [value description];
            [pairs addObject:[NSString stringWithFormat:@"%@=%@", KAPercentEncode(keyString), KAPercentEncode(valueString)]];
        }
        if ([pairs count] > 0) {
            [string appendString:@"?"];
            [string appendString:[pairs componentsJoinedByString:@"&"]];
        }
    }
    return [NSURL URLWithString:string];
}

- (void)requestMethod:(NSString *)method
                 path:(NSString *)path
                query:(NSDictionary *)query
                 body:(id)body
           completion:(KARestObjectCompletion)completion
{
    KARestRequest *request = [[KARestRequest alloc] init];
    request.method = [[method isKindOfClass:[NSString class]] ? method : @"GET" uppercaseString];
    request.path = [path isKindOfClass:[NSString class]] ? [path copy] : @"";
    request.query = [query isKindOfClass:[NSDictionary class]] ? [query copy] : nil;
    request.body = body;
    request.completion = completion;
    request.attempts = 0;
    request.notBefore = 0.0;
    request.cancelled = NO;

    dispatch_async(_stateQueue, ^{
        request.generation = self.cancelGeneration;
        [_pending addObject:request];
        [self startNextRequestOnStateQueue];
    });
}

- (void)cancelAllRequests
{
    dispatch_sync(_stateQueue, ^{
        self.cancelGeneration = self.cancelGeneration + 1;
        _timerToken++;
        for (KARestRequest *request in _pending) request.cancelled = YES;
        [_pending removeAllObjects];
        if (_active) {
            _active.cancelled = YES;
            _active = nil;
        }
        if (_activeTask) {
            [_activeTask cancel];
            _activeTask = nil;
        }
        _blockedUntil = 0.0;
    });
}

- (void)scheduleTimerAfter:(NSTimeInterval)delay
{
    if (delay < 0.001) delay = 0.001;
    NSUInteger token = ++_timerToken;
    __weak KARestClient *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), _stateQueue, ^{
        KARestClient *strongSelf = weakSelf;
        if (!strongSelf || token != strongSelf->_timerToken) return;
        [strongSelf startNextRequestOnStateQueue];
    });
}

- (void)startNextRequestOnStateQueue
{
    if (_active) return;
    while ([_pending count] > 0) {
        KARestRequest *request = [_pending objectAtIndex:0];
        if (request.cancelled || request.generation != self.cancelGeneration) {
            [_pending removeObjectAtIndex:0];
            continue;
        }
        NSTimeInterval now = [NSDate timeIntervalSinceReferenceDate];
        NSTimeInterval readyAt = MAX(request.notBefore, _blockedUntil);
        NSTimeInterval delay = readyAt - now;
        if (delay > 0.001) {
            [self scheduleTimerAfter:delay];
            return;
        }
        [_pending removeObjectAtIndex:0];
        [self beginRequestOnStateQueue:request];
        return;
    }
}

- (void)beginRequestOnStateQueue:(KARestRequest *)request
{
    NSURL *url = [self URLForPath:request.path query:request.query];
    if (!url) {
        [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Invalid Discord API URL", nil)];
        return;
    }

    NSMutableURLRequest *urlRequest = [NSMutableURLRequest requestWithURL:url
                                                              cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                          timeoutInterval:30.0];
    [urlRequest setHTTPMethod:request.method];
    [urlRequest setValue:@"application/json" forHTTPHeaderField:@"Accept"];

    NSString *token = self.token;
    if ([token isKindOfClass:[NSString class]] && [token length] > 0) {
        [urlRequest setValue:[@"Bot " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    }

    if (request.body != nil) {
        id body = request.body;
        if (!([body isKindOfClass:[NSDictionary class]] || [body isKindOfClass:[NSArray class]]) ||
            ![NSJSONSerialization isValidJSONObject:body]) {
            [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Request body is not a JSON object or array", nil)];
            return;
        }
        NSError *jsonError = nil;
        NSData *bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&jsonError];
        if (!bodyData) {
            [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Could not encode JSON request body", jsonError)];
            return;
        }
        [urlRequest setHTTPBody:bodyData];
        [urlRequest setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    }

    _active = request;
    NSURLSessionDataTask *task = [[self sessionOnStateQueue] dataTaskWithRequest:urlRequest
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            dispatch_async(_stateQueue, ^{
                [self handleResponseForRequest:request data:data response:response error:error];
            });
        }];
    _activeTask = task;
    [task resume];
}

- (void)finishRequest:(KARestRequest *)request object:(id)object error:(NSError *)error
{
    if (request.cancelled || request.generation != self.cancelGeneration) {
        [self scheduleNextOnStateQueue];
        return;
    }
    KARestObjectCompletion completion = request.completion;
    NSUInteger generation = request.generation;
    if (completion) {
        __weak KARestClient *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            KARestClient *strongSelf = weakSelf;
            if (!strongSelf || request.cancelled || generation != strongSelf.cancelGeneration) return;
            completion(object, error);
        });
    }
    [self scheduleNextOnStateQueue];
}

- (void)scheduleNextOnStateQueue
{
    __weak KARestClient *weakSelf = self;
    dispatch_async(_stateQueue, ^{
        [weakSelf startNextRequestOnStateQueue];
    });
}

- (void)updateRateLimitFromResponse:(NSHTTPURLResponse *)response
{
    NSTimeInterval nowRef = [NSDate timeIntervalSinceReferenceDate];
    id remaining = KAHeaderValue(response, @"X-RateLimit-Remaining");
    if (KAZeroOrMissing(remaining)) {
        id resetAfter = KAHeaderValue(response, @"X-RateLimit-Reset-After");
        id reset = KAHeaderValue(response, @"X-RateLimit-Reset");
        double delay = 0.0;
        if (resetAfter) {
            delay = KADoubleValue(resetAfter);
        } else if (reset) {
            double resetEpoch = KADoubleValue(reset);
            double nowEpoch = [[NSDate date] timeIntervalSince1970];
            delay = resetEpoch - nowEpoch;
        }
        if (delay > 0.0) {
            _blockedUntil = MAX(_blockedUntil, nowRef + delay);
        }
    }
    id retryAfter = KAHeaderValue(response, @"Retry-After");
    if (retryAfter) {
        double delay = KADoubleValue(retryAfter);
        if (delay > 0.0) _blockedUntil = MAX(_blockedUntil, nowRef + delay);
    }
}

- (BOOL)parseRateLimitBody:(NSData *)data delay:(NSTimeInterval *)delayOut global:(BOOL *)globalOut
{
    BOOL foundDelay = NO;
    BOOL global = NO;
    double delay = 0.0;
    if (data.length > 0 && KADataLooksLikeJSONContainer(data)) {
        id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([object isKindOfClass:[NSDictionary class]]) {
            id retryAfter = [object objectForKey:@"retry_after"];
            if ([retryAfter isKindOfClass:[NSNumber class]] || [retryAfter isKindOfClass:[NSString class]]) {
                double value = [retryAfter doubleValue];
                if (value >= 0.0) {
                    delay = value;
                    foundDelay = YES;
                }
            }
            id globalValue = [object objectForKey:@"global"];
            if ([globalValue isKindOfClass:[NSNumber class]] || [globalValue isKindOfClass:[NSString class]]) {
                global = [globalValue boolValue];
            }
        }
    }
    if (delayOut) *delayOut = delay;
    if (globalOut) *globalOut = global;
    return foundDelay;
}

- (BOOL)isSafeMethod:(NSString *)method
{
    return [method isEqualToString:@"GET"] || [method isEqualToString:@"HEAD"];
}

- (BOOL)retryRequest:(KARestRequest *)request delay:(NSTimeInterval)delay
{
    if (request.cancelled || request.generation != self.cancelGeneration) return NO;
    if (request.attempts + 1 >= KARestMaxAttempts) return NO;
    request.attempts += 1;
    if (delay < 0.0) delay = 0.0;
    request.notBefore = [NSDate timeIntervalSinceReferenceDate] + delay;
    [_pending insertObject:request atIndex:0];
    [self startNextRequestOnStateQueue];
    return YES;
}

- (void)handleResponseForRequest:(KARestRequest *)request
                           data:(NSData *)data
                       response:(NSURLResponse *)response
                          error:(NSError *)error
{
    if (request.cancelled || request.generation != self.cancelGeneration) {
        if (_active == request) {
            _active = nil;
            _activeTask = nil;
        }
        [self startNextRequestOnStateQueue];
        return;
    }
    if (_active != request) return;
    _active = nil;
    _activeTask = nil;

    NSHTTPURLResponse *http = [response isKindOfClass:[NSHTTPURLResponse class]] ? (NSHTTPURLResponse *)response : nil;
    if (http) [self updateRateLimitFromResponse:http];

    if (error) {
        if ([error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled) {
            [self startNextRequestOnStateQueue];
            return;
        }
        if ([self isSafeMethod:request.method]) {
            NSTimeInterval backoff = MIN(2.0, 0.25 * (NSTimeInterval)(1 << MIN(request.attempts, (NSUInteger)4)));
            if ([self retryRequest:request delay:backoff]) return;
        }
        [self finishRequest:request
                     object:nil
                      error:KARestError(KAKakaordErrorHTTP,
                                        [NSString stringWithFormat:@"Network error: %@", [error localizedDescription] ?: @"unknown"],
                                        error)];
        return;
    }

    NSInteger status = http ? http.statusCode : 0;

    if (status == 429) {
        NSTimeInterval bodyDelay = 0.0;
        BOOL global = NO;
        [self parseRateLimitBody:data delay:&bodyDelay global:&global];
        NSTimeInterval nowRef = [NSDate timeIntervalSinceReferenceDate];
        NSTimeInterval delay = MAX(bodyDelay, MAX(0.0, _blockedUntil - nowRef));
        if (delay < 0.0) delay = 0.0;
        if (delay > 0.0) _blockedUntil = MAX(_blockedUntil, nowRef + delay);
        BOOL retryableMethod = [self isSafeMethod:request.method] || [request.method isEqualToString:@"POST"];
        if (retryableMethod && [self retryRequest:request delay:MAX(delay, 0.05)]) return;
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        [info setObject:[NSString stringWithFormat:@"Discord rate limit exceeded (retry after %.3f seconds)", delay] forKey:NSLocalizedDescriptionKey];
        [info setObject:[NSNumber numberWithDouble:delay] forKey:KARetryAfterKey];
        [info setObject:[NSNumber numberWithInteger:status] forKey:KAHTTPStatusCodeKey];
        [info setObject:global ? @YES : @NO forKey:@"global"];
        NSError *rateError = [NSError errorWithDomain:KAKakaordErrorDomain code:KAKakaordErrorRateLimited userInfo:info];
        [self finishRequest:request object:nil error:rateError];
        return;
    }

    if (status == 401 || status == 403) {
        KAKakaordErrorCode code = (status == 401) ? KAKakaordErrorNotAuthenticated : KAKakaordErrorHTTP;
        NSError *httpError = KARestError(code,
            [NSString stringWithFormat:@"Discord API returned HTTP %ld (not retried)", (long)status],
            nil);
        NSMutableDictionary *info = [[httpError userInfo] mutableCopy];
        [info setObject:[NSNumber numberWithInteger:status] forKey:KAHTTPStatusCodeKey];
        httpError = [NSError errorWithDomain:KAKakaordErrorDomain code:code userInfo:info];
        [self finishRequest:request object:nil error:httpError];
        return;
    }

    if (status < 200 || status >= 300) {
        if ((status >= 500 || status == 408) && [self isSafeMethod:request.method]) {
            NSTimeInterval backoff = MIN(2.0, 0.25 * (NSTimeInterval)(1 << MIN(request.attempts, (NSUInteger)4)));
            if ([self retryRequest:request delay:backoff]) return;
        }
        NSError *httpError = KARestError(KAKakaordErrorHTTP,
            [NSString stringWithFormat:@"Discord API returned HTTP %ld", (long)status],
            nil);
        NSMutableDictionary *info = [[httpError userInfo] mutableCopy];
        [info setObject:[NSNumber numberWithInteger:status] forKey:KAHTTPStatusCodeKey];
        httpError = [NSError errorWithDomain:KAKakaordErrorDomain code:KAKakaordErrorHTTP userInfo:info];
        [self finishRequest:request object:nil error:httpError];
        return;
    }

    id object = nil;
    if (status != 204 && data.length > 0) {
        if (!KADataLooksLikeJSONContainer(data)) {
            [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Discord response is not a JSON object or array", nil)];
            return;
        }
        NSError *jsonError = nil;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
        if (!parsed) {
            [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Could not decode JSON response from Discord", jsonError)];
            return;
        }
        if (!([parsed isKindOfClass:[NSDictionary class]] || [parsed isKindOfClass:[NSArray class]])) {
            [self finishRequest:request object:nil error:KARestError(KAKakaordErrorInvalidResponse, @"Discord response JSON root is not an object or array", nil)];
            return;
        }
        object = parsed;
    }
    [self finishRequest:request object:object error:nil];
}

- (void)fetchCurrentUser:(void (^)(KAUser *user, NSError *error))completion
{
    [self requestMethod:@"GET" path:@"/users/@me" query:nil body:nil completion:^(id object, NSError *error) {
        if (error) {
            if (completion) completion(nil, error);
            return;
        }
        if (![object isKindOfClass:[NSDictionary class]]) {
            if (completion) completion(nil, KARestError(KAKakaordErrorInvalidResponse, @"User response is not a JSON object", nil));
            return;
        }
        NSError *parseError = nil;
        KAUser *user = [KAUser userFromJSON:object error:&parseError];
        if (!user) {
            if (!parseError) parseError = KARestError(KAKakaordErrorInvalidResponse, @"Could not parse user response", nil);
            if (completion) completion(nil, parseError);
            return;
        }
        if (completion) completion(user, nil);
    }];
}

- (void)fetchGuilds:(void (^)(NSArray *guilds, NSError *error))completion
{
    [self requestMethod:@"GET" path:@"/users/@me/guilds" query:nil body:nil completion:^(id object, NSError *error) {
        if (error) {
            if (completion) completion(nil, error);
            return;
        }
        if (![object isKindOfClass:[NSArray class]]) {
            if (completion) completion(nil, KARestError(KAKakaordErrorInvalidResponse, @"Guilds response is not a JSON array", nil));
            return;
        }
        NSMutableArray *guilds = [NSMutableArray array];
        for (id item in (NSArray *)object) {
            NSError *parseError = nil;
            KAGuild *guild = [KAGuild guildFromJSON:item error:&parseError];
            if (!guild) {
                if (completion) completion(nil, parseError ?: KARestError(KAKakaordErrorInvalidResponse, @"Could not parse guild response", nil));
                return;
            }
            [guilds addObject:guild];
        }
        if (completion) completion(guilds, nil);
    }];
}

- (void)fetchChannelsForGuild:(NSString *)guildID
                   completion:(void (^)(NSArray *channels, NSError *error))completion
{
    if (![guildID isKindOfClass:[NSString class]] || [guildID length] == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, KARestError(KAKakaordErrorMissingField, @"Guild ID is required", nil));
            });
        }
        return;
    }
    NSString *path = [NSString stringWithFormat:@"/guilds/%@/channels", KAPercentEncode(guildID)];
    [self requestMethod:@"GET" path:path query:nil body:nil completion:^(id object, NSError *error) {
        if (error) {
            if (completion) completion(nil, error);
            return;
        }
        if (![object isKindOfClass:[NSArray class]]) {
            if (completion) completion(nil, KARestError(KAKakaordErrorInvalidResponse, @"Channels response is not a JSON array", nil));
            return;
        }
        NSMutableArray *channels = [NSMutableArray array];
        for (id item in (NSArray *)object) {
            NSError *parseError = nil;
            KAChannel *channel = [KAChannel channelFromJSON:item guildID:guildID error:&parseError];
            if (!channel) {
                if (completion) completion(nil, parseError ?: KARestError(KAKakaordErrorInvalidResponse, @"Could not parse channel response", nil));
                return;
            }
            [channels addObject:channel];
        }
        if (completion) completion(channels, nil);
    }];
}

- (void)fetchMessagesForChannel:(NSString *)channelID
                         before:(NSString *)messageID
                          limit:(NSUInteger)limit
                     completion:(void (^)(NSArray *messages, NSError *error))completion
{
    if (![channelID isKindOfClass:[NSString class]] || [channelID length] == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, KARestError(KAKakaordErrorMissingField, @"Channel ID is required", nil));
            });
        }
        return;
    }
    NSUInteger clamped = limit;
    if (clamped < 1) clamped = 1;
    if (clamped > 100) clamped = 100;
    NSMutableDictionary *query = [NSMutableDictionary dictionary];
    [query setObject:[NSNumber numberWithUnsignedInteger:clamped] forKey:@"limit"];
    if ([messageID isKindOfClass:[NSString class]] && [messageID length] > 0) {
        [query setObject:messageID forKey:@"before"];
    }
    NSString *path = [NSString stringWithFormat:@"/channels/%@/messages", KAPercentEncode(channelID)];
    [self requestMethod:@"GET" path:path query:query body:nil completion:^(id object, NSError *error) {
        if (error) {
            if (completion) completion(nil, error);
            return;
        }
        if (![object isKindOfClass:[NSArray class]]) {
            if (completion) completion(nil, KARestError(KAKakaordErrorInvalidResponse, @"Messages response is not a JSON array", nil));
            return;
        }
        NSMutableArray *messages = [NSMutableArray array];
        for (id item in (NSArray *)object) {
            NSError *parseError = nil;
            KAMessage *message = [KAMessage messageFromJSON:item channelID:channelID guildID:nil error:&parseError];
            if (!message) {
                if (completion) completion(nil, parseError ?: KARestError(KAKakaordErrorInvalidResponse, @"Could not parse message response", nil));
                return;
            }
            [messages addObject:message];
        }
        if (completion) completion(messages, nil);
    }];
}

- (void)sendMessage:(NSString *)content
          toChannel:(NSString *)channelID
              nonce:(NSString *)nonce
         completion:(void (^)(KAMessage *message, NSError *error))completion
{
    if (![channelID isKindOfClass:[NSString class]] || [channelID length] == 0) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, KARestError(KAKakaordErrorMissingField, @"Channel ID is required", nil));
            });
        }
        return;
    }
    if (![content isKindOfClass:[NSString class]]) {
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(nil, KARestError(KAKakaordErrorMissingField, @"Message content is required", nil));
            });
        }
        return;
    }
    NSMutableDictionary *body = [NSMutableDictionary dictionary];
    [body setObject:content forKey:@"content"];
    if ([nonce isKindOfClass:[NSString class]] && [nonce length] > 0) {
        [body setObject:nonce forKey:@"nonce"];
    }
    NSString *path = [NSString stringWithFormat:@"/channels/%@/messages", KAPercentEncode(channelID)];
    [self requestMethod:@"POST" path:path query:nil body:body completion:^(id object, NSError *error) {
        if (error) {
            if (completion) completion(nil, error);
            return;
        }
        if (![object isKindOfClass:[NSDictionary class]]) {
            if (completion) completion(nil, KARestError(KAKakaordErrorInvalidResponse, @"Message response is not a JSON object", nil));
            return;
        }
        NSError *parseError = nil;
        KAMessage *message = [KAMessage messageFromJSON:object channelID:channelID guildID:nil error:&parseError];
        if (!message) {
            if (completion) completion(nil, parseError ?: KARestError(KAKakaordErrorInvalidResponse, @"Could not parse message response", nil));
            return;
        }
        if (completion) completion(message, nil);
    }];
}

@end
