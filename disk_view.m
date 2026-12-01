#import "disk_view.h"
#import "desk_art.h"
#import "backdrop.h"

const CGFloat kDiskViewWidth = 272.0;
const CGFloat kDiskViewHeight = 164.0;

// 卡面纵向坐标（翻转坐标系，原点在左上）：所有行高按 10pt 起步的字排过，
// 桌面实测低于这个尺寸就是一片灰糊。
static const CGFloat kPadL = 16.0;
static const CGFloat kPadR = 16.0;
static const CGFloat kRadius = 14.0;

static const CGFloat kNameTop = 12.0;
static const CGFloat kSubTop = 28.0;
static const CGFloat kVolBarTop = 45.0;
static const CGFloat kVolBarH = 6.0;
// 增量文案原来落在 38..49，正好压在 45 起的占用条上（实机截图点名）。
// 上移到百分比与占用条之间的空档 34..44，与占用条留 1pt。
static const CGFloat kDeltaTop = 34.0;
// 「剩余 X GB」单独一行大字：用户最关心的就是还能装多少。
// 2026-11-26 起 Top3 三行删掉（信息由图例与进度条承担），这块位置给它。
static const CGFloat kFreeTop = 58.0;
static const CGFloat kFreeH = 20.0;
// 图例在三档条**上面**：标签一行、数值一行，三列对三段，一一对应。
static const CGFloat kLegTop1 = 80.0;      // 标签行
static const CGFloat kLegTop2 = 92.0;      // 数值行
static const CGFloat kLegRowH = 12.0;
static const CGFloat kTierBarTop = 108.0;
static const CGFloat kTierBarH = 7.0;
static const CGFloat kHairTop = 124.0;
static const CGFloat kFootTop = 129.0;

#pragma mark - 数据

@implementation DeskDiskViewModel

- (instancetype)init {
    if ((self = [super init])) {
        _volumeName = @"";
        _statusText = @"";
        _progressText = @"";
        _deltaLabel = @"";
        _summary = @"";
        _growthSummary = @"";
        _baselineLabel = @"";
        _verdicts = @[];
        _growthVerdicts = @[];
    }
    return self;
}

@end

#pragma mark - 绘制小工具

static NSDictionary *DiskAttrs(NSFont *font, NSColor *color, BOOL shadow) {
    NSMutableDictionary *a = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    } mutableCopy];
    if (shadow) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.88];
        sh.shadowBlurRadius = 2.0;
        sh.shadowOffset = CGSizeMake(0, -1.0);
        a[NSShadowAttributeName] = sh;
    }
    return a;
}

static void DiskDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                         BOOL shadow, NSTextAlignment align, BOOL wrap) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [DiskAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

static NSFont *DiskMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}

// 档位三色：从 palette 的角色色取，深浅两档都自洽。
// 可清理 = p.down（绿）· 需确认 = p.high（琥珀）· 勿动 = p.unknown（灰）
// 发丝线：淡 + 右端收口。整幅实杠在玻璃上像裂缝（用户说「线都太实了」）。
static void DiskHairline(NSRect r, DeskPalette p, CGFloat alpha) {
    [[p.sep colorWithAlphaComponent:alpha] setFill];
    [NSBezierPath fillRect:r];
}

#pragma mark - 卡面

@interface DeskDiskView ()
{
    NSTrackingArea *_track;
    DeskDiskViewModel *_model;
    NSImage *_wallpaper;
    DeskStyle _wallpaperStyle;
    NSRect _wallpaperRect;
    NSDate *_wallpaperAt;
    NSRect _standIn;
    BOOL _dragging;
    BOOL _pressMoved;
    NSPoint _dragStartMouse;
    NSRect _frameAtDragStart;
}
@end

@implementation DeskDiskView

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _model = [[DeskDiskViewModel alloc] init];
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isDragging { return _dragging; }

- (void)updateModel:(DeskDiskViewModel *)model {
    if (model) _model = model;
    if (!self.drawSuppressed) [self setNeedsDisplay:YES];
}

