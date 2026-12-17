#import "usage_view.h"
#import "desk_art.h"
#import <QuartzCore/QuartzCore.h>

const CGFloat kUsageViewWidth = 272;
const CGFloat kUsageViewHeight = 192;

// —— 卡面排版表 ——
// 全部按「自卡顶往下」的距离写（要加高/加行时只改这张表）。
// AppKit 的 rect 是左下原点，所以实际 y = 高度 − (顶距 + 行高)，见 DeskUsageY()。
//
// 2026-12-10 加高 216→232：上下留白原来只有 3/5pt，内容贴顶贴底（用户实机截图反馈）。
// 现在上下各留 12pt，与金钱计数器的 12pt 顶距同档。卡面排版表整体 +9，内部行距不动。
// 加高方向：默认落点是顶锚定（左上角），往下长，下方无组件；拖成底锚定的落点会往上长，
// 若上方贴着别的组件，拖一下位置即可（位置是逐窗记忆的）。
// 同日按用户要求去掉「来源 TOP1」与「最近一次」两行（卡面不再画，数据仍在账本与今日明细浮层里），
// 腾出的高度不留在卡里（不然中间空一大块），卡高收回 192，上下留白仍是 12pt。
static const CGFloat kUsageRowLabelToken = 12;    // 「今日 TOKEN」
static const CGFloat kUsageRowBigNumber = 25;    // 主数字
static const CGFloat kUsageRowTokensUnit = 28;    // TOKENS
static const CGFloat kUsageRowCalls = 35;         // N 次调用
static const CGFloat kUsageSep1 = 61;             // 第一条分隔线
static const CGFloat kUsageRowTitle7d = 64;       // 「近 7 天 · 每天用量」
static const CGFloat kUsageRowBars = 81;          // 柱图顶
static const CGFloat kUsageBarHeight = 20;        // 柱高（数值行接手了「量级」的表达，柱子只管形状）
static const CGFloat kUsageRowDailyValues = 103;   // 每根柱子下面那行数值（每天多少 token）
static const CGFloat kUsageRowDayLabels = 116;    // 日期
static const CGFloat kUsageSep2 = 135;            // 油价块分隔线（原来分隔线在这里）
static const CGFloat kUsageRowOil1 = 139;         // 上海 92 号汽油 + 现价 + 涨跌
static const CGFloat kUsageRowOil2 = 153;         // 调价窗口 + 还有几天
static const CGFloat kUsageRowOil3 = 167;         // 预计方向 + 依据

// 排版常量与磁盘卡同一套：16pt 边距、14pt 圆角、10pt 起步字。
static const CGFloat kUsagePad = 16.0;
static const CGFloat kUsageRadius = 14.0;
static const NSTimeInterval kDeskUsageRollDuration = 0.45;

// 顶距（自卡顶）→ 左下原点的 y
static inline CGFloat DeskUsageY(CGFloat topDown, CGFloat h) {
    return kUsageViewHeight - (topDown + h);
}

// 每天那一行的数值：上万走「X.X万」（卡面别处也是这个口径），不到一万给原值。
static NSString *DeskUsageDailyValueText(NSInteger v) {
    if (v >= 10000) return [NSString stringWithFormat:@"%.1f万", v / 10000.0];
    return [NSNumberFormatter localizedStringFromNumber:@(v)
                                            numberStyle:NSNumberFormatterDecimalStyle];
}

static NSString *DeskUsageFormatCount(NSInteger v) {
    return [NSNumberFormatter localizedStringFromNumber:@(v)
                                            numberStyle:NSNumberFormatterDecimalStyle];
}
static NSString *DeskUsageFormatWan(NSInteger v) {
    if (v < 10000) return [NSString stringWithFormat:@"%ld", (long)v];
    return [NSString stringWithFormat:@"%.1f万", v / 10000.0];
}
// 近 7 天日期标签：前 6 天显示北京时间日号，末位显示"今"。
static NSString *DeskUsageDayLabel(NSInteger indexFromOldest, NSInteger total) {
    if (indexFromOldest == total - 1) return @"今";
    NSTimeInterval at = [NSDate date].timeIntervalSince1970
                      - (total - 1 - indexFromOldest) * 86400.0;
    time_t t = (time_t)(at + 8 * 3600);
    struct tm utc; gmtime_r(&t, &utc);
    return [NSString stringWithFormat:@"%02d", utc.tm_mday];
}
static NSString *DeskUsageTime(NSTimeInterval at) {
    time_t t = (time_t)(at + 8 * 3600);
    struct tm utc; gmtime_r(&t, &utc);
    return [NSString stringWithFormat:@"%02d:%02d", utc.tm_hour, utc.tm_min];
}
// 与磁盘卡同款等宽数字字体（Menlo 的 0 带斜杠，不用它）。
static NSFont *DeskUsageMono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}
// 与磁盘卡 DiskAttrs 同款文字属性：深色底上的柔和投影，保证壁纸变化后仍读得清。
static NSDictionary *DeskUsageAttrs(NSFont *font, NSColor *color, BOOL shadow) {
    NSMutableDictionary *a = [@{NSFontAttributeName: font,
                                NSForegroundColorAttributeName: color} mutableCopy];
    if (shadow) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.88];
        sh.shadowBlurRadius = 2.0;
        sh.shadowOffset = CGSizeMake(0, -1.0);
        a[NSShadowAttributeName] = sh;
    }
    return a;
}
static void DeskUsageDrawText(NSString *text, NSRect rect, NSFont *font,
                              NSColor *color, BOOL shadow, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [DeskUsageAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}

// 盖子合上时的琥珀提醒色：与金钱计数器 PayAmber 同值（#FFB020），别再引第三支暖色。
static NSColor *DeskUsageAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:176.0 / 255.0 blue:32.0 / 255.0 alpha:1.0];
}

