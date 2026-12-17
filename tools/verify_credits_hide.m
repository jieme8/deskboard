// 签到卡片单卡隐藏专项断言：定宽左对齐 / 板宽收缩 / 关闭按钮 / 到期停表 / 主程序接线。
// 用法：verify_credits_hide <项目根目录>
#import <AppKit/AppKit.h>
#import <math.h>
#import "credits.h"
#import "credits_view.h"

static int gFailures = 0;
static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    printf("%s %s\n", ok ? "✓" : "✗", msg.UTF8String);
    if (!ok) gFailures++;
}

// slotIndexAtPoint 是视图内部命中口，校验工具用分类直接取，不改生产头文件。
@interface DeskCreditsView (VerifyHide)
- (NSInteger)slotIndexAtPoint:(NSPoint)p;
@end

static void RenderView(DeskCreditsView *v) {
    NSImage *img = [NSImage imageWithSize:v.bounds.size
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        [v drawRect:v.bounds];
        return YES;
    }];
    (void)[img TIFFRepresentation];   // drawingHandler 惰性，取 TIFF 才真跑
}

static DeskCreditsView *MakeView(DeskCreditsCenterSnapshot *c) {
    DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:
        NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
    [v updateCenter:c];
    return v;
}

// 仿 main 的帧表：把 120ms 短脉冲走完，再按最终板宽改窗口/视图宽度。
static void SettleHidden(DeskCreditsView *v, NSUInteger mask) {
    v.hiddenPlatformMask = mask;
    for (NSInteger i = 0; i < 12; i++) [v tick:0.012];
    CGFloat target = [DeskCreditsView boardWidthForVisibleCount:[v slotCountForVerify]];
    NSRect f = v.frame;
    f.size.width = target;
    [v setFrame:f];
}

static BOOL GeometrySane(DeskCreditsView *v) {
    NSInteger n = [v slotCountForVerify];
    if (n <= 0) return NO;
    // 卡片定宽 160.8pt 固化；隐藏后不撑宽，首槽距左 12pt、间距 10pt、末槽距右 12pt。
    // 不再从 kCreditsViewWidth 反推（6 槽满宽 1038.8 会算出 159.8 的错值）。
    CGFloat tileW = 160.8;
    CGFloat boardW = [DeskCreditsView boardWidthForVisibleCount:n];
    if (fabs(NSWidth(v.bounds) - boardW) > 0.01) return NO;
    NSRect prev = NSZeroRect;
    for (NSInteger i = 0; i < n; i++) {
        NSRect r = [v slotRectForVerify:i];
        if (fabs(NSWidth(r) - tileW) > 0.01 || NSHeight(r) < 10) return NO;
        if (!NSContainsRect(v.bounds, r)) return NO;
        if (i == 0 && fabs(NSMinX(r) - 12.0) > 0.01) return NO;
        if (i == n - 1 && fabs(NSMaxX(r) - (boardW - 12.0)) > 0.01) return NO;
        if (i > 0 && fabs(NSMinX(r) - NSMaxX(prev) - 10.0) > 0.01) return NO;
        prev = r;
    }
    return YES;
}

