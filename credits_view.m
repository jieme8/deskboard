#import <math.h>
#import "credits_view.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "doubao_credits.h"
#import "desk_art.h"

// 6 卡满宽 = 24 + 6×160.8 + 5×10 = 1038.8。5 卡可见时板宽仍按实际数算出 868，
// 隐藏逻辑与位置存档零改动。kTileWidth 固化为 160.8，绝不再由此宽度反推，
// 否则 kSlotCount=6 会把 5 张既有卡一起缩到 132.3pt（破坏既有布局）。
const CGFloat kCreditsViewWidth = 1038.8;
// 板高 174 = 10 + 卡高 156 + 8。卡底新增「执行状态 + 今日 token」两行（42pt）。
const CGFloat kCreditsViewHeight = 174.0;

static const CGFloat kPadX = 12.0;
static const CGFloat kPadTop = 10.0;
static const CGFloat kPadBottom = 8.0;
static const CGFloat kTileGap = 10.0;
static const CGFloat kTilePadX = 9.0;
static const CGFloat kTilePadTop = 7.0;
// 顶行 20pt：平台名 + 右上角 34×20 关闭按钮（原外链位置）；签到胶囊在状态行右侧
static const CGFloat kHeadHeight = 20.0;
static const CGFloat kOpenButtonWidth = 34.0;
static const CGFloat kOpenButtonHeight = 20.0;
static const CGFloat kStatusRowTop = 56.0;   // 相对 top 的偏移；胶囊 13pt 高
// 卡底新增区（相对卡顶，方案 A 三列网格）：发丝线 / 执行状态行 / 今日 token 行。
// 两行同构：图标列 12pt（x）· 文字列（x+17）· 右对齐值列。现有六行的 y 全部锚在卡顶。
static const CGFloat kExecSepTop = 111.0;
static const CGFloat kExecRowTop = 117.0;
static const CGFloat kExecRowHeight = 14.0;
static const CGFloat kTokenRowTop = 132.0;
static const CGFloat kTokenRowHeight = 14.0;
static const CGFloat kFootTop = 97.0;        // 原 NSMaxY(tile) - 17，等价于卡顶 + 97
// 关闭按钮标记，只给校验接口用。
static NSString *const kOpenButtonIconMark = @"×";
static const NSInteger kSlotCount = 6;
static const NSUInteger kAllPlatformsMask = (1u << kSlotCount) - 1;
// 卡片定宽固化 160.8：隐藏后不撑宽，只左移补位。
// 禁止改回「由 kCreditsViewWidth 反推」——6 槽时会算出 159.8 并让全部卡缩水。
static const CGFloat kTileWidth = 160.8;
// 单卡隐藏的短脉冲：120ms easeOutCubic，结束立刻停表，不恒真。
static const NSTimeInterval kLayoutAnimDuration = 0.12;

// 到期光晕外晕的最大外扩半径。外扩 5pt 时这一格会整个胀出卡外，可见宽度比邻格多 7pt、
// 高度多 8pt，五张卡看上去就不是一个尺寸了（2026-12-01 用户反馈）。
// 收到 1.5pt 后可见宽高与邻格只差 1~2pt，看不出差别，呼吸读数与告警强度不变。
static const CGFloat kExpiryHaloOuterR = 1.5;

// 局部重绘的相交容差：到期外晕最大外扩 1.5pt，再留 0.5pt 半像素余量。
// 太小会漏画光晕边缘（亮边断线）；太大会把邻槽也画一遍（槽间距 10pt，安全上限 5pt）。
static const CGFloat kSlotClipSlop = 2.0;

// 豆包未签提醒脉冲：3 秒有限时长，分 18 步推进（≈6fps 的相位跳变，比到期掠光更克制），
// 到点 active=NO 立刻停表。绝不做成恒真——那是历史上 60fps 空转的根因。
static const NSTimeInterval kRemindPulseDuration = 3.0;
static const NSInteger kRemindPulseSteps = 18;

// —— 呼吸光影的唯一规格（到期告警 / 豆包未签提醒 / 提醒脉冲共用，2026-12-15 统一）——
// 先生反馈「豆包的发光明显和别的卡片不一致」：原来到期按 urgency 分两档外观
// （常规档琥珀 1.3pt / 紧急档橙红 1.6pt），豆包写死常规档，于是同屏两张卡的
// 色相、线宽、亮度、状态灯型全都不一样。现在静态外观全屏只留一套（取原紧急档），
// 语义分档只保留「节奏」：到期 24h 内 2.5s 一圈，其余 4s；豆包未签按 2.5s。
static const NSInteger kGlowSteps = 16;              // 相位量化档数（决定整卡提交频率）
static const NSTimeInterval kGlowPeriodCalm = 4.0;   // 到期 >24h
static const NSTimeInterval kGlowPeriodUrgent = 2.5; // 到期 ≤24h / 豆包未签
static const CGFloat kGlowEdgeWidth = 1.6;
static const double kGlowEdgeAlphaBase = 0.40;
static const double kGlowEdgeAlphaAmp = 0.55;
static const double kGlowIntensityBase = 0.55;
static const double kGlowIntensityAmp = 0.45;
// 豆包未签常驻呼吸的推进步长 = kGlowPeriodUrgent / kGlowSteps = 2.5s / 16 = 0.15625s。
// main 的独立定时器在未签期间按这个步长推进，与到期紧急档一样逐档平滑（~6.4 档/秒），
// 空闲时退回 1Hz；不叫醒 60fps 共享帧表（能耗红线）。
const NSTimeInterval kCreditsDoubaoBreathStepInterval = 0.15625;

// —— 执行中动效（方案 B v2）：卡框沿边巡光 + 阶段指示器动效 + 秒表 ——
// 只有任务级证据才点亮：Call 真阶段 2.2s / Session 会话级 2.8s。
// Process 进程级（Trae / 豆包）只有存储 mtime —— IDE 空闲/启动时也会写状态库，绝不能当执行中
// （实测乱闪：Trae 没跑任务，state.vscdb mtime 被刷新把 active 判成 YES）。
// 同屏多卡执行时按槽位错开相位（MiniMax -0.34 / WorkBuddy -0.52 圈），不齐步走。
// 相位量化到 20fps（复用共享慢档帧表），只重绘命中的槽，空闲/隐藏即停。
static const NSTimeInterval kExecPatrolPeriodStrong = 2.2;
static const NSTimeInterval kExecPatrolPeriodMid = 2.8;
// 外晕/亮头超出卡框的最大距离（巡光脏矩形外扩；槽间距 10pt，3.5pt 不碰邻格）。
static const CGFloat kExecPatrolSlop = 3.5;
static const double kExecTickHz = 20.0;

// 执行阶段指示器动效周期（秒）：与设计稿 / 稿内 CSS 一一对应。
static const NSTimeInterval kExecThinkPeriod = 1.1;
static const NSTimeInterval kExecThinkStagger = 0.18;
static const NSTimeInterval kExecToolSpinPeriod = 1.6;
static const NSTimeInterval kExecOutPeriod = 0.9;
static const NSTimeInterval kExecRingPulsePeriod = 2.2;
static const NSTimeInterval kExecDotPulsePeriod = 2.4;
static const NSTimeInterval kExecSepFlowPeriod = 2.0;

static double ExecFrac(double v) { return v - floor(v); }
static double ExecCosWave(double t, double period) {
    return 0.5 - 0.5 * cos(2.0 * M_PI * ExecFrac(t / period));
}
// 只有任务级证据（Call / Session）且 executing=YES 才算「真在执行」；
// 进程级（Trae / 豆包）即使被误标 executing 也不驱动任何动效（双保险）。
static BOOL ExecStatusIsLive(DeskExecStatus *e) {
    if (!e || !e.executing) return NO;
    return e.evidence == DeskExecEvidenceCall || e.evidence == DeskExecEvidenceSession;
}
static NSInteger ExecTierForStatus(DeskExecStatus *e) {
    if (!ExecStatusIsLive(e)) return 0;
    return e.evidence == DeskExecEvidenceCall ? 1 : 2;
}
static NSTimeInterval ExecPatrolPeriodForTier(NSInteger tier) {
    return tier == 1 ? kExecPatrolPeriodStrong : kExecPatrolPeriodMid;
}
static double ExecPatrolOffsetForPlatform(DeskCreditsPlatform p) {
    switch (p) {
        case DeskCreditsPlatformMiniMax: return -0.34;
        case DeskCreditsPlatformWorkBuddy: return -0.52;
        default: return 0.0;
    }
}

static NSColor *CreditsRed(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0.42 blue:0.42 alpha:1.0];
}

// 和卡片面板的 PanelAmber 同一支琥珀；DeskWarn 是珊瑚红，不能拿来当“待签”
static NSColor *CreditsAmber(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0.77 blue:0.42 alpha:1.0];
}

// 呼吸光影的唯一色相：全屏所有发光卡（到期告警 / 豆包未签提醒）共用这一支橙红。
// 不直接用珊瑚红（CreditsRed）——那是 NeedsAuth / Error 的语义色，
// 用红会让用户误以为登录失效了。
// 2026-12-15：原来按 urgency 分琥珀 / 橙红两档，导致同屏两张卡色相不一致，已统一。
static NSColor *CreditsGlowTint(void) {
    return [NSColor colorWithSRGBRed:1.0 green:0.60 blue:0.36 alpha:1.0];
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
    // 豆包工作未签提醒：Pending 态胶囊写「签到」，点一下打开豆包活动页去签。
    // 其余只读态（LongCat / 豆包已签）维持原「刷新」，不显示签到。
    if (s.platform == DeskCreditsPlatformDoubao && s.kind == DeskCreditsSlotKindPending) return @"签到";
    if (s.platform == DeskCreditsPlatformLongCat || s.platform == DeskCreditsPlatformDoubao) {
        if (s.kind == DeskCreditsSlotKindNeedsAuth) return @"登录";
        if (s.kind == DeskCreditsSlotKindWorking) return @"同步中";
        if (s.kind == DeskCreditsSlotKindUnconnected) return @"待接入";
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
                case DeskCreditsPlatformDoubao: return @"登录";
            }
            return @"登录";
        case DeskCreditsSlotKindError: return @"重试";
        case DeskCreditsSlotKindWorking: return @"处理中";
        default: return @"待接入";
    }
}

static BOOL PillActionable(DeskCreditsSlot *s) {
    if (s.platform == DeskCreditsPlatformLongCat || s.platform == DeskCreditsPlatformDoubao)
        return s.kind != DeskCreditsSlotKindWorking && s.kind != DeskCreditsSlotKindUnconnected;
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
    // 2026-12-13 崩溃根因：drawSlot → CreditsAttrs 的字典字面量收到 nil，
    // +[NSDictionary dictionaryWithObjects:forKeys:count:] 抛 NSInvalidArgumentException，
    // 直接在 drawRect 里把整个 App 带崩（EXC_BREAKPOINT/SIGTRAP）。
    // 画一张卡片不值得让进程死掉：nil 用同款中性默认值兜住，正常路径一个字节不变。
    if (!font) font = [NSFont systemFontOfSize:11.0];
    if (!color) color = DeskPaper();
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
    // 标签固定显示窗口长度；实际采样天数见悬停详情「已记录 X/窗口 天」。
    return [NSString stringWithFormat:@"%ld天最高",
            (long)kDeskCreditsRecordWindowDays];
}

static NSString *CreditsRecordDateText(DeskCreditsSlot *s) {
    // 记录行右侧是「上次 MM/DD」，不是峰值日；峰值日仍在悬停详情。
    // 不调用 CreditsLastEventText（定义在后面），避免前向声明。
    return s.lastCheckInDayKey.length
        ? [NSString stringWithFormat:@"上次 %@", CreditsShortDay(s.lastCheckInDayKey)]
        : @"上次 —";
}

// 记录行右侧现在放「上次签到」；峰值日只在悬停详情里出现，不再占卡面。
static BOOL CreditsRecordShowsDate(DeskCreditsSlot *s) {
    return s.lastCheckInDayKey.length > 0;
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

static NSString *CreditsClockText(NSTimeInterval t) {
    NSTimeInterval sec = t - DeskCreditsDayStart(t);
    if (sec < 0) sec = 0;
    long long m = (long long)floor(sec / 60.0);
    return [NSString stringWithFormat:@"%02lld:%02lld", (m / 60) % 24, m % 60];
}

// 悬停里的刷新说明：间隔 + 最近刷新 + 距下次（含下次时刻）；静默给恢复时刻；错误只说在重试。
static NSString *CreditsRefreshLine(DeskCreditsSlot *s, NSTimeInterval now) {
    DeskCreditsRefreshBadgeTone tone = DeskCreditsRefreshBadgeToneNone;
    NSString *badge = DeskCreditsRefreshBadge(s, now, &tone, NULL);
    if (!badge.length) return @"";
    NSTimeInterval interval = DeskCreditsPlatformRefreshInterval(s.platform);
    NSString *cadence = [NSString stringWithFormat:@"每 %ld 分钟刷新", (long)(interval / 60)];
    NSString *last = (s.lastSyncAt > 0) ? DeskCreditsLastRefreshText(s.lastSyncAt, now) : @"";
    NSString *lastSeg = last.length ? [NSString stringWithFormat:@" · 上次 %@", last] : @"";
    if (tone == DeskCreditsRefreshBadgeToneBusy) {
        return [NSString stringWithFormat:@"%@ · 正在刷新%@", cadence, lastSeg];
    }
    if (tone == DeskCreditsRefreshBadgeToneError) {
        return [NSString stringWithFormat:@"%@ · 错误态，自动重试中%@", cadence, lastSeg];
    }
    if (tone == DeskCreditsRefreshBadgeToneSilent) {
        NSTimeInterval resume = DeskCreditsNextWindowStart(now);
        if (resume <= 0) resume = DeskCreditsNextWindowStart(s.lastSyncAt + interval);
        BOOL nextDay = resume >= DeskCreditsDayStart(now) + 86400.0;
        return [NSString stringWithFormat:@"%@ · 静默中，%@%@ 恢复刷新%@",
                cadence, nextDay ? @"次日 " : @"", CreditsClockText(resume), lastSeg];
    }
    if (!(s.lastSyncAt > 0)) {
        return [NSString stringWithFormat:@"%@ · 尚未成功同步", cadence];
    }
    NSTimeInterval next = s.lastSyncAt + interval;
    NSString *nextSeg = [badge isEqualToString:@"0s"]
        ? @"即将刷新"
        : [NSString stringWithFormat:@"距下次 %@（%@）", badge, CreditsClockText(next)];
    return [NSString stringWithFormat:@"%@%@ · %@", cadence, lastSeg, nextSeg];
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
// 外观规格见文件头的 kGlow*（2026-12-15 起与豆包未签提醒共用同一套）。
// 呼吸是慢变量，亮度走连续相位 _expiryPhase、与步数无关；step 只决定整卡纹理提交频率。
// 步数 40→16 把 CA 提交从 16fps 降到 6.4fps；活动监视器告警呼吸 kAlertSteps=32
// （monitor_view.m:49）仍保持原帧率，二者互不影响。
static const NSTimeInterval kExpiryIntroDuration = 0.45;
static const NSInteger kExpiryNoPlatform = -1;

// 有 72h 能力的平台恒显「72h N」；N=0 也显示，用暗灰（见 eventColor）。
// 没有该能力的平台（Qoder）仍走「上次 MM/DD」。
static NSString *CreditsSlotExpiringText(DeskCreditsSlot *s) {
    if (!DeskPlatformHas72h(s.platform)) return @"";
    if (!s.connected || s.kind == DeskCreditsSlotKindUnconnected) return @"";
    if (s.kind == DeskCreditsSlotKindNeedsAuth || s.kind == DeskCreditsSlotKindError) return @"";
    double amount = s.expiring3dAmount > 0 ? s.expiring3dAmount : 0;
    NSString *text = s.platform == DeskCreditsPlatformLongCat
        ? DeskLongCatFormatTokens(amount) : DeskCreditsFormatPoints(amount);
    return [NSString stringWithFormat:@"72h %@", text];
}

// 状态行右侧同一位置：有 72h 能力的平台显示金额，其余显示「上次 11/29」。
static NSString *CreditsSlotEventText(DeskCreditsSlot *s) {
    NSString *expiring = CreditsSlotExpiringText(s);
    return expiring.length ? expiring : CreditsLastEventText(s);
}

// 限额配色 / 阈值都走 credits.h 的纯函数（DeskCreditsSlotShowsQuota / DeskCreditsQuotaToneForPercent）；
// 卡面不再画双段限额条，数值都在悬停详情里。

// 上限封到 100：接口万一返回 100.5%，llround 会显示成 101%，读起来像渲染坏了。
// 条的填充宽度本来就封顶在满格，文字跟着封顶才一致。
static NSString *CreditsQuotaPercentText(double used) {
    long v = (long)llround(MAX(0.0, used));
    return [NSString stringWithFormat:@"%ld%%", (long)MIN(100, v)];
}

// 副行 5H 紧凑倒计时：绝对时间戳本地换算，休眠后不会失效。
// 胶囊已把「剩余时间」语义独立成组，文本不再重复「剩」字（先生的视觉确认）。
// 向上取整到分钟，避免「0 分」提前出现；过期后API下一拍会换新的 endAt，
// 这期间直接标「已重置」比继续显示负数更诚实。宽度按 8.2pt 等宽粗体控制在 30pt 内。
static NSString *CreditsQuotaCountdownText(DeskCreditsSlot *s, NSTimeInterval now) {
    if (!DeskCreditsSlotShowsQuota(s)) return @"";
    NSTimeInterval e = s.quotaIntervalEndAt;
    if (!(e > 0)) return @"";
    NSTimeInterval left = e - now;
    if (left <= 0) return @"已重置";
    long mins = (long)ceil(left / 60.0);
    long h = mins / 60;
    long m = mins % 60;
    if (h > 0) return [NSString stringWithFormat:@"%ldh%02ld", h, m];
    return [NSString stringWithFormat:@"%ldm", MAX(1L, m)];
}

// 周剩余倒计时：与 5H 同一套绝对时间戳口径，休眠后不失效。
// 格式为 NdNh（如 3d4h）；不足一天走 NhMM / Nm，过期标「已重置」，无时间戳空串。
static NSString *CreditsQuotaWeeklyCountdownText(DeskCreditsSlot *s, NSTimeInterval now) {
    if (!DeskCreditsSlotShowsQuota(s)) return @"";
    NSTimeInterval e = s.quotaWeeklyEndAt;
    if (!(e > 0)) return @"";
    NSTimeInterval left = e - now;
    if (left <= 0) return @"已重置";
    long mins = (long)ceil(left / 60.0);
    long d = mins / (24 * 60);
    long h = (mins % (24 * 60)) / 60;
    long m = mins % 60;
    if (d > 0) return [NSString stringWithFormat:@"%ldd%ldh", d, h];
    if (h > 0) return [NSString stringWithFormat:@"%ldh%02ld", h, m];
    return [NSString stringWithFormat:@"%ldm", MAX(1L, m)];
}


// 悬停里的重置时刻：绝对时间 + 剩余时长（副行另有分钟级紧凑倒计时）。
static NSString *CreditsQuotaResetText(NSTimeInterval endAt, NSTimeInterval now) {
    if (!(endAt > 0)) return @"重置时间未知";
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"MM-dd HH:mm";
    NSString *when = [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:endAt]];
    NSTimeInterval left = endAt - now;
    if (left <= 0) return [NSString stringWithFormat:@"%@ 已重置", when];
    NSInteger mins = (NSInteger)ceil(left / 60.0);
    NSInteger d = mins / (24 * 60);
    NSInteger h = (mins % (24 * 60)) / 60;
    NSInteger mi = mins % 60;
    NSString *rest;
    if (d > 0) rest = [NSString stringWithFormat:@"%ld 天 %ld 小时", (long)d, (long)h];
    else if (h > 0) rest = [NSString stringWithFormat:@"%ld 小时 %ld 分", (long)h, (long)mi];
    else rest = [NSString stringWithFormat:@"%ld 分", (long)mi];
    return [NSString stringWithFormat:@"%@ 重置（剩 %@）", when, rest];
}

static NSString *CreditsQuotaTooltipLine(NSString *label, double used, double total,
                                         NSTimeInterval endAt, NSTimeInterval now) {
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@ · 已用 %@",
                             label, CreditsQuotaPercentText(used)];
    if (isfinite(total) && total >= 0) {
        [line appendFormat:@" / 总额 %@", CreditsQuotaPercentText(total)];
    }
    [line appendFormat:@"\n%@", CreditsQuotaResetText(endAt, now)];
    return line;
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
    if (s.recordMax < 0) {
        return [NSString stringWithFormat:@"%ld天最高 —",
                (long)kDeskCreditsRecordWindowDays];
    }
    NSString *peak = s.recordPeakDayKey.length ? s.recordPeakDayKey : @"—";
    return [NSString stringWithFormat:@"%@ %@ %@ · %@ · 已记录 %ld/%ld 天",
            CreditsRecordLabel(s), DeskCreditsFormatPoints(s.recordMax), s.unit, peak,
            (long)MIN(kDeskCreditsRecordWindowDays, MAX(0, s.recordCoverageDays)),
            (long)kDeskCreditsRecordWindowDays];
}


