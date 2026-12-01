// 金钱计数器的唯一计算实现：只依赖 Foundation，不读时钟、不碰 AppKit。
// 规则：月薪 13045；日薪 = 月薪 / 当月计薪天数（周一至周五 + 调休上班日；
// 法定假日落在工作日照薪逐秒，落在周末不计）；工作日作息可配置，午休冻结。
// holidays 传 nil = 历史口径（纯周一至周五），供无日历年份与旧向量对账。
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"

NS_ASSUME_NONNULL_BEGIN

extern const double kDeskPayMonthlySalary;   // 13045

typedef struct {
    NSInteger startSeconds;
    NSInteger breakStartSeconds;
    NSInteger breakEndSeconds;
    NSInteger endSeconds;
    BOOL lunchEnabled;
} DeskPaySchedule;

DeskPaySchedule DeskPayDefaultSchedule(void);
BOOL DeskPayScheduleFromInputs(NSString *start, NSString *breakStart, NSString *breakEnd,
                               NSString *end, BOOL lunchEnabled,
                               DeskPaySchedule *_Nullable outSchedule,
                               NSError *_Nullable *_Nullable err);
BOOL DeskPayValidateSchedule(DeskPaySchedule schedule, NSError *_Nullable *_Nullable err);
NSString *DeskPayScheduleString(DeskPaySchedule schedule);
BOOL DeskPayScheduleFromString(NSString *encoded, DeskPaySchedule *_Nullable outSchedule,
                               NSError *_Nullable *_Nullable err);
NSString *DeskPayScheduleSummaryText(DeskPaySchedule schedule);
NSString *DeskPayScheduleBasisText(DeskPaySchedule schedule);
NSString *DeskPayTimeText(NSInteger secondsOfDay);
BOOL DeskPayParseTimeText(NSString *input, NSInteger *outSecondsOfDay);

typedef NS_ENUM(NSInteger, DeskPayPhase) {
    DeskPayPhaseOffDay = 0,   // 休息日
    DeskPayPhaseBeforeWork,   // 工作日上班前
    DeskPayPhaseWorking,      // 工作日有效工作区间
    DeskPayPhaseBreak,        // 工作日午休
    DeskPayPhaseAfterWork,    // 工作日下班后
    DeskPayPhaseHoliday,      // 法定假日（带薪：工作日逐秒进账，周末不计）
};

typedef struct {
    DeskPayPhase phase;
    BOOL isWorkday;
    NSInteger totalWorkdays;      // 当月工作日总数
    NSInteger workdaysDone;       // 已完整过去的工作日
    NSInteger workdayIndex;       // 今天是第几个工作日，非工作日 0
    NSInteger yearTotalWorkdays;  // 今年全年工作日总数
    NSInteger yearWorkdaysDone;   // 今天之前已过去的工作日
    NSInteger yearWorkdayIndex;   // 今天是今年第几个工作日，非工作日为已过去数
    NSInteger secondsOfDay;       // 当前时刻的秒数（0…86399）
    NSInteger year, month, day;   // 当前日期，视图日期行用
    NSInteger weekday;            // 1=周日 … 7=周六（NSCalendar 口径）
    double dailyPay, hourlyPay, perSecond;
    double effectiveSeconds;
    BOOL isBreakWindow;
    DeskPaySchedule schedule;
    double elapsedSeconds;        // 0…effectiveSeconds，已扣午休
    double remainingSeconds;
    double todayEarned, totalEarned, yearEarned;
    NSInteger totalPaidDays;      // 当月计薪天数（周一至周五 + 调休上班日）
    NSInteger paidDaysDone;       // 已完整过去的计薪天数
    NSInteger holidaysDone;       // 已完整过去的法定假日天数（含周末）
    BOOL isHoliday;               // 今天是法定假日
    BOOL isSwapWorkday;           // 今天是调休上班日
    NSInteger holidayIndex;       // 命中今年第几块假日（0 起），非假日 -1
    double todayProgress, monthProgress;   // 0…1
    double secondsToNextPhase;    // 给调度器：距下一个相位边界
} DeskPaySnapshot;

// now 由调用方传入；calendar 可注入，默认公历 + 本地时区。
DeskPaySnapshot DeskPayCompute(NSDate *now, double monthlySalary, NSCalendar *_Nullable calendar);
DeskPaySnapshot DeskPayComputeWithHolidays(NSDate *now, double monthlySalary,
                                           NSCalendar *_Nullable calendar,
                                           DeskHolidayCalendar *_Nullable holidays);
DeskPaySnapshot DeskPayComputeWithSchedule(NSDate *now, double monthlySalary,
                                          NSCalendar *_Nullable calendar,
                                          DeskHolidayCalendar *_Nullable holidays,
                                          DeskPaySchedule schedule);

NSString *DeskPayMoneyText(double v);            // "7,959.00"（无货币符）
// 月薪输入解析：容忍 ¥/￥/千分位逗号/空格；须为 (0, 1e7] 的有限十进制数，否则 NO+中文原因。
BOOL DeskPayParseSalaryInput(NSString *input, double *_Nullable outValue,
                             NSError *_Nullable *_Nullable err);
NSString *DeskPayClockText(double seconds);      // "06:30:00"
NSString *DeskPayCountdownText(double seconds);  // "01:22"（分:秒，向上取整到秒）
NSString *DeskPayPhaseText(DeskPaySnapshot s);   // "工作中" / "午休" / "未上班" …
NSString *DeskPayDateText(DeskPaySnapshot s);    // "2026年11月19日 星期四"

NS_ASSUME_NONNULL_END
