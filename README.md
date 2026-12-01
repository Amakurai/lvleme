<div align="center">

<img src="./docs/app-icon.png" width="108" height="108" alt="绿了么 LvLeMe App Icon" />

<h1>绿了么 · LvLeMe</h1>

<p>一款开源、端到端加密（E2EE v2）、零服务器成本即可部署的跨端情侣守护 App</p>

<p>
  <a href="./LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-84cc16.svg?style=flat-square" alt="License: AGPL-3.0" /></a>
  <a href="https://flutter.dev"><img src="https://img.shields.io/badge/Flutter-3.50+-02569B.svg?style=flat-square" alt="Flutter 3.50+" /></a>
  <a href="#端到端加密与反恶意监控原则"><img src="https://img.shields.io/badge/Security-E2EE%20v2%20%7C%20TOFU-171a18.svg?style=flat-square" alt="E2EE v2 + TOFU" /></a>
  <a href="#方式一0-元免费云端部署supabase推荐"><img src="https://img.shields.io/badge/Backend-Supabase%20%2F%20Self--Hosted-3ecf8e.svg?style=flat-square" alt="Supabase / Self-Hosted" /></a>
</p>

<p>
  <a href="#为什么做这个项目">初衷</a> ·
  <a href="#视觉与设计预览">视觉预览</a> ·
  <a href="#核心功能一览">核心功能</a> ·
  <a href="#端到端加密与反恶意监控原则">安全架构</a> ·
  <a href="#完整部署与运行指南">部署指南</a> ·
  <a href="./ROADMAP.md">路线图</a> ·
  <a href="./CONTRIBUTING.md">参与贡献</a>
</p>

</div>

---

## 为什么做这个项目

身边很多异地或者通勤时间错开的情侣，都有互相看一眼位置、确认对方平安到家的习惯。但找了一圈市面上现成的同类工具，总有两个地方让人犹豫：一是稍微实用一点的功能（比如轨迹回看、自动报备、桌面小组件）动辄按月收不低的会员费；二是把两个人的实时坐标、常去地点、Wi-Fi 名称、每天亮屏和手机使用记录全部明文存在别人的商业服务器上，想想总归不太踏实。

所以利用业余时间写了「绿了么」。出发点很简单：**代码完全开源可审计，所有敏感数据只在两台手机之间做端到端加密（中继服务器永远只看到乱码），而且不需要买云服务器，用免费档 Supabase 或家里闲置的 NAS 就能跑起来。** 在保证安全底线的前提下，也花了不少心思把配色、暖炭黑夜间模式、插画头像和交互手感打磨得温和清爽，让它更像两个人的日常小天地，而不是冷冰冰的监控面板。

---

## 视觉与设计预览

<p align="center">
  <img src="./docs/brand-showcase.png" alt="绿了么品牌视觉、色板与 6 套手绘萌宠头像" width="96%" />
</p>

界面摒弃了常见的灰白监控风格与原生系统 Emoji 拼接，提供 **浅色暖纸（`#F6F7F2`）** 与 **暖炭黑夜间模式（`#121513`）** 两套完整主题（支持跟随系统 / 手动切换），搭配 **活力青柠绿（`#B6F553`）**、**深邃墨黑（`#171A18`）** 与 **暖意珊瑚（`#FF7A45`）**，所有文本与语义徽章均按 WCAG AA 对比度校准，辅以 1px 细描边卡片和手账式的轻量层级。

内置 6 套统一粗线风格的原创手绘萌宠头像（焦糖小熊、牛油果猫、奶油兔兔、柴犬旺财、抹茶蛙蛙、橘子小狐）；如果你更喜欢用两个人的真实合影或自拍，也可以在设置中直接上传真实照片，照片会在本地压缩后通过端到端加密链路同步给对方，绝不以明文落库。

---

## 核心功能一览

