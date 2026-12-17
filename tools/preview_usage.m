// Token 卡离屏预览：带真实数字布局的 PNG，不碰真实账本。
// 用法：preview_usage <输出路径> [放大倍数=3]
#import <AppKit/AppKit.h>
#import "usage_view.h"
#import "usage_store.h"
#import "desk_art.h"
#import "backdrop.h"

static NSImage *Render(DeskUsageView *v, NSInteger scale) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:NO   // 与 NSView 左下原点一致，否则卡片上下颠倒
                  drawingHandler:^BOOL(NSRect r) {
        [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:1] setFill];
        NSRectFill(r);
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale]; [t concat];
        [v drawRect:v.bounds];
        return YES;
    }];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *out = argc > 1 ? @(argv[1]) : @"/tmp/usage_preview.png";
        NSInteger scale = argc > 2 ? atoi(argv[2]) : 3;
        DeskUsageView *v = [[DeskUsageView alloc] initWithFrame:
                            NSMakeRect(0, 0, kUsageViewWidth, kUsageViewHeight)];
        DeskUsageSnapshot *s = [DeskUsageSnapshot new];
        s.totalTokens = 1284637;
        s.totalCalls = 2047;
        s.todayTokens = 382140;
        s.todayCalls = 61;
        s.dailyTokens = @[@48200, @71600, @39500, @88700, @105300, @74100, @382140];
        s.topSourceName = @"磁盘分类";
        s.topSourceTokens = 236900;
        DeskUsageEvent *last = [DeskUsageEvent new];
        last.at = [NSDate date].timeIntervalSince1970 - 120;
        last.source = @"磁盘分类";
        last.model = @"LongCat-2.5";
        last.promptTokens = 6700; last.completionTokens = 1711; last.ok = YES;
        s.lastEvent = last;
        [v setSnapshotNoAnimation:s];
        [v updateBrightness:0.85];
        [v updateLidState:argc > 3 ? atoi(argv[3]) : 0];   // 第 3 参：盖子 0 开 / 1 合
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
                                 initWithData:[Render(v, scale) TIFFRepresentation]];
        [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
         writeToFile:out atomically:YES];
        printf("预览写出：%s  主数字=%s  调用=%s  今日=%s  7天=%lu  来源=%s  最近=%s\n",
               out.UTF8String, v.displayTextForVerify.UTF8String,
               v.callsTextForVerify.UTF8String, v.todayTextForVerify.UTF8String,
               (unsigned long)v.daysForVerify.count, v.sourceForVerify.UTF8String,
               v.recentForVerify.UTF8String);
    }
    return 0;
}
