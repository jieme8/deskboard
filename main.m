// DeskBoard — 贴在桌面层的小组件：毛玻璃卡片 + 可拖拽 + 菜单栏图标
#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>
#import <CoreGraphics/CoreGraphics.h>
#import <fcntl.h>
#import <unistd.h>
#import <CoreGraphics/CoreGraphics.h>
#import "places.h"
#import "sysmon.h"
#import "quad.h"
#import "procs.h"
#import "monitor_view.h"
#import "monitor_alert.h"
#import "monitor_ai.h"
#import "monitor_insight.h"
#import "credits.h"
#import "credits_record.h"
#import "credits_view.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "longcat_login.h"
#import "payclock.h"
#import "holiday_calendar.h"
#import "pay_view.h"
#import "model_config.h"
#import "model_client.h"
#import "backdrop.h"
#import "disk_scan.h"
#import "disk_ai.h"
#import "disk_view.h"
#import "disk_popup.h"
#import <libproc.h>
#import <sys/proc_info.h>

// 老 bundle id 的配置域。换 id 之后老域里的值要搬过来（见 migrateLegacyDefaults）
static NSString *const kLegacyDomain = @"com.hujie.deskboard";

static void DeskLog(NSString *fmt, ...) NS_FORMAT_FUNCTION(1, 2);
static void DeskLog(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    static NSDateFormatter *df;
    if (!df) {
        df = [NSDateFormatter new];
        df.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    }
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n", [df stringFromDate:[NSDate date]], msg];
    NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/DeskBoard.log"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:path];
    if (h) {
        [h seekToEndOfFile];
        [h writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
        [h closeFile];
    } else {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
}

static NSString *K(NSString *name) { return [@"DeskBoard" stringByAppendingString:name]; }

static NSTextField *DeskPayTimeField(NSInteger tag, NSString *value, NSRect frame) {
    NSTextField *field = [[NSTextField alloc] initWithFrame:frame];
    field.tag = tag;
    field.stringValue = value;
    field.placeholderString = @"HH:mm";
    field.alignment = NSTextAlignmentCenter;
    field.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
    field.bezeled = YES;
    field.bezelStyle = NSTextFieldSquareBezel;
    field.editable = YES;
    field.selectable = YES;
    return field;
}

static NSButton *DeskPayStepButton(NSInteger fieldTag, BOOL plus, NSRect frame) {
    NSButton *button = [[NSButton alloc] initWithFrame:frame];
    button.tag = fieldTag + (plus ? 2 : 1);
    button.title = plus ? @"+" : @"−";
    button.font = [NSFont systemFontOfSize:15 weight:NSFontWeightMedium];
    button.bezelStyle = NSBezelStyleRegularSquare;
    button.target = nil;
    return button;
}

static void DeskPayAddScheduleRow(NSView *accessory, NSString *title, NSInteger tag,
                                  NSString *value, CGFloat y) {
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSMakeRect(0, y + 5, 150, 20)];
    label.stringValue = title;
    label.bezeled = NO;
    label.editable = NO;
    label.selectable = NO;
    label.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    label.textColor = [NSColor labelColor];
    [accessory addSubview:label];

    NSButton *minus = DeskPayStepButton(tag, NO, NSMakeRect(208, y, 28, 24));
    NSTextField *field = DeskPayTimeField(tag, value, NSMakeRect(240, y, 80, 24));
    NSButton *plus = DeskPayStepButton(tag, YES, NSMakeRect(324, y, 28, 24));
    [accessory addSubview:minus];
    [accessory addSubview:field];
    [accessory addSubview:plus];
}

// 菜单栏图标：代码画的芯片（封装 + 核心 + 四边引脚），template 图自动适配深浅色菜单栏。
// 旧加油机是早期油价组件的遗留，现在四块组件是系统监控 / 签到 / 金钱 / 磁盘，语义已经不符。
// 18x16 画布内墨迹 y=1.5..14.5（中心 8），x=2.5..15.5（中心 9）—— 两边都居中。
// 26.5 SDK 的 AppKit 没有 NSBezierPath 的圆弧分类，圆角一律用 bezierPathWithRoundedRect。
static void DeskDrawStatusGlyph(NSRect r, NSColor *color) {
    NSAffineTransform *transform = [NSAffineTransform transform];
    [transform translateXBy:r.origin.x yBy:r.origin.y];
    [transform concat];
    [color setStroke];
    [color setFill];

    // 芯片封装：9x9 圆角方框，中心 (9, 8)
    NSBezierPath *body = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4.5, 3.5, 9.0, 9.0)
                                                         xRadius:2.0 yRadius:2.0];
    body.lineWidth = 1.6;
    [body stroke];

    // 核心：封装正中一个实心圆点
    NSBezierPath *core = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(7.2, 6.2, 3.6, 3.6)];
    [core fill];

    // 四边引脚：上下左右各一根，从封装边缘伸出 2pt
    NSBezierPath *pins = [NSBezierPath bezierPath];
    [pins moveToPoint:NSMakePoint(9.0, 12.5)]; [pins lineToPoint:NSMakePoint(9.0, 14.5)];
    [pins moveToPoint:NSMakePoint(9.0, 3.5)];  [pins lineToPoint:NSMakePoint(9.0, 1.5)];
    [pins moveToPoint:NSMakePoint(4.5, 8.0)];  [pins lineToPoint:NSMakePoint(2.5, 8.0)];
    [pins moveToPoint:NSMakePoint(13.5, 8.0)]; [pins lineToPoint:NSMakePoint(15.5, 8.0)];
    pins.lineWidth = 1.6;
    [pins stroke];
}

static NSImage *DeskStatusGlyph(void) {
    NSImage *img = [NSImage imageWithSize:NSMakeSize(18, 16) flipped:NO drawingHandler:^BOOL(NSRect r) {
        DeskDrawStatusGlyph(r, NSColor.blackColor);
        return YES;
    }];
    img.template = YES;
    img.accessibilityDescription = @"DeskBoard 桌面小组件";
    return img;
}

@interface DeskBoardApp : NSObject <NSApplicationDelegate, NSWindowDelegate>
@end

// 露着的比例低于这个数才算被应用窗口盖住：只压到一个角的话组件大体还能用，
// 盖住判定误报会让组件白白停止重画，反而影响观感。
static const CGFloat kDeskCoveredShare = 0.25;


@implementation DeskBoardApp {
    NSStatusItem *_statusItem;
    NSMenu *_styleMenu;
    NSMenuItem *_lockItem;       // 「全局 › 锁定位置」：四块一起锁，对勾跟着 _layoutLocked 走
    NSMenuItem *_hideAllItem;    // 「全局 › 全部隐藏」：四块都已隐藏时置灰
    NSMenuItem *_showAllItem;    // 「全局 › 全部显示」：四块都已显示时置灰
    DeskSysMonitor *_sys;
    NSInteger _style;           // DeskStyle

    BOOL _layoutLocked;         // 全局锁定：四块组件都不能拖，锁定那一刻的摆位即默认位置
    BOOL _applying;             // 我们自己 setFrame 时别再回读位置，免得和拖拽互相触发
    int _lockFD;

    NSTimer *_raiseTimer;         // 桌面层组件定时顶回本层最前
    NSTimer *_widgetTick;        // 动画驱动，只在真有事做的时候挂着
    NSTimer *_widgetWatchdog;    // 空闲停表后的低频看门狗，负责把表叫回来
    NSDate *_lastWidgetTick;
    DeskStats *_lastStats;        // 最近一次系统指标，活动监视器的榜头读数从这里拿，不再多采一遍

    // 活动监视器：第三块组件，四榜并列（CPU / 内存 / 能耗 / 网络），只列当前用户的进程
    NSMutableArray<NSWindow *> *_monitorWindows;
    DeskPlaceStore *_monitorPlaces;
    DeskProcsMonitor *_procs;
    DeskHistory *_hist;             // 12h 查询 / 24h 保留的历史桶（系统没有这个口径）
    DeskNetUsage *_netUsage;        // 30 日滚动网络流量账本，只存系统物理网卡总量
    NSTimeInterval _histLastAt;     // 上一拍的真实时刻，dt 由它算
    BOOL _monitorHidden;
    BOOL _monitorCompact;           // 简略模式：272×142，每榜只留第 1 名
    BOOL _monitorVertical;          // 竖排模式：四榜 1×4，每榜 2 名
    BOOL _monitorShowGPU;           // 竖排时是否插 GPU 榜（默认开）
    BOOL _monitorShowTotals;        // 卡面内置总量临界条开关，默认开
    DeskTotalConfig _monitorTotals; // 临界阈值 + 参考分母（菜单可调、存档）
    NSMenuItem *_monitorTotalsItem;
    NSMenu *_monitorRefPowerMenu;
    NSMenu *_monitorRefBandwidthMenu;
    NSMenu *_monitorCornerMenu;
    NSString *_screenSig;         // 上一次见过的屏幕配置指纹（屏数 + 每屏 displayID/点尺寸/原点）
    NSMenuItem *_monitorItem;
    NSMenuItem *_monitorCompactItem;
    NSMenuItem *_monitorVerticalItem;
    NSMenuItem *_monitorGPUItem;
    DeskQuadOffsets _monitorQuad;   // 活动监视器自己的四角位移，三块组件各调各的
    BOOL _monitorEditing;
    NSMenuItem *_monitorEditItem;
    NSWindow *_monitorHoverWindow;   // 悬停详情浮层：象限放不下全名，只能挪到组件外
    NSTimer *_monitorSampleTimer;   // 10 秒一拍采进程，和动画表分开：没在动也不该停采
    // 告警解读：报警时自动弹出的通知 + 诊断面板。模型的话只是给结论，
    // 拿不到模型时界面上照样有本地判断 —— 宁可给本地判断，也不给空白。
    DeskAlertTracker *_alertTracker;      // 跨拍边沿检测 + 冷却
    DeskMonitorAI *_monitorAI;            // 模型解读（没配 Key 时直接失败，落回本地）
    NSWindow *_insightPanelWindow;        // 诊断面板（点告警徽章才出来）
    id _insightMouseMonitor;        // 点面板外面 → 收起来
    id _insightGlobalMouseMonitor;  // 点别的 App 里 → 也收起来
    id _insightKeyMonitor;          // Esc → 收起来
    DeskInsightPanelView *_insightPanelView;
    NSMutableDictionary<NSNumber *, DeskAlertAIVerdict *> *_insightVerdicts;  // 每个指标最近一次的模型结论
    NSMutableDictionary<NSNumber *, NSNumber *> *_insightVerdictAt;             // 结论是什么时候拿到的
    BOOL _insightEnabled;                 // AI 解读总开关（默认开）
    NSTimeInterval _insightCooldown;      // 同指标冷却秒数（默认 600）
    NSMenuItem *_insightToggleItem;
    NSMenuItem *_insightExplainItem;
    NSMenu *_insightCooldownMenu;
    // 负载过高演示：10 秒假数据覆盖，走真实卡面 + 真实弹层，但不发模型请求。
    // 默认关闭；只在点菜单那 10 秒内生效，结束立刻恢复真实采样。
    BOOL _demoActive;
    NSUInteger _demoGeneration;                 // 每次演示递增，防上一场的定时器关掉新面板
    DeskStats *_demoStats;                      // 假系统读数（CPU 96%）
    NSArray<DeskProc *> *_demoRows;             // 假进程榜
    double _demoEnergySum;
    DeskAlertSnapshot *_demoSnapshot;           // 只关「这一场」的面板，不误关用户后来打开的
    NSInteger _monitorCount;
    NSArray<DeskProc *> *_lastRows;    // 上一拍的进程榜（菜单「解读当前状态…」要用）
    NSTimeInterval _lastStatsAt;    // 上一次系统指标采样的真实时刻；文件轮询比它快，读数不能跟着抖

    // 签到：第三块组件。MiniMax 走独立 OAuth，凭据只存在自己的目录里，
    // 绝不读写 MiniMax Code 桌面客户端的 ~/.minimax。
    NSMutableArray<NSWindow *> *_creditsWindows;
    DeskPlaceStore *_creditsPlaces;
    DeskCreditsProvider *_credits;
    DeskTraeCredits *_trae;
    DeskQoderCredits *_qoder;
    DeskWorkbuddyCredits *_workbuddy;
    DeskLongCatCredits *_longcat;
    DeskLongCatLoginWindow *_longcatLogin;
    DeskCreditsCenterSnapshot *_creditsCenter;
    DeskCreditsRecordStore *_creditsRecords;
    BOOL _qoderClaimSeen;
    BOOL _creditsHidden;
    NSMenuItem *_creditsItem;
    NSMenuItem *_creditsCenterMenuItem;
    NSMenuItem *_creditsMiniMaxMenuItem;
    NSMenuItem *_creditsTraeMenuItem;
    NSMenuItem *_creditsTraeInfoItem;
    NSMenuItem *_creditsTraeCheckInItem;
    NSMenuItem *_creditsWorkBuddyMenuItem;
    NSMenuItem *_creditsQoderMenuItem;
    NSMenuItem *_creditsQoderInfoItem;
    NSMenuItem *_creditsQoderCheckInItem;
    NSMenuItem *_creditsQoderTokenItem;
    NSMenuItem *_creditsWorkBuddyInfoItem;
    NSMenuItem *_creditsWorkBuddyCheckInItem;
    NSMenuItem *_creditsWorkBuddyLoginItem;
    NSMenuItem *_creditsLongCatMenuItem;
    NSMenuItem *_creditsLongCatInfoItem;
    NSMenuItem *_creditsLongCatLoginItem;
    NSMenuItem *_creditsLongCatRefreshItem;
    NSMenuItem *_creditsMiniMaxInfoItem;
    NSMenuItem *_creditsStatusMenuItem;
    NSMenuItem *_creditsCheckInItem;
    NSMenuItem *_creditsAuthItem;
    NSTimer *_creditsTimer;
    NSInteger _lastCreditsHourlyHour;

    // 金钱计数器：第四块组件，272×164，1Hz 只读快照。月薪与工作日作息可经菜单设置。
    NSMutableArray<NSWindow *> *_payWindows;
    DeskPlaceStore *_payPlaces;
    BOOL _payHidden;
    double _paySalary;
    DeskPaySchedule _paySchedule;
    // 本月金额显隐：手动覆盖只在当日有效；dayKey 不符即回落到「工作日显示/非工作日隐藏」。
    // 纯内存态，不落 plist：跨日自动复位，重启也回到自动规则。
    BOOL _payAmountMaskOverride;
    NSInteger _payAmountMaskDay;
    NSMenuItem *_payItem;
    NSMenuItem *_paySalaryItem;
    NSMenuItem *_paySalaryStatusItem;
    NSMenuItem *_payScheduleItem;
    NSMenuItem *_payScheduleStatusItem;
    NSTimer *_payTimer;
    // 费率明细浮层：卡面只留会变的数，日薪/时薪/每秒与工时口径放这里
    NSWindow *_payHoverWindow;
    __weak NSWindow *_payHoverHost;
    // 节假日日历：启动同步当年 + 菜单手动同步；active = 缓存→内置→纯周末
    DeskHolidaySync *_holidaySync;
    NSInteger _holidayYear;
    NSMenuItem *_holidaySyncItem;
    NSMenuItem *_holidayStatusItem;

    // 磁盘空间：第五块组件，272×188。全盘扫描 + 模型分档 + 大白话解说。
    NSMutableArray<NSWindow *> *_diskWindows;
    DeskPlaceStore *_diskPlaces;
    BOOL _diskHidden;
    NSWindow *_diskPopupWindow;
    __weak NSWindow *_diskPopupHost;
    id _diskPopupMouseMonitor;
    id _diskPopupGlobalMouseMonitor;
    id _diskPopupKeyMonitor;
    DeskDiskViewModel *_diskModel;
    DeskDiskScanner *_diskScanner;
    DeskDiskAI *_diskAI;
    DeskDiskSnapshot *_diskLastSnapshot;    // 上一次扫描结果（做差用）
    NSString *_diskBaselineLabel;           // 基线说明（「跟 昨天 13:42 那次扫描 比」）
    NSTimer *_diskTimer;
    NSMenuItem *_diskItem;
    NSMenuItem *_diskScanItem;
    NSMenuItem *_diskStatusItem;

    // 模型配置：全局唯一配置层 + 菜单（不属于任何组件）
    DeskModelConfig *_modelConfig;
    NSMenuItem *_modelsMenuItem;
    NSMenuItem *_modelDefaultInfoItem;
    NSMenuItem *_modelProviderItems[2];
    NSMenuItem *_modelKeyStatusItems[2];
    NSMenuItem *_modelKeyItems[2];
    NSMenuItem *_modelTestItems[2];
    NSMenuItem *_modelClearItems[2];
    NSMenu *_modelModelMenus[2];
    NSMenu *_modelEndpointMenu;   // 仅 MiniMax 有国内/国际两个接入点
    NSMenu *_modelDefaultMenu;
    NSMenu *_modelThinkingMenus[2];   // 思考强度
    NSMenu *_modelOutputMenus[2];     // 最大输出
    NSArray<NSNumber *> *_modelThinkingLevels[2];   // 随模型变，换模型时重建菜单项
    NSArray<NSNumber *> *_modelOutputLevels[2];
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [self migrateLegacyDefaults];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    // 存档先读，再做迁移。顺序反了会出事：下面的迁移分支会调 saveConfig，
    // 那时若配置还没读进来，_monitorTotals 还是零初始化的结构体，
    // 写出去的就是 8 个阈值全 0 —— 解析器再照单全收，卡面永远判「很高」。
    _layoutLocked = [ud boolForKey:K(@"LayoutLocked")];
    _monitorHidden = [ud boolForKey:K(@"MonitorHidden")];
    _monitorCompact = [ud boolForKey:K(@"MonitorCompact")];
    _monitorVertical = [ud boolForKey:K(@"MonitorVertical")];
    _monitorShowGPU = [ud objectForKey:K(@"MonitorGPU")] ? [ud boolForKey:K(@"MonitorGPU")] : YES;
    _monitorShowTotals = [ud objectForKey:K(@"MonitorTotals")] ? [ud boolForKey:K(@"MonitorTotals")] : YES;
    _monitorTotals = DeskTotalConfigFromString([ud stringForKey:K(@"MonitorTotalConfig")]);
    // 存档里的阈值坏过（写成全 0 之类）的话，解析阶段已经退回默认值。
    // 这里把修好的值立刻写回去：否则文件里还留着坏值，下次启动又被读一次，
    // 而且用户从菜单上看不出「已经修好了」。
    {
        NSString *raw = [ud stringForKey:K(@"MonitorTotalConfig")];
        NSString *fixed = DeskTotalConfigString(_monitorTotals);
        if (raw.length > 0 && ![raw isEqualToString:fixed]) {
            [ud setObject:fixed forKey:K(@"MonitorTotalConfig")];
            DeskLog(@"活动监视器临界阈值存档已修正：%@ → %@", raw, fixed);
        }
    }
    _payHidden = [ud boolForKey:K(@"PayHidden")];
    _paySalary = [ud doubleForKey:K(@"PaySalary")];
    if (_paySalary <= 0) _paySalary = kDeskPayMonthlySalary;
    _paySchedule = DeskPayDefaultSchedule();
    NSString *savedPaySchedule = [ud stringForKey:K(@"PaySchedule")];
    if (savedPaySchedule.length > 0) {
        DeskPaySchedule parsedPaySchedule = DeskPayDefaultSchedule();
        if (!DeskPayScheduleFromString(savedPaySchedule, &parsedPaySchedule, NULL)) {
            DeskLog(@"金钱计数器作息存档无效，已回退默认：%@", savedPaySchedule);
            [ud setObject:DeskPayScheduleString(parsedPaySchedule) forKey:K(@"PaySchedule")];
        } else {
            _paySchedule = parsedPaySchedule;
        }
    }
    _monitorQuad = DeskQuadOffsetsFromString([ud stringForKey:K(@"MonitorQuad")]);
    // 外观统一成一份全局档（2026-11-19）：四块组件共用，不再各存各的。
    // 老存档的 Style / MonitorStyle / CreditsStyle / PayStyle 只读一次做迁移。
    _style = [self loadGlobalStyle];

    [self prepareDataDir];
    if (![self acquireSingleInstanceLock]) exit(0);   // 两个实例会各画一组组件，别靠运气
    _sys = [DeskSysMonitor new];
    [_sys sample];   // 先取一次基线，下一拍才有差值型指标
    // 活动监视器单独一份存档：四块组件各摆各的，共用会互相顶掉
    _monitorPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"MonitorPlaces")]
                                                   defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindMonitor)];
    _procs = [DeskProcsMonitor new];
    // 12 小时历史：自己攒。macOS 没有公开 API 能给"过去 12 小时"的任意指标
    // （getloadavg 只到 15 分钟，host_cpu_load_info 和网卡计数都是自开机累计）
    _hist = [[DeskHistory alloc] initWithPath:[[self dataDir]
                                              stringByAppendingPathComponent:@"History-12h.plist"]];
    [_hist load];
    _netUsage = [[DeskNetUsage alloc] initWithPath:[[self dataDir]
                                                    stringByAppendingPathComponent:@"Network-30d.plist"]];
    [_netUsage load];
    if (_monitorPlaces.count == 0) {
        // 默认右下
        DeskPlace mseed = DeskPlaceDefaultForKind(DeskPlaceKindMonitor);
        [_monitorPlaces setPlace:mseed forKey:[_monitorPlaces keyForScreen:[NSScreen mainScreen]]];
        [self saveConfig];
    }
    // 签到：第三块组件，位置单独一份，默认左上（另外两块占右上/右下）
    _creditsPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"CreditsPlaces")]
                                                   defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindCredits)];
    if (_creditsPlaces.count == 0) {
        DeskPlace cseed = DeskPlaceDefaultForKind(DeskPlaceKindCredits);
        [_creditsPlaces setPlace:cseed forKey:[_creditsPlaces keyForScreen:[NSScreen mainScreen]]];
        [self saveConfig];
    }
    _creditsHidden = [ud boolForKey:K(@"CreditsHidden")];
    // 金钱计数器：第四块组件，位置独立一份，默认左下。隐藏独立存档；外观走全局档。
    _diskPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"DiskPlaces")]
                                                  defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindDisk)];
    _diskHidden = [ud boolForKey:K(@"DiskHidden")];
    _payPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"PayPlaces")]
                                               defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindPay)];
    if (_payPlaces.count == 0) {
        DeskPlace pseed = DeskPlaceDefaultForKind(DeskPlaceKindPay);
        [_payPlaces setPlace:pseed forKey:[_payPlaces keyForScreen:[NSScreen mainScreen]]];
        [self saveConfig];
    }
    _creditsRecords = [[DeskCreditsRecordStore alloc] initWithPath:
        [[[self dataDir] stringByAppendingPathComponent:@"Credits"]
         stringByAppendingPathComponent:@"records.json"]];
    _creditsRecords.onLog = ^(NSString *m) { DeskLog(@"签到记录 %@", m); };
    [_creditsRecords load];
    _credits = [[DeskCreditsProvider alloc] initWithDirectory:
                [[self dataDir] stringByAppendingPathComponent:@"Credits"]];
    __weak typeof(self) weakCredits = self;
    _credits.onLog = ^(NSString *m) { DeskLog(@"签到 %@", m); };
    _credits.onChange = ^(DeskCreditsSnapshot *s) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakCredits applyCreditsSnapshot:s];
        });
    };
    [_credits load];

    // Trae：本机 storage.json 登录态。IDE 没运行时剩 <3 天自动续期并写回；
    // IDE 开着绝不碰（续期轮换 refreshToken 会踢 IDE），每次同步重读文件跟上 IDE 换的 token。
    _trae = [DeskTraeCredits new];
    _trae.onLog = ^(NSString *m) { DeskLog(@"签到 Trae %@", m); };
    _trae.onChange = ^(DeskTraeSnapshot *t) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakCredits applyTraeSnapshot:t];
        });
    };
    [_trae load];

    // Qoder：PT（pt-…）兑换 job token 后直连官方活动接口；国内版不需要设备风控头。
    // PT 只存在 DeskBoard 的 Credits 目录（0600），从不读写 Qoder 客户端凭据。
    _qoder = [[DeskQoderCredits alloc] initWithDirectory:
              [[self dataDir] stringByAppendingPathComponent:@"Credits"]];
    _qoder.onLog = ^(NSString *m) { DeskLog(@"签到 Qoder %@", m); };
    _qoder.onChange = ^(DeskQoderSnapshot *q) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakCredits applyQoderSnapshot:q];
        });
    };
    [_qoder load];
    _qoderClaimSeen = _qoder.snapshot.claimed;

    // WorkBuddy：官方浏览器授权拿 token；5.6.2+ 客户端本机登录态已加密，只读导入仅对明文有效。
    _workbuddy = [[DeskWorkbuddyCredits alloc] initWithDirectory:
                  [[self dataDir] stringByAppendingPathComponent:@"Credits"]];
    _workbuddy.onLog = ^(NSString *m) { DeskLog(@"签到 WorkBuddy %@", m); };
    _workbuddy.onChange = ^(DeskWorkbuddySnapshot *w) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakCredits applyWorkbuddySnapshot:w];
        });
    };
    [_workbuddy load];

    _longcat = [[DeskLongCatCredits alloc] initWithDirectory:
                [[self dataDir] stringByAppendingPathComponent:@"Credits"]
                keychainService:@"com.hujie.deskboard.longcat.session"];
    _longcat.onLog = ^(NSString *m) { DeskLog(@"签到 LongCat %@", m); };
    _longcat.onChange = ^(DeskLongCatSnapshot *l) {
        dispatch_async(dispatch_get_main_queue(), ^{
            [weakCredits applyLongCatSnapshot:l];
        });
    };

    // 模型配置：全局唯一配置层。Key 只存 Models/models.json（0600），不进 plist、不进日志。
    // 与签到中心的 MiniMax 设备码 OAuth 完全独立，互不复用。
    _modelConfig = [[DeskModelConfig alloc] initWithPath:
        [[[self dataDir] stringByAppendingPathComponent:@"Models"]
         stringByAppendingPathComponent:@"models.json"]];
    _modelConfig.onLog = ^(NSString *m) { DeskLog(@"模型配置 %@", m); };
    [_modelConfig load];

    // 告警解读：AI 只在报警那一拍被叫醒，平时一次请求都不发。
    // 开关默认开 —— 用户要的是「报警时有人告诉我怎么回事」，不是「再点一次菜单才有」。
    _alertTracker = [[DeskAlertTracker alloc] init];
    _insightVerdicts = [NSMutableDictionary dictionary];
    _insightVerdictAt = [NSMutableDictionary dictionary];
    _monitorAI = [[DeskMonitorAI alloc] initWithConfig:_modelConfig];
    _monitorAI.onLog = ^(NSString *m) { DeskLog(@"告警解读 %@", m); };
    _insightEnabled = [ud objectForKey:K(@"MonitorInsight")] ? [ud boolForKey:K(@"MonitorInsight")] : YES;
    _insightCooldown = [ud objectForKey:K(@"MonitorInsightCooldown")]
        ? [ud doubleForKey:K(@"MonitorInsightCooldown")] : 600.0;
    if (_insightCooldown < 60.0) _insightCooldown = 600.0;
    _alertTracker.cooldown = _insightCooldown;

    // 节假日日历：先用 缓存/内置 立即可算，再异步模型同步覆盖。失败沿用旧日历，不打扰。
    _holidaySync = [[DeskHolidaySync alloc] initWithCacheDir:
        [[self dataDir] stringByAppendingPathComponent:@"Holidays"]];
    _holidaySync.onLog = ^(NSString *m) { DeskLog(@"节假日 %@", m); };
    __weak typeof(self) weakHoliday = self;
    _holidaySync.onSyncDone = ^(DeskHolidayCalendar *active, NSError *err) {
        __strong typeof(weakHoliday) strongSelf = weakHoliday;
        if (!strongSelf) return;
        [strongSelf syncMenu];
        if (!strongSelf->_payHidden && strongSelf->_payWindows.count > 0) [strongSelf payTick:nil];
        if (strongSelf->_payHoverWindow.isVisible && strongSelf->_payHoverHost) {
            [strongSelf showPayHover:YES forWindow:strongSelf->_payHoverHost];
        }
    };
    _holidayYear = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
    [_holidaySync syncYear:_holidayYear route:_modelConfig.activeRoute];

    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                             trae:_trae.snapshot
                                                            qoder:_qoder.snapshot
                                                        workbuddy:_workbuddy.snapshot
                                                          longcat:_longcat.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    // 一次性布局迁移：老存档里两块的位置是旧的出厂锚点。只在版本号落后时覆盖一次，
    // 之后用户再拖由存档接管，不会再被掰回去。
    if ([ud integerForKey:K(@"LayoutDefaultsV")] < 2) {
        for (NSScreen *scr in [NSScreen screens]) {
            [_monitorPlaces setPlace:DeskPlaceDefaultForKind(DeskPlaceKindMonitor)
                              forKey:[_monitorPlaces keyForScreen:scr]];
        }
        [ud setInteger:2 forKey:K(@"LayoutDefaultsV")];
        [self saveConfig];
        DeskLog(@"布局默认值 v2：活动监视器右下");
    }
    [self buildStatusItem];
    [self rebuildMonitorWindows];
    [self rebuildCreditsWindows];
    [self rebuildPayWindows];
    [self prepareDisk];
    [self rebuildDiskWindows];
    [self startWidgetTicking];
    [self startMonitorSampling];
    [self startCreditsTicking];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(payClockChanged:)
                                                 name:NSSystemClockDidChangeNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(payClockChanged:)
                                                 name:NSCalendarDayChangedNotification
                                               object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(screenDidChange:)
                                                 name:NSApplicationDidChangeScreenParametersNotification
                                               object:nil];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                          selector:@selector(systemDidWake:)
                                                              name:NSWorkspaceDidWakeNotification
                                                            object:nil];
    _screenSig = [self currentScreenSignature];   // 建完窗再记指纹：之后每条"抖动"通知都能认出配置没变
    DeskLog(@"启动完成 外观档=%ld（四块统一）屏幕指纹=%@ 布局锁定=%d",
            (long)_style, _screenSig, _layoutLocked);
    DeskLog(@"签到组件：%@，%@", _creditsHidden ? @"已隐藏" : @"已显示",
            _credits.snapshot.authorized ? @"已授权" : @"未授权（菜单 › 签到中心 › MiniMax › 重新授权）");
    DeskLog(@"签到中心：%ld/5 已接入 · %ld 已办 / %ld 待办 / %ld 异常",
            (long)_creditsCenter.connectedCount, (long)_creditsCenter.doneCount,
            (long)_creditsCenter.pendingCount, (long)_creditsCenter.errorCount);
    DeskPaySnapshot pay = [self paySnapshotAt:[NSDate date]];
    DeskLog(@"金钱计数器：%@，%@ ¥%@ / 今日 ¥%@，下一边界 %.0fs",
            _payHidden ? @"已隐藏" : @"已显示", DeskPayPhaseText(pay),
            DeskPayMoneyText(pay.totalEarned), DeskPayMoneyText(pay.todayEarned),
            pay.secondsToNextPhase);
}

// 一次性迁移：老 bundle id（com.hujie.deskboard）域里的配置，搬到新 id 的域。
//
// 为什么要换 id：2026-10-21 实测，同一个 bundle id 在 LaunchServices 里攒了几百条
// 重复登记（macOS 每发现一份同 id 的新副本，就把旧的自动搬进 ~/.Trash 并留着登记），
// 系统就认不出「这个菜单栏项属于哪个 App」，于是整个不画 —— 而 isVisible 仍然返回 1，
// 只看日志会被骗过去。详见 README「菜单栏图标不显示」一节。
// 换 id 之后配置域会跟着变，所以这里把老域的值原样搬过来一次。
- (void)migrateLegacyDefaults {
    NSString *legacy = kLegacyDomain;
    NSString *current = [NSBundle mainBundle].bundleIdentifier;
    if (!current || [current isEqualToString:legacy]) return;
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:K(@"MonitorPlaces")]
        || [ud objectForKey:K(@"CreditsPlaces")]
        || [ud objectForKey:K(@"PayPlaces")]
        || [ud objectForKey:K(@"DiskPlaces")]) return;  // 迁过了
    CFPreferencesAppSynchronize((__bridge CFStringRef)legacy);
    NSArray<NSString *> *keys = @[K(@"MonitorPlaces"),
                                  K(@"Style"), K(@"MonitorQuad"),
                                  K(@"MonitorHidden"), K(@"MonitorStyle")];
    // NSUserDefaults 不加前缀，键名就是 plist 里的原样（K() 已经带了 App 名前缀）；
    // CFPreferences 那边要的也正是这个原样键名 —— 之前多拼了一次前缀，全成了 nil。
    CFPreferencesAppSynchronize((__bridge CFStringRef)legacy);
    int moved = 0;
    for (NSString *key in keys) {
        CFPropertyListRef v = CFPreferencesCopyAppValue((__bridge CFStringRef)key,
                                                        (__bridge CFStringRef)legacy);
        if (!v) continue;
        [ud setObject:(__bridge id)v forKey:key];
        CFRelease(v);
        moved++;
    }
    if (moved > 0) {
        [ud synchronize];
        DeskLog(@"配置迁移：%@ → %@（搬了 %d 项）", legacy, current, moved);
    }
}

- (NSString *)dataDir {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [base stringByAppendingPathComponent:@"DeskBoard"];
}

