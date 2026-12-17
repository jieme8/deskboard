#import "pay_view.h"
#import "desk_art.h"

const CGFloat kPayViewWidth = 272.0;
const CGFloat kPayViewHeight = 190.0;
const CGFloat kPayClaimSepTop = 163.0;
const CGFloat kPayClaimTrackTop = 169.0;
const CGFloat kPayClaimPillH = 18.0;
const NSSize kDeskPayHoverSize = { 260.0, 245.0 };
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
// 2026-12-01 领取条改走「增高卡片」路线：卡面 164→190；2026-12-02 设计改版移除窗口标签行，
// 高度回到 190。以下日期/金额/进度/瓷砖/工作日坐标全部保持 11-24 原值。
static const CGFloat kTileTop = 70.0;
static const CGFloat kTileH = 54.0;
static const CGFloat kWorkdayTop1 = 130.0;
static const CGFloat kWorkdayTop2 = 143.0;
// 药丸与日期同一行：8.5pt / 600，去掉旧版的 4.5pt 圆点。
static const CGFloat kPillTop = 10.0;
static const CGFloat kPillH = 15.0;
static const CGFloat kPillPadX = 8.0;
static const CGFloat kPillMinW = 36.0;

// 动效常数：与 design/pay-motion-demo/index.html 的常数表一一对应。
static const NSTimeInterval kPayClaimRippleDur = 0.36;      // 单圈扩散环时长
static const NSTimeInterval kPayClaimRippleStagger = 0.08;  // 三圈错开
static const CGFloat kPayClaimRippleR0 = 4.0;
static const CGFloat kPayClaimRippleR1 = 15.0;
static const CGFloat kPayClaimRippleAlpha = 0.85;
static const NSTimeInterval kPayClaimPopDur = 0.26;
static const CGFloat kPayClaimPopScale = 1.30;
static const NSTimeInterval kPayAmountTween = 0.40;         // 大字旧值 → 新值
static const NSTimeInterval kPayDeltaDur = 0.60;            // ±月薪浮字；也是领取动效的总时长
static const CGFloat kPayDeltaRise = 6.0;
static const NSTimeInterval kPayEyeBlink = 0.34;       // 200ms 肉眼几乎看不出开合，实测要 300ms 以上
static const CGFloat kPayEyeLidMin = 0.12;
static const NSTimeInterval kPayMaskFade = 0.26;
// 进账余晖：搭 1Hz 班车，不占帧表。新格点亮 3 拍衰减，整元进账 2 拍回落。
static const double kPaySegAfter[3] = { 1.0, 0.55, 0.28 };

// 午休用档位琥珀（与签到「待签」同一支），不是珊瑚红。
static NSColor *PayAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:176.0 / 255.0 blue:32.0 / 255.0 alpha:1.0];
}

// 眼睛按钮：状态胶囊左侧 6pt，与胶囊同高 13pt（ound 14×14 命中盒）；胶囊宽度随相位文案变化，
// 所以按钮位置从胶囊实际左缘反推，绝不写死 x —— 文案长短变化时两者间距恒定。
static const CGFloat kEyeSide = 14.0;
static const CGFloat kEyeGapToPill = 6.0;

// 文字透明度档：2026-12-03 提亮——亮壁纸采样底 + 网格线上，次级文字需更高对比才不糊。
static const CGFloat kInkDate = 0.90;      // 日期行
static const CGFloat kInkSecondary = 0.94; // 今年金额 / 月百分比 / 今日标签与百分比
static const CGFloat kInkValue = 0.98;     // 已工作 / 工作日数值
static const CGFloat kInkLabel = 0.84;     // 工作日标签 / 剩余时长

// 投影分两档：大字用浓投影（亮壁纸上必须），9–10pt 小字用轻投影。
// 旧版一律 blur 2 / alpha .90，小字笔画被黑晕吃掉、3× 放大下就是一片糊。
typedef NS_ENUM(NSInteger, PayShadow) {
    PayShadowNone = 0,
    PayShadowLight = 1,   // 小字：blur 1 / alpha .55 / offset (0,-0.5)
    PayShadowStrong = 2,  // 大字：blur 2 / alpha .90 / offset (0,-1)
};

static NSDictionary *PayAttrs(NSFont *font, NSColor *color, PayShadow shadow) {
    NSMutableDictionary *a = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    } mutableCopy];
    if (shadow == PayShadowLight) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.55];
        sh.shadowBlurRadius = 1.0;
        sh.shadowOffset = CGSizeMake(0, -0.5);
        a[NSShadowAttributeName] = sh;
    } else if (shadow == PayShadowStrong) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.90];
        sh.shadowBlurRadius = 2.0;
        sh.shadowOffset = CGSizeMake(0, -1.0);
        a[NSShadowAttributeName] = sh;
    }
    return a;
}

static void PayDrawText(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                        PayShadow shadow, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [PayAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

// 带整体透明度的文字：前景与投影一起按 alpha 缩，投影不跟着淡会留下一圈黑晕残影。
static void PayDrawTextFaded(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                             PayShadow shadow, NSTextAlignment align, CGFloat alpha) {
    if (alpha <= 0.001 || !text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [PayAttrs(font, color, shadow) mutableCopy];
    a[NSForegroundColorAttributeName] = [color colorWithAlphaComponent:color.alphaComponent * alpha];
    NSShadow *sh = a[NSShadowAttributeName];
    if (sh) sh.shadowColor = [sh.shadowColor colorWithAlphaComponent:sh.shadowColor.alphaComponent * alpha];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

// 今日金额：末位数字可单独染色（整元进账那一拍提亮），其余按 alpha 画。
static void PayDrawTodayAmount(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                               PayShadow shadow, CGFloat alpha, NSColor *lastColor) {
    if (alpha <= 0.001 || !text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = NSTextAlignmentLeft;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [PayAttrs(font, color, shadow) mutableCopy];
    a[NSForegroundColorAttributeName] = [color colorWithAlphaComponent:color.alphaComponent * alpha];
    NSShadow *sh = a[NSShadowAttributeName];
    if (sh) sh.shadowColor = [sh.shadowColor colorWithAlphaComponent:sh.shadowColor.alphaComponent * alpha];
    a[NSParagraphStyleAttributeName] = ps;
    NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:text attributes:a];
    if (lastColor && text.length > 1) {
        [as addAttribute:NSForegroundColorAttributeName
                   value:[lastColor colorWithAlphaComponent:lastColor.alphaComponent * alpha]
                   range:NSMakeRange(text.length - 1, 1)];
    }
    [as drawInRect:rect];
}

static double PayEaseOutCubic(double p) {
    p = MIN(MAX(p, 0.0), 1.0);
    return 1.0 - pow(1.0 - p, 3.0);
}

// 整元进账那一拍：末位数字提亮，第 2 拍回落。
static NSColor *PayYuanTint(NSInteger step) {
    switch (step) {
        case 0: return [NSColor colorWithSRGBRed:1.0 green:0.965 blue:0.84 alpha:1.0];
        case 1: return [NSColor colorWithSRGBRed:1.0 green:0.878 blue:0.56 alpha:1.0];
        default: return DeskGold();
    }
}

// 金额 ↔ 掩码交叉淡化：真金额占前 60%，掩码占后 60%，中间只重叠 20%，
// 两层字同时半透明会叠成重影。
static void PayMaskFadeAlpha(NSTimeInterval t, BOOL toHidden, CGFloat *realAlpha, CGFloat *maskAlpha) {
    double a = MIN(MAX(t / (kPayMaskFade * 0.6), 0.0), 1.0);
    double b = MIN(MAX((t - kPayMaskFade * 0.4) / (kPayMaskFade * 0.6), 0.0), 1.0);
    *realAlpha = (CGFloat)(toHidden ? 1.0 - a : b);
    *maskAlpha = (CGFloat)(toHidden ? b : 1.0 - a);
}

// 工作日行数值高亮：把「第 15 / 22 个工作日」里的数字单独染成强调色，标签与单位保持弱化。
static void PayDrawTextHighlightDigits(NSString *text, NSRect rect, NSFont *font,
                                       NSColor *baseColor, NSColor *digitColor,
                                       PayShadow shadow, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *attrs = [PayAttrs(font, baseColor, shadow) mutableCopy];
    attrs[NSParagraphStyleAttributeName] = ps;
    NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithString:text
                                                                            attributes:attrs];
    NSScanner *scan = [NSScanner scannerWithString:text];
    NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
    while (!scan.isAtEnd) {
        [scan scanUpToCharactersFromSet:digits intoString:NULL];
        NSInteger start = scan.scanLocation;
        NSString *num = nil;
        if ([scan scanCharactersFromSet:digits intoString:&num] && num.length) {
            [as addAttributes:@{NSForegroundColorAttributeName: digitColor}
                      range:NSMakeRange(start, num.length)];
        } else if (scan.isAtEnd) break;
    }
    [as drawInRect:rect];
}

static NSFont *PayMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}

// 工资基准的细进度条：深墨轨道 + 青填充，1.5pt 高；纯静态，不参与任何动画。
static void PayDrawThinBar(NSRect r, double progress) {
    progress = MIN(MAX(progress, 0.0), 1.0);
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:r
                                                          xRadius:NSHeight(r) / 2.0
                                                          yRadius:NSHeight(r) / 2.0];
    [[NSColor colorWithWhite:1.0 alpha:0.10] setFill];
    [track fill];
    CGFloat w = NSWidth(r) * progress;
    if (w > 0.6) {
        NSRect fill = NSMakeRect(NSMinX(r), NSMinY(r), w, NSHeight(r));
        NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:fill
                                                          xRadius:NSHeight(r) / 2.0
                                                          yRadius:NSHeight(r) / 2.0];
        [DeskCyan() setFill];
        [p fill];
    }
}

