import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 标签页内的一条前进/后退记录。
///
/// WebView 自己不会把历史持久化（重启即丢），这里由浏览器自己记一份，
/// 恢复后即使 WebView 的原生栈是空的，也能靠它继续后退/前进。
class BrowserSessionHistoryEntry {
  const BrowserSessionHistoryEntry({required this.url, this.title = ''});

  final String url;
  final String title;

  Map<String, Object?> toJson() => {
        'url': url,
        if (title.isNotEmpty) 'title': title,
      };

  factory BrowserSessionHistoryEntry.fromJson(Map<String, Object?> json) {
    return BrowserSessionHistoryEntry(
      url: json['url']?.toString() ?? '',
      title: json['title']?.toString() ?? '',
    );
  }
}

/// 一个被持久化的标签页。
class BrowserSessionTab {
  const BrowserSessionTab({
    required this.id,
    this.url,
    this.title = '',
    this.thumbFile = '',
    this.history = const [],
    this.historyIndex = 0,
  });

  /// 单个标签页最多保留多少条前进/后退记录。
  static const int maxHistory = 60;

  final int id;

  /// `null` 表示主页（不是 `https://gstore.home`，恢复时重新加载主页）。
  final String? url;
  final String title;

  /// `web_tabs/` 下的缩略图文件名；空表示没有。
  final String thumbFile;

  /// 标签页内的前进/后退记录（按访问顺序）。
  final List<BrowserSessionHistoryEntry> history;

  /// [history] 里当前停留的位置。
  final int historyIndex;

  Map<String, Object?> toJson() => {
        'id': id,
        'url': url,
        'title': title,
        'thumb': thumbFile,
        if (history.isNotEmpty)
          'history': [for (final e in history) e.toJson()],
        if (history.isNotEmpty) 'historyIndex': historyIndex,
      };

  factory BrowserSessionTab.fromJson(Map<String, Object?> json) {
    final rawUrl = json['url']?.toString().trim() ?? '';
    final rawHistory = json['history'];
    final history = <BrowserSessionHistoryEntry>[];
    if (rawHistory is List) {
      for (final item in rawHistory) {
        if (item is! Map) continue;
        final entry = BrowserSessionHistoryEntry.fromJson(
          item.map((key, value) => MapEntry(key.toString(), value)),
        );
        if (entry.url.trim().isEmpty) continue;
        history.add(entry);
      }
    }
    final trimmed = history.length > maxHistory
        ? history.sublist(history.length - maxHistory)
        : history;
    return BrowserSessionTab(
      id: (json['id'] as num?)?.toInt() ?? 0,
      url: rawUrl.isEmpty ? null : rawUrl,
      title: json['title']?.toString() ?? '',
      thumbFile: json['thumb']?.toString() ?? '',
      history: trimmed,
      historyIndex: trimmed.isEmpty
          ? 0
          : ((json['historyIndex'] as num?)?.toInt() ?? 0)
              .clamp(0, trimmed.length - 1),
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
      final bytes = await _readThumbnail(tab.thumbFile);
      if (bytes != null) result[tab.id] = bytes;
    }
    return result;
  }

  Future<void> save({
    required List<BrowserSessionTab> tabs,
    required int active,
  }) async {
    // 超过上限时从尾部裁，但要保住「当前活动标签」：
    // 否则开满标签时重启后当前窗口直接消失（看起来像会话丢了）。
    var source = tabs;
    var activeIndex = active;
    if (source.length > maxTabs) {
      final keepIndex = activeIndex.clamp(0, source.length - 1);
      final kept = <BrowserSessionTab>[];
      for (var i = 0; i < source.length; i++) {
        if (kept.length >= maxTabs - 1) break;
        if (i == keepIndex) continue;
        kept.add(source[i]);
      }
      kept.add(source[keepIndex]);
      source = kept;
      activeIndex = kept.length - 1;
    }
    final trimmed = [for (final tab in source) _normalizeHistory(tab)];
    final safeActive =
        trimmed.isEmpty ? 0 : activeIndex.clamp(0, trimmed.length - 1);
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

  /// 历史记录超长时丢掉最旧的，索引跟着平移（页面侧也有上限，这里是兜底）。
  static BrowserSessionTab _normalizeHistory(BrowserSessionTab tab) {
    final history = tab.history;
    if (history.isEmpty) return tab;
    var index = tab.historyIndex.clamp(0, history.length - 1);
    if (history.length <= BrowserSessionTab.maxHistory &&
        index == tab.historyIndex) {
      return tab;
    }
    if (history.length > BrowserSessionTab.maxHistory) {
      final overflow = history.length - BrowserSessionTab.maxHistory;
      index = (index - overflow).clamp(0, BrowserSessionTab.maxHistory - 1);
      return BrowserSessionTab(
        id: tab.id,
        url: tab.url,
        title: tab.title,
        thumbFile: tab.thumbFile,
        history: history.sublist(overflow),
        historyIndex: index,
      );
    }
    return BrowserSessionTab(
      id: tab.id,
      url: tab.url,
      title: tab.title,
      thumbFile: tab.thumbFile,
      history: history,
      historyIndex: index,
    );
  }

  Future<void> clear() async {
    _session = const BrowserSession();
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
    try {
      final directory = _directory;
      if (directory != null && await directory.exists()) {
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
      final extension = _imageExtension(bytes);
      final name =
          'tab_${tabId}_${DateTime.now().millisecondsSinceEpoch}.$extension';
      final file = File('${directory.path}/$name');
      await file.writeAsBytes(bytes, flush: true);
      return name;
    } catch (error) {
      debugPrint('BrowserSessionStore: 写缩略图失败 - $error');
      return '';
    }
  }

  /// 按文件头判断缩略图格式（原生截图现在会直接给 JPEG）。
  static String _imageExtension(Uint8List bytes) {
    if (bytes.length >= 3 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xD8 &&
        bytes[2] == 0xFF) {
      return 'jpg';
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 && // R
        bytes[1] == 0x49 && // I
        bytes[2] == 0x46 && // F
        bytes[3] == 0x46 && // F
        bytes[8] == 0x57 && // W
        bytes[9] == 0x45 && // E
        bytes[10] == 0x42 && // B
        bytes[11] == 0x50) {
      return 'webp';
    }
    return 'png';
  }

  Future<Uint8List?> _readThumbnail(String name) async {
    if (name.isEmpty) return null;
    final directory = _directory;
    if (directory == null) return null;
    try {
      final file = File('${directory.path}/$name');
      if (!await file.exists()) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 删掉没有再被任何标签页引用的缩略图，避免目录越滚越大。
  Future<void> _cleanupOrphanThumbnails(
    List<BrowserSessionTab> tabs,
  ) async {
    final directory = _directory;
    if (directory == null || !await directory.exists()) return;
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
        final stat = await entity.stat();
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
