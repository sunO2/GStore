# GStore 项目开发规则

## 主题 / 设计系统（务必遵守）

GStore 使用 Material 3 + 主题令牌，**禁止硬编码颜色/字号**。详见 `theme-usage-guide.md`。

### 核心规则

1. **颜色/文字**：一律 `Theme.of(context).colorScheme` / `Theme.of(context).textTheme`，禁止 `Colors.blue`、`AppColors.textSecondary` 等硬编码。
2. **弹层（确认框/提示框/选择器/表单）**：一律使用统一底部弹层（BottomSheet）。
   - 语义化入口：`lib/core/design/app_dialogs.dart`（`showConfirmSheet` / `showAlertSheet` / `showContentSheet`）；统一骨架：`lib/core/design/app_sheet.dart`（`AppSheet.show` / `AppSheetScaffold`）。
   - **禁止** `Get.defaultDialog`、`showDialog` + 手写 `AlertDialog`、手写 `showModalBottomSheet`。
   - 确认/危险操作 `showConfirmSheet(isDangerous: true)`（确认按钮红色，返回 `bool?`）；纯提示 `showAlertSheet`；自定义内容/表单 `showContentSheet` 或 `AppSheet.show`（需要自身 context 关闭时用 `AppSheet.showCustom`）。
   - 内容过长时骨架已自动「限高（默认屏高 80%）+ 内容区内部滚动」，**不要**再自己包 `SizedBox`/`SingleChildScrollView`。
   - 兼容：旧的 `AppDialogs.showDialog(...)` 保留签名，呈现已统一为底部弹层。Loading 遮罩仍为居中 Dialog（`AppDialogs.showLoading`）。
3. **loading**：用 `AppLoading` / `AppLoadingSize`，不直接用 `CircularProgressIndicator`。
4. **AliIcon（COLR 彩色字体图标）**：必须用 `ColoredAliIcon` 染色，直接 `Icon(AliIcon.xxx)` 在夜间模式会黑色看不清。
5. **Snackbar**：用 `AppDialogs.showSuccess` / `showError` 等统一入口。

## 安全与数据规则

1. **系统命令禁止注入**：Shizuku/root 等系统命令不得拼接未校验输入；包名须按 Android 包名规则校验并使用安全参数/引号，非法输入应拒绝并记录安全日志。
2. **备份默认不含密钥**：`BackupOptions.includeSecrets` 默认 `false`，WebDAV 密码、Agent `apiKey`、渠道 env 等敏感字段仅在用户显式开启「包含敏感凭据」时才导出；legacy 镜像也不得含密码。
3. **WebView / 用户脚本最小权限**：JS Bridge 必须校验来源/主框架/能力边界，仅允许合法 http(s) 与本地主页；用户脚本 XHR 不得对任意目标 URL 自动附带 Cookie；不得随意开启 universal file access。
4. **Agent 敏感工具确认门禁**：敏感工具执行前必须由用户通过确认流程签发一次性审批凭据，并校验参数/Session/Turn；禁止仅凭「前台可见」绕过确认。
5. **启动韧性**：启动阶段单步失败不得中断后续步骤与 `registerService`；全局异步/Framework 错误入口统一记录，不得递归或阻塞启动。

## 工具链与测试

- 版本号 `pubspec.yaml`（当前 1.0.38+1），用户未要求不改版本。
- SDK/工具链：Dart `^3.13.0`、Flutter `>=3.47.0`（与 `pubspec.lock` 对齐）；CI 固定 Flutter 3.50.1。
- 依赖约束：主依赖不再使用 `any`；修改依赖时须与 `pubspec.lock`/CI 对齐，不擅自做破坏性升级；`pubspec.lock` 仅在明确决定后重新生成。
- 日志：用 `debugPrint`（main.dart 已重定向到日志查看器），不用 `log()`。
- 静态分析门禁：`bash scripts/ci/dart_analyze_baseline.sh`（对比 `docs/qa-baseline.json`，新增 findings 必须为 0；不得仅以 rc 0/2 放行）。
- 测试门禁：CI 安装 `libsqlite3-dev`/`sqlite3` 后运行 `bash scripts/ci/run_flutter_tests.sh gate`（完整测试文件集减去 `scripts/ci/run_flutter_tests.sh` 中登记的环境性隔离清单）；被隔离的环境性用例仍以非阻塞步骤执行，修复后应移出清单，禁止永久关闭 `flutter test`。
- 本地验证：改完跑 `dart analyze lib/`（结合 baseline 脚本）、`flutter test`、`flutter build apk --release --target-platform android-arm64`；本地环境缺少依赖时须在交付中说明未验证项。
- git push 用 SSH：`git@github.com:sunO2/GStore.git`。

## 后续项（本轮不执行）

- Flutter 3.50 `material_ui` 全仓 import 迁移暂不执行，另行排期；当前保留既有 Material/Cupertino import。
