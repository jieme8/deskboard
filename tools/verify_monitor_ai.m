// 告警解读的回归断言：纯逻辑、不联网、不开窗。用法：verify_monitor_ai
//
// 断言的是「这次越线到底要不要管」这条硬规矩：
// 尖峰不报、意义判定、App 归因、持续多久 / 走势、模型输出能不能进界面。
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
    s.valueMain = @"96%";
    s.valueDetail = @"占整机";
    s.cpuTemp = 91.2;
    s.topNames = @[@"Trae Helper", @"com.apple.WebKit.GPU", @"Google Chrome"];
    s.topValues = @[@"78.0%", @"7.4%", @"6.1%"];
    s.topShare = spread ? 13.0 : 78.0;
    s.spreadOut = spread;
    s.timestamp = 1700000000;
    s.overSeconds = 600;
    s.trendPerMinute = 0.0;
    s.baseline = 20.0;
    s.baselineFraction = 0.20;
    s.baselineCovered = 43200;
    s.appProcNames = @[];
    s.appProcValues = @[];
    if (!spread) {
        s.appName = @"Trae";
        s.appShare = 78.0;
        s.appProcCount = 3;
        s.appPath = @"/Applications/Trae.app";
        s.appSpreadOut = NO;
    } else {
        s.appSpreadOut = YES;
    }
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
    t.settle = 20;
    // 尖峰：越线 10 秒就掉回去，不该报
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1000], NO,
           @"刚越线那一拍不该报");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1010], NO,
           @"撑了 10 秒还不够");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1025], YES,
           @"连续越线满 20 秒应报一次");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1035], NO,
           @"同档不该重复报");
    // 升级不受冷却压制
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelCritical now:1045], YES,
           @"进红区应立刻再报一次");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelCritical now:1100], NO,
           @"红区里不该重复报");
    // 掉回线下：重新武装，但同档重报要过冷却
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelNone now:1200], NO,
           @"掉回线下不该触发");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1210], NO,
           @"重新越线但还没撑够");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1235], NO,
           @"冷却期内同档重报不触发");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricCPU level:DeskAlertLevelHigh now:1700], YES,
           @"冷却过后再进黄区应触发");
    // 别的指标互不影响
    eqBool([t shouldTriggerMetric:DeskMonitorMetricMemory level:DeskAlertLevelHigh now:1300], NO,
           @"另一个指标也要先撑够");
    eqBool([t shouldTriggerMetric:DeskMonitorMetricMemory level:DeskAlertLevelHigh now:1330], YES,
           @"另一个指标撑够后应触发");
    eqInt((long)[t levelForMetric:DeskMonitorMetricCPU], DeskAlertLevelHigh, @"当前档位应记住");
    ok([t lastTriggerAtForMetric:DeskMonitorMetricCPU] > 0, @"应记住上次触发时刻");
    ok([t overSecondsForMetric:DeskMonitorMetricCPU now:1710] > 0, @"应记住这次越线多久了");
    eqBool([t overSecondsForMetric:DeskMonitorMetricEnergy now:1710] > 0, NO,
           @"没越线的指标不该有持续时长");
}

#pragma mark - 意义判定

