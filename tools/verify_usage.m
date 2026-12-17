// Token 用量账本回归断言：不依赖界面、不联网。用法：verify_usage
#import <Foundation/Foundation.h>
#import "usage_store.h"
#import "places.h"

static int gFail = 0, gPass = 0;
static void ok(BOOL cond, NSString *what) {
    if (cond) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n", what.UTF8String);
}
static void eqInt(long got, long want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %ld 实得 %ld\n", what.UTF8String, want, got);
}
static void eqStr(NSString *got, NSString *want, NSString *what) {
    BOOL same = (got == want) || [got isEqualToString:want];
    if (same) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %s 实得 %s\n",
            what.UTF8String, want.UTF8String, got.UTF8String);
}

static NSData *jsonData(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }

static void testUsageParse(void) {
    NSInteger p = -1, c = -1;
    BOOL got = [DeskUsageStore usageFromJSON:
        jsonData(@"{\"usage\":{\"prompt_tokens\":1200,\"completion_tokens\":340}}")
                                      prompt:&p completion:&c];
    ok(got, @"OpenAI usage 应识别");
    eqInt(p, 1200, @"OpenAI prompt_tokens");
    eqInt(c, 340, @"OpenAI completion_tokens");

    got = [DeskUsageStore usageFromJSON:
        jsonData(@"{\"usage\":{\"input_tokens\":900,\"output_tokens\":123}}")
                                 prompt:&p completion:&c];
    ok(got, @"Anthropic usage 应识别");
    eqInt(p, 900, @"Anthropic input_tokens");
    eqInt(c, 123, @"Anthropic output_tokens");

    got = [DeskUsageStore usageFromJSON:jsonData(@"{\"choices\":[]}") prompt:&p completion:&c];
    ok(!got, @"无 usage 应返回 NO");
    eqInt(p, 0, @"无 usage prompt 归零");
    eqInt(c, 0, @"无 usage completion 归零");

    got = [DeskUsageStore usageFromJSON:nil prompt:&p completion:&c];
    ok(!got, @"nil data 应返回 NO");

    got = [DeskUsageStore usageFromJSON:jsonData(@"not json") prompt:&p completion:&c];
    ok(!got, @"坏 JSON 应返回 NO");
}

static void testDayKey(void) {
    // 2026-12-05 00:30 北京时间 = 2026-12-04T16:30:00Z
    NSTimeInterval t = 1796401800;
    eqStr([DeskUsageStore dayKeyAt:t], @"2026-12-05", @"北京时间跨日归到 12-05");
    // 2026-12-04 23:30 北京时间 = 2026-12-04T15:30:00Z，仍是 12-04
    NSTimeInterval t2 = 1796398200;
    eqStr([DeskUsageStore dayKeyAt:t2], @"2026-12-04", @"北京时间 23:30 仍是 12-04");
}

