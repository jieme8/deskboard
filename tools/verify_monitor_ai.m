// 告警解读的回归断言：纯逻辑、不联网、不开窗。用法：verify_monitor_ai
//
// 断言的是「模型的话到底能不能进界面」这条硬规矩：
// 数字回指、禁数字禁单位、置信度本地复核，外加边沿检测与冷却。
#import <Foundation/Foundation.h>
#import "monitor_alert.h"
#import "monitor_ai.h"
#import "monitor_view.h"
#import "monitor_insight.h"
#import "sysmon.h"
#import "procs.h"

static int gFail = 0;
static int gPass = 0;

static void ok(BOOL cond, NSString *what) {
    if (cond) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n", what.UTF8String);
}

static void eqStr(NSString *got, NSString *want, NSString *what) {
    if ((got == want) || [got isEqualToString:want]) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %s\n      实得 %s\n",
            what.UTF8String, want.UTF8String, got.UTF8String);
}

static void eqInt(long got, long want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %ld\n      实得 %ld\n", what.UTF8String, want, got);
}

static void eqDouble(double got, double want, double eps, NSString *what) {
    if (fabs(got - want) <= eps) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %.4f\n      实得 %.4f\n", what.UTF8String, want, got);
}

static void eqBool(BOOL got, BOOL want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %s\n      实得 %s\n", what.UTF8String,
            want ? "是" : "否", got ? "是" : "否");
}

// —— 造一个快照 ——
static DeskAlertSnapshot *MakeSnap(BOOL spread) {
    DeskAlertSnapshot *s = [[DeskAlertSnapshot alloc] init];
    s.metric = DeskMonitorMetricCPU;
    s.metricName = @"CPU 10s";
    s.fraction = 0.96;
    s.highThreshold = 70;
    s.criticalThreshold = 90;
    s.valueText = @"96%（占整机）";
    s.cpuTemp = 91.2;
    s.topNames = @[@"Trae Helper", @"com.apple.WebKit.GPU", @"Google Chrome"];
    s.topValues = @[@"78.0%", @"7.4%", @"6.1%"];
    s.topShare = spread ? 13.0 : 78.0;
    s.spreadOut = spread;
    s.timestamp = 1700000000;
    return s;
}

#pragma mark - 档位与边沿

static void testLevels(void) {
    DeskTotalConfig cfg = DeskTotalConfigDefault();
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, 0.42, cfg),
          DeskAlertLevelNone, @"CPU 42% 不该报警");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, 0.70, cfg),
          DeskAlertLevelHigh, @"CPU 70% 应进黄区");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, 0.96, cfg),
          DeskAlertLevelCritical, @"CPU 96% 应进红区");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, -1, cfg),
          DeskAlertLevelNone, @"哨兵 -1 不该报警");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricMemory, 0.80, cfg),
          DeskAlertLevelHigh, @"内存 80% 应进黄区");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricMemory, 0.92, cfg),
          DeskAlertLevelCritical, @"内存 92% 应进红区");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricEnergy, 0.50, cfg),
          DeskAlertLevelNone, @"能耗 50% 不该报警");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricNetwork, 0.70, cfg),
          DeskAlertLevelHigh, @"网络 70% 应进黄区");
    // 阈值跟卡面同源：改了配置，判定跟着改
    DeskTotalConfig hi = cfg; hi.cpu = (DeskMetricThreshold){ 50.0, 95.0 };
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, 0.60, hi),
          DeskAlertLevelHigh, @"阈值改成 50 后 CPU 60% 应进黄区");
    eqInt(DeskAlertLevelForFraction(DeskMonitorMetricCPU, 0.96, hi),
          DeskAlertLevelCritical, @"阈值改成 50/95 后 CPU 96% 已到很高线");
}

