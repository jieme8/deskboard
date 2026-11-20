#import "pay_view.h"
#import "desk_art.h"
#import "backdrop.h"

const CGFloat kPayViewWidth = 272.0;
const CGFloat kPayViewHeight = 152.0;
const NSSize kDeskPayHoverSize = { 260.0, 98.0 };

// 方案 A「账单式」：日期行（右侧状态药丸）→ 本月总额 → 今年 → 月进度 → 今日瓷砖 → 发丝线 → 两行工作日。
// 所有纵向坐标以卡片顶边为 0，单位 pt。
// 2026-11-20：原来日期行与药丸只有 3pt 上边距、底部工作日只有 6.5pt，且日期、药丸、
// 「今年工作日」三处都压在四角准星（inset 6 / 臂长 13）上。上下各让出 10pt 后卡面
// 142→152，内容整体下移 7pt，字号与行距一点没动；左右文字边距统一到 14。
static const CGFloat kPadL = 14.0;
static const CGFloat kPadR = 14.0;
static const CGFloat kRadius = 14.0;

static const CGFloat kDateTop = 11.0;
static const CGFloat kAmountTop = 23.0;
static const CGFloat kYearTop = 40.0;
static const CGFloat kMonthPctTop = 53.0;
static const CGFloat kMonthBarTop = 56.0;
static const CGFloat kTileTop = 66.0;
static const CGFloat kTileH = 51.0;
static const CGFloat kHairTop = 119.0;
static const CGFloat kWorkdayTop1 = 122.0;
static const CGFloat kWorkdayTop2 = 133.0;

// 药丸与日期同一行：和签到中心同一档 7.5pt / 600，去掉旧版的 4.5pt 圆点。
static const CGFloat kPillTop = 10.0;
static const CGFloat kPillH = 13.0;
static const CGFloat kPillPadX = 7.0;
static const CGFloat kPillMinW = 34.0;

// 午休用档位琥珀（与签到「待签」同一支），不是珊瑚红。
static NSColor *PayAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:176.0 / 255.0 blue:32.0 / 255.0 alpha:1.0];
}

static NSDictionary *PayAttrs(NSFont *font, NSColor *color, BOOL shadow) {
    NSMutableDictionary *a = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    } mutableCopy];
    if (shadow) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.90];
        sh.shadowBlurRadius = 2.0;
        sh.shadowOffset = CGSizeMake(0, -1.0);
        a[NSShadowAttributeName] = sh;
    }
    return a;
}

static void PayDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                        BOOL shadow, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [PayAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

static NSFont *PayMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}

static CGFloat PayTextWidth(NSString *text, NSFont *font) {
    return text.length ? [text sizeWithAttributes:PayAttrs(font, DeskPaper(), NO)].width : 0;
}

// 进度条：深墨轨道 + 细青边；午休用琥珀填充表示冻结。
// 轨道透明度分两档：月条 0.55，今日条压在墨底瓷砖上要更实一点（0.70）。
static void PayDrawBar(NSRect r, double progress, BOOL frozen, CGFloat trackAlpha) {
    progress = MIN(MAX(progress, 0.0), 1.0);
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:r
                                                         xRadius:NSHeight(r) / 2.0
                                                         yRadius:NSHeight(r) / 2.0];
    [[DeskInk() colorWithAlphaComponent:trackAlpha] setFill];
    [track fill];
    [[DeskCyan() colorWithAlphaComponent:0.10] setStroke];
    track.lineWidth = 0.8;
    [track stroke];
    CGFloat w = NSWidth(r) * progress;
    if (w > 0.6) {
        NSRect fill = NSMakeRect(NSMinX(r), NSMinY(r), MAX(w, NSHeight(r)), NSHeight(r));
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:fill
                                                         xRadius:NSHeight(r) / 2.0
                                                         yRadius:NSHeight(r) / 2.0];
        [(frozen ? PayAmber() : DeskCyan()) setFill];
        [p fill];
    }
}

#pragma mark - 悬停明细

@interface DeskPayHoverView ()
- (void)drawLine:(NSString *)label value:(NSString *)value y:(CGFloat)y color:(NSColor *)color;
@end

@implementation DeskPayHoverView

- (BOOL)isFlipped { return YES; }

