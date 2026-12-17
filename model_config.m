#import "model_config.h"

// —— 预设注册表 ——
// 事实核对（2026-11-19，官方文档）：
//   MiniMax 国内 api.minimaxi.com/v1、国际 api.minimax.io/v1，OpenAI 兼容 /chat/completions；
//   MiniMax-M3 按量付费，MiniMax-M3.1-Flash 需 M Plan 订阅 Key。
//   美团 LongCat api.longcat.chat/openai/v1，当前模型 LongCat-2.5（1M 上下文 / 256K 输出）。
static NSString *const kMiniMaxModels[] = { @"MiniMax-M3", @"MiniMax-M3.1-Flash" };
static NSString *const kMiniMaxURLs[] = { @"https://api.minimaxi.com/v1", @"https://api.minimax.io/v1" };
static NSString *const kLongCatModels[] = { @"LongCat-2.5" };
static NSString *const kLongCatURLs[] = { @"https://api.longcat.chat/openai/v1" };

NSInteger DeskModelProviderCount(void) { return 2; }

BOOL DeskModelProviderValid(DeskModelProvider p) {
    return p >= 0 && p < DeskModelProviderCount();
}

NSString *DeskModelProviderID(DeskModelProvider p) {
    return p == DeskModelProviderLongCat ? @"longcat" : @"minimax";
}

NSString *DeskModelProviderName(DeskModelProvider p) {
    return p == DeskModelProviderLongCat ? @"美团 LongCat" : @"MiniMax";
}

NSArray<NSString *> *DeskModelProviderModels(DeskModelProvider p) {
    if (p == DeskModelProviderLongCat) return @[ kLongCatModels[0] ];
    return @[ kMiniMaxModels[0], kMiniMaxModels[1] ];
}

NSString *DeskModelProviderDefaultModel(DeskModelProvider p) {
    return DeskModelProviderModels(p).firstObject;
}

NSArray<NSString *> *DeskModelProviderBaseURLs(DeskModelProvider p) {
    if (p == DeskModelProviderLongCat) return @[ kLongCatURLs[0] ];
    return @[ kMiniMaxURLs[0], kMiniMaxURLs[1] ];
}

NSString *DeskModelProviderDefaultBaseURL(DeskModelProvider p) {
    return DeskModelProviderBaseURLs(p).firstObject;
}

NSString *DeskModelProviderKeyPageURL(DeskModelProvider p) {
    return p == DeskModelProviderLongCat
        ? @"https://longcat.chat/platform/api_keys"
        : @"https://platform.minimaxi.com";
}

NSString *DeskModelProviderKeyHint(DeskModelProvider p) {
    return p == DeskModelProviderLongCat
        ? @"longcat.chat/platform/api_keys → 创建 API Key"
        : @"platform.minimaxi.com → API Keys → 创建 Key";
}

NSString *DeskModelBaseURLLabel(DeskModelProvider p, NSString *baseURL) {
    if (p == DeskModelProviderMiniMax) {
        return [baseURL containsString:@"minimaxi.com"] ? @"国内 api.minimaxi.com" : @"国际 api.minimax.io";
    }
    return @"api.longcat.chat";
}

NSString *DeskModelMaskKey(NSString *key) {
    if (key.length == 0) return @"";
    if (key.length < 12) return @"…";
    return [NSString stringWithFormat:@"%@…%@", [key substringToIndex:4], [key substringFromIndex:key.length - 4]];
}

// —— 模型能力上限（官方文档 + 实测边界，2026-12-01）——
// LongCat-2.5：上下文 1,048,576；max_tokens 上限 262,144（超了 400 invalid_parameter）；
//   thinking_budget 固定 65536（传别的被忽略），thinking:{type:enabled|disabled} 控制开关。
// MiniMax-M3：上下文 1,000,000；max_completion_tokens 上限 524,288（推荐 131,072）。
// MiniMax-M3.1-Flash：同上限表按官方「其他模型」一档 = 204,800；
//   强制思考，传 thinking:{type:disabled} 直接 400（实测）。
//   思考输出要靠 reasoning_split:true 才会拆到 reasoning_content。
static NSInteger DeskModelMaxOutputForModel(NSString *model) {
    if ([model isEqualToString:@"MiniMax-M3"]) return 524288;
    if ([model isEqualToString:@"MiniMax-M3.1-Flash"]) return 204800;
    if ([model isEqualToString:@"LongCat-2.5"]) return 262144;
    return 262144;
}

NSInteger DeskModelProviderMaxOutputTokens(DeskModelProvider p, NSString *model) {
    return DeskModelMaxOutputForModel(model.length ? model : DeskModelProviderDefaultModel(p));
}

