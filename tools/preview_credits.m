// 签到中心离线预览：读 mock/credits_*.json，离屏渲染成 PNG。
// 用法：preview_credits <输出目录> <mock 目录> [放大倍数，默认2] [掠光相位 0~1，默认0.35]
#import <AppKit/AppKit.h>
#import "credits.h"
#import "credits_view.h"
#import "trae_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "backdrop.h"
#import "exec_status.h"

static double gSheenPhase = 0.35;
static NSTimeInterval gBadgeNow = 0;   // 0 = 徽标用真实时间；>0 = 钉住某个时刻（静默态预览用）
static NSTimeInterval gExecTime = -1;  // >=0 = 钉住执行中动效时钟（巡光/指示器/秒表预览）

static NSDictionary *LoadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

static NSRect StandIn(void) {
    NSScreen *sc = [NSScreen mainScreen];
    NSRect vf = sc.visibleFrame;
    return NSMakeRect(vf.origin.x + 16, NSMaxY(vf) - 16 - kCreditsViewHeight,
                      kCreditsViewWidth, kCreditsViewHeight);
}

static void DrawDesktopBehind(NSRect standIn, NSRect dst) {
    NSImage *wp = [[DeskBackdrop shared] imageForRect:standIn blur:13.0 saturation:1.75 brightness:0.05];
    if (wp) {
        [wp drawInRect:dst fromRect:NSZeroRect
             operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        [[NSColor colorWithSRGBRed:0.05 green:0.07 blue:0.12 alpha:1] setFill];
        NSRectFillUsingOperation(dst, NSCompositingOperationSourceOver);
    }
}

static NSImage *Render(DeskCreditsView *v, NSInteger scale) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        DrawDesktopBehind(StandIn(), r);
        [v drawRect:v.bounds];
        return YES;
    }];
}

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:path atomically:YES];
}

static DeskCreditsSnapshot *SignedSnapshot(NSDictionary *status, NSDictionary *balance) {
    DeskCreditsSnapshot *s = [DeskCreditsSnapshot new];
    s.authorized = YES;
    NSError *e = nil;
    DeskCreditsSnapshot *parsed = DeskCreditsSnapshotByApplyingStatus(s, status, &e);
    if (!parsed) {
        fprintf(stderr, "解析签到 fixture 失败：%s\n", e.localizedDescription.UTF8String);
        return s;
    }
    DeskCreditsApplyMembership(parsed, balance, NULL);
    return parsed;
}

static DeskCreditsSnapshot *NeedsAuthSnapshot(DeskCreditsSnapshot *s) {
    DeskCreditsSnapshot *n = [s copy];
    n.authorized = YES;
    n.needsAuth = YES;
    n.lastError = @"登录状态已失效";
    return n;
}

