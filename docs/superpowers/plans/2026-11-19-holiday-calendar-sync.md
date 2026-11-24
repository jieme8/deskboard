# 金钱计数器节假日日历（模型同步 + 缓存 + 手动同步 + 悬停明细）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 金钱计数器按真实法定节假日/调休计薪：启动时经模型同步当年节假日并缓存覆盖，菜单提供手动同步按钮，悬停浮层展示今年节假日全景。

**Architecture:** 新增 `holiday_calendar.h/.m`（纯 Foundation）：内置 2026/2027 官方核对表兜底 + 模型严格 JSON 解析 + 硬校验 + 按年缓存 + `DeskHolidaySync` 编排（active = 内存→缓存→内置→nil）。`payclock` 增加可注入日历的计算口；`pay_view` 悬停浮层加节假日区；`main.m` 负责启动同步、菜单按钮、跨年重取。

**Tech Stack:** Objective-C / Foundation / AppKit，clang（build.sh pick_sdk），Python3（仅金标准向量生成，运行时不调用）。

**Spec:** 本文件「需求」节（用户 2026-11-19 会话原话摘要，无独立 spec 文档）。

## 需求（用户原话摘要）

1. 每次软件启动时通过模型获取**今年**的节假日及调休信息（只取当年：2026-12-31 取 2026，2027-01-01 取 2027）。
2. 本地缓存；下次打开软件获取最新的**覆盖**本地缓存。
3. 一个**手动同步**最新节假日信息的按钮。
4. 鼠标移上去显示**今年的节假日信息**（详细）。
5. 计薪口径（已拍板）：**带薪，逐秒进账**——法定假日和上班一样 08:30–17:00 逐秒进账（午休照冻结），药丸「法定假日」；调休上班的周末按正常工作日逐秒进账，药丸「调休上班」。

## 计薪公式（关键，已用 2026-02/10 月验算）

- **计薪日** = 周一至周五 ∪ 调休上班日（假日落在周一~周五**照薪**；落在周末**不计**，本来就是休息日）。
- **出勤工作日**（卡面"本月工作日"展示用）=（周一至周五 − 法定假日）∪ 调休上班日。
- **日薪 = 月薪 ÷ 当月计薪天数**（不是 ÷ 出勤天数！否则假日双薪，月底总额 > 月薪）。
- `totalEarned = 已过去计薪天数 × 日薪 + todayEarned`；`yearEarned = (month−1) × 月薪 + totalEarned`。月底总额恰好 = 月薪。
- 验算 2026-10：周一~五 22 天 + 调休 10/10 = 计薪 23 天，日薪 13045/23 = 567.17；出勤 22−5+1 = 18 天。2026-02：计薪 20+2 = 22，日薪 592.95；出勤 20−6+2 = 16。

## Global Constraints

- 月薪 13045（`kDeskPayMonthlySalary`）；08:30–17:00 累计、11:00–11:30 冻结、全天有效 28800 秒。
- 只取当年；同步失败/无 Key/校验不过 → 沿用 缓存→内置表→纯周末（nil 日历 = 历史口径），绝不采纳未校验数据。
- 计算纯 Foundation、不读时钟（`now`/`todayKey` 由调用方注入）；视图不做时间计算。
- 模型参数只从 `DeskModelConfig.activeRoute` 取、只走 `DeskModelClient`；Key 不进日志不上屏。
- `DeskPaySnapshot` 是 C struct，ARC 下**不许加 ObjC 指针字段**（holidayIndex 用 NSInteger）。
- 编译 `-Wall -Werror`、macOS 13+；新 .m 必须挂进 build.sh 的 syntax 行、主链接行、相关工具行。
- 文案中文；药丸不含时间数字（verify_pay 有断言）；金额千分位两位小数。
- 不新增第三方依赖。

## 官方数据（已核对，内置表与 Python 生成器都用这份）

2026（国办 2025-11-04 发布）：元旦 1/1–1/3；春节 2/15–2/23；清明 4/4–4/6；劳动节 5/1–5/5；端午 6/19–6/21；中秋 9/25–9/27；国庆 10/1–10/7。调休上班：1/4、2/14、2/28、5/9、9/20、10/10（6 天，全周末）。假日共 33 天。
2027（国办发明电〔2026〕10号，2026-11-05 发布）：元旦 1/1–1/3；春节 2/5–2/13；清明 4/3–4/5；劳动节 5/1–5/5；端午 6/9（1 天）；中秋 9/15（1 天）；国庆 10/1–10/7。调休上班：1/31、2/14、5/8、9/26、10/9（5 天，全周末）。假日共 29 天。

## 文件结构

| 文件 | 责任 |
|---|---|
| `holiday_calendar.h/.m`（新建） | 数据模型 + 内置表 + 硬校验 + 模型 prompt/解析 + 缓存 IO + DeskHolidaySync |
| `payclock.h/.m`（改） | 日历感知计算：新相位 Holiday、调休标记、计薪天数口径 |
| `pay_view.h/.m`（改） | 悬停浮层节假日区（动态高度）、药丸/底行新文案、假日金色 |
| `main.m`（改） | 启动同步、菜单按钮+状态行、跨年重取、4 处计算口注入日历、hover 喂数据 |
| `tools/verify_holidays.m`（新建） | 数据层/校验/解析/缓存/同步编排断言（不联网） |
| `tools/try_holidays.m`（新建） | CLI：status/builtin/sync（sync 真实联网，手动跑） |
| `tools/gen_pay_vectors.py`（新建） | 独立 Python 实现，再生 `mock/pay_vectors.json` |
| `tools/verify_pay.m`（改） | 注入日历对账 + 新字段/新不变量 + 悬停节假日断言 |
| `tools/preview_pay.m`（改） | 7 相位 × 4 外观 + 带日历的悬停图 |
| `build.sh`（改） | 新文件挂线 + verify_holidays/try_holidays 目标 + --check 串跑 |
| `README.md`（改） | 模块与工具文档 |

**已知基线问题：** `tools/verify_pay.m:212` 断言悬停尺寸 260×**98**，但 `pay_view.m:7` 常量是 260×**92**——基线 `--check` 可能在这一条上红。以 pay_view.m 为准，Task 4 用 `sizeForCalendar:` 断言替换掉它。Task 1 先跑基线记录结果；若挂在**别处**，停下来报告。

---

### Task 1: holiday_calendar 数据层（模型 + 内置表 + 硬校验）+ verify_holidays

**Files:**
- Create: `holiday_calendar.h`, `holiday_calendar.m`
- Create: `tools/verify_holidays.m`
- Modify: `build.sh`（工具目标 + --check；主链接行 Task 5 再挂）

**Interfaces:**
- Consumes: 无（纯 Foundation；`model_config.h` 仅取类型声明，Task 2 才用 networking）
- Produces（后续任务全部依赖这些签名）:
  - `NSInteger DeskDayKey(NSInteger y, NSInteger m, NSInteger d)` → 20261001
  - `DeskHoliday`：`name` / `startKey` / `endKey` / `days`（readonly），`initWithName:startKey:endKey:`
  - `DeskHolidayCalendar`：`year` / `holidays` / `swapWorkdayKeys`（升序 NSNumber）/ `source`（"builtin"/"model"）/ `syncedAt` / `totalHolidayDays`；`initWithYear:holidays:swapWorkdayKeys:source:syncedAt:`；`isHolidayKey:` / `isSwapWorkdayKey:`（年份不符一律 NO）/ `holidayIndexForKey:`（未命中 -1）
  - `DeskHolidayCalendar *_Nullable DeskHolidayBuiltinCalendar(NSInteger year)`（2026/2027，其他 nil）
  - `BOOL DeskHolidayCalendarValid(DeskHolidayCalendar *cal, NSError **err)`

- [ ] **Step 1: 跑基线，记录结果**

Run: `./build.sh --check 2>&1 | tail -20`
Expected: 除「明细尺寸 260×98」外全绿（该条 Task 4 处理）。挂在别处 → 停下报告。

- [ ] **Step 2: 写失败测试 `tools/verify_holidays.m`**

完整文件（Check 模式与 verify_pay 一致）：

