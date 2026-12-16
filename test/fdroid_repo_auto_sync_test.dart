import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/fdroid/fdroid_repo_auto_sync.dart';

/// 手动定时器：测试无需真实等待，直接触发周期回调。
class _ManualTimer extends FdroidAutoSyncTimer {
  _ManualTimer(this.duration, this.onTick) : super(() {});

  final Duration duration;
  final void Function() onTick;
  bool cancelled = false;

  @override
  void cancel() {
    cancelled = true;
  }

  void fire() {
    if (!cancelled) onTick();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('FdroidRepoAutoSyncScheduler：调度语义', () {
    test('间隔归一化仅接受 off / 6 / 12 / 24', () {
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(null), 0);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(-1), 0);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(0), 0);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(6), 6);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(12), 12);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(24), 24);
      expect(FdroidRepoAutoSyncScheduler.normalizeInterval(5), 0);
    });

    test('默认关闭（off）：不创建定时器，tick 不调用 loader', () async {
      var calls = 0;
      final timers = <_ManualTimer>[];
      final scheduler = FdroidRepoAutoSyncScheduler(
        loader: () async {
          calls++;
          return 1;
        },
        timerFactory: (d, tick) {
          final t = _ManualTimer(d, tick);
          timers.add(t);
          return t;
        },
      )..resetForTest();

      scheduler.start();
      expect(scheduler.intervalHours, 0);
      expect(scheduler.hasTimer, isFalse);
      expect(timers, isEmpty);
      expect(await scheduler.tick(), isFalse);
      expect(calls, 0);
      expect(scheduler.lastSyncAt, isNull);
    });

    test('定时触发：按 6h 间隔创建周期定时器，触发后记录上次同步时间', () async {
      var calls = 0;
      var now = DateTime.utc(2026, 1, 1, 8);
      final timers = <_ManualTimer>[];
      final scheduler = FdroidRepoAutoSyncScheduler(
        loader: () async {
          calls++;
          return 12;
        },
        clock: () => now,
        timerFactory: (d, tick) {
          final t = _ManualTimer(d, tick);
          timers.add(t);
          return t;
        },
      )..resetForTest();

      scheduler.applyConfig(6);
      scheduler.start();
      expect(scheduler.hasTimer, isTrue);
      expect(timers.single.duration, const Duration(hours: 6));

      timers.single.fire();
      await Future<void>.delayed(Duration.zero);

      expect(calls, 1);
      expect(scheduler.syncCount, 1);
      expect(scheduler.lastSyncAt, now);
      expect(scheduler.lastError, isNull);

      // 修改间隔会重排定时器（旧定时器取消、新间隔生效）
      scheduler.applyConfig(12);
      expect(timers.first.cancelled, isTrue);
      expect(timers.last.duration, const Duration(hours: 12));

      scheduler.stop();
      expect(scheduler.hasTimer, isFalse);
      expect(timers.last.cancelled, isTrue);
      expect(scheduler.isActive, isFalse);
    });

    test('单飞：并发 tick / triggerNow 只执行一次 loader', () async {
      final gate = Completer<int>();
      var calls = 0;
      final scheduler = FdroidRepoAutoSyncScheduler(
        loader: () {
          calls++;
          return gate.future;
        },
      )..resetForTest();

      scheduler.applyConfig(6);
      scheduler.start();

      final first = scheduler.tick();
      await Future<void>.delayed(Duration.zero);
      expect(scheduler.isSyncing, isTrue);

      expect(await scheduler.tick(), isFalse);
      expect(await scheduler.triggerNow(), isFalse);
      expect(calls, 1);

      gate.complete(3);
      expect(await first, isTrue);
      expect(scheduler.isSyncing, isFalse);
      expect(scheduler.syncCount, 1);

      scheduler.stop();
    });

    test('失败只记录 lastError，不抛出；下次成功清空错误', () async {
      var fail = true;
      var calls = 0;
      final scheduler = FdroidRepoAutoSyncScheduler(
        loader: () async {
          calls++;
          if (fail) throw StateError('network down');
          return 5;
        },
      )..resetForTest();

      scheduler.applyConfig(6);
      scheduler.start();

      expect(await scheduler.tick(), isFalse);
      expect(calls, 1);
      expect(scheduler.lastError, contains('network down'));
      expect(scheduler.lastSyncAt, isNull);
      expect(scheduler.syncCount, 0);

      fail = false;
      expect(await scheduler.tick(), isTrue);
      expect(calls, 2);
      expect(scheduler.lastError, isNull);
      expect(scheduler.lastSyncAt, isNotNull);
      expect(scheduler.syncCount, 1);

      scheduler.stop();
    });
  });

  group('FdroidRepoAutoSyncConfig：配置读写', () {
    setUp(() async {
      ConfigStore.instance.resetForTest();
      await ConfigStore.instance.initialize(
        storages: <ConfigStorage>[MemoryConfigStorage()],
      );
      ConfigRegistry.registerAll(ConfigService.instance);
      await ConfigService.instance.ensureReady();
    });

    tearDown(() async {
      await ConfigService.instance.resetForTest();
      ConfigStore.instance.resetForTest();
    });

    test('默认关闭，写入 12 小时后可读回；非法值归一化为关闭', () async {
      expect(await FdroidRepoAutoSyncConfig.readIntervalHours(), 0);

      final saved = await FdroidRepoAutoSyncConfig.writeIntervalHours(12);
      expect(saved.success, isTrue, reason: saved.message);
      expect(await FdroidRepoAutoSyncConfig.readIntervalHours(), 12);

      final invalid = await FdroidRepoAutoSyncConfig.writeIntervalHours(7);
      expect(invalid.success, isTrue, reason: invalid.message);
      expect(await FdroidRepoAutoSyncConfig.readIntervalHours(), 0);
    });
  });
}
