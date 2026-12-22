import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_storage_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel(MethodChannelDownloadStoragePlatform.channelName);
  late List<MethodCall> calls;
  late MethodChannelDownloadStoragePlatform platform;

  void installHandler(Future<Object?> Function(MethodCall call)? handler) {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, handler);
  }

  setUp(() {
    calls = <MethodCall>[];
    platform = MethodChannelDownloadStoragePlatform();
  });

  tearDown(() => installHandler(null));

  test('getLayout parses full payload including volumes and null external dir',
      () async {
    installHandler((call) async {
      calls.add(call);
      if (call.method != 'getLayout') throw MissingPluginException();
      return <String, Object?>{
        'sdkInt': 33,
        'primaryRoot': '/storage/emulated/0',
        'publicDownloadsDir': '/storage/emulated/0/Download',
        'appExternalDownloadsDir':
            '/storage/emulated/0/Android/data/com.suno2.gstore/files/Download',
        'volumes': <Map<String, Object?>>[
          <String, Object?>{
            'label': '内部存储',
            'path': '/storage/emulated/0',
            'removable': false,
          },
          <String, Object?>{
            'label': 'SD 卡',
            'path': '/storage/1A2B-3C4D',
            'removable': true,
          },
        ],
        'appRoots': <String>[
          '/storage/emulated/0/Android/data/com.suno2.gstore/files',
        ],
        'hasSharedStorageAccess': false,
        'requiresAllFilesAccess': true,
      };
    });

    final layout = await platform.getLayout();

    expect(calls.single.method, 'getLayout');
    expect(calls.single.arguments, isNull);
    expect(layout.sdkInt, 33);
    expect(layout.primaryRoot, '/storage/emulated/0');
    expect(layout.publicDownloadsDir, '/storage/emulated/0/Download');
    expect(
      layout.appExternalDownloadsDir,
      '/storage/emulated/0/Android/data/com.suno2.gstore/files/Download',
    );
    expect(layout.volumes, hasLength(2));
    expect(layout.volumes[0].label, '内部存储');
    expect(layout.volumes[0].path, '/storage/emulated/0');
    expect(layout.volumes[0].removable, isFalse);
    expect(layout.volumes[1].label, 'SD 卡');
    expect(layout.volumes[1].path, '/storage/1A2B-3C4D');
    expect(layout.volumes[1].removable, isTrue);
    expect(layout.appRoots, <String>[
      '/storage/emulated/0/Android/data/com.suno2.gstore/files',
    ]);
    expect(layout.hasSharedStorageAccess, isFalse);
    expect(layout.requiresAllFilesAccess, isTrue);

    installHandler((call) async => <String, Object?>{
          'sdkInt': 30,
          'primaryRoot': '/storage/emulated/0',
          'publicDownloadsDir': '/storage/emulated/0/Download',
          'appExternalDownloadsDir': null,
          'volumes': <Object?>[],
          'appRoots': <Object?>[],
          'hasSharedStorageAccess': true,
          'requiresAllFilesAccess': true,
        });
    final nullExternal = await platform.getLayout();
    expect(nullExternal.appExternalDownloadsDir, isNull);
    expect(nullExternal.volumes, isEmpty);
  });

  test('passes method arguments and parses results', () async {
    installHandler((call) async {
      calls.add(call);
      switch (call.method) {
        case 'requestSharedStorageAccess':
          return true;
        case 'inspectPath':
          return <String, Object?>{
            'normalizedPath': '/storage/emulated/0/Download',
            'exists': true,
            'isDirectory': true,
            'protectedPath': false,
            'requiresPermission': true,
            'hasPermission': false,
          };
        case 'listDirectories':
          return <Map<String, Object?>>[
            <String, Object?>{'name': 'GStore', 'path': '/tmp/GStore'},
            <String, Object?>{'name': 'Other', 'path': '/tmp/Other'},
          ];
        case 'createDirectory':
          return '/tmp/GStore/New';
        case 'prepareDirectory':
          return '/tmp/GStore/canonical';
        case 'setAllowedExternalRoots':
          return null;
        default:
          throw MissingPluginException();
      }
    });

    expect(await platform.requestSharedStorageAccess(), isTrue);

    final inspection = await platform.inspectPath('/storage/emulated/0/Download');
    expect(calls.last.method, 'inspectPath');
    expect(calls.last.arguments, <String, Object?>{
      'path': '/storage/emulated/0/Download',
    });
    expect(inspection.normalizedPath, '/storage/emulated/0/Download');
    expect(inspection.exists, isTrue);
    expect(inspection.isDirectory, isTrue);
    expect(inspection.protectedPath, isFalse);
    expect(inspection.requiresPermission, isTrue);
    expect(inspection.hasPermission, isFalse);

    final entries = await platform.listDirectories('/tmp');
    expect(calls.last.method, 'listDirectories');
    expect(calls.last.arguments, <String, Object?>{'path': '/tmp'});
    expect(entries, hasLength(2));
    expect(entries[0].name, 'GStore');
    expect(entries[0].path, '/tmp/GStore');
    expect(entries[1].name, 'Other');

    final created = await platform.createDirectory('/tmp', 'New');
    expect(calls.last.method, 'createDirectory');
    expect(calls.last.arguments, <String, Object?>{
      'parent': '/tmp',
      'name': 'New',
    });
    expect(created, '/tmp/GStore/New');

    final prepared = await platform.prepareDirectory('/tmp/GStore');
    expect(calls.last.method, 'prepareDirectory');
    expect(calls.last.arguments, <String, Object?>{'path': '/tmp/GStore'});
    expect(prepared, '/tmp/GStore/canonical');

    await platform.setAllowedExternalRoots(<String>[
      '/storage/emulated/0/Download/GStore',
    ]);
    expect(calls.last.method, 'setAllowedExternalRoots');
    expect(calls.last.arguments, <String, Object?>{
      'paths': <String>['/storage/emulated/0/Download/GStore'],
    });
  });

  test('PlatformException code is preserved as LocalStorageException.code',
      () async {
    installHandler((call) async {
      throw PlatformException(
        code: 'permission_required',
        message: '需要所有文件访问权限',
      );
    });

    await expectLater(
      platform.prepareDirectory('/storage/emulated/0/Download/GStore'),
      throwsA(
        isA<LocalStorageException>()
            .having((e) => e.code, 'code', 'permission_required')
            .having((e) => e.message, 'message', '需要所有文件访问权限'),
      ),
    );
    await expectLater(
      platform.getLayout(),
      throwsA(
        isA<LocalStorageException>()
            .having((e) => e.code, 'code', 'permission_required'),
      ),
    );
  });

  test('MissingPluginException maps to unsupported', () async {
    installHandler((call) async {
      throw MissingPluginException('no implementation');
    });

    await expectLater(
      platform.getLayout(),
      throwsA(
        isA<LocalStorageException>()
            .having((e) => e.code, 'code', 'unsupported'),
      ),
    );
    await expectLater(
      platform.setAllowedExternalRoots(const <String>['/tmp/a']),
      throwsA(
        isA<LocalStorageException>()
            .having((e) => e.code, 'code', 'unsupported'),
      ),
    );
  });

  group('friendlyStoragePath', () {
    const layout = StorageLayout(
      sdkInt: 34,
      primaryRoot: '/storage/emulated/0',
      publicDownloadsDir: '/storage/emulated/0/Download',
      appExternalDownloadsDir:
          '/storage/emulated/0/Android/data/com.suno2.gstore/files/Download',
      volumes: <StorageVolume>[
        StorageVolume(
          label: '内部存储',
          path: '/storage/emulated/0',
          removable: false,
        ),
        StorageVolume(
          label: 'SD 卡',
          path: '/storage/1A2B-3C4D',
          removable: true,
        ),
      ],
      appRoots: <String>['/storage/emulated/0/Android/data/com.suno2.gstore'],
      hasSharedStorageAccess: true,
      requiresAllFilesAccess: true,
    );

    test('uses longest matching volume root with breadcrumb segments', () {
      expect(
        friendlyStoragePath('/storage/emulated/0/Download/GStore', layout),
        '内部存储 › Download › GStore',
      );
      expect(
        friendlyStoragePath('/storage/1A2B-3C4D/GStore/APK', layout),
        'SD 卡 › GStore › APK',
      );
      expect(
        friendlyStoragePath('/storage/emulated/0', layout),
        '内部存储',
      );
      expect(
        friendlyStoragePath('/storage/emulated/0/', layout),
        '内部存储',
      );
    });

    test('treats /sdcard as primary root alias', () {
      expect(
        friendlyStoragePath('/sdcard/Download/GStore', layout),
        '内部存储 › Download › GStore',
      );
      expect(friendlyStoragePath('/sdcard', layout), '内部存储');
    });

    test('falls back to primaryRoot label when not in volumes', () {
      const noVolumes = StorageLayout(
        sdkInt: 30,
        primaryRoot: '/storage/emulated/0',
        publicDownloadsDir: '/storage/emulated/0/Download',
        appExternalDownloadsDir: null,
        volumes: <StorageVolume>[],
        appRoots: <String>[],
        hasSharedStorageAccess: true,
        requiresAllFilesAccess: true,
      );
      expect(
        friendlyStoragePath('/storage/emulated/0/Download', noVolumes),
        '内部存储 › Download',
      );
    });

    test('does not match sibling prefixes and returns original otherwise', () {
      expect(
        friendlyStoragePath('/storage/emulated/00/other', layout),
        '/storage/emulated/00/other',
      );
      expect(
        friendlyStoragePath('/data/local/tmp/file', layout),
        '/data/local/tmp/file',
      );
    });
  });
}
