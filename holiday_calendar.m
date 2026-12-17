#import "holiday_calendar.h"
#import "model_client.h"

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
static BOOL KeyOfString(NSString *s, NSInteger *out) {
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
    // 内置表对象完全不可变（全 readonly 属性 + init 内建私有集合，查询方法纯读）。
    // 缓存为单例：悬停浮层 0.3s 轮询会反复调用本函数，原来每次都 alloc + 排序 + 展开日期键建 NSSet。
    // 语义等价——所有调用方（activeCalendarForYear / 缓存校验 / 模型校验）只读，不改内容。
    static DeskHolidayCalendar *s2026 = nil;
    static DeskHolidayCalendar *s2027 = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        s2026 = [[DeskHolidayCalendar alloc] initWithYear:2026 holidays:@[
            H(@"元旦", 20260101, 20260103), H(@"春节", 20260215, 20260223),
            H(@"清明节", 20260404, 20260406), H(@"劳动节", 20260501, 20260505),
            H(@"端午节", 20260619, 20260621), H(@"中秋节", 20260925, 20260927),
            H(@"国庆节", 20261001, 20261007),
        ] swapWorkdayKeys:@[@20260104, @20260214, @20260228, @20260509, @20260920, @20261010]
            source:@"builtin" syncedAt:nil];
        s2027 = [[DeskHolidayCalendar alloc] initWithYear:2027 holidays:@[
            H(@"元旦", 20270101, 20270103), H(@"春节", 20270205, 20270213),
            H(@"清明节", 20270403, 20270405), H(@"劳动节", 20270501, 20270505),
            H(@"端午节", 20270609, 20270609), H(@"中秋节", 20270915, 20270915),
            H(@"国庆节", 20271001, 20271007),
        ] swapWorkdayKeys:@[@20270131, @20270214, @20270508, @20270926, @20271009]
            source:@"builtin" syncedAt:nil];
    });
    if (year == 2026) return s2026;
    if (year == 2027) return s2027;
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
    NSMutableSet *swapSeen = [NSMutableSet set];
    for (NSNumber *k in cal.swapWorkdayKeys) {
        NSInteger key = k.integerValue;
        if (key / 10000 != y) FAIL(@"调休班跨年");
        if ([swapSeen containsObject:k]) FAIL(@"调休班重复");
        [swapSeen addObject:k];
        NSInteger w = [HolidayUTC() component:NSCalendarUnitWeekday fromDate:DateOfKey(key)];
        if (w != 1 && w != 7) FAIL(@"调休班落在工作日");
        if ([seen containsObject:k]) FAIL(@"调休班与假日重叠");
    }
    return YES;
#undef FAIL
}

#pragma mark - 模型通道

NSArray<NSDictionary *> *DeskHolidayMessages(NSInteger year) {
    NSString *sys = @"你是节假日数据接口。只输出一个 JSON 对象，不要输出解释、前后缀或 Markdown 代码围栏。";
    NSString *user = [NSString stringWithFormat:
        @"按国务院办公厅公布的《关于%ld年部分节假日安排的通知》，输出%ld年全年法定节假日放假区间与调休上班日。"
        @"JSON 格式（示例仅示意格式）：{\"year\":%ld,\"holidays\":[{\"name\":\"元旦\",\"start\":\"%ld-01-01\",\"end\":\"%ld-01-03\"}],"
        @"\"workdays\":[\"%ld-01-04\"]}。"
        @"holidays 必须覆盖元旦、春节、清明节、劳动节、端午节、中秋节、国庆节；"
        @"workdays 只列调休上班的周六/周日日期；日期一律 YYYY-MM-DD；没有调休的假日不要编造上班日。",
        (long)year, (long)year, (long)year, (long)year, (long)year, (long)year];
    return @[ @{@"role": @"system", @"content": sys}, @{@"role": @"user", @"content": user} ];
}

// 键集合按升序排成「yyyy-MM-dd、…」，错误文案里指出具体差异日期
static NSString *SortedKeyList(NSSet<NSNumber *> *keys) {
    NSArray *sorted = [keys.allObjects sortedArrayUsingSelector:@selector(compare:)];
    NSMutableArray *parts = [NSMutableArray array];
    for (NSNumber *k in sorted) [parts addObject:StringOfKey(k.integerValue)];
    return [parts componentsJoinedByString:@"、"];
}

