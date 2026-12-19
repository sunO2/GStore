import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:gstore/core/core.dart' show getProxy;
import 'package:gstore/core/theme/app_font_catalog.dart';
import 'package:gstore/core/utils/unit.dart' show applyProxyIfNeeded;

/// 字体注册回调：把字体字节注册到 Flutter 字体引擎（默认使用 [FontLoader]）。
typedef AppFontRegistrar = Future<void> Function(String family, ByteData data);

/// 在线字体下载与运行时加载管理器。
///
/// - 字体二进制仅来自 [AppFontCatalog] 的固定 HTTPS URL；
/// - 下载请求会按配置的 GitHub 代理前缀解析（[getProxy] / [applyProxyIfNeeded]）；
/// - 下载到应用私有 support 目录 `fonts/<fontId>/<fileName>`；
/// - 下载过程流式写入临时文件，校验大小与 SHA-256 后原子 rename；
/// - 使用 [FontLoader] 在运行时注册字体，重启后可从本地文件重新加载；
/// - 所有状态变化通过 [ChangeNotifier] 通知 UI。
class AppFontManager extends ChangeNotifier {
  AppFontManager({
    http.Client? client,
    Future<Directory> Function()? supportDirProvider,
    @visibleForTesting List<AppFontOption>? fontOptions,
    @visibleForTesting AppFontRegistrar? fontRegistrar,
    @visibleForTesting Duration? timeout,
    @visibleForTesting String Function()? proxyProvider,
  }) : _client = client ?? http.Client(),
       _ownsClient = client == null,
       _supportDirProvider =
           supportDirProvider ?? getApplicationSupportDirectory,
       _options = fontOptions ?? AppFontCatalog.options,
       _registrar = fontRegistrar ?? _defaultFontRegistrar,
       _timeout = timeout ?? const Duration(seconds: 30),
       _proxyProvider = proxyProvider ?? getProxy;

  final http.Client _client;
  final bool _ownsClient;
  final Future<Directory> Function() _supportDirProvider;
  final List<AppFontOption> _options;
  final AppFontRegistrar _registrar;
  final Duration _timeout;
  final String Function() _proxyProvider;

  static AppFontManager? _instance;
  static AppFontManager? _debugOverride;

  /// 惰性单例；测试可通过 [debugOverride] 注入替身。
  static AppFontManager get instance =>
      _debugOverride ?? (_instance ??= AppFontManager());

  /// 测试用替身；getter 优先返回该实例。
  @visibleForTesting
  static AppFontManager? get debugOverride => _debugOverride;

  @visibleForTesting
  static set debugOverride(AppFontManager? value) {
    _debugOverride = value;
  }

  final Map<String, _DownloadState> _states = <String, _DownloadState>{};
  final Set<String> _installedIds = <String>{};
  final Set<String> _loadedFamilies = <String>{};
  final Map<String, Future<void>> _loadingFamilies = <String, Future<void>>{};
  final Map<String, Future<bool>> _activeDownloads = <String, Future<bool>>{};

  Future<void>? _initializeFuture;
  bool _initialized = false;
  bool _disposed = false;

