// 显示器亮度与盖子状态读数（Token 卡右上角「亮度 xx%」与盖子图标的数据源）。
// 亮度走 DisplayServices 私有接口（dlsym 动态取）。实测口径（tools/probe_bright.m 可复现）：
//   - DisplayServicesGetBrightness 与真实背光一致（IORegistry IOMFBBrightnessLevel 随之变动）；
//   - CoreDisplay_Display_GetUserBrightness 在本机是死值（怎么调都回 1.0），不可用；
//   - 亮度变化回调（RegisterForBrightnessChangeNotifications）参数无公开契约、实测拿不到
//     亮度值，不赌签名 —— 退 10s 低频采样 + 唤醒/屏幕参数变化即刻刷新。
// 盖子状态走 IOKit IOPMrootDomain 的 AppleClamshellState（YES=合盖），同一拍采样。
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

// 任一读数变化才回调：亮度 0~1（<0 = 未知）；盖子 lidKnown=NO 时 lidClosed 无意义。
typedef void (^DeskDisplayStateHandler)(double brightness, BOOL lidKnown, BOOL lidClosed);

@interface DeskDisplayState : NSObject
@property (nonatomic, readonly) double brightness; // <0 = 未知（读数失败 / 无内建屏）
@property (nonatomic, readonly) BOOL lidKnown;     // 盖子状态读到了没有
@property (nonatomic, readonly) BOOL lidClosed;    // YES=合盖
// 启动采样并挂唤醒通知。handler 只在数值变化时回调（不刷屏）。
- (void)startWithHandler:(DeskDisplayStateHandler)handler;
- (void)refreshNow; // 立即采样一次（建窗时兜底首帧）
// 宿主写完亮度后同步缓存：让下一次读回被系统恢复的值时能判成「变化」触发重试，
// 而不是和旧缓存相等被吞掉（合盖压 0 被屏幕重配置还原的场景）。
- (void)noteBrightnessWritten:(double)value;
// 延迟复检一拍：写完亮度后等屏幕重配置落定再读一次，若被系统还原会立刻再触发回调。
- (void)refreshAfterDelay:(NSTimeInterval)delay;
@end

// 读数变化判定（纯函数，可断言）：与上一拍缓存相比，亮度或盖子任一读数变了才算变化。
BOOL DeskDisplayStateChanged(double brightness, BOOL lidKnown, BOOL lidClosed,
                             double prevBrightness, BOOL prevLidKnown, BOOL prevLidClosed);

// 写内建屏亮度（0~1，越界截断）。只走 DisplayServicesSetBrightness ——
// 实测能驱动真实背光（IORegistry IOMFBBrightnessLevel 随之变动）。失败返回 NO。
// 目标固定取内建屏（与读数同一块屏），不跟着 CGMainDisplayID 跑。
BOOL DeskSetDisplayBrightness(double value);

// —— 合盖压 0 策略（纯函数，不碰硬件，可断言）——
// 语义是「状态」不是「跳变」：只要盖子合着且亮度亮于 0，就记下原值并压到 0
// （盖子期间手动调亮也会再压回去）；盖子一开就把记下的原值恢复。
// 读不到盖子状态就不动作；盖子开着且没记值不动作。
typedef NS_ENUM(NSInteger, DeskLidDimAction) {
    DeskLidDimActionNone = 0,
    DeskLidDimActionDimToZero,   // 合盖且亮于 0：newSaved 记原值，调用方压到 0
    DeskLidDimActionRestore,     // 开盖且有记值：newSaved 置 -1，调用方恢复 savedBrightness
};
DeskLidDimAction DeskLidDimPolicy(BOOL nowKnown, BOOL nowClosed,
                                  double nowBrightness, double savedBrightness,
                                  double *newSavedBrightness);

NS_ASSUME_NONNULL_END
