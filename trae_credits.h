// Trae（国内版）每日签到：本机 Trae CN 的 storage.json 登录态，直连官方 checkin_credits 接口。
// 自动续期：IDE 没运行时，令牌剩 <3 天（含已过期）就自己 ExchangeToken 并把新凭据写回
// storage.json；IDE 开着绝不碰（续期轮换 refreshToken，会踢掉正开着的 IDE）。
#import <Foundation/Foundation.h>
#import "credits.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskTraePhase) {
    DeskTraePhaseUnknown = 0,   // 还没同步过
    DeskTraePhaseReady,         // 登录态可用，接口已拉通
    DeskTraePhaseNeedsAuth,     // 没登录态 / 令牌过期
    DeskTraePhaseError,         // 有登录态，但上次同步失败
};

@interface DeskTraeSnapshot : NSObject <NSCopying>
@property (nonatomic, assign) DeskTraePhase phase;
@property (nonatomic, assign) BOOL connected;        // storage.json 里有可用登录态
@property (nonatomic, copy)   NSString *uid;
@property (nonatomic, copy)   NSString *nickname;
@property (nonatomic, copy)   NSString *planTier;    // Free / PRO，来自 storage.json 的 entitlementInfo
@property (nonatomic, copy)   NSString *deviceId;
@property (nonatomic, assign) NSTimeInterval tokenExpiresAt;
@property (nonatomic, assign) double tokenSpanDays;  // 令牌签发到过期的天数，登录态条满格
@property (nonatomic, assign) NSTimeInterval refreshExpiresAt;  // refreshToken 到期（约 180 天）
@property (nonatomic, assign) NSTimeInterval renewedAt;         // 上次自动续期成功，0 = 没有
@property (nonatomic, assign) BOOL hasStatus;
@property (nonatomic, assign) BOOL enabled;          // 服务端的签到活动开关
@property (nonatomic, assign) BOOL checkedIn;
@property (nonatomic, assign) double todayCredits;   // <0 未知
@property (nonatomic, assign) double extraCredits;   // 额外奖励，0 = 没有
@property (nonatomic, assign) double balance;        // 剩余积分，<0 未知
@property (nonatomic, assign) double consumed;
@property (nonatomic, assign) double total;
@property (nonatomic, assign) BOOL claiming;
@property (nonatomic, assign) BOOL claimFailed;
@property (nonatomic, assign) BOOL refreshing;
@property (nonatomic, assign) NSTimeInterval lastSyncAt;   // 0 = 从未同步
@property (nonatomic, copy, nullable) NSString *lastError;
// —— 72h 内到期的积分包（来自 user_entitlement_pack_list）——
// 每个签到包独立计算：剩余 = quota.credits_limit − usage.credits_amount。
@property (nonatomic, assign) double expiring3dAmount;      // 72h 内到期且仍有剩余的积分合计
@property (nonatomic, assign) NSTimeInterval expiring3dNearestAt;  // 最近一个到期时刻，0 = 无
@property (nonatomic, copy) NSString *expiring3dDetail;     // 逐包明细文案
@property (nonatomic, copy)   NSString *dayKey;      // UTC+8 的 yyyy-MM-dd
@property (nonatomic, readonly) double loginDays;    // 令牌还剩几天（0 = 已过期）
@property (nonatomic, readonly) BOOL loginWarn;      // 剩不到 7 天转琥珀

- (NSDictionary *)dictionaryRepresentation;
+ (instancetype)snapshotWithDictionary:(NSDictionary *)d;
@end

// 解密 storage.json 里的 dGMFEAAA… 信封；测试可喂合成 fixture。
NSData *_Nullable DeskTraeDecryptStorageValue(NSString *base64, NSError *_Nullable *_Nullable err);
// 加密（解密逆过程）：JSON 明文 → base64 信封。写回 storage.json 用。
NSString *_Nullable DeskTraeEncryptStorageValue(NSData *body, NSError *_Nullable *_Nullable err);
// 从 storage.json 解析 token / uid / nickname / deviceId / planTier，不联网。
NSDictionary *_Nullable DeskTraeStorageCredentials(NSDictionary *storage,
                                                   NSError *_Nullable *_Nullable err);
// —— 自动续期协议（纯函数，校验可复算）——
// 设备密钥对（iCubeAuthInfo://icube-dc:<deviceId> 条目）；deviceIdOut 回 15 位设备号。
NSDictionary *_Nullable DeskTraeDeviceKeyPair(NSDictionary *storage,
                                              NSString *_Nullable *_Nullable deviceIdOut,
                                              NSError *_Nullable *_Nullable err);
// ClientID：读 product.json 的 authConfig；读不到回 Trae CN stable 兜底值。
NSString *DeskTraeClientID(NSDictionary *_Nullable product, BOOL *_Nullable soloOut);
// DeviceInfo：与 IDE _buildDeviceInfo 同字段。
NSDictionary *DeskTraeDeviceInfo(NSString *deviceId, NSString *_Nullable machineId,
                                 NSString *publicKeyPEM, NSString *clientVersion, BOOL solo);