- (NSString *)monthlyLine {
    return [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(_monthlySalary)];
}
- (NSString *)dailyLine {
    return [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(_dailyPay)];
}
- (NSString *)hourlyLine {
    return [NSString stringWithFormat:@"¥ %.2f", _hourlyPay];
}
- (NSString *)perSecondLine {
    NSString *v = [NSString stringWithFormat:@"+¥ %.4f", _perSecond];
    if (_phase == DeskPayPhaseBreak) return [v stringByAppendingString:@"（午休冻结）"];
    return v;
}
- (NSString *)basisLine {
    return @"08:30–17:00 · 11:00–11:30 冻结 · 8 小时 · 假日带薪";
}

+ (NSSize)sizeForCalendar:(DeskHolidayCalendar *)cal {
    if (!cal) return NSMakeSize(260.0, 98.0);
    return NSMakeSize(260.0, 151.0 + 12.0 * (CGFloat)cal.holidays.count);
}

static NSString *PayMD(NSInteger key) {
    return [NSString stringWithFormat:@"%ld/%ld", (long)((key / 100) % 100), (long)(key % 100)];
}

- (NSString *)rangeTextForHoliday:(DeskHoliday *)h {
    if (h.startKey == h.endKey) return [NSString stringWithFormat:@"%@ · 1天", PayMD(h.startKey)];
    return [NSString stringWithFormat:@"%@–%@ · %ld天", PayMD(h.startKey), PayMD(h.endKey), (long)h.days];
}

- (NSString *)holidayLineAtIndex:(NSInteger)i {
    if (!_calendar || i < 0 || i >= (NSInteger)_calendar.holidays.count) return @"";
    DeskHoliday *h = _calendar.holidays[i];
    return [NSString stringWithFormat:@"%@ %@", h.name, [self rangeTextForHoliday:h]];
}

- (NSString *)swapLine {
    if (!_calendar) return @"";
    NSMutableArray *parts = [NSMutableArray array];
    for (NSNumber *k in _calendar.swapWorkdayKeys) [parts addObject:PayMD(k.integerValue)];
    return [parts componentsJoinedByString:@"、"];
}

- (NSString *)calendarFooter { return _calendarStatusText ?: @""; }

- (NSFont *)labelFont { return [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular]; }
- (NSFont *)valueFont { return [NSFont monospacedDigitSystemFontOfSize:11.0 weight:NSFontWeightBold]; }
- (NSFont *)nameFont  { return [NSFont systemFontOfSize:11.5 weight:NSFontWeightSemibold]; }
- (NSFont *)footFont  { return [NSFont systemFontOfSize:8.5 weight:NSFontWeightRegular]; }

