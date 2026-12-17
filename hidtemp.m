#import "hidtemp.h"
#import <dlfcn.h>

typedef void *HIDClient;
typedef void *HIDService;
typedef void *HIDEvent;
typedef uint32_t HIDEventType;
typedef uint32_t HIDEventField;
enum { kTempType = 15 };                      // kIOHIDEventTypeTemperature
enum { kTempField = (15 << 16) };             // kIOHIDEventFieldTemperatureLevel

static HIDClient   (*CreateClient)(CFAllocatorRef);
static int         (*SetMatching)(HIDClient, CFDictionaryRef);
static CFArrayRef  (*CopyServices)(HIDClient);
static CFTypeRef   (*CopyProperty)(HIDService, CFStringRef);
static HIDEvent    (*CopyEvent)(HIDService, HIDEventType, int32_t, int64_t);
static double      (*GetFloat)(HIDEvent, HIDEventField);

static HIDClient _client;
static BOOL _tried;

// 温度传感器服务表只在开机/解睡时变，但每次 ReadTemp 都从 IOHIDEventSystem 全量枚举
// （CopyServices + 逐个 CopyProperty/CopyEvent）实测要几十毫秒。这里把匹配到的
// CPU(PMU tdie) / SSD(NAND) 服务指针缓存下来，后续只问这几路传感器；60 秒或服务消失时重扫。
enum { kMaxCachedSensors = 32 };
static CFArrayRef _cachedServices;
static HIDService _cpuServices[kMaxCachedSensors];
static HIDService _ssdServices[kMaxCachedSensors];
static int _cpuServiceCount;
static int _ssdServiceCount;
static CFAbsoluteTime _cacheAt;

static void Init(void) {
    if (_tried) return;
    _tried = YES;
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW);
    if (!h) return;
    CreateClient  = dlsym(h, "IOHIDEventSystemClientCreate");
    SetMatching   = dlsym(h, "IOHIDEventSystemClientSetMatching");
    CopyServices  = dlsym(h, "IOHIDEventSystemClientCopyServices");
    CopyProperty  = dlsym(h, "IOHIDServiceClientCopyProperty");
    CopyEvent     = dlsym(h, "IOHIDServiceClientCopyEvent");
    GetFloat      = dlsym(h, "IOHIDEventGetFloatValue");
    if (!CreateClient || !CopyServices || !CopyEvent || !GetFloat) return;

    _client = CreateClient(kCFAllocatorDefault);
    if (!_client) return;
    // 只匹配温度类传感器：usage page 0xFF00 / usage 5（IORegistry 里那些 PMU 传感器的声明）
    NSDictionary *match = @{ (__bridge NSString *)CFSTR("PrimaryUsagePage"): @(0xFF00),
                             (__bridge NSString *)CFSTR("PrimaryUsage"): @(5) };
    if (SetMatching) SetMatching(_client, (__bridge CFDictionaryRef)match);
}

static void RefreshServiceCache(void) {
    if (!CopyServices) return;
    CFArrayRef fresh = CopyServices(_client);
    if (!fresh) return;
    HIDService cpu[kMaxCachedSensors], ssd[kMaxCachedSensors];
    int nc = 0, ns = 0;
    CFIndex n = CFArrayGetCount(fresh);
    for (CFIndex i = 0; i < n; i++) {
        HIDService svc = (HIDService)CFArrayGetValueAtIndex(fresh, i);
        if (!CopyProperty) break;
        CFTypeRef p = CopyProperty(svc, CFSTR("Product"));
        if (!p) continue;
        NSString *product = (__bridge_transfer NSString *)p;
        if (product.length == 0) continue;
        if ([product hasPrefix:@"PMU tdie"]) {
            if (nc < kMaxCachedSensors) cpu[nc++] = svc;
        } else if ([product containsString:@"NAND"]) {
            if (ns < kMaxCachedSensors) ssd[ns++] = svc;
        }
    }
    if (_cachedServices) CFRelease(_cachedServices);
    _cachedServices = fresh;             // 持有数组，缓存的 HIDService 指针才有效
    memcpy(_cpuServices, cpu, sizeof(HIDService) * (size_t)nc);
    memcpy(_ssdServices, ssd, sizeof(HIDService) * (size_t)ns);
    _cpuServiceCount = nc;
    _ssdServiceCount = ns;
    _cacheAt = CFAbsoluteTimeGetCurrent();
}

static void EnsureServiceCache(void) {
    Init();
    if (!_client) return;
    if (!_cachedServices || CFAbsoluteTimeGetCurrent() - _cacheAt >= 60.0)
        RefreshServiceCache();
}

static double ReadMaxOf(HIDService *list, int count) {
    double best = -1;
    for (int i = 0; i < count; i++) {
        HIDEvent ev = CopyEvent(list[i], kTempType, 0, 0);
        if (!ev) continue;
        double v = GetFloat(ev, kTempField);
        CFRelease(ev);
        if (!(v > -20.0 && v < 130.0)) continue;      // 滤掉 -9201 这类未接线的哨兵值
        if (v > best) best = v;
    }
    return best;
}

void DeskReadTemps(double *cpuOut, double *ssdOut) {
    EnsureServiceCache();
    double cpu = -1, ssd = -1;
    if (_client && _cachedServices) {
        cpu = ReadMaxOf(_cpuServices, _cpuServiceCount);
        ssd = ReadMaxOf(_ssdServices, _ssdServiceCount);
        // 两路都没读到（服务重建 / 解睡后句柄失效）：下一拍强制重扫一次
        if (cpu < 0 && ssd < 0) {
            RefreshServiceCache();
            cpu = ReadMaxOf(_cpuServices, _cpuServiceCount);
            ssd = ReadMaxOf(_ssdServices, _ssdServiceCount);
        }
    }
    if (cpuOut) *cpuOut = cpu;
    if (ssdOut) *ssdOut = ssd;
}

double DeskReadCPUTemp(void) {
    double cpu = -1, ssd = -1;
    DeskReadTemps(&cpu, &ssd);
    return cpu;
}

double DeskReadSSDTemp(void) {
    double cpu = -1, ssd = -1;
    DeskReadTemps(&cpu, &ssd);
    return ssd;
}