- (DeskDiskViewModel *)modelForVerify { return _model; }

- (void)setStyle:(DeskStyle)style {
    if (_style == style) return;
    _style = style;
    _wallpaper = nil;
    [self setNeedsDisplay:YES];
}

- (void)setLocked:(BOOL)locked {
    if (_locked == locked) return;
    _locked = locked;
    [self setNeedsDisplay:YES];
}

- (void)setDrawSuppressed:(BOOL)drawSuppressed {
    if (_drawSuppressed == drawSuppressed) return;
    _drawSuppressed = drawSuppressed;
    if (!drawSuppressed) [self setNeedsDisplay:YES];
}

- (void)setStandInScreenRect:(NSRect)rect {
    _standIn = rect;
    _wallpaper = nil;
    [self setNeedsDisplay:YES];
}

- (NSImage *)sampledWallpaper {
    NSRect r = NSEqualRects(_standIn, NSZeroRect) ? (self.window ? self.window.frame : NSZeroRect)
                                                  : _standIn;
    if (NSEqualRects(r, NSZeroRect)) return _wallpaper;
    BOOL moved = !NSEqualRects(r, _wallpaperRect) || _wallpaperStyle != self.style;
    NSTimeInterval age = _wallpaperAt ? [[NSDate date] timeIntervalSinceDate:_wallpaperAt] : 1e9;
    if (_wallpaper && !moved && age < 6.0) return _wallpaper;
    NSImage *img = (self.style == DeskStyleMacGlass)
        ? [[DeskBackdrop shared] imageForRect:r blur:4.0 saturation:1.12 brightness:0.0]
        : [[DeskBackdrop shared] imageForRect:r dark:YES];
    if (!img) return _wallpaper;
    _wallpaper = img;
    _wallpaperRect = r;
    _wallpaperStyle = self.style;
    _wallpaperAt = [NSDate date];
    return _wallpaper;
}

#pragma mark 校验口

- (NSString *)volumeTextForVerify { return _model.volumeName ?: @""; }

- (NSString *)usedTextForVerify {
    return [NSString stringWithFormat:@"已用 %@ · 共 %@",
            DeskDiskFormatBytes(_model.usedBytes), DeskDiskFormatBytes(_model.totalBytes)];
}

- (NSString *)percentTextForVerify {
    if (_model.totalBytes <= 0) return @"—";
    NSInteger pct = (NSInteger)round(_model.usedBytes / _model.totalBytes * 100.0);
    return [NSString stringWithFormat:@"%ld%%", (long)pct];
}

- (NSString *)deltaTextForVerify { return _model.deltaLabel ?: @""; }

// 三档色：可清理绿 / 需确认琥珀 / 勿动灰白。
// 勿动不用 p.unknown（44% 灰，压玻璃上几乎看不清），改用偏亮的灰白。
- (NSColor *)tierColor:(DeskDiskLevel)level palette:(DeskPalette)p {
    switch (level) {
        case DeskDiskLevelClean:   return p.down;
        case DeskDiskLevelConfirm: return p.high;
        case DeskDiskLevelKeep:
        default:                   return [p.label colorWithAlphaComponent:0.78];
    }
}

- (double)cleanFractionForVerify   { return [self fractionForLevel:DeskDiskLevelClean]; }
- (double)confirmFractionForVerify { return [self fractionForLevel:DeskDiskLevelConfirm]; }
- (double)keepFractionForVerify    { return [self fractionForLevel:DeskDiskLevelKeep]; }

// 档位占比：只用「有效条目集」。全量相加会把父目录和它的子项算两遍
// （本机多算 190 GB：Users 101 GB + Users/hujie 95.3 GB）。
- (double)fractionForLevel:(DeskDiskLevel)level {
    double total = 0, part = 0;
    for (DeskDiskVerdict *v in [self effectiveVerdicts]) {
        total += v.sizeBytes;
        if (v.level == level) part += v.sizeBytes;
    }
    if (total <= 0) return 0;
    return part / total;
}

