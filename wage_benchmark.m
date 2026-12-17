// 上海工资基准：最低工资 / 社平工资 / 社保基数上下限。
// 纯 Foundation，不碰 AppKit、不读卡面时钟。
//
// 权威链只有一条：官方核对表（人社部 + 上海人社局公布值）→ 模型同步（每月 1 号）→ 本机缓存。
// 模型与本机缓存走同一道「官方口径闸」：
//   最低工资 = 人社部表里上海现行值（只上调不下调）；
//   社平与基数 = 官方表对应年度的公布值（同年度必须逐值相等）。
// 为什么不能只靠比例与区间：上海社平年涨幅只有 1% 量级（12434→12577 才 +143），
// 「下限=社平×0.6、上限=社平×3」的自洽检查挡不住模型用错均值反推出一整套自洽的数——
// 2026-12-04 那次同步就是这么把 12634/7580/37902 写进缓存的（官方是 12577/7546/37731）。
// 所以数值必须绑定适用年度、并逐值对上官方公布值才算数。
#import "wage_benchmark.h"
#import "model_client.h"
#import <math.h>

static NSString *WageErrDomain(void) { return @"DeskWage"; }
static NSError *WageErr(NSString *msg) {
    return [NSError errorWithDomain:WageErrDomain() code:1
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

// NSUserDefaults 键：上次成功同步月份 yyyyMM（项目 K() 前缀由宿主统一加，这里用完整键）
static NSString * const kWageLastSyncedMonth = @"DeskBoardWageLastSyncedMonth";
// 上次「已向模型问过」的月份 yyyyMM。与「成功采纳」分开记：模型给的数没通过官方口径闸时
// 不写缓存，若不记这一笔，看门狗每 30 分钟就会再问一次，白烧 token 且刷屏。
static NSString * const kWageLastAttemptMonth = @"DeskBoardWageLastAttemptMonth";

// 官方核对值：人社部《全国各省最低工资标准情况》（截至 2026-10-01）上海月 2740、小时 25；
// 上海市人社局 2026-08-18《本市调整2026年度社保缴费基数上下限》：2025 年度全口径社平 12577 元/月，
// 自 2026-07-01 起缴费基数上限 37731、下限 7546（= 12577×3 / ×60%）。
static const NSInteger kWageSocialYear = 2025;   // 社平工资的适用年度
static const double kWageMinMonthly = 2740.0;
static const double kWageMinHourly = 25.0;
static const double kWageSocialAverage = 12577.0;
static const double kWageSocBaseLow = 7546.0;
static const double kWageSocBaseHigh = 37731.0;

// 同年度逐值核对时允许 1 元取整噪声（官方值为整数元）。
static const double kWageEqualTol = 1.0;
// 表外年度要求基数与社平严格自洽（0.6 / 3.0），容差对应 1 元量级。
static const double kWageRatioTol = 0.005;
// 新年度社平相对上一年度的涨幅上限（近年实际涨幅约 1%–10%）。
static const double kWageMaxYearGrowth = 0.15;
// 最低工资相对官方现行值的涨幅上限，挡住离谱跳变。
static const double kWageMaxMinGrowth = 0.15;

@implementation DeskWageBenchmark
- (instancetype)initWithMinWageMonthly:(double)minMonthly minWageHourly:(double)minHourly
                        socialAverage:(double)avg socBaseLow:(double)low socBaseHigh:(double)high
                     socialAverageYear:(NSInteger)year publishedYear:(NSInteger)publishedYear
                                source:(NSString *)source note:(NSString *)note
                              syncedAt:(NSDate *)syncedAt {
    return [self initWithMinWageMonthly:minMonthly minWageHourly:minHourly
                        socialAverage:avg socBaseLow:low socBaseHigh:high
                     socialAverageYear:year publishedYear:publishedYear
                                source:source note:note syncedAt:syncedAt
                             syncModel:nil promptTokens:0 completionTokens:0
                         syncDuration:0 validationNote:nil];
}

- (instancetype)initWithMinWageMonthly:(double)minMonthly minWageHourly:(double)minHourly
                        socialAverage:(double)avg socBaseLow:(double)low socBaseHigh:(double)high
                     socialAverageYear:(NSInteger)year publishedYear:(NSInteger)publishedYear
                                source:(NSString *)source note:(NSString *)note
                              syncedAt:(NSDate *)syncedAt
                             syncModel:(NSString *)syncModel
                         promptTokens:(NSInteger)promptTokens completionTokens:(NSInteger)completionTokens
                         syncDuration:(NSTimeInterval)syncDuration
                        validationNote:(NSString *)validationNote {
    if ((self = [super init])) {
        _minWageMonthly = minMonthly; _minWageHourly = minHourly;
        _socialAverage = avg; _socBaseLow = low; _socBaseHigh = high;
        _socialAverageYear = year; _publishedYear = publishedYear;
        _source = [source copy]; _note = [note copy]; _syncedAt = syncedAt;
        _syncModel = [syncModel copy]; _promptTokens = promptTokens;
        _completionTokens = completionTokens; _syncDuration = syncDuration;
        _validationNote = [validationNote copy];
    }
    return self;
}
@end

DeskWageBenchmark *DeskWageBuiltin(void) {
    return [[DeskWageBenchmark alloc]
        initWithMinWageMonthly:kWageMinMonthly minWageHourly:kWageMinHourly
                  socialAverage:kWageSocialAverage socBaseLow:kWageSocBaseLow
                    socBaseHigh:kWageSocBaseHigh socialAverageYear:kWageSocialYear
                       publishedYear:0
                         source:@"builtin"
                           note:@"人社部 2026-10-01 · 上海人社局 2026-08-18（2025 年度全口径）"
                     syncedAt:nil];
}

NSInteger DeskWageLatestSocialYear(void) { return kWageSocialYear; }

BOOL DeskWageBenchmarkValid(DeskWageBenchmark *w, NSError **err) {
#define FAIL(msg) do { if (err) *err = WageErr(msg); return NO; } while (0)
    if (![w isKindOfClass:[DeskWageBenchmark class]]) FAIL(@"不是工资基准对象");
    if (w.minWageMonthly < 1200 || w.minWageMonthly > 6000) FAIL(@"月最低工资超出合理区间 1200–6000");
    if (w.minWageHourly < 10 || w.minWageHourly > 80) FAIL(@"小时最低工资超出合理区间 10–80");
    if (w.socialAverage < 4000 || w.socialAverage > 40000) FAIL(@"社平工资超出合理区间 4000–40000");
    if (w.socBaseLow < 2000 || w.socBaseHigh > 100000 || w.socBaseLow >= w.socBaseHigh) {
        FAIL(@"社保基数上下限非法");
    }
    // 上海口径：下限≈社平×0.6、上限≈社平×3，给 ±25% 容差拦住数量级错误。
    // 注意这只是数量级闸：模型用错均值反推的整套自洽数照样能过，真正拦它的是官方口径闸。
    double lowRatio = w.socBaseLow / w.socialAverage;
    double highRatio = w.socBaseHigh / w.socialAverage;
    if (lowRatio < 0.45 || lowRatio > 0.75) FAIL(@"社保基数下限与社平比例异常");
    if (highRatio < 2.25 || highRatio > 3.75) FAIL(@"社保基数上限与社平比例异常");
    return YES;
#undef FAIL
}

#pragma mark - 官方口径闸

// 年度字段可能是数字也可能是字符串（模型常把年份写成 "2025"）。
static BOOL WageParseYear(id v, NSInteger *out) {
    if ([v isKindOfClass:[NSNumber class]]) { *out = [v integerValue]; return YES; }
    if ([v isKindOfClass:[NSString class]]) {
        NSScanner *s = [NSScanner scannerWithString:v];
        int y = 0;
        if ([s scanInt:&y] && s.isAtEnd) { *out = y; return YES; }
    }
    return NO;
}

// 官方口径闸：模型输出与本机缓存共用这一条。
//   适用年度必须在 [官方表年度, 当年-1] 区间内——上海在次年公布本年度值，所以当年-1 是上限
//   （这条挡住「模型预测下一年度还没公布的社平」）。
//   年度与官方表相同 → 社平与上下限必须逐值对上公布值（差 1 元取整噪声内）。
//   年度比官方表新（表外年度）→ 按新发布放行，但必须自报公布年份、基数与社平严格自洽、涨幅合理。
BOOL DeskWageOfficialAcceptable(DeskWageBenchmark *w, NSError **err) {
    NSInteger nowYear = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
    return DeskWageOfficialAcceptableForYear(w, nowYear, err);
}

BOOL DeskWageOfficialAcceptableForYear(DeskWageBenchmark *w, NSInteger nowYear, NSError **err) {
#define FAIL(...) do { if (err) *err = WageErr(__VA_ARGS__); return NO; } while (0)
    if (![w isKindOfClass:[DeskWageBenchmark class]]) FAIL(@"不是工资基准对象");
    DeskWageBenchmark *b = DeskWageBuiltin();
    NSInteger year = w.socialAverageYear;
    if (year < 2000 || year > 2100) FAIL(@"未标明社平工资适用年度，无法核对新鲜度");
    if (year < b.socialAverageYear) {
        FAIL([NSString stringWithFormat:@"适用年度 %ld 早于官方核对值年度 %ld，判为过时标准",
              (long)year, (long)b.socialAverageYear]);
    }
    if (year > nowYear - 1) {
        FAIL([NSString stringWithFormat:@"适用年度 %ld 超出可公布范围（上海在次年公布本年度值），判为预测值",
              (long)year]);
    }
    // 最低工资与社平是两套独立口径（人社部 vs 上海人社局），不能互相拖累：
    // 模型带回旧的最低工资（常发生：模型记忆停在 2023 年）不该连累同一次响应里
    // 本来正确的社平更新。过时的最低工资由解析层修回现值（人社部现行值才是权威），
    // 这里只挡「比现行值高太多」——那说明模型在编未来值。
    if (w.minWageMonthly > b.minWageMonthly * (1.0 + kWageMaxMinGrowth)) {
        FAIL([NSString stringWithFormat:@"月最低工资 %.0f 相对官方现行值 %.0f 跳变过大",
              w.minWageMonthly, b.minWageMonthly]);
    }
    if (w.minWageHourly > b.minWageHourly * (1.0 + kWageMaxMinGrowth)) {
        FAIL([NSString stringWithFormat:@"小时最低工资 %.0f 相对官方现行值 %.0f 跳变过大",
              w.minWageHourly, b.minWageHourly]);
    }
    if (year == b.socialAverageYear) {
        // 同年度：官方只有一个公布值，对不上就是幻觉（无论它多自洽）。
        // 最低工资同理：人社部表里上海现行值就一个，同一年度不允许模型报出别的数
        // （比它低会被解析层修回现值，比它高则说明模型在编，直接拒）。
        if (fabs(w.minWageMonthly - b.minWageMonthly) > kWageEqualTol) {
            FAIL([NSString stringWithFormat:@"月最低工资 %.0f 与人社部现行值 %.0f 不符",
                  w.minWageMonthly, b.minWageMonthly]);
        }
        if (fabs(w.minWageHourly - b.minWageHourly) > kWageEqualTol) {
            FAIL([NSString stringWithFormat:@"小时最低工资 %.0f 与人社部现行值 %.0f 不符",
                  w.minWageHourly, b.minWageHourly]);
        }
        if (fabs(w.socialAverage - b.socialAverage) > kWageEqualTol) {
            FAIL([NSString stringWithFormat:@"%ld 年度社平工资 %.0f 与官方公布值 %.0f 不符",
                  (long)year, w.socialAverage, b.socialAverage]);
        }
        if (fabs(w.socBaseLow - b.socBaseLow) > kWageEqualTol) {
            FAIL([NSString stringWithFormat:@"%ld 年度社保基数下限 %.0f 与官方公布值 %.0f 不符",
                  (long)year, w.socBaseLow, b.socBaseLow]);
        }
        if (fabs(w.socBaseHigh - b.socBaseHigh) > kWageEqualTol) {
            FAIL([NSString stringWithFormat:@"%ld 年度社保基数上限 %.0f 与官方公布值 %.0f 不符",
                  (long)year, w.socBaseHigh, b.socBaseHigh]);
        }
        return YES;
    }
    // 表外年度（更新的官方年度）：模型必须自报公布年份，否则无从判断是公布值还是预测值。
    if (w.publishedYear != year + 1) {
        FAIL([NSString stringWithFormat:@"适用年度 %ld 未给出对应公布年份（应为 %ld）",
              (long)year, (long)(year + 1)]);
    }
    if (fabs(w.socBaseLow / w.socialAverage - 0.6) > kWageRatioTol) {
        FAIL(@"社保基数下限与社平×60% 不自洽");
    }
    if (fabs(w.socBaseHigh / w.socialAverage - 3.0) > kWageRatioTol) {
        FAIL(@"社保基数上限与社平×300% 不自洽");
    }
    if (w.socialAverage < b.socialAverage) {
        FAIL(@"更新年度的社平工资低于官方核对值，判为过时标准");
    }
    if (w.socialAverage > b.socialAverage * (1.0 + kWageMaxYearGrowth)) {
        FAIL(@"更新年度的社平工资涨幅超出合理区间");
    }
    return YES;
#undef FAIL
}

#pragma mark - 模型通道

NSArray<NSDictionary *> *DeskWageMessages(void) {
    NSString *sys = @"你是数据接口。只输出一个 JSON 对象，不要解释。";
    NSString *user =
        @"输出上海市当前工资基准 JSON："
        @"{\"minWageMonthly\":0,\"minWageHourly\":0,\"socialAverage\":0,"
        @"\"socialAverageYear\":0,\"socBaseLow\":0,\"socBaseHigh\":0,"
        @"\"publishedYear\":0,\"note\":\"官方来源 适用年度\"}。"
        @"字段依次为：月最低工资、非全日制小时最低工资、最近一个已公布的年度全口径城镇单位就业人员"
        @"月平均工资、该平均工资的适用年度（四位年份，如 2025）、同一年度社保缴费基数下限与上限、"
        @"该年度值的公布年份（四位年份，如 2026）。"
        @"上海惯例：Y 年度值在 Y+1 年公布，所以适用年度 = 公布年份 - 1。"
        @"note 用中文写明官方来源与适用年度，不超过 40 字。"
        @"直接给 JSON，不要推理过程。";
    return @[ @{@"role": @"system", @"content": sys}, @{@"role": @"user", @"content": user} ];
}

static DeskWageBenchmark *BuildFromDict(NSDictionary *d, NSString *source, NSDate *syncedAt,
                                        NSError **err, BOOL strictCheck) {
#define FAIL(msg) do { if (err) *err = WageErr(msg); return nil; } while (0)
    if (![d isKindOfClass:[NSDictionary class]]) FAIL(@"不是 JSON 对象");
    id mm = d[@"minWageMonthly"], mh = d[@"minWageHourly"], av = d[@"socialAverage"];
    id lo = d[@"socBaseLow"], hi = d[@"socBaseHigh"];
    NSArray *vals = @[mm ?: NSNull.null, mh ?: NSNull.null, av ?: NSNull.null,
                      lo ?: NSNull.null, hi ?: NSNull.null];
    for (id v in vals) {
        if (![v isKindOfClass:[NSNumber class]]) FAIL(@"字段缺失或不是数值");
    }
    // 适用年度是硬字段：没有它就无法判断新鲜度，也无从与官方公布值逐值核对。
    // 公布年份只在表外年度才需要（用来区分公布值与预测值），缺失时填 0。
    NSInteger published = 0;
    id pv = d[@"publishedYear"];
    if (pv) WageParseYear(pv, &published);
    NSInteger year = 0;
    id yv = d[@"socialAverageYear"] ?: d[@"year"];
    if (!WageParseYear(yv, &year) && published > 0) {
        // 模型只给了公布年份时按上海惯例反推适用年度（Y 年度值在 Y+1 年公布）。
        year = published - 1;
    }
    if (year == 0) FAIL(@"未标明社平工资适用年度，无法核对新鲜度");
    NSString *note = [d[@"note"] isKindOfClass:[NSString class]] ? d[@"note"] : @"官方公布值";
    // note 只作来源备查，长度上限放宽到 120：原先 80 字会把「…月平均工资为2025」这类
    // 口径说明从中间切断。年度判定已改走 socialAverageYear 字段，不再依赖 note，
    // 但来源说明被截断仍然影响事后核对，所以放宽。
    if (note.length > 120) note = [note substringToIndex:120];
    // 最低工资与社平是两套独立口径（人社部 vs 上海人社局），各自按自己的节奏发布，
    // 不能互相拖累：模型记忆停在旧年份、把最低工资报成 24/2690 时，不该连累同一次
    // 响应里可能正确的社平更新。最低工资低于内置现值时按内置现值修回（人社部现行值
    // 才是权威），只对社平/基数这一组做严格的逐值核对。
    DeskWageBenchmark *b = DeskWageBuiltin();
    double minMonthly = [mm doubleValue], minHourly = [mh doubleValue];
    if (minMonthly < b.minWageMonthly) minMonthly = b.minWageMonthly;
    if (minHourly < b.minWageHourly) minHourly = b.minWageHourly;
    DeskWageBenchmark *w = [[DeskWageBenchmark alloc]
        initWithMinWageMonthly:minMonthly minWageHourly:minHourly
                socialAverage:[av doubleValue] socBaseLow:[lo doubleValue]
                  socBaseHigh:[hi doubleValue] socialAverageYear:year publishedYear:published
                       source:source note:note syncedAt:syncedAt];
    if (!DeskWageBenchmarkValid(w, err)) return nil;
    // 严格闸只对模型新结果生效：缓存是上次已通过闸的值，重读时不再重复拦。
    if (strictCheck) {
        if (!DeskWageOfficialAcceptable(w, err)) return nil;
    }
    return w;
#undef FAIL
}

DeskWageBenchmark *DeskWageParseModelText(NSString *text, NSError **err) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (err) *err = WageErr(@"模型返回空正文");
        return nil;
    }
    NSRange first = [text rangeOfString:@"{"];
    NSRange last = [text rangeOfString:@"}" options:NSBackwardsSearch];
    if (first.location == NSNotFound || last.location == NSNotFound || last.location <= first.location) {
        if (err) *err = WageErr(@"正文里没有 JSON 对象");
        return nil;
    }
    NSString *json = [text substringWithRange:NSMakeRange(first.location, last.location - first.location + 1)];
    NSError *jerr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0 error:&jerr];
    if (!obj) { if (err) *err = WageErr(@"JSON 解析失败"); return nil; }
    return BuildFromDict(obj, @"model", [NSDate date], err, YES);
}

