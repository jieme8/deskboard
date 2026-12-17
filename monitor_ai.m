#import "monitor_ai.h"
#import "model_client.h"

@implementation DeskAlertAIVerdict
@end

#pragma mark - 提示词

// system prompt：把「说人话」「不许复述读数」「不许替用户动手」三条规矩写死在这里。
// 模型不听提示就当校验不过 —— 半截话、空话、带数字的话都退回本地结论。
//
// 注意：**动作不交给模型**。本地规则已经给了「打开看 / 记下时间 / 先放着」这一套，
// 模型再给一遍就可能夹带「退出它」「关掉进程」—— 那是产品明确不做的事。
static NSString *const kAlertAISystemPrompt =
    @"你是系统性能诊断助手，服务对象是不懂技术的普通用户。请说明这次告警到底出了什么问题。\n"
    @"\n"
    @"硬规矩（必须遵守）：\n"
    @"  1. 不许出现行话与英文缩写。不要说 kernel_task / runtime / XPC / daemon / RSS / swap，\n"
    @"     要说「系统自带的看门狗」「一直开着的后台程序」「某个软件的辅助进程」。\n"
    @"  2. 顺序固定：这是什么 → 占多大 → 接下来会怎样。\n"
    @"  3. 不许替用户做决定，不许承诺「关掉绝对没事」，也不许建议结束进程或退出应用 ——\n"
    @"     你只负责解释，要做什么由界面上的按钮决定。\n"
    @"  4. **headline / plain 里一个字都不能出现数字、百分号或单位**。\n"
    @"     当前值、占比、温度、瓦数一律不许写 —— 界面上已经写着，重复就是啰嗦；\n"
    @"     也不许换算单位，不许把 GiB 说成「吉字节」。要指代大小就说「吃掉了大半」「占了主要部分」。\n"
    @"  5. 不许编造输入里没有的原因。不确定就直说判断不了，不要硬凑。\n"
    @"  6. headline 不超过 20 个字；plain 不超过 60 个字，一段话。\n"
    @"  7. 输入里的「判定」是本地规则算出来的，你**不许改档**。\n"
    @"     判定是「可以放着」就写「先放着」，是「正在变糟」就写「还在涨」，\n"
    @"     是「值得处理」就写「该看看了」。\n"
    @"  8. 如果输入里明说「贡献很分散 / 无法指向单个程序」，confidence 必须给 unk，\n"
    @"     并且 plain 要说清楚「判断不出是哪一个造成的」，不许硬指定一个程序当元凶。\n"
    @"\n"
    @"只输出 JSON，不要任何解释文字。格式：\n"
    @"{ \"headline\": \"一句话结论\", \"plain\": \"大白话解释\", \"confidence\": \"ok|warn|unk\" }\n"
    @"confidence：ok=证据充分（能明确指向某个程序或某个原因）；warn=推测（有苗头但没实锤）；unk=无法判断（数据不足以归因）。";

// 模型输出的上限。超了就丢 —— 界面放不下，也不该由模型决定界面版式。
static const NSUInteger kAlertAIHeadlineMax = 40;
static const NSUInteger kAlertAIPlainMax = 140;
static const NSUInteger kAlertAIAdviceMax = 40;
static const NSUInteger kAlertAIAdviceCountMax = 4;

// 请求参数。maxTokens 给 8192：思考型模型（M3 系列）思考吃满 max_tokens 会交白卷，
// 2048 实测直接返回空 —— 那次本地校验必然不过，整条白问。
static const NSInteger kAlertAIMaxTokens = 8192;
static const NSTimeInterval kAlertAITimeout = 150.0;

#pragma mark - 数字与单位

