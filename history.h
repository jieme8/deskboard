// 分钟历史桶：每 10 秒一拍，按分钟攒下来落盘；现有指标按 12h 查询，桶保留 24h 供能耗平均使用。
// 为什么要自己攒 —— macOS 没有任何公开 API 能给"过去 12 小时"的任意指标：
// getloadavg 只到 15 分钟，host_cpu_load_info 和网卡计数都是"自开机累计"，
// 开机几天时 since-boot 不等于 12h。
#import <Foundation/Foundation.h>

@class DeskProc;

typedef NS_ENUM(NSInteger, DeskHistMetric) {
    DeskHistCPU = 0,     // %CPU
    DeskHistMemory,      // 常驻字节
    DeskHistEnergy,      // 自算能耗影响（和界面同一套估算）
    DeskHistNetwork,     // 网络收发速率（字节/秒，收+发；v2 起不再是连接数）
    DeskHistGPU,         // GPU 占用 %（AGXDeviceUserClient 累计时间差分）
    DeskHistMetricCount
};

// 查询窗口。改这个值等于改产品口径，界面上"12 小时"那几个字要跟着动。
extern const double kDeskHistoryWindow;
// 桶的保留窗口；比查询窗口长，给 24h 能耗平均留数据，不改变现有 12h 列的口径。
extern const double kDeskHistoryRetention;

@interface DeskHistory : NSObject

- (instancetype)initWithPath:(NSString *)path;

// 读回上次运行攒的桶，剪掉窗口之外的。文件不存在或坏了都算成功（只是没历史），
// 因为"冷启动没数据"是正常状态，界面靠 covered 自己标出来。
- (BOOL)load;

// 落盘。内部限流：每分钟最多写一次，没到点或没脏都直接返回。
// flushIfNeeded 是同步的（校验工具和退出时用，写完才返回）；
// flushInBackground 把序列化和写盘整段交给后台串行队列，主线程只做限流判定 ——
// 每分钟那次全量序列化实测 25~30ms，组件每 10 秒一拍调它，不该把主线程钉在这里。
- (BOOL)flushIfNeeded;
- (void)flushInBackground;

// 推进一拍。dt 是这一拍代表多少秒（用真实时间差，不用写死的 10，定时器会漂）。
// rows 是当前这一拍读到的进程；totals 是五个榜头的系统总量，顺序同 DeskHistMetric。
- (void)noteSampleAt:(NSTimeInterval)now seconds:(double)dt
                rows:(NSArray<DeskProc *> *)rows
              totals:(const double *)totals;

// 某进程在 [now-window, now] 的平均值。coveredOut 给"窗口内真正记录到的秒数"，
// 界面必须拿它判断数据完不完整 —— 没这个口就会把 3 小时的数标成 12 小时平均。
- (double)averageForPid:(pid_t)pid metric:(DeskHistMetric)m
                    now:(NSTimeInterval)now window:(double)window
                covered:(double *)coveredOut;

// 系统总量（榜头那四个读数）的同口径平均
- (double)averageForSystemMetric:(DeskHistMetric)m
                             now:(NSTimeInterval)now window:(double)window
                         covered:(double *)coveredOut;

// 窗口内每分钟的走势：对每个 60 秒桶取该桶的平均值，再做一次最小二乘。
// 返回「每秒变化多少」（原始量纲），桶不够两个就返回 NAN —— 拿不到走势就别硬说。
- (double)slopePerSecondForSystemMetric:(DeskHistMetric)m
                                   now:(NSTimeInterval)now window:(double)window;

// 窗口内的累计量（网络用：字节总量，不是平均速率）。coveredOut 同上。
- (double)totalForPid:(pid_t)pid metric:(DeskHistMetric)m
                  now:(NSTimeInterval)now window:(double)window
              covered:(double *)coveredOut;- (double)totalForSystemMetric:(DeskHistMetric)m
                           now:(NSTimeInterval)now window:(double)window
                       covered:(double *)coveredOut;
// 所有已跟踪进程的窗口累计之和（网络榜头用；不碰网卡计数器，不受回绕污染）
- (double)totalForTrackedPidsMetric:(DeskHistMetric)m
                                now:(NSTimeInterval)now window:(double)window
                            covered:(double *)coveredOut;

// 攒脏了才写。落盘频率是"每分钟一次"而不是"每拍一次"，就是为了别为这点事抢 CPU
- (BOOL)flushIfNeeded;

@property (nonatomic, readonly) double recordedSeconds;   // 目前总共攒到了多少秒
@property (nonatomic, readonly) NSUInteger trackedPids;   // 正在跟踪的进程数
@end
