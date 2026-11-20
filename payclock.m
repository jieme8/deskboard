#import "payclock.h"
#import <math.h>

const double kDeskPayMonthlySalary = 13045.0;

static const NSInteger kDeskPayDayStart = 8 * 3600 + 30 * 60;       // 08:30
static const NSInteger kDeskPayBreakStart = 11 * 3600;              // 11:00
static const NSInteger kDeskPayBreakEnd = 11 * 3600 + 30 * 60;      // 11:30
static const NSInteger kDeskPayDayEnd = 17 * 3600;                  // 17:00
static const double kDeskPayEffectiveSeconds = 8.0 * 3600.0;        // 28800

static NSCalendar *PayCalendar(NSCalendar *calendar) {
    if (calendar) return calendar;
    NSCalendar *c = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
    c.timeZone = [NSTimeZone localTimeZone];
    return c;
}

// 周一至周五；节假日/调休由注入日历修正（nil = 纯周末口径）。NSCalendar 的 weekday：1=周日 … 7=周六。
static BOOL PayWeekdayIsWorkday(NSInteger weekday) {
    return weekday >= 2 && weekday <= 6;
}

static NSInteger PayWeekdayForDay(NSInteger year, NSInteger month, NSInteger day,
                                  NSCalendar *calendar) {
    NSDateComponents *dc = [NSDateComponents new];
    dc.year = year;
    dc.month = month;
    dc.day = day;
    NSDate *date = [calendar dateFromComponents:dc];
    if (!date) return 1;
    return [calendar component:NSCalendarUnitWeekday fromDate:date];
}

static NSInteger PayDaysInMonth(NSInteger year, NSInteger month, NSCalendar *calendar) {
    NSDateComponents *dc = [NSDateComponents new];
    dc.year = year;
    dc.month = month;
    dc.day = 1;
    NSDate *first = [calendar dateFromComponents:dc];
    if (!first) return 30;
    NSRange range = [calendar rangeOfUnit:NSCalendarUnitDay
                                   inUnit:NSCalendarUnitMonth
                                  forDate:first];
    return (NSInteger)range.length;
}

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

BOOL DeskPayParseSalaryInput(NSString *input, double *outValue, NSError **err) {
    NSString *s = [input stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    for (NSString *ch in @[@"¥", @"￥", @",", @" "]) {
        s = [s stringByReplacingOccurrencesOfString:ch withString:@""];
    }
    NSNumberFormatter *nf = [NSNumberFormatter new];
    nf.numberStyle = NSNumberFormatterDecimalStyle;
    nf.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    // 只收_plain 十进制（拒科学计数法/十六进制/NaN 等_formatter 会宽松收下的形态）
    NSPredicate *plain = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"\\+?[0-9]+(\\.[0-9]+)?"];
    NSNumber *num = [plain evaluateWithObject:s] ? [nf numberFromString:s] : nil;
    double v = num ? num.doubleValue : NAN;
    if (!num || !isfinite(v) || v <= 0 || v > 1e7) {
        if (err) {
            *err = [NSError errorWithDomain:@"DeskPay" code:1
                                   userInfo:@{NSLocalizedDescriptionKey:
                                              @"月薪需为 0 到 1000 万之间的数字（元）"}];
        }
        return NO;
    }
    if (outValue) *outValue = v;
    return YES;
}

NSString *DeskPayMoneyText(double v) {
    if (!isfinite(v)) return @"—";
    BOOL negative = v < 0;
    if (negative) v = -v;
    NSString *raw = [NSString stringWithFormat:@"%.2f", v];
    NSArray<NSString *> *parts = [raw componentsSeparatedByString:@"."];
    NSString *integer = parts.count > 0 ? parts[0] : @"0";
    NSString *decimal = parts.count > 1 ? parts[1] : @"00";
    NSMutableString *grouped = [NSMutableString stringWithCapacity:integer.length + 4];
    NSUInteger n = integer.length;
    for (NSUInteger i = 0; i < n; i++) {
        if (i > 0 && (n - i) % 3 == 0) [grouped appendString:@","];
        [grouped appendFormat:@"%C", [integer characterAtIndex:i]];
    }
    return [NSString stringWithFormat:@"%@%@.%@", negative ? @"-" : @"", grouped, decimal];
}

NSString *DeskPayClockText(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    long total = (long)floor(seconds);
    long h = total / 3600;
    long m = (total % 3600) / 60;
    long sec = total % 60;
    return [NSString stringWithFormat:@"%02ld:%02ld:%02ld", h, m, sec];
}

NSString *DeskPayCountdownText(double seconds) {
    if (!isfinite(seconds) || seconds < 0) seconds = 0;
    long total = (long)ceil(seconds);
    long h = total / 3600;
    long m = (total % 3600) / 60;
    long sec = total % 60;
    if (h > 0) return [NSString stringWithFormat:@"%02ld:%02ld:%02ld", h, m, sec];
    return [NSString stringWithFormat:@"%02ld:%02ld", m, sec];
}

NSString *DeskPayPhaseText(DeskPaySnapshot s) {
    if (s.isHoliday) return @"法定假日";
    if (s.isSwapWorkday && s.phase == DeskPayPhaseWorking) return @"调休上班";
    switch (s.phase) {
        case DeskPayPhaseOffDay:
            return @"休息日";
        case DeskPayPhaseBeforeWork:
            return @"未上班";
        case DeskPayPhaseBreak:
            return @"午休";
        case DeskPayPhaseWorking:
            return @"工作中";
        case DeskPayPhaseAfterWork:
            return @"今日已下班";
        case DeskPayPhaseHoliday:
            return @"法定假日";
    }
    return @"—";
}

NSString *DeskPayDateText(DeskPaySnapshot s) {
    static NSString *const names[] = {
        @"", @"星期日", @"星期一", @"星期二", @"星期三", @"星期四", @"星期五", @"星期六"
    };
    NSString *week = (s.weekday >= 1 && s.weekday <= 7) ? names[s.weekday] : @"";
    return [NSString stringWithFormat:@"%ld年%ld月%ld日 %@",
            (long)s.year, (long)s.month, (long)s.day, week];
}
