/// Agent Bridge 设置与令牌存储。
///
/// 不走 Rust 配置注册表：端口开关属于宿主级调试能力，先按独立文件存放，
/// 避免为了一个开关改动 `schema.rs` 与 Dart 镜像的全部校验。稳定后再迁移。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 端口服务设置。
class AgentBridgeSettings {
  const AgentBridgeSettings({
    this.enabled = false,
    this.port = defaultPort,
    this.bindAny = false,
    this.allowMutations = false,
  });

  /// 默认端口（与本地模型端点 18321 相邻）。
  static const int defaultPort = 18322;

  /// 是否随模块启动自动开启。
  final bool enabled;

  /// 监听端口；被占用时服务会回退随机端口。
  final int port;

  /// 是否绑定 `0.0.0.0`（默认只绑回环）。
  final bool bindAny;

  /// 是否允许外部请求触发写操作（下载/安装/改配置等）。
  final bool allowMutations;

  AgentBridgeSettings copyWith({
    bool? enabled,
    int? port,
    bool? bindAny,
    bool? allowMutations,
  }) {
    return AgentBridgeSettings(
      enabled: enabled ?? this.enabled,
      port: port ?? this.port,
      bindAny: bindAny ?? this.bindAny,
      allowMutations: allowMutations ?? this.allowMutations,
    );
  }

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'port': port,
    'bindAny': bindAny,
    'allowMutations': allowMutations,
  };

  factory AgentBridgeSettings.fromJson(Map<String, dynamic> json) {
    final rawPort = (json['port'] as num?)?.toInt() ?? defaultPort;
    return AgentBridgeSettings(
      enabled: json['enabled'] as bool? ?? false,
      // 非法端口回退默认，避免 UI 误输入导致服务起不来。
      port: rawPort >= 1024 && rawPort <= 65535 ? rawPort : defaultPort,
      bindAny: json['bindAny'] as bool? ?? false,
      allowMutations: json['allowMutations'] as bool? ?? false,
    );
  }

  /// 读取设置；文件不存在/损坏时返回默认值（默认关闭）。
  static Future<AgentBridgeSettings> load() async {
    try {
      final file = await _settingsFile();
      if (!file.existsSync()) return const AgentBridgeSettings();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return AgentBridgeSettings.fromJson(decoded);
      }
      if (decoded is Map) {
        return AgentBridgeSettings.fromJson(
          decoded.map((key, value) => MapEntry(key.toString(), value)),
        );
      }
    } catch (error) {
      debugPrint('AgentBridgeSettings: 读取设置失败 - $error');
    }
    return const AgentBridgeSettings();
  }

  Future<void> save() async {
    final file = await _settingsFile();
    await file.writeAsString(jsonEncode(toJson()), flush: true);
  }

  /// 读取或创建 Bearer token；跨启动保持不变。
  static Future<String> loadOrCreateToken() async {
    final file = await _tokenFile();
    try {
      if (file.existsSync()) {
        final token = (await file.readAsString()).trim();
        if (token.isNotEmpty) return token;
      }
    } catch (error) {
      debugPrint('AgentBridgeSettings: 读取 token 失败 - $error');
    }
    return rotateToken();
  }

  /// 轮换 token（旧 token 立即失效）。
  static Future<String> rotateToken() async {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final token = base64UrlEncode(bytes);
    final file = await _tokenFile();
    await file.writeAsString(token, flush: true);
    return token;
  }

  static Future<Directory> _directory() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'agent_bridge'));
    if (!dir.existsSync()) dir.createSync(recursive: true);
    return dir;
  }

  static Future<File> _settingsFile() async =>
      File(p.join((await _directory()).path, 'settings.json'));

  static Future<File> _tokenFile() async =>
      File(p.join((await _directory()).path, '.token'));
}
