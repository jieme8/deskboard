#import "monitor_alert.h"
#import "history.h"
#include <math.h>

const double DeskAlertSpreadShareLimit = 25.0;   // 榜首不到 25% 就当归因不成立
const NSTimeInterval DeskAlertSettleSeconds = 20.0;   // 越线要连续撑满 20 秒
const NSTimeInterval DeskAlertWorthSeconds = 300.0;   // 撑满 5 分钟
const NSTimeInterval DeskAlertLongSeconds = 600.0;    // 撑满 10 分钟无论如何都值得看一眼
const double DeskAlertWorthShare = 50.0;              // App 聚合占比 ≥ 50% 才算能归因
const double DeskAlertWorthTimes = 2.0;               // 高于 12h 基线 2 倍才算反常
const double DeskAlertWorseSlope = 5.0;               // 每分钟涨 5 个百分点算「正在变糟」
const double DeskAlertHotTemp = 95.0;                 // 温度 ≥ 95°C 算已经热到影响体验

@implementation DeskAlertSnapshot
@end

NSString *DeskAlertMetricName(NSInteger metric) {
    switch (metric) {
        case DeskMonitorMetricCPU:    return @"CPU 10s";
        case DeskMonitorMetricMemory: return @"内存";
        case DeskMonitorMetricEnergy: return @"能耗";
        case DeskMonitorMetricNetwork: return @"网络";
        case DeskMonitorMetricGPU:    return @"GPU";
        default: return @"指标";
    }
}

// 告警指标 → 历史桶指标。两者枚举顺序一致，但写死映射比靠顺序稳。
static DeskHistMetric DeskAlertHistMetric(NSInteger metric) {
    switch (metric) {
        case DeskMonitorMetricCPU:    return DeskHistCPU;
        case DeskMonitorMetricMemory: return DeskHistMemory;
        case DeskMonitorMetricEnergy: return DeskHistEnergy;
        case DeskMonitorMetricNetwork: return DeskHistNetwork;
        case DeskMonitorMetricGPU:    return DeskHistGPU;
        default: return DeskHistCPU;
    }
}

DeskAlertLevel DeskAlertLevelForFraction(NSInteger metric, double fraction, DeskTotalConfig config) {
    // 哨兵 -1（未知）当没越线：宁可漏报也不要拿假的读数去报警。
    if (fraction < 0) return DeskAlertLevelNone;
    switch (DeskTotalStateForFraction(metric, fraction, config)) {
        case DeskTotalVeryHigh: return DeskAlertLevelCritical;
        case DeskTotalHigh:     return DeskAlertLevelHigh;
        default:                return DeskAlertLevelNone;
    }
}

BOOL DeskAlertIsSpreadOut(double topShare) {
    // 榜首连四分之一都不到 —— 这时候说「是某个程序造成的」就是编的。
    return topShare < DeskAlertSpreadShareLimit;
}


#pragma mark - 取数与快照（口径跟卡面那条总量条同一份）

double DeskAlertFractionForMetric(NSInteger metric, DeskStats *stats,
                                   double energySum, DeskTotalConfig config) {
    if (!stats) return -1.0;
    switch (metric) {
        case DeskMonitorMetricCPU:
            return stats.cpu < 0 ? -1.0 : stats.cpu / 100.0;
        case DeskMonitorMetricMemory:
            return stats.memTotal <= 0 ? -1.0 : stats.memUsed / stats.memTotal;
        case DeskMonitorMetricEnergy:
            return config.refPower <= 0 ? -1.0 : energySum / config.refPower;
        case DeskMonitorMetricGPU:
            return stats.gpu < 0 ? -1.0 : stats.gpu / 100.0;
        default: {
            if (stats.netRecv < 0 || stats.netSend < 0 || config.refBandwidth <= 0) return -1.0;
            return (stats.netRecv + stats.netSend) / config.refBandwidth;
        }
    }
}

// 这一榜的排序键。跟卡面各榜同一把尺（CPU 用每进程、内存用常驻、能耗用瓦数、网络用速率）。
static double DeskAlertKeyForMetric(NSInteger metric, DeskProc *p) {
    switch (metric) {
        case DeskMonitorMetricCPU:    return p.cpu;
        case DeskMonitorMetricMemory: return p.mem;
        case DeskMonitorMetricEnergy: return p.energy;
        case DeskMonitorMetricGPU:    return p.gpu;
        default: return (p.netInRate < 0 || p.netOutRate < 0) ? -1.0 : p.netInRate + p.netOutRate;
    }
}

