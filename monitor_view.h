// 活动监视器组件：四榜并列（CPU / 内存 / 能耗 / 网络），每榜 4 个进程。
// 只画不采 —— 数据一律从 DeskProcsMonitor 拿，视图里绝不做系统调用。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "procs.h"
#import "history.h"
#import "net_usage.h"
#import "quad.h"

NS_ASSUME_NONNULL_BEGIN

@class DeskStats;

extern const CGFloat kMonitorViewWidth;
extern const CGFloat kMonitorViewHeight;
// 简略模式：和系统状态卡同尺寸，2×2 四格、每榜只留第 1 名。
extern const CGFloat kMonitorViewCompactWidth;
extern const CGFloat kMonitorViewCompactHeight;
// 竖排模式：四榜 1×4，每榜 1 名（消耗最高，2026-12-14 由 2 名改 1 名），288×570；网络卡额外加高 36pt。
// 加 GPU 榜是五卡 288×699；竖排 + 简略是 272×268 的四格 1×4。
extern const CGFloat kMonitorViewVerticalWidth;
extern const CGFloat kMonitorViewVerticalHeight;
extern const CGFloat kMonitorViewVerticalGPUHeight;
extern const CGFloat kMonitorViewVerticalCompactWidth;
extern const CGFloat kMonitorViewVerticalCompactHeight;
extern const NSInteger kMonitorRowsPerQuadrant;

typedef NS_ENUM(NSInteger, DeskMonitorMetric) {
    DeskMonitorMetricCPU = 0,
    DeskMonitorMetricMemory,
    DeskMonitorMetricEnergy,
    DeskMonitorMetricNetwork,
    DeskMonitorMetricGPU,      // 竖排第五张榜：只有 GPU 总量 + 消耗最高的 1 名进程
};

// 总量临界条配置：每指标两道临界（占分母百分比 0~100）+ 能耗/网络的参考分母。
// CPU 分母=整机 100，内存分母=物理内存，能耗分母=参考功率(瓦)，网络分母=参考带宽(字节/秒)。
// 默认 CPU 70/90 · 内存 75/90 · 能耗 60/85 · 网络 60/85；参考功率 30W、参考带宽 100Mbps。
typedef struct { double high, crit; } DeskMetricThreshold;
typedef struct {
    DeskMetricThreshold cpu, mem, energy, net;
    double refPower;       // 瓦
    double refBandwidth;   // 字节/秒
} DeskTotalConfig;
DeskTotalConfig DeskTotalConfigDefault(void);
NSString *DeskTotalConfigString(DeskTotalConfig c);
DeskTotalConfig DeskTotalConfigFromString(NSString *s);

typedef NS_ENUM(NSInteger, DeskTotalState) {
    DeskTotalNormal = 0, DeskTotalHigh, DeskTotalVeryHigh, DeskTotalUnknown,
};
// fraction < 0 = 未知（哨兵 -1，不印假 0）。纯函数，校验直接喂已知占比断言三态。
DeskTotalState DeskTotalStateForFraction(NSInteger metric, double fraction, DeskTotalConfig cfg);
// 该指标的两道临界（过高 / 很高，0~100 的百分比）。告警层要用它算「现在越了哪条线」，
// 单独开放一个口，别在别处抄一份阈值 —— 抄一份就会和菜单里改的阈值对不上。
DeskMetricThreshold DeskMetricThresholdForMetric(NSInteger metric, DeskTotalConfig cfg);
NSString *DeskTotalStateText(DeskTotalState state);
// 刻线数字：CPU/内存印百分比，能耗印瓦、网络印十进制 M，随参考分母换算。
NSString *DeskTotalTickText(NSInteger metric, double pct, DeskTotalConfig cfg);

