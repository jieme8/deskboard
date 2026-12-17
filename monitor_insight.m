#import "monitor_insight.h"
#import "desk_art.h"

// 这一份的每个尺寸都对着 design/monitor-insight-v2/index.html 的 CSS 抄，
// 颜色走 palette/desk_art 那一套（跟着壁纸同温）。改了 demo 的 CSS，这里要跟着改 ——
// verify_monitor_ai 的源码闸盯着关键几个值。
const CGFloat kDeskInsightPanelWidth = 344.0;    // .diag width
static const CGFloat kPanelWidth = kDeskInsightPanelWidth;
static const CGFloat kPanelPad = 16.0;         // .diag padding
static const CGFloat kRadius = 20.0;           // .diag border-radius
static const CGFloat kHeroRadius = 13.0;       // .diag-hero border-radius
static const CGFloat kHeroPadV = 13.0;         // .diag-hero padding 13px 14px
static const CGFloat kHeroPadH = 14.0;
static const CGFloat kChipRadius = 9.0;        // .chip
static const CGFloat kChipHeight = 26.0;       // .chip padding 8px + 行高
static const CGFloat kChipGap = 7.0;           // .chips gap
static const CGFloat kFootRadius = 9.0;        // .diag-foot span
static const CGFloat kFootHeight = 28.0;       // .diag-foot span padding 9px + 10px 行高
static const CGFloat kContribRowH = 21.0;      // 「谁造成的」每行行高
static const CGFloat kContribBarW = 2.0;       // .contrib border-left 2px
static const CGFloat kContribPadL = 9.0;       // .contrib padding-left 9px
static const CGFloat kWhyRowH = 17.0;          // 「为什么这么说」每行行高
static const CGFloat kSectionLabelH = 13.0;    // 段标签行高

// —— 颜色：面板整体压在卡面同一块墨底上，文字一律走 palette 的冷色 ——
static NSColor *AIColor(void)    { return [NSColor colorWithSRGBRed:201/255.0 green:184/255.0 blue:255/255.0 alpha:1]; }
static NSColor *HairColor(void)  { return [DeskPaper() colorWithAlphaComponent:0.16]; }
static NSColor *PrimaryColor(void) { return DeskPaper(); }
static NSColor *PlainColor(void) { return [DeskPaper() colorWithAlphaComponent:0.86]; }
static NSColor *LabelColor(void) { return [DeskPaper() colorWithAlphaComponent:0.74]; }
static NSColor *DimColor(void)   { return DeskMuted(); }
static NSColor *ChipTextColor(void) { return [DeskPaper() colorWithAlphaComponent:0.92]; }
static NSColor *FootTextColor(void) { return [DeskPaper() colorWithAlphaComponent:0.82]; }
// 待办行字色（demo 的 .pending color:#8CA8C0，源码闸按这个字面串钉着）
static NSColor *PendingTextColor(void) { return [NSColor colorWithSRGBRed:140/255.0 green:168/255.0 blue:192/255.0 alpha:1]; }

// 药丸：demo 的 .pill.warn / .pill.crit / .pill.ok / .pill.unk
static void PillStyle(NSString *kind, NSColor **text, NSColor **bg, NSColor **border, BOOL *dashed) {
    *dashed = NO;
    if ([kind isEqualToString:@"warn"]) {
        *text = DeskGold();
        *bg = [DeskGold() colorWithAlphaComponent:0.14];
        *border = [DeskGold() colorWithAlphaComponent:0.32];
    } else if ([kind isEqualToString:@"crit"]) {
        *text = [NSColor colorWithSRGBRed:1.0 green:179/255.0 blue:179/255.0 alpha:1];
        *bg = [DeskWarn() colorWithAlphaComponent:0.16];
        *border = [DeskWarn() colorWithAlphaComponent:0.34];
    } else if ([kind isEqualToString:@"ok"]) {
        *text = [NSColor colorWithSRGBRed:166/255.0 green:235/255.0 blue:210/255.0 alpha:1];
        *bg = [NSColor colorWithSRGBRed:98/255.0 green:212/255.0 blue:152/255.0 alpha:0.12];
        *border = [NSColor colorWithSRGBRed:98/255.0 green:212/255.0 blue:152/255.0 alpha:0.30];
    } else {   // unk：虚线边
        *text = DimColor();
        *bg = [DeskPaper() colorWithAlphaComponent:0.05];
        *border = [DeskPaper() colorWithAlphaComponent:0.20];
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
    CGFloat whyY, whyRowsY, whyH;
    CGFloat whoY, whoHeadY, whoRowsY, whoRowsH;
    CGFloat actsY, chipsY, chipsH;
    CGFloat pendingY, pendingH;
    CGFloat footY, footH;
    CGFloat total;
} DeskInsightLayout;

@implementation DeskInsightPanelView {
    NSTimer *_revealTimer;     // 打字机
    CGFloat _revealProgress;   // 0~1，1 = 全显
}

- (BOOL)isFlipped { return YES; }

// 默认全显：preview_insight 的离屏渲染、verify 的裸视图都没有 window，
// 不会触发 startReveal —— 若进度默认 0，整块面板会被分层 alpha 画成空白。
- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) _revealProgress = 1.0;
    return self;
}

