// 模型统一调用口：OpenAI 兼容 /chat/completions。项目里所有模型调用只走这里，
// 参数只从 DeskModelConfig 的 route 取。错误归一成中文 NSError，429 按 retry_after 退避一次。
// 请求构造与响应解析是纯函数，verify_models 直接喂样本断言，不联网。
#import <Foundation/Foundation.h>
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskModelClientError) {
    DeskModelClientErrorNotConfigured = 1,   // 默认模型没配 Key
    DeskModelClientErrorUnauthorized,        // 401/403，或 MiniMax base_resp 1004
    DeskModelClientErrorRateLimited,         // 429（退避重试一次后仍 429）
    DeskModelClientErrorHTTP,                // 其他非 200 / base_resp 非 0
    DeskModelClientErrorNetwork,             // 传输层失败 / 超时
    DeskModelClientErrorBadResponse,         // 200 但结构不对
};
NSString *DeskModelClientErrorDomain(void);

// —— 纯函数 ——
// POST {baseURL}/chat/completions，Bearer key，stream=false。maxTokens 至少 1。
// 带超时的请求构造。默认 30 秒对思考型模型不够（磁盘分类一批 15 条经常跑不过 30 秒，
// 整批判废落规则），所以给磁盘层开一个口子。
NSURLRequest *DeskModelChatRequestWithTimeout(DeskModelRoute *route,
                                               NSArray<NSDictionary *> *messages,
                                               NSInteger maxTokens,
                                               NSTimeInterval timeout);
NSURLRequest *DeskModelChatRequest(DeskModelRoute *route,
                                   NSArray<NSDictionary *> *messages,
                                   NSInteger maxTokens);
// 「按厂商能力拉满」的请求构造：思考开满 + 输出上限用模型的最大值。
// 只给「测试连接」用（业务调用的 maxTokens 是按 JSON 长度/超时单独调过的，不动）。
NSURLRequest *DeskModelChatRequestMaxPower(DeskModelRoute *route,
                                            NSArray<NSDictionary *> *messages,
                                            NSInteger maxTokens,
                                            NSTimeInterval timeout);
// 解析响应：成功返回正文（可能为空串，如思考吃满 max_tokens 时 finish_reason=length，
// 或思考型模型只回 reasoning_content、没有 content 键）；
// 失败返回 nil + 归一错误。httpStatus 由调用方传入。
NSString *_Nullable DeskModelParseChatResponse(NSData *data, NSInteger httpStatus,
                                               NSError *_Nullable *_Nullable err);
// 429 响应里的 retry_after（秒）；没有或非法 → 0。
NSTimeInterval DeskModelRetryAfter(NSData *data);

// —— Anthropic Messages 通道（服务端联网搜索 web_search）——
// MiniMax 的 web_search 是 Server Tool：模型在厂商服务器上自己联网搜，只挂在 Anthropic 兼容端点
// /anthropic/v1/messages 上，**同一把 Key、不用额外申请**；OpenAI 兼容的 /chat/completions 没有这个能力。
// 端点从 route.baseURL 推导（去掉尾部 /v1 再拼 /anthropic/v1/messages），国内/国际接入点自动对上。
// 请求构造与响应解析都是纯函数，断言可直接喂样本。
NSURLRequest *DeskModelChatRequestAnthropic(DeskModelRoute *route,
                                            NSArray<NSDictionary *> *messages,
                                            NSInteger maxTokens,
                                            NSTimeInterval timeout,
                                            BOOL webSearch);
// 解析响应：成功返回正文（可能为空串，例如思考吃满 max_tokens 时只回了搜索前言）。
// 失败返回 nil + 归一错误。httpStatus 由调用方传入。
NSString *_Nullable DeskModelParseAnthropicResponse(NSData *data, NSInteger httpStatus,
                                                     NSError *_Nullable *_Nullable err);

@interface DeskModelClient : NSObject
// Token 用量上报口：每次拿到最终响应（成功或失败）回调一次，传原始 data 由接方解析 usage。
// source = 业务来源标签（"磁盘分类"/"告警解读"…），由发起方经 source: 变体传入。
// 重试中的中间 429/503 不上报（服务端没推理、不耗 token）。不设就是不上报（verify 保持纯函数）。
// 回调在 URLSession 后台队列触发，接方若碰 UI 需自行切主线程。
+ (void)setUsageReport:(nullable void (^)(NSData *data, NSString *model,
                                          NSString *provider, NSString *source,
                                          BOOL ok))report;
// 自建请求（如工资基准为抓 usage 自写的通道）用它补报一次，走同一个 sink。
+ (void)reportUsageForData:(nullable NSData *)data model:(nullable NSString *)model
                  provider:(nullable NSString *)provider source:(nullable NSString *)source
                        ok:(BOOL)ok;
// completion 在主线程触发。route 为 nil → NotConfigured。
// 带业务来源标签的变体：source 只进账本，不进请求体/prompt。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
               source:(nullable NSString *)source
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 带超时 + 来源标签的变体。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
             timeout:(NSTimeInterval)timeout
               source:(nullable NSString *)source
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;

+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 同上，但自己指定超时（思考型模型要更久）。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
             timeout:(NSTimeInterval)timeout
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 同上，但走 Anthropic Messages 通道；webSearch=YES 时挂上网购（web_search）Server Tool。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
             timeout:(NSTimeInterval)timeout
           webSearch:(BOOL)webSearch
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 同上，带来源标签。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
             timeout:(NSTimeInterval)timeout
           webSearch:(BOOL)webSearch
               source:(nullable NSString *)source
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 测试连接：最小请求（"ping"）验证 Key / 模型 / 接入点。
// 预算给到 512、超时 60s —— 思考型模型（LongCat / M3 系列）16 token 全花在思考上会交白卷。
// 成功判据 = HTTP 200 且 choices 结构合法（正文为空也算成功，思考型模型会吃满 token）。
// detail 给人看：「MiniMax-M3 · HTTP 200 · 模型可用 · 往返 820ms」。
+ (void)testRoute:(nullable DeskModelRoute *)route
       completion:(void (^)(BOOL ok, NSString *detail, NSError *_Nullable err))completion;
@end

NS_ASSUME_NONNULL_END