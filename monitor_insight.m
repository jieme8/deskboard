#import "monitor_insight.h"
#import "backdrop.h"
#import "desk_art.h"

// 这一份的每个颜色和尺寸都对着 design/monitor-ai-alert/index.html 的 CSS 抄。
// 改了 demo 的 CSS，这里要跟着改 —— verify_monitor_ai 的源码闸盯着关键几个值。
const CGFloat kDeskInsightPanelWidth = 344.0;    // .diag width
static const CGFloat kPanelWidth = kDeskInsightPanelWidth;
static const CGFloat kPanelPad = 16.0;         // .diag padding
static const CGFloat kRadius = 20.0;           // .diag/.notif border-radius
static const CGFloat kHeroRadius = 13.0;       // .diag-hero border-radius
static const CGFloat kHeroPadV = 13.0;         // .diag-hero padding 13px 14px（原来 11×12，文字贴边）
static const CGFloat kHeroPadH = 14.0;
static const CGFloat kChipRadius = 9.0;        // .chip
static const CGFloat kChipHeight = 26.0;       // .chip padding 8px + 行高
static const CGFloat kChipGap = 7.0;           // .chips gap
static const CGFloat kEvRadius = 10.0;         // .ev
static const CGFloat kEvPadV = 11.0;           // .ev padding 11px 12px（原来 9×10）
static const CGFloat kEvPadH = 12.0;
static const CGFloat kEvCellH = 50.0;          // 证据格高（原来 46，数字下沿贴底）
static const CGFloat kEvCellGap = 8.0;
static const CGFloat kFootRadius = 9.0;        // .diag-foot span
static const CGFloat kFootHeight = 28.0;       // .diag-foot span padding 9px + 10px 行高
static const CGFloat kContribRowH = 23.0;      // 贡献进程行高（原来 20，行挤在一起）
static const CGFloat kContribBarW = 2.0;       // .contrib border-left 2px
static const CGFloat kContribPadL = 9.0;       // .contrib padding-left 9px

// —— demo 的 :root 变量与各处取值 ——
static NSColor *InkColor(void)    { return [NSColor colorWithSRGBRed:10/255.0 green:16/255.0 blue:26/255.0 alpha:0.985]; }
static NSColor *HairColor(void)   { return [NSColor colorWithWhite:1 alpha:0.16]; }
static NSColor *RowFill(void)     { return [NSColor colorWithWhite:1 alpha:0.035]; }
static NSColor *RowLine(void)     { return [NSColor colorWithWhite:1 alpha:0.08]; }
static NSColor *AccentColor(void) { return [NSColor colorWithSRGBRed:86/255.0 green:184/255.0 blue:250/255.0 alpha:1]; }
static NSColor *AIColor(void)     { return [NSColor colorWithSRGBRed:201/255.0 green:184/255.0 blue:255/255.0 alpha:1]; }
static NSColor *PrimaryColor(void){ return [NSColor colorWithSRGBRed:244/255.0 green:248/255.0 blue:252/255.0 alpha:1]; }
static NSColor *LabelColor(void)  { return [NSColor colorWithSRGBRed:198/255.0 green:216/255.0 blue:232/255.0 alpha:1]; }
// 次级文字原来太暗（#7E9AB2 / #6E86A0），在墨底上 8pt 小字发灰发虚。
// 整体提亮一档，保留冷色调层级：主值最亮 → 正文 → 标签 → 极次要。
static NSColor *MutedColor(void)  { return [NSColor colorWithSRGBRed:166/255.0 green:192/255.0 blue:214/255.0 alpha:1]; }
static NSColor *DimColor(void)    { return [NSColor colorWithSRGBRed:146/255.0 green:174/255.0 blue:198/255.0 alpha:1]; }
static NSColor *PlainColor(void)  { return [NSColor colorWithSRGBRed:214/255.0 green:230/255.0 blue:242/255.0 alpha:1]; }
static NSColor *ChipTextColor(void) { return [NSColor colorWithSRGBRed:230/255.0 green:240/255.0 blue:250/255.0 alpha:1]; }
static NSColor *FootTextColor(void) { return [NSColor colorWithSRGBRed:206/255.0 green:224/255.0 blue:238/255.0 alpha:1]; }
static NSColor *ContribTextColor(void) { return [NSColor colorWithSRGBRed:206/255.0 green:224/255.0 blue:238/255.0 alpha:1]; }
static NSColor *ContribValueColor(void) { return [NSColor colorWithSRGBRed:238/255.0 green:246/255.0 blue:252/255.0 alpha:1]; }
static NSColor *SmallValueColor(void) { return [NSColor colorWithSRGBRed:178/255.0 green:202/255.0 blue:222/255.0 alpha:1]; }
// 待办行字色（demo 的 .pending color:#8CA8C0，源码闸按这个字面串钉着）
static NSColor *PendingTextColor(void) { return [NSColor colorWithSRGBRed:140/255.0 green:168/255.0 blue:192/255.0 alpha:1]; }