```objc
// 节假日日历断言：内置表对账官方通知、硬校验负向对照、查询口径。不联网。
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"

static int gFail = 0, gPass = 0;
static void Check(BOOL ok, NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (ok) gPass++; else { gFail++; fprintf(stderr, "  ✗ %s\n", msg.UTF8String); }
}

int main(void) {
    @autoreleasepool {
        // —— 内置 2026：逐字对账官方通知 ——
        DeskHolidayCalendar *c26 = DeskHolidayBuiltinCalendar(2026);
        Check(c26 != nil, @"2026 内置表存在");
        Check(c26.holidays.count == 7, @"2026 七个假日块");
        Check(c26.totalHolidayDays == 33, @"2026 假日共 33 天");
        Check(c26.swapWorkdayKeys.count == 6, @"2026 六个调休班");
        Check([c26 isHolidayKey:20261001], @"10/1 是假日");
        Check([c26 isHolidayKey:20260217], @"2/17 春节是假日");
        Check([c26 isSwapWorkdayKey:20261010], @"10/10 周六调休上班");
        Check([c26 isSwapWorkdayKey:20260920], @"9/20 周日调休上班");
        Check(![c26 isHolidayKey:20261119], @"11/19 不是假日");
        Check(![c26 isSwapWorkdayKey:20261119], @"11/19 不是调休班");
        Check([c26 holidayIndexForKey:20261001] == 6, @"国庆是第 7 块（index 6）");
        Check([c26 holidayIndexForKey:20261119] == -1, @"非假日 index -1");
        Check(![c26 isHolidayKey:20271001], @"年份不符一律 NO");
        Check([c26.holidays[1].name isEqualToString:@"春节"] &&
              c26.holidays[1].startKey == 20260215 && c26.holidays[1].endKey == 20260223 &&
              c26.holidays[1].days == 9, @"春节块 2/15–2/23 共 9 天");
        Check(DeskHolidayCalendarValid(c26, NULL), @"2026 内置表过硬校验");

        // —— 内置 2027 ——
        DeskHolidayCalendar *c27 = DeskHolidayBuiltinCalendar(2027);
        Check(c27 != nil && c27.holidays.count == 7, @"2027 七个假日块");
        Check(c27.totalHolidayDays == 29, @"2027 假日共 29 天");
        Check(c27.swapWorkdayKeys.count == 5, @"2027 五个调休班");
        Check([c27 isHolidayKey:20270609] && c27.holidays[4].days == 1, @"2027 端午单日 6/9");
        Check([c27 isHolidayKey:20270205], @"2027 除夕 2/5 是假日");
        Check([c27 isSwapWorkdayKey:20270131], @"2027 1/31 周日调休上班");
        Check(DeskHolidayCalendarValid(c27, NULL), @"2027 内置表过硬校验");
        Check(DeskHolidayBuiltinCalendar(2028) == nil, @"2028 无内置表");
        Check(DeskHolidayBuiltinCalendar(2025) == nil, @"2025 无内置表");

        // —— 调休必须全是周末（独立 weekday 复算）——
        NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
        for (DeskHolidayCalendar *c in @[c26, c27]) {
            for (NSNumber *k in c.swapWorkdayKeys) {
                NSDateComponents *dc = [NSDateComponents new];
                dc.year = k.integerValue / 10000; dc.month = (k.integerValue / 100) % 100; dc.day = k.integerValue % 100;
                NSInteger w = [cal component:NSCalendarUnitWeekday fromDate:[cal dateFromComponents:dc]];
                Check(w == 1 || w == 7, @"%ld 调休班必须是周末（weekday=%ld）", (long)k.integerValue, (long)w);
            }
        }

        // —— 硬校验负向对照：每一条坏数据都必须被拒绝 ——
        NSError *e = nil;
        DeskHolidayCalendar *badWed = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:@[@20261014] source:@"model" syncedAt:nil]; // 10/14 周三
        Check(!DeskHolidayCalendarValid(badWed, &e), @"周三调休必须拒绝");
        NSMutableArray *noGuoqing = [c26.holidays mutableCopy];
        [noGuoqing removeLastObject];
        DeskHolidayCalendar *badAnchor = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:noGuoqing swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        Check(!DeskHolidayCalendarValid(badAnchor, NULL), @"缺国庆锚点必须拒绝");
        NSMutableArray *noSpring = [c26.holidays mutableCopy];
        [noSpring removeObjectAtIndex:1];
        DeskHolidayCalendar *badSpring = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:noSpring swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        Check(!DeskHolidayCalendarValid(badSpring, NULL), @"缺春节块必须拒绝");
        DeskHolidayCalendar *badOverlap = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:@[@20261001] source:@"model" syncedAt:nil];
        Check(!DeskHolidayCalendarValid(badOverlap, NULL), @"假日与调休重叠必须拒绝");
        DeskHolidayCalendar *badYear = [[DeskHolidayCalendar alloc] initWithYear:2025
            holidays:c26.holidays swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        Check(!DeskHolidayCalendarValid(badYear, NULL), @"年份不符必须拒绝");
        DeskHolidayCalendar *badFew = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:@[c26.holidays[0]] swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        Check(!DeskHolidayCalendarValid(badFew, NULL), @"块数/天数不足必须拒绝");

        printf("verify_holidays: %d 通过, %d 失败\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
```

- [ ] **Step 3: 挂 build.sh 工具目标，跑测试确认失败**

`build.sh` 在 try_models 目标后（`tools/try_models.m model_config.m model_client.m` 那行之后）加：

```bash
  # 节假日日历：内置表/硬校验/查询口径断言（不联网）
  clang "${BASE[@]}" -framework Foundation \
        -o "$BUILD_DIR/tools/verify_holidays" tools/verify_holidays.m holiday_calendar.m model_config.m model_client.m
```

Run: `./build.sh --tools && ./build/tools/verify_holidays`
Expected: 编译失败（holiday_calendar.h 不存在）——这就是失败测试。

- [ ] **Step 4: 写 `holiday_calendar.h`**

```objc
// 节假日日历：法定节假日放假区间 + 调休上班日。纯 Foundation，不读时钟、不碰 AppKit。
// 数据三层：模型同步（启动/手动）→ 本机缓存 Holidays/holidays-<year>.json → 内置官方核对表（2026/2027）。
// 模型输出一律过 DeskHolidayCalendarValid 硬校验，不过不采纳。
#import <Foundation/Foundation.h>
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

NSInteger DeskDayKey(NSInteger year, NSInteger month, NSInteger day);   // 20261001

@interface DeskHoliday : NSObject
@property (nonatomic, readonly, copy) NSString *name;      // "国庆节"
@property (nonatomic, readonly) NSInteger startKey;        // 20261001
@property (nonatomic, readonly) NSInteger endKey;          // 20261007
@property (nonatomic, readonly) NSInteger days;            // 由区间展开计算
- (instancetype)initWithName:(NSString *)name startKey:(NSInteger)startKey endKey:(NSInteger)endKey;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface DeskHolidayCalendar : NSObject
@property (nonatomic, readonly) NSInteger year;
@property (nonatomic, readonly, copy) NSArray<DeskHoliday *> *holidays;        // 按 startKey 升序
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *swapWorkdayKeys;    // 升序
@property (nonatomic, readonly, copy) NSString *source;    // "builtin" / "model"
@property (nonatomic, readonly, strong, nullable) NSDate *syncedAt;
@property (nonatomic, readonly) NSInteger totalHolidayDays;
- (instancetype)initWithYear:(NSInteger)year
                    holidays:(NSArray<DeskHoliday *> *)holidays
             swapWorkdayKeys:(NSArray<NSNumber *> *)swapKeys
                      source:(NSString *)source
                    syncedAt:(nullable NSDate *)syncedAt NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (BOOL)isHolidayKey:(NSInteger)dayKey;        // 年份不符一律 NO
- (BOOL)isSwapWorkdayKey:(NSInteger)dayKey;
- (NSInteger)holidayIndexForKey:(NSInteger)dayKey;   // 命中第几块（0 起），未命中 -1
@end

// 内置表：国务院办公厅通知逐字核对（2026：2025-11-04 发布；2027：国办发明电〔2026〕10号）。
DeskHolidayCalendar *_Nullable DeskHolidayBuiltinCalendar(NSInteger year);

// 硬校验：调休必须是周六/周日；锚点 1/1、5/1、10/1–3 必须在假日内；春节 ≥4 天块落在 1/20–2/20；
// 清明窗口 4/3–4/6 有假日；全年假日 20–35 天、调休 2–10 天；假日与调休不重叠；
// 块 5–9 个、每块 1–10 天且同年、块间不重叠。
BOOL DeskHolidayCalendarValid(DeskHolidayCalendar *cal, NSError *_Nullable *_Nullable err);

NS_ASSUME_NONNULL_END
```

（Task 2 会往这个头里追加 prompt/解析/缓存/Sync 声明。）

- [ ] **Step 5: 写 `holiday_calendar.m` 数据层**

```objc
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
```

- [ ] **Step 6: 跑测试确认通过**

Run: `./build.sh --tools && ./build/tools/verify_holidays`
Expected: `verify_holidays: N 通过, 0 失败`，exit 0。

- [ ] **Step 7: Commit**

```bash
git add holiday_calendar.h holiday_calendar.m tools/verify_holidays.m build.sh
git commit -m "节假日日历数据层：内置 2026/2027 官方核对表 + 硬校验 + 断言工具"
```

---

### Task 2: 模型 prompt/解析 + 缓存 IO + DeskHolidaySync + try_holidays

**Files:**
- Modify: `holiday_calendar.h`（追加声明）, `holiday_calendar.m`（追加实现）
- Modify: `tools/verify_holidays.m`（追加断言）
- Create: `tools/try_holidays.m`
- Modify: `build.sh`（try_holidays 目标）

**Interfaces:**
- Consumes: Task 1 全部；`DeskModelClient chatWithRoute:messages:maxTokens:completion:`（completion 主线程）；`DeskModelClientErrorDomain()` / `DeskModelClientErrorNotConfigured`
- Produces:
  - `NSArray<NSDictionary *> *DeskHolidayMessages(NSInteger year)`
  - `DeskHolidayCalendar *_Nullable DeskHolidayParseModelText(NSString *text, NSInteger year, NSError **err)`
  - `NSString *DeskHolidayCachePath(NSString *dir, NSInteger year)`
  - `BOOL DeskHolidaySaveCache(DeskHolidayCalendar *cal, NSString *dir, NSError **err)`
  - `DeskHolidayCalendar *_Nullable DeskHolidayLoadCache(NSInteger year, NSString *dir)`
  - `DeskHolidaySync`：`initWithCacheDir:`；`onLog`；`onSyncDone(DeskHolidayCalendar *_Nullable active, NSError *_Nullable err)`（每次尝试都触发，主线程）；`syncing`（readonly）；`lastError`（readonly）；`activeCalendarForYear:`（内存→缓存→内置→nil，不联网）；`syncYear:route:`（同步中重复调用忽略；route nil → 立即以 NotConfigured 失败回调）

- [ ] **Step 1: 往 verify_holidays.m 追加失败测试**

在 `printf` 汇总行之前插入（`#import "model_client.h"` 加到文件头）：

