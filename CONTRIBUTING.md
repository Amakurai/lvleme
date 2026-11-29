# 贡献指南（Contributing to 绿了么 / LvLeMe）

感谢你对「绿了么」的兴趣。无论是反馈一个真机兼容性问题、顺手修正一处文案错别字、补充单元测试，还是认领 [路线图（ROADMAP.md）](./ROADMAP.md) 里的新特性，都非常欢迎。

本项目采用 [**GNU AGPL-3.0**](./LICENSE) 开源协议，向本仓库提交的所有代码、文档与素材贡献均默认按同一协议授权发布。

---

## 一、提交前先对齐三条核心底线

在动笔写代码之前，请先确认你的方案不触碰以下红线：

1. **中继零明文（Zero-Trust E2EE）**
   - 坐标、街道地址、Wi-Fi 名称、聊天文字、图片、语音、真实头像照片、手机使用报告、心情/纪念日以及未来插件摘要，**全部必须在客户端本地通过 `E2eeService`（AES-256-GCM）加密后再上传**。
   - 不要把任何用户敏感明文写入 Supabase 表字段、Edge Function 日志或离线推送载荷。
2. **反恶意监控（Anti-Stalkerware）**
   - 保持双向知情授权、6 位安全指纹核对、Android 前台常驻通知栏可见，以及随时可暂停共享与一键解绑销毁云端密文的能力。
   - 不接受隐藏桌面图标、应用伪装、静默后台定位、绕过系统权限或依赖 Root/越狱的 PR。
3. **仓库卫生与合规**
   - 严禁提交任何签名证书与密钥（`*.jks`、`*.keystore`、`key.properties`）、环境变量文件（`.env`）、真实 Supabase / 高德 Key，以及本地构建产物（`dist/`）。
   - 代码、注释、测试数据、文档与 Commit 中请勿提及任何第三方商业同类产品名称。

---

## 二、本地开发环境搭建

### 1. 基础环境要求
- **Flutter SDK**：`3.50+`（当前开发基准为 `Flutter 3.50.1` / `Dart 3.14.0`，`app/pubspec.yaml` 要求 `sdk: ^3.14.0`）
- **Android 调试与构建**：JDK 17 或 JDK 21、Android SDK（`minSdk 24`，Android 7.0+）
- **iOS 调试（可选，仅 macOS）**：Xcode 最新稳定版 + CocoaPods

### 2. 拉取依赖并运行（无需后端即可启动）

```bash
cd app
flutter pub get

# 不传任何 Key，直接进入内置的「本地 E2EE 回环演示模式」
flutter run
```

