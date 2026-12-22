import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:gstore/core/download/apk_expected_signer_registry.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/core_download_builder.dart';
import 'package:gstore/core/download/download_directory_resolver.dart';
import 'package:gstore/core/download/download_facade.dart';
import 'package:gstore/core/download/download_link_utils.dart';
import 'package:gstore/core/download/download_module_unavailable_exception.dart';
import 'package:gstore/core/download/download_paths.dart';
import 'package:gstore/core/download/download_task_watcher.dart';
import 'package:gstore/core/download/download_url_resolver.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/download/rust/download_push_stream.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/download/DownloadEventSource.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/rust/generated/event_bridge.dart' show ModuleEvent;

/// [IDownloadService] 的 **Rust 内核实现**。
///
/// 这是 [`DownloadFacade`] 之上的薄 Dart 适配层：参数整形、结果映射与
/// `DownloadTask` 模型转换。**没有任何 module-direct 分支**——所有启动、
/// 查询、变更、事件都经 [DownloadFacade] 走宿主创建的核心实例，因此不存在
/// "模块实例 / 核心实例" 两套状态混跑。
///
/// 边界（明确不做的事，避免出现"看起来能用"的静默空实现）：
/// - **不负责 APK 安装**：`installAfterDownload` 由 Dart 侧既有安装流程处理，
///   本实现只在请求时记录并告警，不假装已支持。
/// - **不负责通知/前台保活**：进程级前台服务不属于这层。
///
/// 模块不可用（未打包 / ABI 不符 / 挂载失败）由 [DownloadFacade] 统一映射成
/// `DownloadModuleUnavailableException`（`CORE_E_DOWNLOAD_MODULE_UNAVAILABLE`）；
/// 下载只有 Rust 一个实现，**绝不静默回落到 Dart**。
class RustDownloadService implements IDownloadService {
  RustDownloadService._();

  static final RustDownloadService instance = RustDownloadService._();

  /// 模块名（对应 `libgstore_mod_download.so`）
  static const String moduleName = 'download';

  /// Memoized one-shot gate: mount the `download` module, then import legacy.
  ///
  /// Every core entry point (start, read, watch, pause/resume/...) must wait
  /// for this before touching the core database, otherwise a fresh core DB
  /// looks empty until the first download is started — **and** the host
  /// `HostDownloadPort` cannot resolve the native module.
  Future<void>? _coreReady;

  Future<void> _ensureCoreReady() =>
      _coreReady ??= _mountModuleThenImportLegacy();

  /// Ensures the Rust `download` module is installed+mounted, then runs the
  /// one-shot legacy import.
  ///
  /// The mount **must** precede every core read/start: [DownloadModule.onRegister]
  /// binds [IDownloadService] to this Rust-only service with no Dart fallback,
  /// but the host `HostDownloadPort` resolves the native module by name
  /// (`module_id_by_name("download")`) and returns
  /// `CORE_E_DOWNLOAD_MODULE_UNAVAILABLE` when it was never mounted.
  ///
  /// Here we only **mount** the module ([ModuleBootstrap.ensureMounted]) because
  /// the host (`HostDownloadPort::with_port`) creates the single instance with the
  /// core-owned directories (`files/gstore_core/data/gstore_mods/download`).
  /// Acquiring a Dart-side instance would duplicate it: two data dirs → two DBs,
  /// each running its own restart recovery, with tasks invisible across the two
  /// lanes. `ensureMounted` (rather than bare `ensureOnly`) still publishes the
  /// terminal `ready` so the app-wide `ModuleInstallBanner` clears.
  Future<void> _mountModuleThenImportLegacy() async {
    await _ensureDownloadModule();
    try {
      await DownloadFacade.instance.importLegacyOnce();
    } catch (error) {
      // The import is best-effort by contract: it must never block a download.
      debugPrint(
          'RustDownloadService: legacy import failed (non-fatal) - $error');
    }
  }