NSArray<NSNumber *> *DeskModelProviderThinkingLevels(DeskModelProvider p, NSString *model) {
    // 两家都没有可调的推理深度：LongCat 的 thinking_budget 写死 65536，
    // MiniMax 不提供推理深度档位。所以只有「最大」一档，如实反映厂商能力。
    return @[ @(DeskModelThinkingMax) ];
}

NSString *DeskModelThinkingLevelLabel(DeskModelProvider p, NSString *model, DeskModelThinking level) {
    if (level == DeskModelThinkingMax) return @"最大（厂商上限）";
    return @"最大（厂商上限）";
}

NSInteger DeskModelProviderThinkingBudget(DeskModelProvider p, NSString *model, DeskModelThinking level) {
    // LongCat 认 thinking_budget（固定 65536，写上去无害且语义明确）；
    // MiniMax 没这个参数 → 返回 0，调用方就不发。
    if (p == DeskModelProviderLongCat) return 65536;
    return 0;
}

BOOL DeskModelProviderThinkingMandatory(DeskModelProvider p, NSString *model) {
    // M3.1-Flash 强制思考（实测传 disabled 直接 400）。
    return [model isEqualToString:@"MiniMax-M3.1-Flash"];
}

// 服务端联网搜索（web_search Server Tool）：目前只有 MiniMax 支持，
// 走 Anthropic Messages 通道（/anthropic/v1/messages），同一把 Key、不用额外申请。
// LongCat 的接入点没验证过这个能力，一律按不支持处理 —— 调用方会退到本地直抓兜底，
// 不会出现「拼出个不存在的 URL 然后 404」的情况。
BOOL DeskModelProviderSupportsServerWebSearch(DeskModelProvider p) {
    return p == DeskModelProviderMiniMax;
}

BOOL DeskModelRouteSupportsServerWebSearch(DeskModelRoute *route) {
    if (!route) return NO;
    for (NSInteger i = 0; i < DeskModelProviderCount(); i++) {
        DeskModelProvider p = (DeskModelProvider)i;
        if (!DeskModelProviderValid(p)) continue;
        if ([DeskModelProviderID(p) isEqualToString:route.providerID]) {
            return DeskModelProviderSupportsServerWebSearch(p);
        }
    }
    return NO;
}

NSArray<NSNumber *> *DeskModelProviderOutputLevels(DeskModelProvider p, NSString *model) {    NSInteger max = DeskModelProviderMaxOutputTokens(p, model);
    // 给几档常用的：上限、128K、64K、16K、8K。去重、保序、只留 ≤ 上限的。
    NSMutableArray<NSNumber *> *levels = [NSMutableArray array];
    NSArray<NSNumber *> *candidates = @[ @(max), @(131072), @(65536), @(16384), @(8192) ];
    for (NSNumber *c in candidates) {
        if (c.integerValue <= max && ![levels containsObject:c]) [levels addObject:c];
    }
    return levels;
}

@implementation DeskModelRoute
- (instancetype)initWithProviderID:(NSString *)pid
                      providerName:(NSString *)name
                           baseURL:(NSString *)baseURL
                            apiKey:(NSString *)apiKey
                             model:(NSString *)model
                          thinking:(DeskModelThinking)thinking
                   maxOutputTokens:(NSInteger)maxOutputTokens {
    if ((self = [super init])) {
        _providerID = [pid copy];
        _providerName = [name copy];
        _baseURL = [baseURL copy];
        _apiKey = [apiKey copy];
        _model = [model copy];
        _thinking = thinking;
        _maxOutputTokens = maxOutputTokens;
    }
    return self;
}
@end

// 每供应商的存盘状态
@interface DeskModelProviderState : NSObject
@property (nonatomic, copy) NSString *apiKey;
@property (nonatomic, copy) NSString *model;
@property (nonatomic, copy) NSString *baseURL;
@property (nonatomic) DeskModelThinking thinking;
@property (nonatomic) NSInteger maxOutputTokens;
@end
@implementation DeskModelProviderState
@end

@implementation DeskModelConfig {
    DeskModelProviderState *_states[2];
    DeskModelProvider _defaultProvider;
}

- (instancetype)initWithPath:(NSString *)path {
    if ((self = [super init])) {
        _path = [path copy];
        [self resetToDefaults];
    }
    return self;
}

- (void)resetToDefaults {
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        DeskModelProviderState *s = [DeskModelProviderState new];
        s.apiKey = @"";
        s.model = DeskModelProviderDefaultModel(p);
        s.baseURL = DeskModelProviderDefaultBaseURL(p);
        // 默认就是厂商上限：思考拉满 + 最大输出。
        s.thinking = DeskModelThinkingMax;
        s.maxOutputTokens = DeskModelProviderMaxOutputTokens(p, s.model);
        _states[p] = s;
    }
    _defaultProvider = DeskModelProviderMiniMax;
}

