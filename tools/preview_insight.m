// 告警解读的离屏出图：造两次真实告警（值得处理 / 正在变糟）→ 真问一次模型 → 把面板渲成 PNG。
// 这台机器的 CLI 没有屏幕录制权限，视觉效果只能靠这张图判断。
// 用法：preview_insight <输出目录>
#import <AppKit/AppKit.h>
#import "monitor_alert.h"
#import "monitor_ai.h"
#import "monitor_insight.h"
#import "model_config.h"
#import "history.h"
#import "backdrop.h"

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
    printf("  写了 %s\n", path.lastPathComponent.UTF8String);
}

static NSImage *RenderView(NSView *v, NSInteger scale) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        [v drawRect:v.bounds];
        return YES;
    }];
}

// 一组真实读数：CPU 96%，榜首是 Trae 的主进程 + Helper（要聚合成一个 App）。
static void MakeSample(DeskStats **stOut, NSArray<DeskProc *> **rowsOut) {
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 15.2 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    NSInteger cores = MAX(1, (NSInteger)[NSProcessInfo.processInfo activeProcessorCount]);
    NSArray *specs = @[ @[@(8842), @"Trae", @(52.0), @(3.2), @(0.30), @(34.0)],
                        @[@(8843), @"Trae Helper", @(26.0), @(1.1), @(0.12), @(10.0)],
                        @[@(1234), @"Google Chrome", @(6.1), @(6.4), @(0.50), @(18.0)],
                        @[@(5310), @"com.apple.WebKit.GPU", @(7.4), @(1.9), @(0.90), @(12.0)],
                        @[@(188), @"WindowServer", @(4.2), @(1.1), @(2.10), @(9.0)] ];
    NSMutableArray<DeskProc *> *rows = [NSMutableArray array];
    for (NSArray *sp in specs) {
        DeskProc *p = [[DeskProc alloc] init];
        p.pid = [sp[0] integerValue];
        p.name = sp[1];
        p.cpu = [sp[2] doubleValue] * cores;
        p.mem = [sp[3] doubleValue] * 1073741824.0;
        p.energy = [sp[4] doubleValue];
        p.gpu = [sp[5] doubleValue];
        p.netInRate = 0; p.netOutRate = 0;
        [rows addObject:p];
    }
    *stOut = st;
    *rowsOut = rows;
}

// 造假历史：20 分钟、每 10 秒一拍。rising=YES 时最后 5 分钟从 low 爬到 high，
// 用来把「正在变糟」那条判定真的跑出来（不靠手填结论）。
static DeskHistory *FakeHistory(NSString *tag, double low, double high, BOOL rising,
                                NSArray<DeskProc *> *rows, DeskStats *st) {
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"deskboard-preview-%@.plist", tag]];
    DeskHistory *h = [[DeskHistory alloc] initWithPath:path];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSTimeInterval start = now - 1200.0;
    for (NSInteger i = 0; i < 120; i++) {
        double cpu = low;
        if (rising && i >= 90) cpu = low + (high - low) * ((double)(i - 89) / 30.0);
        double totals[5] = { cpu, st.memUsed, 3.4, st.netRecv + st.netSend, 22.0 };
        [h noteSampleAt:start + i * 10.0 seconds:10.0 rows:rows totals:totals];
    }
    return h;
}

static DeskInsightPanelView *PanelFor(DeskAlertSnapshot *snap, DeskAlertAIVerdict *verdict) {
    DeskInsightPanelView *panel = [[DeskInsightPanelView alloc]
        initWithFrame:NSMakeRect(0, 0, kDeskInsightPanelWidth, 420)];
    panel.snapshot = snap;
    panel.verdict = verdict;
    panel.stampText = @"11:42:05";
    CGFloat h = ceil(panel.contentHeight);
    panel.frame = NSMakeRect(0, 0, kDeskInsightPanelWidth, h);
    [panel displayIfNeeded];
    return panel;
}

