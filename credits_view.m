#import <math.h>
#import "credits_view.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "backdrop.h"
#import "desk_art.h"

const CGFloat kCreditsViewWidth = 868.0;
const CGFloat kCreditsViewHeight = 132.0;

static const CGFloat kPadX = 12.0;
static const CGFloat kPadTop = 10.0;
static const CGFloat kPadBottom = 8.0;
static const CGFloat kTileGap = 10.0;
static const CGFloat kTilePadX = 9.0;
static const CGFloat kTilePadTop = 7.0;
// 顶行 20pt：平台名 + 右侧 34×20 外链图标按钮；签到胶囊下沉到状态行右侧
static const CGFloat kHeadHeight = 20.0;
static const CGFloat kOpenButtonWidth = 34.0;
static const CGFloat kOpenButtonHeight = 20.0;
static const CGFloat kStatusRowTop = 56.0;   // 相对 top 的偏移；胶囊 13pt 高
// 按钮上不再画文字；这个标记只给校验接口用，证明文案已换成图标。
static NSString *const kOpenButtonIconMark = @"↗";
static const NSInteger kSlotCount = 5;

static NSColor *CreditsRed(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0.42 blue:0.42 alpha:1.0];
}

// 和卡片面板的 PanelAmber 同一支琥珀；DeskWarn 是珊瑚红，不能拿来当“待签”
static NSColor *CreditsAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0.77 blue:0.42 alpha:1.0];
}

// 到期告警的色相：常规档是琥珀，紧急档是琥珀偏橙红。
// 不直接用珊瑚红（CreditsRed）——那是 NeedsAuth / Error 的语义色，
// 到期不是出错，用红会让用户误以为登录失效了。
static NSColor *CreditsExpiryTint(NSInteger urgency) {
    if (urgency >= 2) return [NSColor colorWithSRGBRed:1.0 green:0.60 blue:0.36 alpha:1.0];
    return CreditsAmber();
}

static NSColor *SlotStatusColor(DeskCreditsSlot *s) {
    switch (s.kind) {
        case DeskCreditsSlotKindSigned:
        case DeskCreditsSlotKindClaimed:
        case DeskCreditsSlotKindReady:
            return DeskCyan();
        case DeskCreditsSlotKindPending:
        case DeskCreditsSlotKindWorking:
        case DeskCreditsSlotKindWarning:
        case DeskCreditsSlotKindStale:
            return CreditsAmber();
        case DeskCreditsSlotKindNeedsAuth:
        case DeskCreditsSlotKindError:
            return CreditsRed();
        default:
            return DeskMuted();
    }
}

// 药丸回答的是“今天还要不要手动签”，不是“当前窗口领没领”。
// Qoder 的窗口是 10:00→次日 10:00：早上 10:00 前窗口仍属于昨天，
// 状态会显示“已领”，但当天其实还没签；这时药丸必须和别的平台一样是待签黄。
typedef NS_ENUM(NSInteger, DeskCreditsPillTone) {
    DeskCreditsPillToneMuted = 0,
    DeskCreditsPillToneAmber,
    DeskCreditsPillToneCyan,
    DeskCreditsPillToneRed,
};

static DeskCreditsPillTone SlotPillTone(DeskCreditsSlot *s) {
    switch (s.kind) {
        case DeskCreditsSlotKindUnconnected:
            return DeskCreditsPillToneMuted;
        case DeskCreditsSlotKindNeedsAuth:
        case DeskCreditsSlotKindError:
            return DeskCreditsPillToneRed;
        case DeskCreditsSlotKindWorking:
        case DeskCreditsSlotKindPending:
        case DeskCreditsSlotKindWarning:
        case DeskCreditsSlotKindStale:
            return DeskCreditsPillToneAmber;
        case DeskCreditsSlotKindReady:
            return DeskCreditsPillToneCyan;
        case DeskCreditsSlotKindSigned:
        case DeskCreditsSlotKindClaimed: {
            if (s.platform == DeskCreditsPlatformQoder &&
                s.kind == DeskCreditsSlotKindClaimed) {
                NSString *today = DeskCreditsDayKey([NSDate date].timeIntervalSince1970);
                if (!s.lastCheckInDayKey.length ||
                    ![s.lastCheckInDayKey isEqualToString:today]) {
                    return DeskCreditsPillToneAmber;
                }
            }
            return DeskCreditsPillToneCyan;
        }
    }
    return DeskCreditsPillToneMuted;
}

static NSColor *SlotPillColor(DeskCreditsSlot *s) {
    switch (SlotPillTone(s)) {
        case DeskCreditsPillToneAmber: return CreditsAmber();
        case DeskCreditsPillToneCyan: return DeskCyan();
        case DeskCreditsPillToneRed: return CreditsRed();
        default: return DeskMuted();
    }
}

static NSString *SlotPillText(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) {
        if (s.kind == DeskCreditsSlotKindNeedsAuth) return @"登录";
        if (s.kind == DeskCreditsSlotKindWorking) return @"同步中";
        return @"刷新";
    }
    switch (s.kind) {
        // 完成态写结果，不再写一个看不出状态的「签到」；胶囊仍可点（幂等补签）。
        case DeskCreditsSlotKindSigned: return @"已签到";
        case DeskCreditsSlotKindPending: return @"签到";
        // Qoder 是活动领取，沿用项目里「领取」的既有措辞。
        case DeskCreditsSlotKindClaimed: return @"已领取";
        case DeskCreditsSlotKindNeedsAuth:
            switch (s.platform) {
                case DeskCreditsPlatformMiniMax: return @"授权";
                case DeskCreditsPlatformTrae: return @"打开";
                case DeskCreditsPlatformWorkBuddy: return @"登录";
                case DeskCreditsPlatformQoder: return @"设置";
                case DeskCreditsPlatformLongCat: return @"登录";
            }
            return @"登录";
        case DeskCreditsSlotKindError: return @"重试";
        case DeskCreditsSlotKindWorking: return @"处理中";
        default: return @"待接入";
    }
}

static BOOL PillActionable(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) return s.kind != DeskCreditsSlotKindWorking;
    switch (s.kind) {
        case DeskCreditsSlotKindSigned:
        case DeskCreditsSlotKindClaimed:
        case DeskCreditsSlotKindPending:
        case DeskCreditsSlotKindNeedsAuth:
        case DeskCreditsSlotKindError:
            return YES;
        default:
            return NO;
    }
}

static NSDictionary *CreditsAttrs(NSFont *font, NSColor *color, BOOL shadow) {
    NSMutableDictionary *a = [@{
        NSFontAttributeName: font,
        NSForegroundColorAttributeName: color,
    } mutableCopy];
    if (shadow) {
        NSShadow *sh = [NSShadow new];
        sh.shadowColor = [NSColor colorWithWhite:0 alpha:0.80];
        sh.shadowBlurRadius = 5.0;
        sh.shadowOffset = CGSizeMake(0, -1.2);
        a[NSShadowAttributeName] = sh;
    }
    return a;
}

static void DrawTextIn(NSString *text, NSRect rect, NSFont *font, NSColor *color,
                       BOOL shadow, NSTextAlignment align) {
    if (!text.length || NSWidth(rect) < 1 || NSHeight(rect) < 1) return;
    NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
    ps.alignment = align;
    ps.lineBreakMode = NSLineBreakByTruncatingTail;
    NSMutableDictionary *a = [CreditsAttrs(font, color, shadow) mutableCopy];
    a[NSParagraphStyleAttributeName] = ps;
    [text drawInRect:rect withAttributes:a];
}


static NSFont *Mono(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedSystemFontOfSize:size weight:weight];
}

static NSFont *MonoDigits(CGFloat size, NSFontWeight weight) {
    return [NSFont monospacedDigitSystemFontOfSize:size weight:weight];
}

static CGFloat CreditsPillWidth(DeskCreditsSlot *s) {
    NSFont *font = Mono(8.0, PillActionable(s) ? NSFontWeightBold : NSFontWeightSemibold);
    CGFloat tw = [SlotPillText(s) sizeWithAttributes:CreditsAttrs(font, DeskPaper(), NO)].width;
    return MAX(34.0, tw + 11.0);
}

static NSString *CreditsShortDay(NSString *key) {
    if (!key.length) return @"—";
    NSArray<NSString *> *parts = [key componentsSeparatedByString:@"-"];
    if (parts.count != 3) return key;
    return [NSString stringWithFormat:@"%ld/%ld",
            (long)[parts[1] integerValue], (long)[parts[2] integerValue]];
}

static NSString *CreditsRecordLabel(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) return @"当前包";
    if (s.recordCoverageDays >= 90) return @"90天最高";
    if (s.recordCoverageDays > 0) {
        return [NSString stringWithFormat:@"%ld天最高", (long)s.recordCoverageDays];
    }
    return @"90天最高";
}

static NSString *CreditsRecordDateText(DeskCreditsSlot *s) {
    if (!s.recordPeakDayKey.length) return @"—";
    NSString *today = DeskCreditsDayKey([NSDate date].timeIntervalSince1970);
    if ([s.recordPeakDayKey isEqualToString:today]) return @"今天";
    return CreditsShortDay(s.recordPeakDayKey);
}

// 峰值日 = 最近签到日时，日期已经在状态行右侧，不在记录行重复；
// 新高例外：记录行的「今天」是新高标记，不是重复日期。
static BOOL CreditsRecordShowsDate(DeskCreditsSlot *s) {
    if (!s.recordPeakDayKey.length) return NO;
    if (s.recordNewHigh) return YES;
    if (!s.lastCheckInDayKey.length) return YES;
    return ![s.recordPeakDayKey isEqualToString:s.lastCheckInDayKey];
}

static NSString *CreditsEventVerb(DeskCreditsSlot *s) {
    return s.platform == DeskCreditsPlatformQoder ? @"领取" : @"签到";
}

