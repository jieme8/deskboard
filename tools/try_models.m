// 模型配置命令行：查状态、写 Key、切模型/接入点/默认、清除、真实测试连接、无 Key 探活。
// 凭据只存在本机 Models/models.json（0600）；这里从不打印完整 Key。
// 用法：
//   try_models status
//   try_models set <minimax|longcat> <key>
//   try_models model <minimax|longcat> <模型ID>
//   try_models endpoint <cn|intl>          （仅 MiniMax）
//   try_models default <minimax|longcat>
//   try_models clear <minimax|longcat>
//   try_models test <minimax|longcat>      真实测试连接（需要已配 Key）
//   try_models probe <minimax|longcat>     无 Key 探活：无效 Key 打真实接入点，期望 401/403
#import <Foundation/Foundation.h>
#import "model_config.h"
#import "model_client.h"

static NSString *ModelsPath(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"DeskBoard/Models/models.json"];
}

static BOOL ProviderArg(NSString *s, DeskModelProvider *out) {
    if ([s isEqualToString:@"minimax"]) { *out = DeskModelProviderMiniMax; return YES; }
    if ([s isEqualToString:@"longcat"]) { *out = DeskModelProviderLongCat; return YES; }
    return NO;
}

static void PrintStatus(DeskModelConfig *cfg) {
    printf("配置文件：%s\n", cfg.path.UTF8String);
    DeskModelRoute *active = cfg.activeRoute;
    printf("当前默认：%s\n", active
           ? [NSString stringWithFormat:@"%@ · %@", active.providerName, active.model].UTF8String
           : "—（未配置 Key）");
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        BOOL has = [cfg hasKeyForProvider:p];
        printf("%s：%s · 模型 %s · 接入点 %s\n",
               DeskModelProviderName(p).UTF8String,
               has ? [NSString stringWithFormat:@"Key %@", [cfg maskedKeyForProvider:p]].UTF8String : "未配置",
               [cfg modelForProvider:p].UTF8String,
               DeskModelBaseURLLabel(p, [cfg baseURLForProvider:p]).UTF8String);
    }
}

// 主线程排水等异步回调（CLI 没有常驻 run loop）
static BOOL WaitDone(BOOL *done, double timeout) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!*done && [limit timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return *done;
}

