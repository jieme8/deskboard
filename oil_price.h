// 上海 92 号汽油：模型联网取数 + 官网原文复核 + 本机缓存。纯 Foundation，不碰 AppKit、不读卡面时钟。
//
// 取数三层（主 → 备 → 兜）：
//   1) 模型联网（MiniMax web_search Server Tool）：模型自己搜上海市发改委最新通知，回价格 + 生效日 + 文号 + 链接；
//      同时问一句「下次调价涨还是跌」，并给出国际原油依据与依据链接。
//   2) 我们自己抓官方原文（列表页 → 最新两条通知），做确定性解析，和模型给的数逐字比对 ——
//      对不上以官网为准，并判定这次模型不可信；模型没配 Key / 网搜通道挂了，就直接用官网值。
//   3) 缓存 → 内置核对值。
//
// 三条硬规矩：
//   · 涨价 92# 必须在 4.0–12.0 元/升，生效日不晚于今天且不超过 60 天，否则整条丢弃。
//   · 「还有几天调价」是按 10 个工作日推算的，界面上必须写「预计」，且 12-10 是调价窗口、不等于一定变价。
//   · 「涨还是跌」是模型判断不是事实：依据里的数字必须在依据链接抓回的原文里找得到（数字回指），
//     回指不上就只显示「涨跌待定」，不许只给一个箭头。
#import <Foundation/Foundation.h>
#import "model_config.h"
#import "holiday_calendar.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, DeskOilTrend) {
    DeskOilTrendUnknown = 0,   // 待定：拿不到依据、或依据数字回指不上
    DeskOilTrendUp,             // 预计涨
    DeskOilTrendDown,           // 预计跌
    DeskOilTrendFlat,           // 预计持平（可能搁浅不调）
};

NSString *DeskOilTrendText(DeskOilTrend t);          // 「预计涨」/「预计跌」/「预计持平」/「涨跌待定」
NSString *DeskOilTrendShortText(DeskOilTrend t);     // 「涨」/「跌」/「持平」/「待定」

@interface DeskOilPrice : NSObject
@property (nonatomic, readonly) double price92;           // 元/升
@property (nonatomic, readonly) double previousPrice92;    // 上一次调价的 92#（算涨跌用）
@property (nonatomic, readonly) NSInteger effectiveKey;    // 生效日 20261126
@property (nonatomic, readonly, strong, nullable) NSDate *syncedAt;
@property (nonatomic, readonly, copy) NSString *source;    // "model" / "official" / "builtin"
@property (nonatomic, readonly, copy) NSString *docNumber; // 沪发改价管〔2026〕49号
@property (nonatomic, readonly, copy) NSString *sourceURL; // 官方通知链接
@property (nonatomic, readonly) DeskOilTrend trend;
@property (nonatomic, readonly, copy) NSString *trendReason;     // 「持平 · 布伦特周跌 2.6%」
@property (nonatomic, readonly, copy) NSString *trendSourceURL;  // 依据链接
@property (nonatomic, readonly) NSInteger staleDays;             // 距上次成功同步几天（0=今天）
- (instancetype)initWithPrice92:(double)price92
                 previousPrice92:(double)previousPrice92
                    effectiveKey:(NSInteger)effectiveKey
                       syncedAt:(nullable NSDate *)syncedAt
                         source:(NSString *)source
                       docNumber:(NSString *)docNumber
                       sourceURL:(NSString *)sourceURL
                          trend:(DeskOilTrend)trend
                     trendReason:(NSString *)trendReason
                 trendSourceURL:(NSString *)trendSourceURL NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@end

// 内置核对值：2026-11-26 24 时起生效的 92# 7.98（沪发改价管〔2026〕49号）。
// 模型与官网都拿不到时的最后兜底 —— 宁显示旧值，也不显示编的价。
DeskOilPrice *DeskOilBuiltin(void);

// 硬校验：价格区间、生效日（不晚于今天、不超过 60 天）、来源字段非空。
BOOL DeskOilPriceValid(DeskOilPrice *p, NSError *_Nullable *_Nullable err);
// 缓存可接受性：过期太久的缓存直接丢弃（宁可用内置值，也不要给一个明显过期的数）。
BOOL DeskOilCacheAcceptable(DeskOilPrice *p, NSError *_Nullable *_Nullable err);

// —— 纯函数（断言直接喂样本，不联网）——

// 列表页 → 油价通知条目（倒序）：{title, url, key}，key 是 20261126 这种生效日形式。
NSArray<NSDictionary *> *DeskOilParseListHTML(NSString *html);
// 通知页 → {effectiveKey, price92, docNumber, text}；price92 取不到就是 NSNull。
NSDictionary *DeskOilParseNoticeHTML(NSString *html);
// HTML → 纯文本（去脚本/标签、还原实体、压空白）。
NSString *DeskOilHTMLToText(NSString *html);
// 模型正文 → {effective, price92, doc_number, source, direction, evidence, evidence_source}。
// 正文里没有 JSON 时返回 nil。
NSDictionary *_Nullable DeskOilParseModelText(NSString *text);
// 数字回指：依据句里的每个数字都要能在原文里找到（允许极小的格式误差）。
BOOL DeskOilEvidenceVerifiable(NSString *evidence, NSString *pageText);
// 依据回指（方向判断用）：关键数字必须出现在依据句里，且能在来源页原文里找到。
// 只验这一个关键数字 —— 依据句里别的数字（门槛值、百分比）不一定都出现在新闻页上，
// 逐个数字全查会把方向几乎永远打成「待定」，反而废掉了这个功能。
BOOL DeskOilKeyValueVerifiable(NSString *evidence, double keyValue, NSString *pageText);
// 价格回指：模型给的 92# 价格要在官方原文里找得到。
BOOL DeskOilPriceBackedByNotice(double price92, NSString *noticeText);
// 下次调价窗口：生效日次日起数第 10 个工作日（工作日 = 周一至周五且非法定假日，调休上班日也算）。
NSInteger DeskOilNextWindowKey(NSInteger effectiveKey, DeskHolidayCalendar *_Nullable cal);

