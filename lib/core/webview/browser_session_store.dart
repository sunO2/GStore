import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一个被持久化的标签页。
class BrowserSessionTab {
  const BrowserSessionTab({
    required this.id,
    this.url,
    this.title = '',
    this.thumbFile = '',
  });

  final int id;

  /// `null` 表示主页（不是 `https://gstore.home`，恢复时重新加载主页）。
  final String? url;
  final String title;

  /// `web_tabs/` 下的缩略图文件名；空表示没有。
  final String thumbFile;

  Map<String, Object?> toJson() => {
        'id': id,
        'url': url,
        'title': title,
        'thumb': thumbFile,
      };

  factory BrowserSessionTab.fromJson(Map<String, Object?> json) {
    final rawUrl = json['url']?.toString().trim() ?? '';
    return BrowserSessionTab(
      id: (json['id'] as num?)?.toInt() ?? 0,
      url: rawUrl.isEmpty ? null : rawUrl,
      title: json['title']?.toString() ?? '',
      thumbFile: json['thumb']?.toString() ?? '',
    );
  }
}

class BrowserSession {
  const BrowserSession({this.tabs = const [], this.active = 0});

  final List<BrowserSessionTab> tabs;
  final int active;

  bool get isEmpty => tabs.isEmpty;
}

/// 浏览器标签页会话的持久化。
///
/// 选型说明：这部分是纯 UI 状态（几个标签页 + 标题 + 小缩略图），只有浏览器
/// 自己读写，没有跨模块/跨进程消费者，所以放 Dart（prefs + 文件）而不是 Rust
/// 内核库。内核库面向应用清单/下载/模块这类需要迁移和一致性的事务数据；
/// 为几 KB 的会话新增一组 FRB 接口 + 迁移不划算。以后要是 AI 助手需要读
/// 「当前打开着哪些标签页」，再迁到内核库。
class BrowserSessionStore {
  BrowserSessionStore._();

  static final BrowserSessionStore instance = BrowserSessionStore._();

  static const String _key = 'web_browser_session_v1';

  /// 恢复上限：再多也没意义，用户不会一次开几十个。
  static const int maxTabs = 8;

  BrowserSession _session = const BrowserSession();
  Directory? _directory;
  bool _loaded = false;

  Future<BrowserSession> load({bool force = false}) async {
    if (_loaded && !force) return _session;
    // 只读 prefs：缩略图目录（path_provider）单独加载，避免它拖慢/阻塞恢复。
    final prefs = await SharedPreferences.getInstance();
    var tabs = <BrowserSessionTab>[];
    var active = 0;
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final list = decoded['tabs'];
          if (list is List) {
            tabs = [
              for (final item in list)
                if (item is Map)
                  BrowserSessionTab.fromJson(
                    item.map((key, value) => MapEntry(key.toString(), value)),
                  ),
            ];
          }
          active = (decoded['active'] as num?)?.toInt() ?? 0;
        }
      } catch (error) {
        debugPrint('BrowserSessionStore: 解析失败 - $error');
        tabs = [];
      }
    }
    if (tabs.length > maxTabs) {
      tabs = tabs.sublist(0, maxTabs);
      active = active.clamp(0, tabs.length - 1);
    }
    _session = BrowserSession(
      tabs: tabs,
      active: tabs.isEmpty ? 0 : active.clamp(0, tabs.length - 1),
    );
    _loaded = true;
    return _session;
  }

  /// 读回缩略图（按 tab id 索引）。目录不可用时返回空，不影响会话恢复。
  Future<Map<int, Uint8List>> readThumbnails(
    List<BrowserSessionTab> tabs,
  ) async {
    try {
      await _ensureDirectory();
    } catch (error) {
      debugPrint('BrowserSessionStore: 缩略图目录不可用 - $error');
      return const {};
    }
    final result = <int, Uint8List>{};
    for (final tab in tabs) {
      final bytes = _readThumbnail(tab.thumbFile);
      if (bytes != null) result[tab.id] = bytes;
    }
    return result;
  }

  Future<void> save({
    required List<BrowserSessionTab> tabs,
    required int active,
  }) async {
    final trimmed = tabs.length > maxTabs ? tabs.sublist(0, maxTabs) : tabs;
    final safeActive =
        trimmed.isEmpty ? 0 : active.clamp(0, trimmed.length - 1);
    _session = BrowserSession(tabs: trimmed, active: safeActive);
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _key,
      jsonEncode({
        'version': 1,
        'active': safeActive,
        'tabs': [for (final tab in trimmed) tab.toJson()],
      }),
    );
    await _cleanupOrphanThumbnails(trimmed);
  }

  Future<void> clear() async {
    _session = const BrowserSession();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    try {
      final directory = _directory;
      if (directory != null && directory.existsSync()) {
        await directory.delete(recursive: true);
      }
    } catch (_) {
      // 清理失败不影响主流程。
    }
    _directory = null;
  }

  /// 写入缩略图并返回文件名（失败返回空串）。
  Future<String> saveThumbnail(int tabId, Uint8List bytes) async {
    try {
      final directory = await _ensureDirectory();
      final name = 'tab_${tabId}_${DateTime.now().millisecondsSinceEpoch}.png';
      final file = File('${directory.path}/$name');
      await file.writeAsBytes(bytes, flush: true);
      return name;
    } catch (error) {
      debugPrint('BrowserSessionStore: 写缩略图失败 - $error');
      return '';
    }
  }

  Uint8List? _readThumbnail(String name) {
    if (name.isEmpty) return null;
    final directory = _directory;
    if (directory == null) return null;
    try {
      final file = File('${directory.path}/$name');
      if (!file.existsSync()) return null;
      return file.readAsBytesSync();
    } catch (_) {
      return null;
    }
  }

  /// 删掉没有再被任何标签页引用的缩略图，避免目录越滚越大。
  Future<void> _cleanupOrphanThumbnails(
    List<BrowserSessionTab> tabs,
  ) async {
    final directory = _directory;
    if (directory == null || !directory.existsSync()) return;
    final keep = {for (final tab in tabs) tab.thumbFile};
    // 刚写入、还没被本轮 JSON 引用的文件先留着（写图和落盘是并发的）。
    final cutoff = DateTime.now()
        .subtract(const Duration(minutes: 10))
        .millisecondsSinceEpoch;
    try {
      await for (final entity in directory.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (keep.contains(name)) continue;
        final stat = entity.statSync();
        if (stat.modified.millisecondsSinceEpoch >= cutoff) continue;
        await entity.delete();
      }
    } catch (_) {
      // 忽略清理异常。
    }
  }

  Future<Directory> _ensureDirectory() async {
    final cached = _directory;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/web_tabs');
    await directory.create(recursive: true);
    _directory = directory;
    return directory;
  }

  @visibleForTesting
  void debugSetDirectory(Directory directory) {
    _directory = directory;
  }

  @visibleForTesting
  Future<void> debugReset() async {
    await clear();
  }
}
