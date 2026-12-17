// probe_bright.m —— 一次性探针：各私有 API 在这台机器上能不能读到亮度、读到多少。
// 用法：clang -framework AppKit -framework IOKit probe_bright.m -o /tmp/probe_bright && /tmp/probe_bright
#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <math.h>

// 现代 SDK 的 IOGraphicsLib.h 不再导出这几个，手动声明（符号仍在 IOKit 里）。
typedef struct { float currentValue; float maxValue; float minValue; } IODisplayFloatParameter;
extern kern_return_t IODisplayGetFloatParameter(io_service_t, uint32_t, CFStringRef, IODisplayFloatParameter *);
#define kDisplayBrightness "brightness"

int main(void) {
    CGDirectDisplayID mainID = CGMainDisplayID();
    printf("main display = %u, builtin = %d\n", mainID, CGDisplayIsBuiltin(mainID));

    uint32_t n = 0;
    CGGetActiveDisplayList(0, NULL, &n);
    CGDirectDisplayID ids[16];
    CGGetActiveDisplayList(16, ids, &n);
    for (uint32_t i = 0; i < n; i++)
        printf("  active[%u] = %u builtin=%d\n", i, ids[i], CGDisplayIsBuiltin(ids[i]));

    // 1) CoreDisplay_Display_GetUserBrightness
    void *h1 = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY);
    printf("CoreDisplay dlopen = %p\n", h1);
    if (h1) {
        double (*f)(CGDirectDisplayID) = dlsym(h1, "CoreDisplay_Display_GetUserBrightness");
        printf("  GetUserBrightness = %p\n", (void *)f);
        if (f) printf("  brightness(main) = %f\n", f(mainID));
        void *all = dlsym(h1, "CoreDisplay_Display_GetUserBrightnesses");
        (void)all;
    }

    // 2) DisplayServicesGetBrightness
    void *h2 = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY);
    printf("DisplayServices dlopen = %p\n", h2);
    if (h2) {
        int (*g)(CGDirectDisplayID, float *) = dlsym(h2, "DisplayServicesGetBrightness");
        printf("  GetBrightness = %p\n", (void *)g);
        if (g) {
            float b = -1;
            int r = g(mainID, &b);
            printf("  GetBrightness(main) r=%d b=%f\n", r, b);
        }
    }

    // 3) IODisplayGetFloatParameter（kDisplayBrightness）
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    io_service_t s = CGDisplayIOServicePort(mainID);
#pragma clang diagnostic pop
    printf("IOServicePort = %u\n", s);
    if (s) {
        IODisplayFloatParameter d = {0};
        kern_return_t kr = IODisplayGetFloatParameter(s, 0, CFSTR(kDisplayBrightness), &d);
        printf("  IODisplayGetFloatParameter kr=%d value=%f\n", kr, d.currentValue);
        IOObjectRelease(s);
    }
    return 0;
}