#pragma mark - AI 员工化（工牌）

// 副行固定人设一句话：原来的套餐 / 登录方式 / 限额细项都挪进悬停详情（tooltipText 已给 planLine）。
static NSString *CreditsEmployeePersona(DeskCreditsPlatform p) {
    switch (p) {
        case DeskCreditsPlatformTrae:      return @"高冷大神 · 自动续期";
        case DeskCreditsPlatformWorkBuddy: return @"靠谱老黄牛 · 浏览器登录";
        case DeskCreditsPlatformQoder:     return @"神秘外援 · 状态看不到";
        case DeskCreditsPlatformMiniMax:   return @"话痨卷王 · 自动续期";
        case DeskCreditsPlatformLongCat:   return @"急性子长猫 · 按量";
        case DeskCreditsPlatformDoubao:    return @"元气搭子 · 5H/7D 班次";
    }
    return @"";
}

// 员工昵称：人设里 « · » 前面那半句（限额副行空间窄，只放昵称）。
static NSString *CreditsEmployeeNickname(DeskCreditsPlatform p) {
    NSString *persona = CreditsEmployeePersona(p);
    NSRange sep = [persona rangeOfString:@" · "];
    return sep.location == NSNotFound ? persona : [persona substringToIndex:sep.location];
}

// 体力的强调色：和头像主色同一支（体力条用）。
static NSColor *CreditsEmployeeAccent(DeskCreditsPlatform p) {
    switch (p) {
        case DeskCreditsPlatformTrae:      return [NSColor colorWithSRGBRed:1.00 green:0.69 blue:0.36 alpha:1.0];
        case DeskCreditsPlatformWorkBuddy: return CreditsAmber();
        case DeskCreditsPlatformQoder:     return [NSColor colorWithSRGBRed:0.66 green:0.72 blue:1.00 alpha:1.0];
        case DeskCreditsPlatformMiniMax:   return DeskCyan();
        case DeskCreditsPlatformLongCat:   return [NSColor colorWithSRGBRed:1.00 green:0.56 blue:0.83 alpha:1.0];
        case DeskCreditsPlatformDoubao:    return [NSColor colorWithSRGBRed:1.00 green:0.70 blue:0.54 alpha:1.0];
    }
    return DeskCyan();
}

// 体力条填充 = 余额 ÷ 窗口最高（满条即巅峰）；没有窗口纪录的平台退回 5H 剩余额度。
static double CreditsStaminaFraction(DeskCreditsSlot *s) {
    if (!s || s.balance < 0) return 0.0;
    if (s.recordMax > 0) {
        return MAX(0.0, MIN(1.0, s.balance / s.recordMax));
    }
    if (DeskCreditsSlotShowsQuota(s) && s.quotaIntervalUsedPercent >= 0) {
        return MAX(0.0, MIN(1.0, (100.0 - s.quotaIntervalUsedPercent) / 100.0));
    }
    return 0.0;
}

// 限额配色 / 阈值都走 credits.h 的纯函数（DeskCreditsSlotShowsQuota / DeskCreditsQuotaToneForPercent）。
static NSColor *CreditsQuotaToneColor(DeskCreditsQuotaTone tone) {
    switch (tone) {
        case DeskCreditsQuotaToneCrit: return CreditsRed();
        case DeskCreditsQuotaToneWarn: return CreditsAmber();
        case DeskCreditsQuotaToneCalm: return DeskCyan();
    }
    return DeskCyan();
}

// 限额副行的可读文本（与卡面同口径；空串 = 没画限额条，副行画完整人设）。
static NSString *CreditsQuotaLineText(DeskCreditsSlot *s) {
    if (!DeskCreditsSlotShowsQuota(s)) return @"";
    NSString *weekTag = s.platform == DeskCreditsPlatformDoubao ? @"7D" : @"周";
    return [NSString stringWithFormat:@"5H %@ | %@ %@",
            CreditsQuotaPercentText(s.quotaIntervalUsedPercent), weekTag,
            CreditsQuotaPercentText(s.quotaWeeklyUsedPercent)];
}

// 卡底执行行第一人称台词：按证据分层说话，看不到就不硬说在干活。
static NSString *CreditsEmployeeExecLine(DeskExecStatus *e) {
    if (!e || e.evidence == DeskExecEvidenceNone) return @"看不到在干嘛";
    if (e.phase == DeskExecPhaseOff) return @"下班了";
    if (e.phase == DeskExecPhaseWait) return @"老板，等你验收";
    if (e.evidence == DeskExecEvidenceProcess) return @"在工位 · 阶段未知";
    // Call / Session：只有 executing（真在跑）才直播阶段 / 会话。
    if (!e.executing) {
        if (e.evidence == DeskExecEvidenceSession) return @"老板，等你验收";
        return @"在工位 · 阶段未知";
    }
    switch (e.phase) {
        case DeskExecPhaseThink: return @"在想…";
        case DeskExecPhaseTool:  return @"在干：调工具";
        case DeskExecPhaseOut:   return @"在写了…";
        case DeskExecPhaseRunning:
            if (e.evidence == DeskExecEvidenceSession && e.text.length) {
                return [@"在干：" stringByAppendingString:e.text];
            }
            return @"在工位 · 阶段未知";
        default: return @"在工位 · 阶段未知";
    }
}

// —— 18pt 小头像（40×40 网格缩放到目标矩形）——
static NSColor *CreditsAvaColor(int r, int g, int b) {
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:1.0];
}
static NSRect CreditsAvaRect(NSPoint o, CGFloat s, CGFloat x, CGFloat y, CGFloat w, CGFloat h) {
    return NSMakeRect(o.x + x * s, o.y + y * s, w * s, h * s);
}
static NSPoint CreditsAvaPoint(NSPoint o, CGFloat s, CGFloat x, CGFloat y) {
    return NSMakePoint(o.x + x * s, o.y + y * s);
}
static void CreditsAvaFillOval(NSPoint o, CGFloat s, CGFloat x, CGFloat y, CGFloat w, CGFloat h, NSColor *c) {
    [c setFill];
    [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, x, y, w, h)] fill];
}
static void CreditsAvaStrokeCurve(NSPoint o, CGFloat s, CGFloat x0, CGFloat y0,
                                  CGFloat cx1, CGFloat cy1, CGFloat cx2, CGFloat cy2,
                                  CGFloat x1, CGFloat y1, CGFloat width40, NSColor *c) {
    NSBezierPath *pth = [NSBezierPath bezierPath];
    [pth moveToPoint:CreditsAvaPoint(o, s, x0, y0)];
    [pth curveToPoint:CreditsAvaPoint(o, s, x1, y1)
        controlPoint1:CreditsAvaPoint(o, s, cx1, cy1)
        controlPoint2:CreditsAvaPoint(o, s, cx2, cy2)];
    pth.lineWidth = width40 * s;
    pth.lineCapStyle = NSLineCapStyleRound;
    [c setStroke];
    [pth stroke];
}

// 六个员工一人一张脸：只画在顶行 18×18 的头像位（不是装饰，是工牌照片）。
static void CreditsDrawEmployeeAvatar(DeskCreditsPlatform p, NSRect r) {
    NSPoint o = r.origin;
    CGFloat s = NSWidth(r) / 40.0;
    switch (p) {
        case DeskCreditsPlatformTrae: {
            // 高冷大神：绿脸 + 墨镜 + 一抹笑
            [CreditsAvaColor(77, 189, 132) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 3, 5, 34, 30)
                                             xRadius:11 * s yRadius:11 * s] fill];
            NSColor *dark = CreditsAvaColor(15, 36, 28);
            [dark setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 7, 15, 11, 6)
                                             xRadius:3 * s yRadius:3 * s] fill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 22, 15, 11, 6)
                                             xRadius:3 * s yRadius:3 * s] fill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 18, 17, 4, 2)
                                             xRadius:1 * s yRadius:1 * s] fill];
            CreditsAvaStrokeCurve(o, s, 13, 27, 17.7, 31, 22.3, 31, 27, 27, 2.4,
                                  CreditsAvaColor(15, 53, 38));
            break;
        }
        case DeskCreditsPlatformWorkBuddy: {
            // 靠谱老黄牛：橙色小熊 + 笑眼
            [CreditsAvaColor(240, 162, 58) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 5, 4, 10, 10)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 25, 4, 10, 10)] fill];
            [CreditsAvaColor(255, 207, 122) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 5.5, 7.5, 29, 29)] fill];
            NSColor *brown = CreditsAvaColor(74, 44, 10);
            CreditsAvaStrokeCurve(o, s, 11, 22, 12.7, 17.4, 16.3, 17.4, 18, 22, 2.4, brown);
            CreditsAvaStrokeCurve(o, s, 22, 22, 23.7, 17.4, 27.3, 17.4, 29, 22, 2.4, brown);
            CreditsAvaStrokeCurve(o, s, 15, 27, 18, 31.5, 22, 31.5, 25, 27, 2.2, brown);
            break;
        }
        case DeskCreditsPlatformQoder: {
            // 神秘外援：紫色兜帽 + 黑脸里两点青光
            [CreditsAvaColor(126, 107, 224) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 4, 3, 32, 34)
                                             xRadius:15 * s yRadius:15 * s] fill];
            [CreditsAvaColor(26, 18, 60) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 11, 13.5, 18, 17)] fill];
            [CreditsAvaColor(169, 244, 255) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 14.7, 19.2, 3.6, 3.6)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 21.7, 19.2, 3.6, 3.6)] fill];
            break;
        }
        case DeskCreditsPlatformMiniMax: {
            // 话痨卷王：蓝色小机器人 + 天线 + 面罩里两只亮眼
            NSBezierPath *ant = [NSBezierPath bezierPath];
            [ant moveToPoint:CreditsAvaPoint(o, s, 20, 8)];
            [ant lineToPoint:CreditsAvaPoint(o, s, 20, 4)];
            ant.lineWidth = 2.2 * s;
            ant.lineCapStyle = NSLineCapStyleRound;
            [CreditsAvaColor(127, 201, 239) setStroke];
            [ant stroke];
            CreditsAvaFillOval(o, s, 17.8, 1.0, 4.4, 4.4, CreditsAvaColor(255, 209, 107));
            [CreditsAvaColor(84, 189, 240) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 4, 7, 32, 26)
                                             xRadius:10 * s yRadius:10 * s] fill];
            [CreditsAvaColor(12, 43, 64) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 8, 12, 24, 16)
                                             xRadius:8 * s yRadius:8 * s] fill];
            [CreditsAvaColor(159, 243, 255) setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 12.4, 16.9, 5.2, 5.2)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 22.4, 16.9, 5.2, 5.2)] fill];
            break;
        }
        case DeskCreditsPlatformLongCat: {
            // 急性子长猫：粉色长条猫 + 猫耳 + 皱眉
            [CreditsAvaColor(255, 196, 236) setFill];
            NSBezierPath *earL = [NSBezierPath bezierPath];
            [earL moveToPoint:CreditsAvaPoint(o, s, 6, 15)];
            [earL lineToPoint:CreditsAvaPoint(o, s, 4, 5)];
            [earL lineToPoint:CreditsAvaPoint(o, s, 14, 11)];
            [earL closePath];
            [earL fill];
            NSBezierPath *earR = [NSBezierPath bezierPath];
            [earR moveToPoint:CreditsAvaPoint(o, s, 26, 11)];
            [earR lineToPoint:CreditsAvaPoint(o, s, 35, 5)];
            [earR lineToPoint:CreditsAvaPoint(o, s, 34, 15)];
            [earR closePath];
            [earR fill];
            [CreditsAvaColor(245, 155, 216) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:CreditsAvaRect(o, s, 4, 12, 32, 22)
                                             xRadius:11 * s yRadius:11 * s] fill];
            NSColor *ink = CreditsAvaColor(61, 21, 51);
            [ink setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 12, 21, 4, 4)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 24, 21, 4, 4)] fill];
            CreditsAvaStrokeCurve(o, s, 18, 27.5, 19, 29.5, 21, 29.5, 22, 27.5, 1.8, ink);
            // 八字眉
            NSBezierPath *browL = [NSBezierPath bezierPath];
            [browL moveToPoint:CreditsAvaPoint(o, s, 11, 19)];
            [browL lineToPoint:CreditsAvaPoint(o, s, 15, 20.3)];
            browL.lineWidth = 1.8 * s; browL.lineCapStyle = NSLineCapStyleRound;
            [ink setStroke]; [browL stroke];
            NSBezierPath *browR = [NSBezierPath bezierPath];
            [browR moveToPoint:CreditsAvaPoint(o, s, 29, 19)];
            [browR lineToPoint:CreditsAvaPoint(o, s, 25, 20.3)];
            browR.lineWidth = 1.8 * s; browR.lineCapStyle = NSLineCapStyleRound;
            [browR stroke];
            break;
        }
        case DeskCreditsPlatformDoubao: {
            // 元气搭子：米白小包子 + 褶子 + 腮红
            NSBezierPath *bun = [NSBezierPath bezierPath];
            [bun moveToPoint:CreditsAvaPoint(o, s, 4, 29)];
            [bun curveToPoint:CreditsAvaPoint(o, s, 20, 8)
                controlPoint1:CreditsAvaPoint(o, s, 4, 15)
                controlPoint2:CreditsAvaPoint(o, s, 11, 8)];
            [bun curveToPoint:CreditsAvaPoint(o, s, 36, 29)
                controlPoint1:CreditsAvaPoint(o, s, 29, 8)
                controlPoint2:CreditsAvaPoint(o, s, 36, 15)];
            [bun curveToPoint:CreditsAvaPoint(o, s, 20, 36)
                controlPoint1:CreditsAvaPoint(o, s, 36, 34)
                controlPoint2:CreditsAvaPoint(o, s, 31, 36)];
            [bun curveToPoint:CreditsAvaPoint(o, s, 4, 29)
                controlPoint1:CreditsAvaPoint(o, s, 9, 36)
                controlPoint2:CreditsAvaPoint(o, s, 4, 34)];
            [bun closePath];
            [CreditsAvaColor(255, 230, 200) setFill];
            [bun fill];
            NSColor *pleat = CreditsAvaColor(232, 184, 140);
            NSBezierPath *pl = [NSBezierPath bezierPath];
            [pl moveToPoint:CreditsAvaPoint(o, s, 20, 8)];
            [pl lineToPoint:CreditsAvaPoint(o, s, 15, 18)];
            [pl moveToPoint:CreditsAvaPoint(o, s, 20, 8)];
            [pl lineToPoint:CreditsAvaPoint(o, s, 25, 18)];
            pl.lineWidth = 1.8 * s; pl.lineCapStyle = NSLineCapStyleRound;
            [pleat setStroke]; [pl stroke];
            NSColor *brown = CreditsAvaColor(74, 44, 22);
            [brown setFill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 12, 22, 4, 4)] fill];
            [[NSBezierPath bezierPathWithOvalInRect:CreditsAvaRect(o, s, 24, 22, 4, 4)] fill];
            CreditsAvaStrokeCurve(o, s, 17, 27.5, 19, 30.5, 21, 30.5, 23, 27.5, 1.8, brown);
            CreditsAvaFillOval(o, s, 7.5, 25.5, 4, 3, [CreditsAvaColor(255, 156, 156) colorWithAlphaComponent:0.5]);
            CreditsAvaFillOval(o, s, 28.5, 25.5, 4, 3, [CreditsAvaColor(255, 156, 156) colorWithAlphaComponent:0.5]);
            break;
        }
        default:
            break;
    }
}

@interface DeskCreditsView ()
- (NSString *)summaryText;
- (NSString *)oldestSyncText;
- (NSString *)tooltipText;
- (void)drawSlot:(DeskCreditsSlot *)s in:(NSRect)tile shadow:(BOOL)shadow;
- (void)drawRecord:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y;
- (void)drawStaminaBar:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y;
- (void)drawQuotaSubline:(DeskCreditsSlot *)s in:(NSRect)row;
- (void)drawCycle:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawLoginLife:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawStreak:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawClaim:(DeskCreditsSlot *)s at:(NSPoint)p color:(NSColor *)color;
- (void)drawTokenPacks:(DeskCreditsSlot *)s at:(NSPoint)p;
- (void)drawPlanLine:(NSString *)line in:(NSRect)rect shadow:(BOOL)shadow;
- (void)drawCloseButtonInRect:(NSRect)r;
- (void)drawPill:(NSString *)text color:(NSColor *)color right:(CGFloat)right y:(CGFloat)y
      actionable:(BOOL)actionable;
- (void)drawRefreshBadgeForSlot:(DeskCreditsSlot *)s right:(CGFloat)right top:(CGFloat)top;
- (void)refreshBadges;
- (NSTimeInterval)badgeNow;
// 单卡隐藏：按可见槽序做几何/绘制/命中的统一映射，原数组顺序与数据层都不动。
- (BOOL)platformIsVisible:(DeskCreditsPlatform)p;
- (NSInteger)visibleSlotCount;
- (DeskCreditsSlot *)slotAtVisibleIndex:(NSInteger)index;
- (NSInteger)visibleIndexOfPlatform:(DeskCreditsPlatform)p;
- (void)recomputeExpiryForVisibilityChange;
- (void)applyHoverSlot:(NSInteger)index;
- (BOOL)slotShowsAmberAlert:(DeskCreditsSlot *)s;
- (void)drawExecPatrolForSlot:(DeskCreditsSlot *)s in:(NSRect)tile;
- (void)strokeDashPath:(NSBezierPath *)path perim:(CGFloat)perim dashFrac:(CGFloat)frac
                 width:(CGFloat)width color:(NSColor *)color alpha:(CGFloat)alpha phase:(CGFloat)phase;
- (void)drawSlotAlertChromeForSlot:(DeskCreditsSlot *)s tile:(NSRect)tile;
- (void)drawExecDynamicsForSlot:(DeskCreditsSlot *)s in:(NSRect)tile;
- (void)drawExecSepFlowInRect:(NSRect)sepRect;
- (void)blitBitmapRep:(NSBitmapImageRep *)rep inRect:(NSRect)bbox;
- (void)invalidateExecStaticCache;
- (BOOL)useExecStaticFrameForSlot:(DeskCreditsSlot *)s;
- (NSBitmapImageRep *)execStaticRepForSlot:(DeskCreditsSlot *)s rect:(NSRect)sr vi:(NSInteger)vi;
@end

