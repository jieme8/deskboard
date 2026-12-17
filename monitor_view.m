// 活动监视器组件实现。几何来自 2026-10-22 的第二版设计稿（四榜并列、每榜 4 名）：
// 每行是「进程 / 现在 / 12h」三列，只画一根“现在”进度条；网络第三列是该进程 12h 累计字节。
// 2026-10-29 按用户要求删掉抬头和底部图例，整块只留四榜，卡高 380 → 330（行距一点没动）。
#import "monitor_view.h"
#import "sysmon.h"
#import "desk_art.h"
#import <sys/proc_info.h>

// 卡尾磁盘容量子卡（2026-12-09）：四榜区域一像素不动，卡高只加子卡 + 间隔。
// 子卡 50pt = 榜头行(8+12) + 临界条(18 起,6 高) + 刻线数字(3+8) + 底边距 3；
// 与四榜榜头同构（图标 / 标签 / 读数 / 灯 / 徽章 / 6pt 条 / 刻线数字）。
// 完整 / 竖排间隔 10pt → +60；简略间隔 8pt → +58。
static const CGFloat kDiskStripH = 50.0;
static const CGFloat kDiskStripGap = 10.0;
static const CGFloat kDiskStripGapCompact = 8.0;

const CGFloat kMonitorViewWidth = 560.0;
const CGFloat kMonitorViewHeight = 458.0;   // 398 四榜 + 10 间隔 + 50 磁盘子卡
const CGFloat kMonitorViewCompactWidth = 272.0;
const CGFloat kMonitorViewCompactHeight = 200.0;  // 142 + 8 + 50
// 竖排：四榜 1×4，每榜 1 名（消耗最高）；网络卡额外加高 36pt。含卡尾子卡后 288×530。
// 榜高由卡高反算：四榜 baseH = (470 - 28 - 30 - 36) / 4 = 94，网络榜 94 + 36 = 130。
const CGFloat kMonitorViewVerticalWidth = 288.0;
const CGFloat kMonitorViewVerticalHeight = 530.0;  // 470 + 10 + 50
const CGFloat kMonitorViewVerticalGPUHeight = 634.0; // 574 + 10 + 50
static const CGFloat kVerticalNetworkExtraHeight = 36.0;
const CGFloat kMonitorViewVerticalCompactWidth = 272.0;
const CGFloat kMonitorViewVerticalCompactHeight = 326.0; // 268 + 8 + 50
const NSInteger kMonitorRowsPerQuadrant = 4;

// 上下各留 14pt：原来这 14 是抬头的上边距，现在直接就是四榜的外边距
static const CGFloat kPadX = 16.0, kPadTop = 14.0, kPadBottom = 14.0;
static const CGFloat kQuadGapX = 10.0, kQuadGapY = 10.0;
static const CGFloat kQuadPadX = 10.0, kQuadPadY = 8.0;
static const CGFloat kQuadHeaderH = 50.0;   // 指标抬头 + 总量临界条 + 刻线数字 + 列名
static const CGFloat kRowH = 24.0;
// 只画“现在”这一根；12h 改成右侧文字列（见 kHistW），不再有第二根淡条。
static const CGFloat kBarH = 2.5;
// 卡面内置总量临界条：抬头下 18pt 起一根 6pt 条，刻线上下各出 2.5pt。
static const CGFloat kTotalBarH = 6.0, kTotalBarTop = 18.0;
// 行内三列：名字占剩余宽度，右边两列固定宽；12h 列不画条。
static const CGFloat kNowW = 64.0;
static const CGFloat kHistW = 64.0;
static const CGFloat kColGap = 6.0;
static const CGFloat kGridTop = kPadTop;   // 14：四榜贴卡的上内边距

// 简略模式：和系统状态卡同尺寸；12 外边距 + 8 格间距正好铺成 2×2 的 120×55 格。
static const CGFloat kCompactPad = 12.0, kCompactGap = 8.0;
static const CGFloat kCompactTilePadX = 10.0;
static const CGFloat kCompactBarH = 2.0;
static const CGFloat kCompactBarBottom = 5.0;

// 告警呼吸灯：某张卡的总临界条进了黄区/红区，它榜头的灯就开始呼吸。
// 1.6s 一轮，缓入缓出（相位 0 最暗、0.5 最亮）；一轮切成 32 档 → 约 20fps 刷新，
// 整卡重画只在档位跳了的时候做，平时桌面和没告警时一样安静。
static const double kAlertPeriod = 1.6;
static const NSInteger kAlertSteps = 32;
static const CGFloat kAlertLampSize = 7.0;        // 完整卡的灯
static const CGFloat kAlertLampCompact = 3.5;      // 简略格的灯（骑在徽章左缘，不吃内宽）
// 呼吸会画出象限矩形之外：象限描边外发光 14pt、徽章外光 12pt、灯的扩散环最远 3.6×灯宽。
// 脏矩形与早退判定用同一套外扩 —— 少算一点就会把光晕裁掉、扩散环留拖尾。
static const CGFloat kAlertGlowPad = 20.0;

static NSSize MonCardSize(BOOL compact, BOOL vertical, BOOL gpu) {
    if (vertical) {
        if (compact) return NSMakeSize(kMonitorViewVerticalCompactWidth, kMonitorViewVerticalCompactHeight);
        return NSMakeSize(kMonitorViewVerticalWidth,
                          gpu ? kMonitorViewVerticalGPUHeight : kMonitorViewVerticalHeight);
    }
    return compact ? NSMakeSize(kMonitorViewCompactWidth, kMonitorViewCompactHeight)
                   : NSMakeSize(kMonitorViewWidth, kMonitorViewHeight);
}

// 逻辑核数。CPU 每行原来印的是"占一个核的百分比"，现在整块改成占整机（见 valueTextFor:），
// 这个核数就是两把尺之间的换算系数。
// 定义在文件后半（悬停浮层那边），这里前置声明，好让 historyText 这个只读口能用它
static NSString *MonHistText(NSInteger metric, double avg, double covered, double energyTotal);

static NSInteger MonCoreCount(void) {
    static NSInteger cores;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cores = (NSInteger)[NSProcessInfo.processInfo activeProcessorCount];
        if (cores < 1) cores = 1;
    });
    return cores;
}

// 单核百分点 → 占整机的百分点。
// 用户原话："总的为什么会显示 173%，CPU 总量不是应该 100% 吗"。
// 之前榜头印的是"各核加起来"（12 核满载 1200%），每行印的是"占一个核"，
// 两把尺并排放着，怎么写都看不懂。现在整块统一成"占整机"，满值 100%。
static double MonCpuShare(double singleCorePct) {
    return singleCorePct / (double)MonCoreCount();
}

// 能耗是"占全部进程的比例"，不是自造单位的绝对值（见 valueTextFor:）。分母 <=0 时给 0，
// 不给 NaN —— 榜里印一个 "nan%" 就再没人信这块组件的数了。
static double MonShare(double v, double total) {
    if (total <= 0 || v <= 0) return 0;
    return MAX(0.0, MIN(100.0, v / total * 100.0));
}

// 每进程流量按十进制 K/M/G，和磁盘容量的十进制口径一致。
// 网络榜一行要塞下 ↓ 和 ↑ 两个数，所以不加 "/s"（榜头/悬停里会写清楚）。
static NSString *MonRateText(double bps) {
    if (bps < 0) return @"—";
    double m = bps / 1e6;
    if (m >= 10) return [NSString stringWithFormat:@"%.0fM", m];
    if (m >= 1) return [NSString stringWithFormat:@"%.1fM", m];
    return [NSString stringWithFormat:@"%.0fK", bps / 1e3];
}

// 12h 累计流量按字节；和速率一样用十进制，别在同一个榜单里混两套进制。
static NSString *MonBytesText(double bytes) {
    if (bytes < 0) return @"—";
    if (bytes >= 1e9) return [NSString stringWithFormat:@"%.1fG", bytes / 1e9];
    if (bytes >= 1e6) return [NSString stringWithFormat:@"%.0fM", bytes / 1e6];
    if (bytes >= 1e3) return [NSString stringWithFormat:@"%.0fK", bytes / 1e3];
    return [NSString stringWithFormat:@"%.0fB", bytes];
}

static NSString *MonUsageText(double bytes, BOOL compact) {
    if (bytes < 0) return @"—";
    if (bytes >= 1e9) return [NSString stringWithFormat:compact ? @"%.1fG" : @"%.1fGB", bytes / 1e9];
    if (bytes >= 1e6) return [NSString stringWithFormat:compact ? @"%.0fM" : @"%.0fMB", bytes / 1e6];
    if (bytes >= 1e3) return [NSString stringWithFormat:compact ? @"%.0fK" : @"%.0fKB", bytes / 1e3];
    return [NSString stringWithFormat:@"%.0fB", bytes];
}

#define MC(r, g, b, a) [NSColor colorWithSRGBRed:(r) / 255.0 green:(g) / 255.0 blue:(b) / 255.0 alpha:(a)]

// 悬停浮层自带一块固定深底（MC(4,18,36,.86)），底色不随系统外观翻，
// 所以它的墨色也必须是写死的近白 —— 这里**不该**走组件那套取色口。
static NSColor *MonBubbleInk(void) { return MC(244, 248, 252, 1.0); }

static NSColor *MonMetricColor(NSInteger m) {
    switch (m) {
        case DeskMonitorMetricCPU: return MC(91, 184, 255, 1.0);
        case DeskMonitorMetricMemory: return MC(134, 224, 191, 1.0);
        case DeskMonitorMetricEnergy: return MC(255, 178, 107, 1.0);
        case DeskMonitorMetricGPU: return MC(255, 158, 181, 1.0);
        default: return MC(180, 164, 255, 1.0);
    }
}
static NSString *MonMetricLabel(NSInteger m) {
    switch (m) {
        // 窗口长度写在榜头上：这一榜的 CPU 都是最近 10 秒的窗口（榜头是整机滚动平均，
        // 行内是进程在同一段时间里的 CPU 时间占比）。分母「整机」由右侧读数写明。
        case DeskMonitorMetricCPU: return [NSString stringWithFormat:@"CPU %.0fs", kDeskCPUWindowSeconds];
        // 行内只放得下 G/M，单位进制在这里写全：列里所有内存数都是 1024 制的 GiB/MiB。
        case DeskMonitorMetricMemory: return @"内存 GiB";
        case DeskMonitorMetricEnergy: return @"能耗";
        case DeskMonitorMetricGPU: return @"GPU";
        // 这一榜原来印"连接数"，用户说只看到条数、看不到流量消耗。
        // 现在榜内是每进程收发速率，连接数退到悬停气泡的 pid 行里；榜头给系统总流量。
        default: return @"网络";
    }
}

#pragma mark - 总量临界条配置（纯函数，校验直接断言）

DeskMetricThreshold DeskMetricThresholdForMetric(NSInteger m, DeskTotalConfig c) {
    switch (m) {
        case DeskMonitorMetricCPU: return c.cpu;
        case DeskMonitorMetricMemory: return c.mem;
        case DeskMonitorMetricEnergy: return c.energy;
        case DeskMonitorMetricGPU: return (DeskMetricThreshold){ 70.0, 90.0 };   // GPU 固定，不进菜单
        default: return c.net;
    }
}
DeskTotalConfig DeskTotalConfigDefault(void) {
    DeskTotalConfig c;
    c.cpu = (DeskMetricThreshold){ 70.0, 90.0 };
    c.mem = (DeskMetricThreshold){ 75.0, 90.0 };
    c.energy = (DeskMetricThreshold){ 60.0, 85.0 };
    c.net = (DeskMetricThreshold){ 60.0, 85.0 };
    c.refPower = 30.0;          // 瓦
    c.refBandwidth = 12.5e6;    // 100Mbps = 12.5MB/s（十进制）
    return c;
}
NSString *DeskTotalConfigString(DeskTotalConfig c) {
    return [NSString stringWithFormat:@"%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.6f",
            c.cpu.high, c.cpu.crit, c.mem.high, c.mem.crit,
            c.energy.high, c.energy.crit, c.net.high, c.net.crit,
            c.refPower, c.refBandwidth];
}
// 存档里的一对阈值必须自洽：0 < 过高 < 很高 ≤ 100。
// 存档一旦坏掉（全 0、或过高≥很高），不能照单全收——否则 pct>=0 恒成立，
// 所有卡永远判「很高」，而菜单的「恢复默认」又够不着它（只改当前编辑项）。
// 不合法的项退回默认，好过整块卡在红区。
static BOOL DeskThresholdValid(double high, double crit) {
    return high > 0.0 && crit > high && crit <= 100.0;
}
DeskTotalConfig DeskTotalConfigFromString(NSString *s) {
    DeskTotalConfig c = DeskTotalConfigDefault();
    if (s.length == 0) return c;
    double v[10];
    if (sscanf(s.UTF8String, "%lf,%lf,%lf,%lf,%lf,%lf,%lf,%lf,%lf,%lf",
               &v[0],&v[1],&v[2],&v[3],&v[4],&v[5],&v[6],&v[7],&v[8],&v[9]) != 10) return c;
    if (DeskThresholdValid(v[0], v[1])) { c.cpu.high = v[0]; c.cpu.crit = v[1]; }
    if (DeskThresholdValid(v[2], v[3])) { c.mem.high = v[2]; c.mem.crit = v[3]; }
    if (DeskThresholdValid(v[4], v[5])) { c.energy.high = v[4]; c.energy.crit = v[5]; }
    if (DeskThresholdValid(v[6], v[7])) { c.net.high = v[6]; c.net.crit = v[7]; }
    if (v[8] > 0) c.refPower = v[8];
    if (v[9] > 0) c.refBandwidth = v[9];
    return c;
}
DeskTotalState DeskTotalStateForFraction(NSInteger m, double fraction, DeskTotalConfig c) {
    if (fraction < 0) return DeskTotalUnknown;
    DeskMetricThreshold t = DeskMetricThresholdForMetric(m, c);
    double pct = fraction * 100.0;
    if (pct >= t.crit) return DeskTotalVeryHigh;
    if (pct >= t.high) return DeskTotalHigh;
    return DeskTotalNormal;
}
NSString *DeskTotalStateText(DeskTotalState s) {
    switch (s) {
        case DeskTotalHigh: return @"过高";
        case DeskTotalVeryHigh: return @"很高";
        case DeskTotalUnknown: return @"未知";
        default: return @"正常";
    }
}
NSString *DeskTotalTickText(NSInteger m, double pct, DeskTotalConfig c) {
    if (m == DeskMonitorMetricCPU || m == DeskMonitorMetricMemory || m == DeskMonitorMetricGPU)
        return [NSString stringWithFormat:@"%.0f%%", pct];
    if (m == DeskMonitorMetricEnergy) {
        double w = c.refPower * pct / 100.0;
        return w == floor(w) ? [NSString stringWithFormat:@"%.0fW", w]
                             : [NSString stringWithFormat:@"%.1fW", w];
    }
    double mb = c.refBandwidth * pct / 100.0 / 1e6;
    return [NSString stringWithFormat:@"%.1fM", mb];
}

// Regular 档：卡片面板的次级文字（labelFont）就是 Regular，笔画细、边缘柔
static NSFont *MonReg(CGFloat size) { return [NSFont systemFontOfSize:size weight:NSFontWeightRegular]; }
static NSFont *MonText(CGFloat size) { return [NSFont systemFontOfSize:size weight:NSFontWeightMedium]; }
static NSFont *MonSemibold(CGFloat size) { return [NSFont systemFontOfSize:size weight:NSFontWeightSemibold]; }
// 数字一律等宽，不然每两拍刷新时小数点会左右跳
static NSFont *MonNum(CGFloat size, NSFontWeight w) { return [NSFont monospacedDigitSystemFontOfSize:size weight:w]; }

static void MonStr(NSString *s, NSPoint at, NSFont *f, NSColor *c, BOOL shadow) {
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    a[NSFontAttributeName] = f;
    a[NSForegroundColorAttributeName] = c;
    // 参数照抄卡片面板：黑 0.75、blur 7.0、翻转坐标下 -1 才是往下落
    if (shadow) {
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.75];
        sh.shadowOffset = NSMakeSize(0, -1.0);
        sh.shadowBlurRadius = 7.0;
        a[NSShadowAttributeName] = sh;
    }
    [s drawAtPoint:at withAttributes:a];
}

// 简略模式的字只有 8.5~10.5pt，完整模式那层 7pt 柔影会把字缘吃掉、看起来发虚。
// 小字改用 2pt 紧影：亮壁纸上仍有压边，暗壁纸上不会糊成一团。
static void MonStrCompact(NSString *s, NSPoint at, NSFont *f, NSColor *c, BOOL shadow) {
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    a[NSFontAttributeName] = f;
    a[NSForegroundColorAttributeName] = c;
    if (shadow) {
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.90];
        sh.shadowOffset = NSMakeSize(0, -1.0);
        sh.shadowBlurRadius = 2.0;
        a[NSShadowAttributeName] = sh;
    }
    [s drawAtPoint:at withAttributes:a];
}

// 12h 列不再铺深色小底：用户要的是数字直接落在卡片玻璃上。
// 文字仍是近白 13pt/10.5pt，HUD/Bare 档靠原有的文字阴影保可读性。
// 量宽按「字体名 + 字号 + 文本」缓存：字宽只取决于这三样，告警呼吸期间整榜的字一帧量一遍
// 是白扔的 CoreText 排版。系统字体不同字重的 fontName 不同（.AppleSystemUIFont /
// .AppleSystemUIFontMedium / .SFNS-Semibold…），所以这个键不会把两个字重混成一个。
static CGFloat MonWidth(NSString *s, NSFont *f) {
    static NSCache<NSString *, NSNumber *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSCache new];
        cache.countLimit = 4096;
    });
    NSString *key = [NSString stringWithFormat:@"%@|%.2f|%@", f.fontName, f.pointSize, s];
    NSNumber *hit = [cache objectForKey:key];
    if (hit) return hit.doubleValue;
    CGFloat w = [s sizeWithAttributes:@{NSFontAttributeName: f}].width;
    [cache setObject:@(w) forKey:key];
    return w;
}

// 把当前图形上下文上的阴影收掉（NSShadow 是实例方法，清空要走一个新实例 set 上去）
static void MonClearShadow(void) {
    NSShadow *none = [[NSShadow alloc] init];
    [none set];
}

// 指数缓动：沿用测稳的曲线（不为了复用去改已经测稳的文件）
static double MonEaseStep(double now, double target, double dt, double rate) {
    return now + (target - now) * MIN(1.0, dt * rate);
}
static BOOL MonEaseDone(double x, double target, double eps) { return fabs(x - target) <= eps; }

@interface DeskMonitorView () {
    // 每格 4 行 × 4 榜：存 pid 和"当前画到哪"，值本身从 _rowsByPid 现取
    pid_t _cell[5][4];
    double _cellFrac[5][4];         // 进度条当前长度 0~1
    double _cellTarget[5][4];
    NSArray<DeskProc *> *_all;
    NSRect _hover;                  // 空矩形 = 没悬停
    NSInteger _hoverMetric, _hoverRow;
    BOOL _dragging;
    BOOL _dragLogged;            // 本次拖拽是否已经记过日志
    NSInteger _dragTraceTick;     // 拖动过程的采样计数器：每 8 帧打一条
    NSPoint _dragStartMouse;      // 按下时鼠标的屏幕坐标
    NSRect _frameAtDragStart;     // 按下时窗口的位置
    NSTrackingArea *_track;
    DeskPalette _pal;         // 每次 drawRect 重取，和卡片面板同一个取色口
    NSString *_cellName[5][4];    // 截断在数据变更时算一次，绘制路径只贴字
    double _cellAvg[5][4];          // 12h 平均：同样只在换拍时算一次，绘制路径只读
    double _cellTotal[5][4];        // 网络行专用：该进程 12h 累计字节
    double _cellCov[5][4];          // 这一格里窗口内真正记录到的秒数（数据完不完整靠它）
    // 告警呼吸：_alertPhase 是周期位置 0~1，_alertStep 是已经画过的档位，_alertDirty 表示该重画了
    double _alertPhase;
    NSInteger _alertStep;
    BOOL _alertDirty;
    BOOL _alertWasActive;   // 上一帧有没有卡在告警（用来判断"刚开始"，好把帧表叫回来）
    // 局部重绘：本轮按区域标脏的矩形（不合并成包围盒 —— 象限和卡尾子卡一合并就等于整卡）。
    // drawRect 的早退只认这份清单；清单为空或有人整卡标脏过，就老老实实全画。
    NSMutableArray<NSValue *> *_pendingRegions;
    BOOL _fullRedrawPending;
    // 告警呼吸帧缓存（只在实窗路径用）：同一相位档把「这一轮脏区要画的内容」烘成位图，
    // 后续周期直接 blit，不再每帧重排 CoreText / 重画阴影。数据换拍（setNeedsDisplay:YES）即清空。
    NSMutableDictionary<NSNumber *, NSBitmapImageRep *> *_alertFrames;
    NSString *_alertFrameRegionKey;
    NSRect _alertFrameBBox;
    CGFloat _alertFrameScale;
    NSUInteger _alertFrameBytes;
    BOOL _renderingAlertFrame;
    // 这一拍刚落位的榜（位掩码）：落位那一帧条子也变了，不标脏就会把旧长度留在屏上。
    NSInteger _snappedMask;
    double _topShare;               // 能耗榜前四名占全部进程能耗的比例（0~1），换拍算一次
    double _energyTotal;            // 全部进程能耗分之和 = 上面那个比例的分母，和 _topShare 同一次循环算出来
    double _energyTotal12h;         // 整机 12h 平均瓦 = 「12h 占比」那一列的分母，<=0 = 还没有
    // 卡尾磁盘子卡：同一拍从 DeskStats 注入，视图不自己调 statfs。读写首拍 -1 = 未知。
    double _diskUsedBytes, _diskTotalBytes, _diskReadRate, _diskWriteRate;
    // 调角模式：变形时整张组件先画成正的、烘成位图，再按四角投影
    DeskQuadOffsets _quadOffsets;
    BOOL _editing;
    NSInteger _dragCorner;
    DeskMonitorView *_flatSource;
    NSWindow *_flatHost;
    NSBitmapImageRep *_flatRep;
    BOOL _flatDirty;
}
@end

