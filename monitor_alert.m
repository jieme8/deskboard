#import "monitor_alert.h"

const double DeskAlertSpreadShareLimit = 25.0;   // 榜首不到 25% 就当归因不成立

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

// 这一榜的前 4 名。没有读数的进程不占榜（网络榜尤其明显：没流量就不该挤掉有流量的）。
static NSArray<DeskProc *> *DeskAlertTopForMetric(NSInteger metric, NSArray<DeskProc *> *rows) {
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
        if (top.count >= 4) break;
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
    snap.timestamp = [NSDate date].timeIntervalSince1970;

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

    NSArray<DeskProc *> *top = DeskAlertTopForMetric(metric, rows);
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

#pragma mark - 本地结论（永远给得出）

NSString *DeskAlertLocalHeadline(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    if (snap.spreadOut || snap.topNames.count == 0) {
        return [NSString stringWithFormat:@"%@ 整体偏高，找不出单一来源", snap.metricName ?: @"这个指标"];
    }
    return [NSString stringWithFormat:@"%@ 占了最大头", snap.topNames.firstObject];
}

NSString *DeskAlertLocalPlain(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    NSString *name = snap.metricName ?: @"这个指标";
    if (snap.spreadOut || snap.topNames.count == 0) {
        return [NSString stringWithFormat:
                @"本地规则判断：%@ 到了 %@，但贡献很分散，短时间内看不出是哪个程序造成的。"
                @"先看看是不是有任务在跑，记下时间，回头对得上。", name, snap.valueText ?: @"红线"];
    }
    NSString *top = snap.topNames.firstObject;
    NSString *share = snap.topValues.firstObject ?: @"最大";
    return [NSString stringWithFormat:
            @"本地规则判断：%@ 到了 %@，其中 %@ 占 %@，多半是它在忙。先看它是不是有任务在跑。",
            name, snap.valueText ?: @"红线", top, share];
}

NSArray<NSString *> *DeskAlertLocalAdvice(DeskAlertSnapshot *snap) {
    if (!snap) return @[];
    if (snap.spreadOut || snap.topNames.count == 0) {
        return @[@"先看看是不是有任务在跑", @"记下时间，回头对得上"];
    }
    return @[[NSString stringWithFormat:@"先看 %@ 在忙什么", snap.topNames.firstObject],
             @"几分钟后再看是否回落"];
}

#pragma mark - 边沿检测与冷却

@implementation DeskAlertTracker {
    NSMutableDictionary<NSNumber *, NSNumber *> *_levels;    // 每个指标上一拍的档位
    NSMutableDictionary<NSNumber *, NSNumber *> *_lastFire;   // 每个指标上次触发时刻
    NSMutableDictionary<NSNumber *, NSNumber *> *_firedLevel; // 每个指标上次触发时的档位
    NSMutableDictionary<NSNumber *, NSNumber *> *_snoozeUntil; // 每个指标静默到什么时候
    NSMutableDictionary<NSNumber *, NSNumber *> *_modelAskedAt; // 每个指标上次问模型的时刻
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _levels = [NSMutableDictionary dictionary];
        _lastFire = [NSMutableDictionary dictionary];
        _firedLevel = [NSMutableDictionary dictionary];
        _snoozeUntil = [NSMutableDictionary dictionary];
        _modelAskedAt = [NSMutableDictionary dictionary];
        _cooldown = 600.0;   // 10 分钟
    }
    return self;
}

- (void)reset {
    [_levels removeAllObjects];
    [_lastFire removeAllObjects];
    [_firedLevel removeAllObjects];
    [_snoozeUntil removeAllObjects];
    [_modelAskedAt removeAllObjects];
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

- (BOOL)shouldTriggerMetric:(NSInteger)metric level:(DeskAlertLevel)level now:(NSTimeInterval)now {
    DeskAlertLevel prev = [self levelForMetric:metric];
    // 状态永远先记下来：冷却期内也是。少了这一步，冷却结束后的第一次升高会被当成
    // 「上一次也是高」而永远不再触发。
    _levels[@(metric)] = @(level);

    // 只有档位**升高**的那一拍算事件：
    //   none → high      进黄区，触发
    //   high → critical  进红区，再触发一次（升级）
    //   high → high      还在黄区里晃，不触发（防抖）
    //   critical → high  退回来了，不触发
    //   任何 → none      掉回线下，重新武装（下次进黄区还能触发）
    if (level <= prev) return NO;

    // 静默期（通知里的「1 小时后提醒」）内一律不报。
    if ([self snoozeUntilForMetric:metric] > now) return NO;

    // 冷却挡的是「同一个档位反复报」，不挡升级：
    // 黄区刚报过、十秒后进红区 —— 那是一次更糟的新事，不该被黄区那次压住，
    // 否则红区永远等不到自己的解读。
    NSNumber *fired = _firedLevel[@(metric)];
    DeskAlertLevel lastFired = fired ? (DeskAlertLevel)fired.integerValue : DeskAlertLevelNone;
    if (level > lastFired) {
        _lastFire[@(metric)] = @(now);
        _firedLevel[@(metric)] = @(level);
        return YES;
    }

    NSTimeInterval last = [self lastTriggerAtForMetric:metric];
    if (last > 0 && (now - last) < self.cooldown) return NO;

    _lastFire[@(metric)] = @(now);
    _firedLevel[@(metric)] = @(level);
    return YES;
}

@end
