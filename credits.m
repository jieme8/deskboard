#import "credits.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "doubao_credits.h"
#import <CommonCrypto/CommonDigest.h>
#import <math.h>

NSErrorDomain const DeskCreditsErrorDomain = @"DeskCreditsErrorDomain";

const NSInteger kDeskCreditsRecordWindowDays = 30;

// MiniMax Code 的接口（2026-10 实测可用）。全部集中在这里，改版时只改这一处。
static NSString *const kStatusURL =
    @"https://agent.minimax.cn/minimax-cloud/api/v1/signin/status?timezone_offset=28800&is_desktop=1&client=desktop";
static NSString *const kClaimURL =
    @"https://agent.minimax.cn/minimax-cloud/api/v1/signin/claim?timezone_offset=28800&is_desktop=1&client=desktop";
static NSString *const kMembershipURL =
    @"https://agent.minimax.cn/matrix/api/v1/commerce/get_membership_info";
// 逐笔积分明细：只用于聚合 72h 到期，失败不影响余额/签到。
static NSString *const kCreditDetailsURL =
    @"https://agent.minimax.cn/minimax-cloud/api/v1/credit/details";
// Token Plan 限额：和签到用的 agent.minimax.cn 是两套 host，同一把 OAuth token 两边都能用。
// 三家国内 host 实测返回完全一致；api.minimax.io 是国际站，本账号拿 401，不能用。
static NSString *const kQuotaHosts[] = {
    @"https://api.minimaxi.com",
    @"https://api.minimax.chat",
    @"https://api.minimax.cn",
};
static NSString *const kQuotaPath = @"/backend/account/token_plan/remains_percent";
static NSString *const kDeviceCodeURL = @"https://account.minimax.cn/oauth2/device/code";
static NSString *const kTokenURL = @"https://account.minimax.cn/oauth2/token";

static NSString *const kClientID = @"mcode-public";
static NSString *const kScope = @"agent.default";
static NSString *const kAudience = @"agent-backend";
static NSString *const kDeviceGrant = @"urn:ietf:params:oauth:grant-type:device_code";

// ===== 签到 / 积分余额调度（北京时间 UTC+8）=====
// 自动签到时刻：北京时间 08:30。到点后当天一直允许补签（ShouldAutoClaim 共用）。
static const NSTimeInterval kAutoClaimAtSeconds = 8 * 3600 + 30 * 60;    // 08:30

// 允许联网刷新的窗口（北京时间）：08:30–11:00、12:00–22:30，其余静默。
// 多久真拉一次由各平台自己的阈值决定（MiniMax 25 分钟 / Trae·Qoder·WorkBuddy 10 分钟 /
// LongCat·豆包 15 分钟），主调度只在允许窗口内每分钟驱动一次，不再有全局节拍。
static const NSTimeInterval kRefreshStart   = 8 * 3600 + 30 * 60;  // 08:30
static const NSTimeInterval kMorningEnd     = 11 * 3600;           // 11:00
static const NSTimeInterval kNoonStart      = 12 * 3600;           // 12:00
static const NSTimeInterval kEveningEnd     = 22 * 3600 + 30 * 60;  // 22:30

static const NSTimeInterval kStatusRefreshInterval = 25 * 60;
static const NSTimeInterval kStatusRetryInterval = 5 * 60;
// 余额刷新周期与状态共用 MiniMax 平台阈值（25 分钟），判定统一走 DeskCreditsRefreshDue。
static const NSTimeInterval kBalanceRetryInterval = 30 * 60;
static const NSTimeInterval kClaimRetryInterval = 30 * 60;
static const NSTimeInterval kTokenEarlyRefresh = 5 * 60;
static const NSTimeInterval kStaleAfter = 2 * 60 * 60;

static NSError *CreditsError(DeskCreditsErrorCode code, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *CreditsError(DeskCreditsErrorCode code, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:DeskCreditsErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg ?: @"未知错误"}];
}

// API 响应和落盘 JSON 都是外部边界：字段可能是 NSNull，直接 integerValue/boolValue
// 会因 unrecognized selector 崩掉。这两个助手和 NumberOr 同一款，缺省语义与 nil 消息一致。
static NSInteger IntOr(id v, NSInteger fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v integerValue];
    if ([v isKindOfClass:[NSString class]]) return [v integerValue];
    return fallback;
}

static BOOL BoolOr(id v, BOOL fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v boolValue];
    if ([v isKindOfClass:[NSString class]]) return [v boolValue];
    return fallback;
}

static BOOL CheckBaseResp(NSDictionary *json, NSError **err) {
    id br = json[@"base_resp"];
    if (![br isKindOfClass:[NSDictionary class]]) return YES;
    NSInteger code = IntOr(((NSDictionary *)br)[@"status_code"], 0);
    if (code == 0) return YES;
    id raw = ((NSDictionary *)br)[@"status_msg"];
    NSString *msg = [raw isKindOfClass:[NSString class]] ? raw : @"未知错误";
    if (err) *err = CreditsError(DeskCreditsErrorAPI, @"接口返回 %ld：%@", (long)code, msg);
    return NO;
}

static double NumberOr(id v, double fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    if ([v isKindOfClass:[NSString class]]) return [v doubleValue];
    return fallback;
}

// 限额接口的百分比是带 % 的字符串（"16%"），也可能是纯数字。两种都收，认不出返回 fallback。
static double PercentOr(id v, double fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    if ([v isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)v stringByTrimmingCharactersInSet:
                       [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([s hasSuffix:@"%"]) s = [s substringToIndex:s.length - 1];
        if (s.length == 0) return fallback;
        return s.doubleValue;
    }
    return fallback;
}

static NSString *Base64URL(NSData *data) {
    NSString *s = [data base64EncodedStringWithOptions:0];
    s = [s stringByReplacingOccurrencesOfString:@"+" withString:@"-"];
    s = [s stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    s = [s stringByReplacingOccurrencesOfString:@"=" withString:@""];
    return s;
}

static NSString *URLEscape(NSString *s) {
    NSCharacterSet *ok = [NSCharacterSet characterSetWithCharactersInString:
                          @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    return [s stringByAddingPercentEncodingWithAllowedCharacters:ok] ?: @"";
}

static NSString *FormEncode(NSDictionary<NSString *, NSString *> *fields) {
    NSMutableArray<NSString *> *pairs = [NSMutableArray array];
    NSArray<NSString *> *keys = [fields.allKeys sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *k in keys) {
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", URLEscape(k), URLEscape(fields[k])]];
    }
    return [pairs componentsJoinedByString:@"&"];
}

static BOOL WriteProtectedJSON(NSDictionary *dict, NSString *path, NSError **err) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:err];
    if (!data) return NO;
    if (![data writeToFile:path options:NSDataWritingAtomic error:err]) return NO;
    NSDictionary *attrs = @{NSFilePosixPermissions: @0600};
    if (![[NSFileManager defaultManager] setAttributes:attrs ofItemAtPath:path error:err]) return NO;
    return YES;
}

// —— 时间与格式化 ——

NSTimeInterval DeskCreditsDayStart(NSTimeInterval t) {
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    NSDate *d = [NSDate dateWithTimeIntervalSince1970:t];
    return [[cal startOfDayForDate:d] timeIntervalSince1970];
}

BOOL DeskCreditsAutoClaimWindowOpen(NSTimeInterval t) {
    return t - DeskCreditsDayStart(t) >= kAutoClaimAtSeconds;
}

NSInteger DeskCreditsHourOfDay(NSTimeInterval t) {
    NSTimeInterval sec = t - DeskCreditsDayStart(t);
    if (sec < 0) sec = 0;
    return (NSInteger)((long long)sec / 3600) % 24;
}

BOOL DeskCreditsHourlyCheckDue(NSTimeInterval t, NSInteger lastHour) {
    NSTimeInterval sec = t - DeskCreditsDayStart(t);
    if (sec < 0) return NO;
    long long intoHour = ((long long)sec) % 3600;
    NSInteger hour = DeskCreditsHourOfDay(t);
    return intoHour >= 5 * 60 && hour != lastHour;
}

// 是否处在允许联网刷新的窗口（北京时间 08:30–11:00、12:00–22:30）。
// 边界全用「含起点、不含终点」的半开区间，整点切换不重不漏。
BOOL DeskCreditsAutoRefreshAllowed(NSTimeInterval t) {
    NSTimeInterval sec = t - DeskCreditsDayStart(t);
    if (sec < 0) sec = 0;
    return (sec >= kRefreshStart && sec < kMorningEnd) || (sec >= kNoonStart && sec < kEveningEnd);
}

NSTimeInterval DeskCreditsPlatformRefreshInterval(DeskCreditsPlatform p) {
    switch (p) {
        case DeskCreditsPlatformMiniMax: return kStatusRefreshInterval;   // 25 分钟
        case DeskCreditsPlatformTrae:
        case DeskCreditsPlatformWorkBuddy:
        case DeskCreditsPlatformQoder: return 10 * 60;
        case DeskCreditsPlatformLongCat:
        case DeskCreditsPlatformDoubao: return 15 * 60;
    }
    return 15 * 60;
}

// 主调度 60s 一拍；lastSyncAt 在联网返回后才写，通常比拍点晚 1–3s。
// 45s 容差：大于慢请求余量，又留出 15s 防止比点早一拍误触发（60s 拍）。
const NSTimeInterval kDeskCreditsRefreshTickSlack = 45.0;

BOOL DeskCreditsRefreshDue(NSTimeInterval lastSyncAt, NSTimeInterval now, DeskCreditsPlatform p) {
    if (!(lastSyncAt > 0)) return YES;
    NSTimeInterval due = DeskCreditsPlatformRefreshInterval(p) - kDeskCreditsRefreshTickSlack;
    return now - lastSyncAt >= due;
}

NSTimeInterval DeskCreditsNextWindowStart(NSTimeInterval t) {
    NSTimeInterval dayStart = DeskCreditsDayStart(t);
    NSTimeInterval sec = t - dayStart;
    if (sec < 0) sec = 0;
    if (sec < kRefreshStart) return dayStart + kRefreshStart;        // 当天 08:30
    if (sec < kMorningEnd) return 0;                                 // 窗口内
    if (sec < kNoonStart) return dayStart + kNoonStart;              // 当天 12:00
    if (sec < kEveningEnd) return 0;                                 // 窗口内
    return dayStart + 86400.0 + kRefreshStart;                       // 次日 08:30
}

NSString *DeskCreditsRefreshBadge(DeskCreditsSlot *s, NSTimeInterval now,
                                  DeskCreditsRefreshBadgeTone *tone, double *progress) {
    DeskCreditsRefreshBadgeTone t = DeskCreditsRefreshBadgeToneNone;
    double p = 0;
    NSString *text = @"";
    if (s && s.connected
        && s.kind != DeskCreditsSlotKindUnconnected
        && s.kind != DeskCreditsSlotKindNeedsAuth) {
        NSTimeInterval interval = DeskCreditsPlatformRefreshInterval(s.platform);
        if (s.kind == DeskCreditsSlotKindWorking) {
            t = DeskCreditsRefreshBadgeToneBusy;
            p = 1;
            text = @"同步中";
        } else if (s.kind == DeskCreditsSlotKindError) {
            // 错误态不写分钟数：各卡退避不同（MiniMax / LongCat 5 分钟，其余每分钟），
            // 写死会骗人；间隔在悬停提示里给。
            t = DeskCreditsRefreshBadgeToneError;
            text = @"重试";
        } else if (!DeskCreditsAutoRefreshAllowed(now)) {
            t = DeskCreditsRefreshBadgeToneSilent;
            text = @"静默";
        } else if (!(s.lastSyncAt > 0)) {
            t = DeskCreditsRefreshBadgeToneWarn;
            p = 1;
            text = @"未同步";
        } else {
            NSTimeInterval next = s.lastSyncAt + interval;
            if (next <= now) {
                t = DeskCreditsRefreshBadgeToneWarn;
                p = 1;
                text = @"0s";
            } else if (!DeskCreditsAutoRefreshAllowed(next)) {
                // 下次会落进静默窗：顺延到窗口起点，卡面直接写静默，不给假分钟数。
                t = DeskCreditsRefreshBadgeToneSilent;
                text = @"静默";
            } else {
                NSTimeInterval remain = next - now;
                p = MAX(0.0, MIN(1.0, 1.0 - remain / interval));
                if (remain <= 60) {
                    // 最后 1 分钟逐秒跳（视图侧起 1 秒表）；双时标版面省掉「0m」前缀，
                    // 写成 36s，给最长的 WorkBuddy 平台名留出间距。
                    t = DeskCreditsRefreshBadgeToneWarn;
                    long sec = (long)floor(remain);
                    if (sec < 0) sec = 0;
                    text = [NSString stringWithFormat:@"%lds", sec];
                } else {
                    t = remain <= 300 ? DeskCreditsRefreshBadgeToneWarn : DeskCreditsRefreshBadgeToneCalm;
                    text = [NSString stringWithFormat:@"%ldm", (long)floor(remain / 60)];
                }
            }
        }
    }
    if (tone) *tone = t;
    if (progress) *progress = p;
    return text;
}

// 最近刷新时间：与 DeskCreditsDayKey 同款纯整数 UTC+8 算法，不走 NSDateFormatter。
static NSString *DeskCreditsClockHHMM(NSTimeInterval t) {
    long long sec = (long long)floor(t + 28800.0);
    long long daySec = sec % 86400;
    if (daySec < 0) daySec += 86400;
    long long mins = daySec / 60;
    return [NSString stringWithFormat:@"%02lld:%02lld", mins / 60, mins % 60];
}

BOOL DeskCreditsLastRefreshCrossDay(NSTimeInterval lastSyncAt, NSTimeInterval now) {
    if (!(lastSyncAt > 0) || !(now > 0)) return NO;
    long long dLast = (long long)floor((lastSyncAt + 28800.0) / 86400.0);
    long long dNow = (long long)floor((now + 28800.0) / 86400.0);
    return dNow - dLast >= 1;
}

NSString *DeskCreditsLastRefreshText(NSTimeInterval lastSyncAt, NSTimeInterval now) {
    if (!(lastSyncAt > 0)) return @"未同步";
    // 含时钟回拨 / lastSyncAt 落在未来：负年龄钳成「刚刚」，不显示负数与未来时刻。
    if (now - lastSyncAt < 60.0) return @"刚刚";
    long long dLast = (long long)floor((lastSyncAt + 28800.0) / 86400.0);
    long long dNow = (long long)floor((now + 28800.0) / 86400.0);
    if (dNow <= dLast) return DeskCreditsClockHHMM(lastSyncAt);
    if (dNow - dLast == 1) return [@"昨天 " stringByAppendingString:DeskCreditsClockHHMM(lastSyncAt)];
    NSString *key = DeskCreditsDayKey(lastSyncAt);   // YYYY-MM-DD
    if (key.length >= 10) {
        return [NSString stringWithFormat:@"%@/%@",
                [key substringWithRange:NSMakeRange(5, 2)],
                [key substringWithRange:NSMakeRange(8, 2)]];
    }
    return @"—";
}

// 日期键改成纯整数算法：原来每次调用都 alloc/init 一个 NSDateFormatter，
// 触发 ICU DateFormatSymbols::createForLocale（几十微秒级，sample 里看得见）。
// 签到卡每帧重绘时会走 CreditsRecordDateText → DeskCreditsDayKey，60fps 下
// 每分钟三千多次 formatter 建销，是「GPU/CPU 双高」的一个实锤来源。
// 这里只算 UTC+8 日历日：epoch 秒 → +28800 → 除 86400 得天数 → 从 1970-01-01 推回年月日。
NSString *DeskCreditsDayKey(NSTimeInterval t) {
    if (!(t > 0)) return @"";
    long long days = (long long)floor((t + 28800.0) / 86400.0);
    long long z = days + 719468;                 // 把纪元挪到 0000-03-01，让闰日落在年末
    long long era = (z >= 0 ? z : z - 146096) / 146097;
    long long doe = z - era * 146097;            // [0, 146096] 当年第几天（0 起）
    long long yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;  // [0, 399]
    long long y = yoe + era * 400;
    long long doy = doe - (365 * yoe + yoe / 4 - yoe / 100);   // [0, 365]
    long long mp = (5 * doy + 2) / 153;          // [0, 11] 月序（3 月 = 0）
    long long d = doy - (153 * mp + 2) / 5 + 1;  // [1, 31]
    long long m = mp < 10 ? mp + 3 : mp - 9;     // [1, 12]
    y += (m <= 2) ? 1 : 0;
    return [NSString stringWithFormat:@"%04lld-%02lld-%02lld", y, m, d];
}

BOOL DeskCreditsInExpiringWindow(NSTimeInterval expiry, NSTimeInterval now) {
    if (expiry <= now) return NO;
    return (expiry - now) <= DeskCreditsExpiringWindow;
}

BOOL DeskPlatformHas72h(DeskCreditsPlatform p) {
    switch (p) {
        case DeskCreditsPlatformMiniMax:
        case DeskCreditsPlatformTrae:
        case DeskCreditsPlatformWorkBuddy:
        case DeskCreditsPlatformLongCat:
            return YES;
        case DeskCreditsPlatformQoder:
        case DeskCreditsPlatformDoubao:  // 5H/7D 是重置倒计时，不是到期告警；不接 60fps 帧表
            return NO;
    }
    return NO;
}

BOOL DeskCreditsSlotHasExpiring(DeskCreditsSlot *s) {
    if (!s.connected || s.expiring3dAmount <= 0) return NO;
    switch (s.kind) {
        case DeskCreditsSlotKindUnconnected:
        case DeskCreditsSlotKindNeedsAuth:
        case DeskCreditsSlotKindError:
        case DeskCreditsSlotKindWorking:
            return NO;
        default:
            return YES;
    }
}

NSInteger DeskCreditsExpiryUrgency(DeskCreditsSlot *s, NSTimeInterval now) {
    if (!DeskCreditsSlotHasExpiring(s) || s.expiring3dNearestAt <= now) return 0;
    NSTimeInterval left = s.expiring3dNearestAt - now;
    if (left <= 24.0 * 3600.0) return 2;
    // 只要这一格显示了「72h N」徽章，就必须同时有边框光影——徽章亮着、
    // 边框不呼吸会读成「系统漏画了」。分档只看剩余时间：
    // ≤24h 紧急档（更亮更快），其余常规档。
    //
    // 这里原来还有一条「到期量 < 余额 5% → 静默」的占比判据。Trae 的每日
    // 签到包按天滚动到期、FIFO 消耗后窗口内只剩个位数积分（实测 11 / 3311
    // ≈ 0.3%），占比对它永远够不到 5%，于是徽章出来了、光影却是静的。
    return 1;
}

// —— Token Plan 限额：纯函数，绘制 / 命令行 / 校验共用同一套口径 ——

// 阈值是本轮实现时定的（设计稿只写了「青 → 琥珀 → 红」，没给数字）：
// 8 成是常规的告警线，100% 是「用尽」没有歧义。
static const double kQuotaWarnPercent = 80.0;
static const double kQuotaCritPercent = 100.0;

DeskCreditsQuotaTone DeskCreditsQuotaToneForPercent(double usedPercent) {
    if (!isfinite(usedPercent) || usedPercent < 0) return DeskCreditsQuotaToneCalm;
    if (usedPercent >= kQuotaCritPercent) return DeskCreditsQuotaToneCrit;
    if (usedPercent >= kQuotaWarnPercent) return DeskCreditsQuotaToneWarn;
    return DeskCreditsQuotaToneCalm;
}

BOOL DeskCreditsSlotShowsQuota(DeskCreditsSlot *s) {
    if (s.platform != DeskCreditsPlatformMiniMax) return NO;
    if (!s.connected || s.kind == DeskCreditsSlotKindUnconnected) return NO;
    if (s.kind == DeskCreditsSlotKindNeedsAuth || s.kind == DeskCreditsSlotKindError) return NO;
    if (!s.hasQuota) return NO;
    // 两个窗口必须同时可用：任何一段拿不到有限已用% 或标了「不限量」，
    // 整块就不画（副行回到免费/购买），避免只画半条看起来像渲染坏了。
    if (s.quotaIntervalUnlimited || s.quotaWeeklyUnlimited) return NO;
    if (!isfinite(s.quotaIntervalUsedPercent) || s.quotaIntervalUsedPercent < 0) return NO;
    if (!isfinite(s.quotaWeeklyUsedPercent) || s.quotaWeeklyUsedPercent < 0) return NO;
    return YES;
}

NSString *DeskCreditsFormatPoints(double v) {
    if (!isfinite(v) || v < 0) return @"—";
    double rounded = floor(v + 0.5);
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.usesGroupingSeparator = YES;
    f.groupingSeparator = @",";
    f.maximumFractionDigits = 0;
    f.minimumFractionDigits = 0;
    return [f stringFromNumber:@(rounded)] ?: @"—";
}

NSString *DeskCreditsFormatSignedPoints(double v) {
    if (!isfinite(v) || v < 0) return @"—";
    return [@"+" stringByAppendingString:DeskCreditsFormatPoints(v)];
}

NSString *DeskCreditsSyncText(NSTimeInterval lastSyncAt, NSTimeInterval now) {
    if (!(lastSyncAt > 0)) return @"未同步";
    double age = now - lastSyncAt;
    if (age < 0) age = 0;
    if (age < 60) return @"刚刚同步";
    if (age < 3600) {
        NSDateFormatter *f = [NSDateFormatter new];
        f.dateFormat = @"HH:mm";
        return [NSString stringWithFormat:@"%@ 同步",
                [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:lastSyncAt]] ?: @"—"];
    }
    if (age < 24 * 3600) {
        return [NSString stringWithFormat:@"%ld 小时前", (long)floor(age / 3600.0)];
    }
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"MM-dd";
    return [NSString stringWithFormat:@"%@ 同步",
            [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:lastSyncAt]] ?: @"—"];
}