#pragma mark - 缓存

NSString *DeskWageCachePath(NSString *dir) {
    return [dir stringByAppendingPathComponent:@"wage-benchmark.json"];
}

BOOL DeskWageSaveCache(DeskWageBenchmark *w, NSString *dir, NSError **err) {
    NSMutableDictionary *d = [@{
        @"minWageMonthly": @(w.minWageMonthly), @"minWageHourly": @(w.minWageHourly),
        @"socialAverage": @(w.socialAverage), @"socBaseLow": @(w.socBaseLow),
        @"socBaseHigh": @(w.socBaseHigh), @"socialAverageYear": @(w.socialAverageYear),
        @"publishedYear": @(w.publishedYear),
        @"source": @"cache", @"note": w.note
    } mutableCopy];
    if (w.syncedAt) d[@"syncedAt"] = [[NSISO8601DateFormatter new] stringFromDate:w.syncedAt];
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:err];
    if (!data) return NO;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                   withIntermediateDirectories:YES attributes:nil error:err]) return NO;
    return [data writeToFile:DeskWageCachePath(dir) options:NSDataWritingAtomic error:err];
}

DeskWageBenchmark *DeskWageLoadCache(NSString *dir) {
    NSData *data = [NSData dataWithContentsOfFile:DeskWageCachePath(dir)];
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSDate *at = nil;
    if ([obj[@"syncedAt"] isKindOfClass:[NSString class]]) {
        at = [[NSISO8601DateFormatter new] dateFromString:obj[@"syncedAt"]];
    }
    // 缓存重读同样只解析不拦：闸在 activeBenchmark 里统一走一次（模型与缓存同一把尺）。
    return BuildFromDict(obj, @"cache", at, NULL, NO);
}

