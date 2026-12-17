#import "exec_status.h"
#import "trae_credits.h"
#import <AppKit/AppKit.h>
#import <sqlite3.h>

static NSString *const kMinimaxBundleID = @"com.minimax.agent.cn";
static NSString *const kTraeBundleID = @"cn.trae.app";
static NSString *const kWorkbuddyBundleID = @"com.tencent.workbuddy.mac";
static NSString *const kDoubaoBundleID = @"com.work.pc.doubao";

const NSTimeInterval kExecActiveWindow = 300.0;   // 5 分钟内有存储写入才算在用
const NSTimeInterval kDoubaoExecWindow = 60.0;    // agent_infra 日志 60 秒内有写入算执行中

static NSString *ExecHome(NSString *rel) {
    return [NSHomeDirectory() stringByAppendingPathComponent:rel];
}

static BOOL ExecAppRunning(NSString *bundleID) {
    return [[NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID] count] > 0;
}

// 活跃时刻：今天给 HH:MM，更早给 MM-DD（北京时间）。
static NSString *ExecClockText(NSTimeInterval t, NSTimeInterval now) {
    if (t <= 0) return @"";
    NSTimeInterval todayStart = DeskCreditsDayStart(now);
    NSDateFormatter *f = [NSDateFormatter new];
    f.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    if (t >= todayStart) {
        f.dateFormat = @"HH:mm";
    } else {
        f.dateFormat = @"MM-dd";
    }
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
}

#pragma mark - DeskExecStatus

@implementation DeskExecStatus

- (instancetype)init {
    if ((self = [super init])) {
        _evidence = DeskExecEvidenceNone;
        _phase = DeskExecPhaseNone;
        _text = @"";
        _detail = @"";
        _rightText = @"";
        _contextRatio = -1.0;
        _todayBurn = -1.0;
        _todayCache = -1.0;
        _todayCalls = 0;
        _elapsed = -1.0;
        _executing = NO;
    }
    return self;
}

+ (instancetype)noneStatus {
    return [DeskExecStatus new];
}

- (id)copyWithZone:(NSZone *)zone {
    DeskExecStatus *c = [[DeskExecStatus allocWithZone:zone] init];
    c.evidence = _evidence;
    c.phase = _phase;
    c.text = _text;
    c.detail = _detail;
    c.rightText = _rightText;
    c.contextRatio = _contextRatio;
    c.todayBurn = _todayBurn;
    c.todayCache = _todayCache;
    c.todayCalls = _todayCalls;
    c.elapsed = _elapsed;
    c.active = _active;
    c.executing = _executing;
    return c;
}

@end

#pragma mark - 单文件增量缓存

// messages.jsonl 是追加式日志：记下读到哪、累计到哪，下次只解析新增部分。
@interface DeskMinimaxFileCache : NSObject
@property (nonatomic, assign) long long offset;
@property (nonatomic, assign) double burn;
@property (nonatomic, assign) double cache;
@property (nonatomic, assign) NSInteger calls;
@property (nonatomic, copy, nullable) NSString *lastRole;
@property (nonatomic, copy, nullable) NSString *lastStop;
@property (nonatomic, copy, nullable) NSString *lastTool;
@property (nonatomic, copy, nullable) NSArray *lastBlocks;
@property (nonatomic, assign) NSTimeInterval lastTS;       // 最后一条有效消息（ms 换算后）
@property (nonatomic, assign) NSTimeInterval turnStartTS;  // 本轮最后一条用户消息
@end

@implementation DeskMinimaxFileCache
- (instancetype)init {
    if ((self = [super init])) { _lastTS = -1; _turnStartTS = -1; }
    return self;
}
@end

#pragma mark - DeskExecSampler

