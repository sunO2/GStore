/// Regression tests for the download-page delete/clear actions.
///
/// BUG A (reported): "下载重试 / 下载完成删除 — 更新都不及时，状态更新不对".
///
/// `download_page_providers.dart` used to gate the whole action on the legacy
/// `download` write marker OUTSIDE the `try` (`deleteDownload`,
/// `deleteDownloadsByAppId`, `clearCompleted`, `clearAll`). Once the core owns
/// the `download` domain (armed after any real download), `assertAllowed`
/// throws `LegacyWriteBlocked` *before* the `try`, so the core-backed
/// delete/clear never runs and the list never updates.
///
/// The Dart download kernel + its Floor fallback were then removed entirely:
/// the panel now routes every read/write through the Rust-only
/// `IDownloadService` and never probes the legacy marker. These tests pin that
/// contract: the core-backed delete/clear runs on the service, and a retried
/// terminal task rebuilds the single list-level watch.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/service/legacy_write_guard.dart';
import 'package:gstore/page/download/download_page_providers.dart';

/// Core service double: `listTasks` reads the live in-memory rows and `remove`
/// records the id AND drops the row, so a post-action `loadTasks()` reflects the
/// deletion (exactly how the core-backed list behaves).
///
/// `watchAll()` returns a non-completing broadcast stream and counts how many
/// times it was called (= one core watch poll thread each), so tests can prove
/// the panel keeps a SINGLE list-level subscription and rebuilds it on retry.
/// `watch(id)` is still counted to prove the panel no longer subscribes per task.
class _RecordingDownloadService implements IDownloadService {
  _RecordingDownloadService(this._tasks);

  final List<DownloadTask> _tasks;
  final List<int> removed = <int>[];
  final List<int> cancelled = <int>[];
  final List<int> retried = <int>[];
  Object? cancelError;
  int watchAllCalls = 0;
  final Map<int, int> watchCalls = <int, int>{};
  final Map<int, StreamController<DownloadTask>> _watchers =
      <int, StreamController<DownloadTask>>{};
  StreamController<DownloadTask>? _watchAllController;

  void dispose() {
    for (final controller in _watchers.values) {
      controller.close();
    }
    _watchers.clear();
    _watchAllController?.close();
    _watchAllController = null;
  }

  @override
  Future<List<DownloadTask>> listTasks() async => List<DownloadTask>.of(_tasks);

  @override
  Future<void> remove(int id) async {
    removed.add(id);
    _tasks.removeWhere((t) => t.id == id);
  }

  @override
  Future<void> cancel(int id) async {
    cancelled.add(id);
    final error = cancelError;
    if (error != null) throw error;
  }

  @override
  Future<void> retry(int id) async {
    retried.add(id);
    _replace(id, (t) => t.copyWith(status: DownloadStatusEnum.downloading));
  }

  @override
  Future<void> restart(int id) async {
    _replace(id, (t) => t.copyWith(status: DownloadStatusEnum.downloading));
  }

  @override
  Future<void> pause(int id) async {}

  @override
  Future<void> resume(int id) async {}

  void _replace(int id, DownloadTask Function(DownloadTask) update) {
    final index = _tasks.indexWhere((t) => t.id == id);
    if (index >= 0) _tasks[index] = update(_tasks[index]);
  }

  @override
  Stream<DownloadTask> watch(int id) {
    watchCalls[id] = (watchCalls[id] ?? 0) + 1;
    return _watchers
        .putIfAbsent(id, () => StreamController<DownloadTask>.broadcast())
        .stream;
  }

  @override
  Stream<DownloadTask> watchAll() {
    watchAllCalls++;
    return (_watchAllController ??= StreamController<DownloadTask>.broadcast())
        .stream;
  }

