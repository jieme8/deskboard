#import "disk_popup.h"
#import "backdrop.h"
#import "desk_art.h"

const NSSize kDiskPopupSize = { 430.0, 704.0 };

static const CGFloat kPad = 20.0;
static const CGFloat kRowGap = 7.0;
static const CGFloat kRowHeight = 58.0;
static const CGFloat kExpandedRowHeight = 132.0;
static const CGFloat kGrowthRowHeight = 64.0;
static const CGFloat kFooterHeight = 62.0;

static NSDictionary *PopupAttrs(NSFont *font, NSColor *color, BOOL shadow) {
    (void)shadow;
    return [DeskDiskPopupView textAttributesForFont:font color:color];
}

static void PopupDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                          BOOL shadow, NSTextAlignment align, BOOL wrap) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = wrap ? NSLineBreakByWordWrapping : NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [PopupAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

static NSRect PopupCenteredTextRect(NSRect rect, NSFont *font) {
    CGFloat lineHeight = font.ascender - font.descender + font.leading;
    return NSMakeRect(NSMinX(rect), NSMidY(rect) - lineHeight / 2.0, NSWidth(rect), lineHeight);
}

static NSFont *PopupMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}

static NSBezierPath *PopupRoundRect(NSRect rect, CGFloat radius) {
    return [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
}

static void PopupFillRound(NSRect rect, CGFloat radius, NSColor *color) {
    [color setFill];
    [PopupRoundRect(rect, radius) fill];
}

static void PopupStrokeRound(NSRect rect, CGFloat radius, NSColor *color, CGFloat width) {
    [color setStroke];
    NSBezierPath *p = PopupRoundRect(rect, radius);
    p.lineWidth = width;
    [p stroke];
}

static NSColor *PopupLevelColor(DeskPalette p, DeskDiskLevel level) {
    switch (level) {
        case DeskDiskLevelClean: return p.down;
        case DeskDiskLevelConfirm: return p.high;
        case DeskDiskLevelKeep: return p.unknown;
        case DeskDiskLevelUnknown:
        default: return p.unknown;
    }
}

static CGFloat PopupOverlapArea(NSRect a, NSRect b) {
    if (!NSIntersectsRect(a, b)) return 0;
    NSRect i = NSIntersectionRect(a, b);
    return NSWidth(i) * NSHeight(i);
}

static NSString *PopupDateLabel(NSTimeInterval t) {
    if (t <= 0) return @"时间未知";
    NSDate *d = [NSDate dateWithTimeIntervalSinceReferenceDate:t];
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
    if ([d timeIntervalSinceNow] < -6 * 86400) {
        f.dateFormat = @"yyyy-MM-dd";
    } else {
        f.dateFormat = @"MM-dd";
    }
    return [f stringFromDate:d];
}

NSRect DeskDiskPopupRect(NSRect card, NSSize panel, NSRect visible,
                         NSArray<NSValue *> *obstacles) {
    if (panel.width <= 0 || panel.height <= 0) return NSZeroRect;
    panel.width = MIN(panel.width, NSWidth(visible));
    panel.height = MIN(panel.height, NSHeight(visible));

    CGFloat topY = NSMaxY(card) - panel.height;
    CGFloat midX = NSMidX(card) - panel.width / 2.0;
    NSRect candidates[] = {
        NSMakeRect(NSMaxX(card) + 14.0, topY, panel.width, panel.height),
        NSMakeRect(NSMinX(card) - 14.0 - panel.width, topY, panel.width, panel.height),
        NSMakeRect(midX, NSMinY(card) - 14.0 - panel.height, panel.width, panel.height),
        NSMakeRect(midX, NSMaxY(card) + 14.0, panel.width, panel.height),
        NSMakeRect(NSMinX(visible) + 8.0, NSMaxY(visible) - panel.height - 8.0, panel.width, panel.height),
        NSMakeRect(NSMaxX(visible) - panel.width - 8.0, NSMaxY(visible) - panel.height - 8.0, panel.width, panel.height),
        NSMakeRect(NSMinX(visible) + 8.0, NSMinY(visible) + 8.0, panel.width, panel.height),
        NSMakeRect(NSMaxX(visible) - panel.width - 8.0, NSMinY(visible) + 8.0, panel.width, panel.height),
    };

    NSRect best = NSZeroRect;
    CGFloat bestScore = DBL_MAX;
    for (NSUInteger i = 0; i < sizeof(candidates) / sizeof(candidates[0]); i++) {
        NSRect r = candidates[i];
        r.origin.x = MAX(NSMinX(visible), MIN(r.origin.x, NSMaxX(visible) - panel.width));
        r.origin.y = MAX(NSMinY(visible), MIN(r.origin.y, NSMaxY(visible) - panel.height));
        CGFloat score = PopupOverlapArea(r, card) * 100.0;
        for (NSValue *value in obstacles) score += PopupOverlapArea(r, value.rectValue);
        score += i * 0.01;
        if (score < bestScore) {
            bestScore = score;
            best = r;
        }
    }
    return best;
}

@interface DeskDiskPopupView () {
    NSArray<DeskDiskVerdict *> *_rows;
    NSImage *_wallpaper;
    NSRect _wallpaperRect;
}
@end

@implementation DeskDiskPopupView

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _plainMode = YES;
        _expandedIndex = -1;
        _rows = @[];
    }
    return self;
}