### 1. 实时定位、可视化围栏与双引擎地图
- **清爽全屏主屏、`<35m`「在一起啦」合体徽章与三段磁吸抽屉**：地图顶部去除复杂的技术角标，只保留伴侣头像守护状态与快捷入口；当两台手机真实距离小于 **35 米** 时，地图大头针自动合并为暖心的 **「在一起啦」双头像爱心合体徽章**，彻底避免大头针重叠遮挡。底部抽屉支持三段高度顺滑拖动，展示实时距离、**恋爱纪念日天数（「在一起第 N 天」）** 与彼此的 **6 款手绘实时心情状态**，展开即可一键发送「想你啦 / 记得喝水 / 早点睡呀 / 平安到家 / 抱抱你」手绘互动贴纸戳一戳关心对方。
- **高德中文与开源地图双引擎零漂移**：支持在「高德中文（GCJ-02）」与「OpenStreetMap 开源（WGS-84）」之间随时切换。应用底层始终以标准 WGS-84 保存原始轨迹，仅在渲染高德底图或一键唤起高德导航时实时纠偏，切换地图引擎绝不会出现轨迹错位。
- **可视化地图电子围栏（含重叠提醒与常去快选）**：告别手输坐标，直接在地图上拖动十字准星选点，支持一键逆地理编码解析街道地址、滑动实时预览 `100m–1000m` 触发圆圈、从常去地点一键快选、与已有围栏范围重叠时自动提醒，并可选择家 / 公司 / 学校 / 公园 / 咖啡馆分类。
- **智能省电守护与单人真实模式**：地图大头针同步呈现实时距离、移动速度与出行方式、电量及充电状态、应用在线状态，以及 Android 端虚拟定位风险提醒；后台定位支持「智能自适应 / 极致省电 / 高精度实时」三档省电策略，按静止、熄屏、步行与乘车动态调整采样频率并过滤室内 GPS 漂移噪点。未绑定伴侣或未配置云端后端时，也可直接进入「单人真实守护模式」，纯本地记录自己的真实定位、足迹时光轴、手机使用报告与个人报备本，随时一键升级双人端到端加密守护。

### 2. 自动报备与加密图文、语音私聊
- **智能防抖自动报备与弱网密文补传**：内置本地状态机引擎（`AutoReportEngine`），在进入/离开自定义地理围栏（家、公司、学校等）、切换出行方式、连接/切换 Wi-Fi、开始充电、电量低于 15% 低电量提醒，或白天超过 12 小时未见活跃时，自动生成温和的报备动态并去重防刷屏；遇到地铁、电梯等弱网断联场景时，自动将已加密的 AES-256-GCM 信封暂存至本地零明文补传队列，联网或切回前台后自动重连并按序补传。
- **端到端加密图文、语音聊天与报备回心互动**：时间线按日期分组展示清晰分隔线（今天 / 昨天 / 日期），除文字和手绘贴纸外，支持发送 **AES-256-GCM 端到端加密照片**（渐进压缩、可选配文、点击全屏双指缩放查看）以及 **原生低码率 AAC 端到端加密语音留言**（「按住说话」、上滑取消、真实原生播放完成事件驱动声波状态）；轻点或双击伴侣的自动报备卡片可回一颗小珊瑚心（`sendHeartReaction`），也支持按「全部 / 对话 / 自动报备 / 重点提醒」快速筛选并一键深链跳转对应的足迹点或手机使用报告。

### 3. 双人足迹时光轴
- **「Ta / 我」双视角 7 天回溯**：顶部支持随时切换查看伴侣或自己的历史轨迹，近 7 天数据在本地分片存储与云端密文快照（14 天 TTL）中双向保留，重启应用不丢记录；从手机报告或报备卡片点击跨日地点时可自动切换到目标日期并居中高亮。
- **停留聚类与浮云地标气泡**：自动过滤低精度漂移点，将原始轨迹聚类为「停留」与「移动」两类路段，在地图上用带分类图标（家、公司、学校、公园、咖啡馆等）的浮云气泡标出停留地点，支持一键「全景查看当天路线」。
- **平滑插值轨迹回放（`1x / 2x / 4x`）**：轨迹回放锁定快照防实时定位漂移，地图镜头随插值头像平滑跟进，支持进度条拖动与 `1x / 2x / 4x` 三档倍速切换。