// 有效条目集：有下级的父条目被下级顶替，同一块地方只算一次
- (NSArray<DeskDiskVerdict *> *)effectiveVerdicts {
    return DeskDiskEffectiveItems(_model.verdicts ?: @[]);
}

- (NSArray<NSString *> *)legendTextsForVerify {
    NSMutableArray *out = [NSMutableArray array];
    DeskDiskLevel order[3] = { DeskDiskLevelClean, DeskDiskLevelConfirm, DeskDiskLevelKeep };
    for (int i = 0; i < 3; i++) {
        double bytes = 0;
        for (DeskDiskVerdict *v in [self effectiveVerdicts]) {
            if (v.level == order[i]) bytes += v.sizeBytes;
        }
        [out addObject:[NSString stringWithFormat:@"%@ %@",
                        DeskDiskLevelText(order[i]), DeskDiskFormatBytes(bytes)]];
    }
    return out;
}


// 页脚「N 处读不到」的点击区
- (NSRect)restrictedLabelRect {
    CGFloat right = NSMaxX(self.bounds) - kPadR;
    return NSMakeRect(right - 96.0, kFootTop, 96.0, 14.0);
}

- (NSRect)legendRectAtIndex:(NSInteger)i {
    CGFloat w = (kDiskViewWidth - kPadL - kPadR - 8.0) / 2.0;
    CGFloat x = kPadL + (i % 2) * (w + 8.0);
    CGFloat y = (i < 2) ? kLegTop1 : kLegTop2;
    return NSMakeRect(x, y, w, kLegRowH);
}