static void testEdges(void) {
    DeskAlertTracker *t = [[DeskAlertTracker alloc] init];
    t.cooldown = 600;
    // 进黄区：触发
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1000], YES,
           @"进黄区应触发一次");
    // 还在黄区：不再触发（防抖）
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1010], NO,
           @"黄区里再喂一拍不该重复触发");
    // 进红区：升级触发
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelCritical now:1020], YES,
           @"进红区应再触发一次");
    // 冷却期内：即使升到更高档也不触发
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelCritical now:1100], NO,
           @"冷却期内不该再触发");
    // 掉回线下：重新武装
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelNone now:1200], NO,
           @"掉回线下不该触发");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1300], NO,
           @"重新武装后还在冷却期内，不触发");
    // 冷却过后再进黄区：触发
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelNone now:1700], NO,
           @"再掉回线下");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1800], YES,
           @"冷却过后再进黄区应触发");
    // 升级不受冷却压制：黄区报过之后进红区，必须立刻再报一次
    ok([t shouldTriggerMetric:DeskMonitorMetricEnergy level:DeskAlertLevelHigh now:1900], @"能耗进黄区应触发");
    ok([t shouldTriggerMetric:DeskMonitorMetricEnergy level:DeskAlertLevelCritical now:1910], @"能耗十秒后进红区应立刻再触发");
    // 别的指标互不影响
    eqBool([t shouldTriggerMetric:DeskMonitorMetricMemory level:DeskAlertLevelHigh now:1810], YES,
           @"另一个指标不该受冷却影响");
    eqInt((long)[t levelForMetric:DeskMonitorMetricCPU], DeskAlertLevelHigh, @"当前档位应记住");
    ok([t lastTriggerAtForMetric:DeskMonitorMetricCPU] > 0, @"应记住上次触发时刻");
}

#pragma mark - 本地结论

static void testLocal(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);
    NSString *head = DeskAlertLocalHeadline(s);
    ok(head.length > 0, @"本地结论应有一句话");
    ok([head containsString:@"Trae Helper"], @"本地结论要点名榜首进程");
    ok(DeskAlertLocalPlain(s).length > 0, @"本地说明不为空");
    eqInt((long)DeskAlertLocalAdvice(s).count, 2, @"本地应给两条建议");

    DeskAlertSnapshot *sp = MakeSnap(YES);
    ok([DeskAlertLocalHeadline(sp) containsString:@"找不出"], @"分散时本地结论要说归不了因");
    ok([DeskAlertLocalAdvice(sp).firstObject containsString:@"任务"], @"分散时建议是看任务不是关程序");
    eqBool(DeskAlertIsSpreadOut(13.0), YES, @"13% 应算分散");
    eqBool(DeskAlertIsSpreadOut(78.0), NO, @"78% 不算分散");
}

#pragma mark - 载荷

static void testPayload(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);
    NSString *p = DeskAlertAIPayloadText(s);
    ok([p containsString:@"指标: CPU 10s"], @"载荷要有指标名");
    ok([p containsString:@"现在: 96%（占整机）"], @"载荷要有当前读数");
    ok([p containsString:@"阈值: 过高 70% / 很高 90%"], @"载荷要有两道阈值");
    ok([p containsString:@"CPU 温度: 91.2°C"], @"载荷要有温度");
    ok([p containsString:@"Trae Helper 78.0%"], @"载荷要带榜首进程和它的份额");
    ok([p rangeOfString:@"{"].location == NSNotFound, @"载荷不该是 JSON（/ 会被转义成 \\/）");
    NSArray *msgs = DeskAlertAIMessages(s);
    eqInt((long)msgs.count, 2, @"消息应是 system + user 两条");
    eqStr(msgs[0][@"role"], @"system", @"第一条应是 system");
    ok([msgs[0][@"content"] containsString:@"一个字都不能出现数字"], @"system prompt 要写死禁数字");
    ok([msgs[0][@"content"] containsString:@"顺序固定"], @"system prompt 要写死顺序");
}

#pragma mark - 解析与硬校验

static NSString *Wrap(NSString *json) {
    return [NSString stringWithFormat:@"好的，这是结果：\n```json\n%@\n```\n希望有帮助。", json];
}