// 工资基准是整数元，不复用 DeskPayMoneyText（后者固定两位小数）。
static NSString *PayWageMoney(double v) {
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.maximumFractionDigits = 0;
    f.minimumFractionDigits = 0;
    return [NSString stringWithFormat:@"¥ %@", [f stringFromNumber:@((long)llround(v))] ?: @"0"];
}

static CGFloat PayTextWidth(NSString *text, NSFont *font) {
    return text.length ? [text sizeWithAttributes:PayAttrs(font, DeskPaper(), PayShadowNone)].width : 0;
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

@interface DeskPayHoverView () {
    BOOL _syncHovered;    // 按钮 hover 态，状态变化才 setNeedsDisplay
    BOOL _syncPressed;    // 按下命中，mouseUp 同命中才触发回调
}
- (void)drawLine:(NSString *)label value:(NSString *)value y:(CGFloat)y color:(NSColor *)color;
- (void)drawScheduleLineX:(CGFloat)x right:(CGFloat)right;
@end

@implementation DeskPayHoverView

// 浮层窗口可点击，鼠标事件才能投递；hover 反馈靠 tracking area，不是定时器。
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas) [self removeTrackingArea:a];
    NSTrackingArea *ta = [[NSTrackingArea alloc]
        initWithRect:self.bounds
             options:(NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved |
                      NSTrackingActiveAlways | NSTrackingInVisibleRect)
               owner:self userInfo:nil];
    [self addTrackingArea:ta];
}

// 指针离开浮层时清 hover，避免按钮停在亮态（浮层隐藏后下次显示会残留）。
- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [self setSyncHovered:NO];
    _syncPressed = NO;
}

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
    // 油价三行已从浮层移除（数据仍在菜单/Token 卡），高度回到设计基准。
    if (!cal) return NSMakeSize(260.0, 245.0);
    // 轨迹 y = 266 + 12*N，高 12，底留白 14 → 总高 292 + 12*N。
    return NSMakeSize(260.0, 292.0 + 12.0 * (CGFloat)cal.holidays.count);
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

// 2026-12-03 二轮：小字全改 medium 字重。深浅底叠放下 regular 的细笔画最容易被吃掉，
// 字重比再提 alpha 更有效；字号一律不动，避免排班/脚注行挤出 240pt。
- (NSFont *)labelFont { return [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium]; }
- (NSFont *)valueFont { return [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightBold]; }
- (NSFont *)nameFont  { return [NSFont systemFontOfSize:12.0 weight:NSFontWeightSemibold]; }
- (NSFont *)footFont  { return [NSFont systemFontOfSize:9.5 weight:NSFontWeightMedium]; }

