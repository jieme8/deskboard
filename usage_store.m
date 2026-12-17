#import "usage_store.h"

// 北京时间自然日：Unix 秒 + 8h 再取 UTC 的年月日。不依赖系统时区设置，
// 这样用户切到美区时区，卡片上的"今日"仍是北京时间的今天。
static NSString *DeskUsageDayKeyAt(NSTimeInterval at) {
    time_t t = (time_t)(at + 8 * 3600);
    struct tm utc;
    gmtime_r(&t, &utc);
    return [NSString stringWithFormat:@"%04d-%02d-%02d",
            utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday];
}
// 北京日期序号：floor((at+8h)/86400)。同一天内的时刻得到同一序号。
static long DeskUsageDayIndex(NSTimeInterval at) {
    return (long)floor((at + 8 * 3600) / 86400.0);
}
// 由日期序号还原 yyyy-MM-dd（+8h 后取 UTC，序号整天，结果即北京日期）。
static NSString *DeskUsageDayKeyAtIndex(long idx) {
    time_t t = (time_t)(idx * 86400);
    struct tm utc;
    gmtime_r(&t, &utc);
    return [NSString stringWithFormat:@"%04d-%02d-%02d",
            utc.tm_year + 1900, utc.tm_mon + 1, utc.tm_mday];
}

@implementation DeskUsageEvent
@end

@implementation DeskUsageSnapshot
@end

@implementation DeskUsageBucket
@end

// 账本只留最近 7 个北京自然日：与卡片「近 7 天」、浮层日期条同一窗口，
// 窗口外的流水既不会被读进内存，也不会写回磁盘（含 .bak）。
static const NSInteger kDeskUsageRetentionDays = 7;

@interface DeskUsageStore ()
@property (nonatomic, readwrite, copy) NSString *path;
@property (nonatomic, strong) NSMutableArray<DeskUsageEvent *> *events;
@property (nonatomic, assign) NSTimeInterval lastSaveAt;
@property (nonatomic, assign) BOOL needsBakClean;   // 裁剪过：下次 save 先清掉含旧数据的 .bak
@end

@implementation DeskUsageStore

- (instancetype)initWithPath:(NSString *)path {
    if ((self = [super init])) {
        _path = [path copy];
        _events = [NSMutableArray array];
    }
    return self;
}

- (void)log:(NSString *)fmt, ... {
    if (!self.onLog) return;
    va_list ap; va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    self.onLog(msg);
}

- (BOOL)ensureDirectory {
    NSString *dir = [self.path stringByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:dir]) return YES;
    return [fm createDirectoryAtPath:dir withIntermediateDirectories:YES
                          attributes:@{NSFilePosixPermissions: @0700} error:NULL];
}

- (BOOL)load {
    NSData *data = [NSData dataWithContentsOfFile:self.path];
    if (!data.length) return YES;   // 冷启动没账本是正常状态
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) {
        [self log:@"Token 账本损坏，忽略：%@", self.path];
        return NO;
    }
    NSArray *rows = parsed[@"events"];
    if (![rows isKindOfClass:[NSArray class]]) return NO;
    NSMutableArray *events = [NSMutableArray arrayWithCapacity:rows.count];
    for (id row in rows) {
        if (![row isKindOfClass:[NSDictionary class]]) continue;
        DeskUsageEvent *e = [DeskUsageEvent new];
        e.at = [row[@"at"] doubleValue];
        e.dayKey = [row[@"day"] isKindOfClass:[NSString class]] ? row[@"day"] : @"";
        e.source = [row[@"source"] isKindOfClass:[NSString class]] ? row[@"source"] : @"";
        e.model = [row[@"model"] isKindOfClass:[NSString class]] ? row[@"model"] : @"";
        e.provider = [row[@"provider"] isKindOfClass:[NSString class]] ? row[@"provider"] : @"";
        e.promptTokens = [row[@"p"] integerValue];
        e.completionTokens = [row[@"c"] integerValue];
        e.ok = [row[@"ok"] boolValue];
        [events addObject:e];
    }
    self.events = events;
    // 冷启动先裁一次：老账本里窗口外的流水既不进内存，也不留在盘上。
    // save 失败不影响本次启动（内存已是裁剪后的），下次记账会再写回。
    if ([self pruneOldEventsAt:[NSDate date].timeIntervalSince1970] > 0) [self save];
    return YES;
}

