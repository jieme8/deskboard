// 模型分类层：把扫描出来的目录交给模型判档位，并用大白话讲给非技术用户听。
//
// 三条硬规矩（写进 system prompt，违反就算校验不过）：
//   1. 不许出现行话与英文缩写（runtime / cache / dependency 这类等于没说）。
//   2. 顺序固定：这是什么 → 占多大 → 你该怎么办。
//   3. 不许替用户做决定，也不许承诺「删了绝对没事」。
//
// 校验是硬的：返回的 path 必须在送进去的候选集里，level 必须是三档之一，
// plain 必须非空。任何一条不过就整批丢弃、回落本地规则 —— 宁可说不知道，
// 也不能拿模型编出来的路径当指令用。
#import <Foundation/Foundation.h>
#import "disk_rules.h"
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

// 送模型的一条候选。
@interface DeskDiskCandidate : NSObject
@property (nonatomic, copy) NSString *path;     // ~ 化后的路径
@property (nonatomic, copy) NSString *name;     // 末级目录名
@property (nonatomic, assign) double sizeBytes;
@property (nonatomic, assign) NSTimeInterval mtime;
@property (nonatomic, assign) BOOL isDir;
@property (nonatomic, assign) double deltaBytes; // >0 = 最近涨了这么多
+ (instancetype)withPath:(NSString *)path sizeBytes:(double)sizeBytes isDir:(BOOL)isDir;
@end

// —— 纯函数（断言直接喂样本，不联网）——

// 构造发给模型的消息数组。system prompt 在这里，规矩也在这里。
NSArray<NSDictionary *> *DeskDiskAIMessages(NSArray<DeskDiskCandidate *> *candidates);
// 解析 + 硬校验模型返回。返回 nil 表示这批不可用（errOut 带原因）。
// 通过校验的每条都会填好 level / name / plain / tech。
NSArray<DeskDiskVerdict *> *_Nullable DeskDiskAIParseResponse(NSString *text,
                                                              NSArray<DeskDiskCandidate *> *candidates,
                                                              NSString *_Nullable *_Nullable errOut);
// 每批多少条。15 条一批：一条要输出 name+plain+tech，30 条一批的白话输出
// 会把 maxTokens 顶穿 → JSON 被截断 → 整批校验不过 → 全落规则（踩过一次）。
NSUInteger DeskDiskAIBatchSize(void);

// 分类器。
@interface DeskDiskAI : NSObject

- (instancetype)initWithConfig:(nullable DeskModelConfig *)config NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// 判定缓存目录（默认 ~/Library/Application Support/DeskBoard/Disk）。
@property (nonatomic, copy) NSString *cacheDirectory;
// 缓存有效期：同一路径同一体积桶在这个时间内不再问模型。
@property (nonatomic, assign) NSTimeInterval cacheTTL;   // 默认 14 天
// 进度回调（主线程）：done / total 是条目数。
@property (nonatomic, copy, nullable) void (^onProgress)(NSInteger done, NSInteger total);
// 日志回调（主线程）：每批的模型/规则条数与错误原因都往这儿送，接上 App 的日志文件。
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);

// 分类。缓存命中的条目直接给结果，只有需要问模型的才发请求。
// 结束时（主线程）回一条结果数组：每条都有 level / name / plain / tech / source。
- (void)classify:(NSArray<DeskDiskCandidate *> *)candidates
       completion:(void (^)(NSArray<DeskDiskVerdict *> *verdicts, NSError *_Nullable err))completion;

// 增长解说：把「这段时间多出来的是什么」讲成白话。
// items 每项：{ path, delta_gb, files: [文件名…] }（files 可空）。
// 返回 [{ path, plain }]，解析不过就返回空数组（界面退回技术视图）。
- (void)explainGrowth:(NSArray<NSDictionary *> *)items
            completion:(void (^)(NSArray<NSDictionary *> *explains, NSError *_Nullable err))completion;

// 从缓存里取一批候选的判定（不发请求）。启动时用它把上次扫描的结论直接摆回卡面，
// 不用等用户再扫一次。
- (NSArray<DeskDiskVerdict *> *)cachedVerdictsForCandidates:(NSArray<DeskDiskCandidate *> *)candidates;

// 缓存读写（暴露给断言）。
- (nullable DeskDiskVerdict *)cachedVerdictForCandidate:(DeskDiskCandidate *)c;
- (void)storeVerdict:(DeskDiskVerdict *)verdict forCandidate:(DeskDiskCandidate *)c;
- (NSDictionary *)cacheDictionary;
- (BOOL)writeCache:(NSError *_Nullable *_Nullable)err;
- (BOOL)loadCache;

@end

NS_ASSUME_NONNULL_END