@implementation DeskExecSampler {
    NSString *_minimaxRoot;
    NSString *_workbuddyDB;
    NSString *_traeRoot;
    NSString *_doubaoRoot;
    NSString *_doubaoLogDir;              // 校验可覆盖；nil 走 _doubaoRoot 推导
    NSMutableDictionary<NSString *, DeskMinimaxFileCache *> *_fileCache;
    NSMutableDictionary<NSNumber *, DeskExecStatus *> *_status;
}

- (instancetype)initWithMinimaxRoot:(NSString *)minimaxRoot
                        workbuddyDB:(NSString *)workbuddyDB
                           traeRoot:(NSString *)traeRoot
                         doubaoRoot:(NSString *)doubaoRoot {
    if ((self = [super init])) {
        _minimaxRoot = [minimaxRoot copy] ?: ExecHome(@".minimax/v2/sessions");
        _workbuddyDB = [workbuddyDB copy] ?: ExecHome(@".workbuddy/workbuddy.db");
        _traeRoot = [traeRoot copy]
            ?: ExecHome(@"Library/Application Support/Trae CN/User");
        _doubaoRoot = [doubaoRoot copy]
            ?: ExecHome(@"Library/Application Support/DoubaoWork/Default");
        _fileCache = [NSMutableDictionary dictionary];
        _status = [NSMutableDictionary dictionary];
    }
    return self;
}

- (instancetype)init {
    return [self initWithMinimaxRoot:nil workbuddyDB:nil traeRoot:nil doubaoRoot:nil];
}

- (void)setDoubaoLogDirForVerify:(NSString *)dir {
    _doubaoLogDir = [dir copy];
}

- (NSDictionary<NSNumber *, DeskExecStatus *> *)allStatuses {
    return [_status copy];
}

- (DeskExecStatus *)statusForPlatform:(DeskCreditsPlatform)platform {
    return _status[@(platform)] ?: [DeskExecStatus noneStatus];
}

- (void)sampleAt:(NSTimeInterval)now {
    [self sampleMiniMaxAt:now];
    [self sampleWorkbuddyAt:now];
    [self sampleTraeAt:now];
    [self sampleDoubaoAt:now];
    _status[@(DeskCreditsPlatformQoder)] = [DeskExecStatus noneStatus];
    _status[@(DeskCreditsPlatformLongCat)] = [DeskExecStatus noneStatus];
}

#pragma mark MiniMax

