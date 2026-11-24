// 公共绘制层实现：只保留跨组件共用的绘制原语。
#import "desk_art.h"
#import <ImageIO/ImageIO.h>
#import <CoreImage/CoreImage.h>

#pragma mark - 配色

static NSColor *VC(int r, int g, int b, double a) {
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

// 绘制期外观上下文：只有 MacGlass 会改取色，其余档位返回原值，老渲染零改动。
static DeskStyle gDrawStyle = DeskStylePlate;
void DeskSetDrawStyle(DeskStyle style) { gDrawStyle = style; }
DeskStyle DeskGetDrawStyle(void) { return gDrawStyle; }
static BOOL MG(void) { return gDrawStyle == DeskStyleMacGlass; }

NSColor *DeskCyan(void)       { return MG() ? VC(159, 216, 245, 1.0) : VC(112, 216, 255, 1.0); }  // 主色；MacGlass 换冰蓝
NSColor *DeskCyanBright(void) { return MG() ? VC(214, 240, 252, 1.0) : VC(178, 238, 255, 1.0); }  // 高亮和选中
NSColor *DeskInk(void)        { return MG() ? VC(8, 15, 34, 1.0) : VC(10, 26, 42, 1.0); }     // 深色底
NSColor *DeskPaper(void)      { return MG() ? VC(243, 247, 253, 1.0) : VC(226, 246, 255, 1.0); }  // 主文字
NSColor *DeskMuted(void)      { return MG() ? VC(228, 238, 250, 1.0) : VC(126, 176, 206, 1.0); }  // 次要文字
NSColor *DeskWarn(void)       { return MG() ? VC(247, 163, 155, 1.0) : VC(255, 138, 122, 1.0); }  // 退回/清空这类破坏性动作
NSColor *DeskGold(void)       { return MG() ? VC(242, 203, 134, 1.0) : VC(255, 209, 107, 1.0); }  // 金额专用（本月/今日已赚）


#pragma mark - 底图

// 底图缺失时也要是个像样的界面：深蓝渐变 + 透视网格，总比一块空白强
static void DrawFallbackArt(NSRect rect) {
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:VC(12, 34, 62, 1.0)
                                                 endingColor:VC(4, 12, 24, 1.0)];
    [g drawInBezierPath:[NSBezierPath bezierPathWithRect:rect] angle:90];
    [VC(112, 216, 255, 0.10) setStroke];
    CGFloat step = 26.0;
    for (CGFloat x = rect.origin.x - rect.size.height; x < NSMaxX(rect) + rect.size.height; x += step) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(x, NSMaxY(rect))];
        [p lineToPoint:NSMakePoint(x + rect.size.height * 0.5, NSMinY(rect))];
        p.lineWidth = 0.5;
        [p stroke];
    }
}

// 扫描线：每 3px 一根 1px 的暗线，是"这是个显示屏"最省事也最像的信号
static void DrawScanlines(NSRect rect, double alpha) {
    [VC(0, 8, 18, alpha) setFill];
    CGFloat y = floor(rect.origin.y);
    while (y < NSMaxY(rect)) {
        NSRectFillUsingOperation(NSMakeRect(rect.origin.x, y, rect.size.width, 1.0),
                                NSCompositingOperationSourceOver);
        y += 3.0;
    }
}

// 四边向内收的暗角，把注意力压到中间的内容上
static void DrawInnerShadow(NSRect rect, CGFloat depth, double alpha) {
    const int steps = 14;
    double per = 1.0 - pow(1.0 - alpha, 1.0 / steps);
    for (int i = 0; i < steps; i++) {
        double t = (double)i / (steps - 1);
        NSRect r = NSInsetRect(rect, -depth * (1.0 - t), -depth * (1.0 - t));
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:14 + depth * (1 - t)
                                                          yRadius:14 + depth * (1 - t)];
        [VC(2, 10, 22, per) setStroke];
        p.lineWidth = depth / steps + 0.5;
        [p stroke];
    }
}

