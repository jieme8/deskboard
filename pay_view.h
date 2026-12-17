// 金钱计数器卡片：只画 DeskPaySnapshot，不做任何时间计算。
// 卡面 272×190：宽度与简略监视器同宽不变；高度 164→190 为底部领取节点留位。
// 2026-12-02 设计改版：移除「近12个月」窗口标签行，月份改为无数字发光节点，今日区改开放 HUD。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "payclock.h"
#import "wage_benchmark.h"
#import "oil_price.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kPayViewWidth;    // 272
extern const CGFloat kPayViewHeight;   // 190

// 底部领取节点条：12 个等分格子，按「最近 12 个月」窗口旧→新排列（11=当前月，含当月）。
// 每格画 5pt 发光圆点（无数字）：已领青实心+光晕、当前月金+脉冲环、未领暗空心。
// 轨道上方一条发丝线；跨年处画品红分界线。
extern const CGFloat kPayClaimSepTop;     // 163 发丝分隔线
extern const CGFloat kPayClaimTrackTop;   // 169
extern const CGFloat kPayClaimPillH;      // 18 节点槽高（圆点 5pt 居中）

// 悬停明细浮层：卡面只留会变的钱和会走的进度，日薪/时薪/每秒与工时口径挪到这里。
// 材质与活动监视器的悬停气泡同一套（深墨 86% + 白 14% 描边、圆角 11）。
extern const NSSize kDeskPayHoverSize;   // 260×245（98 费率 + 118 工资基准 + 轨迹；节假日区另计。油价三行已移除，数据仍在菜单栏与 Token 卡）

// 本月与今日金额的隐藏掩码：等宽圆点，隐藏时只换金额文本，卡面其它坐标不动。
extern NSString * const DeskPayMaskedAmountText;   // @"¥ ••••••••"

@interface DeskPayView : NSView
@property (nonatomic, assign) BOOL locked;          // 全局锁定：不可拖动
@property (nonatomic, assign) BOOL drawSuppressed;  // 被应用窗口盖住：更新数据但不重画
// 本月累计与今日金额是否隐藏（今年/费率/进度/日期照常显示）
@property (nonatomic, assign) BOOL amountHidden;
// 点击卡面右上角眼睛按钮：翻转 amountHidden，宿主据此记录当日手动覆盖
@property (nonatomic, copy, nullable) void (^onToggleAmountVisibility)(void);
// 点击底部第 index 格药丸：index 0…10（旧→新），宿主翻转该月领取态并持久化。
// index 11 = 当前月，仅展示不可点击（点击被拦截，不回调、不拖动）。
@property (nonatomic, copy, nullable) void (^onToggleClaimIndex)(NSInteger index);
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
// 指针进出卡片：YES 显示费率明细浮层，NO 收起。浮层位置由宿主按当前鼠标取。
@property (nonatomic, copy, nullable) void (^onHover)(BOOL inside);
// 额外 hover 命中区（屏幕坐标）：宿主把浮层 frame 塞进来，指针移到浮层上点同步按钮时
// 卡片仍判为 hover，浮层不会被 pollHover 收起。零尺寸=不启用。
@property (nonatomic, assign) NSRect hoverExtraRect;
@property (nonatomic, readonly) BOOL isDragging;

- (void)updateSnapshot:(DeskPaySnapshot)snapshot;
// 领取位掩码（滚动窗口语义）：bit i = 距当前月 i 个月（i=0 当前月 … i=11 最早月）。
// 大字 = 今年累计 − 已领月数 × 配置月薪（近12月窗口只决定展示哪些月份，不参与大字计算）。
- (void)updateClaimMask:(NSUInteger)mask monthly:(double)monthly;

// 一次性动效：点领取节点（扩散环 + 大字滚动 + ±月薪浮字）与点眼睛（眨眼 + 金额交叉淡化）。
// 帧由宿主共享帧表推进；两个动画都播完帧表自然停，没有常驻帧。
// 进账余晖（新格点亮 / 整元进账）不占帧表：它搭在已有的 1Hz 重绘上，由 updateSnapshot 推进。
- (void)tick:(NSTimeInterval)dt;
- (BOOL)needsRedraw;          // 有动效在跑（帧表要留着）
- (BOOL)needsHighFrameRate;   // 眼睛眨眼 200ms 短反馈要 60fps；领取点亮走 20fps 档
// 动效开跑时叫醒帧表（空闲时帧表是停的）
@property (nonatomic, copy, nullable) void (^onNeedFrames)(void);

// 校验口：断言排版输入，不碰绘制
- (DeskPaySnapshot)snapshotForVerify;
- (NSString *)dateTextForVerify;
- (NSString *)primaryTextForVerify;
- (NSString *)roll12TextForVerify;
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
// 领取态校验口
- (NSUInteger)claimMaskForVerify;
- (double)claimMonthlyForVerify;
- (NSRect)claimPillRectForVerify:(NSInteger)index;   // index 0…11（旧→新）
- (NSString *)claimWindowRangeForVerify;             // @"2025.04 — 2026.03"
- (NSInteger)claimIndexAbsForVerify:(NSInteger)index; // 该格绝对月 abs=year*12+(month-1)
- (NSInteger)claimedMonthCountForVerify;
- (double)claimedDeductionForVerify;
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
@property (nonatomic, strong, nullable) DeskWageBenchmark *wage;         // 上海工资基准，nil=内置兜底
@property (nonatomic, strong, nullable) DeskOilPrice *oil;                // 上海 92 号汽油，nil=没数据
@property (nonatomic, assign) NSInteger todayKey;                        // 高亮今天所在块，0=不标
// 手动同步按钮：点击回调由宿主绑定（一次性刷新节假日 + 工资基准）。
@property (nonatomic, copy, nullable) void (^onSync)(void);
@property (nonatomic, assign) BOOL syncing;                              // 同步中禁重复点击、按钮变灰
@property (nonatomic, copy, nullable) NSString *syncProgress;            // 过程描述（模型/token/校验）
@property (nonatomic, copy, nullable) NSString *syncTrace;               // 完成后的本次同步留痕

// 尺寸只由节假日块数决定；工资基准是固定块，已计入基数。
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
// 工资基准校验口
- (NSString *)wageMinLine;
- (NSString *)wageAvgLine;
- (NSString *)wageHourlyLine;
- (NSString *)wageBaseRangeLine;
- (NSString *)wageSocialYearLine;  // 社平适用年度 + 口径，如「2025 年度全口径」
- (NSString *)wageHourlyRatioLine;
- (NSString *)wageMonthlyRatioLine;
- (NSString *)wageFooterLine;
// 上海 92 号汽油校验口（悬停明细「费率明细」块里的三行）
- (NSString *)oilDeltaText;      // ▼0.35 / ▲0.12 / 持平
- (NSString *)oilWindowLine;     // 预计 12-10 · 还有 6 天
- (NSString *)oilTrendLine;      // 持平 · 布伦特周跌 2.6% / 涨跌待定
- (NSRect)syncButtonRectForVerify;
@end

NS_ASSUME_NONNULL_END