static NSString *CreditsLastEventText(DeskCreditsSlot *s) {
    if (!s.lastCheckInDayKey.length) return @"上次 —";
    return [NSString stringWithFormat:@"上次 %@", CreditsShortDay(s.lastCheckInDayKey)];
}

static NSString *CreditsLastEventFullText(DeskCreditsSlot *s) {
    if (!s.lastCheckInDayKey.length) {
        return [NSString stringWithFormat:@"最近%@ —", CreditsEventVerb(s)];
    }
    NSString *amount = s.lastCheckInAmount >= 0
        ? [NSString stringWithFormat:@" +%@", DeskCreditsFormatPoints(s.lastCheckInAmount)]
        : @"";
    return [NSString stringWithFormat:@"最近%@ %@%@",
            CreditsEventVerb(s), s.lastCheckInDayKey, amount];
}

static BOOL CreditsLastEventVisible(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) return NO;
    if (!s.connected || s.kind == DeskCreditsSlotKindUnconnected) return NO;
    return s.kind != DeskCreditsSlotKindNeedsAuth && s.kind != DeskCreditsSlotKindError;
}

#pragma mark - 余额拆分 / 72h 到期（只读展示，不新增任何行）

// 到期判定统一走 credits.h 的纯函数 DeskCreditsSlotHasExpiring，
// 绘制 / 命令行 / 校验共用一套口径；紧迫度同理走 DeskCreditsExpiryUrgency。
// 到期动效改为「呼吸灯」：整圈边框以余弦曲线缓慢明暗，状态灯同相位。
// 没有移动光带就没有 dash 硬边 / 逐段颗粒感，是项目里已验证的成熟范式。
static const NSInteger kExpirySteps = 120;        // 4s 一圈 → 30fps，2.5s → 48fps
static const NSTimeInterval kExpiryPeriodCalm = 4.0;
static const NSTimeInterval kExpiryPeriodUrgent = 2.5;
static const NSTimeInterval kExpiryIntroDuration = 0.45;
static const NSInteger kExpiryNoPlatform = -1;

static NSString *CreditsSlotExpiringText(DeskCreditsSlot *s) {
    if (!DeskCreditsSlotHasExpiring(s)) return @"";
    return [NSString stringWithFormat:@"72h %@", DeskCreditsFormatPoints(s.expiring3dAmount)];
}

// 状态行右侧同一位置：有 72h 到期时优先显示金额，否则仍是「上次 11/29」。
static NSString *CreditsSlotEventText(DeskCreditsSlot *s) {
    NSString *expiring = CreditsSlotExpiringText(s);
    return expiring.length ? expiring : CreditsLastEventText(s);
}

// MiniMax 的 free / purchased 拆分走独立字段，planLine 仍是套餐 / 接入方式。
static BOOL CreditsSlotHasBreakdown(DeskCreditsSlot *s) {
    if (s.platform != DeskCreditsPlatformMiniMax) return NO;
    if (!s.connected || s.kind == DeskCreditsSlotKindUnconnected) return NO;
    if (s.kind == DeskCreditsSlotKindNeedsAuth || s.kind == DeskCreditsSlotKindError) return NO;
    return s.freeBalance >= 0 || s.purchasedBalance >= 0;
}

static NSString *CreditsSlotBreakdownLeft(DeskCreditsSlot *s) {
    return [NSString stringWithFormat:@"免费 %@",
            s.freeBalance >= 0 ? DeskCreditsFormatPoints(s.freeBalance) : @"—"];
}

static NSString *CreditsSlotBreakdownRight(DeskCreditsSlot *s) {
    return [NSString stringWithFormat:@"购买 %@",
            s.purchasedBalance >= 0 ? DeskCreditsFormatPoints(s.purchasedBalance) : @"—"];
}

static NSString *CreditsRecordVerifyText(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) {
        return [NSString stringWithFormat:@"当前 %@ · 待用 %@",
                DeskLongCatFormatTokens(s.currentBalance), DeskLongCatFormatTokens(s.queuedBalance)];
    }
    NSString *value = s.recordMax >= 0 ? DeskCreditsFormatPoints(s.recordMax) : @"—";
    if (!CreditsRecordShowsDate(s)) {
        return [NSString stringWithFormat:@"%@ %@ %@",
                CreditsRecordLabel(s), value, s.unit];
    }
    return [NSString stringWithFormat:@"%@ %@ %@ · %@",
            CreditsRecordLabel(s), value, s.unit, CreditsRecordDateText(s)];
}

static NSString *CreditsRecordFullText(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat) {
        if (s.currentBalance < 0) return @"当前包 —";
        return [NSString stringWithFormat:@"当前包 %@ %@",
                DeskLongCatFormatTokens(s.currentBalance), s.unit];
    }
    if (s.recordMax < 0) return @"90天最高 —";
    NSString *peak = s.recordPeakDayKey.length ? s.recordPeakDayKey : @"—";
    return [NSString stringWithFormat:@"%@ %@ %@ · %@ · 已记录 %ld/90 天",
            CreditsRecordLabel(s), DeskCreditsFormatPoints(s.recordMax), s.unit, peak,
            (long)MIN(90, MAX(0, s.recordCoverageDays))];
}

@interface DeskCreditsView ()
- (NSString *)summaryText;
- (NSString *)oldestSyncText;
- (NSString *)tooltipText;
- (NSImage *)sampledWallpaper;
- (void)drawSlot:(DeskCreditsSlot *)s in:(NSRect)tile shadow:(BOOL)shadow;
- (void)drawRecord:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y;
- (void)drawRecordRail:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y;
- (void)drawCycle:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawLoginLife:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawStreak:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawClaim:(DeskCreditsSlot *)s at:(NSPoint)p color:(NSColor *)color;
- (void)drawTokenPacks:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawPlanLine:(NSString *)line in:(NSRect)rect shadow:(BOOL)shadow;
- (void)drawOpenButtonInRect:(NSRect)r;
- (void)drawPill:(NSString *)text color:(NSColor *)color right:(CGFloat)right y:(CGFloat)y
      actionable:(BOOL)actionable;
@end

@implementation DeskCreditsView {
    NSImage *_wallpaper;
    NSRect _wallpaperRect;
    NSDate *_wallpaperAt;
    DeskStyle _wallpaperStyle;
    NSRect _standIn;
    NSPoint _dragStartMouse;
    NSRect _frameAtDragStart;
    BOOL _dragging;
    BOOL _pressMoved;      // 按下后位移过阈值（锁定时不挪窗，但仍要吃掉这次点击）
    BOOL _pressPill;
    BOOL _pressOpen;
    NSInteger _pressSlot;
    double _expiryPhase;
    NSInteger _expiryStep;
    BOOL _expiryActive;
    NSInteger _expiryUrgency;
    NSInteger _expiryPlatform;
    NSRect _expiryRedrawRect;
    BOOL _expiryDirty;
    BOOL _expiryIntroPending;
    NSTimeInterval _expiryIntroElapsed;
    double _expiryIntroFrac;
    NSInteger _expiryIntroPlatform;
    NSInteger _expiryHaloLayers;      // 校验探针：到期光影实际画了几层
    BOOL _expiryLampSpecular;         // 校验探针：状态灯是否画了球面高光
}

+ (NSSize)size { return NSMakeSize(kCreditsViewWidth, kCreditsViewHeight); }

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _pressSlot = -1;
        _pressOpen = NO;
        _expiryIntroFrac = 1.0;   // 离屏预览没有帧表，默认就是入场完成态
        _expiryIntroPlatform = kExpiryNoPlatform;
        _expiryPlatform = kExpiryNoPlatform;
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (BOOL)isDragging { return _dragging; }

- (void)setStyle:(DeskStyle)style {
    _style = style;
    _wallpaperAt = nil;
    [self setNeedsDisplay:YES];
}

