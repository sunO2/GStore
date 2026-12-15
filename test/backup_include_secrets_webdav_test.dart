// ignore_for_file: deprecated_member_use
// WS-C: includeSecrets must propagate through BackupOptions on every export
// path (local, compressed, WebDAV) with safe default false.
import 'dart:async';
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_storage.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/event/database_event.dart';
import 'package:gstore/core/model/BackupData.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/backup_service.dart';
import 'package:gstore/core/webdav/webdav_client.dart';
import 'package:gstore/core/webdav/webdav_config.dart';
import 'package:gstore/core/webdav/webdav_service.dart';
import 'package:gstore/core/webdav/webdav_task_manager.dart';
import 'package:gstore/page/backup/logic.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'support/added_apps_read_seams.dart';

const String _webdavPassword = 'ws-c-webdav-secret';
const String _agentApiKey = 'sk-ws-c-agent-secret';

class _FakeWebDavClient extends WebDavClient {
  _FakeWebDavClient() : super(_config);

  static final WebDavConfig _config = WebDavConfig(
    url: 'https://dav.example',
    username: 'alice',
    password: _webdavPassword,
    backupPath: '/GStore',
  );

  Uint8List? uploadedData;
  String? uploadedPath;

  @override
  Future<void> ensureDirectory(String dirPath) async {}

  @override
  Future<String> uploadFile(
    String remotePath,
    Uint8List data, {
    int maxRetries = 3,
  }) async {
    uploadedPath = remotePath;
    uploadedData = data;
    return remotePath;
  }
}

class _CapturingWebDavService implements IWebDavService {
  int uploadCalls = 0;
  BackupOptions? lastOptions;
  bool? lastIncludeAppConfig;

  @override
  Future<bool> testWebDavConnection(WebDavConfig config) async => true;

  @override
  Future<List<WebDavFile>> listFiles(String dirPath, {String? pattern}) async =>
      const [];

  @override
  Future<String> uploadToWebDav({
    required WebDavConfig config,
    bool compressed = true,
    BackupOptions? options,
    List<ChannelType>? channels,
    bool includeAppConfig = false,
    BackupLogCallback? onLog,
  }) async {
    uploadCalls++;
    lastOptions = options;
    lastIncludeAppConfig = includeAppConfig;
    return '/GStore/x.tar.gz';
  }

  @override
  Future<BackupImportResult> downloadFromWebDav({
    required WebDavConfig config,
    required String remotePath,
    BackupImportMode mode = BackupImportMode.merge,
    bool restoreAppConfig = true,
    BackupLogCallback? onLog,
  }) async =>
      BackupImportResult();
}

Archive _decodeArchive(Uint8List bytes) =>
    TarDecoder().decodeBytes(gzip.decode(bytes));

Map<String, dynamic> _appsJson(Uint8List bytes) {
  final archive = _decodeArchive(bytes);
  for (final file in archive.files) {
    if (file.name != 'apps.json') continue;
    final content = file.content;
    final fileBytes = content is Uint8List
        ? content
        : Uint8List.fromList(content as List<int>);
    return jsonDecode(utf8.decode(fileBytes)) as Map<String, dynamic>;
  }
  throw StateError('apps.json not found');
}

