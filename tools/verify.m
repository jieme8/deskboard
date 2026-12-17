// 模型与布局的回归断言：不依赖界面，可直接跑。用法：verify <项目根目录>
#import <Foundation/Foundation.h>
#import "places.h"
#import "sysmon.h"
#import "backdrop.h"
#import "quad.h"
#import "monitor_view.h"
#import "procs.h"
#import "history.h"
#import "net_usage.h"
#import <net/route.h>
#import <net/if.h>

@interface DeskMonitorView (VerifyCPUTemperature)
- (NSString *)temperatureTextForMetric:(NSInteger)metric;
@end


#import <math.h>

static int gFail = 0;

// monitor_view.m 的私有几何，断言里按同一套常量复算一遍，
// 万一两边漂了这条断言会立刻红
extern const CGFloat kMonitorViewWidth, kMonitorViewHeight;
extern const CGFloat kMonitorViewCompactWidth, kMonitorViewCompactHeight;
extern const CGFloat kMonitorViewVerticalWidth, kMonitorViewVerticalHeight;
extern const CGFloat kMonitorViewVerticalGPUHeight;
extern const CGFloat kMonitorViewVerticalCompactWidth, kMonitorViewVerticalCompactHeight;
static const CGFloat kMonitorVerticalNetworkExtraForVerify = 36.0;
static const CGFloat kMonitorPadXForVerify = 16.0;
static const CGFloat kCompactPadForVerify = 12.0;
static const CGFloat kCompactGapForVerify = 8.0;
static const CGFloat kMonitorQuadGapX = 10.0, kMonitorQuadGapY = 10.0;
static const CGFloat kMonitorPadTopForVerify = 14.0;     // 上下各 14pt，抬头/表尾已删
static const CGFloat kMonitorPadBottomForVerify = 14.0;
// 卡尾磁盘子卡：四榜几何用「有效卡高」= bounds 高 − 子卡 − 间隔；镜公式与 monitor_view 同步。
static const CGFloat kDiskStripHForVerify = 50.0;
static const CGFloat kDiskStripGapForVerify = 10.0;
static const CGFloat kDiskStripGapCompactForVerify = 8.0;
static const CGFloat kMonitorHistWForVerify = 64.0;
static const CGFloat kMonitorColGapForVerify = 6.0;

static NSRect MonitorGridInnerFor(NSRect b) {
    return NSMakeRect(NSMinX(b) + kMonitorPadXForVerify, kMonitorPadTopForVerify,
                      NSWidth(b) - 2 * kMonitorPadXForVerify,
                      NSHeight(b) - kDiskStripHForVerify - kDiskStripGapForVerify
                                  - kMonitorPadTopForVerify - kMonitorPadBottomForVerify);
}
static NSRect MonitorQuadFor(DeskMonitorView *v, NSInteger m) {
    NSRect inner = MonitorGridInnerFor(v.bounds);
    CGFloat w = (NSWidth(inner) - kMonitorQuadGapX) / 2.0;
    CGFloat h = (NSHeight(inner) - kMonitorQuadGapY) / 2.0;
    int col = (int)m % 2, row = (int)m / 2;
    return NSMakeRect(NSMinX(inner) + col * (w + kMonitorQuadGapX),
                      NSMinY(inner) + row * (h + kMonitorQuadGapY), w, h);
}

// 竖排完整的 1×4 榜位：上下 14、左右 16、四榜三缝各 10，和 monitor_view.m 同一套常数。
static NSRect MonitorVerticalBoardFor(DeskMonitorView *v, NSInteger m) {
    NSRect b = v.bounds;
    CGFloat w = NSWidth(b) - 2 * kMonitorPadXForVerify;
    CGFloat baseH = (NSHeight(b) - kDiskStripHForVerify - kDiskStripGapForVerify
                     - 2 * kMonitorPadTopForVerify - 3 * kMonitorQuadGapY
                     - kMonitorVerticalNetworkExtraForVerify) / 4.0;
    CGFloat h = m == DeskMonitorMetricNetwork ? baseH + kMonitorVerticalNetworkExtraForVerify : baseH;
    return NSMakeRect(kMonitorPadXForVerify,
                      kMonitorPadTopForVerify + m * (baseH + kMonitorQuadGapY), w, h);
}

static int gPass = 0;

static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    printf("%s %s\n", ok ? "✓" : "✗", msg.UTF8String);
    if (ok) gPass++; else gFail++;
}


// 四角分别染色的探针源图：红=左上 绿=右上 蓝=右下 黄=左下。
// 拖哪个角、动的是哪个角，靠它就能量出来而不是靠猜。
@interface DeskCornerView : NSView
@property (nonatomic, strong) NSImage *image;
@end

@implementation DeskCornerView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.image) {
        [self.image drawInRect:self.bounds fromRect:NSZeroRect
                    operation:NSCompositingOperationCopy fraction:1.0];
        return;
    }
    [[NSColor blackColor] set];
    NSRectFill(self.bounds);
    const CGFloat k = 22;
    NSSize s = self.bounds.size;
    [[NSColor redColor] set];    NSRectFill(NSMakeRect(0, 0, k, k));
    [[NSColor greenColor] set];  NSRectFill(NSMakeRect(s.width - k, 0, k, k));
    [[NSColor blueColor] set];   NSRectFill(NSMakeRect(s.width - k, s.height - k, k, k));
    [[NSColor yellowColor] set]; NSRectFill(NSMakeRect(0, s.height - k, k, k));
}
@end

static NSPoint CentroidOf(NSBitmapImageRep *rep, double (*match)(NSColor *));
static NSPoint CentroidOf(NSBitmapImageRep *rep, double (*match)(NSColor *)) {
    double sx = 0, sy = 0; long n = 0;
    for (NSInteger y = 0; y < rep.pixelsHigh; y += 2) {
        for (NSInteger x = 0; x < rep.pixelsWide; x += 2) {
            NSColor *c = [rep colorAtX:x y:y];
            if (!match(c)) continue;
            sx += x; sy += y; n++;
        }
    }
    double scale = rep.size.width > 0 ? rep.pixelsWide / rep.size.width : 1.0;
    return n ? NSMakePoint(sx / n / scale, sy / n / scale) : NSMakePoint(-1, -1);
}

static double IsRed(NSColor *c) { return c.redComponent > .6 && c.greenComponent < .4 && c.blueComponent < .4; }
static double IsBlue(NSColor *c) { return c.blueComponent > .5 && c.redComponent < .5; }

// 朝向判定用的探针视图：翻转坐标下往左上角画一块白，"白在哪一角"就成了可测量的事实。
// 给了 image 就只画那张图，用来检查投影结果落回视图后的朝向。
@interface DeskMarkView : NSView
@property (nonatomic, strong) NSImage *image;
@end

@implementation DeskMarkView
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirtyRect {
    if (self.image) {
        [self.image drawInRect:self.bounds fromRect:NSZeroRect
                     operation:NSCompositingOperationCopy fraction:1.0];
        return;
    }
    [[NSColor blackColor] set];
    NSRectFill(self.bounds);
    [[NSColor whiteColor] set];
    NSRectFill(NSMakeRect(0, 0, 40, 40));
}
@end


// 两张画面逐点比，返回"差得超过阈值"的采样点占比。
// 位图重烘带零星抖动，靠字节相等判"变了"是不行的；这个比例既能扛住抖动，
// 又能把整套外观切换那种整片变天量出来。
static double MeanLuma(NSImage *img) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    if (!rep) return -1;
    double sum = 0; int n = 0;
    for (int i = 1; i <= 4; i++) {
        for (int j = 1; j <= 4; j++) {
            NSColor *c = [rep colorAtX:(NSInteger)(rep.pixelsWide * i / 5) y:(NSInteger)(rep.pixelsHigh * j / 5)];
            sum += 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent;
            n++;
        }
    }
    return n ? sum / n : -1;
}