// 今天 + 前两天：会话按开始时间分目录，跨天会话的今天消息落在更早的目录里。
- (void)sampleMiniMaxAt:(NSTimeInterval)now {
    DeskExecStatus *s = [DeskExecStatus new];
    s.evidence = DeskExecEvidenceCall;
    _status[@(DeskCreditsPlatformMiniMax)] = s;

    NSTimeInterval todayStart = DeskCreditsDayStart(now);
    NSTimeInterval todayEnd = todayStart + 86400.0;
    NSString *dayKey = DeskCreditsDayKey(now);

    double burn = 0, cache = 0;
    NSInteger calls = 0;
    NSString *lastRole = nil, *lastStop = nil, *lastTool = nil;
    NSArray *lastBlocks = nil;
    NSTimeInterval lastTS = -1, turnStartTS = -1;

    for (NSInteger back = 0; back < 3; back++) {
        NSString *key = DeskCreditsDayKey(todayStart - back * 86400.0 + 12.0);
        NSString *dir = [_minimaxRoot stringByAppendingPathComponent:
                         [key stringByReplacingOccurrencesOfString:@"-" withString:@"/"]];
        NSArray<NSString *> *sessions = [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:dir error:NULL];
        if (!sessions) continue;
        for (NSString *name in sessions) {
            NSString *path = [[dir stringByAppendingPathComponent:name]
                stringByAppendingPathComponent:@"messages.jsonl"];
            NSDictionary *attrs = [[NSFileManager defaultManager]
                attributesOfItemAtPath:path error:NULL];
            if (!attrs) continue;
            long long size = [attrs fileSize];
            DeskMinimaxFileCache *c = _fileCache[path];
            if (!c || c.offset > size) {   // 新文件或被重写：整份重算
                c = [DeskMinimaxFileCache new];
                _fileCache[path] = c;
            }
            if (c.offset == size) continue;   // 没变就不碰
            [self accumulate:path into:c todayStart:todayStart todayEnd:todayEnd];
        }
    }

    // 聚合今天目录之外、但缓存里已累计的今天消息：逐文件相加即可，
    // 缓存只在解析时按 todayStart/todayEnd 过滤，跨天目录里的今天消息也算数。
    for (DeskMinimaxFileCache *c in _fileCache.allValues) {
        burn += c.burn;
        cache += c.cache;
        calls += c.calls;
        if (c.lastTS > lastTS) {
            lastTS = c.lastTS;
            lastRole = c.lastRole;
            lastStop = c.lastStop;
            lastTool = c.lastTool;
            lastBlocks = c.lastBlocks;
        }
        if (c.turnStartTS > turnStartTS) turnStartTS = c.turnStartTS;
    }
    (void)dayKey;

    BOOL running = ExecAppRunning(kMinimaxBundleID);
    s.todayBurn = burn;
    s.todayCache = cache;
    s.todayCalls = calls;

    if (lastTS <= 0) {
        // 今天没有任何调用：只能给进程级结论（进程开着 ≠ 在执行）。
        s.evidence = DeskExecEvidenceProcess;
        if (running) {
            s.phase = DeskExecPhaseRunning;
            s.text = @"已打开 · 今日无调用";
        } else {
            s.phase = DeskExecPhaseOff;
            s.text = @"未运行";
        }
        return;
    }

    DeskExecPhase phase = [DeskExecSampler phaseForLastRole:lastRole
                                                  stopReason:lastStop
                                                      blocks:lastBlocks];
    s.phase = phase;
    switch (phase) {
        case DeskExecPhaseThink: s.text = @"思考中"; break;
        case DeskExecPhaseTool:  s.text = @"工具调用中"; break;
        case DeskExecPhaseOut:   s.text = @"输出中"; break;
        case DeskExecPhaseWait:  s.text = @"等你回复"; break;
        default:
            s.phase = DeskExecPhaseRunning;
            s.text = @"已打开";
            break;
    }
    if (phase == DeskExecPhaseTool && lastTool.length) s.detail = lastTool;
    if (phase == DeskExecPhaseTool || phase == DeskExecPhaseThink || phase == DeskExecPhaseOut) {
        if (turnStartTS > 0) {
            s.elapsed = MAX(0.0, now - turnStartTS);
            s.rightText = [DeskExecSampler formatElapsed:s.elapsed];
        }
    }
    if (!s.rightText.length) s.rightText = ExecClockText(lastTS, now);
    // 执行中：真阶段且本轮消息还在活跃窗口内。仅凭最后一条旧消息的 stopReason 不算。
    if ((s.phase == DeskExecPhaseTool || s.phase == DeskExecPhaseThink || s.phase == DeskExecPhaseOut)
        && lastTS > 0 && (now - lastTS) <= kExecActiveWindow) {
        s.executing = YES;
    }
}

// 从 offset 起只读新增部分，且只处理到最后一个完整换行为止（半行留到下次）。
- (void)accumulate:(NSString *)path
              into:(DeskMinimaxFileCache *)c
        todayStart:(NSTimeInterval)todayStart
          todayEnd:(NSTimeInterval)todayEnd {
    NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!fh) return;
    @try {
        [fh seekToFileOffset:(unsigned long long)c.offset];
        NSData *chunk = [fh readDataToEndOfFile];
        if (!chunk.length) return;
        const char *bytes = (const char *)chunk.bytes;
        NSUInteger len = chunk.length;
        NSUInteger usable = len;
        while (usable > 0 && bytes[usable - 1] != '\n') usable--;
        if (usable == 0) return;

        NSUInteger start = 0;
        for (NSUInteger i = 0; i <= usable; i++) {
            if (i != usable && bytes[i] != '\n') continue;
            if (i > start) {
                NSData *line = [chunk subdataWithRange:NSMakeRange(start, i - start)];
                [self absorbLine:line into:c todayStart:todayStart todayEnd:todayEnd];
            }
            start = i + 1;
        }
        c.offset += (long long)usable;
    } @catch (NSException *e) {
        // 文件在读的过程中被截断 / 替换：下次采样按新 size 重算。
        c.offset = 0;
    } @finally {
        [fh closeFile];
    }
}