// 只留最近 7 个北京自然日；窗口 = [今天-6, 今天]，早于下界的流水丢弃。
// 用 at 算日序号而不信 dayKey：老数据可能 dayKey 为空或被手改。
- (NSInteger)pruneOldEventsAt:(NSTimeInterval)now {
    long cutoff = DeskUsageDayIndex(now) - (kDeskUsageRetentionDays - 1);
    NSMutableArray<DeskUsageEvent *> *kept = [NSMutableArray arrayWithCapacity:self.events.count];
    NSInteger dropped = 0;
    for (DeskUsageEvent *e in self.events) {
        if (DeskUsageDayIndex(e.at) < cutoff) {
            dropped++;
            continue;
        }
        [kept addObject:e];
    }
    if (dropped > 0) {
        self.events = kept;
        self.needsBakClean = YES;
        [self log:@"Token 账本裁剪：丢弃 %ld 条超过 %ld 天的旧流水",
                  (long)dropped, (long)kDeskUsageRetentionDays];
    }
    return dropped;
}

- (BOOL)save {
    if (![self ensureDirectory]) return NO;
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:self.events.count];
    for (DeskUsageEvent *e in self.events) {
        [rows addObject:@{@"at": @(e.at), @"day": e.dayKey ?: @"",
                          @"source": e.source ?: @"", @"model": e.model ?: @"",
                          @"provider": e.provider ?: @"", @"p": @(e.promptTokens),
                          @"c": @(e.completionTokens), @"ok": @(e.ok)}];
    }
    NSDictionary *root = @{@"schemaVersion": @1, @"events": rows};
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:root
                                                   options:(NSJSONWritingPrettyPrinted |
                                                            NSJSONWritingSortedKeys)
                                                     error:&err];
    if (!data) {
        [self log:@"Token 账本编码失败：%@", err.localizedDescription ?: @"未知"];
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *bak = [self.path stringByAppendingString:@".bak"];
    // 裁剪后的第一笔写入：.bak 里还是含旧流水的上一版，直接删掉，
    // 用本次（已裁剪）内容重建备份，避免旧数据借备份长期滞留磁盘。
    if (self.needsBakClean) {
        [fm removeItemAtPath:bak error:NULL];
        self.needsBakClean = NO;
    }
    if ([fm fileExistsAtPath:self.path]) {
        [fm removeItemAtPath:bak error:NULL];
        [fm copyItemAtPath:self.path toPath:bak error:NULL];
    }
    if (![data writeToFile:self.path options:NSDataWritingAtomic error:&err]) {
        [self log:@"Token 账本写盘失败：%@", err.localizedDescription ?: @"未知"];
        return NO;
    }
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:self.path error:NULL];
    self.lastSaveAt = [NSDate date].timeIntervalSince1970;
    return YES;
}

- (void)notePrompt:(NSInteger)prompt completion:(NSInteger)completion
            source:(NSString *)source model:(NSString *)model
          provider:(NSString *)provider ok:(BOOL)ok at:(NSTimeInterval)at {
    DeskUsageEvent *e = [DeskUsageEvent new];
    e.at = at;
    e.dayKey = [self.class dayKeyAt:at];
    e.source = source ?: @"未分类";
    e.model = model ?: @"";
    e.provider = provider ?: @"";
    e.promptTokens = MAX(0, prompt);
    e.completionTokens = MAX(0, completion);
    e.ok = ok;
    [self.events addObject:e];
    // 每次记账顺手裁一次（纯内存比较，个位数级别开销可忽略），基准用真实当前
    // 时刻而非 at（at 可能是补录的历史时间，用它当"今天"会把新流水误裁）。
    // 保证超期流水既不会被后续 save 写回，也不会被 snapshot / 明细读到。
    [self pruneOldEventsAt:[NSDate date].timeIntervalSince1970];
    [self save];
}

- (DeskUsageSnapshot *)snapshotAt:(NSTimeInterval)now {
    DeskUsageSnapshot *s = [DeskUsageSnapshot new];
    NSString *today = [self.class dayKeyAt:now];
    NSMutableDictionary<NSString *, NSNumber *> *perSource = [NSMutableDictionary dictionary];
    for (DeskUsageEvent *e in self.events) {
        NSInteger tok = e.promptTokens + e.completionTokens;
        s.totalTokens += tok;
        s.totalCalls += 1;
        if ([e.dayKey isEqualToString:today]) {
            s.todayTokens += tok;
            s.todayCalls += 1;
            NSString *src = e.source.length ? e.source : @"未分类";
            perSource[src] = @(perSource[src].integerValue + tok);
        }
        if (!s.lastEvent || e.at >= s.lastEvent.at) s.lastEvent = e;
    }
    s.dailyTokens = [self dailyTotalsForDays:7 at:now];
    NSString *top = nil; NSInteger topTok = 0;
    for (NSString *name in perSource) {
        NSInteger v = perSource[name].integerValue;
        if (!top || v > topTok || (v == topTok && [name compare:top] == NSOrderedAscending)) {
            top = name; topTok = v;
        }
    }
    s.topSourceName = top ?: @"";
    s.topSourceTokens = topTok;
    return s;
}