// DeviceProof 签名：ECDSA-SHA256("POST\n路径\nClientID\nRefreshToken\n时间戳\nnonce")，base64。
NSString *_Nullable DeskTraeRenewSignature(NSString *path, NSString *clientID, NSString *refreshToken,
                                           NSString *privPEM, NSString *pubPEM,
                                           NSInteger timestamp, NSString *nonce,
                                           NSError *_Nullable *_Nullable err);
// 续期请求体（与 IDE exchangeTokenByRefreshToken 同构）。
NSDictionary *_Nullable DeskTraeRenewRequestBody(NSString *clientID, NSString *ideVersion,
                                                 NSString *refreshToken, NSDictionary *deviceInfo,
                                                 NSString *privPEM, NSString *pubPEM,
                                                 NSInteger timestamp, NSString *nonce,
                                                 NSError *_Nullable *_Nullable err);
// 续期结果写进 auth 字典：只换 token/refreshToken/三个时间戳，其余键保留。
NSDictionary *_Nullable DeskTraeAuthByApplyingRenewResult(NSDictionary *auth, NSDictionary *result,
                                                          NSTimeInterval now,
                                                          NSError *_Nullable *_Nullable err);
// 续期策略：剩 <3 天（含已过期）且 IDE 没运行；到期时间未知不续。
BOOL DeskTraeShouldAutoRenew(NSTimeInterval expiresAt, NSTimeInterval now, BOOL ideRunning);
// refreshToken 被服务器判死的错误码（命中就别再拿同一个 RT 重试）。
BOOL DeskTraeRenewErrorIsFatal(NSString *_Nullable code);
// IDE 是否在运行（bundle id 前缀 cn.trae 或进程名 Trae 开头）。
BOOL DeskTraeIDERunning(void);
// 写回校验口：重读 storage.json → 只换 auth 信封 → 备份原件（0600）→ 原子写、保留权限。
BOOL DeskTraeWriteBackRenew(NSString *storagePath, NSDictionary *newAuth,
                            NSString *_Nullable backupPath, NSError *_Nullable *_Nullable err);
// 领取响应 → 统一结果（0 = 成功；9074/9095/9004 = 设备校验；含“已签” = 今日已签）
DeskCreditsClaimResult *DeskTraeClaimResultFromResponse(NSDictionary *json);
// 自动签到窗口：北京时间 08:30 后，活动开启、拿到状态、今天还没签、也不在领取中
BOOL DeskTraeShouldAutoClaim(DeskTraeSnapshot *s, NSTimeInterval now);
// 权益包 → 72h 内到期积分（剩余 = credits_limit − usage.credits_amount）
void DeskTraeApplyEntitlementPacks(id packs, DeskTraeSnapshot *s, NSTimeInterval now);
// storage.json 的默认搜索路径（Trae CN 优先）；第一个存在的。
NSString *_Nullable DeskTraeDefaultStoragePath(void);

@interface DeskTraeCredits : NSObject
- (instancetype)initWithStoragePath:(nullable NSString *)storagePath
                          statePath:(nullable NSString *)statePath NS_DESIGNATED_INITIALIZER;
- (instancetype)init;

@property (nonatomic, readonly, copy) NSString *storagePath;
@property (nonatomic, readonly, strong) DeskTraeSnapshot *snapshot;
// 回调都发在 provider 自己的串行队列上；UI 侧自己切主线程。
@property (nonatomic, copy, nullable) void (^onChange)(DeskTraeSnapshot *s);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

- (BOOL)load;                 // 读登录态 + 上次快照；不联网
- (void)start;                // 载入 + 首次刷新（异步）
- (void)tick;                 // 每分钟调度：过期就刷状态；过了 00:05 未签就自动领
- (void)refreshAsync;
- (void)claimAsync;

// 同步口：命令行走这条
- (BOOL)refreshSyncWithBalance:(BOOL)withBalance error:(NSError *_Nullable *_Nullable)err;
- (DeskCreditsClaimResult *)claimSync:(NSError *_Nullable *_Nullable)err;
// 强制续期（不看剩余天数，但仍守 IDE 没运行 / RT 没被判死）；成功写回 storage.json 并重读。
- (BOOL)renewLoginForceSync:(NSError *_Nullable *_Nullable)err;

// 校验用：把测试 JSON 直接喂进来，不联网
- (BOOL)ingestStatusForVerify:(NSDictionary *)json error:(NSError *_Nullable *_Nullable)err;
- (BOOL)ingestBalanceForVerify:(NSDictionary *)json error:(NSError *_Nullable *_Nullable)err;
@end

NS_ASSUME_NONNULL_END