@interface DeskMonitorView : NSView
// 系统总量（榜头读数）：CPU 是整机 0~100（榜头与每行同一把尺，都是占整机），内存是已用/物理字节。
// 网络榜头是系统收发速率，榜内每行是每进程收发速率；连接数在悬停气泡的 pid 行。
@property (nonatomic, assign) double totalCPU;
@property (nonatomic, assign) double cpuTemp;       // °C，<0 未知
@property (nonatomic, assign) double totalMemUsed;
@property (nonatomic, assign) double totalMemPhys;
@property (nonatomic, assign) double totalEnergy;
@property (nonatomic, assign) double energyAverage24h;       // 最新 24h 系统能耗平均（瓦）
@property (nonatomic, assign) double energyAverageCovered24h; // 24h 窗口内有效记录秒数，0 = 无历史
@property (nonatomic, assign) double totalNetRecv;   // 系统接收字节/秒，<0 未知
@property (nonatomic, assign) double totalNetSend;   // 系统发送字节/秒，<0 未知
@property (nonatomic, copy, nullable) NSString *netInterface;
@property (nonatomic, copy, nullable) NSString *netAddress;
@property (nonatomic, assign) BOOL netIsWiFi;
@property (nonatomic, assign) DeskNetUsageSnapshot netUsage;
@property (nonatomic, assign) double totalGPU;       // 0–100，<0 未知
@property (nonatomic, copy, nullable) NSString *gpuName;   // 「Apple M4 Pro」
@property (nonatomic, assign) NSInteger gpuCores;          // 0 = 未知
@property (nonatomic, assign) double gpuMemInUse;          // 字节，<0 未知（悬停用）
@property (nonatomic, assign) double gpuMemAlloc;          // 字节，<0 未知（悬停用）
// 卡尾磁盘容量子卡（44pt）：同一拍从 DeskStats 注入，读写首拍 -1 = 未知不印假 0。
@property (nonatomic, assign) double diskUsedBytes;
@property (nonatomic, assign) double diskTotalBytes;
@property (nonatomic, assign) double diskReadRate;    // 字节/秒，<0 未知
@property (nonatomic, assign) double diskWriteRate;   // 字节/秒，<0 未知
- (void)updateSystemStats:(DeskStats *)stats;
@property (nonatomic, assign) DeskTotalConfig totalConfig;   // 临界阈值 + 参考分母（菜单可调、存档）
@property (nonatomic, assign) BOOL showTotals;               // 卡面内置临界条开关，默认开
// 总量临界条（卡面内置）：值/占比/状态/几何。校验直接断言这些口。
- (double)totalValueForMetric:(NSInteger)m;
- (double)totalFractionForMetric:(NSInteger)m;   // <0 未知
- (DeskTotalState)totalStateForMetric:(NSInteger)m;
- (NSRect)totalBarRectInQuad:(NSRect)q;
@property (nonatomic, assign) BOOL drawSuppressed;    // 被应用窗口完全盖住：照收数据，但不画、不启帧表
@property (nonatomic, assign, getter=isCompact) BOOL compact;   // 简略模式：272×142，每榜 1 行
@property (nonatomic, assign, getter=isVertical) BOOL vertical; // 竖排模式：四榜 1×4，每榜 1 名
@property (nonatomic, assign, getter=isGPUShown) BOOL showGPU;     // 竖排 1 名时是否插 GPU 榜（默认 YES）
// 当前板内实际画几行（简略 1 / 竖排 1 / 横排完整 4 / GPU 1）。命中测试和校验共用。
- (NSInteger)rowsPerBoard;
- (NSInteger)rowsForMetric:(NSInteger)m;
- (BOOL)gpuVisible;
- (NSSize)cardSize;
// 告警呼吸灯：某张卡的总临界条进了黄区/红区时，它榜头的灯开始呼吸。
// alertActive：整块组件当前有没有卡在告警（呼吸期间帧表要留着跑）。
// alertBreath：当前呼吸强度 0~1（0 最暗、1 最亮）；没有告警时恒为 0。
// setAlertPhase：直接指定相位，给预览 / 校验用（正常由 tick: 推进）。
// alertLampRectForMetric:compact:：那颗灯在视图里的矩形（校验用）。
- (BOOL)alertActive;
- (double)alertBreath;
- (void)setAlertPhase:(double)phase;
- (NSRect)alertLampRectForMetric:(NSInteger)m compact:(BOOL)compact;
// 这一帧是否真的有新像素（呼吸灯只在相位跳档时需要，≈20fps 而不是 60fps）
- (BOOL)needsDisplayNow;
// 这一帧真正要重画的区域（空数组 = 没有）：只有正在呼吸的告警象限、还在长的条所在的象限、
// 卡尾子卡。按区域分开给，不合并成包围盒 —— 象限 + 卡尾子卡一合并就是整张卡，等于没省。
- (NSArray<NSValue *> *)pendingRedrawRects;
// 按 pendingRedrawRects 标脏（不刷整张卡）；被盖住时不叫醒帧表，和 setNeedsDisplay: 的约束一致。
- (void)invalidatePendingRedraw;
// 校验口：把某一格条子拨离目标值，逼出缓动那条路径（updateRows: 现在直接落位，走不到）。
- (void)setCellFractionForVerify:(double)frac metric:(NSInteger)m row:(NSInteger)r;
@property (nonatomic, assign) BOOL locked;           // 全局锁定：整块不吃拖动，双击/悬停照旧
@property (nonatomic, copy) void (^onLog)(NSString *message);
@property (nonatomic, copy) void (^onUserMove)(void);
// 空闲时那张 60fps 的表是停着的，视图要动就自己把表叫回来（别再犯 39% CPU 那个病）
@property (nonatomic, copy) void (^onNeedFrames)(void);
// 12 小时平均的取数口。由 main.m 注入（视图不碰 DeskHistory，保持"只画不采"）。
// 关键约束：这个块只在**数据换拍**时被调用一次，绝不能在 drawRect 里现问 ——
// 一次窗口求和要遍历 720 个桶，16 行乘上 60fps 就是白白把 CPU 送掉。
@property (nonatomic, copy, nullable) double (^historyForPid)(pid_t pid, DeskHistMetric m, double *covered);
// 单个进程的 12h 网络累计（网络每一行的第三列用）
@property (nonatomic, copy, nullable) double (^historyTotalForPid)(pid_t pid, double *covered);
// 整机某个指标的 12h 平均。能耗那一行的「12h 占比」分母必须用它，不能拿当前这一拍的
// 合计去比 12h 的平均 —— 分子分母不同源，安静时会被 MonShare 悄悄顶到 100%。
@property (nonatomic, copy, nullable) double (^historySystemForMetric)(DeskHistMetric m, double *covered);
//// 悬停某个进程：main.m 据此开/收卡外浮层。pid < 0 = 移开。
// 连着那一格的 12 小时平均值和"窗口内真正记录到的秒数"一起给出去 —— 浮层要显示精确数字，
// 而只有视图缓存着它（换拍算一次），别让 main.m 再回头问视图要格号。
@property (nonatomic, copy) void (^onHover)(pid_t pid, NSRect rowInWindow, NSInteger metric,
                                            double histAvg, double histCovered);
