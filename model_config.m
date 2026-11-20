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

@implementation DeskModelRoute
- (instancetype)initWithProviderID:(NSString *)pid
                      providerName:(NSString *)name
                           baseURL:(NSString *)baseURL
                            apiKey:(NSString *)apiKey
                             model:(NSString *)model {
    if ((self = [super init])) {
        _providerID = [pid copy];
        _providerName = [name copy];
        _baseURL = [baseURL copy];
        _apiKey = [apiKey copy];
        _model = [model copy];
    }
    return self;
}
@end

// 每供应商的存盘状态
@interface DeskModelProviderState : NSObject
@property (nonatomic, copy) NSString *apiKey;
@property (nonatomic, copy) NSString *model;
@property (nonatomic, copy) NSString *baseURL;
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
    }
    return YES;
}

- (BOOL)save {
    NSMutableDictionary *providers = [NSMutableDictionary dictionary];
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        DeskModelProviderState *s = _states[p];
        providers[DeskModelProviderID(p)] = @{ @"apiKey": s.apiKey, @"model": s.model, @"baseURL": s.baseURL };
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
    return [self save];
}

- (NSString *)modelForProvider:(DeskModelProvider)p {
    return DeskModelProviderValid(p) ? _states[p].model : @"";
}

- (BOOL)setModel:(NSString *)model forProvider:(DeskModelProvider)p {
    if (!DeskModelProviderValid(p) || ![DeskModelProviderModels(p) containsObject:model]) return NO;
    _states[p].model = model;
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

- (DeskModelRoute *)routeForProvider:(DeskModelProvider)p {
    if (![self hasKeyForProvider:p]) return nil;
    DeskModelProviderState *s = _states[p];
    return [[DeskModelRoute alloc] initWithProviderID:DeskModelProviderID(p)
                                         providerName:DeskModelProviderName(p)
                                              baseURL:s.baseURL apiKey:s.apiKey model:s.model];
}

- (DeskModelRoute *)activeRoute {
    return [self routeForProvider:_defaultProvider];
}

@end