```objc
        // —— 模型解析：围栏/前后缀容忍，严格 schema ——
        NSString *good = @"```json\n{\"year\":2026,\"holidays\":["
            @"{\"name\":\"元旦\",\"start\":\"2026-01-01\",\"end\":\"2026-01-03\"},"
            @"{\"name\":\"春节\",\"start\":\"2026-02-15\",\"end\":\"2026-02-23\"},"
            @"{\"name\":\"清明节\",\"start\":\"2026-04-04\",\"end\":\"2026-04-06\"},"
            @"{\"name\":\"劳动节\",\"start\":\"2026-05-01\",\"end\":\"2026-05-05\"},"
            @"{\"name\":\"端午节\",\"start\":\"2026-06-19\",\"end\":\"2026-06-21\"},"
            @"{\"name\":\"中秋节\",\"start\":\"2026-09-25\",\"end\":\"2026-09-27\"},"
            @"{\"name\":\"国庆节\",\"start\":\"2026-10-01\",\"end\":\"2026-10-07\"}],"
            @"\"workdays\":[\"2026-01-04\",\"2026-02-14\",\"2026-02-28\",\"2026-05-09\",\"2026-09-20\",\"2026-10-10\"]}\n```";
        DeskHolidayCalendar *parsed = DeskHolidayParseModelText(good, 2026, &e);
        Check(parsed != nil && parsed.holidays.count == 7 && parsed.totalHolidayDays == 33,
              @"带围栏的合法 JSON 应解析成功");
        Check([parsed.source isEqualToString:@"model"] && parsed.syncedAt != nil, @"解析来源=model");
        Check(DeskHolidayParseModelText(good, 2027, NULL) == nil, @"年份不符应拒绝");
        Check(DeskHolidayParseModelText(@"抱歉，我不知道。", 2026, NULL) == nil, @"无 JSON 应拒绝");
        Check(DeskHolidayParseModelText(@"", 2026, NULL) == nil, @"空正文应拒绝");
        Check(DeskHolidayParseModelText(@"{\"year\":2026,\"holidays\":[]}", 2026, NULL) == nil,
              @"缺 workdays 应拒绝");
        NSString *badDate = [good stringByReplacingOccurrencesOfString:@"2026-02-15" withString:@"2026-02-30"];
        Check(DeskHolidayParseModelText(badDate, 2026, NULL) == nil, @"2/30 应拒绝");
        NSString *wedSwap = [good stringByReplacingOccurrencesOfString:@"2026-10-10" withString:@"2026-10-14"];
        Check(DeskHolidayParseModelText(wedSwap, 2026, NULL) == nil, @"模型答周三调休应拒绝");

        // —— prompt 内容 ——
        NSArray *msgs = DeskHolidayMessages(2026);
        Check(msgs.count == 2 && [msgs[0][@"role"] isEqualToString:@"system"], @"prompt 两条消息");
        Check([msgs[1][@"content"] rangeOfString:@"2026"].location != NSNotFound &&
              [msgs[1][@"content"] rangeOfString:@"workdays"].location != NSNotFound, @"prompt 带年份与 schema");

        // —— 缓存往返 / 坏文件 / 错年 ——
        NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                         [NSString stringWithFormat:@"deskboard-holidays-test-%d", getpid()]];
        DeskHolidayCalendar *asModel = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:[NSDate date]];
        Check(DeskHolidaySaveCache(asModel, tmp, &e), @"缓存写入成功");
        DeskHolidayCalendar *loaded = DeskHolidayLoadCache(2026, tmp);
        Check(loaded != nil && loaded.totalHolidayDays == 33 && loaded.swapWorkdayKeys.count == 6 &&
              [loaded.source isEqualToString:@"model"] && loaded.syncedAt != nil, @"缓存往返一致");
        Check(DeskHolidayLoadCache(2027, tmp) == nil, @"错年缓存应 nil");
        [@"不是 JSON" writeToFile:DeskHolidayCachePath(tmp, 2026) atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        Check(DeskHolidayLoadCache(2026, tmp) == nil, @"坏缓存应 nil");
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

        // —— Sync 编排：无 Key 立即失败回调，active 回退内置，不联网 ——
        DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:tmp];
        Check([sync activeCalendarForYear:2026].totalHolidayDays == 33, @"无缓存时 active=内置");
        Check([sync activeCalendarForYear:2028] == nil, @"无内置无缓存年份 active=nil");
        __block BOOL done = NO; __block NSError *gotErr = nil; __block DeskHolidayCalendar *gotCal = nil;
        sync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
            done = YES; gotErr = err; gotCal = active;
        };
        [sync syncYear:2026 route:nil];
        Check(done && gotErr.code == DeskModelClientErrorNotConfigured, @"无 Key 应 NotConfigured 回调");
        Check(gotCal.totalHolidayDays == 33 && !sync.isSyncing, @"失败后 active 仍是内置");
        Check(sync.lastError != nil, @"lastError 留档");
```

- [ ] **Step 2: 跑测试确认失败**

Run: `./build.sh --tools 2>&1 | tail -5`
Expected: 编译失败（新符号未声明）。

- [ ] **Step 3: holiday_calendar.h 追加声明**

在 `DeskHolidayCalendarValid` 声明后、`NS_ASSUME_NONNULL_END` 前加：

```objc
// —— 模型通道（纯函数）——
NSArray<NSDictionary *> *DeskHolidayMessages(NSInteger year);
DeskHolidayCalendar *_Nullable DeskHolidayParseModelText(NSString *text, NSInteger year,
                                                         NSError *_Nullable *_Nullable err);

// —— 缓存（holidays-<year>.json，原子写；读取再过一次硬校验）——
NSString *DeskHolidayCachePath(NSString *dir, NSInteger year);
BOOL DeskHolidaySaveCache(DeskHolidayCalendar *cal, NSString *dir, NSError *_Nullable *_Nullable err);
DeskHolidayCalendar *_Nullable DeskHolidayLoadCache(NSInteger year, NSString *dir);

// —— 同步编排：active = 内存 → 缓存 → 内置 → nil；sync 成功覆盖缓存，失败保留 active ——
@interface DeskHolidaySync : NSObject
- (instancetype)initWithCacheDir:(NSString *)dir NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, copy, nullable) void (^onSyncDone)(DeskHolidayCalendar *_Nullable active,
                                                         NSError *_Nullable err);
@property (nonatomic, readonly, getter=isSyncing) BOOL syncing;
@property (nonatomic, readonly, strong, nullable) NSError *lastError;
- (nullable DeskHolidayCalendar *)activeCalendarForYear:(NSInteger)year;
- (void)syncYear:(NSInteger)year route:(nullable DeskModelRoute *)route;
@end
```

- [ ] **Step 4: holiday_calendar.m 追加实现**

文件头加 `#import "model_client.h"`。文件尾追加：

```objc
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

// 模型正文与缓存文件共用：schema 严格解析 + 硬校验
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
    DeskHolidayCalendar *cal = _memory[@(year)];
    if (cal) return cal;
    cal = DeskHolidayLoadCache(year, _dir);
    if (cal) { _memory[@(year)] = cal; return cal; }
    return DeskHolidayBuiltinCalendar(year);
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
    [DeskModelClient chatWithRoute:route messages:DeskHolidayMessages(year) maxTokens:2048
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
```

- [ ] **Step 5: 跑测试确认通过**

Run: `./build.sh --tools && ./build/tools/verify_holidays`
Expected: 0 失败。

- [ ] **Step 6: 写 `tools/try_holidays.m`（CLI 真实链路）**

```objc
// 节假日日历命令行：查 active / 看内置表 / 真实模型同步（写 App 同款缓存）。
// 用法：
//   try_holidays status          当前年份 active 日历（缓存→内置，不联网）
//   try_holidays builtin <year>  内置表全文
//   try_holidays sync [year]     真实模型同步（需已配 Key；默认当年），成功覆盖缓存
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"
#import "model_client.h"

static NSString *DataDir(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"DeskBoard"];
}

static void PrintCal(DeskHolidayCalendar *c) {
    if (!c) { printf("（无日历：纯周末口径）\n"); return; }
    printf("%ld 年 · 来源 %s · 假日 %ld 天 · 调休 %lu 天\n",
           (long)c.year, c.source.UTF8String, (long)c.totalHolidayDays,
           (unsigned long)c.swapWorkdayKeys.count);
    for (DeskHoliday *h in c.holidays) {
        printf("  %-6s %04ld-%02ld-%02ld ~ %04ld-%02ld-%02ld（%ld 天）\n", h.name.UTF8String,
               (long)(h.startKey/10000), (long)((h.startKey/100)%100), (long)(h.startKey%100),
               (long)(h.endKey/10000), (long)((h.endKey/100)%100), (long)(h.endKey%100), (long)h.days);
    }
    printf("  调休上班：");
    for (NSNumber *k in c.swapWorkdayKeys) {
        printf("%ld/%ld ", (long)((k.integerValue/100)%100), (long)(k.integerValue%100));
    }
    printf("\n");
}

static BOOL WaitDone(BOOL *done, double timeout) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!*done && [limit timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return *done;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *cmd = argc > 1 ? @(argv[1]) : @"status";
        NSInteger year = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
        NSString *cacheDir = [DataDir() stringByAppendingPathComponent:@"Holidays"];
        if ([cmd isEqualToString:@"builtin"]) {
            if (argc > 2) year = atoi(argv[2]);
            PrintCal(DeskHolidayBuiltinCalendar(year));
            return 0;
        }
        if ([cmd isEqualToString:@"status"]) {
            DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:cacheDir];
            printf("缓存目录：%s\n", cacheDir.UTF8String);
            PrintCal([sync activeCalendarForYear:year]);
            return 0;
        }
        if ([cmd isEqualToString:@"sync"]) {
            if (argc > 2) year = atoi(argv[2]);
            DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:
                [DataDir() stringByAppendingPathComponent:@"Models/models.json"]];
            [cfg load];
            DeskModelRoute *route = cfg.activeRoute;
            if (!route) { fprintf(stderr, "默认模型未配置 Key（先跑 try_models set）\n"); return 1; }
            printf("同步 %ld 年（%s · %s）…\n", (long)year, route.providerName.UTF8String, route.model.UTF8String);
            DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:cacheDir];
            sync.onLog = ^(NSString *m) { printf("  %s\n", m.UTF8String); };
            __block BOOL done = NO; __block BOOL ok = NO;
            sync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
                ok = (err == nil); done = YES;
                PrintCal(active);
                if (err) fprintf(stderr, "失败：%s\n", err.localizedDescription.UTF8String);
            };
            [sync syncYear:year route:route];
            if (!WaitDone(&done, 45)) { fprintf(stderr, "超时\n"); return 1; }
            return ok ? 0 : 1;
        }
        fprintf(stderr, "用法：try_holidays <status|builtin|sync> [year]\n");
        return 2;
    }
}
```

- [ ] **Step 7: build.sh 加 try_holidays 目标**

在 verify_holidays 目标后加：

```bash
  clang "${BASE[@]}" -framework Foundation \
        -o "$BUILD_DIR/tools/try_holidays" tools/try_holidays.m holiday_calendar.m model_config.m model_client.m
```

- [ ] **Step 8: 全量断言 + CLI 冒烟（不联网部分）**

Run: `./build.sh --tools && ./build/tools/verify_holidays && ./build/tools/try_holidays status && ./build/tools/try_holidays builtin 2027`
Expected: 断言 0 失败；status 打印 2026 内置表（或已有缓存）；builtin 2027 打印 7 块 29 天 5 调休。
（真实 `sync` 留到 Task 6 手动跑，需要 Key。）

- [ ] **Step 9: Commit**