  /// Mounts the Rust `download` module or throws the typed unavailability error.
  ///
  /// A genuinely failed mount (ensure reports `false` or throws
  /// [ModuleInstallFailedException]) surfaces [DownloadModuleUnavailableException]
  /// (`CORE_E_DOWNLOAD_MODULE_UNAVAILABLE`); there is **no** Dart fallback.
  Future<void> _ensureDownloadModule() async {
    try {
      final mounted = await ModuleBootstrap.instance.ensureMounted(moduleName);
      if (!mounted) {
        throw DownloadModuleUnavailableException();
      }
    } on ModuleInstallFailedException catch (error) {
      throw DownloadModuleUnavailableException(error);
    }
  }

  /// Test seam: forces the next path to run the import gate again.
  @visibleForTesting
  void resetCoreReadyForTest() {
    _coreReady = null;
  }

  /// 读取“下载自动套代理”开关（默认开启；读取失败按开启处理）。
  Future<bool> _readAutoProxyEnabled() async {
    try {
      return await ConfigService.instance
              .getT<bool>(ConfigKeys.downloadAutoProxyEnabled) ??
          true;
    } catch (error) {
      debugPrint('RustDownloadService: 读取下载自动代理开关失败（按开启处理） - $error');
      return true;
    }
  }

  @override
  Future<DownloadTask> download(
    String appid,
    String appName,
    String version,
    String url,
    String fileName, {
    int? downloadSize,
    bool breakPoint = true,
    String? saveFileName,
    bool forceDownload = false,
    bool installAfterDownload = true,
  }) async {
    // 下载服务入口兜底：GitHub 相关资源统一套代理前缀（幂等）。
    // 渠道/策略层已套过代理时这里不会二次拼接；GStore catalog 等未处理的
    // 原始 GitHub URL 也能自动加速。设置页可关闭该自动套代理行为。
    final resolvedUrl = resolveDownloadUrl(
      url,
      autoProxy: await _readAutoProxyEnabled(),
    );
    return _downloadViaCore(
      appid: appid,
      appName: appName,
      version: version,
      url: resolvedUrl,
      fileName: fileName,
      saveFileName: saveFileName,
      installAfterDownload: installAfterDownload,
      forceDownload: forceDownload,
    );
  }

  @override
  Future<DownloadTask> downloadWithContext(
    DownloadRequest request,
    String appid,
    String appName,
    String version,
    String fileName, {
    bool breakPoint = true,
    String? saveFileName,
    bool installAfterDownload = true,
  }) async {
    // 惰性 URL 解析：取一次当前有效地址（签名 URL 过期由上层重新构造请求）
    // 先取原始 URL，再走下载服务入口的 GitHub 代理兜底。
    final rawUrl = request.urlProvider?.call() ?? request.url;
    final url = resolveDownloadUrl(
      rawUrl,
      autoProxy: await _readAutoProxyEnabled(),
    );
    return _downloadViaCore(
      appid: appid,
      appName: appName,
      version: version,
      url: url,
      fileName: fileName,
      // savePath 声明为可空：为空时回落到与 download() 相同的目录约定
      saveFileName: request.savePath ?? saveFileName,
      installAfterDownload: installAfterDownload,
      headers: request.headers ?? const <String, String>{},
      expectedSha256: request.expectedSha256,
      expectedSignerSha256: request.expectedSignerSha256,
    );
  }