static void Usage(void) {
    printf("用法：try_models <status|set|model|endpoint|default|clear|test|probe> …\n"
           "  status                        配置状态（掩码）\n"
           "  set <minimax|longcat> <key>   写入 API Key\n"
           "  model <minimax|longcat> <ID>  切模型（预设列表内）\n"
           "  endpoint <cn|intl>            切 MiniMax 接入点\n"
           "  default <minimax|longcat>     切全局默认模型\n"
           "  clear <minimax|longcat>       清除该家配置\n"
           "  test <minimax|longcat>        真实测试连接（需已配 Key）\n"
           "  probe <minimax|longcat>       无 Key 探活（期望 401/403）\n");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { Usage(); return 1; }
        NSString *cmd = @(argv[1]);
        DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:ModelsPath()];
        [cfg load];
        cfg.onLog = ^(NSString *m) { printf("· %s\n", m.UTF8String); };

        if ([cmd isEqualToString:@"status"]) {
            PrintStatus(cfg);
            return 0;
        }
        if ([cmd isEqualToString:@"endpoint"]) {
            if (argc < 3) { Usage(); return 1; }
            NSString *which = @(argv[2]);
            NSArray *urls = DeskModelProviderBaseURLs(DeskModelProviderMiniMax);
            NSString *url = [which isEqualToString:@"cn"] ? urls[0]
                          : [which isEqualToString:@"intl"] ? urls[1] : nil;
            if (!url) { fprintf(stderr, "endpoint 只支持 cn|intl\n"); return 1; }
            if (![cfg setBaseURL:url forProvider:DeskModelProviderMiniMax]) return 1;
            printf("MiniMax 接入点：%s\n", DeskModelBaseURLLabel(DeskModelProviderMiniMax, url).UTF8String);
            return 0;
        }

        if (argc < 3) { Usage(); return 1; }
        DeskModelProvider p;
        if (!ProviderArg(@(argv[2]), &p)) { fprintf(stderr, "未知供应商：%s（minimax|longcat）\n", argv[2]); return 1; }
        NSString *name = DeskModelProviderName(p);

        if ([cmd isEqualToString:@"set"]) {
            if (argc < 4) { Usage(); return 1; }
            NSError *err = nil;
            if (![cfg setApiKey:@(argv[3]) forProvider:p error:&err]) {
                fprintf(stderr, "未保存：%s\n", err.localizedDescription.UTF8String);
                return 1;
            }
            printf("%s API Key 已保存（%s）\n", name.UTF8String, [cfg maskedKeyForProvider:p].UTF8String);
            return 0;
        }
        if ([cmd isEqualToString:@"model"]) {
            if (argc < 4) { Usage(); return 1; }
            if (![cfg setModel:@(argv[3]) forProvider:p]) {
                fprintf(stderr, "模型不在预设列表：%s\n",
                        [DeskModelProviderModels(p) componentsJoinedByString:@" / "].UTF8String);
                return 1;
            }
            printf("%s 模型：%s\n", name.UTF8String, argv[3]);
            return 0;
        }
        if ([cmd isEqualToString:@"default"]) {
            if (![cfg setDefaultProvider:p]) return 1;
            printf("默认模型：%s · %s\n", name.UTF8String, [cfg modelForProvider:p].UTF8String);
            return 0;
        }
        if ([cmd isEqualToString:@"clear"]) {
            if (![cfg clearProvider:p]) return 1;
            printf("%s 配置已清除\n", name.UTF8String);
            return 0;
        }
        if ([cmd isEqualToString:@"test"]) {
            DeskModelRoute *route = [cfg routeForProvider:p];
            if (!route) {
                fprintf(stderr, "%s 未配置 Key，先 set\n", name.UTF8String);
                return 1;
            }
            printf("测试 %s · %s · %s …\n", name.UTF8String, route.model.UTF8String,
                   DeskModelBaseURLLabel(p, route.baseURL).UTF8String);
            __block BOOL done = NO;
            __block int rc = 1;
            [DeskModelClient testRoute:route completion:^(BOOL ok, NSString *detail, NSError *err) {
                if (ok) { printf("连接成功：%s\n", detail.UTF8String); rc = 0; }
                else { fprintf(stderr, "连接失败：%s\n", err.localizedDescription.UTF8String); }
                done = YES;
            }];
            // 等 150s：测试连接在接入点过载时会退避重试到 75s 预算耗尽，
            // 40s 的等待上限会先一步判死，把「还在重试」误报成超时。
            if (!WaitDone(&done, 150)) { fprintf(stderr, "超时（150s 无回调）\n"); return 1; }
            return rc;
        }
        if ([cmd isEqualToString:@"probe"]) {
            // 无 Key 探活：用无效 Key 打真实接入点。期望 401/403 —— 证明 URL/协议/认证层
            // 整条链路真实可达，又不需要真 Key。每家只发一个最小请求。
            DeskModelRoute *fake = [[DeskModelRoute alloc] initWithProviderID:DeskModelProviderID(p)
                providerName:name baseURL:[cfg baseURLForProvider:p]
                apiKey:@"deskboard-probe-invalid-key" model:[cfg modelForProvider:p]
                thinking:DeskModelThinkingMax
                maxOutputTokens:DeskModelProviderMaxOutputTokens(p, [cfg modelForProvider:p])];
            printf("探活 %s · %s（无效 Key，期望 401/403）…\n", name.UTF8String,
                   DeskModelBaseURLLabel(p, fake.baseURL).UTF8String);
            __block BOOL done = NO;
            __block int rc = 1;
            [DeskModelClient chatWithRoute:fake messages:@[ @{ @"role": @"user", @"content": @"ping" } ]
                maxTokens:1 completion:^(NSString *text, NSError *err) {
                if (err.code == DeskModelClientErrorUnauthorized) {
                    printf("接入点可达 · 认证层正常：%s\n", err.localizedDescription.UTF8String);
                    rc = 0;
                } else if (err) {
                    fprintf(stderr, "探活异常（不是 401/403）：%s\n", err.localizedDescription.UTF8String);
                } else {
                    fprintf(stderr, "探活异常：无效 Key 竟然成功了\n");
                }
                done = YES;
            }];
            if (!WaitDone(&done, 40)) { fprintf(stderr, "超时（40s 无回调）\n"); return 1; }
            return rc;
        }
        Usage();
        return 1;
    }
}