// 内置权威语义闸：把假日块展开成「天 key 集合」与内置官方表比对，忽略名字与块切分差异
//（模型答「国庆」而非「国庆节」、或把春节拆成两块，只要日期集合一致就判等）；调休键集合同理。
// 拦「假日全对但漏调休」这类过硬校验却计薪错误的毒日历——模型正文与缓存加载共用此闸。
static BOOL HolidayMatchesBuiltin(DeskHolidayCalendar *cal, DeskHolidayCalendar *builtin,
                                  NSError **err) {
    NSMutableSet<NSNumber *> *mine = [NSMutableSet set], *official = [NSMutableSet set];
    for (DeskHoliday *h in cal.holidays) [mine addObjectsFromArray:ExpandKeys(h.startKey, h.endKey)];
    for (DeskHoliday *h in builtin.holidays) [official addObjectsFromArray:ExpandKeys(h.startKey, h.endKey)];
    NSMutableSet *holMissing = [official mutableCopy]; [holMissing minusSet:mine];
    NSMutableSet *holExtra = [mine mutableCopy]; [holExtra minusSet:official];
    NSMutableSet *mySwaps = [NSMutableSet setWithArray:cal.swapWorkdayKeys];
    NSMutableSet *officialSwaps = [NSMutableSet setWithArray:builtin.swapWorkdayKeys];
    NSMutableSet *swapMissing = [officialSwaps mutableCopy]; [swapMissing minusSet:mySwaps];
    NSMutableSet *swapExtra = [mySwaps mutableCopy]; [swapExtra minusSet:officialSwaps];
    if (holMissing.count == 0 && holExtra.count == 0 &&
        swapMissing.count == 0 && swapExtra.count == 0) return YES;
    NSMutableArray *parts = [NSMutableArray array];
    if (holMissing.count > 0) {
        [parts addObject:[NSString stringWithFormat:@"假日缺 %lu 天（%@）",
                          (unsigned long)holMissing.count, SortedKeyList(holMissing)]];
    }
    if (holExtra.count > 0) {
        [parts addObject:[NSString stringWithFormat:@"假日多 %lu 天（%@）",
                          (unsigned long)holExtra.count, SortedKeyList(holExtra)]];
    }
    if (swapMissing.count > 0) {
        [parts addObject:[NSString stringWithFormat:@"调休班缺 %@", SortedKeyList(swapMissing)]];
    }
    if (swapExtra.count > 0) {
        [parts addObject:[NSString stringWithFormat:@"调休班多 %@", SortedKeyList(swapExtra)]];
    }
    if (err) {
        *err = HolidayErr([@"与内置官方表不一致：" stringByAppendingString:
                           [parts componentsJoinedByString:@"；"]]);
    }
    return NO;
}

// 模型正文与缓存文件共用：schema 严格解析 + 硬校验 + 内置表语义闸
static DeskHolidayCalendar *BuildFromDict(NSDictionary *d, NSInteger year, NSString *source,
                                          NSDate *syncedAt, NSError **err) {
#define FAIL(msg) do { if (err) *err = HolidayErr(msg); return nil; } while (0)
    if (![d isKindOfClass:[NSDictionary class]]) FAIL(@"不是 JSON 对象");
    if ([d[@"year"] integerValue] != year) FAIL(@"年份不符");
    NSArray *hs = d[@"holidays"];
    NSArray *ws = d[@"workdays"];
    if (![hs isKindOfClass:[NSArray class]] || ![ws isKindOfClass:[NSArray class]]) FAIL(@"缺 holidays/workdays 数组");
    NSMutableArray<DeskHoliday *> *blocks = [NSMutableArray array];
    for (id h in hs) {
        if (![h isKindOfClass:[NSDictionary class]]) FAIL(@"假日块不是对象");
        NSString *name = h[@"name"];
        if (![name isKindOfClass:[NSString class]] || name.length == 0) FAIL(@"假日缺名字");
        NSInteger a = 0, b = 0;
        if (!KeyOfString(h[@"start"], &a) || !KeyOfString(h[@"end"], &b)) FAIL(@"假日日期非法");
        if (a / 10000 != year || b / 10000 != year || a > b) FAIL(@"假日区间非法");
        [blocks addObject:[[DeskHoliday alloc] initWithName:name startKey:a endKey:b]];
    }
    NSMutableArray<NSNumber *> *swaps = [NSMutableArray array];
    for (id w in ws) {
        NSInteger key = 0;
        if (!KeyOfString(w, &key)) FAIL(@"调休日期非法");
        [swaps addObject:@(key)];
    }
    DeskHolidayCalendar *cal = [[DeskHolidayCalendar alloc] initWithYear:year
        holidays:blocks swapWorkdayKeys:swaps source:source syncedAt:syncedAt];
    if (!DeskHolidayCalendarValid(cal, err)) return nil;
    // 有内置官方表的年份以 builtin 为权威：候选须逐日语义一致才采纳。
    // sync 采纳失败沿用 builtin、毒缓存 LoadCache 失败回退 builtin，一条闸两处生效；
    // 2028+ 无内置表年份不受影响（仍只靠硬校验）。
    DeskHolidayCalendar *builtin = DeskHolidayBuiltinCalendar(year);
    if (builtin && !HolidayMatchesBuiltin(cal, builtin, err)) return nil;
    return cal;
#undef FAIL
}

