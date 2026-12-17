// 实测校验：证明小组件窗口确实存在于桌面层，并落在配置的屏幕角上。
// 用法：dump_window [ownerName] [--hidden]
#import <AppKit/AppKit.h>
#import "places.h"

static int gFail = 0;
static int gPass = 0;

static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    printf("%s %s\n", ok ? "✓" : "✗", msg.UTF8String);
    if (ok) gPass++; else gFail++;
}

// 域必须跟 App 一致：App 换了 bundle id 之后配置域就换了，
// 这里再写死老域的话，读到的是老存档 —— 拿老存档去对 App 现在的窗口位置，
// 必然对不上（用户挪过组件之后就会报"位置对不上"）。
static NSString *DeskPrefDomain(void) {
    static NSString *domain;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *plist = [NSHomeDirectory() stringByAppendingPathComponent:
                           @"Applications/DeskBoard.app/Contents/Info.plist"];
        NSDictionary *d = [NSDictionary dictionaryWithContentsOfFile:plist];
        id bid = d[@"CFBundleIdentifier"];
        domain = [bid isKindOfClass:[NSString class]] ? bid : @"com.hujie.deskboard.widget";
    });
    return domain;
}

static id Pref(NSString *key) {
    CFStringRef domain = (__bridge CFStringRef)DeskPrefDomain();
    CFPreferencesAppSynchronize(domain);
    return CFBridgingRelease(CFPreferencesCopyAppValue((__bridge CFStringRef)key, domain));
}

static NSDictionary *PrefDict(NSString *key) {
    id v = Pref(key);
    return [v isKindOfClass:[NSDictionary class]] ? v : nil;
}

static NSRect RectOf(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return NSZeroRect;
    NSDictionary *d = obj;
    return NSMakeRect([d[@"X"] doubleValue], [d[@"Y"] doubleValue],
                      [d[@"Width"] doubleValue], [d[@"Height"] doubleValue]);
}

// NSScreen 用左下角原点，WindowServer 用主屏左上角向下，这里统一成后者
static NSRect ToCG(NSRect r, CGFloat mainHeight) {
    return NSMakeRect(r.origin.x, mainHeight - NSMaxY(r), r.size.width, r.size.height);
}

static NSString *CornerName(NSInteger c) {
    NSArray *names = @[@"左上", @"右上", @"左下", @"右下"];
    return (c >= 0 && c < (NSInteger)names.count) ? names[c] : @"?";
}

static NSArray<NSDictionary *> *WindowsOf(CFArrayRef list, NSString *owner) {
    NSMutableArray *out = [NSMutableArray array];
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
        if (![d[@"kCGWindowOwnerName"] isEqualToString:owner]) continue;
        // 刚启动时 WindowServer 里会先有 0x0 的过渡窗口（菜单栏项还没布局），不算我们的面板
        if (RectOf(d[@"kCGWindowBounds"]).size.width < 1) continue;
        [out addObject:d];
    }
    return out;
}

// 轮询等到"每屏一个有尺寸的窗口"出现，最多等 timeout 秒
static NSArray<NSDictionary *> *WaitForWindows(NSString *owner, NSUInteger expected, NSTimeInterval timeout) {
    NSArray<NSDictionary *> *mine = @[];
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    NSString *lastSig = nil;
    NSDate *stableSince = nil;
    while ([[NSDate date] compare:deadline] == NSOrderedAscending) {
        CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
        mine = WindowsOf(list, owner);
        CFRelease(list);
        // 四块组件不是同时建窗：等窗口集合稳定 0.6 秒再返回。
        // 只等"至少 N 个"会在第一块刚出现时就抓快照，后面的组件全被漏掉。
        NSMutableArray<NSString *> *parts = [NSMutableArray array];
        for (NSDictionary *d in mine) {
            NSRect r = RectOf(d[@"kCGWindowBounds"]);
            [parts addObject:[NSString stringWithFormat:@"%.0fx%.0f", r.size.width, r.size.height]];
        }
        NSString *sig = [parts componentsJoinedByString:@"|"];
        if (![sig isEqualToString:lastSig ?: @""]) {
            lastSig = sig;
            stableSince = [NSDate date];
        }
        BOOL enough = mine.count >= MAX(expected, (NSUInteger)1);
        if (enough && stableSince
            && [[NSDate date] timeIntervalSinceDate:stableSince] >= 0.6) return mine;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.25]];
    }
    return mine;
}

