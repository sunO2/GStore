import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/download/download_directory_resolver.dart';
import 'package:gstore/core/download/download_storage_platform.dart';

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

StorageLayout _layout({
  String? appExternalDownloadsDir = '/storage/emulated/0/Android/data/app/files/Download',
  bool hasSharedStorageAccess = true,
  bool requiresAllFilesAccess = true,
}) {
  return StorageLayout(
    sdkInt: 34,
    primaryRoot: '/storage/emulated/0',
    publicDownloadsDir: '/storage/emulated/0/Download',
    appExternalDownloadsDir: appExternalDownloadsDir,
    volumes: const <StorageVolume>[
      StorageVolume(
        label: '内部存储',
        path: '/storage/emulated/0',
        removable: false,
      ),
    ],
    appRoots: const <String>['/storage/emulated/0/Android/data/app/files'],
    hasSharedStorageAccess: hasSharedStorageAccess,
    requiresAllFilesAccess: requiresAllFilesAccess,
  );
}

class _FakeStoragePlatform implements DownloadStoragePlatform {
  _FakeStoragePlatform({
    StorageLayout? layout,
    this.prepareResult,
    this.prepareError,
    this.setRootsError,
  }) : layout = layout ?? _layout();

  StorageLayout layout;
  String? prepareResult;
  Object? prepareError;
  Object? setRootsError;

  int layoutCalls = 0;
  final List<String> prepareCalls = <String>[];
  final List<List<String>> setRootsCalls = <List<String>>[];

  @override
  Future<StorageLayout> getLayout() async {
    layoutCalls++;
    return layout;
  }

  @override
  Future<String> prepareDirectory(String path) async {
    prepareCalls.add(path);
    final error = prepareError;
    if (error != null) throw error;
    return prepareResult ?? path;
  }

  @override
  Future<void> setAllowedExternalRoots(List<String> paths) async {
    setRootsCalls.add(List<String>.from(paths));
    final error = setRootsError;
    if (error != null) throw error;
  }

  @override
  Future<bool> requestSharedStorageAccess() async => true;

  @override
  Future<StoragePathInspection> inspectPath(String path) {
    throw UnimplementedError();
  }

  @override
  Future<List<StorageDirectoryEntry>> listDirectories(String path) {
    throw UnimplementedError();
  }

