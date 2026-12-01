// 真机探针：跑一次真实全盘扫描，把结果打出来。用法：
//   probe_disk            只扫描（不调模型）
//   probe_disk --model    扫描后用已配好的模型判前 N 条，验证模型链路
#import <Foundation/Foundation.h>
#import "disk_scan.h"
#import "disk_ai.h"
#import "model_config.h"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        BOOL useModel = (argc > 1 && strcmp(argv[1], "--model") == 0);
        NSString *cfg = [NSHomeDirectory() stringByAppendingPathComponent:
                         @"Library/Application Support/DeskBoard/Models/models.json"];
        DeskModelConfig *config = [[DeskModelConfig alloc] initWithPath:cfg];
        [config load];
        DeskDiskAI *ai = [[DeskDiskAI alloc] initWithConfig:config];
        ai.cacheDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:@"deskprobe"];
        [ai loadCache];

        fprintf(stderr, "→ 开始全盘扫描…\n");
        __block BOOL scanDone = NO;
        NSDate *t0 = [NSDate date];
        DeskDiskScanner *scanner = [[DeskDiskScanner alloc] init];
        scanner.onProgress = ^(NSString *phase, NSInteger done, NSInteger total) {
            fprintf(stderr, "  %s %ld/%ld\n", phase.UTF8String, (long)done, (long)total);
        };
        scanner.onFinish = ^(DeskDiskSnapshot *snap) {
            if (!snap) { fprintf(stderr, "扫描没有结果\n"); scanDone = YES; return; }
            fprintf(stderr, "\n=== 扫描完成 ===\n");
            fprintf(stderr, "耗时 %.1f 秒 · 条目 %lu · 受限 %ld 处 · 完成=%d\n",
                    snap.elapsedSeconds, (unsigned long)snap.items.count,
                    (long)snap.restrictedCount, snap.complete ? 1 : 0);
            for (DeskDiskVolume *v in snap.volumes) {
                fprintf(stderr, "卷 %-22s 总量 %6.1f GB  已用 %6.1f GB  可回收 %.1f GB\n",
                        v.name.UTF8String, v.totalBytes / 1073741824.0,
                        v.usedBytes / 1073741824.0, v.purgeableBytes / 1073741824.0);
            }
            NSArray *sorted = [snap.items sortedArrayUsingComparator:^NSComparisonResult(DeskDiskItem *a, DeskDiskItem *b) {
                if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
                if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
                return NSOrderedSame;
            }];
            fprintf(stderr, "\n--- 最大的 15 项 ---\n");
            for (NSInteger i = 0; i < MIN(15, (NSInteger)sorted.count); i++) {
                DeskDiskItem *it = sorted[i];
                fprintf(stderr, "%8.2f GB  %s\n", it.sizeBytes / 1073741824.0, it.path.UTF8String);
            }

            if (useModel) {
                fprintf(stderr, "\n=== 模型判定（前 6 条）===\n");
                NSMutableArray *cands = [NSMutableArray array];
                for (NSInteger i = 0; i < MIN(6, (NSInteger)sorted.count); i++) {
                    DeskDiskItem *it = sorted[i];
                    [cands addObject:[DeskDiskCandidate withPath:it.path sizeBytes:it.sizeBytes isDir:it.isDir]];
                }
                __block BOOL msemDone = NO;
                [ai classify:cands completion:^(NSArray<DeskDiskVerdict *> *verdicts, NSError *err) {
                    for (DeskDiskVerdict *v in verdicts) {
                        fprintf(stderr, "[%s] %s (%s)\n      %s\n      技术：%s\n      来源：%s\n",
                                DeskDiskLevelText(v.level).UTF8String, v.name.UTF8String,
                                v.path.UTF8String, v.plain.UTF8String, v.tech.UTF8String,
                                v.source.UTF8String);
                    }
                    if (err) fprintf(stderr, "模型错误：%s\n", err.localizedDescription.UTF8String);
                    msemDone = YES;
                }];
                // 模型回调在主线程触发，主线程必须保持转圈 —— 用 run loop 泵，别用信号量堵死。
                NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:120];
                while (!msemDone && [deadline timeIntervalSinceNow] > 0) {
                    [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
                }
            }
            scanDone = YES;
        };
        [scanner start];
        // 扫描回调在自己的队列上，但主线程仍要用 run loop 泵住（模型回调在主线程）
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:900];
        while (!scanDone && [deadline timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
        }
        fprintf(stderr, "总耗时 %.1f 秒\n", [[NSDate date] timeIntervalSinceDate:t0]);
    }
    return 0;
}