BOOL DeskCreditsSyncIsStale(NSTimeInterval lastSyncAt, NSTimeInterval now) {
    return !(lastSyncAt > 0) || now - lastSyncAt > kStaleAfter;
}

NSString *DeskCreditsStatusText(DeskCreditsSnapshot *s) {
    if (!s.authorized) return @"未授权";
    if (s.authorizing) return @"等待授权";
    if (s.needsAuth) return @"登录过期";
    if (s.claiming) return @"签到中…";
    if (s.claimFailed) return @"领取失败";
    if (s.phase == DeskCreditsPhaseError && !s.hasStatus) return @"接口异常";
    if (s.todayChecked) {
        return [NSString stringWithFormat:@"已签 %@", DeskCreditsFormatSignedPoints(s.todayPoints)];
    }
    if (s.hasToday) {
        return [NSString stringWithFormat:@"待签 %@", DeskCreditsFormatSignedPoints(s.todayPoints)];
    }
    if (s.refreshing) return @"同步中…";
    return @"—";
}

NSString *DeskCreditsCycleText(DeskCreditsSnapshot *s) {
    NSInteger len = [s cycleLength];
    if (len <= 0) len = 7;
    if (!s.hasToday || s.todayDayNo <= 0) {
        return [NSString stringWithFormat:@"本轮 —/%ld", (long)len];
    }
    return [NSString stringWithFormat:@"本轮 %ld/%ld", (long)s.todayDayNo, (long)len];
}

NSString *DeskCreditsNextText(DeskCreditsSnapshot *s) {
    if (!s.authorized) return @"尚未授权";
    if (s.authorizing) return @"等待浏览器授权";
    if (s.needsAuth) return @"登录已过期";
    if (s.claiming) return @"正在领取…";
    if (!s.hasToday) return s.refreshing ? @"正在同步" : @"—";
    if (!s.todayChecked) {
        if (s.todayPoints >= 0) {
            return [NSString stringWithFormat:@"今日 %@ · 现在可签",
                    DeskCreditsFormatSignedPoints(s.todayPoints)];
        }
        return @"今日 现在可签";
    }
    double next = [s nextReward];
    if (next >= 0) {
        return [NSString stringWithFormat:@"明日 %@ · 00:00",
                DeskCreditsFormatSignedPoints(next)];
    }
    NSInteger len = [s cycleLength];
    if (len > 0 && s.todayDayNo >= len) return @"明日 新一轮 · 00:00";
    return @"明日 —";
}

NSString *DeskCreditsPhaseText(DeskCreditsSnapshot *s) {
    if (!s.authorized) return @"未授权";
    if (s.authorizing) return @"等待授权";
    if (s.needsAuth) return @"登录过期";
    if (s.claiming) return @"签到中";
    if (s.claimFailed) return @"领取失败";
    if (s.phase == DeskCreditsPhaseError && !s.hasStatus) return @"接口异常";
    if (s.todayChecked) return @"已签";
    if (s.hasToday) return @"待签";
    return @"—";
}

NSString *DeskCreditsPKCEVerifier(void) {
    unsigned char buf[32];
    arc4random_buf(buf, sizeof buf);
    return Base64URL([NSData dataWithBytes:buf length:sizeof buf]);
}

