// DeskBoard — 贴在桌面层的小组件：毛玻璃卡片 + 可拖拽 + 菜单栏图标
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <fcntl.h>
#import <unistd.h>
#import <CoreGraphics/CoreGraphics.h>
#import "model.h"
#import "oilfeed.h"
#import "panel_view.h"
#import "places.h"
#import "hud.h"
#import "sysmon.h"
#import "quad.h"
#import "procs.h"
#import "monitor_view.h"
#import "credits.h"
#import "credits_record.h"
#import "credits_view.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "payclock.h"
#import "holiday_calendar.h"
#import "pay_view.h"
#import "model_config.h"
#import "model_client.h"
#import "backdrop.h"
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

// 首次运行时写入的兜底数据（真实数值由 ./tools/refresh.py 从东方财富接口刷新）。
// 标 demo=true 是因为这份是编译期快照，可能已经过期。
static NSString *const kDefaultMockJSON =
    @"{\n"
    @"  \"city\": \"上海\",\n"
    @"  \"grade\": \"92号汽油\",\n"
    @"  \"price\": 8.57,\n"
    @"  \"unit\": \"元/升\",\n"
    @"  \"nextDate\": \"10月16日\",\n"
    @"  \"nextTime\": \"24:00\",\n"
    @"  \"daysLeft\": 4,\n"
    @"  \"updatedAt\": \"17:01\",\n"
    @"  \"demo\": true\n"
    @"}\n";

// 菜单栏图标：代码画的加油机（机身 + 显示屏 + 油管与油枪），template 图自动适配深浅色菜单栏。
// 26.5 SDK 的 AppKit 没有 NSBezierPath 的圆弧分类，圆角一律用 bezierPathWithRoundedRect。
static NSImage *DeskStatusGlyph(void) {
    NSImage *img = [NSImage imageWithSize:NSMakeSize(18, 16) flipped:NO drawingHandler:^BOOL(NSRect r) {
        [NSColor.blackColor setStroke];
        [NSColor.blackColor setFill];

        NSBezierPath *pump = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(2.6, 2.0, 7.4, 12.4)
                                                             xRadius:2.0 yRadius:2.0];
        pump.lineWidth = 1.5;
        [pump stroke];

        NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(4.8, 9.6, 3.0, 2.8)
                                                              xRadius:0.7 yRadius:0.7];
        [screen fill];

        NSBezierPath *hose = [NSBezierPath bezierPath];
        [hose moveToPoint:NSMakePoint(10.0, 11.0)];
        [hose curveToPoint:NSMakePoint(14.2, 8.6)
         controlPoint1:NSMakePoint(13.0, 11.0) controlPoint2:NSMakePoint(14.2, 10.4)];
        [hose lineToPoint:NSMakePoint(14.2, 5.0)];
        hose.lineWidth = 1.5;
        [hose stroke];

        NSBezierPath *nozzle = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12.7, 2.2, 3.0, 2.8)
                                                              xRadius:0.9 yRadius:0.9];
        [nozzle fill];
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
    NSMenuItem *_cardItem;       // 菜单里「卡片面板 › 显示/隐藏」，对勾跟着 _hidden 走
    NSMenuItem *_editItem;       // 「卡片面板 › 调角模式」
    NSMenuItem *_lockItem;       // 「全局 › 锁定位置」：三块一起锁，对勾跟着 _layoutLocked 走
    NSMenuItem *_hideAllItem;    // 「全局 › 全部隐藏」：三块都已隐藏时置灰
    NSMenuItem *_showAllItem;    // 「全局 › 全部显示」：三块都已显示时置灰
    NSMutableArray<NSWindow *> *_windows;
    DeskModel *_model;
    DeskSysMonitor *_sys;
    NSString *_mockPath;
    NSString *_stamp;
    NSUInteger _tick;
    NSInteger _style;           // DeskStyle
    DeskPlaceStore *_places;    // 每个"屏 × 分辨率"一份的位置存档（含待保存）
    NSWindow *_hud;             // 卡片外的坐标胶囊，只在实底卡外观下出现
    DeskHudView *_hudView;
    NSString *_savedStamp;      // 上次点保存的时刻，胶囊上显示"已保存 13:20"

    BOOL _hidden;
    BOOL _editing;              // 卡片自己的调角模式
    BOOL _layoutLocked;         // 全局锁定：三块组件都不能拖，锁定那一刻的摆位即默认位置
    DeskQuadOffsets _quad;      // 四角位移，全 0 就是没变形
    BOOL _applying;             // 我们自己 setFrame 时别再回读位置，免得和拖拽互相触发
    int _lockFD;

    NSTimer *_cardRaiseTimer;     // 卡片定时顶回本层最前（访达桌面窗会排到它前面吃掉点击）
    NSTimer *_widgetTick;        // 动画驱动，只在真有事做的时候挂着
    NSTimer *_widgetWatchdog;    // 空闲停表后的低频看门狗，负责把表叫回来
    NSDate *_lastWidgetTick;
    DeskStats *_lastStats;        // 最近一次系统指标，活动监视器的榜头读数从这里拿，不再多采一遍

    // 活动监视器：第三块组件，四榜并列（CPU / 内存 / 能耗 / 网络），只列当前用户的进程
    NSMutableArray<NSWindow *> *_monitorWindows;
    DeskPlaceStore *_monitorPlaces;
    DeskProcsMonitor *_procs;
    DeskHistory *_hist;             // 12 小时历史桶（自己攒，系统没有这个口径）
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
    NSInteger _monitorCount;
    NSTimeInterval _lastStatsAt;    // 上一次系统指标采样的真实时刻；文件轮询比它快，读数不能跟着抖

    // 签到：第三块组件。MiniMax 走独立 OAuth，凭据只存在自己的目录里，
    // 绝不读写 MiniMax Code 桌面客户端的 ~/.minimax。
    NSMutableArray<NSWindow *> *_creditsWindows;
    DeskPlaceStore *_creditsPlaces;
    DeskCreditsProvider *_credits;
    DeskTraeCredits *_trae;
    DeskQoderCredits *_qoder;
    DeskWorkbuddyCredits *_workbuddy;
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
    NSMenuItem *_creditsMiniMaxInfoItem;
    NSMenuItem *_creditsStatusMenuItem;
    NSMenuItem *_creditsCheckInItem;
    NSMenuItem *_creditsAuthItem;
    NSTimer *_creditsTimer;
    NSInteger _lastCreditsHourlyHour;

    // 金钱计数器：第四块组件，272×142，1Hz 只读快照。月薪可经菜单设置，默认 13045（payclock.h）
    NSMutableArray<NSWindow *> *_payWindows;
    DeskPlaceStore *_payPlaces;
    BOOL _payHidden;
    double _paySalary;
    // 本月金额显隐：手动覆盖只在当日有效；dayKey 不符即回落到「工作日显示/非工作日隐藏」。
    // 纯内存态，不落 plist：跨日自动复位，重启也回到自动规则。
    BOOL _payAmountMaskOverride;
    NSInteger _payAmountMaskDay;
    NSMenuItem *_payItem;
    NSMenuItem *_paySalaryItem;
    NSMenuItem *_paySalaryStatusItem;
    NSTimer *_payTimer;
    // 费率明细浮层：卡面只留会变的数，日薪/时薪/每秒与工时口径放这里
    NSWindow *_payHoverWindow;
    __weak NSWindow *_payHoverHost;
    // 节假日日历：启动同步当年 + 菜单手动同步；active = 缓存→内置→纯周末
    DeskHolidaySync *_holidaySync;
    NSInteger _holidayYear;
    NSMenuItem *_holidaySyncItem;
    NSMenuItem *_holidayStatusItem;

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
}

