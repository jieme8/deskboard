// 公共绘制层：四块桌面组件共用的配色、玻璃底板、四角准星与描边瓷砖。
// 只放与具体组件无关的绘制原语；各组件自己的图形、缩略图和交互各自实现。
#import <AppKit/AppKit.h>
#import "panel_view.h"

NS_ASSUME_NONNULL_BEGIN

// 配色只认青色一套，不分深浅色：底图本身就是夜里那间蓝光房，
// 亮度和对比全靠底图压暗 + 文字外发光来保证可读。
extern NSColor *DeskCyan(void);
extern NSColor *DeskCyanBright(void);
extern NSColor *DeskInk(void);
extern NSColor *DeskPaper(void);
extern NSColor *DeskMuted(void);
extern NSColor *DeskWarn(void);
// 金额专用金：只给金钱计数器的两处金额，别当第二套强调色四处用
extern NSColor *DeskGold(void);
// 四档外观和卡片面板完全同名同序，这样菜单文案、默认值、用户心智都能对齐。
// 底板也分四档：wallpaper 是"组件背后那块真实桌面"的采样图（视图层负责取）。
// sweep 取 0~1，是扫描带在 rect 里的相对位置；传负数表示这条不画。
void DeskDrawPlatePlate(NSRect rect, NSImage *_Nullable wallpaper, double sweep, double hot);
void DeskDrawPlateFeather(NSRect rect);
// MAC 玻璃·烟熏版：wallpaper 需已按 blur4/sat1.12 采样；这里只叠纱、圆角、发丝边。
void DeskDrawPlateMacGlass(NSRect rect, NSImage *_Nullable wallpaper, CGFloat radius);

// 绘制期外观上下文：各视图 drawRect 开头设置，共用取色函数据此在 MacGlass 下换柔色。
// 默认 Plate，未设置的调用方（浮层/工具）行为与原来完全一致。
void DeskSetDrawStyle(DeskStyle style);
DeskStyle DeskGetDrawStyle(void);
// 无边玻璃 / Bare 都不画底板，由视图直接跳过（无边玻璃只保留文字和文字投影）

// 卡片玻璃底在四档下的不透明度：实底卡压得实，无底那两档几乎全透
double DeskCardFillAlpha(DeskStyle style, double hoverK, double selK);
// 小卡墨底：签到槽、活动监视器四榜/简略格、系统状态卡共用这一份填充 + 青描边，
// 免得三处各写一组 alpha，白壁纸上又出现"这块看得清那块看不清"
void DeskDrawInkPlate(NSRect rect, CGFloat radius, CGFloat inkAlpha, CGFloat edgeAlpha);

// 四角准星括号，一眼就能看出这是个"瞄准框里的界面"
void DeskDrawReticle(NSRect rect, CGFloat inset, CGFloat len, NSColor *color,
                     CGFloat alpha, CGFloat lineWidth);

NS_ASSUME_NONNULL_END