// 盖子开合图标（方案 B 实心剪影 + 屏幕微光）：底座胶囊 + 绕左铰链立起的盖板，
// 盖面内嵌暗色「屏幕」；开盖青白带微光、合盖琥珀贴合无光。
// 画布 44×32（与设计稿 CSS 原型同一套坐标，y 自底向上），等比映射进 box 居中。
static void DeskUsageDrawLidIcon(NSRect box, BOOL closed, NSColor *color) {
    CGFloat s = NSHeight(box) / 32.0;
    if (s <= 0) return;
    CGFloat w = 44.0 * s;
    CGFloat x0 = NSMinX(box) + (NSWidth(box) - w) / 2.0;
    CGFloat y0 = NSMinY(box);
    NSGraphicsContext *gc = [NSGraphicsContext currentContext];
    [gc saveGraphicsState];

    // 底座胶囊 (3,3.5)-(39,9)
    NSRect base = NSMakeRect(x0 + 3 * s, y0 + 3.5 * s, 36 * s, 5.5 * s);
    NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:base xRadius:2.75 * s yRadius:2.75 * s];
    [color setFill]; [bp fill];

    // 盖板 (5,7)-(32,13)：开=绕铰链 (7.5,10) 逆时针 72° 立起；合=平移 +6 贴合。
    NSRect lidR = NSMakeRect(x0 + 5 * s, y0 + 7 * s, 27 * s, 6 * s);
    [gc saveGraphicsState];
    NSAffineTransform *t = [NSAffineTransform transform];
    if (closed) {
        [t translateXBy:0 yBy:6 * s];
    } else {
        // 轴心是盖板左端的铰链，在盒内坐标系里 = 画布 (7.5,10) 换算后的绝对点
        CGFloat px = x0 + 7.5 * s, py = y0 + 10 * s;
        [t translateXBy:px yBy:py];
        [t rotateByDegrees:72];
        [t translateXBy:-px yBy:-py];
    }
    [t concat];
    NSBezierPath *lp = [NSBezierPath bezierPathWithRoundedRect:lidR xRadius:3 * s yRadius:3 * s];
    [gc saveGraphicsState];
    if (!closed) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [color colorWithAlphaComponent:0.38];
        sh.shadowBlurRadius = 4.5 * s;
        sh.shadowOffset = NSZeroSize;
        [sh set];
    }
    [color setFill]; [lp fill];
    [gc restoreGraphicsState];   // 微光只罩盖板，出栈即清
    // 盖面内嵌「屏幕」暗条 (4,1.4) 内缩，圆角 1.5
    NSRect face = NSMakeRect(lidR.origin.x + 4 * s, lidR.origin.y + 1.4 * s,
                             21 * s, 3.2 * s);
    NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:face xRadius:1.5 * s yRadius:1.5 * s];
    [[NSColor colorWithSRGBRed:4.0 / 255.0 green:10.0 / 255.0 blue:20.0 / 255.0 alpha:0.7] setFill];
    [fp fill];
    [gc restoreGraphicsState];
    [gc restoreGraphicsState];
}