- (void)absorbLine:(NSData *)line
              into:(DeskMinimaxFileCache *)c
        todayStart:(NSTimeInterval)todayStart
          todayEnd:(NSTimeInterval)todayEnd {
    NSDictionary *row = [NSJSONSerialization JSONObjectWithData:line options:0 error:NULL];
    if (![row isKindOfClass:[NSDictionary class]]) return;
    NSDictionary *m = row[@"message"];
    if (![m isKindOfClass:[NSDictionary class]]) return;
    NSString *role = m[@"role"];
    if (![role isKindOfClass:[NSString class]]) return;
    // custom（后台任务结算等）不参与阶段判定，也不计 token。
    if ([role isEqualToString:@"custom"]) return;

    NSNumber *tsMS = m[@"timestamp"];
    NSTimeInterval ts = [tsMS isKindOfClass:[NSNumber class]] ? tsMS.doubleValue / 1000.0 : -1;

    if ([role isEqualToString:@"assistant"]) {
        NSDictionary *usage = m[@"usage"];
        if ([usage isKindOfClass:[NSDictionary class]] &&
            ts >= todayStart && ts < todayEnd) {
            double input = [usage[@"input"] doubleValue];
            double output = [usage[@"output"] doubleValue];
            double cacheWrite = [usage[@"cacheWrite"] doubleValue];
            c.burn += input + output + cacheWrite;
            c.cache += [usage[@"cacheRead"] doubleValue];
            c.calls += 1;
        }
    }
    if (ts <= 0) return;

    if ([role isEqualToString:@"user"]) c.turnStartTS = MAX(c.turnStartTS, ts);
    if (ts >= c.lastTS) {
        c.lastTS = ts;
        c.lastRole = role;
        NSString *stop = m[@"stopReason"];
        c.lastStop = [stop isKindOfClass:[NSString class]] ? stop : nil;
        id content = m[@"content"];
        c.lastBlocks = [content isKindOfClass:[NSArray class]] ? content : nil;
        c.lastTool = nil;
        // 工具结果自带 toolName；assistant 消息从 toolCall 块取。
        NSString *toolName = m[@"toolName"];
        if ([toolName isKindOfClass:[NSString class]]) c.lastTool = toolName;
        for (id b in c.lastBlocks) {
            if (![b isKindOfClass:[NSDictionary class]]) continue;
            if (![b[@"type"] isEqualToString:@"toolCall"]) continue;
            NSString *name = b[@"name"];
            if ([name isKindOfClass:[NSString class]]) c.lastTool = name;
        }
    }
}

#pragma mark WorkBuddy

