import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/page/download/download_settings_sheet.dart';
import 'package:gstore/page/settings/settings_page.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/settle.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

bool _sameOrWithin(String root, String path) {
  final r = p.posix.normalize(root);
  final x = p.posix.normalize(path);
  if (r == '/') return x.startsWith('/');
  return x == r || x.startsWith('$r/');
}

class _FakeStoragePlatform implements DownloadStoragePlatform {
  _FakeStoragePlatform(this.root) {
    Directory(volumeRoot).createSync(recursive: true);
    Directory(publicDownloadsDir).createSync(recursive: true);
    Directory(appExternalDownloadsDir).createSync(recursive: true);
  }

  final String root;

  late final String volumeRoot = p.join(root, 'storage', 'emulated', '0');
  late final String publicDownloadsDir = p.join(volumeRoot, 'Download');
  late final String appExternalDownloadsDir = p.join(
    volumeRoot,
    'app_external',
    'Download',
  );

  bool hasPermission = true;
  bool requiresAllFilesAccess = true;
  bool grantOnRequest = false;
  Object? requestError;
  Object? prepareError;
  Object? setRootsError;

  final Set<String> protectedPaths = <String>{};
  final List<Object> listErrors = <Object>[];

  int layoutCalls = 0;
  int requestCalls = 0;
  int _probeSeq = 0;
  final List<String> prepareCalls = <String>[];
  final List<List<String>> setRootsCalls = <List<String>>[];
  final List<String> listCalls = <String>[];
  final List<({String parent, String name})> createCalls =
      <({String parent, String name})>[];

  List<String> get _volumes => <String>[volumeRoot];
  List<String> get _appRoots => <String>[appExternalDownloadsDir];

  bool _isProtected(String path) {
    final normalized = p.normalize(path);
    for (final protectedPath in protectedPaths) {
      if (_sameOrWithin(protectedPath, normalized)) return true;
    }
    for (final appRoot in _appRoots) {
      if (_sameOrWithin(appRoot, normalized)) return false;
    }
    if (normalized.contains('/Android/data') ||
        normalized.contains('/Android/obb')) {
      return true;
    }
    return false;
  }

  bool _requiresPermission(String path) {
    final normalized = p.normalize(path);
    final inVolume = _volumes.any(
      (volume) => _sameOrWithin(volume, normalized),
    );
    if (!inVolume) return false;
    return !_appRoots.any((appRoot) => _sameOrWithin(appRoot, normalized));
  }

  void _requireAccess(String path) {
    if (_isProtected(path)) {
      throw const LocalStorageException(
        'protected_path',
        'Android/data、Android/obb 等系统保护目录不可写入',
      );
    }
    if (_requiresPermission(path) && !hasPermission) {
      throw const LocalStorageException(
        'permission_required',
        '需要授予存储权限才能访问此目录',
      );
    }
  }

  @override
  Future<StorageLayout> getLayout() async {
    layoutCalls++;
    return StorageLayout(
      sdkInt: requiresAllFilesAccess ? 34 : 29,
      primaryRoot: volumeRoot,
      publicDownloadsDir: publicDownloadsDir,
      appExternalDownloadsDir: appExternalDownloadsDir,
      volumes: <StorageVolume>[
        StorageVolume(label: '内部存储', path: volumeRoot, removable: false),
      ],
      appRoots: _appRoots,
      hasSharedStorageAccess: hasPermission,
      requiresAllFilesAccess: requiresAllFilesAccess,
    );
  }

  @override
  Future<bool> requestSharedStorageAccess() async {
    requestCalls++;
    final error = requestError;
    if (error != null) throw error;
    if (hasPermission) return true;
    if (grantOnRequest) {
      hasPermission = true;
      return true;
    }
    return false;
  }

  @override
  Future<StoragePathInspection> inspectPath(String path) async {
    final normalized = p.normalize(path);
    final type = FileSystemEntity.typeSync(normalized, followLinks: false);
    final exists = type != FileSystemEntityType.notFound;
    final requiresPermission = _requiresPermission(normalized);
    return StoragePathInspection(
      normalizedPath: normalized,
      exists: exists,
      isDirectory: type == FileSystemEntityType.directory,
      protectedPath: _isProtected(normalized),
      requiresPermission: requiresPermission,
      hasPermission: !requiresPermission || hasPermission,
    );
  }

