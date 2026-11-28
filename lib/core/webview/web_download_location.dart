import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 浏览器下载的落盘位置。
enum WebDownloadTarget { appDownloads, safDirectory }

const Map<WebDownloadTarget, String> kWebDownloadTargetLabels = {
  WebDownloadTarget.appDownloads: '应用下载目录',
  WebDownloadTarget.safDirectory: '自选文件夹',
};

/// 浏览器下载位置配置。
class WebDownloadLocation {
  const WebDownloadLocation({
    this.target = WebDownloadTarget.appDownloads,
    this.treeUri = '',
    this.label = '',
    this.askEachTime = true,
  });

  static const WebDownloadLocation defaults = WebDownloadLocation();

  final WebDownloadTarget target;

  /// SAF 目录树 URI（`content://...`）。
  final String treeUri;

  /// 目录显示名，只用于 UI。
  final String label;

  /// 每次下载是否先问一次保存位置。
  final bool askEachTime;

  bool get isSaf =>
      target == WebDownloadTarget.safDirectory && treeUri.isNotEmpty;

  String get displayLabel {
    if (!isSaf) return kWebDownloadTargetLabels[WebDownloadTarget.appDownloads]!;
    return label.isEmpty ? '已选文件夹' : label;
  }

  WebDownloadLocation copyWith({
    WebDownloadTarget? target,
    String? treeUri,
    String? label,
    bool? askEachTime,
  }) =>
      WebDownloadLocation(
        target: target ?? this.target,
        treeUri: treeUri ?? this.treeUri,
        label: label ?? this.label,
        askEachTime: askEachTime ?? this.askEachTime,
      );

  Map<String, Object?> toJson() => {
        'target': target.name,
        'treeUri': treeUri,
        'label': label,
        'askEachTime': askEachTime,
      };

  factory WebDownloadLocation.fromJson(Map<String, Object?> json) {
    final name = json['target']?.toString() ?? '';
    final target = WebDownloadTarget.values.firstWhere(
      (item) => item.name == name,
      orElse: () => WebDownloadTarget.appDownloads,
    );
    return WebDownloadLocation(
      target: target,
      treeUri: json['treeUri']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      askEachTime: json['askEachTime'] as bool? ?? true,
    );
  }
}

class WebDownloadLocationStore {
  WebDownloadLocationStore._();

  static final WebDownloadLocationStore instance = WebDownloadLocationStore._();

  static const String _key = 'web_download_location_v1';

  WebDownloadLocation _location = WebDownloadLocation.defaults;
  bool _loaded = false;

  WebDownloadLocation get location => _location;
  bool get isLoaded => _loaded;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _location = WebDownloadLocation.fromJson(
            decoded.map((key, value) => MapEntry(key.toString(), value)),
          );
        }
      } catch (error) {
        debugPrint('WebDownloadLocationStore: 解析失败 - $error');
        _location = WebDownloadLocation.defaults;
      }
    }
    _loaded = true;
  }

  Future<void> save(WebDownloadLocation next) async {
    _location = next;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(next.toJson()));
  }

  Future<void> reset() => save(WebDownloadLocation.defaults);

  @visibleForTesting
  Future<void> debugReset() async {
    _location = WebDownloadLocation.defaults;
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}
