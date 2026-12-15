// WS-E S6：全局错误入口统一记录到 appLog，且不递归/不抛出。

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/logger/LogManager.dart';
import 'package:gstore/main.dart' as app;

class _ThrowingToStringError {
  @override
  String toString() => throw StateError('toString boom');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reportGlobalError 统一写入 appLog.error', () {
    LogManager.instance.clear();
    addTearDown(LogManager.instance.clear);

    app.reportGlobalError(
      StateError('global boom'),
      StackTrace.current,
      source: 'test',
    );

    final entry = LogManager.instance.logs.last;
    expect(entry.level, LogLevel.error);
    expect(entry.message, contains('全局未捕获异常'));
    expect(entry.data?['source'], 'test');
    expect(entry.data?['error'], contains('global boom'));
  });

  test('reportGlobalError 日志自身/toString 异常时不抛出（防递归）', () {
    expect(
      () => app.reportGlobalError(
        _ThrowingToStringError(),
        StackTrace.current,
        source: 'test',
      ),
      returnsNormally,
    );
  });

  test('installGlobalErrorHandlers 接管 FlutterError 与 PlatformDispatcher', () {
    final prevFlutter = FlutterError.onError;
    final prevPlatform = PlatformDispatcher.instance.onError;
    addTearDown(() {
      FlutterError.onError = prevFlutter;
      PlatformDispatcher.instance.onError = prevPlatform;
    });
    LogManager.instance.clear();
    addTearDown(LogManager.instance.clear);

    app.installGlobalErrorHandlers();

    final handled = PlatformDispatcher.instance.onError!(
      StateError('platform boom'),
      StackTrace.current,
    );
    expect(handled, isTrue);

    FlutterError.onError!(FlutterErrorDetails(
      exception: StateError('flutter boom'),
      stack: StackTrace.current,
      library: 'ws-e test',
    ));

    final messages =
        LogManager.instance.logs.map((e) => e.data?['error']).toList();
    expect(messages.any((m) => '$m'.contains('platform boom')), isTrue);
    expect(messages.any((m) => '$m'.contains('flutter boom')), isTrue);
  });
}