```bash
git add holiday_calendar.h holiday_calendar.m tools/verify_holidays.m tools/try_holidays.m build.sh
git commit -m "节假日模型通道：严格 JSON 解析 + 按年缓存 + 同步编排（失败沿用旧日历）"
```

---

### Task 3: payclock 接入日历 + 金标准向量再生 + verify_pay 改造

**Files:**
- Modify: `payclock.h`, `payclock.m`
- Create: `tools/gen_pay_vectors.py`
- Modify: `mock/pay_vectors.json`（由脚本再生）
- Modify: `tools/verify_pay.m`
- Modify: `build.sh:57`（verify 目标补链接）, `build.sh:95,97`（verify_pay/preview_pay 补链接）

**Interfaces:**
- Consumes: Task 1/2 的 `DeskHolidayCalendar` / `DeskDayKey` / `DeskHolidayBuiltinCalendar`
- Produces:
  - `DeskPayPhaseHoliday`（枚举追加 = 5，旧值不动）
  - snapshot 新字段：`NSInteger totalPaidDays, paidDaysDone, holidaysDone; BOOL isHoliday, isSwapWorkday; NSInteger holidayIndex;`（非假日 -1）
  - `DeskPaySnapshot DeskPayComputeWithHolidays(NSDate *now, double monthlySalary, NSCalendar *_Nullable calendar, DeskHolidayCalendar *_Nullable holidays);`
  - 旧 `DeskPayCompute(now, salary, cal)` = 新口传 nil（纯周末历史口径，逐值不变）
  - `DeskPayPhaseText`：isHoliday → "法定假日"；isSwapWorkday 且 Working → "调休上班"

- [ ] **Step 1: 写 `tools/gen_pay_vectors.py`（独立 Python 实现）**

```python
#!/usr/bin/env python3
# 金钱计数器金标准向量生成器：独立实现节假日计薪口径，与 ObjC payclock 对账。
# 用法：python3 tools/gen_pay_vectors.py  → 重写 mock/pay_vectors.json
# 口径：计薪日 = 周一~五 ∪ 调休班（假日落在工作日照薪，落在周末不计）；
#       日薪 = 月薪 / 当月计薪天数；totalEarned = 已过去计薪天数 × 日薪 + todayEarned。
import json
from datetime import date, datetime, timedelta
from pathlib import Path

SALARY = 13045.0
DAY_START, BREAK_START, BREAK_END, DAY_END = 30600, 39600, 41400, 61200
EFFECTIVE = 28800

# 国务院办公厅通知逐字核对（2026：2025-11-04；2027：国办发明电〔2026〕10号）
BLOCKS = {
    2026: [("元旦", "2026-01-01", "2026-01-03"), ("春节", "2026-02-15", "2026-02-23"),
           ("清明节", "2026-04-04", "2026-04-06"), ("劳动节", "2026-05-01", "2026-05-05"),
           ("端午节", "2026-06-19", "2026-06-21"), ("中秋节", "2026-09-25", "2026-09-27"),
           ("国庆节", "2026-10-01", "2026-10-07")],
    2027: [("元旦", "2027-01-01", "2027-01-03"), ("春节", "2027-02-05", "2027-02-13"),
           ("清明节", "2027-04-03", "2027-04-05"), ("劳动节", "2027-05-01", "2027-05-05"),
           ("端午节", "2027-06-09", "2027-06-09"), ("中秋节", "2027-09-15", "2027-09-15"),
           ("国庆节", "2027-10-01", "2027-10-07")],
}
SWAPS = {
    2026: ["2026-01-04", "2026-02-14", "2026-02-28", "2026-05-09", "2026-09-20", "2026-10-10"],
    2027: ["2027-01-31", "2027-02-14", "2027-05-08", "2027-09-26", "2027-10-09"],
}

def holiday_map(year):
    out = {}
    for i, (_, a, b) in enumerate(BLOCKS[year]):
        cur, end = date.fromisoformat(a), date.fromisoformat(b)
        while cur <= end:
            out[cur] = i
            cur += timedelta(days=1)
    return out

def dim(y, m):
    return (date(y + (m == 12), m % 12 + 1, 1) - timedelta(days=1)).day

def compute(now, use_cal):
    y, m, day = now.year, now.month, now.day
    sod = now.hour * 3600 + now.minute * 60 + now.second
    hmap = holiday_map(y) if use_cal and y in BLOCKS else {}
    swaps = {date.fromisoformat(s) for s in SWAPS.get(y, [])} if use_cal else set()

    def flags(dt):
        h, sw, wd = dt in hmap, dt in swaps, dt.weekday() < 5
        return h, sw, (sw or (wd and not h)), (wd or sw)  # 假日, 调休, 出勤, 计薪

    h, sw, work, paid = flags(now.date())
    tw = dn = tp = pdn = hd = 0
    for dd in range(1, dim(y, m) + 1):
        hh, ss, aa, pp = flags(date(y, m, dd))
        if aa:
            tw += 1
            if dd < day: dn += 1
        if pp:
            tp += 1
            if dd < day: pdn += 1
        if hh and dd < day: hd += 1
    ytw = ydn = 0
    for mm in range(1, 13):
        for dd in range(1, dim(y, mm) + 1):
            if flags(date(y, mm, dd))[2]:
                ytw += 1
                if mm < m or (mm == m and dd < day): ydn += 1
    tw, tp, ytw = max(tw, 1), max(tp, 1), max(ytw, 1)
    daily = SALARY / tp

    if h: phase = 5
    elif not work: phase = 0
    elif sod < DAY_START: phase = 1
    elif sod < BREAK_START: phase = 2
    elif sod < BREAK_END: phase = 3
    elif sod < DAY_END: phase = 2
    else: phase = 4

    accrues = paid and (work or h)
    if not accrues or sod <= DAY_START: elapsed = 0.0
    elif sod >= DAY_END: elapsed = float(EFFECTIVE)
    elif sod < BREAK_START: elapsed = float(sod - DAY_START)
    elif sod < BREAK_END: elapsed = float(BREAK_START - DAY_START)
    else: elapsed = float(sod - DAY_START - (BREAK_END - BREAK_START))
    elapsed = min(max(elapsed, 0.0), float(EFFECTIVE))
    progress = elapsed / EFFECTIVE
    today = daily * progress
    total = pdn * daily + today
    paused = phase == 3 or (h and BREAK_START <= sod < BREAK_END)
    per = daily / EFFECTIVE if (not paused and 0 < elapsed < EFFECTIVE) else 0.0
    return {
        "now": now.strftime("%Y-%m-%d %H:%M:%S"),
        "calendar": "builtin" if use_cal else "none",
        "total_workdays": tw, "workdays_done": dn,
        "workday_index": dn + 1 if work else 0,
        "is_workday": work, "is_holiday": h, "is_swap_workday": sw,
        "holiday_index": hmap.get(now.date(), -1) if h else -1,
        "total_paid_days": tp, "paid_days_done": pdn, "holidays_done": hd,
        "year_total_workdays": ytw, "year_workdays_done": ydn,
        "year_workday_index": ydn + 1 if work else ydn,
        "daily_pay": daily, "hourly_pay": daily / 8.0,
        "elapsed_seconds": elapsed, "remaining_seconds": float(EFFECTIVE) - elapsed,
        "today_earned": today, "total_earned": total, "year_earned": (m - 1) * SALARY + total,
        "today_progress": progress, "month_progress": total / SALARY,
        "per_second": per, "paused": paused, "phase": phase,
    }

TIMES = [
    # 历史口径（none）：11 月无假日，与旧向量逐值一致
    ("2026-11-18 07:00:00", False), ("2026-11-18 08:29:59", False), ("2026-11-18 08:30:00", False),
    ("2026-11-18 10:00:00", False), ("2026-11-18 11:00:00", False), ("2026-11-18 11:15:00", False),
    ("2026-11-18 11:30:00", False), ("2026-11-18 16:59:59", False), ("2026-11-18 17:00:00", False),
    ("2026-11-18 18:10:00", False), ("2026-11-21 12:00:00", False),
    # 内置日历：无假日月份与历史口径一致
    ("2026-11-18 10:00:00", True),
    # 国庆：假日逐秒/假日午休/周末假日不计/假日收尾/假后首日/调休周六/调休周日
    ("2026-10-01 09:00:00", True), ("2026-10-01 11:15:00", True), ("2026-10-03 12:00:00", True),
    ("2026-10-07 16:59:59", True), ("2026-10-08 08:30:00", True), ("2026-10-10 10:00:00", True),
    ("2026-09-20 10:00:00", True),
    # 春节：工作日假日/周日假日/节前调休周六；端午；年末
    ("2026-02-17 10:00:00", True), ("2026-02-15 10:00:00", True), ("2026-02-14 10:00:00", True),
    ("2026-06-19 10:00:00", True), ("2026-12-31 23:59:59", True),
    # 跨年：2027 元旦/假后周一/调休周日/除夕/春节收尾周六/单日端午/国庆调休
    ("2027-01-01 00:00:00", True), ("2027-01-01 10:00:00", True), ("2027-01-04 08:30:00", True),
    ("2027-01-31 10:00:00", True), ("2027-02-05 10:00:00", True), ("2027-02-13 16:00:00", True),
    ("2027-06-09 12:00:00", True), ("2027-10-09 10:00:00", True),
]

def main():
    # 生成前自检：调休全周末、锚点齐全（与 ObjC 硬校验独立实现）
    for y in BLOCKS:
        hm = holiday_map(y)
        for s in SWAPS[y]:
            assert date.fromisoformat(s).weekday() >= 5, f"{s} 调休不在周末"
            assert date.fromisoformat(s) not in hm, f"{s} 调休与假日重叠"
        for a in [f"{y}-01-01", f"{y}-05-01", f"{y}-10-01", f"{y}-10-02", f"{y}-10-03"]:
            assert date.fromisoformat(a) in hm, f"{a} 缺锚点"
    vectors = [compute(datetime.strptime(t, "%Y-%m-%d %H:%M:%S"), cal) for t, cal in TIMES]
    out = Path(__file__).resolve().parent.parent / "mock" / "pay_vectors.json"
    out.write_text(json.dumps({"salary": SALARY, "vectors": vectors}, ensure_ascii=False, indent=2) + "\n")
    print(f"写入 {out}：{len(vectors)} 个向量")

if __name__ == "__main__":
    main()
```

