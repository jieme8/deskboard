#import "oil_price.h"
#import "model_client.h"

static NSString *DeskOilErrDomain(void) { return @"DeskOil"; }
static NSError *DeskOilErr(NSString *msg) {
    return [NSError errorWithDomain:DeskOilErrDomain() code:1
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

// 上海市发改委「价格管理」栏目：政策文件列表，倒序，最新一条在最前。
static NSString *const kDeskOilListURL = @"https://fgw.sh.gov.cn/fgw_jggl/index.html";
static NSString *const kDeskOilSiteRoot = @"https://fgw.sh.gov.cn";

NSInteger DeskOilTodayKey(void) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                                   fromDate:[NSDate date]];
    return c.year * 10000 + c.month * 100 + c.day;
}

NSString *DeskOilTrendText(DeskOilTrend t) {
    switch (t) {
        case DeskOilTrendUp:   return @"预计涨";
        case DeskOilTrendDown: return @"预计跌";
        case DeskOilTrendFlat: return @"预计持平";
        default:               return @"涨跌待定";
    }
}

NSString *DeskOilTrendShortText(DeskOilTrend t) {
    switch (t) {
        case DeskOilTrendUp:   return @"涨";
        case DeskOilTrendDown: return @"跌";
        case DeskOilTrendFlat: return @"持平";
        default:               return @"待定";
    }
}

@implementation DeskOilPrice

- (instancetype)initWithPrice92:(double)price92
                 previousPrice92:(double)previousPrice92
                    effectiveKey:(NSInteger)effectiveKey
                       syncedAt:(NSDate *)syncedAt
                         source:(NSString *)source
                       docNumber:(NSString *)docNumber
                       sourceURL:(NSString *)sourceURL
                          trend:(DeskOilTrend)trend
                     trendReason:(NSString *)trendReason
                 trendSourceURL:(NSString *)trendSourceURL {
    self = [super init];
    if (self) {
        _price92 = price92;
        _previousPrice92 = previousPrice92;
        _effectiveKey = effectiveKey;
        _syncedAt = syncedAt;
        _source = [source copy] ?: @"";
        _docNumber = [docNumber copy] ?: @"";
        _sourceURL = [sourceURL copy] ?: @"";
        _trend = trend;
        _trendReason = [trendReason copy] ?: @"";
        _trendSourceURL = [trendSourceURL copy] ?: @"";
    }
    return self;
}

// 距上次成功同步几天：0 = 今天。用于「已经 N 天没更新」的诚实标注。
- (NSInteger)staleDays {
    if (!_syncedAt) return 0;
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                                   fromDate:_syncedAt];
    NSDate *then = [cal dateFromComponents:c];
    NSDate *now = [NSDate date];
    NSDateComponents *diff = [cal components:NSCalendarUnitDay fromDate:then toDate:now options:0];
    return MAX(0, diff.day);
}

@end

DeskOilPrice *DeskOilBuiltin(void) {
    // 2026-11-26 24 时起生效（沪发改价管〔2026〕49号）：92# 7.98 元/升；上一次 11-12 是 8.33。
    return [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33 effectiveKey:20261126
                                        syncedAt:nil source:@"builtin"
                                      docNumber:@"沪发改价管〔2026〕49号"
                                      sourceURL:@"https://fgw.sh.gov.cn/fgw_jggl/20261126/3291edd514cd447a84c05750b46d1f58.html"
                                         trend:DeskOilTrendUnknown trendReason:@"" trendSourceURL:@""];
}

BOOL DeskOilPriceValid(DeskOilPrice *p, NSError **err) {
#define OIL_FAIL(msg) do { if (err) *err = DeskOilErr(msg); return NO; } while (0)
    if (![p isKindOfClass:[DeskOilPrice class]]) OIL_FAIL(@"不是油价对象");
    // 区间：92# 汽油几元一升。上下留得宽，真出离谱值才拦。
    if (!(p.price92 >= 4.0 && p.price92 <= 12.0)) OIL_FAIL(@"92# 价格超出合理区间");
    if (!(p.previousPrice92 >= 4.0 && p.previousPrice92 <= 12.0)) OIL_FAIL(@"上一次 92# 价格超出合理区间");
    if (p.effectiveKey < 20000101 || p.effectiveKey > 20991231) OIL_FAIL(@"生效日不合法");
    // 生效日不晚于今天：官方通知可能当天 24 时起生效，键值是日期所以「今天」以内都算合法。
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                                   fromDate:[NSDate date]];
    NSInteger todayKey = c.year * 10000 + c.month * 100 + c.day;
    if (p.effectiveKey > todayKey) OIL_FAIL(@"生效日不能晚于今天");
    // 也不该太旧：调价周期 10 个工作日 ≈ 两周，超过 60 天基本是拿错了数据。
    // 注意：键值相减不是天数（20261204 − 20260604 = 600，其实是 183 天），要真日期差。
    NSDateComponents *effC = [NSDateComponents new];
    effC.year = p.effectiveKey / 10000;
    effC.month = (p.effectiveKey / 100) % 100;
    effC.day = p.effectiveKey % 100;
    effC.hour = 12;
    NSDate *effDate = [cal dateFromComponents:effC];
    NSDateComponents *dayDiff = [cal components:NSCalendarUnitDay
                                        fromDate:effDate toDate:[NSDate date] options:0];
    if (dayDiff.day > 60) OIL_FAIL(@"生效日过旧");
    if (!p.source.length) OIL_FAIL(@"缺来源标记");
    if (!p.docNumber.length) OIL_FAIL(@"缺文号");
#undef OIL_FAIL
    return YES;
}

BOOL DeskOilCacheAcceptable(DeskOilPrice *p, NSError **err) {
    if (![p isKindOfClass:[DeskOilPrice class]]) {
        if (err) *err = DeskOilErr(@"缓存不是油价对象");
        return NO;
    }
    // 缓存超过 30 天就别用了：宁可用内置核对值（带明确生效日），也不给一个明显过期的数。
    if (p.staleDays > 30) {
        if (err) *err = DeskOilErr([NSString stringWithFormat:@"缓存已 %ld 天没更新", (long)p.staleDays]);
        return NO;
    }
    return YES;
}

// —— HTML 处理 ——

