## 改动说明
<!-- 简要说明本次 PR 做了什么、解决了什么问题，如有对应 Issue 请使用 Closes #编号 关联 -->


## 改动类型
- [ ] 新功能（`feat`）
- [ ] 问题修复（`fix`）
- [ ] 重构 / 性能优化（`refactor` / `perf`）
- [ ] 测试补充（`test`）
- [ ] 文档与工程配置（`docs` / `chore`）

## 本地验证情况
- [ ] 已在 `app/` 下运行 `flutter analyze`，结果为 `No issues found!`
- [ ] 已在 `app/` 下运行 `flutter test`，所有单元测试与 Widget 测试全部通过
- [ ] （如涉及界面改动）已在真机或模拟器验证，并在下方附上了截图 / 录屏
- [ ] （如涉及数据库或同步协议改动）已新增迁移脚本并验证 RLS 隔离（或通过 `live_cloud_e2ee_test.dart`）

## 安全、隐私与代码规范自查
- [ ] **零明文 E2EE**：新增或修改的同步字段均在客户端完成 AES-256-GCM 加密，未向云端数据库或推送载荷写入明文隐私数据
- [ ] **反恶意监控**：未引入隐藏图标、伪装界面、移除常驻守护通知、绕过系统权限或单向静默绑定的逻辑
- [ ] **UI 与坐标规范**：Dart UI 文件统一导入 `package:material_ui/material_ui.dart`；未用系统原生 Emoji 替代主视觉图标或头像；业务坐标坚持 WGS-84 唯一基准
- [ ] **原生通道同步**（如修改 `TelemetryBridge`）：Android Kotlin 与 iOS Swift 契约已同步更新或做了优雅降级
- [ ] **仓库卫生**：已核对 diff 中无 `*.jks`、`key.properties`、`.env`、真实 Supabase / 高德 Key、`agent.md` 或构建产物，且未提及第三方商业竞品名称

## 截图或补充说明
<!-- 涉及 UI 或交互变更时请贴上截图，记得给真实位置与敏感配置打码 -->
