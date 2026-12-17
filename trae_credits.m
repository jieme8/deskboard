// Trae（国内版）签到：本机 storage.json 登录态 + 官方 checkin_credits 接口。
// 自动续期：IDE 没运行时，剩 <3 天（含已过期）就自己 ExchangeToken 并把新凭据写回
// storage.json；IDE 开着绝不碰（续期轮换 refreshToken，会踢掉正开着的 IDE）。
#import "trae_credits.h"
#import <CommonCrypto/CommonCrypto.h>
#import <Security/Security.h>
#import <AppKit/AppKit.h>
#import <sys/sysctl.h>

static NSError *TraeError(DeskCreditsErrorCode code, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static NSError *TraeError(DeskCreditsErrorCode code, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    return [NSError errorWithDomain:DeskCreditsErrorDomain code:code
                           userInfo:@{NSLocalizedDescriptionKey: msg}];
}

static BOOL TraeBool(id v, BOOL fallback) {
    return [v isKindOfClass:[NSNumber class]] ? [v boolValue] : fallback;
}

static double TraeNumber(id v, double fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v doubleValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v doubleValue];
    return fallback;
}

static NSString *TraeString(id v) {
    return [v isKindOfClass:[NSString class]] ? v : nil;
}

static NSInteger TraeInteger(id v, NSInteger fallback) {
    if ([v isKindOfClass:[NSNumber class]]) return [v integerValue];
    if ([v isKindOfClass:[NSString class]]) return [(NSString *)v integerValue];
    return fallback;
}

static NSTimeInterval TraeEpochFromISO(NSString *iso);

#pragma mark - storage.json 解密

// 两段常量异或后作为 SHA-512 的固定盐；信封格式：6 字节头 + 32 字节随机盐 + AES-128-CBC。
// 算法来自客户端本地解密链，已用真实 storage.json 解出可用的 Cloud-IDE-JWT 验证过。
static const unsigned char kTraeSaltA[64] = {
    82,9,106,213,48,54,165,56,191,64,163,158,129,243,215,251,124,227,57,130,
    155,47,255,135,52,142,67,68,196,222,233,203,84,123,148,50,166,194,35,61,
    238,76,149,11,66,250,195,78,8,46,161,102,40,217,36,178,118,91,162,73,109,
    139,209,37
};
static const unsigned char kTraeSaltB[64] = {
    31,221,168,51,136,7,199,49,177,18,16,89,39,128,236,95,96,81,127,169,25,
    181,74,13,45,229,122,159,147,201,156,239,160,224,59,77,174,42,245,176,200,
    235,187,60,131,83,153,97,23,43,4,126,186,119,214,38,225,105,20,99,85,33,
    12,125
};

// 信封：6 字节常量头 + 32 字节随机盐 + AES-128-CBC；明文 = SHA512(JSON) || JSON，PKCS7。
static const unsigned char kTraeEnvelopeHeader[6] = {0x74, 0x63, 0x05, 0x10, 0x00, 0x00};

static void TraeEnvelopeKDF(NSData *randomSalt, unsigned char kdf[CC_SHA512_DIGEST_LENGTH]) {
    unsigned char h[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512(randomSalt.bytes, (CC_LONG)randomSalt.length, h);
    unsigned char salt[64];
    for (int i = 0; i < 64; i++) salt[i] = kTraeSaltA[i] ^ kTraeSaltB[i];
    unsigned char seed[CC_SHA512_DIGEST_LENGTH + 64];
    memcpy(seed, h, CC_SHA512_DIGEST_LENGTH);
    memcpy(seed + CC_SHA512_DIGEST_LENGTH, salt, 64);
    CC_SHA512(seed, sizeof(seed), kdf);
}

NSData *DeskTraeDecryptStorageValue(NSString *base64, NSError **err) {
    if (base64.length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorMissing, @"storage.json 里没有 iCubeAuthInfo 密文");
        return nil;
    }
    NSData *buf = [[NSData alloc] initWithBase64EncodedString:base64
                                                     options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (buf.length < 38 + 16) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"登录态密文长度不对（%lu 字节）",
                                  (unsigned long)buf.length);
        return nil;
    }
    NSData *randomSalt = [buf subdataWithRange:NSMakeRange(6, 32)];
    NSData *cipher = [buf subdataWithRange:NSMakeRange(38, buf.length - 38)];

    unsigned char kdf[CC_SHA512_DIGEST_LENGTH];
    TraeEnvelopeKDF(randomSalt, kdf);

    size_t outLen = 0;
    NSMutableData *plain = [NSMutableData dataWithLength:cipher.length + kCCBlockSizeAES128];
    CCCryptorStatus st = CCCrypt(kCCDecrypt, kCCAlgorithmAES, 0,
                                 kdf, kCCKeySizeAES128, kdf + kCCKeySizeAES128,
                                 cipher.bytes, cipher.length,
                                 plain.mutableBytes, plain.length, &outLen);
    if (st != kCCSuccess || outLen < 65) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"登录态解密失败");
        return nil;
    }
    [plain setLength:outLen];
    NSData *body = [plain subdataWithRange:NSMakeRange(64, plain.length - 64)];

    // 新版写盘用 PKCS7，老版本可能用零填充
    const unsigned char *b = body.bytes;
    NSUInteger n = body.length;
    unsigned char pad = n ? b[n - 1] : 0;
    if (pad >= 1 && pad <= 16) {
        n -= pad;
    } else {
        while (n > 0 && b[n - 1] == 0) n--;
    }
    return [body subdataWithRange:NSMakeRange(0, n)];
}

// 加密（解密的逆过程）：body 是 JSON 明文，返回 base64 信封。写回 storage.json 用。
NSString *DeskTraeEncryptStorageValue(NSData *body, NSError **err) {
    if (!body) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"没有要加密的登录态明文");
        return nil;
    }
    unsigned char digest[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512(body.bytes, (CC_LONG)body.length, digest);
    NSMutableData *plain = [NSMutableData dataWithBytes:digest length:sizeof(digest)];
    [plain appendData:body];

    unsigned char saltBytes[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(saltBytes), saltBytes) != errSecSuccess) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"随机盐生成失败");
        return nil;
    }
    NSData *randomSalt = [NSData dataWithBytes:saltBytes length:sizeof(saltBytes)];
    unsigned char kdf[CC_SHA512_DIGEST_LENGTH];
    TraeEnvelopeKDF(randomSalt, kdf);

    NSMutableData *cipher = [NSMutableData dataWithLength:plain.length + kCCBlockSizeAES128];
    size_t outLen = 0;
    CCCryptorStatus st = CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding,
                                 kdf, kCCKeySizeAES128, kdf + kCCKeySizeAES128,
                                 plain.bytes, plain.length,
                                 cipher.mutableBytes, cipher.length, &outLen);
    if (st != kCCSuccess) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"登录态加密失败");
        return nil;
    }
    [cipher setLength:outLen];
    NSMutableData *envelope = [NSMutableData dataWithBytes:kTraeEnvelopeHeader length:sizeof(kTraeEnvelopeHeader)];
    [envelope appendData:randomSalt];
    [envelope appendData:cipher];
    return [envelope base64EncodedStringWithOptions:0];
}

NSString *DeskTraeDefaultStoragePath(void) {
    NSString *home = NSHomeDirectory();
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    NSString *lib = [home stringByAppendingPathComponent:@"Library/Application Support"];
    for (NSString *name in @[@"Trae CN", @"TRAE SOLO CN", @"TRAE SOLO", @"Trae"]) {
        [paths addObject:[[lib stringByAppendingPathComponent:name]
                          stringByAppendingPathComponent:@"User/globalStorage/storage.json"]];
    }
    for (NSString *name in @[@".trae-cn", @".trae", @"Trae CN"]) {
        [paths addObject:[[home stringByAppendingPathComponent:name]
                          stringByAppendingPathComponent:@"User/globalStorage/storage.json"]];
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *p in paths) if ([fm fileExistsAtPath:p]) return p;
    return nil;
}

static BOOL TraeLooksLikeDeviceId(NSString *s) {
    if (s.length < 12 || s.length > 20) return NO;
    NSCharacterSet *nonDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
    return [s rangeOfCharacterFromSet:nonDigits].location == NSNotFound;
}