  /// Starts the core-owned download.
  ///
  /// The legacy import resolves before any core read/start. It is memoized and
  /// non-fatal, so a broken legacy DB can never block a new download.
  Future<DownloadTask> _downloadViaCore({
    required String appid,
    required String appName,
    required String version,
    required String url,
    required String fileName,
    String? saveFileName,
    bool installAfterDownload = false,
    bool forceDownload = false,
    Map<String, String> headers = const <String, String>{},
    String? expectedSha256,
    String? expectedSignerSha256,
  }) async {
    await _ensureCoreReady();

    final rawSha = expectedSha256?.trim() ?? '';
    final normalizedSha = normalizeApkSha256Hex(expectedSha256);
    if (rawSha.isNotEmpty && normalizedSha == null) {
      debugPrint(
        'RustDownloadService: 忽略非法 expectedSha256（不阻断下载校验） - $expectedSha256',
      );
    }
    final rawSigner = expectedSignerSha256?.trim() ?? '';
    final normalizedSigner =
        normalizeApkSignerSha256Hex(expectedSignerSha256);
    if (rawSigner.isNotEmpty && normalizedSigner == null) {
      debugPrint(
        'RustDownloadService: 忽略非法 expectedSignerSha256 - $expectedSignerSha256',
      );
    }

    // An absolute save path short-circuits directory resolution; otherwise the
    // directory is resolved uniformly by DownloadDirectoryResolver (default:
    // app support `/data/user/0/<pkg>/files`, or a validated external directory
    // when configured). Install/share URIs are built by GStoreFileProvider with
    // dynamic roots that cover both the private default and synced external
    // roots; a path outside those roots throws in getUriForFile and the
    // installer UI never appears. The resolver falls back to the default
    // directory when the configured directory is invalid/unusable.
    final docsDir = saveFileName != null && saveFileName.startsWith('/')
        ? ''
        : (await DownloadDirectoryResolver.instance.resolve()).baseDir;
    final core = await CoreDownloadBuilder.build(
      appId: appid,
      appName: appName,
      version: version,
      fileName: fileName,
      url: url,
      saveFileName: saveFileName,
      docsDir: docsDir,
      installAfterDownload: installAfterDownload,
      headers: headers,
      expectedSha256: normalizedSha,
    );

    // 登记本次下载期望的签名证书指纹（按 destPath + appId/version/fileName），
    // 供 InstallManager 在真正安装前校验 APK 签名。无期望（含非法）时清除同
    // 路径旧登记，避免影响 GitHub/vivo 等渠道。
    ApkExpectedSignerRegistry.instance.register(
      filePath: core.destPath,
      appId: core.appId,
      version: core.version,
      fileName: core.fileName,
      expectedSignerSha256: normalizedSigner,
    );

    // `forceDownload` must re-download an existing file at the same path. The
    // core start keeps an existing task (`ConflictPolicy::Keep`), so a corrupt
    // completed file would be returned forever. Restart the newest task at
    // that path instead (clears segments/progress, re-downloads from zero).
    if (forceDownload) {
      final restarted = await _restartForDest(core.destPath);
      if (restarted != null) return restarted;
    }

    // 首次真实入队即绑定全局 watcher（通知 + 自动安装）；同一实现重复调用为空操作。
    // 冷启动不再于模块注册时启动它，这里就是「真的有下载了」的第一个触发点。
    // 仅在下载服务已由模块注册表绑定时启动：未注册模块的裸服务（测试/工具）不需要
    // 通知与自动安装，避免平白多出一条全局 watchAll 订阅。
    if (ModuleManager.instance.get<IDownloadService>() != null) {
      DownloadTaskWatcher.instance.start(this);
    }

    final id = await DownloadFacade.instance.start(
      rust.DownloadStartRequest(
        appId: core.appId,
        appName: core.appName,
        version: core.version,
        fileName: core.fileName,
        url: core.url,
        destPath: core.destPath,
        kind: core.kind,
        resourceId: core.resourceId,
        resourceVersion: core.resourceVersion,
        dedupKey: core.dedupKey,
        expectedSha256: core.expectedSha256,
        installAfterDownload: core.installAfterDownload,
        headers: core.headers,
        priority: 0,
        connections: null,
        conflict: 'keep',
        strictDedup: false,
      ),
    );
    final dto = await DownloadFacade.instance.get(id.toString());
    if (dto == null) {
      throw StateError(
          'RustDownloadService: core task $id not found after start');
    }
    return toDownloadTask(dto);
  }