+ (NSSize)size { return kDiskPopupSize; }

+ (NSDictionary *)textAttributesForFont:(NSFont *)font color:(NSColor *)color {
    return @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color };
}

+ (NSSize)sizeForVisibleFrame:(NSRect)visible {
    CGFloat w = MIN(kDiskPopupSize.width, MAX(280.0, NSWidth(visible) - 32.0));
    CGFloat h = MIN(kDiskPopupSize.height, MAX(520.0, NSHeight(visible) - 32.0));
    return NSMakeSize(MIN(w, NSWidth(visible)), MIN(h, NSHeight(visible)));
}

+ (NSRect)popupRectForCard:(NSRect)card panel:(NSSize)panel
                   visible:(NSRect)visible obstacles:(NSArray<NSValue *> *)obstacles {
    return DeskDiskPopupRect(card, panel, visible, obstacles);
}

- (NSSize)sizeForContent { return self.bounds.size; }

- (NSImage *)sampledWallpaper {
    if (NSEqualRects(self.screenRect, NSZeroRect)) return _wallpaper;
    if (_wallpaper && NSEqualRects(_wallpaperRect, self.screenRect)) return _wallpaper;
    NSImage *img = [[DeskBackdrop shared] imageForRect:self.screenRect blur:4.0 saturation:1.12 brightness:0.0];
    if (!img) return _wallpaper;
    _wallpaper = img;
    _wallpaperRect = self.screenRect;
    return img;
}

- (void)setModel:(DeskDiskViewModel *)model {
    _model = model;
    [self reloadRows];
    [self setNeedsDisplay:YES];
}

- (void)setTab:(NSInteger)tab {
    if (_tab == tab) return;
    _tab = tab;
    _expandedIndex = -1;
    _scrollOffset = 0;
    [self reloadRows];
    [self setNeedsDisplay:YES];
}

- (void)setPlainMode:(BOOL)plainMode {
    if (_plainMode == plainMode) return;
    _plainMode = plainMode;
    [self setNeedsDisplay:YES];
}

- (void)setExpandedIndex:(NSInteger)expandedIndex {
    NSInteger max = self.tab == 0 ? (NSInteger)_rows.count - 1 : -1;
    if (expandedIndex < -1) expandedIndex = -1;
    if (expandedIndex > max) expandedIndex = max;
    if (_expandedIndex == expandedIndex) return;
    _expandedIndex = expandedIndex;
    [self clampScroll];
    [self setNeedsDisplay:YES];
}

- (void)setScrollOffset:(CGFloat)scrollOffset {
    _scrollOffset = scrollOffset;
    [self clampScroll];
    [self setNeedsDisplay:YES];
}

- (void)clampScroll {
    CGFloat max = [self maxScrollOffset];
    _scrollOffset = MAX(0.0, MIN(_scrollOffset, max));
}

