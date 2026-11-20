// 金钱计数器四边留白实测：把真实 drawRect 画进位图，量"墨"离卡边多少 pt。
// 办法：同一视图画多遍，用 KVC 清空文案 ivar 得到"无字底图"，再每次只放回一条文案，
// 与底图逐像素相减 = 该条文案的精确墨迹盒。drawRect 里写死的三个标签（今日已赚 /
// 本月工作日 / 今年工作日）清不掉，单独按同样的字体与矩形量一次 alpha 盒补进来。
// 探针里抄来的矩形（三个标签 + 药丸 + 瓷砖）都拿真实墨迹反查漂移，抄错就报错不出数。
// 渲染走 preview_pay 同一条路：NSImage flipped:YES + drawingHandler。
// 别手搓 CGContext 翻转：flipped 参数说的是"上下文自己是不是已经翻过"，
// 猜错就会得到字形镜像或整体上下颠倒的位图，墨迹盒跟着偏十几个 pt。
// 用法：probe_pay_insets [输出目录] [用户截图.png]
#import <AppKit/AppKit.h>
#import <math.h>
#import "pay_view.h"
#import "payclock.h"
#import "desk_art.h"
#import "backdrop.h"

static const NSInteger kScale = 4;

typedef struct { double x0, y0, x1, y1; BOOL any; } Box;

static Box BoxUnion(Box a, Box b) {
    if (!a.any) return b;
    if (!b.any) return a;
    Box r = { fmin(a.x0, b.x0), fmin(a.y0, b.y0), fmax(a.x1, b.x1), fmax(a.y1, b.y1), YES };
    return r;
}

static void BoxAdd(Box *b, double x, double y) {
    if (!b->any) { *b = (Box){ x, y, x, y, YES }; return; }
    b->x0 = fmin(b->x0, x); b->y0 = fmin(b->y0, y);
    b->x1 = fmax(b->x1, x); b->y1 = fmax(b->y1, y);
}

static BOOL BoxContains(Box outer, Box inner, double pad) {
    return inner.any && inner.x0 >= outer.x0 - pad && inner.x1 <= outer.x1 + pad
        && inner.y0 >= outer.y0 - pad && inner.y1 <= outer.y1 + pad;
}

static unsigned char *Px(NSBitmapImageRep *r, NSInteger x, NSInteger y) {
    return r.bitmapData + y * r.bytesPerRow + x * r.samplesPerPixel;
}

static NSBitmapImageRep *Render(NSView *v, NSImage *behind) {
    NSSize s = v.bounds.size;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(s.width * kScale, s.height * kScale)
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:kScale];
        [t concat];
        if (behind) {
            [behind drawInRect:NSMakeRect(0, 0, s.width, s.height)
                      fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        }
        [v drawRect:v.bounds];
        return YES;
    }];
    return [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
}

// 与 pay_view.m 的 PayDrawText 同参：左对齐、尾截断；阴影随外观档（Bare/HUD 才有）
static Box TextInk(NSString *text, NSRect rect, NSFont *font, NSTextAlignment align, BOOL shadow) {
    double pad = 6.0;
    NSSize s = NSMakeSize(NSWidth(rect) + pad * 2, NSHeight(rect) + pad * 2);
    NSImage *img = [NSImage imageWithSize:NSMakeSize(s.width * kScale, s.height * kScale)
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:kScale];
        [t translateXBy:pad yBy:pad];
        [t concat];
        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        ps.alignment = align;
        ps.lineBreakMode = NSLineBreakByTruncatingTail;
        NSMutableDictionary *a = [@{ NSFontAttributeName: font,
                                     NSForegroundColorAttributeName: [NSColor whiteColor],
                                     NSParagraphStyleAttributeName: ps } mutableCopy];
        if (shadow) {
            NSShadow *sh = [NSShadow new];
            sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.90];
            sh.shadowBlurRadius = 2.0;
            sh.shadowOffset = CGSizeMake(0, -1.0);
            a[NSShadowAttributeName] = sh;
        }
        [text drawInRect:NSMakeRect(0, 0, NSWidth(rect), NSHeight(rect)) withAttributes:a];
        return YES;
    }];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    Box out = { 0, 0, 0, 0, NO };
    for (NSInteger y = 0; y < rep.pixelsHigh; y++) {
        for (NSInteger x = 0; x < rep.pixelsWide; x++) {
            unsigned char *p = Px(rep, x, y);
            if (p[3] < 24) continue;
            BoxAdd(&out, NSMinX(rect) - pad + x / (double)kScale,
                   NSMinY(rect) - pad + y / (double)kScale);
        }
    }
    if (out.any) { out.x1 += 1.0 / kScale; out.y1 += 1.0 / kScale; }
    return out;
}