- (void)prepareDataDir {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dir = [self dataDir];
    [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
}

// 统一外观：全局只有 GlobalStyle 一份（2026-11-19 起四块组件共用）。
// 老存档里四块各存各的，只在第一次迁移时读它们：四块完全一致就用那个档；
// 混搭（历史上各改各的）沿用旧 Style 档；都没有就实底卡。
// 迁移结果立即写回，之后只认 GlobalStyle，未迁移前绝不覆盖用户选择。
- (NSInteger)loadGlobalStyle {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    if ([ud objectForKey:K(@"GlobalStyle")]) {
        NSInteger v = [ud integerForKey:K(@"GlobalStyle")];
        NSInteger clamped = MIN(MAX(v, 0), (NSInteger)DeskStyleMacGlass);
        if (clamped != v) {
            // 超出当前档数（历史终端档等）回落写回，之后不再反复夹取
            [ud setInteger:clamped forKey:K(@"GlobalStyle")];
            DeskLog(@"外观档 %ld 已回落为 %ld（超出范围）", (long)v, (long)clamped);
        }
        return clamped;
    }
    NSArray<NSString *> *keys = @[K(@"Style"), K(@"MonitorStyle"),
                                 K(@"CreditsStyle"), K(@"PayStyle")];
    NSMutableArray<NSNumber *> *vals = [NSMutableArray array];
    for (NSString *key in keys) {
        NSNumber *n = [ud objectForKey:key];
        if (n) [vals addObject:n];
    }
    NSInteger style = (NSInteger)DeskStylePlate;
    BOOL allSame = vals.count == keys.count;
    if (allSame) {
        for (NSNumber *n in vals) {
            if (n.integerValue != vals.firstObject.integerValue) { allSame = NO; break; }
        }
    }
    if (allSame) style = vals.firstObject.integerValue;
    else if ([ud objectForKey:K(@"Style")]) style = [ud integerForKey:K(@"Style")];
    style = MIN(MAX(style, 0), (NSInteger)DeskStyleMacGlass);
    [ud setInteger:style forKey:K(@"GlobalStyle")];
    DeskLog(@"外观统一：迁移老存档 %@ → 全局档 %ld（四块组件从此共用一份）",
            vals, (long)style);
    return style;
}

- (void)saveConfig {
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:_layoutLocked forKey:K(@"LayoutLocked")];
    [ud setInteger:_style forKey:K(@"GlobalStyle")];
    [ud setObject:[_monitorPlaces dictionary] forKey:K(@"MonitorPlaces")];
    [ud setBool:_monitorHidden forKey:K(@"MonitorHidden")];
    [ud setBool:_monitorCompact forKey:K(@"MonitorCompact")];
    [ud setBool:_monitorVertical forKey:K(@"MonitorVertical")];
    [ud setBool:_monitorShowGPU forKey:K(@"MonitorGPU")];
    [ud removeObjectForKey:K(@"MonitorVerticalRows")];   // 旧「每榜行数」档已撤销，竖排固定 2 名
    [ud setBool:_monitorShowTotals forKey:K(@"MonitorTotals")];
    // 写出去的阈值必须自洽（0<过高<很高≤100）。不合法就退回默认再写，
    // 别把坏值落进存档——存档一旦坏了，菜单的「恢复默认」未必够得着它。
    {
        DeskTotalConfig d = DeskTotalConfigDefault();
        DeskTotalConfig c = _monitorTotals;
        if (!(c.cpu.high > 0 && c.cpu.crit > c.cpu.high && c.cpu.crit <= 100)) c.cpu = d.cpu;
        if (!(c.mem.high > 0 && c.mem.crit > c.mem.high && c.mem.crit <= 100)) c.mem = d.mem;
        if (!(c.energy.high > 0 && c.energy.crit > c.energy.high && c.energy.crit <= 100)) c.energy = d.energy;
        if (!(c.net.high > 0 && c.net.crit > c.net.high && c.net.crit <= 100)) c.net = d.net;
        if (c.refPower <= 0) c.refPower = d.refPower;
        if (c.refBandwidth <= 0) c.refBandwidth = d.refBandwidth;
        _monitorTotals = c;
        [ud setObject:DeskTotalConfigString(c) forKey:K(@"MonitorTotalConfig")];
    }
    [ud setObject:DeskQuadOffsetsString(_monitorQuad) forKey:K(@"MonitorQuad")];
    [ud setObject:[_creditsPlaces dictionary] forKey:K(@"CreditsPlaces")];
    [ud setBool:_creditsHidden forKey:K(@"CreditsHidden")];
    [ud setObject:[_payPlaces dictionary] forKey:K(@"PayPlaces")];
    [ud setBool:_payHidden forKey:K(@"PayHidden")];
    [ud setDouble:_paySalary forKey:K(@"PaySalary")];
    [ud setObject:DeskPayScheduleString(_paySchedule) forKey:K(@"PaySchedule")];
    [ud setObject:[_diskPlaces dictionary] forKey:K(@"DiskPlaces")];
    [ud setBool:_diskHidden forKey:K(@"DiskHidden")];
}

- (BOOL)acquireSingleInstanceLock {
    NSString *path = [[self dataDir] stringByAppendingPathComponent:@".instance.lock"];
    _lockFD = open([path fileSystemRepresentation], O_CREAT | O_RDWR, 0644);
    if (_lockFD < 0) return YES;   // 锁文件都打不开就别把自己拦在门外
    struct flock fl;
    memset(&fl, 0, sizeof fl);
    fl.l_type = F_WRLCK;
    fl.l_whence = SEEK_SET;
    if (fcntl(_lockFD, F_SETLK, &fl) != 0) {
        DeskLog(@"已有实例持有锁，本次退出：%s", strerror(errno));
        return NO;
    }
    return YES;
}

- (DeskStats *)sampleStats {
    _lastStatsAt = [NSDate date].timeIntervalSince1970;
    DeskStats *s = [_sys sample];
    _lastStats = s;
    if (_netUsage && s.netCounterValid) {
        [_netUsage noteSampleAt:_lastStatsAt recv:s.netRecvTotal send:s.netSendTotal
                     continuous:s.netCounterContinuous];
        [_netUsage flushIfNeeded];
    }
    return s;
}

// 同层竞争：访达的桌面图标窗和组件同在 kCGDesktopIconWindowLevel。刷新桌面、切 Space、
// 换壁纸都会让组件排到桌面窗前面，只能定时顶回去。
- (void)raiseSameLayerTimer:(NSTimer *)timer {
    (void)timer;
    [self raiseMonitorAboveSameLayer];
    [self raiseCreditsAboveSameLayer];
    [self raisePayAboveSameLayer];
    [self raiseDiskAboveSameLayer];
}

#pragma mark - 桌面层窗口遮挡判定

// 桌面自己那些常驻 UI 都不该把组件收走：Dock、输入法候选窗、Mission Control 之类。
// 它们层级不低，窗口框又常常是整屏——本机 Dock 报的是 layer=18、bounds 0,0 1512x945，
// 只按层级筛根本分不出来（我原来把 20 当 Dock 的层级，它其实可以更矮）。
// 于是点一次「显示桌面」：Code 窗口滑走 → 判定没盖住；Dock 冒出来 → 判定盖住，
// 两秒一轮闪不停。所以这里按进程身份筛：Dock 的 bundle id 是固定的，
// 系统 UI 则都是 NSApplicationActivationPolicyProhibited（没 Dock 图标、不能被激活的那种）。
static BOOL DeskIsDesktopChrome(pid_t pid) {
    static NSMutableDictionary<NSNumber *, NSNumber *> *cache;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cache = [NSMutableDictionary dictionary];
        NSRunningApplication *dock =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.dock"].firstObject;
        if (dock) cache[@(dock.processIdentifier)] = @YES;
    });
    NSNumber *hit = cache[@(pid)];
    if (hit) return hit.boolValue;
    NSRunningApplication *app = [NSRunningApplication runningApplicationWithProcessIdentifier:pid];
    BOOL chrome = app == nil || app.activationPolicy == NSApplicationActivationPolicyProhibited;
    cache[@(pid)] = @(chrome);
    return chrome;
}

// 这块矩形（WindowServer 坐标，左上原点）有没有被用户的应用窗口盖住。
// 层级那一步是便宜的粗筛：普通窗口 0、浮动窗 3、模态 8 都在 0~19 里，
// 而菜单栏 24/25、弹窗 101、屏保 1000+ 和某些后台程序乱报的极大层级一律不算——
// 它们要么不在屏幕上，要么是透明覆盖层，算进来只会让组件一直收不起来。
// 露着不足 kDeskCoveredShare 也不算：只压到一个角的话组件大体还能用。
// dominant（可空）回填压住最多的那个窗口是谁，判定为没盖住时是 nil。
// 盖住判定一旦飘起来，日志里有这句才查得到是哪个进程在捣鬼，
// 光看「盖住/没盖住」的汇总等于蒙着眼睛调试。
static BOOL DeskCoveredByAppWindow(NSRect r, NSString *__autoreleasing *dominant) {
    if (dominant) *dominant = nil;
    if (NSWidth(r) < 1 || NSHeight(r) < 1) return NO;
    NSString *me = [[NSProcessInfo processInfo] processName];
    CGFloat total = NSWidth(r) * NSHeight(r);
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly
                                                 | kCGWindowListExcludeDesktopElements, kCGNullWindowID);
    CGFloat hit = 0, top = 0;
    NSString *topWho = nil;
    for (CFIndex i = 0; i < CFArrayGetCount(list) && hit < total * kDeskCoveredShare; i++) {
        NSDictionary *d = (__bridge NSDictionary *)CFArrayGetValueAtIndex(list, i);
        if ([d[@"kCGWindowOwnerName"] isEqualToString:me]) continue;
        long layer = (long)[d[@"kCGWindowLayer"] integerValue];
        if (layer < 0 || layer >= 20) continue;
        if ([d[@"kCGWindowAlpha"] doubleValue] < 0.02) continue;   // 全透明覆盖层：看得见空气
        if (DeskIsDesktopChrome((pid_t)[d[@"kCGWindowOwnerPID"] integerValue])) continue;
        NSDictionary *b = d[@"kCGWindowBounds"];
        if (![b isKindOfClass:[NSDictionary class]]) continue;
        NSRect w = NSMakeRect([b[@"X"] doubleValue], [b[@"Y"] doubleValue],
                              [b[@"Width"] doubleValue], [b[@"Height"] doubleValue]);
        CGFloat area = NSWidth(NSIntersectionRect(w, r)) * NSHeight(NSIntersectionRect(w, r));
        hit += area;
        if (area > top) {
            top = area;
            topWho = [NSString stringWithFormat:@"%@ layer=%ld 压住 %.0f%%",
                      d[@"kCGWindowOwnerName"], layer, area / total * 100.0];
        }
    }
    CFRelease(list);
    if (dominant) *dominant = hit >= total * kDeskCoveredShare ? topWho : nil;
    return hit >= total * kDeskCoveredShare;
}

// 桌面层组件的窗口矩形（WindowServer 左上原点）是否被用户的应用窗口完全盖住。
// 盖住时它的重画和缓动谁都看不见，5 秒一拍还照画就是把电烧在空气里。
// 判定口径：层级 0~19、非全透明、排除 Finder/Dock。
static BOOL WidgetWindowCovered(NSWindow *w) {
    if (!w || !w.isVisible) return YES;
    CGFloat mainH = [NSScreen mainScreen].frame.size.height;
    NSRect f = w.frame;
    return DeskCoveredByAppWindow(NSMakeRect(f.origin.x, mainH - NSMaxY(f),
                                              NSWidth(f), NSHeight(f)), NULL);
}

#pragma mark - 组件 3：活动监视器

// 只贴桌面图标层，和另两块组件同一条硬约束：任何应用窗口都在它之上
// 三块组件都拍一条同样格式的环境快照。源码看起来一样不等于运行时一样：层级、能不能成
// key、吃不吃鼠标这些都可能被 AppKit 悄悄改。在用户真拖一次之前，这三行就是唯一的对照实验。
- (void)logWindowSnapshot:(NSWindow *)w tag:(NSString *)tag {
    if (!w) return;
    NSRect f = w.frame;
    DeskLog(@"环境快照 %@：层=%ld 可成key=%d 点击穿透=%d 收移动=%d 可拖背景=%d 窗影=%d 框=(%.0f,%.0f,%.0fx%.0f) 屏数=%ld",
            tag, (long)w.level, w.canBecomeKeyWindow, w.ignoresMouseEvents,
            w.acceptsMouseMovedEvents, w.movableByWindowBackground, w.hasShadow,
            f.origin.x, f.origin.y, f.size.width, f.size.height, (long)[NSScreen screens].count);
}

- (BOOL)monitorGPUShown { return _monitorShowGPU && _monitorVertical && !_monitorCompact; }

- (NSSize)monitorCardSize {
    return [DeskMonitorView cardSizeCompact:_monitorCompact vertical:_monitorVertical
                                        gpu:[self monitorGPUShown]];
}

- (NSSize)monitorWindowSize {
    return [DeskMonitorView windowSizeWarped:[self monitorQuadActive] compact:_monitorCompact
                                   vertical:_monitorVertical gpu:[self monitorGPUShown]];
}

- (NSRect)monitorFrameForScreen:(NSScreen *)screen {
    NSRect vf = screen.visibleFrame;
    DeskPlace p = [_monitorPlaces effectivePlaceForScreen:screen];
    NSSize card = [self monitorCardSize];
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                 : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
    // 存档里的 dx/dy 描述的是**看得见的卡片**，窗口在变形时外扩一圈余量，
    // 所以先按卡片算，再按 pad 把窗口矩形撑回去
    NSSize win = [self monitorWindowSize];
    CGFloat padX = (win.width - card.width) / 2.0, padY = (win.height - card.height) / 2.0;
    NSRect r = NSMakeRect(round(x - padX), round(y - padY), win.width, win.height);
    if (!NSIntersectsRect(r, vf)) {
        p = _monitorPlaces.fallbackPlace;
        DeskLog(@"活动监视器档 %@ 落出可视区，夹回默认锚点（右下）", [_monitorPlaces keyForScreen:screen]);
        [_monitorPlaces setPlace:p forKey:[_monitorPlaces keyForScreen:screen]];
        [self saveConfig];
        CGFloat fx = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx : vf.origin.x + p.dx;
        CGFloat fy = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
        r = NSMakeRect(round(fx - padX), round(fy - padY), win.width, win.height);
    }
    return r;
}

- (BOOL)monitorQuadActive { return !DeskQuadOffsetsIsZero(_monitorQuad) || _monitorEditing; }

- (NSWindow *)makeMonitorWindowForScreen:(NSScreen *)screen {
    NSRect vf = [self monitorFrameForScreen:screen];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:vf
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered defer:NO];
    [w setBackgroundColor:[NSColor clearColor]];
    w.opaque = NO;
    // 一直要窗影：无底浮字看着"字后面有一层柔边"其实来自 WindowServer 按 alpha 轮廓算的窗影，
    // 不是绘制代码画的阴影。上一版我把它关掉，结果量出来监视器字边缘压暗 1.0%，
    // 所以这里保留窗影。
    w.hasShadow = YES;
    w.level = kCGDesktopIconWindowLevel;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                         | NSWindowCollectionBehaviorStationary
                         | NSWindowCollectionBehaviorIgnoresCycle;
    w.movableByWindowBackground = NO;   // 拖动由 DeskMonitorView 自己实现，见 onUserMove
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.excludedFromWindowsMenu = YES;
    w.acceptsMouseMovedEvents = YES;    // 不开这个，悬停高亮是死的
    w.title = @"DeskBoard 活动监视器";
    DeskMonitorView *v = [[DeskMonitorView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(vf), NSHeight(vf))];
    v.compact = _monitorCompact;
    v.vertical = _monitorVertical;
    v.showGPU = _monitorShowGPU;
    if (_lastStats) [v updateSystemStats:_lastStats];
    v.netUsage = _netUsage ? [_netUsage snapshotAt:[NSDate date].timeIntervalSince1970]
                           : (DeskNetUsageSnapshot){0};
    v.style = (DeskStyle)_style;
    v.showTotals = _monitorShowTotals;
    v.totalConfig = _monitorTotals;
    v.quadOffsets = _monitorQuad;
    v.editing = _monitorEditing;
    v.locked = _layoutLocked;
    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakW = w;
    v.onUserMove = ^{ [weakSelf saveMonitorPlaceInWindow:weakW]; };
    // 卡片早有这一句，活动监视器漏了：拖角时窗口要按新的四角包围盒重新撑位，
    // 不接就等于"角拖出去了、画布没跟着长"，四角会被窗口裁掉。
    v.onGeometryChange = ^{ [weakSelf applyMonitorFrames]; };
    // 告警呼吸要一直有帧：视图在"有卡进了黄区"的那一刻会叫这个钩子，
    // 平时不叫 —— 桌面没有告警时和现在一样安静，不会空转 60fps。
    v.onNeedFrames = ^{ [weakSelf resumeWidgetTicking]; };
    // 视图不碰 DeskHistory（保持"只画不采"），只拿一个取数口；而且只在换拍时问一次
    v.historyForPid = ^double(pid_t pid, DeskHistMetric m, double *covered) {
        // 直接捕获 _hist：它不反向引用 self，所以不会成环；用 weakSelf 反而要为此开个属性
        if (!_hist) return 0;
        return [_hist averageForPid:pid metric:m now:[NSDate date].timeIntervalSince1970
                         window:kDeskHistoryWindow covered:covered];
    };
    v.historyTotalForPid = ^double(pid_t pid, double *covered) {
        if (!_hist) { if (covered) *covered = 0; return 0; }
        return [_hist totalForPid:pid metric:DeskHistNetwork
                              now:[NSDate date].timeIntervalSince1970
                           window:kDeskHistoryWindow covered:covered];
    };
    v.onLog = ^(NSString *message) { DeskLog(@"活动监视器 %@", message); };
    // 条子改成直接落位后，活动监视器不再需要逐帧动画表；卡片仍用 onNeedFrames
    v.onHover = ^(pid_t pid, NSRect row, NSInteger metric, double avg, double covered) {
        [weakSelf showMonitorHover:pid rowInWindow:row metric:metric
                            histAvg:avg histCovered:covered forWindow:weakW];
    };
    // 点告警徽章 = 想看这指标的解读 → 弹层（报警本身不弹）。
    // 演示期间走演示快照，其余走真实解读 —— 分发逻辑收在 App 里，视图不认识 demo。
    v.onAlertTap = ^(NSInteger metric) {
        [weakSelf handleAlertTapMetric:metric];
    };
    w.contentView = v;
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(monitorOcclusionChanged:)
                                                 name:NSWindowDidChangeOcclusionStateNotification
                                               object:w];
    [self logWindowSnapshot:w tag:@"监视器"];
    return w;
}

// 浮层放在被悬停那一行的右侧；右边放不下就放左边。层级和组件同层，
// 所以它永远盖不住用户的应用窗口，只是比卡片先画而已
- (void)showMonitorHover:(pid_t)pid rowInWindow:(NSRect)row metric:(NSInteger)metric
                    histAvg:(double)histAvg histCovered:(double)histCovered forWindow:(NSWindow *)host {
    if (pid <= 0 || !host) { [_monitorHoverWindow orderOut:nil]; return; }
    DeskProc *p = [_procs procWithPid:pid];
    if (!p) { [_monitorHoverWindow orderOut:nil]; return; }
    // 214 太窄：底部那行「12h 平均基于已记录的 0.7 小时 · 双击看原生活动监视器」
    // 会被裁掉尾巴（实测截图里就是断在「原生活动监」）。加宽到 240 让它整句放下。
    NSSize size = kDeskMonitorHoverSize;
    if (!_monitorHoverWindow) {
        _monitorHoverWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                                         styleMask:NSWindowStyleMaskBorderless
                                                           backing:NSBackingStoreBuffered defer:NO];
        [_monitorHoverWindow setBackgroundColor:[NSColor clearColor]];
        _monitorHoverWindow.opaque = NO;
        _monitorHoverWindow.hasShadow = YES;
        _monitorHoverWindow.level = kCGDesktopIconWindowLevel;
        _monitorHoverWindow.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                               | NSWindowCollectionBehaviorStationary
                                               | NSWindowCollectionBehaviorIgnoresCycle;
        _monitorHoverWindow.ignoresMouseEvents = YES;   // 浮层不吃鼠标，不然会把悬停行本身顶掉
        _monitorHoverWindow.animationBehavior = NSWindowAnimationBehaviorNone;
        _monitorHoverWindow.excludedFromWindowsMenu = YES;
    }
    DeskMonitorHoverView *hv = [[DeskMonitorHoverView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    hv.procName = p.name;
    hv.pid = p.pid;
    hv.uid = [self uidOfPid:p.pid];
    hv.startedAt = p.startedAt;
    hv.cpu = p.cpu; hv.mem = p.mem; hv.energy = p.energy; hv.gpu = p.gpu; hv.sockets = p.sockets;
    hv.gpuMemInUse = _lastStats.gpuMemInUse; hv.gpuMemAlloc = _lastStats.gpuMemAlloc;
    hv.netInRate = p.netInRate; hv.netOutRate = p.netOutRate;
    // 介绍与出处只在换行时查一次（proc_pidpath 是一次系统调用），不跟 10 秒采样走
    NSString *exePath = DeskProcExecutablePath(p.pid);
    hv.intro = DeskProcIntroText(p.name, exePath);
    hv.origin = DeskProcOriginText(exePath);
    hv.histMetric = metric; hv.histAvg = histAvg; hv.histCovered = histCovered;
    hv.histTotal = -1;
    if (metric == DeskMonitorMetricNetwork && _hist) {
        double cov = 0;
        double total = [_hist totalForPid:pid metric:DeskHistNetwork
                                      now:[NSDate date].timeIntervalSince1970
                                   window:kDeskHistoryWindow covered:&cov];
        if (cov > 0 && total > 0) hv.histTotal = total;
    }
    // 能耗那行报的是占比，分母必须跟组件那一拍算的一样，浮层自己再求一次和就是第二套真相
    NSView *cv = host.contentView;
    hv.energyTotal = [cv isKindOfClass:[DeskMonitorView class]] ? ((DeskMonitorView *)cv).energyShareTotal : 0;
    _monitorHoverWindow.contentView = hv;

    // 浮层跟着鼠标走、放在鼠标左边、夹在可视区里（摆位规则见 monitor_view.h 的 DeskHoverBubbleRect）
    NSPoint m = [NSEvent mouseLocation];
    NSScreen *sc = host.screen ?: [NSScreen mainScreen];
    NSRect bubble = DeskHoverBubbleRect(m, size, sc.visibleFrame);
    [_monitorHoverWindow setFrame:bubble display:YES animate:NO];
    [_monitorHoverWindow orderFrontRegardless];
}

- (NSInteger)uidOfPid:(pid_t)pid {
    struct proc_bsdinfo bi;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof(bi)) == sizeof(bi)) return bi.pbi_uid;
    return -1;
}

- (void)rebuildMonitorWindows {
    [_monitorHoverWindow orderOut:nil];
    for (NSWindow *w in _monitorWindows) [w orderOut:nil];
    _monitorWindows = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        NSWindow *w = [self makeMonitorWindowForScreen:screen];
        [_monitorWindows addObject:w];
    }
    [self applyMonitorShadow];
    [self applyMonitorVisibility];
    DeskLog(@"活动监视器建窗 %lu 个（读到 %ld 个进程），层级=%d（桌面图标层）",
            (unsigned long)_monitorWindows.count, (long)_monitorCount, kCGDesktopIconWindowLevel);
}

- (void)applyMonitorVisibility {
    for (NSWindow *w in _monitorWindows) {
        if (_monitorHidden) [w orderOut:nil];
        else [w orderFrontRegardless];
    }
}

// 同层竞争：访达的桌面窗和监视器同在 kCGDesktopIconWindowLevel。桌面刷新、切 Space、换壁纸都会
// 让 WindowServer 把它排到组件前面，此后每一次点击都归访达 —— 组件看着好好的，按住却一动不动。
// 卡片早有「定时顶回本层最前」这一手，监视器过去只在建窗/显示时顶一次，
// 这就是几块组件里"只有这一块拖不动"的差别所在。
- (void)raiseMonitorAboveSameLayer {
    if (_monitorHidden || _monitorWindows.count == 0) return;
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]] && [(DeskMonitorView *)v isDragging]) return;
    }   // 正按住拖着的时候顶一层，等于从用户手里把窗口抢走
    for (NSWindow *w in _monitorWindows) [w orderFrontRegardless];
    // 悬停气泡和组件同层：顶完组件要再把气泡顶回来，否则气泡会被组件盖住
    if (_monitorHoverWindow.isVisible) [_monitorHoverWindow orderFrontRegardless];
}

- (void)setMonitorHidden:(BOOL)hidden {
    if (_monitorHidden == hidden) return;
    _monitorHidden = hidden;
    [self applyMonitorVisibility];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"活动监视器 %@ 已存档", hidden ? @"隐藏" : @"显示");
}

- (void)toggleMonitorHidden:(id)sender { [self setMonitorHidden:!_monitorHidden]; }

- (void)openActivityMonitor:(id)sender {
    (void)sender;
    NSURL *am = [NSURL fileURLWithPath:@"/System/Applications/Utilities/Activity Monitor.app"];
    [[NSWorkspace sharedWorkspace] openURL:am];
    DeskLog(@"活动监视器 已请求打开原生活动监视器");
}

// 换外观时窗影也要跟着换：无底那档留着窗影，字后面就全是软影子
- (void)applyMonitorShadow {
    // 变形态一律没窗影：那时外框是矩形，窗影会出卖"其实是个斜的四边形"。
    // 无边玻璃也不要窗影：窗口 alpha 轮廓会被 WindowServer 压成一圈深边。
    // 终端档有方形玻璃底和发丝描边，和实底卡一样留影。
    BOOL shadow = ![self monitorQuadActive]
               && ((DeskStyle)_style != DeskStyleBare)
               && ((DeskStyle)_style != DeskStyleHUD);
    for (NSWindow *w in _monitorWindows) w.hasShadow = shadow;
    _monitorHoverWindow.hasShadow = shadow;
}

// 简略 / 竖排 / 竖排行数共用同一组窗口/视图，只是卡片尺寸和绘制密度不同。
// 切换时重建窗口：摆位档是"角 + 距边"，用新尺寸重算后当前角的 16pt 锚点不动。
- (void)toggleMonitorCompact:(id)sender {
    _monitorCompact = !_monitorCompact;
    if (_monitorCompact && _monitorEditing) {
        _monitorEditing = NO;
        DeskLog(@"活动监视器进入简略模式：先退出调角");
    }
    NSSize card = [self monitorCardSize];
    // 四角位移是点偏移；换成小卡片后不夹一下会把角留在画布外
    _monitorQuad = DeskQuadOffsetsClamp(_monitorQuad, card);
    [self saveConfig];
    [self rebuildMonitorWindows];
    [self syncMenu];
    DeskLog(@"活动监视器简略模式：%@（卡片 %.0fx%.0f）",
            _monitorCompact ? @"开" : @"关", card.width, card.height);
}

- (void)toggleMonitorVertical:(id)sender {
    _monitorVertical = !_monitorVertical;
    if (_monitorEditing) {
        _monitorEditing = NO;
        DeskLog(@"活动监视器切换竖排：先退出调角");
    }
    NSSize card = [self monitorCardSize];
    _monitorQuad = DeskQuadOffsetsClamp(_monitorQuad, card);
    [self saveConfig];
    [self rebuildMonitorWindows];
    [self syncMenu];
    DeskLog(@"活动监视器竖排模式：%@（每榜 %ld 名，卡片 %.0fx%.0f）",
            _monitorVertical ? @"开" : @"关",
            (long)(_monitorCompact ? 1 : 2), card.width, card.height);
}

- (void)toggleMonitorGPU:(id)sender {
    _monitorShowGPU = !_monitorShowGPU;
    if (_monitorEditing) {
        _monitorEditing = NO;
        DeskLog(@"活动监视器切换 GPU 卡：先退出调角");
    }
    NSSize card = [self monitorCardSize];
    _monitorQuad = DeskQuadOffsetsClamp(_monitorQuad, card);
    [self saveConfig];
    if (_monitorVertical && !_monitorCompact) [self rebuildMonitorWindows];
    [self syncMenu];
    DeskLog(@"活动监视器 GPU 卡：%@（卡片 %.0fx%.0f）",
            _monitorShowGPU ? @"开" : @"关", card.width, card.height);
}

- (void)applyMonitorTotalsToViews {
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]]) {
            DeskMonitorView *mv = (DeskMonitorView *)v;
            mv.showTotals = _monitorShowTotals;
            mv.totalConfig = _monitorTotals;
            [mv setNeedsDisplay:YES];
        }
    }
}
- (void)syncMonitorTotalsMenu {
    _monitorTotalsItem.state = _monitorShowTotals ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSMenuItem *it in _monitorRefPowerMenu.itemArray)
        it.state = fabs(it.tag - _monitorTotals.refPower) < 0.5 ? NSControlStateValueOn : NSControlStateValueOff;
    double mbps = _monitorTotals.refBandwidth / 1e6 * 8.0;
    for (NSMenuItem *it in _monitorRefBandwidthMenu.itemArray)
        it.state = fabs(it.tag - mbps) < 0.5 ? NSControlStateValueOn : NSControlStateValueOff;
}
- (void)toggleMonitorTotals:(id)sender {
    (void)sender;
    _monitorShowTotals = !_monitorShowTotals;
    [self applyMonitorTotalsToViews];
    [self syncMonitorTotalsMenu];
    [self saveConfig];
    DeskLog(@"活动监视器总量临界条：%@", _monitorShowTotals ? @"开" : @"关");
}
- (void)chooseMonitorRefPower:(id)sender {
    _monitorTotals.refPower = (double)[sender tag];
    [self applyMonitorTotalsToViews];
    [self syncMonitorTotalsMenu];
    [self saveConfig];
    DeskLog(@"活动监视器参考功率：%.0fW", _monitorTotals.refPower);
}
- (void)chooseMonitorRefBandwidth:(id)sender {
    _monitorTotals.refBandwidth = (double)[sender tag] / 8.0 * 1e6;
    [self applyMonitorTotalsToViews];
    [self syncMonitorTotalsMenu];
    [self saveConfig];
    DeskLog(@"活动监视器参考带宽：%ldMbps", (long)[sender tag]);
}
- (void)resetMonitorThresholds:(id)sender {
    (void)sender;
    DeskTotalConfig d = DeskTotalConfigDefault();
    _monitorTotals.cpu = d.cpu; _monitorTotals.mem = d.mem;
    _monitorTotals.energy = d.energy; _monitorTotals.net = d.net;
    [self applyMonitorTotalsToViews];
    [self saveConfig];
    DeskLog(@"活动监视器临界阈值已恢复默认");
}
- (void)editMonitorThresholds:(id)sender {
    (void)sender;
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = @"编辑临界阈值（占分母 %）";
    a.informativeText = @"格式：CPU过高,CPU很高,内存过高,内存很高,能耗过高,能耗很高,网络过高,网络很高\n例：70,90,75,90,60,85,60,85（需 0<过高<很高≤100）";
    [a addButtonWithTitle:@"保存"];
    [a addButtonWithTitle:@"取消"];
    NSTextField *f = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 340, 24)];
    DeskTotalConfig c = _monitorTotals;
    f.stringValue = [NSString stringWithFormat:@"%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f,%.0f",
                     c.cpu.high, c.cpu.crit, c.mem.high, c.mem.crit,
                     c.energy.high, c.energy.crit, c.net.high, c.net.crit];
    a.accessoryView = f;
    if ([a runModal] != NSAlertFirstButtonReturn) return;
    double v[8];
    if (sscanf(f.stringValue.UTF8String, "%lf,%lf,%lf,%lf,%lf,%lf,%lf,%lf",
               &v[0],&v[1],&v[2],&v[3],&v[4],&v[5],&v[6],&v[7]) != 8) {
        DeskLog(@"临界阈值格式不对，未改动"); return;
    }
    for (int i = 0; i < 4; i++) {
        double hi = v[i * 2], cr = v[i * 2 + 1];
        if (!(hi > 0 && cr > hi && cr <= 100)) {
            DeskLog(@"临界阈值越界（需 0<过高<很高≤100），未改动"); return;
        }
    }
    _monitorTotals.cpu.high = v[0]; _monitorTotals.cpu.crit = v[1];
    _monitorTotals.mem.high = v[2]; _monitorTotals.mem.crit = v[3];
    _monitorTotals.energy.high = v[4]; _monitorTotals.energy.crit = v[5];
    _monitorTotals.net.high = v[6]; _monitorTotals.net.crit = v[7];
    [self applyMonitorTotalsToViews];
    [self saveConfig];
    DeskLog(@"活动监视器临界阈值已更新");
}

- (void)applyMonitorQuad:(DeskQuadOffsets)q {
    _monitorQuad = q;
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]]) ((DeskMonitorView *)v).quadOffsets = q;
    }
    [self applyMonitorShadow];
    [self applyMonitorFrames];
    [self saveConfig];
    DeskLog(@"活动监视器角点已保存 %@", DeskQuadOffsetsString(q));
}

- (void)toggleMonitorEditing:(id)sender {
    (void)sender;
    _monitorEditing = !_monitorEditing;
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]]) ((DeskMonitorView *)v).editing = _monitorEditing;
    }
    [self applyMonitorShadow];
    [self applyMonitorFrames];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"活动监视器调角模式：%@", _monitorEditing ? @"开" : @"关");
}

- (void)resetMonitorQuad:(id)sender {
    (void)sender;
    [self applyMonitorQuad:DeskQuadOffsetsZero()];
    DeskLog(@"活动监视器角点已复位");
}

// 拖不动的时候（被别的窗口压住、或者鼠标事件到不了桌面层），用户得有一条不依赖
// "按住组件"就能挪它的出路。摆位本来就存在 _monitorPlaces 里，这里只是给它一个菜单口。
- (void)moveMonitorToCorner:(id)sender {
    if ([self refuseMoveWhenLocked:@"活动监视器摆到四角"]) return;
    NSInteger corner = [sender tag];
    for (NSScreen *screen in [NSScreen screens]) {
        DeskPlace p = [_monitorPlaces placeForScreen:screen];
        p.corner = corner;
        [_monitorPlaces setPlace:p forKey:[_monitorPlaces keyForScreen:screen]];
    }
    [self applyMonitorFrames];
    [self saveConfig];
    [self syncMenu];
    static const char *names[4] = { "左上", "右上", "左下", "右下" };
    DeskLog(@"活动监视器摆到 %@（档位 dx/dy 保持不变）", [NSString stringWithUTF8String:names[corner & 3]]);
}

// 拖不动时的第二条出路：不靠鼠标，用菜单把组件每次挪 20pt。
// 先搬窗口、再复用 saveMonitorPlaceInWindow: 落档 —— 存档是"角 + 距边距离"，
// 自己再算一遍 dx/dy 的符号就是给同一个换算留第二套真相（那 60pt 漂移就是这么来的）。
// 九宫格一键摆位：用户已选定"被压住时靠菜单摆位"，而原来只能 20pt 一格格挪，
// 从右上角挪到屏幕中间要二十多下。这里给九个落点，一次到位（不依赖按住拖，也不怕遮挡）。
// tag = 行*3 + 列，行 0=上 1=中 2=下，列 0=左 1=中 2=右。
- (void)placeMonitorAtCell:(id)sender {
    if ([self refuseMoveWhenLocked:@"活动监视器九宫格摆位"]) return;
    NSWindow *w = _monitorWindows.firstObject;
    if (!w) { DeskLog(@"九宫格摆位：没有可摆的监视器窗口"); return; }
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSInteger tag = [sender tag] & 15;
    NSInteger row = tag / 3, col = tag % 3;
    const CGFloat margin = 16.0;
    NSSize card = [self monitorCardSize];
    CGFloat x = (col == 0) ? NSMinX(vf) + margin
              : (col == 1) ? NSMidX(vf) - card.width / 2.0
                           : NSMaxX(vf) - card.width - margin;
    CGFloat y = (row == 0) ? NSMaxY(vf) - card.height - margin
              : (row == 1) ? NSMidY(vf) - card.height / 2.0
                           : NSMinY(vf) + margin;
    [w setFrameOrigin:NSMakePoint(x, y)];
    [self saveMonitorPlaceInWindow:w];   // 存档是"角 + 距边"，换算只留这一处
    [self applyMonitorFrames];           // 夹边后按存档重申，窗口和存档保持一致
    static const char *rows[3] = { "上", "中", "下" };
    static const char *cols[3] = { "左", "中", "右" };
    DeskLog(@"活动监视器摆到 %s%s（九宫格，不用按住拖）→ 窗口原点(%.0f,%.0f)",
            rows[row & 3], cols[col & 3], w.frame.origin.x, w.frame.origin.y);
}

- (void)nudgeMonitor:(id)sender {
    if ([self refuseMoveWhenLocked:@"活动监视器微调"]) return;
    CGFloat dx = 0, dy = 0;
    switch ([sender tag]) {
        case 0: dx = -20; break;   // 左
        case 1: dx =  20; break;   // 右
        case 2: dy =  20; break;   // 上（Cocoa 的 y 朝上）
        default: dy = -20; break;  // 下
    }
    for (NSWindow *w in _monitorWindows) {
        NSRect f = w.frame;
        [w setFrameOrigin:NSMakePoint(f.origin.x + dx, f.origin.y + dy)];
        [self saveMonitorPlaceInWindow:w];
    }
    // 必须再按存档重申一遍：saveMonitorPlaceInWindow: 会把 dx/dy 夹在 [16, 屏宽-卡宽-16] 里，
    // 一直往同一个方向推就会推到夹界外 —— 窗口实际位置已经越界、存档却记成 16，
    // 两者不一致，下次重启会凭空跳一段。重申之后"窗口 == 存档"恒成立，推到边就干净停住。
    [self applyMonitorFrames];
    [self syncMenu];
    DeskLog(@"活动监视器微调 (%+.0f,%+.0f)pt，不用按住拖也能挪", dx, dy);
}