static void RenderOne(NSString *out, NSString *name, DeskCreditsCenterSnapshot *center,
                      NSInteger scale, NSDictionary *execMap) {
    DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
    [v updateCenter:center];
    v.execMap = execMap;
    [v setBadgeNowForVerify:gBadgeNow];
    // 离屏渲染没有帧表：含告警的场景把某一帧的相位钉住，好让静态 PNG 也能看到呼吸光。
    // 紧迫度按实际到期档取（多槽时取最急的一档），否则预览永远只有常规档。
    NSInteger worst = 0;
    for (DeskCreditsSlot *s in center.slots) {
        if (!DeskCreditsSlotHasExpiring(s)) continue;
        NSInteger u = DeskCreditsExpiryUrgency(s, [NSDate date].timeIntervalSince1970);
        if (u > worst) worst = u;
    }
    if (worst > 0) [v setExpiryAnimationForVerify:gSheenPhase urgency:worst];
    if (gExecTime >= 0) [v setExecAnimationForVerify:gExecTime];
    NSString *path = [out stringByAppendingPathComponent:[name stringByAppendingString:@".png"]];
    WritePNG(Render(v, scale), path);
    printf("  %s\n    汇总：%s\n", path.UTF8String, v.summaryTextForVerify.UTF8String);
    for (NSInteger i = 0; i < [v slotCountForVerify]; i++) {
        printf("    槽 %ld %-9s | %-28s | %-10s %-6s | %s\n", (long)i,
               [v platformNameForVerify:i].UTF8String,
               [v statusTextForVerify:i].UTF8String,
               [v balanceTextForVerify:i].UTF8String,
               [v unitTextForVerify:i].UTF8String,
               [v footerTextForVerify:i].UTF8String);
        printf("        记录 %-30s | %s\n",
               [v recordTextForVerify:i].UTF8String,
               [v lastEventTextForVerify:i].UTF8String);
        printf("        执行 %-30s | %s | 今日 %s %s\n",
               [v execTextForVerify:i].UTF8String,
               [v execRightTextForVerify:i].UTF8String,
               [v tokenTextForVerify:i].UTF8String,
               [v tokenRightTextForVerify:i].UTF8String);
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 3) {
            fprintf(stderr, "用法：preview_credits <输出目录> <mock 目录> [放大倍数]\n");
            return 2;
        }
        NSString *out = @(argv[1]);
        NSString *mock = @(argv[2]);
        NSInteger scale = argc > 3 ? atoi(argv[3]) : 2;
        if (argc > 4) gSheenPhase = atof(argv[4]);
        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        NSApplicationLoad();

        NSDictionary *status = LoadJSON([mock stringByAppendingPathComponent:@"credits_status.json"]);
        NSDictionary *balance = LoadJSON([mock stringByAppendingPathComponent:@"credits_balance.json"]);
        NSDictionary *longCatJSON = LoadJSON([mock stringByAppendingPathComponent:@"longcat_summary.json"]);
        if (!status || !balance || !longCatJSON) {
            fprintf(stderr, "读不到 mock/credits_status.json / credits_balance.json / longcat_summary.json\n");
            return 2;
        }
        DeskExecSampler *sampler = [DeskExecSampler new];
        [sampler sampleAt:[NSDate date].timeIntervalSince1970];
        NSDictionary *execMap = [sampler allStatuses];
        DeskCreditsSnapshot *mm = SignedSnapshot(status, balance);
        DeskCreditsCenterSnapshot *current = [DeskCreditsCenterSnapshot centerWithMiniMax:mm];
        DeskCreditsCenterSnapshot *full = [DeskCreditsCenterSnapshot previewFullCenterWithMiniMax:mm];
        DeskCreditsCenterSnapshot *needsAuth = [DeskCreditsCenterSnapshot centerWithMiniMax:NeedsAuthSnapshot(mm)];
        DeskWorkbuddySnapshot *wbPending = [DeskWorkbuddySnapshot new];
        wbPending.hasToken = YES;
        wbPending.host = @"www.codebuddy.cn";
        wbPending.source = @"browser";
        wbPending.phase = DeskWorkbuddyPhaseReady;
        wbPending.hasStatus = YES;
        wbPending.activityEnabled = YES;
        wbPending.streakDays = 3;
        wbPending.dailyCredit = 100;
        wbPending.balance = 1900;
        wbPending.quotaTotal = 2500;
        wbPending.quotaUsed = 600;
        wbPending.lastSyncAt = [NSDate date].timeIntervalSince1970;
        DeskCreditsCenterSnapshot *pending =
            [DeskCreditsCenterSnapshot centerWithMiniMax:mm trae:nil qoder:nil workbuddy:wbPending];

        DeskLongCatSnapshot *lcReady = [DeskLongCatSnapshot new];
        DeskLongCatApplySummary(lcReady, longCatJSON, 1795673610, NULL);
        lcReady.nearestExpiryAt = [NSDate date].timeIntervalSince1970 + 5 * 86400;
        lcReady.lastSyncAt = [NSDate date].timeIntervalSince1970;
        // 72h 到期态：现有 mock 相对当前时间都超窗，钉住两包保证能核对底栏 + 掠光。
        DeskLongCatSnapshot *lcExpiring = [lcReady copy];
        NSTimeInterval lcNow = [NSDate date].timeIntervalSince1970;
        lcExpiring.expiring3dAmount = 5081631;
        lcExpiring.expiring3dNearestAt = lcNow + 34 * 3600;
        lcExpiring.expiring3dDetail = @"当前包 8.16万 · 12-01 23:49 抵扣截止 · 待用包 500万 · 12-03 08:38 抵扣截止";
        lcExpiring.lastSyncAt = lcNow;

        DeskLongCatSnapshot *lcAuth = [DeskLongCatSnapshot new];
        lcAuth.phase = DeskLongCatPhaseNeedsAuth;
        lcAuth.lastError = @"未登录 LongCat";
        DeskLongCatSnapshot *lcError = [DeskLongCatSnapshot new];
        lcError.hasSession = YES;
        lcError.phase = DeskLongCatPhaseError;
        lcError.lastError = @"网络不可用";
        DeskLongCatSnapshot *lcStale = [lcReady copy];
        lcStale.phase = DeskLongCatPhaseError;
        lcStale.stale = YES;
        lcStale.lastError = @"网络不可用，保留上次快照";

        printf("签到中心离线预览（%ld 档，%0.f×%0.f）\n", (long)scale,
               kCreditsViewWidth, kCreditsViewHeight);
        RenderOne(out, @"1-current-plate", current, scale, execMap);
        RenderOne(out, @"2-full-plate", full, scale, execMap);
        RenderOne(out, @"3-needsauth-plate", needsAuth, scale, execMap);
        RenderOne(out, @"4-current-feather", current, scale, execMap);
        RenderOne(out, @"5-full-hud", full, scale, execMap);
        RenderOne(out, @"7-full-macglass", full, scale, execMap);
        RenderOne(out, @"6-pending-workbuddy", pending, scale, execMap);

        // 72h 到期态：走真实解析链路造「活动赠送 400 即将抵扣截止 + 月度循环周期重置」
        NSTimeInterval pvNow = [NSDate date].timeIntervalSince1970;
        DeskWorkbuddySnapshot *wbExpiring = [wbPending copy];
        NSDictionary *expiringResource = @{
            @"code": @0,
            @"data": @{ @"Response": @{ @"Data": @{ @"Accounts": @[
                @{ @"PackageName": @"活动赠送",
                   @"CapacitySizePrecise": @500, @"CapacityUsedPrecise": @100,
                   @"CapacityRemainPrecise": @400,
                   @"DeductionEndTime": @(pvNow + 2 * 86400) },
                @{ @"PackageName": @"月度循环",
                   @"CycleCapacitySizePrecise": @2000, @"CycleCapacityUsedPrecise": @500,
                   @"CycleCapacityRemainPrecise": @1500,
                   @"CycleEndTime": @(pvNow + 86400),
                   @"DeductionEndTime": @(pvNow + 32 * 86400) }
            ] } } }
        };
        DeskWorkbuddyApplyResource(wbExpiring, expiringResource, NULL);
        DeskCreditsCenterSnapshot *expiringCenter =
            [DeskCreditsCenterSnapshot centerWithMiniMax:mm trae:nil qoder:nil workbuddy:wbExpiring];
        RenderOne(out, @"12-expiring-workbuddy", expiringCenter, scale, execMap);
        RenderOne(out, @"8-longcat-ready", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);
        RenderOne(out, @"9-longcat-auth", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcAuth], scale, execMap);
        RenderOne(out, @"10-longcat-error", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcError], scale, execMap);
        RenderOne(out, @"11-longcat-stale", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcStale], scale, execMap);
        RenderOne(out, @"13-longcat-expiring", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcExpiring], scale, execMap);

        // 多槽同时到期：WorkBuddy(槽1) 常规档 + LongCat(槽4) 紧急档。
        // 用来肉眼确认两格都在呼吸、LongCat 不再落在重绘区外。
        DeskWorkbuddySnapshot *wbMulti = [wbExpiring copy];
        wbMulti.expiring3dAmount = 400;
        wbMulti.expiring3dNearestAt = lcNow + 48 * 3600;
        DeskLongCatSnapshot *lcMulti = [lcExpiring copy];
        lcMulti.expiring3dNearestAt = lcNow + 10 * 3600;
        RenderOne(out, @"14-multi-expiring", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:wbMulti longcat:lcMulti], scale, execMap);

        // Trae 72h 到期态：走真实解析链路造「签到奖励包 65h 后到期、只剩 3 分」。
        // 这就是实机复现的那组数据——余量小（逐日滚动 + FIFO 消耗）、到期不近，
        // 旧口径会把它判成静默档（徽章亮着、边框不呼吸）。改口径后应点亮常规档光影。
        DeskTraeSnapshot *traeExpiring = [DeskTraeSnapshot new];
        traeExpiring.connected = YES;
        traeExpiring.phase = DeskTraePhaseReady;
        traeExpiring.hasStatus = YES;
        traeExpiring.enabled = YES;
        traeExpiring.checkedIn = YES;
        traeExpiring.todayCredits = 100;
        traeExpiring.extraCredits = 100;
        traeExpiring.balance = 3303;
        traeExpiring.total = 3600;
        traeExpiring.consumed = 297;
        traeExpiring.planTier = @"Free";
        traeExpiring.tokenExpiresAt = lcNow + 14 * 86400;
        traeExpiring.tokenSpanDays = 30;
        traeExpiring.refreshExpiresAt = lcNow + 180 * 86400;
        traeExpiring.lastSyncAt = lcNow;
        DeskTraeApplyEntitlementPacks(@[
            @{ @"display_desc": @"签到奖励",
               @"expire_time": @(lcNow + 65 * 3600),
               @"entitlement_base_info": @{ @"quota": @{ @"credits_limit": @100 } },
               @"usage": @{ @"credits_amount": @97 } }
        ], traeExpiring, lcNow);
        RenderOne(out, @"15-trae-expiring", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:traeExpiring qoder:nil workbuddy:nil longcat:nil], scale, execMap);

        // —— Token Plan 限额（方案 B：副行双段条）——
        // 三态：常规（青）/ 5H 用尽（红顶满）/ 降级（没限额数据 → 回到免费/购买）。
        NSDictionary *quotaJSON = LoadJSON([mock stringByAppendingPathComponent:@"credits_quota.json"]);
        if (quotaJSON) {
            // 预览的倒计时用「当前时间 + 相对偏移」钉住，避免 mock 里的固定 end_time
            // 随真实日期漂到过去，截图永远只剩「已重置」。
            NSTimeInterval previewNow = [NSDate date].timeIntervalSince1970;
            DeskCreditsSnapshot *mmQuota = [mm copy];
            DeskCreditsApplyTokenPlanQuota(mmQuota, quotaJSON, NULL);
            mmQuota.quotaIntervalEndAt = previewNow + 2 * 3600 + 59 * 60;
            mmQuota.quotaWeeklyEndAt = previewNow + 6 * 86400 + 22 * 3600;
            RenderOne(out, @"16-quota-calm", [DeskCreditsCenterSnapshot centerWithMiniMax:mmQuota
                trae:traeExpiring qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);

            DeskCreditsSnapshot *mmFull = [mmQuota copy];
            mmFull.quotaIntervalUsedPercent = 100;
            mmFull.quotaWeeklyUsedPercent = 20;
            mmFull.quotaIntervalEndAt = previewNow + 8 * 60;
            RenderOne(out, @"17-quota-exhausted", [DeskCreditsCenterSnapshot centerWithMiniMax:mmFull
                trae:traeExpiring qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);

            DeskCreditsSnapshot *mmWarn = [mmQuota copy];
            mmWarn.quotaIntervalUsedPercent = 86;
            RenderOne(out, @"18-quota-warn", [DeskCreditsCenterSnapshot centerWithMiniMax:mmWarn
                trae:traeExpiring qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);

            DeskCreditsSnapshot *mmExpired = [mmQuota copy];
            mmExpired.quotaIntervalEndAt = previewNow - 60;
            RenderOne(out, @"20-quota-expired", [DeskCreditsCenterSnapshot centerWithMiniMax:mmExpired
                trae:traeExpiring qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);

            // 降级：没抓到限额（老快照 / 401 / 不限量）→ 副行与今天完全一致。
            RenderOne(out, @"19-quota-degraded", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
                trae:traeExpiring qoder:nil workbuddy:nil longcat:lcReady], scale, execMap);
        }

        // —— 顶行「下次刷新」徽标：静默窗两档（11:00–12:00 / 22:30–次日 08:30）——
        NSTimeInterval dayStart = DeskCreditsDayStart([NSDate date].timeIntervalSince1970);
        gBadgeNow = dayStart + 11 * 3600 + 30 * 60;
        RenderOne(out, @"21-badge-silent-noon", full, scale, execMap);
        gBadgeNow = dayStart + 23 * 3600 + 40 * 60;
        RenderOne(out, @"22-badge-silent-night", full, scale, execMap);
        gBadgeNow = 0;

        // —— 执行中动效（方案 B v2）：MiniMax 真阶段 + WorkBuddy 会话 同时在跑，钉住 1.6s 相位 ——
        // Trae / 豆包 是进程级（存储 mtime 空闲也会刷新），不参与执行中动效，只给静态「已打开」。
        DeskExecStatus *mmx = [DeskExecStatus new];
        mmx.evidence = DeskExecEvidenceCall; mmx.phase = DeskExecPhaseTool;
        mmx.text = @"工具调用中"; mmx.detail = @"bash"; mmx.rightText = @"02:31";
        mmx.elapsed = 151; mmx.todayBurn = 577547; mmx.todayCache = 40031196; mmx.executing = YES;
        DeskExecStatus *wbx = [DeskExecStatus new];
        wbx.evidence = DeskExecEvidenceSession; wbx.phase = DeskExecPhaseRunning;
        wbx.text = @"助理"; wbx.contextRatio = 0.02; wbx.rightText = @"2%"; wbx.executing = YES;
        DeskExecStatus *trx = [DeskExecStatus new];
        trx.evidence = DeskExecEvidenceProcess; trx.phase = DeskExecPhaseRunning;
        trx.text = @"已打开"; trx.rightText = @"14:05"; trx.active = YES;
        DeskExecStatus *dbx = [trx copy];
        dbx.rightText = @"13:40";
        NSDictionary *execDemo = @{
            @(DeskCreditsPlatformMiniMax): mmx, @(DeskCreditsPlatformWorkBuddy): wbx,
            @(DeskCreditsPlatformTrae): trx, @(DeskCreditsPlatformDoubao): dbx,
        };
        gExecTime = 1.6;
        RenderOne(out, @"23-exec-motion", full, scale, execDemo);
        gExecTime = -1;

        // 对照帧：同一张卡，WorkBuddy 会话已 completed（executing=NO，仍给 contextRatio），
        // 用于肉眼核对「任务结束后卡框巡光收干净」。MiniMax 仍在跑，证明只收 WorkBuddy 一格。
        DeskExecStatus *wbxDone = [DeskExecStatus new];
        wbxDone.evidence = DeskExecEvidenceSession; wbxDone.phase = DeskExecPhaseRunning;
        wbxDone.text = @"助理"; wbxDone.contextRatio = 0.02; wbxDone.rightText = @"2%";
        wbxDone.executing = NO;   // status=completed → 执行态已停
        NSDictionary *execDone = @{
            @(DeskCreditsPlatformMiniMax): mmx, @(DeskCreditsPlatformWorkBuddy): wbxDone,
            @(DeskCreditsPlatformTrae): trx, @(DeskCreditsPlatformDoubao): dbx,
        };
        gExecTime = 1.6;
        RenderOne(out, @"24-exec-workbuddy-done", full, scale, execDone);
        gExecTime = -1;

        // 豆包执行中（本次修复）：agent_infra 日志活跃 → Call 级、工具名进 detail、巡光亮起。
        // execDemo 里 dbx 是进程级（无动效），这里换成 Call 级对照帧。
        DeskExecStatus *dbLive = [DeskExecStatus new];
        dbLive.evidence = DeskExecEvidenceCall; dbLive.phase = DeskExecPhaseTool;
        dbLive.text = @"工具调用中"; dbLive.detail = @"shell:run_task";
        dbLive.elapsed = 42; dbLive.rightText = @"00:42"; dbLive.executing = YES;
        NSDictionary *execDoubao = @{
            @(DeskCreditsPlatformMiniMax): mmx, @(DeskCreditsPlatformWorkBuddy): wbxDone,
            @(DeskCreditsPlatformTrae): trx, @(DeskCreditsPlatformDoubao): dbLive,
        };
        gExecTime = 1.6;
        RenderOne(out, @"25-exec-doubao-live", full, scale, execDoubao);
        gExecTime = -1;
    }
    return 0;
}