static void testMeaning(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);

    s.overSeconds = 10;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningNone, @"尖峰（10 秒）不该提示");

    s.overSeconds = 60;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningChill, @"刚越线一分钟：可以放着");

    s.overSeconds = 400;   // 撑够 5 分钟 + 能归因 + 远高于基线
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningAct, @"撑够 5 分钟且归因清楚：值得处理");

    s.trendPerMinute = 8.0;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningAct, @"还在涨但没降频也不烫：仍算值得处理");

    s.thermal = NSProcessInfoThermalStateSerious;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningWorse, @"还在涨且已降频：正在变糟");

    s.thermal = NSProcessInfoThermalStateNominal;
    s.cpuTemp = 96.0;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningWorse, @"还在涨且温度 ≥ 95°C：正在变糟");

    s.cpuTemp = 91.2;
    s.trendPerMinute = 0.0;
    s.appSpreadOut = YES;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningChill, @"归因分散且没到 10 分钟：可以放着");

    s.overSeconds = 700;
    eqInt(DeskAlertMeaningFor(s), DeskAlertMeaningAct, @"撑满 10 分钟无论如何都值得处理");

    // 基线攒不够时，用「已到红线」兜底
    DeskAlertSnapshot *nb = MakeSnap(NO);
    nb.overSeconds = 400;
    nb.baselineFraction = -1.0;
    eqInt(DeskAlertMeaningFor(nb), DeskAlertMeaningAct, @"没基线但已到红线：仍算值得处理");

    // 长期高位：12 小时平均本身就压在线上 → 撑再久也只算「可以放着」，并把平时的水平写出来
    DeskAlertSnapshot *ch = MakeSnap(NO);
    ch.overSeconds = 700;
    ch.baseline = 72.0;
    ch.baselineFraction = 0.72;
    eqInt(DeskAlertMeaningFor(ch), DeskAlertMeaningChill, @"长期高位：撑满 10 分钟也只算可以放着");
    ok([DeskAlertLocalHeadline(ch) containsString:@"平时"], @"长期高位的结论要说平时就这样");
    ok([DeskAlertLocalPlain(ch) containsString:@"72%"], @"长期高位要把平时的水平写出来");
    ok([DeskAlertLocalAdvice(ch).firstObject containsString:@"不用管"], @"长期高位不催你动手");

    eqStr(DeskAlertMeaningText(DeskAlertMeaningAct), @"值得处理", @"档位文案");
    eqStr(DeskAlertMeaningText(DeskAlertMeaningChill), @"可以放着", @"档位文案");
    eqStr(DeskAlertMeaningText(DeskAlertMeaningWorse), @"正在变糟", @"档位文案");
    eqStr(DeskAlertMeaningText(DeskAlertMeaningNone), @"不用管", @"档位文案");
    eqStr(DeskAlertMeaningPill(DeskAlertMeaningAct), @"crit", @"档位药丸");
    eqStr(DeskAlertMeaningPill(DeskAlertMeaningChill), @"ok", @"档位药丸");
}

#pragma mark - 本地结论

static void testLocal(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);
    s.overSeconds = 400;
    NSString *head = DeskAlertLocalHeadline(s);
    ok(head.length > 0, @"本地结论应有一句话");
    ok([head containsString:@"Trae"], @"本地结论要点名那个 App（不是单个进程）");
    ok([DeskAlertLocalPlain(s) containsString:@"分钟"], @"本地说明要写清持续了多久");
    ok([DeskAlertLocalPlain(s) containsString:@"Trae"], @"本地说明要写清是谁");
    NSArray<NSString *> *adv = DeskAlertLocalAdvice(s);
    ok(adv.count >= 2, @"本地应给至少两条建议");
    ok([adv.firstObject containsString:@"打开"], @"主动作是打开查看");
    for (NSString *a in adv) {
        ok(![a containsString:@"退出"] && ![a containsString:@"结束"] && ![a containsString:@"关掉"],
           @"动作里不许有结束进程 / 退出应用");
    }

    NSArray<NSString *> *why = DeskAlertWhyLines(s);
    eqInt((long)why.count, 3, @"「为什么这么说」固定三行");
    ok([why[0] containsString:@"持续"], @"第一行说持续多久");
    ok([why[1] containsString:@"来源"], @"第二行说来源");
    ok([why[2] containsString:@"走势"], @"第三行说走势");

    eqStr(DeskAlertWhoTitle(s), @"Trae", @"「谁造成的」给 App 名");
    ok([DeskAlertWhoDetail(s) containsString:@"78%"], @"「谁造成的」要给占比");

    DeskAlertSnapshot *sp = MakeSnap(YES);
    ok([DeskAlertWhoTitle(sp) isEqualToString:@"贡献分散"], @"分散时明说归不了因");
    ok([DeskAlertLocalAdvice(sp).firstObject containsString:@"活动监视器"],
       @"分散时主动作退化成打开活动监视器");
    eqBool(DeskAlertIsSpreadOut(13.0), YES, @"13% 应算分散");
    eqBool(DeskAlertIsSpreadOut(78.0), NO, @"78% 不算分散");
}

#pragma mark - App 归因键