// 材质与活动监视器的悬停气泡同一套：深墨 86% + 白 14% 描边、圆角 11，
// 底色写死，不随系统外观翻，所以文字也用写死的近白。
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:b xRadius:11.0 yRadius:11.0];
    [[NSColor colorWithSRGBRed:4.0 / 255.0 green:18.0 / 255.0 blue:36.0 / 255.0 alpha:0.86] setFill];
    [bg fill];
    [[NSColor colorWithWhite:1.0 alpha:0.14] setStroke];
    bg.lineWidth = 1.0;
    [bg stroke];

    NSColor *ink = [NSColor colorWithSRGBRed:244.0 / 255.0 green:248.0 / 255.0 blue:252.0 / 255.0 alpha:1.0];
    CGFloat x = 10.0;
    CGFloat right = NSWidth(b) - 10.0;

    PayDrawText(@"费率明细", NSMakeRect(x, 8.0, 120.0, 14.0), [self nameFont], ink, NO,
                NSTextAlignmentLeft);

    [self drawLine:@"月薪" value:[self monthlyLine] y:25.0 color:ink];
    [self drawLine:@"日薪" value:[self dailyLine] y:37.0 color:DeskGold()];
    [self drawLine:@"时薪" value:[self hourlyLine] y:49.0 color:DeskGold()];
    [self drawLine:@"每秒" value:[self perSecondLine] y:61.0
             color:(_phase == DeskPayPhaseBreak ? PayAmber() : DeskGold())];

    NSRect hair = NSMakeRect(x, 75.0, right - x, 1.0);
    [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
    NSRectFillUsingOperation(hair, NSCompositingOperationSourceOver);

    PayDrawText([self basisLine], NSMakeRect(x, 79.0, right - x, 11.0), [self footFont],
                [NSColor colorWithWhite:1.0 alpha:0.62], NO, NSTextAlignmentLeft);

    if (_calendar) {
        NSRect hair2 = NSMakeRect(x, 95.0, right - x, 1.0);
        [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
        NSRectFillUsingOperation(hair2, NSCompositingOperationSourceOver);
        NSString *title = [NSString stringWithFormat:@"%ld 节假日 · 共 %ld 天",
                           (long)_calendar.year, (long)_calendar.totalHolidayDays];
        PayDrawText(title, NSMakeRect(x, 101.0, right - x, 14.0), [self nameFont], ink, NO,
                    NSTextAlignmentLeft);
        NSFont *rowFont = [NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightMedium];
        for (NSInteger i = 0; i < (NSInteger)_calendar.holidays.count; i++) {
            DeskHoliday *h = _calendar.holidays[i];
            CGFloat y = 116.0 + 12.0 * (CGFloat)i;
            NSColor *rowColor = ink;
            if (_todayKey > 0 && h.endKey < _todayKey) {
                rowColor = [ink colorWithAlphaComponent:0.38];          // 已过去
            } else if (_todayKey >= h.startKey && _todayKey <= h.endKey) {
                rowColor = DeskGold();                                   // 今天正在放
            }
            PayDrawText(h.name, NSMakeRect(x, y, 70.0, 12.0), [self labelFont], rowColor, NO,
                        NSTextAlignmentLeft);
            NSString *range = [self rangeTextForHoliday:h];
            CGFloat rw = PayTextWidth(range, rowFont);
            PayDrawText(range, NSMakeRect(right - rw, y, rw, 12.0), rowFont, rowColor, NO,
                        NSTextAlignmentRight);
        }
        CGFloat swapY = 116.0 + 12.0 * (CGFloat)_calendar.holidays.count + 4.0;
        PayDrawText(@"调休上班", NSMakeRect(x, swapY, 60.0, 12.0), [self labelFont],
                    [NSColor colorWithWhite:1.0 alpha:0.62], NO, NSTextAlignmentLeft);
        PayDrawText([self swapLine], NSMakeRect(x + 60.0, swapY, right - x - 60.0, 12.0),
                    [NSFont monospacedDigitSystemFontOfSize:8.5 weight:NSFontWeightMedium],
                    ink, NO, NSTextAlignmentLeft);
        PayDrawText([self calendarFooter], NSMakeRect(x, swapY + 14.0, right - x, 11.0),
                    [self footFont], [NSColor colorWithWhite:1.0 alpha:0.62], NO,
                    NSTextAlignmentLeft);
    }
}

- (void)drawLine:(NSString *)label value:(NSString *)value y:(CGFloat)y color:(NSColor *)color {
    CGFloat x = 10.0;
    CGFloat right = NSWidth(self.bounds) - 10.0;
    PayDrawText(label, NSMakeRect(x, y, 60.0, 12.0), [self labelFont],
                [NSColor colorWithWhite:1.0 alpha:0.62], NO, NSTextAlignmentLeft);
    NSFont *vf = [self valueFont];
    CGFloat vw = PayTextWidth(value, vf);
    PayDrawText(value, NSMakeRect(right - vw, y - 1.0, vw, 13.0), vf, color, NO,
                NSTextAlignmentRight);
}

@end

#pragma mark - 卡片

@interface DeskPayView ()
- (NSImage *)sampledWallpaper;
@end

@implementation DeskPayView {
    DeskPaySnapshot _snapshot;
    BOOL _hasSnapshot;

    NSString *_dateText;
    NSString *_primaryText;
    NSString *_yearText;
    NSString *_monthText;
    NSString *_todayText;
    NSString *_todayPctText;
    NSString *_workedText;
    NSString *_remainingText;
    NSString *_phaseText;
    NSString *_monthWorkdayText;
    NSString *_yearWorkdayText;
    NSColor *_phaseColor;
    NSInteger _phaseCode;

    NSImage *_wallpaper;
    NSRect _wallpaperRect;
    NSDate *_wallpaperAt;
    NSRect _standIn;

    NSPoint _dragStartMouse;
    NSRect _frameAtDragStart;
    BOOL _dragging;
    BOOL _pressMoved;

    NSTrackingArea *_track;
    NSTimer *_hoverTick;
    BOOL _hoverShown;
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _style = DeskStylePlate;
        _phaseColor = DeskMuted();
        _dateText = @"";
        _primaryText = @"";
        _yearText = @"";
        _monthText = @"";
        _todayText = @"";
        _todayPctText = @"";
        _workedText = @"";
        _remainingText = @"";
        _phaseText = @"";
        _monthWorkdayText = @"";
        _yearWorkdayText = @"";
    }
    return self;
}

