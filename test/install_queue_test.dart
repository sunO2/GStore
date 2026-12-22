import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/install/install_facade.dart';
import 'package:gstore/core/install/install_queue.dart';
import 'package:gstore/core/module/module_manager.dart' show ModuleManager;
import 'package:gstore/core/service/install_manager.dart';

/// 可控结果/阻塞的 InstallManager 假件。
class _FakeInstallManager implements InstallManager {
  final List<String> calls = <String>[];

  Future<(InstallOutcome, InstallMethod)> Function(
    String key,
    String path,
    bool force,
  )? onInstallTask;

  Future<(InstallOutcome, InstallMethod)> Function(
    String path,
    bool force,
  )? onInstallApk;

  @override
  Future<(InstallOutcome, InstallMethod)> installTask(
    String moduleTaskId,
    String filePath, {
    bool force = false,
  }) async {
    calls.add('installTask:$moduleTaskId:force=$force');
    final handler = onInstallTask;
    if (handler != null) {
      return handler(moduleTaskId, filePath, force);
    }
    return (InstallOutcome.installed, InstallMethod.shizuku);
  }

  @override
  Future<(InstallOutcome, InstallMethod)> installApk(
    String filePath, {
    bool moduleInstall = false,
    bool force = false,
  }) async {
    calls.add('installApk:$filePath:force=$force');
    final handler = onInstallApk;
    if (handler != null) {
      return handler(filePath, force);
    }
    return (InstallOutcome.launched, InstallMethod.system);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeInstallBackend implements InstallBackend {
  final List<String> calls = <String>[];
  List<InstallStart> pending = <InstallStart>[];
  final Map<String, List<InstallRecord?>> getSequences =
      <String, List<InstallRecord?>>{};
  Object? pendingError;

  @override
  Future<InstallStart> install(String moduleTaskId) async {
    calls.add('install:$moduleTaskId');
    return const InstallStart(
      record: InstallRecord(
        moduleTaskId: 'unused',
        appId: 'app',
        status: 'pending',
      ),
    );
  }

  @override
  Future<List<InstallStart>> pendingRequests() async {
    calls.add('pendingRequests');
    final error = pendingError;
    if (error != null) throw error;
    return pending;
  }

  @override
  Future<InstallResultAck> reportResult(InstallReport report) async =>
      InstallResultAck(
        sessionId: report.sessionId,
        status: report.status,
        changed: true,
      );

  @override
  Future<List<String>> takeEvents() async => const <String>[];

  @override
  Future<InstallRecord?> get(String moduleTaskId) async {
    calls.add('get:$moduleTaskId');
    final sequence = getSequences[moduleTaskId];
    if (sequence == null || sequence.isEmpty) return null;
    if (sequence.length == 1) return sequence.first;
    return sequence.removeAt(0);
  }

  @override
  Future<void> uninstall(String packageName) async {}

  @override
  Future<void> launch(String packageName) async {}
}

InstallRequest _request(String moduleTaskId, {String apkPath = ''}) =>
    InstallRequest(
      moduleTaskId: moduleTaskId,
      sessionId: 'session:$moduleTaskId',
      packageName: 'com.example.app',
      versionName: '1.2.3',
      apkPath: apkPath,
      method: 'platform',
      variant: const InstallVariant(abi: 'arm64-v8a', url: ''),
    );

InstallStart _pendingStart(String moduleTaskId, {String? apkPath}) =>
    InstallStart(
      record: InstallRecord(
        moduleTaskId: moduleTaskId,
        appId: 'com.example.app',
        status: 'pending',
      ),
      request: _request(moduleTaskId, apkPath: apkPath ?? '/tmp/$moduleTaskId.apk'),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeInstallManager manager;
  late _FakeInstallBackend backend;

  setUp(() async {
    InstallManager.resetForTest();
    InstallFacade.resetForTest();
    manager = _FakeInstallManager();
    backend = _FakeInstallBackend();
    ModuleManager.instance.bind<InstallManager>(manager);
    InstallFacade.installBackendForTest(backend);
    InstallManager.installFacadeForTest = null;
    await InstallQueue.instance.resetForTest();
    InstallQueue.pollInterval = const Duration(milliseconds: 5);
    InstallQueue.terminalWaitTimeout = const Duration(milliseconds: 30);
  });

  tearDown(() async {
    ModuleManager.instance.unbind<InstallManager>();
    await InstallQueue.instance.resetForTest();
    InstallManager.resetForTest();
    InstallFacade.resetForTest();
  });

  test('严格串行：前一个未终态时第二个不开始', () async {
    final gate = Completer<(InstallOutcome, InstallMethod)>();
    manager.onInstallTask = (key, path, force) {
      if (key == 'a') return gate.future;
      return Future.value((InstallOutcome.installed, InstallMethod.shizuku));
    };

    final first = InstallQueue.instance.enqueue(
      moduleTaskId: 'a',
      filePath: '/tmp/a.apk',
    );
    final second = InstallQueue.instance.enqueue(
      moduleTaskId: 'b',
      filePath: '/tmp/b.apk',
    );
    await pumpEventQueue();

    expect(manager.calls, <String>['installTask:a:force=false']);
    expect(
      InstallQueue.instance.itemFor(moduleTaskId: 'b')?.status,
      InstallFlowStatus.queued,
      reason: '第二个任务必须保持排队，直到第一个进入终态',
    );

    gate.complete((InstallOutcome.installed, InstallMethod.shizuku));
    await Future.wait(<Future<InstallOutcome?>>[first, second]);
    await InstallQueue.instance.waitUntilIdle();

    expect(manager.calls, <String>[
      'installTask:a:force=false',
      'installTask:b:force=false',
    ]);
  });

  test('同 key 活跃去重并复用同一 Future', () async {
    final gate = Completer<(InstallOutcome, InstallMethod)>();
    manager.onInstallTask = (key, path, force) => gate.future;

    final first = InstallQueue.instance.enqueue(
      moduleTaskId: 'same',
      filePath: '/tmp/same.apk',
    );
    final second = InstallQueue.instance.enqueue(
      moduleTaskId: 'same',
      filePath: '/tmp/other.apk',
    );

    expect(identical(first, second), isTrue,
        reason: '同 key 重复入队必须复用同一个 Future');
    await pumpEventQueue();
    expect(manager.calls, hasLength(1));

    gate.complete((InstallOutcome.installed, InstallMethod.shizuku));
    expect(await first, InstallOutcome.installed);
    expect(await second, InstallOutcome.installed);
    await InstallQueue.instance.waitUntilIdle();
    expect(manager.calls, hasLength(1),
        reason: '同一 key 只允许真正安装一次');
  });

  test('入队/开始/等待/终态均广播 updates', () async {
    final statuses = <InstallFlowStatus>[];
    final sub = InstallQueue.instance.updates.listen(
      (item) => statuses.add(item.status),
    );
    addTearDown(sub.cancel);

    final outcome = await InstallQueue.instance.enqueue(
      moduleTaskId: 'updates',
      filePath: '/tmp/updates.apk',
    );
    await InstallQueue.instance.waitUntilIdle();
    await pumpEventQueue();

    expect(outcome, InstallOutcome.installed);
    expect(
      statuses,
      containsAllInOrder(<InstallFlowStatus>[
        InstallFlowStatus.queued,
        InstallFlowStatus.installing,
        InstallFlowStatus.installed,
      ]),
    );
  });

  test('launched 且 moduleTaskId 非空时等待核心终态后才放行下一个', () async {
    manager.onInstallTask = (key, path, force) {
      if (key == 'a') {
        return Future.value((InstallOutcome.launched, InstallMethod.system));
      }
      return Future.value((InstallOutcome.installed, InstallMethod.shizuku));
    };
    backend.getSequences['a'] = <InstallRecord?>[
      const InstallRecord(
        moduleTaskId: 'a',
        appId: 'com.example.app',
        status: 'pending',
        method: 'platform',
      ),
      const InstallRecord(
        moduleTaskId: 'a',
        appId: 'com.example.app',
        status: 'pending',
        method: 'platform',
      ),
      const InstallRecord(
        moduleTaskId: 'a',
        appId: 'com.example.app',
        status: 'installed',
        method: 'platform',
      ),
    ];

    final first = InstallQueue.instance.enqueue(
      moduleTaskId: 'a',
      filePath: '/tmp/a.apk',
    );
    final second = InstallQueue.instance.enqueue(
      moduleTaskId: 'b',
      filePath: '/tmp/b.apk',
    );
    await pumpEventQueue();
    await Future<void>.delayed(const Duration(milliseconds: 2));

    expect(
      InstallQueue.instance.itemFor(moduleTaskId: 'a')?.status,
      InstallFlowStatus.waitingUser,
    );
    expect(manager.calls, <String>['installTask:a:force=false'],
        reason: '等待系统确认期间必须阻塞队列后续任务');

    expect(await first, InstallOutcome.installed);
    expect(await second, InstallOutcome.installed);
    await InstallQueue.instance.waitUntilIdle();

    final item = InstallQueue.instance.itemFor(moduleTaskId: 'a')!;
    expect(item.status, InstallFlowStatus.installed);
    expect(item.method, 'platform');
    expect(manager.calls, <String>[
      'installTask:a:force=false',
      'installTask:b:force=false',
    ]);
  });

  test('等待用户确认超时 → timeout/failed 并记录错误', () async {
    manager.onInstallTask = (key, path, force) async =>
        (InstallOutcome.launched, InstallMethod.system);
    backend.getSequences['slow'] = <InstallRecord?>[
      const InstallRecord(
        moduleTaskId: 'slow',
        appId: 'com.example.app',
        status: 'pending',
      ),
    ];

    final outcome = await InstallQueue.instance.enqueue(
      moduleTaskId: 'slow',
      filePath: '/tmp/slow.apk',
    );

    expect(outcome, InstallOutcome.failed);
    final item = InstallQueue.instance.itemFor(moduleTaskId: 'slow')!;
    expect(item.status, InstallFlowStatus.timeout);
    expect(item.error, contains('TIMEOUT'));
  });

  test('InstallCoreException 不抛出，记录 error 返回 failed', () async {
    manager.onInstallTask = (key, path, force) async {
      throw const InstallCoreException(
        'CORE_E_INSTALL_NOT_FOUND',
        'no mirrored row',
      );
    };

    final outcome = await InstallQueue.instance.enqueue(
      moduleTaskId: 'core-err',
      filePath: '/tmp/core-err.apk',
    );

    expect(outcome, InstallOutcome.failed);
    final item = InstallQueue.instance.itemFor(moduleTaskId: 'core-err')!;
    expect(item.status, InstallFlowStatus.failed);
    expect(item.error, contains('CORE_E_INSTALL_NOT_FOUND'));
  });

  test('普通异常不抛出，返回 failed', () async {
    manager.onInstallTask = (key, path, force) async {
      throw StateError('boom');
    };

    final outcome = await InstallQueue.instance.enqueue(
      moduleTaskId: 'generic-err',
      filePath: '/tmp/generic-err.apk',
    );

    expect(outcome, InstallOutcome.failed);
    final item = InstallQueue.instance.itemFor(moduleTaskId: 'generic-err')!;
    expect(item.status, InstallFlowStatus.failed);
    expect(item.error, contains('boom'));
  });

  test('moduleTaskId 为空时走 installApk 并使用 filePath 作为 key', () async {
    final outcome = await InstallQueue.instance.enqueue(
      filePath: '/tmp/picked.apk',
      source: InstallQueueSource.manual,
    );
    await InstallQueue.instance.waitUntilIdle();

    expect(outcome, InstallOutcome.launched);
    expect(manager.calls, <String>['installApk:/tmp/picked.apk:force=false']);
    final item = InstallQueue.instance.itemFor(filePath: '/tmp/picked.apk')!;
    expect(item.key, 'file:/tmp/picked.apk');
    expect(item.source, InstallQueueSource.manual);
  });

  test('用户取消/denied 立即结束当前任务并继续下一个，错误透传', () async {
    manager.onInstallTask = (key, path, force) async {
      if (key == 'a') return (InstallOutcome.launched, InstallMethod.system);
      return (InstallOutcome.installed, InstallMethod.shizuku);
    };
    backend.getSequences['a'] = <InstallRecord?>[
      const InstallRecord(
        moduleTaskId: 'a',
        appId: 'com.example.app',
        status: 'pending',
        method: 'package_installer',
      ),
      const InstallRecord(
        moduleTaskId: 'a',
        appId: 'com.example.app',
        status: 'denied',
        method: 'package_installer',
        error: 'CORE_E_INSTALL_USER_REJECTED: aborted by user',
      ),
    ];

    final first = InstallQueue.instance.enqueue(
      moduleTaskId: 'a',
      filePath: '/tmp/a.apk',
    );
    final second = InstallQueue.instance.enqueue(
      moduleTaskId: 'b',
      filePath: '/tmp/b.apk',
    );
    expect(await first, InstallOutcome.failed);
    expect(await second, InstallOutcome.installed);
    await InstallQueue.instance.waitUntilIdle();

    final item = InstallQueue.instance.itemFor(moduleTaskId: 'a')!;
    expect(item.status, InstallFlowStatus.denied);
    expect(item.error, contains('USER_REJECTED'));
    expect(manager.calls, <String>[
      'installTask:a:force=false',
      'installTask:b:force=false',
    ]);
  });

  test('同步失败后从核心记录回填 error 与 denied 状态', () async {
    manager.onInstallTask = (key, path, force) async =>
        (InstallOutcome.failed, InstallMethod.packageInstaller);
    backend.getSequences['sync-fail'] = <InstallRecord?>[
      const InstallRecord(
        moduleTaskId: 'sync-fail',
        appId: 'com.example.app',
        status: 'denied',
        method: 'package_installer',
        error: 'CORE_E_INSTALL_UNKNOWN_SOURCES',
      ),
    ];

    final outcome = await InstallQueue.instance.enqueue(
      moduleTaskId: 'sync-fail',
      filePath: '/tmp/sync-fail.apk',
    );
    await InstallQueue.instance.waitUntilIdle();

    expect(outcome, InstallOutcome.failed);
    final item = InstallQueue.instance.itemFor(moduleTaskId: 'sync-fail')!;
    expect(item.status, InstallFlowStatus.denied);
    expect(item.error, 'CORE_E_INSTALL_UNKNOWN_SOURCES');
  });

  test('recoverPendingOnStartup 将 request != null 的条目重新入队', () async {
    backend.pending = <InstallStart>[
      _pendingStart('r1'),
      const InstallStart(
        record: InstallRecord(
          moduleTaskId: 'settled',
          appId: 'com.example.app',
          status: 'installed',
        ),
      ),
      _pendingStart('r2'),
    ];

    final count = await InstallQueue.instance.recoverPendingOnStartup();
    expect(count, 2);

    await InstallQueue.instance.waitUntilIdle();
    expect(manager.calls, <String>[
      'installTask:r1:force=false',
      'installTask:r2:force=false',
    ]);
    expect(
      InstallQueue.instance.itemFor(moduleTaskId: 'r1')?.source,
      InstallQueueSource.recovery,
    );
    expect(
      InstallQueue.instance.itemFor(moduleTaskId: 'r2')?.source,
      InstallQueueSource.recovery,
    );
  });

  test('recoverPendingOnStartup 异常吞掉并返回 0', () async {
    backend.pendingError = StateError('core unavailable');

    final count = await InstallQueue.instance.recoverPendingOnStartup();

    expect(count, 0);
  });

  test('waitUntilIdle 等待任务终态；resetForTest 清空队列状态', () async {
    final gate = Completer<(InstallOutcome, InstallMethod)>();
    manager.onInstallTask = (key, path, force) async {
      if (key == 'blocked') return gate.future;
      return (InstallOutcome.installed, InstallMethod.shizuku);
    };

    final future = InstallQueue.instance.enqueue(
      moduleTaskId: 'blocked',
      filePath: '/tmp/blocked.apk',
    );
    await pumpEventQueue();

    var idle = false;
    final idleFuture =
        InstallQueue.instance.waitUntilIdle().then((_) => idle = true);
    await pumpEventQueue();
    expect(idle, isFalse, reason: '任务尚未终态，waitUntilIdle 不得提前完成');

    gate.complete((InstallOutcome.installed, InstallMethod.shizuku));
    await future;
    await idleFuture;
    expect(idle, isTrue);
    await InstallQueue.instance.waitUntilIdle();

    await InstallQueue.instance.resetForTest();
    expect(InstallQueue.instance.items, isEmpty);
    expect(InstallQueue.instance.itemFor(moduleTaskId: 'blocked'), isNull);

    // reset 后仍可继续入队（stream controller 未被关闭）。
    final second = await InstallQueue.instance.enqueue(
      moduleTaskId: 'after-reset',
      filePath: '/tmp/after-reset.apk',
    );
    expect(second, InstallOutcome.installed);
  });
}
