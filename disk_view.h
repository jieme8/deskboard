// 磁盘空间组件（第 5 块）：卡面只给结论，点击后由 disk_popup 打开详情弹层。
// 卡面 272×164，宽度与其余组件一致；只画快照，不做任何系统调用。
//
// 弹层两个 tab：现在占用 / 最近增长。
// 前者是「此刻谁占地方」，后者是「这两天多出来的是什么」——两个问题分开答，切换不混。
#import <AppKit/AppKit.h>
#import "palette.h"
#import "disk_rules.h"
#import "disk_scan.h"

NS_ASSUME_NONNULL_BEGIN

extern const CGFloat kDiskViewWidth;    // 272
extern const CGFloat kDiskViewHeight;   // 164（与金钱计数器同高）

// 卡面与弹层共用的数据快照。视图只读它，不自己算。
@interface DeskDiskViewModel : NSObject
@property (nonatomic, copy) NSString *volumeName;      // 「Macintosh HD」
@property (nonatomic, assign) double usedBytes;
@property (nonatomic, assign) double totalBytes;
@property (nonatomic, assign) double purgeableBytes;
@property (nonatomic, assign) double deltaBytes;        // 与基线快照的差，0 = 没得比
@property (nonatomic, copy) NSString *deltaLabel;       // 「今日 +15.2 GB」
@property (nonatomic, assign) NSInteger restrictedCount;
@property (nonatomic, copy) NSString *statusText;       // 「上次扫描 13:42」
@property (nonatomic, copy) NSString *progressText;     // 扫描中时的一行状态
@property (nonatomic, assign) double progressFraction;   // 0~1，0 = 不显示进度条
@property (nonatomic, copy) NSArray<DeskDiskVerdict *> *verdicts;      // 现在占多少
@property (nonatomic, copy) NSArray<DeskDiskVerdict *> *growthVerdicts; // 最近多了什么
@property (nonatomic, copy) NSString *summary;          // 一句话总结（白话）
@property (nonatomic, copy) NSString *growthSummary;    // 增长视图的白话总结
@property (nonatomic, copy) NSString *baselineLabel;    // 「跟 昨天 13:42 那次扫描 比」
@property (nonatomic, assign) BOOL scanned;              // 扫过没有
@property (nonatomic, assign) BOOL positionLocked;       // 全局「锁定位置」开着
@end

@interface DeskDiskView : NSView
@property (nonatomic, assign) DeskStyle style;
@property (nonatomic, assign) BOOL locked;
@property (nonatomic, assign) BOOL drawSuppressed;
@property (nonatomic, copy, nullable) void (^onUserMove)(void);
@property (nonatomic, copy, nullable) void (^onHover)(BOOL inside);
@property (nonatomic, copy, nullable) void (^onActivate)(void);
// 点页脚「N 处读不到」：请求打开系统设置里的「完全磁盘访问权限」页。
// 授权后 TCC 那一类路径就能读了（实测 ~/Documents、~/Downloads 等）；
// SIP 保护的那部分（/private/var/folders、TCC 库、.Spotlight-V100）仍然读不到。
@property (nonatomic, copy, nullable) void (^onRequestFullDiskAccess)(void);
// 拖动过程日志（跟活动监视器同一套 onLog 惯例）
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, readonly) BOOL isDragging;

- (void)updateModel:(DeskDiskViewModel *)model;
- (void)setStandInScreenRect:(NSRect)rect;   // 离屏预览：指定采样哪块桌面

// 校验口：断言排版输入，不碰绘制
- (DeskDiskViewModel *)modelForVerify;
- (NSString *)volumeTextForVerify;
- (NSString *)usedTextForVerify;
- (NSString *)percentTextForVerify;
- (NSString *)deltaTextForVerify;
- (NSArray<NSString *> *)legendTextsForVerify;
- (double)cleanFractionForVerify;
- (double)confirmFractionForVerify;
- (double)keepFractionForVerify;
- (NSRect)legendRectAtIndex:(NSInteger)i;
@end

NS_ASSUME_NONNULL_END
