#import "usage_detail.h"
#import "palette.h"
#import "desk_art.h"

const NSSize kUsageDetailSize = {468, 368};

NSRect DeskUsageDetailRectForCard(NSRect card, NSSize panel, NSRect visible) {
    const CGFloat gap = 12.0, edge = 8.0;
    NSRect r = NSMakeRect(NSMaxX(card) + gap, NSMinY(card), panel.width, panel.height);
    if (NSMaxX(r) > NSMaxX(visible) - edge) {
        NSRect left = NSMakeRect(NSMinX(card) - gap - panel.width,
                                 NSMinY(card), panel.width, panel.height);
        if (NSMinX(left) >= NSMinX(visible) + edge) r = left;
        else r.origin.x = NSMaxX(visible) - edge - panel.width;
    }
    r.origin.x = MAX(r.origin.x, NSMinX(visible) + edge);
    r.origin.y = MIN(r.origin.y, NSMaxY(visible) - edge - panel.height);
    r.origin.y = MAX(r.origin.y, NSMinY(visible) + edge);
    return r;
}

static NSString *DetailCount(NSInteger v) {
    return [NSNumberFormatter localizedStringFromNumber:@(v)
                                            numberStyle:NSNumberFormatterDecimalStyle];
}
static NSString *DetailTime(NSTimeInterval at) {
    time_t t = (time_t)(at + 8 * 3600);
    struct tm utc; gmtime_r(&t, &utc);
    return [NSString stringWithFormat:@"%02d:%02d", utc.tm_hour, utc.tm_min];
}
static NSFont *DetailMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}
static NSDictionary *DetailAttrs(NSFont *font, NSColor *color) {
    NSShadow *sh = [NSShadow new];
    sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.88];
    sh.shadowBlurRadius = 2.0;
    sh.shadowOffset = CGSizeMake(0, -1.0);
    return @{NSFontAttributeName: font,
             NSForegroundColorAttributeName: color,
             NSShadowAttributeName: sh};
}
// 单行文字在 rect 内垂直居中：drawInRect: 默认贴顶画，药丸/按钮里会明显「字顶边」。
NSRect DeskUsageDetailTextRect(NSRect rect, NSString *text, NSFont *font) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return NSZeroRect;
    NSDictionary *probe = font ? @{NSFontAttributeName: font} : @{};
    NSSize ts = [text sizeWithAttributes:probe];
    CGFloat h = MIN(NSHeight(rect), ceil(ts.height));
    return NSMakeRect(NSMinX(rect), NSMinY(rect) + (NSHeight(rect) - h) / 2.0,
                      NSWidth(rect), h);
}
static void DetailDraw(NSString *text, NSRect rect, NSFont *font,
                       NSColor *color, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [DetailAttrs(font, color) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    NSRect draw = DeskUsageDetailTextRect(rect, text, font);
    if (NSIsEmptyRect(draw)) return;
    [text drawInRect:draw withAttributes:a];
}

// 列位：16pt 边距，436pt 内容宽。数值列右对齐，状态列居中。
static const CGFloat kColTime = 16,  kColSource = 64,  kColModel = 144;
static const CGFloat kColP = 268,    kColC = 324,      kColSum = 368, kColOk = 428;
static const CGFloat kWTime = 44,    kWSource = 74,    kWModel = 120;
static const CGFloat kWP = 52,       kWC = 48,         kWSum = 46,    kWOk = 24;
static const NSInteger kMaxRows = 4, kMaxSources = 2, kMaxModels = 1;
// 日期条：7 枚胶囊，铺满 436pt 内容宽（左右各 16pt），与下方表格严格同边距。
// 顶距 46pt：标题下边 35 → 药丸上 46（11pt），药丸下 72 → 汇总上 84（12pt），上下呼吸均等。
static const CGFloat kPillTop = 46, kPillH = 26, kPillW = 56;
static const CGFloat kPillGap = (468.0 - 32.0 - 7.0 * kPillW) / 6.0;
static const CGFloat kTableShift = 44;   // 日期条把下方所有内容整体下移

@interface DeskUsageDetailView ()
@property (nonatomic, strong) NSMutableArray<NSString *> *drawnPills;
@property (nonatomic, strong) NSMutableArray<NSString *> *drawnRows;
@property (nonatomic, strong) NSMutableArray<NSString *> *drawnSources;
@property (nonatomic, strong) NSMutableArray<NSString *> *drawnModels;
@property (nonatomic, copy) NSString *drawnHeader;
- (void)drawSepAt:(CGFloat)topDown inRect:(NSRect)b color:(NSColor *)color;
@end

@implementation DeskUsageDetailView

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _dayKey = @"";
        _events = @[];
        _sourceBuckets = @[];
        _modelBuckets = @[];
        _dayKeys = @[];
        _activeDays = @[];
        _selectedIndex = 6;
        _drawnPills = [NSMutableArray array];
        _drawnRows = [NSMutableArray array];
        _drawnSources = [NSMutableArray array];
        _drawnModels = [NSMutableArray array];
        _drawnHeader = @"";
    }
    return self;
}