@interface DeskUsageView ()
@property (nonatomic, strong) DeskUsageSnapshot *snapshot;
@property (nonatomic, assign) NSInteger shownTotal;
@property (nonatomic, assign) NSInteger shownCalls;
@property (nonatomic, assign) NSInteger fromTotal;
@property (nonatomic, assign) NSInteger fromCalls;
@property (nonatomic, assign) NSTimeInterval rollStart;
@property (nonatomic, assign) BOOL rolling;
@property (nonatomic, strong) NSTimer *rollTimer;   // 只在滚动期间存在，结束即 invalidate
@property (nonatomic, assign) BOOL dragging;
@property (nonatomic, assign) NSPoint dragOrigin;
// 卡面实际画出去的油价文案（drawRect 时写）。校验口查的是这些产物，不是重算一遍。
@property (nonatomic, copy) NSString *drawnOilPrice;
@property (nonatomic, copy) NSString *drawnOilDelta;
@property (nonatomic, copy) NSString *drawnOilWindow;
@property (nonatomic, copy) NSString *drawnOilTrend;
@property (nonatomic, copy) NSString *drawnOilStale;
@property (nonatomic, assign) NSRect drawnOilStaleRect;
@property (nonatomic, copy) NSString *drawnOilFreshness;
@property (nonatomic, assign) NSRect drawnOilFreshnessRect;
// 近 7 天每天那行的数值（画出去的原文，校验口查这个）
@property (nonatomic, strong) NSMutableArray<NSString *> *drawnDailyValues;
// 亮度区（今日 TOKEN 行右侧）画出去的原文与占位（校验口查产物）
@property (nonatomic, copy) NSString *drawnBrightnessLabel;
@property (nonatomic, copy) NSString *drawnBrightnessValue;
@property (nonatomic, assign) NSRect drawnBrightnessRect;
// 盖子图标画出去的状态与占位
@property (nonatomic, assign) NSInteger drawnLidState;
@property (nonatomic, assign) NSRect drawnLidRect;
@end

@implementation DeskUsageView

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _snapshot = [DeskUsageSnapshot new];
        _drawnDailyValues = [NSMutableArray array];
        _displayBrightness = -1;   // 未知直到宿主推第一个读数
        _lidState = -1;            // 同上：未知不画盖子图标
        _drawnLidState = -1;
        // 不设 wantsLayer：圆角靠 drawRect 里的 clip（与磁盘卡一致），
        // layer mask 会和 desk_art 的底材绘制打架。
    }
    return self;
}

- (BOOL)isFlipped { return NO; }

- (void)log:(NSString *)fmt, ... {
    if (!self.onLog) return;
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    self.onLog(msg);
}

#pragma mark - 数据入口

- (void)stopRoll {
    [self.rollTimer invalidate];
    self.rollTimer = nil;
    self.rolling = NO;
}

- (void)setSnapshotNoAnimation:(DeskUsageSnapshot *)snapshot {
    [self stopRoll];
    self.snapshot = snapshot ?: [DeskUsageSnapshot new];
    self.shownTotal = self.snapshot.todayTokens;
    self.shownCalls = self.snapshot.todayCalls;
    [self setNeedsDisplay:YES];
}

// 推入油价快照。油价一天才变一次，不值得为它挂帧表滚数字 —— 只重绘。
// 宿主在同步未完成/重建窗口的间隙可能推 nil：绝不把 oil 留空 —— 空了 drawOilBlock
// 会整块 return，油价区连分隔线都不画，用户看到的就是「油价信息没了」。
// 统一退内置核对值（卡面会打红标「· 内置」，诚实标明不是现抓的）。
- (void)updateOil:(DeskOilPrice *)oil windowText:(NSString *)windowText {
    self.oil = oil ?: DeskOilBuiltin();
    // 窗口文案由宿主按节假日日历算，视图层不自己推算（会漏调休）。
    // 这里只保证不把上一张卡的旧文案留下来；没给就显示「—」，但油价三行照画。
    self.oilWindowText = windowText ?: @"";
    [self setNeedsDisplay:YES];
}

// 推入显示器亮度。亮度是慢变量（按键/自动调节才变），换字即可 —— 只重绘，不滚数字不挂帧表。
- (void)updateBrightness:(double)brightness {
    BOOL known = (brightness >= 0), wasKnown = (self.displayBrightness >= 0);
    if (known == wasKnown && (!known || fabs(brightness - self.displayBrightness) < 0.005)) return;
    self.displayBrightness = brightness;
    [self setNeedsDisplay:YES];
}

// 推入盖子开合。同样只重绘。
- (void)updateLidState:(NSInteger)state {
    NSInteger s = (state < 0) ? -1 : (state > 0 ? 1 : 0);
    if (s == self.lidState) return;
    self.lidState = s;
    [self setNeedsDisplay:YES];
}

