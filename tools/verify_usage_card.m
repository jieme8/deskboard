// Token 计数卡断言：真的把卡画一遍，查卡面上**画出去的字**（不是重算一遍）。
// 用法：verify_usage_card
//
// 为什么要有这个工具：卡面加了一块油价之后，最容易出的错是「文案算对了但没画上去」
// 或者「画上去了但被截断/压行」。断言必须落在产物上，所以这里离屏 drawRect 一次，
// 再从校验口读出实际画出去的字符串。
#import <AppKit/AppKit.h>
#import "usage_view.h"
#import "usage_store.h"
#import "oil_price.h"
#import "holiday_calendar.h"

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

// 离屏画一次，让校验口里有「画出去的字」。
// 注意：NSImage 的 drawingHandler 是惰性的 —— 不把它转成位图就永远不会执行。
static void DrawNow(DeskUsageView *v) {
    NSImage *img = [NSImage imageWithSize:v.bounds.size flipped:NO drawingHandler:^BOOL(NSRect r) {
        [[NSColor colorWithSRGBRed:0.02 green:0.03 blue:0.06 alpha:1] setFill];
        NSRectFill(r);
        [v drawRect:v.bounds];
        return YES;
    }];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    (void)rep;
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

static DeskOilPrice *FreshOil(void) {
    return [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                      effectiveKey:20261126 syncedAt:[NSDate date]
                                            source:@"model"
                                       docNumber:@"沪发改价管〔2026〕49号"
                                       sourceURL:@"https://fgw.sh.gov.cn/fgw_jggl/20261126/3291edd514cd447a84c05750b46d1f58.html"
                                          trend:DeskOilTrendFlat
                                     trendReason:@"持平 · 原油连跌，测算逼近 50 元搁浅"
                                 trendSourceURL:@"https://news.qq.com/rain/a/20261204A0788000"];
}

static DeskOilPrice *StaleOil(void) {
    NSDate *fourDaysAgo = [NSDate dateWithTimeIntervalSinceNow:-4 * 86400.0];
    return [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                      effectiveKey:20261126 syncedAt:fourDaysAgo
                                            source:@"cache"
                                       docNumber:@"沪发改价管〔2026〕49号"
                                       sourceURL:@"https://fgw.sh.gov.cn/fgw_jggl/20261126/3291edd514cd447a84c05750b46d1f58.html"
                                          trend:DeskOilTrendFlat
                                     trendReason:@"持平 · 原油连跌，测算逼近 50 元搁浅"
                                 trendSourceURL:@"https://news.qq.com/rain/a/20261204A0788000"];
}

static DeskUsageView *MakeCard(void) {
    DeskUsageView *v = [[DeskUsageView alloc] initWithFrame:
                        NSMakeRect(0, 0, kUsageViewWidth, kUsageViewHeight)];
    v.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    [v setSnapshotNoAnimation:SampleSnapshot()];
    return v;
}

static void testGeometry(void) {
    eqLong((long)kUsageViewWidth, 272, @"卡片宽 272（与金钱计数器同宽）");
    eqLong((long)kUsageViewHeight, 192, @"卡片高 192（去掉来源/最近两行后，上下留白仍 12）");
}

static void testOilRows(void) {
    DeskUsageView *v = MakeCard();
    DeskOilPrice *oil = FreshOil();
    // 窗口文案由宿主算好推进来（排工作日要节假日日历，卡里不排）
    NSString *win = DeskOilWindowLine(oil, DeskHolidayBuiltinCalendar(2026), 20261207);
    eqStr(win, @"预计 12-10 · 还有 3 天", @"窗口一行：预计 12-10 · 还有 3 天");

    [v updateOil:oil windowText:win];
    DrawNow(v);

    eqStr([v oilPriceForVerify], @"7.98 元/升 ▼0.35", @"卡面现价行");
    eqStr([v oilDeltaForVerify], @"▼0.35", @"卡面涨跌（跌）");
    eqStr([v oilWindowForVerify], @"预计 12-10 · 还有 3 天", @"卡面窗口行");
    eqStr([v oilTrendForVerify], @"持平 · 原油连跌，测算逼近 50 元搁浅", @"卡面方向行");
    eqStr([v oilStaleForVerify], @"", @"当天同步过：不标过期");

    // Token 四区没被油价块挤坏
    eqStr([v displayTextForVerify], @"382,140", @"主数字没变");
    eqStr([v callsTextForVerify], @"61", @"调用次数没变");
    eqStr([v sourceForVerify], @"磁盘分类", @"来源数据仍在（卡面不再画这一行，明细浮层仍有）");
    ok([v recentForVerify].length > 0, @"最近一次数据仍在（卡面不再画这一行）");
}

// 近 7 天：每根柱子下面要写清楚这天花了多少 token（光有形状看不出量级）。
static void testDailyValues(void) {
    DeskUsageView *v = MakeCard();
    [v updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v);
    NSArray<NSString *> *vals = [v dailyValuesForVerify];
    eqLong((long)vals.count, 7, @"近 7 天给出 7 个数值");
    // 样本：48200 71600 39500 88700 105300 74100 382140
    eqStr(vals[0], @"4.8万", @"第 1 天数值");
    eqStr(vals[3], @"8.9万", @"第 4 天数值");
    eqStr(vals[4], @"10.5万", @"第 5 天数值");
    eqStr(vals[6], @"38.2万", @"今天数值");
    // 不到一万的给原值（不写成 0.1万）
    DeskUsageSnapshot *s = SampleSnapshot();
    s.dailyTokens = @[@1200, @0, @0, @0, @0, @0, @0];
    DeskUsageView *v2 = MakeCard();
    [v2 setSnapshotNoAnimation:s];
    [v2 updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v2);
    NSArray<NSString *> *v2vals = [v2 dailyValuesForVerify];
    eqStr(v2vals[0], @"1,200", @"不到一万给原值");
    eqStr(v2vals[1], @"0", @"零消耗显示 0");
}

static void testStale(void) {
    DeskUsageView *v = MakeCard();
    DeskOilPrice *oil = StaleOil();
    eqLong((long)oil.staleDays, 4, @"4 天前同步 = staleDays 4");
    [v updateOil:oil windowText:DeskOilWindowLine(oil, DeskHolidayBuiltinCalendar(2026), 20261207)];
    DrawNow(v);
    eqStr([v oilStaleForVerify], @"· 4 天前没更新", @"过期要标出来");
    eqStr([v oilPriceForVerify], @"7.98 元/升 ▼0.35", @"过期时价格仍照旧显示");

    // 过期标注不能压到价格上：它跟在「上海 92 号汽油」标签后面，这一行的价还得画得下。
    NSFont *labelFont = [NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightRegular];
    CGFloat labelW = [@"上海 92 号汽油" sizeWithAttributes:@{NSFontAttributeName: labelFont}].width;
    NSRect staleRect = [v oilStaleRectForVerify];
    ok(NSMinX(staleRect) >= 16.0 + labelW + 7.0, @"过期标注在标签右边，不叠字");
    ok(NSMaxX(staleRect) <= kUsageViewWidth - 16.0, @"过期标注没出卡右边");
    eqStr([v oilPriceForVerify], @"7.98 元/升 ▼0.35", @"过期时这一行的价仍完整（没被标注挤没）");
}

static void testLongReasonTruncated(void) {
    DeskUsageView *v = MakeCard();
    NSString *longReason = @"持平 · 原油连跌，测算逼近 50 元搁浅的可能性在上升，但国际油价仍受地缘因素影响，方向尚不明朗";
    DeskOilPrice *oil = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                  effectiveKey:20261126 syncedAt:[NSDate date]
                                                        source:@"model"
                                                   docNumber:@"沪发改价管〔2026〕49号"
                                                   sourceURL:@"https://fgw.sh.gov.cn/x.html"
                                                      trend:DeskOilTrendFlat
                                                 trendReason:longReason
                                             trendSourceURL:@"https://news.qq.com/rain/a/20261204A0788000"];
    [v updateOil:oil windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v);
    NSString *shown = [v oilTrendForVerify];
    ok(shown.length < longReason.length, @"超长依据被截断");
    ok([shown hasSuffix:@"…"], @"截断后带省略号");
    // 截断后仍要放得下：不能超过一行的可用宽度（约 236 - 标签宽 - 余量）
    ok(shown.length <= 46, @"截断后长度在可用宽度内");
}

