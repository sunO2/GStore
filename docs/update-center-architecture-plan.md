# 更新完成即时刷新架构（UpdateCenter）实施计划

日期：2026-12-22
状态：执行中（多 agent 并行）

## 目标

解决“每更新完成一个应用，更新页面不刷新”的架构问题：

- 以 `UpdateCenter` 作为更新 UI 的**唯一状态源**，同时持有可更新列表与每个应用的更新流程状态；
- 页面只订阅一个 `UpdateSnapshot`（snapshot + stream），不再分别镜像 `UpdateManagerService.updateListStream` 与 `UpdateBatchCoordinator.stateStream`；
- 安装成功时**先更新 UI（乐观移除/标记已更新）**，后台再执行 `CoreBootstrap.refreshInventory()` + `UpdateFacade.markUpdated()` 对账；
- 对账失败/未确认时条目恢复显示明确状态，不无声卡住；
- 列表使用 `channelId:appId` 复合键稳定 key，局部更新/移除，保留滚动位置；
- 页面重入直接读取当前快照，不依赖 broadcast 重放。

## 契约（并行 agent 必须遵守）

### 1. `UpdateCenter`（新增，Agent 1）

文件：`lib/core/update/update_center.dart`（由 `lib/core/core.dart` 导出）

```dart
@immutable
class UpdateCenterItem {
  const UpdateCenterItem({
    required this.key,
    required this.info,
    this.flow,
  });

  /// updateSelectionKey(info) = 'channelId:appId'
  final String key;
  final AppUpdateInfo info;
  final UpdateFlowTask? flow;
}

@immutable
class UpdateSnapshot {
  const UpdateSnapshot({
    required this.revision,
    required this.items,
    required this.flows,
  });

  final int revision;

  /// 当前**可见**的更新条目（按 core updateList 顺序），已过滤掉乐观移除中的条目
  final List<UpdateCenterItem> items;

  /// 全部流程状态（包含乐观移除中/已完成的 flow，供进度与状态查询）
  final Map<String, UpdateFlowTask> flows;

  List<AppUpdateInfo> get updateList =>
      [for (final item in items) item.info];

  UpdateCenterItem? itemFor(String key);
  UpdateFlowTask? flowForKey(String key);
}

class UpdateCenter {
  UpdateCenter._();
  static final UpdateCenter instance = UpdateCenter._();

  /// 当前快照（同步可读，供页面首帧 / 重入直接使用）
  UpdateSnapshot get snapshot;

  /// 快照变化广播流
  Stream<UpdateSnapshot> get snapshotStream;

  /// 幂等启动/重绑：读取当前 UpdateManagerService.instance /
  /// UpdateBatchCoordinator.instance 并订阅它们的事件流。
  /// 若 ModuleManager 中注入的 UpdateManagerService 实例发生变化（测试），
  /// 必须自动重绑并同步当前 updateList。
  void ensureStarted();

  /// 立即从当前服务同步一次并通知（可选，页面初始化/测试用）。
  void syncNow();

  @visibleForTesting
  void resetForTest();
}
```

快照合并规则：

- `baseList = UpdateFacade.instance.updateList`（即 `UpdateManagerService.instance.updateList`）；
- 过滤：如果该 key 的 `flow?.phase == UpdateFlowPhase.reconciling`（见 Agent 2 契约），则该条目从 `items` 乐观隐藏；
- 其余条目按 `baseList` 顺序生成 `UpdateCenterItem(key, info, flow)`；
- 每次列表/流程/乐观状态变化 revision 自增并推送新快照；
- 监听：
  - `UpdateFacade.instance.updateListStream`
  - `UpdateBatchCoordinator.instance.stateStream`
  - `ensureStarted()` 时同步两者当前值；
- 页面销毁不影响 `UpdateCenter`（app 级单例）；
- 不直接修改 core / coordinator 状态，只做融合投影。

### 2. Coordinator 乐观状态拆分（Agent 2）

文件：`lib/core/update/update_batch_coordinator.dart`