@implementation DeskCreditsView {
    NSPoint _dragStartMouse;
    NSRect _frameAtDragStart;
    BOOL _dragging;
    BOOL _pressMoved;      // 按下后位移过阈值（锁定时不挪窗，但仍要吃掉这次点击）
    BOOL _pressPill;
    BOOL _pressOpen;      // 现表示"按在关闭按钮上"
    NSInteger _pressSlot;
    NSInteger _hoverSlot; // 当前悬停的可见槽序号，-1 = 无；只有悬停格才画 ×
    // 显隐短脉冲：每张卡的 x 从 fromX 插值到 toX，隐藏卡 alpha 1→0。
    NSTrackingArea *_track;
    BOOL _layoutAnimating;
    NSTimeInterval _layoutElapsed;
    double _layoutFrac;
    NSUInteger _layoutFromMask;
    NSUInteger _layoutToMask;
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
    NSString *_quotaCountdownText;    // 上次画出的 5H 倒计时（跳分钟才局部重绘）
    NSRect _quotaCountdownRect;       // 校验探针：5H 倒计时实际落位
    NSString *_quotaWeeklyCountdownText; // 上次画出的周倒计时（与 5H 一并比对）
    NSRect _quotaWeeklyCountdownRect;    // 校验探针：周倒计时实际落位
    CGFloat _quotaCountdownFontSize;     // 校验探针：两段值实际采用的字号
    // 顶行「下次刷新」徽标：上次算出的文本/档位（跳分钟才局部重绘）+ 校验探针。
    // 数组按 DeskCreditsPlatform 取值（0..5），与 kSlotCount 同宽。
    NSString *_refreshBadgeText[6];
    NSInteger _refreshBadgeTone[6];
    NSString *_refreshBadgeProbeText[6];
    NSRect _refreshBadgeProbeRect[6];
    NSTimeInterval _badgeNowForVerify;      // 0 = 用真实时间
    // 卡底新增区（执行状态行 / 今日 token 行）的校验探针，按可见槽序号 0..5 取。
    NSString *_execProbeText[6];
    NSString *_execProbeDetail[6];
    NSString *_execProbeRight[6];
    NSString *_tokenProbeText[6];
    NSString *_tokenProbeRight[6];
    NSRect _execProbeRect[6];
    NSRect _tokenProbeRect[6];
    // 豆包未签提醒脉冲：3 秒有限时长，仅局部重绘豆包槽，到点自动停表。
    BOOL _remindPulseActive;
    NSTimeInterval _remindPulseElapsed;
    NSInteger _remindPulseStep;
    NSRect _remindPulseRect;
    // 豆包未签「常驻呼吸」：独立档位定时器推进（16 档 / 2.5s），只刷豆包槽，不进 needsRedraw。
    BOOL _remindBreathOn;
    double _remindBreathPhase;
    NSInteger _remindBreathStep;
    NSRect _remindBreathRect;
    // 呼吸帧缓存（仅实窗路径）：同相位档把本轮脏区烘成位图，后续周期直接 blit。
    // 豆包未签常驻呼吸 6.4Hz / 到期呼吸 4~6.4Hz 每档都要重画整槽文字，
    // 烘一次 16 档（16×槽面积）远比每档重排 CoreText 省电。
    NSMutableDictionary<NSNumber *, NSBitmapImageRep *> *_breathFrames;
    NSString *_breathFrameKey;
    NSRect _breathFrameBox;
    CGFloat _breathFrameScale;
    NSUInteger _breathFrameBytes;
    BOOL _renderingBreathFrame;
    BOOL _breathCacheSkipOnce;
    // 徽标最后 1 分钟的秒级表：只在真有徽标进入 0~60 秒时存在，离开就停表。
    NSTimer *_badgeSecondTimer;
    // 执行中动效（方案 B v2）：统一时钟只在有可见槽 executing 时推进；相位量化到 20fps。
    NSTimeInterval _execTime;
    NSInteger _execStep;
    BOOL _execDirty;
    NSTimeInterval _execElapsedAnchor;   // execMap 更新时的 _execTime（秒表漂移基准）
    BOOL _lastDirtyWasExpiry;            // needsDisplayNow 消费的这一帧是否含到期类脏源
    BOOL _execPatrolDrawn[6];            // 探针：本帧实际画了巡光
    double _execPatrolPhase[6];          // 探针：本帧巡光相位（没画为 -1）
    // 执行中静态底图缓存：每槽一张（内容 + 底板，去掉动态层）。每帧 blit 底图再叠画
    // 巡光/指示器/秒表/告警呼吸层，避免 20fps 反复 CoreText 排版整卡文字（实测 4 卡 39% CPU）。
    NSMutableDictionary<NSNumber *, NSBitmapImageRep *> *_execStaticReps;
    NSMutableDictionary<NSNumber *, NSString *> *_execStaticKeys;
    NSRect _execStaticBox[6];
    CGFloat _execStaticScale;
    BOOL _execCaptureStatic;             // 捕获静态底图：跳过动态层
    // 本拍真正被标脏的块（逐块下发，不靠 AppKit 合并后的外接框）：多卡执行时只重绘命中槽。
    NSMutableArray<NSValue *> *_pendingDirtyRects;
    BOOL _pendingWholeDirty;
}

+ (NSSize)size { return NSMakeSize(kCreditsViewWidth, kCreditsViewHeight); }

- (instancetype)initWithFrame:(NSRect)frameRect {
    if ((self = [super initWithFrame:frameRect])) {
        _pressSlot = -1;
        _pressOpen = NO;
        _hoverSlot = -1;
        _layoutFromMask = 0;
        _layoutToMask = 0;
        _layoutFrac = 1.0;
        _expiryIntroFrac = 1.0;   // 离屏预览没有帧表，默认就是入场完成态
        _expiryIntroPlatform = kExpiryNoPlatform;
        _expiryPlatform = kExpiryNoPlatform;
        _quotaCountdownText = @"";
        _quotaCountdownRect = NSZeroRect;
        _quotaWeeklyCountdownText = @"";
        _quotaWeeklyCountdownRect = NSZeroRect;
        _execStep = -1;
        _execTime = 0;
        for (NSInteger i = 0; i < 6; i++) { _execPatrolDrawn[i] = NO; _execPatrolPhase[i] = -1.0; }
    }
    return self;
}

- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstMouse:(NSEvent *)event { (void)event; return YES; }
- (BOOL)isDragging { return _dragging; }

// 跟踪逐块脏矩形：主程序按槽分别 setNeedsDisplayInRect:，AppKit 真正回调时只给合并外接框，
// 靠它才能在多卡执行时跳过夹在中间的未执行槽（否则每帧把整排卡都重排一遍）。
- (void)setNeedsDisplayInRect:(NSRect)invalidRect {
    [super setNeedsDisplayInRect:invalidRect];
    if (_execCaptureStatic) return;
    if (!_pendingDirtyRects) _pendingDirtyRects = [NSMutableArray array];
    [_pendingDirtyRects addObject:[NSValue valueWithRect:invalidRect]];
}

// 桌面层窗口也可以收 hover：ActiveAlways，不带 EnabledDuringMouseDrag（拖动时不弹按钮）。
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_track) [self removeTrackingArea:_track];
    _track = [[NSTrackingArea alloc] initWithRect:self.bounds
                                          options:(NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited
                                                   | NSTrackingActiveAlways)
                                            owner:self userInfo:nil];
    [self addTrackingArea:_track];
}

- (void)applyHoverSlot:(NSInteger)index {
    if (_hoverSlot == index) return;
    NSInteger old = _hoverSlot;
    _hoverSlot = index;
    // 悬停态是槽内容的一部分：呼吸缓存跟着作废，这一帧直绘出新悬停态
    [self invalidateBreathFrameCache];
    _breathCacheSkipOnce = YES;
    // 只刷旧/新两格，别把整块拖成 60fps。
    if (old >= 0 && old < [self visibleSlotCount])
        [self setNeedsDisplayInRect:NSInsetRect([self slotRectForVerify:old], -kSlotClipSlop, -kSlotClipSlop)];
    if (index >= 0 && index < [self visibleSlotCount])
        [self setNeedsDisplayInRect:NSInsetRect([self slotRectForVerify:index], -kSlotClipSlop, -kSlotClipSlop)];
}

- (void)mouseMoved:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    [self applyHoverSlot:[self slotIndexAtPoint:p]];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    [self applyHoverSlot:-1];
}

#pragma mark - 单卡隐藏：展示层过滤，数据层不动

static BOOL PlatformVisibleWithMask(NSUInteger mask, DeskCreditsPlatform p) {
    return (mask & (1u << (NSUInteger)p)) == 0;
}

// 给定掩码下，平台 p 在可见序列里的序号；-1 表示被隐藏。
static NSInteger VisibleIndexWithMask(NSArray<DeskCreditsSlot *> *slots,
                                      NSUInteger mask, DeskCreditsPlatform p) {
    NSInteger n = 0;
    for (DeskCreditsSlot *s in slots) {
        if (!PlatformVisibleWithMask(mask, s.platform)) continue;
        if (s.platform == p) return n;
        n++;
    }
    return -1;
}

static NSInteger VisibleCountWithMask(NSArray<DeskCreditsSlot *> *slots, NSUInteger mask) {
    NSInteger n = 0;
    for (DeskCreditsSlot *s in slots) if (PlatformVisibleWithMask(mask, s.platform)) n++;
    return n;
}

+ (CGFloat)boardWidthForVisibleCount:(NSInteger)count {
    if (count <= 0) return 2 * kPadX;
    return 2 * kPadX + count * kTileWidth + (count - 1) * kTileGap;
}

- (CGFloat)currentBoardWidth {
    NSInteger count = [self visibleSlotCount];
    CGFloat target = [DeskCreditsView boardWidthForVisibleCount:count];
    if (!_layoutAnimating) return target;
    CGFloat from = [DeskCreditsView boardWidthForVisibleCount:
        VisibleCountWithMask(self.center.slots, _layoutFromMask)];
    return from + (target - from) * _layoutFrac;
}

- (BOOL)layoutAnimationActive { return _layoutAnimating; }

// 数据 / 版式 / 显隐 / 悬停这类变化走整块标脏：先作废呼吸帧缓存，这一帧直绘。
- (void)setNeedsDisplay:(BOOL)flag {
    if (flag) {
        [self invalidateBreathFrameCache];
        _breathCacheSkipOnce = YES;
        if (!_execCaptureStatic) _pendingWholeDirty = YES;
    }
    [super setNeedsDisplay:flag];
}

- (void)setHoverSlotForVerify:(NSInteger)index { [self applyHoverSlot:index]; }

- (void)setHiddenPlatformMaskNoAnimation:(NSUInteger)mask {
    mask &= kAllPlatformsMask;
    if (mask == kAllPlatformsMask) mask = 0;
    _hiddenPlatformMask = mask;
    _layoutFromMask = mask;
    _layoutToMask = mask;
    _layoutAnimating = NO;
    _layoutFrac = 1.0;
    _hoverSlot = -1;
    [self recomputeExpiryForVisibilityChange];
    [self.window invalidateCursorRectsForView:self];
    [self setNeedsDisplay:YES];
}

- (void)setHiddenPlatformMask:(NSUInteger)mask {
    mask &= kAllPlatformsMask;          // 五个平台枚举值 0..4
    if (mask == kAllPlatformsMask) mask = 0;  // 至少留一张可见卡，否则卡面没有自救入口
    if (_hiddenPlatformMask == mask) return;
    _layoutFromMask = _hiddenPlatformMask;
    _layoutToMask = mask;
    _hiddenPlatformMask = mask;
    // 120ms 短脉冲：左移补位 + 隐藏卡淡出；只挂表 0.12s，结束即停。
    _layoutAnimating = YES;
    _layoutElapsed = 0;
    _layoutFrac = 0;
    _hoverSlot = -1;
    [self recomputeExpiryForVisibilityChange];
    [self.window invalidateCursorRectsForView:self];
    if (self.onAnimationNeeded) self.onAnimationNeeded();
    [self setNeedsDisplay:YES];
}

- (BOOL)platformIsVisible:(DeskCreditsPlatform)p {
    return PlatformVisibleWithMask(_hiddenPlatformMask, p);
}

- (NSInteger)visibleSlotCount {
    NSInteger n = 0;
    for (DeskCreditsSlot *s in self.center.slots) {
        if ([self platformIsVisible:s.platform]) n++;
    }
    return n;
}

- (DeskCreditsSlot *)slotAtVisibleIndex:(NSInteger)index {
    if (index < 0) return nil;
    NSInteger n = 0;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform]) continue;
        if (n == index) return s;
        n++;
    }
    return nil;
}

- (NSInteger)visibleIndexOfPlatform:(DeskCreditsPlatform)p {
    NSInteger n = 0;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform]) continue;
        if (s.platform == p) return n;
        n++;
    }
    return -1;
}

// 菜单切换可见性时重算动画状态：隐藏唯一到期卡要立刻停表；
// 显示回来直接是完成态，不重播入场动画（瞬时切换）。
- (void)recomputeExpiryForVisibilityChange {
    BOOL active = NO;
    NSInteger urgency = 0;
    NSRect unionRect = NSZeroRect;
    BOOL hasRect = NO;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform] || !DeskCreditsSlotHasExpiring(s)) continue;
        active = YES;
        urgency = MAX(urgency, DeskCreditsExpiryUrgency(s, now));
        NSInteger vi = [self visibleIndexOfPlatform:s.platform];
        if (vi < 0) continue;
        NSRect sr = [self slotRectForVerify:vi];
        unionRect = hasRect ? NSUnionRect(unionRect, sr) : sr;
        hasRect = YES;
    }
    _expiryActive = active;
    _expiryUrgency = urgency;
    _expiryRedrawRect = hasRect ? NSInsetRect(unionRect, -2.0, -2.0) : self.bounds;
    _expiryIntroPending = NO;
    _expiryIntroFrac = 1.0;
    _expiryStep = 0;
    _expiryPhase = 0;
}

- (void)updateCenter:(DeskCreditsCenterSnapshot *)c {
    // 直接取上一帧的动画状态：它已经按 hiddenPlatformMask 过滤过，
    // 不用再从旧快照重算一遍（重算会把隐藏槽又算进来）。
    BOOL wasActive = _expiryActive;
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
    for (DeskCreditsSlot *s in c.slots) {
        if (![self platformIsVisible:s.platform] || !DeskCreditsSlotHasExpiring(s)) continue;
        if (!nowActive) {
            nowActive = YES;
            nowPlatform = (NSInteger)s.platform;   // 入场动画跟随第一个出现的槽
        }
        NSInteger u = DeskCreditsExpiryUrgency(s, now);
        if (u > nowUrgency) nowUrgency = u;
        NSInteger vi = [self visibleIndexOfPlatform:s.platform];
        if (vi < 0) continue;
        NSRect sr = [self slotRectForVerify:vi];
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

#pragma mark - 执行中动效（方案 B v2）

// execMap 每次变化：执行态一开一停都要把对应槽整格标脏（main 底带 52pt 的刷新区不覆盖卡框巡光），
// 并在首个执行态出现时唤醒共享帧表。
- (void)setExecMap:(NSDictionary<NSNumber *, DeskExecStatus *> *)map {
    NSDictionary *oldMap = _execMap;
    _execMap = [map copy];
    _execElapsedAnchor = _execTime;
    BOOL oldActive = NO, newActive = NO;
    for (NSInteger p = 0; p < 6; p++) {
        DeskExecStatus *o = oldMap[@(p)];
        DeskExecStatus *n = _execMap[@(p)];
        if (ExecStatusIsLive(o)) oldActive = YES;
        if (ExecStatusIsLive(n)) newActive = YES;
    }
    for (NSInteger p = 0; p < 6; p++) {
        DeskExecStatus *o = oldMap[@(p)];
        DeskExecStatus *n = _execMap[@(p)];
        if (!ExecStatusIsLive(o) && !ExecStatusIsLive(n)) continue;
        NSInteger vi = [self visibleIndexOfPlatform:(DeskCreditsPlatform)p];
        if (vi < 0) continue;
        [self setNeedsDisplayInRect:NSInsetRect([self slotRectForVerify:vi],
                                                -kExecPatrolSlop, -kExecPatrolSlop)];
    }
    if (newActive && !oldActive) {
        _execStep = -1;   // 下一拍必然推进一档
        if (self.onAnimationNeeded) self.onAnimationNeeded();
    }
    // 执行态全部结束后释放静态底图缓存（几百 KB/槽），不常驻内存。
    if (oldActive && !newActive) [self invalidateExecStaticCache];
}

- (BOOL)execAnimationActive {
    if (_layoutAnimating) return NO;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform]) continue;
        DeskExecStatus *e = self.execMap[@(s.platform)];
        if (ExecStatusIsLive(e)) return YES;
    }
    return NO;
}

- (NSArray<NSValue *> *)execRedrawRects {
    NSMutableArray<NSValue *> *out = [NSMutableArray array];
    if (_layoutAnimating) return out;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform]) continue;
        DeskExecStatus *e = self.execMap[@(s.platform)];
        if (!ExecStatusIsLive(e)) continue;
        NSInteger vi = [self visibleIndexOfPlatform:s.platform];
        if (vi < 0) continue;
        [out addObject:[NSValue valueWithRect:
            NSInsetRect([self slotRectForVerify:vi], -kExecPatrolSlop, -kExecPatrolSlop)]];
    }
    return out;
}

- (BOOL)wantsExpiryRedraw { return _lastDirtyWasExpiry; }

// 同槽是否正被琥珀告警呼吸占用（到期 / 豆包未签）：占用的槽巡光改用执行区发丝线流光。
- (BOOL)slotShowsAmberAlert:(DeskCreditsSlot *)s {
    if (!s) return NO;
    if (DeskCreditsSlotHasExpiring(s) && _expiryUrgency > 0) return YES;
    if (s.platform == DeskCreditsPlatformDoubao) {
        if (_remindPulseActive) return YES;
        if (_remindBreathOn && s.kind == DeskCreditsSlotKindPending) return YES;
    }
    return NO;
}

// 一笔 dash 描边：pattern = [dashFrac, 1-dashFrac] × 周长；phase 是沿路径的偏移（pt）。
- (void)strokeDashPath:(NSBezierPath *)path perim:(CGFloat)perim dashFrac:(CGFloat)frac
                 width:(CGFloat)width color:(NSColor *)color alpha:(CGFloat)alpha phase:(CGFloat)phase {
    if (alpha <= 0.002 || perim <= 1.0) return;
    CGFloat pattern[2] = { perim * frac, perim * (1.0 - frac) };
    if (pattern[0] < 0.0) pattern[0] = 0.0;
    path.lineWidth = width;
    path.lineCapStyle = NSLineCapStyleRound;
    [path setLineDash:pattern count:2 phase:phase];
    [[color colorWithAlphaComponent:MIN(1.0, alpha)] setStroke];
    [path stroke];
}

