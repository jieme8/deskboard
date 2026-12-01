#import "longcat_credits.h"
#import <math.h>
#import <Security/Security.h>

static NSString *const kLongCatUsageURL =
    @"https://longcat.chat/platform/usage?tab=token";
static NSString *const kLongCatSummaryURL =
    @"https://longcat.chat/api/pay/quota/metering/token-packs/summary";
static const NSTimeInterval kLongCatRefreshInterval = 15 * 60;

static id LCObject(id value, Class cls) {
    return [value isKindOfClass:cls] ? value : nil;
}

static NSInteger LCInteger(id value, NSInteger fallback) {
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value integerValue];
    if ([value isKindOfClass:[NSString class]]) return [(NSString *)value integerValue];
    return fallback;
}

static double LCNumber(id value, double fallback) {
    if ([value isKindOfClass:[NSNumber class]]) {
        double n = [(NSNumber *)value doubleValue];
        return isnan(n) ? fallback : n;
    }
    if ([value isKindOfClass:[NSString class]]) {
        double n = [(NSString *)value doubleValue];
        return isnan(n) ? fallback : n;
    }
    return fallback;
}

static BOOL LCBool(id value, BOOL fallback) {
    if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value boolValue];
    if ([value isKindOfClass:[NSString class]]) {
        NSString *s = [(NSString *)value lowercaseString];
        if ([s isEqualToString:@"yes"] || [s isEqualToString:@"true"] || [s isEqualToString:@"1"]) return YES;
        if ([s isEqualToString:@"no"] || [s isEqualToString:@"false"] || [s isEqualToString:@"0"]) return NO;
    }
    return fallback;
}

static NSString *LCString(id value) {
    return [value isKindOfClass:[NSString class]] ? value : @"";
}

