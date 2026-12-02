import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 内置浏览器的默认搜索引擎。
enum WebSearchEngine { bing, baidu, google, duckduckgo, custom }

const Map<WebSearchEngine, String> kSearchEngineLabels = {
  WebSearchEngine.bing: '必应',
  WebSearchEngine.baidu: '百度',
  WebSearchEngine.google: 'Google',
  WebSearchEngine.duckduckgo: 'DuckDuckGo',
  WebSearchEngine.custom: '自定义',
};

/// 各引擎的搜索地址模板（`%s` 会被替换为 URL 编码后的关键词）。
const Map<WebSearchEngine, String> kSearchEngineTemplates = {
  WebSearchEngine.bing: 'https://www.bing.com/search?q=%s',
  WebSearchEngine.baidu: 'https://www.baidu.com/s?wd=%s',
  WebSearchEngine.google: 'https://www.google.com/search?q=%s',
  WebSearchEngine.duckduckgo: 'https://duckduckgo.com/?q=%s',
};

/// 电脑模式使用的桌面 UA。
const String kDesktopWebUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

/// 一个可选择的浏览器 UA（内置预设或用户自定义）。
@immutable
class WebUserAgentEntry {
  const WebUserAgentEntry({
    required this.id,
    required this.name,
    required this.value,
    this.builtin = false,
  });

  final String id;
  final String name;
  final String value;

  /// 内置预设不可删除；自定义项可删除。
  final bool builtin;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'value': value,
      };

  factory WebUserAgentEntry.fromJson(Map<String, Object?> json) {
    return WebUserAgentEntry(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      value: json['value']?.toString() ?? '',
    );
  }
}

/// 内置 UA 预设。
const List<WebUserAgentEntry> kWebUserAgentPresets = [
  WebUserAgentEntry(
    id: 'pixel-10',
    name: 'Android · Pixel 10',
    value: 'Mozilla/5.0 (Linux; Android 16; Pixel 10 Pro XL) '
        'AppleWebKit/537.36 (KHTML, like Gecko) '
        'Chrome/140.0.0.0 Mobile Safari/537.36',
    builtin: true,
  ),
  WebUserAgentEntry(
    id: 'ios-18-pro-max',
    name: 'iOS 18 · Pro Max',
    value: 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) '
        'AppleWebKit/605.1.15 (KHTML, like Gecko) '
        'Version/18.0 Mobile/15E148 Safari/604.1',
    builtin: true,
  ),
  WebUserAgentEntry(
    id: 'harmonyos',
    name: 'HarmonyOS',
    value: 'Mozilla/5.0 (Phone; OpenHarmony 5.0)'
        'AppleWebKit/537.36 (KHTML, like Gecko)'
        'Chrome/114.0.0.0 Safari/537.36 ArkWeb/4.1.6.1 '
        'Mobile HuaweiBrowser/5.0.3.351',
    builtin: true,
  ),
];

/// 地址栏搜索可以检索的本地数据源。
enum WebSearchSource { searchHistory, history, bookmarks, topSites }

/// 默认全部开启。
const Set<WebSearchSource> kAllWebSearchSources = {
  WebSearchSource.searchHistory,
  WebSearchSource.history,
  WebSearchSource.bookmarks,
  WebSearchSource.topSites,
};

/// 内置浏览器的可配置项（WebView 环境 / 显示 / 隐私）。
///
/// 后续新增能力（广告拦截、翻译、下载接管等）继续往这里加字段，
/// 通过 [WebViewSettings.copyWith] + JSON 持久化即可，不影响已有配置。
class WebViewSettings {
  const WebViewSettings({
    this.searchEngine = WebSearchEngine.bing,
    this.customSearchTemplate = '',
    this.desktopMode = false,
    this.nightMode = false,
    this.textZoom = 100,
    this.loadImages = true,
    this.javaScriptEnabled = true,
    this.cacheEnabled = true,
    this.thirdPartyCookies = true,
    this.searchSources = kAllWebSearchSources,
    this.siteColorEnabled = true,
    this.userAgent = '',
    this.customUserAgents = const <WebUserAgentEntry>[],
  });

  static const WebViewSettings defaults = WebViewSettings();