static void DrawSweepBand(NSRect rect, double sweep, double hot) {
    if (sweep < 0) return;
    CGFloat y = NSMinY(rect) + rect.size.height * sweep;
    CGFloat bandH = 42.0;
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[DeskCyan() colorWithAlphaComponent:0]
                                                 endingColor:[DeskCyan() colorWithAlphaComponent:0.16 + 0.10 * hot]];
    [g drawInBezierPath:[NSBezierPath bezierPathWithRect:NSMakeRect(NSMinX(rect), y, rect.size.width, bandH)]
                  angle:90];
    [VC(190, 244, 255, 0.22 + 0.3 * hot) setFill];
    NSRectFillUsingOperation(NSMakeRect(NSMinX(rect), y, rect.size.width, 0.8),
                            NSCompositingOperationSourceOver);
}

// 纵向压暗：抬头透一点，文字区压实，底部最沉。
// 幅度刻意留得比"深色卡片"浅得多 —— 桌面组件的价值就在于它还是桌面，
// 压过头就变成贴在桌面上的另一块屏幕了。
static void DrawVerticalScrim(NSRect r) {
    NSArray<NSColor *> *cols = @[VC(4, 16, 34, 0.46), VC(4, 16, 34, 0.38),
                                 VC(5, 22, 46, 0.24), VC(5, 22, 46, 0.14)];
    const CGFloat locs[4] = {0.0, 0.16, 0.52, 1.0};
    NSGradient *g = [[NSGradient alloc] initWithColors:cols atLocations:locs
                                             colorSpace:[NSColorSpace genericRGBColorSpace]];
    [g drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:r xRadius:14.0 yRadius:14.0]
                   angle:90];
}

// 实底卡：采样背后那块真实桌面，压成能压住文字的玻璃
void DeskDrawPlatePlate(NSRect rect, NSImage *wallpaper, double sweep, double hot) {
    if (wallpaper) {
        [wallpaper drawInRect:rect fromRect:NSZeroRect
                     operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        DrawFallbackArt(rect);
    }
    DrawVerticalScrim(rect);
    DrawScanlines(rect, 0.08);
    DrawInnerShadow(rect, 14.0, 0.42);
    if (hot > 0.001) {
        [VC(112, 216, 255, 0.12 * hot) setFill];
        NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
    }
    DrawSweepBand(rect, sweep, hot);
}

// 羽化暗角：不碰壁纸，一层层往里叠出没有硬边界的暗区，文字浮在上面
static void DrawFeatherPlate(NSRect rect, CGFloat feather, double targetAlpha) {
    const int steps = 22;
    double per = 1.0 - pow(1.0 - targetAlpha, 1.0 / steps);
    NSRect outer = NSInsetRect(rect, -feather * 0.5, -feather * 0.5);
    for (int i = 0; i < steps; i++) {
        double t = i / (double)(steps - 1);
        NSRect r = NSInsetRect(outer, t * feather, t * feather);
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r
                                                        xRadius:14.0 + feather * (1 - t)
                                                        yRadius:14.0 + feather * (1 - t)];
        [VC(3, 12, 26, per) setFill];
        [p fill];
    }
}

void DeskDrawPlateFeather(NSRect rect) {
    DrawFeatherPlate(rect, 34.0, 0.62);
    DrawScanlines(rect, 0.06);
}

// MAC 玻璃·烟熏版：一层暗纱压在轻模糊的壁纸上，大圆角 + 发丝边，不做厚壳/亮边。
// 常数与 design/mac-glass 同步：纱 20%、圆角由调用方给（16）、描边白 14% + 外暗线 16%。
void DeskDrawPlateMacGlass(NSRect rect, NSImage *wallpaper, CGFloat radius) {
    [NSGraphicsContext saveGraphicsState];
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    [clip addClip];
    if (wallpaper) {
        [wallpaper drawInRect:rect fromRect:NSZeroRect
                      operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        [VC(10, 16, 30, 1.0) setFill];
        NSRectFill(rect);
    }
    // 暗纱：只压低一点，壁纸亮部仍透出来
    [VC(4, 10, 20, 0.20) setFill];
    NSRectFillUsingOperation(rect, NSCompositingOperationSourceOver);
    // 顶部一丝高光、底部一点沉，让玻璃有厚度但不抢色
    NSGradient *sheen = [[NSGradient alloc] initWithStartingColor:VC(255, 255, 255, 0.055)
                                                     endingColor:VC(255, 255, 255, 0.0)];
    [sheen drawInRect:NSMakeRect(NSMinX(rect), NSMaxY(rect) - rect.size.height * 0.16,
                                 rect.size.width, rect.size.height * 0.16) angle:-90];
    CGFloat footH = MIN(40.0, rect.size.height * 0.28);
    NSGradient *foot = [[NSGradient alloc] initWithStartingColor:VC(4, 10, 20, 0.0)
                                                    endingColor:VC(4, 10, 20, 0.22)];
    [foot drawInRect:NSMakeRect(NSMinX(rect), NSMinY(rect), rect.size.width, footH) angle:-90];
    // 发丝边 + 外圈极细暗线定轮廓
    NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(rect, 0.5, 0.5)
                                                         xRadius:radius yRadius:radius];
    inner.lineWidth = 0.5;
    [VC(255, 255, 255, 0.14) setStroke];
    [inner stroke];
    NSBezierPath *outer = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    outer.lineWidth = 0.5;
    [VC(0, 0, 0, 0.16) setStroke];
    [outer stroke];
    [NSGraphicsContext restoreGraphicsState];
}

