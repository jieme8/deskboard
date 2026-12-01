// 金钱计数器规则断言：逐项对账 mock/pay_vectors.json（由 tools/gen_pay_vectors.py 再生），
// 并检查 6 条不变量。向量文件缺失直接失败，避免"忘了生成"静默通过。
#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import <math.h>
#import "payclock.h"
#import "pay_view.h"
#import "holiday_calendar.h"

static int gFail = 0;
static int gPass = 0;

@interface DeskPayRedrawProbe : DeskPayView
@property (nonatomic, assign) NSUInteger redrawMarks;
@end

@implementation DeskPayRedrawProbe
- (void)setNeedsDisplay:(BOOL)flag {
    if (flag) self.redrawMarks++;
    [super setNeedsDisplay:flag];
}
@end

static void Check(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (ok) {
        gPass++;
    } else {
        gFail++;
        fprintf(stderr, "  ✗ %s\n", msg.UTF8String);
    }
}

static void CheckNear(double a, double b, NSString *field, NSString *when) {
    Check(fabs(a - b) < 1e-6, @"%@ %@: objc=%.10f py=%.10f", when, field, a, b);
}

static double Num(NSDictionary *d, NSString *key) {
    id v = d[key];
    return [v isKindOfClass:[NSNumber class]] ? [v doubleValue] : NAN;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplicationLoad();
        NSString *root = argc > 1 ? @(argv[1]) : @".";
        NSString *path = [root stringByAppendingPathComponent:@"mock/pay_vectors.json"];
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data) {
            fprintf(stderr, "缺少金标准向量：%s\n", path.UTF8String);
            return 1;
        }
        NSError *err = nil;
        NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:&err];
        if (![json isKindOfClass:[NSDictionary class]]) {
            fprintf(stderr, "向量文件解析失败：%s\n", err.localizedDescription.UTF8String);
            return 1;
        }
        NSArray<NSDictionary *> *vectors = json[@"vectors"];
        double salary = Num(json, @"salary");
        if (![vectors isKindOfClass:[NSArray class]] || vectors.count == 0 || salary <= 0) {
            fprintf(stderr, "向量文件结构不对\n");
            return 1;
        }

        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone localTimeZone];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        NSCalendar *cal = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        cal.timeZone = [NSTimeZone localTimeZone];
        DeskPayView *view = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, kPayViewWidth, kPayViewHeight)];

        for (NSDictionary *v in vectors) {
            NSString *when = v[@"now"];
            NSDate *now = [df dateFromString:when];
            Check(now != nil, @"向量时刻解析失败：%@", when);
            if (!now) continue;
            NSDateComponents *yc = [cal components:NSCalendarUnitYear fromDate:now];
            BOOL useCal = [v[@"calendar"] isEqualToString:@"builtin"];
            DeskHolidayCalendar *hc = useCal ? DeskHolidayBuiltinCalendar(yc.year) : nil;
            DeskPaySnapshot s = DeskPayComputeWithHolidays(now, salary, cal, hc);

            Check(s.totalWorkdays == [v[@"total_workdays"] integerValue],
                  @"%@ total_workdays: %ld != %ld", when,
                  (long)s.totalWorkdays, (long)[v[@"total_workdays"] integerValue]);
            Check(s.workdaysDone == [v[@"workdays_done"] integerValue],
                  @"%@ workdays_done: %ld != %ld", when,
                  (long)s.workdaysDone, (long)[v[@"workdays_done"] integerValue]);
            Check(s.workdayIndex == [v[@"workday_index"] integerValue],
                  @"%@ workday_index: %ld != %ld", when,
                  (long)s.workdayIndex, (long)[v[@"workday_index"] integerValue]);
            Check(s.isWorkday == [v[@"is_workday"] boolValue],
                  @"%@ is_workday: %d != %d", when, s.isWorkday,
                  [v[@"is_workday"] boolValue]);
            Check(s.yearTotalWorkdays == [v[@"year_total_workdays"] integerValue],
                  @"%@ year_total_workdays: %ld != %ld", when,
                  (long)s.yearTotalWorkdays, (long)[v[@"year_total_workdays"] integerValue]);
            Check(s.yearWorkdaysDone == [v[@"year_workdays_done"] integerValue],
                  @"%@ year_workdays_done: %ld != %ld", when,
                  (long)s.yearWorkdaysDone, (long)[v[@"year_workdays_done"] integerValue]);
            Check(s.yearWorkdayIndex == [v[@"year_workday_index"] integerValue],
                  @"%@ year_workday_index: %ld != %ld", when,
                  (long)s.yearWorkdayIndex, (long)[v[@"year_workday_index"] integerValue]);

            CheckNear(s.dailyPay, Num(v, @"daily_pay"), @"daily_pay", when);
            CheckNear(s.hourlyPay, Num(v, @"hourly_pay"), @"hourly_pay", when);
            CheckNear(s.elapsedSeconds, Num(v, @"elapsed_seconds"), @"elapsed_seconds", when);
            CheckNear(s.remainingSeconds, Num(v, @"remaining_seconds"), @"remaining_seconds", when);
            CheckNear(s.todayEarned, Num(v, @"today_earned"), @"today_earned", when);
            CheckNear(s.totalEarned, Num(v, @"total_earned"), @"total_earned", when);
            CheckNear(s.yearEarned, Num(v, @"year_earned"), @"year_earned", when);
            CheckNear(s.todayProgress, Num(v, @"today_progress"), @"today_progress", when);
            CheckNear(s.monthProgress, Num(v, @"month_progress"), @"month_progress", when);
            CheckNear(s.perSecond, Num(v, @"per_second"), @"per_second", when);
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
            if ([v[@"paused"] boolValue]) {
                Check(s.perSecond == 0.0, @"%@ 冻结期 perSecond 必须为 0", when);
            }

            // 视图层：两行工作日必须真的按"当月/今年第几个"排版
            [view updateSnapshot:s];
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
            Check([view.monthWorkdayTextForVerify isEqualToString:expectMonth],
                  @"%@ 本月工作日行：%@ != %@", when,
                  view.monthWorkdayTextForVerify, expectMonth);
            Check([view.yearWorkdayTextForVerify isEqualToString:expectYearText],
                  @"%@ 今年工作日行：%@ != %@", when,
                  view.yearWorkdayTextForVerify, expectYearText);

            // 日期行：字段与文案都要和终端版一致
            NSDateComponents *dc = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth |
                                                    NSCalendarUnitDay | NSCalendarUnitWeekday)
                                           fromDate:now];
            Check(s.year == dc.year && s.month == dc.month && s.day == dc.day &&
                  s.weekday == dc.weekday,
                  @"%@ 日期字段：%ld-%ld-%ld w%ld", when,
                  (long)s.year, (long)s.month, (long)s.day, (long)s.weekday);
            NSArray<NSString *> *weekNames = @[@"", @"星期日", @"星期一", @"星期二",
                                               @"星期三", @"星期四", @"星期五", @"星期六"];
            NSString *expectDate = [NSString stringWithFormat:@"%ld年%ld月%ld日 %@",
                                    (long)dc.year, (long)dc.month, (long)dc.day,
                                    weekNames[dc.weekday]];
            Check([DeskPayDateText(s) isEqualToString:expectDate],
                  @"%@ 日期文案：%@ != %@", when, DeskPayDateText(s), expectDate);
            Check([view.dateTextForVerify isEqualToString:expectDate],
                  @"%@ 卡面日期行：%@ != %@", when,
                  view.dateTextForVerify, expectDate);

            // 药丸只留状态词：不能出现钟点、时长或倒计时
            Check([view.phaseTextForVerify isEqualToString:DeskPayPhaseText(s)],
                  @"%@ 药丸文案：%@", when, view.phaseTextForVerify);
            Check([view.phaseTextForVerify rangeOfCharacterFromSet:
                   [NSCharacterSet characterSetWithCharactersInString:@"0123456789:–"]].location
                  == NSNotFound,
                  @"%@ 药丸里不应带时间：%@", when, view.phaseTextForVerify);

            // 百分比统一两位小数
            Check([view.monthTextForVerify isEqualToString:
                   [NSString stringWithFormat:@"%.2f%%", s.monthProgress * 100.0]],
                  @"%@ 月进度两位小数：%@", when, view.monthTextForVerify);
            Check([view.todayPctTextForVerify isEqualToString:
                   [NSString stringWithFormat:@"今日 %.2f%%", s.todayProgress * 100.0]],
                  @"%@ 今日进度两位小数：%@", when, view.todayPctTextForVerify);

            // 不变量
            Check(s.elapsedSeconds >= 0.0 && s.elapsedSeconds <= 28800.0,
                  @"%@ elapsed 越界：%.3f", when, s.elapsedSeconds);
            CheckNear(s.todayEarned, s.dailyPay * s.elapsedSeconds / 28800.0,
                      @"不变量 today", when);
            CheckNear(s.totalEarned, s.paidDaysDone * s.dailyPay + s.todayEarned,
                      @"不变量 total", when);
            NSDateComponents *mc = [cal components:NSCalendarUnitMonth fromDate:now];
            double expectYear = (double)(mc.month - 1) * salary + s.totalEarned;
            CheckNear(s.yearEarned, expectYear, @"不变量 year", when);
            if (s.phase == DeskPayPhaseBreak) {
                Check(s.perSecond == 0.0, @"%@ 午休时 perSecond 必须为 0", when);
            }
            BOOL paidToday = (s.weekday >= 2 && s.weekday <= 6) || s.isSwapWorkday;
            if (!paidToday) {
                Check(s.elapsedSeconds == 0.0, @"%@ 非计薪日 elapsed 必须为 0", when);
            }
        }

        // 格式化
        Check([DeskPayMoneyText(7959.0) isEqualToString:@"7,959.00"], @"金额千分位 7959");
        Check([DeskPayMoneyText(138409.0) isEqualToString:@"138,409.00"], @"金额千分位 138409");
        Check([DeskPayMoneyText(0.0) isEqualToString:@"0.00"], @"金额 0");
        Check([DeskPayMoneyText(621.19) isEqualToString:@"621.19"], @"金额 621.19");
        Check([DeskPayClockText(23400.0) isEqualToString:@"06:30:00"], @"时长 06:30:00");
        Check([DeskPayClockText(28800.0) isEqualToString:@"08:00:00"], @"时长 08:00:00");

        DeskPaySnapshot brk;
        memset(&brk, 0, sizeof brk);
        brk.phase = DeskPayPhaseBreak;
        Check([DeskPayPhaseText(brk) isEqualToString:@"午休"], @"午休文案");
        brk.phase = DeskPayPhaseWorking;
        Check([DeskPayPhaseText(brk) isEqualToString:@"工作中"], @"工作中文案");
        brk.phase = DeskPayPhaseBeforeWork;
        Check([DeskPayPhaseText(brk) isEqualToString:@"未上班"], @"未上班文案");
        brk.phase = DeskPayPhaseAfterWork;
        Check([DeskPayPhaseText(brk) isEqualToString:@"今日已下班"], @"已下班文案");
        brk.phase = DeskPayPhaseOffDay;
        Check([DeskPayPhaseText(brk) isEqualToString:@"休息日"], @"休息日文案");

        // 日期行固定样例：2026-11-19 是星期四
        NSDate *fixDate = [df dateFromString:@"2026-11-19 10:00:00"];
        DeskPaySnapshot fixed = DeskPayCompute(fixDate, salary, cal);
        Check([DeskPayDateText(fixed) isEqualToString:@"2026年11月19日 星期四"],
              @"日期文案固定样例：%@", DeskPayDateText(fixed));

        // 整值也要补两位：下班后今日进度 100.00%
        NSDate *doneDay = [df dateFromString:@"2026-11-18 18:10:00"];
        [view updateSnapshot:DeskPayCompute(doneDay, salary, cal)];
        Check([view.todayPctTextForVerify isEqualToString:@"今日 100.00%"],
              @"今日进度整值补两位：%@", view.todayPctTextForVerify);

        // 调度边界：下班后 secondsToNextPhase 必须指向下一个出勤日 08:30
        //（跳过法定假日、纳入调休班）——scheduleNextPayTick 的 AfterWork/OffDay 档靠它定闹钟
        DeskHolidayCalendar *sched26 = DeskHolidayBuiltinCalendar(2026);
        NSArray<NSArray<NSString *> *> *schedCases = @[
            @[@"2026-09-30 18:00:00", @"2026-10-08 08:30:00"],   // 下班后跳过国庆 10/1–7
            @[@"2026-10-09 18:00:00", @"2026-10-10 08:30:00"],   // 周五下班后 → 调休周六
            @[@"2026-10-10 18:00:00", @"2026-10-12 08:30:00"],   // 调休周六下班后 → 周一
        ];
        for (NSArray<NSString *> *pair in schedCases) {
            NSDate *from = [df dateFromString:pair[0]];
            NSDate *to = [df dateFromString:pair[1]];
            Check(from != nil && to != nil, @"调度边界时刻解析失败：%@", pair[0]);
            if (!from || !to) continue;
            DeskPaySnapshot ss = DeskPayComputeWithHolidays(from, salary, cal, sched26);
            double expect = [to timeIntervalSinceDate:from];
            Check(fabs(ss.secondsToNextPhase - expect) <= 1.0,
                  @"%@ 调度边界：secondsToNextPhase=%.1f 应指向 %@（期望差 %.1f）",
                  pair[0], ss.secondsToNextPhase, pair[1], expect);
        }

        // 金额显隐：主金额与今日金额同步遮罩；原始快照文本及其它行保持不变。
        NSDate *maskDay = [df dateFromString:@"2026-11-19 10:00:00"];
        DeskPaySnapshot maskSnap = DeskPayComputeWithHolidays(maskDay, salary, cal, nil);
        [view setAmountHidden:NO];
        [view updateSnapshot:maskSnap];
        NSString *realAmount = [view currentPrimaryTextForVerify];
        NSString *realYear = [view yearTextForVerify];
        NSString *realToday = [view todayTextForVerify];
        NSString *realTodayPct = [view todayPctTextForVerify];
        NSString *realMonthWorkday = [view monthWorkdayTextForVerify];
        NSString *realYearWorkday = [view yearWorkdayTextForVerify];
        Check(![view isAmountMaskedForVerify], @"默认态：金额未隐藏");
        Check([realAmount hasPrefix:@"¥ "] && [realAmount rangeOfString:@"•"].location == NSNotFound,
              @"默认态：本月金额为真实金额 %@", realAmount);
        Check([realToday hasPrefix:@"¥ "] && [realToday rangeOfString:@"•"].location == NSNotFound,
              @"默认态：今日金额为真实金额 %@", realToday);
        Check([[view currentTodayTextForVerify] isEqualToString:realToday],
              @"默认态：今日实际绘制文本为真实金额 %@", realToday);
        [view setAmountHidden:YES];
        Check([view isAmountMaskedForVerify], @"隐藏态：mask 标记置位");
        Check([[view currentPrimaryTextForVerify] isEqualToString:DeskPayMaskedAmountText],
              @"隐藏态：主金额为等宽掩码 %@", [view currentPrimaryTextForVerify]);
        Check([[view currentTodayTextForVerify] isEqualToString:DeskPayMaskedAmountText],
              @"隐藏态：今日金额为等宽掩码 %@", [view currentTodayTextForVerify]);
        Check([[view todayTextForVerify] isEqualToString:realToday],
              @"隐藏态：今日原始快照文本不变");
        Check([[view yearTextForVerify] isEqualToString:realYear], @"隐藏态：今年金额不变");
        Check([[view todayPctTextForVerify] isEqualToString:realTodayPct], @"隐藏态：今日百分比不变");
        Check([[view monthWorkdayTextForVerify] isEqualToString:realMonthWorkday],
              @"隐藏态：本月工作日行不变");
        Check([[view yearWorkdayTextForVerify] isEqualToString:realYearWorkday],
              @"隐藏态：今年工作日行不变");
        NSRect eye = [view eyeButtonRectForVerify];
        Check(eye.origin.x >= 0 && NSMaxX(eye) <= kPayViewWidth &&
              eye.origin.y >= 0 && NSMaxY(eye) <= kPayViewHeight,
              @"眼睛按钮在卡内：%@", NSStringFromRect(eye));
        NSRect pill = NSMakeRect(kPayViewWidth - 14 - 34, 10, 34, 13);  // 最窄胶囊
        Check(NSMaxX(eye) <= pill.origin.x, @"眼睛按钮不与状态胶囊重叠");
        [view setAmountHidden:NO];
        Check(![view isAmountMaskedForVerify] &&
              [[view currentPrimaryTextForVerify] isEqualToString:realAmount],
              @"切回显示态：主金额恢复 %@", [view currentPrimaryTextForVerify]);
        Check([[view currentTodayTextForVerify] isEqualToString:realToday],
              @"切回显示态：今日金额恢复 %@", [view currentTodayTextForVerify]);

        // 悬停明细：日薪/时薪/每秒不上卡面，四行与工时口径在这里对账
        Check(kDeskPayHoverSize.width == 260.0 && kDeskPayHoverSize.height == 98.0,
              @"无日历明细尺寸 260×98");
        Check([DeskPayHoverView sizeForCalendar:nil].height == 98.0, @"sizeForCalendar nil=98");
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
        DeskPayHoverView *hover = [[DeskPayHoverView alloc]
            initWithFrame:NSMakeRect(0, 0, kDeskPayHoverSize.width, kDeskPayHoverSize.height)];
        hover.monthlySalary = salary;
        hover.dailyPay = 621.19;
        hover.hourlyPay = 77.64875;
        hover.perSecond = 0.021569;
        hover.phase = DeskPayPhaseWorking;
        Check([hover.monthlyLine isEqualToString:@"¥ 13,045.00"], @"明细月薪：%@", hover.monthlyLine);
        Check([hover.dailyLine isEqualToString:@"¥ 621.19"], @"明细日薪：%@", hover.dailyLine);
        Check([hover.hourlyLine isEqualToString:@"¥ 77.65"], @"明细时薪：%@", hover.hourlyLine);
        Check([hover.perSecondLine isEqualToString:@"+¥ 0.0216"], @"明细每秒：%@", hover.perSecondLine);
        hover.phase = DeskPayPhaseBreak;
        Check([hover.perSecondLine hasSuffix:@"（午休冻结）"], @"午休每秒必须标冻结：%@",
              hover.perSecondLine);
        Check([hover.basisLine rangeOfString:@"11:00–11:30"].location != NSNotFound &&
              [hover.basisLine rangeOfString:@"8 小时"].location != NSNotFound,
              @"明细口径必须写清冻结时段与 8 小时：%@", hover.basisLine);

        // 月薪手动设置：输入解析/校验（纯函数）+ 自定义月薪按比例缩放 + ≤0 回退默认
        double parsed = 0; NSError *perr = nil;
        Check(DeskPayParseSalaryInput(@"15000", &parsed, &perr) && fabs(parsed - 15000.0) < 1e-9,
              @"月薪解析 15000：%.2f err=%@", parsed, perr);
        perr = nil;
        Check(DeskPayParseSalaryInput(@"¥13,045.50", &parsed, &perr) && fabs(parsed - 13045.5) < 1e-9,
              @"月薪解析带¥千分位：%.2f err=%@", parsed, perr);
        perr = nil;
        Check(DeskPayParseSalaryInput(@"  15000  ", &parsed, &perr) && fabs(parsed - 15000.0) < 1e-9,
              @"月薪解析容忍首尾空格：%.2f", parsed);
        perr = nil;
        Check(DeskPayParseSalaryInput(@"13045.5", &parsed, &perr) && fabs(parsed - 13045.5) < 1e-9,
              @"月薪解析小数：%.2f", parsed);
        NSArray<NSString *> *badInputs = @[@"", @"abc", @"-5", @"0", @"20000000", @"1e3", @"nan", @"inf", @"12a3"];
        for (NSString *bad in badInputs) {
            perr = nil;
            Check(!DeskPayParseSalaryInput(bad, &parsed, &perr) && perr != nil,
                  @"月薪非法输入应拒绝并带原因：「%@」", bad);
        }
        // 自定义月薪：2026-11 计薪 21 天，日薪 = 20000/21；总额按新基数缩放
        NSDate *salDate = [df dateFromString:@"2026-11-18 10:00:00"];
        DeskPaySnapshot def = DeskPayComputeWithHolidays(salDate, kDeskPayMonthlySalary, cal, nil);
        DeskPaySnapshot custom = DeskPayComputeWithHolidays(salDate, 20000.0, cal, nil);
        Check(fabs(custom.dailyPay - 20000.0 / 21.0) < 1e-6,
              @"自定义月薪日薪应=20000/21：%.6f", custom.dailyPay);
        Check(fabs(custom.totalEarned - def.totalEarned * (20000.0 / kDeskPayMonthlySalary)) < 1e-6,
              @"自定义月薪总额应按比例缩放：%.6f", custom.totalEarned);
        DeskPaySnapshot zero = DeskPayComputeWithHolidays(salDate, 0.0, cal, nil);
        Check(fabs(zero.dailyPay - def.dailyPay) < 1e-9, @"月薪≤0 应回退默认 13045：%.6f", zero.dailyPay);

        // 工作日作息：默认值、严格输入、校验、存档往返与动态费率
        DeskPaySchedule defaultSchedule = DeskPayDefaultSchedule();
        Check(defaultSchedule.startSeconds == 8 * 3600 + 30 * 60 &&
              defaultSchedule.breakStartSeconds == 11 * 3600 &&
              defaultSchedule.breakEndSeconds == 11 * 3600 + 30 * 60 &&
              defaultSchedule.endSeconds == 17 * 3600 && defaultSchedule.lunchEnabled,
              @"默认作息必须保持 08:30–17:00 / 11:00–11:30");
        Check(DeskPayValidateSchedule(defaultSchedule, nil), @"默认作息必须通过校验");

        DeskPaySchedule oneMinuteSchedule = { .startSeconds = 9 * 3600,
                                              .endSeconds = 9 * 3600 + 60,
                                              .lunchEnabled = NO };
        Check(DeskPayValidateSchedule(oneMinuteSchedule, nil), @"恰好 1 分钟有效工时必须通过");
        DeskPaySchedule underOneMinuteSchedule = { .startSeconds = 9 * 3600,
                                                   .endSeconds = 9 * 3600 + 59,
                                                   .lunchEnabled = NO };
        Check(!DeskPayValidateSchedule(underOneMinuteSchedule, nil), @"不足 1 分钟有效工时必须拒绝");
        DeskPaySchedule unalignedSchedule = { .startSeconds = 9 * 3600,
                                              .breakStartSeconds = 12 * 3600 + 30,
                                              .breakEndSeconds = 13 * 3600,
                                              .endSeconds = 19 * 3600,
                                              .lunchEnabled = YES };
        Check(!DeskPayValidateSchedule(unalignedSchedule, nil), @"作息边界必须对齐整分钟");

        DeskPaySchedule customSchedule;
        memset(&customSchedule, 0, sizeof customSchedule);
        NSError *scheduleErr = nil;
        Check(DeskPayScheduleFromInputs(@"09:00", @"12:00", @"13:00", @"19:00", YES,
                                        &customSchedule, &scheduleErr) &&
              customSchedule.startSeconds == 9 * 3600 &&
              customSchedule.breakStartSeconds == 12 * 3600 &&
              customSchedule.breakEndSeconds == 13 * 3600 &&
              customSchedule.endSeconds == 19 * 3600,
              @"自定义作息解析失败：%@", scheduleErr);
        Check(DeskPayValidateSchedule(customSchedule, nil), @"有序且午休完整落在工作日内必须通过");

        DeskPaySchedule rejectedSchedule;
        memset(&rejectedSchedule, 0, sizeof rejectedSchedule);
        scheduleErr = nil;
        Check(!DeskPayScheduleFromInputs(@"09:00", @"12:00", @"13:00", @"08:00", YES,
                                         &rejectedSchedule, &scheduleErr) && scheduleErr != nil,
              @"下班早于上班必须拒绝：%@", scheduleErr);
        scheduleErr = nil;
        Check(!DeskPayScheduleFromInputs(@"09:00", @"08:00", @"13:00", @"19:00", YES,
                                         &rejectedSchedule, &scheduleErr) && scheduleErr != nil,
              @"午休早于上班必须拒绝：%@", scheduleErr);
        scheduleErr = nil;
        Check(!DeskPayScheduleFromInputs(@"09:00", @"09:00", @"19:00", @"19:00", YES,
                                         &rejectedSchedule, &scheduleErr) && scheduleErr != nil,
              @"午休占满工作日必须拒绝：%@", scheduleErr);
        DeskPaySchedule ignoredLunchSchedule;
        memset(&ignoredLunchSchedule, 0, sizeof ignoredLunchSchedule);
        scheduleErr = nil;
        Check(DeskPayScheduleFromInputs(@"09:00", @"bad", @"bad", @"18:00", NO,
                                        &ignoredLunchSchedule, &scheduleErr),
              @"关闭午休时必须忽略午休输入：%@", scheduleErr);
        DeskPaySchedule preservedLunchSchedule;
        memset(&preservedLunchSchedule, 0, sizeof preservedLunchSchedule);
        Check(DeskPayScheduleFromInputs(@"09:00", @"12:00", @"13:00", @"18:00", NO,
                                        &preservedLunchSchedule, NULL) &&
              preservedLunchSchedule.breakStartSeconds == 12 * 3600 &&
              preservedLunchSchedule.breakEndSeconds == 13 * 3600,
              @"关闭午休时仍应保留可恢复的午休时间");

        NSString *encodedSchedule = DeskPayScheduleString(customSchedule);
        DeskPaySchedule decodedSchedule;
        memset(&decodedSchedule, 0, sizeof decodedSchedule);
        scheduleErr = nil;
        Check(DeskPayScheduleFromString(encodedSchedule, &decodedSchedule, &scheduleErr) &&
              decodedSchedule.startSeconds == customSchedule.startSeconds &&
              decodedSchedule.breakStartSeconds == customSchedule.breakStartSeconds &&
              decodedSchedule.breakEndSeconds == customSchedule.breakEndSeconds &&
              decodedSchedule.endSeconds == customSchedule.endSeconds &&
              decodedSchedule.lunchEnabled == customSchedule.lunchEnabled,
              @"作息存档往返失败：%@ / %@", encodedSchedule, scheduleErr);
        scheduleErr = nil;
        Check(!DeskPayScheduleFromString(@"09:00|bad|13:00|19:00|1", &decodedSchedule, &scheduleErr),
              @"损坏存档必须拒绝：%@", scheduleErr);

        NSDate *customMorning = [df dateFromString:@"2026-11-18 10:00:00"];
        DeskPaySnapshot customMorningSnap = DeskPayComputeWithSchedule(customMorning, salary, cal, nil,
                                                                       customSchedule);
        CheckNear(customMorningSnap.effectiveSeconds, 9 * 3600.0, @"effectiveSeconds", @"自定义上午");
        CheckNear(customMorningSnap.elapsedSeconds, 3600.0, @"elapsedSeconds", @"自定义上午");
        CheckNear(customMorningSnap.hourlyPay, (salary / 21.0) / 9.0, @"hourlyPay", @"自定义上午");
        CheckNear(customMorningSnap.perSecond, (salary / 21.0) / (9 * 3600.0), @"perSecond", @"自定义上午");

        NSDate *customLunch = [df dateFromString:@"2026-11-18 12:30:00"];
        DeskPaySnapshot customLunchSnap = DeskPayComputeWithSchedule(customLunch, salary, cal, nil,
                                                                     customSchedule);
        Check(customLunchSnap.phase == DeskPayPhaseBreak && customLunchSnap.isBreakWindow,
              @"自定义午休必须进入冻结相位");
        CheckNear(customLunchSnap.elapsedSeconds, 3 * 3600.0, @"elapsedSeconds", @"自定义午休");
        Check(customLunchSnap.perSecond == 0.0, @"自定义午休每秒必须为 0");

        NSDate *customAfternoon = [df dateFromString:@"2026-11-18 14:30:00"];
        DeskPaySnapshot customAfternoonSnap = DeskPayComputeWithSchedule(customAfternoon, salary, cal, nil,
                                                                         customSchedule);
        CheckNear(customAfternoonSnap.elapsedSeconds, 4.5 * 3600.0, @"elapsedSeconds", @"自定义下午");
        CheckNear(customAfternoonSnap.todayEarned,
                  customAfternoonSnap.dailyPay * 4.5 / 9.0, @"todayEarned", @"自定义下午");

        NSDate *customDone = [df dateFromString:@"2026-11-18 19:00:00"];
        DeskPaySnapshot customDoneSnap = DeskPayComputeWithSchedule(customDone, salary, cal, nil,
                                                                    customSchedule);
        Check(customDoneSnap.phase == DeskPayPhaseAfterWork, @"自定义下班边界必须进入下班相位");
        CheckNear(customDoneSnap.elapsedSeconds, 9 * 3600.0, @"elapsedSeconds", @"自定义下班");
        CheckNear(customDoneSnap.remainingSeconds, 0.0, @"remainingSeconds", @"自定义下班");
        NSDate *customNext = [df dateFromString:@"2026-11-19 09:00:00"];
        CheckNear(customDoneSnap.secondsToNextPhase, [customNext timeIntervalSinceDate:customDone],
                  @"secondsToNextPhase", @"自定义下班调度");

        DeskPaySchedule noLunchSchedule;
        memset(&noLunchSchedule, 0, sizeof noLunchSchedule);
        Check(DeskPayScheduleFromInputs(@"09:00", @"", @"", @"18:00", NO,
                                        &noLunchSchedule, NULL), @"无午休作息解析必须通过");
        NSDate *noLunchNow = [df dateFromString:@"2026-11-18 13:30:00"];
        DeskPaySnapshot noLunchSnap = DeskPayComputeWithSchedule(noLunchNow, salary, cal, nil,
                                                                 noLunchSchedule);
        CheckNear(noLunchSnap.effectiveSeconds, 9 * 3600.0, @"effectiveSeconds", @"无午休");
        CheckNear(noLunchSnap.elapsedSeconds, 4.5 * 3600.0, @"elapsedSeconds", @"无午休");
        CheckNear(noLunchSnap.hourlyPay, (salary / 21.0) / 9.0, @"hourlyPay", @"无午休");

        DeskPaySchedule invalidSchedule;
        memset(&invalidSchedule, 0, sizeof invalidSchedule);
        NSDate *fallbackNow = [df dateFromString:@"2026-11-18 10:00:00"];
        DeskPaySnapshot fallbackSnap = DeskPayComputeWithSchedule(fallbackNow, salary, cal, nil,
                                                                  invalidSchedule);
        CheckNear(fallbackSnap.effectiveSeconds, 28800.0, @"effectiveSeconds", @"非法作息回退");
        CheckNear(fallbackSnap.elapsedSeconds, 5400.0, @"elapsedSeconds", @"非法作息回退");

        Check([DeskPayScheduleSummaryText(customSchedule)
               isEqualToString:@"09:00–19:00 · 午休 12:00–13:00"],
              @"作息菜单摘要错误：%@", DeskPayScheduleSummaryText(customSchedule));
        Check([DeskPayTimeText(9 * 3600) isEqualToString:@"09:00"] &&
              [DeskPayTimeText(23 * 3600 + 59 * 60) isEqualToString:@"23:59"],
              @"作息时间文本格式化错误");
        NSInteger parsedTime = -1;
        Check(DeskPayParseTimeText(@"09:00", &parsedTime) && parsedTime == 9 * 3600,
              @"单时间严格解析 09:00");
        Check(!DeskPayParseTimeText(@"9:00", &parsedTime) &&
              !DeskPayParseTimeText(@"24:00", &parsedTime) &&
              !DeskPayParseTimeText(@"12:60", &parsedTime),
              @"单时间解析拒绝非 HH:mm 或越界值");
        Check([DeskPayScheduleBasisText(customSchedule)
               isEqualToString:@"09:00–19:00 · 12:00–13:00 冻结 · 9 小时 · 假日带薪"],
              @"自定义悬停口径错误：%@", DeskPayScheduleBasisText(customSchedule));
        Check([DeskPayScheduleBasisText(noLunchSchedule)
               isEqualToString:@"09:00–18:00 · 无午休 · 9 小时 · 假日带薪"],
              @"无午休悬停口径错误：%@", DeskPayScheduleBasisText(noLunchSchedule));
        hover.schedule = customSchedule;
        Check([[hover basisLine] isEqualToString:DeskPayScheduleBasisText(customSchedule)],
              @"悬停视图必须使用快照作息：%@", [hover basisLine]);
        hover.phase = DeskPayPhaseHoliday;
        hover.isBreakWindow = YES;
        hover.perSecond = 0.0;
        Check([[hover perSecondLine] hasSuffix:@"（午休冻结）"],
              @"法定假日午休也必须显示冻结提示：%@", [hover perSecondLine]);
        DeskPayRedrawProbe *holidayView = [[DeskPayRedrawProbe alloc]
            initWithFrame:NSMakeRect(0, 0, kPayViewWidth, kPayViewHeight)];
        DeskPaySnapshot holidayBefore;
        memset(&holidayBefore, 0, sizeof holidayBefore);
        holidayBefore.isHoliday = YES;
        holidayBefore.phase = DeskPayPhaseHoliday;
        holidayBefore.isBreakWindow = YES;
        holidayBefore.schedule = customSchedule;
        [holidayView updateSnapshot:holidayBefore];
        NSUInteger marksBefore = holidayView.redrawMarks;
        DeskPaySnapshot holidayAfter = holidayBefore;
        holidayAfter.isBreakWindow = NO;
        [holidayView updateSnapshot:holidayAfter];
        Check(holidayView.redrawMarks == marksBefore + 1,
              @"法定假日午休结束，即使文本相同也必须请求重画冻结色");

        printf("verify_pay: %d 通过, %d 失败（%lu 个时刻）\n",
               gPass, gFail, (unsigned long)vectors.count);
        return gFail == 0 ? 0 : 1;
    }
}