static void testStore(void) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"verify_usage_%ld", (long)getpid()]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [dir stringByAppendingPathComponent:@"usage.json"];
    DeskUsageStore *s = [[DeskUsageStore alloc] initWithPath:path];
    ok([s load], @"空账本 load 应成功");

    // 相对「今天」构造，避免 7 天保留期生效后固定旧日期样本被裁掉导致测试失效。
    NSTimeInterval realNow = [NSDate date].timeIntervalSince1970;
    long todayIdx = (long)floor((realNow + 8 * 3600) / 86400.0);
    NSTimeInterval now = todayIdx * 86400.0 - 8 * 3600 + 30 * 60; // 北京今天 00:30
    [s notePrompt:1000 completion:200 source:@"磁盘分类" model:@"LongCat-2.5"
         provider:@"LongCat" ok:YES at:now];
    [s notePrompt:500 completion:100 source:@"告警解读" model:@"MiniMax-M3"
         provider:@"MiniMax" ok:YES at:now + 60];
    [s notePrompt:0 completion:0 source:@"油价同步" model:@"LongCat-2.5"
         provider:@"LongCat" ok:NO at:now + 120];

    DeskUsageSnapshot *snap = [s snapshotAt:now + 120];
    eqInt(snap.totalTokens, 1800, @"累计 token = 1200+600+0");
    eqInt(snap.totalCalls, 3, @"累计调用 3 次（含失败）");
    eqInt(snap.todayTokens, 1800, @"今日 token");
    eqInt(snap.todayCalls, 3, @"今日调用");

    // 次日：今日归零，累计不变
    NSTimeInterval next = now + 24 * 3600;
    DeskUsageSnapshot *snap2 = [s snapshotAt:next];
    eqInt(snap2.totalTokens, 1800, @"跨日累计不变");
    eqInt(snap2.todayTokens, 0, @"跨日今日归零");
    eqInt(snap2.todayCalls, 0, @"跨日今日调用归零");

    ok([s save], @"save 应成功");
    ok([[NSFileManager defaultManager] fileExistsAtPath:path], @"账本文件应存在");
    NSDictionary *attr = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    eqInt((attr.filePosixPermissions & 0777), 0600, @"账本权限 0600");

    // 重载后数据一致
    DeskUsageStore *s2 = [[DeskUsageStore alloc] initWithPath:path];
    ok([s2 load], @"重载应成功");
    DeskUsageSnapshot *snap3 = [s2 snapshotAt:now + 120];
    eqInt(snap3.totalTokens, 1800, @"重载后累计一致");
    eqInt(snap3.totalCalls, 3, @"重载后调用次数一致");

    // 明细：最近流水按时间倒序
    NSArray *recent = [s2 recentEvents:2];
    eqInt((long)recent.count, 2, @"最近 2 条流水");
    DeskUsageEvent *latest = recent.firstObject;
    eqStr(latest.source, @"油价同步", @"最新一条来源正确");
    ok(latest.at >= [recent[1] at], @"流水按时间倒序");

    // 按来源 / 模型聚合
    NSString *day = [DeskUsageStore dayKeyAt:now];
    NSArray<DeskUsageBucket *> *bySrc = [s2 bucketsForDay:day bySource:YES];
    eqInt((long)bySrc.count, 3, @"今日 3 个来源");
    eqInt(bySrc.firstObject.tokens, 1200, @"来源聚合按 token 降序，磁盘分类 1200 居首");
    eqStr(bySrc.firstObject.name, @"磁盘分类", @"来源聚合首项名称");
    NSArray<DeskUsageBucket *> *byModel = [s2 bucketsForDay:day bySource:NO];
    eqInt((long)byModel.count, 2, @"今日 2 个模型");
    eqInt(byModel.firstObject.tokens, 1200, @"模型聚合 LongCat 1200 居首");
    eqStr(byModel.firstObject.name, @"LongCat-2.5", @"模型聚合首项名称");

    // 跨日 bucket：次日应为空
    NSArray *nextBuckets = [s2 bucketsForDay:[DeskUsageStore dayKeyAt:next] bySource:YES];
    eqInt((long)nextBuckets.count, 0, @"跨日 bucket 为空");

    // 近 7 天每日 token：末位是今天，索引 0 = 6 天前。
    NSArray<NSNumber *> *days = [s2 dailyTotalsForDays:7 at:now + 120];
    eqInt((long)days.count, 7, @"近 7 天数组长度 7");
    eqInt(days.lastObject.integerValue, 1800, @"近 7 天末位 = 今日 1800");
    eqInt(days[5].integerValue, 0, @"昨日无调用 = 0");
    eqInt(days[0].integerValue, 0, @"6 天前无调用 = 0");
    NSArray<NSNumber *> *daysNext = [s2 dailyTotalsForDays:7 at:next];
    eqInt(daysNext.lastObject.integerValue, 0, @"跨日后新今日 = 0");
    eqInt(daysNext[6 - 1].integerValue, 1800, @"跨日后原今日挪到昨日位 = 1800");

    // 快照新字段：来源 TOP1 + 最近一条。
    eqStr(snap.topSourceName, @"磁盘分类", @"今日来源 TOP1 = 磁盘分类");
    eqInt(snap.topSourceTokens, 1200, @"今日来源 TOP1 token = 1200");
    eqStr(snap.lastEvent.source, @"油价同步", @"最近一条 = 油价同步");
    eqInt((long)snap.dailyTokens.count, 7, @"快照带 7 天数据");
    eqInt(snap.dailyTokens.lastObject.integerValue, 1800, @"快照末位 = 今日");

    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
}

