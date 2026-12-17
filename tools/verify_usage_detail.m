// Token 今日明细浮层断言：把浮层真的离屏画一遍，查校验口里的**画出去的字**。
// 用法：verify_usage_detail
#import <AppKit/AppKit.h>
#import "usage_detail.h"
#import "usage_store.h"

static int gFail = 0, gPass = 0;
static void ok(BOOL cond, NSString *what) {
    if (cond) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n", what.UTF8String);
}
static void eqStr(NSString *got, NSString *want, NSString *what) {
    BOOL same = (got == want) || [got isEqualToString:want];
    if (same) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %s 实得 %s\n",
            what.UTF8String, want.UTF8String, got.UTF8String);
}
static void eqLong(long got, long want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %ld 实得 %ld\n", what.UTF8String, want, got);
}
static NSString *Cnt(long v) {
    return [NSNumberFormatter localizedStringFromNumber:@(v)
                                            numberStyle:NSNumberFormatterDecimalStyle];
}
static void DrawNow(DeskUsageDetailView *v) {
    NSImage *img = [NSImage imageWithSize:v.bounds.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:1] setFill];
        NSRectFill(r);
        [v drawRect:v.bounds];
        return YES;
    }];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    (void)rep;
}
static DeskUsageEvent *Event(double at, NSInteger p, NSInteger c,
                             NSString *source, BOOL okFlag) {
    DeskUsageEvent *e = [DeskUsageEvent new];
    e.at = at;
    e.dayKey = @"2026-12-09";
    e.promptTokens = p;
    e.completionTokens = c;
    e.source = source;
    e.model = @"MiniMax-M3.1-Flash";
    e.provider = @"MiniMax";
    e.ok = okFlag;
    return e;
}
static DeskUsageBucket *Bucket(NSString *name, NSInteger calls, NSInteger tokens) {
    DeskUsageBucket *b = [DeskUsageBucket new];
    b.name = name;
    b.calls = calls;
    b.tokens = tokens;
    return b;
}

