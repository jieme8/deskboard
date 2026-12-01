#import "disk_ai.h"
#import "model_client.h"

@implementation DeskDiskCandidate

+ (instancetype)withPath:(NSString *)path sizeBytes:(double)sizeBytes isDir:(BOOL)isDir {
    DeskDiskCandidate *c = [[DeskDiskCandidate alloc] init];
    c.path = DeskDiskTildePath(path ?: @"");
    c.name = c.path.lastPathComponent ?: @"";
    c.sizeBytes = sizeBytes;
    c.isDir = isDir;
    return c;
}

@end

#pragma mark - 纯函数

NSUInteger DeskDiskAIBatchSize(void) { return 15; }

static double DiskDiskRound2(double v) { return round(v * 100.0) / 100.0; }

// system prompt：把「说人话」的规矩写死在这里。
// 模型不听提示就当校验不过 —— 白话缺失的条目会退回技术视图，不拿半截话糊弄。
static NSString *const kDiskAISystemPrompt =
    @"你是磁盘占用解说员，服务对象是不懂技术的普通用户。请把每一条目录占用判成三档并用大白话解释。\n"
    @"\n"
    @"档位（三选一）：\n"
    @"  clean   可直接清理：可再生成的缓存、日志、临时文件、旧安装包与镜像、废弃构建产物、旧模拟器运行时、废纸篓。\n"
    @"  confirm 需确认：个人文件与下载物、源码依赖、大体积归档、虚拟机磁盘、用途不明的大目录。\n"
    @"  keep    勿动：系统与软件本体、框架库、凭据与密钥、正在使用的数据库与缓存索引。\n"
    @"\n"
    @"白话要求（必须遵守）：\n"
    @"  1. 不许出现行话与英文缩写。不要说 runtime / cache / dependency / image file，\n"
    @"     要说「一整套系统文件」「临时存资料的地方」「第三方零件包」「安装镜像」。\n"
    @"  2. 顺序固定：这是什么 → 占多大 → 你该怎么办。\n"
    @"  3. 不许替用户做决定。说「自己挑挑」「你自己拿主意」，不说「建议删除」。\n"
    @"  4. 不许承诺「删了绝对没事」。只有 clean 且属于可再生缓存时才可以说「删了会自己长回来」。\n"
    @"  5. 每条 plain 不超过 30 个字，一段话，不用 markdown、不用编号列表。\n"
    @"  8. 不要在 plain 里复述体积数字（界面上已经写着），也别换算单位。只讲「这是什么」和「你要不要管」。\n"
    @"  6. name 给一个中文名（6 字以内），不要用英文目录名。\n"
    @"  7. tech 写一句技术备注，给想看依据的人，不超过 20 字。\n"
    @"\n"
    @"只输出 JSON，不要任何解释文字。格式：\n"
    @"{ \"items\": [ { \"path\": \"输入里的 path 原样\", \"name\": \"中文名\", \"level\": \"clean|confirm|keep\",\n"
    @"                 \"plain\": \"大白话\", \"tech\": \"技术备注\" } ] }";

// 候选清单用纯文本，不用 JSON。
// NSJSONSerialization 会把 / 转义成 \/（"~\/Downloads"），模型照抄回来
// 就对不上候选集，整批会被判废 —— 这条路走过弯路，别再改回 JSON。
NSString *DeskDiskCandidateLines(NSArray<DeskDiskCandidate *> *candidates) {
    NSMutableString *out = [NSMutableString string];
    for (DeskDiskCandidate *c in candidates) {
        double gb = DiskDiskRound2(c.sizeBytes / (1024.0 * 1024.0 * 1024.0));
        NSInteger days = c.mtime > 0
            ? (NSInteger)([[NSDate date] timeIntervalSinceReferenceDate] - c.mtime) / 86400
            : -1;
        [out appendFormat:@"%@ | %.2f GB | %@ | 改动于 %ld 天前 | 末级名 %@\n",
            c.path ?: @"", gb, c.isDir ? @"目录" : @"文件", (long)days, c.name ?: @""];
    }
    return out;
}