- [ ] **Step 2: 再生向量**

Run: `python3 tools/gen_pay_vectors.py`
Expected: `写入 …/mock/pay_vectors.json：32 个向量`。

- [ ] **Step 3: 改 verify_pay.m（失败测试）**

3a. 文件头加 `#import "holiday_calendar.h"`。

3b. 向量循环里 `DeskPaySnapshot s = DeskPayCompute(now, salary, cal);` 替换为：

```objc
            NSDateComponents *yc = [cal components:NSCalendarUnitYear fromDate:now];
            BOOL useCal = [v[@"calendar"] isEqualToString:@"builtin"];
            DeskHolidayCalendar *hc = useCal ? DeskHolidayBuiltinCalendar(yc.year) : nil;
            DeskPaySnapshot s = DeskPayComputeWithHolidays(now, salary, cal, hc);
```

3c. 在 `CheckNear(s.perSecond, …)` 后追加新字段对账：

```objc
            Check(s.totalPaidDays == [v[@"total_paid_days"] integerValue],
                  @"%@ total_paid_days: %ld != %ld", when,
                  (long)s.totalPaidDays, (long)[v[@"total_paid_days"] integerValue]);
            Check(s.paidDaysDone == [v[@"paid_days_done"] integerValue],
                  @"%@ paid_days_done: %ld != %ld", when,
                  (long)s.paidDaysDone, (long)[v[@"paid_days_done"] integerValue]);
            Check(s.holidaysDone == [v[@"holidays_done"] integerValue],
                  @"%@ holidays_done: %ld != %ld", when,
                  (long)s.holidaysDone, (long)[v[@"holidays_done"] integerValue]);
            Check(s.isHoliday == [v[@"is_holiday"] boolValue], @"%@ is_holiday", when);
            Check(s.isSwapWorkday == [v[@"is_swap_workday"] boolValue], @"%@ is_swap_workday", when);
            Check(s.holidayIndex == [v[@"holiday_index"] integerValue],
                  @"%@ holiday_index: %ld != %ld", when,
                  (long)s.holidayIndex, (long)[v[@"holiday_index"] integerValue]);
            Check(s.phase == [v[@"phase"] integerValue],
                  @"%@ phase: %ld != %ld", when, (long)s.phase, (long)[v[@"phase"] integerValue]);
```

3d. 旧 paused 断言 `(s.phase == DeskPayPhaseBreak) == [v[@"paused"] boolValue]` 替换为：

```objc
            if ([v[@"paused"] boolValue]) {
                Check(s.perSecond == 0.0, @"%@ 冻结期 perSecond 必须为 0", when);
            }
```

3e. 不变量 total 改计薪口径；休息日断言豁免工作日假日：

```objc
            CheckNear(s.totalEarned, s.paidDaysDone * s.dailyPay + s.todayEarned,
                      @"不变量 total", when);
```

```objc
            BOOL paidToday = (s.weekday >= 2 && s.weekday <= 6) || s.isSwapWorkday;
            if (!paidToday) {
                Check(s.elapsedSeconds == 0.0, @"%@ 非计薪日 elapsed 必须为 0", when);
            }
```

3f. 视图两行工作日期望加假日分支（`expectMonth` / `expectYearText` 构造替换）：

```objc
            NSString *expectMonth = s.isHoliday
                ? [NSString stringWithFormat:@"法定假日 · 本月共 %ld 个工作日", (long)s.totalWorkdays]
                : (s.isWorkday
                   ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
                      (long)s.workdayIndex, (long)s.totalWorkdays]
                   : [NSString stringWithFormat:@"非工作日 · 本月共 %ld 个工作日",
                      (long)s.totalWorkdays]);
            NSString *expectYearText = s.isHoliday
                ? [NSString stringWithFormat:@"法定假日 · 全年共 %ld 个工作日", (long)s.yearTotalWorkdays]
                : (s.isWorkday
                   ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
                      (long)s.yearWorkdayIndex, (long)s.yearTotalWorkdays]
                   : [NSString stringWithFormat:@"非工作日 · 全年共 %ld 个工作日",
                      (long)s.yearTotalWorkdays]);
```

3g. build.sh 三处补链接（payclock 现在依赖 holiday_calendar）：
- `build.sh:57` verify 目标行尾 `payclock.m` 后加 ` holiday_calendar.m model_config.m model_client.m`
- `build.sh:95` verify_pay 行、`build.sh:97` preview_pay 行同样追加这三个文件

- [ ] **Step 4: 跑测试确认失败**

Run: `./build.sh --tools && ./build/tools/verify_pay "$(pwd -P)" 2>&1 | tail -10`
Expected: 编译失败（DeskPayComputeWithHolidays 未声明）。

- [ ] **Step 5: 改 payclock.h**

5a. 头注释替换为：

```objc
// 金钱计数器的唯一计算实现：只依赖 Foundation，不读时钟、不碰 AppKit。
// 规则：月薪 13045；日薪 = 月薪 / 当月计薪天数（周一至周五 + 调休上班日；
// 法定假日落在工作日照薪逐秒，落在周末不计）；08:30–17:00 累计，11:00–11:30 冻结，全天有效 8 小时。
// holidays 传 nil = 历史口径（纯周一至周五），供无日历年份与旧向量对账。
```

并加 `#import "holiday_calendar.h"`。

5b. 枚举追加（旧值不动）：

```objc
    DeskPayPhaseAfterWork,    // 17:00 后
    DeskPayPhaseHoliday,      // 法定假日（带薪：工作日逐秒进账，周末不计）
```

5c. struct 追加字段（放在 `double todayProgress, monthProgress;` 前）：

```objc
    NSInteger totalPaidDays;      // 当月计薪天数（周一至周五 + 调休上班日）
    NSInteger paidDaysDone;       // 已完整过去的计薪天数
    NSInteger holidaysDone;       // 已完整过去的法定假日天数（含周末）
    BOOL isHoliday;               // 今天是法定假日
    BOOL isSwapWorkday;           // 今天是调休上班日
    NSInteger holidayIndex;       // 命中今年第几块假日（0 起），非假日 -1
```

5d. 函数声明替换：

```objc
// now 由调用方传入；calendar 可注入，默认公历 + 本地时区。
DeskPaySnapshot DeskPayCompute(NSDate *now, double monthlySalary, NSCalendar *_Nullable calendar);
DeskPaySnapshot DeskPayComputeWithHolidays(NSDate *now, double monthlySalary,
                                           NSCalendar *_Nullable calendar,
                                           DeskHolidayCalendar *_Nullable holidays);
```

- [ ] **Step 6: 改 payclock.m**

6a. `PaySecondsUntilNextWorkStart` 整体替换（跳过假日、纳入调休，兜底 14 天）：

```objc
// 距下一个出勤日 08:30 的秒数（休息日 / 下班后给调度器兜底用）
static double PaySecondsUntilNextWorkStart(NSDate *now, NSCalendar *calendar,
                                           DeskHolidayCalendar *holidays) {
    NSDate *startOfToday = [calendar startOfDayForDate:now];
    for (NSInteger i = 1; i <= 14; i++) {
        NSDate *day = [calendar dateByAddingUnit:NSCalendarUnitDay
                                          value:i toDate:startOfToday options:0];
        if (!day) break;
        NSDateComponents *dc = [calendar components:(NSCalendarUnitYear | NSCalendarUnitMonth |
                                                     NSCalendarUnitDay | NSCalendarUnitWeekday)
                                           fromDate:day];
        NSInteger key = DeskDayKey(dc.year, dc.month, dc.day);
        BOOL workday = (PayWeekdayIsWorkday(dc.weekday) && ![holidays isHolidayKey:key])
                       || [holidays isSwapWorkdayKey:key];
        if (!workday) continue;
        dc.hour = 8;
        dc.minute = 30;
        dc.second = 0;
        NSDate *target = [calendar dateFromComponents:dc];
        if (target) return MAX(0.0, [target timeIntervalSinceDate:now]);
    }
    return 3600.0;
}
```

6b. `DeskPayCompute` 整体替换为转发 + 新函数（完整）：