// 药丸：demo 的 .pill.warn / .pill.crit / .pill.ok / .pill.unk
static void PillStyle(NSString *kind, NSColor **text, NSColor **bg, NSColor **border, BOOL *dashed) {
    *dashed = NO;
    if ([kind isEqualToString:@"warn"]) {
        *text = [NSColor colorWithSRGBRed:1.0 green:208/255.0 blue:138/255.0 alpha:1];
        *bg = [NSColor colorWithSRGBRed:1.0 green:176/255.0 blue:32/255.0 alpha:0.14];
        *border = [NSColor colorWithSRGBRed:1.0 green:176/255.0 blue:32/255.0 alpha:0.30];
    } else if ([kind isEqualToString:@"crit"]) {
        *text = [NSColor colorWithSRGBRed:1.0 green:179/255.0 blue:179/255.0 alpha:1];
        *bg = [NSColor colorWithSRGBRed:1.0 green:106/255.0 blue:106/255.0 alpha:0.16];
        *border = [NSColor colorWithSRGBRed:1.0 green:106/255.0 blue:106/255.0 alpha:0.34];
    } else if ([kind isEqualToString:@"ok"]) {
        *text = [NSColor colorWithSRGBRed:166/255.0 green:235/255.0 blue:210/255.0 alpha:1];
        *bg = [NSColor colorWithSRGBRed:98/255.0 green:212/255.0 blue:152/255.0 alpha:0.12];
        *border = [NSColor colorWithSRGBRed:98/255.0 green:212/255.0 blue:152/255.0 alpha:0.30];
    } else {   // unk：虚线边
        *text = [NSColor colorWithSRGBRed:159/255.0 green:180/255.0 blue:200/255.0 alpha:1];
        *bg = [NSColor colorWithWhite:1 alpha:0.05];
        *border = [NSColor colorWithWhite:1 alpha:0.20];
        *dashed = YES;
    }
}

#pragma mark - 画图小工具

static NSBezierPath *InsightRoundRect(NSRect rect, CGFloat radius) {
    return [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
}

static void InsightFillRound(NSRect rect, CGFloat radius, NSColor *color) {
    if (!color) return;
    [color setFill];
    [InsightRoundRect(rect, radius) fill];
}

static void InsightStrokeRound(NSRect rect, CGFloat radius, NSColor *color, CGFloat width, BOOL dashed) {
    if (!color) return;
    [color setStroke];
    NSBezierPath *p = InsightRoundRect(rect, radius);
    p.lineWidth = width;
    if (dashed) {
        CGFloat dash[] = {3.0, 2.0};
        [p setLineDash:dash count:2 phase:0];
    }
    [p stroke];
}

// color 传 nil 是量高度时用的（NSDictionary 不收 nil 值）—— 所以颜色这栏要按需放。
static NSDictionary *InsightAttrs(NSFont *font, NSColor *color, NSTextAlignment align,
                                   BOOL wrap, CGFloat kerning) {
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [NSMutableDictionary dictionary];
    a[NSFontAttributeName] = font;
    if (color) a[NSForegroundColorAttributeName] = color;
    if (kerning > 0) a[NSKernAttributeName] = @(kerning);
    a[NSParagraphStyleAttributeName] = ps;
    return a;
}

// 半透明墨底上的小字：开亚像素定位、关整像素量化，避免字形被量化到整像素后发糊、
// 边缘带彩边。只作用于本 view 的 drawRect，AppKit 每帧会自己 save/restore 图形状态。
static void InsightPrepareTextRendering(void) {
    NSGraphicsContext *gc = [NSGraphicsContext currentContext];
    if (!gc) return;
    [gc setShouldAntialias:YES];
    CGContextRef ctx = [gc CGContext];
    if (!ctx) return;
    CGContextSetShouldSmoothFonts(ctx, YES);
    CGContextSetShouldSubpixelPositionFonts(ctx, YES);
    CGContextSetShouldSubpixelQuantizeFonts(ctx, NO);
}

static void InsightDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                            NSTextAlignment align, BOOL wrap, CGFloat kerning) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    [text drawInRect:rect withAttributes:InsightAttrs(font, color, align, wrap, kerning)];
}

// 单行胶囊/按钮里的文字：drawInRect: 默认从框顶开始排，矮容器里字就贴顶。
// 按字体行高算出真实墨迹高度，在框内垂直居中后再画 —— 药丸、chips、底部按钮都走这里。
// 多行正文（headline/plain）不能这么干，保持上面的顶部排版。
static void InsightDrawTextCentered(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                                    NSTextAlignment align, CGFloat kerning) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    CGFloat lineH = ceil(font.ascender - font.descender);
    if (lineH <= 0) lineH = font.pointSize + 2.0;
    CGFloat h = MIN(lineH, NSHeight(rect));
    NSRect r = NSMakeRect(NSMinX(rect), NSMinY(rect) + (NSHeight(rect) - h) * 0.5,
                          NSWidth(rect), h);
    [text drawInRect:r withAttributes:InsightAttrs(font, color, align, NO, kerning)];
}

