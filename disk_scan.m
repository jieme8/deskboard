#import "disk_scan.h"
#import <AppKit/AppKit.h>

#pragma mark - 卷 / 条目 / 快照

@implementation DeskDiskVolume
@end

@implementation DeskDiskItem

- (instancetype)init {
    if ((self = [super init])) {
        _path = @"";
        _name = @"";
        _volumePath = @"";
    }
    return self;
}

@end

@implementation DeskDiskSnapshot

- (instancetype)init {
    if ((self = [super init])) {
        _volumes = @[];
        _items = @[];
        _complete = NO;
    }
    return self;
}

@end

#pragma mark - 纯函数

NSArray<NSDictionary *> *DeskDiskParseDuOutput(NSString *stdout) {
    NSMutableArray<NSDictionary *> *out = [NSMutableArray array];
    if (!stdout.length) return out;
    for (NSString *line in [stdout componentsSeparatedByString:@"\n"]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
                             [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (!trimmed.length) continue;
        NSRange tab = [trimmed rangeOfString:@"\t"];
        if (tab.location == NSNotFound) continue;
        NSString *kbPart = [trimmed substringToIndex:tab.location];
        NSString *path = [trimmed substringFromIndex:tab.location + 1];
        path = [path stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (!path.length) continue;
        NSScanner *sc = [NSScanner scannerWithString:kbPart];
        long long kb = 0;
        if (![sc scanLongLong:&kb] || kb < 0) continue;
        [out addObject:@{ @"kb": @(kb), @"path": path }];
    }
    return out;
}

NSInteger DeskDiskCountRestricted(NSString *stderr) {
    if (!stderr.length) return 0;
    NSInteger n = 0;
    for (NSString *line in [stderr componentsSeparatedByString:@"\n"]) {
        if ([line containsString:@"Permission denied"] || [line containsString:@"Operation not permitted"]) {
            n++;
        }
    }
    return n;
}

BOOL DeskDiskShouldScanVolume(NSString *path, BOOL isLocal, BOOL isReadOnly, BOOL isEjectable) {
    if (!path.length) return NO;
    if (!isLocal) return NO;                       // 网络卷：慢且会飘
    if ([path isEqualToString:@"/System/Volumes/Data"]) return YES;   // 主数据卷
    if ([path hasPrefix:@"/Library/Developer/CoreSimulator/Volumes/"]) return YES; // 模拟器 runtime
    if ([path hasPrefix:@"/Volumes/"]) {
        // 挂载的磁盘映像：内容在映像文件里已经算过一遍，扫了就是重复计数
        if (isReadOnly && isEjectable) return NO;
        return YES;
    }
    return NO;   // "/"(只读系统卷)、Preboot、VM、Update、home 自动化挂载都跳过
}

NSString *DeskDiskFormatBytes(double bytes) {
    if (bytes < 0) return @"—";
    const double KB = 1024.0, MB = KB * 1024.0, GB = MB * 1024.0, TB = GB * 1024.0;
    if (bytes >= TB) return [NSString stringWithFormat:@"%.1f TB", bytes / TB];
    if (bytes >= GB) return [NSString stringWithFormat:@"%.1f GB", bytes / GB];
    if (bytes >= MB) return [NSString stringWithFormat:@"%.0f MB", bytes / MB];
    if (bytes >= KB) return [NSString stringWithFormat:@"%.0f KB", bytes / KB];
    return [NSString stringWithFormat:@"%.0f B", bytes];
}

// 主卷容量：只读系统卷属性，微秒级返回。
DeskDiskVolume *DeskDiskPrimaryVolume(void) {
    static NSString *const path = @"/System/Volumes/Data";
    NSURL *u = [NSURL fileURLWithPath:path];
    DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
    v.path = path;
    v.primary = YES;
    NSArray<NSURLResourceKey> *keys = @[NSURLVolumeNameKey, NSURLVolumeTotalCapacityKey,
                                         NSURLVolumeAvailableCapacityKey,
                                         NSURLVolumeAvailableCapacityForImportantUsageKey];
    NSMutableDictionary *vals = [NSMutableDictionary dictionary];
    for (NSURLResourceKey k in keys) {
        id val = nil;
        if ([u getResourceValue:&val forKey:k error:NULL] && val) vals[k] = val;
    }
    NSString *name = vals[NSURLVolumeNameKey];
    v.name = [name isKindOfClass:[NSString class]] && name.length ? name : @"Macintosh HD";
    v.totalBytes = [vals[NSURLVolumeTotalCapacityKey] doubleValue];
    v.freeBytes = [vals[NSURLVolumeAvailableCapacityKey] doubleValue];
    double important = [vals[NSURLVolumeAvailableCapacityForImportantUsageKey] doubleValue];
    v.purgeableBytes = MAX(0.0, important - v.freeBytes);
    v.usedBytes = MAX(0.0, v.totalBytes - v.freeBytes);
    if (v.totalBytes <= 0) return nil;
    return v;
}

double DeskDiskGB(double bytes) { return round(bytes / (1024.0 * 1024.0 * 1024.0) * 100.0) / 100.0; }

NSString *DeskDiskFormatDelta(double bytes) {
    if (bytes == 0) return @"0 B";
    NSString *sign = bytes > 0 ? @"+" : @"−";   // 减号用 U+2212，比连字符更像减法
    return [sign stringByAppendingString:DeskDiskFormatBytes(fabs(bytes))];
}

NSArray<DeskDiskItem *> *DeskDiskEffectiveScanItems(NSArray<DeskDiskItem *> *items) {
    NSMutableArray<DeskDiskItem *> *out = [NSMutableArray array];
    NSMutableSet<NSString *> *replaced = [NSMutableSet set];
    for (DeskDiskItem *v in items) {
        for (DeskDiskItem *w in items) {
            if (w == v) continue;
            if ([w.path hasPrefix:[v.path stringByAppendingString:@"/"]]) {
                [replaced addObject:v.path];
                break;
            }
        }
    }
    for (DeskDiskItem *v in items) {
        if ([replaced containsObject:v.path]) continue;
        [out addObject:v];
    }
    return out;
}

NSArray<DeskDiskItem *> *DeskDiskDiffItems(NSArray<DeskDiskItem *> *now,
                                           NSArray<DeskDiskItem *> *before) {
    NSMutableDictionary<NSString *, DeskDiskItem *> *old = [NSMutableDictionary dictionary];
    for (DeskDiskItem *it in before) {
        if (it.path.length) old[it.path] = it;
    }
    NSMutableArray<DeskDiskItem *> *deltas = [NSMutableArray array];
    for (DeskDiskItem *it in now) {
        DeskDiskItem *o = old[it.path];
        double d = it.sizeBytes - (o ? o.sizeBytes : 0.0);
        if (fabs(d) < 1.0) continue;   // 一字节以内的抖动不算变化
        DeskDiskItem *n = [[DeskDiskItem alloc] init];
        n.path = it.path;
        n.name = it.name;
        n.volumePath = it.volumePath;
        n.depth = it.depth;
        n.isDir = it.isDir;
        n.mtime = it.mtime;
        n.sizeBytes = it.sizeBytes;
        n.deltaBytes = d;
        [deltas addObject:n];
    }
    // 增长多的排前面；同样多时小的（新的）排前面，更可能是新下载的东西
    [deltas sortUsingComparator:^NSComparisonResult(DeskDiskItem *a, DeskDiskItem *b) {
        double aa = fabs(a.deltaBytes), bb = fabs(b.deltaBytes);
        if (aa > bb) return NSOrderedAscending;
        if (aa < bb) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return deltas;
}

#pragma mark - 快照存读

static NSDictionary *DeskDiskItemToDict(DeskDiskItem *it) {
    return @{ @"path": it.path ?: @"",
              @"name": it.name ?: @"",
              @"size": @(it.sizeBytes),
              @"mtime": @(it.mtime),
              @"dir": @(it.isDir),
              @"vol": it.volumePath ?: @"",
              @"depth": @(it.depth) };
}

static DeskDiskItem *DeskDiskItemFromDict(NSDictionary *d) {
    DeskDiskItem *it = [[DeskDiskItem alloc] init];
    it.path = d[@"path"] ?: @"";
    it.name = d[@"name"] ?: @"";
    it.sizeBytes = [d[@"size"] doubleValue];
    it.mtime = [d[@"mtime"] doubleValue];
    it.isDir = [d[@"dir"] boolValue];
    it.volumePath = d[@"vol"] ?: @"";
    it.depth = [d[@"depth"] integerValue];
    return it;
}

NSDictionary *DeskDiskSnapshotToDictionary(DeskDiskSnapshot *snap) {
    NSMutableArray *vols = [NSMutableArray array];
    for (DeskDiskVolume *v in snap.volumes) {
        [vols addObject:@{ @"name": v.name ?: @"", @"path": v.path ?: @"",
                            @"total": @(v.totalBytes), @"used": @(v.usedBytes),
                            @"free": @(v.freeBytes), @"purge": @(v.purgeableBytes),
                            @"primary": @(v.primary) }];
    }
    NSMutableArray *items = [NSMutableArray array];
    for (DeskDiskItem *it in snap.items) [items addObject:DeskDiskItemToDict(it)];
    return @{ @"at": @(snap.scannedAt),
              @"volumes": vols,
              @"items": items,
              @"restricted": @(snap.restrictedCount),
              @"elapsed": @(snap.elapsedSeconds),
              @"complete": @(snap.complete) };
}

DeskDiskSnapshot *DeskDiskSnapshotFromDictionary(NSDictionary *dict) {
    if (![dict isKindOfClass:[NSDictionary class]]) return nil;
    // 缺键就是坏文件：宁可当没有快照，也不能还原出一个空壳当真数据用
    if (![dict[@"volumes"] isKindOfClass:[NSArray class]] &&
        ![dict[@"items"] isKindOfClass:[NSArray class]]) return nil;
    DeskDiskSnapshot *snap = [[DeskDiskSnapshot alloc] init];
    snap.scannedAt = [dict[@"at"] doubleValue];
    snap.restrictedCount = [dict[@"restricted"] integerValue];
    snap.elapsedSeconds = [dict[@"elapsed"] doubleValue];
    snap.complete = [dict[@"complete"] boolValue];
    NSMutableArray *vols = [NSMutableArray array];
    for (NSDictionary *d in dict[@"volumes"] ?: @[]) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
        v.name = d[@"name"] ?: @"";
        v.path = d[@"path"] ?: @"";
        v.totalBytes = [d[@"total"] doubleValue];
        v.usedBytes = [d[@"used"] doubleValue];
        v.freeBytes = [d[@"free"] doubleValue];
        v.purgeableBytes = [d[@"purge"] doubleValue];
        v.primary = [d[@"primary"] boolValue];
        [vols addObject:v];
    }
    snap.volumes = vols;
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *d in dict[@"items"] ?: @[]) {
        if (![d isKindOfClass:[NSDictionary class]]) continue;
        [items addObject:DeskDiskItemFromDict(d)];
    }
    snap.items = items;
    return snap;
}

BOOL DeskDiskWriteSnapshot(DeskDiskSnapshot *snap, NSString *path, NSError **err) {
    if (!snap || !path.length) {
        if (err) *err = [NSError errorWithDomain:@"DeskDisk" code:1 userInfo:@{NSLocalizedDescriptionKey: @"参数缺失"}];
        return NO;
    }
    NSData *data = [NSJSONSerialization dataWithJSONObject:DeskDiskSnapshotToDictionary(snap)
                                                   options:0 error:err];
    if (!data) return NO;
    NSString *dir = [path stringByDeletingLastPathComponent];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    return [data writeToFile:path options:NSDataWritingAtomic error:err];
}

DeskDiskSnapshot *DeskDiskReadSnapshot(NSString *path) {
    if (!path.length) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return nil;
    return DeskDiskSnapshotFromDictionary(obj);
}

// 并发 du 的结果槽：每个目标一个，槽只被自己那条线程写，不用加锁。
@interface DeskDiskDuResult : NSObject
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *rows;
@property (nonatomic, assign) NSInteger restricted;
@end

@implementation DeskDiskDuResult
- (instancetype)init {
    if ((self = [super init])) { _rows = [NSMutableArray array]; }
    return self;
}
@end

// 下钻最多钻几个目录：du -d 1 会把整棵子树再走一遍，钻太多扫描时间直接翻倍。
static const NSInteger kDrillMaxDirs = 6;

#pragma mark - 扫描器

@interface DeskDiskScanner ()
{
    dispatch_queue_t _queue;
    NSMutableArray<NSTask *> *_tasks;     // 在跑的 du 进程，取消时全部 terminate
    NSLock *_taskLock;
    BOOL _cancelled;
    NSMutableArray<DeskDiskItem *> *_items;
    NSMutableArray<DeskDiskVolume *> *_volumes;
    NSInteger _restricted;
    NSTimeInterval _startedAt;
    BOOL _running;
}
@end

@implementation DeskDiskScanner

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hujie.deskboard.disk.scan", DISPATCH_QUEUE_SERIAL);
        _tasks = [NSMutableArray array];
        _taskLock = [NSLock new];
        _items = [NSMutableArray array];
        _volumes = [NSMutableArray array];
        _drillRatio = 0.02;
        _maxConcurrent = 3;
    }
    return self;
}

