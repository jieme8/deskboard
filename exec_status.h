// 签到中心卡底新增区的数据源：四个 AI 工具的执行状态 + MiniMax 今日 token。
// 只采样、不画界面、不联网；全部走本机文件与进程，缺字段一律留空而不是编数。
//
// 证据强度分三层，卡面必须按层分开画（进程活着 ≠ 正在执行）：
//   Call    —— MiniMax：逐次调用真值，messages.jsonl 的 usage / stopReason / content 块
//   Session —— WorkBuddy：会话级，workbuddy.db 的 sessions + session_usage
//   Process —— Trae / 豆包：进程存活 + 存储 mtime，拿不到阶段
//   None    —— Qoder / LongCat：这次不画
#import <Foundation/Foundation.h>
#import "credits.h"

NS_ASSUME_NONNULL_BEGIN

// 进程级「活跃」判定窗口：存储 mtime 在这个秒数内才算在用。
FOUNDATION_EXPORT const NSTimeInterval kExecActiveWindow;
// 豆包 agent 执行态窗口：agent_infra 日志 mtime 在这个秒数内算「正在执行」。
// 比进程窗口短（agent 每几秒写一次），agent 一停即可收光动效。
FOUNDATION_EXPORT const NSTimeInterval kDoubaoExecWindow;

typedef NS_ENUM(NSInteger, DeskExecEvidence) {
    DeskExecEvidenceNone = 0,
    DeskExecEvidenceCall,
    DeskExecEvidenceSession,
    DeskExecEvidenceProcess,
};

typedef NS_ENUM(NSInteger, DeskExecPhase) {
    DeskExecPhaseNone = 0,
    DeskExecPhaseThink,     // 思考中：最后一条是用户消息，模型还没回
    DeskExecPhaseTool,      // 工具调用中：stopReason = toolUse，或最后一条是工具结果
    DeskExecPhaseOut,       // 输出中：assistant 正在写文本
    DeskExecPhaseWait,      // 等你回复：stopReason = stop
    DeskExecPhaseRunning,   // 进程在跑，但本机读不到阶段
    DeskExecPhaseOff,       // 没开
};

@interface DeskExecStatus : NSObject <NSCopying>
// 证据强度；None 时卡面整行印「—」。
@property (nonatomic, assign) DeskExecEvidence evidence;
@property (nonatomic, assign) DeskExecPhase phase;
// 主文案：阶段名 / 会话任务名 / 「运行中 · 阶段未知」/「上次活跃 HH:MM」。
@property (nonatomic, copy) NSString *text;
// 附属文案（等宽）：工具名；空串 = 不画。
@property (nonatomic, copy) NSString *detail;
// 右对齐文本：执行计时 mm:ss / 上下文占用 % / 活跃时刻；空串 = 不画。
@property (nonatomic, copy) NSString *rightText;
// 进程级专用：存储在最近 kExecActiveWindow 秒内被写过（只对 Trae / 豆包有意义）。
// 决定卡面写「运行中」还是「运行中 · 空闲」，以及状态点带不带光晕。
@property (nonatomic, assign) BOOL active;
// 是否处于「执行中」：执行中动效（卡框巡光 / 阶段指示器 / 秒表）的唯一判定源。
// 只有拿得到「任务级」证据的平台才可能为 YES：
//   Call = 真阶段（思考/工具/输出）且最后一条消息距今 ≤ kExecActiveWindow；
//   Session = last_activity_at 距今 ≤ kExecActiveWindow；
//   Process（Trae / 豆包）只有进程 + 存储 mtime —— IDE 开着空闲时也会周期性写状态库
//   （实测 Trae 启动/空闲时 state.vscdb mtime 照常刷新），证明不了在跑任务 → 恒 NO。
// 等你回复 / 空闲 / 未运行 / 无数据一律 NO。
@property (nonatomic, assign) BOOL executing;
// 会话级上下文占用 0..1；<0 = 没有，不画环。
@property (nonatomic, assign) double contextRatio;
// 今日新烧 token（input + output + cacheWrite）；<0 = 拿不到，印「—」。
@property (nonatomic, assign) double todayBurn;
// 今日缓存读（cacheRead）；<0 = 拿不到。
@property (nonatomic, assign) double todayCache;
@property (nonatomic, assign) NSInteger todayCalls;
// 本次执行已持续秒数；<0 = 不在执行中，不画计时。
@property (nonatomic, assign) NSTimeInterval elapsed;
+ (instancetype)noneStatus;
@end

