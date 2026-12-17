// 能耗卡片"数据不准"的取证探针：同一窗口内对比三套内核计数与旧估算公式。
// 只读、不改状态。跑法：clang -fobjc-arc -framework Foundation -o /tmp/probe_energy_live tools/probe_energy_live.m && /tmp/probe_energy_live
#import <Foundation/Foundation.h>
#import <libproc.h>
#import <mach/mach_time.h>

typedef struct {
    uint64_t energyNj, billed, serviced, cycles, instr, cpuTicks, wakeups;
} Snap;

static int SampleAll(NSMutableDictionary<NSNumber *, NSValue *> *out, int *denied) {
    int cap = proc_listallpids(NULL, 0);
    if (cap <= 0) return 0;
    pid_t *pids = calloc((size_t)cap * 2 + 64, sizeof(pid_t));
    int n = proc_listallpids(pids, (int)((cap * 2 + 64) * sizeof(pid_t)));
    int readable = 0;
    *denied = 0;
    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct rusage_info_v6 ru;
        memset(&ru, 0, sizeof(ru));
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) != 0) { (*denied)++; continue; }
        readable++;
        Snap s = { ru.ri_energy_nj, ru.ri_billed_energy, ru.ri_serviced_energy,
                   ru.ri_cycles, ru.ri_instructions,
                   ru.ri_user_time + ru.ri_system_time,
                   ru.ri_pkg_idle_wkups + ru.ri_interrupt_wkups };
        out[@(pid)] = [NSValue valueWithBytes:&s objCType:@encode(Snap)];
    }
    free(pids);
    return readable;
}

