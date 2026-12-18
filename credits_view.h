// 签到中心：横向五个平台槽（Trae / WorkBuddy / Qoder / MiniMax / LongCat）。
// 只画 DeskCreditsCenterSnapshot，不做网络或文件读取；每个槽的主状态视觉不同。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "credits.h"
#import "exec_status.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kCreditsViewWidth;    // 1038.8
extern const CGFloat kCreditsViewHeight;   // 174
// 豆包未签常驻呼吸的定时器步长：2.5s / 16 档 = 0.15625s，与到期紧急档同节奏。
extern const NSTimeInterval kCreditsDoubaoBreathStepInterval;

@interface DeskCreditsView : NSView
@property (nonatomic, strong, nullable) DeskCreditsCenterSnapshot *center;
// 卡底新增区的数据源（platform → 状态）。nil / 缺项 = 该平台不画，整行印「—」。
// 视图只读不采样：采样由 main 的定时器做，这里改一次就重绘一次。
@property (nonatomic, copy, nullable) NSDictionary<NSNumber *, DeskExecStatus *> *execMap;
// 执行中动效（方案 B v2）：execMap 里 executing=YES 的可见槽——
// 卡框青色沿边巡光 + 阶段指示器动效 + 秒表每秒跳。只重绘命中槽，走 20fps 慢档。
- (BOOL)execAnimationActive;
// 本拍需要重绘的执行中槽矩形（±巡光外扩），逐槽下发，不并集成整板。
- (NSArray<NSValue *> *)execRedrawRects;
// needsDisplayNow 刚消费掉的那一帧里是否含到期/提醒/显隐类脏源（决定是否要刷 expiryRedrawRect）。
- (BOOL)wantsExpiryRedraw;
// 隐藏平台位掩码（1 << DeskCreditsPlatform）：只从卡片区移除，center.slots 与后台刷新不变。
// 至少保留一张可见卡；把五张全藏起来的掩码会被忽略。
@property (nonatomic, assign) NSUInteger hiddenPlatformMask;
@property (nonatomic, assign) BOOL locked;           // 全局锁定：整块不吃拖动，槽位点击照旧
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
// 单击槽：miniMax 未授权时由 main 发起授权；占位槽只记日志
@property (nonatomic, copy, nullable) void (^onSlotActivate)(DeskCreditsPlatform platform);
// 双击槽：MiniMax 立即签到；占位槽只记日志
@property (nonatomic, copy, nullable) void (^onSlotDoubleClick)(DeskCreditsPlatform platform);
// 点状态行右侧药丸（签到 / 重试 / 登录 / 授权）：手动签到当前平台
@property (nonatomic, copy, nullable) void (^onSlotCheckNow)(DeskCreditsPlatform platform);
// 点顶行右侧 × 关闭按钮：隐藏该卡（只影响展示，后台继续刷新）
@property (nonatomic, copy, nullable) void (^onSlotHide)(DeskCreditsPlatform platform);
// 新出现到期告警 / 显隐短动画时唤醒共享帧表；平时帧表停表，不额外耗电。
@property (nonatomic, copy, nullable) void (^onAnimationNeeded)(void);
+ (NSSize)size;
// 按可见卡数算板宽：卡片定宽 160.8pt、间距 10pt、左右留白 12pt。
+ (CGFloat)boardWidthForVisibleCount:(NSInteger)count;
// 当前帧的板宽（短脉冲动画期间是插值）；main 用它逐帧改窗口宽度。
- (CGFloat)currentBoardWidth;
// 建窗/快照刷新时用：直接切到目标态，不播短脉冲（没有窗口时动画走不完会卡在中间宽度）。
- (void)setHiddenPlatformMaskNoAnimation:(NSUInteger)mask;
// 给 main 判定是否需要调窗宽：动画进行中为 YES。
- (BOOL)layoutAnimationActive;
// 只给校验用：钉住 hover 的槽位（离屏预览没有鼠标事件）。
- (void)setHoverSlotForVerify:(NSInteger)index;
- (void)updateCenter:(DeskCreditsCenterSnapshot *)c;
// 每分钟心跳调用：重算悬停提示，并只在倒计时文本跳分钟时局部重绘 MiniMax 槽。
// 不联网、不重拉数据、不接 60fps 帧表。
- (void)refreshTooltip;
// 未签提醒脉冲：3 秒有限时长的琥珀呼吸，只重绘豆包槽，到点自动停表（needsRedraw 不恒真）。
// main 在 checkReminderNow 命中档位时调用；未命中/隐藏槽时是空操作。
- (void)triggerDoubaoRemindPulse;
// 未签「常驻呼吸」心跳：由 main 的独立定时器调用，dt 为距上一拍的真实秒数。
// 未签期间按 kCreditsDoubaoBreathStepInterval 推进相位（16 档 / 2.5s，与到期紧急档同节奏），
// 只在相位跳档时局部重绘豆包槽；同屏有到期告警呼吸时绘制实时跟随 _expiryPhase。
// 已签 / 隐藏 / 未登录时自动收光。绝不置 needsRedraw，60fps 帧表保持停表。
- (void)heartbeatDoubaoBreath:(NSTimeInterval)dt;
// 收光（提醒开关关掉 / 未签条件不再成立时由 main 或心跳内部调用）。
- (void)stopDoubaoBreath;
// 到期掠光动画：由 main 的 60fps 共享帧表驱动，分档重绘命中槽。
- (void)tick:(NSTimeInterval)dt;
- (BOOL)needsRedraw;
// 只有入场 / 显隐短脉冲需要 60fps 平滑过渡；呼吸类低帧动画用 20fps 表。
- (BOOL)needsHighFrameRate;
- (BOOL)needsDisplayNow;
- (NSRect)expiryRedrawRect;
// 只给离屏预览 / 校验用：把某一帧的相位和紧迫度钉住。
- (void)setExpiryAnimationForVerify:(double)phase urgency:(NSInteger)urgency;
// 正按住拖窗口：这时顶层级等于从用户手里把窗口抢走
- (BOOL)isDragging;
// 只给校验/自检用：按屏幕坐标挪窗
- (void)dragWindowToMouse:(NSPoint)mouseNow;
// 只给校验用
- (NSInteger)slotCountForVerify;
- (NSRect)slotRectForVerify:(NSInteger)index;
- (NSRect)openRectForVerify:(NSInteger)index;   // 现为关闭按钮几何（沿用旧名，校验工具不改接口）
- (NSString *)openTextForVerify;                // 现返回 ×
- (NSRect)pillRectForVerify:(NSInteger)index;
// 校验用：顶行「下次刷新」徽标本次实际画出的文本 / 落位（空串 / 零矩形 = 没画）。
- (NSString *)refreshBadgeTextForVerify:(NSInteger)index;
- (NSRect)refreshBadgeRectForVerify:(NSInteger)index;
// 只给离屏预览 / 校验用：把徽标的「现在」钉在某个时刻（0 = 用真实时间）。
- (void)setBadgeNowForVerify:(NSTimeInterval)t;
- (NSString *)pillTextForVerify:(NSInteger)index;
- (NSString *)pillToneForVerify:(NSInteger)index;
- (DeskCreditsPlatform)platformForVerify:(NSInteger)index;
- (NSString *)platformNameForVerify:(NSInteger)index;
- (NSString *)planTextForVerify:(NSInteger)index;
// 校验用：实际画在副行 / 状态行日期位上的文字（员工人设 / 到期替换后不再是 planLine 本身）
- (NSString *)subLineTextForVerify:(NSInteger)index;
// 校验用：每槽固定的员工人设一句话（副行画限额条时，人设仍由它断言）。
- (NSString *)personaForVerify:(NSInteger)index;
// 校验用：体力条填充比例（0..1，余额 ÷ 窗口最高；无纪录平台退回 5H 剩余）。
- (double)staminaFractionForVerify:(NSInteger)index;
// 校验用：限额条两段的配色档（0 青 / 1 琥珀 / 2 红）；没画限额条返回 -1。
- (NSInteger)quotaToneForVerify:(NSInteger)index segment:(NSInteger)seg;
// 校验用：主行 5H 倒计时的当前文本（空串 = 未画），以及重绘矩形。
- (NSString *)quotaCountdownTextForVerify:(NSInteger)index;
- (NSRect)quotaCountdownRectForVerify:(NSInteger)index;
// —— 卡底新增区（执行状态行 / 今日 token 行）——
- (NSString *)execTextForVerify:(NSInteger)index;        // 主文案（空串 = 没画）
- (NSString *)execDetailTextForVerify:(NSInteger)index;  // 附属文案（工具名）
- (NSString *)execRightTextForVerify:(NSInteger)index;   // 右对齐文本（计时 / 占用 / 时刻）
- (NSString *)tokenTextForVerify:(NSInteger)index;       // 今日 token 数字（「—」= 拿不到）
- (NSString *)tokenRightTextForVerify:(NSInteger)index;  // 「缓存读 N」
- (NSRect)execRectForVerify:(NSInteger)index;
- (NSRect)tokenRectForVerify:(NSInteger)index;
// 校验用：主行周倒计时（方案 B 双行）的文本 / 重绘矩形 / 两行统一字号。
- (NSString *)quotaWeeklyCountdownTextForVerify:(NSInteger)index;
- (NSRect)quotaWeeklyCountdownRectForVerify:(NSInteger)index;
- (CGFloat)quotaCountdownFontSizeForVerify:(NSInteger)index;
- (NSString *)expiringTextForVerify:(NSInteger)index;
// 掠光相位（0~1）与紧迫度，无动画返回 -1。
- (double)expirySheenPhaseForVerify:(NSInteger)index;
- (NSInteger)expiryUrgencyForVerify;
// 校验用：执行中动效——本帧实际画出的巡光相位（0~1，没画返回 -1）、
// 动效时钟（秒），以及离屏预览钉相位的入口。
- (BOOL)execPatrolDrawnForVerify:(NSInteger)index;
- (double)execPatrolPhaseForVerify:(NSInteger)index;
- (NSTimeInterval)execAnimationTimeForVerify;
- (void)setExecAnimationForVerify:(NSTimeInterval)time;
// 校验用：到期光影实际画了几层（外晕 / 内辉 / 光键 / 描边 = 4）
- (NSInteger)expiryHaloLayerCountForVerify;
// 校验用：外晕实际向外扩多少（到期格的可见宽高 = 卡本体 + 2×这个值）
- (CGFloat)expiryHaloOuterRadiusForVerify;
// 校验用：豆包未签提醒脉冲是否处于激活窗内 / 命中的档位掩码 / 脉冲当前相位。
- (BOOL)doubaoRemindPulseActiveForVerify;
- (double)doubaoRemindPhaseForVerify;
// 校验用：豆包未签常驻呼吸是否点亮 / 当前相位（未点亮返回 -1）。
- (BOOL)doubaoBreathOnForVerify;
- (double)doubaoBreathPhaseForVerify;
- (void)setDoubaoBreathPhaseForVerify:(double)phase;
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
