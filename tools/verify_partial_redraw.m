// 局部重绘像素守恒校验（活动监视器）。
// 告警呼吸期间只重画"真正变了的那几榜"，不刷整张卡 —— 省下来的能耗建立在一条硬约束上：
//   旧帧 + 脏区域重绘  ==  同一相位下的整卡重绘
// 脏区域算小了 → 区域外有像素变了却没重画 → 扩散环拖尾、光晕被裁掉；
// 早退判宽了 → 区域里漏画 → 整块内容消失。两种错断言都看不出来，只能逐像素比。
// 走的是真路径：invalidatePendingRedraw 记下的区域清单就是 drawRect 早退用的那一份。
//
// 渲染走裸位图上下文（不绕 TIFF，位级精确）。它不像视图那样是 flipped 的，所以字形会上下镜像 ——
// 但两条渲染路径用的是同一套变换，比的是"同一坐标系下像素是否一致"，结论不受影响。
// 要看真实观感用 tools/preview_monitor（带真壁纸、字形正确）。
// 用法：verify_partial_redraw
#import <AppKit/AppKit.h>
#import "monitor_view.h"
#import "procs.h"

static int gPass = 0, gFail = 0;

static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (ok) { gPass++; printf("  ok   %s\n", msg.UTF8String); }
    else { gFail++; printf("  FAIL %s\n", msg.UTF8String); }
}

static NSBitmapImageRep *NewRep(NSSize size) {
    return [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
                                                   pixelsWide:(NSInteger)size.width
                                                   pixelsHigh:(NSInteger)size.height
                                                bitsPerSample:8
                                              samplesPerPixel:4
                                                     hasAlpha:YES
                                                     isPlanar:NO
                                               colorSpaceName:NSCalibratedRGBColorSpace
                                                  bytesPerRow:0
                                                 bitsPerPixel:0];
}

// 视图是 flipped 的（y 往下走），位图上下文默认 y 往上走 —— 先把坐标系翻过来再画。
static void EnterViewSpace(NSGraphicsContext *ctx, NSSize size) {
    CGContextTranslateCTM(ctx.CGContext, 0, size.height);
    CGContextScaleCTM(ctx.CGContext, 1.0, -1.0);
}

// 整卡参考帧：先整卡标脏（shouldDrawRect: 一律放行），再全量画一遍。
static NSBitmapImageRep *RenderFull(DeskMonitorView *v) {
    [v setNeedsDisplay:YES];
    NSBitmapImageRep *rep = NewRep(v.bounds.size);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext setCurrentContext:ctx];
    EnterViewSpace(ctx, v.bounds.size);
    [v drawRect:v.bounds];
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

// AppKit 局部重绘的语义：上一帧的像素原样留着，脏区域先清干净，
// 再以脏区域为 clip 调 drawRect（drawRect 收到的是脏区域的包围盒）。
static NSBitmapImageRep *RenderPartial(DeskMonitorView *v, NSBitmapImageRep *prev,
                                       NSArray<NSValue *> *regions) {
    NSBitmapImageRep *rep = NewRep(v.bounds.size);
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [NSGraphicsContext setCurrentContext:ctx];
    CGContextRef cg = ctx.CGContext;
    CGContextDrawImage(cg, CGRectMake(0, 0, rep.pixelsWide, rep.pixelsHigh), [prev CGImage]);
    if (regions.count == 0) {   // 没有标脏 → AppKit 根本不会叫 drawRect，画面原样不动
        [NSGraphicsContext restoreGraphicsState];
        return rep;
    }
    EnterViewSpace(ctx, v.bounds.size);
    NSRect bbox = NSZeroRect;
    CGContextSaveGState(cg);
    // 多次 CGContextClipToRect 是取交集，两块不相干的区域会剪成空 —— 要并集得先攒进路径再剪一次。
    for (NSValue *rv in regions) {
        NSRect r = rv.rectValue;
        CGContextAddRect(cg, NSRectToCGRect(r));
        bbox = NSIsEmptyRect(bbox) ? r : NSUnionRect(bbox, r);
    }
    if (regions.count) CGContextClip(cg);
    for (NSValue *rv in regions) CGContextClearRect(cg, NSRectToCGRect(rv.rectValue));
    [v drawRect:bbox];
    CGContextRestoreGState(cg);
    [NSGraphicsContext restoreGraphicsState];
    return rep;
}