// 点告警徽章（连同呼吸灯）= 想看这个指标的解读。
// 只有**正在告警**的那个榜才算命中 —— 平时点徽章什么也不发生。
@property (nonatomic, copy, nullable) void (^onAlertTap)(NSInteger metric);

// 塞假数据给预览/校验工具用，不碰真实系统
- (instancetype)initWithRows:(NSArray<DeskProc *> *)rows;
- (void)updateRows:(NSArray<DeskProc *> *)rows;
// 校验/预览工具用：直接摆出悬停态
- (void)applyPreviewHover:(NSInteger)metric row:(NSInteger)row;
- (NSRect)rowRectAtMetric:(NSInteger)metric row:(NSInteger)row in:(NSRect)b;
// 简略模式的格矩形（完整模式返回该榜按旧几何算出的区域）；命中测试和验证共用
- (NSRect)tileRectAtMetric:(NSInteger)metric in:(NSRect)b;
// 当前画出来的条长（0~1）。简略模式是占榜头分母的份额，完整模式是相对榜内峰值。
- (double)barFractionAtMetric:(NSInteger)metric row:(NSInteger)row;
+ (NSRect)barRectInTile:(NSRect)tile;
// 能耗简略卡双条：当前条在上，最新 24h 平均条在下；关掉临界条时退回单条。
- (NSRect)energyCurrentBarRectInTile:(NSRect)tile;
- (NSRect)energyAverageBarRectInTile:(NSRect)tile;
- (double)energyAverageBarFraction;   // <0 = 无历史
- (BOOL)showsEnergyAverageBar;
// 指标条几何：贴在行底，只画“现在”这一根；12h 改成右侧文字列，不再画第二根条。
// 单独露出来是给 verify 用的，飘回去就得被发现。
+ (NSRect)barRectInRow:(NSRect)row;
// 只给校验用：把「我用的就是卡片面板那一套取色」变成能断言的东西
- (DeskPalette)paletteSnapshot;
- (NSInteger)hitTestRowAt:(NSPoint)p in:(NSRect)b metric:(NSInteger *)metric;
// 点到的告警指标（-1 = 没点中）。只有正在告警的榜的徽章/灯才算命中。
- (NSInteger)alertMetricAtPoint:(NSPoint)p;
- (pid_t)pidAtMetric:(NSInteger)metric row:(NSInteger)row;
- (BOOL)isDragging;
// 12h 列：CPU/内存/能耗取平均，网络取该进程的累计字节；没有记录就是 nil/“—”
- (double)historyAverageAtMetric:(NSInteger)m row:(NSInteger)r;
- (double)historyTotalAtMetric:(NSInteger)m row:(NSInteger)r;
- (double)historyCoveredAtMetric:(NSInteger)m row:(NSInteger)r;
- (NSString *)historyTextAtMetric:(NSInteger)m row:(NSInteger)r;
// 只给校验用：榜头那串读数。两条不变量（总≥任意一行、能耗榜头是比例不是自造单位绝对值）
// 全靠它断言，不然改口径没人拦得住。
- (NSString *)aggregateTextForMetric:(NSInteger)m;
- (NSString *)networkUsageTextAtColumn:(NSInteger)column;
- (NSRect)networkUsageRectInCard:(NSRect)card column:(NSInteger)column compact:(BOOL)compact;
- (NSString *)networkConnectionText;
- (NSString *)networkIPv4Text;
- (NSRect)networkStatusRectInCard:(NSRect)card;
// 只给校验用：象限标题。窗口长度（CPU 10s）和内存进制（GiB）必须能在这条口上断言到。
- (NSString *)metricLabelForVerify:(NSInteger)m;
// 只给校验用：榜内某一行右端那串读数。"带不带单位、能耗是占比还是裸分"全靠这条钉住
- (NSString *)valueTextFor:(DeskProc *)p metric:(NSInteger)m;
// 能耗那一榜的分母（全部进程能耗分之和）。浮层和榜头、每行共用它，别各算各的。
- (double)energyShareTotal;
// 能耗「12h 占比」的分母：整机 12h 平均瓦。和 energyShareTotal 分属两把尺，别混用。
- (double)energyShareTotal12h;