@implementation DeskMonitorView

- (instancetype)initWithFrame:(NSRect)f { return [self initWithRows:@[]]; }

- (instancetype)initWithRows:(NSArray<DeskProc *> *)rows {
    if ((self = [super initWithFrame:NSMakeRect(0, 0, kMonitorViewWidth, kMonitorViewHeight)])) {
        _totalConfig = DeskTotalConfigDefault();
        _showTotals = YES;
        _showGPU = YES;
        _totalGPU = -1;
        _cpuTemp = -1;
        _gpuCores = 0;
        _gpuMemInUse = -1;
        _gpuMemAlloc = -1;
        _diskUsedBytes = _diskTotalBytes = _diskReadRate = _diskWriteRate = -1;
        _hoverMetric = _hoverRow = -1;
        _quadOffsets = DeskQuadOffsetsZero();
        _dragCorner = -1;
        [self updateRows:rows];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }

// 独立视图（预览/校验）没有窗口替它改尺寸，这里自己缩；
// 应用里窗口由 main.m 重建，contentView 会被窗口撑到正确尺寸。
- (void)setCompact:(BOOL)compact {
    if (compact == _compact) return;
    _compact = compact;
    [self layoutModeChanged];
}

- (void)setVertical:(BOOL)vertical {
    if (vertical == _vertical) return;
    _vertical = vertical;
    [self layoutModeChanged];
}

- (void)setShowGPU:(BOOL)showGPU {
    if (showGPU == _showGPU) return;
    _showGPU = showGPU;
    [self layoutModeChanged];
}

- (BOOL)gpuVisible { return _showGPU && _vertical && !_compact; }

- (NSInteger)rowsPerBoard {
    if (_compact) return 1;
    // 竖排每榜只留消耗最高的 1 名（2026-12-14：原 2 条 → 1 条）。
    // 卡高、榜单矩形、第 1 名的位置全部不动，见 rowRectAtMetric 里的 slotRows。
    return _vertical ? 1 : kMonitorRowsPerQuadrant;
}

- (NSInteger)rowsForMetric:(NSInteger)m {
    (void)m;
    // GPU 榜同样只留第 1 名（原固定 2）。GPU 只在竖排可见，此处随 rowsPerBoard。
    return [self rowsPerBoard];
}

- (NSSize)cardSize {
    return MonCardSize(_compact, _vertical, [self gpuVisible]);
}

// 版面切换的共同路径：简略、竖排都走这里。
// 应用里由 main.m 重建窗口；独立视图（预览/校验）自己缩到新卡片或形变画布。
- (void)layoutModeChanged {
    _flatSource = nil; _flatHost = nil; _flatRep = nil;
    _hoverMetric = _hoverRow = -1;
    _hover = NSZeroRect;
    if (!self.window) {
        NSSize s = self.isWarped
                 ? [DeskMonitorView windowSizeWarped:YES compact:_compact vertical:_vertical
                                                 gpu:[self gpuVisible]]
                 : [self cardSize];
        self.frame = NSMakeRect(0, 0, s.width, s.height);
    }
    [self updateRows:_all];       // 名字截断宽度、简略条份额和可见行数都跟尺寸有关
    if (self.isWarped) [self syncWarp];
    [self setNeedsDisplay:YES];
}

// 桌面层窗口永远不是 key，用 NSTrackingActiveInKeyWindow 的话悬停根本不投递。
// **不要加 NSTrackingEnabledDuringMouseDrag**：那是三块组件里只有监视器带过的一项，
// 它让 tracking area 在"按住拖动"期间继续收 mouseMoved —— 而 mouseMoved: 会去弹悬停浮层
// （另一块窗口 orderFrontRegardless），正好落在鼠标按下的窗口期里。日志侧的对得上：
// 监视器的 mouseDown 到得了（10:55 双击那条），而「收到拖拽事件」整份历史一次都没有。
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:self.bounds
                                          options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited
                                                   | NSTrackingActiveAlways | NSTrackingAssumeInside)
                                            owner:self userInfo:nil];
    [self addTrackingArea:_track];
}

// 要画就顺手把动画表叫回来：空闲时那张表是停着的，没这个钩子悬停/刷新都不会动
- (void)setNeedsDisplay:(BOOL)flag {
    if (flag && _drawSuppressed) return;   // 被盖住时数据照收，只是不把帧表叫起来
    if (flag) {
        _fullRedrawPending = YES;          // 整卡标脏：这一帧 drawRect 不做早退
        [self invalidateAlertFrameCache];  // 数据 / 悬停 / 版式 / 告警态变了：呼吸帧缓存作废
    }
    [super setNeedsDisplay:flag];
    if (flag && self.onNeedFrames) self.onNeedFrames();
}

#pragma mark - 数据

- (void)updateSystemStats:(DeskStats *)stats {
    _totalCPU = stats.cpu;
    _cpuTemp = stats.cpuTemp;
    _totalMemUsed = stats.memUsed;
    _totalMemPhys = stats.memTotal;
    _totalNetRecv = stats.netRecv;
    _totalNetSend = stats.netSend;
    _netInterface = stats.netInterface;
    _netAddress = stats.netAddress;
    _netIsWiFi = stats.netIsWiFi;
    _totalGPU = stats.gpu;
    _gpuName = stats.gpuName;
    _gpuCores = stats.gpuCores;
    _gpuMemInUse = stats.gpuMemInUse;
    _gpuMemAlloc = stats.gpuMemAlloc;
    // 卡尾磁盘子卡：diskFree/diskTotal 是 statfs("/") 的启动卷；读写是两次采样差分，首拍 -1。
    // 和上面四榜同一拍注入，绝不在这里自己采样。
    _diskTotalBytes = stats.diskTotal;
    _diskUsedBytes = stats.diskTotal > 0 && stats.diskFree >= 0 ? (stats.diskTotal - stats.diskFree) : -1;
    _diskReadRate = stats.diskRead;
    _diskWriteRate = stats.diskWrite;
}

- (void)updateRows:(NSArray<DeskProc *> *)rows {
    _all = rows ?: @[];
    NSMutableDictionary<NSNumber *, DeskProc *> *byPid = [NSMutableDictionary dictionary];
    for (DeskProc *p in _all) byPid[@(p.pid)] = p;

    // 五榜各取前 4（GPU 只看前 2）：并列按 pid 稳定排，不然两个 0.0% 的进程会每拍互换位置，肉眼看着就是抖
    BOOL gpu = [self gpuVisible];
    NSInteger metricCount = gpu ? 5 : 4;
    NSArray<DeskProc *> *lists[5] = { @[], @[], @[], @[], @[] };
    lists[DeskMonitorMetricCPU] = [self rank:byPid key:^double(DeskProc *p) { return p.cpu; }];
    lists[DeskMonitorMetricMemory] = [self rank:byPid key:^double(DeskProc *p) { return p.mem; }];
    lists[DeskMonitorMetricEnergy] = [self rank:byPid key:^double(DeskProc *p) { return p.energy; }];
    lists[DeskMonitorMetricNetwork] = [self rank:byPid key:^double(DeskProc *p) {
        if (p.netInRate < 0 || p.netOutRate < 0) return -1.0;
        double total = p.netInRate + p.netOutRate;
        return total > 0 ? total : -1.0;   // 没流量的进程不占网络榜
    }];
    lists[DeskMonitorMetricGPU] = gpu ? [self rank:byPid key:^double(DeskProc *p) {
        return p.gpu;                      // <0 = 首拍/无 client，不参与 GPU 榜
    }] : @[];

    // 前四名占比：换拍算一次。分子直接用已经排好的能耗榜，不再遍历一遍全部进程
    {
        double total = 0, top4 = 0;
        for (DeskProc *p in _all) if (p.energy > 0) total += p.energy;
        for (DeskProc *p in lists[DeskMonitorMetricEnergy]) if (p.energy > 0) top4 += p.energy;
        _topShare = total > 0 ? top4 / total : 0;
        _energyTotal = total;
    }
    // 「12h 占比」的分母必须也是 12h 的量。拿当前这一拍的 _energyTotal 去比 12h 的平均，
    // 分子分母不同源：机器这一拍安静时整列会被 MonShare 悄悄顶到 100%，看着像满载。
    _energyTotal12h = 0;
    if (self.historySystemForMetric) {
        double cov = 0;
        _energyTotal12h = self.historySystemForMetric(DeskHistEnergy, &cov);
        if (cov <= 0) _energyTotal12h = 0;
    }
    // 名字截断要量字宽，每帧 16 行都量一遍就是肉眼可见的开销，所以只在数据变更时算一次
    for (int m = 0; m < metricCount; m++) {
        NSInteger storeRows = (m == DeskMonitorMetricGPU) ? 2 : kMonitorRowsPerQuadrant;
        NSInteger peakRows = (m == DeskMonitorMetricGPU) ? MIN(2, (NSInteger)lists[m].count)
                                                         : (NSInteger)lists[m].count;
        double peak = 1.0;
        for (NSInteger i = 0; i < peakRows; i++) {
            double v = [self valueOf:lists[m][i] metric:m];
            if (v > peak) peak = v;
        }
        for (int i = 0; i < kMonitorRowsPerQuadrant; i++) {
            if (i >= storeRows || i >= (NSInteger)lists[m].count) {
                _cell[m][i] = -1; _cellTarget[m][i] = 0;
                _cellName[m][i] = nil;
                _cellAvg[m][i] = 0; _cellCov[m][i] = 0; _cellTotal[m][i] = 0;
                continue;
            }
            DeskProc *p = lists[m][i];
            _cell[m][i] = p.pid;
            if (_compact) {
                // 先按"值最小会缩到 8.5pt"留宽度，这样绘制时优先缩值、不急着截进程名。
                CGFloat valW = MonWidth([self valueTextFor:p metric:m], MonNum(8.5, NSFontWeightMedium));
                CGFloat contentW = NSWidth([self quadRectForMetric:m]) - 2 * kCompactTilePadX;
                CGFloat nameW = MAX(12.0, contentW - valW - 4.0);
                _cellName[m][i] = [self fitName:p.name width:nameW font:MonText(10.5)];
                _cellTarget[m][i] = [self compactShareForProc:p metric:m];
            } else {
                _cellName[m][i] = [self fitName:p.name width:[self nameWidthForMetric:m]
                                           font:MonReg(10.5)];
                _cellTarget[m][i] = MAX(0.04, MIN(1.0, [self valueOf:p metric:m] / peak));
            }
            // 12h 平均只在换拍问一次；DeskHistMetric 和 DeskMonitorMetric 五个成员顺序一致
            _cellAvg[m][i] = 0; _cellTotal[m][i] = 0; _cellCov[m][i] = 0;
            if (self.historyForPid) {
                double cov = 0;
                _cellAvg[m][i] = self.historyForPid(p.pid, (DeskHistMetric)m, &cov);
                _cellCov[m][i] = cov;
            }
            if (m == DeskMonitorMetricNetwork && self.historyTotalForPid && _cellCov[m][i] > 0) {
                double tcov = 0;
                _cellTotal[m][i] = self.historyTotalForPid(p.pid, &tcov);
                if (tcov <= 0) _cellTotal[m][i] = 0;
            }
        }
    }
    // 数据每 5 秒才换一拍，条子缓动只是好看：从旧值长到新值要整卡重画几十帧，
    // 实测这是 App 常态 CPU 的大头。这里直接落到目标值，一拍只画一帧。
    for (int m = 0; m < metricCount; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++) _cellFrac[m][r] = _cellTarget[m][r];
    if (self.isWarped) {
        // 变形态没有"长过来"这回事：一拍一跳，顺便告诉外层位图过期了
        _flatDirty = YES;
    }
    [self setNeedsDisplay:YES];
}

- (double)valueOf:(DeskProc *)p metric:(NSInteger)m {
    switch (m) {
        case DeskMonitorMetricCPU: return MAX(0, p.cpu);
        case DeskMonitorMetricMemory: return MAX(0, p.mem);
        case DeskMonitorMetricEnergy: return MAX(0, p.energy);
        case DeskMonitorMetricGPU: return p.gpu >= 0 ? MAX(0, p.gpu) : 0;
        default: {
            if (p.netInRate < 0 || p.netOutRate < 0) return 0;
            return MAX(0, p.netInRate + p.netOutRate);
        }
    }
}

// 简略模式只剩一行，完整模式那根"相对本榜前 4 名峰值"的尺会让每根条都顶满。
// 这里改成占榜头分母的份额：CPU 占整机、内存占物理、能耗占全部进程、网络占系统总量。
- (double)compactShareForProc:(DeskProc *)p metric:(NSInteger)m {
    double f = 0;
    switch (m) {
        case DeskMonitorMetricCPU:
            // p.cpu < 0 是首拍哨兵：未知就是 0，不拿负数画条
            if (p.cpu >= 0) f = MonCpuShare(p.cpu) / 100.0;
            break;
        case DeskMonitorMetricMemory:
            if (_totalMemPhys > 0) f = MAX(0.0, p.mem) / _totalMemPhys;
            break;
        case DeskMonitorMetricEnergy:
            if (_energyTotal > 0) f = MAX(0.0, p.energy) / _energyTotal;
            break;
        default: {
            if (_totalNetRecv < 0 || _totalNetSend < 0) break;
            double sys = _totalNetRecv + _totalNetSend;
            if (sys <= 0 || p.netInRate < 0 || p.netOutRate < 0) break;
            f = (p.netInRate + p.netOutRate) / sys;
            break;
        }
    }
    return MAX(0.0, MIN(1.0, f));
}

- (NSArray<DeskProc *> *)rank:(NSDictionary<NSNumber *, DeskProc *> *)byPid
                          key:(double (^)(DeskProc *))key {
    NSMutableArray<DeskProc *> *a = [NSMutableArray array];
    [byPid enumerateKeysAndObjectsUsingBlock:^(NSNumber *k, DeskProc *p, BOOL *stop) {
        if (key(p) >= 0) [a addObject:p];
    }];
    [a sortUsingComparator:^NSComparisonResult(DeskProc *x, DeskProc *y) {
        double kx = key(x), ky = key(y);
        if (kx != ky) return kx > ky ? NSOrderedAscending : NSOrderedDescending;
        return x.pid < y.pid ? NSOrderedAscending : NSOrderedDescending;
    }];
    if ((NSInteger)a.count > kMonitorRowsPerQuadrant)
        return [a subarrayWithRange:NSMakeRange(0, (NSUInteger)kMonitorRowsPerQuadrant)];
    return a;
}

- (CGFloat)nameWidthForMetric:(NSInteger)m {
    if (_compact) {
        CGFloat contentW = NSWidth([self quadRectForMetric:m]) - 2 * kCompactTilePadX;
        return MAX(12.0, contentW - 56.0 - 4.0);
    }
    NSRect q = [self quadRectForMetric:m];
    CGFloat rowW = NSWidth(q) - 2 * kQuadPadX;
    return rowW - kNowW - kHistW - 2 * kColGap;
}

- (NSString *)fitName:(NSString *)full width:(CGFloat)w font:(NSFont *)f {
    NSString *name = full ?: @"";
    while (MonWidth(name, f) > w && name.length > 3)
        name = [[name substringToIndex:(NSInteger)name.length - 2] stringByAppendingString:@"…"];
    return name;
}

- (DeskProc *)procAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return nil;
    pid_t pid = _cell[m][r];
    if (pid <= 0) return nil;
    for (DeskProc *p in _all) if (p.pid == pid) return p;
    return nil;
}

- (pid_t)pidAtMetric:(NSInteger)m row:(NSInteger)r {
    DeskProc *p = [self procAtMetric:m row:r];
    return p ? p.pid : -1;
}

#pragma mark - 几何

// GPU 榜插在 CPU 与内存之间；其余榜按原顺序顺延。
- (NSInteger)boardPositionForMetric:(NSInteger)m {
    if (![self gpuVisible] || m == DeskMonitorMetricGPU) return m == DeskMonitorMetricGPU ? 1 : m;
    return m == DeskMonitorMetricCPU ? 0 : m + 1;
}

// 四榜几何用的「有效卡高」：扣掉卡尾子卡与间隔。这样四榜矩形与加子卡前逐像素一致，
// 卡高增量全部落在底部那一条子卡上——零侵入的分界线就在这里，别把 card.height 直接喂给四榜。
- (CGFloat)quadsAreaHeight {
    NSSize card = [self cardSize];
    return card.height - kDiskStripH - (_compact ? kDiskStripGapCompact : kDiskStripGap);
}

- (NSRect)quadRectForMetric:(NSInteger)m {
    if (m == DeskMonitorMetricGPU && ![self gpuVisible]) return NSZeroRect;
    NSSize card = [self cardSize];
    card.height = [self quadsAreaHeight];
    CGFloat padX = _compact ? kCompactPad : kPadX;
    CGFloat padTop = _compact ? kCompactPad : kGridTop;
    CGFloat padBottom = _compact ? kCompactPad : kPadBottom;
    CGFloat gapX = _compact ? kCompactGap : kQuadGapX;
    CGFloat gapY = _compact ? kCompactGap : kQuadGapY;
    if (_vertical) {
        // 1×4 或五卡 1×5；竖排简略的格子也是这条路径（248×55）。
        NSInteger count = [self gpuVisible] ? 5 : 4;
        NSInteger pos = [self boardPositionForMetric:m];
        CGFloat w = card.width - 2 * padX;
        CGFloat extra = _compact ? 0.0 : kVerticalNetworkExtraHeight;
        CGFloat baseH = (card.height - padTop - padBottom - (count - 1) * gapY - extra) / (CGFloat)count;
        CGFloat h = baseH + (m == DeskMonitorMetricNetwork ? extra : 0.0);
        return NSMakeRect(padX, padTop + pos * (baseH + gapY), w, h);
    }
    int col = (int)m % 2, row = (int)m / 2;
    CGFloat w = (card.width - 2 * padX - gapX) / 2.0;
    CGFloat h = (card.height - padTop - padBottom - gapY) / 2.0;
    return NSMakeRect(padX + col * (w + gapX), padTop + row * (h + gapY), w, h);
}

- (NSRect)tileRectAtMetric:(NSInteger)m in:(NSRect)b {
    NSRect q = [self quadRectForMetric:m];
    NSSize card = [self cardSize];
    return NSOffsetRect(q, NSMinX(b) - (card.width - NSWidth(b)) / 2.0, 0);
}

- (NSRect)rowRectAtMetric:(NSInteger)m row:(NSInteger)r in:(NSRect)b {
    if (_compact) return r == 0 ? [self tileRectAtMetric:m in:b] : NSZeroRect;
    if (m == DeskMonitorMetricGPU && ![self gpuVisible]) return NSZeroRect;
    NSInteger rows = [self rowsForMetric:m];
    if (r < 0 || r >= rows) return NSZeroRect;
    NSRect q = [self quadRectForMetric:m];
    NSSize card = [self cardSize];
    q = NSOffsetRect(q, NSMinX(b) - (card.width - NSWidth(b)) / 2.0, 0);
    // 竖排每榜只画 1 行：槽位按实际行数均分，行在榜内垂直居中。
    // 榜高同步裁掉第 2 行槽位（119→94 / 155→130），所以第 1 行相对榜顶的位置几乎不变
    // （普通榜 +62.25→+62，网络榜 +93.75→+95，偏差 ≤1.25pt，肉眼不可辨）。
    CGFloat slotRows = (CGFloat)rows;
    if (m == DeskMonitorMetricNetwork) {
        CGFloat top = NSMinY(q) + (_vertical ? 92.0 : 90.0);
        CGFloat rowH = _vertical ? 24.0 : 18.0;
        CGFloat area = NSMaxY(q) - top - kQuadPadY;
        CGFloat slot = area / slotRows;
        CGFloat y = top + r * slot + (slot - rowH) * 0.5;
        return NSMakeRect(NSMinX(q) + kQuadPadX, y, NSWidth(q) - 2 * kQuadPadX, rowH);
    }
    CGFloat top = NSMinY(q) + kQuadPadY + kQuadHeaderH + 4.0;
    CGFloat area = NSHeight(q) - 2 * kQuadPadY - kQuadHeaderH - 4.0;
    CGFloat slot = area / slotRows;
    CGFloat y = top + r * slot + (slot - kRowH) * 0.5;
    return NSMakeRect(NSMinX(q) + kQuadPadX, y, NSWidth(q) - 2 * kQuadPadX, kRowH);
}

