import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 地址栏里提交过的搜索词。
///
/// 只保留关键词本身（不含时间），最多 [maxEntries] 条，新的在前；
/// 这些词会在地址栏输入时参与本地检索（可在设置里关掉）。
class WebSearchHistoryStore {
  WebSearchHistoryStore._();

  static final WebSearchHistoryStore instance = WebSearchHistoryStore._();

  static const String _key = 'web_search_history_v1';
  static const int maxEntries = 100;

  final List<String> _entries = <String>[];
  bool _loaded = false;

  List<String> get entries => List.unmodifiable(_entries);
  bool get isLoaded => _loaded;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    _entries
      ..clear()
      ..addAll(_decode(prefs.getString(_key)));
    _loaded = true;
  }

  /// 记录一次搜索（同一个词只保留最新的一份，挪到最前）。
  Future<void> record(String query) async {
    final text = query.trim();
    if (text.isEmpty) return;
    final lower = text.toLowerCase();
    _entries.removeWhere((entry) => entry.toLowerCase() == lower);
    _entries.insert(0, text);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    await _persist();
  }

  Future<void> remove(String query) async {
    _entries.removeWhere((entry) => entry == query);
    await _persist();
  }

  Future<void> clear() async {
    _entries.clear();
    await _persist();
  }

  /// 测试用：重置内存与持久化。
  @visibleForTesting
  Future<void> debugReset() async {
    _entries.clear();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(_entries));
  }

  List<String> _decode(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item?.toString().trim().isNotEmpty ?? false)
            item.toString().trim(),
      ];
    } catch (_) {
      return const [];
    }
  }
}
