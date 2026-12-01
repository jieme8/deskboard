#import "net_usage.h"
#import <QuartzCore/QuartzCore.h>
#include <math.h>

static const NSTimeInterval kBucketSeconds = 300.0;
static const NSTimeInterval kRetentionWindow = 31.0 * 86400.0;
static const NSTimeInterval kMaxCreditGap = 300.0;

@interface DeskNetUsage () {
    NSString *_path;
    NSMutableDictionary<NSNumber *, NSMutableDictionary *> *_buckets;
    NSTimeInterval _lastAt;
    unsigned long long _lastRecv;
    unsigned long long _lastSend;
    BOOL _hasBaseline;
    BOOL _needsBaseline;
    BOOL _dirty;
    NSTimeInterval _lastFlush;
}
@end

@implementation DeskNetUsage

- (instancetype)initWithPath:(NSString *)path {
    if ((self = [super init])) {
        _path = [path copy];
        _buckets = [NSMutableDictionary dictionary];
        _needsBaseline = YES;
    }
    return self;
}

- (BOOL)load {
    NSData *data = [NSData dataWithContentsOfFile:_path];
    if (!data) return YES;
    NSDictionary *root = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    if (![root isKindOfClass:NSDictionary.class] ||
        ![root[@"v"] isKindOfClass:NSNumber.class] || [root[@"v"] integerValue] != 2) {
        _dirty = YES;
        return YES;
    }
    NSDictionary *last = root[@"last"];
    if ([last isKindOfClass:NSDictionary.class] &&
        [last[@"at"] isKindOfClass:NSNumber.class] &&
        [last[@"r"] isKindOfClass:NSNumber.class] &&
        [last[@"s"] isKindOfClass:NSNumber.class]) {
        _lastAt = [last[@"at"] doubleValue];
        _lastRecv = [last[@"r"] unsignedLongLongValue];
        _lastSend = [last[@"s"] unsignedLongLongValue];
        _hasBaseline = YES;
    }
    NSDictionary *buckets = root[@"b"];
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    long long floorBucket = (long long)floor((now - kRetentionWindow - kBucketSeconds * 2) / kBucketSeconds);
    if ([buckets isKindOfClass:NSDictionary.class]) {
        for (NSString *key in buckets) {
            long long no = key.longLongValue;
            if (no < floorBucket) continue;
            NSDictionary *value = buckets[key];
            if (![value isKindOfClass:NSDictionary.class]) continue;
            NSArray *rawSegments = value[@"e"];
            if (![rawSegments isKindOfClass:NSArray.class]) continue;
            NSMutableArray *segments = [NSMutableArray array];
            for (NSArray *raw in rawSegments) {
                if (![raw isKindOfClass:NSArray.class] || raw.count < 3 ||
                    ![raw[0] isKindOfClass:NSNumber.class] ||
                    ![raw[1] isKindOfClass:NSNumber.class] ||
                    ![raw[2] isKindOfClass:NSNumber.class]) continue;
                double start = [raw[0] doubleValue], end = [raw[1] doubleValue], bytes = [raw[2] doubleValue];
                if (!isfinite(start) || !isfinite(end) || !isfinite(bytes) || end <= start || bytes < 0) continue;
                [segments addObject:[@[@(start), @(end), @(bytes)] mutableCopy]];
            }
            if (segments.count) _buckets[@(no)] = [@{ @"e": segments } mutableCopy];
        }
    }
    return YES;
}

- (BOOL)flushIfNeeded {
    if (!_dirty) return YES;
    if (CACurrentMediaTime() - _lastFlush < kBucketSeconds) return NO;
    return [self flush];
}

- (BOOL)flush {
    if (!_dirty) return YES;
    NSMutableDictionary *out = [NSMutableDictionary dictionaryWithCapacity:_buckets.count];
    for (NSNumber *key in _buckets) out[key.stringValue] = _buckets[key];
    NSMutableDictionary *root = [NSMutableDictionary dictionaryWithDictionary:@{ @"v": @2, @"b": out }];
    if (_hasBaseline) root[@"last"] = @{ @"at": @(_lastAt), @"r": @(_lastRecv), @"s": @(_lastSend) };
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:root
                                                             format:NSPropertyListBinaryFormat_v1_0
                                                            options:0 error:NULL];
    if (!data) return NO;
    NSString *dir = [_path stringByDeletingLastPathComponent];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES attributes:nil error:NULL]) return NO;
    if (![data writeToFile:_path atomically:YES]) return NO;
    _lastFlush = CACurrentMediaTime();
    _dirty = NO;
    return YES;
}

- (void)noteSampleAt:(NSTimeInterval)now
                recv:(unsigned long long)recv
                send:(unsigned long long)send
           continuous:(BOOL)continuous {
    if (!_hasBaseline || _needsBaseline) {
        _lastAt = now;
        _lastRecv = recv;
        _lastSend = send;
        _hasBaseline = YES;
        _needsBaseline = NO;
        _dirty = YES;
        return;
    }
    NSTimeInterval dt = now - _lastAt;
    if (dt <= 0) [self dropSegmentsAfter:now];
    BOOL valid = continuous && dt > 0 && dt <= kMaxCreditGap && recv >= _lastRecv && send >= _lastSend;
    if (valid) {
        double bytes = (double)(recv - _lastRecv) + (double)(send - _lastSend);
        [self addBytes:bytes from:_lastAt to:now];
        _dirty = YES;
    }
    _lastAt = now;
    _lastRecv = recv;
    _lastSend = send;
    if (!valid) _dirty = YES;
    [self pruneAt:now];
}