NSString *DeskOilHTMLToText(NSString *html) {
    if (![html isKindOfClass:[NSString class]] || html.length == 0) return @"";
    NSString *s = html;
    // 去脚本 / 去样式 / 去标签 / 还原数字实体 / 压空白 —— 全部走正则（NSString 没有带正则的替换方法）。
    NSArray<NSString *> *patterns = @[@"<script[^>]*>.*?</script>",
                                      @"<style[^>]*>.*?</style>",
                                      @"<[^>]+>",
                                      @"&#(\\d+);",
                                      @"[ \\t\\r\\n]+"];
    NSArray<NSString *> *replacements = @[@" ", @" ", @" ", @"$1", @" "];
    for (NSUInteger i = 0; i < patterns.count; i++) {
        NSRegularExpressionOptions opt = NSRegularExpressionCaseInsensitive;
        if (i < 2) opt |= NSRegularExpressionDotMatchesLineSeparators;
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:patterns[i]
                                                                            options:opt error:NULL];
        if (!re) continue;
        s = [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length)
                                    withTemplate:replacements[i]];
    }
    s = [s stringByReplacingOccurrencesOfString:@"&nbsp;" withString:@" "];
    s = [s stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    s = [s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    s = [s stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    s = [s stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    return [s stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

NSArray<NSDictionary *> *DeskOilParseListHTML(NSString *html) {
    if (![html isKindOfClass:[NSString class]] || html.length == 0) return @[];
    NSMutableArray *out = [NSMutableArray array];
    NSRegularExpression *re =
        // 锚文本在换行之后，(.*?) 必须能跨行（NSRegularExpressionDotMatchesLineSeparators），
        // 否则一条都匹配不到。NSCaseInsensitiveSearch 与 NSRegularExpressionAnchorsMatchLines 同位，
        // 这里要用正则自己的 NSRegularExpressionCaseInsensitive。
        [NSRegularExpression regularExpressionWithPattern:@"<a[^>]+href=\"([^\"]+)\"[^>]*>(.*?)</a>"
                                                  options:NSRegularExpressionDotMatchesLineSeparators
                                                         | NSRegularExpressionCaseInsensitive
                                                    error:NULL];
    __block NSMutableArray *rows = [NSMutableArray array];
    [re enumerateMatchesInString:html options:0 range:NSMakeRange(0, html.length)
                       usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        if (m.numberOfRanges < 3) return;
        NSString *href = [html substringWithRange:[m rangeAtIndex:1]];
        NSString *title = DeskOilHTMLToText([html substringWithRange:[m rangeAtIndex:2]]);
        [rows addObject:@{@"href": href, @"title": title}];
    }];
    for (NSDictionary *row in rows) {
        NSString *title = row[@"title"];
        // 只认「关于车用汽、柴油价格的通知」；列表里还混着液化石油气、气电联动等别的文件。
        if ([title rangeOfString:@"关于车用汽、柴油价格的通知"].location == NSNotFound) continue;
        NSString *href = row[@"href"];
        // 官网列表给的是 http:// 明文链接，App 的 ATS 默认拦明文 http —— 一律改写成 https。
        NSString *url = nil;
        if ([href hasPrefix:@"http://"]) {
            url = [@"https://" stringByAppendingString:[href substringFromIndex:7]];
        } else if ([href hasPrefix:@"https://"]) {
            url = href;
        } else {
            url = [kDeskOilSiteRoot stringByAppendingString:href];
        }
        // 标题里的日期：关于车用汽、柴油价格的通知（2026年11月26日）
        NSRegularExpression *dr =
            [NSRegularExpression regularExpressionWithPattern:@"（(\\d{4})年(\\d{1,2})月(\\d{1,2})日）"
                                                      options:0 error:NULL];
        NSTextCheckingResult *m = [dr firstMatchInString:title options:0
                                                    range:NSMakeRange(0, title.length)];
        NSInteger key = 0;
        if (m) {
            key = [[title substringWithRange:[m rangeAtIndex:1]] integerValue] * 10000
                + [[title substringWithRange:[m rangeAtIndex:2]] integerValue] * 100
                + [[title substringWithRange:[m rangeAtIndex:3]] integerValue];
        }
        [out addObject:@{@"title": title, @"url": url, @"key": @(key)}];
    }
    return out;
}

NSDictionary *DeskOilParseNoticeHTML(NSString *html) {
    NSString *text = DeskOilHTMLToText(html);
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"text"] = text;
    // 生效日：自2026年11月26日24时起执行
    NSRegularExpression *er =
        [NSRegularExpression regularExpressionWithPattern:@"自\\s*(\\d{4})年(\\d{1,2})月(\\d{1,2})日\\s*24时起执行"
                                                  options:0 error:NULL];
    NSTextCheckingResult *em = [er firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (em) {
        NSInteger key = [[text substringWithRange:[em rangeAtIndex:1]] integerValue] * 10000
            + [[text substringWithRange:[em rangeAtIndex:2]] integerValue] * 100
            + [[text substringWithRange:[em rangeAtIndex:3]] integerValue];
        d[@"effectiveKey"] = @(key);
    }
    // 文号：沪发改价管〔2026〕49号
    NSRegularExpression *nr =
        [NSRegularExpression regularExpressionWithPattern:@"文号：\\s*([^\\s）)]+号)"
                                                  options:0 error:NULL];
    NSTextCheckingResult *nm = [nr firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    d[@"docNumber"] = nm ? [text substringWithRange:[nm rangeAtIndex:1]] : @"";
    // 价格表：92号汽油 元/吨 10563 元/升 7.98
    NSRegularExpression *pr =
        [NSRegularExpression regularExpressionWithPattern:@"(-?\\d+)号(?:汽油|柴油)\\s*元/吨\\s*(\\d+)\\s*元/升\\s*([\\d.]+)"
                                                  options:0 error:NULL];
    NSMutableDictionary *prices = [NSMutableDictionary dictionary];
    [pr enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length)
                       usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
        NSString *grade = [text substringWithRange:[m rangeAtIndex:1]];
        NSString *perTon = [text substringWithRange:[m rangeAtIndex:2]];
        NSString *perLiter = [text substringWithRange:[m rangeAtIndex:3]];
        prices[grade] = @{@"perLiter": @(perLiter.doubleValue), @"perTon": @(perTon.doubleValue)};
    }];
    d[@"prices"] = prices;
    d[@"price92"] = prices[@"92"] ? prices[@"92"][@"perLiter"] : NSNull.null;
    return d;
}

NSDictionary *DeskOilParseModelText(NSString *text) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return nil;
    NSRange first = [text rangeOfString:@"{"];
    NSRange last = [text rangeOfString:@"}" options:NSBackwardsSearch];
    if (first.location == NSNotFound || last.location == NSNotFound || last.location <= first.location) return nil;
    NSString *json = [text substringWithRange:NSMakeRange(first.location,
                                                           last.location - first.location + 1)];
    id obj = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                              options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    return obj;
}

// 数字回指：按十进制字面量在原文里找，且两侧不能挨着别的数字或小数点。
// 不要用「差多少以内」的模糊比较 —— 9.99 与页面里的 10 会被误判成命中，方向闸就被绕过了。
static BOOL NumberAppearsIn(double value, NSString *pageText) {
    if (![pageText isKindOfClass:[NSString class]] || pageText.length == 0) return NO;
    NSMutableArray<NSString *> *forms = [NSMutableArray array];
    [forms addObject:[NSString stringWithFormat:@"%.2f", value]];
    [forms addObject:[NSString stringWithFormat:@"%.1f", value]];
    if (fabs(value - llround(value)) < 0.0005) {
        [forms addObject:[NSString stringWithFormat:@"%ld", (long)llround(value)]];
    }
    for (NSString *form in forms) {
        if (!form.length) continue;
        NSString *esc = [form stringByReplacingOccurrencesOfString:@"." withString:@"\\."];
        NSString *pat = [NSString stringWithFormat:@"(?<![\\d.])%@(?![\\d.])", esc];
        NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pat options:0 error:NULL];
        if (!re) continue;
        if ([re firstMatchInString:pageText options:0 range:NSMakeRange(0, pageText.length)]) return YES;
    }
    return NO;
}

BOOL DeskOilEvidenceVerifiable(NSString *evidence, NSString *pageText) {
    if (![evidence isKindOfClass:[NSString class]] || evidence.length == 0) return NO;
    if (![pageText isKindOfClass:[NSString class]] || pageText.length == 0) return NO;
    // 依据句里必须带数字（没有数字的判断等于没有依据），且这个数字要在原文里找得到。
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"\\d+(?:\\.\\d+)?" options:0 error:NULL];
    });
    NSArray *matches = [re matchesInString:evidence options:0 range:NSMakeRange(0, evidence.length)];
    if (matches.count == 0) return NO;
    for (NSTextCheckingResult *m in matches) {
        double v = [[evidence substringWithRange:m.range] doubleValue];
        if (!NumberAppearsIn(v, pageText)) return NO;
    }
    return YES;
}

