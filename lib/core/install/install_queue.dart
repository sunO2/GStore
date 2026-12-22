import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/install_manager.dart';

/// 安装队列中的流程状态（供更新页 / 下载 watcher 共享）。
enum InstallFlowStatus {
  queued,
  installing,
  waitingUser,
  installed,
  alreadyInstalled,
  failed,
  denied,
  timeout,
  cancelled,
}

/// 入队来源，便于日志/调用方区分自动安装、更新页、手动安装与启动恢复。
enum InstallQueueSource { autoDownload, updatePage, manual, recovery }

/// 队列中一条安装任务的不可变快照。
@immutable
class InstallQueueItem {
  const InstallQueueItem({
    required this.key,
    this.moduleTaskId,
    required this.filePath,
    this.appName = '',
    this.appId,
    this.source = InstallQueueSource.autoDownload,
    this.status = InstallFlowStatus.queued,
    this.method,
    this.error,
    required this.updatedAt,
  });

  /// 去重键：`moduleTaskId ?? 'file:<filePath>'`。
  final String key;
  final String? moduleTaskId;
  final String filePath;
  final String appName;
  final String? appId;
  final InstallQueueSource source;
  final InstallFlowStatus status;
  final String? method;
  final String? error;
  final DateTime updatedAt;

  bool get isTerminal => switch (status) {
        InstallFlowStatus.installed ||
        InstallFlowStatus.alreadyInstalled ||
        InstallFlowStatus.failed ||
        InstallFlowStatus.denied ||
        InstallFlowStatus.timeout ||
        InstallFlowStatus.cancelled =>
          true,
        _ => false,
      };

  bool get isActive => !isTerminal;