```objc
DeskPaySnapshot DeskPayCompute(NSDate *now, double monthlySalary, NSCalendar *calendar) {
    return DeskPayComputeWithHolidays(now, monthlySalary, calendar, nil);
}

DeskPaySnapshot DeskPayComputeWithHolidays(NSDate *now, double monthlySalary,
                                           NSCalendar *calendar, DeskHolidayCalendar *holidays) {
    DeskPaySnapshot s;
    memset(&s, 0, sizeof s);
    s.holidayIndex = -1;
    if (monthlySalary <= 0) monthlySalary = kDeskPayMonthlySalary;
    if (!now) now = [NSDate date];
    NSCalendar *cal = PayCalendar(calendar);

    NSDateComponents *c = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth |
                                           NSCalendarUnitDay | NSCalendarUnitHour |
                                           NSCalendarUnitMinute | NSCalendarUnitSecond |
                                           NSCalendarUnitWeekday)
                                  fromDate:now];
    NSInteger year = c.year, month = c.month, day = c.day;
    NSInteger sod = c.hour * 3600 + c.minute * 60 + c.second;
    s.secondsOfDay = sod;
    s.year = year;
    s.month = month;
    s.day = day;
    s.weekday = c.weekday;

    NSInteger todayKey = DeskDayKey(year, month, day);
    BOOL hol = [holidays isHolidayKey:todayKey];
    BOOL swap = [holidays isSwapWorkdayKey:todayKey];
    BOOL weekdayWork = PayWeekdayIsWorkday(c.weekday);
    BOOL workday = swap || (weekdayWork && !hol);   // 出勤日
    BOOL paid = weekdayWork || swap;                // 计薪日（工作日里的假日照薪）
    s.isHoliday = hol;
    s.isSwapWorkday = swap;
    s.isWorkday = workday;
    s.holidayIndex = hol ? [holidays holidayIndexForKey:todayKey] : -1;

    NSInteger totalDays = PayDaysInMonth(year, month, cal);
    NSInteger totalWorkdays = 0, done = 0, totalPaid = 0, paidDone = 0, holsDone = 0;
    for (NSInteger d = 1; d <= totalDays; d++) {
        NSInteger key = DeskDayKey(year, month, d);
        BOOL h = [holidays isHolidayKey:key];
        BOOL sw = [holidays isSwapWorkdayKey:key];
        BOOL wd = PayWeekdayIsWorkday(PayWeekdayForDay(year, month, d, cal));
        if (sw || (wd && !h)) { totalWorkdays++; if (d < day) done++; }
        if (wd || sw) { totalPaid++; if (d < day) paidDone++; }
        if (h && d < day) holsDone++;
    }
    if (totalWorkdays <= 0) totalWorkdays = 1;   // 防御除零；正常月份不会走到
    if (totalPaid <= 0) totalPaid = 1;
    s.totalWorkdays = totalWorkdays;
    s.workdaysDone = done;
    s.workdayIndex = workday ? done + 1 : 0;
    s.totalPaidDays = totalPaid;
    s.paidDaysDone = paidDone;
    s.holidaysDone = holsDone;

    // 今年：出勤口径（卡面展示用）
    NSInteger yearTotal = 0, yearDone = 0;
    for (NSInteger m = 1; m <= 12; m++) {
        NSInteger dim = PayDaysInMonth(year, m, cal);
        for (NSInteger d = 1; d <= dim; d++) {
            NSInteger key = DeskDayKey(year, m, d);
            BOOL wd = PayWeekdayIsWorkday(PayWeekdayForDay(year, m, d, cal));
            BOOL work = (wd && ![holidays isHolidayKey:key]) || [holidays isSwapWorkdayKey:key];
            if (!work) continue;
            yearTotal++;
            if (m < month || (m == month && d < day)) yearDone++;
        }
    }
    if (yearTotal <= 0) yearTotal = 1;
    s.yearTotalWorkdays = yearTotal;
    s.yearWorkdaysDone = yearDone;
    s.yearWorkdayIndex = workday ? yearDone + 1 : yearDone;
    s.dailyPay = monthlySalary / (double)totalPaid;
    s.hourlyPay = s.dailyPay / 8.0;

    if (hol) {
        s.phase = DeskPayPhaseHoliday;
    } else if (!workday) {
        s.phase = DeskPayPhaseOffDay;
    } else if (sod < kDeskPayDayStart) {
        s.phase = DeskPayPhaseBeforeWork;
    } else if (sod < kDeskPayBreakStart) {
        s.phase = DeskPayPhaseWorking;
    } else if (sod < kDeskPayBreakEnd) {
        s.phase = DeskPayPhaseBreak;
    } else if (sod < kDeskPayDayEnd) {
        s.phase = DeskPayPhaseWorking;
    } else {
        s.phase = DeskPayPhaseAfterWork;
    }

    // 今日有效累计：08:30 起算，11:00–11:30 扣除，17:00 封顶 8 小时。
    // 工作日假日与出勤日同一窗口（带薪逐秒）；周末假日不计。
    BOOL accrues = paid && (workday || hol);
    double elapsed = 0;
    if (accrues) {
        if (sod <= kDeskPayDayStart) {
            elapsed = 0;
        } else if (sod >= kDeskPayDayEnd) {
            elapsed = kDeskPayEffectiveSeconds;
        } else if (sod < kDeskPayBreakStart) {
            elapsed = (double)(sod - kDeskPayDayStart);
        } else if (sod < kDeskPayBreakEnd) {
            elapsed = (double)(kDeskPayBreakStart - kDeskPayDayStart);
        } else {
            elapsed = (double)(sod - kDeskPayDayStart) - (double)(kDeskPayBreakEnd - kDeskPayBreakStart);
        }
    }
    elapsed = MIN(MAX(elapsed, 0.0), kDeskPayEffectiveSeconds);
    s.elapsedSeconds = elapsed;
    s.remainingSeconds = MAX(0.0, kDeskPayEffectiveSeconds - elapsed);

    s.todayProgress = elapsed / kDeskPayEffectiveSeconds;
    s.todayEarned = s.dailyPay * s.todayProgress;
    s.totalEarned = (double)paidDone * s.dailyPay + s.todayEarned;
    s.yearEarned = (double)(month - 1) * monthlySalary + s.totalEarned;
    s.monthProgress = s.totalEarned / monthlySalary;

    // 午休冻结：出勤日 Break 相位，或假日的 11:00–11:30 窗口
    BOOL inBreak = (sod >= kDeskPayBreakStart && sod < kDeskPayBreakEnd);
    BOOL paused = (s.phase == DeskPayPhaseBreak) || (hol && inBreak);
    s.perSecond = (!paused && elapsed > 0 && elapsed < kDeskPayEffectiveSeconds)
        ? s.dailyPay / kDeskPayEffectiveSeconds : 0.0;

    if (accrues) {
        if (sod < kDeskPayDayStart) {
            s.secondsToNextPhase = (double)(kDeskPayDayStart - sod);
        } else if (sod < kDeskPayBreakStart) {
            s.secondsToNextPhase = (double)(kDeskPayBreakStart - sod);
        } else if (sod < kDeskPayBreakEnd) {
            s.secondsToNextPhase = (double)(kDeskPayBreakEnd - sod);
        } else if (sod < kDeskPayDayEnd) {
            s.secondsToNextPhase = (double)(kDeskPayDayEnd - sod);
        } else {
            s.secondsToNextPhase = PaySecondsUntilNextWorkStart(now, cal, holidays);
        }
    } else {
        s.secondsToNextPhase = PaySecondsUntilNextWorkStart(now, cal, holidays);
    }
    return s;
}
```

6c. `DeskPayPhaseText` 开头加两行：

```objc
NSString *DeskPayPhaseText(DeskPaySnapshot s) {
    if (s.isHoliday) return @"法定假日";
    if (s.isSwapWorkday && s.phase == DeskPayPhaseWorking) return @"调休上班";
    switch (s.phase) {
    // …旧分支不动…
```

6d. 旧注释「周一至周五；不扣法定节假日、不补班」改为「周一至周五；节假日/调休由注入日历修正（nil = 纯周末口径）」。

- [ ] **Step 7: 跑测试确认通过**

Run: `./build.sh --tools && ./build/tools/verify_pay "$(pwd -P)"`
Expected: 0 失败（32 向量 × 全部字段 + 不变量）。注意此时视图两行假日文案断言会红——pay_view 还没改，Step 8 前先确认红的只有「法定假日 · …」两条文案类；若数值类红，先修计算。

- [ ] **Step 8: 视图文案最小修复（让 verify_pay 全绿）**

`pay_view.m` `updateSnapshot:` 里 `monthWorkday` / `yearWorkday` 构造替换：

```objc
    NSString *monthWorkday = snapshot.isHoliday
        ? [NSString stringWithFormat:@"法定假日 · 本月共 %ld 个工作日", (long)snapshot.totalWorkdays]
        : (snapshot.isWorkday
           ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
              (long)snapshot.workdayIndex, (long)snapshot.totalWorkdays]
           : [NSString stringWithFormat:@"非工作日 · 本月共 %ld 个工作日",
              (long)snapshot.totalWorkdays]);
    NSString *yearWorkday = snapshot.isHoliday
        ? [NSString stringWithFormat:@"法定假日 · 全年共 %ld 个工作日", (long)snapshot.yearTotalWorkdays]
        : (snapshot.isWorkday
           ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
              (long)snapshot.yearWorkdayIndex, (long)snapshot.yearTotalWorkdays]
           : [NSString stringWithFormat:@"非工作日 · 全年共 %ld 个工作日",
              (long)snapshot.yearTotalWorkdays]);
```

Run: `./build.sh --tools && ./build/tools/verify_pay "$(pwd -P)"`
Expected: 0 失败。

- [ ] **Step 9: Commit**

```bash
git add payclock.h payclock.m pay_view.m tools/gen_pay_vectors.py mock/pay_vectors.json tools/verify_pay.m build.sh
git commit -m "金钱计数器接入节假日：带薪逐秒、调休上班、计薪天数口径，金标准向量再生"
```

---

### Task 4: 悬停浮层节假日全景 + 药丸金色 + preview_pay

**Files:**
- Modify: `pay_view.h`, `pay_view.m`
- Modify: `tools/verify_pay.m`（悬停断言；替换 260×98 基线问题断言）
- Modify: `tools/preview_pay.m`

**Interfaces:**
- Consumes: Task 3  snapshot 新字段；Task 1 `DeskHolidayCalendar`
- Produces:
  - `DeskPayHoverView` 新属性：`@property (nonatomic, strong, nullable) DeskHolidayCalendar *calendar;` `@property (nonatomic, copy, nullable) NSString *calendarStatusText;` `@property (nonatomic, assign) NSInteger todayKey;`
  - `+ (NSSize)sizeForCalendar:(nullable DeskHolidayCalendar *)cal;`（nil → 260×92；有日历 → 260×(151+12×块数)，7 块 = 235）
  - 校验口：`- (NSString *)holidayLineAtIndex:(NSInteger)i;`（"国庆节 10/1–10/7 · 7天"）`- (NSString *)swapLine;`（"1/4、2/14、…"）`- (NSString *)calendarFooter;`
  - `kDeskPayHoverSize` 保持 260×92（无日历基准，preview/断言用）

- [ ] **Step 1: 写失败测试（verify_pay.m 悬停段）**

把 `Check(kDeskPayHoverSize.width == 260.0 && kDeskPayHoverSize.height == 98.0, …)` 整条替换为：

```objc
        Check(kDeskPayHoverSize.width == 260.0 && kDeskPayHoverSize.height == 92.0,
              @"无日历明细尺寸 260×92");
        Check([DeskPayHoverView sizeForCalendar:nil].height == 92.0, @"sizeForCalendar nil=92");
        DeskHolidayCalendar *hc26 = DeskHolidayBuiltinCalendar(2026);
        NSSize hs26 = [DeskPayHoverView sizeForCalendar:hc26];
        Check(hs26.width == 260.0 && hs26.height == 235.0, @"2026 明细尺寸 260×235");
        DeskPayHoverView *hvCal = [[DeskPayHoverView alloc]
            initWithFrame:NSMakeRect(0, 0, hs26.width, hs26.height)];
        hvCal.calendar = hc26;
        hvCal.todayKey = 20261001;
        hvCal.calendarStatusText = @"内置表（官方核对）";
        Check([[hvCal holidayLineAtIndex:6] isEqualToString:@"国庆节 10/1–10/7 · 7天"],
              @"假日行文案：%@", [hvCal holidayLineAtIndex:6]);
        Check([[hvCal holidayLineAtIndex:4] isEqualToString:@"端午节 6/19–6/21 · 3天"],
              @"端午行文案：%@", [hvCal holidayLineAtIndex:4]);
        Check([[hvCal swapLine] isEqualToString:@"1/4、2/14、2/28、5/9、9/20、10/10"],
              @"调休行文案：%@", [hvCal swapLine]);
        Check([[hvCal calendarFooter] isEqualToString:@"内置表（官方核对）"], @"日历脚注");
        DeskPaySnapshot holSnap;
        memset(&holSnap, 0, sizeof holSnap);
        holSnap.isHoliday = YES;
        Check([DeskPayPhaseText(holSnap) isEqualToString:@"法定假日"], @"假日药丸文案");
        DeskPaySnapshot swapSnap;
        memset(&swapSnap, 0, sizeof swapSnap);
        swapSnap.isSwapWorkday = YES;
        swapSnap.phase = DeskPayPhaseWorking;
        Check([DeskPayPhaseText(swapSnap) isEqualToString:@"调休上班"], @"调休药丸文案");
```