NSArray<NSDictionary *> *DeskDiskAIMessages(NSArray<DeskDiskCandidate *> *candidates) {
    NSString *lines = DeskDiskCandidateLines(candidates);
    return @[
        @{ @"role": @"system", @"content": kDiskAISystemPrompt },
        @{ @"role": @"user",   @"content": [NSString stringWithFormat:
            @"请判断下面这些路径占了多少地方。每行格式：路径 | 体积 | 类型 | 改动时间 | 末级名。\n"
            @"用 JSON 回答，items 里每条都要有 path、name、level、plain、tech，path 原样照抄第一列。\n\n%@", lines] }
    ];
}


// 从模型返回里挖出 JSON：外面可能裹了 ```json 或前后有话。
static NSString *DeskDiskExtractJSON(NSString *text) {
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

NSArray<DeskDiskVerdict *> *DeskDiskAIParseResponse(NSString *text,
                                                    NSArray<DeskDiskCandidate *> *candidates,
                                                    NSString **errOut) {
    if (errOut) *errOut = nil;
    NSString *json = DeskDiskExtractJSON(text);
    if (!json.length) {
        if (errOut) *errOut = @"返回里没有 JSON";
        return nil;
    }
    NSData *data = [json dataUsingEncoding:NSUTF8StringEncoding];
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (errOut) *errOut = @"JSON 结构不是对象";
        return nil;
    }
    id items = obj[@"items"];
    if (![items isKindOfClass:[NSArray class]]) {
        if (errOut) *errOut = @"JSON 里没有 items 数组";
        return nil;
    }

    // 候选集：只有送进去的 path 才算数，模型编的路径一律不认。
    NSMutableDictionary<NSString *, DeskDiskCandidate *> *allowed = [NSMutableDictionary dictionary];
    for (DeskDiskCandidate *c in candidates) {
        if (c.path.length) allowed[c.path] = c;
    }

    NSMutableArray<DeskDiskVerdict *> *out = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    for (id row in (NSArray *)items) {
        if (![row isKindOfClass:[NSDictionary class]]) {
            if (errOut) *errOut = @"items 里混进了非对象";
            return nil;
        }
        NSDictionary *d = row;
        NSString *path = d[@"path"];
        if (![path isKindOfClass:[NSString class]] || !path.length) {
            if (errOut) *errOut = @"有条目缺 path";
            return nil;
        }
        // 模型可能把 ~ 展开成绝对路径，两种写法都算同一个
        NSString *norm = DeskDiskTildePath(path);
        DeskDiskCandidate *c = allowed[path] ?: allowed[norm];
        if (!c) {
            if (errOut) *errOut = [NSString stringWithFormat:@"模型返回了不在候选集里的路径：%@", path];
            return nil;
        }
        if ([seen containsObject:norm]) continue;   // 同一条重复出现，保留第一条
        [seen addObject:norm];

        NSString *levelKey = d[@"level"];
        if (![levelKey isKindOfClass:[NSString class]]) {
            if (errOut) *errOut = @"有条目缺 level";
            return nil;
        }
        DeskDiskLevel level = DeskDiskLevelFromKey(levelKey);
        if (level == DeskDiskLevelUnknown) {
            if (errOut) *errOut = [NSString stringWithFormat:@"level 不认识：%@", levelKey];
            return nil;
        }
        NSString *plain = d[@"plain"];
        if (![plain isKindOfClass:[NSString class]] || !plain.length) {
            if (errOut) *errOut = @"有条目缺 plain（白话必须写）";
            return nil;
        }
        NSString *name = d[@"name"];
        if (![name isKindOfClass:[NSString class]] || !name.length) name = c.name;
        NSString *tech = d[@"tech"];
        if (![tech isKindOfClass:[NSString class]]) tech = @"";

        DeskDiskVerdict *v = [[DeskDiskVerdict alloc] initWithPath:c.path
                                                              name:name
                                                             level:level
                                                             plain:plain
                                                              tech:tech
                                                            source:@"模型"
                                                        sizeBytes:c.sizeBytes];
        v.mtime = c.mtime;
        [out addObject:v];
    }
    if (!out.count) {
        if (errOut) *errOut = @"items 是空的";
        return nil;
    }
    return out;
}