static CGFloat InsightTextHeight(NSString *text, NSFont *font, CGFloat width) {
    if (!text.length || width < 1) return 0;
    NSRect r = [text boundingRectWithSize:NSMakeSize(width, CGFLOAT_MAX)
                                   options:NSStringDrawingUsesLineFragmentOrigin
                                attributes:InsightAttrs(font, nil, NSTextAlignmentLeft, YES, 0)
                                   context:nil];
    return ceil(NSHeight(r));
}

static CGFloat InsightTextWidth(NSString *text, NSFont *font, CGFloat kerning) {
    if (!text.length) return 0;
    return ceil([text sizeWithAttributes:InsightAttrs(font, nil, NSTextAlignmentLeft, NO, kerning)].width);
}

static NSFont *InsightMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

#pragma mark - 面板摆放

NSRect DeskInsightPanelRect(NSRect card, NSSize size, NSRect visible) {
    CGFloat gap = 16.0;
    // 优先放卡面右边；右边放不下就翻到左边。
    CGFloat x = NSMaxX(card) + gap;
    if (x + size.width > NSMaxX(visible) - 8.0) {
        x = NSMinX(card) - gap - size.width;
    }
    if (x < NSMinX(visible) + 8.0) x = NSMinX(visible) + 8.0;
    if (x + size.width > NSMaxX(visible) - 8.0) x = NSMaxX(visible) - 8.0 - size.width;
    // 竖直方向：贴着卡面上沿，最多往下放到可视区底部。
    CGFloat y = NSMaxY(card) - size.height;
    if (y < NSMinY(visible) + 8.0) y = NSMinY(visible) + 8.0;
    if (y + size.height > NSMaxY(visible) - 8.0) y = NSMaxY(visible) - 8.0 - size.height;
    return NSMakeRect(round(x), round(y), size.width, size.height);
}

#pragma mark - 诊断面板

// 版面：自上而下算一遍，drawRect 和 contentHeight 共用这一份，免得两处算出两个高度。
typedef struct {
    CGFloat headY, headH;
    CGFloat heroY, heroH, headlineH, plainH;
    CGFloat chipsY, chipsH;
    CGFloat pendingY, pendingH;
    CGFloat evY, evLabelY, gridY, gridH, contribY, contribH;
    CGFloat footY, footH;
    CGFloat total;
} DeskInsightLayout;

@implementation DeskInsightPanelView {
    NSImage *_wallpaper;
    NSRect _wallpaperRect;
    NSTimer *_revealTimer;     // 打字机：1.1s 逐字 + chips 逐个
    CGFloat _revealProgress;   // 0~1，1 = 全显
}

- (BOOL)isFlipped { return YES; }

// 默认全显：preview_insight 的离屏渲染、verify 的裸视图都没有 window，
// 不会触发 startReveal —— 若进度默认 0，整块面板会被分层 alpha 画成空白。
// 只有显式 startReveal 才把进度归零，动画结束后 stopReveal 再置回 1。
- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) _revealProgress = 1.0;
    return self;
}

// 无边框的非 key 窗口，第一次点击会被窗口激活吃掉、根本送不到视图 ——
// 「关闭」按钮点了没反应就是这么来的（disk_popup.m 里也有一份，别删）。
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (NSImage *)sampledWallpaper {
    if (NSEqualRects(self.screenRect, NSZeroRect)) return _wallpaper;
    if (_wallpaper && NSEqualRects(_wallpaperRect, self.screenRect)) return _wallpaper;
    NSImage *img = [[DeskBackdrop shared] imageForRect:self.screenRect blur:4.0 saturation:1.12 brightness:0.0];
    if (!img) return _wallpaper;
    _wallpaper = img;
    _wallpaperRect = self.screenRect;
    return img;
}