// 深墨底 + 白 14% 描边、圆角 11。底色写死，不随系统外观翻。
// 2026-12-03：86%→97%。桌面卡片叠放时 86% 会透出背后签到卡的「1,500 Credits」等字，
// 与费率文字糊在一起；97% 保留微弱通透感但彻底消除透字，文字对比度随之恢复。
- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSRect b = self.bounds;
    NSBezierPath *bg = [NSBezierPath bezierPathWithRoundedRect:b xRadius:11.0 yRadius:11.0];
    [[NSColor colorWithSRGBRed:4.0 / 255.0 green:18.0 / 255.0 blue:36.0 / 255.0 alpha:0.97] setFill];
    [bg fill];
    [[NSColor colorWithWhite:1.0 alpha:0.14] setStroke];
    bg.lineWidth = 1.0;
    [bg stroke];

    NSColor *ink = [NSColor colorWithSRGBRed:244.0 / 255.0 green:248.0 / 255.0 blue:252.0 / 255.0 alpha:1.0];
    CGFloat x = 10.0;
    CGFloat right = NSWidth(b) - 10.0;

    PayDrawText(@"费率明细", NSMakeRect(x, 8.0, 120.0, 15.0), [self nameFont], ink, PayShadowNone,
                NSTextAlignmentLeft);
    [self drawSyncButtonInRect:[self syncButtonRect] ink:ink];

    [self drawLine:@"月薪" value:[self monthlyLine] y:25.0 color:ink];
    [self drawLine:@"日薪" value:[self dailyLine] y:37.0 color:DeskGold()];
    [self drawLine:@"时薪" value:[self hourlyLine] y:49.0 color:DeskGold()];
    [self drawLine:@"每秒" value:[self perSecondLine] y:61.0
             color:(_phase == DeskPayPhaseBreak || _isBreakWindow ? PayAmber() : DeskGold())];

    // 上海 92 号汽油三行已从浮层移除（数据仍在菜单栏与 Token 卡）：
    // 下方各块用原始坐标，不再整体下移让位。

    NSRect hair = NSMakeRect(x, 75.0, right - x, 1.0);
    [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
    NSRectFillUsingOperation(hair, NSCompositingOperationSourceOver);

    // 排班行左右分栏：左边时段（青），右边午休/工时/口径（近白）。
    // 原来一整行 9.5pt 挤在 240pt 里，叠上背景透字后读不清；拆开并提亮。
    [self drawScheduleLineX:x right:right];

    // —— 上海工资基准：固定 118pt 高块，来源由模型月度同步/缓存/内置提供 ——
    NSRect hair2 = NSMakeRect(x, 95.0, right - x, 1.0);
    [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
    NSRectFillUsingOperation(hair2, NSCompositingOperationSourceOver);

    DeskWageBenchmark *w = _wage ?: DeskWageBuiltin();
    NSColor *faint = [NSColor colorWithWhite:1.0 alpha:0.92];
    PayDrawText(@"上海工资基准", NSMakeRect(x, 101.0, 96.0, 14.0), [self nameFont], ink,
                PayShadowNone, NSTextAlignmentLeft);
    NSString *wageFoot = [self wageFooterLine];
    CGFloat wfw = PayTextWidth(wageFoot, [self footFont]);
    PayDrawText(wageFoot, NSMakeRect(right - wfw, 102.0, wfw, 12.0), [self footFont], faint,
                PayShadowNone, NSTextAlignmentRight);

    [self drawLine:@"上海最低工资" value:[self wageMinLine] y:117.0 color:DeskGold()];
    PayDrawText([self wageHourlyLine], NSMakeRect(x, 131.0, 110.0, 12.0),
                PayMono(10.0, NSFontWeightMedium), DeskCyan(), PayShadowNone, NSTextAlignmentLeft);
    PayDrawText(@"全国最高档 · 现行标准", NSMakeRect(x + 96.0, 131.0, right - x - 96.0, 12.0),
                [self footFont], faint, PayShadowNone, NSTextAlignmentRight);
    [self drawLine:@"上海社平工资" value:[self wageAvgLine] y:147.0 color:DeskGold()];
    PayDrawText([self wageSocialYearLine], NSMakeRect(x, 161.0, 110.0, 12.0),
                [self footFont], DeskCyan(), PayShadowNone, NSTextAlignmentLeft);
    PayDrawText([self wageBaseRangeLine], NSMakeRect(x + 96.0, 161.0, right - x - 96.0, 12.0),
                [self footFont], faint, PayShadowNone, NSTextAlignmentRight);

    [self drawLine:@"你的时薪 / 最低时薪" value:[self wageHourlyRatioLine] y:177.0 color:DeskCyan()];
    PayDrawThinBar(NSMakeRect(x, 191.0, right - x, 2.0), [self hourlyRatioProgress:w]);
    [self drawLine:@"你的月薪 / 社平工资" value:[self wageMonthlyRatioLine] y:195.0 color:DeskCyan()];
    PayDrawThinBar(NSMakeRect(x, 209.0, right - x, 2.0), [self monthlyRatioProgress:w]);

    if (_calendar) {
        NSRect hair3 = NSMakeRect(x, 213.0, right - x, 1.0);
        [[NSColor colorWithWhite:1.0 alpha:0.12] setFill];
        NSRectFillUsingOperation(hair3, NSCompositingOperationSourceOver);
        NSString *title = [NSString stringWithFormat:@"%ld 节假日 · 共 %ld 天",
                           (long)_calendar.year, (long)_calendar.totalHolidayDays];
        PayDrawText(title, NSMakeRect(x, 219.0, right - x, 14.0), [self nameFont], ink, PayShadowNone,
                    NSTextAlignmentLeft);
        NSFont *rowFont = [NSFont monospacedDigitSystemFontOfSize:10.0 weight:NSFontWeightMedium];
        for (NSInteger i = 0; i < (NSInteger)_calendar.holidays.count; i++) {
            DeskHoliday *h = _calendar.holidays[i];
            CGFloat y = 234.0 + 12.0 * (CGFloat)i;
            NSColor *rowColor = ink;
            if (_todayKey > 0 && h.endKey < _todayKey) {
                rowColor = [ink colorWithAlphaComponent:0.72];          // 已过去（再提亮：壁纸叠字下仍可读）
            } else if (_todayKey >= h.startKey && _todayKey <= h.endKey) {
                rowColor = DeskGold();                                   // 今天正在放
            }
            PayDrawText(h.name, NSMakeRect(x, y, 70.0, 12.0), [self labelFont], rowColor, PayShadowNone,
                        NSTextAlignmentLeft);
            NSString *range = [self rangeTextForHoliday:h];
            CGFloat rw = PayTextWidth(range, rowFont);
            PayDrawText(range, NSMakeRect(right - rw, y, rw, 12.0), rowFont, rowColor, PayShadowNone,
                        NSTextAlignmentRight);
        }
        CGFloat swapY = 234.0 + 12.0 * (CGFloat)_calendar.holidays.count + 4.0;
        PayDrawText(@"调休上班", NSMakeRect(x, swapY, 60.0, 12.0), [self labelFont],
                    [NSColor colorWithWhite:1.0 alpha:0.96], PayShadowNone, NSTextAlignmentLeft);
        PayDrawText([self swapLine], NSMakeRect(x + 60.0, swapY, right - x - 60.0, 12.0),
                    [NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightMedium],
                    ink, PayShadowNone, NSTextAlignmentLeft);
        PayDrawText([self calendarFooter], NSMakeRect(x, swapY + 14.0, right - x, 12.0),
                    [self footFont], [NSColor colorWithWhite:1.0 alpha:0.96], PayShadowNone,
                    NSTextAlignmentLeft);
    }

    // 同步轨迹：最底部一行（无日历时也画）。同步中显示实时进度，完成后显示
    // 模型 / token / 校验结论，让「信息怎么来的」在浮层内可见。
    NSString *trace = _syncing ? (_syncProgress ?: @"正在同步…")
                               : (_syncTrace ?: [self defaultSyncTraceForWage:w]);
    // 轨迹紧跟日历页脚之后；页脚 y = 234 + 12*N + 4 + 14 = 252 + 12*N。
    // 无日历时工资基准块结束于 216，轨迹放 y=219。
    CGFloat traceY = _calendar ? (266.0 + 12.0 * (CGFloat)_calendar.holidays.count) : 219.0;
    PayDrawText(trace, NSMakeRect(x, traceY, right - x, 12.0),
                [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium],
                (_syncing ? DeskCyan() : [NSColor colorWithWhite:1.0 alpha:0.82]),
                PayShadowNone, NSTextAlignmentLeft);
}

- (NSString *)defaultSyncTraceForWage:(DeskWageBenchmark *)w {
    if (w.syncModel.length) {
        return [NSString stringWithFormat:@"来源 %@ · %ld/%ld tok · %@",
                w.syncModel, (long)w.promptTokens, (long)w.completionTokens,
                w.validationNote ?: @"已校验"];
    }
    // 无模型留痕时只显示来源与状态，不拼 note（note 是完整口径，太长会截断轨迹行）。
    // 不带年度：同一块里「内置 · 2025 年度」与「2025 年度全口径」已经标过了，
    // 这里再带一遍会把轨迹行撑到截断。
    NSString *tag = [w.source isEqualToString:@"builtin"] ? @"内置官方核对值"
                  : [w.source isEqualToString:@"cache"] ? @"本机缓存" : w.source;
    return [NSString stringWithFormat:@"来源 %@ · 未调用模型（月度同步待触发）", tag];
}

// 同步按钮 v4（重新设计）：正圆 icon button + 双箭头循环符号。
// 旧版 22×16 扁胶囊塞 10×8 图标，图标被压扁、与胶囊比例失调；正圆让图标舒展，
// 双箭头循环比单箭头更准确地表达「同步」。20pt 圆与 12pt 标题同高不抢视线。
// 同步中只降亮、不做旋转动画——浮层仅在 hover 时存在，禁止常驻帧表。
static void PayDrawSyncSymbol(NSRect box, NSColor *color) {
    CGFloat cx = NSMidX(box), cy = NSMidY(box);
    CGFloat r = MIN(NSWidth(box), NSHeight(box)) / 2.0;
    NSPoint c = NSMakePoint(cx, cy);
    [color setStroke];
    // 两段 150° 弧，缺口留在左右两侧供箭头落位（isFlipped=YES 下角度视觉反向）。
    NSBezierPath *u = [NSBezierPath bezierPath];
    [u appendBezierPathWithArcWithCenter:c radius:r startAngle:15.0 endAngle:165.0 clockwise:NO];
    [u setLineWidth:1.25];
    [u setLineCapStyle:NSRoundLineCapStyle];
    [u stroke];
    NSBezierPath *d = [NSBezierPath bezierPath];
    [d appendBezierPathWithArcWithCenter:c radius:r startAngle:195.0 endAngle:345.0 clockwise:NO];
    [d setLineWidth:1.25];
    [d setLineCapStyle:NSRoundLineCapStyle];
    [d stroke];
    // 左端箭头（上弧终点，约 165°）朝下；右端箭头（下弧终点，约 345°）朝上。
    [color setFill];
    NSBezierPath *a1 = [NSBezierPath bezierPath];
    [a1 moveToPoint:NSMakePoint(cx - r - 1.0, cy - 0.5)];
    [a1 lineToPoint:NSMakePoint(cx - r + 3.0, cy - 0.5)];
    [a1 lineToPoint:NSMakePoint(cx - r + 1.0, cy - 3.4)];
    [a1 closePath];
    [a1 fill];
    NSBezierPath *a2 = [NSBezierPath bezierPath];
    [a2 moveToPoint:NSMakePoint(cx + r + 1.0, cy + 0.5)];
    [a2 lineToPoint:NSMakePoint(cx + r - 3.0, cy + 0.5)];
    [a2 lineToPoint:NSMakePoint(cx + r - 1.0, cy + 3.4)];
    [a2 closePath];
    [a2 fill];
}

- (NSRect)syncButtonRect {
    CGFloat right = NSWidth(self.bounds) - 10.0;
    return NSMakeRect(right - 20.0, 4.0, 20.0, 20.0);
}

- (NSRect)syncButtonRectForVerify { return [self syncButtonRect]; }

- (void)drawSyncButtonInRect:(NSRect)r ink:(NSColor *)ink {
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:r];
    CGFloat fillA = _syncing ? 0.06 : (_syncHovered ? 0.30 : 0.14);
    [[DeskCyan() colorWithAlphaComponent:fillA] setFill];
    [circle fill];
    [[DeskCyan() colorWithAlphaComponent:(_syncing ? 0.26 : (_syncHovered ? 0.95 : 0.58))] setStroke];
    circle.lineWidth = 1.0;
    [circle stroke];

    NSColor *glyph = _syncing ? [ink colorWithAlphaComponent:0.52] : DeskCyan();
    PayDrawSyncSymbol(NSMakeRect(NSMinX(r) + 5.0, NSMinY(r) + 5.0, 10.0, 10.0), glyph);
}

- (void)setSyncing:(BOOL)syncing {
    if (_syncing == syncing) return;
    _syncing = syncing;
    [self setNeedsDisplay:YES];
}

- (void)setSyncHovered:(BOOL)hovered {
    if (_syncHovered == hovered) return;
    _syncHovered = hovered;
    [self setNeedsDisplay:YES];
}

// 浮层窗口可点击后，mouseMoved/down/up 在这里命中同步按钮。
- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    [self setSyncHovered:NSPointInRect(p, [self syncButtonRect]) && !_syncing];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _syncPressed = NSPointInRect(p, [self syncButtonRect]) && !_syncing;
}
- (void)mouseUp:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    BOOL hit = _syncPressed && NSPointInRect(p, [self syncButtonRect]) && !_syncing;
    _syncPressed = NO;
    if (hit && self.onSync) self.onSync();
}