static NSError *LCError(DeskCreditsErrorCode code, NSString *format, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *LCError(DeskCreditsErrorCode code, NSString *format, ...) {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    return [NSError errorWithDomain:DeskCreditsErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static NSTimeInterval LCDate(id value) {
    NSString *text = LCString(value);
    if (!text.length) return 0;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSDate *date = [formatter dateFromString:text];
    return date ? date.timeIntervalSince1970 : 0;
}

static BOOL LCLotUsable(NSDictionary *lot, NSTimeInterval now) {
    if (![lot isKindOfClass:[NSDictionary class]]) return NO;
    if (![LCString(lot[@"status"]) isEqualToString:@"ACTIVE"]) return NO;
    double remaining = LCNumber(lot[@"remainingToken"], -1);
    if (!isfinite(remaining) || remaining < 0) return NO;
    NSString *effectiveText = LCString(lot[@"effectiveTime"]);
    if (!effectiveText.length) return NO;
    NSTimeInterval effective = LCDate(effectiveText);
    if (effective == 0 || effective > now) return NO;
    NSString *expiryText = LCString(lot[@"expireTime"]);
    if (!expiryText.length) return NO;
    NSTimeInterval expiry = LCDate(expiryText);
    return expiry > now;
}

@implementation DeskLongCatSnapshot

- (instancetype)init {
    if ((self = [super init])) {
        _phase = DeskLongCatPhaseUnknown;
        _balance = -1;
        _currentBalance = -1;
        _queuedBalance = -1;
        _expiring3dDetail = @"";
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    DeskLongCatSnapshot *copy = [[DeskLongCatSnapshot allocWithZone:zone] init];
    copy.phase = _phase;
    copy.hasSession = _hasSession;
    copy.authorizing = _authorizing;
    copy.refreshing = _refreshing;
    copy.balance = _balance;
    copy.currentBalance = _currentBalance;
    copy.queuedBalance = _queuedBalance;
    copy.packCount = _packCount;
    copy.nearestExpiryAt = _nearestExpiryAt;
    copy.expiring3dAmount = _expiring3dAmount;
    copy.expiring3dNearestAt = _expiring3dNearestAt;
    copy.expiring3dDetail = _expiring3dDetail;
    copy.lastSyncAt = _lastSyncAt;
    copy.stale = _stale;
    copy.lastError = [_lastError copy];
    return copy;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
    dictionary[@"phase"] = @(_phase);
    dictionary[@"hasSession"] = @(_hasSession);
    dictionary[@"authorizing"] = @(_authorizing);
    dictionary[@"refreshing"] = @(_refreshing);
    dictionary[@"balance"] = @(_balance);
    dictionary[@"currentBalance"] = @(_currentBalance);
    dictionary[@"queuedBalance"] = @(_queuedBalance);
    dictionary[@"packCount"] = @(_packCount);
    dictionary[@"nearestExpiryAt"] = @(_nearestExpiryAt);
    dictionary[@"expiring3dAmount"] = @(_expiring3dAmount);
    dictionary[@"expiring3dNearestAt"] = @(_expiring3dNearestAt);
    dictionary[@"expiring3dDetail"] = _expiring3dDetail ?: @"";
    dictionary[@"lastSyncAt"] = @(_lastSyncAt);
    dictionary[@"stale"] = @(_stale);
    if (_lastError.length) dictionary[@"lastError"] = _lastError;
    return dictionary;
}

+ (instancetype)snapshotWithDictionary:(NSDictionary *)dictionary {
    DeskLongCatSnapshot *snapshot = [DeskLongCatSnapshot new];
    if (![dictionary isKindOfClass:[NSDictionary class]]) return snapshot;
    snapshot.phase = (DeskLongCatPhase)LCInteger(dictionary[@"phase"], DeskLongCatPhaseUnknown);
    snapshot.hasSession = LCBool(dictionary[@"hasSession"], NO);
    snapshot.authorizing = LCBool(dictionary[@"authorizing"], NO);
    snapshot.refreshing = LCBool(dictionary[@"refreshing"], NO);
    snapshot.balance = LCNumber(dictionary[@"balance"], -1);
    snapshot.currentBalance = LCNumber(dictionary[@"currentBalance"], -1);
    snapshot.queuedBalance = LCNumber(dictionary[@"queuedBalance"], -1);
    snapshot.packCount = LCInteger(dictionary[@"packCount"], 0);
    snapshot.nearestExpiryAt = LCNumber(dictionary[@"nearestExpiryAt"], 0);
    snapshot.expiring3dAmount = LCNumber(dictionary[@"expiring3dAmount"], 0);
    snapshot.expiring3dNearestAt = LCNumber(dictionary[@"expiring3dNearestAt"], 0);
    snapshot.expiring3dDetail = LCString(dictionary[@"expiring3dDetail"]);
    snapshot.lastSyncAt = LCNumber(dictionary[@"lastSyncAt"], 0);
    snapshot.stale = LCBool(dictionary[@"stale"], NO);
    snapshot.lastError = LCString(dictionary[@"lastError"]);
    return snapshot;
}

@end

static NSString *LCExpiryText(NSTimeInterval t) {
    if (t <= 0) return @"—";
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    f.dateFormat = @"MM-dd HH:mm";
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
}

BOOL DeskLongCatApplySummary(DeskLongCatSnapshot *snapshot, NSDictionary *json,
                             NSTimeInterval now, NSError **error) {
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = LCError(DeskCreditsErrorJSON, @"LongCat 用量响应不是 JSON 对象");
        return NO;
    }
    NSInteger code = LCInteger(json[@"code"], -1);
    if (code == 401) {
        if (error) *error = LCError(DeskCreditsErrorAuth, @"LongCat 登录已过期，请重新登录");
        return NO;
    }
    if (code != 0) {
        if (error) *error = LCError(DeskCreditsErrorAPI, @"LongCat 用量读取失败：%@",
                                    LCString(json[@"msg"]).length ? json[@"msg"] : @"未知错误");
        return NO;
    }
    NSDictionary *data = LCObject(json[@"data"], [NSDictionary class]);
    if (!data) {
        if (error) *error = LCError(DeskCreditsErrorJSON, @"LongCat 用量响应缺少 data");
        return NO;
    }

    NSDictionary *current = LCObject(data[@"currentLot"], [NSDictionary class]);
    NSArray *others = LCObject(data[@"otherLots"], [NSArray class]);
    double total = 0, currentBalance = 0, queued = 0, expiring = 0;
    NSInteger packs = 0;
    NSTimeInterval nearestExpiry = 0, nearestExpiring = 0;
    NSMutableArray<NSString *> *expiringDetails = [NSMutableArray array];

    if (LCLotUsable(current, now)) {
        double remaining = LCNumber(current[@"remainingToken"], 0);
        total += remaining;
        currentBalance = remaining;
        packs++;
        NSTimeInterval expiry = LCDate(current[@"expireTime"]);
        if (expiry > now && (nearestExpiry == 0 || expiry < nearestExpiry)) nearestExpiry = expiry;
        if (DeskCreditsInExpiringWindow(expiry, now)) {
            expiring += remaining;
            if (nearestExpiring == 0 || expiry < nearestExpiring) nearestExpiring = expiry;
            [expiringDetails addObject:[NSString stringWithFormat:@"当前包 %@ · %@ 抵扣截止",
                                        DeskLongCatFormatTokens(remaining), LCExpiryText(expiry)]];
        }
    }
    for (id item in others) {
        if (!LCLotUsable(item, now)) continue;
        NSDictionary *lot = item;
        double remaining = LCNumber(lot[@"remainingToken"], 0);
        total += remaining;
        queued += remaining;
        packs++;
        NSTimeInterval expiry = LCDate(lot[@"expireTime"]);
        if (expiry > now && (nearestExpiry == 0 || expiry < nearestExpiry)) nearestExpiry = expiry;
        if (DeskCreditsInExpiringWindow(expiry, now)) {
            expiring += remaining;
            if (nearestExpiring == 0 || expiry < nearestExpiring) nearestExpiring = expiry;
            [expiringDetails addObject:[NSString stringWithFormat:@"待用包 %@ · %@ 抵扣截止",
                                        DeskLongCatFormatTokens(remaining), LCExpiryText(expiry)]];
        }
    }

    snapshot.phase = DeskLongCatPhaseReady;
    snapshot.hasSession = YES;
    snapshot.authorizing = NO;
    snapshot.refreshing = NO;
    snapshot.balance = total;
    snapshot.currentBalance = currentBalance;
    snapshot.queuedBalance = queued;
    snapshot.packCount = packs;
    snapshot.nearestExpiryAt = nearestExpiry;
    snapshot.expiring3dAmount = expiring;
    snapshot.expiring3dNearestAt = nearestExpiring;
    snapshot.expiring3dDetail = [expiringDetails componentsJoinedByString:@" · "];
    snapshot.lastSyncAt = now;
    snapshot.stale = NO;
    snapshot.lastError = nil;
    return YES;
}

NSString *DeskLongCatFormatTokens(double value) {
    if (!isfinite(value) || value < 0) return @"—";
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.numberStyle = NSNumberFormatterDecimalStyle;
    formatter.usesGroupingSeparator = YES;
    formatter.groupingSeparator = @",";
    formatter.maximumFractionDigits = 2;
    formatter.minimumFractionDigits = 0;
    if (value >= 100000000.0) {
        return [[formatter stringFromNumber:@(value / 100000000.0)] stringByAppendingString:@"亿"];
    }
    if (value >= 10000.0) {
        return [[formatter stringFromNumber:@(value / 10000.0)] stringByAppendingString:@"万"];
    }
    formatter.maximumFractionDigits = 0;
    return [formatter stringFromNumber:@(value)] ?: @"—";
}

BOOL DeskLongCatShouldRefresh(DeskLongCatSnapshot *snapshot, NSTimeInterval now) {
    if (!snapshot.hasSession || snapshot.refreshing || snapshot.authorizing ||
        snapshot.phase == DeskLongCatPhaseNeedsAuth) return NO;
    return snapshot.lastSyncAt <= 0 || now - snapshot.lastSyncAt >= kLongCatRefreshInterval;
}

BOOL DeskLongCatCookieAllowed(NSHTTPCookie *cookie) {
    NSString *domain = cookie.domain.lowercaseString;
    while ([domain hasPrefix:@"."]) domain = [domain substringFromIndex:1];
    for (NSString *allowed in @[@"longcat.chat", @"meituan.com", @"dianping.com"]) {
        if ([domain isEqualToString:allowed] || [domain hasSuffix:[@"." stringByAppendingString:allowed]]) {
            return YES;
        }
    }
    return NO;
}

static BOOL LCCookieForAPI(NSHTTPCookie *cookie) {
    NSString *domain = cookie.domain.lowercaseString;
    while ([domain hasPrefix:@"."]) domain = [domain substringFromIndex:1];
    return [domain isEqualToString:@"longcat.chat"] || [domain hasSuffix:@".longcat.chat"];
}

NSData *DeskLongCatArchiveCookies(NSArray<NSHTTPCookie *> *cookies) {
    NSMutableArray *items = [NSMutableArray array];
    for (NSHTTPCookie *cookie in cookies) {
        if (!LCCookieForAPI(cookie)) continue;
        NSMutableDictionary *properties = [NSMutableDictionary dictionary];
        properties[NSHTTPCookieDomain] = cookie.domain;
        properties[NSHTTPCookieName] = cookie.name;
        properties[NSHTTPCookieValue] = cookie.value ?: @"";
        properties[NSHTTPCookiePath] = cookie.path ?: @"/";
        properties[NSHTTPCookieSecure] = @(cookie.isSecure);
        if (cookie.expiresDate) properties[@"expiresAt"] = @(cookie.expiresDate.timeIntervalSince1970);
        [items addObject:properties];
    }
    return [NSJSONSerialization dataWithJSONObject:items options:0 error:NULL] ?: [NSData data];
}

NSArray<NSHTTPCookie *> *DeskLongCatRestoreCookies(NSData *data) {
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![json isKindOfClass:[NSArray class]]) return @[];
    NSMutableArray *cookies = [NSMutableArray array];
    for (id item in json) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSMutableDictionary *properties = [item mutableCopy];
        id expiresAt = properties[@"expiresAt"];
        if ([expiresAt isKindOfClass:[NSNumber class]]) {
            properties[NSHTTPCookieExpires] = [NSDate dateWithTimeIntervalSince1970:[expiresAt doubleValue]];
            [properties removeObjectForKey:@"expiresAt"];
        }
        NSHTTPCookie *cookie = [NSHTTPCookie cookieWithProperties:properties];
        if (cookie && LCCookieForAPI(cookie)) [cookies addObject:cookie];
    }
    return cookies;
}

NSURLRequest *DeskLongCatSummaryRequest(NSArray<NSHTTPCookie *> *cookies) {
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:kLongCatSummaryURL]];
    request.HTTPMethod = @"POST";
    request.timeoutInterval = 20;
    request.HTTPBody = [@"{}" dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];
    [request setValue:kLongCatUsageURL forHTTPHeaderField:@"Referer"];
    NSMutableArray *pairs = [NSMutableArray array];
    for (NSHTTPCookie *cookie in cookies) {
        if (!LCCookieForAPI(cookie) || !cookie.name.length) continue;
        [pairs addObject:[NSString stringWithFormat:@"%@=%@", cookie.name, cookie.value ?: @""]];
    }
    if (pairs.count) [request setValue:[pairs componentsJoinedByString:@"; "] forHTTPHeaderField:@"Cookie"];
    return request;
}

