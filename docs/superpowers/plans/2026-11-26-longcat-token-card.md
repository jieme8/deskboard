# LongCat 剩余 Token 只读卡片 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在签到小组件中新增 LongCat 只读 Token 卡片，显示全部有效资源包剩余总量，并提供网页登录、自动/手动刷新和异常状态，不提供任何签到动作。

**Architecture:** 新增 `longcat_credits.h/.m` 负责资源包汇总、只读请求、Cookie 钥匙串持久化和快照缓存；新增 `longcat_login.h/.m` 负责嵌入式 WKWebView 登录窗口。`credits` 中心把 LongCat 作为第五个平台纳入统一快照，`credits_view` 扩为 868×132 五等宽槽，`main.m` 负责初始化、15 分钟调度和菜单动作。

**Tech Stack:** Objective-C / Foundation / AppKit / WebKit / Security，clang + ARC，macOS 13+，无第三方依赖。

**Spec:** `design/longcat-token-card/index.html`（用户已选 A 同板五槽 + 全部可用总量）。

## 已确认需求

1. 组件尺寸由 700×132 扩为 **868×132**，五个等宽槽，顺序为 Trae → WorkBuddy → Qoder → MiniMax → LongCat。
2. LongCat 主数字显示 `currentLot.remainingToken + 所有有效 otherLots[].remainingToken`，不是网页顶部的当前包数字。
3. 副行显示当前消耗包、待消耗包与最近到期时间；主数字使用 `508.16万` 这类紧凑格式，单位 `TOKEN`。
4. LongCat 只有“刷新 / 登录 / 打开用量页 / 查看明细”，**没有签到、领取或任何写业务接口**。
5. 登录使用嵌入式 WKWebView，由用户本人在网页完成；不读取 Chrome 配置，不要求用户在对话中提供 Cookie 或密码。
6. 会话 Cookie 存入 Keychain；额度快照写入 `Credits/longcat.json`，权限 0600，不含 Cookie。
7. 启动后每 15 分钟刷新一次，支持手动刷新；401 转为未登录，断网保留旧快照并标记旧数据。
8. 未登录、刷新中、同步失败、缓存旧值、额度低、将到期与正常状态都必须有明确文案和颜色。

## Global Constraints

