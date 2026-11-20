// 节假日日历命令行：查 active / 看内置表 / 真实模型同步（写 App 同款缓存）。
// 用法：
//   try_holidays status          当前年份 active 日历（缓存→内置，不联网）
//   try_holidays builtin <year>  内置表全文
//   try_holidays sync [year]     真实模型同步（需已配 Key；默认当年），成功覆盖缓存
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"
#import "model_client.h"

static NSString *DataDir(void) {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"DeskBoard"];
}

static void PrintCal(DeskHolidayCalendar *c) {
    if (!c) { printf("（无日历：纯周末口径）\n"); return; }
    printf("%ld 年 · 来源 %s · 假日 %ld 天 · 调休 %lu 天\n",
           (long)c.year, c.source.UTF8String, (long)c.totalHolidayDays,
           (unsigned long)c.swapWorkdayKeys.count);
    for (DeskHoliday *h in c.holidays) {
        printf("  %-6s %04ld-%02ld-%02ld ~ %04ld-%02ld-%02ld（%ld 天）\n", h.name.UTF8String,
               (long)(h.startKey/10000), (long)((h.startKey/100)%100), (long)(h.startKey%100),
               (long)(h.endKey/10000), (long)((h.endKey/100)%100), (long)(h.endKey%100), (long)h.days);
    }
    printf("  调休上班：");
    for (NSNumber *k in c.swapWorkdayKeys) {
        printf("%ld/%ld ", (long)((k.integerValue/100)%100), (long)(k.integerValue%100));
    }
    printf("\n");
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
        NSInteger year = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
        NSString *cacheDir = [DataDir() stringByAppendingPathComponent:@"Holidays"];
        if ([cmd isEqualToString:@"builtin"]) {
            if (argc > 2) year = atoi(argv[2]);
            PrintCal(DeskHolidayBuiltinCalendar(year));
            return 0;
        }
        if ([cmd isEqualToString:@"status"]) {
            DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:cacheDir];
            printf("缓存目录：%s\n", cacheDir.UTF8String);
            PrintCal([sync activeCalendarForYear:year]);
            return 0;
        }
        if ([cmd isEqualToString:@"sync"]) {
            if (argc > 2) year = atoi(argv[2]);
            DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:
                [DataDir() stringByAppendingPathComponent:@"Models/models.json"]];
            [cfg load];
            DeskModelRoute *route = cfg.activeRoute;
            if (!route) { fprintf(stderr, "默认模型未配置 Key（先跑 try_models set）\n"); return 1; }
            printf("同步 %ld 年（%s · %s）…\n", (long)year, route.providerName.UTF8String, route.model.UTF8String);
            DeskHolidaySync *sync = [[DeskHolidaySync alloc] initWithCacheDir:cacheDir];
            sync.onLog = ^(NSString *m) { printf("  %s\n", m.UTF8String); };
            __block BOOL done = NO; __block BOOL ok = NO;
            sync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
                ok = (err == nil); done = YES;
                PrintCal(active);
                if (err) fprintf(stderr, "失败：%s\n", err.localizedDescription.UTF8String);
            };
            [sync syncYear:year route:route];
            if (!WaitDone(&done, 45)) { fprintf(stderr, "超时\n"); return 1; }
            return ok ? 0 : 1;
        }
        fprintf(stderr, "用法：try_holidays <status|builtin|sync> [year]\n");
        return 2;
    }
}
