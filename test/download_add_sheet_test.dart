import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/download/core/download_request.dart';
import 'package:gstore/core/download/download_preview_service.dart';
import 'package:gstore/core/download/manual_download_copy_service.dart';
import 'package:gstore/core/download/manual_download_preferences.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/page/download/download_page_providers.dart';
import 'package:gstore/page/download/download_status_utils.dart';
import 'package:gstore/page/download/widgets/download_add_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------------------------------------------------------------------------
// 测试替身
// ---------------------------------------------------------------------------

DownloadTask _task(
  int? id, {
  String appId = '',
  String appName = '',
  String version = '',
  String fileName = 'file.zip',
  String url = 'https://example.com/file.zip',
  String? filePath,
  DownloadStatusEnum status = DownloadStatusEnum.completed,
  String kind = 'file',
}) {
  return DownloadTask(
    id: id,
    appId: appId,
    appName: appName,
    version: version,
    fileName: fileName,
    url: url,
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
    kind: kind,
  );
}

/// Sheet 测试用 notifier：可 seed 当前任务，捕获提交请求，可模拟失败/挂起。
class _SheetTestNotifier extends DownloadManagerNotifier {
  List<List<DownloadTask>> seedGroups = <List<DownloadTask>>[];
  final List<ManualDownloadRequest> requests = <ManualDownloadRequest>[];
  final List<bool> replaceFlags = <bool>[];
  bool returnNull = false;
  Completer<DownloadTask?>? submitGate;

  void seed(List<List<DownloadTask>> groups) {
    seedGroups = groups;
  }

  @override
  DownloadPageState build() {
    return DownloadPageState(
      latestGroups: List<List<DownloadTask>>.of(seedGroups),
      groups: List<List<DownloadTask>>.of(seedGroups),
    );
  }

  @override
  Future<DownloadTask?> addManualDownload(
    ManualDownloadRequest request, {
    bool replaceExisting = false,
  }) async {
    requests.add(request);
    replaceFlags.add(replaceExisting);
    final gate = submitGate;
    if (gate != null) return gate.future;
    if (returnNull) return null;
    return _task(900, fileName: request.fileName, url: request.url);
  }
}

/// Provider 测试用下载服务（实现旧接口 + 同名 startManualDownload 动态分派）。
class _ProviderFakeService implements IDownloadService {
  _ProviderFakeService([Iterable<DownloadTask> tasks = const []])
    : tasks = List<DownloadTask>.of(tasks);

  final List<DownloadTask> tasks;
  final List<ManualDownloadRequest> manualRequests = <ManualDownloadRequest>[];
  int listTasksCalls = 0;
  Object? manualError;
  DownloadTask Function(ManualDownloadRequest request)? manualTaskBuilder;

  // 不是 IDownloadService 接口成员：扩展通过 dynamic 分派到此实例方法。
  Future<DownloadTask> startManualDownload(
    ManualDownloadRequest request,
  ) async {
    manualRequests.add(request);
    final error = manualError;
    if (error != null) throw error;
    final task = manualTaskBuilder != null
        ? manualTaskBuilder!(request)
        : _task(
            500 + manualRequests.length,
            fileName: request.fileName,
            url: request.url,
            status: DownloadStatusEnum.downloading,
          );
    tasks.add(task);
    return task;
  }

  @override
  Future<List<DownloadTask>> listTasks() async {
    listTasksCalls++;
    return List<DownloadTask>.of(tasks);
  }

  @override
  Future<DownloadTask?> getTask(int id) async =>
      tasks.where((task) => task.id == id).firstOrNull;

  @override
  Stream<DownloadTask> watch(int id) => const Stream<DownloadTask>.empty();

  @override
  Stream<DownloadTask> watchAll() => const Stream<DownloadTask>.empty();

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
  }) {
    throw UnimplementedError();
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
  }) {
    throw UnimplementedError();
  }
}

// ---------------------------------------------------------------------------
// 测试工具
// ---------------------------------------------------------------------------