// 每进程 CPU 是「占一核」的百分点，卡面印的是占整机 —— 换算成同一把尺再给模型。
static double DeskAlertCPUShare(DeskProc *p) {
    NSInteger cores = (NSInteger)[NSProcessInfo.processInfo activeProcessorCount];
    if (cores < 1) cores = 1;
    return p.cpu / (double)cores;
}

static NSString *DeskAlertRateText(double rate) {
    if (rate < 0) return @"—";
    if (rate >= 1e9) return [NSString stringWithFormat:@"%.1fG", rate / 1e9];
    if (rate >= 1e6) return [NSString stringWithFormat:@"%.1fM", rate / 1e6];
    if (rate >= 1e3) return [NSString stringWithFormat:@"%.0fK", rate / 1e3];
    return [NSString stringWithFormat:@"%.0fB", rate];
}

// 这一榜的前 n 名。没有读数的进程不占榜（网络榜尤其明显：没流量就不该挤掉有流量的）。
static NSArray<DeskProc *> *DeskAlertTopNForMetric(NSInteger metric, NSArray<DeskProc *> *rows, NSUInteger n) {
    NSArray<DeskProc *> *sorted = [rows sortedArrayUsingComparator:^NSComparisonResult(DeskProc *a, DeskProc *b) {
        double ka = DeskAlertKeyForMetric(metric, a);
        double kb = DeskAlertKeyForMetric(metric, b);
        if (ka == kb) {
            if (a.pid == b.pid) return NSOrderedSame;
            return a.pid < b.pid ? NSOrderedAscending : NSOrderedDescending;
        }
        return ka > kb ? NSOrderedAscending : NSOrderedDescending;
    }];
    NSMutableArray<DeskProc *> *top = [NSMutableArray array];
    for (DeskProc *p in sorted) {
        if (DeskAlertKeyForMetric(metric, p) <= 0) break;
        [top addObject:p];
        if (top.count >= n) break;
    }
    return top;
}

// 一个进程在该指标总量里占多少百分比。榜首占比太低 → 归因不成立。
static double DeskAlertShareForMetric(NSInteger metric, DeskProc *p, DeskStats *stats, double energyTotal) {
    switch (metric) {
        case DeskMonitorMetricCPU:    return DeskAlertCPUShare(p);
        case DeskMonitorMetricMemory: return stats.memTotal > 0 ? p.mem / stats.memTotal * 100.0 : 0;
        case DeskMonitorMetricEnergy: return energyTotal > 0 ? p.energy / energyTotal * 100.0 : 0;
        case DeskMonitorMetricGPU:    return p.gpu;
        default: {
            double total = stats.netRecv + stats.netSend;
            if (total <= 0) return 0;
            double v = p.netInRate + p.netOutRate;
            return v > 0 ? v / total * 100.0 : 0;
        }
    }
}

static NSString *DeskAlertValueTextForMetric(NSInteger metric, DeskProc *p) {
    switch (metric) {
        case DeskMonitorMetricCPU:    return [NSString stringWithFormat:@"%.1f%%", DeskAlertCPUShare(p)];
        case DeskMonitorMetricMemory: return [NSString stringWithFormat:@"%.1f GiB", p.mem / 1073741824.0];
        case DeskMonitorMetricEnergy: return [NSString stringWithFormat:@"%.1f W", p.energy];
        case DeskMonitorMetricGPU:    return [NSString stringWithFormat:@"%.1f%%", p.gpu];
        default: return [NSString stringWithFormat:@"↓%@ ↑%@",
                         DeskAlertRateText(p.netInRate), DeskAlertRateText(p.netOutRate)];
    }
}