int main(void) {
    @autoreleasepool {
        // 尺寸契约：浮层与卡面互不牵连。
        eqLong((long)kUsageDetailSize.width, 468, @"浮层宽 468");
        eqLong((long)kUsageDetailSize.height, 368, @"浮层高 368（含近 7 天日期条）");

        // 定位：优先右侧，右侧越界改左侧；始终夹在可见屏内。
        NSRect card = NSMakeRect(100, 100, 272, 192);
        NSRect vis  = NSMakeRect(0, 0, 1920, 1080);
        NSRect r1 = DeskUsageDetailRectForCard(card, kUsageDetailSize, vis);
        eqLong((long)r1.origin.x, 384, @"优先卡片右侧 +12pt");
        eqLong((long)r1.origin.y, 100, @"与卡片底边齐平");
        NSRect card2 = NSMakeRect(1800, 100, 272, 192);
        NSRect r2 = DeskUsageDetailRectForCard(card2, kUsageDetailSize, vis);
        ok(NSMinX(r2) >= NSMinX(vis) + 8 && NSMaxX(r2) <= NSMaxX(vis) - 8,
           @"右侧放不下时改左侧且不越屏");
        NSRect card3 = NSMakeRect(900, 1050, 272, 192);
        NSRect r3 = DeskUsageDetailRectForCard(card3, kUsageDetailSize, vis);
        ok(NSMaxY(r3) <= NSMaxY(vis) - 8 && NSMinY(r3) >= NSMinY(vis) + 8,
           @"靠近屏幕顶部时夹进可见区");

        // 今日 3 次真实流水（2026-12-09，北京时间）。
        DeskUsageDetailView *v = [[DeskUsageDetailView alloc] initWithFrame:
            NSMakeRect(0, 0, kUsageDetailSize.width, kUsageDetailSize.height)];
        v.dayKey = @"2026-12-09";
        v.dayKeys = @[@"2026-12-03", @"2026-12-04", @"2026-12-05", @"2026-12-06",
                      @"2026-12-07", @"2026-12-08", @"2026-12-09"];
        v.activeDays = @[@2, @3, @4, @5, @6];
        v.selectedIndex = 6;
        v.events = @[
            Event(1796776918, 28113, 2592, @"油价同步", YES),
            Event(1796776907,   303, 4000, @"工资基准", YES),
            Event(1796746631, 37465, 2120, @"油价同步", YES),
        ];
        v.sourceBuckets = @[Bucket(@"油价同步", 2, 70290), Bucket(@"工资基准", 1, 4303)];
        v.modelBuckets = @[Bucket(@"MiniMax-M3.1-Flash", 3, 74593)];

        eqLong([v totalPromptForVerify], 65881, @"prompt 合计 65,881");
        eqLong([v totalCompletionForVerify], 8712, @"completion 合计 8,712");
        eqLong([v totalTokensForVerify], 74593, @"token 合计 74,593");
        NSRect closeR = [v closeRectForVerify];
        ok(NSMaxX(closeR) <= kUsageDetailSize.width && NSMaxY(closeR) <= kUsageDetailSize.height,
           @"关闭按钮在浮层内");
        ok(fabs(NSMaxX(closeR) - (kUsageDetailSize.width - 16)) < 0.5,
           @"关闭按钮右边缘对齐内容区 16pt");
        eqLong((long)NSHeight(closeR), 26, @"关闭按钮与日期条同高 26pt");

        // 真画一遍，查画出去的文本。
        DrawNow(v);
        eqStr([v headerTextForVerify],
              [NSString stringWithFormat:@"3 次调用 · %@ tokens", Cnt(74593)],
              @"汇总行画出去的文案");
        eqLong([v rowTextsForVerify].count, 3, @"3 行流水都画了");
        ok([[v rowTextsForVerify][0] containsString:@"08:41"], @"首行时间 08:41");
        ok([[v rowTextsForVerify][0] containsString:@"油价同步"], @"首行来源");
        ok([[v rowTextsForVerify][0] containsString:@"成功"], @"首行状态成功");
        ok([[v rowTextsForVerify][2] containsString:@"00:17"], @"末行时间 00:17");
        eqLong([v sourceTextsForVerify].count, 2, @"来源聚合 2 行");
        eqStr([v sourceTextsForVerify][0],
              [NSString stringWithFormat:@"油价同步 · 2 次 · %@ tokens", Cnt(70290)],
              @"来源聚合按 token 降序");
        eqLong([v modelTextsForVerify].count, 1, @"模型聚合 1 行");
        eqStr([v modelTextsForVerify][0],
              [NSString stringWithFormat:@"MiniMax-M3.1-Flash · 3 次 · %@ tokens", Cnt(74593)],
              @"模型聚合文案");

        // 日期条：7 枚药丸全画出来，且不越出浮层。
        eqLong([v datePillTextsForVerify].count, 7, @"近 7 天日期条 7 枚");
        eqStr([v datePillTextsForVerify][0], @"03", @"第一枚显示日号 03");
        eqStr([v datePillTextsForVerify][6], @"今", @"最后一枚显示「今」");
        eqLong([v selectedIndexForVerify], 6, @"默认选中今天");
        NSRect p0 = [v datePillRectAtIndex:0], p6 = [v datePillRectAtIndex:6];
        ok(NSMinX(p0) >= 15.9 && NSMaxX(p6) <= kUsageDetailSize.width - 15.9,
           @"日期条铺满内容宽，左右与表格同边距 16pt");
        ok(NSMaxY(p0) <= kUsageDetailSize.height - 45 && NSMinY(p0) >= 0,
           @"日期条顶距 46pt，上下呼吸均等");

        // 点击非当前药丸：只把对应 dayKey 交回宿主，视图自己不改数据。
        __block NSString *picked = nil;
        v.onDateSelected = ^(NSString *key) { picked = key; };
        NSRect pill3 = [v datePillRectAtIndex:3];
        NSEvent *down = [NSEvent mouseEventWithType:NSLeftMouseDown
                                           location:NSMakePoint(NSMidX(pill3), NSMidY(pill3))
                                      modifierFlags:0
                                          timestamp:[NSDate date].timeIntervalSince1970
                                       windowNumber:0 context:nil eventNumber:1
                                         clickCount:1 pressure:1.0];
        [v mouseDown:down];
        eqStr(picked, @"2026-12-06", @"点第 4 枚药丸交回 12-06");
        eqLong([v selectedIndexForVerify], 6, @"视图不自行改选中态，等宿主推回");

        // 空数据日：0 次调用、0 token，流水区空但日期条仍在。
        DeskUsageDetailView *empty = [[DeskUsageDetailView alloc] initWithFrame:
            NSMakeRect(0, 0, kUsageDetailSize.width, kUsageDetailSize.height)];
        empty.dayKey = @"2026-12-04";
        empty.dayKeys = v.dayKeys;
        empty.activeDays = v.activeDays;
        empty.selectedIndex = 3;
        DrawNow(empty);
        eqStr([empty headerTextForVerify], @"0 次调用 · 0 tokens", @"空日汇总文案");
        eqLong([empty rowTextsForVerify].count, 0, @"空日没有流水行");
        eqLong([empty datePillTextsForVerify].count, 7, @"空日仍显示 7 枚日期药丸");

        // 文字垂直居中：绘制区中心必须落在 rect 中心，防止「字顶边」回归。
        NSFont *pillFont = [NSFont monospacedDigitSystemFontOfSize:10.5 weight:NSFontWeightRegular];
        NSRect pillR = [v datePillRectAtIndex:3];
        NSRect textR = DeskUsageDetailTextRect(pillR, @"06", pillFont);
        ok(fabs(NSMidY(textR) - NSMidY(pillR)) < 0.5, @"药丸文字垂直居中，不贴边");
        ok(NSMinY(textR) > NSMinY(pillR) + 2 && NSMaxY(textR) < NSMaxY(pillR) - 2,
           @"药丸文字上下都留白");
        NSRect xR = DeskUsageDetailTextRect([v closeRectForVerify], @"×",
            [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium]);
        ok(fabs(NSMidY(xR) - NSMidY([v closeRectForVerify])) < 0.5, @"关闭按钮 × 垂直居中");

        printf("verify_usage_detail: %d passed, %d failed\n", gPass, gFail);
        return gFail ? 1 : 0;
    }
}