  final WebSearchEngine searchEngine;

  /// 自定义搜索模板，必须包含 `%s`。
  final String customSearchTemplate;

  final bool desktopMode;
  final bool nightMode;

  /// 网页正文缩放百分比（70–200）。
  final int textZoom;

  final bool loadImages;
  final bool javaScriptEnabled;
  final bool cacheEnabled;
  final bool thirdPartyCookies;

  /// 地址栏输入时参与本地检索的数据源（设置页可勾选）。
  final Set<WebSearchSource> searchSources;

  /// 底栏/状态栏是否跟随网页取到的主色。
  final bool siteColorEnabled;

  /// 当前选中的浏览器 UA；空串 = 系统默认（或电脑模式）。
  final String userAgent;

  /// 用户添加的自定义 UA（内置预设在 [kWebUserAgentPresets]）。
  final List<WebUserAgentEntry> customUserAgents;

  /// 实际传给 WebView 的 UA；null = 使用系统默认。
  ///
  /// 优先级：显式 UA（预设/自定义）> 电脑模式 > 系统默认。
  String? get effectiveUserAgent {
    final explicit = userAgent.trim();
    if (explicit.isNotEmpty) return explicit;
    return desktopMode ? kDesktopWebUserAgent : null;
  }

  /// 当前 UA 的展示名（找不到时回退为「自定义 UA」/「系统默认」）。
  String get userAgentLabel {
    final ua = userAgent.trim();
    if (ua.isEmpty) return desktopMode ? '电脑模式' : '系统默认';
    for (final entry in [...kWebUserAgentPresets, ...customUserAgents]) {
      if (entry.value == ua) return entry.name;
    }
    return '自定义 UA';
  }

  /// 实际生效的搜索地址模板。
  String get searchTemplate {
    final custom = customSearchTemplate.trim();
    if (searchEngine == WebSearchEngine.custom && custom.contains('%s')) {
      return custom;
    }
    return kSearchEngineTemplates[searchEngine == WebSearchEngine.custom
        ? WebSearchEngine.bing
        : searchEngine]!;
  }

  /// 把关键词拼成搜索地址。
  String searchUrl(String query) =>
      searchTemplate.replaceFirst('%s', Uri.encodeComponent(query.trim()));

  WebViewSettings copyWith({
    WebSearchEngine? searchEngine,
    String? customSearchTemplate,
    bool? desktopMode,
    bool? nightMode,
    int? textZoom,
    bool? loadImages,
    bool? javaScriptEnabled,
    bool? cacheEnabled,
    bool? thirdPartyCookies,
    Set<WebSearchSource>? searchSources,
    bool? siteColorEnabled,
    String? userAgent,
    List<WebUserAgentEntry>? customUserAgents,
  }) {
    return WebViewSettings(
      searchEngine: searchEngine ?? this.searchEngine,
      customSearchTemplate: customSearchTemplate ?? this.customSearchTemplate,
      desktopMode: desktopMode ?? this.desktopMode,
      nightMode: nightMode ?? this.nightMode,
      textZoom: (textZoom ?? this.textZoom).clamp(70, 200),
      loadImages: loadImages ?? this.loadImages,
      javaScriptEnabled: javaScriptEnabled ?? this.javaScriptEnabled,
      cacheEnabled: cacheEnabled ?? this.cacheEnabled,
      thirdPartyCookies: thirdPartyCookies ?? this.thirdPartyCookies,
      searchSources: searchSources ?? this.searchSources,
      siteColorEnabled: siteColorEnabled ?? this.siteColorEnabled,
      userAgent: userAgent ?? this.userAgent,
      customUserAgents: customUserAgents ?? this.customUserAgents,
    );
  }

  Map<String, Object?> toJson() => {
        'searchEngine': searchEngine.name,
        'customSearchTemplate': customSearchTemplate,
        'desktopMode': desktopMode,
        'nightMode': nightMode,
        'textZoom': textZoom,
        'loadImages': loadImages,
        'javaScriptEnabled': javaScriptEnabled,
        'cacheEnabled': cacheEnabled,
        'thirdPartyCookies': thirdPartyCookies,
        'searchSources': [
          for (final source in WebSearchSource.values)
            if (searchSources.contains(source)) source.name,
        ],
        'siteColorEnabled': siteColorEnabled,
        'userAgent': userAgent,
        'customUserAgents': [
          for (final entry in customUserAgents) entry.toJson(),
        ],
      };