- (void)updateSnapshot:(DeskUsageSnapshot *)snapshot {
    if (!snapshot) return;
    NSInteger newTotal = snapshot.todayTokens, newCalls = snapshot.todayCalls;
    self.snapshot = snapshot;
    if (newTotal == self.shownTotal && newCalls == self.shownCalls) {
        // 柱图/来源/最近行仍可能变，只刷一次，不挂表。
        [self setNeedsDisplay:YES];
        return;
    }
    self.fromTotal = self.shownTotal;
    self.fromCalls = self.shownCalls;
    self.rollStart = [NSDate date].timeIntervalSince1970;
    self.rolling = YES;
    // 自带短命帧表：0.45s 滚动期间 60fps，结束立即 invalidate。
    // 不接 main.m 的共享 widgetTick —— 那里只服务 monitor/credits，加进来要改 park 逻辑。
    [self.rollTimer invalidate];
    self.rollTimer = [NSTimer scheduledTimerWithTimeInterval:1.0/60.0
                                                     target:self
                                                   selector:@selector(rollStep:)
                                                   userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.rollTimer forMode:NSRunLoopCommonModes];
    if (self.onAnimationNeeded) self.onAnimationNeeded();
}

- (void)rollStep:(NSTimer *)t {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    double p = (now - self.rollStart) / kDeskUsageRollDuration;
    if (p >= 1) {
        self.shownTotal = self.snapshot.todayTokens;
        self.shownCalls = self.snapshot.todayCalls;
        [self stopRoll];
        [self setNeedsDisplay:YES];
        [self log:@"Token 数字滚动结束，帧表已停"];
        return;
    }
    double e = 1 - pow(1 - p, 3);
    self.shownTotal = self.fromTotal + (NSInteger)round((self.snapshot.todayTokens - self.fromTotal) * e);
    self.shownCalls = self.fromCalls + (NSInteger)round((self.snapshot.todayCalls - self.fromCalls) * e);
    [self setNeedsDisplay:YES];
}

- (BOOL)tickAnimationNow:(NSTimeInterval)now {
    // 保留接口兼容（verify 可手动推进），生产路径由自带 rollTimer 驱动。
    return self.rolling;
}

- (BOOL)needsAnimation { return self.rolling; }

#pragma mark - 绘制

