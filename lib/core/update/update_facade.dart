/// Facade over update checking.
///
/// The check runs on the Rust core lane (FRB `UpdateApi`); the legacy Dart
/// `UpdateManagerService` engine was removed once the core became authoritative
/// for `update`.
///
/// The facade also owns the shared reactive state surface (results, logs,
/// progress, last-check time): it mirrors the core result into the same state
/// holder so the update page, the app list, the badge and the agent keep a
/// single subscription contract.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import 'package:gstore/core/core_flags.dart';
import 'package:gstore/core/rust/core_bootstrap.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;
import 'package:gstore/core/update/app_update_info.dart';
import 'package:gstore/core/update/update_backends.dart';
import 'package:gstore/core/update/update_log.dart';
import 'package:gstore/core/update/update_manager.dart';
import 'package:gstore/core/update/update_report.dart';

export 'package:gstore/core/update/update_backends.dart';
export 'package:gstore/core/update/update_report.dart';

/// Flag-gated update facade.
class UpdateFacade {
  UpdateFacade({UpdateBackend? frb})
      : _frb = frb ?? FrbUpdateBackend(),
        _frbInjected = frb != null {
    // Startup cache restore reads the Rust-owned `update_prefs`, so the first
    // frame can paint the last check result without waiting for a new check.
    _state.cachedStateLoader = _loadCachedState;
  }

  static UpdateFacade instance = UpdateFacade();

  /// Test seam: replaces the core backend.
  @visibleForTesting
  static UpdateBackend? backendOverride;

  /// Test seam: observes/replaces the pre-check inventory refresh.
  ///
  /// Production wiring re-reads installed apps from `PackageManager` via
  /// [CoreBootstrap.refreshInventory]; tests inject a spy so no native library
  /// is required.
  @visibleForTesting
  static Future<void> Function()? refreshInventoryOverride;

  final UpdateBackend _frb;

  /// An injected FRB backend is a test seam; only the default production wiring
  /// enforces the bootstrap/catalog ordering gate.
  final bool _frbInjected;

  /// The shared reactive state holder. The facade mirrors the core result into
  /// it so the update page, the app list, the badge and the agent all read one
  /// subscription surface.
  UpdateManagerService get _state => UpdateManagerService.instance;

  /// The cutover is only legal after the Rust core is authoritative for
  /// `catalog` and the bootstrap has pushed platform facts + inventory.
  void _assertCutoverOrder() {
    if (!CoreFlags.catalog) {
      throw const CoreUpdateException(
        CoreUpdateException.cutoverOrder,
        'update cutover requires catalog authoritative (catalog -> update order)',
      );
    }
    if (!CoreBootstrap.ready) {
      throw const CoreUpdateException(
        CoreUpdateException.factsMissing,
        'CoreBootstrap has not pushed platform facts + inventory',
      );
    }
  }

  Future<CachedUpdateSnapshot?> _loadCachedState() async {
    final backend = backendOverride ?? _frb;
    if (backend is UpdateCachedStateSource) {
      return (backend as UpdateCachedStateSource).cachedState();
    }
    return null;
  }

  UpdateBackend _coreBackend() {
    final override = backendOverride;
    if (override != null) return override;
    if (!_frbInjected) _assertCutoverOrder();
    return _frb;
  }

  // ===== Shared reactive state (same surface for both lanes) =====

  /// 当前共享状态持有者的身份标识（测试注入 fake 状态持有者时用于重订阅）。
  Object get stateIdentity => _state;

  /// 共享状态读写入口（仅供同模块状态投影层使用，调用方仍应走 Facade 方法）。
  List<AppUpdateInfo> get updateList => _state.updateList;

  List<AppUpdateInfo> get updatableApps => _state.updatableApps;

  int get updateCount => _state.updateCount;

  AppUpdateInfo? cachedUpdate(String appId) => _state.getByAppId(appId);

  bool cachedHasUpdate(String appId) => _state.hasUpdate(appId);

  DateTime? get lastCheckedAt => _state.lastCheckedAt;

  bool get isChecking => _state.isChecking;

  List<CheckLogEntry> get checkLog => _state.checkLog;

  UpdateCheckProgress? get currentProgress => _state.currentProgress;

  Stream<List<AppUpdateInfo>> get updateListStream => _state.updateListStream;

  Stream<List<CheckLogEntry>> get checkLogStream => _state.checkLogStream;

  Stream<bool> get isCheckingStream => _state.isCheckingStream;