// 从文本里抠出所有数字（96、91.2、78.0……），当双精度比。
static NSArray<NSNumber *> *AlertAINumbersIn(NSString *text) {
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        re = [NSRegularExpression regularExpressionWithPattern:@"\\d+(?:\\.\\d+)?" options:0 error:NULL];
    });
    NSMutableArray<NSNumber *> *out = [NSMutableArray array];
    for (NSTextCheckingResult *m in [re matchesInString:text options:0 range:NSMakeRange(0, text.length)]) {
        NSString *s = [text substringWithRange:m.range];
        [out addObject:@(s.doubleValue)];
    }
    return out;
}

// 单位词。G/M/K 这类单字母必须紧跟数字才算单位 ——
// 否则 "WebKit.GPU" 里的 G 会被当成单位，好好的进程名就废了。
static NSString *_Nullable AlertAIUnitIn(NSString *text) {
    static NSRegularExpression *re = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *pat = @"(%|°C|℃|GiB|MiB|KiB|TiB|GB|MB|KB|TB|瓦|吉字节|兆字节|千字节|摄氏度|百分点|(?<=\\d)\\s?[GMK](?![A-Za-z]))";
        re = [NSRegularExpression regularExpressionWithPattern:pat options:0 error:NULL];
    });
    NSTextCheckingResult *m = [re firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!m) return nil;
    return [text substringWithRange:m.range];
}

#pragma mark - 载荷

NSString *DeskAlertAIPayloadText(DeskAlertSnapshot *snap) {
    if (!snap) return @"";
    NSMutableString *out = [NSMutableString string];
    [out appendFormat:@"指标: %@\n", snap.metricName ?: @"指标"];
    [out appendFormat:@"现在: %@\n", snap.valueText ?: @""];
    DeskMetricThreshold t = DeskMetricThresholdForMetric(snap.metric, DeskTotalConfigDefault());
    // 阈值用快照里存的那一份（菜单可改），不是默认值 —— 默认值只是兜底。
    double high = snap.highThreshold > 0 ? snap.highThreshold : t.high;
    double crit = snap.criticalThreshold > 0 ? snap.criticalThreshold : t.crit;
    [out appendFormat:@"阈值: 过高 %.0f%% / 很高 %.0f%%\n", high, crit];
    // 判定是本地规则算的，模型不许改档 —— 这句先进载荷，prompt 里才有东西可依。
    [out appendFormat:@"判定: %@\n", DeskAlertMeaningText(DeskAlertMeaningFor(snap))];
    if (snap.cpuTemp >= 0) [out appendFormat:@"CPU 温度: %.1f°C\n", snap.cpuTemp];
    if (snap.thermal >= NSProcessInfoThermalStateSerious) [out appendString:@"热状态: 已降频\n"];
    if (snap.swapUsed > 0) [out appendFormat:@"交换: 已用 %.1f GiB\n", snap.swapUsed / 1073741824.0];
    if (snap.topNames.count) {
        [out appendString:@"主要贡献进程:\n"];
        for (NSUInteger i = 0; i < snap.topNames.count; i++) {
            NSString *v = (i < snap.topValues.count) ? snap.topValues[i] : @"";
            [out appendFormat:@"  %@ %@\n", snap.topNames[i], v];
        }
    }
    // App 归因：模型该说「它」的时候，说的是这个 App，不是榜首那一个进程。
    if (snap.appName.length && !snap.appSpreadOut) {
        [out appendFormat:@"归因: %@（榜上 %lu 个进程）占 %.0f%%\n",
         snap.appName, (unsigned long)snap.appProcCount, snap.appShare];
    } else {
        [out appendString:@"归因: 贡献很分散，无法指向单个程序。\n"];
    }
    NSArray<NSString *> *why = DeskAlertWhyLines(snap);
    if (why.count) {
        [out appendString:@"依据:\n"];
        for (NSString *line in why) [out appendFormat:@"  %@\n", line];
    }
    if (snap.spreadOut) {
        [out appendString:@"说明: 榜首只占全部可读进程的一小部分，贡献很分散。\n"];
    }
    if (snap.note.length) [out appendFormat:@"说明: %@\n", snap.note];
    return out;
}