static NSDictionary *LCKeychainQuery(NSString *service) {
    return @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service,
        (__bridge id)kSecAttrAccount: @"longcat-session"
    };
}

static OSStatus LCSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service) {
    NSData *data = DeskLongCatArchiveCookies(cookies);
    NSMutableDictionary *query = [LCKeychainQuery(service) mutableCopy];
    [query setObject:data forKey:(__bridge id)kSecValueData];
    [query setObject:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
              forKey:(__bridge id)kSecAttrAccessible];
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
    if (status == errSecDuplicateItem) {
        NSDictionary *attributes = @{
            (__bridge id)kSecValueData: data,
            (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        };
        status = SecItemUpdate((__bridge CFDictionaryRef)LCKeychainQuery(service),
                               (__bridge CFDictionaryRef)attributes);
    }
    return status;
}

static NSArray<NSHTTPCookie *> *LCLoadCookies(NSString *service) {
    NSMutableDictionary *query = [LCKeychainQuery(service) mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef item = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &item);
    if (status != errSecSuccess || !item) return @[];
    NSData *data = (__bridge_transfer NSData *)item;
    return DeskLongCatRestoreCookies(data);
}

static OSStatus LCDeleteCookies(NSString *service) {
    return SecItemDelete((__bridge CFDictionaryRef)LCKeychainQuery(service));
}

BOOL DeskLongCatSaveCookies(NSArray<NSHTTPCookie *> *cookies, NSString *service, NSError **error) {
    OSStatus status = LCSaveCookies(cookies, service);
    if (status != errSecSuccess && error) {
        *error = LCError(DeskCreditsErrorAuth, @"LongCat 登录凭据保存失败（%ld）", (long)status);
    }
    return status == errSecSuccess;
}

NSArray<NSHTTPCookie *> *DeskLongCatLoadCookies(NSString *service) {
    return LCLoadCookies(service);
}

BOOL DeskLongCatDeleteCookies(NSString *service, NSError **error) {
    OSStatus status = LCDeleteCookies(service);
    if (status != errSecSuccess && status != errSecItemNotFound && error) {
        *error = LCError(DeskCreditsErrorAuth, @"LongCat 登录凭据清理失败（%ld）", (long)status);
    }
    return status == errSecSuccess || status == errSecItemNotFound;
}

@implementation DeskLongCatCredits {
    dispatch_queue_t _queue;
    DeskLongCatSnapshot *_snapshot;
    NSString *_statePath;
    NSString *_keychainService;
    NSArray<NSHTTPCookie *> *_cookies;
    DeskLongCatRequestBlock _requestBlock;
    BOOL _authorizing;
    NSTimeInterval _authDeadline;
    NSTimeInterval _lastAttemptAt;
    void (^_authCompletion)(BOOL, NSError *);
    void (^_authURLHandler)(NSString *);
}

- (instancetype)init {
    NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                         NSUserDomainMask, YES).firstObject;
    return [self initWithDirectory:[base stringByAppendingPathComponent:@"DeskBoard/Credits"]
                  keychainService:@"com.hujie.deskboard.longcat.session"];
}

