// 磁盘空间组件离线预览：离屏渲染成 PNG。
// 用法：preview_disk <输出目录> [放大倍数，默认2] [style]
//   style: plate | feather | macglass | hud | bare
// 数据用这台机器的真实扫描结果（snapshot.json），没有就用一份内置样本。
#import <AppKit/AppKit.h>
#import "disk_view.h"
#import "disk_popup.h"
#import "disk_scan.h"
#import "disk_rules.h"
#import "backdrop.h"

static NSRect StandIn(NSSize card) {
    NSScreen *sc = [NSScreen mainScreen];
    NSRect vf = sc.visibleFrame;
    return NSMakeRect(vf.origin.x + 150, vf.origin.y + 60, card.width, card.height);
}

static void DrawDesktopBehind(NSRect standIn, NSRect dst) {
    NSImage *wp = [[DeskBackdrop shared] imageForRect:standIn dark:NO];
    if (wp) {
        [wp drawInRect:dst fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1.0];
    } else {
        [[NSColor colorWithSRGBRed:0.05 green:0.07 blue:0.12 alpha:1] setFill];
        NSRectFillUsingOperation(dst, NSCompositingOperationSourceOver);
    }
}

static NSImage *Render(NSView *v, NSInteger scale, NSRect standIn) {
    NSSize s = v.bounds.size;
    return [NSImage imageWithSize:NSMakeSize(s.width * scale, s.height * scale)
                          flipped:YES
                  drawingHandler:^BOOL(NSRect r) {
        NSAffineTransform *t = [NSAffineTransform transform];
        [t scaleBy:scale];
        [t concat];
        DrawDesktopBehind(standIn, r);
        [v drawRect:v.bounds];
        return YES;
    }];
}

static void WritePNG(NSImage *img, NSString *path) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithData:[img TIFFRepresentation]];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:path atomically:YES];
}

