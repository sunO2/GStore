// WS-C regression tests:
// - S3: default backup exports omit WebDAV password / Agent apiKey / sensitive
//   script envs; explicit includeSecrets=true includes them; legacy import
//   still works and emits a non-leaking security advisory.
// - P2.2: backup archive import rejects oversized compressed/decompressed
//   payloads, too many tar entries, and oversized single entries.
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/config/config_store.dart';
import 'package:gstore/core/event/database_event.dart';
import 'package:gstore/core/model/BackupData.dart';
import 'package:gstore/core/module/interfaces/service_interfaces.dart';
import 'package:gstore/core/module/module_manager.dart';
import 'package:gstore/core/service/backup_service.dart';
import 'package:gstore/page/backup/logic.dart';
import 'package:gstore/page/backup/state.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/added_apps_read_seams.dart';

const String _webdavPassword = 'ws-c-webdav-secret';
const String _agentApiKey = 'sk-ws-c-agent-secret';

void main() {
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

  late InMemoryAddedAppsBackend backend;
  late BackupService service;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ConfigStore.instance.initialize();
    ConfigService.instance.registerModule(AppCoreConfigModule());

    backend = InMemoryAddedAppsBackend();
    AddedAppsFacade.backendOverride = backend;
    backend.seed('github', 'a/b', addTime: 1000);

    service = BackupService.instance;
    service.setTestInitialized();
    service.debugResetImportLimits();
    ModuleManager.instance.bind<IBackupService>(service);
  });

  tearDown(() {
    AddedAppsFacade.backendOverride = null;
    service.debugResetImportLimits();
  });

  Future<void> seedSecrets() async {
    await ConfigService.instance.set(ConfigKeys.webdavUrl, 'https://dav.example');
    await ConfigService.instance.set(ConfigKeys.webdavUsername, 'alice');
    await ConfigService.instance.set(ConfigKeys.webdavPassword, _webdavPassword);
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

  Uint8List buildTarGz(Map<String, List<int>> entries) {
    final archive = Archive();
    for (final entry in entries.entries) {
      archive.addFile(
        ArchiveFile(entry.key, entry.value.length, entry.value),
      );
    }
    return Uint8List.fromList(gzip.encode(TarEncoder().encode(archive)));
  }

  Map<String, dynamic> appsJson({Map<String, dynamic>? appConfig}) {
    return BackupData(
      metadata: BackupMetadata(
        version: BackupVersion.v2_1,
        exportDate: DateTime(2026, 1, 1),
        appVersion: '1.0.0',
        totalApps: 1,
        channelCounts: const <String, int>{'github': 1},
        options: const BackupOptions(),
      ),
      apps: const <BackupAppItem>[
        BackupAppItem(
          channelId: 'github',
          appId: 'a/b',
          appName: 'a/b',
          addTime: 1000,
          sortOrder: 0,
          isEnabled: true,
        ),
      ],
      appConfig: appConfig,
    ).toJson();
  }

  group('WS-C S3: 备份默认不导出敏感凭据', () {
    test('default export strips WebDAV password and Agent apiKey everywhere',
        () async {
      await seedSecrets();

      final data = await service.exportData(includeAppConfig: true);
      final encoded = jsonEncode(data.toJson());
      expect(encoded.contains(_webdavPassword), isFalse,
          reason: 'default export leaked WebDAV password');
      expect(encoded.contains(_agentApiKey), isFalse,
          reason: 'default export leaked Agent apiKey');

      final appConfig = data.appConfig!;
      final configs = appConfig['configs'] as Map<String, dynamic>;
      expect(configs.containsKey(ConfigKeys.webdavPassword), isFalse);
      expect(configs.containsKey(LegacyConfigKeys.webdavPassword), isFalse);
      final legacyWebdav = configs[LegacyConfigKeys.webdavConfig] as Map;
      expect(legacyWebdav.containsKey('password'), isFalse);
      final topWebdav = appConfig['webdav_config'] as Map;
      expect(topWebdav.containsKey('password'), isFalse);

      final groupedModels = configs[ConfigKeys.agentModels] as List;
      expect((groupedModels.first as Map).containsKey('apiKey'), isFalse);
      expect((groupedModels.first as Map)['name'], 'Model 1');
      final aliasModels = configs[LegacyConfigKeys.agentModels] as List;
      expect((aliasModels.first as Map).containsKey('apiKey'), isFalse);

      final extras = data.extras!;
      final extraModels = extras['agent_models'] as List;
      expect((extraModels.first as Map).containsKey('apiKey'), isFalse);
      expect((extraModels.first as Map)['name'], 'Model 1');
    });

    test('includeSecrets=true includes credentials (explicit opt-in)', () async {
      await seedSecrets();

      final data = await service.exportData(
        includeAppConfig: true,
        includeSecrets: true,
      );
      final encoded = jsonEncode(data.toJson());
      expect(encoded.contains(_webdavPassword), isTrue);
      expect(encoded.contains(_agentApiKey), isTrue);
      final configs = data.appConfig!['configs'] as Map<String, dynamic>;
      expect(configs[ConfigKeys.webdavPassword], _webdavPassword);
      expect(configs[LegacyConfigKeys.webdavPassword], _webdavPassword);
      expect(
        (configs[LegacyConfigKeys.webdavConfig] as Map)['password'],
        _webdavPassword,
      );
      expect(
        (configs[ConfigKeys.agentModels] as List).first['apiKey'],
        _agentApiKey,
      );
      expect(data.extras!['agent_models'][0]['apiKey'], _agentApiKey);
    });

    test('BackupState default is false; logic toggles and forwards to export',
        () async {
      expect(const BackupState().includeSecrets, isFalse);
      await seedSecrets();

      final logic = BackupLogic();
      await Future<void>.delayed(Duration.zero);
      expect(logic.state.includeSecrets, isFalse);

      final defaultArchive = await logic.buildLocalBackupArchive();
      final defaultText = utf8.decode(gzip.decode(defaultArchive.bytes));
      expect(defaultText.contains(_webdavPassword), isFalse);
      expect(defaultText.contains(_agentApiKey), isFalse);

      logic.toggleIncludeSecrets(true);
      expect(logic.state.includeSecrets, isTrue);
      final optInArchive = await logic.buildLocalBackupArchive();
      final optInText = utf8.decode(gzip.decode(optInArchive.bytes));
      expect(optInText.contains(_webdavPassword), isTrue);
      expect(optInText.contains(_agentApiKey), isTrue);
    });

    test('legacy plaintext secret import still works and warns without leak',
        () async {
      final legacyConfig = <String, dynamic>{
        'version': 1,
        'config_format': 2,
        'configs': <String, dynamic>{
          ConfigKeys.webdavUrl: 'https://dav.example',
          ConfigKeys.webdavUsername: 'alice',
          ConfigKeys.webdavPassword: _webdavPassword,
          LegacyConfigKeys.webdavConfig: <String, dynamic>{
            'url': 'https://dav.example',
            'username': 'alice',
            'password': _webdavPassword,
            'backupPath': '/GStore',
            'enableHttps': true,
          },
        },
        LegacyConfigKeys.webdavConfig: <String, dynamic>{
          'url': 'https://dav.example',
          'username': 'alice',
          'password': _webdavPassword,
        },
      };
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson(appConfig: legacyConfig))),
        'app_config.json': utf8.encode(jsonEncode(legacyConfig)),
      });
      final logs = <String>[];

      final result = await service.importBackupBytes(
        archive,
        restoreAppConfig: false,
        onLog: (message, {isError = false}) => logs.add(message),
      );

      expect(result.success, isTrue);
      expect(result.securityWarnings, isNotEmpty);
      expect(result.securityWarnings.join(), contains('敏感凭据'));
      expect(
        logs.any((line) => line.contains('安全提示') && line.contains('凭据')),
        isTrue,
      );
      expect(logs.join().contains(_webdavPassword), isFalse,
          reason: 'security advisory must not leak the secret value');
    });
  });

  group('WS-C P2.2: 备份解压边界', () {
    Uint8List validArchive() {
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson())),
      });
      return archive;
    }

    Future<void> expectBackupException(Future<Object?> future) async {
      await expectLater(future, throwsA(isA<BackupException>()));
    }

    test('rejects oversized compressed payload', () async {
      final archive = validArchive();
      service.debugMaxCompressedBackupBytes = archive.length - 1;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('rejects gzip bomb / oversized decompressed payload', () async {
      final archive = validArchive();
      service.debugMaxDecompressedBackupBytes = 32;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('rejects too many tar entries', () async {
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson())),
        'extra/1.txt': utf8.encode('1'),
        'extra/2.txt': utf8.encode('2'),
        'extra/3.txt': utf8.encode('3'),
        'extra/4.txt': utf8.encode('4'),
      });
      service.debugMaxBackupTarEntries = 3;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('rejects oversized apps.json', () async {
      final archive = validArchive();
      service.debugMaxAppsJsonBytes = 16;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('rejects oversized channel zip entry', () async {
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson())),
        'channels/big.zip': List<int>.filled(64, 1),
      });
      service.debugMaxChannelZipEntryBytes = 16;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('rejects oversized userscript entry', () async {
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson())),
        'userscripts/big.user.js': List<int>.filled(64, 1),
      });
      service.debugMaxUserScriptEntryBytes = 16;
      await expectBackupException(service.importBackupBytes(archive));
    });

    test('accepts userscript entry larger than old 4MB cap (single script limit)',
        () async {
      // 回归：应用内单个用户脚本上限为 8MB；备份单项限制曾错误设为 4MB，
      // 导致合法保存的 5~8MB 脚本可导出却无法还原。
      const bigScriptBytes = 6368798; // 报告中的失败条目大小
      final archive = buildTarGz({
        'apps.json': utf8.encode(jsonEncode(appsJson())),
        'userscripts/scripts/5a1fdd83.user.js':
            List<int>.filled(bigScriptBytes, 0x2f),
      });

      final result = await service.importBackupBytes(
        archive,
        restoreAppConfig: false,
      );
      expect(result.success, isTrue);
      expect(await backend.totalCount(), 1);
    });
  });
}