// 条子只铺“进程 + 现在”两列，右侧 12h 列不画条。
+ (NSRect)barRectInRow:(NSRect)row {
    CGFloat bottom = NSHeight(row) <= 20.5 ? 0.5 : 2.0;
    return NSMakeRect(NSMinX(row), NSMaxY(row) - bottom - kBarH,
                      NSWidth(row) - kHistW - kColGap, kBarH);
}

+ (NSRect)barRectInTile:(NSRect)tile {
    return NSMakeRect(NSMinX(tile) + kCompactTilePadX,
                      NSMaxY(tile) - kCompactBarBottom - kCompactBarH,
                      NSWidth(tile) - 2 * kCompactTilePadX, kCompactBarH);
}

- (NSRect)energyCurrentBarRectInTile:(NSRect)tile {
    if (![self showsEnergyAverageBar]) return [DeskMonitorView barRectInTile:tile];
    return NSMakeRect(NSMinX(tile) + kCompactTilePadX,
                      NSMaxY(tile) - 16.0,
                      NSWidth(tile) - 2 * kCompactTilePadX, kCompactBarH);
}

- (NSRect)energyAverageBarRectInTile:(NSRect)tile {
    return NSMakeRect(NSMinX(tile) + kCompactTilePadX,
                      NSMaxY(tile) - 10.0,
                      NSWidth(tile) - 2 * kCompactTilePadX, kCompactBarH);
}

- (BOOL)showsEnergyAverageBar {
    return _compact && _showTotals;
}

- (double)energyAverageBarFraction {
    if (![self showsEnergyAverageBar] || _energyAverageCovered24h <= 0
        || _energyAverage24h < 0 || _totalConfig.refPower <= 0) return -1;
    return MAX(0.0, MIN(1.0, _energyAverage24h / _totalConfig.refPower));
}

- (void)drawEnergyAverageBarIn:(NSRect)bar {
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar
                                                          xRadius:kCompactBarH / 2 yRadius:kCompactBarH / 2];
    [[DeskCyan() colorWithAlphaComponent:0.14] setFill];
    [track fill];

    DeskMetricThreshold th = [self thresholdForMetric:DeskMonitorMetricEnergy];
    CGFloat highX = NSWidth(bar) * th.high / 100.0;
    CGFloat critX = NSWidth(bar) * th.crit / 100.0;
    NSRect highZone = NSMakeRect(NSMinX(bar) + highX, NSMinY(bar), critX - highX, NSHeight(bar));
    NSRect critZone = NSMakeRect(NSMinX(bar) + critX, NSMinY(bar), NSMaxX(bar) - critX, NSHeight(bar));
    [[_pal.high colorWithAlphaComponent:0.10] setFill];
    NSRectFill(highZone);
    [[_pal.crit colorWithAlphaComponent:0.13] setFill];
    NSRectFill(critZone);

    double frac = [self energyAverageBarFraction];
    if (frac < 0 || frac <= 0) return;
    NSRect fill = NSMakeRect(NSMinX(bar), NSMinY(bar), NSWidth(bar) * frac, NSHeight(bar));
    NSBezierPath *knob = [NSBezierPath bezierPathWithRoundedRect:fill
                                                          xRadius:kCompactBarH / 2 yRadius:kCompactBarH / 2];
    [[MonMetricColor(DeskMonitorMetricEnergy) colorWithAlphaComponent:0.52] setFill];
    [knob fill];
}

- (DeskPalette)paletteSnapshot {
    return DeskPaletteHUD();
}

- (NSInteger)hitTestRowAt:(NSPoint)p in:(NSRect)b metric:(NSInteger *)metricOut {
    if (_compact) {
        // 一格里只有一个进程，整格都是它的悬停/双击区；格只有 120×55，再去切一条细行没必要。
        for (int m = 0; m < 4; m++) {
            if (_cell[m][0] <= 0) continue;
            if (NSPointInRect(p, NSInsetRect([self tileRectAtMetric:m in:b], -2, -1))) {
                if (metricOut) *metricOut = m;
                return 0;
            }
        }
        if (metricOut) *metricOut = -1;
        return -1;
    }
    NSInteger lastM = [self gpuVisible] ? DeskMonitorMetricGPU : DeskMonitorMetricNetwork;
    for (int m = 0; m <= lastM; m++) {
        for (int r = 0; r < [self rowsForMetric:m]; r++) {
            if (_cell[m][r] <= 0) continue;
            if (NSPointInRect(p, NSInsetRect([self rowRectAtMetric:m row:r in:b], -2, -1))) {
                if (metricOut) *metricOut = m;
                return r;
            }
        }
    }
    if (metricOut) *metricOut = -1;
    return -1;
}

- (double)barFractionAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return 0;
    return MAX(0.0, MIN(1.0, _cellFrac[m][r]));
}

- (void)applyPreviewHover:(NSInteger)metric row:(NSInteger)row {
    _hoverMetric = metric; _hoverRow = row;
    _hover = row < 0 ? NSZeroRect : [self rowRectAtMetric:metric row:row in:self.bounds];
    [self setNeedsDisplay:YES];
}

#pragma mark - 告警呼吸灯

// 这张卡现在是不是在告警：它自己的总临界条进了黄区/红区。
// 跟着「显示临界条」开关一起生死：总量条关掉时，灯、描边、图标、黄区光都不出现，
// 不留半截发光让人以为出事了。
- (BOOL)metricAlerting:(NSInteger)m {
    if (!_showTotals) return NO;
    if (m == DeskMonitorMetricGPU && ![self gpuVisible]) return NO;
    DeskTotalState st = [self totalStateForMetric:m];
    return st == DeskTotalHigh || st == DeskTotalVeryHigh;
}

- (BOOL)alertActive {
    for (int m = 0; m <= DeskMonitorMetricNetwork; m++)
        if ([self metricAlerting:m]) return YES;
    if ([self metricAlerting:DeskMonitorMetricGPU]) return YES;
    // 卡尾磁盘子卡告警并入同一相位：不为它新开帧表，needsDisplayNow 仍由 _alertDirty 控 20fps。
    // 它不跟 _showTotals（四榜总量条开关）生死 —— 磁盘子卡的临界条本身就是它存在的一半。
    DeskTotalState ds = [self diskState];
    return ds == DeskTotalHigh || ds == DeskTotalVeryHigh;
}

// 呼吸强度：0 最暗、1 最亮。没有告警时恒为 0 —— 桌面平时和没告警时一样安静。
- (double)alertBreath {
    if (![self alertActive]) return 0.0;
    return 0.5 - 0.5 * cos(2.0 * M_PI * _alertPhase);
}

// 扩散环进度：峰值（相位 0.5）之后才开始扩，1 时收干净。
- (double)alertPingProgress {
    if (![self alertActive]) return 0.0;
    double p = (_alertPhase - 0.5) / 0.5;
    return p < 0 ? 0.0 : (p > 1 ? 1.0 : p);
}

- (void)setAlertPhase:(double)phase {
    _alertPhase = phase - floor(phase);
    _alertStep = (NSInteger)(_alertPhase * kAlertSteps);
    _alertDirty = YES;
}

// 徽章（过高 / 很高 / 正常）的位置。跟 drawStateBadge 的调用处同一套几何 ——
// 点它 = 想看这指标的解读，所以这个矩形同时也是可点区域。
- (NSRect)stateBadgeRectForMetric:(NSInteger)m compact:(BOOL)compact {
    if (!_showTotals) return NSZeroRect;
    CGFloat badgeW = [self stateBadgeWidth:m compact:compact];
    if (badgeW <= 0) return NSZeroRect;
    if (compact) {
        NSRect tile = [self tileRectAtMetric:m in:self.bounds];
        CGFloat right = NSMaxX(tile) - kCompactTilePadX;
        return NSMakeRect(right - badgeW, NSMinY(tile) + 4.0, badgeW, 10.0);
    }
    NSRect q = [self quadRectForMetric:m];
    CGFloat right = NSMaxX(q) - kQuadPadX;
    return NSMakeRect(right - badgeW, NSMinY(q) + kQuadPadY - 1.0, badgeW, 12.0);
}

// 点到的告警指标：徽章或呼吸灯落在点上、而且那一榜**正在告警**才算命中。
- (NSInteger)alertMetricAtPoint:(NSPoint)p {
    NSInteger count = [self gpuVisible] ? 5 : 4;
    for (NSInteger m = 0; m < count; m++) {
        if (![self metricAlerting:m]) continue;
        NSRect badge = [self stateBadgeRectForMetric:m compact:self.compact];
        NSRect lamp = [self alertLampRectForMetric:m compact:self.compact];
        if (NSPointInRect(p, badge) || NSPointInRect(p, lamp)) return m;
    }
    return -1;
}

// 灯的位置：完整卡在徽章左侧 4pt；简略格骑在徽章左缘（不吃内宽）。
- (NSRect)alertLampRectForMetric:(NSInteger)m compact:(BOOL)compact {
    CGFloat badgeW = _showTotals ? [self stateBadgeWidth:m compact:compact] : 0.0;
    CGFloat size = compact ? kAlertLampCompact : kAlertLampSize;
    if (compact) {
        NSRect tile = [self tileRectAtMetric:m in:self.bounds];
        CGFloat right = badgeW > 0 ? (NSMaxX(tile) - kCompactTilePadX - badgeW + 0.5)
                                   : (NSMaxX(tile) - kCompactTilePadX - size);
        return NSMakeRect(right - size, NSMinY(tile) + 4.0 + (10.0 - size) * 0.5, size, size);
    }
    NSRect q = [self quadRectForMetric:m];
    CGFloat right = badgeW > 0 ? (NSMaxX(q) - kQuadPadX - badgeW - 4.0)
                               : (NSMaxX(q) - kQuadPadX - size);
    return NSMakeRect(right - size, NSMinY(q) + kQuadPadY - 1.0 + (12.0 - size) * 0.5, size, size);
}

#pragma mark - 动画

- (void)tick:(double)dt {
    if (self.isWarped) return;   // 变形时整张是位图，逐帧重烘太贵，换拍数据直接跳到位
    BOOL moving = NO;
    for (int m = 0; m < 5; m++) {
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++) {
            if (MonEaseDone(_cellFrac[m][r], _cellTarget[m][r], 0.004)) {
                // 落位那一帧条子也变了（差 0.4% 以内，肉眼是亚像素），不标脏就会把旧长度留在屏上
                if (_cellFrac[m][r] != _cellTarget[m][r]) {
                    _cellFrac[m][r] = _cellTarget[m][r];
                    _snappedMask |= (1 << m);
                }
                continue;
            }
            // 两拍之间只差一两个百分点就不重播动画：榜要"活着"，但没必要为此每两拍全量重画
            _cellFrac[m][r] = MonEaseStep(_cellFrac[m][r], _cellTarget[m][r], dt, 18.0);
            moving = YES;
        }
    }
    // 告警呼吸：只有真有卡在黄/红区才推进相位；档位跳了才标脏（≈20fps，而不是 60fps 重画整卡）
    if ([self alertActive]) {
        _alertPhase += dt / kAlertPeriod;
        if (_alertPhase >= 1.0) _alertPhase -= floor(_alertPhase);
        NSInteger step = (NSInteger)(_alertPhase * kAlertSteps);
        if (step != _alertStep) { _alertStep = step; _alertDirty = YES; }
    } else if (_alertStep != 0) {
        _alertStep = 0; _alertPhase = 0; _alertDirty = YES;   // 告警解除：灯收干净
    }
    // 只在条子真的还在长、或者呼吸灯跳档的时候标脏。悬停本身不产生动画，状态切换那一下已经画过了
    if (moving || _alertDirty || _snappedMask) [self invalidatePendingRedraw];
}

- (BOOL)needsRedraw {
    if (self.isWarped || _drawSuppressed) return NO;
    if ([self alertActive]) return YES;   // 呼吸期间帧表要留着跑
    for (int m = 0; m < 5; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++)
            if (!MonEaseDone(_cellFrac[m][r], _cellTarget[m][r], 0.004)) return YES;
    return NO;
}

// 真正需要 60fps 的只有条子缓动这种短过渡；告警呼吸 1.6s/32 档 ≈20fps，
// 共享帧表降到 20fps 就刚好每拍跳一档，不必为它把主线程钉在 60fps。
- (BOOL)needsHighFrameRate {
    if (self.isWarped || _drawSuppressed) return NO;
    for (int m = 0; m < 5; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++)
            if (!MonEaseDone(_cellFrac[m][r], _cellTarget[m][r], 0.004)) return YES;
    return NO;
}

// 这一帧是否真的有新像素。呼吸灯只在相位跳档时需要重画（≈20fps），
// 剩下的 tick 不该把整卡拖成 60fps 空转。
- (BOOL)needsDisplayNow {
    if (self.isWarped) return NO;
    if (_alertDirty) return YES;
    for (int m = 0; m < 5; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++)
            if (!MonEaseDone(_cellFrac[m][r], _cellTarget[m][r], 0.004)) return YES;
    return NO;
}

// 某一榜"会被呼吸/缓动碰到"的全部像素：象限矩形 + 光晕外扩。
// 脏矩形和 drawRect 的早退判定共用这一把尺，口径不一会把邻榜的光晕裁掉。
- (NSRect)redrawRectForMetric:(NSInteger)m {
    NSRect q = [self tileRectAtMetric:m in:self.bounds];
    if (NSIsEmptyRect(q)) return NSZeroRect;
    return NSInsetRect(q, -kAlertGlowPad, -kAlertGlowPad);
}

- (NSRect)diskStripRedrawRect {
    NSRect s = [self diskStripRectIn:self.bounds];
    if (NSIsEmptyRect(s)) return NSZeroRect;
    return NSInsetRect(s, -kAlertGlowPad, -kAlertGlowPad);
}

// 这一帧真正要重画的区域：只有正在呼吸的告警象限、还在长的条所在的象限、卡尾子卡。
// 整张卡每帧重排一遍 CoreText、每帧把字影和模糊描边重新光栅化 —— 实测主线程 53% 的时间
// 耗在 CA 事务提交上、其中 36% 是阻塞等渲染队列，按面积缩下来这两块一起缩。
// 按区域分开返回，不合并成包围盒：象限 + 卡尾子卡一合并就是整张卡，等于没省。
- (NSArray<NSValue *> *)pendingRedrawRects {
    if (self.isWarped) return @[];
    // 告警刚解除：灯和描边要收干净，可这会儿没有哪一榜在告警，范围算不出来 —— 整卡刷一次（一次性）。
    if (_alertDirty && ![self alertActive]) return @[[NSValue valueWithRect:self.bounds]];
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    for (NSInteger m = DeskMonitorMetricCPU; m <= DeskMonitorMetricGPU; m++) {
        BOOL moving = (_snappedMask & (1 << m)) != 0;
        for (int row = 0; row < kMonitorRowsPerQuadrant; row++) {
            if (!MonEaseDone(_cellFrac[m][row], _cellTarget[m][row], 0.004)) { moving = YES; break; }
        }
        if (!moving && !(_alertDirty && [self metricAlerting:m])) continue;
        NSRect mr = [self redrawRectForMetric:m];
        if (!NSIsEmptyRect(mr)) [out addObject:[NSValue valueWithRect:mr]];
    }
    DeskTotalState ds = [self diskState];
    if (_alertDirty && (ds == DeskTotalHigh || ds == DeskTotalVeryHigh)) {
        NSRect dr = [self diskStripRedrawRect];
        if (!NSIsEmptyRect(dr)) [out addObject:[NSValue valueWithRect:dr]];
    }
    return out;
}

// 标脏走这里而不是 setNeedsDisplay:YES：只刷真正变了的那几块，
// drawSuppressed（被盖住不叫醒帧表）和 onNeedFrames 的约束照旧。
- (void)invalidatePendingRedraw {
    if (_drawSuppressed) return;
    NSArray<NSValue *> *regions = [self pendingRedrawRects];
    if (regions.count == 0) return;
    if (!_pendingRegions) _pendingRegions = [NSMutableArray array];
    for (NSValue *rv in regions) {
        // 两次显示之间可能喂了好几拍：同一个区域只记一次，标脏也只标一次
        if ([_pendingRegions containsObject:rv]) continue;
        [self setNeedsDisplayInRect:rv.rectValue];
        [_pendingRegions addObject:rv];
    }
    if (self.onNeedFrames) self.onNeedFrames();
}

// 早退只认本轮标脏的区域清单。清单为空（AppKit 自己因为别的理由重画）或整卡标脏过 → 全画。
- (BOOL)shouldDrawRect:(NSRect)r {
    if (_fullRedrawPending || _pendingRegions.count == 0) return YES;
    for (NSValue *rv in _pendingRegions)
        if (NSIntersectsRect(rv.rectValue, r)) return YES;
    return NO;
}

// 校验口：条子缓动这条路现在走不到（updateRows: 直接落位，一拍只画一帧），
// 但脏矩形得能算对它 —— 哪天把缓动放回来，条子不重画就是肉眼可见的 bug。
- (void)setCellFractionForVerify:(double)frac metric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return;
    _cellFrac[m][r] = frac;
}

- (BOOL)isDragging { return _dragging; }

- (void)invalidateAlertFrameCache {
    _alertFrames = nil;
    _alertFrameRegionKey = nil;
    _alertFrameBytes = 0;
}

// 当前这一轮脏区是否适合走「呼吸帧缓存」：实窗、非变形态、只做局部告警重绘。
// 预览 / 校验 / 独立视图（没有 window）保持逐像素直绘，原有断言口径完全不动。
- (BOOL)wantsAlertFrameCache {
    if (_renderingAlertFrame || self.isWarped) return NO;
    if (!self.window) return NO;
    if (_fullRedrawPending) return NO;
    if (_pendingRegions.count == 0) return NO;
    if (![self alertActive]) return NO;
    return YES;
}

- (NSString *)alertFrameRegionKey {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSValue *rv in _pendingRegions) [parts addObject:NSStringFromRect(rv.rectValue)];
    [parts sortUsingSelector:@selector(compare:)];
    NSRect b = self.bounds;
    return [NSString stringWithFormat:@"%@|%@", NSStringFromRect(b), [parts componentsJoinedByString:@";"]];
}

// 取当前相位档的预渲染帧；缓存没有就现场烘一帧（用当前脏区、当前 CTM 比例与配色）。
- (NSBitmapImageRep *)alertFrameRepForCurrentPhase {
    NSRect bbox = NSZeroRect;
    for (NSValue *rv in _pendingRegions) {
        NSRect r = rv.rectValue;
        bbox = NSIsEmptyRect(bbox) ? r : NSUnionRect(bbox, r);
    }
    if (NSIsEmptyRect(bbox) || NSWidth(bbox) < 1 || NSHeight(bbox) < 1) return nil;

    CGFloat scale = 1.0;
    if (self.window) scale = MAX(1.0, round(self.window.backingScaleFactor));
    NSString *key = [self alertFrameRegionKey];
    if (!_alertFrames || ![key isEqualToString:_alertFrameRegionKey ?: @""] ||
        !NSEqualRects(bbox, _alertFrameBBox) || fabs(_alertFrameScale - scale) > 1e-3) {
        [self invalidateAlertFrameCache];
        _alertFrameRegionKey = [key copy];
        _alertFrameBBox = bbox;
        _alertFrameScale = scale;
    }
    // 单帧像素预算：最多 32 档 × 48MB 上限；超了就不缓存（宁可贵一点，不把内存撑爆）
    NSInteger pw = (NSInteger)ceil(NSWidth(bbox) * scale);
    NSInteger ph = (NSInteger)ceil(NSHeight(bbox) * scale);
    if (pw < 1 || ph < 1) return nil;
    NSUInteger perFrame = (NSUInteger)pw * (NSUInteger)ph * 4u;
    if (!_alertFrames && perFrame * (NSUInteger)kAlertSteps > 48u * 1024u * 1024u) return nil;

    NSInteger step = (NSInteger)(_alertPhase * kAlertSteps);
    if (step < 0) step = 0;
    if (step >= kAlertSteps) step = kAlertSteps - 1;
    NSBitmapImageRep *cached = _alertFrames[@(step)];
    if (cached) return cached;

    // 用 AppKit 自己的 cacheDisplay 烘帧：和实窗同一条翻转上下文 / 字影 / 抗锯齿路径，
    // 贴回去逐像素一致；手搓 CGBitmapContext 会因 isFlipped 不同把字影画偏。
    double savedPhase = _alertPhase;
    _alertPhase = (double)step / (double)kAlertSteps;
    _renderingAlertFrame = YES;
    NSBitmapImageRep *rep = [self bitmapImageRepForCachingDisplayInRect:bbox];
    if (rep) [self cacheDisplayInRect:bbox toBitmapImageRep:rep];
    _renderingAlertFrame = NO;
    _alertPhase = savedPhase;
    if (!rep) return nil;
    perFrame = (NSUInteger)rep.bytesPerRow * (NSUInteger)rep.pixelsHigh;

    if (!_alertFrames) _alertFrames = [NSMutableDictionary dictionary];
    _alertFrames[@(step)] = rep;
    _alertFrameBytes += perFrame;
    return rep;
}