### 4. 手机使用报告、7 天洞察与跨端合规权限体检
- **双视角每日报告与周度洞察**：支持在「Ta 的报告 / 我的报告」之间一键切换，除当日亮屏时长、解锁次数、常用 App 排行、全天 Wi-Fi / 5G / 4G 网络时间线和「边走边玩手机」提醒外，还提供 **昨夜作息节奏**（最晚亮屏与清晨首次解锁，无数据时诚实展示「暂无作息数据」）、**近 7 天用机趋势柱状图**（支持切换亮屏时长 / 解锁次数）以及 **本周常去 Top 3** 停留排行。
- **双端差异化权限守护体检**：
  - **Android（6 项 + Android 14+ 全屏提醒检查）**：集中引导实时定位、后台始终定位、消息通知、通话状态、屏幕使用时长、电池后台防杀白名单与 Android 14+ 全屏紧急提醒授权，附带小米 / 华为 / OPPO / vivo 后台保活操作说明；
  - **iOS（4 项合规权限体检与沙盒说明）**：自动切换为 iPhone 专属 4 项体检（使用期间定位、后台持续定位、报备与消息通知、运动步态与后台刷新），不展示 Android 专属权限或保活贴士，并在手机报告页透明展示 iOS 系统沙盒说明。
- **纪念日、温柔定时暂停与关怀设置**：可在设置页记录恋爱纪念日（端到端加密同步）、自由开启本地每日喝水与晚安作息提醒，并支持 **「暂时隐身 2 小时」温柔定时暂停**（准备小惊喜时暂停共享并轻柔通知对方，到期自动恢复）。

### 5. Android 10–15 锁屏静音穿透紧急提醒与开机自启
- 当联系不上对方且确实有急事时，可发起全屏荧光青柠雷达波纹紧急强提醒，内置防误滑返回锁（`PopScope`）与 **快捷安抚胶囊**（「马上回电」「平安勿念，稍后联系」一键停铃并同步写入加密回复）。
- Android 端通过原生 `EmergencyAlertActivity` 与高优先级全屏通知通道适配 **Android 10–15 后台启动限制（BAL）与 Android 14+ `USE_FULL_SCREEN_INTENT` 权限**，调用系统闹钟音频通道（`USAGE_ALARM`）在锁屏与普通静音状态下持续响铃震动，直到伴侣确认收到；同时内置 `BootCompletedReceiver`，手机重启后按用户偏好自动恢复前台守护服务。

### 6. Android 4×2 桌面实时距离小组件
- 原生 Kotlin `AppWidgetProvider` 实现的 4×2 桌面卡片，亮屏即可在桌面直接看到彼此实时距离、对方所在地点、电量与充电状态以及最近更新时间，轻点小组件即可直达实时地图；解绑销毁时自动清空小组件缓存。

---

### Android 与 iOS 能力对照表

受限于两个操作系统的底层权限与沙盒机制，我们选择**完全遵守系统规范、不做任何越狱或违规绕过**。以下是两端真实支持情况的透明对照：

| 功能模块 | Android（7.0 / API 24+） | iOS（合规版） |
| --- | --- | --- |
| 实时定位与后台持续守护 | 完整支持（前台常驻通知栏服务 + GPS + 开机自启恢复） | 完整支持（CoreLocation 始终定位 + 显著位置变化） |
| 高德中文 / OSM 双地图引擎与足迹回放 | 完整支持（含 `1x / 2x / 4x` 平滑回放） | 完整支持（含 `1x / 2x / 4x` 平滑回放） |
| 端到端加密聊天、发图、语音、贴纸与真实头像 | 完整支持 | 完整支持 |
| 权限守护体检向导 | 6 项核心权限 + Android 14+ 全屏紧急提醒授权 + 国产机型保活贴士 | 4 项 iOS 合规权限体检（定位、后台定位、通知、运动步态与后台刷新） |
| 电量、充电状态与全天网络切换时间线 | 完整支持（含 Wi-Fi 名称） | 支持（NWPathMonitor 区分 Wi-Fi / 5G 流量 / 离线，不含未授权 SSID） |
| 解锁次数统计与「边走边玩手机」识别 | 完整支持（系统解锁广播 + 硬件 `TYPE_STEP_DETECTOR` 计步器） | 启发式支持（数据保护解锁通知 + `CMMotionActivity` 结合前台状态） |
| 常用 App 使用时长分布 & 通话时长报备 | 完整支持（需本人显式授予使用情况访问与通话状态权限） | 不支持（遵循 iOS 系统沙盒隐私限制，页面内透明说明） |
| 虚拟定位风险提示 | 支持（读取系统 Mock Location 标记） | 不适用（未越狱系统无虚拟定位接口） |
| 锁屏静音穿透紧急强提醒 | 完整支持（适配 Android 10–15 全屏意图 + `USAGE_ALARM` 穿透响铃） | 高优先级本地通知提醒（静音穿透需苹果单独审批 Critical Alerts 资质） |
| 桌面实时距离小组件 | 已内置 4×2 原生桌面小组件 | 已同步写入本地 `UserDefaults` 快照，待补充 WidgetKit 扩展 |