static NSString *NameOf(pid_t pid) {
    char buf[256] = {0};
    if (proc_name(pid, buf, sizeof(buf)) > 0) return [NSString stringWithUTF8String:buf] ?: @"?";
    return @"?";
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        double window = argc > 1 ? atof(argv[1]) : 10.0;
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        double nsPerTick = (double)tb.numer / (double)tb.denom;

        NSMutableDictionary<NSNumber *, NSValue *> *a = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSNumber *, NSValue *> *b = [NSMutableDictionary dictionary];
        int deniedA = 0, deniedB = 0;
        uint64_t t0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        int ra = SampleAll(a, &deniedA);
        printf("第一次采样：可读 %d / 被拒 %d\n", ra, deniedA);
        sleep((unsigned)window);
        int rb = SampleAll(b, &deniedB);
        uint64_t t1 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        double dt = (double)(t1 - t0) / 1e9;
        printf("第二次采样：可读 %d / 被拒 %d，窗口 %.2fs\n\n", rb, deniedB, dt);

        double sumNj = 0, sumBilled = 0, sumServiced = 0, sumOld = 0, sumCpu = 0;
        int nzNj = 0, nzBilled = 0, nzServiced = 0, zeroAbsNj = 0, noBaseline = 0, regress = 0;
        NSMutableArray *rows = [NSMutableArray array];
        for (NSNumber *k in b) {
            NSValue *va = a[k];
            if (!va) { noBaseline++; continue; }
            Snap sa, sb;
            [va getValue:&sa];
            [b[k] getValue:&sb];
            if (sb.energyNj == 0) zeroAbsNj++;
            if (sb.energyNj < sa.energyNj) regress++;
            uint64_t dNj = sb.energyNj - sa.energyNj;
            uint64_t dB = sb.billed >= sa.billed ? sb.billed - sa.billed : 0;
            uint64_t dS = sb.serviced >= sa.serviced ? sb.serviced - sa.serviced : 0;
            double wNj = (double)dNj / 1e9 / dt;
            double wB = (double)dB / 1e9 / dt;
            double wS = (double)dS / 1e9 / dt;
            double cpu = (double)(sb.cpuTicks - sa.cpuTicks) * nsPerTick / (dt * 1e9) * 100.0;
            double wk = (double)(sb.wakeups - sa.wakeups) / dt;
            double old = cpu + wk * 0.08;
            sumNj += wNj; sumBilled += wB; sumServiced += wS; sumOld += old; sumCpu += cpu;
            if (dNj > 0) nzNj++;
            if (dB > 0) nzBilled++;
            if (dS > 0) nzServiced++;
            [rows addObject:@{ @"pid": k, @"name": NameOf((pid_t)k.intValue),
                               @"nj": @(wNj), @"billed": @(wB), @"serviced": @(wS),
                               @"cpu": @(cpu), @"wk": @(wk), @"old": @(old) }];
        }

        printf("—— 覆盖率 ——\n");
        printf("有基线的进程 %lu，其中：\n", (unsigned long)(rows.count));
        printf("  ri_energy_nj  绝对值恒为 0 的进程：%d\n", zeroAbsNj);
        printf("  ri_energy_nj  本窗口有增量：%d\n", nzNj);
        printf("  ri_billed_energy 有增量：%d\n", nzBilled);
        printf("  ri_serviced_energy 有增量：%d\n", nzServiced);
        printf("  计数器回退（进程重建/异常）：%d\n", regress);
        printf("  第二次才出现、没有基线：%d\n\n", noBaseline);

        printf("—— 合计（瓦）——\n");
        printf("  ri_energy_nj      %10.4f W\n", sumNj);
        printf("  ri_billed_energy  %10.4f W\n", sumBilled);
        printf("  ri_serviced_energy%10.4f W\n", sumServiced);
        printf("  旧公式 cpu+wk*0.08 %10.4f （无单位）\n", sumOld);
        printf("  合计 CPU%%         %10.2f %%\n\n", sumCpu);

        NSArray *byNj = [rows sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"nj" ascending:NO]]];

        printf("—— 生命周期平均功率（ri_energy_nj 绝对值 ÷ 进程已运行秒数）——\n");
        uint64_t nowTicks = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        NSMutableArray *aged = [NSMutableArray array];
        for (NSNumber *k in b) {
            struct rusage_info_v6 ru;
            memset(&ru, 0, sizeof(ru));
            if (proc_pid_rusage((pid_t)k.intValue, RUSAGE_INFO_V6, (rusage_info_t *)&ru) != 0) continue;
            if (!ru.ri_proc_start_abstime || ru.ri_proc_start_abstime >= nowTicks) continue;
            double age = (double)(nowTicks - ru.ri_proc_start_abstime) * nsPerTick / 1e9;
            if (age < 600) continue;   // 只看跑了 10 分钟以上的，寿命均值才有意义
            [aged addObject:@{ @"name": NameOf((pid_t)k.intValue), @"age": @(age),
                               @"nj": @(ru.ri_energy_nj), @"w": @((double)ru.ri_energy_nj / 1e9 / age),
                               @"cpuTicks": @(ru.ri_user_time + ru.ri_system_time) }];
        }
        [aged sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"w" ascending:NO]]];
        printf("跑了 10 分钟以上的进程 %lu 个，寿命平均功率合计 %.4f W\n",
               (unsigned long)aged.count, [[aged valueForKeyPath:@"@sum.w"] doubleValue]);
        for (int i = 0; i < 10 && i < (int)aged.count; i++) {
            NSDictionary *r = aged[i];
            printf("  %-28s 跑了 %6.0f 分钟  累计 %10.3f J  寿命均 %8.5f W  累计CPU %6.1f 秒\n",
                   [r[@"name"] UTF8String], [r[@"age"] doubleValue] / 60.0,
                   [r[@"nj"] doubleValue] / 1e9, [r[@"w"] doubleValue],
                   (double)[r[@"cpuTicks"] unsignedLongLongValue] * nsPerTick / 1e9);
        }

        printf("\n—— ri_energy_nj 前 12 名 ——\n");
        for (int i = 0; i < 12 && i < (int)byNj.count; i++) {
            NSDictionary *r = byNj[i];
            printf("  %-28s %8.4f W  cpu %6.1f%%  旧公式 %7.2f  wk %7.1f/s\n",
                   [r[@"name"] UTF8String], [r[@"nj"] doubleValue],
                   [r[@"cpu"] doubleValue], [r[@"old"] doubleValue], [r[@"wk"] doubleValue]);
        }

        NSArray *byCpu = [rows sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"cpu" ascending:NO]]];
        printf("\n—— CPU%% 前 12 名（对照：这些进程在能耗榜上排第几）——\n");
        for (int i = 0; i < 12 && i < (int)byCpu.count; i++) {
            NSDictionary *r = byCpu[i];
            NSUInteger rank = [byNj indexOfObject:r];
            printf("  %-28s cpu %6.1f%%  能耗 %8.4f W  能耗榜第 %lu 名\n",
                   [r[@"name"] UTF8String], [r[@"cpu"] doubleValue],
                   [r[@"nj"] doubleValue], (unsigned long)(rank == NSNotFound ? 0 : rank + 1));
        }
        return 0;
    }
}
