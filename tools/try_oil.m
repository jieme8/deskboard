// 上海 92 号汽油命令行：用 App 自己的代码真跑一遍「模型联网取数 → 官网复核 → 落缓存」。
// 这条链路和 App 里跑的是同一套（model_client 的 Anthropic 通道 + oil_price 的同步编排）。
// 用法：
//   try_oil status      当前生效值与来源（缓存→内置，不联网）
//   try_oil sync        真实同步一次（需已配 Key；模型联网 → 官网复核 → 写缓存）
//   try_oil check       跑一次「每日更新」判定（今天成功过就跳过，不联网）
#import <Foundation/Foundation.h>
#import "oil_price.h"
#import "model_config.h"
#import "model_client.h"
#import "holiday_calendar.h"

static NSString *DataDir(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"DeskBoard"];
}

static void PrintPrice(DeskOilPrice *p, const char *tag) {
    if (!p) { printf("%s（无值）\n", tag); return; }
    printf("%s92# %.2f 元/升（上次 %.2f）· 生效 %04ld-%02ld-%02ld · %s · %s · %s\n",
           tag, p.price92, p.previousPrice92,
           (long)(p.effectiveKey / 10000), (long)((p.effectiveKey / 100) % 100), (long)(p.effectiveKey % 100),
           p.source.UTF8String, DeskOilTrendText(p.trend).UTF8String,
           p.trendReason.length ? p.trendReason.UTF8String : "（无依据）");
    if (p.sourceURL.length) printf("    来源链接 %s\n", p.sourceURL.UTF8String);
    if (p.docNumber.length) printf("    文号 %s\n", p.docNumber.UTF8String);
}

static BOOL WaitDone(BOOL *done, double timeout) {
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!*done && [limit timeIntervalSinceNow] > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return *done;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *cmd = argc > 1 ? @(argv[1]) : @"status";
        NSString *cacheDir = [DataDir() stringByAppendingPathComponent:@"Oil"];
        DeskOilSync *sync = [[DeskOilSync alloc] initWithCacheDir:cacheDir];
        __block BOOL done = NO;
        __block DeskOilPrice *result = nil;
        __block NSError *resultErr = nil;
        sync.onLog = ^(NSString *m) { printf("  · %s\n", m.UTF8String); };
        sync.onSyncDone = ^(DeskOilPrice *active, NSError *err) {
            result = active; resultErr = err; done = YES;
        };

        if ([cmd isEqualToString:@"status"]) {
            PrintPrice([sync activePrice], "当前生效：");
            printf("上次成功同步日：%ld（今天 %ld）\n", (long)DeskOilLastSyncDay(cacheDir),
                   (long)DeskOilTodayKey());
            printf("该不该联网更新：%s\n", DeskOilShouldSyncNow(cacheDir) ? "要" : "不用（今天已更新过或退避中）");
            return 0;
        }

        if ([cmd isEqualToString:@"check"]) {
            printf("每日更新判定：%s\n", DeskOilShouldSyncNow(cacheDir) ? "今天要联网" : "今天不联网");
            [sync checkDailyIfNeededWithRoute:nil calendar:nil];
            WaitDone(&done, 5.0);
            printf("回调到值：%s\n", result ? "有" : "无");
            return 0;
        }

        // sync：真实模型链路
        NSString *cfgPath = [DataDir() stringByAppendingPathComponent:@"Models/models.json"];
        DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:cfgPath];
        [cfg load];
        DeskModelRoute *route = cfg.activeRoute;
        if (!route) { printf("没配 API Key —— 只能走官网直抓兜底\n"); }
        else {
            printf("用 %s / %s（联网搜索支持：%s）\n", route.model.UTF8String,
                   route.providerName.UTF8String,
                   DeskModelRouteSupportsServerWebSearch(route) ? "是" : "否");
        }
        DeskHolidayCalendar *cal = DeskHolidayBuiltinCalendar(
            [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]]);
        printf("开始同步（模型联网 → 官网复核 → 落缓存）…\n");
        [sync syncWithRoute:route calendar:cal];
        if (!WaitDone(&done, 300.0)) {
            printf("超时：5 分钟没等到结果\n");
            return 2;
        }
        if (resultErr) {
            printf("同步失败：%s\n", resultErr.localizedDescription.UTF8String);
            PrintPrice([sync activePrice], "仍保留旧值：");
            return 1;
        }
        PrintPrice(result, "同步结果：");
        printf("今天该不该再联网：%s\n", DeskOilShouldSyncNow(cacheDir) ? "要（没成功过）" : "不用（今天已成功）");
        return 0;
    }
}