// 采样器：路径都可覆盖（校验 / 预览直接喂合成目录），传 nil 用本机默认路径。
// 采样是同步的，调用方自己决定节奏（main 用 10 秒一拍）。
@interface DeskExecSampler : NSObject
- (instancetype)initWithMinimaxRoot:(nullable NSString *)minimaxRoot
                        workbuddyDB:(nullable NSString *)workbuddyDB
                           traeRoot:(nullable NSString *)traeRoot
                         doubaoRoot:(nullable NSString *)doubaoRoot NS_DESIGNATED_INITIALIZER;
// 只给校验用：覆盖豆包 agent_infra 日志目录（合成日志样本）。生产路径传 nil 走默认。
- (void)setDoubaoLogDirForVerify:(nullable NSString *)dir;
- (instancetype)init;
// 采样一次。now 传当前 Unix 秒，用于算北京日期与计时。
- (void)sampleAt:(NSTimeInterval)now;
// 未采样过 / 该平台不画时返回 evidence = None 的占位。
- (DeskExecStatus *)statusForPlatform:(DeskCreditsPlatform)platform;
// 供卡面与校验读：全部平台的状态快照（platform → status）。
- (NSDictionary<NSNumber *, DeskExecStatus *> *)allStatuses;
// 只给校验用：合成 DB 测试无法真开 WorkBuddy 客户端，强制认为其进程在运行，
// 好让采样走进会话级分支按 status 判定 executing。生产路径恒 NO，不触碰。
@property (nonatomic, assign) BOOL forceWorkbuddyRunningForVerify;

// —— 纯函数（校验直接喂样本断言，不碰本机）——
// 把一条 messages.jsonl 解析成聚合结果；todayStart / todayEnd 是北京自然日的 Unix 秒区间。
+ (NSDictionary *)aggregateMinimaxData:(nullable NSData *)data
                            todayStart:(NSTimeInterval)todayStart
                              todayEnd:(NSTimeInterval)todayEnd;
// 由「最后一条消息」判定阶段。role / stopReason / blocks 取自 messages.jsonl。
+ (DeskExecPhase)phaseForLastRole:(nullable NSString *)role
                       stopReason:(nullable NSString *)stopReason
                           blocks:(nullable NSArray *)blocks;
// 会话任务态是否代表「正在执行」：仅 working / active（进行中）为 YES，
// completed / archived / pending / 未知一律 NO —— 执行结束必须立刻停掉动效，
// 不再靠 last_activity_at + 活跃窗口猜测（那样结束之后还会空转满窗口）。
+ (BOOL)sessionStatusMeansExecuting:(nullable NSString *)status;
// 豆包 agent_infra 日志解析（纯函数，校验直接喂日志文本）：
// 从日志尾部取最后一条 invoke 的方法名（如 shell:run_task → 工具名），
// 以及最后一个毫秒时间戳（Unix 秒）。没有可识别行返回 nil / 0。
+ (nullable NSString *)doubaoMethodFromLogTail:(nullable NSString *)text;
+ (NSTimeInterval)doubaoLastTimeFromLogTail:(nullable NSString *)text;
// 是否处于执行中：最后活动时间在窗口内（agent 执行密集写日志，停则 mtime 停）。
+ (BOOL)doubaoExecutingFromTime:(NSTimeInterval)lastTime now:(NSTimeInterval)now;
// 文本格式化：token 数量（578K / 1.03M）与计时（mm:ss）。
+ (NSString *)formatTokens:(double)value;
+ (NSString *)formatElapsed:(NSTimeInterval)seconds;
@end

NS_ASSUME_NONNULL_END
