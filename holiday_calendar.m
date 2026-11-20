#import "holiday_calendar.h"

NSInteger DeskDayKey(NSInteger y, NSInteger m, NSInteger d) { return y * 10000 + m * 100 + d; }

static NSString *HolidayErrDomain(void) { return @"DeskHoliday"; }
static NSError *HolidayErr(NSString *msg) {
    return [NSError errorWithDomain:HolidayErrDomain() code:1
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static NSCalendar *HolidayUTC(void) {
    static NSCalendar *cal;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    });
    return cal;
}

static NSDate *DateOfKey(NSInteger key) {
    NSDateComponents *dc = [NSDateComponents new];
    dc.year = key / 10000; dc.month = (key / 100) % 100; dc.day = key % 100;
    return [HolidayUTC() dateFromComponents:dc];
}

static NSInteger KeyOfDate(NSDate *date) {
    NSDateComponents *c = [HolidayUTC() components:(NSCalendarUnitYear | NSCalendarUnitMonth |
                                                    NSCalendarUnitDay) fromDate:date];
    return DeskDayKey(c.year, c.month, c.day);
}

static NSString *StringOfKey(NSInteger key) {
    return [NSString stringWithFormat:@"%04ld-%02ld-%02ld",
            (long)(key / 10000), (long)((key / 100) % 100), (long)(key % 100)];
}

// 严格 yyyy-MM-dd：非零填充、真实日期（2/30 拒绝）
// Task 2 的模型输出解析才会调用它，先标 unused 免得 -Werror 拦下本任务的编译
static BOOL __attribute__((unused)) KeyOfString(NSString *s, NSInteger *out) {
    if (![s isKindOfClass:[NSString class]] || s.length != 10) return NO;
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    df.dateFormat = @"yyyy-MM-dd";
    df.lenient = NO;
    NSDate *d = [df dateFromString:s];
    if (!d) return NO;
    NSInteger key = KeyOfDate(d);
    if (![StringOfKey(key) isEqualToString:s]) return NO;
    if (out) *out = key;
    return YES;
}

static NSArray<NSNumber *> *ExpandKeys(NSInteger startKey, NSInteger endKey) {
    NSMutableArray *keys = [NSMutableArray array];
    NSDate *d = DateOfKey(startKey), *end = DateOfKey(endKey);
    if (!d || !end || [end timeIntervalSinceDate:d] < 0) return keys;
    while ([d timeIntervalSinceDate:end] <= 0 && keys.count < 40) {
        [keys addObject:@(KeyOfDate(d))];
        d = [HolidayUTC() dateByAddingUnit:NSCalendarUnitDay value:1 toDate:d options:0];
        if (!d) break;
    }
    return keys;
}

@implementation DeskHoliday
- (instancetype)initWithName:(NSString *)name startKey:(NSInteger)startKey endKey:(NSInteger)endKey {
    if ((self = [super init])) {
        _name = [name copy];
        _startKey = startKey;
        _endKey = endKey;
        _days = (NSInteger)ExpandKeys(startKey, endKey).count;
    }
    return self;
}
@end

@implementation DeskHolidayCalendar {
    NSSet<NSNumber *> *_holidayKeys;
    NSSet<NSNumber *> *_swapKeys;
}
- (instancetype)initWithYear:(NSInteger)year holidays:(NSArray<DeskHoliday *> *)holidays
             swapWorkdayKeys:(NSArray<NSNumber *> *)swapKeys source:(NSString *)source
                    syncedAt:(NSDate *)syncedAt {
    if ((self = [super init])) {
        _year = year;
        _holidays = [holidays sortedArrayUsingComparator:^NSComparisonResult(DeskHoliday *a, DeskHoliday *b) {
            return a.startKey < b.startKey ? NSOrderedAscending : NSOrderedDescending;
        }];
        _swapWorkdayKeys = [swapKeys sortedArrayUsingSelector:@selector(compare:)];
        _source = [source copy];
        _syncedAt = syncedAt;
        NSMutableSet *hk = [NSMutableSet set];
        NSInteger total = 0;
        for (DeskHoliday *h in _holidays) {
            [hk addObjectsFromArray:ExpandKeys(h.startKey, h.endKey)];
            total += h.days;
        }
        _holidayKeys = hk;
        _totalHolidayDays = total;
        _swapKeys = [NSSet setWithArray:_swapWorkdayKeys];
    }
    return self;
}
- (BOOL)isHolidayKey:(NSInteger)dayKey {
    return dayKey / 10000 == _year && [_holidayKeys containsObject:@(dayKey)];
}
- (BOOL)isSwapWorkdayKey:(NSInteger)dayKey {
    return dayKey / 10000 == _year && [_swapKeys containsObject:@(dayKey)];
}
- (NSInteger)holidayIndexForKey:(NSInteger)dayKey {
    if (dayKey / 10000 != _year) return -1;
    for (NSInteger i = 0; i < (NSInteger)_holidays.count; i++) {
        DeskHoliday *h = _holidays[i];
        if (dayKey >= h.startKey && dayKey <= h.endKey) return i;
    }
    return -1;
}
@end