- (void)applicationDidFinishLaunching:(NSNotification *)note {
    [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
    [self migrateLegacyDefaults];
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    _places = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"Places")]
                                             defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindPanel)];
    if (_places.count == 0) {
        // 一次性迁移：老的全局位置种进主屏那条记录，之后老键废弃
        NSNumber *cornerVal = [ud objectForKey:K(@"Corner")];
        NSNumber *dxVal = [ud objectForKey:K(@"DX")];
        NSNumber *dyVal = [ud objectForKey:K(@"DY")];
        if (cornerVal) {
            DeskPlace seed = DeskPlaceDefaultForKind(DeskPlaceKindPanel);
            seed.corner = cornerVal.integerValue;
            if (dxVal) seed.dx = MAX(0, dxVal.doubleValue);
            if (dyVal) seed.dy = MAX(0, dyVal.doubleValue);
            [_places setPlace:seed forKey:[_places keyForScreen:[NSScreen mainScreen]]];
        } else {
            [_places setPlace:DeskPlaceDefaultForKind(DeskPlaceKindPanel)
                       forKey:[_places keyForScreen:[NSScreen mainScreen]]];
        }
        [ud removeObjectForKey:K(@"Corner")];
        [ud removeObjectForKey:K(@"DX")];
        [ud removeObjectForKey:K(@"DY")];
        [self saveConfig];
    }
    _hidden = [ud boolForKey:K(@"Hidden")];
    _layoutLocked = [ud boolForKey:K(@"LayoutLocked")];
    _monitorHidden = [ud boolForKey:K(@"MonitorHidden")];
    _monitorCompact = [ud boolForKey:K(@"MonitorCompact")];
    _monitorVertical = [ud boolForKey:K(@"MonitorVertical")];
    _monitorShowGPU = [ud objectForKey:K(@"MonitorGPU")] ? [ud boolForKey:K(@"MonitorGPU")] : YES;
    _monitorShowTotals = [ud objectForKey:K(@"MonitorTotals")] ? [ud boolForKey:K(@"MonitorTotals")] : YES;
    _monitorTotals = DeskTotalConfigFromString([ud stringForKey:K(@"MonitorTotalConfig")]);
    _monitorQuad = DeskQuadOffsetsFromString([ud stringForKey:K(@"MonitorQuad")]);
    // 外观统一成一份全局档（2026-11-19）：四块组件共用，不再各存各的。
    // 老存档的 Style / MonitorStyle / CreditsStyle / PayStyle 只读一次做迁移。
    _style = [self loadGlobalStyle];
    _quad = DeskQuadOffsetsFromString([ud stringForKey:K(@"Quad")]);

    [self prepareDataDir];
    // 油价从东方财富实时拉，写回上面那个 mock.json；它一变，下面 2 秒的
    // mtime 轮询自己会重画，面板和绘制代码都不用动
    [DeskOilFeed startWithCachePath:_mockPath];
    if (![self acquireSingleInstanceLock]) exit(0);   // 两个实例会各画一张卡，别靠运气
    _sys = [DeskSysMonitor new];
    [_sys sample];   // 先取一次基线，下一拍才有差值型指标
    // 活动监视器再单独一份存档：三块组件各摆各的，共用会互相顶掉
    _monitorPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"MonitorPlaces")]
                                                   defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindMonitor)];
    _procs = [DeskProcsMonitor new];
    // 12 小时历史：自己攒。macOS 没有公开 API 能给"过去 12 小时"的任意指标
    // （getloadavg 只到 15 分钟，host_cpu_load_info 和网卡计数都是自开机累计）
    _hist = [[DeskHistory alloc] initWithPath:[[self dataDir]
                                              stringByAppendingPathComponent:@"History-12h.plist"]];
    [_hist load];
    if (_monitorPlaces.count == 0) {
        // 默认右下：和右上的系统状态同侧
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
    _payPlaces = [[DeskPlaceStore alloc] initWithDictionary:[ud dictionaryForKey:K(@"PayPlaces")]
                                               defaultPlace:DeskPlaceDefaultForKind(DeskPlaceKindPay)];
    if (_payPlaces.count == 0) {
        DeskPlace pseed = DeskPlaceDefaultForKind(DeskPlaceKindPay);
        [_payPlaces setPlace:pseed forKey:[_payPlaces keyForScreen:[NSScreen mainScreen]]];
        [self saveConfig];
    }
    _payHidden = [ud boolForKey:K(@"PayHidden")];
    _paySalary = [ud doubleForKey:K(@"PaySalary")];
    if (_paySalary <= 0) _paySalary = kDeskPayMonthlySalary;
    // 90 天纪录：本地日桶 + 最后一次签到事件；只有余额和日期，不含任何令牌。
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

    // 模型配置：全局唯一配置层。Key 只存 Models/models.json（0600），不进 plist、不进日志。
    // 与签到中心的 MiniMax 设备码 OAuth 完全独立，互不复用。
    _modelConfig = [[DeskModelConfig alloc] initWithPath:
        [[[self dataDir] stringByAppendingPathComponent:@"Models"]
         stringByAppendingPathComponent:@"models.json"]];
    _modelConfig.onLog = ^(NSString *m) { DeskLog(@"模型配置 %@", m); };
    [_modelConfig load];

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
                                                        workbuddy:_workbuddy.snapshot];
    [self applyCreditsRecordsToCenter:_creditsCenter];
    // 一次性布局迁移：老存档里两块的位置是旧的出厂锚点。只在版本号落后时覆盖一次，
    // 之后用户再拖由存档接管，不会再被掰回去。
    if ([ud integerForKey:K(@"LayoutDefaultsV")] < 2) {
        for (NSScreen *scr in [NSScreen screens]) {
            [_places setPlace:DeskPlaceDefaultForKind(DeskPlaceKindPanel)
                       forKey:[_places keyForScreen:scr]];
            [_monitorPlaces setPlace:DeskPlaceDefaultForKind(DeskPlaceKindMonitor)
                              forKey:[_monitorPlaces keyForScreen:scr]];
        }
        [ud setInteger:2 forKey:K(@"LayoutDefaultsV")];
        [self saveConfig];
        DeskLog(@"布局默认值 v2：系统状态右上 / 活动监视器右下");
    }
    [self buildStatusItem];
    [self rebuildWindows];
    [self rebuildMonitorWindows];
    [self rebuildCreditsWindows];
    [self rebuildPayWindows];
    [self startWidgetTicking];
    [self startMonitorSampling];
    [self startCreditsTicking];
    [self startPolling];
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
    DeskLog(@"启动完成 外观档=%ld（四块统一）屏位档 %lu 隐藏=%d 屏幕指纹=%@ 布局锁定=%d",
            (long)_style, (unsigned long)_places.count, _hidden, _screenSig, _layoutLocked);
    DeskLog(@"签到组件：%@，%@", _creditsHidden ? @"已隐藏" : @"已显示",
            _credits.snapshot.authorized ? @"已授权" : @"未授权（菜单 › 签到中心 › MiniMax › 重新授权）");
    DeskLog(@"签到中心：%ld/4 已接入 · %ld 已办 / %ld 待办 / %ld 异常",
            (long)_creditsCenter.connectedCount, (long)_creditsCenter.doneCount,
            (long)_creditsCenter.pendingCount, (long)_creditsCenter.errorCount);
    DeskPaySnapshot pay = DeskPayComputeWithHolidays([NSDate date], _paySalary, nil, [self activeHolidayCalendar]);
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
    if ([ud objectForKey:K(@"Places")] || [ud objectForKey:K(@"MonitorPlaces")]) return;  // 迁过了
    CFPreferencesAppSynchronize((__bridge CFStringRef)legacy);
    NSArray<NSString *> *keys = @[K(@"Places"), K(@"MonitorPlaces"),
                                  K(@"Style"), K(@"Quad"), K(@"MonitorQuad"),
                                  K(@"Hidden"), K(@"MonitorHidden"), K(@"MonitorStyle")];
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
    _mockPath = [dir stringByAppendingPathComponent:@"mock.json"];
    if (![fm fileExistsAtPath:_mockPath]) {
        [kDefaultMockJSON writeToFile:_mockPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        DeskLog(@"首次运行，写入演示数据：%@", _mockPath);
    }
    _stamp = [self currentStamp];
}