// 从上往下排版，别扭着算 AppKit 的左下原点
- (BOOL)isFlipped { return YES; }

- (void)setStyle:(DeskStyle)style {
    _style = style;
    [self setNeedsDisplay:YES];
}

- (BOOL)isDragging { return _dragging; }

- (void)setStandInScreenRect:(NSRect)rect {
    _standIn = rect;
    _wallpaper = nil;
    _wallpaperRect = NSZeroRect;
}

#pragma mark - 快照

- (NSColor *)phaseColor {
    switch (_snapshot.phase) {
        case DeskPayPhaseBreak:
            return PayAmber();
        case DeskPayPhaseHoliday:
            return DeskGold();
        case DeskPayPhaseWorking:
            return DeskCyan();
        case DeskPayPhaseAfterWork:
            return [DeskCyan() colorWithAlphaComponent:0.70];
        case DeskPayPhaseOffDay:
        case DeskPayPhaseBeforeWork:
        default:
            return DeskMuted();
    }
}

- (void)updateSnapshot:(DeskPaySnapshot)snapshot {
    _snapshot = snapshot;
    _hasSnapshot = YES;

    NSString *dateText = DeskPayDateText(snapshot);
    NSString *primary = [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(snapshot.totalEarned)];
    NSString *year = [NSString stringWithFormat:@"今年 ¥ %@", DeskPayMoneyText(snapshot.yearEarned)];
    NSString *month = [NSString stringWithFormat:@"%.2f%%", snapshot.monthProgress * 100.0];
    NSString *today = [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(snapshot.todayEarned)];
    NSString *todayPct = [NSString stringWithFormat:@"今日 %.2f%%", snapshot.todayProgress * 100.0];
    NSString *worked = [NSString stringWithFormat:@"已工作 %@", DeskPayClockText(snapshot.elapsedSeconds)];
    NSString *remaining = [NSString stringWithFormat:@"剩余 %@", DeskPayClockText(snapshot.remainingSeconds)];
    NSString *phase = DeskPayPhaseText(snapshot);
    NSString *monthWorkday = snapshot.isHoliday
        ? [NSString stringWithFormat:@"法定假日 · 本月共 %ld 个工作日", (long)snapshot.totalWorkdays]
        : (snapshot.isWorkday
           ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
              (long)snapshot.workdayIndex, (long)snapshot.totalWorkdays]
           : [NSString stringWithFormat:@"非工作日 · 本月共 %ld 个工作日",
              (long)snapshot.totalWorkdays]);
    NSString *yearWorkday = snapshot.isHoliday
        ? [NSString stringWithFormat:@"法定假日 · 全年共 %ld 个工作日", (long)snapshot.yearTotalWorkdays]
        : (snapshot.isWorkday
           ? [NSString stringWithFormat:@"第 %ld / %ld 个工作日",
              (long)snapshot.yearWorkdayIndex, (long)snapshot.yearTotalWorkdays]
           : [NSString stringWithFormat:@"非工作日 · 全年共 %ld 个工作日",
              (long)snapshot.yearTotalWorkdays]);

    NSColor *color = [self phaseColor];
    BOOL same = _phaseText.length > 0
        && [dateText isEqualToString:_dateText]
        && [primary isEqualToString:_primaryText]
        && [year isEqualToString:_yearText]
        && [month isEqualToString:_monthText]
        && [today isEqualToString:_todayText]
        && [todayPct isEqualToString:_todayPctText]
        && [worked isEqualToString:_workedText]
        && [remaining isEqualToString:_remainingText]
        && [phase isEqualToString:_phaseText]
        && [monthWorkday isEqualToString:_monthWorkdayText]
        && [yearWorkday isEqualToString:_yearWorkdayText];
    _phaseCode = (NSInteger)snapshot.phase;
    if (same) return;

    _dateText = dateText;
    _primaryText = primary;
    _yearText = year;
    _monthText = month;
    _todayText = today;
    _todayPctText = todayPct;
    _workedText = worked;
    _remainingText = remaining;
    _phaseText = phase;
    _monthWorkdayText = monthWorkday;
    _yearWorkdayText = yearWorkday;
    _phaseColor = color;
    if (!self.drawSuppressed) [self setNeedsDisplay:YES];
}

