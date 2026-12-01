// LongCat API 平台：只读汇总有效 Token 资源包，不提供签到或领取。
#import <Foundation/Foundation.h>
#import "credits.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskLongCatPhase) {
    DeskLongCatPhaseUnknown = 0,
    DeskLongCatPhaseReady,
    DeskLongCatPhaseNeedsAuth,
    DeskLongCatPhaseError,
};

@interface DeskLongCatSnapshot : NSObject <NSCopying>
@property (nonatomic, assign) DeskLongCatPhase phase;
@property (nonatomic, assign) BOOL hasSession;
@property (nonatomic, assign) BOOL authorizing;
@property (nonatomic, assign) BOOL refreshing;
@property (nonatomic, assign) double balance;          // 全部有效资源包剩余总量，<0 未知
@property (nonatomic, assign) double currentBalance;   // 当前消耗包剩余，<0 未知
@property (nonatomic, assign) double queuedBalance;    // 待消耗包剩余，<0 未知
@property (nonatomic, assign) NSInteger packCount;
@property (nonatomic, assign) NSTimeInterval nearestExpiryAt;
// 滚动 72h 内到期的 Token 总额（按资源包 remainingToken 聚合）
@property (nonatomic, assign) double expiring3dAmount;             // 0 = 无
@property (nonatomic, assign) NSTimeInterval expiring3dNearestAt;  // 最近一笔，0 = 未知
@property (nonatomic, copy) NSString *expiring3dDetail;            // 逐包明细，空串 = 无
@property (nonatomic, assign) NSTimeInterval lastSyncAt;
@property (nonatomic, assign) BOOL stale;
@property (nonatomic, copy, nullable) NSString *lastError;
- (NSDictionary *)dictionaryRepresentation;
+ (nullable instancetype)snapshotWithDictionary:(NSDictionary *)dictionary;
@end

BOOL DeskLongCatApplySummary(DeskLongCatSnapshot *snapshot, NSDictionary *json,
                             NSTimeInterval now, NSError *_Nullable *_Nullable error);
NSString *DeskLongCatFormatTokens(double value);
BOOL DeskLongCatShouldRefresh(DeskLongCatSnapshot *snapshot, NSTimeInterval now);
NSURLRequest *DeskLongCatSummaryRequest(NSArray<NSHTTPCookie *> *cookies);
BOOL DeskLongCatCookieAllowed(NSHTTPCookie *cookie);
NSData *DeskLongCatArchiveCookies(NSArray<NSHTTPCookie *> *cookies);
NSArray<NSHTTPCookie *> *DeskLongCatRestoreCookies(NSData *data);
BOOL DeskLongCatSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service,
                            NSError *_Nullable *_Nullable error);
NSArray<NSHTTPCookie *> *DeskLongCatLoadCookies(NSString *service);
BOOL DeskLongCatDeleteCookies(NSString *service, NSError *_Nullable *_Nullable error);

typedef NSDictionary *_Nullable (^DeskLongCatRequestBlock)(NSURLRequest *request,
                                                           NSError *_Nullable *_Nullable error);

@interface DeskLongCatCredits : NSObject
- (instancetype)initWithDirectory:(NSString *)directory keychainService:(NSString *)keychainService;
- (instancetype)initWithDirectory:(NSString *)directory
                   keychainService:(NSString *)keychainService
                      requestBlock:(nullable DeskLongCatRequestBlock)requestBlock;
- (instancetype)init;

@property (nonatomic, readonly, copy) NSString *directory;
@property (nonatomic, readonly, strong) DeskLongCatSnapshot *snapshot;
@property (nonatomic, readonly) BOOL hasSession;
@property (nonatomic, copy, nullable) void (^onChange)(DeskLongCatSnapshot *snapshot);
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

- (BOOL)load;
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