static NSString *const kDiskGrowthPrompt =
    @"你在解释磁盘占用最近的变化，服务对象是不懂技术的普通用户。\n"
    @"对每一条给出这句话：这地方最近多出来的是什么、为什么会长成这样。\n"
    @"要求：\n"
    @"  1. 不许出现行话与英文缩写。\n"
    @"  2. 顺序：多出来的是什么 → 大概多少 → 你要不要管。\n"
    @"  3. 不许替用户做决定，不许承诺删了没事。\n"
    @"  4. 每句不超过 30 字，一段话，不用 markdown。\n"
    @"只输出 JSON：{ \"items\": [ { \"path\": \"输入里的 path 原样\", \"plain\": \"解释\" } ] }";

#pragma mark - 分类器

// 批次之间共享的状态。不用 out-parameter：NSError ** 不能被块捕获
// （-Wblock-capture-autoreleasing 直接报错），用对象带最省事。
@interface DeskDiskBatchState : NSObject
@property (nonatomic, strong) NSMutableArray<DeskDiskVerdict *> *results;
@property (nonatomic, assign) NSUInteger finished;
@property (nonatomic, strong, nullable) NSError *lastError;
@end

@implementation DeskDiskBatchState
- (instancetype)init {
    if ((self = [super init])) { _results = [NSMutableArray array]; }
    return self;
}
@end

@interface DeskDiskAI ()
{
    DeskModelConfig *_config;
    NSMutableDictionary<NSString *, NSDictionary *> *_cache;   // key → {level,name,plain,tech,at}
    NSLock *_lock;
}
@end

@implementation DeskDiskAI

- (instancetype)initWithConfig:(DeskModelConfig *)config {
    if ((self = [super init])) {
        _config = config;
        _lock = [NSLock new];
        _cache = [NSMutableDictionary dictionary];
        _cacheTTL = 14 * 24 * 3600.0;
        NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
        _cacheDirectory = [base stringByAppendingPathComponent:@"DeskBoard/Disk"];
    }
    return self;
}

- (NSString *)cachePath { return [self.cacheDirectory stringByAppendingPathComponent:@"verdicts.json"]; }

#pragma mark 缓存

- (NSDictionary *)cacheDictionary {
    [_lock lock];
    NSDictionary *d = [_cache copy];
    [_lock unlock];
    return d;
}

- (BOOL)loadCache {
    NSData *data = [NSData dataWithContentsOfFile:[self cachePath]];
    if (!data.length) return NO;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    [_lock lock];
    [_cache removeAllObjects];
    for (NSString *k in (NSDictionary *)obj) {
        id v = obj[k];
        if ([v isKindOfClass:[NSDictionary class]]) _cache[k] = v;
    }
    [_lock unlock];
    return YES;
}