DeskAlertSnapshot *DeskAlertSnapshotMake(NSInteger metric, double fraction,
                                          DeskStats *stats, NSArray<DeskProc *> *rows,
                                          double energySum, DeskTotalConfig config) {
    DeskAlertSnapshot *snap = [[DeskAlertSnapshot alloc] init];
    snap.metric = metric;
    snap.metricName = DeskAlertMetricName(metric);
    snap.fraction = fraction;
    DeskMetricThreshold th = DeskMetricThresholdForMetric(metric, config);
    snap.highThreshold = th.high;
    snap.criticalThreshold = th.crit;
    snap.cpuTemp = stats.cpuTemp;
    snap.thermal = stats.thermal;
    snap.swapUsed = stats.swapUsed;
    snap.timestamp = [NSDate date].timeIntervalSince1970;
    snap.overSeconds = 0;
    snap.trendPerMinute = -1.0;
    snap.baseline = -1.0;
    snap.baselineFraction = -1.0;
    snap.baselineCovered = 0;
    snap.appProcNames = @[];
    snap.appProcValues = @[];

    double energyTotal = 0;
    for (DeskProc *p in rows) if (p.energy > 0) energyTotal += p.energy;

    switch (metric) {
        case DeskMonitorMetricCPU:
            snap.valueText = [NSString stringWithFormat:@"%.0f%%（占整机）", fraction * 100.0];
            snap.valueMain = [NSString stringWithFormat:@"%.0f%%", fraction * 100.0];
            snap.valueDetail = @"占整机";
            break;
        case DeskMonitorMetricMemory:
            snap.valueText = [NSString stringWithFormat:@"%.1f / %.1f GiB（占物理内存 %.0f%%）",
                              stats.memUsed / 1073741824.0, stats.memTotal / 1073741824.0, fraction * 100.0];
            snap.valueMain = [NSString stringWithFormat:@"%.1f / %.1f GiB",
                              stats.memUsed / 1073741824.0, stats.memTotal / 1073741824.0];
            snap.valueDetail = [NSString stringWithFormat:@"占物理内存 %.0f%%", fraction * 100.0];
            break;
        case DeskMonitorMetricEnergy:
            snap.valueText = [NSString stringWithFormat:@"%.1f W（占参考功率 %.0f W 的 %.0f%%）",
                              energySum, config.refPower, fraction * 100.0];
            snap.valueMain = [NSString stringWithFormat:@"%.1f W", energySum];
            snap.valueDetail = [NSString stringWithFormat:@"占参考功率 %.0f W", config.refPower];
            break;
        case DeskMonitorMetricGPU:
            snap.valueText = [NSString stringWithFormat:@"%.0f%%（设备占用）", fraction * 100.0];
            snap.valueMain = [NSString stringWithFormat:@"%.0f%%", fraction * 100.0];
            snap.valueDetail = @"设备占用";
            break;
        default:
            snap.valueText = [NSString stringWithFormat:@"↓%@ ↑%@（占参考带宽 %.0f%%）",
                              DeskAlertRateText(stats.netRecv), DeskAlertRateText(stats.netSend), fraction * 100.0];
            snap.valueMain = [NSString stringWithFormat:@"↓%@ ↑%@",
                              DeskAlertRateText(stats.netRecv), DeskAlertRateText(stats.netSend)];
            snap.valueDetail = [NSString stringWithFormat:@"占参考带宽 %.0f%%", fraction * 100.0];
            break;
    }

    NSArray<DeskProc *> *top = DeskAlertTopNForMetric(metric, rows, 4);
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    double topShare = 0;
    for (NSUInteger i = 0; i < top.count; i++) {
        DeskProc *p = top[i];
        [names addObject:p.name ?: @"?"];
        [values addObject:DeskAlertValueTextForMetric(metric, p)];
        if (i == 0) topShare = DeskAlertShareForMetric(metric, p, stats, energyTotal);
    }
    snap.topNames = names;
    snap.topValues = values;
    snap.topShare = topShare;
    snap.spreadOut = DeskAlertIsSpreadOut(topShare);
    if (snap.spreadOut) {
        snap.note = [NSString stringWithFormat:@"榜首只占全部可读进程的 %.0f%%，贡献很分散。", topShare];
    }
    return snap;
}

#pragma mark - 补齐：持续多久 / 在往哪走 / 12h 基线 / App 归因

