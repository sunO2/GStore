import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/download/DownloadStrategyManager.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/strategy/impl/FdroidDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/GitHubDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/HttpDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/LocalDbDownloadStrategy.dart';
import 'package:gstore/core/download/strategy/impl/VivoDownloadStrategy.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/rust/core_bootstrap.dart';
import 'package:gstore/core/service/install_manager.dart';
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/logger/LogManager.dart';
import 'package:gstore/core/update/update_facade.dart';

/// 更新流程阶段（下载 → 安装 → 对账 → 完成/失败）。
enum UpdateFlowPhase {
  queued,
  downloading,
  paused,
  cancelled,
  awaitingInstall,
  installing,
  waitingUser,
  installed,

  /// 安装已成功，后台刷新清单 + `markUpdated` 对账中。
  ///
  /// 语义为「安装终态成功但核心对账尚未完成」；仍属于活动流程。
  reconciling,
  failed,
}

/// 单个应用的更新流程快照（不可变）。
class UpdateFlowTask {
  const UpdateFlowTask({
    required this.key,
    required this.info,
    required this.download,
    required this.phase,
    this.downloadTask,
    this.installOutcome,
    this.errorMessage,
  });

  /// 更新选择键：`channelId:appId`（[updateSelectionKey]）
  final String key;
  final AppUpdateInfo info;

  /// 本次更新选中的下载项
  final DownloadInfo download;
  final UpdateFlowPhase phase;
  final DownloadTask? downloadTask;
  final InstallOutcome? installOutcome;
  final String? errorMessage;

  /// 流程是否处于进行中（含等待系统确认安装与安装后对账）
  bool get isActive => switch (phase) {
        UpdateFlowPhase.queued ||
        UpdateFlowPhase.downloading ||
        UpdateFlowPhase.awaitingInstall ||
        UpdateFlowPhase.installing ||
        UpdateFlowPhase.waitingUser ||
        UpdateFlowPhase.reconciling =>
          true,
        _ => false,
      };

  bool get isWaitingUser => phase == UpdateFlowPhase.waitingUser;

  bool get isFailed => phase == UpdateFlowPhase.failed;

  UpdateFlowTask copyWith({
    UpdateFlowPhase? phase,
    DownloadTask? downloadTask,
    InstallOutcome? installOutcome,
    String? errorMessage,
    bool clearError = false,
    bool clearInstallOutcome = false,
  }) {
    return UpdateFlowTask(
      key: key,
      info: info,
      download: download,
      phase: phase ?? this.phase,
      downloadTask: downloadTask ?? this.downloadTask,
      installOutcome: clearInstallOutcome
          ? null
          : (installOutcome ?? this.installOutcome),
      errorMessage:
          clearError ? null : (errorMessage ?? this.errorMessage),
    );
  }
}

/// 批量更新请求（单个应用的更新信息 + 选中的下载项）。
class UpdateBatchRequest {
  const UpdateBatchRequest({
    required this.info,
    required this.download,
  });

  final AppUpdateInfo info;
  final DownloadInfo download;
}

/// 批量更新结果汇总。
class UpdateBatchResult {
  const UpdateBatchResult({
    required this.success,
    required this.failed,
    required this.cancelled,
  });

  final int success;
  final int failed;
  final int cancelled;
}

enum _FlowOutcome { success, failed, cancelled }

/// 应用级常驻更新编排器。
///
/// 生命周期独立于更新页（页面 AutoDispose 不影响已提交任务）：
/// - 仅订阅一条 [DownloadTaskWatcher.taskStream] 全局流（首次使用时 start
///   watcher 并惰性订阅），不再为每个应用单独 `service.watch(id)`；
/// - 下载终态 → [InstallQueue] 串行安装 → 监听安装状态同步 flow phase；
/// - 安装成功 → 刷新清单 → `UpdateFacade.markUpdated(appId, channelId: ...)`；
/// - 批量更新抑制单条提示，结束后统一汇总。
class UpdateBatchCoordinator {
  UpdateBatchCoordinator._();

  static final UpdateBatchCoordinator instance = UpdateBatchCoordinator._();