static BOOL TraeDecodeJWTPayload(NSString *token, NSDictionary **out) {
    NSArray<NSString *> *parts = [token componentsSeparatedByString:@"."];
    if (parts.count < 2) return NO;
    NSString *p = [parts[1] stringByReplacingOccurrencesOfString:@"-" withString:@"+"];
    p = [p stringByReplacingOccurrencesOfString:@"_" withString:@"/"];
    while (p.length % 4) p = [p stringByAppendingString:@"="];
    NSData *d = [[NSData alloc] initWithBase64EncodedString:p options:0];
    if (!d) return NO;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    if (out) *out = obj;
    return YES;
}

NSDictionary *DeskTraeStorageCredentials(NSDictionary *storage, NSError **err) {
    if (![storage isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"storage.json 不是 JSON 对象");
        return nil;
    }
    NSData *plain = DeskTraeDecryptStorageValue(TraeString(storage[@"iCubeAuthInfo://icube.cloudide"]), err);
    if (!plain) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:plain options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"登录态解密后不是 JSON 对象");
        return nil;
    }
    NSDictionary *auth = obj;
    NSString *token = TraeString(auth[@"token"]);
    if (token.length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"storage.json 里没有 token（先在 Trae 里登录一次）");
        return nil;
    }
    NSString *uid = TraeString(auth[@"userId"]);
    if (uid.length == 0) {
        NSDictionary *payload = nil;
        if (TraeDecodeJWTPayload(token, &payload)) {
            NSDictionary *data = [payload[@"data"] isKindOfClass:[NSDictionary class]] ? payload[@"data"] : nil;
            uid = TraeString(data[@"user_id"]) ?: TraeString(data[@"userId"]);
        }
    }

    // 昵称在 account.username 里；老版本可能平铺在顶层
    NSString *nickname = TraeString(auth[@"username"]);
    if (nickname.length == 0) {
        id acct = auth[@"account"];
        if ([acct isKindOfClass:[NSDictionary class]]) {
            nickname = TraeString(((NSDictionary *)acct)[@"username"]);
        }
    }

    NSString *deviceId = nil;
    for (NSString *key in storage) {
        if (![key hasPrefix:@"iCubeAuthInfo://icube-dc:"]) continue;
        NSString *d = [key substringFromIndex:@"iCubeAuthInfo://icube-dc:".length];
        if (TraeLooksLikeDeviceId(d)) { deviceId = d; break; }
    }

    NSString *plan = nil;
    NSString *serverData = TraeString(storage[@"iCubeServerData://icube.cloudide"]);
    if (serverData.length) {
        id sd = [NSJSONSerialization JSONObjectWithData:[serverData dataUsingEncoding:NSUTF8StringEncoding]
                                                options:0 error:NULL];
        if ([sd isKindOfClass:[NSDictionary class]]) {
            id ent = ((NSDictionary *)sd)[@"entitlementInfo"];
            if ([ent isKindOfClass:[NSDictionary class]]) plan = TraeString(((NSDictionary *)ent)[@"identityStr"]);
        }
    }

    NSTimeInterval exp = 0, iat = 0;
    NSDictionary *payload = nil;
    if (TraeDecodeJWTPayload(token, &payload)) {
        exp = TraeNumber(payload[@"exp"], 0);
        iat = TraeNumber(payload[@"iat"], 0);
    }
    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"token"] = token;
    if (uid.length) out[@"uid"] = uid;
    if (nickname.length) out[@"nickname"] = nickname;
    if (deviceId.length) out[@"deviceId"] = deviceId;
    if (plan.length) out[@"planTier"] = plan;
    NSString *host = TraeString(auth[@"host"]);
    if (host.length) out[@"host"] = host;
    if (exp > 0) out[@"expiresAt"] = @(exp);
    if (iat > 0) out[@"issuedAt"] = @(iat);
    NSTimeInterval refreshExp = TraeEpochFromISO(TraeString(auth[@"refreshExpiredAt"]));
    if (refreshExp > 0) out[@"refreshExpiresAt"] = @(refreshExp);
    return out;
}

#pragma mark - 自动续期协议（ExchangeToken）

// ISO8601（毫秒 + Z），IDE 写盘用的格式
static NSString *TraeISOFromEpoch(NSTimeInterval t) {
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    df.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'";
    return [df stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
}

// 到期时间统一按北京时间展示，和签到时刻（08:30）对得上。
static NSString *TraeExpiryText(NSTimeInterval t) {
    if (t <= 0) return @"—";
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    f.dateFormat = @"MM-dd HH:mm";
    return [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]];
}

// 每个签到包是一个独立权益包：quota.credits_limit 是总额度，
// usage.credits_amount 是已消耗，剩余 = 额度 − 已消耗（实测 Σ 与 total_balance 吻合）。
// expire_time 是秒级时间戳；到期且仍有剩余的包计入「3 天内到期」。
void DeskTraeApplyEntitlementPacks(id packs, DeskTraeSnapshot *s, NSTimeInterval now) {
    if (!s) return;
    s.expiring3dAmount = 0;
    s.expiring3dNearestAt = 0;
    s.expiring3dDetail = @"";
    if (![packs isKindOfClass:[NSArray class]]) return;
    double expiring = 0;
    NSTimeInterval nearest = 0;
    NSMutableArray<NSString *> *details = [NSMutableArray array];
    for (id item in (NSArray *)packs) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary *pack = item;
        NSDictionary *base = [pack[@"entitlement_base_info"] isKindOfClass:[NSDictionary class]]
            ? pack[@"entitlement_base_info"] : @{};
        NSDictionary *quota = [base[@"quota"] isKindOfClass:[NSDictionary class]]
            ? base[@"quota"] : @{};
        NSDictionary *usage = [pack[@"usage"] isKindOfClass:[NSDictionary class]]
            ? pack[@"usage"] : @{};
        double limit = TraeNumber(quota[@"credits_limit"], 0);
        double used = TraeNumber(usage[@"credits_amount"], 0);
        double remain = limit - used;
        if (remain <= 0) continue;
        double expire = TraeNumber(pack[@"expire_time"], 0);
        if (expire > 1e12) expire /= 1000.0;   // 毫秒时间戳兜底
        if (!DeskCreditsInExpiringWindow(expire, now)) continue;
        expiring += remain;
        if (nearest == 0 || expire < nearest) nearest = expire;
        NSString *name = TraeString(pack[@"display_desc"]) ?: @"";
        if (!name.length) name = TraeString(pack[@"group_name"]) ?: @"";
        if (!name.length) name = @"签到奖励";
        [details addObject:[NSString stringWithFormat:@"%@ %@ · %@ 到期",
                             name, DeskCreditsFormatPoints(remain), TraeExpiryText(expire)]];
    }
    s.expiring3dAmount = expiring;
    s.expiring3dNearestAt = nearest;
    s.expiring3dDetail = [details componentsJoinedByString:@" · "];
}

static NSTimeInterval TraeEpochFromISO(NSString *iso) {
    if (![iso isKindOfClass:[NSString class]] || iso.length == 0) return 0;
    NSISO8601DateFormatter *f = [[NSISO8601DateFormatter alloc] init];
    f.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *d = [f dateFromString:iso];
    if (!d) {
        f.formatOptions = NSISO8601DateFormatWithInternetDateTime;
        d = [f dateFromString:iso];
    }
    return d ? d.timeIntervalSince1970 : 0;
}

// —— EC P-256 私钥导入：PKCS8 + SPKI PEM → 97 字节 X9.63（65 公点 + 32 标量）→ SecKey ——

static NSData *TraeDERContent(NSData *der, NSUInteger *io, uint8_t wantTag) {
    NSUInteger i = *io;
    if (i + 2 > der.length) return nil;
    const uint8_t *b = der.bytes;
    uint8_t tag = b[i++];
    NSUInteger len = b[i++];
    if (len & 0x80) {
        NSUInteger n = len & 0x7f;
        if (n > 4 || i + n > der.length) return nil;
        len = 0;
        for (NSUInteger j = 0; j < n; j++) len = (len << 8) | b[i++];
    }
    if (tag != wantTag || i + len > der.length) return nil;
    *io = i + len;
    return [der subdataWithRange:NSMakeRange(i, len)];
}

