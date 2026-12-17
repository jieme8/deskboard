// 生成 DeskBoard 的 App 图标母版（默认 1024 见方 PNG）。
// 图标定义跟着代码走，不往仓库里塞二进制素材；build.sh 再用 sips + iconutil 打成 .icns。
// 图案和菜单栏图标是同一套语言：圆角封装 + 中心圆点 + 四边引脚（见 main.m 的 DeskDrawStatusGlyph）。
// 用法：mkicon <输出png> [边长]
#import <AppKit/AppKit.h>

static NSColor *RGBA(int r, int g, int b, double a) {
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

static NSColor *Cyan(void) { return RGBA(112, 216, 255, 1); }
static NSColor *Ink(void)  { return RGBA(226, 246, 255, 1); }

// 芯片图元：圆角封装 + 中心圆点 + 四边引脚。
// box = 封装方框；引脚从四边中点各伸出一截。所有笔画按 k=S/1024 缩放：
// 线宽 62u 在 16px 图标下约 1px，仍认得出是芯片而不是一团光。
static void DrawChipGlyph(NSRect box, CGFloat k) {
    CGFloat cx = NSMidX(box), cy = NSMidY(box);
    CGFloat side = box.size.width;
    CGFloat pin = side * 0.23;      // 引脚伸出长度
    CGFloat lw  = 62 * k;           // 封装 / 引脚线宽
    CGFloat rad = side * 0.17;      // 封装圆角

    // 引脚：先画，让封装压住根部；圆头端点，和菜单栏图标的 1.6u 笔画同构
    NSBezierPath *pins = [NSBezierPath bezierPath];
    [pins moveToPoint:NSMakePoint(cx, NSMaxY(box) - lw)];
    [pins lineToPoint:NSMakePoint(cx, NSMaxY(box) + pin)];
    [pins moveToPoint:NSMakePoint(cx, NSMinY(box) + lw)];
    [pins lineToPoint:NSMakePoint(cx, NSMinY(box) - pin)];
    [pins moveToPoint:NSMakePoint(NSMinX(box) + lw, cy)];
    [pins lineToPoint:NSMakePoint(NSMinX(box) - pin, cy)];
    [pins moveToPoint:NSMakePoint(NSMaxX(box) - lw, cy)];
    [pins lineToPoint:NSMakePoint(NSMaxX(box) + pin, cy)];
    pins.lineWidth = lw;
    pins.lineCapStyle = NSRoundLineCapStyle;
    [Ink() setStroke];
    [pins stroke];

    // 封装：深色半透明填充 + 亮描边
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:box xRadius:rad yRadius:rad];
    [RGBA(8, 28, 48, 0.94) setFill];
    [body fill];
    body.lineWidth = lw;
    [Ink() setStroke];
    [body stroke];

    // 内嵌高光边：大尺寸下给封装一点厚度，小尺寸下淡到看不见
    NSRect innerBox = NSInsetRect(box, lw * 1.4, lw * 1.4);
    NSBezierPath *inner = [NSBezierPath bezierPathWithRoundedRect:innerBox
                                                          xRadius:rad * 0.7 yRadius:rad * 0.7];
    [RGBA(112, 216, 255, 0.30) setStroke];
    inner.lineWidth = 5 * k;
    [inner stroke];

    // 中心核心：青色渐变（裁剪进圆里）+ 偏上高光点（对应菜单栏那个实心圆点）
    CGFloat cr = side * 0.20;
    NSRect coreRect = NSMakeRect(cx - cr, cy - cr, 2 * cr, 2 * cr);
    NSBezierPath *core = [NSBezierPath bezierPathWithOvalInRect:coreRect];
    [NSGraphicsContext saveGraphicsState];
    [core addClip];
    [[[NSGradient alloc] initWithStartingColor:RGBA(178, 238, 255, 1)
                                   endingColor:RGBA(56, 168, 226, 1)]
        drawInRect:coreRect angle:90.0];
    [NSGraphicsContext restoreGraphicsState];
    [Cyan() setStroke];
    core.lineWidth = 5 * k;
    [core stroke];

    CGFloat hr = cr * 0.32;
    NSBezierPath *hi = [NSBezierPath bezierPathWithOvalInRect:
                        NSMakeRect(cx - hr, cy - hr * 0.25, 2 * hr, 2 * hr)];
    [RGBA(255, 255, 255, 0.72) setFill];
    [hi fill];
}

