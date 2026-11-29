# 绿了么 (LvLeMe) 插件化扩展架构规范

> **状态声明**：按照 Phase 1 规划，本仓库当前**不内置**抖音 / 哔哩哔哩的具体平台抓取代码，但底层事件管线、加密信封、数据库分类（`category = 'plugin_ext'`）以及 `ActivityPlugin` 抽象协议均已就位，确保未来可零侵入插拔扩展。

---

## 一、核心设计思想

### 1. 与原生传感器平级的「统一事件总线」
在「绿了么」架构中，手机本地传感器（GPS、围栏、Wi-Fi、解锁、通话）与未来的第三方社交活动插件（哔哩哔哩、抖音、网易云音乐、Steam 等）地位完全平等：

```text
[原生定位/系统状态] ──┐
                      ├──► UnifiedEventPipeline ──► E2EE (AES-256-GCM) ──► SyncTransport
[ActivityPlugin]  ────┘         (去重/节流)                                      │
  ├─ BilibiliPlugin (未来)                                                       ▼
  └─ DouyinPlugin   (未来)                                             伴侣端自动报备流 + 手机报告页
```

- 插件产生的增量事件会直接以标准 `AutoReportEvent` 形态融入伴侣的**自动报备时间线**（例如：`"Ta 刚刚在 B站关注了新 UP 主"`、`"Ta 深夜 01:30 仍在刷抖音"`）。
- 插件产生的汇总指标会自动挂载到**手机使用报告**底部的扩展卡片区，无需修改主页面核心代码。

### 2. 「端侧本地拉取 + 密文摘要同步」原则（严禁服务端托管 Cookie）
为了兼顾**零信任隐私**、**开源合规**与**防平台风控**：
1. **凭证绝不上云**：用户扫码或通过端内 WebView 授权第三方平台后，登录凭据（如 B站 `SESSDATA` / `bili_jct` 或抖音 WebView Cookie）**仅保存在本人手机本地的硬件安全存储 (`FlutterSecureStorage`) 中**，绝不上传至 Supabase 或任何中继服务器。
2. **本机真实网络环境低频拉取**：由本人手机端按不低于 `10–15 分钟` 的节流周期拉取增量变化，IP 与设备环境均为本人真实环境，大幅降低异地风控和封号风险。
3. **双向知情与一键吊销**：开启任一插件需本人显式同意授权范围，随时可在设置页调用 `revokeAndClearCredentials()` 彻底清除本机凭据（并如实通知伴侣该插件已关闭）。

### 3. 优雅降级与故障隔离 (`PluginHealthState`)
每个插件独立维护运行状态：`active`、`authExpired`、`rateLimited`、`disabled`。
当第三方平台风控升级或登录态失效时，仅在该插件对应的设置项与报告卡片上展示「登录已过期，待对方重新验证」，**绝对不影响定位、轨迹、自动报备、紧急联系等主干功能**。

---

## 二、未来 Phase 2 接入路线参考

### 1. 哔哩哔哩插件 (`BilibiliPlugin` — 高可行性)
- **授权方式**：端内调用 B站官方 Web 二维码登录流（`passport.bilibili.com/x/passport-login/web/qrcode/generate`），本人扫码授权。
- **推荐同步维度（均只传加密摘要）**：
  - 最近观看历史（视频标题、UP主、观看时间、观看终端如 Android/iPhone/Web）。
  - 最近新关注 UP 主列表（按关注时间增量 diff，经典「查岗」场景）。
  - 最近点赞 / 投币 / 收藏视频动态。
- **技术要点**：使用社区成熟的 WBI 签名算法，严格遵守 `>= 10 分钟` 轮询间隔与指数退避。

### 2. 抖音插件 (`DouyinPlugin` — 双层降级方案)
鉴于字节系较严格的加密签名（`a_bogus`）与验证码风控，建议采用两层互补架构：
- **基础层（零风控，Android Phase 1 原生能力已覆盖）**：直接复用 `AppUsageTracker` (`UsageStatsManager`) 统计当日刷抖音总时长、打开次数与深夜刷抖音自动报备，无需登录抖音账号。
- **内容层（Phase 2 插件扩展）**：
  - 通过本机内置 WebView 加载 `www.douyin.com` 由本人扫码登录，利用真实 WebView 引擎自然携带合法环境参数拉取增量变化（喜欢列表、新关注列表、网页端观看历史）；
  - 或在伴侣开启抖音「公开喜欢/关注」设置时，采用极轻量的公开主页增量对比模式；
  - 触发风控或 Cookie 过期时自动进入 `authExpired` 状态并提示本人重新验证，绝不死循环重试。

---

## 三、插件接口约定

核心协议定义位于 [activity_plugin.dart](../app/lib/core/plugins/activity_plugin.dart)，新插件只需实现 `ActivityPlugin` 并在 `ActivityPluginRegistry` 中注册即可自动接入设置页、报备流与 E2EE 同步管线。