- (NSString *)currentStamp {
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:_mockPath error:nil];
    if (!attrs) return nil;
    return [NSString stringWithFormat:@"%@-%llu", attrs[NSFileModificationDate],
            (unsigned long long)[attrs fileSize]];
}

// 统一外观：全局只有 GlobalStyle 一份（2026-11-19 起四块组件共用）。
// 老存档里四块各存各的，只在第一次迁移时读它们：四块完全一致就用那个档；
// 混搭（历史上各改各的）沿用卡片面板的档（主组件优先）；都没有就实底卡。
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
    [ud setObject:[_places dictionary] forKey:K(@"Places")];
    [ud setBool:_hidden forKey:K(@"Hidden")];
    [ud setBool:_layoutLocked forKey:K(@"LayoutLocked")];
    [ud setInteger:_style forKey:K(@"GlobalStyle")];
    [ud setObject:DeskQuadOffsetsString(_quad) forKey:K(@"Quad")];
    [ud setObject:[_monitorPlaces dictionary] forKey:K(@"MonitorPlaces")];
    [ud setBool:_monitorHidden forKey:K(@"MonitorHidden")];
    [ud setBool:_monitorCompact forKey:K(@"MonitorCompact")];
    [ud setBool:_monitorVertical forKey:K(@"MonitorVertical")];
    [ud setBool:_monitorShowGPU forKey:K(@"MonitorGPU")];
    [ud removeObjectForKey:K(@"MonitorVerticalRows")];   // 旧「每榜行数」档已撤销，竖排固定 2 名
    [ud setBool:_monitorShowTotals forKey:K(@"MonitorTotals")];
    [ud setObject:DeskTotalConfigString(_monitorTotals) forKey:K(@"MonitorTotalConfig")];
    [ud setObject:DeskQuadOffsetsString(_monitorQuad) forKey:K(@"MonitorQuad")];
    [ud setObject:[_creditsPlaces dictionary] forKey:K(@"CreditsPlaces")];
    [ud setBool:_creditsHidden forKey:K(@"CreditsHidden")];
    [ud setObject:[_payPlaces dictionary] forKey:K(@"PayPlaces")];
    [ud setBool:_payHidden forKey:K(@"PayHidden")];
    [ud setDouble:_paySalary forKey:K(@"PaySalary")];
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

- (DeskModel *)loadModel {
    DeskModel *m = [DeskModel modelFromJSONFileAtPath:_mockPath];
    [m updateStats:[_sys sample]];
    DeskStats *s = m.stats;
    DeskLog(@"数据：%@ %@ [%@] 错误=%@ | CPU=%.0f%%（%.0fs 窗口） GPU=%.0f%% 温度=%.1f°C 内存=%.1f/%.0fGiB 磁盘剩=%.0fG SSD=%d 读=%.1f 写=%.1f MB/s",
            m.title, m.price, m.infoLine, m.loadError ?: @"无",
            s.cpu, s.cpuWindow, s.gpu, s.cpuTemp, s.memUsed / 1073741824.0, s.memTotal / 1073741824.0, s.diskFree / 1e9,
            s.diskIsSSD, s.diskRead / 1e6, s.diskWrite / 1e6);
    return m;
}

// 取这块屏这个分辨率下的存档位置。落出可视区的旧记录（比如大屏贴最右、切小屏后越界）
// 夹回默认锚点并覆盖掉，免得组件被摆到看不见的地方
- (DeskPlace)resolvedPlaceForScreen:(NSScreen *)screen cardSize:(NSSize)cardSize {
    DeskPlace p = [_places effectivePlaceForScreen:screen];
    NSRect vf = screen.visibleFrame;
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - cardSize.width - p.dx
                                                 : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - cardSize.height - p.dy;
    if (!NSIntersectsRect(NSMakeRect(x, y, cardSize.width, cardSize.height), vf)) {
        DeskLog(@"档 %@ 落出可视区，夹回默认锚点", [_places keyForScreen:screen]);
        p = _places.fallbackPlace;
        [_places setPlace:p forKey:[_places keyForScreen:screen]];
        [self saveConfig];
    }
    return p;
}

// dx/dy 永远描述"看得见的卡片"离锚点角多远；变形时卡片的四角会跑到卡片矩形之外，
// 所以窗口往外撑一圈余量，位置语义不变。
- (BOOL)quadActive { return !DeskQuadOffsetsIsZero(_quad) || _editing; }

- (NSRect)frameForSize:(NSSize)cardSize screen:(NSScreen *)screen {
    DeskPlace p = [self resolvedPlaceForScreen:screen cardSize:cardSize];
    NSRect vf = screen.visibleFrame;
    CGFloat x = (p.corner == 1 || p.corner == 3) ? NSMaxX(vf) - cardSize.width - p.dx
                                                 : vf.origin.x + p.dx;
    CGFloat y = (p.corner >= 2) ? vf.origin.y + p.dy : NSMaxY(vf) - cardSize.height - p.dy;
    NSSize win = [DeskCardView windowSizeForModel:_model style:(DeskStyle)_style warped:[self quadActive]];
    CGFloat padX = (win.width - cardSize.width) / 2.0, padY = (win.height - cardSize.height) / 2.0;
    return NSMakeRect(round(x - padX), round(y - padY), win.width, win.height);
}

- (NSWindow *)makeWindowForScreen:(NSScreen *)screen model:(DeskModel *)model {
    NSSize size = [DeskPanelView sizeForModel:model];
    NSRect frame = [self frameForSize:size screen:screen];
    NSWindow *w = [[NSWindow alloc] initWithContentRect:frame
                                              styleMask:NSWindowStyleMaskBorderless
                                                backing:NSBackingStoreBuffered
                                                  defer:NO];
    [w setBackgroundColor:[NSColor clearColor]];
    w.opaque = NO;
    // 变形后外框是矩形，窗影会出卖它；无边玻璃也不要窗影 ——
    // WindowServer 会按窗口 alpha 轮廓算出一圈深边，看起来就像又描了一道边框。
    w.hasShadow = ![self quadActive] && _style != DeskStyleHUD;
    w.level = kCGDesktopIconWindowLevel;
    w.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                         | NSWindowCollectionBehaviorStationary
                         | NSWindowCollectionBehaviorIgnoresCycle;
    // 拖动完全由 DeskCardView 实现（见 onUserMove）：这样"待保存"只可能来自用户的手，
    // 系统切分辨率时的窗口迁移不会被误记成用户摆位
    w.movableByWindowBackground = NO;
    w.animationBehavior = NSWindowAnimationBehaviorNone;
    w.excludedFromWindowsMenu = YES;
    w.delegate = self;
    DeskCardView *card = [[DeskCardView alloc] initWithModel:model style:(DeskStyle)_style
                                                      warped:[self quadActive]];
    card.quadOffsets = _quad;
    card.editing = _editing;
    card.locked = _layoutLocked;
    __weak typeof(self) weakSelf = self;
    card.onQuadEdit = ^(DeskQuadOffsets q) {
        [weakSelf applyQuadFromCard:q];
    };
    card.onGeometryChange = ^{ [weakSelf updateHud]; };   // 拖角时窗口没动，只能靠这个刷新读数
    __weak NSWindow *weakSelfWindow = w;
    card.onUserMove = ^{ [weakSelf recordPendingPlaceInWindow:weakSelfWindow]; };
    // 卡片到点动效（每 10 秒 0.9 秒）：只在真的播的时候把停掉的 60fps 表叫回来
    card.onNeedFrames = ^{ [weakSelf resumeWidgetTicking]; };
    w.contentView = card;
    [card refreshSource];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(mainOcclusionChanged:)
                                                 name:NSWindowDidChangeOcclusionStateNotification
                                               object:w];
    [self logWindowSnapshot:w tag:@"卡片"];
    return w;
}