// 真实数据：优先读 App 自己存的快照与判定缓存（Desktop Support/DeskBoard/Disk）。
// 没有才用样本。真实数据才有说服力。
static DeskDiskViewModel *RealModel(void) {
    NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:
                     @"Library/Application Support/DeskBoard/Disk"];
    DeskDiskSnapshot *snap = DeskDiskReadSnapshot([dir stringByAppendingPathComponent:@"snapshot.json"]);
    NSDictionary *cache = nil;
    NSData *cd = [NSData dataWithContentsOfFile:[dir stringByAppendingPathComponent:@"verdicts.json"]];
    if (cd.length) {
        id o = [NSJSONSerialization JSONObjectWithData:cd options:0 error:NULL];
        if ([o isKindOfClass:[NSDictionary class]]) cache = o;
    }
    if (!snap || !snap.items.count || !cache.count) return nil;

    DeskDiskViewModel *m = [[DeskDiskViewModel alloc] init];
    m.scanned = YES;
    DeskDiskVolume *v = snap.volumes.firstObject;
    m.volumeName = v.name.length ? v.name : @"Macintosh HD";
    m.usedBytes = v.usedBytes;
    m.totalBytes = v.totalBytes;
    m.purgeableBytes = v.purgeableBytes;
    m.restrictedCount = snap.restrictedCount;
    NSDateFormatter *f = [NSDateFormatter new];
    f.dateFormat = @"HH:mm";
    m.statusText = [NSString stringWithFormat:@"上次扫描 %@", [f stringFromDate:
                         [NSDate dateWithTimeIntervalSinceReferenceDate:snap.scannedAt]]];

    NSMutableArray *verdicts = [NSMutableArray array];
    for (DeskDiskItem *it in snap.items) {
        if (it.sizeBytes <= 0) continue;
        NSString *key = [DeskDiskVerdict cacheKeyForPath:it.path sizeBytes:it.sizeBytes];
        NSDictionary *row = cache[key];
        if (!row) continue;
        DeskDiskVerdict *vd = [[DeskDiskVerdict alloc] initWithPath:it.path
                                                                name:row[@"name"] ?: it.name
                                                               level:DeskDiskLevelFromKey(row[@"level"])
                                                               plain:row[@"plain"] ?: @""
                                                                tech:row[@"tech"] ?: @""
                                                              source:@"模型"
                                                          sizeBytes:it.sizeBytes];
        [verdicts addObject:vd];
    }
    if (!verdicts.count) return nil;
    [verdicts sortUsingComparator:^NSComparisonResult(DeskDiskVerdict *a, DeskDiskVerdict *b) {
        NSInteger ra = a.level == DeskDiskLevelClean ? 0 : (a.level == DeskDiskLevelConfirm ? 1 : 2);
        NSInteger rb = b.level == DeskDiskLevelClean ? 0 : (b.level == DeskDiskLevelConfirm ? 1 : 2);
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
        if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    m.verdicts = verdicts;

    double clean = 0, confirm = 0, keep = 0;
    for (DeskDiskVerdict *vd in verdicts) {
        if (vd.level == DeskDiskLevelClean) clean += vd.sizeBytes;
        else if (vd.level == DeskDiskLevelConfirm) confirm += vd.sizeBytes;
        else keep += vd.sizeBytes;
    }
    m.summary = [NSString stringWithFormat:@"%@ 可以放心清，%@ 得你自己看一眼，剩下 %@ 是系统，动不了。",
                 DeskDiskFormatBytes(clean), DeskDiskFormatBytes(confirm), DeskDiskFormatBytes(keep)];

    // 增长：跟基线快照比
    DeskDiskSnapshot *before = DeskDiskReadSnapshot([dir stringByAppendingPathComponent:@"baseline.json"]);
    if (before) {
        NSArray *deltas = DeskDiskDiffItems(snap.items, before.items);
        NSMutableDictionary *byPath = [NSMutableDictionary dictionary];
        for (DeskDiskVerdict *vd in verdicts) byPath[vd.path] = vd;
        NSMutableArray *rows = [NSMutableArray array];
        double net = 0;
        NSInteger take = MIN(6, (NSInteger)deltas.count);
        for (NSInteger i = 0; i < take; i++) {
            DeskDiskItem *d = deltas[i];
            DeskDiskVerdict *base = byPath[d.path];
            DeskDiskVerdict *row = [[DeskDiskVerdict alloc] initWithPath:d.path
                                                                    name:base ? base.name : d.name
                                                                   level:base ? base.level : DeskDiskLevelUnknown
                                                                   plain:base ? base.plain : @""
                                                                    tech:@""
                                                                  source:@"模型"
                                                              sizeBytes:d.sizeBytes];
            row.deltaBytes = d.deltaBytes;
            [rows addObject:row];
            net += d.deltaBytes;
        }
        m.growthVerdicts = rows;
        m.deltaBytes = net;
        m.deltaLabel = net != 0 ? [NSString stringWithFormat:@"较上次 %@", DeskDiskFormatDelta(net)] : @"";
        m.baselineLabel = @"上次扫描";
        m.growthSummary = [NSString stringWithFormat:@"比上次多出 %@。", DeskDiskFormatBytes(fabs(net))];
    }
    return m;
}

// 没有真实快照时用样本：数字照 2026-11-25 实测量级编，版式先看效果。
static DeskDiskViewModel *SampleModel(void) {
    DeskDiskViewModel *m = [[DeskDiskViewModel alloc] init];
    m.scanned = YES;
    m.volumeName = @"Macintosh HD";
    m.usedBytes = 194.9 * 1073741824.0;
    m.totalBytes = 460.4 * 1073741824.0;
    m.purgeableBytes = 12.0 * 1073741824.0;
    m.deltaBytes = 15.2 * 1073741824.0;
    m.deltaLabel = @"今日 +15.2 GB";
    m.restrictedCount = 407;
    m.statusText = @"上次扫描 13:42";
    m.summary = @"27 GB 可以放心清，37 GB 得你自己看一眼，剩下 101 GB 是系统，动不了。";
    m.growthSummary = @"比上次多出 15.2 GB。主要在下载文件夹——新下了 3 个安装包和一个 4.1 GB 的镜像文件。";
    m.baselineLabel = @"昨天 13:42 那次扫描";

    NSArray *defs = @[
        @[@"/Applications", @"已安装的软件", @(23.0), @(DeskDiskLevelKeep), @"你装的软件本体，想腾地方就卸载不用的软件。"],
        @[@"~/Library/Developer/CoreSimulator/Volumes/iOS_22G86", @"旧 iPhone 模拟器", @(18.8), @(DeskDiskLevelClean), @"以前下的一整套 iPhone 模拟器，用不上了，删了不影响现在的项目。"],
        @[@"~/Downloads", @"下载文件夹", @(17.8), @(DeskDiskLevelConfirm), @"下载堆在那儿的东西，多半是装完就没理的安装包，自己挑挑。"],
        @[@"~/Library/Caches", @"临时缓存", @(6.1), @(DeskDiskLevelClean), @"系统和应用临时存资料的地方，删掉会自己长回来。"],
        @[@"/System", @"macOS 系统", @(20.6), @(DeskDiskLevelKeep), @"系统自己的部分，你动不了，也不用管。"],
        @[@"/private", @"系统临时文件", @(10.5), @(DeskDiskLevelKeep), @"系统的草稿纸和便签，删了可能不稳。"],
        @[@"~/Movies", @"影片文件夹", @(11.4), @(DeskDiskLevelConfirm), @"你的影视文件，删了就没了，你自己拿主意。"],
        @[@"/Library", @"软件公共库", @(8.8), @(DeskDiskLevelKeep), @"所有软件共用的零件，动一个会连累一片。"],
        @[@"~/.Trash", @"废纸篓", @(2.1), @(DeskDiskLevelClean), @"扔进废纸篓还没清的东西，清空就真没了。"],
        @[@"~/projects/node_modules", @"项目依赖包", @(8.1), @(DeskDiskLevelConfirm), @"项目自动下载的零件包，删了下次做项目重装就有。"],
    ];
    NSMutableArray *verdicts = [NSMutableArray array];
    for (NSArray *d in defs) {
        DeskDiskVerdict *v = [[DeskDiskVerdict alloc] initWithPath:d[0]
                                                                name:d[1]
                                                               level:(DeskDiskLevel)[d[3] integerValue]
                                                               plain:d[4]
                                                                tech:@"路径依据"
                                                              source:@"样本"
                                                          sizeBytes:[d[2] doubleValue] * 1073741824.0];
        [verdicts addObject:v];
    }
    m.verdicts = verdicts;
    NSMutableArray *growth = [NSMutableArray array];
    NSArray *gdefs = @[
        @[@"~/Downloads", @"下载文件夹", @(12.4), @"新下了 3 个安装包和一个 4.1 GB 的镜像文件，装的是什么得你自己认。"],
        @[@"~/Movies", @"影片文件夹", @(2.1), @"多了 2 个视频文件，一共 2.1 GB。"],
        @[@"~/Library/Caches", @"临时缓存", @(0.7), @"日常涨落，不用管。"],
        @[@"~/.Trash", @"废纸篓", @(-3.1), @"你清空过废纸篓，这一块反而小了 3.1 GB。"],
    ];
    for (NSArray *d in gdefs) {
        DeskDiskVerdict *v = [[DeskDiskVerdict alloc] initWithPath:d[0]
                                                                name:d[1]
                                                               level:DeskDiskLevelConfirm
                                                               plain:d[3]
                                                                tech:@""
                                                              source:@"样本"
                                                          sizeBytes:[d[2] doubleValue] * 1073741824.0];
        v.deltaBytes = [d[2] doubleValue] * 1073741824.0;
        [growth addObject:v];
    }
    m.growthVerdicts = growth;
    return m;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) { fprintf(stderr, "用法：preview_disk <输出目录> [放大倍数] [style]\n"); return 2; }
        NSString *out = @(argv[1]);
        NSInteger scale = argc > 2 ? atoi(argv[2]) : 2;
        NSString *styleName = argc > 3 ? @(argv[3]) : @"macglass";
        BOOL techMode = (argc > 4 && strcmp(argv[4], "tech") == 0);
        DeskStyle style = DeskStyleMacGlass;
        if ([styleName isEqualToString:@"plate"]) style = DeskStylePlate;
        else if ([styleName isEqualToString:@"feather"]) style = DeskStyleFeather;
        else if ([styleName isEqualToString:@"hud"]) style = DeskStyleHUD;
        else if ([styleName isEqualToString:@"bare"]) style = DeskStyleBare;

        [[NSFileManager defaultManager] createDirectoryAtPath:out
                                  withIntermediateDirectories:YES attributes:nil error:NULL];

        NSSize card = NSMakeSize(kDiskViewWidth, kDiskViewHeight);
        NSRect standIn = StandIn(card);
        DeskDiskViewModel *model = RealModel();
        if (!model) model = SampleModel();
        printf("数据：%s\n", model.scanned ? "真实快照 + 真实判定" : "样本");

        // 卡面
        DeskDiskView *v = [[DeskDiskView alloc] initWithFrame:NSMakeRect(0, 0, card.width, card.height)];
        v.style = style;
        [v setStandInScreenRect:standIn];
        [v updateModel:model];
        NSString *cardPath = [out stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"disk-card-%@.png", styleName]];
        WritePNG(Render(v, scale, standIn), cardPath);
        printf("卡面 → %s\n", cardPath.UTF8String);

        // 合成图：卡片 + 浮层按 App 的真实摆位规则放在一起，证明浮层不压卡片
        {
            DeskDiskPopupView *m = [[DeskDiskPopupView alloc] initWithFrame:NSZeroRect];
            m.style = style; m.model = model; m.tab = 0; m.plainMode = YES;
            NSSize hs = [DeskDiskPopupView size];
            // 卡片摆在屏幕左下（用户实际拖到的位置量级）
            NSRect vis = NSMakeRect(0, 0, 1512, 890);
            NSRect cardRect = NSMakeRect(120, 120, card.width, card.height);
            NSRect hoverRect = [DeskDiskPopupView popupRectForCard:cardRect panel:hs visible:vis obstacles:@[]];
            CGFloat W = MAX(NSMaxX(hoverRect), NSMaxX(cardRect)) + 40;
            CGFloat H = MAX(560.0, MAX(NSMaxY(hoverRect), NSMaxY(cardRect)) + 40.0);
            NSImage *img = [NSImage imageWithSize:NSMakeSize(W * scale, H * scale)
                                            flipped:YES
                                    drawingHandler:^BOOL(NSRect rr) {
                NSAffineTransform *t = [NSAffineTransform transform];
                [t scaleBy:scale]; [t concat];
                DrawDesktopBehind(NSMakeRect(0, 0, W, H), rr);
                // 卡片（翻转坐标：AppKit 屏幕坐标 y 向上，这里画布 y 向下）
                NSRect cr = NSMakeRect(NSMinX(cardRect), H - NSMaxY(cardRect), card.width, card.height);
                NSRect hr = NSMakeRect(NSMinX(hoverRect), H - NSMaxY(hoverRect), hs.width, hs.height);
                NSGraphicsContext *ctx = [NSGraphicsContext currentContext];
                [ctx saveGraphicsState];
                NSAffineTransform *shift = [NSAffineTransform transform];
                [shift translateXBy:NSMinX(cr) yBy:NSMinY(cr)];
                [shift concat];
                [v drawRect:v.bounds];
                [ctx restoreGraphicsState];
                [ctx saveGraphicsState];
                NSAffineTransform *shift2 = [NSAffineTransform transform];
                [shift2 translateXBy:NSMinX(hr) yBy:NSMinY(hr)];
                [shift2 concat];
                DeskDiskPopupView *hv2 = [[DeskDiskPopupView alloc] initWithFrame:NSMakeRect(0, 0, hs.width, hs.height)];
                hv2.style = style; hv2.model = model; hv2.tab = 0; hv2.plainMode = YES;
                [hv2 drawRect:hv2.bounds];
                [ctx restoreGraphicsState];
                return YES;
            }];
            NSString *p = [out stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"disk-layout-%@.png", styleName]];
            WritePNG(img, p);
            printf("合成摆位 → %s（卡片 %.0f,%.0f · 浮层 %.0f,%.0f · 相交=%d）\n",
                   p.UTF8String, NSMinX(cardRect), NSMinY(cardRect),
                   NSMinX(hoverRect), NSMinY(hoverRect),
                   NSIntersectsRect(cardRect, hoverRect) ? 1 : 0);
        }

        // 明细弹层（两个 tab）：固定尺寸，与 App 里同一份实现
        for (NSInteger tab = 0; tab < 2; tab++) {
            DeskDiskPopupView *measure = [[DeskDiskPopupView alloc] initWithFrame:NSZeroRect];
            measure.style = style;
            measure.model = model;
            measure.tab = tab;
            measure.plainMode = !techMode;
            NSSize hs = [DeskDiskPopupView size];
            DeskDiskPopupView *hv = [[DeskDiskPopupView alloc] initWithFrame:NSMakeRect(0, 0, hs.width, hs.height)];
            hv.style = style;
            hv.model = model;
            hv.tab = tab;
            hv.plainMode = !techMode;
            NSRect hStandIn = StandIn(hs);
            hv.screenRect = hStandIn;
            NSString *p = [out stringByAppendingPathComponent:
                           [NSString stringWithFormat:@"disk-popup-%@-%@%@.png",
                            tab == 0 ? @"now" : @"growth", styleName,
                            techMode ? @"-tech" : @""]];
            WritePNG(Render(hv, scale, hStandIn), p);
            printf("弹层 → %s\n", p.UTF8String);
        }
    }
    return 0;
}