// 一键自检：把「按住并拖 30pt」直接喂给真窗口的真视图，走的就是生产路径
// （mouseDown → mouseDragged → dragWindowToMouse → 夹边 → onUserMove 落档 → 重申）。
// 它不依赖真鼠标，也不受遮挡影响（点的是菜单栏），所以组件被别的窗口压住时照样能出结论：
// 位移没到手 = 代码链本身还有 bug；位移到手且重申后守住 = 剩下的只可能是真事件没送进来。
// 按点扫描：把"按住哪里起得了拖"量成事实。用户报的是"没法拖拉"，如果他按的正好是一块不起拖
// 的区域（榜头、行文字、右边缘、四角留白），那和事件投递、存档夹边都无关 —— 是命中区的问题，
// 只能扫出来。每点都走生产路径：mouseDown → 看起没起拖 → 搬 10pt → mouseUp → 看窗口动没动。
- (void)selfTestMonitorPressPoints:(id)sender {
    NSWindow *w = _monitorWindows.firstObject;
    NSView *cv = w.contentView;
    if (![cv isKindOfClass:[DeskMonitorView class]]) {
        DeskLog(@"自检：没有可测的活动监视器窗口");
        return;
    }
    DeskMonitorView *mv = (DeskMonitorView *)cv;
    NSRect f0 = w.frame, b = [mv bounds];
    DeskPlace before = [_monitorPlaces placeForScreen:(w.screen ?: [NSScreen mainScreen])];
    struct { const char *where; CGFloat fx, fy; } pts[] = {
        { "榜头左", 0.06f, 0.94f }, { "榜头中", 0.50f, 0.94f }, { "榜头右", 0.94f, 0.94f },
        { "CPU标题行", 0.20f, 0.80f }, { "内存标题行", 0.72f, 0.80f },
        { "第一行名字上", 0.18f, 0.68f }, { "第一行数值上", 0.44f, 0.68f },
        { "能耗行上", 0.18f, 0.34f }, { "网络行上", 0.72f, 0.34f },
        { "最左留白", 0.01f, 0.50f }, { "最右留白", 0.99f, 0.50f },
        { "左上角", 0.02f, 0.98f }, { "右下角", 0.98f, 0.02f }, { "底部中", 0.50f, 0.02f },
    };
    NSTimeInterval ts = [NSDate date].timeIntervalSince1970;
    void (^savedLog)(NSString *) = [mv.onLog copy];
    mv.onLog = ^(NSString *line) { (void)line; };   // 别把「按下」计数灌进真人信号里
    int dead = 0;
    for (size_t i = 0; i < sizeof(pts) / sizeof(pts[0]); i++) {
        NSPoint p = NSMakePoint(NSMinX(b) + NSWidth(b) * pts[i].fx,
                                NSMinY(b) + NSHeight(b) * pts[i].fy);
        NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p modifierFlags:0
                                           timestamp:ts windowNumber:w.windowNumber context:nil
                                         eventNumber:241 clickCount:1 pressure:1.0];
        NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:p modifierFlags:0
                                        timestamp:ts windowNumber:w.windowNumber context:nil
                                     eventNumber:243 clickCount:1 pressure:0.0];
        NSPoint c = NSEvent.mouseLocation;
        [mv mouseDown:down];
        BOOL started = [mv isDragging];
        [mv dragWindowToMouse:NSMakePoint(c.x + 10, c.y + 10)];
        [mv mouseUp:up];
        NSRect f1 = w.frame;
        BOOL moved = hypot(f1.origin.x - f0.origin.x, f1.origin.y - f0.origin.y) > 0.5;
        if (!started || !moved) dead++;
        DeskLog(@"自检 按点 %@（视图坐标 %.0f,%.0f）：起拖=%d 搬窗=%d",
                [NSString stringWithUTF8String:pts[i].where], p.x, p.y, started, moved);
        [w setFrameOrigin:f0.origin];
        [self applyMonitorFrames];
    }
    mv.onLog = savedLog;
    NSScreen *scr = w.screen ?: [NSScreen mainScreen];
    [_monitorPlaces setPlace:before forKey:[_monitorPlaces keyForScreen:scr]];
    [self saveConfig];
    [self applyMonitorFrames];
    DeskLog(@"自检 按点扫描：%zu 个点里 %d 个是死区", sizeof(pts) / sizeof(pts[0]), dead);
}

// 用户已选定「被压住时靠菜单摆位」，那这条替代路径本身就得可靠：微调每次 20pt，
// 连点几十次会跨过屏幕中线、让存档 corner 从右上翻成左上/左下，换边算式一错就会跳位。
// 这里按左 N 次 + 上 M 次走一遍，核对实际位移和期望位移对不对、重申后守不守得住。
- (void)selfTestMonitorNudgeWalk:(id)sender {
    NSWindow *w = _monitorWindows.firstObject;
    if (!w) { DeskLog(@"自检：没有可测的活动监视器窗口"); return; }
    NSRect f0 = w.frame;
    DeskPlace before = [_monitorPlaces placeForScreen:(w.screen ?: [NSScreen mainScreen])];
    NSInteger left = 12, up = 6;             // 期望：左 240pt、上 120pt
    for (NSInteger i = 0; i < left; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
        it.tag = 0;                          // nudgeMonitor: 的 0 = 左移 20pt
        [self nudgeMonitor:it];
    }
    for (NSInteger i = 0; i < up; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
        it.tag = 2;                          // 2 = 上移 20pt（Cocoa y 朝上）
        [self nudgeMonitor:it];
    }
    NSRect f1 = w.frame;
    [self applyMonitorFrames];               // 重申一次，看守不守得住
    NSRect f2 = w.frame;
    DeskLog(@"自检 微调走位：期望(%+ld,%+ld) 走成(%+.0f,%+.0f) 重申后(%+.0f,%+.0f) %@",
            (long)(-left * 20), (long)(up * 20),
            f1.origin.x - f0.origin.x, f1.origin.y - f0.origin.y,
            f2.origin.x - f0.origin.x, f2.origin.y - f0.origin.y,
            (fabs(f2.origin.x - f1.origin.x) < 0.5 && fabs(f2.origin.y - f1.origin.y) < 0.5)
                ? @"守住" : @"重申后跳位");
    NSScreen *scr = w.screen ?: [NSScreen mainScreen];
    [_monitorPlaces setPlace:before forKey:[_monitorPlaces keyForScreen:scr]];
    [self applyMonitorFrames];
    [self saveConfig];
}

// 九宫格自检：九个落点必须各自到位、且重申后不偏 —— 这是"被压住时唯一可用"的那条路径。
- (void)selfTestMonitorGrid:(id)sender {
    NSWindow *w = _monitorWindows.firstObject;
    if (!w) { DeskLog(@"自检：没有可测的活动监视器窗口"); return; }
    NSScreen *scr = w.screen ?: [NSScreen mainScreen];
    NSRect vf = scr.visibleFrame;
    DeskPlace before = [_monitorPlaces placeForScreen:scr];
    int bad = 0;
    for (int i = 0; i < 9; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
        it.tag = i;
        [self placeMonitorAtCell:it];
        NSRect f = w.frame;
        int row = i / 3, col = i % 3;
        NSSize card = [self monitorCardSize];
        CGFloat wantX = col == 0 ? NSMinX(vf) + 16
                      : col == 1 ? NSMidX(vf) - card.width / 2.0
                                 : NSMaxX(vf) - card.width - 16;
        CGFloat wantY = row == 0 ? NSMaxY(vf) - card.height - 16
                      : row == 1 ? NSMidY(vf) - card.height / 2.0
                                 : NSMinY(vf) + 16;
        BOOL ok = fabs(f.origin.x - wantX) < 0.6 && fabs(f.origin.y - wantY) < 0.6;
        if (!ok) bad++;
        DeskLog(@"自检 九宫格 %d：期望(%.0f,%.0f) 实测(%.0f,%.0f) %@",
                i, wantX, wantY, f.origin.x, f.origin.y, ok ? @"对上" : @"偏了");
    }
    [_monitorPlaces setPlace:before forKey:[_monitorPlaces keyForScreen:scr]];
    [self saveConfig];
    [self applyMonitorFrames];
    DeskLog(@"自检 九宫格：9 个落点 %d 个对不上（跑完已还原原档位）", bad);
}

- (void)selfTestMonitorDrag:(id)sender {
    NSWindow *w = _monitorWindows.firstObject;
    NSView *cv = w.contentView;
    if (![cv isKindOfClass:[DeskMonitorView class]]) {
        DeskLog(@"自检：没有可测的活动监视器窗口");
        return;
    }
    DeskMonitorView *mv = (DeskMonitorView *)cv;
    NSRect f0 = w.frame;
    // 先报本进程眼里的壁纸：门里那 5 条红是 CLI 进程量的（域/容器都可能不一样），
    // 组件到底有没有"真模糊底"必须在 App 自己进程里量，别拿 CLI 的结论代替。
    NSString *wp = [[DeskBackdrop shared] wallpaperPath];
    NSImage *bd = [[DeskBackdrop shared] imageForRect:f0 dark:YES];   // 未变形时窗口=卡片矩形
    DeskLog(@"自检 壁纸：路径=%@ 采样=%@", wp.lastPathComponent ?: @"(无)", bd ? @"有底图" : @"无底图");
    // 进来先抄一份档位：每一发拖动都会经 onUserMove 改写存档，跑完要按这份还原
    DeskPlace before = [_monitorPlaces placeForScreen:(w.screen ?: [NSScreen mainScreen])];
    NSTimeInterval ts = [NSDate date].timeIntervalSince1970;
    NSPoint mid = NSMakePoint(NSWidth(f0) / 2, NSHeight(f0) / 2);
    NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:mid modifierFlags:0
                                       timestamp:ts windowNumber:w.windowNumber context:nil
                                     eventNumber:201 clickCount:1 pressure:1.0];
    NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:mid modifierFlags:0
                                    timestamp:ts windowNumber:w.windowNumber context:nil
                                 eventNumber:203 clickCount:1 pressure:0.0];
    // 四个方向各试一次：存档的 dx/dy 原来夹在 [16, …]，组件正贴在边距下限，朝上/朝右的位移
    // 会被夹回下限，下一次重申就把窗口拉回原位 —— 用户看到的就是"按住拖了又自己弹回来"。
    // 再加三发跨中线的：corner 一翻，dx/dy 就从"距左/距下"换成"距右/距上"，
    // 换边算式是历史事故区（那次 60pt 漂移就是这么来的），所以必须单独量。
    static const CGFloat off[][2] = { { 30, 30 }, { -30, -30 }, { 8, 8 }, { 0, -60 },
                                      { -400, 0 }, { 0, -400 }, { -400, -400 } };
    static const char *name[] = { "右上(超边距)", "左下(边距内)", "右上(边距内)", "正下 60",
                                  "跨横中线 左400", "跨纵中线 下400", "跨两线 左下400" };
    // 自检灌的是真 mouseDown/mouseUp，视图自己会打「按下」「松手」——那正是
    // tools/diagnose_drag.py 数的那几条，一次自检就把真人信号冲掉（实测按下从 0 变 37）。
    // 所以合成事件期间把这块视图的日志静音，自检的结论由下面自己的 DeskLog 出。
    void (^savedLog)(NSString *) = [mv.onLog copy];
    mv.onLog = ^(NSString *line) { (void)line; };   // 属性是 nonnull，不能直接塞 nil
    for (size_t i = 0; i < sizeof(off) / sizeof(off[0]); i++) {
        NSPoint c = NSEvent.mouseLocation;
        [mv mouseDown:down];
        // 光标没动的一次真 mouseDragged：窗口必须一步都不漂。
        // 自检此前只直接调 dragWindowToMouse:，等于绕开了用户实际走的那个处理器
        // （日志里 44 条自检按下全是「拖了 0 帧」就是证据）。
        NSEvent *drag0 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged
                                            location:NSMakePoint(NSWidth(f0) / 2, NSHeight(f0) / 2)
                                        modifierFlags:0 timestamp:ts windowNumber:w.windowNumber
                                             context:nil eventNumber:202 clickCount:1 pressure:1.0];
        [mv mouseDragged:drag0];
        NSRect fz = w.frame;
        BOOL noDrift = hypot(fz.origin.x - f0.origin.x, fz.origin.y - f0.origin.y) < 0.5;
        [mv dragWindowToMouse:NSMakePoint(c.x + off[i][0], c.y + off[i][1])];
        [mv mouseUp:up];
        NSRect f1 = w.frame;
        [self applyMonitorFrames];       // 落档守不守得住：按存档重申一次再看
        NSRect f2 = w.frame;
        // 三种结果必须分开说，不然工具会自己骗自己：
        //   守住   = 重申后停在松手处（用户要的就是这个）
        //   夹边界 = 松手处超出可视区，被合法夹到边界上并停住（不是 bug）
        //   弹回原位 = 重申后回到按下前的位置 —— 这才是"拖不动"
        CGFloat backToStart = hypot(f2.origin.x - f0.origin.x, f2.origin.y - f0.origin.y);
        CGFloat held = hypot(f2.origin.x - f1.origin.x, f2.origin.y - f1.origin.y);
        const char *verdict = held < 0.5 ? "守住" : (backToStart < 0.5 ? "弹回原位(bug)" : "夹到可视边界");
        DeskLog(@"自检 %@：拖后位移(%+.0f,%+.0f) 重申后(%+.0f,%+.0f) 零漂=%d %s",
                [NSString stringWithUTF8String:name[i]],
                f1.origin.x - f0.origin.x, f1.origin.y - f0.origin.y,
                f2.origin.x - f0.origin.x, f2.origin.y - f0.origin.y,
                noDrift, verdict);
        // 复原必须连存档一起还原：只 setFrameOrigin 的话，紧跟的 applyMonitorFrames 会按
        // 上一发写脏的存档把窗口搬回去，于是这一发的"按下前基准"根本不是 f0（实测串出 15pt）。
        [w setFrameOrigin:f0.origin];
        NSScreen *rs = w.screen ?: [NSScreen mainScreen];
        [_monitorPlaces setPlace:before forKey:[_monitorPlaces keyForScreen:rs]];
        [self applyMonitorFrames];
        NSAssert(hypot(w.frame.origin.x - f0.origin.x, w.frame.origin.y - f0.origin.y) < 1.0,
                 @"自检复原失败：基准漂了");
    }
    mv.onLog = savedLog;
    // 自检不许动用户的存档：每一发的落档都会改写档位，跑完必须还原成进来时的样子
    NSScreen *scr = w.screen ?: [NSScreen mainScreen];
    [_monitorPlaces setPlace:before forKey:[_monitorPlaces keyForScreen:scr]];
    [self saveConfig];
    [self applyMonitorFrames];
}

- (NSMenu *)cornerMenuForTitle:(NSString *)title action:(SEL)action {
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];
    static const char *names[4] = { "左上角", "右上角", "左下角", "右下角" };
    for (int i = 0; i < 4; i++) {
        NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:names[i]] action:action keyEquivalent:@""];
        it.tag = i;
        [m addItem:it];
    }
    return m;
}

- (void)applyMonitorFrames {
    NSUInteger i = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (i >= _monitorWindows.count) break;
        [_monitorWindows[i++] setFrame:[self monitorFrameForScreen:screen] display:YES animate:NO];
    }
}

- (void)saveMonitorPlaceInWindow:(NSWindow *)w {
    if (!w) return;
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSRect f = w.frame;
    // 存档里的 dx/dy 描述的是**看得见的卡片**。变形时窗口外扩一圈余量，
    // 不先按 pad 缩回卡片矩形的话，拖一次就漂 60pt，越拖越偏。
    NSSize mcard = [self monitorCardSize];
    NSSize mwin = [self monitorWindowSize];
    CGFloat m_padX = (mwin.width - mcard.width) / 2.0, m_padY = (mwin.height - mcard.height) / 2.0;
    f = NSMakeRect(NSMinX(f) + m_padX, NSMinY(f) + m_padY, mcard.width, mcard.height);
    DeskPlace p = DeskPlaceFromFrame(f, mcard, vf);
    if (NSIntersectsRect(f, vf)) {
        NSString *key = [_monitorPlaces keyForScreen:screen];
        [_monitorPlaces setPlace:p forKey:key];
        [self saveConfig];
        DeskLog(@"活动监视器位置已保存 %@ → 角 %ld 偏移 %.0f,%.0f", key, (long)p.corner, p.dx, p.dy);
    } else {
        DeskLog(@"活动监视器整块拖出可视区，不存档，原地拉回");
        [w setFrame:[self monitorFrameForScreen:screen] display:YES];
    }
}

#pragma mark - 组件 4：签到 CREDITS

- (NSRect)creditsFrameForScreen:(NSScreen *)screen {
    NSRect vf = screen.visibleFrame;
    DeskPlace p = [_creditsPlaces effectivePlaceForScreen:screen];
    NSSize card = NSMakeSize(kCreditsViewWidth, kCreditsViewHeight);
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                  : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
    NSRect r = NSMakeRect(round(x), round(y), card.width, card.height);
    if (!NSIntersectsRect(r, vf)) {
        p = _creditsPlaces.fallbackPlace;
        DeskLog(@"签到档 %@ 落出可视区，夹回默认锚点（左上）", [_creditsPlaces keyForScreen:screen]);
        [_creditsPlaces setPlace:p forKey:[_creditsPlaces keyForScreen:screen]];
        [self saveConfig];
        CGFloat fx = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                       : vf.origin.x + p.dx;
        CGFloat fy = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
        r = NSMakeRect(round(fx), round(fy), card.width, card.height);
    }
    return r;
}

- (NSWindow *)makeCreditsWindowForScreen:(NSScreen *)screen {
    NSRect frame = [self creditsFrameForScreen:screen];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    [w setBackgroundColor:[NSColor clearColor]];
    w.opaque = NO;
    w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    w.level = kCGDesktopIconWindowLevel;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                         | NSWindowCollectionBehaviorStationary
                         | NSWindowCollectionBehaviorIgnoresCycle;
    w.movableByWindowBackground = NO;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.excludedFromWindowsMenu = YES;
    w.acceptsMouseMovedEvents = YES;   // 让悬停 tooltip 有事件；组件本身仍只画快照
    w.title = @"DeskBoard 签到";
    DeskCreditsView *v = [[DeskCreditsView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];
    v.style = (DeskStyle)_style;
    v.locked = _layoutLocked;
    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakW = w;
    // 首次快照就可能带到期告警：回调要先挂上，updateCenter 才能把帧表叫醒。
    v.onAnimationNeeded = ^{ [weakSelf resumeWidgetTicking]; };
    [v updateCenter:_creditsCenter ?: [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                                             trae:_trae.snapshot
                                                                            qoder:_qoder.snapshot
                                                                        workbuddy:_workbuddy.snapshot
                                                                          longcat:_longcat.snapshot]];
    v.onUserMove = ^{ [weakSelf saveCreditsPlaceInWindow:weakW]; };
    v.onSlotActivate = ^(DeskCreditsPlatform p) { [weakSelf creditsActivatePlatform:p]; };
    v.onSlotDoubleClick = ^(DeskCreditsPlatform p) { [weakSelf creditsDoubleClickPlatform:p]; };
    v.onSlotCheckNow = ^(DeskCreditsPlatform p) { [weakSelf creditsCheckNowPlatform:p]; };
    v.onSlotOpenApp = ^(DeskCreditsPlatform p) { [weakSelf creditsOpenApp:p]; };
    w.contentView = v;
    [self logWindowSnapshot:w tag:@"签到"];
    return w;
}

- (void)rebuildCreditsWindows {
    for (NSWindow *w in _creditsWindows) [w orderOut:nil];
    _creditsWindows = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        NSWindow *w = [self makeCreditsWindowForScreen:screen];
        [_creditsWindows addObject:w];
    }
    [self applyCreditsVisibility];
    DeskLog(@"签到建窗 %lu 个，%@，层级=%ld（桌面图标层）",
            (unsigned long)_creditsWindows.count, _creditsHidden ? @"已隐藏" : @"已显示",
            (long)kCGDesktopIconWindowLevel);
}

- (void)applyCreditsVisibility {
    for (NSWindow *w in _creditsWindows) {
        if (_creditsHidden) [w orderOut:nil];
        else [w orderFrontRegardless];
    }
}

// 同层竞争：访达的桌面窗和签到组件同在 kCGDesktopIconWindowLevel，它一旦排到组件前面
// （刷新桌面、切 Space、换壁纸都会重排），签到块看着好好的却一点都点不动 —— 点击被它截走。
// 卡片和活动监视器各自有定时顶回，签到建在它们之后，只在建窗/显隐时排过一次面。
// 这一层没有「置顶」可设，只能定时顶回去。
- (void)raiseCreditsAboveSameLayer {
    if (_creditsHidden || _creditsWindows.count == 0) return;
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]] && [(DeskCreditsView *)v isDragging]) return;
    }   // 正按住拖着的时候顶一层，等于从用户手里把窗口抢走
    for (NSWindow *w in _creditsWindows) [w orderFrontRegardless];
}

- (void)applyCreditsFrames {
    if (_applying) return;
    _applying = YES;
    NSUInteger i = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (i >= _creditsWindows.count) break;
        [_creditsWindows[i++] setFrame:[self creditsFrameForScreen:screen]
                               display:YES animate:NO];
    }
    _applying = NO;
}

- (void)saveCreditsPlaceInWindow:(NSWindow *)w {
    if (!w) return;
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSRect f = w.frame;
    DeskPlace p = DeskPlaceFromFrame(f, NSMakeSize(kCreditsViewWidth, kCreditsViewHeight), vf);
    if (NSIntersectsRect(f, vf)) {
        NSString *key = [_creditsPlaces keyForScreen:screen];
        [_creditsPlaces setPlace:p forKey:key];
        [self saveConfig];
        DeskLog(@"签到位置已保存 %@ → 角 %ld 偏移 %.0f,%.0f", key, (long)p.corner, p.dx, p.dy);
    } else {
        DeskLog(@"签到整块拖出可视区，不存档，原地拉回");
        [w setFrame:[self creditsFrameForScreen:screen] display:YES];
    }
}

- (void)setCreditsHidden:(BOOL)hidden {
    if (_creditsHidden == hidden) return;
    _creditsHidden = hidden;
    [self applyCreditsVisibility];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"签到组件 %@ 已存档", hidden ? @"隐藏" : @"显示");
}

- (void)toggleCreditsHidden:(id)sender {
    (void)sender;
    [self setCreditsHidden:!_creditsHidden];
}

- (void)resetCreditsPlace:(id)sender {
    (void)sender;
    if ([self refuseMoveWhenLocked:@"签到恢复默认位置"]) return;
    for (NSScreen *screen in [NSScreen screens]) {
        [_creditsPlaces setPlace:DeskPlaceDefaultForKind(DeskPlaceKindCredits)
                          forKey:[_creditsPlaces keyForScreen:screen]];
    }
    [self applyCreditsFrames];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"签到组件恢复默认位置（左上）");
}

#pragma mark - 组件 5：金钱计数器 PAY

- (NSInteger)currentYear {
    return [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
}

- (DeskHolidayCalendar *)activeHolidayCalendar {
    return [_holidaySync activeCalendarForYear:[self currentYear]];
}

- (DeskPaySnapshot)paySnapshotAt:(NSDate *)now {
    return DeskPayComputeWithSchedule(now, _paySalary, nil, [self activeHolidayCalendar], _paySchedule);
}

- (NSString *)holidayStatusText {
    NSInteger y = [self currentYear];
    DeskHolidayCalendar *cal = [_holidaySync activeCalendarForYear:y];
    NSString *base;
    if (!cal) {
        base = [NSString stringWithFormat:@"日历：%ld · 无（仅按周末）", (long)y];
    } else if ([cal.source isEqualToString:@"builtin"]) {
        base = [NSString stringWithFormat:@"日历：%ld · 内置表（官方核对）", (long)y];
    } else {
        NSDateFormatter *df = [NSDateFormatter new];
        df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        df.dateFormat = @"MM-dd HH:mm";
        base = [NSString stringWithFormat:@"日历：%ld · 模型同步 %@",
                (long)y, cal.syncedAt ? [df stringFromDate:cal.syncedAt] : @"—"];
    }
    if (_holidaySync.isSyncing) return [base stringByAppendingString:@" · 同步中…"];
    if (_holidaySync.lastError) {
        return [base stringByAppendingFormat:@" · 同步失败：%@", _holidaySync.lastError.localizedDescription];
    }
    return base;
}

- (void)setPaySalary:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"设置月薪基数";
    alert.informativeText = [NSString stringWithFormat:
        @"当前 ¥ %@。输入新的月薪（元），保存后立即按新基数计薪。\n只保存在本机偏好设置；今年累计额会按新基数重算。",
        DeskPayMoneyText(_paySalary)];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
    field.stringValue = [NSString stringWithFormat:@"%.2f", _paySalary];
    field.placeholderString = @"月薪（元），如 15000";
    // NSAlert 不给 accessoryView 做自动布局：定帧容器（与模型 Key 对话框同款）
    NSView *acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
    field.frame = NSMakeRect(0, 0, 300, 24);
    [acc addSubview:field];
    alert.accessoryView = acc;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    double v = 0; NSError *err = nil;
    if (!DeskPayParseSalaryInput(field.stringValue, &v, &err)) {
        NSAlert *bad = [[NSAlert alloc] init];
        bad.messageText = @"月薪未保存";
        bad.informativeText = err.localizedDescription ?: @"未知原因";
        [bad addButtonWithTitle:@"好"];
        [bad runModal];
        return;
    }
    _paySalary = v;
    [self saveConfig];
    [self syncMenu];
    if (!_payHidden && _payWindows.count > 0) [self payTick:nil];
    if (_payHoverWindow.isVisible && _payHoverHost) [self showPayHover:YES forWindow:_payHoverHost];
    DeskLog(@"金钱计数器 月薪基数设为 %.2f 已存档", v);
}

- (void)stepPayScheduleTime:(NSButton *)button {
    NSInteger fieldTag = button.tag - (button.tag % 10);
    NSInteger delta = button.tag % 10 == 2 ? 15 * 60 : -15 * 60;
    NSTextField *field = [button.superview viewWithTag:fieldTag];
    if (![field isKindOfClass:[NSTextField class]]) return;
    NSInteger current = 0;
    if (!DeskPayParseTimeText(field.stringValue, &current)) return;
    field.stringValue = DeskPayTimeText(MIN(MAX(current + delta, 0), 23 * 3600 + 59 * 60));
}

- (void)togglePayLunchFields:(NSButton *)checkbox {
    BOOL enabled = checkbox.state == NSControlStateValueOn;
    for (NSView *view in checkbox.superview.subviews) {
        if (((view.tag >= 20 && view.tag <= 22) || (view.tag >= 30 && view.tag <= 32)) &&
            ([view isKindOfClass:[NSTextField class]] || [view isKindOfClass:[NSButton class]])) {
            [(NSControl *)view setEnabled:enabled];
        }
    }
}

- (void)setPaySchedule:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"设置工作日作息";
    alert.informativeText = [NSString stringWithFormat:
        @"当前：%@。\n时间格式为 HH:mm；保存后立即按新工时计薪。本期不支持跨夜班次。",
        DeskPayScheduleSummaryText(_paySchedule)];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    [alert addButtonWithTitle:@"恢复默认"];

    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 360, 220)];
    DeskPayAddScheduleRow(accessory, @"上班时间", 10,
                          DeskPayTimeText(_paySchedule.startSeconds), 170);
    DeskPayAddScheduleRow(accessory, @"午休开始", 20,
                          DeskPayTimeText(_paySchedule.breakStartSeconds), 96);
    DeskPayAddScheduleRow(accessory, @"午休结束", 30,
                          DeskPayTimeText(_paySchedule.breakEndSeconds), 62);
    DeskPayAddScheduleRow(accessory, @"下班时间", 40,
                          DeskPayTimeText(_paySchedule.endSeconds), 28);

    NSButton *lunch = [[NSButton alloc] initWithFrame:NSMakeRect(0, 136, 300, 24)];
    lunch.tag = 99;
    lunch.buttonType = NSButtonTypeSwitch;
    lunch.title = @"午休休息（期间暂停计薪）";
    lunch.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
    lunch.state = _paySchedule.lunchEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    lunch.target = self;
    lunch.action = @selector(togglePayLunchFields:);
    [accessory addSubview:lunch];

    for (NSView *view in accessory.subviews) {
        if ([view isKindOfClass:[NSButton class]] && view.tag < 99) {
            NSButton *button = (NSButton *)view;
            button.target = self;
            button.action = @selector(stepPayScheduleTime:);
        }
    }
    if (!_paySchedule.lunchEnabled) [self togglePayLunchFields:lunch];
    alert.accessoryView = accessory;

    NSModalResponse result = [alert runModal];
    if (result == NSAlertThirdButtonReturn) {
        _paySchedule = DeskPayDefaultSchedule();
        [self saveConfig];
        [self syncMenu];
        if (!_payHidden && _payWindows.count > 0) [self payTick:nil];
        if (_payHoverWindow.isVisible && _payHoverHost) [self showPayHover:YES forWindow:_payHoverHost];
        DeskLog(@"金钱计数器 工作日作息已恢复默认");
        return;
    }
    if (result != NSAlertFirstButtonReturn) return;

    NSTextField *startField = [accessory viewWithTag:10];
    NSTextField *breakStartField = [accessory viewWithTag:20];
    NSTextField *breakEndField = [accessory viewWithTag:30];
    NSTextField *endField = [accessory viewWithTag:40];
    DeskPaySchedule next = DeskPayDefaultSchedule();
    NSError *err = nil;
    if (!DeskPayScheduleFromInputs(startField.stringValue, breakStartField.stringValue,
                                   breakEndField.stringValue, endField.stringValue,
                                   lunch.state == NSControlStateValueOn, &next, &err)) {
        NSAlert *bad = [[NSAlert alloc] init];
        bad.messageText = @"作息未保存";
        bad.informativeText = err.localizedDescription ?: @"未知原因";
        [bad addButtonWithTitle:@"好"];
        [bad runModal];
        return;
    }

    _paySchedule = next;
    [self saveConfig];
    [self syncMenu];
    if (!_payHidden && _payWindows.count > 0) [self payTick:nil];
    if (_payHoverWindow.isVisible && _payHoverHost) [self showPayHover:YES forWindow:_payHoverHost];
    DeskLog(@"金钱计数器 工作日作息设为 %@ 已存档", DeskPayScheduleSummaryText(_paySchedule));
}

- (void)syncHolidays:(id)sender {
    (void)sender;
    [_holidaySync syncYear:[self currentYear] route:_modelConfig.activeRoute];
    [self syncMenu];
}

- (NSRect)payFrameForScreen:(NSScreen *)screen {
    NSRect vf = screen.visibleFrame;
    DeskPlace p = [_payPlaces effectivePlaceForScreen:screen];
    NSSize card = NSMakeSize(kPayViewWidth, kPayViewHeight);
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                  : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
    NSRect r = NSMakeRect(round(x), round(y), card.width, card.height);
    if (!NSIntersectsRect(r, vf)) {
        p = _payPlaces.fallbackPlace;
        DeskLog(@"金钱计数器档 %@ 落出可视区，夹回默认锚点（左下）",
                [_payPlaces keyForScreen:screen]);
        [_payPlaces setPlace:p forKey:[_payPlaces keyForScreen:screen]];
        [self saveConfig];
        CGFloat fx = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                       : vf.origin.x + p.dx;
        CGFloat fy = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
        r = NSMakeRect(round(fx), round(fy), card.width, card.height);
    }
    return r;
}

// 本月金额掩码的生效态：当日手动覆盖优先，否则工作日显示 / 非工作日隐藏。
// 用快照自带的年月日算 dayKey，跨日自动失效；手动态只存内存，不进 plist。
- (BOOL)payAmountHiddenForSnapshot:(DeskPaySnapshot)s {
    NSInteger day = DeskDayKey(s.year, s.month, s.day);
    if (_payAmountMaskDay == day) return _payAmountMaskOverride;
    return !s.isWorkday;
}

// 眼睛按钮点击：以当前生效态取反，写入当日覆盖，并同步到所有屏幕的卡片。
- (void)togglePayAmountVisibility {
    DeskPaySnapshot s = [self paySnapshotAt:[NSDate date]];
    NSInteger day = DeskDayKey(s.year, s.month, s.day);
    BOOL next = ![self payAmountHiddenForSnapshot:s];
    _payAmountMaskDay = day;
    _payAmountMaskOverride = next;
    for (NSWindow *w in _payWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskPayView class]]) ((DeskPayView *)v).amountHidden = next;
    }
    DeskLog(@"金钱计数器：本月金额手动%@（当日有效，跨日复位）", next ? @"隐藏" : @"显示");
}

- (NSWindow *)makePayWindowForScreen:(NSScreen *)screen {
    NSRect frame = [self payFrameForScreen:screen];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    [w setBackgroundColor:[NSColor clearColor]];
    w.opaque = NO;
    w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    w.level = kCGDesktopIconWindowLevel;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                         | NSWindowCollectionBehaviorStationary
                         | NSWindowCollectionBehaviorIgnoresCycle;
    w.movableByWindowBackground = NO;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.excludedFromWindowsMenu = YES;
    w.acceptsMouseMovedEvents = YES;   // 悬停明细要跟鼠标走
    w.title = @"DeskBoard 金钱计数器";
    DeskPayView *v = [[DeskPayView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];
    v.style = (DeskStyle)_style;
    v.locked = _layoutLocked;
    DeskPaySnapshot snap = [self paySnapshotAt:[NSDate date]];
    v.amountHidden = [self payAmountHiddenForSnapshot:snap];
    [v updateSnapshot:snap];
    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakW = w;
    v.onUserMove = ^{ [weakSelf savePayPlaceInWindow:weakW]; };
    v.onToggleAmountVisibility = ^{ [weakSelf togglePayAmountVisibility]; };
    v.onHover = ^(BOOL inside) { [weakSelf showPayHover:inside forWindow:weakW]; };
    w.contentView = v;
    [self logWindowSnapshot:w tag:@"金钱"];
    return w;
}

- (void)rebuildPayWindows {
    for (NSWindow *w in _payWindows) [w orderOut:nil];
    [_payHoverWindow orderOut:nil];
    _payHoverWindow = nil;
    _payHoverHost = nil;
    _payWindows = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        [_payWindows addObject:[self makePayWindowForScreen:screen]];
    }
    [self applyPayVisibility];
    [self scheduleNextPayTick];
    DeskLog(@"金钱计数器建窗 %lu 个，%@，层级=%ld（桌面图标层）",
            (unsigned long)_payWindows.count, _payHidden ? @"已隐藏" : @"已显示",
            (long)kCGDesktopIconWindowLevel);
}

- (void)applyPayVisibility {
    if (_payHidden) {
        [_payHoverWindow orderOut:nil];
        _payHoverHost = nil;
    }
    for (NSWindow *w in _payWindows) {
        if (_payHidden) [w orderOut:nil];
        else [w orderFrontRegardless];
    }
}

