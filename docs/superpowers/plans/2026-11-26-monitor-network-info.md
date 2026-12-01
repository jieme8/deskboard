# 活动监视器网络连接与 IPv4 状态条 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 按已确认的 B 方案，在横排完整活动监视器的网络子卡片中加入“网络连接 / IPv4”独立状态条，整块尺寸由 560×374 调整为 560×398，并保留四个网络进程行与现有流量汇总。

**Architecture:** `DeskStats` 继续作为唯一系统数据源，`main.m` 在建窗、系统采样推送和进程采样刷新三处把 `netInterface`、`netAddress`、`netIsWiFi` 注入 `DeskMonitorView`。视图只负责格式化与绘制；横排完整模式使用新增的 18pt 状态条，简略与竖排模式保持原有几何和尺寸。

**Tech Stack:** Objective-C / AppKit / Core Graphics，现有 `build.sh` 严格编译与 `tools/verify.m` 断言，无新增依赖。

**Spec:** `design/monitor-network-info/index.html` 的 Option B。实现以当前代码为准：流量汇总保留“今日 / 7 日总量 / 30 日总量”，不退回设计稿早期的“24h / 7 日均”口径。

## Global Constraints

- 横排完整尺寸固定为 `560×398pt`，每个象限 `259×180pt`；简略 `272×142`、竖排 `288×534`、竖排 GPU `288×663`、竖排简略 `272×268` 全部不变。
- 网络状态条只画在横排完整模式；简略和竖排不新增状态条，`networkStatusRectInCard:` 返回 `NSZeroRect`。
- 网络连接文案必须复用卡片面板口径：有接口时为 `Wi-Fi · <interface>` 或 `有线 · <interface>`，无接口为 `未连接`；IPv4 有地址时原样显示，无地址显示 `—`。
- 连接状态与 IPv4 状态独立：接口为空只让网络格离线；地址为空只让 IPv4 格离线。
- 保留系统 ↓/↑、状态徽章、临界条、今日 / 7 日总量 / 30 日总量、四个网络进程行和 12h 累计列。
- 变形态素材源必须复制网络接口、IPv4 与 Wi‑Fi 标记，不能出现正形态有信息、变形后丢失。
- 不修改无关组件，不新增依赖，不提交 git；用户没有要求提交。

---

### Task 1: 建立网络信息数据契约与失败断言

**Files:**
- Modify: `monitor_view.h:56-88`
- Modify: `monitor_view.h:149-155`
- Test: `tools/verify.m:1017-1074`

**Interfaces:**
- Consumes: 现有 `DeskMonitorView` 和 `DeskNetUsageSnapshot`。
- Produces:
  - `@property (nonatomic, copy, nullable) NSString *netInterface;`
  - `@property (nonatomic, copy, nullable) NSString *netAddress;`
  - `@property (nonatomic, assign) BOOL netIsWiFi;`
  - `- (NSString *)networkConnectionText;`
  - `- (NSString *)networkIPv4Text;`
  - `- (NSRect)networkStatusRectInCard:(NSRect)card;`

- [ ] **Step 1: 在头文件加入数据属性与只读验证口**

在 `DeskMonitorView` 的 `totalNetSend` / `netUsage` 附近加入：

```objc
@property (nonatomic, copy, nullable) NSString *netInterface;
@property (nonatomic, copy, nullable) NSString *netAddress;
@property (nonatomic, assign) BOOL netIsWiFi;
```

在 `networkUsageRectInCard:compact:` 附近加入：

```objc
- (NSString *)networkConnectionText;
- (NSString *)networkIPv4Text;
- (NSRect)networkStatusRectInCard:(NSRect)card;
```

- [ ] **Step 2: 写入会失败的验证断言**

在 `tools/verify.m` 的“活动监视器：几何、排序与刻度换算”段落中，四榜铺满与行越界断言之后加入：

