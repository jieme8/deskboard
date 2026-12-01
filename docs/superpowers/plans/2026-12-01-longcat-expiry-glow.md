# LongCat 到期提醒光影效果优化 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 把签到小组件到期提醒的「光影」从现在的**一道描边**升级成**真的会发光的光**——有外晕、有内辉、有方向感、有球面灯芯；并修掉 LongCat 专属的两处实际缺陷（柔光晕根本没渲染出来、多槽同时到期时 LongCat 的灯不呼吸）。

**Architecture:** 只改 `credits_view.m` 的绘制层，不动数据模型、不动 `credits.h` 的紧迫度纯函数、不动 `main.m` 帧表。核心是把 `drawExpiryBreathInRect:` 的 NSShadow 叠层换成**手绘同心环**（`monitor_view.m` 告警灯已验证的同一套做法），并给状态灯补上球面结构。

**Tech Stack:** Objective-C / Foundation / AppKit，clang + ARC，macOS 13+，无第三方依赖。

**Spec:** 本文档 + `output/expiry-glow/before-after-longcat.png`（原型真渲染对比，仓库未改动时产出）。

**已确认决策:** 修掉 3 条基线失败断言（Task 0）· L3 光键层保留 · 紧急档用琥珀偏橙红 · 外晕外扩 5pt · 相位全局共用 · 手绘同心环不用 NSShadow。

---

## 一、诊断：现状为什么「不像光」

以下全部来自 `build/credits_preview_now/13-longcat-expiring.png` 的**像素实测**（2× 渲染，逐像素读值），不是主观判断。

### 1.1 四层 NSShadow 柔光晕 = 几乎不可见

现有实现（`credits_view.m:1182-1204`）在圆角矩形 path 上叠 4 层 `NSShadow`，blur 4/9/16/26、alpha 0.34/0.20/0.11/0.05。

实测 LongCat 槽右边框横向扫描（y=140，2× 像素坐标）：

| x | 颜色 | 说明 |
|---|---|---|
| 1386 | (1,5,11) | 槽内玻璃底 |
| 1390 | (139,112,69) | 描边本体 |
| 1392 | (156,128,81) | 描边本体（最亮） |
| 1394 | (14,23,32) | 已经掉回背景 |
| 1398 | (6,18,29) | 纯背景 |

**描边外 1px 就回到背景色**——所谓的「4 层同心柔光晕」在成片里根本看不见。用户看到的只是一根 1.3pt 的实心琥珀线。

更精确地看（取槽左侧间隙区最左端 x=1374 为零点基线，度量「琥珀超出量」= (R−B) − 基线(R−B)）：

| 距描边像素 | 现状 OLD | 原型 NEW |
|---|---|---|
| 1383 (−8px) | 1 | 3 |
| 1385 (−6px) | 1 | 5 |
| 1387 (−4px) | 0 | 7 |
| 1389 (−2px) | 1 | 15 |
| 1391 (描边) | 85 | 94 |

现状是**平的噪声**（0~1 的随机抖动，没有梯度）；原型是**单调上升的梯度**（3→5→7→15→94）。「有没有光晕」的判据就是这个梯度是否存在。

根因：`NSShadow` 作用在**描边**上时，阴影是这条 1.3pt 细线的模糊副本。1.3pt 的线配 26pt 的模糊半径，峰值 alpha 被摊薄到肉眼不可辨；再乘上 0.45+0.55b 的呼吸系数，实际 alpha 上限只有 0.15 左右。**方案与实现不匹配**：想要「面发光」，就不能靠给细线加阴影。

### 1.2 状态灯是「方糖」不是「灯」

现有实现是 `NSRectFill` 5×5 方形 + 一层方形 `NSShadow`（`credits_view.m:1237-1247`）。放大 16× 后实测：灯是**硬边直角方块**，阴影也是方形，边缘一条直线。

