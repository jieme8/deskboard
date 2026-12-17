// 整机真实功耗基准：IOReport Energy 组（CPU/GPU/ANE 等），用来对照「每进程 ri_energy_nj 之和」。
// 符号不在 SDK 头里，全部 dlsym；拿不到就明说拿不到。
#import <Foundation/Foundation.h>
#import <dlfcn.h>

typedef void *IOReportChannelRef;
typedef void *IOReportSubscriptionRef;
typedef CFDictionaryRef (*CopyChannelsFn)(CFStringRef, CFStringRef);
typedef IOReportSubscriptionRef (*CreateSubFn)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
typedef CFDictionaryRef (*CreateSamplesFn)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
typedef CFDictionaryRef (*CreateDeltaFn)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
typedef CFStringRef (*GetStrFn)(IOReportChannelRef);
typedef long long (*GetIntFn)(IOReportChannelRef, int);
typedef int (*IterateFn)(CFDictionaryRef, void (^)(IOReportChannelRef));

static void *Lib;
static void Sym(const char *n, void **out) { *out = Lib ? dlsym(Lib, n) : NULL; }

int main(int argc, const char **argv) {
    @autoreleasepool {
        double window = argc > 1 ? atof(argv[1]) : 10.0;
        Lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW);
        if (!Lib) { printf("dlopen libIOReport 失败：%s\n", dlerror()); return 2; }

        CopyChannelsFn fCopy; CreateSubFn fSub; CreateSamplesFn fSamples; CreateDeltaFn fDelta;
        GetStrFn fGroup, fSubGroup, fName, fUnit; GetIntFn fInt; IterateFn fIter;
        Sym("IOReportCopyChannelsInGroup", (void **)&fCopy);
        Sym("IOReportCreateSubscription", (void **)&fSub);
        Sym("IOReportCreateSamples", (void **)&fSamples);
        Sym("IOReportCreateSamplesDelta", (void **)&fDelta);
        Sym("IOReportChannelGetGroup", (void **)&fGroup);
        Sym("IOReportChannelGetSubGroup", (void **)&fSubGroup);
        Sym("IOReportChannelGetChannelName", (void **)&fName);
        Sym("IOReportChannelGetUnitLabel", (void **)&fUnit);
        Sym("IOReportSimpleGetIntegerValue", (void **)&fInt);
        Sym("IOReportIterate", (void **)&fIter);
        printf("符号：Copy=%p Sub=%p Samples=%p Delta=%p Name=%p Unit=%p Int=%p Iterate=%p\n",
               (void *)fCopy, (void *)fSub, (void *)fSamples, (void *)fDelta,
               (void *)fName, (void *)fUnit, (void *)fInt, (void *)fIter);
        if (!fCopy || !fSub || !fSamples || !fDelta || !fInt || !fIter) { printf("符号不全，放弃\n"); return 3; }

        CFMutableDictionaryRef chans = (CFMutableDictionaryRef)fCopy(CFSTR("Energy"), NULL);
        if (!chans) { printf("枚举不到 Energy 组\n"); return 4; }
        printf("Energy 组通道数：%ld\n", CFDictionaryGetCount(chans));

        // 订阅失败时先看清是 sub 还是 subbedChannels 的问题
        CFMutableDictionaryRef subbed = NULL;
        IOReportSubscriptionRef sub = fSub(NULL, chans, &subbed, 0, NULL);
        printf("订阅：sub=%p subbed=%p（subbed 通道数 %ld）\n", sub, subbed,
               subbed ? CFDictionaryGetCount(subbed) : -1);
        if (!sub || !subbed) {
            CopyChannelsFn fAll; Sym("IOReportCopyAllChannels", (void **)&fAll);
            printf("\nIOReportCopyAllChannels=%p\n", (void *)fAll);
            if (fAll) {
                CFMutableDictionaryRef all = (CFMutableDictionaryRef)((CFDictionaryRef (*)(uint64_t, uint64_t))fAll)(0, 0);
                printf("全部通道数：%ld\n", all ? CFDictionaryGetCount(all) : -1);
                if (all && fIter && fGroup) {
                    NSMutableSet *gs = [NSMutableSet set];
                    fIter(all, ^(IOReportChannelRef ch) {
                        CFStringRef gcf = fGroup(ch);
                        CFStringRef sgcf = fSubGroup ? fSubGroup(ch) : NULL;
                        NSString *g = gcf ? (__bridge NSString *)gcf : @"-";
                        NSString *sg = sgcf ? (__bridge NSString *)sgcf : @"-";
                        [gs addObject:[NSString stringWithFormat:@"%@ / %@", g, sg]];
                    });
                    printf("出现的 group/subgroup：\n");
                    for (NSString *s in [gs.allObjects sortedArrayUsingSelector:@selector(compare:)])
                        printf("  %s\n", s.UTF8String);
                }
            }
            return 5;
        }

        CFDictionaryRef s1 = fSamples(sub, subbed, NULL);
        sleep((unsigned)window);
        CFDictionaryRef s2 = fSamples(sub, subbed, NULL);
        if (!s1 || !s2) { printf("取样失败\n"); return 6; }
        CFDictionaryRef delta = fDelta(s1, s2, NULL);
        if (!delta) { printf("求差失败\n"); return 7; }

        // 单位标签只打一次；IOReport 的 Energy 单位通常是 nJ 或 mJ
        __block double totalJ = 0;
        NSMutableArray *rows = [NSMutableArray array];
        fIter(delta, ^(IOReportChannelRef ch) {
            NSString *g = fGroup ? (__bridge NSString *)fGroup(ch) : @"-";
            NSString *sg = fSubGroup ? (__bridge NSString *)fSubGroup(ch) : @"-";
            NSString *nm = fName ? (__bridge NSString *)fName(ch) : @"-";
            NSString *unit = fUnit ? (__bridge NSString *)fUnit(ch) : @"-";
            long long v = fInt(ch, 0);
            if (v == 0) return;
            [rows addObject:@{ @"g": g, @"sg": sg, @"n": nm, @"u": unit, @"v": @(v) }];
        });
        printf("\n—— Energy 组有增量的通道（共 %lu 条）——\n", (unsigned long)rows.count);
        [rows sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"v" ascending:NO]]];
        for (int i = 0; i < 25 && i < (int)rows.count; i++) {
            NSDictionary *r = rows[i];
            printf("  %-12s / %-16s / %-28s %16lld %s\n",
                   [r[@"g"] UTF8String], [r[@"sg"] UTF8String], [r[@"n"] UTF8String],
                   [r[@"v"] longLongValue], [r[@"u"] UTF8String]);
        }
        // 按单位汇总，看能不能折成焦耳
        NSMutableDictionary<NSString *, NSNumber *> *byUnit = [NSMutableDictionary dictionary];
        for (NSDictionary *r in rows) {
            NSString *u = r[@"u"];
            byUnit[u] = @(byUnit[u].longLongValue + [r[@"v"] longLongValue]);
        }
        printf("\n—— 按单位汇总 ——\n");
        for (NSString *u in byUnit) printf("  %-8s %18lld\n", u.UTF8String, byUnit[u].longLongValue);
        printf("\n窗口 %.0f 秒\n", window);
        return 0;
    }
}
