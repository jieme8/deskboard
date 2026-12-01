// 签到中心的纯函数 / 解析 / 五槽布局 / 授权提示断言。不联网、不碰真实凭据。
// 用法：verify_credits <项目根目录>
#import <AppKit/AppKit.h>
#import <Security/Security.h>
#import <math.h>
#import "credits.h"
#import "credits_record.h"
#import "credits_view.h"
#import "trae_credits.h"
#import "qoder_credits.h"
#import "workbuddy_credits.h"
#import "longcat_credits.h"
#import "longcat_login.h"

static NSString *ShortDay(NSString *key) {
    NSArray<NSString *> *parts = [key componentsSeparatedByString:@"-"];
    if (parts.count != 3) return key ?: @"—";
    return [NSString stringWithFormat:@"%ld/%ld",
            (long)[parts[1] integerValue], (long)[parts[2] integerValue]];
}

@interface DeskCreditsProvider (VerifyCredits)
- (BOOL)writeAuthFileForVerify:(NSDictionary *)auth;
@end

static int gFailures = 0;

// 离屏真渲染一次组件：绘制层的探针统计的是「这一帧实际画了什么」，
// 不渲染就问不到「光影到底画了几层」。
static void RenderCreditsView(DeskCreditsView *v) {
    NSImage *img = [NSImage imageWithSize:v.bounds.size
                                  flipped:YES
                          drawingHandler:^BOOL(NSRect r) {
        [v drawRect:v.bounds];
        return YES;
    }];
    // drawingHandler 是惰性的：取一次 TIFF 才会真的把 handler 跑一遍。
    NSData *tiff = [img TIFFRepresentation];
    (void)tiff;
}

static void Say(BOOL ok, NSString *fmt, ...) NS_FORMAT_FUNCTION(2, 3);
static void Say(BOOL ok, NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *msg = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    printf("%s %s\n", ok ? "✓" : "✗", msg.UTF8String);
    if (!ok) gFailures++;
}

static NSDictionary *LoadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data) return nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [obj isKindOfClass:[NSDictionary class]] ? obj : nil;
}

#pragma mark - Trae 自动续期断言

// 测试密钥对（P-256，PKCS8 私钥 + SPKI 公钥，openssl 生成，仅校验用）
static NSString *const kTestPrivPEM =
    @"-----BEGIN PRIVATE KEY-----\n"
    @"MIGHAgEAMBMGByqGSM49AgEGCCqGSM49AwEHBG0wawIBAQQgMYtN2YxmceeYGYvp\n"
    @"u5WPs8mAT37xlXtm36ZpLZcHsfOhRANCAAQKvLIYeJyDPlzKwvExnzSoxrFFiGPF\n"
    @"EnXy8GId68w8i6KxmJ1uwkDLbEz0KEJu8tV7QILvq0+E7gY9YJwpfX0m\n"
    @"-----END PRIVATE KEY-----";
static NSString *const kTestPubPEM =
    @"-----BEGIN PUBLIC KEY-----\n"
    @"MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAECryyGHicgz5cysLxMZ80qMaxRYhj\n"
    @"xRJ18vBiHevMPIuisZidbsJAy2xM9ChCbvLVe0CC76tPhO4GPWCcKX19Jg==\n"
    @"-----END PUBLIC KEY-----";

static NSData *TestPEMToDER(NSString *pem) {
    NSMutableString *b64 = [NSMutableString new];
    for (NSString *l in [pem componentsSeparatedByString:@"\n"]) {
        if ([l hasPrefix:@"-----"]) continue;
        [b64 appendString:[l stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]];
    }
    return [[NSData alloc] initWithBase64EncodedString:b64 options:0];
}

// 用公钥验签：payload 必须正是 IDE 的 "POST\n路径\nClientID\nRefreshToken\n时间戳\nnonce"
static BOOL TestVerifySig(NSString *payload, NSString *sigB64) {
    NSData *der = TestPEMToDER(kTestPubPEM);
    if (der.length < 65) return NO;
    NSData *point = [der subdataWithRange:NSMakeRange(der.length - 65, 65)];
    NSDictionary *attrs = @{(__bridge id)kSecAttrKeyType: (__bridge id)kSecAttrKeyTypeECSECPrimeRandom,
                            (__bridge id)kSecAttrKeyClass: (__bridge id)kSecAttrKeyClassPublic,
                            (__bridge id)kSecAttrKeySizeInBits: @256};
    CFErrorRef e = NULL;
    SecKeyRef key = SecKeyCreateWithData((__bridge CFDataRef)point, (__bridge CFDictionaryRef)attrs, &e);
    if (!key) return NO;
    NSData *sig = [[NSData alloc] initWithBase64EncodedString:sigB64 options:0];
    Boolean ok = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
        (__bridge CFDataRef)[payload dataUsingEncoding:NSUTF8StringEncoding], (__bridge CFDataRef)sig, &e);
    CFRelease(key);
    return ok;
}

static double TestISOToEpoch(NSString *iso) {
    NSISO8601DateFormatter *f = [[NSISO8601DateFormatter alloc] init];
    f.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
    NSDate *d = [f dateFromString:iso];
    return d ? d.timeIntervalSince1970 : 0;
}

static void VerifyTraeRenew(void) {
    NSError *e = nil;

    // 1. 信封加密圆环（含空明文、unicode、大块）
    NSMutableString *big = [NSMutableString new];
    for (int i = 0; i < 500; i++) [big appendString:@"令牌token✓"];
    NSArray<NSString *> *bodies = @[@"", @"{}", @"{\"token\":\"abc\"}", big];
    for (NSString *s in bodies) {
        NSData *body = [s dataUsingEncoding:NSUTF8StringEncoding];
        e = nil;
        NSString *enc = DeskTraeEncryptStorageValue(body, &e);
        Say(enc.length > 0, @"信封加密产出 base64（%lu 字节明文）", (unsigned long)body.length);
        NSData *dec = DeskTraeDecryptStorageValue(enc, &e);
        Say([dec isEqualToData:body], @"信封加密圆环：%lu 字节明文解回一致", (unsigned long)body.length);
        NSData *raw = [[NSData alloc] initWithBase64EncodedString:enc options:0];
        const unsigned char *rb = raw.bytes;
        Say(raw.length >= 54 && rb[0] == 0x74 && rb[1] == 0x63 && rb[2] == 0x05
            && rb[3] == 0x10 && rb[4] == 0 && rb[5] == 0,
            @"信封头 6 字节常量 746305100000");
    }

    // 2. 签名：固定时间戳/nonce，公钥验签通过
    NSInteger ts = 1794000000;
    NSString *nonce = @"0123456789abcdef0123456789abcdef";
    NSString *cid = @"ono9krqynydwx5", *rt = @"TEST_REFRESH_TOKEN";
    NSString *path = @"/trae/api/v3/oauth/ExchangeToken";
    e = nil;
    NSString *sig = DeskTraeRenewSignature(path, cid, rt, kTestPrivPEM, kTestPubPEM, ts, nonce, &e);
    Say(sig.length > 0, @"续期签名产出 base64");
    NSString *payload = [NSString stringWithFormat:@"POST\n%@\n%@\n%@\n%ld\n%@", path, cid, rt, (long)ts, nonce];
    Say(TestVerifySig(payload, sig), @"续期签名公钥验签通过（payload 与 IDE 同构）");

    // 3. 请求体：字段齐全，DeviceProof 可验签
    NSDictionary *devInfo = DeskTraeDeviceInfo(@"895471267129371", @"machine64", kTestPubPEM, @"3.4.15", NO);
    e = nil;
    NSDictionary *body = DeskTraeRenewRequestBody(cid, @"3.4.15", rt, devInfo, kTestPrivPEM, kTestPubPEM, ts, nonce, &e);
    Say([body[@"ClientID"] isEqualToString:cid], @"请求体 ClientID");
    Say([body[@"ClientSecret"] isEqualToString:@""], @"请求体 ClientSecret 空串");
    Say([body[@"RefreshToken"] isEqualToString:rt], @"请求体 RefreshToken");
    Say([body[@"IDEVersion"] isEqualToString:@"3.4.15"], @"请求体 IDEVersion");
    NSDictionary *proof = body[@"DeviceProof"];
    Say([proof[@"Timestamp"] integerValue] == ts, @"DeviceProof.Timestamp");
    Say([proof[@"Nonce"] isEqualToString:nonce], @"DeviceProof.Nonce");
    Say(TestVerifySig(payload, proof[@"Signature"]), @"DeviceProof.Signature 验签通过");
    NSDictionary *di = body[@"DeviceInfo"];
    Say([di[@"DeviceID"] isEqualToString:@"895471267129371"], @"DeviceInfo.DeviceID");
    Say([di[@"MachineID"] isEqualToString:@"machine64"], @"DeviceInfo.MachineID");
    Say([di[@"PlatformCode"] isEqualToString:@"IDE_PC"], @"DeviceInfo.PlatformCode=IDE_PC");
    Say([di[@"DeviceType"] isEqualToString:@"PC"], @"DeviceInfo.DeviceType=PC");
    Say([di[@"DevicePublicKey"] isEqualToString:kTestPubPEM], @"DeviceInfo.DevicePublicKey");
    Say([DeskTraeDeviceInfo(@"d", @"m", kTestPubPEM, @"v", YES)[@"PlatformCode"] isEqualToString:@"SOLO_PC"],
        @"SOLO 的 PlatformCode=SOLO_PC");

    // 4. 续期结果写进 auth：换 token/RT/时间戳，其余键保留
    double now = 1794000000;
    NSDictionary *auth = @{@"token": @"old", @"refreshToken": @"oldRT", @"userId": @"u1",
                           @"host": @"https://api.trae.cn", @"account": @{@"username": @"hujie"}};
    NSDictionary *result = @{@"Token": @"newTok", @"RefreshToken": @"newRT",
                             @"TokenExpireAt": @((now + 14 * 86400) * 1000),
                             @"RefreshExpireAt": @((now + 180 * 86400) * 1000),
                             @"TokenExpireDuration": @(14 * 86400 * 1000)};
    e = nil;
    NSDictionary *na = DeskTraeAuthByApplyingRenewResult(auth, result, now, &e);
    Say([na[@"token"] isEqualToString:@"newTok"], @"续期换上 newTok");
    Say([na[@"refreshToken"] isEqualToString:@"newRT"], @"续期换上 newRT（轮换）");
    Say([na[@"userId"] isEqualToString:@"u1"], @"续期保留 userId");
    Say([na[@"host"] isEqualToString:@"https://api.trae.cn"], @"续期保留 host");
    Say([na[@"account"][@"username"] isEqualToString:@"hujie"], @"续期保留 account");
    Say(fabs(TestISOToEpoch(na[@"expiredAt"]) - (now + 14 * 86400)) < 1.0, @"expiredAt = TokenExpireAt");
    Say(fabs(TestISOToEpoch(na[@"refreshExpiredAt"]) - (now + 180 * 86400)) < 1.0, @"refreshExpiredAt = RefreshExpireAt");
    Say(fabs(TestISOToEpoch(na[@"tokenReleaseAt"]) - now) < 1.0, @"tokenReleaseAt = now");
    // YLe 兜底：TokenExpireAt 已过期且给时长 → now+时长
    NSDictionary *result2 = @{@"Token": @"t2", @"RefreshToken": @"r2",
                              @"TokenExpireAt": @((now - 100) * 1000),
                              @"RefreshExpireAt": @((now + 180 * 86400) * 1000),
                              @"TokenExpireDuration": @(14 * 86400 * 1000)};
    NSDictionary *na2 = DeskTraeAuthByApplyingRenewResult(auth, result2, now, &e);
    Say(fabs(TestISOToEpoch(na2[@"expiredAt"]) - (now + 14 * 86400)) < 1.0, @"过期 TokenExpireAt 用 now+时长兜底");
    e = nil;
    Say(DeskTraeAuthByApplyingRenewResult(auth, @{@"Token": @"x"}, now, &e) == nil, @"缺字段的续期结果拒绝");

    // 5. 续期策略
    Say(!DeskTraeShouldAutoRenew(now + 4 * 86400, now, NO), @"剩 4 天不续（阈值 3 天）");
    Say(DeskTraeShouldAutoRenew(now + 2 * 86400, now, NO), @"剩 2 天续");
    Say(DeskTraeShouldAutoRenew(now - 100, now, NO), @"已过期也续（refreshToken 兜底）");
    Say(!DeskTraeShouldAutoRenew(now + 2 * 86400, now, YES), @"IDE 开着不续");
    Say(!DeskTraeShouldAutoRenew(0, now, NO), @"到期时间未知不续");

    // 6. refreshToken 判死错误码
    Say(DeskTraeRenewErrorIsFatal(@"20324"), @"20324 判死");
    Say(DeskTraeRenewErrorIsFatal(@"20401"), @"20401 判死");
    Say(!DeskTraeRenewErrorIsFatal(@"9074"), @"9074 不判死（设备校验，可重试）");
    Say(!DeskTraeRenewErrorIsFatal(nil), @"空错误码不判死");

    // 7. ClientID
    Say([DeskTraeClientID(nil, NULL) isEqualToString:@"ono9krqynydwx5"], @"ClientID 兜底 ono9krqynydwx5");
    NSDictionary *prod = @{@"nameShort": @"Trae CN", @"quality": @"stable",
                           @"iCubeApp": @{@"authConfig": @{@"TRAE": @{@"stable": @"CID123"}}}};
    Say([DeskTraeClientID(prod, NULL) isEqualToString:@"CID123"], @"ClientID 读 product.authConfig");
    BOOL solo = NO;
    NSDictionary *soloProd = @{@"nameShort": @"TRAE SOLO CN", @"quality": @"stable",
                               @"iCubeApp": @{@"authConfig": @{@"SOLO": @{@"stable": @"SOLO123"}}}};
    Say([DeskTraeClientID(soloProd, &solo) isEqualToString:@"SOLO123"] && solo, @"SOLO ClientID 走 SOLO 分支");

    // 8. 设备密钥对读取（合成 fixture）
    NSDictionary *pair = @{@"privateKeyPEM": kTestPrivPEM, @"publicKeyPEM": kTestPubPEM};
    NSString *pairEnc = DeskTraeEncryptStorageValue(
        [NSJSONSerialization dataWithJSONObject:pair options:0 error:NULL], NULL);
    NSDictionary *storage = @{@"iCubeAuthInfo://icube-dc:895471267129371": pairEnc};
    NSString *devId = nil;
    e = nil;
    NSDictionary *got = DeskTraeDeviceKeyPair(storage, &devId, &e);
    Say([got[@"privateKeyPEM"] isEqualToString:kTestPrivPEM], @"设备密钥对解出私钥");
    Say([got[@"publicKeyPEM"] isEqualToString:kTestPubPEM], @"设备密钥对解出公钥");
    Say([devId isEqualToString:@"895471267129371"], @"设备密钥对回 15 位设备号");

    // 9. 写回：只换 auth 信封，其余键保留，备份 0600，权限保留
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *tmp = NSTemporaryDirectory();
    NSString *sp = [tmp stringByAppendingPathComponent:@"trae_verify_storage.json"];
    NSString *bp = [tmp stringByAppendingPathComponent:@"trae_verify_backup.json"];
    [fm removeItemAtPath:sp error:NULL];
    [fm removeItemAtPath:bp error:NULL];
    NSDictionary *auth0 = @{@"token": @"oldTok", @"refreshToken": @"oldRT", @"userId": @"u1"};
    NSString *authEnc = DeskTraeEncryptStorageValue(
        [NSJSONSerialization dataWithJSONObject:auth0 options:0 error:NULL], NULL);
    NSDictionary *storage0 = @{@"iCubeAuthInfo://icube.cloudide": authEnc,
                               @"telemetry.machineId": @"m64", @"windowsState": @{@"x": @1}};
    [[NSJSONSerialization dataWithJSONObject:storage0 options:0 error:NULL] writeToFile:sp atomically:YES];
    [fm setAttributes:@{NSFilePosixPermissions: @0600} ofItemAtPath:sp error:NULL];
    NSDictionary *newAuth = @{@"token": @"newTok", @"refreshToken": @"newRT", @"userId": @"u1"};
    e = nil;
    Say(DeskTraeWriteBackRenew(sp, newAuth, bp, &e), @"写回 storage.json 成功");
    NSDictionary *after = LoadJSON(sp);
    Say([after[@"telemetry.machineId"] isEqualToString:@"m64"], @"写回保留 telemetry.machineId");
    Say(after[@"windowsState"] != nil, @"写回保留 windowsState");
    NSDictionary *authAfter = [NSJSONSerialization JSONObjectWithData:
        DeskTraeDecryptStorageValue(after[@"iCubeAuthInfo://icube.cloudide"], &e) options:0 error:NULL];
    Say([authAfter[@"token"] isEqualToString:@"newTok"], @"写回换了新 token");
    Say([authAfter[@"refreshToken"] isEqualToString:@"newRT"], @"写回换了新 refreshToken");
    Say([fm fileExistsAtPath:bp], @"写回备份存在");
    Say([[fm attributesOfItemAtPath:bp error:NULL][NSFilePosixPermissions] intValue] == 0600, @"备份权限 0600");
    Say([[fm attributesOfItemAtPath:sp error:NULL][NSFilePosixPermissions] intValue] == 0600, @"写回保留原文件权限");
    NSDictionary *backupAuth = [NSJSONSerialization JSONObjectWithData:
        DeskTraeDecryptStorageValue(LoadJSON(bp)[@"iCubeAuthInfo://icube.cloudide"], &e) options:0 error:NULL];
    Say([backupAuth[@"token"] isEqualToString:@"oldTok"], @"备份是写回前的旧登录态");
    [fm removeItemAtPath:sp error:NULL];
    [fm removeItemAtPath:bp error:NULL];
}