- (void)note:(NSString *)fmt, ... {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (_onLog) _onLog(msg);
}

- (BOOL)load {
    NSData *raw = [NSData dataWithContentsOfFile:_path];
    if (!raw) return YES;   // 首次运行：预设默认就是全部状态
    NSError *err = nil;
    NSDictionary *store = [NSJSONSerialization JSONObjectWithData:raw options:0 error:&err];
    if (![store isKindOfClass:[NSDictionary class]]) {
        // 坏文件不直接覆盖：留档成 .bad，下次 save 才写新文件
        NSString *bad = [_path stringByAppendingString:@".bad"];
        [[NSFileManager defaultManager] removeItemAtPath:bad error:NULL];
        [[NSFileManager defaultManager] copyItemAtPath:_path toPath:bad error:NULL];
        [self note:@"models.json 损坏，已回预设默认（原文件留档 %@）", bad.lastPathComponent];
        return NO;
    }
    [self resetToDefaults];
    NSString *defID = [store[@"defaultProvider"] isKindOfClass:[NSString class]] ? store[@"defaultProvider"] : nil;
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        if ([defID isEqualToString:DeskModelProviderID(p)]) _defaultProvider = p;
    }
    NSDictionary *providers = [store[@"providers"] isKindOfClass:[NSDictionary class]] ? store[@"providers"] : @{};
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        NSDictionary *d = [providers[DeskModelProviderID(p)] isKindOfClass:[NSDictionary class]]
            ? providers[DeskModelProviderID(p)] : @{};
        DeskModelProviderState *s = _states[p];
        NSString *key = [d[@"apiKey"] isKindOfClass:[NSString class]] ? d[@"apiKey"] : @"";
        s.apiKey = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *model = [d[@"model"] isKindOfClass:[NSString class]] ? d[@"model"] : nil;
        if (model && [DeskModelProviderModels(p) containsObject:model]) s.model = model;
        NSString *url = [d[@"baseURL"] isKindOfClass:[NSString class]] ? d[@"baseURL"] : nil;
        if (url && [DeskModelProviderBaseURLs(p) containsObject:url]) s.baseURL = url;
        // 思考档位：只认厂商真的提供的档位，认不到就回默认（拉满）。
        NSNumber *lv = [d[@"thinking"] isKindOfClass:[NSNumber class]] ? d[@"thinking"] : nil;
        if (lv) {
            NSArray<NSNumber *> *levels = DeskModelProviderThinkingLevels(p, s.model);
            if ([levels containsObject:lv]) s.thinking = (DeskModelThinking)lv.integerValue;
        }
        // 最大输出：上限跟着模型走。
        // ① 存档里没有这个字段（旧版本存档）→ 用当前模型的上限；
        // ② 存档里的值超当前模型上限 → 回落上限；
        // ③ 存档里的模型跟预设默认不同 → resetToDefaults 里按默认模型算的上限也可能不适用，
        //    一律以当前模型的上限重新夹一次。
        NSInteger cap = DeskModelProviderMaxOutputTokens(p, s.model);
        NSNumber *mo = [d[@"maxOutputTokens"] isKindOfClass:[NSNumber class]] ? d[@"maxOutputTokens"] : nil;
        if (mo && mo.integerValue > 0 && mo.integerValue <= cap) {
            s.maxOutputTokens = mo.integerValue;
        } else {
            if (mo) {
                [self note:@"模型配置 %@ 的最大输出 %@ 超出 %@ 上限，已回落到 %ld",
                 DeskModelProviderName(p), mo, s.model, (long)cap];
            }
            // 没有这个字段（旧版本存档）或超上限：按当前模型的上限重算。
            // 必须重算 —— 存档里的模型可能跟预设默认不同，上限是跟着模型走的。
            s.maxOutputTokens = cap;
        }
    }
    return YES;
}