Future<void> _pumpSheet(
  WidgetTester tester, {
  _SheetTestNotifier? notifier,
  String? initialUrl,
  Size size = const Size(420, 860),
  double textScale = 1.0,
}) async {
  final controller = notifier ?? _SheetTestNotifier();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [downloadManagerProvider.overrideWith(() => controller)],
      child: MaterialApp(
        navigatorKey: appNavigatorKey,
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        builder: (context, child) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          );
        },
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                key: const Key('open_add_sheet_button'),
                onPressed: () =>
                    showDownloadAddSheet(context, initialUrl: initialUrl),
                child: const Text('打开添加下载'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open_add_sheet_button')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _enter(WidgetTester tester, String key, String text) async {
  final finder = find.byKey(Key(key));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.enterText(finder, text);
  await tester.pump();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(finder);
  await tester.pump();
}

Future<void> _pumpDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _expandAdvanced(WidgetTester tester) async {
  final finder = find.byKey(const Key('download_advanced_expansion'));
  await tester.ensureVisible(finder);
  await tester.pump();
  await tester.tap(find.text('高级选项'));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _tapSubmit(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('download_add_submit_button')));
  await tester.pump();
}

String _urlFieldText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('download_url_field')))
    .controller!
    .text;

String _fileNameFieldText(WidgetTester tester) => tester
    .widget<TextField>(find.byKey(const Key('download_file_name_field')))
    .controller!
    .text;