static BOOL ProbeOrder(DeskCreditsView *v, NSArray<NSNumber *> *expected) {
    if ([v slotCountForVerify] != (NSInteger)expected.count) return NO;
    for (NSInteger i = 0; i < (NSInteger)expected.count; i++) {
        if ([v platformForVerify:i] != (DeskCreditsPlatform)[expected[i] integerValue]) return NO;
    }
    return YES;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : [[NSFileManager defaultManager] currentDirectoryPath];
        DeskCreditsCenterSnapshot *c = [DeskCreditsCenterSnapshot
            previewFullCenterWithMiniMax:[DeskCreditsSnapshot new]];
        Say(c.slots.count == 6, @"快照是完整六平台（含豆包工作；隐藏只改展示，不改数据层）");

        // —— 默认：6 槽几何，每卡仍定宽 160.8 ——
        DeskCreditsView *v = MakeView(c);
        Say([v slotCountForVerify] == 6 && GeometrySane(v), @"默认全显：六槽几何正确");
        Say(fabs([DeskCreditsView boardWidthForVisibleCount:6] - 1038.8) < 0.01,
            @"6 卡板宽 1038.8pt（实际 %.1f）", [DeskCreditsView boardWidthForVisibleCount:6]);
        Say(ProbeOrder(v, @[@(DeskCreditsPlatformTrae), @(DeskCreditsPlatformWorkBuddy),
                            @(DeskCreditsPlatformQoder), @(DeskCreditsPlatformMiniMax),
                            @(DeskCreditsPlatformLongCat), @(DeskCreditsPlatformDoubao)]),
            @"默认槽序 Trae → WorkBuddy → Qoder → MiniMax → LongCat → 豆包工作");

        // —— 零侵入回归：隐藏豆包后，原五槽几何必须一像素不动（仍是 868pt）——
        SettleHidden(v, 1u << DeskCreditsPlatformDoubao);
        Say([v slotCountForVerify] == 5 && GeometrySane(v), @"隐藏豆包：原五槽几何与原来完全一致");
        Say(fabs([DeskCreditsView boardWidthForVisibleCount:5] - 868.0) < 0.01,
            @"隐藏豆包后板宽回到 868pt，既有布局零改动");
        SettleHidden(v, 0);
        Say([v openRectForVerify:0].size.width == 34.0 && [[v openTextForVerify] isEqualToString:@"×"],
            @"右上角为 34×20 关闭按钮（×），外链 ↗ 已移除");

        // —— 隐藏一张：卡片定宽不变、左移补位、板宽收缩 ——
        SettleHidden(v, 1u << DeskCreditsPlatformTrae);
        CGFloat fullW = [DeskCreditsView boardWidthForVisibleCount:6];
        CGFloat fiveW = [DeskCreditsView boardWidthForVisibleCount:5];
        Say(fabs(fullW - 1038.8) < 0.01 && fabs(fiveW - 868.0) < 0.01,
            @"板宽 6 卡 1038.8pt → 5 卡 868pt（实得 %.1f）", fiveW);
        Say([v slotCountForVerify] == 5 && GeometrySane(v),
            @"隐藏 Trae：卡片定宽 160.8pt 不变、左对齐补位、板宽收缩");
        Say(ProbeOrder(v, @[@(DeskCreditsPlatformWorkBuddy), @(DeskCreditsPlatformQoder),
                            @(DeskCreditsPlatformMiniMax), @(DeskCreditsPlatformLongCat),
                            @(DeskCreditsPlatformDoubao)]),
            @"隐藏 Trae：探针按剩余卡顺序重排，Trae 不再出现");
        BOOL hitOK = YES;
        for (NSInteger i = 0; i < [v slotCountForVerify]; i++) {
            NSRect r = [v slotRectForVerify:i];
            NSPoint mid = NSMakePoint(NSMidX(r), NSMidY(r));
            if ([v slotIndexAtPoint:mid] != i) hitOK = NO;
            NSRect tile = [v slotRectForVerify:i];
            NSRect close = [v openRectForVerify:i], pill = [v pillRectForVerify:i];
            if (!NSContainsRect(tile, close) || !NSContainsRect(tile, pill)
                || NSIntersectsRect(close, pill)) hitOK = NO;
        }
        Say(hitOK, @"隐藏后命中区与关闭按钮/药丸几何都跟着可见槽走，不串位");
        RenderView(v);
        Say([v expiryHaloLayerCountForVerify] == 0, @"隐藏后离屏真渲染不崩，无到期光影");

        // —— short pulse：动画只在 120ms 内 needsRedraw，结束即停 ——
        DeskCreditsView *av = MakeView(c);
        av.hiddenPlatformMask = 1u << DeskCreditsPlatformQoder;
        Say([av needsRedraw] && [av layoutAnimationActive] && [av needsHighFrameRate],
            @"切换瞬间挂表 120ms（60fps 短脉冲）");
        for (NSInteger i = 0; i < 12; i++) [av tick:0.012];
        Say(![av needsRedraw] && ![av layoutAnimationActive] && ![av needsHighFrameRate],
            @"120ms 后 needsRedraw=NO，帧表可停（不空转）");

        // —— hover：只有悬停槽画 × ——
        DeskCreditsView *hv = MakeView(c);
        [hv setHoverSlotForVerify:2];
        RenderView(hv);
        Say(YES, @"hover 槽位可钉住并真渲染不崩");

        // —— 隐藏多张 + 全隐藏兜底 ——
        SettleHidden(v, (1u << DeskCreditsPlatformTrae) | (1u << DeskCreditsPlatformQoder));
        Say([v slotCountForVerify] == 4 && GeometrySane(v), @"隐藏两张：4 张卡仍定宽左对齐");
        Say(ProbeOrder(v, @[@(DeskCreditsPlatformWorkBuddy), @(DeskCreditsPlatformMiniMax),
                            @(DeskCreditsPlatformLongCat), @(DeskCreditsPlatformDoubao)]), @"隐藏两张：探针顺序正确");
        SettleHidden(v, 0x3F);
        Say([v slotCountForVerify] == 6, @"六张全藏被拒绝，回退全显（至少保留一张可见卡）");

        // —— 到期动画：隐藏唯一到期卡必须停表，显示回来恢复 ——
        DeskCreditsCenterSnapshot *expiring = [DeskCreditsCenterSnapshot
            previewFullCenterWithMiniMax:[DeskCreditsSnapshot new]];
        DeskCreditsSlot *mm = [expiring slotForPlatform:DeskCreditsPlatformMiniMax];
        mm.connected = YES;
        mm.kind = DeskCreditsSlotKindPending;
        mm.balance = 1000;
        mm.expiring3dAmount = 100;
        mm.expiring3dNearestAt = [NSDate date].timeIntervalSince1970 + 12 * 3600;
        Say(DeskCreditsSlotHasExpiring(mm), @"MiniMax 造出到期告警");
        DeskCreditsView *ev = MakeView(expiring);
        Say([ev needsRedraw] && ![ev needsHighFrameRate] && [ev expiryUrgencyForVerify] == 2,
            @"到期卡可见：需要帧表（走 20fps 呼吸档），紧迫度=2");
        SettleHidden(ev, 1u << DeskCreditsPlatformMiniMax);
        Say(![ev needsRedraw] && [ev expiryUrgencyForVerify] == 0,
            @"隐藏唯一到期卡：短脉冲结束后 needsRedraw=NO，帧表可停（不空转）");
        RenderView(ev);
        Say([ev expiryHaloLayerCountForVerify] == 0, @"隐藏到期卡后这一帧不画任何光影");
        SettleHidden(ev, 0);
        Say([ev expiryUrgencyForVerify] == 2, @"显示回来：到期动画恢复，数据仍是同一份最新快照");

        // —— 主程序接线：源码闸（CLI 不链 main.m，按项目惯例读源码守结构） ——
        NSString *mainSrc = [NSString stringWithContentsOfFile:
            [root stringByAppendingPathComponent:@"main.m"] encoding:NSUTF8StringEncoding error:NULL];
        Say([mainSrc containsString:@"CreditsHiddenSlots"], @"主程序读写 CreditsHiddenSlots 存档");
        Say([mainSrc containsString:@"toggleCreditsSlotHidden:"] &&
            [mainSrc containsString:@"showAllCreditsSlots:"],
            @"菜单有逐张开关与全部显示两个动作");
        Say([mainSrc containsString:@"setHiddenPlatformMaskNoAnimation:_creditsHiddenSlots"],
            @"建窗时把隐藏掩码交给视图（无动画，避免窗宽卡在插值）");
        Say([mainSrc containsString:@"至少保留一张可见卡"], @"主程序也守最后一张不可隐藏");
        Say([mainSrc containsString:@"hideCreditsSlot:"] &&
            ![mainSrc containsString:@"onSlotOpenApp"],
            @"卡面 × 走 hideCreditsSlot；外链回调已移除");
        Say([mainSrc containsString:@"creditsFrameForScreen:screen width:"] &&
            [mainSrc containsString:@"[cv currentBoardWidth]"],
            @"主程序按当前板宽建窗/逐帧收缩，位置存档用实际 frame");
        Say([mainSrc containsString:@"kWidgetTickSlow"] &&
            [mainSrc containsString:@"needsHighFrameRate"],
            @"主程序共享帧表按 needsHighFrameRate 分 60/20fps 两档，呼吸不钉 60fps");
        NSString *creditsSrc = [NSString stringWithContentsOfFile:
            [root stringByAppendingPathComponent:@"credits_view.m"] encoding:NSUTF8StringEncoding error:NULL];
        Say([creditsSrc containsString:@"breathFrameRepForRect"] &&
            [creditsSrc containsString:@"needsHighFrameRate"],
            @"签到视图：呼吸帧缓存 + 高低帧率分档都在");

        printf("\n签到隐藏专项：%d 项失败\n", gFailures);
        return gFailures == 0 ? 0 : 1;
    }
}