#pragma mark 绘制

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    DeskSetDrawStyle(self.style);
    BOOL shadow = YES;
    CGFloat plateR = (self.style == DeskStyleMacGlass) ? 16.0 : kRadius;

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b xRadius:plateR yRadius:plateR];
    [clip addClip];
    switch (self.style) {
        case DeskStylePlate:
            DeskDrawPlatePlate(b, [self sampledWallpaper], -1, 0);
            break;
        case DeskStyleFeather:
            DeskDrawPlateFeather(b);
            break;
        case DeskStyleMacGlass:
            DeskDrawPlateMacGlass(b, [self sampledWallpaper], plateR);
            break;
        case DeskStyleHUD:
            DeskDrawInkPlate(b, kRadius, 0.56, 0.14);
            break;
        case DeskStyleBare:
        default:
            break;
    }
    if (self.style == DeskStylePlate || self.style == DeskStyleFeather) {
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                            xRadius:kRadius yRadius:kRadius];
        edge.lineWidth = 1.0;
        CGFloat edgeA = self.style == DeskStyleFeather ? 0.10 : 0.16;
        [[DeskCyan() colorWithAlphaComponent:edgeA] setStroke];
        [edge stroke];
    }
    // 磁盘卡不画装饰角标：实机放大后就是边缘几个小点（用户问「这些图什么意思」），
    // 对读卡面毫无贡献。其它三块组件各自的 drawRect 不动。

    DeskPalette p = DeskPaletteFor(self.style, DeskViewIsDark(self));
    CGFloat right = NSMaxX(b) - kPadR;

    // 顶行：卷名 + 副标题（左），占用率 + 增量（右）
    DiskDrawText(_model.volumeName, NSMakeRect(kPadL, kNameTop, right - kPadL - 70.0, 16.0),
                  [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold],
                  p.primary, shadow, NSTextAlignmentLeft, NO);
    DiskDrawText([self usedTextForVerify], NSMakeRect(kPadL, kSubTop, right - kPadL - 70.0, 12.0),
                  DiskMono(9.5, NSFontWeightMedium),
                  [p.label colorWithAlphaComponent:0.95], shadow, NSTextAlignmentLeft, NO);

    NSString *pct = [self percentTextForVerify];
    CGFloat pctW = 62.0;
    DiskDrawText(pct, NSMakeRect(right - pctW, kNameTop, pctW, 22.0),
                  DiskMono(19.0, NSFontWeightBold), p.primary, shadow, NSTextAlignmentRight, NO);
    // 百分比与占用条之间放「较上次 +X GB」（有增长才显示）。
    // 原来这里写「占用」、后来又把增量放到 kSubTop+10，两次都压在进度条上 —— 用户点名去掉。
    if (_model.deltaLabel.length) {
        DiskDrawText(_model.deltaLabel, NSMakeRect(right - pctW, kDeltaTop, pctW, 10.0),
                      DiskMono(8.0, NSFontWeightSemibold), p.down, shadow, NSTextAlignmentRight, NO);
    }

    // 占用条：已用 + 可回收（斜纹）
    NSRect volBar = NSMakeRect(kPadL, kVolBarTop, right - kPadL, kVolBarH);
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:volBar
                                                         xRadius:kVolBarH / 2.0 yRadius:kVolBarH / 2.0];
    [p.barTrack setFill];
    [track fill];
    if (_model.totalBytes > 0) {
        CGFloat frac = MIN(1.0, MAX(0.0, _model.usedBytes / _model.totalBytes));
        CGFloat w = NSWidth(volBar) * frac;
        if (w > 1.0) {
            NSRect fill = NSMakeRect(NSMinX(volBar), NSMinY(volBar), w, kVolBarH);
            NSBezierPath *f = [NSBezierPath bezierPathWithRoundedRect:fill
                                                             xRadius:kVolBarH / 2.0 yRadius:kVolBarH / 2.0];
            [p.accent setFill];
            [f fill];
        }
        if (_model.purgeableBytes > 0) {
            CGFloat pf = MIN(1.0, MAX(0.0, _model.purgeableBytes / _model.totalBytes));
            CGFloat pw = NSWidth(volBar) * pf;
            CGFloat px = NSMinX(volBar) + NSWidth(volBar) * frac;
            if (pw > 1.0 && px + pw <= NSMaxX(volBar)) {
                // 斜纹在实机放大后是一道划痕，用户看不懂；改成同色系浅色实心段，
                // 语义交给右侧图注「浅蓝=可回收」，不再让人猜图形。
                NSRect pr = NSMakeRect(px, NSMinY(volBar), pw, kVolBarH);
                [[p.accent colorWithAlphaComponent:0.42] setFill];
                [[NSBezierPath bezierPathWithRoundedRect:pr
                                                 xRadius:kVolBarH / 2.0 yRadius:kVolBarH / 2.0] fill];
                // 与已用段之间 1pt 缝，两段不糊成一根。
                [[p.label colorWithAlphaComponent:0.5] setFill];
                [NSBezierPath fillRect:NSMakeRect(px, NSMinY(pr) + 1.0, 1.0, kVolBarH - 2.0)];
            }
        }
    }

    // 三档条
    NSRect tierBar = NSMakeRect(kPadL, kTierBarTop, right - kPadL, kTierBarH);
    NSBezierPath *tierTrack = [NSBezierPath bezierPathWithRoundedRect:tierBar
                                                             xRadius:kTierBarH / 2.0 yRadius:kTierBarH / 2.0];
    [[NSColor colorWithWhite:1 alpha:0.08] setFill];
    [tierTrack fill];
    CGFloat cx = NSMinX(tierBar);
    DeskDiskLevel order[3] = { DeskDiskLevelClean, DeskDiskLevelConfirm, DeskDiskLevelKeep };
    for (int i = 0; i < 3; i++) {
        double frac = [self fractionForLevel:order[i]];
        if (frac <= 0) continue;
        CGFloat w = NSWidth(tierBar) * MIN(1.0, frac);
        NSRect seg = NSMakeRect(cx, NSMinY(tierBar), w, kTierBarH);
        [[[self tierColor:order[i] palette:p] colorWithAlphaComponent:0.92] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:seg xRadius:kTierBarH / 2.0 yRadius:kTierBarH / 2.0] fill];
        cx += w;
    }

    // 图例两行两列
    // 三档：三列，标签一行、数值一行，都用该档的颜色 ——
    // 颜色直接连到下面那根条的同一段，三列对三段，不多不少。
    NSArray<NSString *> *legends = [self legendTextsForVerify];
    CGFloat colW = (right - kPadL) / 3.0;
    for (NSInteger i = 0; i < 3 && i < (NSInteger)legends.count; i++) {
        DeskDiskLevel lv = order[i];
        NSColor *tc = [self tierColor:lv palette:p];
        CGFloat x = kPadL + i * colW;
        NSString *txt = legends[i];
        NSRange sp = [txt rangeOfString:@" "];
        NSString *label = sp.location == NSNotFound ? txt : [txt substringToIndex:sp.location];
        NSString *value = sp.location == NSNotFound ? @"" : [txt substringFromIndex:sp.location + 1];
        // 圆点在 2× 截图里像一粒杂点；改成与下面三段条同形的小胶囊，
        // 一眼对上「颜色 → 条段」。
        NSRect dot = NSMakeRect(x, kLegTop1 + 4.0, 8.0, 3.0);
        [tc setFill];
        [[NSBezierPath bezierPathWithRoundedRect:dot xRadius:1.5 yRadius:1.5] fill];
        DiskDrawText(label, NSMakeRect(x + 12.0, kLegTop1, colW - 15.0, kLegRowH),
                      DiskMono(9.5, NSFontWeightSemibold), tc, shadow, NSTextAlignmentLeft, NO);
        DiskDrawText(value, NSMakeRect(x + 12.0, kLegTop2, colW - 15.0, kLegRowH),
                      DiskMono(10.0, NSFontWeightBold), tc, shadow, NSTextAlignmentLeft, NO);
    }

    // 「剩余」一行大字：用户最关心的就是还能装多少。
    // 原来这块是 Top3 三行（用户说重复、不要了），信息交给下面图例与进度条。
    double freeBytes = MAX(0.0, _model.totalBytes - _model.usedBytes);
    NSFont *freeLabelFont = [NSFont systemFontOfSize:9.5 weight:NSFontWeightMedium];
    NSFont *freeValueFont = DiskMono(15.0, NSFontWeightBold);
    DiskDrawText(@"剩余", NSMakeRect(kPadL, kFreeTop + 3.0, 26.0, 14.0),
                  freeLabelFont, [p.label colorWithAlphaComponent:0.9], shadow,
                  NSTextAlignmentLeft, NO);
    DiskDrawText(DeskDiskFormatBytes(freeBytes),
                  NSMakeRect(kPadL + 28.0, kFreeTop, right - kPadL - 28.0 - 90.0, kFreeH),
                  freeValueFont, p.down, shadow, NSTextAlignmentLeft, NO);
    // 右侧空档给一句图注：顶上那条浅色段是什么，不必再靠猜。
    // 锁定提示优先级更高 —— 卡片按下去不动，多半就是这个原因。
    if (_model.positionLocked) {
        DiskDrawText(@"位置已锁定", NSMakeRect(right - 86.0, kFreeTop + 5.0, 86.0, 12.0),
                      DiskMono(8.5, NSFontWeightSemibold), [p.high colorWithAlphaComponent:0.95],
                      shadow, NSTextAlignmentRight, NO);
    } else if (_model.purgeableBytes > 0) {
        DiskDrawText(@"浅蓝=可回收", NSMakeRect(right - 86.0, kFreeTop + 5.0, 86.0, 12.0),
                      DiskMono(8.0, NSFontWeightRegular), [p.label colorWithAlphaComponent:0.72],
                      shadow, NSTextAlignmentRight, NO);
    }

    // 页脚：状态 + 进度 + 右侧合计
    DiskHairline(NSMakeRect(kPadL, kHairTop, right - kPadL - 30.0, 0.5), p, 0.55);

    NSString *status = _model.progressText.length ? _model.progressText : (_model.statusText.length ? _model.statusText : @"还没扫过");
    NSRect dot = NSMakeRect(kPadL, kFootTop + 3.0, 4.0, 4.0);
    [[p.down colorWithAlphaComponent:0.9] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:dot] fill];
    DiskDrawText(status, NSMakeRect(kPadL + 8.0, kFootTop, 120.0, 12.0),
                  DiskMono(9.0, NSFontWeightRegular), [p.footer colorWithAlphaComponent:1.0],
                  shadow, NSTextAlignmentLeft, NO);
    // 页脚右侧：没权限读到的路径数。「只报告 · 不删除」那句用户点名去掉。
    NSString *rightText = _model.restrictedCount > 0
        ? [NSString stringWithFormat:@"%ld 处读不到", (long)_model.restrictedCount]
        : @"";
    if (rightText.length) {
        NSRect rr = NSMakeRect(right - 96.0, kFootTop, 96.0, 12.0);
        NSFont *footFont = DiskMono(9.0, NSFontWeightRegular);
        NSColor *footColor = [p.accent colorWithAlphaComponent:0.95];
        DiskDrawText(rightText, rr, footFont, footColor, shadow, NSTextAlignmentRight, NO);
        // 下划线按实际字宽贴住文案，别再写死 46/48 的魔法偏移。
        CGFloat textW = [rightText sizeWithAttributes:DiskAttrs(footFont, footColor, NO)].width;
        NSRect ul = NSMakeRect(NSMaxX(rr) - textW, NSMaxY(rr) - 2.0, textW, 0.8);
        [[p.accent colorWithAlphaComponent:0.45] setFill];
        [NSBezierPath fillRect:ul];
    }
}