- (void)reloadRows {
    NSArray *source = self.tab == 1 ? (self.model.growthVerdicts ?: @[])
                                    : (self.model.verdicts ?: @[]);
    NSArray *effective = DeskDiskEffectiveItems(source);
    if (self.tab == 1) {
        effective = [effective sortedArrayUsingComparator:^NSComparisonResult(DeskDiskVerdict *a, DeskDiskVerdict *b) {
            double aa = fabs(a.deltaBytes), bb = fabs(b.deltaBytes);
            if (aa > bb) return NSOrderedAscending;
            if (aa < bb) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    } else {
        effective = [effective sortedArrayUsingComparator:^NSComparisonResult(DeskDiskVerdict *a, DeskDiskVerdict *b) {
            if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
            if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
            return NSOrderedSame;
        }];
    }
    _rows = effective;
    if (_expandedIndex >= (NSInteger)_rows.count) _expandedIndex = -1;
    [self clampScroll];
}

- (NSArray<DeskDiskVerdict *> *)currentRows { return _rows; }

- (CGFloat)rowHeightAtIndex:(NSInteger)index {
    if (self.tab == 1) return kGrowthRowHeight;
    return index == _expandedIndex ? kExpandedRowHeight : kRowHeight;
}

- (CGFloat)rowYAtIndex:(NSInteger)index {
    CGFloat y = 0;
    for (NSInteger i = 0; i < index; i++) y += [self rowHeightAtIndex:i] + kRowGap;
    return y;
}

- (CGFloat)rowsContentHeight {
    if (!_rows.count) return 0;
    CGFloat h = 0;
    for (NSInteger i = 0; i < (NSInteger)_rows.count; i++) h += [self rowHeightAtIndex:i];
    h += (_rows.count - 1) * kRowGap;
    return h;
}

- (NSRect)listRect {
    CGFloat top = self.tab == 1 ? 366.0 : 308.0;
    CGFloat bottom = NSMaxY(self.bounds) - kFooterHeight;
    return NSMakeRect(kPad, top, NSWidth(self.bounds) - 2 * kPad, MAX(0, bottom - top));
}

- (CGFloat)maxScrollOffset {
    return MAX(0, [self rowsContentHeight] - NSHeight([self listRect]));
}

- (NSRect)itemRectAtIndex:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)_rows.count) return NSZeroRect;
    NSRect list = [self listRect];
    return NSMakeRect(NSMinX(list), NSMinY(list) + [self rowYAtIndex:index] - _scrollOffset,
                      NSWidth(list), [self rowHeightAtIndex:index]);
}

- (NSRect)tagRectForItemAtIndex:(NSInteger)index {
    NSRect item = [self itemRectAtIndex:index];
    if (NSHeight(item) < 1) return NSZeroRect;
    return NSMakeRect(NSMinX(item) + 15, NSMinY(item) + 30, 38, 17);
}

- (NSRect)tagTextRectForItemAtIndex:(NSInteger)index {
    NSFont *font = [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold];
    return PopupCenteredTextRect([self tagRectForItemAtIndex:index], font);
}

- (void)toggleItemAtIndex:(NSInteger)index {
    if (self.tab != 0 || index < 0 || index >= (NSInteger)_rows.count) return;
    self.expandedIndex = self.expandedIndex == index ? -1 : index;
}

- (NSRect)closeButtonRect {
    return NSMakeRect(NSMaxX(self.bounds) - kPad - 28, 18, 28, 28);
}

- (NSRect)tabRectAtIndex:(NSInteger)index {
    CGFloat w = (NSWidth(self.bounds) - 2 * kPad - 6) / 2.0;
    return NSMakeRect(kPad + 3 + index * (w + 0), 226, w, 29);
}

- (NSRect)modeButtonRectAtIndex:(NSInteger)index {
    CGFloat right = NSMaxX(self.bounds) - kPad;
    CGFloat w = 44;
    return NSMakeRect(right - w * 2 - 2 + index * (w + 2), 275, w, 25);
}

- (NSRect)modeTextRectAtIndex:(NSInteger)index {
    NSFont *font = [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold];
    return PopupCenteredTextRect([self modeButtonRectAtIndex:index], font);
}

- (NSRect)authorizeButtonRect {
    CGFloat right = NSMaxX(self.bounds) - kPad;
    return NSMakeRect(right - 58, NSMaxY(self.bounds) - 39, 58, 22);
}

- (NSRect)finderButtonRectForItemAtIndex:(NSInteger)index {
    NSRect item = [self itemRectAtIndex:index];
    if (NSHeight(item) < 100) return NSZeroRect;
    return NSMakeRect(NSMinX(item) + 15, NSMaxY(item) - 31, 92, 24);
}

- (NSRect)copyButtonRectForItemAtIndex:(NSInteger)index {
    NSRect item = [self itemRectAtIndex:index];
    if (NSHeight(item) < 100) return NSZeroRect;
    return NSMakeRect(NSMinX(item) + 113, NSMaxY(item) - 31, 66, 24);
}

- (NSRect)finderTextRectForItemAtIndex:(NSInteger)index {
    NSFont *font = [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold];
    return PopupCenteredTextRect([self finderButtonRectForItemAtIndex:index], font);
}

- (NSRect)copyTextRectForItemAtIndex:(NSInteger)index {
    NSFont *font = [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold];
    return PopupCenteredTextRect([self copyButtonRectForItemAtIndex:index], font);
}

