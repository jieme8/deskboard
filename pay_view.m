#import "pay_view.h"
#import "desk_art.h"
#import "backdrop.h"

const CGFloat kPayViewWidth = 272.0;
const CGFloat kPayViewHeight = 164.0;
const NSSize kDeskPayHoverSize = { 260.0, 98.0 };
NSString * const DeskPayMaskedAmountText = @"¥ ••••••••";

// 方案 A「账单式」：日期行（右侧状态药丸）→ 本月总额 → 今年 → 月进度 → 今日瓷砖 → 发丝线 → 两行工作日。
// 所有纵向坐标以卡片顶边为 0，单位 pt。
// 2026-11-24 可读性重排：旧版把次级信息压到 7.5–9pt、alpha 0.56–0.72，
// 落在桌面上就是一片灰糊（用户实拍反馈）。现在所有文字 10pt 起步、次级 alpha 抬到 0.72+，
// 卡面 152→164 补回省不下的行距；宽度不变，仍与简略监视器同宽。
// 底行文字带 2pt 投影，投影墨迹往下伸约 3pt，底边留白按含投影算，别把行压到准星臂上。
static const CGFloat kPadL = 14.0;
static const CGFloat kPadR = 14.0;
static const CGFloat kRadius = 14.0;

static const CGFloat kDateTop = 12.0;
static const CGFloat kAmountTop = 26.0;
static const CGFloat kYearTop = 41.0;
static const CGFloat kMonthPctTop = 56.0;
static const CGFloat kMonthBarTop = 59.5;
static const CGFloat kTileTop = 70.0;
static const CGFloat kTileH = 54.0;
static const CGFloat kHairTop = 127.0;
static const CGFloat kWorkdayTop1 = 130.0;
static const CGFloat kWorkdayTop2 = 143.0;

// 药丸与日期同一行：8.5pt / 600，去掉旧版的 4.5pt 圆点。
static const CGFloat kPillTop = 10.0;
static const CGFloat kPillH = 15.0;
static const CGFloat kPillPadX = 8.0;
static const CGFloat kPillMinW = 36.0;

// 午休用档位琥珀（与签到「待签」同一支），不是珊瑚红。
static NSColor *PayAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:176.0 / 255.0 blue:32.0 / 255.0 alpha:1.0];
}

// 眼睛按钮：状态胶囊左侧 6pt，与胶囊同高 13pt（ound 14×14 命中盒）；胶囊宽度随相位文案变化，
// 所以按钮位置从胶囊实际左缘反推，绝不写死 x —— 文案长短变化时两者间距恒定。
static const CGFloat kEyeSide = 14.0;
static const CGFloat kEyeGapToPill = 6.0;

// 文字透明度档：旧版次级文字落到 0.56/0.62，压在壁纸上就是灰糊。
// 现在分四档，最低 0.72 起步，值列 0.92 以上。
static const CGFloat kInkDate = 0.82;      // 日期行
static const CGFloat kInkSecondary = 0.86; // 今年金额 / 月百分比 / 今日标签与百分比
static const CGFloat kInkValue = 0.95;     // 已工作 / 工作日数值
static const CGFloat kInkLabel = 0.72;     // 工作日标签 / 剩余时长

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
    if (_phase == DeskPayPhaseBreak || _isBreakWindow) return [v stringByAppendingString:@"（午休冻结）"];
    return v;
}
- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _schedule = DeskPayDefaultSchedule();
    }
    return self;
}

