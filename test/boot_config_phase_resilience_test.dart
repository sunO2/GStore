// WS-E S5：启动配置阶段单步失败隔离与状态记录回归测试。
//
// 验证每个启动步骤独立 try/catch：任意步骤（含核心就绪/配置初始化/
// 本地库迁移/电池历史采样器/配置迁移）抛异常时后续步骤仍全部执行，
// 且返回的 BootConfigPhaseReport 正确记录成功/失败状态。

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/migration/config_migration_tool.dart';
import 'package:gstore/main.dart' as app;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('所有步骤失败时仍依次尝试全部步骤并记录失败状态', () async {
    final order = <String>[];
    final marks = <String>[];

    final report = await app.runBootConfigPhase(
      seams: app.BootConfigPhaseSeams(
        startCore: () async {
          order.add('core-start');
          throw StateError('simulated core failure');
        },
        migrateConfig: (onProgress) async {
          order.add('migration-start');
          throw StateError('simulated migration failure');
        },
        initializeConfig: () async {
          order.add('config-init');
          throw StateError('simulated config init failure');
        },
        runDeferredMigrations: () async {
          order.add('deferred-migrations');
          throw StateError('simulated deferred migration failure');
        },
        startBatteryHistory: () async {
          order.add('battery-recorder');
          throw StateError('simulated battery failure');
        },
        navigatorReady: () async => false,
      ),
      mark: marks.add,
    );

    expect(order, <String>[
      'core-start',
      'migration-start',
      'config-init',
      'deferred-migrations',
      'battery-recorder',
    ]);
    expect(marks, <String>[
      'core-ready',
      'config-migration',
      'config-init',
      'deferred-migrations',
      'battery-history',
    ]);
    expect(report.steps, hasLength(5));
    expect(report.allSucceeded, isFalse);
    expect(report.degraded, isTrue);
    expect(report.failedSteps, hasLength(5));
    for (final step in app.BootConfigPhaseStep.values) {
      final status = report.statusOf(step);
      expect(status, isNotNull, reason: '每个步骤都必须有状态记录: $step');
      expect(status!.success, isFalse);
      expect(status.error, isNotEmpty);
    }
  });

  test('仅中间步骤失败时其他步骤仍成功且状态精确记录', () async {
    final order = <String>[];

    final report = await app.runBootConfigPhase(
      seams: app.BootConfigPhaseSeams(
        startCore: () async => order.add('core-start'),
        migrateConfig: (onProgress) async {
          order.add('migration-start');
          throw StateError('simulated migration failure');
        },
        initializeConfig: () async => order.add('config-init'),
        runDeferredMigrations: () async => order.add('deferred-migrations'),
        startBatteryHistory: () async => order.add('battery-recorder'),
        navigatorReady: () async => false,
      ),
    );

    expect(order, <String>[
      'core-start',
      'migration-start',
      'config-init',
      'deferred-migrations',
      'battery-recorder',
    ]);
    expect(report.allSucceeded, isFalse);
    expect(report.failedSteps.map((s) => s.step), [
      app.BootConfigPhaseStep.configMigration,
    ]);
    expect(
      report.statusOf(app.BootConfigPhaseStep.coreReady)!.success,
      isTrue,
    );
    expect(
      report.statusOf(app.BootConfigPhaseStep.configInit)!.success,
      isTrue,
    );
    expect(
      report.statusOf(app.BootConfigPhaseStep.deferredMigrations)!.success,
      isTrue,
    );
    expect(
      report.statusOf(app.BootConfigPhaseStep.batteryHistory)!.success,
      isTrue,
    );
  });

  test('迁移报告未完成（非抛出）也记录为失败但后续步骤继续', () async {
    final order = <String>[];
    final report = await app.runBootConfigPhase(
      seams: app.BootConfigPhaseSeams(
        startCore: () async => order.add('core-start'),
        migrateConfig: (onProgress) async {
          order.add('migration');
          return const ConfigMigrationReport(
            coreReady: true,
            errorCode: 'migration_failed',
          );
        },
        initializeConfig: () async => order.add('config-init'),
        runDeferredMigrations: () async => order.add('deferred-migrations'),
        startBatteryHistory: () async => order.add('battery-recorder'),
        navigatorReady: () async => false,
      ),
    );

    expect(order, <String>[
      'core-start',
      'migration',
      'config-init',
      'deferred-migrations',
      'battery-recorder',
    ]);
    expect(
      report.statusOf(app.BootConfigPhaseStep.configMigration)!.success,
      isFalse,
    );
    expect(
      report.statusOf(app.BootConfigPhaseStep.configMigration)!.error,
      contains('migration_failed'),
    );
  });

  test('mark 回调抛异常不会中断后续启动步骤', () async {
    final order = <String>[];
    final report = await app.runBootConfigPhase(
      seams: app.BootConfigPhaseSeams(
        startCore: () async => order.add('core-start'),
        migrateConfig: (onProgress) async {
          order.add('migration');
          return const ConfigMigrationReport(coreReady: true);
        },
        initializeConfig: () async => order.add('config-init'),
        runDeferredMigrations: () async => order.add('deferred-migrations'),
        startBatteryHistory: () async => order.add('battery-recorder'),
        navigatorReady: () async => false,
      ),
      mark: (node) {
        if (node == 'core-ready') {
          throw StateError('simulated mark failure');
        }
      },
    );

    expect(order, <String>[
      'core-start',
      'migration',
      'config-init',
      'deferred-migrations',
      'battery-recorder',
    ]);
    expect(report.allSucceeded, isTrue);
  });

  test('BootConfigPhaseReport.toJson 可观测且不输出 stackTrace', () async {
    final report = await app.runBootConfigPhase(
      seams: app.BootConfigPhaseSeams(
        startCore: () async {},
        migrateConfig: (onProgress) async => const ConfigMigrationReport(
          coreReady: true,
        ),
        initializeConfig: () async => throw StateError('sensitive-failure'),
        runDeferredMigrations: () async {},
        startBatteryHistory: () async {},
        navigatorReady: () async => false,
      ),
    );

    final json = report.toJson();
    expect(json['degraded'], isTrue);
    expect(json['allSucceeded'], isFalse);
    expect(json['failedSteps'], <String>['config-init']);
    final steps = json['steps'] as List<dynamic>;
    expect(steps, hasLength(app.BootConfigPhaseStep.values.length));
    for (final rawStep in steps) {
      final step = rawStep as Map<String, dynamic>;
      expect(step.containsKey('stackTrace'), isFalse,
          reason: '报告摘要不得包含堆栈（避免日志泄漏/膨胀）');
      expect(step['step'], isA<String>());
      expect(step['elapsedMs'], isA<int>());
    }
  });
}