// 卡框沿边巡光（方案 B v2）：亮头 + 三层尾迹 + 外晕/内辉，沿圆角卡框绕行。
// 只有任务级证据（Call / Session）会走到这里；同槽有琥珀告警时让位。
- (void)drawExecPatrolForSlot:(DeskCreditsSlot *)s in:(NSRect)tile {
    NSInteger vi = [self visibleIndexOfPlatform:s.platform];
    if (vi < 0 || vi >= 6) return;
    DeskExecStatus *e = self.execMap[@(s.platform)];
    if (!ExecStatusIsLive(e) || _layoutAnimating || _execCaptureStatic) return;
    if ([self slotShowsAmberAlert:s]) return;
    NSInteger tier = ExecTierForStatus(e);
    if (tier == 0) return;
    double period = ExecPatrolPeriodForTier(tier);
    double phase = ExecFrac(_execTime / period + ExecPatrolOffsetForPlatform(s.platform));

    NSRect outer = NSInsetRect(tile, 0.8, 0.8);
    const CGFloat rOuter = 8.2;
    CGFloat perim = 2.0 * (NSWidth(outer) - 2.0 * rOuter)
                  + 2.0 * (NSHeight(outer) - 2.0 * rOuter) + 2.0 * M_PI * rOuter;
    if (perim <= 1.0) return;
    NSBezierPath *outerPath = [NSBezierPath bezierPathWithRoundedRect:outer xRadius:rOuter yRadius:rOuter];
    NSRect inner = NSInsetRect(tile, 1.8, 1.8);
    const CGFloat rInner = 7.4;
    CGFloat perimInner = 2.0 * (NSWidth(inner) - 2.0 * rInner)
                       + 2.0 * (NSHeight(inner) - 2.0 * rInner) + 2.0 * M_PI * rInner;
    NSBezierPath *innerPath = [NSBezierPath bezierPathWithRoundedRect:inner xRadius:rInner yRadius:rInner];

    // 外晕 + 内辉
    [self strokeDashPath:outerPath perim:perim dashFrac:0.10 width:5.5
                   color:DeskCyan() alpha:0.10 phase:-phase * perim];
    [self strokeDashPath:innerPath perim:perimInner dashFrac:0.12 width:7.0
                   color:DeskCyan() alpha:0.10 phase:-phase * perimInner];

    // 尾迹三层（9 / 18 / 34）
    [self strokeDashPath:outerPath perim:perim dashFrac:0.34 width:1.1
                   color:DeskCyan() alpha:0.10 phase:-phase * perim];
    [self strokeDashPath:outerPath perim:perim dashFrac:0.18 width:1.3
                   color:DeskCyan() alpha:0.26 phase:-phase * perim];
    [self strokeDashPath:outerPath perim:perim dashFrac:0.09 width:1.5
                   color:DeskCyan() alpha:0.55 phase:-phase * perim];

    // 亮头 #B2EEFF + 柔光
    const CGFloat headFrac = 0.045;
    [self strokeDashPath:outerPath perim:perim dashFrac:headFrac width:5.1
                   color:DeskCyan() alpha:0.14 phase:-phase * perim];
    [self strokeDashPath:outerPath perim:perim dashFrac:headFrac width:3.5
                   color:DeskCyan() alpha:0.24 phase:-phase * perim];
    NSColor *bright = [NSColor colorWithSRGBRed:0.698 green:0.933 blue:1.0 alpha:1.0];  // #B2EEFF
    [self strokeDashPath:outerPath perim:perim dashFrac:headFrac width:1.9
                   color:bright alpha:1.0 phase:-phase * perim];

    _execPatrolDrawn[vi] = YES;
    _execPatrolPhase[vi] = phase;
}

// 执行中槽每帧叠加的动态层：告警呼吸 + 顶灯 → 执行行（发丝线流光 / 指示器 / 秒表）→ 卡框巡光。
// 底图（文字/底板）来自 execStaticRepForSlot:，这里只画会动的小元素。
- (void)drawExecDynamicsForSlot:(DeskCreditsSlot *)s in:(NSRect)tile {
    [self drawSlotAlertChromeForSlot:s tile:tile];
    DeskExecStatus *e = self.execMap[@(s.platform)];
    if (!e || e.evidence == DeskExecEvidenceNone) return;
    BOOL live = ExecStatusIsLive(e);
    CGFloat x = NSMinX(tile) + kTilePadX;
    CGFloat right = NSMaxX(tile) - kTilePadX;
    CGFloat base = NSMinY(tile);
    if (live && [self slotShowsAmberAlert:s]) {
        [self drawExecSepFlowInRect:NSMakeRect(x, base + kExecSepTop, right - x, 1.0)];
    }
    CGFloat ey = base + kExecRowTop;
    CGFloat indY = ey + (kExecRowHeight - 12.0) / 2.0;
    if (e.evidence == DeskExecEvidenceSession && e.contextRatio >= 0) {
        [self drawExecContextRing:e.contextRatio at:NSMakePoint(x, indY) executing:live];
    } else {
        [self drawExecIndicator:e at:NSMakePoint(x, indY)];
    }
    if (live && e.evidence == DeskExecEvidenceCall && e.elapsed >= 0) {
        NSString *rt = [DeskExecSampler formatElapsed:
            e.elapsed + MAX(0.0, _execTime - _execElapsedAnchor)];
        NSFont *rightFont = Mono(9.0, NSFontWeightMedium);
        NSDictionary *ra = CreditsAttrs(rightFont, [DeskPaper() colorWithAlphaComponent:0.90], NO);
        CGFloat rw = [rt sizeWithAttributes:ra].width;
        CGFloat rightH = rightFont.ascender - rightFont.descender;
        CGFloat ry = ey + MAX(0.0, (kExecRowHeight - rightH) / 2.0);
        [rt drawAtPoint:NSMakePoint(right - rw, ry) withAttributes:ra];
    }
    [self drawExecPatrolForSlot:s in:tile];
}

- (void)drawExecSepFlowInRect:(NSRect)sepRect {
    // 流光：宽 55% 的亮段从 -70% 扫到 170%，2s 一轮。
    double p = ExecFrac(_execTime / kExecSepFlowPeriod);
    CGFloat w = NSWidth(sepRect);
    CGFloat segW = w * 0.55;
    NSRect segRect = NSMakeRect(NSMinX(sepRect) + (-0.7 + 2.4 * p) * w,
                                NSMinY(sepRect), segW, NSHeight(sepRect));
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRect:NSInsetRect(sepRect, 0.0, -0.6)] addClip];
    NSGradient *flow = [[NSGradient alloc] initWithColorsAndLocations:
        [DeskCyan() colorWithAlphaComponent:0.0], 0.0,
        [DeskCyan() colorWithAlphaComponent:0.65], 0.45,
        [NSColor colorWithSRGBRed:0.698 green:0.933 blue:1.0 alpha:1.0], 0.55,
        [DeskCyan() colorWithAlphaComponent:0.0], 1.0, nil];
    [flow drawInRect:segRect angle:0.0];
    [NSGraphicsContext restoreGraphicsState];
}

// 每分钟一次的心跳：重算悬停提示；倒计时跳分钟时只重绘 MiniMax 槽；刷新徽标跳分钟时重绘该卡顶行。
// 不联网、不重拉数据、不接 60fps 帧表——各卡 10–25 分钟才刷一次会让提示差出一截。
- (void)refreshTooltip {
    [self setToolTip:[self tooltipText]];
    [self refreshBadges];
    DeskCreditsSlot *s = nil;
    for (DeskCreditsSlot *candidate in self.center.slots) {
        if (candidate.platform == DeskCreditsPlatformMiniMax) { s = candidate; break; }
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSString *next5 = CreditsQuotaCountdownText(s, now);
    NSString *nextW = CreditsQuotaWeeklyCountdownText(s, now);
    // 两段任一跳分钟才重绘；都不变就零操作。跳变仅局部重绘 MiniMax 槽，不挂常开帧表。
    if ([next5 isEqualToString:_quotaCountdownText] &&
        [nextW isEqualToString:_quotaWeeklyCountdownText]) return;
    _quotaCountdownText = [next5 copy];
    _quotaWeeklyCountdownText = [nextW copy];
    NSInteger vi = [self visibleIndexOfPlatform:DeskCreditsPlatformMiniMax];
    if (vi >= 0) {
        [self invalidateBreathFrameCache];
        _breathCacheSkipOnce = YES;
        [self setNeedsDisplayInRect:NSInsetRect([self slotRectForVerify:vi], -kSlotClipSlop, -kSlotClipSlop)];
    }
}

// 豆包未签提醒：命中档位时由 main 调用。只锁定豆包槽矩形，3 秒后自动停；
// 隐藏 / 无该槽时是空操作。复用共享帧表但不新增定时器。
- (void)triggerDoubaoRemindPulse {
    [self invalidateBreathFrameCache];
    NSInteger vi = [self visibleIndexOfPlatform:DeskCreditsPlatformDoubao];
    if (vi < 0) return;   // 豆包卡隐藏时不提醒（不打扰、不叫帧表）
    NSRect sr = [self slotRectForVerify:vi];
    // 琥珀描边外扩很小（≤1pt），沿用 kSlotClipSlop 容差即可不漏边、不碰邻格。
    _remindPulseRect = NSInsetRect(sr, -kSlotClipSlop, -kSlotClipSlop);
    _remindPulseActive = YES;
    _remindPulseElapsed = 0;
    _remindPulseStep = -1;
    _expiryDirty = YES;   // 借现有 needsDisplayNow 出口刷第一帧
    if (self.onAnimationNeeded) self.onAnimationNeeded();
}

// 常驻呼吸的当前绘制相位：同屏有到期告警在呼吸时实时取 _expiryPhase
// （不是心跳采样的旧快照），保证与 Trae 等到期卡同帧同相位；否则用自己的相位。
- (double)currentDoubaoBreathPhase {
    if (_expiryActive && _expiryUrgency > 0) return _expiryPhase;
    return _remindBreathPhase;
}

// 常驻呼吸心跳：由 main 的独立定时器调用（不是 60fps 帧表）。
// 未签（Pending）时按真实 dt 推进相位（未签期间定时器步长为 kCreditsDoubaoBreathStepInterval，
// 与到期紧急档同节奏 16 档 / 2.5s）；只在相位跳档时局部重绘豆包槽；
// 已签 / 隐藏 / 未登录时把光收干净。绝不置 needsRedraw —— 60fps 帧表保持停表，这是能耗红线。
// 同屏有到期告警呼吸时，绘制直接实时跟随 _expiryPhase，由到期帧表统一驱动两格重绘；
// 这里只同步相位供到期结束后续接，不再单独标脏。
- (void)heartbeatDoubaoBreath:(NSTimeInterval)dt {
    NSInteger vi = [self visibleIndexOfPlatform:DeskCreditsPlatformDoubao];
    DeskCreditsSlot *s = vi >= 0 ? [self slotAtVisibleIndex:vi] : nil;
    BOOL want = (s != nil && s.kind == DeskCreditsSlotKindPending);
    if (!want) { [self stopDoubaoBreath]; return; }
    NSRect r = NSInsetRect([self slotRectForVerify:vi], -kSlotClipSlop, -kSlotClipSlop);
    _remindBreathRect = r;
    BOOL justOn = !_remindBreathOn;
    if (justOn) {
        _remindBreathOn = YES;
        _remindBreathPhase = 0;
        _remindBreathStep = -1;   // 保证第一拍必然重绘
        [self invalidateBreathFrameCache];
        _breathCacheSkipOnce = YES;
    }
    if (_expiryActive && _expiryUrgency > 0) {
        _remindBreathPhase = _expiryPhase;
        _remindBreathStep = (NSInteger)(_remindBreathPhase * kGlowSteps);
        if (justOn) [self setNeedsDisplayInRect:r];
        return;
    }
    // 点亮第一拍停在相位 0（最暗），之后的拍按真实 dt 推进，避免一起步就跳到亮档。
    if (!justOn) {
        if (!(dt > 0)) dt = kCreditsDoubaoBreathStepInterval;
        _remindBreathPhase += dt / kGlowPeriodUrgent;
        if (_remindBreathPhase >= 1.0) _remindBreathPhase -= floor(_remindBreathPhase);
    }
    NSInteger step = (NSInteger)(_remindBreathPhase * kGlowSteps);
    if (step != _remindBreathStep) {
        _remindBreathStep = step;
        [self setNeedsDisplayInRect:r];
    }
}

// 收光：未签条件不再成立 / 提醒开关关掉 / 槽隐藏时调用。补一帧把呼吸描边擦干净。
- (void)stopDoubaoBreath {
    if (!_remindBreathOn) return;
    NSRect r = _remindBreathRect;
    _remindBreathOn = NO;
    [self invalidateBreathFrameCache];
    _breathCacheSkipOnce = YES;
    _remindBreathPhase = 0;
    _remindBreathStep = 0;
    _remindBreathRect = NSZeroRect;
    if (!NSIsEmptyRect(r)) [self setNeedsDisplayInRect:r];
}

- (void)tick:(NSTimeInterval)dt {
    if (!(dt > 0) || dt > 1.0) dt = 1.0 / 60.0;
    // 执行中动效：统一时钟推进，相位量化到 20fps（不跟高帧率短过渡抢帧率、不额外挂表）。
    if ([self execAnimationActive]) {
        _execTime += dt;
        NSInteger step = (NSInteger)floor(_execTime * kExecTickHz);
        if (step != _execStep) {
            _execStep = step;
            _execDirty = YES;
        }
    }
    // 显隐短脉冲：120ms 内推进，结束这一帧就是完成态；不挂常开表。
    if (_layoutAnimating) {
        _layoutElapsed += dt;
        double t = MIN(1.0, _layoutElapsed / kLayoutAnimDuration);
        _layoutFrac = 1.0 - pow(1.0 - t, 3.0);   // easeOutCubic，不生硬
        if (t >= 1.0) {
            _layoutAnimating = NO;
            _layoutFrac = 1.0;
            _layoutFromMask = _layoutToMask;
        }
        _expiryDirty = YES;   // 板宽/卡位在动，整块刷一帧（只这 120ms）
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _expiryUrgency = 0;
    for (DeskCreditsSlot *s in self.center.slots) {
        if (![self platformIsVisible:s.platform] || !DeskCreditsSlotHasExpiring(s)) continue;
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
        // 外观已统一，urgency 只影响节奏：24h 内 2.5s 一圈，其余 4s。
        NSTimeInterval period = _expiryUrgency >= 2
            ? kGlowPeriodUrgent : kGlowPeriodCalm;
        _expiryPhase += dt / period;
        if (_expiryPhase >= 1.0) _expiryPhase -= floor(_expiryPhase);
        NSInteger step = (NSInteger)(_expiryPhase * kGlowSteps);
        if (step != _expiryStep) { _expiryStep = step; _expiryDirty = YES; }
    } else if (_expiryStep != 0) {
        _expiryStep = 0;
        _expiryPhase = 0;
        _expiryDirty = YES;   // 告警解除：把光收干净
    }
    // 豆包未签提醒：3 秒有限脉冲。相位按 kRemindPulseSteps 跳变，
    // 只在跳档那一帧标脏；计时到点 active=NO，帧表下一拍自然停。绝不恒真。
    if (_remindPulseActive) {
        _remindPulseElapsed += dt;
        NSInteger step = (NSInteger)(_remindPulseElapsed / kRemindPulseDuration * kRemindPulseSteps);
        if (step > kRemindPulseSteps) step = kRemindPulseSteps;
        if (step != _remindPulseStep) { _remindPulseStep = step; _expiryDirty = YES; }
        if (_remindPulseElapsed >= kRemindPulseDuration) {
            _remindPulseActive = NO;
            _remindPulseElapsed = 0;
            _remindPulseStep = -1;
            _remindPulseRect = NSZeroRect;
            _expiryDirty = YES;   // 收尾一帧：把呼吸描边擦干净
        }
    }
}

- (BOOL)needsRedraw {
    return _layoutAnimating || (_expiryActive && _expiryUrgency > 0) ||
           _expiryIntroFrac < 1.0 || _remindPulseActive || [self execAnimationActive];
}

// 只有入场 / 显隐短脉冲需要 60fps 平滑过渡；到期呼吸 16 档 / 2.5~4s（≤6.4fps）、
// 豆包 3 秒 18 档脉冲（6fps）用 20fps 帧表就够。
- (BOOL)needsHighFrameRate {
    return _layoutAnimating || _expiryIntroFrac < 1.0;
}

- (BOOL)needsDisplayNow {
    BOOL dirty = _expiryDirty || _execDirty;
    _lastDirtyWasExpiry = _expiryDirty;
    _expiryDirty = NO;
    _execDirty = NO;
    return dirty;
}

- (NSRect)expiryRedrawRect {
    // 提醒脉冲与到期掠光可能同时命中不同槽：取两者并集，别漏画任一格。
    NSRect base = NSIsEmptyRect(_expiryRedrawRect) ? self.bounds : _expiryRedrawRect;
    if (!NSIsEmptyRect(_remindPulseRect)) {
        base = NSIsEmptyRect(base) ? _remindPulseRect : NSUnionRect(base, _remindPulseRect);
    }
    // 常驻呼吸跟随到期相位时，豆包槽必须跟着到期重绘区一起刷，
    // 否则相位对上了、画面却各画各的，同屏还是一张亮一张暗。
    if (_remindBreathOn && !NSIsEmptyRect(_remindBreathRect)) {
        base = NSIsEmptyRect(base) ? _remindBreathRect : NSUnionRect(base, _remindBreathRect);
    }
    return base;
}

- (BOOL)doubaoRemindPulseActiveForVerify { return _remindPulseActive; }
- (double)doubaoRemindPhaseForVerify {
    if (!_remindPulseActive) return -1.0;
    return MAX(0.0, MIN(1.0, _remindPulseElapsed / kRemindPulseDuration));
}
// 常驻呼吸探针：是否点亮 / 当前相位（未点亮返回 -1）。
- (BOOL)doubaoBreathOnForVerify { return _remindBreathOn; }
- (double)doubaoBreathPhaseForVerify { return _remindBreathOn ? [self currentDoubaoBreathPhase] : -1.0; }
// 只给校验用：把常驻呼吸相位钉到指定值（离屏渲染看不到心跳）。
- (void)setDoubaoBreathPhaseForVerify:(double)phase {
    _remindBreathOn = YES;
    _remindBreathPhase = MAX(0.0, MIN(0.999999, phase));
    _remindBreathStep = (NSInteger)(_remindBreathPhase * kGlowSteps);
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
    NSInteger n = [self visibleSlotCount];
    for (NSInteger i = 0; i < n; i++) {
        DeskCreditsSlot *s = [self slotAtVisibleIndex:i];
        [self addCursorRect:[self openRectForVerify:i] cursor:[NSCursor pointingHandCursor]];
        if (PillActionable(s)) {
            [self addCursorRect:[self pillRectForVerify:i] cursor:[NSCursor pointingHandCursor]];
        }
    }
}

- (NSRect)slotRectForVerify:(NSInteger)index {
    // 卡片定宽不变（160.8pt），隐藏后剩余卡左移补位；板宽由 main 按可见数收缩。
    NSInteger n = [self visibleSlotCount];
    if (n <= 0 || index < 0 || index >= n) return NSZeroRect;
    CGFloat h = NSHeight(self.bounds) - kPadTop - kPadBottom;
    return NSMakeRect(kPadX + index * (kTileWidth + kTileGap), kPadTop, kTileWidth, h);
}

// 绘制用：按短脉冲插值给出某一平台的实际卡位与透明度。
// - 一直可见：从旧序号位左移到新序号位，alpha=1
// - 被隐藏：留在原位淡出（不边缩边飘）
// - 新显示：在新位淡入
- (NSRect)animatedRectForPlatform:(DeskCreditsPlatform)p alpha:(CGFloat *)alpha {
    *alpha = 1.0;
    CGFloat h = NSHeight(self.bounds) - kPadTop - kPadBottom;
    NSArray<DeskCreditsSlot *> *slots = self.center.slots;
    BOOL fromVis = PlatformVisibleWithMask(_layoutFromMask, p);
    BOOL toVis   = PlatformVisibleWithMask(_hiddenPlatformMask, p);
    if (!_layoutAnimating || (!fromVis && !toVis)) {
        NSInteger ti = VisibleIndexWithMask(slots, _hiddenPlatformMask, p);
        if (ti < 0) return NSZeroRect;
        return NSMakeRect(kPadX + ti * (kTileWidth + kTileGap), kPadTop, kTileWidth, h);
    }
    NSInteger fi = VisibleIndexWithMask(slots, _layoutFromMask, p);
    NSInteger ti = VisibleIndexWithMask(slots, _hiddenPlatformMask, p);
    if (fromVis && toVis) {
        CGFloat fx = kPadX + fi * (kTileWidth + kTileGap);
        CGFloat tx = kPadX + ti * (kTileWidth + kTileGap);
        return NSMakeRect(fx + (tx - fx) * _layoutFrac, kPadTop, kTileWidth, h);
    }
    if (fromVis && !toVis) {   // 淡出：原位不动
        *alpha = 1.0 - _layoutFrac;
        return NSMakeRect(kPadX + fi * (kTileWidth + kTileGap), kPadTop, kTileWidth, h);
    }
    *alpha = _layoutFrac;      // 淡入：目标位
    return NSMakeRect(kPadX + ti * (kTileWidth + kTileGap), kPadTop, kTileWidth, h);
}

- (NSRect)openRectForVerify:(NSInteger)index {
    if (index < 0 || index >= [self visibleSlotCount]) return NSZeroRect;
    NSRect tile = [self slotRectForVerify:index];
    CGFloat right = NSMaxX(tile) - kTilePadX;
    return NSMakeRect(right - kOpenButtonWidth, NSMinY(tile) + kTilePadTop,
                      kOpenButtonWidth, kOpenButtonHeight);
}

- (NSString *)openTextForVerify { return kOpenButtonIconMark; }

- (NSRect)pillRectForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s) return NSZeroRect;
    CGFloat w = CreditsPillWidth(s);
    NSRect tile = [self slotRectForVerify:index];
    CGFloat right = NSMaxX(tile) - kTilePadX;
    CGFloat y = NSMinY(tile) + kTilePadTop + kStatusRowTop;
    return NSMakeRect(right - w, y, w, 13.0);
}