```objc
Say(kMonitorViewHeight == 398.0, @"横排完整本体增高到 560×398");

mv.netInterface = @"en0";
mv.netAddress = @"192.168.31.23";
mv.netIsWiFi = YES;
Say([[mv networkConnectionText] isEqualToString:@"Wi-Fi · en0"],
    @"网络连接与卡片面板同口径：%@", [mv networkConnectionText]);
Say([[mv networkIPv4Text] isEqualToString:@"192.168.31.23"],
    @"IPv4 原样显示：%@", [mv networkIPv4Text]);

mv.netIsWiFi = NO;
Say([[mv networkConnectionText] isEqualToString:@"有线 · en0"],
    @"有线接口显示为有线：%@", [mv networkConnectionText]);
mv.netInterface = nil;
Say([[mv networkConnectionText] isEqualToString:@"未连接"],
    @"无接口显示未连接，不沿用旧接口");
mv.netInterface = @"en0";
mv.netAddress = nil;
Say([[mv networkIPv4Text] isEqualToString:@"—"],
    @"无 IPv4 显示破折号，不伪造 0");

NSRect netCard = MonitorQuadFor(mv, DeskMonitorMetricNetwork);
NSRect statusRect = [mv networkStatusRectInCard:netCard];
Say(fabs(NSMinX(statusRect) - (NSMinX(netCard) + 10.0)) < 0.01
    && fabs(NSMinY(statusRect) - (NSMinY(netCard) + 34.0)) < 0.01
    && fabs(NSWidth(statusRect) - 239.0) < 0.01
    && fabs(NSHeight(statusRect) - 18.0) < 0.01,
    @"横排网络状态条落在卡内 y+34，尺寸 239×18");

NSRect usage0 = [mv networkUsageRectInCard:netCard column:0 compact:NO];
Say(fabs(NSMinY(usage0) - (NSMinY(netCard) + 56.0)) < 0.01
    && fabs(NSHeight(usage0) - 16.0) < 0.01,
    @"状态条加入后，横排流量汇总下移到 y+56，高度 16");

NSRect netRow0 = [mv rowRectAtMetric:DeskMonitorMetricNetwork row:0 in:mv.bounds];
NSRect netRow3 = [mv rowRectAtMetric:DeskMonitorMetricNetwork row:3 in:mv.bounds];
Say(fabs(NSMinY(netRow0) - (NSMinY(netCard) + 90.0)) < 0.01
    && fabs(NSHeight(netRow0) - 18.0) < 0.01
    && NSContainsRect(netCard, netRow3),
    @"网络榜仍保留 4 行，首行 y+90、行高 18");

mv.vertical = YES;
Say(NSIsEmptyRect([mv networkStatusRectInCard:netCard]),
    @"竖排网络卡不新增状态条");
NSRect verticalNet = [mv tileRectAtMetric:DeskMonitorMetricNetwork in:mv.bounds];
NSRect verticalUsage = [mv networkUsageRectInCard:verticalNet column:0 compact:NO];
Say(fabs(NSMinY(verticalUsage) - (NSMinY(verticalNet) + 34.0)) < 0.01
    && fabs(NSHeight(verticalUsage) - 18.0) < 0.01,
    @"竖排流量汇总几何保持 y+34、高 18");
mv.vertical = NO;
mv.compact = YES;
Say(NSIsEmptyRect([mv networkStatusRectInCard:netCard]),
    @"简略网络格不新增状态条");
mv.compact = NO;
```

- [ ] **Step 3: 运行验证，确认因未实现而失败**

Run: `./build.sh --check`

Expected: 编译或验证在 `networkConnectionText` / `networkIPv4Text` / `networkStatusRectInCard:` 未实现处失败；旧尺寸断言也可能先红。这个红是 TDD 基线，不得跳过。

---

### Task 2: 实现 B 方案绘制、几何与数据注入

**Files:**
- Modify: `monitor_view.m:10-60`
- Modify: `monitor_view.m:632-651`
- Modify: `monitor_view.m:1265-1413`
- Modify: `monitor_view.m:1758-1770`
- Modify: `main.m:1037-1053`
- Modify: `main.m:3340-3358`
- Modify: `main.m:3674-3693`
- Modify: `tools/preview_monitor.m:81-205`