static NSData *TraePEMToDER(NSString *pem) {
    NSMutableString *b64 = [NSMutableString new];
    for (NSString *l in [pem componentsSeparatedByString:@"\n"]) {
        if ([l hasPrefix:@"-----"]) continue;
        [b64 appendString:[l stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
    }
    return [[NSData alloc] initWithBase64EncodedString:b64 options:0];
}

static SecKeyRef TraeCreateECPrivateKey(NSString *privPEM, NSString *pubPEM, NSError **err) {
    NSData *pk8 = TraePEMToDER(privPEM);
    NSData *spki = TraePEMToDER(pubPEM);
    NSData *scalar = nil, *point = nil;
    if (pk8) {
        NSUInteger i = 0;
        NSData *seq = TraeDERContent(pk8, &i, 0x30);
        NSUInteger j = 0;
        if (seq && TraeDERContent(seq, &j, 0x02) && TraeDERContent(seq, &j, 0x30)) {
            NSData *inner = TraeDERContent(seq, &j, 0x04);
            NSUInteger k = 0;
            NSData *ecSeq = inner ? TraeDERContent(inner, &k, 0x30) : nil;
            NSUInteger m = 0;
            if (ecSeq && TraeDERContent(ecSeq, &m, 0x02)) scalar = TraeDERContent(ecSeq, &m, 0x04);
        }
    }
    if (spki) {
        NSUInteger p = 0;
        NSData *sseq = TraeDERContent(spki, &p, 0x30);
        NSUInteger q = 0;
        if (sseq && TraeDERContent(sseq, &q, 0x30)) {
            NSData *bits = TraeDERContent(sseq, &q, 0x03);
            if (bits.length == 66) {
                const uint8_t *bb = bits.bytes;
                if (bb[0] == 0 && bb[1] == 0x04) point = [bits subdataWithRange:NSMakeRange(1, 65)];
            }
        }
    }
    if (scalar.length != 32 || point.length != 65) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"设备密钥不是 P-256 PEM，拆不出私钥");
        return NULL;
    }
    NSMutableData *mat = [NSMutableData dataWithData:point];
    [mat appendData:scalar];
    NSDictionary *attrs = @{
        (__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
        (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPrivate,
        (__bridge id)kSecAttrKeySizeInBits: @256,
    };
    CFErrorRef cfErr = NULL;
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)mat, (__bridge CFDictionaryRef)attrs, &cfErr);
    if (!key && err) {
        *err = TraeError(DeskCreditsErrorAuth, @"设备私钥导入失败：%@",
                         ((__bridge NSError *)cfErr).localizedDescription ?: @"未知");
    }
    if (cfErr) CFRelease(cfErr);
    return key;
}

// DeviceProof 签名：ECDSA-SHA256("POST\n{path}\n{clientID}\n{refreshToken}\n{ts}\n{nonce}")，base64。
// timestamp/nonce 可注入，校验用固定值复算。
NSString *DeskTraeRenewSignature(NSString *path, NSString *clientID, NSString *refreshToken,
                                 NSString *privPEM, NSString *pubPEM,
                                 NSInteger timestamp, NSString *nonce, NSError **err) {
    SecKeyRef key = TraeCreateECPrivateKey(privPEM, pubPEM, err);
    if (!key) return nil;
    NSString *payload = [NSString stringWithFormat:@"POST\n%@\n%@\n%@\n%ld\n%@",
                         path, clientID, refreshToken, (long)timestamp, nonce];
    CFErrorRef cfErr = NULL;
    NSData *sig = (__bridge_transfer NSData *)SecKeyCreateSignature(
        key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
        (__bridge CFDataRef)[payload dataUsingEncoding:NSUTF8StringEncoding], &cfErr);
    CFRelease(key);
    if (!sig) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"续期签名失败：%@",
                                 ((__bridge NSError *)cfErr).localizedDescription ?: @"未知");
        if (cfErr) CFRelease(cfErr);
        return nil;
    }
    if (cfErr) CFRelease(cfErr);
    return [sig base64EncodedStringWithOptions:0];
}

// 设备密钥对：storage.json 的 iCubeAuthInfo://icube-dc:<deviceId> 条目，同一信封。
NSDictionary *DeskTraeDeviceKeyPair(NSDictionary *storage, NSString **deviceIdOut, NSError **err) {
    for (NSString *key in storage) {
        if (![key hasPrefix:@"iCubeAuthInfo://icube-dc:"]) continue;
        NSString *d = [key substringFromIndex:@"iCubeAuthInfo://icube-dc:".length];
        if (!TraeLooksLikeDeviceId(d)) continue;
        NSData *plain = DeskTraeDecryptStorageValue(storage[key], err);
        if (!plain) return nil;
        id obj = [NSJSONSerialization JSONObjectWithData:plain options:0 error:NULL];
        if (![obj isKindOfClass:[NSDictionary class]] ||
            !TraeString(((NSDictionary *)obj)[@"privateKeyPEM"]) ||
            !TraeString(((NSDictionary *)obj)[@"publicKeyPEM"])) {
            if (err) *err = TraeError(DeskCreditsErrorAuth, @"设备密钥条目里没有 PEM 密钥对");
            return nil;
        }
        if (deviceIdOut) *deviceIdOut = d;
        return obj;
    }
    if (err) *err = TraeError(DeskCreditsErrorMissing, @"storage.json 里没有设备密钥对（先在 Trae 里登录一次）");
    return nil;
}

// 从 storage.json 路径反推 app bundle，读 product.json 拿 ClientID / IDEVersion。
// Trae CN stable 的 ClientID 是 ono9krqynydwx5；读不到就用这个兜底。
static NSDictionary *TraeAppProduct(NSString *storagePath) {
    NSArray *parts = storagePath.pathComponents;
    NSUInteger asIdx = [parts indexOfObject:@"Application Support"];
    if (asIdx == NSNotFound || asIdx + 1 >= parts.count) return nil;
    NSString *appName = parts[asIdx + 1];
    NSString *pj = [NSString stringWithFormat:@"/Applications/%@.app/Contents/Resources/app/product.json", appName];
    NSData *d = [NSData dataWithContentsOfFile:pj];
    if (!d) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:d options:0 error:NULL];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

NSString *DeskTraeClientID(NSDictionary *product, BOOL *soloOut) {
    NSString *name = TraeString(product[@"nameShort"]) ?: @"";
    BOOL solo = [name.uppercaseString containsString:@"SOLO"];
    if (soloOut) *soloOut = solo;
    NSString *quality = TraeString(product[@"quality"]) ?: @"stable";
    NSDictionary *auth = nil;
    id ic = product[@"iCubeApp"];
    if ([ic isKindOfClass:[NSDictionary class]]) {
        id ac = ((NSDictionary *)ic)[@"authConfig"];
        if ([ac isKindOfClass:[NSDictionary class]]) {
            id t = ((NSDictionary *)ac)[solo ? @"SOLO" : @"TRAE"];
            if ([t isKindOfClass:[NSDictionary class]]) auth = t;
        }
    }
    NSString *cid = TraeString(auth[quality]);
    if (cid.length) return cid;
    return solo ? @"en1oxy7wnw8j9n" : @"ono9krqynydwx5";
}

static NSString *TraeSysctlString(const char *name) {
    size_t len = 0;
    if (sysctlbyname(name, NULL, &len, NULL, 0) != 0 || len == 0) return @"";
    NSMutableData *d = [NSMutableData dataWithLength:len];
    if (sysctlbyname(name, d.mutableBytes, &len, NULL, 0) != 0) return @"";
    NSString *s = [[NSString alloc] initWithBytes:d.bytes length:len - 1 encoding:NSUTF8StringEncoding];
    return s ?: @"";
}

// DeviceInfo：与 IDE _buildDeviceInfo 同字段。设备号/机器号/公钥是服务器校验的，其余是遥测。
NSDictionary *DeskTraeDeviceInfo(NSString *deviceId, NSString *machineId, NSString *publicKeyPEM,
                                 NSString *clientVersion, BOOL solo) {
    NSOperatingSystemVersion v = [NSProcessInfo processInfo].operatingSystemVersion;
    return @{
        @"DeviceID": deviceId ?: @"",
        @"MachineID": machineId ?: @"",
        @"PlatformCode": solo ? @"SOLO_PC" : @"IDE_PC",
        @"DeviceType": @"PC",
        @"DeviceName": NSFullUserName() ?: @"",
        @"DeviceModel": TraeSysctlString("hw.model"),
        @"ClientVersion": clientVersion ?: @"",
        @"DevicePublicKey": publicKeyPEM ?: @"",
        @"DeviceBrand": @"Apple",
        @"DeviceCPU": TraeSysctlString("machdep.cpu.brand_string"),
        @"OSInfo": @"macOS",
        @"OSVersion": [NSString stringWithFormat:@"%ld.%ld.%ld",
                       (long)v.majorVersion, (long)v.minorVersion, (long)v.patchVersion],
    };
}