- `enum UpdateFlowPhase` 新增：
  - `reconciling`：安装已成功，正在后台刷新清单 + `markUpdated` 对账；
  - 语义：**安装终态成功但核心对账尚未完成**；
  - `UpdateFlowTask.isActive` 包含 `reconciling`（队列仍在收尾）；
  - view 状态文案可显示 `同步更新状态...`（但条目会被 UpdateCenter 从可见列表隐藏）。
- `_finalizeInstalled` 拆成两段：
  1. 安装成功（`installed`/`alreadyInstalled`）**立即**调用 `_setTask(phase: reconciling, installOutcome: outcome)`，让 `UpdateCenter` 立刻收到 stateStream 并乐观移除条目；
  2. 后台 `await CoreBootstrap.refreshInventory(); await UpdateFacade.instance.markUpdated(appId, channelId: channelId);`
     - `marked == true`：移除 flow（现有 `_removeTask`）、清理映射、completeFlow success；
     - `marked == false`：设置 flow `installed`（非 active，保留 manager 列表项，使 UpdateCenter 重新显示该条目）+ 单条提示；
     - reconcile 抛异常：设置 flow `failed`（errorMessage `更新状态确认失败，请重试`）+ 单条错误提示；条目重新可见；
- 保持最终 `updateApp`/`updateAll` Future 在对账完成后才完成（现有测试等待行为兼容）；
- 不修改 `UpdateFlowPhase` 其它行为和 `forceRetry: false` 约定；
- `UpdateBatchCoordinator.stateStream` 与 `tasks`/`taskForKey` 兼容保留；
- 新增 `@visibleForTesting` 可选：`Future<void>? debugReconcileFuture(String key)` 或在现有 tests 用 gate 测试（Agent 2 自行设计，不破坏既有 API）。

### 3. 页面接入唯一快照（Agent 3）

文件：`lib/page/update/logic.dart`、`state.dart`、`view.dart`

- `UpdateNotifier`：
  - `build()` 调用 `UpdateCenter.instance.ensureStarted()`，初始 `UpdateState` 直接用 `UpdateCenter.instance.snapshot`；
  - 订阅 `UpdateCenter.instance.snapshotStream`（仅此一个数据源负责 `updateList/flowTasks/updatingAppKeys/downloadTasks`）；
  - `_subscribeManager` 保留检测日志/进度/isChecking/checkList 等检测态订阅，但**不再监听 manager.updateListStream 更新 updateList**（避免双源覆盖）；
  - 保留 `updateApp/updateAll/selectApk/checkUpdates` 签名与现有行为；
- `UpdateState`：
  - 增加 `UpdateSnapshot? snapshot` 或 `int snapshotRevision` 便于测试；
  - `updateList/flowTasks/updatingAppKeys/downloadTasks` 从 snapshot 派生/同步，保持既有 getter 与测试兼容；
  - `isUpdating(info)`/`downloadFor(info)`/`isWaitingUser`/`isInstalling` 行为保持；
- `view.dart`：
  - 列表不要用 `ValueKey(state.updateList.length)` 整表重建；
  - 改为按 `updateSelectionKey(info)` 的稳定每项 key（`ValueKey('update_item_$key')`），使用 `ListView.separated` 或 AnimatedList/局部动画，条目消失只移除对应项并保留滚动位置；
  - 条目使用 `UpdateCenterItem`/`state.flowFor(info)` 渲染；`reconciling` 不进入可见列表；
  - 顶部数量使用当前 visible 列表长度，随乐观移除立即刷新；
  - 保持现有 UI 测试文案/入口（“发现 N 个可更新应用”“全部更新”“选择 APK”等）；
  - 遵守主题令牌，不硬编码颜色/字号；弹层/提示使用 AppDialogs。
- 页面重入：
  - 再次进入更新页时 `build()` 首帧即来自 `UpdateCenter.instance.snapshot`（有列表/进行中任务立即显示，不闪空）。

### 4. 配套

- `BadgeService._subscribeUpdateFacade()` 改为订阅 `UpdateCenter.instance.snapshotStream`，按 `snapshot.updateList.length` 同步 `BadgeKey.appUpdate`（确保乐观移除时红点同步刷新）；保留初始同步。
- `UpdateManagerService` 仍是 core update 缓存的持有者，不删除；`UpdateCenter` 是基于它的 UI 投影。
- `docs/update-install-flow-refactor-plan.md` 可追加本次计划引用。