- 只读接口固定为 `POST https://longcat.chat/api/pay/quota/metering/token-packs/summary`，请求体 `{}`，`Content-Type: application/json`。
- 网页未登录返回 HTTP 401 / JSON `code:401`；不得把“读取失败”显示成 0。
- Cookie 域名只允许 `longcat.chat` 及其子域，以及本次登录流程实际使用的 `meituan.com` / `dianping.com` SSO 域；拒绝形似 `longcat.chat.evil.com` 的域名。
- Keychain 使用 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`；Cookie 值、账号信息和请求头不进入日志、tooltip 或快照文件。
- 编译保持 `-Wall -Werror`、macOS 13+；所有新增 `.m` 必须进入 `build.sh` 的语法检查、主链接和相关工具链接。
- 不提交 Git、不重置现有未提交改动、不覆盖安装正在运行的生产 App；验证使用 `--build`、离线预览和断言工具。
- 登录成功与真实余额同步需要用户本人在 WKWebView 中完成，自动测试不得代填凭据。
- 基线记录：开工时 `tools/verify.m` 的 `DeskNetUsageSnapshot` 旧字段曾阻塞全仓检查；当前工作区该基线已由其他改动修复。最终 `./build.sh --check` 全绿，本计划未修改该无关模块。

## 文件结构

| 文件 | 责任 |
|---|---|
| `longcat_credits.h/.m`（新建） | 快照模型、资源包解析、紧凑格式、Cookie 过滤/序列化、只读请求、Keychain、provider 调度 |
| `longcat_login.h/.m`（新建） | WKWebView 登录面板、Cookie 导出、错误提示、完成/取消 |
| `mock/longcat_summary.json`（新建） | 固定用量快照，覆盖当前包与待消耗包 |
| `credits.h/.m`（修改） | 第五平台枚举、中心快照、LongCat 槽位、计数与预览 |
| `credits_view.h/.m`（修改） | 868×132 五槽、只读 Pill、Token 视觉、tooltip 与命中区 |
| `main.m`（修改） | provider 生命周期、15 分钟 tick、登录窗口、菜单与点击分发 |
| `build.sh`（修改） | WebKit/Security 链接、新源文件、验证工具 |
| `tools/verify_credits.m`（修改） | 解析、Cookie、请求、调度、五槽布局、无签到动作断言 |
| `tools/preview_credits.m`（修改） | LongCat 正常/未登录/失败/旧数据离线预览 |
| `README.md`（修改） | 平台矩阵、登录方式、刷新频率与只读边界 |

---

### Task 1: LongCat 数据模型、汇总解析与只读请求

**Files:**
- Create: `longcat_credits.h`, `longcat_credits.m`
- Create: `mock/longcat_summary.json`
- Modify: `tools/verify_credits.m`
- Modify: `build.sh`（verify_credits 工具链接 longcat_credits.m；主链接 Task 4）

**Interfaces:**
- Produces:
  - `DeskLongCatPhase`：`Unknown / Ready / NeedsAuth / Error`
  - `DeskLongCatSnapshot`：`phase / hasSession / authorizing / refreshing / balance / currentBalance / queuedBalance / packCount / nearestExpiryAt / lastSyncAt / lastError`
  - `BOOL DeskLongCatApplySummary(DeskLongCatSnapshot *s, NSDictionary *json, NSTimeInterval now, NSError **err)`
  - `NSString *DeskLongCatFormatTokens(double v)`
  - `BOOL DeskLongCatShouldRefresh(DeskLongCatSnapshot *s, NSTimeInterval now)`
  - `NSURLRequest *DeskLongCatSummaryRequest(NSArray<NSHTTPCookie *> *cookies)`
  - `BOOL DeskLongCatCookieAllowed(NSHTTPCookie *cookie)`
  - `NSData *DeskLongCatArchiveCookies(NSArray<NSHTTPCookie *> *cookies)`
  - `NSArray<NSHTTPCookie *> *DeskLongCatRestoreCookies(NSData *data)`

- [x] **Step 1: 写固定 fixture**

`mock/longcat_summary.json` 使用以下字段值：`currentLot.remainingToken=81631`、`currentLot.totalToken=5000000`、`currentLot.expireTime="2026-12-01 23:49:39"`、`currentLot.status="ACTIVE"`；`otherLots` 含一个 `remainingToken=5000000`、`expireTime="2026-12-03 08:38:58"`、`status="ACTIVE"` 的资源包。省略真实订单号与账号标识。

- [x] **Step 2: 在 verify_credits 写失败测试**

加入以下代表性断言，并让 `build.sh --tools` 先因缺少 header/实现而失败：

```objc
DeskLongCatSnapshot *lc = [DeskLongCatSnapshot new];
NSError *lcErr = nil;
Say(DeskLongCatApplySummary(lc, longCatJSON, 1796100000, &lcErr), @"LongCat summary 能解析");
Say(fabs(lc.balance - 5081631.0) < 0.001, @"全部可用 = 81,631 + 5,000,000");
Say(fabs(lc.currentBalance - 81631.0) < 0.001 && fabs(lc.queuedBalance - 5000000.0) < 0.001,
    @"当前包与待消耗包分开");
Say(lc.packCount == 2 && lc.nearestExpiryAt > 0, @"两个有效包，最近到期取 12-01");
Say([DeskLongCatFormatTokens(5081631) isEqualToString:@"508.16万"], @"总量紧凑格式");
Say([DeskLongCatFormatTokens(5000000) isEqualToString:@"500万"], @"整万去掉尾零");
Say([DeskLongCatFormatTokens(81631) isEqualToString:@"8.16万"], @"当前包紧凑格式");
Say(!DeskLongCatApplySummary(lc, @{@"code": @401, @"msg": @"用户未登录"}, 1796100000, &lcErr)
    && lcErr.code == DeskCreditsErrorAuth, @"401 转登录失效");