static void testNoOil(void) {
    DeskUsageView *v = MakeCard();
    [v updateOil:nil windowText:nil];
    DrawNow(v);
    // 推 nil 不再留空白区：退内置核对值并打红标，用户第一眼知道这不是现抓的。
    eqStr([v oilPriceForVerify], @"7.98 元/升 ▼0.35", @"没有油价时退内置值，不留空白");
    eqStr([v oilFreshnessForVerify], @"· 内置", @"没有油价时打内置红标");
    ok([v oilWindowForVerify].length > 0, @"没有油价时窗口行仍有兜底文案");
    ok([v oilTrendForVerify].length > 0, @"没有油价时方向行仍有兜底文案");
    ok(NSWidth([v oilFreshnessRectForVerify]) > 0, @"兜底态短标确实画在卡上");
    eqStr([v displayTextForVerify], @"382,140", @"没有油价不影响 Token 四区");
}

static void testTrendUnknown(void) {
    // 依据回指不上时模型给 Unknown：界面只写「涨跌待定」，不许只给一个箭头。
    eqStr(DeskOilTrendLine(nil), @"—", @"没有油价对象 → —");
    DeskOilPrice *o = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                 effectiveKey:20261126 syncedAt:[NSDate date]
                                                       source:@"model"
                                                  docNumber:@"沪发改价管〔2026〕49号"
                                                  sourceURL:@"https://fgw.sh.gov.cn/x.html"
                                                     trend:DeskOilTrendUnknown
                                                trendReason:@""
                                            trendSourceURL:@""];
    eqStr(DeskOilTrendLine(o), @"涨跌待定", @"方向未知 → 涨跌待定");
    eqStr(DeskOilDeltaText(o), @"▼0.35", @"涨跌文案统一口径");
    eqStr(DeskOilPriceText(o), @"7.98 元/升", @"价格文案统一口径");
}