static double MaxPixelDelta(NSImage *a, NSImage *b) {
    NSBitmapImageRep *ra = [[NSBitmapImageRep alloc] initWithData:[a TIFFRepresentation]];
    NSBitmapImageRep *rb = [[NSBitmapImageRep alloc] initWithData:[b TIFFRepresentation]];
    if (!ra || !rb) return -1;
    double best = 0;
    for (int i = 1; i <= 6; i++) {
        for (int j = 1; j <= 6; j++) {
            NSColor *ca = [ra colorAtX:(NSInteger)(ra.pixelsWide * i / 7) y:(NSInteger)(ra.pixelsHigh * j / 7)];
            NSColor *cb = [rb colorAtX:(NSInteger)(rb.pixelsWide * i / 7) y:(NSInteger)(rb.pixelsHigh * j / 7)];
            best = MAX(best, fabs(ca.redComponent - cb.redComponent)
                             + fabs(ca.greenComponent - cb.greenComponent)
                             + fabs(ca.blueComponent - cb.blueComponent));
        }
    }
    return best;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：verify <项目根目录>\n");
            return 2;
        }
        NSString *root = @(argv[1]);


        printf("\n本机真硬件实测\n");
        DeskSysMonitor *mon = [DeskSysMonitor new];
        DeskStats *warm = [mon sample];   // 差值型指标要先取基线
        Say(warm.cpu < 0 && warm.cpuWindow < 0,
            @"10s 窗口还没满时 CPU 是哨兵值（%.0f / %.0fs），屏上会印「—」", warm.cpu, warm.cpuWindow);
        // CPU 窗口要 10 秒历史才成立；多等 0.5 秒避开定时器抖动。
        [[NSRunLoop currentRunLoop] runUntilDate:
            [NSDate dateWithTimeIntervalSinceNow:kDeskCPUWindowSeconds + 0.5]];
        DeskStats *live = [mon sample];
        Say(live.cpu >= 0 && live.cpu <= 100, @"CPU 实测 %.1f%%", live.cpu);
        Say(fabs(live.cpuWindow - kDeskCPUWindowSeconds) < 0.01,
            @"CPU 读数覆盖窗口= %.2fs（断言 %.0fs）", live.cpuWindow, kDeskCPUWindowSeconds);
        Say(live.gpu >= 0 && live.gpu <= 100, @"GPU 实测 %.1f%%（IOAccelerator 键名在这台机器上取到了）", live.gpu);
        Say(live.memUsed > 0 && live.memUsed < live.memTotal, @"内存实测 %.1f / %.0f GiB（面板同款口径）",
            live.memUsed / (1024.0 * 1024.0 * 1024.0), live.memTotal / (1024.0 * 1024.0 * 1024.0));
        Say(live.diskFree > 0 && live.diskTotal > live.diskFree, @"磁盘实测 剩 %.0f / %.0f GB",
            live.diskFree / 1e9, live.diskTotal / 1e9);
        Say(live.diskIsSSD, @"介质转速判定为 SSD");
        Say(live.thermal >= 0 && live.thermal <= 3, @"热压力等级= %ld", (long)live.thermal);
        Say(live.cpuTemp > 20 && live.cpuTemp < 110, @"CPU 温度实测 %.1f°C（IOHID 传感器，零权限）", live.cpuTemp);
        Say(live.ssdTemp > 10 && live.ssdTemp < 100, @"SSD 温度实测 %.1f°C", live.ssdTemp);
        Say(live.netInterface.length > 0, @"默认路由网卡= %@（%@）", live.netInterface,
            live.netIsWiFi ? @"Wi-Fi" : @"有线");
        Say(live.netAddress.length > 0, @"IPv4= %@", live.netAddress);
        Say(live.diskRead >= 0 && live.diskWrite >= 0, @"读写速率实测 读 %.1f / 写 %.1f MB/s",
            live.diskRead / 1e6, live.diskWrite / 1e6);
        Say(live.netRecv >= 0 && live.netSend >= 0, @"网络速率实测 ↓%.1f / ↑%.1f KB/s（sysctl NET_RT_IFLIST2）",
            live.netRecv / 1e3, live.netSend / 1e3);
        Say(live.batteryPercent >= 0 && live.batteryPercent <= 100,
            @"电池实测 %.0f%%（%@）", live.batteryPercent, live.batteryOnAC ? @"交流电" : @"电池供电");
        // 没有分配交换文件的机器总量就是 0（本机实测），这不是采集失败；
        // 只要求"读到的数自洽"，总量为 0 时界面印 "—" 是诚实的。
        Say(live.swapUsed >= 0 && live.swapTotal >= 0 && live.swapUsed <= live.swapTotal,
            @"交换实测 %.1fG / %.1fG（总量可以为 0）", live.swapUsed / 1e9, live.swapTotal / 1e9);
        Say(live.load1 >= 0, @"1 分钟负载实测 %.2f", live.load1);



        printf("\n四角变形\n");
        NSSize card = NSMakeSize(272.0, 111.0);
        DeskQuadOffsets off = DeskQuadOffsetsZero();
        off.tl = NSMakeSize(-30, -20); off.tr = NSMakeSize(12, 8);
        NSString *round = DeskQuadOffsetsString(off);
        Say(NSEqualSizes(DeskQuadOffsetsFromString(round).tl, off.tl)
            && NSEqualSizes(DeskQuadOffsetsFromString(round).br, off.br),
            @"角点位移存取自洽：%@", round);
        DeskQuadOffsets wild = DeskQuadOffsetsFromString(@"9999,9999;0,0;0,0;0,0");
        DeskQuadOffsets clamped = DeskQuadOffsetsClamp(wild, card);
        NSRect canvasBox = NSMakeRect(0, 0, card.width + kDeskQuadPad * 2, card.height + kDeskQuadPad * 2);
        Say(NSPointInRect(DeskQuadFromOffsets(card, clamped).tl, canvasBox),
            @"往死里拖也会被夹回画布内（左上角 %.0f,%.0f）",
            DeskQuadFromOffsets(card, clamped).tl.x, DeskQuadFromOffsets(card, clamped).tl.y);
        DeskQuad q = DeskQuadFromOffsets(card, off);
        Say(DeskQuadHitTest(q, NSMakePoint(q.tl.x + 4, q.tl.y - 4), 12.0) == 0
            && DeskQuadHitTest(q, NSMakePoint(q.br.x - 4, q.br.y + 4), 12.0) == 2
            && DeskQuadHitTest(q, NSMakePoint(card.width / 2, card.height / 2), 12.0) < 0,
            @"命中测试认得出四个角，卡片中间不算角");

        printf("\n投影朝向（这里翻过一次车，必须有断言）\n");
        NSSize srcSize = NSMakeSize(200, 100);
        DeskMarkView *src = [[DeskMarkView alloc] initWithFrame:NSMakeRect(0, 0,
                                                                           srcSize.width, srcSize.height)];
        NSBitmapImageRep *mark = [src bitmapImageRepForCachingDisplayInRect:src.bounds];
        [src cacheDisplayInRect:src.bounds toBitmapImageRep:mark];
        NSSize cv = DeskQuadCanvasSize(srcSize);
        NSImage *ident = DeskQuadRender(mark, cv, DeskQuadFromOffsets(srcSize, DeskQuadOffsetsZero()));
        Say(ident != nil, @"恒等投影出图 %.0fx%.0f", ident.size.width, ident.size.height);
        DeskMarkView *dst = [[DeskMarkView alloc] initWithFrame:NSMakeRect(0, 0, cv.width, cv.height)];
        dst.image = ident;
        NSBitmapImageRep *identRep = [dst bitmapImageRepForCachingDisplayInRect:dst.bounds];
        [dst cacheDisplayInRect:dst.bounds toBitmapImageRep:identRep];
        double s = identRep.pixelsWide / cv.width;   // 位图可能是 2x 的，读像素要换算
        NSColor *atTopLeft = [identRep colorAtX:(NSInteger)((kDeskQuadPad + 5) * s)
                                             y:(NSInteger)((kDeskQuadPad + 5) * s)];
        NSColor *atBottomRight = [identRep colorAtX:(NSInteger)((kDeskQuadPad + 190) * s)
                                                 y:(NSInteger)((kDeskQuadPad + 90) * s)];
        Say(atTopLeft.redComponent > 0.8, @"白块还在左上（红 %.2f）—— 上下颠倒了就会跑到左下",
            atTopLeft.redComponent);
        Say(atBottomRight.redComponent < 0.2, @"右下仍是黑的，说明没被镜像");
        NSColor *outside = [identRep colorAtX:2 y:2];
        Say(outside.alphaComponent < 0.02, @"画布四角保持透明（alpha %.2f），不会露出矩形边",
            outside.alphaComponent);

        printf("\n拖角方向（拖哪个角就该动哪个角，读回坐标 y 朝下）\n");
        NSSize cs = NSMakeSize(200, 100);
        NSSize ccs = DeskQuadCanvasSize(cs);
        DeskCornerView *cornerView = [[DeskCornerView alloc] initWithFrame:NSMakeRect(0, 0, cs.width, cs.height)];
        NSBitmapImageRep *crep = [cornerView bitmapImageRepForCachingDisplayInRect:cornerView.bounds];
        [cornerView cacheDisplayInRect:cornerView.bounds toBitmapImageRep:crep];
        NSBitmapImageRep *(^Warp)(DeskQuadOffsets) = ^NSBitmapImageRep *(DeskQuadOffsets o) {
            NSImage *img = DeskQuadRender(crep, ccs, DeskQuadFromOffsets(cs, o));
            DeskCornerView *d = [[DeskCornerView alloc] initWithFrame:NSMakeRect(0, 0, ccs.width, ccs.height)];
            d.image = img;
            NSBitmapImageRep *r = [d bitmapImageRepForCachingDisplayInRect:d.bounds];
            [d cacheDisplayInRect:d.bounds toBitmapImageRep:r];
            return r;
        };
        NSBitmapImageRep *base = Warp(DeskQuadOffsetsZero());
        DeskQuadOffsets pushTL = DeskQuadOffsetsZero();
        pushTL.tl = NSMakeSize(30, 30);   // 把左上角往右上推（y 朝上 +30 = 往上）
        NSBitmapImageRep *moved = Warp(pushTL);
        NSPoint red0 = CentroidOf(base, IsRed), red1 = CentroidOf(moved, IsRed);
        NSPoint blue0 = CentroidOf(base, IsBlue), blue1 = CentroidOf(moved, IsBlue);
        Say(red1.y < red0.y - 10 && red1.x > red0.x + 5,
            @"推左上角 → 红块从 (%.0f,%.0f) 走到 (%.0f,%.0f)：往上往右，跟手",
            red0.x, red0.y, red1.x, red1.y);
        Say(fabs(blue1.x - blue0.x) < 12 && fabs(blue1.y - blue0.y) < 12,
            @"对角（右下蓝块）几乎不动：(%.0f,%.0f)→(%.0f,%.0f)",
            blue0.x, blue0.y, blue1.x, blue1.y);

        printf("\n按屏分档的位置存档\n");
        Say([[DeskPlaceStore keyWithDisplayID:12345 width:1512 height:982]
                isEqualToString:@"12345-1512x982"],
            @"键 = displayID-宽x高：%@",
            [DeskPlaceStore keyWithDisplayID:12345 width:1512 height:982]);
        DeskPlace dflt = [DeskPlaceStore defaultPlace];
        Say(dflt.corner == 2 && dflt.dx == 12 && dflt.dy == 12, @"通用兜底=左下 12/12");
        DeskPlaceStore *store = [DeskPlaceStore new];
        DeskPlace miss = [store placeForKey:@"999-1x1"];
        Say(miss.corner == 2 && miss.dx == 12, @"没见过的档位返回通用兜底，且 %lu 档（不写表）",
            (unsigned long)store.count);
        DeskPlace a = { 0, 360, 78 };
        [store setPlace:a forKey:@"1-1512x982"];
        [store setPlace:(DeskPlace){ 2, 12, 96 } forKey:@"1-1200x600"];
        DeskPlaceStore *reloaded = [[DeskPlaceStore alloc] initWithDictionary:store.dictionary];
        DeskPlace got = [reloaded placeForKey:@"1-1512x982"];
        Say(got.corner == 0 && got.dx == 360 && got.dy == 78,
            @"存取往返自洽：1512x982 档 = 角%ld 距 %.0f/%.0f", (long)got.corner, got.dx, got.dy);
        [reloaded setPlace:(DeskPlace){ 3, 777, 33 } forKey:@"1-1000x700"];
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.003]];
        [reloaded setPlace:(DeskPlace){ 0, 360, 78 } forKey:@"1-1512x982"];   // 最近用过的同屏档
        DeskPlace fb = [reloaded placeForKey:@"1-1024x640" displayID:@1];
        Say(fb.corner == 0 && fb.dx == 360 && fb.dy == 78,
            @"没见过的同屏档位继承最近记录（1024x640 → 用 1512x982 的 角%ld 距%.0f/%.0f），不跳默认",
            (long)fb.corner, fb.dx, fb.dy);
        DeskPlace other = [reloaded placeForKey:@"2-3840x2160" displayID:@2];
        Say(other.corner == 2 && other.dx == 12, @"别的屏不串档，走通用兜底");
        DeskPlace noID = [reloaded placeForKey:@"9-1x1" displayID:nil];
        Say(noID.corner == 2, @"拿不到 displayID 时也不猜，走通用兜底");

        printf("\n出厂摆位（活动监视器右下）\n");
        DeskPlace monitorDef = DeskPlaceDefaultForKind(DeskPlaceKindMonitor);
        Say(monitorDef.corner == 3 && monitorDef.dx == 16 && monitorDef.dy == 16,
            @"活动监视器出厂锚点 = 右下 16/16");
        DeskPlaceStore *placeStore = [[DeskPlaceStore alloc] initWithDictionary:@{}
                                                                  defaultPlace:monitorDef];
        DeskPlace placeMiss = [placeStore placeForKey:@"999-1x1"];
        Say(placeMiss.corner == 3 && placeMiss.dx == 16 && placeMiss.dy == 16,
            @"自定义兜底：没见过的档位走组件自己的默认值");
        DeskPlaceStore *dirtyStore = [[DeskPlaceStore alloc]
            initWithDictionary:@{ @"x": @{ @"corner": @9, @"dx": @(-5), @"dy": @3 } }
                   defaultPlace:monitorDef];
        DeskPlace dirtyFixed = [dirtyStore placeForKey:@"x"];
        Say(dirtyFixed.corner == 3 && dirtyFixed.dx == 16 && dirtyFixed.dy == 16,
            @"脏数据也回到组件自己的兜底，不串到别处");

        NSScreen *defScr = [NSScreen mainScreen];
        NSRect defVF = defScr.visibleFrame;
        NSRect (^defaultRect)(DeskPlace, NSSize) = ^NSRect(DeskPlace p, NSSize s) {
            CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(defVF) - s.width - p.dx
                                                         : defVF.origin.x + p.dx;
            CGFloat y = (p.corner >= 2) ? NSMinY(defVF) + p.dy : NSMaxY(defVF) - s.height - p.dy;
            return NSMakeRect(x, y, s.width, s.height);
        };
        NSRect defMon = defaultRect(monitorDef, NSMakeSize(560, 398));
        Say(NSContainsRect(defVF, defMon), @"活动监视器出厂摆位在可视区内");
        Say(fabs(NSMaxX(defVF) - NSMaxX(defMon) - 16) < 0.1 &&
            fabs(NSMinY(defMon) - NSMinY(defVF) - 16) < 0.1,
            @"活动监视器贴右下，边距 16（x=%.0f y=%.0f）", NSMinX(defMon), NSMinY(defMon));
        Say(NSMidX(defMon) > NSMidX(defVF), @"活动监视器在右半屏");

        printf("\n分辨率变化：当前摆位搬到新档位\n");
        NSDictionary<NSString *, NSString *> *sigKeys =
            DeskPlaceKeysByDisplayFromSignature(@"1-1512x945+0+0|2-2560x1440+1512+0");
        Say([sigKeys[@"1"] isEqualToString:@"1-1512x945"] &&
            [sigKeys[@"2"] isEqualToString:@"2-2560x1440"],
            @"屏指纹解析 = %@", sigKeys);
        DeskPlaceStore *carry = [[DeskPlaceStore alloc] initWithDictionary:@{
            @"1-1512x945": @{ @"corner": @1, @"dx": @16, @"dy": @16 },
            @"1-1352x878": @{ @"corner": @2, @"dx": @84, @"dy": @42 },
            @"2-2560x1440": @{ @"corner": @0, @"dx": @10, @"dy": @10 }
        }];
        DeskPlace cur = [carry placeForKey:@"1-1512x945"];
        [carry setPlace:cur forKey:@"1-1352x845"];
        [carry setPlace:cur forKeysMatchingDisplayID:@"1"];
        DeskPlace carried = [carry placeForKey:@"1-1352x845"];
        DeskPlace oldCarried = [carry placeForKey:@"1-1352x878"];
        DeskPlace otherDisplay = [carry placeForKey:@"2-2560x1440"];
        Say(carried.corner == 1 && carried.dx == 16 && carried.dy == 16 &&
            oldCarried.corner == 1 && oldCarried.dx == 16 &&
            otherDisplay.corner == 0 && otherDisplay.dx == 10,
            @"新档位继承当前锚点，同屏旧档同步，别的屏不动（新 %ld/%.0f，旧 %ld/%.0f，别屏 %ld/%.0f）",
            (long)carried.corner, carried.dx, (long)oldCarried.corner, oldCarried.dx,
            (long)otherDisplay.corner, otherDisplay.dx);
        DeskPlaceStore *dirty = [[DeskPlaceStore alloc]
            initWithDictionary:@{ @"x": @{ @"corner": @9, @"dx": @(-5), @"dy": @3 } }];
        DeskPlace fixed = [dirty placeForKey:@"x"];
        Say(fixed.corner == 2 && fixed.dx == 12 && fixed.dy == 12,
            @"越界/负值的数据夹回通用兜底，不拿脏数去摆窗口");
        DeskPlaceStore *full = [DeskPlaceStore new];
        for (NSInteger i = 0; i < 13; i++) {
            [full setPlace:(DeskPlace){ 0, (CGFloat)i, 12 } forKey:[NSString stringWithFormat:@"k%ld", (long)i]];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        }
        Say(full.count == 12 && [full placeForKey:@"k0"].dx == 12,
            @"超过 12 档淘汰最久没用的（k0 已被挤掉，剩 %lu 档）", (unsigned long)full.count);

        printf("\n拖动只进待保存，点保存才写档\n");
        DeskPlaceStore *pend = [[DeskPlaceStore alloc] initWithDictionary:
            @{ @"1-1512x945": @{ @"corner": @1, @"dx": @509, @"dy": @60 } }];
        [pend setPending:(DeskPlace){ 0, 120, 40 } forKey:@"1-1512x945"];
        Say(pend.pendingCount == 1 && pend.count == 1, @"拖动只挂待保存，存档还没动");
        DeskPlace stored = [pend placeForKey:@"1-1512x945"];
        Say(stored.dx == 509, @"查档看到的是已保存的旧值（%.0f），不是待保存的", stored.dx);
        Say([pend commitPending] && pend.pendingCount == 0, @"提交后清空待保存");
        DeskPlace after = [pend placeForKey:@"1-1512x945"];
        Say(after.corner == 0 && after.dx == 120 && after.dy == 40,
            @"提交后存档变成新值：角%ld 距%.0f/%.0f", (long)after.corner, after.dx, after.dy);
        Say(![pend commitPending], @"没有待保存时点保存不写档，也不谎报成功");
        [pend setPending:(DeskPlace){ 3, 1, 1 } forKey:@"2-1x1"];
        [pend discardPending];
        DeskPlace dropped = [pend placeForKey:@"2-1x1"];
        Say(pend.pendingCount == 0 && dropped.corner == 2 && dropped.dx == 12,
            @"放弃待保存后不会污染存档（回到通用兜底 角%ld 距%.0f/%.0f）",
            (long)dropped.corner, dropped.dx, dropped.dy);


        printf("\n壁纸采样背景（弹层/洞察面板的玻璃底）\n");
        NSApplicationLoad();
        DeskBackdrop *bd = [DeskBackdrop shared];
        NSString *wp = [bd wallpaperPath];
        BOOL haveWP = wp.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:wp];
        if (!haveWP) {
            // 这台机器的壁纸提供方是 com.apple.wallpaper.choice.macintosh（程序化渲染）：
            // 系统只在应用壁纸那一刻落一张临时 jpg，随后删掉（实测 09:55 在、10:30 目录已空），
            // 取不到是环境事实、不是产品缺陷。
            // 常年挂红的门等于没有门，所以这里显式跳过，并保留"有壁纸就严查"的分支。
            printf("  跳过 5 条壁纸断言：本机取不到壁纸文件（程序化渲染的 choice.macintosh）\n");
            printf("  能取到壁纸的机器上，这 5 条照常执行并严查\n");
        } else {
        Say(YES, @"解析到桌面壁纸：%@", wp.lastPathComponent);
        NSRect vf = [NSScreen screens].firstObject.visibleFrame;
        NSSize probe = NSMakeSize(272.0, 111.0);
        NSRect posA = NSMakeRect(vf.origin.x + 12, vf.origin.y + 12, probe.width, probe.height);      // 左下
        NSRect posB = NSMakeRect(NSMaxX(vf) - probe.width - 12, NSMaxY(vf) - probe.height - 12,
                                 probe.width, probe.height);                                          // 右上
        // 采样口只剩显式 grade 一条：blur4/sat1.12/bri0 就是弹层和洞察面板实际用的那档。
        NSImage *bg = [bd imageForRect:posA blur:4.0 saturation:1.12 brightness:0.0];
        Say(bg != nil, @"从壁纸采出背景图");
        Say(fabs(bg.size.width - probe.width) < 0.5 && fabs(bg.size.height - probe.height) < 0.5,
            @"背景图尺寸 %.0fx%.0f 与卡片一致", bg.size.width, bg.size.height);
        NSImage *near = [bd imageForRect:NSMakeRect(posA.origin.x + 6, posA.origin.y + 6,
                                                    probe.width, probe.height)
                                    blur:4.0 saturation:1.12 brightness:0.0];
        Say(near == bg, @"位移在阈值内复用同一张（缓存只留一条，不重复做模糊）");
        NSImage *far = [bd imageForRect:posB blur:4.0 saturation:1.12 brightness:0.0];
        Say(far != bg && far != nil, @"换到另一个位置会重新采样");
        // 位置差异门用中性 grade 比：压过亮度的 grade 在极暗壁纸上会把两个采样点
        // 一起夹到纯黑（差 0），那是壁纸亮度事实、不是采样映射缺陷。中性 grade 不夹黑，
        // 仍然严查"换位置真的换内容"。产品渲染常数不变。
        NSImage *na = [bd imageForRect:posA blur:13 saturation:1.0 brightness:0.0];
        NSImage *nb = [bd imageForRect:posB blur:13 saturation:1.0 brightness:0.0];
        double dA = MeanLuma(na), dB = MeanLuma(nb);
        double delta = MaxPixelDelta(na, nb);
        Say(delta > 0.05, @"两个位置采到的壁纸确实不同（最优点 RGB 差 %.3f，亮度 %.3f vs %.3f）",
            delta, dA, dB);
        }

        // 拖动窗口的位移算式
        // 出过事故：视图是翻转坐标（左上原点），屏幕坐标是左下原点，
        // 曾经把 view 坐标和屏幕坐标直接相减，组件在拖动第一帧就瞬移到按下点的坐标。
        // 这里钉死"光标走多远，窗口就走多远"这条不变量。
        printf("\n窗口拖动位移\n");
        NSRect dStart = NSMakeRect(171, 344, 560, 380);
        NSPoint dMouse0 = NSMakePoint(396, 617);
        NSRect d0 = DeskDragFrame(dStart, dMouse0, dMouse0);
        NSRect d1 = DeskDragFrame(dStart, dMouse0, NSMakePoint(489, 633));
        NSRect d2 = DeskDragFrame(dStart, dMouse0, NSMakePoint(104, 201));
        printf("  窗口起点(171,344)，鼠标按下(396,617)\n");
        Say(NSEqualPoints(d0.origin, dStart.origin), @"光标没动，窗口也不动");
        Say(fabs((d1.origin.x - dStart.origin.x) - 93) < 0.5 &&
            fabs((d1.origin.y - dStart.origin.y) - 16) < 0.5,
            @"光标右移 93pt 上移 16pt，窗口平移 (%.0f,%.0f)",
            d1.origin.x - dStart.origin.x, d1.origin.y - dStart.origin.y);
        Say(fabs((d2.origin.x - dStart.origin.x) + 292) < 0.5 &&
            fabs((d2.origin.y - dStart.origin.y) + 416) < 0.5,
            @"往回拖按同样的增量算，不累积漂移 (%.0f,%.0f)",
            d2.origin.x - dStart.origin.x, d2.origin.y - dStart.origin.y);
        // 视图是翻转的：按下点(view 225,21) 在屏幕上比窗口原点低 (294-21)，
        // 拖动后它必须仍停在光标正下方 —— 这条正是当初写错的地方
        CGFloat pressX = 225, pressFromTop = 21;
        CGFloat px0 = dStart.origin.x + pressX;
        CGFloat py0 = dStart.origin.y + (294 - pressFromTop);
        CGFloat px1 = d1.origin.x + pressX;
        CGFloat py1 = d1.origin.y + (294 - pressFromTop);
        Say(fabs((px1 - px0) - 93) < 0.5 && fabs((py1 - py0) - 16) < 0.5,
            @"按下点跟着光标一起走，没有和光标错开");

        printf("\n活动监视器：几何、排序与刻度换算\n");
        DeskMonitorView *mv = [[DeskMonitorView alloc] initWithRows:@[]];
        Say(NSWidth(mv.bounds) == kMonitorViewWidth && NSHeight(mv.bounds) == kMonitorViewHeight,
            @"组件本体 %.0fx%.0fpt（和定稿尺寸一致）", kMonitorViewWidth, kMonitorViewHeight);
        // 四榜拼起来必须正好铺满内区：不许重叠，也不许留出空带（"铺满"是硬要求）
        NSRect quads[4], u = NSZeroRect;
        BOOL overlap = NO, escaped = NO;
        for (int m = 0; m < 4; m++) {
            quads[m] = MonitorQuadFor(mv, m);
            for (int k = 0; k < m; k++) {
                NSRect both = NSIntersectionRect(quads[k], quads[m]);
                if (NSWidth(both) > 1.0 && NSHeight(both) > 1.0) overlap = YES;
            }
            u = NSUnionRect(u, quads[m]);
        }
        NSRect inner = MonitorGridInnerFor(mv.bounds);
        Say(!overlap, @"四个象限互不重叠");
        Say(fabs(NSMinX(u) - NSMinX(inner)) <= 1.0 && fabs(NSMaxX(u) - NSMaxX(inner)) <= 1.0,
            @"横向铺满内区（象限 %.0f..%.0f，内区 %.0f..%.0f）",
            NSMinX(u), NSMaxX(u), NSMinX(inner), NSMaxX(inner));
        Say(fabs(NSMinY(u) - NSMinY(inner)) <= 1.0 && fabs(NSMaxY(u) - NSMaxY(inner)) <= 1.0,
            @"纵向铺满内区且不越界（象限 %.0f..%.0f，内区 %.0f..%.0f）",
            NSMinY(u), NSMaxY(u), NSMinY(inner), NSMaxY(inner));
        // 每一行都得待在自己那一格里：越界就是当初"第四行画到下一榜头上"那个 bug
        for (int m = 0; m < 4; m++) {
            NSRect q = MonitorQuadFor(mv, m);
            for (int r = 0; r < kMonitorRowsPerQuadrant; r++) {
                NSRect row = [mv rowRectAtMetric:m row:r in:mv.bounds];
                if (!NSContainsRect(q, NSInsetRect(row, -4, -2))) {
                    escaped = YES;
                    Say(NO, @"榜 %d 第 %d 行越出格子（行 y=%.0f..%.0f，格子 y=%.0f..%.0f）",
                        m, r, NSMinY(row), NSMaxY(row), NSMinY(q), NSMaxY(q));
                }
            }
        }
        Say(!escaped, @"16 行全部落在各自格子里");

        // 卡尾磁盘子卡：矩形落在四榜下方增量区，四榜矩形不被它挤动；三态 + 哨兵。
        NSRect strip = [mv diskStripRectForVerify];
        Say(fabs(NSWidth(strip) - (kMonitorViewWidth - 2 * kMonitorPadXForVerify)) < 0.5
            && fabs(NSHeight(strip) - kDiskStripHForVerify) < 0.5
            && fabs(NSMinY(strip) - (kMonitorViewHeight - kMonitorPadBottomForVerify - kDiskStripHForVerify)) < 0.5,
            @"完整模式子卡 528×50，贴卡底 14pt 内边距");
        Say(NSMaxY(u) <= NSMinY(strip) && NSMinY(strip) - NSMaxY(u) >= kDiskStripGapForVerify - 1,
            @"四榜下沿与子卡上沿至少 10pt 间隔，四榜没被挤动");
        Say([mv diskUsedFractionForVerify] < 0 && [mv diskStateForVerify] == DeskTotalUnknown
            && [[mv diskRateTextForVerify] isEqualToString:@"↓— ↑—"],
            @"首拍无数据：占比未知 / 状态未知 / 读写印破折号不印假 0");
        DeskStats *ds = [DeskStats new];
        ds.diskTotal = 512e9; ds.diskFree = 200e9;
        ds.diskRead = 1.2e6; ds.diskWrite = 0.8e6;
        [mv updateSystemStats:ds];
        Say(fabs([mv diskUsedFractionForVerify] - 0.609375) < 1e-6
            && [mv diskStateForVerify] == DeskTotalNormal,
            @"312/512 GB = 61%%，落在正常区");
        Say([[mv diskTextForVerify] isEqualToString:@"312.0GB / 512.0GB"]
            && [[mv diskRateTextForVerify] isEqualToString:@"↓1.2M ↑800K"],
            @"容量与读写走十进制 K/M/G：%@ · %@", [mv diskTextForVerify], [mv diskRateTextForVerify]);
        ds.diskFree = 512e9 - 430e9; [mv updateSystemStats:ds];
        Say([mv diskStateForVerify] == DeskTotalHigh, @"84%% 落入黄区");
        ds.diskFree = 512e9 - 492e9; [mv updateSystemStats:ds];
        Say([mv diskStateForVerify] == DeskTotalVeryHigh, @"96%% 落入红区");
        ds.diskFree = -1; [mv updateSystemStats:ds];
        Say([mv diskStateForVerify] == DeskTotalUnknown, @"diskFree 哨兵 -1 回退未知，不印假 100%%");

        Say(kMonitorViewHeight == 458.0, @"横排完整本体 560×458（四榜 398 + 子卡 50 + 间隔 10）");

        mv.netInterface = @"en0";
        mv.netAddress = @"192.168.31.23";
        mv.netIsWiFi = YES;
        Say([[mv networkConnectionText] isEqualToString:@"Wi-Fi · en0"],
            @"网络连接与卡片面板同口径：%@", [mv networkConnectionText]);
        Say([[mv networkIPv4Text] isEqualToString:@"192.168.31.23"],
            @"IPv4 原样显示：%@", [mv networkIPv4Text]);

        mv.netIsWiFi = NO;
        Say([[mv networkConnectionText] isEqualToString:@"有线 · en0"],
            @"有线接口显示为有线：%@", [mv networkConnectionText]);
        mv.netInterface = nil;
        Say([[mv networkConnectionText] isEqualToString:@"未连接"],
            @"无接口显示未连接，不沿用旧接口");
        mv.netInterface = @"en0";
        mv.netAddress = nil;
        Say([[mv networkIPv4Text] isEqualToString:@"—"],
            @"无 IPv4 显示破折号，不伪造 0");

        NSRect netCard = MonitorQuadFor(mv, DeskMonitorMetricNetwork);
        NSRect statusRect = [mv networkStatusRectInCard:netCard];
        Say(fabs(NSMinX(statusRect) - (NSMinX(netCard) + 10.0)) < 0.01
            && fabs(NSMinY(statusRect) - (NSMinY(netCard) + 34.0)) < 0.01
            && fabs(NSWidth(statusRect) - 239.0) < 0.01
            && fabs(NSHeight(statusRect) - 18.0) < 0.01,
            @"横排网络状态条落在卡内 y+34，尺寸 239×18");

        NSRect usage0 = [mv networkUsageRectInCard:netCard column:0 compact:NO];
        Say(fabs(NSMinY(usage0) - (NSMinY(netCard) + 56.0)) < 0.01
            && fabs(NSHeight(usage0) - 16.0) < 0.01,
            @"状态条加入后，横排流量汇总下移到 y+56，高度 16");

        NSRect netRow0 = [mv rowRectAtMetric:DeskMonitorMetricNetwork row:0 in:mv.bounds];
        NSRect netRow3 = [mv rowRectAtMetric:DeskMonitorMetricNetwork row:3 in:mv.bounds];
        Say(NSMinY(netRow0) >= NSMinY(netCard) + 90.0
            && NSMinY(netRow0) <= NSMinY(netCard) + 93.0
            && fabs(NSHeight(netRow0) - 18.0) < 0.01
            && NSContainsRect(netCard, netRow3),
            @"网络榜仍保留 4 行，首行从 y+90 的槽位起、行高 18");

        mv.vertical = YES;
        NSRect verticalNet = [mv tileRectAtMetric:DeskMonitorMetricNetwork in:mv.bounds];
        NSRect verticalStatusEarly = [mv networkStatusRectInCard:verticalNet];
        Say(fabs(NSMinY(verticalStatusEarly) - (NSMinY(verticalNet) + 36.0)) < 0.01
            && fabs(NSHeight(verticalStatusEarly) - 18.0) < 0.01,
            @"竖排网络卡使用 18pt 状态条，位于 y+36");
        NSRect verticalUsage = [mv networkUsageRectInCard:verticalNet column:0 compact:NO];
        Say(fabs(NSMinY(verticalUsage) - (NSMinY(verticalNet) + 58.0)) < 0.01
            && fabs(NSHeight(verticalUsage) - 28.0) < 0.01,
            @"竖排流量汇总几何下移到 y+58、高 28");
        mv.vertical = NO;
        mv.compact = YES;
        Say(NSIsEmptyRect([mv networkStatusRectInCard:netCard]),
            @"简略网络格不新增状态条");
        mv.compact = NO;

        // "和卡片一样"的落点：指标条是贴在文字下面的一根 2pt 整行宽细条（卡片面板 kBarH=2.0），
        // 不是横在字旁边的一段胶囊 —— 用户说的"字体下面有阴影"量的就是这个元素。
        BOOL barBad = NO, colBad = NO;
        for (int m = 0; m < 4; m++) {
            for (int r = 0; r < kMonitorRowsPerQuadrant; r++) {
                NSRect row = [mv rowRectAtMetric:m row:r in:mv.bounds];
                NSRect bar = [DeskMonitorView barRectInRow:row];
                CGFloat histRight = NSMaxX(row);
                CGFloat nowRight = histRight - kMonitorHistWForVerify - kMonitorColGapForVerify;
                CGFloat barW = NSWidth(row) - kMonitorHistWForVerify - kMonitorColGapForVerify;
                if (fabs(NSHeight(bar) - 2.5) > 0.001 || fabs(NSWidth(bar) - barW) > 0.001 ||
                    !NSContainsRect(row, bar)) barBad = YES;
                CGFloat minBarY = m == DeskMonitorMetricNetwork ? 15.0 : 17.0;
                if (NSMinY(bar) < NSMinY(row) + minBarY) barBad = YES;   // 网络 18pt 行 / 其它 24pt 行
                if (NSMaxX(bar) > nowRight + 0.01) barBad = YES;         // 不许拱进 12h 列
                if (nowRight <= NSMinX(row) + 30.0 || histRight <= nowRight + 20.0) colBad = YES;
                if (fabs(NSWidth(row) - 239.0) > 1.0) colBad = YES;      // 560 版四宫格行宽 ≈ 239
            }
        }
        Say(!barBad, @"16 行都只有一根行底 2.5pt 条，且不压 10.5pt 文字、不拱进 12h 列");
        Say(!colBad, @"三列几何成立：名字 / 现在 64pt / 12h 64pt（行宽 %.0f）",
            NSWidth([mv rowRectAtMetric:0 row:0 in:mv.bounds]));
        {
            printf("\n活动监视器：CPU 子卡温度\n");
            DeskMonitorView *tempView = [[DeskMonitorView alloc] initWithRows:@[]];
            BOOL hasTempAPI = [tempView respondsToSelector:@selector(cpuTemp)]
                && [tempView respondsToSelector:@selector(setCpuTemp:)]
                && [tempView respondsToSelector:@selector(temperatureTextForMetric:)];
            Say(hasTempAPI, @"CPU 子卡温度读数接口存在");
            if (hasTempAPI) {
                tempView.cpuTemp = 52.6;
                Say([[tempView temperatureTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"53°C"],
                    @"CPU 温度按整数摄氏度显示：52.6 → 53°C");
                tempView.cpuTemp = -1;
                Say([[tempView temperatureTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"—"],
                    @"CPU 温度未知时显示破折号，不印 -1°C");
                Say([tempView temperatureTextForMetric:DeskMonitorMetricMemory] == nil,
                    @"只有 CPU 子卡显示温度，内存卡不显示");
                BOOL hasStatsUpdate = [tempView respondsToSelector:@selector(updateSystemStats:)];
                Say(hasStatsUpdate, @"活动监视器有统一的系统指标入口");
                if (hasStatsUpdate) {
                    DeskStats *tempStats = [DeskStats new];
                    tempStats.cpu = 34.2; tempStats.cpuTemp = 52.6;
                    tempStats.memUsed = 12e9; tempStats.memTotal = 24e9;
                    tempStats.netRecv = 1.2e6; tempStats.netSend = 0.3e6;
                    tempStats.gpu = 18.0;
                    [tempView updateSystemStats:tempStats];
                    Say(fabs(tempView.totalCPU - 34.2) < 0.001
                        && fabs(tempView.cpuTemp - 52.6) < 0.001
                        && [[tempView temperatureTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"53°C"],
                        @"系统指标入口把同一拍的 CPU 负载与温度送进 CPU 子卡");
                    DeskQuadOffsets tempWarp = DeskQuadOffsetsZero();
                    tempWarp.tl = NSMakeSize(1, 0);
                    tempView.quadOffsets = tempWarp;
                    DeskMonitorView *tempFlat = [tempView flatSourceForVerify];
                    Say(tempFlat != nil && fabs(tempFlat.cpuTemp - 52.6) < 0.001
                        && [[tempFlat temperatureTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"53°C"],
                        @"变形快照保留 CPU 温度，拖角后不会烘出未知值");
                    tempView.quadOffsets = DeskQuadOffsetsZero();
                    Say([[tempView metricLabelForVerify:DeskMonitorMetricCPU]
                            isEqualToString:[NSString stringWithFormat:@"CPU %.0fs", kDeskCPUWindowSeconds]]
                        && [[tempView aggregateTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"整机 34%"],
                        @"完整 CPU 子卡顶部保留 CPU 10s 与整机负载");
                    tempView.compact = YES;
                    Say([[tempView metricLabelForVerify:DeskMonitorMetricCPU] isEqualToString:@"CPU 53°C"]
                        && [[tempView aggregateTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"34%"],
                        @"简略 CPU 子卡顶部显示 CPU 53°C 与 34%%，给状态徽章留位");
                    tempView.cpuTemp = -1;
                    Say([[tempView metricLabelForVerify:DeskMonitorMetricCPU] isEqualToString:@"CPU —"]
                        && [[tempView aggregateTextForMetric:DeskMonitorMetricCPU] isEqualToString:@"34%"],
                        @"简略 CPU 子卡温度未知时显示 CPU —，不印负温度");
                    tempView.compact = NO;
                }
            }
        }
        {
            // 用户原话："uu 显示 20.2 但总 cpu 显示 11.1，总数还没单个进程大"。
            // 根因是两套分母：sysmon 的 s.cpu 除以 total（整机 %），procs 的 p.cpu 除以 wall
            // （单核 %）。现在把榜头换算到同一把尺，这条断言钉住"总 ≥ 任意一行"由构造成立。
            NSMutableArray<DeskProc *> *sc = [NSMutableArray array];
            for (int i = 0; i < 8; i++) {
                DeskProc *p = [DeskProc new];
                p.pid = (pid_t)(5000 + i); p.name = [NSString stringWithFormat:@"s%d", i];
                p.cpu = 20.2 - i; p.mem = 2e8; p.energy = 30.0 - i * 2; p.wakeups = 5; p.sockets = 3;
                [sc addObject:p];
            }
            mv.totalCPU = 11.1;                       // 整机口径，和卡片面板同一个数
            [mv updateRows:sc];
            NSString *agg = [mv aggregateTextForMetric:DeskMonitorMetricCPU];
            // CPU 整块改成「占整机」的口径（满值 100%）：用户原话是
            // "总的为什么会显示 173%，CPU 总量不是应该 100% 吗"。
            // 之前榜头是"各核加起来"（12 核满载 1200%），人根本读不出那是上限。
            NSInteger cores = (NSInteger)[NSProcessInfo.processInfo activeProcessorCount];
            if (cores < 1) cores = 1;
            double aggV = [agg doubleValue];          // "整机 11%" 这种串 doubleValue 取不到数
            NSString *aggNum = [agg substringFromIndex:agg.length >= 3 ? 3 : 0];  // 跳过「整机 」
            aggV = [aggNum doubleValue];
            Say([agg hasPrefix:@"整机"], @"CPU 榜头写明分母：「%@」（整机口径，满值 100%%）", agg);
            Say(aggV >= 0 && aggV <= 100, @"CPU 榜头「%@」落在 0~100%% 之间，不再是 12 核加总的 1200%%", agg);
            Say(fabs(aggV - 11.1) <= 0.5, @"CPU 榜头就是整机负载本身（11.1%% → %@）", agg);
            Say([[mv metricLabelForVerify:DeskMonitorMetricCPU]
                    isEqualToString:[NSString stringWithFormat:@"CPU %.0fs", kDeskCPUWindowSeconds]],
                @"CPU 象限标题标出窗口= %@", [mv metricLabelForVerify:DeskMonitorMetricCPU]);
            Say([[mv metricLabelForVerify:DeskMonitorMetricMemory] isEqualToString:@"内存 GiB"],
                @"内存象限标题标出进制= %@", [mv metricLabelForVerify:DeskMonitorMetricMemory]);
            Say([[mv metricLabelForVerify:DeskMonitorMetricEnergy] isEqualToString:@"能耗"],
                @"能耗象限不再标「估」= %@", [mv metricLabelForVerify:DeskMonitorMetricEnergy]);
            {   // 被应用窗口完全盖住时：数据照收，但不把 60fps 帧表叫起来（不可见的重画纯属白烧）
                __block NSInteger frames = 0;
                void (^saved)(void) = mv.onNeedFrames;
                mv.onNeedFrames = ^{ frames++; };
                mv.drawSuppressed = YES;
                [mv updateRows:sc];
                Say(frames == 0, @"被盖住时 updateRows 收数据但不叫帧表（frames=%ld）", (long)frames);
                mv.drawSuppressed = NO;
                [mv updateRows:sc];
                Say(frames > 0, @"露出来后恢复绘制（frames=%ld）", (long)frames);
                mv.onNeedFrames = saved;
            }
            mv.totalMemUsed = 12.0 * 1024.0 * 1024.0 * 1024.0;
            mv.totalMemPhys = 24.0 * 1024.0 * 1024.0 * 1024.0;
            NSString *memAgg = [mv aggregateTextForMetric:DeskMonitorMetricMemory];
            Say([memAgg isEqualToString:@"12.0/24 GiB"],
                @"内存榜头同用 1024³ 的 GiB 并写明单位= %@", memAgg);
            // 榜头和每行现在同一把尺（占整机），所以"总 ≥ 任意一行"必须成立
            NSString *cpuRow0 = [mv valueTextFor:sc[0] metric:DeskMonitorMetricCPU];
            double row0 = [cpuRow0 doubleValue];
            Say(aggV >= row0, @"榜头「%@」≥ 榜内最大行「%@」（同一把尺：占整机）", agg, cpuRow0);
            // 能耗榜头不能再是自造单位的绝对和，而且分母必须写在脸上
            NSString *ea = [mv aggregateTextForMetric:DeskMonitorMetricEnergy];
            Say([ea hasPrefix:@"前4名占可读进程"], @"能耗榜头改成比例读数并写明分母：「%@」，不再印 191 那种没单位的数", ea);
            // "前4名占可读进程 59%"：前 9 个 UTF-16 单元是「前4名占可读进程」加一个空格，跳过它们再取数
            double pct = [[ea substringFromIndex:9] doubleValue];
            double total = 0; for (DeskProc *p in sc) total += p.energy;
            double top4 = 0; for (int i = 0; i < 4; i++) top4 += sc[i].energy;
            Say(fabs(pct - top4 / total * 100.0) <= 1.0,
                @"前4名占可读进程 %.0f%% 与独立算出的 %.1f%% 对得上", pct, top4 / total * 100.0);
            // 网络榜：榜头是系统收发速率，每行是进程收发速率；连接数不再是主值。
            for (int i = 0; i < 8; i++) {
                DeskProc *p = sc[i];
                p.netInRate = 1.8e6 - i * 0.15e6;
                p.netOutRate = 0.9e6 - i * 0.05e6;
            }
            mv.totalNetRecv = 2.5e6;
            mv.totalNetSend = 1.2e6;
            [mv updateRows:sc];
            NSString *na = [mv aggregateTextForMetric:DeskMonitorMetricNetwork];
            Say([na isEqualToString:@"系统 ↓2.5M ↑1.2M"],
                @"网络榜头 = 系统收发速率「%@」", na);
            NSString *netRow = [mv valueTextFor:sc[0] metric:DeskMonitorMetricNetwork];
            Say([netRow isEqualToString:@"↓1.8M ↑900K"],
                @"网络每行 = 该进程收发速率「%@」", netRow);
            Say([mv pidAtMetric:DeskMonitorMetricNetwork row:0] == sc[0].pid,
                @"网络榜按流量排名：第一行是收发最大的进程");
            DeskProc *idle = [DeskProc new];
            idle.pid = 7777; idle.name = @"idle"; idle.netInRate = 0; idle.netOutRate = 0;
            Say([[mv valueTextFor:idle metric:DeskMonitorMetricNetwork] isEqualToString:@"↓0K ↑0K"],
                @"0 流量也带单位，不印裸 0");
            DeskProc *nul = [DeskProc new];
            nul.pid = 7778; nul.name = @"nul"; nul.netInRate = -1; nul.netOutRate = -1;
            Say([[mv valueTextFor:nul metric:DeskMonitorMetricNetwork] isEqualToString:@"—"],
                @"流量还没基线时印「—」，不印负速率");
            mv.totalNetRecv = -1; mv.totalNetSend = -1;
            Say([[mv aggregateTextForMetric:DeskMonitorMetricNetwork] isEqualToString:@"—"],
                @"系统流量未知时榜头印「—」");
            mv.totalNetRecv = 2.5e6; mv.totalNetSend = 1.2e6;
            // ---- 卡面内置总量临界条：默认值/三态边界/哨兵/刻线换算/存档往返/几何/夹取/三档状态色 ----
            {
                DeskTotalConfig d = DeskTotalConfigDefault();
                Say(d.cpu.high == 70 && d.cpu.crit == 90 && d.mem.high == 75 && d.mem.crit == 90
                    && d.energy.high == 60 && d.energy.crit == 85 && d.net.high == 60 && d.net.crit == 85,
                    @"默认临界 CPU 70/90 · 内存 75/90 · 能耗 60/85 · 网络 60/85");
                Say(d.refPower == 30 && fabs(d.refBandwidth - 12.5e6) < 1,
                    @"默认参考分母：功率 30W · 带宽 100Mbps=12.5MB/s");
                Say(DeskTotalStateForFraction(DeskMonitorMetricCPU, 0.50, d) == DeskTotalNormal
                    && DeskTotalStateForFraction(DeskMonitorMetricCPU, 0.70, d) == DeskTotalHigh
                    && DeskTotalStateForFraction(DeskMonitorMetricCPU, 0.90, d) == DeskTotalVeryHigh
                    && DeskTotalStateForFraction(DeskMonitorMetricCPU, -1, d) == DeskTotalUnknown,
                    @"CPU 三态 + 哨兵：50%%正常 / 70%%过高 / 90%%很高 / -1未知");
                Say(DeskTotalStateForFraction(DeskMonitorMetricMemory, 0.74, d) == DeskTotalNormal
                    && DeskTotalStateForFraction(DeskMonitorMetricMemory, 0.75, d) == DeskTotalHigh
                    && DeskTotalStateForFraction(DeskMonitorMetricMemory, 0.90, d) == DeskTotalVeryHigh,
                    @"内存临界 75/90 边界含等号");
                Say(DeskTotalStateForFraction(DeskMonitorMetricCPU, 1.5, d) == DeskTotalVeryHigh,
                    @"超 100%% 仍是很高（绘制夹到满条，状态不越界）");
                Say([DeskTotalStateText(DeskTotalNormal) isEqualToString:@"正常"]
                    && [DeskTotalStateText(DeskTotalHigh) isEqualToString:@"过高"]
                    && [DeskTotalStateText(DeskTotalVeryHigh) isEqualToString:@"很高"]
                    && [DeskTotalStateText(DeskTotalUnknown) isEqualToString:@"未知"],
                    @"状态文案：正常 / 过高 / 很高 / 未知");
                Say([DeskTotalTickText(DeskMonitorMetricCPU, 70, d) isEqualToString:@"70%"]
                    && [DeskTotalTickText(DeskMonitorMetricEnergy, 60, d) isEqualToString:@"18W"]
                    && [DeskTotalTickText(DeskMonitorMetricEnergy, 85, d) isEqualToString:@"25.5W"]
                    && [DeskTotalTickText(DeskMonitorMetricNetwork, 60, d) isEqualToString:@"7.5M"]
                    && [DeskTotalTickText(DeskMonitorMetricNetwork, 85, d) isEqualToString:@"10.6M"],
                    @"刻线数字随分母换算：CPU 70%% · 能耗 18W/25.5W · 网络 7.5M/10.6M");
                DeskTotalConfig rt = DeskTotalConfigFromString(DeskTotalConfigString(d));
                Say(rt.cpu.high == d.cpu.high && rt.net.crit == d.net.crit
                    && rt.refPower == d.refPower && fabs(rt.refBandwidth - d.refBandwidth) < 1,
                    @"配置存档往返一致（字符串编解码不丢值）");
                Say(DeskTotalConfigFromString(@"垃圾").refPower == 30,
                    @"坏存档退回默认，不崩");
                // 全 0 的阈值（存档写坏）必须退回默认，否则 pct>=0 恒成立，卡面永远「很高」
                DeskTotalConfig zeroed = DeskTotalConfigFromString(
                    @"0,0,0,0,0,0,0,0,30,12500000");
                Say(zeroed.cpu.high == 70 && zeroed.cpu.crit == 90
                    && zeroed.mem.high == 75 && zeroed.mem.crit == 90
                    && zeroed.energy.high == 60 && zeroed.energy.crit == 85
                    && zeroed.net.high == 60 && zeroed.net.crit == 85,
                    @"全 0 阈值退回默认（0,0,0,0,0,0,0,0,30,12500000）");
                Say(DeskTotalStateForFraction(DeskMonitorMetricCPU, 0.10, zeroed) == DeskTotalNormal,
                    @"退回默认后 10%% 不再误判「很高」");
                DeskTotalConfig halfbad = DeskTotalConfigFromString(@"70,90,75,90,0,85,60,85,30,12500000");
                Say(halfbad.cpu.high == 70 && halfbad.cpu.crit == 90
                    && halfbad.energy.high == 60 && halfbad.energy.crit == 85,
                    @"只坏一项时，好项保留、坏项退回默认");
                DeskTotalConfig inverted = DeskTotalConfigFromString(@"90,70,75,90,60,85,60,85,30,12500000");
                Say(inverted.cpu.high == 70 && inverted.cpu.crit == 90,
                    @"过高≥很高 这种倒置也退回默认");
                DeskMonitorView *tv = [[DeskMonitorView alloc] initWithRows:@[]];
                Say(tv.showTotals == YES, @"临界条默认开");
                tv.totalCPU = 76; tv.totalMemUsed = 21.8 * 1073741824.0; tv.totalMemPhys = 24.0 * 1073741824.0;
                tv.totalEnergy = 12.4; tv.totalNetRecv = 7.0e6; tv.totalNetSend = 1.9e6;
                Say([tv totalStateForMetric:DeskMonitorMetricCPU] == DeskTotalHigh
                    && [tv totalStateForMetric:DeskMonitorMetricMemory] == DeskTotalVeryHigh
                    && [tv totalStateForMetric:DeskMonitorMetricEnergy] == DeskTotalNormal
                    && [tv totalStateForMetric:DeskMonitorMetricNetwork] == DeskTotalHigh,
                    @"卡面状态：CPU 76%%过高 · 内存 91%%很高 · 能耗 12.4W正常 · 网络 8.9M过高");
                tv.totalCPU = -1; tv.totalNetRecv = -1; tv.totalNetSend = -1;
                Say([tv totalFractionForMetric:DeskMonitorMetricCPU] < 0
                    && [tv totalStateForMetric:DeskMonitorMetricCPU] == DeskTotalUnknown
                    && [tv totalStateForMetric:DeskMonitorMetricNetwork] == DeskTotalUnknown,
                    @"哨兵 -1 → 占比负、状态未知（不印假 0）");
                NSRect tq = MonitorQuadFor(tv, 0);
                NSRect tb = [tv totalBarRectInQuad:tq];
                Say(fabs(NSHeight(tb) - 6.0) < 0.01 && fabs(NSWidth(tb) - (NSWidth(tq) - 20.0)) < 0.01
                    && NSContainsRect(tq, tb),
                    @"临界条几何：高 6pt · 宽=格宽-2×10 · 落在格内");
                DeskPalette ph = DeskPaletteHUD();
                Say(ph.high && ph.crit && ph.unknown,
                    @"状态色齐全（过高/很高/未知）");
            }
            // 榜内每行也得自带单位、而且和榜头同一把尺：CPU 行印的是占整机的百分比
            // （单核百分点 ÷ 核数），这样"总数 ≤ 100%"在每一行都成立
            NSString *cpuRow = cpuRow0;
            Say([cpuRow hasSuffix:@"%"], @"CPU 每行「%@」带 %%", cpuRow);
            Say(fabs(row0 - 20.2 / (double)cores) <= 0.06,
                @"CPU 每行「%@」= 单核 20.2 ÷ %ld 核 = 占整机 %.2f%%", cpuRow, (long)cores, 20.2 / (double)cores);
            Say(row0 <= 100.0, @"CPU 每行也不会超过 100%%（占整机，满值 100%%）");
            // 悬停浮层的摆位：三条规矩各有断言
            // ① 放在鼠标左边（不挡光标）；② 左边放不下才改放右边；
            // ③ 整块落在 visibleFrame 里 —— 菜单栏不在 visibleFrame 内，所以它压不到菜单栏。
            //    之前是拿行矩形换算的：行矩形已被 convertRect:toView:nil 转成窗口坐标（下原点），
            //    代码又按视图坐标（上原点）减了一次，y 轴倒了两次，位置跑到屏幕顶边外，
            //    macOS 只能把窗夹回屏幕顶端 —— 浮层于是压在菜单栏上（用户报的就是这个）。
            {
                NSRect screen = NSMakeRect(0, 0, 1512, 945);
                NSRect vf = NSMakeRect(0, 90, 1512, 825);   // visibleFrame：上沿不含菜单栏
                NSSize bs = kDeskMonitorHoverSize;
                NSPoint mid = NSMakePoint(900, 500);
                NSRect r = DeskHoverBubbleRect(mid, bs, vf);
                Say(NSMaxX(r) <= mid.x, @"浮层在鼠标左边：右边 %.0f ≤ 鼠标 x %.0f",
                    NSMaxX(r), mid.x);
                Say(NSMaxY(r) <= NSMaxY(vf), @"浮层不越过可视区上沿（%.0f ≤ %.0f），压不到菜单栏",
                    NSMaxY(r), NSMaxY(vf));
                Say(NSMinY(r) >= NSMinY(vf) && NSMinX(r) >= NSMinX(vf) && NSMaxX(r) <= NSMaxX(vf),
                    @"浮层整块落在可视区里 (%.0f,%.0f %.0fx%.0f)", r.origin.x, r.origin.y,
                    r.size.width, r.size.height);
                // 鼠标贴着屏幕左边缘时，左边放不下 → 必须改放右边，不能跑到屏幕外
                NSPoint edge = NSMakePoint(30, 500);
                NSRect r2 = DeskHoverBubbleRect(edge, bs, vf);
                Say(NSMinX(r2) >= NSMinX(vf) && NSMaxX(r2) <= NSMaxX(vf),
                    @"鼠标在屏幕左边缘时浮层仍留在可视区内 (x=%.0f)", NSMinX(r2));
                // 鼠标贴着顶部时，浮层整体下移，不越到菜单栏上
                NSPoint top = NSMakePoint(900, NSMaxY(vf) - 10);
                NSRect r3 = DeskHoverBubbleRect(top, bs, vf);
                Say(NSMaxY(r3) <= NSMaxY(vf) && NSMinY(r3) >= NSMinY(vf),
                    @"鼠标在可视区顶端时浮层被压回区内 (y=%.0f 高 %.0f)", NSMinY(r3), r3.size.height);
                (void)screen;
            }
            // 能耗每行原来就是那个 "191" —— 自造单位的裸分。现在是占比，且分母和榜头同一个
            NSString *enRow = [mv valueTextFor:sc[0] metric:DeskMonitorMetricEnergy];
            Say([enRow hasSuffix:@"%"] && [enRow doubleValue] <= 100.0,
                @"能耗每行「%@」是占比，不再印没单位的裸分", enRow);
            Say(fabs(mv.energyShareTotal - total) < 0.001,
                @"分母只有一套：energyShareTotal %.1f == 独立求和 %.1f", mv.energyShareTotal, total);
            Say(fabs([enRow doubleValue] - sc[0].energy / mv.energyShareTotal * 100.0) <= 1.0,
                @"每行「%@」= 这一行的分 / 全部分之和", enRow);
            {   // 全是 0 的那一拍不许把 nan% 印上屏
                NSMutableArray<DeskProc *> *zx = [NSMutableArray array];
                for (int i = 0; i < 3; i++) {
                    DeskProc *p = [DeskProc new];
                    p.pid = (pid_t)(6000 + i); p.name = [NSString stringWithFormat:@"z%d", i];
                    p.cpu = 0; p.mem = 1; p.energy = 0; p.wakeups = 0; p.sockets = 0;
                    [zx addObject:p];
                }
                [mv updateRows:zx];
                NSString *zz = [mv valueTextFor:zx[0] metric:DeskMonitorMetricEnergy];
                Say([zz hasSuffix:@"%"] && ![zz.lowercaseString containsString:@"nan"]
                    && ![zz.lowercaseString containsString:@"inf"], @"能耗全 0 时读数「%@」不是 nan", zz);
                [mv updateRows:sc];   // 恢复现场
            }
            {   // 哨兵值不许印成负数：procs.m 里"这一拍还没有上一拍可比"用 -1 表示，
                // 照着印百分比会得到 "-1.0%"（实测气泡里就出现过）。未知就是未知，印"—"。
                DeskProc *sn = [DeskProc new];
                sn.pid = 7501; sn.name = @"sn"; sn.cpu = -1; sn.energy = -1;
                sn.wakeups = -1; sn.sockets = 0;
                NSString *sc1 = [mv valueTextFor:sn metric:DeskMonitorMetricCPU];
                NSString *sc2 = [mv valueTextFor:sn metric:DeskMonitorMetricEnergy];
                Say([sc1 isEqualToString:@"—"], @"CPU 哨兵(-1)印「%@」而不是负的百分比", sc1);
                Say([sc2 isEqualToString:@"—"], @"能耗哨兵(-1)印「%@」而不是假零", sc2);
            }
            {   // 同一榜一种进制：行内内存和榜头都用 1024³ 的 GiB。
                DeskProc *mp = [DeskProc new];
                mp.pid = 7001; mp.name = @"mem"; mp.cpu = 0; mp.energy = 0;
                mp.wakeups = 0; mp.sockets = 0;
                mp.mem = 1.5 * 1073741824.0;
                NSString *big = [mv valueTextFor:mp metric:DeskMonitorMetricMemory];
                Say([big isEqualToString:@"1.5G"],
                    @"1.5 GiB →「%@」（GiB 制，和榜头同一进制）", big);
                mp.mem = 926 * 1048576.0;
                NSString *small = [mv valueTextFor:mp metric:DeskMonitorMetricMemory];
                Say([small isEqualToString:@"926M"], @"926 MiB →「%@」", small);
                mp.mem = 512 * 1024.0;
                NSString *tiny = [mv valueTextFor:mp metric:DeskMonitorMetricMemory];
                Say([tiny isEqualToString:@"512K"], @"512 KiB →「%@」（不印假零）", tiny);
            }
        }

        printf("\n活动监视器：简略模式（272×142，每榜 1 名）\n");
        {
            DeskMonitorView *cv = [[DeskMonitorView alloc] initWithRows:@[]];
            cv.compact = YES;
            Say(NSWidth(cv.bounds) == kMonitorViewCompactWidth
                && NSHeight(cv.bounds) == kMonitorViewCompactHeight,
                @"简略本体 %.0fx%.0fpt",
                kMonitorViewCompactWidth, kMonitorViewCompactHeight);
            Say([DeskMonitorView cardSizeCompact:YES].width == kMonitorViewCompactWidth
                && [DeskMonitorView cardSizeCompact:NO].width == kMonitorViewWidth,
                @"尺寸口按模式返回：简略 %.0f / 完整 %.0f",
                [DeskMonitorView cardSizeCompact:YES].width,
                [DeskMonitorView cardSizeCompact:NO].width);

            NSRect ct[4], cu = NSZeroRect;
            BOOL cOverlap = NO, cGeoBad = NO;
            for (int m = 0; m < 4; m++) {
                ct[m] = [cv tileRectAtMetric:m in:cv.bounds];
                for (int k = 0; k < m; k++) {
                    NSRect both = NSIntersectionRect(ct[k], ct[m]);
                    if (NSWidth(both) > 1.0 && NSHeight(both) > 1.0) cOverlap = YES;
                }
                cu = NSUnionRect(cu, ct[m]);
                CGFloat wantX = kCompactPadForVerify + (m % 2) * (120.0 + kCompactGapForVerify);
                CGFloat wantY = kCompactPadForVerify + (m / 2) * (55.0 + kCompactGapForVerify);
                if (fabs(NSMinX(ct[m]) - wantX) > 0.6 || fabs(NSMinY(ct[m]) - wantY) > 0.6
                    || fabs(NSWidth(ct[m]) - 120.0) > 0.6 || fabs(NSHeight(ct[m]) - 55.0) > 0.6)
                    cGeoBad = YES;
            }
            Say(!cOverlap, @"简略四格互不重叠");
            Say(!cGeoBad, @"四格都是 120×55，落在 12pt 外边距 + 8pt 间距上");
            NSRect cStrip = [cv diskStripRectForVerify];
            Say(fabs(NSWidth(cStrip) - (kMonitorViewCompactWidth - 2 * kCompactPadForVerify)) < 0.5
                && fabs(NSHeight(cStrip) - kDiskStripHForVerify) < 0.5
                && fabs(NSMinY(cStrip) - (kMonitorViewCompactHeight - kCompactPadForVerify - kDiskStripHForVerify)) < 0.5,
                @"简略模式子卡 248×50，贴卡底 12pt 内边距");
            NSRect cInner = NSMakeRect(kCompactPadForVerify, kCompactPadForVerify,
                                       kMonitorViewCompactWidth - 2 * kCompactPadForVerify,
                                       kMonitorViewCompactHeight - kDiskStripHForVerify
                                       - kDiskStripGapCompactForVerify - 2 * kCompactPadForVerify);
            Say(fabs(NSMinX(cu) - NSMinX(cInner)) <= 0.6 && fabs(NSMaxX(cu) - NSMaxX(cInner)) <= 0.6
                && fabs(NSMinY(cu) - NSMinY(cInner)) <= 0.6 && fabs(NSMaxY(cu) - NSMaxY(cInner)) <= 0.6,
                @"四格铺满内区：%.0f..%.0f × %.0f..%.0f",
                NSMinX(cu), NSMaxX(cu), NSMinY(cu), NSMaxY(cu));
            Say(NSEqualRects([cv rowRectAtMetric:2 row:0 in:cv.bounds], ct[2])
                && NSEqualRects([cv rowRectAtMetric:2 row:1 in:cv.bounds], NSZeroRect),
                @"简略模式 row 0 就是整格，row 1 不存在");

            NSMutableArray<DeskProc *> *cp = [NSMutableArray array];
            for (int i = 0; i < 8; i++) {
                DeskProc *p = [DeskProc new];
                p.pid = (pid_t)(9000 + i);
                p.name = [NSString stringWithFormat:@"compact%d", i];
                p.cpu = 24.0 - i * 2.0;
                p.mem = (3.0 - i * 0.2) * 1073741824.0;
                p.energy = 40.0 - i * 3.0;
                p.wakeups = 2; p.sockets = 1;
                p.netInRate = 2.0e6 - i * 0.2e6;
                p.netOutRate = 1.0e6 - i * 0.1e6;
                [cp addObject:p];
            }
            cv.totalCPU = 30;
            cv.totalMemUsed = 16.0 * 1073741824.0;
            cv.totalMemPhys = 24.0 * 1073741824.0;
            cv.totalNetRecv = 2.5e6; cv.totalNetSend = 1.2e6;
            double cEnergy = 0; for (DeskProc *p in cp) cEnergy += p.energy;
            cv.totalEnergy = cEnergy;
            [cv updateRows:cp];

            NSInteger hm = -1;
            NSPoint center2 = NSMakePoint(NSMidX(ct[2]), NSMidY(ct[2]));
            Say([cv hitTestRowAt:center2 in:cv.bounds metric:&hm] == 0 && hm == 2,
                @"整格命中：点能耗格中心 → 第 2 榜第 0 行");
            Say([cv hitTestRowAt:NSMakePoint(NSMidX(cv.bounds), NSMidY(ct[0]))
                          in:cv.bounds metric:&hm] == -1 && hm == -1,
                @"格缝里不命中，不会误开悬停");

            Say([cv pidAtMetric:0 row:0] == cp[0].pid && [cv pidAtMetric:1 row:0] == cp[0].pid
                && [cv pidAtMetric:2 row:0] == cp[0].pid && [cv pidAtMetric:3 row:0] == cp[0].pid,
                @"四格各留第 1 名（本组数据四个榜都是 cp[0]）");
            Say([[cv aggregateTextForMetric:0] isEqualToString:@"30%"],
                @"简略 CPU 榜头省略「整机」前缀，给温度留位：%@", [cv aggregateTextForMetric:0]);
            Say([[cv aggregateTextForMetric:1] isEqualToString:@"16.0/24 GiB"],
                @"内存榜头同一串：%@", [cv aggregateTextForMetric:1]);
            Say([[cv aggregateTextForMetric:2] hasPrefix:@"占可读"],
                @"简略能耗榜头只留限定词给标签留位：%@", [cv aggregateTextForMetric:2]);
            Say([[cv aggregateTextForMetric:3] isEqualToString:@"3.7M/s"],
                @"简略网络榜头用总速率给内嵌汇总让位：%@", [cv aggregateTextForMetric:3]);

            DeskNetUsageSnapshot usage = {0};
            usage.today = 18.6e9; usage.total7d = 99.4e9; usage.total30d = 426.8e9;
            usage.coveredToday = 86400; usage.covered7d = 7 * 86400; usage.covered30d = 30 * 86400;
            mv.netUsage = usage;
            Say([[mv networkUsageTextAtColumn:0] isEqualToString:@"18.6GB"] &&
                [[mv networkUsageTextAtColumn:1] isEqualToString:@"99.4GB"] &&
                [[mv networkUsageTextAtColumn:2] isEqualToString:@"426.8GB"],
                @"网络卡内嵌三项：今日 / 7 日总量 / 30 日总量 = 18.6GB / 99.4GB / 426.8GB");
            usage.coveredToday = usage.covered7d = usage.covered30d = 0;
            mv.netUsage = usage;
            Say([[mv networkUsageTextAtColumn:0] isEqualToString:@"—"] &&
                [[mv networkUsageTextAtColumn:1] isEqualToString:@"—"] &&
                [[mv networkUsageTextAtColumn:2] isEqualToString:@"—"],
                @"没有记录时三项都印「—」，不拿 0 冒充真实消耗");
            usage.today = 18.6e9; usage.total7d = 99.4e9; usage.total30d = 426.8e9;
            usage.coveredToday = usage.covered7d = usage.covered30d = 60;
            mv.netUsage = usage;
            cv.netUsage = usage;
            Say([[cv networkUsageTextAtColumn:0] isEqualToString:@"18.6G"] &&
                [[cv networkUsageTextAtColumn:1] isEqualToString:@"99.4G"] &&
                [[cv networkUsageTextAtColumn:2] isEqualToString:@"426.8G"],
                @"简略网络卡用短单位：18.6G / 99.4G / 426.8G");
            NSRect netCard = MonitorQuadFor(mv, DeskMonitorMetricNetwork);
            NSRect usage0 = [mv networkUsageRectInCard:netCard column:0 compact:NO];
            NSRect usage1 = [mv networkUsageRectInCard:netCard column:1 compact:NO];
            NSRect usage2 = [mv networkUsageRectInCard:netCard column:2 compact:NO];
            Say(NSContainsRect(netCard, usage0) && NSContainsRect(netCard, usage1) && NSContainsRect(netCard, usage2) &&
                NSMaxX(usage0) <= NSMinX(usage1) && NSMaxX(usage1) <= NSMinX(usage2),
                @"三项汇总的几何互不重叠且全部落在网络卡内");

            NSInteger cores = (NSInteger)[NSProcessInfo.processInfo activeProcessorCount];
            if (cores < 1) cores = 1;
            double wantCPU = (24.0 / (double)cores) / 100.0;
            double wantMem = 3.0 / 24.0;
            double wantEnergy = 40.0 / cEnergy;
            double wantNet = 3.0e6 / 3.7e6;
            Say(fabs([cv barFractionAtMetric:0 row:0] - wantCPU) < 1e-6,
                @"CPU 条长 = 占整机 %.4f（不是相对第 1 名顶满）", [cv barFractionAtMetric:0 row:0]);
            Say(fabs([cv barFractionAtMetric:1 row:0] - wantMem) < 1e-6,
                @"内存条长 = RSS/物理 = %.4f", [cv barFractionAtMetric:1 row:0]);
            Say(fabs([cv barFractionAtMetric:2 row:0] - wantEnergy) < 1e-6,
                @"能耗条长 = 该进程/全部 = %.4f", [cv barFractionAtMetric:2 row:0]);
            Say(fabs([cv barFractionAtMetric:3 row:0] - wantNet) < 1e-6,
                @"网络条长 = 进程/系统 = %.4f", [cv barFractionAtMetric:3 row:0]);
            Say([cv barFractionAtMetric:0 row:0] <= 1.0 && [cv barFractionAtMetric:3 row:0] <= 1.0,
                @"条长都夹在 0~1");
            NSRect cbar = [DeskMonitorView barRectInTile:ct[0]];
            Say(fabs(NSHeight(cbar) - 2.0) < 0.001
                && fabs(NSWidth(cbar) - (120.0 - 2 * 10.0)) < 0.001
                && NSContainsRect(ct[0], cbar),
                @"格内条 2pt、左右各留 10pt、落在格内 (%.0f,%.0f %.0fx%.0f)",
                cbar.origin.x, cbar.origin.y, cbar.size.width, cbar.size.height);

            // 能耗简略卡双条：API 用运行时探测，让缺失功能在这里正常断言失败，而不是编译不过。
            SEL currentBarSel = NSSelectorFromString(@"energyCurrentBarRectInTile:");
            SEL averageBarSel = NSSelectorFromString(@"energyAverageBarRectInTile:");
            SEL averageFractionSel = NSSelectorFromString(@"energyAverageBarFraction");
            SEL showsAverageSel = NSSelectorFromString(@"showsEnergyAverageBar");
            BOOL hasEnergyAverageAPI = [cv respondsToSelector:currentBarSel]
                && [cv respondsToSelector:averageBarSel]
                && [cv respondsToSelector:averageFractionSel]
                && [cv respondsToSelector:showsAverageSel]
                && [cv respondsToSelector:NSSelectorFromString(@"setEnergyAverage24h:")]
                && [cv respondsToSelector:NSSelectorFromString(@"setEnergyAverageCovered24h:")];
            Say(hasEnergyAverageAPI, @"能耗简略卡提供 24h 平均条的数据口与几何口");
            if (hasEnergyAverageAPI) {
                typedef NSRect (*RectForRectIMP)(id, SEL, NSRect);
                typedef double (*DoubleIMP)(id, SEL);
                typedef BOOL (*BoolIMP)(id, SEL);
                [cv setValue:@12.6 forKey:@"energyAverage24h"];
                [cv setValue:@(24.0 * 3600.0) forKey:@"energyAverageCovered24h"];
                NSRect energyCurrent = ((RectForRectIMP)[cv methodForSelector:currentBarSel])(cv, currentBarSel, ct[2]);
                NSRect energyAverage = ((RectForRectIMP)[cv methodForSelector:averageBarSel])(cv, averageBarSel, ct[2]);
                Say(fabs(NSHeight(energyCurrent) - 2.0) < 0.001
                    && fabs(NSHeight(energyAverage) - 2.0) < 0.001
                    && fabs(NSWidth(energyCurrent) - 100.0) < 0.001
                    && fabs(NSWidth(energyAverage) - 100.0) < 0.001
                    && NSContainsRect(ct[2], energyCurrent) && NSContainsRect(ct[2], energyAverage),
                    @"能耗双条都是 2pt × 100pt，且落在 120×55 小卡内");
                Say(fabs((NSMinY(energyAverage) - NSMaxY(energyCurrent)) - 4.0) < 0.001,
                    @"24h 平均条紧贴当前条下方，间隔 4pt（不是盖在同一位置）");
                double averageFraction = ((DoubleIMP)[cv methodForSelector:averageFractionSel])(cv, averageFractionSel);
                Say(fabs(averageFraction - 0.42) < 1e-6,
                    @"24h 平均条按同一 30W 参考功率换算：12.6W → %.2f", averageFraction);
                [cv setValue:@0 forKey:@"energyAverageCovered24h"];
                averageFraction = ((DoubleIMP)[cv methodForSelector:averageFractionSel])(cv, averageFractionSel);
                Say(averageFraction < 0, @"24h 无历史时返回未知哨兵，不画假 0 平均条");
                BOOL showsAverage = ((BoolIMP)[cv methodForSelector:showsAverageSel])(cv, showsAverageSel);
                Say(showsAverage, @"显示临界条时能耗小卡显示 24h 平均轨道");
                cv.showTotals = NO;
                showsAverage = ((BoolIMP)[cv methodForSelector:showsAverageSel])(cv, showsAverageSel);
                NSRect fallbackCurrent = ((RectForRectIMP)[cv methodForSelector:currentBarSel])(cv, currentBarSel, ct[2]);
                Say(!showsAverage && NSEqualRects(fallbackCurrent, [DeskMonitorView barRectInTile:ct[2]]),
                    @"关掉临界条时收回平均条，当前条退回原底部位置");
                cv.showTotals = YES;
            }

            // 哨兵/未知分母不许画假条。CPU 要把整组都打成 -1 才能守住"榜首行"：
            // 只改第一行的话，第二行会顶上榜单，条长照样非零（测的就不是哨兵了）。
            for (DeskProc *p in cp) p.cpu = -1;
            [cv updateRows:cp];
            Say([cv barFractionAtMetric:0 row:0] == 0, @"CPU 整榜哨兵 -1 时条长为 0");
            for (NSInteger i = 0; i < (NSInteger)cp.count; i++) cp[i].cpu = 24.0 - i * 2.0;
            [cv updateRows:cp];
            double savedPhys = cv.totalMemPhys;
            cv.totalMemPhys = 0;
            [cv updateRows:cp];
            Say([cv barFractionAtMetric:1 row:0] == 0, @"物理内存未知时内存条长为 0");
            cv.totalMemPhys = savedPhys;
            cv.totalNetRecv = -1;
            [cv updateRows:cp];
            Say([cv barFractionAtMetric:3 row:0] == 0, @"系统流量未知时网络条长为 0");
            cv.totalNetRecv = 2.5e6;
            [cv updateRows:cp];

            // 12h 数据仍按拍算好：简略不画，切回完整模式不能出现空窗
            __block double histCov = 0;
            cv.historyForPid = ^double(pid_t pid, DeskHistMetric hm, double *covered) {
                (void)pid; (void)hm;
                if (covered) *covered = 12.0 * 3600.0;
                histCov = 12.0 * 3600.0;
                return 5.0;
            };
            cv.historyTotalForPid = ^double(pid_t pid, double *covered) {
                (void)pid;
                if (covered) *covered = 12.0 * 3600.0;
                return 3.4e9;
            };
            // 能耗「12h 占比」的分母走另一个取数口（整机 12h 平均），不喂就只会印「—」
            cv.historySystemForMetric = ^double(DeskHistMetric hm, double *covered) {
                (void)hm;
                if (covered) *covered = 12.0 * 3600.0;
                return 10.0;
            };
            [cv updateRows:cp];
            Say(histCov > 0 && ![[cv historyTextAtMetric:2 row:0] isEqualToString:@"—"],
                @"简略模式仍算好第 0 行的 12h：%@", [cv historyTextAtMetric:2 row:0]);
            cv.historyForPid = nil; cv.historyTotalForPid = nil; cv.historySystemForMetric = nil;

            // 形变尺寸/素材源：简略的画布也要按 272×142 算
            NSSize cflat = [DeskMonitorView windowSizeWarped:NO compact:YES];
            NSSize cwarp = [DeskMonitorView windowSizeWarped:YES compact:YES];
            Say(cflat.width == kMonitorViewCompactWidth && cflat.height == kMonitorViewCompactHeight,
                @"简略未变形窗口 == %.0fx%.0f", cflat.width, cflat.height);
            Say(cwarp.width == kMonitorViewCompactWidth + 120.0
                && cwarp.height == kMonitorViewCompactHeight + 120.0,
                @"简略变形窗口各边外扩 60pt = %.0fx%.0f", cwarp.width, cwarp.height);
            DeskQuadOffsets co = DeskQuadOffsetsZero();
            co.tl = NSMakeSize(-10, 8); co.br = NSMakeSize(12, -6);
            cv.quadOffsets = co;
            DeskQuad cq = [cv currentQuad];
            Say(fabs(cq.tl.x - (kDeskQuadPad - 10)) < 1e-3
                && fabs(cq.tl.y - (kDeskQuadPad + kMonitorViewCompactHeight + 8)) < 1e-3,
                @"简略角点换算用 272×142：左上 (%.1f,%.1f)", cq.tl.x, cq.tl.y);
            cv.energyAverage24h = 12.6;
            cv.energyAverageCovered24h = 24.0 * 3600.0;
            DeskMonitorView *csrc = [cv flatSourceForVerify];
            Say(csrc != nil && csrc.isCompact
                && fabs(NSWidth(csrc.bounds) - kMonitorViewCompactWidth) < 1e-3
                && fabs(NSHeight(csrc.bounds) - kMonitorViewCompactHeight) < 1e-3,
                @"简略变形态素材源也是 272×142");
            Say(csrc.energyAverageCovered24h > 0 && fabs([csrc energyAverageBarFraction] - 0.42) < 1e-6,
                @"变形素材源带上 24h 平均数据，不会烘出空平均条");
            // 小字清晰度是用户实机报的：HUD/Bare 的 7pt 柔影在 8.5~10pt 上会糊成光晕。
            // 这里守住简略专用绘制口和紧影参数，别被顺手改回完整模式那一套。
            {
                NSString *msrc = [NSString stringWithContentsOfFile:@"monitor_view.m"
                                                           encoding:NSUTF8StringEncoding error:NULL];
                Say([msrc rangeOfString:@"MonStrCompact"].location != NSNotFound,
                    @"简略文字走专用绘制口 MonStrCompact");
                Say([msrc rangeOfString:@"sh.shadowBlurRadius = 2.0;"].location != NSNotFound,
                    @"简略小字用 2pt 紧影，不用完整模式的 7pt 柔影");
                Say([msrc rangeOfString:@"MonSemibold(9.0)"].location != NSNotFound
                    && [msrc rangeOfString:@"MonNum(9.5, NSFontWeightSemibold)"].location != NSNotFound
                    && [msrc rangeOfString:@"MonText(10.5)"].location != NSNotFound,
                    @"简略字号档位在源码里：指标名 9 / 榜头 9.5 / 进程名 10.5");
            }
            cv.quadOffsets = DeskQuadOffsetsZero();
            cv.compact = NO;
            Say(NSWidth(cv.bounds) == kMonitorViewWidth && NSHeight(cv.bounds) == kMonitorViewHeight,
                @"切回完整模式：独立视图回到 %.0fx%.0f（窗口由 main.m 重建）",
                kMonitorViewWidth, kMonitorViewHeight);
        }

        printf("\n活动监视器：竖排模式（1×4，每榜 1 名）\n");
        {
            NSMutableArray<DeskProc *> *vp = [NSMutableArray array];
            for (int i = 0; i < 8; i++) {
                DeskProc *p = [DeskProc new];
                p.pid = (pid_t)(9200 + i);
                p.name = [NSString stringWithFormat:@"vertical%d", i];
                p.cpu = 18.0 - i * 1.5;
                p.mem = (2.4 - i * 0.2) * 1073741824.0;
                p.energy = 32.0 - i * 2.0;
                p.wakeups = 3; p.sockets = 2;
                p.netInRate = 1.8e6 - i * 0.1e6;
                p.netOutRate = 0.9e6 - i * 0.05e6;
                [vp addObject:p];
            }

            DeskMonitorView *v2 = [[DeskMonitorView alloc] initWithRows:vp];
            v2.showGPU = NO;            // 这一组先守住原四卡竖排；GPU 五卡另起一组
            v2.vertical = YES;
            Say(NSWidth(v2.bounds) == kMonitorViewVerticalWidth
                && NSHeight(v2.bounds) == kMonitorViewVerticalHeight,
                @"竖排本体 %.0fx%.0fpt",
                kMonitorViewVerticalWidth, kMonitorViewVerticalHeight);
            Say([v2 rowsPerBoard] == 1, @"竖排：每榜只画消耗最高的 1 行");
            NSSize s2 = [DeskMonitorView cardSizeCompact:NO vertical:YES];
            Say(s2.width == kMonitorViewVerticalWidth && s2.height == kMonitorViewVerticalHeight,
                @"尺寸口：竖排 = %.0fx%.0f", s2.width, s2.height);

            BOOL vOverlap = NO, vGeoBad = NO;
            NSRect vu = NSZeroRect;
            for (int m = 0; m < 4; m++) {
                NSRect q = [v2 tileRectAtMetric:m in:v2.bounds];
                NSRect want = MonitorVerticalBoardFor(v2, m);
                if (!NSEqualRects(q, want)) vGeoBad = YES;
                for (int k = 0; k < m; k++) {
                    NSRect both = NSIntersectionRect([v2 tileRectAtMetric:k in:v2.bounds], q);
                    if (NSWidth(both) > 1.0 && NSHeight(both) > 1.0) vOverlap = YES;
                }
                vu = NSUnionRect(vu, q);
            }
            Say(!vOverlap, @"竖排四榜互不重叠");
            Say(!vGeoBad, @"竖排前三榜 256×94，网络榜加高到 256×130，位置不变");
            Say(fabs(NSMinX(vu) - 16.0) < 0.6 && fabs(NSMaxX(vu) - 272.0) < 0.6
                && fabs(NSMinY(vu) - 14.0) < 0.6 && fabs(NSMaxY(vu) - 456.0) < 0.6,
                @"四榜铺满 16..272 × 14..456（网络卡加高 36pt）");
            Say(kMonitorViewVerticalHeight == 530.0, @"竖排总高 288×530（四榜 470 + 子卡 50 + 间隔 10）");
            Say(kMonitorViewVerticalGPUHeight == 634.0, @"GPU 竖排总高 288×634（五榜 574 + 子卡 50 + 间隔 10）");
            NSRect vStrip = [v2 diskStripRectForVerify];
            Say(fabs(NSWidth(vStrip) - 256.0) < 0.5 && fabs(NSHeight(vStrip) - 50.0) < 0.5
                && fabs(NSMinY(vStrip) - (kMonitorViewVerticalHeight - 14.0 - 50.0)) < 0.5,
                @"竖排子卡 256×50，四榜下沿 456 到子卡上沿 466 留 10pt");

            v2.netInterface = @"en0";
            v2.netAddress = @"192.168.31.23";
            v2.netIsWiFi = YES;
            NSRect verticalNetCard = [v2 tileRectAtMetric:DeskMonitorMetricNetwork in:v2.bounds];
            Say(fabs(NSHeight(verticalNetCard) - 130.0) < 0.01,
                @"竖排网络卡加高到 130pt");
            NSRect verticalStatus = [v2 networkStatusRectInCard:verticalNetCard];
            Say(fabs(NSMinX(verticalStatus) - (NSMinX(verticalNetCard) + 10.0)) < 0.01
                && fabs(NSMinY(verticalStatus) - (NSMinY(verticalNetCard) + 36.0)) < 0.01
                && fabs(NSWidth(verticalStatus) - 236.0) < 0.01
                && fabs(NSHeight(verticalStatus) - 18.0) < 0.01,
                @"加高后状态条 y+36、高 18");
            NSRect verticalUsage = [v2 networkUsageRectInCard:verticalNetCard column:0 compact:NO];
            Say(fabs(NSMinY(verticalUsage) - (NSMinY(verticalNetCard) + 58.0)) < 0.01
                && fabs(NSHeight(verticalUsage) - 28.0) < 0.01,
                @"加高后流量汇总 y+58、高 28");
            NSRect verticalNetRow0 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:0 in:v2.bounds];
            NSRect verticalNetRow1 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:1 in:v2.bounds];
            Say(NSMinY(verticalNetRow0) >= NSMinY(verticalNetCard) + 92.0
                && NSMinY(verticalNetRow0) <= NSMinY(verticalNetCard) + 96.0
                && fabs(NSHeight(verticalNetRow0) - 24.0) < 0.01
                && NSIsEmptyRect(verticalNetRow1),
                @"加高后网络只画 1 行、从 y+92 开始、行高 24，第 2 行不存在");

            BOOL vRowBad = NO;
            for (int m = 0; m < 4; m++) {
                NSRect q = [v2 tileRectAtMetric:m in:v2.bounds];
                for (int r = 0; r < 1; r++) {
                    NSRect row = [v2 rowRectAtMetric:m row:r in:v2.bounds];
                    if (!NSContainsRect(q, NSInsetRect(row, -4, -2)) ||
                        fabs(NSHeight(row) - 24.0) > 0.01 ||
                        fabs(NSWidth(row) - 236.0) > 0.6) vRowBad = YES;
                    NSRect bar = [DeskMonitorView barRectInRow:row];
                    if (!NSContainsRect(row, bar) || fabs(NSHeight(bar) - 2.5) > 0.001) vRowBad = YES;
                }
                if (!NSIsEmptyRect([v2 rowRectAtMetric:m row:1 in:v2.bounds])
                    || !NSIsEmptyRect([v2 rowRectAtMetric:m row:2 in:v2.bounds])
                    || !NSIsEmptyRect([v2 rowRectAtMetric:m row:3 in:v2.bounds])) vRowBad = YES;
            }
            Say(!vRowBad, @"每榜只画消耗最高的 1 行、落在榜内，第 2/3/4 行不存在");

            v2.totalCPU = 30;
            v2.totalMemUsed = 15.0 * 1073741824.0;
            v2.totalMemPhys = 24.0 * 1073741824.0;
            v2.totalEnergy = 120.0;
            v2.totalNetRecv = 2.0e6; v2.totalNetSend = 1.0e6;
            [v2 updateRows:vp];

            NSInteger hm = -1;
            NSRect cpu0 = [v2 rowRectAtMetric:0 row:0 in:v2.bounds];
            NSRect mem0 = [v2 rowRectAtMetric:1 row:0 in:v2.bounds];
            Say([v2 hitTestRowAt:NSMakePoint(NSMidX(cpu0), NSMidY(cpu0)) in:v2.bounds metric:&hm] == 0
                && hm == 0,
                @"竖排命中：CPU 第 1 行 → 榜 0 行 0");
            Say([v2 hitTestRowAt:NSMakePoint(NSMidX(mem0), NSMidY(mem0)) in:v2.bounds metric:&hm] == 0
                && hm == 1,
                @"竖排命中：内存榜第 1 行 → 榜 1 行 0（第 2 行已不画）");
            Say([v2 hitTestRowAt:NSMakePoint(NSMidX(cpu0), NSMaxY(cpu0) + 30.0) in:v2.bounds metric:&hm] == -1
                && hm == -1,
                @"第 1 行以下的空带不命中，不会误开悬停");

            __block int histCalls = 0;
            v2.historyForPid = ^double(pid_t pid, DeskHistMetric hm2, double *covered) {
                (void)pid; (void)hm2;
                if (covered) *covered = 12.0 * 3600.0;
                histCalls++;
                return 5.0;
            };
            v2.historySystemForMetric = ^double(DeskHistMetric hm3, double *covered) {
                (void)hm3;
                if (covered) *covered = 12.0 * 3600.0;
                return 10.0;
            };
            [v2 updateRows:vp];
            Say(histCalls >= 8 && ![[v2 historyTextAtMetric:2 row:0] isEqualToString:@"—"],
                @"竖排只画 1 名，仍算好这 1 行的 12h：%@", [v2 historyTextAtMetric:2 row:0]);
            v2.historyForPid = nil; v2.historySystemForMetric = nil;

            NSSize f2 = [DeskMonitorView windowSizeWarped:NO compact:NO vertical:YES];
            NSSize w2 = [DeskMonitorView windowSizeWarped:YES compact:NO vertical:YES];
            Say(f2.width == kMonitorViewVerticalWidth && f2.height == kMonitorViewVerticalHeight,
                @"竖排未变形窗口 == 288×530");
            Say(w2.width == kMonitorViewVerticalWidth + 120.0
                && w2.height == kMonitorViewVerticalHeight + 120.0,
                @"竖排变形窗口各边外扩 60pt = %.0fx%.0f", w2.width, w2.height);

            DeskQuadOffsets vo = DeskQuadOffsetsZero();
            vo.tl = NSMakeSize(-10, 8); vo.br = NSMakeSize(12, -6);
            v2.quadOffsets = vo;
            DeskQuad vq = [v2 currentQuad];
            Say(fabs(vq.tl.x - (kDeskQuadPad - 10)) < 1e-3
                && fabs(vq.tl.y - (kDeskQuadPad + kMonitorViewVerticalHeight + 8)) < 1e-3,
                @"竖排角点换算用 288×530：左上 (%.1f,%.1f)", vq.tl.x, vq.tl.y);
            DeskMonitorView *vsrc = [v2 flatSourceForVerify];
            Say(vsrc != nil && vsrc.isVertical && [vsrc rowsPerBoard] == 1 && !vsrc.isCompact
                && fabs(NSWidth(vsrc.bounds) - kMonitorViewVerticalWidth) < 1e-3
                && fabs(NSHeight(vsrc.bounds) - kMonitorViewVerticalHeight) < 1e-3,
                @"竖排变形态素材源也是 288×530（带着 vertical）");
            v2.quadOffsets = DeskQuadOffsetsZero();

            DeskMonitorView *vc = [[DeskMonitorView alloc] initWithRows:vp];
            vc.vertical = YES;
            vc.compact = YES;
            Say(NSWidth(vc.bounds) == kMonitorViewVerticalCompactWidth
                && NSHeight(vc.bounds) == kMonitorViewVerticalCompactHeight,
                @"竖排 + 简略本体 %.0fx%.0fpt",
                kMonitorViewVerticalCompactWidth, kMonitorViewVerticalCompactHeight);
            Say([vc rowsPerBoard] == 1, @"竖排简略：每榜只画 1 行");
            BOOL c4Bad = NO;
            for (int m = 0; m < 4; m++) {
                NSRect tile = [vc tileRectAtMetric:m in:vc.bounds];
                CGFloat wantX = 12.0;
                CGFloat wantY = 12.0 + m * 63.0;
                if (fabs(NSMinX(tile) - wantX) > 0.6 || fabs(NSMinY(tile) - wantY) > 0.6
                    || fabs(NSWidth(tile) - 248.0) > 0.6 || fabs(NSHeight(tile) - 55.0) > 0.6)
                    c4Bad = YES;
                if (!NSEqualRects([vc rowRectAtMetric:m row:0 in:vc.bounds], tile)
                    || !NSIsEmptyRect([vc rowRectAtMetric:m row:1 in:vc.bounds])) c4Bad = YES;
            }
            Say(!c4Bad, @"竖排简略：四格 248×55，从 y=12 起每 63pt 一格，整格就是第 0 行");
            vc.totalCPU = 30;
            vc.totalMemUsed = 15.0 * 1073741824.0;
            vc.totalMemPhys = 24.0 * 1073741824.0;
            vc.totalEnergy = 120.0;
            vc.totalNetRecv = 2.0e6; vc.totalNetSend = 1.0e6;
            [vc updateRows:vp];
            NSRect tile3 = [vc tileRectAtMetric:3 in:vc.bounds];
            Say([vc hitTestRowAt:NSMakePoint(NSMidX(tile3), NSMidY(tile3)) in:vc.bounds metric:&hm] == 0
                && hm == 3,
                @"竖排简略整格命中：网络格中心 → 榜 3 行 0");
            NSSize fvc = [DeskMonitorView windowSizeWarped:NO compact:YES vertical:YES];
            Say(fvc.width == kMonitorViewVerticalCompactWidth
                && fvc.height == kMonitorViewVerticalCompactHeight,
                @"竖排简略窗口 == 272×268");
            vc.vertical = NO;
            Say(NSWidth(vc.bounds) == kMonitorViewCompactWidth
                && NSHeight(vc.bounds) == kMonitorViewCompactHeight,
                @"竖排关掉回到横排简略 272×142");
            vc.compact = NO;
            Say(NSWidth(vc.bounds) == kMonitorViewWidth && NSHeight(vc.bounds) == kMonitorViewHeight,
                @"再关简略回到横排完整 560×398");
        }

        printf("\n活动监视器：竖排 GPU 榜（五卡 288×634）\n");
        {
            NSMutableArray<DeskProc *> *gp = [NSMutableArray array];
            for (int i = 0; i < 8; i++) {
                DeskProc *p = [DeskProc new];
                p.pid = (pid_t)(9500 + i);
                p.name = [NSString stringWithFormat:@"gpu%d", i];
                p.cpu = 10.0 - i * 0.8;
                p.mem = (2.0 - i * 0.2) * 1073741824.0;
                p.energy = 20.0 - i * 2.0;
                p.wakeups = 2; p.sockets = 1;
                p.netInRate = 1.0e6; p.netOutRate = 0.5e6;
                p.gpu = i < 4 ? (53.0 - i * 16.0) : -1;   // 53 / 37 / 21 / 5，后四个未知
                [gp addObject:p];
            }
            DeskMonitorView *vg = [[DeskMonitorView alloc] initWithRows:gp];
            vg.vertical = YES;
            vg.showGPU = YES;
            vg.totalGPU = 65.0;
            vg.gpuName = @"Apple M4 Pro";
            vg.gpuCores = 16;
            [vg updateRows:gp];

            Say(NSWidth(vg.bounds) == kMonitorViewVerticalWidth
                && NSHeight(vg.bounds) == kMonitorViewVerticalGPUHeight,
                @"五卡竖排本体 %.0fx%.0fpt", kMonitorViewVerticalWidth, kMonitorViewVerticalGPUHeight);
            Say([vg gpuVisible] && [vg rowsPerBoard] == 1 && [vg rowsForMetric:DeskMonitorMetricGPU] == 1,
                @"GPU 榜可见；四榜和 GPU 榜都只画消耗最高的 1 行");
            NSSize s5 = [DeskMonitorView cardSizeCompact:NO vertical:YES gpu:YES];
            Say(s5.width == kMonitorViewVerticalWidth && s5.height == kMonitorViewVerticalGPUHeight,
                @"尺寸口：五卡 = %.0fx%.0f", s5.width, s5.height);

            BOOL gGeo = NO;
            int order[5] = { DeskMonitorMetricCPU, DeskMonitorMetricGPU, DeskMonitorMetricMemory,
                             DeskMonitorMetricEnergy, DeskMonitorMetricNetwork };
            for (int i = 0; i < 5; i++) {
                NSRect q = [vg tileRectAtMetric:order[i] in:vg.bounds];
                CGFloat wantY = 14.0 + i * 104.0;
                if (fabs(NSMinX(q) - 16.0) > 0.6 || fabs(NSMinY(q) - wantY) > 0.6 ||
                    fabs(NSWidth(q) - 256.0) > 0.6
                    || fabs(NSHeight(q) - (order[i] == DeskMonitorMetricNetwork ? 130.0 : 94.0)) > 0.6)
                    gGeo = YES;
            }
            Say(!gGeo, @"GPU 竖排前四卡 256×94，网络卡 256×130，GPU 插在 CPU 与内存之间");

            NSRect gq = [vg tileRectAtMetric:DeskMonitorMetricGPU in:vg.bounds];
            NSRect g0 = [vg rowRectAtMetric:DeskMonitorMetricGPU row:0 in:vg.bounds];
            Say(NSContainsRect(gq, NSInsetRect(g0, -4, -2))
                && NSIsEmptyRect([vg rowRectAtMetric:DeskMonitorMetricGPU row:1 in:vg.bounds]),
                @"GPU 榜只画消耗最高的 1 行、在榜内，第二行不存在");

            Say([vg pidAtMetric:DeskMonitorMetricGPU row:0] == gp[0].pid,
                @"GPU 榜按 p.gpu 降序只取第 1 名（%.0f%%）", gp[0].gpu);
            Say([[vg valueTextFor:gp[0] metric:DeskMonitorMetricGPU] isEqualToString:@"53.0%"],
                @"GPU 行读数：%@", [vg valueTextFor:gp[0] metric:DeskMonitorMetricGPU]);
            Say([[vg aggregateTextForMetric:DeskMonitorMetricGPU] isEqualToString:@"65%"],
                @"GPU 榜头读数：%@", [vg aggregateTextForMetric:DeskMonitorMetricGPU]);
            Say(fabs([vg barFractionAtMetric:DeskMonitorMetricGPU row:0] - 1.0) < 1e-6,
                @"GPU 行条按榜首归一：%.4f",
                [vg barFractionAtMetric:DeskMonitorMetricGPU row:0]);

            NSInteger hm = -1;
            Say([vg hitTestRowAt:NSMakePoint(NSMidX(g0), NSMidY(g0)) in:vg.bounds metric:&hm] == 0
                && hm == DeskMonitorMetricGPU,
                @"GPU 第 1 行命中 → 榜 GPU 行 0（第 2 行已不画不命中）");

            __block int gpuHistCalls = 0;
            vg.historyForPid = ^double(pid_t pid, DeskHistMetric m, double *covered) {
                (void)pid;
                if (m == DeskHistGPU) gpuHistCalls++;
                if (covered) *covered = 12.0 * 3600.0;
                return 5.0;
            };
            [vg updateRows:gp];
            Say(gpuHistCalls >= 2 && ![[vg historyTextAtMetric:DeskMonitorMetricGPU row:0] isEqualToString:@"—"],
                @"GPU 榜仍算 12h：%@", [vg historyTextAtMetric:DeskMonitorMetricGPU row:0]);
            vg.historyForPid = nil;

            vg.totalGPU = 75.0;
            Say([vg totalStateForMetric:DeskMonitorMetricGPU] == DeskTotalHigh,
                @"GPU 临界条 70/90：75%% → 过高");
            vg.totalGPU = 95.0;
            Say([vg totalStateForMetric:DeskMonitorMetricGPU] == DeskTotalVeryHigh,
                @"GPU 临界条 70/90：95%% → 很高");
            vg.totalGPU = -1;
            Say([vg totalStateForMetric:DeskMonitorMetricGPU] == DeskTotalUnknown,
                @"GPU 总量未知 → 未知");

            NSSize gf = [DeskMonitorView windowSizeWarped:NO compact:NO vertical:YES gpu:YES];
            NSSize gw = [DeskMonitorView windowSizeWarped:YES compact:NO vertical:YES gpu:YES];
            Say(gf.width == kMonitorViewVerticalWidth && gf.height == kMonitorViewVerticalGPUHeight,
                @"五卡未变形窗口 == 288×634");
            Say(gw.width == kMonitorViewVerticalWidth + 120.0
                && gw.height == kMonitorViewVerticalGPUHeight + 120.0,
                @"五卡变形窗口各边外扩 60pt = %.0fx%.0f", gw.width, gw.height);
            DeskQuadOffsets go = DeskQuadOffsetsZero();
            go.tl = NSMakeSize(-10, 8); go.br = NSMakeSize(12, -6);
            vg.quadOffsets = go;
            DeskMonitorView *gsrc = [vg flatSourceForVerify];
            Say(gsrc != nil && gsrc.isVertical && gsrc.isGPUShown && [gsrc rowsForMetric:DeskMonitorMetricGPU] == 1
                && fabs(NSHeight(gsrc.bounds) - kMonitorViewVerticalGPUHeight) < 1e-3,
                @"五卡变形态素材源也是 288×634（带 GPU）");
            Say(gsrc != nil && gsrc.totalGPU == -1 && gsrc.gpuCores == 16
                && [gsrc.gpuName isEqualToString:@"Apple M4 Pro"],
                @"素材源带上 GPU 榜头数据（总量 / 型号 / 核心数）");
            vg.quadOffsets = DeskQuadOffsetsZero();

            vg.showGPU = NO;
            Say(NSHeight(vg.bounds) == kMonitorViewVerticalHeight && ![vg gpuVisible]
                && NSIsEmptyRect([vg tileRectAtMetric:DeskMonitorMetricGPU in:vg.bounds]),
                @"关掉 GPU 卡回到 288×530，GPU 位不存在");
            vg.showGPU = YES;
            vg.compact = YES;
            Say(NSHeight(vg.bounds) == kMonitorViewVerticalCompactHeight && ![vg gpuVisible],
                @"竖排简略固定 272×268，不插 GPU");
        }

        printf("\n活动监视器：黄区呼吸灯\n");
        {
            DeskMonitorView *av = [[DeskMonitorView alloc] initWithRows:@[]];
            av.vertical = YES;
            av.showGPU = YES;
            av.totalCPU = 30; av.totalMemUsed = 10e9; av.totalMemPhys = 24e9;
            av.totalEnergy = 10; av.totalNetRecv = 1e6; av.totalNetSend = 5e5;
            av.totalGPU = 20;
            Say(![av alertActive] && [av alertBreath] == 0.0,
                @"全部正常：不告警，呼吸强度 0");
            Say(![av needsDisplayNow], @"没有告警时不需要重画（桌面保持安静）");

            av.totalCPU = 82;
            Say([av alertActive], @"CPU 82%% ≥ 70 → 进黄区，灯开始呼吸");
            Say([av totalStateForMetric:DeskMonitorMetricCPU] == DeskTotalHigh, @"状态是「过高」");
            Say([av needsRedraw] && ![av needsHighFrameRate],
                @"黄区呼吸要帧但只走 20fps 档（不把共享帧表钉在 60fps）");

            [av setAlertPhase:0.0];
            double b0 = [av alertBreath];
            [av setAlertPhase:0.5];
            double b1 = [av alertBreath];
            [av setAlertPhase:0.25];
            double b2 = [av alertBreath];
            Say(fabs(b0) < 1e-6 && fabs(b1 - 1.0) < 1e-6 && b2 > 0.45 && b2 < 0.55,
                @"呼吸曲线：相位 0 最暗(%.2f)、0.5 最亮(%.2f)、0.25 约一半(%.2f)", b0, b1, b2);

            NSRect q = [av tileRectAtMetric:DeskMonitorMetricCPU in:av.bounds];
            NSRect lamp = [av alertLampRectForMetric:DeskMonitorMetricCPU compact:NO];
            Say(!NSIsEmptyRect(lamp) && NSMaxX(lamp) <= NSMaxX(q) && NSMinX(lamp) > NSMinX(q)
                && NSHeight(lamp) >= 6.0,
                @"完整卡的灯在榜内（%@）", NSStringFromRect(lamp));

            DeskMonitorView *cv = [[DeskMonitorView alloc] initWithRows:@[]];
            cv.compact = YES;
            cv.totalCPU = 82;
            NSRect ct = [cv tileRectAtMetric:DeskMonitorMetricCPU in:cv.bounds];
            NSRect cl = [cv alertLampRectForMetric:DeskMonitorMetricCPU compact:YES];
            Say([cv alertActive] && !NSIsEmptyRect(cl) && NSMaxX(cl) <= NSMaxX(ct),
                @"简略格也告警，灯在格内（%@）", NSStringFromRect(cl));

            DeskMonitorView *uv = [[DeskMonitorView alloc] initWithRows:@[]];
            uv.totalCPU = -1;
            Say(![uv alertActive], @"哨兵 -1（未知）不当成告警");

            // 横排（App 默认形态）同样要有灯
            DeskMonitorView *hv2 = [[DeskMonitorView alloc] initWithRows:@[]];
            hv2.totalCPU = 82;
            NSRect hl2 = [hv2 alertLampRectForMetric:DeskMonitorMetricCPU compact:NO];
            Say([hv2 alertActive] && !NSIsEmptyRect(hl2),
                @"横排也有灯（%@）", NSStringFromRect(hl2));
            DeskMonitorView *cv2 = [[DeskMonitorView alloc] initWithRows:@[]];
            cv2.compact = YES;
            cv2.totalCPU = 82;
            Say(!NSIsEmptyRect([cv2 alertLampRectForMetric:DeskMonitorMetricCPU compact:YES]),
                @"简略格也有灯（%@）",
                NSStringFromRect([cv2 alertLampRectForMetric:DeskMonitorMetricCPU compact:YES]));

            av.totalCPU = 95;
            Say([av totalStateForMetric:DeskMonitorMetricCPU] == DeskTotalVeryHigh && [av alertActive],
                @"CPU 95%% → 红区，也在告警");
            av.totalCPU = 30; av.totalGPU = 65;
            Say(![av alertActive], @"GPU 65%%（不到 70）不告警");
            av.totalGPU = 96;
            Say([av alertActive], @"GPU 96%% → 告警（GPU 固定 70/90）");
            av.showGPU = NO;
            Say(![av alertActive], @"GPU 卡关掉时，GPU 的告警不参与");

            // 关掉「显示临界条」时，整套告警一起消失：不留半截发光。
            DeskMonitorView *nt = [[DeskMonitorView alloc] initWithRows:@[]];
            nt.totalCPU = 82;
            Say([nt alertActive], @"开着临界条时 CPU 82%% 会告警");
            nt.showTotals = NO;
            Say(![nt alertActive] && [nt alertBreath] == 0.0,
                @"关掉临界条 → 告警与呼吸一起停，不留半截发光");
            Say(NSIsEmptyRect([nt alertLampRectForMetric:DeskMonitorMetricCPU compact:NO]) == NO
                && NSWidth([nt alertLampRectForMetric:DeskMonitorMetricCPU compact:NO]) > 0,
                @"没有徽章时灯改挂在右上角（%@）",
                NSStringFromRect([nt alertLampRectForMetric:DeskMonitorMetricCPU compact:NO]));
        }

        printf("\n活动监视器：12h 文字列（每行各自的值）\n");
        {
            // 偶数 pid 有 12h 记录、奇数没有；网络行还要各自拿到累计字节。
            NSMutableArray<DeskProc *> *hh = [NSMutableArray array];
            for (int i2 = 0; i2 < 8; i2++) {
                DeskProc *q = [DeskProc new];
                q.pid = (pid_t)(8100 + i2); q.name = [NSString stringWithFormat:@"g%d", i2];
                q.cpu = 15.0 - i2; q.mem = 2e8; q.energy = 12.0 - i2; q.wakeups = 3; q.sockets = 2;
                q.netInRate = 10.0 - i2; q.netOutRate = 1.0;
                [hh addObject:q];
            }
            mv.historyForPid = ^double(pid_t pid, DeskHistMetric hm, double *covered) {
                BOOL known = (pid % 2) == 0;
                if (covered) *covered = known ? 12.0 * 3600.0 : 0.0;
                if (!known) return 0;
                if (hm == DeskHistCPU) return 20.0;
                if (hm == DeskHistMemory) return 900.0 * 1048576.0;
                if (hm == DeskHistEnergy) return 5.0;
                return 1000.0;   // network 平均速率，只用来证明 12h 路径有值
            };
            mv.historyTotalForPid = ^double(pid_t pid, double *covered) {
                BOOL known = (pid % 2) == 0;
                if (covered) *covered = known ? 12.0 * 3600.0 : 0.0;
                return known ? 3.4e9 : 0;
            };
            [mv updateRows:hh];
            NSString *cpu0 = [mv historyTextAtMetric:DeskMonitorMetricCPU row:0];
            Say(![cpu0 isEqualToString:@"—"] && [cpu0 hasSuffix:@"%"], @"CPU 12h 列=「%@」", cpu0);
            Say([[mv historyTextAtMetric:DeskMonitorMetricCPU row:1] isEqualToString:@"—"],
                @"没有记录的 CPU 行印「—」，不印假 0");
            Say([[mv historyTextAtMetric:DeskMonitorMetricMemory row:0] isEqualToString:@"900M"],
                @"内存 12h 列用 MiB/1024³：900M");
            Say([[mv historyTextAtMetric:DeskMonitorMetricMemory row:1] isEqualToString:@"—"],
                @"没有记录的内存行印「—」");
            Say([[mv historyTextAtMetric:DeskMonitorMetricNetwork row:0] isEqualToString:@"3.4G"],
                @"网络第 0 行有各自的 12h 累计：3.4G（不是只有榜头总量）");
            Say([[mv historyTextAtMetric:DeskMonitorMetricNetwork row:1] isEqualToString:@"—"],
                @"网络没记录的那一行印「—」");
            Say(fabs([mv historyTotalAtMetric:DeskMonitorMetricNetwork row:0] - 3.4e9) < 1.0,
                @"网络第 0 行的累计字节真的取到 %.0f", [mv historyTotalAtMetric:DeskMonitorMetricNetwork row:0]);
            mv.historyForPid = nil;
            mv.historyTotalForPid = nil;
        }
        // 取色必须和卡片面板共用同一份取色口：
        // 以前监视器自己抄了一份深色档，用户哪天切 Light 就会出现「卡片深字、监视器还白字」。
        // 无边玻璃刻意不分深浅，所以深浅两种系统外观下必须是同一组值。
        void (^chk)(NSColor *, NSColor *, NSString *) = ^(NSColor *x, NSColor *y, NSString *why) {
            CGFloat r1,g1,b1,a1,r2,g2,b2,a2;
            [x getRed:&r1 green:&g1 blue:&b1 alpha:&a1]; [y getRed:&r2 green:&g2 blue:&b2 alpha:&a2];
            Say(fabs(r1-r2)<1e-6 && fabs(g1-g2)<1e-6 && fabs(b1-b2)<1e-6 && fabs(a1-a2)<1e-6, @"%@", why);
        };
        mv.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        DeskPalette palD = [mv paletteSnapshot];
        chk(palD.label, DeskPaletteHUD().label, @"监视器标签色 == 卡片面板取色口");
        chk(palD.primary, DeskPaletteHUD().primary, @"监视器数据色 == 卡片面板取色口");
        mv.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        DeskPalette palL = [mv paletteSnapshot];
        chk(palL.label, DeskPaletteHUD().label, @"浅色外观下也不翻：无边玻璃刻意不分深浅");
        chk(palD.label, DeskRGB(184, 204, 216, 1.0), @"实测仍是那组蓝灰 (184,204,216)");
        printf("\n活动监视器：调角模式\n");
        NSSize flat = [DeskMonitorView windowSizeWarped:NO];
        NSSize warp = [DeskMonitorView windowSizeWarped:YES];
        Say(flat.width == kMonitorViewWidth && flat.height == kMonitorViewHeight,
            @"未变形窗口 == 本体 %.0fx%.0f（走实时绘制，文字原生清晰）", flat.width, flat.height);
        Say(warp.width == kMonitorViewWidth + 120.0 && warp.height == kMonitorViewHeight + 120.0,
            @"变形窗口各边外扩 60pt = %.0fx%.0f（四角拖出去不会被裁）", warp.width, warp.height);
        Say(!mv.isWarped, @"新建时没变形");
        DeskQuadOffsets mo = DeskQuadOffsetsZero();
        mo.tl = NSMakeSize(-28.995, -46.609); mo.tr = NSMakeSize(-4.453, 4.141);
        mo.br = NSMakeSize(-4.403, 6.518);    mo.bl = NSMakeSize(38.516, -52.0);   // 卡片面板实际在用的那组角点
        mv.quadOffsets = mo;
        Say(mv.isWarped, @"角点非零即进入变形态");
        DeskQuad mq = [mv currentQuad];
        // 画布是 y 朝上：卡片下边缘落在 pad 上、上边缘在 pad+高度上，别把两条边写反
        Say(fabs(mq.tl.x - (kDeskQuadPad + mo.tl.width)) < 1e-3
            && fabs(mq.tl.y - (kDeskQuadPad + kMonitorViewHeight + mo.tl.height)) < 1e-3
            && fabs(mq.bl.y - (kDeskQuadPad + mo.bl.height)) < 1e-3,
            @"角点换算到画布坐标含 %.0fpt 余量：左上 (%.1f,%.1f)、左下 y=%.1f",
            kDeskQuadPad, mq.tl.x, mq.tl.y, mq.bl.y);
        Say([mv needsRedraw] == NO, @"变形态 needsRedraw 恒 NO —— 动画表不会为一张位图逐帧空转");
        DeskQuadOffsets mback = DeskQuadOffsetsFromString(DeskQuadOffsetsString(mo));
        Say(NSEqualSizes(mback.tl, mo.tl) && NSEqualSizes(mback.bl, mo.bl), @"角点存档往返不变");
        DeskQuadOffsets pulled = DeskQuadOffsetsZero();
        NSSize mcard = NSMakeSize(kMonitorViewWidth, kMonitorViewHeight);
        pulled.tl = NSMakeSize(-999, 999); pulled.tr = NSMakeSize(999, 999);
        pulled.br = NSMakeSize(999, -999); pulled.bl = NSMakeSize(-999, -999);
        NSRect mb = DeskQuadBounds(DeskQuadFromOffsets(mcard, DeskQuadOffsetsClamp(pulled, mcard)));
        Say(NSMinX(mb) >= 0 && NSMinY(mb) >= 0 && NSMaxX(mb) <= warp.width && NSMaxY(mb) <= warp.height,
            @"单个角往死里拖也被夹进画布：(%.0f,%.0f)-(%.0f,%.0f)",
            NSMinX(mb), NSMinY(mb), NSMaxX(mb), NSMaxY(mb));
        // 真实拖拽在这台机器上没法用合成事件驱动（无辅助功能权限），所以把"拖一个角"拆成
        // 可直接调用的口，在这里按真实数值断言：位移 → 跟随 → 夹取 → 非法角号不改状态。
        mv.editing = YES;
        mv.quadOffsets = DeskQuadOffsetsZero();
        DeskQuad zero = [mv currentQuad];
        [mv dragCorner:0 toCanvasPoint:NSMakePoint(zero.tl.x - 30.0, zero.tl.y + 12.0)];
        DeskQuadOffsets dr = mv.quadOffsets;
        Say(fabs(dr.tl.width + 30.0) < 1e-3 && fabs(dr.tl.height - 12.0) < 1e-3,
            @"拖左上角到 (%.1f,%.1f) 后位移 == %.1f,%.1f（画布 y 朝上，往上拖为正）",
            zero.tl.x - 30.0, zero.tl.y + 12.0, dr.tl.width, dr.tl.height);
        Say(fabs(mv.currentQuad.tl.x - (kDeskQuadPad + dr.tl.width)) < 1e-3
            && fabs(mv.currentQuad.tr.x - (kDeskQuadPad + kMonitorViewWidth)) < 1e-3,
            @"只有被拖的那个角动：左上 x=%.1f、右上 x=%.1f 仍贴画布原位在 %.0f",
            mv.currentQuad.tl.x, mv.currentQuad.tr.x, kDeskQuadPad + kMonitorViewWidth);
        [mv dragCorner:3 toCanvasPoint:NSMakePoint(-5000, -5000)];
        NSRect cb = DeskQuadBounds([mv currentQuad]);
        Say(NSMinX(cb) >= 0 && NSMinY(cb) >= 0, @"往屏幕外死拖也被夹回画布内：左上 (%.0f,%.0f)",
            NSMinX(cb), NSMinY(cb));
        DeskQuadOffsets beforeBad = mv.quadOffsets;
        [mv dragCorner:-1 toCanvasPoint:NSMakePoint(0, 0)];
        [mv dragCorner:9 toCanvasPoint:NSMakePoint(0, 0)];
        Say(NSEqualSizes(beforeBad.bl, mv.quadOffsets.bl) && NSEqualSizes(beforeBad.tl, mv.quadOffsets.tl),
            @"非法角号不改任何角点（拖到画布外也不炸）");
        mv.quadOffsets = DeskQuadOffsetsZero();
        Say(mv.isWarped, @"角点归零但调角模式还开着 —— 仍在变形态，把手才画得出来");
        mv.editing = NO;
        Say(!mv.isWarped, @"退出调角且角点为零：回到实时绘制");
        // 这一段守"按下不阻塞、拖得动、松手只报一次"。注意它守的不是当年那个模态循环：
        // 旧写法在合成事件下同样通过（已经实测证伪过一次）。真正的"拖不动"根因是调角模式
        // 里 mouseDown 无条件 return，见下面那段新增断言。
        {
            NSWindow *dw = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, kMonitorViewWidth, kMonitorViewHeight)
                                                      styleMask:NSWindowStyleMaskBorderless
                                                        backing:NSBackingStoreBuffered defer:NO];
            DeskMonitorView *dv = [[DeskMonitorView alloc] initWithRows:@[]];
            dw.contentView = dv;
            NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                               location:NSMakePoint(200, 140)
                                          modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                               windowNumber:dw.windowNumber context:nil
                                                  eventNumber:1 clickCount:1 pressure:1.0];
            NSTimeInterval t0 = [NSDate date].timeIntervalSince1970;
            [dv mouseDown:down];
            NSTimeInterval spent = [NSDate date].timeIntervalSince1970 - t0;
            // 只保证"mouseDown 自己不阻塞事件流"。它**不是**旧写法的回归网：我把旧那版模态
            // 循环装回来实测过，计时断言同样 0.000s 通过（队列里没有待处理事件时
            // nextEventMatchingMask 直接返回 nil 就 break）。别拿它当"旧代码会被抓住"。
            Say(spent < 0.5, @"mouseDown 不阻塞事件流（%.3fs；实测它抓不到旧写法，只防自己变阻塞）", spent);
            Say([dv isDragging], @"按下后进入拖窗态");
            __block int moved = 0;
            dv.onUserMove = ^{ moved++; };
            NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                             location:NSMakePoint(200, 140)
                                        modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                             windowNumber:dw.windowNumber context:nil
                                            eventNumber:2 clickCount:1 pressure:0.0];
            [dv mouseUp:up];
            Say(![dv isDragging] && moved == 1, @"松手退出拖窗态，并且只报一次「用户亲手拖过」");
            // 窗口真的会跟着动吗、动得对不对 —— 把光标位置做成参数才能测这一段。
            // 基准必须用真实光标：mouseDown: 存的 _dragStartMouse 就是 NSEvent.mouseLocation，
            // 拿窗口原点当起点算期望位移是错的（我第一版就这么错过一次）。
            NSPoint cur = NSEvent.mouseLocation;
            NSRect mv0 = dw.frame;
            [dv dragWindowToMouse:NSMakePoint(cur.x + 50, cur.y - 30)];
            NSRect mv1 = dw.frame;
            Say(fabs((mv1.origin.x - mv0.origin.x) - 50.0) < 1.0
                && fabs((mv1.origin.y - mv0.origin.y) + 30.0) < 1.0,
                @"拖拽真的挪窗：窗口位移 (%+.0f,%+.0f) 跟上鼠标位移 (+50,-30)",
                mv1.origin.x - mv0.origin.x, mv1.origin.y - mv0.origin.y);
            [dv mouseUp:up];
            NSRect mv2 = dw.frame;
            // 单次调用挪对了不代表连续调用挪得对 —— 真鼠标拖动是每秒几十次连续设位。
            // 逐帧喂 30 步，要求每一步都真的落到那一步的位置。
            // 注意这条**分不出** `setFrameOrigin:` 和 `setFrame:display:animate:NO`（实测换回
            // animate: 那版照样 216/0）：它守的是挪位算术和"每步都落位"，API 差异只有真鼠标能判。
            {
                NSPoint cur2 = NSEvent.mouseLocation;
                // 先按"当前光标"落一个基准帧：dragWindowToMouse: 的算法是
                // 起点帧 + (现在光标 - 按下时光标)，而 _dragStartMouse 是上一次按下留下的，
                // 不先对齐基准就会拿错的参照去比（第一版就这么假失败了一次）。
                [dv dragWindowToMouse:cur2];
                NSRect base = dw.frame;
                int bad = 0;
                for (int s = 1; s <= 30; s++) {
                    NSPoint want = NSMakePoint(base.origin.x + s * 4.0, base.origin.y - s * 2.0);
                    [dv dragWindowToMouse:NSMakePoint(cur2.x + s * 4.0, cur2.y - s * 2.0)];
                    NSRect got = dw.frame;
                    if (fabs(got.origin.x - want.x) > 0.6 || fabs(got.origin.y - want.y) > 0.6) bad++;
                }
                Say(bad == 0, @"连续 30 步逐帧挪位，每步都落到目标位置（丢帧 %d 步）", bad);
                // 还原到这一段开始前的位置：下一条断言拿 mv2 当参照，别把现场留在别处
                [dw setFrameOrigin:mv2.origin];
            }
            NSEvent *drag2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                                                location:NSMakePoint(999, 999) modifierFlags:0
                                               timestamp:[NSDate date].timeIntervalSince1970
                                            windowNumber:dw.windowNumber context:nil
                                             eventNumber:3 clickCount:1 pressure:1.0];
            [dv mouseDragged:drag2];
            Say(fabs(dw.frame.origin.x - mv2.origin.x) < 1.0,
                @"松手后 mouseDragged 不再挪窗（只有按住才拖）");
            [dv mouseUp:up];
            Say(moved == 1, @"没有按下就没有松手事件 —— 不会被误记成用户移动过");
            // 全局锁定：按下不进入拖窗态，拖拽不动窗，松手不报「用户亲手拖过」
            {
                dv.locked = YES;
                NSRect lf = dw.frame;
                int before = moved;
                [dv mouseDown:down];
                Say(![dv isDragging], @"锁定后按下不进入拖窗态");
                [dv mouseDragged:drag2];
                Say(NSEqualPoints(dw.frame.origin, lf.origin), @"锁定后 mouseDragged 不挪窗");
                [dv mouseUp:up];
                Say(moved == before, @"锁定后松手不报「用户亲手拖过」");
                dv.locked = NO;
                [dv mouseDown:down];
                Say([dv isDragging], @"解锁后按下恢复拖窗态");
                [dv mouseUp:up];
            }
            // 模式陷阱：调角模式里 mouseDown 原来无条件 return，整块组件一点都拖不动，
            // 而同样开着调角的卡片面板一直拖得动。**注意这不是用户那次的已证原因**
            // —— 日志里从来没有一条活动监视器的调角开关，他没进过这个模式。遮挡那条也已用
            // A/B 证伪（tools/probe_clickcatcher.m 量到三块组件被同一批窗口压着）。
            {
                NSPoint midWin = [dv convertPoint:NSMakePoint(kMonitorViewWidth * 0.5,
                                                              kMonitorViewHeight * 0.5) toView:nil];
                NSEvent *mDown = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                                    location:midWin modifierFlags:0
                                                   timestamp:[NSDate date].timeIntervalSince1970
                                                windowNumber:dw.windowNumber context:nil
                                                 eventNumber:7 clickCount:1 pressure:1.0];
                NSEvent *mUp = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                                  location:midWin modifierFlags:0
                                                 timestamp:[NSDate date].timeIntervalSince1970
                                              windowNumber:dw.windowNumber context:nil
                                               eventNumber:8 clickCount:1 pressure:0.0];
                dv.editing = YES;
                [dv mouseDown:mDown];
                Say([dv isDragging], @"开着调角模式按正中间，照样进入拖窗态（和卡片面板同一规矩）");
                [dv mouseUp:mUp];
                NSRect rb = [dv resetButtonRect];
                NSPoint btn = [dv convertPoint:NSMakePoint(NSMidX(rb), NSMidY(rb)) toView:nil];
                NSEvent *bDown = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                                    location:btn modifierFlags:0
                                                   timestamp:[NSDate date].timeIntervalSince1970
                                                windowNumber:dw.windowNumber context:nil
                                                 eventNumber:9 clickCount:1 pressure:1.0];
                __block BOOL quadFired = NO;
                dv.onQuadEdit = ^(DeskQuadOffsets q) { (void)q; quadFired = YES; };
                [dv mouseDown:bDown];
                Say(![dv isDragging], @"按在「复位角点」按钮上不拖窗 —— 调角和挪窗不抢同一帧");
                Say(quadFired, @"复位按钮按下就提交角点归零");
                dv.editing = NO;
            }
            // tracking area 的选项集是"拖不动"最后一处事件路由不对称：三块组件里只有监视器
            // 带过 NSTrackingEnabledDuringMouseDrag（按住拖动期间还收 mouseMoved，而 mouseMoved
            // 会去弹悬停浮层 = 在鼠标按下时把另一块窗口顶上来）。这条断言钉住它不许回来。
            {
                [dv updateTrackingAreas];   // CLI 里没人调它，不手动补一次 trackingAreas 是空的
                NSTrackingAreaOptions opt = dv.trackingAreas.firstObject.options;
                Say(dv.trackingAreas.count > 0, @"视图挂着悬停用的 tracking area");
                Say(!(opt & NSTrackingEnabledDuringMouseDrag),
                    @"tracking area 不带 NSTrackingEnabledDuringMouseDrag（拖拽期间不再收 mouseMoved）");
                Say((opt & NSTrackingActiveAlways) != 0,
                    @"但保留 ActiveAlways —— 桌面层窗口永远不是 key，否则悬停是死的");
                // 两侧都要测：没按住时悬停必须真的会动，否则"按住时不动"是假通过
                NSMutableArray<DeskProc *> *hv = [NSMutableArray array];
                for (int i = 0; i < 8; i++) {
                    DeskProc *p = [DeskProc new];
                    p.pid = (pid_t)(7100 + i); p.name = [NSString stringWithFormat:@"h%d", i];
                    p.cpu = 30.0 - i; p.mem = 2e8; p.energy = 20.0 - i; p.wakeups = 4; p.sockets = 2;
                    [hv addObject:p];
                }
                [dv updateRows:hv];
                __block int hoverFired = 0;
                dv.onHover = ^(pid_t pid, NSRect row, NSInteger metric, double avg, double covered) {
                    (void)row; (void)metric; (void)avg; (void)covered; if (pid > 0) hoverFired++;
                };
                NSRect r0 = [dv rowRectAtMetric:DeskMonitorMetricCPU row:0 in:dv.bounds];
                NSPoint p0 = [dv convertPoint:NSMakePoint(NSMidX(r0), NSMidY(r0)) toView:nil];
                NSEvent *mv0 = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:p0
                                             modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                              windowNumber:dw.windowNumber context:nil
                                               eventNumber:12 clickCount:1 pressure:1.0];
                [dv mouseMoved:mv0];
                Say(hoverFired == 1, @"没按住时移到某一行上，悬停回调真的会响（%d 次）", hoverFired);
                NSRect r2 = [dv rowRectAtMetric:DeskMonitorMetricCPU row:2 in:dv.bounds];
                NSPoint p2 = [dv convertPoint:NSMakePoint(NSMidX(r2), NSMidY(r2)) toView:nil];
                NSEvent *mv2 = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:p2
                                             modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                              windowNumber:dw.windowNumber context:nil
                                               eventNumber:13 clickCount:1 pressure:1.0];
                [dv mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p0
                                             modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                              windowNumber:dw.windowNumber context:nil
                                               eventNumber:14 clickCount:1 pressure:1.0]];
                int before = hoverFired;
                [dv mouseMoved:mv2];
                Say(hoverFired == before && [dv isDragging],
                    @"按住拖动期间不再弹悬停浮层（回调次数停在 %d）", before);
                [dv mouseUp:up];
            }
            // 只许有一条搬窗路。mouseDown 里不许再调用 AppKit 的拖拽会话：它会吞掉
            // mouseDragged，而桌面图标层的非 key 窗它又搬不动 → 两头落空 = "按住不动"。
            // ① 按下之后窗口必须还在原地（旧写法跑会话时这一步会被搬走）；
            // ② 外部把窗口挪开后，下一个 mouseDragged 必须按自己的算式把它搬回来
            //    （旧守卫把这一步认成"AppKit 已接手"而完全不插手，窗口就永远停在 +33,+21）。
            {
                NSRect f0 = dw.frame;
                [dv mouseDown:down];
                NSRect fp = dw.frame;
                Say(NSEqualPoints(f0.origin, fp.origin),
                    @"按下不会就地搬窗（AppKit 会话已去掉）：位移 (%+.1f,%+.1f)",
                    fp.origin.x - f0.origin.x, fp.origin.y - f0.origin.y);
                [dw setFrameOrigin:NSMakePoint(f0.origin.x + 33.0, f0.origin.y + 21.0)];
                NSEvent *drag3 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                                                    location:NSMakePoint(120, 120) modifierFlags:0
                                                   timestamp:[NSDate date].timeIntervalSince1970
                                                windowNumber:dw.windowNumber context:nil
                                                 eventNumber:21 clickCount:1 pressure:1.0];
                [dv mouseDragged:drag3];
                NSRect f1 = dw.frame;
                // 不许拿"搬回原点"当判据：dragWindowToMouse 用的是 [NSEvent mouseLocation]
                // （真实光标），校验跑这几毫秒里你一动鼠标，落点就跟着漂 —— 实测红过 4 次。
                // 旧守卫的特征是"外部挪开之后它就冻在挪开的位置不动"，所以只断言偏移被覆盖掉。
                Say(!NSEqualPoints(f1.origin, NSMakePoint(f0.origin.x + 33.0, f0.origin.y + 21.0)),
                    @"mouseDragged 一定插手：外部挪开的 (+33,+21) 被覆盖成 (%.0f,%.0f)",
                    f1.origin.x, f1.origin.y);
                [dv mouseUp:up];
                [dw setFrameOrigin:f0.origin];
            }
            // 不 close：这个 CLI 里没有跑起来的 NSApp，关窗口会走到没有事件环境的销毁路径
            [dv mouseDown:down]; [dv mouseUp:up];
            [dw orderOut:nil];
            dw = nil; dv = nil;
        }
        printf("\n30 日滚动流量账本：窗口、覆盖、边界、长间隔与强制落盘\n");
        NSTimeInterval netT = (NSTimeInterval)(floor([NSDate date].timeIntervalSince1970 / 300.0) * 300.0);
        NSString *netPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"deskboard-net-%@.plist", NSUUID.UUID.UUIDString]];
        DeskNetUsage *net = [[DeskNetUsage alloc] initWithPath:netPath];
        DeskNetUsageSnapshot emptyNet = [net snapshotAt:netT];
        Say(emptyNet.today == 0 && emptyNet.total7d == 0 && emptyNet.total30d == 0 &&
            emptyNet.coveredToday == 0 && emptyNet.covered7d == 0 && emptyNet.covered30d == 0,
            @"空账本：三个窗口都是 0 字节、0 覆盖，界面据此印「—」");
        [net noteSampleAt:netT - 60 recv:0 send:0 continuous:YES];
        [net noteSampleAt:netT recv:60000 send:30000 continuous:YES];
        DeskNetUsageSnapshot oneNet = [net snapshotAt:netT];
        Say(fabs(oneNet.today - 90000.0) < 1e-6 && fabs(oneNet.total7d - 90000.0) < 1e-6 &&
            fabs(oneNet.total30d - 90000.0) < 1e-6,
            @"60 秒收发合计 90000B：24h/7d/30d 三个滚动窗口都拿到 90000B");
        Say(fabs(oneNet.coveredToday - 60.0) < 1e-6 && fabs(oneNet.covered7d - 60.0) < 1e-6 &&
            fabs(oneNet.covered30d - 60.0) < 1e-6,
            @"覆盖秒数如实报 60s，不把窗口长度冒充已记录时长");
        Say(fabs(oneNet.total7d - 90000.0) < 1e-6,
            @"7 日总量直接返回窗口内累计 90000B，不再做日均外推");
        [net flush];
        [net noteSampleAt:netT + 60 recv:66000 send:33000 continuous:YES];
        Say(![net flushIfNeeded], @"5 分钟限流内普通 flushIfNeeded 不写盘");
        Say([net flush], @"退出路径强制 flush 不受 5 分钟限流");
        DeskNetUsage *netReload = [[DeskNetUsage alloc] initWithPath:netPath];
        [netReload load];
        DeskNetUsageSnapshot reloadNet = [netReload snapshotAt:netT + 60];
        Say(fabs(reloadNet.total30d - 99000.0) < 1e-6 && fabs(reloadNet.covered30d - 120.0) < 1e-6,
            @"强制落盘后重启读回：120 秒累计 99000B，不丢最近一分钟");
        [netReload noteSampleAt:netT + 120 recv:999999 send:999999 continuous:YES];
        DeskNetUsageSnapshot restartFirst = [netReload snapshotAt:netT + 120];
        Say(fabs(restartFirst.total30d - 99000.0) < 1e-6 && fabs(restartFirst.covered30d - 120.0) < 1e-6,
            @"重启后的首拍只重建基线：接口历史累计不进入账本");
        [netReload noteSampleAt:netT + 180 recv:1005999 send:1005999 continuous:YES];
        DeskNetUsageSnapshot restartSecond = [netReload snapshotAt:netT + 180];
        Say(fabs(restartSecond.total30d - 111000.0) < 1e-6 && fabs(restartSecond.covered30d - 180.0) < 1e-6,
            @"重启第二拍从新基线正常记 12000B / 60s");
        [[NSFileManager defaultManager] removeItemAtPath:netPath error:NULL];

        NSString *gapPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"deskboard-net-gap-%@.plist", NSUUID.UUID.UUIDString]];
        DeskNetUsage *gapNet = [[DeskNetUsage alloc] initWithPath:gapPath];
        [gapNet noteSampleAt:netT - 1000 recv:0 send:0 continuous:YES];
        [gapNet noteSampleAt:netT recv:1000000000 send:0 continuous:YES];
        DeskNetUsageSnapshot gapSnap = [gapNet snapshotAt:netT];
        Say(gapSnap.total30d == 0 && gapSnap.covered30d == 0,
            @"超过 5 分钟的长间隔不猜流量归属：累计与覆盖都保持 0");
        [gapNet noteSampleAt:netT + 60 recv:500 send:100 continuous:YES];
        [gapNet noteSampleAt:netT + 120 recv:100 send:50 continuous:YES];
        DeskNetUsageSnapshot resetSnap = [gapNet snapshotAt:netT + 120];
        Say(resetSnap.total30d == 0 && resetSnap.covered30d == 0,
            @"网卡计数器回退时只重置基线，不产生 unsigned 下溢假流量");
        [gapNet noteSampleAt:netT + 180 recv:1000 send:500 continuous:NO];
        [gapNet noteSampleAt:netT + 240 recv:1600 send:800 continuous:YES];
        DeskNetUsageSnapshot afterReset = [gapNet snapshotAt:netT + 240];
        Say(fabs(afterReset.total30d - 900.0) < 1e-6 && fabs(afterReset.covered30d - 60.0) < 1e-6,
            @"接口不连续时只重置基线：下一拍从新基线正常记 900B / 60s");
        [[NSFileManager defaultManager] removeItemAtPath:gapPath error:NULL];

        NSString *clockPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"deskboard-net-clock-%@.plist", NSUUID.UUID.UUIDString]];
        DeskNetUsage *clockNet = [[DeskNetUsage alloc] initWithPath:clockPath];
        [clockNet noteSampleAt:netT - 60 recv:0 send:0 continuous:YES];
        [clockNet noteSampleAt:netT recv:60000 send:0 continuous:YES];
        [clockNet noteSampleAt:netT - 30 recv:70000 send:0 continuous:YES];
        [clockNet noteSampleAt:netT + 30 recv:130000 send:0 continuous:YES];
        DeskNetUsageSnapshot clockSnap = [clockNet snapshotAt:netT + 30];
        Say(fabs(clockSnap.total30d - 90000.0) < 1e-6 && fabs(clockSnap.covered30d - 90.0) < 1e-6,
            @"时钟回拨后作废未来区间：不重复计成 150000B / 120s，实得 90000B / 90s");
        [[NSFileManager defaultManager] removeItemAtPath:clockPath error:NULL];

        NSString *calendarPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                  [NSString stringWithFormat:@"deskboard-net-calendar-%@.plist", NSUUID.UUID.UUIDString]];
        DeskNetUsage *calendarNet = [[DeskNetUsage alloc] initWithPath:calendarPath];
        NSCalendar *calendar = [NSCalendar currentCalendar];
        NSDate *todayStart = [calendar startOfDayForDate:[NSDate date]];
        for (NSInteger offset = 30; offset >= 0; offset--) {
            NSDate *day = [calendar dateByAddingUnit:NSCalendarUnitDay value:-offset toDate:todayStart options:0];
            NSTimeInterval start = [calendar startOfDayForDate:day].timeIntervalSince1970;
            double bytes = offset == 30 ? 50000.0 : offset == 7 ? 40000.0 : offset == 6 ? 80000.0 : 1000.0;
            [calendarNet noteSampleAt:start recv:0 send:0 continuous:YES];
            [calendarNet noteSampleAt:start + 60 recv:(unsigned long long)bytes send:0 continuous:YES];
        }
        DeskNetUsageSnapshot calendarSnap = [calendarNet snapshotAt:todayStart.timeIntervalSince1970 + 12 * 3600];
        Say(fabs(calendarSnap.today - 1000.0) < 1e-6 && fabs(calendarSnap.coveredToday - 60.0) < 1e-6,
            @"今日总量只含本地 00:00 后记录的 1000B / 60s（实得 %.0fB / %.0fs）", calendarSnap.today, calendarSnap.coveredToday);
        Say(fabs(calendarSnap.total7d - 86000.0) < 1e-6 && fabs(calendarSnap.covered7d - 420.0) < 1e-6,
            @"7 日总量含今天+前6日：86000B；7 天前的 40000B 不计入（实得 %.0fB / %.0fs）", calendarSnap.total7d, calendarSnap.covered7d);
        Say(fabs(calendarSnap.total30d - 148000.0) < 1e-6 && fabs(calendarSnap.covered30d - 1800.0) < 1e-6,
            @"30 日总量含今天+前29日：148000B；30 天前的 50000B 不计入（实得 %.0fB / %.0fs）", calendarSnap.total30d, calendarSnap.covered30d);
        [[NSFileManager defaultManager] removeItemAtPath:calendarPath error:NULL];

        NSDictionary *countersA = @{ @"en0": @[@100, @50], @"en1": @[@200, @100] };
        NSDictionary *countersGrow = @{ @"en0": @[@110, @60], @"en1": @[@210, @110] };
        NSDictionary *countersMasked = @{ @"en0": @[@110, @60], @"en1": @[@190, @120] };
        NSDictionary *countersAdded = @{ @"en0": @[@110, @60], @"en1": @[@210, @110], @"en2": @[@0, @0] };
        NSDictionary *countersRemoved = @{ @"en0": @[@110, @60] };
        Say(DeskSysmonNetCountersContinuous(countersA, countersGrow),
            @"逐接口计数都增长时判定连续");
        Say(!DeskSysmonNetCountersContinuous(countersA, countersMasked),
            @"单接口回退即使被另一接口增长掩盖，也判定不连续");
        Say(!DeskSysmonNetCountersContinuous(countersA, countersAdded) &&
            !DeskSysmonNetCountersContinuous(countersA, countersRemoved),
            @"接口新增或移除都判定不连续，不能把历史累计当本周期流量");

        Say(DeskSysmonWallSampleDue(100, 110) && DeskSysmonWallSampleDue(121, 111) &&
            DeskSysmonWallSampleDue(100, 0) && !DeskSysmonWallSampleDue(115, 111),
            @"系统采样门控：时钟回拨立即采、满 10 秒采、未到间隔不采");
        Say(DeskSysmonIsPhysicalNetInterface(@"en0") && DeskSysmonIsPhysicalNetInterface(@"en7"),
            @"物理网卡过滤接受 en0/en7");
        Say(!DeskSysmonIsPhysicalNetInterface(@"lo0") && !DeskSysmonIsPhysicalNetInterface(@"utun3") &&
            !DeskSysmonIsPhysicalNetInterface(@"awdl0") && !DeskSysmonIsPhysicalNetInterface(@"bridge0") &&
            !DeskSysmonIsPhysicalNetInterface(@"ppp0"),
            @"物理网卡过滤排除回环、VPN 隧道、AWDL、桥接与 PPP");

        printf("\n12 小时历史桶：口径、剪枝与落盘\n");
        NSTimeInterval T = [NSDate date].timeIntervalSince1970;
        NSString *hp = [NSTemporaryDirectory() stringByAppendingPathComponent:
                        [NSString stringWithFormat:@"deskboard-hist-%@.plist", NSUUID.UUID.UUIDString]];
        DeskHistory *H = [[DeskHistory alloc] initWithPath:hp];
        double cov = -1;
        Say(fabs([H averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&cov]) < 1e-9
            && cov == 0, @"空历史：平均 0 且 covered 0 —— 界面据此标\"已记录 0 小时\"，不假装满 12 小时");
        DeskProc *one = [DeskProc new];
        one.pid = 4242; one.name = @"跑满一核一分钟"; one.cpu = 100.0; one.mem = 50e6;
        one.wakeups = 10.0; one.sockets = 3; one.energy = 100.8;
        one.netInRate = 1000.0; one.netOutRate = 500.0;
        double sys0[5] = { 30.0, 19e9, 160.0, 5.0, 13.0 };
        [H noteSampleAt:T - 30 seconds:60.0 rows:@[one] totals:sys0];
        double c1 = -1;
        double avg = [H averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&c1];
        // 只攒到 60 秒时，分母是 60 而不是 43200 —— 否则冷启动头一天这根条子永远是亚像素
        Say(fabs(avg - 100.0) < 1e-6,
            @"数据不足 12 小时时分母收敛到已记录秒数：刚攒 60 秒、跑满一核 → %.1f%%（不是 %.4f%%）",
            avg, 100.0 * 60.0 / kDeskHistoryWindow);
        Say(fabs([H averageForPid:4242 metric:DeskHistNetwork now:T window:kDeskHistoryWindow covered:NULL]
                 - 1500.0) < 0.01,
            @"网络历史按收+发字节/秒存：1000+500 → %.0f",
            [H averageForPid:4242 metric:DeskHistNetwork now:T window:kDeskHistoryWindow covered:NULL]);
        double tc = 0;
        double ptotal = [H totalForPid:4242 metric:DeskHistNetwork now:T window:kDeskHistoryWindow covered:&tc];
        Say(fabs(ptotal - 1500.0 * 60.0) < 1e-6,
            @"网络累计 = 1500 B/s × 60s = %.0f B（covered %.0fs）", ptotal, tc);
        double stotal = [H totalForSystemMetric:DeskHistNetwork now:T window:kDeskHistoryWindow covered:NULL];
        Say(fabs(stotal - 5.0 * 60.0) < 1e-6,
            @"系统桶网络累计 = 5 B/s × 60s = %.0f B", stotal);
        double trackedTotal = [H totalForTrackedPidsMetric:DeskHistNetwork now:T
                                                    window:kDeskHistoryWindow covered:NULL];
        Say(fabs(trackedTotal - 1500.0 * 60.0) < 1e-6,
            @"已跟踪进程网络累计 = 1500 B/s × 60s = %.0f B", trackedTotal);
        Say(fabs(c1 - 60.0) < 1e-6, @"covered 如实报 60 秒，不冒充 12 小时");
        double hcs = -1;
        double savg = [H averageForSystemMetric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&hcs];
        Say(fabs(savg - 30.0) < 1e-6 && fabs(hcs - 60.0) < 1e-6,
            @"榜头系统总量同一口径：%.2f%%", savg);
        DeskProc *fresh = [DeskProc new];
        fresh.pid = 7777; fresh.name = @"刚启动没基线"; fresh.cpu = -1; fresh.mem = 20e6;
        fresh.wakeups = -1; fresh.energy = -1; fresh.sockets = 2;
        [H noteSampleAt:T - 30 seconds:5.0 rows:@[fresh] totals:sys0];
        double c2 = -1;
        [H averageForPid:7777 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&c2];
        Say(c2 <= 0, @"cpu<0 那一拍整条跳过，不拿假 0 拉低平均（covered=%.1f）", c2);
        [H noteSampleAt:T - 13 * 3600 seconds:5.0 rows:@[one] totals:sys0];
        // covered 现在是「这个进程自己被跟踪的秒数」：pid 4242 只在第一拍（60 秒）里被
        // leaders() 选中，cpu<0 那拍记的是另一个 pid，13 小时前那拍被剪掉 —— 所以是 60。
        // 旧口径拿窗口全局秒数（65）当分母，等于把没跟踪的时间当成 0，平均值被低估。
        double c3 = -1;
        [H averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&c3];
        Say(fabs(c3 - 60.0) < 1e-6, @"13 小时前的采样不进窗口（covered=%.0f，不是 65）", c3);
        double avgNow = -1, covNow = -1;
        avgNow = [H averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&covNow];
        Say([H flushIfNeeded], @"落盘成功");
        DeskHistory *H2 = [[DeskHistory alloc] initWithPath:hp];
        [H2 load];
        double c4 = -1;
        double avg2 = [H2 averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&c4];
        Say(fabs(avg2 - avgNow) < 1e-9 && fabs(c4 - covNow) < 1e-9,
            @"重启读回后平均值与 covered 不变（%.2f%% / %.0fs）", avg2, c4);
        // 攒满 12 小时后必须收敛回字面口径：跑满一核 60 秒、其余 11.98 小时是 0
        NSMutableArray<DeskProc *> *hIdle = [NSMutableArray array];
        DeskProc *hIdleProc = [DeskProc new];
        hIdleProc.pid = 4242; hIdleProc.name = @"跑满一核一分钟"; hIdleProc.cpu = 0; hIdleProc.mem = 50e6;
        hIdleProc.wakeups = 0; hIdleProc.sockets = 3; hIdleProc.energy = 0;
        [hIdle addObject:hIdleProc];
        DeskHistory *H3 = [[DeskHistory alloc] initWithPath:hp];
        for (int i = 0; i < 720; i++) {          // 720 拍 × 60 秒 = 正好 12 小时
            one.cpu = (i == 0) ? 100.0 : 0.0;    // 只有第一拍跑满一核
            [H3 noteSampleAt:T - (719 - i) * 60.0 seconds:60.0 rows:@[one] totals:sys0];
        }
        double c5 = -1;
        double hFull = [H3 averageForPid:4242 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&c5];
        Say(fabs(hFull - 100.0 * 60.0 / kDeskHistoryWindow) < 1e-6,
            @"攒满 12 小时后自动收敛回字面口径：%.4f%% == 100×60/43200（covered=%.0fs）", hFull, c5);
        NSMutableArray *many = [NSMutableArray array];
        for (int i = 0; i < 300; i++) {
            DeskProc *p = [DeskProc new];
            p.pid = (pid_t)(10000 + i); p.name = [NSString stringWithFormat:@"p%d", i];
            p.cpu = 300.0 / (i + 1); p.mem = 1e6 * (300 - i); p.wakeups = 5; p.sockets = i % 9; p.energy = 1.0;
            [many addObject:p];
        }
        [H2 noteSampleAt:T seconds:5.0 rows:many totals:sys0];
        Say(H2.trackedPids <= 40, @"一拍 300 个进程也只跟四榜前几名：trackedPids=%lu（文件不会无限长）",
            (unsigned long)H2.trackedPids);

        printf("\n24 小时能耗平均：保留窗口与 12h 查询互不污染\n");
        NSString *e24path = [NSTemporaryDirectory() stringByAppendingPathComponent:
                             [NSString stringWithFormat:@"deskboard-hist-24h-%@.plist", NSUUID.UUID.UUIDString]];
        DeskHistory *E24 = [[DeskHistory alloc] initWithPath:e24path];
        double e24sys[5] = { 0.0, 0.0, 24.0, 0.0, 0.0 };
        [E24 noteSampleAt:T - 13 * 3600 seconds:60 rows:@[one] totals:e24sys];
        double sysNow[5] = { 30.0, 19e9, 12.0, 5.0, 13.0 };
        [E24 noteSampleAt:T seconds:10 rows:@[one] totals:sysNow];
        double e24cov = -1;
        double e24avg = [E24 averageForSystemMetric:DeskHistEnergy now:T window:24.0 * 3600.0 covered:&e24cov];
        Say(fabs(e24avg - (24.0 * 60.0 + 12.0 * 10.0) / 70.0) < 1e-6 && fabs(e24cov - 70.0) < 1e-6,
            @"24h 能耗平均保留 13 小时前的桶：%.4fW / covered %.0fs（不是只拿最近 10 秒）",
            e24avg, e24cov);
        double e12cov = -1;
        double e12avg = [E24 averageForSystemMetric:DeskHistEnergy now:T window:kDeskHistoryWindow covered:&e12cov];
        Say(fabs(e12avg - 12.0) < 1e-6 && fabs(e12cov - 10.0) < 1e-6,
            @"原 12h 查询仍只吃最近 10 秒：%.1fW / covered %.0fs", e12avg, e12cov);
        Say([E24 flushIfNeeded], @"24h 历史落盘成功");
        DeskHistory *E24Reload = [[DeskHistory alloc] initWithPath:e24path];
        [E24Reload load];
        double e24covReload = -1;
        double e24avgReload = [E24Reload averageForSystemMetric:DeskHistEnergy now:T window:24.0 * 3600.0
                                                        covered:&e24covReload];
        Say(fabs(e24avgReload - e24avg) < 1e-9 && fabs(e24covReload - 70.0) < 1e-6,
            @"重启读回后 24h 能耗平均与 covered 不变：%.4fW / %.0fs", e24avgReload, e24covReload);
        [[NSFileManager defaultManager] removeItemAtPath:e24path error:NULL];

        // GPU 历史：root/系统进程（WindowServer）proc_pid_rusage 读不到，只能记 GPU 列；
        // 普通进程的 GPU 列也按同一口径记。两条都要能取回 12h 平均。
        {
            NSString *gpath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                               [NSString stringWithFormat:@"deskboard-hist-gpu-%@.plist", NSUUID.UUID.UUIDString]];
            DeskHistory *GH = [[DeskHistory alloc] initWithPath:gpath];
            DeskProc *root = [DeskProc new];
            root.pid = 9999; root.name = @"WindowServer";
            root.cpu = -1; root.mem = -1; root.energy = -1; root.wakeups = -1;
            root.netInRate = -1; root.netOutRate = -1; root.gpu = 40;
            DeskProc *user = [DeskProc new];
            user.pid = 9998; user.name = @"Qoder";
            user.cpu = 10; user.mem = 1e8; user.energy = 1; user.wakeups = 1;
            user.netInRate = 1; user.netOutRate = 1; user.gpu = 20;
            double gt[5] = { 30, 19e9, 100, 2, 60 };
            [GH noteSampleAt:T - 30 seconds:60.0 rows:@[root, user] totals:gt];
            double gcov = -1, gcpu = -1;
            double ga = [GH averageForPid:9999 metric:DeskHistGPU now:T window:kDeskHistoryWindow covered:&gcov];
            [GH averageForPid:9999 metric:DeskHistCPU now:T window:kDeskHistoryWindow covered:&gcpu];
            Say(fabs(ga - 40.0) < 1e-6 && fabs(gcov - 60.0) < 1e-6,
                @"GPU-only 系统进程（读不到 CPU）仍记 GPU 12h：%.1f%% / covered %.0fs", ga, gcov);
            Say(fabs([GH averageForPid:9998 metric:DeskHistGPU now:T window:kDeskHistoryWindow covered:NULL] - 20.0) < 1e-6,
                @"普通进程 GPU 列同一口径：20.0%%");
            [[NSFileManager defaultManager] removeItemAtPath:gpath error:NULL];
        }

        // 实机历史里抓到过 9e19 的网络桶（网卡计数器回绕），它会把 12h 累计带成 1e20。
        // 读回时用该桶的进程累计修复；不能让这个脏样本继续上屏。
        {
            NSString *badPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"deskboard-hist-bad-%@.plist", NSUUID.UUID.UUIDString]];
            long long bucket = (long long)floor([NSDate date].timeIntervalSince1970 / 60.0);
            NSDictionary *bad = @{
                @"v": @5,
                @"b": @{ [NSString stringWithFormat:@"%lld", bucket]: @{
                    @"s": @60.0,
                    @"sys": @[@0.0, @0.0, @0.0, @1e20, @0.0],
                    @"p": @{ @"4242": @[@60.0, @0.0, @0.0, @0.0, @90000.0, @0.0] }
                }}
            };
            NSData *bd = [NSPropertyListSerialization dataWithPropertyList:bad
                                                                     format:NSPropertyListBinaryFormat_v1_0
                                                                    options:0 error:NULL];
            [bd writeToFile:badPath atomically:YES];
            DeskHistory *BH = [[DeskHistory alloc] initWithPath:badPath];
            [BH load];
            double repaired = [BH totalForSystemMetric:DeskHistNetwork
                                                  now:[NSDate date].timeIntervalSince1970
                                               window:kDeskHistoryWindow covered:NULL];
            Say(fabs(repaired - 90000.0) < 1e-6,
                @"v4 脏网络桶读回时按进程累计修复：1e20 → %.0f", repaired);
            [[NSFileManager defaultManager] removeItemAtPath:badPath error:NULL];
        }
        // 能耗列在 v4 从"CPU%+唤醒×0.08"的估算分换成内核纳焦实测瓦数。
        // 量纲不同的旧桶必须整份丢掉，否则 12h 能耗平均会拿几十点当零点几瓦。
        {
            NSString *oldPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"deskboard-hist-old-%@.plist", NSUUID.UUID.UUIDString]];
            long long bucket = (long long)floor([NSDate date].timeIntervalSince1970 / 60.0);
            NSDictionary *oldv = @{
                @"v": @3,
                @"b": @{ [NSString stringWithFormat:@"%lld", bucket]: @{
                    @"s": @60.0,
                    @"sys": @[@0.0, @0.0, @0.0, @0.0],
                    @"p": @{ @"4242": @[@60.0, @0.0, @0.0, @35.0, @0.0] }
                }}
            };
            NSData *od = [NSPropertyListSerialization dataWithPropertyList:oldv
                                                                     format:NSPropertyListBinaryFormat_v1_0
                                                                    options:0 error:NULL];
            [od writeToFile:oldPath atomically:YES];
            DeskHistory *OH = [[DeskHistory alloc] initWithPath:oldPath];
            [OH load];
            Say(OH.recordedSeconds == 0,
                @"v3 的能耗估算分不混进 v4 的瓦数口径：旧历史整份丢弃（%.0fs）", OH.recordedSeconds);
            [[NSFileManager defaultManager] removeItemAtPath:oldPath error:NULL];
        }
        // 形状损坏的 v4 桶（文件是外部边界：可能损坏/被手改）：坏桶整桶丢、坏条目单条丢，
        // 好桶保留。修复前这些会在 load 或下一拍 noteSampleAt 里越界/不识别 selector 直接崩。
        {
            NSString *badPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                                 [NSString stringWithFormat:@"deskboard-hist-shape-%@.plist", NSUUID.UUID.UUIDString]];
            long long bucket = (long long)floor([NSDate date].timeIntervalSince1970 / 60.0);
            NSString *bk = [NSString stringWithFormat:@"%lld", bucket];
            NSDictionary *bad = @{
                @"v": @5,
                @"b": @{
                    [NSString stringWithFormat:@"%lld", bucket - 1]: @{
                        @"s": @60.0, @"sys": @[@1.0, @2.0],          // sys 短数组 → 整桶丢
                        @"p": @{ @"1": @[@60.0, @1.0, @2.0, @3.0, @4.0] } },
                    [NSString stringWithFormat:@"%lld", bucket - 2]: @{
                        @"s": @60.0, @"sys": @[@1.0, @2.0, @3.0, @4.0, @5.0],
                        @"p": @"不是字典" },                          // p 坏 → 桶留、条目清空
                    bk: @{
                        @"s": @60.0, @"sys": @[@10.0, @20.0, @30.0, @40.0, @50.0],
                        @"p": @{ @"555": @[@60.0, @6000.0, @1.0, @2.0, @3.0, @0.0],  // 好条目：CPU和6000/自己被跟踪的60s=100%
                                 @"666": @[@60.0, @1.0] } },                  // e 短 → 单条丢
                    [NSString stringWithFormat:@"%lld", bucket - 3]: @{
                        @"s": @"六十", @"sys": @[@1.0, @2.0, @3.0, @4.0, @5.0], @"p": @{} },  // s 坏 → 丢
                    [NSString stringWithFormat:@"%lld", bucket - 4]: @{
                        @"s": @60.0, @"sys": @[@1.0, @"坏", @3.0, @4.0, @5.0], @"p": @{} },  // 元素类型坏 → 丢
                }
            };
            NSData *bd = [NSPropertyListSerialization dataWithPropertyList:bad
                                                                     format:NSPropertyListBinaryFormat_v1_0
                                                                    options:0 error:NULL];
            Say(bd != nil && [bd writeToFile:badPath atomically:YES], @"坏形状测试文件写盘成功");
            DeskHistory *SH = [[DeskHistory alloc] initWithPath:badPath];
            Say([SH load], @"形状损坏的 v5 文件：load 不崩");
            Say(fabs(SH.recordedSeconds - 120.0) < 1e-6,
                @"坏桶整桶丢、p 坏的桶清空条目保留：只剩 2 个好桶 120s（实得 %.0f）", SH.recordedSeconds);
            Say(SH.trackedPids == 1, @"短 e 条目单条丢：只跟踪好条目 pid 555（实得 %lu）",
                (unsigned long)SH.trackedPids);
            double scov = -1;
            double savg = [SH averageForPid:555 metric:DeskHistCPU now:[NSDate date].timeIntervalSince1970
                                     window:kDeskHistoryWindow covered:&scov];
            Say(fabs(savg - 100.0) < 1e-6, @"好条目读回口径不变：100%%（实得 %.2f）", savg);
            // 修复前的必崩路径：读回的桶里同 pid 再攒一拍（短数组/不可变容器都在这炸）
            DeskProc *again = [DeskProc new];
            again.pid = 555; again.name = @"再来一拍"; again.cpu = 80.0; again.mem = 1e6;
            again.wakeups = 1; again.energy = 1.0; again.netInRate = 10; again.netOutRate = 10;
            double t5[5] = { 1, 1, 1, 1, 0 };
            [SH noteSampleAt:bucket * 60.0 + 30.0 seconds:5.0 rows:@[again] totals:t5];
            Say(fabs(SH.recordedSeconds - 125.0) < 1e-6,
                @"坏形状文件读回后同桶再攒一拍不崩：120+5=125s（实得 %.0f）", SH.recordedSeconds);
            [[NSFileManager defaultManager] removeItemAtPath:badPath error:NULL];
        }
        [[NSFileManager defaultManager] removeItemAtPath:hp error:NULL];

        printf("\n网卡计数器缓冲解析：畸形消息不许带崩组件\n");
        {
            struct if_msghdr2 m;
            memset(&m, 0, sizeof(m));
            m.ifm_msglen = sizeof(m);
            m.ifm_version = RTM_VERSION;
            m.ifm_type = RTM_IFINFO2;
            m.ifm_index = 7;
            m.ifm_data.ifi_ibytes = 123456;
            m.ifm_data.ifi_obytes = 654321;
            unsigned long long r = 0, s = 0;
            Say(DeskSysmonParseIfList2(&m, sizeof(m), 7, &r, &s) && r == 123456 && s == 654321,
                @"良构 IFINFO2：取到网卡 7 的收发（%llu/%llu）", r, s);
            r = s = 0;
            Say(!DeskSysmonParseIfList2(&m, sizeof(struct if_msghdr) - 1, 7, &r, &s),
                @"header 截断：拒绝而不是越界读");
            struct if_msghdr2 z = m; z.ifm_msglen = 0;
            Say(!DeskSysmonParseIfList2(&z, sizeof(z), 7, &r, &s),
                @"msglen=0：拒绝而不是死循环");
            struct if_msghdr2 big = m; big.ifm_msglen = sizeof(big) + 100;
            Say(!DeskSysmonParseIfList2(&big, sizeof(big), 7, &r, &s),
                @"msglen 越过缓冲尾：拒绝");
            struct if_msghdr2 cut = m; cut.ifm_msglen = sizeof(struct if_msghdr);
            Say(!DeskSysmonParseIfList2(&cut, sizeof(struct if_msghdr), 7, &r, &s),
                @"IFINFO2 头在但 if_data64 截断：跳过不读");
            struct { struct if_msghdr2 a, b; } two;
            memset(&two, 0, sizeof(two));
            two.a = m; two.a.ifm_index = 3;
            two.b = m; two.b.ifm_index = 7;
            r = s = 0;
            Say(DeskSysmonParseIfList2(&two, sizeof(two), 7, &r, &s) && r == 123456,
                @"多消息遍历：跳过网卡 3 找到网卡 7");
            // 真实缓冲里混着比 if_msghdr 短的 NEWADDR 消息（实测 msglen=60）：
            // 按 if_msghdr 卡下限会把它们当坏数据，整个解析提前返回 NO —— 实测踩过
            unsigned char mix[60 + sizeof(struct if_msghdr2)];
            memset(mix, 0, sizeof(mix));
            struct if_msghdr *h = (struct if_msghdr *)mix;
            h->ifm_msglen = 60;
            h->ifm_type = RTM_NEWADDR;
            memcpy(mix + 60, &m, sizeof(m));
            r = s = 0;
            Say(DeskSysmonParseIfList2(mix, sizeof(mix), 7, &r, &s) && r == 123456,
                @"短 NEWADDR 消息不误杀：跳过它接着找到 IFINFO2");
        }

        // 实机抓到过一次：素材源自己不"变形"，所以 updateRows: 里那句按 isWarped 的
        // 缓动吸附没跑，烘出来的位图只有灰轨道、没有进度条。这条守住换拍后条子仍然满。
        mv.quadOffsets = mo;                      // 进变形态
        NSMutableArray<DeskProc *> *bake = [NSMutableArray array];
        for (int i = 0; i < 16; i++) {
            DeskProc *p = [DeskProc new];
            p.pid = (pid_t)(2000 + i);
            p.name = [NSString stringWithFormat:@"烘检进程 %02d", i];
            p.cpu = 50.0 - i; p.mem = 300e6; p.energy = 10.0; p.sockets = 3;
            [bake addObject:p];
        }
        mv.totalNetRecv = 2.5e6; mv.totalNetSend = 1.2e6;
        mv.netInterface = @"en0";
        mv.netAddress = @"192.168.31.23";
        mv.netIsWiFi = YES;
        mv.netUsage = (DeskNetUsageSnapshot){ .today = 18.6e9, .total7d = 99.4e9,
            .total30d = 426.8e9,
            .coveredToday = 86400, .covered7d = 7 * 86400, .covered30d = 30 * 86400 };
        [mv updateRows:bake];                     // 换一拍数据
        NSBitmapImageRep *baked = [mv bakedFlatBitmap];
        Say(baked != nil, @"烘得出位图（%ldx%ld）", (long)baked.pixelsWide, (long)baked.pixelsHigh);
        if (baked) {
            unsigned char *px = baked.bitmapData;
            NSUInteger spp = baked.bitsPerPixel / 8, n = baked.pixelsWide * baked.pixelsHigh, blue = 0;
            for (NSUInteger i = 0; i < n; i++) {
                unsigned char *q = px + i * spp;
                // CPU 榜那条蓝 (91,184,255)：条子要是停在 0，一个这种像素都不会有
                if (q[3] > 200 && labs((long)q[0] - 91) < 40 && labs((long)q[1] - 184) < 40
                    && labs((long)q[2] - 255) < 25) blue++;
            }
            Say(blue > 300, @"烘出来的位图里有 %lu 个进度条蓝像素 —— 素材源的条子没退回 0",
                (unsigned long)blue);
        }
        // 变形态画的是素材源烘出来的位图 —— 凡是"读数依赖的数"没搬过去，位图上就是另一个值。
        // 能耗占比差点栽在这：正形态印 41%、变形那张全印 0%。注意这条守的是"变形前后读数一致"
        // 这个不变量本身，**不是**守 takeSnapshotFrom 里某一行赋值：实测把 `_energyTotal = src->_energyTotal`
        // 加回去再删掉，215 条一条不动 —— 因为 updateRows: 会拿 _all 重算分母，那行赋值是冗余的（已删）。
        {
            DeskMonitorView *src = [mv flatSourceForVerify];
            Say(src != nil, @"变形态烘得出素材源");
            Say([src energyShareTotal] > 0 && fabs([src energyShareTotal] - [mv energyShareTotal]) < 0.001,
                @"素材源自己算出的分母 >0 且与本体相等：%.1f == %.1f",
                [src energyShareTotal], [mv energyShareTotal]);
            NSString *liveAgg = [mv aggregateTextForMetric:DeskMonitorMetricEnergy];
            NSString *flatAgg = [src aggregateTextForMetric:DeskMonitorMetricEnergy];
            Say([liveAgg isEqualToString:flatAgg], @"能耗榜头两边同一个串：「%@」/「%@」", flatAgg, liveAgg);
            NSString *liveRow = [mv valueTextFor:bake[0] metric:DeskMonitorMetricEnergy];
            NSString *flatRow = [src valueTextFor:bake[0] metric:DeskMonitorMetricEnergy];
            Say([liveRow isEqualToString:flatRow] && [liveRow hasSuffix:@"%"],
                @"同一行在正形态和变形态里读数一致：%@ / %@", liveRow, flatRow);
            Say([[mv networkUsageTextAtColumn:0] isEqualToString:[src networkUsageTextAtColumn:0]] &&
                [[mv networkUsageTextAtColumn:1] isEqualToString:[src networkUsageTextAtColumn:1]] &&
                [[mv networkUsageTextAtColumn:2] isEqualToString:[src networkUsageTextAtColumn:2]],
                @"变形态素材源保留三项网络汇总：%@ / %@ / %@",
                [src networkUsageTextAtColumn:0], [src networkUsageTextAtColumn:1], [src networkUsageTextAtColumn:2]);
            Say([[mv networkConnectionText] isEqualToString:[src networkConnectionText]]
                && [[mv networkIPv4Text] isEqualToString:[src networkIPv4Text]],
                @"变形态素材源保留网络连接与 IPv4：%@ / %@",
                [src networkConnectionText], [src networkIPv4Text]);
        }
        mv.quadOffsets = DeskQuadOffsetsZero();

        mv.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        NSMutableArray<DeskProc *> *mk = [NSMutableArray array];
        for (int i = 0; i < 16; i++) {
            DeskProc *p = [DeskProc new];
            p.pid = (pid_t)(1000 + i);
            p.name = [NSString stringWithFormat:@"测试进程 %02d", i];
            p.cpu = 40.0 - i; p.mem = (400 - i * 20) * 1048576.0;
            p.energy = 30.0 - i; p.sockets = 8 - (i % 8);
            [mk addObject:p];
        }
        [mv updateRows:mk];
        NSRect r0 = [mv rowRectAtMetric:0 row:1 in:mv.bounds];
        NSInteger hitMetric = -1;
        Say([mv hitTestRowAt:NSMakePoint(NSMidX(r0), NSMidY(r0)) in:mv.bounds metric:&hitMetric] == 1
            && hitMetric == 0, @"命中测试认得是哪一榜的哪一行");
        NSRect otherRow = [mv rowRectAtMetric:2 row:0 in:mv.bounds];
        Say([mv hitTestRowAt:NSMakePoint(NSMidX(otherRow), NSMidY(otherRow)) in:mv.bounds
                        metric:&hitMetric] == 0 && hitMetric == 2,
            @"悬停只会点亮一行，不会四榜一起亮");

        // 刻度换算的回归哨兵：rusage 的 CPU 时间是 mach 刻度不是纳秒（本机 1 刻度 = 41.667ns）。
        // 忘了换算的话，一个跑满一核的进程只会读到 2.4%，榜就全是 0。这里自己烧一核来验。
        DeskProcsMonitor *pm = [DeskProcsMonitor new];
        [pm sample];
        volatile double burn = 0;
        NSDate *until = [NSDate dateWithTimeIntervalSinceNow:0.8];
        while ([until timeIntervalSinceNow] > 0) burn += sqrt(burn + 1.0001);
        NSArray<DeskProc *> *rows = [pm sample];
        DeskProc *me = nil;
        for (DeskProc *p in rows) if (p.pid == getpid()) me = p;
        Say(me != nil, @"采到了自己（pid %d）", (int)getpid());
        Say(me && me.cpu > 60.0,
            @"烧一核 0.8 秒后自报 %%CPU=%.1f（刻度算错只会读到 %.1f 上下）",
            me ? me.cpu : -1, me ? me.cpu / 41.667 : -1);
        // 能耗必须是内核 rusage 的实测瓦数，而不是旧公式 cpu + wakeups×0.08 的估算分。
        // 旧公式下同一个进程会报 ~80 分；实测瓦数应该在个位数。这条同时钉住数据来源和量纲。
        Say(me && me.energy > 0 && me.energy < 20.0,
            @"能耗取自 ri_energy_nj 实测瓦数：烧一核 0.8 秒 → %.3fW（旧估算公式会报 %.1f 分）",
            me ? me.energy : -1, me ? me.cpu + me.wakeups * 0.08 : -1);
        Say(me && me.mem > 1e6, @"内存这一拍就有值（%.0fM），不用等第二拍", me ? me.mem / 1e6 : 0);
        Say(rows.count > 50, @"这一拍读到 %lu 个本用户进程", (unsigned long)rows.count);
        NSInteger netSeen = 0;
        for (DeskProc *p in rows) if (p.netIn >= 0 && p.netOut >= 0) netSeen++;
        Say(netSeen > 0, @"nettop 单次采样读到 %ld 个进程的累计收发字节（每拍约 0.01s）", (long)netSeen);

        // 实机对照实验（tools/probe_smooth.m，同一个字符串上屏三条路径各开一个窗口，
        // screencapture -l 逐窗抓真像素）：非 layer 直绘 / layer 背衬 / NSImage 贴图，
        // 三张的字缘暗像素都是 0.000%，亮像素完全相等 —— 图层根本不是"字带阴影"的原因。
        // 既然没差别，就跟着另外两块组件保持非 layer-backed，别单独开。
        Say(!mv.wantsLayer, @"活动监视器不是 layer-backed（实机测过：开图层不会改变字缘，纯跟着另两块走）");
        DeskMonitorHoverView *hv = [DeskMonitorHoverView new];
        Say(!hv.wantsLayer, @"悬停浮层也不开图层");

        {
            // 抬头和底部图例已按用户要求整块删掉（2026-10-29），这里改成守"它们没有偷偷回来"。
            // 悬停气泡那两句解释同样是行级说明的唯一出处，被谁顺手删了就没人知道第三列是什么。
            NSString *src = [NSString stringWithContentsOfFile:@"monitor_view.m"
                                                      encoding:NSUTF8StringEncoding error:NULL];
            Say(src.length > 0, @"读到了 monitor_view.m 源码（这条断言的前提）");
            Say([src rangeOfString:@"条=现在 · 右列=12h（CPU/内存/能耗=均，网络=累计）"].location == NSNotFound,
                @"底部图例不再上屏（抬头/表尾已删）");
            Say([src rangeOfString:@"ACTIVITY MONITOR"].location == NSNotFound,
                @"抬头那行「ACTIVITY MONITOR · PROC-01 · N」不再上屏");
            Say([src rangeOfString:@"12h 平均 = 过去 12 小时"].location != NSNotFound,
                @"悬停气泡那句解释还在（①在行级的答案）");
            Say([src rangeOfString:@"双击看原生活动监视器"].location != NSNotFound,
                @"气泡里那条入口提示还在");
            Say([src rangeOfString:@"SYSTEM CPU"].location == NSNotFound,
                @"活动监视器没有 SYSTEM CPU 大读数");
        }
        {
            // 悬停里那行 12h 内存也必须和行内/榜头同一进制：都用 1024³ 并写明单位。
            DeskMonitorHoverView *h = [[DeskMonitorHoverView alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
            h.histMetric = DeskMonitorMetricMemory;
            h.histCovered = 1.0;
            h.histAvg = 900 * 1048576.0;
            Say([[h historyText] isEqualToString:@"12h 900 MiB"],
                @"悬停 12h 内存用 MiB：「%@」", [h historyText]);
            h.histAvg = 1.5 * 1073741824.0;
            Say([[h historyText] isEqualToString:@"12h 1.5 GiB"],
                @"悬停 12h 内存 1.5 GiB →「%@」", [h historyText]);
            h.histMetric = DeskMonitorMetricNetwork;
            h.histAvg = 1.5e6;
            Say([[h historyText] isEqualToString:@"12h 1.5M/s"],
                @"悬停 12h 网络是速率不是连接数：「%@」", [h historyText]);
            h.histMetric = DeskMonitorMetricGPU;
            h.histAvg = 18.2; h.histCovered = 12.0 * 3600.0; h.gpu = 53.0;
            Say([[h historyText] isEqualToString:@"12h 18.2%"],
                @"悬停 12h GPU 用百分比：「%@」", [h historyText]);
            Say([[h historyFoot] containsString:@"GPU"],
                @"悬停 GPU 底行走 GPU 口径：「%@」", [h historyFoot]);
            h.histMetric = DeskMonitorMetricNetwork;
            h.histTotal = 3.4e9;
            Say([[h historyFoot] containsString:@"12h 累计 3.4G"],
                @"悬停网络底行给出 12h 累计：「%@」", [h historyFoot]);
            h.histTotal = -1;
            Say([[h historyFoot] containsString:@"流量=当前收发速率"],
                @"没有累计数据时底行退回速率说明：「%@」", [h historyFoot]);
        }
        {
            // 悬停气泡的「这个进程是干什么的」：查表、Helper 角色、App 包兜底、出处，
            // 以及最后一条 —— 认不出来就留白，不许编一句「未知进程」糊上去。
            Say([DeskProcIntroText(@"WindowServer", nil) containsString:@"窗口服务器"],
                @"系统进程介绍走内置表：%@", DeskProcIntroText(@"WindowServer", nil));
            NSString *chromeHelperPath = @"/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)";
            NSString *ci = DeskProcIntroText(@"Google Chrome Helper (Renderer)", chromeHelperPath);
            Say([ci containsString:@"Google Chrome"] && [ci containsString:@"渲染"],
                @"Helper 认得出所属应用与角色：%@", ci);
            NSString *unknown = DeskProcIntroText(@"Foo Studio",
                                                  @"/Applications/Foo Studio.app/Contents/MacOS/Foo Studio");
            Say([unknown containsString:@"Foo Studio"],
                @"表里没有的应用按 .app 包名兜底：%@", unknown);
            // 这家进程名是 UURemoteServer（UU + Remote），前缀里只有一个 r；
            // 写成 uurremote 时这条会退回「应用内的进程」，实机名字实测能抓出来。
            Say([DeskProcIntroText(@"UURemoteServer", @"/Applications/UURemote.app/Contents/Helpers/UURemoteServer")
                 containsString:@"UU 远程"],
                @"UU 远程按真实进程名前缀识别：%@",
                DeskProcIntroText(@"UURemoteServer", @"/Applications/UURemote.app/Contents/Helpers/UURemoteServer"));
            Say([DeskProcIntroText(@"zzz-no-such-thing", nil) length] == 0,
                @"既不在表里也拿不到路径 → 不编介绍，返回 nil");
            Say([DeskProcOriginText(@"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
                 isEqualToString:@"来自 /Applications/Google Chrome.app"],
                @"出处给 App 包路径而不是可执行文件：%@",
                DeskProcOriginText(@"/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"));
            NSString *homePath = [NSHomeDirectory() stringByAppendingString:@"/bin/tool"];
            Say([DeskProcOriginText(homePath) containsString:@"~/bin/tool"],
                @"出处里的家目录缩成 ~：%@", DeskProcOriginText(homePath));
            NSString *ownPath = DeskProcExecutablePath(getpid());
            Say(ownPath.length > 0 && [ownPath hasSuffix:@"verify"],
                @"按 pid 取得到自己的可执行路径：%@", ownPath);
            Say([DeskProcIntroText(ownPath.lastPathComponent, ownPath) containsString:@"命令行"],
                @"家目录里的自建工具给诚实的兜底：%@", DeskProcIntroText(ownPath.lastPathComponent, ownPath));

            DeskMonitorHoverView *ih = [[DeskMonitorHoverView alloc]
                initWithFrame:NSMakeRect(0, 0, kDeskMonitorHoverSize.width, kDeskMonitorHoverSize.height)];
            ih.intro = @"短介绍。";
            Say([ih introLineCount] == 1, @"短介绍占 1 行");
            ih.intro = @"这是一条故意写得很长的介绍，用来确认气泡最多只给两行、多出来的会被省略号收掉，不会把下面的读数顶出气泡外。";
            Say([ih introLineCount] == 2, @"长介绍封顶 2 行（实得 %ld）", (long)[ih introLineCount]);
            Say(kDeskMonitorHoverSize.width == 240 && kDeskMonitorHoverSize.height >= 190,
                @"气泡定稿尺寸 %.0f×%.0f 容得下介绍",
                kDeskMonitorHoverSize.width, kDeskMonitorHoverSize.height);

            // 属性设了但 drawRect 没画，上面的断言照样全绿 —— 补一条源码闸
            NSString *hoverSrc = [NSString stringWithContentsOfFile:@"monitor_view.m"
                                                           encoding:NSUTF8StringEncoding error:NULL];
            Say([hoverSrc rangeOfString:@"MonPara(_intro"].location != NSNotFound,
                @"drawRect 真的把介绍画出来了（不是只存了属性）");
            Say([hoverSrc rangeOfString:@"MonPara(_origin"].location != NSNotFound,
                @"drawRect 真的把出处画出来了");
        }
        {
            // 存档夹边：只保证整块留在可视区，下限必须是 0。
            // 这条钉的是"拖不动"的真凶回归 —— 把下限改回 16，第一条立刻变红。
            NSRect vf2 = NSMakeRect(0, 0, 1512, 921);
            NSSize card = NSMakeSize(432, 294);
            DeskPlace p = DeskPlaceClamp((DeskPlace){ .corner = 1, .dx = -14, .dy = -14 }, card, vf2);
            Say(p.dx == 0 && p.dy == 0,
                @"贴边拖过头 → 夹到 0，不是 16（16 就是重申时弹回原位的真凶）：dx=%.0f dy=%.0f",
                p.dx, p.dy);
            DeskPlace q = DeskPlaceClamp((DeskPlace){ .corner = 1, .dx = 5000, .dy = 5000 }, card, vf2);
            Say(q.dx == vf2.size.width - card.width && q.dy == vf2.size.height - card.height,
                @"拖出另一侧 → 夹到整块刚好留在可视区内：dx=%.0f dy=%.0f", q.dx, q.dy);
            DeskPlace r = DeskPlaceClamp((DeskPlace){ .corner = 9, .dx = 40, .dy = 40 }, card, vf2);
            Say(r.corner == 1 && r.dx == 40 && r.dy == 40,
                @"角位越界被收敛，未越界的 dx/dy 原样保留：corner=%ld dx=%.0f dy=%.0f",
                (long)r.corner, r.dx, r.dy);
        }
        {
            // 「看得见的卡片框 → 角 + 距边」只留一套换算：四块组件落档和锁定时的位置记忆都走它。
            NSRect vf3 = NSMakeRect(0, 0, 1512, 921);
            NSSize card3 = NSMakeSize(432, 294);
            DeskPlace tr = DeskPlaceFromFrame(
                NSMakeRect(NSMaxX(vf3) - card3.width - 40, NSMaxY(vf3) - card3.height - 24,
                           card3.width, card3.height), card3, vf3);
            DeskPlace tl = DeskPlaceFromFrame(NSMakeRect(20, 600, card3.width, card3.height), card3, vf3);
            DeskPlace bl = DeskPlaceFromFrame(NSMakeRect(20, 30, card3.width, card3.height), card3, vf3);
            DeskPlace br = DeskPlaceFromFrame(
                NSMakeRect(NSMaxX(vf3) - card3.width - 12, 30, card3.width, card3.height), card3, vf3);
            Say(tr.corner == 1 && fabs(tr.dx - 40) < 0.1 && fabs(tr.dy - 24) < 0.1 &&
                tl.corner == 0 && fabs(tl.dx - 20) < 0.1 && fabs(tl.dy - 27) < 0.1 &&
                bl.corner == 2 && fabs(bl.dx - 20) < 0.1 && fabs(bl.dy - 30) < 0.1 &&
                br.corner == 3 && fabs(br.dx - 12) < 0.1 && fabs(br.dy - 30) < 0.1,
                @"窗口框 → 四角距边：右上 %.0f/%.0f 左上 %.0f/%.0f 左下 %.0f/%.0f 右下 %.0f/%.0f",
                tr.dx, tr.dy, tl.dx, tl.dy, bl.dx, bl.dy, br.dx, br.dy);
            NSRect (^rectFor)(DeskPlace) = ^NSRect(DeskPlace p) {
                CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf3) - card3.width - p.dx
                                                             : NSMinX(vf3) + p.dx;
                CGFloat y = (p.corner >= 2) ? NSMinY(vf3) + p.dy
                                            : NSMaxY(vf3) - card3.height - p.dy;
                return NSMakeRect(x, y, card3.width, card3.height);
            };
            DeskPlace round = DeskPlaceFromFrame(rectFor(br), card3, vf3);
            Say(round.corner == br.corner && fabs(round.dx - br.dx) < 0.1 &&
                fabs(round.dy - br.dy) < 0.1,
                @"往返一致：右下保存后再摆回同一个框（角%ld %.0f/%.0f）",
                (long)round.corner, round.dx, round.dy);
            DeskPlace off = DeskPlaceFromFrame(NSMakeRect(-200, -200, card3.width, card3.height),
                                               card3, vf3);
            Say(off.corner == 2 && off.dx == 0 && off.dy == 0,
                @"拖出可视区被夹回边界，不存越界值：左下 %.0f/%.0f", off.dx, off.dy);
        }

        printf("\n一键全显/全隐：源码闸（main.m 不进这套 CLI 的链接，只能读源码守结构）\n");
        NSString *allSrc = [NSString stringWithContentsOfFile:
                            [root stringByAppendingPathComponent:@"main.m"]
                                                      encoding:NSUTF8StringEncoding error:nil];
        Say(allSrc.length > 0, @"读到了 main.m 源码（一键显隐断言的前提）");
        Say([allSrc rangeOfString:@"卡片面板（系统状态）"].location == NSNotFound,
            @"卡片面板菜单已完全移除");
        Say(![[NSFileManager defaultManager] fileExistsAtPath:
              [root stringByAppendingPathComponent:@"panel_view.m"]],
            @"卡片面板视图源码已删除");
        // 菜单栏图标走原生 NSStatusItem：系统自己布局、自己管层级。
        // 浮窗方案（NSPanel + NSStatusWindowLevel + orderFrontRegardless）会脱离队列、
        // 盖住别的应用图标，2026-11-28 已根治移除 —— 这里反向闸住，防止回退。
        Say([allSrc containsString:@"_statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:"]
            && [allSrc containsString:@"_statusItem.button.image = DeskStatusGlyph()"],
            @"菜单栏图标使用原生 NSStatusItem + template 图");
        Say([allSrc rangeOfString:@"DeskMenuBarButtonView"].location == NSNotFound
            && [allSrc rangeOfString:@"showMenuBarFallbackIfNeeded"].location == NSNotFound
            && [allSrc rangeOfString:@"_menuBarFallback"].location == NSNotFound
            && [allSrc rangeOfString:@"_menuBarLayoutTimer"].location == NSNotFound
            && [allSrc rangeOfString:@"_statusItem.button.hidden = YES"].location == NSNotFound
            && [allSrc rangeOfString:@"DeskRepositionStatusItem"].location == NSNotFound
            && [allSrc rangeOfString:@"DeskSystemStatusItemsLeft"].location == NSNotFound,
            @"已无伪造菜单栏图标的浮窗（间距自适应、不盖住其他应用）");
        {
            NSRange refreshRange = [allSrc rangeOfString:@"- (void)refreshMonitor:"];
            NSRange refreshEnd = [allSrc rangeOfString:@"\n}\n" options:0
                                  range:NSMakeRange(NSMaxRange(refreshRange), 5000)];
            NSString *refreshBody = (refreshRange.location != NSNotFound && refreshEnd.location != NSNotFound)
                ? [allSrc substringWithRange:NSMakeRange(NSMaxRange(refreshRange),
                                                         refreshEnd.location - NSMaxRange(refreshRange))]
                : @"";
            Say([refreshBody containsString:@"v.netUsage ="],
                @"活动监视器每拍继续更新网络流量账本快照");
        }
        Say([allSrc containsString:@"- (void)setAllWidgetsHidden:(BOOL)hidden"]
            && [allSrc containsString:@"_monitorHidden = hidden;"]
            && [allSrc containsString:@"_creditsHidden = hidden;"]
            && [allSrc containsString:@"_payHidden = hidden;"]
            && [allSrc containsString:@"_usageHidden = hidden;"],
            @"一键显隐一次性改各块状态（不是连着调多个单块 setter 留中间态）");
        // 布局锁定要覆盖每一块：Token 计数卡不在 _payWindows 里，得单独一遍。
        // 写错的后果：锁定开关对那块卡无效，App 带着锁启动后它就再也拖不动。
        {
            NSRange lockRange = [allSrc rangeOfString:@"- (void)applyLayoutLockToViews"];
            NSRange bodyEnd = [allSrc rangeOfString:@"\n}\n" options:0 range:NSMakeRange(NSMaxRange(lockRange), 4000)];
            NSString *lockBody = (lockRange.location != NSNotFound && bodyEnd.location != NSNotFound)
                ? [allSrc substringWithRange:NSMakeRange(NSMaxRange(lockRange), bodyEnd.location - NSMaxRange(lockRange))]
                : @"";
            Say([lockBody containsString:@"[self applyUsageLock]"],
                @"布局锁定要覆盖 Token 计数卡（applyLayoutLockToViews 里得单独调 applyUsageLock）");
        }

        printf("\n屏幕配置变化：各块都不能漏（漏一次就会拿几天前的旧档，看起来每天跑位）\n");
        {
            NSRange carryRange = [allSrc rangeOfString:@"- (void)carryPlacesFromScreenSignature:"];
            NSRange carryEnd = carryRange.location == NSNotFound ? NSMakeRange(NSNotFound, 0)
                : [allSrc rangeOfString:@"\n}\n" options:0
                                  range:NSMakeRange(NSMaxRange(carryRange), 4000)];
            NSString *carryBody = carryEnd.location == NSNotFound ? @""
                : [allSrc substringWithRange:NSMakeRange(NSMaxRange(carryRange),
                                                          carryEnd.location - NSMaxRange(carryRange))];
            Say([carryBody containsString:@"[_creditsPlaces placeForKey:oldKey]"]
                && [carryBody containsString:@"[_creditsPlaces setPlace:p forKey:newKey]"],
                @"分辨率变化把签到档从旧键搬到新键（不能回退到同屏最近一条）");

            NSRange reassertRange = [allSrc rangeOfString:@"- (void)reassertAllFrames"];
            NSRange reassertEnd = reassertRange.location == NSNotFound ? NSMakeRange(NSNotFound, 0)
                : [allSrc rangeOfString:@"\n}\n" options:0
                                  range:NSMakeRange(NSMaxRange(reassertRange), 1000)];
            NSString *reassertBody = reassertEnd.location == NSNotFound ? @""
                : [allSrc substringWithRange:NSMakeRange(NSMaxRange(reassertRange),
                                                          reassertEnd.location - NSMaxRange(reassertRange))];
            Say([reassertBody containsString:@"[self applyMonitorFrames]"]
                && [reassertBody containsString:@"[self applyPayFrames]"],
                @"屏幕参数抖动的重申覆盖各块窗口（系统迟到迁移会被压回去）");

            NSRange changeRange = [allSrc rangeOfString:@"- (void)screenDidChange:"];
            NSRange changeEnd = changeRange.location == NSNotFound ? NSMakeRange(NSNotFound, 0)
                : [allSrc rangeOfString:@"\n}\n" options:0
                                  range:NSMakeRange(NSMaxRange(changeRange), 4000)];
            NSString *changeBody = changeEnd.location == NSNotFound ? @""
                : [allSrc substringWithRange:NSMakeRange(NSMaxRange(changeRange),
                                                        changeEnd.location - NSMaxRange(changeRange))];
            Say([changeBody containsString:@"[self rebuildMonitorWindows]"]
                && [changeBody containsString:@"[self rebuildPayWindows]"],
                @"屏幕配置真变了时各块窗口跟着重建（多屏增减不会留在旧屏）");
        }
        Say([allSrc containsString:@"DeskAddAction(menu, @\"全部隐藏\""] && [allSrc containsString:@"DeskAddAction(menu, @\"全部显示\""]
            && [allSrc containsString:@"hideAllWidgets:"] && [allSrc containsString:@"showAllWidgets:"],
            @"全局组两个动作各有菜单项，并绑到各自 selector");

        printf("\n启动时序：配置必须在 saveConfig 之前读进来\n");
        {
            NSRange loadAt = [allSrc rangeOfString:@"_monitorTotals = DeskTotalConfigFromString("];
            NSRange saveAt = [allSrc rangeOfString:@"- (void)saveConfig {"];
            Say(loadAt.location != NSNotFound && saveAt.location != NSNotFound,
                @"源码里找得到配置读取点与存档点");
            // 读配置那一行必须排在第一次 saveConfig 定义之前…太松，改用：
            // 读配置必须排在「迁移分支里的 saveConfig 调用」之前。
            NSRange migSave = [allSrc rangeOfString:@"[self saveConfig];"];
            Say(migSave.location != NSNotFound && loadAt.location != NSNotFound
                && loadAt.location < migSave.location,
                @"读配置早于迁移分支里的 saveConfig（否则会写出全 0 阈值）");
            Say([allSrc containsString:@"存档先读，再做迁移"],
                @"main.m 里写明了这条顺序约束的来由");
            // 解析修好了还不够：存档文件里得把坏值换掉，不然下次启动又读一次。
            Say([allSrc containsString:@"临界阈值存档已修正"]
                && [allSrc containsString:@"DeskTotalConfigString(_monitorTotals)"],
                @"启动时把修好的阈值回写存档（坏值不留在文件里）");
            NSRange payLoad = [allSrc rangeOfString:@"_paySchedule = DeskPayDefaultSchedule();"];
            Say(payLoad.location != NSNotFound && payLoad.location < migSave.location,
                @"金钱计数器作息必须在第一次 saveConfig 之前读入（避免迁移覆盖存档）");
        }

        printf("\n金钱计数器作息：主程序接线源码闸\n");
        Say([allSrc containsString:@"- (void)setPaySchedule:(id)sender"],
            @"存在独立的设置作息入口");
        Say([allSrc containsString:@"设置工作日作息…"] && [allSrc containsString:@"setPaySchedule:"],
            @"金钱计数器菜单有明确的设置作息项");
        Say([allSrc containsString:@"DeskPayScheduleFromInputs("]
            && [allSrc containsString:@"DeskPayScheduleString(_paySchedule)"],
            @"弹窗保存走严格解析，存档走统一编码");
        Say([allSrc rangeOfString:@"DeskPayComputeWithHolidays("].location == NSNotFound
            && [allSrc containsString:@"DeskPayComputeWithSchedule("],
            @"主程序所有金钱计数器计算都吃当前作息");
        Say([allSrc containsString:@"hv.schedule = s.schedule;"],
            @"悬停明细使用快照里的实际作息");
        Say([allSrc containsString:@"hv.isBreakWindow = s.isBreakWindow;"],
            @"悬停明细的假日冻结态也来自同一快照");
        Say([allSrc containsString:@"s.isBreakWindow"]
            && [allSrc rangeOfString:@"39600"].location == NSNotFound,
            @"假日午休调度不再写死 11:00–11:30");
        NSString *payViewSrc = [NSString stringWithContentsOfFile:
                                [root stringByAppendingPathComponent:@"pay_view.m"]
                                                          encoding:NSUTF8StringEncoding error:nil];
        Say([payViewSrc containsString:@"_snapshot.isBreakWindow"]
            && [payViewSrc rangeOfString:@"39600"].location == NSNotFound,
            @"卡片假日午休冻结色也跟随配置作息");
        Say([allSrc containsString:@"DeskPayAddScheduleRow(accessory, @\"上班时间\", 10,"]
            && [allSrc containsString:@"DeskPayAddScheduleRow(accessory, @\"午休开始\", 20,"]
            && [allSrc containsString:@"DeskPayAddScheduleRow(accessory, @\"午休结束\", 30,"]
            && [allSrc containsString:@"DeskPayAddScheduleRow(accessory, @\"下班时间\", 40,"]
            && [allSrc containsString:@"button.tag = fieldTag + (plus ? 2 : 1);"]
            && [allSrc containsString:@"NSInteger fieldTag = button.tag - (button.tag % 10);"]
            && [allSrc containsString:@"NSInteger delta = button.tag % 10 == 2 ? 15 * 60 : -15 * 60;"]
            && [allSrc containsString:@"DeskPayTimeText(MIN(MAX(current + delta, 0), 23 * 3600 + 59 * 60))"]
            && [allSrc containsString:@"(view.tag >= 20 && view.tag <= 22)"]
            && [allSrc containsString:@"(view.tag >= 30 && view.tag <= 32)"],
            @"作息弹窗字段、减号、加号标签互不冲突，步进方向与午休禁用范围正确");

        printf("\n外观：源码闸（只剩无边玻璃一档，菜单/存档/切换处理器都该没了）\n");
        Say(![allSrc containsString:@"外观（四块组件统一）"] && ![allSrc containsString:@"chooseStyle"],
            @"外观子菜单与切换处理器已移除");
        Say(![allSrc containsString:@"GlobalStyle"],
            @"外观不再存档（GlobalStyle 及老四份 Style 键都不再读写）");
        Say(![allSrc containsString:@"chooseMonitorStyle"]
            && ![allSrc containsString:@"chooseCreditsStyle"]
            && ![allSrc containsString:@"choosePayStyle"],
            @"单块组件的外观切换处理器已移除");
        Say([allSrc containsString:@"_hideAllItem.enabled = !allHidden;"]
            && [allSrc containsString:@"_showAllItem.enabled = !allShown;"],
            @"全隐/全显时对应项置灰，单块切换后 syncMenu 自动改回来");
        Say([allSrc containsString:@"applyAllWidgetVisibility"]
            && [allSrc containsString:@"[self applyMonitorVisibility];"]
            && [allSrc containsString:@"[self applyCreditsVisibility];"]
            && [allSrc containsString:@"[self applyPayVisibility];"],
            @"一键显隐走唯一出口，四块窗口各自落显示状态");

        printf("\n%d 项通过，%d 项失败\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