static Box DiffInk(NSBitmapImageRep *a, NSBitmapImageRep *b) {
    Box box = { 0, 0, 0, 0, NO };
    for (NSInteger y = 0; y < a.pixelsHigh; y++) {
        for (NSInteger x = 0; x < a.pixelsWide; x++) {
            unsigned char *qa = Px(a, x, y), *qb = Px(b, x, y);
            int d = 0;
            for (int c = 0; c < 3; c++) d = MAX(d, abs((int)qa[c] - (int)qb[c]));
            if (d <= 2) continue;
            BoxAdd(&box, x / (double)kScale, y / (double)kScale);
        }
    }
    if (box.any) { box.x1 += 1.0 / kScale; box.y1 += 1.0 / kScale; }
    return box;
}

static double Luma(unsigned char *p) {
    double f[3], lin[3];
    for (int i = 0; i < 3; i++) {
        f[i] = p[i] / 255.0;
        lin[i] = f[i] <= 0.03928 ? f[i] / 12.92 : pow((f[i] + 0.055) / 1.055, 2.4);
    }
    return 0.2126 * lin[0] + 0.7152 * lin[1] + 0.0722 * lin[2];
}

static Box BrightInk(NSBitmapImageRep *rep, double cut, double radius) {
    Box box = { 0, 0, 0, 0, NO };
    double w = rep.pixelsWide / (double)kScale, h = rep.pixelsHigh / (double)kScale;
    for (NSInteger y = 0; y < rep.pixelsHigh; y++) {
        for (NSInteger x = 0; x < rep.pixelsWide; x++) {
            double px = (x + 0.5) / kScale, py = (y + 0.5) / kScale;
            // 只量圆角矩形内部：圆角外是裸壁纸，亮壁纸会被当成墨迹
            double cx = fmin(fmax(px, radius), w - radius);
            double cy = fmin(fmax(py, radius), h - radius);
            if (hypot(px - cx, py - cy) > radius - 0.5) continue;
            if (Luma(Px(rep, x, y)) < cut) continue;
            BoxAdd(&box, px, py);
        }
    }
    if (box.any) { box.x1 += 1.0 / kScale; box.y1 += 1.0 / kScale; }
    return box;
}

static void PrintBox(const char *name, Box b) {
    if (!b.any) { printf("  %-16s （空）\n", name); return; }
    printf("  %-16s x %6.2f .. %6.2f   y %6.2f .. %6.2f\n", name, b.x0, b.x1, b.y0, b.y1);
}

static void PrintMargins(const char *name, Box b, NSSize card) {
    printf("  %s 四边留白：上 %.2f  左 %.2f  右 %.2f  下 %.2f\n", name,
           b.y0, b.x0, card.width - b.x1, card.height - b.y1);
}