- (instancetype)initWithDirectory:(NSString *)directory keychainService:(NSString *)keychainService {
    return [self initWithDirectory:directory keychainService:keychainService requestBlock:nil];
}

- (instancetype)initWithDirectory:(NSString *)directory
                   keychainService:(NSString *)keychainService
                      requestBlock:(DeskLongCatRequestBlock)requestBlock {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hujie.deskboard.longcat", DISPATCH_QUEUE_SERIAL);
        _snapshot = [DeskLongCatSnapshot new];
        _directory = [directory copy];
        _statePath = [[directory stringByAppendingPathComponent:@"longcat.json"] copy];
        _keychainService = [keychainService copy];
        _requestBlock = [requestBlock copy];
        _cookies = @[];
    }
    return self;
}

- (DeskLongCatSnapshot *)snapshot {
    @synchronized (self) { return _snapshot; }
}

- (BOOL)hasSession {
    @synchronized (self) { return _cookies.count > 0; }
}

- (void)note:(NSString *)format, ... {
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    void (^handler)(NSString *) = _onLog;
    if (handler) handler(message);
}

- (void)persist:(DeskLongCatSnapshot *)snapshot {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:[_statePath stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700} error:NULL];
    [fm setAttributes:@{NSFilePosixPermissions: @0700}
         ofItemAtPath:[_statePath stringByDeletingLastPathComponent] error:NULL];
    NSDictionary *store = @{@"version": @1, @"snapshot": [snapshot dictionaryRepresentation]};
    NSData *data = [NSJSONSerialization dataWithJSONObject:store
                                                   options:NSJSONWritingPrettyPrinted error:NULL];
    if (!data) return;
    [data writeToFile:_statePath options:NSDataWritingAtomic error:NULL];
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:_statePath error:NULL];
}

