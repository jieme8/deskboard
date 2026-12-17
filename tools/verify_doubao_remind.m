// 豆包未签到提醒：纯函数判定 / 三档时点 / 去重跨天 / 静默窗 / 签到态推断 / 卡面脉冲有限时长。
// 不联网、不碰真实凭据、不读真实账本；北京时间用固定 epoch 喂样本。
// 用法：verify_doubao_remind <项目根目录>（参数仅为兼容其它工具，本工具不读文件）
#import <AppKit/AppKit.h>
#import <math.h>
#import "credits.h"
#import "doubao_credits.h"
#import "workbuddy_credits.h"
#import "trae_credits.h"
#import "credits_view.h"

static int gFailures = 0;
static int gTotal = 0;
static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    gTotal++;
    printf("%s %s\n", ok ? "✓" : "✗", msg.UTF8String);
    if (!ok) gFailures++;
}

// 离屏渲染一张卡（背景与 preview 工具同色），给像素级断言用。
static NSBitmapImageRep *RenderRep(DeskCreditsView *v, NSInteger scale) {
    NSSize s = v.bounds.size;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        [[NSColor colorWithSRGBRed:0.05 green:0.07 blue:0.12 alpha:1] setFill];
        NSRectFill(r);
        [v drawRect:v.bounds];
        return YES;
    }];
    return [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
}

static BOOL SameColor(NSColor *a, NSColor *b) {
    if (!a || !b) return NO;
    return fabs(a.redComponent - b.redComponent) < 0.02 &&
           fabs(a.greenComponent - b.greenComponent) < 0.02 &&
           fabs(a.blueComponent - b.blueComponent) < 0.02;
}

// 北京时 yyyy-MM-dd hh:mm → epoch。UTC+8 整时区，用 GMT+8 日历反算，稳。
static NSTimeInterval BJ(NSInteger y, NSInteger mo, NSInteger d, NSInteger h, NSInteger mi) {
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:8 * 3600];
    NSDateComponents *c = [NSDateComponents new];
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = 0;
    return [[cal dateFromComponents:c] timeIntervalSince1970];
}

// 网页版真实快照：签到字段全部缺失（todayBonus=-1 / checkedInToday=NO 是默认值，不是信号）。
static DeskDoubaoSnapshot *ReadySnap(BOOL checkedIn, NSInteger bonus) {
    DeskDoubaoSnapshot *s = [DeskDoubaoSnapshot new];
    s.phase = DeskDoubaoPhaseReady;
    s.hasSession = YES;
    s.balance = 3856;
    s.planLine = @"免费体验 · 浏览器登录";
    s.checkedInToday = checkedIn;
    s.todayBonus = bonus;
    s.streakCount = -1;
    return s;
}

