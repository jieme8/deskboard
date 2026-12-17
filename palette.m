#import "palette.h"

NSColor *DeskRGB(int r, int g, int b, double a) {
    return [NSColor colorWithSRGBRed:r / 255.0 green:g / 255.0 blue:b / 255.0 alpha:a];
}

// 文字走中性近白，只有数据刻度保留雷达青 —— 玻璃本身不该有自己的颜色。
DeskPalette DeskPaletteHUD(void) {
    DeskPalette p;
    p.border   = [NSColor clearColor];
    p.sep      = [NSColor colorWithWhite:1 alpha:0.10];
    p.title    = DeskRGB(202, 222, 233, 1);
    p.primary  = DeskRGB(244, 250, 255, 1);
    p.label    = DeskRGB(184, 204, 216, 1);
    p.footer   = DeskRGB(160, 182, 198, 1);
    p.up       = DeskRGB(255, 122, 122, 1);
    p.down     = DeskRGB(120, 226, 172, 1);
    p.accent   = DeskRGB(112, 216, 255, 1);
    p.barTrack = DeskRGB(120, 214, 255, 0.16);
    p.disk     = DeskRGB(111, 214, 192, 1);
    p.high     = DeskRGB(255, 176, 32, 1);
    p.crit     = DeskRGB(255, 90, 90, 1);
    p.unknown  = DeskRGB(160, 182, 198, 1);
    return p;
}
