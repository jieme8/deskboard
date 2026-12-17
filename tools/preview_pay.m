// 金钱计数器离屏预览：7 相位 × 4 外观，铺真实桌面采样后出 PNG。
// 用法：preview_pay <输出目录> [放大倍数，默认 2]
#import <AppKit/AppKit.h>
#import "pay_view.h"
#import "payclock.h"
#import "backdrop.h"

static NSRect StandIn(NSSize card) {
    NSScreen *sc = [NSScreen mainScreen];
    NSRect vf = sc.visibleFrame;
    return NSMakeRect(vf.origin.x + 150, vf.origin.y + 60, card.width, card.height);
}

static void DrawDesktopBehind(NSRect standIn, NSRect dst) {
    NSImage *wp = [[DeskBackdrop shared] imageForRect:standIn blur:13.0 saturation:1.75 brightness:0.05];
    if (wp) {
        [wp drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        [[NSColor colorWithSRGBRed:0.05 green:0.07 blue:0.12 alpha:1] setFill];
        NSRectFillUsingOperation(dst, NSCompositingOperationSourceOver);
    }
}

static NSImage *Render(DeskPayView *v, NSInteger scale, NSRect standIn) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        DrawDesktopBehind(standIn, r);
        [v drawRect:v.bounds];
        return YES;
    }];
}

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path options:0 error:NULL];
}

// 悬停明细单独一张：260×98（无日历基准；有日历走 sizeForCalendar 动态高度），
// 直接压在桌面采样上，检查深墨底在亮壁纸上的可读性
static NSImage *RenderHover(DeskPayHoverView *hv, NSInteger scale, NSRect standIn) {
    NSSize s = hv.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        DrawDesktopBehind(standIn, r);
        [hv drawRect:hv.bounds];
        return YES;
    }];
}

// 卡片 + 明细按真实 16pt 间距并排，验收悬停时的空间关系与材质统一性
static NSImage *RenderPair(DeskPayView *card, DeskPayHoverView *hv, NSInteger scale, NSRect standIn) {
    NSSize cs = card.bounds.size;
    NSSize hs = hv.bounds.size;
    NSSize total = NSMakeSize(cs.width + 16.0 + hs.width, MAX(cs.height, hs.height) + 24.0);
    return [NSImage imageWithSize:NSMakeSize(total.width * scale, total.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        DrawDesktopBehind(standIn, r);
        // 卡片 drawRect 会 addClip 到自己的圆角矩形；手动调用时必须先存一次状态，
        // 否则后面的气泡会被一起裁进卡片的 272×152 里（第一版就画丢了）。
        [NSGraphicsContext saveGraphicsState];
        [card drawRect:card.bounds];
        [NSGraphicsContext restoreGraphicsState];
        NSAffineTransform *shift = [NSAffineTransform transform];
        [shift translateXBy:cs.width + 16.0 yBy:round((total.height - hs.height) / 2.0)];
        [shift concat];
        [hv drawRect:hv.bounds];
        return YES;
    }];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：preview_pay <输出目录> [放大倍数]\n");
            return 2;
        }
        NSString *out = @(argv[1]);
        NSInteger scale = argc > 2 ? atoi(argv[2]) : 2;
        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        NSApplicationLoad();

        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone localTimeZone];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        NSArray<NSString *> *times = @[
            @"2026-12-04 10:00:00",   // 预览基准时刻：与「还有 6 天」对齐
            @"2026-11-18 14:32:07",   // 工作中
            @"2026-11-18 11:15:00",   // 午休
            @"2026-11-18 18:10:00",   // 已下班
            @"2026-11-21 12:00:00",   // 休息日
            @"2026-10-01 10:00:00",   // 法定假日（国庆，不进账）
            @"2026-10-10 10:00:00",   // 调休上班（周六）
        ];
        NSArray<NSString *> *phaseNames = @[@"1-before", @"2-working", @"3-break",
                                            @"4-after", @"5-offday", @"6-holiday", @"7-swap"];
        NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
        NSRect standIn = StandIn(card);

        for (NSInteger i = 0; i < (NSInteger)times.count; i++) {
            NSDate *now = [df dateFromString:times[i]];
            if (!now) continue;
            NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:now];
            DeskHolidayCalendar *hc = DeskHolidayBuiltinCalendar(y);
            DeskPaySnapshot snap = DeskPayComputeWithHolidays(now, kDeskPayMonthlySalary, nil, hc);
            NSSize hs = [DeskPayHoverView sizeForCalendar:hc];
            DeskPayHoverView *hv = [[DeskPayHoverView alloc]
                initWithFrame:NSMakeRect(0, 0, hs.width, hs.height)];
            hv.monthlySalary = kDeskPayMonthlySalary;
            hv.dailyPay = snap.dailyPay;
            hv.hourlyPay = snap.hourlyPay;
            hv.perSecond = snap.perSecond;
            hv.phase = snap.phase;
            hv.calendar = hc;
            hv.wage = DeskWageBuiltin();
            // 油价样本：现行 7.98（11-26 生效），上一次 8.33 → 跌 0.35；
            // 方向用模型实测给出的「持平 · 布伦特周跌 2.6%」。
            hv.oil = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                effectiveKey:20261126 syncedAt:[NSDate date]
                                                  source:@"model"
                                                docNumber:@"沪发改价管〔2026〕49号"
                                                sourceURL:@"https://fgw.sh.gov.cn/fgw_jggl/20261126/3291edd514cd447a84c05750b46d1f58.html"
                                                   trend:DeskOilTrendFlat
                                              trendReason:@"持平 · 原油周跌4%易搁浅"
                                          trendSourceURL:@"https://news.qq.com/rain/a/20261204A0788000"];
            hv.todayKey = snap.year * 10000 + snap.month * 100 + snap.day;
            hv.calendarStatusText = @"内置表（官方核对）";
            NSString *hoverFile = [NSString stringWithFormat:@"6-hover-%@.png", phaseNames[i]];
            NSString *hoverPath = [out stringByAppendingPathComponent:hoverFile];
            WritePNG(RenderHover(hv, scale, standIn), hoverPath);
            printf("  %s\n", hoverPath.UTF8String);
            DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
            [v updateSnapshot:snap];
            NSString *p = [out stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"%@-hud.png", phaseNames[i]]];
            WritePNG(Render(v, scale, standIn), p);
            printf("  %s\n", p.UTF8String);
            NSString *pair = [out stringByAppendingPathComponent:
                [NSString stringWithFormat:@"%@-hud-hover-pair.png", phaseNames[i]]];
            WritePNG(RenderPair(v, hv, scale, standIn), pair);
            printf("  %s\n", pair.UTF8String);
            printf("%s → %s / 本月 ¥ %s / 今日 ¥ %s\n", times[i].UTF8String,
                   DeskPayPhaseText(snap).UTF8String,
                   DeskPayMoneyText(snap.totalEarned).UTF8String,
                   DeskPayMoneyText(snap.todayEarned).UTF8String);
        }
        return 0;
    }
}