- (void)publish:(DeskLongCatSnapshot *)snapshot {
    DeskLongCatSnapshot *copy = [snapshot copy];
    @synchronized (self) { _snapshot = copy; }
    if (_onChange) _onChange(copy);
    [self persist:copy];
}

- (BOOL)load {
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:_directory withIntermediateDirectories:YES
                   attributes:@{NSFilePosixPermissions: @0700} error:NULL];
    NSData *raw = [NSData dataWithContentsOfFile:_statePath];
    NSDictionary *store = raw ? [NSJSONSerialization JSONObjectWithData:raw options:0 error:NULL] : nil;
    NSDictionary *saved = LCObject(store[@"snapshot"], [NSDictionary class]);
    DeskLongCatSnapshot *snapshot = saved ? [DeskLongCatSnapshot snapshotWithDictionary:saved]
                                          : [DeskLongCatSnapshot new];
    NSArray *cookies = DeskLongCatLoadCookies(_keychainService);
    @synchronized (self) { _cookies = cookies; }
    snapshot.authorizing = NO;
    snapshot.refreshing = NO;
    if (cookies.count == 0) {
        snapshot = [DeskLongCatSnapshot new];
        snapshot.phase = DeskLongCatPhaseNeedsAuth;
        snapshot.hasSession = NO;
        snapshot.lastError = @"未登录 LongCat（菜单 › 签到中心 › LongCat › 登录（浏览器）…）";
    } else {
        snapshot.hasSession = YES;
        if (snapshot.phase == DeskLongCatPhaseUnknown) snapshot.lastError = nil;
    }
    [self publish:snapshot];
    [self note:cookies.count ? @"LongCat 会话已恢复，等待额度同步" : @"LongCat 未登录"];
    return cookies.count > 0;
}

