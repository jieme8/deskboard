// MiniMax Code 每日签到：独立 OAuth 设备码登录 + 状态/余额/领取。
// 凭据只存在自己的目录里，绝不读写 MiniMax Code 桌面客户端的 ~/.minimax。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const DeskCreditsErrorDomain;
typedef NS_ENUM(NSInteger, DeskCreditsErrorCode) {
    DeskCreditsErrorNetwork = 1,
    DeskCreditsErrorHTTP,
    DeskCreditsErrorJSON,
    DeskCreditsErrorAPI,
    DeskCreditsErrorAuth,
    DeskCreditsErrorMissing,
};

typedef NS_ENUM(NSInteger, DeskCreditsPhase) {
    DeskCreditsPhaseUnknown = 0,   // 还没有可显示的数据
    DeskCreditsPhaseIdle,          // 今天可领
    DeskCreditsPhaseCheckedIn,     // 今天已领
    DeskCreditsPhaseError,         // 没有数据且上次刷新失败
};

// 一轮 7 天里的某一天。status: 3 = 已领，1 = 未领。
@interface DeskCreditsDay : NSObject <NSCopying>
@property (nonatomic, assign) NSInteger dayNo;
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, assign) double points;        // <0 = 接口没给
@property (nonatomic, assign) double bonusPoints;
@property (nonatomic, assign) BOOL isToday;
@property (nonatomic, readonly) BOOL claimed;
@property (nonatomic, readonly) double total;       // points + bonus；未知返回 -1
- (instancetype)initWithDictionary:(NSDictionary *)d;
- (NSDictionary *)dictionaryRepresentation;
@end

// 一次发布后不再修改；provider 每次都换一个新对象，主线程读指针是安全的。
@interface DeskCreditsSnapshot : NSObject <NSCopying>
@property (nonatomic, assign) DeskCreditsPhase phase;
@property (nonatomic, assign) BOOL authorized;       // 有凭据文件
@property (nonatomic, assign) BOOL needsAuth;        // 凭据已失效，要重新授权
@property (nonatomic, assign) BOOL authorizing;      // 正在等浏览器授权
@property (nonatomic, assign) BOOL refreshing;
@property (nonatomic, assign) BOOL claiming;
@property (nonatomic, assign) BOOL hasStatus;        // 至少成功拉到过一次签到表
@property (nonatomic, copy)   NSArray<DeskCreditsDay *> *days;
@property (nonatomic, assign) BOOL hasToday;
@property (nonatomic, assign) NSInteger todayDayNo;
@property (nonatomic, assign) BOOL todayChecked;
@property (nonatomic, assign) double todayPoints;    // 今天实得/可得；<0 未知
@property (nonatomic, assign) double balance;        // <0 未知（不是 0）
@property (nonatomic, assign) double freeBalance;
@property (nonatomic, assign) double purchasedBalance;
@property (nonatomic, copy, nullable) NSString *planTier;
@property (nonatomic, assign) NSTimeInterval lastSyncAt;   // 0 = 从未同步
// —— 最近 72h 到期积分（积分明细接口聚合，只读；与槽模型同口径）——
@property (nonatomic, assign) double expiring3dAmount;          // <=0 无到期 / 未知
@property (nonatomic, assign) NSTimeInterval expiring3dNearestAt; // 最近一笔，0 = 未知
@property (nonatomic, copy) NSString *expiring3dDetail;          // 逐笔明细，空串 = 无
// —— Token Plan 限额（remains_percent，纯附加信息）——
// 抓取失败 / 空 model_remains 时保留上一次的成功值；从未成功过 = hasQuota 为 NO。
// 与签到状态完全隔离：限额请求不触发 token 刷新，也不会把 needsAuth / stale 置位。
@property (nonatomic, assign) BOOL hasQuota;
@property (nonatomic, assign) double quotaIntervalUsedPercent;    // 5 小时窗口已用%，<0 未知
@property (nonatomic, assign) double quotaIntervalTotalPercent;   // <0 未知
@property (nonatomic, assign) NSTimeInterval quotaIntervalEndAt;  // 绝对时间戳，0 = 未知
@property (nonatomic, assign) BOOL quotaIntervalUnlimited;        // status === 3
@property (nonatomic, assign) double quotaWeeklyUsedPercent;      // 周窗口已用%，<0 未知
@property (nonatomic, assign) double quotaWeeklyTotalPercent;     // <0 未知
@property (nonatomic, assign) NSTimeInterval quotaWeeklyEndAt;    // 绝对时间戳，0 = 未知
@property (nonatomic, assign) BOOL quotaWeeklyUnlimited;
@property (nonatomic, copy, nullable) NSString *lastError;
@property (nonatomic, assign) BOOL stale;            // 有旧数据，但最近一次刷新失败
@property (nonatomic, assign) BOOL claimFailed;      // 上一次领取失败（不是“已签”）
@property (nonatomic, copy) NSString *dayKey;        // UTC+8 的 yyyy-MM-dd