static void VerifyLongCatData(NSDictionary *json) {
    NSTimeInterval now = 1795673610.0; // 2026-11-26，固定时间避免日期漂移
    DeskLongCatSnapshot *s = [DeskLongCatSnapshot new];
    NSError *err = nil;
    Say(DeskLongCatApplySummary(s, json, now, &err), @"LongCat summary 能解析（%@）",
        err.localizedDescription ?: @"ok");
    Say(fabs(s.balance - 5081631.0) < 0.001, @"全部可用 = 当前包 81,631 + 待消耗包 5,000,000");
    Say(fabs(s.currentBalance - 81631.0) < 0.001, @"当前消耗包 81,631");
    Say(fabs(s.queuedBalance - 5000000.0) < 0.001, @"待消耗包 5,000,000");
    Say(s.packCount == 2 && s.phase == DeskLongCatPhaseReady && s.hasSession,
        @"两个有效资源包，阶段 Ready");
    Say(s.nearestExpiryAt > now, @"最近到期时间晚于快照时间");

    Say([DeskLongCatFormatTokens(5081631) isEqualToString:@"508.16万"], @"总量格式 508.16万");
    Say([DeskLongCatFormatTokens(5000000) isEqualToString:@"500万"], @"整万格式去掉尾零");
    Say([DeskLongCatFormatTokens(81631) isEqualToString:@"8.16万"], @"当前包格式 8.16万");
    Say([DeskLongCatFormatTokens(9999) isEqualToString:@"9,999"], @"万以下保留千分位");
    Say([DeskLongCatFormatTokens(-1) isEqualToString:@"—"], @"未知 Token 不印假 0");

    s.stale = YES;
    DeskLongCatSnapshot *restored = [DeskLongCatSnapshot snapshotWithDictionary:[s dictionaryRepresentation]];
    Say(restored.stale && fabs(restored.balance - 5081631.0) < 0.001,
        @"LongCat 快照往返保留旧数据标记与总量");

    NSDictionary *expired = @{
        @"code": @0,
        @"data": @{
            @"currentLot": @{@"remainingToken": @100, @"status": @"ACTIVE",
                             @"effectiveTime": @"2026-11-01 23:49:39",
                             @"expireTime": @"2026-11-25 23:49:39"},
            @"otherLots": @[@{@"remainingToken": @5000000, @"status": @"ACTIVE",
                              @"effectiveTime": @"2026-11-03 08:38:58",
                              @"expireTime": @"2026-12-03 08:38:58"}]
        }
    };
    DeskLongCatSnapshot *es = [DeskLongCatSnapshot new];
    Say(DeskLongCatApplySummary(es, expired, now, NULL), @"含过期包的 summary 仍可解析");
    Say(fabs(es.balance - 5000000.0) < 0.001 && es.currentBalance == 0 && es.packCount == 1,
        @"过期当前包被排除，总量只取有效待消耗包");

    DeskLongCatSnapshot *empty = [DeskLongCatSnapshot new];
    Say(DeskLongCatApplySummary(empty, @{@"code": @0, @"data": @{}}, now, NULL)
        && empty.balance == 0 && empty.packCount == 0 && empty.phase == DeskLongCatPhaseReady,
        @"空资源包是真实 0，不是未知");

    NSDictionary *invalidLots = @{
        @"code": @0,
        @"data": @{
            @"currentLot": @{@"remainingToken": @100, @"status": @"", @"expireTime": @"2026-12-01 23:49:39"},
            @"otherLots": @[
                @{@"remainingToken": @200, @"status": @"ACTIVE", @"effectiveTime": @"2026-11-01 00:00:00",
                  @"expireTime": @"not-a-date"},
                @{@"remainingToken": @300, @"status": @"EXPIRED", @"effectiveTime": @"2026-11-01 00:00:00",
                  @"expireTime": @"2026-12-03 08:38:58"},
                @{@"remainingToken": @400, @"status": @"ACTIVE", @"effectiveTime": @"2026-11-01 00:00:00",
                  @"expireTime": @"2026-12-03 08:38:58"}
            ]
        }
    };
    DeskLongCatSnapshot *invalid = [DeskLongCatSnapshot new];
    Say(DeskLongCatApplySummary(invalid, invalidLots, now, NULL)
        && invalid.balance == 400 && invalid.packCount == 1,
        @"空状态、坏日期和 EXPIRED 资源包都被排除");

    err = nil;
    Say(!DeskLongCatApplySummary(s, @{@"code": @401, @"msg": @"用户未登录"}, now, &err)
        && err.code == DeskCreditsErrorAuth, @"401 映射为登录失效");
    err = nil;
    Say(!DeskLongCatApplySummary(s, @{@"code": @0, @"data": [NSNull null]}, now, &err)
        && err != nil, @"data=null 走正常错误而不是崩溃");

    s.hasSession = YES;
    s.lastSyncAt = 1000;
    s.phase = DeskLongCatPhaseReady;
    Say(!DeskLongCatShouldRefresh(s, 1899) && DeskLongCatShouldRefresh(s, 1900),
        @"刷新边界 899 秒不刷、900 秒刷");
    s.hasSession = NO;
    Say(!DeskLongCatShouldRefresh(s, 1900), @"没有会话不请求额度接口");

    NSHTTPCookie *good = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieDomain: @".longcat.chat", NSHTTPCookieName: @"session",
        NSHTTPCookieValue: @"test-value", NSHTTPCookiePath: @"/"
    }];
    NSHTTPCookie *sso = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieDomain: @".meituan.com", NSHTTPCookieName: @"sso",
        NSHTTPCookieValue: @"test-sso", NSHTTPCookiePath: @"/"
    }];
    NSHTTPCookie *evil = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieDomain: @"longcat.chat.evil.com", NSHTTPCookieName: @"evil",
        NSHTTPCookieValue: @"bad", NSHTTPCookiePath: @"/"
    }];
    Say(DeskLongCatCookieAllowed(good) && DeskLongCatCookieAllowed(sso), @"LongCat 与本次 SSO 域 Cookie 允许");
    Say(!DeskLongCatCookieAllowed(evil), @"拒绝 longcat.chat.evil.com 伪装域");
    NSData *archive = DeskLongCatArchiveCookies(@[good, sso, evil]);
    NSArray<NSHTTPCookie *> *restoredCookies = DeskLongCatRestoreCookies(archive);
    Say(restoredCookies.count == 1 && [restoredCookies.firstObject.value isEqualToString:@"test-value"],
        @"Cookie 归档只保留 LongCat API 域并可往返");

    NSDate *expires = [NSDate dateWithTimeIntervalSince1970:now + 86400];
    NSHTTPCookie *persistent = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieDomain: @".longcat.chat", NSHTTPCookieName: @"persistent",
        NSHTTPCookieValue: @"persistent-value", NSHTTPCookiePath: @"/",
        NSHTTPCookieExpires: expires
    }];
    NSArray<NSHTTPCookie *> *persistentRestored = DeskLongCatRestoreCookies(
        DeskLongCatArchiveCookies(@[persistent]));
    Say(persistentRestored.count == 1
        && fabs([persistentRestored.firstObject.expiresDate timeIntervalSince1970]
                - [expires timeIntervalSince1970]) < 1.0,
        @"持久 Cookie 过期时间序列化后可往返");

    NSURLRequest *request = DeskLongCatSummaryRequest(@[good, sso]);
    Say([request.URL.absoluteString isEqualToString:
         @"https://longcat.chat/api/pay/quota/metering/token-packs/summary"]
        && [request.HTTPMethod isEqualToString:@"POST"], @"summary 请求地址与方法只读");
    Say([[request valueForHTTPHeaderField:@"Content-Type"] isEqualToString:@"application/json"],
        @"summary 请求 Content-Type JSON");
    Say([[NSString stringWithFormat:@"%@", [[NSString alloc] initWithData:request.HTTPBody
                                                                  encoding:NSUTF8StringEncoding]]
         isEqualToString:@"{}"], @"summary 请求体固定 {}");
    Say([[request valueForHTTPHeaderField:@"Cookie"] containsString:@"session=test-value"]
        && ![[request valueForHTTPHeaderField:@"Cookie"] containsString:@"sso=test-sso"],
        @"API 请求只携带 LongCat 域 Cookie，不发送 SSO Cookie");
}

// LongCat 汇总 fixture：按相对当前时间构造，避免 mock 里的固定日期漂移进「今日到期」窗口。
// 两个包都放在 72h 之外，槽状态因此保持「正常态」（Ready / 全部可用 / 最近到期 MM-dd）。
static NSDictionary *LongCatRelativeJSON(NSTimeInterval now) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *eff = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:now - 86400]];
    NSString *e1 = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:now + 30 * 86400]];
    NSString *e2 = [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:now + 45 * 86400]];
    return @{@"code": @0, @"data": @{
        @"currentLot": @{@"remainingToken": @81631, @"status": @"ACTIVE",
                         @"effectiveTime": eff, @"expireTime": e1},
        @"otherLots": @[@{@"remainingToken": @5000000, @"status": @"ACTIVE",
                          @"effectiveTime": eff, @"expireTime": e2}]}};
}

// 底栏「最近到期 MM-dd」的期望值（与 credits.m 的 LongCatExpiryText 同格式同时区）
static NSString *LongCatExpectedFooter(NSTimeInterval expiry) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
    f.dateFormat = @"MM-dd";
    return [NSString stringWithFormat:@"最近到期 %@",
            [f stringFromDate:[NSDate dateWithTimeIntervalSince1970:expiry]]];
}