static void DrawIcon(CGFloat S) {
    CGFloat k = S / 1024.0;
    // macOS 图标栅格：824×824 的圆角方块居中在 1024 画布里，圆角约 185
    CGFloat blob = round(S * 824.0 / 1024.0);
    CGFloat inset = round((S - blob) / 2.0);
    CGFloat radius = round(S * 185.0 / 1024.0);
    NSRect tile = NSMakeRect(inset, inset, blob, blob);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:tile xRadius:radius yRadius:radius];
    [shape fill];   // 底色由下面的渐变铺满，这里先占好 alpha 形状

    [NSGraphicsContext saveGraphicsState];
    [shape addClip];
    [[[NSGradient alloc] initWithColorsAndLocations:RGBA(7, 20, 38, 1), @(0.0),
                                                    RGBA(16, 42, 68, 1), @(0.62),
                                                    RGBA(24, 60, 92, 1), @(1.0), nil]
        drawInRect:tile angle:90.0];

    // 中心径向辉光：让芯片从深底里浮出来，同时给圆点一个呼应
    NSPoint c = NSMakePoint(S / 2.0, S / 2.0);
    [[[NSGradient alloc] initWithColorsAndLocations:RGBA(112, 216, 255, 0.26), @(0.0),
                                                    RGBA(112, 216, 255, 0.0), @(1.0), nil]
        drawFromCenter:c radius:0 toCenter:c radius:S * 0.44
               options:NSGradientDrawsBeforeStartingLocation];

    // 顶部一道高光，深色底才不至于发闷
    [[[NSGradient alloc] initWithColorsAndLocations:RGBA(255, 255, 255, 0.13), @(0.0),
                                                   RGBA(255, 255, 255, 0.0), @(1.0), nil]
        drawInRect:NSMakeRect(tile.origin.x, NSMaxY(tile) - blob * 0.46, blob, blob * 0.46)
             angle:-90.0];

    // 芯片主体：先铺一层带发光阴影的描边，再画实体，避免填充整块都在发光
    NSRect chipBox = NSMakeRect(round(282 * k), round(282 * k), round(460 * k), round(460 * k));
    NSShadow *glow = [NSShadow new];
    glow.shadowColor = RGBA(112, 216, 255, 0.55);
    glow.shadowBlurRadius = 52 * k;
    glow.shadowOffset = CGSizeZero;
    [NSGraphicsContext saveGraphicsState];
    [glow set];
    DrawChipGlyph(chipBox, k);
    [NSGraphicsContext restoreGraphicsState];

    [NSGraphicsContext restoreGraphicsState];

    NSBezierPath *rim = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(tile, 2 * k, 2 * k)
                                                       xRadius:radius - 2 * k yRadius:radius - 2 * k];
    [RGBA(255, 255, 255, 0.10) setStroke];
    rim.lineWidth = 3 * k;
    [rim stroke];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "用法：mkicon <输出png> [边长]\n"); return 2; }
        CGFloat S = argc > 2 ? @(argv[2]).doubleValue : 1024.0;
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
            initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)S pixelsHigh:(NSInteger)S
                         bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
                           colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        NSGraphicsContext *ctx = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [NSGraphicsContext saveGraphicsState];
        [NSGraphicsContext setCurrentContext:ctx];
        DrawIcon(S);
        [NSGraphicsContext restoreGraphicsState];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        // 非原子写：终端沙箱里原子写（建临时文件再改名）会被系统拒掉，App 运行时不受影响。
        if (![png writeToFile:@(argv[1]) options:0 error:NULL]) {
            fprintf(stderr, "写不出文件：%s\n", argv[1]);
            return 1;
        }
        printf("→ %s（%.0fx%.0f）\n", argv[1], S, S);
        return 0;
    }
}