Future<void> _dismissOpenDialogs(WidgetTester tester) async {
  // 关闭可能残留的确认/提示弹层，避免影响下一个断言。
  while (find.byType(BottomSheet).evaluate().isNotEmpty) {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DownloadAddSheet.resetTestOverrides();
    DownloadAddSheet.stagingFileExistsOverride = (_) async => false;
    ManualDownloadCopyService.instance.resetForTest();
    await ModuleManager.instance.clear();
  });

  tearDown(() async {
    DownloadAddSheet.resetTestOverrides();
    await ModuleManager.instance.clear();
    await ManualDownloadCopyService.instance.resetForTest();
  });

  group('添加下载表单渲染与基础交互', () {
    testWidgets('打开弹层展示 URL/文件名/保存位置/折叠高级选项，初始 URL 预填并推导文件名', (tester) async {
      await _pumpSheet(
        tester,
        initialUrl: 'https://example.com/files/app-debug.apk',
      );

      expect(find.text('添加下载'), findsOneWidget);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);
      expect(find.byKey(const Key('download_file_name_field')), findsOneWidget);
      expect(find.text('保存位置'), findsOneWidget);
      expect(find.text('应用下载目录'), findsOneWidget);
      expect(find.text('自选文件夹'), findsOneWidget);
      expect(find.text('高级选项'), findsOneWidget);
      expect(find.text('开始下载'), findsOneWidget);

      expect(_urlFieldText(tester), 'https://example.com/files/app-debug.apk');
      expect(_fileNameFieldText(tester), 'app-debug.apk');

      // 输入框支持多行：URL 最多 4 行、文件名最多 2 行；边框采用低对比度主题色。
      final urlField = tester.widget<TextField>(
        find.byKey(const Key('download_url_field')),
      );
      expect(urlField.minLines, 1);
      expect(urlField.maxLines, 4);
      final fileNameField = tester.widget<TextField>(
        find.byKey(const Key('download_file_name_field')),
      );
      expect(fileNameField.minLines, 1);
      expect(fileNameField.maxLines, 2);
      final scheme = Theme.of(
        tester.element(find.byKey(const Key('download_url_field'))),
      ).colorScheme;
      final decoration = urlField.decoration!;
      expect(decoration.filled, isTrue);
      final inputBorderColor = AppBorders.inputBorderColor(
        tester.element(find.byKey(const Key('download_url_field'))),
      );
      final enabledBorder = decoration.enabledBorder as OutlineInputBorder;
      expect(enabledBorder.borderSide.color, inputBorderColor);
      final focusedBorder = decoration.focusedBorder as OutlineInputBorder;
      expect(
        focusedBorder.borderSide.color,
        scheme.primary.withValues(alpha: 0.68),
      );

      // 高级选项默认折叠：请求头按钮不可见。
      expect(find.text('添加请求头'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('输入 URL 自动推导文件名；手动修改后不再覆盖；非法字符提交时清洗', (tester) async {
      final notifier = _SheetTestNotifier();
      await _pumpSheet(tester, notifier: notifier);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/a/b/file.zip',
      );
      expect(_fileNameFieldText(tester), 'file.zip');

      // 手动改文件名后 URL 改变不再覆盖。
      await _enter(tester, 'download_file_name_field', 'my/name?.zip');
      expect(find.textContaining('将保存为：my_name_.zip'), findsOneWidget);
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/other.bin',
      );
      expect(_fileNameFieldText(tester), 'my/name?.zip');

      await _tapSubmit(tester);
      await tester.pumpAndSettle();

      expect(notifier.requests, hasLength(1));
      expect(notifier.requests.single.fileName, 'my_name_.zip');
      expect(find.byKey(const Key('download_url_field')), findsNothing);
      expect(find.text('已添加下载：my_name_.zip'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('空 URL / 非法链接 / HLS 链接提交时展示校验错误且不提交', (tester) async {
      final notifier = _SheetTestNotifier();
      await _pumpSheet(tester, notifier: notifier);

      await _tapSubmit(tester);
      await tester.pump();
      expect(find.text('请输入下载链接'), findsOneWidget);
      expect(find.text('请输入文件名'), findsOneWidget);

      await _enter(tester, 'download_url_field', 'ftp://example.com/file.zip');
      await _tapSubmit(tester);
      await tester.pump();
      expect(find.text('请输入有效的 http/https 下载链接'), findsOneWidget);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/live/playlist.m3u8',
      );
      await _tapSubmit(tester);
      await tester.pump();
      expect(find.text('暂不支持 HLS (m3u8) 流媒体下载'), findsOneWidget);
      expect(notifier.requests, isEmpty);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);
    });

    testWidgets('解析链接：注入预览成功展示最终地址/大小/类型/Range，并更新未手改文件名', (tester) async {
      DownloadAddSheet.previewOverride = (url, headers) async {
        expect(url, 'https://example.com/original.bin');
        return const DownloadPreviewInfo(
          finalUrl: 'https://cdn.example.com/final/renamed.zip',
          suggestedFileName: 'renamed.zip',
          contentLength: 2048,
          contentType: 'application/zip',
          supportsRange: true,
        );
      };
      await _pumpSheet(tester);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/original.bin',
      );
      expect(_fileNameFieldText(tester), 'original.bin');

      await _tapVisible(
        tester,
        find.byKey(const Key('download_preview_button')),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('download_preview_result')), findsOneWidget);
      expect(
        find.text('https://cdn.example.com/final/renamed.zip'),
        findsOneWidget,
      );
      expect(find.text('2.0 KB'), findsOneWidget);
      expect(find.text('application/zip'), findsOneWidget);
      expect(find.text('支持分段'), findsOneWidget);
      expect(_fileNameFieldText(tester), 'renamed.zip');
      expect(tester.takeException(), isNull);
    });

    testWidgets('解析链接：loading 状态、失败 best-effort 提示；手改文件名不被预览覆盖', (
      tester,
    ) async {
      final completer = Completer<DownloadPreviewInfo?>();
      DownloadAddSheet.previewOverride = (url, headers) => completer.future;
      await _pumpSheet(tester);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );
      await _enter(tester, 'download_file_name_field', 'mine.zip');

      await _tapVisible(
        tester,
        find.byKey(const Key('download_preview_button')),
      );
      await tester.pump();
      expect(find.text('解析中…'), findsOneWidget);
      expect(find.byType(AppLoading), findsOneWidget);
      final previewButton = tester.widget<FilledButton>(
        find.byKey(const Key('download_preview_button')),
      );
      expect(previewButton.onPressed, isNull);

      completer.complete(null);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('download_preview_error')), findsOneWidget);
      expect(find.textContaining('无法解析链接信息'), findsOneWidget);
      expect(_fileNameFieldText(tester), 'mine.zip');

      DownloadAddSheet.previewOverride = (url, headers) async =>
          const DownloadPreviewInfo(suggestedFileName: 'suggested.zip');
      await _tapVisible(
        tester,
        find.byKey(const Key('download_preview_button')),
      );
      await tester.pumpAndSettle();
      expect(_fileNameFieldText(tester), 'mine.zip');
      expect(tester.takeException(), isNull);
    });

    testWidgets('粘贴：分享文本提取 URL；空剪贴板提示；cURL 识别填充请求头', (tester) async {
      var clipboard = '推荐下载 https://example.com/a/file.zip。';
      DownloadAddSheet.clipboardReadOverride = () async => clipboard;
      await _pumpSheet(tester);

      await _tapVisible(tester, find.byKey(const Key('download_paste_button')));
      await tester.pump();
      expect(_urlFieldText(tester), 'https://example.com/a/file.zip');
      expect(_fileNameFieldText(tester), 'file.zip');

      clipboard = '';
      await _tapVisible(tester, find.byKey(const Key('download_paste_button')));
      await tester.pump();
      expect(find.textContaining('剪贴板为空'), findsOneWidget);

      clipboard = "curl 'https://example.com/app.apk' -H 'Authorization: Bearer secret' -H 'Referer: https://ref.example.com'";
      await _tapVisible(tester, find.byKey(const Key('download_paste_button')));
      await tester.pump();
      expect(_urlFieldText(tester), 'https://example.com/app.apk');
      expect(_fileNameFieldText(tester), 'app.apk');

      await _expandAdvanced(tester);
      expect(find.byKey(const Key('download_header_name_0')), findsOneWidget);
      expect(find.byKey(const Key('download_header_name_1')), findsOneWidget);
      final name0 = tester
          .widget<TextField>(find.byKey(const Key('download_header_name_0')))
          .controller!
          .text;
      final value0 = tester
          .widget<TextField>(find.byKey(const Key('download_header_value_0')))
          .controller!
          .text;
      expect(name0, 'Authorization');
      expect(value0, 'Bearer secret');
      // 敏感头默认遮蔽
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('download_header_value_0')))
            .obscureText,
        isTrue,
      );
      await _tapVisible(
        tester,
        find.byKey(const Key('download_header_visibility_0')),
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('download_header_value_0')))
            .obscureText,
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('粘贴 cURL 错误（非 GET / 带请求体）展示错误且不填入 URL', (tester) async {
      DownloadAddSheet.clipboardReadOverride = () async =>
          "curl -X POST 'https://example.com/api' -d 'a=1'";
      await _pumpSheet(tester);

      await _tapVisible(tester, find.byKey(const Key('download_paste_button')));
      await tester.pump();
      expect(find.textContaining('仅支持 GET 请求'), findsOneWidget);
      expect(_urlFieldText(tester), isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('导入 cURL 弹层：多行输入并确认后填充 URL 与请求头', (tester) async {
      await _pumpSheet(tester);

      await _tapVisible(
        tester,
        find.byKey(const Key('download_curl_import_button')),
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('导入 cURL'), findsWidgets);
      expect(
        find.byKey(const Key('download_curl_input_field')),
        findsOneWidget,
      );
      final curlField = tester.widget<TextField>(
        find.byKey(const Key('download_curl_input_field')),
      );
      expect(curlField.minLines, 5);
      expect(curlField.maxLines, 10);
      await tester.enterText(
        find.byKey(const Key('download_curl_input_field')),
        "curl 'https://example.com/import.bin' -H 'X-Test: value'",
      );
      await tester.tap(find.byKey(const Key('download_curl_confirm_button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(_urlFieldText(tester), 'https://example.com/import.bin');
      expect(_fileNameFieldText(tester), 'import.bin');

      await _expandAdvanced(tester);
      final headerName = tester
          .widget<TextField>(find.byKey(const Key('download_header_name_0')))
          .controller!
          .text;
      expect(headerName, 'X-Test');
      expect(tester.takeException(), isNull);
    });
  });

  group('保存位置', () {
    testWidgets('切换自选文件夹、注入选择器/取消/清除，并展示复制说明', (tester) async {
      var pickCalls = 0;
      DownloadAddSheet.pickDirectoryOverride = () async {
        pickCalls++;
        return (
          uri: 'content://tree/primary%3ADownload',
          name: 'DownloadFolder',
        );
      };
      await _pumpSheet(tester);

      // 保存位置选中态使用卡片高亮/边框，不再显示圈勾/圆圈指示图标
      expect(find.byIcon(TablerIcons.circle_check), findsNothing);
      expect(find.byIcon(TablerIcons.circle_check_filled), findsNothing);
      expect(find.byIcon(TablerIcons.circle), findsNothing);

      // 默认应用下载目录
      await _tapVisible(
        tester,
        find.byKey(const Key('download_destination_saf')),
      );
      await tester.pump();
      expect(
        find.byKey(const Key('download_pick_folder_button')),
        findsOneWidget,
      );
      expect(find.text('下载完成后自动复制副本到该文件夹，应用内保留用于管理/安装'), findsOneWidget);

      await _tapVisible(
        tester,
        find.byKey(const Key('download_pick_folder_button')),
      );
      await tester.pumpAndSettle();
      expect(pickCalls, 1);
      expect(find.text('DownloadFolder'), findsOneWidget);
      expect(
        find.byKey(const Key('download_clear_folder_button')),
        findsOneWidget,
      );

      await _tapVisible(
        tester,
        find.byKey(const Key('download_clear_folder_button')),
      );
      await tester.pump();
      expect(find.text('DownloadFolder'), findsNothing);
      expect(
        find.byKey(const Key('download_pick_folder_button')),
        findsOneWidget,
      );

      // 取消选择保持未选状态
      DownloadAddSheet.pickDirectoryOverride = () async => null;
      await _tapVisible(
        tester,
        find.byKey(const Key('download_pick_folder_button')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('download_pick_folder_button')),
        findsOneWidget,
      );

      // 未选择文件夹时提交应校验阻止
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );
      await _tapSubmit(tester);
      await tester.pump();
      expect(find.text('请选择保存文件夹'), findsOneWidget);
    });

    testWidgets('初始从偏好加载上次自选文件夹；提交成功后保存所选位置', (tester) async {
      const saved = ManualDownloadDestination.saf(
        treeUri: 'content://tree/saved',
        label: 'SavedFolder',
      );
      await ManualDownloadPreferences.save(saved);
      DownloadAddSheet.pickDirectoryOverride = () async =>
          (uri: 'content://tree/new', name: 'NewFolder');
      final notifier = _SheetTestNotifier();
      await _pumpSheet(tester, notifier: notifier);

      expect(find.text('SavedFolder'), findsOneWidget);
      expect(find.text('自选文件夹'), findsOneWidget);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );
      await _tapSubmit(tester);
      await tester.pumpAndSettle();

      expect(notifier.requests, hasLength(1));
      expect(notifier.requests.single.destination, saved);
      final persisted = await ManualDownloadPreferences.load();
      expect(persisted, saved);
      expect(tester.takeException(), isNull);
    });
  });

  group('高级选项', () {
    testWidgets('自动安装仅 APK 显示且默认关闭，切换为非 APK 重置并隐藏', (tester) async {
      await _pumpSheet(tester);
      await _expandAdvanced(tester);

      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );
      expect(
        find.byKey(const Key('download_auto_install_switch')),
        findsNothing,
      );

      await _enter(tester, 'download_file_name_field', 'app.apk');
      expect(
        find.byKey(const Key('download_auto_install_switch')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const Key('download_auto_install_switch')),
            )
            .value,
        isFalse,
      );

      await _tapVisible(
        tester,
        find.byKey(const Key('download_auto_install_switch')),
      );
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const Key('download_auto_install_switch')),
            )
            .value,
        isTrue,
      );

      await _enter(tester, 'download_file_name_field', 'app.zip');
      expect(
        find.byKey(const Key('download_auto_install_switch')),
        findsNothing,
      );

      await _enter(tester, 'download_file_name_field', 'app.apk');
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const Key('download_auto_install_switch')),
            )
            .value,
        isFalse,
      );
    });

    testWidgets('全部高级字段校验（headers/SHA/优先级），非法输入阻止提交', (tester) async {
      final notifier = _SheetTestNotifier();
      await _pumpSheet(tester, notifier: notifier);
      await _enter(tester, 'download_url_field', 'https://example.com/app.apk');
      await _expandAdvanced(tester);

      // 请求头：保留头 / 非法名 / 非法值
      await _tapVisible(tester, find.byKey(const Key('download_header_add')));
      await _enter(tester, 'download_header_name_0', 'Host');
      await _enter(tester, 'download_header_value_0', 'example.com');
      expect(find.text('不允许覆盖系统保留请求头'), findsOneWidget);
      await _enter(tester, 'download_header_name_0', 'Bad Header');
      expect(find.text('请求头名称包含非法字符'), findsOneWidget);
      await _enter(tester, 'download_header_name_0', 'X-Test');
      // 单行输入框会吞掉换行，直接模拟带换行的非法值触发 onChanged 校验。
      final valueField = tester.widget<TextField>(
        find.byKey(const Key('download_header_value_0')),
      );
      valueField.controller!.text = 'bad\nvalue';
      valueField.onChanged?.call('bad\nvalue');
      await tester.pump();
      expect(find.text('请求头值不能包含换行或控制字符'), findsOneWidget);

      // SHA 非法
      await _enter(tester, 'download_sha256_field', 'abc123');
      expect(find.text('请输入 64 位十六进制 SHA-256'), findsOneWidget);

      // 优先级越界
      await _enter(tester, 'download_priority_field', '-101');
      expect(find.text('优先级需为 -100 到 100 的整数'), findsOneWidget);

      await _tapSubmit(tester);
      await tester.pump();
      expect(notifier.requests, isEmpty);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);

      // 删除非法请求头行
      await _tapVisible(
        tester,
        find.byKey(const Key('download_header_delete_0')),
      );
      await tester.pump();
      expect(find.byKey(const Key('download_header_name_0')), findsNothing);
    });

    testWidgets(
      '高级选项完整提交：headers/SHA/APK 自动安装/priority/connections/conflict/strictDedup/proxy',
      (tester) async {
        final notifier = _SheetTestNotifier();
        await _pumpSheet(tester, notifier: notifier);
        await _enter(
          tester,
          'download_url_field',
          'https://example.com/app.apk',
        );
        await _expandAdvanced(tester);

        await _tapVisible(tester, find.byKey(const Key('download_header_add')));
        await _enter(tester, 'download_header_name_0', 'Referer');
        await _enter(
          tester,
          'download_header_value_0',
          'https://ref.example.com',
        );

        final sha = 'A' * 64;
        await _enter(tester, 'download_sha256_field', sha);
        await _tapVisible(
          tester,
          find.byKey(const Key('download_auto_install_switch')),
        );
        await _enter(tester, 'download_priority_field', '50');

        // 连接数 8
        await _tapVisible(
          tester,
          find.byKey(const Key('download_connections_dropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('8').last);
        await tester.pumpAndSettle();

        // 冲突策略 另存一份
        await _tapVisible(
          tester,
          find.byKey(const Key('download_conflict_dropdown')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('另存一份').last);
        await tester.pumpAndSettle();

        // 严格判重 + 关闭自动代理
        await _tapVisible(
          tester,
          find.byKey(const Key('download_strict_dedup_switch')),
        );
        await _tapVisible(
          tester,
          find.byKey(const Key('download_auto_proxy_switch')),
        );
        await tester.pump();

        await _tapSubmit(tester);
        await tester.pumpAndSettle();

        expect(notifier.requests, hasLength(1));
        final request = notifier.requests.single;
        expect(request.url, 'https://example.com/app.apk');
        expect(request.fileName, 'app.apk');
        expect(request.headers, {'Referer': 'https://ref.example.com'});
        expect(request.expectedSha256, 'a' * 64);
        expect(request.installAfterDownload, isTrue);
        expect(request.priority, 50);
        expect(request.connections, 8);
        expect(request.conflict, 'append');
        expect(request.strictDedup, isTrue);
        expect(request.applyAutoProxy, isFalse);
        expect(request.destination.isSaf, isFalse);
        expect(notifier.replaceFlags.single, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('提交冲突与失败/busy', () {
    testWidgets('同 URL 活动任务：提示正在进行并阻止提交', (tester) async {
      final notifier = _SheetTestNotifier();
      notifier.seed([
        [
          _task(
            1,
            fileName: 'file.zip',
            url: 'https://example.com/file.zip',
            status: DownloadStatusEnum.downloading,
          ),
        ],
      ]);
      await _pumpSheet(tester, notifier: notifier);
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );

      await _tapSubmit(tester);
      await _pumpDialog(tester);
      expect(find.text('已有相同链接任务'), findsOneWidget);
      expect(find.textContaining('已有相同链接任务正在进行'), findsOneWidget);

      await tester.tap(find.text('知道了').last);
      await _pumpDialog(tester);
      expect(notifier.requests, isEmpty);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);
    });

    testWidgets('同 URL 非活动记录：取消返回表单，确认后 replaceExisting=true', (tester) async {
      final notifier = _SheetTestNotifier();
      notifier.seed([
        [
          _task(
            2,
            fileName: 'file.zip',
            url: 'https://example.com/file.zip',
            status: DownloadStatusEnum.completed,
          ),
        ],
      ]);
      await _pumpSheet(tester, notifier: notifier);
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );

      await _tapSubmit(tester);
      await _pumpDialog(tester);
      expect(find.text('已有下载记录'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消').last);
      await _pumpDialog(tester);
      expect(notifier.requests, isEmpty);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);

      // 再次提交并确认覆盖重下
      await _tapSubmit(tester);
      await _pumpDialog(tester);
      await tester.tap(find.widgetWithText(FilledButton, '覆盖重下').last);
      await _pumpDialog(tester);
      expect(notifier.requests, hasLength(1));
      expect(notifier.replaceFlags.single, isTrue);
      expect(notifier.requests.single.conflict, 'keep');
    });

    testWidgets('staging 同名文件已存在：取消返回表单，确认后 conflict=replace', (tester) async {
      DownloadAddSheet.stagingFileExistsOverride = (fileName) async =>
          fileName == 'file.zip';
      final notifier = _SheetTestNotifier();
      await _pumpSheet(tester, notifier: notifier);
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );

      await _tapSubmit(tester);
      await _pumpDialog(tester);
      expect(find.text('文件已存在'), findsOneWidget);
      expect(find.textContaining('file.zip'), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, '取消').last);
      await _pumpDialog(tester);
      expect(notifier.requests, isEmpty);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);

      await _tapSubmit(tester);
      await _pumpDialog(tester);
      await tester.tap(find.widgetWithText(FilledButton, '覆盖').last);
      await _pumpDialog(tester);
      expect(notifier.requests, hasLength(1));
      expect(notifier.requests.single.conflict, 'replace');
      expect(notifier.replaceFlags.single, isFalse);
    });

    testWidgets('提交 busy：提交按钮禁用并显示 loading；返回失败保持表单并提示', (tester) async {
      final notifier = _SheetTestNotifier();
      final gate = Completer<DownloadTask?>();
      notifier.submitGate = gate;
      await _pumpSheet(tester, notifier: notifier);
      await _enter(
        tester,
        'download_url_field',
        'https://example.com/file.zip',
      );

      await _tapSubmit(tester);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('download_add_submit_button')),
            )
            .onPressed,
        isNull,
      );
      expect(find.byType(AppLoading), findsOneWidget);

      gate.complete(null);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);
      expect(find.byKey(const Key('download_submit_error')), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('download_add_submit_button')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('窄屏与大字体', () {
    testWidgets('320dp + 2x 字体：表单与展开高级选项不溢出', (tester) async {
      await _pumpSheet(tester, size: const Size(320, 640), textScale: 2.0);
      expect(find.byKey(const Key('download_url_field')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await _expandAdvanced(tester);
      await _enter(tester, 'download_url_field', 'https://example.com/app.apk');
      await _tapVisible(tester, find.byKey(const Key('download_header_add')));
      await _enter(tester, 'download_header_name_0', 'Authorization');
      await _enter(tester, 'download_header_value_0', 'Bearer token-value');
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('Provider: addManualDownload 与复制服务启动', () {
    testWidgets('addManualDownload 调 service.startManualDownload、切全部筛选并强制刷新', (
      tester,
    ) async {
      final service = _ProviderFakeService([
        _task(1, url: 'https://example.com/old.zip'),
      ]);
      ModuleManager.instance.bind<IDownloadService>(service);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();
      notifier.setFilter(DownloadFilter.completed);

      final request = ManualDownloadRequest(
        url: 'https://example.com/new.zip',
        fileName: 'new.zip',
        headers: const {'Referer': 'https://ref.example.com'},
        expectedSha256: 'b' * 64,
        installAfterDownload: true,
        destination: const ManualDownloadDestination.saf(
          treeUri: 'content://tree/out',
          label: 'Out',
        ),
        priority: 10,
        connections: 4,
        conflict: 'append',
        strictDedup: true,
        applyAutoProxy: false,
      );
      final beforeCalls = service.listTasksCalls;
      final result = await notifier.addManualDownload(request);

      expect(result, isNotNull);
      expect(service.manualRequests.single, request);
      expect(service.listTasksCalls, greaterThan(beforeCalls));
      final state = container.read(downloadManagerProvider);
      expect(state.filter, DownloadFilter.all);
      final visible = state.groups.expand((g) => g).toList();
      expect(visible.any((t) => t.fileName == 'new.zip'), isTrue);
    });

    testWidgets('replaceExisting=true 时强制 conflict=replace 并返回任务', (
      tester,
    ) async {
      final service = _ProviderFakeService([_task(1)]);
      ModuleManager.instance.bind<IDownloadService>(service);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      const request = ManualDownloadRequest(
        url: 'https://example.com/file.zip',
        fileName: 'file.zip',
        conflict: 'keep',
      );
      final task = await notifier.addManualDownload(
        request,
        replaceExisting: true,
      );

      expect(task, isNotNull);
      expect(service.manualRequests.single.conflict, 'replace');
      expect(
        container.read(downloadManagerProvider).filter,
        DownloadFilter.all,
      );
    });

    testWidgets('service 失败时返回 null 并提示错误，不更新列表', (tester) async {
      final service = _ProviderFakeService([_task(1)])
        ..manualError = Exception('network boom');
      ModuleManager.instance.bind<IDownloadService>(service);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appNavigatorKey,
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      final result = await notifier.addManualDownload(
        const ManualDownloadRequest(
          url: 'https://example.com/file.zip',
          fileName: 'file.zip',
        ),
      );
      await tester.pump();

      expect(result, isNull);
      expect(find.textContaining('添加下载失败'), findsOneWidget);
    });

    testWidgets('下载模块未启用时提示 warning 并返回 null', (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(downloadManagerProvider.notifier);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appNavigatorKey,
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      final result = await container
          .read(downloadManagerProvider.notifier)
          .addManualDownload(
            const ManualDownloadRequest(
              url: 'https://example.com/file.zip',
              fileName: 'file.zip',
            ),
          );
      await tester.pump();

      expect(result, isNull);
      expect(find.text('下载模块未启用'), findsOneWidget);
    });

    test('build() 启动复制服务：损坏的持久化记录也不会抛出异常', () async {
      SharedPreferences.setMockInitialValues({
        'manual_download_pending_copies_v1': 'not-valid-json',
      });
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(downloadManagerProvider);
      await pumpEventQueue();
      expect(ManualDownloadCopyService.instance.records, isEmpty);
    });

    testWidgets('clearAll 确认文案包含自定义文件夹副本不会被删除', (tester) async {
      final service = _ProviderFakeService([_task(1)]);
      ModuleManager.instance.bind<IDownloadService>(service);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(downloadManagerProvider.notifier);
      await notifier.load();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: appNavigatorKey,
          scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      final future = notifier.clearAll();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('自定义文件夹中的副本不会被删除'), findsOneWidget);
      expect(find.textContaining('取消所有活动下载任务'), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, '取消').last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      await future;
      await _dismissOpenDialogs(tester);
    });
  });
}