BOOL DeskOilPriceBackedByNotice(double price92, NSString *noticeText) {
    if (![noticeText isKindOfClass:[NSString class]] || noticeText.length == 0) return NO;
    return NumberAppearsIn(price92, noticeText);
}

// 依据回指：关键数字要出现在依据句里，并且能在来源页原文里找到。
// 只验这一个关键数字 —— 依据句里别的数（门槛值、变化率）不一定出现在新闻页上，
// 逐个数字全查会把方向几乎永远打成「待定」，反而把这个功能废掉。
BOOL DeskOilKeyValueVerifiable(NSString *evidence, double keyValue, NSString *pageText) {
    if (![evidence isKindOfClass:[NSString class]] || evidence.length == 0) return NO;
    if (![pageText isKindOfClass:[NSString class]] || pageText.length == 0) return NO;
    // 关键数字得真的写在依据句里 —— 否则「依据」和「关键数字」是两回事，等于没依据。
    // 只比绝对值：模型的 key_value 可能是负数（跌 -2.6%），而依据句里写的是「周跌 2.6%」。
    if (!NumberAppearsIn(fabs(keyValue), evidence)) return NO;
    return NumberAppearsIn(fabs(keyValue), pageText);
}

// —— 调价窗口 ——

static NSInteger OilWeekdayOfKey(NSInteger key) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *dc = [NSDateComponents new];
    dc.year = key / 10000;
    dc.month = (key / 100) % 100;
    dc.day = key % 100;
    dc.hour = 12;
    NSDate *d = [cal dateFromComponents:dc];
    return [cal component:NSCalendarUnitWeekday fromDate:d];   // 1=周日 … 7=周六
}

static NSInteger OilKeyOfDate(NSDate *date) {
    NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                                   fromDate:date];
    return c.year * 10000 + c.month * 100 + c.day;
}

// 工作日 = 周一至周五且非法定假日；调休上班的周末也算工作日。
static BOOL OilKeyIsWorkday(NSInteger key, DeskHolidayCalendar *cal) {
    NSInteger wd = OilWeekdayOfKey(key);
    BOOL weekend = (wd == 1 || wd == 7);
    if (cal && [cal isSwapWorkdayKey:key]) return YES;      // 调休上班
    if (weekend) return NO;
    if (cal && [cal isHolidayKey:key]) return NO;            // 法定假日
    return YES;
}

NSInteger DeskOilNextWindowKey(NSInteger effectiveKey, DeskHolidayCalendar *cal) {
    NSCalendar *gc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    gc.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *dc = [NSDateComponents new];
    dc.year = effectiveKey / 10000;
    dc.month = (effectiveKey / 100) % 100;
    dc.day = effectiveKey % 100;
    dc.hour = 12;
    NSDate *d = [gc dateFromComponents:dc];
    NSInteger counted = 0;
    for (NSInteger i = 0; i < 60; i++) {
        d = [gc dateByAddingUnit:NSCalendarUnitDay value:1 toDate:d options:0];
        NSInteger key = OilKeyOfDate(d);
        if (!OilKeyIsWorkday(key, cal)) continue;
        counted++;
        if (counted >= 10) return key;   // 生效日次日起数第 10 个工作日 = 下一个调价窗口
    }
    return 0;
}

// —— 口径唯一来源：卡面文案这几行只在这里拼，别处不要自己写 ——

NSString *DeskOilPriceText(DeskOilPrice *o) {
    if (!o) return @"—";
    return [NSString stringWithFormat:@"%.2f 元/升", o.price92];
}

NSString *DeskOilDeltaText(DeskOilPrice *o) {
    if (!o) return @"";
    double d = o.previousPrice92 - o.price92;
    if (fabs(d) < 0.005) return @"持平";
    return d > 0 ? [NSString stringWithFormat:@"▼%.2f", d]
                 : [NSString stringWithFormat:@"▲%.2f", -d];
}

// 两个 yyyyMMdd 之间的自然日天数（from → to）。
static NSInteger OilDaysBetweenKeys(NSInteger from, NSInteger to) {
    NSCalendar *gc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    gc.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *fc = [NSDateComponents new];
    fc.year = from / 10000; fc.month = (from / 100) % 100; fc.day = from % 100; fc.hour = 12;
    NSDateComponents *tc = [NSDateComponents new];
    tc.year = to / 10000; tc.month = (to / 100) % 100; tc.day = to % 100; tc.hour = 12;
    return [gc components:NSCalendarUnitDay
                  fromDate:[gc dateFromComponents:fc]
                    toDate:[gc dateFromComponents:tc]
                   options:0].day;
}