DeskHolidayCalendar *DeskHolidayParseModelText(NSString *text, NSInteger year, NSError **err) {
    if (![text isKindOfClass:[NSString class]] || text.length == 0) {
        if (err) *err = HolidayErr(@"模型返回空正文");
        return nil;
    }
    NSRange first = [text rangeOfString:@"{"];
    NSRange last = [text rangeOfString:@"}" options:NSBackwardsSearch];
    if (first.location == NSNotFound || last.location == NSNotFound || last.location <= first.location) {
        if (err) *err = HolidayErr(@"正文里没有 JSON 对象");
        return nil;
    }
    NSString *json = [text substringWithRange:NSMakeRange(first.location, last.location - first.location + 1)];
    NSError *jerr = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0 error:&jerr];
    if (!obj) {
        if (err) *err = HolidayErr(@"JSON 解析失败");
        return nil;
    }
    return BuildFromDict(obj, year, @"model", [NSDate date], err);
}

#pragma mark - 缓存

NSString *DeskHolidayCachePath(NSString *dir, NSInteger year) {
    return [dir stringByAppendingPathComponent:[NSString stringWithFormat:@"holidays-%ld.json", (long)year]];
}

BOOL DeskHolidaySaveCache(DeskHolidayCalendar *cal, NSString *dir, NSError **err) {
    NSMutableArray *hs = [NSMutableArray array];
    for (DeskHoliday *h in cal.holidays) {
        [hs addObject:@{@"name": h.name, @"start": StringOfKey(h.startKey), @"end": StringOfKey(h.endKey)}];
    }
    NSMutableArray *ws = [NSMutableArray array];
    for (NSNumber *k in cal.swapWorkdayKeys) [ws addObject:StringOfKey(k.integerValue)];
    NSMutableDictionary *d = [@{@"year": @(cal.year), @"source": cal.source,
                                @"holidays": hs, @"workdays": ws} mutableCopy];
    if (cal.syncedAt) d[@"syncedAt"] = [[NSISO8601DateFormatter new] stringFromDate:cal.syncedAt];
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:NSJSONWritingPrettyPrinted error:err];
    if (!data) return NO;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                   withIntermediateDirectories:YES attributes:nil error:err]) return NO;
    return [data writeToFile:DeskHolidayCachePath(dir, cal.year) options:NSDataWritingAtomic error:err];
}

DeskHolidayCalendar *DeskHolidayLoadCache(NSInteger year, NSString *dir) {
    NSData *data = [NSData dataWithContentsOfFile:DeskHolidayCachePath(dir, year)];
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    NSString *source = [obj[@"source"] isKindOfClass:[NSString class]] ? obj[@"source"] : @"model";
    NSDate *at = nil;
    if ([obj[@"syncedAt"] isKindOfClass:[NSString class]]) {
        at = [[NSISO8601DateFormatter new] dateFromString:obj[@"syncedAt"]];
    }
    return BuildFromDict(obj, year, source, at, NULL);
}

#pragma mark - 同步编排