- (BOOL)running { return _running; }

// 挂载卷枚举：只留真占地方、又不重复计数的那些。
// 按路径取一个卷的容量信息（主数据卷走这里补进来）。
- (DeskDiskVolume *)volumeAtPath:(NSString *)path name:(NSString *)fallbackName {
    NSURL *u = [NSURL fileURLWithPath:path];
    DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
    v.path = path;
    NSString *volName = [self stringVolumeValue:u key:NSURLVolumeNameKey];
    v.name = volName.length ? volName : fallbackName;
    v.totalBytes = [self doubleVolumeValue:u key:NSURLVolumeTotalCapacityKey];
    v.freeBytes = [self doubleVolumeValue:u key:NSURLVolumeAvailableCapacityKey];
    double important = [self doubleVolumeValue:u key:NSURLVolumeAvailableCapacityForImportantUsageKey];
    v.purgeableBytes = MAX(0.0, important - v.freeBytes);
    v.usedBytes = MAX(0.0, v.totalBytes - v.freeBytes);
    if (v.totalBytes <= 0) return nil;
    return v;
}

- (NSArray<DeskDiskVolume *> *)enumerateVolumes {
    NSArray<NSURLResourceKey> *keys = @[
        NSURLVolumeTotalCapacityKey,
        NSURLVolumeAvailableCapacityKey,
        NSURLVolumeAvailableCapacityForImportantUsageKey,
        NSURLVolumeIsLocalKey,
        NSURLVolumeIsEjectableKey,
        NSURLVolumeIsRemovableKey,
        NSURLVolumeIsReadOnlyKey,
        NSURLVolumeNameKey,
    ];
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager]
        mountedVolumeURLsIncludingResourceValuesForKeys:keys options:0];
    NSMutableArray<DeskDiskVolume *> *out = [NSMutableArray array];
    for (NSURL *u in urls) {
        NSString *path = u.path ?: @"";
        BOOL isLocal = [self boolVolumeValue:u key:NSURLVolumeIsLocalKey];
        BOOL isReadOnly = [self boolVolumeValue:u key:NSURLVolumeIsReadOnlyKey];
        BOOL isEjectable = [self boolVolumeValue:u key:NSURLVolumeIsEjectableKey];
        BOOL isRemovable = [self boolVolumeValue:u key:NSURLVolumeIsRemovableKey];
        if (!DeskDiskShouldScanVolume(path, isLocal, isReadOnly, isEjectable || isRemovable)) continue;

        DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
        v.path = path;
        v.primary = [path isEqualToString:@"/System/Volumes/Data"];
        NSString *volName = [self stringVolumeValue:u key:NSURLVolumeNameKey];
        v.name = volName.length ? volName : path.lastPathComponent;
        v.totalBytes = [self doubleVolumeValue:u key:NSURLVolumeTotalCapacityKey];
        v.freeBytes = [self doubleVolumeValue:u key:NSURLVolumeAvailableCapacityKey];
        double important = [self doubleVolumeValue:u key:NSURLVolumeAvailableCapacityForImportantUsageKey];
        // 可回收空间：重要可用 与 普通可用 的差（APFS 会先清 purgeable）
        v.purgeableBytes = MAX(0.0, important - v.freeBytes);
        v.usedBytes = MAX(0.0, v.totalBytes - v.freeBytes);
        if (v.totalBytes <= 0) continue;
        [out addObject:v];
    }
    // mountedVolumeURLs **不返回 /System/Volumes/Data**（macOS 只把密封的 "/" 系统卷列出来），
    // 而真正装数据的恰恰是 Data 卷（用户目录 / Applications / Library 都在它上面）。
    // 不显式补上，全盘扫描就只剩几个小卷 —— 这坑踩过一次。
    BOOL hasData = NO;
    for (DeskDiskVolume *v in out) {
        if ([v.path isEqualToString:@"/System/Volumes/Data"]) { hasData = YES; break; }
    }
    if (!hasData) {
        DeskDiskVolume *v = [self volumeAtPath:@"/System/Volumes/Data" name:@"Macintosh HD"];
        if (v) {
            v.primary = YES;
            [out addObject:v];
        }
    }

    // 主卷排前面，界面第一个显示的就是它
    [out sortUsingComparator:^NSComparisonResult(DeskDiskVolume *a, DeskDiskVolume *b) {
        if (a.primary != b.primary) return a.primary ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return out;
}

// 卷资源取值：三个小工具各管一种类型，别在循环里手写一堆 if。
- (id)volumeValue:(NSURL *)u key:(NSURLResourceKey)key {
    id v = nil;
    if (![u getResourceValue:&v forKey:key error:NULL]) return nil;
    return v;
}
- (BOOL)boolVolumeValue:(NSURL *)u key:(NSURLResourceKey)key {
    return [[self volumeValue:u key:key] boolValue];
}
- (double)doubleVolumeValue:(NSURL *)u key:(NSURLResourceKey)key {
    return [[self volumeValue:u key:key] doubleValue];
}
- (NSString *)stringVolumeValue:(NSURL *)u key:(NSURLResourceKey)key {
    id v = [self volumeValue:u key:key];
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

// 跑一次 du：参数是完整参数表。返回 stdout / stderr。
- (void)runDu:(NSArray<NSString *> *)args
    stdout:(NSString *_Nullable *_Nullable)outStr
    stderr:(NSString *_Nullable *_Nullable)errStr {
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/du"];
    task.arguments = args;
    NSPipe *outPipe = [NSPipe pipe];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardOutput = outPipe;
    task.standardError = errPipe;

    [_taskLock lock];
    BOOL cancelled = _cancelled;
    if (!cancelled) [_tasks addObject:task];
    [_taskLock unlock];
    if (cancelled) return;

    NSError *launchErr = nil;
    if (![task launchAndReturnError:&launchErr]) return;

    // stdout 与 stderr 必须同时读：先读 stdout 到 EOF 会等到子进程退出，
    // 而子进程可能正卡在写满的 stderr 缓冲区上，两边一起等就是死锁。
    __block NSData *outData = nil;
    __block NSData *errData = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        outData = [outPipe.fileHandleForReading readDataToEndOfFile];
        dispatch_semaphore_signal(sem);
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        errData = [errPipe.fileHandleForReading readDataToEndOfFile];
        dispatch_semaphore_signal(sem);
    });
    [task waitUntilExit];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));

    [_taskLock lock];
    [_tasks removeObject:task];
    [_taskLock unlock];

    if (outStr) *outStr = outData ? [[NSString alloc] initWithData:outData encoding:NSUTF8StringEncoding] : @"";
    if (errStr) *errStr = errData ? [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding] : @"";
}

