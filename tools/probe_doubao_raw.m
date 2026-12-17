// 豆包页面原始抓取诊断（只读，不改产品代码）：
// 1) 记录页面所有 fetch/XHR 的 URL —— 看有没有签到 / 领取相关接口；
// 2) dump quota/summary 响应全文 —— 看有没有签到态字段（checkedInToday / todayBonus / streak）。
// 用法：probe_doubao_raw <输出目录> [超时秒，默认 40]
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import "doubao_credits.h"

static NSString *const kProbeMessage = @"deskboardProbe";

@interface DeskDoubaoRawProbe : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSMutableArray<NSString *> *urls;
@property (nonatomic, copy) NSString *outDir;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) BOOL gotBody;
@end

@implementation DeskDoubaoRawProbe

- (void)userContentController:(WKUserContentController *)ucc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if (![message.name isEqualToString:kProbeMessage]) return;
    NSDictionary *body = [message.body isKindOfClass:[NSDictionary class]] ? message.body : nil;
    if (!body) return;
    NSString *kind = body[@"kind"];
    NSString *url = body[@"url"] ?: @"";
    if ([kind isEqualToString:@"url"]) {
        [self.urls addObject:url];
        return;
    }
    if ([kind isEqualToString:@"body"]) {
        NSString *text = body[@"text"] ?: @"";
        NSString *path = [self.outDir stringByAppendingPathComponent:@"quota_summary_raw.json"];
        [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        self.gotBody = YES;
        printf("[body] %s (%lu bytes) -> %s\n", url.UTF8String,
               (unsigned long)text.length, path.UTF8String);
    }
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    printf("[nav] 页面加载完成\n");
}

- (void)finish {
    NSString *path = [self.outDir stringByAppendingPathComponent:@"request_urls.txt"];
    NSString *joined = [self.urls componentsJoinedByString:@"\n"];
    [joined writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    printf("\n=== 共记录 %lu 个请求 URL ===\n", (unsigned long)self.urls.count);
    for (NSString *u in self.urls) {
        // 只印可能与签到 / 额度 / 领取相关的，噪音太多
        NSString *low = u.lowercaseString;
        if ([low containsString:@"sign"] || [low containsString:@"check"] ||
            [low containsString:@"claim"] || [low containsString:@"quota"] ||
            [low containsString:@"incentive"] || [low containsString:@"reward"] ||
            [low containsString:@"task"] || [low containsString:@"daily"] ||
            [low containsString:@"bonus"] || [low containsString:@"activity"]) {
            printf("  ★ %s\n", u.UTF8String);
        }
    }
    printf("全部 URL -> %s\n", path.UTF8String);
    printf("quota/summary 抓取：%s\n", self.gotBody ? "成功" : "未抓到");
}

@end

static NSString *ProbeHookSource(void) {
    return [NSString stringWithFormat:
        @"(function(){"
         "function post(o){try{window.webkit.messageHandlers.%@.postMessage(o);}catch(e){}}"
         "var of=window.fetch;"
         "if(of){window.fetch=function(){var a=arguments;var u=typeof a[0]==='string'?a[0]:(a[0]&&a[0].url)||'';"
         "post({kind:'url',url:String(u)});"
         "return of.apply(this,a).then(function(r){"
         "if(String(u).indexOf('quota/summary')>=0){r.clone().text().then(function(t){"
         "post({kind:'body',url:String(u),text:String(t).slice(0,200000)});});}"
         "return r;});};}"
         "var oo=XMLHttpRequest.prototype.open,os=XMLHttpRequest.prototype.send;"
         "XMLHttpRequest.prototype.open=function(m,u){this.__u=String(u);return oo.apply(this,arguments);};"
         "XMLHttpRequest.prototype.send=function(){var self=this;"
         "post({kind:'url',url:self.__u||''});"
         "this.addEventListener('load',function(){"
         "if((self.__u||'').indexOf('quota/summary')>=0){"
         "post({kind:'body',url:self.__u,text:String(self.responseText).slice(0,200000)});}});"
         "return os.apply(this,arguments);};"
         "})();", kProbeMessage];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：probe_doubao_raw <输出目录> [超时秒]\n");
            return 2;
        }
        NSString *outDir = [NSString stringWithUTF8String:argv[1]];
        NSTimeInterval timeout = argc >= 3 ? [NSString stringWithUTF8String:argv[2]].doubleValue : 40.0;
        [[NSFileManager defaultManager] createDirectoryAtPath:outDir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        NSArray<NSHTTPCookie *> *cookies =
            DeskDoubaoLoadCookies(@"com.hujie.deskboard.doubao.session");
        printf("[cookie] %lu 个\n", (unsigned long)cookies.count);
        if (cookies.count == 0) {
            fprintf(stderr, "无豆包会话，先在菜单 ▸ 签到中心 ▸ 豆包工作 ▸ 登录\n");
            return 1;
        }

        DeskDoubaoRawProbe *probe = [DeskDoubaoRawProbe new];
        probe.outDir = outDir;
        probe.urls = [NSMutableArray array];

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        WKUserScript *script = [[WKUserScript alloc] initWithSource:ProbeHookSource()
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
        [cfg.userContentController addUserScript:script];
        [cfg.userContentController addScriptMessageHandler:probe name:kProbeMessage];
        WKWebView *web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1024, 768) configuration:cfg];
        web.navigationDelegate = probe;
        probe.web = web;

        dispatch_group_t group = dispatch_group_create();
        for (NSHTTPCookie *c in cookies) {
            dispatch_group_enter(group);
            [cfg.websiteDataStore.httpCookieStore setCookie:c completionHandler:^{
                dispatch_group_leave(group);
            }];
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            [web loadRequest:[NSURLRequest requestWithURL:
                [NSURL URLWithString:@"https://www.doubao.com/chat/"]]];
        });

        probe.timer = [NSTimer scheduledTimerWithTimeInterval:timeout
                                                       target:[NSBlockOperation blockOperationWithBlock:^{
            [probe finish];
            [NSApp terminate:nil];
        }] selector:@selector(main) userInfo:nil repeats:NO];
        [[NSRunLoop mainRunLoop] addTimer:probe.timer forMode:NSRunLoopCommonModes];

        [NSApp run];
        return 0;
    }
}
