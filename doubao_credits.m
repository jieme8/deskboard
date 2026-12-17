#import "doubao_credits.h"
#import <math.h>
#import <Security/Security.h>

// 豆包工作 API 尚未抓包；用量接口地址留空占位，拿到真实接口后只改 summary 常量。
// 网页版入口用官方真实地址 doubao.com/chat/，不要用编造的 /work/usage（会 404）。
static NSString *const kDoubaoUsageURL = @"https://www.doubao.com/chat/";
// 2026-12 抓包实测：真实额度接口带 a_bogus 签名，裸请求 404；只能由页面 JS hook 捕获响应。
// 保留此常量仅供 summaryRequest 记录来源，不再作为直连地址。
static NSString *const kDoubaoSummaryURL = @"https://www.doubao.com/alice/commerce/sale/subscription/quota/summary/";

static id DCObject(id value, Class cls) { return [value isKindOfClass:cls] ? value : nil; }
static NSInteger DCInteger(id value, NSInteger fallback) {
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value integerValue];
    if ([value isKindOfClass:[NSString class]]) return [(NSString *)value integerValue];
    return fallback;
}
static double DCNumber(id value, double fallback) {
    double n = 0;
    if ([value isKindOfClass:[NSNumber class]]) n = [(NSNumber *)value doubleValue];
    else if ([value isKindOfClass:[NSString class]]) n = [(NSString *)value doubleValue];
    else return fallback;
    return isnan(n) || isinf(n) ? fallback : n;
}
static BOOL DCBool(id value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value boolValue];
    if ([value isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)value lowercaseString];
        if ([s isEqualToString:@"yes"] || [s isEqualToString:@"true"] || [s isEqualToString:@"1"]) return YES;
        if ([s isEqualToString:@"no"] || [s isEqualToString:@"false"] || [s isEqualToString:@"0"]) return NO;
    }
    return fallback;
}
static NSString *DCString(id value) { return [value isKindOfClass:[NSString class]] ? value : @""; }
static NSError *DCError(DeskCreditsErrorCode code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *DCError(DeskCreditsErrorCode code, NSString *format, ...) {
    va_list args; va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return [NSError errorWithDomain:DeskCreditsErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

@implementation DeskDoubaoSnapshot

- (instancetype)init {
    if ((self = [super init])) {
        _phase = DeskDoubaoPhaseUnknown;
        _balance = -1;
        _quotaIntervalUsedPercent = -1;
        _quotaWeeklyUsedPercent = -1;
        _streakCount = -1;
        _todayBonus = -1;
        _planLine = @"";
        _remindDayKey = @"";
        _remindFiredMask = 0;
        _rewardTotal = -1;
        _rewardDayKey = @"";
        _rewardBaseTotal = -1;
        _manualCheckInDayKey = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    DeskDoubaoSnapshot *c = [[DeskDoubaoSnapshot allocWithZone:zone] init];
    c.phase = _phase; c.hasSession = _hasSession; c.authorizing = _authorizing;
    c.refreshing = _refreshing; c.balance = _balance; c.planLine = [_planLine copy];
    c.quotaIntervalUsedPercent = _quotaIntervalUsedPercent; c.quotaIntervalEndAt = _quotaIntervalEndAt;
    c.quotaWeeklyUsedPercent = _quotaWeeklyUsedPercent; c.quotaWeeklyEndAt = _quotaWeeklyEndAt;
    c.streakCount = _streakCount; c.todayBonus = _todayBonus; c.checkedInToday = _checkedInToday;
    c.mondayDouble = _mondayDouble; c.lastSyncAt = _lastSyncAt; c.stale = _stale;
    c.remindDayKey = [_remindDayKey copy]; c.remindFiredMask = _remindFiredMask;
    c.rewardTotal = _rewardTotal; c.rewardDayKey = [_rewardDayKey copy];
    c.rewardBaseTotal = _rewardBaseTotal; c.rewardSeenGrowth = _rewardSeenGrowth;
    c.manualCheckInDayKey = [_manualCheckInDayKey copy];
    c.lastError = [_lastError copy];
    return c;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"phase"] = @(_phase); d[@"hasSession"] = @(_hasSession);
    d[@"authorizing"] = @(_authorizing); d[@"refreshing"] = @(_refreshing);
    d[@"balance"] = @(_balance); d[@"planLine"] = _planLine ?: @"";
    d[@"quotaIntervalUsedPercent"] = @(_quotaIntervalUsedPercent);
    d[@"quotaIntervalEndAt"] = @(_quotaIntervalEndAt);
    d[@"quotaWeeklyUsedPercent"] = @(_quotaWeeklyUsedPercent);
    d[@"quotaWeeklyEndAt"] = @(_quotaWeeklyEndAt);
    d[@"streakCount"] = @(_streakCount); d[@"todayBonus"] = @(_todayBonus);
    d[@"checkedInToday"] = @(_checkedInToday); d[@"mondayDouble"] = @(_mondayDouble);
    d[@"remindDayKey"] = _remindDayKey ?: @""; d[@"remindFiredMask"] = @(_remindFiredMask);
    d[@"rewardTotal"] = @(_rewardTotal); d[@"rewardDayKey"] = _rewardDayKey ?: @"";
    d[@"rewardBaseTotal"] = @(_rewardBaseTotal); d[@"rewardSeenGrowth"] = @(_rewardSeenGrowth);
    d[@"manualCheckInDayKey"] = _manualCheckInDayKey ?: @"";
    d[@"lastSyncAt"] = @(_lastSyncAt); d[@"stale"] = @(_stale);
    if (_lastError.length) d[@"lastError"] = _lastError;
    return d;
}

+ (instancetype)snapshotWithDictionary:(NSDictionary *)dictionary {
    DeskDoubaoSnapshot *s = [DeskDoubaoSnapshot new];
    if (![dictionary isKindOfClass:[NSDictionary class]]) return s;
    s.phase = (DeskDoubaoPhase)DCInteger(dictionary[@"phase"], DeskDoubaoPhaseUnknown);
    s.hasSession = DCBool(dictionary[@"hasSession"], NO);
    s.authorizing = DCBool(dictionary[@"authorizing"], NO);
    s.refreshing = DCBool(dictionary[@"refreshing"], NO);
    s.balance = DCNumber(dictionary[@"balance"], -1);
    s.planLine = DCString(dictionary[@"planLine"]);
    s.quotaIntervalUsedPercent = DCNumber(dictionary[@"quotaIntervalUsedPercent"], -1);
    s.quotaIntervalEndAt = DCNumber(dictionary[@"quotaIntervalEndAt"], 0);
    s.quotaWeeklyUsedPercent = DCNumber(dictionary[@"quotaWeeklyUsedPercent"], -1);
    s.quotaWeeklyEndAt = DCNumber(dictionary[@"quotaWeeklyEndAt"], 0);
    s.streakCount = DCInteger(dictionary[@"streakCount"], -1);
    s.todayBonus = DCInteger(dictionary[@"todayBonus"], -1);
    s.checkedInToday = DCBool(dictionary[@"checkedInToday"], NO);
    s.mondayDouble = DCBool(dictionary[@"mondayDouble"], NO);
    s.remindDayKey = DCString(dictionary[@"remindDayKey"]);
    s.remindFiredMask = DCInteger(dictionary[@"remindFiredMask"], 0);
    s.rewardTotal = DCNumber(dictionary[@"rewardTotal"], -1);
    s.rewardDayKey = DCString(dictionary[@"rewardDayKey"]);
    s.rewardBaseTotal = DCNumber(dictionary[@"rewardBaseTotal"], -1);
    s.rewardSeenGrowth = DCBool(dictionary[@"rewardSeenGrowth"], NO);
    s.manualCheckInDayKey = DCString(dictionary[@"manualCheckInDayKey"]);
    s.lastSyncAt = DCNumber(dictionary[@"lastSyncAt"], 0);
    s.stale = DCBool(dictionary[@"stale"], NO);
    s.lastError = DCString(dictionary[@"lastError"]);
    return s;
}

@end

// 容错取值：JSON 字段名可能随接口调整，逐个别名尝试，缺失即回退。
static double DCFirstNumber(NSDictionary *d, NSArray<NSString *> *keys, double fallback) {
    for (NSString *key in keys) {
        id v = d[key];
        if (v != nil) return DCNumber(v, fallback);
    }
    return fallback;
}

BOOL DeskDoubaoApplySummary(DeskDoubaoSnapshot *snapshot, NSDictionary *json,
                            NSTimeInterval now, NSError **error) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = DCError(DeskCreditsErrorJSON, @"豆包工作响应不是 JSON 对象");
        return NO;
    }
    if (DCInteger(json[@"code"], 0) == 401) {
        if (error) *error = DCError(DeskCreditsErrorAuth, @"豆包工作登录已过期");
        return NO;
    }
    NSDictionary *data = DCObject(json[@"data"], [NSDictionary class]) ?: json;

    // 2026-12 抓包实测的豆包网页版额度字段（alice/commerce/.../quota/summary）：
    // quota_remaining_amount 是带千分位的字符串（如 "2,656"），DCNumber 直接转会得到 2，
    // 必须先去掉逗号。planLine 取订阅短名，活动赠送额度窗口换算 5H / 7D 两段。
    static double (^Amount)(id) = ^double(id v) {
        if ([v isKindOfClass:[NSNumber class]]) return [(NSNumber *)v doubleValue];
        if (![v isKindOfClass:[NSString class]]) return -1;
        NSString *clean = [(NSString *)v stringByReplacingOccurrencesOfString:@"," withString:@""];
        return [clean doubleValue];
    };
    NSDictionary *sub = DCObject(data[@"current_subscription"], [NSDictionary class]);
    NSDictionary *display = DCObject(sub[@"display"], [NSDictionary class]);
    NSString *planShort = DCString(display[@"short_name"]);
    NSDictionary *incentive = DCObject(data[@"incentive_quota_section"], [NSDictionary class]);
    NSArray *groups = DCObject(incentive[@"window_limit_groups"], [NSArray class]);
    NSArray *limits = groups.firstObject ? DCObject(groups.firstObject[@"window_limits"], [NSArray class]) : nil;
    NSDictionary *w0 = limits.count > 0 ? DCObject(limits[0], [NSDictionary class]) : nil;
    NSDictionary *w1 = limits.count > 1 ? DCObject(limits[1], [NSDictionary class]) : nil;
    // 签到奖励发到 doubao_activity_reward_quota（活动赠送额度）窗口；网页版没有签到字段，
    // 只能靠这个窗口的 total_amount 日内增长反推「今天签过」。按 feature_group 精确取，不靠 firstObject。
    double rewardTotal = -1;
    for (id g in groups) {
        NSDictionary *group = DCObject(g, [NSDictionary class]);
        if (![DCString(group[@"feature_group"]) isEqualToString:@"doubao_activity_reward_quota"]) continue;
        NSArray *gl = DCObject(group[@"window_limits"], [NSArray class]);
        NSDictionary *gw = gl.count > 0 ? DCObject(gl[0], [NSDictionary class]) : nil;
        if (gw[@"total_amount"]) rewardTotal = Amount(gw[@"total_amount"]);
        break;
    }
    // 毫秒时间戳（1798609204208）换算成秒。
    static NSTimeInterval (^EndAt)(id) = ^NSTimeInterval(id v) {
        double raw = DCNumber(v, 0);
        if (raw <= 0) return 0;
        return raw > 1e11 ? raw / 1000.0 : raw;
    };

    snapshot.phase = DeskDoubaoPhaseReady;
    snapshot.hasSession = YES;
    snapshot.authorizing = NO;
    snapshot.refreshing = NO;
    double balance = DCFirstNumber(data, @[@"balance", @"remainingQuota", @"quota"], -1);
    if (balance < 0 && data[@"quota_remaining_amount"]) balance = Amount(data[@"quota_remaining_amount"]);
    snapshot.balance = balance;
    snapshot.planLine = planShort.length ? [planShort stringByAppendingString:@" · 浏览器登录"]
        : (DCString(data[@"planLine"]).length ? DCString(data[@"planLine"]) : @"免费版 · 浏览器登录");
    double used0 = DCFirstNumber(data, @[@"quotaIntervalUsedPercent", @"used5h"], -1);
    if (used0 < 0 && w0) used0 = DCFirstNumber((NSDictionary *)w0, @[@"used_percent"], -1);
    double used1 = DCFirstNumber(data, @[@"quotaWeeklyUsedPercent", @"used7d"], -1);
    if (used1 < 0 && w1) used1 = DCFirstNumber((NSDictionary *)w1, @[@"used_percent"], -1);
    snapshot.quotaIntervalUsedPercent = used0;
    snapshot.quotaWeeklyUsedPercent = used1;
    NSTimeInterval intervalEnd = DCFirstNumber(data, @[@"quotaIntervalEndAt", @"reset5h"], 0);
    NSTimeInterval weeklyEnd = DCFirstNumber(data, @[@"quotaWeeklyEndAt", @"reset7d"], 0);
    if (intervalEnd <= 0 && w0) intervalEnd = EndAt(w0[@"end_time"]);
    if (weeklyEnd <= 0 && w1) weeklyEnd = EndAt(w1[@"end_time"]);
    snapshot.quotaIntervalEndAt = intervalEnd > now ? intervalEnd : (intervalEnd > 0 ? now + intervalEnd : 0);
    snapshot.quotaWeeklyEndAt = weeklyEnd > now ? weeklyEnd : (weeklyEnd > 0 ? now + weeklyEnd : 0);
    snapshot.streakCount = DCInteger(data[@"streakCount"], -1);
    snapshot.todayBonus = DCInteger(data[@"todayBonus"], -1);
    // checkedInToday 只有接口真的给了才采信：缺失时保持 NO 但由 DeskDoubaoIsCheckedInToday
    // 走本地推断，不能把「字段不存在」当成「今天没签」直接报提醒。
    snapshot.checkedInToday = data[@"checkedInToday"] ? DCBool(data[@"checkedInToday"], NO) : NO;
    snapshot.mondayDouble = DCBool(data[@"mondayDouble"], NO);
    DeskDoubaoObserveRewardTotal(snapshot, rewardTotal, now);
    snapshot.lastSyncAt = now;
    snapshot.stale = NO;
    snapshot.lastError = nil;
    return YES;
}

NSString *DeskDoubaoFormatQuota(double value) {
    if (!isfinite(value) || value < 0) return @"—";
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.maximumFractionDigits = 0;
    return [f stringFromNumber:@(value)] ?: @"—";
}

BOOL DeskDoubaoShouldRefresh(DeskDoubaoSnapshot *snapshot, NSTimeInterval now) {
    if (!snapshot.hasSession || snapshot.refreshing || snapshot.authorizing ||
        snapshot.phase == DeskDoubaoPhaseNeedsAuth) return NO;
    return DeskCreditsRefreshDue(snapshot.lastSyncAt, now, DeskCreditsPlatformDoubao);
}

#pragma mark - 未签到提醒（纯函数，校验工具可直接喂样本）

// 三档触发点：北京时间 10:00 / 14:00 / 20:30。
// 窗口 = 「档位时刻起、到当天结束」，不再是整点后 60 分钟：
// 原来的 60 分钟窗在睡眠 / 组件未运行时会让这一档永久丢失（先生反馈的「没提醒」就是这种）。
// 重复触发由 remindFiredMask 去重，每档每天仍只报一次。
DeskDoubaoRemindStage DeskDoubaoRemindStageAtTime(NSTimeInterval now) {
    NSInteger hour = DeskCreditsHourOfDay(now);
    NSInteger minute = (NSInteger)(((int64_t)now / 60) % 60);
    if (hour > 20 || (hour == 20 && minute >= 30)) return DeskDoubaoRemindStage2030;
    if (hour >= 14) return DeskDoubaoRemindStage1400;
    if (hour >= 10) return DeskDoubaoRemindStage1000;
    return DeskDoubaoRemindStageNone;
}

// 今天是否视为已签。优先级：接口直给 > 手动标记 > 活动额度日内增长。
// 网页版 quota/summary 不含签到字段，所以后两层是实际生效的判据。
BOOL DeskDoubaoIsCheckedInToday(DeskDoubaoSnapshot *snapshot, NSTimeInterval now) {
    if (!snapshot) return NO;
    if (snapshot.checkedInToday) return YES;
    NSString *day = DeskCreditsDayKey(now);
    if (snapshot.manualCheckInDayKey.length && [day isEqualToString:snapshot.manualCheckInDayKey]) return YES;
    if (snapshot.rewardSeenGrowth && [day isEqualToString:snapshot.rewardDayKey]) return YES;
    return NO;
}

// 用新抓到的活动赠送额度总额更新签到推断。
// 跨天：重置基线为当前值（昨天签的额度不算今天）。日内：总额高于基线即视为今天签过。
// total_amount 是滚动窗口（赠送额度 30 天有效），会因过期而下降，所以只认「增长」不认「下降」。
void DeskDoubaoObserveRewardTotal(DeskDoubaoSnapshot *snapshot, double rewardTotal, NSTimeInterval now) {
    if (!snapshot || rewardTotal < 0) return;
    NSString *day = DeskCreditsDayKey(now);
    if (![day isEqualToString:snapshot.rewardDayKey]) {
        snapshot.rewardDayKey = day;
        snapshot.rewardBaseTotal = rewardTotal;
        snapshot.rewardSeenGrowth = NO;
    } else if (snapshot.rewardBaseTotal < 0) {
        snapshot.rewardBaseTotal = rewardTotal;
    } else if (rewardTotal > snapshot.rewardBaseTotal + 0.5) {
        snapshot.rewardSeenGrowth = YES;
    }
    snapshot.rewardTotal = rewardTotal;
}

void DeskDoubaoMarkManualCheckIn(DeskDoubaoSnapshot *snapshot, NSTimeInterval now) {
    if (!snapshot) return;
    snapshot.manualCheckInDayKey = DeskCreditsDayKey(now);
}

BOOL DeskDoubaoShouldRemind(DeskDoubaoSnapshot *snapshot, NSTimeInterval now) {
    if (!snapshot) return NO;
    // 静默窗（22:30–次日08:30 等）沿用签到中心统一口径，不打扰。
    if (!DeskCreditsAutoRefreshAllowed(now)) return NO;
    // 前置：已登录 + Ready + 非陈旧 + 今天确实还没签。
    if (!snapshot.hasSession || snapshot.phase != DeskDoubaoPhaseReady || snapshot.stale) return NO;
    if (DeskDoubaoIsCheckedInToday(snapshot, now)) return NO;
    // 当前必须已过某一档的时刻。
    DeskDoubaoRemindStage stage = DeskDoubaoRemindStageAtTime(now);
    if (stage == DeskDoubaoRemindStageNone) return NO;
    // 去重：同一北京日、同一档位只报一次；跨天掩码自动失效。
    NSString *day = DeskCreditsDayKey(now);
    if ([day isEqualToString:snapshot.remindDayKey] &&
        (snapshot.remindFiredMask & stage)) return NO;
    return YES;
}

void DeskDoubaoMarkReminded(DeskDoubaoSnapshot *snapshot, DeskDoubaoRemindStage stage, NSTimeInterval now) {
    if (!snapshot || stage == DeskDoubaoRemindStageNone) return;
    NSString *day = DeskCreditsDayKey(now);
    if (![day isEqualToString:snapshot.remindDayKey]) {
        snapshot.remindDayKey = day;
        snapshot.remindFiredMask = 0;   // 跨天重置
    }
    snapshot.remindFiredMask |= stage;
}

BOOL DeskDoubaoCookieAllowed(NSHTTPCookie *cookie) {
    NSString *domain = cookie.domain.lowercaseString;
    while ([domain hasPrefix:@"."]) domain = [domain substringFromIndex:1];
    for (NSString *allowed in @[@"doubao.com", @"bytedance.com"]) {
        if ([domain isEqualToString:allowed] || [domain hasSuffix:[@"." stringByAppendingString:allowed]]) return YES;
    }
    return NO;
}

NSData *DeskDoubaoArchiveCookies(NSArray<NSHTTPCookie *> *cookies) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSHTTPCookie *cookie in cookies) {
        if (!DeskDoubaoCookieAllowed(cookie)) continue;
        NSMutableDictionary *p = [NSMutableDictionary dictionary];
        p[NSHTTPCookieDomain] = cookie.domain; p[NSHTTPCookieName] = cookie.name;
        p[NSHTTPCookieValue] = cookie.value ?: @""; p[NSHTTPCookiePath] = cookie.path ?: @"/";
        p[NSHTTPCookieSecure] = @(cookie.isSecure);
        if (cookie.expiresDate) p[@"expiresAt"] = @(cookie.expiresDate.timeIntervalSince1970);
        [items addObject:p];
    }
    return [NSJSONSerialization dataWithJSONObject:items options:0 error:NULL] ?: [NSData data];
}

