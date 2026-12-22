import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:gstore/core/download/download_pending_hint.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/download_notification_service.dart';
import 'package:gstore/core/service/install_manager.dart';

/// 统一监听**所有**下载任务，驱动「通知栏进度」与「下载完自动安装」。
///
/// 为什么要有这一层：这两件事原来都写死在 Dart 版下载管理器内部
/// （传输回调里直接调通知服务、完成后调 `onApkReady`）。换成 Rust 内核后
/// **通知与自动安装会一起失效**。改为从 [IDownloadService.watchAll] 这个
/// 全局任务流驱动，就覆盖到了唯一的内核实现（`RustDownloadService`）。
class DownloadTaskWatcher {
  DownloadTaskWatcher._();

  static final DownloadTaskWatcher instance = DownloadTaskWatcher._();

  /// 测试专用：另建独立实例，避免单例状态在用例间串扰。
  @visibleForTesting
  DownloadTaskWatcher.debug();

  StreamSubscription<DownloadTask>? _sub;

  /// 全仓共享的单条下载任务广播流（复用同一条 `watchAll` 订阅，
  /// 供更新编排 coordinator 监听下载终态，不再为每个任务新建订阅）。
  final StreamController<DownloadTask> _taskController =
      StreamController<DownloadTask>.broadcast();

  Stream<DownloadTask> get taskStream => _taskController.stream;

  /// 已经在本进程内触发过自动安装的任务 id（避免同一次 seed/重复事件重复触发）。
  final Set<String> _autoInstallAttempted = <String>{};

  /// 本进程内**亲眼看到过活跃态**的任务 id。
  ///
  /// `watchAll` 启动时会先把库里所有行作为 seed 全量重放一次；历史任务的
  /// `completed` 因此会让重启后的进程再触发一次自动安装。只有当下发过
  /// queued/connecting/downloading/paused、即真正在本进程内「转入」completed
  /// 时才允许自动安装——seed 直接给出的 completed 不在此集合中。
  final Set<String> _seenActive = <String>{};

  /// 正在执行的自动安装 future：更新页显式等待与 watchAll 事件共用同一次尝试。
  final Map<String, Future<InstallOutcome?>> _autoInstallFutures =
      <String, Future<InstallOutcome?>>{};

  /// 测试专用：读取核心安装状态的接缝；null → 走 [InstallFacade.get]。
  @visibleForTesting
  static Future<String?> Function(String moduleTaskId)?
      installStatusProbeForTest;

  /// 当前绑定的实现。用于识别"重复绑定同一实现"（见 [start]）。
  IDownloadService? _service;

  /// 已经发过"开始"通知的任务（避免每条进度都重建通知）
  final Set<int> _started = {};

  /// 测试专用：实际建立订阅的次数（证明解析换源后不重绑）。
  @visibleForTesting
  int debugStartCount = 0;

  /// 测试专用：当前已发过"开始"通知的任务 id 快照（证明未被 `clear`）。
  @visibleForTesting
  Set<int> get debugStartedIds => Set<int>.unmodifiable(_started);

  /// 绑定到某个下载实现。
  ///
  /// 生产只绑定 `RustDownloadService`：`watchAll` 是一条长期流，所以同一个实现
  /// 重复调用 [start] 是空操作——既不重订阅，也不清空已发过的"开始"通知标记；
  /// 只有换成**另一个**实现时才替换订阅（模块真正重绑内核的场景）。
  void start(IDownloadService service) {
    if (identical(_service, service) && _sub != null) {
      debugPrint('DownloadTaskWatcher: 同一实现已订阅，跳过重绑');
      return;
    }
    debugStartCount++;
    _service = service;
    // 旧订阅取消是 fire-and-forget：显式 unawaited，表明"不阻塞重绑"的意图。
    unawaited(_sub?.cancel());
    _started.clear();
    _seenActive.clear();
    _sub = service.watchAll().listen(
          _onUpdate,
          onError: (Object e) => debugPrint('DownloadTaskWatcher: 任务流异常 - $e'),
        );
    debugPrint('DownloadTaskWatcher: 已订阅全局任务流');
  }