// 排班行分栏：DeskPayScheduleBasisText 形如「08:30–17:00 · 11:00–11:30 冻结 · 8 小时 · 假日不计薪」。
// 拆成「时段」+「午休 · 工时 · 口径」两栏，左青右白；不修改 payclock.m 的文案生成。
- (void)drawScheduleLineX:(CGFloat)x right:(CGFloat)right {
    NSString *basis = [self basisLine];
    NSArray<NSString *> *parts = [basis componentsSeparatedByString:@" · "];
    NSString *span = parts.firstObject ?: basis;
    NSString *rest = parts.count > 1
        ? [[parts subarrayWithRange:NSMakeRange(1, parts.count - 1)] componentsJoinedByString:@" · "]
        : @"";
    NSFont *f = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    PayDrawText(span, NSMakeRect(x, 79.0, 96.0, 12.0), f, DeskCyan(),
                PayShadowNone, NSTextAlignmentLeft);
    CGFloat rw = PayTextWidth(rest, f);
    PayDrawText(rest, NSMakeRect(right - rw, 79.0, rw, 12.0), f,
                [NSColor colorWithWhite:1.0 alpha:0.90], PayShadowNone, NSTextAlignmentRight);
}

- (void)drawLine:(NSString *)label value:(NSString *)value y:(CGFloat)y color:(NSColor *)color {
    CGFloat x = 10.0;
    CGFloat right = NSWidth(self.bounds) - 10.0;
    PayDrawText(label, NSMakeRect(x, y, 116.0, 12.0), [self labelFont],
                [NSColor colorWithWhite:1.0 alpha:0.96], PayShadowNone, NSTextAlignmentLeft);
    NSFont *vf = [self valueFont];
    CGFloat vw = PayTextWidth(value, vf);
    PayDrawText(value, NSMakeRect(right - vw, y - 1.0, vw, 13.0), vf, color, PayShadowNone,
                NSTextAlignmentRight);
}

#pragma mark - 工资基准数据与校验口

- (DeskWageBenchmark *)currentWage { return _wage ?: DeskWageBuiltin(); }

- (NSString *)wageMinLine     { return PayWageMoney([self currentWage].minWageMonthly); }
- (NSString *)wageAvgLine     { return PayWageMoney([self currentWage].socialAverage); }
- (NSString *)wageHourlyLine {
    return [NSString stringWithFormat:@"¥ %.0f / 小时", [self currentWage].minWageHourly];
}
- (NSString *)wageBaseRangeLine {
    DeskWageBenchmark *w = [self currentWage];
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.numberStyle = NSNumberFormatterDecimalStyle;
    f.maximumFractionDigits = 0; f.minimumFractionDigits = 0;
    return [NSString stringWithFormat:@"社保基数 %@–%@",
            [f stringFromNumber:@((long)llround(w.socBaseLow))] ?: @"0",
            [f stringFromNumber:@((long)llround(w.socBaseHigh))] ?: @"0"];
}
// 社平适用年度 + 口径：数值必须能看出是哪一年的公布值，否则无法判断新鲜度。
- (NSString *)wageSocialYearLine {
    DeskWageBenchmark *w = [self currentWage];
    return [NSString stringWithFormat:@"%ld 年度全口径", (long)w.socialAverageYear];
}
- (NSString *)wageHourlyRatioLine {
    double mh = [self currentWage].minWageHourly;
    return mh > 0 ? [NSString stringWithFormat:@"%.2f×", _hourlyPay / mh] : @"—";
}
- (NSString *)wageMonthlyRatioLine {
    double avg = [self currentWage].socialAverage;
    return avg > 0 ? [NSString stringWithFormat:@"%.2f×", _monthlySalary / avg] : @"—";
}
- (NSString *)wageFooterLine {
    DeskWageBenchmark *w = [self currentWage];
    NSString *tag = [w.source isEqualToString:@"model"] ? @"模型"
                  : [w.source isEqualToString:@"cache"] ? @"缓存" : @"内置";
    if (w.syncedAt) {
        NSDateComponents *c = [[NSCalendar currentCalendar]
            components:(NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:w.syncedAt];
        return [NSString stringWithFormat:@"%@ · %02ld-%02ld · %ld 年度",
                tag, (long)c.month, (long)c.day, (long)w.socialAverageYear];
    }
    return [NSString stringWithFormat:@"%@ · %ld 年度", tag, (long)w.socialAverageYear];
}
- (double)hourlyRatioProgress:(DeskWageBenchmark *)w {
    return w.minWageHourly > 0 ? MIN(_hourlyPay / w.minWageHourly / 4.0, 1.0) : 0;
}
- (double)monthlyRatioProgress:(DeskWageBenchmark *)w {
    return w.socialAverage > 0 ? MIN(_monthlySalary / w.socialAverage / 4.0, 1.0) : 0;
}

#pragma mark - 上海 92 号汽油（校验口）

// 涨跌：正数 = 比上次便宜（跌）。跌用绿、涨用红。
// 文案与 Token 卡同源，都走 oil_price.m 的统一口径。
- (NSString *)oilDeltaText {
    return DeskOilDeltaText(_oil);
}

// 调价窗口：按 10 个工作日推算（用节假日日历排掉周末与法定假日），所以一律写「预计」。
- (NSString *)oilWindowLine {
    return DeskOilWindowLine(_oil, _calendar, _todayKey);
}

// 方向：模型判断，不是事实。没依据就写「涨跌待定」，不许只给一个箭头。
- (NSString *)oilTrendLine {
    return DeskOilTrendLine(_oil);
}

@end

#pragma mark - 卡片

@implementation DeskPayView {
    DeskPaySnapshot _snapshot;
    BOOL _hasSnapshot;

    NSString *_dateText;
    NSString *_primaryText;
    NSString *_roll12Text;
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

    NSUInteger _claimMask;   // 滚动窗口领取位掩码：bit i = 距可领末端（上月）i 个月（i=0 上月 … i=11 最早月）
    double _claimMonthly;    // 配置月薪：每领一月从大字扣除一次
    NSInteger _pressOnClaim; // 本次按下的窗口索引 0…11（-1=未命中药丸），与拖动互斥
    BOOL _claimHovered;      // 底部药丸行 hover 反馈

    // —— 动效状态 ——
    BOOL _claimMaskLoaded;      // 首次 updateClaimMask 只记状态，不播动画
    BOOL _claimAnimating;       // A · 领取点亮
    NSTimeInterval _claimElapsed;
    NSInteger _claimAnimIndex;  // 动效落在窗口第几格（0…10）
    double _claimFromValue;     // 大字动画起点
    double _claimDelta;         // ±月薪
    BOOL _eyeAnimating;         // B · 眼睛眨眼
    NSTimeInterval _eyeElapsed;
    BOOL _eyeToHidden;
    NSInteger _segStep;         // D · 新格余晖档：-1 灭，0…2 衰减
    NSInteger _yuanStep;        // D · 整元提亮档：-1 无，0…1 回落
    NSInteger _litSegPrev;      // 上一拍点亮的格数
    double _yuanPrev;           // 上一拍的整元数
}

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _phaseColor = DeskMuted();
        _dateText = @"";
        _primaryText = @"";
        _roll12Text = @"";
        _monthText = @"";
        _todayText = @"";
        _todayPctText = @"";
        _workedText = @"";
        _remainingText = @"";
        _phaseText = @"";
        _monthWorkdayText = @"";
        _yearWorkdayText = @"";
        _claimMask = 0;
        _claimMonthly = kDeskPayMonthlySalary;
        _pressOnClaim = -1;
        _segStep = -1;
        _yuanStep = -1;
    }
    return self;
}

// 从上往下排版，别扭着算 AppKit 的左下原点
- (BOOL)isFlipped { return YES; }

- (BOOL)isDragging { return _dragging; }

#pragma mark - 金额显隐

- (BOOL)amountHidden { return _amountHidden; }