static DeskHoliday *H(NSString *name, NSInteger start, NSInteger end) {
    return [[DeskHoliday alloc] initWithName:name startKey:start endKey:end];
}

DeskHolidayCalendar *DeskHolidayBuiltinCalendar(NSInteger year) {
    if (year == 2026) {
        return [[DeskHolidayCalendar alloc] initWithYear:2026 holidays:@[
            H(@"元旦", 20260101, 20260103), H(@"春节", 20260215, 20260223),
            H(@"清明节", 20260404, 20260406), H(@"劳动节", 20260501, 20260505),
            H(@"端午节", 20260619, 20260621), H(@"中秋节", 20260925, 20260927),
            H(@"国庆节", 20261001, 20261007),
        ] swapWorkdayKeys:@[@20260104, @20260214, @20260228, @20260509, @20260920, @20261010]
            source:@"builtin" syncedAt:nil];
    }
    if (year == 2027) {
        return [[DeskHolidayCalendar alloc] initWithYear:2027 holidays:@[
            H(@"元旦", 20270101, 20270103), H(@"春节", 20270205, 20270213),
            H(@"清明节", 20270403, 20270405), H(@"劳动节", 20270501, 20270505),
            H(@"端午节", 20270609, 20270609), H(@"中秋节", 20270915, 20270915),
            H(@"国庆节", 20271001, 20271007),
        ] swapWorkdayKeys:@[@20270131, @20270214, @20270508, @20270926, @20271009]
            source:@"builtin" syncedAt:nil];
    }
    return nil;
}

BOOL DeskHolidayCalendarValid(DeskHolidayCalendar *cal, NSError **err) {
#define FAIL(msg) do { if (err) *err = HolidayErr(msg); return NO; } while (0)
    if (!cal) FAIL(@"日历为空");
    if (cal.year < 2020 || cal.year > 2100) FAIL(@"年份越界");
    NSInteger y = cal.year;
    if (cal.holidays.count < 5 || cal.holidays.count > 9) FAIL(@"假日块数不在 5–9");
    NSInteger sumDays = 0;
    NSMutableSet *seen = [NSMutableSet set];
    BOOL springOK = NO, qingmingOK = NO;
    for (DeskHoliday *h in cal.holidays) {
        if (h.name.length == 0) FAIL(@"假日缺名字");
        if (h.startKey / 10000 != y || h.endKey / 10000 != y) FAIL(@"假日跨年");
        if (h.startKey > h.endKey) FAIL(@"假日区间倒置");
        if (h.days < 1 || h.days > 10) FAIL(@"单块假日天数不在 1–10");
        NSArray *keys = ExpandKeys(h.startKey, h.endKey);
        for (NSNumber *k in keys) {
            if ([seen containsObject:k]) FAIL(@"假日块重叠");
            [seen addObject:k];
        }
        sumDays += h.days;
        if (h.days >= 4 && h.startKey >= DeskDayKey(y, 1, 20) && h.startKey <= DeskDayKey(y, 2, 20)) springOK = YES;
        if (h.startKey <= DeskDayKey(y, 4, 6) && h.endKey >= DeskDayKey(y, 4, 3)) qingmingOK = YES;
    }
    if (sumDays != cal.totalHolidayDays) FAIL(@"假日天数不自洽");
    if (sumDays < 20 || sumDays > 35) FAIL(@"全年假日天数不在 20–35");
    if (![seen containsObject:@(DeskDayKey(y, 1, 1))]) FAIL(@"缺元旦锚点");
    if (![seen containsObject:@(DeskDayKey(y, 5, 1))]) FAIL(@"缺劳动节锚点");
    for (NSInteger d = 1; d <= 3; d++) {
        if (![seen containsObject:@(DeskDayKey(y, 10, d))]) FAIL(@"缺国庆锚点");
    }
    if (!springOK) FAIL(@"缺春节块（1/20–2/20 间 ≥4 天）");
    if (!qingmingOK) FAIL(@"缺清明假日（4/3–4/6 窗口）");
    if (cal.swapWorkdayKeys.count < 2 || cal.swapWorkdayKeys.count > 10) FAIL(@"调休天数不在 2–10");
    for (NSNumber *k in cal.swapWorkdayKeys) {
        NSInteger key = k.integerValue;
        if (key / 10000 != y) FAIL(@"调休班跨年");
        NSInteger w = [HolidayUTC() component:NSCalendarUnitWeekday fromDate:DateOfKey(key)];
        if (w != 1 && w != 7) FAIL(@"调休班落在工作日");
        if ([seen containsObject:k]) FAIL(@"调休班与假日重叠");
    }
    return YES;
#undef FAIL
}