- (void)updateCenter:(DeskCreditsCenterSnapshot *)c {
    BOOL wasActive = NO;
    for (DeskCreditsSlot *s in _center.slots) {
        if (DeskCreditsSlotHasExpiring(s)) { wasActive = YES; break; }
    }
    NSInteger wasPlatform = _expiryPlatform;
    NSInteger wasUrgency = _expiryUrgency;
    _center = c;

    BOOL nowActive = NO;
    NSInteger nowPlatform = kExpiryNoPlatform;
    // 多槽可能同时到期：重绘区取所有到期槽的并集，紧迫度取最急的那档。
    // 只认第一个到期槽的话，排在后面的槽（LongCat 恒在最后）会落在重绘区外——
    // 相位在变但那一格不重画，用户看到的是卡住不动的灯；
    // 而紧迫度也会被前面的槽稀释，剩 10h 的槽按 48h 的慢节奏画。
    NSInteger nowUrgency = 0;
    NSRect nowUnion = NSZeroRect;
    BOOL hasUnion = NO;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    for (NSInteger i = 0; i < (NSInteger)c.slots.count && i < kSlotCount; i++) {
        DeskCreditsSlot *s = c.slots[(NSUInteger)i];
        if (!DeskCreditsSlotHasExpiring(s)) continue;
        if (!nowActive) {
            nowActive = YES;
            nowPlatform = (NSInteger)s.platform;   // 入场动画跟随第一个出现的槽
        }
        NSInteger u = DeskCreditsExpiryUrgency(s, now);
        if (u > nowUrgency) nowUrgency = u;
        NSRect sr = [self slotRectForVerify:i];
        nowUnion = hasUnion ? NSUnionRect(nowUnion, sr) : sr;
        hasUnion = YES;
    }
    _expiryPlatform = nowPlatform;
    _expiryActive = nowActive;
    _expiryUrgency = nowUrgency;
    _expiryRedrawRect = hasUnion
        ? NSInsetRect(nowUnion, -2.0, -2.0) : self.bounds;

    BOOL introNeeded = nowActive && (!wasActive || wasPlatform != nowPlatform);
    if (introNeeded) {
        // 新告警出现：入场动画挂起，等帧表第一次 tick 才真正开始，
        // 这样离屏预览（没有 tick）永远画的是完成态，不会出半截淡入。
        _expiryIntroPending = YES;
        _expiryIntroPlatform = nowPlatform;
        _expiryPhase = 0;
        _expiryStep = 0;
    }
    // 静默档帧表是停的：时间跨进 24–48h 档时也要叫回来，但不重播入场动画。
    if ((introNeeded || (wasUrgency == 0 && nowUrgency > 0))
        && self.onAnimationNeeded) self.onAnimationNeeded();
    if (!nowActive) {
        _expiryIntroPending = NO;
        _expiryIntroFrac = 1.0;
        _expiryUrgency = 0;
        _expiryDirty = YES;
    }
    [self setToolTip:[self tooltipText]];
    [self.window invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)tick:(NSTimeInterval)dt {
    if (!(dt > 0) || dt > 1.0) dt = 1.0 / 60.0;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _expiryUrgency = 0;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (!DeskCreditsSlotHasExpiring(s)) continue;
        NSInteger u = DeskCreditsExpiryUrgency(s, now);
        if (u > _expiryUrgency) _expiryUrgency = u;   // 多槽取最紧迫的一档
    }
    if (_expiryIntroPending) {
        _expiryIntroPending = NO;
        _expiryIntroElapsed = 0;
        _expiryIntroFrac = 0;
        _expiryDirty = YES;
    }
    if (_expiryIntroFrac < 1.0) {
        _expiryIntroElapsed += dt;
        double t = MIN(1.0, _expiryIntroElapsed / kExpiryIntroDuration);
        _expiryIntroFrac = 1.0 - pow(1.0 - t, 3.0);  // easeOutCubic，不生硬
        _expiryDirty = YES;
    }
    if (_expiryActive && _expiryUrgency > 0) {
        NSTimeInterval period = _expiryUrgency >= 2
            ? kExpiryPeriodUrgent : kExpiryPeriodCalm;
        _expiryPhase += dt / period;
        if (_expiryPhase >= 1.0) _expiryPhase -= floor(_expiryPhase);
        NSInteger step = (NSInteger)(_expiryPhase * kExpirySteps);
        if (step != _expiryStep) { _expiryStep = step; _expiryDirty = YES; }
    } else if (_expiryStep != 0) {
        _expiryStep = 0;
        _expiryPhase = 0;
        _expiryDirty = YES;   // 告警解除：把光收干净
    }
}

- (BOOL)needsRedraw {
    return (_expiryActive && _expiryUrgency > 0) || _expiryIntroFrac < 1.0;
}

- (BOOL)needsDisplayNow {
    BOOL dirty = _expiryDirty;
    _expiryDirty = NO;
    return dirty;
}

- (NSRect)expiryRedrawRect {
    return NSIsEmptyRect(_expiryRedrawRect) ? self.bounds : _expiryRedrawRect;
}

- (void)setExpiryAnimationForVerify:(double)phase urgency:(NSInteger)urgency {
    _expiryPhase = MAX(0.0, MIN(0.999999, phase));
    _expiryUrgency = urgency;
    _expiryIntroFrac = 1.0;
    _expiryIntroPending = NO;
    _expiryDirty = NO;
    [self setNeedsDisplay:YES];
}
- (void)resetCursorRects {
    [super resetCursorRects];
    for (NSInteger i = 0; i < (NSInteger)self.center.slots.count && i < kSlotCount; i++) {
        DeskCreditsSlot *s = self.center.slots[(NSUInteger)i];
        [self addCursorRect:[self openRectForVerify:i] cursor:[NSCursor pointingHandCursor]];
        if (PillActionable(s)) {
            [self addCursorRect:[self pillRectForVerify:i] cursor:[NSCursor pointingHandCursor]];
        }
    }
}

- (void)setStandInScreenRect:(NSRect)r {
    _standIn = r;
    _wallpaper = nil;
    _wallpaperAt = nil;
}

- (NSRect)slotRectForVerify:(NSInteger)index {
    if (index < 0 || index >= kSlotCount) return NSZeroRect;
    NSRect b = self.bounds;
    CGFloat contentW = NSWidth(b) - 2 * kPadX;
    CGFloat tileW = (contentW - (kSlotCount - 1) * kTileGap) / (CGFloat)kSlotCount;
    CGFloat top = kPadTop;
    CGFloat h = NSHeight(b) - top - kPadBottom;
    return NSMakeRect(kPadX + index * (tileW + kTileGap), top, tileW, h);
}

- (NSRect)openRectForVerify:(NSInteger)index {
    if (index < 0 || index >= kSlotCount) return NSZeroRect;
    NSRect tile = [self slotRectForVerify:index];
    CGFloat right = NSMaxX(tile) - kTilePadX;
    return NSMakeRect(right - kOpenButtonWidth, NSMinY(tile) + kTilePadTop,
                      kOpenButtonWidth, kOpenButtonHeight);
}

- (NSString *)openTextForVerify { return kOpenButtonIconMark; }

- (NSRect)pillRectForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return NSZeroRect;
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    CGFloat w = CreditsPillWidth(s);
    NSRect tile = [self slotRectForVerify:index];
    CGFloat right = NSMaxX(tile) - kTilePadX;
    CGFloat y = NSMinY(tile) + kTilePadTop + kStatusRowTop;
    return NSMakeRect(right - w, y, w, 13.0);
}

- (NSString *)pillTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    return SlotPillText(self.center.slots[(NSUInteger)index]);
}
- (NSString *)pillToneForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    switch (SlotPillTone(self.center.slots[(NSUInteger)index])) {
        case DeskCreditsPillToneAmber: return @"amber";
        case DeskCreditsPillToneCyan: return @"cyan";
        case DeskCreditsPillToneRed: return @"red";
        default: return @"muted";
    }
}

- (NSInteger)slotIndexAtPoint:(NSPoint)p {
    for (NSInteger i = 0; i < kSlotCount; i++) {
        if (NSPointInRect(p, [self slotRectForVerify:i])) return i;
    }
    return -1;
}

- (NSString *)summaryText {
    DeskCreditsCenterSnapshot *c = self.center;
    if (!c) return @"0 已办 · 0 待办 · 5 待接入";
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    [parts addObject:[NSString stringWithFormat:@"%ld 已办", (long)c.doneCount]];
    [parts addObject:[NSString stringWithFormat:@"%ld 待办", (long)c.pendingCount]];
    if (c.errorCount > 0) {
        [parts addObject:[NSString stringWithFormat:@"%ld 异常", (long)c.errorCount]];
    } else {
        NSInteger unconnected = (NSInteger)c.slots.count - c.connectedCount;
        if (unconnected > 0) {
            [parts addObject:[NSString stringWithFormat:@"%ld 待接入", (long)unconnected]];
        }
    }
    return [parts componentsJoinedByString:@" · "];
}

- (NSString *)oldestSyncText {
    NSTimeInterval t = self.center ? self.center.oldestSyncAt : 0;
    if (t <= 0) return @"未同步";
    NSString *base = DeskCreditsSyncText(t, [NSDate date].timeIntervalSince1970);
    if ([base isEqualToString:@"刚刚同步"]) return @"最旧同步 刚刚";
    base = [base stringByReplacingOccurrencesOfString:@" 同步" withString:@""];
    return [@"最旧同步 " stringByAppendingString:base];
}