// 底材与描边完全走 desk_art 同一套，和其余组件同一份墨底。
- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    if (self.drawSuppressed) return;
    NSRect b = self.bounds;
    if (!NSIntersectsRect(dirtyRect, b)) return;

    BOOL shadow = YES;
    CGFloat plateR = kUsageRadius;

    NSGraphicsContext *gc = [NSGraphicsContext currentContext];
    [gc saveGraphicsState];

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:plateR yRadius:plateR];
    [clip addClip];
    DeskDrawInkPlate(b, kUsageRadius, 0.56, 0.14);

    DeskPalette p = DeskPaletteHUD();
    CGFloat left = NSMinX(b) + kUsagePad;
    CGFloat right = NSMaxX(b) - kUsagePad;
    CGFloat contentW = right - left;

    // ── 第 1 区：今日 token 主数字 + 调用次数 ──
    DeskUsageDrawText(@"今日 TOKEN", NSMakeRect(left, DeskUsageY(kUsageRowLabelToken, 13), 120, 13),
                      DeskUsageMono(10, NSFontWeightMedium), p.title, shadow, NSTextAlignmentLeft);
    NSString *todayNum = DeskUsageFormatCount(self.shownTotal);
    NSFont *big = DeskUsageMono(26, NSFontWeightSemibold);
    NSDictionary *bigAttr = DeskUsageAttrs(big, p.primary, shadow);
    CGFloat bigW = [todayNum sizeWithAttributes:bigAttr].width;
    [todayNum drawInRect:NSMakeRect(left, DeskUsageY(kUsageRowBigNumber, 32), bigW+2, 32)
           withAttributes:bigAttr];
    DeskUsageDrawText(@"TOKENS", NSMakeRect(left + bigW + 6, DeskUsageY(kUsageRowTokensUnit, 13), 70, 13),
                      DeskUsageMono(9.5, NSFontWeightMedium), p.accent, shadow, NSTextAlignmentLeft);
    NSString *calls = [NSString stringWithFormat:@"%@ 次调用", DeskUsageFormatCount(self.shownCalls)];
    DeskUsageDrawText(calls, NSMakeRect(right-120, DeskUsageY(kUsageRowCalls, 14), 120, 14),
                      DeskUsageMono(10, NSFontWeightRegular), p.label, shadow, NSTextAlignmentRight);

    // ── 亮度：今日 TOKEN 行右侧「亮度 ▬▬▬ 85%」（纯文字 +「来源」行同款细条，无图标）──
    // 未知（<0，读数失败 / 无内建屏）画「—」，条留空。标签灰 + 数值白 + 条同来源行，全是卡片既有档位。
    NSString *brightLabel = @"亮度";
    NSString *brightValue = (self.displayBrightness >= 0)
        ? [NSString stringWithFormat:@"%.0f%%", round(self.displayBrightness * 100.0)]
        : @"—";
    NSFont *blFont = DeskUsageMono(9.5, NSFontWeightRegular);
    NSFont *bvFont = DeskUsageMono(9.5, NSFontWeightSemibold);
    CGFloat blW = [brightLabel sizeWithAttributes:DeskUsageAttrs(blFont, p.label, shadow)].width;
    CGFloat bvW = [brightValue sizeWithAttributes:DeskUsageAttrs(bvFont, p.primary, shadow)].width;
    CGFloat bTrackW = 84.0, bTrackH = 6.0, bGap = 7.0;
    CGFloat bRowY = DeskUsageY(kUsageRowLabelToken, 13);
    CGFloat bvX = right - bvW - 2.0;   // +2 给字形留白，贴右不越界（verify 会查）
    CGFloat btX = bvX - bGap - bTrackW;
    CGFloat blX = btX - bGap - blW;
    DeskUsageDrawText(brightLabel, NSMakeRect(blX, bRowY, blW + 2, 13),
                      blFont, p.label, shadow, NSTextAlignmentLeft);
    NSRect bTrack = NSMakeRect(btX, bRowY + (13.0 - bTrackH) / 2.0, bTrackW, bTrackH);
    NSBezierPath *btPath = [NSBezierPath bezierPathWithRoundedRect:bTrack xRadius:3 yRadius:3];
    [[p.label colorWithAlphaComponent:0.10] setFill]; [btPath fill];
    if (self.displayBrightness > 0.01) {
        NSRect bFill = NSMakeRect(bTrack.origin.x, bTrack.origin.y,
                                  NSWidth(bTrack) * MIN(1.0, self.displayBrightness), bTrackH);
        NSBezierPath *bfPath = [NSBezierPath bezierPathWithRoundedRect:bFill xRadius:3 yRadius:3];
        [p.accent setFill]; [bfPath fill];
    }
    DeskUsageDrawText(brightValue, NSMakeRect(bvX, bRowY, bvW + 2, 13),
                      bvFont, p.primary, shadow, NSTextAlignmentLeft);
    self.drawnBrightnessLabel = brightLabel;
    self.drawnBrightnessValue = brightValue;
    self.drawnBrightnessRect = NSUnionRect(NSMakeRect(blX, bRowY, blW + 2, 13),
                            NSUnionRect(bTrack, NSMakeRect(bvX, bRowY, bvW + 2, 13)));

    // ── 盖子开合图标（方案 B）：亮度标签左侧 6pt，同基线；状态未知不画 ──
    if (self.lidState >= 0) {
        NSRect lidBox = NSMakeRect(blX - 6.0 - 20.0, bRowY + 2.5, 20.0, 14.0);
        DeskUsageDrawLidIcon(lidBox, self.lidState == 1,
                             self.lidState == 1 ? DeskUsageAmber() : DeskCyan());
        self.drawnLidRect = lidBox;
    } else {
        self.drawnLidRect = NSZeroRect;
    }
    self.drawnLidState = self.lidState;

    NSBezierPath *sep1 = [NSBezierPath bezierPath];
    [sep1 moveToPoint:NSMakePoint(left, DeskUsageY(kUsageSep1, 0))];
    [sep1 lineToPoint:NSMakePoint(right, DeskUsageY(kUsageSep1, 0))];
    [p.sep setStroke]; sep1.lineWidth = 0.5; [sep1 stroke];

    // ── 第 2 区：近 7 天柱图（柱子 + 每天多少 token + 日期）──
    DeskUsageDrawText(@"近 7 天 · 每天用量", NSMakeRect(left, DeskUsageY(kUsageRowTitle7d, 13), 150, 13),
                      DeskUsageMono(9.5, NSFontWeightMedium), p.title, shadow, NSTextAlignmentLeft);
    NSArray<NSNumber *> *days = self.snapshot.dailyTokens.count == 7
        ? self.snapshot.dailyTokens : @[@0,@0,@0,@0,@0,@0,@0];
    NSInteger dayMax = 1;
    for (NSNumber *n in days) dayMax = MAX(dayMax, n.integerValue);
    CGFloat barTop = DeskUsageY(kUsageRowBars, 0);   // 柱子的顶边
    CGFloat barH = kUsageBarHeight;
    CGFloat barW = 22.0;
    CGFloat gap = (contentW - 7 * barW) / 6.0;
    [self.drawnDailyValues removeAllObjects];
    for (NSInteger i = 0; i < 7; i++) {
        NSInteger v = [days[i] integerValue];
        CGFloat h = v > 0 ? MAX(2.0, barH * (CGFloat)v / (CGFloat)dayMax) : 2.0;
        NSRect r = NSMakeRect(left + i * (barW + gap), barTop - barH, barW, barH);
        NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:r xRadius:3 yRadius:3];
        [[p.label colorWithAlphaComponent:0.10] setFill]; [track fill];
        NSRect fill = NSMakeRect(r.origin.x, r.origin.y, barW, h);
        NSBezierPath *bp = [NSBezierPath bezierPathWithRoundedRect:fill xRadius:3 yRadius:3];
        NSColor *c = (i == 6) ? p.accent : [p.label colorWithAlphaComponent:0.55];
        [c setFill]; [bp fill];
        // 每根柱子下面写清楚这天花了多少 token —— 光有柱子形状看不出量级。
        NSString *value = DeskUsageDailyValueText(v);
        [self.drawnDailyValues addObject:value];
        DeskUsageDrawText(value,
                          NSMakeRect(r.origin.x-6, DeskUsageY(kUsageRowDailyValues, 11), barW+12, 11),
                          DeskUsageMono(8.5, NSFontWeightMedium),
                          (i == 6) ? p.accent : p.label, shadow, NSTextAlignmentCenter);
        DeskUsageDrawText(DeskUsageDayLabel(i, 7),
                          NSMakeRect(r.origin.x-4, DeskUsageY(kUsageRowDayLabels, 11), barW+8, 11),
                          DeskUsageMono(8.5, NSFontWeightRegular),
                          (i == 6) ? p.accent : p.footer, shadow, NSTextAlignmentCenter);
    }

    // ── 第 3 区：上海 92 号汽油 ──
    // （原来的「来源 TOP1」「最近一次」两行按用户要求去掉：卡面不再画，
    //   数据仍在账本与「今日明细」浮层里，menu 也没动。）
    [self drawOilBlockLeft:left right:right p:p shadow:shadow];

    [gc restoreGraphicsState];
}

