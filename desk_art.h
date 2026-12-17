// 公共绘制层：桌面组件共用的配色与内层墨底。
// 只放与具体组件无关的绘制原语；各组件自己的图形、缩略图和交互各自实现。
#import <AppKit/AppKit.h>
#import "palette.h"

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

// 小卡墨底：签到槽、活动监视器四榜/简略格、系统状态卡共用这一份填充 + 青描边，
// 免得三处各写一组 alpha，白壁纸上又出现"这块看得清那块看不清"
void DeskDrawInkPlate(NSRect rect, CGFloat radius, CGFloat inkAlpha, CGFloat edgeAlpha);

NS_ASSUME_NONNULL_END