  final StreamController<Map<String, UpdateFlowTask>> _stateController =
      StreamController<Map<String, UpdateFlowTask>>.broadcast();

  final Map<String, UpdateFlowTask> _tasks = <String, UpdateFlowTask>{};

  /// 下载任务 id / moduleTaskId / filePath / 安装队列 key → 更新流程 key。
  final Map<int, String> _taskIdToKey = <int, String>{};
  final Map<String, String> _moduleTaskIdToKey = <String, String>{};
  final Map<String, String> _filePathToKey = <String, String>{};
  final Map<String, String> _queueKeyToFlowKey = <String, String>{};

  /// 批量流程 key（抑制单条成功/失败提示，由批量汇总统一提示）。
  final Set<String> _batchKeys = <String>{};

  /// 已触发安装入队的流程 key（避免 completed 重复事件重复进入）。
  final Set<String> _installRequested = <String>{};

  /// 已落定流程 key（避免安装终态重复收尾/重复提示）。
  final Set<String> _finalized = <String>{};

  /// 等待流程终态完成的 completer（供 updateApp / updateAll 等待）。
  final Map<String, Completer<_FlowOutcome?>> _completers =
      <String, Completer<_FlowOutcome?>>{};

  StreamSubscription<DownloadTask>? _watcherSub;
  StreamSubscription<InstallQueueItem>? _queueSub;

  /// 全局更新流程状态广播流（推送当前全部流程快照）。
  Stream<Map<String, UpdateFlowTask>> get stateStream =>
      _stateController.stream;

  /// 当前所有更新流程快照。
  Map<String, UpdateFlowTask> get tasks =>
      Map<String, UpdateFlowTask>.unmodifiable(_tasks);

  UpdateFlowTask? taskForKey(String key) => _tasks[key];

  /// 更新单个应用（下载 + 自动安装 + 标记已更新）。
  Future<void> updateApp({
    required AppUpdateInfo info,
    required DownloadInfo download,
    bool batch = false,
    bool forceRetry = false,
  }) async {
    await _updateAppInternal(
      info: info,
      download: download,
      batch: batch,
    );
  }

  /// 并发提交全部更新请求；抑制单条提示并在结束后统一汇总。
  Future<UpdateBatchResult> updateAll(List<UpdateBatchRequest> requests) async {
    if (requests.isEmpty) {
      return const UpdateBatchResult(success: 0, failed: 0, cancelled: 0);
    }
    for (final request in requests) {
      _batchKeys.add(updateSelectionKey(request.info));
    }
    List<_FlowOutcome?> outcomes;
    try {
      outcomes = await Future.wait<_FlowOutcome?>([
        for (final request in requests)
          _updateAppInternal(
            info: request.info,
            download: request.download,
            batch: true,
          ),
      ]);
    } finally {
      for (final request in requests) {
        final key = updateSelectionKey(request.info);
        final flow = _tasks[key];
        if (flow == null || !flow.isActive) {
          _batchKeys.remove(key);
        }
      }
    }

    var success = 0;
    var failed = 0;
    var cancelled = 0;
    for (final outcome in outcomes) {
      switch (outcome) {
        case _FlowOutcome.success:
          success++;
        case _FlowOutcome.failed:
          failed++;
        case _FlowOutcome.cancelled:
          cancelled++;
        case null:
          break;
      }
    }
    final result = UpdateBatchResult(
      success: success,
      failed: failed,
      cancelled: cancelled,
    );
    _showBatchSummary(result);
    return result;
  }