- (DeskPaySnapshot)snapshotForVerify { return _snapshot; }
- (NSString *)dateTextForVerify { return _dateText ?: @""; }
- (NSString *)primaryTextForVerify { return _primaryText ?: @""; }
- (NSString *)yearTextForVerify { return _yearText ?: @""; }
- (NSString *)phaseTextForVerify { return _phaseText ?: @""; }
- (NSString *)todayTextForVerify { return _todayText ?: @""; }
- (NSString *)monthTextForVerify { return _monthText ?: @""; }
- (NSString *)todayPctTextForVerify { return _todayPctText ?: @""; }
- (NSString *)workedTextForVerify { return _workedText ?: @""; }
- (NSString *)remainingTextForVerify { return _remainingText ?: @""; }
- (NSString *)monthWorkdayTextForVerify { return _monthWorkdayText ?: @""; }
- (NSString *)yearWorkdayTextForVerify { return _yearWorkdayText ?: @""; }

#pragma mark - 壁纸采样

- (NSImage *)sampledWallpaper {
    NSRect r = NSEqualRects(_standIn, NSZeroRect) ? (self.window ? self.window.frame : NSZeroRect)
                                                  : _standIn;
    if (NSEqualRects(r, NSZeroRect)) return _wallpaper;
    BOOL moved = !NSEqualRects(r, _wallpaperRect);
    NSTimeInterval age = _wallpaperAt ? [[NSDate date] timeIntervalSinceDate:_wallpaperAt] : 1e9;
    if (_wallpaper && !moved && age < 6.0) return _wallpaper;
    NSImage *img = [[DeskBackdrop shared] imageForRect:r dark:YES];
    if (!img) return _wallpaper;
    _wallpaper = img;
    _wallpaperRect = r;
    _wallpaperAt = [NSDate date];
    return _wallpaper;
}

#pragma mark - 绘制

