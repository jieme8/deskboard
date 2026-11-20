#import "model_client.h"

NSString *DeskModelClientErrorDomain(void) { return @"DeskModelClient"; }

static NSError *DeskModelErr(DeskModelClientError code, NSString *msg) {
    return [NSError errorWithDomain:DeskModelClientErrorDomain() code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

NSURLRequest *DeskModelChatRequest(DeskModelRoute *route,
                                   NSArray<NSDictionary *> *messages,
                                   NSInteger maxTokens) {
    NSURL *url = [NSURL URLWithString:[route.baseURL stringByAppendingString:@"/chat/completions"]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 30;
    [req setValue:[@"Bearer " stringByAppendingString:route.apiKey] forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSDictionary *body = @{ @"model": route.model,
                            @"messages": messages ?: @[],
                            @"max_tokens": @(MAX(1, maxTokens)),
                            @"stream": @NO };
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    return req;
}

// 厂商错误体有两种形态：OpenAI 的 {"error":{"message":…}}；
// MiniMax 还会在 HTTP 200 里塞 base_resp{status_code,status_msg}（1004=鉴权失败，1002=限流）。
static NSString *DeskModelServerMessage(NSDictionary *json) {
    NSDictionary *e = [json[@"error"] isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    NSString *m = [e[@"message"] isKindOfClass:[NSString class]] ? e[@"message"] : nil;
    if (m.length) return m;
    NSDictionary *br = [json[@"base_resp"] isKindOfClass:[NSDictionary class]] ? json[@"base_resp"] : nil;
    NSString *bm = [br[@"status_msg"] isKindOfClass:[NSString class]] ? br[@"status_msg"] : nil;
    return bm.length ? bm : nil;
}

NSString *DeskModelParseChatResponse(NSData *data, NSInteger httpStatus,
                                     NSError *_Nullable *_Nullable err) {
    NSDictionary *json = nil;
    if (data.length) {
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if ([parsed isKindOfClass:[NSDictionary class]]) json = parsed;
    }
    NSString *serverMsg = json ? DeskModelServerMessage(json) : nil;

    if (httpStatus == 401 || httpStatus == 403) {
        if (err) *err = DeskModelErr(DeskModelClientErrorUnauthorized,
            [NSString stringWithFormat:@"API Key 无效或已过期（HTTP %ld）%@", (long)httpStatus,
             serverMsg.length ? [@"：" stringByAppendingString:serverMsg] : @""]);
        return nil;
    }
    if (httpStatus == 429) {
        if (err) *err = DeskModelErr(DeskModelClientErrorRateLimited,
            [NSString stringWithFormat:@"请求频率超限（HTTP 429）%@",
             serverMsg.length ? [@"：" stringByAppendingString:serverMsg] : @"，请稍后重试"]);
        return nil;
    }
    if (httpStatus != 200) {
        if (err) *err = DeskModelErr(DeskModelClientErrorHTTP,
            [NSString stringWithFormat:@"服务返回 HTTP %ld%@", (long)httpStatus,
             serverMsg.length ? [@"：" stringByAppendingString:serverMsg] : @""]);
        return nil;
    }
    if (!json) {
        if (err) *err = DeskModelErr(DeskModelClientErrorBadResponse, @"响应不是合法 JSON");
        return nil;
    }
    // MiniMax：HTTP 200 但 base_resp 非 0 也是失败
    NSDictionary *br = [json[@"base_resp"] isKindOfClass:[NSDictionary class]] ? json[@"base_resp"] : nil;
    NSInteger brCode = [br[@"status_code"] isKindOfClass:[NSNumber class]] ? [br[@"status_code"] integerValue] : 0;
    if (brCode != 0) {
        NSString *msg = serverMsg.length ? serverMsg : @"未知错误";
        if (brCode == 1004) {
            if (err) *err = DeskModelErr(DeskModelClientErrorUnauthorized,
                [@"API Key 无效或已过期：" stringByAppendingString:msg]);
        } else if (brCode == 1002) {
            if (err) *err = DeskModelErr(DeskModelClientErrorRateLimited,
                [@"请求频率超限：" stringByAppendingString:msg]);
        } else {
            if (err) *err = DeskModelErr(DeskModelClientErrorHTTP,
                [NSString stringWithFormat:@"服务返回错误 %ld：%@", (long)brCode, msg]);
        }
        return nil;
    }
    NSArray *choices = [json[@"choices"] isKindOfClass:[NSArray class]] ? json[@"choices"] : nil;
    NSDictionary *first = choices.firstObject;
    if (![first isKindOfClass:[NSDictionary class]]) {
        if (err) *err = DeskModelErr(DeskModelClientErrorBadResponse, @"响应缺少 choices");
        return nil;
    }
    NSDictionary *message = [first[@"message"] isKindOfClass:[NSDictionary class]] ? first[@"message"] : nil;
    NSString *content = [message[@"content"] isKindOfClass:[NSString class]] ? message[@"content"] : nil;
    if (!content) {
        if (err) *err = DeskModelErr(DeskModelClientErrorBadResponse, @"响应缺少 message.content");
        return nil;
    }
    return content;   // 可能是空串：思考吃满 max_tokens 时 finish_reason=length，结构仍合法
}

NSTimeInterval DeskModelRetryAfter(NSData *data) {
    if (!data.length) return 0;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return 0;
    NSDictionary *e = [parsed[@"error"] isKindOfClass:[NSDictionary class]] ? parsed[@"error"] : nil;
    NSNumber *ra = [e[@"retry_after"] isKindOfClass:[NSNumber class]] ? e[@"retry_after"] : nil;
    double v = ra.doubleValue;
    return (v > 0 && v <= 60) ? v : 0;
}

@implementation DeskModelClient

+ (NSURLSession *)session {
    static NSURLSession *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // ephemeral：不落缓存/cookie，Key 不随会话持久化
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 30;
        s = [NSURLSession sessionWithConfiguration:cfg];
    });
    return s;
}

+ (void)chatWithRoute:(DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
           completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    if (!route) {
        NSError *err = DeskModelErr(DeskModelClientErrorNotConfigured, @"默认模型未配置 API Key");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
        return;
    }
    [self sendRoute:route messages:messages maxTokens:maxTokens allowRetry:YES
         completion:completion];
}

+ (void)sendRoute:(DeskModelRoute *)route
         messages:(NSArray<NSDictionary *> *)messages
        maxTokens:(NSInteger)maxTokens
       allowRetry:(BOOL)allowRetry
       completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    NSURLRequest *req = DeskModelChatRequest(route, messages, maxTokens);
    NSURLSessionDataTask *task = [[self session] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *transportErr) {
        void (^done)(NSString *, NSError *) = ^(NSString *text, NSError *err) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(text, err); });
        };
        if (transportErr) {
            NSString *msg = transportErr.code == NSURLErrorTimedOut
                ? @"请求超时（30s）" : [@"网络错误：" stringByAppendingString:transportErr.localizedDescription];
            done(nil, DeskModelErr(DeskModelClientErrorNetwork, msg));
            return;
        }
        NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        // 429：按 retry_after 退避一次（封顶 5s），仍 429 才报错
        if (status == 429 && allowRetry) {
            NSTimeInterval wait = DeskModelRetryAfter(data);
            if (wait <= 0 || wait > 5) wait = 2;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [self sendRoute:route messages:messages maxTokens:maxTokens allowRetry:NO
                     completion:completion];
            });
            return;
        }
        NSError *err = nil;
        NSString *text = DeskModelParseChatResponse(data, status, &err);
        done(text, err);
    }];
    [task resume];
}

+ (void)testRoute:(DeskModelRoute *)route
       completion:(void (^)(BOOL, NSString *, NSError *_Nullable))completion {
    if (!route) {
        NSError *err = DeskModelErr(DeskModelClientErrorNotConfigured, @"未设置 API Key");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, @"", err); });
        return;
    }
    NSDate *t0 = [NSDate date];
    NSArray *msgs = @[ @{ @"role": @"user", @"content": @"ping" } ];
    [self chatWithRoute:route messages:msgs maxTokens:16 completion:^(NSString *text, NSError *err) {
        if (err) { completion(NO, @"", err); return; }
        NSTimeInterval ms = -t0.timeIntervalSinceNow * 1000;
        completion(YES, [NSString stringWithFormat:@"%@ · HTTP 200 · 模型可用 · 往返 %.0fms",
                         route.model, ms], nil);
    }];
}

@end