static void testParse(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);

    // 正常：2026-11-27 真跑出来的原话
    NSString *real = @"{\"headline\":\"Trae 辅助进程拖高整机负载\","
                     @"\"plain\":\"它占用了大半处理器资源，是这次告警的主要来源，系统温度也明显偏高。\","
                     @"\"advice\":[\"先保存工作，再退出 Trae 观察\",\"若温度不降，检查散热和后台程序\"],"
                     @"\"confidence\":\"ok\"}";
    NSString *why = nil;
    DeskAlertAIVerdict *v = DeskAlertAIParseResponse(Wrap(real), s, &why);
    ok(v != nil, @"真跑的原话应该通过校验");
    if (v) {
        eqStr(v.headline, @"Trae 辅助进程拖高整机负载", @"标题应原样");
        eqStr(v.confidence, @"ok", @"置信度应是证据充分");
        eqInt((long)v.advice.count, 2, @"两条建议");
    }

    // 裸 JSON（没裹代码块）也要能解
    ok(DeskAlertAIParseResponse(real, s, NULL) != nil, @"裸 JSON 也应通过");

    // 缺字段
    ok(DeskAlertAIParseResponse(@"{\"headline\":\"只有标题\"}", s, NULL) == nil, @"缺 plain 应丢弃");
    ok(DeskAlertAIParseResponse(@"{\"plain\":\"只有正文\"}", s, NULL) == nil, @"缺 headline 应丢弃");
    ok(DeskAlertAIParseResponse(@"{\"headline\":\"标题\",\"plain\":\"正文\",\"advice\":[],\"confidence\":\"ok\"}",
                                s, NULL) == nil, @"没建议应丢弃");
    ok(DeskAlertAIParseResponse(@"不是 JSON", s, NULL) == nil, @"不是 JSON 应丢弃");
    ok(DeskAlertAIParseResponse(@"", s, NULL) == nil, @"空回复应丢弃");

    // 太长
    NSString *longHead = [@"" stringByPaddingToLength:60 withString:@"长" startingAtIndex:0];
    NSString *tooLong = [NSString stringWithFormat:@"{\"headline\":\"%@\",\"plain\":\"正文\",\"advice\":[\"建议\"],\"confidence\":\"ok\"}", longHead];
    ok(DeskAlertAIParseResponse(tooLong, s, NULL) == nil, @"标题太长应丢弃");

    // 禁数字：复述本地读数
    NSString *withLocalNum = @"{\"headline\":\"处理器占用 96\",\"plain\":\"正文\",\"advice\":[\"建议\"],\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withLocalNum, s, &why) == nil, @"复述本地读数应丢弃");
    ok([why containsString:@"读数"], @"应说清是复述了读数");

    // 数字回指：写了本地没有的数
    NSString *withFakeNum = @"{\"headline\":\"编译器拉到 92\",\"plain\":\"正文\",\"advice\":[\"建议\"],\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withFakeNum, s, &why) == nil, @"本地没有的数字应丢弃");
    ok([why containsString:@"没有的数字"], @"应说清是编的数字");

    // 禁单位
    NSString *withUnit = @"{\"headline\":\"处理器占用过高\",\"plain\":\"占了 6.4 GiB 内存\",\"advice\":[\"建议\"],\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withUnit, s, &why) == nil, @"带单位应丢弃");
    ok([why containsString:@"单位"], @"应说清是带了单位");

    // 进程名里的字母不算单位（WebKit.GPU 不能被当成单位）
    NSString *withProcName = @"{\"headline\":\"com.apple.WebKit.GPU 拖高负载\",\"plain\":\"正文\",\"advice\":[\"建议\"],\"confidence\":\"ok\"}";
    ok(DeskAlertAIParseResponse(withProcName, s, NULL) != nil, @"进程名里的 G 不该被当成单位");
}

static void testConfidence(void) {
    DeskAlertSnapshot *normal = MakeSnap(NO);
    DeskAlertSnapshot *spread = MakeSnap(YES);
    eqStr(DeskAlertAIConfidence(@"ok", normal), @"ok", @"归因清楚时保留模型的置信");
    eqStr(DeskAlertAIConfidence(@"ok", spread), @"unk", @"归因不成立时强制降级为无法判断");
    eqStr(DeskAlertAIConfidence(@"warn", normal), @"warn", @"推测档保留");
    eqStr(DeskAlertAIConfidence(@"胡写", normal), @"warn", @"认不出的置信按推测算");
    // 分散时模型给 ok 也要被本地降掉
    NSString *json = @"{\"headline\":\"某个程序造成的\",\"plain\":\"是它造成的\",\"advice\":[\"关掉它\"],\"confidence\":\"ok\"}";
    DeskAlertAIVerdict *v = DeskAlertAIParseResponse(json, spread, NULL);
    ok(v != nil, @"分散场景的回复本身合法");
    if (v) eqStr(v.confidence, @"unk", @"分散场景即便模型说 ok 也要降成无法判断");
}