// 无边框的非 key 窗口，第一次点击会被窗口激活吃掉、根本送不到视图 ——
// 「关闭」按钮点了没反应就是这么来的（别删这行）。
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (void)setSnapshot:(DeskAlertSnapshot *)s {
    _snapshot = s;
    if (self.window) [self startReveal];
    [self setNeedsDisplay:YES];
}
- (void)setVerdict:(DeskAlertAIVerdict *)v {
    _verdict = v;
    if (v && self.window) [self startReveal];
    [self setNeedsDisplay:YES];
}
- (void)setPendingText:(NSString *)t { _pendingText = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setPendingNote:(NSString *)t { _pendingNote = [t copy]; [self setNeedsDisplay:YES]; }
- (void)setStampText:(NSString *)t { _stampText = [t copy]; [self setNeedsDisplay:YES]; }

#pragma mark 打字机

static const CFTimeInterval kRevealDuration = 2.2;
static const NSInteger kRevealSteps = 88;    // 40fps，顺滑又不白烧电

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

- (NSString *)headlineDrawn {
    NSString *full = [self headlineTextForVerify];
    CGFloat p = InsightFade(_revealProgress, 0.06, 0.26);
    return InsightRevealPrefix(full, (NSInteger)floor(p * full.length));
}
- (NSString *)plainDrawn {
    NSString *full = [self plainTextForVerify];
    CGFloat p = InsightFade(_revealProgress, 0.12, 0.36);
    return InsightRevealPrefix(full, (NSInteger)floor(p * full.length));
}
- (NSUInteger)chipsVisibleCount {
    NSUInteger total = [self adviceTextsForVerify].count;
    if (total == 0 || _revealProgress >= 1.0) return total;
    CGFloat p = InsightFade(_revealProgress, 0.62, 0.80);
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
    // 动作**永远**来自本地规则：只含查看 / 打开 / 忽略，不含结束进程。
    // 模型给不给建议都不用 —— 那条路上「退出它」「关掉进程」太容易混进来。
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

- (NSString *)meaningTextForVerify {
    if (!_snapshot) return @"";
    return DeskAlertMeaningText(DeskAlertMeaningFor(_snapshot));
}

- (NSArray<NSString *> *)whyTextsForVerify {
    if (!_snapshot) return @[];
    return DeskAlertWhyLines(_snapshot);
}

- (NSString *)whoTitleForVerify { return _snapshot ? DeskAlertWhoTitle(_snapshot) : @""; }
- (NSString *)whoDetailForVerify { return _snapshot ? DeskAlertWhoDetail(_snapshot) : @""; }

// 主动作：能归到一个 App 就直接打开它，归不了因才退回活动监视器。
- (BOOL)primaryOpensApp {
    return _snapshot.appName.length > 0 && !_snapshot.appSpreadOut && _snapshot.appPath.length > 0;
}

- (NSString *)primaryButtonTitleForVerify {
    if ([self primaryOpensApp]) {
        return [NSString stringWithFormat:@"打开 %@", _snapshot.appName];
    }
    return @"打开活动监视器";
}

- (NSColor *)accentColorForVerify { return DeskCyan(); }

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

- (NSUInteger)whoRowCount {
    if (!_snapshot) return 0;
    return MIN((NSUInteger)4, _snapshot.appProcNames.count);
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
    L.plainH = MIN(84.0, InsightTextHeight(plain, plainFont, heroTextW));
    L.heroY = L.headY + L.headH + 14.0;
    L.heroH = kHeroPadV + L.headlineH + 8.0 + L.plainH + 8.0 + 12.0 + kHeroPadV;

    // —— 为什么这么说：三行 ——
    L.whyY = L.heroY + L.heroH + 16.0;
    L.whyRowsY = L.whyY + kSectionLabelH + 8.0;
    L.whyH = [self whyTextsForVerify].count * kWhyRowH;

    // —— 谁造成的：App 名 + 占比 + 榜上进程 ——
    L.whoY = L.whyRowsY + L.whyH + 16.0;
    L.whoHeadY = L.whoY + kSectionLabelH + 8.0;
    L.whoRowsY = L.whoHeadY + 20.0 + 6.0;
    L.whoRowsH = [self whoRowCount] * kContribRowH;

    // —— 现在能做什么：chips ——
    L.actsY = L.whoRowsY + L.whoRowsH + 16.0;
    NSArray *chipRows = [self chipRowsWithWidth:inner];
    L.chipsY = L.actsY + kSectionLabelH + 8.0;
    L.chipsH = chipRows.count ? chipRows.count * (kChipHeight + kChipGap) - kChipGap : 0;

    L.pendingY = L.chipsY + L.chipsH + 12.0;
    L.pendingH = _pendingText.length ? 23.0 : 0;

    L.footY = L.pendingY + L.pendingH + (L.pendingH > 0 ? 4.0 : 16.0);
    L.footH = kFootHeight;
    L.total = L.footY + L.footH + kPanelPad;
    return L;
}

- (CGFloat)contentHeight { return [self insightLayout].total; }

#pragma mark 按钮位置

- (NSRect)openMonitorButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    // 两个按钮 flex:1 平分，「关闭」是 ghost（48pt 宽）
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad, L.footY, w, kFootHeight);
}

