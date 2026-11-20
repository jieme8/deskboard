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
NSURLRequest *DeskModelChatRequest(DeskModelRoute *route,
                                   NSArray<NSDictionary *> *messages,
                                   NSInteger maxTokens);
// 解析响应：成功返回正文（可能为空串，如思考吃满 max_tokens 时 finish_reason=length）；
// 失败返回 nil + 归一错误。httpStatus 由调用方传入。
NSString *_Nullable DeskModelParseChatResponse(NSData *data, NSInteger httpStatus,
                                               NSError *_Nullable *_Nullable err);
// 429 响应里的 retry_after（秒）；没有或非法 → 0。
NSTimeInterval DeskModelRetryAfter(NSData *data);

@interface DeskModelClient : NSObject
// completion 在主线程触发。route 为 nil → NotConfigured。
+ (void)chatWithRoute:(nullable DeskModelRoute *)route
             messages:(NSArray<NSDictionary *> *)messages
            maxTokens:(NSInteger)maxTokens
           completion:(void (^)(NSString *_Nullable text, NSError *_Nullable err))completion;
// 测试连接：最小请求（"ping"，max_tokens=16）验证 Key / 模型 / 接入点。
// 成功判据 = HTTP 200 且 choices 结构合法（正文为空也算成功，思考型模型会吃满 token）。
// detail 给人看：「MiniMax-M3 · HTTP 200 · 往返 820ms」。
+ (void)testRoute:(nullable DeskModelRoute *)route
       completion:(void (^)(BOOL ok, NSString *detail, NSError *_Nullable err))completion;
@end

NS_ASSUME_NONNULL_END