// 三态新鲜度标：第一眼分清「今天核对过 / 沿用缓存 / 内置兜底」。
static void testFreshness(void) {
    eqLong((long)DeskOilFreshnessOf(FreshOil()), (long)DeskOilFreshnessToday, @"今天同步 → 今日态");
    eqLong((long)DeskOilFreshnessOf(StaleOil()), (long)DeskOilFreshnessCached, @"4 天前同步 → 缓存态");
    eqLong((long)DeskOilFreshnessOf(DeskOilBuiltin()), (long)DeskOilFreshnessBuiltin, @"内置值 → 兜底态");
    eqStr(DeskOilFreshnessText(FreshOil()), @"· 今日", @"今日短标");
    eqStr(DeskOilFreshnessText(StaleOil()), @"· 缓存4天", @"缓存短标带天数");
    eqStr(DeskOilFreshnessText(DeskOilBuiltin()), @"· 内置", @"内置短标");
    ok([DeskOilFreshnessMenuText(FreshOil()) hasPrefix:@"· 今日核对（"], @"菜单标去掉「更新」歧义");
    ok([DeskOilFreshnessMenuText(StaleOil()) hasPrefix:@"· 缓存 "], @"菜单缓存标带日期");
    eqStr(DeskOilFreshnessMenuText(DeskOilBuiltin()), @"· 内置兜底值", @"菜单内置兜底标");

    // 卡面产物：旧探针口径不变，新短标常驻，且不把现价挤掉。
    DeskUsageView *v = MakeCard();
    [v updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v);
    eqStr([v oilFreshnessForVerify], @"· 今日", @"今日态卡面常驻短标");
    eqStr([v oilStaleForVerify], @"", @"旧探针：当天仍为空");
    eqStr([v oilPriceForVerify], @"7.98 元/升 ▼0.35", @"短标没把价格挤没");
    NSRect r = [v oilFreshnessRectForVerify];
    ok(NSMinX(r) >= 16.0 + [@"上海 92 号汽油" sizeWithAttributes:
        @{NSFontAttributeName:[NSFont monospacedDigitSystemFontOfSize:9.5 weight:NSFontWeightRegular]}].width + 7.0,
       @"短标在标签右边，不叠字");
    ok(NSMaxX(r) <= kUsageViewWidth - 16.0, @"短标没出卡右边");

    DeskUsageView *vb = MakeCard();
    [vb updateOil:DeskOilBuiltin() windowText:@"预计 12-10 · 还有 2 天"];
    DrawNow(vb);
    eqStr([vb oilFreshnessForVerify], @"· 内置", @"内置态卡面短标");
    eqStr([vb oilPriceForVerify], @"7.98 元/升 ▼0.35", @"内置态价格仍完整");
}