static void testAppKey(void) {
    eqStr(DeskProcAppKey(@"Google Chrome Helper (Renderer)",
                         @"/Applications/Google Chrome.app/Contents/Frameworks/Foo/Helpers/"
                         @"Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)"),
          @"Google Chrome", @"Helper 应归到主 App");
    eqStr(DeskProcAppKey(@"Trae Helper", nil), @"Trae", @"没路径时按 Helper 前缀归");
    eqStr(DeskProcAppKey(@"node", @"/usr/local/bin/node"), @"node", @"命令行工具就它自己");
    eqStr(DeskProcAppBundlePath(@"/Applications/Trae.app/Contents/MacOS/Trae"), @"/Applications/Trae.app",
          @"包路径");
    ok(DeskProcAppBundlePath(@"/usr/local/bin/node") == nil, @"不在 App 包里就该是 nil");
}

#pragma mark - 载荷

static void testPayload(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);
    NSString *p = DeskAlertAIPayloadText(s);
    ok([p containsString:@"指标: CPU 10s"], @"载荷要有指标名");
    ok([p containsString:@"现在: 96%（占整机）"], @"载荷要有当前读数");
    ok([p containsString:@"阈值: 过高 70% / 很高 90%"], @"载荷要有两道阈值");
    ok([p containsString:@"判定: 值得处理"], @"载荷要带本地判定（模型不许改档）");
    ok([p containsString:@"CPU 温度: 91.2°C"], @"载荷要有温度");
    ok([p containsString:@"Trae Helper 78.0%"], @"载荷要带榜首进程和它的份额");
    ok([p containsString:@"归因: Trae"], @"载荷要带 App 归因");
    ok([p containsString:@"依据:"], @"载荷要带三行依据");
    ok([p rangeOfString:@"{"].location == NSNotFound, @"载荷不该是 JSON（/ 会被转义成 \\/）");
    NSArray *msgs = DeskAlertAIMessages(s);
    eqInt((long)msgs.count, 2, @"消息应是 system + user 两条");
    eqStr(msgs[0][@"role"], @"system", @"第一条应是 system");
    ok([msgs[0][@"content"] containsString:@"一个字都不能出现数字"], @"system prompt 要写死禁数字");
    ok([msgs[0][@"content"] containsString:@"顺序固定"], @"system prompt 要写死顺序");
    ok([msgs[0][@"content"] containsString:@"不许改档"], @"system prompt 要写死不许改判定档");
    ok([msgs[0][@"content"] containsString:@"不许建议结束进程"], @"system prompt 要写死不许给结束进程的建议");
}

#pragma mark - 解析与硬校验

static NSString *Wrap(NSString *json) {
    return [NSString stringWithFormat:@"好的，这是结果：\n```json\n%@\n```\n希望有帮助。", json];
}