- (void)setAmountHidden:(BOOL)hidden {
    if (_amountHidden == hidden) return;
    _amountHidden = hidden;
    // 眨眼只在真有窗口时播：离屏预览工具直接调 drawRect，没有帧表跟着推进
    if (self.window && _hasSnapshot) {
        _eyeAnimating = YES;
        _eyeElapsed = 0;
        _eyeToHidden = hidden;
        if (self.onNeedFrames) self.onNeedFrames();
    }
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

static NSInteger DeskPayClaimedCount(NSUInteger mask);
static double DeskPayClaimDeduction(NSUInteger mask, double monthly);

- (NSRect)eyeButtonRectForVerify { return [self eyeButtonRect]; }
- (NSUInteger)claimMaskForVerify { return _claimMask; }
- (double)claimMonthlyForVerify { return _claimMonthly; }
- (NSRect)claimPillRectForVerify:(NSInteger)index { return [self claimPillRectForIndex:index]; }
- (NSString *)claimWindowRangeForVerify { return [self claimWindowRange]; }
- (NSInteger)claimIndexAbsForVerify:(NSInteger)index { return [self claimAbsForIndex:index]; }
- (NSInteger)claimedMonthCountForVerify { return DeskPayClaimedCount(_claimMask); }
- (double)claimedDeductionForVerify { return DeskPayClaimDeduction(_claimMask, _claimMonthly); }
- (NSString *)currentPrimaryTextForVerify {
    return _amountHidden ? DeskPayMaskedAmountText : (_primaryText ?: @"");
}
- (NSString *)currentTodayTextForVerify {
    return _amountHidden ? DeskPayMaskedAmountText : (_todayText ?: @"");
}
- (BOOL)isAmountMaskedForVerify { return _amountHidden; }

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

// 领取扣除：大字 = 今年累计 − 已领月数 × 配置月薪，最低 0。今年累计行不受影响。
static NSInteger DeskPayClaimedCount(NSUInteger mask) {
    NSInteger n = 0;
    for (NSInteger m = 0; m < 12; m++) if (mask & (1UL << m)) n++;
    return n;
}
static double DeskPayClaimDeduction(NSUInteger mask, double monthly) {
    return (double)DeskPayClaimedCount(mask) * monthly;
}

- (void)updateClaimMask:(NSUInteger)mask monthly:(double)monthly {
    NSUInteger diff = _claimMask ^ mask;
    BOOL salaryChanged = fabs(_claimMonthly - monthly) > 0.0001;
    BOOL changed = (diff != 0) || salaryChanged;
    double before = _hasSnapshot
        ? MAX(_snapshot.yearEarned - DeskPayClaimDeduction(_claimMask, _claimMonthly), 0.0)
        : 0.0;
    _claimMask = mask;
    _claimMonthly = monthly;
    if (changed && !self.drawSuppressed) [self setNeedsDisplay:YES];
    // 大字随领取变化：强制刷新文本（走 updateSnapshot 的差分会比对新文本）
    if (changed && _hasSnapshot) [self updateSnapshot:_snapshot];
    // 只翻转了一格 = 用户点了节点：播一次性动效。窗口滚动会同时动多格，那不是点击。
    // 离屏预览没有窗口也没有帧表跟着推进，所以不播。
    if (changed && _hasSnapshot && _claimMaskLoaded && self.window && !salaryChanged &&
        diff != 0 && (diff & (diff - 1)) == 0) {
        NSInteger bit = 0;
        while (!(diff & (1UL << bit))) bit++;
        _claimAnimIndex = 11 - bit;
        _claimFromValue = before;
        _claimDelta = (mask & diff) ? -monthly : monthly;
        _claimElapsed = 0;
        _claimAnimating = YES;
        if (self.onNeedFrames) self.onNeedFrames();
    }
    _claimMaskLoaded = YES;
}

- (void)updateSnapshot:(DeskPaySnapshot)snapshot {
    BOOL previousBreakWindow = _snapshot.isBreakWindow;
    BOOL hadSnapshot = _hasSnapshot;
    _snapshot = snapshot;
    _hasSnapshot = YES;

    NSString *dateText = DeskPayDateText(snapshot);
    double primaryValue = snapshot.yearEarned - DeskPayClaimDeduction(_claimMask, _claimMonthly);
    if (primaryValue < 0) primaryValue = 0;
    NSString *primary = [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(primaryValue)];
    NSString *roll12 = [NSString stringWithFormat:@"今年 ¥ %@", DeskPayMoneyText(snapshot.yearEarned)];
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

    // 进账余晖：钱在流时，新格点亮 / 整元进账各起一拍，之后按拍衰减；钱停了收干净。
    // 两档都落在这一拍已有的重绘里，不占帧表。
    NSInteger litSeg = [self litSegmentCount];
    double yuan = floor(snapshot.todayEarned);
    BOOL flowing = snapshot.perSecond > 0 && !snapshot.isBreakWindow;
    NSInteger segStep = -1, yuanStep = -1;
    if (flowing && hadSnapshot) {
        segStep = (litSeg > _litSegPrev) ? 0
                : (_segStep < 0 ? -1 : (_segStep >= 2 ? -1 : _segStep + 1));
        yuanStep = (yuan > _yuanPrev) ? 0
                 : (_yuanStep < 0 ? -1 : (_yuanStep >= 1 ? -1 : _yuanStep + 1));
    }
    BOOL beatChanged = (segStep != _segStep) || (yuanStep != _yuanStep);
    _segStep = segStep;
    _yuanStep = yuanStep;
    _litSegPrev = litSeg;
    _yuanPrev = yuan;

    NSColor *color = [self phaseColor];
    BOOL same = _phaseText.length > 0
        && [dateText isEqualToString:_dateText]
        && [primary isEqualToString:_primaryText]
        && [roll12 isEqualToString:_roll12Text]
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
    if (same && !beatChanged) return;

    _dateText = dateText;
    _primaryText = primary;
    _roll12Text = roll12;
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
- (NSString *)roll12TextForVerify { return _roll12Text ?: @""; }
- (NSString *)phaseTextForVerify { return _phaseText ?: @""; }
- (NSString *)todayTextForVerify { return _todayText ?: @""; }
- (NSString *)monthTextForVerify { return _monthText ?: @""; }
- (NSString *)todayPctTextForVerify { return _todayPctText ?: @""; }
- (NSString *)workedTextForVerify { return _workedText ?: @""; }
- (NSString *)remainingTextForVerify { return _remainingText ?: @""; }
- (NSString *)monthWorkdayTextForVerify { return _monthWorkdayText ?: @""; }
- (NSString *)yearWorkdayTextForVerify { return _yearWorkdayText ?: @""; }

#pragma mark - 绘制

// 分段进度条的总格数与点亮格数：余晖落在哪一格、画多少格，两边必须同一把尺。
- (NSInteger)totalSegmentCount {
    NSRect tile = NSMakeRect(12.0, kTileTop, NSWidth(self.bounds) - 24.0, kTileH);
    CGFloat tx = NSMinX(tile) + 5.0;
    CGFloat tr = NSMaxX(tile) - 2.0;
    return (NSInteger)(((tr - tx) - 4.0) / 4.0);
}

- (NSInteger)litSegmentCount {
    NSInteger total = [self totalSegmentCount];
    double prog = MIN(MAX(_snapshot.todayProgress, 0.0), 1.0);
    return MIN(MAX((NSInteger)floor((double)total * prog), 0), total);
}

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
                font, color, PayShadowNone, NSTextAlignmentCenter);
}

