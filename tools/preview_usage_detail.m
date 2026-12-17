// Token 今日明细浮层（真实卡）离屏预览：读真实账本，由产品代码 DeskUsageDetailView 出图。
// 用法：preview_usage_detail <输出 PNG 路径> [放大倍数，默认 2] [yyyy-MM-dd，默认今天]
#import <AppKit/AppKit.h>
#import "usage_detail.h"
#import "usage_store.h"

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
     writeToFile:path options:0 error:NULL];
}

static NSImage *Render(DeskUsageDetailView *v, NSInteger scale) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:NO
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale]; [t concat];
        [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:1] setFill];
        NSRectFill(r);
        [NSGraphicsContext saveGraphicsState];
        [v drawRect:v.bounds];
        [NSGraphicsContext restoreGraphicsState];
        return YES;
    }];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *out = argc > 1 ? [NSString stringWithUTF8String:argv[1]]
                                 : @"/tmp/usage-detail.png";
        NSInteger scale = argc > 2 ? [[NSString stringWithUTF8String:argv[2]] integerValue] : 2;
        if (scale < 1) scale = 2;
        NSString *requested = argc > 3 ? [NSString stringWithUTF8String:argv[3]] : @"";

        NSString *path = [[NSHomeDirectory() stringByAppendingPathComponent:
                           @"Library/Application Support/DeskBoard/Usage"]
                          stringByAppendingPathComponent:@"usage.json"];
        DeskUsageStore *store = [[DeskUsageStore alloc] initWithPath:path];
        [store load];
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        NSString *day = requested.length ? requested : [DeskUsageStore dayKeyAt:now];
        NSMutableArray<NSString *> *dayKeys = [NSMutableArray array];
        NSMutableArray<NSNumber *> *activeDays = [NSMutableArray array];
        for (NSInteger i = 6; i >= 0; i--) {
            NSString *key = [DeskUsageStore dayKeyAt:now - i * 86400.0];
            [dayKeys addObject:key];
            if ([store bucketsForDay:key bySource:YES].count > 0) {
                [activeDays addObject:@(dayKeys.count - 1)];
            }
        }
        NSMutableArray<DeskUsageEvent *> *today = [NSMutableArray array];
        for (DeskUsageEvent *e in [store recentEvents:256]) {
            if ([e.dayKey isEqualToString:day]) [today addObject:e];
        }

        DeskUsageDetailView *v = [[DeskUsageDetailView alloc] initWithFrame:
            NSMakeRect(0, 0, kUsageDetailSize.width, kUsageDetailSize.height)];
        v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        v.dayKey = day;
        v.dayKeys = [dayKeys copy];
        v.activeDays = [activeDays copy];
        NSInteger selected = [dayKeys indexOfObject:day];
        v.selectedIndex = selected == NSNotFound ? 6 : selected;
        v.events = [today copy];
        v.sourceBuckets = [store bucketsForDay:day bySource:YES];
        v.modelBuckets = [store bucketsForDay:day bySource:NO];
        WritePNG(Render(v, scale), out);
        printf("rendered %s: %lu events, %ld tokens -> %s\n", day.UTF8String,
               (unsigned long)today.count, (long)[v totalTokensForVerify], out.UTF8String);
    }
    return 0;
}