NSString *DeskCreditsPKCEChallenge(NSString *verifier) {
    NSData *in = [verifier dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(in.bytes, (CC_LONG)in.length, digest);
    return Base64URL([NSData dataWithBytes:digest length:sizeof digest]);
}

// —— 数据对象 ——

@implementation DeskCreditsDay

- (instancetype)init {
    if ((self = [super init])) {
        _points = -1;
        _bonusPoints = 0;
    }
    return self;
}

- (instancetype)initWithDictionary:(NSDictionary *)d {
    if ((self = [super init])) {
        _dayNo = IntOr(d[@"day_no"], 0);
        _status = IntOr(d[@"status"], 0);
        _points = NumberOr(d[@"points"], -1);
        _bonusPoints = NumberOr(d[@"bonus_points"], 0);
        _isToday = BoolOr(d[@"is_today"], NO);
    }
    return self;
}

- (BOOL)claimed { return _status == 3; }

- (double)total {
    if (_points < 0) return -1;
    return _points + MAX(0, _bonusPoints);
}

- (id)copyWithZone:(NSZone *)zone {
    DeskCreditsDay *c = [[DeskCreditsDay allocWithZone:zone] init];
    c.dayNo = _dayNo;
    c.status = _status;
    c.points = _points;
    c.bonusPoints = _bonusPoints;
    c.isToday = _isToday;
    return c;
}

- (NSDictionary *)dictionaryRepresentation {
    return @{
        @"dayNo": @(_dayNo),
        @"status": @(_status),
        @"points": @(_points),
        @"bonusPoints": @(_bonusPoints),
        @"isToday": @(_isToday),
    };
}

@end

@implementation DeskCreditsSnapshot

- (instancetype)init {
    if ((self = [super init])) {
        _balance = -1;
        _freeBalance = -1;
        _purchasedBalance = -1;
        _expiring3dAmount = -1;
        _todayPoints = -1;
        _quotaIntervalUsedPercent = -1;
        _quotaIntervalTotalPercent = -1;
        _quotaWeeklyUsedPercent = -1;
        _quotaWeeklyTotalPercent = -1;
        _days = @[];
        _dayKey = @"";
        _phase = DeskCreditsPhaseUnknown;
    }
    return self;
}

- (DeskCreditsDay *)today {
    for (DeskCreditsDay *d in _days) {
        if (d.isToday) return d;
    }
    return nil;
}

- (DeskCreditsDay *)nextDay {
    DeskCreditsDay *t = [self today];
    if (!t) return nil;
    for (DeskCreditsDay *d in _days) {
        if (d.dayNo > t.dayNo && !d.claimed) return d;
    }
    return nil;
}

- (double)nextReward {
    if (!_hasToday) return -1;
    if (!_todayChecked) return _todayPoints >= 0 ? _todayPoints : -1;
    DeskCreditsDay *n = [self nextDay];
    return n ? n.total : -1;
}

- (NSInteger)cycleLength { return (NSInteger)_days.count; }

- (id)copyWithZone:(NSZone *)zone {
    DeskCreditsSnapshot *c = [[DeskCreditsSnapshot allocWithZone:zone] init];
    c.phase = _phase;
    c.authorized = _authorized;
    c.needsAuth = _needsAuth;
    c.authorizing = _authorizing;
    c.refreshing = _refreshing;
    c.claiming = _claiming;
    c.hasStatus = _hasStatus;
    c.days = [_days copy];
    c.hasToday = _hasToday;
    c.todayDayNo = _todayDayNo;
    c.todayChecked = _todayChecked;
    c.todayPoints = _todayPoints;
    c.balance = _balance;
    c.freeBalance = _freeBalance;
    c.purchasedBalance = _purchasedBalance;
    c.expiring3dAmount = _expiring3dAmount;
    c.expiring3dNearestAt = _expiring3dNearestAt;
    c.expiring3dDetail = _expiring3dDetail;
    c.hasQuota = _hasQuota;
    c.quotaIntervalUsedPercent = _quotaIntervalUsedPercent;
    c.quotaIntervalTotalPercent = _quotaIntervalTotalPercent;
    c.quotaIntervalEndAt = _quotaIntervalEndAt;
    c.quotaIntervalUnlimited = _quotaIntervalUnlimited;
    c.quotaWeeklyUsedPercent = _quotaWeeklyUsedPercent;
    c.quotaWeeklyTotalPercent = _quotaWeeklyTotalPercent;
    c.quotaWeeklyEndAt = _quotaWeeklyEndAt;
    c.quotaWeeklyUnlimited = _quotaWeeklyUnlimited;
    c.planTier = _planTier;
    c.lastSyncAt = _lastSyncAt;
    c.lastError = _lastError;
    c.stale = _stale;
    c.claimFailed = _claimFailed;
    c.dayKey = _dayKey ?: @"";
    return c;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableArray *days = [NSMutableArray arrayWithCapacity:_days.count];
    for (DeskCreditsDay *d in _days) [days addObject:[d dictionaryRepresentation]];
    NSMutableDictionary *d = [@{
        @"schemaVersion": @1,
        @"phase": @(_phase),
        @"hasStatus": @(_hasStatus),
        @"days": days,
        @"hasToday": @(_hasToday),
        @"todayDayNo": @(_todayDayNo),
        @"todayChecked": @(_todayChecked),
        @"todayPoints": @(_todayPoints),
        @"balance": @(_balance),
        @"freeBalance": @(_freeBalance),
        @"purchasedBalance": @(_purchasedBalance),
        @"expiring3dAmount": @(_expiring3dAmount),
        @"expiring3dNearestAt": @(_expiring3dNearestAt),
        @"expiring3dDetail": _expiring3dDetail ?: @"",
        @"hasQuota": @(_hasQuota),
        @"quotaIntervalUsedPercent": @(_quotaIntervalUsedPercent),
        @"quotaIntervalTotalPercent": @(_quotaIntervalTotalPercent),
        @"quotaIntervalEndAt": @(_quotaIntervalEndAt),
        @"quotaIntervalUnlimited": @(_quotaIntervalUnlimited),
        @"quotaWeeklyUsedPercent": @(_quotaWeeklyUsedPercent),
        @"quotaWeeklyTotalPercent": @(_quotaWeeklyTotalPercent),
        @"quotaWeeklyEndAt": @(_quotaWeeklyEndAt),
        @"quotaWeeklyUnlimited": @(_quotaWeeklyUnlimited),
        @"lastSyncAt": @(_lastSyncAt),
        @"stale": @(_stale),
        @"claimFailed": @(_claimFailed),
        @"dayKey": _dayKey ?: @"",
    } mutableCopy];
    if (_planTier.length) d[@"planTier"] = _planTier;
    if (_lastError.length) d[@"lastError"] = _lastError;
    return d;
}

+ (instancetype)snapshotWithDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    DeskCreditsSnapshot *s = [DeskCreditsSnapshot new];
    s.phase = (DeskCreditsPhase)MIN(MAX(IntOr(dict[@"phase"], 0), 0), (NSInteger)DeskCreditsPhaseError);
    s.hasStatus = BoolOr(dict[@"hasStatus"], NO);
    NSMutableArray<DeskCreditsDay *> *days = [NSMutableArray array];
    id rawDays = dict[@"days"];
    if ([rawDays isKindOfClass:[NSArray class]]) {
        for (id item in (NSArray *)rawDays) {
            if ([item isKindOfClass:[NSDictionary class]]) {
                [days addObject:[[DeskCreditsDay alloc] initWithDictionary:item]];
            }
        }
    }
    [days sortUsingComparator:^NSComparisonResult(DeskCreditsDay *a, DeskCreditsDay *b) {
        if (a.dayNo < b.dayNo) return NSOrderedAscending;
        if (a.dayNo > b.dayNo) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    s.days = days;
    s.hasToday = BoolOr(dict[@"hasToday"], NO);
    s.todayDayNo = IntOr(dict[@"todayDayNo"], 0);
    s.todayChecked = BoolOr(dict[@"todayChecked"], NO);
    s.todayPoints = NumberOr(dict[@"todayPoints"], -1);
    s.balance = NumberOr(dict[@"balance"], -1);
    s.freeBalance = NumberOr(dict[@"freeBalance"], -1);
    s.purchasedBalance = NumberOr(dict[@"purchasedBalance"], -1);
    s.expiring3dAmount = NumberOr(dict[@"expiring3dAmount"], -1);
    s.expiring3dNearestAt = NumberOr(dict[@"expiring3dNearestAt"], 0);
    s.expiring3dDetail = [dict[@"expiring3dDetail"] isKindOfClass:[NSString class]]
        ? dict[@"expiring3dDetail"] : @"";
    // 旧 state.json 没有限额键：全部落回「未知」，hasQuota=NO → 副行仍是免费/购买。
    s.hasQuota = BoolOr(dict[@"hasQuota"], NO);
    s.quotaIntervalUsedPercent = NumberOr(dict[@"quotaIntervalUsedPercent"], -1);
    s.quotaIntervalTotalPercent = NumberOr(dict[@"quotaIntervalTotalPercent"], -1);
    s.quotaIntervalEndAt = NumberOr(dict[@"quotaIntervalEndAt"], 0);
    s.quotaIntervalUnlimited = BoolOr(dict[@"quotaIntervalUnlimited"], NO);
    s.quotaWeeklyUsedPercent = NumberOr(dict[@"quotaWeeklyUsedPercent"], -1);
    s.quotaWeeklyTotalPercent = NumberOr(dict[@"quotaWeeklyTotalPercent"], -1);
    s.quotaWeeklyEndAt = NumberOr(dict[@"quotaWeeklyEndAt"], 0);
    s.quotaWeeklyUnlimited = BoolOr(dict[@"quotaWeeklyUnlimited"], NO);
    id plan = dict[@"planTier"];
    s.planTier = [plan isKindOfClass:[NSString class]] && [plan length] ? plan : nil;
    s.lastSyncAt = NumberOr(dict[@"lastSyncAt"], 0);
    id le = dict[@"lastError"];
    s.lastError = [le isKindOfClass:[NSString class]] && [le length] ? le : nil;
    s.stale = BoolOr(dict[@"stale"], NO);
    s.claimFailed = BoolOr(dict[@"claimFailed"], NO);
    id key = dict[@"dayKey"];
    s.dayKey = [key isKindOfClass:[NSString class]] ? key : @"";
    return s;
}

@end

@implementation DeskCreditsClaimResult

- (instancetype)init {
    if ((self = [super init])) {
        _outcome = DeskCreditsClaimOutcomeUnknown;
        _points = -1;
    }
    return self;
}

@end

// —— 四平台签到中心 ——

@implementation DeskCreditsSlot

- (instancetype)init {
    if ((self = [super init])) {
        _name = @"";
        _unit = @"";
        _planLine = @"";
        _statusText = @"";
        _footerText = @"";
        _balance = -1;
        _claimCount = -1;
        _currentBalance = -1;
        _queuedBalance = -1;
        _freeBalance = -1;
        _purchasedBalance = -1;
        _expiring3dAmount = -1;
        _expiring3dNearestAt = 0;
        _expiring3dDetail = @"";
        _expiring3dCycleResetText = @"";
        _streakTotal = 7;
        _loginTotalDays = 30;
        _cycleStates = @[];
        _cycleBonuses = @[];
        _actionTitles = @[];
        _authActionTitle = @"";
        _hint = @"";
        _recordMax = -1;
        _recordCoverageDays = 0;
        _recordRail = @[];
        _lastCheckInAmount = -1;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    DeskCreditsSlot *c = [[DeskCreditsSlot allocWithZone:zone] init];
    c.platform = _platform;
    c.name = _name;
    c.unit = _unit;
    c.connected = _connected;
    c.kind = _kind;
    c.balance = _balance;
    c.planLine = _planLine;
    c.statusText = _statusText;
    c.footerText = _footerText;
    c.visual = _visual;
    c.cycleStates = [_cycleStates copy];
    c.cycleBonuses = [_cycleBonuses copy];
    c.streakCount = _streakCount;
    c.streakTotal = _streakTotal;
    c.loginDays = _loginDays;
    c.loginTotalDays = _loginTotalDays;
    c.loginWarn = _loginWarn;
    c.claimCount = _claimCount;
    c.packCount = _packCount;
    c.currentBalance = _currentBalance;
    c.queuedBalance = _queuedBalance;
    c.nearestExpiryAt = _nearestExpiryAt;
    c.deviceReady = _deviceReady;
    c.lastSyncAt = _lastSyncAt;
    c.freeBalance = _freeBalance;
    c.purchasedBalance = _purchasedBalance;
    c.expiring3dAmount = _expiring3dAmount;
    c.expiring3dNearestAt = _expiring3dNearestAt;
    c.expiring3dDetail = _expiring3dDetail;
    c.expiring3dCycleResetText = _expiring3dCycleResetText;
    c.hasQuota = _hasQuota;
    c.quotaIntervalUsedPercent = _quotaIntervalUsedPercent;
    c.quotaIntervalTotalPercent = _quotaIntervalTotalPercent;
    c.quotaIntervalEndAt = _quotaIntervalEndAt;
    c.quotaIntervalUnlimited = _quotaIntervalUnlimited;
    c.quotaWeeklyUsedPercent = _quotaWeeklyUsedPercent;
    c.quotaWeeklyTotalPercent = _quotaWeeklyTotalPercent;
    c.quotaWeeklyEndAt = _quotaWeeklyEndAt;
    c.quotaWeeklyUnlimited = _quotaWeeklyUnlimited;
    c.authActionTitle = _authActionTitle;
    c.hint = _hint;
    c.actionTitles = [_actionTitles copy];
    c.recordMax = _recordMax;
    c.recordPeakDayKey = _recordPeakDayKey;
    c.recordCoverageDays = _recordCoverageDays;
    c.recordNewHigh = _recordNewHigh;
    c.recordRail = [_recordRail copy];
    c.lastCheckInDayKey = _lastCheckInDayKey;
    c.lastCheckInAmount = _lastCheckInAmount;
    return c;
}

@end

static NSString *MiniMaxFooterText(DeskCreditsSnapshot *m, BOOL pending) {
    NSInteger len = [m cycleLength] > 0 ? [m cycleLength] : 7;
    NSString *cycle = (m.hasToday && m.todayDayNo > 0)
        ? [NSString stringWithFormat:@"本轮 %ld/%ld", (long)m.todayDayNo, (long)len]
        : @"本轮 —/7";
    if (pending) {
        NSString *today = m.todayPoints >= 0
            ? [NSString stringWithFormat:@"今日 +%@", DeskCreditsFormatPoints(m.todayPoints)]
            : @"今日 —";
        return [NSString stringWithFormat:@"%@ · %@", cycle, today];
    }
    double next = [m nextReward];
    NSString *nextText = nil;
    if (next >= 0) {
        nextText = [NSString stringWithFormat:@"明日 +%@", DeskCreditsFormatPoints(next)];
    } else if (len > 0 && m.todayDayNo >= len) {
        nextText = @"明日 新一轮";
    } else {
        nextText = @"明日 —";
    }
    return [NSString stringWithFormat:@"%@ · %@", cycle, nextText];
}

static DeskCreditsSlot *MiniMaxSlotFromSnapshot(DeskCreditsSnapshot *m) {
    DeskCreditsSlot *s = [DeskCreditsSlot new];
    s.platform = DeskCreditsPlatformMiniMax;
    s.name = @"MiniMax";
    s.unit = @"积分";
    s.connected = m.authorized;
    s.balance = m.balance;
    s.freeBalance = m.freeBalance;
    s.purchasedBalance = m.purchasedBalance;
    // 72h 到期与 WorkBuddy 共用槽字段和通用渲染，不改 MiniMax 的轮次点/底栏布局。
    s.expiring3dAmount = m.expiring3dAmount;
    s.expiring3dNearestAt = m.expiring3dNearestAt;
    s.expiring3dDetail = m.expiring3dDetail ?: @"";
    s.hasQuota = m.hasQuota;
    s.quotaIntervalUsedPercent = m.quotaIntervalUsedPercent;
    s.quotaIntervalTotalPercent = m.quotaIntervalTotalPercent;
    s.quotaIntervalEndAt = m.quotaIntervalEndAt;
    s.quotaIntervalUnlimited = m.quotaIntervalUnlimited;
    s.quotaWeeklyUsedPercent = m.quotaWeeklyUsedPercent;
    s.quotaWeeklyTotalPercent = m.quotaWeeklyTotalPercent;
    s.quotaWeeklyEndAt = m.quotaWeeklyEndAt;
    s.quotaWeeklyUnlimited = m.quotaWeeklyUnlimited;
    s.lastSyncAt = m.lastSyncAt;
    NSString *tier = m.planTier.uppercaseString;
    if (!tier.length) tier = @"MCODE";
    s.planLine = [NSString stringWithFormat:@"%@ · 独立 OAuth", tier];
    s.visual = DeskCreditsVisualCycle;
    s.authActionTitle = @"重新授权…";
    s.hint = @"浏览器独立 OAuth · 自动续期";
    s.actionTitles = @[@"立即签到", @"立即刷新", @"重新授权…", @"打开 MiniMax Code 网页版"];

    NSMutableArray<NSNumber *> *states = [NSMutableArray arrayWithCapacity:7];
    NSMutableArray<NSNumber *> *bonuses = [NSMutableArray arrayWithCapacity:7];
    for (NSInteger i = 0; i < 7; i++) {
        DeskCreditsDay *d = i < (NSInteger)m.days.count ? m.days[(NSUInteger)i] : nil;
        NSInteger st = 0;
        if (d) {
            if (d.isToday) st = d.claimed ? 2 : 3;
            else if (d.claimed) st = 1;
        }
        [states addObject:@(st)];
        [bonuses addObject:@(d && d.bonusPoints > 0 ? 1 : 0)];
    }
    s.cycleStates = states;
    s.cycleBonuses = bonuses;

    if (!m.authorized) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"未授权 · 点此授权";
        s.footerText = @"独立 OAuth · 自动续期";
    } else if (m.needsAuth) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"登录过期 · 点此授权";
        s.footerText = @"需要重新授权";
    } else if (m.claiming) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"签到中…";
        s.footerText = @"正在领取";
    } else if (m.claimFailed) {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"领取失败 · 点此重试";
        s.footerText = @"今日可重试";
    } else if (m.todayChecked) {
        s.kind = DeskCreditsSlotKindSigned;
        s.statusText = m.todayPoints >= 0
            ? [NSString stringWithFormat:@"已签 +%@", DeskCreditsFormatPoints(m.todayPoints)]
            : @"已签";
        s.footerText = MiniMaxFooterText(m, NO);
    } else if (m.hasToday) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = m.todayPoints >= 0
            ? [NSString stringWithFormat:@"待签 +%@", DeskCreditsFormatPoints(m.todayPoints)]
            : @"待签";
        s.footerText = MiniMaxFooterText(m, YES);
    } else if (m.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
        s.footerText = @"等待刷新";
    } else {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"—";
        s.footerText = @"等待同步";
    }
    return s;
}

static DeskCreditsSlot *PlaceholderSlot(DeskCreditsPlatform platform,
                                        NSString *name,
                                        NSString *unit,
                                        NSString *planLine,
                                        NSString *statusText,
                                        NSString *footerText,
                                        DeskCreditsVisualKind visual,
                                        NSString *authActionTitle,
                                        NSString *hint,
                                        NSArray<NSString *> *actions) {
    DeskCreditsSlot *s = [DeskCreditsSlot new];
    s.platform = platform;
    s.name = name;
    s.unit = unit;
    s.connected = NO;
    s.kind = DeskCreditsSlotKindUnconnected;
    s.planLine = planLine;
    s.statusText = statusText;
    s.footerText = footerText;
    s.visual = visual;
    s.authActionTitle = authActionTitle;
    s.hint = hint;
    s.actionTitles = actions;
    return s;
}

static DeskCreditsSlot *TraePlaceholder(void) {
    DeskCreditsSlot *s = PlaceholderSlot(
        DeskCreditsPlatformTrae, @"Trae", @"积分",
        @"本机 storage.json · 自动续期", @"每日签到", @"待导入登录态",
        DeskCreditsVisualLoginLife,
        @"从本机导入登录态…", @"IDE 关闭时自动续期（开着让 IDE 自己续）",
        @[@"立即签到", @"刷新额度", @"从本机导入登录态…", @"打开 Trae"]);
    s.loginDays = 0;
    s.loginTotalDays = 30;
    return s;
}

