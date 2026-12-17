// Token 常驻计数卡（真实卡）离屏预览：把 App 自己的 DeskUsageView 连同油价快照画出来。
//
// 之前的方案对比稿用的是一个 mock 视图；方案 A 落地后 mock 就该退休了 ——
// 这张图必须是从产品代码出来的，否则图上写的和用户看到的不是一回事。
//
// 用法：preview_usage_oil <输出目录> [放大倍数，默认 2]
// 产物：token-oil.png（今天）/ token-oil-stale.png（4 天没更新）/ token-oil-empty.png（没数据）
//       board.png（三态并排）
#import <AppKit/AppKit.h>
#import "usage_view.h"
#import "usage_store.h"
#import "oil_price.h"
#import "holiday_calendar.h"
#import "desk_art.h"
#import "backdrop.h"
#import "palette.h"

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
     writeToFile:path options:0 error:NULL];
}

// 离屏画：卡片按 1:1 尺寸画在深色底上。
static NSImage *Render(DeskUsageView *v, NSInteger scale) {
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

static DeskUsageSnapshot *SampleSnapshot(void) {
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
    return s;
}

static DeskOilPrice *MakeOil(NSDate *syncedAt, NSString *reason) {
    return [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                      effectiveKey:20261126 syncedAt:syncedAt
                                            source:@"model"
                                       docNumber:@"沪发改价管〔2026〕49号"
                                       sourceURL:@"https://fgw.sh.gov.cn/fgw_jggl/20261126/3291edd514cd447a84c05750b46d1f58.html"
                                          trend:DeskOilTrendFlat
                                     trendReason:reason
                                 trendSourceURL:@"https://news.qq.com/rain/a/20261204A0788000"];
}

static DeskUsageView *MakeCard(DeskOilPrice *oil, NSString *windowText) {
    DeskUsageView *v = [[DeskUsageView alloc] initWithFrame:
                        NSMakeRect(0, 0, kUsageViewWidth, kUsageViewHeight)];
    v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [v setSnapshotNoAnimation:SampleSnapshot()];
    [v updateOil:oil windowText:windowText];
    return v;
}

// 三态并排：今天 / 4 天没更新 / 还没数据
static void Board(NSArray<NSImage *> *cards, NSArray<NSString *> *names,
                  NSArray<NSString *> *notes, NSString *outPath, NSInteger scale) {
    CGFloat colW = 300.0, gap = 30.0, pad = 40.0;
    CGFloat headerH = 96.0, capH = 46.0;
    CGFloat rowH = 0.0;
    for (NSImage *c in cards) rowH = MAX(rowH, c.size.height / scale);
    CGFloat pageH = headerH + rowH + capH + pad;
    CGFloat pageW = pad * 2 + colW * 3 + gap * 2;
    CGFloat rowBottom = pageH - headerH - rowH;

    NSImage *page = [NSImage imageWithSize:NSMakeSize(pageW * scale, pageH * scale)
                                   flipped:NO
                           drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale]; [t concat];
        [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:1] setFill];
        NSRectFill(r);
        NSGradient *g = [[NSGradient alloc]
            initWithStartingColor:[NSColor colorWithSRGBRed:0.04 green:0.07 blue:0.13 alpha:1]
                     endingColor:[NSColor colorWithSRGBRed:0.01 green:0.02 blue:0.04 alpha:1]];
        [g drawInBezierPath:[NSBezierPath bezierPathWithRect:r] angle:90];

        [@"Token 常驻计数卡 × 上海 92 号汽油（方案 A 落地实机图）"
            drawInRect:NSMakeRect(pad, pageH - 56, pageW - pad * 2, 28)
            withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:19 weight:NSFontWeightSemibold],
                             NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.93 green:0.96 blue:1 alpha:1]}];
        [@"272 × 216。图上就是产品代码画出来的那张卡（DeskUsageView 本体，不是手绘稿）；油价为今天的真实值。"
            drawInRect:NSMakeRect(pad, pageH - 78, pageW - pad * 2, 18)
            withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightRegular],
                             NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.55 green:0.64 blue:0.74 alpha:1]}];

        NSMutableParagraphStyle *ps = [NSMutableParagraphStyle new];
        ps.lineBreakMode = NSLineBreakByWordWrapping;
        for (NSInteger i = 0; i < (NSInteger)cards.count; i++) {
            NSImage *card = cards[i];
            CGFloat cw = card.size.width / scale, ch = card.size.height / scale;
            CGFloat x = pad + i * (colW + gap);
            [card drawInRect:NSMakeRect(x, rowBottom, cw, ch) fromRect:NSZeroRect
                     operation:NSCompositingOperationSourceOver fraction:1.0];
            [names[i] drawInRect:NSMakeRect(x, rowBottom - 18, colW, 16)
                  withAttributes:@{NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold],
                                   NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.45 green:0.78 blue:0.95 alpha:1]}];
            [notes[i] drawInRect:NSMakeRect(x, rowBottom - 44, colW, 30)
                   withAttributes:@{NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightRegular],
                                    NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.62 green:0.70 blue:0.80 alpha:1],
                                    NSParagraphStyleAttributeName: ps}];
        }
        return YES;
    }];
    WritePNG(page, outPath);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "用法：preview_usage_oil <输出目录> [放大倍数]\n");
            return 2;
        }
        NSString *out = @(argv[1]);
        NSInteger scale = argc > 2 ? atoi(argv[2]) : 2;
        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        NSApplicationLoad();

        NSString *reason = @"持平 · 原油连跌，测算逼近 50 元搁浅";
        DeskOilPrice *fresh = MakeOil([NSDate date], reason);
        NSString *win = DeskOilWindowLine(fresh, DeskHolidayBuiltinCalendar(2026), DeskOilTodayKey());
        printf("窗口行：%s\n", win.UTF8String);

        // 今天
        DeskUsageView *a = MakeCard(fresh, win);
        WritePNG(Render(a, scale), [out stringByAppendingPathComponent:@"token-oil.png"]);
        printf("token-oil.png      现价=%s 涨跌=%s 窗口=%s 方向=%s 过期=%s\n",
               [a oilPriceForVerify].UTF8String, [a oilDeltaForVerify].UTF8String,
               [a oilWindowForVerify].UTF8String, [a oilTrendForVerify].UTF8String,
               [a oilStaleForVerify].UTF8String);

        // 4 天没更新
        DeskOilPrice *stale = MakeOil([NSDate dateWithTimeIntervalSinceNow:-4 * 86400.0], reason);
        DeskUsageView *b = MakeCard(stale, win);
        WritePNG(Render(b, scale), [out stringByAppendingPathComponent:@"token-oil-stale.png"]);
        printf("token-oil-stale.png 过期=%s\n", [b oilStaleForVerify].UTF8String);

        // 还没数据
        DeskUsageView *c = MakeCard(nil, nil);
        WritePNG(Render(c, scale), [out stringByAppendingPathComponent:@"token-oil-empty.png"]);
        printf("token-oil-empty.png 画出的价格=%s\n", [c oilPriceForVerify].UTF8String);

        NSMutableArray *imgs = [NSMutableArray array];
        for (NSString *f in @[@"token-oil.png", @"token-oil-stale.png", @"token-oil-empty.png"]) {
            [imgs addObject:[[NSImage alloc] initWithContentsOfFile:
                             [out stringByAppendingPathComponent:f]]];
        }
        Board(imgs,
              @[@"今天", @"过期 4 天", @"还没数据"],
              @[@"正常态：现价 / 窗口 / 方向三行都在。",
                @"同步失败时沿用上次的值，并标出已经几天没更新。",
                @"还没同步到数据（正常不会发生，宿主会退内置核对值）：整块不画，卡下方留白。"],
              [out stringByAppendingPathComponent:@"board.png"], scale);
        printf("board.png\n");
    }
    return 0;
}
