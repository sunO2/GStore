# 应用更新 / 安装流程重构计划

日期：2026-12-21
状态：执行中（多 agent 并行）

## 背景问题

1. “全部更新”并发提交下载，但安装没有统一串行队列：
   - 系统安装器并发启动多个 Intent，互相覆盖/只弹一个；
   - `InstallManager._drainInstallEvents` / `consumeInstallRequests` 并发 `takeEvents()` 会互相抢走并重复执行其他任务的 `install.requested`。
2. 更新编排绑在 `AutoDisposeNotifier` 上：离开更新页后 `_disposed=true`，`_awaitDownloadTerminal` 不再完成，任务挂起、不 `markUpdated`，订阅泄漏。
3. 重启恢复没接通：`InstallManager._ensureInstallRecovered()` 丢弃 `pendingRequests()` 返回值；`DownloadTaskWatcher` 只认本进程活跃态迁移。
4. 安装状态没有进入更新页状态机：`launched` 后立刻恢复成“更新”按钮；轮询 60s 短于安装 deadline 90s。
5. 每个更新任务调用 `service.watch(id)`，每次内部都新建一条完整 `watchAll()` 订阅（seed 全量 list + 事件 lane + safety timer）。
6. 批量更新无汇总提示；安装结果/更新结果/下载通知重复弹。
7. `markUpdated/removeFacadeUpdated` 只按 appId，忽略 channelId 复合键。
8. 更新页对 `paused/cancelled` 与失败统一提示“更新失败”。

## 目标架构

### 1. `InstallQueue`（新增，唯一安装执行/调度入口）

文件：`lib/core/install/install_queue.dart`（由 `lib/core/core.dart` 导出）

```dart
enum InstallFlowStatus {
  queued, installing, waitingUser,
  installed, alreadyInstalled,
  failed, denied, timeout, cancelled,
}

enum InstallQueueSource { autoDownload, updatePage, manual, recovery }

class InstallQueueItem {
  final String key;                 // moduleTaskId ?? 'file:<filePath>'
  final String? moduleTaskId;
  final String filePath;
  final String appName;
  final String? appId;
  final InstallQueueSource source;
  final InstallFlowStatus status;
  final String? method;
  final String? error;
  final DateTime updatedAt;
  bool get isTerminal;              // installed/alreadyInstalled/failed/denied/timeout/cancelled
  bool get isActive;                // !isTerminal
  InstallQueueItem copyWith({...});
}

class InstallQueue {
  InstallQueue._();
  static final InstallQueue instance = InstallQueue._();

  Stream<InstallQueueItem> get updates;   // broadcast，状态变化即推送
  List<InstallQueueItem> get items;
  InstallQueueItem? itemFor({String? moduleTaskId, String? filePath});

  /// 关键契约：
  /// - 同一个 key 正在排队/执行时，重复 enqueue 复用同一 Future，不重复安装；
  /// - 全局严格串行执行（同一时刻只有一个 job）；
  /// - moduleTaskId 非空 → InstallManager.installTask(moduleTaskId, filePath,
  ///   force: forceRetry)；moduleTaskId 为空 → InstallManager.installApk(filePath,
  ///   force: forceRetry)；
  /// - 返回 launched 且 moduleTaskId 非空时：状态置 waitingUser，并轮询
  ///   InstallFacade.instance.get(coreId) 直到 installed/failed/denied/timeout/unknown
  ///   或超时，期间阻塞队列后续任务（系统安装器串行确认）；
  /// - 绝不抛出未捕获异常：失败记录 error 并返回 InstallOutcome.failed。
  Future<InstallOutcome?> enqueue({
    String? moduleTaskId,
    required String filePath,
    String appName = '',
    String? appId,
    InstallQueueSource source = InstallQueueSource.autoDownload,
    bool forceRetry = false,
  });

  /// 启动恢复：InstallFacade.instance.pendingRequests() 返回的 request 重新入队，
  /// 返回本次入队数量；失败记录日志并返回 0，绝不阻塞启动。
  Future<int> recoverPendingOnStartup();

  @visibleForTesting
  Future<void> waitUntilIdle();
  @visibleForTesting
  Future<void> resetForTest();
  @visibleForTesting
  static Duration pollInterval = const Duration(milliseconds: 300);
  @visibleForTesting
  static Duration terminalWaitTimeout = const Duration(seconds: 120);
}
```

