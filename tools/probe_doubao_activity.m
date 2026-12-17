// 豆包「免费用豆包」活动页原始抓取诊断（只读，不改产品代码）：
// 签到活动页是 https://www.doubao.com/pc/agent-explore（非 /chat/），
// 本工具加载该页，记录所有 fetch/XHR URL，并把每个 JSON 响应体落盘，
// 用于定位真实的「今日是否已签到 / 今日奖励 / 累计签到」字段。
// 用法：probe_doubao_activity <输出目录> [超时秒，默认 45] [URL]
#import <AppKit/AppKit.h>
#import <WebKit/WebKit.h>
#import "doubao_credits.h"

static NSString *const kProbeMessage = @"deskboardProbeAct";

@interface DeskDoubaoActivityProbe : NSObject <WKScriptMessageHandler, WKNavigationDelegate>
@property (nonatomic, strong) WKWebView *web;
@property (nonatomic, strong) NSMutableArray<NSString *> *urls;
@property (nonatomic, copy) NSString *outDir;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) NSInteger bodyCount;
@property (nonatomic, strong) NSMutableArray<NSString *> *bodyIndex;
@end

@implementation DeskDoubaoActivityProbe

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
        if (text.length < 2) return;
        // 只留 JSON 响应，避免把 HTML / JS 资源写满磁盘。
        NSString *head = [text stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!([head hasPrefix:@"{"] || [head hasPrefix:@"["])) return;
        self.bodyCount += 1;
        NSString *name = [NSString stringWithFormat:@"body_%03ld.json", (long)self.bodyCount];
        NSString *path = [self.outDir stringByAppendingPathComponent:name];
        [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        // 记一条「文件 -> URL」索引，便于事后对照。
        [self.bodyIndex addObject:[NSString stringWithFormat:@"%@\t%@", name, url]];
        // 命中签到关键词就立刻打印，省得翻文件。
        NSString *low = text.lowercaseString;
        BOOL hit = [low containsString:@"sign"] || [low containsString:@"checkin"] ||
                   [low containsString:@"check_in"] || [low containsString:@"daily"] ||
                   [low containsString:@"streak"] || [low containsString:@"bonus"] ||
                   [low containsString:@"reward"] || [low containsString:@"incentive"];
        printf("[body] %s (%lu bytes)%s\n", url.UTF8String, (unsigned long)text.length,
               hit ? "  ★含签到关键词" : "");
    }
}

- (void)webView:(WKWebView *)webView didFinishNavigation:(WKNavigation *)navigation {
    printf("[nav] 页面加载完成\n");
    // 打印最终落地 URL / 标题 / 可见文本前段，判断页面是否真的渲染了活动内容。
    [webView evaluateJavaScript:
        @"(function(){return JSON.stringify({href:location.href,title:document.title,"
         "text:(document.body?document.body.innerText:'').slice(0,1200)});})()"
        completionHandler:^(id result, NSError *error) {
        if ([result isKindOfClass:[NSString class]]) {
            printf("[page] %s\n", [(NSString *)result UTF8String]);
        }
    }];
}

- (void)finish {
    NSString *path = [self.outDir stringByAppendingPathComponent:@"request_urls.txt"];
    [[self.urls componentsJoinedByString:@"\n"] writeToFile:path atomically:YES
        encoding:NSUTF8StringEncoding error:NULL];
    NSString *idxPath = [self.outDir stringByAppendingPathComponent:@"body_index.txt"];
    [[self.bodyIndex componentsJoinedByString:@"\n"] writeToFile:idxPath atomically:YES
        encoding:NSUTF8StringEncoding error:NULL];
    printf("\n=== 共记录 %lu 个请求 URL，%ld 个 JSON 响应体 ===\n",
           (unsigned long)self.urls.count, (long)self.bodyCount);
    printf("URL  -> %s\n索引 -> %s\n", path.UTF8String, idxPath.UTF8String);
}

@end