- (NSString *)pillTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? SlotPillText(s) : @"";
}
- (NSString *)pillToneForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s) return @"";
    switch (SlotPillTone(s)) {
        case DeskCreditsPillToneAmber: return @"amber";
        case DeskCreditsPillToneCyan: return @"cyan";
        case DeskCreditsPillToneRed: return @"red";
        default: return @"muted";
    }
}

- (NSInteger)slotIndexAtPoint:(NSPoint)p {
    NSInteger n = [self visibleSlotCount];
    for (NSInteger i = 0; i < n; i++) {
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
        NSString *refreshLine = CreditsRefreshLine(s, now);
        if (refreshLine.length) [t appendFormat:@"\n%@", refreshLine];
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
            // 副行只有分钟级 5H 倒计时；总额、精确重置时刻、周剩余时长仍只在这里给。
            if (m.hasQuota) {
                if (m.quotaIntervalUnlimited) {
                    [t appendString:@"\n5 小时限额 · 不限量"];
                } else if (m.quotaIntervalUsedPercent >= 0) {
                    [t appendFormat:@"\n%@",
                     CreditsQuotaTooltipLine(@"5 小时限额", m.quotaIntervalUsedPercent,
                                             m.quotaIntervalTotalPercent,
                                             m.quotaIntervalEndAt, now)];
                }
                if (m.quotaWeeklyUnlimited) {
                    [t appendString:@"\n周限额 · 不限量"];
                } else if (m.quotaWeeklyUsedPercent >= 0) {
                    [t appendFormat:@"\n%@",
                     CreditsQuotaTooltipLine(@"周限额", m.quotaWeeklyUsedPercent,
                                             m.quotaWeeklyTotalPercent,
                                             m.quotaWeeklyEndAt, now)];
                }
            }
            // 与 Trae / WorkBuddy 同一段口径：主卡只写「72h N」，逐笔放悬停详情。
            if (s.expiring3dAmount > 0) {
                [t appendFormat:@"\n72h 内到期 %@ 积分",
                 DeskCreditsFormatPoints(s.expiring3dAmount)];
                if (s.expiring3dDetail.length) [t appendFormat:@"\n%@", s.expiring3dDetail];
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
            if (s.expiring3dAmount > 0) {
                [t appendFormat:@"\n72h 内到期 %@ 积分",
                 DeskCreditsFormatPoints(s.expiring3dAmount)];
                if (s.expiring3dDetail.length) [t appendFormat:@"\n%@", s.expiring3dDetail];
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
        if (s.platform == DeskCreditsPlatformDoubao && c.doubao && c.doubao.hasSession) {
            DeskDoubaoSnapshot *d = c.doubao;
            [t appendFormat:@"\n剩余额度 %@", DeskDoubaoFormatQuota(d.balance)];
            if (d.quotaIntervalUsedPercent >= 0) {
                [t appendFormat:@"\n5H 已用 %.0f%%", d.quotaIntervalUsedPercent];
            }
            if (d.quotaWeeklyUsedPercent >= 0) {
                [t appendFormat:@"\n7D 已用 %.0f%%", d.quotaWeeklyUsedPercent];
            }
            if (d.streakCount >= 0) [t appendFormat:@"\n连签 %ld 天", (long)d.streakCount];
            [t appendFormat:@"\n上次同步 %@", DeskCreditsSyncText(d.lastSyncAt, now)];
        }
        if (s.kind == DeskCreditsSlotKindNeedsAuth) {
            [t appendString:s.platform == DeskCreditsPlatformTrae
                ? @"\n点一下这一格打开 Trae" : @"\n点一下这一格发起授权"];
        }
        [t appendFormat:@"\n悬停卡片后点右上角 × 隐藏 %@", s.name];
        if (s.platform == DeskCreditsPlatformLongCat) {
            [t appendString:@"\n点状态行右侧「刷新」更新 Token 余量"];
        } else if (s.platform == DeskCreditsPlatformDoubao) {
            [t appendString:@"\n点状态行右侧「刷新」更新额度（只读，不签到）"];
        } else if (s.kind != DeskCreditsSlotKindUnconnected && s.kind != DeskCreditsSlotKindWorking) {
            [t appendString:@"\n点状态行右侧「签到」可手动补签"];
        }
        if (s.hint.length) [t appendFormat:@"\n%@", s.hint];
    }
    [t appendFormat:@"\n\n%@ · 前四平台独立签到 · LongCat 只读 Token · 豆包工作只读额度", [self oldestSyncText]];
    return t;
}

#pragma mark - 校验口

// 探针只认可见槽：隐藏后 index 是「可见序号」，映射回原槽由 slotAtVisibleIndex 统一完成。
- (NSInteger)slotCountForVerify { return [self visibleSlotCount]; }
- (DeskCreditsPlatform)platformForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.platform : DeskCreditsPlatformMiniMax;
}
- (NSString *)platformNameForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.name : @"";
}
- (NSString *)planTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.planLine : @"";
}
- (NSString *)subLineTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s) return @"";
    NSString *quota = CreditsQuotaLineText(s);
    if (quota.length) return quota;
    return CreditsEmployeePersona(s.platform);
}
- (NSString *)personaForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? CreditsEmployeePersona(s.platform) : @"";
}
- (double)staminaFractionForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return CreditsStaminaFraction(s);
}
// 校验用：限额条两段的配色档（0 青 / 1 琥珀 / 2 红）；没画限额条返回 -1。
- (NSInteger)quotaToneForVerify:(NSInteger)index segment:(NSInteger)seg {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s || !DeskCreditsSlotShowsQuota(s)) return -1;
    double used = seg == 0 ? s.quotaIntervalUsedPercent : s.quotaWeeklyUsedPercent;
    return (NSInteger)DeskCreditsQuotaToneForPercent(used);
}
- (NSString *)quotaCountdownTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? CreditsQuotaCountdownText(s, [NSDate date].timeIntervalSince1970) : @"";
}
- (NSRect)quotaCountdownRectForVerify:(NSInteger)index {
    DeskCreditsPlatform p = [self platformForVerify:index];
    return p == DeskCreditsPlatformMiniMax ? _quotaCountdownRect : NSZeroRect;
}
- (NSString *)quotaWeeklyCountdownTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? CreditsQuotaWeeklyCountdownText(s, [NSDate date].timeIntervalSince1970) : @"";
}
- (NSRect)quotaWeeklyCountdownRectForVerify:(NSInteger)index {
    DeskCreditsPlatform p = [self platformForVerify:index];
    return p == DeskCreditsPlatformMiniMax ? _quotaWeeklyCountdownRect : NSZeroRect;
}
- (CGFloat)quotaCountdownFontSizeForVerify:(NSInteger)index {
    DeskCreditsPlatform p = [self platformForVerify:index];
    return p == DeskCreditsPlatformMiniMax ? _quotaCountdownFontSize : 0;
}
- (NSString *)expiringTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? CreditsSlotExpiringText(s) : @"";
}
- (double)expirySheenPhaseForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s || !_expiryActive || _expiryUrgency <= 0) return -1;
    if (!DeskCreditsSlotHasExpiring(s)) return -1;
    return _expiryPhase;
}
- (NSInteger)expiryUrgencyForVerify { return _expiryUrgency; }
- (BOOL)execPatrolDrawnForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? _execPatrolDrawn[index] : NO;
}
- (double)execPatrolPhaseForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? _execPatrolPhase[index] : -1.0;
}
- (NSTimeInterval)execAnimationTimeForVerify { return _execTime; }
- (void)setExecAnimationForVerify:(NSTimeInterval)time {
    _execTime = time;
    _execStep = (NSInteger)floor(time * kExecTickHz);
    _execDirty = NO;
    [self setNeedsDisplay:YES];
}
- (NSInteger)expiryHaloLayerCountForVerify { return _expiryHaloLayers; }
// 外晕实际外扩半径：到期那格的可见宽高 = 卡本体 + 2×这个值，
// 超过 2pt 就会让这一格看起来比邻格大一圈。
- (CGFloat)expiryHaloOuterRadiusForVerify { return kExpiryHaloOuterR; }
- (BOOL)expiryLampHasSpecularForVerify { return _expiryLampSpecular; }
- (NSString *)statusTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.statusText : @"";
}
- (NSString *)balanceTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s) return @"";
    if (s.kind == DeskCreditsSlotKindUnconnected) return @"待接入";
    if (s.balance < 0) return @"—";
    if (s.platform == DeskCreditsPlatformLongCat) return DeskLongCatFormatTokens(s.balance);
    return DeskCreditsFormatPoints(s.balance);
}
- (NSString *)unitTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.unit : @"";
}
- (NSString *)footerTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.footerText : @"";
}
- (NSString *)footerExpiryAmountForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? (s.footerExpiryAmount ?: @"") : @"";
}
- (NSString *)recordTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s || s.kind == DeskCreditsSlotKindUnconnected) return @"";
    return CreditsRecordVerifyText(s);
}
- (NSString *)lastEventTextForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s || !CreditsLastEventVisible(s)) return @"";
    return CreditsSlotEventText(s);
}
- (NSInteger)recordRailCountForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    if (!s || s.kind == DeskCreditsSlotKindUnconnected) return 0;
    return (NSInteger)s.recordRail.count;
}
- (BOOL)recordIsNewHighForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.recordNewHigh : NO;
}
- (DeskCreditsVisualKind)visualForVerify:(NSInteger)index {
    DeskCreditsSlot *s = [self slotAtVisibleIndex:index];
    return s ? s.visual : DeskCreditsVisualNone;
}
- (NSString *)summaryTextForVerify { return [self summaryText]; }
- (NSString *)oldestSyncTextForVerify { return [self oldestSyncText]; }
- (NSString *)tooltipTextForVerify { return [self tooltipText]; }

#pragma mark - 绘制

- (void)invalidateBreathFrameCache {
    _breathFrames = nil;
    _breathFrameKey = nil;
    _breathFrameBytes = 0;
}

- (BOOL)wantsBreathFrameCacheForRect:(NSRect)dirtyRect {
    if (_renderingBreathFrame || !self.window) return NO;
    if (_breathCacheSkipOnce) {
        _breathCacheSkipOnce = NO;
        [self invalidateBreathFrameCache];
        return NO;
    }
    if (_layoutAnimating || _expiryIntroFrac < 1.0 || _remindPulseActive) return NO;
    // 执行中动效每帧都在变（巡光/指示器/秒表），走逐帧直绘，不烘缓帧位图。
    if ([self execAnimationActive]) return NO;
    BOOL expiryOn = _expiryActive && _expiryUrgency > 0;
    if (!expiryOn && !_remindBreathOn) return NO;
    if (NSIsEmptyRect(dirtyRect) || NSWidth(dirtyRect) < 4 || NSHeight(dirtyRect) < 4) return NO;
    return YES;
}

- (NSBitmapImageRep *)breathFrameRepForRect:(NSRect)dirtyRect {
    BOOL expiryOn = _expiryActive && _expiryUrgency > 0;
    double phase = expiryOn ? _expiryPhase : _remindBreathPhase;
    NSInteger step = (NSInteger)(phase * kGlowSteps);
    if (step < 0) step = 0;
    if (step >= kGlowSteps) step = kGlowSteps - 1;

    CGFloat scale = 1.0;
    if (self.window) scale = MAX(1.0, round(self.window.backingScaleFactor));
    NSString *key = [NSString stringWithFormat:@"%@|%@|%d|%d",
                     NSStringFromRect(self.bounds), NSStringFromRect(dirtyRect),
                     expiryOn ? 1 : 0, _remindBreathOn ? 1 : 0];
    if (!_breathFrames || ![key isEqualToString:_breathFrameKey ?: @""] ||
        !NSEqualRects(dirtyRect, _breathFrameBox) || fabs(_breathFrameScale - scale) > 1e-3) {
        [self invalidateBreathFrameCache];
        _breathFrameKey = [key copy];
        _breathFrameBox = dirtyRect;
        _breathFrameScale = scale;
    }
    NSInteger pw = (NSInteger)ceil(NSWidth(dirtyRect) * scale);
    NSInteger ph = (NSInteger)ceil(NSHeight(dirtyRect) * scale);
    if (pw < 1 || ph < 1) return nil;
    NSUInteger perFrame = (NSUInteger)pw * (NSUInteger)ph * 4u;
    if (!_breathFrames && perFrame * (NSUInteger)kGlowSteps > 32u * 1024u * 1024u) return nil;

    NSBitmapImageRep *cached = _breathFrames[@(step)];
    if (cached) return cached;

    // 走 AppKit 的 cacheDisplay：和实窗同一条翻转上下文 / 字影 / 抗锯齿路径，贴回逐像素一致。
    double savedPhase = _expiryPhase;
    double savedRemind = _remindBreathPhase;
    double qphase = (double)step / (double)kGlowSteps;
    if (expiryOn) _expiryPhase = qphase;
    _remindBreathPhase = qphase;
    _renderingBreathFrame = YES;
    NSBitmapImageRep *rep = [self bitmapImageRepForCachingDisplayInRect:dirtyRect];
    if (rep) [self cacheDisplayInRect:dirtyRect toBitmapImageRep:rep];
    _renderingBreathFrame = NO;
    _expiryPhase = savedPhase;
    _remindBreathPhase = savedRemind;
    if (!rep) return nil;
    perFrame = (NSUInteger)rep.bytesPerRow * (NSUInteger)rep.pixelsHigh;

    if (!_breathFrames) _breathFrames = [NSMutableDictionary dictionary];
    _breathFrames[@(step)] = rep;
    _breathFrameBytes += perFrame;
    return rep;
}

- (void)blitBitmapRep:(NSBitmapImageRep *)rep inRect:(NSRect)bbox {
    CGImageRef img = rep.CGImage;
    if (!img) return;
    NSGraphicsContext *gctx = [NSGraphicsContext currentContext];
    if (!gctx) return;
    CGContextRef cg = gctx.CGContext;
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, NSMinX(bbox), NSMinY(bbox));
    CGContextTranslateCTM(cg, 0, NSHeight(bbox));
    CGContextScaleCTM(cg, 1.0, -1.0);
    CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
    CGContextSetBlendMode(cg, kCGBlendModeCopy);
    CGContextDrawImage(cg, CGRectMake(0, 0, NSWidth(bbox), NSHeight(bbox)), img);
    CGContextRestoreGState(cg);
}

- (void)drawBreathFrameRep:(NSBitmapImageRep *)rep {
    [self blitBitmapRep:rep inRect:_breathFrameBox];
}

- (void)invalidateExecStaticCache {
    _execStaticReps = nil;
    _execStaticKeys = nil;
    _execStaticScale = 0;
}

- (BOOL)useExecStaticFrameForSlot:(DeskCreditsSlot *)s {
    if (!self.window || _execCaptureStatic || _renderingBreathFrame) return NO;
    if (_layoutAnimating || _expiryIntroFrac < 1.0) return NO;
    DeskExecStatus *e = self.execMap[@(s.platform)];
    return ExecStatusIsLive(e);
}

// 执行中槽的静态底图：内容 + 底板（不含告警呼吸层 / 顶灯 / 指示器 / 秒表 / 流光 / 巡光）。
// 每帧 blit 它再叠画动态层，避免 20fps 反复 CoreText 排版整卡文字。
- (NSBitmapImageRep *)execStaticRepForSlot:(DeskCreditsSlot *)s rect:(NSRect)sr vi:(NSInteger)vi {
    NSRect box = NSInsetRect(sr, -kExecPatrolSlop, -kExecPatrolSlop);
    CGFloat scale = MAX(1.0, round(self.window.backingScaleFactor));
    NSInteger pi = (NSInteger)s.platform;
    NSString *key = [NSString stringWithFormat:@"%@|%p|%p|%ld|%lu|%ld|%ld|%@|%d|%.2f",
        NSStringFromRect(self.bounds), (void *)self.center, (void *)self.execMap,
        (long)_hoverSlot, (unsigned long)_hiddenPlatformMask, (long)vi, (long)pi,
        _refreshBadgeText[pi] ?: @"", (int)_refreshBadgeTone[pi], scale];
    NSBitmapImageRep *cached = _execStaticReps[@(vi)];
    if (cached && [_execStaticKeys[@(vi)] isEqualToString:key]
        && NSEqualRects(_execStaticBox[vi], box) && fabs(_execStaticScale - scale) < 1e-3) {
        return cached;
    }
    if (!_execStaticReps) {
        _execStaticReps = [NSMutableDictionary dictionary];
        _execStaticKeys = [NSMutableDictionary dictionary];
        _execStaticScale = scale;
    }
    if (fabs(_execStaticScale - scale) > 1e-3) {
        [self invalidateExecStaticCache];
        _execStaticReps = [NSMutableDictionary dictionary];
        _execStaticKeys = [NSMutableDictionary dictionary];
        _execStaticScale = scale;
    }
    _execCaptureStatic = YES;
    NSBitmapImageRep *rep = [self bitmapImageRepForCachingDisplayInRect:box];
    if (rep) [self cacheDisplayInRect:box toBitmapImageRep:rep];
    _execCaptureStatic = NO;
    if (!rep) return nil;
    _execStaticReps[@(vi)] = rep;
    _execStaticKeys[@(vi)] = [key copy];
    _execStaticBox[vi] = box;
    return rep;
}

- (void)drawRect:(NSRect)dirtyRect {
    [super drawRect:dirtyRect];
    _expiryHaloLayers = 0;      // 探针反映「这一帧实际画了什么」
    _expiryLampSpecular = NO;
    _quotaCountdownRect = NSZeroRect;  // 没画限额的帧不能留上一帧的探针矩形
    _quotaWeeklyCountdownRect = NSZeroRect;
    for (NSInteger i = 0; i < 6; i++) {
        _refreshBadgeProbeText[i] = nil;
        _refreshBadgeProbeRect[i] = NSZeroRect;
        _execProbeText[i] = nil;
        _execProbeDetail[i] = nil;
        _execProbeRight[i] = nil;
        _tokenProbeText[i] = nil;
        _tokenProbeRight[i] = nil;
        _execProbeRect[i] = NSZeroRect;
        _tokenProbeRect[i] = NSZeroRect;
        _execPatrolDrawn[i] = NO;
        _execPatrolPhase[i] = -1.0;
    }
    if ([self wantsBreathFrameCacheForRect:dirtyRect]) {
        NSBitmapImageRep *rep = [self breathFrameRepForRect:dirtyRect];
        if (rep) {
            [self drawBreathFrameRep:rep];
            [self drawBadgesIntersectingRect:dirtyRect];
            return;
        }
    }
    [self drawContentInRect:dirtyRect];
}