---

## 端到端加密与反恶意监控原则

### 零信任端到端加密流程（E2EE v2 + TOFU 公钥钉扎）

「绿了么」的后端本质上只是一个「只负责存和转发密文的信箱」。两台手机在首次启动时各自在系统安全存储（Android Keystore / iOS Keychain）中生成独立的 **X25519** 密钥对；配对成功后，双方用**自己的私钥 + 对方的公钥**配合 `couple_id`，通过 **HKDF-SHA256** 独立推导出同一把 256 位会话密钥，并对本地首次确认的伴侣公钥进行 **TOFU（Trust On First Use）硬件钉扎**。之后的所有位置、足迹、聊天文字、图片、语音、真实头像与报告均在本地使用 **AES-256-GCM（E2EE v2）** 加密后上传，且在 AAD 中严格绑定 `couple_id + sender_id + category + schema_ver`，防止跨用户反射与协议降级攻击。

```mermaid
flowchart TD
    subgraph ClientA["伴侣 A 手机 · 本地加密 (E2EE v2)"]
        A1["X25519 私钥仅存系统安全区 + 钉扎伴侣公钥 (TOFU)"] --> A2["X25519 + HKDF-SHA256 派生会话密钥"]
        A2 --> A3["AES-256-GCM (绑定发送方 AAD) 加密实时态、消息、照片与报告"]
    end

    subgraph Relay["零信任中继层 · Supabase / 自托管 Docker"]
        R1["分表存密文: encrypted_live_state + encrypted_events + daily_snapshots"]
        R2["RLS 行级隔离 + 窄权限 RPC 封堵越权 + 30天事件/14天快照 TTL"]
        R1 --- R2
    end

    subgraph ClientB["伴侣 B 手机 · 本地解密"]
        B1["X25519 私钥仅存系统安全区 + 校验 TOFU 钉扎公钥"] --> B2["独立派生同一共享密钥 + 核对 6 位 / 60 位完整安全码"]
        B2 --> B3["本地验签解密并渲染地图、报备流与桌面小组件"]
    end

    A3 -->|"上传密文"| R1
    R1 -->|"Realtime 实时下发密文"| B3
```

即使中继服务器数据库被完整拖库，攻击者看到的也只有随机密文与时间戳，无法还原任何经纬度、地名、聊天记录或手机使用详情；若中继服务器试图篡改伴侣公钥，客户端会立即触发 **fail-closed 伴侣加密身份变更提醒** 并暂停自动同步，直到双方核对安全码后显式确认。在 **「设置 → 高级与安全验证」** 中还可以随时查看 **60 位完整安全码（12 组 × 5 位）** 与 **最新密文信封实时抽检**。

### 反恶意监控（Anti-Stalkerware）四条底线