- (nullable DeskCreditsDay *)today;
- (nullable DeskCreditsDay *)nextDay;
- (double)nextReward;        // 今天未签 = 今天奖励；已签 = 下一天奖励；<0 未知
- (NSInteger)cycleLength;    // 签到表有几天
- (NSDictionary *)dictionaryRepresentation;
+ (instancetype)snapshotWithDictionary:(NSDictionary *)d;
@end

// —— 四平台签到中心：MiniMax 已接入，其余三个先按真实接入方式占位 ——
typedef NS_ENUM(NSInteger, DeskCreditsPlatform) {
    DeskCreditsPlatformMiniMax = 0,
    DeskCreditsPlatformTrae,
    DeskCreditsPlatformWorkBuddy,
    DeskCreditsPlatformQoder,
    DeskCreditsPlatformLongCat,
    DeskCreditsPlatformDoubao,   // 豆包工作：只读额度卡（5H / 7D），末位追加不改既有值
};

typedef NS_ENUM(NSInteger, DeskCreditsSlotKind) {
    DeskCreditsSlotKindUnconnected = 0,   // 还没接入（占位）
    DeskCreditsSlotKindSigned,            // 今日已签
    DeskCreditsSlotKindPending,           // 今日待签
    DeskCreditsSlotKindClaimed,           // 活动已领（Qoder）
    DeskCreditsSlotKindNeedsAuth,         // 未授权 / 登录过期
    DeskCreditsSlotKindError,             // 领取失败 / 接口异常
    DeskCreditsSlotKindWorking,           // 同步中 / 领取中
    DeskCreditsSlotKindReady,             // 只读额度已就绪（LongCat）
    DeskCreditsSlotKindWarning,           // 只读额度较低 / 即将到期
    DeskCreditsSlotKindStale,             // 只读额度使用旧快照
};

// 每个平台的主状态视觉不同：MiniMax 轮次点、Trae 登录态条、
// WorkBuddy 连签点、Qoder 活动牌 + 设备点。
typedef NS_ENUM(NSInteger, DeskCreditsVisualKind) {
    DeskCreditsVisualNone = 0,
    DeskCreditsVisualCycle,
    DeskCreditsVisualLoginLife,
    DeskCreditsVisualStreak,
    DeskCreditsVisualClaim,
    DeskCreditsVisualTokenPacks,
};

// 记录窗口天数（当前 30）。数据层、显示层、预览与验证共用，避免各处硬编码漂移。
extern const NSInteger kDeskCreditsRecordWindowDays;

// 记录尺的一格：按位组合。没有采样 = 0；峰值日/今天可以同时成立。
typedef NS_OPTIONS(NSInteger, DeskCreditsRecordRailFlag) {
    DeskCreditsRecordRailMissing = 0,
    DeskCreditsRecordRailSampled = 1 << 0,
    DeskCreditsRecordRailPeak = 1 << 1,
    DeskCreditsRecordRailToday = 1 << 2,
};