// 原始量纲 → 「占分母的百分点」。趋势和基线都按这个换算，才和卡面那条总量条同尺。
static double DeskAlertPointsPerUnit(NSInteger metric, DeskStats *stats, DeskTotalConfig config) {
    switch (metric) {
        case DeskMonitorMetricCPU:
        case DeskMonitorMetricGPU:
            return 1.0;                                   // 历史桶里本来就是百分数
        case DeskMonitorMetricMemory:
            return stats.memTotal > 0 ? 100.0 / stats.memTotal : 0;
        case DeskMonitorMetricEnergy:
            return config.refPower > 0 ? 100.0 / config.refPower : 0;
        default:
            return config.refBandwidth > 0 ? 100.0 / config.refBandwidth : 0;
    }
}

// 12h 基线用原始量纲印出来（跟卡面同一把尺），不换算成百分点 —— 内存印「12.4 GiB」比印「52%」有用。
static NSString *DeskAlertRawText(NSInteger metric, double raw) {
    switch (metric) {
        case DeskMonitorMetricCPU:
        case DeskMonitorMetricGPU:
            return [NSString stringWithFormat:@"%.0f%%", raw];
        case DeskMonitorMetricMemory:
            return [NSString stringWithFormat:@"%.1f GiB", raw / 1073741824.0];
        case DeskMonitorMetricEnergy:
            return [NSString stringWithFormat:@"%.1f W", raw];
        default:
            return [NSString stringWithFormat:@"%@/秒", DeskAlertRateText(raw)];
    }
}

// App 归因：把「Google Chrome」主进程和它那一串 Helper 算成一个 App。
// 只看这一榜的前 12 名 —— 够把主力 Helper 抓进来，又不至于为一榜进程每拍都去取可执行路径。
static void DeskAlertAggregateApp(DeskAlertSnapshot *snap, NSArray<DeskProc *> *rows,
                                  DeskStats *stats, DeskTotalConfig config) {
    double energyTotal = 0;
    for (DeskProc *p in rows) if (p.energy > 0) energyTotal += p.energy;

    NSArray<DeskProc *> *top = DeskAlertTopNForMetric(snap.metric, rows, 12);
    if (top.count == 0) return;

    NSMutableDictionary<NSString *, NSMutableArray *> *byApp = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *pathOf = [NSMutableDictionary dictionary];
    for (DeskProc *p in top) {
        NSString *path = DeskProcExecutablePath(p.pid);
        NSString *key = DeskProcAppKey(p.name, path);
        if (!key.length) continue;
        NSMutableArray *bucket = byApp[key];
        if (!bucket) { bucket = [NSMutableArray array]; byApp[key] = bucket; }
        [bucket addObject:p];
        if (path.length && !pathOf[key]) pathOf[key] = DeskProcAppBundlePath(path) ?: path;
    }

    NSString *bestKey = nil;
    double bestShare = 0;
    for (NSString *key in byApp) {
        double share = 0;
        for (DeskProc *p in byApp[key]) share += DeskAlertShareForMetric(snap.metric, p, stats, energyTotal);
        if (share > bestShare) { bestShare = share; bestKey = key; }
    }
    if (!bestKey) return;

    NSArray<DeskProc *> *members = byApp[bestKey];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    for (DeskProc *p in members) {
        if (names.count >= 4) break;
        [names addObject:p.name ?: @"?"];
        [values addObject:DeskAlertValueTextForMetric(snap.metric, p)];
    }
    snap.appName = bestKey;
    snap.appShare = bestShare;
    snap.appProcCount = members.count;
    snap.appProcNames = names;
    snap.appProcValues = values;
    snap.appPath = pathOf[bestKey];
    snap.appSpreadOut = DeskAlertIsSpreadOut(bestShare);
}

