// 金钱计数器「每月薪资确认领取」离屏预览：3 个领取场景 × 真实卡面渲染。
// 用法：preview_pay_claim <输出目录> [放大倍数，默认 3]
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
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：preview_pay_claim <输出目录> [放大倍数]\n");
            return 2;
        }
        NSString *out = @(argv[1]);
        NSInteger scale = argc > 2 ? atoi(argv[2]) : 3;
        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        NSApplicationLoad();

        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.timeZone = [NSTimeZone localTimeZone];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
        NSDate *now = [df dateFromString:@"2026-03-20 10:00:00"];
        DeskPaySnapshot snap = DeskPayComputeWithHolidays(now, 3000.0, nil, nil);
        // 设计稿口径：今年累计恒定 9000；大字 = 9000 − 已领月数×配置月薪（与窗口无关）。
        snap.yearEarned = 9000.0;

        // 滚动窗口语义：bit i = 距当前月 i 个月（i=0 当前月）。1<<1 = 上一月（index 10）。
        NSArray<NSNumber *> *masks = @[ @0, @(1UL << 1), @0xFFF ];
        NSArray<NSString *> *names = @[ @"1-none", @"2-onepaid", @"3-allpaid" ];
        NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
        NSRect standIn = StandIn(card);

        for (NSInteger i = 0; i < (NSInteger)masks.count; i++) {
            DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
            NSUInteger mask = (NSUInteger)[masks[i] unsignedLongValue];
            [v updateClaimMask:mask monthly:3000.0];
            [v updateSnapshot:snap];
            NSString *file = [NSString stringWithFormat:@"claim-%@.png", names[i]];
            NSString *p = [out stringByAppendingPathComponent:file];
            WritePNG(Render(v, scale, standIn), p);
            printf("  %s / mask=0x%lx / 大字=%s / 近12月=%s / 窗口=%s\n", p.UTF8String,
                   (unsigned long)mask,
                   [v currentPrimaryTextForVerify].UTF8String,
                   [v roll12TextForVerify].UTF8String,
                   [v claimWindowRangeForVerify].UTF8String);
        }
    }
    return 0;
}