// 续期请求体（纯函数）：与 IDE exchangeTokenByRefreshToken 的 body 同构。
NSDictionary *DeskTraeRenewRequestBody(NSString *clientID, NSString *ideVersion, NSString *refreshToken,
                                       NSDictionary *deviceInfo, NSString *privPEM, NSString *pubPEM,
                                       NSInteger timestamp, NSString *nonce, NSError **err) {
    NSString *sig = DeskTraeRenewSignature(@"/trae/api/v3/oauth/ExchangeToken", clientID, refreshToken,
                                           privPEM, pubPEM, timestamp, nonce, err);
    if (!sig) return nil;
    return @{
        @"ClientID": clientID,
        @"ClientSecret": @"",
        @"RefreshToken": refreshToken,
        @"DeviceInfo": deviceInfo,
        @"DeviceProof": @{@"Signature": sig, @"Timestamp": @(timestamp), @"Nonce": nonce},
        @"IDEVersion": ideVersion,
    };
}

// 续期结果写进 auth 字典（纯函数）：只换 token/refreshToken/三个时间戳，account/userRegion 等保留。
// expiredAt 用 IDE 的 YLe 口径：TokenExpireAt 已过期且给了时长 → now+时长。
NSDictionary *DeskTraeAuthByApplyingRenewResult(NSDictionary *auth, NSDictionary *result,
                                                NSTimeInterval now, NSError **err) {
    NSString *token = TraeString(result[@"Token"]);
    NSString *refresh = TraeString(result[@"RefreshToken"]);
    double tokenExp = TraeNumber(result[@"TokenExpireAt"], 0);      // 毫秒
    double refreshExp = TraeNumber(result[@"RefreshExpireAt"], 0);  // 毫秒
    double duration = TraeNumber(result[@"TokenExpireDuration"], 0);
    if (token.length == 0 || refresh.length == 0 || tokenExp <= 0 || refreshExp <= 0) {
        if (err) *err = TraeError(DeskCreditsErrorAPI, @"续期返回缺少 Token/RefreshToken/过期时间");
        return nil;
    }
    double expSec = tokenExp / 1000.0;
    if (now > expSec && duration > 0) expSec = now + duration / 1000.0;
    NSMutableDictionary *out = [auth mutableCopy];
    out[@"token"] = token;
    out[@"refreshToken"] = refresh;
    out[@"expiredAt"] = TraeISOFromEpoch(expSec);
    out[@"refreshExpiredAt"] = TraeISOFromEpoch(refreshExp / 1000.0);
    out[@"tokenReleaseAt"] = TraeISOFromEpoch(now);
    return out;
}

// 续期策略（纯函数）：剩 <3 天（含已过期）且 IDE 没运行才续；到期时间未知不续。
BOOL DeskTraeShouldAutoRenew(NSTimeInterval expiresAt, NSTimeInterval now, BOOL ideRunning) {
    if (expiresAt <= 0 || ideRunning) return NO;
    return (expiresAt - now) < 3 * 86400.0;
}

// refreshToken 被服务器判死的错误码（IDE 同款名单）：命中就别再拿同一个 RT 重试。
BOOL DeskTraeRenewErrorIsFatal(NSString *code) {
    if (![code isKindOfClass:[NSString class]]) return NO;
    return [@[@"20324", @"20101", @"20315", @"20125", @"20126", @"20401", @"20403"] containsObject:code];
}

// IDE 是否在运行：bundle id 前缀 cn.trae（含 helper）或进程名 Trae 开头。
BOOL DeskTraeIDERunning(void) {
    for (NSRunningApplication *app in [NSRunningApplication runningApplicationsWithBundleIdentifier:@"cn.trae.app"]) {
        (void)app;
        return YES;
    }
    for (NSRunningApplication *app in [[NSWorkspace sharedWorkspace] runningApplications]) {
        NSString *bid = app.bundleIdentifier.lowercaseString ?: @"";
        NSString *name = app.localizedName.lowercaseString ?: @"";
        if ([bid hasPrefix:@"cn.trae"] || [name hasPrefix:@"trae"]) return YES;
    }
    return NO;
}

DeskCreditsClaimResult *DeskTraeClaimResultFromResponse(NSDictionary *json) {
    DeskCreditsClaimResult *r = [DeskCreditsClaimResult new];
    r.outcome = DeskCreditsClaimOutcomeFailed;
    r.points = -1;
    r.dayNo = 0;
    if (![json isKindOfClass:[NSDictionary class]]) {
        r.message = @"领取返回不是 JSON 对象";
        return r;
    }
    NSInteger code = TraeInteger(json[@"code"], -1);
    NSString *message = TraeString(json[@"message"]) ?: @"";
    if (code == 0) {
        r.outcome = DeskCreditsClaimOutcomeClaimed;
        return r;
    }
    if ([message containsString:@"已签"] || [message.lowercaseString containsString:@"already"]) {
        r.outcome = DeskCreditsClaimOutcomeAlready;
        r.message = message.length ? message : @"今日已签";
        return r;
    }
    r.message = [NSString stringWithFormat:@"%ld %@", (long)code, message];
    if (code == 9074 || code == 9095 || code == 9004) {
        r.message = [r.message stringByAppendingString:@"（设备校验未通过）"];
    }
    return r;
}

BOOL DeskTraeShouldAutoClaim(DeskTraeSnapshot *s, NSTimeInterval now) {
    if (!s.connected || s.phase == DeskTraePhaseNeedsAuth) return NO;
    if (!s.hasStatus || !s.enabled) return NO;
    if (s.checkedIn || s.claiming) return NO;
    return DeskCreditsAutoClaimWindowOpen(now);
}

#pragma mark - 快照
@implementation DeskTraeSnapshot

- (instancetype)init {
    if ((self = [super init])) {
        _todayCredits = -1;
        _balance = -1;
        _consumed = -1;
        _total = -1;
        _planTier = @"";
        _dayKey = @"";
        _expiring3dDetail = @"";
    }
    return self;
}

- (double)loginDays {
    if (_tokenExpiresAt <= 0) return 0;
    double left = (_tokenExpiresAt - [NSDate date].timeIntervalSince1970) / 86400.0;
    return MAX(0.0, left);
}

- (BOOL)loginWarn {
    return _tokenExpiresAt > 0 && [self loginDays] < 7.0;
}

- (id)copyWithZone:(NSZone *)zone {
    DeskTraeSnapshot *c = [DeskTraeSnapshot new];
    c.phase = _phase;
    c.connected = _connected;
    c.uid = _uid;
    c.nickname = _nickname;
    c.planTier = _planTier;
    c.deviceId = _deviceId;
    c.tokenExpiresAt = _tokenExpiresAt;
    c.tokenSpanDays = _tokenSpanDays;
    c.refreshExpiresAt = _refreshExpiresAt;
    c.renewedAt = _renewedAt;
    c.hasStatus = _hasStatus;
    c.enabled = _enabled;
    c.checkedIn = _checkedIn;
    c.todayCredits = _todayCredits;
    c.extraCredits = _extraCredits;
    c.balance = _balance;
    c.consumed = _consumed;
    c.total = _total;
    c.claiming = _claiming;
    c.claimFailed = _claimFailed;
    c.refreshing = _refreshing;
    c.lastSyncAt = _lastSyncAt;
    c.lastError = _lastError;
    c.dayKey = _dayKey;
    c.expiring3dAmount = _expiring3dAmount;
    c.expiring3dNearestAt = _expiring3dNearestAt;
    c.expiring3dDetail = _expiring3dDetail;
    return c;
}

- (NSDictionary *)dictionaryRepresentation {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"phase"] = @(_phase);
    d[@"connected"] = @(_connected);
    if (_uid) d[@"uid"] = _uid;
    if (_nickname) d[@"nickname"] = _nickname;
    if (_planTier) d[@"plan"] = _planTier;
    d[@"exp"] = @(_tokenExpiresAt);
    d[@"span"] = @(_tokenSpanDays);
    d[@"refreshExp"] = @(_refreshExpiresAt);
    d[@"renewedAt"] = @(_renewedAt);
    d[@"hasStatus"] = @(_hasStatus);
    d[@"enabled"] = @(_enabled);
    d[@"checkedIn"] = @(_checkedIn);
    d[@"today"] = @(_todayCredits);
    d[@"extra"] = @(_extraCredits);
    d[@"balance"] = @(_balance);
    d[@"consumed"] = @(_consumed);
    d[@"total"] = @(_total);
    d[@"lastSyncAt"] = @(_lastSyncAt);
    d[@"dayKey"] = _dayKey ?: @"";
    d[@"exp3d"] = @(_expiring3dAmount);
    d[@"exp3dAt"] = @(_expiring3dNearestAt);
    d[@"exp3dDetail"] = _expiring3dDetail ?: @"";
    if (_lastError) d[@"error"] = _lastError;
    return d;
}