#pragma mark - 调角模式（和卡片面板同一条路）
// 变形时整张组件先画成正的、烘成位图，再按四角投影；没变形时走实时绘制，文字才是原生清晰度。
@property (nonatomic, assign) DeskQuadOffsets quadOffsets;
@property (nonatomic, assign) BOOL editing;
@property (nonatomic, copy) void (^onQuadEdit)(DeskQuadOffsets);
@property (nonatomic, copy) void (^onGeometryChange)(void);
+ (NSSize)cardSizeCompact:(BOOL)compact;
+ (NSSize)cardSizeCompact:(BOOL)compact vertical:(BOOL)vertical;
+ (NSSize)cardSizeCompact:(BOOL)compact vertical:(BOOL)vertical gpu:(BOOL)gpu;
+ (NSSize)windowSizeWarped:(BOOL)warped;   // 完整模式，旧调用口
+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact;
+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact vertical:(BOOL)vertical;
+ (NSSize)windowSizeWarped:(BOOL)warped compact:(BOOL)compact vertical:(BOOL)vertical gpu:(BOOL)gpu;
- (DeskQuad)currentQuad;
- (BOOL)isWarped;
- (NSRect)resetButtonRect;
// 只给校验/预览用：把"变形时烘的那张位图"要回来。烘 = syncWarp + refreshFlat，
// 所以这条口能端到端验到素材源的状态对不对（条子空不空、外观换没换）。
// 按"鼠标现在在屏幕上的哪里"把窗口挪过去。单独拆出来是因为 mouseDragged: 只能拿
// NSEvent.mouseLocation（真实光标），而这台机器没有辅助功能权限、我没法动真光标 ——
// 拆成参数之后"窗口到底会不会跟着动、动得对不对"就能被断言，而不是只能靠人手拖。
- (void)dragWindowToMouse:(NSPoint)mouseNow;
- (void)dragCorner:(NSInteger)corner toCanvasPoint:(NSPoint)p;
- (NSBitmapImageRep *)bakedFlatBitmap;
// 只给校验用：素材源本体。变形态画的是它烘出来的位图，凡是"读数依赖的数"没拷过去，
// 位图上就是另一个值（能耗占比曾经就差点全印 0%，因为分母没跟着过桥），所以得过这道。
- (nullable DeskMonitorView *)flatSourceForVerify;
// 卡尾磁盘子卡校验口：矩形 / 已用占比 / 状态 / 文本 / 读写哨兵，几何断言用。
- (NSRect)diskStripRectForVerify;
- (double)diskUsedFractionForVerify;
- (DeskTotalState)diskStateForVerify;
- (NSString *)diskTextForVerify;
- (NSString *)diskRateTextForVerify;
- (void)tick:(double)dt;
- (BOOL)needsRedraw;
// 真正需要 60fps 的只有条子缓动这类短过渡；告警呼吸 1.6s/32 档 ≈20fps，20fps 表就够。
- (BOOL)needsHighFrameRate;