@implementation DeskHolidaySync {
    NSString *_dir;
    NSMutableDictionary<NSNumber *, DeskHolidayCalendar *> *_memory;
    BOOL _syncing;
    NSError *_lastError;
}
- (instancetype)initWithCacheDir:(NSString *)dir {
    if ((self = [super init])) {
        _dir = [dir copy];
        _memory = [NSMutableDictionary dictionary];
    }
    return self;
}
- (BOOL)isSyncing { return _syncing; }
- (NSError *)lastError { return _lastError; }

- (DeskHolidayCalendar *)activeCalendarForYear:(NSInteger)year {
    // 有官方内置表的年份以 builtin 为权威（忽略模型缓存，避免毒缓存/过期模型答案盖过官方表）
    DeskHolidayCalendar *builtin = DeskHolidayBuiltinCalendar(year);
    if (builtin) return builtin;
    DeskHolidayCalendar *cal = _memory[@(year)];
    if (cal) return cal;
    cal = DeskHolidayLoadCache(year, _dir);
    if (cal) { _memory[@(year)] = cal; return cal; }
    return nil;
}

- (void)finishYear:(NSInteger)year calendar:(DeskHolidayCalendar *)cal error:(NSError *)err {
    _syncing = NO;
    _lastError = err;
    if (self.onLog) {
        if (err) self.onLog([NSString stringWithFormat:@"%ld 同步失败：%@（沿用 %@）",
                             (long)year, err.localizedDescription, cal.source ?: @"纯周末口径"]);
        else self.onLog([NSString stringWithFormat:@"%ld 同步成功：%lu 块假日 %ld 天假 %lu 个调休班",
                         (long)year, (unsigned long)cal.holidays.count,
                         (long)cal.totalHolidayDays, (unsigned long)cal.swapWorkdayKeys.count]);
    }
    if (self.onSyncDone) self.onSyncDone(cal, err);
}

- (void)syncYear:(NSInteger)year route:(DeskModelRoute *)route {
    if (_syncing) {
        if (self.onLog) self.onLog(@"同步进行中，忽略重复请求");
        return;
    }
    _syncing = YES;
    _lastError = nil;
    // 有内置官方核对表的年份（2026/2027）以 builtin 为权威：直接采用，不调模型。
    // 思考型模型背固定官方表又慢（30s 超时）又费 token（空正文）又易漏日期，对已有官方表的年份纯属冗余失败源。
    // 模型同步只服务无内置表的年份（2028+）。
    DeskHolidayCalendar *builtin = DeskHolidayBuiltinCalendar(year);
    if (builtin) {
        _memory[@(year)] = builtin;
        if (self.onLog) self.onLog([NSString stringWithFormat:@"%ld 有内置官方表，直接采用（不调模型）", (long)year]);
        [self finishYear:year calendar:builtin error:nil];
        return;
    }
    if (!route) {
        NSError *e = [NSError errorWithDomain:DeskModelClientErrorDomain()
                                         code:DeskModelClientErrorNotConfigured
                                     userInfo:@{NSLocalizedDescriptionKey: @"默认模型未配置 API Key"}];
        [self finishYear:year calendar:[self activeCalendarForYear:year] error:e];
        return;
    }
    if (self.onLog) self.onLog([NSString stringWithFormat:@"%ld 开始同步（%@ · %@）",
                                (long)year, route.providerName, route.model]);
    __weak typeof(self) weakSelf = self;
    // 思考型模型（如 MiniMax-M3.1-Flash）会把大量 token 花在推理上，2048 常返回空正文
    // （finish_reason=length → 「响应缺少 message.content」）。留足推理+JSON 输出头量。
    [DeskModelClient chatWithRoute:route messages:DeskHolidayMessages(year) maxTokens:8192
                            source:@"节假日同步"
                         completion:^(NSString *text, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *parseErr = nil;
        DeskHolidayCalendar *cal = err ? nil : DeskHolidayParseModelText(text, year, &parseErr);
        if (cal) {
            NSError *saveErr = nil;
            if (!DeskHolidaySaveCache(cal, strongSelf->_dir, &saveErr) && strongSelf.onLog) {
                strongSelf.onLog([NSString stringWithFormat:@"缓存写入失败（仍采纳内存）：%@",
                                  saveErr.localizedDescription]);
            }
            strongSelf->_memory[@(year)] = cal;
            [strongSelf finishYear:year calendar:cal error:nil];
        } else {
            [strongSelf finishYear:year calendar:[strongSelf activeCalendarForYear:year]
                             error:err ?: parseErr];
        }
    }];
}
@end