// 上海 92 号汽油：现价+涨跌 / 调价窗口+还有几天 / 预计方向+依据。
// 文案与涨跌配色都走 oil_price.m 的统一口径（和金钱计数器的浮层同一套字），
// 这里只负责画。依据可能很长 —— 按可用宽度截断加省略号，绝不压到左边标签上。
- (void)drawOilBlockLeft:(CGFloat)left right:(CGFloat)right
                      p:(DeskPalette)p shadow:(BOOL)shadow {
    self.drawnOilPrice = @"";
    self.drawnOilDelta = @"";
    self.drawnOilWindow = @"";
    self.drawnOilTrend = @"";
    self.drawnOilStale = @"";
    self.drawnOilStaleRect = NSZeroRect;
    self.drawnOilFreshness = @"";
    self.drawnOilFreshnessRect = NSZeroRect;
    // 双保险：即使有人绕过 updateOil: 直接把 oil 置空，也退内置核对值。
    // 空态整块不画是历史 bug —— 用户截图里油价区连分隔线都没了，就是这条 return 造成的。
    DeskOilPrice *o = self.oil ?: DeskOilBuiltin();

    NSBezierPath *sep = [NSBezierPath bezierPath];
    [sep moveToPoint:NSMakePoint(left, DeskUsageY(kUsageSep2, 0))];
    [sep lineToPoint:NSMakePoint(right, DeskUsageY(kUsageSep2, 0))];
    [p.sep setStroke]; sep.lineWidth = 0.5; [sep stroke];

    // 三行与金钱计数器的浮层完全同一套字：
    //   行 1 上海 92 号汽油　7.98 元/升　▼0.35（涨绿跌红…跌绿涨红）
    //   行 2 调价窗口　预计 12-10 · 还有 2 天
    //   行 3 预计方向　持平 · 原油连跌，测算逼近 50 元搁浅
    // 抬头不单独占一行（省下的高度给了每日用量数值行），过期标注跟在行 1 的标签后面。
    NSFont *labelFont = DeskUsageMono(9.5, NSFontWeightRegular);
    NSString *oilTitle = @"上海 92 号汽油";
    CGFloat labelW = [oilTitle sizeWithAttributes:DeskUsageAttrs(labelFont, p.label, shadow)].width;
    DeskUsageDrawText(oilTitle, NSMakeRect(left, DeskUsageY(kUsageRowOil1, 13), labelW + 4, 13),
                      labelFont, p.label, shadow, NSTextAlignmentLeft);
    // 旧探针口径照旧算（只在过期时非空），但卡面不再画它 —— 改画常驻三态短标。
    // 这样 verify_usage_card 里「当天为空 / 4 天前 · 4 天前没更新」的断言不用改。
    NSString *stale = DeskOilStaleText(o);
    self.drawnOilStale = stale;

    // 三态短标：今日=青、缓存=灰、内置兜底=红，第一眼就能分清现抓还是沿用旧值。
    NSString *fresh = DeskOilFreshnessText(o);
    if (fresh.length) {
        NSFont *sf = DeskUsageMono(8, NSFontWeightRegular);
        NSColor *fc = DeskOilFreshnessOf(o) == DeskOilFreshnessToday ? p.accent
                    : DeskOilFreshnessOf(o) == DeskOilFreshnessBuiltin ? p.up : p.footer;
        CGFloat freshW = [fresh sizeWithAttributes:DeskUsageAttrs(sf, fc, shadow)].width;
        NSRect freshRect = NSMakeRect(left + labelW + 8, DeskUsageY(kUsageRowOil1, 13), freshW + 2, 13);
        DeskUsageDrawText(fresh, freshRect, sf, fc, shadow, NSTextAlignmentLeft);
        self.drawnOilFreshness = fresh;
        self.drawnOilFreshnessRect = freshRect;
        // 旧 staleRect 探针断言「在标签右边、不出卡右边界」—— 让同一位置继续可查。
        self.drawnOilStaleRect = freshRect;
        labelW = labelW + 8 + freshW;
    }

    // 行 1：现价 7.98 元/升　▼0.35
    NSString *price = DeskOilPriceText(o);
    NSString *delta = DeskOilDeltaText(o);
    NSString *shownPrice = [self drawOilRowLabel:@"现价" value:price delta:delta
                                              y:DeskUsageY(kUsageRowOil1, 13) left:left right:right
                                                 p:p shadow:shadow cyan:NO
                                           labelWidth:labelW];
    self.drawnOilPrice = delta.length
        ? [NSString stringWithFormat:@"%@ %@", shownPrice, delta] : shownPrice;
    self.drawnOilDelta = delta;

    // 行 2：调价窗口　预计 12-10 · 还有 2 天（推算值，日期用青色）
    NSString *window = self.oilWindowText.length ? self.oilWindowText : @"—";
    self.drawnOilWindow = [self drawOilRowLabel:@"调价窗口" value:window delta:nil
                                              y:DeskUsageY(kUsageRowOil2, 13) left:left right:right
                                                 p:p shadow:shadow cyan:YES labelWidth:0];

    // 行 3：预计方向　持平 · 原油连跌，测算逼近 50 元搁浅（模型的判断 + 依据）
    self.drawnOilTrend = [self drawOilRowLabel:@"预计方向" value:DeskOilTrendLine(o) delta:nil
                                              y:DeskUsageY(kUsageRowOil3, 13) left:left right:right
                                                 p:p shadow:shadow cyan:NO labelWidth:0];
}