+ (instancetype)snapshotWithDictionary:(NSDictionary *)d {
    DeskTraeSnapshot *s = [DeskTraeSnapshot new];
    if (![d isKindOfClass:[NSDictionary class]]) return s;
    s.phase = (DeskTraePhase)TraeInteger(d[@"phase"], 0);
    s.connected = TraeBool(d[@"connected"], NO);
    s.uid = TraeString(d[@"uid"]) ?: @"";
    s.nickname = TraeString(d[@"nickname"]) ?: @"";
    s.planTier = TraeString(d[@"plan"]) ?: @"";
    s.tokenExpiresAt = TraeNumber(d[@"exp"], 0);
    s.tokenSpanDays = TraeNumber(d[@"span"], 0);
    s.refreshExpiresAt = TraeNumber(d[@"refreshExp"], 0);
    s.renewedAt = TraeNumber(d[@"renewedAt"], 0);
    s.hasStatus = TraeBool(d[@"hasStatus"], NO);
    s.enabled = TraeBool(d[@"enabled"], NO);
    s.checkedIn = TraeBool(d[@"checkedIn"], NO);
    s.todayCredits = TraeNumber(d[@"today"], -1);
    s.extraCredits = TraeNumber(d[@"extra"], 0);
    s.balance = TraeNumber(d[@"balance"], -1);
    s.consumed = TraeNumber(d[@"consumed"], -1);
    s.total = TraeNumber(d[@"total"], -1);
    s.lastSyncAt = TraeNumber(d[@"lastSyncAt"], 0);
    s.dayKey = TraeString(d[@"dayKey"]) ?: @"";
    s.expiring3dAmount = TraeNumber(d[@"exp3d"], 0);
    s.expiring3dNearestAt = TraeNumber(d[@"exp3dAt"], 0);
    s.expiring3dDetail = TraeString(d[@"exp3dDetail"]) ?: @"";
    s.lastError = TraeString(d[@"error"]);
    return s;
}

@end

#pragma mark - Provider

@implementation DeskTraeCredits {
    dispatch_queue_t _queue;
    DeskTraeSnapshot *_snapshot;
    NSString *_token, *_uid, *_deviceId, *_nickname, *_planTier, *_host;
    NSTimeInterval _tokenExpiresAt, _tokenIssuedAt, _refreshExpiresAt;
    NSString *_statePath;
    NSTimeInterval _lastClaimAttempt;
    NSString *_lastClaimDay;
    NSInteger _claimAttempts;
    // 自动续期节流：一天最多 6 次、失败隔 30 分钟；被判死的 refreshToken 不再重试
    NSTimeInterval _lastRenewAttempt, _lastRenewAt;
    NSString *_renewDay, *_renewBlockedRT;
    NSInteger _renewAttempts;
}

- (instancetype)init {
    return [self initWithStoragePath:nil statePath:nil];
}

- (instancetype)initWithStoragePath:(NSString *)storagePath statePath:(NSString *)statePath {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.hujie.deskboard.trae", DISPATCH_QUEUE_SERIAL);
        _snapshot = [DeskTraeSnapshot new];
        _storagePath = [(storagePath.length ? storagePath : DeskTraeDefaultStoragePath()) copy] ?: @"";
        if (statePath.length) {
            _statePath = [statePath copy];
        } else {
            NSString *base = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
                                                                 NSUserDomainMask, YES).firstObject;
            _statePath = [[[base stringByAppendingPathComponent:@"DeskBoard/Credits"]
                           stringByAppendingPathComponent:@"trae_state.json"] copy];
        }
    }
    return self;
}

- (DeskTraeSnapshot *)snapshot {
    @synchronized (self) { return _snapshot; }
}

- (void)note:(NSString *)fmt, ... {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    void (^handler)(NSString *) = _onLog;
    if (handler) handler(msg);
}

- (void)publish:(DeskTraeSnapshot *)s {
    DeskTraeSnapshot *copy = [s copy];
    @synchronized (self) { _snapshot = copy; }
    if (_onChange) _onChange(copy);
    [self persist:copy];
}

- (void)persist:(DeskTraeSnapshot *)s {
    if (_statePath.length == 0) return;
    NSData *d = [NSJSONSerialization dataWithJSONObject:[s dictionaryRepresentation]
                                                options:NSJSONWritingPrettyPrinted error:NULL];
    if (!d) return;
    [[NSFileManager defaultManager] createDirectoryAtPath:[_statePath stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [d writeToFile:_statePath options:NSDataWritingAtomic error:NULL];
}

// 读 storage.json，把 token/uid/设备号/套餐装进 ivar。IDE 续期后这里能跟着换上新 token。
- (BOOL)reloadCredentials:(NSError **)err {
    if (_storagePath.length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorMissing, @"没找到 Trae 的 storage.json（先打开 Trae 登录一次）");
        return NO;
    }
    NSData *data = [NSData dataWithContentsOfFile:_storagePath];
    if (!data) {
        if (err) *err = TraeError(DeskCreditsErrorMissing, @"读不到 %@", _storagePath.lastPathComponent);
        return NO;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"storage.json 解析失败");
        return NO;
    }
    NSDictionary *creds = DeskTraeStorageCredentials(obj, err);
    if (!creds) return NO;
    @synchronized (self) {
        _token = creds[@"token"];
        _uid = creds[@"uid"] ?: @"";
        _deviceId = creds[@"deviceId"] ?: @"";
        _nickname = creds[@"nickname"] ?: @"";
        _planTier = creds[@"planTier"] ?: @"";
        _host = creds[@"host"] ?: @"https://api.trae.cn";
        _tokenExpiresAt = TraeNumber(creds[@"expiresAt"], 0);
        _tokenIssuedAt = TraeNumber(creds[@"issuedAt"], 0);
        _refreshExpiresAt = TraeNumber(creds[@"refreshExpiresAt"], 0);
    }
    return YES;
}

- (void)applyCredentialsTo:(DeskTraeSnapshot *)s {
    @synchronized (self) {
        s.connected = _token.length > 0;
        s.uid = _uid ?: @"";
        s.nickname = _nickname ?: @"";
        s.planTier = _planTier.length ? _planTier : @"";
        s.deviceId = _deviceId ?: @"";
        s.tokenExpiresAt = _tokenExpiresAt;
        s.refreshExpiresAt = _refreshExpiresAt;
        s.renewedAt = _lastRenewAt;
        double span = (_tokenExpiresAt > _tokenIssuedAt && _tokenIssuedAt > 0)
            ? (_tokenExpiresAt - _tokenIssuedAt) / 86400.0 : 14.0;
        s.tokenSpanDays = span > 0 ? span : 14.0;
    }
}

- (BOOL)tokenExpired {
    @synchronized (self) {
        return _tokenExpiresAt > 0 && _tokenExpiresAt <= [NSDate date].timeIntervalSince1970;
    }
}

#pragma mark 自动续期

// 过期提示：区分「refreshToken 判死（要重登）」「IDE 开着（它自己续）」「续期暂时没成功」
- (NSString *)expiredMessage {
    if (_renewBlockedRT.length) return @"登录态已失效，打开 Trae 重新登录一次";
    if (DeskTraeIDERunning()) return @"登录令牌已过期，Trae 正在运行，等它自动续期";
    return @"登录令牌已过期，自动续期暂未成功，稍候重试或打开 Trae";
}

// 原始 auth 字典（含 refreshToken）；DeskTraeStorageCredentials 刻意不暴露 RT，续期这里单独解。
static NSDictionary *TraeRawAuth(NSDictionary *storage, NSError **err) {
    NSData *plain = DeskTraeDecryptStorageValue(TraeString(storage[@"iCubeAuthInfo://icube.cloudide"]), err);
    if (!plain) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:plain options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"登录态解密后不是 JSON 对象");
        return nil;
    }
    return obj;
}