- (void)sampleWorkbuddyAt:(NSTimeInterval)now {
    DeskExecStatus *s = [DeskExecStatus new];
    _status[@(DeskCreditsPlatformWorkBuddy)] = s;
    BOOL running = _forceWorkbuddyRunningForVerify || ExecAppRunning(kWorkbuddyBundleID);

    sqlite3 *db = NULL;
    if (sqlite3_open_v2(_workbuddyDB.fileSystemRepresentation, &db,
                        SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
        if (db) sqlite3_close(db);
        [self fillProcessOnly:s running:running lastActive:0 now:now];
        return;
    }
    sqlite3_busy_timeout(db, 200);
    // 多取一列 status：执行中与否只能靠任务态判定，不能用 last_activity_at 猜。
    // 排序优先「正在执行」的会话（working/active），其次才按活跃时间 —— 否则
    // 一个刚结束、last_activity_at 刚被写新的 completed 会话会排在真在跑的会话前面。
    const char *sql =
        "SELECT s.title, s.last_activity_at, s.status, u.used, u.size FROM sessions s "
        "LEFT JOIN session_usage u ON u.session_id = s.id "
        "WHERE (s.deleted_at IS NULL OR s.deleted_at = -1) "
        "ORDER BY (CASE WHEN s.status IN ('working','active') THEN 0 ELSE 1 END) ASC, "
        "s.last_activity_at DESC LIMIT 1";
    sqlite3_stmt *st = NULL;
    NSString *title = nil;
    NSString *taskStatus = nil;
    NSTimeInterval lastActive = 0;
    double used = -1, size = -1;
    if (sqlite3_prepare_v2(db, sql, -1, &st, NULL) == SQLITE_OK &&
        sqlite3_step(st) == SQLITE_ROW) {
        const char *t = (const char *)sqlite3_column_text(st, 0);
        title = t ? [NSString stringWithUTF8String:t] : nil;
        lastActive = sqlite3_column_int64(st, 1) / 1000.0;
        const char *stt = (const char *)sqlite3_column_text(st, 2);
        taskStatus = stt ? [NSString stringWithUTF8String:stt] : nil;
        if (sqlite3_column_type(st, 3) != SQLITE_NULL) used = sqlite3_column_double(st, 3);
        if (sqlite3_column_type(st, 4) != SQLITE_NULL) size = sqlite3_column_double(st, 4);
    }
    if (st) sqlite3_finalize(st);
    sqlite3_close(db);

    if (!title.length || lastActive <= 0) {
        [self fillProcessOnly:s running:running lastActive:0 now:now];
        return;
    }
    if (!running) {
        // 进程没开：只给上次活跃，不拿旧会话冒充当前。
        s.evidence = DeskExecEvidenceProcess;
        s.phase = DeskExecPhaseOff;
        s.text = [NSString stringWithFormat:@"上次活跃 %@", ExecClockText(lastActive, now)];
        return;
    }
    s.evidence = DeskExecEvidenceSession;
    s.phase = DeskExecPhaseRunning;
    s.text = title;
    // 执行中 = 任务态真的在进行 + 活跃窗口内。任务一旦 completed/archived，
    // 即使 last_activity_at 刚被写新也立刻停掉动效，不再空转满 5 分钟窗口。
    s.executing = [DeskExecSampler sessionStatusMeansExecuting:taskStatus]
                  && lastActive > 0 && (now - lastActive <= kExecActiveWindow);
    if (used >= 0 && size > 0) {
        s.contextRatio = MIN(1.0, used / size);
        s.rightText = [NSString stringWithFormat:@"%.0f%%", s.contextRatio * 100.0];
    } else {
        s.rightText = ExecClockText(lastActive, now);
    }
}

#pragma mark Trae / 豆包

- (void)sampleTraeAt:(NSTimeInterval)now {
    DeskExecStatus *s = [DeskExecStatus new];
    _status[@(DeskCreditsPlatformTrae)] = s;
    NSString *db = [_traeRoot stringByAppendingPathComponent:@"globalStorage/state.vscdb"];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:db error:NULL];
    NSTimeInterval mtime = attrs ? [attrs.fileModificationDate timeIntervalSince1970] : 0;
    BOOL running = DeskTraeIDERunning() || ExecAppRunning(kTraeBundleID);
    [self fillProcessOnly:s running:running lastActive:mtime now:now];
}

