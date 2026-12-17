#import "display_state.h"
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <math.h>

// 采样节奏：10s（与 _monitorSampleTimer 同档）。亮度是慢变量，纯读一次 dlsym 函数，成本可忽略。
static const NSTimeInterval kDeskBrightnessSampleInterval = 10.0;
// 判「变了」的阈值：1% 以下的抖动不惊动卡片。
static const double kDeskBrightnessEpsilon = 0.005;

// 只读内建屏：外接/虚拟屏没有可靠的软件亮度读数（DDC 不可指望），按口径报未知。
static int (*DeskSetB)(uint32_t, float) = NULL;

// 内建屏 ID：读写共用同一目标（外接屏没有可靠的软件亮度接口）。
// 拿不到内建屏返回 0。
static CGDirectDisplayID DeskBuiltinDisplayID(void) {
    CGDirectDisplayID ids[8];
    uint32_t n = 0;
    if (CGGetActiveDisplayList(8, ids, &n) != kCGErrorSuccess) return 0;
    for (uint32_t i = 0; i < n; i++) {
        if (CGDisplayIsBuiltin(ids[i])) return ids[i];
    }
    return 0;
}

static double DeskReadBrightness(void) {
    static int (*getB)(uint32_t, float *) = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                         RTLD_LAZY);
        if (h) {
            getB = (int (*)(uint32_t, float *))dlsym(h, "DisplayServicesGetBrightness");
            DeskSetB = (int (*)(uint32_t, float))dlsym(h, "DisplayServicesSetBrightness");
        }
    });
    if (!getB) return -1;
    CGDirectDisplayID target = DeskBuiltinDisplayID();
    if (!target) return -1;
    float f = -1;
    if (getB((uint32_t)target, &f) != 0) return -1;
    if (isnan(f) || f < 0.0f || f > 1.0f) return -1;
    return (double)f;
}

// 盖子开合：IOPMrootDomain 的 AppleClamshellState（YES=合盖）。读不到就报未知。
static BOOL DeskReadLidState(BOOL *known) {
    *known = NO;
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"));
    if (!s) return NO;
    CFTypeRef v = IORegistryEntryCreateCFProperty(s, CFSTR("AppleClamshellState"), kCFAllocatorDefault, 0);
    IOObjectRelease(s);
    if (!v || CFGetTypeID(v) != CFBooleanGetTypeID()) {
        if (v) CFRelease(v);
        return NO;
    }
    BOOL closed = CFBooleanGetValue((CFBooleanRef)v);
    CFRelease(v);
    *known = YES;
    return closed;
}

@interface DeskDisplayState ()
@property (nonatomic, assign) double brightness;
@property (nonatomic, assign) BOOL lidKnown;
@property (nonatomic, assign) BOOL lidClosed;
@property (nonatomic, copy) DeskDisplayStateHandler handler;
@property (nonatomic, strong) NSTimer *sampleTimer;
@end

@implementation DeskDisplayState

- (instancetype)init {
    if ((self = [super init])) {
        _brightness = -1;
        _lidKnown = NO;
    }
    return self;
}

- (void)startWithHandler:(DeskDisplayStateHandler)handler {
    self.handler = handler;
    [self refreshNow];
    [self.sampleTimer invalidate];
    self.sampleTimer = [NSTimer scheduledTimerWithTimeInterval:kDeskBrightnessSampleInterval
                                                        target:self
                                                      selector:@selector(sampleTick:)
                                                      userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:self.sampleTimer forMode:NSRunLoopCommonModes];
    [[[NSWorkspace sharedWorkspace] notificationCenter] addObserver:self
                                                          selector:@selector(refreshNow)
                                                              name:NSWorkspaceDidWakeNotification
                                                            object:nil];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(refreshNow)
                                                 name:NSApplicationDidChangeScreenParametersNotification
                                               object:nil];
}

- (void)sampleTick:(NSTimer *)t { (void)t; [self refreshNow]; }
- (void)refreshNow {
    double v = DeskReadBrightness();
    BOOL lidKnown = NO;
    BOOL lidClosed = DeskReadLidState(&lidKnown);
    if (!DeskDisplayStateChanged(v, lidKnown, lidClosed,
                                 self.brightness, self.lidKnown, self.lidClosed)) return;
    self.brightness = v;
    self.lidKnown = lidKnown;
    self.lidClosed = lidClosed;
    if (self.handler) self.handler(v, lidKnown, lidClosed);
}

- (void)noteBrightnessWritten:(double)value {
    self.brightness = (value >= 0) ? MIN(1.0, value) : value;
}

- (void)refreshAfterDelay:(NSTimeInterval)delay {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ [weakSelf refreshNow]; });
}

@end

BOOL DeskDisplayStateChanged(double brightness, BOOL lidKnown, BOOL lidClosed,
                             double prevBrightness, BOOL prevLidKnown, BOOL prevLidClosed) {
    BOOL bKnown = (brightness >= 0), wasKnown = (prevBrightness >= 0);
    BOOL bChanged = (bKnown != wasKnown) || (bKnown && fabs(brightness - prevBrightness) >= kDeskBrightnessEpsilon);
    BOOL lChanged = (lidKnown != prevLidKnown) || (lidKnown && lidClosed != prevLidClosed);
    return bChanged || lChanged;
}

BOOL DeskSetDisplayBrightness(double value) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ (void)DeskReadBrightness(); });   // 顺手完成 dlsym
    if (!DeskSetB) return NO;
    if (isnan(value)) return NO;
    CGDirectDisplayID target = DeskBuiltinDisplayID();
    if (!target) return NO;   // 没有内建屏：不拿主屏顶替
    float f = (float)MIN(1.0, MAX(0.0, value));
    return DeskSetB((uint32_t)target, f) == 0;
}

DeskLidDimAction DeskLidDimPolicy(BOOL nowKnown, BOOL nowClosed,
                                  double nowBrightness, double savedBrightness,
                                  double *newSavedBrightness) {
    if (newSavedBrightness) *newSavedBrightness = savedBrightness;
    if (!nowKnown) return DeskLidDimActionNone;                 // 盖子状态未知：不动作
    if (nowClosed) {                                            // 合盖期间持续生效
        if (nowBrightness > 0.005) {
            if (newSavedBrightness) *newSavedBrightness = nowBrightness;
            return DeskLidDimActionDimToZero;
        }
        return DeskLidDimActionNone;                            // 本来就是 0，不重复写
    }
    if (savedBrightness >= 0) {                                 // 开盖：有记值就恢复
        if (newSavedBrightness) *newSavedBrightness = -1;
        return DeskLidDimActionRestore;
    }
    return DeskLidDimActionNone;                                // 开盖且没记值：不动
}
