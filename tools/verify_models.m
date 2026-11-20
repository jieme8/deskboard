// 模型配置断言：预设注册表 / 掩码 / 读写往返 / 0600 / .bak / 坏 JSON 容错 /
// 非法值拒绝 / 路由 / 请求构造 / 响应解析 + main.m 与 build.sh 源码闸。
// 全程不联网（真实链路由 try_models test/probe 跑）。
#import <Foundation/Foundation.h>
#import "model_config.h"
#import "model_client.h"

static int gFail = 0;
static int gPass = 0;

static void Check(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (ok) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "  ✗ %s\n", msg.UTF8String);
    }
}

static NSData *J(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

static NSString *ReadSource(NSString *root, NSString *name) {
    return [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:name]
                                   encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : @".";

        // ---- 1. 预设注册表 ----
        Check(DeskModelProviderCount() == 2, @"预设数量应为 2");
        Check(DeskModelProviderValid(DeskModelProviderMiniMax), @"minimax 应合法");
        Check(DeskModelProviderValid(DeskModelProviderLongCat), @"longcat 应合法");
        Check(!DeskModelProviderValid((DeskModelProvider)-1) && !DeskModelProviderValid((DeskModelProvider)2),
              @"越界 provider 应非法");
        Check([DeskModelProviderID(DeskModelProviderMiniMax) isEqualToString:@"minimax"], @"minimax ID");
        Check([DeskModelProviderID(DeskModelProviderLongCat) isEqualToString:@"longcat"], @"longcat ID");
        Check([DeskModelProviderName(DeskModelProviderLongCat) isEqualToString:@"美团 LongCat"], @"longcat 显示名");
        NSArray *mmModels = DeskModelProviderModels(DeskModelProviderMiniMax);
        Check([mmModels containsObject:@"MiniMax-M3"] && [mmModels containsObject:@"MiniMax-M3.1-Flash"],
              @"MiniMax 预设模型应含 M3 / M3.1-Flash");
        Check([DeskModelProviderDefaultModel(DeskModelProviderMiniMax) isEqualToString:@"MiniMax-M3"],
              @"MiniMax 默认模型应是 M3（按量付费，不要求订阅）");
        Check([DeskModelProviderModels(DeskModelProviderLongCat) containsObject:@"LongCat-2.5"],
              @"LongCat 预设模型应含 LongCat-2.5");
        for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
            NSArray *urls = DeskModelProviderBaseURLs(p);
            Check(urls.count >= 1, @"provider %ld 至少一个接入点", (long)p);
            for (NSString *u in urls) {
                Check([u hasPrefix:@"https://"], @"接入点必须 https：%@", u);
                Check([u hasSuffix:@"/v1"] && ![u hasSuffix:@"/"], @"接入点应含 /v1 且无尾斜杠：%@", u);
            }
            Check([urls containsObject:DeskModelProviderDefaultBaseURL(p)], @"默认接入点应在列表里");
            Check([DeskModelProviderKeyPageURL(p) hasPrefix:@"https://"], @"Key 申请页应 https");
            Check(DeskModelProviderKeyHint(p).length > 0, @"Key 申请提示非空");
            Check([DeskModelProviderModels(p) containsObject:DeskModelProviderDefaultModel(p)],
                  @"默认模型应在预设列表");
        }
        Check([DeskModelProviderBaseURLs(DeskModelProviderMiniMax).firstObject
               isEqualToString:@"https://api.minimaxi.com/v1"], @"MiniMax 默认接入点应是国内");
        Check([DeskModelBaseURLLabel(DeskModelProviderMiniMax, @"https://api.minimaxi.com/v1")
               isEqualToString:@"国内 api.minimaxi.com"], @"国内接入点标签");
        Check([DeskModelBaseURLLabel(DeskModelProviderMiniMax, @"https://api.minimax.io/v1")
               isEqualToString:@"国际 api.minimax.io"], @"国际接入点标签");

        // ---- 2. 掩码 ----
        NSString *longKey = @"eyJhbGciOiJSUzI1NiIsInR5cCI6IkpXVCJ9.middle-secret-payload.9v2A";
        NSString *masked = DeskModelMaskKey(longKey);
        Check([masked isEqualToString:@"eyJh…9v2A"], @"长 Key 掩码应为前4…后4，实得 %@", masked);
        Check(![masked containsString:@"middle-secret"], @"掩码不得泄露中段");
        Check(![masked isEqualToString:longKey], @"掩码不得等于完整 Key");
        Check([DeskModelMaskKey(@"short") isEqualToString:@"…"], @"短 Key 全遮");
        Check([DeskModelMaskKey(@"") isEqualToString:@""], @"空 Key 掩码为空串");

        // ---- 3. 配置读写（临时目录，不碰用户存档）----
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"deskboard-verify-models-%d", getpid()]];
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
        NSString *path = [tmp stringByAppendingPathComponent:@"models.json"];
        DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:path];
        [cfg load];
        Check(![cfg hasKeyForProvider:DeskModelProviderMiniMax], @"初始无 Key");
        Check(cfg.defaultProvider == DeskModelProviderMiniMax, @"默认供应商应是 MiniMax");
        Check(cfg.activeRoute == nil, @"无 Key 时 activeRoute 应为 nil");
        Check([[cfg modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3"], @"初始模型回预设");
        Check([[cfg baseURLForProvider:DeskModelProviderLongCat]
              isEqualToString:@"https://api.longcat.chat/openai/v1"], @"LongCat 初始接入点回预设");

        NSError *err = nil;
        Check(![cfg setApiKey:@"   " forProvider:DeskModelProviderMiniMax error:&err], @"空白 Key 应拒绝");
        Check(err != nil, @"空白 Key 应带错误");
        Check(![cfg hasKeyForProvider:DeskModelProviderMiniMax], @"拒绝后仍无 Key");
        Check([cfg setApiKey:[@"  " stringByAppendingString:longKey]
               forProvider:DeskModelProviderMiniMax error:NULL], @"合法 Key 应接受");
        Check([[cfg apiKeyForProvider:DeskModelProviderMiniMax] isEqualToString:longKey], @"Key 首尾空白应去掉");
        Check([[cfg maskedKeyForProvider:DeskModelProviderMiniMax] isEqualToString:@"eyJh…9v2A"], @"掩码口");
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
        Check([attrs[NSFilePosixPermissions] integerValue] == 0600, @"models.json 权限应 0600，实得 %@",
              attrs[NSFilePosixPermissions]);

        Check(![cfg setModel:@"GPT-9" forProvider:DeskModelProviderMiniMax], @"不在预设的模型应拒绝");
        Check([[cfg modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3"], @"拒绝后模型不变");
        Check([cfg setModel:@"MiniMax-M3.1-Flash" forProvider:DeskModelProviderMiniMax], @"预设内模型应接受");
        Check(![cfg setBaseURL:@"https://evil.example/v1" forProvider:DeskModelProviderMiniMax],
              @"不在预设的接入点应拒绝");
        Check([cfg setBaseURL:@"https://api.minimax.io/v1" forProvider:DeskModelProviderMiniMax],
              @"预设内接入点应接受");
        Check([cfg setDefaultProvider:DeskModelProviderLongCat], @"切默认供应商");
        Check(cfg.activeRoute == nil, @"默认供应商无 Key 时 activeRoute 仍 nil");
        DeskModelRoute *r = [cfg routeForProvider:DeskModelProviderMiniMax];
        Check(r != nil, @"有 Key 的供应商应有 route");
        Check([r.baseURL isEqualToString:@"https://api.minimax.io/v1"], @"route.baseURL");
        Check([r.model isEqualToString:@"MiniMax-M3.1-Flash"], @"route.model");
        Check([r.apiKey isEqualToString:longKey], @"route.apiKey");
        Check([r.providerName isEqualToString:@"MiniMax"], @"route.providerName");

        // 重载往返
        DeskModelConfig *cfg2 = [[DeskModelConfig alloc] initWithPath:path];
        Check([cfg2 load], @"重载应成功");
        Check(cfg2.defaultProvider == DeskModelProviderLongCat, @"往返：默认供应商");
        Check([[cfg2 modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3.1-Flash"],
              @"往返：模型");
        Check([[cfg2 baseURLForProvider:DeskModelProviderMiniMax] isEqualToString:@"https://api.minimax.io/v1"],
              @"往返：接入点");
        Check([[cfg2 apiKeyForProvider:DeskModelProviderMiniMax] isEqualToString:longKey], @"往返：Key");

        // .bak：再存一次，旧版本应备份且 0600
        NSString *bak = [path stringByAppendingString:@".bak"];
        NSData *before = [NSData dataWithContentsOfFile:path];
        [cfg2 setModel:@"MiniMax-M3" forProvider:DeskModelProviderMiniMax];
        NSData *bakData = [NSData dataWithContentsOfFile:bak];
        Check([bakData isEqualToData:before], @".bak 应是覆盖前的内容");
        NSDictionary *bakAttrs = [[NSFileManager defaultManager] attributesOfItemAtPath:bak error:NULL];
        Check([bakAttrs[NSFilePosixPermissions] integerValue] == 0600, @".bak 权限应 0600");

        // 清除：Key 没了，模型/接入点回预设
        Check([cfg2 clearProvider:DeskModelProviderMiniMax], @"清除应成功");
        Check(![cfg2 hasKeyForProvider:DeskModelProviderMiniMax], @"清除后无 Key");
        Check([[cfg2 modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3"], @"清除后模型回预设");
        Check([[cfg2 baseURLForProvider:DeskModelProviderMiniMax] isEqualToString:@"https://api.minimaxi.com/v1"],
              @"清除后接入点回预设");
        Check([cfg2 routeForProvider:DeskModelProviderMiniMax] == nil, @"清除后 route 为 nil");

        // 坏 JSON：不崩、回默认、留档 .bad；下次 save 修复
        [@"{garbage not json" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        DeskModelConfig *cfg3 = [[DeskModelConfig alloc] initWithPath:path];
        Check(![cfg3 load], @"坏 JSON load 应返回 NO");
        Check(![cfg3 hasKeyForProvider:DeskModelProviderMiniMax], @"坏 JSON 后回默认（无 Key）");
        Check([[NSFileManager defaultManager] fileExistsAtPath:[path stringByAppendingString:@".bad"]],
              @"坏文件应留档 .bad");
        Check([cfg3 setApiKey:longKey forProvider:DeskModelProviderMiniMax error:NULL], @"坏档后仍可写入");
        DeskModelConfig *cfg4 = [[DeskModelConfig alloc] initWithPath:path];
        Check([cfg4 load] && [cfg4 hasKeyForProvider:DeskModelProviderMiniMax], @"save 应修复坏档");

        // 未知模型/接入点的存档：回预设而不是照单全收
        NSDictionary *weird = @{ @"version": @1, @"defaultProvider": @"minimax",
            @"providers": @{ @"minimax": @{ @"apiKey": longKey, @"model": @"GPT-9",
                                            @"baseURL": @"https://evil.example/v1" } } };
        NSData *wd = [NSJSONSerialization dataWithJSONObject:weird options:0 error:NULL];
        [wd writeToFile:path options:NSDataWritingAtomic error:NULL];
        DeskModelConfig *cfg5 = [[DeskModelConfig alloc] initWithPath:path];
        [cfg5 load];
        Check([[cfg5 modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3"],
              @"存档里未知模型应回预设");
        Check([[cfg5 baseURLForProvider:DeskModelProviderMiniMax] isEqualToString:@"https://api.minimaxi.com/v1"],
              @"存档里未知接入点应回预设");
        Check([cfg5 hasKeyForProvider:DeskModelProviderMiniMax], @"合法 Key 仍应保留");
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

        // ---- 4. 请求构造（纯函数）----
        DeskModelRoute *route = [[DeskModelRoute alloc] initWithProviderID:@"minimax"
            providerName:@"MiniMax" baseURL:@"https://api.minimaxi.com/v1" apiKey:longKey model:@"MiniMax-M3"];
        NSArray *msgs = @[ @{ @"role": @"user", @"content": @"你好" } ];
        NSURLRequest *req = DeskModelChatRequest(route, msgs, 128);
        Check([req.URL.absoluteString isEqualToString:@"https://api.minimaxi.com/v1/chat/completions"],
              @"请求 URL 应是 base + /chat/completions，实得 %@", req.URL.absoluteString);
        Check([req.HTTPMethod isEqualToString:@"POST"], @"请求应 POST");
        Check([[req valueForHTTPHeaderField:@"Authorization"] isEqualToString:
               [@"Bearer " stringByAppendingString:longKey]], @"Authorization 应是 Bearer Key");
        Check([[req valueForHTTPHeaderField:@"Content-Type"] isEqualToString:@"application/json"],
              @"Content-Type 应是 JSON");
        NSDictionary *body = [NSJSONSerialization JSONObjectWithData:req.HTTPBody options:0 error:NULL];
        Check([body[@"model"] isEqualToString:@"MiniMax-M3"], @"body.model");
        Check([body[@"messages"] isEqualToArray:msgs], @"body.messages");
        Check([body[@"max_tokens"] integerValue] == 128, @"body.max_tokens");
        Check([body[@"stream"] boolValue] == NO, @"body.stream 应为 false");
        NSDictionary *body2 = [NSJSONSerialization JSONObjectWithData:
                               DeskModelChatRequest(route, msgs, 0).HTTPBody options:0 error:NULL];
        Check([body2[@"max_tokens"] integerValue] == 1, @"max_tokens 0 应夹到 1");

        // ---- 5. 响应解析（纯函数）----
        err = nil;
        NSString *ok1 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"content\":\"你好\"},\"finish_reason\":\"stop\"}]}"), 200, &err);
        Check([ok1 isEqualToString:@"你好"] && err == nil, @"200 正常解析");
        NSString *ok2 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"content\":\"\"},\"finish_reason\":\"length\"}]}"), 200, &err);
        Check([ok2 isEqualToString:@""] && err == nil, @"空正文（length）算成功，不报错");
        ok2 = DeskModelParseChatResponse(J(@"{\"choices\":[]}"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorBadResponse, @"空 choices 应 BadResponse");
        ok2 = DeskModelParseChatResponse(J(@"not json"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorBadResponse, @"非 JSON 应 BadResponse");
        ok2 = DeskModelParseChatResponse(J(
            @"{\"base_resp\":{\"status_code\":1004,\"status_msg\":\"auth failed\"}}"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorUnauthorized, @"MiniMax base_resp 1004 应 Unauthorized");
        ok2 = DeskModelParseChatResponse(J(
            @"{\"base_resp\":{\"status_code\":1002,\"status_msg\":\"rate limit\"}}"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorRateLimited, @"MiniMax base_resp 1002 应 RateLimited");
        ok2 = DeskModelParseChatResponse(J(
            @"{\"base_resp\":{\"status_code\":1008,\"status_msg\":\"insufficient balance\"}}"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorHTTP
              && [err.localizedDescription containsString:@"insufficient balance"],
              @"base_resp 其他码应 HTTP 错误并带厂商消息");
        ok2 = DeskModelParseChatResponse(J(
            @"{\"error\":{\"message\":\"invalid api key\"}}"), 401, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorUnauthorized
              && [err.localizedDescription containsString:@"invalid api key"], @"401 应 Unauthorized 带厂商消息");
        ok2 = DeskModelParseChatResponse(J(@"{}"), 403, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorUnauthorized, @"403 应 Unauthorized");
        NSData *rl = J(@"{\"error\":{\"message\":\"slow down\",\"retry_after\":60}}");
        ok2 = DeskModelParseChatResponse(rl, 429, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorRateLimited, @"429 应 RateLimited");
        Check(DeskModelRetryAfter(rl) == 60, @"retry_after 应解析出 60");
        Check(DeskModelRetryAfter(J(@"{}")) == 0, @"无 retry_after 应为 0");
        Check(DeskModelRetryAfter(J(@"{\"error\":{\"retry_after\":999}}")) == 0, @"超界 retry_after 应为 0");
        ok2 = DeskModelParseChatResponse(J(@"{}"), 500, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorHTTP, @"500 应 HTTP 错误");

        // nil route：两个入口都应主线程回调 NotConfigured
        __block BOOL gotNil = NO;
        [DeskModelClient testRoute:nil completion:^(BOOL ok, NSString *detail, NSError *e) {
            gotNil = !ok && e.code == DeskModelClientErrorNotConfigured;
        }];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        Check(gotNil, @"testRoute:nil 应回 NotConfigured");
        __block BOOL gotNil2 = NO;
        [DeskModelClient chatWithRoute:nil messages:msgs maxTokens:8 completion:^(NSString *t, NSError *e) {
            gotNil2 = t == nil && e.code == DeskModelClientErrorNotConfigured;
        }];
        [[NSRunLoop mainRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
        Check(gotNil2, @"chatWithRoute:nil 应回 NotConfigured");

        // ---- 6. 源码闸 ----
        NSString *mainSrc = ReadSource(root, @"main.m");
        NSString *buildSrc = ReadSource(root, @"build.sh");
        Check(mainSrc.length > 0 && buildSrc.length > 0, @"源码闸：main.m / build.sh 应可读");
        Check([mainSrc containsString:@"模型配置 MODELS"], @"菜单应有「模型配置 MODELS」");
        Check([mainSrc containsString:@"buildModelsMenu"], @"main.m 应有 buildModelsMenu");
        Check([mainSrc containsString:@"syncModelsMenu"], @"main.m 应有 syncModelsMenu");
        Check([mainSrc containsString:@"selfTestModelsMenu"], @"main.m 应有自检 8");
        Check([mainSrc containsString:@"#import \"model_config.h\""]
              && [mainSrc containsString:@"#import \"model_client.h\""], @"main.m 应 import 两层");
        // 菜单位置：锁定位置之后、打开数据目录之前
        NSUInteger lockAt = [mainSrc rangeOfString:@"锁定位置（四块都不可拖动）"].location;
        NSUInteger modelsAt = [mainSrc rangeOfString:@"[self buildModelsMenu:menu]"].location;
        NSUInteger dataDirAt = [mainSrc rangeOfString:@"打开数据目录…"].location;
        Check(lockAt != NSNotFound && modelsAt != NSNotFound && dataDirAt != NSNotFound
              && lockAt < modelsAt && modelsAt < dataDirAt,
              @"模型配置应插在全局组：锁定位置之后、打开数据目录之前");
        // 统一调用口：网络路径只许出现在 model_client.m，main.m 不许自写
        Check(![mainSrc containsString:@"chat/completions"], @"main.m 不许自写模型 endpoint");
        NSString *clientSrc = ReadSource(root, @"model_client.m");
        Check([clientSrc containsString:@"chat/completions"], @"模型 endpoint 应在 model_client.m");
        Check([clientSrc containsString:@"ephemeralSessionConfiguration"], @"会话应 ephemeral（不落缓存）");
        // build.sh：三处清单 + 两个工具 + --check 挂钩
        NSUInteger checkAt = [buildSrc rangeOfString:@"-fsyntax-only"].location;
        NSUInteger mainCompileAt = [buildSrc rangeOfString:@"-o \"$APP/Contents/MacOS/$APP_NAME\""].location;
        Check(checkAt != NSNotFound && mainCompileAt != NSNotFound, @"build.sh 应有语法检查与主编译");
        NSString *checkLine = nil, *mainLine = nil;
        for (NSString *line in [buildSrc componentsSeparatedByString:@"\n"]) {
            if ([line containsString:@"-fsyntax-only"]) checkLine = line;
            if ([line containsString:@"-o \"$APP/Contents/MacOS/$APP_NAME\""]) mainLine = line;
        }
        Check([checkLine containsString:@"model_config.m"] && [checkLine containsString:@"model_client.m"],
              @"--check 语法清单应含两个新文件");
        Check([mainLine containsString:@"model_config.m"] && [mainLine containsString:@"model_client.m"],
              @"主编译清单应含两个新文件");
        Check([buildSrc containsString:@"tools/verify_models.m model_config.m model_client.m"],
              @"verify_models 工具编译清单");
        Check([buildSrc containsString:@"tools/try_models.m model_config.m model_client.m"],
              @"try_models 工具编译清单");
        Check([buildSrc containsString:@"\"$BUILD_DIR/tools/verify_models\""], @"--check 应跑 verify_models");

        printf("verify_models：%d 项通过，%d 项失败\n", gPass, gFail);
        return gFail ? 1 : 0;
    }
}