- (void)drawAlertFrameRep:(NSBitmapImageRep *)rep {
    CGImageRef img = rep.CGImage;
    if (!img) return;
    NSGraphicsContext *gctx = [NSGraphicsContext currentContext];
    if (!gctx) return;
    CGContextRef cg = gctx.CGContext;
    NSRect bbox = _alertFrameBBox;
    CGContextSaveGState(cg);
    // 缓存位图和视图同比例烘的；在翻转坐标系里再翻一次图，1:1 像素贴回，不重采样
    CGContextTranslateCTM(cg, NSMinX(bbox), NSMinY(bbox));
    CGContextTranslateCTM(cg, 0, NSHeight(bbox));
    CGContextScaleCTM(cg, 1.0, -1.0);
    CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
    CGContextSetBlendMode(cg, kCGBlendModeCopy);
    CGContextDrawImage(cg, CGRectMake(0, 0, NSWidth(bbox), NSHeight(bbox)), img);
    CGContextRestoreGState(cg);
}

- (void)drawContentInRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    _pal = DeskPaletteHUD();
    // 无边玻璃不垫底板：背后完全透出壁纸，只留文字和文字投影。
    // 亮壁纸上要看得清，靠的是字上的投影和内层格的墨底，不是往字底下垫暗区。
    BOOL textShadow = YES;
    CGFloat plateR = 14.0;
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b xRadius:plateR yRadius:plateR];
    [NSGraphicsContext saveGraphicsState];
    [clip addClip];
    // 局部重绘只画本轮标脏区域碰得到的那几榜：AppKit 会把 drawRect 的输出裁到脏区，
    // 但排版和阴影的代价是按调用次数算的，不早退就等于白刷整张卡。
    // 早退用带外扩的矩形判 —— 邻榜的光晕会画进这一榜的地盘，判窄了就漏画。
    if (_compact) {
        for (int m = 0; m < 4; m++) {
            if (![self shouldDrawRect:[self redrawRectForMetric:m]]) continue;
            [self drawCompactTile:m in:b textShadow:textShadow];
        }
    } else {
        int order[5] = { 0, 1, 2, 3, 4 };
        NSInteger count = 4;
        if ([self gpuVisible]) {
            order[0] = DeskMonitorMetricCPU; order[1] = DeskMonitorMetricGPU;
            order[2] = DeskMonitorMetricMemory; order[3] = DeskMonitorMetricEnergy;
            order[4] = DeskMonitorMetricNetwork; count = 5;
        }
        for (NSInteger i = 0; i < count; i++) {
            if (![self shouldDrawRect:[self redrawRectForMetric:order[i]]]) continue;
            [self drawQuadrant:order[i] in:b textShadow:textShadow];
        }
    }
    if ([self shouldDrawRect:[self diskStripRedrawRect]])
        [self drawDiskStripIn:b textShadow:textShadow];   // 卡尾磁盘容量子卡（clip 内，不越圆角）
    [NSGraphicsContext restoreGraphicsState];
    (void)dirtyRect;
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    _pal = DeskPaletteHUD();
    if (self.isWarped) {
        // 正视图画不出透视：烘一张正的再投影。这条路上文字是位图，清晰度让给形状自由。
        if (!_flatRep || _flatDirty) [self refreshFlat];
        NSImage *warped = DeskQuadRender(_flatRep, b.size, self.currentQuad);
        [warped drawInRect:b fromRect:NSZeroRect
                operation:NSCompositingOperationSourceOver fraction:1.0];
        if (_editing) [self drawHandles];
        // 变形前攒下的脏区域不能带进正视图：留着会让变回正视图后的第一帧漏画
        [_pendingRegions removeAllObjects];
        _fullRedrawPending = NO;
        _snappedMask = 0;
        return;
    }
    BOOL alertNow = [self alertActive];
    BOOL drewCached = NO;
    if ([self wantsAlertFrameCache]) {
        NSBitmapImageRep *rep = [self alertFrameRepForCurrentPhase];
        if (rep) {
            [self drawAlertFrameRep:rep];
            drewCached = YES;
        }
    }
    if (!drewCached) [self drawContentInRect:dirtyRect];

    // 告警刚开始的那一刻把帧表叫回来：呼吸要一直跑下去。
    // 没有告警时这里不请求帧，桌面和平时一样安静。
    if (alertNow && !_alertWasActive) {
        _alertWasActive = YES;
        if (self.onNeedFrames) self.onNeedFrames();
    } else if (!alertNow) {
        _alertWasActive = NO;
    }
    _alertDirty = NO;
    // 这一帧画完了：区域清单清空。AppKit 要是为同一个显示周期再叫一次 drawRect，
    // 清单已空 → shouldDrawRect: 一律返回 YES → 全画（正确，只是多花一次）。
    [_pendingRegions removeAllObjects];
    _fullRedrawPending = NO;
    _snappedMask = 0;
}

#pragma mark - 卡尾磁盘容量子卡

// 子卡矩形（视图坐标，flipped 上原点）：贴在四榜下方的增量区，横向与四榜同一内边距。
- (NSRect)diskStripRectIn:(NSRect)b {
    NSSize card = [self cardSize];
    CGFloat padX = _compact ? kCompactPad : kPadX;
    CGFloat padBottom = _compact ? kCompactPad : kPadBottom;
    CGFloat x = NSMinX(b) + padX + (NSWidth(b) - card.width) / 2.0;  // 形变/独立视图的居中偏移
    return NSMakeRect(x, NSMaxY(b) - padBottom - kDiskStripH,
                      card.width - 2 * padX, kDiskStripH);
}

// 占比：<0 = 未知（首拍/无总量）。纯函数，校验可直接喂已知占比断言三态。
- (double)diskUsedFraction {
    if (_diskUsedBytes < 0 || _diskTotalBytes <= 0) return -1;
    return MIN(1.0, MAX(0.0, _diskUsedBytes / _diskTotalBytes));
}

// 文本口：绘制与校验共用一份，避免两边各拼一遍导致"卡面一个数、断言另一个数"。
- (NSString *)diskTextForVerify {
    return [NSString stringWithFormat:@"%@ / %@",
            MonUsageText(_diskUsedBytes, _compact), MonUsageText(_diskTotalBytes, _compact)];
}
- (NSString *)diskRateTextForVerify {
    return [NSString stringWithFormat:@"↓%@ ↑%@",
            MonRateText(_diskReadRate), MonRateText(_diskWriteRate)];
}
- (NSRect)diskStripRectForVerify { return [self diskStripRectIn:self.bounds]; }
- (double)diskUsedFractionForVerify { return [self diskUsedFraction]; }
- (DeskTotalState)diskStateForVerify { return [self diskState]; }

- (DeskTotalState)diskState {
    double f = [self diskUsedFraction];
    if (f < 0) return DeskTotalUnknown;
    if (f > 0.95) return DeskTotalVeryHigh;
    if (f > 0.80) return DeskTotalHigh;
    return DeskTotalNormal;
}

// 磁盘图标：盘体外框 + 内芯 + 指示点，和四榜图标同一线宽与配色约定。
- (void)drawDiskIconIn:(NSRect)r {
    DeskTotalState st = [self diskState];
    if (st == DeskTotalHigh || st == DeskTotalVeryHigh) {   // 告警时图标跟着亮，同相位
        NSColor *ac = (st == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [ac colorWithAlphaComponent:0.25 + 0.50 * [self alertBreath]];
        sh.shadowBlurRadius = 6.0;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
    }
    [_pal.disk setStroke];
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 1.5)
                                                        xRadius:2 yRadius:2];
    body.lineWidth = 1.3;
    [body stroke];
    MonClearShadow();
    [[_pal.disk colorWithAlphaComponent:0.40] setFill];
    [NSBezierPath fillRect:NSMakeRect(NSMinX(r) + 1.6, NSMinY(r) + 3.2, NSWidth(r) * 0.46, 3.2)];
    [[NSColor colorWithWhite:1 alpha:0.92] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(r) - 2.6, NSMidY(r) - 0.8, 1.6, 1.6)] fill];
}

// 子卡本体：版式与四榜榜头同构 —— 图标 + 标签 + 卷名 | 读数 + 灯 + 徽章 → 6pt 临界条 → 刻线数字。
// 所有 x/y 偏移都取四榜同一套常量（kQuadPadX / kQuadPadY / kTotalBarTop），不再自己另立一套。
- (void)drawDiskStripIn:(NSRect)b textShadow:(BOOL)shadow {
    NSRect s = [self diskStripRectIn:b];
    if (NSIsEmptyRect(s)) return;
    DeskDrawInkPlate(s, 9.0, 0.56, 0.14);
    DeskTotalState st = [self diskState];
    BOOL hot = (st == DeskTotalHigh || st == DeskTotalVeryHigh);
    NSColor *line = st == DeskTotalVeryHigh ? _pal.crit : st == DeskTotalHigh ? _pal.high
                  : st == DeskTotalUnknown ? _pal.unknown : _pal.disk;
    if (hot) {   // 告警时整块描边跟着呼吸，和四榜同一相位
        double ab = [self alertBreath];
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [line colorWithAlphaComponent:0.34 * ab];
        sh.shadowBlurRadius = 14.0;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
        [[line colorWithAlphaComponent:0.28 + 0.67 * ab] setStroke];
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:s xRadius:9 yRadius:9];
        bg.lineWidth = 1.0;
        [bg stroke];
        MonClearShadow();
    }

    // 榜头行：图标 → 标签 → 卷名，右侧读数 + 灯 + 徽章（与 drawQuadrant 同构）。
    CGFloat padX = _compact ? kCompactTilePadX : kQuadPadX;
    CGFloat headY = NSMinY(s) + (_compact ? 5.0 : kQuadPadY);
    [self drawDiskIconIn:NSMakeRect(NSMinX(s) + padX, headY + 2.0, 11.0, 11.0)];

    CGFloat badgeW = [self diskBadgeWidth];
    CGFloat aggRight = NSMaxX(s) - padX - (badgeW > 0 ? badgeW + 15.0 : 0.0);
    NSString *pct = [self diskUsedFraction] < 0 ? @"—"
                  : [NSString stringWithFormat:@"%.0f%%", [self diskUsedFraction] * 100];
    NSFont *af = MonNum(_compact ? 9.5 : 10.0, NSFontWeightMedium);
    CGFloat aggX = aggRight - MonWidth(pct, af);

    NSFont *lf = MonSemibold(_compact ? 9.0 : 11.0);
    CGFloat labelX = NSMinX(s) + padX + 16.0;
    MonStr(@"磁盘", NSMakePoint(labelX, headY), lf, DeskPaper(), shadow);
    // 卷名跟标签后面，字号与 GPU 型号一致；窄卡（简略/竖排简略）放不下就省掉。
    if (!_compact) {
        CGFloat subLimit = aggX - 6.0 - MonWidth([self diskRateTextForVerify], MonNum(9.0, NSFontWeightMedium)) - 6.0;
        NSString *vol = @"Macintosh HD";
        CGFloat subX = labelX + MonWidth(@"磁盘", lf) + 6.0;
        if (subX + MonWidth(vol, MonReg(8.5)) <= subLimit) {
            MonStr(vol, NSMakePoint(subX, headY + 1.0), MonReg(8.5),
                   [DeskMuted() colorWithAlphaComponent:0.86], shadow);
        }
    }
    // 读写速率：放在卷名右侧、读数左侧（对应 CPU 榜温度的位置），哨兵印「—」。
    NSFont *rf = MonNum(_compact ? 8.5 : 9.0, NSFontWeightMedium);
    NSString *rate = [self diskRateTextForVerify];
    MonStr(rate, NSMakePoint(aggX - 6.0 - MonWidth(rate, rf), headY + 1.0), rf,
           [DeskPaper() colorWithAlphaComponent:0.86], shadow);
    MonStr(pct, NSMakePoint(aggX, headY - 1.0), af, line, shadow);
    [self drawDiskBadgeAtRight:NSMaxX(s) - padX y:headY - 1.0 shadow:shadow];
    if (badgeW > 0) [self drawDiskLampIn:[self diskLampRectForBadgeW:badgeW padX:padX headY:headY]];

    // 临界条：6pt 高、抬头下 18pt 起，与四榜 totalBarRectInQuad: 同一套几何。
    NSRect bar = NSMakeRect(NSMinX(s) + padX, headY + kTotalBarTop,
                            NSWidth(s) - 2 * padX, kTotalBarH);
    [self drawDiskBarIn:bar textShadow:shadow];
}

// 徽章宽度：与四榜 stateBadgeWidth: 同算法，只把状态源换成磁盘。
- (CGFloat)diskBadgeWidth {
    NSString *txt = DeskTotalStateText([self diskState]);
    NSFont *bf = MonSemibold(_compact ? 7.0 : 8.0);
    return MonWidth(txt, bf) + (_compact ? 6.0 : 10.0);
}

// 状态徽章：与 drawStateBadge:atRight:y:compact:shadow: 同一套画法（呼吸反色 / 峰值外光）。
- (void)drawDiskBadgeAtRight:(CGFloat)right y:(CGFloat)y shadow:(BOOL)shadow {
    DeskTotalState st = [self diskState];
    NSString *txt = DeskTotalStateText(st);
    NSFont *bf = MonSemibold(_compact ? 7.0 : 8.0);
    CGFloat tw = MonWidth(txt, bf);
    CGFloat pw = tw + (_compact ? 6.0 : 10.0);
    CGFloat ph = _compact ? 10.0 : 12.0;
    NSRect r = NSMakeRect(right - pw, y, pw, ph);
    NSColor *col = st == DeskTotalHigh ? _pal.high : st == DeskTotalVeryHigh ? _pal.crit
                 : st == DeskTotalUnknown ? _pal.unknown : _pal.accent;
    BOOL alerting = (st == DeskTotalHigh || st == DeskTotalVeryHigh);
    double b = alerting ? [self alertBreath] : 0.0;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3];
    [[col colorWithAlphaComponent:(alerting ? 0.14 + 0.80 * b : 0.14)] setFill]; [bg fill];
    if (alerting && b > 0.02) {
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [col colorWithAlphaComponent:0.45 * b];
        sh.shadowBlurRadius = 12.0 * b;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
        [bg fill];
        MonClearShadow();
    }
    bg.lineWidth = 0.5;
    [[col colorWithAlphaComponent:(alerting ? 0.40 + 0.55 * b : 0.5)] setStroke]; [bg stroke];
    CGFloat ty = NSMinY(r) + (ph - bf.pointSize) * 0.5 - 1.0;
    NSPoint at = NSMakePoint(NSMinX(r) + (pw - tw) * 0.5, ty);
    NSColor *ink = col;
    if (alerting) {
        CGFloat rr = 0, gg = 0, bb = 0, aa = 0;
        [col getRed:&rr green:&gg blue:&bb alpha:&aa];
        ink = [NSColor colorWithSRGBRed:(rr + (0.169 - rr) * b)
                                  green:(gg + (0.106 - gg) * b)
                                   blue:(bb + (0.016 - bb) * b) alpha:1.0];
    }
    if (_compact) MonStrCompact(txt, at, bf, ink, shadow);
    else MonStr(txt, at, bf, ink, shadow);
}

// 告警灯矩形：徽章左侧 4pt，与四榜 alertLampRectForMetric:compact: 同一算法。
- (NSRect)diskLampRectForBadgeW:(CGFloat)badgeW padX:(CGFloat)padX headY:(CGFloat)headY {
    NSRect s = [self diskStripRectIn:self.bounds];
    CGFloat size = _compact ? kAlertLampCompact : kAlertLampSize;
    CGFloat right = badgeW > 0 ? (NSMaxX(s) - padX - badgeW - 4.0) : (NSMaxX(s) - padX - size);
    return NSMakeRect(right - size, headY - 1.0 + (12.0 - size) * 0.5, size, size);
}

// 告警灯：与 drawAlertLamp:in:compact: 同一套（暗座 + 芯 + 高光 + 光晕 + 扩散环）。
- (void)drawDiskLampIn:(NSRect)r {
    if (NSIsEmptyRect(r)) return;
    DeskTotalState st = [self diskState];
    CGFloat sz = NSWidth(r);
    CGFloat k = sz / kAlertLampSize;
    if (st != DeskTotalHigh && st != DeskTotalVeryHigh) {
        NSColor *dim = (st == DeskTotalUnknown) ? _pal.unknown : _pal.accent;
        [[dim colorWithAlphaComponent:0.30] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:r] fill];
        return;
    }
    NSColor *col = (st == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
    double ab = [self alertBreath];
    // 外晕 + 扩散环
    NSShadow *sh = [[NSShadow alloc] init];
    sh.shadowColor = [col colorWithAlphaComponent:0.35 + 0.50 * ab];
    sh.shadowBlurRadius = 7.0 * k;
    sh.shadowOffset = NSMakeSize(0, 0);
    [sh set];
    [[col colorWithAlphaComponent:0.30] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:r] fill];
    MonClearShadow();
    // 灯芯
    [[col colorWithAlphaComponent:0.55 + 0.45 * ab] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, sz * 0.12, sz * 0.12)] fill];
    // 顶部高光
    [[NSColor colorWithWhite:1 alpha:0.55 + 0.35 * ab] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(r) + sz * 0.26, NSMinY(r) + sz * 0.18,
                                                        sz * 0.34, sz * 0.26)] fill];
}

// 临界条：分区底色 + 80/95 刻线 + 分段变色填充 + 刻线数字，与 drawTotalBar: 同构。
// 未知（哨兵）只留轨道与刻线，不印假 0。
- (void)drawDiskBarIn:(NSRect)bar textShadow:(BOOL)shadow {
    CGFloat h = NSHeight(bar);
    double frac = [self diskUsedFraction];
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar xRadius:h / 2 yRadius:h / 2];
    [[DeskCyan() colorWithAlphaComponent:0.14] setFill]; [track fill];
    CGFloat highX = NSMinX(bar) + NSWidth(bar) * 0.80;
    CGFloat critX = NSMinX(bar) + NSWidth(bar) * 0.95;
    [NSGraphicsContext saveGraphicsState];
    [track addClip];
    [[_pal.high colorWithAlphaComponent:0.10] setFill];
    NSRectFill(NSMakeRect(highX, NSMinY(bar), critX - highX, h));
    [[_pal.crit colorWithAlphaComponent:0.13] setFill];
    NSRectFill(NSMakeRect(critX, NSMinY(bar), NSMaxX(bar) - critX, h));
    if (frac >= 0) {
        CGFloat fx = NSMinX(bar) + NSWidth(bar) * MIN(1.0, frac);
        CGFloat hX = MIN(fx, highX), cX = MIN(fx, critX);
        if (hX > NSMinX(bar)) { [_pal.disk setFill]; NSRectFill(NSMakeRect(NSMinX(bar), NSMinY(bar), hX - NSMinX(bar), h)); }
        if (cX > highX) { [_pal.high setFill]; NSRectFill(NSMakeRect(highX, NSMinY(bar), cX - highX, h)); }
        if (fx > critX) { [_pal.crit setFill]; NSRectFill(NSMakeRect(critX, NSMinY(bar), fx - critX, h)); }
    }
    [NSGraphicsContext restoreGraphicsState];
    CGFloat tickH = h + 5.0;
    [_pal.high setFill]; NSRectFill(NSMakeRect(highX - 0.75, NSMidY(bar) - tickH / 2, 1.5, tickH));
    [_pal.crit setFill]; NSRectFill(NSMakeRect(critX - 0.75, NSMidY(bar) - tickH / 2, 1.5, tickH));
    NSFont *sf = MonNum(8.0, NSFontWeightMedium);
    NSString *hs = @"80%", *cs = @"95%";
    MonStr(hs, NSMakePoint(highX - MonWidth(hs, sf) / 2, NSMaxY(bar) + 3.0), sf, [_pal.high colorWithAlphaComponent:0.95], shadow);
    MonStr(cs, NSMakePoint(critX - MonWidth(cs, sf) / 2, NSMaxY(bar) + 3.0), sf, [_pal.crit colorWithAlphaComponent:0.98], shadow);
}

