import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/update/apk_matcher.dart';

import 'state.dart';

/// 应用更新检测控制器（Riverpod AutoDisposeNotifier）。
///
/// 检测统一委托 UpdateFacade（核心通道），下载/安装编排委托 app 级常驻的
/// [UpdateBatchCoordinator]：页面只做状态镜像与入口转发，页面销毁不影响
/// coordinator 中已提交的下载/安装任务。
class UpdateNotifier extends AutoDisposeNotifier<UpdateState> {
  /// 是否已订阅 UpdateManager 检测态（避免重复监听）
  bool _subscribed = false;

  /// 是否已订阅 UpdateCenter 快照流（避免重复监听）
  bool _subscribedSnapshot = false;

  /// 是否已释放（async 回调后写 state 前检查）
  bool _disposed = false;

  /// 服务检测态 / UpdateCenter 快照流订阅（仅本页生命周期）
  final List<StreamSubscription<dynamic>> _subs = [];

  UpdateFacade get _manager => UpdateFacade.instance;

  UpdateBatchCoordinator get _coordinator => UpdateBatchCoordinator.instance;

  UpdateCenter get _center => UpdateCenter.instance;

  @override
  UpdateState build() {
    ref.onDispose(_dispose);
    final center = _center;
    // 幂等启动/重绑：读取 UpdateFacade / UpdateBatchCoordinator 当前状态。
    center.ensureStarted();
    _subscribeSnapshot(center);
    // 首帧直接由当前快照构建（重入不闪空，不依赖 broadcast 重放）
    final snapshot = center.snapshot;
    // 首帧初始化（onReady 语义）：订阅检测态 + 缓存恢复后决策
    Future.microtask(() {
      if (_disposed) return;
      _initialize();
    });
    return _stateWithSnapshot(const UpdateState(), snapshot);
  }