// 2026-12-15 真机抓到的 quota/summary 响应（节选关键结构），用于验证真实字段解析。
static NSDictionary *RealSummaryJSON(void) {
    return @{
        @"code": @0,
        @"data": @{
            @"current_subscription": @{@"display": @{@"short_name": @"免费体验"}},
            @"quota_remaining_amount": @"3,856",
            @"incentive_quota_section": @{
                @"window_limit_groups": @[@{
                    @"feature_group": @"doubao_activity_reward_quota",
                    @"feature_group_name": @"活动赠送额度",
                    @"window_limits": @[@{
                        @"end_time": @1798609204208,
                        @"total_amount": @"4,000",
                        @"used_amount": @"144",
                        @"used_percent": @3,
                        @"window_type": @3,
                    }],
                }],
            },
        },
    };
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        (void)argc; (void)argv;
        printf("== 豆包未签提醒 · 三档时点（档位起、当天结束前都有效）==\n");
        NSTimeInterval t0900 = BJ(2026, 12, 14, 9, 0);
        NSTimeInterval t1000 = BJ(2026, 12, 14, 10, 5);
        NSTimeInterval t1100 = BJ(2026, 12, 14, 11, 30);   // 静默窗（11–12 不更新）
        NSTimeInterval t1400 = BJ(2026, 12, 14, 14, 30);
        NSTimeInterval t2030 = BJ(2026, 12, 14, 20, 45);
        NSTimeInterval tLate = BJ(2026, 12, 14, 21, 31);    // 旧实现会永久丢档
        NSTimeInterval tNight = BJ(2026, 12, 14, 23, 0);    // 静默窗

        Say(DeskDoubaoRemindStageAtTime(t0900) == DeskDoubaoRemindStageNone,
            @"09:00 → 还没到最早一档");
        Say(DeskDoubaoRemindStageAtTime(t1000) == DeskDoubaoRemindStage1000,
            @"10:05 → 10:00 档");
        Say(DeskDoubaoRemindStageAtTime(t1100) == DeskDoubaoRemindStage1000,
            @"11:30 → 仍是 10:00 档（不再因过整点而丢档）");
        Say(DeskDoubaoRemindStageAtTime(t1400) == DeskDoubaoRemindStage1400,
            @"14:30 → 14:00 档");
        Say(DeskDoubaoRemindStageAtTime(t2030) == DeskDoubaoRemindStage2030,
            @"20:45 → 20:30 档");
        Say(DeskDoubaoRemindStageAtTime(tLate) == DeskDoubaoRemindStage2030,
            @"21:31 → 仍是 20:30 档（错过整点不再永久丢失）");

        printf("== 判定前置（不再要求 todayBonus>0）==\n");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, 200), t1000), @"未签 + 奖励 200 → 命中");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, -1), t1000),
            @"奖励未知(-1) → 仍然命中（网页版真实快照就是 -1）");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, 0), t1000), @"奖励 0 → 仍然命中");
        Say(!DeskDoubaoShouldRemind(ReadySnap(YES, 200), t1000), @"接口直给已签 → 静默");
        Say(!DeskDoubaoShouldRemind(ReadySnap(NO, 200), t1100), @"11:30 静默窗 → 不报");
        Say(!DeskDoubaoShouldRemind(ReadySnap(NO, 200), tNight), @"23:00 静默窗 → 不报");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, 200), t1400), @"14:30 实际时点 → 命中");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, 200), t2030), @"20:45 实际时点 → 命中（静默窗放行）");
        Say(DeskDoubaoShouldRemind(ReadySnap(NO, 200), tLate), @"21:31 → 命中（补报）");

        DeskDoubaoSnapshot *noSession = ReadySnap(NO, 200); noSession.hasSession = NO;
        Say(!DeskDoubaoShouldRemind(noSession, t1000), @"未登录 → 不报");
        DeskDoubaoSnapshot *stale = ReadySnap(NO, 200); stale.stale = YES;
        Say(!DeskDoubaoShouldRemind(stale, t1000), @"旧快照 → 不报");
        DeskDoubaoSnapshot *auth = ReadySnap(NO, 200); auth.phase = DeskDoubaoPhaseNeedsAuth;
        Say(!DeskDoubaoShouldRemind(auth, t1000), @"登录过期 → 不报");

        printf("== 签到态推断：手动标记 ==\n");
        DeskDoubaoSnapshot *m = ReadySnap(NO, -1);
        Say(!DeskDoubaoIsCheckedInToday(m, t1000), @"初始：今天未签");
        DeskDoubaoMarkManualCheckIn(m, t1000);
        Say(DeskDoubaoIsCheckedInToday(m, t1000), @"手动标记后 → 今天已签");
        Say(!DeskDoubaoShouldRemind(m, t1000), @"手动标记后 → 不再提醒");
        Say(!DeskDoubaoIsCheckedInToday(m, BJ(2026, 12, 15, 10, 5)), @"跨天 → 手动标记自动失效");

        printf("== 签到态推断：活动赠送额度日内增长 ==\n");
        DeskDoubaoSnapshot *r = ReadySnap(NO, -1);
        DeskDoubaoObserveRewardTotal(r, 4000, t0900);
        Say(r.rewardTotal == 4000 && r.rewardBaseTotal == 4000 && !r.rewardSeenGrowth,
            @"当日首次观测：写基线 4000，未判已签");
        Say(!DeskDoubaoIsCheckedInToday(r, t1000), @"基线未变 → 仍判未签");
        DeskDoubaoObserveRewardTotal(r, 4200, t1000);
        Say(r.rewardSeenGrowth, @"总额 4000 → 4200：判定今天签过");
        Say(DeskDoubaoIsCheckedInToday(r, t1000), @"增长后 → 今天已签");
        Say(!DeskDoubaoShouldRemind(r, t1000), @"增长后 → 不再提醒");
        // 赠送额度 30 天过期会让总额下降，下降不能当成「今天签过」。
        DeskDoubaoSnapshot *fall = ReadySnap(NO, -1);
        DeskDoubaoObserveRewardTotal(fall, 4000, t0900);
        DeskDoubaoObserveRewardTotal(fall, 3800, t1000);
        Say(!fall.rewardSeenGrowth && !DeskDoubaoIsCheckedInToday(fall, t1000),
            @"总额下降（过期）→ 不误判为已签");
        // 跨天：昨天的增长不能算今天。
        DeskDoubaoSnapshot *cross = ReadySnap(NO, -1);
        DeskDoubaoObserveRewardTotal(cross, 4000, BJ(2026, 12, 13, 10, 0));
        DeskDoubaoObserveRewardTotal(cross, 4200, BJ(2026, 12, 13, 10, 30));
        Say(cross.rewardSeenGrowth, @"12-13 观测到增长");
        Say(!DeskDoubaoIsCheckedInToday(cross, BJ(2026, 12, 14, 10, 5)),
            @"跨天后昨天的增长不算今天已签");

        printf("== 真实 quota/summary 解析（无签到字段）==\n");
        DeskDoubaoSnapshot *real = [DeskDoubaoSnapshot new];
        NSError *err = nil;
        BOOL ok = DeskDoubaoApplySummary(real, RealSummaryJSON(), t1000, &err);
        Say(ok && real.phase == DeskDoubaoPhaseReady, @"真实响应解析成功");
        Say(real.balance == 3856, @"quota_remaining_amount \"3,856\" → 3856（去千分位）");
        Say(real.rewardTotal == 4000, @"按 feature_group 取到活动赠送额度 total_amount=4000");
        Say(real.rewardBaseTotal == 4000 && !real.rewardSeenGrowth, @"首次观测只写基线，不判已签");
        Say(!DeskDoubaoIsCheckedInToday(real, t1000), @"无签到字段 → 判未签（这是要提醒的真实场景）");
        Say(DeskDoubaoShouldRemind(real, t1000), @"真机同款快照 → 提醒命中（修复回归点）");

        printf("== 去重 / 跨天 ==\n");
        DeskDoubaoSnapshot *s = ReadySnap(NO, -1);
        DeskDoubaoMarkReminded(s, DeskDoubaoRemindStage1000, t1000);
        Say([s.remindDayKey isEqualToString:DeskCreditsDayKey(t1000)] && s.remindFiredMask == 1,
            @"标记 10:00 档：写 dayKey + mask=1");
        Say(!DeskDoubaoShouldRemind(s, t1000), @"同档当日不重复");
        Say(!DeskDoubaoShouldRemind(s, t1100), @"同档跨过整点仍不重复");
        Say(DeskDoubaoShouldRemind(s, t1400), @"同一天 14:00 档独立命中");
        DeskDoubaoMarkReminded(s, DeskDoubaoRemindStage1400, t1400);
        Say(s.remindFiredMask == 3, @"两档累加 mask=3");

        NSTimeInterval tNextDay = BJ(2026, 12, 15, 10, 5);
        Say(DeskDoubaoShouldRemind(s, tNextDay), @"跨天自动重置 → 次日 10:00 可再报");
        DeskDoubaoMarkReminded(s, DeskDoubaoRemindStage1000, tNextDay);
        Say(s.remindFiredMask == 1 && [s.remindDayKey isEqualToString:DeskCreditsDayKey(tNextDay)],
            @"跨天标记覆盖旧掩码（不是累加）");

        printf("== 快照持久化往返 ==\n");
        DeskDoubaoSnapshot *round = ReadySnap(NO, -1);
        DeskDoubaoMarkReminded(round, DeskDoubaoRemindStage2030, t2030);
        DeskDoubaoObserveRewardTotal(round, 4000, t0900);
        DeskDoubaoMarkManualCheckIn(round, t2030);
        NSDictionary *d = [round dictionaryRepresentation];
        DeskDoubaoSnapshot *back = [DeskDoubaoSnapshot snapshotWithDictionary:d];
        Say([back.remindDayKey isEqualToString:round.remindDayKey] &&
            back.remindFiredMask == round.remindFiredMask,
            @"remindDayKey / firedMask 随快照往返不丢");
        Say(back.rewardTotal == round.rewardTotal && back.rewardBaseTotal == round.rewardBaseTotal &&
            [back.rewardDayKey isEqualToString:round.rewardDayKey],
            @"活动额度基线 / dayKey 随快照往返不丢");
        Say([back.manualCheckInDayKey isEqualToString:round.manualCheckInDayKey],
            @"手动签到标记随快照往返不丢");
        Say(DeskDoubaoIsCheckedInToday(back, t2030), @"读回后手动标记仍生效");
        DeskDoubaoSnapshot *back2 = [DeskDoubaoSnapshot snapshotWithDictionary:d];
        back2.manualCheckInDayKey = @"";
        Say(!DeskDoubaoShouldRemind(back2, t2030), @"读回的快照仍受去重保护");

        printf("== 卡面提醒态（纯绘制）==\n");
        DeskDoubaoSnapshot *unsignedSnap = ReadySnap(NO, -1);   // 真机同款：奖励未知
        DeskCreditsSnapshot *emptyMiniMax = [DeskCreditsSnapshot new];
        DeskCreditsCenterSnapshot *center =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:nil longcat:nil doubao:unsignedSnap];
        DeskCreditsSlot *slot = [center slotForPlatform:DeskCreditsPlatformDoubao];
        Say(slot.kind == DeskCreditsSlotKindPending, @"未签 → 豆包槽切 Pending（琥珀）");
        Say([slot.statusText isEqualToString:@"今日未签 · 去签到"],
            @"状态行文案：今日未签 · 去签到（奖励未知时不编数字）");
        Say([slot.footerText isEqualToString:@"今日未签 · 3 档提醒"], @"底栏文案：今日未签 · 3 档提醒");

        DeskDoubaoSnapshot *bonusSnap = ReadySnap(NO, 200);
        DeskCreditsCenterSnapshot *centerB =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:nil longcat:nil doubao:bonusSnap];
        Say([[centerB slotForPlatform:DeskCreditsPlatformDoubao].statusText
                isEqualToString:@"今日未签 +200"], @"接口真给奖励时仍显示 +N");

        DeskDoubaoSnapshot *signedSnap = ReadySnap(YES, 200);
        DeskCreditsCenterSnapshot *center2 =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:nil longcat:nil doubao:signedSnap];
        DeskCreditsSlot *slot2 = [center2 slotForPlatform:DeskCreditsPlatformDoubao];
        Say(slot2.kind == DeskCreditsSlotKindReady && [slot2.statusText isEqualToString:@"只读额度"],
            @"已签 → 回到原只读额度态，语义不变");

        DeskDoubaoSnapshot *manualSnap = ReadySnap(NO, -1);
        DeskDoubaoMarkManualCheckIn(manualSnap, [NSDate date].timeIntervalSince1970);
        DeskCreditsCenterSnapshot *center3 =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:nil longcat:nil doubao:manualSnap];
        Say([center3 slotForPlatform:DeskCreditsPlatformDoubao].kind == DeskCreditsSlotKindReady,
            @"手动标记已签 → 卡面立刻回到只读额度态");

        printf("== 卡面脉冲有限时长（不恒真）==\n");
        DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:
                              NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [v updateCenter:center];
        [v triggerDoubaoRemindPulse];
        Say([v doubaoRemindPulseActiveForVerify], @"触发后脉冲激活");
        // 60fps 帧表喂 3.1 秒：应到点自动停，且 needsRedraw 随之转假。
        for (int i = 0; i < 190; i++) [v tick:1.0 / 60.0];
        Say(![v doubaoRemindPulseActiveForVerify], @"3 秒后脉冲自动熄灭");
        Say(![v needsRedraw], @"熄灭后 needsRedraw 转假（无 60fps 空转）");

        printf("== 未签常驻呼吸黄框（16 档 / 2.5s 平滑推进，不进 needsRedraw）==\n");
        DeskCreditsView *bv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [bv updateCenter:center];   // center = 真机同款未签快照
        Say(![bv doubaoBreathOnForVerify], @"初始未点亮");
        [bv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say([bv doubaoBreathOnForVerify], @"未签 + 心跳一拍 → 常驻呼吸点亮");
        double p0 = [bv doubaoBreathPhaseForVerify];
        Say(fabs(p0) < 1e-9, @"相位可读且第一拍从 0 起步（%.3f，最暗）", p0);
        // 单步推进必须恰好 1/16 圈：不能像旧 1Hz 心跳那样一拍跳 0.4 圈（50% 亮度突变）。
        [bv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        double p1 = [bv doubaoBreathPhaseForVerify];
        Say(fabs(p1 - 1.0 / 16.0) < 1e-9,
            @"单步推进 1/16 圈（%.4f，与到期紧急档同一档位步长）", p1);
        // 再连喂 15 拍走完一整圈：16 档 × 步长 = 2.5s 周期（与到期紧急档同周期）。
        double last = p1;
        NSInteger wraps = 0;
        for (int i = 0; i < 15; i++) {
            [bv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
            double p = [bv doubaoBreathPhaseForVerify];
            if (p < last) wraps++;
            last = p;
        }
        Say(wraps == 1 && fabs(last) < 1e-9, @"16 个档位步长走完一圈（2.5s 周期）");
        // 能耗红线：常驻呼吸期间 needsRedraw 必须恒假，60fps 帧表不被叫醒。
        Say(![bv needsRedraw], @"常驻呼吸期间 needsRedraw 恒假（60fps 帧表保持停表）");
        // 喂 60fps 帧表 200 拍也不该把呼吸拖起来：tick 不推进呼吸相位。
        double beforeTick = [bv doubaoBreathPhaseForVerify];
        for (int i = 0; i < 200; i++) [bv tick:1.0 / 60.0];
        Say(fabs([bv doubaoBreathPhaseForVerify] - beforeTick) < 1e-9,
            @"60fps tick 不推进呼吸相位（只由独立档位定时器驱动）");
        Say(![bv needsRedraw], @"喂完 200 拍帧表后 needsRedraw 仍为假");

        // 已签 / 未登录 / 隐藏：呼吸必须自动收光。
        DeskCreditsView *sv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [sv updateCenter:center2];   // center2 = 已签快照
        [sv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say(![sv doubaoBreathOnForVerify], @"已签 → 心跳不点亮呼吸");
        DeskCreditsView *mv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [mv updateCenter:center];
        [mv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say([mv doubaoBreathOnForVerify], @"未签 → 点亮");
        [mv setHiddenPlatformMaskNoAnimation:0x20];   // 只藏豆包槽（platform 5），其余 5 槽保留
        [mv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say(![mv doubaoBreathOnForVerify], @"豆包槽隐藏 → 呼吸自动收光");
        // 未登录（Unconnected）同样不该亮。
        DeskDoubaoSnapshot *noSess = [DeskDoubaoSnapshot new];
        DeskCreditsCenterSnapshot *centerNoSess =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:nil longcat:nil doubao:noSess];
        DeskCreditsView *nv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [nv updateCenter:centerNoSess];
        [nv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say(![nv doubaoBreathOnForVerify], @"未登录 → 不点亮呼吸");
        // 提醒开关关掉：main 会改调 stopDoubaoBreath，必须把光擦干净。
        [bv stopDoubaoBreath];
        Say(![bv doubaoBreathOnForVerify], @"stopDoubaoBreath → 收光");
        Say([bv doubaoBreathPhaseForVerify] < 0, @"收光后相位探针返回 -1");
        [bv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        Say([bv doubaoBreathOnForVerify], @"重新开启 → 再次点亮");

        printf("== 常驻呼吸不污染到期告警探针 ==\n");
        DeskCreditsView *pv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [pv updateCenter:center];
        [pv setDoubaoBreathPhaseForVerify:0.5];
        [pv drawRect:pv.bounds];
        Say([pv expiryHaloLayerCountForVerify] == 0,
            @"常驻呼吸不写到期光影层探针（到期系统不被污染）");
        Say(![pv expiryLampHasSpecularForVerify],
            @"常驻呼吸不写到期灯芯高光探针");

        printf("== 发光风格统一：到期告警与豆包未签呼吸同相位逐像素一致 ==\n");
        // 2026-12-15 先生反馈「豆包的发光和别的卡片不一致」。现在两套走同一个
        // drawGlowBreathInRect:，这里用像素把「一致」钉死：同相位下边框 / 外晕采样点必须同色。
        NSTimeInterval gNow = [NSDate date].timeIntervalSince1970;
        DeskWorkbuddySnapshot *wb = [DeskWorkbuddySnapshot new];
        wb.hasToken = YES;
        wb.host = @"www.codebuddy.cn";
        wb.phase = DeskWorkbuddyPhaseReady;
        wb.hasStatus = YES;
        wb.activityEnabled = YES;
        wb.balance = 1900;
        wb.expiring3dAmount = 400;
        wb.expiring3dNearestAt = gNow + 12 * 3600;   // 紧急档（≤24h）
        wb.lastSyncAt = gNow;
        DeskCreditsCenterSnapshot *wbCenter =
            [DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                               workbuddy:wb longcat:nil doubao:nil];
        // 两张卡各只留一个可见槽 → 槽位几何完全相同，采样点可以一一对应。
        DeskCreditsView *ev2 = [[DeskCreditsView alloc] initWithFrame:
                                NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [ev2 updateCenter:wbCenter];
        [ev2 setHiddenPlatformMaskNoAnimation:0x3B];   // 只留 WorkBuddy（bit2）
        [ev2 setExpiryAnimationForVerify:0.5 urgency:2];
        DeskCreditsView *ev1 = [[DeskCreditsView alloc] initWithFrame:
                                NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [ev1 updateCenter:wbCenter];
        [ev1 setHiddenPlatformMaskNoAnimation:0x3B];
        [ev1 setExpiryAnimationForVerify:0.5 urgency:1];   // 常规档：外观也必须一致
        DeskCreditsView *dv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [dv updateCenter:center];
        [dv setHiddenPlatformMaskNoAnimation:0x1F];    // 只留豆包（bit5）
        [dv setDoubaoBreathPhaseForVerify:0.5];

        NSRect sr = [ev2 slotRectForVerify:0];
        Say(NSEqualRects(sr, [dv slotRectForVerify:0]) && NSWidth(sr) > 0,
            @"两卡槽位几何一致（%.1f×%.1f）", NSWidth(sr), NSHeight(sr));
        NSBitmapImageRep *ra2 = RenderRep(ev2, 2);
        NSBitmapImageRep *ra1 = RenderRep(ev1, 2);
        NSBitmapImageRep *rb = RenderRep(dv, 2);
        const CGFloat kProbe[4][2] = {
            {0.5, NSHeight(sr) / 2},          // 左边框中点（1.6pt 描边）
            {-1.0, NSHeight(sr) / 2},         // 左外晕
            {NSWidth(sr) / 2, 0.5},           // 上边框中点
            {NSWidth(sr) / 2, -1.0},          // 上外晕
        };
        NSInteger diffUrgent = 0, diffCalm = 0;
        double maxRed = 0.0;
        for (int i = 0; i < 4; i++) {
            NSInteger px = (NSInteger)llround((NSMinX(sr) + kProbe[i][0]) * 2);
            NSInteger py = (NSInteger)llround((NSMinY(sr) + kProbe[i][1]) * 2);
            NSColor *c2 = [[ra2 colorAtX:px y:py] colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
            NSColor *c1 = [[ra1 colorAtX:px y:py] colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
            NSColor *cb = [[rb colorAtX:px y:py] colorUsingColorSpace:[NSColorSpace sRGBColorSpace]];
            if (!SameColor(c2, cb)) diffUrgent++;
            if (!SameColor(c1, cb)) diffCalm++;
            maxRed = MAX(maxRed, cb.redComponent);
        }
        Say(diffUrgent == 0, @"豆包呼吸 vs 到期紧急档：4 个边框/外晕采样点同色（差异 %ld 处）",
            (long)diffUrgent);
        Say(diffCalm == 0, @"豆包呼吸 vs 到期常规档：外观同样一致（差异 %ld 处，urgency 只影响节奏）",
            (long)diffCalm);
        Say(maxRed > 0.30, @"采样点确实在发光（最大红通道 %.2f，排除「两边都没画」的假一致）", maxRed);

        printf("== 同屏相位对齐：豆包呼吸跟随到期相位（同起同落）==\n");
        DeskCreditsView *av = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [av updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:nil qoder:nil
                                                          workbuddy:wb longcat:nil doubao:unsignedSnap]];
        NSInteger wbIdx = -1, dbIdx = -1;
        for (NSInteger i = 0; i < [av slotCountForVerify]; i++) {
            DeskCreditsPlatform p = [av platformForVerify:i];
            if (p == DeskCreditsPlatformWorkBuddy) wbIdx = i;
            if (p == DeskCreditsPlatformDoubao) dbIdx = i;
        }
        Say(wbIdx >= 0 && dbIdx >= 0, @"同屏同时存在到期卡与豆包未签卡（%ld / %ld）",
            (long)wbIdx, (long)dbIdx);
        for (int i = 0; i < 30; i++) [av tick:1.0 / 60.0];   // 推进 0.5s → 到期相位 ≈0.2
        [av heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        double ep = [av expirySheenPhaseForVerify:wbIdx];
        Say(ep > 0 && fabs([av doubaoBreathPhaseForVerify] - ep) < 1e-6,
            @"豆包呼吸相位跟随到期相位（%.3f == %.3f）", [av doubaoBreathPhaseForVerify], ep);
        Say(NSIntersectsRect([av expiryRedrawRect], [av slotRectForVerify:dbIdx]),
            @"豆包槽并入到期重绘区（相位对齐后画面才真的同步）");

        printf("== Trae 到期卡 + 豆包未签卡：不靠心跳采样，逐帧实时同相位 ==\n");
        DeskTraeSnapshot *tr = [DeskTraeSnapshot new];
        tr.phase = DeskTraePhaseReady;
        tr.connected = YES;
        tr.hasStatus = YES;
        tr.enabled = YES;
        tr.checkedIn = NO;
        tr.balance = 3311;
        tr.expiring3dAmount = 11;
        tr.expiring3dNearestAt = gNow + 12 * 3600;   // 紧急档（≤24h）
        tr.lastSyncAt = gNow;
        DeskCreditsView *tv = [[DeskCreditsView alloc] initWithFrame:
                               NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [tv updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:emptyMiniMax trae:tr
                                                               qoder:nil workbuddy:nil
                                                              longcat:nil doubao:unsignedSnap]];
        NSInteger trIdx = -1, tdbIdx = -1;
        for (NSInteger i = 0; i < [tv slotCountForVerify]; i++) {
            DeskCreditsPlatform p = [tv platformForVerify:i];
            if (p == DeskCreditsPlatformTrae) trIdx = i;
            if (p == DeskCreditsPlatformDoubao) tdbIdx = i;
        }
        Say(trIdx >= 0 && tdbIdx >= 0, @"Trae 与豆包同屏且都可见");
        for (int i = 0; i < 30; i++) [tv tick:1.0 / 60.0];
        [tv heartbeatDoubaoBreath:kCreditsDoubaoBreathStepInterval];
        double td0 = [tv doubaoBreathPhaseForVerify];
        double te0 = [tv expirySheenPhaseForVerify:trIdx];
        Say(te0 > 0 && fabs(td0 - te0) < 1e-9, @"首拍相位对齐（%.4f == %.4f）", td0, te0);
        // 关键回归：旧实现只在 1Hz 心跳那一瞬采样 _expiryPhase，两拍之间豆包卡停在旧相位，
        // 看起来一张在平滑呼吸、另一张滞后 0~1 秒且每秒猛跳一大步。
        // 现在绘制直接实时取 _expiryPhase：只推帧表、不调心跳，也必须逐帧零偏差。
        double worst = 0.0;
        for (int i = 0; i < 60; i++) {
            [tv tick:1.0 / 60.0];
            double e = [tv expirySheenPhaseForVerify:trIdx];
            double d = [tv doubaoBreathPhaseForVerify];
            if (e >= 0 && d >= 0) worst = MAX(worst, fabs(d - e));
        }
        Say(worst < 1e-9, @"两拍心跳之间只推帧表：豆包与 Trae 逐帧同相位（最大偏差 %.9f）", worst);
        Say(NSIntersectsRect([tv expiryRedrawRect], [tv slotRectForVerify:tdbIdx]),
            @"Trae 到期重绘区包含豆包槽（每档一起重画）");

        printf("\n%d 项断言，%d 项失败\n", gTotal, gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