- (BOOL)writeCache:(NSError **)err {
    NSDictionary *d = [self cacheDictionary];
    NSData *data = [NSJSONSerialization dataWithJSONObject:d options:0 error:err];
    if (!data) return NO;
    [[NSFileManager defaultManager] createDirectoryAtPath:self.cacheDirectory
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    return [data writeToFile:[self cachePath] options:NSDataWritingAtomic error:err];
}

- (DeskDiskVerdict *)cachedVerdictForCandidate:(DeskDiskCandidate *)c {
    if (!c) return nil;
    NSString *key = [DeskDiskVerdict cacheKeyForPath:c.path sizeBytes:c.sizeBytes];
    [_lock lock];
    NSDictionary *row = _cache[key];
    [_lock unlock];
    if (!row) return nil;
    double at = [row[@"at"] doubleValue];
    if (at <= 0) return nil;
    double age = [[NSDate date] timeIntervalSinceReferenceDate] - at;
    if (self.cacheTTL > 0 && age > self.cacheTTL) return nil;
    DeskDiskLevel level = DeskDiskLevelFromKey(row[@"level"]);
    if (level == DeskDiskLevelUnknown) return nil;
    return [[DeskDiskVerdict alloc] initWithPath:c.path
                                            name:row[@"name"] ?: c.name
                                           level:level
                                           plain:row[@"plain"] ?: @""
                                            tech:row[@"tech"] ?: @""
                                          source:@"缓存"
                                      sizeBytes:c.sizeBytes];
}

- (NSArray<DeskDiskVerdict *> *)cachedVerdictsForCandidates:(NSArray<DeskDiskCandidate *> *)candidates {
    NSMutableArray<DeskDiskVerdict *> *out = [NSMutableArray array];
    for (DeskDiskCandidate *c in candidates) {
        DeskDiskVerdict *v = [self cachedVerdictForCandidate:c];
        if (v) [out addObject:v];
    }
    return out;
}

- (void)storeVerdict:(DeskDiskVerdict *)verdict forCandidate:(DeskDiskCandidate *)c {
    if (!verdict || !c) return;
    if (![verdict.source isEqualToString:@"模型"]) return;   // 规则兜底不写缓存
    NSString *key = [DeskDiskVerdict cacheKeyForPath:c.path sizeBytes:c.sizeBytes];
    [_lock lock];
    _cache[key] = @{ @"level": DeskDiskLevelKey(verdict.level),
                     @"name": verdict.name ?: @"",
                     @"plain": verdict.plain ?: @"",
                     @"tech": verdict.tech ?: @"",
                     @"at": @([[NSDate date] timeIntervalSinceReferenceDate]) };
    [_lock unlock];
}

#pragma mark 增长解说

- (void)explainGrowth:(NSArray<NSDictionary *> *)items
            completion:(void (^)(NSArray<NSDictionary *> *, NSError *_Nullable))completion {
    if (!items.count) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }
    DeskModelRoute *route = _config.activeRoute;
    if (!route) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(@[], nil); });
        return;
    }
    NSMutableString *lines = [NSMutableString string];
    for (NSDictionary *it in items) {
        NSMutableString *files = [NSMutableString string];
        for (NSDictionary *f in it[@"files"] ?: @[]) {
            [files appendFormat:@"%@(%.2f GB) ", f[@"name"] ?: @"", [f[@"size_gb"] doubleValue]];
        }
        [lines appendFormat:@"%@ | 多了 %.2f GB | 长出来的东西：%@\n",
            it[@"path"] ?: @"", [it[@"delta_gb"] doubleValue], files.length ? files : @"（没细到文件）"];
    }
    NSArray<NSDictionary *> *messages = @[
        @{ @"role": @"system", @"content": kDiskGrowthPrompt },
        @{ @"role": @"user",   @"content": [NSString stringWithFormat:
            @"请解释下面这些地方最近多出来的内容。每行格式：路径 | 多了多少 | 长出来的东西。\n"
            @"用 JSON 回答，path 原样照抄第一列。\n\n%@", lines] }
    ];
    [DeskModelClient chatWithRoute:route messages:messages maxTokens:2048
                        completion:^(NSString *text, NSError *err) {
        NSMutableArray *out = [NSMutableArray array];
        NSString *json2 = DeskDiskExtractJSON(text ?: @"");
        if (json2.length) {
            id obj = [NSJSONSerialization JSONObjectWithData:[json2 dataUsingEncoding:NSUTF8StringEncoding]
                                                     options:0 error:NULL];
            if ([obj isKindOfClass:[NSDictionary class]]) {
                for (id row in obj[@"items"] ?: @[]) {
                    if (![row isKindOfClass:[NSDictionary class]]) continue;
                    NSDictionary *d = row;
                    NSString *path = d[@"path"];
                    NSString *plain = d[@"plain"];
                    if (![path isKindOfClass:[NSString class]] || ![plain isKindOfClass:[NSString class]]) continue;
                    if (!plain.length) continue;
                    [out addObject:@{ @"path": path, @"plain": plain }];
                }
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(out, err); });
    }];
}