- (NSString *)tooltipText {
    DeskCreditsCenterSnapshot *c = self.center;
    if (!c) return @"签到中心";
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableString *t = [NSMutableString stringWithFormat:@"签到中心 · %ld/5 已接入\n",
                          (long)c.connectedCount];
    for (DeskCreditsSlot *s in c.slots) {
        [t appendFormat:@"\n%@ · %@", s.name, s.statusText];
        if (s.kind != DeskCreditsSlotKindUnconnected && s.balance >= 0) {
            [t appendFormat:@" · %@ %@", DeskCreditsFormatPoints(s.balance), s.unit];
        }
        [t appendFormat:@"\n%@\n%@", s.planLine, s.footerText];
        if (s.kind != DeskCreditsSlotKindUnconnected) {
            if (s.platform != DeskCreditsPlatformLongCat) {
                [t appendFormat:@"\n%@", CreditsRecordFullText(s)];
                [t appendFormat:@"\n%@", CreditsLastEventFullText(s)];
            }
        }
        if (s.platform == DeskCreditsPlatformMiniMax) {
            DeskCreditsSnapshot *m = c.minimax;
            if (m.days.count) {
                [t appendString:@"\n7 天："];
                for (DeskCreditsDay *d in m.days) {
                    [t appendFormat:@"%ld:%@%@%@ ", (long)d.dayNo,
                     d.claimed ? @"✓" : @"·",
                     d.points >= 0
                        ? [NSString stringWithFormat:@"+%@", DeskCreditsFormatPoints(d.points)]
                        : @"—",
                     d.bonusPoints > 0
                        ? [NSString stringWithFormat:@"(+%@)", DeskCreditsFormatPoints(d.bonusPoints)]
                        : @""];
                }
            }
            if (m.freeBalance >= 0 || m.purchasedBalance >= 0) {
                [t appendFormat:@"\n免费 %@ · 购买 %@",
                 DeskCreditsFormatPoints(m.freeBalance),
                 DeskCreditsFormatPoints(m.purchasedBalance)];
            }
            [t appendFormat:@"\n上次同步 %@",
             DeskCreditsSyncText(m.lastSyncAt, now)];
        }
        if (s.platform == DeskCreditsPlatformTrae && c.trae) {
            DeskTraeSnapshot *tr = c.trae;
            if (tr.tokenExpiresAt > 0) {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"yyyy-MM-dd HH:mm";
                [t appendFormat:@"\n令牌到期 %@（剩 %.0f 天）",
                 [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:tr.tokenExpiresAt]],
                 MAX(0.0, tr.loginDays)];
            }
            if (tr.hasStatus) {
                [t appendFormat:@"\n今日 %@ +%@", tr.checkedIn ? @"已签" : @"待签",
                 tr.todayCredits >= 0 ? DeskCreditsFormatPoints(tr.todayCredits) : @"—"];
                if (tr.extraCredits > 0) {
                    [t appendFormat:@"（额外 +%@）", DeskCreditsFormatPoints(tr.extraCredits)];
                }
            }
            if (tr.balance >= 0) {
                [t appendFormat:@"\n剩余 %@", DeskCreditsFormatPoints(tr.balance)];
                if (tr.total >= 0) [t appendFormat:@" / %@", DeskCreditsFormatPoints(tr.total)];
                if (tr.consumed >= 0) [t appendFormat:@" · 已用 %@", DeskCreditsFormatPoints(tr.consumed)];
            }
            [t appendString:@"\n自动续期：IDE 关闭时剩 <3 天自动换新"];
            if (tr.renewedAt > 0) {
                NSDateFormatter *rf = [[NSDateFormatter alloc] init];
                rf.dateFormat = @"MM-dd HH:mm";
                [t appendFormat:@"\n上次续期 %@", [rf stringFromDate:[NSDate dateWithTimeIntervalSince1970:tr.renewedAt]]];
            }
            if (tr.refreshExpiresAt > 0) {
                NSDateFormatter *rf = [[NSDateFormatter alloc] init];
                rf.dateFormat = @"yyyy-MM-dd";
                [t appendFormat:@"\nrefreshToken 有效至 %@",
                 [rf stringFromDate:[NSDate dateWithTimeIntervalSince1970:tr.refreshExpiresAt]]];
            }
            [t appendFormat:@"\n上次同步 %@", DeskCreditsSyncText(tr.lastSyncAt, now)];
        }
        if (s.platform == DeskCreditsPlatformQoder && c.qoder) {
            DeskQoderSnapshot *q = c.qoder;
            if (q.quotaTotal >= 0 || q.quotaUsed >= 0) {
                [t appendFormat:@"\n额度 %@ 可用 · 已用 %@ / %@",
                 DeskCreditsFormatPoints(q.balance),
                 DeskCreditsFormatPoints(q.quotaUsed),
                 DeskCreditsFormatPoints(q.quotaTotal)];
            }
            if (q.claimable) {
                [t appendFormat:@"\n本窗口待领 +%@ Credits", DeskCreditsFormatPoints(q.todayAmount)];
            } else if (q.claimed) {
                [t appendFormat:@"\n本窗口已领 +%@ Credits", DeskCreditsFormatPoints(q.claimedAmount)];
            }
            if (q.windowStart > 0 && q.windowEnd > 0) {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"MM-dd HH:mm";
                [t appendFormat:@"\n窗口 %@ ~ %@（北京时间）",
                 [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:q.windowStart]],
                 [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:q.windowEnd]]];
            }
            [t appendFormat:@"\n活动 %ld 项 · 每天 10:00 刷新",
             (long)q.campaignCount];
            [t appendFormat:@"\n上次同步 %@", DeskCreditsSyncText(q.lastSyncAt, now)];
        }
        if (s.platform == DeskCreditsPlatformWorkBuddy && c.workbuddy) {
            DeskWorkbuddySnapshot *w = c.workbuddy;
            if (w.quotaTotal >= 0 || w.quotaUsed >= 0) {
                [t appendFormat:@"\n积分 %@ 可用 · 已用 %@ / %@",
                 DeskCreditsFormatPoints(w.balance),
                 DeskCreditsFormatPoints(w.quotaUsed),
                 DeskCreditsFormatPoints(w.quotaTotal)];
            }
            if (w.hasStatus) {
                [t appendFormat:@"\n今日 %@", w.checkedIn ? @"已签" : (w.activityEnabled ? @"待签" : @"无活动")];
                if (w.todayCredit >= 0) {
                    [t appendFormat:@" +%@", DeskCreditsFormatPoints(w.todayCredit)];
                } else if (w.dailyCredit >= 0) {
                    [t appendFormat:@"（每日 +%@）", DeskCreditsFormatPoints(w.dailyCredit)];
                }
                [t appendFormat:@"\n连签 %.0f 天", w.streakDays];
            }
            if (w.tokenExpiresAt > 0) {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.dateFormat = @"yyyy-MM-dd";
                [t appendFormat:@"\n登录到期 %@",
                 [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:w.tokenExpiresAt]]];
            }
            if (s.expiring3dAmount > 0) {
                [t appendFormat:@"\n72h 内到期 %@ 积分",
                 DeskCreditsFormatPoints(s.expiring3dAmount)];
                if (s.expiring3dDetail.length) [t appendFormat:@"\n%@", s.expiring3dDetail];
            }
            if (s.expiring3dCycleResetText.length) {
                [t appendFormat:@"\n%@", s.expiring3dCycleResetText];
            }
            [t appendFormat:@"\n上次同步 %@", DeskCreditsSyncText(w.lastSyncAt, now)];
        }
        if (s.platform == DeskCreditsPlatformLongCat && c.longcat) {
            DeskLongCatSnapshot *l = c.longcat;
            [t appendFormat:@"\n全部可用 %@ TOKEN", DeskCreditsFormatPoints(l.balance)];
            [t appendFormat:@"\n当前包 %@ TOKEN", DeskCreditsFormatPoints(l.currentBalance)];
            [t appendFormat:@"\n待消耗包 %@ TOKEN", DeskCreditsFormatPoints(l.queuedBalance)];
            [t appendFormat:@"\n有效资源包 %ld 个", (long)l.packCount];
            if (l.expiring3dAmount > 0) {
                [t appendFormat:@"\n72h 内到期 %@ TOKEN",
                 DeskLongCatFormatTokens(l.expiring3dAmount)];
                if (l.expiring3dDetail.length) [t appendFormat:@"\n%@", l.expiring3dDetail];
            }
            if (l.nearestExpiryAt > 0) {
                NSDateFormatter *df = [[NSDateFormatter alloc] init];
                df.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
                df.dateFormat = @"yyyy-MM-dd HH:mm";
                [t appendFormat:@"\n最近到期 %@", [df stringFromDate:
                         [NSDate dateWithTimeIntervalSince1970:l.nearestExpiryAt]]];
            }
            [t appendFormat:@"\n上次同步 %@", DeskCreditsSyncText(l.lastSyncAt, now)];
        }
        if (s.kind == DeskCreditsSlotKindNeedsAuth) {
            [t appendString:s.platform == DeskCreditsPlatformTrae
                ? @"\n点一下这一格打开 Trae" : @"\n点一下这一格发起授权"];
        }
        [t appendFormat:@"\n点顶行右侧 ↗ 启动 %@", s.name];
        if (s.platform == DeskCreditsPlatformLongCat) {
            [t appendString:@"\n点状态行右侧「刷新」更新 Token 余量"];
        } else if (s.kind != DeskCreditsSlotKindUnconnected && s.kind != DeskCreditsSlotKindWorking) {
            [t appendString:@"\n点状态行右侧「签到」可手动补签"];
        }
        if (s.hint.length) [t appendFormat:@"\n%@", s.hint];
    }
    [t appendFormat:@"\n\n%@ · 前四平台独立签到 · LongCat 只读 Token", [self oldestSyncText]];
    return t;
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
    _wallpaperAt = [NSDate date];
    _wallpaperStyle = self.style;
    return _wallpaper;
}

#pragma mark - 校验口

- (NSInteger)slotCountForVerify { return self.center ? self.center.slots.count : 0; }
- (DeskCreditsPlatform)platformForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].platform
        : DeskCreditsPlatformMiniMax;
}
- (NSString *)platformNameForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].name : @"";
}
- (NSString *)planTextForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].planLine : @"";
}
- (NSString *)subLineTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (CreditsSlotHasBreakdown(s)) {
        return [NSString stringWithFormat:@"%@ | %@",
                CreditsSlotBreakdownLeft(s), CreditsSlotBreakdownRight(s)];
    }
    return s.planLine;
}
- (NSString *)expiringTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    return CreditsSlotExpiringText(self.center.slots[(NSUInteger)index]);
}
- (double)expirySheenPhaseForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return -1;
    if (!_expiryActive || _expiryUrgency <= 0) return -1;
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (!DeskCreditsSlotHasExpiring(s)) return -1;
    return _expiryPhase;
}
- (NSInteger)expiryUrgencyForVerify { return _expiryUrgency; }
- (NSInteger)expiryHaloLayerCountForVerify { return _expiryHaloLayers; }
- (BOOL)expiryLampHasSpecularForVerify { return _expiryLampSpecular; }
- (NSString *)statusTextForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].statusText : @"";
}
- (NSString *)balanceTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (s.kind == DeskCreditsSlotKindUnconnected) return @"待接入";
    if (s.balance < 0) return @"—";
    if (s.platform == DeskCreditsPlatformLongCat) return DeskLongCatFormatTokens(s.balance);
    return DeskCreditsFormatPoints(s.balance);
}
- (NSString *)unitTextForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].unit : @"";
}
- (NSString *)footerTextForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].footerText : @"";
}
- (NSString *)footerExpiryAmountForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? (self.center.slots[(NSUInteger)index].footerExpiryAmount ?: @"") : @"";
}
- (NSString *)recordTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (s.kind == DeskCreditsSlotKindUnconnected) return @"";
    return CreditsRecordVerifyText(s);
}
- (NSString *)lastEventTextForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return @"";
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (!CreditsLastEventVisible(s)) return @"";
    return CreditsSlotEventText(s);
}
- (NSInteger)recordRailCountForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return 0;
    DeskCreditsSlot *s = self.center.slots[(NSUInteger)index];
    if (s.kind == DeskCreditsSlotKindUnconnected) return 0;
    return (NSInteger)s.recordRail.count;
}
- (BOOL)recordIsNewHighForVerify:(NSInteger)index {
    if (index < 0 || index >= (NSInteger)self.center.slots.count) return NO;
    return self.center.slots[(NSUInteger)index].recordNewHigh;
}
- (DeskCreditsVisualKind)visualForVerify:(NSInteger)index {
    return (index >= 0 && index < (NSInteger)self.center.slots.count)
        ? self.center.slots[(NSUInteger)index].visual : DeskCreditsVisualNone;
}
- (NSString *)summaryTextForVerify { return [self summaryText]; }
- (NSString *)oldestSyncTextForVerify { return [self oldestSyncText]; }
- (NSString *)tooltipTextForVerify { return [self tooltipText]; }