// 费率明细：卡面只留「本月 / 今年 / 今日 / 工作日」，日薪、时薪、每秒与工时口径
// 挪到这块 260×98 浮层里。材质与摆位直接复用活动监视器的悬停气泡。
- (void)showPayHover:(BOOL)inside forWindow:(NSWindow *)host {
    if (!inside || _payHidden || !host || !host.isVisible) {
        [_payHoverWindow orderOut:nil];
        _payHoverHost = nil;
        return;
    }
    NSView *cv = host.contentView;
    if (![cv isKindOfClass:[DeskPayView class]]) {
        [_payHoverWindow orderOut:nil];
        _payHoverHost = nil;
        return;
    }
    DeskPaySnapshot s = [(DeskPayView *)cv snapshotForVerify];
    DeskHolidayCalendar *hcal = [self activeHolidayCalendar];
    NSSize size = [DeskPayHoverView sizeForCalendar:hcal];
    if (!_payHoverWindow) {
        _payHoverWindow = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                                      styleMask:NSWindowStyleMaskBorderless
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        _payHoverWindow.backgroundColor = [NSColor clearColor];
        _payHoverWindow.opaque = NO;
        _payHoverWindow.hasShadow = YES;
        _payHoverWindow.level = kCGDesktopIconWindowLevel;
        _payHoverWindow.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                          | NSWindowCollectionBehaviorStationary
                                          | NSWindowCollectionBehaviorIgnoresCycle;
        _payHoverWindow.movableByWindowBackground = NO;
        _payHoverWindow.animationBehavior = NSWindowAnimationBehaviorNone;
        _payHoverWindow.excludedFromWindowsMenu = YES;
        _payHoverWindow.ignoresMouseEvents = YES;   // 指针划过浮层时不要触发卡片的 mouseExited
        // 名字里不要带「金钱计数器」：dump_window 按标题归类四块组件，
        // 浮层混进去会被当成第二个卡片窗口
        _payHoverWindow.title = @"DeskBoard 费率明细";
        _payHoverWindow.contentView = [[DeskPayHoverView alloc]
            initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    }
    DeskPayHoverView *hv = (DeskPayHoverView *)_payHoverWindow.contentView;
    hv.calendar = hcal;
    NSDateComponents *tc = [[NSCalendar currentCalendar]
        components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:[NSDate date]];
    hv.todayKey = DeskDayKey(tc.year, tc.month, tc.day);
    hv.calendarStatusText = [self holidayStatusText];
    hv.monthlySalary = _paySalary;
    hv.dailyPay = s.dailyPay;
    hv.hourlyPay = s.hourlyPay;
    hv.perSecond = s.perSecond;
    hv.phase = s.phase;
    hv.isBreakWindow = s.isBreakWindow;
    hv.schedule = s.schedule;
    [hv setNeedsDisplay:YES];

    NSScreen *screen = host.screen ?: [NSScreen mainScreen];
    NSRect vis = screen.visibleFrame;
    NSRect card = host.frame;
    NSRect r;
    // 明细优先贴在卡片右侧、垂直居中：跟着指针走会正好盖住今日瓷砖和工作日两行。
    // 贴屏边时翻到左侧；两侧都放不下（卡片横跨整屏）才退回活动监视器那套指针跟随。
    CGFloat gap = 8.0;
    if (NSMaxX(card) + gap + size.width <= NSMaxX(vis)) {
        r = NSMakeRect(NSMaxX(card) + gap, NSMidY(card) - size.height / 2.0,
                       size.width, size.height);
    } else if (NSMinX(card) - gap - size.width >= NSMinX(vis)) {
        r = NSMakeRect(NSMinX(card) - gap - size.width, NSMidY(card) - size.height / 2.0,
                       size.width, size.height);
    } else {
        r = DeskHoverBubbleRect([NSEvent mouseLocation], size, vis);
    }
    r.origin.y = MAX(NSMinY(vis), MIN(r.origin.y, NSMaxY(vis) - size.height));
    if (!NSEqualRects(r, _payHoverWindow.frame)) {
        [_payHoverWindow setFrame:r display:YES];
    }
    if (!_payHoverWindow.isVisible) [_payHoverWindow orderFrontRegardless];
    _payHoverHost = host;
}

// 和另外三块一样：访达桌面窗会排到同一层前面，不顶回就会"看得见、点不动"
- (void)raiseDiskAboveSameLayer {
    if (_diskHidden || _diskWindows.count == 0) return;
    for (NSWindow *w in _diskWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskDiskView class]] && [(DeskDiskView *)v isDragging]) return;
    }
    for (NSWindow *w in _diskWindows) [w orderFrontRegardless];
    if (_diskPopupWindow.isVisible) [_diskPopupWindow orderFrontRegardless];
}

- (void)raisePayAboveSameLayer {
    if (_payHidden || _payWindows.count == 0) return;
    for (NSWindow *w in _payWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskPayView class]] && [(DeskPayView *)v isDragging]) return;
    }
    for (NSWindow *w in _payWindows) [w orderFrontRegardless];
    if (_payHoverWindow.isVisible) [_payHoverWindow orderFrontRegardless];
}

- (void)applyPayFrames {
    if (_applying) return;
    _applying = YES;
    // 卡片换屏/回默认位时浮层还钉在旧位置，先收掉，指针再动会重开
    [_payHoverWindow orderOut:nil];
    NSUInteger i = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (i >= _payWindows.count) break;
        [_payWindows[i++] setFrame:[self payFrameForScreen:screen]
                           display:YES animate:NO];
    }
    _applying = NO;
}

- (void)savePayPlaceInWindow:(NSWindow *)w {
    if (!w) return;
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSRect f = w.frame;
    DeskPlace p = DeskPlaceFromFrame(f, NSMakeSize(kPayViewWidth, kPayViewHeight), vf);
    if (NSIntersectsRect(f, vf)) {
        NSString *key = [_payPlaces keyForScreen:screen];
        [_payPlaces setPlace:p forKey:key];
        [self saveConfig];
        DeskLog(@"金钱计数器位置已保存 %@ → 角 %ld 偏移 %.0f,%.0f",
                key, (long)p.corner, p.dx, p.dy);
    } else {
        DeskLog(@"金钱计数器整块拖出可视区，不存档，原地拉回");
        [w setFrame:[self payFrameForScreen:screen] display:YES];
    }
}

- (void)setPayHidden:(BOOL)hidden {
    if (_payHidden == hidden) return;
    _payHidden = hidden;
    [self applyPayVisibility];
    [self saveConfig];
    [self syncMenu];
    if (hidden) {
        [_payTimer invalidate];
        _payTimer = nil;
    } else {
        [self payTick:nil];
    }
    DeskLog(@"金钱计数器 %@ 已存档", hidden ? @"隐藏" : @"显示");
}

- (void)togglePayHidden:(id)sender {
    (void)sender;
    [self setPayHidden:!_payHidden];
}

- (void)resetPayPlace:(id)sender {
    (void)sender;
    if ([self refuseMoveWhenLocked:@"金钱计数器恢复默认位置"]) return;
    for (NSScreen *screen in [NSScreen screens]) {
        [_payPlaces setPlace:DeskPlaceDefaultForKind(DeskPlaceKindPay)
                      forKey:[_payPlaces keyForScreen:screen]];
    }
    [self applyPayFrames];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"金钱计数器恢复默认位置（左下）");
}

// 一次性定时器：工作中 1Hz，休息日/下班后拉长到分钟级；边界由 secondsToNextPhase 决定。
// 不用 60fps 动画表 —— 金额一分钱要 0.46 秒才变，1Hz 已经比肉眼需要的更细。
- (void)scheduleNextPayTick {
    [_payTimer invalidate];
    _payTimer = nil;
    if (_payHidden || _payWindows.count == 0) return;
    DeskPaySnapshot s = [self paySnapshotAt:[NSDate date]];
    double after = 1.0;
    switch (s.phase) {
        case DeskPayPhaseBeforeWork:
        case DeskPayPhaseWorking:
            after = 1.0;
            break;
        case DeskPayPhaseBreak:
            after = MIN(MAX(s.secondsToNextPhase, 1.0), 5.0);
            break;
        case DeskPayPhaseAfterWork:
            after = MIN(MAX(s.secondsToNextPhase, 30.0), 300.0);
            break;
        case DeskPayPhaseHoliday:
            // 带薪假日逐秒进账：进账中 1Hz；配置的午休窗口按午休档；
            // 周末假日/假日起止窗外按休息日档拉长，边界仍由 secondsToNextPhase 决定。
            if (s.perSecond > 0) {
                after = 1.0;
            } else if (s.isBreakWindow) {
                after = MIN(MAX(s.secondsToNextPhase, 1.0), 5.0);
            } else {
                after = MIN(MAX(s.secondsToNextPhase, 30.0), 60.0);
            }
            break;
        case DeskPayPhaseOffDay:
        default:
            after = MIN(MAX(s.secondsToNextPhase, 30.0), 60.0);
            break;
    }
    // 跨日复位锚点：任何相位的一拍都不许越过本地 00:00，否则手动覆盖会拖到次日。
    NSCalendar *cal = [NSCalendar currentCalendar];
    NSDate *now = [NSDate date];
    NSDateComponents *todayComp = [cal components:(NSCalendarUnitYear | NSCalendarUnitMonth |
                                                   NSCalendarUnitDay) fromDate:now];
    NSDate *todayStart = [cal dateFromComponents:todayComp];
    NSDateComponents *oneDay = [NSDateComponents new];
    oneDay.day = 1;
    NSDate *tomorrowStart = [cal dateByAddingComponents:oneDay toDate:todayStart options:0];
    NSTimeInterval toMidnight = [tomorrowStart timeIntervalSinceDate:now];
    if (toMidnight > 0) after = MIN(after, MAX(toMidnight, 1.0));
    _payTimer = [NSTimer scheduledTimerWithTimeInterval:after target:self
                                               selector:@selector(payTick:)
                                               userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:_payTimer forMode:NSRunLoopCommonModes];
}

- (void)payTick:(NSTimer *)timer {
    // 可能是定时器回调，也可能是睡醒/改时钟/重新显示的强制刷新：
    // 先掐掉尚未触发的那只，避免同一个相位里叠出两条计时链
    if (_payTimer && _payTimer != timer) [_payTimer invalidate];
    _payTimer = nil;
    NSDate *now = [NSDate date];
    NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:now];
    if (y != _holidayYear) {
        _holidayYear = y;
        [_holidaySync syncYear:y route:_modelConfig.activeRoute];
    }
    DeskPaySnapshot snap = [self paySnapshotAt:now];
    for (NSWindow *w in _payWindows) {
        NSView *v = w.contentView;
        if (![v isKindOfClass:[DeskPayView class]]) continue;
        DeskPayView *pv = (DeskPayView *)v;
        pv.drawSuppressed = !w.isVisible;
        pv.amountHidden = [self payAmountHiddenForSnapshot:snap];
        [pv updateSnapshot:snap];
    }
    // 悬停明细开着时跟同一拍刷新，别让「每秒」停在旧拍
    if (_payHoverWindow.isVisible && _payHoverHost) {
        [self showPayHover:YES forWindow:_payHoverHost];
    }
    [self scheduleNextPayTick];
}

- (void)payClockChanged:(NSNotification *)note {
    (void)note;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        __strong typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf->_payHidden || strongSelf->_payWindows.count == 0) return;
        [strongSelf payTick:nil];
    });
}

- (void)applyCreditsRecordsToCenter:(DeskCreditsCenterSnapshot *)c {
    if (!c || !_creditsRecords) return;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    DeskCreditsSnapshot *m = _credits.snapshot;
    DeskTraeSnapshot *t = _trae.snapshot;
    DeskQoderSnapshot *q = _qoder.snapshot;
    DeskWorkbuddySnapshot *w = _workbuddy.snapshot;

    // 能拿到稳定 uid 的平台按账号分档；换号时旧纪录和最近签到一起重置。
    if (t.uid.length) [_creditsRecords setAccountKey:t.uid forPlatform:DeskCreditsPlatformTrae];
    if (q.uid.length) [_creditsRecords setAccountKey:q.uid forPlatform:DeskCreditsPlatformQoder];
    if (w.uid.length) [_creditsRecords setAccountKey:w.uid forPlatform:DeskCreditsPlatformWorkBuddy];

    // 成功事件才写：provider 明确说“今天已签/已领”才标记；失败态不会走到这里。
    if (m.todayChecked && m.dayKey.length) {
        [_creditsRecords markCheckInPlatform:DeskCreditsPlatformMiniMax
                                      amount:m.todayPoints dayKey:m.dayKey];
    }
    if (t.checkedIn && t.dayKey.length) {
        [_creditsRecords markCheckInPlatform:DeskCreditsPlatformTrae
                                      amount:t.todayCredits dayKey:t.dayKey];
    }
    if (w.checkedIn && w.dayKey.length) {
        [_creditsRecords markCheckInPlatform:DeskCreditsPlatformWorkBuddy
                                      amount:w.todayCredit dayKey:w.dayKey];
    }
    // Qoder 的“今天”按活动窗口起算：启动时若本窗口已领，窗口起始日就是领取日；
    // 运行中真正领取的那一拍会由 applyQoderSnapshot: 用今天覆盖（更新的日期优先）。
    if (q.claimed && q.windowStart > 0) {
        [_creditsRecords markCheckInPlatform:DeskCreditsPlatformQoder
                                      amount:q.claimedAmount
                                      dayKey:DeskCreditsDayKey(q.windowStart)];
    }

    for (DeskCreditsSlot *slot in c.slots) {
        if (slot.kind == DeskCreditsSlotKindUnconnected || slot.platform == DeskCreditsPlatformLongCat) continue;
        if (slot.balance >= 0) {
            [_creditsRecords samplePlatform:slot.platform balance:slot.balance at:now];
        }
    }
    for (DeskCreditsSlot *slot in c.slots) {
        if (slot.kind == DeskCreditsSlotKindUnconnected || slot.platform == DeskCreditsPlatformLongCat) continue;
        [_creditsRecords applyPlatform:slot.platform toSlot:slot at:now];
    }
}

- (void)applyCreditsSnapshot:(DeskCreditsSnapshot *)s {
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:s trae:_trae.snapshot
                                                            qoder:_qoder.snapshot
                                                        workbuddy:_workbuddy.snapshot
                                                          longcat:_longcat.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) {
            [(DeskCreditsView *)v updateCenter:_creditsCenter];
        }
    }
    [self syncMenu];
}

- (void)applyTraeSnapshot:(DeskTraeSnapshot *)t {
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot trae:t
                                                            qoder:_qoder.snapshot
                                                        workbuddy:_workbuddy.snapshot
                                                          longcat:_longcat.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) {
            [(DeskCreditsView *)v updateCenter:_creditsCenter];
        }
    }
    [self syncMenu];
}

- (void)applyWorkbuddySnapshot:(DeskWorkbuddySnapshot *)w {
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                            trae:_trae.snapshot
                                                           qoder:_qoder.snapshot
                                                       workbuddy:w
                                                         longcat:_longcat.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    for (NSWindow *win in _creditsWindows) {
        NSView *v = win.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) {
            [(DeskCreditsView *)v updateCenter:_creditsCenter];
        }
    }
    [self syncMenu];
}

- (void)applyQoderSnapshot:(DeskQoderSnapshot *)q {
    // 运行中从“未领”变成“已领”的那一拍：领取日就是今天。
    if (q.claimed && !_qoderClaimSeen && _creditsRecords) {
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        [_creditsRecords markCheckInPlatform:DeskCreditsPlatformQoder
                                      amount:q.claimedAmount
                                      dayKey:DeskCreditsDayKey(now)];
    }
    _qoderClaimSeen = q.claimed;
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                            trae:_trae.snapshot
                                                           qoder:q
                                                       workbuddy:_workbuddy.snapshot
                                                          longcat:_longcat.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) {
            [(DeskCreditsView *)v updateCenter:_creditsCenter];
        }
    }
    [self syncMenu];
}

- (void)applyLongCatSnapshot:(DeskLongCatSnapshot *)l {
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                            trae:_trae.snapshot
                                                           qoder:_qoder.snapshot
                                                       workbuddy:_workbuddy.snapshot
                                                         longcat:l];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) {
            [(DeskCreditsView *)v updateCenter:_creditsCenter];
        }
    }
    [self syncMenu];
}

- (void)startCreditsTicking {
    if (_creditsTimer) return;
    _lastCreditsHourlyHour = -1;
    // 启动时先补一次；如果启动时已经过了本小时的 :05，就把这一小时记为已检查，
    // 避免第一次 60s 定时器又重复跑一遍。10:04 启动则保持 -1，10:05 那拍会补上。
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (DeskCreditsHourlyCheckDue(now, -1)) {
        _lastCreditsHourlyHour = DeskCreditsHourOfDay(now);
    }
    _creditsTimer = [NSTimer scheduledTimerWithTimeInterval:60.0 target:self
                                                   selector:@selector(creditsTick:)
                                                   userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_creditsTimer forMode:NSRunLoopCommonModes];
    [_credits start];
    [_trae start];
    [_qoder start];
    [_workbuddy start];
    [_longcat start];
    NSTimeInterval intoDay = now - DeskCreditsDayStart(now);
    NSInteger hour = DeskCreditsHourOfDay(now);
    NSInteger minute = (NSInteger)(((long long)intoDay % 3600) / 60);
    NSInteger nextHour = minute < 5 ? hour : (hour + 1) % 24;
    DeskLog(@"签到调度：每天 10:05 自动签到，之后每小时 :05 检查一次，未签补签；下次检查 %02ld:05",
            (long)nextHour);
}

- (void)creditsHourlyCheckNow {
    [_credits tick];
    [_trae tick];
    [_qoder tick];
    [_workbuddy tick];
    [_longcat tick];
}

- (void)creditsTick:(NSTimer *)t {
    (void)t;
    // 每小时补签是低频活，但顶回同层得按拍来做：不按时顶，桌面窗排到前面之后
    // 这块组件就一直点不动（补签那条早退 return 会把顶回一起带走，所以放在最前面）。
    [self raiseCreditsAboveSameLayer];
    [_longcat tick];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (!DeskCreditsHourlyCheckDue(now, _lastCreditsHourlyHour)) return;
    _lastCreditsHourlyHour = DeskCreditsHourOfDay(now);
    DeskLog(@"签到 每小时补签检查（%02ld:05 档）", (long)_lastCreditsHourlyHour);
    [self creditsHourlyCheckNow];
}

- (void)creditsCheckNowAll:(id)sender {
    (void)sender;
    DeskLog(@"签到 手动：立即检查（补签）");
    [self creditsHourlyCheckNow];
}

- (void)checkInAllNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 手动：全部平台立即签到");
    [self creditsCheckNowPlatform:DeskCreditsPlatformMiniMax];
    [self creditsCheckNowPlatform:DeskCreditsPlatformTrae];
    [self creditsCheckNowPlatform:DeskCreditsPlatformWorkBuddy];
    [self creditsCheckNowPlatform:DeskCreditsPlatformQoder];
}

- (void)creditsCheckNowPlatform:(DeskCreditsPlatform)p {
    switch (p) {
        case DeskCreditsPlatformMiniMax: [self checkInNow:nil]; break;
        case DeskCreditsPlatformTrae: [self traeCheckInNow:nil]; break;
        case DeskCreditsPlatformWorkBuddy: [self workbuddyCheckInNow:nil]; break;
        case DeskCreditsPlatformQoder: [self qoderCheckInNow:nil]; break;
        case DeskCreditsPlatformLongCat: [self longcatRefreshNow:nil]; break;
    }
}

- (void)systemDidWake:(NSNotification *)note {
    (void)note;
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    if (DeskCreditsHourlyCheckDue(now, -1)) {
        _lastCreditsHourlyHour = DeskCreditsHourOfDay(now);
    }
    DeskLog(@"系统唤醒：签到立即刷新并检查领取");
    [_credits refreshAsync];
    [_credits tick];
    [_trae refreshAsync];
    [_trae tick];
    [_qoder refreshAsync];
    [_qoder tick];
    [_workbuddy tick];
    [_longcat refreshAsync];
    [_longcat tick];
    if (!_payHidden && _payWindows.count > 0) [self payTick:nil];
}

- (void)checkInNow:(id)sender {
    (void)sender;
    DeskCreditsSnapshot *s = _credits.snapshot;
    if (!s.authorized || s.needsAuth) {
        DeskLog(@"签到 尚未授权或登录已过期，先打开授权页");
        [self reauthorizeCredits:nil];
        return;
    }
    if (s.todayChecked) {
        DeskLog(@"签到 今日已签，无需重复领取");
        return;
    }
    if (s.claiming) {
        DeskLog(@"签到 正在领取中");
        return;
    }
    [_credits claimAsync];
    DeskLog(@"签到 已请求立即签到");
}

- (void)refreshCreditsNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 手动刷新");
    [_credits refreshAsync];
}

- (void)longcatLogin:(id)sender {
    (void)sender;
    if (_longcatLogin.window.isVisible) {
        [_longcatLogin.window makeKeyAndOrderFront:nil];
        return;
    }
    __weak typeof(self) weakSelf = self;
    [_longcat beginAuthorizationWithURLHandler:^(NSString *url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            NSURL *target = [NSURL URLWithString:url];
            if (!target) return;
            DeskLongCatLoginWindow *login = [[DeskLongCatLoginWindow alloc]
                initWithURL:target onCookies:^(NSArray<NSHTTPCookie *> *cookies) {
                    typeof(self) strongSelf = weakSelf;
                    if (!strongSelf) return;
                    DeskLongCatCredits *provider = strongSelf->_longcat;
                    [provider completeAuthorizationWithCookies:cookies completion:^(BOOL ok, NSError *error) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            typeof(self) activeSelf = weakSelf;
                            if (!activeSelf) return;
                            DeskLongCatLoginWindow *active = activeSelf->_longcatLogin;
                            if (ok) {
                                [active finish];
                                activeSelf->_longcatLogin = nil;
                            } else {
                                [active showError:error.localizedDescription ?: @"LongCat 登录验证失败"];
                            }
                            [activeSelf syncMenu];
                        });
                    }];
                } onCancel:^{
                    typeof(self) activeSelf = weakSelf;
                    if (!activeSelf) return;
                    [activeSelf->_longcat cancelAuthorization];
                    activeSelf->_longcatLogin = nil;
                }];
            strongSelf->_longcatLogin = login;
            [login showWindow:nil];
            [strongSelf syncMenu];
        });
    } completion:^(BOOL ok, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) DeskLog(@"签到 LongCat 网页登录完成");
            else DeskLog(@"签到 LongCat 登录结束：%@", error.localizedDescription ?: @"未知错误");
            [weakSelf syncMenu];
        });
    }];
}

- (void)longcatRefreshNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 LongCat 手动刷新 Token 余量");
    [_longcat refreshAsync];
}

- (void)openLongCatUsage:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:
        @"https://longcat.chat/platform/usage?tab=token"]];
}

// 继承环境里的 ELECTRON_RUN_AS_NODE/NODE_OPTIONS 会让 Electron 客户端启动即退：启动前摘掉，完成后还原。
static void DeskOpenAppAtURL(NSURL *u) {
    if (!u) return;
    NSArray<NSString *> *keys = @[@"ELECTRON_RUN_AS_NODE", @"NODE_OPTIONS"];
    NSMutableDictionary<NSString *, NSString *> *saved = [NSMutableDictionary dictionary];
    for (NSString *k in keys) {
        const char *v = getenv(k.UTF8String);
        if (v) {
            saved[k] = [NSString stringWithUTF8String:v];
            unsetenv(k.UTF8String);
        }
    }
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:u
                                          configuration:[NSWorkspaceOpenConfiguration configuration]
                                      completionHandler:^(NSRunningApplication *app, NSError *error) {
        (void)app; (void)error;
        [saved enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
            (void)stop;
            setenv(k.UTF8String, v.UTF8String, 1);
        }];
    }];
}

- (void)openTraeApp:(id)sender {
    (void)sender;
    NSURL *u = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:@"cn.trae.app"];
    if (!u) u = [NSURL fileURLWithPath:@"/Applications/Trae CN.app"];
    DeskOpenAppAtURL(u);
    DeskLog(@"签到 Trae 已打开客户端（续期由 IDE 自己完成，脚本不碰 refreshToken）");
}

- (void)traeCheckInNow:(id)sender {
    (void)sender;
    DeskTraeSnapshot *t = _trae.snapshot;
    if (!t.connected || t.phase == DeskTraePhaseNeedsAuth) {
        DeskLog(@"签到 Trae 没有可用登录态，先打开客户端登录");
        [self openTraeApp:nil];
        return;
    }
    if (t.checkedIn) {
        DeskLog(@"签到 Trae 今日已签，无需重复领取");
        return;
    }
    if (t.claiming) {
        DeskLog(@"签到 Trae 正在领取中");
        return;
    }
    [_trae claimAsync];
    DeskLog(@"签到 Trae 已请求立即签到");
}

- (void)traeRefreshNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 Trae 手动刷新");
    [_trae refreshAsync];
}

- (void)traeReloadCredentials:(id)sender {
    (void)sender;
    DeskLog(@"签到 Trae 重新读取本机 storage.json");
    [_trae load];
    [_trae refreshAsync];
}

- (void)qoderCheckInNow:(id)sender {
    (void)sender;
    DeskQoderSnapshot *q = _qoder.snapshot;
    if (!q.hasToken || q.tokenInvalid || q.phase == DeskQoderPhaseNeedsAuth) {
        DeskLog(@"签到 Qoder 没有可用 PT，先设置令牌");
        [self qoderSetToken:nil];
        return;
    }
    if (q.claimed) {
        DeskLog(@"签到 Qoder 本窗口已领，等%@",
                DeskQoderRefreshText(q.windowEnd, [NSDate date].timeIntervalSince1970));
        return;
    }
    if (q.claiming) {
        DeskLog(@"签到 Qoder 正在领取中");
        return;
    }
    [_qoder claimAsync];
    DeskLog(@"签到 Qoder 已请求立即领取");
}

- (void)qoderRefreshNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 Qoder 手动刷新");
    [_qoder refreshAsync];
}

- (void)qoderSetToken:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"设置 Qoder PT 令牌";
    alert.informativeText = @"在 Qoder 官网 / 客户端生成个人令牌（pt-…）。"
        @"令牌只保存在本机 DeskBoard/Credits/qoder.json（0600），不会写入 Qoder 客户端目录。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 420, 24)];
    field.placeholderString = @"pt-…";
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSError *err = nil;
    if ([_qoder setPersonalToken:field.stringValue error:&err]) {
        DeskLog(@"签到 Qoder PT 已更新，开始刷新");
        [self syncMenu];
    } else {
        DeskLog(@"签到 Qoder PT 设置失败：%@", err.localizedDescription ?: @"未知原因");
    }
}

- (void)openQoderUsage:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://qoder.cn/account/usage"]];
}

- (void)openQoderApp:(id)sender {
    (void)sender;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSURL *u = [ws URLForApplicationWithBundleIdentifier:@"com.qodercn.app"];
    if (!u) u = [ws URLForApplicationWithBundleIdentifier:@"com.qoder.app"];
    if (!u) {
        NSString *cn = @"/Applications/Qoder CN.app";
        NSString *intl = @"/Applications/Qoder.app";
        if ([[NSFileManager defaultManager] fileExistsAtPath:cn]) u = [NSURL fileURLWithPath:cn];
        else if ([[NSFileManager defaultManager] fileExistsAtPath:intl]) u = [NSURL fileURLWithPath:intl];
    }
    if (u) {
        DeskOpenAppAtURL(u);
        DeskLog(@"签到 Qoder 已打开客户端");
        return;
    }
    [self openQoderUsage:nil];
    DeskLog(@"签到 未找到 Qoder 客户端，已打开用量页");
}

- (void)workbuddyLogin:(id)sender {
    (void)sender;
    __weak typeof(self) weakSelf = self;
    [_workbuddy beginAuthorizationWithURLHandler:^(NSString *url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *u = [NSURL URLWithString:url];
            if (u) [[NSWorkspace sharedWorkspace] openURL:u];
            DeskLog(@"签到 WorkBuddy 已打开浏览器登录页（登录一次即可，之后自动签到）");
            [weakSelf syncMenu];
        });
    } completion:^(BOOL ok, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) DeskLog(@"签到 WorkBuddy 浏览器登录完成");
            else DeskLog(@"签到 WorkBuddy 登录失败：%@", err.localizedDescription ?: @"未知原因");
            [weakSelf syncMenu];
        });
    }];
}

- (void)workbuddyCheckInNow:(id)sender {
    (void)sender;
    DeskWorkbuddySnapshot *w = _workbuddy.snapshot;
    if (!w.hasToken || w.tokenExpired) {
        DeskLog(@"签到 WorkBuddy 未登录，先打开浏览器登录");
        [self workbuddyLogin:nil];
        return;
    }
    if (w.checkedIn) {
        DeskLog(@"签到 WorkBuddy 今日已签，无需重复领取");
        return;
    }
    if (w.claiming) {
        DeskLog(@"签到 WorkBuddy 正在领取中");
        return;
    }
    [_workbuddy claimAsync];
    DeskLog(@"签到 WorkBuddy 已请求立即签到");
}

- (void)workbuddyRefreshNow:(id)sender {
    (void)sender;
    DeskLog(@"签到 WorkBuddy 手动刷新");
    [_workbuddy refreshAsync];
}

- (void)workbuddyImportLocal:(id)sender {
    (void)sender;
    NSError *err = nil;
    if ([_workbuddy importLocalSession:&err]) {
        DeskLog(@"签到 WorkBuddy 已从本机 auth.info 导入明文登录态");
    } else {
        DeskLog(@"签到 WorkBuddy 本机导入失败：%@", err.localizedDescription ?: @"未知原因");
    }
}

- (void)openWorkbuddyApp:(id)sender {
    (void)sender;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSURL *u = [ws URLForApplicationWithBundleIdentifier:@"com.tencent.workbuddy.mac"];
    if (!u) u = [ws URLForApplicationWithBundleIdentifier:@"com.workbuddy.workbuddy"];
    if (!u) u = [NSURL fileURLWithPath:@"/Applications/WorkBuddy.app"];
    DeskOpenAppAtURL(u);
    DeskLog(@"签到 WorkBuddy 已打开客户端");
}

- (void)reauthorizeCredits:(id)sender {
    (void)sender;
    __weak typeof(self) weakSelf = self;
    [_credits beginAuthorizationWithURLHandler:^(NSString *url) {
        dispatch_async(dispatch_get_main_queue(), ^{
            NSURL *u = [NSURL URLWithString:url];
            if (u) [[NSWorkspace sharedWorkspace] openURL:u];
            DeskLog(@"签到 已打开浏览器授权页（独立登录，不回写 MiniMax Code 客户端凭据）");
            [weakSelf syncMenu];
        });
    } completion:^(BOOL ok, NSError *err) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ok) DeskLog(@"签到 浏览器授权完成");
            else DeskLog(@"签到 授权失败：%@", err.localizedDescription ?: @"未知原因");
            [weakSelf syncMenu];
        });
    }];
}

- (void)openMiniMaxWeb:(id)sender {
    (void)sender;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:@"https://agent.minimax.cn/"]];
}

- (void)openMiniMaxApp:(id)sender {
    (void)sender;
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSURL *u = [ws URLForApplicationWithBundleIdentifier:@"com.minimax.agent.cn"];
    if (!u) u = [NSURL fileURLWithPath:@"/Applications/MiniMax Code.app"];
    if (u) {
        DeskOpenAppAtURL(u);
        DeskLog(@"签到 MiniMax Code 已打开客户端");
        return;
    }
    [self openMiniMaxWeb:nil];
    DeskLog(@"签到 未找到 MiniMax Code 客户端，已打开网页版");
}

- (NSString *)creditsPlatformName:(DeskCreditsPlatform)p {
    switch (p) {
        case DeskCreditsPlatformMiniMax: return @"MiniMax";
        case DeskCreditsPlatformTrae: return @"Trae";
        case DeskCreditsPlatformWorkBuddy: return @"WorkBuddy";
        case DeskCreditsPlatformQoder: return @"Qoder";
        case DeskCreditsPlatformLongCat: return @"LongCat";
    }
    return @"?";
}

// 组件顶行右侧「打开」：只启动应用，不签到、不刷新
- (void)creditsOpenApp:(DeskCreditsPlatform)p {
    switch (p) {
        case DeskCreditsPlatformTrae:
            [self openTraeApp:nil];
            break;
        case DeskCreditsPlatformWorkBuddy:
            [self openWorkbuddyApp:nil];
            break;
        case DeskCreditsPlatformQoder:
            [self openQoderApp:nil];
            break;
        case DeskCreditsPlatformMiniMax:
            [self openMiniMaxApp:nil];
            break;
        case DeskCreditsPlatformLongCat:
            [self openLongCatUsage:nil];
            break;
    }
}

// 组件里的授权入口：MiniMax 未授权 / 登录过期时，单击格子直接发起浏览器授权。
// 其余平台还没接入，只记日志；它们将来的本机导入授权也走同一个入口。
- (void)creditsActivatePlatform:(DeskCreditsPlatform)p {
    if (p == DeskCreditsPlatformLongCat) {
        if (!_longcat.hasSession || _longcat.snapshot.phase == DeskLongCatPhaseNeedsAuth) {
            [self longcatLogin:nil];
        } else {
            [self longcatRefreshNow:nil];
        }
        return;
    }
    if (p == DeskCreditsPlatformWorkBuddy) {
        DeskWorkbuddySnapshot *w = _workbuddy.snapshot;
        if (!w.hasToken || w.tokenExpired) {
            DeskLog(@"签到 WorkBuddy 未登录 / 登录过期：打开浏览器登录");
            [self workbuddyLogin:nil];
            return;
        }
        if (w.authorizing) {
            DeskLog(@"签到 WorkBuddy 正在等待浏览器登录");
            return;
        }
        if (w.claiming) {
            DeskLog(@"签到 WorkBuddy 正在领取中");
            return;
        }
        DeskLog(@"签到 WorkBuddy 组件点击：刷新状态");
        [_workbuddy refreshAsync];
        return;
    }
    if (p == DeskCreditsPlatformQoder) {
        DeskQoderSnapshot *q = _qoder.snapshot;
        if (!q.hasToken || q.tokenInvalid || q.phase == DeskQoderPhaseNeedsAuth) {
            DeskLog(@"签到 Qoder 没有可用 PT：打开令牌设置");
            [self qoderSetToken:nil];
            return;
        }
        if (q.claiming) {
            DeskLog(@"签到 Qoder 正在领取中");
            return;
        }
        DeskLog(@"签到 Qoder 组件点击：刷新额度与活动");
        [_qoder refreshAsync];
        return;
    }
    if (p == DeskCreditsPlatformTrae) {
        DeskTraeSnapshot *t = _trae.snapshot;
        if (!t.connected || t.phase == DeskTraePhaseNeedsAuth) {
            DeskLog(@"签到 Trae 未登录 / 登录过期：打开客户端");
            [self openTraeApp:nil];
            return;
        }
        if (t.claiming) {
            DeskLog(@"签到 Trae 正在领取中");
            return;
        }
        DeskLog(@"签到 Trae 组件点击：刷新状态");
        [_trae refreshAsync];
        return;
    }
    if (p != DeskCreditsPlatformMiniMax) {
        DeskLog(@"签到 %@ 尚未接入（菜单 › 签到中心 › %@ 里已预留接入动作）",
                [self creditsPlatformName:p], [self creditsPlatformName:p]);
        return;
    }
    DeskCreditsSnapshot *s = _credits.snapshot;
    if (!s.authorized || s.needsAuth) {
        DeskLog(@"签到 从组件点击发起 MiniMax 授权");
        [self reauthorizeCredits:nil];
        return;
    }
    if (s.authorizing) {
        DeskLog(@"签到 正在等待浏览器授权");
        return;
    }
    DeskLog(@"签到 组件点击 MiniMax：刷新状态");
    [_credits refreshAsync];
}

- (void)creditsDoubleClickPlatform:(DeskCreditsPlatform)p {
    if (p == DeskCreditsPlatformLongCat) {
        [self creditsActivatePlatform:p];
        return;
    }
    if (p == DeskCreditsPlatformWorkBuddy) {
        [self workbuddyCheckInNow:nil];
        return;
    }
    if (p == DeskCreditsPlatformQoder) {
        [self qoderCheckInNow:nil];
        return;
    }
    if (p == DeskCreditsPlatformTrae) {
        [self traeCheckInNow:nil];
        return;
    }
    if (p != DeskCreditsPlatformMiniMax) {
        DeskLog(@"签到 %@ 尚未接入（双击不动作）", [self creditsPlatformName:p]);
        return;
    }
    [self checkInNow:nil];
}

