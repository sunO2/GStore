import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_service.dart';
import 'package:gstore/core/agent/agent_workspace_service.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeDownloadService implements IDownloadService {
  final Map<int, DownloadTask> tasks = {};
  final Map<int, StreamController<DownloadTask>> watchers = {};
  bool watchCancelled = false;

  @override
  Future<List<DownloadTask>> listTasks() async => const [];

  @override
  Future<void> remove(int id) async {}

  @override
  Future<void> restart(int id) async {}

  @override
  Stream<DownloadTask> watchAll() => const Stream<DownloadTask>.empty();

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
  }) async {
    final task = DownloadTask(
      id: 1,
      appId: appid,
      appName: appName,
      version: version,
      fileName: fileName,
      url: url,
      filePath: saveFileName ?? '/tmp/$fileName',
      total: 100,
      received: 0,
      status: DownloadStatusEnum.queued,
      speedBps: 0,
      etaSec: null,
      error: null,
      segments: null,
      createdAt: DateTime.now(),
      updatedAt: DateTime.now(),
    );
    tasks[1] = task;
    return task;
  }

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
  }) async =>
      throw UnimplementedError();

  @override
  Stream<DownloadTask> watch(int id) {
    return watchers
        .putIfAbsent(
          id,
          () => StreamController<DownloadTask>.broadcast(
            onCancel: () {
              watchCancelled = true;
            },
          ),
        )
        .stream;
  }

  @override
  Future<DownloadTask?> getTask(int id) async => tasks[id];

  void emitProgress(int received) {
    final task = tasks[1]!;
    final updated = task.copyWith(
      received: received,
      status: DownloadStatusEnum.downloading,
      updatedAt: DateTime.now(),
    );
    tasks[1] = updated;
    watchers[1]?.add(updated);
  }

  @override
  Future<void> pause(int id) async {}
  @override
  Future<void> resume(int id) async {}
  @override
  Future<void> cancel(int id) async {}
  @override
  Future<void> retry(int id) async {}
}

Future<void> _waitUntil(bool Function() condition) async {
  for (var i = 0; i < 200 && !condition(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ModuleManager.instance.clear();
    ModuleManager.instance.injectContext(null);
  });

  group('A6.1 dispose / stopGenerating', () {
    test('dispose 完成等待中的工具确认、幂等且不向已销毁 notifier 写入', () async {
      final service = AgentService(ephemeral: true);
      final future = service.runTool('confirmAction', {'question': '确认删除？'});
      await _waitUntil(() => service.debugPendingConfirmationCount == 1);
      expect(service.debugPendingConfirmationCount, 1);

      service.dispose();
      // 幂等：重复 dispose 不抛异常。
      service.dispose();

      final result = await future.timeout(const Duration(seconds: 1));
      expect(result, contains('用户已取消'));
      expect(service.debugPendingConfirmationCount, 0);

      // dispose 后公开操作不再触碰已销毁通知器。
      expect(() => service.restoreConversation([]), returnsNormally);
      expect(() => service.clearConversation(), returnsNormally);
      await service.setFileAccessEnabled(true);
      expect(() => service.resolveConfirmation('missing', '确认'), returnsNormally);
    });

    test('stopGenerating 取消等待中的工具级确认（文件审批），避免永久挂起', () async {
      final tmp = await Directory.systemTemp.createTemp('gstore_agent_stop_');
      addTearDown(() async {
        if (await tmp.exists()) await tmp.delete(recursive: true);
      });
      final workspace = AgentWorkspaceService(
        workspaceRoot: tmp,
        supportRoot: tmp,
      );
      final service = AgentService(
        ephemeral: true,
        workspaceService: workspace,
        enableFileAccess: true,
        interactiveSurface: true,
      );
      addTearDown(service.dispose);
      service.fileAccessEnabled.value = true;

      final future = service.runTool('fileApprove', {
        'action': 'write',
        'path': 'notes/demo.txt',
        'content': 'hello',
      });
      await _waitUntil(() => service.debugPendingConfirmationCount == 1);
      expect(service.debugPendingConfirmationCount, 1,
          reason: 'fileApprove 应处于等待用户确认状态');

      service.stopGenerating();
      final result = await future.timeout(const Duration(seconds: 1));
      expect(result, contains('用户已取消'));
      expect(service.debugPendingConfirmationCount, 0);
    });

    test('dispose 取消下载进度订阅，后续事件不再回调/抛错', () async {
      final fake = _FakeDownloadService();
      ModuleManager.instance.bindByType(IDownloadService, fake);
      addTearDown(() => ModuleManager.instance.unbindByType(IDownloadService));

      final service = AgentService(ephemeral: true);
      final result = await service.runTool('downloadApp', {
        'appId': 'com.example.a',
        'channel': 'github',
        'url': 'https://example.com/a.apk',
        'name': 'App A',
        'version': '1.0.0',
      });
      expect(result, contains('已开始下载'));
      expect(service.debugDownloadWatchSubCount, 1);

      service.dispose();
      service.dispose();
      expect(service.debugDownloadWatchSubCount, 0);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fake.watchCancelled, isTrue,
          reason: 'dispose 后应取消下载 watch 订阅');
      // 订阅取消后继续推事件不得回调或向已销毁 notifier 写入。
      expect(() => fake.emitProgress(50), returnsNormally);
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });

  group('A1.4 _isLocalModel Uri 精确 host 判定', () {
    test('仅 127.0.0.1 / ::1 / localhost 精确 host 判定为本地', () {
      expect(AgentService.debugIsLocalBaseUrl('http://127.0.0.1:11434/v1'),
          isTrue);
      expect(AgentService.debugIsLocalBaseUrl('http://localhost:11434/v1'),
          isTrue);
      expect(AgentService.debugIsLocalBaseUrl('http://LOCALHOST:11434'), isTrue);
      expect(AgentService.debugIsLocalBaseUrl('http://[::1]:11434/v1'), isTrue);

      expect(AgentService.debugIsLocalBaseUrl('https://api.openai.com/v1'),
          isFalse);
      expect(
        AgentService.debugIsLocalBaseUrl('https://evil.example/127.0.0.1'),
        isFalse,
      );
      expect(
        AgentService.debugIsLocalBaseUrl('https://localhost.evil.example/v1'),
        isFalse,
      );
      expect(
        AgentService.debugIsLocalBaseUrl('https://127.0.0.1.evil.example/v1'),
        isFalse,
      );
      expect(
        AgentService.debugIsLocalBaseUrl('https://evil.example/?host=localhost'),
        isFalse,
      );
      expect(
        AgentService.debugIsLocalBaseUrl('http://localhost@evil.example/v1'),
        isFalse,
      );
      expect(AgentService.debugIsLocalBaseUrl('localhost:11434'), isFalse);
    });
  });
}
