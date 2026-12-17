// 告警事件层：把「卡面上那盏呼吸灯」变成一件可以拿去干活的事。
//
// 这一层只做四件事，全是纯逻辑，不联网、不画界面：
//   1. 跨拍比对：进黄区触发一次、进红区再触发一次、掉回线下重新武装（防抖）；
//      越线要**连续撑满 settle 秒**才算数 —— 开机、编译、切窗口那一下的尖峰不该报警。
//   2. 证据快照：告警那一刻的读数、阈值、Top 进程、持续多久、在往哪走 —— 界面上的
//      「为什么这么说」和发给模型的载荷都用它，两个地方不各算各的。
//   3. 意义判定：这次越线到底**要不要管**。四个档：不用管 / 可以放着 / 值得处理 /
//      正在变糟。判定只看三样：持续多久、能不能归因到一个 App、还在不在涨。
//   4. 本地结论：免费、立刻能给的判断。模型没回来、没配 Key、判空被丢弃时，
//      界面上显示的就是它 —— 宁可给本地判断，也不给空白。
//
// 判定口径跟卡面完全一致：都走 DeskTotalStateForFraction 和同一份 DeskTotalConfig，
// 别在这里另写一套阈值 —— 写两套就会出现「灯亮着但没报警」或者反过来。
#import <Foundation/Foundation.h>
#import "monitor_view.h"
#import "sysmon.h"
#import "procs.h"

@class DeskHistory;

NS_ASSUME_NONNULL_BEGIN

// 告警档位。跟视图的 DeskTotalState 对齐，但这里只关心「有没有越线」。
typedef NS_ENUM(NSInteger, DeskAlertLevel) {
    DeskAlertLevelNone = 0,   // 没越线
    DeskAlertLevelHigh,       // 进了黄区（过高）
    DeskAlertLevelCritical,   // 进了红区（很高）
};

// 这次告警**要不要管**。旧版没有这一层 —— 只要越线就印一句「X 占了最大头」，
// 那句话既没说要紧还是不要紧，也没说能干什么，等于没说。
typedef NS_ENUM(NSInteger, DeskAlertMeaning) {
    DeskAlertMeaningNone = 0,  // 不用管：刚越线 / 幅度小且归不了因
    DeskAlertMeaningChill,     // 可以放着：越线不久、或归不了因，盯着就行
    DeskAlertMeaningAct,       // 值得处理：撑得够久，而且能指到具体的 App
    DeskAlertMeaningWorse,     // 正在变糟：还在往上走
};

// 告警那一刻的证据快照。
@interface DeskAlertSnapshot : NSObject

@property (nonatomic, assign) NSInteger metric;           // DeskMonitorMetric*
@property (nonatomic, copy)   NSString *metricName;       // 「CPU 10s」
@property (nonatomic, assign) double fraction;             // 0~1，占分母的份额
@property (nonatomic, assign) double highThreshold;       // 0~1，过高线
@property (nonatomic, assign) double criticalThreshold;    // 0~1，很高线
@property (nonatomic, copy)   NSString *valueText;        // 「96%（占整机）」「22.1 / 24 GiB（占物理内存 92%）」
// 面板证据格分主值与小字（demo 的 <b>96%<small>占整机</small></b> 那种结构）
@property (nonatomic, copy)   NSString *valueMain;        // 「96%」「18.0 / 24.0 GiB」
@property (nonatomic, copy)   NSString *valueDetail;      // 「占整机」「占物理内存 75%」
// 补充说明（可空）。归因不成立时写一句「贡献很分散」——
// 这句话会进载荷，它决定模型敢不敢下结论（模型被要求这种情况必须认）。
@property (nonatomic, copy, nullable) NSString *note;
@property (nonatomic, assign) double cpuTemp;              // °C，<0 = 未知
@property (nonatomic, assign) NSInteger thermal;            // NSProcessInfoThermalState 0..3，<0 = 未知
@property (nonatomic, assign) double swapUsed;              // 交换已用字节，<0 = 未知
// 主要贡献进程：名字和各自的读数（「78.0%」「6.4 GiB」）。顺序就是排名。
@property (nonatomic, copy)   NSArray<NSString *> *topNames;
@property (nonatomic, copy)   NSArray<NSString *> *topValues;
// 榜首占该指标总量的百分比。低于 DeskAlertSpreadShareLimit 就归因不成立。
@property (nonatomic, assign) double topShare;
@property (nonatomic, assign) BOOL spreadOut;             // 贡献分散 → 归不到某一个程序
@property (nonatomic, assign) NSTimeInterval timestamp;