// 眼睛按钮：14pt 圆底（墨底 55% + 状态色描边），内部画睁眼/闭眼斜线。
// 睁眼=金额可见（青），闭眼=已隐藏（弱化灰）；hover 提高描边与图标亮度。
- (void)drawEyeButton {
    NSRect r = [self eyeButtonRect];
    // 眨眼：眼睑 200ms 内合上再睁开；斜杠与色调在过半那一刻换边
    CGFloat lid = 1.0;
    CGFloat slashA = _amountHidden ? 1.0 : 0.0;
    CGFloat pupilA = _amountHidden ? 0.0 : 1.0;
    BOOL muted = _amountHidden;
    if (_eyeAnimating) {
        double p = MIN(MAX(_eyeElapsed / kPayEyeBlink, 0.0), 1.0);
        lid = (CGFloat)(1.0 - (1.0 - kPayEyeLidMin) * sin(M_PI * p));
        double half = kPayEyeBlink * 0.5;
        slashA = (CGFloat)(_eyeToHidden ? MIN(MAX((_eyeElapsed - half) / half, 0.0), 1.0)
                                        : MIN(MAX(1.0 - _eyeElapsed / half, 0.0), 1.0));
        pupilA = 1.0 - slashA;
        muted = ((_eyeElapsed > half) == _eyeToHidden);
    }
    NSColor *tone = muted ? DeskMuted() : DeskCyan();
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

    // 眼睛轮廓：横向橄榄形（两条对称二次曲线）；眨眼时上下两条控制点一起往中线收
    NSRect e = NSInsetRect(r, 3.0, 4.2);
    CGFloat midY = NSMidY(e);
    CGFloat halfH = NSHeight(e) / 2.0 * lid;
    NSBezierPath *iris = [NSBezierPath bezierPath];
    [iris moveToPoint:NSMakePoint(NSMinX(e), midY)];
    [iris curveToPoint:NSMakePoint(NSMaxX(e), midY)
        controlPoint1:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.28, midY + halfH)
        controlPoint2:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.72, midY + halfH)];
    [iris curveToPoint:NSMakePoint(NSMinX(e), midY)
        controlPoint1:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.72, midY - halfH)
        controlPoint2:NSMakePoint(NSMinX(e) + NSWidth(e) * 0.28, midY - halfH)];
    iris.lineWidth = 1.1;
    [[tone colorWithAlphaComponent:iconA] setStroke];
    [iris stroke];

    if (slashA > 0.001) {
        // 闭眼：一条斜杠穿过眼睛
        NSBezierPath *slash = [NSBezierPath bezierPath];
        [slash moveToPoint:NSMakePoint(NSMinX(r) + 3.4, NSMaxY(r) - 3.4)];
        [slash lineToPoint:NSMakePoint(NSMaxX(r) - 3.4, NSMinY(r) + 3.4)];
        slash.lineWidth = 1.2;
        [[tone colorWithAlphaComponent:iconA * slashA] setStroke];
        [slash stroke];
    }
    if (pupilA > 0.001) {
        // 睁眼：中心瞳孔实心圆，跟着眼睑一起压扁
        CGFloat pr = 1.5;
        NSRect pupil = NSMakeRect(NSMidX(r) - pr, NSMidY(r) - pr * lid, pr * 2.0, pr * 2.0 * lid);
        [[tone colorWithAlphaComponent:iconA * pupilA] setFill];
        [[NSBezierPath bezierPathWithOvalInRect:pupil] fill];
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    NSRect b = self.bounds;
    if (!_hasSnapshot) return;
    // 文字一律带 2pt 投影：次级文字没有投影会在亮壁纸上糊掉；
    // 投影只往下伸约 3pt，排版留白已按它算过。
    PayShadow shadow = PayShadowStrong;
    CGFloat plateR = kRadius;

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:plateR yRadius:plateR];
    [clip addClip];
    // 和系统状态卡、活动监视器同一档：墨底 56% + 青描边 14%。
    // 旧版这里完全透底，白壁纸上像一块没有边界的浮字玻璃。
    DeskDrawInkPlate(b, kRadius, 0.56, 0.14);
    // 2026-12-03：按反馈移除四角 L 形准星，卡面不再有角标。
    CGFloat right = NSMaxX(b) - kPadR;

    // 日期行：整卡最上一行，10pt，弱化但看得清
    PayDrawText(_dateText, NSMakeRect(kPadL, kDateTop, right - kPadL, 13.0),
                [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium],
                [DeskPaper() colorWithAlphaComponent:kInkDate], PayShadowLight, NSTextAlignmentLeft);

    // 状态胶囊与日期同行，右对齐；左侧不再放「本月已到账」标签，金额直接呈现
    [self drawPill:_phaseText color:_phaseColor];
    [self drawEyeButton];

    // 金额行：主金额金色 22pt，右侧「近12月」单行、与主金额底部基线对齐。
    // 隐藏态把主金额和今日金额换成等宽掩码（灰色弱化），字号/坐标与其它行一律不动。
    NSString *realAmount = _primaryText ?: @"";
    if (_claimAnimating) {
        double p = PayEaseOutCubic(_claimElapsed / kPayAmountTween);
        realAmount = [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(_claimFromValue + _claimDelta * p)];
    }
    CGFloat realAlpha = 1.0, maskAlpha = 0.0;
    if (_eyeAnimating) {
        PayMaskFadeAlpha(_eyeElapsed, _eyeToHidden, &realAlpha, &maskAlpha);
    } else if (_amountHidden) {
        realAlpha = 0.0;
        maskAlpha = 1.0;
    }
    NSFont *rollFont = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    CGFloat rollW = PayTextWidth(_roll12Text, rollFont);
    CGFloat amountRight = right - rollW - 10.0;
    CGFloat amountW = MAX(40.0, amountRight - kPadL);
    CGFloat amountSize = 22.0;
    NSFont *amountFont = PayMono(amountSize, NSFontWeightBold);
    // 字号由真实金额决定，掩码沿用同一字号 —— 切换显隐时排版零跳动。
    // 领取动效期间大字在旧值与新值之间滚，字号按两者里更宽的那个算，数字不会挤出矩形。
    NSString *fitText = _primaryText ?: @"";
    if (_claimAnimating) {
        NSString *fromText = [NSString stringWithFormat:@"¥ %@", DeskPayMoneyText(_claimFromValue)];
        if (PayTextWidth(fromText, amountFont) > PayTextWidth(fitText, amountFont)) fitText = fromText;
        if (PayTextWidth(realAmount, amountFont) > PayTextWidth(fitText, amountFont)) fitText = realAmount;
    }
    while (amountSize > 17.0 && PayTextWidth(fitText, amountFont) > amountW) {
        amountSize -= 1.0;
        amountFont = PayMono(amountSize, NSFontWeightBold);
    }
    NSRect amountRect = NSMakeRect(kPadL, kAmountTop, amountW, 28.0);
    PayDrawTextFaded(realAmount, amountRect, amountFont, DeskGold(), shadow, NSTextAlignmentLeft, realAlpha);
    PayDrawTextFaded(DeskPayMaskedAmountText, amountRect, amountFont,
                     [DeskPaper() colorWithAlphaComponent:0.42], shadow, NSTextAlignmentLeft, maskAlpha);
    // ±月薪浮字：只在金额可见时画，隐藏态不能把月薪漏出来
    if (_claimAnimating && !_amountHidden && _claimElapsed < kPayDeltaDur) {
        double dp = _claimElapsed / kPayDeltaDur;
        CGFloat a = (CGFloat)(dp < 0.18 ? dp / 0.18 : 1.0 - (dp - 0.18) / 0.82);
        CGFloat rise = (CGFloat)(-kPayDeltaRise * (1.0 - pow(1.0 - dp, 2.0)));
        NSString *deltaText = [NSString stringWithFormat:@"%@¥%@", _claimDelta < 0 ? @"−" : @"+",
                               [NSNumberFormatter localizedStringFromNumber:@(llround(fabs(_claimDelta)))
                                                              numberStyle:NSNumberFormatterDecimalStyle]];
        CGFloat dx = kPadL + PayTextWidth(realAmount, amountFont) + 8.0;
        PayDrawTextFaded(deltaText, NSMakeRect(dx, kAmountTop + 3.0 + rise, 90.0, 14.0),
                         PayMono(10.0, NSFontWeightSemibold),
                         _claimDelta < 0 ? DeskRGB(255, 43, 214, 1.0) : DeskCyan(),
                         PayShadowLight, NSTextAlignmentLeft, a);
    }
    PayDrawText(_roll12Text, NSMakeRect(right - rollW, kYearTop, rollW, 13.0),
                rollFont, [DeskPaper() colorWithAlphaComponent:kInkSecondary], PayShadowLight,
                NSTextAlignmentRight);

    // 月进度：左百分比 + 3.5pt 细条
    NSFont *pctFont = PayMono(10.0, NSFontWeightSemibold);
    PayDrawText(_monthText, NSMakeRect(kPadL, kMonthPctTop, 46.0, 13.0),
                pctFont, [DeskPaper() colorWithAlphaComponent:kInkSecondary], PayShadowLight,
                NSTextAlignmentLeft);
    PayDrawBar(NSMakeRect(kPadL + 48.0, kMonthBarTop, right - (kPadL + 48.0), 3.5),
               _snapshot.monthProgress, NO, 0.55);

    // 今日区 T1：无角标、无框——极淡横向网格底 + 分段胶囊进度 + 胶囊百分比（不画顶部扫描线）。
    NSRect tile = NSMakeRect(12.0, kTileTop, NSWidth(b) - 24.0, kTileH);
    CGFloat tx = NSMinX(tile) + 5.0;
    CGFloat tr = NSMaxX(tile) - 2.0;

    // 极淡横向网格：每 4pt 一条 1pt 青线（alpha 0.015），只铺数据区，不画封闭边框。
    [[DeskCyan() colorWithAlphaComponent:0.015] setFill];
    for (CGFloat y = NSMinY(tile); y < NSMaxY(tile) - 1.0; y += 4.0) {
        NSRectFillUsingOperation(NSMakeRect(NSMinX(tile), y, NSWidth(tile), 1.0),
                                 NSCompositingOperationSourceOver);
    }
    // 左侧青微渐变底：青 5% → 70% 处全透明
    NSGradient *tileGlow = [[NSGradient alloc] initWithColors:@[
        [DeskCyan() colorWithAlphaComponent:0.05], [NSColor clearColor],
    ] atLocations:(const CGFloat[]){0.0, 0.70} colorSpace:[NSColorSpace deviceRGBColorSpace]];
    [tileGlow drawInRect:tile angle:0.0];
    // ▸ 提示符 + 字距拉开的青标签；金额右移避免与提示符重叠。
    PayDrawText(@"▸ 今日已赚", NSMakeRect(tx, kTileTop + 5.0, 66.0, 13.0),
                [NSFont systemFontOfSize:9.0 weight:NSFontWeightSemibold],
                [DeskCyan() colorWithAlphaComponent:0.95], PayShadowLight, NSTextAlignmentLeft);
    NSRect todayRect = NSMakeRect(tx + 68.0, kTileTop + 1.0, 100.0, 18.0);
    PayDrawTodayAmount(_todayText ?: @"", todayRect, PayMono(15.0, NSFontWeightBold), DeskGold(),
                       PayShadowLight, realAlpha, _yuanStep >= 0 ? PayYuanTint(_yuanStep) : nil);
    PayDrawTextFaded(DeskPayMaskedAmountText, todayRect, PayMono(15.0, NSFontWeightBold),
                     [DeskPaper() colorWithAlphaComponent:0.42], PayShadowLight, NSTextAlignmentLeft, maskAlpha);

    // 百分比胶囊：青描边 + 青 8% 底 + 青字，呼应顶部状态胶囊。
    NSFont *tpFont = PayMono(9.0, NSFontWeightSemibold);
    CGFloat tpW = PayTextWidth(_todayPctText, tpFont) + 14.0;
    NSRect tpRect = NSMakeRect(tr - tpW, kTileTop + 4.0, tpW, 14.0);
    NSBezierPath *tpPill = [NSBezierPath bezierPathWithRoundedRect:tpRect
                                                           xRadius:NSHeight(tpRect) / 2.0
                                                           yRadius:NSHeight(tpRect) / 2.0];
    [[DeskCyan() colorWithAlphaComponent:0.08] setFill];
    [tpPill fill];
    [[DeskCyan() colorWithAlphaComponent:0.45] setStroke];
    tpPill.lineWidth = 0.5;
    [tpPill stroke];
    PayDrawText(_todayPctText, NSMakeRect(NSMinX(tpRect) + 7.0, NSMinY(tpRect) + 1.0,
                                          NSWidth(tpRect) - 14.0, 12.0),
                tpFont, DeskCyan(), PayShadowNone, NSTextAlignmentCenter);

    // 分段胶囊进度：近黑墨底全圆角轨 + 密集竖格（4pt 节距 / 2pt 格宽 / 2pt 间隔），
    // 左侧填充格用青（午休琥珀），最左端一条青色竖标。末端不再放发光点。
    BOOL frozen = (_snapshot.phase == DeskPayPhaseBreak ||
                   (_snapshot.isHoliday && _snapshot.isBreakWindow));
    NSRect tbar = NSMakeRect(tx, kTileTop + 26.0, tr - tx, 6.0);
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:tbar
                                                          xRadius:NSHeight(tbar) / 2.0
                                                          yRadius:NSHeight(tbar) / 2.0];
    [[DeskInk() colorWithAlphaComponent:0.82] setFill];
    [track fill];
    [[DeskCyan() colorWithAlphaComponent:0.10] setStroke];
    track.lineWidth = 0.5;
    [track stroke];

    NSColor *barTone = frozen ? PayAmber() : DeskCyan();
    CGFloat pitch = 4.0, segW = 2.0, segH = 3.0;
    CGFloat segY = NSMidY(tbar) - segH / 2.0;
    NSInteger totalSeg = [self totalSegmentCount];
    NSInteger litSeg = [self litSegmentCount];
    for (NSInteger k = 0; k < totalSeg; k++) {
        CGFloat x = NSMinX(tbar) + 2.0 + (CGFloat)k * pitch;
        NSRect seg = NSMakeRect(x, segY, segW, segH);
        if (k < litSeg) {
            [barTone setFill];
        } else {
            [[DeskPaper() colorWithAlphaComponent:0.13] setFill];
        }
        NSRectFillUsingOperation(seg, NSCompositingOperationSourceOver);
    }
    // 新格余晖：刚点亮的那一格叠一层亮白，按拍衰减（搭 1Hz 班车，不占帧表）
    if (_segStep >= 0 && _segStep < 3 && litSeg > 0) {
        CGFloat gx = NSMinX(tbar) + 2.0 + (CGFloat)(litSeg - 1) * pitch;
        CGFloat ga = (CGFloat)kPaySegAfter[_segStep];
        NSShadow *glow = [NSShadow new];
        glow.shadowColor = [barTone colorWithAlphaComponent:ga];
        glow.shadowBlurRadius = 2.0;
        glow.shadowOffset = NSZeroSize;
        [NSGraphicsContext saveGraphicsState];
        [glow set];
        [[NSColor colorWithSRGBRed:0.95 green:0.99 blue:1.0 alpha:ga * 0.95] setFill];
        NSRectFillUsingOperation(NSMakeRect(gx, segY, segW, segH), NSCompositingOperationSourceOver);
        [NSGraphicsContext restoreGraphicsState];
    }
    // 最左端青色竖标：即使进度为 0 也保留，作为轨道起点标识。
    [[barTone colorWithAlphaComponent:0.95] setFill];
    NSRectFillUsingOperation(NSMakeRect(NSMinX(tbar) + 1.0, segY, 1.5, segH),
                             NSCompositingOperationSourceOver);

    PayDrawText(_workedText, NSMakeRect(tx, kTileTop + 34.0, 130.0, 13.0),
                PayMono(9.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:kInkValue], PayShadowLight, NSTextAlignmentLeft);
    PayDrawText(_remainingText, NSMakeRect(tr - 130.0, kTileTop + 34.0, 130.0, 13.0),
                PayMono(9.0, NSFontWeightMedium),
                [DeskPaper() colorWithAlphaComponent:kInkLabel], PayShadowLight,
                NSTextAlignmentRight);

    // 按反馈移除发丝线（红框第二根），工作日行直接跟在今日区下方。
    NSFont *wdFont = PayMono(10.0, NSFontWeightSemibold);
    CGFloat wdValueX = kPadL + 56.0;
    // 行首青点（3pt 圆点，非角标）+ 标签；数值里数字用青色高亮。
    [[DeskCyan() colorWithAlphaComponent:0.85] setFill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kPadL, kWorkdayTop1 + 5.0, 3.0, 3.0)] fill];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(kPadL, kWorkdayTop2 + 5.0, 3.0, 3.0)] fill];
    NSFont *wdLabelFontSmall = [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium];
    PayDrawText(@"本月工作日", NSMakeRect(kPadL + 8.0, kWorkdayTop1, 48.0, 13.0), wdLabelFontSmall,
                [DeskPaper() colorWithAlphaComponent:kInkLabel], PayShadowLight, NSTextAlignmentLeft);
    PayDrawTextHighlightDigits(_monthWorkdayText, NSMakeRect(wdValueX, kWorkdayTop1, right - wdValueX, 13.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:kInkValue], DeskCyan(), PayShadowLight,
                NSTextAlignmentLeft);
    PayDrawText(@"今年工作日", NSMakeRect(kPadL + 8.0, kWorkdayTop2, 48.0, 13.0), wdLabelFontSmall,
                [DeskPaper() colorWithAlphaComponent:kInkLabel], PayShadowLight, NSTextAlignmentLeft);
    PayDrawTextHighlightDigits(_yearWorkdayText, NSMakeRect(wdValueX, kWorkdayTop2, right - wdValueX, 13.0),
                wdFont, [DeskPaper() colorWithAlphaComponent:kInkValue], DeskCyan(), PayShadowLight,
                NSTextAlignmentLeft);

    // 底部领取区：发丝线 + 12 无数字发光节点（旧→新），不侵入卡片外框。
    [self drawClaimTrack];
}