// 药丸与签到中心同规格：7.5pt / 600、高 13、圆角 6.5、无圆点；
// 底是墨底压一层状态色 10%，描边用状态色 45%。
- (void)drawPill:(NSString *)text color:(NSColor *)color {
    NSRect b = self.bounds;
    NSFont *font = PayMono(7.5, NSFontWeightSemibold);
    CGFloat tw = PayTextWidth(text, font);
    CGFloat pw = MAX(kPillMinW, ceil(tw + kPillPadX * 2.0));
    CGFloat right = NSMaxX(b) - kPadR;
    NSRect pill = NSMakeRect(round(right - pw), kPillTop, round(pw), kPillH);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:6.5 yRadius:6.5];
    [[DeskInk() colorWithAlphaComponent:0.55] setFill];
    [p fill];
    [[color colorWithAlphaComponent:0.10] setFill];
    [p fill];
    [[color colorWithAlphaComponent:0.45] setStroke];
    p.lineWidth = 0.9;
    [p stroke];

    PayDrawText(text, NSMakeRect(NSMinX(pill) + kPillPadX, NSMinY(pill) + 2.0,
                                 pw - kPillPadX * 2.0, 10.0),
                font, color, NO, NSTextAlignmentCenter);
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    if (!_hasSnapshot) return;
    BOOL shadow = (self.style == DeskStyleBare || self.style == DeskStyleHUD);

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:kRadius yRadius:kRadius];
    [clip addClip];
    switch (self.style) {
        case DeskStylePlate:
            DeskDrawPlatePlate(b, [self sampledWallpaper], -1, 0);
            break;
        case DeskStyleFeather:
            DeskDrawPlateFeather(b);
            break;
        case DeskStyleHUD:
            // 和系统状态卡、活动监视器同一档：墨底 56% + 青描边 14%。
            // 旧版这里完全透底，白壁纸上像一块没有边界的浮字玻璃。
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
    // 除 HUD 外都保留四角准星；旧版 Bare 漏了，和另外三块对不上。
    if (self.style != DeskStyleHUD) {
        DeskDrawReticle(b, 6.0, 13.0, DeskCyan(), 0.45, 1.2);
    }

    CGFloat right = NSMaxX(b) - kPadR;

    // 日期行：整卡最上一行，8.5pt 弱化色，格式与终端版一致
    PayDrawText(_dateText, NSMakeRect(kPadL, kDateTop, right - kPadL, 11.0),
                [NSFont systemFontOfSize:8.5 weight:NSFontWeightMedium],
                [DeskPaper() colorWithAlphaComponent:0.56], shadow, NSTextAlignmentLeft);

    // 状态胶囊与日期同行，右对齐；左侧不再放「本月已到账」标签，金额直接呈现
    [self drawPill:_phaseText color:_phaseColor];

    // 金额行：主金额金色 22pt，右侧今年单行、与主金额底部基线对齐
    NSFont *yearFont = [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium];
    CGFloat yearW = PayTextWidth(_yearText, yearFont);
    CGFloat amountRight = right - yearW - 10.0;
    CGFloat amountW = MAX(40.0, amountRight - kPadL);
    CGFloat amountSize = 22.0;
    NSFont *amountFont = PayMono(amountSize, NSFontWeightBold);
    while (amountSize > 17.0 && PayTextWidth(_primaryText, amountFont) > amountW) {
        amountSize -= 1.0;
        amountFont = PayMono(amountSize, NSFontWeightBold);
    }
    PayDrawText(_primaryText, NSMakeRect(kPadL, kAmountTop, amountW, 28.0),
                amountFont, DeskGold(), shadow, NSTextAlignmentLeft);
    PayDrawText(_yearText, NSMakeRect(right - yearW, kYearTop, yearW, 11.0),
                yearFont, [DeskPaper() colorWithAlphaComponent:0.72], shadow,
                NSTextAlignmentRight);

    // 月进度：左百分比 + 3pt 细条
    NSFont *pctFont = PayMono(8.0, NSFontWeightSemibold);
    PayDrawText(_monthText, NSMakeRect(kPadL, kMonthPctTop, 40.0, 10.0),
                pctFont, [DeskPaper() colorWithAlphaComponent:0.78], shadow,
                NSTextAlignmentLeft);
    PayDrawBar(NSMakeRect(kPadL + 42.0, kMonthBarTop, right - (kPadL + 42.0), 3.0),
               _snapshot.monthProgress, NO, 0.55);

    // 今日瓷砖
    NSRect tile = NSMakeRect(12.0, kTileTop, NSWidth(b) - 24.0, kTileH);
    DeskDrawInkPlate(tile, 10.0, 0.55, 0.14);
    CGFloat tx = NSMinX(tile) + 10.0;
    CGFloat tr = NSMaxX(tile) - 10.0;
    PayDrawText(@"今日已赚", NSMakeRect(tx, kTileTop + 7.0, 46.0, 12.0),
                [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium],
                [DeskPaper() colorWithAlphaComponent:0.72], shadow, NSTextAlignmentLeft);
    PayDrawText(_todayText, NSMakeRect(tx + 56.0, kTileTop + 3.0, 110.0, 16.0),
                PayMono(13.0, NSFontWeightBold), DeskGold(), shadow, NSTextAlignmentLeft);
    PayDrawText(_todayPctText, NSMakeRect(tr - 82.0, kTileTop + 7.5, 82.0, 11.0),
                PayMono(8.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:0.72], shadow, NSTextAlignmentRight);
    PayDrawBar(NSMakeRect(tx, kTileTop + 30.0, tr - tx, 3.0), _snapshot.todayProgress,
               (_snapshot.phase == DeskPayPhaseBreak ||
                (_snapshot.isHoliday && _snapshot.secondsOfDay >= 39600 && _snapshot.secondsOfDay < 41400)), 0.70);
    PayDrawText(_workedText, NSMakeRect(tx, kTileTop + 36.0, 120.0, 11.0),
                PayMono(8.5, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:0.82], shadow, NSTextAlignmentLeft);
    PayDrawText(_remainingText, NSMakeRect(tr - 120.0, kTileTop + 36.0, 120.0, 11.0),
                PayMono(8.5, NSFontWeightMedium), DeskMuted(), shadow,
                NSTextAlignmentRight);

    // 发丝线 + 底部两行工作日：标签列对齐，值列同一条起跑线
    // NSRectFill 走 Copy 合成，会把 0.10 的 alpha 直接写进底板、在卡上凿出一条透明缝，
    // 桌面上那道缝会露出没模糊的壁纸；必须显式 SourceOver 才是叠上去的淡青线。
    NSRect hair = NSMakeRect(kPadL, kHairTop, right - kPadL, 1.0);
    [[DeskCyan() colorWithAlphaComponent:0.10] setFill];
    NSRectFillUsingOperation(hair, NSCompositingOperationSourceOver);

    NSFont *wdFont = PayMono(8.0, NSFontWeightSemibold);
    NSFont *wdLabelFont = [NSFont systemFontOfSize:8.0 weight:NSFontWeightMedium];
    CGFloat wdValueX = kPadL + 54.0;
    PayDrawText(@"本月工作日", NSMakeRect(kPadL, kWorkdayTop1, 52.0, 10.0), wdLabelFont,
                [DeskPaper() colorWithAlphaComponent:0.62], shadow, NSTextAlignmentLeft);
    PayDrawText(_monthWorkdayText, NSMakeRect(wdValueX, kWorkdayTop1, right - wdValueX, 10.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:0.84], shadow,
                NSTextAlignmentLeft);
    PayDrawText(@"今年工作日", NSMakeRect(kPadL, kWorkdayTop2, 52.0, 10.0), wdLabelFont,
                [DeskPaper() colorWithAlphaComponent:0.62], shadow, NSTextAlignmentLeft);
    PayDrawText(_yearWorkdayText, NSMakeRect(wdValueX, kWorkdayTop2, right - wdValueX, 10.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:0.84], shadow,
                NSTextAlignmentLeft);
}