// 不同的像素数；firstBad 记第一处（位图行 0 = 视图顶部，和翻转后的视图坐标同向）。
static NSInteger DiffPixels(NSBitmapImageRep *a, NSBitmapImageRep *b, NSPoint *firstBad) {
    if (a.pixelsWide != b.pixelsWide || a.pixelsHigh != b.pixelsHigh) return -1;
    NSInteger w = a.pixelsWide, h = a.pixelsHigh;
    const uint8_t *pa = a.bitmapData, *pb = b.bitmapData;
    NSInteger ar = a.bytesPerRow, br = b.bytesPerRow, bad = 0;
    for (NSInteger y = 0; y < h; y++) {
        const uint8_t *ra = pa + y * ar, *rb = pb + y * br;
        for (NSInteger x = 0; x < w; x++) {
            if (memcmp(ra + x * 4, rb + x * 4, 4) != 0) {
                if (bad == 0 && firstBad) *firstBad = NSMakePoint(x, y);
                bad++;
            }
        }
    }
    return bad;
}

// 脏区域总面积占整卡的比例（按区域累加，不按包围盒算 —— 包围盒会把两块不相干的区域连成整卡）。
static double RegionsAreaRatio(DeskMonitorView *v, NSArray<NSValue *> *regions) {
    NSRect b = v.bounds;
    double area = 0;
    for (NSValue *rv in regions) area += NSWidth(rv.rectValue) * NSHeight(rv.rectValue);
    return area / (NSWidth(b) * NSHeight(b));
}

static DeskMonitorView *MakeView(BOOL compact, BOOL vertical, BOOL gpu, double cpuPct, BOOL diskHot) {
    DeskMonitorView *v = [[DeskMonitorView alloc] initWithRows:@[]];
    v.vertical = vertical;
    v.compact = compact;
    v.showGPU = gpu;
    v.totalCPU = cpuPct;
    v.totalMemUsed = 10e9;
    v.totalMemPhys = 24e9;
    v.totalEnergy = 10;
    v.totalNetRecv = 1e6;
    v.totalNetSend = 5e5;
    v.totalGPU = 20;
    v.diskTotalBytes = 512e9;
    v.diskUsedBytes = diskHot ? 492e9 : 312e9;   // 96% = 红区，312/512 = 正常
    v.diskReadRate = 1.2e6;
    v.diskWriteRate = 0.8e6;
    return v;
}

static NSArray<DeskProc *> *FakeRows(double cpuBase) {
    NSMutableArray<DeskProc *> *rows = [NSMutableArray array];
    for (int i = 0; i < 8; i++) {
        DeskProc *p = [DeskProc new];
        p.pid = 1000 + i;
        p.name = [NSString stringWithFormat:@"proc%d", i];
        p.cpu = cpuBase * (8 - i);
        p.mem = 1e9 * (i + 1);
        p.energy = 1.0 * (8 - i);
        p.gpu = 5.0;
        p.wakeups = 10;
        p.sockets = 1;
        p.netIn = 1e6;
        p.netOut = 1e6;
        p.netInRate = 1000.0 * (i + 1);
        p.netOutRate = 500.0 * (i + 1);
        p.startedAt = 0;
        [rows addObject:p];
    }
    return rows;
}

// 呼吸相位扫一遍：每一步都拿"上一步的整卡帧 + 这一步的脏区域"去比"这一步的整卡帧"。
static void SweepPhases(DeskMonitorView *v, NSString *tag) {
    [v setAlertPhase:0.0];
    NSBitmapImageRep *prev = RenderFull(v);
    double worstRatio = 0.0;
    NSInteger worstDiff = 0;
    NSPoint worstAt = NSZeroPoint;
    double worstPhase = 0.0;
    for (int i = 1; i <= 20; i++) {
        double ph = i / 20.0;
        [v setAlertPhase:ph];
        [v invalidatePendingRedraw];                      // 走真路径：记下区域清单
        NSArray<NSValue *> *regions = [v pendingRedrawRects];
        NSBitmapImageRep *part = RenderPartial(v, prev, regions);
        NSBitmapImageRep *full = RenderFull(v);
        NSPoint bad = NSZeroPoint;
        NSInteger n = DiffPixels(part, full, &bad);
        worstRatio = MAX(worstRatio, RegionsAreaRatio(v, regions));
        if (n != 0 && worstDiff == 0) { worstDiff = n; worstAt = bad; worstPhase = ph; }
        prev = full;
    }
    Say(worstDiff == 0, @"%@：20 个相位局部重绘 == 整卡重绘（最坏差 %ld 像素%@）",
        tag, worstDiff,
        worstDiff ? [NSString stringWithFormat:@"，首处 (%.0f,%.0f) @相位 %.2f",
                     worstAt.x, worstAt.y, worstPhase] : @"");
    Say(worstRatio < 0.60, @"%@：脏区域面积最大占整卡 %.0f%%（确实只刷了一部分）", tag, worstRatio * 100.0);
}