void DeskAlertSnapshotEnrich(DeskAlertSnapshot *snap, DeskStats *stats,
                             NSArray<DeskProc *> *rows,
                             DeskHistory *hist, NSTimeInterval now,
                             double overSeconds, DeskTotalConfig config) {
    if (!snap || !stats) return;
    snap.overSeconds = MAX(0.0, overSeconds);

    // App 归因要每进程的可执行路径（一次系统调用一个），只在告警那一刻跑一次。
    DeskAlertAggregateApp(snap, rows, stats, config);

    if (hist) {
        DeskHistMetric hm = DeskAlertHistMetric(snap.metric);
        double ppu = DeskAlertPointsPerUnit(snap.metric, stats, config);
        double covered = 0;
        double avg = [hist averageForSystemMetric:hm now:now window:kDeskHistoryWindow covered:&covered];
        snap.baselineCovered = covered;
        snap.baseline = covered >= 600.0 ? avg : -1.0;   // 攒不够 10 分钟就别拿它说事
        snap.baselineFraction = covered >= 600.0 ? avg * ppu / 100.0 : -1.0;
        double slope = [hist slopePerSecondForSystemMetric:hm now:now window:300.0];
        snap.trendPerMinute = isnan(slope) ? -1.0 : slope * 60.0 * ppu;
    }
}

#pragma mark - 意义判定

// 长期高位：12 小时平均本身就压在线上 —— 这台机器平时就这样，这次越线不算突发。
static BOOL DeskAlertIsChronic(DeskAlertSnapshot *snap) {
    // 阈值存的是百分比（70 = 70%），baselineFraction 是 0~1 的份额，别拿错单位。
    return snap.baselineFraction > 0 && snap.baselineFraction * 100.0 >= snap.highThreshold;
}

DeskAlertMeaning DeskAlertMeaningFor(DeskAlertSnapshot *snap) {
    if (!snap || snap.fraction < 0) return DeskAlertMeaningNone;
    // 刚越线：尖峰，连 20 秒都没撑住 —— 不提示。
    if (snap.overSeconds < DeskAlertSettleSeconds) return DeskAlertMeaningNone;

    BOOL attributed = snap.appName.length > 0 && !snap.appSpreadOut;
    BOOL critical = snap.fraction * 100.0 >= snap.criticalThreshold;
    BOOL hot = snap.cpuTemp >= DeskAlertHotTemp;
    BOOL throttled = snap.thermal >= NSProcessInfoThermalStateSerious;

    // 正在变糟：还在往上走，而且机器已经真的在受罪（降频或烫手）。
    if (snap.trendPerMinute >= DeskAlertWorseSlope && (hot || throttled)) return DeskAlertMeaningWorse;

    // 长期高位：平时就压在线上，不报警，降级成「可以放着」并把平时的水平写出来。
    if (DeskAlertIsChronic(snap)) return DeskAlertMeaningChill;

    // 值得处理：撑够 5 分钟 + 能归因到一个 App + 远高于平时；
    // 基线攒不够时改用「已到红线」兜底；再不然就是撑满 10 分钟，无论如何都该看一眼。
    BOOL farAboveBaseline = snap.baselineFraction > 0
                          && snap.fraction >= snap.baselineFraction * DeskAlertWorthTimes;
    BOOL strong = attributed && snap.appShare >= DeskAlertWorthShare;
    if (snap.overSeconds >= DeskAlertWorthSeconds && strong && (farAboveBaseline || critical)) {
        return DeskAlertMeaningAct;
    }
    if (snap.overSeconds >= DeskAlertLongSeconds) return DeskAlertMeaningAct;

    return DeskAlertMeaningChill;
}

NSString *DeskAlertMeaningText(DeskAlertMeaning meaning) {
    switch (meaning) {
        case DeskAlertMeaningAct:   return @"值得处理";
        case DeskAlertMeaningWorse: return @"正在变糟";
        case DeskAlertMeaningChill: return @"可以放着";
        default:                    return @"不用管";
    }
}

NSString *DeskAlertMeaningPill(DeskAlertMeaning meaning) {
    switch (meaning) {
        case DeskAlertMeaningAct:   return @"crit";
        case DeskAlertMeaningWorse: return @"warn";
        case DeskAlertMeaningChill: return @"ok";
        default:                    return @"unk";
    }
}

#pragma mark - 本地结论（永远给得出）

static NSString *DeskAlertDurationText(double seconds) {
    if (seconds <= 0) return @"持续时长未知";
    if (seconds < 60) return [NSString stringWithFormat:@"约 %ld 秒", (long)(floor(seconds / 5.0) * 5.0 + 5.0)];
    if (seconds < 3600) return [NSString stringWithFormat:@"%ld 分钟", (long)MAX(1.0, floor(seconds / 60.0))];
    return [NSString stringWithFormat:@"%ld 小时 %ld 分",
            (long)floor(seconds / 3600.0), (long)floor(fmod(seconds, 3600.0) / 60.0)];
}