+ (NSSize)size { return kUsageDetailSize; }

#pragma mark - 聚合（纯内存，不写盘、不联网）

- (NSInteger)totalPromptForVerify {
    NSInteger p = 0;
    for (DeskUsageEvent *e in self.events) p += e.promptTokens;
    return p;
}
- (NSInteger)totalCompletionForVerify {
    NSInteger c = 0;
    for (DeskUsageEvent *e in self.events) c += e.completionTokens;
    return c;
}
- (NSInteger)totalTokensForVerify {
    return [self totalPromptForVerify] + [self totalCompletionForVerify];
}
- (NSString *)headerTextForVerify { return self.drawnHeader; }
- (NSArray<NSString *> *)rowTextsForVerify { return [self.drawnRows copy]; }
- (NSArray<NSString *> *)sourceTextsForVerify { return [self.drawnSources copy]; }
- (NSArray<NSString *> *)modelTextsForVerify { return [self.drawnModels copy]; }
- (NSArray<NSString *> *)datePillTextsForVerify { return [self.drawnPills copy]; }
- (NSInteger)selectedIndexForVerify { return self.selectedIndex; }
- (NSRect)closeRectForVerify {
    // 与日期条同款 26pt 胶囊，右边缘对齐内容右边界（W-16）。
    return NSMakeRect(NSWidth(self.bounds) - 42, NSHeight(self.bounds) - 38, 26, 26);
}
- (NSRect)datePillRectAtIndex:(NSInteger)index {
    return NSMakeRect(16 + index * (kPillW + kPillGap),
                      NSHeight(self.bounds) - (kPillTop + kPillH), kPillW, kPillH);
}