对比 `monitor_view.m:1171` 的 `drawAlertLamp:`：灯座暗边 + 灯芯 + 顶部白高光 + **同心圆柔光晕**——这是项目里**已经跑通并被验证**的做法（源码注释明确写了「NSGradient 的径向模式在这个部署目标下不可用；描边环看着是方框，实心矩形看着是方糖，只有从中心往外淡的圆才像光」）。签到期提醒**没有复用**它。

### 1.3 LongCat 专属缺陷 A：柔光晕没渲染出来

`DeskCreditsSlotHasExpiring(s)` 判定到期 → 触发 `drawExpiryBreathInRect:`。但**LongCat 的到期金额落在底栏**（`credits.m:996-1000`，因为 LongCat 没有状态行日期位），底栏文案是 `72h 508.16万 TOKEN`。

现状下 LongCat 槽**只**有边框线在动，**没有任何光晕**，且底栏的到期金额用的是普通纸色（`footColor` 只在 `loginWarn` / `Claim` 两种视觉下变琥珀，`credits_view.m:1401-1404`），**没有跟着发琥珀光**。也就是说用户看到的是「琥珀色边框 + 白色 72h 金额」，光和它所警示的那个数字之间没有任何视觉联系。

### 1.4 LongCat 专属缺陷 B：多槽同时到期时，LongCat 的灯不呼吸

`updateCenter:` 只取**第一个**到期槽的索引 `nowIndex`，据此算 `_expiryUrgency` 和 `_expiryRedrawRect`（`credits_view.m:393-408`）。`tick:` 同样只取第一个（`credits_view.m:437-441`）。

实测（`/tmp/proto/multislot_test.m`，构造 WorkBuddy 与 LongCat 同时到期）：

```
expiryRedrawRect = {{180.8, 8}, {164.8, 118}}   ← WorkBuddy(槽1)
slot1 rect = {{12, 10}, {160.8, 114}}
slot4 rect = {{695.2, 10}, {160.8, 114}}
→ LongCat(槽4) 矩形在重绘区内？ NO  ← 灯不呼吸
→ WorkBuddy(槽1) 矩形在重绘区内？ YES
```

`main.m:3805` 只刷 `[cv expiryRedrawRect]` 这一块矩形。**LongCat 在槽 4（最右），永远排在 WorkBuddy 之后**，只要前面任一槽也到期，LongCat 的边框就落在重绘区外——呼吸相位在变，但那一格不重画，用户看到的是**卡住不动的灯**。

同时 `_expiryUrgency` 取的是第一个槽的紧迫度：WorkBuddy 剩 48h（档 1）、LongCat 只剩 10h（档 2，本该更急），**LongCat 会按档 1 的慢节奏和弱亮度画**，紧急程度被前面的槽子稀释。

这不是理论风险：四个平台都接入 72h 到期汇总后，同一时刻多槽同时进入 72h 窗口是常态。

---

## 二、方案

### 2.1 光影结构：四层叠加

目标是从「一根发亮的线」变成「一块在发光的板」。自外向内四层：

| 层 | 做法 | 作用 |
|---|---|---|
| **L1 外晕** | 10 圈同心圆角矩形描边，向外扩张 5pt，alpha 按 `(1-f)²` 衰减 | 光溢出到卡外 |
| **L2 内辉** | 5 圈同心圆角矩形描边，向内收缩 7pt，alpha 按 `(1-f)^1.6` 衰减 | 卡片**自身在发光**，不是被描边 |
| **L3 光键** | 左上角 225° 暖色 `NSGradient` 洗光，alpha ≤ 0.075 | 方向感，避免四周等亮的呆板 |
| **L4 实体描边** | 保留现有呼吸描边，线宽/亮度分档不变 | 呼吸的主要读数落点 |

L1+L2 是关键：光晕必须**同时**溢出卡外、渗入卡内，边缘才有「薄板在发光」的体积感。

**外扩半径取 5pt 是硬约束**：槽间距 `kTileGap = 10`，两侧各 5pt 刚好不越界到邻槽。实测确认无串色（见 §2.4）。

### 2.2 手绘同心环，不用 NSShadow

沿用 `monitor_view.m:1190-1202` 的循环：每圈一个稍大的圆角矩形 path，用**低 alpha 描边**叠加，靠圈数堆出连续渐变。