// 油价一行：左标签 + 右值（涨跌紧贴价格右侧，单独上色）。返回实际画出去的值（可能被截断）。
// labelWidth > 0 时左标签已经被别的元素占用（行 1 的「上海 92 号汽油」），本行只画值。
- (NSString *)drawOilRowLabel:(NSString *)label value:(NSString *)value
                         delta:(NSString *)delta y:(CGFloat)y
                         left:(CGFloat)left right:(CGFloat)right
                            p:(DeskPalette)p shadow:(BOOL)shadow cyan:(BOOL)cyan
                    labelWidth:(CGFloat)labelWidth {
    NSFont *vf = DeskUsageMono(10, NSFontWeightMedium);
    NSFont *lf = DeskUsageMono(9.5, NSFontWeightRegular);
    // labelWidth > 0：左标签已经画在别处了（行 1），这里只画值，宽度按它算。
    CGFloat labelW = labelWidth > 0 ? labelWidth
        : (label.length ? [label sizeWithAttributes:DeskUsageAttrs(lf, p.label, shadow)].width : 0);
    BOOL drawLabel = (label.length && labelWidth <= 0);
    CGFloat deltaW = delta.length ? [delta sizeWithAttributes:DeskUsageAttrs(vf, p.label, shadow)].width : 0;
    CGFloat maxW = (right - left) - (labelW > 0 ? labelW + 8.0 : 0.0) - (delta.length ? deltaW + 8.0 : 0.0);
    // 只砍 base，砍完再一次性拼「…」——砍一字符补一「…」会让长度不变，死循环卡死界面。
    NSString *shown = value;
    while (shown.length > 1 &&
           [[shown stringByAppendingString:@"…"] sizeWithAttributes:DeskUsageAttrs(vf, p.primary, shadow)].width > maxW) {
        shown = [shown substringToIndex:shown.length - 1];
    }
    if (shown.length < value.length) shown = [shown stringByAppendingString:@"…"];

    if (drawLabel) {
        DeskUsageDrawText(label, NSMakeRect(left, y, labelW + 4, 13),
                          lf, p.label, shadow, NSTextAlignmentLeft);
    }
    CGFloat shownW = [shown sizeWithAttributes:DeskUsageAttrs(vf, p.primary, shadow)].width;
    DeskUsageDrawText(shown, NSMakeRect(right - shownW - (delta.length ? deltaW + 8.0 : 0.0), y - 1, shownW + 1, 13),
                      vf, cyan ? DeskCyan() : p.primary, shadow, NSTextAlignmentRight);
    if (delta.length) {
        double d = self.oil.previousPrice92 - self.oil.price92;
        NSColor *dc = (d > 0.005) ? p.down : (d < -0.005 ? p.up : p.label);
        DeskUsageDrawText(delta, NSMakeRect(right - deltaW, y - 1, deltaW + 1, 13),
                          vf, dc, shadow, NSTextAlignmentRight);
    }
    return shown;
}