- (NSArray<NSNumber *> *)dailyTotalsForDays:(NSInteger)n at:(NSTimeInterval)now {
    if (n <= 0) return @[];
    NSMutableDictionary<NSString *, NSNumber *> *perDay = [NSMutableDictionary dictionary];
    for (DeskUsageEvent *e in self.events) {
        if (!e.dayKey.length) continue;
        NSInteger tok = e.promptTokens + e.completionTokens;
        perDay[e.dayKey] = @(perDay[e.dayKey].integerValue + tok);
    }
    long todayIdx = DeskUsageDayIndex(now);
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:(NSUInteger)n];
    for (NSInteger i = n - 1; i >= 0; i--) {
        NSString *key = DeskUsageDayKeyAtIndex(todayIdx - i);
        [out addObject:@(perDay[key].integerValue)];
    }
    return out;
}

- (NSArray<DeskUsageEvent *> *)recentEvents:(NSInteger)n {
    if (n <= 0) return @[];
    NSArray *sorted = [self.events sortedArrayUsingComparator:^NSComparisonResult(DeskUsageEvent *a,
                                                                                DeskUsageEvent *b) {
        if (a.at < b.at) return NSOrderedDescending;   // 新的在前
        if (a.at > b.at) return NSOrderedAscending;
        return NSOrderedSame;
    }];
    NSUInteger limit = MIN((NSUInteger)n, sorted.count);
    return [sorted subarrayWithRange:NSMakeRange(0, limit)];
}

- (NSArray<DeskUsageBucket *> *)bucketsForDay:(NSString *)dayKey bySource:(BOOL)bySource {
    NSString *key = dayKey ?: [self.class dayKeyAt:[NSDate date].timeIntervalSince1970];
    NSMutableDictionary<NSString *, DeskUsageBucket *> *map = [NSMutableDictionary dictionary];
    for (DeskUsageEvent *e in self.events) {
        if (key.length && ![e.dayKey isEqualToString:key]) continue;
        NSString *name = bySource ? (e.source.length ? e.source : @"未分类")
                                  : (e.model.length ? e.model : @"未知模型");
        DeskUsageBucket *b = map[name];
        if (!b) { b = [DeskUsageBucket new]; b.name = name; map[name] = b; }
        b.tokens += e.promptTokens + e.completionTokens;
        b.calls += 1;
    }
    return [map.allValues sortedArrayUsingComparator:^NSComparisonResult(DeskUsageBucket *a,
                                                                       DeskUsageBucket *b) {
        if (a.tokens < b.tokens) return NSOrderedDescending;
        if (a.tokens > b.tokens) return NSOrderedAscending;
        return [a.name compare:b.name];
    }];
}

+ (NSString *)dayKeyAt:(NSTimeInterval)at {
    return DeskUsageDayKeyAt(at);
}

+ (BOOL)usageFromJSON:(NSData *)data
              prompt:(NSInteger *)prompt completion:(NSInteger *)completion {
    if (prompt) *prompt = 0;
    if (completion) *completion = 0;
    if (!data.length) return NO;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *usage = parsed[@"usage"];
    if (![usage isKindOfClass:[NSDictionary class]]) return NO;
    // OpenAI 用 prompt_tokens/completion_tokens；Anthropic 用 input_tokens/output_tokens。
    NSNumber *p = usage[@"prompt_tokens"] ?: usage[@"input_tokens"];
    NSNumber *c = usage[@"completion_tokens"] ?: usage[@"output_tokens"];
    NSInteger pv = [p isKindOfClass:[NSNumber class]] ? p.integerValue : 0;
    NSInteger cv = [c isKindOfClass:[NSNumber class]] ? c.integerValue : 0;
    if (prompt) *prompt = pv;
    if (completion) *completion = cv;
    return (pv > 0 || cv > 0);
}

@end