// x-cloudide-token 头的 POST（ExchangeToken / GetUserInfo 用这套，和签到接口的 Authorization 不同）
- (NSDictionary *)postCloudIDE:(NSString *)path body:(NSDictionary *)body
                         token:(NSString *)token host:(NSString *)host error:(NSError **)err {
    NSURL *url = [NSURL URLWithString:[host stringByAppendingString:path]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 60.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:token ?: @"" forHTTPHeaderField:@"x-cloudide-token"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body ?: @{} options:0 error:NULL];
    __block NSData *payload = nil;
    __block NSInteger status = 0;
    __block NSError *netErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *e) {
            payload = data; netErr = e;
            if ([resp isKindOfClass:[NSHTTPURLResponse class]]) status = ((NSHTTPURLResponse *)resp).statusCode;
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 65 * NSEC_PER_SEC));
    if (netErr) {
        if (err) *err = TraeError(DeskCreditsErrorNetwork, @"网络失败：%@", netErr.localizedDescription);
        return nil;
    }
    if (status != 200) {
        if (err) *err = TraeError(DeskCreditsErrorHTTP, @"HTTP %ld", (long)status);
        return nil;
    }
    id obj = payload ? [NSJSONSerialization JSONObjectWithData:payload options:0 error:NULL] : nil;
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"接口返回不是 JSON 对象");
        return nil;
    }
    return obj;
}

// 新 token 先 GetUserInfo 验活，验不过不写回（旧 token 还能用到过期）
- (BOOL)validateToken:(NSString *)token host:(NSString *)host ideVersion:(NSString *)ver error:(NSError **)err {
    NSDictionary *resp = [self postCloudIDE:@"/cloudide/api/v3/trae/GetUserInfo"
                                       body:@{@"ReqSource": @"IDE", @"IDEVersion": ver ?: @""}
                                      token:token host:host error:err];
    if (!resp) return NO;
    NSDictionary *result = [resp[@"Result"] isKindOfClass:[NSDictionary class]] ? resp[@"Result"] : nil;
    if (TraeString(result[@"UserID"]).length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"新令牌 GetUserInfo 验活失败");
        return NO;
    }
    return YES;
}

// 写回：重读 storage.json → 只换 auth 信封 → 备份原件 → 原子写、保留权限。其余键一个不动。
BOOL DeskTraeWriteBackRenew(NSString *storagePath, NSDictionary *newAuth,
                            NSString *backupPath, NSError **err) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *orig = [NSData dataWithContentsOfFile:storagePath];
    if (!orig) {
        if (err) *err = TraeError(DeskCreditsErrorMissing, @"写回前读不到 storage.json");
        return NO;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:orig options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"写回前 storage.json 解析失败");
        return NO;
    }
    NSData *authData = [NSJSONSerialization dataWithJSONObject:newAuth options:0 error:NULL];
    NSString *enc = DeskTraeEncryptStorageValue(authData, err);
    if (!enc) return NO;
    NSMutableDictionary *storage = [obj mutableCopy];
    storage[@"iCubeAuthInfo://icube.cloudide"] = enc;
    NSData *out = [NSJSONSerialization dataWithJSONObject:storage options:0 error:NULL];
    if (!out) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"写回序列化失败");
        return NO;
    }
    if (backupPath.length) {
        [orig writeToFile:backupPath options:NSDataWritingAtomic error:NULL];
        [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:backupPath error:NULL];
    }
    NSNumber *perm = [fm attributesOfItemAtPath:storagePath error:NULL][NSFilePosixPermissions];
    if (![out writeToFile:storagePath options:NSDataWritingAtomic error:err]) return NO;
    if (perm) [fm setAttributes:@{NSFilePosixPermissions: perm} ofItemAtPath:storagePath error:NULL];
    return YES;
}

// 强制续期（命令行/手动用）：不看剩余天数，但仍守「IDE 没运行」与「RT 没被判死」。
- (BOOL)renewLoginForceSync:(NSError **)err {
    if (DeskTraeIDERunning()) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"Trae 正在运行，续期会踢掉 IDE；关掉 Trae 再续，或让它自己续");
        return NO;
    }
    NSData *data = _storagePath.length ? [NSData dataWithContentsOfFile:_storagePath] : nil;
    if (!data) {
        if (err) *err = TraeError(DeskCreditsErrorMissing, @"读不到 storage.json");
        return NO;
    }
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"storage.json 解析失败");
        return NO;
    }
    NSDictionary *storage = obj;
    NSDictionary *auth = TraeRawAuth(storage, err);
    if (!auth) return NO;
    NSString *rt = TraeString(auth[@"refreshToken"]);
    NSString *oldToken = TraeString(auth[@"token"]);
    NSString *host = TraeString(auth[@"host"]) ?: @"https://api.trae.cn";
    if (rt.length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"登录态里没有 refreshToken，打开 Trae 重新登录一次");
        return NO;
    }
    if (_renewBlockedRT.length && [_renewBlockedRT isEqualToString:rt]) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"refreshToken 已失效，打开 Trae 重新登录一次");
        return NO;
    }
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    NSTimeInterval rtExp = TraeEpochFromISO(TraeString(auth[@"refreshExpiredAt"]));
    if (rtExp > 0 && rtExp <= now) {
        _renewBlockedRT = rt;
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"refreshToken 已过期，打开 Trae 重新登录一次");
        return NO;
    }
    NSString *deviceId = nil;
    NSDictionary *pair = DeskTraeDeviceKeyPair(storage, &deviceId, err);
    if (!pair) return NO;
    NSString *machineId = TraeString(storage[@"telemetry.machineId"]) ?: @"";
    NSDictionary *product = TraeAppProduct(_storagePath);
    BOOL solo = NO;
    NSString *clientID = DeskTraeClientID(product, &solo);
    NSString *ideVersion = TraeString(product[@"appVersion"]) ?: @"3.4.15";
    NSDictionary *devInfo = DeskTraeDeviceInfo(deviceId, machineId, pair[@"publicKeyPEM"], ideVersion, solo);
    unsigned char nb[16];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(nb), nb) != errSecSuccess) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"nonce 生成失败");
        return NO;
    }
    NSMutableString *nonce = [NSMutableString new];
    for (int i = 0; i < 16; i++) [nonce appendFormat:@"%02x", nb[i]];
    NSDictionary *body = DeskTraeRenewRequestBody(clientID, ideVersion, rt, devInfo,
                                                  pair[@"privateKeyPEM"], pair[@"publicKeyPEM"],
                                                  (NSInteger)now, nonce, err);
    if (!body) return NO;
    NSDictionary *resp = [self postCloudIDE:@"/trae/api/v3/oauth/ExchangeToken"
                                       body:body token:oldToken host:host error:err];
    if (!resp) return NO;
    NSDictionary *meta = [resp[@"ResponseMetadata"] isKindOfClass:[NSDictionary class]] ? resp[@"ResponseMetadata"] : nil;
    NSDictionary *eobj = [meta[@"Error"] isKindOfClass:[NSDictionary class]] ? meta[@"Error"] : nil;
    NSString *errCode = TraeString(eobj[@"Code"]);
    if (errCode.length) {
        if (DeskTraeRenewErrorIsFatal(errCode)) _renewBlockedRT = rt;
        if (err) *err = TraeError(DeskCreditsErrorAPI, @"续期被拒：%@ %@", errCode,
                                 TraeString(eobj[@"Message"]) ?: @"");
        return NO;
    }
    NSDictionary *result = [resp[@"Result"] isKindOfClass:[NSDictionary class]] ? resp[@"Result"] : nil;
    if (!result) {
        if (err) *err = TraeError(DeskCreditsErrorAPI, @"续期返回没有 Result");
        return NO;
    }
    if (![self validateToken:TraeString(result[@"Token"]) host:host ideVersion:ideVersion error:err]) return NO;
    // 写回前最后一道守卫：这几秒里 IDE 可能刚启动
    if (DeskTraeIDERunning()) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"Trae 刚启动，放弃写回以免踢掉它");
        return NO;
    }
    NSDictionary *newAuth = DeskTraeAuthByApplyingRenewResult(auth, result, now, err);
    if (!newAuth) return NO;
    NSString *backup = [[_statePath stringByDeletingLastPathComponent]
                        stringByAppendingPathComponent:@"trae_storage_backup.json"];
    if (!DeskTraeWriteBackRenew(_storagePath, newAuth, backup, err)) return NO;
    _lastRenewAt = now;
    _renewBlockedRT = nil;
    [self reloadCredentials:NULL];
    DeskTraeSnapshot *s = [self.snapshot copy];
    [self applyCredentialsTo:s];
    [self publish:s];
    [self note:@"自动续期成功：令牌延到 %@（剩 %.0f 天）",
          TraeISOFromEpoch(_tokenExpiresAt), MAX(0.0, (_tokenExpiresAt - now) / 86400.0)];
    return YES;
}