static void testExtract(void) {
    ok([DeskAlertAIExtractJSON(@"前言 {\"a\":1} 后语") isEqualToString:@"{\"a\":1}"], @"能抽出裸 JSON");
    ok([DeskAlertAIExtractJSON(@"```json\n{\"a\":1}\n```") isEqualToString:@"{\"a\":1}"], @"能抽出代码块里的 JSON");
    ok(DeskAlertAIExtractJSON(@"没有大括号") == nil, @"没 JSON 时给 nil");
    ok(DeskAlertAIExtractJSON(@"") == nil, @"空串给 nil");
}

#pragma mark - 取数与快照（口径跟卡面那条总量条同一份）

static void testFractions(void) {
    DeskTotalConfig cfg = DeskTotalConfigDefault();
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 22.1 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    eqDouble(DeskAlertFractionForMetric(DeskMonitorMetricCPU, st, 0, cfg), 0.96, 1e-6,
             @"CPU 96% 的占比应是 0.96");
    eqDouble(DeskAlertFractionForMetric(DeskMonitorMetricMemory, st, 0, cfg), 22.1/24.0, 1e-6,
             @"内存占比应是已用/物理");
    eqDouble(DeskAlertFractionForMetric(DeskMonitorMetricEnergy, st, 27.3, cfg), 27.3/30.0, 1e-6,
             @"能耗占比应是瓦数/参考功率");
    eqDouble(DeskAlertFractionForMetric(DeskMonitorMetricNetwork, st, 0, cfg),
             (1.24e6+340e3)/cfg.refBandwidth, 1e-6, @"网络占比应是收发/参考带宽");
    st.cpu = -1;
    eqDouble(DeskAlertFractionForMetric(DeskMonitorMetricCPU, st, 0, cfg), -1.0, 1e-9,
             @"未知读数该是 -1");
}

static void testSnapshotMake(void) {
    DeskTotalConfig cfg = DeskTotalConfigDefault();
    DeskStats *st = [[DeskStats alloc] init];
    st.cpu = 96; st.cpuTemp = 91.2;
    st.memUsed = 15.2 * 1073741824.0; st.memTotal = 24.0 * 1073741824.0;
    st.netRecv = 1.24e6; st.netSend = 340e3;
    NSInteger cores = MAX(1, (NSInteger)[NSProcessInfo.processInfo activeProcessorCount]);
    DeskProc *a = [[DeskProc alloc] init];
    a.pid = 8842; a.name = @"Trae Helper"; a.cpu = 78.0 * cores; a.mem = 3.2e9; a.energy = 0.30; a.gpu = 34;
    DeskProc *b = [[DeskProc alloc] init];
    b.pid = 1234; b.name = @"Google Chrome"; b.cpu = 6.1 * cores; b.mem = 6.4e9; b.energy = 0.50; b.gpu = 18;
    DeskAlertSnapshot *snap = DeskAlertSnapshotMake(DeskMonitorMetricCPU, 0.96, st, @[a, b], 10.2, cfg);
    eqStr(snap.metricName, @"CPU 10s", @"指标名");
    eqDouble(snap.highThreshold, 70, 0.01, @"过高线");
    eqDouble(snap.criticalThreshold, 90, 0.01, @"很高线");
    ok([snap.valueText containsString:@"96%"], @"读数文案要带当前值");
    ok([snap.valueText containsString:@"占整机"], @"读数文案要带分母说明");
    eqInt((long)snap.topNames.count, 2, @"Top 进程个数");
    eqStr(snap.topNames.firstObject, @"Trae Helper", @"榜首应是 CPU 最高的那个");
    ok([snap.topValues.firstObject isEqualToString:@"78.0%"], @"榜首读数应换算成占整机");
    eqDouble(snap.topShare, 78.0, 0.01, @"榜首占比");
    eqBool(snap.spreadOut, NO, @"78% 不算分散");
    ok(snap.note.length == 0, @"不分散时不该有说明");

    // 分散：榜首只占一点点
    DeskProc *c = [[DeskProc alloc] init];
    c.pid = 100; c.name = @"kernel_task"; c.cpu = 1.0 * cores; c.mem = 0.9e9; c.energy = 3.40; c.gpu = 0;
    DeskProc *d = [[DeskProc alloc] init];
    d.pid = 188; d.name = @"WindowServer"; d.cpu = 0.5 * cores; d.mem = 1.1e9; d.energy = 2.10; d.gpu = 9;
    // 分散要有一堆低能耗后台进程撑着 —— 榜首只占一成多才叫归不了因
    NSMutableArray<DeskProc *> *many = [NSMutableArray arrayWithObjects:c, d, nil];
    for (NSInteger i = 0; i < 20; i++) {
        DeskProc *bg = [[DeskProc alloc] init];
        bg.pid = 2000 + i; bg.name = [NSString stringWithFormat:@"background%ld", (long)i];
        bg.cpu = 0.1 * cores; bg.mem = 0.1e9; bg.energy = 1.15; bg.gpu = 0;
        [many addObject:bg];
    }
    DeskAlertSnapshot *sp = DeskAlertSnapshotMake(DeskMonitorMetricEnergy, 0.91, st, many, 27.3, cfg);
    eqBool(sp.spreadOut, YES, @"榜首只占 12% 该算分散");
    ok(sp.note.length > 0, @"分散时要有说明（这段会进载荷，决定模型敢不敢下结论）");
    ok([sp.valueText containsString:@"27.3 W"], @"能耗读数文案");
}