- (NSDictionary *)requestSummaryWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                                      error:(NSError **)error {
    NSURLRequest *request = DeskLongCatSummaryRequest(cookies);
    if (_requestBlock) return _requestBlock(request, error);
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    __block NSData *data = nil;
    __block NSURLResponse *response = nil;
    __block NSError *networkError = nil;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:
                             [NSURLSessionConfiguration ephemeralSessionConfiguration]];
    NSURLSessionDataTask *task = [session dataTaskWithRequest:request
        completionHandler:^(NSData *body, NSURLResponse *result, NSError *requestError) {
            data = body;
            response = result;
            networkError = requestError;
            dispatch_semaphore_signal(semaphore);
        }];
    [task resume];
    long timedOut = dispatch_semaphore_wait(semaphore,
        dispatch_time(DISPATCH_TIME_NOW, (int64_t)(25 * NSEC_PER_SEC)));
    if (timedOut != 0) {
        [task cancel];
        if (error) *error = LCError(DeskCreditsErrorNetwork, @"LongCat 用量请求超时");
        return nil;
    }
    [session finishTasksAndInvalidate];
    NSInteger status = [response isKindOfClass:[NSHTTPURLResponse class]]
        ? [(NSHTTPURLResponse *)response statusCode] : 0;
    if (networkError) {
        if (error) *error = LCError(DeskCreditsErrorNetwork, @"LongCat 网络不可用：%@",
                                    networkError.localizedDescription ?: @"未知错误");
        return nil;
    }
    if (status == 401) {
        if (error) *error = LCError(DeskCreditsErrorAuth, @"LongCat 登录已过期，请重新登录");
        return nil;
    }
    if (status < 200 || status >= 300) {
        if (error) *error = LCError(DeskCreditsErrorHTTP, @"LongCat 用量接口返回 HTTP %ld", (long)status);
        return nil;
    }
    id json = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![json isKindOfClass:[NSDictionary class]]) {
        if (error) *error = LCError(DeskCreditsErrorJSON, @"LongCat 用量响应不是 JSON 对象");
        return nil;
    }
    if (LCInteger(json[@"code"], -1) == 401) {
        if (error) *error = LCError(DeskCreditsErrorAuth, @"LongCat 登录已过期，请重新登录");
        return nil;
    }
    return json;
}