// 简略模式的一格：指标名 + 榜头总量 / 第 1 名 + 现在值 / 份额条。
// 不画图标、列名和 12h —— 120pt 宽塞不下；全名和 12h 走悬停气泡。
- (void)drawCompactTile:(NSInteger)m in:(NSRect)b textShadow:(BOOL)shadow {
    NSRect tile = [self tileRectAtMetric:m in:b];
    BOOL hot = (_hoverMetric == m);
    // 整格原来透底，白壁纸上 8.5~10.5pt 的字直接漂没了；
    // 按签到槽补一块墨底（2026-11-09，用户拿白壁纸截图报"看不清"）。
    DeskDrawInkPlate(tile, 8.0, 0.56, 0.14);
    if (hot) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:8 yRadius:8];
        [[DeskCyan() colorWithAlphaComponent:0.06] setFill];
        [bg fill];
    }

    CGFloat left = NSMinX(tile) + kCompactTilePadX;
    CGFloat right = NSMaxX(tile) - kCompactTilePadX;
    CGFloat avail = right - left;

    // 榜头：指标名 + 总量。字符串和完整模式同一套，只按格宽收字号。
    NSString *label = [self headerLabelForMetric:m compact:YES];
    NSString *agg = [self aggregateFor:m];
    NSFont *lf = MonSemibold(9.0);
    NSFont *af = MonNum(9.5, NSFontWeightSemibold);
    CGFloat badgeW = _showTotals ? [self stateBadgeWidth:m compact:YES] : 0.0;
    CGFloat aggRight = right - (badgeW > 0 ? badgeW + 4.0 : 0.0);
    CGFloat aggAvail = aggRight - left;
    while (af.pointSize > 7.0 && MonWidth(label, lf) + 5.0 + MonWidth(agg, af) > aggAvail)
        af = MonNum(af.pointSize - 0.5, NSFontWeightSemibold);
    CGFloat labW = MIN(MonWidth(label, lf), MAX(18.0, aggAvail - MonWidth(agg, af) - 5.0));
    NSString *lab = [self fitName:label width:labW font:lf];
    MonStrCompact(lab, NSMakePoint(left, NSMinY(tile) + 5.0), lf,
                  [DeskPaper() colorWithAlphaComponent:0.96], shadow);
    MonStrCompact(agg, NSMakePoint(aggRight - MonWidth(agg, af), NSMinY(tile) + 4.0), af,
                  MonMetricColor(m), shadow);
    [self drawStateBadge:m atRight:right y:NSMinY(tile) + 4.0 compact:YES shadow:shadow];
    if (badgeW > 0) [self drawAlertLamp:m in:[self alertLampRectForMetric:m compact:YES] compact:YES];
    if (m == DeskMonitorMetricNetwork) {
        [self drawNetworkUsageInCard:tile compact:YES shadow:shadow];
        return;
    }

    // 第 1 名：进程名 + 现在值。值先缩到 8.5pt，再考虑截进程名。
    DeskProc *p = [self procAtMetric:m row:0];
    CGFloat rowY = NSMinY(tile) + 22.0;
    if (!p) {
        MonStrCompact(@"没有更多活动", NSMakePoint(left, rowY + 0.5), MonText(9.5),
                      [DeskMuted() colorWithAlphaComponent:0.78], shadow);
    } else {
        NSString *val = [self valueTextFor:p metric:m];
        NSString *name = _cellName[m][0] ?: p.name;
        NSFont *nf = MonText(10.5);
        NSFont *vf = MonNum(10.5, NSFontWeightMedium);
        while (vf.pointSize > 8.5 && MonWidth(name, nf) + 4.0 + MonWidth(val, vf) > avail)
            vf = MonNum(vf.pointSize - 0.5, NSFontWeightMedium);
        CGFloat nameMax = MAX(12.0, avail - MonWidth(val, vf) - 4.0);
        name = [self fitName:name width:nameMax font:nf];
        MonStrCompact(name, NSMakePoint(left, rowY), nf,
                      [DeskPaper() colorWithAlphaComponent:0.95], shadow);
        MonStrCompact(val, NSMakePoint(right - MonWidth(val, vf), rowY), vf, DeskPaper(), shadow);
    }

    // 卡面内置临界条：开总量时画分区 + 刻线 + 分段变色的总量条；关掉退回原来的进程份额条。
    // 能耗简略卡多一条 24h 平均条，当前条上移 6pt，两条共用同一参考功率。
    if (m == DeskMonitorMetricEnergy && [self showsEnergyAverageBar]) {
        [self drawTotalBar:m in:[self energyCurrentBarRectInTile:tile] showScale:NO textShadow:shadow];
        [self drawEnergyAverageBarIn:[self energyAverageBarRectInTile:tile]];
    } else if (_showTotals) {
        [self drawTotalBar:m in:[DeskMonitorView barRectInTile:tile] showScale:NO textShadow:shadow];
    } else {
        NSRect bar = [DeskMonitorView barRectInTile:tile];
        NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar
                                                              xRadius:kCompactBarH / 2 yRadius:kCompactBarH / 2];
        [[DeskCyan() colorWithAlphaComponent:0.14] setFill];
        [track fill];
        double frac = MAX(0.0, MIN(1.0, _cellFrac[m][0]));
        if (frac > 0.0) {
            NSRect knob = NSMakeRect(NSMinX(bar), NSMinY(bar),
                                     MAX(3.0, round(NSWidth(bar) * frac)), kCompactBarH);
            NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:knob
                                                               xRadius:kCompactBarH / 2 yRadius:kCompactBarH / 2];
            [MonMetricColor(m) setFill];
            [fp fill];
        }
    }
}

#pragma mark - 总量临界条（卡面内置）

- (DeskMetricThreshold)thresholdForMetric:(NSInteger)m { return DeskMetricThresholdForMetric(m, _totalConfig); }

- (double)totalValueForMetric:(NSInteger)m {
    switch (m) {
        case DeskMonitorMetricCPU: return _totalCPU;
        case DeskMonitorMetricMemory: return _totalMemUsed;
        case DeskMonitorMetricEnergy: return _totalEnergy;
        case DeskMonitorMetricGPU: return _totalGPU;
        default: return (_totalNetRecv < 0 || _totalNetSend < 0) ? -1.0 : (_totalNetRecv + _totalNetSend);
    }
}
- (double)totalFractionForMetric:(NSInteger)m {
    switch (m) {
        case DeskMonitorMetricCPU: return _totalCPU < 0 ? -1.0 : _totalCPU / 100.0;
        case DeskMonitorMetricMemory: return _totalMemPhys <= 0 ? -1.0 : _totalMemUsed / _totalMemPhys;
        case DeskMonitorMetricEnergy:
            return (_totalEnergy < 0 || _totalConfig.refPower <= 0) ? -1.0 : _totalEnergy / _totalConfig.refPower;
        case DeskMonitorMetricGPU:
            return _totalGPU < 0 ? -1.0 : _totalGPU / 100.0;
        default: {
            if (_totalNetRecv < 0 || _totalNetSend < 0 || _totalConfig.refBandwidth <= 0) return -1.0;
            return (_totalNetRecv + _totalNetSend) / _totalConfig.refBandwidth;
        }
    }
}
- (DeskTotalState)totalStateForMetric:(NSInteger)m {
    return DeskTotalStateForFraction(m, [self totalFractionForMetric:m], _totalConfig);
}
- (NSRect)totalBarRectInQuad:(NSRect)q {
    return NSMakeRect(NSMinX(q) + kQuadPadX, NSMinY(q) + kQuadPadY + kTotalBarTop,
                      NSWidth(q) - 2 * kQuadPadX, kTotalBarH);
}
- (CGFloat)stateBadgeWidth:(NSInteger)m compact:(BOOL)compact {
    NSString *txt = DeskTotalStateText([self totalStateForMetric:m]);
    NSFont *bf = MonSemibold(compact ? 7.0 : 8.0);
    return MonWidth(txt, bf) + (compact ? 6.0 : 10.0);
}
// 告警灯：灯座 + 灯芯 + 内晕 + 外晕 + 扩散环，和设计稿同一套做法。
// 正常 / 未知是静态暗灯（没有光晕、没有动画）；黄区 / 红区才呼吸。
- (void)drawAlertLamp:(NSInteger)m in:(NSRect)r compact:(BOOL)compact {
    if (NSIsEmptyRect(r)) return;
    DeskTotalState st = [self totalStateForMetric:m];
    CGFloat s = NSWidth(r);
    double k = s / kAlertLampSize;      // 简略格的灯按比例缩小光晕
    if (st != DeskTotalHigh && st != DeskTotalVeryHigh) {
        NSColor *dim = (st == DeskTotalUnknown) ? _pal.unknown : _pal.accent;
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:1.8 * k yRadius:1.8 * k];
        [[dim colorWithAlphaComponent:0.30] setFill]; [p fill];
        [[dim colorWithAlphaComponent:0.35] setStroke]; p.lineWidth = 0.8; [p stroke];
        return;
    }
    NSColor *col = (st == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
    double b = [self alertBreath];
    double ping = [self alertPingProgress];
    NSBezierPath *core = [NSBezierPath bezierPathWithRoundedRect:r xRadius:1.8 * k yRadius:1.8 * k];
    // 柔光晕：从中心往外的渐变光。手画同心圆叠加——NSGradient 的径向模式
    // 在这个部署目标下不可用；描边环看着是「方框」，实心矩形看着是「方糖」，
    // 只有从中心往外淡的圆才像光。
    {
        CGFloat R = (s * 1.05 + 6.0 * b) * k;
        int rings = 18;
        for (int i = rings; i >= 1; i--) {
            double f = (double)i / (double)rings;     // 1 = 最外圈
            CGFloat rr = R * f;
            double a = (0.020 + 0.030 * b) * (1.0 - f * 0.85);
            [[col colorWithAlphaComponent:a] setFill];
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:
                                  NSMakeRect(NSMidX(r) - rr, NSMidY(r) - rr, 2 * rr, 2 * rr)];
            [ring fill];
        }
    }
    // 灯芯：颜色 + 顶部白高光（做出球面感），芯本身随呼吸由暗到亮
    [[col colorWithAlphaComponent:0.34 + 0.66 * b] setFill];
    [core fill];
    // 顶部高光（视图是翻转的，y 往下走，所以顶部在 NSMinY）
    [[NSColor colorWithWhite:1 alpha:0.50 + 0.32 * b] setFill];
    NSRectFill(NSMakeRect(NSMinX(r) + 1.2 * k, NSMinY(r) + 0.9 * k, NSWidth(r) - 2.4 * k, 0.9 * k));
    // 灯座暗边
    [[NSColor colorWithWhite:0 alpha:0.62] setStroke];
    core.lineWidth = 1.2 * k; [core stroke];
    // 扩散环：峰值之后从灯心扩一圈，然后收干净
    if (ping > 0.02) {
        CGFloat kk = 1.0 + 2.6 * ping;
        NSRect pr = NSMakeRect(NSMidX(r) - s * kk / 2, NSMidY(r) - s * kk / 2, s * kk, s * kk);
        [[col colorWithAlphaComponent:0.70 * (1.0 - ping)] setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:pr xRadius:2.4 * k yRadius:2.4 * k];
        ring.lineWidth = 1.1 * k; [ring stroke];
    }
}

- (void)drawStateBadge:(NSInteger)m atRight:(CGFloat)right y:(CGFloat)y compact:(BOOL)compact shadow:(BOOL)shadow {
    if (!_showTotals) return;
    DeskTotalState st = [self totalStateForMetric:m];
    NSString *txt = DeskTotalStateText(st);
    NSFont *bf = MonSemibold(compact ? 7.0 : 8.0);
    CGFloat tw = MonWidth(txt, bf);
    CGFloat pw = tw + (compact ? 6.0 : 10.0);
    CGFloat ph = compact ? 10.0 : 12.0;
    NSRect r = NSMakeRect(right - pw, y, pw, ph);
    NSColor *col = st == DeskTotalHigh ? _pal.high : st == DeskTotalVeryHigh ? _pal.crit
                 : st == DeskTotalUnknown ? _pal.unknown : _pal.accent;
    BOOL alerting = (st == DeskTotalHigh || st == DeskTotalVeryHigh);
    double b = alerting ? [self alertBreath] : 0.0;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3];
    // 峰值反色：底色从 14% 长到 94%，字从状态色转深墨（压在琥珀实底上才读得出）
    [[col colorWithAlphaComponent:(alerting ? 0.14 + 0.80 * b : 0.14)] setFill]; [bg fill];
    if (alerting && b > 0.02) {   // 峰值外光
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [col colorWithAlphaComponent:0.45 * b];
        sh.shadowBlurRadius = 12.0 * b;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
        [bg fill];
        MonClearShadow();
    }
    bg.lineWidth = 0.5;
    [[col colorWithAlphaComponent:(alerting ? 0.40 + 0.55 * b : 0.5)] setStroke]; [bg stroke];
    CGFloat ty = NSMinY(r) + (ph - bf.pointSize) * 0.5 - 1.0;
    NSPoint at = NSMakePoint(NSMinX(r) + (pw - tw) * 0.5, ty);
    NSColor *ink = col;
    if (alerting) {
        CGFloat rr = 0, gg = 0, bb = 0, aa = 0;
        [col getRed:&rr green:&gg blue:&bb alpha:&aa];
        ink = [NSColor colorWithSRGBRed:(rr + (0.169 - rr) * b)
                                  green:(gg + (0.106 - gg) * b)
                                   blue:(bb + (0.016 - bb) * b) alpha:1.0];
    }
    if (compact) MonStrCompact(txt, at, bf, ink, shadow);
    else MonStr(txt, at, bf, ink, shadow);
}
// 分区底色 + 过高/很高刻线 + 分段变色填充。未知（哨兵）只留轨道与刻线，不印假 0。
- (void)drawTotalBar:(NSInteger)m in:(NSRect)bar showScale:(BOOL)showScale textShadow:(BOOL)shadow {
    DeskMetricThreshold th = [self thresholdForMetric:m];
    double frac = [self totalFractionForMetric:m];
    DeskTotalState st = DeskTotalStateForFraction(m, frac, _totalConfig);
    CGFloat h = NSHeight(bar);
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar xRadius:h / 2 yRadius:h / 2];
    [[DeskCyan() colorWithAlphaComponent:0.14] setFill]; [track fill];
    CGFloat highX = NSMinX(bar) + NSWidth(bar) * th.high / 100.0;
    CGFloat critX = NSMinX(bar) + NSWidth(bar) * th.crit / 100.0;
    [NSGraphicsContext saveGraphicsState];
    [track addClip];
    [[_pal.high colorWithAlphaComponent:0.10] setFill];
    NSRectFill(NSMakeRect(highX, NSMinY(bar), critX - highX, h));
    [[_pal.crit colorWithAlphaComponent:0.13] setFill];
    NSRectFill(NSMakeRect(critX, NSMinY(bar), NSMaxX(bar) - critX, h));
    if (st != DeskTotalUnknown && frac > 0) {
        CGFloat fx = NSMinX(bar) + NSWidth(bar) * MIN(1.0, frac);
        CGFloat hX = MIN(fx, highX), cX = MIN(fx, critX);
        if (hX > NSMinX(bar)) { [MonMetricColor(m) setFill]; NSRectFill(NSMakeRect(NSMinX(bar), NSMinY(bar), hX - NSMinX(bar), h)); }
        if (cX > highX) { [_pal.high setFill]; NSRectFill(NSMakeRect(highX, NSMinY(bar), cX - highX, h)); }
        if (fx > critX) { [_pal.crit setFill]; NSRectFill(NSMakeRect(critX, NSMinY(bar), fx - critX, h)); }
    }
    [NSGraphicsContext restoreGraphicsState];
    // 黄区自己也要发一点光：提示"你进了黄区"。必须画在 clip 之外 ——
    // 条只有 6pt 高，光晕贴着条画会被条高裁掉，等于没画。
    if ([self metricAlerting:m] && frac > 0 && st != DeskTotalUnknown) {
        double b = [self alertBreath];
        CGFloat fx = NSMinX(bar) + NSWidth(bar) * MIN(1.0, frac);
        CGFloat zx = MIN(highX, fx);
        NSColor *zc = (st == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [zc colorWithAlphaComponent:0.30 + 0.28 * b];
        sh.shadowBlurRadius = 14.0;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
        [[zc colorWithAlphaComponent:0.06 + 0.10 * b] setFill];
        NSRectFill(NSMakeRect(zx, NSMinY(bar), NSMaxX(bar) - zx, h));
        MonClearShadow();
    }
    CGFloat tickH = h + 5.0;
    [_pal.high setFill]; NSRectFill(NSMakeRect(highX - 0.75, NSMidY(bar) - tickH / 2, 1.5, tickH));
    [_pal.crit setFill]; NSRectFill(NSMakeRect(critX - 0.75, NSMidY(bar) - tickH / 2, 1.5, tickH));
    if (showScale) {
        NSFont *sf = MonNum(8.0, NSFontWeightMedium);
        NSString *hs = DeskTotalTickText(m, th.high, _totalConfig);
        NSString *cs = DeskTotalTickText(m, th.crit, _totalConfig);
        MonStr(hs, NSMakePoint(highX - MonWidth(hs, sf) / 2, NSMaxY(bar) + 3.0), sf, [_pal.high colorWithAlphaComponent:0.95], shadow);
        MonStr(cs, NSMakePoint(critX - MonWidth(cs, sf) / 2, NSMaxY(bar) + 3.0), sf, [_pal.crit colorWithAlphaComponent:0.98], shadow);
    }
}