// 12 药丸格子：等分 12 列 + 3pt gap，命中与绘制共用同一套几何。
// index 0…11 为窗口顺序（旧→新），11=当前月。
- (NSRect)claimPillRectForIndex:(NSInteger)index {
    CGFloat left = 11.0;
    CGFloat gap = 3.0;
    CGFloat total = NSWidth(self.bounds) - left * 2.0;
    CGFloat w = (total - gap * 11.0) / 12.0;
    CGFloat x = left + (CGFloat)index * (w + gap);
    return NSMakeRect(round(x), kPayClaimTrackTop, round(w), kPayClaimPillH);
}

// 窗口索引 → 绝对月。abs = year*12+(month-1)；窗口含当月，index 11 = 当前月，index 0 = 11 个月前。
- (NSInteger)claimAbsForIndex:(NSInteger)index {
    NSInteger curAbs = (NSInteger)_snapshot.year * 12 + ((NSInteger)_snapshot.month - 1);
    return curAbs - (11 - index);
}

// 窗口区间文案：「2025.04 — 2026.03」，标签行与校验口共用。
- (NSString *)claimWindowRange {
    NSInteger first = [self claimAbsForIndex:0];
    NSInteger last = [self claimAbsForIndex:11];
    return [NSString stringWithFormat:@"%ld.%02ld — %ld.%02ld",
            (long)(first / 12), (long)(first % 12 + 1),
            (long)(last / 12), (long)(last % 12 + 1)];
}