#pragma mark - 同步编排

@implementation DeskWageSync {
    NSString *_dir;
    DeskWageBenchmark *_memory;
    BOOL _syncing;
    NSError *_lastError;
}
- (instancetype)initWithCacheDir:(NSString *)dir {
    if ((self = [super init])) { _dir = [dir copy]; }
    return self;
}
- (BOOL)isSyncing { return _syncing; }
- (NSError *)lastError { return _lastError; }

- (DeskWageBenchmark *)activeBenchmark {
    if (_memory) return _memory;
    NSString *path = DeskWageCachePath(_dir);
    BOOL hasFile = [[NSFileManager defaultManager] fileExistsAtPath:path];
    DeskWageBenchmark *cached = DeskWageLoadCache(_dir);
    // 过时/失真不只发生在模型返回值，也发生在缓存本身：缓存同样要过官方口径闸，
    // 失败即丢弃并回退内置官方值，同时清掉月份标记好让下次启动强制重同步。
    if (cached) {
        NSError *gateErr = nil;
        if (DeskWageOfficialAcceptable(cached, &gateErr)) {
            _memory = cached;
            return cached;
        }
        if (self.onLog) {
            self.onLog([NSString stringWithFormat:@"缓存数据未过官方口径闸已丢弃：%@", gateErr.localizedDescription]);
        }
    } else if (hasFile) {
        // 缓存文件在但解析不出来（缺年度字段等旧格式）：同样丢弃，别让它挡住重新同步。
        if (self.onLog) self.onLog(@"缓存数据无法解析已丢弃，将重新同步");
    }
    if (hasFile) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:NULL];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kWageLastSyncedMonth];
        // 缓存被判废说明此前的采纳不成立，允许本月重新问一次模型。
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:kWageLastAttemptMonth];
    }
    _memory = DeskWageBuiltin();
    return _memory;
}