- (void)creditsPlaceholderAction:(id)sender {
    DeskLog(@"签到 占位动作（尚未接入）：%@", [sender title]);
}

- (NSString *)creditsSummaryTextForCenter:(DeskCreditsCenterSnapshot *)c {
    NSMutableString *s = [NSMutableString stringWithFormat:@"%ld 已办 · %ld 待办",
                          (long)c.doneCount, (long)c.pendingCount];
    if (c.errorCount > 0) {
        [s appendFormat:@" · %ld 异常", (long)c.errorCount];
    } else {
        NSInteger unconnected = (NSInteger)c.slots.count - c.connectedCount;
        if (unconnected > 0) [s appendFormat:@" · %ld 待接入", (long)unconnected];
    }
    return s;
}

- (NSString *)creditsMiniMaxHeadline {
    DeskCreditsSnapshot *s = _credits.snapshot;
    if (!s.authorized) return @"未授权";
    if (s.needsAuth) return @"登录过期";
    if (s.authorizing) return @"等待授权";
    if (s.claiming) return @"签到中";
    if (s.claimFailed) return @"领取失败";
    if (s.todayChecked) {
        return s.todayPoints >= 0
            ? [NSString stringWithFormat:@"已签 +%@", DeskCreditsFormatPoints(s.todayPoints)]
            : @"已签";
    }
    if (s.hasToday) {
        return s.todayPoints >= 0
            ? [NSString stringWithFormat:@"待签 +%@", DeskCreditsFormatPoints(s.todayPoints)]
            : @"待签";
    }
    if (s.refreshing) return @"同步中";
    return @"—";
}

- (NSString *)creditsMenuTitleForSlot:(DeskCreditsSlot *)s {
    if (s.kind == DeskCreditsSlotKindUnconnected) {
        return [NSString stringWithFormat:@"%@ · 待接入", s.name];
    }
    return [NSString stringWithFormat:@"%@ · %@", s.name, s.statusText];
}

- (void)startMonitorSampling {
    if (_monitorSampleTimer) return;
    // 10 秒一拍采进程榜。5 秒档实测还有一次 6% 左右的整卡重画尖峰；
    // 进程榜是桌面上的慢读，10 秒完全够用，CPU 窗口也跟着改 10s。
    _monitorSampleTimer = [NSTimer scheduledTimerWithTimeInterval:10.0 target:self
                                                         selector:@selector(refreshMonitor:)
                                                         userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_monitorSampleTimer forMode:NSRunLoopCommonModes];
    [self refreshMonitor:nil];
    const char *st = getenv("DESKBOARD_SELFTEST");
    if (st) {
        // 我这边没有真鼠标、也没有辅助功能权限：带这个环境变量启动，自检自己跑一遍。
        // =2 按点扫描（哪些位置起不了拖），=3 微调走位（菜单摆位这条替代路径守不守得住），
        // 其余值跑方向七发。我这边没有真鼠标、也没有辅助功能权限，所以让自检自己跑。
        NSInteger mode = atoi(st);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (mode == 2) [self selfTestMonitorPressPoints:nil];
            else if (mode == 3) [self selfTestMonitorNudgeWalk:nil];
            else if (mode == 4) [self selfTestMonitorGrid:nil];
            else if (mode == 5) {
                // 摆到指定格并**停在那里**（自检用；不收尾，方便在外面用真 HID 事件去拖它）
                const char *cell = getenv("DESKBOARD_CELL");
                NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"" action:NULL keyEquivalent:@""];
                it.tag = cell ? atoi(cell) : 4;
                [self placeMonitorAtCell:it];
                DeskLog(@"自检 摆到格 %ld（停在此处，等外部真事件）", (long)it.tag);
            }
            else if (mode == 6) {
                // 临时把组件抬到普通窗口之上 N 秒，让外部可以投真 HID 事件做端到端拖动验证；
                // 到点自动还原到桌面图标层。用户选的是"被压住靠菜单"，这是验证手段、不是产品行为。
                NSWindow *mw = _monitorWindows.firstObject;
                const char *secs = getenv("DESKBOARD_RAISE_SECS");
                double hold = secs ? atof(secs) : 20.0;
                if (hold < 5) hold = 5;
                DeskLog(@"自检 临时提层：%ld → %ld，%.0f 秒后还原",
                        (long)mw.level, (long)NSStatusWindowLevel, hold);
                for (NSWindow *x in _monitorWindows) x.level = NSStatusWindowLevel;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    for (NSWindow *x in self->_monitorWindows) x.level = kCGDesktopIconWindowLevel;
                    for (NSWindow *x in self->_monitorWindows) [x orderFrontRegardless];
                    DeskLog(@"自检 层级已还原：%ld", (long)self->_monitorWindows.firstObject.level);
                });
            }
            else if (mode == 7) {
                // 一键全隐/全显的端到端自检：没有真鼠标和辅助功能权限，用上屏窗口数当判据。
                // 结束时恢复启动时的四块状态，自检不改用户的存档。
                BOOL m0 = _monitorHidden, r0 = _creditsHidden, p0 = _payHidden, d0 = _diskHidden;
                [self logAllWidgetVisibility:@"初始"];
                [self setAllWidgetsHidden:YES];
                [self logAllWidgetVisibility:@"全部隐藏后"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self setAllWidgetsHidden:NO];
                    [self logAllWidgetVisibility:@"全部显示后"];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        self->_monitorHidden = m0; self->_creditsHidden = r0;
                        self->_payHidden = p0; self->_diskHidden = d0;
                        [self applyAllWidgetVisibility];
                        [self saveConfig];
                        [self syncMenu];
                        [self logAllWidgetVisibility:@"恢复启动状态后"];
                    });
                });
            }
            else if (mode == 11) {
                NSWindow *host = self->_diskWindows.firstObject;
                [self showDiskPopupForWindow:host];
                NSWindow *hv = self->_diskPopupWindow;
                DeskDiskPopupView *dv = (DeskDiskPopupView *)hv.contentView;
                BOOL vis = hv.isVisible;
                BOOL hit = (hv && host && NSIntersectsRect(hv.frame, host.frame));
                DeskLog(@"自检 磁盘弹层：可见=%d 面板 %.0fx%.0f 与卡片相交=%d 行数=%lu",
                        vis ? 1 : 0, hv ? NSWidth(hv.frame) : 0, hv ? NSHeight(hv.frame) : 0,
                        hit ? 1 : 0, (unsigned long)dv.rowTitlesForVerify.count);
                DeskLog(@"自检 磁盘弹层命中：关闭=%d 页签=%d 模式=%d 授权=%d",
                        NSWidth([dv closeButtonRect]) > 0, NSWidth([dv tabRectAtIndex:0]) > 0,
                        NSWidth([dv modeButtonRectAtIndex:0]) > 0, NSWidth([dv authorizeButtonRect]) > 0);
                [dv toggleItemAtIndex:0];
                DeskLog(@"自检 磁盘弹层展开：index=%ld 首行高=%.0f 二行起点=%.0f",
                        (long)dv.expandedIndex, NSHeight([dv itemRectAtIndex:0]), NSMinY([dv itemRectAtIndex:1]));
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    dv.tab = 1;
                    [self layoutDiskPopupForHost:host];
                    DeskLog(@"自检 磁盘弹层增长页：标题=%@ 行数=%lu",
                            dv.headerTextForVerify, (unsigned long)dv.rowTitlesForVerify.count);
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{ [self closeDiskPopup]; });
                });
            }
            else if (mode == 10) {
                // 磁盘空间：启动后自动跑一次全盘扫描并打印结果（真机验证用）
                DeskLog(@"自检 磁盘空间：开始扫描");
                [self startDiskScan];
            }
            else if (mode == 12) {
                // 告警解读：造一次红区告警，走真实路径（本地结论 → 通知 → 面板 → 问模型 → 回填）。
                // 面板 25 秒后自动收掉，不留在桌面上。
                [self selfTestInsightAlert:nil];
            }
            else if (mode == 13) {
                // 负载过高演示：走菜单同一入口，10 秒后自动收起（真机截图用）。
                [self demoOverloadAlert:nil];
            }
            else if (mode == 14) {
                // 演示的两步验证：① 只红卡、不弹层；② 1.5s 后走点徽章的分发路径
                // （App 内合成，等于真人点榜头徽章，不受外部辅助功能权限限制）。
                [self demoOverloadAlert:nil];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    DeskLog(@"自检 演示：点击前面板可见=%d（期望 0）",
                            self->_insightPanelWindow.isVisible ? 1 : 0);
                });
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self handleAlertTapMetric:DeskMonitorMetricCPU];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        DeskLog(@"自检 演示：点击后面板可见=%d（期望 1）",
                                self->_insightPanelWindow.isVisible ? 1 : 0);
                    });
                });
            }
            else if (mode == 8) {
                // 模型配置菜单：临时配置走真实动作路径 + dump 菜单树 + 弹出截屏
                [self selfTestModelsMenu];
            }
            else if (mode == 9) {
                // 竖排端到端自检：走真实菜单动作切竖排和简略，量窗口尺寸，跑完还原并退出。
                // 只给隔离启动用（CFFIXED_USER_HOME + 开发 bundle id），不碰用户正在跑的实例。
                BOOL v0 = _monitorVertical, c0 = _monitorCompact, g0 = _monitorShowGPU;
                void (^logV)(NSString *) = ^(NSString *tag) {
                    NSSize card = [self monitorCardSize];
                    NSSize win = [self monitorWindowSize];
                    NSWindow *w = self->_monitorWindows.firstObject;
                    DeskMonitorView *mv = [w.contentView isKindOfClass:[DeskMonitorView class]]
                                        ? (DeskMonitorView *)w.contentView : nil;
                    DeskLog(@"自检 竖排 %@：卡片 %.0fx%.0f 窗口 %.0fx%.0f 实窗 %.0fx%.0f 每榜 %ld 行 compact=%d vertical=%d gpu=%d",
                            tag, card.width, card.height, win.width, win.height,
                            w ? NSWidth(w.frame) : 0, w ? NSHeight(w.frame) : 0,
                            (long)(mv ? [mv rowsPerBoard] : 0), _monitorCompact, _monitorVertical, _monitorShowGPU);
                };
                if (_monitorCompact) [self toggleMonitorCompact:nil];
                if (!_monitorVertical) [self toggleMonitorVertical:nil];
                if (!_monitorShowGPU) [self toggleMonitorGPU:nil];
                logV(@"2 名 + GPU 卡");
                DeskLog(@"自检 GPU 信息：%@ · %ld 核 · 系统总量 %.0f%%",
                        _lastStats.gpuName ?: @"(未知)", (long)_lastStats.gpuCores,
                        _lastStats ? _lastStats.gpu : -1.0);
                [self toggleMonitorGPU:nil];
                logV(@"GPU 卡关");
                [self toggleMonitorGPU:nil];
                [self toggleMonitorCompact:nil];
                logV(@"竖排+简略");
                [self toggleMonitorCompact:nil];
                if (_monitorShowGPU != g0) [self toggleMonitorGPU:nil];
                if (_monitorVertical != v0) [self toggleMonitorVertical:nil];
                if (_monitorCompact != c0) [self toggleMonitorCompact:nil];
                logV(@"还原");
                // 告警呼吸：把 CPU 总量顶进黄区，看灯是否点亮、帧表是否被叫醒
                {
                    NSWindow *mw = self->_monitorWindows.firstObject;
                    DeskMonitorView *amv = [mw.contentView isKindOfClass:[DeskMonitorView class]]
                        ? (DeskMonitorView *)mw.contentView : nil;
                    if (amv) {
                        // 灯长在徽章里，所以自检要显式打开临界条（用户可能自己关过）
                        amv.showTotals = YES;
                        amv.totalCPU = 82;
                        [amv setNeedsDisplay:YES];
                        double rest = [amv alertBreath];
                        [amv setAlertPhase:0.5];
                        DeskLog(@"自检 告警：active=%d 呼吸 %.2f→%.2f 灯=%@ / 简略灯=%@ 卡片=%@",
                                [amv alertActive], rest, [amv alertBreath],
                                NSStringFromRect([amv alertLampRectForMetric:DeskMonitorMetricCPU compact:NO]),
                                NSStringFromRect([amv alertLampRectForMetric:DeskMonitorMetricCPU compact:YES]),
                                NSStringFromSize([amv cardSize]));
                        amv.totalCPU = -1;
                    }
                }
                DeskLog(@"自检 竖排结束");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{ [NSApp terminate:nil]; });
            }
            else [self selfTestMonitorDrag:nil];
        });
    }
}

// 10 秒一拍采进程。采和画是分开的：动画表空闲就停，但榜不能停，
// 不然桌面上一动不动，谁也不知道机器现在在干什么
// 隐藏时也要继续采：不然"隐藏 6 小时"会在历史里留 6 小时的空洞，而 12h 平均的分母
// 是窗口本身，那段空洞会被当成 0 计进去，恢复显示后数字长期偏低且看不出来。
- (void)refreshMonitor:(NSTimer *)t {
    [self sampleStats];
    BOOL live = !_monitorHidden && _monitorWindows.count > 0;
    NSArray<DeskProc *> *rows = [_procs sample];
    _lastRows = rows;
    _monitorCount = (NSInteger)rows.count;
    double energySum = 0;
    for (DeskProc *p in rows) if (p.energy > 0) energySum += p.energy;
    if (!_monitorHidden) [self recordHistory:rows energy:energySum];

    // 隐藏时只采数据（历史不断），不更新界面：不可见的卡片重画和缓动都是白烧电
    if (!live) return;

    double energyAverage24h = 0, energyAverageCovered24h = 0;
    if (_hist) {
        energyAverage24h = [_hist averageForSystemMetric:DeskHistEnergy
                                                     now:[NSDate date].timeIntervalSince1970
                                                  window:kDeskHistoryRetention
                                                 covered:&energyAverageCovered24h];
    }

    // 榜头总量和进程榜共用同一拍系统采样。
    // 演示期间只把「喂视图」换成假数据；历史、真实采样、_lastStats 照常走真值，
    // 收尾一解除覆盖，下一帧就是真实读数 —— 不污染存档、不污染历史。
    BOOL demo = _demoActive && _demoStats;
    DeskStats *st = demo ? _demoStats : _lastStats;
    NSArray<DeskProc *> *viewRows = demo ? _demoRows : rows;
    double viewEnergy = demo ? _demoEnergySum : energySum;
    if (demo) DeskLog(@"演示 覆盖：喂视图 CPU=%.0f，窗口数=%ld，live=%d",
                      st.cpu, (long)_monitorWindows.count, live);
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if (![v isKindOfClass:[DeskMonitorView class]]) continue;
        // 被应用窗口完全盖住时继续更新数据（切回桌面不能是几分钟前的旧数），
        // 但不重画、不启动 60fps 缓动 —— 看不见的帧画了也没人看。
        v.drawSuppressed = WidgetWindowCovered(w);
        if (st) [v updateSystemStats:st];
        v.netUsage = _netUsage ? [_netUsage snapshotAt:_lastStatsAt] : (DeskNetUsageSnapshot){0};
        v.totalEnergy = viewEnergy;
        v.energyAverage24h = energyAverage24h;
        v.energyAverageCovered24h = energyAverageCovered24h;
        [v updateRows:viewRows];
    }
    // 告警检测放在一拍的最后：榜头总量和进程榜都齐了，才好归因。
    // 演示期间跳过：假数据不该写进边沿表/冷却，否则会把真告警压下去。
    if (!demo) [self checkMonitorAlerts:st rows:rows energySum:energySum];
}


#pragma mark - 告警解读：报警时自动弹出的通知 + 诊断面板

// 每拍查一次：越过阈值没有。越过了就自动弹通知 + 面板，再去问模型。
- (void)checkMonitorAlerts:(DeskStats *)st
                      rows:(NSArray<DeskProc *> *)rows
                 energySum:(double)energySum {
    if (!_alertTracker || !st) return;
    if (_monitorHidden || _monitorWindows.count == 0) return;   // 组件没在桌上就不报
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSMutableArray<NSNumber *> *metrics = [NSMutableArray array];
    [metrics addObject:@(DeskMonitorMetricCPU)];
    [metrics addObject:@(DeskMonitorMetricMemory)];
    [metrics addObject:@(DeskMonitorMetricEnergy)];
    [metrics addObject:@(DeskMonitorMetricNetwork)];
    // GPU 榜只有竖排 + GPU 卡开着时才在卡面上露脸，露着脸才报它。
    if (_monitorVertical && _monitorShowGPU && !_monitorCompact) {
        [metrics addObject:@(DeskMonitorMetricGPU)];
    }
    for (NSNumber *num in metrics) {
        NSInteger m = num.integerValue;
        double frac = DeskAlertFractionForMetric(m, st, energySum, _monitorTotals);
        DeskAlertLevel level = DeskAlertLevelForFraction(m, frac, _monitorTotals);
        if (![_alertTracker shouldTriggerMetric:m level:level now:now]) continue;
        DeskAlertSnapshot *snap = DeskAlertSnapshotMake(m, frac, st, rows, energySum, _monitorTotals);
        // 只记一笔 —— **不弹任何东西**。弹层是点告警徽章才出来的：
        // 桌面是自己的工作面，没人想被一个面板打断。
        DeskLog(@"告警：%@ %@（点榜头徽章看解读）", snap.metricName, snap.valueText);
    }
}

// 点告警徽章 → 打开这指标的解读面板 → 问模型 → 回来替换本地结论。
// **弹层只从这里出来**：报警本身不弹任何东西（那是桌面，不该被面板打断）。
- (void)openInsightForMetric:(NSInteger)metric force:(BOOL)force {
    if (!_lastStats) { DeskLog(@"告警解读：还没有采到数据"); return; }
    double energySum = 0;
    for (DeskProc *p in _lastRows) if (p.energy > 0) energySum += p.energy;
    double frac = DeskAlertFractionForMetric(metric, _lastStats, energySum, _monitorTotals);
    DeskAlertSnapshot *snap = DeskAlertSnapshotMake(metric, frac, _lastStats, _lastRows,
                                                    energySum, _monitorTotals);
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    [self showInsightPanelForSnapshot:snap];

    // 冷却：同一指标刚问过模型就别再问（点一次问一次会烧钱）。
    // 冷却期内的重复点击直接复用上一次的结论，不再发请求。
    DeskAlertAIVerdict *cached = _insightVerdicts[@(metric)];
    if (cached && !force && (now - [_insightVerdictAt[@(metric)] doubleValue]) < _insightCooldown) {
        _insightPanelView.verdict = cached;
        _insightPanelView.pendingText = nil;
        _insightPanelView.pendingNote = nil;
        return;
    }
    if (!_insightEnabled || !_monitorAI) {
        _insightPanelView.pendingText = @"AI 解读已关闭，当前显示的是本地规则判断。";
        _insightPanelView.pendingNote = @"菜单 ▸ 模型配置 ▸ AI 解读 可打开";
        return;
    }
    if (!force && ![_alertTracker modelRequestAllowedForMetric:metric now:now]) {
        _insightPanelView.pendingText = @"这个指标刚问过模型，先给你本地判断。";
        _insightPanelView.pendingNote = @"同指标冷却内不再问";
        return;
    }
    [_alertTracker noteModelRequestForMetric:metric now:now];
    __weak typeof(self) weakSelf = self;
    [_monitorAI explainSnapshot:snap completion:^(DeskAlertAIVerdict *verdict, NSError *err) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (verdict) {
            DeskLog(@"告警解读 %@：%@", snap.metricName, verdict.headline);
            strongSelf->_insightVerdicts[@(metric)] = verdict;
            strongSelf->_insightVerdictAt[@(metric)] = @(now);
            strongSelf->_insightPanelView.verdict = verdict;
            strongSelf->_insightPanelView.pendingText = nil;
            strongSelf->_insightPanelView.pendingNote = nil;
        } else {
            strongSelf->_insightPanelView.pendingText = @"模型这次没回来说清楚，先给你本地判断。";
            strongSelf->_insightPanelView.pendingNote = @"不重试 · 同指标冷却内不再问";
        }
    }];
}

- (void)openInsightForMetric:(NSInteger)metric {
    [self openInsightForMetric:metric force:NO];
}

// 诊断面板：贴着活动监视器卡面摆，自动弹出（不用手点）。
- (void)showInsightPanelForSnapshot:(DeskAlertSnapshot *)snap {
    NSWindow *host = nil;
    for (NSWindow *w in _monitorWindows) if (w.isVisible) { host = w; break; }
    NSScreen *screen = host.screen ?: NSScreen.mainScreen;
    NSRect visible = screen.visibleFrame;
    CGFloat width = kDeskInsightPanelWidth;

    DeskInsightPanelView *view = _insightPanelView;
    if (!view) {
        NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, width, 420)
                                                   styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                     backing:NSBackingStoreBuffered
                                                       defer:NO];
        panel.backgroundColor = [NSColor clearColor];
        panel.opaque = NO;
        panel.hasShadow = YES;
        panel.level = kCGDesktopIconWindowLevel;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                 | NSWindowCollectionBehaviorStationary
                                 | NSWindowCollectionBehaviorIgnoresCycle;
        panel.movableByWindowBackground = NO;
        panel.animationBehavior = NSWindowAnimationBehaviorNone;
        panel.excludedFromWindowsMenu = YES;
        panel.ignoresMouseEvents = NO;
        panel.becomesKeyOnlyIfNeeded = NO;
        panel.worksWhenModal = YES;
        panel.hidesOnDeactivate = NO;
        panel.title = @"DeskBoard 告警解读";
        // 层级抬到桌面图标层之上：四块小组件都在 kCGDesktopIconWindowLevel，
        // 同层要靠窗口顺序抢位 —— 弹层必须**压过所有小组件**，不能被卡片盖住半截。
        panel.level = kCGDesktopIconWindowLevel + 1;
        view = [[DeskInsightPanelView alloc] initWithFrame:NSMakeRect(0, 0, width, 420)];
        panel.contentView = view;
        view.style = (DeskStyle)_style;
        _insightPanelWindow = panel;
        _insightPanelView = view;
        __weak typeof(self) weakSelf = self;
        view.onClose = ^{ [weakSelf closeInsightPanel]; };
        view.onOpenMonitor = ^{ [weakSelf openActivityMonitor:nil]; };
        view.onIgnore = ^{
            // 忽略 = 这个指标一小时之内别再问模型（本地判断照给）
            typeof(self) strongSelf = weakSelf;
            if (!strongSelf) return;
            [strongSelf->_alertTracker snoozeMetric:snap.metric
                                              until:[NSDate date].timeIntervalSince1970 + 3600.0];
            DeskLog(@"告警解读：忽略 %@ 一小时", snap.metricName);
            [strongSelf closeInsightPanel];
        };
    }
    view.style = (DeskStyle)_style;
    view.snapshot = snap;
    view.verdict = nil;
    view.pendingText = @"正在组织诊断说明…";
    view.pendingNote = @"本地证据 → 模型";
    view.screenRect = host ? host.frame : visible;
    // 头部右上角的时间戳（demo 里是 11:42:05）
    {
        static NSDateFormatter *stampFmt;
        if (!stampFmt) {
            stampFmt = [[NSDateFormatter alloc] init];
            stampFmt.dateFormat = @"HH:mm:ss";
        }
        view.stampText = [stampFmt stringFromDate:[NSDate date]];
    }

    CGFloat h = ceil(view.contentHeight);
    NSRect card = host ? host.frame : NSMakeRect(NSMinX(visible) + 40, NSMaxY(visible) - 320, 288, 699);
    NSRect r = DeskInsightPanelRect(card, NSMakeSize(width, h), visible);
    [_insightPanelWindow setFrame:r display:YES];
    [_insightPanelWindow orderFront:nil];
    [self installInsightMonitors];
}

// 通知：屏幕右下角，自动滑入。文案先给本地判断 —— 不用等模型。
- (void)closeInsightPanel {
    [self removeInsightMonitors];
    [_insightPanelWindow orderOut:nil];
}

// 点面板外面、按 Esc 都能把它收起来 —— 跟磁盘弹层同一套做法。
// 不装这个的话，弹层就只能靠底部那个「关闭」按钮收，用户会以为关不掉。
// 事件位置 → 屏幕坐标。事件带窗口就加窗口原点；不带窗口时坐标本身就是屏幕坐标。
- (NSPoint)InsightEventScreenPoint:(NSEvent *)event {
    NSPoint p = event.locationInWindow;
    if (event.window) {
        NSRect f = event.window.frame;
        p.x += f.origin.x;
        p.y += f.origin.y;
    }
    return p;
}

- (void)installInsightMonitors {
    [self removeInsightMonitors];
    __weak typeof(self) weakSelf = self;
    _insightMouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
                                                              handler:^NSEvent *(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_insightPanelWindow.isVisible) return event;
        // 用**事件自己的位置**，不用 [NSEvent mouseLocation]（那是真光标位置，
        // 合成事件改不了它 —— 自检里就靠这条判「点外面关掉了」）。
        NSPoint mouse = [strongSelf InsightEventScreenPoint:event];
        if (NSPointInRect(mouse, strongSelf->_insightPanelWindow.frame)) return event;
        [strongSelf closeInsightPanel];
        return event;
    }];
    _insightGlobalMouseMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
                                                                          handler:^(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_insightPanelWindow.isVisible) return;
        NSPoint mouse = [NSEvent mouseLocation];
        if (NSPointInRect(mouse, strongSelf->_insightPanelWindow.frame)) return;
        [strongSelf closeInsightPanel];
    }];
    _insightKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                             handler:^NSEvent *(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_insightPanelWindow.isVisible) return event;
        if (event.keyCode == 53) {          // Esc
            [strongSelf closeInsightPanel];
            return nil;
        }
        return event;
    }];
}

- (void)removeInsightMonitors {
    if (_insightMouseMonitor) { [NSEvent removeMonitor:_insightMouseMonitor]; _insightMouseMonitor = nil; }
    if (_insightGlobalMouseMonitor) { [NSEvent removeMonitor:_insightGlobalMouseMonitor]; _insightGlobalMouseMonitor = nil; }
    if (_insightKeyMonitor) { [NSEvent removeMonitor:_insightKeyMonitor]; _insightKeyMonitor = nil; }
}

// 菜单「解读当前状态…」：不等告警，现在就解读一次最吃紧的那个指标。
- (void)explainCurrentState:(id)sender {
    (void)sender;
    if (!_monitorAI || !_lastStats) {
        DeskLog(@"解读当前状态：还没有采到数据");
        return;
    }
    double energySum = 0;
    for (DeskProc *p in _lastRows) if (p.energy > 0) energySum += p.energy;
    NSInteger best = DeskMonitorMetricCPU;
    double bestFrac = -1;
    NSArray<NSNumber *> *metrics = @[@(DeskMonitorMetricCPU), @(DeskMonitorMetricMemory),
                                    @(DeskMonitorMetricEnergy), @(DeskMonitorMetricNetwork)];
    for (NSNumber *num in metrics) {
        NSInteger m = num.integerValue;
        double frac = DeskAlertFractionForMetric(m, _lastStats, energySum, _monitorTotals);
        if (frac > bestFrac) { bestFrac = frac; best = m; }
    }
    [self openInsightForMetric:best force:YES];
}

// 自检：造一次红区告警，走真实路径（本地结论 → 通知 → 面板 → 问模型 → 回填）。
- (void)selfTestInsightAlert:(id)sender {
    (void)sender;
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 15.2 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    NSInteger cores = MAX(1, (NSInteger)[NSProcessInfo.processInfo activeProcessorCount]);
    NSArray *specs = @[ @[@(8842), @"Trae Helper", @(78.0), @(3.2), @(0.30), @(34.0)],
                        @[@(1234), @"Google Chrome", @(6.1), @(6.4), @(0.50), @(18.0)],
                        @[@(5310), @"com.apple.WebKit.GPU", @(7.4), @(1.9), @(0.90), @(12.0)],
                        @[@(188), @"WindowServer", @(4.2), @(1.1), @(2.10), @(9.0)] ];
    NSMutableArray<DeskProc *> *rows = [NSMutableArray array];
    for (NSArray *sp in specs) {
        DeskProc *p = [[DeskProc alloc] init];
        p.pid = [sp[0] integerValue];
        p.name = sp[1];
        p.cpu = [sp[2] doubleValue] * cores;      // 每进程 CPU 是「占一核」的百分点
        p.mem = [sp[3] doubleValue] * 1073741824.0;
        p.energy = [sp[4] doubleValue];
        p.gpu = [sp[5] doubleValue];
        p.netInRate = 0; p.netOutRate = 0;
        [rows addObject:p];
    }
    DeskAlertSnapshot *snap = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows, 10.2,
                                                     _monitorTotals);
    DeskLog(@"自检 告警：%@ %@ 榜首 %@", snap.metricName, snap.valueText, snap.topNames.firstObject);
    // 自检走的是**点击**那条路：报警本身不弹，点了徽章才弹。
    _lastStats = st;
    _lastRows = rows;
    [self openInsightForMetric:DeskMonitorMetricCPU force:YES];
    // 窗号写进日志：外部用 screencapture -o -x -l<号> 逐窗抓，不触发屏幕录制授权弹窗
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        DeskLog(@"自检 告警：面板窗号 %ld", (long)self->_insightPanelWindow.windowNumber);
        [self logWindowSnapshot:self->_insightPanelWindow tag:@"告警解读面板"];
    });
    // 合成一次点击：点在底部那个「关闭」上，看面板是不是真的收起来。
    // 「点关闭没反应」就是这么抓的 —— 合成事件走完整派发链，不需要辅助功能权限。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSWindow *w = self->_insightPanelWindow;
        if (!w) { DeskLog(@"自检 告警：没有面板可点"); return; }
        DeskInsightPanelView *pv = (DeskInsightPanelView *)w.contentView;
        if (![pv isKindOfClass:[DeskInsightPanelView class]]) return;
        NSRect btn = [pv closeFooterButtonRect];
        NSPoint inView = NSMakePoint(NSMidX(btn), NSMidY(btn));
        NSPoint at = NSMakePoint(inView.x, NSHeight(w.contentView.bounds) - inView.y);
        NSInteger wid = w.windowNumber;
        NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:at modifierFlags:0
                                           timestamp:[NSDate date].timeIntervalSince1970
                                        windowNumber:wid context:nil eventNumber:1 clickCount:1 pressure:1.0];
        NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:at modifierFlags:0
                                         timestamp:[NSDate date].timeIntervalSince1970
                                      windowNumber:wid context:nil eventNumber:2 clickCount:1 pressure:0.0];
        [NSApp postEvent:down atStart:NO];
        [NSApp postEvent:up atStart:NO];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        BOOL vis = self->_insightPanelWindow.isVisible;
        DeskLog(@"自检 告警：点「关闭」后面板可见=%d（0 = 关掉了）", vis ? 1 : 0);
    });
    // 第二条路径：点面板外面（合成的点击，落在屏幕左下角）
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self openInsightForMetric:DeskMonitorMetricCPU force:YES];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                            location:NSMakePoint(20, 20) modifierFlags:0
                                           timestamp:[NSDate date].timeIntervalSince1970
                                        windowNumber:0 context:nil eventNumber:3 clickCount:1 pressure:1.0];
        NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                          location:NSMakePoint(20, 20) modifierFlags:0
                                         timestamp:[NSDate date].timeIntervalSince1970
                                      windowNumber:0 context:nil eventNumber:4 clickCount:1 pressure:0.0];
        [NSApp postEvent:down atStart:NO];
        [NSApp postEvent:up atStart:NO];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(7.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        DeskLog(@"自检 告警：点面板外后面板可见=%d（0 = 关掉了）",
                self->_insightPanelWindow.isVisible ? 1 : 0);
    });
    // 第三条路径：按 Esc
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(8.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self openInsightForMetric:DeskMonitorMetricCPU force:YES];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(9.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        NSEvent *esc = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint
                                    modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                 windowNumber:0 context:nil characters:@"\033"
                       charactersIgnoringModifiers:@"\033" isARepeat:NO keyCode:53];
        [NSApp postEvent:esc atStart:NO];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        DeskLog(@"自检 告警：按 Esc 后面板可见=%d（0 = 关掉了）",
                self->_insightPanelWindow.isVisible ? 1 : 0);
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [self closeInsightPanel];
        DeskLog(@"自检 告警：面板已收起");
    });
}

#pragma mark - 负载过高演示（10 秒）

// 菜单入口：造一次红区告警，卡面**真的**进红区（徽章「很高」+ 呼吸灯）。
// **不直接弹层** —— 跟真实报警一个规矩：只亮灯、只记一笔，等用户点榜头徽章
// 才把解读面板展开（handleAlertTapMetric: → showDemoInsightPanel）。
// 10 秒后收起并恢复真实采样；全程不发模型请求。
- (void)demoOverloadAlert:(id)sender {
    (void)sender;
    if (_demoActive) [self finishDemoOverload];       // 连点：先收上一场
    _demoGeneration++;

    // 假读数沿用自检那套：96% CPU / 91.2°C / 榜首 Trae Helper 78%，稳进红区。
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 15.2 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    NSInteger cores = MAX(1, (NSInteger)[NSProcessInfo.processInfo activeProcessorCount]);
    NSArray *specs = @[ @[@(8842), @"Trae Helper", @(78.0), @(3.2), @(0.30), @(34.0)],
                        @[@(1234), @"Google Chrome", @(6.1), @(6.4), @(0.50), @(18.0)],
                        @[@(5310), @"com.apple.WebKit.GPU", @(7.4), @(1.9), @(0.90), @(12.0)],
                        @[@(188), @"WindowServer", @(4.2), @(1.1), @(2.10), @(9.0)] ];
    NSMutableArray<DeskProc *> *rows = [NSMutableArray array];
    for (NSArray *sp in specs) {
        DeskProc *p = [[DeskProc alloc] init];
        p.pid = [sp[0] integerValue];
        p.name = sp[1];
        p.cpu = [sp[2] doubleValue] * cores;          // 每进程 CPU 是「占一核」的百分点
        p.mem = [sp[3] doubleValue] * 1073741824.0;
        p.energy = [sp[4] doubleValue];
        p.gpu = [sp[5] doubleValue];
        p.netInRate = 0; p.netOutRate = 0;
        [rows addObject:p];
    }
    double energySum = 10.2;

    _demoStats = st;
    _demoRows = rows;
    _demoEnergySum = energySum;
    _demoActive = YES;
    [self refreshMonitor:nil];                        // 不等下一拍，点了就红

    // 快照先造好存着，**不弹层**。跟真实报警一个规矩：只亮灯、只记一笔。
    DeskAlertSnapshot *snap = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, rows,
                                                    energySum, _monitorTotals);
    _demoSnapshot = snap;
    DeskLog(@"演示 告警：CPU 96%% 红区已就位 —— 等点榜头徽章看解读（不自动弹层）");
    [self scheduleDemoExpiry];                        // 没点也会在 10 秒后恢复真实数据
}

// 点榜头徽章：演示期间展示演示快照（本地结论、不问模型），平时走真实解读。
- (void)handleAlertTapMetric:(NSInteger)metric {
    if (_demoActive) {
        [self showDemoInsightPanel];
        return;
    }
    [self openInsightForMetric:metric];
}

// 演示面板：走真实呈现层，只给本地结论，不发模型请求。
- (void)showDemoInsightPanel {
    if (!_demoActive || !_demoSnapshot) return;
    [self showInsightPanelForSnapshot:_demoSnapshot];
    // 清掉「正在组织诊断说明…」→ 面板显示本地结论（蓝底，source=本地规则判断）。
    _insightPanelView.verdict = nil;
    _insightPanelView.pendingText = nil;
    _insightPanelView.pendingNote = nil;
    // pending 行没了，内容高度会变；按新高度重摆一次，别留一段空白。
    {
        NSWindow *host = nil;
        for (NSWindow *w in _monitorWindows) if (w.isVisible) { host = w; break; }
        NSRect visible = (host.screen ?: NSScreen.mainScreen).visibleFrame;
        NSRect card = host ? host.frame
                           : NSMakeRect(NSMinX(visible) + 40, NSMaxY(visible) - 320, 288, 699);
        NSRect r = DeskInsightPanelRect(card,
                                        NSMakeSize(kDeskInsightPanelWidth,
                                                   ceil(_insightPanelView.contentHeight)),
                                        visible);
        [_insightPanelWindow setFrame:r display:YES];
    }
    DeskLog(@"演示 告警：点徽章 → 解读面板已展开（本地结论，不发模型请求）");
    [self scheduleDemoExpiry];                        // 从「看到面板」重新给 10 秒
}