NSArray<NSDictionary *> *DeskAlertAIMessages(DeskAlertSnapshot *snap) {
    return @[
        @{ @"role": @"system", @"content": kAlertAISystemPrompt },
        @{ @"role": @"user",   @"content": DeskAlertAIPayloadText(snap) },
    ];
}

#pragma mark - 解析与硬校验

// 从模型返回里挖 JSON：外面可能裹了 ```json 或前后有话。
NSString *_Nullable DeskAlertAIExtractJSON(NSString *text) {
    if (!text.length) return nil;
    NSString *t = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSRange f = [t rangeOfString:@"```"];
    if (f.location != NSNotFound) {
        NSUInteger start = MIN(f.location + 3, t.length);
        NSRange second = [t rangeOfString:@"```" options:0 range:NSMakeRange(start, t.length - start)];
        if (second.location != NSNotFound) {
            t = [t substringWithRange:NSMakeRange(start, second.location - start)];
        }
    }
    NSRange lb = [t rangeOfString:@"{"];
    NSRange rb = [t rangeOfString:@"}" options:NSBackwardsSearch];
    if (lb.location == NSNotFound || rb.location == NSNotFound || rb.location < lb.location) return nil;
    return [t substringWithRange:NSMakeRange(lb.location, rb.location - lb.location + 1)];
}

NSString *DeskAlertAIConfidence(NSString *modelConfidence, DeskAlertSnapshot *snap) {
    // 本地复核优先：归因不成立时，模型说什么都不算数。
    if (snap.spreadOut || snap.appSpreadOut) return @"unk";
    NSString *c = [modelConfidence lowercaseString];
    if ([c isEqualToString:@"ok"] || [c isEqualToString:@"warn"] || [c isEqualToString:@"unk"]) return c;
    return @"warn";   // 认不出来就按「推测」算，不给它「证据充分」
}

DeskAlertAIVerdict *_Nullable DeskAlertAIParseResponse(NSString *text,
                                                        DeskAlertSnapshot *snap,
                                                        NSString *_Nullable *_Nullable errOut) {
    if (errOut) *errOut = nil;
    NSString *json = DeskAlertAIExtractJSON(text);
    if (!json) {
        if (errOut) *errOut = @"模型没给出可解析的内容";
        return nil;
    }
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:[json dataUsingEncoding:NSUTF8StringEncoding]
                                             options:0 error:&err];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = @"模型给的结构不是对象";
        return nil;
    }
    NSDictionary *d = obj;
    NSString *headline = [d[@"headline"] isKindOfClass:[NSString class]] ? d[@"headline"] : @"";
    NSString *plain = [d[@"plain"] isKindOfClass:[NSString class]] ? d[@"plain"] : @"";
    NSArray *advRaw = [d[@"advice"] isKindOfClass:[NSArray class]] ? d[@"advice"] : @[];
    NSString *conf = [d[@"confidence"] isKindOfClass:[NSString class]] ? d[@"confidence"] : @"";

    headline = [headline stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    plain = [plain stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!headline.length || !plain.length) {
        if (errOut) *errOut = @"模型的话缺一半";
        return nil;
    }
    if (headline.length > kAlertAIHeadlineMax || plain.length > kAlertAIPlainMax) {
        if (errOut) *errOut = @"模型的话太长";
        return nil;
    }
    // 建议**不再要求**，也不交给界面：动作由本地规则给（只含查看 / 打开 / 忽略）。
    // 模型要是硬给了，这里只做长度把关，界面上仍然用本地的。
    NSMutableArray<NSString *> *advice = [NSMutableArray array];
    for (id a in advRaw) {
        if (![a isKindOfClass:[NSString class]]) continue;
        NSString *s = [a stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!s.length) continue;
        if (s.length > kAlertAIAdviceMax) {
            if (errOut) *errOut = @"模型的一条建议太长";
            return nil;
        }
        [advice addObject:s];
    }
    if (advice.count > kAlertAIAdviceCountMax) {
        if (errOut) *errOut = @"模型的建议条数不对";
        return nil;
    }

    // —— 两道硬闸 ——
    NSString *all = [[NSArray arrayWithObjects:headline, plain,
                      [advice componentsJoinedByString:@" "], nil] componentsJoinedByString:@" "];
    NSString *unit = AlertAIUnitIn(all);
    if (unit) {
        if (errOut) *errOut = [NSString stringWithFormat:@"模型带了单位「%@」", unit];
        return nil;
    }
    // 数字回指：输出里的每个数字都必须在本地载荷里找得到。
    NSMutableSet<NSNumber *> *known = [NSMutableSet set];
    for (NSNumber *n in AlertAINumbersIn(DeskAlertAIPayloadText(snap))) [known addObject:n];
    for (NSNumber *n in AlertAINumbersIn(all)) {
        if ([known containsObject:n]) {
            if (errOut) *errOut = [NSString stringWithFormat:@"模型复述了本地读数 %@", n];
        } else {
            if (errOut) *errOut = [NSString stringWithFormat:@"模型写了本地没有的数字 %@", n];
        }
        return nil;
    }

    DeskAlertAIVerdict *v = [[DeskAlertAIVerdict alloc] init];
    v.headline = headline;
    v.plain = plain;
    v.advice = advice;   // 界面不采用（本地规则优先），留着只给校验看
    v.confidence = DeskAlertAIConfidence(conf, snap);
    return v;
}