// —— 意义判定要用的三样 ——
@property (nonatomic, assign) double overSeconds;         // 已经连续越线多少秒（0 = 不知道）
@property (nonatomic, assign) double trendPerMinute;      // 近 5 分钟每分钟变化多少个百分点；<0 = 不知道
@property (nonatomic, assign) double baseline;            // 近 12h 同指标平均值（原始量纲）；<0 = 不知道
@property (nonatomic, assign) double baselineFraction;    // 同一平均换算成占分母的份额（0~1）；<0 = 不知道
@property (nonatomic, assign) double baselineCovered;     // 基线攒了多少秒（不够就不能拿它说事）

// —— App 归因：把主进程和它的 Helper 算成一个 App ——
@property (nonatomic, copy, nullable) NSString *appName;      // 「Google Chrome」；nil = 归不到一个 App
@property (nonatomic, assign) double appShare;                // 这个 App 占该指标总量的百分比
@property (nonatomic, assign) NSUInteger appProcCount;        // 这个 App 一共几个进程在榜上
@property (nonatomic, copy)   NSArray<NSString *> *appProcNames;   // 榜上那几个进程名（给「谁造成的」列）
@property (nonatomic, copy)   NSArray<NSString *> *appProcValues;  // 各自读数
@property (nonatomic, assign) BOOL appSpreadOut;              // App 归因也撑不起四分之一 → 还是归不了因
@property (nonatomic, copy, nullable) NSString *appPath;      // .app 包路径（给「打开这个 App」用）

@end

// 榜首份额低于这个数就当「归因不成立」。本地先判一次，模型再判一次，
// 两个都判不成立才给「无法判断」。
extern const double DeskAlertSpreadShareLimit;   // 25.0（%）
// 越线要连续撑满这么多秒才算一次告警。开机、编译、切窗口的一下尖峰不该报警。
extern const NSTimeInterval DeskAlertSettleSeconds;   // 20.0
// 撑满这么多秒、归因到一个 App 且远高于基线，才够格说「值得处理」。
extern const NSTimeInterval DeskAlertWorthSeconds;    // 300.0（5 分钟）
// 撑满这么久就无论如何都值得看一眼（归因分散也一样）。
extern const NSTimeInterval DeskAlertLongSeconds;     // 600.0（10 分钟）
// 榜首 App 聚合占比要到这个数才算「能归因」。
extern const double DeskAlertWorthShare;              // 50.0（%）
// 比 12h 基线高这么多倍才算「不是平时的常态」。
extern const double DeskAlertWorthTimes;              // 2.0
// 每分钟涨这么多个百分点就算「正在变糟」。
extern const double DeskAlertWorseSlope;              // 5.0
// 温度到这个数算「已经热到影响体验」。
extern const double DeskAlertHotTemp;                 // 95.0（°C）

// 某一拍这个指标占分母的份额（0~1；<0 = 未知）。
// 口径跟卡面那条总量条完全一致 —— 两处各算一套，就会出现「灯亮着但不报警」或者反过来。
double DeskAlertFractionForMetric(NSInteger metric, DeskStats *stats,
                                   double energySum, DeskTotalConfig config);

// 造一次告警的证据快照。界面上的「实测证据」和发模型的载荷用的是同一份。
// rows 是这一拍的全部进程（要现算各榜的 Top 4）。
DeskAlertSnapshot *DeskAlertSnapshotMake(NSInteger metric, double fraction,
                                          DeskStats *stats, NSArray<DeskProc *> *rows,
                                          double energySum, DeskTotalConfig config);

// 补上意义判定要的三样：持续多久、在往哪走、12h 基线，以及 App 归因。
// 单独一步是因为它要历史桶和每进程可执行路径（一次系统调用）—— 平时不跑，只在告警时跑一次。
void DeskAlertSnapshotEnrich(DeskAlertSnapshot *snap, DeskStats *stats,
                             NSArray<DeskProc *> *rows,
                             DeskHistory *_Nullable hist, NSTimeInterval now,
                             double overSeconds, DeskTotalConfig config);