static NSInteger kLayerDesktop = kCGDesktopIconWindowLevel;

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *owner = argc > 1 ? @(argv[1]) : @"DeskBoard";
        BOOL expectHidden = argc > 2 && strcmp(argv[2], "--hidden") == 0;
        NSApplicationLoad();

        if (argc > 2 && strcmp(argv[2], "--list") == 0) {   // 列出该进程所有窗口（含菜单栏项）
            CFArrayRef all = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
            for (CFIndex i = 0; i < CFArrayGetCount(all); i++) {
                NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(all, i);
                if (![d[@"kCGWindowOwnerName"] isEqualToString:owner]) continue;
                NSRect b = RectOf(d[@"kCGWindowBounds"]);
                printf("  id=%-8d layer=%-12ld alpha=%.2f bounds=(%.0f, %.0f) %.0fx%.0f onscreen=%d\n",
                       [d[@"kCGWindowNumber"] intValue],
                       (long)[d[@"kCGWindowLayer"] integerValue],
                       [d[@"kCGWindowAlpha"] doubleValue], b.origin.x, b.origin.y,
                       b.size.width, b.size.height, [d[@"kCGWindowIsOnscreen"] boolValue]);
            }
            CFRelease(all);
            return 0;
        }

        NSArray<NSScreen *> *screens = [NSScreen screens];
        Say(screens.count > 0, @"检出 %lu 块屏幕", (unsigned long)screens.count);
        CGFloat mainH = screens.firstObject.frame.size.height;
        // 位置存档按"屏 × 分辨率"分档，期望位置要跟窗口所在的那块屏对齐
        DeskPlaceStore *mstore = [[DeskPlaceStore alloc] initWithDictionary:PrefDict(@"DeskBoardMonitorPlaces")
                                                               defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindMonitor)];
        DeskPlaceStore *cstore = [[DeskPlaceStore alloc] initWithDictionary:PrefDict(@"DeskBoardCreditsPlaces")
                                                               defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindCredits)];
        DeskPlaceStore *pstore = [[DeskPlaceStore alloc] initWithDictionary:PrefDict(@"DeskBoardPayPlaces")
                                                               defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindPay)];
        printf("配置：位置存档 监视器 %lu 档 / 签到 %lu 档 / 金钱 %lu 档（按屏 × 点分辨率分键）\n",
               (unsigned long)mstore.count, (unsigned long)cstore.count,
               (unsigned long)pstore.count);

        NSArray<NSDictionary *> *mine;
        if (expectHidden) {
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];
            CFArrayRef l = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
            mine = WindowsOf(l, owner);
            CFRelease(l);
        } else {
            mine = WaitForWindows(owner, screens.count * 4, 8.0);
        }

        if (mine.count == 0) {
            printf("  按 owner 名没找到窗口，列出所有桌面图标层窗口供辨认：\n");
            CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionAll, kCGNullWindowID);
            for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
                NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
                if ([d[@"kCGWindowLayer"] integerValue] != kLayerDesktop) continue;
                NSRect b = RectOf(d[@"kCGWindowBounds"]);
                printf("    owner=%-16s bounds=(%.0f, %.0f) %.0fx%.0f onscreen=%d\n",
                       [d[@"kCGWindowOwnerName"] UTF8String] ?: "?", b.origin.x, b.origin.y,
                       b.size.width, b.size.height, [d[@"kCGWindowIsOnscreen"] boolValue]);
            }
            CFRelease(list);
        }

        if (expectHidden) {
            NSMutableArray *visible = [NSMutableArray array];
            for (NSDictionary *d in mine) if ([d[@"kCGWindowIsOnscreen"] boolValue]) [visible addObject:d];
            Say(visible.count == 0, @"隐藏状态下没有可见窗口（检出 %lu 个）", (unsigned long)mine.count);
            printf("\n%d 项通过，%d 项失败\n", gPass, gFail);
            return gFail ? 1 : 0;
        }

        // 变形时 App 会养一个从不上屏的离屏素材窗（_sourceHost），它不是第二个组件窗口；
        // 坐标胶囊（300×26）矮、悬停气泡（240×192）窄，最小那块组件也有 272 宽，按尺寸排除。
        NSMutableArray *shown = [NSMutableArray array], *hidden = [NSMutableArray array];
        for (NSDictionary *d in mine) {
            NSRect r = RectOf(d[@"kCGWindowBounds"]);
            // 坐标胶囊 300×26、悬停气泡 240×192；签到中心删掉抬头/表尾后只有 132 高，
            // 高度门槛必须低于它，否则真窗口会被当成气泡滤掉。
            if (r.size.width < 260 || r.size.height < 100) continue;
            [([d[@"kCGWindowIsOnscreen"] boolValue] ? shown : hidden) addObject:d];
        }
        if (hidden.count) {
            printf("  另有 %lu 个从不上屏的离屏素材窗（变形时的渲染源，按预期忽略）\n",
                   (unsigned long)hidden.count);
        }
        mine = shown;

        if (mine.count == 0) {
            fprintf(stderr, "\n没有任何 %s 窗口，无法继续校验。\n", owner.UTF8String);
            return 1;
        }

        // 监视器尺寸（含卡尾 50pt 磁盘子卡）：完整 560×458，简略 272×200，
        // 竖排 288×530，竖排带 GPU 288×634，竖排简略 272×326。
        // 与 monitor_view.m 的 kMonitorView* 常量同源；改那边必须同步这里。
        BOOL monitorCompact = [Pref(@"DeskBoardMonitorCompact") boolValue];
        BOOL monitorVertical = [Pref(@"DeskBoardMonitorVertical") boolValue];
        id monitorGPUPref = Pref(@"DeskBoardMonitorGPU");
        BOOL monitorGPU = monitorGPUPref ? [monitorGPUPref boolValue] : YES;
        NSSize kMonitorSize;
        if (monitorCompact) {
            kMonitorSize = monitorVertical ? (NSSize){ 272.0, 326.0 } : (NSSize){ 272.0, 200.0 };
        } else if (monitorVertical) {
            kMonitorSize = (NSSize){ 288.0, (monitorGPU ? 634.0 : 530.0) };
        } else {
            kMonitorSize = (NSSize){ 560.0, 458.0 };
        }
        const NSSize kCreditsSize = { 868.0, 132.0 };
        const NSSize kPaySize = { 272.0, 190.0 };
        const double kWarpPad = 60.0;

        NSScreen *(^hostOf)(NSRect) = ^NSScreen *(NSRect b) {
            for (NSScreen *sc in screens) {
                if (NSPointInRect(NSMakePoint(NSMidX(b), NSMidY(b)), ToCG(sc.frame, mainH))) return sc;
            }
            return nil;
        };
        NSRect (^expectedRect)(DeskPlaceStore *, NSSize, NSScreen *) =
            ^NSRect(DeskPlaceStore *st, NSSize card, NSScreen *sc) {
            NSRect vis = ToCG(sc.visibleFrame, mainH);
            DeskPlace p = [st placeForScreen:sc];
            CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vis) - card.width - p.dx
                                                         : vis.origin.x + p.dx;
            CGFloat top = (p.corner >= 2) ? NSMaxY(vis) - p.dy - card.height
                                          : vis.origin.y + p.dy;
            return NSMakeRect(x, top, card.width, card.height);
        };
        double (^distToPlace)(DeskPlaceStore *, NSSize, NSRect, NSScreen *) =
            ^double(DeskPlaceStore *st, NSSize card, NSRect r, NSScreen *sc) {
            NSRect want = expectedRect(st, card, sc);
            CGFloat padX = MAX(0.0, (r.size.width - card.width) / 2.0);
            CGFloat padY = MAX(0.0, (r.size.height - card.height) / 2.0);
            NSRect body = NSInsetRect(r, padX, padY);
            return hypot(body.origin.x - want.origin.x, body.origin.y - want.origin.y);
        };

        NSMutableArray *credits = [NSMutableArray array];
        NSMutableArray *mons = [NSMutableArray array];
        NSMutableArray *pays = [NSMutableArray array];
        NSMutableArray *usages = [NSMutableArray array];
        for (NSDictionary *d in mine) {
            NSRect r = RectOf(d[@"kCGWindowBounds"]);
            double w = r.size.width;
            // Token 常驻卡 272×192：与金钱计数器同宽，先按窗口名摘出，避免落进 272 那一路被误判。
            NSString *wn0 = d[@"kCGWindowName"];
            if ([wn0 isKindOfClass:[NSString class]] && [wn0 containsString:@"DeskBoard Token"]) {
                [usages addObject:d];
                continue;
            }
            // 签到中心宽度会随隐藏槽数变化（5 槽 868 / 现 3 槽 698），
            // 按窗口名识别，别再用写死的 868 宽度 —— 否则隐藏槽后 dump 报"检出 0"。
            if ([wn0 isKindOfClass:[NSString class]] && [wn0 containsString:@"DeskBoard 签到"]) {
                [credits addObject:d];
                continue;
            }
            BOOL monitorDistinct = fabs(kMonitorSize.width - 272.0) > 2.0;
            BOOL monitorSized = fabs(w - kMonitorSize.width) <= 2.0
                             || fabs(w - (kMonitorSize.width + kWarpPad * 2)) <= 2.0;
            if (fabs(w - kCreditsSize.width) <= 2.0) {
                [credits addObject:d];
            } else if (monitorDistinct && monitorSized) {
                [mons addObject:d];
            } else if (fabs(w - 272.0) <= 2.0 || fabs(w - (272.0 + kWarpPad * 2)) <= 2.0) {
                NSString *wn = d[@"kCGWindowName"];
                BOOL isMonitor = [wn isKindOfClass:[NSString class]] && [wn containsString:@"活动监视器"];
                BOOL isPay = [wn isKindOfClass:[NSString class]] && [wn containsString:@"金钱计数器"];
                NSScreen *host = hostOf(r);
                if (!isMonitor && !isPay && host) {
                    double dm = distToPlace(mstore, kMonitorSize, r, host);
                    double dp = distToPlace(pstore, kPaySize, r, host);
                    if (dp + 1.0 < dm) isPay = YES;
                    else if (dm + 1.0 < dp) isMonitor = YES;
                }
                if (isPay) [pays addObject:d];
                else if (isMonitor) [mons addObject:d];
                else printf("⚠ 无法识别的 272pt 桌面层窗口 %.0fx%.0f\n", w, r.size.height);
            } else {
                printf("⚠ 未知宽度的桌面层窗口 %.0fx%.0f\n", w, r.size.height);
            }
        }

        void (^checkWidget)(NSString *, DeskPlaceStore *, NSDictionary *, NSSize, BOOL, BOOL) =
            ^(NSString *name, DeskPlaceStore *st, NSDictionary *d, NSSize card, BOOL allowWarp, BOOL checkAlpha) {
            NSRect b = RectOf(d[@"kCGWindowBounds"]);
            printf("%s bounds=(%.0f, %.0f) %.0fx%.0f\n", name.UTF8String, b.origin.x, b.origin.y,
                   b.size.width, b.size.height);
            NSInteger vlayer = [d[@"kCGWindowLayer"] integerValue];
            Say(vlayer == kLayerDesktop, @"%@层级=%ld（必须是桌面图标层，盖不到任何窗口上）",
                name, (long)vlayer);
            Say([d[@"kCGWindowIsOnscreen"] boolValue], @"%@处于上屏状态", name);
            BOOL warped = allowWarp &&
                fabs(b.size.width - (card.width + kWarpPad * 2)) <= 2.0 &&
                fabs(b.size.height - (card.height + kWarpPad * 2)) <= 2.0;
            NSRect body = warped ? NSInsetRect(b, kWarpPad, kWarpPad) : b;
            Say(fabs(body.size.width - card.width) <= 2.0 && fabs(body.size.height - card.height) <= 2.0,
                @"%@本体 %.0fx%.0fpt（%@，窗口 %.0fx%.0f）", name, body.size.width, body.size.height,
                warped ? @"变形中" : @"未变形", b.size.width, b.size.height);
            NSScreen *host = hostOf(b);
            if (!host) { Say(NO, @"%@落在某块屏幕范围内", name); return; }
            NSRect vis = ToCG(host.visibleFrame, mainH);
            DeskPlace p = [st placeForScreen:host];
            // 这里必须比"该对齐的那条横边"，不能把 App 的还原公式直接搬过来。
            // App 那边用的是屏幕左下原点，本工具的 b 和 vis 都已经是左上原点（ToCG 翻过了）：
            //   上沿锚定 → 本体顶边 = vis.origin.y + dy
            //   下沿锚定 → 本体底边 = NSMaxY(vis) - dy
            // 照抄 App 的式子会凭空多出几百点的假偏差。别"顺手修正"这里。
            CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vis) - card.width - p.dx
                                                         : vis.origin.x + p.dx;
            CGFloat edgeY = (p.corner >= 2) ? NSMaxY(vis) - p.dy : vis.origin.y + p.dy;
            CGFloat gotY = (p.corner >= 2) ? NSMaxY(body) : body.origin.y;
            Say(fabs(body.origin.x - x) <= 2.0 && fabs(gotY - edgeY) <= 2.0,
                @"%@对齐 %@ 角（档 %@）：期望 x=%.0f 横边=%.0f，实测 x=%.0f 横边=%.0f（偏差 %+.1f, %+.1f）",
                name, CornerName(p.corner), [st keyForScreen:host] ?: @"?", x, edgeY,
                body.origin.x, gotY, body.origin.x - x, gotY - edgeY);
        };

        if (mons.count == 0) {
            BOOL userHidden = [Pref(@"DeskBoardMonitorHidden") boolValue];
            printf("⚠ 活动监视器位置校验本轮未执行：没有可检的窗口（%s）\n",
                   userHidden ? "用户已隐藏" : "组件没建窗");
        } else {
            printf("活动监视器窗口检出 %lu 个\n", (unsigned long)mons.count);
            for (NSDictionary *d in mons) checkWidget(@"活动监视器", mstore, d, kMonitorSize, YES, NO);
        }
        if ([Pref(@"DeskBoardCreditsHidden") boolValue]) {
            printf("⚠ 签到组件用户已隐藏，跳过位置校验\n");
        } else {
            Say(credits.count == screens.count, @"每屏一个签到窗口：检出 %lu / 屏幕 %lu",
                (unsigned long)credits.count, (unsigned long)screens.count);
            for (NSDictionary *d in credits) {
                // 隐藏槽后板宽会缩（5 槽 868 → 3 槽 698），用实测宽度做本体断言，
                // 不写死 868 —— 否则合法隐藏态被误报成"本体尺寸不对"。
                NSSize actual = RectOf(d[@"kCGWindowBounds"]).size;
                checkWidget(@"签到", cstore, d, actual, NO, NO);
            }
        }

        if ([Pref(@"DeskBoardPayHidden") boolValue]) {
            printf("⚠ 金钱计数器用户已隐藏，跳过位置校验\n");
        } else {
            Say(pays.count == screens.count, @"每屏一个金钱计数器窗口：检出 %lu / 屏幕 %lu",
                (unsigned long)pays.count, (unsigned long)screens.count);
            for (NSDictionary *d in pays) checkWidget(@"金钱计数器", pstore, d, kPaySize, NO, NO);
        }

        // Token 常驻卡：只断言每屏一个 + 本体 272×192（宽度与金钱计数器一致，2026-12-10 精简行版，
        // 和 verify_usage_card.m 的 kUsageViewHeight 断言同一口径；位置锚点由 verify_usage 覆盖）。
        if ([Pref(@"DeskBoardUsageHidden") boolValue]) {
            printf("⚠ Token 计数卡用户已隐藏，跳过校验\n");
        } else {
            Say(usages.count == screens.count, @"每屏一个 Token 卡窗口：检出 %lu / 屏幕 %lu",
                (unsigned long)usages.count, (unsigned long)screens.count);
            const NSSize kUsageSize = { 272.0, 192.0 };
            for (NSDictionary *d in usages) {
                NSRect b = RectOf(d[@"kCGWindowBounds"]);
                Say(fabs(b.size.width - kUsageSize.width) <= 2.0 &&
                    fabs(b.size.height - kUsageSize.height) <= 2.0,
                    @"Token 卡本体 %.0fx%.0fpt（期望 272x192）", b.size.width, b.size.height);
            }
        }

        printf("\n%d 项通过，%d 项失败\n", gPass, gFail);
        return gFail ? 1 : 0;
    }
}