// 拖完一个角就把四角位移收回来自身状态并存盘（多屏时以被拖的那张卡为准）
- (void)applyQuadFromCard:(DeskQuadOffsets)q {
    _quad = q;
    for (NSWindow *w in _windows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCardView class]]) ((DeskCardView *)v).quadOffsets = q;
    }
    [self saveConfig];
    DeskLog(@"角点已保存 %@", DeskQuadOffsetsString(q));
}

- (void)rebuildWindows {
    for (NSWindow *w in _windows) [w orderOut:nil];
    _windows = [NSMutableArray array];
    if (!_model) _model = [self loadModel];
    for (NSScreen *screen in [NSScreen screens]) {
        NSWindow *w = [self makeWindowForScreen:screen model:_model];
        [_windows addObject:w];
        if (!_hidden) [w orderFrontRegardless];
    }
    DeskLog(@"建窗 %lu 个，%@ 层=%ld", (unsigned long)_windows.count,
            _hidden ? @"全部隐藏" : @"已显示", (long)kCGDesktopIconWindowLevel);
    [self updateHud];
}

// 同层竞争：访达的桌面图标窗和卡片同在 kCGDesktopIconWindowLevel。刷新桌面、切 Space、
// 换壁纸都会让它排到卡片前面 —— 这一层没有「置顶」可设，只能定时顶回去。
// 实测卡片整块被访达桌面窗 100% 压着（probe_clickcatcher 全部：卡片排第 19、访达第 18），
// 点击根本到不了视图，表现就是别的组件都拖得动、只有卡片按住一动不动。
// 活动的三块统一走这一拍：卡片原来完全没有顶回；监视器 30s、签到 60s 才顶一次，
// 桌面窗抢到前面之后用户会有几十秒点不动（实测 16:36 监视器就是这个状态）。
- (void)raiseSameLayerTimer:(NSTimer *)timer {
    (void)timer;
    if (!_hidden && _windows.count > 0) {
        BOOL dragging = NO;
        for (NSWindow *w in _windows) {
            NSView *v = w.contentView;
            if ([v isKindOfClass:[DeskCardView class]] && [(DeskCardView *)v isDragging]) { dragging = YES; break; }
        }
        if (!dragging) for (NSWindow *w in _windows) [w orderFrontRegardless];
    }
    [self raiseMonitorAboveSameLayer];
    [self raiseCreditsAboveSameLayer];
    [self raisePayAboveSameLayer];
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
    // 和卡片面板一致：一直要窗影。卡片那档（panel_view 的窗口）就是 hasShadow=YES，
    // 无底浮字看着"字后面有一层柔边"其实来自 WindowServer 按 alpha 轮廓算的窗影，
    // 不是绘制代码画的阴影。上一版我把它关掉，结果量出来监视器字边缘压暗 1.0%
    // 而卡片是 19.2% —— 那不是"更像卡片"，是更不像。用户要的从来不是没有影子，
    // 而是"别和卡片不一样"，所以这里跟着面板留着。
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
    v.totalGPU = _lastStats ? _lastStats.gpu : -1;
    v.gpuName = _lastStats.gpuName;
    v.gpuCores = _lastStats.gpuCores;
    v.gpuMemInUse = _lastStats ? _lastStats.gpuMemInUse : -1;
    v.gpuMemAlloc = _lastStats ? _lastStats.gpuMemAlloc : -1;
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
    [v updateCenter:_creditsCenter ?: [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                                             trae:_trae.snapshot
                                                                            qoder:_qoder.snapshot
                                                                        workbuddy:_workbuddy.snapshot]];
    __weak typeof(self) weakSelf = self;
    __weak NSWindow *weakW = w;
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
    DeskPaySnapshot s = DeskPayComputeWithHolidays([NSDate date], _paySalary, nil,
                                                   [self activeHolidayCalendar]);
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
    DeskPaySnapshot snap = DeskPayComputeWithHolidays([NSDate date], _paySalary, nil,
                                                      [self activeHolidayCalendar]);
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
    DeskPaySnapshot s = DeskPayComputeWithHolidays([NSDate date], _paySalary, nil, [self activeHolidayCalendar]);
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
            // 带薪假日逐秒进账：进账中 1Hz；假日午休（11:00–11:30）按午休档；
            // 周末假日/假日起止窗外按休息日档拉长，边界仍由 secondsToNextPhase 决定。
            if (s.perSecond > 0) {
                after = 1.0;
            } else if (s.isHoliday && s.secondsOfDay >= 39600 && s.secondsOfDay < 41400) {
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
    DeskPaySnapshot snap = DeskPayComputeWithHolidays(now, _paySalary, nil, [self activeHolidayCalendar]);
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
        if (slot.kind == DeskCreditsSlotKindUnconnected) continue;
        if (slot.balance >= 0) {
            [_creditsRecords samplePlatform:slot.platform balance:slot.balance at:now];
        }
    }
    for (DeskCreditsSlot *slot in c.slots) {
        if (slot.kind == DeskCreditsSlotKindUnconnected) continue;
        [_creditsRecords applyPlatform:slot.platform toSlot:slot at:now];
    }
}

- (void)applyCreditsSnapshot:(DeskCreditsSnapshot *)s {
    _creditsCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:s trae:_trae.snapshot
                                                            qoder:_qoder.snapshot
                                                        workbuddy:_workbuddy.snapshot];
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
                                                        workbuddy:_workbuddy.snapshot];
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
                                                       workbuddy:w];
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
                                                       workbuddy:_workbuddy.snapshot];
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
}

- (void)creditsTick:(NSTimer *)t {
    (void)t;
    // 每小时补签是低频活，但顶回同层得按拍来做：不按时顶，桌面窗排到前面之后
    // 这块组件就一直点不动（补签那条早退 return 会把顶回一起带走，所以放在最前面）。
    [self raiseCreditsAboveSameLayer];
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
    }
}

