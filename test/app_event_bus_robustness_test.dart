// WS-E A5：AppEventBus 去重边界、downlink 异常隔离、dispose 后可重建。

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/event/app_event.dart';
import 'package:gstore/core/logger/LogManager.dart';

void main() {
  setUp(() => AppEventBus.instance.resetGuards());
  tearDown(() => AppEventBus.instance.resetGuards());

  test('状态事件 config A→B→A 在去重窗口内不被丢弃', () async {
    final bus = AppEventBus.instance;
    bus.dedupWindow = const Duration(seconds: 5);
    final got = <Object?>[];
    final sub =
        bus.on(AppEventTypes.configChanged, (e) => got.add(e.data?['value']));

    bus.emit(AppEventTypes.configChanged,
        source: AppEventSource.config,
        data: {'key': 'theme.mode', 'value': 'A'});
    bus.emit(AppEventTypes.configChanged,
        source: AppEventSource.config,
        data: {'key': 'theme.mode', 'value': 'B'});
    bus.emit(AppEventTypes.configChanged,
        source: AppEventSource.config,
        data: {'key': 'theme.mode', 'value': 'A'});
    await Future<void>.delayed(Duration.zero);

    expect(got, ['A', 'B', 'A']);
    expect(bus.droppedDuplicate, 0);
    await sub.cancel();
  });

  test('非状态事件的相同 payload 仍在窗口内去重', () async {
    final bus = AppEventBus.instance;
    bus.dedupWindow = const Duration(seconds: 5);
    final got = <AppEvent>[];
    final sub = bus.on('test.dedup', got.add);

    bus.emit('test.dedup', data: {'k': 1});
    bus.emit('test.dedup', data: {'k': 1});
    await Future<void>.delayed(Duration.zero);

    expect(got, hasLength(1));
    expect(bus.droppedDuplicate, 1);
    await sub.cancel();
  });

  test('downlink sink 抛异常不向发布方冒泡且记录日志', () async {
    final bus = AppEventBus.instance;
    LogManager.instance.clear();
    bus.registerDownlinkSink((_) => throw StateError('sink boom'));
    addTearDown(() => bus.registerDownlinkSink(null));

    expect(
      () => bus.emit('test.dl.fail', downlink: true),
      returnsNormally,
    );
    await Future<void>.delayed(Duration.zero);

    expect(
      LogManager.instance.logs.any(
        (e) => e.message.contains('downlink sink') && e.level == LogLevel.error,
      ),
      isTrue,
    );
  });

  test('dispose 后单例可重建且旧实例发布被忽略', () async {
    final oldBus = AppEventBus.instance;
    oldBus.dispose();
    final newBus = AppEventBus.instance;

    expect(identical(oldBus, newBus), isFalse);

    final got = <AppEvent>[];
    final sub = newBus.on('test.recreate', got.add);
    oldBus.emit('test.recreate');
    newBus.emit('test.recreate');
    await Future<void>.delayed(Duration.zero);

    expect(got, hasLength(1));
    await sub.cancel();
  });
}