@end

// 悬停详情浮层：象限只有 196pt，30 字的进程名放不进去，全名和 pid 只能挪到组件外面。
// 独立的一块无边框窗，点击穿透、不抢激活。
@interface DeskMonitorHoverView : NSView
@property (nonatomic, copy)   NSString *procName;
@property (nonatomic, assign) pid_t pid;
@property (nonatomic, assign) NSInteger uid;
@property (nonatomic, assign) long long startedAt;      // 进程启动时刻（unix 秒），0 = 不知道
@property (nonatomic, assign) double cpu;
@property (nonatomic, assign) double mem;
@property (nonatomic, assign) double energy;
@property (nonatomic, assign) double gpu;            // GPU 占用 %，<0 未知
@property (nonatomic, assign) double gpuMemInUse;     // 系统 GPU 内存在用字节，<0 未知（气泡脚注）
@property (nonatomic, assign) double gpuMemAlloc;     // 系统 GPU 内存分配字节，<0 未知
@property (nonatomic, assign) NSInteger sockets;
@property (nonatomic, assign) double netInRate;   // 字节/秒；<0 未知
@property (nonatomic, assign) double netOutRate;  // 字节/秒；<0 未知
// 能耗占比的分母，由组件本体喂进来（同一拍算好的 _energyTotal），浮层不再自己求和
@property (nonatomic, assign) double energyTotal;
// 能耗「12h 占比」的分母（整机 12h 平均瓦），同样由组件本体喂进来
@property (nonatomic, assign) double histEnergyTotal;
// 悬停那一格的 12 小时平均（同一指标）与窗口内真正记录到的秒数
@property (nonatomic, assign) double histAvg;
@property (nonatomic, assign) double histCovered;
@property (nonatomic, assign) NSInteger histMetric;
@property (nonatomic, assign) double histTotal;   // 网络 12h 累计字节；<0 = 无历史
// 这个进程是干什么的（最多画两行）和它的出处。nil = 认不出来，气泡就不印那一行 ——
// 宁缺毋滥：不拿「未知进程」凑数。
@property (nonatomic, copy, nullable) NSString *intro;
@property (nonatomic, copy, nullable) NSString *origin;
// 气泡里那行 12h 文案（只读，用来断言单位与进制，不用开窗口）
- (NSString *)historyText;
- (NSString *)historyFoot;
// 只给校验用：介绍实际会画出来的行数（0 = 没有介绍，最多 2 行）
- (NSInteger)introLineCount;
@end

// 悬停气泡定稿尺寸。高度 = 原来 150 + 介绍两行 24 + 出处一行 11 + 间距 7。
// 改这里时 tools/dump_window.m 的窗口排除条件、README 的「240×192」也要跟着改。
extern const NSSize kDeskMonitorHoverSize;

// 悬停浮层该摆哪：纯函数，鼠标在 mouse、浮层 size、可用区 visibleFrame。
// 规矩三条：① 放在鼠标**左边**（不挡光标）；② 左边放不下才改放右边；
// ③ 整块必须落在 visibleFrame 里 —— 用 visibleFrame 而不是 frame，
// 菜单栏和程序坞本来就不在 visibleFrame 里，所以它绝不会压到菜单栏上。
// 之前那段是拿行矩形换算的，而行矩形已经被 convertRect:toView:nil 转成窗口坐标（下原点），
// 代码又按视图坐标（上原点）减了一次，y 轴倒了两次，位置跑到屏幕顶边外，
// macOS 只能把窗夹回屏幕顶端 —— 于是浮层压在菜单栏上（用户报的就是这个）。
NSRect DeskHoverBubbleRect(NSPoint mouse, NSSize size, NSRect visibleFrame);

NS_ASSUME_NONNULL_END
