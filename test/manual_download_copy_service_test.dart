import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:shared_preferences/shared_preferences.dart';

const String _pendingKey = 'manual_download_pending_copies_v1';

const ManualDownloadDestination _saf = ManualDownloadDestination.saf(
  treeUri: 'content://tree/primary%3ADownload',
  label: '下载',
);

DownloadTask _task({
  int id = 1,
  DownloadStatusEnum status = DownloadStatusEnum.completed,
  String fileName = 'file.zip',
  String filePath = '/data/files/file.zip',
  String? error,
}) =>
    DownloadTask(
      id: id,
      moduleTaskId: '$id',
      appId: '',
      appName: fileName,
      version: '',
      fileName: fileName,
      url: 'https://example.com/$fileName',
      filePath: filePath,
      total: 100,
      received: status == DownloadStatusEnum.completed ? 100 : 10,
      status: status,
      speedBps: 0,
      etaSec: null,
      error: error,
      segments: null,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1000),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(2000),
    );

class _FakeDownloadService implements IDownloadService {
  final StreamController<DownloadTask> controller =
      StreamController<DownloadTask>.broadcast();
  int watchAllCalls = 0;

  void emit(DownloadTask task) => controller.add(task);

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
  }) =>
      throw UnimplementedError();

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
  }) =>
      throw UnimplementedError();

  @override
  Future<void> pause(int id) async {}

  @override
  Future<void> resume(int id) async {}

  @override
  Future<void> cancel(int id) async {}

  @override
  Future<void> remove(int id) async {}

  @override
  Future<void> retry(int id) async {}

  @override
  Future<void> restart(int id) async {}

  @override
  Future<DownloadTask?> getTask(int id) async => null;

  @override
  Future<List<DownloadTask>> listTasks() async => const <DownloadTask>[];

  @override
  Stream<DownloadTask> watch(int id) => controller.stream.where((t) => t.id == id);

  @override
  Stream<DownloadTask> watchAll() {
    watchAllCalls++;
    return controller.stream;
  }

  Future<void> close() => controller.close();
}

Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ManualDownloadCopyService service;
  late _FakeDownloadService fake;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    service = ManualDownloadCopyService();
    fake = _FakeDownloadService();
    ManualDownloadCopyService.copyOverride = null;
  });

  tearDown(() async {
    await service.resetForTest();
    service.dispose();
    await fake.close();
  });

  test('track ignores non-SAF destination', () async {
    await service.track(
      taskId: 1,
      destination: const ManualDownloadDestination.appDirectory(),
      fileName: 'a.zip',
      sourcePath: '/data/a.zip',
    );
    expect(service.records, isEmpty);
    expect(service.recordFor(1), isNull);
  });

  test('start with no pending records does not subscribe watchAll', () async {
    await service.start(fake);
    await service.start(fake);
    expect(fake.watchAllCalls, 0);
    expect(service.records, isEmpty);
  });

  test('completed event copies once and removes persisted record', () async {
    final calls = <String>[];
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async {
      calls.add('${dest.treeUri}|$sourcePath|$fileName');
      return 'file (1).zip';
    };

    await service.start(fake);
    expect(fake.watchAllCalls, 0);

    await service.track(
      taskId: 1,
      destination: _saf,
      fileName: 'file.zip',
      sourcePath: '/data/files/file.zip',
    );
    expect(fake.watchAllCalls, 1);
    expect(service.recordFor(1)?.status, ManualCopyStatus.pending);

    var notifications = 0;
    service.addListener(() => notifications++);

    fake.emit(_task(id: 1));
    fake.emit(_task(id: 1)); // duplicate completion event
    await _settle();

    expect(calls, <String>[
      'content://tree/primary%3ADownload|/data/files/file.zip|file.zip',
    ]);
    final record = service.recordFor(1)!;
    expect(record.status, ManualCopyStatus.completed);
    expect(record.copiedName, 'file (1).zip');
    expect(record.error, isNull);
    expect(notifications, greaterThan(0));

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_pendingKey), isNull);

    // Completed record stays in memory; tracking again does not overwrite it.
    await service.track(
      taskId: 1,
      destination: _saf,
      fileName: 'other.zip',
      sourcePath: '/data/other.zip',
    );
    expect(service.recordFor(1)?.status, ManualCopyStatus.completed);
    expect(service.recordFor(1)?.copiedName, 'file (1).zip');
  });

  test('loads persisted pending record on start and processes completed seed',
      () async {
    const persisted = ManualCopyRecord(
      taskId: 7,
      destination: _saf,
      fileName: 'old.zip',
      sourcePath: '/data/old.zip',
      status: ManualCopyStatus.pending,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      _pendingKey: jsonEncode(<Object>[persisted.toJson()]),
    });
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async => 'old-copied.zip';

    await service.start(fake);
    await service.start(fake); // idempotent
    expect(fake.watchAllCalls, 1);
    expect(service.recordFor(7)?.status, ManualCopyStatus.pending);

    fake.emit(_task(id: 7, fileName: 'old.zip', filePath: '/data/old.zip'));
    await _settle();

    final record = service.recordFor(7)!;
    expect(record.status, ManualCopyStatus.completed);
    expect(record.copiedName, 'old-copied.zip');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_pendingKey), isNull);
  });

  test('persisted copying record is resumed as pending', () async {
    const persisted = ManualCopyRecord(
      taskId: 8,
      destination: _saf,
      fileName: 'c.zip',
      sourcePath: '/data/c.zip',
      status: ManualCopyStatus.copying,
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      _pendingKey: jsonEncode(<Object>[persisted.toJson()]),
    });
    await service.start(fake);
    expect(service.recordFor(8)?.status, ManualCopyStatus.pending);
    expect(fake.watchAllCalls, 1);
  });

  test('failed/cancelled download marks failed and persists for retry',
      () async {
    var copyCalls = 0;
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async {
      copyCalls++;
      return 'retried.zip';
    };
    await service.start(fake);
    await service.track(
      taskId: 2,
      destination: _saf,
      fileName: 'f.zip',
      sourcePath: '/data/f.zip',
    );
    fake.emit(
      _task(id: 2, status: DownloadStatusEnum.failed, error: 'network down'),
    );
    await _settle();
    expect(copyCalls, 0);
    expect(service.recordFor(2)?.status, ManualCopyStatus.failed);
    expect(service.recordFor(2)?.error, 'network down');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_pendingKey), contains('"taskId":2'));

    final retried = await service.retryCopy(2);
    expect(retried, isTrue);
    expect(copyCalls, 1);
    expect(service.recordFor(2)?.status, ManualCopyStatus.completed);
    expect(service.recordFor(2)?.copiedName, 'retried.zip');
    expect(prefs.getString(_pendingKey), isNull);
  });

  test('cancelled download marks failed', () async {
    await service.start(fake);
    await service.track(
      taskId: 3,
      destination: _saf,
      fileName: 'c.zip',
      sourcePath: '/data/c.zip',
    );
    fake.emit(_task(id: 3, status: DownloadStatusEnum.cancelled));
    await _settle();
    expect(service.recordFor(3)?.status, ManualCopyStatus.failed);
    expect(service.recordFor(3)?.error, '下载已取消');
  });

  test('copy returning null or throwing marks failed and keeps retryable',
      () async {
    await service.start(fake);
    await service.track(
      taskId: 4,
      destination: _saf,
      fileName: 'a.zip',
      sourcePath: '/data/a.zip',
    );
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async => null;
    fake.emit(_task(id: 4));
    await _settle();
    expect(service.recordFor(4)?.status, ManualCopyStatus.failed);
    expect(service.recordFor(4)?.error, isNotNull);

    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async => throw StateError('boom');
    expect(await service.retryCopy(4), isFalse);
    expect(service.recordFor(4)?.status, ManualCopyStatus.failed);
    expect(service.recordFor(4)?.error, contains('boom'));

    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async => 'ok.zip';
    expect(await service.retryCopy(4), isTrue);
    expect(service.recordFor(4)?.copiedName, 'ok.zip');
  });

  test('retryCopy rejects unknown / completed / pending / copying records',
      () async {
    expect(await service.retryCopy(99), isFalse);
    await service.start(fake);
    await service.track(
      taskId: 5,
      destination: _saf,
      fileName: 'p.zip',
      sourcePath: '/data/p.zip',
    );
    expect(await service.retryCopy(5), isFalse); // pending
  });

  test('duplicate completion events during copy do not copy twice', () async {
    final gate = Completer<String?>();
    var calls = 0;
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async {
      calls++;
      return gate.future;
    };
    await service.start(fake);
    await service.track(
      taskId: 6,
      destination: _saf,
      fileName: 'dup.zip',
      sourcePath: '/data/dup.zip',
    );

    fake.emit(_task(id: 6, fileName: 'dup.zip', filePath: '/data/dup.zip'));
    await _settle();
    expect(calls, 1);
    expect(service.recordFor(6)?.status, ManualCopyStatus.copying);
    fake.emit(_task(id: 6, fileName: 'dup.zip', filePath: '/data/dup.zip'));
    await _settle();
    expect(calls, 1);

    gate.complete('dup (1).zip');
    await _settle();
    expect(service.recordFor(6)?.status, ManualCopyStatus.completed);
    expect(service.recordFor(6)?.copiedName, 'dup (1).zip');
  });

  test('uses tracked fileName/sourcePath for completed task copy', () async {
    String? copiedSource;
    String? copiedName;
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async {
      copiedSource = sourcePath;
      copiedName = fileName;
      return fileName;
    };
    await service.start(fake);
    await service.track(
      taskId: 9,
      destination: _saf,
      fileName: 'report.pdf',
      sourcePath: '/record/report.pdf',
    );
    fake.emit(
      _task(id: 9, fileName: 'ignored.apk', filePath: '/actual/ignored.apk'),
    );
    await _settle();
    expect(copiedSource, '/record/report.pdf');
    expect(copiedName, 'report.pdf');
  });

  test('falls back to completed task path when tracked source is empty',
      () async {
    String? copiedSource;
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async {
      copiedSource = sourcePath;
      return fileName;
    };
    await service.start(fake);
    await service.track(
      taskId: 12,
      destination: _saf,
      fileName: 'fb.zip',
      sourcePath: '',
    );
    fake.emit(_task(id: 12, fileName: 'fb.zip', filePath: '/actual/fb.zip'));
    await _settle();
    expect(copiedSource, '/actual/fb.zip');
  });

  test('start with only persisted failed record does not subscribe', () async {
    const persisted = ManualCopyRecord(
      taskId: 10,
      destination: _saf,
      fileName: 'x.zip',
      sourcePath: '/data/x.zip',
      status: ManualCopyStatus.failed,
      error: 'old error',
    );
    SharedPreferences.setMockInitialValues(<String, Object>{
      _pendingKey: jsonEncode(<Object>[persisted.toJson()]),
    });
    await service.start(fake);
    expect(fake.watchAllCalls, 0);
    expect(service.recordFor(10)?.status, ManualCopyStatus.failed);
    expect(service.recordFor(10)?.error, 'old error');
  });

  test('resetForTest clears records, override and persisted state', () async {
    ManualDownloadCopyService.copyOverride =
        (dest, sourcePath, fileName) async => fileName;
    await service.start(fake);
    await service.track(
      taskId: 11,
      destination: _saf,
      fileName: 'x.zip',
      sourcePath: '/data/x.zip',
    );
    expect(service.records, isNotEmpty);
    await service.resetForTest();
    expect(service.records, isEmpty);
    expect(service.recordFor(11), isNull);
    expect(ManualDownloadCopyService.copyOverride, isNull);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(_pendingKey), isNull);
  });
}