演示模式同样走完整的 X25519 + HKDF-SHA256 + AES-256-GCM 加解密链路，适合开发和验证绝大多数页面与业务逻辑。如果你需要调试真实云端同步，可以通过 `--dart-define` 传入自己的测试 Supabase 实例，或在运行后进入 App 的「设置 → 云端 / 自托管后端配置」填写：

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://your-test-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key
```

> **Windows 开发者提示**：如果你的仓库位于包含中文字符的目录路径下，编译 Android Release APK 时 Flutter 底层的 `gen_snapshot.exe` 可能因非 ASCII 路径报错。在 PowerShell 中用 `subst L: "你的仓库路径"` 映射一个临时纯英文盘符，再进入 `L:\app` 执行 `flutter build apk --release` 即可解决，编译完记得 `subst L: /D` 卸载。

---

## 三、代码规范与工程约定

为了让整个代码库保持干净一致，请遵循以下约定：

### 1. Flutter UI 组件库与状态管理
- **统一导入 `material_ui`**：本项目已迁移至独立包 `material_ui: ^1.1.0`，**所有 Dart 页面与组件统一使用 `import 'package:material_ui/material_ui.dart';`**，请勿再导入旧版 `package:flutter/material.dart`。
- **Riverpod 3 写法**：状态管理采用 `flutter_riverpod: ^3.5.0` 的 `Notifier` / `NotifierProvider` 模式，新增状态尽量收敛到对应的控制器或独立 Provider 中。

### 2. 视觉与图形规范（拒绝用系统 Emoji 拼装界面）
- **不要使用原生系统 Emoji 作为主视觉图形**：功能图标、默认头像、戳一戳贴纸、空状态插画等主 UI 元素一律使用矢量组件或仓库内的原创插画资源，避免不同手机系统字体风格割裂。
- **复用现有设计系统**：
  - 色彩与触感基础组件见 [`app/lib/core/theme/lv_theme.dart`](./app/lib/core/theme/lv_theme.dart)（`LvColors`、`LvSurfaceCard`、`LvTactileButton`、`LvSectionHeader`）；
  - 头像与插画组件见 [`app/lib/core/theme/lv_illustrations.dart`](./app/lib/core/theme/lv_illustrations.dart)（`LvAvatarView` 及 `app/assets/avatars/` 下的 6 套原创手绘头像）。
- **保持界面温和清爽**：面向用户的地图主屏不堆叠 `E2EE / WebSocket / GCJ-02 / Demo` 等内部调试状态标签；安全核验与连接诊断收敛在「设置」页内。

### 3. 坐标系统约定（WGS-84 为唯一规范坐标）
- 全链路持久化、密文同步、测距、围栏判定与足迹聚类**统一使用 WGS-84 坐标**。
- 仅在渲染高德中文底图或唤起外部高德导航时，通过 `CoordConverter.wgs84ToGcj02` 做展示层实时转换；如果从高德底图拾取了点位需要回写业务模型，必须经 `CoordConverter.gcj02ToWgs84` 反算回 WGS-84，确保高德与 OpenStreetMap 切换零偏移。

### 4. 原生桥接与数据库迁移
- **双端通道保持一致**：修改 `app/lib/native_bridge/telemetry_bridge.dart` 时，请同步检查 Android（`app/android/app/src/main/kotlin/top/lvleme/lvleme/`）与 iOS（`app/ios/Runner/`）两端实现。对于 iOS 系统沙盒明确不支持的能力，返回明确的降级值即可，不要抛出未实现异常。
- **数据库迁移只增不改**：对表结构、RLS 策略或 RPC 函数的改动，请按递增编号在 `supabase/migrations/` 下新建 SQL 文件（不要直接修改已经发布过的旧迁移文件），并确保所有新表开启 RLS、为 `authenticated` 角色配置最小必要 `GRANT`。

### 5. Widget 测试注意事项
- 地图组件中的 `LvPartnerMapPin` 默认带有持续循环的雷达波纹动画（`animateHalo: true`）。在 Widget 测试里如果要使用 `pumpAndSettle()`，请关闭该动画参数或改用指定时长的 `pump(...)`，避免无限 Ticker 引发测试超时。

---

## 四、提 PR 前的本地必检步骤

提交 Pull Request 前，请在 `app/` 目录下确认以下两条命令全部零错误通过：

```bash
cd app

# 1. 静态分析（必须输出 No issues found!）
flutter analyze

# 2. 全量离线单元测试与 Widget 测试（必须全部 PASS）
flutter test
```

如果你的改动涉及加解密协议、Supabase 同步传输或 RLS 策略，建议额外使用自己的测试 Supabase 项目运行一次三账号端到端集成测试（测试脚本会自动模拟伴侣 A/B 与陌生人 Eve，并在结束时调用 `dissolveAndWipe()` 清理测试数据）：

```bash
flutter test test/live_cloud_e2ee_test.dart \
  --dart-define=SUPABASE_URL=https://your-test-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-publishable-or-anon-key
```

---

## 五、分支、Commit 与 PR 协作流程

1. **先聊再做（大型改动）**：如果计划实现跨模块的新功能（例如 Phase 2 社交活动插件、iOS WidgetKit 或新后端适配器），建议先提一个 Feature Request Issue 对齐接口和边界，减少返工。
2. **切出独立分支**：从最新 `main` 切出职责单一的分支，命名清晰即可：
   - `feat/voice-message-wave`
   - `fix/android-alarm-audio-focus`
   - `docs/selfhost-sqlite-guide`
3. **Commit 信息风格**：采用简明的 Conventional Commits 格式，中文或英文均可，说清改动模块与目的：
   - `feat(map): 支持在地图上拖动选点编辑围栏`
   - `fix(report): 修正跨零点网络切换时段统计边界`
   - `test(geo): 补充 GCJ-02 反算精度边界用例`
   - `docs: 补充国产机型后台保活配置说明`
4. **提交 Pull Request**：
   - 保持单个 PR 范围聚焦，不要把无关的格式重排和核心逻辑混在同一个提交里；
   - 完整勾选 PR 模板中的安全、隐私与测试核对项；
   - 涉及界面或交互改动时，请顺手贴上真机或模拟器的前后对比截图。

如果你在搭建环境或阅读代码时卡住了，随时欢迎在 Issue 里提问，我们一起把「绿了么」做得更顺手、更安心。