配套改动：
- `InstallManager`：public 安装入口加异步串行锁（防止队列外的手动 `installApk` 与队列 `installTask` 并发）；`_drainInstallEvents` 不再执行其他 session 的请求（只丢弃已消费事件），消除并发 `takeEvents()` 互相执行。
- 保留 `consumeInstallRequests` 兼容既有调用/测试，但 `DownloadTaskWatcher` 不再调用它。
- `DownloadTaskWatcher`：
  - 新增 `Stream<DownloadTask> get taskStream`（broadcast，每次 `_onUpdate` 推送）；
  - 保留 `_seenActive` 冷启动 seed 防护与 probe；
  - `ensureAutoInstall` 改为调用 `InstallQueue.instance.enqueue(...)`，不再直接 `manager.installTask` / `consumeInstallRequests`。
- `InstallModule.onRegister`：绑定服务/事件桥后 `unawaited(InstallQueue.instance.recoverPendingOnStartup())`。

### 2. `UpdateBatchCoordinator`（新增，app 级常驻更新编排）

文件：`lib/core/update/update_batch_coordinator.dart`（由 `core.dart` 导出）

```dart
enum UpdateFlowPhase {
  queued, downloading, paused, cancelled,
  awaitingInstall, installing, waitingUser,
  installed, failed,
}

class UpdateFlowTask {
  final String key;                 // updateSelectionKey(info) = 'channelId:appId'
  final AppUpdateInfo info;
  final DownloadInfo download;
  final UpdateFlowPhase phase;
  final DownloadTask? downloadTask;
  final InstallOutcome? installOutcome;
  final String? errorMessage;
  bool get isActive;                // queued/downloading/awaitingInstall/installing/waitingUser
  bool get isWaitingUser;           // phase == waitingUser
  bool get isFailed;
}

class UpdateBatchRequest {
  final AppUpdateInfo info;
  final DownloadInfo download;
}

class UpdateBatchResult {
  final int success;
  final int failed;
  final int cancelled;
}

class UpdateBatchCoordinator {
  UpdateBatchCoordinator._();
  static final UpdateBatchCoordinator instance = UpdateBatchCoordinator._();

  Stream<Map<String, UpdateFlowTask>> get stateStream;
  Map<String, UpdateFlowTask> get tasks;
  UpdateFlowTask? taskForKey(String key);

  Future<void> updateApp({
    required AppUpdateInfo info,
    required DownloadInfo download,
    bool batch = false,
    bool forceRetry = false,
  });

  Future<UpdateBatchResult> updateAll(List<UpdateBatchRequest> requests);

  @visibleForTesting
  void resetForTest();
}
```

职责：
- 全局只建一条 `DownloadTaskWatcher.taskStream` 订阅（不再每任务 `service.watch(id)`）；
- 下载提交、策略请求构造、降级普通下载全部移入 coordinator；
- 下载完成 → `InstallQueue.instance.enqueue(...)`（`source: updatePage`，同一 key 队列去重）；
- 监听 `InstallQueue.updates` 同步 `awaitingInstall/installing/waitingUser` 状态；
- 安装终态：
  - installed/alreadyInstalled → `CoreBootstrap.refreshInventory()` → `UpdateFacade.instance.markUpdated(info.appId, channelId: info.channelId)`；
  - failed/denied/timeout → 保留更新项，单条更新时提示错误；
  - paused/cancelled → 保留更新项，不提示失败；
- `updateAll` 批量时抑制单条提示，结束后统一汇总提示“成功 X / 失败 Y / 取消 Z”；
- 页面 provider 销毁不影响 coordinator 中正在执行的任务；
- 测试接缝 `resetForTest()` 清理任务和订阅（保留 stream controller 可用）。

### 3. 更新页接入

- `UpdateNotifier` 保持对外的 `updateApp/updateAll/selectApk/checkUpdates` 方法签名：
  - `updateApp(info)`：解析当前选中 APK 后转交 `UpdateBatchCoordinator.instance.updateApp(...)`；
  - `updateAll()`：构造 `List<UpdateBatchRequest>` 转交 coordinator；
  - 订阅 coordinator `stateStream`，同步到 `UpdateState.flowTasks/updatingAppKeys/downloadTasks`；
  - 删除本地 `_awaitDownloadTerminal` / `_pollInstalledThenRemove` / `_installDownloadedApk` / 每任务 watch。
- `UpdateState`：新增 `Map<String, UpdateFlowTask> flowTasks`；`isUpdating` 覆盖所有 active phase；`downloadFor` 优先 flow 的 downloadTask；新增 flow 查询辅助。
- `UpdateTile`：downloading 显示进度；installing 显示“正在安装”；waitingUser 显示“等待系统确认安装”；失败/等待确认时不让按钮重复触发。
- 视觉只用主题令牌，不硬编码颜色/字号。