  @override
  Future<List<StorageDirectoryEntry>> listDirectories(String path) async {
    final normalized = p.normalize(path);
    listCalls.add(normalized);
    final queuedError = listErrors.isEmpty ? null : listErrors.removeAt(0);
    if (queuedError != null) throw queuedError;
    _requireAccess(normalized);
    final dir = Directory(normalized);
    if (!dir.existsSync()) {
      throw const LocalStorageException('not_found', '目录不存在');
    }
    final entries = <StorageDirectoryEntry>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! Directory) continue;
      final name = p.basename(entity.path);
      if (name.startsWith('.')) continue;
      entries.add(
        StorageDirectoryEntry(name: name, path: p.normalize(entity.path)),
      );
    }
    entries.sort(
      (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
    );
    return entries;
  }

  @override
  Future<String> createDirectory(String parent, String name) async {
    createCalls.add((parent: parent, name: name));
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        trimmed == '.' ||
        trimmed == '..' ||
        trimmed.contains('/') ||
        trimmed.contains('\\') ||
        trimmed.contains('\x00')) {
      throw const LocalStorageException('invalid_name', '文件夹名称无效');
    }
    final normalizedParent = p.normalize(parent);
    _requireAccess(normalizedParent);
    if (!Directory(normalizedParent).existsSync()) {
      throw const LocalStorageException('not_found', '父目录不存在');
    }
    final target = Directory(p.join(normalizedParent, trimmed));
    if (!target.existsSync()) {
      target.createSync(recursive: true);
    }
    return p.normalize(target.path);
  }

  @override
  Future<String> prepareDirectory(String path) async {
    prepareCalls.add(path);
    final normalized = p.normalize(path);
    final error = prepareError;
    if (error != null) throw error;
    if (!p.isAbsolute(normalized)) {
      throw const LocalStorageException('not_absolute', '必须是绝对路径');
    }
    _requireAccess(normalized);
    try {
      Directory(normalized).createSync(recursive: true);
      _probeSeq++;
      final probe = File(
        p.join(normalized, '.gstore-write-$_probeSeq.tmp'),
      );
      probe.writeAsStringSync('1');
      probe.deleteSync();
    } on FileSystemException catch (e) {
      throw LocalStorageException('not_writable', '目录不可写：$e');
    }
    return normalized;
  }

  @override
  Future<void> setAllowedExternalRoots(List<String> paths) async {
    setRootsCalls.add(List<String>.from(paths));
    final error = setRootsError;
    if (error != null) throw error;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;
  late DownloadStoragePlatform originalPlatform;
  late _FakeStoragePlatform fakePlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(
      storages: [MemoryConfigStorage(), MemoryConfigStorage()],
    );
    ConfigRegistry.registerAll(ConfigService.instance);
    resetProxyForTest();

    tempDir = await Directory.systemTemp.createTemp(
      'download_directory_settings_test_',
    );
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    originalPlatform = DownloadStoragePlatform.instance;
    fakePlatform = _FakeStoragePlatform(tempDir.path);
    DownloadStoragePlatform.instance = fakePlatform;
  });

  tearDown(() async {
    DownloadStoragePlatform.instance = originalPlatform;
    PathProviderPlatform.instance = originalPathProvider;
    resetProxyForTest();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  /// 打开统一「下载设置」弹层（从宿主页面按钮触发，模拟真实入口）。
  Future<void> pumpSheet(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                onPressed: () => showDownloadSettingsSheet(context),
                child: const Text('打开下载设置'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开下载设置'));
    await tester.pumpAndSettle();
  }

  Future<void> waitForTilePath(WidgetTester tester, String pathFragment) async {
    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
          .descendant(of: tile, matching: find.textContaining(pathFragment))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待下载目录 Tile 解析出路径 $pathFragment');
  }

  Future<void> tapKey(WidgetTester tester, Key key) async {
    final finder = find.byKey(key);
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> simulateAppResumed(WidgetTester tester) async {
    const sequence = <AppLifecycleState>[
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ];
    for (final state in sequence) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await tester.pump();
  }

  Future<void> openDirectoryPicker(WidgetTester tester) async {
    await tapKey(tester, const Key('download_directory_tile'));
    expect(
      find.byKey(const Key('download_directory_option_default')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('download_directory_option_subdir')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('download_directory_option_external_app')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('download_directory_option_external_path')),
      findsOneWidget,
    );
  }

  testWidgets('弹层展示存储分组与下载目录项，默认显示应用私有目录', (tester) async {
    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);

    expect(find.text('存储'), findsOneWidget);
    expect(find.text('下载目录'), findsOneWidget);
    expect(find.byKey(const Key('download_directory_tile')), findsOneWidget);
    expect(find.textContaining('应用私有目录（默认）'), findsOneWidget);
    expect(find.textContaining(tempDir.path), findsWidgets);

    await openDirectoryPicker(tester);
    expect(find.textContaining('仅影响新下载任务'), findsOneWidget);
    expect(find.textContaining('APK 可正常安装'), findsOneWidget);
    final field = find.byKey(const Key('download_directory_subdir_field'));
    expect(tester.widget<TextField>(field).enabled, isFalse);
  });

  testWidgets('切换到自定义子目录并保存合法子目录后写入归一化配置并更新 Tile', (tester) async {
    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);

    await tapKey(tester, const Key('download_directory_option_subdir'));
    final field = find.byKey(const Key('download_directory_subdir_field'));
    await tester.ensureVisible(field);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).enabled, isTrue);

    await tester.enterText(field, '  downloads/apk  ');
    await tester.pumpAndSettle();
    await settleUntil(tester, () {
      final path = find.byKey(const Key('download_directory_preview_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data?.endsWith('downloads/apk') == true;
    }, reason: '等待自定义子目录完整路径预览');

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'app_subdir',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectorySubdir,
      ),
      'downloads/apk',
    );

    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
          .descendant(
            of: tile,
            matching: find.textContaining('应用私有目录 / downloads/apk'),
          )
          .evaluate()
          .isNotEmpty;
    }, reason: '等待 ConfigReactive 重建后 Tile 显示新目录');
    expect(find.textContaining('应用私有目录 / downloads/apk'), findsOneWidget);
  });

  for (final invalid in <String>['../evil', '/abs']) {
    testWidgets('非法子目录 $invalid 显示校验错误且不写入配置', (tester) async {
      await pumpSheet(tester);
      await waitForTilePath(tester, tempDir.path);
      await openDirectoryPicker(tester);

      await tapKey(tester, const Key('download_directory_option_subdir'));
      final field = find.byKey(const Key('download_directory_subdir_field'));
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      await tester.enterText(field, invalid);
      await tester.pumpAndSettle();

      final decoration = tester.widget<TextField>(field).decoration!;
      expect(decoration.errorText, isNotNull);
      expect(find.text(decoration.errorText!), findsOneWidget);
      expect(
        find.byKey(const Key('download_directory_preview_path')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('download_directory_save')));
      await tester.pumpAndSettle();

      // 校验失败不关闭选择器、不写入配置。
      expect(find.byKey(const Key('download_directory_save')), findsOneWidget);
      expect(
        await ConfigService.instance.getT<String>(
          ConfigKeys.downloadDirectoryMode,
        ),
        'app_default',
      );
      expect(
        await ConfigService.instance.getT<String>(
          ConfigKeys.downloadDirectorySubdir,
        ),
        '',
      );
    });
  }

  testWidgets('恢复默认写回 app_default 与空子目录', (tester) async {
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryMode,
      'app_subdir',
      source: ConfigChangeSource.user,
    );
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectorySubdir,
      'downloads/apk',
      source: ConfigChangeSource.user,
    );

    await pumpSheet(tester);
    await waitForTilePath(tester, '应用私有目录 / downloads/apk');
    await openDirectoryPicker(tester);

    await tester.tap(find.byKey(const Key('download_directory_reset')));
    await tester.pumpAndSettle();

    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'app_default',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectorySubdir,
      ),
      '',
    );

    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
          .descendant(of: tile, matching: find.textContaining('应用私有目录（默认）'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待 ConfigReactive 重建后 Tile 回到默认模式');
  });

  testWidgets('切换到应用专属外部目录预览并保存，更新 Tile 模式与路径', (tester) async {
    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);

    await tapKey(tester, const Key('download_directory_option_external_app'));
    await settleUntil(tester, () {
      final path = find.byKey(const Key('download_directory_preview_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data ==
          fakePlatform.appExternalDownloadsDir;
    }, reason: '等待应用专属外部目录预览路径');

    expect(
      find.byKey(const Key('download_directory_external_permission_button')),
      findsNothing,
    );

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'external_app',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryExternalPath,
      ),
      '',
    );

    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
              .descendant(of: tile, matching: find.text('应用专属外部目录'))
              .evaluate()
              .isNotEmpty &&
          find
              .descendant(
                of: tile,
                matching: find.textContaining(
                  fakePlatform.appExternalDownloadsDir,
                ),
              )
              .evaluate()
              .isNotEmpty;
    }, reason: '等待 Tile 显示应用专属外部目录');
  });

  testWidgets('自定义外部目录：选择器导航→新建文件夹→选择→保存并同步外部根', (tester) async {
    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);

    await tapKey(tester, const Key('download_directory_option_external_path'));
    expect(find.byKey(const Key('download_directory_choose_external')), findsOneWidget);
    expect(find.textContaining('下载本体直接写入该目录'), findsOneWidget);

    await tapKey(tester, const Key('download_directory_choose_external'));
    expect(
      find.byKey(const Key('local_directory_picker_sheet')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_location_0')),
      findsOneWidget,
    );

    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_entry_Download'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待存储卷根目录列表');
    await tapKey(tester, const Key('local_directory_picker_entry_Download'));

    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data ==
          fakePlatform.publicDownloadsDir;
    }, reason: '等待进入公共 Download 目录');

    await tapKey(tester, const Key('local_directory_picker_new_folder'));
    expect(
      find.byKey(const Key('local_directory_picker_new_folder_field')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const Key('local_directory_picker_new_folder_field')),
      'GStoreOut',
    );
    await tester.tap(
      find.byKey(const Key('local_directory_picker_new_folder_confirm')),
    );
    await tester.pumpAndSettle();

    final createdPath = p.join(fakePlatform.publicDownloadsDir, 'GStoreOut');
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data == createdPath &&
          Directory(createdPath).existsSync();
    }, reason: '等待创建并进入新文件夹');
    expect(
      fakePlatform.createCalls.any(
        (call) =>
            call.parent == fakePlatform.publicDownloadsDir &&
            call.name == 'GStoreOut',
      ),
      isTrue,
    );
    expect(
      find.byKey(const Key('local_directory_picker_empty')),
      findsOneWidget,
    );

    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () {
      final value = find.byKey(
        const Key('download_directory_external_path_value'),
      );
      if (value.evaluate().isEmpty) return false;
      return tester.widget<Text>(value).data == createdPath;
    }, reason: '等待选择器返回并回填外部目录路径');

    await settleUntil(tester, () {
      final path = find.byKey(const Key('download_directory_preview_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data == createdPath;
    }, reason: '等待外部目录保存路径预览');

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'external_path',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryExternalPath,
      ),
      createdPath,
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectorySubdir,
      ),
      '',
    );
    expect(fakePlatform.setRootsCalls, isNotEmpty);
    expect(fakePlatform.setRootsCalls.last, <String>[createdPath]);

    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
              .descendant(of: tile, matching: find.text('外部目录'))
              .evaluate()
              .isNotEmpty &&
          find
              .descendant(of: tile, matching: find.textContaining(createdPath))
              .evaluate()
              .isNotEmpty;
    }, reason: '等待 Tile 显示外部目录与路径');
  });

  testWidgets('无存储权限时展示授权按钮，请求后恢复前台刷新并可保存外部目录', (tester) async {
    final extPath = p.join(fakePlatform.publicDownloadsDir, 'Authorized');
    Directory(extPath).createSync(recursive: true);
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryMode,
      'external_path',
      source: ConfigChangeSource.user,
    );
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryExternalPath,
      extPath,
      source: ConfigChangeSource.user,
    );
    fakePlatform.hasPermission = false;

    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);

    await settleUntil(tester, () {
      return find
          .byKey(const Key('download_directory_external_permission_button'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待外部权限按钮显示');
    expect(find.text('授予所有文件访问权限'), findsOneWidget);
    expect(find.textContaining('所有文件访问'), findsWidgets);

    await tapKey(
      tester,
      const Key('download_directory_external_permission_button'),
    );
    expect(fakePlatform.requestCalls, 1);
    expect(
      find.byKey(const Key('download_directory_external_permission_button')),
      findsOneWidget,
    );

    fakePlatform.hasPermission = true;
    await simulateAppResumed(tester);
    await settleUntil(tester, () {
      return find
              .byKey(
                const Key('download_directory_external_permission_button'),
              )
              .evaluate()
              .isEmpty &&
          find
              .byKey(const Key('download_directory_external_permission_granted'))
              .evaluate()
              .isNotEmpty;
    }, reason: '等待恢复前台后刷新权限状态');
    await settleUntil(tester, () {
      final path = find.byKey(const Key('download_directory_preview_path'));
      if (path.evaluate().isEmpty) return false;
      return tester.widget<Text>(path).data == extPath;
    }, reason: '等待授权后刷新保存路径预览');

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(fakePlatform.prepareCalls, contains(extPath));
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'external_path',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryExternalPath,
      ),
      extPath,
    );
    expect(fakePlatform.setRootsCalls, isNotEmpty);
    expect(fakePlatform.setRootsCalls.last, <String>[extPath]);
  });

  testWidgets('外部目录写探针失败阻止保存并显示错误', (tester) async {
    final extPath = fakePlatform.publicDownloadsDir;
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryExternalPath,
      extPath,
      source: ConfigChangeSource.user,
    );
    fakePlatform.prepareError = const LocalStorageException(
      'not_writable',
      '写入探针失败',
    );

    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);
    await tapKey(tester, const Key('download_directory_option_external_path'));

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('download_directory_save')), findsOneWidget);
    expect(find.textContaining('写入探针失败'), findsWidgets);
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'app_default',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryExternalPath,
      ),
      extPath,
    );
    expect(fakePlatform.setRootsCalls, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('保护目录阻止保存并显示错误', (tester) async {
    final protectedDir = p.join(
      fakePlatform.volumeRoot,
      'Android',
      'data',
      'com.other.app',
    );
    Directory(protectedDir).createSync(recursive: true);
    fakePlatform.protectedPaths.add(protectedDir);
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryExternalPath,
      protectedDir,
      source: ConfigChangeSource.user,
    );

    await pumpSheet(tester);
    await waitForTilePath(tester, tempDir.path);
    await openDirectoryPicker(tester);
    await tapKey(tester, const Key('download_directory_option_external_path'));

    await tester.tap(find.byKey(const Key('download_directory_save')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('download_directory_save')), findsOneWidget);
    expect(find.textContaining('系统保护目录'), findsWidgets);
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'app_default',
    );
    expect(fakePlatform.setRootsCalls, isEmpty);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('恢复默认保留 external_path，mode 与 subdir 回默认', (tester) async {
    final extPath = p.join(fakePlatform.publicDownloadsDir, 'KeepMe');
    Directory(extPath).createSync(recursive: true);
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryMode,
      'external_path',
      source: ConfigChangeSource.user,
    );
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectorySubdir,
      'old/sub',
      source: ConfigChangeSource.user,
    );
    await ConfigService.instance.set(
      ConfigKeys.downloadDirectoryExternalPath,
      extPath,
      source: ConfigChangeSource.user,
    );

    await pumpSheet(tester);
    await waitForTilePath(tester, extPath);
    await openDirectoryPicker(tester);
    await tester.tap(find.byKey(const Key('download_directory_reset')));
    await tester.pumpAndSettle();

    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryMode,
      ),
      'app_default',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectorySubdir,
      ),
      '',
    );
    expect(
      await ConfigService.instance.getT<String>(
        ConfigKeys.downloadDirectoryExternalPath,
      ),
      extPath,
    );

    await settleUntil(tester, () {
      final tile = find.byKey(const Key('download_directory_tile'));
      if (tile.evaluate().isEmpty) return false;
      return find
          .descendant(of: tile, matching: find.textContaining('应用私有目录（默认）'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待恢复默认后 Tile 更新');
  });

  testWidgets('设置页下载设置入口副标题包含下载目录', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: SettingsPage())),
    );
    await tester.pumpAndSettle();

    final entry = find.byKey(const Key('settings_download_entry'));
    await tester.scrollUntilVisible(
      entry,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();

    expect(entry, findsOneWidget);
    expect(
      find.descendant(of: entry, matching: find.textContaining('下载目录')),
      findsOneWidget,
    );
  });
}