  Future<_FlowOutcome?> _updateAppInternal({
    required AppUpdateInfo info,
    required DownloadInfo download,
    required bool batch,
  }) async {
    final key = updateSelectionKey(info);
    final existing = _tasks[key];
    if (existing != null && existing.isActive) return null;

    // 新一轮更新/重试：清理旧流程的终态与映射状态。
    _finalized.remove(key);
    _installRequested.remove(key);
    _cleanupMappingsFor(key);
    _completers.remove(key);
    if (batch) {
      _batchKeys.add(key);
    } else {
      _batchKeys.remove(key);
    }

    final completer = Completer<_FlowOutcome?>();
    _completers[key] = completer;
    _setTask(UpdateFlowTask(
      key: key,
      info: info,
      download: download,
      phase: UpdateFlowPhase.queued,
    ));

    final service = ModuleManager.instance.get<IDownloadService>();
    if (service == null) {
      const message = '下载模块未启用';
      appLog.warning('UpdateBatchCoordinator: $message - ${info.appName}');
      final flow = _tasks[key]!;
      _finalized.add(key);
      _setTask(flow.copyWith(
        phase: UpdateFlowPhase.failed,
        errorMessage: message,
      ));
      if (!batch) {
        AppDialogs.showWarning(message);
      }
      _completeFlow(key, _FlowOutcome.failed);
      return completer.future;
    }

    _ensureStarted(service);

    final version = download.version ?? info.latestVersion;
    final fileName = download.name;

    _ensureDownloadStrategies();

    DownloadTask task;
    try {
      task = await _startDownloadTask(
        service,
        info,
        download,
        version,
        fileName,
      );
    } catch (e) {
      appLog.error('UpdateBatchCoordinator: 策略下载失败，降级到普通下载 - $e');
      try {
        task = await service.download(
          info.appId,
          info.appName,
          version,
          download.url,
          fileName,
          downloadSize: download.size,
        );
      } catch (e2, st) {
        appLog.error(
          'UpdateBatchCoordinator: 更新 ${info.appName} 下载启动失败 - $e2\n$st',
        );
        if (_tasks.containsKey(key) && !_finalized.contains(key)) {
          final flow = _tasks[key]!;
          _finalized.add(key);
          _setTask(flow.copyWith(
            phase: UpdateFlowPhase.failed,
            errorMessage: '下载失败，请重试',
          ));
          if (!_batchKeys.contains(key)) {
            AppDialogs.showError(
              '${info.appName} 更新失败，请重试',
              title: '更新失败',
            );
          }
          _completeFlow(key, _FlowOutcome.failed);
        }
        return completer.isCompleted ? completer.future : null;
      }
    }

    final flowAfterDownload = _tasks[key];
    if (flowAfterDownload == null) {
      // resetForTest 或流程被替换。
      return null;
    }
    _registerTaskMappings(key, task);

    if (_isTerminal(task.status)) {
      _applyTerminalDownload(key, task);
      if (task.status == DownloadStatusEnum.completed) {
        return completer.future;
      }
      return completer.isCompleted ? completer.future : null;
    }

    _setTask(flowAfterDownload.copyWith(
      phase: UpdateFlowPhase.downloading,
      downloadTask: task,
      clearError: true,
    ));

    final id = task.id;
    if (id != null) {
      // 竞态兜底：下载极快完成时 watchAll 事件可能早于映射注册，主动查一次。
      try {
        final current = await service.getTask(id);
        final flowNow = _tasks[key];
        if (flowNow == null) return null;
        if (current != null) {
          _registerTaskMappings(key, current);
          if (_isTerminal(current.status)) {
            _applyTerminalDownload(key, current);
            return await completer.future;
          }
          _setTask(flowNow.copyWith(
            phase: UpdateFlowPhase.downloading,
            downloadTask: current,
          ));
        }
      } catch (e) {
        debugPrint('UpdateBatchCoordinator: getTask($id) 兜底查询失败 - $e');
      }
      return await completer.future;
    }

    // id=null 且非终态：无法再从任务流追踪，标记 downloading 后返回，
    // 避免 updateAll/调用方永久挂起。
    return null;
  }

  /// 绑定全局 watcher 并惰性订阅任务流/安装队列流。
  void _ensureStarted(IDownloadService service) {
    final watcher = DownloadTaskWatcher.instance;
    // start watcher 用于触发自动安装/通知；
    // 已绑定同一实现时内部幂等，不会重建订阅。
    if (_watcherSub == null) {
      watcher.start(service);
      _watcherSub = watcher.taskStream.listen(
        _onTaskUpdate,
        onError: (Object e) =>
            debugPrint('UpdateBatchCoordinator: 任务流异常 - $e'),
      );
    }
    _queueSub ??= InstallQueue.instance.updates.listen(
      _onInstallQueueUpdate,
      onError: (Object e) =>
          debugPrint('UpdateBatchCoordinator: 安装队列流异常 - $e'),
    );
  }