// 调度口：剩 <3 天（含过期）且 IDE 没运行才续；一天最多 6 次、失败隔 30 分钟。
- (BOOL)renewLoginIfNeeded:(NSError **)err {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    BOOL ideRunning = DeskTraeIDERunning();
    @synchronized (self) {
        if (!DeskTraeShouldAutoRenew(_tokenExpiresAt, now, ideRunning)) return NO;
    }
    NSString *today = DeskCreditsDayKey(now);
    if (![_renewDay isEqualToString:today]) { _renewDay = today; _renewAttempts = 0; }
    if (_renewAttempts >= 6) return NO;
    if (_lastRenewAttempt > 0 && now - _lastRenewAttempt < 1800) return NO;
    _lastRenewAttempt = now;
    _renewAttempts++;
    return [self renewLoginForceSync:err];
}

- (BOOL)load {
    NSError *err = nil;
    NSData *state = _statePath.length ? [NSData dataWithContentsOfFile:_statePath] : nil;
    DeskTraeSnapshot *s = state ? [DeskTraeSnapshot snapshotWithDictionary:
        ([NSJSONSerialization JSONObjectWithData:state options:0 error:NULL] ?: @{})]
        : [DeskTraeSnapshot new];
    BOOL ok = [self reloadCredentials:&err];
    [self applyCredentialsTo:s];
    if (!ok) {
        s.connected = NO;
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = err.localizedDescription;
    } else if ([self tokenExpired]) {
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = [self expiredMessage];
    } else if (s.phase == DeskTraePhaseUnknown) {
        s.phase = s.hasStatus ? DeskTraePhaseReady : DeskTraePhaseUnknown;
    }
    // 跨天：状态要重新拉，不能拿昨天的「已签」冒充今天
    NSString *today = DeskCreditsDayKey([NSDate date].timeIntervalSince1970);
    if (![s.dayKey isEqualToString:today]) {
        s.checkedIn = NO;
        s.todayCredits = -1;
        s.extraCredits = 0;
        s.hasStatus = NO;
        s.dayKey = today;
    }
    [self publish:s];
    if (ok) {
        [self note:@"登录态：uid=%@ 套餐=%@ 令牌剩 %.0f 天 · 设备号 %lu 位",
              s.uid.length ? s.uid : @"—",
              s.planTier.length ? s.planTier : @"—",
              s.loginDays, (unsigned long)s.deviceId.length];
    } else {
        [self note:@"登录态不可用：%@", err.localizedDescription ?: @"未知原因"];
    }
    return ok;
}

#pragma mark 网络

- (NSDictionary *)postPath:(NSString *)path
                      body:(NSDictionary *)body
                     error:(NSError **)err {
    NSString *token = nil, *deviceId = nil, *uid = nil, *host = nil;
    @synchronized (self) {
        token = _token;
        deviceId = _deviceId;
        uid = _uid;
        host = _host.length ? _host : @"https://api.trae.cn";
    }
    if (token.length == 0) {
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"没有登录令牌");
        return nil;
    }
    NSURL *url = [NSURL URLWithString:[host stringByAppendingString:path]];
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"POST";
    req.timeoutInterval = 20.0;
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    [req setValue:[@"Cloud-IDE-JWT " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    if (deviceId.length) [req setValue:deviceId forHTTPHeaderField:@"x-device-id"];
    if (uid.length) [req setValue:uid forHTTPHeaderField:@"x-user-id"];
    req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body ?: @{} options:0 error:NULL];

    __block NSData *payload = nil;
    __block NSInteger status = 0;
    __block NSError *netErr = nil;
    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession] dataTaskWithRequest:req
        completionHandler:^(NSData *data, NSURLResponse *resp, NSError *e) {
            payload = data;
            netErr = e;
            if ([resp isKindOfClass:[NSHTTPURLResponse class]]) status = ((NSHTTPURLResponse *)resp).statusCode;
            dispatch_semaphore_signal(sem);
        }];
    [task resume];
    dispatch_semaphore_wait(sem, dispatch_time(DISPATCH_TIME_NOW, 25 * NSEC_PER_SEC));
    if (netErr) {
        if (err) *err = TraeError(DeskCreditsErrorNetwork, @"网络失败：%@", netErr.localizedDescription);
        return nil;
    }
    if (status != 200) {
        if (err) *err = TraeError(DeskCreditsErrorHTTP, @"HTTP %ld", (long)status);
        return nil;
    }
    id obj = payload ? [NSJSONSerialization JSONObjectWithData:payload options:0 error:NULL] : nil;
    if (![obj isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"接口返回不是 JSON 对象");
        return nil;
    }
    return obj;
}

- (BOOL)applyStatusJSON:(NSDictionary *)json to:(DeskTraeSnapshot *)s error:(NSError **)err {
    NSInteger code = TraeInteger(json[@"code"], 0);
    NSString *message = TraeString(json[@"message"]) ?: @"";
    if (code != 0) {
        if (err) *err = TraeError(DeskCreditsErrorAPI, @"签到接口失败：%ld %@", (long)code, message);
        return NO;
    }
    s.hasStatus = YES;
    s.enabled = TraeBool(json[@"enable"], NO);
    s.checkedIn = TraeBool(json[@"checked_in"], NO);
    s.todayCredits = TraeNumber(json[@"credits"], -1);
    s.extraCredits = TraeNumber(json[@"extra_credits"], 0);
    s.dayKey = DeskCreditsDayKey([NSDate date].timeIntervalSince1970);
    return YES;
}

- (BOOL)applyBalanceJSON:(NSDictionary *)json to:(DeskTraeSnapshot *)s error:(NSError **)err {
    id summary = json[@"usage_summary"];
    if (![summary isKindOfClass:[NSDictionary class]]) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"余额接口缺少 usage_summary");
        return NO;
    }
    double total = TraeNumber(((NSDictionary *)summary)[@"total_amount"], -1);
    double consumed = TraeNumber(((NSDictionary *)summary)[@"consumed_amount"], -1);
    if (total < 0 || consumed < 0) {
        if (err) *err = TraeError(DeskCreditsErrorJSON, @"余额字段不是数字");
        return NO;
    }
    s.total = total;
    s.consumed = consumed;
    s.balance = MAX(0.0, total - consumed);
    // 权益包里带每个签到包的到期时间，72h 窗口的到期积分靠它算。
    DeskTraeApplyEntitlementPacks(json[@"user_entitlement_pack_list"], s,
                                  [NSDate date].timeIntervalSince1970);
    return YES;
}

- (BOOL)refreshSyncWithBalance:(BOOL)withBalance error:(NSError **)err {
    NSError *cerr = nil;
    DeskTraeSnapshot *s = [self.snapshot copy];
    if (![self reloadCredentials:&cerr]) {
        [self applyCredentialsTo:s];
        s.connected = NO;
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = cerr.localizedDescription;
        [self publish:s];
        if (err) *err = cerr;
        return NO;
    }
    [self applyCredentialsTo:s];
    [self renewLoginIfNeeded:NULL];
    [self applyCredentialsTo:s];
    if ([self tokenExpired]) {
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = [self expiredMessage];
        [self publish:s];
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"%@", s.lastError);
        return NO;
    }

    s.refreshing = YES;
    s.connected = YES;
    [self publish:s];

    NSError *aerr = nil;
    NSDictionary *statusJSON = [self postPath:@"/trae/api/v2/ug/checkin_credits/status"
                                        body:@{@"req_source": @1} error:&aerr];
    if (!statusJSON || ![self applyStatusJSON:statusJSON to:s error:&aerr]) {
        s.refreshing = NO;
        s.phase = DeskTraePhaseError;
        s.lastError = aerr.localizedDescription ?: @"签到状态刷新失败";
        [self publish:s];
        if (err) *err = aerr;
        return NO;
    }
    if (withBalance) {
        NSError *berr = nil;
        NSDictionary *balanceJSON = [self postPath:@"/trae/api/v2/pay/ide_user_ent_usage"
                                             body:@{@"require_usage": @YES, @"req_source": @1}
                                            error:&berr];
        // 余额失败不推翻签到状态：状态已经拿到了，余额退化成「—」
        if (balanceJSON) [self applyBalanceJSON:balanceJSON to:s error:NULL];
        else [self note:@"余额刷新失败：%@", berr.localizedDescription ?: @"未知原因"];
    }
    s.refreshing = NO;
    s.phase = DeskTraePhaseReady;
    s.lastSyncAt = [NSDate date].timeIntervalSince1970;
    s.lastError = nil;
    s.dayKey = DeskCreditsDayKey(s.lastSyncAt);
    [self publish:s];
    [self note:@"状态：%@ · 今日 %@ · 余额 %@",
          s.checkedIn ? @"已签" : (s.enabled ? @"待签" : @"活动未开启"),
          s.todayCredits >= 0 ? [NSString stringWithFormat:@"+%.0f", s.todayCredits] : @"—",
          s.balance >= 0 ? [NSString stringWithFormat:@"%.0f 积分", s.balance] : @"—"];
    return YES;
}