1. **强制双向授权与安全配对**：配对必须由一方生成 6 位邀请码（含 15 分钟倒计时、`lvleme://pair?code=XXXXXX` 深链与二维码），另一方主动输入、扫码或一键粘贴并通过数据库原子函数 `accept_couple_invite` 核销，无法单方面添加或暗中绑定；数据库层面撤销了对 `couples` 表的直接更新权限，杜绝越权强配或已解绑关系复活。
2. **6 位快捷安全码 + 60 位完整安全核对码**：配对后双方页面会基于两人公钥生成完全对称的 6 位快捷码（`XXX-XXX`）与 60 位高强度核对码（12 组 × 5 位），当面或语音核对一致即可排除中间人风险。
3. **后台透明常驻**：Android 后台守护服务始终保持系统通知栏常驻可见，绝不隐藏桌面图标，也不提供伪装应用或静默后台模式。
4. **温柔定时暂停与一键彻底销毁**：任何一方随时可以开启 **「暂时隐身 2 小时」** 或长期暂停共享，也可以点击「解绑并销毁数据」调用 `dissolve_couple_and_wipe` 彻底清空云端该配对的全部实时态、密文事件与每日快照，并自动退出设置页回到未配对状态；关闭定位或关键权限也会如实记为公开状态提醒伴侣。

---

## 完整部署与运行指南

项目对后端完全解耦，提供了三种运行方式，新手推荐直接从 **方式一（0 元免费 Supabase）** 开始：

> **小提示**：如果你只想快速体验界面，直接下载开源版 APK 或执行 `flutter run` 即可进入内置的「本地 E2EE 演示模式」或切换为「单人真实守护模式」；准备好自己的后端后，既可以在 App 的 **设置 → 高级与安全验证 → 云端 / 自托管同步服务** 中直接填入 URL 和 Key（无需重新编译），也可以按方式三编译出绑定好后端的双机开箱即用安装包。

---

### 方式一：0 元免费云端部署（Supabase，推荐）