#pragma mark - 绘制

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    _expiryHaloLayers = 0;      // 探针反映「这一帧实际画了什么」
    _expiryLampSpecular = NO;
    DeskCreditsCenterSnapshot *c = self.center;
    if (!c) c = [DeskCreditsCenterSnapshot centerWithMiniMax:[DeskCreditsSnapshot new]];
    NSRect b = self.bounds;
    DeskSetDrawStyle(self.style);
    BOOL glass = (self.style == DeskStyleHUD || self.style == DeskStyleMacGlass);
    CGFloat plateR = (self.style == DeskStyleMacGlass) ? 16.0 : 14.0;

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:plateR
                                                        yRadius:plateR];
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
        case DeskStyleBare:
        default:
            // 无边玻璃按用户要求不再垫玻璃底：背后完全透出壁纸，只留文字和文字投影
            break;
    }
    if (self.style == DeskStylePlate || self.style == DeskStyleFeather) {
        NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(b, 0.5, 0.5)
                                                            xRadius:14.0
                                                            yRadius:14.0];
        edge.lineWidth = 1.0;
        [[DeskCyan() colorWithAlphaComponent:0.16] setStroke];
        [edge stroke];
    }
    if (!glass) DeskDrawReticle(b, 6.0, 13.0, DeskCyan(), 0.45, 1.2);

    // 四个槽：整块只有槽，没有抬头和表尾
    for (NSInteger i = 0; i < kSlotCount; i++) {
        DeskCreditsSlot *s = i < (NSInteger)c.slots.count ? c.slots[(NSUInteger)i] : nil;
        if (!s) continue;
        [self drawSlot:s in:[self slotRectForVerify:i] shadow:NO];
    }
}

- (void)drawPill:(NSString *)text color:(NSColor *)color right:(CGFloat)right y:(CGFloat)y
      actionable:(BOOL)actionable {
    NSFont *font = Mono(8.0, actionable ? NSFontWeightBold : NSFontWeightSemibold);
    NSDictionary *a = CreditsAttrs(font, color, NO);
    CGFloat tw = [text sizeWithAttributes:a].width;
    CGFloat w = MAX(34.0, tw + 11.0);
    NSRect r = NSMakeRect(right - w, y, w, 13.0);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6.5 yRadius:6.5];
    [[DeskInk() colorWithAlphaComponent:actionable ? 0.72 : 0.55] setFill];
    [p fill];
    [[color colorWithAlphaComponent:actionable ? 0.18 : 0.10] setFill];
    [p fill];
    [[color colorWithAlphaComponent:actionable ? 0.85 : 0.45] setStroke];
    p.lineWidth = actionable ? 1.2 : 1.0;
    [p stroke];
    NSSize ts = [text sizeWithAttributes:a];
    [text drawAtPoint:NSMakePoint(NSMidX(r) - ts.width / 2.0, NSMidY(r) - ts.height / 2.0)
        withAttributes:a];
}

- (void)drawOpenButtonInRect:(NSRect)r {
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6.0 yRadius:6.0];
    [[DeskPaper() colorWithAlphaComponent:0.035] setFill];
    [p fill];
    [[DeskCyan() colorWithAlphaComponent:0.28] setStroke];
    p.lineWidth = 1.0;
    [p stroke];

    // 回归原按钮里的 ↗ 语义：只留一支细箭头，去掉方框（方框在小药丸里显得笨重）。
    // 1.1pt 与卡片 1pt 描边同一档，圆角线帽，不再用 1.5pt 的粗线条。
    // 视图 isFlipped=YES，y 越小越靠上。
    CGFloat cx = NSMidX(r), cy = NSMidY(r);
    NSBezierPath *arrow = [NSBezierPath new];
    arrow.lineWidth = 1.1;
    arrow.lineCapStyle = NSLineCapStyleRound;
    arrow.lineJoinStyle = NSLineJoinStyleRound;
    [arrow moveToPoint:NSMakePoint(cx - 4.0, cy + 4.0)];
    [arrow lineToPoint:NSMakePoint(cx + 4.0, cy - 4.0)];
    [arrow moveToPoint:NSMakePoint(cx - 0.2, cy - 4.0)];
    [arrow lineToPoint:NSMakePoint(cx + 4.0, cy - 4.0)];
    [arrow lineToPoint:NSMakePoint(cx + 4.0, cy + 0.2)];
    [[DeskCyan() colorWithAlphaComponent:0.86] setStroke];
    [arrow stroke];
}

- (void)drawPlanLine:(NSString *)line in:(NSRect)rect shadow:(BOOL)shadow {
    // 小字清晰化：字号不动行高，只提字重与对比度。
    NSFont *font = Mono(7.8, NSFontWeightMedium);
    NSColor *base = [DeskPaper() colorWithAlphaComponent:0.88];
    DrawTextIn(line, rect, font, base, NO, NSTextAlignmentLeft);
}

- (void)drawRecord:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y {
    if (s.platform == DeskCreditsPlatformLongCat) {
        NSFont *labelFont = [NSFont systemFontOfSize:7.4 weight:NSFontWeightSemibold];
        NSFont *valueFont = MonoDigits(9.2, NSFontWeightBold);
        NSDictionary *la = CreditsAttrs(labelFont, [DeskPaper() colorWithAlphaComponent:0.86], NO);
        NSDictionary *va = CreditsAttrs(valueFont, DeskPaper(), NO);
        NSString *current = DeskLongCatFormatTokens(s.currentBalance);
        NSString *queued = DeskLongCatFormatTokens(s.queuedBalance);
        CGFloat labelW = [@"当前" sizeWithAttributes:la].width;
        CGFloat currentW = [current sizeWithAttributes:va].width;
        [@"当前" drawAtPoint:NSMakePoint(x, y + 1.2) withAttributes:la];
        [current drawAtPoint:NSMakePoint(x + labelW + 3.0, y) withAttributes:va];
        NSString *tail = [NSString stringWithFormat:@"· 待用 %@", queued];
        DrawTextIn(tail, NSMakeRect(x + labelW + 6.0 + currentW, y + 1.2,
                                    right - (x + labelW + 6.0 + currentW), 9.0),
                   [NSFont systemFontOfSize:7.4 weight:NSFontWeightSemibold],
                   [DeskPaper() colorWithAlphaComponent:0.88], NO, NSTextAlignmentLeft);
        return;
    }
    NSFont *labelFont = [NSFont systemFontOfSize:7.4 weight:NSFontWeightSemibold];
    NSFont *valueFont = MonoDigits(9.2, NSFontWeightBold);
    NSFont *unitFont = Mono(7.2, NSFontWeightMedium);
    NSFont *dateFont = Mono(7.4, NSFontWeightMedium);
    NSString *label = CreditsRecordLabel(s);
    NSString *value = s.recordMax >= 0
        ? (s.platform == DeskCreditsPlatformLongCat ? DeskLongCatFormatTokens(s.recordMax)
                                                    : DeskCreditsFormatPoints(s.recordMax))
        : @"—";
    NSString *unit = s.unit;
    BOOL showDate = CreditsRecordShowsDate(s);
    NSString *date = showDate ? CreditsRecordDateText(s) : @"";
    NSColor *valueColor = s.recordMax < 0
        ? [DeskPaper() colorWithAlphaComponent:0.45]
        : (s.recordNewHigh ? DeskCyanBright() : DeskPaper());
    NSColor *dateColor = s.recordNewHigh ? DeskCyanBright()
                                         : [DeskPaper() colorWithAlphaComponent:0.88];
    NSDictionary *la = CreditsAttrs(labelFont, [DeskPaper() colorWithAlphaComponent:0.86], NO);
    NSDictionary *va = CreditsAttrs(valueFont, valueColor, NO);
    NSDictionary *ua = CreditsAttrs(unitFont, [DeskPaper() colorWithAlphaComponent:0.86], NO);
    NSDictionary *da = CreditsAttrs(dateFont, dateColor, NO);
    NSSize ls = [label sizeWithAttributes:la];
    NSSize vs = [value sizeWithAttributes:va];
    NSSize us = [unit sizeWithAttributes:ua];
    NSSize ds = showDate ? [date sizeWithAttributes:da] : NSZeroSize;
    CGFloat dateX = showDate ? right - ds.width : right;
    CGFloat labelX = x;
    CGFloat triW = s.recordNewHigh ? 5.0 : 0.0;
    CGFloat valueX = labelX + ls.width + 3.0 + triW;
    CGFloat unitX = valueX + vs.width + 3.0;
    BOOL showLabel = YES;
    BOOL showUnit = (unitX + us.width <= dateX - 3.0);
    if (valueX + vs.width > dateX - 3.0) {
        showLabel = NO;
        showUnit = NO;
        valueX = x;
    }
    // 按基线对齐：label / unit / date 的 ascender 不同，用字体度量而不是盒高。
    CGFloat valueAsc = valueFont.ascender;
    CGFloat labelTop = y + MAX(0.0, valueAsc - labelFont.ascender);
    CGFloat unitTop = y + MAX(0.0, valueAsc - unitFont.ascender);
    CGFloat dateTop = y + MAX(0.0, valueAsc - dateFont.ascender);
    if (showLabel) {
        [label drawAtPoint:NSMakePoint(labelX, labelTop) withAttributes:la];
        if (s.recordNewHigh) {
            CGFloat tx = labelX + ls.width + 3.0;
            CGFloat ty = y + MAX(0.0, (valueAsc - 4.0) / 2.0);
            NSBezierPath *tri = [NSBezierPath bezierPath];
            [tri moveToPoint:NSMakePoint(tx, ty + 4.0)];
            [tri lineToPoint:NSMakePoint(tx + 3.2, ty + 4.0)];
            [tri lineToPoint:NSMakePoint(tx + 1.6, ty)];
            [tri closePath];
            [DeskCyanBright() setFill];
            [tri fill];
        }
    }
    [value drawAtPoint:NSMakePoint(valueX, y) withAttributes:va];
    if (showUnit) {
        [unit drawAtPoint:NSMakePoint(unitX, unitTop) withAttributes:ua];
    }
    if (showDate) {
        [date drawAtPoint:NSMakePoint(dateX, dateTop) withAttributes:da];
    }
}