// Trae 槽：余额 + 登录态条。登录态条按令牌剩余天数走，<7 天转琥珀；
// 令牌过期不等于账号失效 —— 打开 Trae 让它自己续一次，就能重新读到新令牌。
static DeskCreditsSlot *TraeSlotFromSnapshot(DeskTraeSnapshot *t) {
    DeskCreditsSlot *s = TraePlaceholder();
    s.connected = t.connected;
    s.balance = t.balance;
    s.expiring3dAmount = t.expiring3dAmount;
    s.expiring3dNearestAt = t.expiring3dNearestAt;
    s.expiring3dDetail = t.expiring3dDetail ?: @"";
    s.lastSyncAt = t.lastSyncAt;
    s.planLine = [NSString stringWithFormat:@"%@ · 本机登录态",
                  t.planTier.length ? t.planTier : @"Trae"];
    s.loginTotalDays = t.tokenSpanDays > 0 ? t.tokenSpanDays : 14.0;
    s.loginDays = t.loginDays;
    s.loginWarn = t.loginWarn;
    s.authActionTitle = @"从本机重新读取登录态";
    s.actionTitles = @[@"立即签到", @"刷新额度", @"从本机重新读取登录态", @"打开 Trae"];

    NSString *left = t.tokenExpiresAt > 0
        ? [NSString stringWithFormat:@"登录态 %.0f 天", MAX(0.0, t.loginDays)]
        : @"登录态 —";
    NSString *today = t.todayCredits >= 0
        ? [NSString stringWithFormat:@"+%@", DeskCreditsFormatPoints(t.todayCredits)]
        : @"";

    if (!t.connected) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"未找到登录态";
        s.footerText = @"打开 Trae 登录后自动读取";
    } else if (t.phase == DeskTraePhaseNeedsAuth) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"登录过期 · 点此打开";
        s.footerText = @"打开 Trae 恢复登录态";
    } else if (t.claiming) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"签到中…";
        s.footerText = @"正在领取";
    } else if (t.claimFailed) {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"签到失败 · 点此重试";
        s.footerText = @"今日可重试";
    } else if (t.checkedIn) {
        s.kind = DeskCreditsSlotKindSigned;
        s.statusText = [NSString stringWithFormat:@"已签 %@", today];
        s.footerText = left;
    } else if (t.hasStatus && t.enabled) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = [NSString stringWithFormat:@"待签 %@", today];
        s.footerText = left;
    } else if (t.hasStatus && !t.enabled) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"活动未开启";
        s.footerText = left;
    } else if (t.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
        s.footerText = @"等待刷新";
    } else {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"—";
        s.footerText = left;
    }
    if (t.lastError.length) s.hint = t.lastError;
    return s;
}

static DeskCreditsSlot *WorkBuddyPlaceholder(void) {
    DeskCreditsSlot *s = PlaceholderSlot(
        DeskCreditsPlatformWorkBuddy, @"WorkBuddy", @"积分",
        @"浏览器登录 · 每日签到", @"国内签到 · 国际无", @"待登录",
        DeskCreditsVisualStreak,
        @"登录（浏览器）…", @"本机 5.6.2+ 登录态已加密，用浏览器登录一次",
        @[@"登录（浏览器）…", @"立即签到", @"刷新额度", @"从本机导入登录态", @"打开 WorkBuddy"]);
    s.streakCount = 0;
    s.streakTotal = 7;
    return s;
}

// WorkBuddy 槽：余额 + 连签点。登录态过期只提示重新登录，不自动续期客户端那份。
static DeskCreditsSlot *WorkbuddySlotFromSnapshot(DeskWorkbuddySnapshot *w) {
    DeskCreditsSlot *s = WorkBuddyPlaceholder();
    s.connected = w.hasToken && !w.tokenExpired;
    s.balance = w.balance;
    s.expiring3dAmount = w.expiring3dAmount;
    s.expiring3dNearestAt = w.expiring3dNearestAt;
    s.expiring3dDetail = w.expiring3dDetail ?: @"";
    s.expiring3dCycleResetText = w.expiring3dCycleResetText ?: @"";
    s.lastSyncAt = w.lastSyncAt;
    s.streakTotal = 7;
    s.streakCount = MAX(0, MIN(7, (NSInteger)w.streakDays));
    s.planLine = DeskWorkbuddyPlanLine(w);
    NSString *amount = w.todayCredit >= 0 ? [NSString stringWithFormat:@"+%@",
                                            DeskCreditsFormatPoints(w.todayCredit)]
        : (w.dailyCredit >= 0 ? [NSString stringWithFormat:@"+%@",
                                 DeskCreditsFormatPoints(w.dailyCredit)] : @"");
    NSString *next = w.dailyCredit >= 0
        ? [NSString stringWithFormat:@"明日 +%@", DeskCreditsFormatPoints(w.dailyCredit)] : @"明日 —";
    if (!w.hasToken) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"未登录 · 点此登录";
        s.footerText = @"浏览器登录一次";
    } else if (w.tokenExpired) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"登录过期 · 点此重新登录";
        s.footerText = @"令牌已到期";
    } else if (w.authorizing && !w.claiming) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"等待浏览器登录…";
        s.footerText = @"最多等 10 分钟";
    } else if (w.claiming) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"签到中…";
        s.footerText = @"正在领取";
    } else if (w.claimFailed) {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"签到失败 · 点此重试";
        s.footerText = @"稍后自动重试";
    } else if (w.checkedIn) {
        s.kind = DeskCreditsSlotKindSigned;
        s.statusText = [NSString stringWithFormat:@"已签 %@", amount];
        s.footerText = [NSString stringWithFormat:@"连签 %.0f 天 · %@", w.streakDays, next];
    } else if (w.hasStatus && w.activityEnabled) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = [NSString stringWithFormat:@"待签 %@", amount];
        s.footerText = [NSString stringWithFormat:@"连签 %.0f 天 · %@", w.streakDays, next];
    } else if (w.hasStatus && !w.activityEnabled) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"无签到活动";
        s.footerText = @"当前账号未开放";
    } else if (w.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
        s.footerText = @"等待刷新";
    } else {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"—";
        s.footerText = @"等待首次同步";
    }
    if (w.lastError.length && !w.claiming) s.hint = w.lastError;
    return s;
}

static DeskCreditsSlot *QoderPlaceholder(void) {
    DeskCreditsSlot *s = PlaceholderSlot(
        DeskCreditsPlatformQoder, @"Qoder", @"Credits",
        @"PT 令牌 · 活动领取", @"活动领取 · 每日 10:00", @"待设置 PT",
        DeskCreditsVisualClaim,
        @"设置 PT 令牌…", @"国内版无需设备 · 每天 10:00 刷新",
        @[@"立即领取", @"刷新额度", @"设置 PT 令牌…", @"打开 Qoder 用量页"]);
    s.claimCount = -1;
    s.deviceReady = NO;
    return s;
}

// Qoder 槽：余额 + 活动牌（本窗口有几项活动、点 = PT 是否可用）。
static DeskCreditsSlot *QoderSlotFromSnapshot(DeskQoderSnapshot *q) {
    DeskCreditsSlot *s = QoderPlaceholder();
    s.connected = q.hasToken && !q.tokenInvalid;
    s.balance = q.balance;
    s.lastSyncAt = q.lastSyncAt;
    s.claimCount = q.campaignCount;
    s.deviceReady = s.connected;
    s.planLine = [NSString stringWithFormat:@"Qoder CN · %@ · PT",
                  DeskQoderPlanName(q.planTier)];
    NSString *amount = q.todayAmount >= 0
        ? [NSString stringWithFormat:@"+%@", DeskCreditsFormatPoints(q.todayAmount)]
        : @"";
    if (!q.hasToken) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"未设置 PT · 点此设置";
        s.footerText = @"菜单 › Qoder › 设置 PT 令牌…";
    } else if (q.tokenInvalid || q.phase == DeskQoderPhaseNeedsAuth) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"PT 失效 · 点此更换";
        s.footerText = @"重新生成个人令牌";
    } else if (q.claiming) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"领取中…";
        s.footerText = @"正在调用官方接口";
    } else if (q.claimFailed) {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"领取失败 · 点此重试";
        s.footerText = @"稍后自动重试";
    } else if (q.claimed) {
        s.kind = DeskCreditsSlotKindClaimed;
        s.statusText = [NSString stringWithFormat:@"已领 %@", amount];
        s.footerText = [NSString stringWithFormat:@"已领 · %@",
                        DeskQoderRefreshText(q.windowEnd, [NSDate date].timeIntervalSince1970)];
    } else if (q.claimable) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = [NSString stringWithFormat:@"待领 %@", amount];
        s.footerText = @"每日 10:00 刷新";
    } else if (q.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
        s.footerText = @"等待刷新";
    } else if (q.hasStatus) {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"无活动";
        s.footerText = @"活动未下发";
    } else {
        s.kind = DeskCreditsSlotKindPending;
        s.statusText = @"—";
        s.footerText = @"等待首次同步";
    }
    if (q.lastError.length && !q.claiming) s.hint = q.lastError;
    return s;
}

static NSString *LongCatExpiryText(NSTimeInterval expiry, NSTimeInterval now) {
    if (expiry <= 0) return @"无可用资源包";
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    if ([DeskCreditsDayKey(expiry) isEqualToString:DeskCreditsDayKey(now)]) {
        formatter.dateFormat = @"HH:mm";
        return [NSString stringWithFormat:@"最近到期 今天 %@", [formatter stringFromDate:
                [NSDate dateWithTimeIntervalSince1970:expiry]]];
    }
    formatter.dateFormat = @"MM-dd";
    return [NSString stringWithFormat:@"最近到期 %@", [formatter stringFromDate:
            [NSDate dateWithTimeIntervalSince1970:expiry]]];
}

static DeskCreditsSlot *LongCatPlaceholder(void) {
    DeskCreditsSlot *s = [DeskCreditsSlot new];
    s.platform = DeskCreditsPlatformLongCat;
    s.name = @"LongCat";
    s.unit = @"TOKEN";
    s.connected = NO;
    s.kind = DeskCreditsSlotKindNeedsAuth;
    s.balance = -1;
    s.currentBalance = -1;
    s.queuedBalance = -1;
    s.planLine = @"API 平台 · 网页登录";
    s.statusText = @"未登录 · 点此登录";
    s.footerText = @"网页登录一次";
    s.visual = DeskCreditsVisualTokenPacks;
    s.authActionTitle = @"登录（浏览器）…";
    s.hint = @"只读 Token 资源包，不提供签到";
    s.actionTitles = @[@"登录（浏览器）…", @"刷新 Token 余量", @"打开 LongCat 用量页"];
    return s;
}

static DeskCreditsSlot *LongCatSlotFromSnapshot(DeskLongCatSnapshot *l) {
    DeskCreditsSlot *s = LongCatPlaceholder();
    s.connected = l.hasSession && l.phase != DeskLongCatPhaseNeedsAuth;
    s.balance = l.balance;
    s.currentBalance = l.currentBalance;
    s.queuedBalance = l.queuedBalance;
    s.packCount = l.packCount;
    s.nearestExpiryAt = l.nearestExpiryAt;
    s.expiring3dAmount = l.expiring3dAmount;
    s.expiring3dNearestAt = l.expiring3dNearestAt;
    s.expiring3dDetail = l.expiring3dDetail ?: @"";
    s.lastSyncAt = l.lastSyncAt;
    s.recordMax = l.currentBalance;
    s.planLine = l.hasSession
        ? [NSString stringWithFormat:@"API 平台 · %ld 个资源包", (long)l.packCount]
        : @"API 平台 · 网页登录";
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    s.footerText = LongCatExpiryText(l.nearestExpiryAt, now);
    s.authActionTitle = l.hasSession ? @"重新登录（浏览器）…" : @"登录（浏览器）…";
    s.actionTitles = @[s.authActionTitle, @"刷新 Token 余量", @"打开 LongCat 用量页"];

    if (!l.hasSession || l.phase == DeskLongCatPhaseNeedsAuth) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"未登录 · 点此登录";
        s.footerText = @"网页登录一次";
    } else if (l.authorizing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"等待网页登录…";
        s.footerText = @"完成后自动读取额度";
    } else if (l.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
        s.footerText = @"正在读取 Token 余量";
    } else if (l.phase == DeskLongCatPhaseError) {
        if (l.stale && l.balance >= 0) {
            s.kind = DeskCreditsSlotKindStale;
            s.statusText = @"旧数据 · 同步失败";
        } else {
            s.kind = DeskCreditsSlotKindError;
            s.statusText = @"同步失败 · 点此重试";
        }
    } else if (l.balance >= 0) {
        if (l.nearestExpiryAt > now && l.nearestExpiryAt - now <= 24 * 3600) {
            s.kind = DeskCreditsSlotKindWarning;
            s.statusText = @"今日到期";
        } else if (l.balance < 100000) {
            s.kind = DeskCreditsSlotKindWarning;
            s.statusText = @"额度较低";
        } else {
            s.kind = DeskCreditsSlotKindReady;
            s.statusText = @"全部可用";
        }
        // 72h 到期金额统一在状态行右侧显示；底栏保留「当前包 / 待用包」，不再重复写 72h。
        // footerExpiryAmount 字段保留（历史数据兼容），但这里不再赋值，底栏不会画琥珀段。
    } else {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"同步失败 · 点此重试";
    }
    if (l.lastError.length) s.hint = l.lastError;
    return s;
}

// —— 豆包工作（第 6 槽，只读额度）——
// API 未抓包：无会话时保持 Unconnected 占位，卡面画「待接入」，不造假数据。
static DeskCreditsSlot *DoubaoPlaceholder(void) {
    DeskCreditsSlot *s = [DeskCreditsSlot new];
    s.platform = DeskCreditsPlatformDoubao;
    s.name = @"豆包工作";
    s.unit = @"额度";
    s.connected = NO;
    // 与 LongCat 未登录同款 NeedsAuth 正常态：深色卡面 / 大数字「—」/ 记录尺 rail。
    // 不用 Unconnected——那个占位态会画成浅灰卡，和其他签到子卡风格不一致。
    s.kind = DeskCreditsSlotKindNeedsAuth;
    s.balance = -1;
    s.planLine = @"浏览器登录 · 只读额度";
    s.statusText = @"未登录 · 点此登录";
    s.footerText = @"只读 5H / 7D 额度";
    s.visual = DeskCreditsVisualCycle;
    s.authActionTitle = @"登录（浏览器）…";
    s.hint = @"豆包工作额度接口尚未接入；登录后只读，不签到";
    s.actionTitles = @[@"登录（浏览器）…", @"刷新额度", @"打开豆包网页版"];
    return s;
}