// 统一收尾计时：每次调用递增 generation，旧定时器自动作废，不会重复收尾。
- (void)scheduleDemoExpiry {
    NSUInteger gen = ++_demoGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10.0 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        __strong typeof(self) s = weakSelf;
        if (!s || s->_demoGeneration != gen) return;   // 被新一场演示或点击接管
        [s finishDemoOverload];
    });
}

// 收尾：只关「这一场演示的那份」面板 —— 用户若中途关掉或自己开了别的面板，不误伤。
- (void)finishDemoOverload {
    if (!_demoActive) return;
    _demoActive = NO;
    if (_insightPanelWindow.isVisible && _insightPanelView.snapshot == _demoSnapshot) {
        [self closeInsightPanel];
    }
    _demoStats = nil;
    _demoRows = nil;
    _demoSnapshot = nil;
    [self refreshMonitor:nil];                        // 立刻回填真实读数，不等下一拍
    DeskLog(@"演示 告警：已收起，卡面恢复真实数据");
}

- (void)toggleInsight:(id)sender {
    (void)sender;
    _insightEnabled = !_insightEnabled;
    [[NSUserDefaults standardUserDefaults] setBool:_insightEnabled forKey:K(@"MonitorInsight")];
    DeskLog(@"告警自动解读：%@", _insightEnabled ? @"开" : @"关");
    [self syncModelsMenu];
}

- (void)insightCooldown:(NSMenuItem *)sender {
    double minutes = (double)sender.tag;
    if (minutes <= 0) return;
    _insightCooldown = minutes * 60.0;
    _alertTracker.cooldown = _insightCooldown;
    [[NSUserDefaults standardUserDefaults] setDouble:_insightCooldown forKey:K(@"MonitorInsightCooldown")];
    DeskLog(@"告警同指标冷却：%.0f 分钟", minutes);
    [self syncModelsMenu];
}

- (void)resetInsightCooldown:(id)sender {
    (void)sender;
    [_alertTracker reset];
    DeskLog(@"告警冷却已重置");
}

// 喂一拍历史。dt 用真实时间差而不是写死的 10 —— 定时器会漂，系统睡眠醒来还会跳拍
- (void)recordHistory:(NSArray<DeskProc *> *)rows energy:(double)energySum {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    double dt = _histLastAt > 0 ? now - _histLastAt : 10.0;
    _histLastAt = now;
    DeskStats *st = _lastStats;
    double totals[5] = {
        (st && st.cpu >= 0) ? st.cpu : 0,
        st ? (double)st.memUsed : 0,
        energySum,
        (st && st.netRecv >= 0 && st.netSend >= 0) ? (st.netRecv + st.netSend) : 0,
        (st && st.gpu >= 0) ? st.gpu : 0
    };
    [_hist noteSampleAt:now seconds:dt rows:rows totals:totals];
    [_hist flushIfNeeded];      // 内部限流：每分钟最多写一次盘
    if (_hist.recordedSeconds < 3600 && fmod(now, 300) < 6.0) {
        DeskLog(@"活动监视器历史已记录 %.2f 小时（跟踪 %lu 个进程）",
                _hist.recordedSeconds / 3600.0, (unsigned long)_hist.trackedPids);
    }
}

// 动画表只在真有事做的时候挂着。
// 之前它是常开的 60fps，并且"空闲时每 3 帧也重画一次"——理由是那条慢扫描带常年要动。
// 实测后果：DeskBoard 稳定吃 39% CPU，活动监视器「对能耗的影响」88.5（同机 MiniMax Code 才 8.5），
// sample 三秒里主线程约四成时间耗在逐张卡片的 CoreText 排版上。
// 现在改成：没人动组件 → 一帧都不重画，表也停掉；视图哪天要动了，自己把表叫回来。
- (void)startWidgetTicking {
    _lastWidgetTick = [NSDate date];
    [self resumeWidgetTicking];
    // 四块组件都要定时顶回本层最前：访达桌面窗会整块压住它们，点击到不了视图。
    // 3s 一拍；orderFrontRegardless 在窗口已在前时几乎不花钱。
    _raiseTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 target:self
                                                  selector:@selector(raiseSameLayerTimer:)
                                                userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_raiseTimer forMode:NSRunLoopCommonModes];
}

- (void)resumeWidgetTicking {
    if (_widgetTick) return;
    _lastWidgetTick = [NSDate date];
    // 60fps 而不是 30fps：缓动曲线在 33ms 一步的表上只有两三个可见台阶，
    // 看着就是"啪"地跳过去。16ms 一步才够画出连续的淡入淡出。
    _widgetTick = [NSTimer scheduledTimerWithTimeInterval:1.0 / 60.0 target:self
                                                selector:@selector(widgetTick:) userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_widgetTick forMode:NSRunLoopCommonModes];
}

// 停表不等于睡死：留一个 1Hz 的看门狗兜底，万一某个动画没走 setNeedsDisplay 这条路，
// 最多 1 秒也能把表叫回来。原来是 10Hz，空闲时每天白醒 86 万次，实测占本组件能耗的可观一份。
- (void)parkWidgetTicking {
    if (!_widgetTick) return;
    [_widgetTick invalidate];
    _widgetTick = nil;
    if (_widgetWatchdog) return;
    _widgetWatchdog = [NSTimer scheduledTimerWithTimeInterval:1.0 target:self
                                                    selector:@selector(widgetWatchdog:)
                                                    userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_widgetWatchdog forMode:NSRunLoopCommonModes];
}

- (void)widgetWatchdog:(NSTimer *)t {
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]] && [v needsRedraw]) { [self resumeWidgetTicking]; break; }
    }
    // 兜底：即使新告警那一拍的回调没赶上，最多 1s 也会把帧表叫回来。
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]] && [(DeskCreditsView *)v needsRedraw]) {
            [self resumeWidgetTicking];
            return;
        }
    }
}

- (void)widgetTick:(NSTimer *)t {
    NSDate *now = [NSDate date];
    double dt = [now timeIntervalSinceDate:_lastWidgetTick];
    _lastWidgetTick = now;
    if (dt <= 0 || dt > 1.0) dt = 1.0 / 60.0;   // 机器睡过就按一帧算，别让动画瞬移

    BOOL busy = NO;
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if (![v isKindOfClass:[DeskMonitorView class]]) continue;
        [v tick:dt];
        if ([v needsRedraw]) busy = YES;
    }
    // 只叫"这一帧真有东西要动"的那一块组件重画。
    // 原来这里是无条件给所有窗口 setNeedsDisplay，组件共用一张表之后，
    // 任意一块缓动都会把其它块一起拖成 60fps 空转。
    // 收尾那一帧仍然会画：视图的 tick: 在自己还没收敛时就会标脏。
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if (![v isKindOfClass:[DeskCreditsView class]]) continue;
        DeskCreditsView *cv = (DeskCreditsView *)v;
        [cv tick:dt];
        if ([cv needsRedraw]) busy = YES;
    }
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        // 呼吸灯只在相位跳档时需要重画（≈20fps）；用 needsDisplayNow 而不是 needsRedraw，
        // 否则告警期间整卡会被拖成 60fps 空转。
        if ([v isKindOfClass:[DeskMonitorView class]] && [v needsDisplayNow]) [v setNeedsDisplay:YES];
    }
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if (![v isKindOfClass:[DeskCreditsView class]]) continue;
        DeskCreditsView *cv = (DeskCreditsView *)v;
        // 掠光只在档位跳变时重画，而且只刷命中的那一格，不拖整块 868×132。
        if ([cv needsDisplayNow]) [cv setNeedsDisplayInRect:[cv expiryRedrawRect]];
    }
    if (!busy) [self parkWidgetTicking];
    return;
}

#pragma mark - 位置存档

// 只重置当前屏位档；其他分辨率的历史档位不动
- (void)resetPlaceStore:(DeskPlaceStore *)store kind:(DeskPlaceKind)kind {
    if ([self refuseMoveWhenLocked:@"恢复默认位置"]) return;
    DeskPlace p = DeskPlaceDefaultForKind(kind);
    for (NSScreen *screen in [NSScreen screens]) {
        [store setPlace:p forKey:[store keyForScreen:screen]];
    }
    [store discardPending];
    [self saveConfig];
}

- (void)resetMonitorPlace:(id)sender {
    [self resetPlaceStore:_monitorPlaces kind:DeskPlaceKindMonitor];
    [self applyMonitorFrames];
    DeskLog(@"活动监视器恢复默认摆位（右下 16/16）");
}

#pragma mark - 全局锁定与位置记忆

// 锁定的唯一出口：三块视图都不再启动窗口拖动，菜单里的搬位动作也在这里被拦住。
- (BOOL)refuseMoveWhenLocked:(NSString *)what {
    if (!_layoutLocked) return NO;
    DeskLog(@"%@：位置已锁定，先从菜单栏「锁定位置」解锁", what ?: @"移动");
    return YES;
}

- (void)applyLayoutLockToViews {
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]]) ((DeskMonitorView *)v).locked = _layoutLocked;
    }
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) ((DeskCreditsView *)v).locked = _layoutLocked;
    }
    for (NSWindow *w in _payWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskPayView class]]) ((DeskPayView *)v).locked = _layoutLocked;
    }
    // 磁盘块要单独一遍：它不在 _payWindows 里，写进那个循环等于开关对它无效
    // （2026-11-26 实测：App 带着锁启动后，磁盘卡就再也拖不动了）
    for (NSWindow *w in _diskWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskDiskView class]]) ((DeskDiskView *)v).locked = _layoutLocked;
    }
    _diskModel.positionLocked = _layoutLocked;
    for (NSWindow *w in _diskWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskDiskView class]]) [(DeskDiskView *)v updateModel:_diskModel];
    }
}

// 「调整位置并锁定后，该位置即作为默认位置」：锁定这一刻按当前窗口校准一遍，
- (void)captureAllPlaces {
    for (NSWindow *w in _monitorWindows) if (w.isVisible) [self saveMonitorPlaceInWindow:w];
    for (NSWindow *w in _creditsWindows) if (w.isVisible) [self saveCreditsPlaceInWindow:w];
    for (NSWindow *w in _payWindows) if (w.isVisible) [self savePayPlaceInWindow:w];
    for (NSWindow *w in _diskWindows) if (w.isVisible) [self saveDiskPlaceInWindow:w];
    [self saveConfig];
    DeskLog(@"锁定位置：四块当前摆位已落档");
}

- (void)toggleLayoutLock:(id)sender {
    (void)sender;
    _layoutLocked = !_layoutLocked;
    if (_layoutLocked) [self captureAllPlaces];
    [self applyLayoutLockToViews];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"全局布局锁定：%@（四块组件%@拖动）",
            _layoutLocked ? @"开" : @"关", _layoutLocked ? @"不可" : @"可以");
}

// 窗口重新露出来时先把上一拍的内容画出来，别让用户对着旧画面等下一次 10 秒采样。
// 只重画，不再采一轮 —— 采样会有几十毫秒的卡顿，下一拍马上就到了。
- (void)monitorOcclusionChanged:(NSNotification *)note {
    NSWindow *w = note.object;
    if (![w isKindOfClass:[NSWindow class]]) return;
    NSView *v = w.contentView;
    if (![v isKindOfClass:[DeskMonitorView class]]) return;
    if (w.occlusionState & NSWindowOcclusionStateVisible) {
        ((DeskMonitorView *)v).drawSuppressed = NO;
        [v setNeedsDisplay:YES];
    }
}

// 屏幕配置指纹：屏数 + 每屏的 displayID / 点尺寸 / 原点。用来判断"这次通知到底是不是真变了"。
- (NSString *)currentScreenSignature {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSScreen *s in [NSScreen screens]) {
        NSNumber *idNum = s.deviceDescription[@"NSScreenNumber"];
        NSRect f = s.frame;
        [parts addObject:[NSString stringWithFormat:@"%@-%.0fx%.0f+%.0f+%.0f",
                          idNum ?: @"?", f.size.width, f.size.height, f.origin.x, f.origin.y]];
    }
    [parts sortUsingSelector:@selector(compare:)];
    return [parts componentsJoinedByString:@"|"];
}

// 分辨率真的变了：把上一档的当前摆位搬到新档位，并同步同一块屏的所有旧档位。
// 不再让「同屏最近一条历史记录」决定新分辨率的位置 —— 那条记录可能来自旧布局，
// 会把用户刚摆好的锚点带回左下/右下之类的旧地方。
- (void)carryPlacesFromScreenSignature:(NSString *)oldSig {
    NSDictionary<NSString *, NSString *> *oldKeys =
        DeskPlaceKeysByDisplayFromSignature(oldSig ?: @"");
    if (oldKeys.count == 0) return;
    BOOL changed = NO;
    for (NSScreen *screen in [NSScreen screens]) {
        NSNumber *idNum = screen.deviceDescription[@"NSScreenNumber"];
        NSString *displayID = idNum ? idNum.stringValue : nil;
        NSString *oldKey = displayID ? oldKeys[displayID] : nil;
        NSString *newKey = [_monitorPlaces keyForScreen:screen];
        if (!oldKey.length || !newKey.length || [oldKey isEqualToString:newKey]) continue;
        DeskPlace p = [_monitorPlaces placeForKey:oldKey];
        [_monitorPlaces setPlace:p forKey:newKey];
        [_monitorPlaces setPlace:p forKeysMatchingDisplayID:displayID];
        p = [_creditsPlaces placeForKey:oldKey];
        [_creditsPlaces setPlace:p forKey:newKey];
        [_creditsPlaces setPlace:p forKeysMatchingDisplayID:displayID];
        DeskLog(@"分辨率变化：%@ → %@，活动监视器 / 签到按当前锚点搬到新档位（旧档位同步）", oldKey, newKey);
        changed = YES;
    }
    if (changed) [self saveConfig];
}

// 屏幕参数变更期间（切分辨率、接拔显示器）系统会先平移现有窗口再发通知，
// 而且迁移可能滞后于我们建窗。所以：稍后按存档把窗口重申两遍，压住迟到的系统迁移。
//
// **但绝不能对每条通知都重建窗口。** 这台机器的显示配置每 8~20 秒就抖一次
// （日志实测 12:43:18 / :32 / :39 / :47 / :57 连续五次），而旧写法每次都把三块组件的
// 窗口销毁重建 —— 用户按住活动监视器拖到一半，那个视图就被换掉了，`mouseDragged:` 永远
// 送不到，这正是"mouseDown 到得了（10:55 双击那条）但整份历史没有一条拖拽日志"的成因。
// 重建还会让活动监视器每次空板几秒（榜要等下一拍才有数据）。
// 现在只有指纹真的变了才重建；否则只重申位置。
- (void)screenDidChange:(NSNotification *)note {
    NSString *sig = [self currentScreenSignature];
    if (_screenSig && [sig isEqualToString:_screenSig]) {
        DeskLog(@"屏幕参数变更（配置指纹没变，只重申位置，不重建窗口）");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self reassertAllFrames]; });
        return;
    }
    if (_screenSig) [self carryPlacesFromScreenSignature:_screenSig];
    _screenSig = sig;
    DeskLog(@"屏幕配置真的变了：%@ —— 重建其余组件窗口", sig);
    // 屏幕参数一变，存档里的档位可能整体落空（窗口留在旧屏幕上），需要按新配置重建。
    [self rebuildMonitorWindows];
    [self rebuildCreditsWindows];
    [self rebuildPayWindows];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self reassertAllFrames]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self reassertAllFrames]; });
}

// 其余组件都要压住"系统迟到的迁移"：按存档重申位置，只搬窗口，不销毁视图。
- (void)reassertAllFrames {
    [self applyMonitorFrames];
    [self applyCreditsFrames];
    [self applyPayFrames];
}

#pragma mark - 菜单栏

// 每个带动作的项都走这里，省得 target 写十遍
static NSMenuItem *DeskAddAction(NSMenu *menu, NSString *title, id target, SEL action) {
    NSMenuItem *it = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    it.target = target;
    return it;
}

// 统一外观菜单：标题只有一套，作用在四块组件上，所以只需要一个子菜单
- (NSMenu *)styleMenuForAction:(SEL)action title:(NSString *)title {
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];
    NSArray *names = @[@"实底卡（采样模糊）", @"羽化暗角", @"无底浮字", @"无边玻璃",
                       @"MAC 玻璃（烟熏）"];
    for (NSInteger i = 0; i < (NSInteger)names.count; i++) {
        DeskAddAction(m, names[i], self, action).tag = i;
    }
    return m;
}

- (NSMenuItem *)addSubmenuTo:(NSMenu *)parent title:(NSString *)title menu:(NSMenu *)sub {
    NSMenuItem *it = [parent addItemWithTitle:title action:NULL keyEquivalent:@""];
    it.submenu = sub;
    return it;
}

// 菜单按「作用在哪个组件上」分层，每块面板各占一组。
// 调角和复位也各归各家——四角位移本来就是各存各的，
// 共享一个开关反而会出现「只想调一块却把另一块也撑开了」
- (void)buildStatusItem {
    _statusItem = [[NSStatusBar systemStatusBar] statusItemWithLength:NSSquareStatusItemLength];
    _statusItem.button.image = DeskStatusGlyph();
    _statusItem.button.toolTip = @"DeskBoard 桌面小组件";

    NSMenu *menu = [NSMenu new];

    // ---- 活动监视器 ACTIVITY（每进程负载四榜）----
    NSMenu *mon = [[NSMenu alloc] initWithTitle:@"活动监视器 ACTIVITY"];
    _monitorItem = DeskAddAction(mon, @"显示 / 隐藏", self, @selector(toggleMonitorHidden:));
    _monitorCompactItem = DeskAddAction(mon, @"简略模式", self, @selector(toggleMonitorCompact:));
    _monitorVerticalItem = DeskAddAction(mon, @"竖排模式", self, @selector(toggleMonitorVertical:));
    _monitorGPUItem = DeskAddAction(mon, @"GPU 卡", self, @selector(toggleMonitorGPU:));
    {   // 卡面内置总量临界条：开关 + 参考分母 + 每指标阈值（过高 / 很高）
        NSMenu *tot = [[NSMenu alloc] initWithTitle:@"总量临界条"];
        _monitorTotalsItem = DeskAddAction(tot, @"显示临界条", self, @selector(toggleMonitorTotals:));
        [tot addItem:NSMenuItem.separatorItem];
        NSMenu *pw = [[NSMenu alloc] initWithTitle:@"参考功率"];
        const double pws[4] = { 15, 30, 45, 60 };
        for (int i = 0; i < 4; i++) {
            NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"%.0f W", pws[i]]
                                                        action:@selector(chooseMonitorRefPower:) keyEquivalent:@""];
            it.tag = (NSInteger)pws[i];
            [pw addItem:it];
        }
        _monitorRefPowerMenu = pw;
        [self addSubmenuTo:tot title:@"参考功率（能耗分母）" menu:pw];
        NSMenu *bw = [[NSMenu alloc] initWithTitle:@"参考带宽"];
        const double bws[4] = { 50, 100, 300, 1000 };
        for (int i = 0; i < 4; i++) {
            NSString *t = bws[i] >= 1000 ? @"1 Gbps" : [NSString stringWithFormat:@"%.0f Mbps", bws[i]];
            NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:t action:@selector(chooseMonitorRefBandwidth:) keyEquivalent:@""];
            it.tag = (NSInteger)bws[i];
            [bw addItem:it];
        }
        _monitorRefBandwidthMenu = bw;
        [self addSubmenuTo:tot title:@"参考带宽（网络分母）" menu:bw];
        [tot addItem:NSMenuItem.separatorItem];
        DeskAddAction(tot, @"编辑临界阈值…", self, @selector(editMonitorThresholds:));
        DeskAddAction(tot, @"恢复默认阈值", self, @selector(resetMonitorThresholds:));
        [self addSubmenuTo:mon title:@"总量临界条" menu:tot];
        [self syncMonitorTotalsMenu];
    }
    [mon addItem:NSMenuItem.separatorItem];
    // 「摆到 / 九宫格摆位 / 微调 / 恢复默认位置 / 自检模拟拖」五项菜单入口已移除。
    // 底层 selector 与自检环境变量入口全部保留，鼠标拖动及其余功能不受影响。
    _monitorEditItem = DeskAddAction(mon, @"调角模式", self, @selector(toggleMonitorEditing:));
    DeskAddAction(mon, @"复位角点", self, @selector(resetMonitorQuad:));
    DeskAddAction(mon, @"打开原生活动监视器", self, @selector(openActivityMonitor:));

    // ---- AI 解读：告警诊断面板 + 模型解读，归到活动监视器名下 ----
    // 原来挂在「模型配置 MODELS」下，用户反馈找不到 —— 它是活动监视器的功能，
    // 就该跟卡片、阈值、摆位待在一起。ivar 不变，syncModelsMenu 的置灰逻辑照旧。
    [mon addItem:NSMenuItem.separatorItem];
    NSMenu *ai = [[NSMenu alloc] initWithTitle:@"AI 解读"];
    ai.autoenablesItems = NO;
    _insightToggleItem = DeskAddAction(ai, @"报警时自动解读", self, @selector(toggleInsight:));
    NSMenu *cd = [[NSMenu alloc] initWithTitle:@"同指标冷却"];
    for (NSNumber *m in @[@5, @10, @30]) {
        NSMenuItem *it = DeskAddAction(cd, [NSString stringWithFormat:@"%@ 分钟", m],
                                       self, @selector(insightCooldown:));
        it.tag = m.integerValue;
    }
    _insightCooldownMenu = cd;
    [self addSubmenuTo:ai title:@"同指标冷却" menu:cd];
    _insightExplainItem = DeskAddAction(ai, @"解读当前状态…", self, @selector(explainCurrentState:));
    // 演示不需要 Key：syncModelsMenu 只置灰上面两项，这里保持可用。
    DeskAddAction(ai, @"演示：负载过高弹层（10 秒）", self, @selector(demoOverloadAlert:));
    DeskAddAction(ai, @"重置冷却", self, @selector(resetInsightCooldown:));
    [ai addItem:NSMenuItem.separatorItem];
    NSMenuItem *aiNote = [[NSMenuItem alloc] initWithTitle:@"没配 Key 时相关项置灰 · 失败静默 · 不阻塞卡片"
                                                     action:NULL keyEquivalent:@""];
    aiNote.enabled = NO;
    [ai addItem:aiNote];
    [self addSubmenuTo:mon title:@"AI 解读" menu:ai];

    [self addSubmenuTo:menu title:@"活动监视器 ACTIVITY（CPU · 内存 · 能耗 · 网络）" menu:mon];

    // ---- 组件 4：签到中心 CREDITS（五平台槽，LongCat 只读）----
    NSMenu *cred = [[NSMenu alloc] initWithTitle:@"签到中心 CREDITS"];
    _creditsStatusMenuItem = [[NSMenuItem alloc] initWithTitle:@"状态：—" action:NULL keyEquivalent:@""];
    _creditsStatusMenuItem.enabled = NO;
    [cred addItem:_creditsStatusMenuItem];
    DeskAddAction(cred, @"立即签到（全部平台）", self, @selector(checkInAllNow:));
    DeskAddAction(cred, @"立即检查（补签）", self, @selector(creditsCheckNowAll:));
    [cred addItem:NSMenuItem.separatorItem];

    // MiniMax：唯一已接入，浏览器独立 OAuth、自动续期
    NSMenu *mm = [[NSMenu alloc] initWithTitle:@"MiniMax"];
    _creditsMiniMaxInfoItem = [[NSMenuItem alloc] initWithTitle:@"余额 —" action:NULL keyEquivalent:@""];
    _creditsMiniMaxInfoItem.enabled = NO;
    [mm addItem:_creditsMiniMaxInfoItem];
    _creditsCheckInItem = DeskAddAction(mm, @"立即签到", self, @selector(checkInNow:));
    DeskAddAction(mm, @"立即刷新", self, @selector(refreshCreditsNow:));
    _creditsAuthItem = DeskAddAction(mm, @"重新授权…", self, @selector(reauthorizeCredits:));
    DeskAddAction(mm, @"打开 MiniMax Code 客户端", self, @selector(openMiniMaxApp:));
    DeskAddAction(mm, @"打开 MiniMax Code 网页版", self, @selector(openMiniMaxWeb:));
    _creditsMiniMaxMenuItem = [self addSubmenuTo:cred title:@"MiniMax · 未授权" menu:mm];

    // Trae：本机 storage.json 登录态，IDE 关闭时自动续期（开着让 IDE 自己续，不踢它）
    NSMenu *trae = [[NSMenu alloc] initWithTitle:@"Trae"];
    _creditsTraeInfoItem = [[NSMenuItem alloc] initWithTitle:@"余额 — · 登录态 —" action:NULL keyEquivalent:@""];
    _creditsTraeInfoItem.enabled = NO;
    [trae addItem:_creditsTraeInfoItem];
    _creditsTraeCheckInItem = DeskAddAction(trae, @"立即签到", self, @selector(traeCheckInNow:));
    DeskAddAction(trae, @"刷新额度", self, @selector(traeRefreshNow:));
    DeskAddAction(trae, @"从本机重新读取登录态", self, @selector(traeReloadCredentials:));
    DeskAddAction(trae, @"打开 Trae", self, @selector(openTraeApp:));
    NSMenuItem *traeHint = [[NSMenuItem alloc] initWithTitle:@"本机 storage.json · IDE 关闭时自动续期"
                                                     action:NULL keyEquivalent:@""];
    traeHint.enabled = NO;
    [trae addItem:traeHint];
    _creditsTraeMenuItem = [self addSubmenuTo:cred title:@"Trae · 读取中" menu:trae];

    // WorkBuddy：官方浏览器登录 + 每日签到（国内版有连签）
    NSMenu *wb = [[NSMenu alloc] initWithTitle:@"WorkBuddy"];
    _creditsWorkBuddyInfoItem = [[NSMenuItem alloc] initWithTitle:@"余额 — · 每日签到"
                                                          action:NULL keyEquivalent:@""];
    _creditsWorkBuddyInfoItem.enabled = NO;
    [wb addItem:_creditsWorkBuddyInfoItem];
    _creditsWorkBuddyLoginItem = DeskAddAction(wb, @"登录（浏览器）…", self, @selector(workbuddyLogin:));
    _creditsWorkBuddyCheckInItem = DeskAddAction(wb, @"立即签到", self, @selector(workbuddyCheckInNow:));
    DeskAddAction(wb, @"刷新额度", self, @selector(workbuddyRefreshNow:));
    DeskAddAction(wb, @"从本机导入明文登录态", self, @selector(workbuddyImportLocal:));
    DeskAddAction(wb, @"打开 WorkBuddy", self, @selector(openWorkbuddyApp:));
    NSMenuItem *wbHint = [[NSMenuItem alloc] initWithTitle:@"5.6.2+ 客户端登录态已加密，优先浏览器登录"
                                                   action:NULL keyEquivalent:@""];
    wbHint.enabled = NO;
    [wb addItem:wbHint];
    _creditsWorkBuddyMenuItem = [self addSubmenuTo:cred title:@"WorkBuddy · 读取中" menu:wb];

    // Qoder：PT → job token → 官方活动领取；国内版不需要设备风控
    NSMenu *qoder = [[NSMenu alloc] initWithTitle:@"Qoder"];
    _creditsQoderInfoItem = [[NSMenuItem alloc] initWithTitle:@"余额 — · 活动领取"
                                                       action:NULL keyEquivalent:@""];
    _creditsQoderInfoItem.enabled = NO;
    [qoder addItem:_creditsQoderInfoItem];
    _creditsQoderCheckInItem = DeskAddAction(qoder, @"立即领取", self, @selector(qoderCheckInNow:));
    DeskAddAction(qoder, @"刷新额度", self, @selector(qoderRefreshNow:));
    _creditsQoderTokenItem = DeskAddAction(qoder, @"设置 PT 令牌…", self, @selector(qoderSetToken:));
    DeskAddAction(qoder, @"打开 Qoder 客户端", self, @selector(openQoderApp:));
    DeskAddAction(qoder, @"打开 Qoder 用量页", self, @selector(openQoderUsage:));
    NSMenuItem *qHint = [[NSMenuItem alloc] initWithTitle:@"国内版无需设备 · 每天 10:00 刷新"
                                                  action:NULL keyEquivalent:@""];
    qHint.enabled = NO;
    [qoder addItem:qHint];
    _creditsQoderMenuItem = [self addSubmenuTo:cred title:@"Qoder · 读取中" menu:qoder];

    NSMenu *longcat = [[NSMenu alloc] initWithTitle:@"LongCat"];
    _creditsLongCatInfoItem = [[NSMenuItem alloc] initWithTitle:@"全部可用 — TOKEN"
                                                          action:NULL keyEquivalent:@""];
    _creditsLongCatInfoItem.enabled = NO;
    [longcat addItem:_creditsLongCatInfoItem];
    _creditsLongCatLoginItem = DeskAddAction(longcat, @"登录（浏览器）…", self, @selector(longcatLogin:));
    _creditsLongCatRefreshItem = DeskAddAction(longcat, @"刷新 Token 余量", self, @selector(longcatRefreshNow:));
    DeskAddAction(longcat, @"打开 LongCat 用量页", self, @selector(openLongCatUsage:));
    NSMenuItem *longCatHint = [[NSMenuItem alloc] initWithTitle:@"只读 Token 资源包 · 每 15 分钟刷新 · 不签到"
                                                          action:NULL keyEquivalent:@""];
    longCatHint.enabled = NO;
    [longcat addItem:longCatHint];
    _creditsLongCatMenuItem = [self addSubmenuTo:cred title:@"LongCat · 未登录" menu:longcat];

    [cred addItem:NSMenuItem.separatorItem];
    _creditsItem = DeskAddAction(cred, @"显示 / 隐藏", self, @selector(toggleCreditsHidden:));
    DeskAddAction(cred, @"恢复默认位置（左上）", self, @selector(resetCreditsPlace:));
    _creditsCenterMenuItem = [self addSubmenuTo:menu title:@"签到中心 CREDITS" menu:cred];
    DeskLog(@"签到菜单：MiniMax / Trae / WorkBuddy / Qoder 独立签到；LongCat 只读 Token 资源包，每 15 分钟刷新");

    NSMenu *pay = [[NSMenu alloc] initWithTitle:@"金钱计数器"];
    pay.autoenablesItems = NO;
    _payItem = DeskAddAction(pay, @"显示 / 隐藏", self, @selector(togglePayHidden:));
    DeskAddAction(pay, @"恢复默认位置（左下）", self, @selector(resetPayPlace:));
    _paySalaryItem = DeskAddAction(pay, @"设置月薪…", self, @selector(setPaySalary:));
    _paySalaryStatusItem = [[NSMenuItem alloc] initWithTitle:@"月薪基数：—" action:NULL keyEquivalent:@""];
    _paySalaryStatusItem.enabled = NO;
    [pay addItem:_paySalaryStatusItem];
    _payScheduleItem = DeskAddAction(pay, @"设置工作日作息…", self, @selector(setPaySchedule:));
    _payScheduleStatusItem = [[NSMenuItem alloc] initWithTitle:@"工作日作息：—" action:NULL keyEquivalent:@""];
    _payScheduleStatusItem.enabled = NO;
    [pay addItem:_payScheduleStatusItem];
    [pay addItem:NSMenuItem.separatorItem];
    _holidaySyncItem = DeskAddAction(pay, @"同步节假日日历（模型）", self, @selector(syncHolidays:));
    _holidayStatusItem = [[NSMenuItem alloc] initWithTitle:@"日历：—" action:NULL keyEquivalent:@""];
    _holidayStatusItem.enabled = NO;
    [pay addItem:_holidayStatusItem];
    [self addSubmenuTo:menu title:@"金钱计数器 PAY" menu:pay];

    // 磁盘空间：第五块组件。全盘扫描是分钟级的，所以扫描只在菜单里手动触发，
    // 卡面平时只刷新卷容量（10 秒一拍）。
    NSMenu *disk = [[NSMenu alloc] initWithTitle:@"磁盘空间"];
    disk.autoenablesItems = NO;
    _diskItem = DeskAddAction(disk, @"显示 / 隐藏", self, @selector(toggleDiskHidden:));
    DeskAddAction(disk, @"恢复默认位置（右上）", self, @selector(resetDiskPlace:));
    [disk addItem:NSMenuItem.separatorItem];
    _diskScanItem = DeskAddAction(disk, @"立即扫描（全盘，约 2–5 分钟）", self, @selector(diskScanNow:));
    DeskAddAction(disk, @"授予完全磁盘访问权限…", self, @selector(diskRequestFullDiskAccess:));
    _diskStatusItem = [[NSMenuItem alloc] initWithTitle:@"状态：还没扫过" action:NULL keyEquivalent:@""];
    _diskStatusItem.enabled = NO;
    [disk addItem:_diskStatusItem];
    [self addSubmenuTo:menu title:@"磁盘空间 DISK" menu:disk];

    [menu addItem:NSMenuItem.separatorItem];

    // ---- 全局 ----
    // 外观只有这一处入口（2026-11-19）：四块组件共用一档，选完全部即时生效。
    // 单块组件里不再挂「外观」子菜单，免得出现「单块换了、其他没换」的错位。
    [self addSubmenuTo:menu title:@"外观（四块组件统一）"
                  menu:(_styleMenu = [self styleMenuForAction:@selector(chooseStyle:)
                                                       title:@"统一外观"])];
    [menu addItem:NSMenuItem.separatorItem];
    // 一键全显/全隐放在全局组最上面：作用在四个组件上，不归任何单块组件的子菜单。
    // 两个动作分开摆，不用 toggle —— 半隐半显时「现在点会变成什么」不该让人猜。
    _hideAllItem = DeskAddAction(menu, @"全部隐藏（四块）", self, @selector(hideAllWidgets:));
    _showAllItem = DeskAddAction(menu, @"全部显示（四块）", self, @selector(showAllWidgets:));
    [menu addItem:NSMenuItem.separatorItem];
    _lockItem = DeskAddAction(menu, @"锁定位置（四块都不可拖动）", self, @selector(toggleLayoutLock:));
    [menu addItem:NSMenuItem.separatorItem];
    [self buildModelsMenu:menu];
    [menu addItem:NSMenuItem.separatorItem];
    DeskAddAction(menu, @"打开数据目录…", self, @selector(openDataDir:));
    NSMenuItem *quit = DeskAddAction(menu, @"退出 DeskBoard", self, @selector(quit:));
    quit.keyEquivalent = @"q";

    _statusItem.menu = menu;
    [self syncMenu];
    // 原生状态项交给系统菜单栏自己布局：不 setFrame、不改 level、不 orderFrontRegardless。
    // 这样图标自动跟随队列间距，也不会在切换应用时盖住别的图标。
    DeskLog(@"菜单栏项 可见=%d 宽度=%.0f 按钮=%@ 图标=%.0fx%.0f", _statusItem.isVisible,
            _statusItem.length, _statusItem.button ? @"有" : @"无",
            _statusItem.button.image.size.width, _statusItem.button.image.size.height);

    // 状态栏项的活体诊断：光看 isVisible 会被骗——菜单栏图标不显示时它照样返回 1。
    // 这里把「系统到底把这按钮摆在哪、画没画、有没有 alpha、有没有被别的窗口压住」逐项打出来。
    // 只有 DESKBOARD_STATUS_DIAG=1 时才开（5 秒一拍），产品路径不受影响。
    if (getenv("DESKBOARD_STATUS_DIAG")) {
        [NSTimer scheduledTimerWithTimeInterval:5.0 target:self selector:@selector(logStatusItemDiag)
                                       userInfo:nil repeats:YES];
        [self logStatusItemDiag];
    }
}