NSString *DeskOilWindowLine(DeskOilPrice *o, DeskHolidayCalendar *cal, NSInteger todayKey) {
    if (!o || o.effectiveKey <= 0) return @"—";
    NSInteger from = todayKey > 0 ? todayKey : DeskOilTodayKey();
    NSInteger windowKey = DeskOilNextWindowKey(o.effectiveKey, cal);
    // 调价周期每 10 个工作日一轮。若从现行价生效日推出的窗口已经过去，说明那一轮
    // 搁浅未调价（现价生效日才会停在上上期）——必须顺延到下一个周期，否则会把
    // 几天前的窗口当成未来窗口，算出「还有 -4 天」这种自相矛盾的文案。
    // 以上一期窗口日为新起点再数 10 个工作日；guard 防日历异常时死循环。
    NSInteger guard = 0;
    while (windowKey > 0 && windowKey < from && guard++ < 12) {
        windowKey = DeskOilNextWindowKey(windowKey, cal);
    }
    if (windowKey <= 0) return @"—";
    NSInteger days = OilDaysBetweenKeys(from, windowKey);
    if (days < 0) days = 0;   // 防御：任何情况下都不出现「还有 -N 天」
    if (days == 0) {
        return [NSString stringWithFormat:@"预计 %02ld-%02ld · 今天",
                (long)((windowKey / 100) % 100), (long)(windowKey % 100)];
    }
    return [NSString stringWithFormat:@"预计 %02ld-%02ld · 还有 %ld 天",
            (long)((windowKey / 100) % 100), (long)(windowKey % 100), (long)days];
}

NSString *DeskOilTrendLine(DeskOilPrice *o) {
    if (!o) return @"—";
    if (o.trend == DeskOilTrendUnknown) return DeskOilTrendText(o.trend);
    return o.trendReason.length ? o.trendReason : DeskOilTrendText(o.trend);
}

NSString *DeskOilStaleText(DeskOilPrice *o) {
    if (!o) return @"";
    if (o.staleDays <= 0) return @"";
    return [NSString stringWithFormat:@"· %ld 天前没更新", (long)o.staleDays];
}

// —— 新鲜度三态 ——
// 判定口径：内置兜底 > 没同步时间 > 今天没抓过（staleDays>0）> 今天核对过。
// syncedAt 用的是「上次成功同步」时间，和 effectiveKey（价格生效日）不是一回事：
// 油价 10 个工作日才调一次，「今日核对」说的是今天去核过价，不是说今天调了价。
DeskOilFreshness DeskOilFreshnessOf(DeskOilPrice *o) {
    if (!o) return DeskOilFreshnessBuiltin;
    if ([o.source isEqualToString:@"builtin"] || !o.syncedAt) return DeskOilFreshnessBuiltin;
    if (o.staleDays > 0) return DeskOilFreshnessCached;
    return DeskOilFreshnessToday;
}

NSString *DeskOilSourceText(DeskOilPrice *o) {
    if (!o) return @"内置";
    if ([o.source isEqualToString:@"model"]) return @"模型";
    if ([o.source isEqualToString:@"official"]) return @"官网";
    return @"内置";
}

NSString *DeskOilFreshnessText(DeskOilPrice *o) {
    switch (DeskOilFreshnessOf(o)) {
        case DeskOilFreshnessToday:   return @"· 今日";
        case DeskOilFreshnessCached:  return [NSString stringWithFormat:@"· 缓存%ld天", (long)o.staleDays];
        case DeskOilFreshnessBuiltin: return @"· 内置";
    }
    return @"· 内置";
}

