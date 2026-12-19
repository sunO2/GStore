import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/download_file_opener.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:gstore/page/download/widgets/download_app_icon.dart';
import 'package:gstore/page/download/widgets/download_detail_sheet.dart';
import 'package:gstore/page/download/widgets/download_file_type_icon.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------------------------------------------------------------------------
// 可注入测试替身：不触碰真实 sqlite / 下载内核 / 平台调用
// ---------------------------------------------------------------------------

class _TestDownloadNotifier extends DownloadManagerNotifier {
  List<List<DownloadTask>> _groups = const [];
  Set<int> _seedMissing = const {};

  final calls = <String>[];
  final deleted = <DownloadTask>[];
  final deleteFileFlags = <bool>[];
  Completer<void>? gate;

  void seed(List<List<DownloadTask>> groups, {Set<int>? missing}) {
    _groups = List.of(groups);
    _seedMissing = missing ?? const {};
  }

  void updateGroups(List<List<DownloadTask>> groups, {Set<int>? missing}) {
    state = state.copyWith(
      latestGroups: List.of(groups),
      groups: List.of(groups),
      missingFileIds: missing ?? state.missingFileIds,
    );
  }

  @override
  DownloadPageState build() {
    return DownloadPageState(
      filter: DownloadFilter.all,
      latestGroups: List.of(_groups),
      groups: List.of(_groups),
      missingFileIds: _seedMissing,
    );
  }

  @override
  Future<void> load() async {}

  Future<void> _record(String action) async {
    calls.add(action);
    final pending = gate;
    if (pending != null) await pending.future;
  }

  @override
  Future<void> pauseDownload(DownloadTask downStatus) => _record('pause');

  @override
  Future<void> resumeDownload(DownloadTask downStatus) => _record('resume');

  @override
  Future<void> retryDownload(DownloadTask downStatus) => _record('retry');

  @override
  Future<void> restartDownload(DownloadTask downStatus) => _record('restart');

  @override
  Future<void> cancelDownload(DownloadTask downStatus) => _record('cancel');

  @override
  Future<void> installApp(DownloadTask downStatus) => _record('install');

  @override
  Future<void> deleteDownload(
    DownloadTask downStatus, {
    bool deleteFile = true,
  }) {
    deleted.add(downStatus);
    deleteFileFlags.add(deleteFile);
    return _record('delete');
  }
}

class _FakeCopyDownloadService implements IDownloadService {
  _FakeCopyDownloadService(this._watchAll);

  final Stream<DownloadTask> _watchAll;

  @override
  Stream<DownloadTask> watchAll() => _watchAll;

  @override
  Future<List<DownloadTask>> listTasks() async => const [];

  @override
  Future<DownloadTask?> getTask(int id) async => null;

