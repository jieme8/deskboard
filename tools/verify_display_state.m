// 合盖压 0 策略断言：纯函数逐拍核对（不碰真实背光）。
// 语义：状态式 —— 合盖且亮于 0 就压 0 并记原值；开盖恢复记值；未知不动。
// 用法：verify_display_state
#import <Foundation/Foundation.h>
#import <math.h>
#import "display_state.h"

static int gFail = 0, gPass = 0;
static void eqLong(long got, long want, NSString *what) {
    if (got == want) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %ld 实得 %ld\n", what.UTF8String, want, got);
}
static void eqD(double got, double want, NSString *what) {
    if (fabs(got - want) < 0.005) { gPass++; return; }
    gFail++;
    fprintf(stderr, "FAIL  %s\n      期望 %.3f 实得 %.3f\n", what.UTF8String, want, got);
}

static DeskLidDimAction Run(BOOL nowKnown, BOOL nowClosed, double nowBright,
                            double saved, double *newSaved) {
    return DeskLidDimPolicy(nowKnown, nowClosed, nowBright, saved, newSaved);
}

int main(void) {
    @autoreleasepool {
        double ns = -2;

        // 合盖且亮于 0：压 0，记原值（启动拍同样执行 —— 状态语义）
        ns = -2;
        eqLong((long)Run(YES, YES, 0.06, -1, &ns), (long)DeskLidDimActionDimToZero,
               @"合盖 6%：压 0");
        eqD(ns, 0.06, @"压 0 前记下原值");

        // 合盖但本来就是 0：不重复写，已有记值不动（负向对照）
        ns = -2;
        eqLong((long)Run(YES, YES, 0.0, 0.7, &ns), (long)DeskLidDimActionNone,
               @"合盖但亮度 0：不重复写");
        eqD(ns, 0.7, @"亮度 0 时不覆盖旧记值");

        // 合盖期间手动调亮：再压回去，记值跟着更新（状态语义的核心）
        ns = -2;
        eqLong((long)Run(YES, YES, 0.2, 0.7, &ns), (long)DeskLidDimActionDimToZero,
               @"合盖期间调到 20%：再压 0");
        eqD(ns, 0.2, @"记值更新为最新想用的亮度");

        // 开盖有记值：恢复，记值清空
        ns = -2;
        eqLong((long)Run(YES, NO, 0.0, 0.8, &ns), (long)DeskLidDimActionRestore,
               @"开盖有记值：恢复");
        eqD(ns, -1, @"恢复后记值清空");

        // 开盖没记值：不乱补亮度（负向对照）
        ns = -2;
        eqLong((long)Run(YES, NO, 0.3, -1, &ns), (long)DeskLidDimActionNone,
               @"开盖没记值：不动作");
        eqD(ns, -1, @"没记值时 saved 不变");

        // 盖子状态未知：不动作（负向对照）
        ns = -2;
        eqLong((long)Run(NO, YES, 0.8, -1, &ns), (long)DeskLidDimActionNone,
               @"盖子未知：不动作");
        ns = -2;
        eqLong((long)Run(NO, NO, 0.8, 0.7, &ns), (long)DeskLidDimActionNone,
               @"盖子未知：也不触发恢复");

        // 空指针容错：newSaved 传 NULL 不崩，照常返回动作
        eqLong((long)Run(YES, YES, 0.8, -1, NULL), (long)DeskLidDimActionDimToZero,
               @"newSaved=NULL 也能返回动作");

        // —— 变化判定 + 写后同步缓存：系统还原亮度后必须能再次触发压 0（回归今天 08:38:56 卡 6% 的 bug）——
        // 写完压 0 把缓存同步为 0；系统还原回 6% 时判成「变化」→ 回调 → 策略再次 DimToZero。
        eqLong(DeskDisplayStateChanged(0.0625, YES, YES, 0.0, YES, YES), 1,
               @"缓存 0 → 读回 6%：判变化（会重试压 0）");
        // 旧行为对照：缓存停在 6%，读回 6% 被判没变化 → 永远不重试（证明必须同步缓存）
        eqLong(DeskDisplayStateChanged(0.0625, YES, YES, 0.0625, YES, YES), 0,
               @"缓存 6% → 读回 6%：旧口径不回调（负向对照）");
        eqLong(DeskDisplayStateChanged(0.0, YES, YES, 0.0, YES, YES), 0,
               @"压 0 成功：读回 0 与缓存一致不重复回调");
        eqLong(DeskDisplayStateChanged(0.003, YES, YES, 0.0, YES, YES), 0,
               @"阈值内抖动不算变化");
        eqLong(DeskDisplayStateChanged(0.8, YES, NO, 0.8, YES, YES), 1,
               @"盖子开合变化算变化");
        eqLong(DeskDisplayStateChanged(0.8, YES, YES, -1, YES, YES), 1,
               @"从未知变可读算变化");
        eqLong(DeskDisplayStateChanged(0.8, YES, YES, 0.8, NO, NO), 1,
               @"盖子从未知变已知算变化");

        // 写后缓存同步：写入值直接落进状态，下一次读回不同值才会触发重试
        DeskDisplayState *st = [DeskDisplayState new];
        eqD(st.brightness, -1, @"初始亮度未知");
        [st noteBrightnessWritten:0.0];
        eqD(st.brightness, 0.0, @"写 0 后缓存同步为 0");
        [st noteBrightnessWritten:0.85];
        eqD(st.brightness, 0.85, @"开盖恢复后缓存同步为原值");

        printf("verify_display_state: %d passed, %d failed\n", gPass, gFail);
        return gFail == 0 ? 0 : 1;
    }
}