- (NSInteger)itemIndexAtPoint:(NSPoint)p {
    NSRect list = [self listRect];
    if (!NSPointInRect(p, list)) return -1;
    CGFloat contentY = p.y - NSMinY(list) + _scrollOffset;
    CGFloat y = 0;
    for (NSInteger i = 0; i < (NSInteger)_rows.count; i++) {
        CGFloat h = [self rowHeightAtIndex:i];
        if (contentY >= y && contentY <= y + h) return i;
        y += h + kRowGap;
    }
    return -1;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(p, [self closeButtonRect])) {
        if (self.onClose) self.onClose();
        return;
    }
    for (NSInteger i = 0; i < 2; i++) {
        if (NSPointInRect(p, [self tabRectAtIndex:i])) {
            if (i != self.tab) {
                self.tab = i;
                if (self.onTabChanged) self.onTabChanged(i);
            }
            return;
        }
    }
    if (self.tab == 0) {
        for (NSInteger i = 0; i < 2; i++) {
            if (NSPointInRect(p, [self modeButtonRectAtIndex:i])) {
                BOOL plain = i == 0;
                if (plain != self.plainMode) {
                    self.plainMode = plain;
                    if (self.onModeChanged) self.onModeChanged(plain);
                }
                return;
            }
        }
    }
    if (self.model.restrictedCount > 0 && NSPointInRect(p, [self authorizeButtonRect])) {
        if (self.onRequestFullDiskAccess) self.onRequestFullDiskAccess();
        return;
    }
    NSInteger index = [self itemIndexAtPoint:p];
    if (index < 0) return;
    if (index == _expandedIndex) {
        if (NSPointInRect(p, [self finderButtonRectForItemAtIndex:index])) {
            if (self.onShowInFinder) self.onShowInFinder(_rows[(NSUInteger)index].path ?: @"");
            return;
        }
        if (NSPointInRect(p, [self copyButtonRectForItemAtIndex:index])) {
            if (self.onCopyPath) self.onCopyPath(_rows[(NSUInteger)index].path ?: @"");
            return;
        }
    }
    [self toggleItemAtIndex:index];
}

- (void)scrollWheel:(NSEvent *)event {
    if (!NSPointInRect([self convertPoint:event.locationInWindow fromView:nil], [self listRect])) return;
    CGFloat delta = event.scrollingDeltaY;
    if (event.hasPreciseScrollingDeltas) {
        self.scrollOffset = _scrollOffset - delta;
    } else {
        self.scrollOffset = _scrollOffset - delta * 18.0;
    }
}