NSString *DeskOilFreshnessMenuText(DeskOilPrice *o) {
    switch (DeskOilFreshnessOf(o)) {
        case DeskOilFreshnessToday: {
            NSDateComponents *c = [[NSCalendar currentCalendar]
                components:(NSCalendarUnitHour | NSCalendarUnitMinute) fromDate:o.syncedAt];
            return [NSString stringWithFormat:@"· 今日核对（%@ %02ld:%02ld）",
                    DeskOilSourceText(o), (long)c.hour, (long)c.minute];
        }
        case DeskOilFreshnessCached: {
            NSDateComponents *c = [[NSCalendar currentCalendar]
                components:(NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:o.syncedAt];
            return [NSString stringWithFormat:@"· 缓存 %02ld-%02ld（%@）",
                    (long)c.month, (long)c.day, DeskOilSourceText(o)];
        }
        case DeskOilFreshnessBuiltin: return @"· 内置兜底值";
    }
    return @"· 内置兜底值";
}

// —— 模型通道 ——

NSArray<NSDictionary *> *DeskOilMessages(NSString *today, double knownPrice92, NSString *knownEffective) {
    NSString *sys = @"你是上海成品油价格数据接口。只输出一个 JSON 对象，不要解释、不要 Markdown 围栏。";
    NSString *user = [NSString stringWithFormat:
        @"今天是 %@。上海成品油价格每 10 个工作日调整一次，最近一次生效时间是 %@，92 号汽油 %@ 元/升。\n"
        @"请联网搜索两件事：① 上海市发展和改革委员会最新一期《关于车用汽、柴油价格的通知》的 92 号汽油最高零售价（元/升）、生效日与文号；"
        @"② 国际原油（布伦特 / WTI）最近一周的涨跌情况，据此判断下一次调价是涨、跌还是持平（可能搁浅不调）。\n"
        @"最多做 6 次搜索就作答，不要反复搜索。\n"
        @"只输出一个 JSON 对象，**必须包含下面全部 8 个字段**（少一个就判不出方向）："
        @"{\"price92\":数字,\"effective\":\"YYYY-MM-DD\",\"doc_number\":\"文号\","
        @"\"source\":\"官方通知链接\",\"direction\":\"涨|跌|持平\",\"key_value\":原油涨跌的关键数字,"
        @"\"evidence\":\"一句话依据，不超过16个字\",\"evidence_source\":\"依据链接\"}",
        today ?: @"", knownEffective.length ? knownEffective : @"未知",
        knownPrice92 > 0 ? [NSString stringWithFormat:@"%.2f", knownPrice92] : @"未知"];
    return @[ @{@"role": @"system", @"content": sys}, @{@"role": @"user", @"content": user} ];
}

// —— 缓存 ——

NSString *DeskOilCachePath(NSString *dir) {
    return [dir stringByAppendingPathComponent:@"oil-price.json"];
}

static NSDictionary *DeskOilDictFromPrice(DeskOilPrice *p) {
    return @{ @"price92": @(p.price92),
              @"previousPrice92": @(p.previousPrice92),
              @"effectiveKey": @(p.effectiveKey),
              @"syncedAt": @(p.syncedAt.timeIntervalSince1970 ?: 0),
              @"source": p.source,
              @"docNumber": p.docNumber,
              @"sourceURL": p.sourceURL,
              @"trend": @(p.trend),
              @"trendReason": p.trendReason,
              @"trendSourceURL": p.trendSourceURL };
}
static DeskOilPrice *DeskOilPriceFromDict(NSDictionary *d) {
    if (![d isKindOfClass:[NSDictionary class]]) return nil;
    NSDate *synced = nil;
    id ts = d[@"syncedAt"];
    if ([ts isKindOfClass:[NSNumber class]] && [(NSNumber *)ts doubleValue] > 0) {
        synced = [NSDate dateWithTimeIntervalSince1970:[(NSNumber *)ts doubleValue]];
    }
    return [[DeskOilPrice alloc] initWithPrice92:[d[@"price92"] doubleValue]
                                 previousPrice92:[d[@"previousPrice92"] doubleValue]
                                    effectiveKey:[d[@"effectiveKey"] integerValue]
                                       syncedAt:synced
                                         source:d[@"source"] ?: @"cache"
                                       docNumber:d[@"docNumber"] ?: @""
                                       sourceURL:d[@"sourceURL"] ?: @""
                                          trend:[d[@"trend"] integerValue]
                                     trendReason:d[@"trendReason"] ?: @""
                                 trendSourceURL:d[@"trendSourceURL"] ?: @""];
}

BOOL DeskOilSaveCache(DeskOilPrice *p, NSString *dir, NSError **err) {
    if (![p isKindOfClass:[DeskOilPrice class]]) {
        if (err) *err = DeskOilErr(@"不是油价对象");
        return NO;
    }
    NSString *path = DeskOilCachePath(dir);
    // 合并写：保留「上一次尝试」那些记账字段，别被价格字段冲掉。
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    NSData *old = [NSData dataWithContentsOfFile:path];
    if (old.length) {
        id parsed = [NSJSONSerialization JSONObjectWithData:old options:0 error:NULL];
        if ([parsed isKindOfClass:[NSDictionary class]]) d = [parsed mutableCopy];
    }
    [d addEntriesFromDictionary:DeskOilDictFromPrice(p)];
    // 「今天已经更新过」和价格写在同一份缓存、同一次原子写里 —— 免得写了两处只落了一处。
    d[@"lastSyncDay"] = @(DeskOilTodayKey());
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:0 error:err];
    if (!data) return NO;
    // 与 models.json 同款：原子写 + .bak。产品运行时不受终端沙箱限制，原子写照常用。
    if (![data writeToFile:path options:NSDataWritingAtomic error:err]) {
        // 受限环境（终端沙箱）里原子写会被系统拒掉 —— 退到非原子写，缓存不能因为写不出去就丢。
        if (![data writeToFile:path options:0 error:err]) return NO;
        if (err) *err = nil;   // 兜底写成功了，别把第一次失败的错留在外面
    }
    [[NSFileManager defaultManager] removeItemAtPath:[path stringByAppendingString:@".bak"] error:NULL];
    [[NSFileManager defaultManager] copyItemAtPath:path
                                            toPath:[path stringByAppendingString:@".bak"] error:NULL];
    return YES;
}

DeskOilPrice *DeskOilLoadCache(NSString *dir) {
    NSData *data = [NSData dataWithContentsOfFile:DeskOilCachePath(dir)];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return nil;
    // 只有记账字段、没有价格字段的缓存（第一次尝试就失败时写的）不算一份油价缓存。
    if (![parsed[@"price92"] isKindOfClass:[NSNumber class]]) return nil;
    return DeskOilPriceFromDict(parsed);
}

static NSDictionary *DeskOilCacheDict(NSString *dir) {
    NSData *data = [NSData dataWithContentsOfFile:DeskOilCachePath(dir)];
    if (!data.length) return @{};
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:[NSDictionary class]] ? parsed : @{};
}

NSInteger DeskOilLastSyncDay(NSString *dir) {
    return [DeskOilCacheDict(dir)[@"lastSyncDay"] integerValue];
}

NSInteger DeskOilLastAttemptDay(NSString *dir) {
    return [DeskOilCacheDict(dir)[@"lastAttemptDay"] integerValue];
}

NSTimeInterval DeskOilLastAttemptAt(NSString *dir) {
    return [DeskOilCacheDict(dir)[@"lastAttemptAt"] doubleValue];
}

BOOL DeskOilLastAttemptOK(NSString *dir) {
    id v = DeskOilCacheDict(dir)[@"lastAttemptOK"];
    return [v isKindOfClass:[NSNumber class]] ? [v boolValue] : NO;
}

BOOL DeskOilRecordAttempt(NSString *dir, BOOL ok) {
    NSMutableDictionary *d = [DeskOilCacheDict(dir) mutableCopy];
    d[@"lastAttemptDay"] = @(DeskOilTodayKey());
    d[@"lastAttemptAt"] = @([[NSDate date] timeIntervalSince1970]);
    d[@"lastAttemptOK"] = @(ok);
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
    if (!data) return NO;
    NSError *werr = nil;
    if (![data writeToFile:DeskOilCachePath(dir) options:NSDataWritingAtomic error:&werr]) {
        if (![data writeToFile:DeskOilCachePath(dir) options:0 error:&werr]) {
            return NO;
        }
    }
    return YES;
}

// —— 同步编排 ——

@implementation DeskOilSync {
    DeskOilPrice *_memory;
    NSString *_dir;
    BOOL _syncing;
    NSError *_lastError;
}