static void Describe(DeskAlertSnapshot *snap) {
    printf("判定：%s\n", DeskAlertMeaningText(DeskAlertMeaningFor(snap)).UTF8String);
    printf("本地结论：%s\n", DeskAlertLocalHeadline(snap).UTF8String);
    for (NSString *line in DeskAlertWhyLines(snap)) printf("  为什么：%s\n", line.UTF8String);
    printf("  谁：%s / %s\n", DeskAlertWhoTitle(snap).UTF8String, DeskAlertWhoDetail(snap).UTF8String);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *dir = @(argc > 1 ? argv[1] : ".");
        NSInteger scale = 2;
        NSApplicationLoad();

        DeskStats *st = nil;
        NSArray<DeskProc *> *rows = nil;
        MakeSample(&st, &rows);
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;

        // ① 值得处理：持续 400 秒、榜首 App 聚合 78%、远高于 45% 的基线、走势平。
        DeskAlertSnapshot *act = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows, 10.2,
                                                       DeskTotalConfigDefault());
        DeskAlertSnapshotEnrich(act, st, rows, FakeHistory(@"act", 45.0, 96.0, NO, rows, st),
                                now, 400.0, DeskTotalConfigDefault());
        printf("—— ① ——\n");
        Describe(act);
        printf("载荷：\n%s\n", DeskAlertAIPayloadText(act).UTF8String);

        // 真问一次模型（用本机 models.json 里的 Key）。
        NSString *cfgPath = [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/Application Support/DeskBoard/Models/models.json"];
        DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:cfgPath];
        [cfg load];
        DeskMonitorAI *ai = [[DeskMonitorAI alloc] initWithConfig:cfg];
        ai.onLog = ^(NSString *m) { printf("  · %s\n", m.UTF8String); };

        __block DeskAlertAIVerdict *verdict = nil;
        __block NSError *err = nil;
        __block BOOL done = NO;
        [ai explainSnapshot:act completion:^(DeskAlertAIVerdict *v, NSError *e) {
            verdict = v; err = e; done = YES;
        }];
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:180];
        while (!done && [limit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        if (verdict) {
            printf("模型原话：%s\n  %s\n  置信：%s\n",
                   verdict.headline.UTF8String, verdict.plain.UTF8String,
                   verdict.confidence.UTF8String);
        } else {
            printf("模型没给出可用结论：%s\n", err.localizedDescription.UTF8String);
        }

        WritePNG(RenderView(PanelFor(act, nil), scale),
                 [dir stringByAppendingPathComponent:@"insight-panel-local.png"]);
        if (verdict) {
            WritePNG(RenderView(PanelFor(act, verdict), scale),
                     [dir stringByAppendingPathComponent:@"insight-panel-model.png"]);
        }

        // ② 正在变糟：同样越线，但最后 5 分钟从 60% 爬到 96%，而且系统已经降频。
        st.thermal = NSProcessInfoThermalStateSerious;
        DeskAlertSnapshot *worse = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows, 10.2,
                                                         DeskTotalConfigDefault());
        DeskAlertSnapshotEnrich(worse, st, rows, FakeHistory(@"worse", 60.0, 96.0, YES, rows, st),
                                now, 400.0, DeskTotalConfigDefault());
        printf("—— ② ——\n");
        Describe(worse);
        WritePNG(RenderView(PanelFor(worse, nil), scale),
                 [dir stringByAppendingPathComponent:@"insight-panel-worse.png"]);

        // ③ 长期高位：12 小时平均本身就在 72%（压在线上），这次越线不算突发。
        st.thermal = NSProcessInfoThermalStateNominal;
        DeskAlertSnapshot *chronic = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows, 10.2,
                                                           DeskTotalConfigDefault());
        DeskAlertSnapshotEnrich(chronic, st, rows, FakeHistory(@"chronic", 72.0, 96.0, NO, rows, st),
                                now, 700.0, DeskTotalConfigDefault());
        printf("—— ③ ——\n");
        Describe(chronic);
        WritePNG(RenderView(PanelFor(chronic, nil), scale),
                 [dir stringByAppendingPathComponent:@"insight-panel-chronic.png"]);
    }
    return 0;
}