// —— 口径唯一来源：卡面文案这几行只在这里拼，别处不要自己写 ——

// 现价：「7.98 元/升」；没有对象时返回「—」。
NSString *DeskOilPriceText(DeskOilPrice *_Nullable o);
// 涨跌：「▼0.35」/「▲0.12」/「持平」；没有对象时返回空串（表示没有参考值）。
// 正数 = 比上次便宜（跌）。跌用绿、涨用红 —— 配色由各视图的调色板给。
NSString *DeskOilDeltaText(DeskOilPrice *_Nullable o);
// 调价窗口一行：「预计 12-10 · 还有 3 天」。
// 窗口日是按 10 个工作日推算的，不是官方通知，所以一律写「预计」。
// todayKey 传 0 表示用今天（DeskOilTodayKey）。天数是自然日天数。
NSString *DeskOilWindowLine(DeskOilPrice *_Nullable o, DeskHolidayCalendar *_Nullable cal,
                            NSInteger todayKey);
// 方向一行：模型的判断 + 依据（「持平 · 原油连跌，测算逼近 50 元搁浅」）。
// 依据回指不上时模型那边就给 Unknown，这里写「涨跌待定」，不许只给一个箭头。
NSString *DeskOilTrendLine(DeskOilPrice *_Nullable o);
// 过期标注：「· 4 天前没更新」；当天同步过返回空串。仅供旧探针兼容，卡面不再单独画。
NSString *DeskOilStaleText(DeskOilPrice *_Nullable o);

// 新鲜度三态：决定卡面短标与菜单完整标的文案/配色。
// 今日 = 今天成功核对过；缓存 = 今天没抓但上次数据仍可用；内置 = 兜底核对值。
typedef NS_ENUM(NSInteger, DeskOilFreshness) {
    DeskOilFreshnessToday = 0,
    DeskOilFreshnessCached,
    DeskOilFreshnessBuiltin,
};
DeskOilFreshness DeskOilFreshnessOf(DeskOilPrice *_Nullable o);
// 卡面短标（8pt，跟在「上海 92 号汽油」后）：「· 今日」/「· 缓存4天」/「· 内置」。
// 刻意不带时分：行 1 右侧还要放现价与涨跌，长标会把价格挤成省略号。
NSString *DeskOilFreshnessText(DeskOilPrice *_Nullable o);
// 菜单完整标：「· 今日核对（官网 00:30）」/「· 缓存 12-06（官网）」/「· 内置兜底值」。
NSString *DeskOilFreshnessMenuText(DeskOilPrice *_Nullable o);
NSString *DeskOilSourceText(DeskOilPrice *_Nullable o);

// —— 模型通道（纯函数）——
NSArray<NSDictionary *> *DeskOilMessages(NSString *today, double knownPrice92, NSString *knownEffective);

// —— 缓存（oil-price.json，原子写；读取再过一次闸）——
NSString *DeskOilCachePath(NSString *dir);
BOOL DeskOilSaveCache(DeskOilPrice *p, NSString *dir, NSError *_Nullable *_Nullable err);
DeskOilPrice *_Nullable DeskOilLoadCache(NSString *dir);
// 上次成功同步是哪个自然日（yyyyMMdd），用来判断「今天要不要再更新一次」。
NSInteger DeskOilLastSyncDay(NSString *dir);
// 上一次「尝试」的时间和结果：失败的尝试也要记账，否则 30 分钟一跑就是每天几十次模型调用。
NSInteger DeskOilLastAttemptDay(NSString *dir);
NSTimeInterval DeskOilLastAttemptAt(NSString *dir);
BOOL DeskOilLastAttemptOK(NSString *dir);
BOOL DeskOilRecordAttempt(NSString *dir, BOOL ok);// 今天（yyyyMMdd）。
NSInteger DeskOilTodayKey(void);
// 现在要不要真的联网（纯函数，好断言）：
//   今天成功过 → 不要；今天失败过且距上次尝试不足 2 小时 → 不要；否则要。
BOOL DeskOilShouldSyncNow(NSString *dir);

// —— 同步编排：active = 内存 → 缓存 → 内置；sync 成功覆盖缓存，失败保留 active ——
@interface DeskOilSync : NSObject
- (instancetype)initWithCacheDir:(NSString *)dir NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
@property (nonatomic, copy, nullable) void (^onLog)(NSString *message);
@property (nonatomic, copy, nullable) void (^onSyncDone)(DeskOilPrice *_Nullable active,
                                                         NSError *_Nullable err);
@property (nonatomic, readonly, getter=isSyncing) BOOL syncing;
@property (nonatomic, readonly, strong, nullable) NSError *lastError;
- (nullable DeskOilPrice *)activePrice;
// 每天更新一次：今天还没成功同步过就发起；已同步过则直接回调当前值、不联网。
- (void)checkDailyIfNeededWithRoute:(nullable DeskModelRoute *)route
                          calendar:(nullable DeskHolidayCalendar *)cal;
// 手动强制同步（菜单「立即更新油价」用）。
- (void)syncWithRoute:(nullable DeskModelRoute *)route
             calendar:(nullable DeskHolidayCalendar *)cal;
@end

NS_ASSUME_NONNULL_END