- (NSArray<NSString *> *)childrenOf:(NSString *)dir {
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:dir error:NULL];
    if (!names) return @[];
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *n in names) {
        if ([n hasPrefix:@"."] && ![n isEqualToString:@".Trash"]) continue;   // 隐藏项不逐个扫
        [out addObject:[dir stringByAppendingPathComponent:n]];
    }
    return out;
}

- (void)start {
    [self startWithVolumePaths:nil];
}

- (void)startWithVolumePaths:(NSArray<NSString *> *)paths {
    if (_running) return;
    _running = YES;
    _cancelled = NO;
    [_items removeAllObjects];
    [_volumes removeAllObjects];
    _restricted = 0;
    _startedAt = [NSDate timeIntervalSinceReferenceDate];

    dispatch_async(_queue, ^{
        NSArray<DeskDiskVolume *> *vols = paths.count ? [self volumesForPaths:paths] : [self enumerateVolumes];
        if (self->_cancelled) { [self finishWithSnapshot:nil]; return; }
        for (DeskDiskVolume *v in vols) [self->_volumes addObject:v];

        // 第一轮：每个卷的下一级目录，逐个 du，并发上限 3，谁先完成谁先上屏。
        // 串行跑过一次：2 分 04 秒的扫描被拉成 5 分钟以上。并发是必须的。
        NSMutableArray<NSString *> *targets = [NSMutableArray array];
        NSMutableDictionary<NSString *, NSString *> *targetVolume = [NSMutableDictionary dictionary];
        for (DeskDiskVolume *v in vols) {
            for (NSString *child in [self childrenOf:v.path]) {
                [targets addObject:child];
                targetVolume[child] = v.path;
            }
        }
        NSInteger total = (NSInteger)targets.count;
        [self reportPhase:@"统计一级目录" done:0 total:total];

        NSMutableArray<DeskDiskDuResult *> *slots = [NSMutableArray array];
        for (NSUInteger i = 0; i < targets.count; i++) [slots addObject:[[DeskDiskDuResult alloc] init]];
        __block NSInteger done = 0;
        dispatch_queue_t counterQ = dispatch_queue_create("com.hujie.deskboard.disk.counter", DISPATCH_QUEUE_SERIAL);
        dispatch_group_t group = dispatch_group_create();
        dispatch_semaphore_t sem = dispatch_semaphore_create(MAX(1, self.maxConcurrent));
        for (NSUInteger i = 0; i < targets.count; i++) {
            NSString *path = targets[i];
            DeskDiskDuResult *slot = slots[i];
            dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
                NSString *outStr = nil, *errStr = nil;
                if (!self->_cancelled) {
                    [self runDu:@[@"-x", @"-s", @"-k", path] stdout:&outStr stderr:&errStr];
                }
                dispatch_semaphore_signal(sem);
                slot.rows = [DeskDiskParseDuOutput(outStr ?: @"") mutableCopy];
                slot.restricted = DeskDiskCountRestricted(errStr ?: @"");
                __block NSInteger d = 0;
                dispatch_sync(counterQ, ^{ d = ++done; });
                [self reportPhase:@"统计一级目录" done:d total:total];
            });
        }
        dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
        for (NSUInteger i = 0; i < targets.count; i++) {
            if (self->_cancelled) break;
            DeskDiskDuResult *slot = slots[i];
            self->_restricted += slot.restricted;
            for (NSDictionary *row in slot.rows) {
                NSString *p = row[@"path"];
                double bytes = [row[@"kb"] doubleValue] * 1024.0;
                [self addItemAtPath:p volume:targetVolume[targets[i]] size:bytes depth:0];
            }
        }

        // 第二轮：只对占大头的一级目录再往下钻一层，找出真正长肉的地方。
        // du -d 1 会把整棵子树再走一遍，所以只钻前几个大的（kDrillMaxDirs），
        // 不然扫描时间直接翻倍。
        if (!self->_cancelled && self->_volumes.count) {
            double threshold = 0;
            for (DeskDiskVolume *v in self->_volumes) threshold += v.usedBytes * self.drillRatio;
            NSMutableArray *big = [NSMutableArray array];
            for (DeskDiskItem *it in self->_items) {
                if (it.depth == 0 && it.sizeBytes >= threshold && it.sizeBytes > 0) [big addObject:it];
            }
            [big sortUsingComparator:^NSComparisonResult(DeskDiskItem *a, DeskDiskItem *b) {
                if (a.sizeBytes > b.sizeBytes) return NSOrderedAscending;
                if (a.sizeBytes < b.sizeBytes) return NSOrderedDescending;
                return NSOrderedSame;
            }];
            if ((NSInteger)big.count > kDrillMaxDirs) [big removeObjectsInRange:NSMakeRange(kDrillMaxDirs, big.count - kDrillMaxDirs)];
            NSInteger dtotal = (NSInteger)big.count;
            NSMutableArray<DeskDiskDuResult *> *dslots = [NSMutableArray array];
            for (NSUInteger i = 0; i < big.count; i++) [dslots addObject:[[DeskDiskDuResult alloc] init]];
            __block NSInteger ddone = 0;
            dispatch_group_t dgroup = dispatch_group_create();
            dispatch_semaphore_t dsem = dispatch_semaphore_create(MAX(1, self.maxConcurrent));
            for (NSUInteger i = 0; i < big.count; i++) {
                DeskDiskItem *parent = big[i];
                DeskDiskDuResult *slot = dslots[i];
                dispatch_group_async(dgroup, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    dispatch_semaphore_wait(dsem, DISPATCH_TIME_FOREVER);
                    NSString *outStr = nil, *errStr = nil;
                    if (!self->_cancelled) {
                        [self runDu:@[@"-x", @"-d", @"1", @"-k", parent.path] stdout:&outStr stderr:&errStr];
                    }
                    dispatch_semaphore_signal(dsem);
                    slot.rows = [DeskDiskParseDuOutput(outStr ?: @"") mutableCopy];
                    slot.restricted = DeskDiskCountRestricted(errStr ?: @"");
                    __block NSInteger d = 0;
                    dispatch_sync(counterQ, ^{ d = ++ddone; });
                    [self reportPhase:@"下钻大目录" done:d total:dtotal];
                });
            }
            dispatch_group_wait(dgroup, DISPATCH_TIME_FOREVER);
            for (NSUInteger i = 0; i < big.count; i++) {
                if (self->_cancelled) break;
                DeskDiskItem *parent = big[i];
                DeskDiskDuResult *slot = dslots[i];
                self->_restricted += slot.restricted;
                for (NSDictionary *row in slot.rows) {
                    NSString *p = row[@"path"];
                    if ([p isEqualToString:parent.path]) continue;   // 跳过总计行
                    double bytes = [row[@"kb"] doubleValue] * 1024.0;
                    [self addItemAtPath:p volume:parent.volumePath size:bytes depth:1];
                }
            }
        }
        [self finishWithSnapshot:[self buildSnapshot]];
    });
}