#pragma mark 分类

- (void)classify:(NSArray<DeskDiskCandidate *> *)candidates
       completion:(void (^)(NSArray<DeskDiskVerdict *> *, NSError *_Nullable))completion {
    NSMutableArray<DeskDiskVerdict *> *results = [NSMutableArray array];
    NSMutableArray<DeskDiskCandidate *> *need = [NSMutableArray array];

    for (DeskDiskCandidate *c in candidates) {
        DeskDiskVerdict *hit = [self cachedVerdictForCandidate:c];
        if (hit) { [results addObject:hit]; continue; }
        [need addObject:c];
    }
    if (!need.count) {
        dispatch_async(dispatch_get_main_queue(), ^{ completion(results, nil); });
        return;
    }

    DeskModelRoute *route = _config.activeRoute;
    if (!route) {
        // 没配 Key：全部回落规则，不报错 —— 组件照常能用，只是解说没那么细。
        for (DeskDiskCandidate *c in need) {
            [results addObject:DeskDiskRuleVerdictForPath(c.path, c.sizeBytes)];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ completion(results, nil); });
        return;
    }

    NSUInteger batchSize = DeskDiskAIBatchSize();
    NSUInteger batchCount = (need.count + batchSize - 1) / batchSize;
    DeskDiskBatchState *state = [[DeskDiskBatchState alloc] init];
    for (DeskDiskVerdict *hit in results) [state.results addObject:hit];
    // 第一批也丢到主线程：模型回调在主线程，results 只能在主线程上改，
    // 否则扫描队列（app 里是后台队列）与主线程会同时改同一个数组。
    dispatch_async(dispatch_get_main_queue(), ^{
        [self sendDiskBatch:need index:0 batches:batchCount state:state retry:0 completion:completion];
    });
}

// 串行发批：一批没回来不发下一批，429 才不会连着撞。
// 用游标迭代而不是自递归的块：递归块要 __block 才能捕获自己，
// 而 __block 会触发 retain cycle 警告（-Werror 直接挂），游标法没有自引用。
- (void)sendDiskBatch:(NSArray<DeskDiskCandidate *> *)need
                 index:(NSUInteger)index
               batches:(NSUInteger)batchCount
                 state:(DeskDiskBatchState *)state
            completion:(void (^)(NSArray<DeskDiskVerdict *> *, NSError *_Nullable))completion {
    [self sendDiskBatch:need index:index batches:batchCount state:state retry:0 completion:completion];
}