- (void)drawQuadrant:(NSInteger)m in:(NSRect)b textShadow:(BOOL)shadow {
    NSRect q = [self quadRectForMetric:m];
    BOOL hot = (_hoverMetric == m);
    // 四榜各是一张玻璃卡片：墨底 + 青描边。
    // 局部重绘前 AppKit 清过脏区，所以只要这一榜被叫到就先把底补上（裁剪后只填脏区那一块）。
    DeskDrawInkPlate(q, 9.0, 0.56, 0.14);
    if (hot) {
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:q xRadius:9.0 yRadius:9.0];
        [[DeskCyan() colorWithAlphaComponent:0.06] setFill];
        [bg fill];
    }
    // 告警描边/光晕的脏区外扩到 kAlertGlowPad；只有和本轮脏区相交才画。
    if ([self metricAlerting:m] &&
        [self shouldDrawRect:NSInsetRect(q, -kAlertGlowPad, -kAlertGlowPad)]) {
        double ab = [self alertBreath];
        NSColor *ac = ([self totalStateForMetric:m] == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [ac colorWithAlphaComponent:0.34 * ab];
        sh.shadowBlurRadius = 14.0;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
        [[ac colorWithAlphaComponent:0.28 + 0.67 * ab] setStroke];
        NSBezierPath *bg2 = [NSBezierPath bezierPathWithRoundedRect:q xRadius:9.0 yRadius:9.0];
        bg2.lineWidth = 1.0;
        [bg2 stroke];
        MonClearShadow();
    }
    NSRect iconR = NSMakeRect(NSMinX(q) + kQuadPadX, NSMinY(q) + kQuadPadY + 2, 11, 11);
    if ([self shouldDrawRect:NSInsetRect(iconR, -12.0, -12.0)])
        [self drawMetricIcon:m in:iconR];

    CGFloat badgeW = _showTotals ? [self stateBadgeWidth:m compact:NO] : 0.0;
    // 表头静态文字（标签 / 副标题 / 温度 / 榜头读数）：只有脏区碰到才排版。
    // 邻榜告警光晕扫进来时只重画真正被擦掉的那一段，不重排整行文字。
    NSRect headBand = NSInsetRect(NSMakeRect(NSMinX(q), NSMinY(q) + 2.0,
                                             NSWidth(q), 27.0), -10.0, -10.0);
    if ([self shouldDrawRect:headBand]) {
        NSString *agg = [self aggregateFor:m];
        NSFont *af = MonNum(10.0, NSFontWeightMedium);
        CGFloat aggRight = NSMaxX(q) - kQuadPadX - (badgeW > 0 ? badgeW + 15.0 : 0.0);
        CGFloat aggX = aggRight - MonWidth(agg, af);

        NSFont *lf = MonSemibold(11.0);
        NSString *label = [self headerLabelForMetric:m compact:NO];
        CGFloat labelX = NSMinX(q) + kQuadPadX + 16;
        MonStr(label, NSMakePoint(labelX, NSMinY(q) + kQuadPadY), lf, DeskPaper(), shadow);
        if (m == DeskMonitorMetricGPU && _gpuName.length > 0) {
            NSString *sub = _gpuCores > 0
                ? [NSString stringWithFormat:@"%@ · %ld 核", _gpuName, (long)_gpuCores]
                : _gpuName;
            CGFloat lw = MonWidth(label, lf);
            MonStr(sub, NSMakePoint(labelX + lw + 6, NSMinY(q) + kQuadPadY + 1),
                   MonReg(8.5), [DeskMuted() colorWithAlphaComponent:0.86], shadow);
        }
        if (m == DeskMonitorMetricCPU) {
            NSString *temp = [self temperatureTextForMetric:m];
            CGFloat tempX = labelX + MonWidth(label, lf) + 6.0;
            CGFloat tempLimit = aggX - 6.0;
            NSFont *tf = MonNum(10.0, NSFontWeightMedium);
            while (tf.pointSize > 8.5 && tempX + MonWidth(temp, tf) > tempLimit)
                tf = MonNum(tf.pointSize - 0.5, NSFontWeightMedium);
            MonStr(temp, NSMakePoint(tempX, NSMinY(q) + kQuadPadY + 1), tf,
                   [MonMetricColor(m) colorWithAlphaComponent:0.92], shadow);
        }
        MonStr(agg, NSMakePoint(aggX, NSMinY(q) + kQuadPadY - 1), af, MonMetricColor(m), shadow);
    }
    NSRect badgeR = [self stateBadgeRectForMetric:m compact:NO];
    if (!_showTotals || NSIsEmptyRect(badgeR) ||
        [self shouldDrawRect:NSInsetRect(badgeR, -16.0, -16.0)]) {
        [self drawStateBadge:m atRight:NSMaxX(q) - kQuadPadX y:NSMinY(q) + kQuadPadY - 1
                      compact:NO shadow:shadow];
    }
    if (badgeW > 0) {
        NSRect lampR = [self alertLampRectForMetric:m compact:NO];
        if ([self shouldDrawRect:NSInsetRect(lampR, -18.0, -18.0)])
            [self drawAlertLamp:m in:lampR compact:NO];
    }
    if (_showTotals) {
        NSRect bar = [self totalBarRectInQuad:q];
        // 条自身 + 14pt 光晕 + 下方刻线数字（含字影）都在这一块里
        NSRect barR = NSMakeRect(NSMinX(bar) - 12.0, NSMinY(bar) - 16.0,
                                 NSWidth(bar) + 24.0, NSHeight(bar) + 16.0 + 24.0);
        if ([self shouldDrawRect:barR])
            [self drawTotalBar:m in:bar showScale:(m != DeskMonitorMetricNetwork) textShadow:shadow];
    }
    if (m == DeskMonitorMetricNetwork) {
        NSRect sr = [self networkStatusRectInCard:q];
        if (!NSIsEmptyRect(sr) && [self shouldDrawRect:NSInsetRect(sr, -6.0, -6.0)])
            [self drawNetworkStatusInCard:q shadow:shadow];
        NSRect u0 = [self networkUsageRectInCard:q column:0 compact:NO];
        NSRect u2 = [self networkUsageRectInCard:q column:2 compact:NO];
        NSRect ur = NSUnionRect(u0, u2);
        if (!NSIsEmptyRect(ur) && [self shouldDrawRect:NSInsetRect(ur, -5.0, -5.0)])
            [self drawNetworkUsageInCard:q compact:NO shadow:shadow];
    }

    // 列名：进程 / 现在 / 12h。网络第三列是累计，其它三榜是平均。
    NSRect r0 = [self rowRectAtMetric:m row:0 in:b];
    CGFloat histRight = NSMaxX(r0);
    CGFloat nowRight = histRight - kHistW - kColGap;
    CGFloat colY = NSMinY(q) + kQuadPadY + (m == DeskMonitorMetricNetwork ? (_vertical ? 46.0 : 68.0) : 38.0);
    NSRect colR = NSInsetRect(NSMakeRect(NSMinX(r0), colY,
                                         NSMaxX(r0) - NSMinX(r0), 16.0), -10.0, -10.0);
    if (!(m == DeskMonitorMetricNetwork && _vertical) && [self shouldDrawRect:colR]) {
        NSFont *cf = MonNum(8.5, NSFontWeightMedium);
        NSFont *hcf = MonNum(10.5, NSFontWeightMedium);
        NSColor *colColor = [DeskPaper() colorWithAlphaComponent:0.90];
        MonStr(@"进程", NSMakePoint(NSMinX(r0), colY), cf, colColor, shadow);
        MonStr(@"现在", NSMakePoint(nowRight - MonWidth(@"现在", cf), colY), cf, colColor, shadow);
        NSString *hl = (m == DeskMonitorMetricNetwork) ? @"12h 累计" : @"12h 均";
        MonStr(hl, NSMakePoint(histRight - 5.0 - MonWidth(hl, hcf), colY + 0.5),
               hcf, [DeskPaper() colorWithAlphaComponent:0.98], shadow);
    }

    for (int r = 0; r < [self rowsForMetric:m]; r++) {
        NSRect row = [self rowRectAtMetric:m row:r in:b];
        if (NSIsEmptyRect(row) || ![self shouldDrawRect:NSInsetRect(row, -10.0, -10.0)]) continue;
        [self drawRow:m row:r in:b textShadow:shadow];
    }
}

- (NSString *)networkConnectionText {
    if (_netInterface.length == 0) return @"未连接";
    return [NSString stringWithFormat:@"%@ · %@", _netIsWiFi ? @"Wi-Fi" : @"有线", _netInterface];
}

- (NSString *)networkIPv4Text {
    return _netAddress.length > 0 ? _netAddress : @"—";
}

- (NSRect)networkStatusRectInCard:(NSRect)card {
    if (_compact || NSIsEmptyRect(card)) return NSZeroRect;
    return NSMakeRect(NSMinX(card) + kQuadPadX, NSMinY(card) + (_vertical ? 36.0 : 34.0),
                      NSWidth(card) - 2 * kQuadPadX, 18.0);
}

- (NSString *)networkUsageTextAtColumn:(NSInteger)column {
    if (column == 0) return _netUsage.coveredToday > 0 ? MonUsageText(_netUsage.today, _compact) : @"—";
    if (column == 1) return _netUsage.covered7d > 0 ? MonUsageText(_netUsage.total7d, _compact) : @"—";
    if (column == 2) return _netUsage.covered30d > 0 ? MonUsageText(_netUsage.total30d, _compact) : @"—";
    return @"—";
}

- (NSRect)networkUsageRectInCard:(NSRect)card column:(NSInteger)column compact:(BOOL)compact {
    if (column < 0 || column > 2 || NSIsEmptyRect(card)) return NSZeroRect;
    CGFloat pad = compact ? 9.0 : kQuadPadX;
    BOOL horizontalFull = !compact && !_vertical;
    CGFloat top = compact ? 20.0 : (horizontalFull ? 56.0 : (_vertical ? 58.0 : 34.0));
    CGFloat height = compact ? 22.0 : (horizontalFull ? 16.0 : (_vertical ? 28.0 : 18.0));
    CGFloat width = (NSWidth(card) - 2 * pad) / 3.0;
    return NSMakeRect(NSMinX(card) + pad + column * width, NSMinY(card) + top, width, height);
}

- (void)drawNetworkStatusInCard:(NSRect)card shadow:(BOOL)shadow {
    NSRect strip = [self networkStatusRectInCard:card];
    if (NSIsEmptyRect(strip)) return;
    BOOL vertical = _vertical;
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:strip xRadius:(vertical ? 4.0 : 5.0) yRadius:(vertical ? 4.0 : 5.0)];
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.08] setFill];
    [plate fill];
    plate.lineWidth = 0.5;
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.22] setStroke];
    [plate stroke];

    CGFloat cellW = NSWidth(strip) / 2.0;
    for (NSInteger i = 0; i < 2; i++) {
        CGFloat x = NSMinX(strip) + i * cellW;
        BOOL online = i == 0 ? _netInterface.length > 0 : _netAddress.length > 0;
        NSString *label = i == 0 ? @"网络" : @"IPv4";
        NSString *value = i == 0 ? [self networkConnectionText] : [self networkIPv4Text];
        NSColor *stateColor = online ? MC(166, 235, 210, 1.0) : MC(255, 138, 138, 1.0);
        NSColor *valueColor = online ? DeskPaper() : MC(255, 179, 179, 1.0);

        if (i == 1) {
            CGFloat inset = vertical ? 2.0 : 3.0;
            [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.18] setFill];
            NSRectFill(NSMakeRect(x, NSMinY(strip) + inset, 0.5, NSHeight(strip) - 2 * inset));
        }

        NSRect led = NSMakeRect(x + 3.0, NSMidY(strip) - 1.5, 3.0, 3.0);
        if (online) {
            [[stateColor colorWithAlphaComponent:0.95] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:led] fill];
        } else {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(led, 0.5, 0.5)];
            [stateColor setStroke];
            ring.lineWidth = 1.0;
            [ring stroke];
        }

        NSFont *labelFont = MonReg(8.5);
        CGFloat labelX = x + 9.0;
        CGFloat labelY = NSMinY(strip) + 5.0;
        MonStr(label, NSMakePoint(labelX, labelY), labelFont,
               [DeskMuted() colorWithAlphaComponent:0.95], shadow);

        NSFont *vf = MonNum(10.5, NSFontWeightSemibold);
        CGFloat rightPad = 5.0;
        CGFloat valueAvail = cellW - rightPad - (9.0 + MonWidth(label, labelFont) + 2.0);
        while (vf.pointSize > 9.0 && MonWidth(value, vf) > valueAvail)
            vf = MonNum(vf.pointSize - 0.5, NSFontWeightSemibold);
        NSPoint valueAt = NSMakePoint(x + cellW - rightPad - MonWidth(value, vf),
                                      NSMinY(strip) + 3.5);
        MonStr(value, valueAt, vf, valueColor, shadow);
    }
}

- (void)drawNetworkUsageInCard:(NSRect)card compact:(BOOL)compact shadow:(BOOL)shadow {
    NSRect first = [self networkUsageRectInCard:card column:0 compact:compact];
    NSRect last = [self networkUsageRectInCard:card column:2 compact:compact];
    if (NSIsEmptyRect(first) || NSIsEmptyRect(last)) return;
    NSRect bg = NSMakeRect(NSMinX(first), NSMinY(first), NSMaxX(last) - NSMinX(first), NSHeight(first));
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:bg xRadius:compact ? 4.0 : 5.0 yRadius:compact ? 4.0 : 5.0];
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.07] setFill];
    [plate fill];
    plate.lineWidth = 0.5;
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.18] setStroke];
    [plate stroke];
    NSArray *labels = compact ? @[@"今日", @"7日", @"30日"] : @[@"今日", @"7日总量", @"30日总量"];
    for (NSInteger column = 0; column < 3; column++) {
        NSRect cell = [self networkUsageRectInCard:card column:column compact:compact];
        NSString *label = labels[column];
        NSString *value = [self networkUsageTextAtColumn:column];
        if (compact) {
            NSFont *lf = MonNum(5.5, NSFontWeightMedium);
            NSFont *vf = MonNum(6.8, NSFontWeightSemibold);
            MonStrCompact(label, NSMakePoint(NSMidX(cell) - MonWidth(label, lf) / 2, NSMinY(cell) + 3), lf,
                          [DeskMuted() colorWithAlphaComponent:0.92], shadow);
            MonStrCompact(value, NSMakePoint(NSMidX(cell) - MonWidth(value, vf) / 2, NSMinY(cell) + 11), vf,
                          DeskPaper(), shadow);
        } else if (_vertical) {
            NSFont *lf = MonNum(7.0, NSFontWeightMedium);
            NSFont *vf = MonNum(10.5, NSFontWeightSemibold);
            MonStr(label, NSMakePoint(NSMidX(cell) - MonWidth(label, lf) / 2, NSMinY(cell) + 3), lf,
                   [DeskMuted() colorWithAlphaComponent:0.95], shadow);
            MonStr(value, NSMakePoint(NSMidX(cell) - MonWidth(value, vf) / 2, NSMinY(cell) + 11), vf,
                   DeskPaper(), shadow);
        } else {
            NSFont *lf = MonNum(6.5, NSFontWeightMedium);
            NSFont *vf = MonNum(9.5, NSFontWeightSemibold);
            CGFloat labelW = MonWidth(label, lf);
            CGFloat x = NSMinX(cell) + 5.0;
            MonStr(label, NSMakePoint(x, NSMinY(cell) + 5), lf,
                  [DeskMuted() colorWithAlphaComponent:0.92], shadow);
            MonStr(value, NSMakePoint(x + labelW + 3.0, NSMinY(cell) + 3), vf, DeskPaper(), shadow);
        }
    }
}

- (NSString *)aggregateTextForMetric:(NSInteger)m { return [self aggregateFor:m]; }
- (NSString *)headerLabelForMetric:(NSInteger)m compact:(BOOL)compact {
    if (m == DeskMonitorMetricCPU && compact)
        return [NSString stringWithFormat:@"CPU %@", [self temperatureTextForMetric:m]];
    return MonMetricLabel(m);
}
- (NSString *)metricLabelForVerify:(NSInteger)m { return [self headerLabelForMetric:m compact:_compact]; }
- (NSString *)temperatureTextForMetric:(NSInteger)m {
    if (m != DeskMonitorMetricCPU) return nil;
    if (!(_cpuTemp >= 0.0)) return @"—";
    return [NSString stringWithFormat:@"%.0f°C", _cpuTemp];
}
- (double)energyShareTotal { return _energyTotal; }
- (double)energyShareTotal12h { return _energyTotal12h; }

- (NSString *)aggregateFor:(NSInteger)m {
    switch (m) {
        case DeskMonitorMetricCPU:
            // 整机口径，满值 100% —— 用户原话是"CPU 总量不是应该 100% 吗"。
            // 之前印"全部核加起来"（12 核满载 1200%），榜头比每行大好几倍，
            // 人第一反应是"这数不对"；现在榜头和每行都是占整机的百分比，
            // 同一把尺、满值 100%，"总 ≥ 任意一行"照样成立。
            if (_compact) return _totalCPU < 0 ? @"—" : [NSString stringWithFormat:@"%.0f%%",
                MAX(0.0, MIN(100.0, _totalCPU))];
            return [NSString stringWithFormat:@"整机 %.0f%%", MAX(0.0, MIN(100.0, _totalCPU))];
        case DeskMonitorMetricMemory: {
            if (_totalMemPhys <= 0) return @"—";
            // 和卡片面板、关于本机、原生活动监视器同一进制：1024³ 的 GiB。
            return [NSString stringWithFormat:@"%.1f/%.0f GiB",
                    _totalMemUsed / 1073741824.0, _totalMemPhys / 1073741824.0];
        }
        case DeskMonitorMetricEnergy:
            // 原来这里直接印 _totalEnergy —— 全部进程的 cpu + 唤醒×0.08 之和，单位是我自己
            // 造的（原生活动监视器那个数走 IOReport，这台系统的 IOKit 没导出符号拿不到）。
            // 自造单位的绝对值求和没有任何含义，用户只会问"191 是什么"。换成有界可读、
            // 且正是这一榜用途的数：前四名吃掉多少比例。
            // 分母必须写在脸上：光一个"66%"没人知道是占谁的 —— 用户原话就是
            // "能耗这块 61% 也没懂代表什么意思"。所以明写"占可读进程"：proc_pid_rusage 对
            // root/系统进程一律 EPERM（实测 187 个进程、占系统 CPU 34~40% 读不到），
            // 写"全部"就是把看不见的那四成当成不存在，比例被系统性高估。
            if (_topShare <= 0) return @"—";   // 守卫只看 _topShare：它和读数同源，别拿外部喂的 _totalEnergy 当第二套真相
            // 简略格只有 53pt 留给这串（实测：120pt 格宽 − 左右各 10 − 徽章 19.9 − 标签 17.9 − 间隔 5）。
            // 「前4名占全部 84%」在这里就已经压住左边的「能耗」标签了，是既有问题；更长的
            // 「前4名占可读进程」更放不下。和 CPU 榜头省略「整机」同一个做法：简略只留最关键的限定词。
            if (_compact) return [NSString stringWithFormat:@"占可读 %.0f%%", MAX(0.0, MIN(100.0, _topShare * 100.0))];
            return [NSString stringWithFormat:@"前4名占可读进程 %.0f%%", MAX(0.0, MIN(100.0, _topShare * 100.0))];
        case DeskMonitorMetricGPU:
            if (_totalGPU < 0) return @"—";
            return [NSString stringWithFormat:@"%.0f%%", MAX(0.0, MIN(100.0, _totalGPU))];
        default:
            // 榜头原来是"共 N 条连接"，榜内是连接数 —— 用户说只看到条数、看不到流量消耗。
            // 现在榜头是整机收发速率，榜内是每进程收发速率；连接数退到悬停气泡。
            if (_totalNetRecv < 0 || _totalNetSend < 0) return @"—";
            if (_compact) return [NSString stringWithFormat:@"%@/s", MonRateText(_totalNetRecv + _totalNetSend)];
            return [NSString stringWithFormat:@"系统 ↓%@ ↑%@",
                    MonRateText(_totalNetRecv), MonRateText(_totalNetSend)];
    }
}

- (void)drawRow:(NSInteger)m row:(NSInteger)r in:(NSRect)b textShadow:(BOOL)shadow {
    NSRect row = [self rowRectAtMetric:m row:r in:b];
    DeskProc *p = [self procAtMetric:m row:r];
    BOOL hot = (_hoverMetric == m && _hoverRow == r);

    if (hot) {
        NSBezierPath *hl = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(row, -3, -1) xRadius:5 yRadius:5];
        [[DeskCyan() colorWithAlphaComponent:0.10] setFill];
        [hl fill];
        [[DeskCyanBright() colorWithAlphaComponent:0.80] setFill];
        NSRectFill(NSMakeRect(NSMinX(row), NSMinY(row) + 2.0, 2.0, NSHeight(row) - 4.0));
    }
    if (!p) {   // 数据不足：空槽用虚线占位，不写假数据
        NSBezierPath *empty = [NSBezierPath bezierPath];
        empty.lineWidth = 1.0;
        CGFloat dash[2] = { 3.0, 4.0 };
        [empty setLineDash:dash count:2 phase:0];
        [empty moveToPoint:NSMakePoint(NSMinX(row), NSMidY(row))];
        [empty lineToPoint:NSMakePoint(NSMaxX(row), NSMidY(row))];
        [[DeskCyan() colorWithAlphaComponent:0.10] setStroke];
        [empty stroke];
        if (r == 0) {
            MonStr(@"没有更多活动", NSMakePoint(NSMinX(row), NSMinY(row) + 1),
                   MonText(10.5), [DeskMuted() colorWithAlphaComponent:0.62], shadow);
        }
        return;
    }

    // 只画“现在”这一根：行底一条 2.5pt 的槽 + 填充。12h 改成右侧文字列，
    // 不再用第二根淡条；两根条子叠在一起正是用户说“看不清”的主要来源。
    NSRect bar = [DeskMonitorView barRectInRow:row];
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:bar
                                                          xRadius:kBarH / 2 yRadius:kBarH / 2];
    [[DeskCyan() colorWithAlphaComponent:0.14] setFill];
    [track fill];
    double frac = MAX(0.0, MIN(1.0, _cellFrac[m][r]));
    if (frac > 0.0) {
        NSRect knob = NSMakeRect(NSMinX(bar), NSMinY(bar),
                                 MAX(3.0, round(NSWidth(bar) * frac)), kBarH);
        NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:knob xRadius:kBarH / 2 yRadius:kBarH / 2];
        [MonMetricColor(m) setFill];
        [fp fill];
    }

    CGFloat histRight = NSMaxX(row);
    CGFloat nowRight = histRight - kHistW - kColGap;
    NSString *name = _cellName[m][r];
    if (name.length == 0) name = p.name;
    MonStr(name, NSMakePoint(NSMinX(row), NSMinY(row) + 2.0), MonReg(10.5),
           [DeskPaper() colorWithAlphaComponent:0.84], shadow);

    NSString *val = [self valueTextFor:p metric:m];
    NSFont *vf = MonNum(10.5, NSFontWeightMedium);
    MonStr(val, NSMakePoint(nowRight - MonWidth(val, vf), NSMinY(row) + 2.0),
           vf, DeskPaper(), shadow);

    NSString *hist = [self historyTextAtMetric:m row:r];
    NSFont *hf = MonNum(13.0, NSFontWeightMedium);
    MonStr(hist, NSMakePoint(histRight - 5.0 - MonWidth(hist, hf), NSMinY(row) + 1.0),
           hf, [DeskPaper() colorWithAlphaComponent:0.98], shadow);
}

- (double)historyAverageAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return 0;
    return _cellAvg[m][r];
}

- (double)historyTotalAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return 0;
    return _cellTotal[m][r];
}

- (double)historyCoveredAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return 0;
    return _cellCov[m][r];
}

