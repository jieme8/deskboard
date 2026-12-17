#import "payclock.h"
#import <math.h>

const double kDeskPayMonthlySalary = 13045.0;

static const NSInteger kDeskPayDayStart = 8 * 3600 + 30 * 60;       // 08:30
static const NSInteger kDeskPayBreakStart = 11 * 3600;              // 11:00
static const NSInteger kDeskPayBreakEnd = 11 * 3600 + 30 * 60;      // 11:30
static const NSInteger kDeskPayDayEnd = 17 * 3600;                  // 17:00

NSString *DeskPayTimeText(NSInteger seconds) {
    seconds = MIN(MAX(seconds, 0), 86399);
    return [NSString stringWithFormat:@"%02ld:%02ld", (long)(seconds / 3600),
            (long)((seconds % 3600) / 60)];
}

BOOL DeskPayParseTimeText(NSString *input, NSInteger *outSeconds) {
    if (![input isKindOfClass:[NSString class]]) return NO;
    NSString *s = [input stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSPredicate *plain = [NSPredicate predicateWithFormat:@"SELF MATCHES %@",
                          @"([01][0-9]|2[0-3]):[0-5][0-9]"];
    if (![plain evaluateWithObject:s]) return NO;
    NSArray<NSString *> *parts = [s componentsSeparatedByString:@":"];
    NSInteger value = parts[0].integerValue * 3600 + parts[1].integerValue * 60;
    if (outSeconds) *outSeconds = value;
    return YES;
}

static NSError *PayScheduleError(NSString *message) {
    return [NSError errorWithDomain:@"DeskPay" code:2
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

DeskPaySchedule DeskPayDefaultSchedule(void) {
    return (DeskPaySchedule){
        .startSeconds = kDeskPayDayStart,
        .breakStartSeconds = kDeskPayBreakStart,
        .breakEndSeconds = kDeskPayBreakEnd,
        .endSeconds = kDeskPayDayEnd,
        .lunchEnabled = YES,
    };
}

BOOL DeskPayScheduleFromInputs(NSString *start, NSString *breakStart, NSString *breakEnd,
                               NSString *end, BOOL lunchEnabled,
                               DeskPaySchedule *outSchedule, NSError **err) {
    DeskPaySchedule schedule = {0};
    if (!DeskPayParseTimeText(start, &schedule.startSeconds)) {
        if (err) *err = PayScheduleError(@"上班时间格式应为 HH:mm。");
        return NO;
    }
    if (!DeskPayParseTimeText(end, &schedule.endSeconds)) {
        if (err) *err = PayScheduleError(@"下班时间格式应为 HH:mm。");
        return NO;
    }
    schedule.lunchEnabled = lunchEnabled;
    if (lunchEnabled) {
        if (!DeskPayParseTimeText(breakStart, &schedule.breakStartSeconds)) {
            if (err) *err = PayScheduleError(@"午休开始格式应为 HH:mm。");
            return NO;
        }
        if (!DeskPayParseTimeText(breakEnd, &schedule.breakEndSeconds)) {
            if (err) *err = PayScheduleError(@"午休结束格式应为 HH:mm。");
            return NO;
        }
    } else {
        DeskPayParseTimeText(breakStart, &schedule.breakStartSeconds);
        DeskPayParseTimeText(breakEnd, &schedule.breakEndSeconds);
    }
    if (!DeskPayValidateSchedule(schedule, err)) return NO;
    if (outSchedule) *outSchedule = schedule;
    return YES;
}

static double PayEffectiveSeconds(DeskPaySchedule schedule);

BOOL DeskPayValidateSchedule(DeskPaySchedule schedule, NSError **err) {
    if (schedule.startSeconds < 0 || schedule.startSeconds >= 86400 ||
        schedule.endSeconds < 0 || schedule.endSeconds >= 86400) {
        if (err) *err = PayScheduleError(@"作息时间必须在 00:00–23:59 之间。");
        return NO;
    }
    if (schedule.startSeconds % 60 != 0 || schedule.endSeconds % 60 != 0) {
        if (err) *err = PayScheduleError(@"作息时间必须对齐整分钟。");
        return NO;
    }
    if (schedule.startSeconds >= schedule.endSeconds) {
        if (err) *err = PayScheduleError(@"下班时间必须晚于上班时间，暂不支持跨夜班次。");
        return NO;
    }
    if (schedule.lunchEnabled) {
        if (schedule.breakStartSeconds < schedule.startSeconds ||
            schedule.breakEndSeconds > schedule.endSeconds) {
            if (err) *err = PayScheduleError(@"午休必须完整落在上班与下班之间。");
            return NO;
        }
        if (schedule.breakStartSeconds > schedule.breakEndSeconds) {
            if (err) *err = PayScheduleError(@"午休结束不能早于午休开始。");
            return NO;
        }
        if (schedule.breakStartSeconds % 60 != 0 || schedule.breakEndSeconds % 60 != 0) {
            if (err) *err = PayScheduleError(@"午休时间必须对齐整分钟。");
            return NO;
        }
    }
    if (PayEffectiveSeconds(schedule) < 60.0) {
        if (err) *err = PayScheduleError(@"每天必须至少保留 1 分钟有效工时。");
        return NO;
    }
    return YES;
}

NSString *DeskPayScheduleString(DeskPaySchedule schedule) {
    return [NSString stringWithFormat:@"%@|%@|%@|%@|%@",
            DeskPayTimeText(schedule.startSeconds), DeskPayTimeText(schedule.breakStartSeconds),
            DeskPayTimeText(schedule.breakEndSeconds), DeskPayTimeText(schedule.endSeconds),
            schedule.lunchEnabled ? @"1" : @"0"];
}

BOOL DeskPayScheduleFromString(NSString *encoded, DeskPaySchedule *outSchedule, NSError **err) {
    if (![encoded isKindOfClass:[NSString class]]) {
        if (err) *err = PayScheduleError(@"作息存档格式无效。");
        return NO;
    }
    NSArray<NSString *> *parts = [encoded componentsSeparatedByString:@"|"];
    if (parts.count != 5 || ![@[@"0", @"1"] containsObject:parts[4]]) {
        if (err) *err = PayScheduleError(@"作息存档格式无效。");
        return NO;
    }
    return DeskPayScheduleFromInputs(parts[0], parts[1], parts[2], parts[3],
                                     [parts[4] isEqualToString:@"1"], outSchedule, err);
}

static double PayEffectiveSeconds(DeskPaySchedule schedule) {
    double seconds = (double)(schedule.endSeconds - schedule.startSeconds);
    if (schedule.lunchEnabled) seconds -= (double)(schedule.breakEndSeconds - schedule.breakStartSeconds);
    return seconds;
}

static NSString *PayHoursText(double seconds) {
    double hours = seconds / 3600.0;
    if (fabs(hours - round(hours)) < 1e-9) return [NSString stringWithFormat:@"%.0f", hours];
    return [NSString stringWithFormat:@"%.2f", hours];
}

NSString *DeskPayScheduleSummaryText(DeskPaySchedule schedule) {
    NSString *span = [NSString stringWithFormat:@"%@–%@", DeskPayTimeText(schedule.startSeconds),
                      DeskPayTimeText(schedule.endSeconds)];
    if (!schedule.lunchEnabled) return [span stringByAppendingString:@" · 无午休"];
    return [NSString stringWithFormat:@"%@ · 午休 %@–%@", span,
            DeskPayTimeText(schedule.breakStartSeconds), DeskPayTimeText(schedule.breakEndSeconds)];
}

NSString *DeskPayScheduleBasisText(DeskPaySchedule schedule) {
    if (!DeskPayValidateSchedule(schedule, NULL)) schedule = DeskPayDefaultSchedule();
    NSString *span = [NSString stringWithFormat:@"%@–%@", DeskPayTimeText(schedule.startSeconds),
                      DeskPayTimeText(schedule.endSeconds)];
    NSString *lunch = schedule.lunchEnabled
        ? [NSString stringWithFormat:@"%@–%@ 冻结", DeskPayTimeText(schedule.breakStartSeconds),
           DeskPayTimeText(schedule.breakEndSeconds)]
        : @"无午休";
    return [NSString stringWithFormat:@"%@ · %@ · %@ 小时 · 假日不计薪", span, lunch,
            PayHoursText(PayEffectiveSeconds(schedule))];
}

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

// 距下一个出勤日上班时间的秒数（休息日 / 下班后给调度器兜底用）
static double PaySecondsUntilNextWorkStart(NSDate *now, NSCalendar *calendar,
                                           DeskHolidayCalendar *holidays,
                                           DeskPaySchedule schedule) {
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
        dc.hour = schedule.startSeconds / 3600;
        dc.minute = (schedule.startSeconds % 3600) / 60;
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
    return DeskPayComputeWithSchedule(now, monthlySalary, calendar, holidays,
                                      DeskPayDefaultSchedule());
}

DeskPaySnapshot DeskPayComputeWithSchedule(NSDate *now, double monthlySalary,
                                          NSCalendar *calendar, DeskHolidayCalendar *holidays,
                                          DeskPaySchedule schedule) {
    if (!DeskPayValidateSchedule(schedule, NULL)) schedule = DeskPayDefaultSchedule();
    double effectiveSeconds = PayEffectiveSeconds(schedule);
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
    BOOL workday = swap || (weekdayWork && !hol);   // 出勤日 = 周一~五非假日 + 调休补班
    s.isHoliday = hol;
    s.isSwapWorkday = swap;
    s.isWorkday = workday;
    s.holidayIndex = hol ? [holidays holidayIndexForKey:todayKey] : -1;

    NSInteger totalDays = PayDaysInMonth(year, month, cal);
    NSInteger totalWorkdays = 0, done = 0, holsDone = 0;
    for (NSInteger d = 1; d <= totalDays; d++) {
        NSInteger key = DeskDayKey(year, month, d);
        BOOL h = [holidays isHolidayKey:key];
        BOOL sw = [holidays isSwapWorkdayKey:key];
        BOOL wd = PayWeekdayIsWorkday(PayWeekdayForDay(year, month, d, cal));
        if (sw || (wd && !h)) { totalWorkdays++; if (d < day) done++; }
        if (h && d < day) holsDone++;
    }
    if (totalWorkdays <= 0) totalWorkdays = 1;   // 防御除零；正常月份不会走到
    s.totalWorkdays = totalWorkdays;
    s.workdaysDone = done;
    s.workdayIndex = workday ? done + 1 : 0;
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
    s.dailyPay = monthlySalary / (double)totalWorkdays;
    s.hourlyPay = s.dailyPay / (effectiveSeconds / 3600.0);
    s.effectiveSeconds = effectiveSeconds;
    s.schedule = schedule;
    s.isBreakWindow = schedule.lunchEnabled && sod >= schedule.breakStartSeconds && sod < schedule.breakEndSeconds;

    if (hol) {
        s.phase = DeskPayPhaseHoliday;
    } else if (!workday) {
        s.phase = DeskPayPhaseOffDay;
    } else if (sod < schedule.startSeconds) {
        s.phase = DeskPayPhaseBeforeWork;
    } else if (s.isBreakWindow) {
        s.phase = DeskPayPhaseBreak;
    } else if (sod < schedule.endSeconds) {
        s.phase = DeskPayPhaseWorking;
    } else {
        s.phase = DeskPayPhaseAfterWork;
    }

    // 今日有效累计按配置窗口计算，午休冻结，下班封顶。
    // 只有出勤日进账：法定假日落工作日或周末一律不计。
    BOOL accrues = workday;
    double elapsed = 0;
    if (accrues) {
        if (sod <= schedule.startSeconds) {
            elapsed = 0;
        } else if (sod >= schedule.endSeconds) {
            elapsed = effectiveSeconds;
        } else if (s.isBreakWindow) {
            elapsed = (double)(schedule.breakStartSeconds - schedule.startSeconds);
        } else {
            elapsed = (double)(sod - schedule.startSeconds);
            if (schedule.lunchEnabled && sod >= schedule.breakEndSeconds) {
                elapsed -= (double)(schedule.breakEndSeconds - schedule.breakStartSeconds);
            }
        }
    }
    elapsed = MIN(MAX(elapsed, 0.0), effectiveSeconds);
    s.elapsedSeconds = elapsed;
    s.remainingSeconds = MAX(0.0, effectiveSeconds - elapsed);

    s.todayProgress = elapsed / effectiveSeconds;
    s.todayEarned = s.dailyPay * s.todayProgress;
    s.totalEarned = (double)done * s.dailyPay + s.todayEarned;
    s.yearEarned = (double)(month - 1) * monthlySalary + s.totalEarned;
    s.monthProgress = s.totalEarned / monthlySalary;

    BOOL paused = s.isBreakWindow;
    s.perSecond = (!paused && elapsed > 0 && elapsed < effectiveSeconds)
        ? s.dailyPay / effectiveSeconds : 0.0;

    if (accrues) {
        if (sod < schedule.startSeconds) {
            s.secondsToNextPhase = (double)(schedule.startSeconds - sod);
        } else if (schedule.lunchEnabled && sod < schedule.breakStartSeconds) {
            s.secondsToNextPhase = (double)(schedule.breakStartSeconds - sod);
        } else if (s.isBreakWindow) {
            s.secondsToNextPhase = (double)(schedule.breakEndSeconds - sod);
        } else if (sod < schedule.endSeconds) {
            s.secondsToNextPhase = (double)(schedule.endSeconds - sod);
        } else {
            s.secondsToNextPhase = PaySecondsUntilNextWorkStart(now, cal, holidays, schedule);
        }
    } else {
        s.secondsToNextPhase = PaySecondsUntilNextWorkStart(now, cal, holidays, schedule);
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

NSUInteger DeskPayRollClaimMask(NSUInteger mask, NSInteger fromAbs, NSInteger toAbs) {
    if (fromAbs <= 0) return mask;
    NSInteger k = toAbs - fromAbs;
    if (k >= 12 || k <= -12) return 0;
    // bit i = 距窗口末端 i 个月。末端前移（前进）时，已领态向更大 i 平移（<<k），最早月滑出丢弃；
    // 末端回退（回拨）时向更小 i 平移（>>k），最新月滑出丢弃。
    if (k > 0) return (NSUInteger)(((unsigned long long)mask << k) & 0xFFFULL);
    return (NSUInteger)((unsigned long long)mask >> (-k));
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
