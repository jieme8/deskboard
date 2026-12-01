// 签到中心：横向五个平台槽（Trae / WorkBuddy / Qoder / MiniMax / LongCat）。
// 只画 DeskCreditsCenterSnapshot，不做网络或文件读取；每个槽的主状态视觉不同。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "credits.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kCreditsViewWidth;    // 868
extern const CGFloat kCreditsViewHeight;   // 132

@interface DeskCreditsView : NSView
@property (nonatomic, strong, nullable) DeskCreditsCenterSnapshot *center;
@property (nonatomic, assign) DeskStyle style;
@property (nonatomic, assign) BOOL locked;           // 全局锁定：整块不吃拖动，槽位点击照旧
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
// 单击槽：miniMax 未授权时由 main 发起授权；占位槽只记日志
@property (nonatomic, copy, nullable) void (^onSlotActivate)(DeskCreditsPlatform platform);
// 双击槽：MiniMax 立即签到；占位槽只记日志
@property (nonatomic, copy, nullable) void (^onSlotDoubleClick)(DeskCreditsPlatform platform);
// 点状态行右侧药丸（签到 / 重试 / 登录 / 授权）：手动签到当前平台
@property (nonatomic, copy, nullable) void (^onSlotCheckNow)(DeskCreditsPlatform platform);
// 点顶行右侧 ↗ 外链图标：只启动对应平台的应用 / 网页，不签到、不刷新
@property (nonatomic, copy, nullable) void (^onSlotOpenApp)(DeskCreditsPlatform platform);
// 新出现到期告警时唤醒共享动画帧表；平时帧表停表，不额外耗电。
@property (nonatomic, copy, nullable) void (^onAnimationNeeded)(void);
+ (NSSize)size;
- (void)updateCenter:(DeskCreditsCenterSnapshot *)c;
// 到期掠光动画：由 main 的 60fps 共享帧表驱动，分档重绘命中槽。
- (void)tick:(NSTimeInterval)dt;
- (BOOL)needsRedraw;
- (BOOL)needsDisplayNow;
- (NSRect)expiryRedrawRect;
// 只给离屏预览 / 校验用：把某一帧的相位和紧迫度钉住。
- (void)setExpiryAnimationForVerify:(double)phase urgency:(NSInteger)urgency;
// 正按住拖窗口：这时顶层级等于从用户手里把窗口抢走
- (BOOL)isDragging;
// 只给校验/自检用：按屏幕坐标挪窗
- (void)dragWindowToMouse:(NSPoint)mouseNow;
// 离线预览：没有真窗口时告诉它组件摆在哪块壁纸上
- (void)setStandInScreenRect:(NSRect)r;
// 只给校验用
- (NSInteger)slotCountForVerify;
- (NSRect)slotRectForVerify:(NSInteger)index;
- (NSRect)openRectForVerify:(NSInteger)index;
- (NSString *)openTextForVerify;
- (NSRect)pillRectForVerify:(NSInteger)index;
- (NSString *)pillTextForVerify:(NSInteger)index;
- (NSString *)pillToneForVerify:(NSInteger)index;
- (DeskCreditsPlatform)platformForVerify:(NSInteger)index;
- (NSString *)platformNameForVerify:(NSInteger)index;
- (NSString *)planTextForVerify:(NSInteger)index;
// 校验用：实际画在副行 / 状态行日期位上的文字（分段副行与到期替换后不再是 planLine 本身）
- (NSString *)subLineTextForVerify:(NSInteger)index;
- (NSString *)expiringTextForVerify:(NSInteger)index;
// 掠光相位（0~1）与紧迫度，无动画返回 -1。
- (double)expirySheenPhaseForVerify:(NSInteger)index;
- (NSInteger)expiryUrgencyForVerify;
// 校验用：到期光影实际画了几层（外晕 / 内辉 / 光键 / 描边 = 4）
- (NSInteger)expiryHaloLayerCountForVerify;
// 校验用：状态灯是否画了球面高光（不再是硬边方块）
- (BOOL)expiryLampHasSpecularForVerify;
- (NSString *)statusTextForVerify:(NSInteger)index;
- (NSString *)balanceTextForVerify:(NSInteger)index;
- (NSString *)unitTextForVerify:(NSInteger)index;
- (NSString *)footerTextForVerify:(NSInteger)index;
// 校验用：底栏里因到期而发琥珀的那一段（LongCat 的「72h N」），空串 = 无
- (NSString *)footerExpiryAmountForVerify:(NSInteger)index;
- (NSString *)recordTextForVerify:(NSInteger)index;
- (NSString *)lastEventTextForVerify:(NSInteger)index;
- (NSInteger)recordRailCountForVerify:(NSInteger)index;
- (BOOL)recordIsNewHighForVerify:(NSInteger)index;
- (DeskCreditsVisualKind)visualForVerify:(NSInteger)index;
- (NSString *)summaryTextForVerify;
- (NSString *)oldestSyncTextForVerify;
- (NSString *)tooltipTextForVerify;
@end

NS_ASSUME_NONNULL_END