NSArray<NSHTTPCookie *> *DeskDoubaoRestoreCookies(NSData *data) {
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![json isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *cookies = [NSMutableArray array];
    for (id item in json) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *p = [item mutableCopy];
        id expiresAt = p[@"expiresAt"];
        if ([expiresAt isKindOfClass:[NSNumber class]]) {
            p[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:[expiresAt doubleValue]];
            [p removeObjectForKey:@"expiresAt"];
        }
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:p];
        if (cookie && DeskDoubaoCookieAllowed(cookie)) [cookies addObject:cookie];
    }
    return cookies;
}

static NSDictionary *DCKeychainQuery(NSString *service) {
    return @{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
             (__bridge id)kSecAttrService: service,
             (__bridge id)kSecAttrAccount: @"doubao-session"};
}
static OSStatus DCSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service) {
    NSData *data = DeskDoubaoArchiveCookies(cookies);
    NSMutableDictionary *q = [DCKeychainQuery(service) mutableCopy];
    q[(__bridge id)kSecValueData] = data;
    q[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)q, NULL);
    if (status == errSecDuplicateItem) {
        status = SecItemUpdate((__bridge CFDictionaryRef)DCKeychainQuery(service),
                               (__bridge CFDictionaryRef)@{(__bridge id)kSecValueData: data});
    }
    return status;
}
static NSArray<NSHTTPCookie *> *DCLoadCookies(NSString *service) {
    NSMutableDictionary *q = [DCKeychainQuery(service) mutableCopy];
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef item = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &item) != errSecSuccess || !item) return @[];
    return DeskDoubaoRestoreCookies((__bridge_transfer NSData *)item);
}
BOOL DeskDoubaoSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service, NSError **error) {
    OSStatus s = DCSaveCookies(cookies, service);
    if (s != errSecSuccess && error) *error = DCError(DeskCreditsErrorAuth, @"豆包工作凭据保存失败（%ld）", (long)s);
    return s == errSecSuccess;
}
NSArray<NSHTTPCookie *> *DeskDoubaoLoadCookies(NSString *service) { return DCLoadCookies(service); }
BOOL DeskDoubaoDeleteCookies(NSString *service, NSError **error) {
    OSStatus s = SecItemDelete((__bridge CFDictionaryRef)DCKeychainQuery(service));
    if (s != errSecSuccess && s != errSecItemNotFound && error)
        *error = DCError(DeskCreditsErrorAuth, @"豆包工作凭据清理失败（%ld）", (long)s);
    return s == errSecSuccess || s == errSecItemNotFound;
}