#pragma mark 点击与拖动

// 和三块老组件一致：窗口不在最前时，第一下点击也要直接进入拖动，
// 而不是被 AppKit 拿去激活窗口（表现就是「按下去一动不动」）。
- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    _pressMoved = NO;
    _dragStartMouse = [NSEvent mouseLocation];
    _frameAtDragStart = self.window ? self.window.frame : NSZeroRect;
    _dragging = NO;
    if (self.onLog) {
        self.onLog([NSString stringWithFormat:@"按下：锁定=%d 窗口原点(%.0f,%.0f)",
                    self.locked ? 1 : 0, NSMinX(_frameAtDragStart), NSMinY(_frameAtDragStart)]);
    }
}

- (void)mouseDragged:(NSEvent *)event {
    (void)event;
    if (!self.window || NSEqualRects(_frameAtDragStart, NSZeroRect)) return;
    NSPoint p = [NSEvent mouseLocation];
    CGFloat dx = p.x - _dragStartMouse.x;
    CGFloat dy = p.y - _dragStartMouse.y;
    if (!_dragging && !_pressMoved && fabs(dx) + fabs(dy) < 3.0) return;
    _pressMoved = YES;
    if (self.locked) return;
    _dragging = YES;
    NSRect f = _frameAtDragStart;
    f.origin.x = round(f.origin.x + dx);
    f.origin.y = round(f.origin.y + dy);
    [self.window setFrameOrigin:f.origin];
}

- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.onLog) {
        self.onLog([NSString stringWithFormat:@"松手：拖动=%d 锁定=%d",
                    _pressMoved ? 1 : 0, self.locked ? 1 : 0]);
    }
    BOOL moved = _pressMoved;
    _pressMoved = NO;
    _dragging = NO;
    // 没拖动且点在「N 处读不到」上 → 去申请完全磁盘访问权限
    if (!moved && _model.restrictedCount > 0 &&
        NSPointInRect(p, [self restrictedLabelRect]) && self.onRequestFullDiskAccess) {
        self.onRequestFullDiskAccess();
        return;
    }
    if (!moved && self.onActivate) self.onActivate();
    if (!self.locked && moved && self.onUserMove) self.onUserMove();
}

@end