  void _setTask(UpdateFlowTask task) {
    _tasks[task.key] = task;
    _notify();
  }

  void _removeTask(String key) {
    _tasks.remove(key);
    _notify();
  }

  void _notify() {
    if (!_stateController.isClosed) {
      _stateController.add(Map<String, UpdateFlowTask>.of(_tasks));
    }
  }

  void _completeFlow(String key, _FlowOutcome outcome) {
    final completer = _completers.remove(key);
    if (completer != null && !completer.isCompleted) {
      completer.complete(outcome);
    }
  }

  /// 注册下载任务 / 安装队列定位映射，供全局流事件反查流程 key。
  void _registerTaskMappings(String key, DownloadTask task) {
    final id = task.id;
    if (id != null) _taskIdToKey[id] = key;
    final taskModuleTaskId = task.moduleTaskId;
    if (taskModuleTaskId != null && taskModuleTaskId.isNotEmpty) {
      _moduleTaskIdToKey[taskModuleTaskId] = key;
    }
    if (task.filePath.isNotEmpty) {
      _filePathToKey[task.filePath] = key;
    }
    final enqueueModuleTaskId = _moduleTaskIdForEnqueue(task);
    _registerQueueMapping(
      key,
      moduleTaskId: enqueueModuleTaskId,
      filePath: task.filePath,
    );
  }