String _archiveText(Uint8List bytes) {
  final archive = _decodeArchive(bytes);
  final buffer = StringBuffer();
  for (final file in archive.files) {
    final content = file.content;
    final fileBytes = content is Uint8List
        ? content
        : Uint8List.fromList(content as List<int>);
    buffer.writeln(utf8.decode(fileBytes, allowMalformed: true));
  }
  return buffer.toString();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    PackageInfo.setMockInitialValues(
      appName: 'GStore',
      packageName: 'com.gstore',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
      installerStore: null,
    );
    DatabaseEventBus.instance;
  });

  Future<void> seedConfig() async {
    await ConfigService.instance.set(
      ConfigKeys.webdavUrl,
      'https://dav.example',
    );
    await ConfigService.instance.set(ConfigKeys.webdavUsername, 'alice');
    await ConfigService.instance.set(
      ConfigKeys.webdavPassword,
      _webdavPassword,
    );
    await ConfigService.instance.set(ConfigKeys.webdavBackupPath, '/GStore');
    await ConfigService.instance.set(ConfigKeys.webdavEnableHttps, true);
    await ConfigService.instance.set(ConfigKeys.agentModels, <dynamic>[
      <String, dynamic>{
        'id': 'm1',
        'name': 'Model 1',
        'provider': 'google',
        'apiKey': _agentApiKey,
        'model': 'gemini',
        'baseUrl': '',
      },
    ]);
    await ConfigService.instance.set(ConfigKeys.agentSelectedModelId, 'm1');
  }

  Future<void> initConfigForTest() async {
    ConfigStore.instance.resetForTest();
    await ConfigStore.instance.initialize(storages: [
      MemoryConfigStorage(),
      MemoryConfigStorage(),
    ]);
    ConfigService.instance.registerModule(AppCoreConfigModule());
    await seedConfig();
  }

  late InMemoryAddedAppsBackend backend;
  late BackupService service;

  setUp(() async {
    await initConfigForTest();

    backend = InMemoryAddedAppsBackend();
    AddedAppsFacade.backendOverride = backend;
    backend.seed('github', 'a/b', addTime: 1000);

    service = BackupService.instance;
    service.setTestInitialized();
    service.debugResetImportLimits();

    await ModuleManager.instance.clear();
    ModuleManager.instance.bind<IBackupService>(service);
  });

  tearDown(() async {
    WebDavTaskManager.instance.finish(WebDavTaskType.upload);
    WebDavTaskManager.instance.finish(WebDavTaskType.download);
    AddedAppsFacade.backendOverride = null;
    service.debugResetImportLimits();
    await ModuleManager.instance.clear();
  });

  group('BackupService options.includeSecrets', () {
    test(
        'default/options/compressed export share the same includeSecrets policy',
        () async {
      final defaultData = await service.exportData(includeAppConfig: true);
      expect(defaultData.metadata.options.includeSecrets, isFalse);
      final defaultText = jsonEncode(defaultData.toJson());
      expect(defaultText.contains(_webdavPassword), isFalse);
      expect(defaultText.contains(_agentApiKey), isFalse);

      final optInData = await service.exportData(
        options: const BackupOptions(includeSecrets: true),
        includeAppConfig: true,
      );
      expect(optInData.metadata.options.includeSecrets, isTrue);
      final optInText = jsonEncode(optInData.toJson());
      expect(optInText.contains(_webdavPassword), isTrue);
      expect(optInText.contains(_agentApiKey), isTrue);

      // Explicit named includeSecrets:true wins over options.includeSecrets:false.
      final explicitData = await service.exportData(
        options: const BackupOptions(includeSecrets: false),
        includeAppConfig: true,
        includeSecrets: true,
      );
      final explicitText = jsonEncode(explicitData.toJson());
      expect(explicitText.contains(_webdavPassword), isTrue);
      expect(explicitText.contains(_agentApiKey), isTrue);

      final defaultCompressed =
          await service.exportCompressedBackup(includeAppConfig: true);
      expect(
        _appsJson(defaultCompressed)['metadata']['options']['includeSecrets'],
        isFalse,
      );
      final defaultArchiveText = _archiveText(defaultCompressed);
      expect(defaultArchiveText.contains(_webdavPassword), isFalse);
      expect(defaultArchiveText.contains(_agentApiKey), isFalse);

      final optInCompressed = await service.exportCompressedBackup(
        options: const BackupOptions(includeSecrets: true),
        includeAppConfig: true,
      );
      expect(
        _appsJson(optInCompressed)['metadata']['options']['includeSecrets'],
        isTrue,
      );
      final optInArchiveText = _archiveText(optInCompressed);
      expect(optInArchiveText.contains(_webdavPassword), isTrue);
      expect(optInArchiveText.contains(_agentApiKey), isTrue);
    });
  });

  group('BackupLogic local export options', () {
    test('local archive forwards includeSecrets in BackupOptions', () async {
      final logic = BackupLogic();
      await Future<void>.delayed(Duration.zero);
      expect(logic.state.includeSecrets, isFalse);

      final defaultArchive = await logic.buildLocalBackupArchive();
      expect(
        _appsJson(defaultArchive.bytes)['metadata']['options']
            ['includeSecrets'],
        isFalse,
      );
      final defaultText = _archiveText(defaultArchive.bytes);
      expect(defaultText.contains(_webdavPassword), isFalse);
      expect(defaultText.contains(_agentApiKey), isFalse);

      logic.toggleIncludeSecrets(true);
      final optInArchive = await logic.buildLocalBackupArchive();
      expect(
        _appsJson(optInArchive.bytes)['metadata']['options']['includeSecrets'],
        isTrue,
      );
      final optInText = _archiveText(optInArchive.bytes);
      expect(optInText.contains(_webdavPassword), isTrue);
      expect(optInText.contains(_agentApiKey), isTrue);
    });
  });

  group('WebDavService upload options.includeSecrets', () {
    test('uploaded archive excludes secrets by default and includes on opt-in',
        () async {
      final client = _FakeWebDavClient();
      final webdav = WebDavService(service, clientFactory: (_) => client);
      final config = WebDavConfig(
        url: 'https://dav.example',
        username: 'alice',
        password: _webdavPassword,
        backupPath: '/GStore',
      );

      await webdav.uploadToWebDav(
        config: config,
        options: const BackupOptions(includeAppConfig: true),
        includeAppConfig: true,
      );
      final defaultBytes = client.uploadedData!;
      expect(
        _appsJson(defaultBytes)['metadata']['options']['includeSecrets'],
        isFalse,
      );
      final defaultText = _archiveText(defaultBytes);
      expect(defaultText.contains(_webdavPassword), isFalse);
      expect(defaultText.contains(_agentApiKey), isFalse);

      await webdav.uploadToWebDav(
        config: config,
        options: const BackupOptions(
          includeSecrets: true,
          includeAppConfig: true,
        ),
        includeAppConfig: true,
      );
      final optInBytes = client.uploadedData!;
      expect(
        _appsJson(optInBytes)['metadata']['options']['includeSecrets'],
        isTrue,
      );
      final optInText = _archiveText(optInBytes);
      expect(optInText.contains(_webdavPassword), isTrue);
      expect(optInText.contains(_agentApiKey), isTrue);
    });
  });

  group('BackupLogic WebDAV upload options', () {
    testWidgets('uploadToWebDav forwards includeSecrets options and logs truth',
        (tester) async {
      // Re-initialize ConfigService inside testWidgets' FakeAsync zone so the
      // hydrated future does not come from the setUp zone.
      await initConfigForTest();
      final fakeWebdav = _CapturingWebDavService();
      ModuleManager.instance.bind<IWebDavService>(fakeWebdav);

      await tester.pumpWidget(MaterialApp(
        scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
        home: const Scaffold(body: SizedBox()),
      ));
      final context = tester.element(find.byType(Scaffold));

      final logic = BackupLogic();
      await tester.pump();

      Future<void> pumpUntil(bool Function() condition) async {
        for (var i = 0; i < 40 && !condition(); i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      unawaited(logic.uploadToWebDav(context));
      await pumpUntil(() => fakeWebdav.uploadCalls == 1);
      await pumpUntil(() => find.text('完成').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));

      expect(fakeWebdav.uploadCalls, 1);
      expect(fakeWebdav.lastOptions, isNotNull);
      expect(fakeWebdav.lastOptions!.includeSecrets, isFalse);
      expect(fakeWebdav.lastIncludeAppConfig, isTrue);
      expect(
        find.text('提示：本次备份不包含敏感凭据（安全默认）'),
        findsOneWidget,
      );

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(logic.state.isUploadingWebDav, isFalse);

      logic.toggleIncludeSecrets(true);
      unawaited(logic.uploadToWebDav(context));
      await pumpUntil(() => fakeWebdav.uploadCalls == 2);
      await pumpUntil(() => find.text('完成').evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 300));

      expect(fakeWebdav.lastOptions!.includeSecrets, isTrue);
      expect(fakeWebdav.lastIncludeAppConfig, isTrue);
      expect(
        find.text('提示：本次备份将包含敏感凭据（明文）'),
        findsOneWidget,
      );

      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(logic.state.isUploadingWebDav, isFalse);
    });
  });
}
