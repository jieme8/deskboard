// 节假日日历断言：内置表对账官方通知、硬校验负向对照、查询口径。不联网。
// Task 2 追加：模型 prompt/解析、缓存往返/坏文件、Sync 无 Key 编排（均不联网）。
#include <unistd.h>
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"
#import "model_client.h"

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
        // 单例缓存：对象完全不可变，重复取须同一实例（悬停浮层 0.3s 轮询不再反复 alloc）。
        Check(DeskHolidayBuiltinCalendar(2026) == c26, @"2026 内置表重复取是同一实例");
        Check(DeskHolidayBuiltinCalendar(2027) == c27, @"2027 内置表重复取是同一实例");
        Check(DeskHolidayBuiltinCalendar(2026) != DeskHolidayBuiltinCalendar(2027),
              @"2026/2027 是两张不同的表");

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

        // —— 硬校验负向对照：每一条坏数据都必须被拒绝，且必须命中目标规则（断言 error 文案）——
        // 注意：调休数量规则（2–10）先于星期/重叠规则执行，坏数据的调休数量必须合法（≥2），
        // 否则会死在数量规则上，目标规则零覆盖。每条调用前 e 置 nil，防上一条 error 残留假绿。
        NSError *e = nil;
        DeskHolidayCalendar *badWed = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:@[@20261010, @20261014] source:@"model" syncedAt:nil]; // 10/14 周三
        Check(!DeskHolidayCalendarValid(badWed, &e), @"周三调休必须拒绝");
        Check([e.localizedDescription containsString:@"调休班落在工作日"],
              @"周三调休命中星期规则（实际：%@）", e.localizedDescription);
        NSMutableArray *noGuoqing = [c26.holidays mutableCopy];
        [noGuoqing removeLastObject];
        DeskHolidayCalendar *badAnchor = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:noGuoqing swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badAnchor, &e), @"缺国庆锚点必须拒绝");
        Check([e.localizedDescription containsString:@"缺国庆锚点"],
              @"缺国庆命中锚点规则（实际：%@）", e.localizedDescription);
        NSMutableArray *noSpring = [c26.holidays mutableCopy];
        [noSpring removeObjectAtIndex:1];
        DeskHolidayCalendar *badSpring = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:noSpring swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badSpring, &e), @"缺春节块必须拒绝");
        Check([e.localizedDescription containsString:@"缺春节块"],
              @"缺春节命中春节块规则（实际：%@）", e.localizedDescription);
        // 重叠坏点必须是「周末且在假日内」：星期规则先于重叠规则，20261001 是周四会先死在星期规则。
        // 20261003 周六且在国庆块 10/1–7 内 → 真正命中重叠规则。
        DeskHolidayCalendar *badOverlap = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:@[@20261003, @20261010] source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badOverlap, &e), @"假日与调休重叠必须拒绝");
        Check([e.localizedDescription containsString:@"调休班与假日重叠"],
              @"重叠坏数据命中重叠规则（实际：%@）", e.localizedDescription);
        DeskHolidayCalendar *badYear = [[DeskHolidayCalendar alloc] initWithYear:2025
            holidays:c26.holidays swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badYear, &e), @"年份不符必须拒绝");
        Check([e.localizedDescription containsString:@"假日跨年"],
              @"年份不符命中跨年规则（实际：%@）", e.localizedDescription);
        DeskHolidayCalendar *badFew = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:@[c26.holidays[0]] swapWorkdayKeys:c26.swapWorkdayKeys source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badFew, &e), @"块数/天数不足必须拒绝");
        Check([e.localizedDescription containsString:@"假日块数不在"],
              @"块数不足命中块数规则（实际：%@）", e.localizedDescription);
        DeskHolidayCalendar *badDup = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:@[@20260920, @20261010, @20261010]
            source:@"model" syncedAt:nil];
        e = nil;
        Check(!DeskHolidayCalendarValid(badDup, &e), @"调休重复键必须拒绝");
        Check([e.localizedDescription containsString:@"调休班重复"],
              @"重复调休命中去重规则（实际：%@）", e.localizedDescription);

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

        // —— 内置权威语义闸：有内置表的年份，模型答案须与内置逐日一致（忽略名字/块切分）——
        // 漏调休 9/20：剩 5 个调休仍过硬校验数量下限，必须死在语义闸上
        NSString *missSwap = [good stringByReplacingOccurrencesOfString:@"\"2026-09-20\"," withString:@""];
        e = nil;
        Check(DeskHolidayParseModelText(missSwap, 2026, &e) == nil, @"漏调休 9/20 必须拒绝");
        Check([e.localizedDescription containsString:@"调休班缺"] &&
              [e.localizedDescription containsString:@"2026-09-20"],
              @"漏调休错误须指出差异（实际：%@）", e.localizedDescription);
        // 多一个调休：10/17 周六、不在假日内，过硬校验，语义闸拒绝
        NSString *extraSwap = [good stringByReplacingOccurrencesOfString:@"\"2026-10-10\""
            withString:@"\"2026-10-10\",\"2026-10-17\""];
        e = nil;
        Check(DeskHolidayParseModelText(extraSwap, 2026, &e) == nil, @"多一个调休（10/17）必须拒绝");
        Check([e.localizedDescription containsString:@"调休班多"],
              @"多调休错误须指出差异（实际：%@）", e.localizedDescription);
        // 假日挪一天：端午 6/19–21 → 6/20–22，天数不变、锚点齐全，语义闸拒绝
        NSString *shiftHol = [[good stringByReplacingOccurrencesOfString:@"2026-06-19" withString:@"2026-06-20"]
            stringByReplacingOccurrencesOfString:@"2026-06-21" withString:@"2026-06-22"];
        e = nil;
        Check(DeskHolidayParseModelText(shiftHol, 2026, &e) == nil, @"端午挪一天必须拒绝");
        Check([e.localizedDescription containsString:@"假日缺"] &&
              [e.localizedDescription containsString:@"假日多"],
              @"假日挪天错误须指出缺/多（实际：%@）", e.localizedDescription);
        // 正向：改名「国庆」+ 春节拆两块，逐日集合一致 → 采纳
        NSString *renamed = [[good stringByReplacingOccurrencesOfString:@"\"国庆节\"" withString:@"\"国庆\""]
            stringByReplacingOccurrencesOfString:
                @"{\"name\":\"春节\",\"start\":\"2026-02-15\",\"end\":\"2026-02-23\"}"
            withString:
                @"{\"name\":\"春节前段\",\"start\":\"2026-02-15\",\"end\":\"2026-02-19\"},"
                @"{\"name\":\"春节后段\",\"start\":\"2026-02-20\",\"end\":\"2026-02-23\"}"];
        e = nil;
        DeskHolidayCalendar *adopted = DeskHolidayParseModelText(renamed, 2026, &e);
        Check(adopted != nil && adopted.totalHolidayDays == 33 && adopted.swapWorkdayKeys.count == 6,
              @"改名/拆块但逐日一致应采纳（实际：%@）", e.localizedDescription);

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

        // —— 毒缓存回退：过 Valid 但与内置不一致（漏 9/20 调休）→ LoadCache nil，active 回退内置 ——
        NSMutableArray *poisonSwaps = [c26.swapWorkdayKeys mutableCopy];
        [poisonSwaps removeObject:@20260920];
        DeskHolidayCalendar *poison = [[DeskHolidayCalendar alloc] initWithYear:2026
            holidays:c26.holidays swapWorkdayKeys:poisonSwaps source:@"model" syncedAt:[NSDate date]];
        Check(DeskHolidayCalendarValid(poison, NULL), @"漏调休毒日历仍能过硬校验（数量规则拦不住）");
        Check(DeskHolidaySaveCache(poison, tmp, &e), @"毒缓存落盘成功");
        Check(DeskHolidayLoadCache(2026, tmp) == nil, @"毒缓存加载必须被语义闸拒绝");
        DeskHolidaySync *poisonSync = [[DeskHolidaySync alloc] initWithCacheDir:tmp];
        DeskHolidayCalendar *fallback = [poisonSync activeCalendarForYear:2026];
        Check(fallback != nil && fallback.totalHolidayDays == 33 && fallback.swapWorkdayKeys.count == 6 &&
              [fallback.source isEqualToString:@"builtin"], @"毒缓存下 active 回退内置（33 天 6 调休）");
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

        // —— Sync 编排：有内置表年份不调模型（route nil 也成功）；无内置表年份无 Key 才 NotConfigured ——
        DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:tmp];
        Check([sync activeCalendarForYear:2026].totalHolidayDays == 33, @"无缓存时 active=内置");
        Check([sync activeCalendarForYear:2028] == nil, @"无内置无缓存年份 active=nil");
        __block BOOL done = NO; __block NSError *gotErr = nil; __block DeskHolidayCalendar *gotCal = nil;
        sync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
            done = YES; gotErr = err; gotCal = active;
        };
        [sync syncYear:2026 route:nil];
        Check(done && gotErr == nil && gotCal.totalHolidayDays == 33 &&
              [gotCal.source isEqualToString:@"builtin"], @"有内置表年份不调模型：route nil 也直接采用内置");
        Check(!sync.isSyncing && sync.lastError == nil, @"内置采用后无错误留档");
        done = NO; gotErr = nil; gotCal = nil;
        [sync syncYear:2028 route:nil];
        Check(done && gotErr.code == DeskModelClientErrorNotConfigured, @"无内置表年份无 Key 应 NotConfigured");
        Check(gotCal == nil && !sync.isSyncing, @"无内置无 Key 时 active=nil");
        Check(sync.lastError != nil, @"lastError 留档");

        printf("verify_holidays: %d 通过, %d 失败\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
