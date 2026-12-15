// WS-E P1：LogManager 增量批次/节流、logsStream 兼容、控制台输出开关与脱敏保持。

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/logger/LogManager.dart';

void main() {
  group('LogManager 增量通知与节流', () {
    test('高频写入在节流窗口内合并，且不丢失任何日志', () async {
      final logger = LogManager.instance;
      logger.clear();
      logger.logChangeThrottle = const Duration(milliseconds: 40);
      addTearDown(() {
        logger.logChangeThrottle = const Duration(milliseconds: 16);
        logger.clear();
      });

      final batches = <LogBatch>[];
      final sub = logger.logChanges.listen(batches.add);
      addTearDown(sub.cancel);

      logger.info('batch-1');
      logger.info('batch-2');
      logger.info('batch-3');
      await Future<void>.delayed(const Duration(milliseconds: 120));

      final added =
          batches.expand((b) => b.added).map((e) => e.message).toList();
      expect(added, containsAll(<String>['batch-1', 'batch-2', 'batch-3']));
      expect(logger.logs.map((e) => e.message),
          containsAll(<String>['batch-1', 'batch-2', 'batch-3']));
      expect(batches.length, lessThan(3), reason: '节流窗口内的连续日志应合并，而非每次复制完整列表');
    });

    test('clear 立即发出 cleared 批次，随后日志已清空提示仍可见', () async {
      final logger = LogManager.instance;
      logger.clear();
      addTearDown(logger.clear);

      final batches = <LogBatch>[];
      final sub = logger.logChanges.listen(batches.add);
      addTearDown(sub.cancel);

      logger.info('before-clear');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      logger.clear();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(batches.any((b) => b.cleared), isTrue);
      expect(logger.logs.map((e) => e.message), containsAll(<String>['日志已清空']));
      expect(logger.logs.any((e) => e.message == 'before-clear'), isFalse);
    });

    test('logsStream 兼容：仍推送完整快照且已脱敏', () async {
      final logger = LogManager.instance;
      logger.clear();
      addTearDown(logger.clear);

      final snapshots = <List<LogEntry>>[];
      final sub = logger.logsStream.listen(snapshots.add);
      addTearDown(sub.cancel);

      logger.info('Cookie: sid=SECRET_WS_E');
      await pumpEventQueue();

      expect(snapshots, isNotEmpty);
      expect(snapshots.last.last.message, isNot(contains('SECRET_WS_E')));
      expect(logger.logs.last.message, isNot(contains('SECRET_WS_E')));
    });
  });

  test('release 控制台输出可控：consoleOutputEnabled=false 时不打印', () async {
    final logger = LogManager.instance;
    final original = logger.consoleOutputEnabled;
    addTearDown(() => logger.consoleOutputEnabled = original);

    final printed = <String>[];
    await runZoned(
      () async {
        logger.consoleOutputEnabled = false;
        logger.info('silent-release-log');
        logger.consoleOutputEnabled = true;
        logger.info('loud-debug-log');
        await Future<void>.delayed(Duration.zero);
      },
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ),
    );

    expect(printed.any((l) => l.contains('loud-debug-log')), isTrue);
    expect(printed.any((l) => l.contains('silent-release-log')), isFalse);
  });
}