**Interfaces:**
- Consumes: Task 1 的三个属性和三个只读方法。
- Produces: 横排 `560×398` 的真实绘制；变形态素材源保留网络信息；预览工具可稳定输出在线状态。

- [ ] **Step 1: 调整横排完整高度**

把 `monitor_view.m` 顶部常量改为：

```objc
const CGFloat kMonitorViewHeight = 398.0;   // 374 + 24：网络卡新增连接 / IPv4 状态条
```

其它尺寸常量不动。`quadRectForMetric:` 现有公式会自动把横排四榜高度从 168 变为 180。

- [ ] **Step 2: 实现文案与状态条几何**

在 `networkUsageTextAtColumn:` 前加入：

```objc
- (NSString *)networkConnectionText {
    if (_netInterface.length == 0) return @"未连接";
    return [NSString stringWithFormat:@"%@ · %@", _netIsWiFi ? @"Wi-Fi" : @"有线", _netInterface];
}

- (NSString *)networkIPv4Text {
    return _netAddress.length > 0 ? _netAddress : @"—";
}

- (NSRect)networkStatusRectInCard:(NSRect)card {
    if (_compact || _vertical || NSIsEmptyRect(card)) return NSZeroRect;
    return NSMakeRect(NSMinX(card) + kQuadPadX, NSMinY(card) + 34.0,
                      NSWidth(card) - 2 * kQuadPadX, 18.0);
}
```

- [ ] **Step 3: 调整网络榜行几何与流量汇总几何**

`rowRectAtMetric:row:in:` 的网络分支改为：

```objc
if (m == DeskMonitorMetricNetwork) {
    CGFloat top = NSMinY(q) + (_vertical ? 56.0 : 90.0);
    CGFloat rowH = _vertical ? 20.0 : 18.0;
    CGFloat area = NSMaxY(q) - top - kQuadPadY;
    CGFloat slot = area / (CGFloat)rows;
    CGFloat y = top + r * slot + (slot - rowH) * 0.5;
    return NSMakeRect(NSMinX(q) + kQuadPadX, y, NSWidth(q) - 2 * kQuadPadX, rowH);
}
```

`networkUsageRectInCard:compact:` 的 `top` / `height` 改为按模式计算：

```objc
BOOL horizontalFull = !compact && !_vertical;
CGFloat top = compact ? 20.0 : (horizontalFull ? 56.0 : 34.0);
CGFloat height = compact ? 22.0 : (horizontalFull ? 16.0 : 18.0);
```

`drawQuadrant:in:textShadow:` 中网络列名基线改为：

```objc
CGFloat colY = NSMinY(q) + kQuadPadY + (m == DeskMonitorMetricNetwork ? (_vertical ? 46.0 : 68.0) : 38.0);
```

- [ ] **Step 4: 绘制独立状态条**

在 `drawNetworkUsageInCard:compact:shadow:` 前加入状态条绘制。整体底板用网络紫 `alpha=.08`、描边 `alpha=.22`、圆角 5；左右各半格，左侧“网络”，右侧“IPv4”。每格左侧画 5pt 状态灯与 8.5pt 标签，右侧右对齐 10.5pt 等宽 SemiBold 值。在线灯为青绿实心，离线为红色空心环；离线值用浅红。