static DeskCreditsSlot *DoubaoSlotFromSnapshot(DeskDoubaoSnapshot *d) {
    DeskCreditsSlot *s = DoubaoPlaceholder();
    if (!d || !d.hasSession) return s;
    s.connected = d.phase != DeskDoubaoPhaseNeedsAuth;
    s.balance = d.balance;
    s.planLine = d.planLine.length ? d.planLine : @"免费版 · 浏览器登录";
    s.lastSyncAt = d.lastSyncAt;
    // 5H / 7D 已用% 直接映射既有双段条字段；两段都可用时才上屏。
    s.hasQuota = d.quotaIntervalUsedPercent >= 0 && d.quotaWeeklyUsedPercent >= 0;
    s.quotaIntervalUsedPercent = d.quotaIntervalUsedPercent;
    s.quotaIntervalEndAt = d.quotaIntervalEndAt;
    s.quotaWeeklyUsedPercent = d.quotaWeeklyUsedPercent;
    s.quotaWeeklyEndAt = d.quotaWeeklyEndAt;
    s.quotaIntervalUnlimited = NO;
    s.quotaWeeklyUnlimited = NO;
    s.streakCount = d.streakCount;
    s.streakTotal = 7;
    // 连签点：0..6 表示本轮已签天数；<0 时留空轨。
    NSMutableArray *cycle = [NSMutableArray arrayWithCapacity:7];
    for (NSInteger i = 0; i < 7; i++) [cycle addObject:@(i < d.streakCount ? 2 : 0)];
    s.cycleStates = cycle;
    if (d.streakCount >= 0 && d.streakCount < 7) {
        NSMutableArray *states = [cycle mutableCopy];
        states[d.streakCount] = @(3);   // 今天待签
        s.cycleStates = states;
    }

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    // 额度接口尚未接入是明确的占位状态，不能显示成「同步失败」：
    // 登录成功后保持已登录只读卡，等真实接口到位再替换这段判断。
    BOOL apiPending = d.phase == DeskDoubaoPhaseError &&
        [d.lastError rangeOfString:@"接口尚未接入"].location != NSNotFound;
    if (d.authorizing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"等待登录…";
    } else if (d.refreshing) {
        s.kind = DeskCreditsSlotKindWorking;
        s.statusText = @"同步中…";
    } else if (d.phase == DeskDoubaoPhaseNeedsAuth) {
        s.kind = DeskCreditsSlotKindNeedsAuth;
        s.statusText = @"登录已过期 · 点此重登";
    } else if (apiPending || d.balance < 0) {
        s.kind = DeskCreditsSlotKindReady;
        s.statusText = apiPending ? @"等待额度同步" : @"只读额度";
    } else if (d.phase == DeskDoubaoPhaseError) {
        s.kind = d.stale && d.balance >= 0 ? DeskCreditsSlotKindStale : DeskCreditsSlotKindError;
        s.statusText = d.stale ? @"旧数据 · 同步失败" : @"同步失败 · 点此重试";
    } else if (d.balance >= 0) {
        // 未签提醒（纯绘制、零能耗）：今天没签 → 琥珀 Pending + 「签到」胶囊，
        // 把「今天没签到」直接写在卡面上；已签则回到原来的只读额度态，语义不变。
        // 网页版 quota/summary 不含签到字段，判据走 DeskDoubaoIsCheckedInToday
        // （接口直给 > 手动标记 > 活动赠送额度日内增长），不再依赖 todayBonus>0。
        if (!DeskDoubaoIsCheckedInToday(d, now)) {
            s.kind = DeskCreditsSlotKindPending;
            s.statusText = d.todayBonus > 0
                ? [NSString stringWithFormat:@"今日未签 +%ld", (long)d.todayBonus]
                : @"今日未签 · 去签到";
        } else {
            s.kind = DeskCreditsSlotKindReady;
            s.statusText = @"只读额度";
        }
    } else {
        s.kind = DeskCreditsSlotKindError;
        s.statusText = @"同步失败 · 点此重试";
    }
    NSString *streak = d.streakCount >= 0
        ? [NSString stringWithFormat:@"连签 %ld 天", (long)d.streakCount] : @"只读额度";
    // 未签时底栏点明提醒存在；已签沿用原连签 / 周一 ×2 文案，一字不改。
    BOOL showRemindFooter = (s.kind == DeskCreditsSlotKindPending);
    s.footerText = showRemindFooter
        ? @"今日未签 · 3 档提醒"
        : (d.mondayDouble ? [streak stringByAppendingString:@" · 周一 ×2"] : streak);
    s.authActionTitle = @"重新登录（浏览器）…";
    s.actionTitles = @[@"重新登录（浏览器）…", @"刷新额度", @"打开豆包网页版"];
    (void)now;
    if (d.lastError.length) s.hint = d.lastError;
    return s;
}

static void RecomputeCenterCounts(DeskCreditsCenterSnapshot *c) {
    NSInteger connected = 0, done = 0, pending = 0, errors = 0;
    NSTimeInterval oldest = 0;
    for (DeskCreditsSlot *s in c.slots) {
        if (s.connected) connected++;
        switch (s.kind) {
            case DeskCreditsSlotKindSigned:
            case DeskCreditsSlotKindClaimed:
                done++;
                break;
            case DeskCreditsSlotKindPending:
                pending++;
                break;
            case DeskCreditsSlotKindNeedsAuth:
            case DeskCreditsSlotKindError:
            case DeskCreditsSlotKindStale:
                errors++;
                break;
            default:
                break;
        }
        if (s.connected && s.lastSyncAt > 0 && (oldest == 0 || s.lastSyncAt < oldest)) {
            oldest = s.lastSyncAt;
        }
    }
    c.connectedCount = connected;
    c.doneCount = done;
    c.pendingCount = pending;
    c.errorCount = errors;
    c.oldestSyncAt = oldest;
}

@implementation DeskCreditsCenterSnapshot

+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m {
    return [self centerWithMiniMax:m trae:nil qoder:nil workbuddy:nil];
}

+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(DeskTraeSnapshot *)t
                            qoder:(DeskQoderSnapshot *)q
                        workbuddy:(DeskWorkbuddySnapshot *)w {
    return [self centerWithMiniMax:m trae:t qoder:q workbuddy:w longcat:nil];
}

+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(DeskTraeSnapshot *)t
                            qoder:(DeskQoderSnapshot *)q
                        workbuddy:(DeskWorkbuddySnapshot *)w
                          longcat:(DeskLongCatSnapshot *)l {
    return [self centerWithMiniMax:m trae:t qoder:q workbuddy:w longcat:l doubao:nil];
}

+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(DeskTraeSnapshot *)t
                            qoder:(DeskQoderSnapshot *)q
                        workbuddy:(DeskWorkbuddySnapshot *)w
                          longcat:(DeskLongCatSnapshot *)l
                           doubao:(DeskDoubaoSnapshot *)d {
    DeskCreditsSnapshot *snap = m ?: [DeskCreditsSnapshot new];
    DeskCreditsCenterSnapshot *c = [DeskCreditsCenterSnapshot new];
    c.minimax = snap;
    c.trae = t;
    c.qoder = q;
    c.workbuddy = w;
    c.longcat = l;
    c.doubao = d;
    DeskCreditsSlot *traeSlot = t ? TraeSlotFromSnapshot(t) : TraePlaceholder();
    DeskCreditsSlot *qoderSlot = q ? QoderSlotFromSnapshot(q) : QoderPlaceholder();
    DeskCreditsSlot *wbSlot = w ? WorkbuddySlotFromSnapshot(w) : WorkBuddyPlaceholder();
    DeskCreditsSlot *longCatSlot = l ? LongCatSlotFromSnapshot(l) : LongCatPlaceholder();
    DeskCreditsSlot *doubaoSlot = d ? DoubaoSlotFromSnapshot(d) : DoubaoPlaceholder();
    c.slots = @[traeSlot, wbSlot, qoderSlot, MiniMaxSlotFromSnapshot(snap), longCatSlot, doubaoSlot];
    RecomputeCenterCounts(c);
    return c;
}

+ (instancetype)previewFullCenterWithMiniMax:(DeskCreditsSnapshot *)m {
    DeskCreditsCenterSnapshot *c = [self centerWithMiniMax:m];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSArray<NSNumber *> *(^rail)(NSInteger, NSInteger) = ^NSArray<NSNumber *> *(NSInteger coverage, NSInteger peak) {
        NSInteger window = kDeskCreditsRecordWindowDays;
        NSMutableArray<NSNumber *> *r = [NSMutableArray arrayWithCapacity:window];
        NSInteger start = MAX(0, window - coverage);
        for (NSInteger i = 0; i < window; i++) {
            NSInteger flags = DeskCreditsRecordRailMissing;
            if (i >= start) flags |= DeskCreditsRecordRailSampled;
            if (i == peak) flags |= DeskCreditsRecordRailPeak;
            if (i == window - 1) flags |= DeskCreditsRecordRailToday;
            [r addObject:@(flags)];
        }
        return r;
    };

    DeskCreditsSlot *mm = [c slotForPlatform:DeskCreditsPlatformMiniMax];
    mm.recordMax = 16200;
    mm.recordPeakDayKey = DeskCreditsDayKey(now - 15 * 86400);
    mm.recordCoverageDays = 30;
    mm.recordNewHigh = NO;
    mm.recordRail = rail(30, 14);
    mm.lastCheckInDayKey = DeskCreditsDayKey(now);
    mm.lastCheckInAmount = 1000;

    DeskCreditsSlot *trae = [TraePlaceholder() copy];
    trae.connected = YES;
    trae.kind = DeskCreditsSlotKindPending;
    trae.balance = 3240;
    trae.planLine = @"PRO · 自动续期";
    trae.statusText = @"待签 +100";
    trae.footerText = @"登录态 22 天";
    trae.loginDays = 22;
    trae.loginTotalDays = 30;
    trae.loginWarn = NO;
    trae.lastSyncAt = now - 180;
    trae.recordMax = 3420;
    trae.recordPeakDayKey = DeskCreditsDayKey(now - 12 * 86400);
    trae.recordCoverageDays = 20;
    trae.recordNewHigh = NO;
    trae.recordRail = rail(20, 17);
    trae.lastCheckInDayKey = DeskCreditsDayKey(now - 86400);
    trae.lastCheckInAmount = 100;

    DeskCreditsSlot *wb = [WorkBuddyPlaceholder() copy];
    wb.connected = YES;
    wb.kind = DeskCreditsSlotKindSigned;
    wb.balance = 860;
    wb.planLine = @"国内版 · 浏览器登录";
    wb.statusText = @"已签 +100";
    wb.footerText = @"连签 3 天 · 明日 +100";
    wb.streakCount = 3;
    wb.streakTotal = 7;
    wb.lastSyncAt = now - 300;
    wb.recordMax = 1900;
    wb.recordPeakDayKey = DeskCreditsDayKey(now - 16 * 86400);
    wb.recordCoverageDays = 30;
    wb.recordNewHigh = NO;
    wb.recordRail = rail(30, 13);
    wb.lastCheckInDayKey = DeskCreditsDayKey(now);
    wb.lastCheckInAmount = 100;

    DeskCreditsSlot *qoder = [QoderPlaceholder() copy];
    qoder.connected = YES;
    qoder.kind = DeskCreditsSlotKindClaimed;
    qoder.balance = 1200;
    qoder.planLine = @"Qoder CN · 个人标准版 · PT";
    qoder.statusText = @"已领 +100";
    qoder.footerText = @"已领 · 明日 10:00 刷新";
    qoder.claimCount = 1;
    qoder.deviceReady = YES;
    qoder.lastSyncAt = now - 240;
    qoder.recordMax = 1200;
    qoder.recordPeakDayKey = DeskCreditsDayKey(now);
    qoder.recordCoverageDays = 30;
    qoder.recordNewHigh = YES;
    qoder.recordRail = rail(30, 29);
    qoder.lastCheckInDayKey = DeskCreditsDayKey(now);
    qoder.lastCheckInAmount = 100;

    DeskLongCatSnapshot *longCat = [DeskLongCatSnapshot new];
    longCat.phase = DeskLongCatPhaseReady;
    longCat.hasSession = YES;
    longCat.balance = 5081631;
    longCat.currentBalance = 81631;
    longCat.queuedBalance = 5000000;
    longCat.packCount = 2;
    longCat.nearestExpiryAt = now + 5 * 86400 + 9 * 3600;
    longCat.lastSyncAt = now - 180;
    DeskCreditsSlot *lc = LongCatSlotFromSnapshot(longCat);

    // 豆包工作示例（仅设计预览/校验用，非真实数据）。
    DeskDoubaoSnapshot *doubao = [DeskDoubaoSnapshot new];
    doubao.phase = DeskDoubaoPhaseReady;
    doubao.hasSession = YES;
    doubao.balance = 8800;
    doubao.planLine = @"免费版 · 浏览器登录";
    doubao.quotaIntervalUsedPercent = 62;
    doubao.quotaIntervalEndAt = now + 2 * 3600 + 41 * 60;
    doubao.quotaWeeklyUsedPercent = 88;
    doubao.quotaWeeklyEndAt = now + 3.2 * 86400;
    doubao.streakCount = 5;
    doubao.todayBonus = 200;
    doubao.checkedInToday = YES;
    doubao.lastSyncAt = now - 120;
    DeskCreditsSlot *db = DoubaoSlotFromSnapshot(doubao);

    c.doubao = doubao;
    c.slots = @[trae, wb, qoder, mm, lc, db];
    RecomputeCenterCounts(c);
    return c;
}

- (DeskCreditsSlot *)slotForPlatform:(DeskCreditsPlatform)p {
    for (DeskCreditsSlot *s in _slots) {
        if (s.platform == p) return s;
    }
    return _slots.firstObject;
}

@end

// —— 解析 ——

DeskCreditsSnapshot *DeskCreditsSnapshotByApplyingStatus(DeskCreditsSnapshot *base,
                                                         NSDictionary *json,
                                                         NSError **err) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"签到状态不是 JSON 对象");
        return nil;
    }
    if (!CheckBaseResp(json, err)) return nil;
    id data = json[@"data"];
    if (![data isKindOfClass:[NSDictionary class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"签到状态缺少 data");
        return nil;
    }
    id raw = ((NSDictionary *)data)[@"days"];
    if (![raw isKindOfClass:[NSArray class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"签到状态缺少 days");
        return nil;
    }
    NSMutableArray<DeskCreditsDay *> *days = [NSMutableArray array];
    for (id item in (NSArray *)raw) {
        if ([item isKindOfClass:[NSDictionary class]]) {
            [days addObject:[[DeskCreditsDay alloc] initWithDictionary:item]];
        }
    }
    [days sortUsingComparator:^NSComparisonResult(DeskCreditsDay *a, DeskCreditsDay *b) {
        if (a.dayNo < b.dayNo) return NSOrderedAscending;
        if (a.dayNo > b.dayNo) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    DeskCreditsSnapshot *s = base ? [base copy] : [DeskCreditsSnapshot new];
    s.days = days;
    s.hasStatus = YES;
    s.dayKey = DeskCreditsDayKey(now);
    s.lastSyncAt = now;
    s.stale = NO;
    s.lastError = nil;
    DeskCreditsDay *today = nil;
    for (DeskCreditsDay *d in days) {
        if (d.isToday) { today = d; break; }
    }
    s.hasToday = today != nil;
    s.todayDayNo = today ? today.dayNo : 0;
    s.todayChecked = today ? today.claimed : NO;
    s.todayPoints = today ? today.total : -1;
    if (s.todayChecked) s.claimFailed = NO;
    s.phase = s.todayChecked ? DeskCreditsPhaseCheckedIn
                             : (s.hasToday ? DeskCreditsPhaseIdle : DeskCreditsPhaseUnknown);
    s.needsAuth = NO;
    return s;
}

BOOL DeskCreditsApplyMembership(DeskCreditsSnapshot *s, NSDictionary *json, NSError **err) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"余额不是 JSON 对象");
        return NO;
    }
    if (!CheckBaseResp(json, err)) return NO;
    id summary = json[@"op_credit_summary"];
    double total = -1, free = -1, purchased = -1;
    if ([summary isKindOfClass:[NSDictionary class]]) {
        NSDictionary *sum = summary;
        total = NumberOr(sum[@"total_remaining_amount"], -1);
        free = NumberOr(sum[@"free_remaining_amount"], -1);
        purchased = NumberOr(sum[@"purchased_remaining_amount"], -1);
    }
    if (total < 0) total = NumberOr(json[@"total_remains_credit"], -1);
    if (total < 0) {
        if (err) *err = CreditsError(DeskCreditsErrorMissing, @"余额字段缺失");
        return NO;
    }
    s.balance = total;
    s.freeBalance = free;
    s.purchasedBalance = purchased;
    id plan = json[@"plan_name"];
    if (![plan isKindOfClass:[NSString class]] || [plan length] == 0) plan = json[@"token_plan_tier"];
    s.planTier = [plan isKindOfClass:[NSString class]] && [plan length] ? plan : nil;
    return YES;
}

// 明细只在余额同步（6h）时格式化一次，不在每帧路径上建 formatter。
static NSString *MiniMaxCreditExpiryText(NSTimeInterval t) {
    NSDateFormatter *df = [NSDateFormatter new];
    df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    df.dateFormat = @"MM-dd HH:mm";
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
}

