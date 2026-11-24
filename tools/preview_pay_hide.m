// 本月薪资隐藏：真实 DeskPayView 四态离屏预览（2× 放大），验收掩码/眼睛按钮/零跳动。
// 用法：preview_pay_hide <输出目录> [放大倍数，默认 2]
#import <AppKit/AppKit.h>
#import "pay_view.h"
#import "payclock.h"
#import "backdrop.h"

static NSRect StandIn(NSSize card) {
    NSRect vf = [NSScreen mainScreen].visibleFrame;
    return NSMakeRect(vf.origin.x + 150, vf.origin.y + 60, card.width, card.height);
}

static NSImage *Render(DeskPayView *v, NSInteger scale, NSRect standIn) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSImage *wp = [[DeskBackdrop shared] imageForRect:standIn dark:NO];
        if (wp) [wp drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        [v drawRect:v.bounds];
        return YES;
    }];
}

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "用法：preview_pay_hide <输出目录> [放大倍数]\n"); return 2; }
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
            @"2026-11-18 14:32:07",   // 工作日 → 默认全额
            @"2026-11-18 14:32:07",   // 工作日 → 手动隐藏
            @"2026-11-21 12:00:00",   // 休息日 → 默认隐藏
            @"2026-11-21 12:00:00",   // 休息日 → 手动显示
        ];
        NSArray<NSString *> *names = @[@"1-work-show", @"2-work-hide",
                                       @"3-off-hide", @"4-off-show"];
        BOOL hidden[] = { NO, YES, YES, NO };
        NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
        NSRect standIn = StandIn(card);

        for (NSInteger i = 0; i < (NSInteger)times.count; i++) {
            NSDate *now = [df dateFromString:times[i]];
            NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:now];
            DeskHolidayCalendar *hc = DeskHolidayBuiltinCalendar(y);
            DeskPaySnapshot snap = DeskPayComputeWithHolidays(now, kDeskPayMonthlySalary, nil, hc);
            DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
            v.style = DeskStylePlate;
            [v setStandInScreenRect:standIn];
            v.amountHidden = hidden[i];
            [v updateSnapshot:snap];
            NSString *p = [out stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"%@.png", names[i]]];
            WritePNG(Render(v, scale, standIn), p);
            printf("  %s  (isWorkday=%d, hidden=%d, drawn=%s)\n", p.UTF8String,
                   snap.isWorkday, v.amountHidden, v.currentPrimaryTextForVerify.UTF8String);
        }

        // 五档外观各出一张隐藏态：眼睛按钮必须在任何档位都可见
        NSDate *styleDate = [df dateFromString:@"2026-11-18 14:32:07"];
        DeskPaySnapshot styleSnap = DeskPayComputeWithHolidays(styleDate, kDeskPayMonthlySalary,
                                                               nil, DeskHolidayBuiltinCalendar(2026));
        DeskStyle styles[] = { DeskStylePlate, DeskStyleFeather, DeskStyleBare,
                               DeskStyleHUD, DeskStyleMacGlass };
        const char *styleNames[] = { "plate", "feather", "bare", "hud", "macglass" };
        for (int k = 0; k < 5; k++) {
            DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
            v.style = styles[k];
            [v setStandInScreenRect:standIn];
            v.amountHidden = YES;
            [v updateSnapshot:styleSnap];
            NSString *p = [out stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"5-style-%s-hidden.png", styleNames[k]]];
            WritePNG(Render(v, scale, standIn), p);
            printf("  %s\n", p.UTF8String);
        }
        return 0;
    }
}