@interface DeskCreditsSlot : NSObject <NSCopying>
@property (nonatomic, assign) DeskCreditsPlatform platform;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *unit;              // 积分 / Credits
@property (nonatomic, assign) BOOL connected;
@property (nonatomic, assign) DeskCreditsSlotKind kind;
@property (nonatomic, assign) double balance;            // <0 未知
@property (nonatomic, copy) NSString *planLine;          // 副行：套餐 / 版本 / 接入方式
@property (nonatomic, copy) NSString *statusText;        // 今日结果
@property (nonatomic, copy) NSString *footerText;        // 平台专属底部提示
// 底栏里「因到期而发琥珀」的那一段（LongCat 的「72h N」），空串 = 无。
// 拆出来是为了只给金额染色，单位（TOKEN）仍用纸色——整段染色会读成「TOKEN 也要到期」。
@property (nonatomic, copy) NSString *footerExpiryAmount;
@property (nonatomic, assign) DeskCreditsVisualKind visual;
// cycleStates: 0 未签 / 1 已签 / 2 今天已签 / 3 今天待签
@property (nonatomic, copy) NSArray<NSNumber *> *cycleStates;
@property (nonatomic, copy) NSArray<NSNumber *> *cycleBonuses;
@property (nonatomic, assign) NSInteger streakCount;
@property (nonatomic, assign) NSInteger streakTotal;
@property (nonatomic, assign) double loginDays;
@property (nonatomic, assign) double loginTotalDays;
@property (nonatomic, assign) BOOL loginWarn;
@property (nonatomic, assign) NSInteger claimCount;      // <0 未知 / 占位
@property (nonatomic, assign) NSInteger packCount;       // LongCat 有效资源包数
@property (nonatomic, assign) double currentBalance;     // LongCat 当前消耗包，<0 未知
@property (nonatomic, assign) double queuedBalance;      // LongCat 待消耗包，<0 未知
@property (nonatomic, assign) NSTimeInterval nearestExpiryAt;
@property (nonatomic, assign) BOOL deviceReady;
@property (nonatomic, assign) NSTimeInterval lastSyncAt;
@property (nonatomic, copy) NSString *authActionTitle;   // 菜单里的接入动作
@property (nonatomic, copy) NSString *hint;              // 平台约束提示
@property (nonatomic, copy) NSArray<NSString *> *actionTitles;

// —— 余额拆分（MiniMax 三数值副行）——
// 独立字段，不占用 planLine：planLine 在 tooltip / verify / README 里表示「套餐 / 接入方式」。
@property (nonatomic, assign) double freeBalance;         // <0 未知
@property (nonatomic, assign) double purchasedBalance;    // <0 未知

// —— 最近 72h 到期积分（WorkBuddy）——
@property (nonatomic, assign) double expiring3dAmount;   // <=0 无到期 / 未知
@property (nonatomic, assign) NSTimeInterval expiring3dNearestAt; // 最近一笔抵扣截止，0 = 未知
@property (nonatomic, copy) NSString *expiring3dDetail;  // 悬停逐包明细，空串 = 无
@property (nonatomic, copy) NSString *expiring3dCycleResetText; // 循环包周期重置提示，空串 = 无

// —— Token Plan 限额（MiniMax 副行双段条）——
// 只有两个窗口都可用（有限已用% + 非不限量）才上屏，否则整块不画、副行回到免费/购买。
@property (nonatomic, assign) BOOL hasQuota;
@property (nonatomic, assign) double quotaIntervalUsedPercent;
@property (nonatomic, assign) double quotaIntervalTotalPercent;
@property (nonatomic, assign) NSTimeInterval quotaIntervalEndAt;
@property (nonatomic, assign) BOOL quotaIntervalUnlimited;
@property (nonatomic, assign) double quotaWeeklyUsedPercent;
@property (nonatomic, assign) double quotaWeeklyTotalPercent;
@property (nonatomic, assign) NSTimeInterval quotaWeeklyEndAt;
@property (nonatomic, assign) BOOL quotaWeeklyUnlimited;

// —— 窗口内总积分纪录 + 最后一次签到事件（main 用本地记录填充） ——
@property (nonatomic, assign) double recordMax;          // <0 = 没有记录 / 未知
@property (nonatomic, copy, nullable) NSString *recordPeakDayKey; // yyyy-MM-dd
@property (nonatomic, assign) NSInteger recordCoverageDays;       // 0..kDeskCreditsRecordWindowDays 有采样的天数
@property (nonatomic, assign) BOOL recordNewHigh;        // 峰值日就是今天（且历史 > 1 天）
@property (nonatomic, copy) NSArray<NSNumber *> *recordRail;      // kDeskCreditsRecordWindowDays 个 DeskCreditsRecordRailFlag
@property (nonatomic, copy, nullable) NSString *lastCheckInDayKey; // yyyy-MM-dd
@property (nonatomic, assign) double lastCheckInAmount;  // <0 未知
@end

@class DeskTraeSnapshot;
@class DeskQoderSnapshot;
@class DeskWorkbuddySnapshot;
@class DeskLongCatSnapshot;
@class DeskDoubaoSnapshot;