- (void)setSnapshot:(DeskAlertSnapshot *)s {
    _snapshot = s;
    // 换指标/重开面板：从零再打一遍。窗口还没上屏时（verify 里造的裸视图）不动画。
    if (self.window) [self startReveal];
    [self setNeedsDisplay:YES];
}
- (void)setVerdict:(DeskAlertAIVerdict *)v {
    _verdict = v;
    // 模型结论回来：原地重打，本地结论 → 模型结论有个可见的更替。
    if (v && self.window) [self startReveal];
    [self setNeedsDisplay:YES];
}
- (void)setPendingText:(NSString *)t { _pendingText = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setPendingNote:(NSString *)t { _pendingNote = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setStampText:(NSString *)t { _stampText = [t copy]; [self setNeedsDisplay:YES]; }

#pragma mark 打字机

// 整卡分层浮现：2.2s 里按「头部 → 标题 → chips → 证据 → 贡献 → 按钮」依次出来，
// 不再是只有上面两行动。节奏对齐 design/monitor-ai-alert/index.html 的 tickDetail()。
// 高度仍按完整文案算 —— 动画期间面板尺寸不变，不会跳位。
static const CFTimeInterval kRevealDuration = 2.2;
static const NSInteger kRevealSteps = 88;    // 40fps，顺滑又不白烧电

// 分层透明度：p 落在 [from,to] 之间时从 0 线性升到 1。
static CGFloat InsightFade(CGFloat p, CGFloat from, CGFloat to) {
    if (p <= from) return 0.0;
    if (p >= to) return 1.0;
    return (p - from) / (to - from);
}
static void InsightSetAlpha(CGFloat a) {
    CGContextRef ctx = [[NSGraphicsContext currentContext] CGContext];
    if (ctx) CGContextSetAlpha(ctx, a);
}

- (void)stopReveal {
    if (_revealTimer) { [_revealTimer invalidate]; _revealTimer = nil; }
    _revealProgress = 1.0;
}

- (void)dealloc {
    if (_revealTimer) { [_revealTimer invalidate]; _revealTimer = nil; }
}

- (void)startReveal {
    [self stopReveal];
    _revealProgress = 0.0;
    __weak typeof(self) weakSelf = self;
    _revealTimer = [NSTimer scheduledTimerWithTimeInterval:kRevealDuration / kRevealSteps
                                                  repeats:YES
                                                    block:^(NSTimer *t) {
        __strong typeof(self) s = weakSelf;
        if (!s || !s.window) { [t invalidate]; return; }
        s->_revealProgress += 1.0 / kRevealSteps;
        if (s->_revealProgress >= 1.0) [s stopReveal];
        [s setNeedsDisplay:YES];
    }];
    [self setNeedsDisplay:YES];
}

// 按 UTF-16 边界裁到 n 个字符（emoji/组合字符不会被切半个）。
static NSString *InsightRevealPrefix(NSString *full, NSInteger n) {
    if (n < 0 || n >= (NSInteger)full.length) return full;
    if (n == 0) return @"";
    NSRange r = [full rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, (NSUInteger)n)];
    return [full substringWithRange:r];
}

// 绘制用：文案裁到当前揭示长度；*ForVerify 永远返回完整串给断言。
// 时间轴：头部 0~10% / 标题 8~30% / 正文 14~38% / chips 32~46% /
//          证据标签 46~52% / 证据格 50~70% / 贡献 66~88% / 按钮 84~100%
- (NSString *)headlineDrawn {
    NSString *full = [self headlineTextForVerify];
    CGFloat p = InsightFade(_revealProgress, 0.08, 0.30);
    return InsightRevealPrefix(full, (NSInteger)floor(p * full.length));
}
- (NSString *)plainDrawn {
    NSString *full = [self plainTextForVerify];
    CGFloat p = InsightFade(_revealProgress, 0.14, 0.38);
    return InsightRevealPrefix(full, (NSInteger)floor(p * full.length));
}
// chips：从 32% 开始逐个浮现（跟 demo 的 cs + i*0.13 同一感觉）。
- (NSUInteger)chipsVisibleCount {
    NSUInteger total = [self adviceTextsForVerify].count;
    if (total == 0 || _revealProgress >= 1.0) return total;
    CGFloat p = InsightFade(_revealProgress, 0.32, 0.46);
    if (p <= 0) return 0;
    return MIN(total, MAX(1, (NSUInteger)ceil(p * total)));
}
- (CGFloat)revealAlphaFor:(CGFloat)from to:(CGFloat)to {
    return InsightFade(_revealProgress, from, to);
}

#pragma mark 文案

- (NSString *)headlineTextForVerify {
    if (_verdict.headline.length) return _verdict.headline;
    if (_snapshot) return DeskAlertLocalHeadline(_snapshot);
    return @"";
}

- (NSString *)plainTextForVerify {
    if (_verdict.plain.length) return _verdict.plain;
    if (_snapshot) return DeskAlertLocalPlain(_snapshot);
    return @"";
}

- (NSArray<NSString *> *)adviceTextsForVerify {
    if (_verdict.advice.count) return _verdict.advice;
    if (_snapshot) return DeskAlertLocalAdvice(_snapshot);
    return @[];
}

- (NSString *)confidenceTextForVerify {
    if (!_verdict) return @"";
    if ([_verdict.confidence isEqualToString:@"ok"]) return @"证据充分";
    if ([_verdict.confidence isEqualToString:@"warn"]) return @"推测";
    return @"无法判断";
}

- (NSString *)sourceTextForVerify {
    if (_verdict.source.length) return _verdict.source;
    return @"本地规则判断 · 不含模型";
}

- (NSString *)evidenceTextForVerify {
    if (!_snapshot) return @"";
    NSMutableString *s = [NSMutableString string];
    [s appendFormat:@"现在 %@", _snapshot.valueMain ?: @"—"];
    [s appendFormat:@" · 阈值 %.0f%% / %.0f%%", _snapshot.highThreshold, _snapshot.criticalThreshold];
    if (_snapshot.cpuTemp >= 0) [s appendFormat:@" · 温度 %.1f°C", _snapshot.cpuTemp];
    if (_snapshot.topNames.count) {
        [s appendFormat:@" · 榜首 %@ %@", _snapshot.topNames.firstObject,
         _snapshot.topValues.firstObject ?: @""];
    }
    return s;
}

- (NSColor *)accentColorForVerify { return AccentColor(); }

#pragma mark 版面

- (CGFloat)contentWidth { return NSWidth(self.bounds) > 10 ? NSWidth(self.bounds) : kPanelWidth; }

// 建议 chips 怎么换行：一行放得下就一行，放不下折到下一行。
- (NSArray<NSArray<NSString *> *> *)chipRowsWithWidth:(CGFloat)width {
    NSArray<NSString *> *adv = [self adviceTextsForVerify];
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    NSMutableArray<NSString *> *cur = [NSMutableArray array];
    CGFloat x = 0;
    NSFont *f = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    for (NSString *s in adv) {
        CGFloat w = InsightTextWidth(s, f, 0) + 18;
        if (cur.count && x + w > width) {
            [rows addObject:[cur copy]];
            [cur removeAllObjects];
            x = 0;
        }
        [cur addObject:s];
        x += w + kChipGap;
    }
    if (cur.count) [rows addObject:[cur copy]];
    return rows;
}

// 证据四格：label + 主值 + 小字（demo 的 <b>96%<small>占整机</small></b>）
- (NSArray<NSArray<NSString *> *> *)evidenceCells {
    if (!_snapshot) return @[];
    NSString *thrMain, *thrSub;
    if (_snapshot.fraction * 100 >= _snapshot.criticalThreshold) {
        thrMain = [NSString stringWithFormat:@"%.0f%%", _snapshot.criticalThreshold];
        thrSub = @"很高";
    } else {
        thrMain = [NSString stringWithFormat:@"%.0f%%", _snapshot.highThreshold];
        thrSub = @"过高";
    }
    return @[
        @[@"现在", _snapshot.valueMain ?: @"—", _snapshot.valueDetail ?: @""],
        @[@"阈值", thrMain, thrSub],
        @[@"温度", _snapshot.cpuTemp >= 0 ? [NSString stringWithFormat:@"%.1f°C", _snapshot.cpuTemp] : @"—", @""],
        @[@"榜首", _snapshot.topNames.firstObject ?: @"—", _snapshot.topValues.firstObject ?: @""],
    ];
}

- (DeskInsightLayout)insightLayout {
    DeskInsightLayout L = {0};
    CGFloat W = [self contentWidth];
    CGFloat inner = W - kPanelPad * 2;
    CGFloat heroTextW = inner - kHeroPadH * 2;

    L.headY = kPanelPad;
    L.headH = 15.0;

    NSString *head = [self headlineTextForVerify];
    NSString *plain = [self plainTextForVerify];
    NSFont *headFont = [NSFont systemFontOfSize:14.5 weight:NSFontWeightSemibold];
    NSFont *plainFont = [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium];
    L.headlineH = MIN(42.0, InsightTextHeight(head, headFont, heroTextW));
    L.plainH = MIN(80.0, InsightTextHeight(plain, plainFont, heroTextW));
    // 区块之间统一留 14~18pt 的呼吸位，别让任何一段贴着上一段的底边。
    L.heroY = L.headY + L.headH + 16.0;
    L.heroH = kHeroPadV + L.headlineH + 8.0 + L.plainH + 8.0 + 10.0 + kHeroPadV;

    NSArray *chipRows = [self chipRowsWithWidth:inner];
    L.chipsY = L.heroY + L.heroH + 14.0;
    L.chipsH = chipRows.count ? chipRows.count * (kChipHeight + kChipGap) - kChipGap : 0;

    // 根因：模型结论回来后 pendingText 被清空，但这里还按「有 pending 行」留了
    // 14+16pt，chips 与实测证据之间就多出一段 30pt 的空洞。没有 pending 时
    // 不再给它留位置，chips → 证据段统一 16pt。
    L.pendingY = L.chipsY + L.chipsH + 14.0;
    L.pendingH = _pendingText.length ? 10.0 + 13.0 : 0;

    L.evY = _pendingText.length ? (L.pendingY + L.pendingH + 16.0)
                                : (L.chipsY + L.chipsH + 16.0);
    L.evLabelY = L.evY + 12.0;
    L.gridY = L.evLabelY + 9.0 + 9.0;
    L.gridH = 2 * kEvCellH + kEvCellGap;
    L.contribY = L.gridY + L.gridH + 12.0;
    L.contribH = 4 * kContribRowH;

    L.footY = L.contribY + L.contribH + 18.0;
    L.footH = 13.0 + kFootHeight;
    L.total = L.footY + L.footH + kPanelPad;
    return L;
}

- (CGFloat)contentHeight { return [self insightLayout].total; }

#pragma mark 按钮位置

// 右上角那个 ×（demo 的 .pop-x）
- (NSRect)closeButtonRect {
    CGFloat W = [self contentWidth];
    return NSMakeRect(W - kPanelPad - 18, kPanelPad, 18, 18);
}

- (NSRect)openMonitorButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    // demo：两个按钮 flex:1 平分，「关闭」是 ghost（flex:none，48pt 宽）
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad, L.footY + 13.0, w, kFootHeight);
}