  factory WebViewSettings.fromJson(Map<String, Object?> json) {
    final engineName = json['searchEngine']?.toString() ?? '';
    final engine = WebSearchEngine.values.firstWhere(
      (e) => e.name == engineName,
      orElse: () => WebSearchEngine.bing,
    );
    return WebViewSettings(
      searchEngine: engine,
      customSearchTemplate: json['customSearchTemplate']?.toString() ?? '',
      desktopMode: json['desktopMode'] as bool? ?? false,
      nightMode: json['nightMode'] as bool? ?? false,
      textZoom: ((json['textZoom'] as num?)?.toInt() ?? 100).clamp(70, 200),
      loadImages: json['loadImages'] as bool? ?? true,
      javaScriptEnabled: json['javaScriptEnabled'] as bool? ?? true,
      cacheEnabled: json['cacheEnabled'] as bool? ?? true,
      thirdPartyCookies: json['thirdPartyCookies'] as bool? ?? true,
      searchSources: _decodeSearchSources(json['searchSources']),
      siteColorEnabled: _decodeSiteColorEnabled(json),
      userAgent: json['userAgent']?.toString() ?? '',
      customUserAgents: _decodeCustomUserAgents(json['customUserAgents']),
    );
  }
}

/// 浏览器设置的持久化（SharedPreferences）。
class WebViewSettingsStore {
  WebViewSettingsStore._();

  static final WebViewSettingsStore instance = WebViewSettingsStore._();

  static const String _key = 'web_view_settings_v1';

  WebViewSettings _settings = WebViewSettings.defaults;
  bool _loaded = false;

  WebViewSettings get settings => _settings;
  bool get isLoaded => _loaded;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          _settings = WebViewSettings.fromJson(
            decoded.map((key, value) => MapEntry(key.toString(), value)),
          );
        }
      } catch (_) {
        _settings = WebViewSettings.defaults;
      }
    }
    _loaded = true;
  }

  Future<void> save(WebViewSettings next) async {
    _settings = next;
    _loaded = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(next.toJson()));
  }

  Future<void> reset() => save(WebViewSettings.defaults);

  @visibleForTesting
  Future<void> debugReset() async {
    _settings = WebViewSettings.defaults;
    _loaded = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_key);
  }
}

/// 旧的配置里没有这个字段时默认全开；显式存了空数组就是「全都不检索」。
Set<WebSearchSource> _decodeSearchSources(Object? raw) {
  if (raw is! List) return kAllWebSearchSources;
  final out = <WebSearchSource>{};
  for (final item in raw) {
    final name = item?.toString() ?? '';
    for (final source in WebSearchSource.values) {
      if (source.name == name) out.add(source);
    }
  }
  return out;
}

/// 旧配置没有该字段时默认开启；兼容上一版的 `siteColorStrength: 'off'`。
bool _decodeSiteColorEnabled(Map<String, Object?> json) {
  final enabled = json['siteColorEnabled'];
  if (enabled is bool) return enabled;
  final legacy = json['siteColorStrength']?.toString() ?? '';
  if (legacy == 'off') return false;
  return true;
}

/// 自定义 UA 列表：损坏项直接跳过，不影响整个设置加载。
List<WebUserAgentEntry> _decodeCustomUserAgents(Object? raw) {
  if (raw is! List) return const <WebUserAgentEntry>[];
  final out = <WebUserAgentEntry>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final entry = WebUserAgentEntry.fromJson(
      item.map((key, value) => MapEntry(key.toString(), value)),
    );
    if (entry.name.trim().isEmpty || entry.value.trim().isEmpty) continue;
    out.add(WebUserAgentEntry(
      id: entry.id.isEmpty
          ? 'custom-${DateTime.now().microsecondsSinceEpoch}-${out.length}'
          : entry.id,
      name: entry.name.trim(),
      value: entry.value.trim(),
    ));
  }
  return out;
}