#pragma mark - 悬停

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited |
                      NSTrackingActiveAlways | NSTrackingAssumeInside)
               owner:self
            userInfo:nil];
    [self addTrackingArea:_track];
}

// 桌面层窗口永远成不了 key window，mouseMoved 不一定会投递；
// 再加一条 0.3s 的指针位置轮询兜底，保证悬停明细在桌面上真的能出来。
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [_hoverTick invalidate];
    _hoverTick = nil;
    _hoverShown = NO;
    if (!self.window) return;
    __weak typeof(self) weakSelf = self;
    _hoverTick = [NSTimer scheduledTimerWithTimeInterval:0.30 repeats:YES block:^(NSTimer *t) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) { [t invalidate]; return; }
        [strongSelf pollHover];
    }];
    _hoverTick.tolerance = 0.2;
}

- (void)pollHover {
    NSWindow *w = self.window;
    if (!w || !w.isVisible || _dragging || _pressMoved) {
        [self setHoverShown:NO];
        return;
    }
    BOOL inside = NSPointInRect([NSEvent mouseLocation], w.frame);
    [self setHoverShown:inside];
    if (inside && self.onHover) self.onHover(YES);
}

- (void)setHoverShown:(BOOL)shown {
    if (_hoverShown == shown) return;
    _hoverShown = shown;
    if (self.onHover) self.onHover(shown);
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    [self setHoverShown:YES];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [self setHoverShown:NO];
}

- (void)mouseMoved:(NSEvent *)event {
    (void)event;
    if (!_hoverShown) {
        [self setHoverShown:YES];
    } else if (self.onHover) {
        self.onHover(YES);   // 浮层跟着指针走，和活动监视器同一条交互
    }
}

#pragma mark - 拖动

- (void)mouseDown:(NSEvent *)event {
    (void)event;
    _pressMoved = NO;
    _dragStartMouse = [NSEvent mouseLocation];
    _frameAtDragStart = self.window ? self.window.frame : NSZeroRect;
    _dragging = NO;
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
    (void)event;
    BOOL moved = _pressMoved;
    _pressMoved = NO;
    _dragging = NO;
    if (!self.locked && moved && self.onUserMove) self.onUserMove();
}

@end
