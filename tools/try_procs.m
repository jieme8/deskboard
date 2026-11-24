// procs.m 的冒烟测试：跑两拍，把四个榜单打出来，并量每次采样花多少墙钟时间。
// 组件每 2 秒采一次，这一拍要是超过几十毫秒就得挪到后台队列。
// 用法：try_procs [N] —— 给 N 就走 soak 模式：连跑 N 拍并查泄漏（配合 GuardMalloc 查越界）。
#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import "procs.h"

static uint64_t Footprint(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return 0;
    return info.phys_footprint;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        DeskProcsMonitor *m = [[DeskProcsMonitor alloc] init];
        NSInteger soak = argc > 1 ? atoi(argv[1]) : 0;
        if (soak > 0) {
            // 泄漏判据：第 50 拍后驻留进入稳态，跑到 N 拍的增长必须 < 1MB。
            // pids 泄漏修复前每拍漏 ~7KB，300 拍 ~2MB，必红。
            uint64_t base = 0;
            for (NSInteger i = 1; i <= soak; i++) {
                @autoreleasepool { [m sample]; }
                if (i == 50) base = Footprint();
                usleep(100000);
            }
            uint64_t end = Footprint();
            if (base == 0 || end == 0) { printf("✗ footprint 读不到\n"); return 2; }
            double growthMB = (double)(end - base) / 1048576.0;
            printf("soak %ld 拍：footprint %.1fMB → %.1fMB（第 50 拍后增长 %+.2fMB）\n",
                   (long)soak, base / 1048576.0, end / 1048576.0, growthMB);
            if (growthMB > 1.0) { printf("✗ 疑似泄漏：增长超过 1MB\n"); return 1; }
            printf("✓ 无泄漏（增长 < 1MB）\n");
            return 0;
        }
        double t0 = CFAbsoluteTimeGetCurrent();
        [m sample];
        double first = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        printf("第一拍（只有基线）%.1fms\n", first);
        usleep(2500000);
        t0 = CFAbsoluteTimeGetCurrent();
        [m sample];
        double second = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0;
        printf("第二拍 %.1fms  可读 %ld 个 / 被拒 %ld 个\n",
               second, (long)m.readable, (long)m.denied);

        struct { const char *tag; NSArray<DeskProc *> *rows; } lists[] = {
            { "CPU %", [m topByCPU:5] },
            { "内存 MB", [m topByMem:5] },
            { "能耗 W", [m topByEnergy:5] },
            { "网络 连接数", [m topByNet:5] },
        };
        for (size_t i = 0; i < 4; i++) {
            printf("\n── 前 5：%s\n", lists[i].tag);
            for (DeskProc *p in lists[i].rows) {
                printf("  %-30s pid %-6d  cpu=%6.1f  mem=%7.1fM  e=%7.3fW  sk=%3ld\n",
                       p.name.UTF8String, (int)p.pid, p.cpu, p.mem / 1048576.0,
                       p.energy, (long)p.sockets);
            }
        }

        // 悬停气泡的介绍：拿真实 pid → proc_pidpath → 一句话。表/前缀写错时这里一眼能看出来。
        printf("\n── 悬停介绍（CPU 前 5 的真实进程）\n");
        for (DeskProc *p in [m topByCPU:5]) {
            NSString *path = DeskProcExecutablePath(p.pid);
            NSString *intro = DeskProcIntroText(p.name, path) ?: @"(nil：气泡不印这行)";
            NSString *origin = DeskProcOriginText(path) ?: @"(nil)";
            printf("  %s\n    %s\n    %s\n", p.name.UTF8String, intro.UTF8String, origin.UTF8String);
        }
        return 0;
    }
}
