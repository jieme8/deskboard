// 验证两个假设：
//  H1 ri_energy_nj 是"懒刷新"的：增量成批到达，窗口越短读数越低。
//  H2 ri_proc_start_abstime 的单位（刻度 vs 纳秒），procs.m:513 的换算是否成立。
#import <Foundation/Foundation.h>
#import <libproc.h>
#import <mach/mach_time.h>

typedef struct { uint64_t nj, billed, cpu; } Snap;

static NSDictionary<NSNumber *, NSValue *> *Sample(void) {
    int cap = proc_listallpids(NULL, 0);
    pid_t *pids = calloc((size_t)cap * 2 + 64, sizeof(pid_t));
    int n = proc_listallpids(pids, (int)((cap * 2 + 64) * sizeof(pid_t)));
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    for (int i = 0; i < n; i++) {
        pid_t pid = pids[i];
        if (pid <= 0) continue;
        struct rusage_info_v6 ru;
        memset(&ru, 0, sizeof(ru));
        if (proc_pid_rusage(pid, RUSAGE_INFO_V6, (rusage_info_t *)&ru) != 0) continue;
        Snap s = { ru.ri_energy_nj, ru.ri_billed_energy, ru.ri_user_time + ru.ri_system_time };
        out[@(pid)] = [NSValue valueWithBytes:&s objCType:@encode(Snap)];
    }
    free(pids);
    return out;
}

static NSString *NameOf(pid_t pid) {
    char buf[256] = {0};
    return proc_name(pid, buf, sizeof(buf)) > 0 ? ([NSString stringWithUTF8String:buf] ?: @"?") : @"?";
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        int rounds = argc > 1 ? atoi(argv[1]) : 6;
        double gap = argc > 2 ? atof(argv[2]) : 10.0;
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);
        double nsPerTick = (double)tb.numer / (double)tb.denom;
        printf("timebase %u/%u → 1 刻度 = %.4f ns\n\n", tb.numer, tb.denom, nsPerTick);

        // —— H2：start_abstime 单位 ——
        struct rusage_info_v6 self;
        memset(&self, 0, sizeof(self));
        uint64_t absNow = mach_absolute_time();
        uint64_t monoNs = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
        if (proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&self) == 0) {
            double asTicks = (double)(absNow - self.ri_proc_start_abstime) * nsPerTick / 1e9;
            double asNs = (double)(monoNs - self.ri_proc_start_abstime) / 1e9;
            printf("本进程启动至今：按刻度算 %.3f 秒 / 按纳秒算 %.3f 秒（真实约 %.1f 秒）\n",
                   asTicks, asNs, (double)(monoNs - self.ri_proc_start_abstime) / 1e9);
            printf("procs.m 现在用的是 clock_gettime_nsec_np(MONOTONIC_RAW) 当刻度 → 得出的年龄会是 %.1f 秒\n\n",
                   (double)(monoNs - self.ri_proc_start_abstime) * nsPerTick / 1e9);
        }

        // —— H1：逐拍增量 ——
        NSDictionary *prev = Sample();
        uint64_t tPrev = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
        double cumNj = 0, cumCpu = 0;
        // 跟踪 3 个在跑得最久的进程，看它们每一拍的增量是否成批
        NSMutableArray<NSNumber *> *watch = [NSMutableArray array];
        for (NSNumber *k in prev) {
            char buf[256] = {0};
            if (proc_name((pid_t)k.intValue, buf, sizeof(buf)) > 0) {
                NSString *nm = [NSString stringWithUTF8String:buf];
                if ([nm isEqualToString:@"DeskBoard"] || [nm hasPrefix:@"Electron"] ||
                    [nm isEqualToString:@"Wallspace"] || [nm isEqualToString:@"Finder"]) {
                    [watch addObject:k];
                    if (watch.count >= 4) break;
                }
            }
        }
        printf("逐拍增量（每 %.0f 秒一拍），观察是否成批到达：\n", gap);
        for (int r = 0; r < rounds; r++) {
            sleep((unsigned)gap);
            NSDictionary *cur = Sample();
            uint64_t tNow = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            double dt = (double)(tNow - tPrev) / 1e9;
            double sumNj = 0, sumCpu = 0;
            int nz = 0;
            for (NSNumber *k in cur) {
                NSValue *pv = prev[k];
                if (!pv) continue;
                Snap a, b;
                [pv getValue:&a];
                [cur[k] getValue:&b];
                if (b.nj < a.nj) continue;
                double w = (double)(b.nj - a.nj) / 1e9 / dt;
                if (w > 0) nz++;
                sumNj += w;
                sumCpu += (double)(b.cpu - a.cpu) * nsPerTick / (dt * 1e9) * 100.0;
            }
            cumNj += sumNj * dt; cumCpu += sumCpu * dt;
            printf("  第 %d 拍 %5.1fs：合计 %7.4f W  有增量进程 %3d  合计CPU %6.1f%%   ",
                   r + 1, dt, sumNj, nz, sumCpu);
            for (NSNumber *k in watch) {
                NSValue *pv = prev[k]; NSValue *cv = cur[k];
                if (!pv || !cv) continue;
                Snap a, b; [pv getValue:&a]; [cv getValue:&b];
                printf("%s=%.4f ", NameOf((pid_t)k.intValue).UTF8String,
                       b.nj >= a.nj ? (double)(b.nj - a.nj) / 1e9 / dt : -1.0);
            }
            printf("\n");
            prev = cur; tPrev = tNow;
        }
        printf("\n全程累计 %.1f J / 合计CPU %.0f 秒\n", cumNj, cumCpu / 100.0);
        return 0;
    }
}