- (void)drawContentInRect:(NSRect)dirtyRect {
    _expiryHaloLayers = 0;
    _expiryLampSpecular = NO;
    _quotaCountdownRect = NSZeroRect;
    _quotaWeeklyCountdownRect = NSZeroRect;
    DeskCreditsCenterSnapshot *c = self.center;
    if (!c) c = [DeskCreditsCenterSnapshot centerWithMiniMax:[DeskCreditsSnapshot new]];
    NSRect b = self.bounds;
    CGFloat plateR = 14.0;

    NSBezierPath *clip = [NSBezierPath bezierPathWithRoundedRect:b
                                                        xRadius:plateR
                                                        yRadius:plateR];
    [clip addClip];
    // 无边玻璃不垫玻璃底：背后完全透出壁纸，只留文字和文字投影

    // 可见槽：整块只有槽，没有抬头和表尾。
    // 局部重绘：setNeedsDisplayInRect: 只把到期格局部标脏，这里就只画与脏区相交的槽。
    // 单卡隐藏只跳过对应槽；该平台自动拉取也已停，快照停在隐藏前最后一拍。
    // 短脉冲期间按 platform 画：左移补位的卡走插值 x；被隐藏的卡留在原位淡出。
    // 非动画期只画可见槽，和原来一样。
    NSInteger visible = [self visibleSlotCount];
    // 逐块脏矩形：主程序按槽分开下发；AppKit 传进来的是并集外接框，这里改用自己的清单判相交，
    // 避免把夹在中间的未执行槽也重排一遍。整块标脏 / 首次上屏 / 捕获底图时退回 dirtyRect。
    NSArray<NSValue *> *trackedRects = nil;
    if (!_execCaptureStatic) {
        if (!_pendingWholeDirty && _pendingDirtyRects.count > 0) {
            trackedRects = [_pendingDirtyRects copy];
        }
        [_pendingDirtyRects removeAllObjects];
        _pendingWholeDirty = NO;
    }
    for (DeskCreditsSlot *s in c.slots) {
        CGFloat alpha = 1.0;
        NSRect sr = [self animatedRectForPlatform:s.platform alpha:&alpha];
        if (NSIsEmptyRect(sr) || alpha <= 0.01) continue;
        NSRect hitBox = NSInsetRect(sr, -kSlotClipSlop, -kSlotClipSlop);
        BOOL hit = NO;
        if (trackedRects) {
            for (NSValue *rv in trackedRects) {
                if (NSIntersectsRect(rv.rectValue, hitBox)) { hit = YES; break; }
            }
        } else {
            hit = NSIntersectsRect(dirtyRect, hitBox);
        }
        if (!hit) continue;
        if (alpha < 0.99) CGContextSetAlpha([[NSGraphicsContext currentContext] CGContext], alpha);
        BOOL usedStatic = NO;
        if ([self useExecStaticFrameForSlot:s]) {
            NSInteger vi = [self visibleIndexOfPlatform:s.platform];
            NSBitmapImageRep *rep = (vi >= 0) ? [self execStaticRepForSlot:s rect:sr vi:vi] : nil;
            if (rep) {
                [self blitBitmapRep:rep inRect:NSInsetRect(sr, -kExecPatrolSlop, -kExecPatrolSlop)];
                [self drawExecDynamicsForSlot:s in:sr];
                usedStatic = YES;
            }
        }
        if (!usedStatic) [self drawSlot:s in:sr shadow:NO];
        if (alpha < 0.99) CGContextSetAlpha([[NSGraphicsContext currentContext] CGContext], 1.0);
    }
    (void)visible;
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

- (void)drawCloseButtonInRect:(NSRect)r {
    // 外链按钮已移除；右上角原位改为关闭按钮。药丸圆角 10（34×20 高的一半），
    // 用 × 字形而不是矢量叉线，和状态行药丸共用一套字体与对齐。
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:r xRadius:10.0 yRadius:10.0];
    [[DeskInk() colorWithAlphaComponent:0.55] setFill];
    [p fill];
    [[DeskCyan() colorWithAlphaComponent:0.32] setStroke];
    p.lineWidth = 1.0;
    [p stroke];
    NSFont *font = Mono(13.0, NSFontWeightMedium);
    NSDictionary *a = CreditsAttrs(font, [DeskPaper() colorWithAlphaComponent:0.92], NO);
    NSSize ts = [@"×" sizeWithAttributes:a];
    [@"×" drawAtPoint:NSMakePoint(NSMidX(r) - ts.width / 2.0,
                                  NSMidY(r) - ts.height / 2.0 - 0.5)
         withAttributes:a];
}

// —— 顶行「下次刷新」徽标（设计稿 design/credits-next-refresh）——
// 只读显示：环形进度 + 分钟文本；静默窗整块转灰写「静默」。悬停该卡时让位给 ×。
static const CGFloat kRefreshBadgeHeight = 16.0;
static const CGFloat kRefreshBadgeRing = 9.0;

static NSColor *RefreshBadgeColor(DeskCreditsRefreshBadgeTone tone) {
    switch (tone) {
        case DeskCreditsRefreshBadgeToneWarn: return CreditsAmber();
        case DeskCreditsRefreshBadgeToneBusy: return DeskCyanBright();
        case DeskCreditsRefreshBadgeToneSilent: return DeskMuted();
        case DeskCreditsRefreshBadgeToneError: return CreditsRed();
        default: return DeskCyan();
    }
}

// 双时标徽标的分段口径（绘制 / 跳分钟比对 / 探针共用）：
// 前段 = 最近刷新（DeskCreditsLastRefreshText），尾段 = 倒计时或状态（DeskCreditsRefreshBadge）。
// 只有「时间 │ 数值倒计时」之间画 1pt 发丝竖线；静默 / 重试等状态词用 1.5pt 字距。
// 跨天只保留「昨天 HH:mm / MM/DD」，不拼倒计时（省宽，且静默期本来不刷）。
typedef struct {
    DeskCreditsRefreshBadgeTone tone;
    double progress;
    BOOL showLast;
    BOOL showTrail;
    BOOL separator;
    BOOL pauseIcon;
} DeskRefreshBadgeParts;

static DeskRefreshBadgeParts DeskRefreshBadgePartsForSlot(DeskCreditsSlot *s, NSTimeInterval now,
                                                          NSString *__autoreleasing *outLast,
                                                          NSString *__autoreleasing *outTrail) {
    DeskRefreshBadgeParts m = {0};
    m.tone = DeskCreditsRefreshBadgeToneNone;
    if (outLast) *outLast = nil;
    if (outTrail) *outTrail = nil;
    DeskCreditsRefreshBadgeTone tone = DeskCreditsRefreshBadgeToneNone;
    double progress = 0;
    NSString *trail = DeskCreditsRefreshBadge(s, now, &tone, &progress);
    if (!trail.length) return m;
    m.tone = tone;
    m.progress = progress;
    m.pauseIcon = (tone == DeskCreditsRefreshBadgeToneSilent);
    BOOL busy = (tone == DeskCreditsRefreshBadgeToneBusy);
    BOOL neverSynced = !(s.lastSyncAt > 0);
    BOOL crossDay = DeskCreditsLastRefreshCrossDay(s.lastSyncAt, now);
    // 同步中只写状态；从未同步由尾段写「未同步」；其余状态/正常态前段都有最近刷新时刻。
    NSString *last = (busy || neverSynced) ? nil : DeskCreditsLastRefreshText(s.lastSyncAt, now);
    m.showLast = (last.length > 0);
    if (busy || neverSynced) m.showTrail = YES;
    else if (tone == DeskCreditsRefreshBadgeToneError) m.showTrail = YES;
    else m.showTrail = !crossDay;   // 正常 / 静默：跨天只写时间
    m.separator = m.showLast && m.showTrail
        && tone != DeskCreditsRefreshBadgeToneSilent
        && tone != DeskCreditsRefreshBadgeToneError
        && tone != DeskCreditsRefreshBadgeToneBusy;
    if (outLast) *outLast = m.showLast ? last : nil;
    if (outTrail) *outTrail = m.showTrail ? trail : nil;
    return m;
}

- (void)drawRefreshBadgeForSlot:(DeskCreditsSlot *)s right:(CGFloat)right top:(CGFloat)top {
    NSInteger pi = (NSInteger)s.platform;
    if (pi < 0 || pi >= 6) return;
    _refreshBadgeProbeText[pi] = nil;
    _refreshBadgeProbeRect[pi] = NSZeroRect;
    // 烘呼吸帧时不画徽标：缓存帧按相位档复用，而徽标最后一分钟每秒都在变，
    // 进了缓存就会冻在旧帧上。缓存路径贴回帧之后再叠画一次（drawBadgesIntersectingRect:）。
    if (_renderingBreathFrame) return;
    NSString *lastText = nil, *trailText = nil;
    DeskRefreshBadgeParts m = DeskRefreshBadgePartsForSlot(s, [self badgeNow], &lastText, &trailText);
    if (m.tone == DeskCreditsRefreshBadgeToneNone) return;

    BOOL silent = (m.tone == DeskCreditsRefreshBadgeToneSilent);
    BOOL alert = (m.tone == DeskCreditsRefreshBadgeToneWarn || m.tone == DeskCreditsRefreshBadgeToneError);
    NSColor *toneColor = RefreshBadgeColor(m.tone);
    NSFont *font = Mono(7.8, NSFontWeightSemibold);
    // 时间 = 纸色（事实），尾段 = 档位色（正常青 / ≤5 分琥珀 / 静默灰 / 错误红 / 同步中亮青）。
    NSColor *lastColor = silent ? DeskMuted()
        : (m.tone == DeskCreditsRefreshBadgeToneError
           ? [DeskPaper() colorWithAlphaComponent:0.84]
           : [DeskPaper() colorWithAlphaComponent:0.94]);
    NSDictionary *lastAttrs = CreditsAttrs(font, lastColor, NO);
    NSDictionary *trailAttrs = CreditsAttrs(font, toneColor, NO);
    NSSize ls = lastText.length ? [lastText sizeWithAttributes:lastAttrs] : NSZeroSize;
    NSSize ts = trailText.length ? [trailText sizeWithAttributes:trailAttrs] : NSZeroSize;

    static const CGFloat kPadL = 3.0, kPadR = 4.0, kGap = 1.5, kVsepW = 1.0;
    CGFloat iconW = m.pauseIcon ? 7.0 : kRefreshBadgeRing;
    CGFloat w = kPadL + iconW + kGap;                       // 图标 + 与后文的固定间距
    if (m.showLast) w += ls.width;
    if (m.showLast && m.showTrail) w += m.separator ? (kGap + kVsepW + kGap) : kGap;
    if (m.showTrail) w += ts.width;
    w += kPadR;
    NSRect r = NSMakeRect(right - w, top + 2.0, w, kRefreshBadgeHeight);

    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8.0 yRadius:8.0];
    [[DeskInk() colorWithAlphaComponent:silent ? 0.30 : 0.46] setFill];
    [plate fill];
    if (alert) {
        [[toneColor colorWithAlphaComponent:0.08] setFill];
        [plate fill];
    }
    CGFloat borderAlpha = silent ? 0.16 : (alert ? 0.42
        : (m.tone == DeskCreditsRefreshBadgeToneBusy ? 0.42 : 0.26));
    [[toneColor colorWithAlphaComponent:borderAlpha] setStroke];
    plate.lineWidth = 1.0;
    [plate stroke];

    CGFloat iconX = NSMinX(r) + kPadL;
    CGFloat iconY = NSMidY(r) - iconW / 2.0;
    if (m.pauseIcon) {
        // 暂停符：两条竖杠，静默态替代圆环。
        [[toneColor colorWithAlphaComponent:0.75] setFill];
        NSRectFill(NSMakeRect(iconX, iconY, 2.2, iconW));
        NSRectFill(NSMakeRect(iconX + 4.8, iconY, 2.2, iconW));
    } else {
        CGFloat cx = iconX + iconW / 2.0;
        CGFloat cy = NSMidY(r);
        CGFloat rad = iconW / 2.0 - 1.2;
        NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:
                               NSMakeRect(cx - rad, cy - rad, rad * 2, rad * 2)];
        [[DeskMuted() colorWithAlphaComponent:0.26] setStroke];
        track.lineWidth = 2.2;
        [track stroke];
        if (m.progress > 0.001) {
            NSBezierPath *arc = [NSBezierPath bezierPath];
            [arc appendBezierPathWithArcWithCenter:NSMakePoint(cx, cy) radius:rad
                                          startAngle:90.0 endAngle:90.0 - 360.0 * m.progress clockwise:YES];
            [toneColor setStroke];
            arc.lineWidth = 2.2;
            arc.lineCapStyle = NSLineCapStyleRound;
            [arc stroke];
        }
    }

    // 同一行混排 ASCII 与中文（刚刚 / 昨天 / 静默 / 重试）：按字体行高定基线，避免逐段居中跳行。
    CGFloat lineH = font.ascender - font.descender;
    CGFloat ty = NSMidY(r) - lineH / 2.0;
    CGFloat x = iconX + iconW + kGap;
    if (m.showLast) {
        [lastText drawAtPoint:NSMakePoint(x, ty) withAttributes:lastAttrs];
        x += ls.width;
        if (m.showTrail) x += kGap;
    }
    if (m.separator) {
        [[DeskMuted() colorWithAlphaComponent:0.45] setFill];
        NSRectFill(NSMakeRect(round(x), NSMidY(r) - 3.5, kVsepW, 7.0));
        x += kVsepW + kGap;
    }
    if (m.showTrail) {
        [trailText drawAtPoint:NSMakePoint(x, ty) withAttributes:trailAttrs];
    }

    NSMutableArray<NSString *> *probe = [NSMutableArray arrayWithCapacity:2];
    if (m.showLast) [probe addObject:lastText];
    if (m.showTrail) [probe addObject:trailText];
    _refreshBadgeProbeText[pi] = [probe componentsJoinedByString:@" "];
    _refreshBadgeProbeRect[pi] = r;
}

// 每分钟心跳（最后 1 分钟由 1 秒表驱动）：徽标任一段 / 档位 / 分隔变化才局部重绘该卡顶行。
// 前段「刚刚 → HH:mm」的 60s 切换也落在这同一拍，不新增定时器。
- (void)refreshBadges {
    NSTimeInterval now = [self badgeNow];
    BOOL ticking = NO;
    for (DeskCreditsSlot *s in self.center.slots) {
        NSInteger pi = (NSInteger)s.platform;
        if (pi < 0 || pi >= 6) continue;
        NSString *lastText = nil, *trailText = nil;
        DeskRefreshBadgeParts m = DeskRefreshBadgePartsForSlot(s, now, &lastText, &trailText);
        NSInteger vi = [self visibleIndexOfPlatform:s.platform];
        // 最后 1 分钟逐秒跳：环上进度能反推剩余；静默 / 错误 / 同步中 / 已到点都落不进 0~60 秒。
        if (vi >= 0 && m.showTrail && m.progress < 1.0 && s.lastSyncAt > 0
            && m.tone != DeskCreditsRefreshBadgeToneSilent
            && m.tone != DeskCreditsRefreshBadgeToneError
            && m.tone != DeskCreditsRefreshBadgeToneBusy) {
            NSTimeInterval remain = (1.0 - m.progress) * DeskCreditsPlatformRefreshInterval(s.platform);
            if (remain > 0 && remain <= 60) ticking = YES;
        }
        NSString *key = [NSString stringWithFormat:@"%ld|%@|%@|%d%d%d",
                         (long)m.tone, lastText ?: @"", trailText ?: @"",
                         (int)m.showLast, (int)m.showTrail, (int)m.separator];
        NSString *old = _refreshBadgeText[pi];
        if (_refreshBadgeTone[pi] == (NSInteger)m.tone && [(old ?: @"") isEqualToString:key]) continue;
        _refreshBadgeText[pi] = [key copy];
        _refreshBadgeTone[pi] = (NSInteger)m.tone;
        if (vi < 0) continue;
        NSRect sr = [self slotRectForVerify:vi];
        NSRect head = NSMakeRect(NSMinX(sr), NSMinY(sr), NSWidth(sr), kTilePadTop + kHeadHeight + 2.0);
        [self setNeedsDisplayInRect:NSInsetRect(head, -kSlotClipSlop, -kSlotClipSlop)];
    }
    [self setBadgeSecondsTicking:ticking];
}

// 秒级表只在有徽标真的进入最后 1 分钟时存在，离开就停表，平时零唤醒。
- (void)setBadgeSecondsTicking:(BOOL)needed {
    if (needed && !_badgeSecondTimer) {
        __weak DeskCreditsView *weakSelf = self;
        _badgeSecondTimer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *t) {
            (void)t;
            [weakSelf refreshBadges];
        }];
        [[NSRunLoop mainRunLoop] addTimer:_badgeSecondTimer forMode:NSRunLoopCommonModes];
    } else if (!needed && _badgeSecondTimer) {
        [_badgeSecondTimer invalidate];
        _badgeSecondTimer = nil;
    }
}

- (void)dealloc {
    [_badgeSecondTimer invalidate];
}

// 缓存路径贴回呼吸帧之后按当前时刻叠画徽标：缓存帧里没有徽标，
// 所以秒级跳变不必炸掉整份缓存，动画帧继续命中。
- (void)drawBadgesIntersectingRect:(NSRect)dirtyRect {
    for (DeskCreditsSlot *s in self.center.slots) {
        CGFloat alpha = 1.0;
        NSRect tile = [self animatedRectForPlatform:s.platform alpha:&alpha];
        if (NSIsEmptyRect(tile) || alpha <= 0.01) continue;
        NSRect head = NSMakeRect(NSMinX(tile), NSMinY(tile), NSWidth(tile), kTilePadTop + kHeadHeight + 2.0);
        if (!NSIntersectsRect(dirtyRect, head)) continue;
        if ([self visibleIndexOfPlatform:s.platform] == _hoverSlot) continue;   // 悬停让位给 ×
        [self drawRefreshBadgeForSlot:s
                                right:NSMaxX(tile) - kTilePadX
                                  top:NSMinY(tile) + kTilePadTop];
    }
}

- (NSString *)refreshBadgeTextForVerify:(NSInteger)index {
    NSInteger pi = (NSInteger)[self platformForVerify:index];
    return (pi >= 0 && pi < 6) ? (_refreshBadgeProbeText[pi] ?: @"") : @"";
}

- (NSRect)refreshBadgeRectForVerify:(NSInteger)index {
    NSInteger pi = (NSInteger)[self platformForVerify:index];
    return (pi >= 0 && pi < 6) ? _refreshBadgeProbeRect[pi] : NSZeroRect;
}

- (void)setBadgeNowForVerify:(NSTimeInterval)t { _badgeNowForVerify = t; }

- (NSTimeInterval)badgeNow {
    return _badgeNowForVerify > 0 ? _badgeNowForVerify : [NSDate date].timeIntervalSince1970;
}

- (void)drawPlanLine:(NSString *)line in:(NSRect)rect shadow:(BOOL)shadow {
    // 小字清晰化：字号不动行高，只提字重与对比度。
    NSFont *font = Mono(7.8, NSFontWeightMedium);
    NSColor *base = [DeskPaper() colorWithAlphaComponent:0.88];
    DrawTextIn(line, rect, font, base, NO, NSTextAlignmentLeft);
}

// 积分单位与大号时间之间的最小留白（5H / 周 双行倒计时）。
static const CGFloat kQuotaCountdownGap = 6.0;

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

- (void)drawStaminaBar:(DeskCreditsSlot *)s atX:(CGFloat)x right:(CGFloat)right top:(CGFloat)y {
    const CGFloat barH = 5.0;
    CGFloat width = right - x;
    if (width <= 0) return;
    NSBezierPath *track = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, width, barH)
                                                          xRadius:barH / 2.0 yRadius:barH / 2.0];
    [[DeskMuted() colorWithAlphaComponent:0.16] setFill];
    [track fill];
    double f = CreditsStaminaFraction(s);
    if (f <= 0.0) return;
    CGFloat fw = MIN(width, MAX(barH, width * (CGFloat)f));
    CGFloat r = MIN(barH / 2.0, fw / 2.0);
    NSRect fillRect = NSMakeRect(x, y, fw, barH);
    NSBezierPath *fill = [NSBezierPath bezierPathWithRoundedRect:fillRect xRadius:r yRadius:r];
    NSColor *accent = CreditsEmployeeAccent(s.platform);
    [NSGraphicsContext saveGraphicsState];
    [fill addClip];
    NSGradient *g = [[NSGradient alloc] initWithStartingColor:[accent colorWithAlphaComponent:0.55]
                                                 endingColor:accent];
    [g drawInRect:fillRect angle:0.0];
    [NSGraphicsContext restoreGraphicsState];
}