- (BOOL)refreshSync {
    NSArray *cookies = nil;
    @synchronized (self) { cookies = [_cookies copy]; }
    if (cookies.count == 0) return NO;
    DeskLongCatSnapshot *snapshot = [self.snapshot copy];
    snapshot.refreshing = YES;
    snapshot.lastError = nil;
    [self publish:snapshot];
    _lastAttemptAt = [NSDate date].timeIntervalSince1970;

    NSError *error = nil;
    NSDictionary *json = [self requestSummaryWithCookies:cookies error:&error];
    if (!json) {
        if (error.code == DeskCreditsErrorAuth) {
            @synchronized (self) { _cookies = @[]; }
            DeskLongCatDeleteCookies(_keychainService, NULL);
            DeskLongCatSnapshot *needsAuth = [DeskLongCatSnapshot new];
            needsAuth.phase = DeskLongCatPhaseNeedsAuth;
            needsAuth.hasSession = NO;
            needsAuth.lastError = error.localizedDescription;
            [self publish:needsAuth];
        } else {
            snapshot = [self.snapshot copy];
            snapshot.refreshing = NO;
            snapshot.phase = DeskLongCatPhaseError;
            snapshot.stale = snapshot.balance >= 0;
            snapshot.lastError = error.localizedDescription;
            [self publish:snapshot];
        }
        [self note:@"LongCat 额度同步失败：%@", error.localizedDescription ?: @"未知错误"];
        return NO;
    }
    if (!DeskLongCatApplySummary(snapshot, json,
                                 [NSDate date].timeIntervalSince1970, &error)) {
        snapshot.refreshing = NO;
        snapshot.phase = error.code == DeskCreditsErrorAuth
            ? DeskLongCatPhaseNeedsAuth : DeskLongCatPhaseError;
        if (error.code == DeskCreditsErrorAuth) {
            @synchronized (self) { _cookies = @[]; }
            DeskLongCatDeleteCookies(_keychainService, NULL);
            snapshot.hasSession = NO;
            snapshot.balance = -1;
            snapshot.currentBalance = -1;
            snapshot.queuedBalance = -1;
        } else {
            snapshot.stale = snapshot.balance >= 0;
        }
        snapshot.lastError = error.localizedDescription;
        [self publish:snapshot];
        return NO;
    }
    [self publish:snapshot];
    [self note:@"LongCat 全部可用 %@ TOKEN · %ld 个资源包",
          DeskLongCatFormatTokens(snapshot.balance), (long)snapshot.packCount];
    return YES;
}

- (void)start {
    dispatch_async(_queue, ^{
        [self load];
        [self refreshSync];
    });
}

- (void)tick {
    dispatch_async(_queue, ^{
        DeskLongCatSnapshot *snapshot = [self.snapshot copy];
        NSTimeInterval now = [NSDate date].timeIntervalSince1970;
        if (snapshot.phase == DeskLongCatPhaseError) {
            if (now - _lastAttemptAt >= 300) [self refreshSync];
            return;
        }
        if (DeskLongCatShouldRefresh(snapshot, now)) [self refreshSync];
    });
}

- (void)refreshAsync {
    dispatch_async(_queue, ^{ [self refreshSync]; });
}