Run: `./build.sh --tools && ./build/tools/verify_pay "$(pwd -P)" 2>&1 | tail -5`
Expected: 编译失败（sizeForCalendar 等未声明）。

- [ ] **Step 2: pay_view.h 加属性与方法**

`DeskPayHoverView` 段加：

```objc
@property (nonatomic, strong, nullable) DeskHolidayCalendar *calendar;   // 有则画节假日区
@property (nonatomic, copy, nullable) NSString *calendarStatusText;      // 来源/同步时间脚注
@property (nonatomic, assign) NSInteger todayKey;                        // 高亮今天所在块，0=不标

+ (NSSize)sizeForCalendar:(nullable DeskHolidayCalendar *)cal;

- (NSString *)holidayLineAtIndex:(NSInteger)i;
- (NSString *)swapLine;
- (NSString *)calendarFooter;
```

（pay_view.h 已 import payclock.h → 传递引入 holiday_calendar.h，无需再 import。）

- [ ] **Step 3: pay_view.m 实现**

3a. `phaseColor` switch 加：

```objc
        case DeskPayPhaseHoliday:
            return DeskGold();
```

3b. `DeskPayHoverView` 实现区加：

```objc
+ (NSSize)sizeForCalendar:(DeskHolidayCalendar *)cal {
    if (!cal) return NSMakeSize(260.0, 92.0);
    return NSMakeSize(260.0, 151.0 + 12.0 * (CGFloat)cal.holidays.count);
}

static NSString *PayMD(NSInteger key) {
    return [NSString stringWithFormat:@"%ld/%ld", (long)((key / 100) % 100), (long)(key % 100)];
}

- (NSString *)rangeTextForHoliday:(DeskHoliday *)h {
    if (h.startKey == h.endKey) return [NSString stringWithFormat:@"%@ · 1天", PayMD(h.startKey)];
    return [NSString stringWithFormat:@"%@–%@ · %ld天", PayMD(h.startKey), PayMD(h.endKey), (long)h.days];
}

- (NSString *)holidayLineAtIndex:(NSInteger)i {
    if (!_calendar || i < 0 || i >= (NSInteger)_calendar.holidays.count) return @"";
    DeskHoliday *h = _calendar.holidays[i];
    return [NSString stringWithFormat:@"%@ %@", h.name, [self rangeTextForHoliday:h]];
}

- (NSString *)swapLine {
    if (!_calendar) return @"";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSNumber *k in _calendar.swapWorkdayKeys) [parts addObject:PayMD(k.integerValue)];
    return [parts componentsJoinedByString:@"、"];
}

- (NSString *)calendarFooter { return _calendarStatusText ?: @""; }
```

3c. `drawRect:` 末尾（basisLine 绘制之后）追加节假日区：

```objc
    if (_calendar) {
        NSRect hair2 = NSMakeRect(x, 95.0, right - x, 1.0);
        [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
        NSRectFill(hair2);
        NSString *title = [NSString stringWithFormat:@"%ld 节假日 · 共 %ld 天",
                           (long)_calendar.year, (long)_calendar.totalHolidayDays];
        PayDrawText(title, NSMakeRect(x, 101.0, right - x, 14.0), [self nameFont], ink, NO,
                    NSTextAlignmentLeft);
        NSFont *rowFont = [NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightMedium];
        for (NSInteger i = 0; i < (NSInteger)_calendar.holidays.count; i++) {
            DeskHoliday *h = _calendar.holidays[i];
            CGFloat y = 116.0 + 12.0 * (CGFloat)i;
            NSColor *rowColor = ink;
            if (_todayKey > 0 && h.endKey < _todayKey) {
                rowColor = [ink colorWithAlphaComponent:0.38];          // 已过去
            } else if (_todayKey >= h.startKey && _todayKey <= h.endKey) {
                rowColor = DeskGold();                                   // 今天正在放
            }
            PayDrawText(h.name, NSMakeRect(x, y, 70.0, 12.0), [self labelFont], rowColor, NO,
                        NSTextAlignmentLeft);
            NSString *range = [self rangeTextForHoliday:h];
            CGFloat rw = PayTextWidth(range, rowFont);
            PayDrawText(range, NSMakeRect(right - rw, y, rw, 12.0), rowFont, rowColor, NO,
                        NSTextAlignmentRight);
        }
        CGFloat swapY = 116.0 + 12.0 * (CGFloat)_calendar.holidays.count + 4.0;
        PayDrawText(@"调休上班", NSMakeRect(x, swapY, 60.0, 12.0), [self labelFont],
                    [NSColor colorWithWhite:1.0 alpha:0.62], NO, NSTextAlignmentLeft);
        PayDrawText([self swapLine], NSMakeRect(x + 60.0, swapY, right - x - 60.0, 12.0),
                    [NSFont monospacedDigitSystemFontOfSize:8.5 weight:NSFontWeightMedium],
                    ink, NO, NSTextAlignmentLeft);
        PayDrawText([self calendarFooter], NSMakeRect(x, swapY + 14.0, right - x, 11.0),
                    [self footFont], [NSColor colorWithWhite:1.0 alpha:0.62], NO,
                    NSTextAlignmentLeft);
    }
```

3d. `basisLine` 改为（断言只查子串，仍过）：

```objc
- (NSString *)basisLine {
    return @"08:30–17:00 · 11:00–11:30 冻结 · 8 小时 · 假日带薪";
}
```

3e. 今日瓷砖进度条冻结标记兼容假日午休：`PayDrawBar(NSMakeRect(tx, kTileTop + 30.0, …), _snapshot.todayProgress, _snapshot.phase == DeskPayPhaseBreak, 0.70);` 的 frozen 实参替换为：

```objc
               (_snapshot.phase == DeskPayPhaseBreak ||
                (_snapshot.isHoliday && _snapshot.secondsOfDay >= 39600 && _snapshot.secondsOfDay < 41400)), 0.70);
```

- [ ] **Step 4: 跑测试确认通过**

Run: `./build.sh --tools && ./build/tools/verify_pay "$(pwd -P)"`
Expected: 0 失败。

- [ ] **Step 5: preview_pay.m 加假日/调休相位 + 带日历悬停**

5a. times/phaseNames 替换为：

```objc
        NSArray<NSString *> *times = @[
            @"2026-11-18 07:20:00",   // 未上班
            @"2026-11-18 14:32:07",   // 工作中
            @"2026-11-18 11:15:00",   // 午休
            @"2026-11-18 18:10:00",   // 已下班
            @"2026-11-21 12:00:00",   // 休息日
            @"2026-10-01 10:00:00",   // 法定假日（国庆，带薪逐秒）
            @"2026-10-10 10:00:00",   // 调休上班（周六）
        ];
        NSArray<NSString *> *phaseNames = @[@"1-before", @"2-working", @"3-break",
                                            @"4-after", @"5-offday", @"6-holiday", @"7-swap"];
```

5b. 循环里 `DeskPaySnapshot snap = DeskPayCompute(now, kDeskPayMonthlySalary, nil);` 替换为：

```objc
            NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:now];
            DeskHolidayCalendar *hc = DeskHolidayBuiltinCalendar(y);
            DeskPaySnapshot snap = DeskPayComputeWithHolidays(now, kDeskPayMonthlySalary, nil, hc);
```

5c. hover 创建段替换为：

```objc
            NSSize hs = [DeskPayHoverView sizeForCalendar:hc];
            DeskPayHoverView *hv = [[DeskPayHoverView alloc]
                initWithFrame:NSMakeRect(0, 0, hs.width, hs.height)];
            hv.monthlySalary = kDeskPayMonthlySalary;
            hv.dailyPay = snap.dailyPay;
            hv.hourlyPay = snap.hourlyPay;
            hv.perSecond = snap.perSecond;
            hv.phase = snap.phase;
            hv.calendar = hc;
            hv.todayKey = snap.year * 10000 + snap.month * 100 + snap.day;
            hv.calendarStatusText = @"内置表（官方核对）";
```

- [ ] **Step 6: 出图并肉眼检查**

Run: `./build.sh --tools && ./build/tools/preview_pay build/pay-preview 2`
然后用 Read 看 `build/pay-preview/6-holiday-hud-hover-pair.png`、`7-swap-hud-hover-pair.png`、`6-hover-6-holiday.png`。
Expected: 假日药丸金色「法定假日」、调休药丸「调休上班」；悬停浮层下半部 7 行假日 + 调休行 + 脚注，深墨底上可读；已过去块淡、当前块金。

- [ ] **Step 7: Commit**

```bash
git add pay_view.h pay_view.m tools/verify_pay.m tools/preview_pay.m
git commit -m "悬停明细加今年节假日全景：逐块日期 + 调休班 + 来源脚注，动态高度"
```

---

### Task 5: main.m 接线（启动同步 / 菜单按钮 / 跨年重取 / hover 喂数据）

**Files:**
- Modify: `main.m`（ivars ~213、启动 ~366、计算口 419/1654/1843/1873、payTick 1867、菜单 3296、syncMenu 3743、showPayHover 1693）
- Modify: `build.sh:134`（syntax 行）, `build.sh:158`（主链接行）加 `holiday_calendar.m`

**Interfaces:**
- Consumes: Task 2 `DeskHolidaySync` 全部；Task 3 `DeskPayComputeWithHolidays`；Task 4 hover 新属性/`sizeForCalendar:`
- Produces: 无新对外接口（App 行为）