// 只取「仍在窗口内且仍有剩余」的笔：接口默认含过期包，且部分包已被消耗。
// 没有到期包时写 0（不是 -1）——0 在槽模型里就是「无告警」，和 WorkBuddy 口径一致。
BOOL DeskCreditsApplyCreditDetails(DeskCreditsSnapshot *s, NSDictionary *json,
                                   NSTimeInterval now, NSError **err) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"积分明细不是 JSON 对象");
        return NO;
    }
    if (!CheckBaseResp(json, err)) return NO;
    id raw = json[@"details"];
    if (![raw isKindOfClass:[NSArray class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"积分明细缺少 details");
        return NO;
    }
    NSMutableArray<NSDictionary *> *hits = [NSMutableArray array];
    double total = 0;
    NSTimeInterval nearest = 0;
    for (id item in (NSArray *)raw) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = item;
        double remaining = NumberOr(d[@"remaining_amount"], 0);
        if (!(remaining > 0)) continue;
        NSTimeInterval expiry = NumberOr(d[@"expire_at_ms"], 0) / 1000.0;
        if (!DeskCreditsInExpiringWindow(expiry, now)) continue;
        total += remaining;
        if (nearest == 0 || expiry < nearest) nearest = expiry;
        [hits addObject:@{@"expiry": @(expiry), @"remaining": @(remaining),
                          @"type": @(IntOr(d[@"credit_type"], 2))}];
    }
    [hits sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"expiry"] doubleValue] < [b[@"expiry"] doubleValue]
            ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    NSInteger shown = MIN((NSInteger)hits.count, (NSInteger)4);
    for (NSInteger i = 0; i < shown; i++) {
        NSDictionary *h = hits[(NSUInteger)i];
        NSString *kind = [h[@"type"] integerValue] == 1 ? @"购买" : @"签到";
        [lines addObject:[NSString stringWithFormat:@"%@ %@ · %@ 到期",
                          kind, DeskCreditsFormatPoints([h[@"remaining"] doubleValue]),
                          MiniMaxCreditExpiryText([h[@"expiry"] doubleValue])]];
    }
    if ((NSInteger)hits.count > shown) {
        [lines addObject:[NSString stringWithFormat:@"等 %ld 笔", (long)hits.count]];
    }
    s.expiring3dAmount = total;
    s.expiring3dNearestAt = nearest;
    s.expiring3dDetail = [lines componentsJoinedByString:@" · "];
    return YES;
}

// Token Plan 限额（GET /backend/account/token_plan/remains_percent）。
// 字段口径与 MiniMax Code 客户端自己的 queryPercent 一致：
//   used  ← current_interval_used_percent / current_weekly_used_percent（带 % 的字符串）
//   total ← current_*_total_percent
//   重置   ← end_time / weekly_end_time（ms 绝对时间戳，休眠后不失效）
//   不限量 ← *_status === 3
// 解析失败一律不动原值：调用方保留上一次的成功结果，槽不会因为一次网络抖动掉回免费/购买。
BOOL DeskCreditsApplyTokenPlanQuota(DeskCreditsSnapshot *s, NSDictionary *json, NSError **err) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"限额返回不是 JSON 对象");
        return NO;
    }
    if (!CheckBaseResp(json, err)) return NO;
    id raw = json[@"model_remains"];
    if (![raw isKindOfClass:[NSArray class]]) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"限额返回缺少 model_remains");
        return NO;
    }
    // 优先取 model_name == general；没有就退到第一项字典。多模型返回时不该拿错窗口。
    NSDictionary *pick = nil;
    for (id item in (NSArray *)raw) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *d = item;
        if (!pick) pick = d;
        id name = d[@"model_name"];
        if ([name isKindOfClass:[NSString class]] &&
            [(NSString *)name caseInsensitiveCompare:@"general"] == NSOrderedSame) {
            pick = d;
            break;
        }
    }
    if (!pick) {
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"限额返回的 model_remains 是空的");
        return NO;
    }
    s.hasQuota = YES;
    s.quotaIntervalUsedPercent = PercentOr(pick[@"current_interval_used_percent"], -1);
    s.quotaIntervalTotalPercent = PercentOr(pick[@"current_interval_total_percent"], -1);
    s.quotaIntervalEndAt = NumberOr(pick[@"end_time"], 0) / 1000.0;
    s.quotaIntervalUnlimited = IntOr(pick[@"current_interval_status"], 0) == 3;
    s.quotaWeeklyUsedPercent = PercentOr(pick[@"current_weekly_used_percent"], -1);
    s.quotaWeeklyTotalPercent = PercentOr(pick[@"current_weekly_total_percent"], -1);
    s.quotaWeeklyEndAt = NumberOr(pick[@"weekly_end_time"], 0) / 1000.0;
    s.quotaWeeklyUnlimited = IntOr(pick[@"current_weekly_status"], 0) == 3;
    return YES;
}

DeskCreditsClaimResult *DeskCreditsClaimResultFromResponse(NSDictionary *json, NSError **err) {
    DeskCreditsClaimResult *r = [DeskCreditsClaimResult new];
    if (![json isKindOfClass:[NSDictionary class]]) {
        r.outcome = DeskCreditsClaimOutcomeFailed;
        r.message = @"领取返回不是 JSON 对象";
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"%@", r.message);
        return r;
    }
    if (!CheckBaseResp(json, err)) {
        r.outcome = DeskCreditsClaimOutcomeFailed;
        r.message = err && *err ? (*err).localizedDescription : @"领取失败";
        return r;
    }
    id data = json[@"data"];
    if (![data isKindOfClass:[NSDictionary class]]) {
        r.outcome = DeskCreditsClaimOutcomeFailed;
        r.message = @"领取返回缺少 data";
        if (err) *err = CreditsError(DeskCreditsErrorJSON, @"%@", r.message);
        return r;
    }
    NSDictionary *d = data;
    r.points = NumberOr(d[@"points"], -1);
    r.dayNo = IntOr(d[@"day_no"], 0);
    NSInteger cr = IntOr(d[@"claim_result"], 0);
    if (cr == 2) {
        r.outcome = DeskCreditsClaimOutcomeAlready;
        r.message = @"今日已领取";
    } else if (cr == 1) {
        r.outcome = DeskCreditsClaimOutcomeClaimed;
        r.message = @"签到成功";
    } else if (r.points >= 0) {
        // 兼容没有 claim_result 的返回：有积分就按成功处理
        r.outcome = DeskCreditsClaimOutcomeClaimed;
        r.message = @"签到成功";
    } else {
        r.outcome = DeskCreditsClaimOutcomeFailed;
        r.message = @"领取返回里没有 claim_result";
        if (err) *err = CreditsError(DeskCreditsErrorAPI, @"%@", r.message);
    }
    return r;
}

// —— Provider ——

@interface DeskCreditsProvider () {
    dispatch_queue_t _queue;
    NSURLSession *_session;
    NSMutableDictionary *_auth;          // 只在本对象的队列里读写
    DeskCreditsSnapshot *_snapshot;      // 发布后只读；每次换新对象
    BOOL _loaded;
    NSTimeInterval _lastStatusAt;
    NSTimeInterval _lastStatusAttemptAt;
    NSTimeInterval _lastBalanceAt;
    NSTimeInterval _lastBalanceAttemptAt;
    NSTimeInterval _lastClaimAttemptAt;
    NSString *_lastClaimedDayKey;
    NSMutableDictionary *_pendingDevice;
    void (^_authCompletion)(BOOL, NSError *);
    BOOL _authorizing;
}
- (void)note:(NSString *)fmt, ... NS_FORMAT_FUNCTION(1, 2);
- (void)publish:(DeskCreditsSnapshot *)s;
- (BOOL)saveAuth:(NSDictionary *)auth;
- (BOOL)refreshToken:(NSError **)err;
- (BOOL)ensureToken:(NSError **)err;
- (NSDictionary *)JSONForRequest:(NSURLRequest *)req
                          status:(NSInteger *)outStatus
                           error:(NSError **)outErr;
- (NSDictionary *)formJSONForURL:(NSString *)url
                          fields:(NSDictionary<NSString *, NSString *> *)fields
                          status:(NSInteger *)outStatus
                           error:(NSError **)outErr;
- (NSDictionary *)authorizedJSONForURL:(NSString *)url
                                method:(NSString *)method
                                  body:(NSData *)body
                           contentType:(NSString *)contentType
                                 error:(NSError **)err;
- (BOOL)markNeedsAuth:(NSString *)why;
- (BOOL)refreshCreditDetailsOnQueue:(NSError **)err;
- (BOOL)refreshQuotaOnQueue:(NSError **)err;
- (BOOL)refreshBalanceOnQueue:(NSError **)err;
- (DeskCreditsClaimResult *)claimOnQueue:(NSError **)err;
- (BOOL)refreshStatusOnQueueWithBalance:(BOOL)withBalance error:(NSError **)err;
- (void)tickOnQueue;
- (void)finishAuthorization:(BOOL)ok error:(NSError *)err;
- (void)pollDeviceOnQueue;
- (BOOL)writeAuthFileForVerify:(NSDictionary *)auth;
@end

@implementation DeskCreditsProvider

- (instancetype)initWithDirectory:(NSString *)directory {
    if ((self = [super init])) {
        _directory = [directory copy];
        _queue = dispatch_queue_create("com.hujie.deskboard.credits", DISPATCH_QUEUE_SERIAL);
        _snapshot = [DeskCreditsSnapshot new];
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 20;
        cfg.timeoutIntervalForResource = 30;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        cfg.HTTPShouldSetCookies = NO;
        cfg.HTTPCookieStorage = nil;
        cfg.URLCache = nil;
        cfg.HTTPAdditionalHeaders = @{
            @"Accept": @"application/json",
            @"User-Agent": @"DeskBoard/0.1 (MiniMax Credits)",
        };
        _session = [NSURLSession sessionWithConfiguration:cfg];
    }
    return self;
}

- (void)dealloc {
    [_session invalidateAndCancel];
}

- (DeskCreditsSnapshot *)snapshot { return _snapshot; }
- (BOOL)authorized { return _snapshot.authorized; }
- (BOOL)needsAuth { return _snapshot.needsAuth; }

- (NSString *)authPath { return [_directory stringByAppendingPathComponent:@"auth.json"]; }
- (NSString *)statePath { return [_directory stringByAppendingPathComponent:@"state.json"]; }

- (void)note:(NSString *)fmt, ... {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (self.onLog) self.onLog(msg);
    else NSLog(@"[MiniMax 签到] %@", msg);
}

- (void)publish:(DeskCreditsSnapshot *)s {
    _snapshot = s;
    NSData *data = [NSJSONSerialization dataWithJSONObject:[s dictionaryRepresentation]
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:NULL];
    if (data) {
        [data writeToFile:[self statePath] options:NSDataWritingAtomic error:NULL];
        [[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0600}
                                         ofItemAtPath:[self statePath] error:NULL];
    }
    if (self.onChange) self.onChange(s);
}

- (BOOL)writeAuthFileForVerify:(NSDictionary *)auth {
    return WriteProtectedJSON(auth, [self authPath], NULL);
}

- (BOOL)load {
    @synchronized (self) {
        if (_loaded) return YES;
        _loaded = YES;
        NSFileManager *fm = [NSFileManager defaultManager];
        [fm createDirectoryAtPath:_directory
      withIntermediateDirectories:YES
                       attributes:@{NSFilePosixPermissions: @0700}
                            error:NULL];
        [fm setAttributes:@{NSFilePosixPermissions: @0700} ofItemAtPath:_directory error:NULL];

        NSData *authData = [NSData dataWithContentsOfFile:[self authPath]];
        if (authData) {
            id obj = [NSJSONSerialization JSONObjectWithData:authData options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                NSDictionary *d = obj;
                BOOL hasAT = [d[@"accessToken"] isKindOfClass:[NSString class]];
                BOOL hasRT = [d[@"refreshToken"] isKindOfClass:[NSString class]];
                if (hasAT || hasRT) _auth = [d mutableCopy];
            }
        }
        NSData *stateData = [NSData dataWithContentsOfFile:[self statePath]];
        if (stateData) {
            id obj = [NSJSONSerialization JSONObjectWithData:stateData options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                DeskCreditsSnapshot *s = [DeskCreditsSnapshot snapshotWithDictionary:obj];
                if (s) _snapshot = s;
            }
        }
        BOOL hasCred = _auth[@"accessToken"] != nil || _auth[@"refreshToken"] != nil;
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.authorized = hasCred;
        s.needsAuth = hasCred && BoolOr(_auth[@"needsAuth"], NO);
        s.authorizing = NO;
        s.refreshing = NO;
        s.claiming = NO;
        // 昨天的“今天”不能当今天显示；余额可以跨天保留，但标记为旧
        if (![s.dayKey isEqualToString:DeskCreditsDayKey([NSDate date].timeIntervalSince1970)]) {
            s.days = @[];
            s.hasStatus = NO;
            s.hasToday = NO;
            s.todayDayNo = 0;
            s.todayChecked = NO;
            s.todayPoints = -1;
            s.claimFailed = NO;
            s.phase = DeskCreditsPhaseUnknown;
            if (s.lastSyncAt > 0) s.stale = YES;
        }
        _snapshot = s;
        return YES;
    }
}

// —— HTTP ——