```objc
- (void)drawNetworkStatusInCard:(NSRect)card shadow:(BOOL)shadow {
    NSRect strip = [self networkStatusRectInCard:card];
    if (NSIsEmptyRect(strip)) return;
    NSBezierPath *plate = [NSBezierPath bezierPathWithRoundedRect:strip xRadius:5.0 yRadius:5.0];
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.08] setFill];
    [plate fill];
    plate.lineWidth = 0.5;
    [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.22] setStroke];
    [plate stroke];

    CGFloat cellW = NSWidth(strip) / 2.0;
    for (NSInteger i = 0; i < 2; i++) {
        CGFloat x = NSMinX(strip) + i * cellW;
        BOOL online = i == 0 ? _netInterface.length > 0 : _netAddress.length > 0;
        NSString *label = i == 0 ? @"网络" : @"IPv4";
        NSString *value = i == 0 ? [self networkConnectionText] : [self networkIPv4Text];
        NSColor *stateColor = online ? MC(166, 235, 210, 1.0) : MC(255, 138, 138, 1.0);
        NSColor *valueColor = online ? DeskPaper() : MC(255, 179, 179, 1.0);

        if (i == 1) {
            [[MonMetricColor(DeskMonitorMetricNetwork) colorWithAlphaComponent:0.18] setFill];
            NSRectFill(NSMakeRect(x, NSMinY(strip) + 3.0, 0.5, NSHeight(strip) - 6.0));
        }

        NSRect led = NSMakeRect(x + 7.0, NSMidY(strip) - 2.5, 5.0, 5.0);
        if (online) {
            [[stateColor colorWithAlphaComponent:0.95] setFill];
            [[NSBezierPath bezierPathWithOvalInRect:led] fill];
        } else {
            NSBezierPath *ring = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(led, 0.5, 0.5)];
            [stateColor setStroke];
            ring.lineWidth = 1.0;
            [ring stroke];
        }

        MonStr(label, NSMakePoint(x + 16.0, NSMinY(strip) + 5.0), MonReg(8.5),
               [DeskMuted() colorWithAlphaComponent:0.95], shadow);
        NSFont *vf = MonNum(10.5, NSFontWeightSemibold);
        MonStr(value, NSMakePoint(x + cellW - 7.0 - MonWidth(value, vf), NSMinY(strip) + 3.5),
               vf, valueColor, shadow);
    }
}
```

在 `drawQuadrant:in:textShadow:` 中，把网络状态条放在临界条之后、流量汇总之前：

```objc
if (m == DeskMonitorMetricNetwork) {
    [self drawNetworkStatusInCard:q shadow:shadow];
    [self drawNetworkUsageInCard:q compact:NO shadow:shadow];
}
```

- [ ] **Step 5: 变形态素材源复制网络信息**

`takeSnapshotFrom:` 在网络速率复制后加入：

```objc
_netInterface = src->_netInterface;
_netAddress = src->_netAddress;
_netIsWiFi = src->_netIsWiFi;
```

- [ ] **Step 6: 运行时三处注入真实数据**

`main.m` 的 `makeMonitorWindowForScreen:` 在 `v.netUsage` 后加入：

```objc
v.netInterface = _lastStats.netInterface;
v.netAddress = _lastStats.netAddress;
v.netIsWiFi = _lastStats.netIsWiFi;
```

`refreshMonitor:` 的 `if (st)` 块在 `v.totalNetSend` 后加入同样三行。

`pushStatsToMonitor:` 在 `v.netUsage = usage;` 后加入同样三行。

- [ ] **Step 7: 离线预览喂入确定性网络信息**

在 `tools/preview_monitor.m` 顶部加入辅助函数：

```objc
static void FeedPreviewNetwork(DeskMonitorView *v) {
    v.netInterface = @"en0";
    v.netAddress = @"192.168.31.23";
    v.netIsWiFi = YES;
}
```

在告警两态、五外观、四临界态和空数据四个创建视图的位置调用 `FeedPreviewNetwork(v);` / `FeedPreviewNetwork(empty);`。

- [ ] **Step 8: 运行 Task 1 断言**

Run: `./build.sh --check`

Expected: 新尺寸、网络文案、状态条几何、四行网络榜、竖排/简略不变、变形态素材源复制全部通过；原有断言不回归。

---

### Task 3: 同步窗口校验、文档与设计稿，完成全量验证

**Files:**
- Modify: `tools/dump_window.m:204-219`
- Modify: `tools/verify.m:1748-1749`
- Modify: `tools/verify.m:2733-2751`
- Modify: `README.md:14`
- Modify: `README.md:176`
- Modify: `README.md:198-215`
- Modify: `design/monitor-network-info/index.html`

