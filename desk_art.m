// 公共绘制层实现：只保留跨组件共用的绘制原语。
#import "desk_art.h"

#pragma mark - 配色

static NSColor *VC(int r, int g, int b, double a) {
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

NSColor *DeskCyan(void)       { return VC(112, 216, 255, 1.0); }  // 主色
NSColor *DeskCyanBright(void) { return VC(178, 238, 255, 1.0); }  // 高亮和选中
NSColor *DeskInk(void)        { return VC(10, 26, 42, 1.0); }     // 深色底
NSColor *DeskPaper(void)      { return VC(226, 246, 255, 1.0); }  // 主文字
NSColor *DeskMuted(void)      { return VC(126, 176, 206, 1.0); }  // 次要文字
NSColor *DeskWarn(void)       { return VC(255, 138, 122, 1.0); }  // 退回/清空这类破坏性动作
NSColor *DeskGold(void)       { return VC(255, 209, 107, 1.0); }  // 金额专用（本月/今日已赚）

#pragma mark - 内层墨底

void DeskDrawInkPlate(NSRect rect, CGFloat radius, CGFloat inkAlpha, CGFloat edgeAlpha) {
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:rect xRadius:radius yRadius:radius];
    [[DeskInk() colorWithAlphaComponent:inkAlpha] setFill];
    [plate fill];
    [[DeskCyan() colorWithAlphaComponent:edgeAlpha] setStroke];
    plate.lineWidth = 1.0;
    [plate stroke];
}