### 4. 复合键修复

- `UpdateFacade.markUpdated(String appId, {String? channelId})`
- `UpdateManagerService.removeFacadeUpdated(String appId, {String? channelId})`
- 传入 channelId 时按 `appId + channelId` 精确移除；未传保持旧行为兼容既有调用/测试。
- coordinator 调用时必须传 `channelId: info.channelId`。

## 文件所有权（并行 agent）

### Agent 1：Install 子系统
拥有：
- 新增 `lib/core/install/install_queue.dart`
- 修改 `lib/core/service/install_manager.dart`
- 修改 `lib/core/download/download_task_watcher.dart`
- 修改 `lib/core/module/app_modules.dart`（仅 InstallModule 区域）
- 修改 `lib/core/core.dart`（仅新增导出）
- 测试：新增 `test/install_queue_test.dart`；更新 `test/download_task_watcher_test.dart`、`test/download_install_api_test.dart`、`test/install_manager_test.dart`、`test/install_manager_reconcile_test.dart`、`test/install_request_flow_test.dart`（如受影响）

### Agent 2：更新流程 / 页面
拥有：
- 新增 `lib/core/update/update_batch_coordinator.dart`
- 修改 `lib/core/core.dart`（仅新增导出 —— 与 Agent1 分别追加一行，冲突时主 agent 合并）
- 修改 `lib/page/update/logic.dart`、`state.dart`、`view.dart`
- 测试：更新 `test/update_apk_selection_test.dart`、`test/update_manager_view_test.dart`、`test/update_page_test.dart`；新增 `test/update_batch_coordinator_test.dart`

依赖契约：使用 Agent 1 约定的 `InstallQueue` / `DownloadTaskWatcher.taskStream` / `InstallQueueItem` API；Agent 2 不直接编辑 Agent 1 文件。若实现中需要小幅调整契约，先在计划文档追加说明并在交付中注明。

### Agent 3：复合键 + 回归测试辅助
拥有：
- 修改 `lib/core/update/update_facade.dart`
- 修改 `lib/core/update/update_manager.dart`
- 新增 `test/update_composite_key_test.dart`
- 新增 `test/install_update_flow_contract_test.dart`（按契约覆盖：队列串行、重复入队去重、waitingUser 等待 terminal、batch 汇总状态；与 Agent1/2 测试文件不重名）

## 验收

- `dart analyze` 涉及文件无新增 error/warning；
- 定向测试通过：`test/install_queue_test.dart`、`test/install_update_flow_contract_test.dart`、`test/update_apk_selection_test.dart`、`test/update_batch_coordinator_test.dart`、`test/update_composite_key_test.dart`、`test/download_task_watcher_test.dart`、`test/download_install_api_test.dart`、`test/install_*_test.dart`、`test/update_*_test.dart`；
- 主 agent 最终运行完整相关套件 + `scripts/ci/dart_analyze_baseline.sh`（如环境允许）。

## 执行结果（2026-12-21）

- Agent 1（Install 子系统）完成：`InstallQueue` 严格串行/去重/`waitingUser` 终态等待/启动恢复；`InstallManager` 异步安装锁与事件丢弃修复；`DownloadTaskWatcher.taskStream` + 队列接入；`InstallModule` 启动恢复。
- Agent 2（更新流程）完成：`UpdateBatchCoordinator` app 级常驻编排；更新页接入 flow 状态、单全局任务流、批量汇总提示；`UpdateNotifier` 不再承载长任务/每任务 watch。
- Agent 3（复合键与契约测试）完成：`markUpdated/removeFacadeUpdated` 支持 `channelId` 精确移除；新增契约回归测试。
- 验证结果（Flutter 3.50.1）：
  - `PATH=.../flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh`：`PASS: no new analyzer findings`。
  - 定向 install/update/download 套件全部通过。
  - `PATH=.../flutter-3.50.1/bin:$PATH bash scripts/ci/run_flutter_tests.sh gate`：`6673` 通过（环境性隔离用例仍按脚本 quarantine，未纳入 gate）。
- 已知边界/后继项：
  - 无 Shizuku 时系统安装器仍需要用户逐个确认，队列会阻塞后续任务直到终端结果或超时；
  - 无核心会话的纯手选 APK `launched` 无法由核心终态追踪，队列会立即放行后续任务；
  - 手动安装入口未改造为全部经队列，但 `InstallManager` 已加异步锁避免与队列并发冲突；后续可统一迁移。