// —— 纯函数（断言直接喂样本，不碰系统）——

// 指标名。跟卡面上印的一样，别写两套。
NSString *DeskAlertMetricName(NSInteger metric);

// 当前占比落在哪一档。fraction < 0（未知）一律按「没越线」处理 ——
// 哨兵值不该触发任何东西。
DeskAlertLevel DeskAlertLevelForFraction(NSInteger metric, double fraction, DeskTotalConfig config);

// 榜首份额低于门槛 → 归因不成立。
BOOL DeskAlertIsSpreadOut(double topShare);

// 意义判定：这次越线要不要管。
DeskAlertMeaning DeskAlertMeaningFor(DeskAlertSnapshot *snap);
// 档位的四个字（「不用管」/「可以放着」/「值得处理」/「正在变糟」）
NSString *DeskAlertMeaningText(DeskAlertMeaning meaning);
// 档位对应的药丸样式（none / ok / warn / crit），面板直接拿去上色。
NSString *DeskAlertMeaningPill(DeskAlertMeaning meaning);

// 本地结论：一句话结论 + 一段大白话 + 几条建议 + 三行「为什么这么说」+ 「谁造成的」。
// 永远给得出 —— 这些都不需要模型。
NSString *DeskAlertLocalHeadline(DeskAlertSnapshot *snap);
NSString *DeskAlertLocalPlain(DeskAlertSnapshot *snap);
NSArray<NSString *> *DeskAlertLocalAdvice(DeskAlertSnapshot *snap);
NSArray<NSString *> *DeskAlertWhyLines(DeskAlertSnapshot *snap);
NSString *DeskAlertWhoTitle(DeskAlertSnapshot *snap);
NSString *DeskAlertWhoDetail(DeskAlertSnapshot *snap);

// 边沿检测 + 冷却。跨拍的状态表在这里，App 层每拍喂一次。
@interface DeskAlertTracker : NSObject

// 同指标两次报警的最小间隔（秒）。默认 600（10 分钟）。
@property (nonatomic, assign) NSTimeInterval cooldown;
// 越线要连续撑满多少秒才算数。默认 DeskAlertSettleSeconds。
@property (nonatomic, assign) NSTimeInterval settle;

// 喂一拍：返回 YES 表示「这一刻该报警了」。
// 规则：① 只有档位**升高**的那一拍才算触发（进黄区一次、再进红区又一次）；
//      ② 掉回「没越线」才重新武装，中间在黄区里晃不算新事件；
//      ③ 冷却期内不触发，但状态照记（冷却结束后的第一次升高仍然有效）；
//      ④ 越线得连续撑满 settle 秒 —— 一下尖峰不算告警。
- (BOOL)shouldTriggerMetric:(NSInteger)metric
                       level:(DeskAlertLevel)level
                         now:(NSTimeInterval)now;

// 只看状态、不问要不要触发（给校验和界面用）。
- (DeskAlertLevel)levelForMetric:(NSInteger)metric;
- (NSTimeInterval)lastTriggerAtForMetric:(NSInteger)metric;
// 这个指标已经连续越线多少秒（没越线 = 0）。
- (NSTimeInterval)overSecondsForMetric:(NSInteger)metric now:(NSTimeInterval)now;

// 模型请求冷却：同一指标刚问过模型就别再问（点一次问一次会烧钱）。
// 跟上面的告警边沿是两回事：边沿管「是不是新警报」，这里管「能不能再花钱问一次」。
- (BOOL)modelRequestAllowedForMetric:(NSInteger)metric now:(NSTimeInterval)now;
- (void)noteModelRequestForMetric:(NSInteger)metric now:(NSTimeInterval)now;

// 静默到某个时刻：这个指标在那之前不再触发（通知里的「1 小时后提醒」）。
- (void)snoozeMetric:(NSInteger)metric until:(NSTimeInterval)until;
- (NSTimeInterval)snoozeUntilForMetric:(NSInteger)metric;

// 清空（切盘、重置存档、换屏时用）。
- (void)reset;

@end

NS_ASSUME_NONNULL_END