- (void)drawRecordRail:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y {
    const CGFloat railH = 4.0;
    CGFloat width = right - x;
    if (width <= 0) return;
    // 全宽轨道：只有几天数据时，空格不会缩成右侧一撮几乎看不见的点。
    // 轨道只表示窗口长度，不代表有采样；有采样的天再画短柱。
    [[DeskMuted() colorWithAlphaComponent:0.12] setFill];
    NSRectFill(NSMakeRect(x, y + railH - 1.0, width, 1.0));
    NSInteger n = (NSInteger)s.recordRail.count;
    if (n <= 0) return;
    CGFloat pitch = width / (CGFloat)n;
    CGFloat tickW = MAX(0.6, pitch - 0.45);
    for (NSInteger i = 0; i < n; i++) {
        NSInteger flags = s.recordRail[(NSUInteger)i].integerValue;
        BOOL sampled = (flags & DeskCreditsRecordRailSampled) != 0;
        if (!sampled) continue;
        BOOL peak = (flags & DeskCreditsRecordRailPeak) != 0;
        BOOL today = (flags & DeskCreditsRecordRailToday) != 0;
        CGFloat h = 2.0;
        NSColor *c = [DeskCyan() colorWithAlphaComponent:0.30];
        if (today) {
            h = 3.0;
            c = CreditsAmber();
        }
        if (peak) {
            h = railH;
            c = DeskCyanBright();
        }
        CGFloat ty = y + (railH - h);
        [c setFill];
        NSRectFill(NSMakeRect(x + (CGFloat)i * pitch, ty, tickW, h));
        if (peak && today) {
            [CreditsAmber() setFill];
            NSRectFill(NSMakeRect(x + (CGFloat)i * pitch, y, tickW, 1.0));
        }
    }
}

- (void)drawCycle:(DeskCreditsSlot *)s at:(NSPoint)p {
    NSColor *dim = [DeskMuted() colorWithAlphaComponent:0.22];
    for (NSInteger i = 0; i < 7; i++) {
        NSInteger st = i < (NSInteger)s.cycleStates.count
            ? s.cycleStates[(NSUInteger)i].integerValue : 0;
        BOOL bonus = i < (NSInteger)s.cycleBonuses.count
            && s.cycleBonuses[(NSUInteger)i].boolValue;
        NSColor *c = dim;
        if (st == 1) c = bonus ? DeskCyanBright() : DeskCyan();
        if (st == 2) c = DeskCyanBright();
        if (st == 3) c = CreditsAmber();
        [c setFill];
        NSRectFill(NSMakeRect(p.x + i * 6.0, p.y, 4.0, 4.0));
        if (st == 2 || st == 3) {
            NSBezierPath *ring = [NSBezierPath bezierPathWithRect:
                                  NSMakeRect(p.x + i * 6.0 - 1.0, p.y - 1.0, 6.0, 6.0)];
            ring.lineWidth = 0.8;
            [c setStroke];
            [ring stroke];
        }
    }
}

- (void)drawLoginLife:(DeskCreditsSlot *)s at:(NSPoint)p {
    NSRect track = NSMakeRect(p.x, p.y + 3.0, 40.0, 3.0);
    [[DeskMuted() colorWithAlphaComponent:0.16] setFill];
    NSRectFill(track);
    double total = s.loginTotalDays > 0 ? s.loginTotalDays : 30.0;
    double frac = s.loginTotalDays > 0 ? MIN(1.0, MAX(0.0, s.loginDays / total)) : 0.0;
    if (frac > 0) {
        NSColor *c = s.loginWarn ? CreditsAmber() : DeskCyan();
        [c setFill];
        NSRectFill(NSMakeRect(track.origin.x, track.origin.y,
                              MAX(1.0, NSWidth(track) * frac), 3.0));
    }
}

- (void)drawStreak:(DeskCreditsSlot *)s at:(NSPoint)p {
    NSInteger lit = MAX(0, MIN(s.streakCount, 7));
    for (NSInteger i = 0; i < 7; i++) {
        NSColor *c = i < lit ? DeskCyan() : [DeskMuted() colorWithAlphaComponent:0.22];
        [c setFill];
        NSRectFill(NSMakeRect(p.x + i * 6.0, p.y, 4.0, 4.0));
    }
}

- (void)drawClaim:(DeskCreditsSlot *)s at:(NSPoint)p color:(NSColor *)color {
    NSString *txt = s.claimCount >= 0
        ? [NSString stringWithFormat:@"%ld 项活动", (long)s.claimCount]
        : @"可领 —";
    NSFont *font = Mono(7.0, NSFontWeightSemibold);
    NSColor *chipColor = s.claimCount >= 0 ? DeskCyan() : DeskMuted();
    NSDictionary *a = CreditsAttrs(font, chipColor, NO);
    CGFloat tw = [txt sizeWithAttributes:a].width;
    NSRect chip = NSMakeRect(p.x, p.y - 4.0, tw + 7.0, 10.0);
    NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:chip xRadius:4.0 yRadius:4.0];
    [[chipColor colorWithAlphaComponent:0.05] setFill];
    [cp fill];
    [[chipColor colorWithAlphaComponent:0.26] setStroke];
    cp.lineWidth = 1.0;
    [cp stroke];
    [txt drawAtPoint:NSMakePoint(chip.origin.x + 3.5, chip.origin.y + 2.0) withAttributes:a];
    CGFloat dx = NSMaxX(chip) + 3.0;
    NSRect dot = NSMakeRect(dx, p.y - 1.0, 4.0, 4.0);
    if (s.deviceReady) {
        [DeskCyan() setFill];
        NSRectFill(dot);
    } else {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(dot, 0.5, 0.5)];
        ring.lineWidth = 1.0;
        [[DeskMuted() colorWithAlphaComponent:0.55] setStroke];
        [ring stroke];
    }
    (void)color;
}

- (void)drawTokenPacks:(DeskCreditsSlot *)s at:(NSPoint)p {
    NSColor *active = SlotStatusColor(s);
    for (NSInteger i = 0; i < 3; i++) {
        NSRect dot = NSMakeRect(p.x + i * 7.0, p.y, 4.0, 4.0);
        if (i < s.packCount) {
            [active setFill];
            NSRectFill(dot);
        } else {
            [[DeskMuted() colorWithAlphaComponent:0.22] setFill];
            NSRectFill(dot);
        }
    }
}

// 沿边掠光：三层纯色 dash 叠出「中心窄亮 + 两侧宽淡」，不用渐变 / 光晕，
// 在任何 DeskStyle 底上都不会过曝。相位由 tick: 推进，位置在动而亮度恒定。
// 呼吸灯：整圈边框一条连续 path，alpha = 底值 + 幅度 × 余弦相位。
// 与 monitor_view 的 alertBreath 同一套曲线：0 最暗、1 最亮，无告警时恒为 0。
static double CreditsExpiryBreath(double phase) {
    return 0.5 - 0.5 * cos(2.0 * M_PI * phase);
}