@implementation DeskDoubaoCredits {
    dispatch_queue_t _queue;
    DeskDoubaoSnapshot *_snapshot;
    NSString *_statePath;
    NSString *_keychainService;
    NSArray<NSHTTPCookie *> *_cookies;
    DeskDoubaoRequestBlock _requestBlock;
    NSDictionary *_remoteSummary;   // WKWebView 页面抓到的真实额度 JSON（签名接口无法直连）
    NSTimeInterval _lastAttemptAt;
}

- (instancetype)init {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [self initWithDirectory:[base stringByAppendingPathComponent:@"DeskBoard/Credits"]
                   keychainService:@"com.hujie.deskboard.doubao.session"];
}
- (instancetype)initWithDirectory:(NSString *)directory keychainService:(NSString *)keychainService {
    return [self initWithDirectory:directory keychainService:keychainService requestBlock:nil];
}
- (instancetype)initWithDirectory:(NSString *)directory
                   keychainService:(NSString *)keychainService
                      requestBlock:(DeskDoubaoRequestBlock)requestBlock {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hujie.deskboard.doubao", DISPATCH_QUEUE_SERIAL);
        _snapshot = [DeskDoubaoSnapshot new];
        _directory = [directory copy];
        _statePath = [[directory stringByAppendingPathComponent:@"doubao.json"] copy];
        _keychainService = [keychainService copy];
        _requestBlock = [requestBlock copy];
        _cookies = @[];
    }
    return self;
}

