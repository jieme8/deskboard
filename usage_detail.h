// Token 卡「明细」浮层：近 7 天可切换，只读逐条流水 + 来源/模型聚合。
// 零侵入：独立 NSPanel，不进主卡帧表、不设定时器、不轮询；关闭即移除事件监听。
// 视图只画快照：日期条点击后把 dayKey 交回宿主，由宿主取数再推回来，视图不碰账本。
#import <AppKit/AppKit.h>
#import "usage_store.h"

NS_ASSUME_NONNULL_BEGIN

extern const NSSize kUsageDetailSize;   // 468 × 368（顶部多一排近 7 天日期条）

// 浮层定位：优先卡片右侧，放不下改左侧，仍放不下夹进可见屏内。
NSRect DeskUsageDetailRectForCard(NSRect card, NSSize panel, NSRect visible);

// 单行文字在 rect 内的垂直居中绘制区（DetailDraw 用的就是它）。
// 校验口据此断言「字不顶边」：绘制区中心必须与 rect 中心重合。
NSRect DeskUsageDetailTextRect(NSRect rect, NSString *text, NSFont *font);

@interface DeskUsageDetailView : NSView
@property (nonatomic, copy) NSString *dayKey;                       // 当前查看的 yyyy-MM-dd
@property (nonatomic, copy) NSArray<DeskUsageEvent *> *events;      // 当日流水，时间倒序
@property (nonatomic, copy) NSArray<DeskUsageBucket *> *sourceBuckets;
@property (nonatomic, copy) NSArray<DeskUsageBucket *> *modelBuckets;

// 近 7 天日期条：索引 0 = 6 天前，索引 6 = 今天。
@property (nonatomic, copy) NSArray<NSString *> *dayKeys;
@property (nonatomic, copy) NSArray<NSNumber *> *activeDays;        // 有调用的日期索引
@property (nonatomic, assign) NSInteger selectedIndex;
@property (nonatomic, copy, nullable) void (^onDateSelected)(NSString *dayKey);

@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

+ (NSSize)size;

// —— 校验口：返回 drawRect 实际用的数值与文案 ——
- (NSInteger)totalPromptForVerify;
- (NSInteger)totalCompletionForVerify;
- (NSInteger)totalTokensForVerify;
- (NSString *)headerTextForVerify;
- (NSArray<NSString *> *)rowTextsForVerify;
- (NSArray<NSString *> *)sourceTextsForVerify;
- (NSArray<NSString *> *)modelTextsForVerify;
- (NSRect)closeRectForVerify;
- (NSRect)datePillRectAtIndex:(NSInteger)index;
- (NSArray<NSString *> *)datePillTextsForVerify;
- (NSInteger)selectedIndexForVerify;
@end

NS_ASSUME_NONNULL_END