// 到期光影：四层叠加。
// 现状是给 1.3pt 描边叠 NSShadow 当柔光晕——阴影只是这条细线的模糊副本，
// 26pt 的模糊半径把峰值 alpha 摊到 0.15 以下，实测描边外 1px 就回到底色。
// 想要「面发光」就不能靠给细线加阴影，改成 monitor_view 告警灯同一套手绘同心环。
//
// L1 外晕：10 圈同心圆角矩形描边向外扩张，alpha 平方衰减（光溢出卡外）
// L2 内辉：5 圈同心描边向内收缩，alpha 1.6 次幂衰减（卡片自己在发光）
// L3 光键：左上角往下的极淡暖色洗光，给卡片方向感
// L4 描边：呼吸的主要读数落点，保留原来的线宽与亮度分档
- (void)drawExpiryBreathInRect:(NSRect)r urgency:(NSInteger)urgency {
    double b = CreditsExpiryBreath(_expiryPhase);
    NSColor *tint = CreditsExpiryTint(urgency);
    double I = 0.55 + 0.45 * b;              // 呼吸总强度
    const CGFloat kOuterR = 5.0;              // 外晕最大外扩：槽距 10pt，两侧各 5pt 不越界到邻槽
    const CGFloat kCorner = 9.0;

    // L1 外晕：由外向内叠，alpha 平方衰减
    {
        const NSInteger rings = 10;
        CGFloat step = kOuterR / (CGFloat)rings;
        for (NSInteger i = rings - 1; i >= 0; i--) {
            double f = (double)(i + 1) / (double)rings;   // 1 = 最外
            CGFloat off = step * (CGFloat)(i + 1);
            NSRect rr = NSInsetRect(r, -off, -off);
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:rr
                                                            xRadius:kCorner + off
                                                            yRadius:kCorner + off];
            p.lineWidth = step * 1.7;    // 略大于间距 → 圈间无缝
            [[tint colorWithAlphaComponent:0.085 * pow(1.0 - f, 2.0) * I] setStroke];
            [p stroke];
        }
    }
    // L2 内辉：从边框往卡内渐隐，卡片像在自己发光，而不是被一根描边贴着
    {
        const NSInteger rings = 5;
        CGFloat step = 7.0 / (CGFloat)rings;
        for (NSInteger i = rings - 1; i >= 0; i--) {
            double f = (double)(i + 1) / (double)rings;
            CGFloat off = step * (CGFloat)(i + 1);
            NSRect rr = NSInsetRect(r, off, off);
            NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:rr
                                                            xRadius:MAX(1.0, kCorner - off)
                                                            yRadius:MAX(1.0, kCorner - off)];
            p.lineWidth = step * 1.8;
            [[tint colorWithAlphaComponent:0.060 * pow(1.0 - f, 1.6) * I] setStroke];
            [p stroke];
        }
    }
    // L3 光键：左上角往下的极淡暖色洗光。用 NSGradient 的线性模式——
    // 径向模式在这个部署目标上不可用（见 monitor_view.m 的同款注释）。
    {
        NSBezierPath *card = [NSBezierPath bezierPathWithRoundedRect:r
                                                             xRadius:kCorner yRadius:kCorner];
        [NSGraphicsContext saveGraphicsState];
        [card addClip];
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:[tint colorWithAlphaComponent:0.075 * I]
                                                     endingColor:[tint colorWithAlphaComponent:0]];
        [g drawInRect:r angle:225];
        [NSGraphicsContext restoreGraphicsState];
    }
    // L4 实体描边：呼吸的主要读数
    NSBezierPath *edge = [NSBezierPath bezierPathWithRoundedRect:r xRadius:kCorner yRadius:kCorner];
    CGFloat alpha = (urgency >= 2 ? 0.40 : 0.30) + (urgency >= 2 ? 0.55 : 0.42) * b;
    edge.lineWidth = urgency >= 2 ? 1.6 : 1.3;
    [[tint colorWithAlphaComponent:MIN(1.0, alpha)] setStroke];
    [edge stroke];

    _expiryHaloLayers = 4;
}

// 状态灯：球感灯（同心环柔光 + 灯芯 + 顶部白高光 + 暗座），与 monitor_view 告警灯一致。
// 原来是 5×5 硬方块 + 方形阴影，放大后边缘是一条直线，像方糖不像灯。
- (void)drawExpiryLampAt:(NSPoint)p color:(NSColor *)c breath:(double)b {
    const CGFloat s = 5.0;
    CGFloat R = s * 1.05 + 6.0 * b;
    const NSInteger rings = 16;
    for (NSInteger i = rings; i >= 1; i--) {
        double f = (double)i / (double)rings;
        CGFloat rr = R * f;
        [[c colorWithAlphaComponent:(0.020 + 0.032 * b) * (1.0 - f * 0.85)] setFill];
        NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:
                              NSMakeRect(p.x + s / 2.0 - rr, p.y + s / 2.0 - rr, rr * 2, rr * 2)];
        [ring fill];
    }
    [[c colorWithAlphaComponent:0.34 + 0.66 * b] setFill];
    NSRectFill(NSMakeRect(p.x, p.y, s, s));
    // 顶部白高光：视图是翻转的，y 越小越靠上。只留一条细高光，别把灯芯冲成白色。
    [[NSColor colorWithWhite:1 alpha:0.30 + 0.22 * b] setFill];
    NSRectFill(NSMakeRect(p.x + 1.2, p.y + 0.8, s - 2.4, 0.7));
    // 灯座暗边用描边而不是 NSFrameRect：后者会用当前填充色把内部也刷一遍，
    // 5pt 的小灯上会把整个灯芯糊成白色方块。
    NSBezierPath *seat = [NSBezierPath bezierPathWithRect:NSMakeRect(p.x, p.y, s, s)];
    [[NSColor colorWithWhite:0 alpha:0.50] setStroke];
    seat.lineWidth = 1.0;
    [seat stroke];
    _expiryLampSpecular = YES;
}