#pragma mark - 源码闸

static NSString *ReadSource(NSString *root, NSString *name) {
    return [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:name]
                                   encoding:NSUTF8StringEncoding error:NULL] ?: @"";
}

static void testSourceGate(NSString *root) {
    NSString *mainSrc = ReadSource(root, @"main.m");
    NSString *buildSrc = ReadSource(root, @"build.sh");
    ok(mainSrc.length > 0 && buildSrc.length > 0, @"源码闸：main.m / build.sh 应可读");
    ok([mainSrc containsString:@"checkMonitorAlerts"], @"main.m 应有告警检测");
    // 弹层是**点出来的**：报警只记日志，不弹任何东西
    ok([mainSrc containsString:@"onAlertTap"], @"main.m 应接上「点告警徽章」");
    ok([mainSrc containsString:@"openInsightForMetric"], @"main.m 应有点击后打开解读的入口");
    ok(![mainSrc containsString:@"presentAlertSnapshot"], @"不该再有「报警自动弹层」这条路");
    ok([mainSrc containsString:@"kCGDesktopIconWindowLevel + 1"], @"弹层层级要盖过所有小组件");
    ok(![mainSrc containsString:@"_insightToast"], @"不该再有自动弹出的通知窗口");
    ok([mainSrc containsString:@"shouldTriggerMetric"], @"main.m 应走边沿检测");
    ok([mainSrc containsString:@"#import \"monitor_alert.h\""]
       && [mainSrc containsString:@"#import \"monitor_ai.h\""]
       && [mainSrc containsString:@"#import \"monitor_insight.h\""], @"main.m 应 import 三个新模块");
    // 统一调用口：网络路径只许出现在 model_client.m
    ok(![mainSrc containsString:@"chat/completions"], @"main.m 不许自写模型 endpoint");
    NSString *aiSrc = ReadSource(root, @"monitor_ai.m");
    ok(![aiSrc containsString:@"chat/completions"], @"monitor_ai.m 不许自写模型 endpoint");
    ok([aiSrc containsString:@"DeskModelClient"], @"模型请求应走 DeskModelClient");
    // build.sh：两处编译清单 + 工具 + --check 挂钩
    NSString *checkLine = nil, *mainLine = nil;
    for (NSString *line in [buildSrc componentsSeparatedByString:@"\n"]) {
        if ([line containsString:@"-fsyntax-only"]) checkLine = line;
        if ([line containsString:@"-o \"$APP/Contents/MacOS/$APP_NAME\""]) mainLine = line;
    }
    ok(checkLine.length > 0 && mainLine.length > 0, @"build.sh 应有语法检查与主编译");
    for (NSString *f in @[@"monitor_alert.m", @"monitor_ai.m", @"monitor_insight.m"]) {
        ok([checkLine containsString:f], ([NSString stringWithFormat:@"--check 清单应含 %@", f]));
        ok([mainLine containsString:f], ([NSString stringWithFormat:@"主编译清单应含 %@", f]));
    }
    ok([buildSrc containsString:@"tools/verify_monitor_ai.m"], @"verify_monitor_ai 工具编译清单");
    ok([buildSrc containsString:@"\"$BUILD_DIR/tools/verify_monitor_ai\""], @"--check 应跑 verify_monitor_ai");
    ok([buildSrc containsString:@"tools/preview_insight.m"], @"preview_insight 工具编译清单");
}


