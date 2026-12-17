// 豆包未签提醒离屏预览：用产品代码渲染「未签(含脉冲) / 已签」两态成 PNG。
// 用法：preview_doubao_remind <输出目录> [放大倍数，默认2]
// 真机截图辅助：桌面层组件用 screencapture -o -x -l<窗号> 才是验收口径，本工具仅看细节。
#import <AppKit/AppKit.h>
#import "credits.h"
#import "credits_view.h"
#import "doubao_credits.h"

static NSTimeInterval BJ(NSInteger y, NSInteger mo, NSInteger d, NSInteger h, NSInteger mi) {
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:8 * 3600];
    NSDateComponents *c = [NSDateComponents new];
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = 0;
    return [[cal dateFromComponents:c] timeIntervalSince1970];
}

static DeskDoubaoSnapshot *Snap(BOOL checkedIn) {
    DeskDoubaoSnapshot *s = [DeskDoubaoSnapshot new];
    s.phase = DeskDoubaoPhaseReady;
    s.hasSession = YES;
    s.balance = 8800;
    s.planLine = @"免费版 · 浏览器登录";
    s.quotaIntervalUsedPercent = 62;
    s.quotaIntervalEndAt = BJ(2026,12,14,12,0);
    s.quotaWeeklyUsedPercent = 88;
    s.quotaWeeklyEndAt = BJ(2026,12,17,10,0);
    s.streakCount = 12;
    s.todayBonus = 200;
    s.checkedInToday = checkedIn;
    s.lastSyncAt = BJ(2026,12,14,10,0);
    return s;
}

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    [png writeToFile:path atomically:YES];
}

static void RenderOne(NSString *out, NSString *name, DeskDoubaoSnapshot *ds,
                      BOOL pulse, NSInteger scale);
static void RenderAt(NSString *out, NSString *name, DeskDoubaoSnapshot *ds,
                     BOOL pulse, double breathPhase, NSInteger scale);

static void RenderOne(NSString *out, NSString *name, DeskDoubaoSnapshot *ds,
                      BOOL pulse, NSInteger scale) {
    RenderAt(out, name, ds, pulse, -1.0, scale);
}

// breathPhase < 0 表示不点亮常驻呼吸；>= 0 时把相位钉死再画（离屏没有心跳）。
static void RenderAt(NSString *out, NSString *name, DeskDoubaoSnapshot *ds,
                     BOOL pulse, double breathPhase, NSInteger scale) {
    DeskCreditsSnapshot *mm = [DeskCreditsSnapshot new];
    DeskCreditsCenterSnapshot *center =
        [DeskCreditsCenterSnapshot centerWithMiniMax:mm trae:nil qoder:nil
                                           workbuddy:nil longcat:nil doubao:ds];
    DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:
                          NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
    [v updateCenter:center];
    // 只显示豆包槽（platform=5，bit5），隐藏其余 5 槽（0x1F）避免空槽干扰细节。
    [v setHiddenPlatformMaskNoAnimation:0x1F];
    if (pulse) [v triggerDoubaoRemindPulse];
    if (breathPhase >= 0) [v setDoubaoBreathPhaseForVerify:breathPhase];
    NSSize s = v.bounds.size;
    NSImage *img = [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        [[NSColor colorWithSRGBRed:0.05 green:0.07 blue:0.12 alpha:1] setFill];
        NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
        [v drawRect:v.bounds];
        return YES;
    }];
    NSString *path = [out stringByAppendingPathComponent:name];
    WritePNG(img, path);
    printf("→ %s\n", path.UTF8String);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：preview_doubao_remind <输出目录> [放大倍数，默认2]\n");
            return 2;
        }
        NSString *out = [NSString stringWithUTF8String:argv[1]];
        NSInteger scale = argc >= 3 ? [NSString stringWithUTF8String:argv[2]].integerValue : 2;
        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        // 未签态用真机同款快照：todayBonus 未知（网页版拿不到签到字段）。
        DeskDoubaoSnapshot *unsignedSnap = Snap(NO);
        unsignedSnap.todayBonus = -1;
        unsignedSnap.streakCount = -1;
        RenderOne(out, @"doubao_remind_unsigned_pulse.png", unsignedSnap, YES, scale);
        RenderOne(out, @"doubao_remind_signed.png", Snap(YES), NO, scale);
        // 常驻呼吸黄框：亮 / 暗两个相位，确认 1Hz 心跳驱动的呼吸幅度够明显。
        RenderAt(out, @"doubao_breath_bright.png", unsignedSnap, NO, 0.5, scale);
        RenderAt(out, @"doubao_breath_dim.png", unsignedSnap, NO, 0.0, scale);
        // 手动标记已签后的卡面：应与接口直给已签一致。
        DeskDoubaoSnapshot *manual = Snap(NO);
        manual.todayBonus = -1;
        manual.streakCount = -1;
        DeskDoubaoMarkManualCheckIn(manual, [NSDate date].timeIntervalSince1970);
        RenderOne(out, @"doubao_remind_manual_signed.png", manual, NO, scale);
        return 0;
    }
}