  /// 手动添加下载（通用文件任务，`kind='file'`、空 `appId`）。
  ///
  /// - 校验 http(s) URL，非法直接抛 [ArgumentError]；
  /// - 清洗文件名并经 `DownloadDirectoryResolver` 解析落盘目录；
  /// - 按 [ManualDownloadRequest.applyAutoProxy] 决定是否套 GitHub 自动代理；
  /// - 用规范化 URL + destPath 生成稳定 `manual:` 去重键；
  /// - SAF 目标在启动后登记复制服务，完成后自动复制到自选文件夹。
  Future<DownloadTask> startManualDownload(ManualDownloadRequest request) async {
    final rawUrl = DownloadLinkUtils.validateHttpUrl(request.url);
    if (rawUrl == null) {
      throw ArgumentError.value(request.url, 'url', '仅支持有效的 http/https 链接');
    }
    final fileName = DownloadLinkUtils.sanitizeFileName(request.fileName);
    final resolvedDirectory =
        await DownloadDirectoryResolver.instance.resolve();
    final destPath = await DownloadPaths.resolveSavePath(
      fileName: fileName,
      docsDirProvider: () async => Directory(resolvedDirectory.baseDir),
    );
    final url = request.applyAutoProxy
        ? resolveDownloadUrl(rawUrl, autoProxy: await _readAutoProxyEnabled())
        : rawUrl;
    final dedupKey =
        DownloadLinkUtils.manualDedupKey(url: rawUrl, destPath: destPath);
    final expectedSha256 =
        DownloadLinkUtils.normalizeSha256(request.expectedSha256);
    if ((request.expectedSha256?.trim().isNotEmpty ?? false) &&
        expectedSha256 == null) {
      debugPrint(
        'RustDownloadService: 忽略非法 expectedSha256（不阻断手动下载） - '
        '${request.expectedSha256}',
      );
    }
    final installAfterDownload =
        request.installAfterDownload && DownloadLinkUtils.isApkFileName(fileName);
    final headers = DownloadLinkUtils.sanitizeHeaders(request.headers);
    final displayName = request.displayName?.trim();
    final appName = (displayName != null && displayName.isNotEmpty)
        ? displayName
        : fileName;

    await _ensureCoreReady();

    if (ModuleManager.instance.get<IDownloadService>() != null) {
      DownloadTaskWatcher.instance.start(this);
    }

    final id = await DownloadFacade.instance.start(
      rust.DownloadStartRequest(
        appId: '',
        appName: appName,
        version: '',
        fileName: fileName,
        url: url,
        destPath: destPath,
        kind: 'file',
        resourceId: '',
        resourceVersion: '',
        dedupKey: dedupKey,
        expectedSha256: expectedSha256,
        installAfterDownload: installAfterDownload,
        headers: headers,
        priority: request.priority,
        connections: request.connections,
        conflict: request.conflict,
        strictDedup: request.strictDedup,
      ),
    );
    final dto = await DownloadFacade.instance.get(id.toString());
    if (dto == null) {
      throw StateError(
          'RustDownloadService: core task $id not found after manual start');
    }
    final task = toDownloadTask(dto);
    if (request.destination.isSaf && task.id != null) {
      await ManualDownloadCopyService.instance.track(
        taskId: task.id!,
        destination: request.destination,
        fileName: task.fileName.isEmpty ? fileName : task.fileName,
        sourcePath: task.filePath,
      );
    }
    return task;
  }

  /// Returns the restarted task when a core row already occupies [destPath].
  Future<DownloadTask?> _restartForDest(String destPath) async {
    final matches = (await DownloadFacade.instance.list())
        .where((dto) => dto.destPath == destPath)
        .toList()
      ..sort((a, b) => a.id.compareTo(b.id));
    if (matches.isEmpty) return null;

    final newest = matches.last;
    final key = newest.moduleTaskId ?? newest.id.toString();
    await DownloadFacade.instance.restart(key);
    final refreshed = await DownloadFacade.instance.get(key);
    if (refreshed == null) {
      throw StateError(
          'RustDownloadService: core task $key not found after restart');
    }
    return toDownloadTask(refreshed);
  }

  @override
  Future<void> pause(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.pause(id.toString());
  }

  @override
  Future<void> resume(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.resume(id.toString());
  }

  @override
  Future<void> cancel(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.cancel(id.toString());
  }

  @override
  Future<void> retry(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.retry(id.toString());
  }

  @override
  Future<void> restart(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.restart(id.toString());
  }

  /// 任务态寻址键：优先使用核心 `moduleTaskId`，缺失才回退 `id` 字符串。
  ///
  /// 核心调用不能用退化后的行 id 取代 `moduleTaskId`，否则非数字/冲突 id
  /// 会寻址到错误的行。
  String _coreTaskKey(DownloadTask task, String action) {
    final moduleTaskId = task.moduleTaskId;
    if (moduleTaskId != null && moduleTaskId.isNotEmpty) {
      return moduleTaskId;
    }
    final id = task.id;
    if (id == null) {
      throw StateError('RustDownloadService: 任务缺少 moduleTaskId 与 id，无法$action');
    }
    return id.toString();
  }

