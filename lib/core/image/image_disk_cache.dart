import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

/// 图片字节磁盘缓存（内存 → 磁盘 → 网络三级中的磁盘层）。
///
/// 以 URL 的 base64url 编码为文件名（安全字符、可逆、去 padding），按 [ttl]
/// 判断过期；默认还受 [maxBytes]（总字节数）与 [maxFiles]（文件数）约束，
/// 每次写入前后按文件 modified 时间从旧到新淘汰超额文件。读写/清理异常一律
/// 静默降级，不影响主流程。
///
/// 默认目录为 `getTemporaryDirectory()/gstore_image_cache`：Android 上即
/// `cacheDir`（应用私有缓存目录），可写且无需存储权限。内部使用异步 I/O，
/// 不阻塞 UI isolate。`getTemporaryDirectory` 为平台通道调用，在 widget 测试
/// 的 FakeAsync 区下不会完成，因此默认单例在测试环境被禁用。
///
/// 测试通过 [directory] 注入临时目录（注入时恒启用，走普通异步 I/O，无需
/// 平台通道）；未注入时在测试环境（flutter test 会设置 `FLUTTER_TEST` 环境
/// 变量）下禁用磁盘缓存（get 恒 null / put 与 clear 无操作），避免共享默认
/// 目录在用例间相互污染、以及平台通道在 FakeAsync 下挂起加载流程。
class ImageDiskCache {
  ImageDiskCache({
    Directory? directory,
    this.ttl = const Duration(days: 7),
    this.maxBytes = defaultMaxBytes,
    this.maxFiles = defaultMaxFiles,
  }) : _directory = directory;

  /// 默认总字节上限：200MB。
  static const int defaultMaxBytes = 200 * 1024 * 1024;

  /// 默认文件数上限：500。
  static const int defaultMaxFiles = 500;

  /// 默认目录单例（懒解析）。
  static final ImageDiskCache instance = ImageDiskCache();

  /// 测试环境标记：`flutter test` 会在测试进程环境变量中设置 `FLUTTER_TEST`。
  static final bool _isTestEnv =
      Platform.environment.containsKey('FLUTTER_TEST');

  /// 缓存有效期；写入后超过该时长未读的条目视为过期。
  final Duration ttl;

  /// 磁盘缓存最大总字节数。<= 0 时不保留缓存条目。
  final int maxBytes;

  /// 磁盘缓存最大文件数。<= 0 时不保留缓存条目。
  final int maxFiles;

  final Directory? _directory;

  /// 懒解析结果的 memoize 槽位（仅解析一次）。
  Future<Directory>? _resolvedFuture;

  /// 是否启用：注入目录时恒启用；未注入时生产环境启用、测试环境禁用。
  bool get _enabled => _directory != null || !_isTestEnv;

  /// 懒解析缓存目录：优先注入目录，否则
  /// `getTemporaryDirectory()/gstore_image_cache`（应用私有缓存目录）。
  ///
  /// 平台通道异常会让返回的 Future 失败，由 get/put/clear 的 catch 捕获（静默）。
  Future<Directory> _resolveDirectory() {
    return _resolvedFuture ??= () async {
      final injected = _directory;
      if (injected != null) return injected;
      final temp = await getTemporaryDirectory();
      return Directory('${temp.path}/gstore_image_cache');
    }();
  }

  /// URL → 文件名：base64url 编码（安全字符、可逆），去掉 padding。
  static String _fileNameFor(String url) =>
      base64Url.encode(utf8.encode(url)).replaceAll('=', '');

  /// 读取 [url] 缓存字节。
  ///
  /// 未命中 / 超过 [ttl] 过期（过期文件会被删除）/ IO 异常 / 未启用 → null（静默）。
  Future<Uint8List?> get(String url) async {
    if (!_enabled) return null;
    try {
      final dir = await _resolveDirectory();
      final file = File('${dir.path}/${_fileNameFor(url)}');
      if (!await file.exists()) return null;
      final stat = await file.stat();
      if (DateTime.now().difference(stat.modified) > ttl) {
        await file.delete();
        return null;
      }
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  /// 写入 [url] 字节（覆盖）；写入前后按 modified 时间淘汰超额旧文件；
  /// IO 异常 / 未启用 → 忽略（缓存失败不影响主流程）。
  Future<void> put(String url, Uint8List bytes) async {
    if (!_enabled) return;
    try {
      final dir = await _resolveDirectory();
      await dir.create(recursive: true);
      if (maxBytes <= 0 || maxFiles <= 0) {
        // 容量配置为 0/负数：不保留任何条目，并清理已有缓存文件。
        await _evictOverflow(dir);
        return;
      }
      // 写入前先收敛已有目录，避免持续超限后再写新文件。
      await _evictOverflow(dir);
      final file = File('${dir.path}/${_fileNameFor(url)}');
      if (bytes.length > maxBytes) {
        // 单条超过字节上限：不写入并移除同 URL 旧值，避免清空其他有效条目。
        if (await file.exists()) await file.delete();
        return;
      }
      await file.writeAsBytes(bytes, flush: true);
      // 写入后再次收敛，处理新文件导致的字节/数量超限。
      await _evictOverflow(dir, newestPath: file.path);
    } catch (_) {
      // 缓存失败不影响主流程。
    }
  }

  /// 按 modified 时间从旧到新删除超额文件，直到同时满足 [maxFiles] 与
  /// [maxBytes]。 [newestPath] 用于同时间戳时优先保留刚写入的文件。
  Future<void> _evictOverflow(Directory dir, {String? newestPath}) async {
    if (!await dir.exists()) return;
    final entries = <({File file, DateTime modified, int size})>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        final stat = await entity.stat();
        entries.add((
          file: entity,
          modified: stat.modified,
          size: stat.size,
        ));
      } catch (_) {
        // 单个文件 stat 失败不影响其他文件清理。
      }
    }
    if (entries.isEmpty) return;
    entries.sort((a, b) {
      final byModified = a.modified.compareTo(b.modified);
      if (byModified != 0) return byModified;
      final aIsNewest = a.file.path == newestPath;
      final bIsNewest = b.file.path == newestPath;
      if (aIsNewest != bIsNewest) return aIsNewest ? 1 : -1;
      return a.file.path.compareTo(b.file.path);
    });
    var fileCount = entries.length;
    var totalBytes = 0;
    for (final entry in entries) {
      totalBytes += entry.size;
    }
    for (final entry in entries) {
      if (fileCount <= maxFiles && totalBytes <= maxBytes) break;
      try {
        await entry.file.delete();
        fileCount--;
        totalBytes -= entry.size;
      } catch (_) {
        // 删除失败（例如文件已被并发删除）时忽略，继续尝试后续文件。
      }
    }
  }

  /// 清空磁盘缓存（删除整个缓存目录）；异常 / 未启用 → 忽略。
  Future<void> clear() async {
    if (!_enabled) return;
    try {
      final dir = await _resolveDirectory();
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // 清理失败不影响主流程。
    }
  }
}