## 文件所有权

### Agent 1：UpdateCenter / 快照投影 / 红点

拥有：

- 新增 `lib/core/update/update_center.dart`
- 修改 `lib/core/core.dart`（仅追加 export）
- 修改 `lib/core/service/badge_service.dart`
- 新增 `test/update_center_test.dart`
- 如 BadgeService 有测试受影响的测试文件（如 `test/badge_service_test.dart`），可更新

### Agent 2：Coordinator 乐观对账拆分

拥有：

- 修改 `lib/core/update/update_batch_coordinator.dart`
- 修改 `test/update_batch_coordinator_test.dart`
- 修改 `test/install_update_flow_contract_test.dart`
- 新增/更新 coordinator 相关测试

依赖契约：`UpdateFlowPhase.reconciling` 被 Agent1/3 引用；不得修改 Agent1/3 文件。

### Agent 3：更新页单快照接入 / 列表局部刷新

拥有：

- 修改 `lib/page/update/logic.dart`
- 修改 `lib/page/update/state.dart`
- 修改 `lib/page/update/view.dart`
- 修改 `test/update_apk_selection_test.dart`
- 修改 `test/update_manager_view_test.dart`
- 修改 `test/update_page_test.dart`
- 新增 `test/update_page_refresh_test.dart`

依赖契约：使用 `UpdateCenter` / `UpdateSnapshot` / `UpdateCenterItem` / `UpdateFlowPhase.reconciling` API；不得修改 Agent1/2 文件。

## 验收

- `PATH=/home/hezhihu89/develop/flutter/flutter-3.50.1/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh`：无新增 findings；
- 定向测试：
  - `test/update_center_test.dart`
  - `test/update_batch_coordinator_test.dart`
  - `test/install_update_flow_contract_test.dart`
  - `test/update_page_refresh_test.dart`
  - `test/update_apk_selection_test.dart`
  - `test/update_manager_view_test.dart`
  - `test/update_page_test.dart`
  - `test/update_logic_test.dart`
  - `test/update_composite_key_test.dart`
  - `test/install_queue_test.dart`
  - `test/update_cache_restore_test.dart`
- 关键回归点：
  - 安装成功事件到达后、`markUpdated` 尚未完成前，`UpdateCenter.snapshot.updateList` 已隐藏该条目/页面立即刷新；
  - `markUpdated=false` 或抛异常后条目重新出现并带明确状态；
  - 列表 key 为复合键，单个完成不重建整表；
  - 页面重入首帧显示当前 snapshot。

## 执行结果

- Agent 1（UpdateCenter）完成：`UpdateCenter` 单快照投影（列表+流程）、乐观隐藏 `reconciling`、`snapshot/snapshotStream`、状态持有者动态重绑、BadgeService 迁移、7 项单测通过。
- Agent 2（Coordinator）完成：`UpdateFlowPhase.reconciling` + 安装成功立即发布状态 + 后台 `refreshInventory/markUpdated` 对账、失败/未确认恢复条目；coordinator/契约测试 18 项通过。
- Agent 3（更新页）完成：页面仅订阅 `UpdateCenter.snapshotStream`，首帧/重入读取当前快照；列表改稳定复合键 key + `findItemIndexCallback` 局部刷新；新增 5 项页面刷新回归测试通过。
- 集成修正：`UpdateCenter` 通过 `UpdateFacade.stateIdentity` 检测测试 fake 状态持有者重绑，避免直接引用 `UpdateManagerService` 违反 cutover 门禁；`update_callers_use_the_facade` 通过。
- 验证结果（Flutter 3.50.1）：
  - `scripts/ci/dart_analyze_baseline.sh`：`PASS: no new analyzer findings`；
  - `scripts/ci/run_flutter_tests.sh gate`：`6697` 测试通过（环境性隔离用例按脚本 quarantine）；
  - `git diff --check` 通过；
  - Release APK 构建成功（见构建输出）。