- (BOOL)save {
    NSMutableDictionary *providers = [NSMutableDictionary dictionary];
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        DeskModelProviderState *s = _states[p];
        providers[DeskModelProviderID(p)] = @{ @"apiKey": s.apiKey,
                                               @"model": s.model,
                                               @"baseURL": s.baseURL,
                                               @"thinking": @(s.thinking),
                                               @"maxOutputTokens": @(s.maxOutputTokens) };
    }
    NSDictionary *store = @{ @"version": @1,
                             @"defaultProvider": DeskModelProviderID(_defaultProvider),
                             @"providers": providers };
    NSData *data = [NSJSONSerialization dataWithJSONObject:store
                                                   options:NSJSONWritingPrettyPrinted error:NULL];
    if (!data) return NO;
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[_path stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES attributes:nil error:NULL];
    // 覆盖前备份旧文件（.bak 同样 0600）
    if ([fm fileExistsAtPath:_path]) {
        NSString *bak = [_path stringByAppendingString:@".bak"];
        [fm removeItemAtPath:bak error:NULL];
        [fm copyItemAtPath:_path toPath:bak error:NULL];
        [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:bak error:NULL];
    }
    NSError *err = nil;
    if (![data writeToFile:_path options:NSDataWritingAtomic error:&err]) {
        [self note:@"models.json 写入失败：%@", err.localizedDescription ?: @"未知原因"];
        return NO;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:_path error:NULL];
    return YES;
}

- (DeskModelProvider)defaultProvider { return _defaultProvider; }

- (BOOL)setDefaultProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p)) return NO;
    _defaultProvider = p;
    return [self save];
}

- (BOOL)hasKeyForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) && _states[p].apiKey.length > 0;
}

- (NSString *)apiKeyForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) && _states[p].apiKey.length > 0 ? _states[p].apiKey : nil;
}

- (NSString *)maskedKeyForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? DeskModelMaskKey(_states[p].apiKey) : @"";
}

- (BOOL)setApiKey:(NSString *)key forProvider:(DeskModelProvider)p
            error:(NSError *_Nullable *_Nullable)err {
    NSString *trimmed = [key stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!DeskModelProviderValid(p) || trimmed.length == 0) {
        if (err) *err = [NSError errorWithDomain:@"DeskModelConfig" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"Key 不能为空"}];
        return NO;
    }
    _states[p].apiKey = trimmed;
    return [self save];
}

- (BOOL)clearProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p)) return NO;
    _states[p].apiKey = @"";
    _states[p].model = DeskModelProviderDefaultModel(p);
    _states[p].baseURL = DeskModelProviderDefaultBaseURL(p);
    // 思考强度与最大输出也回厂商上限（换模型了，旧上限可能不再成立）。
    _states[p].thinking = DeskModelThinkingMax;
    _states[p].maxOutputTokens = DeskModelProviderMaxOutputTokens(p, _states[p].model);
    return [self save];
}

- (NSString *)modelForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? _states[p].model : @"";
}

- (BOOL)setModel:(NSString *)model forProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p) || ![DeskModelProviderModels(p) containsObject:model]) return NO;
    _states[p].model = model;
    // 上限跟着模型走：换模型后把最大输出拉回新模型的上限（旧的档位可能超限）。
    NSInteger cap = DeskModelProviderMaxOutputTokens(p, model);
    if (_states[p].maxOutputTokens > cap) _states[p].maxOutputTokens = cap;
    return [self save];
}

- (NSString *)baseURLForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? _states[p].baseURL : @"";
}

- (BOOL)setBaseURL:(NSString *)url forProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p) || ![DeskModelProviderBaseURLs(p) containsObject:url]) return NO;
    _states[p].baseURL = url;
    return [self save];
}

// —— 思考强度 / 最大输出 ——
- (DeskModelThinking)thinkingForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? _states[p].thinking : DeskModelThinkingMax;
}

- (BOOL)setThinking:(DeskModelThinking)level forProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p)) return NO;
    NSArray<NSNumber *> *levels = DeskModelProviderThinkingLevels(p, _states[p].model);
    if (![levels containsObject:@(level)]) return NO;
    _states[p].thinking = level;
    return [self save];
}

- (NSInteger)maxOutputTokensForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? _states[p].maxOutputTokens : 0;
}

- (BOOL)setMaxOutputTokens:(NSInteger)tokens forProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p)) return NO;
    NSArray<NSNumber *> *levels = DeskModelProviderOutputLevels(p, _states[p].model);
    if (![levels containsObject:@(tokens)]) return NO;
    _states[p].maxOutputTokens = tokens;
    return [self save];
}

- (DeskModelRoute *)routeForProvider:(DeskModelProvider)p {
    if (![self hasKeyForProvider:p]) return nil;
    DeskModelProviderState *s = _states[p];
    return [[DeskModelRoute alloc] initWithProviderID:DeskModelProviderID(p)
                                         providerName:DeskModelProviderName(p)
                                              baseURL:s.baseURL apiKey:s.apiKey model:s.model
                                           thinking:s.thinking maxOutputTokens:s.maxOutputTokens];
}

- (DeskModelRoute *)activeRoute {
    return [self routeForProvider:_defaultProvider];
}

@end