// 组件里的授权入口：MiniMax 未授权 / 登录过期时，单击格子直接发起浏览器授权。
// 其余平台还没接入，只记日志；它们将来的本机导入授权也走同一个入口。
- (void)creditsActivatePlatform:(DeskCreditsPlatform)p {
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
                // 结束时恢复启动时的三块状态，自检不改用户的存档。
                BOOL c0 = _hidden, m0 = _monitorHidden, r0 = _creditsHidden, p0 = _payHidden;
                [self logAllWidgetVisibility:@"初始"];
                [self setAllWidgetsHidden:YES];
                [self logAllWidgetVisibility:@"全部隐藏后"];
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.0 * NSEC_PER_SEC)),
                               dispatch_get_main_queue(), ^{
                    [self setAllWidgetsHidden:NO];
                    [self logAllWidgetVisibility:@"全部显示后"];
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)),
                                   dispatch_get_main_queue(), ^{
                        self->_hidden = c0;
                        self->_monitorHidden = m0; self->_creditsHidden = r0;
                        self->_payHidden = p0;
                        [self applyAllWidgetVisibility];
                        [self saveConfig];
                        [self syncMenu];
                        [self logAllWidgetVisibility:@"恢复启动状态后"];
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
    BOOL live = !_monitorHidden && _monitorWindows.count > 0;
    NSArray<DeskProc *> *rows = [_procs sample];
    _monitorCount = (NSInteger)rows.count;
    double energySum = 0;
    for (DeskProc *p in rows) if (p.energy > 0) energySum += p.energy;
    if (!_monitorHidden) [self recordHistory:rows energy:energySum];

    // 隐藏时只采数据（历史不断），不更新界面：不可见的卡片重画和缓动都是白烧电
    if (!live) return;

    // 榜头总量平时由 refreshStats 每 10 秒推过来（两块同一拍）；这里再设一次是给
    // 建窗后的首拍兜底，不额外跑 IOKit。
    DeskStats *st = _lastStats;
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if (![v isKindOfClass:[DeskMonitorView class]]) continue;
        // 被应用窗口完全盖住时继续更新数据（切回桌面不能是几分钟前的旧数），
        // 但不重画、不启动 60fps 缓动 —— 看不见的帧画了也没人看。
        v.drawSuppressed = WidgetWindowCovered(w);
        if (st) {
            v.totalCPU = st.cpu;
            v.totalMemUsed = st.memUsed;
            v.totalMemPhys = st.memTotal;
            v.totalNetRecv = st.netRecv;
            v.totalNetSend = st.netSend;
            v.totalGPU = st.gpu;
            v.gpuName = st.gpuName;
            v.gpuCores = st.gpuCores;
            v.gpuMemInUse = st.gpuMemInUse;
            v.gpuMemAlloc = st.gpuMemAlloc;
        }
        v.totalEnergy = energySum;
        [v updateRows:rows];
    }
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
        DeskLog(@"活动监视器 12h 历史已记录 %.2f 小时（跟踪 %lu 个进程）",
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
    // 卡片 / 监视器 / 签到都要定时顶回本层最前：访达桌面窗会整块压住它们，点击到不了视图。
    // 3s 一拍；orderFrontRegardless 在窗口已在前时几乎不花钱。
    _cardRaiseTimer = [NSTimer scheduledTimerWithTimeInterval:3.0 target:self
                                                     selector:@selector(raiseSameLayerTimer:)
                                                     userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:_cardRaiseTimer forMode:NSRunLoopCommonModes];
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
    for (NSWindow *w in _windows) {
        DeskCardView *v = (DeskCardView *)w.contentView;
        if ([v isKindOfClass:[DeskCardView class]] && [v needsRedraw]) { [self resumeWidgetTicking]; break; }
    }
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]] && [v needsRedraw]) { [self resumeWidgetTicking]; break; }
    }
}

- (void)widgetTick:(NSTimer *)t {
    NSDate *now = [NSDate date];
    double dt = [now timeIntervalSinceDate:_lastWidgetTick];
    _lastWidgetTick = now;
    if (dt <= 0 || dt > 1.0) dt = 1.0 / 60.0;   // 机器睡过就按一帧算，别让动画瞬移

    BOOL busy = NO;
    // 卡片自己只有采样到点后的 0.9 秒要逐帧，平时由面板的 1Hz 采样钟自己标脏
    for (NSWindow *w in _windows) {
        DeskCardView *v = (DeskCardView *)w.contentView;
        if (![v isKindOfClass:[DeskCardView class]]) continue;
        [v tick:dt];
        if ([v needsRedraw]) busy = YES;
    }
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
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if ([v isKindOfClass:[DeskMonitorView class]] && [v needsRedraw]) [v setNeedsDisplay:YES];
    }
    if (!busy) [self parkWidgetTicking];
    return;
}

#pragma mark - 坐标胶囊与保存
// 读数不属于组件本身：单独一个小窗口贴在卡片下面，只有实底卡外观下出现
- (void)updateHud {
    NSWindow *main = _windows.firstObject;
    BOOL show = !_hidden && _style == DeskStylePlate && main != nil;
    if (!show) { [_hud orderOut:nil]; return; }
    if (!_hud) {
        _hudView = [[DeskHudView alloc] initWithFrame:NSMakeRect(0, 0, 300, 26)];
        __weak typeof(self) weakSelf = self;
        _hudView.onSave = ^{ [weakSelf saveCurrentPlace:nil]; };
        _hud = [[NSWindow alloc] initWithContentRect:_hudView.frame
                                           styleMask:NSWindowStyleMaskBorderless
                                             backing:NSBackingStoreBuffered defer:NO];
        [_hud setBackgroundColor:[NSColor clearColor]];
        _hud.opaque = NO;
        _hud.hasShadow = NO;
        _hud.level = kCGDesktopIconWindowLevel;
        _hud.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces
                                | NSWindowCollectionBehaviorStationary
                                | NSWindowCollectionBehaviorIgnoresCycle;
        _hud.animationBehavior = NSWindowAnimationBehaviorNone;
        _hud.excludedFromWindowsMenu = YES;
        _hud.contentView = _hudView;
    }
    // 报"你看到的框"，不是"存档里的框"：开着透视时卡片矩形和实际可见的四角能差几十 pt
    NSRect win = main.frame;
    NSScreen *sc = main.screen ?: [NSScreen mainScreen];
    CGFloat winCGY = sc.frame.size.height - NSMaxY(win);
    DeskCardView *cardView = (DeskCardView *)main.contentView;
    DeskQuad q = [cardView currentQuad];
    CGFloat xs[4] = { q.tl.x, q.tr.x, q.br.x, q.bl.x };
    CGFloat ys[4] = { q.tl.y, q.tr.y, q.br.y, q.bl.y };
    CGFloat minX = MIN(MIN(xs[0], xs[1]), MIN(xs[2], xs[3]));
    CGFloat maxX = MAX(MAX(xs[0], xs[1]), MAX(xs[2], xs[3]));
    CGFloat minY = MIN(MIN(ys[0], ys[1]), MIN(ys[2], ys[3]));
    CGFloat maxY = MAX(MAX(ys[0], ys[1]), MAX(ys[2], ys[3]));
    CGFloat left = win.origin.x + minX;
    CGFloat top = winCGY + (win.size.height - maxY);
    NSRect card = NSMakeRect(left, top, maxX - minX, maxY - minY);
    NSString *readout = [NSString stringWithFormat:@"%.0f,%.0f · %.0f×%.0f · 屏 %.0f×%.0f 可视 %.0f×%.0f",
                         card.origin.x, card.origin.y, card.size.width, card.size.height,
                         sc.frame.size.width, sc.frame.size.height,
                         sc.visibleFrame.size.width, sc.visibleFrame.size.height];
    BOOL dirty = _places.pendingCount > 0;
    NSString *status = _layoutLocked ? @"已锁定"
        : (dirty ? @"未保存" : (_savedStamp.length ? [@"已保存 " stringByAppendingString:_savedStamp] : @"已对齐存档"));
    NSSize hs = [DeskHudView sizeForReadout:readout status:status];
    _hudView.readout = readout;
    _hudView.status = status;
    _hudView.dirty = dirty;
    [_hud setContentSize:hs];
    // 等宽数字下"372,77"和"405,131"一样宽，窗口尺寸不变就不会重画 —— 必须自己标脏
    [_hudView setNeedsDisplay:YES];
    // 胶囊贴在"可见框"下沿外 8pt：CG 的 y 朝下，转回 AppKit 的左上锚点
    CGFloat hudTop = sc.frame.size.height - NSMaxY(card) - 8.0;
    [_hud setFrameTopLeftPoint:NSMakePoint(NSMidX(card) - hs.width / 2.0, hudTop)];
    [_hud orderFrontRegardless];
}