static void testParse(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);

    // 正常：模型只写结论，不写建议
    NSString *real = @"{\"headline\":\"Trae 辅助进程拖高整机负载\","
                     @"\"plain\":\"它占用了大半处理器资源，是这次告警的主要来源，系统温度也明显偏高。\","
                     @"\"confidence\":\"ok\"}";
    NSString *why = nil;
    DeskAlertAIVerdict *v = DeskAlertAIParseResponse(Wrap(real), s, &why);
    ok(v != nil, @"真跑的原话应该通过校验");
    if (v) {
        eqStr(v.headline, @"Trae 辅助进程拖高整机负载", @"标题应原样");
        eqStr(v.confidence, @"ok", @"置信度应是证据充分");
        eqInt((long)v.advice.count, 0, @"模型不给建议");
    }

    // 裸 JSON（没裹代码块）也要能解
    ok(DeskAlertAIParseResponse(real, s, NULL) != nil, @"裸 JSON 也应通过");

    // 缺字段
    ok(DeskAlertAIParseResponse(@"{\"headline\":\"只有标题\"}", s, NULL) == nil, @"缺 plain 应丢弃");
    ok(DeskAlertAIParseResponse(@"{\"plain\":\"只有正文\"}", s, NULL) == nil, @"缺 headline 应丢弃");
    ok(DeskAlertAIParseResponse(@"不是 JSON", s, NULL) == nil, @"不是 JSON 应丢弃");
    ok(DeskAlertAIParseResponse(@"", s, NULL) == nil, @"空回复应丢弃");

    // 太长
    NSString *longHead = [@"" stringByPaddingToLength:60 withString:@"长" startingAtIndex:0];
    NSString *tooLong = [NSString stringWithFormat:@"{\"headline\":\"%@\",\"plain\":\"正文\",\"confidence\":\"ok\"}", longHead];
    ok(DeskAlertAIParseResponse(tooLong, s, NULL) == nil, @"标题太长应丢弃");

    // 禁数字：复述本地读数
    NSString *withLocalNum = @"{\"headline\":\"处理器占用 96\",\"plain\":\"正文\",\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withLocalNum, s, &why) == nil, @"复述本地读数应丢弃");
    ok([why containsString:@"读数"], @"应说清是复述了读数");

    // 数字回指：写了本地没有的数
    NSString *withFakeNum = @"{\"headline\":\"编译器拉到 92\",\"plain\":\"正文\",\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withFakeNum, s, &why) == nil, @"本地没有的数字应丢弃");
    ok([why containsString:@"没有的数字"], @"应说清是编的数字");

    // 禁单位
    NSString *withUnit = @"{\"headline\":\"处理器占用过高\",\"plain\":\"占了 6.4 GiB 内存\",\"confidence\":\"ok\"}";
    why = nil;
    ok(DeskAlertAIParseResponse(withUnit, s, &why) == nil, @"带单位应丢弃");
    ok([why containsString:@"单位"], @"应说清是带了单位");

    // 进程名里的字母不算单位（WebKit.GPU 不能被当成单位）
    NSString *withProcName = @"{\"headline\":\"com.apple.WebKit.GPU 拖高负载\",\"plain\":\"正文\",\"confidence\":\"ok\"}";
    ok(DeskAlertAIParseResponse(withProcName, s, NULL) != nil, @"进程名里的 G 不该被当成单位");
}

