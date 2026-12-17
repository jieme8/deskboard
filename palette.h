// 桌面组件共用的外观词汇：一套角色色。
// 取值口只留这一份 —— 卡片面板和活动监视器各抄一份，就会出现"改了一个另一个没改"。
#import <AppKit/AppKit.h>

// 组件里所有颜色都从这一个构造口走：sRGB 分量写整数，免得各处混用 deviceRGB / calibratedRGB
NSColor *DeskRGB(int r, int g, int b, double a);

// 无边玻璃一套刻意不分成深浅两版：它是一块没有边框的玻璃，透的是用户自己的壁纸。
typedef struct {
    NSColor *border, *sep, *title, *primary, *label, *footer, *up, *down, *accent, *barTrack;
    NSColor *disk;     // 卡尾磁盘容量子卡：青绿，和四榜的青/绿/橙/紫区分
    // 总量临界条角色色：过高琥珀 / 很高红 / 未知灰，和其余角色色同一个构造口，别在视图里另写 literals。
    NSColor *high, *crit, *unknown;
} DeskPalette;
DeskPalette DeskPaletteHUD(void);