// 拖动只进"待保存"，点保存才写档：系统迁移窗口永远进不了这一层
- (void)saveCurrentPlace:(id)sender {
    if (![_places commitPending]) {
        DeskLog(@"没有待保存的拖动");
        [self updateHud];
        return;
    }
    [self saveConfig];
    NSDateFormatter *df = [NSDateFormatter new];
    df.dateFormat = @"HH:mm";
    _savedStamp = [df stringFromDate:[NSDate date]];
    DeskLog(@"已保存档位位置 %@", _savedStamp);
    [self updateHud];
}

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

- (void)resetCardPlace:(id)sender {
    [self resetPlaceStore:_places kind:DeskPlaceKindPanel];
    [self reassertFrames];
    DeskLog(@"卡片恢复默认摆位（右上 16/16）");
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
    for (NSWindow *w in _windows) {
        NSView *v = w.contentView;
        if ([v isKindOfClass:[DeskCardView class]]) ((DeskCardView *)v).locked = _layoutLocked;
    }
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
}

// 「调整位置并锁定后，该位置即作为默认位置」：
// 卡片拖动只挂"待保存"，锁定这一刻替它点一次保存；其余两块拖完即落档，这里再按
// 当前窗口校准一遍，保证"看得见的窗口"和"重启后去的地方"是同一个。
- (void)captureAllPlaces {
    // 隐藏中的窗口没有可调整的现场：不按它们回写，免得离屏窗的 w.screen 退化成主屏、
    // 把主屏档位覆盖成别块屏的坐标。卡片的"待保存"仍照常提交。
    for (NSWindow *w in _windows) if (w.isVisible) [self recordPendingPlaceInWindow:w];
    BOOL hadPending = [_places commitPending];
    for (NSWindow *w in _monitorWindows) if (w.isVisible) [self saveMonitorPlaceInWindow:w];
    for (NSWindow *w in _creditsWindows) if (w.isVisible) [self saveCreditsPlaceInWindow:w];
    for (NSWindow *w in _payWindows) if (w.isVisible) [self savePayPlaceInWindow:w];
    [self saveConfig];
    DeskLog(@"锁定位置：四块当前摆位已落档%@", hadPending ? @"（含卡片的待保存）" : @"");
}

- (void)toggleLayoutLock:(id)sender {
    (void)sender;
    _layoutLocked = !_layoutLocked;
    if (_layoutLocked) [self captureAllPlaces];
    [self applyLayoutLockToViews];
    [self saveConfig];
    [self syncMenu];
    [self updateHud];
    DeskLog(@"全局布局锁定：%@（四块组件%@拖动）",
            _layoutLocked ? @"开" : @"关", _layoutLocked ? @"不可" : @"可以");
}

- (void)applyModel {
    NSUInteger i = 0;
    _applying = YES;
    for (NSScreen *screen in [NSScreen screens]) {
        if (i >= _windows.count) break;
        NSWindow *w = _windows[i++];
        DeskCardView *card = (DeskCardView *)w.contentView;
        // 被应用窗口完全盖住时只校正窗口位置，不重排/重画卡片。
        // 卡片每 10 秒的一次全量 CoreText + 壁纸重绘在不可见时是纯白烧，
        // 实测正是盖着时那 3~4% 的尖峰。切回桌面由 occlusion 通知补一次 updateModel。
        BOOL covered = WidgetWindowCovered(w);
        if (!covered) {
            [card updateModel:_model];   // 内部会重预渲染 Stand 素材
        }
        NSRect frame = [self frameForSize:[DeskPanelView sizeForModel:_model] screen:screen];
        if (!NSEqualRects(w.frame, frame)) [w setFrame:frame display:!covered animate:NO];
        if (!covered) [card setNeedsDisplay:YES];      // 背景采样图要跟位置与壁纸变化走
    }
    _applying = NO;
    [self updateHud];
}

// 卡片重新露出来时补一次内容更新（被盖住期间跳过了 updateModel）
- (void)mainOcclusionChanged:(NSNotification *)note {
    NSWindow *w = note.object;
    if (![w isKindOfClass:[NSWindow class]]) return;
    if (!(w.occlusionState & NSWindowOcclusionStateVisible)) return;
    if ([_windows indexOfObjectIdenticalTo:w] == NSNotFound) return;
    NSView *v = w.contentView;
    if ([v isKindOfClass:[DeskCardView class]]) [(DeskCardView *)v updateModel:_model];
}

- (void)reload {
    if ([NSScreen screens].count != _windows.count) { [self rebuildWindows]; return; }
    _model = [self loadModel];
    [self applyModel];
}

// 卡片和活动监视器必须显示同一拍快照：10 秒一次的系统采样出来后，把总量读数一并推给
// 活动监视器并重绘，不再等它自己那一拍。否则并排看时，一个是刚采的、一个最多差 10 秒。
- (void)pushStatsToMonitor:(DeskStats *)st {
    if (!st || _monitorHidden) return;
    for (NSWindow *w in _monitorWindows) {
        DeskMonitorView *v = (DeskMonitorView *)w.contentView;
        if (![v isKindOfClass:[DeskMonitorView class]]) continue;
        v.totalCPU = st.cpu;
        v.totalMemUsed = st.memUsed;
        v.totalMemPhys = st.memTotal;
        v.totalNetRecv = st.netRecv;
        v.totalNetSend = st.netSend;
        v.totalGPU = st.gpu;
        v.gpuName = st.gpuName;
        v.gpuCores = st.gpuCores;
        v.gpuMemInUse = st.gpuMemInUse;
        v.gpuMemAlloc = st.gpuMemAlloc;
        // 不在这里单独重画：活动监视器自己的 10 秒那一拍会用同一份 _lastStats 更新
        // 并 updateRows；两处各画一次等于每 10 秒白画一张整卡。
    }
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

// 系统指标每拍都要重画，油价数据只在文件变化时重建
- (void)refreshStats {
    _lastStatsAt = [NSDate date].timeIntervalSince1970;
    DeskStats *s = [_sys sample];
    _lastStats = s;
    [_model updateStats:s];
    [self applyModel];
    [self pushStatsToMonitor:s];
    if (++_tick % 6 == 0) {   // 10 秒一拍 × 6 ≈ 每分钟留一条轨迹，证明在持续取数而不是停在某一帧
        DeskLog(@"刷新 CPU=%.0f%%（%.0fs 窗口） GPU=%.0f%% 内存=%.1f/%.0fGiB 磁盘读=%.1f 写=%.1f MB/s",
                s.cpu, s.cpuWindow, s.gpu, s.memUsed / 1073741824.0, s.memTotal / 1073741824.0,
                s.diskRead / 1e6, s.diskWrite / 1e6);
    }
}

- (void)startPolling {
    // 监听目录收不到"原地覆盖同一个文件"的写入，监听文件又会在原子替换后失效，
    // 所以轮询 mtime+size：任何写入方式（cp、编辑器保存、mv 替换）都能覆盖。
    // 文件检查 2 秒一次（很便宜）；系统指标采样重，10 秒一次，和活动监视器那一拍对齐。
    [NSTimer scheduledTimerWithTimeInterval:2.0 target:self selector:@selector(pollFile)
                                   userInfo:nil repeats:YES];
}

- (void)pollFile {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSString *stamp = [self currentStamp];
    BOOL same = (stamp && _stamp) ? [stamp isEqualToString:_stamp] : (stamp == _stamp);
    if (!same) {
        _stamp = stamp;
        [self reload];
    }
    if (_lastStatsAt == 0 || now - _lastStatsAt >= 10.0) [self refreshStats];
}

#pragma mark - 拖拽后归位

// 只有 DeskCardView 的 mouseDragged 会调到这里，所以进来的必然是用户亲手拖的。
// 存档不动，只挂"待保存"；点「保存」才落档
- (void)recordPendingPlaceInWindow:(NSWindow *)w {
    if (!w) return;
    NSScreen *screen = w.screen ?: [NSScreen mainScreen];
    NSRect vf = screen.visibleFrame;
    NSSize cardSize = [DeskPanelView sizeForModel:_model];
    NSRect f = w.frame;
    NSRect cf = NSInsetRect(f, (f.size.width - cardSize.width) / 2.0,
                            (f.size.height - cardSize.height) / 2.0);
    DeskPlace p = DeskPlaceFromFrame(cf, cardSize, vf);
    [_places setPending:p forKey:[_places keyForScreen:screen]];
    [self updateHud];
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
        NSString *newKey = [_places keyForScreen:screen];
        if (!oldKey.length || !newKey.length || [oldKey isEqualToString:newKey]) continue;
        DeskPlace p = [_places placeForKey:oldKey];
        [_places setPlace:p forKey:newKey];
        [_places setPlace:p forKeysMatchingDisplayID:displayID];
        p = [_monitorPlaces placeForKey:oldKey];
        [_monitorPlaces setPlace:p forKey:newKey];
        [_monitorPlaces setPlace:p forKeysMatchingDisplayID:displayID];
        p = [_creditsPlaces placeForKey:oldKey];
        [_creditsPlaces setPlace:p forKey:newKey];
        [_creditsPlaces setPlace:p forKeysMatchingDisplayID:displayID];
        DeskLog(@"分辨率变化：%@ → %@，三块按当前锚点搬到新档位（旧档位同步）", oldKey, newKey);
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
    DeskLog(@"屏幕配置真的变了：%@ —— 重建四块组件的窗口", sig);
    [self rebuildWindows];
    // 第三块组件也必须跟着重建：屏幕参数一变，存档里的档位可能整体落空（窗口留在旧屏幕上），
    // 上一版这里漏了活动监视器，它就成了"改完外观后不再刷新"的那种幽灵窗口
    [self rebuildMonitorWindows];
    [self rebuildCreditsWindows];
    [self rebuildPayWindows];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self reassertAllFrames]; });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2.5 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [self reassertAllFrames]; });
}