- (NSDictionary *)JSONForRequest:(NSURLRequest *)req
                          status:(NSInteger *)outStatus
                           error:(NSError **)outErr {
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    __block NSError *netErr = nil;
    __block NSInteger code = 0;
    NSURLSessionDataTask *task = [_session dataTaskWithRequest:req
                                             completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        data = d;
        netErr = e;
        if ([r isKindOfClass:[NSHTTPURLResponse class]]) {
            code = ((NSHTTPURLResponse *)r).statusCode;
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    long timedOut = dispatch_semaphore_wait(sem,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)));
    if (timedOut != 0) {
        [task cancel];
        if (outStatus) *outStatus = 0;
        if (outErr) *outErr = CreditsError(DeskCreditsErrorNetwork, @"网络超时");
        return nil;
    }
    if (outStatus) *outStatus = code;
    if (netErr) {
        if (outErr) {
            *outErr = CreditsError(DeskCreditsErrorNetwork, @"网络不可用（%@）",
                                   netErr.localizedDescription ?: @"未知原因");
        }
        return nil;
    }
    if (!data || data.length == 0) {
        if (code >= 200 && code < 300) return @{};
        if (outErr) *outErr = CreditsError(DeskCreditsErrorHTTP, @"服务器返回 HTTP %ld", (long)code);
        return nil;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if ([obj isKindOfClass:[NSDictionary class]]) return obj;
    if (outErr) {
        NSString *snippet = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
        snippet = [snippet stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
        if (snippet.length > 120) snippet = [[snippet substringToIndex:120] stringByAppendingString:@"…"];
        *outErr = CreditsError(DeskCreditsErrorJSON, @"接口返回不是 JSON（HTTP %ld）%@",
                               (long)code, snippet);
    }
    return nil;
}

- (NSDictionary *)formJSONForURL:(NSString *)url
                          fields:(NSDictionary<NSString *, NSString *> *)fields
                          status:(NSInteger *)outStatus
                           error:(NSError **)outErr {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 20;
    [req setValue:@"application/x-www-form-urlencoded" forHTTPHeaderField:@"Content-Type"];
    req.HTTPBody = [FormEncode(fields) dataUsingEncoding:NSUTF8StringEncoding];
    return [self JSONForRequest:req status:outStatus error:outErr];
}

- (BOOL)markNeedsAuth:(NSString *)why {
    NSMutableDictionary *a = _auth ? [_auth mutableCopy] : [NSMutableDictionary dictionary];
    a[@"needsAuth"] = @YES;
    [self saveAuth:a];
    DeskCreditsSnapshot *s = [_snapshot copy];
    s.authorized = YES;
    s.needsAuth = YES;
    s.authorizing = NO;
    s.refreshing = NO;
    s.claiming = NO;
    s.lastError = why;
    [self publish:s];
    [self note:@"需要重新授权：%@", why];
    return NO;
}

- (BOOL)saveAuth:(NSDictionary *)auth {
    NSError *e = nil;
    if (!WriteProtectedJSON(auth, [self authPath], &e)) {
        [self note:@"凭据落盘失败：%@", e.localizedDescription ?: @"未知原因"];
        return NO;
    }
    _auth = [auth mutableCopy];
    return YES;
}

- (BOOL)refreshToken:(NSError **)err {
    NSString *rt = _auth[@"refreshToken"];
    if (![rt isKindOfClass:[NSString class]] || rt.length == 0) {
        [self markNeedsAuth:@"凭据里没有 refresh token"];
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"登录已过期，请重新授权");
        return NO;
    }
    NSInteger code = 0;
    NSError *e = nil;
    NSDictionary *json = [self formJSONForURL:kTokenURL
        fields:@{
            @"grant_type": @"refresh_token",
            @"refresh_token": rt,
            @"client_id": kClientID,
            @"scope": kScope,
            @"audience": kAudience,
        }
        status:&code
        error:&e];
    id oauthErr = [json isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    BOOL authDead = (code == 400 || code == 401);
    if (authDead && ![oauthErr isEqual:@"slow_down"]) {
        [self markNeedsAuth:@"refresh token 已失效"];
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"登录已过期，请重新授权");
        return NO;
    }
    NSString *at = [json isKindOfClass:[NSDictionary class]] ? json[@"access_token"] : nil;
    if (![at isKindOfClass:[NSString class]] || at.length == 0) {
        if (err) *err = e ?: CreditsError(DeskCreditsErrorAuth, @"刷新登录态失败");
        [self note:@"刷新登录态失败：%@", e.localizedDescription ?: @"返回里没有 access_token"];
        return NO;
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableDictionary *a = _auth ? [_auth mutableCopy] : [NSMutableDictionary dictionary];
    a[@"accessToken"] = at;
    id newRT = json[@"refresh_token"];
    if ([newRT isKindOfClass:[NSString class]] && [newRT length]) a[@"refreshToken"] = newRT;
    double expiresIn = NumberOr(json[@"expires_in"], 3600);
    if (!(expiresIn > 0)) expiresIn = 3600;
    a[@"expiresAtMs"] = @((now + expiresIn) * 1000.0);
    id tt = json[@"token_type"];
    a[@"tokenType"] = [tt isKindOfClass:[NSString class]] ? tt : @"Bearer";
    a[@"generation"] = @(IntOr(a[@"generation"], 0) + 1);
    a[@"savedAt"] = @(now * 1000.0);
    a[@"needsAuth"] = @NO;
    if (![self saveAuth:a]) {
        if (err) *err = CreditsError(DeskCreditsErrorMissing, @"登录态无法落盘");
        return NO;
    }
    DeskCreditsSnapshot *s = [_snapshot copy];
    s.authorized = YES;
    s.needsAuth = NO;
    s.lastError = nil;
    [self publish:s];
    [self note:@"登录态已刷新（第 %@ 代）", a[@"generation"] ?: @"?"];
    return YES;
}

- (BOOL)ensureToken:(NSError **)err {
    if (_snapshot.needsAuth || BoolOr(_auth[@"needsAuth"], NO)) {
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"登录已过期，请重新授权");
        return NO;
    }
    NSString *token = _auth[@"accessToken"];
    if (![token isKindOfClass:[NSString class]] || token.length == 0) {
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"还没有授权");
        return NO;
    }
    double exp = NumberOr(_auth[@"expiresAtMs"], 0) / 1000.0;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (exp > 0 && exp - kTokenEarlyRefresh <= now) {
        return [self refreshToken:err];
    }
    return YES;
}

- (NSDictionary *)authorizedJSONForURL:(NSString *)url
                                method:(NSString *)method
                                  body:(NSData *)body
                           contentType:(NSString *)contentType
                                 error:(NSError **)err {
    for (int attempt = 0; attempt < 2; attempt++) {
        NSError *te = nil;
        if (![self ensureToken:&te]) {
            if (err) *err = te;
            return nil;
        }
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
        req.HTTPMethod = method;
        req.timeoutInterval = 20;
        [req setValue:[@"Bearer " stringByAppendingString:_auth[@"accessToken"]]
            forHTTPHeaderField:@"Authorization"];
        if (body) {
            req.HTTPBody = body;
            if (contentType) [req setValue:contentType forHTTPHeaderField:@"Content-Type"];
        }
        NSInteger code = 0;
        NSError *e = nil;
        NSDictionary *json = [self JSONForRequest:req status:&code error:&e];
        if (code == 401 && attempt == 0) {
            NSError *re = nil;
            if ([self refreshToken:&re]) continue;
            if (err) *err = re;
            return nil;
        }
        if (json) return json;
        if (err) *err = e ?: CreditsError(DeskCreditsErrorHTTP, @"服务器返回 HTTP %ld", (long)code);
        return nil;
    }
    if (err) *err = CreditsError(DeskCreditsErrorAuth, @"登录已过期，请重新授权");
    return nil;
}

// —— 业务请求 ——

// 逐笔积分明细：只聚合 72h 到期，失败时不覆盖上一次的成功结果。
// 明细接口与余额接口同域、同一套 OAuth，分页上限 5 页防止异常 total_count 卡住队列。
- (BOOL)refreshCreditDetailsOnQueue:(NSError **)err {
    NSMutableArray<NSDictionary *> *all = [NSMutableArray array];
    NSInteger expected = 0;
    for (NSInteger page = 1; page <= 5; page++) {
        NSString *url = [NSString stringWithFormat:
                         @"%@?page_number=%ld&page_size=100&include_expired=false",
                         kCreditDetailsURL, (long)page];
        NSError *e = nil;
        NSDictionary *json = [self authorizedJSONForURL:url
                                                 method:@"GET"
                                                   body:nil
                                            contentType:nil
                                                  error:&e];
        if (!json) {
            if (err) *err = e;
            return NO;
        }
        id items = json[@"details"];
        if (![items isKindOfClass:[NSArray class]]) {
            if (err) *err = CreditsError(DeskCreditsErrorJSON, @"积分明细缺少 details");
            return NO;
        }
        [all addObjectsFromArray:(NSArray *)items];
        expected = IntOr(json[@"total_count"], 0);
        if (((NSArray *)items).count == 0 || (NSInteger)all.count >= expected) break;
    }
    NSDictionary *merged = @{@"base_resp": @{@"status_code": @0}, @"details": all};
    DeskCreditsSnapshot *s = [_snapshot copy];
    NSError *pe = nil;
    if (!DeskCreditsApplyCreditDetails(s, merged, [NSDate date].timeIntervalSince1970, &pe)) {
        if (err) *err = pe;
        return NO;
    }
    _snapshot = s;
    return YES;
}

- (BOOL)refreshBalanceOnQueue:(NSError **)err {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _lastBalanceAttemptAt = now;
    NSDictionary *json = [self authorizedJSONForURL:kMembershipURL
                                             method:@"POST"
                                               body:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]
                                        contentType:@"application/json"
                                              error:err];
    if (!json) return NO;
    DeskCreditsSnapshot *s = [_snapshot copy];
    NSError *pe = nil;
    if (!DeskCreditsApplyMembership(s, json, &pe)) {
        if (err) *err = pe;
        return NO;
    }
    s.lastError = nil;
    s.stale = NO;
    _snapshot = s;
    _lastBalanceAt = now;
    // 明细是附加信息：失败只保留上次的到期值，绝不把余额同步判成失败。
    NSError *de = nil;
    if (![self refreshCreditDetailsOnQueue:&de]) {
        [self note:@"积分明细同步失败：%@", de.localizedDescription ?: @"未知错误"];
    }
    // 限额同样是附加信息：失败只保留上次的值，不影响余额/签到的成功判定。
    NSError *qe = nil;
    if (![self refreshQuotaOnQueue:&qe]) {
        [self note:@"Token Plan 限额同步失败：%@", qe.localizedDescription ?: @"未知错误"];
    }
    return YES;
}

// Token Plan 限额。**故意不走 authorizedJSONForURL:**——那条路径遇到 401 会 refreshToken，
// 失败还会 markNeedsAuth 把整个槽打成「登录过期」。限额在另一套 host 上，
// 它 401 不代表签到凭据坏了，绝不能让一次限额请求把签到功能带走。
// 这里只读当前 accessToken 发一次 GET，不碰 _auth / needsAuth / stale / lastError。
- (BOOL)refreshQuotaOnQueue:(NSError **)err {
    NSString *token = _auth[@"accessToken"];
    if (![token isKindOfClass:[NSString class]] || token.length == 0) {
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"还没有授权");
        return NO;
    }
    NSError *last = nil;
    for (size_t i = 0; i < sizeof(kQuotaHosts) / sizeof(kQuotaHosts[0]); i++) {
        NSString *url = [kQuotaHosts[i] stringByAppendingString:kQuotaPath];
        NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
        req.HTTPMethod = @"GET";
        req.timeoutInterval = 15;
        [req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
        NSInteger code = 0;
        NSError *e = nil;
        NSDictionary *json = [self JSONForRequest:req status:&code error:&e];
        if (!json) {
            last = e ?: CreditsError(DeskCreditsErrorHTTP, @"限额接口返回 HTTP %ld", (long)code);
            continue;   // 换下一个 host 再试
        }
        DeskCreditsSnapshot *s = [_snapshot copy];
        NSError *pe = nil;
        if (!DeskCreditsApplyTokenPlanQuota(s, json, &pe)) {
            last = pe;
            continue;
        }
        _snapshot = s;
        if (err) *err = nil;
        return YES;
    }
    if (err) *err = last ?: CreditsError(DeskCreditsErrorNetwork, @"限额接口不可用");
    return NO;
}