- (NSString *)basisLine {
    return DeskPayScheduleBasisText(_schedule);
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

- (NSFont *)labelFont { return [NSFont systemFontOfSize:10.0 weight:NSFontWeightRegular]; }
- (NSFont *)valueFont { return [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightBold]; }
- (NSFont *)nameFont  { return [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold]; }
- (NSFont *)footFont  { return [NSFont systemFontOfSize:9.5 weight:NSFontWeightRegular]; }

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

    PayDrawText(@"费率明细", NSMakeRect(x, 8.0, 120.0, 15.0), [self nameFont], ink, NO,
                NSTextAlignmentLeft);

    [self drawLine:@"月薪" value:[self monthlyLine] y:25.0 color:ink];
    [self drawLine:@"日薪" value:[self dailyLine] y:37.0 color:DeskGold()];
    [self drawLine:@"时薪" value:[self hourlyLine] y:49.0 color:DeskGold()];
    [self drawLine:@"每秒" value:[self perSecondLine] y:61.0
             color:(_phase == DeskPayPhaseBreak || _isBreakWindow ? PayAmber() : DeskGold())];

    NSRect hair = NSMakeRect(x, 75.0, right - x, 1.0);
    [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
    NSRectFillUsingOperation(hair, NSCompositingOperationSourceOver);

    PayDrawText([self basisLine], NSMakeRect(x, 79.0, right - x, 12.0), [self footFont],
                [NSColor colorWithWhite:1.0 alpha:0.72], NO, NSTextAlignmentLeft);

    if (_calendar) {
        NSRect hair2 = NSMakeRect(x, 95.0, right - x, 1.0);
        [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
        NSRectFillUsingOperation(hair2, NSCompositingOperationSourceOver);
        NSString *title = [NSString stringWithFormat:@"%ld 节假日 · 共 %ld 天",
                           (long)_calendar.year, (long)_calendar.totalHolidayDays];
        PayDrawText(title, NSMakeRect(x, 101.0, right - x, 14.0), [self nameFont], ink, NO,
                    NSTextAlignmentLeft);
        NSFont *rowFont = [NSFont monospacedDigitSystemFontOfSize:10.0 weight:NSFontWeightMedium];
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
                    [NSColor colorWithWhite:1.0 alpha:0.72], NO, NSTextAlignmentLeft);
        PayDrawText([self swapLine], NSMakeRect(x + 60.0, swapY, right - x - 60.0, 12.0),
                    [NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightMedium],
                    ink, NO, NSTextAlignmentLeft);
        PayDrawText([self calendarFooter], NSMakeRect(x, swapY + 14.0, right - x, 12.0),
                    [self footFont], [NSColor colorWithWhite:1.0 alpha:0.72], NO,
                    NSTextAlignmentLeft);
    }
}

- (void)drawLine:(NSString *)label value:(NSString *)value y:(CGFloat)y color:(NSColor *)color {
    CGFloat x = 10.0;
    CGFloat right = NSWidth(self.bounds) - 10.0;
    PayDrawText(label, NSMakeRect(x, y, 60.0, 12.0), [self labelFont],
                [NSColor colorWithWhite:1.0 alpha:0.72], NO, NSTextAlignmentLeft);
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
    DeskStyle _wallpaperStyle;
    NSRect _standIn;

    NSPoint _dragStartMouse;
    NSRect _frameAtDragStart;
    BOOL _dragging;
    BOOL _pressMoved;

    NSTrackingArea *_track;
    NSTimer *_hoverTick;
    BOOL _hoverShown;

    BOOL _amountHidden;      // 本月与今日金额掩码态（外部驱动，仅视图）
    BOOL _eyeHovered;        // 眼睛按钮 hover 反馈
    BOOL _pressOnEye;        // 本次按下命中眼睛按钮（与拖动互斥）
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
    _wallpaperAt = nil;
    [self setNeedsDisplay:YES];
}

- (BOOL)isDragging { return _dragging; }

#pragma mark - 金额显隐

- (BOOL)amountHidden { return _amountHidden; }

- (void)setAmountHidden:(BOOL)hidden {
    if (_amountHidden == hidden) return;
    _amountHidden = hidden;
    if (!self.drawSuppressed) [self setNeedsDisplay:YES];
}

// 状态胶囊的实际矩形（与 drawPill 同一套算法），眼睛按钮据此定位。
- (NSRect)pillRectForText:(NSString *)text {
    NSRect b = self.bounds;
    NSFont *font = PayMono(8.5, NSFontWeightSemibold);
    CGFloat tw = PayTextWidth(text, font);
    CGFloat pw = MAX(kPillMinW, ceil(tw + kPillPadX * 2.0));
    CGFloat right = NSMaxX(b) - kPadR;
    return NSMakeRect(round(right - pw), kPillTop, round(pw), kPillH);
}

// 眼睛按钮：贴胶囊左侧，垂直与胶囊居中对齐；14×14 与胶囊 13pt 同档。
- (NSRect)eyeButtonRect {
    NSRect pill = [self pillRectForText:_phaseText];
    CGFloat x = NSMinX(pill) - kEyeGapToPill - kEyeSide;
    CGFloat y = NSMidY(pill) - kEyeSide / 2.0;
    return NSMakeRect(round(x), round(y), kEyeSide, kEyeSide);
}

- (NSRect)eyeButtonRectForVerify { return [self eyeButtonRect]; }
- (NSString *)currentPrimaryTextForVerify {
    return _amountHidden ? DeskPayMaskedAmountText : (_primaryText ?: @"");
}
- (NSString *)currentTodayTextForVerify {
    return _amountHidden ? DeskPayMaskedAmountText : (_todayText ?: @"");
}
- (BOOL)isAmountMaskedForVerify { return _amountHidden; }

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
    BOOL previousBreakWindow = _snapshot.isBreakWindow;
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
        && [yearWorkday isEqualToString:_yearWorkdayText]
        && previousBreakWindow == snapshot.isBreakWindow;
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
    BOOL moved = !NSEqualRects(r, _wallpaperRect) || _wallpaperStyle != self.style;
    NSTimeInterval age = _wallpaperAt ? [[NSDate date] timeIntervalSinceDate:_wallpaperAt] : 1e9;
    if (_wallpaper && !moved && age < 6.0) return _wallpaper;
    NSImage *img = (self.style == DeskStyleMacGlass)
        ? [[DeskBackdrop shared] imageForRect:r blur:4.0 saturation:1.12 brightness:0.0]
        : [[DeskBackdrop shared] imageForRect:r dark:YES];
    if (!img) return _wallpaper;
    _wallpaper = img;
    _wallpaperRect = r;
    _wallpaperAt = [NSDate date];
    _wallpaperStyle = self.style;
    return _wallpaper;
}