**Interfaces:**
- Consumes: Task 2 的最终尺寸与网络信息只读口。
- Produces: 真机窗口校验认识 398 高度；README 与设计稿不再宣传旧尺寸和旧汇总口径。

- [ ] **Step 1: 更新真机窗口尺寸校验**

`tools/dump_window.m` 横排完整分支改为：

```objc
kMonitorSize = (NSSize){ 560.0, 398.0 };
```

注释同步为“完整监视器 560×398：网络卡新增连接 / IPv4 状态条”。

- [ ] **Step 2: 更新剩余文字断言与变形态断言**

`tools/verify.m` 中“再关简略回到横排完整 560×374”改为“560×398”。

在变形态素材源断言块中加入：

```objc
Say([[mv networkConnectionText] isEqualToString:[src networkConnectionText]]
    && [[mv networkIPv4Text] isEqualToString:[src networkIPv4Text]],
    @"变形态素材源保留网络连接与 IPv4：%@ / %@",
    [src networkConnectionText], [src networkIPv4Text]);
```

- [ ] **Step 3: 更新 README**

把组件总览中的活动监视器尺寸从 `560×374` 改为 `560×398`；把“总量临界条”历史段中 `560×374` 改为 `560×398`，并补一句网络卡新增 18pt 状态条、整块增高 24pt、四个网络进程行不减。

在“组件 3”开头或网络榜说明后增加：

```markdown
**网络连接 / IPv4（2026-11-26）**：横排完整模式的网络卡在临界条下新增一条 18pt 独立状态区，左侧显示“网络 + Wi-Fi/有线 + 接口”，右侧显示“IPv4 + 地址”；无接口显示“未连接”，无地址显示“—”。整块活动监视器从 560×374 增高到 560×398，网络榜仍保留四个进程行；简略与竖排模式尺寸、几何不变。数据直接取系统采样 `DeskStats`，与左侧卡片面板同拍同源。
```

- [ ] **Step 4: 同步评审稿汇总口径**

把 `design/monitor-network-info/index.html` 中 B 方案及总览里的 `24h / 7 日均 / 30 日` 改为 `今日 / 7 日总量 / 30 日总量`，示例值 `14.2GB` 改为 `99.4GB`；保留已确认的布局、398 高度和 180 网络卡高度。

- [ ] **Step 5: 严格编译与全量断言**

Run:

```bash
./build.sh --check
./build.sh --build
git diff --check
```

Expected: 零警告、零错误；`verify`、签到、金钱、模型、节假日断言全部通过；App 成功链接到 `build/DeskBoard.app`；无空白错误。

- [ ] **Step 6: 离线实机风格预览**

Run:

```bash
build/tools/preview_monitor /tmp/deskboard-network-info-final 2
```

Expected: 横排预览输出 `560×398`；`1-plate.png` 网络卡同时显示 `Wi-Fi · en0`、`192.168.31.23`、今日 / 7 日总量 / 30 日总量和四个进程行；`1-plate-compact.png` 仍为 `272×142`，竖排预览尺寸不变。

- [ ] **Step 7: 视觉核对与完成审计**

用 Read 查看 `/tmp/deskboard-network-info-final/1-plate.png`，核对：
- 状态条没有压到临界条和流量汇总；
- IPv4 完整显示，没有截断；
- 四个网络进程行都在卡内；
- 其它三榜没有因增高出现异常留白或越界；
- 简略和竖排预览保持原样。

最后对照本计划 Global Constraints 逐项检查代码、断言和预览；只有全部满足才标记目标完成。

---

### Task 4: 竖排网络卡紧凑状态行（2026-11-27 追加）

**Goal:** 竖排模式网络卡也显示网络连接与 IPv4，不改变 288×534 / 288×663 尺寸，保留两行进程和今日 / 7 日 / 30 日汇总。

