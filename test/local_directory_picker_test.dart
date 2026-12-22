import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/page/download/widgets/local_directory_picker_sheet.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/settle.dart';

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
  Object? prepareError;
  int requestCalls = 0;
  int _probeSeq = 0;

  final Set<String> protectedPaths = <String>{};
  final List<Object> listErrors = <Object>[];
  final List<String> listCalls = <String>[];
  final List<String> prepareCalls = <String>[];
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
    return normalized.contains('/Android/data') ||
        normalized.contains('/Android/obb');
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
      throw const LocalStorageException('permission_required', '需要授予存储权限');
    }
  }

  @override
  Future<StorageLayout> getLayout() async {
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
    return hasPermission;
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
      final probe = File(p.join(normalized, '.gstore-write-$_probeSeq.tmp'));
      probe.writeAsStringSync('1');
      probe.deleteSync();
    } on FileSystemException catch (e) {
      throw LocalStorageException('not_writable', '目录不可写：$e');
    }
    return normalized;
  }

  @override
  Future<void> setAllowedExternalRoots(List<String> paths) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late DownloadStoragePlatform originalPlatform;
  late _FakeStoragePlatform fakePlatform;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp(
      'local_directory_picker_test_',
    );
    originalPlatform = DownloadStoragePlatform.instance;
    fakePlatform = _FakeStoragePlatform(tempDir.path);
    DownloadStoragePlatform.instance = fakePlatform;
  });

  tearDown(() async {
    DownloadStoragePlatform.instance = originalPlatform;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> pumpHost(
    WidgetTester tester, {
    String? initialPath,
    required void Function(String?) onPicked,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: FilledButton(
                key: const Key('open_local_picker'),
                onPressed: () async {
                  final picked = await showLocalDirectoryPickerSheet(
                    context,
                    initialPath: initialPath,
                  );
                  onPicked(picked);
                },
                child: const Text('打开目录选择器'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_local_picker')));
    await tester.pumpAndSettle();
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

  testWidgets('首屏展示存储位置，支持面包屑、进入子目录并选择返回 canonical 路径', (tester) async {
    final gstoreDir = p.join(fakePlatform.publicDownloadsDir, 'GStore');
    Directory(gstoreDir).createSync(recursive: true);
    Directory(p.join(gstoreDir, '.hidden')).createSync();
    File(p.join(gstoreDir, 'note.txt')).writeAsStringSync('ignore');

    String? picked;
    var returned = false;
    await pumpHost(
      tester,
      onPicked: (value) {
        picked = value;
        returned = true;
      },
    );

    expect(
      find.byKey(const Key('local_directory_picker_sheet')),
      findsOneWidget,
    );
    expect(find.text('存储位置'), findsOneWidget);
    expect(
      find.byKey(const Key('local_directory_picker_location_0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_location_app_external')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_location_public_downloads')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('local_directory_picker_select')),
          )
          .onPressed,
      isNull,
    );

    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_entry_Download'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待卷根目录列表');

    await tapKey(
      tester,
      const Key('local_directory_picker_entry_Download'),
    );
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_entry_GStore'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待 Download 子目录列表');
    expect(
      find.byKey(const Key('local_directory_picker_entry_.hidden')),
      findsNothing,
    );

    await tapKey(tester, const Key('local_directory_picker_entry_GStore'));
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == gstoreDir;
    }, reason: '等待进入 GStore 目录');
    expect(
      find.byKey(const Key('local_directory_picker_empty')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_breadcrumb_0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_breadcrumb_1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('local_directory_picker_breadcrumb_2')),
      findsOneWidget,
    );

    await tapKey(tester, const Key('local_directory_picker_breadcrumb_1'));
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == fakePlatform.publicDownloadsDir &&
          find
              .byKey(const Key('local_directory_picker_entry_GStore'))
              .evaluate()
              .isNotEmpty;
    }, reason: '等待面包屑返回 Download 目录');

    await tapKey(tester, const Key('local_directory_picker_entry_GStore'));
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == gstoreDir;
    }, reason: '等待重新进入 GStore 目录');

    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () => returned, reason: '等待选择目录返回');
    expect(picked, gstoreDir);
    expect(fakePlatform.prepareCalls, contains(gstoreDir));
  });

  testWidgets('新建文件夹校验名称并创建后进入新目录', (tester) async {
    String? picked;
    var returned = false;
    await pumpHost(
      tester,
      initialPath: fakePlatform.publicDownloadsDir,
      onPicked: (value) {
        picked = value;
        returned = true;
      },
    );
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == fakePlatform.publicDownloadsDir;
    }, reason: '等待进入初始目录');

    await tapKey(tester, const Key('local_directory_picker_new_folder'));
    expect(
      find.byKey(const Key('local_directory_picker_new_folder_field')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const Key('local_directory_picker_new_folder_confirm')),
    );
    await tester.pumpAndSettle();
    expect(find.text('文件夹名称不能为空'), findsOneWidget);
    expect(
      find.byKey(const Key('local_directory_picker_new_folder_field')),
      findsOneWidget,
    );

    await tester.enterText(
      find.byKey(const Key('local_directory_picker_new_folder_field')),
      'MyFolder',
    );
    await tester.tap(
      find.byKey(const Key('local_directory_picker_new_folder_confirm')),
    );
    await tester.pumpAndSettle();

    final createdPath = p.join(fakePlatform.publicDownloadsDir, 'MyFolder');
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == createdPath &&
          Directory(createdPath).existsSync();
    }, reason: '等待创建并进入新文件夹');
    expect(fakePlatform.createCalls, isNotEmpty);
    expect(fakePlatform.createCalls.last.name, 'MyFolder');
    expect(
      find.byKey(const Key('local_directory_picker_empty')),
      findsOneWidget,
    );

    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () => returned, reason: '等待选择新文件夹返回');
    expect(picked, createdPath);
  });

  testWidgets('导航到保护目录被拦截；以保护目录为初始路径时不可选择', (tester) async {
    final protectedDir = p.join(fakePlatform.volumeRoot, 'Protected');
    Directory(protectedDir).createSync(recursive: true);
    fakePlatform.protectedPaths.add(protectedDir);

    String? picked;
    await pumpHost(tester, onPicked: (value) => picked = value);
    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_entry_Protected'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待卷根目录列表');
    await tapKey(
      tester,
      const Key('local_directory_picker_entry_Protected'),
    );
    await settleUntil(tester, () {
      return find
          .text('Android/data、Android/obb 等系统保护目录不可选择')
          .evaluate()
          .isNotEmpty;
    }, reason: '等待保护目录提示');
    final currentPath = find.byKey(
      const Key('local_directory_picker_current_path'),
    );
    expect(tester.widget<Text>(currentPath).data, fakePlatform.volumeRoot);
    expect(
      find.byKey(const Key('local_directory_picker_entry_Protected')),
      findsOneWidget,
    );

    await tapKey(tester, const Key('local_directory_picker_cancel'));
    expect(
      find.byKey(const Key('local_directory_picker_sheet')),
      findsNothing,
    );

    // 重新以保护目录作为初始路径打开。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    fakePlatform = _FakeStoragePlatform(tempDir.path);
    fakePlatform.protectedPaths.add(protectedDir);
    DownloadStoragePlatform.instance = fakePlatform;
    await pumpHost(tester, initialPath: protectedDir, onPicked: (v) => picked = v);
    await settleUntil(tester, () {
      return find
          .text('Android/data、Android/obb 等系统保护目录不可选择')
          .evaluate()
          .isNotEmpty;
    }, reason: '等待保护目录初始路径提示');
    expect(
      find.byKey(const Key('local_directory_picker_current_path')),
      findsNothing,
    );
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('local_directory_picker_select')),
          )
          .onPressed,
      isNull,
    );
    expect(picked, isNull);
  });

  testWidgets('无权限时展示授权横幅与禁用操作，请求权限并恢复前台后可选', (tester) async {
    fakePlatform.hasPermission = false;
    String? picked;
    var returned = false;
    await pumpHost(
      tester,
      onPicked: (value) {
        picked = value;
        returned = true;
      },
    );
    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_permission_button'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待权限横幅显示');
    expect(find.text('授予所有文件访问权限'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('local_directory_picker_select')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const Key('local_directory_picker_new_folder')),
          )
          .onPressed,
      isNull,
    );
    expect(
      fakePlatform.listCalls.where((path) => path == fakePlatform.volumeRoot),
      isEmpty,
    );

    await tapKey(
      tester,
      const Key('local_directory_picker_permission_button'),
    );
    expect(fakePlatform.requestCalls, 1);
    expect(
      find.byKey(const Key('local_directory_picker_permission_button')),
      findsOneWidget,
    );

    fakePlatform.hasPermission = true;
    await simulateAppResumed(tester);
    await settleUntil(tester, () {
      return find
                  .byKey(const Key('local_directory_picker_permission_button'))
                  .evaluate()
                  .isEmpty &&
          find
              .byKey(const Key('local_directory_picker_entry_Download'))
              .evaluate()
              .isNotEmpty;
    }, reason: '等待恢复前台后刷新权限与目录列表');
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('local_directory_picker_select')),
          )
          .onPressed,
      isNotNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const Key('local_directory_picker_new_folder')),
          )
          .onPressed,
      isNotNull,
    );

    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () => returned, reason: '等待授权后选择目录返回');
    expect(picked, fakePlatform.volumeRoot);
  });

  testWidgets('Android 10 及以下权限按钮显示存储权限文案', (tester) async {
    fakePlatform.hasPermission = false;
    fakePlatform.requiresAllFilesAccess = false;
    await pumpHost(tester, onPicked: (_) {});
    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_permission_button'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待存储权限按钮显示');
    expect(find.text('授予存储权限'), findsOneWidget);
    expect(find.text('授予所有文件访问权限'), findsNothing);
    await tapKey(tester, const Key('local_directory_picker_cancel'));
  });

  testWidgets('目录列表错误可重试，写探针失败与权限被撤销均不崩溃且阻止选择', (tester) async {
    Directory(p.join(fakePlatform.volumeRoot, 'Extra')).createSync();
    fakePlatform.listErrors.add(
      const LocalStorageException('io_error', '读取目录失败'),
    );

    String? picked;
    await pumpHost(tester, onPicked: (value) => picked = value);
    await tapKey(tester, const Key('local_directory_picker_location_0'));
    await settleUntil(tester, () {
      return find
              .textContaining('读取目录失败')
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const Key('local_directory_picker_retry'))
              .evaluate()
              .isNotEmpty;
    }, reason: '等待目录列表错误与重试');
    expect(
      tester
          .widget<FilledButton>(
            find.byKey(const Key('local_directory_picker_select')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<OutlinedButton>(
            find.byKey(const Key('local_directory_picker_new_folder')),
          )
          .onPressed,
      isNull,
    );

    await tapKey(tester, const Key('local_directory_picker_retry'));
    await settleUntil(tester, () {
      return find
              .byKey(const Key('local_directory_picker_entry_Download'))
              .evaluate()
              .isNotEmpty &&
          find
              .byKey(const Key('local_directory_picker_retry'))
              .evaluate()
              .isEmpty;
    }, reason: '等待重试加载目录成功');

    fakePlatform.prepareError = const LocalStorageException(
      'not_writable',
      '目录不可写',
    );
    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () {
      return find.textContaining('目录不可写').evaluate().isNotEmpty;
    }, reason: '等待写探针失败提示');
    expect(
      find.byKey(const Key('local_directory_picker_sheet')),
      findsOneWidget,
    );
    expect(picked, isNull);

    fakePlatform.hasPermission = false;
    fakePlatform.prepareError = const LocalStorageException(
      'permission_required',
      '需要授予存储权限',
    );
    await tapKey(tester, const Key('local_directory_picker_select'));
    await settleUntil(tester, () {
      return find
          .byKey(const Key('local_directory_picker_permission_button'))
          .evaluate()
          .isNotEmpty;
    }, reason: '等待权限被撤销后显示授权横幅');
    expect(
      find.byKey(const Key('local_directory_picker_sheet')),
      findsOneWidget,
    );
    expect(picked, isNull);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('不存在路径会回退到最近已存在父目录并提示', (tester) async {
    final missingPath = p.join(
      fakePlatform.volumeRoot,
      'Missing',
      'Deep',
    );
    await pumpHost(tester, initialPath: missingPath, onPicked: (_) {});
    await settleUntil(tester, () {
      final path = find.byKey(const Key('local_directory_picker_current_path'));
      return path.evaluate().isNotEmpty &&
          tester.widget<Text>(path).data == fakePlatform.volumeRoot &&
          find
              .textContaining('目录不存在，已打开最近存在的上级目录')
              .evaluate()
              .isNotEmpty;
    }, reason: '等待回退到最近已存在父目录');
    expect(
      find.byKey(const Key('local_directory_picker_entry_Download')),
      findsOneWidget,
    );
  });
}