#pragma mark - 解读器

@implementation DeskMonitorAI {
    DeskModelConfig *_config;
}

- (instancetype)initWithConfig:(DeskModelConfig *)config {
    self = [super init];
    if (self) _config = config;
    return self;
}

- (void)explainSnapshot:(DeskAlertSnapshot *)snap
              completion:(void (^)(DeskAlertAIVerdict *_Nullable, NSError *_Nullable))completion {
    if (!completion) return;
    DeskModelRoute *route = [_config activeRoute];
    if (!route) {
        NSError *err = [NSError errorWithDomain:@"DeskMonitorAI" code:1 userInfo:@{
            NSLocalizedDescriptionKey: @"没有可用的模型（未配置 Key）"}];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, err); });
        return;
    }
    NSArray *msgs = DeskAlertAIMessages(snap);
    if (self.onLog) {
        self.onLog([NSString stringWithFormat:@"请求解读 %@（载荷 %lu 字节）",
                    snap.metricName ?: @"指标", (unsigned long)DeskAlertAIPayloadText(snap).length]);
    }
    [DeskModelClient chatWithRoute:route messages:msgs maxTokens:kAlertAIMaxTokens timeout:kAlertAITimeout
                            source:@"告警解读"
                         completion:^(NSString *text, NSError *err) {
        if (err) {
            if (self.onLog) self.onLog([NSString stringWithFormat:@"解读失败：%@", err.localizedDescription]);
            completion(nil, err);
            return;
        }
        NSString *why = nil;
        DeskAlertAIVerdict *v = DeskAlertAIParseResponse(text, snap, &why);
        if (!v) {
            if (self.onLog) self.onLog([NSString stringWithFormat:@"解读丢弃：%@", why ?: @"校验不过"]);
            NSError *e = [NSError errorWithDomain:@"DeskMonitorAI" code:2 userInfo:@{
                NSLocalizedDescriptionKey: why ?: @"模型的话没通过校验"}];
            completion(nil, e);
            return;
        }
        v.modelName = route.model;
        NSDateFormatter *f = [[NSDateFormatter alloc] init];
        f.dateFormat = @"HH:mm:ss";
        v.source = [NSString stringWithFormat:@"AI 解读 · %@ · %@", route.model, [f stringFromDate:[NSDate date]]];
        if (self.onLog) self.onLog([NSString stringWithFormat:@"解读完成（置信 %@）", v.confidence]);
        completion(v, nil);
    }];
}

@end
