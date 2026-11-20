// 金钱计数器卡片：只画 DeskPaySnapshot，不做任何时间计算。
// 卡面 272×152（比系统状态卡高 10pt，换上下各 10pt 留白），四档外观与其它组件同名同序。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "payclock.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kPayViewWidth;    // 272
extern const CGFloat kPayViewHeight;   // 152

// 悬停明细浮层：卡面只留会变的钱和会走的进度，日薪/时薪/每秒与工时口径挪到这里。
// 材质与活动监视器的悬停气泡同一套（深墨 86% + 白 14% 描边、圆角 11）。
extern const NSSize kDeskPayHoverSize;   // 260×98

@interface DeskPayView : NSView
@property (nonatomic, assign) DeskStyle style;
@property (nonatomic, assign) BOOL locked;          // 全局锁定：不可拖动
@property (nonatomic, assign) BOOL drawSuppressed;  // 被应用窗口盖住：更新数据但不重画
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
@end

@interface DeskPayHoverView : NSView
@property (nonatomic, assign) double monthlySalary;
@property (nonatomic, assign) double dailyPay;
@property (nonatomic, assign) double hourlyPay;
@property (nonatomic, assign) double perSecond;
@property (nonatomic, assign) DeskPayPhase phase;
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