- (NSRect)cardRectForVerify {
    return NSMakeRect(0.5, 0.5, NSWidth(self.bounds)-1, NSHeight(self.bounds)-1);
}

#pragma mark - 拖动（零侵入：只做整窗平移，回调宿主存档）

- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }

- (void)mouseDown:(NSEvent *)event {
    if (self.locked) { [super mouseDown:event]; return; }
    self.dragOrigin = [self convertPoint:event.locationInWindow fromView:nil];
    self.dragging = NO;
}

- (void)mouseDragged:(NSEvent *)event {
    if (self.locked) return;
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    CGFloat dx = p.x - self.dragOrigin.x, dy = p.y - self.dragOrigin.y;
    if (!self.dragging && hypot(dx, dy) < 3) return;
    self.dragging = YES;
    NSWindow *w = self.window;
    if (!w) return;
    NSRect f = w.frame;
    f.origin.x += dx; f.origin.y += dy;
    [w setFrameOrigin:f.origin];
    if (self.onUserMove) self.onUserMove();
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    BOOL wasDragging = self.dragging;
    if (wasDragging) {
        [self log:@"Token 卡位置已保存"];
    }
    self.dragging = NO;
    // 单击（未拖动）才弹明细；拖动结束后不触发，避免与移动布局冲突。
    if (!wasDragging && self.onDetailRequested) self.onDetailRequested();
}

#pragma mark - 校验口

- (NSString *)displayTextForVerify { return DeskUsageFormatCount(self.shownTotal); }
- (NSString *)callsTextForVerify { return DeskUsageFormatCount(self.shownCalls); }
- (NSString *)todayTextForVerify { return DeskUsageFormatWan(self.snapshot.todayTokens); }
- (NSArray<NSNumber *> *)daysForVerify { return self.snapshot.dailyTokens; }
- (NSString *)sourceForVerify { return self.snapshot.topSourceName; }
- (NSString *)recentForVerify {
    DeskUsageEvent *e = self.snapshot.lastEvent;
    return e ? [NSString stringWithFormat:@"%@ %@", DeskUsageTime(e.at), e.source ?: @"未分类"] : @"";
}

// 油价区：返回卡面**实际画出去的字**（drawRect 时存的），不是这里重算一遍。
- (NSString *)oilPriceForVerify  { return self.drawnOilPrice; }
- (NSString *)oilDeltaForVerify  { return self.drawnOilDelta; }
- (NSString *)oilWindowForVerify { return self.drawnOilWindow; }
- (NSString *)oilTrendForVerify  { return self.drawnOilTrend; }
- (NSString *)oilStaleForVerify  { return self.drawnOilStale; }
- (NSRect)oilStaleRectForVerify { return self.drawnOilStaleRect; }
- (NSString *)oilFreshnessForVerify  { return self.drawnOilFreshness; }
- (NSRect)oilFreshnessRectForVerify { return self.drawnOilFreshnessRect; }
// 近 7 天每天那行画出去的数值（7 个，按时间从旧到新）
- (NSArray<NSString *> *)dailyValuesForVerify { return self.drawnDailyValues; }
// 亮度区画出去的原文与占位（drawRect 时存的）
- (NSString *)brightnessLabelForVerify { return self.drawnBrightnessLabel ?: @""; }
- (NSString *)brightnessValueForVerify { return self.drawnBrightnessValue ?: @""; }
- (NSRect)brightnessRectForVerify { return self.drawnBrightnessRect; }
// 盖子图标画出去的状态与占位
- (NSInteger)lidStateForVerify { return self.drawnLidState; }
- (NSRect)lidIconRectForVerify { return self.drawnLidRect; }

@end