// 四角准星：inset 6、臂长 13、线宽 1.2。墨迹压到臂上就是"顶边"的硬证据
static BOOL BoxHitsReticle(Box b, NSSize card, double inset, double len, double pad) {
    if (!b.any) return NO;
    double xs[2] = { inset, card.width - inset }, ys[2] = { inset, card.height - inset };
    for (int i = 0; i < 2; i++) {
        for (int j = 0; j < 2; j++) {
            double dx = xs[i], dy = ys[j];
            double sx = (i == 0) ? 1 : -1, sy = (j == 0) ? 1 : -1;
            double hx0 = fmin(dx, dx + sx * len) - pad, hx1 = fmax(dx, dx + sx * len) + pad;
            double vy0 = fmin(dy, dy + sy * len) - pad, vy1 = fmax(dy, dy + sy * len) + pad;
            BOOL onH = b.y0 <= dy + pad && b.y1 >= dy - pad && b.x0 <= hx1 && b.x1 >= hx0;
            BOOL onV = b.x0 <= dx + pad && b.x1 >= dx - pad && b.y0 <= vy1 && b.y1 >= vy0;
            if (onH || onV) return YES;
        }
    }
    return NO;
}

static void WritePNG(NSBitmapImageRep *rep, NSString *path) {
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// 用户截图反查：金色墨迹（DeskGold 255,209,107）在截图里的包围盒，
// 和离屏渲染的金色盒对照就能反推截图缩放，确认他看的是不是这一版。
static void InspectShot(NSString *path, Box goldPt) {
    NSData *d = [NSData dataWithContentsOfFile:path];
    NSBitmapImageRep *rep = d ? [[NSBitmapImageRep alloc] initWithData:d] : nil;
    if (!rep) { printf("\n读不到截图：%s\n", path.UTF8String); return; }
    rep = [[NSBitmapImageRep alloc] initWithData:[rep representationUsingType:NSBitmapImageFileTypePNG
                                                                    properties:@{}]];
    Box gold = { 0, 0, 0, 0, NO };
    for (NSInteger y = 0; y < rep.pixelsHigh; y++) {
        for (NSInteger x = 0; x < rep.pixelsWide; x++) {
            unsigned char *p = Px(rep, x, y);
            int r = p[0], g = p[1], bl = p[2];
            if (r > 205 && g > 150 && g < 235 && bl < 165 && r - g > 25 && g - bl > 45) {
                BoxAdd(&gold, x, y);
            }
        }
    }
    printf("\n用户截图 %ld×%ld\n", (long)rep.pixelsWide, (long)rep.pixelsHigh);
    if (!gold.any) { printf("  没找到金色墨迹\n"); return; }
    printf("  金色像素盒 x %.0f .. %.0f  y %.0f .. %.0f\n", gold.x0, gold.x1, gold.y0, gold.y1);
    // 截图里还有别的卡片的金字，按行分带才能挑出金钱卡自己的两块
    NSInteger start = -1;
    double goldBandX0 = 0, goldBandX1 = 0;
    for (NSInteger y = 0; y <= rep.pixelsHigh; y++) {
        BOOL on = NO;
        double x0 = 1e9, x1 = -1e9;
        if (y < rep.pixelsHigh) {
            for (NSInteger x = 0; x < rep.pixelsWide; x++) {
                unsigned char *p = Px(rep, x, y);
                int r = p[0], g = p[1], bl = p[2];
                if (r > 205 && g > 150 && g < 235 && bl < 165 && r - g > 25 && g - bl > 45) {
                    on = YES; x0 = fmin(x0, x); x1 = fmax(x1, x);
                }
            }
        }
        if (on && start < 0) { start = y; goldBandX0 = x0; goldBandX1 = x1; }
        else if (on) { goldBandX0 = fmin(goldBandX0, x0); goldBandX1 = fmax(goldBandX1, x1); }
        if (!on && start >= 0) {
            printf("    金色带 y %ld .. %ld  x %.0f .. %.0f\n",
                   (long)start, (long)y, goldBandX0, goldBandX1);
            start = -1;
        }
    }
    if (goldPt.any) {
        double sx = (gold.x1 - gold.x0) / (goldPt.x1 - goldPt.x0);
        printf("  按整体金色盒反推 x 缩放 %.3f（仅供参考，带里可能混了别的卡片）\n", sx);
    }
}

static Box Measure(DeskPaySnapshot snap, DeskStyle style, NSRect standIn, BOOL verbose,
                   NSInteger *hitsOut, Box *goldOut, NSBitmapImageRep **fullOut) {
        NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
        DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
        v.style = style;
        [v setStandInScreenRect:standIn];
        [v updateSnapshot:snap];
        BOOL shadow = (style == DeskStyleBare || style == DeskStyleHUD);

        NSArray<NSString *> *keys = @[@"dateText", @"primaryText", @"yearText", @"monthText",
                                      @"todayText", @"todayPctText", @"workedText",
                                      @"remainingText", @"monthWorkdayText", @"yearWorkdayText"];
        NSMutableDictionary *saved = [NSMutableDictionary new];
        for (NSString *k in keys) {
            saved[k] = [v valueForKey:k] ?: @"";
            [v setValue:@"" forKey:k];
        }
        NSBitmapImageRep *blank = Render(v, nil);

        if (verbose) printf("卡面 %.0f×%.0f  相位 %s\n", card.width, card.height,
                            DeskPayPhaseText(snap).UTF8String);
        Box content = { 0, 0, 0, 0, NO };
        Box gold = { 0, 0, 0, 0, NO };
        NSInteger hits = 0;
        NSMutableDictionary *boxes = [NSMutableDictionary new];
        for (NSString *k in keys) {
            [v setValue:saved[k] forKey:k];
            Box b = DiffInk(Render(v, nil), blank);
            [v setValue:@"" forKey:k];
            if (verbose) PrintBox(k.UTF8String, b);
            boxes[k] = [NSValue valueWithBytes:&b objCType:@encode(Box)];
            content = BoxUnion(content, b);
            if ([k isEqualToString:@"primaryText"] || [k isEqualToString:@"todayText"]) {
                gold = BoxUnion(gold, b);
            }
            if (BoxHitsReticle(b, card, 6.0, 13.0, 1.2)) {
                if (verbose) printf("      ✗ %s 压在四角准星上\n", k.UTF8String);
                hits++;
            }
        }
        for (NSString *k in keys) [v setValue:saved[k] forKey:k];
        NSBitmapImageRep *full = Render(v, nil);

        Box lab1 = TextInk(@"今日已赚", NSMakeRect(22.0, 73.0, 46.0, 12.0),
                           [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium],
                           NSTextAlignmentLeft, shadow);
        Box lab2 = TextInk(@"本月工作日", NSMakeRect(14.0, 122.0, 52.0, 10.0),
                           [NSFont systemFontOfSize:8.0 weight:NSFontWeightMedium],
                           NSTextAlignmentLeft, shadow);
        Box lab3 = TextInk(@"今年工作日", NSMakeRect(14.0, 133.0, 52.0, 10.0),
                           [NSFont systemFontOfSize:8.0 weight:NSFontWeightMedium],
                           NSTextAlignmentLeft, shadow);
        if (verbose) {
            PrintBox("今日已赚(写死)", lab1);
            PrintBox("本月工作日(写死)", lab2);
            PrintBox("今年工作日(写死)", lab3);
        }
        Box wd1 = {0}, wd2 = {0}, todayRow = {0}, worked = {0};
        [boxes[@"monthWorkdayText"] getValue:&wd1];
        [boxes[@"yearWorkdayText"] getValue:&wd2];
        [boxes[@"todayText"] getValue:&todayRow];
        [boxes[@"workedText"] getValue:&worked];
        if (verbose && (fabs(lab2.y0 - wd1.y0) > 2.0 || fabs(lab3.y0 - wd2.y0) > 2.0
                        || fabs(lab1.y0 - todayRow.y0) > 6.0)) {
            printf("  ✗ 探针里写死的标签矩形已与实现漂移，先同步再信这些数字\n");
            hits++;
        }
        content = BoxUnion(BoxUnion(BoxUnion(content, lab1), lab2), lab3);
        if (BoxHitsReticle(lab2, card, 6.0, 13.0, 1.2)) hits++;
        if (BoxHitsReticle(lab3, card, 6.0, 13.0, 1.2)) hits++;

        NSFont *pillFont = [NSFont monospacedDigitSystemFontOfSize:7.5 weight:NSFontWeightSemibold];
        NSString *phase = DeskPayPhaseText(snap);
        double tw = [phase sizeWithAttributes:@{ NSFontAttributeName: pillFont }].width;
        double pw = fmax(34.0, ceil(tw + 14.0));
        double pillRight = card.width - 14.0;
        Box pill = { pillRight - pw, 10.0, pillRight, 23.0, YES };
        Box tile = { 12.0, 66.0, card.width - 12.0, 117.0, YES };
        if (verbose) { PrintBox("状态药丸", pill); PrintBox("今日瓷砖", tile); }
        Box pillLabel = TextInk(phase, NSMakeRect(pill.x0 + 7.0, pill.y0 + 2.0, pw - 14.0, 10.0),
                                pillFont, NSTextAlignmentCenter, shadow);
        BOOL tileOK = BoxContains(tile, todayRow, 0) && BoxContains(tile, worked, 0);
        BOOL pillOK = BoxContains(pill, pillLabel, 0);
        if (verbose && (!tileOK || !pillOK)) {
            printf("  ✗ 探针里写死的药丸/瓷砖矩形已与实现漂移（瓷砖 %d 药丸 %d）\n", tileOK, pillOK);
            hits++;
        }
        if (BoxHitsReticle(pill, card, 6.0, 13.0, 1.2)) hits++;
        content = BoxUnion(BoxUnion(content, pill), tile);

        *hitsOut = hits;
        if (goldOut) *goldOut = gold;
        if (fullOut) *fullOut = full;
        return content;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSApplicationLoad();
        NSString *out = argc > 1 ? @(argv[1]) : nil;
        if (out) [[NSFileManager defaultManager] createDirectoryAtPath:out
                                          withIntermediateDirectories:YES attributes:nil error:NULL];

        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone localTimeZone];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";

        NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
        NSScreen *sc = [NSScreen mainScreen];
        NSRect vf = sc.visibleFrame;
        NSRect standIn = NSMakeRect(vf.origin.x + 150, vf.origin.y + 60, card.width, card.height);

        NSDate *now = [df dateFromString:@"2026-11-20 10:06:59"] ?: [NSDate date];
        DeskPaySnapshot snap = DeskPayCompute(now, kDeskPayMonthlySalary, nil);
        NSInteger hits = 0;
        Box gold = { 0, 0, 0, 0, NO };
        NSBitmapImageRep *full = nil;
        Box content = Measure(snap, DeskStylePlate, standIn, YES, &hits, &gold, &full);
        PrintBox("内容并集", content);
        PrintMargins("卡面", content, card);
        printf("  压准星的元素数：%ld\n", (long)hits);

        // 发丝线以前用 NSRectFill（Copy 合成），0.10 的 alpha 被直接写进底板、
        // 在卡上凿出一条透明缝。现在应当是不透明的叠色：alpha 与相邻行一致。
        printf("  发丝线取样（x=140pt）：");
        for (double yy = 117.0; yy <= 121.0; yy += 1.0) {
            unsigned char *p = Px(full, (NSInteger)(140 * kScale), (NSInteger)(yy * kScale));
            printf(" y%.0f(%d,%d,%d,a%d)", yy, p[0], p[1], p[2], p[3]);
        }
        printf("\n");

        // 非工作日的两行文案更长（「非工作日 · 全年共 261 个工作日」），药丸宽度也随相位变，
        // 所以五相位 × 四外观全量过一遍，别只验工作中那一档。
        NSArray<NSString *> *times = @[@"2026-11-20 07:20:00", @"2026-11-20 10:06:59",
                                       @"2026-11-20 11:15:00", @"2026-11-20 18:10:00",
                                       @"2026-11-21 12:00:00"];
        DeskStyle styles[] = { DeskStylePlate, DeskStyleFeather, DeskStyleBare, DeskStyleHUD };
        const char *styleNames[] = { "plate", "feather", "bare", "hud" };
        printf("\n五相位 × 四外观（Bare/HUD 的写死标签含 2pt 紧影，数字偏保守）\n");
        NSInteger bad = 0;
        for (NSString *t in times) {
            DeskPaySnapshot s = DeskPayCompute([df dateFromString:t], kDeskPayMonthlySalary, nil);
            for (int k = 0; k < 4; k++) {
                NSInteger h2 = 0;
                Box c = Measure(s, styles[k], standIn, NO, &h2, NULL, NULL);
                double top = c.y0, left = c.x0, right = card.width - c.x1, bottom = card.height - c.y1;
                BOOL ok = h2 == 0 && top >= 6.0 && left >= 6.0 && right >= 6.0 && bottom >= 6.0;
                printf("  %-6s %-8s 上%5.2f 左%5.2f 右%5.2f 下%5.2f  压线 %ld  %s\n",
                       DeskPayPhaseText(s).UTF8String, styleNames[k], top, left, right, bottom,
                       (long)h2, ok ? "ok" : "✗");
                if (!ok) bad++;
            }
        }
        printf("  不合格组合：%ld / %lu\n", (long)bad, (unsigned long)(times.count * 4));

        NSSize hs = kDeskPayHoverSize;
        DeskPayHoverView *hv = [[DeskPayHoverView alloc] initWithFrame:NSMakeRect(0, 0, hs.width, hs.height)];
        hv.monthlySalary = kDeskPayMonthlySalary;
        hv.dailyPay = snap.dailyPay;
        hv.hourlyPay = snap.hourlyPay;
        hv.perSecond = snap.perSecond;
        hv.phase = snap.phase;
        NSImage *behind = [[DeskBackdrop shared]
            imageForRect:NSMakeRect(standIn.origin.x + card.width + 16, standIn.origin.y, hs.width, hs.height)
                    dark:NO];
        NSBitmapImageRep *hrep = Render(hv, behind);
        double bgMax = 0;
        for (NSInteger y = 2 * kScale; y < 20 * kScale; y++) {
            for (NSInteger x = 160 * kScale; x < 250 * kScale; x++) {
                bgMax = fmax(bgMax, Luma(Px(hrep, x, y)));
            }
        }
        double cut = fmax(0.12, bgMax + 0.06);
        Box hink = BrightInk(hrep, cut, 11.0);
        printf("\n悬停气泡 %.0f×%.0f  底板最亮 luma %.4f  墨迹阈值 %.4f\n",
               hs.width, hs.height, bgMax, cut);
        PrintBox("亮墨迹", hink);
        PrintMargins("气泡", hink, hs);
        NSFont *footFont = [NSFont systemFontOfSize:8.5 weight:NSFontWeightRegular];
        double footW = [[hv basisLine] sizeWithAttributes:@{ NSFontAttributeName: footFont }].width;
        printf("  口径行宽 %.2f / 可用 %.2f%s\n", footW, hs.width - 20.0,
               footW > hs.width - 20.0 ? "  ✗ 会被截断" : "");

        if (out) {
            WritePNG(full, [out stringByAppendingPathComponent:@"card-4x.png"]);
            WritePNG(hrep, [out stringByAppendingPathComponent:@"hover-4x.png"]);
            printf("\n→ %s\n", out.UTF8String);
        }
        if (argc > 2) InspectShot(@(argv[2]), gold);
        return (hits == 0 && bad == 0) ? 0 : 1;
    }
}