- (NSRect)ignoreButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad + w + 7.0, L.footY + 13.0, w, kFootHeight);
}

- (NSRect)closeFooterButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad + w * 2.0 + 14.0, L.footY + 13.0, 48.0, kFootHeight);
}

#pragma mark 画

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    InsightPrepareTextRendering();
    DeskSetDrawStyle(self.style);
    NSRect b = self.bounds;

    if (self.style == DeskStyleMacGlass) {
        DeskDrawPlateMacGlass(b, [self sampledWallpaper], kRadius);
    }
    InsightFillRound(b, kRadius, InkColor());
    InsightStrokeRound(NSInsetRect(b, 0.5, 0.5), kRadius, HairColor(), 0.5, NO);

    CGFloat W = [self contentWidth];
    CGFloat inner = W - kPanelPad * 2;
    DeskInsightLayout L = [self insightLayout];
    BOOL aiState = (_verdict != nil);

    // ——— 头部：AI 标记 · 指标 · 档位药丸 · 置信度药丸 · 时间（0~10% 浮现）———
    InsightSetAlpha([self revealAlphaFor:0.0 to:0.10]);
    NSFont *tagFont = InsightMono(8.5, NSFontWeightBold);
    CGFloat tagW = InsightTextWidth(@"AI", tagFont, 0.06 * 8.5) + 12;
    NSRect tag = NSMakeRect(kPanelPad, L.headY, tagW, 15);
    InsightFillRound(tag, 5, [AIColor() colorWithAlphaComponent:0.16]);
    InsightStrokeRound(tag, 5, [AIColor() colorWithAlphaComponent:0.34], 0.5, NO);
    InsightDrawTextCentered(@"AI", tag, tagFont, [NSColor colorWithSRGBRed:231/255.0 green:222/255.0 blue:255/255.0 alpha:1],
                            NSTextAlignmentCenter, 0.06 * 8.5);

    CGFloat x = kPanelPad + tagW + 7.0;
    NSFont *metricFont = InsightMono(9.5, NSFontWeightSemibold);
    NSString *metric = _snapshot.metricName ?: @"指标";
    CGFloat metricW = InsightTextWidth(metric, metricFont, 0.05 * 9.5);
    InsightDrawTextCentered(metric, NSMakeRect(x, L.headY, metricW + 2, 15), metricFont, LabelColor(),
                            NSTextAlignmentLeft, 0.05 * 9.5);
    x += metricW + 7.0;

    // 档位药丸（过高 / 很高）
    if (_snapshot.fraction > 0) {
        BOOL crit = _snapshot.fraction * 100 >= _snapshot.criticalThreshold;
        NSString *pill = crit ? @"很高" : @"过高";
        NSColor *pt, *pb, *pbd; BOOL dashed;
        PillStyle(crit ? @"crit" : @"warn", &pt, &pb, &pbd, &dashed);
        NSFont *pf = [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold];
        CGFloat pw = InsightTextWidth(pill, pf, 0) + 12;
        NSRect pr = NSMakeRect(x, L.headY, pw, 15);
        InsightFillRound(pr, 5, pb);
        InsightStrokeRound(pr, 5, pbd, 0.5, dashed);
        InsightDrawTextCentered(pill, pr, pf, pt, NSTextAlignmentCenter, 0);
        x += pw + 7.0;
    }

    // 置信度药丸（无模型结论时不画）
    NSString *conf = [self confidenceTextForVerify];
    if (conf.length) {
        NSString *kind = [_verdict.confidence isEqualToString:@"ok"] ? @"ok"
                        : ([_verdict.confidence isEqualToString:@"warn"] ? @"warn" : @"unk");
        NSColor *pt, *pb, *pbd; BOOL dashed;
        PillStyle(kind, &pt, &pb, &pbd, &dashed);
        NSFont *pf = [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold];
        CGFloat pw = InsightTextWidth(conf, pf, 0) + 12;
        NSRect pr = NSMakeRect(x, L.headY, pw, 15);
        InsightFillRound(pr, 5, pb);
        InsightStrokeRound(pr, 5, pbd, 0.5, dashed);
        InsightDrawTextCentered(conf, pr, pf, pt, NSTextAlignmentCenter, 0);
    }

    // 时间（demo 的 .diag-time，靠右）
    if (_stampText.length) {
        InsightDrawTextCentered(_stampText, NSMakeRect(W - kPanelPad - 60, L.headY, 60, 15),
                                InsightMono(8.5, NSFontWeightMedium), DimColor(), NSTextAlignmentRight, 0);

    }

    // ——— 标题块：模型态紫底，本地态蓝底（demo 的 .diag-hero.ai）———
    // 底板 6~16% 浮现，文字由 headlineDrawn/plainDrawn 逐字揭示。
    InsightSetAlpha([self revealAlphaFor:0.06 to:0.16]);
    NSRect hero = NSMakeRect(kPanelPad, L.heroY, inner, L.heroH);
    if (aiState) {
        InsightFillRound(hero, kHeroRadius, [AIColor() colorWithAlphaComponent:0.08]);
        InsightStrokeRound(hero, kHeroRadius, [AIColor() colorWithAlphaComponent:0.22], 0.5, NO);
    } else {
        InsightFillRound(hero, kHeroRadius, [AccentColor() colorWithAlphaComponent:0.07]);
        InsightStrokeRound(hero, kHeroRadius, [AccentColor() colorWithAlphaComponent:0.18], 0.5, NO);
    }
    // 文字逐字浮现；布局高度仍是完整文案算出来的，打字期间面板不跳。
    CGFloat ty = L.heroY + kHeroPadV;
    InsightDrawText([self headlineDrawn], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, L.headlineH),
                    [NSFont systemFontOfSize:14.5 weight:NSFontWeightSemibold], PrimaryColor(),
                    NSTextAlignmentLeft, YES, 0);
    ty += L.headlineH + 8.0;
    InsightDrawText([self plainDrawn], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, L.plainH),
                    [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium], PlainColor(), NSTextAlignmentLeft, YES, 0);
    ty += L.plainH + 8.0;
    InsightSetAlpha([self revealAlphaFor:0.34 to:0.42]);
    InsightDrawText([self sourceTextForVerify], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, 12),
                    InsightMono(8.5, NSFontWeightMedium), MutedColor(), NSTextAlignmentLeft, NO, 0);

    // ——— 建议 chips：按揭示进度逐个浮现（demo 的 cs + i*0.13）———
    InsightSetAlpha([self revealAlphaFor:0.32 to:0.46]);
    NSArray *chipRows = [self chipRowsWithWidth:inner];
    NSUInteger chipShown = [self chipsVisibleCount];
    NSUInteger chipSeen = 0;
    CGFloat cy = L.chipsY;
    NSFont *chipFont = [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium];
    for (NSArray *row in chipRows) {
        CGFloat cx = kPanelPad;
        for (NSString *s in row) {
            CGFloat w = InsightTextWidth(s, chipFont, 0) + 18;
            NSRect cr = NSMakeRect(cx, cy, w, kChipHeight);
            if (chipSeen++ < chipShown) {
                InsightFillRound(cr, kChipRadius, [AIColor() colorWithAlphaComponent:0.09]);
                InsightStrokeRound(cr, kChipRadius, [AIColor() colorWithAlphaComponent:0.22], 0.5, NO);
                InsightDrawTextCentered(s, cr, chipFont, ChipTextColor(), NSTextAlignmentCenter, 0);
            }
            cx += w + kChipGap;
        }
        cy += kChipHeight + kChipGap;
    }

    // ——— 待办行（模型在路上 / 没回来说清楚）40~48% 浮现 ———
    if (_pendingText.length) {
        InsightSetAlpha([self revealAlphaFor:0.40 to:0.48]);
        InsightFillRound(NSMakeRect(kPanelPad, L.pendingY, inner, 0.5), 0, [NSColor colorWithWhite:1 alpha:0.09]);
        // demo 的 .pending：左边一颗呼吸的紫点，后面跟字
        CGFloat dotX = kPanelPad;
        CGFloat dotY = L.pendingY + 10 + 4.0;
        [[AIColor() colorWithAlphaComponent:0.9] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(dotX, dotY, 5, 5)] fill];
        InsightDrawTextCentered(_pendingText, NSMakeRect(dotX + 12, L.pendingY + 10, inner - 122, 13),
                                [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                                PendingTextColor(),
                                NSTextAlignmentLeft, 0);
        if (_pendingNote.length) {
            InsightDrawTextCentered(_pendingNote, NSMakeRect(W - kPanelPad - 104, L.pendingY + 10, 104, 13),
                                    InsightMono(8.5, NSFontWeightMedium), DimColor(), NSTextAlignmentRight, 0);
        }
    }

    // ——— 实测证据（本地渲染，数字一个都不交给模型）46~52% 浮现 ———
    InsightSetAlpha([self revealAlphaFor:0.46 to:0.52]);
    InsightFillRound(NSMakeRect(kPanelPad, L.evY, inner, 0.5), 0, [NSColor colorWithWhite:1 alpha:0.09]);
    InsightDrawText(@"实测证据 · 本地渲染", NSMakeRect(kPanelPad, L.evLabelY, inner, 13),
                    InsightMono(8.5, NSFontWeightSemibold), DimColor(), NSTextAlignmentLeft, NO, 0.04 * 8.5);

    CGFloat cellW = (inner - 7.0) / 2.0;
    NSArray<NSArray<NSString *> *> *cells = [self evidenceCells];
    for (NSUInteger i = 0; i < cells.count; i++) {
        // 四格逐个浮现，每格错开 4%（≈88ms），从 50% 到 70% 全部到位。
        InsightSetAlpha([self revealAlphaFor:0.50 + i * 0.04 to:0.58 + i * 0.04]);
        CGFloat cx = kPanelPad + (i % 2) * (cellW + 7.0);
        CGFloat cyy = L.gridY + (i / 2) * (kEvCellH + kEvCellGap);
        NSRect cell = NSMakeRect(cx, cyy, cellW, kEvCellH);
        InsightFillRound(cell, kEvRadius, RowFill());
        InsightStrokeRound(cell, kEvRadius, RowLine(), 0.5, NO);
        InsightDrawText(cells[i][0], NSMakeRect(NSMinX(cell) + kEvPadH, NSMinY(cell) + kEvPadV, NSWidth(cell) - kEvPadH * 2, 13),
                        [NSFont systemFontOfSize:9 weight:NSFontWeightMedium], MutedColor(), NSTextAlignmentLeft, NO, 0);
        // 主值 + 小字（demo 的 <b>96%<small>占整机</small></b>）
        NSFont *valFont = InsightMono(13, NSFontWeightSemibold);
        CGFloat maxMain = NSWidth(cell) - kEvPadH * 2 - (cells[i][2].length ? 42 : 0);
        CGFloat mainW = MIN(InsightTextWidth(cells[i][1], valFont, 0), maxMain);
        InsightDrawText(cells[i][1], NSMakeRect(NSMinX(cell) + kEvPadH, NSMinY(cell) + kEvPadV + 15, mainW, 16),
                        valFont, PrimaryColor(), NSTextAlignmentLeft, NO, 0);
        if (cells[i][2].length) {
            InsightDrawText(cells[i][2], NSMakeRect(NSMinX(cell) + kEvPadH + mainW + 3, NSMinY(cell) + kEvPadV + 15, 60, 16),
                            [NSFont systemFontOfSize:9 weight:NSFontWeightMedium], SmallValueColor(), NSTextAlignmentLeft, NO, 0);
        }
    }

    // 贡献进程（左侧 2pt 竖线）66~88% 逐行浮现
    InsightSetAlpha([self revealAlphaFor:0.66 to:0.74]);
    InsightFillRound(NSMakeRect(kPanelPad, L.contribY, kContribBarW, L.contribH), 0,
                     [AccentColor() colorWithAlphaComponent:0.4]);
    CGFloat py = L.contribY;
    for (NSUInteger i = 0; i < _snapshot.topNames.count && i < 4; i++) {
        InsightSetAlpha([self revealAlphaFor:0.68 + i * 0.05 to:0.76 + i * 0.05]);
        NSString *v = (i < _snapshot.topValues.count) ? _snapshot.topValues[i] : @"";
        InsightDrawText(_snapshot.topNames[i], NSMakeRect(kPanelPad + kContribPadL, py + 3.0, inner - 90, 16),
                        [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium], ContribTextColor(), NSTextAlignmentLeft, NO, 0);
        InsightDrawText(v, NSMakeRect(W - kPanelPad - 80, py + 3.0, 80, 16), InsightMono(9.5, NSFontWeightSemibold),
                        ContribValueColor(), NSTextAlignmentRight, NO, 0);
        py += kContribRowH;
    }

    // ——— 底部按钮：打开活动监视器 / 忽略此指标 / 关闭（84~100% 浮现）———
    InsightSetAlpha([self revealAlphaFor:0.84 to:1.0]);
    NSRect open = [self openMonitorButtonRect];
    NSRect ign = [self ignoreButtonRect];
    NSRect cls = [self closeFooterButtonRect];
    InsightFillRound(open, kFootRadius, [AccentColor() colorWithAlphaComponent:0.18]);
    InsightStrokeRound(open, kFootRadius, [AccentColor() colorWithAlphaComponent:0.38], 0.5, NO);
    InsightDrawTextCentered(@"打开活动监视器", open, [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                            [NSColor colorWithSRGBRed:234/255.0 green:244/255.0 blue:255/255.0 alpha:1],
                            NSTextAlignmentCenter, 0);
    InsightFillRound(ign, kFootRadius, [NSColor colorWithWhite:1 alpha:0.05]);
    InsightStrokeRound(ign, kFootRadius, [NSColor colorWithWhite:1 alpha:0.1], 0.5, NO);
    InsightDrawTextCentered(@"忽略此指标", ign, [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium], FootTextColor(), NSTextAlignmentCenter, 0);
    InsightDrawTextCentered(@"关闭", cls, [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium], DimColor(), NSTextAlignmentCenter, 0);
    InsightSetAlpha(1.0);   // 恢复，别把 alpha 泄漏到下一帧
}

#pragma mark 点击

- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:[self closeFooterButtonRect] cursor:[NSCursor pointingHandCursor]];
    [self addCursorRect:[self openMonitorButtonRect] cursor:[NSCursor pointingHandCursor]];
    [self addCursorRect:[self ignoreButtonRect] cursor:[NSCursor pointingHandCursor]];
}

- (void)mouseDown:(NSEvent *)e {
    NSPoint p = [self convertPoint:[e locationInWindow] fromView:nil];
    if (NSMouseInRect(p, [self closeFooterButtonRect], self)) { if (self.onClose) self.onClose(); return; }
    if (NSMouseInRect(p, [self openMonitorButtonRect], self)) { if (self.onOpenMonitor) self.onOpenMonitor(); return; }
    if (NSMouseInRect(p, [self ignoreButtonRect], self)) { if (self.onIgnore) self.onIgnore(); return; }
}

@end