- (void)sampleDoubaoAt:(NSTimeInterval)now {
    DeskExecStatus *s = [DeskExecStatus new];
    _status[@(DeskCreditsPlatformDoubao)] = s;
    BOOL running = ExecAppRunning(kDoubaoBundleID);

    // 任务级证据：agent_infra 日志。豆包 agent 每跑一个工具就写一对
    // invoke / invoke result（带毫秒时间），会话结束整个文件停写。取最新日志文件，
    // 从尾部解析最后 method 与时间——等价于 MiniMax 的逐调用真值，可驱动执行中动效。
    NSString *logDir = _doubaoLogDir;
    if (!logDir.length) {
        // DoubaoWork/sdk_storage/log/agent_infra；_doubaoRoot 默认指到 DoubaoWork/Default
        NSString *workRoot = [_doubaoRoot stringByDeletingLastPathComponent];
        logDir = [workRoot stringByAppendingPathComponent:@"sdk_storage/log/agent_infra"];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *logs = [fm contentsOfDirectoryAtPath:logDir error:NULL];
    NSString *newestLog = nil;
    NSTimeInterval newestMtime = 0;
    for (NSString *name in logs) {
        if (![[name pathExtension] isEqualToString:@"log"]) continue;
        NSString *path = [logDir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:NULL];
        if (!attrs) continue;
        NSTimeInterval t = [attrs.fileModificationDate timeIntervalSince1970];
        if (t > newestMtime) { newestMtime = t; newestLog = path; }
    }

    if (newestLog.length) {
        // 只读尾部 16KB：日志按调用追加，最后一条 invoke 一定在尾部。
        NSFileHandle *fh = [NSFileHandle fileHandleForReadingAtPath:newestLog];
        NSString *tail = @"";
        @try {
            unsigned long long size = [fh seekToEndOfFile];
            unsigned long long back = MIN(size, (unsigned long long)16384);
            [fh seekToFileOffset:size - back];
            tail = [[NSString alloc] initWithData:[fh readDataToEndOfFile]
                                         encoding:NSUTF8StringEncoding] ?: @"";
        } @catch (NSException *e) {
            tail = @"";
        } @finally {
            [fh closeFile];
        }
        NSTimeInterval lastT = [DeskExecSampler doubaoLastTimeFromLogTail:tail];
        NSString *method = [DeskExecSampler doubaoMethodFromLogTail:tail];
        if (lastT > 0 && [DeskExecSampler doubaoExecutingFromTime:lastT now:now]) {
            // 执行中：Call 级证据，逐调用工具名进 detail，会话执行时长进 elapsed。
            s.evidence = DeskExecEvidenceCall;
            s.phase = DeskExecPhaseTool;
            s.detail = method ?: @"";
            s.text = @"工具调用中";
            s.elapsed = MAX(0.0, now - lastT);
            s.rightText = [DeskExecSampler formatElapsed:s.elapsed];
            s.executing = YES;
            _status[@(DeskCreditsPlatformDoubao)] = s;
            return;
        }
    }

    // 非执行中：退回进程级事实（已打开 / 未运行 + leveldb mtime 时刻）。
    NSString *leveldb = [_doubaoRoot stringByAppendingPathComponent:@"Local Storage/leveldb"];
    NSTimeInterval newest = 0;
    for (NSString *name in [fm contentsOfDirectoryAtPath:leveldb error:NULL]) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:
            [leveldb stringByAppendingPathComponent:name] error:NULL];
        if (!attrs) continue;
        NSTimeInterval t = [attrs.fileModificationDate timeIntervalSince1970];
        if (t > newest) newest = t;
    }
    [self fillProcessOnly:s running:running lastActive:newest now:now];
}