  /// 暂停任务（优先按 `moduleTaskId` 寻址核心）。
  Future<void> pauseTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.pause(_coreTaskKey(task, '暂停'));
  }

  /// 恢复任务（优先按 `moduleTaskId` 寻址核心）。
  Future<void> resumeTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.resume(_coreTaskKey(task, '恢复'));
  }

  /// 取消任务（优先按 `moduleTaskId` 寻址核心）。
  Future<void> cancelTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.cancel(_coreTaskKey(task, '取消'));
  }

  /// 重试任务（优先按 `moduleTaskId` 寻址核心）。
  Future<void> retryTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.retry(_coreTaskKey(task, '重试'));
  }

  /// 重新下载任务（优先按 `moduleTaskId` 寻址核心，清空分段从 0 开始）。
  Future<void> restartTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.restart(_coreTaskKey(task, '重新下载'));
  }

  /// 删除任务记录（优先按 `moduleTaskId` 寻址核心）。
  Future<void> removeTask(DownloadTask task) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.remove(_coreTaskKey(task, '删除'));
  }

  /// 删除任务（含落盘文件）。
  @override
  Future<void> remove(int id) async {
    await _ensureCoreReady();
    await DownloadFacade.instance.remove(id.toString());
  }

  @override
  Future<DownloadTask?> getTask(int id) async {
    await _ensureCoreReady();
    final dto = await DownloadFacade.instance.get(id.toString());
    return dto == null ? null : toDownloadTask(dto);
  }

  /// 列出任务（可选按状态索引过滤）。面板展示列表时用。
  @override
  Future<List<DownloadTask>> listTasks(
      {List<DownloadStatusEnum>? statuses}) async {
    await _ensureCoreReady();
    final tasks = (await DownloadFacade.instance.list())
        .map(toDownloadTask)
        .toList(growable: false);
    if (statuses == null) return tasks;
    return tasks
        .where((t) => statuses.contains(t.status))
        .toList(growable: false);
  }

  /// 全局任务流：**由下载模块推送事件驱动**，不再 500ms 轮询。
  ///
  /// 唯一实时事件源是下载模块经 `emit_event` 上广播总线的事件
  /// （`download.progress` / `download.done`，载荷带 `taskId`），Dart 侧按
  /// `taskId` 解复用；订阅时先做一次权威核心行快照当种子，另有慢速安全网
  /// （仅在有活跃任务时）兜底漏事件。**不合并** [DownloadFacade.watchAll] 的
  /// 500ms 轮询流，因此同一 tick 不会出现双份进度。
  @override
  Stream<DownloadTask> watchAll() async* {
    await _ensureCoreReady();
    yield* DownloadPushStream(
      lane: downloadEventLane(),
      loadAll: listTasks,
      fetchOne: getTask,
      safetyInterval: downloadSafetyNetInterval,
    ).tasks();
  }

  @override
  Stream<DownloadTask> watch(int id) async* {
    await _ensureCoreReady();
    // 与 watchAll 共用同一个推送事件源，按 id 过滤；单次调用只订阅一次。
    yield* watchAll().where((task) => task.id == id);
  }

  /// 推送事件源接缝：生产读下载模块在宿主事件总线上的 lane；测试可替换。
  @visibleForTesting
  static Stream<ModuleEvent> Function()? downloadEventLaneOverride;

  /// 慢速安全网间隔（仅在有活跃任务时触发一次全量对账）。
  @visibleForTesting
  static Duration downloadSafetyNetInterval = const Duration(seconds: 4);

  /// 下载模块事件 lane（默认经 [DownloadEventSource] 读宿主总线）。
  static Stream<ModuleEvent> downloadEventLane() =>
      (downloadEventLaneOverride ?? () => DownloadEventSource.events)();

  /// 测试专用：清空推送接缝覆盖。
  @visibleForTesting
  static void debugResetPushSeams() {
    downloadEventLaneOverride = null;
    downloadSafetyNetInterval = const Duration(seconds: 4);
  }
}
