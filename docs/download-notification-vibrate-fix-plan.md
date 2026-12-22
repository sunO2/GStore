# 下载进度通知震动修复 & 下载目录配置研究计划

日期：2026-12-22
状态：执行中（多 agent 并行）

## 问题 1：下载进度每更新一次就震动

### 根因

1. `DownloadNotificationService` 创建的 `download_progress` 渠道只指定了
   `importance: Importance.low`，而 `flutter_local_notifications` 的
   `AndroidNotificationChannel` 默认 `playSound = true`、`enableVibration = true`；
   进度通知 `AndroidNotificationDetails` 同样默认 `playSound/enableVibration = true`、
   `silent = false`，只靠 `onlyAlertOnce: true` 在新版 Android / 部分 ROM 上无法保证
   静默。
2. 现有用户的旧渠道配置不可变（Android 8+），需要新渠道 id（推荐
   `download_progress_v2`）确保静默配置对存量用户生效。
3. `onDownloadStart` 未写入 `_lastNotify[id]`，启动后第一条 progress 会立刻再刷一次；
   progress 未做内容去重。
4. 原生 `NotificationBridge` 创建 `foreground_service` / `download_progress` 渠道时未
   显式 `setSound(null, null)` / `enableVibration(false)`；`buildNotification` 只设置了
   `setOnlyAlertOnce(true)`，且 `NotificationBridge.init` 先创建渠道会让
   `flutter_foreground_task` 的静默选项无法覆盖已有渠道。
5. 失败通知复用低重要性 `download_progress` 渠道，`Importance.high` 在 Android 8+
   不生效；应拆独立结果渠道。

### 修复方案

- Dart 侧（Agent 1）：
  - 进度渠道改为新 id `download_progress_v2`，创建参数：
    `importance: Importance.low`, `playSound: false`, `enableVibration: false`,
    `showBadge: false`；
  - 进度详情：`playSound: false`, `enableVibration: false`, `silent: true`,
    `onlyAlertOnce: true`, `showProgress: true`；
  - `onDownloadStart` 写入 `_lastNotify[id]`，并缓存上次进度文本/百分比，内容不变
    不重复 `show`；
  - 失败通知使用独立结果渠道 `download_result`（正常提醒一次），不再复用进度渠道；
  - foreground task options 显式 `enableVibration: false`, `playSound: false`,
    `onlyAlertOnce: true`；
  - 更新/新增 `test/download_notification_service_test.dart` 等单测。
- Android 原生侧（Agent 2）：
  - `NotificationBridge` 的 `DOWNLOAD_CHANNEL_ID` 与 Dart 对齐为
    `download_progress_v2`；
  - `createChannel` 对进度/前台服务渠道显式 `setSound(null, null)`、
    `enableVibration(false)`、`setShowBadge(false)`；若旧渠道存在不修改旧渠道，由新
    id 生效；
  - `buildNotification` 对进度/前台服务通知加 `.setSilent(true)`（兼容 API）与
    `onlyAlertOnce`，不设置振动/声音；
  - 确保 `flutter_foreground_task` 与 `NotificationBridge` 渠道配置一致。

### 文件所有权（修复）

**Agent 1（Dart 通知服务）**
- 修改 `lib/core/service/download_notification_service.dart`
- 更新/新增 `test/download_notification_service_test.dart`（如需，可更新受影响
  notification 测试，不修改 native 文件）

**Agent 2（Android 原生通知渠道）**
- 修改 `android/app/src/main/kotlin/com/suno2/gstore/NotificationBridge.kt`
- 如确有必要修改
  `android/app/src/main/kotlin/com/suno2/gstore/DownloadForegroundService.kt`
- 不修改 Dart 文件

## 问题 2：下载管理设置新增「下载目录」配置（研究）

**Agent 3（研究，仅产出报告，不改业务代码）**

研究范围：

- `lib/page/download/download_settings_sheet.dart` 现有设置项与交互；
- 下载路径解析链路：
  `lib/core/download/download_paths.dart`、
  `lib/core/download/core_download_builder.dart`、
  `lib/core/download/rust/rust_download_service.dart`、
  `lib/core/download/strategy/*`、`lib/core/download/manual_download_paths` /
  `manual_download_preferences.dart`、`ManualDownloadCopyService`；
- 配置体系：`lib/core/config/config_registry.dart`、`config_service.dart`、
  默认值/迁移/备份；
- Android 存储约束：
  - `getApplicationSupportDirectory()` 路径与 FileProvider `<files-path>` 关系；
  - APK 安装要求（安装器只能读 FileProvider 根目录内文件，自定义目录在外会导致
    system installer 失败）；
  - Android 10+ scoped storage / SAF tree URI / MANAGE_EXTERNAL_STORAGE；
  - 可写目录选项（应用私有 files、外部 app-specific、自定义 SAF 目录、系统 Downloads
    目录等）及复制/清理/断点续传/已存在任务兼容性；
- 现有下载任务路径（download_task.dest_path）是否已落盘、切换目录后旧任务如何处理；
- 建议配置项设计、UI 入口、默认值、迁移方案、风险与分阶段实现步骤。

产出：新增 `docs/download-directory-setting-research.md`，不修改任何代码/测试。

## 验收

- Agent 1/2 完成后主 agent 集成并运行：
  - `flutter test test/download_notification_service_test.dart test/download_install_api_test.dart test/download_task_watcher_test.dart`
  - `PATH=.../flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh`
  - `PATH=.../flutter-3.50.1/bin:$PATH flutter build apk --release --target-platform android-arm64`
- Agent 3 产出研究报告供后续单独排期实现。

## 执行结果

- Agent 1（Dart 通知服务）完成：进度渠道切到 `download_progress_v2` 并显式静音/去振动，进度内容去重 + start 防重复发布，失败通知拆独立 `download_result` 渠道，前台服务 options 显式静音；通知相关 50 项测试通过。
- Agent 2（Android 原生通知）完成：`NotificationBridge` 渠道 id 对齐 `download_progress_v2`，静默渠道 `setSound(null,null)`/`enableVibration(false)`，结果渠道 `download_result`，`buildNotification` 静默兼容；`:app:compileReleaseKotlin` 通过。
- Agent 3（下载目录研究）完成：输出 `docs/download-directory-setting-research.md`（默认仍应用私有目录；Phase 1 支持私有 files 子目录；SAF 外置目录后续作为完成后复制副本能力，避免破坏 APK 安装/续传链路）。
- 主 agent 集成：
  - `scripts/qa/device-smoke.sh` 中旧 `download_progress` 断言同步更新为 `download_progress_v2`；
  - 定向测试通过（`test/download_notification_service_test.dart`、`test/download_install_api_test.dart`、`test/download_task_watcher_test.dart`，50 项）；
  - `scripts/ci/dart_analyze_baseline.sh`：无新增 findings；
  - Release APK 构建验证通过。
