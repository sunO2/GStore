import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_batch_coordinator.dart';
import 'package:gstore/core/update/update_facade.dart';

/// 更新页单条投影：可更新信息 + 当前对应的更新流程。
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

/// 更新 UI 的唯一状态快照。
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

  UpdateCenterItem? itemFor(String key) {
    for (final item in items) {
      if (item.key == key) return item;
    }
    return null;
  }

  UpdateFlowTask? flowForKey(String key) => flows[key];
}

/// app 级更新状态投影单例。
///
/// 只融合 [UpdateFacade] 的更新列表与 [UpdateBatchCoordinator] 的流程状态，
/// 不直接修改任何 core / coordinator 状态；页面销毁不影响本单例。
class UpdateCenter {
  UpdateCenter._();

  static final UpdateCenter instance = UpdateCenter._();

  final StreamController<UpdateSnapshot> _snapshotController =
      StreamController<UpdateSnapshot>.broadcast();

  UpdateSnapshot _snapshot = const UpdateSnapshot(
    revision: 0,
    items: <UpdateCenterItem>[],
    flows: <String, UpdateFlowTask>{},
  );

  StreamSubscription<List<AppUpdateInfo>>? _updateListSub;
  StreamSubscription<Map<String, UpdateFlowTask>>? _coordinatorSub;

  UpdateFacade? _boundFacade;
  Object? _boundStateIdentity;
  UpdateBatchCoordinator? _boundCoordinator;

  int _listSubVersion = 0;
  int _coordinatorSubVersion = 0;

  bool _started = false;

  /// 当前快照（同步可读，供页面首帧 / 重入直接使用）。
  ///
  /// 即使尚未调用 [ensureStarted]，也会同步读取当前 [UpdateFacade.updateList]
  /// 与 [UpdateBatchCoordinator.tasks]；但不会在 getter 中重复建立订阅。
  UpdateSnapshot get snapshot {
    if (_started) {
      _bindUpdateList();
      _bindCoordinator();
      _syncFromCurrent(emit: true);
    } else {
      _syncFromCurrent(emit: false);
    }
    return _snapshot;
  }

  /// 快照变化广播流。
  Stream<UpdateSnapshot> get snapshotStream => _snapshotController.stream;

  /// 幂等启动/重绑：读取当前 UpdateFacade 共享状态持有者与
  /// UpdateBatchCoordinator，并订阅它们的事件流。
  ///
  /// 若 ModuleManager 中注入的 UpdateFacade 状态持有者（测试 fake）实例发生
  /// 变化，会自动重绑并同步当前 updateList。
  void ensureStarted() {
    _started = true;
    _bindUpdateList();
    _bindCoordinator();
    _syncFromCurrent(emit: true);
  }

  /// 立即从当前服务同步一次并通知（可选，页面初始化/测试用）。
  void syncNow() {
    if (_started) {
      _bindUpdateList();
      _bindCoordinator();
    }
    _syncFromCurrent(emit: true);
  }

  void _bindUpdateList() {
    final facade = UpdateFacade.instance;
    final stateIdentity = facade.stateIdentity;
    if (identical(facade, _boundFacade) &&
        identical(stateIdentity, _boundStateIdentity) &&
        _updateListSub != null) {
      return;
    }
    unawaited(_updateListSub?.cancel());
    _updateListSub = null;
    _boundFacade = facade;
    _boundStateIdentity = stateIdentity;
    final version = ++_listSubVersion;
    _updateListSub = facade.updateListStream.listen(
      (_) {
        if (version != _listSubVersion) return;
        _syncFromCurrent(emit: true);
      },
      onError: (Object e) =>
          debugPrint('UpdateCenter: updateListStream 异常 - $e'),
    );
  }

  void _bindCoordinator() {
    final coordinator = UpdateBatchCoordinator.instance;
    if (identical(coordinator, _boundCoordinator) &&
        _coordinatorSub != null) {
      return;
    }
    unawaited(_coordinatorSub?.cancel());
    _coordinatorSub = null;
    _boundCoordinator = coordinator;
    final version = ++_coordinatorSubVersion;
    _coordinatorSub = coordinator.stateStream.listen(
      (_) {
        if (version != _coordinatorSubVersion) return;
        _syncFromCurrent(emit: true);
      },
      onError: (Object e) =>
          debugPrint('UpdateCenter: coordinator stateStream 异常 - $e'),
    );
  }