#pragma mark - 样式一致性闸（demo 的 CSS 与 AppKit 的常量必须对得上）

// 面板的样式是「一份规格、两处实现」：design/monitor-ai-alert/index.html 那份 CSS
// 是给人看的稿子，monitor_insight.m 是实装的画法。两边各写一遍就一定会漂 ——
// 这道闸把关键值钉住：改了 demo 的 CSS 却没改实装（或反过来），断言当场就红。
static void testStyleParity(NSString *root) {
    NSString *demo = ReadSource(root, @"design/monitor-ai-alert/index.html");
    NSString *impl = ReadSource(root, @"monitor_insight.m");
    ok(demo.length > 0 && impl.length > 0, @"样式闸：demo 与实装源码应可读");

    // demo 的 CSS 里必须有的关键值
    NSArray<NSString *> *demoMust = @[
        @"width:344px", @"padding:16px", @"border-radius:20px",   // 面板外壳
        @"border-radius:13px",                                    // 标题块
        @"border-radius:9px",                                     // chips / 按钮
        @"border-radius:10px",                                    // 证据格
        @"font-size:14.5px", @"font-size:11.5px", @"font-size:10.5px",
        @"--ink:rgba(10,16,26,.985)", @"--hair:rgba(255,255,255,.16)",
        @"--accent:#56B8FA", @"--ai:#C9B8FF",
        @"rgba(86,184,250,.07)", @"rgba(201,184,255,.08)", @"rgba(86,184,250,.4)",
        @"#FFD08A", @"#FFB3B3", @"#A6EBD2", @"#9FB4C8", @"#E7DEFF",
        @"border-left:2px solid rgba(86,184,250,.4)",              // 贡献进程的竖线
        @"color:#8CA8C0", @"animation:blink 1.1s ease-in-out infinite",   // 待办行的呼吸点
    ];
    for (NSString *k in demoMust) {
        ok([demo containsString:k], ([NSString stringWithFormat:@"demo 应含 %@", k]));
    }

    // 实装里必须有的对应常量
    NSArray<NSString *> *implMust = @[
        @"kDeskInsightPanelWidth = 344.0", @"kPanelPad = 16.0", @"kRadius = 20.0",
        @"kHeroRadius = 13.0", @"kChipRadius = 9.0", @"kEvRadius = 10.0", @"kFootRadius = 9.0",
        @"systemFontOfSize:14.5", @"systemFontOfSize:11.5", @"systemFontOfSize:10.5",
        @"10/255.0 green:16/255.0 blue:26/255.0 alpha:0.985",     // 墨底
        @"86/255.0 green:184/255.0 blue:250/255.0",               // accent
        @"201/255.0 green:184/255.0 blue:255/255.0",              // AI 紫
        @"green:208/255.0 blue:138/255.0",                        // warn 药丸字
        @"green:179/255.0 blue:179/255.0",                        // crit 药丸字
        @"green:235/255.0 blue:210/255.0",                        // ok 药丸字
        @"green:180/255.0 blue:200/255.0",                        // unk 药丸字
        @"green:222/255.0 blue:255/255.0",                        // AI 标记字
        @"kContribBarW = 2.0", @"kContribPadL = 9.0",              // 贡献进程竖线
        @"140/255.0 green:168/255.0 blue:192/255.0",                // 待办行的字色
    ];
    for (NSString *k in implMust) {
        ok([impl containsString:k], ([NSString stringWithFormat:@"实装应含 %@", k]));
    }

    // demo 有底部三个按钮，实装也要有（含 ghost 的「关闭」）
    ok([demo containsString:@"打开活动监视器"] && [demo containsString:@"忽略此指标"]
       && [demo containsString:@"关闭"], @"demo 底部应有三个按钮");
    ok([impl containsString:@"打开活动监视器"] && [impl containsString:@"忽略此指标"]
       && [impl containsString:@"@\"关闭\""], @"实装底部应有三个按钮");
    // 面板头：demo 没有 ×，实装也不该有（底部「关闭」就是出口）
    ok(![impl containsString:@"@\"×\""], @"面板头不该画 ×（demo 没有，底部有「关闭」）");
    // 通知：两边都删干净了（改成点徽章才弹层）
    ok(![impl containsString:@"@\"DB\""], @"通知不该画图标块（demo 没有）");
    ok(![impl containsString:@"DeskInsightToastView"], @"实装不该再有通知视图");
    ok(![demo containsString:@"notif"], @"demo 不该再有通知");
    // 行为一致：两边都是「点榜头徽章才弹层」
    ok([demo containsString:@"badge-hit"], @"demo 应有可点的徽章热区");
}