```objc
const NSInteger rings = 10;
CGFloat step = R / rings;
for (NSInteger i = rings - 1; i >= 0; i--) {
    double f = (double)(i + 1) / rings;          // 1 = 最外
    CGFloat off = step * (i + 1);
    NSRect rr = NSInsetRect(r, -off, -off);
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:rr
                                                    xRadius:9.0 + off yRadius:9.0 + off];
    p.lineWidth = step * 1.7;                    // 略大于间距 → 圈间无缝
    [[tint colorWithAlphaComponent:0.085 * pow(1.0 - f, 2.0) * I] setStroke];
    [p stroke];
}
```

要点：半径随外扩同步放大（`xRadius + off`），否则大圆角会显得是「方框套方框」；`lineWidth` 略大于 `step` 保证圈与圈之间没有缝。

### 2.3 状态灯改成球面灯

复用 `monitor_view.m:1171` 的结构：**同心圆柔光晕 → 灯芯 → 顶部白高光 → 灯座暗边**。灯芯沿用现有呼吸亮度 `0.34 + 0.66b`，白高光 `0.30 + 0.22b`（比 monitor 略低，因为这是 5pt 的小灯，高光太亮会冲掉灯芯颜色）。

### 2.4 分档

- 常规档（urgency 1）：琥珀 `CreditsAmber()`，alpha 底值 0.30 + 幅度 0.42，线宽 1.3，周期 4s。
- 紧急档（urgency 2）：**琥珀偏橙红** `(1.0, 0.60, 0.36)`，alpha 底值 0.40 + 幅度 0.55，线宽 1.6，周期 2.5s。

紧急档不直接用 `CreditsRed()`（珊瑚红）——项目约定「DeskWarn 是珊瑚红，不能拿来当待签」，到期不是错误，用红会和 NeedsAuth/Error 撞语义。偏橙红既比琥珀急，又不冒充报错。

**读数优先级**：紧急档仍以 L4 实体描边为主读数，L1/L2 的光晕是氛围层，不抢读数。

### 2.5 修复多槽到期（缺陷 B）

`_expiryUrgency` 与 `_expiryRedrawRect` 改为**覆盖所有到期槽**：

- `_expiryUrgency` 取所有到期槽里**最紧急**的档（`MAX`），而不是第一个槽的档。
- `_expiryRedrawRect` 取所有到期槽矩形的**并集**，再外扩 2pt 覆盖光晕。

改完后：WorkBuddy(档1) + LongCat(档2) 同时到期 → 全局按档 2 走（LongCat 的紧迫度不被稀释），两格都在重绘区内（都呼吸）。

**呼吸节奏**：所有到期槽共用同一个 `_expiryPhase`（不引入 per-slot 相位），避免同屏多个呼吸源互相干扰、也避免逐槽动画把 30fps 拖成 N 倍。

### 2.6 LongCat 到期金额跟着发光（缺陷 A）

LongCat 的 `72h N TOKEN` 落在底栏，现状是纸色。改为：**当该槽有到期时，底栏文案用琥珀色**，且只染 `72h` 这段。

但底栏是 `s.footerText` 一整串（`72h 508.16万 TOKEN`），不能整段染色（TOKEN 单位也染色会读成「TOKEN 也要到期」）。做法：拆成两段分别绘制——`72h 508.16万` 用琥珀，`TOKEN` 用纸色。

这与 README 的「底栏与任何其它行都不新增元素」不冲突：**不加元素，只改已有元素的颜色**。

---

## 三、任务拆分

### Task 0：修掉 3 条基线失败断言（LongCat fixture 日期漂移） ✅

**Files:** Modify: `tools/verify_credits.m`

现状 3 条断言失败，**与光影改动无关**，是 LongCat fixture 的固定到期日 `2026-12-01 23:49` 已漂移进「今日到期」窗口（距该时刻仅剩 14 小时），导致 `DeskCreditsSlotFromSnapshot` 判出 `Warning` 而非断言预期的 `Ready`：