static NSString *DeskAlertShareText(double share) {
    return [NSString stringWithFormat:@"%.0f%%", share];
}

// 归因那一行的说法：有 App 就点名，分散就老实说归不了因。
static NSString *DeskAlertAttributionText(DeskAlertSnapshot *snap) {
    if (snap.appName.length && !snap.appSpreadOut) {
        if (snap.appProcCount > 1) {
            return [NSString stringWithFormat:@"%@ 占 %@（含 %lu 个进程）",
                    snap.appName, DeskAlertShareText(snap.appShare), (unsigned long)snap.appProcCount];
        }
        return [NSString stringWithFormat:@"%@ 占 %@", snap.appName, DeskAlertShareText(snap.appShare)];
    }
    if (snap.topNames.count) {
        return [NSString stringWithFormat:@"榜首 %@ 只占 %@，贡献分散",
                snap.topNames.firstObject, DeskAlertShareText(snap.topShare)];
    }
    return @"没有哪个进程读得到数";
}

static NSString *DeskAlertTrendText(DeskAlertSnapshot *snap) {
    if (snap.trendPerMinute < 0) return @"近 5 分钟趋势未知（历史不够）";
    double t = snap.trendPerMinute;
    if (fabs(t) < 0.5) return @"近 5 分钟基本持平";
    return [NSString stringWithFormat:@"近 5 分钟每分钟 %@%.1f 个百分点", t > 0 ? @"+" : @"", t];
}

NSString *DeskAlertLocalHeadline(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    NSString *name = snap.metricName ?: @"这个指标";
    DeskAlertMeaning m = DeskAlertMeaningFor(snap);
    BOOL attributed = snap.appName.length > 0 && !snap.appSpreadOut;
    switch (m) {
        case DeskAlertMeaningWorse:
            return attributed ? [NSString stringWithFormat:@"%@ 还在往上走", snap.appName]
                              : [NSString stringWithFormat:@"%@ 整体还在涨", name];
        case DeskAlertMeaningAct:
            return attributed ? [NSString stringWithFormat:@"%@ 一直占着大半", snap.appName]
                              : [NSString stringWithFormat:@"%@ 持续偏高，找不出单一来源", name];
        case DeskAlertMeaningChill:
            if (DeskAlertIsChronic(snap)) {
                return [NSString stringWithFormat:@"%@ 平时就在这个水平", name];
            }
            return attributed ? [NSString stringWithFormat:@"%@ 刚起来，先放着", snap.appName]
                              : [NSString stringWithFormat:@"%@ 短暂越线，先放着", name];
        default:
            return @"";
    }
}

NSString *DeskAlertLocalPlain(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    NSString *dur = DeskAlertDurationText(snap.overSeconds);
    BOOL attributed = snap.appName.length > 0 && !snap.appSpreadOut;
    switch (DeskAlertMeaningFor(snap)) {
        case DeskAlertMeaningWorse:
            if (attributed) {
                return [NSString stringWithFormat:
                        @"已经连续 %@ 超过红线，而且还在涨。%@，是主要来源 —— 趁现在先看它在忙什么。",
                        dur, DeskAlertAttributionText(snap)];
            }
            return [NSString stringWithFormat:
                    @"已经连续 %@ 超过红线，而且还在涨。%@，谁造成的还看不出来。",
                    dur, DeskAlertAttributionText(snap)];
        case DeskAlertMeaningAct:
            if (attributed) {
                return [NSString stringWithFormat:
                        @"已经连续 %@ 超过红线。%@，这台机器现在主要是它在忙。",
                        dur, DeskAlertAttributionText(snap)];
            }
            return [NSString stringWithFormat:
                    @"已经连续 %@ 超过红线。%@，只能打开活动监视器自己排。",
                    dur, DeskAlertAttributionText(snap)];
        case DeskAlertMeaningChill:
            if (DeskAlertIsChronic(snap)) {
                return [NSString stringWithFormat:
                        @"这台机器平时就在 %@ 左右（12 小时平均），这次越线不算突发 —— 除非它比平时还高。",
                        DeskAlertRawText(snap.metric, snap.baseline)];
            }
            return [NSString stringWithFormat:
                    @"越线 %@，%@。这种多半是短任务，先放着，过几分钟再看。",
                    dur, DeskAlertAttributionText(snap)];
        default:
            return [NSString stringWithFormat:@"刚越线 %@，还没撑够时间，先不打扰。", dur];
    }
}