// 副行（有 5H / 周 限额的槽）：左边的双段限额条保持原样（标签 + 小条 + 已用%），
// 右侧空出来的位置写员工昵称（空间不够自动尾部截断）。
static const CGFloat kQuotaRowHeight = 10.0;
static const CGFloat kQuotaTagWidth = 12.5;
static const CGFloat kQuotaBarWidth = 18.0;
static const CGFloat kQuotaBarHeight = 3.0;
static const CGFloat kQuotaBarGap = 2.5;
static const CGFloat kQuotaSegGap = 5.0;

- (void)drawQuotaSubline:(DeskCreditsSlot *)s in:(NSRect)row {
    NSFont *tagFont = [NSFont systemFontOfSize:8.2 weight:NSFontWeightBold];
    NSFont *pctFont = Mono(8.2, NSFontWeightBold);
    NSColor *tagColor = [DeskPaper() colorWithAlphaComponent:0.96];
    // 倒计时文本只在这里记住，供分钟心跳比对；实际绘制在主积分行右侧（drawSlot:）。
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    _quotaCountdownText = CreditsQuotaCountdownText(s, now);
    _quotaWeeklyCountdownText = CreditsQuotaWeeklyCountdownText(s, now);
    CGFloat rowH = NSHeight(row);
    CGFloat tagH = tagFont.ascender - tagFont.descender;
    CGFloat pctH = pctFont.ascender - pctFont.descender;
    CGFloat tagY = NSMinY(row) + MAX(0.0, (rowH - tagH) / 2.0);
    CGFloat pctY = NSMinY(row) + MAX(0.0, (rowH - pctH) / 2.0);
    CGFloat barY = NSMinY(row) + (rowH - kQuotaBarHeight) / 2.0;
    CGFloat cx = NSMinX(row);
    for (NSInteger seg = 0; seg < 2; seg++) {
        double used = seg == 0 ? s.quotaIntervalUsedPercent : s.quotaWeeklyUsedPercent;
        // 豆包工作第二段是 7 天滚动窗口，标「7D」；其余平台维持「周」不动。
        NSString *tag = seg == 0 ? @"5H"
            : (s.platform == DeskCreditsPlatformDoubao ? @"7D" : @"周");
        NSString *pct = CreditsQuotaPercentText(used);
        DrawTextIn(tag, NSMakeRect(cx, tagY, kQuotaTagWidth, rowH),
                   tagFont, tagColor, NO, NSTextAlignmentLeft);
        cx += kQuotaTagWidth;
        // 轨道
        NSRect track = NSMakeRect(cx, barY, kQuotaBarWidth, kQuotaBarHeight);
        NSBezierPath *tp = [NSBezierPath bezierPathWithRoundedRect:track
                                                           xRadius:kQuotaBarHeight / 2.0
                                                           yRadius:kQuotaBarHeight / 2.0];
        [[DeskMuted() colorWithAlphaComponent:0.16] setFill];
        [tp fill];
        // 已用填充：圆角跟着实际宽度收，1% 这种窄条才不会画成一根硬刺。
        CGFloat fw = kQuotaBarWidth * MIN(1.0, MAX(0.0, used / 100.0));
        if (fw > 0.0) {
            CGFloat r = MIN(kQuotaBarHeight / 2.0, fw / 2.0);
            NSBezierPath *fp = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(cx, barY, fw, kQuotaBarHeight)
                                                             xRadius:r yRadius:r];
            [CreditsQuotaToneColor(DeskCreditsQuotaToneForPercent(used)) setFill];
            [fp fill];
        }
        cx += kQuotaBarWidth + kQuotaBarGap;
        CGFloat pctW = [pct sizeWithAttributes:CreditsAttrs(pctFont, DeskPaper(), NO)].width;
        DrawTextIn(pct, NSMakeRect(cx, pctY, pctW + 0.5, rowH),
                   pctFont, DeskPaper(), NO, NSTextAlignmentLeft);
        cx += pctW;
        if (seg == 0) cx += kQuotaSegGap;
    }
    // 右侧：员工昵称（靠右对齐；两段 100% 的最坏宽度下自动截断，不压限额条）
    CGFloat nickLeft = cx + 4.0;
    CGFloat nickW = NSMaxX(row) - nickLeft;
    if (nickW >= 8.0) {
        DrawTextIn(CreditsEmployeeNickname(s.platform),
                   NSMakeRect(nickLeft, NSMinY(row), nickW, rowH),
                   Mono(7.8, NSFontWeightMedium),
                   [DeskPaper() colorWithAlphaComponent:0.88],
                   NO, NSTextAlignmentRight);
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
    NSSize ts = [txt sizeWithAttributes:a];
    CGFloat tw = ts.width;
    NSRect chip = NSMakeRect(p.x, p.y - 4.0, tw + 7.0, 10.0);
    NSBezierPath *cp = [NSBezierPath bezierPathWithRoundedRect:chip xRadius:4.0 yRadius:4.0];
    [[chipColor colorWithAlphaComponent:0.05] setFill];
    [cp fill];
    [[chipColor colorWithAlphaComponent:0.26] setStroke];
    cp.lineWidth = 1.0;
    [cp stroke];
    // 文字按行盒在 chip 内垂直居中：原来写死 +2.0，7pt 文字的墨迹会落在 chip 的
    // 3.1~9.6pt，下留白只剩 0.4pt、字脚压住下边框，还比右侧 8pt 底栏文字低一截。
    [txt drawAtPoint:NSMakePoint(chip.origin.x + 3.5,
                                 chip.origin.y + MAX(0.0, (NSHeight(chip) - ts.height) / 2.0))
       withAttributes:a];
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
// 在无边玻璃的透底上也不会过曝。相位由 tick: 推进，位置在动而亮度恒定。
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
// 四层呼吸光影（外晕 / 内辉 / 光键 / 描边）的共用实现。
// 到期告警与豆包未签提醒共用同一套视觉，但探针由各自的调用方写，互不污染。
- (void)drawBreathGlowInRect:(NSRect)r
                        tint:(NSColor *)tint
                   intensity:(double)I
                   edgeAlpha:(double)edgeAlpha
                   edgeWidth:(CGFloat)edgeWidth {
    const CGFloat kCorner = 9.0;

    // L1 外晕：由外向内叠，alpha 平方衰减
    {
        const NSInteger rings = 10;
        CGFloat step = kExpiryHaloOuterR / (CGFloat)rings;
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
    edge.lineWidth = edgeWidth;
    [[tint colorWithAlphaComponent:edgeAlpha] setStroke];
    [edge stroke];
}

// 统一的呼吸外观：到期告警 / 豆包未签提醒 / 提醒脉冲全走这一套参数，
// 只有相位来源不同（帧表 / 1Hz 心跳 / 脉冲步数）。同屏任何一张发光卡看起来都一样。
- (void)drawGlowBreathInRect:(NSRect)r phase:(double)phase {
    double b = CreditsExpiryBreath(phase);
    [self drawBreathGlowInRect:r tint:CreditsGlowTint()
                     intensity:kGlowIntensityBase + kGlowIntensityAmp * b
                     edgeAlpha:MIN(1.0, kGlowEdgeAlphaBase + kGlowEdgeAlphaAmp * b)
                     edgeWidth:kGlowEdgeWidth];
}

- (void)drawExpiryBreathInRect:(NSRect)r urgency:(NSInteger)urgency {
    (void)urgency;   // 外观已统一，urgency 只影响节奏（见 tick:）
    [self drawGlowBreathInRect:r phase:_expiryPhase];
    _expiryHaloLayers = 4;
}

// 豆包未签常驻呼吸：与到期告警同一套四层光影，但相位由 1Hz 心跳推进，
// 且不写 _expiryHaloLayers / _expiryLampSpecular（那是到期告警专用探针）。
- (void)drawRemindBreathInRect:(NSRect)r {
    [self drawGlowBreathInRect:r phase:[self currentDoubaoBreathPhase]];
}

// 状态灯：球感灯（同心环柔光 + 灯芯 + 顶部白高光 + 暗座），与 monitor_view 告警灯一致。
// 原来是 5×5 硬方块 + 方形阴影，放大后边缘是一条直线，像方糖不像灯。
// probe=YES 才写 _expiryLampSpecular（到期告警专用探针，豆包提醒不写）。
- (void)drawBreathLampAt:(NSPoint)p color:(NSColor *)c breath:(double)b probe:(BOOL)probe {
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
    if (probe) _expiryLampSpecular = YES;
}

// 告警呼吸层（到期 / 豆包未签）+ 顶行状态灯：drawSlot 直接绘制，以及执行中动效
// 静态底图的每帧叠加层共用这一段，保证同一相位像素一致。
- (void)drawSlotAlertChromeForSlot:(DeskCreditsSlot *)s tile:(NSRect)tile {
    BOOL off = (s.kind == DeskCreditsSlotKindUnconnected);
    NSRect body = NSInsetRect(tile, 0.5, 0.5);
    // 到期告警：整圈边框呼吸（一条连续 path，明暗缓慢起伏）。
    if (DeskCreditsSlotHasExpiring(s) && _expiryUrgency > 0) {
        [self drawExpiryBreathInRect:body urgency:_expiryUrgency];
    }
    // 豆包未签提醒：3 秒有限脉冲。与到期告警 / 常驻呼吸同一套外观（同一相位下像素一致），
    // 不写 _expiryHaloLayers / _expiryLampSpecular 探针（那是到期告警专用，互不污染）。
    if (s.platform == DeskCreditsPlatformDoubao && _remindPulseActive) {
        double phase = kRemindPulseSteps > 0
            ? (double)MAX(0, _remindPulseStep) / (double)kRemindPulseSteps : 0.0;
        [self drawGlowBreathInRect:body phase:phase];
    } else if (s.platform == DeskCreditsPlatformDoubao && _remindBreathOn &&
               s.kind == DeskCreditsSlotKindPending) {
        // 未签期间常驻的呼吸黄框（与到期告警同一套四层光影、同档位节奏；
        // 同屏有到期告警时实时跟随它的相位）。
        [self drawRemindBreathInRect:body];
    }

    CGFloat x = NSMinX(tile) + kTilePadX;
    CGFloat top = NSMinY(tile) + kTilePadTop;
    // 顶行：18pt 员工小头像（原 5×5 状态灯位）+ 平台名 + 右侧徽标。
    // 告警 / 提醒靠边框呼吸表达；头像保持员工本人的脸，不跟着闪。
    if (off) {
        NSRect led = NSMakeRect(x, top + (kHeadHeight - 5.0) / 2.0, 5.0, 5.0);
        NSBezierPath *ring = [NSBezierPath bezierPathWithRect:NSInsetRect(led, 0.5, 0.5)];
        ring.lineWidth = 1.0;
        [[DeskMuted() colorWithAlphaComponent:0.55] setStroke];
        [ring stroke];
    } else {
        CreditsDrawEmployeeAvatar(s.platform, NSMakeRect(x, top + (kHeadHeight - 18.0) / 2.0, 18.0, 18.0));
    }
}

- (void)drawSlot:(DeskCreditsSlot *)s in:(NSRect)tile shadow:(BOOL)shadow {
    (void)shadow;
    BOOL off = (s.kind == DeskCreditsSlotKindUnconnected);
    NSColor *statusColor = SlotStatusColor(s);
    NSRect body = NSInsetRect(tile, 0.5, 0.5);
    DeskDrawInkPlate(body, 9.0, off ? 0.42 : 0.56, off ? 0.10 : 0.14);
    // 告警呼吸层 + 顶灯：执行中动效走静态底图捕获时跳过（由每帧叠加层重画，相位保持实时）。
    if (!_execCaptureStatic) [self drawSlotAlertChromeForSlot:s tile:tile];

    CGFloat x = NSMinX(tile) + kTilePadX;
    CGFloat right = NSMaxX(tile) - kTilePadX;
    CGFloat top = NSMinY(tile) + kTilePadTop;

    // 顶行：平台名 + 右侧「打开」按钮（状态灯在上面画）
    NSFont *nameFont = [NSFont systemFontOfSize:11.0 weight:NSFontWeightSemibold];
    NSColor *nameColor = off ? [DeskPaper() colorWithAlphaComponent:0.78] : DeskPaper();
    CGFloat nameH = nameFont.ascender - nameFont.descender;
    [s.name drawAtPoint:NSMakePoint(x + 22.0, top + MAX(0.0, (kHeadHeight - nameH) / 2.0))
         withAttributes:CreditsAttrs(nameFont, nameColor, NO)];
    // 关闭按钮只在悬停该卡时浮现（顶行右侧原位，34×20 命中不变）。
    if (!_layoutAnimating && [self visibleIndexOfPlatform:s.platform] == _hoverSlot) {
        NSRect closeRect = NSMakeRect(right - kOpenButtonWidth, top,
                                      kOpenButtonWidth, kOpenButtonHeight);
        [self drawCloseButtonInRect:closeRect];
    } else {
        // 悬停时徽标让位给 ×；平时顶行右侧只有徽标。
        [self drawRefreshBadgeForSlot:s right:right top:top];
    }

    // 副行：有 5H / 周 限额的槽保留原来的双段限额条 + 右侧员工昵称；
    // 其余槽画员工人设一句话（套餐 / 登录方式 / 限额细项都在悬停详情里）。
    NSRect planRect = NSMakeRect(x, top + 21.0, right - x, 10.0);
    if (DeskCreditsSlotShowsQuota(s)) {
        [self drawQuotaSubline:s in:NSMakeRect(x, top + 21.0, right - x, kQuotaRowHeight)];
    } else {
        DrawTextIn(CreditsEmployeePersona(s.platform), planRect,
                   Mono(7.8, NSFontWeightMedium),
                   [DeskPaper() colorWithAlphaComponent:off ? 0.55 : 0.88],
                   NO, NSTextAlignmentLeft);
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

    // 5H / 周 双倒计时（方案 B）：主积分行右侧竖排两行，无框、无竖杠、无「剩」、无角标。
    // 实测 6 位积分 + 单位只占到 x+97pt，内容右缘 151.8pt，仍有 45pt 可用。
    // 值右对齐到内容右缘：下行周（琥珀）、上行 5H（青）；颜色区分两行，不再画「周」字。
    // 两行取较宽者统一降级 9→7.5pt，绝不压到积分；两行整体落在积分行内、不碰状态行。
    if (DeskCreditsSlotShowsQuota(s) &&
        (_quotaCountdownText.length || _quotaWeeklyCountdownText.length)) {
        NSFont *bf = MonoDigits(22.0, NSFontWeightBold);
        NSString *bal = s.platform == DeskCreditsPlatformLongCat
            ? DeskLongCatFormatTokens(s.balance) : DeskCreditsFormatPoints(s.balance);
        CGFloat balW = s.balance < 0 ? 0 :
            [bal sizeWithAttributes:CreditsAttrs(bf, DeskPaper(), NO)].width;
        NSFont *uf = Mono(8.0, NSFontWeightMedium);
        CGFloat unitW = [s.unit sizeWithAttributes:CreditsAttrs(uf, DeskPaper(), NO)].width;
        CGFloat avail = right - (x + balW + 4.0 + unitW) - kQuotaCountdownGap;

        NSString *t5 = _quotaCountdownText ?: @"";
        NSString *tw = _quotaWeeklyCountdownText ?: @"";
        // 双行要完整落在积分数字行内（不得下探到 top+56 的状态行），起点压到 9pt 档。
        CGFloat sizes[] = {9.0, 8.5, 8.0, 7.5};
        NSFont *cdFont = MonoDigits(7.5, NSFontWeightBold);
        for (NSInteger i = 0; i < 4; i++) {
            NSFont *f = MonoDigits(sizes[i], NSFontWeightBold);
            CGFloat w5 = [t5 sizeWithAttributes:CreditsAttrs(f, DeskPaper(), NO)].width;
            CGFloat ww = [tw sizeWithAttributes:CreditsAttrs(f, DeskPaper(), NO)].width;
            if (MAX(w5, ww) <= avail) { cdFont = f; break; }
        }
        _quotaCountdownFontSize = cdFont.pointSize;
        CGFloat cdH = cdFont.ascender - cdFont.descender;
        // 关键：块顶锚在积分行上沿（不再按 22pt 大号积分行盒居中，否则周行会下探压到状态行的「已签到」）。
        // 行距 = 字形高 + 0.5pt；9pt 时两行总高 ~22pt，整体落在 top+31..top+53，距状态行留净空。
        CGFloat lineStep = cdH + 0.5;
        CGFloat blockTop = balanceY + 1.0;  // +1pt：避开 slot+38 边界，周行底仍 < slot+63 状态行

        // 上行 5H（青）：保持原有右缘与字号口径，供既有探针断言。
        if (t5.length) {
            CGFloat w = [t5 sizeWithAttributes:CreditsAttrs(cdFont, DeskPaper(), NO)].width;
            [t5 drawAtPoint:NSMakePoint(right - w, blockTop)
                 withAttributes:CreditsAttrs(cdFont, DeskCyan(), NO)];
            _quotaCountdownRect = NSMakeRect(right - w, blockTop, w, cdH);
        }
        // 下行周（琥珀）：只画数字、无「周」字角标；右缘同样贴内容右缘。
        if (tw.length) {
            CGFloat w = [tw sizeWithAttributes:CreditsAttrs(cdFont, DeskPaper(), NO)].width;
            CGFloat wy = blockTop + lineStep;
            [tw drawAtPoint:NSMakePoint(right - w, wy)
                 withAttributes:CreditsAttrs(cdFont, CreditsAmber(), NO)];
            _quotaWeeklyCountdownRect = NSMakeRect(right - w, wy, w, cdH);
        }
    }

    // 状态行：今日结果 + 上次日期 + 右侧签到胶囊
    CGFloat statusY = top + kStatusRowTop;
    NSFont *statusFont = [NSFont systemFontOfSize:9.5 weight:NSFontWeightSemibold];
    NSColor *statusTextColor = off ? DeskMuted() : statusColor;
    // 有 72h 能力的平台即使 N=0 也占状态行右侧；LongCat 原本不显示日期位，
    // 现在同样显示 72h N（底栏的「当前/待用」不动）。
    BOOL showEvent = CreditsLastEventVisible(s) || CreditsSlotExpiringText(s).length > 0;
    NSString *finalEventText = showEvent ? CreditsSlotEventText(s) : nil;
    NSString *eventText = finalEventText;
    BOOL introActive = NO;
    if (finalEventText && DeskCreditsSlotHasExpiring(s)
        && _expiryIntroPlatform == (NSInteger)s.platform && _expiryIntroFrac < 1.0) {
        // 首次出现时数字滚一遍并淡入；宽度仍按最终文案算，文字不会左右漂移。
        double shown = round(s.expiring3dAmount * _expiryIntroFrac);
        NSString *shownText = s.platform == DeskCreditsPlatformLongCat
            ? DeskLongCatFormatTokens(shown) : DeskCreditsFormatPoints(shown);
        eventText = [NSString stringWithFormat:@"72h %@", shownText];
        introActive = YES;
    }
    NSFont *eventFont = Mono(8.0, NSFontWeightSemibold);
    // N>0 琥珀告警；N=0 常驻但退后（暗灰）；没有 72h 能力的平台仍是纸色「上次」。
    NSColor *eventColor = [DeskPaper() colorWithAlphaComponent:0.90];
    if (DeskCreditsSlotHasExpiring(s)) eventColor = CreditsAmber();
    else if (DeskPlatformHas72h(s.platform) && CreditsSlotExpiringText(s).length)
        eventColor = [DeskPaper() colorWithAlphaComponent:0.46];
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
            // 状态文案太长时先缩：有 72h 能力的平台缩成纯金额（含 0），
            // 其余平台把「上次 11/10」缩成「11/10」。
            NSString *shortEvent = CreditsSlotExpiringText(s).length
                ? (s.platform == DeskCreditsPlatformLongCat
                    ? DeskLongCatFormatTokens(MAX(0, s.expiring3dAmount))
                    : DeskCreditsFormatPoints(MAX(0, s.expiring3dAmount)))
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

    // 底部：已接入槽用记录行 + 记录尺替代原来的 1pt 分隔线。
    // y 锚在卡顶（不是卡底）：卡底新增区让卡高从 114 长到 156，现有六行必须原地不动。
    CGFloat footY = NSMinY(tile) + kFootTop;
    if (off) {
        [[DeskCyan() colorWithAlphaComponent:0.08] setFill];
        NSRectFill(NSMakeRect(x, footY - 5.0, right - x, 1.0));
    } else {
        [self drawRecord:s atX:x right:right top:footY - 19.0];
        [self drawStaminaBar:s atX:x right:right top:footY - 7.0];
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
    [self drawExecBlockForPlatform:s.platform tile:tile x:x right:right];
    // 执行中卡框巡光画在最后（盖在墨底与内容之上，只描边框；琥珀告警占用的槽在函数内让位）。
    [self drawExecPatrolForSlot:s in:tile];
}

#pragma mark - 卡底新增区：执行状态 + 今日 token

// 阶段形态只换形状、不占颜色：颜色留给状态（青 = 在跑，琥珀 = 等你回复）。
// 执行中（e.executing）时按阶段动：思考三点波浪 / 工具环旋转 / 输出竖条脉冲 / 进程点光晕呼吸；
// 非执行态保持静态（等你回复 / 空闲 / 未运行不亮动效）。相位用共享的 _execTime（20fps 量化）。
- (void)drawExecIndicator:(DeskExecStatus *)e at:(NSPoint)p {
    BOOL live = ExecStatusIsLive(e);
    double t = _execTime;
    switch (e.phase) {
        case DeskExecPhaseThink: {
            for (NSInteger i = 0; i < 3; i++) {
                CGFloat alpha = 0.95, d = 3.0;
                if (live) {
                    double w = ExecCosWave(t - i * kExecThinkStagger, kExecThinkPeriod);
                    alpha = 0.3 + 0.7 * w;
                    d = 3.0 * (0.78 + 0.40 * w);
                }
                NSRect r = NSMakeRect(p.x + i * 4.5 + (3.0 - d) / 2.0,
                                      p.y + 4.5 + (3.0 - d) / 2.0, d, d);
                [[DeskCyan() colorWithAlphaComponent:alpha] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:r] fill];
            }
            break;
        }
        case DeskExecPhaseTool: {
            // 缺口圆环：缺口在右上，和「输出中」的实心竖条一眼分开。执行中 1.6s 转一圈。
            CGFloat rot = live ? 360.0 * ExecFrac(t / kExecToolSpinPeriod) : 0.0;
            NSBezierPath *arc = [NSBezierPath bezierPath];
            [arc appendBezierPathWithArcWithCenter:NSMakePoint(p.x + 6.0, p.y + 6.0)
                                            radius:4.8 startAngle:20.0 + rot endAngle:290.0 + rot clockwise:NO];
            arc.lineWidth = 1.5;
            [DeskCyan() setStroke];
            [arc stroke];
            break;
        }
        case DeskExecPhaseOut: {
            // 输出中：0.9s 呼吸（透明度 .5→1，高度 55%→100%，底对齐）。
            CGFloat alpha = 1.0, h = 10.0;
            if (live) {
                double w = ExecCosWave(t, kExecOutPeriod);
                alpha = 0.5 + 0.5 * w;
                h = 10.0 * (0.55 + 0.45 * w);
            }
            [[DeskCyan() colorWithAlphaComponent:alpha] setFill];
            NSRectFill(NSMakeRect(p.x + 2.5, p.y + 1.0 + (10.0 - h), 7.0, h));
            break;
        }
        case DeskExecPhaseWait: {
            [CreditsAmber() setFill];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x + 3.0, p.y + 3.0, 6.0, 6.0)] fill];
            break;
        }
        case DeskExecPhaseRunning: {
            // 进程级只有「进程开着」这一条事实：空心点表示没有执行数据。
            // 实心形态只留给真阶段（MiniMax）与会话级（WorkBuddy），不能让人误读成在跑任务。
            // 执行中（active）：2.4s 光晕呼吸，不旋转、不扩展形态 —— 证据只到「活跃」，动效止于「呼吸」。
            CGFloat alpha = 1.0, halo = 0.0;
            if (live) {
                double w = ExecCosWave(t, kExecDotPulsePeriod);
                alpha = 0.65 + 0.35 * w;
                halo = 0.25 * w;
            }
            if (halo > 0.01) {
                [[DeskCyan() colorWithAlphaComponent:halo] setFill];
                [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x + 1.0, p.y + 1.0, 10.0, 10.0)] fill];
            }
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(p.x + 3.5, p.y + 3.5, 5.0, 5.0)];
            ring.lineWidth = 1.2;
            [[DeskCyan() colorWithAlphaComponent:alpha] setStroke];
            [ring stroke];
            break;
        }
        default: {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:
                NSMakeRect(p.x + 3.5, p.y + 3.5, 5.0, 5.0)];
            ring.lineWidth = 1.2;
            [[DeskMuted() colorWithAlphaComponent:0.55] setStroke];
            [ring stroke];
            break;
        }
    }
}