- `LongCat 接入后中心 2 个已连接，只读槽 Ready`
- `LongCat 正常状态与最近到期`
- `LongCat 低额度走琥珀警告`

- [x] **Step 1: 改成相对当前时间构造 fixture**

对齐 `tools/verify_credits.m:1798-1814` 已有写法（用 `now` 推导 `nearestExpiryAt` / `expiring3dNearestAt`），不再依赖 `mock/longcat_summary.json` 里的硬编码日期：

新增 `LongCatRelativeJSON(now)` 与 `LongCatExpectedFooter(expiry)` 两个辅助函数，中心 fixture 与 Provider fixture 都改用相对时间构造。

- [x] **Step 2: 确认三条断言的期望值仍成立**

改完 fixture 后，`nearestExpiryAt` 在 30 天后 → `Ready` + `全部可用` + `最近到期 MM-dd`，与原断言口径一致，**不需要改断言的预期值**（期望值由 `LongCatExpectedFooter` 按同一公式算出）。

- [x] **Step 3: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 3 条断言恢复通过，基线全绿。后续 Task 1–4 才能用 `--check` 判断是否引入新问题。
Actual: 3 条恢复通过，基线全绿。

> 注意：`mock/longcat_summary.json` 仍会被 `tools/preview_credits.m` 使用，**不要改动该文件**——预览图需要固定的样例数据。

### Task 1：光晕渲染层重写（四层全做，含 L3 光键） ✅

**Files:** Modify: `credits_view.m`（`drawExpiryBreathInRect:` 与新增 `drawExpiryLampAt:color:breath:`）

- [x] **Step 1: 写失败断言**

在 `tools/verify_credits.m` 加：

```objc
// 到期光影：光晕必须真的渲染出来（不再是「看不见的 NSShadow」）
DeskCreditsView *gv = [[DeskCreditsView alloc] initWithFrame:
                       NSMakeRect(0, 0, kCreditsViewWidth, kCreditsViewHeight)];
[gv updateCenter:lcExpiringCenter];
[gv setExpiryAnimationForVerify:0.35 urgency:1];
Say([gv expiryHaloLayerCountForVerify] == 4, @"到期光影是四层结构（外晕/内辉/光键/描边）");
Say([gv expiryLampHasSpecularForVerify], @"状态灯有球面高光，不再是硬边方块");
```

`expiryHaloLayerCountForVerify` / `expiryLampHasSpecularForVerify` 是新增的只读探针，在 `credits_view.m` 里返回实际绘制层数与是否有高光。探针统计的是**这一帧实际画了什么**，所以 `drawRect:` 开头会重置计数——不渲染就问不到真相。

- [x] **Step 2: 运行失败测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 断言失败，因为探针方法尚未实现。

- [x] **Step 3: 实现四层光影**

重写 `drawExpiryBreathInRect:`：L1 外晕（10 圈外扩）+ L2 内辉（5 圈内缩）+ L3 光键（左上 225° 渐变，clip 到圆角矩形内）+ L4 描边。

L3 用 `NSGradient` 的**线性**模式（径向模式在本部署目标下不可用，见 `monitor_view.m:1187-1189` 注释），`drawInRect:angle:225`，绘制前 `[card addClip]` 限制在圆角矩形内。

- [x] **Step 4: 实现球面状态灯**

新增 `drawExpiryLampAt:color:breath:`：同心圆柔光晕（16 圈，R = 5×1.05 + 6b）→ 灯芯（`0.34 + 0.66b`）→ 顶部白高光（`0.30 + 0.22b`，高 0.7pt，贴 NSMinY）→ 灯座暗边。把 `drawSlot:` 里原来的 `NSRectFill` + `NSShadow` 换成调用它。

> **实现修正（像素实测发现）**：灯座暗边不能用 `NSFrameRect`——它会用当前填充色把内部也刷一遍，5pt 的小灯上整个灯芯被糊成纯白方块（实测中心像素 255,255,255）。改用 `NSBezierPath` 描边（与 `monitor_view.m` 一致），实测恢复为「琥珀灯芯 + 顶部单行白高光 + 暗色灯座」。