  /// 幂等初始化：扫描本地已下载字体并校验，不发起任何网络请求。
  Future<void> initialize() async {
    if (_disposed || _initialized) return;
    final existing = _initializeFuture;
    if (existing != null) return existing;

    final completer = Completer<void>();
    _initializeFuture = completer.future;
    try {
      await _scanInstalled();
      _initialized = true;
    } catch (error) {
      // 本地目录不可用时不阻塞应用，后续下载/加载会再次报告具体错误。
      debugPrint('[AppFontManager] 初始化扫描失败: $error');
      _initialized = true;
    } finally {
      _initializeFuture = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<void> _scanInstalled() async {
    final supportDir = await _supportDirProvider();
    var changed = false;
    for (final option in _options) {
      if (!option.downloadable) continue;
      final file = _fileForOption(option, supportDir);
      final valid = await _isValidFontFile(option, file);
      if (valid) {
        if (_installedIds.add(option.id)) changed = true;
      } else if (_installedIds.remove(option.id)) {
        changed = true;
      }
    }
    if (changed) _safeNotify();
  }

  /// 字体是否已安装（本地文件存在且大小/SHA-256 校验通过）。
  ///
  /// 系统字体视为始终可用。
  bool isInstalled(String fontId) {
    final id = fontId.trim();
    if (id == AppFontCatalog.systemFontId) return true;
    return _installedIds.contains(id);
  }

  /// 是否正在下载。
  bool isDownloading(String fontId) =>
      _states[fontId.trim()]?.downloading ?? false;

  /// 下载进度（0.0..1.0）；仅下载进行中返回非 null。
  double? downloadProgress(String fontId) {
    final state = _states[fontId.trim()];
    if (state == null || !state.downloading) return null;
    return state.progress;
  }

  /// 最近一次下载/加载错误；无错误返回 null。
  String? downloadError(String fontId) => _states[fontId.trim()]?.error;

  /// 下载并应用字体。重复调用同一正在下载的字体将复用同一个 Future。
  Future<bool> downloadFont(String fontId) {
    if (_disposed) return Future<bool>.value(false);
    final id = fontId.trim();
    final existing = _activeDownloads[id];
    if (existing != null) return existing;

    final option = _findOption(id);
    if (option == null || !option.downloadable) {
      return Future<bool>.value(false);
    }

    _states[option.id] = const _DownloadState(
      downloading: true,
      progress: 0.0,
      error: null,
    );
    _safeNotify();

    final future = _downloadFontInternal(option);
    _activeDownloads[option.id] = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_activeDownloads[option.id], future)) {
          _activeDownloads.remove(option.id);
        }
      }),
    );
    return future;
  }

  Future<bool> _downloadFontInternal(AppFontOption option) async {
    File? tempFile;
    IOSink? sink;
    try {
      await initialize();
      if (_disposed) return false;

      final supportDir = await _supportDirProvider();
      final destFile = _fileForOption(option, supportDir);

      // 本地已有且校验通过：直接复用，不发起网络请求。
      if (await _isValidFontFile(option, destFile)) {
        _installedIds.add(option.id);
        _states[option.id] = const _DownloadState();
        _safeNotify();
        try {
          await ensureFontLoaded(option.id);
          return true;
        } catch (error) {
          final message =
              _states[option.id]?.error ?? '字体加载失败：${_describeError(error)}';
          _states[option.id] = _DownloadState(error: message);
          _safeNotify();
          return false;
        }
      }

      final url = option.url;
      final fileName = option.fileName;
      if (url == null ||
          fileName == null ||
          fileName.isEmpty ||
          !url.startsWith('https://')) {
        _states[option.id] = const _DownloadState(error: '字体下载配置无效');
        _safeNotify();
        return false;
      }

      await destFile.parent.create(recursive: true);
      tempFile = File('${destFile.path}.part');
      if (await tempFile.exists()) {
        await tempFile.delete();
      }

      final resolvedUrl = _resolveDownloadUrl(url);
      final request = http.Request('GET', Uri.parse(resolvedUrl));
      final response = await _client.send(request).timeout(_timeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        try {
          await response.stream.listen(null).cancel();
        } catch (_) {
          // 忽略取消流时的次级错误，保留 HTTP 状态错误。
        }
        throw _FontDownloadFailure('下载失败：HTTP ${response.statusCode}');
      }

      final expectedSize = option.sizeBytes;
      final contentLength = response.contentLength;
      final total = expectedSize != null && expectedSize > 0
          ? expectedSize
          : (contentLength != null && contentLength > 0 ? contentLength : null);

      final digestSink = _DigestSink();
      final hashSink = sha256.startChunkedConversion(digestSink);
      sink = tempFile.openWrite();

      var received = 0;
      var lastNotifiedProgress = -1.0;
      await for (final chunk in response.stream.timeout(_timeout)) {
        if (_disposed) {
          throw const _FontDownloadFailure('下载已取消');
        }
        received += chunk.length;
        if (expectedSize != null && received > expectedSize) {
          throw const _FontDownloadFailure('文件大小校验失败：下载内容超出预期');
        }
        hashSink.add(chunk);
        sink.add(chunk);
        final progress = total == null || total <= 0
            ? null
            : (received / total).clamp(0.0, 1.0).toDouble();
        _states[option.id] = _DownloadState(
          downloading: true,
          progress: progress,
          error: null,
        );
        // 进度通知按 ~1% 节流，避免大文件每个 chunk 都触发全局重建。
        if (lastNotifiedProgress < 0 ||
            progress == null ||
            progress >= 1.0 ||
            (progress - lastNotifiedProgress).abs() >= 0.01) {
          lastNotifiedProgress = progress ?? lastNotifiedProgress;
          _safeNotify();
        }
      }

      hashSink.close();
      await sink.flush();
      await sink.close();
      sink = null;

      final actualSize = await tempFile.length();
      if (expectedSize != null && actualSize != expectedSize) {
        throw _FontDownloadFailure(
          '文件大小校验失败：预期 $expectedSize 字节，实际 $actualSize 字节',
        );
      }
      final expectedSha = option.sha256?.toLowerCase();
      final actualSha = digestSink.value.toString();
      if (expectedSha != null &&
          expectedSha.isNotEmpty &&
          actualSha != expectedSha) {
        throw const _FontDownloadFailure('文件 SHA-256 校验失败，请重试');
      }

      // 同目录原子 rename 到最终路径。
      if (await destFile.exists()) {
        await destFile.delete();
      }
      await tempFile.rename(destFile.path);
      tempFile = null;

      _installedIds.add(option.id);
      _states[option.id] = const _DownloadState();
      _safeNotify();

      try {
        await ensureFontLoaded(option.id);
        _states[option.id] = const _DownloadState();
        _safeNotify();
        return true;
      } catch (error) {
        final message =
            _states[option.id]?.error ?? '字体加载失败：${_describeError(error)}';
        _states[option.id] = _DownloadState(error: message);
        _safeNotify();
        return false;
      }
    } catch (error) {
      try {
        await sink?.close();
      } catch (_) {
        // 忽略清理 sink 的次级错误。
      }
      try {
        if (tempFile != null && await tempFile.exists()) {
          await tempFile.delete();
        }
      } catch (_) {
        // 忽略清理临时文件的次级错误。
      }
      if (!_disposed) {
        _states[option.id] = _DownloadState(error: _describeError(error));
        _safeNotify();
      }
      return false;
    }
  }

  /// 按当前配置的 GitHub 代理前缀解析字体下载地址。
  ///
  /// 字体目录中的 raw.githubusercontent.com 链接会走 [applyProxyIfNeeded]；
  /// 代理配置为空时保持直连；已带前缀的地址不会重复拼接。
  String _resolveDownloadUrl(String rawUrl) {
    final proxy = _proxyProvider().trim();
    if (proxy.isEmpty) return rawUrl;
    return applyProxyIfNeeded(rawUrl, proxy);
  }

  /// 幂等注册本地字体到 [FontLoader]；系统字体/未知字体直接返回。
  Future<void> ensureFontLoaded(String fontId) async {
    if (_disposed) return;
    await initialize();
    if (_disposed) return;

    final option = _findOption(fontId);
    if (option == null || !option.downloadable) return;
    final family = option.family;
    if (family == null || family.isEmpty) return;
    if (_loadedFamilies.contains(family)) return;

    final loading = _loadingFamilies[family];
    if (loading != null) return loading;

    final future = _loadFont(option, family);
    _loadingFamilies[family] = future;
    try {
      await future;
    } finally {
      _loadingFamilies.remove(family);
    }
  }

  Future<void> _loadFont(AppFontOption option, String family) async {
    final supportDir = await _supportDirProvider();
    final file = _fileForOption(option, supportDir);
    if (!await _isValidFontFile(option, file)) {
      _installedIds.remove(option.id);
      return;
    }
    _installedIds.add(option.id);
    final bytes = await file.readAsBytes();
    final data = ByteData.sublistView(bytes);
    try {
      await _registrar(family, data);
    } catch (error) {
      if (!_disposed) {
        _states[option.id] = _DownloadState(
          error: '字体加载失败：${_describeError(error)}',
        );
        _safeNotify();
      }
      rethrow;
    }
    if (_disposed) return;
    _loadedFamilies.add(family);
    _safeNotify();
  }

  /// 删除本地字体文件；正在下载的字体不执行删除。
  Future<void> deleteFont(String fontId) async {
    final id = fontId.trim();
    if (id == AppFontCatalog.systemFontId) return;
    final option = _findOption(id);
    if (option == null) return;
    if (_activeDownloads.containsKey(option.id)) return;

    final family = option.family;
    if (family != null) {
      _loadedFamilies.remove(family);
    }
    _installedIds.remove(option.id);

    try {
      final supportDir = await _supportDirProvider();
      final dir = Directory(p.join(supportDir.path, 'fonts', option.id));
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (error) {
      _states[option.id] = _DownloadState(
        error: '删除字体文件失败：${_describeError(error)}',
      );
      _safeNotify();
      return;
    }

    _states.remove(option.id);
    _safeNotify();
  }

  @visibleForTesting
  Future<void> resetForTest() async {
    _initialized = false;
    _initializeFuture = null;
    _states.clear();
    _installedIds.clear();
    _loadedFamilies.clear();
    _loadingFamilies.clear();
    _activeDownloads.clear();
    _disposed = false;
    if (identical(_debugOverride, this)) {
      _debugOverride = null;
    }
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    if (_ownsClient) {
      _client.close();
    }
    super.dispose();
  }

  AppFontOption? _findOption(String fontId) {
    final id = fontId.trim();
    if (id.isEmpty) return null;
    for (final option in _options) {
      if (option.id == id) return option;
    }
    return null;
  }

  File _fileForOption(AppFontOption option, Directory supportDir) {
    return File(
      p.join(
        supportDir.path,
        'fonts',
        option.id,
        option.fileName ?? '${option.id}.ttf',
      ),
    );
  }

  Future<bool> _isValidFontFile(AppFontOption option, File file) async {
    try {
      if (!await file.exists()) return false;
      final expectedSize = option.sizeBytes;
      if (expectedSize != null && await file.length() != expectedSize) {
        return false;
      }
      final expectedSha = option.sha256?.toLowerCase();
      if (expectedSha != null && expectedSha.isNotEmpty) {
        final digestSink = _DigestSink();
        final hashSink = sha256.startChunkedConversion(digestSink);
        await for (final chunk in file.openRead()) {
          hashSink.add(chunk);
        }
        hashSink.close();
        if (digestSink.value.toString() != expectedSha) return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }
}

class _DownloadState {
  const _DownloadState({this.downloading = false, this.progress, this.error});

  final bool downloading;
  final double? progress;
  final String? error;
}

class _FontDownloadFailure implements Exception {
  const _FontDownloadFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

class _DigestSink implements Sink<Digest> {
  Digest? _value;

  @override
  void add(Digest data) {
    _value = data;
  }

  @override
  void close() {}

  Digest get value {
    final value = _value;
    if (value == null) {
      throw StateError('SHA-256 digest not available');
    }
    return value;
  }
}

String _describeError(Object error) {
  if (error is _FontDownloadFailure) return error.message;
  if (error is TimeoutException) return '下载超时，请检查网络后重试';
  if (error is SocketException) return '网络连接失败：${error.message}';
  if (error is http.ClientException) return '网络请求失败：${error.message}';
  if (error is FileSystemException) return '保存字体文件失败：${error.message}';
  if (error is IOException) return '网络或存储读写失败：$error';
  return '字体下载失败：$error';
}

Future<void> _defaultFontRegistrar(String family, ByteData data) async {
  final loader = FontLoader(family);
  loader.addFont(Future<ByteData>.value(data));
  await loader.load();
}