  void _syncFromCurrent({required bool emit}) {
    final baseList = List<AppUpdateInfo>.of(UpdateFacade.instance.updateList);
    final flows = Map<String, UpdateFlowTask>.of(
      UpdateBatchCoordinator.instance.tasks,
    );

    final items = <UpdateCenterItem>[];
    for (final info in baseList) {
      final key = updateSelectionKey(info);
      final flow = flows[key];
      // 安装成功但核心对账尚未完成：乐观隐藏条目，等待对账确认。
      if (flow?.phase == UpdateFlowPhase.reconciling) continue;
      items.add(UpdateCenterItem(key: key, info: info, flow: flow));
    }

    final immutableItems = List<UpdateCenterItem>.unmodifiable(items);
    final immutableFlows =
        Map<String, UpdateFlowTask>.unmodifiable(flows);

    if (_sameContent(
      _snapshot.items,
      _snapshot.flows,
      immutableItems,
      immutableFlows,
    )) {
      return;
    }

    _snapshot = UpdateSnapshot(
      revision: _snapshot.revision + 1,
      items: immutableItems,
      flows: immutableFlows,
    );
    if (emit && !_snapshotController.isClosed) {
      _snapshotController.add(_snapshot);
    }
  }

  static bool _sameContent(
    List<UpdateCenterItem> oldItems,
    Map<String, UpdateFlowTask> oldFlows,
    List<UpdateCenterItem> newItems,
    Map<String, UpdateFlowTask> newFlows,
  ) {
    if (oldItems.length != newItems.length) return false;
    for (var i = 0; i < oldItems.length; i++) {
      final a = oldItems[i];
      final b = newItems[i];
      if (a.key != b.key ||
          !_sameInfo(a.info, b.info) ||
          !_sameFlow(a.flow, b.flow)) {
        return false;
      }
    }
    if (oldFlows.length != newFlows.length) return false;
    for (final entry in oldFlows.entries) {
      final other = newFlows[entry.key];
      if (other == null || !_sameFlow(entry.value, other)) return false;
    }
    return true;
  }

  static bool _sameFlow(UpdateFlowTask? a, UpdateFlowTask? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.key == b.key &&
        a.phase == b.phase &&
        a.installOutcome == b.installOutcome &&
        a.errorMessage == b.errorMessage &&
        _sameInfo(a.info, b.info) &&
        _sameDownload(a.download, b.download) &&
        identical(a.downloadTask, b.downloadTask);
  }

  static bool _sameInfo(AppUpdateInfo a, AppUpdateInfo b) {
    if (identical(a, b)) return true;
    if (a.channelId != b.channelId ||
        a.appId != b.appId ||
        a.appName != b.appName ||
        a.iconUrl != b.iconUrl ||
        a.packageName != b.packageName ||
        a.installedVersion != b.installedVersion ||
        a.latestVersion != b.latestVersion ||
        a.selectionSource != b.selectionSource ||
        a.checkedAt != b.checkedAt ||
        !identical(a.detail, b.detail)) {
      return false;
    }
    if (!_sameDownload(a.latestDownload, b.latestDownload)) return false;
    if (a.downloadCandidates.length != b.downloadCandidates.length) {
      return false;
    }
    for (var i = 0; i < a.downloadCandidates.length; i++) {
      if (!_sameDownload(
        a.downloadCandidates[i],
        b.downloadCandidates[i],
      )) {
        return false;
      }
    }
    return true;
  }

  static bool _sameDownload(DownloadInfo a, DownloadInfo b) {
    if (identical(a, b)) return true;
    return a.url == b.url &&
        a.name == b.name &&
        a.size == b.size &&
        a.downloadCount == b.downloadCount &&
        a.version == b.version &&
        a.versionCode == b.versionCode &&
        a.publishedAt == b.publishedAt &&
        a.platform == b.platform &&
        a.hash == b.hash &&
        a.hashType == b.hashType &&
        a.expectedSha256 == b.expectedSha256 &&
        a.expectedSignerSha256 == b.expectedSignerSha256 &&
        a.downloadable == b.downloadable &&
        a.note == b.note;
  }

  /// 测试专用：清理订阅/快照状态并重置 revision，保留广播流可继续使用。
  @visibleForTesting
  void resetForTest() {
    _listSubVersion++;
    _coordinatorSubVersion++;
    unawaited(_updateListSub?.cancel());
    _updateListSub = null;
    unawaited(_coordinatorSub?.cancel());
    _coordinatorSub = null;
    _boundFacade = null;
    _boundStateIdentity = null;
    _boundCoordinator = null;
    _started = false;
    _snapshot = const UpdateSnapshot(
      revision: 0,
      items: <UpdateCenterItem>[],
      flows: <String, UpdateFlowTask>{},
    );
  }
}