// 诊断专用：状态栏按钮的真实状态。isVisible=1 只能证明"项还在"，证明不了"用户看得见"。
- (void)logStatusItemDiag {
    NSStatusItem *it = _statusItem;
    if (!it) { DeskLog(@"状态栏诊断: 没有状态项"); return; }
    NSButton *b = it.button;
    NSView *bv = (NSView *)b;      // SDK 里 NSStatusItem.button 的 NSButton 只有前向声明，按 NSView 用
    NSWindow *w = b.window;
    NSPoint sp = w ? [w convertPointToScreen:[bv convertPoint:NSZeroPoint toView:nil]] : NSZeroPoint;
    NSRect f = w ? w.frame : NSZeroRect;
    NSImage *img = b.image;
    DeskLog(@"状态栏诊断: itemVisible=%d len=%.0f | btn hidden=%d alpha=%.2f enabled=%d img=%.0fx%.0f tmpl=%d"
            @" | win=%@ frame=(%.0f,%.0f %.0fx%.0f) vis=%d level=%ld onActiveSpace=%d occ=%ld"
            @" | 按钮屏幕坐标=(%.0f,%.0f) | app hidden=%d policy=%ld 屏数=%lu",
            it.isVisible ? 1 : 0, it.length,
            bv.isHidden ? 1 : 0, bv.alphaValue, b.isEnabled ? 1 : 0,
            img ? img.size.width : -1, img ? img.size.height : -1, img ? (img.isTemplate ? 1 : 0) : 0,
            w ? @"有" : @"无", f.origin.x, f.origin.y, f.size.width, f.size.height,
            w ? (w.isVisible ? 1 : 0) : 0, w ? (long)w.level : 0,
            w ? (w.isOnActiveSpace ? 1 : 0) : 0, w ? (long)w.occlusionState : 0,
            sp.x, sp.y, NSApp.isHidden ? 1 : 0, (long)NSApp.activationPolicy,
            (unsigned long)[NSScreen screens].count);
}

// ---- 模型配置（全局组）：菜单 + 动作 ----
// 不属于任何组件。交互沿用 Qoder PT 令牌那条路：NSAlert + 输入框，不新造窗口类型。
- (void)buildModelsMenu:(NSMenu *)menu {
    NSMenu *models = [[NSMenu alloc] initWithTitle:@"模型配置"];
    _modelDefaultInfoItem = [[NSMenuItem alloc] initWithTitle:@"当前默认：—" action:NULL keyEquivalent:@""];
    _modelDefaultInfoItem.enabled = NO;
    [models addItem:_modelDefaultInfoItem];
    [models addItem:NSMenuItem.separatorItem];

    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        NSString *name = DeskModelProviderName(p);
        NSMenu *sub = [[NSMenu alloc] initWithTitle:name];
        _modelKeyStatusItems[p] = [[NSMenuItem alloc] initWithTitle:@"Key：未设置" action:NULL keyEquivalent:@""];
        _modelKeyStatusItems[p].enabled = NO;
        [sub addItem:_modelKeyStatusItems[p]];
        _modelKeyItems[p] = DeskAddAction(sub, @"设置 API Key…", self, @selector(modelSetKey:));
        _modelKeyItems[p].tag = p;

        NSMenu *mm = [[NSMenu alloc] initWithTitle:@"模型"];
        NSArray<NSString *> *list = DeskModelProviderModels(p);
        for (NSInteger i = 0; i < (NSInteger)list.count; i++) {
            NSMenuItem *it = DeskAddAction(mm, list[i], self, @selector(modelChooseModel:));
            it.tag = p * 100 + i;
        }
        _modelModelMenus[p] = mm;
        [self addSubmenuTo:sub title:@"模型" menu:mm];

        if (p == DeskModelProviderMiniMax) {
            NSMenu *ep = [[NSMenu alloc] initWithTitle:@"接入点"];
            NSArray<NSString *> *urls = DeskModelProviderBaseURLs(p);
            for (NSInteger i = 0; i < (NSInteger)urls.count; i++) {
                NSMenuItem *it = DeskAddAction(ep, DeskModelBaseURLLabel(p, urls[i]),
                                               self, @selector(modelChooseEndpoint:));
                it.tag = i;
            }
            _modelEndpointMenu = ep;
            [self addSubmenuTo:sub title:@"接入点" menu:ep];
        }

        // 思考强度：两家都没有可调的推理深度旋钮（LongCat 的 thinking_budget 写死 65536，
        // MiniMax 不提供深度档位），所以只有「最大」一档 —— 如实反映厂商能力，不造假选项。
        NSMenu *th = [[NSMenu alloc] initWithTitle:@"思考强度"];
        _modelThinkingMenus[p] = th;
        [self addSubmenuTo:sub title:@"思考强度" menu:th];

        // 最大输出：按当前模型的上限给几档，默认就是上限那档。
        NSMenu *om = [[NSMenu alloc] initWithTitle:@"最大输出"];
        _modelOutputMenus[p] = om;
        [self addSubmenuTo:sub title:@"最大输出" menu:om];

        [sub addItem:NSMenuItem.separatorItem];
        _modelTestItems[p] = DeskAddAction(sub, @"测试连接", self, @selector(modelTest:));
        _modelTestItems[p].tag = p;
        _modelClearItems[p] = DeskAddAction(sub, @"清除配置…", self, @selector(modelClear:));
        _modelClearItems[p].tag = p;
        _modelProviderItems[p] = [self addSubmenuTo:models title:name menu:sub];
    }

    [models addItem:NSMenuItem.separatorItem];
    NSMenu *def = [[NSMenu alloc] initWithTitle:@"默认模型"];
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        NSMenuItem *it = DeskAddAction(def, DeskModelProviderName(p), self, @selector(modelChooseDefault:));
        it.tag = p;
    }
    _modelDefaultMenu = def;
    [self addSubmenuTo:models title:@"默认模型" menu:def];
    [models addItem:NSMenuItem.separatorItem];

    // AI 解读已移到「活动监视器 ACTIVITY」菜单（见 buildMonitorMenu），
    // 它是活动监视器的功能，不是模型的设置。syncModelsMenu 仍按 ivar 置灰。

    [models addItem:NSMenuItem.separatorItem];
    NSMenuItem *note = [[NSMenuItem alloc] initWithTitle:@"密钥只存本机 models.json · 0600"
                                                  action:NULL keyEquivalent:@""];
    note.enabled = NO;
    [models addItem:note];
    _modelsMenuItem = [self addSubmenuTo:menu title:@"模型配置 MODELS" menu:models];
    [self syncModelsMenu];
}

- (void)syncModelsMenu {
    if (!_modelConfig || !_modelsMenuItem) return;
    DeskModelRoute *active = _modelConfig.activeRoute;
    if (_insightToggleItem) {
        // 没配 Key 时整组置灰：没有能问的模型，按钮留着只会让人点了没反应。
        BOOL has = active != nil;
        _insightToggleItem.enabled = has;
        _insightToggleItem.state = _insightEnabled ? NSControlStateValueOn : NSControlStateValueOff;
        _insightExplainItem.enabled = has;
        for (NSMenuItem *it in _insightCooldownMenu.itemArray) {
            it.state = fabs(it.tag * 60.0 - _insightCooldown) < 1.0
                ? NSControlStateValueOn : NSControlStateValueOff;
        }
    }
    _modelDefaultInfoItem.title = active
        ? [NSString stringWithFormat:@"当前默认：%@ · %@", active.providerName, active.model]
        : @"当前默认：—（未配置 Key）";
    for (DeskModelProvider p = 0; p < DeskModelProviderCount(); p++) {
        BOOL has = [_modelConfig hasKeyForProvider:p];
        _modelProviderItems[p].title = [NSString stringWithFormat:@"%@ · %@",
                                        DeskModelProviderName(p), has ? @"已配置" : @"未配置"];
        _modelKeyStatusItems[p].title = has
            ? [NSString stringWithFormat:@"Key：%@", [_modelConfig maskedKeyForProvider:p]]
            : @"Key：未设置";
        _modelKeyItems[p].title = has ? @"更换 API Key…" : @"设置 API Key…";
        _modelTestItems[p].enabled = has;
        _modelClearItems[p].enabled = has;
        NSString *curModel = [_modelConfig modelForProvider:p];
        for (NSMenuItem *it in _modelModelMenus[p].itemArray) {
            it.state = [it.title isEqualToString:curModel] ? NSControlStateValueOn : NSControlStateValueOff;
        }
        [self rebuildModelPowerMenus:p model:curModel];
    }
    NSString *curURL = [_modelConfig baseURLForProvider:DeskModelProviderMiniMax];
    NSArray<NSString *> *urls = DeskModelProviderBaseURLs(DeskModelProviderMiniMax);
    for (NSMenuItem *it in _modelEndpointMenu.itemArray) {
        it.state = [urls[it.tag] isEqualToString:curURL] ? NSControlStateValueOn : NSControlStateValueOff;
    }
    for (NSMenuItem *it in _modelDefaultMenu.itemArray) {
        DeskModelProvider p = (DeskModelProvider)it.tag;
        it.title = [NSString stringWithFormat:@"%@ · %@",
                    DeskModelProviderName(p), [_modelConfig modelForProvider:p]];
        it.state = p == _modelConfig.defaultProvider ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)modelOpenKeyPage:(id)sender {
    NSURL *u = [NSURL URLWithString:DeskModelProviderKeyPageURL((DeskModelProvider)[sender tag])];
    if (u) [[NSWorkspace sharedWorkspace] openURL:u];
}

// 思考强度 / 最大输出两个子菜单跟着当前模型重建 —— 上限是模型的属性，
// 换模型（M3 ↔ M3.1-Flash ↔ LongCat-2.5）后档位不一样。
- (void)rebuildModelPowerMenus:(DeskModelProvider)p model:(NSString *)model {
    NSArray<NSNumber *> *tLevels = DeskModelProviderThinkingLevels(p, model);
    if (![tLevels isEqualToArray:_modelThinkingLevels[p]]) {
        _modelThinkingLevels[p] = tLevels;
        [_modelThinkingMenus[p] removeAllItems];
        for (NSInteger i = 0; i < (NSInteger)tLevels.count; i++) {
            DeskModelThinking lv = (DeskModelThinking)tLevels[i].integerValue;
            NSMenuItem *it = DeskAddAction(_modelThinkingMenus[p],
                                           DeskModelThinkingLevelLabel(p, model, lv),
                                           self, @selector(modelChooseThinking:));
            it.tag = p * 100 + i;
        }
    }
    NSArray<NSNumber *> *oLevels = DeskModelProviderOutputLevels(p, model);
    if (![oLevels isEqualToArray:_modelOutputLevels[p]]) {
        _modelOutputLevels[p] = oLevels;
        [_modelOutputMenus[p] removeAllItems];
        for (NSInteger i = 0; i < (NSInteger)oLevels.count; i++) {
            NSMenuItem *it = DeskAddAction(_modelOutputMenus[p],
                                           [NSString stringWithFormat:@"%ld", (long)oLevels[i].integerValue],
                                           self, @selector(modelChooseOutput:));
            it.tag = p * 100 + i;
        }
    }
    // 勾选当前值
    DeskModelThinking curT = [_modelConfig thinkingForProvider:p];
    for (NSMenuItem *it in _modelThinkingMenus[p].itemArray) {
        DeskModelThinking lv = (DeskModelThinking)[tLevels[it.tag % 100] integerValue];
        it.state = lv == curT ? NSControlStateValueOn : NSControlStateValueOff;
    }
    NSInteger curO = [_modelConfig maxOutputTokensForProvider:p];
    for (NSMenuItem *it in _modelOutputMenus[p].itemArray) {
        NSInteger v = [oLevels[it.tag % 100] integerValue];
        it.state = v == curO ? NSControlStateValueOn : NSControlStateValueOff;
    }
}

- (void)modelChooseThinking:(id)sender {
    NSInteger tag = [sender tag];
    DeskModelProvider p = (DeskModelProvider)(tag / 100);
    NSInteger i = tag % 100;
    NSArray<NSNumber *> *levels = DeskModelProviderThinkingLevels(p, [_modelConfig modelForProvider:p]);
    if (i < 0 || i >= (NSInteger)levels.count) return;
    if (![_modelConfig setThinking:(DeskModelThinking)levels[i].integerValue forProvider:p]) return;
    [self syncMenu];
    DeskLog(@"模型配置 %@ 思考强度：%@", DeskModelProviderName(p),
            DeskModelThinkingLevelLabel(p, [_modelConfig modelForProvider:p],
                                        (DeskModelThinking)levels[i].integerValue));
}

- (void)modelChooseOutput:(id)sender {
    NSInteger tag = [sender tag];
    DeskModelProvider p = (DeskModelProvider)(tag / 100);
    NSInteger i = tag % 100;
    NSArray<NSNumber *> *levels = DeskModelProviderOutputLevels(p, [_modelConfig modelForProvider:p]);
    if (i < 0 || i >= (NSInteger)levels.count) return;
    if (![_modelConfig setMaxOutputTokens:levels[i].integerValue forProvider:p]) return;
    [self syncMenu];
    DeskLog(@"模型配置 %@ 最大输出：%ld tokens", DeskModelProviderName(p),
            (long)levels[i].integerValue);
}

// alert 与自检共用的写入口：校验 + 落盘 + 刷菜单 + 日志（只打掩码，完整 Key 永不进日志）
- (BOOL)applyModelKey:(NSString *)key provider:(DeskModelProvider)p
                error:(NSError *_Nullable *_Nullable)err {
    if (![_modelConfig setApiKey:key forProvider:p error:err]) {
        DeskLog(@"模型配置 %@ Key 未保存：%@", DeskModelProviderName(p),
                (err && *err) ? (*err).localizedDescription : @"未知原因");
        return NO;
    }
    DeskLog(@"模型配置 %@ API Key 已保存（%@）", DeskModelProviderName(p),
            [_modelConfig maskedKeyForProvider:p]);
    [self syncMenu];
    return YES;
}

- (void)modelSetKey:(id)sender {
    DeskModelProvider p = (DeskModelProvider)[sender tag];
    NSString *name = DeskModelProviderName(p);
    BOOL has = [_modelConfig hasKeyForProvider:p];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"%@ %@ API Key", has ? @"更换" : @"设置", name];
    alert.informativeText = [NSString stringWithFormat:
        @"到 %@。\nKey 只保存在本机 DeskBoard/Models/models.json（0600），不写日志、不进 plist。",
        DeskModelProviderKeyHint(p)];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 420, 24)];
    field.placeholderString = has
        ? [NSString stringWithFormat:@"当前：%@，输入新 Key 替换", [_modelConfig maskedKeyForProvider:p]]
        : @"粘贴 API Key";
    // NSAlert 不给 accessoryView 做自动布局：用定帧容器，别用 NSStackView（会塌成零高）
    NSView *acc = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 420, 56)];
    field.frame = NSMakeRect(0, 32, 420, 24);
    [acc addSubview:field];
    // 链接按钮：点了开浏览器申请页，不结束模态
    NSButton *link = [NSButton buttonWithTitle:@"获取 API Key ↗" target:self
                                        action:@selector(modelOpenKeyPage:)];
    link.bordered = NO;
    link.tag = p;
    link.font = [NSFont systemFontOfSize:11];
    link.contentTintColor = NSColor.linkColor;
    [link sizeToFit];
    link.frame = NSMakeRect(0, 2, link.frame.size.width, link.frame.size.height);
    [acc addSubview:link];
    alert.accessoryView = acc;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSError *err = nil;
    if (![self applyModelKey:field.stringValue provider:p error:&err]) {
        NSAlert *bad = [[NSAlert alloc] init];
        bad.messageText = @"Key 未保存";
        bad.informativeText = err.localizedDescription ?: @"未知原因";
        [bad addButtonWithTitle:@"好"];
        [bad runModal];
    }
}

- (void)modelChooseModel:(id)sender {
    NSInteger tag = [sender tag];
    DeskModelProvider p = (DeskModelProvider)(tag / 100);
    NSInteger i = tag % 100;
    NSArray<NSString *> *list = DeskModelProviderModels(p);
    if (i < 0 || i >= (NSInteger)list.count) return;
    [_modelConfig setModel:list[i] forProvider:p];
    [self syncMenu];
    DeskLog(@"模型配置 %@ 模型：%@", DeskModelProviderName(p), list[i]);
}

- (void)modelChooseEndpoint:(id)sender {
    NSArray<NSString *> *urls = DeskModelProviderBaseURLs(DeskModelProviderMiniMax);
    NSInteger i = [sender tag];
    if (i < 0 || i >= (NSInteger)urls.count) return;
    [_modelConfig setBaseURL:urls[i] forProvider:DeskModelProviderMiniMax];
    [self syncMenu];
    DeskLog(@"模型配置 MiniMax 接入点：%@", DeskModelBaseURLLabel(DeskModelProviderMiniMax, urls[i]));
}

- (void)modelChooseDefault:(id)sender {
    DeskModelProvider p = (DeskModelProvider)[sender tag];
    [_modelConfig setDefaultProvider:p];
    [self syncMenu];
    DeskLog(@"模型配置 默认模型：%@ · %@", DeskModelProviderName(p), [_modelConfig modelForProvider:p]);
}

- (void)modelTest:(id)sender {
    DeskModelProvider p = (DeskModelProvider)[sender tag];
    DeskModelRoute *route = [_modelConfig routeForProvider:p];
    if (!route) return;   // 无 Key 时菜单已置灰，这里是双保险
    DeskLog(@"模型配置 测试 %@ · %@", route.providerName, route.model);
    [DeskModelClient testRoute:route completion:^(BOOL ok, NSString *detail, NSError *err) {
        NSAlert *a = [[NSAlert alloc] init];
        a.messageText = ok ? @"连接成功" : @"连接失败";
        a.informativeText = ok
            ? [NSString stringWithFormat:@"%@\n%@", route.providerName, detail]
            : [NSString stringWithFormat:@"%@\n%@", route.providerName,
               err.localizedDescription ?: @"未知原因"];
        [a addButtonWithTitle:@"好"];
        [a runModal];
        DeskLog(@"模型配置 测试 %@：%@", route.providerName,
                ok ? detail : (err.localizedDescription ?: @"失败"));
    }];
}

- (void)modelClear:(id)sender {
    DeskModelProvider p = (DeskModelProvider)[sender tag];
    NSString *name = DeskModelProviderName(p);
    NSAlert *a = [[NSAlert alloc] init];
    a.messageText = [NSString stringWithFormat:@"清除 %@ 配置？", name];
    a.informativeText = p == DeskModelProviderMiniMax
        ? @"将删除本机保存的 API Key，模型与接入点回预设默认。\n不影响签到中心的 MiniMax 授权（那是另一套 OAuth）。"
        : @"将删除本机保存的 API Key，模型与接入点回预设默认。";
    [a addButtonWithTitle:@"取消"];
    [a addButtonWithTitle:@"清除"];
    if ([a runModal] != NSAlertSecondButtonReturn) return;
    [_modelConfig clearProvider:p];
    [self syncMenu];
    DeskLog(@"模型配置 %@ 已清除", name);
}

// 自检 8：模型配置菜单。临时目录里的假 Key 走一遍真实动作路径（不碰用户存档），
// 逐步 dump 菜单树；最后把真实菜单弹出来几秒并截屏，拿渲染证据。
- (void)dumpMenu:(NSMenu *)menu into:(NSMutableString *)out indent:(NSInteger)indent {
    for (NSMenuItem *it in menu.itemArray) {
        if (it.separatorItem) {
            for (NSInteger i = 0; i < indent; i++) [out appendString:@"  "];
            [out appendString:@"----\n"];
            continue;
        }
        for (NSInteger i = 0; i < indent; i++) [out appendString:@"  "];
        [out appendFormat:@"%@%@%@\n", it.title,
         it.state == NSControlStateValueOn ? @" ✓" : @"",
         it.enabled ? @"" : @"（置灰）"];
        if (it.submenu) [self dumpMenu:it.submenu into:out indent:indent + 1];
    }
}

- (void)dumpModelsMenuStage:(NSString *)stage {
    NSMutableString *out = [NSMutableString stringWithFormat:@"自检 模型配置菜单 [%@]\n", stage];
    [self dumpMenu:_modelsMenuItem.submenu into:out indent:1];
    DeskLog(@"%@", out);
}

// 把本 App 最前面的够大窗口号打进日志（菜单/对话框都在最前），
// 外部用 screencapture -o -x -l<号> 逐窗抓像素。别用 CGWindowListCreateImage：
// 新签名的二进制上会触发系统「屏幕录制授权」弹窗，把自检界面卡住。
- (void)logFrontWindowIDForTag:(NSString *)tag {
    CFArrayRef list = CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID);
    pid_t me = getpid();
    for (CFIndex i = 0; i < CFArrayGetCount(list); i++) {
        CFDictionaryRef d = CFArrayGetValueAtIndex(list, i);
        CFNumberRef pidRef = CFDictionaryGetValue(d, kCGWindowOwnerPID);
        int owner = 0;
        if (pidRef) CFNumberGetValue(pidRef, kCFNumberIntType, &owner);
        if (owner != me) continue;
        NSDictionary *b = (__bridge NSDictionary *)CFDictionaryGetValue(d, kCGWindowBounds);
        CGRect r = CGRectZero;
        CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)b, &r);
        if (r.size.width < 100) continue;
        CFNumberRef numRef = CFDictionaryGetValue(d, kCGWindowNumber);
        int wid = 0;
        if (numRef) CFNumberGetValue(numRef, kCFNumberIntType, &wid);
        DeskLog(@"自检 %@ 窗口号 %d bounds=(%.0f,%.0f %.0fx%.0f)（外部逐窗抓）", tag, wid,
                r.origin.x, r.origin.y, r.size.width, r.size.height);
        break;   // 窗口表是从前到后，第一个够大的就是弹出的那个
    }
    CFRelease(list);
}

- (void)selfTestModelsMenu {
    DeskModelConfig *real = _modelConfig;
    NSString *tmp = [NSTemporaryDirectory() stringByAppendingPathComponent:@"deskboard-models-selftest"];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    DeskModelConfig *cfg = [[DeskModelConfig alloc] initWithPath:
        [tmp stringByAppendingPathComponent:@"models.json"]];
    [cfg load];
    _modelConfig = cfg;
    [self syncMenu];
    [self dumpModelsMenuStage:@"初始（临时配置，无 Key）"];

    NSError *err = nil;
    [self applyModelKey:@"eyJhbGciOiJSUzI1NiJ9.selftest-dummy-0000000000009v2A"
               provider:DeskModelProviderMiniMax error:&err];
    [self dumpModelsMenuStage:@"设置 MiniMax Key 后"];
    NSMenuItem *sender = [NSMenuItem new];
    sender.tag = DeskModelProviderMiniMax * 100 + 1;
    [self modelChooseModel:sender];
    sender.tag = 1;
    [self modelChooseEndpoint:sender];
    [self dumpModelsMenuStage:@"切 M3.1-Flash + 国际接入点后"];
    sender.tag = DeskModelProviderLongCat;
    [self modelChooseDefault:sender];
    DeskLog(@"自检 模型配置 默认切 LongCat（无 Key）：activeRoute=%@（期望 nil）",
            _modelConfig.activeRoute ? @"非 nil ✗" : @"nil ✓");
    sender.tag = DeskModelProviderMiniMax;
    [self modelChooseDefault:sender];
    DeskLog(@"自检 模型配置 默认切回 MiniMax：activeRoute=%@ · %@（期望非 nil）",
            _modelConfig.activeRoute.providerName ?: @"nil",
            _modelConfig.activeRoute.model ?: @"-");
    [_modelConfig clearProvider:DeskModelProviderMiniMax];
    [self syncMenu];
    [self dumpModelsMenuStage:@"清除 MiniMax 后"];

    _modelConfig = real;
    [self syncMenu];
    [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];
    [self dumpModelsMenuStage:@"还原用户配置后"];

    // 弹出真实菜单：popUp 是模态跟踪循环。实测主队列在跟踪期间不排水，
    // 但 common modes 的 NSTimer 照走 —— 截屏和关菜单都挂 timer，别用 dispatch_after。
    NSTimer *cap = [NSTimer timerWithTimeInterval:1.5 target:self
        selector:@selector(selfTestMenuCapture:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:cap forMode:NSRunLoopCommonModes];
    NSTimer *close = [NSTimer timerWithTimeInterval:3.5 target:self
        selector:@selector(selfTestMenuClose:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:close forMode:NSRunLoopCommonModes];
    NSScreen *scr = NSScreen.mainScreen ?: NSScreen.screens.firstObject;
    NSPoint pt = NSMakePoint(120, scr.frame.size.height - 120);
    DeskLog(@"自检 模型配置 弹出菜单截屏（3.5 秒后自动关闭）");
    [_modelsMenuItem.submenu popUpMenuPositioningItem:nil atLocation:pt inView:nil];
    DeskLog(@"自检 模型配置菜单自检完成");

    // 接着验「设置 API Key」对话框的实际渲染：弹出后 1.5s 截屏、3s 强制关闭（不保存）。
    // abortModal 让 runModal 以非 FirstButton 返回，modelSetKey 直接 return。
    NSTimer *cap2 = [NSTimer timerWithTimeInterval:1.5 target:self
        selector:@selector(selfTestKeyDialogCapture:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:cap2 forMode:NSRunLoopCommonModes];
    NSTimer *abort = [NSTimer timerWithTimeInterval:6.0 target:self
        selector:@selector(selfTestAbortModal:) userInfo:nil repeats:NO];
    [[NSRunLoop mainRunLoop] addTimer:abort forMode:NSRunLoopCommonModes];
    NSMenuItem *keyItem = [NSMenuItem new];
    keyItem.tag = DeskModelProviderMiniMax;
    DeskLog(@"自检 模型配置 弹出设置 Key 对话框（1.5 秒报窗口号，6 秒后自动关闭，不保存）");
    [self modelSetKey:keyItem];
    DeskLog(@"自检 模型配置 Key 对话框自检完成");
}

- (void)selfTestKeyDialogCapture:(NSTimer *)t {
    [self logFrontWindowIDForTag:@"Key 对话框"];
}

- (void)selfTestAbortModal:(NSTimer *)t {
    [NSApp abortModal];
}

- (void)selfTestMenuCapture:(NSTimer *)t {
    [self logFrontWindowIDForTag:@"模型配置菜单"];
}

- (void)selfTestMenuClose:(NSTimer *)t {
    [_modelsMenuItem.submenu cancelTracking];
}

- (void)syncMenu {
    // 一键项跟着四块实时走：已经全隐/全显就把对应那项置灰。单块 setter 都会调 syncMenu，
    // 所以用户单独显示/隐藏任意一块后，这两项的可用性会自动改回来，不需要另记一个全局状态。
    BOOL allHidden = _monitorHidden && _creditsHidden && _payHidden && _diskHidden;
    BOOL allShown = !_monitorHidden && !_creditsHidden && !_payHidden && !_diskHidden;
    _statusItem.button.appearsDisabled = allHidden;
    _hideAllItem.enabled = !allHidden;
    _showAllItem.enabled = !allShown;
    for (NSMenuItem *it in _styleMenu.itemArray) {
        it.state = it.tag == _style ? NSControlStateValueOn : NSControlStateValueOff;
    }
    _lockItem.state = _layoutLocked ? NSControlStateValueOn : NSControlStateValueOff;
    _lockItem.title = _layoutLocked ? @"锁定位置（已锁：四块都不能拖）"
                                    : @"锁定位置（四块都能拖）";
    _monitorItem.state = _monitorHidden ? NSControlStateValueOff : NSControlStateValueOn;
    _monitorCompactItem.state = _monitorCompact ? NSControlStateValueOn : NSControlStateValueOff;
    _monitorVerticalItem.state = _monitorVertical ? NSControlStateValueOn : NSControlStateValueOff;
    _monitorGPUItem.state = _monitorShowGPU ? NSControlStateValueOn : NSControlStateValueOff;
    _monitorEditItem.state = _monitorEditing ? NSControlStateValueOn : NSControlStateValueOff;
    if (_monitorCornerMenu) {
        NSInteger cur = [_monitorPlaces placeForScreen:NSScreen.mainScreen ?: NSScreen.screens.firstObject].corner;
        for (NSMenuItem *it in _monitorCornerMenu.itemArray) {
            it.state = it.tag == cur ? NSControlStateValueOn : NSControlStateValueOff;
        }
    }
    _creditsItem.state = _creditsHidden ? NSControlStateValueOff : NSControlStateValueOn;
    _payItem.state = _payHidden ? NSControlStateValueOff : NSControlStateValueOn;
    _paySalaryStatusItem.title = [NSString stringWithFormat:@"月薪基数：¥ %@", DeskPayMoneyText(_paySalary)];
    _payScheduleStatusItem.title = [NSString stringWithFormat:@"工作日作息：%@",
                                    DeskPayScheduleSummaryText(_paySchedule)];
    _holidayStatusItem.title = [self holidayStatusText];
    _holidaySyncItem.enabled = !_holidaySync.isSyncing;
    if (_credits) {
        DeskCreditsCenterSnapshot *cc = _creditsCenter
            ?: [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                       trae:_trae.snapshot
                                                      qoder:_qoder.snapshot
                                                  workbuddy:_workbuddy.snapshot
                                                          longcat:_longcat.snapshot];
        DeskCreditsSnapshot *cs = _credits.snapshot;
        _creditsCenterMenuItem.title = [NSString stringWithFormat:@"签到中心 CREDITS（%ld/5 已接入）",
                                        (long)cc.connectedCount];
        _creditsStatusMenuItem.title = [NSString stringWithFormat:@"状态：%@",
                                        [self creditsSummaryTextForCenter:cc]];
        _creditsMiniMaxMenuItem.title = [NSString stringWithFormat:@"MiniMax · %@",
                                         [self creditsMiniMaxHeadline]];
        _creditsTraeMenuItem.title = [self creditsMenuTitleForSlot:
                                      [cc slotForPlatform:DeskCreditsPlatformTrae]];
        DeskTraeSnapshot *tr = _trae.snapshot;
        NSString *traeBal = tr.balance >= 0
            ? [NSString stringWithFormat:@"余额 %@ 积分", DeskCreditsFormatPoints(tr.balance)]
            : @"余额 —";
        NSString *traeLife = tr.tokenExpiresAt > 0
            ? [NSString stringWithFormat:@"登录态 %.0f 天", MAX(0.0, tr.loginDays)]
            : @"登录态 —";
        _creditsTraeInfoItem.title = [NSString stringWithFormat:@"%@ · %@", traeBal, traeLife];
        _creditsTraeCheckInItem.title = tr.checkedIn ? @"立即签到（今日已签）" : @"立即签到";
        _creditsTraeCheckInItem.enabled = tr.connected
            && tr.phase != DeskTraePhaseNeedsAuth && tr.hasStatus && tr.enabled
            && !tr.checkedIn && !tr.claiming;
        _creditsWorkBuddyMenuItem.title = [self creditsMenuTitleForSlot:
                                           [cc slotForPlatform:DeskCreditsPlatformWorkBuddy]];
        DeskWorkbuddySnapshot *wr = _workbuddy.snapshot;
        NSString *wBal = wr.balance >= 0
            ? [NSString stringWithFormat:@"余额 %@ 积分", DeskCreditsFormatPoints(wr.balance)]
            : @"余额 —";
        NSString *wState = wr.checkedIn ? @"今日已签"
            : (wr.hasStatus && wr.activityEnabled ? @"今日待签"
               : (wr.hasStatus ? @"无签到活动" : @"未同步"));
        if (!wr.hasToken) wState = @"未登录";
        else if (wr.tokenExpired) wState = @"登录过期";
        _creditsWorkBuddyInfoItem.title = [NSString stringWithFormat:@"%@ · %@ · 连签 %.0f 天",
                                           wBal, wState, wr.streakDays];
        _creditsWorkBuddyCheckInItem.title = wr.checkedIn ? @"立即签到（今日已签）" : @"立即签到";
        _creditsWorkBuddyCheckInItem.enabled = wr.hasToken && !wr.tokenExpired
            && wr.hasStatus && wr.activityEnabled && !wr.checkedIn && !wr.claiming;
        _creditsWorkBuddyLoginItem.title = wr.hasToken ? @"重新登录（浏览器）…" : @"登录（浏览器）…";
        _creditsWorkBuddyLoginItem.enabled = !wr.authorizing;
        _creditsQoderMenuItem.title = [self creditsMenuTitleForSlot:
                                       [cc slotForPlatform:DeskCreditsPlatformQoder]];
        DeskQoderSnapshot *qr = _qoder.snapshot;
        NSString *qBal = qr.balance >= 0
            ? [NSString stringWithFormat:@"余额 %@ Credits", DeskCreditsFormatPoints(qr.balance)]
            : @"余额 —";
        NSString *qState = qr.claimed ? @"本窗口已领"
            : (qr.claimable ? @"待领" : (qr.hasStatus ? @"无活动" : @"未同步"));
        if (!qr.hasToken) qState = @"未设置 PT";
        else if (qr.tokenInvalid) qState = @"PT 失效";
        _creditsQoderInfoItem.title = [NSString stringWithFormat:@"%@ · %@", qBal, qState];
        _creditsQoderCheckInItem.title = qr.claimed ? @"立即领取（本窗口已领）" : @"立即领取";
        _creditsQoderCheckInItem.enabled = qr.hasToken && !qr.tokenInvalid
            && qr.claimable && !qr.claiming;
        _creditsQoderTokenItem.title = qr.hasToken ? @"更换 PT 令牌…" : @"设置 PT 令牌…";
        _creditsLongCatMenuItem.title = [self creditsMenuTitleForSlot:
                                         [cc slotForPlatform:DeskCreditsPlatformLongCat]];
        DeskLongCatSnapshot *lr = _longcat.snapshot;
        _creditsLongCatInfoItem.title = [NSString stringWithFormat:@"全部可用 %@ TOKEN · %@",
            DeskLongCatFormatTokens(lr.balance), lr.balance >= 0 ? @"资源包余量" : @"未同步"];
        _creditsLongCatLoginItem.title = lr.authorizing ? @"等待网页登录…"
            : (lr.hasSession ? @"重新登录（浏览器）…" : @"登录（浏览器）…");
        _creditsLongCatLoginItem.enabled = !lr.authorizing;
        _creditsLongCatRefreshItem.enabled = lr.hasSession && !lr.refreshing;
        NSString *bal = cs.authorized
            ? [NSString stringWithFormat:@"余额 %@ 积分", DeskCreditsFormatPoints(cs.balance)]
            : @"余额 —";
        _creditsMiniMaxInfoItem.title = [NSString stringWithFormat:@"%@ · %@", bal,
                                         DeskCreditsCycleText(cs)];
        _creditsCheckInItem.title = cs.todayChecked ? @"立即签到（今日已签）" : @"立即签到";
        _creditsCheckInItem.enabled = cs.authorized && !cs.needsAuth
            && !cs.todayChecked && !cs.claiming && !cs.authorizing;
        _creditsAuthItem.title = cs.authorizing ? @"等待浏览器授权…" : @"重新授权…";
        _creditsAuthItem.enabled = !cs.authorizing;
    }
    [self syncModelsMenu];
}

- (void)chooseStyle:(id)sender {
    NSInteger st = MIN(MAX([sender tag], 0), (NSInteger)DeskStyleMacGlass);
    if (st == _style) { [self syncMenu]; return; }
    _style = st;
    // 活动监视器 / 签到 / 金钱 / 磁盘：原地换档 + 重算窗影，不重建窗口，拖过的摆位不受影响
    for (NSWindow *w in _monitorWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]]) ((DeskMonitorView *)v).style = (DeskStyle)_style;
    }
    [self applyMonitorShadow];
    for (NSWindow *w in _creditsWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCreditsView class]]) ((DeskCreditsView *)v).style = (DeskStyle)_style;
        w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    }
    for (NSWindow *w in _payWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskPayView class]]) ((DeskPayView *)v).style = (DeskStyle)_style;
        w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    }
    for (NSWindow *w in _diskWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskDiskView class]]) ((DeskDiskView *)v).style = (DeskStyle)_style;
        w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    }
    // 浮层本身不随外观换材质，只保证换完仍压在卡片之上
    if (_payHoverWindow.isVisible) [_payHoverWindow orderFrontRegardless];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"统一外观改为 %ld（四块组件一起切）", (long)_style);
}