- (void)reassertFrames {
    if (_hidden) return;
    _applying = YES;
    NSUInteger i = 0;
    for (NSScreen *screen in [NSScreen screens]) {
        if (i >= _windows.count) break;
        NSWindow *w = _windows[i++];
        [w setFrame:[self frameForSize:[DeskPanelView sizeForModel:_model] screen:screen]
             display:YES animate:NO];
    }
    _applying = NO;
}

// 三块组件都要压住"系统迟到的迁移"。以前这件事是 rebuild 顺带做到的（重建 = 按存档重新
// 摆一遍）；现在不重建了，就得自己把三块的位置按存档重申一遍 —— 只搬窗口，不销毁视图。
- (void)reassertAllFrames {
    [self reassertFrames];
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

    // ---- 组件 1：卡片面板（系统状态）----
    NSMenu *card = [[NSMenu alloc] initWithTitle:@"卡片面板"];
    _cardItem = DeskAddAction(card, @"显示 / 隐藏", self, @selector(toggleHidden:));
    [card addItem:NSMenuItem.separatorItem];
    DeskAddAction(card, @"保存当前位置（拖完再点）", self, @selector(saveCurrentPlace:));
    DeskAddAction(card, @"恢复默认位置（右上）", self, @selector(resetCardPlace:));
    [card addItem:NSMenuItem.separatorItem];
    _editItem = DeskAddAction(card, @"调角模式", self, @selector(toggleEditing:));
    DeskAddAction(card, @"复位角点", self, @selector(resetQuad:));
    [self addSubmenuTo:menu title:@"卡片面板（系统状态）" menu:card];

    // ---- 组件 3：活动监视器 ACTIVITY（每进程负载四榜）----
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
    [self addSubmenuTo:mon title:@"摆到（不用按住拖）"
                  menu:(_monitorCornerMenu = [self cornerMenuForTitle:@"摆到"
                                                              action:@selector(moveMonitorToCorner:)])];
    {   // 四角只能贴边；要到屏幕中间或半个为位置，用九宫格一次到位
        NSMenu *grid = [[NSMenu alloc] initWithTitle:@"九宫格"];
        static const char *gn[9] = { "左上", "上中", "右上", "左中", "正中", "右中", "左下", "下中", "右下" };
        for (int i = 0; i < 9; i++) {
            NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:gn[i]]
                                                        action:@selector(placeMonitorAtCell:) keyEquivalent:@""];
            it.tag = i;
            [grid addItem:it];
        }
        [self addSubmenuTo:mon title:@"九宫格摆位（不用按住拖）" menu:grid];
    }
    {   // 摆到只能贴四个角，微调才能放到任意位置：拖不动时这条是完整出路
        NSMenu *nudge = [[NSMenu alloc] initWithTitle:@"微调"];
        static const char *nn[4] = { "左移 20pt", "右移 20pt", "上移 20pt", "下移 20pt" };
        for (int i = 0; i < 4; i++) {
            NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:[NSString stringWithUTF8String:nn[i]]
                                                        action:@selector(nudgeMonitor:) keyEquivalent:@""];
            it.tag = i;
            [nudge addItem:it];
        }
        [self addSubmenuTo:mon title:@"微调 20pt（不用按住拖）" menu:nudge];
    }
    DeskAddAction(mon, @"恢复默认位置（右下）", self, @selector(resetMonitorPlace:));
    DeskAddAction(mon, @"自检：模拟拖 30pt（不用真鼠标）", self, @selector(selfTestMonitorDrag:));
    [mon addItem:NSMenuItem.separatorItem];
    _monitorEditItem = DeskAddAction(mon, @"调角模式", self, @selector(toggleMonitorEditing:));
    DeskAddAction(mon, @"复位角点", self, @selector(resetMonitorQuad:));
    DeskAddAction(mon, @"打开原生活动监视器", self, @selector(openActivityMonitor:));
    [self addSubmenuTo:menu title:@"活动监视器 ACTIVITY（CPU · 内存 · 能耗 · 网络）" menu:mon];

    // ---- 组件 4：签到中心 CREDITS（四平台槽）----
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

    [cred addItem:NSMenuItem.separatorItem];
    _creditsItem = DeskAddAction(cred, @"显示 / 隐藏", self, @selector(toggleCreditsHidden:));
    DeskAddAction(cred, @"恢复默认位置（左上）", self, @selector(resetCreditsPlace:));
    _creditsCenterMenuItem = [self addSubmenuTo:menu title:@"签到中心 CREDITS" menu:cred];
    DeskLog(@"签到菜单：MiniMax（OAuth 自动续期）+ Trae（本机 storage.json，IDE 关闭时自动续期）+ Qoder（PT → 官方活动接口）+ WorkBuddy（浏览器登录 → 签到接口）；每平台独立签到");

    NSMenu *pay = [[NSMenu alloc] initWithTitle:@"金钱计数器"];
    pay.autoenablesItems = NO;
    _payItem = DeskAddAction(pay, @"显示 / 隐藏", self, @selector(togglePayHidden:));
    DeskAddAction(pay, @"恢复默认位置（左下）", self, @selector(resetPayPlace:));
    _paySalaryItem = DeskAddAction(pay, @"设置月薪…", self, @selector(setPaySalary:));
    _paySalaryStatusItem = [[NSMenuItem alloc] initWithTitle:@"月薪基数：—" action:NULL keyEquivalent:@""];
    _paySalaryStatusItem.enabled = NO;
    [pay addItem:_paySalaryStatusItem];
    [pay addItem:NSMenuItem.separatorItem];
    _holidaySyncItem = DeskAddAction(pay, @"同步节假日日历（模型）", self, @selector(syncHolidays:));
    _holidayStatusItem = [[NSMenuItem alloc] initWithTitle:@"日历：—" action:NULL keyEquivalent:@""];
    _holidayStatusItem.enabled = NO;
    [pay addItem:_holidayStatusItem];
    [self addSubmenuTo:menu title:@"金钱计数器 PAY" menu:pay];

    [menu addItem:NSMenuItem.separatorItem];

    // ---- 全局 ----
    // 外观只有这一处入口（2026-11-19）：四块组件共用一档，选完全部即时生效。
    // 单块组件里不再挂「外观」子菜单，免得出现「卡片换了、监视器没换」的错位。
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

    // 临时：二分定位用。四个可辨认的形状，各测一个变量：
    //   ● circle.fill + DeskBoard 这套大菜单
    //   ■ square.fill + 简单菜单
    _statusItem.menu = menu;
    [self syncMenu];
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
    _statusItem.button.appearsDisabled = _hidden;
    // 一键项跟着三块实时走：已经全隐/全显就把对应那项置灰。单块 setter 都会调 syncMenu，
    // 所以用户单独显示/隐藏任意一块后，这两项的可用性会自动改回来，不需要另记一个全局状态。
    BOOL allHidden = _hidden && _monitorHidden && _creditsHidden && _payHidden;
    BOOL allShown = !_hidden && !_monitorHidden && !_creditsHidden && !_payHidden;
    _hideAllItem.enabled = !allHidden;
    _showAllItem.enabled = !allShown;
    for (NSMenuItem *it in _styleMenu.itemArray) {
        it.state = it.tag == _style ? NSControlStateValueOn : NSControlStateValueOff;
    }
    _cardItem.state = _hidden ? NSControlStateValueOff : NSControlStateValueOn;
    _editItem.state = _editing ? NSControlStateValueOn : NSControlStateValueOff;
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
    _holidayStatusItem.title = [self holidayStatusText];
    _holidaySyncItem.enabled = !_holidaySync.isSyncing;
    if (_credits) {
        DeskCreditsCenterSnapshot *cc = _creditsCenter
            ?: [DeskCreditsCenterSnapshot centerWithMiniMax:_credits.snapshot
                                                       trae:_trae.snapshot
                                                      qoder:_qoder.snapshot
                                                  workbuddy:_workbuddy.snapshot];
        DeskCreditsSnapshot *cs = _credits.snapshot;
        _creditsCenterMenuItem.title = [NSString stringWithFormat:@"签到中心 CREDITS（%ld/4 已接入）",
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
    // 卡片面板：尺寸和 HUD 胶囊判定都跟着档位走，整批重建最稳
    [self rebuildWindows];
    // 活动监视器 / 签到 / 金钱：原地换档 + 重算窗影，不重建窗口，拖过的摆位不受影响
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
    // 浮层本身不随外观换材质，只保证换完仍压在卡片之上
    if (_payHoverWindow.isVisible) [_payHoverWindow orderFrontRegardless];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"统一外观改为 %ld（四块组件一起切）", (long)_style);
}