  void dispose() {
    unawaited(_sub?.cancel());
    _sub = null;
    _service = null;
  }

  void _onUpdate(DownloadTask task) {
    if (!_taskController.isClosed) {
      _taskController.add(task);
    }
    final id = task.id;
    if (id == null) return;
    final title = task.appName.isNotEmpty ? task.appName : task.appId;
    final notif = DownloadNotificationService.instance;

    switch (task.status) {
      case DownloadStatusEnum.queued:
      case DownloadStatusEnum.connecting:
      case DownloadStatusEnum.downloading:
        // 重新进入下载态说明这是一次新的下载/重试，允许完成后再次自动安装。
        _seenActive.add(id.toString());
        _autoInstallAttempted.remove(id.toString());
        if (_started.add(id)) {
          notif.onDownloadStart(id, title, task.fileName);
          // 进入进行中/排队：写下廉价提示，冷启动据此决定是否后台拉起模块。
          unawaited(_markPending());
        }
        // 服务内部已做 500ms 节流
        notif.onDownloadProgress(
            id, title, task.fileName, task.received, task.total);
      case DownloadStatusEnum.paused:
        // 暂停也意味着有未完成任务（可能因重启而停在 paused）。
        _seenActive.add(id.toString());
        unawaited(_markPending());
      case DownloadStatusEnum.completed:
        notif.onDownloadComplete(id);
        _started.remove(id);
        unawaited(_clearPendingIfIdle());
        // 自动安装只认「本进程内真正从活跃态转入 completed」的迁移：seed 里
        // 历史任务的 completed 不得重放自动安装（重启不重装）。
        // Wave 6B 起 install 域由核心独占：这里永远走核心安装，没有旧路径分支。
        if (task.installAfterDownload && _seenActive.remove(id.toString())) {
          unawaited(ensureAutoInstall(task));
        }
      case DownloadStatusEnum.failed:
        notif.onDownloadError(id, title);
        _started.remove(id);
        _seenActive.remove(id.toString());
        unawaited(_clearPendingIfIdle());
      case DownloadStatusEnum.cancelled:
        notif.onDownloadCancel(id);
        _started.remove(id);
        _seenActive.remove(id.toString());
        unawaited(_clearPendingIfIdle());
    }
  }

  /// 写下「可能有未完成任务」提示；best-effort，绝不把异常抛进事件流。
  Future<void> _markPending() async {
    try {
      await DownloadPendingHint.mark();
    } catch (error) {
      debugPrint('DownloadTaskWatcher: 记录未完成提示失败（非致命） - $error');
    }
  }

  /// 仅当没有其它已跟踪任务仍活跃时清除提示（best-effort）。
  ///
  /// `_started` 保留着所有进行中/排队任务的 id（暂停的同理会留在其中），
  /// 终态任务会先被移除，因此这里为空即可安全清除。
  Future<void> _clearPendingIfIdle() async {
    if (_started.isNotEmpty) return;
    try {
      await DownloadPendingHint.clear();
    } catch (error) {
      debugPrint('DownloadTaskWatcher: 清除未完成提示失败（非致命） - $error');
    }
  }

  /// 自动安装入口：watchAll 的 completed 事件与更新页的显式等待共用。
  ///
  /// [forceRetry] 允许用户主动点击更新时重试一次已失败/被拒绝的安装；同一
  /// 任务已有 in-flight 尝试时直接返回该 future，不会重复弹安装器。
  Future<InstallOutcome?> ensureAutoInstall(
    DownloadTask task, {
    bool forceRetry = false,
  }) async {
    final id = task.id;
    if (id == null || !task.installAfterDownload) return null;
    final key = id.toString();
    // 核心调用寻址用 module_task_id（唯一安全主键）；仅缺失时退回视图 id。
    final coreId = task.moduleTaskId ?? key;
    final inFlight = _autoInstallFutures[key];
    if (inFlight != null) return inFlight;

    // 用户主动重试只允许覆盖 failed/denied/timeout 等可重试状态；已安装或
    // 安装中的行直接返回现状，避免重复弹安装器。probe 失败时保守跳过重试。
    if (forceRetry && _autoInstallAttempted.contains(key)) {
      final status = await _probeInstallStatus(coreId);
      if (status == null) return null;
      if (status == 'installed' || status == 'pending') {
        return _outcomeFromStatus(status);
      }
      _autoInstallAttempted.remove(key);
    }

    final future = _runAutoInstall(
      key,
      coreId,
      task.filePath,
      appName: task.appName.isNotEmpty ? task.appName : task.appId,
      appId: task.appId,
      forceRetry: forceRetry,
    );
    _autoInstallFutures[key] = future;
    return future.whenComplete(() {
      if (identical(_autoInstallFutures[key], future)) {
        _autoInstallFutures.remove(key);
      }
    });
  }