- [x] **Step 5: 分档配色**

提取 `tint`：urgency ≥ 2 → `(1.0, 0.60, 0.36)`，否则 `CreditsAmber()`。四层统一用 `tint`。

- [x] **Step 6: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 新断言通过，原有断言保持基线。
Actual: 通过。

### Task 2：多槽到期修复 ✅

**Files:** Modify: `credits_view.m`（`updateCenter:`、`tick:`）、Modify: `tools/verify_credits.m`

- [x] **Step 1: 写失败测试**

```objc
// 两个槽同时到期：LongCat(槽4) 必须在自己的重绘区内，且紧迫度不被前面的槽稀释
Say(NSIntersectsRect([gv2 expiryRedrawRect], [gv2 slotRectForVerify:4]),
    @"多槽同时到期时 LongCat 也在重绘区内");
Say([gv2 expiryUrgencyForVerify] == 2, @"多槽时取最紧迫档");
```

- [x] **Step 2: 运行失败测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 断言失败（现状 LongCat 落在重绘区外）。
Actual: 复现成功——重绘区 `{{180.8, 8}, {164.8, 118}}` 只覆盖槽 1，紧迫度被稀释成档 1。

- [x] **Step 3: 修 `_expiryRedrawRect`**

`updateCenter:` 里遍历全部槽，对每个 `DeskCreditsSlotHasExpiring(s)` 的槽取 `[self slotRectForVerify:i]`，用 `NSUnionRect` 累积，最后 `NSInsetRect(union, -2.0, -2.0)`。

- [x] **Step 4: 修 `_expiryUrgency`**

`updateCenter:` 与 `tick:` 都改为遍历全部到期槽取 `MAX(DeskCreditsExpiryUrgency(s, now))`。

- [x] **Step 5: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 新断言通过。
Actual: 通过（重绘区 `{{180.8, 8}, {677.2, 118}}`，紧迫度档 2）。

### Task 3：LongCat 到期金额染琥珀 ✅

**Files:** Modify: `credits_view.m`（`drawSlot:` 底栏绘制段）、Modify: `credits.m` + `credits.h`（LongCat 槽底栏文案拆分）

- [x] **Step 1: 写失败测试**

```objc
Say([lc footerExpiryAmountForVerify] != nil, @"LongCat 到期时底栏有独立的到期金额段");
```

- [x] **Step 2: 运行失败测试**

Expected: 断言失败。

- [x] **Step 3: 拆分底栏文案**

`credits.h` 新增 `footerExpiryAmount` 字段；`credits.m` 的 LongCat 槽同时填 `footerText`（含 `TOKEN` 单位）与 `footerExpiryAmount`（`72h 508.16万`），供视图分别染色。

- [x] **Step 4: 底栏分段绘制**

`drawSlot:` 底栏处：先画 `72h N` 段（琥珀，仅当 `DeskCreditsSlotHasExpiring(s)`），再画 ` TOKEN` 段（纸色）。不改变任何 x 坐标计算与行高。

- [x] **Step 5: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 全部通过。
Actual: 通过。

### Task 4：预览与视觉验收 ✅

**Files:** Modify: `tools/preview_credits.m`、Modify: `README.md`

- [x] **Step 1: 预览增加多槽场景**

新增一张 `14-multi-expiring`：WorkBuddy 与 LongCat 同时到期，用于肉眼确认两格都呼吸。预览的紧迫度也从固定 `urgency:1` 改为按实际到期档取（多槽时取最急的一档），否则预览永远只有常规档。

- [x] **Step 2: 渲染验收**

Run: `./build/tools/preview_credits build/credits_glow_preview mock 2`
Expected: 生成四档样式图 + LongCat 到期图；放大 LongCat 槽确认外晕可见、内辉可见、灯有球感。
Actual: 四档 DeskStyle 全部验证通过。

- [x] **Step 3: 像素验收（硬指标）**

用 PIL 扫描 LongCat 槽左边框外侧，以间隙中点为基线，度量「琥珀超出量」= (R−B) − 基线(R−B)。