- (void)resetCursorRects {
    [super resetCursorRects];
    [self addCursorRect:[self closeButtonRect] cursor:[NSCursor pointingHandCursor]];
    [self addCursorRect:[self authorizeButtonRect] cursor:[NSCursor pointingHandCursor]];
    for (NSInteger i = 0; i < 2; i++) {
        [self addCursorRect:[self tabRectAtIndex:i] cursor:[NSCursor pointingHandCursor]];
        if (self.tab == 0) [self addCursorRect:[self modeButtonRectAtIndex:i] cursor:[NSCursor pointingHandCursor]];
    }
    for (NSInteger i = 0; i < (NSInteger)_rows.count; i++) {
        NSRect r = [self itemRectAtIndex:i];
        if (NSIntersectsRect(r, [self listRect])) {
            [self addCursorRect:r cursor:[NSCursor pointingHandCursor]];
        }
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    DeskSetDrawStyle(self.style);
    NSRect b = self.bounds;
    if (self.style == DeskStyleMacGlass) {
        DeskDrawPlateMacGlass(b, [self sampledWallpaper], 20.0);
    }
    PopupFillRound(b, 20.0, [DeskInk() colorWithAlphaComponent:0.985]);
    PopupStrokeRound(NSInsetRect(b, 0.5, 0.5), 20.0, [NSColor colorWithWhite:1 alpha:0.16], 0.5);

    DeskPalette p = DeskPaletteFor(self.style, DeskViewIsDark(self));
    NSColor *primary = p.primary;
    NSColor *label = [p.label colorWithAlphaComponent:0.9];
    NSColor *muted = [p.footer colorWithAlphaComponent:0.72];

    // 标题左侧 accent 标记：纯绘制，不占用任何命中区
    PopupFillRound(NSMakeRect(kPad, 26, 8, 8), 2, p.accent);
    PopupDrawText(@"磁盘占用", NSMakeRect(kPad + 18, 19, 180, 22),
                  [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold], primary, YES, NSTextAlignmentLeft, NO);
    PopupDrawText([NSString stringWithFormat:@"%@ · %@", self.model.volumeName ?: @"Macintosh HD",
                   self.model.statusText ?: @"尚未扫描"],
                  NSMakeRect(kPad + 18, 43, 260, 12), PopupMono(9, NSFontWeightRegular),
                  [p.label colorWithAlphaComponent:0.72], YES, NSTextAlignmentLeft, NO);
    NSRect close = [self closeButtonRect];
    PopupFillRound(close, 8, [NSColor colorWithWhite:1 alpha:0.06]);
    PopupStrokeRound(close, 8, [NSColor colorWithWhite:1 alpha:0.14], 0.5);
    PopupDrawText(@"×", NSMakeRect(NSMinX(close), NSMinY(close) + 3, NSWidth(close), 20),
                  [NSFont systemFontOfSize:15 weight:NSFontWeightRegular], label, YES, NSTextAlignmentCenter, NO);

    NSRect hero = NSMakeRect(kPad, 64, NSWidth(b) - 2 * kPad, 78);
    PopupFillRound(hero, 13, [p.accent colorWithAlphaComponent:0.095]);
    PopupStrokeRound(hero, 13, [p.accent colorWithAlphaComponent:0.24], 0.5);
    PopupFillRound(NSMakeRect(NSMinX(hero) + 0.5, NSMinY(hero) + 0.5, NSWidth(hero) - 1, 18), 12,
                   [NSColor colorWithWhite:1 alpha:0.028]);
    PopupDrawText(@"剩余空间", NSMakeRect(NSMinX(hero) + 15, NSMinY(hero) + 12, 100, 12),
                  [NSFont systemFontOfSize:9.5], [p.footer colorWithAlphaComponent:0.8], YES, NSTextAlignmentLeft, NO);
    PopupDrawText([self capacityTextForVerify], NSMakeRect(NSMinX(hero) + 15, NSMinY(hero) + 28, 190, 30),
                  PopupMono(29, NSFontWeightSemibold), primary, YES, NSTextAlignmentLeft, NO);
    PopupDrawText([NSString stringWithFormat:@"已用 %@ / %@",
                   DeskDiskFormatBytes(self.model.usedBytes), DeskDiskFormatBytes(self.model.totalBytes)],
                  NSMakeRect(NSMaxX(hero) - 158, NSMinY(hero) + 15, 143, 12), PopupMono(8.5, NSFontWeightRegular),
                  muted, YES, NSTextAlignmentRight, NO);
    CGFloat pct = self.model.totalBytes > 0 ? self.model.usedBytes / self.model.totalBytes : 0;
    PopupDrawText([NSString stringWithFormat:@"%.0f%% 已用", pct * 100],
                  NSMakeRect(NSMaxX(hero) - 158, NSMinY(hero) + 32, 143, 14), PopupMono(11, NSFontWeightSemibold),
                  p.accent, YES, NSTextAlignmentRight, NO);
    NSRect bar = NSMakeRect(NSMinX(hero) + 15, NSMaxY(hero) - 13, NSWidth(hero) - 30, 6);
    PopupFillRound(bar, 3, [NSColor colorWithWhite:1 alpha:0.13]);
    NSRect fillBar = NSMakeRect(NSMinX(bar), NSMinY(bar), NSWidth(bar) * MAX(0, MIN(1, pct)), NSHeight(bar));
    if (NSWidth(fillBar) > 1) {
        NSGraphicsContext *ctx = [NSGraphicsContext currentContext];
        [ctx saveGraphicsState];
        [PopupRoundRect(fillBar, 3) addClip];
        NSColor *accentHi = [p.accent blendedColorWithFraction:0.35 ofColor:[NSColor whiteColor]];
        NSGradient *grad = [[NSGradient alloc] initWithStartingColor:[p.accent colorWithAlphaComponent:0.78]
                                                         endingColor:accentHi];
        [grad drawInRect:fillBar angle:0];
        [ctx restoreGraphicsState];
    }

    NSArray<NSString *> *tiers = [self tierTextsForVerify];
    DeskDiskLevel levels[] = { DeskDiskLevelClean, DeskDiskLevelConfirm, DeskDiskLevelKeep };
    NSArray<NSString *> *names = @[@"可清理", @"需确认", @"勿动"];
    CGFloat tierW = (NSWidth(b) - 2 * kPad - 16) / 3.0;
    for (NSInteger i = 0; i < 3; i++) {
        NSRect r = NSMakeRect(kPad + i * (tierW + 8), 154, tierW, 58);
        NSColor *tone = PopupLevelColor(p, levels[i]);
        PopupFillRound(r, 10, [NSColor colorWithWhite:1 alpha:0.055]);
        PopupFillRound(r, 10, [tone colorWithAlphaComponent:0.035]);
        PopupStrokeRound(r, 10, [NSColor colorWithWhite:1 alpha:0.12], 0.5);
        PopupFillRound(NSMakeRect(NSMinX(r), NSMinY(r) + 9, 3, NSHeight(r) - 18), 1.5, tone);
        PopupDrawText(names[i], NSMakeRect(NSMinX(r) + 11, NSMinY(r) + 10, NSWidth(r) - 19, 12),
                      [NSFont systemFontOfSize:9.5], label, YES, NSTextAlignmentLeft, NO);
        PopupDrawText(tiers[i], NSMakeRect(NSMinX(r) + 11, NSMinY(r) + 28, NSWidth(r) - 19, 20),
                      PopupMono(17, NSFontWeightSemibold), primary, YES, NSTextAlignmentLeft, NO);
    }

    NSRect tabs = NSMakeRect(kPad, 224, NSWidth(b) - 2 * kPad, 35);
    PopupFillRound(tabs, 10, [NSColor colorWithWhite:0 alpha:0.24]);
    PopupStrokeRound(tabs, 10, [NSColor colorWithWhite:1 alpha:0.09], 0.5);
    NSArray<NSString *> *tabNames = @[@"现在占用", @"最近增长"];
    for (NSInteger i = 0; i < 2; i++) {
        NSRect tr = [self tabRectAtIndex:i];
        if (i == self.tab) {
            PopupFillRound(NSInsetRect(tr, 0, 1), 7, [p.accent colorWithAlphaComponent:0.22]);
            PopupFillRound(tr, 7, [p.accent colorWithAlphaComponent:0.94]);
        }
        PopupDrawText(tabNames[i], NSMakeRect(NSMinX(tr), NSMinY(tr) + 7, NSWidth(tr), 15),
                      [NSFont systemFontOfSize:10.5 weight:i == self.tab ? NSFontWeightSemibold : NSFontWeightRegular],
                      i == self.tab ? [NSColor colorWithSRGBRed:0.06 green:0.12 blue:0.18 alpha:1]
                                    : [p.label colorWithAlphaComponent:0.6],
                      YES, NSTextAlignmentCenter, NO);
    }

    if (self.tab == 0) {
        PopupDrawText(@"主要占用", NSMakeRect(kPad, 275, 100, 17),
                      [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold], primary, YES, NSTextAlignmentLeft, NO);
        PopupDrawText([NSString stringWithFormat:@"按体积排序 · %ld 条", (long)_rows.count],
                      NSMakeRect(kPad + 68, 278, 150, 12), PopupMono(8, NSFontWeightRegular), muted, YES,
                      NSTextAlignmentLeft, NO);
        for (NSInteger i = 0; i < 2; i++) {
            NSRect mr = [self modeButtonRectAtIndex:i];
            BOOL selected = i == (self.plainMode ? 0 : 1);
            if (selected) {
                PopupFillRound(mr, 7, [p.accent colorWithAlphaComponent:0.16]);
                PopupStrokeRound(mr, 7, [p.accent colorWithAlphaComponent:0.34], 0.5);
            }
            PopupDrawText(i == 0 ? @"说人话" : @"看技术", [self modeTextRectAtIndex:i],
                          [NSFont systemFontOfSize:9 weight:selected ? NSFontWeightSemibold : NSFontWeightRegular],
                          selected ? p.accent : [p.label colorWithAlphaComponent:0.82], YES,
                          NSTextAlignmentCenter, NO);
        }
    } else {
        PopupDrawText(@"增长来源", NSMakeRect(kPad, 334, 100, 16),
                      [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold], primary, YES, NSTextAlignmentLeft, NO);
        PopupDrawText(self.model.baselineLabel ?: @"与上次扫描比", NSMakeRect(kPad + 66, 336, 220, 12),
                      PopupMono(8, NSFontWeightRegular), muted, YES, NSTextAlignmentLeft, NO);
    }

    if (self.tab == 1) {
        NSRect hero = NSMakeRect(kPad, 270, NSWidth(b) - 2 * kPad, 54);
        PopupFillRound(hero, 11, [p.down colorWithAlphaComponent:0.08]);
        PopupStrokeRound(hero, 11, [p.down colorWithAlphaComponent:0.2], 0.5);
        PopupDrawText(@"比上次扫描多出", NSMakeRect(NSMinX(hero) + 13, NSMinY(hero) + 10, 130, 12),
                      [NSFont systemFontOfSize:8.5], [p.down colorWithAlphaComponent:0.75], YES, NSTextAlignmentLeft, NO);
        PopupDrawText(DeskDiskFormatDelta(self.model.deltaBytes), NSMakeRect(NSMinX(hero) + 13, NSMinY(hero) + 25, 150, 22),
                      PopupMono(21, NSFontWeightSemibold), p.down, YES, NSTextAlignmentLeft, NO);
        PopupDrawText(self.model.growthSummary ?: @"与上次扫描比没什么变化",
                      NSMakeRect(NSMinX(hero) + 160, NSMinY(hero) + 13, NSWidth(hero) - 173, 32),
                      [NSFont systemFontOfSize:8.5], label, YES, NSTextAlignmentLeft, YES);
    }

    NSRect list = [self listRect];
    [[NSBezierPath bezierPathWithRect:list] addClip];
    for (NSInteger i = 0; i < (NSInteger)_rows.count; i++) {
        NSRect r = [self itemRectAtIndex:i];
        if (!NSIntersectsRect(r, list)) continue;
        DeskDiskVerdict *v = _rows[(NSUInteger)i];
        NSColor *tone = PopupLevelColor(p, v.level);
        BOOL open = i == _expandedIndex;
        PopupFillRound(r, 11, open ? [p.accent colorWithAlphaComponent:0.085] : [NSColor colorWithWhite:1 alpha:0.052]);
        PopupStrokeRound(r, 11, open ? [p.accent colorWithAlphaComponent:0.32] : [NSColor colorWithWhite:1 alpha:0.11], 0.5);
        PopupFillRound(NSMakeRect(NSMinX(r), NSMinY(r) + 10, 3, NSHeight(r) - 20), 1.5, tone);

        CGFloat x = NSMinX(r) + 15;
        CGFloat right = NSMaxX(r) - 12;
        NSString *size = self.tab == 1 ? DeskDiskFormatDelta(v.deltaBytes) : DeskDiskFormatBytes(v.sizeBytes);
        PopupDrawText(v.name ?: @"", NSMakeRect(x, NSMinY(r) + 9, NSWidth(r) - 110, 17),
                      [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], primary, YES, NSTextAlignmentLeft, NO);
        PopupDrawText(size, NSMakeRect(right - 74, NSMinY(r) + 9, 62, 17),
                      PopupMono(11, NSFontWeightSemibold),
                      self.tab == 1 && v.deltaBytes < 0 ? p.crit : primary, YES, NSTextAlignmentRight, NO);
        PopupDrawText(open ? @"⌃" : @"⌄", NSMakeRect(right - 10, NSMinY(r) + 9, 10, 14),
                      [NSFont systemFontOfSize:11], muted, YES, NSTextAlignmentCenter, NO);

        NSString *tag = DeskDiskLevelTag(v.level);
        NSRect tagRect = [self tagRectForItemAtIndex:i];
        NSColor *tagText = v.level == DeskDiskLevelKeep ? [p.label colorWithAlphaComponent:0.96] : tone;
        PopupFillRound(tagRect, 5, [tone colorWithAlphaComponent:0.22]);
        PopupStrokeRound(tagRect, 5, [tone colorWithAlphaComponent:0.36], 0.5);
        PopupDrawText(tag, [self tagTextRectForItemAtIndex:i],
                      [NSFont systemFontOfSize:9 weight:NSFontWeightSemibold], tagText, YES,
                      NSTextAlignmentCenter, NO);
        NSString *desc = self.plainMode ? (v.plain ?: @"") : (v.path ?: @"");
        PopupDrawText(desc, NSMakeRect(NSMaxX(tagRect) + 7, NSMinY(r) + 33, right - (NSMaxX(tagRect) + 7), 14),
                      self.plainMode ? [NSFont systemFontOfSize:10] : PopupMono(8.5, NSFontWeightRegular),
                      [p.label colorWithAlphaComponent:0.96], YES, NSTextAlignmentLeft, NO);

        if (open) {
            PopupFillRound(NSMakeRect(x, NSMinY(r) + 55, NSWidth(r) - 27, 0.5), 0,
                           [NSColor colorWithWhite:1 alpha:0.075]);
            PopupDrawText(v.path ?: @"", NSMakeRect(x, NSMinY(r) + 64, NSWidth(r) - 27, 14),
                          PopupMono(8.5, NSFontWeightRegular), [p.accent colorWithAlphaComponent:0.88], YES,
                          NSTextAlignmentLeft, NO);
            PopupDrawText([NSString stringWithFormat:@"%@ · %@", PopupDateLabel(v.mtime), v.source ?: @"规则"],
                          NSMakeRect(x, NSMinY(r) + 82, NSWidth(r) - 27, 12),
                          [NSFont systemFontOfSize:8.5], muted, YES, NSTextAlignmentLeft, NO);
            NSRect fr = [self finderButtonRectForItemAtIndex:i];
            NSRect cr = [self copyButtonRectForItemAtIndex:i];
            PopupFillRound(fr, 5, [p.accent colorWithAlphaComponent:0.88]);
            PopupDrawText(@"在 Finder 中显示", [self finderTextRectForItemAtIndex:i],
                          [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold],
                          [NSColor colorWithSRGBRed:0.06 green:0.12 blue:0.18 alpha:1], YES, NSTextAlignmentCenter, NO);
            PopupFillRound(cr, 5, [NSColor colorWithWhite:1 alpha:0.05]);
            PopupStrokeRound(cr, 5, [NSColor colorWithWhite:1 alpha:0.11], 0.5);
            PopupDrawText(@"复制路径", [self copyTextRectForItemAtIndex:i],
                          [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold], label, YES,
                          NSTextAlignmentCenter, NO);
        }
    }

    CGFloat footerY = NSMaxY(b) - kFooterHeight;
    PopupFillRound(NSMakeRect(0, footerY, NSWidth(b), kFooterHeight), 0, [NSColor colorWithWhite:0 alpha:0.12]);
    PopupFillRound(NSMakeRect(kPad, footerY, NSWidth(b) - 2 * kPad, 0.5), 0,
                   [NSColor colorWithWhite:1 alpha:0.075]);
    if (self.model.restrictedCount > 0) {
        PopupFillRound(NSMakeRect(kPad, footerY + 12, 5, 5), 1.5, p.high);
        PopupDrawText([NSString stringWithFormat:@"%ld 处路径没权限读取，统计可能不完整",
                       (long)self.model.restrictedCount],
                      NSMakeRect(kPad + 12, footerY + 9, NSWidth(b) - 110, 14),
                      [NSFont systemFontOfSize:9], [p.high colorWithAlphaComponent:0.9], YES,
                      NSTextAlignmentLeft, NO);
        NSRect ar = [self authorizeButtonRect];
        PopupFillRound(ar, 6, [p.high colorWithAlphaComponent:0.16]);
        PopupStrokeRound(ar, 6, [p.high colorWithAlphaComponent:0.34], 0.5);
        PopupDrawText(@"去授权", ar, [NSFont systemFontOfSize:8.5 weight:NSFontWeightSemibold],
                      [p.high colorWithAlphaComponent:0.95], YES, NSTextAlignmentCenter, NO);
    }
    PopupDrawText(@"只报告 · 不删除 · 所有操作都需要你自己确认",
                  NSMakeRect(kPad, footerY + 38, NSWidth(b) - 2 * kPad, 12),
                  PopupMono(8, NSFontWeightRegular), [p.footer colorWithAlphaComponent:0.68], YES,
                  NSTextAlignmentLeft, NO);
}

- (NSString *)capacityTextForVerify {
    double free = self.model.totalBytes - self.model.usedBytes;
    return DeskDiskFormatBytes(MAX(0, free));
}

- (NSArray<NSString *> *)tierTextsForVerify {
    double clean = 0, confirm = 0, keep = 0;
    for (DeskDiskVerdict *v in DeskDiskEffectiveItems(self.model.verdicts ?: @[])) {
        if (v.level == DeskDiskLevelClean) clean += v.sizeBytes;
        else if (v.level == DeskDiskLevelConfirm) confirm += v.sizeBytes;
        else keep += v.sizeBytes;
    }
    return @[DeskDiskFormatBytes(clean), DeskDiskFormatBytes(confirm), DeskDiskFormatBytes(keep)];
}

- (NSString *)summaryForVerify {
    return self.tab == 1 ? (self.model.growthSummary ?: @"") : (self.model.summary ?: @"");
}

- (NSString *)headerTextForVerify { return self.tab == 1 ? @"最近增长" : @"现在占用"; }

- (NSArray<NSString *> *)rowTitlesForVerify {
    NSMutableArray *out = [NSMutableArray array];
    for (DeskDiskVerdict *v in _rows) [out addObject:v.name ?: @""];
    return out;
}

- (NSArray<NSString *> *)rowBodiesForVerify {
    NSMutableArray *out = [NSMutableArray array];
    for (DeskDiskVerdict *v in _rows) [out addObject:self.plainMode ? (v.plain ?: @"") : (v.tech ?: @"")];
    return out;
}

- (NSArray<NSString *> *)rowPathsForVerify {
    NSMutableArray *out = [NSMutableArray array];
    for (DeskDiskVerdict *v in _rows) [out addObject:v.path ?: @""];
    return out;
}

@end