  void _dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
  }

  /// 订阅 UpdateCenter 快照流：updateList / flowTasks / updatingAppKeys /
  /// downloadTasks 的唯一数据源。
  void _subscribeSnapshot(UpdateCenter center) {
    if (_subscribedSnapshot) return;
    _subscribedSnapshot = true;
    _subs.add(center.snapshotStream.listen(_applySnapshot));
  }

  void _applySnapshot(UpdateSnapshot snapshot) {
    if (_disposed) return;
    state = _stateWithSnapshot(state, snapshot);
    unawaited(_syncDefaultSelections(_selectionInfos(snapshot)));
  }

  UpdateState _stateWithSnapshot(UpdateState base, UpdateSnapshot snapshot) {
    final flows = Map<String, UpdateFlowTask>.of(snapshot.flows);
    return base.copyWith(
      snapshot: snapshot,
      updateList: List<AppUpdateInfo>.of(snapshot.updateList),
      flowTasks: flows,
      updatingAppKeys: _activeKeys(flows),
      downloadTasks: _downloadsFor(flows),
    );
  }

  Set<String> _activeKeys(Map<String, UpdateFlowTask> tasks) => {
        for (final entry in tasks.entries)
          if (entry.value.isActive) entry.key,
      };

  Map<String, DownloadTask> _downloadsFor(
    Map<String, UpdateFlowTask> tasks,
  ) {
    final result = <String, DownloadTask>{};
    for (final entry in tasks.entries) {
      final task = entry.value.downloadTask;
      if (task != null) result[entry.key] = task;
    }
    return result;
  }

  /// 选择项同步用的应用集合：当前可见条目 + 仍在流程中的条目（reconciling
  /// 被乐观隐藏但并未失效，避免对账失败恢复时丢失用户选择）。
  List<AppUpdateInfo> _selectionInfos(UpdateSnapshot snapshot) {
    final result = <AppUpdateInfo>[];
    final seen = <String>{};
    for (final item in snapshot.items) {
      if (seen.add(item.key)) result.add(item.info);
    }
    for (final entry in snapshot.flows.entries) {
      if (seen.add(entry.key)) result.add(entry.value.info);
    }
    return result;
  }

  Future<void> _initialize() async {
    final manager = _manager;
    _subscribeManager(manager);

    // 缓存优先：等待缓存恢复完成（避免恢复中误判"从未检测"）
    // - 检测进行中（后台触发）→ 直接进入检测中展示（订阅进度/日志，不重新发起）
    // - 已有上次检测记录 → 直接展示缓存结果（不触发耗时检测，手动刷新才检测）
    // - 从未检测过 → 自动检测一次
    await manager.cacheRestored;
    if (_disposed) return;
    final center = _center;
    center.ensureStarted();
    center.syncNow();
    if (_disposed) return;
    final snapshot = center.snapshot;
    if (manager.isChecking) {
      state = _stateWithSnapshot(
        state.copyWith(isLoading: true),
        snapshot,
      );
      return;
    }
    if (manager.lastCheckedAt != null) {
      state = _stateWithSnapshot(
        state.copyWith(
          showLog: false,
          // 无更新缓存：展示检测完成页（含历史日志），而非纯空态
          checkFinished: snapshot.updateList.isEmpty,
        ),
        snapshot,
      );
      unawaited(_syncDefaultSelections(_selectionInfos(snapshot)));
    } else {
      await checkUpdates();
    }
  }

  /// 订阅 UpdateManager 检测态同步（避免重复监听）。
  ///
  /// updateList 唯一由 [UpdateCenter] 快照提供，这里不再监听
  /// `manager.updateListStream` 覆盖 state.updateList（避免双源）。
  void _subscribeManager(UpdateFacade manager) {
    if (_subscribed) return;
    _subscribed = true;
    // 检测日志统一由 UpdateManager 产出（前台/后台同源，含持久化恢复）
    _subs.add(manager.checkLogStream.listen((logs) {
      if (_disposed) return;
      state = state.copyWith(checkLog: List.of(logs));
    }));
    // 进度镜像：isLoading 随 isChecking（后台检测中进入页面自动显示检测页）
    _subs.add(manager.isCheckingStream.listen((checking) {
      if (_disposed) return;
      state = state.copyWith(isLoading: checking);
    }));
    _subs.add(manager.checkListStream.listen((list) {
      if (_disposed) return;
      state = state.copyWith(checkList: List.of(list));
    }));
    _subs.add(manager.checkedCountStream.listen((v) {
      if (_disposed) return;
      state = state.copyWith(checkedCount: v);
    }));
    _subs.add(manager.totalCountStream.listen((v) {
      if (_disposed) return;
      state = state.copyWith(totalCount: v);
    }));
    _subs.add(manager.checkingAppNameStream.listen((v) {
      if (_disposed) return;
      state = state.copyWith(checkingAppName: v);
    }));
    _subs.add(manager.checkingIconUrlStream.listen((v) {
      if (_disposed) return;
      state = state.copyWith(checkingIconUrl: v);
    }));
    _subs.add(manager.currentProgressStream.listen((p) {
      if (_disposed) return;
      if (p != null) state = state.copyWith(checkIndex: p.index);
    }));
    // broadcast stream 的 listen 不回调初始值：缓存可能已在订阅前恢复
    // （如启动时 BadgeService 触发恢复），订阅后必须显式同步当前状态
    state = state.copyWith(
      checkLog: List.of(manager.checkLog),
      checkList: List.of(manager.checkList),
      checkedCount: manager.checkedCount,
      totalCount: manager.totalCount,
      checkingAppName: manager.checkingAppName,
      checkingIconUrl: manager.checkingIconUrl,
      isLoading: manager.isChecking,
    );
    if (manager.currentProgress != null) {
      state = state.copyWith(checkIndex: manager.currentProgress!.index);
    }
    // 重新绑定/同步当前 UpdateCenter 快照（测试替换服务实例场景）
    final center = _center;
    center.ensureStarted();
    center.syncNow();
    final snapshot = center.snapshot;
    state = _stateWithSnapshot(state, snapshot);
    unawaited(_syncDefaultSelections(_selectionInfos(snapshot)));
  }

  /// 检测所有已添加应用是否有更新
  ///
  /// 统一走 UpdateFacade（锁防重 + 状态共享）：
  /// - 页面自动进入：build 后缓存优先/检测中订阅（不重新发起）
  /// - 手动刷新：checkUpdates(force: true) 强制重新检测
  ///
  /// [refreshInventory] 会让核心在检测前重新从 `PackageManager` 读取已安装
  /// 应用并推送新快照。核心只按自己的 `installed_app` 快照判断版本，快照陈旧
  /// 时（详情页/下载页/系统安装器/外部商店完成更新）会一直显示旧版本，因此
  /// 手动刷新必须带上它。
  Future<void> checkUpdates({
    bool force = false,
    bool refreshInventory = false,
  }) async {
    final manager = _manager;
    if (manager.isChecking) return;

    // 幂等订阅（_initialize 已订阅时跳过；直接调用场景兜底）
    _subscribeManager(manager);

    state = state.copyWith(isLoading: true, clearErrorMessage: true);
    _resetCheckProgress();

    try {
      await manager.checkUpdates(
        force: force,
        refreshInventory: refreshInventory,
      );
    } on CoreUpdateException catch (error) {
      // typed core rejection (CORE_E_FACTS_MISSING / CORE_E_INVENTORY_STALE /
      // CORE_E_UPDATE_CUTOVER_ORDER): surface it, never fall back silently.
      if (_disposed) return;
      state = state.copyWith(
        isLoading: false,
        checkFinished: false,
        errorMessage: error.toString(),
      );
      return;
    }

    if (_disposed) return;
    final center = _center;
    center.ensureStarted();
    center.syncNow();
    final snapshot = center.snapshot;
    final hasUpdates = snapshot.updateList.isNotEmpty;
    // 无更新：停留检测页展示完整日志（完成提示由 manager 日志统一输出）
    // 有更新：显示更新列表（默认）；checkFinished 保持 false，避免进入完成态检测页
    state = _stateWithSnapshot(
      state.copyWith(
        checkFinished: !hasUpdates,
        showLog: false,
        isLoading: false,
      ),
      snapshot,
    );
    unawaited(_syncDefaultSelections(_selectionInfos(snapshot)));
  }

  void _resetCheckProgress() {
    state = state.copyWith(
      checkedCount: 0,
      totalCount: 0,
      checkList: const [],
      checkIndex: 0,
      checkLog: const [],
    );
  }

  /// 切换"检测日志页"与"更新列表页"（仅在有更新时有效）
  void toggleLogView() {
    state = state.copyWith(showLog: !state.showLog);
  }

  /// 用户手动选择某应用的下载 APK 候选
  ///
  /// - 更新内存选中（立即生效，卡片勾选跟随）
  /// - 持久化偏好（channelId:appId → 文件名），下次检测/更新优先匹配该文件名
  Future<void> selectApk(AppUpdateInfo info, DownloadInfo download) async {
    final key = updateSelectionKey(info);
    state = state.copyWith(
      selectedApkName: {
        ...state.selectedApkName,
        key: download.name,
      },
    );
    try {
      await _manager.setPreferredApk(
        channelId: info.channelId,
        appId: info.appId,
        fileName: download.name,
      );
    } catch (e) {
      // 持久化失败不影响内存选择（本会话内仍然生效）
      appLog.error('UpdateNotifier: 保存 APK 偏好失败 - $e');
    }
    // 保存完成后重断言：避免并发 _syncDefaultSelections 读到旧偏好覆盖本次选择
    if (!_disposed) {
      state = state.copyWith(
        selectedApkName: {
          ...state.selectedApkName,
          key: download.name,
        },
      );
    }
    // 同步内存镜像：离开/重返更新页时默认勾选仍指向本次选择。
    _manager.adoptPreferredDownload(info.withLatestDownload(download));
  }

  /// 检测结果同步后：修剪失效选择（不在此处计算默认项）。
  ///
  /// 默认项由 core 的 `latestDownload` 承担：Rust 已在 `list()` 中按记忆的
  /// 偏好重新投影，因此这里只需移除不再存在的应用/文件，不复制匹配逻辑。
  Future<void> _syncDefaultSelections(List<AppUpdateInfo> list) async {
    if (_disposed) return;
    final infosByKey = {
      for (final info in list) updateSelectionKey(info): info
    };
    final selected = Map<String, String>.from(state.selectedApkName)
      ..removeWhere((k, _) => !infosByKey.containsKey(k));
    for (final entry in selected.entries.toList()) {
      final current = entry.value;
      if (current.isEmpty) continue;
      final info = infosByKey[entry.key]!;
      final candidates = filterInstallableDownloads(info.downloads);
      if (candidates.isNotEmpty && !candidates.any((d) => d.name == current)) {
        // 候选已变化（版本更新等）：丢弃陈旧文件名，回退 latestDownload
        selected.remove(entry.key);
      }
    }
    if (!_disposed) {
      state = state.copyWith(selectedApkName: selected);
    }
  }

  /// 确定本次更新下载的 APK：用户所选（须在候选列表中） ?? 默认规则结果
  DownloadInfo _resolveDownload(AppUpdateInfo info) {
    final selectedName = state.selectedApkName[updateSelectionKey(info)];
    if (selectedName != null && selectedName.isNotEmpty) {
      final candidates = filterInstallableDownloads(info.downloads);
      for (final candidate in candidates) {
        if (candidate.name == selectedName) return candidate;
      }
    }
    return info.latestDownload;
  }

  /// 更新单个应用（下载 + 自动安装）
  ///
  /// 解析选中 APK 后委托 app 级 [UpdateBatchCoordinator]；支持多应用并发更新。
  Future<void> updateApp(AppUpdateInfo info) async {
    if (state.isUpdating(info)) return;
    final download = _resolveDownload(info);
    await _coordinator.updateApp(
      info: info,
      download: download,
      batch: false,
    );
  }

  /// 更新所有可更新应用
  ///
  /// 全部应用**立即提交**到 coordinator/下载器（并发上限由下载模块调度），
  /// 不等待前一个下载/安装完成；结束后由 coordinator 统一汇总提示。
  Future<void> updateAll() async {
    if (state.isUpdatingAny) return;
    final items = List<AppUpdateInfo>.from(state.updateList);
    if (items.isEmpty) return;
    final requests = [
      for (final info in items)
        UpdateBatchRequest(info: info, download: _resolveDownload(info)),
    ];
    await _coordinator.updateAll(requests);
  }
}

/// 应用更新页 provider（页面级 autoDispose）。
final updateProvider =
    NotifierProvider.autoDispose<UpdateNotifier, UpdateState>(
  UpdateNotifier.new,
);
