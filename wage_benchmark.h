// 上海工资基准：最低工资 / 社平工资 / 社保基数上下限。
// 纯 Foundation，不碰 AppKit、不读卡面时钟。
//
// 数据只有一条权威链：官方核对表（人社部 + 上海人社局公布值）→ 模型同步（每月 1 号）→ 本机缓存。
// 模型与缓存都必须过同一道「官方口径闸」：社平与基数要能逐值对上官方表里对应年度的公布值，
// 最低工资要能对上人社部表里的上海现行值。数值区间/比例只挡数量级错误，挡不住「差一点」的错值。
#import <Foundation/Foundation.h>
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

@interface DeskWageBenchmark : NSObject
@property (nonatomic, readonly) double minWageMonthly;   // 月最低工资，元
@property (nonatomic, readonly) double minWageHourly;    // 小时最低工资，元
@property (nonatomic, readonly) double socialAverage;    // 全口径社平工资，元/月
@property (nonatomic, readonly) double socBaseLow;       // 社保基数下限，元/月
@property (nonatomic, readonly) double socBaseHigh;      // 社保基数上限，元/月
// 社平工资的适用年度（2025 = 2025 年度公布值，次年 7 月起作社保基数上下限）。
// 数值必须绑定年度才谈得上新鲜度：同一年内官方只有一个公布值，对不上就是幻觉。
@property (nonatomic, readonly) NSInteger socialAverageYear;
// 该年度值的公布年份（上海惯例 = 适用年度 + 1）。仅在官方表外的更新年度用来区分公布值与预测值，
// 同年度时恒为 0（此时逐值对官方公布值即可，不需要它）。
@property (nonatomic, readonly) NSInteger publishedYear;
@property (nonatomic, readonly, copy) NSString *source;  // "model" / "cache" / "builtin"
@property (nonatomic, readonly, copy) NSString *note;    // 官方来源与口径简述
@property (nonatomic, readonly, strong, nullable) NSDate *syncedAt;
// 同步过程留痕（本次调用的可见性；不入缓存、只在内存），用于浮层展示"怎么来的"。
@property (nonatomic, readonly, copy, nullable) NSString *syncModel;   // 模型名
@property (nonatomic, readonly) NSInteger promptTokens;
@property (nonatomic, readonly) NSInteger completionTokens;
@property (nonatomic, readonly) NSTimeInterval syncDuration;
@property (nonatomic, readonly, copy, nullable) NSString *validationNote;  // 校验结论
- (instancetype)initWithMinWageMonthly:(double)minMonthly minWageHourly:(double)minHourly
                        socialAverage:(double)avg socBaseLow:(double)low socBaseHigh:(double)high
                     socialAverageYear:(NSInteger)year publishedYear:(NSInteger)publishedYear
                                source:(NSString *)source note:(NSString *)note
                              syncedAt:(nullable NSDate *)syncedAt;
// 带同步留痕的构造（仅 model 来源使用）
- (instancetype)initWithMinWageMonthly:(double)minMonthly minWageHourly:(double)minHourly
                        socialAverage:(double)avg socBaseLow:(double)low socBaseHigh:(double)high
                     socialAverageYear:(NSInteger)year publishedYear:(NSInteger)publishedYear
                                source:(NSString *)source note:(NSString *)note
                              syncedAt:(nullable NSDate *)syncedAt
                             syncModel:(nullable NSString *)syncModel
                         promptTokens:(NSInteger)promptTokens completionTokens:(NSInteger)completionTokens
                         syncDuration:(NSTimeInterval)syncDuration
                        validationNote:(nullable NSString *)validationNote NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

// 内置核对值（人社部《全国各省最低工资标准情况》截至 2026-10-01；上海人社局 2026-08-18 公告）
DeskWageBenchmark *DeskWageBuiltin(void);

// 官方表最新年度的社平适用年度（用于文案与「是否比已采纳年度更旧」的判断）。
NSInteger DeskWageLatestSocialYear(void);

// 量级闸：数值区间 + 上下限与社平的比例关系（下限≈社平×0.6、上限≈社平×3）。
// 只挡数量级错误；「同年度却对不上公布值」由官方口径闸负责。
BOOL DeskWageBenchmarkValid(DeskWageBenchmark *w, NSError *_Nullable *_Nullable err);

// 官方口径闸（模型与缓存共用同一条）：
//   最低工资 = 人社部表里上海现行值；社平与基数 = 官方表对应年度的公布值（逐值相等）。
//   适用年度比官方表更新（表外年度）时按「新发布」放行，但必须算术自洽且 note 写明公布年份。
// nowYear 抽成参数是为了让「表外新年度」那条分支可以被确定性测试（当年-1 之前还不存在这种年度）。
BOOL DeskWageOfficialAcceptable(DeskWageBenchmark *w, NSError *_Nullable *_Nullable err);
BOOL DeskWageOfficialAcceptableForYear(DeskWageBenchmark *w, NSInteger nowYear,
                                        NSError *_Nullable *_Nullable err);

// —— 模型通道（纯函数）——
NSArray<NSDictionary *> *DeskWageMessages(void);
DeskWageBenchmark *_Nullable DeskWageParseModelText(NSString *text, NSError *_Nullable *_Nullable err);

// —— 缓存（wage-benchmark.json，原子写）——
NSString *DeskWageCachePath(NSString *dir);
BOOL DeskWageSaveCache(DeskWageBenchmark *w, NSString *dir, NSError *_Nullable *_Nullable err);
DeskWageBenchmark *_Nullable DeskWageLoadCache(NSString *dir);

// —— 同步编排：active = 内存 → 缓存 → 内置；sync 成功覆盖缓存，失败保留 active ——
// 每月 1 号触发一次：用 NSUserDefaults 记录上次成功月份（yyyyMM），
// checkMonthlyIfNeeded 在月份变化时发起同步；24h 定时器由宿主驱动调用。
@interface DeskWageSync : NSObject
- (instancetype)initWithCacheDir:(NSString *)dir NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, copy, nullable) void (^onSyncDone)(DeskWageBenchmark *_Nullable active,
                                                          NSError *_Nullable err);
// 同步过程进度回调（主线程）：供浮层显示「正在用 X 模型查询…」「校验中」「完成」。
@property (nonatomic, copy, nullable) void (^onProgress)(NSString *message);
@property (nonatomic, readonly, getter=isSyncing) BOOL syncing;
- (nullable DeskWageBenchmark *)activeBenchmark;
// 主线程调用；当月已成功则直接回调当前 active、不联网。
- (void)checkMonthlyIfNeededWithRoute:(nullable DeskModelRoute *)route;
// 手动强制同步（菜单「立即更新工资基准」用）。
- (void)syncWithRoute:(nullable DeskModelRoute *)route;
@end

NS_ASSUME_NONNULL_END