// 进度条缓动：把某一格拨离目标值，逼 tick: 走缓动那条路（updateRows: 平时直接落位，走不到）。
static void SweepBars(DeskMonitorView *v, NSString *tag) {
    [v updateRows:FakeRows(20.0)];
    [v setCellFractionForVerify:0.0 metric:DeskMonitorMetricCPU row:0];
    Say([v needsHighFrameRate], @"%@：条子缓动需要 60fps 档", tag);
    NSBitmapImageRep *prev = RenderFull(v);
    NSInteger worst = 0;
    NSInteger movingFrames = 0;
    NSInteger badFrame = -1;
    NSPoint badAt = NSZeroPoint;
    for (int i = 0; i < 40; i++) {
        [v tick:1.0 / 60.0];                              // tick 内部调 invalidatePendingRedraw
        NSArray<NSValue *> *regions = [v pendingRedrawRects];
        if (regions.count) movingFrames++;
        NSBitmapImageRep *part = RenderPartial(v, prev, regions);
        NSBitmapImageRep *full = RenderFull(v);
        NSPoint at = NSZeroPoint;
        NSInteger n = DiffPixels(part, full, &at);
        if (n != 0 && worst == 0) { badFrame = i; badAt = at; }
        worst = MAX(worst, n);
        prev = full;
    }
    Say(worst == 0, @"%@：条子缓动 40 帧局部重绘 == 整卡重绘（最坏差 %ld 像素%@）", tag, worst,
        worst ? [NSString stringWithFormat:@"，第 %ld 帧首处 (%.0f,%.0f) 区域数 %lu",
                 (long)badFrame, badAt.x, badAt.y,
                 (unsigned long)[v pendingRedrawRects].count] : @"");
    Say(movingFrames >= 10, @"%@：缓动期间 %ld 帧算出了脏区域（条子确实在长）", tag, movingFrames);
    Say(![v needsHighFrameRate], @"%@：缓动收敛后退出 60fps 档", tag);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        (void)argc; (void)argv;
        printf("== 呼吸相位：竖排五卡，CPU 进黄区 ==\n");
        SweepPhases(MakeView(NO, YES, YES, 82.0, NO), @"竖排五卡·CPU黄区");

        printf("\n== 呼吸相位：竖排五卡，CPU 黄区 + 磁盘红区（两块不相干的区域同时呼吸）==\n");
        SweepPhases(MakeView(NO, YES, YES, 82.0, YES), @"竖排五卡·CPU+磁盘");

        printf("\n== 呼吸相位：竖排简略 ==\n");
        SweepPhases(MakeView(YES, YES, NO, 82.0, NO), @"竖排简略·CPU黄区");

        printf("\n== 呼吸相位：横排四卡 ==\n");
        SweepPhases(MakeView(NO, NO, NO, 82.0, NO), @"横排四卡·CPU黄区");

        printf("\n== 进度条缓动：无告警 ==\n");
        SweepBars(MakeView(NO, YES, YES, 30.0, NO), @"竖排五卡·条子缓动");

        printf("\n== 告警解除：灯和描边必须收干净 ==\n");
        {
            DeskMonitorView *v = MakeView(NO, YES, YES, 82.0, NO);
            [v setAlertPhase:0.5];
            NSBitmapImageRep *prev = RenderFull(v);        // 这一帧灯是亮的
            v.totalCPU = 30.0;                             // 告警解除
            [v tick:1.0 / 60.0];                           // tick 置脏
            NSArray<NSValue *> *regions = [v pendingRedrawRects];
            Say(regions.count == 1 && NSEqualRects(regions.firstObject.rectValue, v.bounds),
                @"解除那一拍退回整卡重画（区域 = 整卡 %@）",
                regions.count ? NSStringFromRect(regions.firstObject.rectValue) : @"空");
            NSBitmapImageRep *part = RenderPartial(v, prev, regions);
            NSBitmapImageRep *full = RenderFull(v);
            Say(DiffPixels(part, full, NULL) == 0, @"解除后和整卡重画逐像素一致（灯收干净了）");
        }

        printf("\n== 没有告警：不该凭空标脏 ==\n");
        {
            DeskMonitorView *v = MakeView(NO, YES, YES, 30.0, NO);
            [v tick:1.0 / 60.0];
            Say([v pendingRedrawRects].count == 0, @"无告警且条子不动 → 没有脏区域（桌面保持安静）");
        }

        printf("\n%d 项通过，%d 项失败\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