// hover 不再传 BOOL 而是传 0~1 的缓动量：填充亮度跟着鼠标连续变化，
// 硬切会让整张卡在指针扫过时闪一下
double DeskCardFillAlpha(DeskStyle style, double hoverK, double selK) {
    CGFloat hov = (CGFloat)MAX(0.0, MIN(1.0, hoverK));
    CGFloat sel = (CGFloat)MAX(0.0, MIN(1.0, selK));
    switch (style) {
        case DeskStyleMacGlass:  // 烟熏玻璃：内层格只留一丝白雾，不垫墨底
            return 0.04 + (hov * 0.06) + (sel * 0.04);
        case DeskStyleHUD:       // 无边玻璃：卡片不带自己的底，只留悬停/选中时的一层薄雾
            return 0.02 + (hov * 0.06) + (sel * 0.04);
        case DeskStyleBare:      // 无底：卡片只剩一丝描边内的薄雾，文字靠投影撑住
            return 0.12 + (hov * 0.14) + (sel * 0.08);
        case DeskStyleFeather:
            return 0.30 + (hov * 0.14);
        default:                 // 实底卡
            return 0.54 + (hov * 0.16) + (sel * 0.10);
    }
}

void DeskDrawInkPlate(NSRect rect, CGFloat radius, CGFloat inkAlpha, CGFloat edgeAlpha) {
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    if (MG()) {
        // 烟熏玻璃的内层格：白雾 + 白发丝，不垫深色墨底
        [[NSColor colorWithWhite:1 alpha:inkAlpha * 0.10] setFill];
        [plate fill];
        [[NSColor colorWithWhite:1 alpha:0.18] setStroke];
        plate.lineWidth = 0.5;
        [plate stroke];
        return;
    }
    [[DeskInk() colorWithAlphaComponent:inkAlpha] setFill];
    [plate fill];
    [[DeskCyan() colorWithAlphaComponent:edgeAlpha] setStroke];
    plate.lineWidth = 1.0;
    [plate stroke];
}

#pragma mark - 小图形

void DeskDrawReticle(NSRect rect, CGFloat inset, CGFloat len, NSColor *color,
                      CGFloat alpha, CGFloat lineWidth) {
    NSRect r = NSInsetRect(rect, inset, inset);
    [[color colorWithAlphaComponent:alpha] setStroke];
    NSBezierPath *p = [NSBezierPath bezierPath];
    p.lineWidth = lineWidth;
    p.lineCapStyle = NSLineCapStyleRound;
    CGFloat xs[2] = { NSMinX(r), NSMaxX(r) }, ys[2] = { NSMinY(r), NSMaxY(r) };
    for (int i = 0; i < 2; i++) {
        for (int j = 0; j < 2; j++) {
            CGFloat x = xs[i], y = ys[j];
            CGFloat sx = (i == 0) ? 1 : -1, sy = (j == 0) ? 1 : -1;
            [p moveToPoint:NSMakePoint(x, y + sy * len)];
            [p lineToPoint:NSMakePoint(x, y)];
            [p lineToPoint:NSMakePoint(x + sx * len, y)];
        }
    }
    [p stroke];
}