**Geometry:**
- 竖排网络卡仍为 256×119。
- 状态条：`x+10, y+34, 236×12`。
- 流量汇总：`y+48, height 14`。
- 网络进程行：`top=y+66, rowH=20`，两行仍在卡内。
- 横排完整与简略几何完全不变。

- [ ] **Step 1: 在竖排验证段写失败断言**

在 `tools/verify.m` 竖排四榜铺满断言后加入：

```objc
v2.netInterface = @"en0";
v2.netAddress = @"192.168.31.23";
v2.netIsWiFi = YES;
NSRect verticalNetCard = [v2 tileRectAtMetric:DeskMonitorMetricNetwork in:v2.bounds];
NSRect verticalStatus = [v2 networkStatusRectInCard:verticalNetCard];
Say(fabs(NSMinX(verticalStatus) - (NSMinX(verticalNetCard) + 10.0)) < 0.01
    && fabs(NSMinY(verticalStatus) - (NSMinY(verticalNetCard) + 34.0)) < 0.01
    && fabs(NSWidth(verticalStatus) - 236.0) < 0.01
    && fabs(NSHeight(verticalStatus) - 12.0) < 0.01,
    @"竖排网络状态条为 236×12，位于 y+34");
NSRect verticalUsage = [v2 networkUsageRectInCard:verticalNetCard column:0 compact:NO];
Say(fabs(NSMinY(verticalUsage) - (NSMinY(verticalNetCard) + 48.0)) < 0.01
    && fabs(NSHeight(verticalUsage) - 14.0) < 0.01,
    @"竖排流量汇总下移到 y+48，高度 14");
NSRect verticalNetRow0 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:0 in:v2.bounds];
NSRect verticalNetRow1 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:1 in:v2.bounds];
Say(NSMinY(verticalNetRow0) >= NSMinY(verticalNetCard) + 66.0
    && NSMinY(verticalNetRow0) <= NSMinY(verticalNetCard) + 70.0
    && fabs(NSHeight(verticalNetRow0) - 20.0) < 0.01
    && NSContainsRect(verticalNetCard, verticalNetRow1),
    @"竖排网络榜仍保留两行，从 y+66 槽位开始");
```

Run: `./build.sh --check`

Expected: 竖排状态条、汇总位置、行首位置三项失败；横排与其它竖排断言保持原样。

- [ ] **Step 2: 扩展状态条几何与绘制**

`networkStatusRectInCard:` 允许 `_vertical && !_compact`，竖排返回 236×12；横排仍返回 239×18。

`drawNetworkStatusInCard:shadow:` 按 `_vertical` 切换紧凑参数：标签 7.5pt、值 9pt、2pt 紧影、右内边距 4，长值自动缩到 8pt；横排参数不变。

`networkUsageRectInCard:compact:` 竖排非简略使用 `top=48, height=14`；横排完整仍 `56/16`，简略仍 `20/22`。

`rowRectAtMetric:row:in:` 竖排网络 `top` 从 56 改为 66，行高仍 20。

- [ ] **Step 3: 文档与验证**

README 竖排段落补充：网络卡新增 12pt 状态行，汇总下移，整体尺寸与两行进程不变。

Run:

```bash
./build.sh --check
./build.sh --build
git diff --check
build/tools/preview_monitor /tmp/deskboard-network-info-vertical-final 2 vertical
```

Expected: 全量断言通过；竖排 GPU 预览仍为 288×663，网络卡完整显示 Wi-Fi · en0、192.168.31.23、今日 / 7 日 / 30 日和两行进程；无越界、无截断。不提交 git。

---

### Task 5: 竖排网络卡加高，解决拥挤（2026-11-27 追加）

**Goal:** 用户实机反馈网络卡太挤。只把竖排网络卡从 256×119 加高到 256×155，竖排总高 288×534→288×570，GPU 竖排 288×663→288×699；其它榜仍为 256×119，位置不变。