  @override
  Future<String> createDirectory(String parent, String name) {
    throw UnimplementedError();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('download_dir_resolver_');
  });

  tearDown(() async {
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  DownloadDirectoryResolver resolverWith(
    Map<String, String?> values, {
    List<String>? readKeys,
    DownloadStoragePlatform? storagePlatform,
  }) {
    return DownloadDirectoryResolver(
      baseDirProvider: () async => tempDir,
      configReader: (key) async {
        readKeys?.add(key);
        return values[key];
      },
      storagePlatform: storagePlatform,
    );
  }

  group('validateSubdir', () {
    test('normalizes valid relative paths after trimming', () {
      final nested = DownloadDirectoryResolver.validateSubdir('  games/apks  ');
      expect(nested.valid, isTrue);
      expect(nested.normalizedSubdir, 'games/apks');
      expect(nested.error, isNull);

      final single = DownloadDirectoryResolver.validateSubdir('downloads');
      expect(single.valid, isTrue);
      expect(single.normalizedSubdir, 'downloads');
      expect(single.error, isNull);

      final dottedName = DownloadDirectoryResolver.validateSubdir('a/v1..2');
      expect(dottedName.valid, isTrue);
      expect(dottedName.normalizedSubdir, 'a/v1..2');
    });

    test('rejects empty, absolute, traversal, backslash, empty segment and '
        'control characters', () {
      const invalidRaw = <String>[
        '',
        '   ',
        '/abs/path',
        '../escape',
        'a/../b',
        '.',
        'a/./b',
        'a\\b',
        'a//b',
        'a/',
        'a/\u0000b',
        'a\nb',
        'a\tb',
      ];
      for (final raw in invalidRaw) {
        final result = DownloadDirectoryResolver.validateSubdir(raw);
        expect(result.valid, isFalse, reason: 'should reject "$raw"');
        expect(result.normalizedSubdir, '', reason: 'for "$raw"');
        expect(result.error, isNotNull, reason: 'for "$raw"');
      }
    });
  });

  group('resolve', () {
    test('defaults to app private base dir when config is absent', () async {
      final readKeys = <String>[];
      final resolver = resolverWith(<String, String?>{}, readKeys: readKeys);

      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isFalse);
      expect(resolved.warning, isNull);
      expect(readKeys, <String>[
        ConfigKeys.downloadDirectoryMode,
        ConfigKeys.downloadDirectorySubdir,
        ConfigKeys.downloadDirectoryExternalPath,
      ]);
    });

    test('app_default ignores a saved subdir', () async {
      final resolver = resolverWith(<String, String?>{
        ConfigKeys.downloadDirectoryMode: 'app_default',
        ConfigKeys.downloadDirectorySubdir: 'ignored/sub',
      });

      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isFalse);
      expect(Directory(p.join(tempDir.path, 'ignored')).existsSync(), isFalse);
    });

    test('app_subdir creates and returns the normalized nested directory',
        () async {
      final resolver = resolverWith(<String, String?>{
        ConfigKeys.downloadDirectoryMode: 'app_subdir',
        ConfigKeys.downloadDirectorySubdir: '  downloads/games  ',
      });

      final resolved = await resolver.resolve();

      final expected = p.normalize(p.join(tempDir.path, 'downloads/games'));
      expect(resolved.baseDir, expected);
      expect(resolved.mode, DownloadDirectoryMode.appSubdir);
      expect(resolved.subdir, 'downloads/games');
      expect(resolved.usedFallback, isFalse);
      expect(resolved.warning, isNull);
      expect(Directory(expected).existsSync(), isTrue);
    });

    test('invalid subdir falls back to default dir with warning', () async {
      const invalidSubdirs = <String>[
        '',
        '../escape',
        '/absolute',
        r'a\b',
        'a//b',
        '.',
        'a/./b',
        'a/\u0000b',
      ];
      for (final subdir in invalidSubdirs) {
        final resolved = await resolverWith(<String, String?>{
          ConfigKeys.downloadDirectoryMode: 'app_subdir',
          ConfigKeys.downloadDirectorySubdir: subdir,
        }).resolve();

        expect(resolved.baseDir, p.normalize(tempDir.path),
            reason: 'subdir "$subdir" should fall back');
        expect(resolved.mode, DownloadDirectoryMode.appDefault,
            reason: 'subdir "$subdir"');
        expect(resolved.subdir, '', reason: 'subdir "$subdir"');
        expect(resolved.usedFallback, isTrue, reason: 'subdir "$subdir"');
        expect(resolved.warning, isNotNull, reason: 'subdir "$subdir"');
      }
    });

    test('unknown mode falls back to default dir with warning', () async {
      final resolved = await resolverWith(<String, String?>{
        ConfigKeys.downloadDirectoryMode: 'unknown_mode',
        ConfigKeys.downloadDirectorySubdir: 'sub',
      }).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, contains('unknown_mode'));
      expect(Directory(p.join(tempDir.path, 'sub')).existsSync(), isFalse);
    });

    test('external_app returns canonical app-specific external dir', () async {
      final platform = _FakeStoragePlatform(
        layout: _layout(
          appExternalDownloadsDir: '/storage/emulated/0/Android/data/app/files/Download',
        ),
        prepareResult: '/storage/emulated/0/Android/data/app/files/Download',
      );
      final resolved = await resolverWith(
        <String, String?>{
          ConfigKeys.downloadDirectoryMode: 'external_app',
          ConfigKeys.downloadDirectorySubdir: 'ignored',
        },
        storagePlatform: platform,
      ).resolve();

      expect(
        resolved.baseDir,
        '/storage/emulated/0/Android/data/app/files/Download',
      );
      expect(resolved.mode, DownloadDirectoryMode.externalApp);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isFalse);
      expect(resolved.warning, isNull);
      expect(platform.layoutCalls, 1);
      expect(platform.prepareCalls, <String>[
        '/storage/emulated/0/Android/data/app/files/Download',
      ]);
      expect(platform.setRootsCalls, isEmpty);
    });

    test('external_app missing dir falls back to app private dir', () async {
      final platform = _FakeStoragePlatform(
        layout: _layout(appExternalDownloadsDir: null),
      );
      final resolved = await resolverWith(
        <String, String?>{ConfigKeys.downloadDirectoryMode: 'external_app'},
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
      expect(platform.prepareCalls, isEmpty);
    });

    test('external_app prepare failure falls back with readable warning',
        () async {
      final platform = _FakeStoragePlatform(
        prepareError: const LocalStorageException(
          'not_writable',
          '应用专属外部目录不可写',
        ),
      );
      final resolved = await resolverWith(
        <String, String?>{ConfigKeys.downloadDirectoryMode: 'external_app'},
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, contains('应用专属外部目录不可写'));
    });

    test('external_path returns canonical dir and syncs allowed roots',
        () async {
      const raw = '  /storage/emulated/0/Download/GStore  ';
      const canonical = '/storage/emulated/0/Download/GStore';
      final platform = _FakeStoragePlatform(prepareResult: canonical);
      final resolved = await resolverWith(
        <String, String?>{
          ConfigKeys.downloadDirectoryMode: 'external_path',
          ConfigKeys.downloadDirectoryExternalPath: raw,
        },
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, canonical);
      expect(resolved.mode, DownloadDirectoryMode.externalPath);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isFalse);
      expect(resolved.warning, isNull);
      expect(platform.prepareCalls, <String>[canonical]);
      expect(platform.setRootsCalls, <List<String>>[
        <String>[canonical],
      ]);
    });

    test('external_path empty or relative falls back without prepare',
        () async {
      for (final raw in <String>['', '   ', 'relative/dir']) {
        final platform = _FakeStoragePlatform();
        final resolved = await resolverWith(
          <String, String?>{
            ConfigKeys.downloadDirectoryMode: 'external_path',
            ConfigKeys.downloadDirectoryExternalPath: raw,
          },
          storagePlatform: platform,
        ).resolve();

        expect(resolved.baseDir, p.normalize(tempDir.path),
            reason: 'external path "$raw"');
        expect(resolved.mode, DownloadDirectoryMode.appDefault);
        expect(resolved.usedFallback, isTrue);
        expect(resolved.warning, isNotNull);
        expect(platform.prepareCalls, isEmpty);
      }
    });

    test('external_path permission failure falls back without throwing',
        () async {
      const raw = '/storage/emulated/0/Download/GStore';
      final platform = _FakeStoragePlatform(
        prepareError: const LocalStorageException(
          'permission_required',
          '需要所有文件访问权限',
        ),
      );
      final resolved = await resolverWith(
        <String, String?>{
          ConfigKeys.downloadDirectoryMode: 'external_path',
          ConfigKeys.downloadDirectoryExternalPath: raw,
        },
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, contains('需要所有文件访问权限'));
      expect(platform.setRootsCalls, isEmpty);
    });

    test('external_path generic exception falls back without throwing',
        () async {
      final platform = _FakeStoragePlatform(
        prepareError: StateError('native channel exploded'),
      );
      final resolved = await resolverWith(
        <String, String?>{
          ConfigKeys.downloadDirectoryMode: 'external_path',
          ConfigKeys.downloadDirectoryExternalPath: '/storage/emulated/0/Download',
        },
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, contains('native channel exploded'));
    });

    test('external_path root sync failure keeps resolved external dir',
        () async {
      const canonical = '/storage/emulated/0/Download/GStore';
      final platform = _FakeStoragePlatform(
        prepareResult: canonical,
        setRootsError: StateError('sync failed'),
      );
      final resolved = await resolverWith(
        <String, String?>{
          ConfigKeys.downloadDirectoryMode: 'external_path',
          ConfigKeys.downloadDirectoryExternalPath: canonical,
        },
        storagePlatform: platform,
      ).resolve();

      expect(resolved.baseDir, canonical);
      expect(resolved.mode, DownloadDirectoryMode.externalPath);
      expect(resolved.usedFallback, isFalse);
      expect(resolved.warning, isNull);
      expect(platform.setRootsCalls, <List<String>>[
        <String>[canonical],
      ]);
    });

    test('external_path config read error falls back without throwing',
        () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async {
          if (key == ConfigKeys.downloadDirectoryMode) return 'external_path';
          throw StateError('external path unavailable');
        },
        storagePlatform: _FakeStoragePlatform(),
      );

      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
    });

    test('config read error falls back without throwing', () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async => throw StateError('config unavailable'),
      );

      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
    });

    test('subdir read error falls back without throwing', () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async {
          if (key == ConfigKeys.downloadDirectoryMode) return 'app_subdir';
          throw StateError('subdir unavailable');
        },
      );

      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
    });

    test('subdir creation failure falls back to default dir with warning',
        () async {
      final blocker = File(p.join(tempDir.path, 'blocker'));
      await blocker.writeAsString('not a directory');

      final resolved = await DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async => key == ConfigKeys.downloadDirectoryMode
            ? 'app_subdir'
            : 'blocker/child',
      ).resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
    });

    test('default baseDirProvider uses getApplicationSupportDirectory',
        () async {
      final original = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
      addTearDown(() => PathProviderPlatform.instance = original);

      final resolver = DownloadDirectoryResolver(
        configReader: (_) async => null,
      );
      final resolved = await resolver.resolve();

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isFalse);
    });
  });

  group('resolveForConfig', () {
    test('does not read config and previews valid subdir path', () async {
      var reads = 0;
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async {
          reads++;
          throw StateError('resolveForConfig must not read config');
        },
      );

      final resolved = await resolver.resolveForConfig(
        mode: 'app_subdir',
        subdir: 'preview/dir',
      );

      final expected = p.normalize(p.join(tempDir.path, 'preview/dir'));
      expect(reads, 0);
      expect(resolved.baseDir, expected);
      expect(resolved.mode, DownloadDirectoryMode.appSubdir);
      expect(resolved.subdir, 'preview/dir');
      expect(resolved.usedFallback, isFalse);
      expect(Directory(expected).existsSync(), isTrue);
    });

    test('app_default preview ignores subdir', () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async =>
            throw StateError('resolveForConfig must not read config'),
      );

      final resolved = await resolver.resolveForConfig(
        mode: 'app_default',
        subdir: 'ignored',
      );

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isFalse);
      expect(Directory(p.join(tempDir.path, 'ignored')).existsSync(), isFalse);
    });

    test('invalid preview subdir reports fallback', () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
      );

      final resolved = await resolver.resolveForConfig(
        mode: 'app_subdir',
        subdir: '../escape',
      );

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.subdir, '');
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, isNotNull);
    });

    test('unknown preview mode reports fallback', () async {
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
      );

      final resolved = await resolver.resolveForConfig(mode: 'unsupported');

      expect(resolved.baseDir, p.normalize(tempDir.path));
      expect(resolved.mode, DownloadDirectoryMode.appDefault);
      expect(resolved.usedFallback, isTrue);
      expect(resolved.warning, contains('unsupported'));
    });

    test('previews external_app and external_path without reading config',
        () async {
      const appDir = '/storage/emulated/0/Android/data/app/files/Download';
      const externalDir = '/storage/emulated/0/Download/GStore';
      final platform = _FakeStoragePlatform(
        layout: _layout(appExternalDownloadsDir: appDir),
      );
      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async =>
            throw StateError('resolveForConfig must not read config'),
        storagePlatform: platform,
      );

      final appResolved = await resolver.resolveForConfig(
        mode: 'external_app',
        subdir: 'ignored',
      );
      expect(appResolved.baseDir, appDir);
      expect(appResolved.mode, DownloadDirectoryMode.externalApp);
      expect(appResolved.usedFallback, isFalse);

      final externalResolved = await resolver.resolveForConfig(
        mode: 'external_path',
        externalPath: externalDir,
      );
      expect(externalResolved.baseDir, externalDir);
      expect(externalResolved.mode, DownloadDirectoryMode.externalPath);
      expect(externalResolved.usedFallback, isFalse);
      expect(platform.prepareCalls, <String>[appDir, externalDir]);
      expect(platform.setRootsCalls, <List<String>>[
        <String>[externalDir],
      ]);
    });

    test('defaults to DownloadStoragePlatform.instance at resolve time',
        () async {
      const appDir = '/storage/emulated/0/Android/data/app/files/Download';
      final original = DownloadStoragePlatform.instance;
      final platform = _FakeStoragePlatform(
        layout: _layout(appExternalDownloadsDir: appDir),
      );
      DownloadStoragePlatform.instance = platform;
      addTearDown(() => DownloadStoragePlatform.instance = original);

      final resolver = DownloadDirectoryResolver(
        baseDirProvider: () async => tempDir,
        configReader: (key) async =>
            key == ConfigKeys.downloadDirectoryMode ? 'external_app' : null,
      );
      final resolved = await resolver.resolve();

      expect(resolved.baseDir, appDir);
      expect(resolved.mode, DownloadDirectoryMode.externalApp);
      expect(platform.layoutCalls, 1);
    });
  });
}
