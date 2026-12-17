// 全软件 Token 常驻计数卡（第 6 块组件）：一直显示在桌面，只给三个数——
// 累计 token / 调用次数 / 今日 token。卡片只画快照，不查数据、不联网。
// 能耗契约：只有 updateSnapshot 带来的数字滚动才需要帧表；滚动一结束 needsAnimation=NO，
// 宿主据此停表。空闲期零绘制、零定时器、零轮询。
//
// 底部多一块上海 92 号汽油（现价+涨跌 / 调价窗口+还有几天 / 预计方向+依据）。
// 同样只画快照：宿主把 DeskOilPrice 和算好的窗口文案 push 进来，卡自己不取数、不联网。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "usage_store.h"
#import "oil_price.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kUsageViewWidth;   // 272（与金钱计数器/磁盘卡同宽）
extern const CGFloat kUsageViewHeight;  // 192（2026-12-10：加高到 232 后又去掉「来源/最近」两行，收回 192；上下留白 12/12）

@interface DeskUsageView : NSView
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) BOOL drawSuppressed;
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
// 点击卡片（未发生拖动）时请求弹出今日明细。拖动优先，不触发。
@property (nonatomic, copy, nullable) void (^onDetailRequested)(void);
@property (nonatomic, copy, nullable) void (^onAnimationNeeded)(void);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, readonly) BOOL isDragging;

// 上海 92 号汽油快照。oilWindowText 由宿主算好（「预计 12-10 · 还有 3 天」）——
// 卡里不排工作日、不读节假日日历，只负责画。
@property (nonatomic, strong, nullable) DeskOilPrice *oil;
@property (nonatomic, copy, nullable) NSString *oilWindowText;

// 推进到新快照。数字会 easeOutCubic 滚动 0.45s；同一数值重复调用不触发动画。
- (void)updateSnapshot:(DeskUsageSnapshot *)snapshot;
// 推入油价快照。只重绘，不触发动画（油价一天才变一次，滚数字是浪费）。
- (void)updateOil:(nullable DeskOilPrice *)oil windowText:(nullable NSString *)windowText;
// 推入显示器亮度（0~1；<0 = 未知，卡面画「—」）。只重绘，不触发动画、不滚数字。
@property (nonatomic, assign) double displayBrightness;
- (void)updateBrightness:(double)brightness;
// 推入盖子开合（-1 未知=不画图标 / 0 开 / 1 合）。图标画在亮度左侧（方案 B 实心剪影+屏幕微光）。
@property (nonatomic, assign) NSInteger lidState;
- (void)updateLidState:(NSInteger)state;
// 由宿主帧表每拍调用：推进滚动相位，返回 YES 表示还在动（宿主继续挂表）。
- (BOOL)tickAnimationNow:(NSTimeInterval)now;
// 建窗时直接落定，不播动画（避免首帧数字从 0 滚起来）。
- (void)setSnapshotNoAnimation:(DeskUsageSnapshot *)snapshot;

// —— 校验口 ——
@property (nonatomic, readonly) BOOL needsAnimation;
- (NSString *)displayTextForVerify;        // 卡面主数字文本
- (NSString *)callsTextForVerify;          // 调用次数文本
- (NSString *)todayTextForVerify;          // 今日文本
- (NSArray<NSNumber *> *)daysForVerify;     // 近 7 天 token
- (NSString *)sourceForVerify;              // 来源 TOP1
- (NSString *)recentForVerify;              // 最近一次
// 油价区：这几条是**卡面实际画出去的字**（drawRect 时存下来），断言查的是产物不是重算。
- (NSString *)oilPriceForVerify;            // 「7.98 元/升 ▼0.35」
- (NSString *)oilDeltaForVerify;            // 「▼0.35」
- (NSString *)oilWindowForVerify;           // 「预计 12-10 · 还有 3 天」
- (NSString *)oilTrendForVerify;            // 「持平 · 原油连跌，测算逼近 50 元搁浅」
- (NSString *)oilStaleForVerify;            // 「· 4 天前没更新」/ 空（旧探针口径，保持不变）
- (NSRect)oilStaleRectForVerify;            // 过期标注画在哪（断言它不压到标题）
- (NSString *)oilFreshnessForVerify;        // 常驻三态短标：「· 今日」/「· 缓存4天」/「· 内置」
- (NSRect)oilFreshnessRectForVerify;        // 短标画在哪（断言不压标题、不出卡右边）
- (NSArray<NSString *> *)dailyValuesForVerify; // 近 7 天每天那行画出去的数值
// 亮度区（今日 TOKEN 行右侧）：画出去的原文与整块占位（断言不压「今日 TOKEN」、不出卡右界）。
- (NSString *)brightnessLabelForVerify;        // 「亮度」
- (NSString *)brightnessValueForVerify;        // 「85%」/「—」
- (NSRect)brightnessRectForVerify;
// 盖子图标：画出去的状态与占位（-1 未画 / 0 开 / 1 合；断言在亮度块左边、不压「今日 TOKEN」）。
- (NSInteger)lidStateForVerify;
- (NSRect)lidIconRectForVerify;
- (NSRect)cardRectForVerify;               // 卡片内框（描边内）
@end

NS_ASSUME_NONNULL_END