- (void)dropSegmentsAfter:(NSTimeInterval)now {
    for (NSNumber *key in [_buckets allKeys]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (NSArray *segment in _buckets[key][@"e"]) {
            double start = [segment[0] doubleValue];
            double end = [segment[1] doubleValue];
            double bytes = [segment[2] doubleValue];
            if (start >= now) continue;
            if (end > now) {
                bytes *= (now - start) / (end - start);
                end = now;
            }
            if (end > start) [kept addObject:[@[@(start), @(end), @(bytes)] mutableCopy]];
        }
        if (kept.count) _buckets[key][@"e"] = kept;
        else [_buckets removeObjectForKey:key];
    }
    _dirty = YES;
}

- (void)addBytes:(double)bytes from:(NSTimeInterval)start to:(NSTimeInterval)end {
    NSTimeInterval cursor = start;
    while (cursor < end) {
        long long no = (long long)floor(cursor / kBucketSeconds);
        NSTimeInterval bucketStart = (NSTimeInterval)no * kBucketSeconds;
        NSTimeInterval bucketEnd = bucketStart + kBucketSeconds;
        NSTimeInterval segmentStart = cursor;
        NSTimeInterval segmentEnd = MIN(end, bucketEnd);
        double seconds = segmentEnd - segmentStart;
        double segmentBytes = bytes * seconds / (end - start);
        NSMutableDictionary *bucket = _buckets[@(no)];
        if (!bucket) bucket = [@{ @"e": [NSMutableArray array] } mutableCopy];
        NSMutableArray *segments = [bucket[@"e"] mutableCopy];
        NSMutableArray *last = [segments.lastObject mutableCopy];
        if (last && fabs([last[1] doubleValue] - segmentStart) < 1e-6) {
            last[1] = @(segmentEnd);
            last[2] = @([last[2] doubleValue] + segmentBytes);
            [segments replaceObjectAtIndex:segments.count - 1 withObject:last];
        } else {
            [segments addObject:[@[@(segmentStart), @(segmentEnd), @(segmentBytes)] mutableCopy]];
        }
        bucket[@"e"] = segments;
        _buckets[@(no)] = bucket;
        cursor = segmentEnd;
    }
}

- (void)pruneAt:(NSTimeInterval)now {
    long long floorBucket = (long long)floor((now - kRetentionWindow - kBucketSeconds * 2) / kBucketSeconds);
    NSMutableArray *stale = [NSMutableArray array];
    for (NSNumber *key in _buckets) if (key.longLongValue < floorBucket) [stale addObject:key];
    [_buckets removeObjectsForKeys:stale];
}

- (void)sumFrom:(NSTimeInterval)start
           to:(NSTimeInterval)end
         bytes:(double *)bytesOut
       covered:(double *)coveredOut {
    double bytes = 0, covered = 0;
    long long first = (long long)floor(start / kBucketSeconds);
    long long last = (long long)floor(end / kBucketSeconds);
    for (long long no = first; no <= last; no++) {
        NSDictionary *bucket = _buckets[@(no)];
        for (NSArray *segment in bucket[@"e"]) {
            NSTimeInterval segmentStart = [segment[0] doubleValue];
            NSTimeInterval segmentEnd = [segment[1] doubleValue];
            double overlap = MIN(segmentEnd, end) - MAX(segmentStart, start);
            if (overlap <= 0) continue;
            bytes += [segment[2] doubleValue] * overlap / (segmentEnd - segmentStart);
            covered += overlap;
        }
    }
    if (bytesOut) *bytesOut = bytes;
    if (coveredOut) *coveredOut = MIN(MAX(0.0, end - start), covered);
}

- (DeskNetUsageSnapshot)snapshotAt:(NSTimeInterval)now {
    DeskNetUsageSnapshot snapshot = {0};
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDate *today = [calendar startOfDayForDate:[NSDate dateWithTimeIntervalSince1970:now]];
    NSDate *seven = [calendar dateByAddingUnit:NSCalendarUnitDay value:-6 toDate:today options:0];
    NSDate *thirty = [calendar dateByAddingUnit:NSCalendarUnitDay value:-29 toDate:today options:0];
    NSTimeInterval todayStart = today.timeIntervalSince1970;
    NSTimeInterval sevenStart = [calendar startOfDayForDate:seven].timeIntervalSince1970;
    NSTimeInterval thirtyStart = [calendar startOfDayForDate:thirty].timeIntervalSince1970;
    [self sumFrom:todayStart to:now bytes:&snapshot.today covered:&snapshot.coveredToday];
    [self sumFrom:sevenStart to:now bytes:&snapshot.total7d covered:&snapshot.covered7d];
    [self sumFrom:thirtyStart to:now bytes:&snapshot.total30d covered:&snapshot.covered30d];
    return snapshot;
}

@end