  Stream<DateTime?> get lastCheckedAtStream => _state.lastCheckedAtStream;

  Stream<List<String>> get checkListStream => _state.checkListStream;

  Stream<int> get checkedCountStream => _state.checkedCountStream;

  Stream<int> get totalCountStream => _state.totalCountStream;

  Stream<String> get checkingAppNameStream => _state.checkingAppNameStream;

  Stream<String?> get checkingIconUrlStream => _state.checkingIconUrlStream;

  Stream<UpdateCheckProgress?> get currentProgressStream =>
      _state.currentProgressStream;

  List<String> get checkList => _state.checkList;

  int get checkedCount => _state.checkedCount;

  int get totalCount => _state.totalCount;

  String get checkingAppName => _state.checkingAppName;

  String? get checkingIconUrl => _state.checkingIconUrl;

  /// Restores the persisted result/log cache into the shared state.
  Future<void> get cacheRestored => _state.cacheRestored;

  void restoreCacheInBackground() => _state.restoreCacheInBackground();

  /// Startup/background lazy check (lock + one-hour window), routed to core.
  Future<void> ensureChecked({bool force = false}) async {
    if (_state.isChecking) return;
    if (!force && _state.updateList.isNotEmpty && await cacheValid()) return;
    await checkUpdates(force: true);
  }

  /// Runs one check on the core lane and mirrors the result.
  ///
  /// Core failures surface as [CoreUpdateException] (typed `CORE_E_*`); the
  /// facade never falls back to a legacy engine.
  ///
  /// [refreshInventory] re-reads the installed apps from `PackageManager` and
  /// pushes a fresh snapshot before the check runs. The core judges updates
  /// against its `installed_app` snapshot (never platform code), so without
  /// this the comparison can use versions captured at startup — an app updated
  /// through the detail page, the download page, the system installer or
  /// another store keeps showing its old version. Pass `true` for a manual
  /// refresh; background checks keep the startup snapshot to stay cheap.
  Future<void> checkUpdates({
    bool force = false,
    bool refreshInventory = false,
    void Function(UpdateCheckProgress progress)? onProgress,
    void Function(CheckLogLevel level, String message)? onLog,
    void Function(List<String> appNames)? onCheckList,
  }) async {
    final backend = _coreBackend();
    if (refreshInventory) {
      // [CoreBootstrap.refreshInventory] is a safe no-op when the bootstrap has
      // not run (tests, non-Android), so no lane guard is needed here.
      final override = refreshInventoryOverride;
      if (override != null) {
        await override();
      } else {
        await CoreBootstrap.refreshInventory();
      }
    }
    _state.beginFacadeCheck();
    try {
      if (backend is UpdateProgressBackend) {
        final progressBackend = backend as UpdateProgressBackend;
        final updates = await progressBackend.checkWithProgress(
          force: force,
          onProgress: _mirrorProgress,
        );
        final report = switch (backend) {
          final UpdateReportSource source => source.lastReport,
          _ => null,
        };
        if (report != null) {
          final derived = deriveCoreCheckLogs(report);
          final keepStreamed = _state.checkLog.isNotEmpty;
          final logs = keepStreamed ? _state.checkLog : derived;
          if (!keepStreamed) {
            for (final entry in derived) {
              onLog?.call(entry.level, entry.text);
            }
          }
          onCheckList?.call(
            <String>[for (final update in report.updates) update.appName],
          );
          _state.adoptFacadeCheck(
            updates: report.updates,
            logs: logs,
            checkedAt: report.checkedAt,
            total: report.total,
            preserveLogs: keepStreamed,
          );
        } else {
          _adopt(updates, onLog: onLog, onCheckList: onCheckList);
        }
        return;
      }

      final updates = await backend.check(force: force);
      final report = switch (backend) {
        final UpdateReportSource source => source.lastReport,
        _ => null,
      };
      if (report != null) {
        final logs = deriveCoreCheckLogs(report);
        for (final entry in logs) {
          onLog?.call(entry.level, entry.text);
        }
        final names = <String>[
          for (final update in report.updates) update.appName,
        ];
        onCheckList?.call(names);
        _state.adoptFacadeCheck(
          updates: report.updates,
          logs: logs,
          checkedAt: report.checkedAt,
          total: report.total,
          checkList: names,
        );
      } else {
        _adopt(updates, onLog: onLog, onCheckList: onCheckList);
      }
    } on CoreUpdateException catch (error) {
      _state.failFacadeCheck(error.toString());
      rethrow;
    } catch (error) {
      final typed = CoreUpdateException.fromRaw(error);
      _state.failFacadeCheck(typed.toString());
      throw typed;
    }
  }