- (instancetype)initWithCacheDir:(NSString *)dir {
    self = [super init];
    if (self) {
        _dir = [dir copy];
        // 缓存目录要先建：不存在的话原子写会失败，而「今天试过没有」的记账就丢了，
        // 30 分钟一跑的看门狗会变成每天几十次模型调用。
        [[NSFileManager defaultManager] createDirectoryAtPath:_dir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
    }
    return self;
}

- (BOOL)isSyncing { return _syncing; }
- (NSError *)lastError { return _lastError; }

- (DeskOilPrice *)activePrice {
    if (_memory) return _memory;
    DeskOilPrice *cached = DeskOilLoadCache(_dir);
    if (cached) {
        NSError *gateErr = nil;
        if (DeskOilPriceValid(cached, &gateErr) && DeskOilCacheAcceptable(cached, &gateErr)) {
            _memory = cached;
            return _memory;
        }
        // 过期的缓存直接丢弃：宁可用带明确生效日的内置值，也不显示一个看不出多久的数。
        // 但只丢价格字段 —— 「今天试过没有」的记账在同一份文件里，整份删掉会让
        // 30 分钟一跑的看门狗以为今天没试过，2 小时退避就形同虚设（每天几十次模型调用）。
        NSMutableDictionary *keep = [NSMutableDictionary dictionary];
        keep[@"lastAttemptDay"] = @(DeskOilLastAttemptDay(_dir));
        keep[@"lastAttemptAt"] = @(DeskOilLastAttemptAt(_dir));
        keep[@"lastAttemptOK"] = @(DeskOilLastAttemptOK(_dir));
        NSData *keepData = [NSJSONSerialization dataWithJSONObject:keep options:0 error:NULL];
        if (keepData) {
            [keepData writeToFile:DeskOilCachePath(_dir) options:NSDataWritingAtomic error:NULL];
        }
    }
    _memory = DeskOilBuiltin();
    return _memory;
}

static NSURLSession *DeskOilSession(void) {
    static NSURLSession *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *cfg = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        cfg.timeoutIntervalForRequest = 25;
        cfg.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        s = [NSURLSession sessionWithConfiguration:cfg];
    });
    return s;
}

// 抓一个 URL，返回 HTML 文本。失败返回 nil（调用方自己决定怎么兜）。
static NSString *DeskOilFetch(NSString *url, NSError **err) {
    NSURL *u = [NSURL URLWithString:url];
    if (!u) {
        if (err) *err = DeskOilErr([NSString stringWithFormat:@"链接不合法：%@", url]);
        return nil;
    }
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:u];
    req.timeoutInterval = 25;
    // 政务站点对默认 UA 不友好，带一个常规浏览器 UA。
    [req setValue:@"Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
                   "(KHTML, like Gecko) Chrome/120.0 Safari/537.36" forHTTPHeaderField:@"User-Agent"];
    __block NSString *out = nil;
    __block NSError *outErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [DeskOilSession() dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
        NSInteger status = [resp isKindOfClass:[NSHTTPURLResponse class]]
            ? ((NSHTTPURLResponse *)resp).statusCode : 0;
        if (err) {
            outErr = err;
        } else if (status != 200) {
            outErr = DeskOilErr([NSString stringWithFormat:@"抓取失败（HTTP %ld）", (long)status]);
        } else {
            out = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
            if (!out) outErr = DeskOilErr(@"抓到的内容不是 UTF-8 文本");
        }
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)));
    if (!out && !outErr) outErr = DeskOilErr(@"抓取超时");
    if (err) *err = outErr;
    return out;
}


// 取模型 JSON 里的第一个可用的字符串字段（字段名可能有别名）。
static NSString *OilFirstString(NSDictionary *obj, NSArray<NSString *> *keys) {
    for (NSString *k in keys) {
        id v = obj[k];
        if ([v isKindOfClass:[NSString class]] && [v length]) return v;
    }
    return nil;
}

// 取模型 JSON 里的第一个可用的数值字段。
static id OilFirstNumber(NSDictionary *obj, NSArray<NSString *> *keys) {
    for (NSString *k in keys) {
        id v = obj[k];
        if ([v isKindOfClass:[NSNumber class]]) return v;
        if ([v isKindOfClass:[NSString class]]) {
            NSString *t = [v stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (t.length) {
                NSScanner *sc = [NSScanner scannerWithString:t];
                double d = 0;
                if ([sc scanDouble:&d] && sc.isAtEnd) return @(d);
            }
        }
    }
    return nil;
}

// 从模型给的 JSON 里取出方向；不认识的值一律当「待定」。
static DeskOilTrend DeskOilTrendFromText(NSString *s) {
    if (![s isKindOfClass:[NSString class]]) return DeskOilTrendUnknown;
    if ([s rangeOfString:@"涨"].location != NSNotFound && [s rangeOfString:@"跌"].location == NSNotFound) {
        return DeskOilTrendUp;
    }
    if ([s rangeOfString:@"跌"].location != NSNotFound) return DeskOilTrendDown;
    if ([s rangeOfString:@"持平"].location != NSNotFound || [s rangeOfString:@"搁浅"].location != NSNotFound) {
        return DeskOilTrendFlat;
    }
    return DeskOilTrendUnknown;
}

// 收尾：过硬闸 → 落缓存（后台写盘）→ 回主线程更新内存与界面。
// 硬闸不过就整条丢弃、保留上一次的 active —— 宁可用旧值，也不显示一个编的价。
- (void)finishWithPrice:(DeskOilPrice *)price error:(NSError *)error {
    NSError *gateErr = nil;
    DeskOilPrice *accepted = price;
    NSError *finalErr = error;
    if (accepted && !DeskOilPriceValid(accepted, &gateErr)) {
        if (self.onLog) self.onLog([NSString stringWithFormat:@"校验未通过，丢弃本次结果：%@",
                                     gateErr.localizedDescription]);
        accepted = nil;
        finalErr = gateErr;
    }
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        // 先拿强引用再碰 ivar：weakSelf 一旦释放，直接取 _dir 会崩。
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        if (accepted) {
            NSError *saveErr = nil;
            if (!DeskOilSaveCache(accepted, s->_dir, &saveErr) && s.onLog) {
                s.onLog([NSString stringWithFormat:@"缓存写入失败：%@", saveErr.localizedDescription]);
            }
            if (!DeskOilRecordAttempt(s->_dir, YES) && s.onLog) {
                // 记账写不进去 → 看门狗不知道「今天试过了」，会反复联网，必须报出来。
                s.onLog(@"尝试记账写入失败：看门狗可能在反复重试");
            }
        } else {
            if (!DeskOilRecordAttempt(s->_dir, NO) && s.onLog) {
                s.onLog(@"尝试记账写入失败：看门狗可能在反复重试");
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf) return;
            if (accepted) {
                strongSelf->_memory = accepted;
                strongSelf->_lastError = nil;
            } else {
                strongSelf->_lastError = finalErr;
            }
            strongSelf->_syncing = NO;
            if (strongSelf.onSyncDone) strongSelf.onSyncDone(strongSelf->_memory, finalErr);
        });
    });
}