// 会话级：上下文占用环。70% 转琥珀、90% 转红，与活动监视器的分档同口径。
// 执行中（live）：2.2s 外发光呼吸（不改圆弧比例、不旋转），表示会话在活跃。
- (void)drawExecContextRing:(double)ratio at:(NSPoint)p executing:(BOOL)live {
    double w = live ? ExecCosWave(_execTime, kExecRingPulsePeriod) : 0.0;
    CGFloat opacity = live ? (0.8 + 0.2 * w) : 1.0;
    NSBezierPath *track = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(p.x + 1.0, p.y + 1.0, 10.0, 10.0)];
    track.lineWidth = 2.0;
    [[DeskMuted() colorWithAlphaComponent:0.26 * opacity] setStroke];
    [track stroke];
    if (ratio <= 0) return;
    NSColor *c = ratio >= 0.9 ? CreditsRed() : (ratio >= 0.7 ? CreditsAmber() : DeskCyan());
    if (live && w > 0.01) {
        NSBezierPath *glow = [NSBezierPath bezierPath];
        [glow appendBezierPathWithArcWithCenter:NSMakePoint(p.x + 6.0, p.y + 6.0)
                                         radius:4.0 startAngle:90.0
                                       endAngle:90.0 - 360.0 * MIN(1.0, ratio) clockwise:YES];
        glow.lineWidth = 4.2;
        glow.lineCapStyle = NSLineCapStyleRound;
        [[c colorWithAlphaComponent:0.28 * w] setStroke];
        [glow stroke];
    }
    NSBezierPath *arc = [NSBezierPath bezierPath];
    [arc appendBezierPathWithArcWithCenter:NSMakePoint(p.x + 6.0, p.y + 6.0)
                                    radius:4.0 startAngle:90.0
                                  endAngle:90.0 - 360.0 * MIN(1.0, ratio) clockwise:YES];
    arc.lineWidth = 2.0;
    arc.lineCapStyle = NSLineCapStyleRound;
    [[c colorWithAlphaComponent:opacity] setStroke];
    [arc stroke];
}

- (void)drawExecBarsOn:(BOOL)on at:(NSPoint)p {
    // 三格小柱（token 行图标）：用量语义，与执行行的阶段形态区分。
    // 12x12 框内水平居中，8pt 高、底部对齐；拿不到时整组退到 24%。
    const CGFloat heights[3] = {4.0, 8.0, 6.0};
    const CGFloat bw = 2.5, gap = 1.5;
    CGFloat x0 = p.x + (12.0 - (3.0 * bw + 2.0 * gap)) / 2.0;
    CGFloat baseline = p.y + 10.0;
    for (NSInteger i = 0; i < 3; i++) {
        NSColor *c = on
            ? (i < 2 ? DeskCyan() : [DeskMuted() colorWithAlphaComponent:0.40])
            : [DeskMuted() colorWithAlphaComponent:0.24];
        [c setFill];
        NSRectFill(NSMakeRect(x0 + i * (bw + gap), baseline - heights[i], bw, heights[i]));
    }
}

// 方案 A：三列网格。两行同构 —— 图标列 12pt（x）· 文字列（x+17）· 右对齐值列。
// 执行行：阶段形态 + 文案（工具名合并同字号）+ 计时/占用%/活跃时刻。
// token 行：三格小柱 + 「今日 数字」+ 「缓存读 N」；拿不到时整行退到 34%，值列留空。
- (void)drawExecBlockForPlatform:(DeskCreditsPlatform)platform
                            tile:(NSRect)tile
                               x:(CGFloat)x
                           right:(CGFloat)right {
    NSInteger vi = [self visibleIndexOfPlatform:platform];
    DeskExecStatus *e = self.execMap[@(platform)];
    CGFloat base = NSMinY(tile);
    DeskCreditsSlot *slot = [self.center slotForPlatform:platform];
    BOOL live = ExecStatusIsLive(e);
    // 同槽被琥珀告警呼吸占用时，巡光退到执行区发丝线流光（不抢卡框）。静态底图捕获时不画动态段。
    BOOL sepFlow = (live && !_layoutAnimating && !_execCaptureStatic
                    && [self slotShowsAmberAlert:slot]);

    // 发丝线：左端有锚点、向右渐隐，不抢右对齐值列。
    NSRect sepRect = NSMakeRect(x, base + kExecSepTop, right - x, 1.0);
    NSGradient *sep = [[NSGradient alloc] initWithColorsAndLocations:
        [DeskCyan() colorWithAlphaComponent:0.20], 0.0,
        [DeskCyan() colorWithAlphaComponent:0.07], 0.7,
        [DeskCyan() colorWithAlphaComponent:0.03], 1.0, nil];
    [sep drawInRect:sepRect angle:0.0];
    if (sepFlow) [self drawExecSepFlowInRect:sepRect];
    const CGFloat kValGap = 6.0;
    const CGFloat kTextX = x + 17.0;
    NSFont *textFont = [NSFont systemFontOfSize:10.0 weight:NSFontWeightMedium];
    NSFont *rightFont = Mono(9.0, NSFontWeightMedium);
    CGFloat textH = textFont.ascender - textFont.descender;
    CGFloat rightH = rightFont.ascender - rightFont.descender;
    NSColor *faint = [DeskPaper() colorWithAlphaComponent:0.34];

    // —— 执行状态行 ——
    CGFloat ey = base + kExecRowTop;
    CGFloat indY = ey + (kExecRowHeight - 12.0) / 2.0;
    CGFloat ty = ey + MAX(0.0, (kExecRowHeight - textH) / 2.0);
    CGFloat ry = ey + MAX(0.0, (kExecRowHeight - rightH) / 2.0);

    if (!e || e.evidence == DeskExecEvidenceNone) {
        // 拿不到：空心点 + 「看不到在干嘛」+ 右侧「—」，都退到 34%，不画空条。
        NSString *noneLine = CreditsEmployeeExecLine(nil);
        [self drawExecIndicator:nil at:NSMakePoint(x, indY)];
        DrawTextIn(noneLine, NSMakeRect(kTextX, ty, MAX(0.0, right - kTextX - 4.0), kExecRowHeight),
                   textFont, faint, NO, NSTextAlignmentLeft);
        NSDictionary *va = CreditsAttrs(rightFont, faint, NO);
        CGFloat dw = [@"—" sizeWithAttributes:va].width;
        [@"—" drawAtPoint:NSMakePoint(right - dw, ry) withAttributes:va];
        if (vi >= 0) {
            _execProbeText[vi] = noneLine;
            _execProbeDetail[vi] = @"";
            _execProbeRight[vi] = @"—";
            _execProbeRect[vi] = NSMakeRect(x, ey, right - x, kExecRowHeight);
        }
    } else {
        // 静态底图捕获时，执行中的指示器不烘进底图（由每帧叠加层画，保相位动画）。
        BOOL skipIndicator = _execCaptureStatic && live;
        if (!skipIndicator) {
            if (e.evidence == DeskExecEvidenceSession && e.contextRatio >= 0) {
                [self drawExecContextRing:e.contextRatio at:NSMakePoint(x, indY) executing:live];
            } else {
                [self drawExecIndicator:e at:NSMakePoint(x, indY)];
            }
        }

        NSString *rt = e.rightText.length ? e.rightText : @"";
        // 秒表：执行中每秒跳 1 次（基准 = execMap 更新时的 elapsed，按动效时钟漂移）。
        // 静态底图捕获时不把旧秒数烘进底图（由每帧叠加层画当前秒数），但宽度仍按同一格式预留：
        // 否则长工具名会画满整行，被叠加层的时间压住。
        BOOL liveStopwatch = (live && e.evidence == DeskExecEvidenceCall && e.elapsed >= 0);
        BOOL deferRightTime = _execCaptureStatic && liveStopwatch;
        if (liveStopwatch) {
            rt = [DeskExecSampler formatElapsed:
                e.elapsed + MAX(0.0, _execTime - _execElapsedAnchor)];
        }
        NSColor *rc = [DeskPaper() colorWithAlphaComponent:0.90];
        if (e.evidence == DeskExecEvidenceSession && e.contextRatio >= 0.9) rc = CreditsRed();
        else if (e.evidence == DeskExecEvidenceSession && e.contextRatio >= 0.7) rc = CreditsAmber();
        NSDictionary *ra = CreditsAttrs(rightFont, rc, NO);
        CGFloat rw = rt.length ? [rt sizeWithAttributes:ra].width : 0.0;
        CGFloat avail = MAX(0.0, right - kTextX - (rw > 0 ? rw + kValGap : 0.0));

        NSColor *textColor = (e.phase == DeskExecPhaseWait) ? CreditsAmber() : DeskPaper();
        NSString *text = CreditsEmployeeExecLine(e);
        NSString *detail = e.detail.length ? e.detail : @"";
        // 第一人称台词：工具名并进同一行（工具调用 → 「在干：调工具 bash」）。
        // 工具名太长时退成紧凑写法「在干：shell:run」，仍放不下再由 DrawTextIn 尾部截断。
        BOOL showDetail = detail.length && e.executing && e.phase == DeskExecPhaseTool;
        NSString *full = text;
        if (showDetail) {
            NSString *withVerb = [text stringByAppendingFormat:@" %@", detail];
            NSDictionary *fa = CreditsAttrs(textFont, textColor, NO);
            if ([withVerb sizeWithAttributes:fa].width <= avail) {
                full = withVerb;
            } else {
                NSString *compact = [@"在干：" stringByAppendingString:detail];
                full = ([compact sizeWithAttributes:fa].width <= avail) ? compact : withVerb;
            }
        }
        DrawTextIn(full, NSMakeRect(kTextX, ty, avail, kExecRowHeight),
                   textFont, textColor, NO, NSTextAlignmentLeft);
        if (rw > 0 && !deferRightTime) [rt drawAtPoint:NSMakePoint(right - rw, ry) withAttributes:ra];
        if (vi >= 0) {
            _execProbeText[vi] = text;
            _execProbeDetail[vi] = detail;
            _execProbeRight[vi] = rt;
            _execProbeRect[vi] = NSMakeRect(x, ey, right - x, kExecRowHeight);
        }
    }

    // —— 今日 token 行 ——
    BOOL hasBurn = (e != nil && e.todayBurn >= 0);
    CGFloat ky = base + kTokenRowTop;
    CGFloat kindY = ky + (kTokenRowHeight - 12.0) / 2.0;
    [self drawExecBarsOn:hasBurn at:NSMakePoint(x, kindY)];

    NSFont *kFont = [NSFont systemFontOfSize:9.0 weight:NSFontWeightMedium];
    NSFont *vFont = MonoDigits(10.0, NSFontWeightSemibold);
    CGFloat vH = vFont.ascender - vFont.descender;
    CGFloat vTop = ky + MAX(0.0, (kTokenRowHeight - vH) / 2.0);
    CGFloat kTop = vTop + MAX(0.0, vFont.ascender - kFont.ascender);
    CGFloat trY = ky + MAX(0.0, (kTokenRowHeight - rightH) / 2.0);

    NSDictionary *ka = CreditsAttrs(kFont,
        hasBurn ? [DeskPaper() colorWithAlphaComponent:0.78] : faint, NO);
    [@"今日" drawAtPoint:NSMakePoint(kTextX, kTop) withAttributes:ka];
    CGFloat kw = [@"今日" sizeWithAttributes:ka].width;

    NSString *v = hasBurn ? [DeskExecSampler formatTokens:e.todayBurn] : @"—";
    NSDictionary *va = CreditsAttrs(hasBurn ? vFont : kFont,
        hasBurn ? DeskPaper() : faint, NO);
    [v drawAtPoint:NSMakePoint(kTextX + kw + 4.0, hasBurn ? vTop : kTop) withAttributes:va];

    NSString *tr = (e != nil && e.todayCache > 0)
        ? [NSString stringWithFormat:@"缓存读 %@", [DeskExecSampler formatTokens:e.todayCache]] : @"";
    if (tr.length) {
        NSDictionary *ta = CreditsAttrs(rightFont, [DeskPaper() colorWithAlphaComponent:0.90], NO);
        CGFloat trw = [tr sizeWithAttributes:ta].width;
        [tr drawAtPoint:NSMakePoint(right - trw, trY) withAttributes:ta];
    }
    if (vi >= 0) {
        _tokenProbeText[vi] = v;
        _tokenProbeRight[vi] = tr;
        _tokenProbeRect[vi] = NSMakeRect(x, ky, right - x, kTokenRowHeight);
    }
}

- (NSString *)execTextForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? (_execProbeText[index] ?: @"") : @"";
}

- (NSString *)execDetailTextForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? (_execProbeDetail[index] ?: @"") : @"";
}

- (NSString *)execRightTextForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? (_execProbeRight[index] ?: @"") : @"";
}

- (NSString *)tokenTextForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? (_tokenProbeText[index] ?: @"") : @"";
}

- (NSString *)tokenRightTextForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? (_tokenProbeRight[index] ?: @"") : @"";
}

- (NSRect)execRectForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? _execProbeRect[index] : NSZeroRect;
}

- (NSRect)tokenRectForVerify:(NSInteger)index {
    return (index >= 0 && index < 6) ? _tokenProbeRect[index] : NSZeroRect;
}

#pragma mark - 拖动 / 点击

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger idx = [self slotIndexAtPoint:p];
    _pressSlot = idx;
    DeskCreditsSlot *pressed = [self slotAtVisibleIndex:idx];
    BOOL valid = (pressed != nil);
    _pressOpen = (valid && NSPointInRect(p, [self openRectForVerify:idx]));
    _pressPill = (valid && !_pressOpen
                  && NSPointInRect(p, [self pillRectForVerify:idx])
                  && PillActionable(pressed));
    if (event.clickCount == 2 && valid) {
        DeskCreditsPlatform platform = pressed.platform;
        BOOL open = _pressOpen;
        BOOL pill = _pressPill;
        _pressSlot = -1;
        _pressOpen = NO;
        _pressPill = NO;
        _dragging = NO;
        if (open) {
            if (self.onSlotHide) self.onSlotHide(platform);   // 右上角 ×：隐藏该卡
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
    DeskCreditsSlot *pressed = [self slotAtVisibleIndex:idx];
    if (pressed) {
        DeskCreditsPlatform platform = pressed.platform;
        if (open) {
            if (self.onSlotHide) self.onSlotHide(platform);
        } else if (pill) {
            if (self.onSlotCheckNow) self.onSlotCheckNow(platform);
        } else if (self.onSlotActivate) {
            self.onSlotActivate(platform);
        }
    }
}

@end
