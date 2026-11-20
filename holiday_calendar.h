// 节假日日历：法定节假日放假区间 + 调休上班日。纯 Foundation，不读时钟、不碰 AppKit。
// 数据三层：模型同步（启动/手动）→ 本机缓存 Holidays/holidays-<year>.json → 内置官方核对表（2026/2027）。
// 模型输出一律过 DeskHolidayCalendarValid 硬校验，不过不采纳；
// 有内置官方表的年份还须与内置表逐日语义一致（假日天集合 + 调休键集合，忽略名字/块切分）。
#import <Foundation/Foundation.h>
#import "model_config.h"

NS_ASSUME_NONNULL_BEGIN

NSInteger DeskDayKey(NSInteger year, NSInteger month, NSInteger day);   // 20261001

@interface DeskHoliday : NSObject
@property (nonatomic, readonly, copy) NSString *name;      // "国庆节"
@property (nonatomic, readonly) NSInteger startKey;        // 20261001
@property (nonatomic, readonly) NSInteger endKey;          // 20261007
@property (nonatomic, readonly) NSInteger days;            // 由区间展开计算
- (instancetype)initWithName:(NSString *)name startKey:(NSInteger)startKey endKey:(NSInteger)endKey;
- (instancetype)init NS_UNAVAILABLE;
@end

@interface DeskHolidayCalendar : NSObject
@property (nonatomic, readonly) NSInteger year;
@property (nonatomic, readonly, copy) NSArray<DeskHoliday *> *holidays;        // 按 startKey 升序
@property (nonatomic, readonly, copy) NSArray<NSNumber *> *swapWorkdayKeys;    // 升序
@property (nonatomic, readonly, copy) NSString *source;    // "builtin" / "model"
@property (nonatomic, readonly, strong, nullable) NSDate *syncedAt;
@property (nonatomic, readonly) NSInteger totalHolidayDays;
- (instancetype)initWithYear:(NSInteger)year
                    holidays:(NSArray<DeskHoliday *> *)holidays
             swapWorkdayKeys:(NSArray<NSNumber *> *)swapKeys
                      source:(NSString *)source
                    syncedAt:(nullable NSDate *)syncedAt NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (BOOL)isHolidayKey:(NSInteger)dayKey;        // 年份不符一律 NO
- (BOOL)isSwapWorkdayKey:(NSInteger)dayKey;
- (NSInteger)holidayIndexForKey:(NSInteger)dayKey;   // 命中第几块（0 起），未命中 -1
@end

// 内置表：国务院办公厅通知逐字核对（2026：2025-11-04 发布；2027：国办发明电〔2026〕10号）。
DeskHolidayCalendar *_Nullable DeskHolidayBuiltinCalendar(NSInteger year);

// 硬校验：调休必须是周六/周日；锚点 1/1、5/1、10/1–3 必须在假日内；春节 ≥4 天块落在 1/20–2/20；
// 清明窗口 4/3–4/6 有假日；全年假日 20–35 天、调休 2–10 天；假日与调休不重叠；
// 块 5–9 个、每块 1–10 天且同年、块间不重叠。
BOOL DeskHolidayCalendarValid(DeskHolidayCalendar *cal, NSError *_Nullable *_Nullable err);

// —— 模型通道（纯函数）——
NSArray<NSDictionary *> *DeskHolidayMessages(NSInteger year);
DeskHolidayCalendar *_Nullable DeskHolidayParseModelText(NSString *text, NSInteger year,
                                                         NSError *_Nullable *_Nullable err);

// —— 缓存（holidays-<year>.json，原子写；读取再过一次硬校验）——
NSString *DeskHolidayCachePath(NSString *dir, NSInteger year);
BOOL DeskHolidaySaveCache(DeskHolidayCalendar *cal, NSString *dir, NSError *_Nullable *_Nullable err);
DeskHolidayCalendar *_Nullable DeskHolidayLoadCache(NSInteger year, NSString *dir);

// —— 同步编排：active = 内存 → 缓存 → 内置 → nil；sync 成功覆盖缓存，失败保留 active ——
@interface DeskHolidaySync : NSObject
- (instancetype)initWithCacheDir:(NSString *)dir NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, copy, nullable) void (^onSyncDone)(DeskHolidayCalendar *_Nullable active,
                                                         NSError *_Nullable err);
@property (nonatomic, readonly, getter=isSyncing) BOOL syncing;
@property (nonatomic, readonly, strong, nullable) NSError *lastError;
- (nullable DeskHolidayCalendar *)activeCalendarForYear:(NSInteger)year;
// 须主线程调用：route=nil 时立即同步回调 onSyncDone，联网完成回调也在主线程。
- (void)syncYear:(NSInteger)year route:(nullable DeskModelRoute *)route;
@end

NS_ASSUME_NONNULL_END