// 第三列的文字：CPU/内存/能耗是平均，网络是该进程 12h 累计字节。
// 没有记录就印“—”，不拿 0 冒充“不知道”。
- (NSString *)historyTextAtMetric:(NSInteger)m row:(NSInteger)r {
    if (m < 0 || m > DeskMonitorMetricGPU || r < 0 || r >= kMonitorRowsPerQuadrant) return @"—";
    if (_cellCov[m][r] <= 0) return @"—";
    if (m == DeskMonitorMetricNetwork) return MonBytesText(_cellTotal[m][r]);
    double avg = _cellAvg[m][r];
    switch (m) {
        case DeskMonitorMetricCPU: {
            double share = MonCpuShare(avg);
            if (share > 0 && share < 0.05) return @"<0.1%";
            return [NSString stringWithFormat:@"%.1f%%", share];
        }
        case DeskMonitorMetricMemory:
            if (avg >= 1073741824.0) return [NSString stringWithFormat:@"%.1fG", avg / 1073741824.0];
            if (avg >= 1048576.0) return [NSString stringWithFormat:@"%.0fM", avg / 1048576.0];
            return [NSString stringWithFormat:@"%.0fK", MAX(0.0, avg) / 1024.0];
        case DeskMonitorMetricEnergy:
            if (_energyTotal12h <= 0) return @"—";
            return [NSString stringWithFormat:@"%.0f%%", MonShare(avg, _energyTotal12h)];
        case DeskMonitorMetricGPU:
            if (avg > 0 && avg < 0.05) return @"<0.1%";
            return [NSString stringWithFormat:@"%.1f%%", MAX(0.0, MIN(100.0, avg))];
        default:
            return @"—";
    }
}

- (NSString *)valueTextFor:(DeskProc *)p metric:(NSInteger)m {
    switch (m) {
        // 每行也得带单位，而且必须和榜头同一把尺。
        // CPU 行原来印"占一个核的 20.2%"、榜头印"各核加起来"，两个分母并排 ——
        // 用户看不出该拿哪个当"总量"。现在两处都是占整机（满值 100%）。
        case DeskMonitorMetricCPU: {
            // -1 是"这一拍还没有上一拍可比"的哨兵（procs.m 里首拍/间隔过短就置它）。
            // 把它当成百分比印出去会得到"-1.0%"——负的百分比。未知就是未知，印"—"。
            if (p.cpu < 0) return @"—";
            double share = MonCpuShare(p.cpu);
            // 换成占整机后数值会变得很小：机器占用 0.04% 四舍五入就是 "0.0%"，
            // 那是假零（真 idle 的进程和"小到看不见"在屏上长得一样）。宁可印 "<0.1%"。
            if (share > 0 && share < 0.05) return @"<0.1%";
            return [NSString stringWithFormat:@"%.1f%%", share];
        }
        case DeskMonitorMetricMemory: {
            // 榜头是 1024³ 的 GiB，行内也必须用同一进制；单位进制写在榜头「内存 GiB」上。
            // 小于 1 MiB 的进程印 K，不把 500KB 四舍五入成假零 "0M"。
            if (p.mem >= 1073741824.0)
                return [NSString stringWithFormat:@"%.1fG", p.mem / 1073741824.0];
            if (p.mem >= 1048576.0)
                return [NSString stringWithFormat:@"%.0fM", p.mem / 1048576.0];
            return [NSString stringWithFormat:@"%.0fK", MAX(0.0, p.mem) / 1024.0];
        }
        // 能耗每行原来是裸的分（用户撞上的就是那个 "191"）—— 单位是我按
        // "CPU% + 唤醒次数×0.08" 造的，绝对值没有任何人能解读。换成占比：分母就是
        // 榜头"前4名占可读进程 xx%"用的同一个 _energyTotal（同一次循环算的，不留第二套真相）。
        // p.energy < 0 是哨兵：MonShare 会把负值当 0，那就是假零 —— 印"—"。
        case DeskMonitorMetricEnergy: return p.energy < 0 ? @"—"
            : [NSString stringWithFormat:@"%.0f%%", MonShare(p.energy, _energyTotal)];
        case DeskMonitorMetricGPU:
            if (p.gpu < 0) return @"—";
            return [NSString stringWithFormat:@"%.1f%%", MAX(0.0, MIN(100.0, p.gpu))];
        // 行内现在是每进程收发速率；连接数在悬停气泡的 pid 行里。
        default: {
            if (p.netInRate < 0 || p.netOutRate < 0) return @"—";
            return [NSString stringWithFormat:@"↓%@ ↑%@",
                    MonRateText(p.netInRate), MonRateText(p.netOutRate)];
        }
    }
}

// 四个指标图标全用线条画，不引外部图形：芯片 / 两条内存 / 闪电 / 上下行
- (void)drawMetricIcon:(NSInteger)m in:(NSRect)r {
    NSColor *c = MonMetricColor(m);
    // 告警时图标跟着亮一下，和灯同相位
    if ([self metricAlerting:m]) {
        double ab = [self alertBreath];
        NSColor *ac = ([self totalStateForMetric:m] == DeskTotalVeryHigh) ? _pal.crit : _pal.high;
        NSShadow *sh = [[NSShadow alloc] init];
        sh.shadowColor = [ac colorWithAlphaComponent:0.25 + 0.50 * ab];
        sh.shadowBlurRadius = 6.0;
        sh.shadowOffset = NSMakeSize(0, 0);
        [sh set];
    }
    [c set];
    NSBezierPath *p = [NSBezierPath bezierPath];
    p.lineWidth = 1.3;
    switch (m) {
        case DeskMonitorMetricCPU: {
            NSRect body = NSInsetRect(r, 1.5, 1.5);
            [[NSBezierPath bezierPathWithRoundedRect:body xRadius:2 yRadius:2] stroke];
            [MC(255, 255, 255, 0.95) setFill];
            [NSBezierPath fillRect:NSMakeRect(NSMidX(r) - 1.5, NSMidY(r) - 1.5, 3, 3)];
            break;
        }
        case DeskMonitorMetricMemory:
            [NSBezierPath fillRect:NSMakeRect(NSMinX(r), NSMinY(r) + 2, NSWidth(r), 2.2)];
            [MC(134, 224, 191, 0.6) setFill];
            [NSBezierPath fillRect:NSMakeRect(NSMinX(r), NSMaxY(r) - 4.2, NSWidth(r), 2.2)];
            break;
        case DeskMonitorMetricGPU: {
            NSRect body = NSInsetRect(r, 1.5, 1.5);
            [[NSBezierPath bezierPathWithRoundedRect:body xRadius:2 yRadius:2] stroke];
            [MC(255, 213, 224, 0.95) setFill];
            [p moveToPoint:NSMakePoint(NSMidX(r) + 1, NSMinY(r) + 1)];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 3.5, NSMidY(r) + 1)];
            [p lineToPoint:NSMakePoint(NSMidX(r) - 0.5, NSMidY(r) + 1)];
            [p lineToPoint:NSMakePoint(NSMidX(r) - 1, NSMaxY(r) - 1)];
            [p lineToPoint:NSMakePoint(NSMaxX(r) - 3.5, NSMidY(r) - 1)];
            [p lineToPoint:NSMakePoint(NSMidX(r) + 0.5, NSMidY(r) - 1)];
            [p closePath];
            [p fill];
            break;
        }
        case DeskMonitorMetricEnergy: {
            [p moveToPoint:NSMakePoint(NSMinX(r) + 6, NSMinY(r))];
            [p lineToPoint:NSMakePoint(NSMaxX(r), NSMinY(r))];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 5.6, NSMidY(r) + 1)];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 8.6, NSMidY(r) + 1)];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 2.4, NSMaxY(r))];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 4.2, NSMidY(r))];
            [p lineToPoint:NSMakePoint(NSMinX(r) + 1, NSMidY(r))];
            [p closePath];
            [p fill];
            break;
        }
        default: {
            NSBezierPath *up = [NSBezierPath bezierPath];
            [up moveToPoint:NSMakePoint(NSMinX(r) + 1, NSMidY(r) + 1)];
            [up lineToPoint:NSMakePoint(NSMinX(r) + 4.4, NSMinY(r))];
            [up lineToPoint:NSMakePoint(NSMinX(r) + 7.8, NSMidY(r) + 1)];
            up.lineWidth = 1.4;
            [up stroke];
            NSBezierPath *dn = [NSBezierPath bezierPath];
            [dn moveToPoint:NSMakePoint(NSMinX(r) + 1, NSMidY(r) + 2)];
            [dn lineToPoint:NSMakePoint(NSMaxX(r) - 4.4, NSMaxY(r))];
            [dn lineToPoint:NSMakePoint(NSMaxX(r) - 1, NSMidY(r) + 2)];
            [MC(180, 164, 255, 0.75) set];
            [dn stroke];
            break;
        }
    }
}

#pragma mark - 调角模式

+ (NSSize)cardSizeCompact:(BOOL)compact { return MonCardSize(compact, NO, NO); }

+ (NSSize)cardSizeCompact:(BOOL)compact vertical:(BOOL)vertical {
    return MonCardSize(compact, vertical, NO);
}

+ (NSSize)cardSizeCompact:(BOOL)compact vertical:(BOOL)vertical gpu:(BOOL)gpu {
    return MonCardSize(compact, vertical, gpu);
}

+ (NSSize)windowSizeWarped:(BOOL)warped {
    return [self windowSizeWarped:warped compact:NO];
}

+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact {
    return [self windowSizeWarped:warped compact:compact vertical:NO];
}

+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact vertical:(BOOL)vertical {
    return [self windowSizeWarped:warped compact:compact vertical:vertical gpu:NO];
}

+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact vertical:(BOOL)vertical gpu:(BOOL)gpu {
    NSSize card = MonCardSize(compact, vertical, gpu);
    return warped ? DeskQuadCanvasSize(card) : card;
}

- (DeskQuadOffsets)quadOffsets { return _quadOffsets; }
- (void)setQuadOffsets:(DeskQuadOffsets)o { _quadOffsets = o; [self syncWarp]; }
- (BOOL)editing { return _editing; }
- (void)setEditing:(BOOL)e { if (e == _editing) return; _editing = e; [self syncWarp]; }

- (DeskQuad)currentQuad {
    return DeskQuadFromOffsets([self cardSize], _quadOffsets);
}
- (BOOL)isWarped { return !DeskQuadOffsetsIsZero(_quadOffsets) || _editing; }

- (void)syncWarp {
    if (!self.isWarped) {
        _flatSource = nil; _flatHost = nil; _flatRep = nil;
        [self setNeedsDisplay:YES];
        return;
    }
    if (!_flatHost) {
        NSSize card = [self cardSize];
        NSRect inner = NSMakeRect(0, 0, card.width, card.height);
        _flatHost = [[NSWindow alloc] initWithContentRect:inner
                                               styleMask:NSWindowStyleMaskBorderless
                                                 backing:NSBackingStoreBuffered defer:NO];
        [_flatHost setBackgroundColor:[NSColor clearColor]];
        _flatHost.opaque = NO;
        _flatSource = [[DeskMonitorView alloc] initWithFrame:inner];
        _flatSource.compact = _compact;
        _flatSource.vertical = _vertical;
        _flatSource.showGPU = _showGPU;
        _flatSource.totalGPU = _totalGPU;
        _flatSource.gpuName = _gpuName;
        _flatSource.gpuCores = _gpuCores;
        _flatSource.gpuMemInUse = _gpuMemInUse;
        _flatSource.gpuMemAlloc = _gpuMemAlloc;
        _flatSource.autoresizingMask = NSViewNotSizable;   // 别跟着宿主窗口被撑开
        _flatHost.contentView = _flatSource;               // 从不上屏，只当渲染素材
    }
    _flatDirty = YES;
    [self setNeedsDisplay:YES];
}

// 素材源只要"这一拍该画什么"，不要动画过程：数据、总量、榜头读数原样搬过去，
// 缓动值直接钉到目标。监视器是"只画不采"，所以搬的就是这几个口。
- (void)takeSnapshotFrom:(DeskMonitorView *)src {
    _totalCPU = src->_totalCPU; _cpuTemp = src->_cpuTemp;
    _totalMemUsed = src->_totalMemUsed; _totalMemPhys = src->_totalMemPhys;
    _totalEnergy = src->_totalEnergy;
    _totalNetRecv = src->_totalNetRecv; _totalNetSend = src->_totalNetSend;
    _netInterface = src->_netInterface;
    _netAddress = src->_netAddress;
    _netIsWiFi = src->_netIsWiFi;
    _netUsage = src->_netUsage;
    _energyAverage24h = src->_energyAverage24h;
    _energyAverageCovered24h = src->_energyAverageCovered24h;
    _totalConfig = src->_totalConfig;
    _showTotals = src->_showTotals;
    _totalGPU = src->_totalGPU;
    _gpuName = src->_gpuName; _gpuCores = src->_gpuCores;
    _gpuMemInUse = src->_gpuMemInUse; _gpuMemAlloc = src->_gpuMemAlloc;
    // 能耗分母不在这份清单里，是故意的：下面那句 updateRows: 会拿 src->_all 重算一遍
    // _energyTotal / _topShare，再显式搬一次就是给同一个数留第二个来源。
    // 负向对照量过：把 `_energyTotal = src->_energyTotal` 加回来再删掉，215 条断言一条不动。
    [self updateRows:src->_all];
    for (int m = 0; m < 5; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++) { _cellAvg[m][r] = src->_cellAvg[m][r];
                                                            _cellCov[m][r] = src->_cellCov[m][r]; }
    for (int m = 0; m < 5; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++) _cellTotal[m][r] = src->_cellTotal[m][r];
    // 必须在这里显式钉一次：updateRows: 末尾那个 snap 走的是"我自己 isWarped"，而素材源
    // 自己从没变形（它就是张正的），于是条子会停在 0 —— 实机烘出来就是只有灰轨道没进度条
    for (int m = 0; m < 4; m++)
        for (int r = 0; r < kMonitorRowsPerQuadrant; r++) _cellFrac[m][r] = _cellTarget[m][r];
}

- (void)refreshFlat {
    if (!_flatSource) return;
    [_flatSource takeSnapshotFrom:self];
    // 宿主窗口只当"素材画板"，尺寸必须始终等于卡片本体：一旦跟外窗一样大，
    // contentView 会被自动撑开，底板铺满而内容缩在左上角
    NSRect wf = self.window.frame;
    NSSize card = [self cardSize];
    [_flatHost setFrame:NSMakeRect(NSMidX(wf) - card.width / 2.0,
                                   NSMidY(wf) - card.height / 2.0,
                                   card.width, card.height) display:NO];
    NSRect src = NSMakeRect(0, 0, card.width, card.height);
    _flatSource.frame = src;
    NSBitmapImageRep *rep = [_flatSource bitmapImageRepForCachingDisplayInRect:src];
    [_flatSource cacheDisplayInRect:src toBitmapImageRep:rep];
    _flatRep = rep;
    _flatDirty = NO;
}

- (NSBitmapImageRep *)bakedFlatBitmap {
    [self syncWarp];
    [self refreshFlat];
    return _flatRep;
}

- (DeskMonitorView *)flatSourceForVerify {
    [self syncWarp];
    [self refreshFlat];
    return _flatSource;
}

// 拖一个角：把该角挪到画布坐标 p，再夹回画布内。单独拆出来是因为真实拖拽在这台机器上
// 没法用合成事件驱动（没有辅助功能权限），这段得能被直接断言，而不是靠"看起来对"。
- (void)dragCorner:(NSInteger)corner toCanvasPoint:(NSPoint)p {
    if (corner < 0 || corner > 3) return;
    DeskQuad q = self.currentQuad;
    NSPoint *pts[4] = { &q.tl, &q.tr, &q.br, &q.bl };
    *pts[corner] = p;
    NSSize card = [self cardSize];
    _quadOffsets = DeskQuadOffsetsClamp(DeskQuadOffsetsFromQuad(q, card), card);
}

- (NSPoint)canvasPointFromEvent:(NSEvent *)e {
    NSPoint p = [self convertPoint:e.locationInWindow fromView:nil];
    return NSMakePoint(p.x, self.bounds.size.height - p.y);   // quad 用 y 朝上
}

- (NSRect)resetButtonRect {
    const CGFloat w = 64, h = 22;
    CGFloat bottom = kDeskQuadPad + [self cardSize].height;   // 翻转坐标下卡片下边缘
    return NSMakeRect(round(NSMidX(self.bounds) - w / 2.0),
                      round(bottom + (kDeskQuadPad - h) / 2.0), w, h);
}

- (void)drawHandles {
    DeskQuad q = self.currentQuad;
    NSPoint pts[4] = { q.tl, q.tr, q.br, q.bl };
    NSPoint vp[4];
    for (int i = 0; i < 4; i++) vp[i] = NSMakePoint(pts[i].x, self.bounds.size.height - pts[i].y);
    NSBezierPath *edge = [NSBezierPath bezierPath];
    [edge moveToPoint:vp[0]];
    for (int i = 1; i < 4; i++) [edge lineToPoint:vp[i]];
    [edge closePath];
    edge.lineWidth = 1.0;
    [MC(90, 230, 255, 0.38) setStroke];
    [edge stroke];
    for (int i = 0; i < 4; i++) {
        NSRect knob = NSMakeRect(vp[i].x - 5, vp[i].y - 5, 10, 10);
        [[NSColor colorWithWhite:1.0 alpha:0.92] setFill];
        [[NSBezierPath bezierPathWithRect:knob] fill];
        [MC(90, 230, 255, 1.0) setStroke];
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(knob, -0.5, -0.5)];
        ring.lineWidth = 1.0;
        [ring stroke];
    }
    NSRect btn = [self resetButtonRect];
    NSBezierPath *pill = [NSBezierPath bezierPathWithRoundedRect:btn
                                                         xRadius:btn.size.height / 2
                                                        yRadius:btn.size.height / 2];
    [MC(90, 230, 255, 0.18) setFill];
    [pill fill];
    pill.lineWidth = 1.0;
    [MC(90, 230, 255, 0.5) setStroke];
    [pill stroke];
    NSDictionary *ta = @{NSFontAttributeName: MonText(10.5),
                         NSForegroundColorAttributeName: MC(190, 240, 255, 0.9)};
    NSString *lab = @"复位角点";
    NSSize ts = [lab sizeWithAttributes:ta];
    [lab drawAtPoint:NSMakePoint(NSMidX(btn) - ts.width / 2.0,
                                 NSMidY(btn) - ts.height / 2.0) withAttributes:ta];
}

// 调角时整条鼠标轨迹只用来拖角。命中测试按未变形的矩形算，所以变形态下悬停是关掉的
// （用户已确认这个取舍）—— 恢复成正的，悬停和双击看原生活动监视器都回来。
// 返回值 = 这一帧归不归调角。没命中角点也没命中复位按钮就交回窗口拖动。
// 原来这里在 _editing 下无条件
// return，一进调角模式整块组件就拖不动 —— 这是个真 bug，但**不是用户报"拖不动"的已证原因**：
// 日志里从来没有一条活动监视器的调角开关，他没进过这个模式。别把它写成"已找到根因"。
- (BOOL)trackCornerDrag:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(p, [self resetButtonRect])) {
        _quadOffsets = DeskQuadOffsetsZero();
        [self syncWarp];
        if (self.onQuadEdit) self.onQuadEdit(_quadOffsets);
        if (self.onGeometryChange) self.onGeometryChange();
        return YES;
    }
    // 只记角号，位移交给 mouseDragged:、提交交给 mouseUp:。
    // 原来这里也开着一个 8 秒模态循环，和窗口拖那处是同一个写法，一起统一掉。
    _dragCorner = DeskQuadHitTest(self.currentQuad, [self canvasPointFromEvent:event], 16.0);
    return _dragCorner >= 0;
}

#pragma mark - 交互

- (void)mouseMoved:(NSEvent *)event {
    if (self.isWarped) return;   // 变形时不响应悬停：见 -trackCornerDrag: 那段的说明
    // 按住拖动期间不许弹悬停浮层：那是在鼠标按下时把**另一块窗口**顶上来，
    // 拖拽会话正归本窗口所有，这时候动别的窗口没有道理，也正是上面那条 tracking area
    // 注释里被怀疑的行为。松手后鼠标再动一下就恢复正常悬停。
    if (_dragging || _dragCorner >= 0) return;
    [self moveHoverFromEvent:event];
}
- (void)mouseExited:(NSEvent *)event {
    if (_hoverRow >= 0) { _hoverMetric = _hoverRow = -1; _hover = NSZeroRect;
        if (self.onHover) self.onHover(-1, NSZeroRect, -1, 0, 0);
        [self setNeedsDisplay:YES]; }
}

- (void)moveHoverFromEvent:(NSEvent *)event {
    NSInteger metric = -1;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self hitTestRowAt:p in:self.bounds metric:&metric];
    if (row == _hoverRow && metric == _hoverMetric) return;
    _hoverRow = row; _hoverMetric = metric;
    _hover = row < 0 ? NSZeroRect : [self rowRectAtMetric:metric row:row in:self.bounds];
    if (self.onHover) {
        pid_t pid = row < 0 ? -1 : [self pidAtMetric:metric row:row];
        self.onHover(pid, row < 0 ? NSZeroRect : [self convertRect:_hover toView:nil],
                     metric, row < 0 ? 0 : _cellAvg[metric][row], row < 0 ? 0 : _cellCov[metric][row]);
    }
    [self setNeedsDisplay:YES];
}

