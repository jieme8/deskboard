// 全软件 Token 用量账本：每次模型调用完成记一条，按北京时间自然日聚合。
// 纯 Foundation，不碰 UI；写入是事件驱动（调用完成时才写），不进任何定时器/帧表。
// 落盘 Usage/usage.json（0600 原子写 + .bak），只存计数不存 Key、不存正文。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 一条调用流水。prompt/completion 为 0 表示厂商没回 usage（老模型/失败响应），
// 仍计一次调用——调用次数是真实发生的，token 只是拿不到。
@interface DeskUsageEvent : NSObject
@property (nonatomic, assign) NSTimeInterval at;        // Unix 秒
@property (nonatomic, copy) NSString *dayKey;           // yyyy-MM-dd（北京时间）
@property (nonatomic, copy) NSString *source;           // 业务来源标签
@property (nonatomic, copy) NSString *model;            // 模型名
@property (nonatomic, copy) NSString *provider;         // 厂商
@property (nonatomic, assign) NSInteger promptTokens;
@property (nonatomic, assign) NSInteger completionTokens;
@property (nonatomic, assign) BOOL ok;                  // 成功 / 失败
@end

// 聚合快照：常驻卡片一屏所需的全部数据。
@interface DeskUsageSnapshot : NSObject
@property (nonatomic, assign) NSInteger totalTokens;    // 累计 token（本次功能启用起）
@property (nonatomic, assign) NSInteger totalCalls;     // 累计调用次数
@property (nonatomic, assign) NSInteger todayTokens;    // 今日 token
@property (nonatomic, assign) NSInteger todayCalls;     // 今日调用次数
// 近 7 天每日 token，索引 0 = 6 天前，索引 6 = 今天；无调用的日期为 0。
@property (nonatomic, copy) NSArray<NSNumber *> *dailyTokens;
@property (nonatomic, copy) NSString *topSourceName;    // 今日来源 TOP1 名称
@property (nonatomic, assign) NSInteger topSourceTokens;// 今日来源 TOP1 token
@property (nonatomic, strong, nullable) DeskUsageEvent *lastEvent; // 最近一次调用（全局）
@end

// 一个来源（或模型）的聚合行：明细浮层的分组表用。
@interface DeskUsageBucket : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) NSInteger tokens;
@property (nonatomic, assign) NSInteger calls;
@end

// 从响应 JSON 提取 usage 的纯函数（OpenAI /chat/completions 与 Anthropic /messages 都认）。
// 返回 nil 表示这一响应没有可用 usage。verify 直接喂样本断言，不联网。
@interface DeskUsageStore : NSObject
- (instancetype)initWithPath:(NSString *)path NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, readonly, copy) NSString *path;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

- (BOOL)load;
- (BOOL)save;

// 记一条。at 传调用完成时刻；dayKey 由纯函数按北京时间算出。
- (void)notePrompt:(NSInteger)prompt completion:(NSInteger)completion
            source:(nullable NSString *)source model:(nullable NSString *)model
          provider:(nullable NSString *)provider ok:(BOOL)ok at:(NSTimeInterval)at;

// 卡面快照。now 传当前时刻，用于算"今日"和近 7 天窗口。
- (DeskUsageSnapshot *)snapshotAt:(NSTimeInterval)now;

// 近 n 天每日 token（按北京时间自然日），返回长度 n，索引 0 = n-1 天前、末位 = 今天。
// 无调用的日期填 0。纯内存聚合，不写盘、不联网。
- (NSArray<NSNumber *> *)dailyTotalsForDays:(NSInteger)n at:(NSTimeInterval)now;

// 保留期：只留最近 7 个北京自然日（今天 + 前 6 天），更早的事件一律丢弃。
// load / notePrompt 内部都会调用；now 传当前时刻。返回本次丢弃条数（0 = 无需裁剪）。
// 公开是给 verify 直接喂跨周样本断言用，不写盘、不联网。
- (NSInteger)pruneOldEventsAt:(NSTimeInterval)now;

// 明细：最近 n 条流水，按时间倒序（最新在前）。
- (NSArray<DeskUsageEvent *> *)recentEvents:(NSInteger)n;
// 今日聚合：bySource / byModel 都按 token 降序；today 参数用 [self.class dayKeyAt:now] 亦可。
- (NSArray<DeskUsageBucket *> *)bucketsForDay:(nullable NSString *)dayKey
                                       bySource:(BOOL)bySource;

// —— 纯函数（verify 直接调）——
+ (nullable NSString *)dayKeyAt:(NSTimeInterval)at;
// usage JSON → prompt/completion。支持 OpenAI {usage:{prompt_tokens,completion_tokens}}
// 和 Anthropic {usage:{input_tokens,output_tokens}}。任一字段缺失按 0 处理。
+ (BOOL)usageFromJSON:(nullable NSData *)data
              prompt:(NSInteger *)prompt completion:(NSInteger *)completion;
@end

NS_ASSUME_NONNULL_END
