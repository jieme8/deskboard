// 告警解读的离屏出图：造一次真实告警 → 真问一次模型 → 把面板和通知渲成 PNG。
// 这台机器的 CLI 没有屏幕录制权限，视觉效果只能靠这张图判断。
// 用法：preview_insight <输出目录>
#import <AppKit/AppKit.h>
#import "monitor_alert.h"
#import "monitor_ai.h"
#import "monitor_insight.h"
#import "model_config.h"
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

// 造一次红区告警（CPU 96%），和 main.m 的自检同一组数。
static DeskAlertSnapshot *MakeSnapshot(void) {
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 15.2 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    NSInteger cores = MAX(1, (NSInteger)[NSProcessInfo.processInfo activeProcessorCount]);
    NSArray *specs = @[ @[@(8842), @"Trae Helper", @(78.0), @(3.2), @(0.30), @(34.0)],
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
    return DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows, 10.2, DeskTotalConfigDefault());
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *dir = @(argc > 1 ? argv[1] : ".");
        NSInteger scale = 2;
        NSApplicationLoad();

        DeskAlertSnapshot *snap = MakeSnapshot();
        printf("载荷：\n%s\n", DeskAlertAIPayloadText(snap).UTF8String);
        printf("本地结论：%s\n", DeskAlertLocalHeadline(snap).UTF8String);

        // 真问一次模型（用本机 models.json 里的 Key）
        NSString *cfgPath = [NSHomeDirectory() stringByAppendingPathComponent:
            @"Library/Application Support/DeskBoard/Models/models.json"];
        DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:cfgPath];
        [cfg load];
        DeskMonitorAI *ai = [[DeskMonitorAI alloc] initWithConfig:cfg];
        ai.onLog = ^(NSString *m) { printf("  · %s\n", m.UTF8String); };

        __block DeskAlertAIVerdict *verdict = nil;
        __block NSError *err = nil;
        __block BOOL done = NO;
        [ai explainSnapshot:snap completion:^(DeskAlertAIVerdict *v, NSError *e) {
            verdict = v; err = e; done = YES;
        }];
        NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:180];
        while (!done && [limit timeIntervalSinceNow] > 0) {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                     beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        }
        if (verdict) {
            printf("模型原话：%s\n  %s\n  建议：%s\n  置信：%s\n",
                   verdict.headline.UTF8String, verdict.plain.UTF8String,
                   [verdict.advice componentsJoinedByString:@" / "].UTF8String,
                   verdict.confidence.UTF8String);
        } else {
            printf("模型没给出可用结论：%s\n", err.localizedDescription.UTF8String);
        }

        // 面板：先出本地结论 + 「正在组织诊断说明…」
        NSScreen *screen = [NSScreen mainScreen];
        NSRect visible = screen.visibleFrame;
        DeskInsightPanelView *panel = [[DeskInsightPanelView alloc]
            initWithFrame:NSMakeRect(0, 0, kDeskInsightPanelWidth, 420)];
        panel.style = DeskStylePlate;
        panel.snapshot = snap;
        panel.screenRect = visible;
        panel.pendingText = verdict ? nil : @"正在组织诊断说明…";
        panel.pendingNote = verdict ? nil : @"本地证据 → 模型";
        panel.stampText = @"11:42:05";
        if (verdict) panel.verdict = verdict;
        CGFloat ph = ceil(panel.contentHeight);
        panel.frame = NSMakeRect(0, 0, kDeskInsightPanelWidth, ph);
        [panel displayIfNeeded];
        WritePNG(RenderView(panel, scale), [dir stringByAppendingPathComponent:@"insight-panel.png"]);

    }
    return 0;
}