- (void)mouseDown:(NSEvent *)event {
    NSWindow *w = self.window;
    if (!w) return;
    // 这条日志是"拖不动"的唯一判据，所以必须打在**任何提前 return 之前**：
    // 有这行 = 事件送到了视图，问题在算法；没这行 = 事件根本没到，问题在层序/吃点击的窗口。
    // 我这侧没有辅助功能权限，动不了真光标，只能靠这一行把两种情况分开。
    if (self.onLog) {
        // App 活不活、这块窗口是不是 key，是"拖拽事件送不送得到"最可能的开关：
        // 卡片拖得动而监视器拖不动，静态属性已经全部比对过是一样的，
        // 那就只剩"点它那一刻的状态"不同。这一行把那个状态也记下来。
        self.onLog([NSString stringWithFormat:@"按下：调角=%d 变形=%d 双击=%ld App激活=%d 本窗key=%d 窗原点(%.0f,%.0f)",
                    _editing, self.isWarped, (long)event.clickCount,
                    [NSApp isActive], w.isKeyWindow,
                    w.frame.origin.x, w.frame.origin.y]);
    }
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (_editing && [self trackCornerDrag:event]) return;
    NSInteger metric = -1;
    NSInteger row = [self hitTestRowAt:p in:self.bounds metric:&metric];
    if (row >= 0 && event.clickCount >= 2 && !self.isWarped) {
        // 双击 = 在原生活动监视器里看这个进程。组件只做入口，不重造一个 AM
        pid_t pid = [self pidAtMetric:metric row:row];
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSURL *am = [NSURL fileURLWithPath:@"/System/Applications/Utilities/Activity Monitor.app"];
        [ws openURLs:@[am] withApplicationAtURL:am
             configuration:[NSWorkspaceOpenConfiguration configuration]
       completionHandler:^(NSRunningApplication *app, NSError *err) { if (err) return; (void)pid; }];
        if (self.onLog) self.onLog([NSString stringWithFormat:@"打开活动监视器看 pid %d", (int)pid]);
        return;
    }
    // 三段式和卡片面板一致（那块能拖，是现成先例）。
    // 但"拖不动"的根因到现在**都还没有被证实过**，三条嫌疑全被我自己证伪或削弱了：
    // ① 模态循环：装回旧写法跑合成事件，计时断言照样 0.000s 通过，抓不到；
    // ② 遮挡：tools/probe_clickcatcher.m 量到三块组件被同一批窗口（Dock 的 layer=20 全屏窗
    //    + 远程桌面的 INT32 覆盖层）100% 压着，而卡片照样拖得动 —— 覆盖相等不是差别；
    // ③ 调角模式里 mouseDown 无条件 return：那是个真 bug（已修），但日志里从来没有一条
    //    活动监视器的调角开关，用户没进过那个模式。
    // 三段式和卡片面板一致（那块能拖，是现成先例）：mouseDown 只登记起点，
    // 挪窗一律发生在 mouseDragged: 里，由我们自己按 [NSEvent mouseLocation] 算。
    // 这里**不再**调用 performWindowDragWithEvent: ——全项目只有本视图调过它，而那两块
    // 不调、照样拖得动（不对称检验通过的唯一候选）。它会就地跑 AppKit 自己的事件会话，
    // 把 mouseDragged 从我们视图里吞掉；而桌面图标层的非 key 窗它又搬不动，
    // 两头同时落空，表现就是"按住一点动静都没有"。
    if (self.locked) return;   // 全局锁定：按下照样记日志、双击照样开 AM，只是不挪窗
    _dragging = YES;
    _dragLogged = NO;
    _dragStartMouse = NSEvent.mouseLocation;
    _frameAtDragStart = w.frame;
    [self setNeedsDisplay:YES];
}

- (void)mouseDragged:(NSEvent *)event {
    if (_dragCorner >= 0) {
        [self dragCorner:_dragCorner toCanvasPoint:[self canvasPointFromEvent:event]];
        _flatDirty = YES;
        [self refreshFlat];
        [self setNeedsDisplay:YES];
        if (self.onGeometryChange) self.onGeometryChange();
        return;
    }
    if (!_dragging) return;
    // 只记第一次拖拽事件：这台机器没有辅助功能权限、我没法自己拖，所以留一条证据链 ——
    // 万一还是拖不动，日志能立刻区分"事件根本没送到视图"和"送到了但算错了"
    if (!_dragLogged) {
        _dragLogged = YES;
        if (self.onLog) self.onLog([NSString stringWithFormat:@"收到拖拽事件，开始挪窗"]);
    }
    NSPoint now = NSEvent.mouseLocation;
    [self dragWindowToMouse:now];
    // 这条 trace 把"拖得动"量成了事实（逐帧记录光标和窗口原点）。
    // 监视器一条都没有过 —— 补上，用户试一次就能看出断在哪一环：
    // 有"按下"没"收到拖拽" = 拖拽事件根本没到；有"拖动中"但窗口原点不动 = 算错了；
    // 原点跟着动了但"松手"后回到原位 = 摆位被别处重新应用了一次。
    if (++_dragTraceTick % 8 == 0 && self.onLog) {
        NSRect f = self.window.frame;
        self.onLog([NSString stringWithFormat:@"拖动中 光标(%.0f,%.0f) 窗口原点(%.0f,%.0f)",
                    now.x, now.y, f.origin.x, f.origin.y]);
    }
}

- (void)dragWindowToMouse:(NSPoint)mouseNow {
    NSWindow *w = self.window;
    if (!w) return;
    // 原来这里用 `setFrame:display:animate:NO`，拖动时连续调用会走"帧变更事务"路径：
    // 一次变更还在飞行中时，后续调用会被合并/忽略，
    // 而拖动正是每秒几十次的连续调用 —— 单次调用我的断言照样过，只有真鼠标的连续流才暴露它。
    // 这是代码里剩下的最后一处不对称，所以先对齐到能用的先例上。
    // **别把它写成"已证根因"**：负向对照量过，把这一行换回 `setFrame:display:animate:NO`，
    // 216 条断言一条都不动 —— 校验 CLI 里没有真窗口服务器事务，这条差异只有真鼠标能判。
    // 判据在日志里：拖动过程有没有「拖动中 光标… 窗口原点…」，原点跟不跟得上光标。
    [w setFrameOrigin:DeskDragFrame(_frameAtDragStart, _dragStartMouse, mouseNow).origin];
}

- (void)mouseUp:(NSEvent *)event {
    if (_dragCorner >= 0) {
        _dragCorner = -1;
        if (self.onQuadEdit) self.onQuadEdit(_quadOffsets);      // 松手才落盘，拖的过程中不写
        if (self.onGeometryChange) self.onGeometryChange();
        return;
    }
    // 点告警徽章 = 想看这指标的解读（弹层是点出来的，不是报警自己冒出来的）。
    // _dragTraceTick == 0 表示这一下没拖过 —— 是点击，不是拖动。
    if (_dragTraceTick == 0) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        NSInteger m = [self alertMetricAtPoint:p];
        if (m >= 0) {
            _dragging = NO;
            if (self.onLog) self.onLog([NSString stringWithFormat:@"点告警徽章 %ld", (long)m]);
            if (self.onAlertTap) self.onAlertTap(m);
            return;
        }
    }
    if (!_dragging) return;
    _dragging = NO;
    if (self.onUserMove) self.onUserMove();   // 只有这条路径是"用户亲手拖过"
    if (self.onLog) {
        NSRect f = self.window.frame;
        self.onLog([NSString stringWithFormat:@"松手 位移(%+.0f,%+.0f) 拖了 %ld 帧 窗口原点(%.0f,%.0f)",
                    f.origin.x - _frameAtDragStart.origin.x,
                    f.origin.y - _frameAtDragStart.origin.y,
                    (long)_dragTraceTick, f.origin.x, f.origin.y]);
    }
    [self setNeedsDisplay:YES];
}

@end

#pragma mark - 悬停详情浮层

const NSSize kDeskMonitorHoverSize = { 240.0, 192.0 };

static NSString *MonUptime(long long startedAt) {
    if (startedAt <= 0) return @"—";
    double ago = [[NSDate date] timeIntervalSince1970] - (double)startedAt;
    if (ago < 90) return [NSString stringWithFormat:@"已运行 %.0f 秒", ago];
    if (ago < 5400) return [NSString stringWithFormat:@"已运行 %.0f 分钟", ago / 60.0];
    if (ago < 172800) return [NSString stringWithFormat:@"已运行 %.1f 小时", ago / 3600.0];
    return [NSString stringWithFormat:@"已运行 %.0f 天", ago / 86400.0];
}

// 多行文字（介绍、出处）都要用到；单行 MonStr 不够。
static void MonPara(NSString *s, NSRect r, NSFont *f, NSColor *c, NSLineBreakMode mode) {
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineBreakMode = mode;
    [s drawWithRect:r
            options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine
         attributes:@{NSFontAttributeName: f,
                      NSForegroundColorAttributeName: c,
                      NSParagraphStyleAttributeName: ps}];
}

static CGFloat MonLineHeight(NSFont *f) {
    return ceil(f.ascender - f.descender + f.leading);
}

@implementation DeskMonitorHoverView {
    NSFont *_nameFont, *_metaFont, *_labelFont, *_valueFont, *_introFont, *_originFont;
}

- (NSString *)historyText {
    return MonHistText(_histMetric, _histAvg, _histCovered, self.histEnergyTotal);
}

- (NSString *)historyFoot {
    if (_histMetric == DeskMonitorMetricNetwork) {
        if (_histTotal >= 0) {
            return [NSString stringWithFormat:@"12h 累计 %@ · 双击看原生活动监视器",
                                              MonBytesText(_histTotal)];
        }
        return @"流量=当前收发速率 · 连接数见上行 · 双击看原生活动监视器";
    }
    if (_histMetric == DeskMonitorMetricGPU) {
        NSString *mem = (_gpuMemInUse >= 0 && _gpuMemAlloc > 0)
            ? [NSString stringWithFormat:@"系统 GPU 内存 %.1f/%.1fG · ",
                                         _gpuMemInUse / 1073741824.0, _gpuMemAlloc / 1073741824.0]
            : @"";
        return _histCovered > 0 && _histCovered < kDeskHistoryWindow * 0.98
            ? [NSString stringWithFormat:@"%@12h GPU 平均基于已记录的 %.1f 小时 · 双击看原生活动监视器",
                                          mem, _histCovered / 3600.0]
            : [NSString stringWithFormat:@"%@12h GPU 平均 = 过去 12 小时 · 双击看原生活动监视器", mem];
    }
    return _histCovered > 0 && _histCovered < kDeskHistoryWindow * 0.98
        ? [NSString stringWithFormat:@"12h 平均基于已记录的 %.1f 小时 · 双击看原生活动监视器",
                                      _histCovered / 3600.0]
        : @"12h 平均 = 过去 12 小时 · 双击看原生活动监视器";
}

- (instancetype)initWithFrame:(NSRect)f {
    if ((self = [super initWithFrame:f])) {
        _nameFont = MonSemibold(11.5);
        _metaFont = MonNum(9.0, NSFontWeightRegular);
        _labelFont = MonText(9.5);
        _valueFont = MonNum(11.0, NSFontWeightBold);
        // 介绍是要读的正文，字号不能跟着 pid 那行一起缩；出处只是补充，才用 8.5。
        _introFont = MonText(9.5);
        _originFont = MonReg(8.5);
        _histTotal = -1;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }

- (NSInteger)introLineCount {
    if (!_intro.length) return 0;
    NSMutableParagraphStyle *ps = [[NSMutableParagraphStyle alloc] init];
    ps.lineBreakMode = NSLineBreakByWordWrapping;
    CGFloat w = NSWidth(self.bounds) - 20.0;
    if (w <= 0) return 1;
    NSRect r = [_intro boundingRectWithSize:NSMakeSize(w, CGFLOAT_MAX)
                                    options:NSStringDrawingUsesLineFragmentOrigin
                                 attributes:@{NSFontAttributeName: _introFont,
                                              NSParagraphStyleAttributeName: ps}];
    CGFloat lh = MonLineHeight(_introFont);
    NSInteger n = lh > 0 ? (NSInteger)llround(r.size.height / lh) : 1;
    return MIN(2, MAX(1, n));
}

// 12h 读数必须和这一行的即时值同一单位，否则并排放着还是看不懂
static NSString *MonHistText(NSInteger metric, double avg, double covered, double energyTotal) {
    if (covered <= 0) return nil;
    switch (metric) {
        // 12h 平均必须和这一行当前值同一把尺，否则并排放着还是看不懂。
        // CPU 存的是单核百分点，屏上现在统一印占整机，这里跟着换算。
        case DeskMonitorMetricCPU: return [NSString stringWithFormat:@"12h %.1f%%", MonCpuShare(avg)];
        case DeskMonitorMetricMemory: {
            // 和行内、榜头同一进制（1024³）。单位写全，悬停里的 12h 值和当前值才是一把尺。
            if (avg >= 1073741824.0)
                return [NSString stringWithFormat:@"12h %.1f GiB", avg / 1073741824.0];
            if (avg >= 1048576.0)
                return [NSString stringWithFormat:@"12h %.0f MiB", avg / 1048576.0];
            return [NSString stringWithFormat:@"12h %.0f KiB", MAX(0.0, avg) / 1024.0];
        }
        case DeskMonitorMetricEnergy:
            // 分母是整机 12h 平均瓦，和分子（这个进程 12h 平均瓦）同源同窗口。
            // 没喂进来就宁可空着：印个 "12h 0%" 是假数据，比不印更糟
            if (energyTotal <= 0) return nil;
            return [NSString stringWithFormat:@"12h %.0f%%", MonShare(avg, energyTotal)];
        case DeskMonitorMetricNetwork: return [NSString stringWithFormat:@"12h %@/s", MonRateText(avg)];
        case DeskMonitorMetricGPU:
            return [NSString stringWithFormat:@"12h %.1f%%", MAX(0.0, MIN(100.0, avg))];
        default: return nil;
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    NSRect b = self.bounds;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:b xRadius:11.0 yRadius:11.0];
    [MC(4, 18, 36, 0.86) setFill];
    [bg fill];
    bg.lineWidth = 1.0;
    [MC(255, 255, 255, 0.14) setStroke];
    [bg stroke];

    CGFloat x = 10.0, y = 9.0;
    MonStr(_procName.length ? _procName : @"—", NSMakePoint(x, y), _nameFont, MonBubbleInk(), NO);
    y += 16.0;
    MonStr([NSString stringWithFormat:@"pid %d · uid %ld · %@ · %@", (int)_pid, (long)_uid,
            _sockets >= 0 ? [NSString stringWithFormat:@"%ld 条连接", (long)_sockets] : @"连接 —",
            MonUptime(_startedAt)], NSMakePoint(x, y), _metaFont, MC(255, 255, 255, 0.55), NO);
    y += 16.0;

    // 进程介绍：这行是用户要的「这个进程是干什么的」。最多两行，多出来的用省略号收掉，
    // 保证气泡高度固定、不会因为某条介绍长就压到屏幕上沿。
    CGFloat innerW = NSWidth(b) - 2 * x;
    if (_intro.length) {
        NSInteger lines = [self introLineCount];
        CGFloat h = MonLineHeight(_introFont) * lines;
        MonPara(_intro, NSMakeRect(x, y, innerW, h), _introFont,
                MC(228, 238, 248, 0.88), NSLineBreakByWordWrapping);
        y += h;
    }
    if (_origin.length) {
        MonPara(_origin, NSMakeRect(x, y + 1, innerW, MonLineHeight(_originFont)), _originFont,
                MC(255, 255, 255, 0.46), NSLineBreakByTruncatingMiddle);
        y += MonLineHeight(_originFont) + 1;
    }
    y += 6.0;

    struct { NSString *label; double v; NSInteger metric; NSString *text; } lines[5];
    NSInteger nLines = 0;
    if (_histMetric == DeskMonitorMetricGPU) {
        lines[nLines++] = (typeof(lines[0])){ @"GPU", _gpu, DeskMonitorMetricGPU,
            _gpu < 0 ? @"—" : [NSString stringWithFormat:@"%.1f%%", MAX(0.0, MIN(100.0, _gpu))] };
    }
    lines[nLines++] = (typeof(lines[0])){ @"CPU", _cpu, DeskMonitorMetricCPU,
        _cpu < 0 ? @"—"
        : [NSString stringWithFormat:@"%.1f%%（单核 %.1f%%）", MonCpuShare(_cpu), _cpu] };
    lines[nLines++] = (typeof(lines[0])){ @"内存", _mem, DeskMonitorMetricMemory,
        _mem < 0 ? @"—"
        : _mem >= 1073741824.0 ? [NSString stringWithFormat:@"%.1f GiB", _mem / 1073741824.0]
        : _mem >= 1048576.0 ? [NSString stringWithFormat:@"%.0f MiB", _mem / 1048576.0]
                            : [NSString stringWithFormat:@"%.0f KiB", MAX(0.0, _mem) / 1024.0] };
    lines[nLines++] = (typeof(lines[0])){ @"能耗（占可读进程）", _energy, DeskMonitorMetricEnergy,
        (self.energyTotal > 0 && _energy >= 0)
        ? [NSString stringWithFormat:@"%.0f%%", MonShare(_energy, self.energyTotal)] : @"—" };
    if (_histMetric != DeskMonitorMetricGPU) {
        lines[nLines++] = (typeof(lines[0])){ @"网络·流量", (_netInRate + _netOutRate), DeskMonitorMetricNetwork,
            (_netInRate < 0 || _netOutRate < 0) ? @"—"
            : [NSString stringWithFormat:@"↓%@ ↑%@", MonRateText(_netInRate), MonRateText(_netOutRate)] };
    }
    for (NSInteger i = 0; i < nLines; i++) {
        y += 6.0;
        [[NSColor colorWithSRGBRed:0 green:0 blue:0 alpha:0] set];
        NSBezierPath *dot = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y + 2, 7, 7)
                                                            xRadius:2 yRadius:2];
        [MonMetricColor(lines[i].metric) setFill];
        [dot fill];
        MonStr(lines[i].label, NSMakePoint(x + 12, y), _labelFont, MC(255, 255, 255, 0.62), NO);
        MonStr(lines[i].text, NSMakePoint(NSMaxX(b) - 10 - MonWidth(lines[i].text, _valueFont), y - 1),
               _valueFont, MonBubbleInk(), NO);
        // 榜内那根淡条没有数字可读，精确值放这里 —— 用户报的就是"第二根线看不懂"。
        // 但只有**被悬停那一榜**有 12h 值：视图缓存的是"这一榜这一行"的格子，一个进程
        // 通常只出现在一榜里，拿同一个数去标另外三行就是假数据（实测错过一次：
        // histAvg=3.14 被内存行显示成 "12h 0M"、网络行显示成 "12h 3 个"）。
        NSString *hist = lines[i].metric == _histMetric
            ? MonHistText(lines[i].metric, _histAvg, _histCovered, self.histEnergyTotal) : nil;
        if (hist.length) {
            CGFloat hx = NSMaxX(b) - 10 - MonWidth(lines[i].text, _valueFont) - 8
                         - MonWidth(hist, _metaFont);
            MonStr(hist, NSMakePoint(hx, y), _metaFont, MC(255, 255, 255, 0.45), NO);
        }
        y += 12.0;
    }
    y += 6.0;
    NSBezierPath *sep = [NSBezierPath bezierPath];
    [sep moveToPoint:NSMakePoint(x, y)];
    [sep lineToPoint:NSMakePoint(NSMaxX(b) - x, y)];
    sep.lineWidth = 1.0;
    [MC(255, 255, 255, 0.10) setStroke];
    [sep stroke];
    y += 6.0;
    // 网络那一栏现在主值是流量，底行给 12h 累计；连接数在上面的 pid 行。
    MonStr([self historyFoot], NSMakePoint(x, y), MonText(9.0), MC(255, 255, 255, 0.55), NO);
}

@end

// 浮层摆位：见 monitor_view.h 里那份约定（纯函数，好断言）
NSRect DeskHoverBubbleRect(NSPoint mouse, NSSize size, NSRect visibleFrame) {
    const CGFloat gap = 12.0;
    CGFloat x = mouse.x - size.width - gap;            // 默认：鼠标左边
    CGFloat y = mouse.y - size.height / 2.0;           // 与鼠标齐平，不压住被悬停的那一行
    if (x < NSMinX(visibleFrame)) x = mouse.x + gap;   // 左边放不下就改放右边
    if (x + size.width > NSMaxX(visibleFrame)) x = NSMaxX(visibleFrame) - size.width;
    if (x < NSMinX(visibleFrame)) x = NSMinX(visibleFrame);
    if (y < NSMinY(visibleFrame)) y = NSMinY(visibleFrame);
    if (y + size.height > NSMaxY(visibleFrame)) y = NSMaxY(visibleFrame) - size.height;
    return NSMakeRect(round(x), round(y), size.width, size.height);
}