@interface DeskCreditsCenterSnapshot : NSObject
@property (nonatomic, copy) NSArray<DeskCreditsSlot *> *slots;
@property (nonatomic, strong) DeskCreditsSnapshot *minimax;
@property (nonatomic, strong, nullable) DeskTraeSnapshot *trae;
@property (nonatomic, strong, nullable) DeskQoderSnapshot *qoder;
@property (nonatomic, strong, nullable) DeskWorkbuddySnapshot *workbuddy;
@property (nonatomic, strong, nullable) DeskLongCatSnapshot *longcat;
@property (nonatomic, strong, nullable) DeskDoubaoSnapshot *doubao;
@property (nonatomic, assign) NSInteger connectedCount;
@property (nonatomic, assign) NSInteger doneCount;       // 已签 + 已领
@property (nonatomic, assign) NSInteger pendingCount;
@property (nonatomic, assign) NSInteger errorCount;      // 需授权 + 失败
@property (nonatomic, assign) NSTimeInterval oldestSyncAt;
+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m;
+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(nullable DeskTraeSnapshot *)t
                            qoder:(nullable DeskQoderSnapshot *)q
                        workbuddy:(nullable DeskWorkbuddySnapshot *)w;
+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(nullable DeskTraeSnapshot *)t
                            qoder:(nullable DeskQoderSnapshot *)q
                        workbuddy:(nullable DeskWorkbuddySnapshot *)w
                          longcat:(nullable DeskLongCatSnapshot *)l;
+ (instancetype)centerWithMiniMax:(DeskCreditsSnapshot *)m
                             trae:(nullable DeskTraeSnapshot *)t
                            qoder:(nullable DeskQoderSnapshot *)q
                        workbuddy:(nullable DeskWorkbuddySnapshot *)w
                          longcat:(nullable DeskLongCatSnapshot *)l
                           doubao:(nullable DeskDoubaoSnapshot *)d;
// 设计预览/断言用：MiniMax 保持真实数据，另外三槽填满示例状态
+ (instancetype)previewFullCenterWithMiniMax:(DeskCreditsSnapshot *)m;
- (DeskCreditsSlot *)slotForPlatform:(DeskCreditsPlatform)p;
@end

typedef NS_ENUM(NSInteger, DeskCreditsClaimOutcome) {
    DeskCreditsClaimOutcomeUnknown = 0,
    DeskCreditsClaimOutcomeClaimed,
    DeskCreditsClaimOutcomeAlready,
    DeskCreditsClaimOutcomeNotAuthorized,
    DeskCreditsClaimOutcomeFailed,
};

@interface DeskCreditsClaimResult : NSObject
@property (nonatomic, assign) DeskCreditsClaimOutcome outcome;
@property (nonatomic, assign) double points;    // <0 未知
@property (nonatomic, assign) NSInteger dayNo;
@property (nonatomic, copy, nullable) NSString *message;
@end

// —— 纯函数：绘制、命令行和校验共用同一套口径 ——
// 到期告警：绘制、命令行、校验共用同一套判定口径。
// urgency 0 = 静默（无告警 / 已过期）、1 = 巡光 4s、2 = 巡光 2.5s。
// 分档只看剩余时间：≤24h 紧急档，72h 窗口内其余为常规档。
// 不再用「到期量占余额比例」静默——Trae 逐日滚动包在窗口内只剩个位数积分，
// 占比永远够不到阈值，会出现「徽章亮着、光影却是静的」。
#define DeskCreditsExpiringWindow (72.0 * 3600.0)  // 滚动 72h；用宏保证各处都是编译期常量
BOOL DeskCreditsInExpiringWindow(NSTimeInterval expiry, NSTimeInterval now);
// 哪些平台有 72h 到期监测能力（MiniMax / Trae / WorkBuddy / LongCat；Qoder 没有）。
BOOL DeskPlatformHas72h(DeskCreditsPlatform p);
BOOL DeskCreditsSlotHasExpiring(DeskCreditsSlot *s);
NSInteger DeskCreditsExpiryUrgency(DeskCreditsSlot *s, NSTimeInterval now);

// —— Token Plan 限额：绘制 / 命令行 / 校验共用同一套口径 ——
// 限额条画的是「已用比例」，越高越满；配色随用量走。
// 阈值：<80% 青（宽裕）、80–99% 琥珀（接近用尽）、≥100% 红（已用尽）。
typedef NS_ENUM(NSInteger, DeskCreditsQuotaTone) {
    DeskCreditsQuotaToneCalm = 0,
    DeskCreditsQuotaToneWarn,
    DeskCreditsQuotaToneCrit,
};
DeskCreditsQuotaTone DeskCreditsQuotaToneForPercent(double usedPercent);
// 限额区是否上屏：两个窗口都必须有有限已用% 且都不是「不限量」，
// 任何一项不满足就整块不画，副行回到今天的免费/购买拆分。
BOOL DeskCreditsSlotShowsQuota(DeskCreditsSlot *s);