- (void)beginAuthorizationWithURLHandler:(void (^)(NSString *))urlHandler
                               completion:(void (^)(BOOL, NSError *))completion {
    dispatch_async(_queue, ^{
        if (self->_authorizing) {
            if (completion) completion(NO, LCError(DeskCreditsErrorAuth, @"LongCat 正在等待网页登录"));
            return;
        }
        self->_authorizing = YES;
        self->_authDeadline = [NSDate date].timeIntervalSince1970 + 600;
        self->_authURLHandler = [urlHandler copy];
        self->_authCompletion = [completion copy];
        DeskLongCatSnapshot *snapshot = [self.snapshot copy];
        snapshot.authorizing = YES;
        snapshot.lastError = nil;
        [self publish:snapshot];
        if (self->_authURLHandler) self->_authURLHandler(kLongCatUsageURL);
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(600 * NSEC_PER_SEC)), self->_queue, ^{
            __strong typeof(self) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf->_authorizing) return;
            [strongSelf finishAuthorization:NO
                                       error:LCError(DeskCreditsErrorAuth, @"LongCat 网页登录超时")];
        });
    });
}

- (void)completeAuthorizationWithCookies:(NSArray<NSHTTPCookie *> *)cookies
                              completion:(void (^)(BOOL, NSError *))completion {
    dispatch_async(_queue, ^{
        if (!self->_authorizing) {
            if (completion) completion(NO, LCError(DeskCreditsErrorAuth, @"LongCat 登录流程已结束"));
            return;
        }
        NSMutableArray *allowed = [NSMutableArray array];
        for (NSHTTPCookie *cookie in cookies) {
            if (LCCookieForAPI(cookie)) [allowed addObject:cookie];
        }
        if (allowed.count == 0) {
            if (completion) completion(NO, LCError(DeskCreditsErrorAuth, @"没有检测到 LongCat 登录凭据"));
            return;
        }
        NSError *error = nil;
        NSDictionary *json = [self requestSummaryWithCookies:allowed error:&error];
        if (!json) {
            if (completion) completion(NO, error);
            return;
        }
        DeskLongCatSnapshot *snapshot = [self.snapshot copy];
        if (!DeskLongCatApplySummary(snapshot, json,
                                     [NSDate date].timeIntervalSince1970, &error)) {
            if (completion) completion(NO, error);
            return;
        }
        BOOL saved = DeskLongCatSaveCookies(allowed, self->_keychainService, &error);
        if (!saved) {
            if (completion) completion(NO, error);
            return;
        }
        @synchronized (self) { self->_cookies = allowed; }
        [self publish:snapshot];
        [self finishAuthorization:YES error:nil];
        if (completion) completion(YES, nil);
    });
}

- (void)finishAuthorization:(BOOL)ok error:(NSError *)error {
    if (!_authorizing) return;
    _authorizing = NO;
    _authDeadline = 0;
    void (^completion)(BOOL, NSError *) = _authCompletion;
    _authCompletion = nil;
    _authURLHandler = nil;
    DeskLongCatSnapshot *snapshot = [self.snapshot copy];
    snapshot.authorizing = NO;
    if (ok) {
        snapshot.phase = DeskLongCatPhaseReady;
        snapshot.lastError = nil;
    } else if (!self.hasSession) {
        snapshot.phase = DeskLongCatPhaseNeedsAuth;
        snapshot.lastError = error.localizedDescription ?: @"LongCat 登录已取消";
    }
    [self publish:snapshot];
    if (completion) completion(ok, error);
}

- (void)cancelAuthorization {
    dispatch_async(_queue, ^{
        if (!self->_authorizing) return;
        [self finishAuthorization:NO error:LCError(DeskCreditsErrorAuth, @"已取消 LongCat 登录")];
    });
}

- (BOOL)clearCredentials:(NSError **)error {
    __block NSError *localError = nil;
    dispatch_sync(_queue, ^{
        @synchronized (self) { self->_cookies = @[]; }
        BOOL cleared = DeskLongCatDeleteCookies(self->_keychainService, &localError);
        (void)cleared;
        DeskLongCatSnapshot *snapshot = [DeskLongCatSnapshot new];
        snapshot.phase = DeskLongCatPhaseNeedsAuth;
        snapshot.hasSession = NO;
        snapshot.lastError = @"未登录 LongCat";
        [self publish:snapshot];
    });
    if (error) *error = localError;
    return localError == nil;
}

@end