- (NSRect)ignoreButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad + w + 7.0, L.footY, w, kFootHeight);
}

- (NSRect)closeFooterButtonRect {
    CGFloat W = [self contentWidth];
    DeskInsightLayout L = [self insightLayout];
    CGFloat inner = W - kPanelPad * 2;
    CGFloat w = (inner - 7.0 - 48.0) / 2.0;
    return NSMakeRect(kPanelPad + w * 2.0 + 14.0, L.footY, 48.0, kFootHeight);
}

#pragma mark 画

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    InsightPrepareTextRendering();
    NSRect b = self.bounds;

    // 材质跟卡面同一块墨底：透而不盖，边缘一道发丝线。
    DeskDrawInkPlate(b, kRadius, 0.72, 0.18);

    CGFloat W = [self contentWidth];
    CGFloat inner = W - kPanelPad * 2;
    DeskInsightLayout L = [self insightLayout];
    BOOL aiState = (_verdict != nil);

    // ——— 头部：判定药丸 · 指标 · 档位药丸 · 置信度 · 时间 ———
    InsightSetAlpha([self revealAlphaFor:0.0 to:0.08]);
    CGFloat x = kPanelPad;
    NSString *meaning = [self meaningTextForVerify];
    if (meaning.length) {
        NSColor *pt, *pb, *pbd; BOOL dashed;
        PillStyle(DeskAlertMeaningPill(DeskAlertMeaningFor(_snapshot)), &pt, &pb, &pbd, &dashed);
        NSFont *pf = [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold];
        CGFloat pw = InsightTextWidth(meaning, pf, 0) + 14;
        NSRect pr = NSMakeRect(x, L.headY, pw, 15);
        InsightFillRound(pr, 5, pb);
        InsightStrokeRound(pr, 5, pbd, 0.5, dashed);
        InsightDrawTextCentered(meaning, pr, pf, pt, NSTextAlignmentCenter, 0);
        x += pw + 7.0;
    }

    NSFont *metricFont = InsightMono(9.5, NSFontWeightSemibold);
    NSString *metric = _snapshot.metricName ?: @"指标";
    CGFloat metricW = InsightTextWidth(metric, metricFont, 0.05 * 9.5);
    InsightDrawTextCentered(metric, NSMakeRect(x, L.headY, metricW + 2, 15), metricFont, LabelColor(),
                            NSTextAlignmentLeft, 0.05 * 9.5);
    x += metricW + 7.0;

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

    if (_stampText.length) {
        InsightDrawTextCentered(_stampText, NSMakeRect(W - kPanelPad - 60, L.headY, 60, 15),
                                InsightMono(8.5, NSFontWeightMedium), DimColor(), NSTextAlignmentRight, 0);
    }

    // ——— 结论块：模型态紫底，本地态青底 ———
    InsightSetAlpha([self revealAlphaFor:0.04 to:0.14]);
    NSRect hero = NSMakeRect(kPanelPad, L.heroY, inner, L.heroH);
    if (aiState) {
        InsightFillRound(hero, kHeroRadius, [AIColor() colorWithAlphaComponent:0.08]);
        InsightStrokeRound(hero, kHeroRadius, [AIColor() colorWithAlphaComponent:0.24], 0.5, NO);
    } else {
        InsightFillRound(hero, kHeroRadius, [DeskCyan() colorWithAlphaComponent:0.07]);
        InsightStrokeRound(hero, kHeroRadius, [DeskCyan() colorWithAlphaComponent:0.20], 0.5, NO);
    }
    CGFloat ty = L.heroY + kHeroPadV;
    InsightDrawText([self headlineDrawn], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, L.headlineH),
                    [NSFont systemFontOfSize:14.5 weight:NSFontWeightSemibold], PrimaryColor(),
                    NSTextAlignmentLeft, YES, 0);
    ty += L.headlineH + 8.0;
    InsightDrawText([self plainDrawn], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, L.plainH),
                    [NSFont systemFontOfSize:11.5 weight:NSFontWeightMedium], PlainColor(), NSTextAlignmentLeft, YES, 0);
    ty += L.plainH + 8.0;
    InsightSetAlpha([self revealAlphaFor:0.32 to:0.40]);
    InsightDrawText([self sourceTextForVerify], NSMakeRect(kPanelPad + kHeroPadH, ty, inner - kHeroPadH * 2, 12),
                    InsightMono(8.5, NSFontWeightMedium), DimColor(), NSTextAlignmentLeft, NO, 0);

    // ——— 为什么这么说：三行，数字全部本地渲染 ———
    InsightSetAlpha([self revealAlphaFor:0.38 to:0.46]);
    InsightFillRound(NSMakeRect(kPanelPad, L.whyY, inner, 0.5), 0, HairColor());
    InsightDrawText(@"为什么这么说", NSMakeRect(kPanelPad, L.whyY + 4, inner, kSectionLabelH),
                    InsightMono(8.5, NSFontWeightSemibold), DimColor(), NSTextAlignmentLeft, NO, 0.04 * 8.5);
    NSArray<NSString *> *why = [self whyTextsForVerify];
    for (NSUInteger i = 0; i < why.count; i++) {
        InsightSetAlpha([self revealAlphaFor:0.40 + i * 0.04 to:0.48 + i * 0.04]);
        CGFloat ry = L.whyRowsY + i * kWhyRowH;
        // 每行前面一颗小点，三行一眼能对上「持续 / 来源 / 走势」
        [[DeskCyan() colorWithAlphaComponent:0.55] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kPanelPad + 1, ry + 6, 3.5, 3.5)] fill];
        InsightDrawTextCentered(why[i], NSMakeRect(kPanelPad + 11, ry, inner - 11, kWhyRowH),
                                [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                                PlainColor(), NSTextAlignmentLeft, 0);
    }

    // ——— 谁造成的：App 归因（主进程 + Helper 算一个 App）———
    InsightSetAlpha([self revealAlphaFor:0.50 to:0.58]);
    InsightFillRound(NSMakeRect(kPanelPad, L.whoY, inner, 0.5), 0, HairColor());
    InsightDrawText(@"谁造成的", NSMakeRect(kPanelPad, L.whoY + 4, inner, kSectionLabelH),
                    InsightMono(8.5, NSFontWeightSemibold), DimColor(), NSTextAlignmentLeft, NO, 0.04 * 8.5);
    InsightDrawTextCentered([self whoTitleForVerify], NSMakeRect(kPanelPad, L.whoHeadY, inner - 140, 20),
                            [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], PrimaryColor(),
                            NSTextAlignmentLeft, 0);
    InsightDrawTextCentered([self whoDetailForVerify], NSMakeRect(W - kPanelPad - 140, L.whoHeadY, 140, 20),
                            InsightMono(9.5, NSFontWeightMedium), DimColor(), NSTextAlignmentRight, 0);

    NSUInteger rows = [self whoRowCount];
    if (rows) {
        InsightSetAlpha([self revealAlphaFor:0.56 to:0.64]);
        InsightFillRound(NSMakeRect(kPanelPad, L.whoRowsY, kContribBarW, L.whoRowsH), 0,
                         [DeskCyan() colorWithAlphaComponent:0.45]);
    }
    for (NSUInteger i = 0; i < rows; i++) {
        InsightSetAlpha([self revealAlphaFor:0.58 + i * 0.04 to:0.66 + i * 0.04]);
        CGFloat py = L.whoRowsY + i * kContribRowH;
        NSString *v = (i < _snapshot.appProcValues.count) ? _snapshot.appProcValues[i] : @"";
        InsightDrawText(_snapshot.appProcNames[i], NSMakeRect(kPanelPad + kContribPadL, py + 2.0, inner - 90, 17),
                        [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium], PlainColor(),
                        NSTextAlignmentLeft, NO, 0);
        InsightDrawText(v, NSMakeRect(W - kPanelPad - 80, py + 2.0, 80, 17), InsightMono(9.5, NSFontWeightSemibold),
                        PrimaryColor(), NSTextAlignmentRight, NO, 0);
    }

    // ——— 现在能做什么：只给查看 / 打开 / 忽略 ———
    InsightSetAlpha([self revealAlphaFor:0.62 to:0.70]);
    InsightFillRound(NSMakeRect(kPanelPad, L.actsY, inner, 0.5), 0, HairColor());
    InsightDrawText(@"现在能做什么", NSMakeRect(kPanelPad, L.actsY + 4, inner, kSectionLabelH),
                    InsightMono(8.5, NSFontWeightSemibold), DimColor(), NSTextAlignmentLeft, NO, 0.04 * 8.5);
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
                InsightFillRound(cr, kChipRadius, [DeskCyan() colorWithAlphaComponent:0.09]);
                InsightStrokeRound(cr, kChipRadius, [DeskCyan() colorWithAlphaComponent:0.24], 0.5, NO);
                InsightDrawTextCentered(s, cr, chipFont, ChipTextColor(), NSTextAlignmentCenter, 0);
            }
            cx += w + kChipGap;
        }
        cy += kChipHeight + kChipGap;
    }

    // ——— 待办行（模型在路上 / 没回来说清楚）———
    if (_pendingText.length) {
        InsightSetAlpha([self revealAlphaFor:0.70 to:0.78]);
        CGFloat dotY = L.pendingY + 9;
        [[AIColor() colorWithAlphaComponent:0.9] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kPanelPad, dotY, 5, 5)] fill];
        InsightDrawTextCentered(_pendingText, NSMakeRect(kPanelPad + 12, L.pendingY, inner - 122, 23),
                                [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                                PendingTextColor(), NSTextAlignmentLeft, 0);
        if (_pendingNote.length) {
            InsightDrawTextCentered(_pendingNote, NSMakeRect(W - kPanelPad - 104, L.pendingY, 104, 23),
                                    InsightMono(8.5, NSFontWeightMedium), DimColor(), NSTextAlignmentRight, 0);
        }
    }

    // ——— 底部按钮：主动作 / 忽略此指标 / 关闭 ———
    InsightSetAlpha([self revealAlphaFor:0.84 to:1.0]);
    NSRect open = [self openMonitorButtonRect];
    NSRect ign = [self ignoreButtonRect];
    NSRect cls = [self closeFooterButtonRect];
    InsightFillRound(open, kFootRadius, [DeskCyan() colorWithAlphaComponent:0.18]);
    InsightStrokeRound(open, kFootRadius, [DeskCyan() colorWithAlphaComponent:0.40], 0.5, NO);
    InsightDrawTextCentered([self primaryButtonTitleForVerify], open,
                            [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                            PrimaryColor(), NSTextAlignmentCenter, 0);
    InsightFillRound(ign, kFootRadius, [DeskPaper() colorWithAlphaComponent:0.05]);
    InsightStrokeRound(ign, kFootRadius, [DeskPaper() colorWithAlphaComponent:0.12], 0.5, NO);
    InsightDrawTextCentered(@"忽略此指标", ign, [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                            FootTextColor(), NSTextAlignmentCenter, 0);
    InsightDrawTextCentered(@"关闭", cls, [NSFont systemFontOfSize:10.5 weight:NSFontWeightMedium],
                            DimColor(), NSTextAlignmentCenter, 0);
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
    if (NSMouseInRect(p, [self openMonitorButtonRect], self)) {
        if ([self primaryOpensApp] && self.onOpenApp) { self.onOpenApp(); return; }
        if (self.onOpenMonitor) self.onOpenMonitor();
        return;
    }
    if (NSMouseInRect(p, [self ignoreButtonRect], self)) { if (self.onIgnore) self.onIgnore(); return; }
}

@end