// 进程级：只说「进程开着」这个事实，绝不用「运行中」这类会被读成"正在执行"的措辞。
// 本机读不到 Trae / 豆包的对话与阶段（agent 日志是二进制压缩格式，会话在云端），
// 存储活跃度只说明 IDE 在被使用，不代表 agent 在跑任务。
- (void)fillProcessOnly:(DeskExecStatus *)s
                running:(BOOL)running
             lastActive:(NSTimeInterval)lastActive
                    now:(NSTimeInterval)now {
    s.evidence = DeskExecEvidenceProcess;
    s.active = (lastActive > 0 && now - lastActive < kExecActiveWindow);
    // 进程级的存储 mtime 在 IDE 空闲时也会刷新（Trae 启动/后台写 state.vscdb），
    // 不能当「执行中」证据 —— executing 保持 NO，卡面不给执行中动效。
    if (running) {
        s.phase = DeskExecPhaseRunning;
        s.text = s.active ? @"已打开" : @"已打开 · 空闲";
        s.rightText = ExecClockText(lastActive, now);
    } else {
        // 未运行：文案只说「未运行」，活跃时刻归右对齐值列（与运行态同构）。
        s.phase = DeskExecPhaseOff;
        s.text = @"未运行";
        s.rightText = ExecClockText(lastActive, now);
    }
}

#pragma mark 纯函数

+ (NSDictionary *)aggregateMinimaxData:(NSData *)data
                            todayStart:(NSTimeInterval)todayStart
                              todayEnd:(NSTimeInterval)todayEnd {
    DeskMinimaxFileCache *c = [DeskMinimaxFileCache new];
    DeskExecSampler *tmp = [DeskExecSampler new];
    const char *bytes = (const char *)data.bytes;
    NSUInteger len = data.length, start = 0;
    for (NSUInteger i = 0; i <= len; i++) {
        if (i != len && bytes[i] != '\n') continue;
        if (i > start) {
            [tmp absorbLine:[data subdataWithRange:NSMakeRange(start, i - start)]
                       into:c todayStart:todayStart todayEnd:todayEnd];
        }
        start = i + 1;
    }
    return @{
        @"burn": @(c.burn), @"cache": @(c.cache), @"calls": @(c.calls),
        @"lastRole": c.lastRole ?: @"", @"lastStop": c.lastStop ?: @"",
        @"lastTool": c.lastTool ?: @"", @"lastTS": @(c.lastTS),
        @"turnStartTS": @(c.turnStartTS),
    };
}

+ (DeskExecPhase)phaseForLastRole:(NSString *)role
                       stopReason:(NSString *)stopReason
                           blocks:(NSArray *)blocks {
    if (![role isKindOfClass:[NSString class]]) return DeskExecPhaseNone;
    if ([role isEqualToString:@"toolResult"]) return DeskExecPhaseTool;
    if ([role isEqualToString:@"user"]) return DeskExecPhaseThink;
    if (![role isEqualToString:@"assistant"]) return DeskExecPhaseNone;
    if ([stopReason isEqualToString:@"toolUse"]) return DeskExecPhaseTool;
    if ([stopReason isEqualToString:@"stop"]) return DeskExecPhaseWait;
    // 没有 stopReason：这条还在流式写，先看有没有工具调用。
    for (id b in blocks) {
        if ([b isKindOfClass:[NSDictionary class]] &&
            [b[@"type"] isEqualToString:@"toolCall"]) return DeskExecPhaseTool;
    }
    return DeskExecPhaseOut;
}

+ (BOOL)sessionStatusMeansExecuting:(NSString *)status {
    if (![status isKindOfClass:[NSString class]]) return NO;
    NSString *s = [status lowercaseString];
    // WorkBuddy sessions.status 取值：working / active（进行中）；
    // completed / archived / pending / 其它（含 nil）都不是执行中。
    return [s isEqualToString:@"working"] || [s isEqualToString:@"active"];
}