// 一键全显/全隐：四块的状态先一次性改完，再统一落一次窗口显示。
// 不能连着调四个单块 setter —— 中间态会被 3s 的「同层顶回」定时器看到，
// 已经 orderOut 的窗口又被顶回来，看起来就是"隐藏了一半"。
// 四块当前状态对应的窗口显示，唯一出口（自检恢复初始状态也走这里）

#pragma mark - 磁盘空间（第五块组件）

// 打开系统设置 → 隐私与安全性 → 完全磁盘访问权限。
// 授权后 TCC 那一类路径就能统计到（实测 ~/Documents、~/Downloads 等）；
// SIP 保护的那部分（/private/var/folders、TCC 库、.Spotlight-V100）仍然读不到，
// 所以卡面上不会说「授权后全都能看到」。
- (void)openFullDiskAccessSettings {
    NSString *url = @"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles";
    NSURL *u = [NSURL URLWithString:url];
    if (u && [[NSWorkspace sharedWorkspace] openURL:u]) {
        DeskLog(@"磁盘空间：已打开系统设置的「完全磁盘访问权限」页");
    } else {
        DeskLog(@"磁盘空间：打不开完全磁盘访问权限设置页");
    }
}

// 磁盘块的目录：扫描快照、判定缓存、基线快照都放这儿。
// 磁盘块的准备：建分类器、读上次快照当基线。
// 基线来自磁盘上的 snapshot.json —— 重启 App 也能接着比「最近多了什么」。
- (void)prepareDisk {
    _diskAI = [[DeskDiskAI alloc] initWithConfig:_modelConfig];
    _diskAI.cacheDirectory = [self diskDir];
    _diskAI.onLog = ^(NSString *m) {
        dispatch_async(dispatch_get_main_queue(), ^{
            DeskLog(@"磁盘分类 %@", m);
        });
    };
    [_diskAI loadCache];
    _diskModel = [[DeskDiskViewModel alloc] init];
    DeskDiskSnapshot *last = DeskDiskReadSnapshot([self diskSnapshotPath]);
    if (!last) {
        // 第一次用：卡片不能是空壳。启动后自动扫一次，之后都由用户手动触发。
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4.0 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            DeskLog(@"磁盘空间：首次运行，自动扫描一次");
            [self startDiskScan];
        });
    }
    if (last) {
        _diskLastSnapshot = last;
        _diskBaselineLabel = [self diskTimeLabel:last.scannedAt];
        _diskModel.statusText = [NSString stringWithFormat:@"上次扫描 %@", _diskBaselineLabel];
        _diskModel.scanned = YES;
        _diskModel.restrictedCount = last.restrictedCount;
        // 判定也一起从缓存恢复：光有快照没有档位，卡面还是空的。
        // （缓存键含体积桶，目录没变就命中；变了就等下次扫描重新问模型。）
        NSArray<DeskDiskCandidate *> *cands = [self diskCandidatesFromSnapshot:last];
        NSArray<DeskDiskVerdict *> *verdicts = [_diskAI cachedVerdictsForCandidates:cands];
        if (verdicts.count) {
            _diskModel.verdicts = [self orderVerdicts:verdicts];
            _diskModel.summary = [self diskSummaryForVerdicts:_diskModel.verdicts];
        }
        // 基线快照在磁盘上：重启也能接着算「最近多了什么」
        DeskDiskSnapshot *baseline = DeskDiskReadSnapshot([self diskBaselinePath]);
        if (baseline) {
            _diskModel.growthVerdicts = [self diskGrowthRowsFrom:baseline
                                                       snapshot:last verdicts:verdicts];
            _diskModel.deltaBytes = [self diskNetDeltaFrom:baseline snapshot:last];
            _diskModel.deltaLabel = _diskModel.deltaBytes != 0
                ? [NSString stringWithFormat:@"较上次 %@", DeskDiskFormatDelta(_diskModel.deltaBytes)]
                : @"";
            _diskModel.growthSummary = [NSString stringWithFormat:@"比上次多出 %@。",
                                        DeskDiskFormatBytes(fabs(_diskModel.deltaBytes))];
        }
        DeskLog(@"磁盘空间：读到上次快照（%lu 条，%@），恢复判定 %lu 条",
                (unsigned long)last.items.count, _diskBaselineLabel, (unsigned long)verdicts.count);
        // 判定不全（上次分类被打断）就只补分类，不再重扫全盘：
        // 快照里已经有每个条目的体积，缺的只是档位和白话。
        if (verdicts.count < cands.count) {
            [self classifyDiskSnapshot:last];
        }
    }
    [self startDiskTimer];
}

// 只补分类，不重扫：快照里已经有体积，缺的只是档位与白话。
- (void)classifyDiskSnapshot:(DeskDiskSnapshot *)snap {
    NSArray<DeskDiskCandidate *> *cands = [self diskCandidatesFromSnapshot:snap];
    if (!cands.count) return;
    __weak typeof(self) weakSelf = self;
    [_diskAI classify:cands completion:^(NSArray<DeskDiskVerdict *> *verdicts, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        if (!verdicts.count) return;
        strongSelf->_diskModel.verdicts = [strongSelf orderVerdicts:verdicts];
        strongSelf->_diskModel.summary = [strongSelf diskSummaryForVerdicts:strongSelf->_diskModel.verdicts];
        [strongSelf refreshDiskViews];
        DeskLog(@"磁盘空间：补齐判定 %lu 条", (unsigned long)verdicts.count);
    }];
}

// 快照 → 候选清单（与扫描时送模型的是同一套写法）
- (NSArray<DeskDiskCandidate *> *)diskCandidatesFromSnapshot:(DeskDiskSnapshot *)snap {
    NSMutableArray *out = [NSMutableArray array];
    for (DeskDiskItem *it in snap.items) {
        if (it.sizeBytes <= 0) continue;
        DeskDiskCandidate *c = [DeskDiskCandidate withPath:it.path sizeBytes:it.sizeBytes isDir:it.isDir];
        c.mtime = it.mtime;
        [out addObject:c];
    }
    return out;
}

// 档位体积汇总成一句白话（模型没配时的兜底说法）
- (NSString *)diskSummaryForVerdicts:(NSArray<DeskDiskVerdict *> *)verdicts {
    double clean = 0, confirm = 0, keep = 0;
    for (DeskDiskVerdict *v in verdicts) {
        if (v.level == DeskDiskLevelClean) clean += v.sizeBytes;
        else if (v.level == DeskDiskLevelConfirm) confirm += v.sizeBytes;
        else keep += v.sizeBytes;
    }
    return [NSString stringWithFormat:@"%@ 可以放心清，%@ 得你自己看一眼，剩下 %@ 是系统，动不了。",
            DeskDiskFormatBytes(clean), DeskDiskFormatBytes(confirm), DeskDiskFormatBytes(keep)];
}

// 基线 → 增长行（启动时用缓存里的白话，不发模型请求）
- (NSArray<DeskDiskVerdict *> *)diskGrowthRowsFrom:(DeskDiskSnapshot *)before
                                           snapshot:(DeskDiskSnapshot *)snap
                                           verdicts:(NSArray<DeskDiskVerdict *> *)verdicts {
    if (!before) return @[];
    NSArray<DeskDiskItem *> *deltas = DeskDiskDiffItems(snap.items, before.items);
    NSMutableDictionary<NSString *, DeskDiskVerdict *> *byPath = [NSMutableDictionary dictionary];
    for (DeskDiskVerdict *v in verdicts) byPath[v.path] = v;
    NSMutableArray *rows = [NSMutableArray array];
    NSInteger take = MIN(6, (NSInteger)deltas.count);
    for (NSInteger i = 0; i < take; i++) {
        DeskDiskItem *d = deltas[i];
        DeskDiskVerdict *base = byPath[d.path];
        DeskDiskVerdict *row = [[DeskDiskVerdict alloc] initWithPath:d.path
                                                                name:base ? base.name : d.name
                                                               level:base ? base.level : DeskDiskLevelUnknown
                                                               plain:base ? base.plain : @""
                                                                tech:base ? base.tech : @""
                                                              source:base ? base.source : @"规则"
                                                          sizeBytes:d.sizeBytes];
        row.deltaBytes = d.deltaBytes;
        [rows addObject:row];
    }
    return rows;
}

- (double)diskNetDeltaFrom:(DeskDiskSnapshot *)before
                   snapshot:(DeskDiskSnapshot *)snap {
    if (!before) return 0;
    double net = 0;
    for (DeskDiskItem *d in DeskDiskDiffItems(snap.items, before.items)) net += d.deltaBytes;
    return net;
}

- (NSString *)diskDir {
    return [[self dataDir] stringByAppendingPathComponent:@"Disk"];
}

- (NSString *)diskSnapshotPath {
    return [[self diskDir] stringByAppendingPathComponent:@"snapshot.json"];
}

- (NSString *)diskBaselinePath {
    return [[self diskDir] stringByAppendingPathComponent:@"baseline.json"];
}

- (NSRect)diskFrameForScreen:(NSScreen *)screen {
    NSRect vf = screen.visibleFrame;
    DeskPlace p = [_diskPlaces effectivePlaceForScreen:screen];
    NSSize card = NSMakeSize(kDiskViewWidth, kDiskViewHeight);
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                  : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
    NSRect r = NSMakeRect(round(x), round(y), card.width, card.height);
    if (!NSIntersectsRect(r, vf)) {
        p = _diskPlaces.fallbackPlace;
        CGFloat fx = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - card.width - p.dx
                                                       : vf.origin.x + p.dx;
        CGFloat fy = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - card.height - p.dy;
        r = NSMakeRect(round(fx), round(fy), card.width, card.height);
    }
    return r;
}

- (NSWindow *)makeDiskWindowForScreen:(NSScreen *)screen {
    NSRect frame = [self diskFrameForScreen:screen];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    [w setBackgroundColor:[NSColor clearColor]];
    w.opaque = NO;
    w.hasShadow = ((DeskStyle)_style != DeskStyleHUD);
    w.level = kCGDesktopIconWindowLevel;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                         | NSWindowCollectionBehaviorStationary
                         | NSWindowCollectionBehaviorIgnoresCycle;
    w.movableByWindowBackground = NO;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.excludedFromWindowsMenu = YES;
    w.acceptsMouseMovedEvents = YES;
    w.title = @"DeskBoard 磁盘空间";
    DeskDiskView *v = [[DeskDiskView alloc] initWithFrame:NSMakeRect(0, 0, NSWidth(frame), NSHeight(frame))];
    v.style = (DeskStyle)_style;
    v.locked = _layoutLocked;
    if (_diskModel) [v updateModel:_diskModel];
    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakW = w;
    v.onUserMove = ^{ [weakSelf saveDiskPlaceInWindow:weakW]; };
    v.onActivate = ^{ [weakSelf showDiskPopupForWindow:weakW]; };
    v.onRequestFullDiskAccess = ^{ [weakSelf openFullDiskAccessSettings]; };
    v.onLog = ^(NSString *m) { DeskLog(@"磁盘空间 %@", m); };
    w.contentView = v;
    [self logWindowSnapshot:w tag:@"磁盘"];
    return w;
}

- (void)rebuildDiskWindows {
    for (NSWindow *w in _diskWindows) [w orderOut:nil];
    [self closeDiskPopup];
    [_diskPopupWindow orderOut:nil];
    _diskPopupWindow = nil;
    _diskPopupHost = nil;
    _diskWindows = [NSMutableArray array];
    for (NSScreen *screen in [NSScreen screens]) {
        [_diskWindows addObject:[self makeDiskWindowForScreen:screen]];
    }
    [self applyDiskVisibility];
    // 定时器必须在建窗之后起：startDiskTimer 里 _diskWindows.count==0 会直接 return，
    // 放在 prepareDisk 里起就等于永远不起 —— 卡面体积一直显示 0 B。
    [self startDiskTimer];
    [self diskTick:nil];   // 立刻取一次卷容量，别让第一拍等 10 秒
    DeskLog(@"磁盘空间建窗 %lu 个，%@", (unsigned long)_diskWindows.count,
            _diskHidden ? @"已隐藏" : @"已显示");
}

- (void)applyDiskVisibility {
    if (_diskHidden) {
        [self closeDiskPopup];
    }
    for (NSWindow *w in _diskWindows) {
        if (_diskHidden) [w orderOut:nil];
        else [w orderFrontRegardless];
    }
}

- (void)setDiskHidden:(BOOL)hidden {
    if (_diskHidden == hidden) return;
    _diskHidden = hidden;
    [self applyDiskVisibility];
    [self saveConfig];
    [self syncMenu];
    if (hidden) {
        [_diskTimer invalidate];
        _diskTimer = nil;
    } else {
        [self startDiskTimer];
    }
}

- (void)toggleDiskHidden:(id)sender {
    (void)sender;
    [self setDiskHidden:!_diskHidden];
}

- (void)resetDiskPlace:(id)sender {
    (void)sender;
    for (NSScreen *scr in [NSScreen screens]) {
        [_diskPlaces setPlace:DeskPlaceDefaultForKind(DeskPlaceKindDisk)
                       forKey:[_diskPlaces keyForScreen:scr]];
    }
    [self saveConfig];
    for (NSWindow *w in _diskWindows) {
        [w setFrame:[self diskFrameForScreen:w.screen ?: NSScreen.mainScreen] display:YES];
    }
    DeskLog(@"磁盘空间位置已恢复默认（右上）");
}

- (void)saveDiskPlaceInWindow:(NSWindow *)w {
    if (!w) return;
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSRect f = w.frame;
    DeskPlace p = DeskPlaceFromFrame(f, NSMakeSize(kDiskViewWidth, kDiskViewHeight), vf);
    if (NSIntersectsRect(f, vf)) {
        NSString *key = [_diskPlaces keyForScreen:screen];
        [_diskPlaces setPlace:p forKey:key];
        [self saveConfig];
        DeskLog(@"磁盘空间位置已保存 %@ → 角 %ld 偏移 %.0f,%.0f", key, (long)p.corner, p.dx, p.dy);
    } else {
        [w setFrame:[self diskFrameForScreen:screen] display:YES];
    }
}

- (void)showDiskPopupForWindow:(NSWindow *)host {
    if (_diskHidden || !host || !host.isVisible) return;
    if (![host.contentView isKindOfClass:[DeskDiskView class]]) return;
    if (_diskPopupWindow.isVisible && _diskPopupHost == host) {
        [self closeDiskPopup];
        return;
    }
    [self closeDiskPopup];

    NSRect visible = (host.screen ?: NSScreen.mainScreen).visibleFrame;
    NSSize size = [DeskDiskPopupView sizeForVisibleFrame:visible];
    NSPanel *panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                                               styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                 backing:NSBackingStoreBuffered
                                                   defer:NO];
    panel.backgroundColor = [NSColor clearColor];
    panel.opaque = NO;
    panel.hasShadow = YES;
    panel.level = kCGDesktopIconWindowLevel;
    panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                             | NSWindowCollectionBehaviorStationary
                             | NSWindowCollectionBehaviorIgnoresCycle;
    panel.movableByWindowBackground = NO;
    panel.animationBehavior = NSWindowAnimationBehaviorNone;
    panel.excludedFromWindowsMenu = YES;
    panel.ignoresMouseEvents = NO;
    panel.becomesKeyOnlyIfNeeded = NO;
    panel.worksWhenModal = YES;
    panel.hidesOnDeactivate = NO;
    panel.title = @"DeskBoard 磁盘明细";
    DeskDiskPopupView *view = [[DeskDiskPopupView alloc] initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    panel.contentView = view;
    _diskPopupWindow = panel;
    _diskPopupHost = host;

    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakHost = host;
    view.onClose = ^{ [weakSelf closeDiskPopup]; };
    view.onTabChanged = ^(NSInteger tab) {
        (void)tab;
        [weakSelf layoutDiskPopupForHost:weakHost];
    };
    view.onModeChanged = ^(BOOL plainMode) {
        (void)plainMode;
        [weakSelf layoutDiskPopupForHost:weakHost];
    };
    view.onShowInFinder = ^(NSString *path) { [weakSelf showDiskPathInFinder:path]; };
    view.onCopyPath = ^(NSString *path) { [weakSelf copyDiskPath:path]; };
    view.onRequestFullDiskAccess = ^{ [weakSelf openFullDiskAccessSettings]; };
    view.onLog = ^(NSString *message) { DeskLog(@"磁盘明细 %@", message); };

    [self layoutDiskPopupForHost:host];
    [self installDiskPopupMonitors];
    [panel makeKeyAndOrderFront:nil];
}

- (void)closeDiskPopup {
    [self removeDiskPopupMonitors];
    [_diskPopupWindow orderOut:nil];
    _diskPopupWindow = nil;
    _diskPopupHost = nil;
}

- (void)removeDiskPopupMonitors {
    if (_diskPopupMouseMonitor) {
        [NSEvent removeMonitor:_diskPopupMouseMonitor];
        _diskPopupMouseMonitor = nil;
    }
    if (_diskPopupGlobalMouseMonitor) {
        [NSEvent removeMonitor:_diskPopupGlobalMouseMonitor];
        _diskPopupGlobalMouseMonitor = nil;
    }
    if (_diskPopupKeyMonitor) {
        [NSEvent removeMonitor:_diskPopupKeyMonitor];
        _diskPopupKeyMonitor = nil;
    }
}

- (void)installDiskPopupMonitors {
    [self removeDiskPopupMonitors];
    __weak typeof(self) weakSelf = self;
    _diskPopupMouseMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
                                                                  handler:^NSEvent *(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_diskPopupWindow.isVisible) return event;
        NSPoint mouse = [NSEvent mouseLocation];
        if (NSPointInRect(mouse, strongSelf->_diskPopupWindow.frame)) return event;
        if (strongSelf->_diskPopupHost && NSPointInRect(mouse, strongSelf->_diskPopupHost.frame)) return event;
        [strongSelf closeDiskPopup];
        return event;
    }];
    _diskPopupGlobalMouseMonitor = [NSEvent addGlobalMonitorForEventsMatchingMask:(NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown)
                                                                          handler:^(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_diskPopupWindow.isVisible) return;
        NSPoint mouse = [NSEvent mouseLocation];
        if (NSPointInRect(mouse, strongSelf->_diskPopupWindow.frame)) return;
        if (strongSelf->_diskPopupHost && NSPointInRect(mouse, strongSelf->_diskPopupHost.frame)) return;
        [strongSelf closeDiskPopup];
    }];
    _diskPopupKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                                 handler:^NSEvent *(NSEvent *event) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf || !strongSelf->_diskPopupWindow.isVisible) return event;
        if (event.keyCode == 53) {
            [strongSelf closeDiskPopup];
            return nil;
        }
        return event;
    }];
}

- (void)showDiskPathInFinder:(NSString *)path {
    if (!path.length) return;
    NSString *expanded = [path stringByExpandingTildeInPath];
    NSURL *url = [NSURL fileURLWithPath:expanded];
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[url]];
    DeskLog(@"磁盘明细：在 Finder 中显示 %@", path);
}

- (void)copyDiskPath:(NSString *)path {
    if (!path.length) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:path forType:NSPasteboardTypeString];
    DeskLog(@"磁盘明细：已复制路径 %@", path);
}

- (void)layoutDiskPopupForHost:(NSWindow *)host {
    if (!_diskPopupWindow || !host) return;
    DeskDiskPopupView *view = (DeskDiskPopupView *)_diskPopupWindow.contentView;
    view.style = (DeskStyle)_style;
    view.model = _diskModel;
    NSRect visible = (host.screen ?: NSScreen.mainScreen).visibleFrame;
    NSSize size = [DeskDiskPopupView sizeForVisibleFrame:visible];
    NSMutableArray<NSValue *> *obstacles = [NSMutableArray array];
    for (NSWindow *window in [NSApp windows]) {
        if (window == host || window == _diskPopupWindow || !window.isVisible) continue;
        if (window.level != kCGDesktopIconWindowLevel) continue;
        [obstacles addObject:[NSValue valueWithRect:window.frame]];
    }
    NSRect r = [DeskDiskPopupView popupRectForCard:host.frame panel:size visible:visible obstacles:obstacles];
    if (!NSEqualRects(r, _diskPopupWindow.frame)) [_diskPopupWindow setFrame:r display:YES];
    NSRect bounds = NSMakeRect(0, 0, size.width, size.height);
    if (!NSEqualRects(view.frame, bounds)) view.frame = bounds;
    view.screenRect = r;
    [view setNeedsDisplay:YES];
}

// —— 扫描 ——

- (void)startDiskScan {
    if (_diskScanner.running) {
        DeskLog(@"磁盘扫描已在进行中，忽略重复触发");
        return;
    }
    if (!_diskModel) _diskModel = [[DeskDiskViewModel alloc] init];
    _diskModel.progressText = @"准备扫描";
    _diskModel.progressFraction = 0;
    [self refreshDiskViews];

    DeskDiskScanner *scanner = [[DeskDiskScanner alloc] init];
    _diskScanner = scanner;
    __weak typeof(self) weakSelf = self;
    scanner.onProgress = ^(NSString *phase, NSInteger done, NSInteger total) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_diskModel.progressText = [NSString stringWithFormat:@"%@ %ld/%ld",
                                               phase, (long)done, (long)total];
        strongSelf->_diskModel.progressFraction = total > 0 ? (double)done / (double)total : 0;
        [strongSelf refreshDiskViews];
    };
    scanner.onFinish = ^(DeskDiskSnapshot *snapshot) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_diskScanner = nil;
        [strongSelf handleDiskSnapshot:snapshot];
    };
    DeskLog(@"磁盘扫描开始（全盘，预计 2–5 分钟）");
    [scanner start];
}

// 扫描完：落快照 → 算差集 → 问模型 → 上屏
- (void)handleDiskSnapshot:(DeskDiskSnapshot *)snapshot {
    if (!snapshot) {
        _diskModel.progressText = @"扫描被取消";
        _diskModel.progressFraction = 0;
        [self refreshDiskViews];
        return;
    }
    // 基线：上次扫描的快照。有它才能比出「最近多了什么」。
    DeskDiskSnapshot *before = _diskLastSnapshot;
    if (before) {
        DeskDiskWriteSnapshot(before, [self diskBaselinePath], NULL);
    }
    _diskLastSnapshot = snapshot;
    DeskDiskWriteSnapshot(snapshot, [self diskSnapshotPath], NULL);
    if (before) {
        _diskBaselineLabel = [self diskTimeLabel:before.scannedAt];
    } else {
        _diskBaselineLabel = @"";
    }

    // 候选：深度 0 与 1 都送模型
    NSMutableArray<DeskDiskCandidate *> *cands = [NSMutableArray array];
    for (DeskDiskItem *it in snapshot.items) {
        if (it.sizeBytes <= 0) continue;
        DeskDiskCandidate *c = [DeskDiskCandidate withPath:it.path sizeBytes:it.sizeBytes isDir:it.isDir];
        c.mtime = it.mtime;
        [cands addObject:c];
    }
    _diskModel.progressText = [NSString stringWithFormat:@"模型分类 %lu 条", (unsigned long)cands.count];
    [self refreshDiskViews];

    __weak typeof(self) weakSelf = self;
    [_diskAI classify:cands completion:^(NSArray<DeskDiskVerdict *> *verdicts, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        strongSelf->_diskModel.verdicts = [strongSelf orderVerdicts:verdicts];
        strongSelf->_diskModel.scanned = YES;
        strongSelf->_diskModel.restrictedCount = snapshot.restrictedCount;
        strongSelf->_diskModel.progressText = @"";
        strongSelf->_diskModel.progressFraction = 0;
        strongSelf->_diskModel.statusText = [NSString stringWithFormat:@"上次扫描 %@",
                                            [strongSelf diskTimeLabel:snapshot.scannedAt]];
        [strongSelf buildGrowthFrom:before snapshot:snapshot verdicts:verdicts];
        [strongSelf refreshDiskViews];
        DeskLog(@"磁盘扫描完成：%lu 条，耗时 %.0f 秒，受限 %ld 处",
                (unsigned long)snapshot.items.count, snapshot.elapsedSeconds,
                (long)snapshot.restrictedCount);
    }];
}

// 档位排序：可清理 → 需确认 → 勿动，同档内按体积从大到小。
- (NSArray<DeskDiskVerdict *> *)orderVerdicts:(NSArray<DeskDiskVerdict *> *)verdicts {
    return [verdicts sortedArrayUsingComparator:^NSComparisonResult(DeskDiskVerdict *a, DeskDiskVerdict *b) {
        NSInteger ra = a.level == DeskDiskLevelClean ? 0 : (a.level == DeskDiskLevelConfirm ? 1 : 2);
        NSInteger rb = b.level == DeskDiskLevelClean ? 0 : (b.level == DeskDiskLevelConfirm ? 1 : 2);
        if (ra != rb) return ra < rb ? NSOrderedAscending : NSOrderedDescending;
        if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
        if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

// 变化检测：跟基线快照逐项相减。
// 只报净增长是不够的 —— 删了 5 GB 又下了 20 GB，净增 15 GB，
// 所以变小的也列出来，让用户看到「钱花在哪儿、同时清掉了什么」。
- (void)buildGrowthFrom:(DeskDiskSnapshot *)before
                snapshot:(DeskDiskSnapshot *)snapshot
                verdicts:(NSArray<DeskDiskVerdict *> *)verdicts {
    if (!before) {
        _diskModel.growthVerdicts = @[];
        _diskModel.growthSummary = @"这是第一次扫描，还没有基线可比。明天再扫一次就能看出增长。";
        _diskModel.deltaBytes = 0;
        _diskModel.deltaLabel = @"";
        return;
    }
    // 变化检测也用有效集：直接对全部条目做差集，父子会重复计（父涨 12 GB、子也涨 12 GB）
    NSArray<DeskDiskItem *> *deltas = DeskDiskDiffItems(DeskDiskEffectiveScanItems(snapshot.items),
                                                        DeskDiskEffectiveScanItems(before.items));
    if (!deltas.count) {
        _diskModel.growthVerdicts = @[];
        _diskModel.growthSummary = @"跟上次扫描比，两个盘占用几乎没变。";
        _diskModel.deltaBytes = 0;
        _diskModel.deltaLabel = @"";
        return;
    }
    // 档位从本次判定结果里找同路径的
    NSMutableDictionary<NSString *, DeskDiskVerdict *> *byPath = [NSMutableDictionary dictionary];
    for (DeskDiskVerdict *v in verdicts) byPath[v.path] = v;

    NSMutableArray<DeskDiskVerdict *> *rows = [NSMutableArray array];
    double net = 0;
    NSMutableArray *explainInput = [NSMutableArray array];
    NSInteger take = MIN(6, (NSInteger)deltas.count);
    for (NSInteger i = 0; i < take; i++) {
        DeskDiskItem *d = deltas[i];
        DeskDiskVerdict *base = byPath[d.path];
        DeskDiskVerdict *row = [[DeskDiskVerdict alloc] initWithPath:d.path
                                                                name:base ? base.name : d.name
                                                               level:base ? base.level : DeskDiskLevelUnknown
                                                               plain:base ? base.plain : @""
                                                                tech:base ? base.tech : @""
                                                              source:base ? base.source : @"规则"
                                                          sizeBytes:d.sizeBytes];
        row.deltaBytes = d.deltaBytes;
        row.mtime = d.mtime;
        [rows addObject:row];
        net += d.deltaBytes;
        // 送给模型时带上「长出来的子项」，模型才说得出「新下了 3 个安装包」这种话
        NSMutableArray *files = [NSMutableArray array];
        for (DeskDiskItem *child in snapshot.items) {
            if (child.depth < 1) continue;
            if (![child.path hasPrefix:d.path]) continue;
            [files addObject:@{ @"name": child.name ?: @"",
                                @"size_gb": @(DeskDiskGB(child.sizeBytes)) }];
        }
        [explainInput addObject:@{ @"path": d.path,
                                   @"delta_gb": @(DeskDiskGB(d.deltaBytes)),
                                   @"files": files }];
    }
    _diskModel.growthVerdicts = rows;
    _diskModel.deltaBytes = net;
    _diskModel.deltaLabel = [NSString stringWithFormat:@"较上次 %@", DeskDiskFormatDelta(net)];

    __weak typeof(self) weakSelf = self;
    [_diskAI explainGrowth:explainInput completion:^(NSArray<NSDictionary *> *explains, NSError *err) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        for (NSDictionary *e in explains) {
            NSString *path = e[@"path"];
            NSString *plain = e[@"plain"];
            for (DeskDiskVerdict *row in strongSelf->_diskModel.growthVerdicts) {
                if ([row.path isEqualToString:path] && plain.length) {
                    row.plain = plain;
                    break;
                }
            }
        }
        // 总览：净增长 + 最大的那一两条
        DeskDiskVerdict *top = strongSelf->_diskModel.growthVerdicts.firstObject;
        NSString *sum = top.plain.length ? top.plain : @"跟上次扫描比，最近涨得最多的是这几处。";
        strongSelf->_diskModel.growthSummary = [NSString stringWithFormat:@"比上次多出 %@。%@",
                                                DeskDiskFormatBytes(fabs(strongSelf->_diskModel.deltaBytes)), sum];
        [strongSelf refreshDiskViews];
    }];
}

// 扫描时间一律给具体日期：「今天 10:44」这种相对说法过两天就没意义了
// （用户 2026-11-26 明确要求）。今年的写 11-26 10:44，更早的写完整年份。
- (NSString *)diskTimeLabel:(NSTimeInterval)t {
    if (t <= 0) return @"—";
    NSDate *d = [NSDate dateWithTimeIntervalSinceReferenceDate:t];
    NSDateFormatter *f = [NSDateFormatter new];
    NSInteger year = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:d];
    NSInteger nowYear = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:[NSDate date]];
    f.dateFormat = (year == nowYear) ? @"MM-dd HH:mm" : @"yyyy-MM-dd HH:mm";
    return [f stringFromDate:d];
}

- (void)refreshDiskViews {
    for (NSWindow *w in _diskWindows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskDiskView class]]) [(DeskDiskView *)v updateModel:_diskModel];
    }
    if (_diskPopupWindow.isVisible && _diskPopupHost) {
        [self layoutDiskPopupForHost:_diskPopupHost];
    }
}

// 每 10 秒刷一次卡面（与系统指标同频）。扫描本身只在菜单里手动触发。
- (void)startDiskTimer {
    [_diskTimer invalidate];
    _diskTimer = nil;
    if (_diskHidden || _diskWindows.count == 0) return;
    _diskTimer = [NSTimer scheduledTimerWithTimeInterval:10.0
                                                   target:self
                                                 selector:@selector(diskTick:)
                                                 userInfo:nil
                                                  repeats:YES];
}

- (void)diskTick:(id)sender {
    (void)sender;
    if (_diskHidden) return;
    // 只读卷容量（微秒级），目录体积不重扫 —— 每 10 秒重扫一遍全盘是不能接受的。
    DeskDiskVolume *v = DeskDiskPrimaryVolume();
    if (!v) {
        DeskLog(@"磁盘空间：卷容量读取失败（卡面会显示 0 B）");
        return;
    }
    BOOL first = (_diskModel.totalBytes <= 0);
    _diskModel.volumeName = v.name.length ? v.name : @"本机磁盘";
    _diskModel.usedBytes = v.usedBytes;
    _diskModel.totalBytes = v.totalBytes;
    _diskModel.purgeableBytes = v.purgeableBytes;
    if (first) {
        DeskLog(@"磁盘空间：卷容量已上屏 %@ 已用 %.1f GB / 共 %.1f GB",
                _diskModel.volumeName, v.usedBytes / 1073741824.0, v.totalBytes / 1073741824.0);
    }
    [self refreshDiskViews];
}

- (void)diskScanNow:(id)sender {
    (void)sender;
    [self startDiskScan];
    [self syncMenu];
}

- (void)diskRequestFullDiskAccess:(id)sender {
    (void)sender;
    [self openFullDiskAccessSettings];
}

- (void)applyAllWidgetVisibility {
    [self applyMonitorVisibility];
    [self applyCreditsVisibility];
    [self applyPayVisibility];
    [self applyDiskVisibility];
}

- (void)setAllWidgetsHidden:(BOOL)hidden {
    _monitorHidden = hidden;
    _creditsHidden = hidden;
    _payHidden = hidden;
    _diskHidden = hidden;

    [self applyAllWidgetVisibility];
    [self saveConfig];               // 一次落盘，四个键一起写
    [self syncMenu];
    if (hidden) {
        [_payTimer invalidate];
        _payTimer = nil;
    } else {
        [self payTick:nil];
    }
    DeskLog(@"一键%@：监视器=%@ 签到=%@ 金钱=%@ 磁盘=%@",
            hidden ? @"全部隐藏" : @"全部显示",
            _monitorHidden ? @"隐" : @"显", _creditsHidden ? @"隐" : @"显",
            _payHidden ? @"隐" : @"显", _diskHidden ? @"隐" : @"显");
}

- (void)hideAllWidgets:(id)sender { (void)sender; [self setAllWidgetsHidden:YES]; }
- (void)showAllWidgets:(id)sender { (void)sender; [self setAllWidgetsHidden:NO]; }

// 自检用：四块窗口到底有没有上屏，比看菜单对勾硬。=7 档会按 初始 → 全隐 → 全显 → 恢复
// 打四行，任何一块没跟着动，窗口数当场就能看出来。
- (void)logAllWidgetVisibility:(NSString *)tag {
    NSInteger mon = 0, cred = 0, pay = 0, disk = 0;
    for (NSWindow *w in _monitorWindows) if (w.isVisible) mon++;
    for (NSWindow *w in _creditsWindows) if (w.isVisible) cred++;
    for (NSWindow *w in _payWindows) if (w.isVisible) pay++;
    for (NSWindow *w in _diskWindows) if (w.isVisible) disk++;
    DeskLog(@"自检 全显隐 %@：上屏 监视器=%ld 签到=%ld 金钱=%ld 磁盘=%ld | 存档 %d%d%d%d | 菜单 全隐可用=%d 全显可用=%d",
            tag, (long)mon, (long)cred, (long)pay, (long)disk,
            _monitorHidden, _creditsHidden, _payHidden, _diskHidden,
            _hideAllItem.enabled, _showAllItem.enabled);
}

- (void)openDataDir:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[self dataDir]]];
}

- (void)quit:(id)sender { [NSApp terminate:nil]; }

- (void)applicationWillTerminate:(NSNotification *)note {
    (void)note;
    [_hist flushIfNeeded];
    if (_netUsage && ![_netUsage flush]) DeskLog(@"退出时网络流量账本落盘失败");
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return NO; }

@end

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        // 必须在起 UI 之前处理完：写完就退出，不能让它占着单例锁再开一个实例
        DeskBoardApp *delegate = [DeskBoardApp new];
        NSApp = [NSApplication sharedApplication];
        [NSApp setDelegate:delegate];
        DeskLog(@"进程启动 pid=%d", getpid());
        [NSApp run];
    }
    return 0;
}