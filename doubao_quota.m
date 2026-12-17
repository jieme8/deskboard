#import "doubao_quota.h"
#import <WebKit/WebKit.h>

static NSString *const kQuotaURL = @"https://www.doubao.com/chat/";
static NSString *const kHookMessage = @"deskboardDoubaoQuota";

// 在文档创建前注入：页面自己发 quota/summary 时带全套 a_bogus 签名，
// 这里只克隆响应文本，不发请求、不改页面行为。
static NSString *DCQuotaHookSource(void) {
    return [NSString stringWithFormat:@"(function(){"
        "function grab(text){try{window.webkit.messageHandlers.%@.postMessage(String(text).slice(0,200000));}catch(e){}}"
        "var of=window.fetch;"
        "if(of){window.fetch=function(){var a=arguments;var u=typeof a[0]==='string'?a[0]:(a[0]&&a[0].url)||'';"
        "return of.apply(this,a).then(function(r){if(u.indexOf('quota/summary')>=0){r.clone().text().then(grab);}return r;});};}"
        "var oo=XMLHttpRequest.prototype.open,os=XMLHttpRequest.prototype.send;"
        "XMLHttpRequest.prototype.open=function(m,u){this.__dcQuotaUrl=String(u);return oo.apply(this,arguments);};"
        "XMLHttpRequest.prototype.send=function(){var self=this;"
        "this.addEventListener('load',function(){if((self.__dcQuotaUrl||'').indexOf('quota/summary')>=0)grab(self.responseText);});"
        "return os.apply(this,arguments);};"
        "})();", kHookMessage];
}

@interface DeskDoubaoQuotaFetcher () <WKScriptMessageHandler, WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *webView;
@property (nonatomic, copy) void (^completion)(NSDictionary *, NSError *);
@property (nonatomic, strong) NSTimer *timeoutTimer;
@property (nonatomic, assign) BOOL done;
@end

@implementation DeskDoubaoQuotaFetcher

- (instancetype)init {
    if ((self = [super init])) _timeout = 25;
    return self;
}

- (void)dealloc {
    [_timeoutTimer invalidate];
    if (_webView) {
        _webView.navigationDelegate = nil;
        [_webView.configuration.userContentController removeScriptMessageHandlerForName:kHookMessage];
        [_webView stopLoading];
    }
}

- (void)finishWithJSON:(NSDictionary *)json error:(NSError *)error {
    if (_done) return;
    _done = YES;
    [_timeoutTimer invalidate]; _timeoutTimer = nil;
    if (_webView) {
        _webView.navigationDelegate = nil;
        [_webView.configuration.userContentController removeScriptMessageHandlerForName:kHookMessage];
        [_webView stopLoading];
        _webView = nil;
    }
    void (^cb)(NSDictionary *, NSError *) = _completion;
    _completion = nil;
    if (cb) cb(json, error);
}

- (void)fetchQuotaWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                   completion:(void (^)(NSDictionary *, NSError *))completion {
    [self finishWithJSON:nil error:nil];  // 取消上一次未完成抓取
    _done = NO;
    _completion = [completion copy];

    WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
    cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
    WKUserScript *script = [[WKUserScript alloc] initWithSource:DCQuotaHookSource()
        injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
    [cfg.userContentController addUserScript:script];
    [cfg.userContentController addScriptMessageHandler:self name:kHookMessage];

    WKWebView *web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1024, 768) configuration:cfg];
    web.navigationDelegate = self;
    _webView = web;

    __weak typeof(self) weakSelf = self;
    dispatch_group_t group = dispatch_group_create();
    for (NSHTTPCookie *c in cookies) {
        dispatch_group_enter(group);
        [cfg.websiteDataStore.httpCookieStore setCookie:c completionHandler:^{
            dispatch_group_leave(group);
        }];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || self->_done) return;
        self->_timeoutTimer = [NSTimer scheduledTimerWithTimeInterval:self.timeout
            target:self selector:@selector(onTimeout) userInfo:nil repeats:NO];
        [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:kQuotaURL]]];
    });
}

- (void)onTimeout {
    NSError *e = [NSError errorWithDomain:@"DeskDoubaoQuota" code:2
                                userInfo:@{NSLocalizedDescriptionKey: @"豆包页面额度抓取超时"}];
    [self finishWithJSON:nil error:e];
}

#pragma mark - WKScriptMessageHandler
- (void)userContentController:(WKUserContentController *)userContentController
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.name isEqualToString:kHookMessage]) return;
    NSString *text = DCObject(message.body, [NSString class]);
    NSData *data = text.length ? [text dataUsingEncoding:NSUTF8StringEncoding] : nil;
    id json = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![json isKindOfClass:[NSDictionary class]]) return;
    [self finishWithJSON:(NSDictionary *)json error:nil];
}

#pragma mark - WKNavigationDelegate
- (void)webView:(WKWebView *)webView didFailNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self finishWithJSON:nil error:error];
}
- (void)webView:(WKWebView *)webView didFailProvisionalNavigation:(WKNavigation *)navigation withError:(NSError *)error {
    [self finishWithJSON:nil error:error];
}

static id DCObject(id value, Class cls) { return [value isKindOfClass:cls] ? value : nil; }

@end