// 开关调角会改变窗口外框（要留出拖角余量），所以整批重建而不是原地改。
- (void)toggleEditing:(id)sender {
    _editing = !_editing;
    [self rebuildWindows];
    [self syncMenu];
    DeskLog(@"卡片调角模式：%@", _editing ? @"开" : @"关");
}

// 四角位移各存各的，复位只归卡片自己
- (void)resetQuad:(id)sender {
    _quad = DeskQuadOffsetsZero();
    [self applyQuadFromCard:_quad];
    [self rebuildWindows];
    DeskLog(@"卡片角点已复位");
}

- (void)toggleHidden:(id)sender {
    _hidden = !_hidden;
    for (NSWindow *w in _windows) {
        if (_hidden) [w orderOut:nil]; else [w orderFrontRegardless];
    }
    [self updateHud];
    [self saveConfig];
    [self syncMenu];
    DeskLog(@"切换显示：%@", _hidden ? @"隐藏" : @"显示");
}

// 一键全显/全隐：三块的状态先一次性改完，再统一落一次窗口显示。
// 不能连着调三个单块 setter —— 中间态会被 30s/60s 的「同层顶回」定时器看到，
// 已经 orderOut 的窗口又被顶回来，看起来就是"隐藏了一半"。
// 三块当前状态对应的窗口显示，唯一出口（自检恢复初始状态也走这里）
- (void)applyAllWidgetVisibility {
    for (NSWindow *w in _windows) {
        if (_hidden) [w orderOut:nil]; else [w orderFrontRegardless];
    }
    [self updateHud];
    [self applyMonitorVisibility];
    [self applyCreditsVisibility];
    [self applyPayVisibility];
}

- (void)setAllWidgetsHidden:(BOOL)hidden {
    _hidden = hidden;
    _monitorHidden = hidden;
    _creditsHidden = hidden;
    _payHidden = hidden;

    [self applyAllWidgetVisibility];
    [self saveConfig];               // 一次落盘，四个键一起写
    [self syncMenu];
    if (hidden) {
        [_payTimer invalidate];
        _payTimer = nil;
    } else {
        [self payTick:nil];
    }
    DeskLog(@"一键%@：卡片=%@ 监视器=%@ 签到=%@ 金钱=%@",
            hidden ? @"全部隐藏" : @"全部显示",
            _hidden ? @"隐" : @"显",
            _monitorHidden ? @"隐" : @"显", _creditsHidden ? @"隐" : @"显",
            _payHidden ? @"隐" : @"显");
}

- (void)hideAllWidgets:(id)sender { (void)sender; [self setAllWidgetsHidden:YES]; }
- (void)showAllWidgets:(id)sender { (void)sender; [self setAllWidgetsHidden:NO]; }

// 自检用：三块窗口到底有没有上屏，比看菜单对勾硬。=7 档会按 初始 → 全隐 → 全显 → 恢复
// 打四行，任何一块没跟着动，窗口数当场就能看出来。
- (void)logAllWidgetVisibility:(NSString *)tag {
    NSInteger card = 0, mon = 0, cred = 0, pay = 0;
    for (NSWindow *w in _windows) if (w.isVisible) card++;
    for (NSWindow *w in _monitorWindows) if (w.isVisible) mon++;
    for (NSWindow *w in _creditsWindows) if (w.isVisible) cred++;
    for (NSWindow *w in _payWindows) if (w.isVisible) pay++;
    DeskLog(@"自检 全显隐 %@：上屏 卡片=%ld 监视器=%ld 签到=%ld 金钱=%ld | 存档 %d%d%d%d | 菜单 全隐可用=%d 全显可用=%d",
            tag, (long)card, (long)mon, (long)cred, (long)pay,
            _hidden, _monitorHidden, _creditsHidden, _payHidden,
            _hideAllItem.enabled, _showAllItem.enabled);
}

- (void)openDataDir:(id)sender {
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:[self dataDir]]];
}

- (void)quit:(id)sender { [_hist flushIfNeeded]; [NSApp terminate:nil]; }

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