import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:gstore/http/rhttp_adapter.dart';

/// 主页常用网站的 favicon 缓存（内存 + 磁盘）。
///
/// 主页是 `https://gstore.home` 下的本地 HTML，直接写
/// `https://host/favicon.ico` 每次都要重新请求、还会被对方的 404 拖慢。
/// 这里由 Dart 侧统一抓取、校验、落盘，再以 data URI 交给页面。
class WebFaviconStore {
  WebFaviconStore._();

  static final WebFaviconStore instance = WebFaviconStore._();

  static const String _indexKey = 'web_favicons_v1';
  static const Duration _maxAge = Duration(days: 7);
  static const Duration _negativeMaxAge = Duration(days: 1);
  static const int _maxBytes = 256 * 1024;

  final Map<String, _FaviconEntry> _index = <String, _FaviconEntry>{};
  final Set<String> _inFlight = <String>{};
  bool _loaded = false;
  Directory? _directory;

  static Dio? _client;

  /// 是否有缓存可以直接用（未加载时先当作没有，加载完会再渲染一次）。
  bool get isLoaded => _loaded;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    try {
      await _ensureDirectory();
    } catch (error) {
      debugPrint('WebFaviconStore: 缓存目录不可用 - $error');
    }
    final prefs = await SharedPreferences.getInstance();
    _index.clear();
    final raw = prefs.getString(_indexKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final value = entry.value;
            if (value is Map) {
              _index[entry.key.toString()] = _FaviconEntry.fromJson(
                value.map((key, item) => MapEntry(key.toString(), item)),
              );
            }
          }
        }
      } catch (error) {
        debugPrint('WebFaviconStore: 索引解析失败 - $error');
      }
    }
    _loaded = true;
  }

  /// 当前可用的 data URI；过期 / 未命中 / 读盘失败都返回 null。
  String? dataUriFor(String host) {
    final entry = _index[_keyOf(host)];
    if (entry == null || !entry.ok) return null;
    if (_isExpired(entry, _maxAge)) return null;
    final file = _fileFor(entry.file);
    if (file == null || !file.existsSync()) return null;
    try {
      final bytes = file.readAsBytesSync();
      if (bytes.isEmpty) return null;
      return 'data:${entry.mime};base64,${base64Encode(bytes)}';
    } catch (_) {
      return null;
    }
  }

  /// 是否需要去网上抓一次（正缓存 7 天，失败结果缓存 1 天）。
  bool needsFetch(String host) {
    final key = _keyOf(host);
    if (_inFlight.contains(key)) return false;
    final entry = _index[key];
    if (entry == null) return true;
    return _isExpired(entry, entry.ok ? _maxAge : _negativeMaxAge);
  }

  /// 抓取并落盘。返回是否拿到了新的可用图标。
  Future<bool> fetch(String host) async {
    final key = _keyOf(host);
    if (key.isEmpty || _inFlight.contains(key)) return false;
    _inFlight.add(key);
    try {
      final response = await _dio.get<List<int>>(
        'https://$key/favicon.ico',
        options: Options(
          responseType: ResponseType.bytes,
          followRedirects: true,
          validateStatus: (status) => status != null && status < 400,
        ),
      );
      final status = response.statusCode ?? 0;
      final bytes = response.data;
      if (status < 200 || status >= 300 || bytes == null || bytes.isEmpty) {
        await _recordMiss(key);
        return false;
      }
      if (bytes.length > _maxBytes) {
        await _recordMiss(key);
        return false;
      }
      final mime = _mimeOf(response.headers.value(Headers.contentTypeHeader),
          Uint8List.fromList(bytes));
      if (mime == null) {
        // 很多站点对 /favicon.ico 返回 200 + HTML 404 页。
        await _recordMiss(key);
        return false;
      }
      await _persist(key, Uint8List.fromList(bytes), mime);
      return true;
    } catch (error) {
      debugPrint('WebFaviconStore: 抓取 $host 失败 - $error');
      await _recordMiss(key);
      return false;
    } finally {
      _inFlight.remove(key);
    }
  }

  @visibleForTesting
  Future<void> debugPut({
    required String host,
    required Uint8List bytes,
    String mime = 'image/png',
    Duration age = Duration.zero,
    bool ok = true,
  }) async {
    final key = _keyOf(host);
    final file = File('${(await _ensureDirectory()).path}/${_hash(key)}.bin');
    await file.writeAsBytes(bytes);
    _index[key] = _FaviconEntry(
      file: file.uri.pathSegments.last,
      mime: mime,
      at: DateTime.now().subtract(age).millisecondsSinceEpoch,
      ok: ok,
    );
    _loaded = true;
  }

  @visibleForTesting
  void debugSetDirectory(Directory directory) {
    _directory = directory;
  }

  @visibleForTesting
  Future<void> debugReset() async {
    _index.clear();
    _loaded = false;
    _inFlight.clear();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_indexKey);
    try {
      final directory = _directory;
      if (directory != null && directory.existsSync()) {
        await directory.delete(recursive: true);
      }
    } catch (_) {
      // 测试环境允许清理失败。
    }
    _directory = null;
  }

  static Dio get _dio {
    final cached = _client;
    if (cached != null) return cached;
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 8),
        receiveTimeout: const Duration(seconds: 10),
        followRedirects: true,
        maxRedirects: 4,
        headers: const {
          'User-Agent': 'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0.0.0 Mobile Safari/537.36 '
              'GStore/1.0',
          'Accept': 'image/*,*/*;q=0.8',
        },
      ),
    );
    dio.httpClientAdapter = RhttpAdapter(allowBadCertificate: false);
    _client = dio;
    return dio;
  }

  Future<Directory> _ensureDirectory() async {
    final cached = _directory;
    if (cached != null) return cached;
    final support = await getApplicationSupportDirectory();
    final directory = Directory('${support.path}/web_favicons');
    await directory.create(recursive: true);
    _directory = directory;
    return directory;
  }

  File? _fileFor(String name) {
    final directory = _directory;
    if (directory != null) return File('${directory.path}/$name');
    // 索引可能先于目录就绪（load 与首次渲染并发）：同步推一个路径出来，
    // 读不到就当没有缓存。
    return null;
  }

  Future<void> _persist(String key, Uint8List bytes, String mime) async {
    final directory = await _ensureDirectory();
    final file = File('${directory.path}/${_hash(key)}.bin');
    await file.writeAsBytes(bytes, flush: true);
    _index[key] = _FaviconEntry(
      file: file.uri.pathSegments.last,
      mime: mime,
      at: DateTime.now().millisecondsSinceEpoch,
      ok: true,
    );
    await _saveIndex();
  }

  Future<void> _recordMiss(String key) async {
    _index[key] = _FaviconEntry(
      file: '',
      mime: '',
      at: DateTime.now().millisecondsSinceEpoch,
      ok: false,
    );
    await _saveIndex();
  }

  Future<void> _saveIndex() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _indexKey,
      jsonEncode({
        for (final entry in _index.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  bool _isExpired(_FaviconEntry entry, Duration maxAge) =>
      DateTime.now().millisecondsSinceEpoch - entry.at > maxAge.inMilliseconds;

  String _keyOf(String host) =>
      host.trim().toLowerCase().replaceFirst(RegExp(r'^www\.'), '');

  String _hash(String value) {
    var hash = 0x811c9dc5;
    for (final unit in value.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  /// 只信任 `image/*`；类型缺失时用文件头兜底判断。
  String? _mimeOf(String? contentType, Uint8List bytes) {
    final type = (contentType ?? '').split(';').first.trim().toLowerCase();
    if (type.startsWith('image/')) {
      if (type == 'image/svg+xml') return type;
      return type;
    }
    if (bytes.length >= 4) {
      if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E) {
        return 'image/png';
      }
      if (bytes[0] == 0x00 && bytes[1] == 0x00 && bytes[2] == 0x01) {
        return 'image/x-icon';
      }
      if (bytes[0] == 0xFF && bytes[1] == 0xD8) return 'image/jpeg';
      if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46) {
        return 'image/gif';
      }
      if (bytes[0] == 0x3C && bytes[1] == 0x73 &&
          bytes[2] == 0x76 && bytes[3] == 0x67) {
        return 'image/svg+xml';
      }
    }
    return null;
  }
}

class _FaviconEntry {
  const _FaviconEntry({
    required this.file,
    required this.mime,
    required this.at,
    required this.ok,
  });

  final String file;
  final String mime;
  final int at;
  final bool ok;

  Map<String, Object?> toJson() => {
        'file': file,
        'mime': mime,
        'at': at,
        'ok': ok,
      };

  factory _FaviconEntry.fromJson(Map<String, Object?> json) => _FaviconEntry(
        file: json['file']?.toString() ?? '',
        mime: json['mime']?.toString() ?? '',
        at: (json['at'] as num?)?.toInt() ?? 0,
        ok: json['ok'] as bool? ?? false,
      );
}