// 取数：先拿官网权威值，再问模型，最后用官网原文复核模型的结果。
- (void)runSyncWithRoute:(DeskModelRoute *)route calendar:(DeskHolidayCalendar *)cal {
    NSError *fetchErr = nil;
    NSString *listHTML = DeskOilFetch(kDeskOilListURL, &fetchErr);
    NSArray *entries = listHTML ? DeskOilParseListHTML(listHTML) : @[];
    if (entries.count == 0) {
        NSError *e = fetchErr ?: DeskOilErr(@"官网列表里没找到油价通知");
        [self finishWithPrice:nil error:e];
        return;
    }
    // 取前三条通知：现行价一条、上一条（算涨跌）一条，多的不要。
    NSMutableArray *notices = [NSMutableArray array];
    for (NSInteger i = 0; i < MIN(3, (NSInteger)entries.count); i++) {
        NSError *noticeErr = nil;
        NSString *noticeHTML = DeskOilFetch(entries[i][@"url"], &noticeErr);
        NSDictionary *notice = noticeHTML ? DeskOilParseNoticeHTML(noticeHTML) : nil;
        id p92 = notice[@"price92"];
        if (!p92 || p92 == NSNull.null) continue;
        [notices addObject:@{ @"key": notice[@"effectiveKey"] ?: @(0),
                              @"price92": @([p92 doubleValue]),
                              @"docNumber": notice[@"docNumber"] ?: @"",
                              @"url": entries[i][@"url"] ?: @"",
                              @"text": notice[@"text"] ?: @"" }];
    }
    // 生效日语义：通知写「自 X 日 24 时起执行」= X 日白天还是旧价，X 日 24 时（次日零点）才换价。
    // 所以现行价要取「生效日 < 今天」的那一条 —— 否则调价当天会提前几小时显示新价。
    NSInteger todayKey = DeskOilTodayKey();
    NSInteger activeIndex = NSNotFound;
    for (NSInteger i = 0; i < (NSInteger)notices.count; i++) {
        NSInteger key = [notices[i][@"key"] integerValue];
        if (key > 0 && key < todayKey) { activeIndex = i; break; }
    }
    if (activeIndex == NSNotFound) {
        [self finishWithPrice:nil error:DeskOilErr(@"官网通知里没有已生效的价格（可能只有当天的通知）")];
        return;
    }
    NSDictionary *active = notices[activeIndex];
    double officialPrice = [active[@"price92"] doubleValue];
    NSString *noticeText = active[@"text"];
    // 复核模型价格时要比对「最新一条通知」的正文：调价当天（生效日 == 今天）现行价取的是上一条，
    // 而模型是按「最新通知」回的价 —— 拿旧通知去比对会把正确的模型答案误判成不可信。
    NSString *newestText = notices.count ? notices[0][@"text"] : noticeText;
    NSInteger effectiveKey = [active[@"key"] integerValue];
    NSString *docNumber = active[@"docNumber"];
    NSString *sourceURL = active[@"url"];
    // 上一条通知 → 涨跌
    double previousPrice = officialPrice;
    if (activeIndex + 1 < (NSInteger)notices.count) {
        previousPrice = [notices[activeIndex + 1][@"price92"] doubleValue];
    }

    // 问模型：拿它的价格与方向判断；官网值始终在手，模型只是旁证。
    // 只有支持服务端联网搜索的供应商才问（MiniMax 走 Anthropic 通道）；
    // LongCat 这类没验证过的，走官网直抓兜底 —— 别拼出个不存在的端点去 404。
    if (!route || !DeskModelRouteSupportsServerWebSearch(route)) {
        if (route && self.onLog) self.onLog(@"当前模型不支持服务端联网搜索，改用官网直抓");
        [self finishWithPrice:[self priceWithOfficial:officialPrice previous:previousPrice
                                              effective:effectiveKey doc:docNumber url:sourceURL
                                                trend:DeskOilTrendUnknown reason:@""
                                            trendURL:@"" source:@"official"]
                      error:nil];
        return;
    }
    NSCalendar *gc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    gc.timeZone = [NSTimeZone localTimeZone];
    NSDateComponents *c = [gc components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay)
                                   fromDate:[NSDate date]];
    NSString *today = [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
                       (long)c.year, (long)c.month, (long)c.day];
    NSString *effectiveText = [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
                               (long)(effectiveKey / 10000), (long)((effectiveKey / 100) % 100),
                               (long)(effectiveKey % 100)];
    __weak typeof(self) weakSelf = self;
    [DeskModelClient chatWithRoute:route
                           messages:DeskOilMessages(today, officialPrice, effectiveText)
                          maxTokens:32768
                           timeout:120
                         webSearch:YES
                            source:@"油价同步"
                         completion:^(NSString *text, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        // 这个回调在主线程：抓依据页是网络请求 + 大页正则清洗（实测 47 万字），
        // 整个处理丢回后台队列，主线程一秒都不能占。
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [strongSelf handleModelText:text error:err
                           officialPrice:officialPrice previousPrice:previousPrice
                            effectiveKey:effectiveKey docNumber:docNumber sourceURL:sourceURL
                             noticeText:newestText];
        });
    }];
}