NSString *DeskCreditsFormatPoints(double v);          // -1/NaN → "—"
NSString *DeskCreditsFormatSignedPoints(double v);    // "+1,000" / "—"
NSString *DeskCreditsDayKey(NSTimeInterval t);        // UTC+8 的日期
NSTimeInterval DeskCreditsDayStart(NSTimeInterval t); // UTC+8 当天 00:00
// 四个平台统一的自动签到窗口：北京时间每天 08:30 之后（到当天 23:59:59）
BOOL DeskCreditsAutoClaimWindowOpen(NSTimeInterval t);
// 每小时补签检查：北京时间每分钟 :05 之后，且这一小时还没跑过
BOOL DeskCreditsHourlyCheckDue(NSTimeInterval t, NSInteger lastHour);
NSInteger DeskCreditsHourOfDay(NSTimeInterval t);   // 北京时间 0..23

// 允许联网刷新的窗口（主线程与校验工具共用）：北京时间 08:30–11:00、12:00–22:30，
// 11:00–12:00 与 22:30–次日 08:30 静默。主调度在允许窗口内每分钟驱动一次，
// 多久真拉一次由各平台自己的阈值决定（MiniMax 25 分钟 / Trae·Qoder·WorkBuddy 10 分钟 /
// LongCat·豆包 15 分钟）。
BOOL DeskCreditsAutoRefreshAllowed(NSTimeInterval t);
// 每张卡的刷新阈值（秒）。各 provider 的拉取门槛与卡面徽标都走这一个函数，
// 徽标显示的「下次刷新」不会和实际联网节奏各说各话。
NSTimeInterval DeskCreditsPlatformRefreshInterval(DeskCreditsPlatform p);
// 主调度是 60 秒一拍，而各 provider 的 lastSyncAt 在联网返回后才落（比拍点晚约 1–3 秒）。
// 若按「满 interval」严格判定，到点那一拍会差这几秒不命中，刷新整轮滑到下一拍：
// Trae/WorkBuddy 10 分钟变 11 分钟、豆包 15 分钟变 16 分钟；徽标却按 interval 准时归零，
// 于是停在 0m00s 干等近一分钟。提前一个拍内留容差（< 60s，且大于网络耗时）解决。
FOUNDATION_EXPORT const NSTimeInterval kDeskCreditsRefreshTickSlack;
// provider 的「该刷新了」统一判定：到点前最后一拍就发起，又不会提前一整拍重复刷。
BOOL DeskCreditsRefreshDue(NSTimeInterval lastSyncAt, NSTimeInterval now, DeskCreditsPlatform p);
// 下一个允许窗口的起点（绝对时间戳）；当前就在允许窗口内返回 0。
NSTimeInterval DeskCreditsNextWindowStart(NSTimeInterval t);

// 卡面顶行右侧的「双时标」徽标（最近刷新 + 下次刷新/状态）：
// DeskCreditsRefreshBadge 返回尾段文本 + 档位 + 环形进度（0..1）；
// 前段「最近刷新」走 DeskCreditsLastRefreshText。未登录 / 未接入返回空串（tone = None）。
// 尾段口径：正常 7m / 最后一分钟 36s / 到点 0s / 静默 / 重试 / 同步中 / 未同步。
typedef NS_ENUM(NSInteger, DeskCreditsRefreshBadgeTone) {
    DeskCreditsRefreshBadgeToneNone = 0,
    DeskCreditsRefreshBadgeToneCalm,      // 青：正常倒计时
    DeskCreditsRefreshBadgeToneWarn,      // 琥珀：≤5 分钟 / 已到点
    DeskCreditsRefreshBadgeToneBusy,      // 亮青：正在刷新
    DeskCreditsRefreshBadgeToneSilent,    // 灰：静默窗
    DeskCreditsRefreshBadgeToneError,     // 红：错误重试
};
NSString *DeskCreditsRefreshBadge(DeskCreditsSlot *s, NSTimeInterval now,
                                  DeskCreditsRefreshBadgeTone *_Nullable tone,
                                  double *_Nullable progress);
