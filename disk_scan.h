// 磁盘扫描：全盘占用统计。零第三方依赖，公开 API + /usr/bin/du。
//
// 为什么用 du 而不是逐文件 stat：一次 `du -x -d 1 -k <卷>` 实测 2 分 04 秒扫完 166 GB，
// 逐文件 stat 走 ObjC 侧是同样量级但慢一个数量级；du 是 C 实现，一次进程调用拿到整棵子树的占用，
// 顺带把「哪些路径没权限」也报在 stderr 里。
//
// 为什么 -x：du 不跨文件系统。挂载在 /Library 下的模拟器 runtime 会被 -x 跳过，
// 所以要单独枚举挂载卷，那些卷正是最典型的「可清理」大头。
#import <Foundation/Foundation.h>
#import "disk_rules.h"

NS_ASSUME_NONNULL_BEGIN

// 一个可扫的卷。
@interface DeskDiskVolume : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, assign) double totalBytes;
@property (nonatomic, assign) double usedBytes;
@property (nonatomic, assign) double freeBytes;
@property (nonatomic, assign) double purgeableBytes;   // importantUsage - available，APFS 可回收空间
@property (nonatomic, assign) BOOL primary;            // 主数据卷（/System/Volumes/Data）
@end

// 一个被统计的目录或文件。
@interface DeskDiskItem : NSObject
@property (nonatomic, copy) NSString *path;    // ~ 化后的显示路径
@property (nonatomic, copy) NSString *name;    // 末级目录名
@property (nonatomic, assign) double sizeBytes;
@property (nonatomic, assign) NSTimeInterval mtime;
@property (nonatomic, assign) BOOL isDir;
@property (nonatomic, copy) NSString *volumePath;
@property (nonatomic, assign) NSInteger depth;  // 0 = 卷下一级，1 = 再下一级
@property (nonatomic, assign) double deltaBytes; // 与基线快照的差（变化检测用）
@end

// 一次扫描的完整结果。
@interface DeskDiskSnapshot : NSObject
@property (nonatomic, assign) NSTimeInterval scannedAt;
@property (nonatomic, copy) NSArray<DeskDiskVolume *> *volumes;
@property (nonatomic, copy) NSArray<DeskDiskItem *> *items;
@property (nonatomic, assign) NSInteger restrictedCount;   // 没权限读不到的路径数
@property (nonatomic, assign) double elapsedSeconds;
@property (nonatomic, assign) BOOL complete;                // 是否跑完（中途取消为 NO）
@end

// —— 纯函数（断言直接喂样本，不碰磁盘）——

// 解析 `du -s -k` 的输出：每行 "1234\t/path" → 体积(KB) + 路径。
// 体积用 KB 计数，乘 1024 得字节。
NSArray<NSDictionary *> *DeskDiskParseDuOutput(NSString *stdout);
// 解析 du 的 stderr，数出「没权限」的路径条数。
// Operation not permitted 与 Permission denied 两种都算（前者是 TCC 挡的）。
NSInteger DeskDiskCountRestricted(NSString *stderr);
// 卷要不要扫：只留主数据卷、/Volumes 下的用户卷、模拟器卷；
// firmlink 重复项、只读系统卷、网络卷一律跳过。
// 挂载的磁盘映像（/Volumes 下、可弹出、只读）跳过：它的内容在映像文件里已经算过一次，
// 再扫一遍就是重复计数。但只读的模拟器 runtime 要留 —— 那 18.8 GB 是真占地方的。
BOOL DeskDiskShouldScanVolume(NSString *path, BOOL isLocal, BOOL isReadOnly, BOOL isEjectable);
// 体积格式化：按 1024 进制，跟 Finder 一致。
NSString *DeskDiskFormatBytes(double bytes);
// 只读主卷容量（不做任何目录统计）：卡面 10 秒刷一次用这个。
// 千万别拿扫描器干这事 —— 那是每 10 秒重扫一遍全盘。
DeskDiskVolume *_Nullable DeskDiskPrimaryVolume(void);

// 体积转 GB（保留两位小数）：给模型输入和界面数字用，别各处自己算。
double DeskDiskGB(double bytes);
// 带符号的增量：+12.4 GB / -3.1 GB。增长视图用这个，方向别让用户自己脑补。
NSString *DeskDiskFormatDelta(double bytes);
// 扫描条目的「有效集」：有下级的父条目被下级顶替，同一块地方只算一次。
// 用于变化检测：直接对全部条目做差集会父子重复（父涨 12 GB、子也涨 12 GB）。
NSArray<DeskDiskItem *> *DeskDiskEffectiveScanItems(NSArray<DeskDiskItem *> *items);

// 差集：两次快照的同名条目相减，按增量绝对值从大到小排。
NSArray<DeskDiskItem *> *DeskDiskDiffItems(NSArray<DeskDiskItem *> *now,
                                           NSArray<DeskDiskItem *> *before);
// 快照存盘 / 读盘（JSON，路径由调用方给）。
NSDictionary *DeskDiskSnapshotToDictionary(DeskDiskSnapshot *snap);
DeskDiskSnapshot *_Nullable DeskDiskSnapshotFromDictionary(NSDictionary *dict);
BOOL DeskDiskWriteSnapshot(DeskDiskSnapshot *snap, NSString *path, NSError **_Nullable err);
DeskDiskSnapshot *_Nullable DeskDiskReadSnapshot(NSString *path);

// 扫描器。
//
// 回调线程约定：三个回调都在**扫描自己的后台队列**上触发，不是主线程。
// 早先版本 dispatch 到主队列，结果 CLI 探针里主线程被 dispatch_semaphore_wait 挡住，
// 回调永远等不到，整次扫描白等 900 秒。调用方自己切主线程更新界面。
@interface DeskDiskScanner : NSObject

// 进度回调：phase 是中文阶段名，done/total 是进度。
@property (nonatomic, copy, nullable) void (^onProgress)(NSString *phase, NSInteger done, NSInteger total);
// 每统计完一条就回调，界面可以一行一行填。
@property (nonatomic, copy, nullable) void (^onItem)(DeskDiskItem *item);
// 扫描结束回调。cancel 掉也会调，snapshot.complete = NO。
@property (nonatomic, copy, nullable) void (^onFinish)(DeskDiskSnapshot *_Nullable snapshot);
// 要下钻的阈值：占卷用量超过这个比例的目录才再往下扫一层。
@property (nonatomic, assign) double drillRatio;   // 默认 0.02
// 最大并发 du 进程数。
@property (nonatomic, assign) NSInteger maxConcurrent;   // 默认 3

- (void)start;
- (void)cancel;
@property (nonatomic, readonly) BOOL running;

// 只扫一个指定的卷（调试与测试用）。传 nil = 按规则枚举所有该扫的卷。
- (void)startWithVolumePaths:(nullable NSArray<NSString *> *)paths;

@end

NS_ASSUME_NONNULL_END
