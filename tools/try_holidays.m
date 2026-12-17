// 工资基准命令行：查 active / 看内置表 / 真实模型同步（写 App 同款缓存）。
// 用法：
//   try_holidays wage status          当前 active 工资基准（缓存→内置，不联网）
//   try_holidays wage builtin         内置官方核对值全文
//   try_holidays wage sync            真实模型同步（需已配 Key），成功覆盖缓存
#import <Foundation/Foundation.h>
#import "holiday_calendar.h"
#import "wage_benchmark.h"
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

static void PrintWage(DeskWageBenchmark *w) {
    if (!w) { printf("（无工资基准）\n"); return; }
    printf("来源 %s · %ld 年度 · 最低 %.0f/%.0f · 社平 %.0f · 基数 %.0f–%.0f\n",
           w.source.UTF8String, (long)w.socialAverageYear,
           w.minWageMonthly, w.minWageHourly, w.socialAverage, w.socBaseLow, w.socBaseHigh);
    if (w.note.length) printf("  note：%s\n", w.note.UTF8String);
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
        if ([cmd isEqualToString:@"wage"]) {
            NSString *sub = argc > 2 ? @(argv[2]) : @"status";
            if ([sub isEqualToString:@"builtin"]) {
                PrintWage(DeskWageBuiltin());
                return 0;
            }
            if ([sub isEqualToString:@"status"]) {
                DeskWageSync *sync = [[DeskWageSync alloc] initWithCacheDir:cacheDir];
                sync.onLog = ^(NSString *m) { printf("  %s\n", m.UTF8String); };
                printf("缓存目录：%s\n", cacheDir.UTF8String);
                PrintWage([sync activeBenchmark]);
                return 0;
            }
            if ([sub isEqualToString:@"sync"]) {
                DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:
                    [DataDir() stringByAppendingPathComponent:@"Models/models.json"]];
                [cfg load];
                DeskModelRoute *route = cfg.activeRoute;
                if (!route) { fprintf(stderr, "默认模型未配置 Key（先跑 try_models set）\n"); return 1; }
                printf("同步工资基准（%s · %s）…\n", route.providerName.UTF8String, route.model.UTF8String);
                DeskWageSync *sync = [[DeskWageSync alloc] initWithCacheDir:cacheDir];
                sync.onLog = ^(NSString *m) { printf("  %s\n", m.UTF8String); };
                __block BOOL done = NO; __block BOOL ok = NO;
                sync.onSyncDone = ^(DeskWageBenchmark *active, NSError *err) {
                    ok = (err == nil); done = YES;
                    PrintWage(active);
                    if (err) fprintf(stderr, "失败：%s\n", err.localizedDescription.UTF8String);
                };
                [sync syncWithRoute:route];
                if (!WaitDone(&done, 150)) { fprintf(stderr, "超时\n"); return 1; }
                return ok ? 0 : 1;
            }
            fprintf(stderr, "用法：try_holidays wage <status|builtin|sync>\n");
            return 2;
        }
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
        fprintf(stderr, "用法：try_holidays <status|builtin|sync|wage> [year]\n");
        return 2;
    }
}
