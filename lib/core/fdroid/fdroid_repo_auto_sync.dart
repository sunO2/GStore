/// F-Droid 源自动同步调度器
///
/// 默认关闭（`fdroid.auto_sync_interval_hours = 0`），仅当用户显式选择
/// 6/12/24 小时间隔后才启动定时器，避免后台自动消耗流量。
///
/// 设计要点：
/// - 单飞（single-flight）：同一时刻最多一次 `loadAllEnabled()`，重复 tick
///   直接返回 false，不会并发下载；
/// - 失败隔离：加载异常只记录日志与 [lastError]，绝不向定时器/页面抛出；
/// - 可测试：loader / clock / timer 工厂均可注入，且提供 [tick] /
///   [triggerNow] 手动触发，无需真实等待。
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/fdroid/FdroidRepoManager.dart';

/// 调度器实际执行加载动作的类型。
typedef FdroidAutoSyncLoader = Future<int> Function();

/// 时钟函数（默认 [DateTime.now]）。
typedef FdroidAutoSyncClock = DateTime Function();

/// 调度器定时器句柄（仅需支持取消）。
class FdroidAutoSyncTimer {
  FdroidAutoSyncTimer(this._onCancel);

  final void Function() _onCancel;

  void cancel() => _onCancel();
}

/// 创建周期定时器的工厂（测试可注入手动触发实现）。
typedef FdroidAutoSyncTimerFactory = FdroidAutoSyncTimer Function(
  Duration duration,
  void Function() tick,
);

FdroidAutoSyncTimer _defaultTimerFactory(
  Duration duration,
  void Function() tick,
) {
  final timer = Timer.periodic(duration, (_) => tick());
  return FdroidAutoSyncTimer(timer.cancel);
}

/// F-Droid 自动同步调度器（全局单例，可单测构造独立实例）。
class FdroidRepoAutoSyncScheduler extends ChangeNotifier {
  FdroidRepoAutoSyncScheduler({
    FdroidAutoSyncLoader? loader,
    FdroidAutoSyncClock? clock,
    FdroidAutoSyncTimerFactory? timerFactory,
  })  : _loader = loader ?? _defaultLoader,
        _clock = clock ?? DateTime.now,
        _timerFactory = timerFactory ?? _defaultTimerFactory;

  /// 全局共享调度器：默认只调用 `FdroidRepoManager.instance.loadAllEnabled()`。
  static final FdroidRepoAutoSyncScheduler instance =
      FdroidRepoAutoSyncScheduler();

  static Future<int> _defaultLoader() =>
      FdroidRepoManager.instance.loadAllEnabled();

  /// 可选的自动同步间隔（小时）；0 = 关闭。
  static const List<int> intervalOptions = <int>[0, 6, 12, 24];

  /// 关闭自动同步的取值。
  static const int off = 0;

  /// 将任意配置值归一化为受支持的间隔（非法值回落为关闭）。
  static int normalizeInterval(int? hours) {
    if (hours == null || hours <= 0) return off;
    return intervalOptions.contains(hours) ? hours : off;
  }

  final FdroidAutoSyncLoader _loader;
  final FdroidAutoSyncClock _clock;
  final FdroidAutoSyncTimerFactory _timerFactory;

  int _intervalHours = off;
  bool _active = false;
  bool _syncing = false;
  DateTime? _lastSyncAt;
  String? _lastError;
  int _syncCount = 0;
  FdroidAutoSyncTimer? _timer;

  /// 当前配置的同步间隔（小时；0 = 关闭）。
  int get intervalHours => _intervalHours;

  /// 是否处于启用状态（页面挂载/显式 start 后为 true）。
  bool get isActive => _active;

  /// 是否已有周期定时器在运行。
  bool get hasTimer => _timer != null;

  /// 是否有同步正在执行（单飞标志）。
  bool get isSyncing => _syncing;

  /// 最近一次成功同步时间。
  DateTime? get lastSyncAt => _lastSyncAt;

  /// 最近一次同步失败的错误文本（成功后清空）。
  String? get lastError => _lastError;

  /// 成功同步次数（便于测试与诊断）。
  int get syncCount => _syncCount;

