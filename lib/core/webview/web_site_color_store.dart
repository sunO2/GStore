import 'dart:convert';

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 站点主色缓存（host → 颜色）。
///
/// 取色要等页面加载完再跑 JS，直接等结果会让底栏先显示主题色再跳变；
/// 缓存住之后下次打开同一个站点可以立刻上色。最多 [maxEntries] 个域名，
/// 超出后丢最久没用的那个。
class WebSiteColorStore {
  WebSiteColorStore._();

  static final WebSiteColorStore instance = WebSiteColorStore._();

  static const String _key = 'web_site_colors_v1';
  static const int maxEntries = 240;

  final Map<String, Color> _colors = <String, Color>{};
  bool _loaded = false;

  bool get isLoaded => _loaded;
  int get length => _colors.length;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    _colors
      ..clear()
      ..addAll(_decode(raw));
    _loaded = true;
  }

  /// 某个站点缓存的主色；读一次会把该站点挪到「最近使用」。
  Color? colorFor(String host) {
    final key = _normalizeHost(host);
    if (key.isEmpty) return null;
    final color = _colors.remove(key);
    if (color == null) return null;
    _colors[key] = color;
    return color;
  }

  Future<void> put(String host, Color color) async {
    final key = _normalizeHost(host);
    if (key.isEmpty) return;
    if (_colors[key] == color) {
      // 已经在末尾且值没变，不用重写磁盘。
      if (_colors.keys.last == key) return;
    }
    _colors.remove(key);
    _colors[key] = color;
    while (_colors.length > maxEntries) {
      _colors.remove(_colors.keys.first);
    }
    await _persist();
  }

  /// 删掉某个域名的缓存（探测确认没有颜色时用来清理脏数据）。
  Future<void> remove(String host) async {
    final key = _normalizeHost(host);
    if (key.isEmpty || _colors.remove(key) == null) return;
    await _persist();
  }

  Future<void> clear() async {
    _colors.clear();
    await _persist();
  }

  /// 测试用：重置内存与持久化。
  @visibleForTesting
  Future<void> debugReset() async {
    _colors.clear();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  String _normalizeHost(String host) =>
      host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        for (final entry in _colors.entries) entry.key: entry.value.toARGB32(),
      }),
    );
  }

  Map<String, Color> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final out = <String, Color>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        if (key.isEmpty) continue;
        final value = (entry.value as num?)?.toInt();
        if (value == null) continue;
        out[key] = Color(value);
      }
      return out;
    } catch (_) {
      return const {};
    }
  }
}