// 拿到模型正文后做的事：价格回指 + 方向判断 + 依据回指。跑在后台队列。
- (void)handleModelText:(NSString *)text error:(NSError *)err
            officialPrice:(double)officialPrice previousPrice:(double)previousPrice
             effectiveKey:(NSInteger)effectiveKey docNumber:(NSString *)docNumber
              sourceURL:(NSString *)sourceURL noticeText:(NSString *)noticeText {
    if (err || text.length == 0) {
        // 模型这一环掉链子不影响权威值：官网数已经拿到，直接用。
        if (self.onLog) {
            self.onLog([NSString stringWithFormat:@"模型未回结果（%@），改用官网值",
                        err.localizedDescription ?: @"空回复"]);
        }
        [self finishWithPrice:[self priceWithOfficial:officialPrice previous:previousPrice
                                              effective:effectiveKey doc:docNumber url:sourceURL
                                                trend:DeskOilTrendUnknown reason:@""
                                            trendURL:@"" source:@"official"]
                      error:nil];
        return;
    }
    NSDictionary *obj = DeskOilParseModelText(text);
    if (!obj) {
        if (self.onLog) self.onLog(@"模型正文里没有 JSON，改用官网值");
        [self finishWithPrice:[self priceWithOfficial:officialPrice previous:previousPrice
                                              effective:effectiveKey doc:docNumber url:sourceURL
                                                trend:DeskOilTrendUnknown reason:@""
                                            trendURL:@"" source:@"official"]
                      error:nil];
        return;
    }
    // 模型的价格要能在官方原文里逐字找到，否则这一轮的模型结果整体作废。
    id mPrice = obj[@"price92"];
    BOOL modelPriceOK = [mPrice isKindOfClass:[NSNumber class]]
        && DeskOilPriceBackedByNotice([mPrice doubleValue], noticeText);
    NSString *source = modelPriceOK ? @"model" : @"official";
    if (!modelPriceOK && self.onLog) {
        self.onLog(@"模型给的 92# 价格在官方原文里找不到，以官网值为准");
    }
    // 方向：判断 + 依据；依据里的数字必须在依据链接抓回的原文里找得到。
    DeskOilTrend trend = DeskOilTrendUnknown;
    NSString *reason = @"";
    NSString *trendURL = @"";
    // 字段名放宽：模型不一定照抄我们给的键名（direction/trend、evidence/reason…）。
    NSString *direction = OilFirstString(obj, @[@"direction", @"trend", @"direction_text", @"方向"]);
    NSString *evidence = OilFirstString(obj, @[@"evidence", @"reason", @"basis", @"依据", @"说明"]);
    NSString *evidenceSource = OilFirstString(obj, @[@"evidence_source", @"evidence_url", @"evidenceSource",
                                                    @"source_url", @"依据链接", @"依据来源"]);
    id keyValue = OilFirstNumber(obj, @[@"key_value", @"keyValue", @"metric_value", @"key_number", @"value"]);
    // 关键数字没单独给就从依据句里取第一个数（依据句通常就写着那个数）。
    if (!keyValue && evidence.length) {
        static NSRegularExpression *numRe = nil;
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            numRe = [NSRegularExpression regularExpressionWithPattern:@"\\d+(?:\\.\\d+)?" options:0 error:NULL];
        });
        NSTextCheckingResult *m = [numRe firstMatchInString:evidence options:0
                                                      range:NSMakeRange(0, evidence.length)];
        if (m) keyValue = @([[evidence substringWithRange:m.range] doubleValue]);
    }
    // 模型回传的链接原样可能是 http:// 明文，ATS 会拦 —— 抓之前一律改成 https。
    if ([evidenceSource hasPrefix:@"http://"]) {
        evidenceSource = [@"https://" stringByAppendingString:[evidenceSource substringFromIndex:7]];
    }
    if (direction.length && evidence.length && evidenceSource.length
        && [keyValue isKindOfClass:[NSNumber class]]) {
        NSError *evErr = nil;
        NSString *evHTML = DeskOilFetch(evidenceSource, &evErr);
        NSString *evText = evHTML ? DeskOilHTMLToText(evHTML) : @"";
        if (evText.length
            && DeskOilKeyValueVerifiable(evidence, [keyValue doubleValue], evText)) {
            if (self.onLog) {
                self.onLog([NSString stringWithFormat:@"方向依据回指命中：关键数字 %.2f · %@",
                            [keyValue doubleValue], evidence]);
            }
            trend = DeskOilTrendFromText(direction);
            reason = [NSString stringWithFormat:@"%@ · %@", DeskOilTrendShortText(trend), evidence];
            trendURL = evidenceSource;
        } else if (self.onLog) {
            self.onLog(@"方向依据的数字在来源页里回指不上，方向降级为「涨跌待定」");
        }
    } else if (self.onLog) {
        self.onLog(@"模型没给完整的方向依据（缺方向/依据/依据链接/关键数字），方向留「涨跌待定」");
    }
    [self finishWithPrice:[self priceWithOfficial:officialPrice previous:previousPrice
                                          effective:effectiveKey doc:docNumber url:sourceURL
                                            trend:trend reason:reason
                                        trendURL:trendURL source:source]
                  error:nil];
}

- (DeskOilPrice *)priceWithOfficial:(double)officialPrice previous:(double)previousPrice
                           effective:(NSInteger)effectiveKey doc:(NSString *)docNumber url:(NSString *)sourceURL
                             trend:(DeskOilTrend)trend reason:(NSString *)reason
                          trendURL:(NSString *)trendURL source:(NSString *)source {
    DeskOilPrice *p = [[DeskOilPrice alloc] initWithPrice92:officialPrice
                                              previousPrice92:previousPrice
                                                 effectiveKey:effectiveKey
                                                    syncedAt:[NSDate date]
                                                      source:source
                                                    docNumber:docNumber.length ? docNumber : @"沪发改价管"
                                                    sourceURL:sourceURL
                                                       trend:trend
                                                  trendReason:reason
                                              trendSourceURL:trendURL];
    // 硬闸统一在 finishWithPrice: 里过（不过就整条丢弃、保留上一次的 active）。
    return p;
}

// 现在要不要真的联网。
// 今天成功过 → 不要；今天失败过且距上次尝试不足 2 小时 → 不要（免得 30 分钟一跑变成每天几十次调用）；
// 否则要。抽成纯函数是为了能离线断言这套「每天更新」的节奏。
BOOL DeskOilShouldSyncNow(NSString *dir) {
    NSInteger todayKey = DeskOilTodayKey();
    if (DeskOilLastAttemptDay(dir) != todayKey) return YES;
    if (DeskOilLastAttemptOK(dir)) return NO;
    NSTimeInterval since = [[NSDate date] timeIntervalSince1970] - DeskOilLastAttemptAt(dir);
    return since >= 7200.0;   // 失败后 2 小时内不重试
}

// 每天更新一次：今天还没成功同步过就发起。
// 失败的尝试也记账，且 2 小时内不重试 —— 30 分钟一跑的看门狗否则会变成每天几十次模型调用。
// 菜单里的「立即更新油价」走 syncWithRoute:，不受这里的退避影响。
- (void)checkDailyIfNeededWithRoute:(DeskModelRoute *)route calendar:(DeskHolidayCalendar *)cal {
    if (!DeskOilShouldSyncNow(_dir)) {
        // 今天已经成功更新过，或今天失败过但还没到 2 小时退避期：不联网，直接回调当前值。
        if (self.onSyncDone) self.onSyncDone([self activePrice], nil);
        return;
    }
    [self syncWithRoute:route calendar:cal];
}

- (void)syncWithRoute:(DeskModelRoute *)route calendar:(DeskHolidayCalendar *)cal {
    if (_syncing) return;
    _syncing = YES;
    _lastError = nil;
    DeskOilRecordAttempt(_dir, NO);    // 先记一次尝试：中途崩了也不会被当成「今天没试过」
    if (self.onLog) self.onLog(@"开始更新上海 92 号汽油");
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf runSyncWithRoute:route calendar:cal];
    });
}

@end