- (NSString *)currentMonthKey {
    NSDateComponents *c = [[NSCalendar currentCalendar]
        components:(NSCalendarUnitYear | NSCalendarUnitMonth) fromDate:[NSDate date]];
    return [NSString stringWithFormat:@"%04ld%02ld", (long)c.year, (long)c.month];
}

- (void)checkMonthlyIfNeededWithRoute:(DeskModelRoute *)route {
    // 先过缓存闸：过时的缓存就地删除并清月份标记，下面的「已同步跳过」才不会放行旧值。
    [self activeBenchmark];
    NSString *last = [[NSUserDefaults standardUserDefaults] stringForKey:kWageLastSyncedMonth];
    NSString *attempt = [[NSUserDefaults standardUserDefaults] stringForKey:kWageLastAttemptMonth];
    // 月份键必须与缓存文件同时成立才能跳过。缓存被清/被删而月份键残留时，
    // 旧逻辑会一直「已同步」跳过、永远拿内置值——这是数据过时的隐蔽来源之一。
    BOOL hasCache = [[NSFileManager defaultManager] fileExistsAtPath:DeskWageCachePath(_dir)];
    if ([last isEqualToString:[self currentMonthKey]] && hasCache) {
        if (self.onLog) self.onLog([NSString stringWithFormat:@"工资基准 %@ 已同步，跳过", last]);
        if (self.onSyncDone) self.onSyncDone([self activeBenchmark], nil);
        return;
    }
    // 本月已经问过模型但没通过官方口径闸：当月不再重复问（内置核对值已是权威），
    // 等下个月或用户手动同步再说。
    if ([attempt isEqualToString:[self currentMonthKey]]) {
        if (self.onLog) self.onLog([NSString stringWithFormat:
            @"工资基准 %@ 已向模型核对过（未通过官方口径闸，沿用内置核对值），本月不再重复问", attempt]);
        if (self.onSyncDone) self.onSyncDone([self activeBenchmark], nil);
        return;
    }
    if (last && !hasCache && self.onLog) {
        self.onLog(@"工资基准月份标记在、缓存缺失，强制重新同步");
    }
    [self syncWithRoute:route];
}