  InstallQueueItem copyWith({
    InstallFlowStatus? status,
    String? method,
    String? error,
    DateTime? updatedAt,
  }) {
    return InstallQueueItem(
      key: key,
      moduleTaskId: moduleTaskId,
      filePath: filePath,
      appName: appName,
      appId: appId,
      source: source,
      status: status ?? this.status,
      method: method ?? this.method,
      error: error ?? this.error,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// 一次入队的内部任务。
class _InstallJob {
  _InstallJob({
    required this.key,
    required this.moduleTaskId,
    required this.filePath,
    required this.appName,
    required this.appId,
    required this.source,
    required this.forceRetry,
    required this.completer,
    required this.generation,
  });

  final String key;
  final String? moduleTaskId;
  final String filePath;
  final String appName;
  final String? appId;
  final InstallQueueSource source;
  final bool forceRetry;
  final Completer<InstallOutcome?> completer;
  final int generation;
}

/// 全局唯一、严格串行的安装调度入口。
///
/// 所有会真正拉起系统安装器/静默安装的调用都应经此入队：
/// - 同一 key（`moduleTaskId ?? 'file:<filePath>'`）活跃期间重复入队复用同一 Future；
/// - 任一时刻全局只执行一个 job；系统安装器 `launched` 后等待核心终态才放行下一个；
/// - 任何异常都不向调用方抛出，转为 `failed` 并记录 error。
class InstallQueue {
  InstallQueue._();

  static final InstallQueue instance = InstallQueue._();

  final StreamController<InstallQueueItem> _updatesController =
      StreamController<InstallQueueItem>.broadcast();

  /// 所有已入队任务的当前快照（按 key 索引，重复入队覆盖同一 key）。
  final Map<String, InstallQueueItem> _items = <String, InstallQueueItem>{};

  /// 活跃任务的 Future：同一 key 去重复用。
  final Map<String, Future<InstallOutcome?>> _inFlight =
      <String, Future<InstallOutcome?>>{};

  /// 尚未开始的排队任务（FIFO）。
  final List<_InstallJob> _pending = <_InstallJob>[];

  /// 等待队列空闲的 waiter。
  final List<Completer<void>> _idleWaiters = <Completer<void>>[];

  bool _running = false;
  int _generation = 0;

  /// 测试专用：轮询核心安装状态的间隔。
  @visibleForTesting
  static Duration pollInterval = const Duration(milliseconds: 300);

  /// 测试专用：等待用户确认安装（核心终态）的最长时限。
  @visibleForTesting
  static Duration terminalWaitTimeout = const Duration(seconds: 120);

  /// 状态变化广播流。
  Stream<InstallQueueItem> get updates => _updatesController.stream;

  /// 当前所有任务快照（只读）。
  List<InstallQueueItem> get items =>
      List<InstallQueueItem>.unmodifiable(_items.values);

  InstallQueueItem? itemFor({String? moduleTaskId, String? filePath}) {
    final key = _keyFor(moduleTaskId: moduleTaskId, filePath: filePath);
    if (key == null) return null;
    return _items[key];
  }

  static String? _keyFor({String? moduleTaskId, String? filePath}) {
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) {
      return moduleTaskId;
    }
    if (filePath != null && filePath.isNotEmpty) {
      return 'file:$filePath';
    }
    return null;
  }

  /// 入队一次安装请求。
  ///
  /// 同一 key 正在排队/执行时直接复用同一 Future，不重复安装。
  Future<InstallOutcome?> enqueue({
    String? moduleTaskId,
    required String filePath,
    String appName = '',
    String? appId,
    InstallQueueSource source = InstallQueueSource.autoDownload,
    bool forceRetry = false,
  }) {
    final normalizedModuleTaskId =
        (moduleTaskId != null && moduleTaskId.isNotEmpty)
            ? moduleTaskId
            : null;
    final key = _keyFor(
      moduleTaskId: normalizedModuleTaskId,
      filePath: filePath,
    );
    if (key == null) {
      debugPrint('InstallQueue: 缺少 moduleTaskId 与 filePath，拒绝入队');
      return Future<InstallOutcome?>.value(InstallOutcome.failed);
    }

    final inFlight = _inFlight[key];
    if (inFlight != null) return inFlight;

    final completer = Completer<InstallOutcome?>();
    final future = completer.future;
    _inFlight[key] = future;

    final now = DateTime.now();
    final item = InstallQueueItem(
      key: key,
      moduleTaskId: normalizedModuleTaskId,
      filePath: filePath,
      appName: appName,
      appId: appId,
      source: source,
      status: InstallFlowStatus.queued,
      updatedAt: now,
    );
    _items[key] = item;
    _emit(item);

    final job = _InstallJob(
      key: key,
      moduleTaskId: normalizedModuleTaskId,
      filePath: filePath,
      appName: appName,
      appId: appId,
      source: source,
      forceRetry: forceRetry,
      completer: completer,
      generation: _generation,
    );
    _pending.add(job);
    unawaited(_pump());
    return future;
  }

  /// 启动恢复：把核心遗留的 pendingRequests 重新入队，返回入队数量。
  ///
  /// 任何异常都记录日志后返回 0，绝不阻塞启动。
  Future<int> recoverPendingOnStartup() async {
    try {
      final starts = await _facade.pendingRequests();
      var count = 0;
      for (final start in starts) {
        final request = start.request;
        if (request == null) continue;
        count++;
        unawaited(enqueue(
          moduleTaskId: request.moduleTaskId,
          filePath: request.apkPath,
          appName: request.packageName,
          appId: request.packageName,
          source: InstallQueueSource.recovery,
        ));
      }
      if (count > 0) {
        debugPrint('InstallQueue: 启动恢复入队 $count 个待安装请求');
      }
      return count;
    } catch (e) {
      debugPrint('InstallQueue: 启动恢复读取待安装请求失败（忽略） - $e');
      return 0;
    }
  }

  /// 等待队列彻底空闲（无运行中任务、无排队任务）。
  @visibleForTesting
  Future<void> waitUntilIdle() async {
    while (_running || _pending.isNotEmpty) {
      final waiter = Completer<void>();
      _idleWaiters.add(waiter);
      await waiter.future;
    }
  }

  /// 测试专用：清空队列与任务状态（保留 broadcast stream 可用）。
  @visibleForTesting
  Future<void> resetForTest() async {
    _generation++;
    final pending = List<_InstallJob>.of(_pending);
    _pending.clear();
    for (final job in pending) {
      _removeInFlight(job.key);
      if (!job.completer.isCompleted) {
        job.completer.complete(null);
      }
    }
    _items.clear();
    _inFlight.clear();
    _running = false;
    pollInterval = const Duration(milliseconds: 300);
    terminalWaitTimeout = const Duration(seconds: 120);
    _notifyIdleIfIdle();
  }

  InstallFacade get _facade => InstallFacade.instance;

  Future<void> _pump() async {
    if (_running) return;
    _running = true;
    final gen = _generation;
    try {
      while (_pending.isNotEmpty) {
        if (gen != _generation) return;
        final job = _pending.removeAt(0);
        if (job.generation != _generation) {
          if (!job.completer.isCompleted) job.completer.complete(null);
          continue;
        }
        await _executeJob(job);
      }
    } finally {
      if (gen == _generation) {
        _running = false;
        _notifyIdleIfIdle();
      }
    }
  }

  void _notifyIdleIfIdle() {
    if (_running || _pending.isNotEmpty) return;
    final waiters = List<Completer<void>>.of(_idleWaiters);
    _idleWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  void _removeInFlight(String key) {
    _inFlight.remove(key);
  }

  Future<void> _executeJob(_InstallJob job) async {
    if (job.generation != _generation) {
      _finish(job, InstallFlowStatus.cancelled, null, error: 'resetForTest');
      return;
    }
    _updateItem(job.key, (item) => item.copyWith(
          status: InstallFlowStatus.installing,
          updatedAt: DateTime.now(),
        ));

    InstallOutcome outcome = InstallOutcome.failed;
    var status = InstallFlowStatus.failed;
    String? method;
    String? error;

    try {
      final manager = ModuleManager.instance.get<InstallManager>();
      if (manager == null) {
        error = 'InstallManager 不可用';
        status = InstallFlowStatus.failed;
        outcome = InstallOutcome.failed;
      } else {
        late (InstallOutcome, InstallMethod) result;
        if (job.moduleTaskId != null) {
          result = await manager.installTask(
            job.moduleTaskId!,
            job.filePath,
            force: job.forceRetry,
          );
        } else {
          result = await manager.installApk(
            job.filePath,
            force: job.forceRetry,
          );
        }
        outcome = result.$1;
        method = result.$2.name;

        if (job.generation != _generation) {
          _finish(job, InstallFlowStatus.cancelled, null, error: 'resetForTest');
          return;
        }

        switch (outcome) {
          case InstallOutcome.installed:
            status = InstallFlowStatus.installed;
          case InstallOutcome.alreadyInstalled:
            status = InstallFlowStatus.alreadyInstalled;
          case InstallOutcome.failed:
            status = InstallFlowStatus.failed;
            if (job.moduleTaskId != null) {
              // 同步失败（签名不一致/未知来源/核心拒绝）也要把核心记录里的
              // 精确状态与错误信息带出，供更新页展示明确原因。
              try {
                final record = await _facade.get(job.moduleTaskId!);
                if (record != null) {
                  switch (record.status) {
                    case 'denied':
                      status = InstallFlowStatus.denied;
                    case 'timeout':
                      status = InstallFlowStatus.timeout;
                    case 'failed':
                    case 'unknown':
                      status = InstallFlowStatus.failed;
                  }
                  final recordError = record.error;
                  if (recordError != null && recordError.isNotEmpty) {
                    error = recordError;
                  }
                }
              } catch (_) {
                // 读取失败保持通用 failed。
              }
            }
          case InstallOutcome.launched:
            if (job.moduleTaskId == null) {
              // 没有核心安装会话可轮询（用户手选 APK 直接安装）：保留
              // waitingUser 语义但不阻塞队列，返回 launched 给调用方。
              status = InstallFlowStatus.waitingUser;
              _updateItem(
                job.key,
                (item) => item.copyWith(
                  status: InstallFlowStatus.waitingUser,
                  method: method,
                  updatedAt: DateTime.now(),
                ),
              );
              _finish(job, InstallFlowStatus.waitingUser, outcome,
                  method: method);
              return;
            }
            status = InstallFlowStatus.waitingUser;
            _updateItem(
              job.key,
              (item) => item.copyWith(
                status: InstallFlowStatus.waitingUser,
                method: method,
                updatedAt: DateTime.now(),
              ),
            );
            final terminal = await _awaitTerminal(job, method);
            status = terminal.$1;
            outcome = terminal.$2;
            method = terminal.$3 ?? method;
            error = terminal.$4;
        }
      }
    } on InstallCoreException catch (e) {
      debugPrint('InstallQueue: 核心安装失败 ${job.key} - $e');
      status = InstallFlowStatus.failed;
      outcome = InstallOutcome.failed;
      error = e.toString();
    } catch (e, st) {
      debugPrint('InstallQueue: 安装失败 ${job.key} - $e\n$st');
      status = InstallFlowStatus.failed;
      outcome = InstallOutcome.failed;
      error = e.toString();
    }
    _finish(job, status, outcome, method: method, error: error);
  }

  /// 轮询核心安装记录直到终态或 [terminalWaitTimeout]。
  Future<(InstallFlowStatus, InstallOutcome, String?, String?)> _awaitTerminal(
    _InstallJob job,
    String? fallbackMethod,
  ) async {
    final coreId = job.moduleTaskId!;
    final interval = pollInterval > Duration.zero
        ? pollInterval
        : const Duration(milliseconds: 1);
    final timeout = terminalWaitTimeout;
    final totalMs = timeout.inMilliseconds;
    final stepMs = interval.inMilliseconds > 0 ? interval.inMilliseconds : 1;
    final maxPolls = totalMs <= 0 ? 1 : (totalMs ~/ stepMs).clamp(1, 1 << 30);

    for (var i = 0; i < maxPolls; i++) {
      if (job.generation != _generation) {
        return (
          InstallFlowStatus.cancelled,
          InstallOutcome.failed,
          fallbackMethod,
          'resetForTest',
        );
      }
      InstallRecord? record;
      try {
        record = await _facade.get(coreId);
      } catch (e) {
        debugPrint('InstallQueue: 轮询安装状态失败 $coreId - $e');
      }
      if (record != null) {
        final recordMethod = (record.method == null || record.method!.isEmpty)
            ? fallbackMethod
            : record.method;
        switch (record.status) {
          case 'installed':
            return (
              InstallFlowStatus.installed,
              InstallOutcome.installed,
              recordMethod,
              record.error,
            );
          case 'failed':
            return (
              InstallFlowStatus.failed,
              InstallOutcome.failed,
              recordMethod,
              record.error,
            );
          case 'denied':
            return (
              InstallFlowStatus.denied,
              InstallOutcome.failed,
              recordMethod,
              record.error,
            );
          case 'timeout':
            return (
              InstallFlowStatus.timeout,
              InstallOutcome.failed,
              recordMethod,
              record.error ??
                  'CORE_E_INSTALL_TIMEOUT: 等待系统安装确认超时',
            );
          case 'unknown':
            return (
              InstallFlowStatus.failed,
              InstallOutcome.failed,
              recordMethod,
              record.error ?? 'CORE_E_INSTALL_UNKNOWN',
            );
        }
      }
      if (job.generation != _generation) {
        return (
          InstallFlowStatus.cancelled,
          InstallOutcome.failed,
          fallbackMethod,
          'resetForTest',
        );
      }
      if (i == maxPolls - 1) break;
      await Future<void>.delayed(interval);
    }
    return (
      InstallFlowStatus.timeout,
      InstallOutcome.failed,
      fallbackMethod,
      'CORE_E_INSTALL_QUEUE_TIMEOUT: 等待系统安装确认超时'
          '（${timeout.inSeconds}s）',
    );
  }

  void _updateItem(
    String key,
    InstallQueueItem Function(InstallQueueItem item) transform,
  ) {
    final current = _items[key];
    if (current == null) return;
    final next = transform(current);
    _items[key] = next;
    _emit(next);
  }

  void _emit(InstallQueueItem item) {
    if (!_updatesController.isClosed) {
      _updatesController.add(item);
    }
  }

  void _finish(
    _InstallJob job,
    InstallFlowStatus status,
    InstallOutcome? outcome, {
    String? method,
    String? error,
  }) {
    _updateItem(
      job.key,
      (item) => item.copyWith(
        status: status,
        method: method,
        error: error,
        updatedAt: DateTime.now(),
      ),
    );
    _removeInFlight(job.key);
    if (!job.completer.isCompleted) {
      job.completer.complete(outcome);
    }
  }
}
