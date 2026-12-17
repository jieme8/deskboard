// 豆包工作：只读额度快照（5H / 7D 滚动额度 + 签到 + 订阅档）。
// API 尚未抓包接入：无 Cookie 时保持 Unconnected 占位态，不造假数据。
// 凭据只存在自己的目录 / keychain service，绝不读写豆包客户端的私有目录。
#import <Foundation/Foundation.h>
#import "credits.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskDoubaoPhase) {
    DeskDoubaoPhaseUnknown = 0,
    DeskDoubaoPhaseReady,
    DeskDoubaoPhaseNeedsAuth,
    DeskDoubaoPhaseError,
};

@interface DeskDoubaoSnapshot : NSObject <NSCopying>
@property (nonatomic, assign) DeskDoubaoPhase phase;
@property (nonatomic, assign) BOOL hasSession;
@property (nonatomic, assign) BOOL authorizing;
@property (nonatomic, assign) BOOL refreshing;
@property (nonatomic, assign) double balance;          // 剩余额度，<0 未知
@property (nonatomic, copy)   NSString *planLine;      // 订阅档位 + 接入方式
@property (nonatomic, assign) double quotaIntervalUsedPercent;  // 5H 已用%，<0 未知
@property (nonatomic, assign) NSTimeInterval quotaIntervalEndAt; // 5H 重置时刻
@property (nonatomic, assign) double quotaWeeklyUsedPercent;    // 7D 已用%，<0 未知
@property (nonatomic, assign) NSTimeInterval quotaWeeklyEndAt;   // 7D 重置时刻
@property (nonatomic, assign) NSInteger streakCount;    // 连签天数，<0 未知
@property (nonatomic, assign) NSInteger todayBonus;     // 今日签到可得额度，<0 未知
@property (nonatomic, assign) BOOL checkedInToday;      // 今日是否已领（接口直给时用）
@property (nonatomic, assign) BOOL mondayDouble;        // 周一翻倍
// 签到态的本地推断（网页版 quota/summary 不含签到字段，只能靠活动赠送额度窗口的日内增量反推）：
// rewardTotal    = incentive_quota_section 里 doubao_activity_reward_quota 的 total_amount，<0 未知
// rewardDayKey   = 记录 rewardTotal 时的北京日
// rewardBaseTotal= 当日首次观测到的 total_amount（当天基线）
// rewardSeenGrowth = 当日观测到 total_amount 相对基线增长（等价于「今天签过」）
@property (nonatomic, assign) double rewardTotal;
@property (nonatomic, copy)   NSString *rewardDayKey;
@property (nonatomic, assign) double rewardBaseTotal;
@property (nonatomic, assign) BOOL rewardSeenGrowth;
// 手动标记「我今天已经签过了」：胶囊点「签到」时写入，跨天自动失效。
@property (nonatomic, copy)   NSString *manualCheckInDayKey;
// 签到提醒去重状态（随时光快照一起持久化到 doubao.json）：
// remindDayKey = UTC+8 的 yyyy-MM-dd；remindFiredMask 低三位对应 10:00/14:00/20:30 三档。
@property (nonatomic, copy)   NSString *remindDayKey;
@property (nonatomic, assign) NSInteger remindFiredMask;
@property (nonatomic, assign) NSTimeInterval lastSyncAt;
@property (nonatomic, assign) BOOL stale;
@property (nonatomic, copy, nullable) NSString *lastError;
- (NSDictionary *)dictionaryRepresentation;
+ (instancetype)snapshotWithDictionary:(NSDictionary *)dictionary;
@end

// 把 JSON 应用到一个副本；失败返回 NO 且不动原值。字段容错，缺失即 -1 / 0。
BOOL DeskDoubaoApplySummary(DeskDoubaoSnapshot *snapshot, NSDictionary *json,
                            NSTimeInterval now, NSError *_Nullable *_Nullable error);
NSString *DeskDoubaoFormatQuota(double value);
BOOL DeskDoubaoShouldRefresh(DeskDoubaoSnapshot *snapshot, NSTimeInterval now);