- (void)drawSlot:(DeskCreditsSlot *)s in:(NSRect)tile shadow:(BOOL)shadow {
    (void)shadow;
    BOOL off = (s.kind == DeskCreditsSlotKindUnconnected);
    NSColor *statusColor = SlotStatusColor(s);
    NSRect body = NSInsetRect(tile, 0.5, 0.5);
    DeskDrawInkPlate(body, 9.0, off ? 0.42 : 0.56, off ? 0.10 : 0.14);
    // 到期告警：整圈边框呼吸（一条连续 path，明暗缓慢起伏），状态灯同相位。
    if (DeskCreditsSlotHasExpiring(s) && _expiryUrgency > 0) {
        [self drawExpiryBreathInRect:body urgency:_expiryUrgency];
    }

    CGFloat x = NSMinX(tile) + kTilePadX;
    CGFloat right = NSMaxX(tile) - kTilePadX;
    CGFloat top = NSMinY(tile) + kTilePadTop;

    // 顶行：状态灯 + 平台名 + 右侧「打开」按钮
    NSColor *ledColor = statusColor;
    BOOL ledGlow = NO;
    if (DeskCreditsSlotHasExpiring(s)) {
        // 灯芯与边框呼吸同相位：亮度慢慢起伏，不同步乱闪。
        double breath = _expiryUrgency > 0 ? CreditsExpiryBreath(_expiryPhase) : 0.0;
        ledColor = [CreditsAmber() colorWithAlphaComponent:0.40 + 0.58 * breath];
        ledGlow = _expiryUrgency > 0;
    }
    CGFloat ledY = top + (kHeadHeight - 5.0) / 2.0;
    if (off) {
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(NSMakeRect(x, ledY, 5.0, 5.0), 0.5, 0.5)];
        ring.lineWidth = 1.0;
        [[DeskMuted() colorWithAlphaComponent:0.55] setStroke];
        [ring stroke];
    } else {
        if (ledGlow) {
            double breath = _expiryUrgency > 0 ? CreditsExpiryBreath(_expiryPhase) : 0.0;
            [self drawExpiryLampAt:NSMakePoint(x, ledY) color:CreditsExpiryTint(_expiryUrgency)
                            breath:breath];
        } else {
            [ledColor setFill];
            NSRectFill(NSMakeRect(x, ledY, 5.0, 5.0));
        }
    }
    NSFont *nameFont = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSColor *nameColor = off ? [DeskPaper() colorWithAlphaComponent:0.78] : DeskPaper();
    CGFloat nameH = nameFont.ascender - nameFont.descender;
    [s.name drawAtPoint:NSMakePoint(x + 9.0, top + MAX(0.0, (kHeadHeight - nameH) / 2.0))
         withAttributes:CreditsAttrs(nameFont, nameColor, NO)];
    NSRect openRect = NSMakeRect(right - kOpenButtonWidth, top,
                                 kOpenButtonWidth, kOpenButtonHeight);
    [self drawOpenButtonInRect:openRect];

    // 副行：MiniMax 有拆分数据时左右分段画「免费 / 购买」，主读数仍是总额；
    // 其它平台以及未授权 / 未知态保持原来的套餐 / 接入方式，位置完全一致。
    NSRect planRect = NSMakeRect(x, top + 21.0, right - x, 10.0);
    if (CreditsSlotHasBreakdown(s)) {
        NSFont *splitFont = Mono(7.8, NSFontWeightMedium);
        DrawTextIn(CreditsSlotBreakdownLeft(s), planRect, splitFont,
                   DeskCyan(), NO, NSTextAlignmentLeft);
        DrawTextIn(CreditsSlotBreakdownRight(s), planRect, splitFont,
                   [DeskPaper() colorWithAlphaComponent:0.88], NO, NSTextAlignmentRight);
    } else {
        [self drawPlanLine:s.planLine in:planRect shadow:NO];
    }

    // 主读数
    NSFont *bigFont = MonoDigits(22.0, NSFontWeightBold);
    CGFloat balanceY = top + 31.0;
    if (off) {
        [@"待接入" drawAtPoint:NSMakePoint(x, balanceY)
                 withAttributes:CreditsAttrs([NSFont systemFontOfSize:13.0 weight:NSFontWeightSemibold],
                                             DeskMuted(), NO)];
    } else if (s.balance < 0) {
        [@"—" drawAtPoint:NSMakePoint(x, balanceY)
            withAttributes:CreditsAttrs(bigFont, [DeskPaper() colorWithAlphaComponent:0.45], NO)];
    } else {
        NSString *bal = s.platform == DeskCreditsPlatformLongCat
            ? DeskLongCatFormatTokens(s.balance) : DeskCreditsFormatPoints(s.balance);
        NSDictionary *ba = CreditsAttrs(bigFont, DeskPaper(), NO);
        [bal drawAtPoint:NSMakePoint(x, balanceY) withAttributes:ba];
        NSSize bs = [bal sizeWithAttributes:ba];
        NSFont *unitFont = Mono(8.0, NSFontWeightMedium);
        // LongCat 的单位要贴住主数字、垂直居中成组；按数字底边对齐会让 TOKEN
        // 下垂到状态行顶部，和「刷新」胶囊粘成一行。其它平台维持原对齐不动。
        CGFloat unitY = s.platform == DeskCreditsPlatformLongCat
            ? balanceY + MAX(0.0, (bs.height - [unitFont ascender]) / 2.0 - 1.0)
            : balanceY + (bs.height - [unitFont ascender] - 1.0);
        [s.unit drawAtPoint:NSMakePoint(x + bs.width + 4.0, unitY)
             withAttributes:CreditsAttrs(unitFont,
                                         [DeskPaper() colorWithAlphaComponent:0.88], NO)];
    }

    // 状态行：今日结果 + 上次日期 + 右侧签到胶囊
    CGFloat statusY = top + kStatusRowTop;
    NSFont *statusFont = [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold];
    NSColor *statusTextColor = off ? DeskMuted() : statusColor;
    NSString *finalEventText = CreditsLastEventVisible(s) ? CreditsSlotEventText(s) : nil;
    NSString *eventText = finalEventText;
    BOOL introActive = NO;
    if (finalEventText && DeskCreditsSlotHasExpiring(s)
        && _expiryIntroPlatform == (NSInteger)s.platform && _expiryIntroFrac < 1.0) {
        // 首次出现时数字滚一遍并淡入；宽度仍按最终文案算，文字不会左右漂移。
        double shown = round(s.expiring3dAmount * _expiryIntroFrac);
        eventText = [NSString stringWithFormat:@"72h %@", DeskCreditsFormatPoints(shown)];
        introActive = YES;
    }
    NSFont *eventFont = Mono(8.0, NSFontWeightSemibold);
    NSColor *eventColor = DeskCreditsSlotHasExpiring(s)
        ? CreditsAmber() : [DeskPaper() colorWithAlphaComponent:0.90];
    if (introActive) {
        eventColor = [eventColor colorWithAlphaComponent:
                      [eventColor alphaComponent] * MAX(0.05, _expiryIntroFrac)];
    }
    NSDictionary *eventAttrs = CreditsAttrs(eventFont, eventColor, NO);
    CGFloat eventW = finalEventText ? [finalEventText sizeWithAttributes:eventAttrs].width : 0;
    CGFloat statusW = [s.statusText sizeWithAttributes:CreditsAttrs(statusFont, statusTextColor, NO)].width;
    CGFloat pillW = CreditsPillWidth(s);
    CGFloat pillX = right - pillW;
    CGFloat statusMax = pillX - 6.0 - x;
    CGFloat eventX = 0;
    if (eventText) {
        CGFloat fullX = pillX - 6.0 - eventW;
        if (fullX - 6.0 - x >= statusW + 2.0) {
            eventX = fullX;
            statusMax = fullX - 6.0 - x;
        } else {
            // 状态文案太长时先缩：到期态缩成纯金额，普通态把「上次 11/10」缩成「11/10」
            NSString *shortEvent = DeskCreditsSlotHasExpiring(s)
                ? DeskCreditsFormatPoints(s.expiring3dAmount)
                : (s.lastCheckInDayKey.length ? CreditsShortDay(s.lastCheckInDayKey) : @"");
            CGFloat shortW = shortEvent.length
                ? [shortEvent sizeWithAttributes:eventAttrs].width : 0;
            CGFloat shortX = pillX - 6.0 - shortW;
            if (shortW > 0 && shortX - 6.0 - x >= statusW + 2.0) {
                eventText = shortEvent;
                eventW = shortW;
                eventX = shortX;
                statusMax = shortX - 6.0 - x;
            } else {
                eventText = nil;
                eventW = 0;
                statusMax = pillX - 6.0 - x;
            }
        }
    }
    CGFloat statusTextH = statusFont.ascender - statusFont.descender;
    DrawTextIn(s.statusText,
               NSMakeRect(x, statusY + MAX(0.0, (13.0 - statusTextH) / 2.0), MAX(0, statusMax), 13.0),
               statusFont, statusTextColor, NO, NSTextAlignmentLeft);
    if (eventText) {
        CGFloat eventH = eventFont.ascender - eventFont.descender;
        [eventText drawAtPoint:NSMakePoint(eventX, statusY + MAX(0.0, (13.0 - eventH) / 2.0))
               withAttributes:eventAttrs];
    }
    [self drawPill:SlotPillText(s) color:SlotPillColor(s)
              right:right y:statusY actionable:PillActionable(s)];

    // 底部：已接入槽用记录行 + 记录尺替代原来的 1pt 分隔线
    CGFloat footY = NSMaxY(tile) - 17.0;
    if (off) {
        [[DeskCyan() colorWithAlphaComponent:0.08] setFill];
        NSRectFill(NSMakeRect(x, footY - 5.0, right - x, 1.0));
    } else if (s.visual == DeskCreditsVisualTokenPacks) {
        [self drawRecord:s atX:x right:right top:footY - 19.0];
    } else {
        [self drawRecord:s atX:x right:right top:footY - 19.0];
        [self drawRecordRail:s atX:x right:right top:footY - 7.5];
    }
    CGFloat vx = x;
    switch (s.visual) {
        case DeskCreditsVisualCycle:
            [self drawCycle:s at:NSMakePoint(vx, footY + 3.0)];
            vx += 44.0;
            break;
        case DeskCreditsVisualLoginLife:
            [self drawLoginLife:s at:NSMakePoint(vx, footY + 1.0)];
            vx += 44.0;
            break;
        case DeskCreditsVisualStreak:
            [self drawStreak:s at:NSMakePoint(vx, footY + 3.0)];
            vx += 44.0;
            break;
        case DeskCreditsVisualClaim:
            [self drawClaim:s at:NSMakePoint(vx, footY + 4.0) color:statusColor];
            vx += (s.claimCount >= 0 ? 40.0 : 34.0) + 7.0;
            break;
        case DeskCreditsVisualTokenPacks:
            [self drawTokenPacks:s at:NSMakePoint(vx, footY + 4.0)];
            vx += 34.0;
            break;
        default:
            break;
    }
    NSColor *footColor = DeskPaper();
    if (off) footColor = DeskMuted();
    else if (s.visual == DeskCreditsVisualLoginLife && s.loginWarn) footColor = CreditsAmber();
    else if (s.visual == DeskCreditsVisualClaim) footColor = DeskMuted();
    // Qoder 底栏「已领 · 明日 10:00 刷新」最长：字号保持 8.0，只靠字重提升清晰度，
    // 再往上加会触发 DrawTextIn 的尾部省略号。
    NSFont *footFont = Mono(8.0, NSFontWeightSemibold);
    // LongCat 的到期金额在底栏（没有状态行日期位），要和它警示的那圈琥珀光呼应：
    // 只给「72h N」这一段染琥珀，单位「 TOKEN」仍是纸色——
    // 整段染色会读成「TOKEN 也要到期」。不加元素、不改坐标，只是已有文字换颜色。
    if (s.footerExpiryAmount.length && DeskCreditsSlotHasExpiring(s)) {
        NSDictionary *fa = CreditsAttrs(footFont, CreditsAmber(), NO);
        CGFloat aw = [s.footerExpiryAmount sizeWithAttributes:fa].width;
        [s.footerExpiryAmount drawAtPoint:NSMakePoint(vx, footY) withAttributes:fa];
        vx += aw;
        NSString *rest = [s.footerText hasPrefix:s.footerExpiryAmount]
            ? [s.footerText substringFromIndex:s.footerExpiryAmount.length] : @"";
        DrawTextIn(rest, NSMakeRect(vx, footY, MAX(0, right - vx), 10.0),
                   footFont, footColor, NO, NSTextAlignmentLeft);
    } else {
        DrawTextIn(s.footerText,
                   NSMakeRect(vx, footY, MAX(0, right - vx), 10.0),
                   footFont, footColor, NO, NSTextAlignmentLeft);
    }
}

#pragma mark - 拖动 / 点击

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self slotIndexAtPoint:p];
    _pressSlot = idx;
    BOOL valid = (idx >= 0 && idx < (NSInteger)self.center.slots.count);
    _pressOpen = (valid && NSPointInRect(p, [self openRectForVerify:idx]));
    _pressPill = (valid && !_pressOpen
                  && NSPointInRect(p, [self pillRectForVerify:idx])
                  && PillActionable(self.center.slots[(NSUInteger)idx]));
    if (event.clickCount == 2 && valid) {
        DeskCreditsPlatform platform = self.center.slots[(NSUInteger)idx].platform;
        BOOL open = _pressOpen;
        BOOL pill = _pressPill;
        _pressSlot = -1;
        _pressOpen = NO;
        _pressPill = NO;
        _dragging = NO;
        if (open) {
            if (self.onSlotOpenApp) self.onSlotOpenApp(platform);
        } else if (pill) {
            if (self.onSlotCheckNow) self.onSlotCheckNow(platform);
        } else if (self.onSlotDoubleClick) {
            self.onSlotDoubleClick(platform);
        }
        return;
    }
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
    if (self.locked) return;   // 全局锁定：拖动只用来取消这次点击，不挪窗
    _dragging = YES;
    [self dragWindowToMouse:p];
}

- (void)dragWindowToMouse:(NSPoint)mouseNow {
    if (!self.window || self.locked || NSEqualRects(_frameAtDragStart, NSZeroRect)) return;
    CGFloat dx = mouseNow.x - _dragStartMouse.x;
    CGFloat dy = mouseNow.y - _dragStartMouse.y;
    NSRect f = _frameAtDragStart;
    f.origin.x = round(f.origin.x + dx);
    f.origin.y = round(f.origin.y + dy);
    [self.window setFrameOrigin:f.origin];
}

- (void)mouseUp:(NSEvent *)event {
    (void)event;
    NSInteger idx = _pressSlot;
    BOOL open = _pressOpen;
    BOOL pill = _pressPill;
    _pressSlot = -1;
    _pressOpen = NO;
    _pressPill = NO;
    BOOL moved = _pressMoved;
    _pressMoved = NO;
    if (_dragging || moved) {
        _dragging = NO;
        if (!self.locked && moved && self.onUserMove) self.onUserMove();
        return;
    }
    if (idx >= 0 && idx < (NSInteger)self.center.slots.count) {
        DeskCreditsPlatform platform = self.center.slots[(NSUInteger)idx].platform;
        if (open) {
            if (self.onSlotOpenApp) self.onSlotOpenApp(platform);
        } else if (pill) {
            if (self.onSlotCheckNow) self.onSlotCheckNow(platform);
        } else if (self.onSlotActivate) {
            self.onSlotActivate(platform);
        }
    }
}

@end