- [ ] **Step 1: ivars + import**

`#import "payclock.h"` 后加 `#import "holiday_calendar.h"`。ivars 区 `_payHoverHost` 后加：

```objc
    // 节假日日历：启动同步当年 + 菜单手动同步；active = 缓存→内置→纯周末
    DeskHolidaySync *_holidaySync;
    NSInteger _holidayYear;
    NSMenuItem *_holidaySyncItem;
    NSMenuItem *_holidayStatusItem;
```

- [ ] **Step 2: 启动接线（`[_modelConfig load];` 之后）**

```objc
    // 节假日日历：先用 缓存/内置 立即可算，再异步模型同步覆盖。失败沿用旧日历，不打扰。
    _holidaySync = [[DeskHolidaySync alloc] initWithCacheDir:
        [[self dataDir] stringByAppendingPathComponent:@"Holidays"]];
    _holidaySync.onLog = ^(NSString *m) { DeskLog(@"节假日 %@", m); };
    __weak typeof(self) weakSelf = self;
    _holidaySync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf syncMenu];
        if (!strongSelf->_payHidden && strongSelf->_payWindows.count > 0) [strongSelf payTick:nil];
        if (strongSelf->_payHoverWindow.isVisible && strongSelf->_payHoverHost) {
            [strongSelf showPayHover:YES forWindow:strongSelf->_payHoverHost];
        }
    };
    _holidayYear = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
    [_holidaySync syncYear:_holidayYear route:_modelConfig.activeRoute];
```

- [ ] **Step 3: 辅助方法 + 4 处计算口注入**

pay 段（`#pragma mark - 组件 5：金钱计数器 PAY` 后）加：

```objc
- (NSInteger)currentYear {
    return [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
}

- (DeskHolidayCalendar *)activeHolidayCalendar {
    return [_holidaySync activeCalendarForYear:[self currentYear]];
}

- (NSString *)holidayStatusText {
    NSInteger y = [self currentYear];
    DeskHolidayCalendar *cal = [_holidaySync activeCalendarForYear:y];
    NSString *base;
    if (!cal) {
        base = [NSString stringWithFormat:@"日历：%ld · 无（仅按周末）", (long)y];
    } else if ([cal.source isEqualToString:@"builtin"]) {
        base = [NSString stringWithFormat:@"日历：%ld · 内置表（官方核对）", (long)y];
    } else {
        NSDateFormatter *df = [NSDateFormatter new];
        df.dateFormat = @"MM-dd HH:mm";
        base = [NSString stringWithFormat:@"日历：%ld · 模型同步 %@",
                (long)y, cal.syncedAt ? [df stringFromDate:cal.syncedAt] : @"—"];
    }
    if (_holidaySync.isSyncing) return [base stringByAppendingString:@" · 同步中…"];
    if (_holidaySync.lastError) {
        return [base stringByAppendingFormat:@" · 同步失败：%@", _holidaySync.lastError.localizedDescription];
    }
    return base;
}

- (void)syncHolidays:(id)sender {
    (void)sender;
    [_holidaySync syncYear:[self currentYear] route:_modelConfig.activeRoute];
    [self syncMenu];
}
```

4 处 `DeskPayCompute([NSDate date], kDeskPayMonthlySalary, nil)`（main.m:419、1654、1843、1873）全部替换为
`DeskPayComputeWithHolidays([NSDate date], kDeskPayMonthlySalary, nil, [self activeHolidayCalendar])`。

- [ ] **Step 4: payTick 跨年重取**

`payTick:` 里 `NSDate *now = [NSDate date];` 后加：

```objc
    NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:now];
    if (y != _holidayYear) {
        _holidayYear = y;
        [_holidaySync syncYear:y route:_modelConfig.activeRoute];
    }
```

- [ ] **Step 5: 菜单按钮 + 状态行**

`main.m:3298`（恢复默认位置行）后加：

```objc
    [pay addItem:NSMenuItem.separatorItem];
    _holidaySyncItem = DeskAddAction(pay, @"同步节假日日历（模型）", self, @selector(syncHolidays:));
    _holidayStatusItem = [[NSMenuItem alloc] initWithTitle:@"日历：—" action:NULL keyEquivalent:@""];
    _holidayStatusItem.enabled = NO;
    [pay addItem:_holidayStatusItem];
```

`syncMenu` 里 `_payItem.state = …`（main.m:3743）后加：

```objc
    _holidayStatusItem.title = [self holidayStatusText];
    _holidaySyncItem.enabled = !_holidaySync.isSyncing;
```

- [ ] **Step 6: showPayHover 喂日历 + 动态尺寸**

`showPayHover:forWindow:` 里 `NSSize size = kDeskPayHoverSize;` 替换为：

```objc
    DeskHolidayCalendar *hcal = [self activeHolidayCalendar];
    NSSize size = [DeskPayHoverView sizeForCalendar:hcal];
```

`DeskPayHoverView *hv = (DeskPayHoverView *)_payHoverWindow.contentView;` 之后加：

```objc
    hv.calendar = hcal;
    NSDateComponents *tc = [[NSCalendar currentCalendar]
        components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:[NSDate date]];
    hv.todayKey = DeskDayKey(tc.year, tc.month, tc.day);
    hv.calendarStatusText = [self holidayStatusText];
```

（现有 setFrame 逻辑已按 size 变量定位/改尺寸，创建与每拍刷新都走同一来源，无需另改。浮层 `ignoresMouseEvents=YES` 保持不变——同步按钮在菜单，不在浮层。）

- [ ] **Step 7: build.sh 主链接挂线 + 编译**

`build.sh:134` syntax 行与 `build.sh:158` 主链接行的 `model_client.m` 后加 ` holiday_calendar.m`。

Run: `./build.sh --check 2>&1 | tail -15`
Expected: 零警告编译 + verify/verify_credits/verify_pay/verify_models 全绿（verify_holidays 在 Task 6 串进 --check）。

- [ ] **Step 8: Commit**

```bash
git add main.m build.sh
git commit -m "启动同步当年节假日 + 菜单手动同步按钮 + 跨年自动重取"
```

---

### Task 6: 全量校验 + README + 实机验证包

**Files:**
- Modify: `build.sh`（--check 串跑 verify_holidays）
- Modify: `README.md`（金钱计数器段 ~351 + 工具清单）

- [ ] **Step 1: --check 串跑 verify_holidays**

`build.sh` --check 段 `"$BUILD_DIR/tools/verify_models" "$(pwd -P)"` 后加：

```bash
    echo "→ 节假日日历断言"
    "$BUILD_DIR/tools/verify_holidays"
```

- [ ] **Step 2: README 更新**

金钱计数器段（~351）补一句口径与日历来源，并加模块描述：

```markdown
- **节假日日历**：`holiday_calendar.h/.m`（Foundation）。内置 2026/2027 国务院办公厅通知核对表兜底；启动与菜单「同步节假日日历（模型）」经 `DeskModelClient` 取当年严格 JSON，过 `DeskHolidayCalendarValid` 硬校验（调休必须周末、锚点齐全、数量级合理）才采纳，原子写缓存 `Holidays/holidays-<year>.json`；失败沿用 缓存→内置→纯周末。计薪口径：日薪 = 月薪 ÷ 当月计薪天数（周一~五 + 调休班），法定假日落在工作日带薪逐秒、落在周末不计，月底总额 = 月薪。`tools/verify_holidays` 断言内置表/校验/解析/缓存（不联网），`tools/try_holidays sync` 真实链路，`tools/gen_pay_vectors.py` 独立 Python 实现再生金标准向量。
```

- [ ] **Step 3: 全量校验**

Run: `./build.sh --check`
Expected: 零警告；verify / verify_credits / verify_pay / verify_models / verify_holidays 全绿。

- [ ] **Step 4: 真实模型链路冒烟（需要已配 Key；没配就跳过并记录）**

Run: `./build/tools/try_holidays sync`
Expected: 打印 2026 日历 7 块 33 天 6 调休，与内置表逐日期一致；缓存文件写入 `~/Library/Application Support/DeskBoard/Holidays/holidays-2026.json`。
若模型答错被校验拒绝：打印失败原因 + 沿用内置——这也是预期行为之一，记录实际输出。
再跑 `./build/tools/try_holidays status` 确认来源变 model。

- [ ] **Step 5: 安装实机 + 窗口层级校验**

Run: `./build.sh`
Expected: 构建安装启动成功，dump_window 四块组件齐全；日志 `~/Library/Logs/DeskBoard.log` 有「节假日 2026 开始同步/同步成功（或失败原因）」。

- [ ] **Step 6: 人工验证（一次性打包给用户，不反复催）**

告诉用户一条命令 + 两个动作：

```bash
./build.sh   # 构建并启动最新版
```

然后：① 鼠标悬停金钱计数器 → 浮层下半部应显示 2026 七块假日 + 调休班 + 来源脚注；② 菜单栏 DeskBoard → 金钱计数器 PAY → 「同步节假日日历（模型）」→ 状态行变「模型同步 …」。
收尾标注：实机悬停/菜单点击未由我验证（桌面层合成事件进不去），以用户实测为准。

- [ ] **Step 7: Commit**

```bash
git add build.sh README.md
git commit -m "节假日日历全量校验通过：README 与构建链接线"
```

---

## Self-Review 记录

- **需求覆盖**：启动同步当年（Task 5 Step 2）✓；只取当年 + 跨年重取（Task 5 Step 4，syncYear 只传当前年）✓；缓存覆盖（Task 2 syncYear 成功即 save+memoize）✓；手动按钮（Task 5 Step 5 菜单项 + 状态行）✓；悬停今年节假日明细（Task 4）✓；带薪逐秒口径（Task 3 公式 + 向量）✓。
- **类型一致**：`DeskPayComputeWithHolidays` / `sizeForCalendar:` / `holidayLineAtIndex:` / `activeCalendarForYear:` / `onSyncDone` 各任务间签名一致；snapshot 新字段全标量（ARC struct 约束）✓。
- **基线坑**：verify_pay 260×98 vs 常量 92 → Task 4 Step 1 替换断言，以 pay_view.m 为准 ✓。
- **口径验算**：2026-10 计薪 23 天日薪 567.17、2026-02 计薪 22 天日薪 592.95，月底总额 = 月薪 ✓（Python 生成器独立复算）。