**Layout:**
- 状态条：`y+36, 236×18`，恢复 8.5pt 标签 / 10.5pt 值。
- 流量汇总：`y+58, 236×22`，每格两行居中（7pt 标签 / 10.5pt 值）。
- 网络进程行：`top=y+86, rowH=24`，两行保留。
- 网络卡底部仍留 8pt；其它榜几何、顺序、总宽不变。

- [ ] **Step 1: 写失败断言**

更新 `tools/verify.m` 的 `MonitorVerticalBoardFor`：四榜基础高 119，网络榜额外 36；GPU 五榜同样只有网络榜加高。加入断言：

```objc
Say(kMonitorViewVerticalHeight == 570.0, @"竖排总高增至 288×570");
Say(kMonitorViewVerticalGPUHeight == 699.0, @"GPU 竖排总高增至 288×699");
NSRect roomyNet = [v2 tileRectAtMetric:DeskMonitorMetricNetwork in:v2.bounds];
Say(fabs(NSHeight(roomyNet) - 155.0) < 0.01, @"竖排网络卡加高到 155pt");
NSRect roomyStatus = [v2 networkStatusRectInCard:roomyNet];
Say(fabs(NSMinY(roomyStatus) - (NSMinY(roomyNet) + 36.0)) < 0.01
    && fabs(NSHeight(roomyStatus) - 18.0) < 0.01,
    @"加高后状态条 y+36、高 18");
NSRect roomyUsage = [v2 networkUsageRectInCard:roomyNet column:0 compact:NO];
Say(fabs(NSMinY(roomyUsage) - (NSMinY(roomyNet) + 58.0)) < 0.01
    && fabs(NSHeight(roomyUsage) - 22.0) < 0.01,
    @"加高后流量汇总 y+58、高 22");
NSRect roomyRow0 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:0 in:v2.bounds];
NSRect roomyRow1 = [v2 rowRectAtMetric:DeskMonitorMetricNetwork row:1 in:v2.bounds];
Say(NSMinY(roomyRow0) >= NSMinY(roomyNet) + 86.0
    && NSMinY(roomyRow0) <= NSMinY(roomyNet) + 90.0
    && fabs(NSHeight(roomyRow0) - 24.0) < 0.01
    && NSContainsRect(roomyNet, roomyRow1),
    @"加高后网络两行从 y+86 开始、行高 24");
```

Run: `./build.sh --check`，Expected: 新尺寸与内部几何断言失败。

- [ ] **Step 2: 实现加高几何**

`monitor_view.m` 常量：

```objc
const CGFloat kMonitorViewVerticalHeight = 570.0;
const CGFloat kMonitorViewVerticalGPUHeight = 699.0;
static const CGFloat kVerticalNetworkExtraHeight = 36.0;
```

`quadRectForMetric:` 竖排先按扣除网络额外高度后的基础高计算，网络卡单独加 36；网络榜仍排最后，因此其它榜 y 不变。

`networkStatusRectInCard:` 竖排 `y+36, h18`；横排保持 `y+34, h18`。

`networkUsageRectInCard:` 竖排 `top58, height22`；横排与简略不变。

`rowRectAtMetric:` 竖排网络 `top86, rowH24`；横排不变。

`drawNetworkStatusInCard:` 竖排恢复与横排相同的 8.5/10.5pt 字号及绘制路径。

`drawNetworkUsageInCard:` 竖排非简略改为每格两行居中：标签 7pt 在 `y+3`，值 10.5pt 在 `y+11`；横排保持现有单行排版。

- [ ] **Step 3: 同步校验、文档与预览**

更新 `tools/dump_window.m` 竖排期望 570/699；README 竖排尺寸与网络卡说明；验证 helper 的 GPU 五榜网络卡加高断言。

Run:

```bash
./build.sh --check
./build.sh --build
git diff --check
build/tools/preview_monitor /tmp/deskboard-network-info-roomy 2 vertical
./build.sh
```

Expected: 全量断言通过；App 构建安装成功；桌面实测活动监视器为 288×699，摆位不变；预览网络卡状态、汇总、两行进程之间有明显间距且无截断。不提交 git。