NSArray<NSString *> *DeskAlertLocalAdvice(DeskAlertSnapshot *snap) {
    if (!snap) return @[];
    BOOL attributed = snap.appName.length > 0 && !snap.appSpreadOut;
    switch (DeskAlertMeaningFor(snap)) {
        case DeskAlertMeaningWorse:
            return attributed
                ? @[[NSString stringWithFormat:@"先看 %@ 在忙什么", snap.appName],
                    @"几分钟后再看是否回落",
                    @"记下时间，回头对得上"]
                : @[@"打开活动监视器自己排", @"几分钟后再看是否回落"];
        case DeskAlertMeaningAct:
            return attributed
                ? @[[NSString stringWithFormat:@"打开 %@ 看它在忙什么", snap.appName],
                    @"记下时间，回头对得上"]
                : @[@"打开活动监视器自己排", @"记下时间，回头对得上"];
        case DeskAlertMeaningChill:
            return DeskAlertIsChronic(snap)
                ? @[@"平时就这样，不用管", @"不放心就打开活动监视器"]
                : @[@"先放着，过几分钟再看", @"不放心就打开活动监视器"];
        default:
            return @[@"不用管"];
    }
}

NSArray<NSString *> *DeskAlertWhyLines(DeskAlertSnapshot *snap) {
    if (!snap) return @[];
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    [out addObject:[NSString stringWithFormat:@"持续：越线 %@", DeskAlertDurationText(snap.overSeconds)]];
    [out addObject:[NSString stringWithFormat:@"来源：%@", DeskAlertAttributionText(snap)]];
    NSString *trend = DeskAlertTrendText(snap);
    if (snap.baseline >= 0) {
        trend = [NSString stringWithFormat:@"%@ · 12 小时平均 %@",
                 trend, DeskAlertRawText(snap.metric, snap.baseline)];
    }
    [out addObject:[NSString stringWithFormat:@"走势：%@", trend]];
    return out;
}

NSString *DeskAlertWhoTitle(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    if (snap.appName.length && !snap.appSpreadOut) return snap.appName;
    return @"贡献分散";
}

NSString *DeskAlertWhoDetail(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    if (snap.appName.length && !snap.appSpreadOut) {
        if (snap.appProcCount > 1) {
            return [NSString stringWithFormat:@"%@ · %lu 个进程",
                    DeskAlertShareText(snap.appShare), (unsigned long)snap.appProcCount];
        }
        return DeskAlertShareText(snap.appShare);
    }
    if (snap.topNames.count) {
        return [NSString stringWithFormat:@"榜首只占 %@", DeskAlertShareText(snap.topShare)];
    }
    return @"没有哪个进程读得到数";
}

#pragma mark - 边沿检测与冷却

@implementation DeskAlertTracker {
    NSMutableDictionary<NSNumber *, NSNumber *> *_levels;       // 每个指标上一拍的档位
    NSMutableDictionary<NSNumber *, NSNumber *> *_lastFire;     // 每个指标上次触发时刻
    NSMutableDictionary<NSNumber *, NSNumber *> *_firedLevel;   // 每个指标上次触发时的档位
    NSMutableDictionary<NSNumber *, NSNumber *> *_armed;        // 掉回线下之后重新武装
    NSMutableDictionary<NSNumber *, NSNumber *> *_snoozeUntil;  // 每个指标静默到什么时候
    NSMutableDictionary<NSNumber *, NSNumber *> *_modelAskedAt; // 每个指标上次问模型的时刻
    NSMutableDictionary<NSNumber *, NSNumber *> *_overSince;    // 每个指标这次连续越线的起点
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _levels = [NSMutableDictionary dictionary];
        _lastFire = [NSMutableDictionary dictionary];
        _firedLevel = [NSMutableDictionary dictionary];
        _armed = [NSMutableDictionary dictionary];
        _snoozeUntil = [NSMutableDictionary dictionary];
        _modelAskedAt = [NSMutableDictionary dictionary];
        _overSince = [NSMutableDictionary dictionary];
        _cooldown = 600.0;   // 10 分钟
        _settle = DeskAlertSettleSeconds;
    }
    return self;
}