  @override
  Stream<DownloadTask> watch(int id) => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

/// 1x1 透明 PNG，用于验证详情头部图片缩略图。
const List<int> _onePixelPng = [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

DownloadTask _task({
  int id = 1,
  DownloadStatusEnum status = DownloadStatusEnum.downloading,
  String appId = 'com.example.app',
  String appName = '测试应用',
  String version = '1.0.0',
  String fileName = 'app.apk',
  String? url,
  String? filePath,
  int total = 1024 * 1024,
  int received = 512 * 1024,
  int speedBps = 0,
  int? etaSec,
  String? error,
  List<SegmentInfo>? segments,
  Map<String, String> headers = const {},
  bool installAfterDownload = false,
  int lastStartedAt = 0,
  DateTime? createdAt,
  DateTime? updatedAt,
  int retries = 0,
  String kind = '',
  String resourceId = '',
  String resourceVersion = '',
  String? expectedSha256,
  String? actualSha256,
  String? failKind,
  String? queueReason,
}) {
  final created = createdAt ?? DateTime(2026, 1, 2, 3, 4);
  return DownloadTask(
    id: id,
    appId: appId,
    appName: appName,
    version: version,
    fileName: fileName,
    url: url ?? 'https://example.com/$fileName',
    filePath: filePath ?? '/storage/emulated/0/Download/$fileName',
    total: total,
    received: received,
    status: status,
    speedBps: speedBps,
    etaSec: etaSec,
    error: error,
    segments: segments,
    headers: headers,
    installAfterDownload: installAfterDownload,
    lastStartedAt: lastStartedAt,
    createdAt: created,
    updatedAt: updatedAt ?? created,
    retries: retries,
    kind: kind,
    resourceId: resourceId,
    resourceVersion: resourceVersion,
    expectedSha256: expectedSha256,
    actualSha256: actualSha256,
    failKind: failKind,
    queueReason: queueReason,
  );
}

Future<void> _pumpSheet(
  WidgetTester tester,
  _TestDownloadNotifier notifier,
  DownloadTask initial, {
  Size viewSize = const Size(800, 2000),
  TextScaler? textScaler,
}) async {
  tester.view.physicalSize = viewSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [downloadManagerProvider.overrideWith(() => notifier)],
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: textScaler == null
                ? media
                : media.copyWith(textScaler: textScaler),
            child: child ?? const SizedBox.shrink(),
          );
        },
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const Key('open_detail'),
                onPressed: () => showDownloadDetailSheet(context, initial),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.tap(find.byKey(const Key('open_detail')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _settleFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  group('状态标签精确化', () {
    const labels = {
      DownloadStatusEnum.queued: '排队中',
      DownloadStatusEnum.connecting: '连接中',
      DownloadStatusEnum.paused: '已暂停',
      DownloadStatusEnum.cancelled: '已取消',
      DownloadStatusEnum.failed: '失败',
      DownloadStatusEnum.completed: '已完成',
    };

    for (final entry in labels.entries) {
      testWidgets('${entry.key.name} → ${entry.value}', (tester) async {
        final notifier = _TestDownloadNotifier();
        final task = _task(
          id: entry.key.index + 1,
          status: entry.key,
          segments: const [],
        );
        notifier.seed([
          [task],
        ]);
        await _pumpSheet(tester, notifier, task);

        expect(find.text(entry.value), findsWidgets);
        // 旧实现会把 paused / cancelled 合并成「等待中」
        expect(find.text('等待中'), findsNothing);
        if (entry.key == DownloadStatusEnum.completed) {
          expect(find.text('下载速度'), findsNothing);
          expect(find.text('剩余时间'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('错误 / 缺失 Banner', () {
    testWidgets('失败 Banner 完整错误 + failKind + 复制', (tester) async {
      final notifier = _TestDownloadNotifier();
      const errorText =
          'Connection reset by peer: full upstream failure detail '
          'that must be shown completely';
      final task = _task(
        id: 10,
        status: DownloadStatusEnum.failed,
        error: errorText,
        failKind: 'network',
        retries: 3,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('下载失败'), findsOneWidget);
      expect(find.text(errorText), findsOneWidget);
      expect(find.textContaining('network'), findsWidgets);
      expect(find.byTooltip('复制错误信息'), findsOneWidget);
      expect(find.text('重试次数'), findsOneWidget);
      expect(find.text('3 次'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('失败但无 error 时展示兜底文案', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 11,
        status: DownloadStatusEnum.failed,
        error: null,
        failKind: null,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('下载失败，未返回错误信息'), findsOneWidget);
      expect(find.byTooltip('复制错误信息'), findsNothing);
      expect(find.text('失败分类'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('缺失文件 Banner + 重新下载', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 12,
        status: DownloadStatusEnum.completed,
        fileName: 'missing.apk',
        segments: const [],
      );
      notifier.seed(
        [
          [task],
        ],
        missing: {task.id!},
      );
      await _pumpSheet(tester, notifier, task);

      expect(find.text('已删除'), findsWidgets);
      expect(find.text('文件已被删除'), findsOneWidget);
      expect(find.textContaining('已不存在'), findsOneWidget);
      expect(find.text('重新下载'), findsOneWidget);
      expect(find.text('安装'), findsNothing);

      await tester.tap(find.text('重新下载'));
      await tester.pump();
      expect(notifier.calls, contains('restart'));
      expect(tester.takeException(), isNull);
    });
  });

  group('动态统计网格', () {
    testWidgets('completed 隐藏速度/剩余时间，展示自动安装/校验信息/时间', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 20,
        status: DownloadStatusEnum.completed,
        total: 2 * 1024 * 1024,
        received: 2 * 1024 * 1024,
        speedBps: 1024 * 1024,
        etaSec: 99,
        installAfterDownload: true,
        url: 'https://api.github.com/repos/x/y/releases/download/v1/app.apk',
        createdAt: DateTime(2026, 2, 3, 4, 5),
        updatedAt: DateTime(2026, 2, 3, 5, 6),
        expectedSha256: 'abc123abc123deadbeef',
        actualSha256: 'abc123abc123deadbeef',
        appId: 'com.example.verify',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('下载速度'), findsNothing);
      expect(find.text('剩余时间'), findsNothing);
      expect(find.text('自动安装'), findsOneWidget);
      expect(find.text('开启'), findsOneWidget);
      expect(find.text('校验信息'), findsOneWidget);
      expect(find.textContaining('校验通过'), findsOneWidget);
      expect(find.textContaining('abc123abc123'), findsOneWidget);
      expect(find.text('完成时间'), findsOneWidget);
      expect(find.text('2026-02-03 05:06'), findsOneWidget);
      expect(find.text('创建时间'), findsOneWidget);
      expect(find.text('2026-02-03 04:05'), findsOneWidget);
      expect(find.text('来源渠道'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);
      expect(find.text('应用标识'), findsOneWidget);
      expect(find.text('com.example.verify'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('queued 展示排队原因/兜底等待调度，不展示速度/已下载', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 21,
        status: DownloadStatusEnum.queued,
        queueReason: '等待 Wi-Fi',
        speedBps: 1024 * 1024,
        etaSec: 10,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('排队原因'), findsOneWidget);
      expect(find.text('等待 Wi-Fi'), findsOneWidget);
      expect(find.text('下载速度'), findsNothing);
      expect(find.text('剩余时间'), findsNothing);
      expect(find.text('已下载'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('queued 无 queueReason 显示兜底「等待调度」', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 22,
        status: DownloadStatusEnum.queued,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('等待调度'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('paused 展示暂停说明与最后开始时间', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 23,
        status: DownloadStatusEnum.paused,
        queueReason: '用户手动暂停',
        lastStartedAt: DateTime(2026, 3, 4, 5, 6).millisecondsSinceEpoch,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('暂停说明'), findsOneWidget);
      expect(find.text('用户手动暂停'), findsOneWidget);
      expect(find.text('最后开始时间'), findsOneWidget);
      expect(find.text('2026-03-04 05:06'), findsOneWidget);
      expect(find.text('下载速度'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('头部降级', () {
    testWidgets('appName 为空回退 fileName；空版本无多余分隔符；total=0 显示大小未知', (
      tester,
    ) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 30,
        status: DownloadStatusEnum.paused,
        appName: '',
        version: '',
        fileName: 'fallback-name.bin',
        total: 0,
        received: 0,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      // 头部标题回退 fileName，文件名行也保留完整文本
      expect(find.text('fallback-name.bin'), findsWidgets);
      expect(find.text('大小未知'), findsWidgets);
      expect(find.text(' · 大小未知'), findsNothing);
      expect(find.textContaining('1.0.0 ·'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('版本非空且 total=0：副标题为「版本 · 大小未知」', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 31,
        status: DownloadStatusEnum.paused,
        version: '2.0',
        total: 0,
        received: 0,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('2.0 · 大小未知'), findsOneWidget);
      expect(find.text('2.0 · 0 B'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('请求头隐私', () {
    testWidgets('默认折叠、数量展示、敏感字段脱敏并可显式显示/隐藏', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 40,
        status: DownloadStatusEnum.paused,
        headers: const {
          'X-Custom': 'value-1',
          'Authorization': 'Bearer top-secret',
          'Cookie': 'sid=abc123',
          'Accept': '*/*',
        },
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('请求头'), findsOneWidget);
      expect(find.text('4 项'), findsOneWidget);
      // 默认折叠：不展示请求头内容
      expect(find.byType(SelectableText), findsNothing);
      expect(find.textContaining('Authorization'), findsNothing);
      expect(find.textContaining('value-1'), findsNothing);

      await tester.tap(find.byKey(const Key('download_detail_headers_toggle')));
      await tester.pump();

      var content = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(content.data, contains('Authorization: ••••••••'));
      expect(content.data, contains('Cookie: ••••••••'));
      expect(content.data, contains('X-Custom: value-1'));
      expect(content.data, isNot(contains('Bearer top-secret')));
      expect(find.text('显示敏感信息'), findsOneWidget);
      expect(find.byTooltip('复制请求头'), findsOneWidget);

      await tester.tap(find.byKey(const Key('download_detail_headers_reveal')));
      await tester.pump();

      content = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(content.data, contains('Authorization: Bearer top-secret'));
      expect(content.data, contains('Cookie: sid=abc123'));
      expect(find.text('隐藏敏感信息'), findsOneWidget);

      await tester.tap(find.byKey(const Key('download_detail_headers_reveal')));
      await tester.pump();

      content = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(content.data, contains('Authorization: ••••••••'));
      expect(content.data, isNot(contains('Bearer top-secret')));
      expect(tester.takeException(), isNull);
    });
  });

  group('存储 / 路径行', () {
    testWidgets('长文本默认 2 行省略，支持展开/收起且全文数据保留', (tester) async {
      final notifier = _TestDownloadNotifier();
      final longUrl =
          'https://example.com/releases/download/v1.0.0/${'very-long-file-name-' * 12}app.apk';
      final task = _task(
        id: 50,
        status: DownloadStatusEnum.paused,
        url: longUrl,
        filePath: '/tmp/a.apk',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      final urlText = find.text(longUrl);
      expect(urlText, findsOneWidget);
      expect(tester.widget<Text>(urlText).maxLines, 2);
      expect(find.text('展开'), findsOneWidget);
      expect(find.byTooltip('复制链接'), findsOneWidget);
      expect(find.byTooltip('复制保存路径'), findsOneWidget);

      await tester.tap(find.text('展开'));
      await tester.pump();
      expect(find.text('收起'), findsOneWidget);
      expect(tester.widget<Text>(find.text(longUrl)).maxLines, isNull);
      expect(find.text(longUrl), findsOneWidget);
      expect(find.byTooltip('复制链接'), findsOneWidget);

      await tester.tap(find.text('收起'));
      await tester.pump();
      expect(find.text('展开'), findsOneWidget);
      expect(tester.widget<Text>(find.text(longUrl)).maxLines, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('路径/链接为空时不显示复制按钮', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 51,
        status: DownloadStatusEnum.paused,
        filePath: '',
        url: '',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('保存路径'), findsOneWidget);
      expect(find.text('下载链接'), findsOneWidget);
      expect(find.byTooltip('复制保存路径'), findsNothing);
      expect(find.byTooltip('复制链接'), findsNothing);
      expect(find.text('—'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  });

  group('操作区', () {
    testWidgets('删除双选项：仅删除记录 → deleteFile=false；删除文件和记录 → true', (
      tester,
    ) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 60,
        status: DownloadStatusEnum.completed,
        fileName: 'delete-me.apk',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      await tester.tap(find.text('删除'));
      await _settleFrames(tester);
      expect(find.text('删除下载'), findsOneWidget);
      expect(find.text('仅删除记录'), findsOneWidget);
      expect(find.text('删除文件和记录'), findsOneWidget);
      expect(find.textContaining('自定义文件夹中的副本不会被删除'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);

      await tester.tap(find.text('仅删除记录'));
      await _settleFrames(tester);
      expect(notifier.deleteFileFlags, [false]);
      expect(find.text('下载详情'), findsNothing);

      // 再次打开，验证第二个选项
      await tester.tap(find.byKey(const Key('open_detail')));
      await _settleFrames(tester);
      await tester.tap(find.text('删除'));
      await _settleFrames(tester);
      await tester.tap(find.text('删除文件和记录'));
      await _settleFrames(tester);
      expect(notifier.deleteFileFlags, [false, true]);
      expect(find.text('下载详情'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('删除弹层取消不触发删除', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 61,
        status: DownloadStatusEnum.paused,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      await tester.tap(find.text('删除'));
      await _settleFrames(tester);
      await tester.tap(find.text('取消'));
      await _settleFrames(tester);
      expect(notifier.deleteFileFlags, isEmpty);
      expect(find.text('下载详情'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('downloading：主操作暂停 + 次操作取消/重新下载', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(id: 62, status: DownloadStatusEnum.downloading);
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('暂停'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
      expect(find.text('重新下载'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);

      await tester.tap(find.text('暂停'));
      await tester.pump();
      await tester.tap(find.text('取消'));
      await tester.pump();
      await tester.tap(find.text('重新下载'));
      await tester.pump();
      expect(notifier.calls, ['pause', 'cancel', 'restart']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('queued：主操作取消排队，不重复展示次操作取消', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(id: 63, status: DownloadStatusEnum.queued);
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('取消排队'), findsOneWidget);
      expect(find.text('取消'), findsNothing);
      await tester.tap(find.text('取消排队'));
      await tester.pump();
      expect(notifier.calls, ['cancel']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('paused：继续', (tester) async {
      final notifier = _TestDownloadNotifier();
      final paused = _task(id: 64, status: DownloadStatusEnum.paused);
      notifier.seed([
        [paused],
      ]);
      await _pumpSheet(tester, notifier, paused);
      expect(find.text('继续'), findsOneWidget);
      await tester.tap(find.text('继续'));
      await tester.pump();
      expect(notifier.calls, ['resume']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed：重试', (tester) async {
      final failedNotifier = _TestDownloadNotifier();
      final failed = _task(
        id: 65,
        status: DownloadStatusEnum.failed,
        segments: const [],
      );
      failedNotifier.seed([
        [failed],
      ]);
      await _pumpSheet(tester, failedNotifier, failed);
      expect(find.text('重试'), findsOneWidget);
      await tester.tap(find.text('重试'));
      await tester.pump();
      expect(failedNotifier.calls, ['retry']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('completed APK（大小写无关）：安装', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 66,
        status: DownloadStatusEnum.completed,
        fileName: 'GAME.APK',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('安装'), findsOneWidget);
      await tester.tap(find.text('安装'));
      await tester.pump();
      expect(notifier.calls, ['install']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('completed 非 APK：打开文件（成功 + 失败提示不支持）', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel('gstore/system_intent');
      final platformCalls = <MethodCall>[];
      var succeed = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        platformCalls.add(call);
        if (call.method == 'openFile') return succeed;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 67,
        status: DownloadStatusEnum.completed,
        fileName: 'report.pdf',
        filePath: '/tmp/report.pdf',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('打开文件'), findsOneWidget);
      await tester.tap(find.text('打开文件'));
      await tester.pump();
      await tester.pump();
      expect(platformCalls, hasLength(1));
      expect(platformCalls.first.method, 'openFile');
      expect((platformCalls.first.arguments as Map)['path'], '/tmp/report.pdf');

      succeed = false;
      await tester.tap(find.text('打开文件'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(platformCalls, hasLength(2));
      expect(find.textContaining('不支持'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('异步 busy：禁用重复点击并展示 loading', (tester) async {
      final notifier = _TestDownloadNotifier();
      final gate = Completer<void>();
      notifier.gate = gate;
      final task = _task(id: 68, status: DownloadStatusEnum.downloading);
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      await tester.tap(find.text('暂停'));
      await tester.pump();
      expect(notifier.calls, ['pause']);
      expect(find.byType(AppLoading), findsOneWidget);

      // busy 期间重复点击不会再次触发
      await tester.tap(find.text('暂停'), warnIfMissed: false);
      await tester.pump();
      expect(notifier.calls, ['pause']);

      gate.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(AppLoading), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('分段进度 Tab', () {
    testWidgets('2 段：段号从 #1 开始、Tooltip/Semantics 完整、保留既有文案与 key', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();

      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 70,
        status: DownloadStatusEnum.downloading,
        total: 8192,
        received: 6144,
        speedBps: 1024 * 1024,
        etaSec: 12,
        segments: const [
          SegmentInfo(index: 0, startByte: 0, endByte: 4095, received: 4096),
          SegmentInfo(index: 1, startByte: 4096, endByte: 8191, received: 2048),
        ],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('环形进度'), findsOneWidget);
      expect(find.text('分段进度'), findsOneWidget);
      expect(find.byKey(const Key('download_detail_ring')), findsOneWidget);
      expect(find.text('已下载'), findsOneWidget);
      expect(find.text('下载速度'), findsOneWidget);
      expect(find.text('1.0 MB/s'), findsWidgets);

      await tester.tap(find.text('分段进度'));
      await _settleFrames(tester);

      expect(find.textContaining('共 2 段'), findsOneWidget);
      expect(find.byKey(const Key('download_detail_segments')), findsOneWidget);
      expect(find.text('颜色越深 = 该段完成度越高'), findsOneWidget);
      expect(find.text('#1'), findsOneWidget);
      expect(find.text('#2'), findsOneWidget);
      expect(find.text('#0'), findsNothing);

      final tooltipMessages = tester
          .widgetList<Tooltip>(find.byType(Tooltip))
          .map((tooltip) => tooltip.message ?? '')
          .toList();
      expect(
        tooltipMessages.any(
          (message) =>
              message.contains('段 #1') &&
              message.contains('字节 0–4095') &&
              message.contains('已下载') &&
              message.contains('/') &&
              message.contains('100%'),
        ),
        isTrue,
      );
      expect(
        tooltipMessages.any(
          (message) => message.contains('段 #2') && message.contains('50%'),
        ),
        isTrue,
      );
      expect(find.bySemanticsLabel(RegExp(r'段 #1')), findsOneWidget);
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });

    testWidgets('0/1 段：隐藏 TabBar 直接展示环形进度', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 71,
        status: DownloadStatusEnum.downloading,
        total: 4096,
        received: 1024,
        segments: const [
          SegmentInfo(index: 0, startByte: 0, endByte: 4095, received: 1024),
        ],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.byType(TabBar), findsNothing);
      expect(find.text('分段进度'), findsNothing);
      expect(find.text('环形进度'), findsNothing);
      expect(find.byKey(const Key('download_detail_ring')), findsOneWidget);
      expect(find.byKey(const Key('download_detail_segments')), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('布局与兜底', () {
    testWidgets('360dp + 大字体：详情、分段 Tab、请求头展开均不溢出', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 80,
        status: DownloadStatusEnum.downloading,
        appName: '一个非常非常长的应用名称用于窄屏与大字体测试',
        version: '2026.12.18-beta',
        fileName:
            'a-very-long-download-file-name-for-narrow-and-large-font.apk',
        url:
            'https://api.github.com/repos/example/repo/releases/download/v1/${'long-name-' * 10}app.apk',
        total: 8192,
        received: 4096,
        speedBps: 1024 * 1024,
        etaSec: 60,
        headers: const {
          'Authorization': 'Bearer a-very-long-secret-token-value',
          'X-Long': 'abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz',
        },
        segments: const [
          SegmentInfo(index: 0, startByte: 0, endByte: 1023, received: 1024),
          SegmentInfo(index: 1, startByte: 1024, endByte: 2047, received: 512),
          SegmentInfo(index: 2, startByte: 2048, endByte: 3071, received: 1024),
          SegmentInfo(index: 3, startByte: 3072, endByte: 4095, received: 0),
          SegmentInfo(index: 4, startByte: 4096, endByte: 5119, received: 0),
          SegmentInfo(index: 5, startByte: 5120, endByte: 6143, received: 0),
          SegmentInfo(index: 6, startByte: 6144, endByte: 7167, received: 0),
          SegmentInfo(index: 7, startByte: 7168, endByte: 8191, received: 0),
        ],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(
        tester,
        notifier,
        task,
        viewSize: const Size(360, 800),
        textScaler: const TextScaler.linear(1.8),
      );

      expect(find.text('下载详情'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('分段进度'));
      await tester.tap(find.text('分段进度'));
      await _settleFrames(tester);
      expect(find.byKey(const Key('download_detail_segments')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('颜色越深 = 该段完成度越高'));
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(
        find.byKey(const Key('download_detail_headers_toggle')),
      );
      await tester.tap(find.byKey(const Key('download_detail_headers_toggle')));
      await _settleFrames(tester);
      await tester.ensureVisible(
        find.byKey(const Key('download_detail_headers_reveal')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('download_detail_headers_reveal')));
      await _settleFrames(tester);
      expect(tester.takeException(), isNull);
    });

    testWidgets('任务从 provider 消失：展示空态「下载任务已删除」+ 关闭，禁用操作', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(id: 90, status: DownloadStatusEnum.downloading);
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      notifier.updateGroups([]);
      await tester.pump();

      expect(find.text('下载任务已删除'), findsOneWidget);
      expect(find.text('关闭'), findsOneWidget);
      // 详情操作区全部不再展示
      expect(find.text('暂停'), findsNothing);
      expect(find.text('删除'), findsNothing);
      expect(find.text('重新下载'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('关闭'));
      await _settleFrames(tester);
      expect(find.text('下载详情'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('文件类型与分享', () {
    testWidgets('通用文件任务头部使用 DownloadFileTypeIcon，补充文件类型/资源标识与校验摘要', (
      tester,
    ) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 100,
        status: DownloadStatusEnum.completed,
        appId: '',
        appName: '',
        kind: 'file',
        version: '',
        fileName: 'report.pdf',
        resourceId: 'res-123',
        expectedSha256: 'aaaaaaaaaaaa1111',
        actualSha256: 'bbbbbbbbbbbb2222',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.byType(DownloadFileTypeIcon), findsOneWidget);
      expect(find.byType(DownloadAppIcon), findsNothing);
      expect(find.byTooltip('文档'), findsOneWidget);
      expect(find.text('文件类型'), findsOneWidget);
      expect(find.text('文档'), findsWidgets);
      expect(find.text('资源标识'), findsOneWidget);
      expect(find.text('res-123'), findsOneWidget);
      expect(find.text('校验信息'), findsOneWidget);
      expect(find.textContaining('校验不一致'), findsOneWidget);
      expect(find.textContaining('期望 SHA-256'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('普通应用任务保持 DownloadAppIcon', (tester) async {
      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 101,
        status: DownloadStatusEnum.completed,
        appId: 'com.example.app',
        kind: 'app',
        fileName: 'app.apk',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.byType(DownloadAppIcon), findsOneWidget);
      expect(find.byType(DownloadFileTypeIcon), findsNothing);
      expect(find.text('文件类型'), findsOneWidget);
      expect(find.text('安装包'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('completed 本地图片详情头部展示缩略图', (tester) async {
      final dir = Directory.systemTemp.createTempSync('gstore_detail_img_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/pic.png')..writeAsBytesSync(_onePixelPng);

      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 102,
        status: DownloadStatusEnum.completed,
        appId: '',
        appName: '',
        kind: 'file',
        fileName: 'pic.png',
        filePath: file.path,
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      final iconFinder = find.byType(DownloadFileTypeIcon);
      expect(iconFinder, findsOneWidget);
      expect(
        find.descendant(of: iconFinder, matching: find.byType(Image)),
        findsOneWidget,
      );
      expect(find.byTooltip('图片'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已完成任务展示分享按钮（含 APK），调用 shareFile 并提示失败', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel(DownloadFileOpener.channelName);
      final calls = <MethodCall>[];
      var succeed = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'shareFile') return succeed;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 103,
        status: DownloadStatusEnum.completed,
        appName: '季度报告',
        fileName: 'report.pdf',
        filePath: '/tmp/report.pdf',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('分享'), findsOneWidget);
      await tester.tap(find.text('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, hasLength(1));
      expect(calls.first.method, 'shareFile');
      final args = calls.first.arguments as Map;
      expect(args['path'], '/tmp/report.pdf');
      expect(args['title'], '季度报告');

      succeed = false;
      await tester.tap(find.text('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(calls, hasLength(2));
      expect(find.textContaining('分享文件失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('已完成 APK 保留安装主操作且可分享', (tester) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      const channel = MethodChannel(DownloadFileOpener.channelName);
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'shareFile') return true;
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final notifier = _TestDownloadNotifier();
      final task = _task(
        id: 104,
        status: DownloadStatusEnum.completed,
        fileName: 'app.apk',
        segments: const [],
      );
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('安装'), findsOneWidget);
      expect(find.text('分享'), findsOneWidget);
      await tester.tap(find.text('分享'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls.map((c) => c.method), contains('shareFile'));
      expect(tester.takeException(), isNull);
    });
  });

  group('自定义文件夹复制状态', () {
    late StreamController<DownloadTask> events;

    setUp(() async {
      events = StreamController<DownloadTask>.broadcast();
      SharedPreferences.setMockInitialValues({});
      await ManualDownloadCopyService.instance.resetForTest();
      ManualDownloadCopyService.copyOverride = null;
    });

    tearDown(() async {
      ManualDownloadCopyService.copyOverride = null;
      await ManualDownloadCopyService.instance.resetForTest();
      if (!events.isClosed) await events.close();
    });

    Future<DownloadTask> startFixture({
      required int taskId,
      required ManualDownloadDestination destination,
      required Future<String?> Function(
        ManualDownloadDestination dest,
        String sourcePath,
        String fileName,
      )
      copy,
    }) async {
      final fakeService = _FakeCopyDownloadService(events.stream);
      ManualDownloadCopyService.copyOverride = copy;
      await ManualDownloadCopyService.instance.track(
        taskId: taskId,
        destination: destination,
        fileName: 'report.pdf',
        sourcePath: '/tmp/report.pdf',
      );
      await ManualDownloadCopyService.instance.start(fakeService);
      return _task(
        id: taskId,
        status: DownloadStatusEnum.completed,
        appId: '',
        appName: '',
        kind: 'file',
        fileName: 'report.pdf',
        filePath: '/tmp/report.pdf',
        segments: const [],
      );
    }

    testWidgets('pending → copying → completed 实时刷新目标与 copiedName', (
      tester,
    ) async {
      const destination = ManualDownloadDestination.saf(
        treeUri: 'content://tree/1',
        label: '我的文档',
      );
      final gate = Completer<String?>();
      final task = await startFixture(
        taskId: 200,
        destination: destination,
        copy: (_, __, ___) => gate.future,
      );
      final notifier = _TestDownloadNotifier();
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      expect(find.text('自定义文件夹副本'), findsOneWidget);
      expect(find.text('等待复制'), findsOneWidget);
      expect(find.text('我的文档'), findsOneWidget);
      expect(find.textContaining('下载完成后会自动复制到所选文件夹'), findsOneWidget);
      expect(find.text('重试复制'), findsNothing);

      events.add(task);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('复制中'), findsOneWidget);

      gate.complete('report (1).pdf');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('已复制'), findsOneWidget);
      expect(find.text('report (1).pdf'), findsOneWidget);
      expect(find.textContaining('不会删除自定义文件夹中的副本'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('failed 展示 error + 重试复制 busy guard，重试成功变更为已复制', (tester) async {
      const destination = ManualDownloadDestination.saf(
        treeUri: 'content://tree/2',
        label: '备份目录',
      );
      var copyCalls = 0;
      final retryGate = Completer<String?>();
      final task = await startFixture(
        taskId: 201,
        destination: destination,
        copy: (_, __, ___) async {
          copyCalls++;
          if (copyCalls == 1) throw Exception('磁盘空间不足');
          return retryGate.future;
        },
      );
      final notifier = _TestDownloadNotifier();
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(tester, notifier, task);

      events.add(task);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('复制失败'), findsOneWidget);
      expect(find.textContaining('磁盘空间不足'), findsOneWidget);
      expect(find.text('重试复制'), findsOneWidget);
      expect(find.textContaining('不会删除自定义文件夹中的副本'), findsOneWidget);

      await tester.tap(find.byKey(const Key('download_detail_copy_retry')));
      // busy 期间重复点击（尚未 rebuild 时）不会再次触发复制
      await tester.tap(
        find.byKey(const Key('download_detail_copy_retry')),
        warnIfMissed: false,
      );
      await tester.pump();
      expect(copyCalls, 2);
      expect(find.text('复制中'), findsOneWidget);

      retryGate.complete('report.pdf');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('已复制'), findsOneWidget);
      expect(find.text('report.pdf'), findsWidgets);
      expect(tester.takeException(), isNull);
    });

    testWidgets('320dp + 大字体：复制状态区与重试按钮不溢出', (tester) async {
      const destination = ManualDownloadDestination.saf(
        treeUri: 'content://tree/3',
        label: '一个非常非常长的自定义文件夹名称用于窄屏测试',
      );
      final task = await startFixture(
        taskId: 202,
        destination: destination,
        copy: (_, __, ___) async => throw Exception('复制失败：目标文件夹不可写或存储空间不足'),
      );
      final notifier = _TestDownloadNotifier();
      notifier.seed([
        [task],
      ]);
      await _pumpSheet(
        tester,
        notifier,
        task,
        viewSize: const Size(320, 800),
        textScaler: const TextScaler.linear(1.8),
      );

      events.add(task);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('复制失败'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