#pragma mark - 点告警徽章的命中判定

static void testAlertTap(void) {
    DeskMonitorView *v = [[DeskMonitorView alloc] initWithRows:@[]];
    v.totalConfig = DeskTotalConfigDefault();
    v.totalCPU = 96;                       // 红区
    NSRect lamp = [v alertLampRectForMetric:DeskMonitorMetricCPU compact:NO];
    ok(!NSIsEmptyRect(lamp), @"告警灯应有位置");
    NSPoint onLamp = NSMakePoint(NSMidX(lamp), NSMidY(lamp));
    eqInt([v alertMetricAtPoint:onLamp], DeskMonitorMetricCPU, @"点在告警灯上应命中该指标");
    eqInt([v alertMetricAtPoint:NSMakePoint(4, 4)], -1, @"点在别处不该命中");
    v.totalCPU = 40;                       // 回到正常区
    eqInt([v alertMetricAtPoint:onLamp], -1, @"没告警时点灯不该命中（平时点徽章什么也不发生）");
}


#pragma mark - 弹层关得掉

static void testCloseAffordances(void) {
    DeskInsightPanelView *v = [[DeskInsightPanelView alloc] initWithFrame:NSMakeRect(0, 0, 344, 500)];
    // 根因：无边框非 key 窗口的第一次点击会被窗口激活吃掉，不实现这个就「点了没反应」
    ok([v acceptsFirstMouse:nil], @"面板必须接受第一次点击（否则「关闭」点了没反应）");
    NSRect open = [v openMonitorButtonRect];
    NSRect ign = [v ignoreButtonRect];
    NSRect cls = [v closeFooterButtonRect];
    ok(!NSIntersectsRect(open, ign), @"「打开活动监视器」和「忽略此指标」不该重叠");
    ok(!NSIntersectsRect(ign, cls), @"「忽略此指标」和「关闭」不该重叠");
    ok(NSMaxX(cls) <= 344.0, @"「关闭」不该超出面板右缘");
    ok(NSWidth(open) > 60.0 && NSWidth(ign) > 60.0, @"两个主按钮不该太窄");
}

int main(int argc, const char *argv[]) {
    NSString *root = argc > 1 ? @(argv[1]) : @".";
    testLevels();
    testFractions();
    testSnapshotMake();
    testEdges();
    testLocal();
    testPayload();
    testParse();
    testConfidence();
    testExtract();
    testAlertTap();
    testCloseAffordances();
    testSourceGate(root);
    testStyleParity(root);
    fprintf(stderr, "\n告警解读断言：%d 通过，%d 失败\n", gPass, gFail);
    return gFail ? 1 : 0;
}