#pragma mark - 绘制

// 药丸与签到中心同规格：8.5pt / 600、高 15、圆角 7.5、无圆点；
// 底是墨底压一层状态色 10%，描边用状态色 45%。
- (void)drawPill:(NSString *)text color:(NSColor *)color {
    NSRect pill = [self pillRectForText:text];
    CGFloat pw = NSWidth(pill);
    NSFont *font = PayMono(8.5, NSFontWeightSemibold);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:pill xRadius:7.5 yRadius:7.5];
    [[DeskInk() colorWithAlphaComponent:0.55] setFill];
    [p fill];
    [[color colorWithAlphaComponent:0.10] setFill];
    [p fill];
    [[color colorWithAlphaComponent:0.45] setStroke];
    p.lineWidth = 0.9;
    [p stroke];

    PayDrawText(text, NSMakeRect(NSMinX(pill) + kPillPadX, NSMinY(pill) + 2.5,
                                 pw - kPillPadX * 2.0, 11.0),
                font, color, NO, NSTextAlignmentCenter);
}

// 眼睛按钮：14pt 圆底（墨底 55% + 状态色描边），内部画睁眼/闭眼斜线。
// 睁眼=金额可见（青），闭眼=已隐藏（弱化灰）；hover 提高描边与图标亮度。
- (void)drawEyeButton {
    NSRect r = [self eyeButtonRect];
    NSColor *tone = _amountHidden ? DeskMuted() : DeskCyan();
    CGFloat edgeA = _eyeHovered ? 0.85 : 0.45;
    CGFloat iconA = _eyeHovered ? 1.0 : 0.90;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:r
                                                       xRadius:kEyeSide / 2.0
                                                       yRadius:kEyeSide / 2.0];
    [[DeskInk() colorWithAlphaComponent:0.55] setFill];
    [bg fill];
    [[tone colorWithAlphaComponent:edgeA] setStroke];
    bg.lineWidth = 0.9;
    [bg stroke];

    // 眼睛轮廓：横向橄榄形（两条对称二次曲线）
    NSRect e = NSInsetRect(r, 3.0, 4.2);
    NSBezierPath *iris = [NSBezierPath bezierPath];
    [iris moveToPoint:NSMakePoint(NSMinX(e), NSMidY(e))];
    [iris curveToPoint:NSMakePoint(NSMaxX(e), NSMidY(e))
        controlPoint1:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.28, NSMaxY(e))
        controlPoint2:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.72, NSMaxY(e))];
    [iris curveToPoint:NSMakePoint(NSMinX(e), NSMidY(e))
        controlPoint1:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.72, NSMinY(e))
        controlPoint2:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.28, NSMinY(e))];
    iris.lineWidth = 1.1;
    [[tone colorWithAlphaComponent:iconA] setStroke];
    [iris stroke];

    if (_amountHidden) {
        // 闭眼：一条斜杠穿过眼睛
        NSBezierPath *slash = [NSBezierPath bezierPath];
        [slash moveToPoint:NSMakePoint(NSMinX(r) + 3.4, NSMaxY(r) - 3.4)];
        [slash lineToPoint:NSMakePoint(NSMaxX(r) - 3.4, NSMinY(r) + 3.4)];
        slash.lineWidth = 1.2;
        [[tone colorWithAlphaComponent:iconA] setStroke];
        [slash stroke];
    } else {
        // 睁眼：中心瞳孔实心圆
        CGFloat pr = 1.5;
        NSRect pupil = NSMakeRect(NSMidX(r) - pr, NSMidY(r) - pr, pr * 2.0, pr * 2.0);
        [[tone colorWithAlphaComponent:iconA] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:pupil] fill];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    if (!_hasSnapshot) return;
    DeskSetDrawStyle(self.style);
    // 文字一律带 2pt 投影：Plate 档的卡面是半透明壁纸垫底，次级文字没有投影
    // 会在亮壁纸上糊掉；投影只往下伸约 3pt，排版留白已按它算过。
    BOOL shadow = YES;
    CGFloat plateR = (self.style == DeskStyleMacGlass) ? 16.0 : kRadius;

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:plateR yRadius:plateR];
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
    // 除 HUD / MacGlass 外都保留四角准星；旧版 Bare 漏了，和另外三块对不上。
    if (self.style != DeskStyleHUD && self.style != DeskStyleMacGlass) {
        DeskDrawReticle(b, 6.0, 13.0, DeskCyan(), 0.45, 1.2);
    }

    CGFloat right = NSMaxX(b) - kPadR;

    // 日期行：整卡最上一行，10pt，弱化但看得清
    PayDrawText(_dateText, NSMakeRect(kPadL, kDateTop, right - kPadL, 13.0),
                [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium],
                [DeskPaper() colorWithAlphaComponent:kInkDate], shadow, NSTextAlignmentLeft);

    // 状态胶囊与日期同行，右对齐；左侧不再放「本月已到账」标签，金额直接呈现
    [self drawPill:_phaseText color:_phaseColor];
    [self drawEyeButton];

    // 金额行：主金额金色 22pt，右侧今年单行、与主金额底部基线对齐。
    // 隐藏态把主金额和今日金额换成等宽掩码（灰色弱化），字号/坐标与其它行一律不动。
    NSString *shownAmount = [self currentPrimaryTextForVerify];
    NSFont *yearFont = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    CGFloat yearW = PayTextWidth(_yearText, yearFont);
    CGFloat amountRight = right - yearW - 10.0;
    CGFloat amountW = MAX(40.0, amountRight - kPadL);
    CGFloat amountSize = 22.0;
    NSFont *amountFont = PayMono(amountSize, NSFontWeightBold);
    // 字号由真实金额决定，掩码沿用同一字号 —— 切换显隐时排版零跳动
    while (amountSize > 17.0 && PayTextWidth(_primaryText, amountFont) > amountW) {
        amountSize -= 1.0;
        amountFont = PayMono(amountSize, NSFontWeightBold);
    }
    PayDrawText(shownAmount, NSMakeRect(kPadL, kAmountTop, amountW, 28.0),
                amountFont, _amountHidden ? [DeskPaper() colorWithAlphaComponent:0.42] : DeskGold(),
                shadow, NSTextAlignmentLeft);
    PayDrawText(_yearText, NSMakeRect(right - yearW, kYearTop, yearW, 13.0),
                yearFont, [DeskPaper() colorWithAlphaComponent:kInkSecondary], shadow,
                NSTextAlignmentRight);

    // 月进度：左百分比 + 3.5pt 细条
    NSFont *pctFont = PayMono(10.0, NSFontWeightSemibold);
    PayDrawText(_monthText, NSMakeRect(kPadL, kMonthPctTop, 46.0, 13.0),
                pctFont, [DeskPaper() colorWithAlphaComponent:kInkSecondary], shadow,
                NSTextAlignmentLeft);
    PayDrawBar(NSMakeRect(kPadL + 48.0, kMonthBarTop, right - (kPadL + 48.0), 3.5),
               _snapshot.monthProgress, NO, 0.55);

    // 今日瓷砖
    NSRect tile = NSMakeRect(12.0, kTileTop, NSWidth(b) - 24.0, kTileH);
    DeskDrawInkPlate(tile, 10.0, 0.55, 0.14);
    CGFloat tx = NSMinX(tile) + 10.0;
    CGFloat tr = NSMaxX(tile) - 10.0;
    PayDrawText(@"今日已赚", NSMakeRect(tx, kTileTop + 8.0, 46.0, 13.0),
                [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium],
                [DeskPaper() colorWithAlphaComponent:kInkSecondary], shadow, NSTextAlignmentLeft);
    PayDrawText([self currentTodayTextForVerify], NSMakeRect(tx + 56.0, kTileTop + 4.0, 110.0, 18.0),
                PayMono(14.0, NSFontWeightBold),
                _amountHidden ? [DeskPaper() colorWithAlphaComponent:0.42] : DeskGold(),
                shadow, NSTextAlignmentLeft);
    PayDrawText(_todayPctText, NSMakeRect(tr - 92.0, kTileTop + 8.5, 92.0, 13.0),
                PayMono(10.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:kInkSecondary], shadow, NSTextAlignmentRight);
    PayDrawBar(NSMakeRect(tx, kTileTop + 32.0, tr - tx, 3.5), _snapshot.todayProgress,
               (_snapshot.phase == DeskPayPhaseBreak ||
                (_snapshot.isHoliday && _snapshot.isBreakWindow)), 0.70);
    PayDrawText(_workedText, NSMakeRect(tx, kTileTop + 38.0, 130.0, 13.0),
                PayMono(10.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:kInkValue], shadow, NSTextAlignmentLeft);
    PayDrawText(_remainingText, NSMakeRect(tr - 130.0, kTileTop + 38.0, 130.0, 13.0),
                PayMono(10.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:kInkLabel], shadow,
                NSTextAlignmentRight);

    // 发丝线 + 底部两行工作日：标签列对齐，值列同一条起跑线
    // NSRectFill 走 Copy 合成，会把 0.10 的 alpha 直接写进底板、在卡上凿出一条透明缝，
    // 桌面上那道缝会露出没模糊的壁纸；必须显式 SourceOver 才是叠上去的淡青线。
    NSRect hair = NSMakeRect(kPadL, kHairTop, right - kPadL, 1.0);
    [[DeskCyan() colorWithAlphaComponent:0.10] setFill];
    NSRectFillUsingOperation(hair, NSCompositingOperationSourceOver);

    NSFont *wdFont = PayMono(10.0, NSFontWeightSemibold);
    NSFont *wdLabelFont = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    CGFloat wdValueX = kPadL + 56.0;
    PayDrawText(@"本月工作日", NSMakeRect(kPadL, kWorkdayTop1, 54.0, 13.0), wdLabelFont,
                [DeskPaper() colorWithAlphaComponent:kInkLabel], shadow, NSTextAlignmentLeft);
    PayDrawText(_monthWorkdayText, NSMakeRect(wdValueX, kWorkdayTop1, right - wdValueX, 13.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:kInkValue], shadow,
                NSTextAlignmentLeft);
    PayDrawText(@"今年工作日", NSMakeRect(kPadL, kWorkdayTop2, 54.0, 13.0), wdLabelFont,
                [DeskPaper() colorWithAlphaComponent:kInkLabel], shadow, NSTextAlignmentLeft);
    PayDrawText(_yearWorkdayText, NSMakeRect(wdValueX, kWorkdayTop2, right - wdValueX, 13.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:kInkValue], shadow,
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
        [self setEyeHovered:NO];
        return;
    }
    BOOL inside = NSPointInRect([NSEvent mouseLocation], w.frame);
    [self setHoverShown:inside];
    if (inside) {
        NSPoint base = [w convertPointFromScreen:[NSEvent mouseLocation]];
        NSPoint local = [self convertPoint:base fromView:nil];
        [self setEyeHovered:NSPointInRect(local, [self eyeButtonRect])];
        if (self.onHover) self.onHover(YES);
    } else {
        [self setEyeHovered:NO];
    }
}

- (void)setEyeHovered:(BOOL)hovered {
    if (_eyeHovered == hovered) return;
    _eyeHovered = hovered;
    if (!self.drawSuppressed) [self setNeedsDisplay:YES];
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
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _pressOnEye = NSPointInRect(p, [self eyeButtonRect]);
    if (_pressOnEye) {
        // 按在按钮上：不走拖动链，抬起时只派发切换
        _pressMoved = NO;
        _dragging = NO;
        return;
    }
    _pressMoved = NO;
    _dragStartMouse = [NSEvent mouseLocation];
    _frameAtDragStart = self.window ? self.window.frame : NSZeroRect;
    _dragging = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    (void)event;
    if (_pressOnEye) return;   // 眼睛按钮按下期间不拖动卡片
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
    if (_pressOnEye) {
        NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
        BOOL onEye = NSPointInRect(p, [self eyeButtonRect]);
        _pressOnEye = NO;
        if (onEye && self.onToggleAmountVisibility) self.onToggleAmountVisibility();
        return;
    }
    BOOL moved = _pressMoved;
    _pressMoved = NO;
    _dragging = NO;
    if (!self.locked && moved && self.onUserMove) self.onUserMove();
}

@end