// 最近一次成功同步时刻的显示文案（UTC+8，纯整数运算，可安全用于每帧绘制路径）：
// 距上次 <60s「刚刚」；同日「HH:mm」；昨天「昨天 HH:mm」；更早「MM/DD」；
// lastSyncAt ≤ 0「未同步」；时钟回拨 / 未来时间钳成「刚刚」。
NSString *DeskCreditsLastRefreshText(NSTimeInterval lastSyncAt, NSTimeInterval now);
// 最近刷新是否跨天（跨天时徽标只写「昨天 HH:mm / MM/DD」，不拼倒计时，避免撞平台名）。
BOOL DeskCreditsLastRefreshCrossDay(NSTimeInterval lastSyncAt, NSTimeInterval now);
NSString *DeskCreditsStatusText(DeskCreditsSnapshot *s);
NSString *DeskCreditsNextText(DeskCreditsSnapshot *s);
NSString *DeskCreditsCycleText(DeskCreditsSnapshot *s);
NSString *DeskCreditsSyncText(NSTimeInterval lastSyncAt, NSTimeInterval now);
BOOL DeskCreditsSyncIsStale(NSTimeInterval lastSyncAt, NSTimeInterval now);
NSString *DeskCreditsPhaseText(DeskCreditsSnapshot *s);
NSString *DeskCreditsPKCEVerifier(void);
NSString *DeskCreditsPKCEChallenge(NSString *verifier);

// 解析：失败返回 nil / NO，并在 err 里给出可读原因。
DeskCreditsSnapshot *_Nullable DeskCreditsSnapshotByApplyingStatus(DeskCreditsSnapshot *base,
                                                                  NSDictionary *json,
                                                                  NSError *_Nullable *_Nullable err);
BOOL DeskCreditsApplyMembership(DeskCreditsSnapshot *s, NSDictionary *json,
                                NSError *_Nullable *_Nullable err);
// 积分明细（credit/details）聚合最近 72h 内到期且仍有剩余的积分；失败不动原值。
BOOL DeskCreditsApplyCreditDetails(DeskCreditsSnapshot *s, NSDictionary *json,
                                   NSTimeInterval now, NSError *_Nullable *_Nullable err);
// Token Plan 限额（remains_percent）：失败返回 NO 且不动原值（调用方保留上一次成功结果）。
BOOL DeskCreditsApplyTokenPlanQuota(DeskCreditsSnapshot *s, NSDictionary *json,
                                    NSError *_Nullable *_Nullable err);
DeskCreditsClaimResult *DeskCreditsClaimResultFromResponse(NSDictionary *json,
                                                           NSError *_Nullable *_Nullable err);

@interface DeskCreditsProvider : NSObject
- (instancetype)initWithDirectory:(NSString *)directory NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, copy) NSString *directory;
// 只读快照；主线程读到的永远是一个完整对象（provider 每次换新对象，不原地改）
@property (nonatomic, readonly, strong) DeskCreditsSnapshot *snapshot;
@property (nonatomic, readonly) BOOL authorized;
@property (nonatomic, readonly) BOOL needsAuth;

// 回调都在 provider 自己的串行队列上触发；UI 侧自己切主线程。
@property (nonatomic, copy, nullable) void (^onChange)(DeskCreditsSnapshot *s);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

- (BOOL)load;                    // 读凭据与上次快照；可重复调用
- (void)start;                   // 载入 + 首次刷新（异步）
- (void)tick;                    // 每日调度：按需刷新/领取（异步）
- (void)refreshAsync;            // 状态 + 余额
- (void)refreshBalanceAsync;
- (void)claimAsync;              // 手动“立即签到”

// 设备码授权：URL handler 在拿到授权页时调用一次，completion 在流程结束时调用。
- (void)beginAuthorizationWithURLHandler:(void (^_Nullable)(NSString *url))urlHandler
                               completion:(void (^_Nullable)(BOOL ok, NSError *_Nullable err))completion;
- (void)cancelAuthorization;

// 同步口：命令行走这条；不要在 provider 的异步队列之外并发调用。
- (BOOL)refreshSyncWithBalance:(BOOL)withBalance error:(NSError *_Nullable *_Nullable)err;
- (BOOL)refreshBalanceSync:(NSError *_Nullable *_Nullable)err;
- (DeskCreditsClaimResult *)claimSync:(NSError *_Nullable *_Nullable)err;

// 校验/预览用：把测试 JSON 直接喂进来，不联网
- (void)ingestStatusForVerify:(NSDictionary *)json error:(NSError *_Nullable *_Nullable)err;
@end

NS_ASSUME_NONNULL_END