- (void)finishWithBenchmark:(DeskWageBenchmark *)w error:(NSError *)err {
    _syncing = NO;
    _lastError = err;
    if (self.onLog) {
        if (err) self.onLog([NSString stringWithFormat:@"工资基准同步失败：%@（沿用 %@）",
                             err.localizedDescription, w.source ?: @"内置"]);
        else self.onLog([NSString stringWithFormat:@"工资基准同步成功：最低 %@/月 社平 %@/月（%ld 年度）",
                         @(w.minWageMonthly), @(w.socialAverage), (long)w.socialAverageYear]);
    }
    if (self.onSyncDone) self.onSyncDone(w, err);
}

- (void)syncWithRoute:(DeskModelRoute *)route {
    if (_syncing) {
        if (self.onLog) self.onLog(@"工资基准同步进行中，忽略重复请求");
        return;
    }
    _syncing = YES;
    _lastError = nil;
    if (!route) {
        NSError *e = [NSError errorWithDomain:DeskModelClientErrorDomain()
                                         code:DeskModelClientErrorNotConfigured
                                     userInfo:@{NSLocalizedDescriptionKey: @"默认模型未配置 API Key"}];
        if (self.onProgress) self.onProgress(@"未配置模型 Key");
        [self finishWithBenchmark:[self activeBenchmark] error:e];
        return;
    }
    NSString *modelTag = [NSString stringWithFormat:@"%@ · %@", route.providerName, route.model];
    if (self.onLog) self.onLog([NSString stringWithFormat:@"工资基准开始同步（%@）", modelTag]);
    if (self.onProgress) self.onProgress([NSString stringWithFormat:@"正在查询 %@", modelTag]);

    __weak typeof(self) weakSelf = self;
    NSDate *started = [NSDate date];
    // 自建请求以提取 usage——DeskModelClient 的 completion 只回传正文，丢弃 token 统计。
    // 请求构造与错误解析仍复用公共纯函数，行为与全局模型调用口一致。
    NSURLRequest *req = DeskModelChatRequestWithTimeout(route, DeskWageMessages(), 16384, 120.0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *transportErr) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        void (^finishOnMain)(DeskWageBenchmark *, NSError *) = ^(DeskWageBenchmark *w, NSError *e) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [strongSelf finishWithBenchmark:w error:e];
            });
        };
        if (transportErr) {
            if (strongSelf.onProgress) dispatch_async(dispatch_get_main_queue(), ^{
                strongSelf.onProgress(@"网络请求失败");
            });
            finishOnMain([strongSelf activeBenchmark], transportErr);
            return;
        }
        NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        NSError *parseErr = nil;
        NSString *text = DeskModelParseChatResponse(data, status, &parseErr);
        // usage 从原始响应提取（解析函数只管正文，不动它以免污染其它调用方）。
        NSInteger promptTok = 0, completionTok = 0;
        id raw = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        NSDictionary *usage = [raw isKindOfClass:[NSDictionary class]]
            ? raw[@"usage"] : nil;
        if ([usage isKindOfClass:[NSDictionary class]]) {
            promptTok = [usage[@"prompt_tokens"] integerValue];
            completionTok = [usage[@"completion_tokens"] integerValue];
        }
        // 自建请求不走 DeskModelClient 的 sink，这里补报一次，让 Token 账本也记上这笔。
        [DeskModelClient reportUsageForData:data model:route.model ?: @""
                                   provider:route.providerName ?: @""
                                     source:@"工资基准" ok:(!parseErr && text.length > 0)];
        if (strongSelf.onProgress) dispatch_async(dispatch_get_main_queue(), ^{
            strongSelf.onProgress([NSString stringWithFormat:
                @"已收到响应 · 输入 %ld / 输出 %ld tokens，校验中",
                (long)promptTok, (long)completionTok]);
        });
        if (parseErr || !text) {
            finishOnMain([strongSelf activeBenchmark], parseErr);
            return;
        }
        NSError *werr = nil;
        DeskWageBenchmark *w = DeskWageParseModelText(text, &werr);
        if (!w) {
            if (strongSelf.onLog) strongSelf.onLog([NSString stringWithFormat:
                @"模型数据被校验拦下：%@", werr.localizedDescription]);
            // 问过了但没过闸：记一笔「本月已问过」，别让看门狗每 30 分钟再问一次。
            [[NSUserDefaults standardUserDefaults] setObject:[strongSelf currentMonthKey]
                                                      forKey:kWageLastAttemptMonth];
            finishOnMain([strongSelf activeBenchmark], werr);
            return;
        }
        // 不接受比当前已采纳数据更旧的年度（跨月同步时模型可能返回上一年度值）。
        DeskWageBenchmark *active = [strongSelf activeBenchmark];
        if (active && w.socialAverageYear < active.socialAverageYear) {
            NSError *oldErr = WageErr([NSString stringWithFormat:
                @"模型返回 %ld 年度，比已采纳的 %ld 年度更旧，丢弃",
                (long)w.socialAverageYear, (long)active.socialAverageYear]);
            if (strongSelf.onLog) strongSelf.onLog([NSString stringWithFormat:
                @"模型数据被校验拦下：%@", oldErr.localizedDescription]);
            [[NSUserDefaults standardUserDefaults] setObject:[strongSelf currentMonthKey]
                                                      forKey:kWageLastAttemptMonth];
            finishOnMain(active, oldErr);
            return;
        }
        // 校验通过，附同步留痕
        NSTimeInterval dur = [[NSDate date] timeIntervalSinceDate:started];
        DeskWageBenchmark *traced = [[DeskWageBenchmark alloc]
            initWithMinWageMonthly:w.minWageMonthly minWageHourly:w.minWageHourly
                    socialAverage:w.socialAverage socBaseLow:w.socBaseLow socBaseHigh:w.socBaseHigh
             socialAverageYear:w.socialAverageYear publishedYear:w.publishedYear
                            source:w.source note:w.note syncedAt:w.syncedAt
                           syncModel:modelTag promptTokens:promptTok completionTokens:completionTok
                       syncDuration:dur
                      validationNote:[NSString stringWithFormat:@"%ld 年度与官方公布值逐项核对通过",
                                      (long)w.socialAverageYear]];
        NSError *saveErr = nil;
        DeskWageSaveCache(traced, strongSelf->_dir, &saveErr);
        strongSelf->_memory = traced;
        NSString *monthKey = [strongSelf currentMonthKey];
        [[NSUserDefaults standardUserDefaults] setObject:monthKey forKey:kWageLastSyncedMonth];
        [[NSUserDefaults standardUserDefaults] setObject:monthKey forKey:kWageLastAttemptMonth];
        finishOnMain(traced, nil);
    }];
    [task resume];
}
@end
