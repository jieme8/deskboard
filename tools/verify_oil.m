// 上海 92 号汽油断言：官网解析 / 硬闸 / 调价窗口 / 依据回指 / 缓存往返 / 每日更新记账。
// 全程不联网：官网样本来自 mock/ 下的真实页面快照。
// 用法：verify_oil
#import <Foundation/Foundation.h>
#import "oil_price.h"
#import "holiday_calendar.h"

static int gChecks = 0;
static int gFails = 0;

static void Check(BOOL ok, NSString *fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    gChecks++;
    if (ok) {
        printf("  ok   %s\n", msg.UTF8String);
    } else {
        gFails++;
        printf("  FAIL %s\n", msg.UTF8String);
    }
}

// 样本按项目根目录找（与其它断言工具一致：第一个参数是项目根）。
static NSString *gRoot = @".";

static NSString *ReadSample(NSString *name) {
    NSData *d = [NSData dataWithContentsOfFile:[gRoot stringByAppendingPathComponent:
                                                 [@"mock/" stringByAppendingString:name]]];
    if (!d.length) return nil;
    return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        gRoot = argc > 1 ? @(argv[1]) : @".";
        printf("== 官网列表解析 ==\n");
        NSString *listHTML = ReadSample(@"oil_list.html");
        Check(listHTML.length > 0, @"列表样本可读");
        NSArray *entries = DeskOilParseListHTML(listHTML ?: @"");
        Check(entries.count >= 2, @"解析出 %lu 条油价通知（≥2）", (unsigned long)entries.count);
        NSDictionary *latest = entries.firstObject;
        Check([latest[@"key"] integerValue] == 20261126, @"最新一条生效日 = %@（期望 20261126）", latest[@"key"]);
        Check([latest[@"url"] hasPrefix:@"https://"], @"链接是 https：%@", latest[@"url"]);
        Check(![latest[@"url"] hasPrefix:@"http://"], @"没有明文 http 链接");

        printf("== 官网正文解析 ==\n");
        NSString *noticeHTML = ReadSample(@"oil_notice.html");
        Check(noticeHTML.length > 0, @"通知样本可读");
        NSDictionary *notice = DeskOilParseNoticeHTML(noticeHTML ?: @"");
        Check([notice[@"effectiveKey"] integerValue] == 20261126, @"生效日 = %@", notice[@"effectiveKey"]);
        Check([notice[@"docNumber"] isEqualToString:@"沪发改价管〔2026〕49号"], @"文号 = %@", notice[@"docNumber"]);
        Check(fabs([notice[@"price92"] doubleValue] - 7.98) < 0.001, @"92# = %@（期望 7.98）", notice[@"price92"]);
        NSString *noticeText = notice[@"text"] ?: @"";
        Check([noticeText containsString:@"7.98"], @"正文里含 7.98");

        printf("== 硬闸 ==\n");
        DeskOilPrice *builtin = DeskOilBuiltin();
        NSError *err = nil;
        Check(DeskOilPriceValid(builtin, &err), @"内置核对值过闸");
        DeskOilPrice *bad = [[DeskOilPrice alloc] initWithPrice92:99.0 previousPrice92:8.33
                                                       effectiveKey:20261126 syncedAt:[NSDate date]
                                                         source:@"model" docNumber:@"x"
                                                         sourceURL:@"u" trend:DeskOilTrendUnknown
                                                    trendReason:@"" trendSourceURL:@""];
        Check(!DeskOilPriceValid(bad, &err), @"价格越界被拦：%@", err.localizedDescription);
        NSInteger today = DeskOilTodayKey();
        DeskOilPrice *future = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                        effectiveKey:today + 100 syncedAt:[NSDate date]
                                                          source:@"model" docNumber:@"x"
                                                          sourceURL:@"u" trend:DeskOilTrendUnknown
                                                     trendReason:@"" trendSourceURL:@""];
        Check(!DeskOilPriceValid(future, &err), @"生效日在未来被拦");
        // 60 天闸必须按真日期差算：键值相减不是天数（20261204−20260604=600，其实是 183 天）。
        NSCalendar *gc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
        gc.timeZone = [NSTimeZone localTimeZone];
        NSDateComponents *old = [NSDateComponents new];
        old.year = today / 10000; old.month = (today / 100) % 100; old.day = today % 100;
        old.hour = 12;
        NSDate *oldDate = [gc dateByAddingUnit:NSCalendarUnitDay value:-183 toDate:[gc dateFromComponents:old] options:0];
        NSDateComponents *oldC = [gc components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:oldDate];
        NSInteger oldKey = oldC.year * 10000 + oldC.month * 100 + oldC.day;
        DeskOilPrice *stale = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                        effectiveKey:oldKey syncedAt:[NSDate date]
                                                          source:@"model" docNumber:@"x"
                                                          sourceURL:@"u" trend:DeskOilTrendUnknown
                                                     trendReason:@"" trendSourceURL:@""];
        Check(!DeskOilPriceValid(stale, &err), @"183 天前的生效日被拦（真日期差，不是键值差）");

        printf("== 调价窗口（10 个工作日）==\n");
        DeskHolidayCalendar *cal26 = DeskHolidayBuiltinCalendar(2026);
        Check(cal26 != nil, @"2026 内置日历可用");
        Check(DeskOilNextWindowKey(20261126, cal26) == 20261210,
              @"11-26 生效 → 窗口 %ld（期望 20261210）", (long)DeskOilNextWindowKey(20261126, cal26));
        // 跨国庆法定假（10/1–10/7 不算工作日）+ 跨 10/10 调休上班日
        // 9-25–9-27 是中秋（法定假日）、10-1–10-7 是国庆、10-10 是调休上班日 —— 三种都算数。
        Check(DeskOilNextWindowKey(20260924, cal26) == 20261015,
              @"9-24 生效 → 窗口 %ld（期望 20261015：跳中秋+国庆、算上调休 10/10）",
              (long)DeskOilNextWindowKey(20260924, cal26));
        // 有无日历的差别：10/10 是调休上班日，没有日历就不算
        Check(DeskOilNextWindowKey(20261008, cal26) == 20261021,
              @"10-8 生效 → %ld（有日历：算上调休日）", (long)DeskOilNextWindowKey(20261008, cal26));
        Check(DeskOilNextWindowKey(20261008, nil) == 20261022,
              @"10-8 生效 → %ld（无日历：调休日不算）", (long)DeskOilNextWindowKey(20261008, nil));

        printf("== 窗口文案（搁浅顺延 / 无负数）==\n");
        DeskOilPrice *floating = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                           effectiveKey:20261126 syncedAt:[NSDate date]
                                                                 source:@"official" docNumber:@"沪发改价管〔2026〕49号"
                                                               sourceURL:@"u" trend:DeskOilTrendUnknown
                                                          trendReason:@"" trendSourceURL:@""];
        // 11-26 生效 → 首个窗口 12-10；今天 12-14 时该窗口已过（那一轮搁浅没调价），
        // 必须顺延到下一个 10 工作日周期 12-24，绝不能显示「还有 -4 天」。
        NSString *winLine = DeskOilWindowLine(floating, cal26, 20261214);
        Check([winLine isEqualToString:@"预计 12-24 · 还有 10 天"],
              @"窗口已过顺延：%@（期望 预计 12-24 · 还有 10 天）", winLine);
        Check([winLine rangeOfString:@"还有 -"].location == NSNotFound,
              @"窗口文案无负数天数：%@", winLine);
        // 回归：窗口还没到时不顺延（verify_usage_card 用 12-07 → 12-10 还有 3 天）。
        Check([DeskOilWindowLine(floating, cal26, 20261207) isEqualToString:@"预计 12-10 · 还有 3 天"],
              @"窗口未到时不顺延");
        // 今天正好是窗口日：写「今天」，不写「还有 0 天」。
        Check([DeskOilWindowLine(floating, cal26, 20261210) isEqualToString:@"预计 12-10 · 今天"],
              @"窗口日当天写今天");

        printf("== 数字回指 ==\n");
        Check(DeskOilPriceBackedByNotice(7.98, noticeText), @"价格回指命中");
        Check(!DeskOilPriceBackedByNotice(9.99, noticeText), @"价格回指不命中（编的价）");
        NSString *evidencePage = @"布伦特原油收于 92.94 美元/桶，本周累计下跌 2.6%。";
        Check(DeskOilKeyValueVerifiable(@"原油周跌 2.6%", 2.6, evidencePage), @"依据关键数字回指命中");
        // 符号：模型给的 key_value 可能是负数（跌 -2.6%），依据句里写的是「周跌 2.6%」——
        // 只比绝对值，否则方向会被恒定降级成「待定」。
        Check(DeskOilKeyValueVerifiable(@"原油周跌 2.6%", -2.6, evidencePage), @"负数关键数字也能回指命中");
        Check(!DeskOilKeyValueVerifiable(@"原油周跌 2.6%", 2.6, @"布伦特收于 92.94 美元/桶。"),
              @"依据数字在来源页里找不到 → 判不通过");
        Check(!DeskOilKeyValueVerifiable(@"原油走弱", 2.6, evidencePage), @"依据句里没有关键数字 → 判不通过");

        printf("== 模型正文解析 ==\n");
        NSDictionary *m = DeskOilParseModelText(@"前缀说明 {\"price92\":7.98,\"direction\":\"持平\","
                                                "\"key_value\":-2.6,\"evidence\":\"原油周跌 2.6%\"} 后缀");
        Check(m != nil, @"正文里能抠出 JSON");
        Check(fabs([m[@"price92"] doubleValue] - 7.98) < 0.001, @"模型价 = %@", m[@"price92"]);
        Check(DeskOilParseModelText(@"根本没有 JSON") == nil, @"没 JSON 时返回 nil");

        printf("== 缓存往返与容错 ==\n");
        NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"desk-oil-verify"];
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
        // 缓存目录要先建（生产里 DeskOilSync 的 init 会建）
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];
        DeskOilPrice *p = [[DeskOilPrice alloc] initWithPrice92:7.98 previousPrice92:8.33
                                                    effectiveKey:20261126 syncedAt:[NSDate date]
                                                      source:@"model" docNumber:@"沪发改价管〔2026〕49号"
                                                      sourceURL:@"https://fgw.sh.gov.cn/x.html"
                                                         trend:DeskOilTrendFlat trendReason:@"持平 · 原油周跌 2.6%"
                                                  trendSourceURL:@"https://news.qq.com/x"];
        Check(DeskOilSaveCache(p, dir, &err), @"缓存写入：%@", err.localizedDescription);
        DeskOilPrice *loaded = DeskOilLoadCache(dir);
        Check(loaded != nil, @"缓存能读回来");
        Check(loaded && fabs(loaded.price92 - 7.98) < 0.001, @"缓存价 = %.2f", loaded ? loaded.price92 : 0);
        Check(loaded && loaded.trend == DeskOilTrendFlat, @"缓存保留方向");
        Check(loaded && [loaded.trendReason isEqualToString:@"持平 · 原油周跌 2.6%"], @"缓存保留依据");
        Check(DeskOilLastSyncDay(dir) == DeskOilTodayKey(), @"缓存记下了今天");
        // 坏文件：不能崩，也不能当成有效缓存
        // 非原子写：终端沙箱里原子写会被系统拒掉（产品运行时不受影响）。
        [@"{ 这不是 JSON" writeToFile:DeskOilCachePath(dir)
                          atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        Check(DeskOilLoadCache(dir) == nil, @"坏缓存读出来是 nil");
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
        // 记账断言还要往这个目录写，删完必须重建 —— 否则 RecordAttempt 静默失败，
        // 「今天成功过不再联网」会被误报成 FAIL（写入没落到文件，读回来还是空）。
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:nil error:NULL];

        printf("== 每日更新记账 ==\n");
        Check(DeskOilShouldSyncNow(dir), @"全新目录：今天要联网");
        DeskOilRecordAttempt(dir, YES);
        Check(!DeskOilShouldSyncNow(dir), @"今天成功过：不再联网");
        DeskOilRecordAttempt(dir, NO);
        Check(!DeskOilShouldSyncNow(dir), @"今天失败过且刚失败：2 小时内不重试");
        // 把上次尝试挪到 3 小时前 → 该重试了
        NSMutableDictionary *d = [NSMutableDictionary dictionary];
        NSData *raw = [NSData dataWithContentsOfFile:DeskOilCachePath(dir)];
        if (raw.length) {
            id parsed = [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL];
            if ([parsed isKindOfClass:[NSDictionary class]]) d = [parsed mutableCopy];
        }
        d[@"lastAttemptAt"] = @([[NSDate date] timeIntervalSince1970] - 3 * 3600.0);
        NSData *out = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
        if (out) [out writeToFile:DeskOilCachePath(dir) options:0 error:NULL];
        Check(DeskOilShouldSyncNow(dir), @"今天失败过但已过 2 小时：重新联网");
        // 昨天的记录 → 今天要联网
        d[@"lastAttemptDay"] = @(DeskOilTodayKey() - 1);
        d[@"lastAttemptOK"] = @YES;
        NSData *out2 = [NSJSONSerialization dataWithJSONObject:d options:0 error:NULL];
        if (out2) [out2 writeToFile:DeskOilCachePath(dir) options:0 error:NULL];
        Check(DeskOilShouldSyncNow(dir), @"昨天成功过：今天要联网");
        [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];

        printf("== 供应商能力 ==\n");
        Check(DeskModelProviderSupportsServerWebSearch(DeskModelProviderMiniMax), @"MiniMax 支持服务端联网搜索");
        Check(!DeskModelProviderSupportsServerWebSearch(DeskModelProviderLongCat), @"LongCat 按不支持处理");

        printf("\n%d 项断言，%d 项失败\n", gChecks, gFails);
        return gFails == 0 ? 0 : 1;
    }
}