  void _registerQueueMapping(
    String key, {
    String? moduleTaskId,
    required String filePath,
  }) {
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) {
      _moduleTaskIdToKey[moduleTaskId] = key;
      _queueKeyToFlowKey[moduleTaskId] = key;
    }
    if (filePath.isNotEmpty) {
      _filePathToKey[filePath] = key;
      _queueKeyToFlowKey['file:$filePath'] = key;
    }
  }

  String? _moduleTaskIdForEnqueue(DownloadTask task) {
    final moduleTaskId = task.moduleTaskId;
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) return moduleTaskId;
    final id = task.id;
    if (id != null) return id.toString();
    return null;
  }

  String? _resolveTaskKey(DownloadTask task) {
    final id = task.id;
    if (id != null) {
      final byId = _taskIdToKey[id];
      if (byId != null) return byId;
    }
    final moduleTaskId = task.moduleTaskId;
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) {
      final byModule = _moduleTaskIdToKey[moduleTaskId];
      if (byModule != null) return byModule;
    }
    final path = task.filePath;
    if (path.isNotEmpty) {
      final byPath = _filePathToKey[path];
      if (byPath != null) return byPath;
    }
    return null;
  }

  String? _resolveQueueItemKey(InstallQueueItem item) {
    final byKey = _queueKeyToFlowKey[item.key];
    if (byKey != null) return byKey;
    final moduleTaskId = item.moduleTaskId;
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) {
      final byModule = _moduleTaskIdToKey[moduleTaskId];
      if (byModule != null) return byModule;
    }
    final path = item.filePath;
    if (path.isNotEmpty) {
      final byPath = _filePathToKey[path];
      if (byPath != null) return byPath;
    }
    return null;
  }

  void _cleanupMappingsFor(String key) {
    _taskIdToKey.removeWhere((_, value) => value == key);
    _moduleTaskIdToKey.removeWhere((_, value) => value == key);
    _filePathToKey.removeWhere((_, value) => value == key);
    _queueKeyToFlowKey.removeWhere((_, value) => value == key);
  }

  bool _isTerminal(DownloadStatusEnum status) =>
      status == DownloadStatusEnum.completed ||
      status == DownloadStatusEnum.failed ||
      status == DownloadStatusEnum.cancelled ||
      status == DownloadStatusEnum.paused;

  /// 全局下载任务流事件分发。
  void _onTaskUpdate(DownloadTask task) {
    final key = _resolveTaskKey(task);
    if (key == null) return;
    final flow = _tasks[key];
    if (flow == null) return;
    final phase = flow.phase;
    // 已进入安装阶段/终态：下载事件不再回退更新流程状态。
    if (phase == UpdateFlowPhase.awaitingInstall ||
        phase == UpdateFlowPhase.installing ||
        phase == UpdateFlowPhase.waitingUser ||
        phase == UpdateFlowPhase.installed ||
        phase == UpdateFlowPhase.reconciling) {
      return;
    }
    if (_finalized.contains(key)) return;
    _registerTaskMappings(key, task);
    if (_isTerminal(task.status)) {
      _applyTerminalDownload(key, task);
      return;
    }
    switch (task.status) {
      case DownloadStatusEnum.queued:
      case DownloadStatusEnum.connecting:
      case DownloadStatusEnum.downloading:
        _setTask(flow.copyWith(
          phase: UpdateFlowPhase.downloading,
          downloadTask: task,
          clearError: true,
        ));
      case DownloadStatusEnum.paused:
      case DownloadStatusEnum.completed:
      case DownloadStatusEnum.failed:
      case DownloadStatusEnum.cancelled:
        // 终态已在上方处理
        break;
    }
  }

  /// 下载终态统一处理（直接返回 / getTask 兜底 / 全局任务流事件共用）。
  void _applyTerminalDownload(String key, DownloadTask task) {
    final flow = _tasks[key];
    if (flow == null || _finalized.contains(key)) return;
    switch (task.status) {
      case DownloadStatusEnum.completed:
        _handleDownloadCompleted(key, task);
      case DownloadStatusEnum.failed:
        final message = (task.error != null && task.error!.isNotEmpty)
            ? task.error!
            : '下载失败，请重试';
        appLog.error(
          'UpdateBatchCoordinator: 更新 ${flow.info.appName} 下载失败 - $message',
        );
        final isBatch = _batchKeys.contains(key);
        _finalized.add(key);
        _setTask(flow.copyWith(
          phase: UpdateFlowPhase.failed,
          downloadTask: task,
          errorMessage: message,
        ));
        if (!isBatch) {
          AppDialogs.showError(
            '${flow.info.appName} 更新失败，请重试',
            title: '更新失败',
          );
        }
        _completeFlow(key, _FlowOutcome.failed);
      case DownloadStatusEnum.cancelled:
        _setTask(flow.copyWith(
          phase: UpdateFlowPhase.cancelled,
          downloadTask: task,
        ));
        _completeFlow(key, _FlowOutcome.cancelled);
      case DownloadStatusEnum.paused:
        _setTask(flow.copyWith(
          phase: UpdateFlowPhase.paused,
          downloadTask: task,
        ));
        _completeFlow(key, _FlowOutcome.cancelled);
      case DownloadStatusEnum.queued:
      case DownloadStatusEnum.connecting:
      case DownloadStatusEnum.downloading:
        _setTask(flow.copyWith(
          phase: UpdateFlowPhase.downloading,
          downloadTask: task,
        ));
    }
  }

  void _handleDownloadCompleted(String key, DownloadTask task) {
    final flow = _tasks[key];
    if (flow == null) return;
    if (_installRequested.contains(key)) return;
    final phase = flow.phase;
    if (phase == UpdateFlowPhase.awaitingInstall ||
        phase == UpdateFlowPhase.installing ||
        phase == UpdateFlowPhase.waitingUser ||
        phase == UpdateFlowPhase.installed ||
        phase == UpdateFlowPhase.reconciling) {
      return;
    }
    _installRequested.add(key);
    _registerTaskMappings(key, task);
    _setTask(flow.copyWith(
      phase: UpdateFlowPhase.awaitingInstall,
      downloadTask: task.copyWith(installAfterDownload: true),
      clearError: true,
    ));
    unawaited(_installAfterDownload(key, task));
  }

  Future<void> _installAfterDownload(String key, DownloadTask task) async {
    final flow = _tasks[key];
    if (flow == null) return;
    final info = flow.info;

    if (ModuleManager.instance.get<InstallManager>() == null) {
      const message = '安装模块未启用，已下载但不会自动安装';
      appLog.warning('UpdateBatchCoordinator: $message - ${info.appName}');
      if (_finalized.contains(key)) return;
      final isBatch = _batchKeys.contains(key);
      _finalized.add(key);
      final current = _tasks[key];
      if (current != null) {
        _setTask(current.copyWith(
          phase: UpdateFlowPhase.failed,
          errorMessage: message,
        ));
      }
      if (!isBatch) {
        AppDialogs.showWarning(message);
      }
      _completeFlow(key, _FlowOutcome.failed);
      return;
    }

    final moduleTaskId = _moduleTaskIdForEnqueue(task);
    final filePath = task.filePath;
    _registerQueueMapping(
      key,
      moduleTaskId: moduleTaskId,
      filePath: filePath,
    );

    try {
      final outcome = await InstallQueue.instance.enqueue(
        moduleTaskId: moduleTaskId,
        filePath: filePath,
        appName: info.appName,
        appId: info.appId,
        source: InstallQueueSource.updatePage,
        // 自动更新绝不能传 force=true：核心行若已是 installed，force 会绕过
        // 核心安装会话走 direct 覆盖安装，既无法回传终态，又会让队列误以为
        // 已结束并立即拉起下一个安装器（系统确认界面互相覆盖/卡住）。
        forceRetry: false,
      );
      if (!_tasks.containsKey(key) || _finalized.contains(key)) return;
      final queueItem = InstallQueue.instance.itemFor(
        moduleTaskId: moduleTaskId,
        filePath: filePath,
      );
      switch (outcome) {
        case InstallOutcome.installed:
        case InstallOutcome.alreadyInstalled:
          await _finalizeInstalled(key, info, outcome!);
        case InstallOutcome.launched:
          // 系统安装器已发起：等待核心终态（由安装队列更新/终态事件推进）。
          final current = _tasks[key];
          if (current != null) {
            _setTask(current.copyWith(
              phase: UpdateFlowPhase.waitingUser,
              installOutcome: InstallOutcome.launched,
            ));
          }
        case InstallOutcome.failed:
          if (queueItem?.status == InstallFlowStatus.denied &&
              _isUserCancelledError(queueItem?.error)) {
            _finalizeCancelled(key);
          } else {
            _finalizeFailed(
              key,
              info,
              queueItem?.error ?? '安装失败，请重试',
              outcome: InstallOutcome.failed,
            );
          }
        case null:
          _finalizeFailed(
            key,
            info,
            '安装未完成，请重试',
            outcome: InstallOutcome.failed,
          );
      }
    } catch (e, st) {
      appLog.error(
        'UpdateBatchCoordinator: 安装 ${info.appName} 失败 - $e\n$st',
      );
      if (_tasks.containsKey(key) && !_finalized.contains(key)) {
        _finalizeFailed(
          key,
          info,
          '安装失败，请重试',
          outcome: InstallOutcome.failed,
        );
      }
    }
  }

  /// 监听安装队列状态，把 queued/installing/waitingUser/终态同步到 flow。
  void _onInstallQueueUpdate(InstallQueueItem item) {
    final key = _resolveQueueItemKey(item);
    if (key == null) return;
    final flow = _tasks[key];
    if (flow == null) return;
    switch (item.status) {
      case InstallFlowStatus.queued:
        // 安装队列尚无独立 queued phase，映射为等待安装。
        if (!_finalized.contains(key) &&
            flow.phase != UpdateFlowPhase.awaitingInstall &&
            flow.phase != UpdateFlowPhase.installing &&
            flow.phase != UpdateFlowPhase.waitingUser) {
          _setTask(flow.copyWith(phase: UpdateFlowPhase.awaitingInstall));
        }
      case InstallFlowStatus.installing:
        if (!_finalized.contains(key)) {
          _setTask(flow.copyWith(phase: UpdateFlowPhase.installing));
        }
      case InstallFlowStatus.waitingUser:
        if (!_finalized.contains(key)) {
          _setTask(flow.copyWith(
            phase: UpdateFlowPhase.waitingUser,
            installOutcome: InstallOutcome.launched,
          ));
        }
      case InstallFlowStatus.installed:
        unawaited(_finalizeInstalled(key, flow.info, InstallOutcome.installed));
      case InstallFlowStatus.alreadyInstalled:
        unawaited(_finalizeInstalled(
          key,
          flow.info,
          InstallOutcome.alreadyInstalled,
        ));
      case InstallFlowStatus.failed:
      case InstallFlowStatus.timeout:
        final message = (item.error != null && item.error!.isNotEmpty)
            ? item.error!
            : '安装失败，请重试';
        _finalizeFailed(
          key,
          flow.info,
          message,
          outcome: InstallOutcome.failed,
        );
      case InstallFlowStatus.denied:
        if (_isUserCancelledError(item.error)) {
          _finalizeCancelled(key);
        } else {
          final message = (item.error != null && item.error!.isNotEmpty)
              ? item.error!
              : '安装被拒绝';
          _finalizeFailed(
            key,
            flow.info,
            message,
            outcome: InstallOutcome.failed,
          );
        }
      case InstallFlowStatus.cancelled:
        _finalizeCancelled(key);
    }
  }

  Future<void> _finalizeInstalled(
    String key,
    AppUpdateInfo info,
    InstallOutcome outcome,
  ) async {
    if (_finalized.contains(key)) return;
    _finalized.add(key);
    final isBatch = _batchKeys.contains(key);

    // 第一段（乐观对账）：安装已成功，立即向 UI 推送 reconciling 状态，
    // 使 UpdateCenter 能瞬间乐观隐藏该条目；同时防止重复事件重入。
    final flow = _tasks[key];
    if (flow == null) return;
    _setTask(flow.copyWith(
      phase: UpdateFlowPhase.reconciling,
      installOutcome: outcome,
      clearError: true,
    ));

    // 第二段（后台对账）：刷新核心清单后再 markUpdated，确保核心能看到新版本。
    try {
      await CoreBootstrap.refreshInventory();
      final marked = await UpdateFacade.instance.markUpdated(
        info.appId,
        channelId: info.channelId,
      );
      if (marked) {
        final version = _tasks[key]?.download.version ?? info.latestVersion;
        _removeTask(key);
        _cleanupMappingsFor(key);
        _completeFlow(key, _FlowOutcome.success);
        if (!isBatch) {
          AppDialogs.showSuccess(
            '${info.appName} 已更新到 $version',
            title: '更新完成',
          );
        }
      } else {
        final current = _tasks[key];
        if (current != null) {
          _setTask(current.copyWith(
            phase: UpdateFlowPhase.installed,
            installOutcome: outcome,
            clearError: true,
          ));
        }
        _completeFlow(key, _FlowOutcome.success);
        if (!isBatch) {
          AppDialogs.showInfo(
            '${info.appName} 已下载，等待安装完成',
            title: '安装中',
          );
        }
      }
    } catch (e, st) {
      appLog.error(
        'UpdateBatchCoordinator: 标记更新 ${info.appName} 失败 - $e\n$st',
      );
      final current = _tasks[key];
      if (current != null) {
        _setTask(current.copyWith(
          phase: UpdateFlowPhase.failed,
          errorMessage: '更新状态确认失败，请重试',
        ));
      }
      if (!isBatch) {
        AppDialogs.showError(
          '${info.appName} 更新失败，请重试',
          title: '更新失败',
        );
      }
      _completeFlow(key, _FlowOutcome.failed);
    }
  }

  void _finalizeCancelled(String key) {
    if (_finalized.contains(key)) return;
    _finalized.add(key);
    final flow = _tasks[key];
    if (flow != null) {
      _setTask(flow.copyWith(
        phase: UpdateFlowPhase.cancelled,
        clearError: true,
      ));
    }
    _completeFlow(key, _FlowOutcome.cancelled);
  }

  static bool _isUserCancelledError(String? error) {
    final lower = (error ?? '').toLowerCase();
    return lower.contains('user_rejected') ||
        lower.contains('install_failed_aborted') ||
        lower.contains('install_failed_blocked') ||
        lower.contains('rejected permissions');
  }

  static String _friendlyInstallError(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('signature_mismatch') ||
        lower.contains('install_failed_update_incompatible') ||
        lower.contains('signatures do not match') ||
        (lower.contains('signature') && lower.contains('mismatch'))) {
      return '签名不一致，无法覆盖安装，请先卸载旧版本后重试';
    }
    if (lower.contains('unknown_sources')) {
      return '未授予「安装未知应用」权限，请在系统设置中允许后重试';
    }
    if (lower.contains('timeout')) {
      return '等待安装确认超时，请重试';
    }
    if (_isUserCancelledError(message)) {
      return '已取消安装';
    }
    final trimmed = message.trim();
    return trimmed.isEmpty ? '安装失败，请重试' : trimmed;
  }

  void _finalizeFailed(
    String key,
    AppUpdateInfo info,
    String message, {
    InstallOutcome? outcome,
  }) {
    if (_finalized.contains(key)) return;
    _finalized.add(key);
    final isBatch = _batchKeys.contains(key);
    final friendly = _friendlyInstallError(message);
    appLog.error('UpdateBatchCoordinator: 安装 ${info.appName} 失败 - $message');
    final flow = _tasks[key];
    if (flow != null) {
      _setTask(flow.copyWith(
        phase: UpdateFlowPhase.failed,
        installOutcome: outcome ?? InstallOutcome.failed,
        errorMessage: friendly,
      ));
    }
    if (!isBatch) {
      final signatureMismatch = friendly.contains('签名不一致');
      AppDialogs.showError(
        '${info.appName} $friendly',
        title: signatureMismatch ? '签名不一致' : '安装失败',
      );
    }
    _completeFlow(key, _FlowOutcome.failed);
  }

  void _showBatchSummary(UpdateBatchResult result) {
    final parts = <String>[];
    if (result.success > 0) parts.add('成功 ${result.success} 个');
    if (result.failed > 0) parts.add('失败 ${result.failed} 个');
    if (result.cancelled > 0) parts.add('取消 ${result.cancelled} 个');
    if (parts.isEmpty) return;
    final message = parts.join('，');
    if (result.failed > 0) {
      AppDialogs.showError(message, title: '批量更新');
    } else if (result.cancelled > 0) {
      AppDialogs.showInfo(message, title: '批量更新');
    } else {
      AppDialogs.showSuccess(message, title: '批量更新');
    }
  }

  /// 启动一次下载：优先策略模式（含代理处理），无详情/策略不可用时回退普通下载。
  Future<DownloadTask> _startDownloadTask(
    IDownloadService service,
    AppUpdateInfo info,
    DownloadInfo download,
    String version,
    String fileName,
  ) async {
    final detail = info.detail;
    if (detail != null) {
      final request = await DownloadStrategyManager.instance.createRequest(
        download,
        detail,
      );
      if (request != null) {
        return service.downloadWithContext(
          request,
          info.appId,
          info.appName,
          version,
          fileName,
        );
      }
    }
    return service.download(
      info.appId,
      info.appName,
      version,
      download.url,
      fileName,
      downloadSize: download.size,
    );
  }

  /// 确保下载策略已注册。
  void _ensureDownloadStrategies() {
    final manager = DownloadStrategyManager.instance;
    if (manager.strategyCount == 0) {
      manager.registerAll([
        LocalDbDownloadStrategy(),
        VivoDownloadStrategy(),
        GitHubDownloadStrategy(),
        HttpDownloadStrategy(),
        FdroidDownloadStrategy(),
      ]);
      appLog.info('UpdateBatchCoordinator: 已注册 ${manager.strategyCount} 个下载策略');
    }
  }

  /// 测试专用：清理任务与订阅，保留状态广播流可用。
  @visibleForTesting
  void resetForTest() {
    unawaited(_watcherSub?.cancel());
    _watcherSub = null;
    unawaited(_queueSub?.cancel());
    _queueSub = null;
    final pending = List<Completer<_FlowOutcome?>>.of(_completers.values);
    _completers.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.complete(null);
    }
    _tasks.clear();
    _taskIdToKey.clear();
    _moduleTaskIdToKey.clear();
    _filePathToKey.clear();
    _queueKeyToFlowKey.clear();
    _batchKeys.clear();
    _installRequested.clear();
    _finalized.clear();
    _notify();
  }
}