// 7 天保留期：早于「今天-6」的流水一律丢弃，盘上和内存都不留。
static void testRetention(void) {
    NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                     [NSString stringWithFormat:@"verify_usage_retention_%ld", (long)getpid()]];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *path = [dir stringByAppendingPathComponent:@"usage.json"];
    NSTimeInterval realNow = [NSDate date].timeIntervalSince1970;
    long todayIdx = (long)floor((realNow + 8 * 3600) / 86400.0);
    NSTimeInterval today = todayIdx * 86400.0 - 8 * 3600 + 3600; // 北京今天 01:00
    // 直接写一份含超期流水的旧账本（模拟历史遗留文件），验证 load 时就地裁剪。
    NSArray *rows = @[
        @{@"at": @(today),             @"day": @"今",     @"source": @"今天",    @"model": @"m", @"provider": @"p", @"p": @100, @"c": @10, @"ok": @YES},
        @{@"at": @(today - 6 * 86400), @"day": @"六天前", @"source": @"六天前",  @"model": @"m", @"provider": @"p", @"p": @200, @"c": @20, @"ok": @YES},
        @{@"at": @(today - 7 * 86400), @"day": @"七天前", @"source": @"七天前",  @"model": @"m", @"provider": @"p", @"p": @300, @"c": @30, @"ok": @YES},
        @{@"at": @(today - 30 * 86400),@"day": @"三十天前",@"source": @"三十天前",@"model": @"m", @"provider": @"p", @"p": @400, @"c": @40, @"ok": @YES},
    ];
    NSData *old = [NSJSONSerialization dataWithJSONObject:@{@"schemaVersion": @1, @"events": rows}
                                                  options:0 error:NULL];
    ok([old writeToFile:path options:NSDataWritingAtomic error:NULL], @"旧账本写入成功");

    DeskUsageStore *s = [[DeskUsageStore alloc] initWithPath:path];
    ok([s load], @"含超期流水的账本 load 应成功");
    DeskUsageSnapshot *snap = [s snapshotAt:today];
    eqInt(snap.totalCalls, 2, @"load 后只剩今天 + 6 天前");
    eqInt(snap.totalTokens, 330, @"load 后 token = 110 + 220");
    eqInt([s pruneOldEventsAt:today], 0, @"再裁一次是幂等的（已无旧流水）");

    // 写盘后：盘上 JSON 与 .bak 都不应含被裁掉的来源。
    ok([s save], @"裁剪后 save 应成功");
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *json = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    ok([json rangeOfString:@"七天前"].location == NSNotFound, @"盘上无七天前流水");
    ok([json rangeOfString:@"三十天前"].location == NSNotFound, @"盘上无三十天前流水");
    NSString *bakPath = [path stringByAppendingString:@".bak"];
    NSData *bakData = [NSData dataWithContentsOfFile:bakPath];
    NSString *bak = [[NSString alloc] initWithData:bakData encoding:NSUTF8StringEncoding];
    ok([bak rangeOfString:@"三十天前"].location == NSNotFound, @".bak 无三十天前流水");

    // 重新 load 也不该把这些旧流水读回来（内存 + 盘双向干净）。
    DeskUsageStore *s2 = [[DeskUsageStore alloc] initWithPath:path];
    ok([s2 load], @"裁剪后的账本 load 应成功");
    DeskUsageSnapshot *snap2 = [s2 snapshotAt:today];
    eqInt(snap2.totalCalls, 2, @"重载后仍只有 2 条");
    eqInt(snap2.totalTokens, 330, @"重载后 token 仍 330");

    [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
}

static void testPlace(void) {
    DeskPlace p = DeskPlaceDefaultForKind(DeskPlaceKindUsage);
    eqInt(p.corner, 0, @"Token 卡默认左上");
    eqInt((long)p.dx, 16, @"Token 卡默认 dx=16");
    eqInt((long)p.dy, 160, @"Token 卡默认 dy=160（签到下方）");
    // 不覆盖既有锚点
    eqInt(DeskPlaceDefaultForKind(DeskPlaceKindCredits).corner, 0, @"签到仍左上");
    eqInt(DeskPlaceDefaultForKind(DeskPlaceKindMonitor).corner, 3, @"监视器仍右下");
    eqInt(DeskPlaceDefaultForKind(DeskPlaceKindPay).corner, 2, @"金钱仍左下");
}

int main(void) {
    @autoreleasepool {
        testUsageParse();
        testDayKey();
        testStore();
        testRetention();
        testPlace();
        printf("verify_usage: %d passed, %d failed\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
