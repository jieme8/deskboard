#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 豆包额度抓取器：用隐藏 WKWebView 打开豆包网页版，页面自带 a_bogus 签名发的
// quota/summary 请求由 JS hook 捕获，回传真实 JSON。不改变用户日常浏览器登录态。
@interface DeskDoubaoQuotaFetcher : NSObject
// cookies 来自 provider 的 keychain 会话；解析失败 / 超时 / 无签名响应都会回调 error。
- (void)fetchQuotaWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                   completion:(void (^)(NSDictionary *_Nullable json, NSError *_Nullable error))completion;
@property (nonatomic, assign) NSTimeInterval timeout;
@end

NS_ASSUME_NONNULL_END