// 显示器亮度（今日 TOKEN 行右侧）：纯文字 + 细条。断言落在画出去的原文与占位上。
static void testBrightness(void) {
    // 默认未知：画「—」。0% 是有效读数，绝不能和未知混用（负向对照）。
    DeskUsageView *v = MakeCard();
    [v updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v);
    eqStr([v brightnessLabelForVerify], @"亮度", @"亮度标签原文");
    eqStr([v brightnessValueForVerify], @"—", @"未知画「—」");
    ok(![[v brightnessValueForVerify] isEqualToString:@"0%"], @"未知不许画 0%（负向对照）");

    // 已知读数：0.85 → 「85%」；0.0 是有效读数 → 「0%」
    DeskUsageView *v2 = MakeCard();
    [v2 updateBrightness:0.85];
    [v2 updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v2);
    eqStr([v2 brightnessValueForVerify], @"85%", @"0.85 → 85%");
    NSRect r = [v2 brightnessRectForVerify];

    // 占位：不出卡右界；不压「今日 TOKEN」；只在顶行（不压主数字、不碰调用行）。
    ok(NSMaxX(r) <= kUsageViewWidth - 16.0, @"亮度区没出卡右边");
    NSFont *tf = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightMedium];
    CGFloat tokenW = [@"今日 TOKEN" sizeWithAttributes:@{NSFontAttributeName: tf}].width;
    ok(NSMinX(r) >= 16.0 + tokenW + 6.0, @"亮度区不压「今日 TOKEN」");
    ok(NSMinY(r) >= kUsageViewHeight - 26.0, @"亮度区在顶行（不压主数字）");

    // 已知 0 → 「0%」，与未知「—」区分开
    DeskUsageView *v3 = MakeCard();
    [v3 updateBrightness:0.0];
    [v3 updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v3);
    eqStr([v3 brightnessValueForVerify], @"0%", @"读数 0 → 0%（与未知不同）");

    // 同值再推不改产物
    [v2 updateBrightness:0.85];
    DrawNow(v2);
    eqStr([v2 brightnessValueForVerify], @"85%", @"同值重推产物不变");
}

// 盖子开合图标（亮度左侧，方案 B）：断言画出去的状态与占位。
static void testLidIcon(void) {
    // 默认未知：不画图标（负向对照：rect 必须为空，状态记 -1）
    DeskUsageView *v = MakeCard();
    [v updateBrightness:0.85];
    [v updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v);
    eqLong([v lidStateForVerify], -1, @"盖子未知：产物状态 -1");
    ok(NSIsEmptyRect([v lidIconRectForVerify]), @"盖子未知：不画图标（负向对照）");

    // 开盖：图标在亮度块左边有间距，且不压「今日 TOKEN」
    DeskUsageView *v2 = MakeCard();
    [v2 updateBrightness:0.85];
    [v2 updateLidState:0];
    [v2 updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v2);
    eqLong([v2 lidStateForVerify], 0, @"开盖产物状态 0");
    NSRect r = [v2 lidIconRectForVerify];
    ok(!NSIsEmptyRect(r), @"开盖确实画了图标");
    ok(NSMaxX(r) <= NSMinX([v2 brightnessRectForVerify]) - 3.0, @"图标在亮度块左边，有间距");
    NSFont *tf = [NSFont monospacedDigitSystemFontOfSize:10 weight:NSFontWeightMedium];
    CGFloat tokenW = [@"今日 TOKEN" sizeWithAttributes:@{NSFontAttributeName: tf}].width;
    ok(NSMinX(r) >= 16.0 + tokenW + 6.0, @"图标不压「今日 TOKEN」");

    // 合盖：推 1 不许画成 0（负向对照）
    DeskUsageView *v3 = MakeCard();
    [v3 updateBrightness:0.85];
    [v3 updateLidState:1];
    [v3 updateOil:FreshOil() windowText:@"预计 12-10 · 还有 3 天"];
    DrawNow(v3);
    eqLong([v3 lidStateForVerify], 1, @"合盖产物状态 1（不许画成 0）");
    ok(!NSIsEmptyRect([v3 lidIconRectForVerify]), @"合盖也画图标");

    // 未知后又推已知：图标回来（状态机不卡死）
    [v updateLidState:0];
    DrawNow(v);
    eqLong([v lidStateForVerify], 0, @"未知 → 开盖：图标恢复");
}

int main(void) {
    @autoreleasepool {
        NSApplicationLoad();
        testGeometry();
        testOilRows();
        testDailyValues();
        testStale();
        testFreshness();
        testLongReasonTruncated();
        testNoOil();
        testTrendUnknown();
        testBrightness();
        testLidIcon();
        printf("verify_usage_card: %d passed, %d failed\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