- (DeskCreditsClaimResult *)claimOnQueue:(NSError **)err {
    DeskCreditsClaimResult *result = [DeskCreditsClaimResult new];
    result.outcome = DeskCreditsClaimOutcomeFailed;
    result.points = -1;
    if (!_snapshot.authorized || _snapshot.needsAuth) {
        result.outcome = DeskCreditsClaimOutcomeNotAuthorized;
        result.message = _snapshot.needsAuth ? @"登录已过期" : @"尚未授权";
        if (err) *err = CreditsError(DeskCreditsErrorAuth, @"%@", result.message);
        return result;
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _lastClaimAttemptAt = now;
    DeskCreditsSnapshot *start = [_snapshot copy];
    start.claiming = YES;
    start.claimFailed = NO;
    start.lastError = nil;
    [self publish:start];

    NSError *e = nil;
    NSDictionary *statusJSON = [self authorizedJSONForURL:kStatusURL
                                                   method:@"GET"
                                                     body:nil
                                              contentType:nil
                                                    error:&e];
    if (!statusJSON) {
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        if (!s.needsAuth) {
            s.claimFailed = YES;
            s.lastError = e.localizedDescription ?: @"查询签到状态失败";
            if (!s.hasStatus) s.phase = DeskCreditsPhaseError;
        }
        [self publish:s];
        if (err) *err = e;
        return result;
    }
    DeskCreditsSnapshot *st = DeskCreditsSnapshotByApplyingStatus(_snapshot, statusJSON, &e);
    if (!st) {
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        s.claimFailed = YES;
        s.lastError = e.localizedDescription ?: @"签到状态解析失败";
        [self publish:s];
        if (err) *err = e;
        return result;
    }
    _snapshot = st;
    _lastStatusAt = now;
    st.claiming = YES;
    [self publish:st];

    if (st.todayChecked) {
        result.outcome = DeskCreditsClaimOutcomeAlready;
        result.points = st.todayPoints;
        result.dayNo = st.todayDayNo;
        result.message = @"今日已签，无需重复领取";
        _lastClaimedDayKey = DeskCreditsDayKey(now);
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        s.claimFailed = NO;
        [self publish:s];
        NSError *be = nil;
        if ((_lastBalanceAt == 0 || now - _lastBalanceAt >= 300)
            && [self refreshBalanceOnQueue:&be]) {
            DeskCreditsSnapshot *b = [_snapshot copy];
            b.claiming = NO;
            b.stale = NO;
            b.lastError = nil;
            [self publish:b];
        }
        return result;
    }
    if (!st.hasToday) {
        result.outcome = DeskCreditsClaimOutcomeFailed;
        result.message = @"签到表里没有今天";
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        s.claimFailed = YES;
        s.lastError = result.message;
        [self publish:s];
        if (err) *err = CreditsError(DeskCreditsErrorAPI, @"%@", result.message);
        return result;
    }

    NSDictionary *claimJSON = [self authorizedJSONForURL:kClaimURL
                                                   method:@"POST"
                                                     body:nil
                                              contentType:nil
                                                    error:&e];
    if (!claimJSON) {
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        if (!s.needsAuth) {
            s.claimFailed = YES;
            s.lastError = e.localizedDescription ?: @"领取失败";
        }
        [self publish:s];
        if (err) *err = e;
        return result;
    }
    NSError *pe = nil;
    result = DeskCreditsClaimResultFromResponse(claimJSON, &pe);
    if (result.outcome == DeskCreditsClaimOutcomeClaimed
        || result.outcome == DeskCreditsClaimOutcomeAlready) {
        if (result.points < 0) result.points = st.todayPoints;
        if (result.dayNo <= 0) result.dayNo = st.todayDayNo;
        _lastClaimedDayKey = DeskCreditsDayKey(now);
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.todayChecked = YES;
        if (result.points >= 0) s.todayPoints = result.points;
        if (result.dayNo > 0) s.todayDayNo = result.dayNo;
        NSMutableArray<DeskCreditsDay *> *days = [NSMutableArray arrayWithCapacity:s.days.count];
        for (DeskCreditsDay *d in s.days) {
            DeskCreditsDay *c = [d copy];
            if (c.isToday) {
                c.status = 3;
                if (result.points >= 0) c.points = result.points;
                c.bonusPoints = 0;
            }
            [days addObject:c];
        }
        s.days = days;
        s.phase = DeskCreditsPhaseCheckedIn;
        s.claiming = NO;
        s.claimFailed = NO;
        s.lastError = nil;
        s.stale = NO;
        s.lastSyncAt = now;
        [self publish:s];
        [self note:@"签到%@：+%@（本轮第 %ld 天）",
              result.outcome == DeskCreditsClaimOutcomeClaimed ? @"成功" : @"今日已签",
              DeskCreditsFormatPoints(result.points), (long)result.dayNo];
        NSError *be = nil;
        if ([self refreshBalanceOnQueue:&be]) {
            DeskCreditsSnapshot *b = [_snapshot copy];
            b.claiming = NO;
            b.stale = NO;
            b.lastError = nil;
            [self publish:b];
        } else {
            DeskCreditsSnapshot *b = [_snapshot copy];
            b.claiming = NO;
            if (!b.needsAuth) {
                b.lastError = be.localizedDescription ?: @"余额刷新失败";
                b.stale = YES;
            }
            [self publish:b];
        }
    } else {
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.claiming = NO;
        s.claimFailed = YES;
        s.lastError = result.message ?: @"领取失败";
        [self publish:s];
        if (err) *err = pe ?: CreditsError(DeskCreditsErrorAPI, @"%@", s.lastError);
    }
    return result;
}

- (BOOL)refreshStatusOnQueueWithBalance:(BOOL)withBalance error:(NSError **)err {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _lastStatusAttemptAt = now;
    DeskCreditsSnapshot *busy = [_snapshot copy];
    busy.refreshing = YES;
    [self publish:busy];

    NSError *e = nil;
    NSDictionary *json = [self authorizedJSONForURL:kStatusURL
                                             method:@"GET"
                                               body:nil
                                            contentType:nil
                                              error:&e];
    if (!json) {
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.refreshing = NO;
        if (!s.needsAuth) {
            s.claiming = NO;
            s.lastError = e.localizedDescription ?: @"刷新失败";
            s.stale = YES;
            if (!s.hasStatus) s.phase = DeskCreditsPhaseError;
        }
        [self publish:s];
        if (err) *err = e;
        return NO;
    }
    NSError *pe = nil;
    DeskCreditsSnapshot *s = DeskCreditsSnapshotByApplyingStatus(_snapshot, json, &pe);
    if (!s) {
        DeskCreditsSnapshot *f = [_snapshot copy];
        f.refreshing = NO;
        f.lastError = pe.localizedDescription ?: @"签到状态解析失败";
        f.stale = YES;
        if (!f.hasStatus) f.phase = DeskCreditsPhaseError;
        [self publish:f];
        if (err) *err = pe;
        return NO;
    }
    s.refreshing = withBalance;
    _snapshot = s;
    _lastStatusAt = now;
    [self publish:s];

    if (withBalance) {
        NSError *be = nil;
        BOOL ok = [self refreshBalanceOnQueue:&be];
        DeskCreditsSnapshot *f = [_snapshot copy];
        f.refreshing = NO;
        if (ok) {
            f.stale = NO;
            f.lastError = nil;
        } else if (!f.needsAuth) {
            f.lastError = be.localizedDescription ?: @"余额刷新失败";
            f.stale = YES;
        }
        [self publish:f];
    } else {
        DeskCreditsSnapshot *f = [_snapshot copy];
        f.refreshing = NO;
        [self publish:f];
    }
    if (err) *err = nil;
    return YES;
}

// —— 调度 ——

- (void)tickOnQueue {
    if (_snapshot.authorizing || _snapshot.needsAuth || !_snapshot.authorized) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSString *todayKey = DeskCreditsDayKey(now);
    BOOL newDay = ![_snapshot.dayKey isEqualToString:todayKey];
    BOOL statusDue = newDay
        || (DeskCreditsRefreshDue(_lastStatusAt, now, DeskCreditsPlatformMiniMax)
            && (_lastStatusAttemptAt == 0 || now - _lastStatusAttemptAt >= kStatusRetryInterval));
    if (statusDue) {
        BOOL withBalance = DeskCreditsRefreshDue(_lastBalanceAt, now, DeskCreditsPlatformMiniMax);
        NSError *e = nil;
        [self refreshStatusOnQueueWithBalance:withBalance error:&e];
        if (e && e.code == DeskCreditsErrorAuth) return;
        now = [NSDate date].timeIntervalSince1970;
    }
    if (_snapshot.hasToday && !_snapshot.todayChecked
        && DeskCreditsAutoClaimWindowOpen(now)) {
        if (_lastClaimAttemptAt == 0 || now - _lastClaimAttemptAt >= kClaimRetryInterval) {
            NSError *e = nil;
            [self claimOnQueue:&e];
        }
        return;
    }
    BOOL balanceDue = (_snapshot.todayChecked
                       && DeskCreditsRefreshDue(_lastBalanceAt, now, DeskCreditsPlatformMiniMax)
                       && (_lastBalanceAttemptAt == 0
                           || now - _lastBalanceAttemptAt >= kBalanceRetryInterval));
    if (balanceDue) {
        DeskCreditsSnapshot *busy = [_snapshot copy];
        busy.refreshing = YES;
        [self publish:busy];
        NSError *e = nil;
        BOOL ok = [self refreshBalanceOnQueue:&e];
        DeskCreditsSnapshot *s = [_snapshot copy];
        s.refreshing = NO;
        if (!ok && !s.needsAuth) {
            s.lastError = e.localizedDescription ?: @"余额刷新失败";
            s.stale = YES;
        }
        [self publish:s];
    }
}

- (void)start {
    dispatch_async(_queue, ^{
        [self load];
        [self publish:self->_snapshot];
        if (self->_snapshot.authorized && !self->_snapshot.needsAuth) [self tickOnQueue];
    });
}

- (void)tick {
    dispatch_async(_queue, ^{
        [self load];
        [self tickOnQueue];
    });
}

- (void)refreshAsync {
    dispatch_async(_queue, ^{
        [self load];
        if (!self->_snapshot.authorized || self->_snapshot.needsAuth) return;
        NSError *e = nil;
        [self refreshStatusOnQueueWithBalance:YES error:&e];
    });
}

- (void)refreshBalanceAsync {
    dispatch_async(_queue, ^{
        [self load];
        if (!self->_snapshot.authorized || self->_snapshot.needsAuth) return;
        DeskCreditsSnapshot *busy = [self->_snapshot copy];
        busy.refreshing = YES;
        [self publish:busy];
        NSError *e = nil;
        BOOL ok = [self refreshBalanceOnQueue:&e];
        DeskCreditsSnapshot *s = [self->_snapshot copy];
        s.refreshing = NO;
        if (!ok && !s.needsAuth) {
            s.lastError = e.localizedDescription ?: @"余额刷新失败";
            s.stale = YES;
        }
        [self publish:s];
    });
}

- (void)claimAsync {
    dispatch_async(_queue, ^{
        [self load];
        if (!self->_snapshot.authorized || self->_snapshot.needsAuth) {
            [self note:@"尚未授权或登录已过期，无法签到"];
            return;
        }
        NSError *e = nil;
        [self claimOnQueue:&e];
        if (e) [self note:@"签到失败：%@", e.localizedDescription ?: @"未知原因"];
    });
}

// —— 设备码授权 ——

- (void)finishAuthorization:(BOOL)ok error:(NSError *)err {
    _authorizing = NO;
    _pendingDevice = nil;
    DeskCreditsSnapshot *s = [_snapshot copy];
    s.authorizing = NO;
    if (!ok && err) {
        s.lastError = err.localizedDescription;
        if (!s.authorized) s.phase = DeskCreditsPhaseUnknown;
    }
    [self publish:s];
    void (^done)(BOOL, NSError *) = _authCompletion;
    _authCompletion = nil;
    if (done) done(ok, err);
}

- (void)pollDeviceOnQueue {
    if (!_authorizing || !_pendingDevice) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    double expiresAt = [_pendingDevice[@"expiresAt"] doubleValue];
    if (expiresAt > 0 && now >= expiresAt) {
        NSError *e = CreditsError(DeskCreditsErrorAuth, @"授权已超时，请重新发起");
        [self finishAuthorization:NO error:e];
        return;
    }
    NSInteger code = 0;
    NSError *e = nil;
    NSDictionary *json = [self formJSONForURL:kTokenURL
        fields:@{
            @"grant_type": kDeviceGrant,
            @"device_code": _pendingDevice[@"deviceCode"] ?: @"",
            @"client_id": kClientID,
            @"code_verifier": _pendingDevice[@"verifier"] ?: @"",
        }
        status:&code
        error:&e];
    NSString *oauthErr = [json isKindOfClass:[NSDictionary class]] ? json[@"error"] : nil;
    if (code == 400 && ([oauthErr isEqual:@"authorization_pending"]
                        || [oauthErr isEqual:@"slow_down"])) {
        double interval = [_pendingDevice[@"interval"] doubleValue];
        if (!(interval >= 2)) interval = 3;
        if ([oauthErr isEqual:@"slow_down"]) {
            interval = MIN(interval + 5, 30);
            _pendingDevice[@"interval"] = @(interval);
        }
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)),
                       _queue, ^{ [weakSelf pollDeviceOnQueue]; });
        return;
    }
    if ([oauthErr isEqual:@"expired_token"]) {
        [self finishAuthorization:NO
                            error:CreditsError(DeskCreditsErrorAuth, @"授权已超时，请重新发起")];
        return;
    }
    if ([oauthErr isEqual:@"access_denied"]) {
        [self finishAuthorization:NO
                            error:CreditsError(DeskCreditsErrorAuth, @"授权被拒绝")];
        return;
    }
    NSString *at = [json isKindOfClass:[NSDictionary class]] ? json[@"access_token"] : nil;
    if (![at isKindOfClass:[NSString class]] || at.length == 0) {
        [self finishAuthorization:NO
                            error:e ?: CreditsError(DeskCreditsErrorAuth, @"授权失败")];
        return;
    }
    double expiresIn = NumberOr(json[@"expires_in"], 3600);
    if (!(expiresIn > 0)) expiresIn = 3600;
    id rt = json[@"refresh_token"];
    id tt = json[@"token_type"];
    NSMutableDictionary *auth = [@{
        @"schemaVersion": @1,
        @"accessToken": at,
        @"expiresAtMs": @((now + expiresIn) * 1000.0),
        @"tokenType": [tt isKindOfClass:[NSString class]] ? tt : @"Bearer",
        @"clientId": kClientID,
        @"scopes": @[kScope],
        @"audience": kAudience,
        @"loginEpoch": [NSUUID UUID].UUIDString,
        @"generation": @1,
        @"savedAt": @(now * 1000.0),
        @"needsAuth": @NO,
    } mutableCopy];
    if ([rt isKindOfClass:[NSString class]] && [rt length]) auth[@"refreshToken"] = rt;
    if (![self saveAuth:auth]) {
        [self finishAuthorization:NO
                            error:CreditsError(DeskCreditsErrorMissing, @"授权成功但凭据无法落盘")];
        return;
    }
    DeskCreditsSnapshot *s = [_snapshot copy];
    s.authorized = YES;
    s.needsAuth = NO;
    s.authorizing = NO;
    s.claimFailed = NO;
    s.lastError = nil;
    s.days = @[];
    s.hasStatus = NO;
    s.hasToday = NO;
    s.todayDayNo = 0;
    s.todayChecked = NO;
    s.todayPoints = -1;
    s.balance = -1;
    s.freeBalance = -1;
    s.purchasedBalance = -1;
    s.planTier = nil;
    s.lastSyncAt = 0;
    s.stale = NO;
    s.phase = DeskCreditsPhaseUnknown;
    s.dayKey = @"";
    _snapshot = s;
    _lastStatusAt = 0;
    _lastStatusAttemptAt = 0;
    _lastBalanceAt = 0;
    _lastBalanceAttemptAt = 0;
    _lastClaimAttemptAt = 0;
    _lastClaimedDayKey = nil;
    [self note:@"浏览器授权完成，凭据只存本机（不影响 MiniMax Code 桌面客户端）"];
    [self finishAuthorization:YES error:nil];
    [self tickOnQueue];
}

- (void)beginAuthorizationWithURLHandler:(void (^_Nullable)(NSString *url))urlHandler
                              completion:(void (^_Nullable)(BOOL ok, NSError *_Nullable err))completion {
    dispatch_async(_queue, ^{
        [self load];
        if (self->_authorizing) {
            if (completion) {
                completion(NO, CreditsError(DeskCreditsErrorAuth, @"正在等待浏览器授权"));
            }
            return;
        }
        self->_authorizing = YES;
        self->_authCompletion = [completion copy];
        DeskCreditsSnapshot *s = [self->_snapshot copy];
        s.authorizing = YES;
        s.lastError = nil;
        [self publish:s];

        NSString *verifier = DeskCreditsPKCEVerifier();
        NSInteger code = 0;
        NSError *e = nil;
        NSDictionary *json = [self formJSONForURL:kDeviceCodeURL
            fields:@{
                @"client_id": kClientID,
                @"scope": kScope,
                @"audience": kAudience,
                @"code_challenge": DeskCreditsPKCEChallenge(verifier),
                @"code_challenge_method": @"S256",
            }
            status:&code
            error:&e];
        NSString *url = [json isKindOfClass:[NSDictionary class]]
            ? json[@"verification_uri_complete"] : nil;
        NSString *deviceCode = [json isKindOfClass:[NSDictionary class]]
            ? json[@"device_code"] : nil;
        if (![url isKindOfClass:[NSString class]] || ![url hasPrefix:@"https://"]
            || ![deviceCode isKindOfClass:[NSString class]] || deviceCode.length == 0) {
            NSString *why = e.localizedDescription
                ?: [NSString stringWithFormat:@"设备码初始化失败（HTTP %ld）", (long)code];
            [self finishAuthorization:NO
                                error:CreditsError(DeskCreditsErrorAuth, @"%@", why)];
            return;
        }
        double expiresIn = NumberOr(json[@"expires_in"], 300);
        if (!(expiresIn >= 60)) expiresIn = 300;
        double interval = NumberOr(json[@"interval"], 3);
        if (!(interval >= 2)) interval = 3;
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        self->_pendingDevice = [@{
            @"deviceCode": deviceCode,
            @"verifier": verifier,
            @"interval": @(interval),
            @"expiresAt": @(now + expiresIn),
        } mutableCopy];
        [self note:@"已生成浏览器授权页，等待你完成登录（300 秒内有效）"];
        if (urlHandler) urlHandler(url);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(interval * NSEC_PER_SEC)),
                       self->_queue, ^{ [weakSelf pollDeviceOnQueue]; });
    });
}

- (void)cancelAuthorization {
    dispatch_async(_queue, ^{
        if (!self->_authorizing) return;
        [self note:@"已取消等待浏览器授权"];
        [self finishAuthorization:NO
                            error:CreditsError(DeskCreditsErrorAuth, @"授权已取消")];
    });
}

// —— 同步口（命令行） ——

- (BOOL)refreshSyncWithBalance:(BOOL)withBalance error:(NSError *_Nullable *_Nullable)err {
    [self load];
    return [self refreshStatusOnQueueWithBalance:withBalance error:err];
}

- (BOOL)refreshBalanceSync:(NSError *_Nullable *_Nullable)err {
    [self load];
    DeskCreditsSnapshot *busy = [_snapshot copy];
    busy.refreshing = YES;
    [self publish:busy];
    NSError *e = nil;
    BOOL ok = [self refreshBalanceOnQueue:&e];
    DeskCreditsSnapshot *s = [_snapshot copy];
    s.refreshing = NO;
    if (!ok && !s.needsAuth) {
        s.lastError = e.localizedDescription ?: @"余额刷新失败";
        s.stale = YES;
    }
    [self publish:s];
    if (err) *err = e;
    return ok;
}

- (DeskCreditsClaimResult *)claimSync:(NSError *_Nullable *_Nullable)err {
    [self load];
    return [self claimOnQueue:err];
}

- (void)ingestStatusForVerify:(NSDictionary *)json error:(NSError *_Nullable *_Nullable)err {
    [self load];
    NSError *e = nil;
    DeskCreditsSnapshot *base = [_snapshot copy];
    base.authorized = YES;
    DeskCreditsSnapshot *s = DeskCreditsSnapshotByApplyingStatus(base, json, &e);
    if (s) {
        s.authorized = YES;
        _snapshot = s;
        [self publish:s];
    }
    if (err) *err = e;
}

@end