Say(!DeskLongCatCookieAllowed([NSHTTPCookie cookieWithProperties:@{NSHTTPCookieDomain: @"longcat.chat.evil.com"}]),
    @"拒绝域后缀伪装");
NSURLRequest *req = DeskLongCatSummaryRequest(@[]);
Say([req.URL.absoluteString isEqualToString:@"https://longcat.chat/api/pay/quota/metering/token-packs/summary"]
    && [req.HTTPMethod isEqualToString:@"POST"]
    && [[[NSString alloc] initWithData:req.HTTPBody encoding:NSUTF8StringEncoding] isEqualToString:@"{}"],
    @"只读 summary 请求方法、地址与空 JSON 体正确");
```

- [x] **Step 3: 运行失败测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 编译失败，缺少 `longcat_credits.h` / `DeskLongCatApplySummary`。

- [x] **Step 4: 实现最小数据层**

实现快照 copy/dictionary 往返、`NSNumberFormatter` 两位小数紧凑格式、ACTIVE 且未过期资源包汇总、401/JSON 错误映射、Cookie 域名白名单与 JSON 归档。请求体必须固定为 `{}`，不添加签到路径。

- [x] **Step 5: 增加负向对照**

覆盖：过期资源包被排除、`currentLot=nil` 时总量来自 `otherLots`、空 `data` 得到 0 而不是未知、`NSNull` 不崩溃、非 JSON 对象报错、899 秒不刷新而 900 秒刷新。

- [x] **Step 6: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: LongCat 数据层断言全部通过，原有断言保持基线状态。

### Task 2: Provider、Keychain 会话与 WKWebView 登录

**Files:**
- Modify: `longcat_credits.h/.m`
- Create: `longcat_login.h/.m`
- Modify: `tools/verify_credits.m`
- Modify: `build.sh`（主程序链接 WebKit；工具链接 longcat_credits.m）

**Interfaces:**
- Produces:
  - `DeskLongCatCredits`：`initWithDirectory:keychainService:`、`snapshot / hasSession / onChange / onLog / load / start / tick / refreshAsync / beginAuthorizationWithURLHandler:completion: / completeAuthorizationWithCookies:completion: / cancelAuthorization / clearCredentials:`
  - `DeskLongCatLoginWindow`：`initWithURL:onCookies:onCancel:`、`showWindow:`、`showError:`
  - Keychain service 默认 `com.hujie.deskboard.longcat.session`，测试可注入唯一 service。

- [x] **Step 1: 写 Cookie 归档与调度失败测试**

```objc
NSHTTPCookie *c = [NSHTTPCookie cookieWithProperties:@{
    NSHTTPCookieDomain: @".longcat.chat", NSHTTPCookieName: @"session",
    NSHTTPCookieValue: @"test-value", NSHTTPCookiePath: @"/"
}];
NSData *archive = DeskLongCatArchiveCookies(@[c]);
NSArray<NSHTTPCookie *> *restored = DeskLongCatRestoreCookies(archive);
Say(restored.count == 1 && [restored.firstObject.value isEqualToString:@"test-value"], @"Cookie 归档往返");
DeskLongCatSnapshot *due = [DeskLongCatSnapshot new];
due.hasSession = YES; due.lastSyncAt = 1000;
Say(!DeskLongCatShouldRefresh(due, 1899) && DeskLongCatShouldRefresh(due, 1900), @"15 分钟刷新边界");
```

- [x] **Step 2: 运行失败测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: Cookie 往返或 provider 接口缺失导致失败。

- [x] **Step 3: 实现 provider**

使用串行队列、不可变快照和 0600 `longcat.json`。`NSURLSessionConfiguration ephemeralSessionConfiguration` 只装载从 Keychain 恢复的 Cookie；POST summary 成功后发布 Ready 快照；HTTP/JSON 401 发布 NeedsAuth；其他错误保留旧余额并发布 Error/stale。`tick` 只在 `hasSession && DeskLongCatShouldRefresh` 时请求。

- [x] **Step 4: 实现 Keychain 持久化**

Cookie JSON 作为 generic password 保存；load 时恢复，clear 时删除。快照文件只写额度字段，不写 Cookie。测试使用随机 service，并在结束时 `SecItemDelete` 清理。

- [x] **Step 5: 实现登录窗口**

`WKWebView` 使用 non-persistent data store，打开用户提供的 LongCat 用量页。面板提供“完成登录”和“取消”；完成后通过 `WKHTTPCookieStore.getAllCookies:` 导出白名单 Cookie，主程序交给 provider 验证。验证失败时面板保留并显示可读错误，验证成功后关闭并自动刷新。

- [x] **Step 6: 运行测试与语法检查**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: Cookie、调度和快照持久化断言通过；WebKit/Security 链接无警告。

### Task 3: 五平台中心与 868×132 LongCat 卡片

**Files:**
- Modify: `credits.h/.m`
- Modify: `credits_view.h/.m`
- Modify: `tools/verify_credits.m`
- Modify: `tools/preview_credits.m`

**Interfaces:**
- Produces:
  - `DeskCreditsPlatformLongCat`（追加为 index 4）
  - `DeskCreditsSlotKindReady / Warning / Stale`
  - `DeskCreditsVisualTokenPacks`
  - `DeskCreditsSlot` 新字段：`currentBalance / queuedBalance / nearestExpiryAt / packCount`
  - `centerWithMiniMax:trae:qoder:workbuddy:longcat:`
  - `kCreditsViewWidth=868`、`kCreditsViewHeight=132`、`kSlotCount=5`

- [x] **Step 1: 改失败测试为五槽口径**

将槽数、宽度、顺序、汇总与 tooltip 断言改为五平台；新增：

```objc
Say(fabs(kCreditsViewWidth - 868.0) < 0.01 && [view slotCountForVerify] == 5, @"868×132 五槽");
Say([[view platformNameForVerify:4] isEqualToString:@"LongCat"], @"第五槽是 LongCat");
Say([[view balanceTextForVerify:4] isEqualToString:@"508.16万"], @"LongCat 主数字是全部可用");
Say([[view pillTextForVerify:4] isEqualToString:@"刷新"], @"LongCat 药丸只刷新");
Say(![[view tooltipTextForVerify] containsString:@"LongCat · 最近签到"], @"LongCat tooltip 不出现签到语义");
```

- [x] **Step 2: 运行失败测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)"`
Expected: 旧四槽/700 宽断言失败，证明测试已覆盖新布局。

