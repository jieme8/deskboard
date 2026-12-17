// 告警解读的呈现层：点榜头告警灯才出来的诊断面板。
//
// 版面五段，自上而下：**判定**（这次要不要管）→ **结论**（一句话 + 大白话）→
// **为什么这么说**（持续多久 / 谁占着 / 在往哪走）→ **谁造成的**（App 归因，不是单个进程）→
// **现在能做什么**（只给查看 / 打开 / 忽略，不碰结束进程）。
//
// 材质跟卡面同一套：DeskDrawInkPlate(rect, 20, 0.72, 0.18) —— 透而不盖，配色随壁纸同温。
// 尺寸对着 design/monitor-insight-v2/index.html 那份 HTML demo：面板 344 / 内边距 16 / 圆角 20。
// demo 的 CSS 值就是这里的常量，改一处要改两处 —— verify 里加了源码闸盯着这件事。
#import <AppKit/AppKit.h>
#import "monitor_alert.h"
#import "monitor_ai.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kDeskInsightPanelWidth;    // 344

// 诊断面板该摆哪：纯函数，校验直接喂屏幕矩形断言。
// 规矩三条：① 优先贴在卡面右边；② 右边放不下翻到左边；③ 整块必须落在 visibleFrame 里
// （用 visibleFrame 而不是 frame —— 菜单栏和程序坞本来就不在里面）。
NSRect DeskInsightPanelRect(NSRect card, NSSize size, NSRect visible);

// —— 诊断面板 ——
// 三种状态：verdict 有值 → 模型的话；verdict 为空且 pendingText 非空 → 还在路上；
// verdict 为空且 pendingText 为空 → 模型没回来说清楚（显示本地结论）。
@interface DeskInsightPanelView : NSView
@property (nonatomic, strong, nullable) DeskAlertSnapshot *snapshot;
@property (nonatomic, strong, nullable) DeskAlertAIVerdict *verdict;
@property (nonatomic, copy, nullable) NSString *pendingText;   // 「正在组织诊断说明…」
@property (nonatomic, copy, nullable) NSString *pendingNote;    // 右边那行小字
// 面板上的时间戳（demo 里是 11:42:05）。nil = 不画。
@property (nonatomic, copy, nullable) NSString *stampText;

@property (nonatomic, copy, nullable) void (^onClose)(void);
@property (nonatomic, copy, nullable) void (^onOpenMonitor)(void);  // 主动作：打开活动监视器
@property (nonatomic, copy, nullable) void (^onOpenApp)(void);      // 主动作：能归因时打开那个 App
@property (nonatomic, copy, nullable) void (^onIgnore)(void);

// 面板该有多高（内容高度）。窗口按它开，别写死。
// 注意：高度按**完整文案**算 —— 打字机逐字出现时窗口不能跟着长高/跳位。
- (CGFloat)contentHeight;
// 结论逐字浮现：打字 + 下面几段依次跟上。由 verdict / pending 状态自动触发，
// 外部不用管；verify 只调 *ForVerify 的完整文案，不受动画影响。
- (void)startReveal;
- (void)stopReveal;
- (NSRect)openMonitorButtonRect;    // 底部主动作（打开活动监视器 / 打开那个 App）
- (NSRect)ignoreButtonRect;
- (NSRect)closeFooterButtonRect;    // 底部那个「关闭」

// 只给校验用：把「实际会画出来的字」变成能断言的东西
- (NSString *)headlineTextForVerify;
- (NSString *)plainTextForVerify;
- (NSString *)confidenceTextForVerify;
- (NSString *)sourceTextForVerify;
- (NSString *)evidenceTextForVerify;
- (NSArray<NSString *> *)adviceTextsForVerify;
- (NSString *)meaningTextForVerify;
- (NSArray<NSString *> *)whyTextsForVerify;
- (NSString *)whoTitleForVerify;
- (NSString *)whoDetailForVerify;
- (NSString *)primaryButtonTitleForVerify;
// 面板上真正画出来的颜色（跟 demo 对齐的那一套）
- (NSColor *)accentColorForVerify;
@end

NS_ASSUME_NONNULL_END