  @override
  Future<DownloadTask?> getTask(int id) async =>
      _tasks.where((t) => t.id == id).firstOrNull;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DownloadTask _task(
  int? id, {
  String appId = 'com.example.app',
  String fileName = 'app.apk',
  DownloadStatusEnum status = DownloadStatusEnum.paused,
  String? filePath,
}) {
  return DownloadTask(
    id: id,
    appId: appId,
    appName: '示例',
    version: '1.0.0',
    fileName: fileName,
    url: 'https://example.test/$fileName',
    filePath: filePath ?? '/tmp/does-not-exist-$id-$fileName',
    total: 100,
    received: status == DownloadStatusEnum.completed ? 100 : 0,
    status: status,
    speedBps: 0,
    etaSec: null,
    error: null,
    segments: null,
    createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
    updatedAt: DateTime.fromMillisecondsSinceEpoch(1000),
  );
}

List<int?> _visibleIds(ProviderContainer container) => container
    .read(downloadManagerProvider)
    .groups
    .expand((group) => group)
    .map((t) => t.id)
    .toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    await ModuleManager.instance.clear();
    LegacyWriteGuard.resetForTest();
  });

  tearDown(() async {
    await ModuleManager.instance.clear();
    LegacyWriteGuard.resetForTest();
  });

  group('armed marker + core service available: the action must run on the core',
      () {
    test('deleteDownload calls service.remove and refreshes the list',
        () async {
      final tasks = <DownloadTask>[_task(1), _task(2, fileName: 'b.apk')];
      final service = _RecordingDownloadService(tasks);
      ModuleManager.instance.bind<IDownloadService>(service);
      // Armed marker: the core owns the `download` domain.
      final probed = <String>[];
      LegacyWriteGuard.probeOverride = (domain) async {
        probed.add(domain);
        return true;
      };

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      expect(_visibleIds(container), containsAll(<int>[1, 2]));

      await notifier.deleteDownload(tasks.first);

      expect(service.removed, <int>[1],
          reason: 'the core-backed delete must call service.remove');
      expect(probed, isEmpty,
          reason: 'the core path must NOT probe the legacy write marker');
      expect(_visibleIds(container), <int>[2],
          reason: 'the refreshed list must no longer show the deleted task');
    });

    test('clearCompleted calls service.remove for completed/failed tasks',
        () async {
      final tasks = <DownloadTask>[
        _task(1, status: DownloadStatusEnum.completed),
        _task(2, fileName: 'b.apk', status: DownloadStatusEnum.failed),
        _task(3, fileName: 'c.apk', status: DownloadStatusEnum.downloading),
      ];
      final service = _RecordingDownloadService(tasks);
      ModuleManager.instance.bind<IDownloadService>(service);
      LegacyWriteGuard.probeOverride = (domain) async => true;

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.clearCompleted();

      expect(service.removed, containsAll(<int>[1, 2]),
          reason: 'completed and failed rows must be removed through the core');
      expect(service.removed, isNot(contains(3)),
          reason: 'an active download must survive clearCompleted');
      expect(_visibleIds(container), <int>[3]);
    });

    testWidgets('clearAll calls service.remove for every task after confirm',
        (tester) async {
      final tasks = <DownloadTask>[
        _task(1, status: DownloadStatusEnum.completed),
        _task(2, fileName: 'b.apk'),
        _task(3, fileName: 'c.apk', status: DownloadStatusEnum.downloading),
      ];
      final service = _RecordingDownloadService(tasks);
      ModuleManager.instance.bind<IDownloadService>(service);
      LegacyWriteGuard.probeOverride = (domain) async => true;

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        home: const Scaffold(body: SizedBox()),
      ));

      // clearAll 删除文件走真实 dart:io：widget 测试的 fake-async 时钟不会推进
      // 真实 I/O，所以整个 clearAll 必须在 runAsync（真实异步区）里跑；弹层仍
      // 由 fake 区 pump/tap 驱动。
      late Future<void> future;
      await tester.runAsync(() async {
        future = notifier.clearAll();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });

      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('取消所有活动下载任务'), findsOneWidget);
      expect(find.textContaining('删除已下载的文件与记录'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, '确认清空'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '确认清空'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await tester.runAsync(() => future);

      expect(service.cancelled, contains(3),
          reason: 'clearAll must cancel active tasks before removing them');
      expect(service.removed, containsAll(<int>[1, 2, 3]),
          reason: 'clearAll must remove every core row after the confirm');
      expect(_visibleIds(container), isEmpty);
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('retry revives a terminal task: the watch must be re-subscribed', () {
    test('retryDownload rebuilds the single list-level watch', () async {
      final tasks = <DownloadTask>[
        _task(1, status: DownloadStatusEnum.failed),
      ];
      final service = _RecordingDownloadService(tasks);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);
      LegacyWriteGuard.probeOverride = (domain) async => true;

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      expect(service.watchAllCalls, 1,
          reason: 'the initial load subscribes the list-level watch once');
      expect(service.watchCalls, isEmpty,
          reason: 'the panel must NOT subscribe per task');

      await notifier.retryDownload(tasks.first);

      expect(service.retried, <int>[1]);
      expect(service.watchAllCalls, 2,
          reason: 'a retried terminal task needs a FRESH subscription: the '
              'core watch emits a terminal row once per subscription and would '
              'otherwise never report the task again. The single list-level '
              'subscription is rebuilt, resetting the terminal latch.');
      expect(service.watchCalls, isEmpty,
          reason: 'the rebuild must stay list-level, never per task');
      expect(_visibleIds(container), <int>[1]);
    });

    test('restartDownload rebuilds the single list-level watch', () async {
      final tasks = <DownloadTask>[
        _task(1, status: DownloadStatusEnum.completed),
      ];
      final service = _RecordingDownloadService(tasks);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);
      LegacyWriteGuard.probeOverride = (domain) async => true;

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      expect(service.watchAllCalls, 1);

      await notifier.restartDownload(tasks.first);

      expect(service.watchAllCalls, 2);
      expect(service.watchCalls, isEmpty);
    });

    test('retryAllFailed reloads and rebuilds the watch exactly once', () async {
      final tasks = <DownloadTask>[
        _task(1, status: DownloadStatusEnum.failed),
        _task(2, fileName: 'b.apk', status: DownloadStatusEnum.failed),
        _task(3, fileName: 'c.apk', status: DownloadStatusEnum.downloading),
      ];
      final service = _RecordingDownloadService(tasks);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);
      LegacyWriteGuard.probeOverride = (domain) async => true;

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      notifier.retryAllFailed();
      await pumpEventQueue();

      expect(service.retried, containsAll(<int>[1, 2]));
      // initial load = 1, one rebuild after the batch = 2 (NOT one per failed id).
      expect(service.watchAllCalls, 2,
          reason: 'a batch retry rebuilds the single watch once, not per task');
      expect(service.watchCalls, isEmpty,
          reason: 'a non-failed task must not be re-subscribed, and nothing is '
              'subscribed per task');
      // The refreshed list shows the revived tasks as downloading.
      expect(
        container
            .read(downloadManagerProvider)
            .groups
            .expand((group) => group)
            .where((t) => t.status == DownloadStatusEnum.downloading)
            .map((t) => t.id),
        containsAll(<int>[1, 2, 3]),
      );
    });
  });

  group('deleteDownload deleteFile option', () {
    Future<Directory> createTempDir() async {
      final dir = await Directory.systemTemp.createTemp('gstore_delete_test_');
      addTearDown(() async {
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      });
      return dir;
    }

    test('deleteFile:false keeps final/temp/part files and removes record',
        () async {
      final dir = await createTempDir();
      final path = '${dir.path}/app.apk';
      final finalFile = File(path)..writeAsStringSync('apk');
      final tempFile = File('$path.temp')..writeAsStringSync('tmp');
      final partFile = File('$path.part0')..writeAsStringSync('part');
      final task = _task(
        10,
        fileName: 'app.apk',
        status: DownloadStatusEnum.completed,
        filePath: path,
      );
      final service = _RecordingDownloadService(<DownloadTask>[task]);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownload(task, deleteFile: false);

      expect(await finalFile.exists(), isTrue,
          reason: '仅删除记录时绝不能删除磁盘上的最终文件');
      expect(await tempFile.exists(), isTrue,
          reason: '仅删除记录时也不应顺手清理 temp 文件');
      expect(await partFile.exists(), isTrue,
          reason: '仅删除记录时不应清理分段 part 文件');
      expect(service.removed, <int>[10]);
      expect(service.cancelled, isEmpty);
      expect(_visibleIds(container), isEmpty);
    });

    test('deleteFile:false still cancels an active task before removing record',
        () async {
      final dir = await createTempDir();
      final path = '${dir.path}/active.apk';
      final finalFile = File(path)..writeAsStringSync('partial');
      final task = _task(
        11,
        fileName: 'active.apk',
        status: DownloadStatusEnum.downloading,
        filePath: path,
      );
      final service = _RecordingDownloadService(<DownloadTask>[task]);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownload(task, deleteFile: false);

      expect(service.cancelled, <int>[11]);
      expect(service.removed, <int>[11]);
      expect(await finalFile.exists(), isTrue);
      expect(_visibleIds(container), isEmpty);
    });

    test('deleteDownload default (deleteFile:true) deletes files and record',
        () async {
      final dir = await createTempDir();
      final path = '${dir.path}/done.apk';
      final finalFile = File(path)..writeAsStringSync('apk');
      final tempFile = File('$path.temp')..writeAsStringSync('tmp');
      final part0 = File('$path.part0')..writeAsStringSync('part0');
      final part1 = File('$path.part1')..writeAsStringSync('part1');
      // 非连续分段文件（跳过 part2）由目录扫描兜底清理
      final part3 = File('$path.part3')..writeAsStringSync('part3');
      final task = _task(
        12,
        fileName: 'done.apk',
        status: DownloadStatusEnum.completed,
        filePath: path,
      );
      final service = _RecordingDownloadService(<DownloadTask>[task]);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownload(task);

      expect(await finalFile.exists(), isFalse);
      expect(await tempFile.exists(), isFalse);
      expect(await part0.exists(), isFalse);
      expect(await part1.exists(), isFalse);
      expect(await part3.exists(), isFalse);
      expect(service.removed, <int>[12]);
      expect(service.cancelled, isEmpty);
      expect(_visibleIds(container), isEmpty);
    });

    test('deleteFile:true cancels an active task and deletes its file', () async {
      final dir = await createTempDir();
      final path = '${dir.path}/active-delete.apk';
      final finalFile = File(path)..writeAsStringSync('partial');
      final task = _task(
        13,
        fileName: 'active-delete.apk',
        status: DownloadStatusEnum.downloading,
        filePath: path,
      );
      final service = _RecordingDownloadService(<DownloadTask>[task]);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await notifier.deleteDownload(task, deleteFile: true);

      expect(service.cancelled, <int>[13]);
      expect(service.removed, <int>[13]);
      expect(await finalFile.exists(), isFalse);
      expect(_visibleIds(container), isEmpty);
    });
  });

  group('cancelDownload feedback', () {
    testWidgets('cancelDownload does not report success when cancel fails',
        (tester) async {
      final task = _task(20, status: DownloadStatusEnum.paused);
      final service = _RecordingDownloadService(<DownloadTask>[task])
        ..cancelError = Exception('cancel failed');
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));

      await notifier.cancelDownload(task);
      await tester.pump();

      expect(service.cancelled, <int>[20]);
      expect(find.text('已取消 示例 的下载'), findsNothing);
      expect(find.text('已取消'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('cancelDownload reports success only after service succeeds',
        (tester) async {
      final task = _task(21, status: DownloadStatusEnum.paused);
      final service = _RecordingDownloadService(<DownloadTask>[task]);
      addTearDown(service.dispose);
      ModuleManager.instance.bind<IDownloadService>(service);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));

      await notifier.cancelDownload(task);
      await tester.pump();

      expect(service.cancelled, <int>[21]);
      expect(find.text('已取消 示例 的下载'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });
  });
}