static void testConfidence(void) {
    DeskAlertSnapshot *normal = MakeSnap(NO);
    DeskAlertSnapshot *spread = MakeSnap(YES);
    eqStr(DeskAlertAIConfidence(@"ok", normal), @"ok", @"归因清楚时保留模型的置信");
    eqStr(DeskAlertAIConfidence(@"ok", spread), @"unk", @"归因不成立时强制降级为无法判断");
    eqStr(DeskAlertAIConfidence(@"warn", normal), @"warn", @"推测档保留");
    eqStr(DeskAlertAIConfidence(@"胡写", normal), @"warn", @"认不出的置信按推测算");
    // App 聚合后也撑不起四分之一 → 一样降级
    DeskAlertSnapshot *appSpread = MakeSnap(NO);
    appSpread.appSpreadOut = YES;
    eqStr(DeskAlertAIConfidence(@"ok", appSpread), @"unk", @"App 归因不成立也要降级");
    // 分散时模型给 ok 也要被本地降掉
    NSString *json = @"{\"headline\":\"某个程序造成的\",\"plain\":\"是它造成的\",\"confidence\":\"ok\"}";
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
    eqDouble(snap.trendPerMinute, -1.0, 1e-9, @"没历史时趋势应是「不知道」");
    eqDouble(snap.baseline, -1.0, 1e-9, @"没历史时基线应是「不知道」");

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
    ok([mainSrc containsString:@"DeskAlertSnapshotEnrich"], @"main.m 应在告警那一刻补齐持续 / 走势 / App 归因");
    ok([mainSrc containsString:@"_alertSnapshots"], @"main.m 应冻结报警那一刻的快照");
    ok([mainSrc containsString:@"openAppAtPath"], @"main.m 应接上「打开那个 App」");
    ok(![mainSrc containsString:@"terminateApplication"], @"动作里不许有结束进程 / 退出应用");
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

// 面板的样式是「一份规格、两处实现」：design/monitor-insight-v2/index.html 那份 CSS
// 是给人看的稿子，monitor_insight.m 是实装的画法。两边各写一遍就一定会漂 ——
// 这道闸把关键值钉住：改了 demo 却没改实装（或反过来），断言当场就红。
static void testStyleParity(NSString *root) {
    NSString *demo = ReadSource(root, @"design/monitor-insight-v2/index.html");
    NSString *impl = ReadSource(root, @"monitor_insight.m");
    ok(demo.length > 0 && impl.length > 0, @"样式闸：demo 与实装源码应可读");

    NSArray<NSString *> *demoMust = @[
        @"为什么这么说", @"谁造成的", @"现在能做什么",
        @"值得处理", @"正在变糟", @"可以放着",
        @"进程已聚合到 App", @"不代你动手",
    ];
    for (NSString *k in demoMust) {
        ok([demo containsString:k], ([NSString stringWithFormat:@"demo 应含 %@", k]));
    }

    NSArray<NSString *> *implMust = @[
        @"kDeskInsightPanelWidth = 344.0", @"kPanelPad = 16.0", @"kRadius = 20.0",
        @"kHeroRadius = 13.0", @"kChipRadius = 9.0", @"kFootRadius = 9.0",
        @"systemFontOfSize:14.5", @"systemFontOfSize:11.5", @"systemFontOfSize:10.5",
        @"DeskDrawInkPlate",                                    // 材质跟卡面同一块墨底
        @"kContribBarW = 2.0", @"kContribPadL = 9.0",           // 「谁造成的」左侧竖线
        @"140/255.0 green:168/255.0 blue:192/255.0",            // 待办行的字色
        @"为什么这么说", @"谁造成的", @"现在能做什么",
    ];
    for (NSString *k in implMust) {
        ok([impl containsString:k], ([NSString stringWithFormat:@"实装应含 %@", k]));
    }

    // 底部三个按钮：主动作 / 忽略此指标 / 关闭
    ok([impl containsString:@"打开活动监视器"] && [impl containsString:@"忽略此指标"]
       && [impl containsString:@"@\"关闭\""], @"实装底部应有三个按钮");
    // 面板头没有 ×（底部「关闭」就是出口）
    ok(![impl containsString:@"@\"×\""], @"面板头不该画 ×");
    ok(![impl containsString:@"DeskInsightToastView"], @"实装不该再有通知视图");
    // 动作边界：实装里不许出现结束进程的字眼
    ok(![impl containsString:@"结束进程"] || [impl containsString:@"不含结束进程"],
       @"实装不许给结束进程的动作");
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
    ok(!NSIntersectsRect(open, ign), @"主动作和「忽略此指标」不该重叠");
    ok(!NSIntersectsRect(ign, cls), @"「忽略此指标」和「关闭」不该重叠");
    ok(NSMaxX(cls) <= 344.0, @"「关闭」不该超出面板右缘");
    ok(NSWidth(open) > 60.0 && NSWidth(ign) > 60.0, @"两个主按钮不该太窄");
    ok(v.contentHeight > 100.0, @"面板高度应按内容算出来");
    eqStr([v primaryButtonTitleForVerify], @"打开活动监视器", @"没快照时主动作是打开活动监视器");
    eqStr([v meaningTextForVerify], @"", @"没快照时没有判定档");
}

#pragma mark - 面板真的画得出五段

static void testPanelCopy(void) {
    DeskAlertSnapshot *s = MakeSnap(NO);
    s.overSeconds = 400;
    DeskInsightPanelView *v = [[DeskInsightPanelView alloc] initWithFrame:NSMakeRect(0, 0, 344, 500)];
    v.snapshot = s;
    eqStr([v meaningTextForVerify], @"值得处理", @"面板头部应画判定档");
    ok([[v headlineTextForVerify] containsString:@"Trae"], @"面板结论应点名 App");
    eqInt((long)[v whyTextsForVerify].count, 3, @"面板应画三行「为什么这么说」");
    eqStr([v whoTitleForVerify], @"Trae", @"面板「谁造成的」应给 App 名");
    ok([[v primaryButtonTitleForVerify] containsString:@"Trae"], @"能归因时主动作是打开那个 App");
    ok(v.contentHeight > 200.0, @"五段都画时面板应够高");
}

int main(int argc, const char *argv[]) {
    NSString *root = argc > 1 ? @(argv[1]) : @".";
    testLevels();
    testFractions();
    testSnapshotMake();
    testEdges();
    testMeaning();
    testLocal();
    testAppKey();
    testPayload();
    testParse();
    testConfidence();
    testExtract();
    testAlertTap();
    testCloseAffordances();
    testPanelCopy();
    testSourceGate(root);
    testStyleParity(root);
    fprintf(stderr, "\n告警解读断言：%d 通过，%d 失败\n", gPass, gFail);
    return gFail ? 1 : 0;
}