- (DeskDoubaoSnapshot *)snapshot { @synchronized (self) { return _snapshot; } }
- (BOOL)hasSession { @synchronized (self) { return _cookies.count > 0; } }

- (void)note:(NSString *)format, ... {
    va_list args; va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    void (^handler)(NSString *) = _onLog;
    if (handler) handler(message);
}
- (void)persist:(DeskDoubaoSnapshot *)snapshot {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:_directory withIntermediateDirectories:YES
                   attributes:@{NSFilePosixPermissions: @0700} error:NULL];
    NSData *data = [NSJSONSerialization dataWithJSONObject:
                    @{@"version": @1, @"snapshot": [snapshot dictionaryRepresentation]}
                                                  options:NSJSONWritingPrettyPrinted error:NULL];
    if (!data) return;
    [data writeToFile:_statePath options:NSDataWritingAtomic error:NULL];
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:_statePath error:NULL];
}
- (void)publish:(DeskDoubaoSnapshot *)snapshot {
    DeskDoubaoSnapshot *copy = [snapshot copy];
    @synchronized (self) { _snapshot = copy; }
    if (_onChange) _onChange(copy);
    [self persist:copy];
}

- (BOOL)load {
    NSData *raw = [NSData dataWithContentsOfFile:_statePath];
    NSDictionary *store = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL] : nil;
    NSDictionary *saved = DCObject(store[@"snapshot"], [NSDictionary class]);
    DeskDoubaoSnapshot *snapshot = saved ? [DeskDoubaoSnapshot snapshotWithDictionary:saved]
                                         : [DeskDoubaoSnapshot new];
    NSArray *cookies = DeskDoubaoLoadCookies(_keychainService);
    @synchronized (self) { _cookies = cookies; }
    snapshot.authorizing = NO; snapshot.refreshing = NO;
    if (cookies.count == 0) {
        // API 未接入：无会话时不做任何请求，保持占位态，与其余未接平台一致。
        snapshot = [DeskDoubaoSnapshot new];
        snapshot.lastError = @"豆包工作未登录（菜单 › 签到中心 › 豆包工作 › 登录）";
    } else {
        snapshot.hasSession = YES;
    }
    [self publish:snapshot];
    [self note:cookies.count ? @"豆包工作会话已恢复，等待额度同步" : @"豆包工作未登录，仅占位展示"];
    return cookies.count > 0;
}