static NSString *ProbeHookSource(void) {
    return [NSString stringWithFormat:
        @"(function(){"
         "function post(o){try{window.webkit.messageHandlers.%@.postMessage(o);}catch(e){}}"
         "function grab(u,t){try{post({kind:'body',url:String(u),text:String(t).slice(0,400000)});}catch(e){}}"
         "var of=window.fetch;"
         "if(of){window.fetch=function(){var a=arguments;var u=typeof a[0]==='string'?a[0]:(a[0]&&a[0].url)||'';"
         "post({kind:'url',url:String(u)});"
         "return of.apply(this,a).then(function(r){"
         "try{r.clone().text().then(function(t){grab(u,t);});}catch(e){}"
         "return r;});};}"
         "var oo=XMLHttpRequest.prototype.open,os=XMLHttpRequest.prototype.send;"
         "XMLHttpRequest.prototype.open=function(m,u){this.__u=String(u);return oo.apply(this,arguments);};"
         "XMLHttpRequest.prototype.send=function(){var self=this;"
         "post({kind:'url',url:self.__u||''});"
         "this.addEventListener('load',function(){"
         "try{grab(self.__u||'',self.responseText);}catch(e){}});"
         "return os.apply(this,arguments);};"
         "})();", kProbeMessage];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：probe_doubao_activity <输出目录> [超时秒] [URL] [UserAgent]\n");
            return 2;
        }
        NSString *outDir = [NSString stringWithUTF8String:argv[1]];
        NSTimeInterval timeout = argc >= 3 ? [NSString stringWithUTF8String:argv[2]].doubleValue : 45.0;
        NSString *target = argc >= 4 ? [NSString stringWithUTF8String:argv[3]]
                                     : @"https://www.doubao.com/pc/agent-explore";
        NSString *ua = argc >= 5 ? [NSString stringWithUTF8String:argv[4]] : nil;
        setvbuf(stdout, NULL, _IONBF, 0);   // 重定向到文件时也实时可见，避免被 kill 丢日志
        [[NSFileManager defaultManager] createDirectoryAtPath:outDir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        NSArray<NSHTTPCookie *> *cookies =
            DeskDoubaoLoadCookies(@"com.hujie.deskboard.doubao.session");
        printf("[cookie] %lu 个\n[target] %s\n", (unsigned long)cookies.count, target.UTF8String);
        if (cookies.count == 0) {
            fprintf(stderr, "无豆包会话，先在菜单 ▸ 签到中心 ▸ 豆包工作 ▸ 登录\n");
            return 1;
        }

        DeskDoubaoActivityProbe *probe = [DeskDoubaoActivityProbe new];
        probe.outDir = outDir;
        probe.urls = [NSMutableArray array];
        probe.bodyIndex = [NSMutableArray array];

        WKWebViewConfiguration *cfg = [WKWebViewConfiguration new];
        cfg.websiteDataStore = [WKWebsiteDataStore nonPersistentDataStore];
        WKUserScript *script = [[WKUserScript alloc] initWithSource:ProbeHookSource()
            injectionTime:WKUserScriptInjectionTimeAtDocumentStart forMainFrameOnly:NO];
        [cfg.userContentController addUserScript:script];
        [cfg.userContentController addScriptMessageHandler:probe name:kProbeMessage];
        WKWebView *web = [[WKWebView alloc] initWithFrame:NSMakeRect(0, 0, 1280, 900) configuration:cfg];
        web.navigationDelegate = probe;
        if (ua.length) web.customUserAgent = ua;
        probe.web = web;

        dispatch_group_t group = dispatch_group_create();
        for (NSHTTPCookie *c in cookies) {
            dispatch_group_enter(group);
            [cfg.websiteDataStore.httpCookieStore setCookie:c completionHandler:^{
                dispatch_group_leave(group);
            }];
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            [web loadRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:target]]];
        });

        probe.timer = [NSTimer timerWithTimeInterval:timeout repeats:NO block:^(NSTimer *t) {
            [probe finish];
            [NSApp terminate:nil];
        }];
        [[NSRunLoop mainRunLoop] addTimer:probe.timer forMode:NSRunLoopCommonModes];

        [NSApp run];
        return 0;
    }
}