- [x] **Step 3: 实现中心槽位**

LongCat 正常使用 Ready/青色；低额度与将到期使用 Warning/琥珀；旧数据使用 Stale/琥珀；未登录 NeedsAuth/红色；刷新中 Working。主读数调用 `DeskLongCatFormatTokens(balance)`，记录行显示当前包，底部显示资源包点与最近到期。actionTitles 只含登录、刷新、打开用量页。

- [x] **Step 4: 实现视图**

宽度改 868，槽数改 5，保持 12pt 边距、10pt 间距、114pt 槽高。LongCat Pill 文案为登录/同步中/重试/刷新；双击与单击都走刷新，不签到。tooltip 展示精确总量、当前包、待消耗包、到期与上次同步，不展示 Cookie。

- [x] **Step 5: 更新预览**

`previewFullCenterWithMiniMax` 增加 LongCat 示例槽；`preview_credits` 输出正常、未登录、同步失败、旧数据四种 LongCat 状态。

- [x] **Step 6: 运行测试**

Run: `./build.sh --tools && ./build/tools/verify_credits "$(pwd -P)" && ./build/tools/preview_credits build/credits_longcat_preview mock 2`
Expected: 五槽断言通过，预览 PNG 生成且 LongCat 数字可读。

### Task 4: 主程序调度、登录入口与构建接线

**Files:**
- Modify: `main.m`
- Modify: `build.sh`
- Modify: `README.md`
- Modify: `tools/probe_credits_click.m`（若其 fixture 依赖四槽）
- Modify: `tools/try_credits.m`（若其状态输出依赖四平台）