// retry：失败批重试一次（思考型模型偶发把 token 吃满 → 正文空 → 整批判废）。
// 重试仍失败就走规则兜底，绝不无限重试。
- (void)sendDiskBatch:(NSArray<DeskDiskCandidate *> *)need
                 index:(NSUInteger)index
               batches:(NSUInteger)batchCount
                 state:(DeskDiskBatchState *)state
                retry:(NSUInteger)retry
            completion:(void (^)(NSArray<DeskDiskVerdict *> *, NSError *_Nullable))completion {
    if (index >= batchCount) {
        [self writeCache:NULL];
        completion(state.results, state.lastError);
        return;
    }
    NSUInteger batchSize = DeskDiskAIBatchSize();
    NSUInteger lo = index * batchSize;
    NSUInteger hi = MIN(lo + batchSize, need.count);
    NSArray<DeskDiskCandidate *> *batch = [need subarrayWithRange:NSMakeRange(lo, hi - lo)];
    NSArray<NSDictionary *> *messages = DeskDiskAIMessages(batch);
    DeskModelRoute *route = _config.activeRoute;
    if (!route) {
        for (DeskDiskCandidate *c in batch) {
            [state.results addObject:DeskDiskRuleVerdictForPath(c.path, c.sizeBytes)];
        }
        state.finished = state.finished + 1;
        [self sendDiskBatch:need index:index + 1 batches:batchCount state:state retry:0 completion:completion];
        return;
    }
    __weak typeof(self) weakSelf = self;
    // 思考型模型跑一批 15 条常常要 40–90 秒（30 秒默认超时会把整批判废），
    // 而且思考本身会吃掉 token 预算：maxTokens 给小了正文就是空的。
    [DeskModelClient chatWithRoute:route messages:messages maxTokens:16384 timeout:150.0
                        completion:^(NSString *text, NSError *err) {
        NSUInteger modelCount = 0;
        if (text.length) {
            NSString *perr = nil;
            NSArray<DeskDiskVerdict *> *verdicts = DeskDiskAIParseResponse(text, batch, &perr);
            if (verdicts.count) {
                for (DeskDiskVerdict *v in verdicts) {
                    [state.results addObject:v];
                    modelCount++;
                    // 找回候选以便写缓存
                    for (DeskDiskCandidate *c in batch) {
                        if ([c.path isEqualToString:v.path]) {
                            [weakSelf storeVerdict:v forCandidate:c];
                            break;
                        }
                    }
                }
            } else {
                state.lastError = err ?: [NSError errorWithDomain:@"DeskDiskAI" code:2
                                                        userInfo:@{NSLocalizedDescriptionKey: perr ?: @"校验不过"}];
                // 整批不可用：这批全走规则，绝不采纳半截结果
                for (DeskDiskCandidate *c in batch) {
                    [state.results addObject:DeskDiskRuleVerdictForPath(c.path, c.sizeBytes)];
                }
            }
        } else {
            state.lastError = err;
            for (DeskDiskCandidate *c in batch) {
                [state.results addObject:DeskDiskRuleVerdictForPath(c.path, c.sizeBytes)];
            }
        }
        // 模型只判了一部分时，剩下的候选必须补上规则兜底 ——
        // 否则这些条目既没档位也没白话，卡面上就是空的（曾经漏了 40 条）。
        if (modelCount == 0 && retry == 0) {
            NSString *why = state.lastError.localizedDescription ?: @"未知原因";
            if (weakSelf.onLog) {
                weakSelf.onLog([NSString stringWithFormat:@"第 %lu/%lu 批失败（%@），重试一次",
                                (unsigned long)(index + 1), (unsigned long)batchCount, why]);
            }
            state.lastError = nil;
            [weakSelf sendDiskBatch:need index:index batches:batchCount state:state retry:1 completion:completion];
            return;
        }
        NSUInteger ruleCount = 0;
        for (DeskDiskCandidate *c in batch) {
            BOOL covered = NO;
            for (DeskDiskVerdict *v in state.results) {
                if ([v.path isEqualToString:c.path]) { covered = YES; break; }
            }
            if (!covered) {
                [state.results addObject:DeskDiskRuleVerdictForPath(c.path, c.sizeBytes)];
                ruleCount++;
            }
        }
        NSString *logLine = [NSString stringWithFormat:
            @"第 %lu/%lu 批：模型 %lu 条 · 规则兜底 %lu 条 · 错误 %@",
            (unsigned long)(index + 1), (unsigned long)batchCount,
            (unsigned long)modelCount, (unsigned long)ruleCount,
            state.lastError.localizedDescription ?: @"无"];
        NSLog(@"[DeskDiskAI] %@", logLine);
        if (weakSelf.onLog) weakSelf.onLog(logLine);
        state.finished = state.finished + 1;
        // 每批都落盘：分类要跑好几分钟，中途重启也不能把已判定的批次丢掉
        [weakSelf writeCache:NULL];
        if (weakSelf.onProgress) weakSelf.onProgress((NSInteger)state.finished, (NSInteger)batchCount);
        [weakSelf sendDiskBatch:need index:index + 1 batches:batchCount state:state retry:0 completion:completion];
    }];
}

@end