- (void)reset {
    [_levels removeAllObjects];
    [_lastFire removeAllObjects];
    [_firedLevel removeAllObjects];
    [_armed removeAllObjects];
    [_snoozeUntil removeAllObjects];
    [_modelAskedAt removeAllObjects];
    [_overSince removeAllObjects];
}

- (BOOL)modelRequestAllowedForMetric:(NSInteger)metric now:(NSTimeInterval)now {
    NSTimeInterval last = [_modelAskedAt[@(metric)] doubleValue];
    return !(last > 0 && (now - last) < self.cooldown);
}

- (void)noteModelRequestForMetric:(NSInteger)metric now:(NSTimeInterval)now {
    _modelAskedAt[@(metric)] = @(now);
}

- (void)snoozeMetric:(NSInteger)metric until:(NSTimeInterval)until {
    if (until <= 0) { [_snoozeUntil removeObjectForKey:@(metric)]; return; }
    _snoozeUntil[@(metric)] = @(until);
}

- (NSTimeInterval)snoozeUntilForMetric:(NSInteger)metric {
    NSNumber *v = _snoozeUntil[@(metric)];
    return v ? v.doubleValue : 0;
}

- (DeskAlertLevel)levelForMetric:(NSInteger)metric {
    NSNumber *v = _levels[@(metric)];
    return v ? (DeskAlertLevel)v.integerValue : DeskAlertLevelNone;
}

- (NSTimeInterval)lastTriggerAtForMetric:(NSInteger)metric {
    NSNumber *v = _lastFire[@(metric)];
    return v ? v.doubleValue : 0;
}

- (NSTimeInterval)overSecondsForMetric:(NSInteger)metric now:(NSTimeInterval)now {
    NSNumber *v = _overSince[@(metric)];
    if (!v) return 0;
    return MAX(0.0, now - v.doubleValue);
}

- (BOOL)shouldTriggerMetric:(NSInteger)metric level:(DeskAlertLevel)level now:(NSTimeInterval)now {
    // 状态永远先记下来：冷却期内也是。少了这一步，冷却结束后的第一次升高会被当成
    // 「上一次也是高」而永远不再触发。
    _levels[@(metric)] = @(level);

    if (level == DeskAlertLevelNone) {
        // 掉回线下：重新武装。**不清已报档位** —— 同档重报要过冷却，
        // 清掉的话冷却就形同虚设（一掉一回就能马上再报）。
        [_overSince removeObjectForKey:@(metric)];
        _armed[@(metric)] = @YES;
        return NO;
    }

    NSNumber *since = _overSince[@(metric)];
    if (!since) { since = @(now); _overSince[@(metric)] = since; }
    // 一下尖峰不算告警：越线得连续撑满 settle 秒。
    if (now - since.doubleValue < self.settle) return NO;

    // 静默期（面板里的「忽略此指标」）内一律不报。
    if ([self snoozeUntilForMetric:metric] > now) return NO;

    DeskAlertLevel lastFired = [_firedLevel[@(metric)] integerValue];
    if (level > lastFired) {
        // 升级：黄区刚报过、十秒后进红区 —— 那是一次更糟的新事，不该被黄区那次压住，
        // 否则红区永远等不到自己的解读。
        _armed[@(metric)] = @NO;
        _lastFire[@(metric)] = @(now);
        _firedLevel[@(metric)] = @(level);
        return YES;
    }
    // 同档重报：必须先掉回线下重新武装过，而且过了冷却。
    if (![_armed[@(metric)] boolValue]) return NO;
    NSTimeInterval last = [self lastTriggerAtForMetric:metric];
    if (last > 0 && (now - last) < self.cooldown) return NO;

    _armed[@(metric)] = @NO;
    _lastFire[@(metric)] = @(now);
    _firedLevel[@(metric)] = @(level);
    return YES;
}

@end