**Interfaces:**
- Consumes: Task 1–3 的全部公开接口。
- Produces: 运行中的 DeskBoard 在启动时加载 LongCat 快照；有会话则刷新；无会话显示登录入口；菜单与卡片动作一致。

- [x] **Step 1: 写主程序集成检查清单**

核对 provider 创建、回调切主线程、center 合成、tick、菜单 action selector、单击/双击/Pill/Open 分发、窗口尺寸与摆位。任何 LongCat 分支都不得调用 `claimAsync` / `claimSync`。

- [x] **Step 2: 接入 provider 与调度**

在现有 Credits provider 初始化旁创建 `DeskLongCatCredits`，使用同一 Credits 目录和默认 Keychain service。`start` 后加载/刷新；现有每分钟 tick 中调用 LongCat `tick`，由 provider 自身执行 900 秒阈值。回调沿用现有主线程更新模式。

- [x] **Step 3: 接入登录窗口与动作**

LongCat 未登录时打开 `DeskLongCatLoginWindow`；`onCookies` 调 `completeAuthorizationWithCookies:completion:`，成功关闭，失败显示错误。打开动作使用 `https://longcat.chat/platform/usage?tab=token`。刷新动作只调 `refreshAsync`。

- [x] **Step 4: 更新 build.sh**

`--check` 语法行、主链接行、`verify_credits` / `preview_credits` / `probe_credits_click` / `try_credits` 工具行加入 `longcat_credits.m`；主链接加入 `longcat_login.m` 和 `-framework WebKit`。保留 Security。

- [x] **Step 5: 更新 README**

记录五平台矩阵、LongCat 全部可用口径、Cookie 登录、15 分钟刷新、0600 快照、Keychain 会话、无签到与手动登录验证步骤。

- [x] **Step 6: 严格编译**

Run: `./build.sh --check`
Expected: 全仓库零警告，所有断言通过。

### Task 5: 完整验证与交付审计

**Files:**
- Modify: `tools/verify_credits.m`（仅在审计发现覆盖不足时）
- Modify: `README.md`（仅在验证结果需要补充时）

- [x] **Step 1: 构建开发 App**

Run: `./build.sh --build`
Expected: 生成 `build/DeskBoard.app`，不安装、不停止生产实例。

- [x] **Step 2: 运行离线真渲染**

Run: `./build/tools/preview_credits build/credits_longcat_preview mock 2`
Expected: 868×132 五槽图生成；检查 LongCat 主数字、当前包、到期、未登录与旧数据状态。

- [x] **Step 3: 运行点击命中断言**

Run: `./build/tools/probe_credits_click`（若该工具支持离线 fixture）
Expected: LongCat 单击/双击/Pill 都只触发刷新回调，Open 只触发打开回调，不触发签到回调。

- [x] **Step 4: 审计需求到产物**

逐项核对：868×132、五槽顺序、全部可用总量、当前/待消耗/到期、15 分钟刷新、网页登录、Keychain、0600 快照、401、断网旧值、无签到、构建与文档。

- [x] **Step 5: 记录人工验证边界**

真实 LongCat 登录与余额同步必须由用户在 WKWebView 中完成；在用户完成前，不把“真实账号登录已通过”写成已验证。

---

## Self-Review

- 设计口径：Task 1 汇总全部有效资源包，Task 3 显示紧凑总量，Task 4 接入真实 provider，无断链。
- 无签到边界：Task 3 的 Pill/tooltip/actionTitles 与 Task 4 的分发都显式排除签到。
- 登录边界：Task 2 只捕获本次 WKWebView 会话 Cookie，Task 4 由用户本人完成登录。
- 类型一致性：`DeskLongCatSnapshot.balance` 是全部可用，`currentBalance/queuedBalance` 仅作拆分；视图不再读 `currentLot` 原始字段。
- 验证覆盖：Task 1–3 有离线断言和真渲染，Task 5 做构建与需求审计；真实登录保留人工验证项。