  /// 配置自动同步间隔（[applyConfig] 的语义化别名）。
  void configure(int intervalHours) => applyConfig(intervalHours);

  /// 应用配置（不改变 active 状态；若正在运行会按新间隔重排定时器）。
  void applyConfig(int intervalHours) {
    final next = normalizeInterval(intervalHours);
    final changed = next != _intervalHours;
    _intervalHours = next;
    if (_active) {
      _rescheduleTimer();
    }
    if (changed) notifyListeners();
  }

  /// 启动调度（间隔为 0 时不创建定时器）。
  void start() {
    final becameActive = !_active;
    _active = true;
    _rescheduleTimer();
    if (becameActive) notifyListeners();
  }

  /// 停止调度并清理定时器。
  void stop() {
    final wasActive = _active;
    _active = false;
    _cancelTimer();
    _timer = null;
    if (wasActive) notifyListeners();
  }

  void _rescheduleTimer() {
    _cancelTimer();
    _timer = null;
    if (!_active || _intervalHours <= 0) return;
    _timer = _timerFactory(Duration(hours: _intervalHours), () {
      unawaited(tick());
    });
  }

  void _cancelTimer() {
    _timer?.cancel();
  }

  /// 定时器触发入口：关闭/未启动/间隔为 0 时直接忽略（不触网）。
  Future<bool> tick() async {
    if (!_active || _intervalHours <= 0) return false;
    return _runOnce();
  }

  /// 手动立即同步（仍受单飞保护）；关闭自动同步时显式调用也允许执行一次。
  Future<bool> triggerNow() => _runOnce();

  Future<bool> _runOnce() async {
    if (_syncing) return false;
    _syncing = true;
    _lastError = null;
    notifyListeners();
    try {
      await _loader();
      _lastSyncAt = _clock();
      _syncCount++;
      return true;
    } catch (error, stackTrace) {
      _lastError = error.toString();
      debugPrint('[FdroidRepoAutoSync] 自动同步失败（已隔离）: $error\n$stackTrace');
      return false;
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// 测试用：归零全部状态并清理定时器。
  @visibleForTesting
  void resetForTest() {
    _cancelTimer();
    _timer = null;
    _intervalHours = off;
    _active = false;
    _syncing = false;
    _lastSyncAt = null;
    _lastError = null;
    _syncCount = 0;
  }
}

/// 自动同步配置读写（`fdroid.auto_sync_interval_hours`）。
class FdroidRepoAutoSyncConfig {
  FdroidRepoAutoSyncConfig._();

  /// 读取配置；未初始化/失败/非法值一律安全回落为关闭（0）。
  static Future<int> readIntervalHours() async {
    try {
      if (!ConfigService.instance.has(ConfigKeys.fdroidAutoSyncIntervalHours)) {
        return FdroidRepoAutoSyncScheduler.off;
      }
      final value = await ConfigService.instance
          .getT<int>(ConfigKeys.fdroidAutoSyncIntervalHours);
      return FdroidRepoAutoSyncScheduler.normalizeInterval(value);
    } catch (error) {
      debugPrint('[FdroidRepoAutoSync] 读取自动同步配置失败（按关闭处理）: $error');
      return FdroidRepoAutoSyncScheduler.off;
    }
  }

  /// 写入配置（失败返回结构化失败结果，不抛异常）。
  static Future<ConfigOpResult> writeIntervalHours(int hours) async {
    final normalized = FdroidRepoAutoSyncScheduler.normalizeInterval(hours);
    if (!ConfigService.instance.has(ConfigKeys.fdroidAutoSyncIntervalHours)) {
      return const ConfigOpResult.failure(
        '自动同步配置项尚未注册',
        key: ConfigKeys.fdroidAutoSyncIntervalHours,
      );
    }
    try {
      return await ConfigService.instance.set(
        ConfigKeys.fdroidAutoSyncIntervalHours,
        normalized,
        source: ConfigChangeSource.user,
      );
    } catch (error) {
      return ConfigOpResult.failure(
        '保存自动同步配置失败: $error',
        key: ConfigKeys.fdroidAutoSyncIntervalHours,
      );
    }
  }
}
