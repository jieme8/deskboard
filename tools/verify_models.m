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
        // 初始默认就是厂商上限：MiniMax-M3 = 524288，LongCat-2.5 = 262144
        Check([cfg thinkingForProvider:DeskModelProviderMiniMax] == DeskModelThinkingMax,
              @"初始思考强度应为最大");
        Check([cfg thinkingForProvider:DeskModelProviderLongCat] == DeskModelThinkingMax,
              @"初始思考强度（LongCat）应为最大");
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 524288,
              @"初始 MiniMax-M3 最大输出应为上限 524288，实得 %ld",
              (long)[cfg maxOutputTokensForProvider:DeskModelProviderMiniMax]);
        Check([cfg maxOutputTokensForProvider:DeskModelProviderLongCat] == 262144,
              @"初始 LongCat-2.5 最大输出应为上限 262144，实得 %ld",
              (long)[cfg maxOutputTokensForProvider:DeskModelProviderLongCat]);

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

        // ---- 3b. 思考强度 / 最大输出：默认就是厂商上限，换模型跟着重算 ----
        // 注意此时模型已是 M3.1-Flash（上面切过），它的上限是 204800 而不是 M3 的 524288。
        Check([cfg thinkingForProvider:DeskModelProviderMiniMax] == DeskModelThinkingMax,
              @"思考强度默认应为最大");
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 204800,
              @"M3.1-Flash 最大输出应为上限 204800，实得 %ld",
              (long)[cfg maxOutputTokensForProvider:DeskModelProviderMiniMax]);
        Check([cfg setMaxOutputTokens:65536 forProvider:DeskModelProviderMiniMax], @"档位内应接受");
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 65536, @"最大输出应生效");
        Check(![cfg setMaxOutputTokens:999999 forProvider:DeskModelProviderMiniMax],
              @"不在档位内的最大输出应拒绝");
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 65536, @"拒绝后值不变");
        Check(![cfg setThinking:(DeskModelThinking)7 forProvider:DeskModelProviderMiniMax],
              @"厂商没有的思考档位应拒绝");
        // 换模型 → 上限跟着变（上限更大则原值保留，更小则回落上限）
        [cfg setModel:@"MiniMax-M3" forProvider:DeskModelProviderMiniMax];
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 65536,
              @"M3 上限 524288 > 65536，原值应保留");
        [cfg setMaxOutputTokens:524288 forProvider:DeskModelProviderMiniMax];
        [cfg setModel:@"MiniMax-M3.1-Flash" forProvider:DeskModelProviderMiniMax];
        Check([cfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 204800,
              @"换到上限更小的模型应回落上限，实得 %ld",
              (long)[cfg maxOutputTokensForProvider:DeskModelProviderMiniMax]);
        // 复位到 M3.1-Flash + 其上限，供后面的往返断言用
        [cfg setMaxOutputTokens:204800 forProvider:DeskModelProviderMiniMax];
        [cfg setModel:@"MiniMax-M3.1-Flash" forProvider:DeskModelProviderMiniMax];

        // 旧版本存档（没有 maxOutputTokens 字段）且模型不是预设默认 → 上限要按存档里的模型重算。
        // 踩过的坑：resetToDefaults 按默认模型（M3→524288）算好上限，随后存档把模型换成
        // M3.1-Flash（上限 204800），上限没跟着重算 → 请求发 524288 会被服务端拒。
        NSString *legacyPath = [tmp stringByAppendingPathComponent:@"legacy.json"];
        NSDictionary *legacy = @{ @"version": @1,
                                  @"defaultProvider": @"minimax",
                                  @"providers": @{ @"minimax": @{ @"apiKey": longKey,
                                                                @"model": @"MiniMax-M3.1-Flash",
                                                                @"baseURL": @"https://api.minimaxi.com/v1" } } };
        [[NSJSONSerialization dataWithJSONObject:legacy options:0 error:NULL]
            writeToFile:legacyPath atomically:YES];
        DeskModelConfig *legacyCfg = [[DeskModelConfig alloc] initWithPath:legacyPath];
        [legacyCfg load];
        Check([legacyCfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 204800,
              @"旧存档缺字段时应按存档模型（M3.1-Flash）的上限重算，实得 %ld",
              (long)[legacyCfg maxOutputTokensForProvider:DeskModelProviderMiniMax]);
        // 存档里的值超上限 → 回落上限
        NSString *overPath = [tmp stringByAppendingPathComponent:@"over.json"];
        NSDictionary *over = @{ @"version": @1,
                                @"defaultProvider": @"minimax",
                                @"providers": @{ @"minimax": @{ @"apiKey": longKey,
                                                              @"model": @"MiniMax-M3.1-Flash",
                                                              @"baseURL": @"https://api.minimaxi.com/v1",
                                                              @"maxOutputTokens": @524288 } } };
        [[NSJSONSerialization dataWithJSONObject:over options:0 error:NULL]
            writeToFile:overPath atomically:YES];
        DeskModelConfig *overCfg = [[DeskModelConfig alloc] initWithPath:overPath];
        [overCfg load];
        Check([overCfg maxOutputTokensForProvider:DeskModelProviderMiniMax] == 204800,
              @"存档值超上限应回落到 204800，实得 %ld",
              (long)[overCfg maxOutputTokensForProvider:DeskModelProviderMiniMax]);

        // 重载往返
        DeskModelConfig *cfg2 = [[DeskModelConfig alloc] initWithPath:path];
        Check([cfg2 load], @"重载应成功");
        Check(cfg2.defaultProvider == DeskModelProviderLongCat, @"往返：默认供应商");
        Check([[cfg2 modelForProvider:DeskModelProviderMiniMax] isEqualToString:@"MiniMax-M3.1-Flash"],
              @"往返：模型");
        Check([[cfg2 baseURLForProvider:DeskModelProviderMiniMax] isEqualToString:@"https://api.minimax.io/v1"],
              @"往返：接入点");
        Check([[cfg2 apiKeyForProvider:DeskModelProviderMiniMax] isEqualToString:longKey], @"往返：Key");
        Check([cfg2 thinkingForProvider:DeskModelProviderMiniMax] == DeskModelThinkingMax, @"往返：思考强度");
        Check([cfg2 maxOutputTokensForProvider:DeskModelProviderMiniMax] == 204800,
              @"往返：最大输出应等于模型（M3.1-Flash）上限 204800，实得 %ld",
              (long)[cfg2 maxOutputTokensForProvider:DeskModelProviderMiniMax]);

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
            providerName:@"MiniMax" baseURL:@"https://api.minimaxi.com/v1" apiKey:longKey model:@"MiniMax-M3"
            thinking:DeskModelThinkingMax maxOutputTokens:524288];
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
        // 业务调用的请求体不该被思考参数污染（业务调用的 maxTokens 是单独调过的）
        Check(body[@"thinking"] == nil, @"业务请求不应带 thinking 参数");
        Check(body[@"reasoning_split"] == nil, @"业务请求不应带 reasoning_split");
        Check(body[@"max_completion_tokens"] == nil, @"业务请求不应带 max_completion_tokens");

        // ---- 4b. 拉满请求（测试连接用）：思考开满 + 输出上限按厂商口径 ----
        NSDictionary *mpBody = [NSJSONSerialization JSONObjectWithData:
            DeskModelChatRequestMaxPower(route, msgs, 524288, 90.0).HTTPBody options:0 error:NULL];
        Check([mpBody[@"thinking"][@"type"] isEqualToString:@"adaptive"],
              @"MiniMax 应发 thinking.type=adaptive，实得 %@", mpBody[@"thinking"]);
        Check([mpBody[@"reasoning_split"] boolValue] == YES, @"MiniMax 应发 reasoning_split=true");
        Check([mpBody[@"max_completion_tokens"] integerValue] == 524288,
              @"MiniMax 输出上限应走 max_completion_tokens，实得 %@", mpBody[@"max_completion_tokens"]);
        Check(mpBody[@"max_tokens"] == nil, @"MiniMax 发 max_completion_tokens 后不该再有 max_tokens");
        DeskModelRoute *lcRoute = [[DeskModelRoute alloc] initWithProviderID:@"longcat"
            providerName:@"美团 LongCat" baseURL:@"https://api.longcat.chat/openai/v1" apiKey:longKey
            model:@"LongCat-2.5" thinking:DeskModelThinkingMax maxOutputTokens:262144];
        NSDictionary *lcBody = [NSJSONSerialization JSONObjectWithData:
            DeskModelChatRequestMaxPower(lcRoute, msgs, 262144, 90.0).HTTPBody options:0 error:NULL];
        Check([lcBody[@"thinking"][@"type"] isEqualToString:@"enabled"],
              @"LongCat 应发 thinking.type=enabled，实得 %@", lcBody[@"thinking"]);
        Check([lcBody[@"thinking_budget"] integerValue] == 65536,
              @"LongCat thinking_budget 应为 65536，实得 %@", lcBody[@"thinking_budget"]);
        Check([lcBody[@"max_tokens"] integerValue] == 262144,
              @"LongCat 输出上限走 max_tokens，实得 %@", lcBody[@"max_tokens"]);
        Check(lcBody[@"max_completion_tokens"] == nil, @"LongCat 不该用 max_completion_tokens");

        // ---- 4c. 模型能力上限表（官方文档 + 实测边界）----
        Check(DeskModelProviderMaxOutputTokens(DeskModelProviderLongCat, @"LongCat-2.5") == 262144,
              @"LongCat-2.5 最大输出应为 262144");
        Check(DeskModelProviderMaxOutputTokens(DeskModelProviderMiniMax, @"MiniMax-M3") == 524288,
              @"MiniMax-M3 最大输出应为 524288");
        Check(DeskModelProviderMaxOutputTokens(DeskModelProviderMiniMax, @"MiniMax-M3.1-Flash") == 204800,
              @"MiniMax-M3.1-Flash 最大输出应为 204800");
        Check(DeskModelProviderThinkingBudget(DeskModelProviderLongCat, @"LongCat-2.5",
                                              DeskModelThinkingMax) == 65536,
              @"LongCat thinking_budget 应为 65536");
        Check(DeskModelProviderThinkingBudget(DeskModelProviderMiniMax, @"MiniMax-M3",
                                              DeskModelThinkingMax) == 0,
              @"MiniMax 无 thinking_budget，应为 0（不发）");
        Check(DeskModelProviderThinkingMandatory(DeskModelProviderMiniMax, @"MiniMax-M3.1-Flash"),
              @"M3.1-Flash 强制思考（传 disabled 会 400）");
        Check(!DeskModelProviderThinkingMandatory(DeskModelProviderMiniMax, @"MiniMax-M3"),
              @"M3 可关思考");
        // 两家都没有可调的推理深度旋钮 → 只有「最大」一档
        Check(DeskModelProviderThinkingLevels(DeskModelProviderLongCat, @"LongCat-2.5").count == 1,
              @"LongCat 思考档位应只有一档（thinking_budget 写死）");
        Check(DeskModelProviderThinkingLevels(DeskModelProviderMiniMax, @"MiniMax-M3").count == 1,
              @"MiniMax 思考档位应只有一档（无深度档位）");
        // 输出档位不得超模型上限，且上限那档必须在
        NSArray<NSNumber *> *lcOut = DeskModelProviderOutputLevels(DeskModelProviderLongCat, @"LongCat-2.5");
        Check([lcOut.firstObject integerValue] == 262144, @"LongCat 输出档位首档应是上限 262144");
        BOOL anyOver = NO;
        for (NSNumber *v in lcOut) if ([v integerValue] > 262144) anyOver = YES;
        Check(!anyOver, @"LongCat 输出档位不得超 262144");
        NSArray<NSNumber *> *mmOut = DeskModelProviderOutputLevels(DeskModelProviderMiniMax, @"MiniMax-M3.1-Flash");
        Check([mmOut.firstObject integerValue] == 204800, @"M3.1-Flash 输出档位首档应是上限 204800");

        // ---- 5. 响应解析（纯函数）----
        err = nil;
        NSString *ok1 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"content\":\"你好\"},\"finish_reason\":\"stop\"}]}"), 200, &err);
        Check([ok1 isEqualToString:@"你好"] && err == nil, @"200 正常解析");
        NSString *ok2 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"content\":\"\"},\"finish_reason\":\"length\"}]}"), 200, &err);
        Check([ok2 isEqualToString:@""] && err == nil, @"空正文（length）算成功，不报错");
        // 思考型模型（LongCat）思考吃满 max_tokens：message 里只有 reasoning_content，
        // 连 content 键都没有 —— 结构合法，正文当空串，不该报「响应缺少 message.content」。
        ok2 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"role\":\"assistant\",\"reasoning_content\":\"thinking...\"},"
             @"\"finish_reason\":\"length\"}]}"), 200, &err);
        Check([ok2 isEqualToString:@""] && err == nil,
              @"只有 reasoning_content（无 content 键）应算成功，不报坏响应");
        // content 为 JSON null，同属「思考吃满」那一类
        ok2 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"content\":null,\"reasoning_content\":\"t\"},"
             @"\"finish_reason\":\"length\"}]}"), 200, &err);
        Check([ok2 isEqualToString:@""] && err == nil, @"content 为 null 应算空正文，不报错");
        // 真坏响应：既没 content 也没 reasoning_content，finish_reason 也不是 length
        ok2 = DeskModelParseChatResponse(J(
            @"{\"choices\":[{\"message\":{\"role\":\"assistant\"},\"finish_reason\":\"stop\"}]}"), 200, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorBadResponse,
              @"无 content 无 reasoning_content 应 BadResponse");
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
        // 503 容量不足：提示要说「服务繁忙」而不是让用户去查 Key
        NSData *overload = J(@"{\"error\":{\"message\":\"模型容量不足，已按优先级拒绝，请稍后重试\","
                              @"\"type\":\"cluster_overloaded\",\"code\":\"service_unavailable\"}}");
        ok2 = DeskModelParseChatResponse(overload, 503, &err);
        Check(ok2 == nil && err.code == DeskModelClientErrorHTTP
              && [err.localizedDescription containsString:@"服务繁忙"]
              && [err.localizedDescription containsString:@"模型容量不足"],
              @"503 应报服务繁忙并带厂商消息，实得 %@", err.localizedDescription);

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
        NSString *configSrc = ReadSource(root, @"model_config.m");
        Check(clientSrc.length > 0 && configSrc.length > 0, @"源码闸：model_client.m / model_config.m 应可读");
        Check([clientSrc containsString:@"chat/completions"], @"模型 endpoint 应在 model_client.m");
        Check([clientSrc containsString:@"ephemeralSessionConfiguration"], @"会话应 ephemeral（不落缓存）");
        // 测试连接的预算：思考型模型 16 token 全花在思考上会交白卷，看着像连接失败
        Check([clientSrc containsString:@"timeout:90.0"], @"测试连接超时应放宽到 90s（思考拉满要更久）");
        // 503 容量不足要退避重试，不能直接甩给用户
        Check([clientSrc containsString:@"cluster_overloaded"], @"应识别厂商容量不足错误码");
        Check([clientSrc containsString:@"kDeskModelMaxAttempts"], @"应有重试次数上限");
        Check([clientSrc containsString:@"kDeskModelOverloadBudgetTest"], @"测试连接应有独立的拥塞重试预算");
        Check([clientSrc containsString:@"kDeskModelOverloadBudgetChat"], @"聊天链路应有较短的拥塞重试预算");
        // 思考强度 / 最大输出：菜单可编辑 + 默认已是厂商上限
        Check([configSrc containsString:@"DeskModelProviderMaxOutputTokens"], @"应有模型能力上限表");
        Check([configSrc containsString:@"262144"], @"LongCat 上限 262144 应在表里");
        Check([configSrc containsString:@"524288"], @"MiniMax-M3 上限 524288 应在表里");
        Check([configSrc containsString:@"204800"], @"M3.1-Flash 上限 204800 应在表里");
        Check([clientSrc containsString:@"DeskModelChatRequestMaxPower"], @"应有「拉满」请求构造");
        Check([clientSrc containsString:@"thinking_budget"], @"LongCat 应发 thinking_budget");
        Check([clientSrc containsString:@"reasoning_split"], @"MiniMax 应发 reasoning_split");
        Check([mainSrc containsString:@"modelChooseThinking:"], @"菜单应有思考强度选择");
        Check([mainSrc containsString:@"modelChooseOutput:"], @"菜单应有最大输出选择");
        Check([mainSrc containsString:@"思考强度"], @"菜单应有「思考强度」项");
        Check([mainSrc containsString:@"最大输出"], @"菜单应有「最大输出」项");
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