- (void)drawClaimTrack {
    // 上方仅一条发丝分隔线：窗口标签行已移除，不再画「近12个月 · 区间」。
    NSRect sep = NSMakeRect(11.0, kPayClaimSepTop, NSWidth(self.bounds) - 22.0, 1.0);
    [[DeskCyan() colorWithAlphaComponent:0.10] setFill];
    NSRectFillUsingOperation(sep, NSCompositingOperationSourceOver);

    NSInteger curAbs = (NSInteger)_snapshot.year * 12 + ((NSInteger)_snapshot.month - 1);
    for (NSInteger i = 0; i < 12; i++) {
        NSRect r = [self claimPillRectForIndex:i];
        NSInteger abs = curAbs - (11 - i);
        BOOL claimed = (_claimMask & (1UL << (11 - i))) != 0;
        BOOL isCurrent = (i == 11) && !claimed;
        BOOL hovered = (_pressOnClaim == i) && i < 11;   // 当前月只读：按下也不给高亮反馈

        // 年份分界线：本格年份 != 前一格年份时，在左缘画品红细线（跨年识别）。
        if (i > 0) {
            NSInteger prevAbs = curAbs - (11 - (i - 1));
            if (abs / 12 != prevAbs / 12) {
                NSRect yr = NSMakeRect(NSMinX(r) - 2.0, NSMinY(r) + 2.0, 1.5, NSHeight(r) - 4.0);
                [DeskRGB(255, 43, 214, 0.55) setFill];
                NSRectFillUsingOperation(yr, NSCompositingOperationSourceOver);
            }
        }

        // 5pt 发光圆点（无数字）：已领青实心+双层光环、当前月金+脉冲环、未领暗空心。
        CGFloat cx = NSMidX(r), cy = NSMidY(r);
        NSColor *tone = nil;
        if (claimed) tone = DeskCyan();
        else if (isCurrent) tone = DeskGold();
        else tone = [DeskPaper() colorWithAlphaComponent:(hovered ? 0.92 : 0.28)];

        if (claimed || isCurrent) {
            // 光晕 + 外环：科技感双层结构（静态环代替逐帧脉冲，避免 60fps 常开）
            NSRect halo = NSMakeRect(cx - 5.0, cy - 5.0, 10.0, 10.0);
            [[tone colorWithAlphaComponent:isCurrent ? 0.12 : 0.10] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:halo] fill];
            NSRect ring = NSMakeRect(cx - 4.0, cy - 4.0, 8.0, 8.0);
            [tone setStroke];
            NSBezierPath *ringPath = [NSBezierPath bezierPathWithOvalInRect:ring];
            ringPath.lineWidth = 0.8;
            [ringPath stroke];
        } else if (hovered) {
            NSRect ring = NSMakeRect(cx - 4.0, cy - 4.0, 8.0, 8.0);
            [[DeskCyan() colorWithAlphaComponent:0.55] setStroke];
            NSBezierPath *ringPath = [NSBezierPath bezierPathWithOvalInRect:ring];
            ringPath.lineWidth = 0.8;
            [ringPath stroke];
        }

        // 领取动效：三圈扩散环错开 80ms，半径 4→15pt、alpha .85→0；卡片圆角会把越界部分裁掉
        BOOL animating = _claimAnimating && (i == _claimAnimIndex);
        if (animating) {
            for (NSInteger k = 0; k < 3; k++) {
                double lt = _claimElapsed - (double)k * kPayClaimRippleStagger;
                if (lt < 0 || lt > kPayClaimRippleDur) continue;
                double p = lt / kPayClaimRippleDur;
                CGFloat rr = kPayClaimRippleR0 + (kPayClaimRippleR1 - kPayClaimRippleR0) * PayEaseOutCubic(p);
                NSBezierPath *rp = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(cx - rr, cy - rr, rr * 2.0, rr * 2.0)];
                [[DeskCyan() colorWithAlphaComponent:kPayClaimRippleAlpha * (1.0 - p)] setStroke];
                rp.lineWidth = 0.8;
                [rp stroke];
            }
        }

        CGFloat coreR = 2.5;
        if (animating) {
            double pp = MIN(MAX(_claimElapsed / kPayClaimPopDur, 0.0), 1.0);
            coreR = 2.5 * (1.0 + (kPayClaimPopScale - 1.0) * sin(M_PI * pp));
        }
        NSRect core = NSMakeRect(cx - coreR, cy - coreR, coreR * 2.0, coreR * 2.0);
        NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:core];
        if (claimed || isCurrent) {
            [tone setFill];
            [dot fill];
        } else {
            [tone setFill];
            [dot fill];
            [DeskMuted() setStroke];
            dot.lineWidth = 0.6;
            [dot stroke];
        }
    }
}

#pragma mark - 动效

// 帧表每拍调一次：只推进动效时钟，不碰数据。播完那一拍把状态落定并标脏一次，帧表随后自然停。
- (void)tick:(NSTimeInterval)dt {
    if (!(dt > 0) || dt > 1.0) dt = 1.0 / 60.0;
    BOOL dirty = NO;
    if (_claimAnimating) {
        _claimElapsed += dt;
        if (_claimElapsed >= kPayDeltaDur) _claimAnimating = NO;
        dirty = YES;
    }
    if (_eyeAnimating) {
        _eyeElapsed += dt;
        if (_eyeElapsed >= kPayEyeBlink) {
            _eyeAnimating = NO;
            _eyeElapsed = 0;
        }
        dirty = YES;
    }
    if (dirty && !self.drawSuppressed) [self setNeedsDisplay:YES];
}

- (BOOL)needsRedraw {
    return (_claimAnimating || _eyeAnimating) && !self.drawSuppressed;
}

// 眼睛眨眼 200ms 要 60fps 才看得出开合；领取点亮 600ms 走 20fps 档就够。
- (BOOL)needsHighFrameRate {
    return _eyeAnimating && !self.drawSuppressed;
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
        [self setClaimHovered:NO];
        return;
    }
    NSPoint mouse = [NSEvent mouseLocation];
    BOOL inside = NSPointInRect(mouse, w.frame);
    // 浮层与卡片不重叠（贴在右侧），指针移过去点同步按钮时会离开卡片 frame。
    // 把宿主给的浮层 frame 也算 hover，避免 pollHover 收起浮层导致按钮点不到。
    if (!inside && !NSEqualRects(_hoverExtraRect, NSZeroRect)) {
        inside = NSPointInRect(mouse, _hoverExtraRect);
    }
    [self setHoverShown:inside];
    if (inside) {
        NSPoint base = [w convertPointFromScreen:[NSEvent mouseLocation]];
        NSPoint local = [self convertPoint:base fromView:nil];
        [self setEyeHovered:NSPointInRect(local, [self eyeButtonRect])];
        [self setClaimHovered:NSPointInRect(local,
            NSMakeRect(11.0, kPayClaimTrackTop, NSWidth(self.bounds) - 22.0, kPayClaimPillH))];
        if (self.onHover) self.onHover(YES);
    } else {
        [self setEyeHovered:NO];
        [self setClaimHovered:NO];
    }
}

- (void)setClaimHovered:(BOOL)hovered {
    if (_claimHovered == hovered) return;
    _claimHovered = hovered;
    if (!self.drawSuppressed) [self setNeedsDisplay:YES];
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
    // 指针可能正移向浮层按钮：落在额外 hover 区就不要收起。
    if (!NSEqualRects(_hoverExtraRect, NSZeroRect) &&
        NSPointInRect([NSEvent mouseLocation], _hoverExtraRect)) return;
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
    // 底部药丸命中：窗口索引 0…11，-1=未命中。命中后不走拖动链。
    _pressOnClaim = -1;
    for (NSInteger i = 0; i < 12; i++) {
        if (NSPointInRect(p, [self claimPillRectForIndex:i])) { _pressOnClaim = i; break; }
    }
    if (_pressOnEye || _pressOnClaim >= 0) {
        _pressMoved = NO;
        _dragging = NO;
        if (!self.drawSuppressed) [self setNeedsDisplay:YES];
        return;
    }
    _pressMoved = NO;
    _dragStartMouse = [NSEvent mouseLocation];
    _frameAtDragStart = self.window ? self.window.frame : NSZeroRect;
    _dragging = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    (void)event;
    if (_pressOnEye || _pressOnClaim >= 0) return;   // 眼睛/药丸按下期间不拖动卡片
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
    if (_pressOnEye || _pressOnClaim >= 0) {
        BOOL onEye = _pressOnEye && NSPointInRect(p, [self eyeButtonRect]);
        NSInteger pressedClaim = _pressOnClaim;
        BOOL onClaim = pressedClaim >= 0 && NSPointInRect(p, [self claimPillRectForIndex:pressedClaim]);
        _pressOnEye = NO;
        _pressOnClaim = -1;
        if (!self.drawSuppressed) [self setNeedsDisplay:YES];
        if (onEye && self.onToggleAmountVisibility) self.onToggleAmountVisibility();
        // 当前月（index 11）只读：拦截点击但不触发领取/撤销，也不进入拖动链。
        if (onClaim && pressedClaim < 11 && self.onToggleClaimIndex) self.onToggleClaimIndex(pressedClaim);
        return;
    }
    BOOL moved = _pressMoved;
    _pressMoved = NO;
    _dragging = NO;
    if (!self.locked && moved && self.onUserMove) self.onUserMove();
}

@end
