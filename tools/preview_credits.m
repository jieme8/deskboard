// 签到中心离线预览：读 mock/credits_*.json，离屏渲染成 PNG。
// 用法：preview_credits <输出目录> <mock 目录> [放大倍数，默认2] [掠光相位 0~1，默认0.35]
#import <AppKit/AppKit.h>
#import "credits.h"
#import "credits_view.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "backdrop.h"

static double gSheenPhase = 0.35;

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
    NSImage *wp = [[DeskBackdrop shared] imageForRect:standIn dark:NO];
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
                      DeskStyle style, NSInteger scale) {
    DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
    v.style = style;
    [v updateCenter:center];
    // 离屏渲染没有帧表：含告警的场景把某一帧的相位钉住，好让静态 PNG 也能看到呼吸光。
    // 紧迫度按实际到期档取（多槽时取最急的一档），否则预览永远只有常规档。
    NSInteger worst = 0;
    for (DeskCreditsSlot *s in center.slots) {
        if (!DeskCreditsSlotHasExpiring(s)) continue;
        NSInteger u = DeskCreditsExpiryUrgency(s, [NSDate date].timeIntervalSince1970);
        if (u > worst) worst = u;
    }
    if (worst > 0) [v setExpiryAnimationForVerify:gSheenPhase urgency:worst];
    [v setStandInScreenRect:StandIn()];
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
        RenderOne(out, @"1-current-plate", current, DeskStylePlate, scale);
        RenderOne(out, @"2-full-plate", full, DeskStylePlate, scale);
        RenderOne(out, @"3-needsauth-plate", needsAuth, DeskStylePlate, scale);
        RenderOne(out, @"4-current-feather", current, DeskStyleFeather, scale);
        RenderOne(out, @"5-full-hud", full, DeskStyleHUD, scale);
        RenderOne(out, @"7-full-macglass", full, DeskStyleMacGlass, scale);
        RenderOne(out, @"6-pending-workbuddy", pending, DeskStylePlate, scale);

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
        RenderOne(out, @"12-expiring-workbuddy", expiringCenter, DeskStylePlate, scale);
        RenderOne(out, @"8-longcat-ready", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcReady], DeskStylePlate, scale);
        RenderOne(out, @"9-longcat-auth", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcAuth], DeskStylePlate, scale);
        RenderOne(out, @"10-longcat-error", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcError], DeskStylePlate, scale);
        RenderOne(out, @"11-longcat-stale", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcStale], DeskStylePlate, scale);
        RenderOne(out, @"13-longcat-expiring", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:nil longcat:lcExpiring], DeskStylePlate, scale);

        // 多槽同时到期：WorkBuddy(槽1) 常规档 + LongCat(槽4) 紧急档。
        // 用来肉眼确认两格都在呼吸、LongCat 不再落在重绘区外。
        DeskWorkbuddySnapshot *wbMulti = [wbExpiring copy];
        wbMulti.expiring3dAmount = 400;
        wbMulti.expiring3dNearestAt = lcNow + 48 * 3600;
        DeskLongCatSnapshot *lcMulti = [lcExpiring copy];
        lcMulti.expiring3dNearestAt = lcNow + 10 * 3600;
        RenderOne(out, @"14-multi-expiring", [DeskCreditsCenterSnapshot centerWithMiniMax:mm
            trae:nil qoder:nil workbuddy:wbMulti longcat:lcMulti], DeskStylePlate, scale);
    }
    return 0;
}
