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

        printf("verify_holidays: %d 通过, %d 失败\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}