单对情侣每天产生的加密事件与快照体量极小，完全落在 [Supabase](https://supabase.com) 永久免费额度内（500 MB 数据库 + Realtime 实时通道），全程只需在网页后台点几下，约 5 分钟即可搞定：

1. **新建项目**
   - 登录 [Supabase Dashboard](https://supabase.com/dashboard)，点击 **New project**。
   - 填写项目名称和数据库密码，区域（Region）建议选择 **Southeast Asia (Singapore)**，国内直连延迟和稳定性较好。等待 1–2 分钟初始化完成。

2. **开启匿名登录（Anonymous Sign-Ins）**
   - 进入左侧菜单 **Authentication → Sign In / Providers**。
   - 找到 **Anonymous Sign-Ins** 开关并将其打开（Save）。
   - *说明：绿了么不需要收集手机号或邮箱，采用匿名会话结合本机 X25519 密钥完成零隐私身份识别。*

3. **依次执行三条数据库迁移脚本（严格按顺序）**
   - 进入左侧菜单 **SQL Editor**，点击 **New query**。
   - **第一步**：完整复制 [`supabase/migrations/0001_init_schema.sql`](./supabase/migrations/0001_init_schema.sql) 粘贴并点击 **Run**，创建 `profiles`、`couples`、`encrypted_events`、`encrypted_daily_snapshots` 四张基础表、索引与时间戳触发器。
   - **第二步**：新建 Query，完整复制 [`supabase/migrations/0002_rls_and_ttl.sql`](./supabase/migrations/0002_rls_and_ttl.sql) 粘贴并点击 **Run**，为上述 4 张表开启 Row-Level Security（RLS）、配置 `authenticated` 最小必要 `GRANT` 并注册基础 Realtime 发布集。
   - **第三步（必执行 · 安全加固与实时态分表）**：新建 Query，完整复制 [`supabase/migrations/0003_security_hardening_and_live_state.sql`](./supabase/migrations/0003_security_hardening_and_live_state.sql) 粘贴并点击 **Run**。该迁移带来四项关键加固：
     - **封堵 RLS 越权**：撤销 `couples` 表直接 `UPDATE`/`DELETE` 权限，所有配对核销、撤销旧邀请码、暂停/恢复、写入指纹与解绑销毁全部收敛至窄权限 `SECURITY DEFINER` RPC（并加部分唯一索引防止同一账号多活跃配对）；
     - **独立实时态表（`encrypted_live_state`）**：将高频定位（`location_live`）与加密资料/头像同步（`profile_sync`）从 `encrypted_events` 彻底分离，**避免聊天与自动报备记录被高频定位流水冲掉**；
     - **定时暂停与安全载荷约束**：为 `couples` 补齐 `paused_until` 定时恢复字段与 `pause_couple` / `resume_couple` RPC，并为三张密文表增加 512KB 上限与过期事件不可见过滤；
     - **14 天每日快照 TTL**：为 `encrypted_daily_snapshots` 增加 `expires_at` 14 天过期清理机制，限制 `purge_expired_encrypted_events()` 仅 `service_role` 可调用，并在启用 `pg_cron` 的环境中自动注册每日定时清理任务。

4. **核对 Realtime 实时发布已开启**
   - 进入左侧菜单 **Database → Publications**，点击 `supabase_realtime`。
   - 确认 **`couples`**、**`encrypted_events`** 与 **`encrypted_live_state`** 三张表的开关均处于开启状态（第 3 步的 SQL 通常已自动开启，这里核对一眼最稳妥，否则配对回执、聊天或实时定位无法即时推送）。

5. **复制连接凭证**
   - 进入 **Project Settings → API**（新版控制台为 **Project Settings → API Keys / Data API**），复制两项配置：
     - **Project URL**（形如 `https://your-project.supabase.co`）→ 填入 `SUPABASE_URL`
     - **Publishable Key**（或旧版 **anon / public** Key）→ 填入 `SUPABASE_ANON_KEY`
   - *安全提醒：客户端只需且只能使用 Publishable / Anon Key，**千万不要**把 `service_role` / `secret` Key 写入 App 或发给他人。*

6. **（可选）配置中文精准街道名称**
   - 即使不配置任何地图 Key，高德中文底图、坐标纠偏和自定义地理围栏也能直接使用。
   - 如果希望停留点自动解析出更细致的国内街道与门牌号，可在高德开放平台申请一个免费的 **Web 服务 Key**，填入 `AMAP_WEB_KEY`。

---

### 方式二：Docker 私有化自托管（VPS / 家里 NAS）

如果你希望数据彻底留在自己的 VPS、云服务器或家庭 NAS 上，完全不依赖任何第三方云服务，因为客户端通过 `SyncTransport` 与后端彻底解耦，切换成本极低：

1. **生产级完整自托管（推荐）**
   - 参考官方 [Supabase Self-Hosting Docker 文档](https://supabase.com/docs/guides/self-hosting/docker) 拉起自托管实例（修改 `.env` 中的 `POSTGRES_PASSWORD`、`JWT_SECRET`、`ANON_KEY`，并在 Auth 配置中启用 `ENABLE_ANONYMOUS_USERS=true`）。
   - 将本仓库 `supabase/migrations/` 目录下的 `0001_init_schema.sql` → `0002_rls_and_ttl.sql` → `0003_security_hardening_and_live_state.sql` 按顺序导入自托管 PostgreSQL。
   - 在客户端 **「设置 → 高级与安全验证 → 云端 / 自托管同步服务」** 或编译参数中，将 `SUPABASE_URL` 改为你的自托管域名/局域网地址、`SUPABASE_ANON_KEY` 改为你自己的 `ANON_KEY` 即可无缝切换。

2. **本地一键验证 `0001`–`0003` 表结构、RPC 与 RLS 策略**
   - 仓库根目录提供了开箱即用的 [`docker-compose.selfhost.yml`](./docker-compose.selfhost.yml)，**已内置本地 `auth` schema 初始化脚本 [`supabase/dev_init_auth_stub.sql`](./supabase/dev_init_auth_stub.sql)**（按 `0000_dev_auth_stub.sql` 顺序自动挂载在 `0001` 之前，补齐 `auth.users`、`auth.uid()`、`authenticated` / `service_role` 角色与 `supabase_realtime` 发布集占位），纯 `postgres:16-alpine` 容器即可完整无报错跑通 **`0001` → `0002` → `0003`** 全部迁移：
   ```bash
   docker compose -f docker-compose.selfhost.yml up -d
   ```
   - 启动后即可在本地 `localhost:54322`（库名 `lvleme`）直接验证 SQL 迁移、约束、窄权限 RPC 与行级隔离规则。

---

### 方式三：本地运行与编译正式签名 Android APK

#### 环境准备
- **Flutter SDK**：`3.50+`（当前基准 `Flutter 3.50.1` / `Dart 3.14.0`）
- **Java / Android 工具链**：JDK 17 或 JDK 21（Gradle 9.5 推荐 JDK 21）、Android SDK（`minSdk 24`，兼容 Android 7.0 及以上设备）

#### 1. 拉取依赖与零配置本地演示模式启动

```bash
cd app
flutter pub get

# 不传任何 Key，直接以本地 E2EE 回环演示模式体验全部 UI 与功能
flutter run
```

#### 2. 连接自己的 Supabase 调试或编译双机直连包

通过 `--dart-define` 在编译时将你的 Supabase 地址注入客户端，发给另一半安装后无需手动填配置，打开即可扫码、`lvleme://` 链接粘贴或输码配对：

```bash
cd app
flutter run \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key \
  --dart-define=AMAP_WEB_KEY=optional-amap-web-key
```

#### 3. 生成 Android 正式签名证书并配置 `key.properties`

长期自用建议生成自己的发布签名，这样后续更新版本可以直接覆盖安装而不丢本地足迹与密钥：

```bash
# 在 app/android/ 目录下生成签名密钥库（请妥善保管密码与 .jks 文件，切勿提交到 Git）
keytool -genkey -v \
  -keystore app/android/lvleme-release.jks \
  -keyalg RSA -keysize 2048 -validity 10000 \
  -alias lvleme
```

随后在 `app/android/key.properties` 创建如下配置文件（`*.jks` 与 `key.properties` 均已在 `.gitignore` 中忽略）：

```properties
storePassword=你设置的密钥库密码
keyPassword=你设置的密钥密码
keyAlias=lvleme
storeFile=../lvleme-release.jks
```

> `app/android/app/build.gradle.kts` 会自动检测 `app/android/key.properties`：存在时自动使用 `release` 签名，不存在时回退为 `debug` 签名。注意 Gradle 中 `storeFile` 的相对路径以 `app/android/app/` 为基准，因此密钥放在 `app/android/` 时写作 `../lvleme-release.jks`（或直接填绝对路径）。

#### 4. 编译正式 Release APK

macOS / Linux 或纯英文路径的 Windows 下直接执行：

```bash
cd app
flutter build apk --release \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key \
  --dart-define=AMAP_WEB_KEY=optional-amap-web-key
```

**Windows 中文目录路径避坑指南**：如果你的仓库放在包含中文字符的路径下（例如 `C:\Users\xxx\Documents\code\绿了么`），Flutter 编译 Release APK 时调用的底层 AOT 编译器 `gen_snapshot.exe` 可能因非 ASCII 路径报错。在 PowerShell 中用系统自带的 `subst` 临时映射为纯英文虚拟盘符即可顺利编译：

```powershell
# 将当前中文路径仓库临时映射为 L: 盘
subst L: "C:\你的实际路径\绿了么"
try {
  Set-Location L:\app
  flutter build apk --release `
    --dart-define=SUPABASE_URL=https://your-project.supabase.co `
    --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key `
    --dart-define=AMAP_WEB_KEY=optional-amap-web-key
} finally {
  Set-Location "C:\你的实际路径\绿了么"
  subst L: /D
}
```

编译成功后，安装包位于 `app/build/app/outputs/flutter-apk/app-release.apk`。

#### 5. 自动化质量校验与线上 E2EE 集成测试

```bash
cd app

# 静态代码检查（已开启 strict-casts 与异步资源安全规则）
flutter analyze

# 运行全部离线单元测试、状态架构测试与全链路 UI 回归测试
flutter test
```

部署好自己的 Supabase 项目后，还可以跑一遍仓库内置的**三账号线上集成测试**（自动模拟伴侣 A、伴侣 B 与陌生人 Eve，验证配对、Realtime 实时加解密收发、数据库原始密文零明文、Eve 受 RLS 拦截零可见，并在结束时自动调用 `dissolveAndWipe()` 清理测试数据）：

```bash
cd app
flutter test test/live_cloud_e2ee_test.dart \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key
```

---

## 架构与扩展规划

### 目录结构

```text
├── app/                              # Flutter 跨端主工程（Dart + Android Kotlin + iOS Swift）
│   ├── assets/avatars/               # 6 套原创手绘情侣萌宠头像
│   ├── lib/
│   │   ├── core/                     # E2EE v2、WGS-84/GCJ-02、派生 Provider、地理编码、双模同步、插件与主题
│   │   ├── features/                 # 实时地图、自动报备私聊、双人足迹、手机报告、紧急提醒、配对与设置
│   │   └── native_bridge/            # Flutter <-> Android/iOS 原生通道桥接（定位遥测 + 语音录制播放）
│   ├── android/                      # Kotlin 前台守护服务、开机自启、UsageStats、锁屏闹钟与 4x2 桌面小组件
│   ├── ios/                          # Swift CoreLocation / CMMotionActivity / NWPathMonitor / 语音媒体实现
│   └── test/                         # 单元测试、安全与状态测试、全链路 UI 回归测试与可选线上 E2EE 集成测试
├── supabase/
│   ├── dev_init_auth_stub.sql        # 本地 Docker PostgreSQL 验证用 auth / role / publication 占位脚本
│   ├── migrations/                   # 0001 基础表 + 0002 RLS/RPC + 0003 安全加固/独立实时态表/14天快照TTL
│   └── functions/send-push/          # 严格校验 JWT 与事件归属的可选密文推送唤醒 Edge Function
├── docs/
│   ├── app-icon.png                  # 应用图标
│   ├── brand-showcase.png            # 品牌视觉与插画资产预览
│   ├── PLUGIN_ARCHITECTURE.md        # Phase 2 社交活动插件接入规范
│   └── ci.workflow.yml.example       # GitHub Actions 自动校验与多端构建模板
├── .github/                          # Issue 与 Pull Request 中文协作模板
├── ROADMAP.md                        # 产品与技术公开路线图
├── CONTRIBUTING.md                   # 本地调试、代码规范与安全自查贡献指南
└── docker-compose.selfhost.yml       # 自托管说明与内置 auth 占位的本地 PostgreSQL 16 验证编排
```

### Phase 2 社交活动扩展插件与开源共建

很多情侣除了日常位置守护，也希望在双方知情同意的前提下，顺手同步一些轻松的社交动态（比如哔哩哔哩最近看的视频或新关注的 UP 主、抖音日常互动动态）。为了不让这类第三方平台逻辑污染主干、更避免把任何第三方登录 Cookie 交给云端服务器，项目已经提前搭好了插件化扩展底座（`ActivityPlugin` / `ActivityPluginRegistry` 与数据库 `category = 'plugin_ext'` 密文通道），并在「设置 → 高级与安全验证」内提供了运行状态查看与一键撤销授权入口：

- 所有第三方账号凭据（如 Cookie / Token）**严格留在本人手机本地硬件安全区**，绝不上云；
- 仅在本人设备低频拉取增量变化，以端到端加密摘要形式融入伴侣的自动报备流；
- 单个插件遇到登录过期或风控时自动局部降级，绝不影响定位、轨迹与紧急联系等主干能力。

想了解完整演进规划或一起添砖加瓦，欢迎查阅：
- [**产品与技术路线图 (`ROADMAP.md`)**](./ROADMAP.md) — 已落地能力清单、v2.x 演进计划与明确不做事项
- [**贡献指南 (`CONTRIBUTING.md`)**](./CONTRIBUTING.md) — 本地开发环境、UI / 坐标约定与提 PR 前自检清单
- [**插件化扩展架构规范 (`docs/PLUGIN_ARCHITECTURE.md`)**](./docs/PLUGIN_ARCHITECTURE.md) — Phase 2 端侧社交活动插件协议设计

---

## 隐私声明与开源协议

- **使用边界声明**：本项目仅面向**双方明确知情、自愿双向授权**的伴侣或亲友安全守护场景。请勿将本项目及其衍生修改版用于任何未经他人同意的定位追踪、隐私窥探或违反当地法律法规的用途；使用者需自行承担使用与二次部署产生的一切法律责任。
- **开源协议**：本项目采用 [**GNU AGPL-3.0**](./LICENSE) 协议开源。你可以自由学习、自用、修改和二次分发；如果你基于本项目修改代码并对外提供网络服务，请按 AGPL-3.0 协议同步公开对应源码，让隐私保护始终保持透明可验证。