// 从 agent_infra 日志尾部取最后一条 invoke 的 method。日志形如：
// [2026-12-17T12:33:09.345+08:00](pid|tid)[I][...] agent_infra invoke, method=local_runtime:shell:run_task, ...
// 只取最后的 method=，剥掉 local_runtime: 前缀，留可读工具名。
+ (NSString *)doubaoMethodFromLogTail:(NSString *)text {
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSString *method = nil;
    NSRange from = [text rangeOfString:@"agent_infra invoke, method="];
    while (from.location != NSNotFound) {
        NSUInteger start = NSMaxRange(from);
        NSUInteger end = start;
        while (end < text.length) {
            unichar c = [text characterAtIndex:end];
            if (c == ',' || c == '\n' || c == ' ' || c == '}') break;
            end++;
        }
        if (end > start) method = [text substringWithRange:NSMakeRange(start, end - start)];
        NSRange next = [text rangeOfString:@"agent_infra invoke, method="
                                   options:0 range:NSMakeRange(end, text.length - end)];
        from = next;
    }
    if (!method.length) return nil;
    NSString *clean = [method stringByReplacingOccurrencesOfString:@"local_runtime:" withString:@""];
    return clean.length ? clean : method;
}

// 取尾部最后一个毫秒时间戳 [2026-12-17T12:33:09.345+08:00]，返回 Unix 秒。
+ (NSTimeInterval)doubaoLastTimeFromLogTail:(NSString *)text {
    if (![text isKindOfClass:[NSString class]]) return 0;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:
        @"\\[(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})\\.(\\d{3})[+-]\\d{2}:\\d{2}\\]"
        options:0 error:NULL];
    NSArray *matches = [re matchesInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!matches.count) return 0;
    NSTextCheckingResult *last = matches.lastObject;
    NSInteger y = [[text substringWithRange:[last rangeAtIndex:1]] integerValue];
    NSInteger mo = [[text substringWithRange:[last rangeAtIndex:2]] integerValue];
    NSInteger d = [[text substringWithRange:[last rangeAtIndex:3]] integerValue];
    NSInteger h = [[text substringWithRange:[last rangeAtIndex:4]] integerValue];
    NSInteger mi = [[text substringWithRange:[last rangeAtIndex:5]] integerValue];
    NSInteger s = [[text substringWithRange:[last rangeAtIndex:6]] integerValue];
    NSInteger ms = [[text substringWithRange:[last rangeAtIndex:7]] integerValue];

    // 按北京时间 +08:00 解释（日志都是 +08:00），转成 Unix 秒。
    NSCalendar *cal = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    cal.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Shanghai"];
    NSDateComponents *c = [NSDateComponents new];
    c.year = y; c.month = mo; c.day = d; c.hour = h; c.minute = mi; c.second = s;
    c.nanosecond = (NSInteger)ms * 1000000;
    NSTimeInterval t = [[cal dateFromComponents:c] timeIntervalSince1970];
    return t > 0 ? t : 0;
}

+ (BOOL)doubaoExecutingFromTime:(NSTimeInterval)lastTime now:(NSTimeInterval)now {
    if (lastTime <= 0) return NO;
    NSTimeInterval age = now - lastTime;
    // 容忍时钟偏差：未来时间（age 略负）也算执行中；超过窗口收光。
    return age <= kDoubaoExecWindow;
}

+ (NSString *)formatTokens:(double)value {
    if (value < 0) return @"—";
    if (value >= 1e6) {
        NSString *fmt = value >= 1e7 ? @"%.1fM" : @"%.2fM";
        NSString *s = [NSString stringWithFormat:fmt, value / 1e6];
        s = [s stringByReplacingOccurrencesOfString:@".00" withString:@""];
        return [s stringByReplacingOccurrencesOfString:@".0M" withString:@"M"];
    }
    if (value >= 1e3) {
        NSString *fmt = value >= 1e5 ? @"%.0fK" : @"%.1fK";
        NSString *s = [NSString stringWithFormat:fmt, value / 1e3];
        return [s stringByReplacingOccurrencesOfString:@".0K" withString:@"K"];
    }
    return [NSString stringWithFormat:@"%.0f", value];
}

+ (NSString *)formatElapsed:(NSTimeInterval)seconds {
    if (seconds < 0) return @"";
    long long s = (long long)seconds;
    return [NSString stringWithFormat:@"%02lld:%02lld", s / 60, s % 60];
}

@end
