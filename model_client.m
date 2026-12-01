#import "model_client.h"

NSString *DeskModelClientErrorDomain(void) { return @"DeskModelClient"; }

static NSError *DeskModelErr(DeskModelClientError code, NSString *msg) {
    return [NSError errorWithDomain:DeskModelClientErrorDomain() code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

// 思考参数按厂商补（2026-12-01 实测确认的各家口径）：
//   LongCat：thinking:{type:enabled} 开思考；thinking_budget 固定 65536，传别的被忽略。
//             开思考后 temperature 被服务端固定成 1.0，不发 temperature 更稳。
//   MiniMax：thinking:{type:adaptive} 保持思考开启（M3.1-Flash 强制思考，传 disabled 直接 400）；
//             reasoning_split=true 把思考内容拆到 reasoning_content。
//             输出上限走 max_completion_tokens（新字段，官方推荐）。
// 只给「测试连接」用 —— 业务调用的 maxTokens 是按 JSON 长度/超时单独调过的，不动。
static void DeskModelApplyThinking(NSMutableDictionary *body, DeskModelRoute *route) {
    if ([route.providerID isEqualToString:@"longcat"]) {
        body[@"thinking"] = @{ @"type": @"enabled" };
        NSInteger budget = DeskModelProviderThinkingBudget(DeskModelProviderLongCat, route.model,
                                                           route.thinking);
        if (budget > 0) body[@"thinking_budget"] = @(budget);
    } else if ([route.providerID isEqualToString:@"minimax"]) {
        body[@"thinking"] = @{ @"type": @"adaptive" };
        body[@"reasoning_split"] = @YES;
    }
}

static NSURLRequest *DeskModelBuildRequest(DeskModelRoute *route,
                                          NSArray<NSDictionary *> *messages,
                                          NSInteger maxTokens,
                                          NSTimeInterval timeout,
                                          BOOL thinking,
                                          BOOL useCompletionTokens) {
    NSURL *url = [NSURL URLWithString:[route.baseURL stringByAppendingString:@"/chat/completions"]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = timeout > 0 ? timeout : 30;
    [req setValue:[@"Bearer " stringByAppendingString:route.apiKey] forHTTPHeaderField:@"Authorization"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    NSMutableDictionary *body = [@{ @"model": route.model,
                                    @"messages": messages ?: @[],
                                    @"max_tokens": @(MAX(1, maxTokens)),
                                    @"stream": @NO } mutableCopy];
    if (thinking) {
        DeskModelApplyThinking(body, route);
        // 输出上限字段按厂商：MiniMax 走 max_completion_tokens（新字段，官方推荐）；
        // LongCat 只认 max_tokens（传 max_completion_tokens 不生效，超 max_tokens 直接 400）。
        if (useCompletionTokens && [route.providerID isEqualToString:@"minimax"]) {
            body[@"max_completion_tokens"] = @(MAX(1, maxTokens));
            [body removeObjectForKey:@"max_tokens"];
        }
    }
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:NULL];
    return req;
}

NSURLRequest *DeskModelChatRequestWithTimeout(DeskModelRoute *route,
                                               NSArray<NSDictionary *> *messages,
                                               NSInteger maxTokens,
                                               NSTimeInterval timeout) {
    return DeskModelBuildRequest(route, messages, maxTokens, timeout, NO, NO);
}

// 「按厂商能力拉满」的请求体：思考开满 + 输出上限用模型的最大值。
NSURLRequest *DeskModelChatRequestMaxPower(DeskModelRoute *route,
                                            NSArray<NSDictionary *> *messages,
                                            NSInteger maxTokens,
                                            NSTimeInterval timeout) {
    return DeskModelBuildRequest(route, messages, maxTokens, timeout, YES, YES);
}

NSURLRequest *DeskModelChatRequest(DeskModelRoute *route,
                                   NSArray<NSDictionary *> *messages,
                                   NSInteger maxTokens) {
    return DeskModelChatRequestWithTimeout(route, messages, maxTokens, 30.0);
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

// 厂商把「容量不足」这类临时拥塞单列成一个错误码（LongCat：error.type=cluster_overloaded）。
// 它跟 Key 无效 / 模型名写错是两回事 —— 重试就好，不该报成「配置有问题」。
static BOOL DeskModelServerOverloaded(NSDictionary *json) {
    NSDictionary *e = [json[@"error"] isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    NSString *type = [e[@"type"] isKindOfClass:[NSString class]] ? e[@"type"] : nil;
    if ([type isEqualToString:@"cluster_overloaded"]) return YES;
    NSString *code = [e[@"code"] isKindOfClass:[NSString class]] ? e[@"code"] : nil;
    return [code isEqualToString:@"service_unavailable"];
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
    if (httpStatus == 503) {
        // 容量不足是「服务忙」，不是配置有问题 —— 换个说法，别让用户去查 Key。
        if (err) *err = DeskModelErr(DeskModelClientErrorHTTP,
            [NSString stringWithFormat:@"服务繁忙（HTTP 503）%@",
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
    if (!message) {
        if (err) *err = DeskModelErr(DeskModelClientErrorBadResponse, @"响应缺少 message");
        return nil;
    }
    id rawContent = message[@"content"];
    if ([rawContent isKindOfClass:[NSString class]]) return rawContent;
    // content 不是字符串（缺键或 JSON null）有两种来路：
    //  ① 思考型模型把 max_tokens 全花在 reasoning_content 上，正文一个字都没吐（LongCat 就是这样：
    //     finish_reason=length，message 里只有 role + reasoning_content，连 content 键都没有）；
    //  ② 真的坏响应。
    // ① 是合法结构：正文当空串交回去，调用方按「空回复回落本地」处理，测试连接也算连上。
    id reasoning = message[@"reasoning_content"];
    NSString *finish = [first[@"finish_reason"] isKindOfClass:[NSString class]] ? first[@"finish_reason"] : nil;
    BOOL thinkingOnly = [reasoning isKindOfClass:[NSString class]] || [finish isEqualToString:@"length"];
    if (thinkingOnly) return @"";
    if (err) *err = DeskModelErr(DeskModelClientErrorBadResponse, @"响应缺少 message.content");
    return nil;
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
    [self chatWithRoute:route messages:messages maxTokens:maxTokens timeout:0 completion:completion];
}

+ (void)chatWithRoute:(DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
             timeout:(NSTimeInterval)timeout
           completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    if (!route) {
        NSError *err = DeskModelErr(DeskModelClientErrorNotConfigured, @"默认模型未配置 API Key");
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
        return;
    }
    [self sendRoute:route messages:messages maxTokens:maxTokens timeout:timeout
            attempt:0 overloadUntil:[NSDate dateWithTimeIntervalSinceNow:kDeskModelOverloadBudgetChat]
        maxPower:NO completion:completion];
}

// 429 限流：最多试 3 次，按 retry_after 退避（封顶 5s）。
static const NSInteger kDeskModelMaxAttempts = 3;
// 503 容量不足按「时间预算」重试而不是固定次数：实测 LongCat 集群过载的窗口从几秒到两分多钟都有
// （2026-12-01 连续 12 次 503，123 秒后才恢复），固定次数要么不够要么白等。
// 聊天链路预算短（别拖住界面），测试连接是用户主动点的、可以多等。
static const NSTimeInterval kDeskModelOverloadBudgetChat = 20.0;
static const NSTimeInterval kDeskModelOverloadBudgetTest = 75.0;

+ (void)sendRoute:(DeskModelRoute *)route
         messages:(NSArray<NSDictionary *> *)messages
        maxTokens:(NSInteger)maxTokens
         timeout:(NSTimeInterval)timeout
          attempt:(NSInteger)attempt
    overloadUntil:(NSDate *)overloadUntil
        maxPower:(BOOL)maxPower
       completion:(void (^)(NSString *_Nullable, NSError *_Nullable))completion {
    NSURLRequest *req = maxPower
        ? DeskModelChatRequestMaxPower(route, messages, maxTokens, timeout)
        : DeskModelChatRequestWithTimeout(route, messages, maxTokens, timeout);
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
        // 429：按 retry_after 退避（封顶 5s）
        if (status == 429 && attempt + 1 < kDeskModelMaxAttempts) {
            NSTimeInterval wait = DeskModelRetryAfter(data);
            if (wait <= 0 || wait > 5) wait = 2;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
                           dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                [self sendRoute:route messages:messages maxTokens:maxTokens timeout:timeout
                        attempt:attempt + 1 overloadUntil:overloadUntil maxPower:maxPower
                        completion:completion];
            });
            return;
        }
        // 503：接入点容量不足（LongCat 集群过载）。厂商明确说 service_unavailable 才算，
        // 免得把别家真正的 503 也当成「等会儿就好」。退避 2/4/8/16/30 秒，在预算内一直试。
        if (status == 503) {
            id parsed = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
            NSDictionary *json = [parsed isKindOfClass:[NSDictionary class]] ? parsed : nil;
            if (json && DeskModelServerOverloaded(json)) {
                NSTimeInterval left = [overloadUntil timeIntervalSinceNow];
                if (left > 0.5) {
                    static const NSTimeInterval kBackoff[] = { 2, 4, 8, 16, 30 };
                    NSInteger idx = MIN(attempt, (NSInteger)(sizeof(kBackoff)/sizeof(kBackoff[0])) - 1);
                    NSTimeInterval wait = MIN(kBackoff[idx], left);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(wait * NSEC_PER_SEC)),
                                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                        [self sendRoute:route messages:messages maxTokens:maxTokens timeout:timeout
                                attempt:attempt + 1 overloadUntil:overloadUntil maxPower:maxPower
                                completion:completion];
                    });
                    return;
                }
            }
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
    // 测试连接按「厂商能力拉满」跑：思考开到底、输出上限给到模型的最大值
    // （用户在模型配置里设的，默认就是上限）。
    // 预算不能只给 16：思考型模型（LongCat / M3 系列）会把这点 token 全花在 reasoning 上，
    // 正文一个字都不吐，看着像「响应缺少 message.content」，其实是预算太小。
    // 超时也放宽，思考型模型 30s 不够用。
    // 容量不足（503）的重试预算给足 —— 接入点过载时不等它恢复就报「连接失败」是冤枉人。
    NSInteger budget = route.maxOutputTokens > 0 ? route.maxOutputTokens : 512;
    [self sendRoute:route messages:msgs maxTokens:budget timeout:90.0 attempt:0
        overloadUntil:[NSDate dateWithTimeIntervalSinceNow:kDeskModelOverloadBudgetTest]
        maxPower:YES
         completion:^(NSString *text, NSError *err) {
        if (err) { completion(NO, @"", err); return; }
        NSTimeInterval ms = -t0.timeIntervalSinceNow * 1000;
        NSString *note = text.length ? @"" : @"（思考吃满预算，结构合法）";
        completion(YES, [NSString stringWithFormat:@"%@ · HTTP 200 · 模型可用%@ · 往返 %.0fms",
                         route.model, note, ms], nil);
    }];
}

@end