- (DeskCreditsClaimResult *)claimSync:(NSError **)err {
    DeskCreditsClaimResult *r = [DeskCreditsClaimResult new];
    r.outcome = DeskCreditsClaimOutcomeFailed;
    r.points = -1;
    r.dayNo = 0;

    NSError *cerr = nil;
    DeskTraeSnapshot *s = [self.snapshot copy];
    if (![self reloadCredentials:&cerr]) {
        [self applyCredentialsTo:s];
        s.connected = NO;
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = cerr.localizedDescription;
        [self publish:s];
        r.outcome = DeskCreditsClaimOutcomeNotAuthorized;
        r.message = cerr.localizedDescription;
        if (err) *err = cerr;
        return r;
    }
    [self applyCredentialsTo:s];
    [self renewLoginIfNeeded:NULL];
    [self applyCredentialsTo:s];
    if ([self tokenExpired]) {
        s.phase = DeskTraePhaseNeedsAuth;
        s.lastError = [self expiredMessage];
        [self publish:s];
        r.outcome = DeskCreditsClaimOutcomeNotAuthorized;
        r.message = s.lastError;
        if (err) *err = TraeError(DeskCreditsErrorAuth, @"%@", s.lastError);
        return r;
    }
    if (s.checkedIn) {
        r.outcome = DeskCreditsClaimOutcomeAlready;
        r.points = s.todayCredits;
        r.message = @"今日已签";
        return r;
    }

    s.claiming = YES;
    s.claimFailed = NO;
    [self publish:s];

    NSError *aerr = nil;
    NSDictionary *json = [self postPath:@"/trae/api/v2/ug/checkin_credits/claim"
                                   body:@{@"req_source": @1} error:&aerr];
    s = [self.snapshot copy];
    s.claiming = NO;
    if (!json) {
        s.claimFailed = YES;
        s.phase = DeskTraePhaseError;
        s.lastError = aerr.localizedDescription ?: @"签到请求失败";
        [self publish:s];
        r.message = s.lastError;
        if (err) *err = aerr;
        return r;
    }

    DeskCreditsClaimResult *parsed = DeskTraeClaimResultFromResponse(json);
    r.outcome = parsed.outcome;
    r.message = parsed.message;
    if (parsed.outcome == DeskCreditsClaimOutcomeClaimed) {
        r.points = s.todayCredits;
        s.checkedIn = YES;
        s.claimFailed = NO;
        s.lastError = nil;
        s.dayKey = DeskCreditsDayKey([NSDate date].timeIntervalSince1970);
        s.lastSyncAt = [NSDate date].timeIntervalSince1970;
        [self publish:s];
        [self note:@"签到成功：+%@%@", r.points >= 0 ? [NSString stringWithFormat:@"%.0f", r.points] : @"—",
              s.extraCredits > 0 ? [NSString stringWithFormat:@"（额外 +%.0f）", s.extraCredits] : @""];
        // 余额与今日额度跟着刷新一次
        [self refreshSyncWithBalance:YES error:NULL];
        return r;
    }
    if (parsed.outcome == DeskCreditsClaimOutcomeAlready) {
        r.points = s.todayCredits;
        s.checkedIn = YES;
        s.claimFailed = NO;
        [self publish:s];
        [self note:@"今日已签（%@）", r.message ?: @"接口认定已签"];
        return r;
    }
    s.claimFailed = YES;
    s.phase = DeskTraePhaseError;
    s.lastError = r.message;
    [self publish:s];
    [self note:@"签到失败：%@", r.message];
    if (err) *err = TraeError(DeskCreditsErrorAPI, @"%@", r.message);
    return r;
}

#pragma mark 调度

- (BOOL)claimThrottled:(NSTimeInterval)now {
    NSString *today = DeskCreditsDayKey(now);
    if (![_lastClaimDay isEqualToString:today]) {
        _lastClaimDay = today;
        _claimAttempts = 0;
        _lastClaimAttempt = 0;
    }
    if (_claimAttempts >= 3) return YES;                       // 一天最多试三次，别把 9074 刷成风控
    if (_lastClaimAttempt > 0 && now - _lastClaimAttempt < 1800) return YES;  // 失败后隔 30 分钟
    _lastClaimAttempt = now;
    _claimAttempts++;
    return NO;
}

- (void)tickOnQueue {
    NSTimeInterval now = [NSDate date].timeIntervalSince1970;
    DeskTraeSnapshot *s = [self.snapshot copy];

    NSError *cerr = nil;
    if (![self reloadCredentials:&cerr]) {
        if (s.phase != DeskTraePhaseNeedsAuth || s.connected) {
            [self applyCredentialsTo:s];
            s.connected = NO;
            s.phase = DeskTraePhaseNeedsAuth;
            s.lastError = cerr.localizedDescription;
            [self publish:s];
        }
        return;
    }
    BOOL credsChanged = NO;
    @synchronized (self) {
        // 只比较 uid/令牌到期，够判断 IDE 是否换了登录态
        credsChanged = ![s.uid isEqualToString:_uid] || fabs(s.tokenExpiresAt - _tokenExpiresAt) > 1;
    }
    if ([self renewLoginIfNeeded:NULL]) {
        [self applyCredentialsTo:s];
        credsChanged = YES;
    }
    if ([self tokenExpired]) {
        if (s.phase != DeskTraePhaseNeedsAuth) {
            [self applyCredentialsTo:s];
            s.phase = DeskTraePhaseNeedsAuth;
            s.lastError = [self expiredMessage];
            [self publish:s];
        }
        return;
    }

    NSString *today = DeskCreditsDayKey(now);
    BOOL dayChanged = ![s.dayKey isEqualToString:today];
    if (!s.hasStatus || dayChanged || s.phase == DeskTraePhaseError
        || DeskCreditsRefreshDue(s.lastSyncAt, now, DeskCreditsPlatformTrae)) {
        [self refreshSyncWithBalance:YES error:NULL];
        s = [self.snapshot copy];
    } else if (credsChanged) {
        [self applyCredentialsTo:s];
        [self publish:s];
    }

    if (!DeskTraeShouldAutoClaim(s, now)) return;
    if ([self claimThrottled:now]) return;
    [self note:@"自动签到：北京时间过了 08:30，今天还没签"];
    [self claimSync:NULL];
}

- (void)start {
    dispatch_async(_queue, ^{
        [self load];
        [self refreshSyncWithBalance:YES error:NULL];
        [self tickOnQueue];
    });
}

- (void)tick {
    dispatch_async(_queue, ^{ [self tickOnQueue]; });
}

- (void)refreshAsync {
    dispatch_async(_queue, ^{ [self refreshSyncWithBalance:YES error:NULL]; });
}

- (void)claimAsync {
    dispatch_async(_queue, ^{
        [self refreshSyncWithBalance:YES error:NULL];
        [self claimSync:NULL];
    });
}

#pragma mark 校验口

- (BOOL)ingestStatusForVerify:(NSDictionary *)json error:(NSError **)err {
    DeskTraeSnapshot *s = [self.snapshot copy];
    s.connected = YES;
    s.deviceId = s.deviceId.length ? s.deviceId : @"123456789012345";
    s.tokenExpiresAt = s.tokenExpiresAt > 0 ? s.tokenExpiresAt
        : [NSDate date].timeIntervalSince1970 + 14 * 86400;
    s.tokenSpanDays = s.tokenSpanDays > 0 ? s.tokenSpanDays : 14;
    if (![self applyStatusJSON:json to:s error:err]) return NO;
    s.phase = DeskTraePhaseReady;
    s.lastSyncAt = [NSDate date].timeIntervalSince1970;
    [self publish:s];
    return YES;
}

- (BOOL)ingestBalanceForVerify:(NSDictionary *)json error:(NSError **)err {
    DeskTraeSnapshot *s = [self.snapshot copy];
    if (![self applyBalanceJSON:json to:s error:err]) return NO;
    [self publish:s];
    return YES;
}

@end
