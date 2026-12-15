/// 备份配置导出/敏感凭据检测的纯逻辑辅助。
///
/// 从 `backup_service.dart` 拆出，保持既有导出结构（grouped key + legacy alias
/// + 顶层镜像）与 `includeSecrets` 默认 false 的安全语义不变。
library;

import 'dart:convert';

import 'package:gstore/core/config/config_registry.dart';

/// 备份配置载荷编解码辅助。
class BackupConfigCodec {
  const BackupConfigCodec._();

  /// 递归移除 map 中的敏感字段（`apiKey` / `api_key` / `password` / `token`
  /// / `secret`）。用于默认导出时清洗 Agent 模型列表等嵌套 JSON。
  static Object? stripSensitiveFields(Object? value) {
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key.toString();
        if (isSensitiveFieldName(key)) continue;
        out[key] = stripSensitiveFields(entry.value);
      }
      return out;
    }
    if (value is List) {
      return value.map(stripSensitiveFields).toList();
    }
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
        try {
          final decoded = jsonDecode(value);
          return jsonEncode(stripSensitiveFields(decoded));
        } catch (_) {
          // 非 JSON 字符串原样保留（例如空串/占位文本）。
        }
      }
    }
    return value;
  }

  static bool isSensitiveFieldName(String name) {
    final lowered = name.toLowerCase().replaceAll('-', '_');
    return lowered.contains('apikey') ||
        lowered.contains('api_key') ||
        lowered.contains('password') ||
        lowered.contains('passwd') ||
        lowered.contains('secret') ||
        lowered.contains('token') ||
        lowered.contains('credential');
  }

  /// 脚本渠道环境变量名启发式判定：命中常见凭据命名则默认不导出。
  static bool isSensitiveEnvKey(String key) {
    final lowered = key.toLowerCase().replaceAll('-', '_');
    const markers = <String>[
      'pass',
      'pwd',
      'secret',
      'token',
      'key',
      'auth',
      'credential',
      'cookie',
      'session',
      'private',
      'sign',
      'salt',
      'cert',
    ];
    return markers.any(lowered.contains);
  }

  /// Grouped wire key → legacy alias for keys whose names differ.
  static const Map<String, String> legacyAliasesByWireKey = <String, String>{
    ConfigKeys.themeConfig: LegacyConfigKeys.themeConfig,
    ConfigKeys.themeMode: LegacyConfigKeys.themeMode,
    ConfigKeys.proxyUrl: LegacyConfigKeys.proxyUrl,
    ConfigKeys.catalogUrl: LegacyConfigKeys.catalogUrl,
    ConfigKeys.agentModels: LegacyConfigKeys.agentModels,
    ConfigKeys.agentSelectedModelId: LegacyConfigKeys.agentSelectedModelId,
    ConfigKeys.agentModelCatalog: LegacyConfigKeys.agentModelCatalog,
    ConfigKeys.fdroidSources: LegacyConfigKeys.fdroidSources,
    ConfigKeys.lastSourceId: LegacyConfigKeys.lastSourceId,
    ConfigKeys.selectedChannels: LegacyConfigKeys.selectedChannels,
    ConfigKeys.webdavUrl: LegacyConfigKeys.webdavUrl,
    ConfigKeys.webdavUsername: LegacyConfigKeys.webdavUsername,
    ConfigKeys.webdavPassword: LegacyConfigKeys.webdavPassword,
    ConfigKeys.webdavBackupPath: LegacyConfigKeys.webdavBackupPath,
    ConfigKeys.webdavEnableHttps: LegacyConfigKeys.webdavEnableHttps,
  };

  /// Adds the legacy mirror keys (C16) next to the grouped keys.
  static void addLegacyConfigAliases(
    Map<String, dynamic> configs,
    Map<String, dynamic> grouped,
  ) {
    for (final entry in legacyAliasesByWireKey.entries) {
      if (grouped.containsKey(entry.key)) {
        configs[entry.value] = grouped[entry.key];
      }
    }

    final hasDownload = grouped.keys.any((key) => key.startsWith('download.'));
    if (hasDownload) {
      configs[LegacyConfigKeys.downloadConfig] = <String, dynamic>{
        'multiSegmentEnabled':
            asBool(grouped[ConfigKeys.downloadMultiSegmentEnabled]) ?? true,
        'maxSegments':
            asInt(grouped[ConfigKeys.downloadDefaultConnections]) ?? 8,
        'segmentSizeBytes': 8 * 1024 * 1024,
        'maxConcurrentDownloads':
            asInt(grouped[ConfigKeys.downloadMaxConcurrent]) ?? 3,
        'wifiOnly': asBool(grouped[ConfigKeys.downloadWifiOnly]) ?? false,
        'maxRetryCount': asInt(grouped[ConfigKeys.downloadMaxRetries]) ?? 3,
      };
    }

    final hasUpdate = grouped.keys.any((key) => key.startsWith('update.'));
    if (hasUpdate) {
      final lastCheck =
          nonEmptyString(grouped[ConfigKeys.updateLastCheckTime]);
      final lastVersion =
          nonEmptyString(grouped[ConfigKeys.updateLastUpdatedVersion]);
      configs[LegacyConfigKeys.updateConfig] = <String, dynamic>{
        'channel': nonEmptyString(grouped[ConfigKeys.updateChannel]) ?? 'stable',
        'autoUpdatePolicy':
            legacyAutoUpdatePolicy(grouped[ConfigKeys.updateAutoUpdatePolicy]),
        'ignorePrerelease':
            asBool(grouped[ConfigKeys.updateIgnorePrerelease]) ?? true,
        'silentUpdate': asBool(grouped[ConfigKeys.updateSilentUpdate]) ?? false,
        'checkIntervalHours':
            asInt(grouped[ConfigKeys.updateCheckIntervalHours]) ?? 24,
        'lastCheckTime': lastCheck,
        'lastUpdatedVersion': lastVersion,
      };
    }
  }

  /// Exports WebDAV as the legacy aggregate object (and the top-level mirror).
  ///
  /// 默认（[includeSecrets] false）不写入 password。
  static Map<String, dynamic>? exportWebDavConfig(
    Map<String, dynamic> grouped, {
    bool includeSecrets = false,
  }) {
    final hasWebDav = grouped.keys.any((key) => key.startsWith('webdav.'));
    if (!hasWebDav) return null;
    final config = <String, dynamic>{
      'url': nonEmptyString(grouped[ConfigKeys.webdavUrl]) ?? '',
      'username': nonEmptyString(grouped[ConfigKeys.webdavUsername]) ?? '',
      'backupPath':
          nonEmptyString(grouped[ConfigKeys.webdavBackupPath]) ?? '/GStore',
      'enableHttps': asBool(grouped[ConfigKeys.webdavEnableHttps]) ?? true,
    };
    if (includeSecrets) {
      config['password'] =
          nonEmptyString(grouped[ConfigKeys.webdavPassword]) ?? '';
    }
    return config;
  }

  /// WS-C S3: detects plaintext credentials in legacy backup payloads.
  ///
  /// 返回命中的敏感类别（不返回/记录原始值）。
  static Set<String> detectLegacyPlaintextSecretKinds({
    Map<String, dynamic>? backupAppConfig,
    Map<String, dynamic>? appConfigJson,
    Map<String, dynamic>? extras,
  }) {
    final kinds = <String>{};

    void inspectConfigPayload(Object? payload) {
      if (payload is! Map) return;
      final configs = payload['configs'];
      if (configs is Map) {
        if (hasNonEmptyString(configs[ConfigKeys.webdavPassword]) ||
            hasNonEmptyString(configs[LegacyConfigKeys.webdavPassword])) {
          kinds.add('WebDAV 密码');
        }
        final legacyWebDav = configs[LegacyConfigKeys.webdavConfig];
        if (legacyWebDav is Map &&
            hasNonEmptyString(legacyWebDav['password'])) {
          kinds.add('WebDAV 密码');
        }
        if (containsNonEmptyApiKey(configs[ConfigKeys.agentModels]) ||
            containsNonEmptyApiKey(configs[LegacyConfigKeys.agentModels])) {
          kinds.add('Agent 模型 API Key');
        }
      }
      final topWebDav = payload[LegacyConfigKeys.webdavConfig];
      if (topWebDav is Map && hasNonEmptyString(topWebDav['password'])) {
        kinds.add('WebDAV 密码');
      }
    }

    inspectConfigPayload(backupAppConfig);
    inspectConfigPayload(appConfigJson);

    if (extras != null) {
      if (containsNonEmptyApiKey(extras['agent_models'])) {
        kinds.add('Agent 模型 API Key');
      }
      final jsEnvs = extras['js_envs'];
      if (jsEnvs is Map) {
        outer:
        for (final envRaw in jsEnvs.values) {
          if (envRaw is! Map) continue;
          for (final entry in envRaw.entries) {
            if (!isSensitiveEnvKey(entry.key.toString())) continue;
            if (hasNonEmptyString(entry.value?.toString())) {
              kinds.add('脚本渠道敏感环境变量');
              break outer;
            }
          }
        }
      }
    }

    return kinds;
  }

  static String? nonEmptyString(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return value;
  }

  static bool? asBool(Object? value) => value is bool ? value : null;

  static int? asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return null;
  }

  static String legacyAutoUpdatePolicy(Object? value) {
    return switch (nonEmptyString(value)) {
      'wifi_only' => 'wifiOnly',
      'never' => 'never',
      'always' => 'always',
      _ => 'wifiOnly',
    };
  }

  static bool hasNonEmptyString(Object? value) =>
      value is String && value.trim().isNotEmpty;

  static bool containsNonEmptyApiKey(Object? value) {
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.startsWith('[') || trimmed.startsWith('{')) {
        try {
          return containsNonEmptyApiKey(jsonDecode(value));
        } catch (_) {
          return false;
        }
      }
      return false;
    }
    if (value is List) return value.any(containsNonEmptyApiKey);
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key.toString().toLowerCase().replaceAll('_', '');
        if (key == 'apikey' && hasNonEmptyString(entry.value)) return true;
        if (containsNonEmptyApiKey(entry.value)) return true;
      }
    }
    return false;
  }
}