#pragma mark - 绘制

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    CGFloat H = NSHeight(b);
    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b xRadius:14 yRadius:14];
    [clip addClip];
    // 实底：真机与离屏预览一致。原先只用 0.62 墨底，壁纸直接透上来压低文字对比度。
    [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:0.96] setFill];
    NSRectFill(b);
    DeskDrawInkPlate(b, 14, 0.72, 0.20);
    DeskPalette p = DeskPaletteHUD();
    CGFloat (^top)(CGFloat, CGFloat) = ^CGFloat(CGFloat t, CGFloat h) { return H - (t + h); };

    // 标题 / 日期 / 关闭
    DetailDraw(@"调用明细", NSMakeRect(16, top(16, 19), 200, 19),
               DetailMono(13, NSFontWeightSemibold), p.primary, NSTextAlignmentLeft);
    DetailDraw(self.dayKey, NSMakeRect(NSWidth(b) - 170, top(19, 15), 120, 15),
               DetailMono(10.5, NSFontWeightMedium), p.label, NSTextAlignmentRight);
    NSRect closeR = [self closeRectForVerify];
    NSBezierPath *closeBg = [NSBezierPath bezierPathWithRoundedRect:closeR xRadius:13 yRadius:13];
    [[p.label colorWithAlphaComponent:0.06] setFill]; [closeBg fill];
    [p.sep setStroke]; closeBg.lineWidth = 0.7; [closeBg stroke];
    DetailDraw(@"×", closeR, DetailMono(13, NSFontWeightMedium), p.label, NSTextAlignmentCenter);

    // 近 7 天日期条：有调用的日子高亮，当前日填充 accent。视图不碰账本，
    // 点击只把 dayKey 交回宿主，取数与刷新都在宿主侧。
    [self.drawnPills removeAllObjects];
    NSMutableSet *active = [NSMutableSet set];
    for (NSNumber *n in self.activeDays) [active addObject:n];
    NSInteger count = MIN((NSInteger)self.dayKeys.count, 7);
    for (NSInteger i = 0; i < count; i++) {
        NSRect pr = [self datePillRectAtIndex:i];
        BOOL selected = (i == self.selectedIndex);
        BOOL has = [active containsObject:@(i)];
        NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:pr
                                                           xRadius:kPillH / 2 yRadius:kPillH / 2];
        if (selected) {
            [[p.accent colorWithAlphaComponent:0.20] setFill]; [bg fill];
            [p.accent setStroke]; bg.lineWidth = 1.0; [bg stroke];
        } else {
            // 统一底与描边：有数据/无数据只靠字色区分，避免三套边框亮度混在一起。
            [[p.label colorWithAlphaComponent:0.04] setFill]; [bg fill];
            [p.sep setStroke]; bg.lineWidth = 0.7; [bg stroke];
        }
        NSString *key = self.dayKeys[i];
        NSString *label = (i == count - 1) ? @"今" : (key.length >= 2 ? [key substringFromIndex:key.length - 2] : key);
        if (!label.length) label = @"—";
        [self.drawnPills addObject:label];
        DetailDraw(label, pr, DetailMono(10.5, selected ? NSFontWeightSemibold : NSFontWeightRegular),
                   selected ? p.accent : (has ? p.primary : [p.label colorWithAlphaComponent:0.45]),
                   NSTextAlignmentCenter);
    }

    // 汇总行
    NSInteger prompt = [self totalPromptForVerify], completion = [self totalCompletionForVerify];
    NSInteger total = prompt + completion;
    self.drawnHeader = [NSString stringWithFormat:@"%lu 次调用 · %@ tokens",
                        (unsigned long)self.events.count, DetailCount(total)];
    DetailDraw(self.drawnHeader, NSMakeRect(16, top(84, 18), 260, 18),
               DetailMono(12, NSFontWeightSemibold), p.accent, NSTextAlignmentLeft);
    NSString *split = [NSString stringWithFormat:@"P %@ / C %@", DetailCount(prompt), DetailCount(completion)];
    DetailDraw(split, NSMakeRect(NSWidth(b) - 250, top(85, 15), 234, 15),
               DetailMono(10.5, NSFontWeightRegular), p.label, NSTextAlignmentRight);

    [self drawSepAt:106 inRect:b color:p.sep];

    // 表头
    DetailDraw(@"时间", NSMakeRect(kColTime, top(114, 13), kWTime, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentLeft);
    DetailDraw(@"来源", NSMakeRect(kColSource, top(114, 13), kWSource, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentLeft);
    DetailDraw(@"模型", NSMakeRect(kColModel, top(114, 13), kWModel, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentLeft);
    DetailDraw(@"P", NSMakeRect(kColP, top(114, 13), kWP, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentRight);
    DetailDraw(@"C", NSMakeRect(kColC, top(114, 13), kWC, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentRight);
    DetailDraw(@"小计", NSMakeRect(kColSum, top(114, 13), kWSum, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentRight);
    DetailDraw(@"状态", NSMakeRect(kColOk - 2, top(114, 13), kWOk + 2, 13), DetailMono(9.5, NSFontWeightMedium), p.label, NSTextAlignmentRight);

    // 逐条流水
    [self.drawnRows removeAllObjects];
    NSInteger shown = MIN((NSInteger)self.events.count, kMaxRows);
    for (NSInteger i = 0; i < shown; i++) {
        DeskUsageEvent *e = self.events[i];
        CGFloat rowTop = 88 + kTableShift + i * 26;
        if (i % 2 == 0) {
            // 条纹与药丸/表格文字同边距（16..452），不比内容区探出 4pt。
            NSRect stripe = NSMakeRect(16, top(rowTop, 24), NSWidth(b) - 32, 24);
            NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:stripe xRadius:5 yRadius:5];
            [[p.label colorWithAlphaComponent:0.04] setFill]; [bg fill];
        }
        NSInteger sub = e.promptTokens + e.completionTokens;
        NSString *time = DetailTime(e.at);
        NSString *source = e.source.length ? e.source : @"未分类";
        NSString *model = e.model.length ? e.model : @"未知模型";
        [self.drawnRows addObject:[NSString stringWithFormat:@"%@ | %@ | %@ | %ld | %ld | %ld | %@",
                                   time, source, model, (long)e.promptTokens,
                                   (long)e.completionTokens, (long)sub, e.ok ? @"成功" : @"失败"]];
        DetailDraw(time, NSMakeRect(kColTime, top(rowTop + 6, 14), kWTime, 14), DetailMono(10.5, NSFontWeightRegular), p.primary, NSTextAlignmentLeft);
        DetailDraw(source, NSMakeRect(kColSource, top(rowTop + 6, 14), kWSource, 14), DetailMono(10.5, NSFontWeightRegular), p.title, NSTextAlignmentLeft);
        DetailDraw(model, NSMakeRect(kColModel, top(rowTop + 6, 14), kWModel, 14), DetailMono(10, NSFontWeightRegular), p.label, NSTextAlignmentLeft);
        DetailDraw(DetailCount(e.promptTokens), NSMakeRect(kColP, top(rowTop + 6, 14), kWP, 14), DetailMono(10.5, NSFontWeightRegular), p.label, NSTextAlignmentRight);
        DetailDraw(DetailCount(e.completionTokens), NSMakeRect(kColC, top(rowTop + 6, 14), kWC, 14), DetailMono(10.5, NSFontWeightRegular), p.label, NSTextAlignmentRight);
        DetailDraw(DetailCount(sub), NSMakeRect(kColSum, top(rowTop + 6, 14), kWSum, 14), DetailMono(10.5, NSFontWeightSemibold), p.primary, NSTextAlignmentRight);
        DetailDraw(e.ok ? @"✓" : @"×", NSMakeRect(kColOk - 2, top(rowTop + 6, 14), kWOk + 2, 14), DetailMono(11, NSFontWeightMedium), e.ok ? p.accent : p.crit, NSTextAlignmentRight);
    }

    // 聚合：按来源、按模型
    CGFloat sep2Top = 88 + kTableShift + shown * 26 + 8;
    [self drawSepAt:sep2Top inRect:b color:p.sep];
    CGFloat aggTop = sep2Top + 8;
    DetailDraw(@"按来源", NSMakeRect(16, top(aggTop, 14), 120, 14), DetailMono(10, NSFontWeightSemibold), p.title, NSTextAlignmentLeft);

    [self.drawnSources removeAllObjects];
    NSInteger sources = MIN((NSInteger)self.sourceBuckets.count, kMaxSources);
    for (NSInteger i = 0; i < sources; i++) {
        DeskUsageBucket *bucket = self.sourceBuckets[i];
        NSString *text = [NSString stringWithFormat:@"%@ · %lu 次 · %@ tokens",
                          bucket.name, (unsigned long)bucket.calls, DetailCount(bucket.tokens)];
        [self.drawnSources addObject:text];
        DetailDraw(text, NSMakeRect(16, top(aggTop + 16 + i * 16, 15), NSWidth(b) - 32, 15),
                   DetailMono(10.5, NSFontWeightRegular), p.label, NSTextAlignmentLeft);
    }

    CGFloat modelTop = aggTop + 16 + sources * 16 + 6;
    DetailDraw(@"按模型", NSMakeRect(16, top(modelTop, 14), 120, 14), DetailMono(10, NSFontWeightSemibold), p.title, NSTextAlignmentLeft);
    [self.drawnModels removeAllObjects];
    NSInteger models = MIN((NSInteger)self.modelBuckets.count, kMaxModels);
    for (NSInteger i = 0; i < models; i++) {
        DeskUsageBucket *bucket = self.modelBuckets[i];
        NSString *text = [NSString stringWithFormat:@"%@ · %lu 次 · %@ tokens",
                          bucket.name, (unsigned long)bucket.calls, DetailCount(bucket.tokens)];
        [self.drawnModels addObject:text];
        DetailDraw(text, NSMakeRect(16, top(modelTop + 16 + i * 16, 15), NSWidth(b) - 32, 15),
                   DetailMono(10.5, NSFontWeightRegular), p.label, NSTextAlignmentLeft);
    }

    DetailDraw(@"点击卡片外部或按 Esc 关闭", NSMakeRect(16, 10, NSWidth(b) - 32, 14),
               DetailMono(9.5, NSFontWeightRegular), p.footer, NSTextAlignmentLeft);
}

- (void)drawSepAt:(CGFloat)topDown inRect:(NSRect)b color:(NSColor *)color {
    CGFloat y = NSHeight(b) - topDown;
    NSBezierPath *line = [NSBezierPath bezierPath];
    [line moveToPoint:NSMakePoint(16, y)];
    [line lineToPoint:NSMakePoint(NSMaxX(b) - 16, y)];
    [color setStroke]; line.lineWidth = 0.5; [line stroke];
}

#pragma mark - 交互（只有关闭按钮，零拖拽、零动画）

- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint pt = [self convertPoint:event.locationInWindow fromView:nil];
    if (NSPointInRect(pt, [self closeRectForVerify])) {
        if (self.onClose) self.onClose();
        return;
    }
    NSInteger count = MIN((NSInteger)self.dayKeys.count, 7);
    for (NSInteger i = 0; i < count; i++) {
        if (NSPointInRect(pt, [self datePillRectAtIndex:i]) && i != self.selectedIndex) {
            if (self.onDateSelected) self.onDateSelected(self.dayKeys[i]);
            return;
        }
    }
    [super mouseDown:event];
}

@end