- (NSArray<DeskDiskVolume *> *)volumesForPaths:(NSArray<NSString *> *)paths {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *p in paths) {
        DeskDiskVolume *v = [[DeskDiskVolume alloc] init];
        v.path = p;
        v.name = p.lastPathComponent;
        v.primary = [p isEqualToString:@"/System/Volumes/Data"];
        NSURL *u = [NSURL fileURLWithPath:p];
        v.totalBytes = [self doubleVolumeValue:u key:NSURLVolumeTotalCapacityKey];
        v.freeBytes = [self doubleVolumeValue:u key:NSURLVolumeAvailableCapacityKey];
        v.usedBytes = MAX(0.0, v.totalBytes - v.freeBytes);
        [out addObject:v];
    }
    return out;
}

- (void)addItemAtPath:(NSString *)path volume:(NSString *)vol size:(double)bytes depth:(NSInteger)depth {
    DeskDiskItem *it = [[DeskDiskItem alloc] init];
    it.path = DeskDiskTildePath(path);
    it.name = path.lastPathComponent;
    it.sizeBytes = bytes;
    it.volumePath = vol ?: @"";
    it.depth = depth;
    NSString *full = [path hasPrefix:@"/"] ? path : [@"/" stringByAppendingPathComponent:path];
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:full error:NULL];
    it.isDir = [attrs[NSFileType] isEqualToString:NSFileTypeDirectory];
    it.mtime = [attrs[NSFileModificationDate] timeIntervalSinceReferenceDate];
    [_items addObject:it];
    if (self.onItem) self.onItem(it);
}

- (void)reportPhase:(NSString *)phase done:(NSInteger)done total:(NSInteger)total {
    if (!self.onProgress) return;
    self.onProgress(phase, done, total);
}

- (DeskDiskSnapshot *)buildSnapshot {
    DeskDiskSnapshot *snap = [[DeskDiskSnapshot alloc] init];
    snap.scannedAt = [NSDate timeIntervalSinceReferenceDate];
    snap.volumes = [_volumes copy];
    snap.items = [_items copy];
    snap.restrictedCount = _restricted;
    snap.elapsedSeconds = MAX(0.0, snap.scannedAt - _startedAt);
    snap.complete = !_cancelled;
    return snap;
}

- (void)finishWithSnapshot:(DeskDiskSnapshot *)snap {
    _running = NO;
    // 回调在自己的队列上触发：主线程被占住时（CLI 探针）也照样能收到。
    if (self.onFinish) self.onFinish(snap);
}

- (void)cancel {
    _cancelled = YES;
    [_taskLock lock];
    for (NSTask *t in [_tasks copy]) {
        if (t.isRunning) [t terminate];
    }
    [_tasks removeAllObjects];
    [_taskLock unlock];
}

@end