  void _mirrorProgress(rust.UpdateProgressDto event) {
    List<String>? names;
    final rawNames = event.namesJson;
    if (rawNames != null && rawNames.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawNames);
        if (decoded is List) {
          names = decoded.map((value) => value.toString()).toList();
        }
      } catch (_) {
        names = null;
      }
    }
    _state.mirrorFacadeProgress(
      total: event.total.toInt(),
      index: event.index.toInt(),
      appId: event.appId,
      appName: event.appName,
      iconUrl: event.iconUrl,
      logLevel: event.logLevel,
      logText: event.logText,
      checkList: names,
      finished: event.finished,
      isResult: event.isResult,
    );
  }

  void _adopt(
    List<AppUpdateInfo> updates, {
    void Function(CheckLogLevel level, String message)? onLog,
    void Function(List<String> appNames)? onCheckList,
  }) {
    final checkedAt =
        updates.isNotEmpty ? updates.first.checkedAt : DateTime.now();
    final report = CoreCheckReport(
      updates: updates,
      skipped: const <UpdateSkip>[],
      checkedAt: checkedAt,
      total: updates.length,
      usedCache: false,
    );
    final logs = deriveCoreCheckLogs(report);
    for (final entry in logs) {
      onLog?.call(entry.level, entry.text);
    }
    final names = <String>[for (final update in updates) update.appName];
    onCheckList?.call(names);
    _state.adoptFacadeCheck(
      updates: updates,
      logs: logs,
      checkedAt: checkedAt,
      total: updates.length,
      checkList: names,
    );
  }

  // ===== Operations =====

  Future<List<AppUpdateInfo>> check({required bool force}) async =>
      _coreBackend().check(force: force);

  Future<List<AppUpdateInfo>> run() async => _coreBackend().run();

  Future<List<AppUpdateInfo>> list() async => _coreBackend().list();

  Future<AppUpdateInfo?> checkApp(String appId, {String? channelCode}) async =>
      _coreBackend().checkApp(appId, channelCode: channelCode);

  Future<bool> markUpdated(String appId, {String? channelId}) async {
    final result = await _coreBackend().markUpdated(appId);
    if (result) {
      _state.removeFacadeUpdated(appId, channelId: channelId);
    }
    return result;
  }

  Future<bool> hasUpdate(String appId) async => _coreBackend().hasUpdate(appId);

  Future<int> count() async => _coreBackend().count();

  Future<bool> cacheValid() async => _coreBackend().cacheValid();

  /// Persists the preferred APK filename for one channel/app.
  ///
  /// Preference storage is Rust-owned. There is no Dart fallback: a backend
  /// that cannot write the core preference gets a typed [CoreUpdateException]
  /// instead of silently writing SharedPreferences.
  Future<void> setPreferredApk({
    required String channelId,
    required String appId,
    required String fileName,
  }) async {
    await _requirePreferenceBackend().setPreferredApk(
      channelId: channelId,
      appId: appId,
      fileName: fileName,
    );
  }

  /// Removes the preferred APK filename for one channel/app.
  Future<void> clearPreferredApk({
    required String channelId,
    required String appId,
  }) async {
    await _requirePreferenceBackend()
        .clearPreferredApk(channelId: channelId, appId: appId);
  }

  /// Reads the remembered APK filename for one channel/app, if any.
  Future<String?> preferredApkName({
    required String channelId,
    required String appId,
  }) async {
    return _requirePreferenceBackend()
        .preferredApkName(channelId: channelId, appId: appId);
  }

  UpdatePreferenceBackend _requirePreferenceBackend() {
    final backend = _coreBackend();
    if (backend is UpdatePreferenceBackend) {
      return backend as UpdatePreferenceBackend;
    }
    throw const CoreUpdateException(
      CoreUpdateException.generic,
      'update preference storage requires the Rust core backend',
    );
  }

  /// 内存镜像：把用户刚选的 APK 同步为当前 `latestDownload`。
  ///
  /// 不触发网络检测；持久化偏好仍由 [setPreferredApk] 写入 Rust core。
  void adoptPreferredDownload(AppUpdateInfo info) {
    _state.adoptPreferredDownload(info);
  }
}