static void VerifyLongCatProvider(NSDictionary *longCatJSON) {
    NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"longcat-verify-%u", arc4random()]];
    NSString *service = [NSString stringWithFormat:@"com.hujie.deskboard.longcat.verify.%u", arc4random()];
    NSHTTPCookie *keyCookie = [NSHTTPCookie cookieWithProperties:@{
        NSHTTPCookieDomain: @".longcat.chat", NSHTTPCookieName: @"verify-session",
        NSHTTPCookieValue: @"verify-value", NSHTTPCookiePath: @"/"
    }];
    NSError *keyError = nil;
    Say(DeskLongCatSaveCookies(@[keyCookie], service, &keyError), @"LongCat Cookie 可写入 Keychain（%@）",
        keyError.localizedDescription ?: @"ok");
    NSArray<NSHTTPCookie *> *keyLoaded = DeskLongCatLoadCookies(service);
    Say(keyLoaded.count == 1 && [keyLoaded.firstObject.value isEqualToString:@"verify-value"],
        @"LongCat Cookie 可从 Keychain 读回");
    Say(DeskLongCatDeleteCookies(service, &keyError) && DeskLongCatLoadCookies(service).count == 0,
        @"LongCat Cookie 可从 Keychain 删除");
    NSFileManager *fm = [NSFileManager defaultManager];
    [fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
    NSString *statePath = [directory stringByAppendingPathComponent:@"longcat.json"];
    NSDictionary *cached = @{
        @"version": @1,
        @"snapshot": @{
            @"phase": @(DeskLongCatPhaseReady), @"hasSession": @YES,
            @"balance": @5081631, @"currentBalance": @81631, @"queuedBalance": @5000000,
            @"packCount": @2, @"lastSyncAt": @1795673610
        }
    };
    [[NSJSONSerialization dataWithJSONObject:cached options:0 error:NULL]
        writeToFile:statePath atomically:YES];
    [fm setAttributes:@{NSFilePosixPermissions: @0644} ofItemAtPath:statePath error:NULL];

    DeskLongCatCredits *provider = [[DeskLongCatCredits alloc] initWithDirectory:directory
                                                               keychainService:service];
    Say(![provider load] && !provider.hasSession, @"没有 Keychain 会话时 load 返回未登录");
    Say(provider.snapshot.phase == DeskLongCatPhaseNeedsAuth && provider.snapshot.balance < 0,
        @"无会话时不泄露旧账号缓存余额");
    NSDictionary *attrs = [fm attributesOfItemAtPath:statePath error:NULL];
    Say(([attrs[NSFilePosixPermissions] integerValue] & 0777) == 0600,
        @"LongCat 快照文件重写为 0600");
    NSData *raw = [NSData dataWithContentsOfFile:statePath];
    NSString *text = [[NSString alloc] initWithData:raw encoding:NSUTF8StringEncoding];
    Say(text.length > 0 && ![text containsString:@"Cookie"] && ![text containsString:@"session"],
        @"LongCat 快照文件不含 Cookie 字段");

    dispatch_semaphore_t opened = dispatch_semaphore_create(0);
    dispatch_semaphore_t finished = dispatch_semaphore_create(0);
    __block NSString *openedURL = nil;
    __block BOOL authCompletion = NO;
    [provider beginAuthorizationWithURLHandler:^(NSString *url) {
        openedURL = url;
        dispatch_semaphore_signal(opened);
    } completion:^(BOOL ok, NSError *error) {
        (void)ok; (void)error;
        authCompletion = YES;
        dispatch_semaphore_signal(finished);
    }];
    long openedWait = dispatch_semaphore_wait(opened, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    Say(openedWait == 0 && [openedURL isEqualToString:@"https://longcat.chat/platform/usage?tab=token"],
        @"LongCat 登录入口打开用量页");
    Say(provider.snapshot.authorizing, @"等待网页登录时快照标记 authorizing");
    [provider cancelAuthorization];
    long finishedWait = dispatch_semaphore_wait(finished, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    Say(finishedWait == 0 && authCompletion && !provider.snapshot.authorizing,
        @"取消网页登录后结束等待并恢复未登录");
    NSError *clearError = nil;
    Say([provider clearCredentials:&clearError], @"清理 LongCat 凭据接口可用（%@）",
        clearError.localizedDescription ?: @"ok");

    NSString *loginService = [NSString stringWithFormat:@"com.hujie.deskboard.longcat.login.%u", arc4random()];
    DeskLongCatCredits *loginProvider = [[DeskLongCatCredits alloc] initWithDirectory:directory
        keychainService:loginService requestBlock:^NSDictionary *(NSURLRequest *request, NSError **error) {
            (void)request; (void)error;
            return longCatJSON;
        }];
    dispatch_semaphore_t loginOpened = dispatch_semaphore_create(0);
    dispatch_semaphore_t loginDone = dispatch_semaphore_create(0);
    __block BOOL loginOK = NO;
    [loginProvider beginAuthorizationWithURLHandler:^(NSString *url) {
        (void)url;
        dispatch_semaphore_signal(loginOpened);
    } completion:^(BOOL ok, NSError *error) {
        (void)ok; (void)error;
    }];
    dispatch_semaphore_wait(loginOpened, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    [loginProvider completeAuthorizationWithCookies:@[keyCookie] completion:^(BOOL ok, NSError *error) {
        loginOK = ok;
        if (!ok) fprintf(stderr, "LongCat 测试登录失败：%s\n", error.localizedDescription.UTF8String);
        dispatch_semaphore_signal(loginDone);
    }];
    dispatch_semaphore_wait(loginDone, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    Say(loginOK && loginProvider.snapshot.phase == DeskLongCatPhaseReady
        && fabs(loginProvider.snapshot.balance - 5081631.0) < 0.001,
        @"网页登录验证成功立即发布全部可用快照");
    Say(DeskLongCatLoadCookies(loginService).count == 1, @"登录成功会话写入 Keychain");
    DeskLongCatDeleteCookies(loginService, NULL);

    NSString *authService = [NSString stringWithFormat:@"com.hujie.deskboard.longcat.auth401.%u", arc4random()];
    DeskLongCatSaveCookies(@[keyCookie], authService, NULL);
    DeskLongCatCredits *authProvider = [[DeskLongCatCredits alloc] initWithDirectory:directory
        keychainService:authService requestBlock:^NSDictionary *(NSURLRequest *request, NSError **error) {
            (void)request;
            if (error) *error = [NSError errorWithDomain:DeskCreditsErrorDomain
                code:DeskCreditsErrorAuth userInfo:@{NSLocalizedDescriptionKey: @"用户未登录"}];
            return nil;
        }];
    [authProvider load];
    dispatch_semaphore_t authChanged = dispatch_semaphore_create(0);
    authProvider.onChange = ^(DeskLongCatSnapshot *snapshot) {
        if (snapshot.phase == DeskLongCatPhaseNeedsAuth) dispatch_semaphore_signal(authChanged);
    };
    [authProvider refreshAsync];
    dispatch_semaphore_wait(authChanged, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    Say(!authProvider.hasSession && authProvider.snapshot.balance < 0
        && DeskLongCatLoadCookies(authService).count == 0,
        @"刷新 401 清会话与 Keychain，不显示旧余额");
    DeskLongCatDeleteCookies(authService, NULL);

    NSString *staleService = [NSString stringWithFormat:@"com.hujie.deskboard.longcat.stale.%u", arc4random()];
    DeskLongCatSaveCookies(@[keyCookie], staleService, NULL);
    NSDictionary *staleStore = @{@"version": @1, @"snapshot": @{
        @"phase": @(DeskLongCatPhaseReady), @"hasSession": @YES,
        @"balance": @5081631, @"currentBalance": @81631, @"queuedBalance": @5000000,
        @"packCount": @2, @"lastSyncAt": @1000
    }};
    [[NSJSONSerialization dataWithJSONObject:staleStore options:0 error:NULL]
        writeToFile:statePath atomically:YES];
    DeskLongCatCredits *staleProvider = [[DeskLongCatCredits alloc] initWithDirectory:directory
        keychainService:staleService requestBlock:^NSDictionary *(NSURLRequest *request, NSError **error) {
            (void)request;
            if (error) *error = [NSError errorWithDomain:DeskCreditsErrorDomain
                code:DeskCreditsErrorNetwork userInfo:@{NSLocalizedDescriptionKey: @"网络不可用"}];
            return nil;
        }];
    [staleProvider load];
    dispatch_semaphore_t staleChanged = dispatch_semaphore_create(0);
    staleProvider.onChange = ^(DeskLongCatSnapshot *snapshot) {
        if (snapshot.phase == DeskLongCatPhaseError) dispatch_semaphore_signal(staleChanged);
    };
    [staleProvider refreshAsync];
    dispatch_semaphore_wait(staleChanged, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    Say(staleProvider.hasSession && staleProvider.snapshot.phase == DeskLongCatPhaseError
        && staleProvider.snapshot.stale && fabs(staleProvider.snapshot.balance - 5081631.0) < 0.001
        && DeskLongCatLoadCookies(staleService).count == 1,
        @"断网保留会话、旧余额与 Keychain，并标记旧数据");
    DeskLongCatDeleteCookies(staleService, NULL);

    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: service
    };
    SecItemDelete((__bridge CFDictionaryRef)query);
    [fm removeItemAtPath:directory error:NULL];

    DeskLongCatLoginWindow *login = [[DeskLongCatLoginWindow alloc]
        initWithURL:[NSURL URLWithString:@"https://longcat.chat/platform/usage?tab=token"]
             onCookies:nil onCancel:nil];
    Say(login.window != nil && [login.window.title containsString:@"LongCat"], @"LongCat 登录窗口能创建");
    NSView *toolbar = login.window.contentView.subviews.firstObject;
    NSButton *completeButton = [login valueForKey:@"completeButton"];
    Say(toolbar && NSContainsRect(toolbar.bounds, completeButton.frame),
        @"完成登录按钮位于工具栏内并且可见");
    [login showError:@"测试错误"];
    Say([login.message isEqualToString:@"测试错误"], @"登录验证失败会显示可读错误");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSString *root = argc > 1 ? @(argv[1]) : @".";
        NSString *mock = [root stringByAppendingPathComponent:@"mock"];
        NSDictionary *statusJSON = LoadJSON([mock stringByAppendingPathComponent:@"credits_status.json"]);
        NSDictionary *balanceJSON = LoadJSON([mock stringByAppendingPathComponent:@"credits_balance.json"]);
        NSDictionary *claimJSON = LoadJSON([mock stringByAppendingPathComponent:@"credits_claim.json"]);
        NSDictionary *alreadyJSON = LoadJSON([mock stringByAppendingPathComponent:@"credits_claim_already.json"]);
        NSDictionary *longCatJSON = LoadJSON([mock stringByAppendingPathComponent:@"longcat_summary.json"]);
        if (!statusJSON || !balanceJSON || !claimJSON || !alreadyJSON || !longCatJSON) {
            fprintf(stderr, "读不到 mock/credits_*.json（根目录 %s）\n", root.UTF8String);
            return 2;
        }
        NSApplicationLoad();

        VerifyLongCatData(longCatJSON);
        // Provider 走真实挂钟解析，用相对时间 fixture，避免 mock 的固定到期日过期后基线塌掉。
        VerifyLongCatProvider(LongCatRelativeJSON([NSDate date].timeIntervalSince1970));

        // —— 状态解析：今天第 4 天已签，明日 +400 ——
        DeskCreditsSnapshot *base = [DeskCreditsSnapshot new];
        base.authorized = YES;
        NSError *err = nil;
        DeskCreditsSnapshot *s = DeskCreditsSnapshotByApplyingStatus(base, statusJSON, &err);
        Say(s != nil, @"签到状态能解析（%@）", err.localizedDescription ?: @"ok");
        Say(s.days.count == 7, @"一周 7 天（实际 %lu）", (unsigned long)s.days.count);
        Say(s.hasToday && s.todayDayNo == 4, @"is_today 指向第 4 天（实际 %ld）", (long)s.todayDayNo);
        Say(s.todayChecked, @"今天状态=已领");
        Say(fabs(s.todayPoints - 1000.0) < 0.001, @"今天实得 1,000（实际 %.1f）", s.todayPoints);
        Say(fabs([s nextReward] - 400.0) < 0.001, @"下一格 +400（实际 %.1f）", [s nextReward]);
        Say([s cycleLength] == 7, @"本轮长度 7");
        Say(s.phase == DeskCreditsPhaseCheckedIn, @"阶段=已签");
        Say(fabs(s.days[1].bonusPoints - 1024.0) < 0.001, @"第 2 天的奖励分 1,024 没丢");

        NSError *be = nil;
        BOOL balanceOK = DeskCreditsApplyMembership(s, balanceJSON, &be);
        Say(balanceOK, @"余额能解析（%@）", be.localizedDescription ?: @"ok");
        Say(fabs(s.balance - 14816.862) < 0.001, @"余额 14,816.862（实际 %.3f）", s.balance);
        Say([s.planTier isEqualToString:@"Explore"], @"套餐档位 Explore（实际 %@）", s.planTier);

        // —— 数字 / 文案口径 ——
        Say([DeskCreditsFormatPoints(-1) isEqualToString:@"—"], @"未知余额印 —，不印假 0");
        Say([DeskCreditsFormatPoints(1500) isEqualToString:@"1,500"], @"千分位分组");
        Say([DeskCreditsFormatSignedPoints(1000) isEqualToString:@"+1,000"], @"带符号 +1,000");
        Say([DeskCreditsStatusText(s) isEqualToString:@"已签 +1,000"], @"状态文案：已签 +1,000");
        Say([DeskCreditsCycleText(s) isEqualToString:@"本轮 4/7"], @"轮次文案：本轮 4/7");
        Say([DeskCreditsNextText(s) isEqualToString:@"明日 +400 · 00:00"], @"明日文案：明日 +400 · 00:00");

        // —— UTC+8 日界 / 10:05 统一自动签到窗口 ——
        Say([DeskCreditsDayKey(1793030399) isEqualToString:@"2026-10-26"],
            @"UTC 15:59:59 = 北京 23:59:59，仍是 10-26");
        Say([DeskCreditsDayKey(1793030400) isEqualToString:@"2026-10-27"],
            @"UTC 16:00:00 = 北京 00:00，翻到 10-27");
        Say(!DeskCreditsAutoClaimWindowOpen(1793066699), @"北京 10:04:59 还不自动领");
        Say(DeskCreditsAutoClaimWindowOpen(1793066700), @"北京 10:05:00 才自动领");
        Say(!DeskCreditsAutoClaimWindowOpen(1793030700), @"旧的 00:05 不再自动领");
        Say(DeskCreditsHourOfDay(1793066700) == 10, @"北京 10:05 的小时数是 10");
        Say(DeskCreditsHourlyCheckDue(1793066700, -1), @"10:05 到点做补签检查");
        Say(!DeskCreditsHourlyCheckDue(1793066760, 10), @"10:06 同一小时不重复检查");
        Say(!DeskCreditsHourlyCheckDue(1793070240, 10), @"11:04 还不到 :05");
        Say(DeskCreditsHourlyCheckDue(1793070300, 10), @"11:05 下一小时再检查");

        // —— PKCE S256 已知向量 ——
        Say([DeskCreditsPKCEChallenge(@"abc") isEqualToString:@"ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0"],
            @"PKCE S256 已知向量");
        NSString *verifier = DeskCreditsPKCEVerifier();
        Say(verifier.length >= 43 && verifier.length <= 128, @"PKCE verifier 长度合法");

        // —— 领取返回 ——
        DeskCreditsClaimResult *cr = DeskCreditsClaimResultFromResponse(claimJSON, NULL);
        Say(cr.outcome == DeskCreditsClaimOutcomeClaimed && fabs(cr.points - 400) < 0.001
            && cr.dayNo == 5, @"claim_result=1 → 签到成功 +400（第 5 天）");
        DeskCreditsClaimResult *ar = DeskCreditsClaimResultFromResponse(alreadyJSON, NULL);
        Say(ar.outcome == DeskCreditsClaimOutcomeAlready, @"claim_result=2 → 今日已领");
        NSDictionary *bad = @{@"base_resp": @{@"status_code": @1, @"status_msg": @"bad"}};
        NSError *badErr = nil;
        DeskCreditsClaimResult *br = DeskCreditsClaimResultFromResponse(bad, &badErr);
        Say(br.outcome == DeskCreditsClaimOutcomeFailed && badErr != nil,
            @"base_resp 非 0 → 领取失败且带错误");

        // —— NSNull 字段：API/落盘 JSON 是外部边界，null 按缺省处理，不许崩 ——
        {
            NSDictionary *nullDay = @{ @"day_no": [NSNull null], @"status": [NSNull null],
                                       @"points": [NSNull null], @"is_today": [NSNull null] };
            DeskCreditsDay *nd = [[DeskCreditsDay alloc] initWithDictionary:nullDay];
            Say(nd && nd.dayNo == 0 && nd.points == -1 && !nd.isToday,
                @"日历字段全是 NSNull：按缺省解析不崩");
            NSDictionary *nullSnap = @{ @"phase": [NSNull null], @"hasStatus": [NSNull null],
                                        @"hasToday": [NSNull null], @"todayDayNo": [NSNull null],
                                        @"todayChecked": [NSNull null], @"stale": [NSNull null],
                                        @"claimFailed": [NSNull null], @"days": [NSNull null] };
            DeskCreditsSnapshot *ns = [DeskCreditsSnapshot snapshotWithDictionary:nullSnap];
            Say(ns && ns.phase == DeskCreditsPhaseUnknown && !ns.hasStatus && !ns.stale
                && ns.days.count == 0,
                @"落盘快照全是 NSNull：按缺省读回不崩");
            NSDictionary *nullBase = @{ @"base_resp": @{ @"status_code": [NSNull null] } };
            NSError *nerr = nil;
            DeskCreditsSnapshot *nbase = DeskCreditsSnapshotByApplyingStatus([DeskCreditsSnapshot new],
                                                                             nullBase, &nerr);
            Say(nbase == nil && nerr != nil,
                @"base_resp.status_code=NSNull：走正常报错而不是崩");
            NSDictionary *nullClaim = @{ @"data": @{ @"day_no": [NSNull null],
                                                     @"claim_result": [NSNull null],
                                                     @"points": [NSNull null] } };
            DeskCreditsClaimResult *ncr = DeskCreditsClaimResultFromResponse(nullClaim, NULL);
            Say(ncr.outcome == DeskCreditsClaimOutcomeFailed,
                @"领取返回全是 NSNull：按失败处理不崩");
            // 凭据文件混 NSNull：load 读 needsAuth/expiresAtMs 不许崩
            NSString *ndir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                              [NSString stringWithFormat:@"deskboard-credits-null-%u", arc4random()]];
            DeskCreditsProvider *np = [[DeskCreditsProvider alloc] initWithDirectory:ndir];
            [np writeAuthFileForVerify:@{ @"accessToken": @"x", @"refreshToken": @"y",
                                          @"needsAuth": [NSNull null], @"expiresAtMs": [NSNull null],
                                          @"generation": [NSNull null] }];
            [np load];
            Say(np.snapshot != nil && !np.snapshot.needsAuth,
                @"凭据文件混 NSNull：load 不崩、needsAuth 按 NO");
            [[NSFileManager defaultManager] removeItemAtPath:ndir error:NULL];
        }

        // —— 快照落盘再读回 ——
        DeskCreditsSnapshot *restored = [DeskCreditsSnapshot snapshotWithDictionary:[s dictionaryRepresentation]];
        Say(restored.days.count == 7 && restored.todayDayNo == 4
            && restored.todayChecked && fabs(restored.balance - 14816.862) < 0.001,
            @"快照落盘再读回：4/7 已签、余额不丢");

        // —— 当前中心：MiniMax 已签 + 三个真实接入方式占位 ——
        DeskCreditsCenterSnapshot *current = [DeskCreditsCenterSnapshot centerWithMiniMax:s];
        Say(current.slots.count == 5, @"中心 5 个槽（实际 %lu）", (unsigned long)current.slots.count);
        Say(current.connectedCount == 1 && current.doneCount == 1
            && current.pendingCount == 0 && current.errorCount == 1,
            @"当前 1 已接入 / 1 已办 / 0 待办 / LongCat 1 未登录");
        Say(current.oldestSyncAt > 0, @"最旧同步时间有值");
        DeskCreditsSlot *mm = [current slotForPlatform:DeskCreditsPlatformMiniMax];
        Say(mm.kind == DeskCreditsSlotKindSigned && mm.visual == DeskCreditsVisualCycle,
            @"MiniMax 槽：已签 + 轮次点");
        Say(fabs(mm.balance - 14816.862) < 0.001 && [mm.unit isEqualToString:@"积分"],
            @"MiniMax 余额 14,816.862 积分");
        Say([mm.planLine containsString:@"EXPLORE"] && [mm.planLine containsString:@"独立 OAuth"],
            @"MiniMax 副行写独立 OAuth（%@）", mm.planLine);
        Say([mm.statusText isEqualToString:@"已签 +1,000"], @"MiniMax 状态：已签 +1,000");
        Say([mm.footerText isEqualToString:@"本轮 4/7 · 明日 +400"],
            @"MiniMax 底部：本轮 4/7 · 明日 +400（实际 %@）", mm.footerText);
        Say(mm.cycleStates.count == 7 && mm.cycleStates[0].integerValue == 1
            && mm.cycleStates[1].integerValue == 1 && mm.cycleStates[2].integerValue == 1
            && mm.cycleStates[3].integerValue == 2,
            @"MiniMax 轮次点：1–3 已签，第 4 天是今天");
        Say(mm.cycleStates[4].integerValue == 0 && mm.cycleStates[6].integerValue == 0,
            @"MiniMax 轮次点：5–7 未签");
        Say(mm.cycleBonuses[1].boolValue, @"MiniMax 第 2 天奖励点还在");

        DeskCreditsSlot *trae = [current slotForPlatform:DeskCreditsPlatformTrae];
        Say(trae.kind == DeskCreditsSlotKindUnconnected && trae.visual == DeskCreditsVisualLoginLife,
            @"Trae 占位：未接入 + 登录态条");
        Say([trae.planLine containsString:@"storage.json"]
            && [trae.planLine containsString:@"自动续期"],
            @"Trae 占位写明本机 storage.json + 自动续期（%@）", trae.planLine);
        Say([trae.statusText isEqualToString:@"每日签到"]
            && [trae.footerText isEqualToString:@"待导入登录态"],
            @"Trae 占位：每日签到 / 待导入登录态");
        Say([trae.authActionTitle containsString:@"从本机导入"], @"Trae 菜单动作是从本机导入");

        // —— Trae 真接入：storage.json 解密 / 状态 / 余额 / 槽位 ——
        {
            NSDictionary *ts = LoadJSON([mock stringByAppendingPathComponent:@"trae_storage.json"]);
            NSDictionary *pending = LoadJSON([mock stringByAppendingPathComponent:@"trae_status_pending.json"]);
            NSDictionary *checked = LoadJSON([mock stringByAppendingPathComponent:@"trae_status_checked.json"]);
            NSDictionary *tbal = LoadJSON([mock stringByAppendingPathComponent:@"trae_balance.json"]);
            NSDictionary *tclaim = LoadJSON([mock stringByAppendingPathComponent:@"trae_claim.json"]);
            NSDictionary *tdev = LoadJSON([mock stringByAppendingPathComponent:@"trae_claim_device.json"]);
            Say(ts && pending && checked && tbal && tclaim && tdev, @"Trae mock 文件齐全");

            NSError *te = nil;
            NSDictionary *creds = DeskTraeStorageCredentials(ts, &te);
            Say(creds != nil, @"Trae storage.json 能解密（%@）", te.localizedDescription ?: @"ok");
            Say([creds[@"uid"] isEqualToString:@"424242"], @"Trae uid 解析（%@）", creds[@"uid"]);
            Say([creds[@"nickname"] isEqualToString:@"tester"], @"Trae 昵称解析（%@）", creds[@"nickname"]);
            Say([creds[@"deviceId"] isEqualToString:@"424242424242424"],
                @"Trae 设备号从 storage.json 键名解析（%@）", creds[@"deviceId"]);
            Say([creds[@"planTier"] isEqualToString:@"Free"], @"Trae 套餐从 iCubeServerData 解析");
            Say([creds[@"token"] length] > 20, @"Trae token 解出且非空");

            // 合成的坏密文必须红，不能把“解不开”当成空登录态混过去
            NSError *badErr = nil;
            NSData *bad = DeskTraeDecryptStorageValue(@"dGMFEAAAdeadbeef", &badErr);
            Say(bad == nil && badErr != nil, @"Trae 坏密文解不开且报错");

            NSString *statePath = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"trae-verify-%u.json", arc4random()]];
            NSString *storagePath = [mock stringByAppendingPathComponent:@"trae_storage.json"];
            DeskTraeCredits *prov = [[DeskTraeCredits alloc] initWithStoragePath:storagePath
                                                                       statePath:statePath];
            Say([prov load], @"Trae provider 读到登录态");
            Say(prov.snapshot.connected && prov.snapshot.tokenExpiresAt > 0,
                @"Trae 快照：已连接 + 令牌到期时间");

            NSError *ie = nil;
            Say([prov ingestStatusForVerify:pending error:&ie],
                @"Trae 待签状态能解析（%@）", ie.localizedDescription ?: @"ok");
            Say(!prov.snapshot.checkedIn && prov.snapshot.enabled
                && fabs(prov.snapshot.todayCredits - 100) < 0.001
                && fabs(prov.snapshot.extraCredits - 100) < 0.001,
                @"Trae 状态：待签 · +100 · 额外 +100");
            Say([prov ingestBalanceForVerify:tbal error:&ie], @"Trae 余额能解析");
            Say(fabs(prov.snapshot.balance - 3382.69) < 0.01,
                @"Trae 余额 = 总计 3400 - 已用 17.31（实际 %.2f）", prov.snapshot.balance);

            DeskCreditsCenterSnapshot *tc =
                [DeskCreditsCenterSnapshot centerWithMiniMax:s trae:prov.snapshot qoder:nil workbuddy:nil];
            Say(tc.connectedCount == 2, @"接上 Trae 后 2/5 已接入（实际 %ld）",
                (long)tc.connectedCount);
            DeskCreditsSlot *tslot = [tc slotForPlatform:DeskCreditsPlatformTrae];
            Say(tslot.connected && tslot.kind == DeskCreditsSlotKindPending,
                @"Trae 槽：已接入 · 待签");
            Say([tslot.statusText isEqualToString:@"待签 +100"],
                @"Trae 槽状态：待签 +100（实际 %@）", tslot.statusText);
            Say([tslot.planLine containsString:@"Free"]
                && [tslot.planLine containsString:@"本机登录态"],
                @"Trae 副行 Free · 本机登录态（%@）", tslot.planLine);
            Say([tslot.footerText containsString:@"登录态"], @"Trae 底部有登录态天数（%@）",
                tslot.footerText);
            Say(fabs(tslot.balance - 3382.69) < 0.01, @"Trae 槽显示余额");
            Say(tslot.visual == DeskCreditsVisualLoginLife && tslot.loginTotalDays > 0,
                @"Trae 槽视觉：登录态条");

            DeskCreditsView *tview = [[DeskCreditsView alloc] initWithFrame:
                                      NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [tview updateCenter:tc];
            NSString *tip = [tview tooltipTextForVerify];
            Say([tip containsString:@"Trae · 待签 +100"], @"Trae 悬停：状态词（%@）",
                [tip containsString:@"Trae · 待签 +100"] ? @"ok" : tip);
            Say([tip containsString:@"令牌到期"], @"Trae 悬停：令牌到期日");
            Say([tip containsString:@"剩余 3,383"], @"Trae 悬停：剩余积分（四舍五入到整数）");
            Say([tip containsString:@"自动续期"], @"Trae 悬停：写明自动续期");

            [prov ingestStatusForVerify:checked error:NULL];
            DeskCreditsSlot *tsigned = [[DeskCreditsCenterSnapshot centerWithMiniMax:s
                                                                               trae:prov.snapshot
                                                                              qoder:nil
                                                                          workbuddy:nil]
                                        slotForPlatform:DeskCreditsPlatformTrae];
            Say(tsigned.kind == DeskCreditsSlotKindSigned
                && [tsigned.statusText containsString:@"已签"],
                @"Trae 已签槽位（%@）", tsigned.statusText);

            DeskTraeCredits *empty = [[DeskTraeCredits alloc]
                initWithStoragePath:@"/nonexistent/storage.json" statePath:statePath];
            [empty load];
            DeskCreditsSlot *eslot = [[DeskCreditsCenterSnapshot centerWithMiniMax:s
                                                                             trae:empty.snapshot
                                                                            qoder:nil
                                                                        workbuddy:nil]
                                      slotForPlatform:DeskCreditsPlatformTrae];
            Say(eslot.kind == DeskCreditsSlotKindNeedsAuth
                && [eslot.statusText containsString:@"未找到登录态"],
                @"Trae 没有登录态时提示未找到（%@）", eslot.statusText);

            DeskCreditsClaimResult *okClaim = DeskTraeClaimResultFromResponse(tclaim);
            Say(okClaim.outcome == DeskCreditsClaimOutcomeClaimed, @"Trae claim code=0 → 成功");
            DeskCreditsClaimResult *devClaim = DeskTraeClaimResultFromResponse(tdev);
            Say(devClaim.outcome == DeskCreditsClaimOutcomeFailed
                && [devClaim.message containsString:@"9074"]
                && [devClaim.message containsString:@"设备校验"],
                @"Trae claim 9074 → 失败并指出设备校验（%@）", devClaim.message);
            DeskCreditsClaimResult *alreadyClaim =
                DeskTraeClaimResultFromResponse(@{@"code": @9006, @"message": @"今日已签到"});
            Say(alreadyClaim.outcome == DeskCreditsClaimOutcomeAlready, @"Trae 已签响应 → 已签");

            // 自动签到窗口：取一条干净的 pending 快照，只改时间/状态
            DeskTraeSnapshot *autoS = [prov.snapshot copy];
            autoS.connected = YES;
            autoS.hasStatus = YES;
            autoS.enabled = YES;
            autoS.checkedIn = NO;
            autoS.claiming = NO;
            autoS.phase = DeskTraePhaseReady;
            Say(DeskTraeShouldAutoClaim(autoS, 1793066700), @"北京 10:05:00 → 自动领");
            Say(!DeskTraeShouldAutoClaim(autoS, 1793066699), @"北京 10:04:59 → 还不领");
            autoS.checkedIn = YES;
            Say(!DeskTraeShouldAutoClaim(autoS, 1793066700), @"今日已签 → 不再领");
            autoS.checkedIn = NO;
            autoS.enabled = NO;
            Say(!DeskTraeShouldAutoClaim(autoS, 1793066700), @"活动关闭 → 不领");
            autoS.enabled = YES;
            autoS.connected = NO;
            Say(!DeskTraeShouldAutoClaim(autoS, 1793066700), @"没有登录态 → 不领");
            [[NSFileManager defaultManager] removeItemAtPath:statePath error:NULL];
        }


        // —— Qoder 真接入：PT 链路解析 / 额度 / 活动 / 槽位 ——
        {
            NSDictionary *qu = LoadJSON([mock stringByAppendingPathComponent:@"qoder_userinfo.json"]);
            NSDictionary *qq = LoadJSON([mock stringByAppendingPathComponent:@"qoder_quota.json"]);
            NSDictionary *qc = LoadJSON([mock stringByAppendingPathComponent:@"qoder_campaigns_claimable.json"]);
            NSDictionary *qcd = LoadJSON([mock stringByAppendingPathComponent:@"qoder_campaigns_claimed.json"]);
            NSDictionary *qcl = LoadJSON([mock stringByAppendingPathComponent:@"qoder_claim.json"]);
            Say(qu && qq && qc && qcd && qcl, @"Qoder mock 文件齐全");

            Say(DeskQoderTokenLooksValid(@"pt-0123456789abcdefghij"), @"Qoder PT 格式校验通过");
            Say(!DeskQoderTokenLooksValid(@"jt-0123456789abcdefghij"), @"Qoder 拒绝非 pt- 令牌");
            Say([DeskQoderPlanName(@"personal_standard") isEqualToString:@"个人标准版"],
                @"Qoder 套餐名翻译（%@）", DeskQoderPlanName(@"personal_standard"));
            NSTimeInterval qday = DeskCreditsDayStart(1793066700);
            Say([DeskQoderRefreshText(qday + 10 * 3600, qday + 8 * 3600)
                 isEqualToString:@"今日 10:00 刷新"],
                @"Qoder 窗口今天结束 → 今日 10:00 刷新");
            Say([DeskQoderRefreshText(qday + 34 * 3600, qday + 8 * 3600)
                 isEqualToString:@"明日 10:00 刷新"],
                @"Qoder 窗口明天结束 → 明日 10:00 刷新");

            DeskQoderSnapshot *qs = [DeskQoderSnapshot new];
            qs.hasToken = YES;
            qs.phase = DeskQoderPhaseReady;
            NSError *qe = nil;
            Say(DeskQoderApplyUserinfo(qs, qu) && [qs.nickname isEqualToString:@"qoder-tester"],
                @"Qoder 用户信息解析（%@）", qs.nickname);
            Say([qs.uid isEqualToString:@"019f5f44-9ad4-7448-a168-a5fab1b1cb05"], @"Qoder uid 解析");
            Say(DeskQoderApplyQuota(qs, qq, &qe), @"Qoder 额度解析（%@）", qe.localizedDescription ?: @"ok");
            Say(fabs(qs.balance - 2033.0) < 0.001, @"Qoder 余额 = 免费 0 + 活动包 2,033（实际 %.2f）", qs.balance);
            Say([qs.planTier isEqualToString:@"personal_standard"], @"Qoder userType 解析（%@）", qs.planTier);

            Say(DeskQoderApplyCampaigns(qs, qc, &qe), @"Qoder 活动解析（%@）", qe.localizedDescription ?: @"ok");
            Say(qs.hasStatus && qs.claimable && qs.campaignCount == 1
                && fabs(qs.todayAmount - 100) < 0.001,
                @"Qoder 活动：1 项可领 +100");
            Say(qs.windowEnd > 0, @"Qoder 活动窗口有截止时间");
            NSTimeInterval qnow = 1793066700; // 北京 10:05 · 用固定时间，早上跑断言不会假红
            Say(DeskQoderShouldAutoClaim(qs, qnow), @"Qoder 窗口内可领 → 自动领");
            Say(!DeskQoderShouldAutoClaim(qs, 1793066699), @"Qoder 10:04:59 前不自动领");
            Say(DeskQoderShouldAutoClaim(qs, 1793066700), @"Qoder 10:05 后自动领");
            qs.claiming = YES;
            Say(!DeskQoderShouldAutoClaim(qs, qnow), @"Qoder 领取中 → 不重复领");
            qs.claiming = NO;
            qs.claimable = NO;
            Say(!DeskQoderShouldAutoClaim(qs, qnow), @"Qoder 没活动 → 不领");
            qs.claimable = YES;

            DeskCreditsClaimResult *qcr = DeskQoderClaimResultFromResponse(qcl);
            Say(qcr.outcome == DeskCreditsClaimOutcomeClaimed && fabs(qcr.points - 100) < 0.001,
                @"Qoder claim status=CLAIMED → +100");
            DeskCreditsClaimResult *qca = DeskQoderClaimResultFromResponse(
                @{@"status": @"ALREADY_CLAIMED", @"message": @"already claimed"});
            Say(qca.outcome == DeskCreditsClaimOutcomeAlready, @"Qoder 重复领取 → 已领");

            Say(DeskQoderApplyCampaigns(qs, qcd, &qe), @"Qoder 已领活动能解析");
            Say(qs.claimed && !qs.claimable && !DeskQoderShouldAutoClaim(qs, qnow),
                @"Qoder 本窗口已领 → 不再自动领");

            NSString *qdir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"qoder-verify-%u", arc4random()]];
            DeskQoderCredits *empty = [[DeskQoderCredits alloc] initWithDirectory:qdir];
            [empty load];
            DeskCreditsSlot *eq = [[DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil qoder:empty.snapshot workbuddy:nil]
                                   slotForPlatform:DeskCreditsPlatformQoder];
            Say(eq.kind == DeskCreditsSlotKindNeedsAuth && [eq.statusText containsString:@"未设置 PT"],
                @"Qoder 没有 PT 时提示设置（%@）", eq.statusText);

            DeskQoderCredits *qp = [[DeskQoderCredits alloc] initWithDirectory:qdir];
            [qp ingestUserinfoForVerify:qu error:NULL];
            [qp ingestQuotaForVerify:qq error:NULL];
            [qp ingestCampaignsForVerify:qc error:NULL];
            DeskCreditsCenterSnapshot *qcenter =
                [DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil qoder:qp.snapshot workbuddy:nil];
            DeskCreditsSlot *qslot = [qcenter slotForPlatform:DeskCreditsPlatformQoder];
            Say(qcenter.connectedCount == 2, @"接上 Qoder 后 2/5 已接入（实际 %ld）",
                (long)qcenter.connectedCount);
            Say(qslot.connected && qslot.kind == DeskCreditsSlotKindPending,
                @"Qoder 槽：已接入 · 待领");
            Say([qslot.statusText isEqualToString:@"待领 +100"],
                @"Qoder 槽状态：待领 +100（实际 %@）", qslot.statusText);
            Say([qslot.planLine containsString:@"个人标准版"] && [qslot.planLine containsString:@"PT"],
                @"Qoder 副行：个人标准版 · PT（%@）", qslot.planLine);
            Say([qslot.unit isEqualToString:@"Credits"], @"Qoder 单位 Credits");
            Say(fabs(qslot.balance - 2033.0) < 0.001, @"Qoder 槽显示余额 2,033");
            Say(qslot.visual == DeskCreditsVisualClaim && qslot.claimCount == 1 && qslot.deviceReady,
                @"Qoder 槽：活动牌 1 项 + PT 有效点");

            DeskCreditsView *qview = [[DeskCreditsView alloc] initWithFrame:
                                      NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [qview updateCenter:qcenter];
            NSString *qtip = [qview tooltipTextForVerify];
            Say([qtip containsString:@"Qoder · 待领 +100"], @"Qoder 悬停：状态词");
            Say([qtip containsString:@"2,033"], @"Qoder 悬停：可用余额");
            Say([qtip containsString:@"每天 10:00 刷新"], @"Qoder 悬停：刷新时间");
            Say([[qview pillTextForVerify:3] isEqualToString:@"已签到"],
                @"MiniMax 已签药丸写「已签到」且仍可点（%@）", [qview pillTextForVerify:3]);
            Say([[qview pillTextForVerify:2] isEqualToString:@"签到"],
                @"Qoder 待签药丸是手动签到按钮（%@）", [qview pillTextForVerify:2]);
            __block DeskCreditsPlatform manual = (DeskCreditsPlatform)-1;
            qview.onSlotCheckNow = ^(DeskCreditsPlatform p) { manual = p; };
            NSRect pill = [qview pillRectForVerify:2];
            NSPoint pillCenter = NSMakePoint(NSMidX(pill), NSMidY(pill));
            NSPoint pillInWindow = [qview convertPoint:pillCenter toView:nil];
            NSEvent *pdown = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                                location:pillInWindow
                                           modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                            eventNumber:0 clickCount:1 pressure:1.0];
            NSEvent *pup = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                              location:pillInWindow
                                         modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                          eventNumber:0 clickCount:1 pressure:1.0];
            [qview mouseDown:pdown];
            [qview mouseUp:pup];
            Say(manual == DeskCreditsPlatformQoder, @"点 Qoder 药丸触发手动签到");
            manual = (DeskCreditsPlatform)-1;
            NSRect pill0 = [qview pillRectForVerify:3];
            NSPoint p0 = [qview convertPoint:NSMakePoint(NSMidX(pill0), NSMidY(pill0)) toView:nil];
            NSEvent *d0 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                            location:p0 modifierFlags:0 timestamp:0 windowNumber:0
                                              context:nil eventNumber:0 clickCount:1 pressure:1.0];
            NSEvent *u0 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                            location:p0 modifierFlags:0 timestamp:0 windowNumber:0
                                              context:nil eventNumber:0 clickCount:1 pressure:1.0];
            [qview mouseDown:d0];
            [qview mouseUp:u0];
            Say(manual == DeskCreditsPlatformMiniMax, @"已签格子的药丸也能点（手动补签）");
            [[NSFileManager defaultManager] removeItemAtPath:qdir error:NULL];
        }


        // —— WorkBuddy 真接入：状态 / 积分 / 领取 / 登录令牌 ——
        {
            NSDictionary *wpend = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_status_pending.json"]);
            NSDictionary *wchk = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_status_checked.json"]);
            NSDictionary *wres = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_resource.json"]);
            NSDictionary *wclaim = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_claim.json"]);
            NSDictionary *wstate = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_auth_state.json"]);
            NSDictionary *wtoken = LoadJSON([mock stringByAppendingPathComponent:@"workbuddy_auth_token.json"]);
            Say(wpend && wchk && wres && wclaim && wstate && wtoken, @"WorkBuddy mock 文件齐全");

            DeskWorkbuddySnapshot *w = [DeskWorkbuddySnapshot new];
            w.hasToken = YES;
            w.host = @"www.codebuddy.cn";
            w.source = @"browser";
            w.phase = DeskWorkbuddyPhaseReady;
            NSError *we = nil;
            Say(DeskWorkbuddyApplyStatus(w, wpend, &we), @"WorkBuddy 签到状态解析（%@）",
                we.localizedDescription ?: @"ok");
            Say(w.hasStatus && !w.checkedIn && fabs(w.streakDays - 3) < 0.001
                && fabs(w.dailyCredit - 100) < 0.001,
                @"WorkBuddy 待签 · 连签 3 天 · 每日 +100");
            Say(DeskWorkbuddyShouldAutoClaim(w, 1793066700), @"WorkBuddy 北京 10:05 后自动签");
            Say(!DeskWorkbuddyShouldAutoClaim(w, 1793066699), @"WorkBuddy 北京 10:05 前不签");
            w.checkedIn = YES;
            Say(!DeskWorkbuddyShouldAutoClaim(w, 1793066700), @"WorkBuddy 已签 → 不重复签");
            w.checkedIn = NO;

            Say(DeskWorkbuddyApplyResource(w, wres, &we), @"WorkBuddy 积分解析（%@）",
                we.localizedDescription ?: @"ok");
            Say(fabs(w.balance - 1900.0) < 0.01 && fabs(w.quotaTotal - 2500.0) < 0.01
                && fabs(w.quotaUsed - 600.0) < 0.01,
                @"WorkBuddy 余额 = 400 + 1,500 = 1,900（实际 %.0f）", w.balance);

            DeskCreditsClaimResult *wcr = DeskWorkbuddyClaimResultFromResponse(wclaim);
            Say(wcr.outcome == DeskCreditsClaimOutcomeClaimed && fabs(wcr.points - 100) < 0.001,
                @"WorkBuddy claim code=0 → +100");
            DeskCreditsClaimResult *wa = DeskWorkbuddyClaimResultFromResponse(
                @{@"code": @10001, @"msg": @"今日已签到"});
            Say(wa.outcome == DeskCreditsClaimOutcomeAlready, @"WorkBuddy 10001 → 今日已签");

            Say(DeskWorkbuddyApplyStatus(w, wchk, &we) && w.checkedIn
                && fabs(w.streakDays - 4) < 0.001 && !DeskWorkbuddyShouldAutoClaim(w, [NSDate date].timeIntervalSince1970),
                @"WorkBuddy 已签状态 → 连签 4 天且不再自动签");

            NSString *wdir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"workbuddy-verify-%u", arc4random()]];
            DeskWorkbuddyCredits *wp = [[DeskWorkbuddyCredits alloc] initWithDirectory:wdir];
            Say([wp ingestAuthStateForVerify:wstate error:NULL], @"WorkBuddy 授权初始化能解析");
            Say([wp ingestAuthTokenForVerify:wtoken error:NULL], @"WorkBuddy 授权 token 能解析");
            Say([wp.snapshot.host isEqualToString:@"www.codebuddy.cn"],
                @"WorkBuddy 从 JWT 解析区域域名（%@）", wp.snapshot.host);
            [wp ingestResourceForVerify:wres error:NULL];
            [wp ingestStatusForVerify:wpend error:NULL];
            DeskCreditsCenterSnapshot *wcenter =
                [DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil qoder:nil workbuddy:wp.snapshot];
            DeskCreditsSlot *wslot = [wcenter slotForPlatform:DeskCreditsPlatformWorkBuddy];
            Say(wcenter.connectedCount == 2, @"接上 WorkBuddy 后 2/5 已接入（实际 %ld）",
                (long)wcenter.connectedCount);
            Say(wslot.connected && wslot.kind == DeskCreditsSlotKindPending,
                @"WorkBuddy 槽：已接入 · 待签");
            Say([wslot.statusText isEqualToString:@"待签 +100"],
                @"WorkBuddy 槽状态：待签 +100（实际 %@）", wslot.statusText);
            Say([wslot.footerText isEqualToString:@"连签 3 天 · 明日 +100"],
                @"WorkBuddy 槽底部：连签 3 天 · 明日 +100（实际 %@）", wslot.footerText);
            Say([wslot.planLine containsString:@"国内版"] && [wslot.planLine containsString:@"浏览器登录"],
                @"WorkBuddy 副行：国内版 · 浏览器登录（%@）", wslot.planLine);
            Say(fabs(wslot.balance - 1900.0) < 0.01 && wslot.streakCount == 3
                && wslot.visual == DeskCreditsVisualStreak,
                @"WorkBuddy 槽：余额 1,900 + 连签 3 点");

            DeskCreditsView *wview = [[DeskCreditsView alloc] initWithFrame:
                                      NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [wview updateCenter:wcenter];
            NSString *wtip = [wview tooltipTextForVerify];
            Say([wtip containsString:@"WorkBuddy · 待签 +100"], @"WorkBuddy 悬停：状态词");
            Say([wtip containsString:@"连签 3 天"], @"WorkBuddy 悬停：连签天数");
            Say([wtip containsString:@"1,900"], @"WorkBuddy 悬停：可用积分");
            Say([[wview pillTextForVerify:1] isEqualToString:@"签到"],
                @"WorkBuddy 待签药丸是手动签到按钮（%@）", [wview pillTextForVerify:1]);

            DeskWorkbuddyCredits *wempty = [[DeskWorkbuddyCredits alloc] initWithDirectory:
                [wdir stringByAppendingString:@"-empty"]];
            [wempty load];
            DeskCreditsSlot *wemptySlot = [[DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil
                                                                                 qoder:nil
                                                                             workbuddy:wempty.snapshot]
                                           slotForPlatform:DeskCreditsPlatformWorkBuddy];
            Say(wemptySlot.kind == DeskCreditsSlotKindNeedsAuth
                && [wemptySlot.statusText containsString:@"未登录"],
                @"WorkBuddy 未登录时提示登录（%@）", wemptySlot.statusText);
            [[NSFileManager defaultManager] removeItemAtPath:wdir error:NULL];
            [[NSFileManager defaultManager] removeItemAtPath:[wdir stringByAppendingString:@"-empty"] error:NULL];
        }

        DeskCreditsSlot *wb = [current slotForPlatform:DeskCreditsPlatformWorkBuddy];
        Say(wb.kind == DeskCreditsSlotKindUnconnected && wb.visual == DeskCreditsVisualStreak,
            @"WorkBuddy 占位：未接入 + 连签点");
        Say([wb.planLine containsString:@"浏览器登录"], @"WorkBuddy 占位写明浏览器登录（%@）", wb.planLine);
        Say([wb.statusText isEqualToString:@"国内签到 · 国际无"], @"WorkBuddy 占位写明国内/国际差异");

        DeskCreditsSlot *qoder = [current slotForPlatform:DeskCreditsPlatformQoder];
        Say(qoder.kind == DeskCreditsSlotKindUnconnected && qoder.visual == DeskCreditsVisualClaim,
            @"Qoder 占位：未接入 + 活动牌");
        Say([qoder.planLine containsString:@"PT"] && [qoder.unit isEqualToString:@"Credits"],
            @"Qoder 占位：PT 令牌 / Credits");
        Say([qoder.statusText isEqualToString:@"活动领取 · 每日 10:00"],
            @"Qoder 占位写明日 10:00 刷新（%@）", qoder.statusText);

        DeskCreditsSlot *lcUnconnected = [current slotForPlatform:DeskCreditsPlatformLongCat];
        Say(lcUnconnected.kind == DeskCreditsSlotKindNeedsAuth
            && [lcUnconnected.statusText isEqualToString:@"未登录 · 点此登录"],
            @"LongCat 未登录槽提示点此登录（%@）", lcUnconnected.statusText);
        Say([lcUnconnected.unit isEqualToString:@"TOKEN"]
            && lcUnconnected.visual == DeskCreditsVisualTokenPacks,
            @"LongCat 槽使用 TOKEN 与资源包视觉");
        Say(![lcUnconnected.actionTitles containsObject:@"立即签到"]
            && ![lcUnconnected.actionTitles containsObject:@"签到"],
            @"LongCat 菜单动作不含签到");

        // 中心 fixture 按当前时间相对构造：固定日期会随时间漂移进「今日到期」窗口。
        NSTimeInterval lcWallNow = [NSDate date].timeIntervalSince1970;
        DeskLongCatSnapshot *longCat = [DeskLongCatSnapshot new];
        NSError *longCatCenterError = nil;
        Say(DeskLongCatApplySummary(longCat, LongCatRelativeJSON(lcWallNow), lcWallNow,
                                     &longCatCenterError),
            @"LongCat 中心 fixture 可解析");
        DeskCreditsCenterSnapshot *longCatCenter = [DeskCreditsCenterSnapshot
            centerWithMiniMax:s trae:nil qoder:nil workbuddy:nil longcat:longCat];
        DeskCreditsSlot *lc = [longCatCenter slotForPlatform:DeskCreditsPlatformLongCat];
        Say(longCatCenter.connectedCount == 2 && lc.kind == DeskCreditsSlotKindReady,
            @"LongCat 接入后中心 2 个已连接，只读槽 Ready");
        Say(fabs(lc.balance - 5081631.0) < 0.001
            && fabs(lc.currentBalance - 81631.0) < 0.001
            && fabs(lc.queuedBalance - 5000000.0) < 0.001 && lc.packCount == 2,
            @"LongCat 槽保存全部可用、当前包、待消耗包和包数");
        Say([lc.statusText isEqualToString:@"全部可用"]
            && [lc.footerText isEqualToString:LongCatExpectedFooter(lcWallNow + 30 * 86400)],
            @"LongCat 正常状态与最近到期（%@ / %@）", lc.statusText, lc.footerText);
        Say([lc.planLine isEqualToString:@"API 平台 · 2 个资源包"],
            @"LongCat 副行显示资源包数（%@）", lc.planLine);

        DeskCreditsView *lcView = [[DeskCreditsView alloc] initWithFrame:
            NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [lcView updateCenter:longCatCenter];
        Say([[lcView balanceTextForVerify:4] isEqualToString:@"508.16万"],
            @"LongCat 主数字显示全部可用 508.16万");
        Say([[lcView unitTextForVerify:4] isEqualToString:@"TOKEN"], @"LongCat 单位 TOKEN");
        Say([[lcView pillTextForVerify:4] isEqualToString:@"刷新"], @"LongCat 药丸只刷新");
        Say([[lcView recordTextForVerify:4] isEqualToString:@"当前 8.16万 · 待用 500万"],
            @"LongCat 记录行显示当前包与待消耗包（%@）", [lcView recordTextForVerify:4]);
        NSString *lcTip = [lcView tooltipTextForVerify];
        Say([lcTip containsString:@"全部可用 5,081,631 TOKEN"]
            && [lcTip containsString:@"当前包 81,631 TOKEN"]
            && [lcTip containsString:@"待消耗包 5,000,000 TOKEN"],
            @"LongCat 悬停展示精确总量与拆分");
        Say(![lcTip containsString:@"LongCat · 最近签到"]
            && ![lcTip containsString:@"LongCat · 上次 —"],
            @"LongCat 悬停不出现签到语义");

        DeskLongCatSnapshot *low = [longCat copy];
        low.balance = 32400;
        low.currentBalance = 2400;
        low.queuedBalance = 30000;
        DeskCreditsSlot *lowSlot = [[DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil qoder:nil
            workbuddy:nil longcat:low] slotForPlatform:DeskCreditsPlatformLongCat];
        Say(lowSlot.kind == DeskCreditsSlotKindWarning
            && [lowSlot.statusText isEqualToString:@"额度较低"], @"LongCat 低额度走琥珀警告");

        DeskLongCatSnapshot *stale = [longCat copy];
        stale.phase = DeskLongCatPhaseError;
        stale.stale = YES;
        stale.lastError = @"网络不可用";
        DeskCreditsSlot *staleSlot = [[DeskCreditsCenterSnapshot centerWithMiniMax:s trae:nil qoder:nil
            workbuddy:nil longcat:stale] slotForPlatform:DeskCreditsPlatformLongCat];
        Say(staleSlot.kind == DeskCreditsSlotKindStale
            && [staleSlot.statusText containsString:@"旧数据"], @"LongCat 断网保留旧数据并明确标记");

        // —— 全接入预览：每槽主状态不同 ——
        DeskCreditsCenterSnapshot *full = [DeskCreditsCenterSnapshot previewFullCenterWithMiniMax:s];
        Say(full.slots.count == 5 && full.connectedCount == 5
            && full.doneCount == 3 && full.pendingCount == 1 && full.errorCount == 0,
            @"全接入：5/5 已接入 / 3 已办 / 1 待办");
        DeskCreditsSlot *ft = [full slotForPlatform:DeskCreditsPlatformTrae];
        Say(ft.kind == DeskCreditsSlotKindPending && ft.visual == DeskCreditsVisualLoginLife,
            @"Trae 全接入：待签 + 登录态条");
        Say([ft.statusText isEqualToString:@"待签 +100"]
            && [ft.footerText isEqualToString:@"登录态 22 天"],
            @"Trae 全接入：待签 +100 / 登录态 22 天");
        Say(fabs(ft.loginDays - 22) < 0.001 && ft.loginTotalDays == 30,
            @"Trae 登录态 22/30 天");
        Say([ft.planLine containsString:@"自动续期"], @"Trae 全接入仍写自动续期");

        DeskCreditsSlot *fw = [full slotForPlatform:DeskCreditsPlatformWorkBuddy];
        Say(fw.kind == DeskCreditsSlotKindSigned && fw.visual == DeskCreditsVisualStreak,
            @"WorkBuddy 全接入：已签 + 连签点");
        Say([fw.statusText isEqualToString:@"已签 +100"]
            && [fw.footerText isEqualToString:@"连签 3 天 · 明日 +100"]
            && fw.streakCount == 3, @"WorkBuddy 全接入：连签 3 天");

        DeskCreditsSlot *fq = [full slotForPlatform:DeskCreditsPlatformQoder];
        Say(fq.kind == DeskCreditsSlotKindClaimed && fq.visual == DeskCreditsVisualClaim,
            @"Qoder 全接入：已领 + 活动牌");
        Say([fq.statusText isEqualToString:@"已领 +100"]
            && [fq.footerText isEqualToString:@"已领 · 明日 10:00 刷新"]
            && fq.claimCount == 1 && fq.deviceReady,
            @"Qoder 全接入：1 项活动 / PT 有效");

        // —— 登录过期 / 未授权：组件里必须给出“点此授权” ——
        DeskCreditsSnapshot *expired = [s copy];
        expired.authorized = YES;
        expired.needsAuth = YES;
        DeskCreditsCenterSnapshot *expiredCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:expired];
        DeskCreditsSlot *em = [expiredCenter slotForPlatform:DeskCreditsPlatformMiniMax];
        Say(em.kind == DeskCreditsSlotKindNeedsAuth
            && [em.statusText containsString:@"点此授权"],
            @"登录过期时 MiniMax 槽提示点此授权（%@）", em.statusText);
        Say(expiredCenter.errorCount == 2, @"MiniMax 与 LongCat 登录失效都计入异常数");

        DeskCreditsSnapshot *noAuth = [DeskCreditsSnapshot new];
        DeskCreditsCenterSnapshot *noAuthCenter = [DeskCreditsCenterSnapshot centerWithMiniMax:noAuth];
        DeskCreditsSlot *nm = [noAuthCenter slotForPlatform:DeskCreditsPlatformMiniMax];
        Say(nm.kind == DeskCreditsSlotKindNeedsAuth
            && [nm.statusText isEqualToString:@"未授权 · 点此授权"],
            @"未授权时 MiniMax 槽写未授权 · 点此授权");

        // —— 视图：868×132、五槽等宽、主状态视觉正确 ——
        DeskCreditsView *view = [[DeskCreditsView alloc] initWithFrame:NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [view updateCenter:current];
        Say(fabs(kCreditsViewWidth - 868.0) < 0.01 && fabs(kCreditsViewHeight - 132.0) < 0.01,
            @"组件尺寸 868×132（实际 %.0f×%.0f）", kCreditsViewWidth, kCreditsViewHeight);
        Say([view slotCountForVerify] == 5, @"视图 5 个槽");
        NSRect r0 = [view slotRectForVerify:0];
        NSRect r4 = [view slotRectForVerify:4];
        Say(fabs(NSMinX(r0) - 12.0) < 0.01, @"首槽距左 12pt（实际 %.1f）", NSMinX(r0));
        Say(fabs(NSMinY(r0) - 10.0) < 0.01, @"首槽距顶 10pt，没有抬头（实际 %.1f）", NSMinY(r0));
        Say(fabs(NSMaxX(r4) - (kCreditsViewWidth - 12.0)) < 0.01,
            @"末槽贴右 12pt（实际 %.1f）", NSMaxX(r4));
        Say(fabs(NSHeight(r0) - 114.0) < 0.01, @"槽高 114pt（实际 %.1f）", NSHeight(r0));
        // 顶行右侧 34×20 外链图标；签到胶囊下沉到状态行右侧
        BOOL openOK = YES, pillRowOK = YES, noCross = YES, nameClear = YES;
        NSFont *nameFont = [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
        for (NSInteger i = 0; i < 5; i++) {
            NSRect t = [view slotRectForVerify:i];
            NSRect o = [view openRectForVerify:i];
            NSRect p = [view pillRectForVerify:i];
            if (fabs(NSWidth(o) - 34.0) > 0.01 || fabs(NSHeight(o) - 20.0) > 0.01 ||
                fabs(NSMinY(o) - (NSMinY(t) + 7.0)) > 0.01 ||
                fabs(NSMaxX(o) - (NSMaxX(t) - 9.0)) > 0.01 ||
                !NSContainsRect(t, o)) openOK = NO;
            if (fabs(NSHeight(p) - 13.0) > 0.01 ||
                fabs(NSMinY(p) - (NSMinY(t) + 63.0)) > 0.01 ||
                fabs(NSMaxX(p) - (NSMaxX(t) - 9.0)) > 0.01 ||
                !NSContainsRect(t, p)) pillRowOK = NO;
            if (NSIntersectsRect(o, p)) noCross = NO;
            NSString *nm = [view platformNameForVerify:i];
            CGFloat nw = [nm sizeWithAttributes:@{NSFontAttributeName: nameFont}].width;
            if (NSMinX(o) - (NSMinX(t) + 9.0) < nw + 4.0) nameClear = NO;
        }
        Say(openOK, @"每槽顶行右侧 34×20 外链图标按钮，位置正确");
        Say(pillRowOK, @"每槽签到胶囊在状态行右侧（y=+63，13pt 高）");
        Say(noCross, @"打开按钮和签到胶囊命中区不重叠");
        Say(nameClear, @"平台名与打开按钮之间至少 4pt");
        Say([[view openTextForVerify] isEqualToString:@"↗"]
            && ![[view openTextForVerify] containsString:@"打开"],
            @"打开按钮已去掉「打开」两字，改为 ↗ 矢量图标");
        BOOL even = YES, noOverlap = YES, inside = YES;
        for (NSInteger i = 0; i < 5; i++) {
            NSRect r = [view slotRectForVerify:i];
            if (fabs(NSWidth(r) - NSWidth(r0)) > 0.01) even = NO;
            if (!NSContainsRect(view.bounds, r)) inside = NO;
            if (i > 0) {
                NSRect prev = [view slotRectForVerify:i - 1];
                if (NSMinX(r) - NSMaxX(prev) < -0.01) noOverlap = NO;
            }
        }
        Say(even, @"5 槽等宽");
        Say(noOverlap, @"5 槽不重叠");
        Say(inside, @"5 槽都在组件内");
        Say([view platformNameForVerify:0].length > 0
            && [[view platformNameForVerify:0] isEqualToString:@"Trae"]
            && [[view platformNameForVerify:1] isEqualToString:@"WorkBuddy"]
            && [[view platformNameForVerify:2] isEqualToString:@"Qoder"]
            && [[view platformNameForVerify:3] isEqualToString:@"MiniMax"]
            && [[view platformNameForVerify:4] isEqualToString:@"LongCat"],
            @"槽位顺序 Trae → WorkBuddy → Qoder → MiniMax → LongCat");
        Say([[view statusTextForVerify:3] isEqualToString:@"已签 +1,000"],
            @"视图 MiniMax 状态：已签 +1,000");
        Say([[view balanceTextForVerify:3] isEqualToString:@"14,817"], @"视图 MiniMax 余额 14,817");
        Say([[view unitTextForVerify:3] isEqualToString:@"积分"], @"视图 MiniMax 单位 积分");
        Say([[view footerTextForVerify:3] isEqualToString:@"本轮 4/7 · 明日 +400"],
            @"视图 MiniMax footer 本轮 4/7 · 明日 +400");
        Say([view visualForVerify:0] == DeskCreditsVisualLoginLife
            && [view visualForVerify:1] == DeskCreditsVisualStreak
            && [view visualForVerify:2] == DeskCreditsVisualClaim
            && [view visualForVerify:3] == DeskCreditsVisualCycle
            && [view visualForVerify:4] == DeskCreditsVisualTokenPacks,
            @"五槽主状态视觉：登录态条 / 连签点 / 活动牌 / 轮次点 / 资源包点");
        Say([[view pillTextForVerify:4] isEqualToString:@"登录"],
            @"LongCat 未登录药丸是登录，不是签到");
        Say([[view summaryTextForVerify] isEqualToString:@"1 已办 · 0 待办 · 1 异常"],
            @"视图汇总：1 已办 · 0 待办 · LongCat 1 未登录（实际 %@）", [view summaryTextForVerify]);
        Say([[view oldestSyncTextForVerify] containsString:@"最旧同步"]
            || [[view oldestSyncTextForVerify] isEqualToString:@"未同步"],
            @"视图表尾有最旧同步（%@）", [view oldestSyncTextForVerify]);
        Say([[view tooltipTextForVerify] containsString:@"点顶行右侧 ↗ 启动"],
            @"悬停详情提示顶行外链图标按钮");
        Say([[view tooltipTextForVerify] containsString:@"点状态行右侧「签到」可手动补签"],
            @"悬停详情提示状态行签到胶囊");

        [view updateCenter:full];
        Say([[view summaryTextForVerify] isEqualToString:@"3 已办 · 1 待办"],
            @"全接入视图汇总：3 已办 · 1 待办（实际 %@）", [view summaryTextForVerify]);
        Say([[view statusTextForVerify:0] isEqualToString:@"待签 +100"], @"全接入 Trae 待签");
        Say([[view footerTextForVerify:0] isEqualToString:@"登录态 22 天"], @"全接入 Trae 登录态");
        Say([[view footerTextForVerify:2] isEqualToString:@"已领 · 明日 10:00 刷新"],
            @"全接入 Qoder 底部写本窗口已领");
        Say([[view unitTextForVerify:2] isEqualToString:@"Credits"], @"全接入 Qoder 单位 Credits");

        [view updateCenter:expiredCenter];
        Say([[view statusTextForVerify:3] containsString:@"点此授权"],
            @"登录过期视图提示点此授权（%@）", [view statusTextForVerify:3]);
        Say([[view summaryTextForVerify] isEqualToString:@"0 已办 · 0 待办 · 2 异常"],
            @"登录过期视图汇总：0 已办 · 0 待办 · 2 异常");

        [view updateCenter:noAuthCenter];
        Say([[view statusTextForVerify:3] isEqualToString:@"未授权 · 点此授权"],
            @"未授权视图提示未授权 · 点此授权");

        // —— 90 天纪录：窗口 / 峰值 / 覆盖 / 并列 / 滚出 / 换号 / 最近签到 ——
        {
            NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"credits-record-verify-%u", arc4random()]];
            NSString *path = [dir stringByAppendingPathComponent:@"records.json"];
            DeskCreditsRecordStore *store = [[DeskCreditsRecordStore alloc] initWithPath:path];
            Say([store load], @"记录仓库能在空文件上启动");

            NSTimeInterval rnow = [NSDate date].timeIntervalSince1970;
            for (NSInteger daysAgo = 94; daysAgo >= 0; daysAgo--) {
                double balance = (daysAgo == 54) ? 2000.0 : 1000.0 + (double)(94 - daysAgo);
                [store samplePlatform:DeskCreditsPlatformMiniMax
                              balance:balance
                                   at:rnow - (NSTimeInterval)daysAgo * 86400.0];
            }
            DeskCreditsRecord *r = [store recordForPlatform:DeskCreditsPlatformMiniMax at:rnow];
            Say(r.coverageDays == 90, @"记录窗口只保留 90 天（实际 %ld）", (long)r.coverageDays);
            Say(fabs(r.maxBalance - 2000.0) < 0.001, @"窗口峰值 2,000（实际 %.0f）", r.maxBalance);
            Say([r.peakDayKey isEqualToString:DeskCreditsDayKey(rnow - 54 * 86400)],
                @"峰值落在 54 天前（实际 %@）", r.peakDayKey);
            Say(!r.newHigh, @"峰值不是今天 → 不标新高");
            Say(r.rail.count == 90 &&
                (r.rail[0].integerValue & DeskCreditsRecordRailSampled) != 0,
                @"记录尺 90 格且有采样标记");

            NSString *yesterday = DeskCreditsDayKey(rnow - 86400);
            NSString *today = DeskCreditsDayKey(rnow);
            NSString *older = DeskCreditsDayKey(rnow - 2 * 86400);
            Say([store markCheckInPlatform:DeskCreditsPlatformMiniMax amount:100 dayKey:yesterday],
                @"最近签到：昨天写入");
            Say(![store markCheckInPlatform:DeskCreditsPlatformMiniMax amount:50 dayKey:older],
                @"更旧的日期不覆盖最近签到");
            Say([store markCheckInPlatform:DeskCreditsPlatformMiniMax amount:1000 dayKey:today],
                @"最近签到：今天覆盖昨天");
            r = [store recordForPlatform:DeskCreditsPlatformMiniMax at:rnow];
            Say([r.lastCheckInDayKey isEqualToString:today] &&
                fabs(r.lastCheckInAmount - 1000) < 0.001,
                @"最近签到 = 今天 +1,000（实际 %@ / %.0f）",
                r.lastCheckInDayKey, r.lastCheckInAmount);

            [store samplePlatform:DeskCreditsPlatformMiniMax balance:3000 at:rnow];
            r = [store recordForPlatform:DeskCreditsPlatformMiniMax at:rnow];
            Say(fabs(r.maxBalance - 3000) < 0.001 && r.newHigh,
                @"今天余额超过旧峰值 → 新高 + 峰值日今天");
            [store samplePlatform:DeskCreditsPlatformMiniMax balance:2500 at:rnow];
            r = [store recordForPlatform:DeskCreditsPlatformMiniMax at:rnow];
            Say(fabs(r.maxBalance - 3000) < 0.001,
                @"同一天回落不改当日桶（仍是 3,000）");

            [store samplePlatform:DeskCreditsPlatformWorkBuddy balance:500 at:rnow - 86400];
            [store samplePlatform:DeskCreditsPlatformWorkBuddy balance:500 at:rnow];
            r = [store recordForPlatform:DeskCreditsPlatformWorkBuddy at:rnow];
            Say([r.peakDayKey isEqualToString:yesterday] && !r.newHigh,
                @"并列峰值保留最早那天（实际 %@）", r.peakDayKey);
            NSString *oldEvent = DeskCreditsDayKey(rnow - 200 * 86400);
            Say([store markCheckInPlatform:DeskCreditsPlatformWorkBuddy amount:50 dayKey:oldEvent],
                @"最近签到不受 90 天窗口限制");
            r = [store recordForPlatform:DeskCreditsPlatformWorkBuddy at:rnow];
            Say([r.lastCheckInDayKey isEqualToString:oldEvent],
                @"90 天前的签到日期仍保留（实际 %@）", r.lastCheckInDayKey);

            [store samplePlatform:DeskCreditsPlatformQoder balance:9999 at:rnow - 89 * 86400];
            [store samplePlatform:DeskCreditsPlatformQoder balance:1 at:rnow];
            r = [store recordForPlatform:DeskCreditsPlatformQoder at:rnow];
            Say(fabs(r.maxBalance - 9999) < 0.001,
                @"窗口最左端仍计入峰值（实际 %.0f）", r.maxBalance);
            r = [store recordForPlatform:DeskCreditsPlatformQoder at:rnow + 86400];
            Say(fabs(r.maxBalance - 1) < 0.001 && r.coverageDays == 1,
                @"峰值滚出 90 天窗口后回落到窗口内最高（实际 %.0f / %ld 天）",
                r.maxBalance, (long)r.coverageDays);

            [store samplePlatform:DeskCreditsPlatformTrae balance:100 at:rnow];
            Say([store setAccountKey:@"acct-A" forPlatform:DeskCreditsPlatformTrae] == NO,
                @"首次写入账号标识不重置");
            Say([store setAccountKey:@"acct-B" forPlatform:DeskCreditsPlatformTrae] == YES,
                @"换账号 → 重置该平台记录");
            r = [store recordForPlatform:DeskCreditsPlatformTrae at:rnow];
            Say(r.maxBalance < 0 && r.coverageDays == 0 && r.lastCheckInDayKey == nil,
                @"换账号后记录和最近签到都清空");

            [store markCheckInPlatform:DeskCreditsPlatformTrae amount:100 dayKey:today];
            [store samplePlatform:DeskCreditsPlatformTrae balance:120 at:rnow];
            [store save];
            DeskCreditsRecordStore *reloaded = [[DeskCreditsRecordStore alloc] initWithPath:path];
            Say([reloaded load], @"记录文件能重新载入");
            DeskCreditsRecord *rr = [reloaded recordForPlatform:DeskCreditsPlatformTrae at:rnow];
            Say(fabs(rr.maxBalance - 120) < 0.001 &&
                [rr.lastCheckInDayKey isEqualToString:today],
                @"记录落盘再读回：余额和最近签到不丢");
            NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
            NSInteger mode = [attrs[NSFilePosixPermissions] integerValue];
            Say((mode & 0777) == 0600, @"记录文件权限 0600（实际 %03lo）", (long)(mode & 0777));
            [[NSFileManager defaultManager] removeItemAtPath:dir error:NULL];
        }

        // —— 记录行/最近签到视图：前四槽独立、文案、新高、未接入不画 ——
        {
            DeskCreditsView *recordView = [[DeskCreditsView alloc] initWithFrame:
                                          NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [recordView updateCenter:full];
            NSTimeInterval vnow = [NSDate date].timeIntervalSince1970;
            NSString *todayKey = DeskCreditsDayKey(vnow);
            NSString *yKey = DeskCreditsDayKey(vnow - 86400);
            NSString *peak0 = full.slots[3].recordPeakDayKey;
            Say([[recordView recordTextForVerify:3] isEqualToString:
                 [NSString stringWithFormat:@"90天最高 16,200 积分 · %@", ShortDay(peak0)]],
                @"视图 MiniMax 记录行（%@）", [recordView recordTextForVerify:3]);
            Say([[recordView lastEventTextForVerify:3] isEqualToString:
                 [NSString stringWithFormat:@"上次 %@", ShortDay(todayKey)]],
                @"视图 MiniMax 上次签到（%@）", [recordView lastEventTextForVerify:3]);
            Say([[recordView recordTextForVerify:0] hasPrefix:@"63天最高 3,420 积分 · "],
                @"视图 Trae 记录行写 63 天（%@）", [recordView recordTextForVerify:0]);
            Say([[recordView lastEventTextForVerify:0] isEqualToString:
                 [NSString stringWithFormat:@"上次 %@", ShortDay(yKey)]],
                @"视图 Trae 上次签到是昨天（%@）", [recordView lastEventTextForVerify:0]);
            Say([recordView recordIsNewHighForVerify:2] &&
                [[recordView recordTextForVerify:2] containsString:@" · 今天"],
                @"视图 Qoder 新高态：今天（%@）", [recordView recordTextForVerify:2]);
            Say([[recordView lastEventTextForVerify:2] isEqualToString:
                 [NSString stringWithFormat:@"上次 %@", ShortDay(todayKey)]],
                @"视图 Qoder 上次领取日期（%@）", [recordView lastEventTextForVerify:2]);
            Say([[recordView tooltipTextForVerify] containsString:@"最近领取 "],
                @"Qoder 悬停详情仍写“最近领取”");
            Say([recordView recordRailCountForVerify:3] == 90 &&
                [recordView recordRailCountForVerify:2] == 90,
                @"视图已接入槽都有 90 格记录尺");
            Say([[recordView tooltipTextForVerify] containsString:@"90天最高 16,200 积分"] &&
                [[recordView tooltipTextForVerify] containsString:@"最近签到 "],
                @"悬停详情包含 90 天纪录和最近签到");
            Say([[recordView pillToneForVerify:3] isEqualToString:@"cyan"],
                @"MiniMax 当天已签：药丸青色");
            Say([[recordView pillToneForVerify:0] isEqualToString:@"amber"],
                @"Trae 待签：药丸黄色");
            Say([[recordView pillToneForVerify:2] isEqualToString:@"cyan"],
                @"Qoder 当天已领：药丸青色");
            DeskCreditsSlot *qYesterday = [full.slots[2] copy];
            qYesterday.lastCheckInDayKey = DeskCreditsDayKey(
                [[NSDate date] timeIntervalSince1970] - 86400);
            DeskCreditsCenterSnapshot *qWindowCenter = [DeskCreditsCenterSnapshot new];
            qWindowCenter.slots = @[full.slots[0], full.slots[1], qYesterday, full.slots[3]];
            [recordView updateCenter:qWindowCenter];
            Say([[recordView pillToneForVerify:2] isEqualToString:@"amber"],
                @"Qoder 窗口仍是昨天已领、当天未签：药丸黄色（%@）",
                [recordView pillToneForVerify:2]);
            DeskCreditsSlot *dup = [full.slots[2] copy];
            dup.recordNewHigh = NO;
            dup.lastCheckInDayKey = dup.recordPeakDayKey;
            DeskCreditsCenterSnapshot *dupCenter = [DeskCreditsCenterSnapshot new];
            dupCenter.slots = @[full.slots[0], full.slots[1], dup, full.slots[3]];
            [recordView updateCenter:dupCenter];
            Say([[recordView recordTextForVerify:2] isEqualToString:@"90天最高 1,200 Credits"],
                @"峰值日 = 最近签到日时记录行不重复日期（%@）",
                [recordView recordTextForVerify:2]);
            [recordView updateCenter:current];
            Say([[recordView recordTextForVerify:0] isEqualToString:@""] &&
                [recordView recordRailCountForVerify:0] == 0 &&
                [[recordView lastEventTextForVerify:0] isEqualToString:@""],
                @"未接入槽不画记录行/记录尺/最近签到");
            Say([[recordView pillToneForVerify:0] isEqualToString:@"muted"],
                @"未接入槽药丸灰色");
            [recordView updateCenter:expiredCenter];
            Say([[recordView lastEventTextForVerify:3] isEqualToString:@""],
                @"授权过期态隐藏状态行右侧日期");
            Say([[recordView pillToneForVerify:3] isEqualToString:@"red"],
                @"授权过期药丸红色");
        }

        // —— 组件内授权入口：未授权时点 MiniMax 槽应触发 onSlotActivate ——
        __block DeskCreditsPlatform activated = (DeskCreditsPlatform)-1;
        DeskCreditsView *clickView = [[DeskCreditsView alloc] initWithFrame:
                                      NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [clickView updateCenter:expiredCenter];
        clickView.onSlotActivate = ^(DeskCreditsPlatform p) { activated = p; };
        NSRect mmRect = [clickView slotRectForVerify:3];
        NSPoint mmAt = NSMakePoint(NSMidX(mmRect), NSMidY(mmRect));
        NSEvent *down = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                          location:mmAt
                                     modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                      eventNumber:0 clickCount:1 pressure:1.0];
        NSEvent *up = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                        location:mmAt
                                   modifierFlags:0 timestamp:0 windowNumber:0 context:nil
                                    eventNumber:0 clickCount:1 pressure:1.0];
        [clickView mouseDown:down];
        [clickView mouseUp:up];
        Say(activated == DeskCreditsPlatformMiniMax,
            @"组件里点击登录过期的 MiniMax 槽会触发授权入口");

        // —— 顶行「打开」：单击 / 双击只打开，不触发签到或槽体动作 ——
        __block NSInteger opened = 0, openActivated = 0, openChecked = 0;
        DeskCreditsView *openView = [[DeskCreditsView alloc] initWithFrame:
                                     NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
        [openView updateCenter:full];
        openView.onSlotOpenApp = ^(DeskCreditsPlatform p) {
            if (p == DeskCreditsPlatformWorkBuddy) opened++;
        };
        openView.onSlotActivate = ^(DeskCreditsPlatform p) { openActivated++; };
        openView.onSlotCheckNow = ^(DeskCreditsPlatform p) { openChecked++; };
        NSRect openRect = [openView openRectForVerify:1];
        NSPoint openAt = [openView convertPoint:NSMakePoint(NSMidX(openRect), NSMidY(openRect))
                                         toView:nil];
        NSEvent *od = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                         location:openAt modifierFlags:0 timestamp:0 windowNumber:0
                                          context:nil eventNumber:0 clickCount:1 pressure:1.0];
        NSEvent *ou = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                         location:openAt modifierFlags:0 timestamp:0 windowNumber:0
                                          context:nil eventNumber:0 clickCount:1 pressure:1.0];
        [openView mouseDown:od];
        [openView mouseUp:ou];
        Say(opened == 1 && openActivated == 0 && openChecked == 0,
            @"点顶行「打开」只打开 WorkBuddy，不签到/不刷新");
        NSEvent *od2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown
                                          location:openAt modifierFlags:0 timestamp:0 windowNumber:0
                                           context:nil eventNumber:0 clickCount:2 pressure:1.0];
        NSEvent *ou2 = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp
                                          location:openAt modifierFlags:0 timestamp:0 windowNumber:0
                                           context:nil eventNumber:0 clickCount:2 pressure:1.0];
        [openView mouseDown:od2];
        [openView mouseUp:ou2];
        Say(opened == 2 && openActivated == 0 && openChecked == 0,
            @"双击「打开」仍只打开，不误触签到");

        // —— 凭据文件必须是 0600 ——
        NSString *tmp = [NSTemporaryDirectory()
            stringByAppendingPathComponent:[NSString stringWithFormat:@"deskboard-credits-verify-%u",
                                            arc4random()]];
        DeskCreditsProvider *provider = [[DeskCreditsProvider alloc] initWithDirectory:tmp];
        [provider load];
        NSDictionary *fakeAuth = @{
            @"schemaVersion": @1,
            @"accessToken": @"verify-only-not-a-real-token",
            @"refreshToken": @"verify-only-not-a-real-token",
            @"expiresAtMs": @1,
            @"needsAuth": @NO,
        };
        BOOL wrote = [provider writeAuthFileForVerify:fakeAuth];
        NSString *authPath = [tmp stringByAppendingPathComponent:@"auth.json"];
        NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:authPath error:NULL];
        NSInteger mode = [attrs[NSFilePosixPermissions] integerValue];
        Say(wrote && ((mode & 0777) == 0600), @"凭据文件落盘且权限 0600（实际 %03lo）", (long)(mode & 0777));
        [[NSFileManager defaultManager] removeItemAtPath:tmp error:NULL];

        // —— 全局锁定：签到组件锁住后不挪窗，解锁恢复 ——
        {
            NSWindow *cw = [[NSWindow alloc] initWithContentRect:
                            NSMakeRect(300, 300, kCreditsViewWidth, kCreditsViewHeight)
                                                      styleMask:NSWindowStyleMaskBorderless
                                                        backing:NSBackingStoreBuffered defer:NO];
            DeskCreditsView *lv = [[DeskCreditsView alloc] initWithFrame:
                                   NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [lv updateCenter:current];
            cw.contentView = lv;
            NSPoint mid = NSMakePoint(NSMidX(lv.bounds), NSMidY(lv.bounds));
            NSEvent *md = [NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:mid
                                          modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                           windowNumber:cw.windowNumber context:nil
                                            eventNumber:41 clickCount:1 pressure:1.0];
            NSEvent *mu = [NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:mid
                                          modifierFlags:0 timestamp:[NSDate date].timeIntervalSince1970
                                           windowNumber:cw.windowNumber context:nil
                                            eventNumber:42 clickCount:1 pressure:0.0];
            lv.locked = YES;
            [lv mouseDown:md];
            NSRect lf = cw.frame;
            [lv dragWindowToMouse:NSMakePoint(NSEvent.mouseLocation.x + 40,
                                              NSEvent.mouseLocation.y + 30)];
            Say(NSEqualPoints(cw.frame.origin, lf.origin), @"锁定后签到组件不挪窗");
            [lv mouseUp:mu];
            lv.locked = NO;
            [lv mouseDown:md];
            [lv dragWindowToMouse:NSMakePoint(NSEvent.mouseLocation.x + 40,
                                              NSEvent.mouseLocation.y + 30)];
            Say(fabs((cw.frame.origin.x - lf.origin.x) - 40.0) < 1.0 &&
                fabs((cw.frame.origin.y - lf.origin.y) - 30.0) < 1.0,
                @"解锁后签到组件挪窗跟上鼠标 (+40,+30)，实际 (%+.0f,%+.0f)",
                cw.frame.origin.x - lf.origin.x, cw.frame.origin.y - lf.origin.y);
            [lv mouseUp:mu];
            [cw orderOut:nil];
        }

        // —— 字体清晰度：签到大量的 6~7pt 小字曾看不清；守住提档后的字号/亮度 ——
        {
            NSString *csrc = [NSString stringWithContentsOfFile:
                              [root stringByAppendingPathComponent:@"credits_view.m"]
                                                       encoding:NSUTF8StringEncoding error:NULL];
            Say(csrc.length > 0, @"读到了 credits_view.m 源码（字体断言的前提）");
            Say([csrc containsString:@"Mono(7.8, NSFontWeightMedium)"]
                && [csrc containsString:@"systemFontOfSize:7.4 weight:NSFontWeightSemibold"]
                && [csrc containsString:@"MonoDigits(9.2, NSFontWeightBold)"]
                && [csrc containsString:@"Mono(7.2, NSFontWeightMedium)"]
                && [csrc containsString:@"Mono(7.0, NSFontWeightSemibold)"]
                && [csrc containsString:@"systemFontOfSize:11.0 weight:NSFontWeightSemibold"]
                && [csrc containsString:@"Mono(8.0, NSFontWeightSemibold)"]
                && [csrc containsString:@"Mono(8.0, actionable ?"],
                @"签到小字清晰化：副行 / 记录 / 日期 / 平台名 / 底栏 / 药丸全提字重并适度提字号");
            Say(![csrc containsString:@"NSFontWeightRegular"],
                @"所有小字都不再使用 Regular 字重");
            Say([csrc containsString:@"NSFont *footFont = Mono(8.0, NSFontWeightSemibold);"],
                @"底栏守在 8.0，避免 Qoder 最长文案「明日 10:00 刷新」被截断");
            Say([csrc containsString:@"colorWithAlphaComponent:0.86"]
                && [csrc containsString:@"colorWithAlphaComponent:0.88"]
                && [csrc containsString:@"colorWithAlphaComponent:0.90"],
                @"签到副标签对比度提到 paper 0.86~0.90");
            Say([csrc containsString:@"kOpenButtonWidth = 34.0"]
                && [csrc containsString:@"NSBezierPath *arrow"]
                && ![csrc containsString:@"kOpenButtonText"],
                @"打开按钮 34×20 已矢量图标化，按钮上不再有文字");
            Say(![csrc containsString:@"NSBezierPath *frame"],
                @"外链图标已去掉方框，只留与卡片描边同档的细 ↗ 箭头");
            Say([csrc containsString:@"drawExpiryBreathInRect"]
                && [csrc containsString:@"CreditsExpiryBreath"]
                && ![csrc containsString:@"drawExpiryTrackForSlot"],
                @"到期动效是边框呼吸灯，不含掠光 dash 或底栏余量轨");
            Say([csrc containsString:@"case DeskCreditsSlotKindSigned: return @\"已签到\""]
                && [csrc containsString:@"case DeskCreditsSlotKindClaimed: return @\"已领取\""]
                && [csrc containsString:@"case DeskCreditsSlotKindPending: return @\"签到\""],
                @"胶囊：完成态写结果、待签仍是「签到」、Qoder 沿用「已领取」");
        }

        // —— MiniMax 三数值副行 + WorkBuddy 72h 到期积分 ——
        {
            NSTimeInterval now = [NSDate date].timeIntervalSince1970;

            Say(DeskWorkbuddyInExpiringWindow(now + 3600, now), @"到期窗口：1 小时后算入");
            Say(DeskWorkbuddyInExpiringWindow(now + DeskWorkbuddyExpiringWindow, now),
                @"到期窗口：正好 72h 算入（闭区间）");
            Say(!DeskWorkbuddyInExpiringWindow(now + DeskWorkbuddyExpiringWindow + 1, now),
                @"到期窗口：超过 72h 不算");
            Say(!DeskWorkbuddyInExpiringWindow(now - 1, now), @"到期窗口：已过期不算");
            Say(!DeskWorkbuddyInExpiringWindow(0, now), @"到期窗口：无到期时间不算");

            NSDictionary *expiringJSON = @{
                @"code": @0,
                @"data": @{ @"Response": @{ @"Data": @{ @"Accounts": @[
                    @{ @"PackageName": @"活动赠送",
                       @"CapacitySizePrecise": @500, @"CapacityUsedPrecise": @100,
                       @"CapacityRemainPrecise": @400,
                       @"DeductionEndTime": @(now + 2 * 86400) },
                    @{ @"PackageName": @"月度循环",
                       @"CycleCapacitySizePrecise": @2000, @"CycleCapacityUsedPrecise": @500,
                       @"CycleCapacityRemainPrecise": @1500,
                       @"CycleEndTime": @(now + 86400),
                       @"DeductionEndTime": @(now + 32 * 86400) },
                    @{ @"PackageName": @"已过期包",
                       @"CapacitySizePrecise": @900, @"CapacityUsedPrecise": @100,
                       @"CapacityRemainPrecise": @800,
                       @"DeductionEndTime": @(now - 86400) }
                ] } } }
            };
            DeskWorkbuddySnapshot *ew = [DeskWorkbuddySnapshot new];
            ew.hasToken = YES;
            ew.host = @"www.codebuddy.cn";
            ew.source = @"browser";
            ew.phase = DeskWorkbuddyPhaseReady;
            ew.hasStatus = YES;
            ew.activityEnabled = YES;
            ew.streakDays = 3;
            ew.dailyCredit = 100;
            ew.lastSyncAt = now;
            NSError *ee = nil;
            Say(DeskWorkbuddyApplyResource(ew, expiringJSON, &ee),
                @"到期聚合 JSON 能解析（%@）", ee.localizedDescription ?: @"ok");
            Say(fabs(ew.expiring3dAmount - 400) < 0.01,
                @"只累计非循环包 400（实际 %.0f）", ew.expiring3dAmount);
            Say(fabs(ew.expiring3dNearestAt - (now + 2 * 86400)) < 1.0,
                @"最近到期取非循环包的 2 天后，不是循环包的 1 天后");
            Say(fabs(ew.balance - 1900) < 0.01,
                @"余额仍是 400 + 1,500 = 1,900，过期包排除（实际 %.0f）", ew.balance);
            Say([ew.expiring3dDetail containsString:@"活动赠送"]
                && [ew.expiring3dDetail containsString:@"抵扣截止"],
                @"逐包明细写明活动赠送 / 抵扣截止（%@）", ew.expiring3dDetail);
            Say([ew.expiring3dCycleResetText containsString:@"周期重置"],
                @"循环包只提示周期重置，不进金额（%@）", ew.expiring3dCycleResetText);

            DeskWorkbuddySnapshot *restored =
                [DeskWorkbuddySnapshot snapshotWithDictionary:[ew dictionaryRepresentation]];
            Say(fabs(restored.expiring3dAmount - 400) < 0.01
                && [restored.expiring3dDetail isEqualToString:ew.expiring3dDetail]
                && [restored.expiring3dCycleResetText isEqualToString:ew.expiring3dCycleResetText]
                && fabs(restored.expiring3dNearestAt - ew.expiring3dNearestAt) < 0.01,
                @"到期字段（含最近到期时间戳）序列化往返不丢");

            NSDictionary *farJSON = LoadJSON([mock stringByAppendingPathComponent:
                                              @"workbuddy_resource.json"]);
            DeskWorkbuddySnapshot *fw = [DeskWorkbuddySnapshot new];
            fw.hasToken = YES;
            Say(DeskWorkbuddyApplyResource(fw, farJSON, NULL),
                @"现有 mock（2030 / 2100 到期）能解析");
            Say(fabs(fw.expiring3dAmount) < 0.01 && fw.expiring3dDetail.length == 0,
                @"远期到期 → 空态：金额 0、无明细");

            DeskCreditsSnapshot *mmBase = [DeskCreditsSnapshot new];
            mmBase.authorized = YES;
            DeskCreditsSnapshot *mmSnap = DeskCreditsSnapshotByApplyingStatus(mmBase, statusJSON, NULL);
            DeskCreditsApplyMembership(mmSnap, balanceJSON, NULL);
            DeskCreditsView *bv = [[DeskCreditsView alloc] initWithFrame:
                                   NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [bv updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mmSnap
                               trae:nil qoder:nil workbuddy:ew]];
            NSString *sub = [bv subLineTextForVerify:3];
            Say([sub containsString:@"免费 14,817"] && [sub containsString:@"购买 0"],
                @"MiniMax 副行三段可断言：总额在主读数、免费/购买在副行（%@）", sub);
            Say([[bv planTextForVerify:3] containsString:@"独立 OAuth"],
                @"planLine 语义未被污染，仍是套餐 / 接入方式");
            Say([[bv statusTextForVerify:3] isEqualToString:@"已签 +1,000"],
                @"MiniMax 状态行不受副行改动影响");
            Say([[bv pillTextForVerify:3] isEqualToString:@"已签到"],
                @"完成态胶囊写「已签到」（%@）", [bv pillTextForVerify:3]);
            Say(![[bv pillTextForVerify:4] containsString:@"已签到"],
                @"LongCat 胶囊不参与完成态改造（%@）", [bv pillTextForVerify:4]);
            Say([[bv expiringTextForVerify:1] isEqualToString:@"72h 400"],
                @"WorkBuddy 状态行日期位显示 72h 400（%@）", [bv expiringTextForVerify:1]);
            NSString *btip = [bv tooltipTextForVerify];
            Say([btip containsString:@"72h 内到期 400 积分"], @"悬停：到期总额");
            Say([btip containsString:@"活动赠送 400"], @"悬停：逐包明细");
            Say([btip containsString:@"周期重置"], @"悬停：循环包单列提示");

            [bv updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mmSnap
                               trae:nil qoder:nil workbuddy:fw]];
            Say([[bv expiringTextForVerify:1] length] == 0
                && ![[bv lastEventTextForVerify:1] containsString:@"72h"],
                @"空态：不渲染任何到期文字，日期位与现状一致");

            DeskCreditsSnapshot *unknown = [mmSnap copy];
            unknown.freeBalance = -1;
            unknown.purchasedBalance = -1;
            DeskCreditsView *uv = [[DeskCreditsView alloc] initWithFrame:
                                   NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            DeskCreditsCenterSnapshot *unknownCenter =
                [DeskCreditsCenterSnapshot centerWithMiniMax:unknown];
            [uv updateCenter:unknownCenter];
            DeskCreditsSlot *unknownSlot = [unknownCenter slotForPlatform:DeskCreditsPlatformMiniMax];
            Say([[uv subLineTextForVerify:3] isEqualToString:unknownSlot.planLine],
                @"两个拆分值都未知 → 副行回退到套餐行");
            unknown.freeBalance = 100;
            [uv updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:unknown]];
            Say([[uv subLineTextForVerify:3] containsString:@"购买 —"],
                @"单个拆分值未知时写「—」，不写成 0");
        }

        // —— 到期动效：余量轨 / 灯脉冲 / 紧迫度分级 / 帧表停表 ——
        {
            NSTimeInterval now = [NSDate date].timeIntervalSince1970;
            DeskCreditsSlot *u = [DeskCreditsSlot new];
            u.connected = YES;
            u.kind = DeskCreditsSlotKindSigned;
            u.balance = 1000;
            u.expiring3dAmount = 40;
            u.expiring3dNearestAt = now + 72 * 3600;
            Say(DeskCreditsExpiryUrgency(u, now) == 0, @"剩 72h 且仅占 4%% → 静默，帧表不动");
            u.expiring3dAmount = 80;
            Say(DeskCreditsExpiryUrgency(u, now) == 1, @"剩 72h 但占 8%% → 呼吸 4s");
            u.expiring3dAmount = 10;
            u.expiring3dNearestAt = now + 36 * 3600;
            Say(DeskCreditsExpiryUrgency(u, now) == 1, @"剩 36h → 呼吸 4s");
            u.expiring3dNearestAt = now + 12 * 3600;
            Say(DeskCreditsExpiryUrgency(u, now) == 2, @"剩 12h → 呼吸 2.5s");
            u.expiring3dNearestAt = now - 60;
            Say(DeskCreditsExpiryUrgency(u, now) == 0, @"已过期 → 静默");
            u.expiring3dNearestAt = 0;
            Say(DeskCreditsExpiryUrgency(u, now) == 0, @"无到期时间 → 静默");
            u.expiring3dAmount = 0;
            Say(!DeskCreditsSlotHasExpiring(u), @"无到期金额不算告警");
            u.expiring3dAmount = 80;
            u.kind = DeskCreditsSlotKindNeedsAuth;
            Say(!DeskCreditsSlotHasExpiring(u), @"未授权态不算告警");

            DeskCreditsSnapshot *m2 = [DeskCreditsSnapshot new];
            m2.authorized = YES;
            DeskCreditsSnapshot *mm2 = DeskCreditsSnapshotByApplyingStatus(m2, statusJSON, NULL);
            DeskCreditsApplyMembership(mm2, balanceJSON, NULL);
            DeskCreditsView *anim = [[DeskCreditsView alloc] initWithFrame:
                                     NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            __block NSInteger wakes = 0;
            anim.onAnimationNeeded = ^{ wakes++; };
            [anim updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2]];
            Say(wakes == 0 && ![anim needsRedraw], @"无告警：不唤醒帧表且可停表");

            DeskWorkbuddySnapshot *aw = [DeskWorkbuddySnapshot new];
            aw.hasToken = YES;
            aw.host = @"www.codebuddy.cn";
            aw.phase = DeskWorkbuddyPhaseReady;
            aw.hasStatus = YES;
            aw.activityEnabled = YES;
            aw.balance = 1900;
            aw.expiring3dAmount = 400;
            aw.expiring3dNearestAt = now + 36 * 3600;
            aw.lastSyncAt = now;
            [anim updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2
                                trae:nil qoder:nil workbuddy:aw]];
            Say(wakes == 1, @"新告警出现时只唤醒一次帧表");
            [anim tick:1.0 / 60.0];
            Say([anim needsRedraw], @"呼吸期间帧表留着跑");
            Say([anim needsDisplayNow], @"相位档位跳变时标脏");
            Say(![anim needsDisplayNow], @"脏标记被消费，不重复重画");
            NSRect rr = [anim expiryRedrawRect];
            Say(NSWidth(rr) < kCreditsViewWidth / 2.0,
                @"只重绘命中槽，不刷整块 868×132（实际 %.0f）", NSWidth(rr));
            [anim setExpiryAnimationForVerify:0.35 urgency:1];
            Say(![anim needsDisplayNow], @"钉住预览帧后不再标脏");

            DeskWorkbuddySnapshot *quiet = [aw copy];
            quiet.balance = 10000;                       // 400 / 10000 = 4%，静默档
            quiet.expiring3dNearestAt = now + 72 * 3600;
            DeskCreditsView *cross = [[DeskCreditsView alloc] initWithFrame:
                                      NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            __block NSInteger crossWakes = 0;
            cross.onAnimationNeeded = ^{ crossWakes++; };
            [cross updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2
                                 trae:nil qoder:nil workbuddy:quiet]];
            Say(crossWakes == 1 && ![cross needsRedraw],
                @"静默档：新告警唤醒一次帧表，随后可停表");
            quiet.expiring3dNearestAt = now + 36 * 3600;  // 时间跨进 24–48h 档
            [cross updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2
                                 trae:nil qoder:nil workbuddy:quiet]];
            Say(crossWakes == 2 && [cross needsRedraw],
                @"跨进呼吸档时再次唤醒帧表，且不重播入场动画");

            // LongCat：按 remainingToken 聚合 72h 内到期（相对当前时间构造，不依赖 mock 固定日期）
            NSTimeInterval lcNow = [NSDate date].timeIntervalSince1970;
            NSDateFormatter *lf = [NSDateFormatter new];
            lf.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
            lf.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:28800];
            lf.dateFormat = @"yyyy-MM-dd HH:mm:ss";
            NSString *lcEff = [lf stringFromDate:[NSDate dateWithTimeIntervalSince1970:lcNow - 86400]];
            NSString *lcE1 = [lf stringFromDate:[NSDate dateWithTimeIntervalSince1970:lcNow + 34 * 3600]];
            NSString *lcE2 = [lf stringFromDate:[NSDate dateWithTimeIntervalSince1970:lcNow + 67 * 3600]];
            NSDictionary *lcJSON = @{
                @"code": @0,
                @"data": @{
                    @"currentLot": @{ @"remainingToken": @81631, @"status": @"ACTIVE",
                                      @"effectiveTime": lcEff, @"expireTime": lcE1 },
                    @"otherLots": @[ @{ @"remainingToken": @5000000, @"status": @"ACTIVE",
                                        @"effectiveTime": lcEff, @"expireTime": lcE2 } ]
                }
            };
            DeskLongCatSnapshot *lc = [DeskLongCatSnapshot new];
            Say(DeskLongCatApplySummary(lc, lcJSON, lcNow, NULL),
                @"LongCat 两包都在 72h 内，能解析");
            Say(fabs(lc.expiring3dAmount - 5081631) < 1.0,
                @"LongCat 累计 5,081,631 TOKEN（实际 %.0f）", lc.expiring3dAmount);
            Say(fabs(lc.expiring3dNearestAt - (lcNow + 34 * 3600)) < 2.0,
                @"LongCat 最近到期取 34h 那包");
            Say([lc.expiring3dDetail containsString:@"当前包"]
                && [lc.expiring3dDetail containsString:@"待用包"],
                @"LongCat 逐包明细齐全（%@）", lc.expiring3dDetail);
            DeskLongCatSnapshot *lcBack =
                [DeskLongCatSnapshot snapshotWithDictionary:[lc dictionaryRepresentation]];
            Say(fabs(lcBack.expiring3dAmount - 5081631) < 1.0
                && fabs(lcBack.expiring3dNearestAt - lc.expiring3dNearestAt) < 0.01
                && [lcBack.expiring3dDetail isEqualToString:lc.expiring3dDetail],
                @"LongCat 到期字段序列化往返不丢");

            DeskLongCatSnapshot *lcs = [lc copy];
            lcs.hasSession = YES;
            lcs.phase = DeskLongCatPhaseReady;
            lcs.balance = 5081631;
            lcs.currentBalance = 81631;
            lcs.queuedBalance = 5000000;
            DeskCreditsCenterSnapshot *lcc =
                [DeskCreditsCenterSnapshot centerWithMiniMax:mm2 trae:nil qoder:nil
                                                   workbuddy:nil longcat:lcs];
            DeskCreditsSlot *lslot = [lcc slotForPlatform:DeskCreditsPlatformLongCat];
            Say(DeskCreditsSlotHasExpiring(lslot) && DeskCreditsExpiryUrgency(lslot, lcNow) > 0,
                @"LongCat 槽命中到期告警与边框呼吸");
            Say([lslot.footerText containsString:@"72h"]
                && [lslot.footerText containsString:@"TOKEN"],
                @"LongCat 底栏写 72h 金额（%@）", lslot.footerText);
            // 底栏的到期金额要单独一段：只给金额染琥珀，单位 TOKEN 仍用纸色。
            Say([lslot.footerExpiryAmount isEqualToString:@"72h 508.16万"]
                && [lslot.footerText isEqualToString:@"72h 508.16万 TOKEN"],
                @"LongCat 底栏到期金额单独成段（%@ / %@）",
                lslot.footerExpiryAmount, lslot.footerText);
            DeskCreditsView *lcview = [[DeskCreditsView alloc] initWithFrame:
                                       NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [lcview updateCenter:lcc];
            Say([[lcview tooltipTextForVerify] containsString:@"72h 内到期 508.16万 TOKEN"],
                @"LongCat 悬停详情写到期总额");
            Say([[lcview footerExpiryAmountForVerify:4] isEqualToString:@"72h 508.16万"],
                @"视图能取到底栏的到期金额段（%@）", [lcview footerExpiryAmountForVerify:4]);

            // —— 多槽同时到期：每一格都要在自己的重绘区内，紧迫度取最急的那档 ——
            // WorkBuddy(槽1) 剩 48h 走常规档，LongCat(槽4) 剩 10h 走紧急档。
            // 现状只认第一个到期槽，LongCat 会落在重绘区外（灯卡住不呼吸），
            // 且紧迫度被 WorkBuddy 稀释成常规档。
            DeskWorkbuddySnapshot *wbExpiring = [DeskWorkbuddySnapshot new];
            wbExpiring.hasToken = YES;
            wbExpiring.host = @"www.codebuddy.cn";
            wbExpiring.phase = DeskWorkbuddyPhaseReady;
            wbExpiring.hasStatus = YES;
            wbExpiring.balance = 1900;
            wbExpiring.expiring3dAmount = 400;
            wbExpiring.expiring3dNearestAt = now + 48 * 3600;
            wbExpiring.lastSyncAt = now;
            DeskLongCatSnapshot *lcUrgent = [lc copy];
            lcUrgent.hasSession = YES;
            lcUrgent.phase = DeskLongCatPhaseReady;
            lcUrgent.balance = 5081631;
            lcUrgent.currentBalance = 81631;
            lcUrgent.queuedBalance = 5000000;
            lcUrgent.expiring3dNearestAt = now + 10 * 3600;
            DeskCreditsCenterSnapshot *multiCenter =
                [DeskCreditsCenterSnapshot centerWithMiniMax:mm2 trae:nil qoder:nil
                                                   workbuddy:wbExpiring longcat:lcUrgent];
            DeskCreditsView *mv = [[DeskCreditsView alloc] initWithFrame:
                                   NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
            [mv updateCenter:multiCenter];
            NSRect multiRedraw = [mv expiryRedrawRect];
            Say(NSIntersectsRect(multiRedraw, [mv slotRectForVerify:4]),
                @"多槽同时到期时 LongCat 也在重绘区内（重绘区 %@）", NSStringFromRect(multiRedraw));
            Say(NSIntersectsRect(multiRedraw, [mv slotRectForVerify:1]),
                @"多槽同时到期时 WorkBuddy 也在重绘区内");
            Say([mv expiryUrgencyForVerify] == 2,
                @"多槽同时到期时取最紧迫档（实际 %ld）", (long)[mv expiryUrgencyForVerify]);

            NSString *msrc = [NSString stringWithContentsOfFile:
                              [root stringByAppendingPathComponent:@"main.m"]
                                                       encoding:NSUTF8StringEncoding error:NULL];
            Say([msrc containsString:@"[cv tick:dt]"]
                && [msrc containsString:@"setNeedsDisplayInRect:[cv expiryRedrawRect]"],
                @"共享帧表已接入签到呼吸灯，且是局部重绘");

            // 边框呼吸：相位随 tick 推进、钉帧可用、空态不出动画
            [lcview updateCenter:lcc];
            [lcview tick:1.0 / 60.0];
            double ph1 = [lcview expirySheenPhaseForVerify:4];
            for (int k = 0; k < 30; k++) [lcview tick:1.0 / 60.0];
            double ph2 = [lcview expirySheenPhaseForVerify:4];
            Say(ph1 >= 0 && ph2 > ph1 && ph2 < 1.0,
                @"呼吸相位随帧表推进（%.3f → %.3f）", ph1, ph2);
            [lcview setExpiryAnimationForVerify:0.35 urgency:2];
            Say(fabs([lcview expirySheenPhaseForVerify:4] - 0.35) < 0.001
                && [lcview expiryUrgencyForVerify] == 2,
                @"预览可钉住呼吸相位与紧迫度");

            // —— 到期光影：离屏真渲染一次，检查光影层数与球面高光 ——
            // 探针统计的是「这一帧实际画了什么」，所以必须先渲染才有效。
            [lcview setExpiryAnimationForVerify:0.35 urgency:2];
            RenderCreditsView(lcview);
            Say([lcview expiryHaloLayerCountForVerify] == 4,
                @"到期光影是四层结构（外晕/内辉/光键/描边，实际 %ld 层）",
                (long)[lcview expiryHaloLayerCountForVerify]);
            Say([lcview expiryLampHasSpecularForVerify],
                @"状态灯有球面高光，不再是硬边方块");
            // 无告警时不画光影：层数归零，避免留下残影
            [lcview updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2]];
            RenderCreditsView(lcview);
            Say([lcview expiryHaloLayerCountForVerify] == 0
                && ![lcview expiryLampHasSpecularForVerify],
                @"无告警时不画到期光影");
            [lcview updateCenter:[DeskCreditsCenterSnapshot centerWithMiniMax:mm2]];
            Say([lcview expirySheenPhaseForVerify:4] < 0 && [lcview expiryUrgencyForVerify] == 0,
                @"无告警不出呼吸动画");
        }

        VerifyTraeRenew();

        printf("\n%s 签到断言：%d 项失败\n", gFailures == 0 ? "全部通过。" : "有失败项。", gFailures);
    }
    return gFailures == 0 ? 0 : 1;
}