- (NSURLRequest *)summaryRequest {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kDoubaoSummaryURL]];
    r.HTTPMethod = @"GET"; r.timeoutInterval = 20;
    [r setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [r setValue:kDoubaoUsageURL forHTTPHeaderField:@"Referer"];
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSHTTPCookie *c in _cookies) {
        if (!DeskDoubaoCookieAllowed(c) || !c.name.length) continue;
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", c.name, c.value ?: @""]];
    }
    if (pairs.count) [r setValue:[pairs componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
    return r;
}

- (NSDictionary *)requestSummary:(NSError **)error {
    // 优先用页面 hook 抓到的真实响应；带 a_bogus 签名的接口无法在原生层直连。
    if (_remoteSummary) return _remoteSummary;
    if (_requestBlock) return _requestBlock([self summaryRequest], error);
    if (error) *error = DCError(DeskCreditsErrorMissing, @"豆包工作额度等待页面抓取");
    return nil;
}
// 用给定的真实额度 JSON 解析并发布快照（抓取回调专用，不再回头触发抓取，避免递归）。
- (void)applySummaryJSON:(NSDictionary *)json {
    DeskDoubaoSnapshot *snapshot = [self.snapshot copy];
    NSError *error = nil;
    if (!json || !DeskDoubaoApplySummary(snapshot, json, [NSDate date].timeIntervalSince1970, &error)) {
        snapshot.refreshing = NO;
        snapshot.phase = error.code == DeskCreditsErrorAuth ? DeskDoubaoPhaseNeedsAuth : DeskDoubaoPhaseError;
        snapshot.stale = snapshot.balance >= 0;
        snapshot.lastError = error.localizedDescription ?: @"未知错误";
        [self note:@"豆包工作额度同步失败：%@", snapshot.lastError];
    }
    [self publish:snapshot];
}

- (void)applyQuotaJSON:(NSDictionary *)json {
    if (![json isKindOfClass:[NSDictionary class]] || json.allKeys.count == 0) return;
    dispatch_async(_queue, ^{
        _remoteSummary = [json copy];   // 仅作抓取失败时的离线兜底，绝不作为「最新值」长期复用
        [self applySummaryJSON:_remoteSummary];
    });
}

- (void)refreshSync {
    if (!self.hasSession) return;
    // 有页面抓取通道时，每次刷新都必须重新抓一次：额度会随签到/消耗实时变化，
    // 旧 _remoteSummary 只是上次快照，长期复用会让卡面永远停在首次抓到的值。
    void (^fetch)(void) = _onQuotaFetch;
    if (fetch) {
        // 不置 refreshing：抓取超时/失败时不能让卡面永久停在「同步中」，
        // 也不能让 DeskDoubaoShouldRefresh 因 refreshing 拒绝下一拍重试。
        // 成功由 applyQuotaJSON → applySummaryJSON 发布真实值并清掉提示。
        DeskDoubaoSnapshot *s = [self.snapshot copy];
        s.lastError = @"正在从豆包页面读取真实额度";
        [self publish:s];
        _lastAttemptAt = [NSDate date].timeIntervalSince1970;
        dispatch_async(dispatch_get_main_queue(), fetch);
        return;
    }
    // 无抓取通道（如 CLI 校验/直连 requestBlock）：用缓存或直连结果解析，不伪造数字。
    NSError *error = nil;
    NSDictionary *json = [self requestSummary:&error];
    [self applySummaryJSON:json];
}

- (void)refreshAsync {
    dispatch_async(_queue, ^{ [self refreshSync]; });
}

// 未签到提醒判定：命中则写去重标记并发布（persist 随之落盘）。
// 只在串行队列里改快照，主线程拿到的是完整副本，与现有 onChange 路径一致。
- (DeskDoubaoRemindStage)checkReminderNow {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    __block DeskDoubaoRemindStage hit = DeskDoubaoRemindStageNone;
    dispatch_sync(_queue, ^{
        DeskDoubaoSnapshot *cur = self.snapshot;
        if (!DeskDoubaoShouldRemind(cur, now)) return;
        DeskDoubaoSnapshot *next = [cur copy];
        DeskDoubaoMarkReminded(next, DeskDoubaoRemindStageAtTime(now), now);
        hit = DeskDoubaoRemindStageAtTime(now);
        [self publish:next];
        [self note:@"未签到提醒命中（档位 %ld，今日已标记）", (long)hit];
    });
    return hit;
}

// 手动标记今天已签（胶囊点「签到」）：串行队列里改快照再发布，卡面立刻回到只读额度态。
- (void)markCheckedInToday {
    dispatch_async(_queue, ^{
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        DeskDoubaoSnapshot *next = [self.snapshot copy];
        DeskDoubaoMarkManualCheckIn(next, now);
        [self publish:next];
        [self note:@"手动标记今日已签到（%@）", DeskCreditsDayKey(now)];
    });
}

- (void)start {
    dispatch_async(_queue, ^{
        [self load];
        if (self.hasSession) [self refreshSync];
    });
}
- (void)tick {
    dispatch_async(_queue, ^{
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (self.hasSession && DeskDoubaoShouldRefresh(self.snapshot, now)) [self refreshSync];
    });
}

- (void)beginAuthorizationWithURLHandler:(void (^)(NSString *))urlHandler
                               completion:(void (^)(BOOL, NSError *))completion {
    // 浏览器登录授权入口：打开豆包网页版，引导用户从页面导入 Cookie。
    NSString *url = kDoubaoUsageURL;
    if (urlHandler) urlHandler(url);
    if (completion) completion(NO, DCError(DeskCreditsErrorMissing,
        @"豆包工作 Cookie 导入尚未接入，请先抓包确认额度接口"));
    [self note:@"豆包工作授权：Cookie 导入尚未接入"];
}
- (void)completeAuthorizationWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                              completion:(void (^)(BOOL, NSError *))completion {
    NSError *error = nil;
    BOOL ok = DeskDoubaoSaveCookies(cookies, _keychainService, &error);
    if (ok) {
        @synchronized (self) { _cookies = cookies; }
        [self load];
    }
    if (completion) completion(ok, error);
}
- (void)cancelAuthorization { [self note:@"豆包工作授权已取消"]; }
- (BOOL)clearCredentials:(NSError **)error {
    BOOL ok = DeskDoubaoDeleteCookies(_keychainService, error);
    @synchronized (self) { _cookies = @[]; }
    [self load];
    return ok;
}

@end