**通过标准**：距描边 −8/−6/−4px 处应呈**单调上升**的梯度。
**失败标准**：平坦噪声，即光晕没有渲染出来。

只验「非零」不够——噪声也是非零；必须验**梯度**。

Actual（旧实现 vs 新实现，同一场景同一基线）：

| 距描边 | 旧实现（NSShadow） | 新实现（手绘同心环） |
|---|---|---|
| −10px | 0 | 0 |
| −8px | 0 | 2 |
| −6px | 0 | 6 |
| −4px | 0 | 12 |
| 描边本体 | 115 | 142 |

旧实现是**平的噪声**（全 0，光晕根本没渲染出来），新实现是**单调上升的梯度**。基线取两槽间隙中点（不是槽内，槽内会混入相邻槽的描边色）。

- [x] **Step 4: 更新 README**

在「到期告警动效」段补记：柔光晕改为手绘同心环（L1 外晕 + L2 内辉 + L3 光键）、状态灯改球面、紧急档偏橙红、多槽同时到期的重绘区与紧迫度规则、LongCat 底栏到期金额染琥珀。

---

## 四、约束

- 不改 `credits.h` 的 `DeskCreditsExpiryUrgency` 判定逻辑（纯函数，语义不变）。
- 不改 `main.m` 的帧表与 `setNeedsDisplayInRect:` 机制。
- 不新增任何 UI 元素、不改任何行高与坐标；只改颜色与光影层。
- 不引入新的 `NSShadow` 用法（渐变靠手绘环，规避已知不可用的径向渐变）。
- 编译保持 `-Wall -Werror`、macOS 13+。
- 不提交 Git、不重置现有未提交改动、不覆盖安装正在运行的生产 App。
- 保持现有呼吸节奏、档位、帧表停表与静默档行为不变。

## 五、验证边界

- 真实 LongCat 登录与余额同步需用户在 WKWebView 完成，不写成「已验证」。
- 本次改的是**绘制层**，可用离线预览 + 像素扫描充分验证；不需要真实账号。
- 3 条基线失败断言由 **Task 0** 一并修掉（改 fixture 构造方式，不改断言预期值），修完基线全绿。
- L3 光键层已确认保留；alpha 上限 0.075，四档 `DeskStyle` 均已用真渲染验证过。

## 六、已确认的设计决策

| 决策点 | 结论 |
|---|---|
| 3 条基线失败断言 | **一并修掉**（Task 0），改 fixture 构造，不改断言预期值 |
| L3 光键层 | **保留**，四层全做 |
| 紧急档配色 | 琥珀偏橙红 `(1.0,0.60,0.36)`，不用 `CreditsRed()` |
| 外晕外扩半径 | 5pt（槽距 10pt 的一半，不越界到邻槽） |
| 呼吸相位 | 全局共用 `_expiryPhase`，不引入 per-slot 相位 |
| 光晕实现 | 手绘同心环，不用 NSShadow，不依赖径向 NSGradient |
| 底栏染色 | 只染 `72h N` 段，` TOKEN` 保持纸色；不加元素 |

---

## Self-Review

- 设计口径：L1/L2 解决「光晕不可见」，L3 解决「太平」，L4 保留原有呼吸读数；不重写动画体系。
- 复用优先：球面灯与同心环柔光直接复用 `monitor_view.m` 已验证的做法，不另造一套。
- 缺陷闭环：缺陷 A（光晕没渲染）由 L1/L2 闭环 + 底栏染琥珀闭环；缺陷 B（多槽不呼吸）由重绘区并集 + 紧迫度取 MAX 闭环。
- 基线闭环：Task 0 先把 3 条漂移断言修绿，后续每个 Task 都能用 `build.sh --check` 判断是否引入新问题。
- 边界清晰：不动数据模型、不动帧表、不加元素、不改语义色约定（紧急档用偏橙红而非珊瑚红）。
- 已验证：4 档 `DeskStyle` 真渲染通过 · 外晕无串色到邻槽 · 硬指标（琥珀超出量梯度）达标。