// —— 未签到提醒：纯函数判定 + 去重状态（不联网、不画界面，校验工具可直接喂样本）——
// 北京时间三档提醒时点：10:00 / 14:00 / 20:30，各占 bit0/bit1/bit2。
typedef NS_ENUM(NSInteger, DeskDoubaoRemindStage) {
    DeskDoubaoRemindStageNone = 0,
    DeskDoubaoRemindStage1000 = 1,   // bit0
    DeskDoubaoRemindStage1400 = 2,   // bit1
    DeskDoubaoRemindStage2030 = 4,   // bit2
};
// 当前北京时间落在哪一档的触发窗内。
// 窗口是「档位时刻起、当天结束前」而不是整点 60 分钟：错过整点（睡眠 / 未运行）不再永久丢档，
// 10:00 档当天任何时刻都能补报；去重仍保证每档每天只报一次。
// 返回 DeskDoubaoRemindStageNone 表示今天还没到最早一档。
DeskDoubaoRemindStage DeskDoubaoRemindStageAtTime(NSTimeInterval now);
// 今天是否视为「已签到」：接口直给 checkedInToday > 手动标记 > 活动额度日内增长。
// 网页版拿不到签到字段，所以这一层必须能只靠本地观测得出结论。
BOOL DeskDoubaoIsCheckedInToday(DeskDoubaoSnapshot *snapshot, NSTimeInterval now);
// 用新抓到的活动赠送额度总额更新本地签到推断（跨天重置基线、日内看增长）。
void DeskDoubaoObserveRewardTotal(DeskDoubaoSnapshot *snapshot, double rewardTotal, NSTimeInterval now);
// 手动标记今天已签（胶囊点「签到」时调用）。
void DeskDoubaoMarkManualCheckIn(DeskDoubaoSnapshot *snapshot, NSTimeInterval now);
// 该快照此刻是否需要弹「今天没签到」提醒。判定：已登录 + Ready + 非陈旧 +
// 今天未签 + 当前命中一个档位 + 该档位当日未报过。全部满足才 YES。
BOOL DeskDoubaoShouldRemind(DeskDoubaoSnapshot *snapshot, NSTimeInterval now);
// 把某档标记为当日已报（调用方负责随后持久化 snapshot）。跨天自动清掩码。
void DeskDoubaoMarkReminded(DeskDoubaoSnapshot *snapshot, DeskDoubaoRemindStage stage, NSTimeInterval now);
BOOL DeskDoubaoCookieAllowed(NSHTTPCookie *cookie);
NSData *DeskDoubaoArchiveCookies(NSArray<NSHTTPCookie *> *cookies);
NSArray<NSHTTPCookie *> *DeskDoubaoRestoreCookies(NSData *data);
BOOL DeskDoubaoSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service,
                           NSError *_Nullable *_Nullable error);
NSArray<NSHTTPCookie *> *DeskDoubaoLoadCookies(NSString *service);
BOOL DeskDoubaoDeleteCookies(NSString *service, NSError *_Nullable *_Nullable error);

typedef NSDictionary *_Nullable (^DeskDoubaoRequestBlock)(NSURLRequest *request,
                                                          NSError *_Nullable *_Nullable error);

@interface DeskDoubaoCredits : NSObject
- (instancetype)initWithDirectory:(NSString *)directory keychainService:(NSString *)keychainService;
- (instancetype)initWithDirectory:(NSString *)directory
                   keychainService:(NSString *)keychainService
                      requestBlock:(nullable DeskDoubaoRequestBlock)requestBlock;
- (instancetype)init;

@property (nonatomic, readonly, copy) NSString *directory;
@property (nonatomic, readonly, strong) DeskDoubaoSnapshot *snapshot;
@property (nonatomic, readonly) BOOL hasSession;
@property (nonatomic, copy, nullable) void (^onChange)(DeskDoubaoSnapshot *snapshot);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
// 额度接口带 a_bogus 签名，只能由 WKWebView 页面抓取；provider 通过此回调请求主线程抓取。
@property (nonatomic, copy, nullable) void (^onQuotaFetch)(void);

- (BOOL)load;
// 把 WKWebView 页面抓到的真实额度 JSON 喂回 provider（内部走 DeskDoubaoApplySummary）。
- (void)applyQuotaJSON:(NSDictionary *)json;
// 未签到提醒判定：命中档位时标记去重并发布（跨天清掩码、静默窗不报、已登录才判）。
// 返回命中的档位；DeskDoubaoRemindStageNone 表示这一拍不该提醒。
- (DeskDoubaoRemindStage)checkReminderNow;
// 手动标记今天已签（胶囊点「签到」）：写 manualCheckInDayKey 并发布，卡面立刻回到只读额度态。
- (void)markCheckedInToday;
- (void)start;
- (void)tick;
- (void)refreshAsync;
- (void)beginAuthorizationWithURLHandler:(void (^_Nullable)(NSString *url))urlHandler
                               completion:(void (^_Nullable)(BOOL ok, NSError *_Nullable error))completion;
- (void)completeAuthorizationWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                              completion:(void (^_Nullable)(BOOL ok, NSError *_Nullable error))completion;
- (void)cancelAuthorization;
- (BOOL)clearCredentials:(NSError *_Nullable *_Nullable)error;
@end

NS_ASSUME_NONNULL_END