  Future<InstallOutcome?> _runAutoInstall(
    String key,
    String coreId,
    String filePath, {
    required String appName,
    required String appId,
    required bool forceRetry,
  }) async {
    // 自动安装是**一次性意图**：同一进程内 pending/installed 视为已消费，
    // 避免 seed/重复事件重放。failed/denied/timeout/unknown 是可重试状态，
    // 用户重新下载或主动点击更新时应再次尝试（forceRetry / 新下载会清标记）。
    if (!_autoInstallAttempted.add(key)) {
      return _outcomeFromStatus(await _probeInstallStatus(coreId));
    }

    final status = await _probeInstallStatus(coreId);
    // FAIL-CLOSED：读不到核心安装状态时（异常/空）不得猜测「未消费」，
    // 否则重启 seed 之类无法确认的场景会重复弹安装器。宁可本次不装。
    if (status == null) {
      debugPrint(
        'DownloadTaskWatcher: 无法确认安装状态，跳过自动安装 $coreId',
      );
      return null;
    }
    if (status == 'pending' || status == 'installed') {
      debugPrint(
        'DownloadTaskWatcher: 自动安装已消费（status=$status），跳过 $coreId',
      );
      return _outcomeFromStatus(status);
    }

    final manager = ModuleManager.instance.get<InstallManager>();
    if (manager == null) {
      debugPrint('DownloadTaskWatcher: InstallManager 不可用，跳过自动安装');
      return null;
    }
    debugPrint('DownloadTaskWatcher: 下载完成，触发核心安装 $coreId');
    try {
      // 统一经全局串行安装队列执行；队列内部已兜底所有异常并记录错误。
      final outcome = await InstallQueue.instance.enqueue(
        moduleTaskId: coreId,
        filePath: filePath,
        appName: appName,
        appId: appId,
        source: InstallQueueSource.autoDownload,
        forceRetry: forceRetry,
      );
      if (outcome == InstallOutcome.failed ||
          InstallQueue.instance.itemFor(moduleTaskId: coreId)?.error != null) {
        final error = InstallQueue.instance.itemFor(moduleTaskId: coreId)?.error;
        debugPrint(
          'DownloadTaskWatcher: 核心自动安装失败 $coreId'
          '${error == null || error.isEmpty ? '' : ' - $error'}',
        );
      }
      return outcome;
    } catch (e, st) {
      debugPrint(
        'DownloadTaskWatcher: 核心自动安装失败 $coreId - $e\n$st',
      );
      return InstallOutcome.failed;
    }
  }

  InstallOutcome? _outcomeFromStatus(String? status) => switch (status) {
        'installed' => InstallOutcome.alreadyInstalled,
        'pending' => InstallOutcome.launched,
        'failed' || 'denied' || 'timeout' => InstallOutcome.failed,
        _ => null,
      };

  /// 读取核心安装状态；读取失败返回 null（调用方按 FAIL-CLOSED 处理：不安装）。
  Future<String?> _probeInstallStatus(String moduleTaskId) async {
    final injected = installStatusProbeForTest;
    try {
      if (injected != null) return await injected(moduleTaskId);
      return (await InstallFacade.instance.get(moduleTaskId))?.status;
    } catch (e) {
      debugPrint(
        'DownloadTaskWatcher: 读取安装状态失败（按无法确认处理，不安装） - $e',
      );
      return null;
    }
  }
}
