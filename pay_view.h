// 金钱计数器卡片：只画 DeskPaySnapshot，不做任何时间计算。
// 卡面 272×164（宽度与简略监视器同宽，高度为 10pt 字号的行距留足），四档外观与其它组件同名同序。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "payclock.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kPayViewWidth;    // 272
extern const CGFloat kPayViewHeight;   // 164

// 悬停明细浮层：卡面只留会变的钱和会走的进度，日薪/时薪/每秒与工时口径挪到这里。
// 材质与活动监视器的悬停气泡同一套（深墨 86% + 白 14% 描边、圆角 11）。
extern const NSSize kDeskPayHoverSize;   // 260×98

// 本月与今日金额的隐藏掩码：等宽圆点，隐藏时只换金额文本，卡面其它坐标不动。
extern NSString * const DeskPayMaskedAmountText;   // @"¥ ••••••••"

@interface DeskPayView : NSView
@property (nonatomic, assign) DeskStyle style;
@property (nonatomic, assign) BOOL locked;          // 全局锁定：不可拖动
@property (nonatomic, assign) BOOL drawSuppressed;  // 被应用窗口盖住：更新数据但不重画
// 本月累计与今日金额是否隐藏（今年/费率/进度/日期照常显示）
@property (nonatomic, assign) BOOL amountHidden;
// 点击卡面右上角眼睛按钮：翻转 amountHidden，宿主据此记录当日手动覆盖
@property (nonatomic, copy, nullable) void (^onToggleAmountVisibility)(void);
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
// 指针进出卡片：YES 显示费率明细浮层，NO 收起。浮层位置由宿主按当前鼠标取。
@property (nonatomic, copy, nullable) void (^onHover)(BOOL inside);
@property (nonatomic, readonly) BOOL isDragging;

- (void)updateSnapshot:(DeskPaySnapshot)snapshot;
- (void)setStandInScreenRect:(NSRect)rect;   // 离屏预览：指定采样哪块桌面

// 校验口：断言排版输入，不碰绘制
- (DeskPaySnapshot)snapshotForVerify;
- (NSString *)dateTextForVerify;
- (NSString *)primaryTextForVerify;
- (NSString *)yearTextForVerify;
- (NSString *)phaseTextForVerify;
- (NSString *)todayTextForVerify;
- (NSString *)monthTextForVerify;
- (NSString *)todayPctTextForVerify;
- (NSString *)workedTextForVerify;
- (NSString *)remainingTextForVerify;
- (NSString *)monthWorkdayTextForVerify;
- (NSString *)yearWorkdayTextForVerify;
// 薪资隐藏校验口
- (NSString *)currentPrimaryTextForVerify;   // 实际绘制的本月金额（掩码或真实）
- (NSString *)currentTodayTextForVerify;     // 实际绘制的今日金额（掩码或真实）
- (BOOL)isAmountMaskedForVerify;
- (NSRect)eyeButtonRectForVerify;
@end

@interface DeskPayHoverView : NSView
@property (nonatomic, assign) double monthlySalary;
@property (nonatomic, assign) double dailyPay;
@property (nonatomic, assign) double hourlyPay;
@property (nonatomic, assign) double perSecond;
@property (nonatomic, assign) DeskPayPhase phase;
@property (nonatomic, assign) BOOL isBreakWindow;
@property (nonatomic, assign) DeskPaySchedule schedule;
@property (nonatomic, strong, nullable) DeskHolidayCalendar *calendar;   // 有则画节假日区
@property (nonatomic, copy, nullable) NSString *calendarStatusText;      // 来源/同步时间脚注
@property (nonatomic, assign) NSInteger todayKey;                        // 高亮今天所在块，0=不标

+ (NSSize)sizeForCalendar:(nullable DeskHolidayCalendar *)cal;

// 校验口：不开窗口也能断言费率与口径文案
- (NSString *)monthlyLine;
- (NSString *)dailyLine;
- (NSString *)hourlyLine;
- (NSString *)perSecondLine;
- (NSString *)basisLine;
- (NSString *)holidayLineAtIndex:(NSInteger)i;
- (NSString *)swapLine;
- (NSString *)calendarFooter;
@end

NS_ASSUME_NONNULL_END
