import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

/// 存储卷（对应 `getLayout().volumes` 元素）。
@immutable
class StorageVolume {
  const StorageVolume({
    required this.label,
    required this.path,
    required this.removable,
  });

  final String label;
  final String path;
  final bool removable;
}

/// 本地存储布局快照（对应原生 `gstore/local_storage` 通道的 `getLayout`）。
@immutable
class StorageLayout {
  const StorageLayout({
    required this.sdkInt,
    required this.primaryRoot,
    required this.publicDownloadsDir,
    required this.appExternalDownloadsDir,
    required this.volumes,
    required this.appRoots,
    required this.hasSharedStorageAccess,
    required this.requiresAllFilesAccess,
  });

  final int sdkInt;
  final String primaryRoot;
  final String publicDownloadsDir;
  final String? appExternalDownloadsDir;
  final List<StorageVolume> volumes;
  final List<String> appRoots;
  final bool hasSharedStorageAccess;
  final bool requiresAllFilesAccess;
}

/// 目录列表项（仅直接子目录）。
@immutable
class StorageDirectoryEntry {
  const StorageDirectoryEntry({required this.name, required this.path});

  final String name;
  final String path;
}

/// 路径检查结果（对应原生 `inspectPath`）。
@immutable
class StoragePathInspection {
  const StoragePathInspection({
    required this.normalizedPath,
    required this.exists,
    required this.isDirectory,
    required this.protectedPath,
    required this.requiresPermission,
    required this.hasPermission,
  });

  final String normalizedPath;
  final bool exists;
  final bool isDirectory;
  final bool protectedPath;
  final bool requiresPermission;
  final bool hasPermission;
}

/// 本地存储操作错误；[code] 保留原生错误码（小写字符串），或 [unsupported]。
class LocalStorageException implements Exception {
  const LocalStorageException(this.code, this.message);

  final String code;
  final String message;

  @override
  String toString() => 'LocalStorageException($code): $message';
}

/// 本地存储平台能力抽象。
///
/// 生产实现为 [MethodChannelDownloadStoragePlatform]；测试可替换
/// [DownloadStoragePlatform.instance]（替换后须恢复）。
abstract class DownloadStoragePlatform {
  /// 可替换以便测试（测试替换后需恢复）。
  static DownloadStoragePlatform instance = MethodChannelDownloadStoragePlatform();

  Future<StorageLayout> getLayout();
  Future<bool> requestSharedStorageAccess();
  Future<StoragePathInspection> inspectPath(String path);
  Future<List<StorageDirectoryEntry>> listDirectories(String path);
  Future<String> createDirectory(String parent, String name);
  Future<String> prepareDirectory(String path);
  Future<void> setAllowedExternalRoots(List<String> paths);
}

/// 与 `gstore/local_storage` 通道对应的实现；`PlatformException.code` 保留为
/// [LocalStorageException.code]；`MissingPluginException` 映射为 `unsupported`。
class MethodChannelDownloadStoragePlatform implements DownloadStoragePlatform {
  MethodChannelDownloadStoragePlatform({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'gstore/local_storage';

  final MethodChannel _channel;

  Future<Object?> _invokeRaw(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<Object?>(method, arguments);
    } on PlatformException catch (error) {
      throw LocalStorageException(error.code, error.message ?? '');
    } on MissingPluginException catch (error) {
      throw LocalStorageException(
        'unsupported',
        error.message ?? 'gstore/local_storage channel is not available',
      );
    }
  }

  Map<Object?, Object?> _requireMap(Object? raw, String context) {
    if (raw is Map) {
      return raw.cast<Object?, Object?>();
    }
    throw LocalStorageException(
      'io_error',
      '原生存储通道返回了非法的 $context 数据',
    );
  }

  @override
  Future<StorageLayout> getLayout() async {
    final raw = _requireMap(await _invokeRaw('getLayout'), 'getLayout');
    final sdkRaw = raw['sdkInt'];
    final sdkInt = sdkRaw is int
        ? sdkRaw
        : (sdkRaw is num ? sdkRaw.toInt() : 0);
    final volumesRaw = raw['volumes'];
    final volumes = <StorageVolume>[];
    if (volumesRaw is List) {
      for (final item in volumesRaw) {
        if (item is! Map) continue;
        final map = item.cast<Object?, Object?>();
        volumes.add(
          StorageVolume(
            label: map['label'] is String ? map['label']! as String : '',
            path: map['path'] is String ? map['path']! as String : '',
            removable: map['removable'] == true,
          ),
        );
      }
    }
    final rootsRaw = raw['appRoots'];
    final appRoots = <String>[];
    if (rootsRaw is List) {
      for (final item in rootsRaw) {
        if (item is String) appRoots.add(item);
      }
    }
    final externalRaw = raw['appExternalDownloadsDir'];
    return StorageLayout(
      sdkInt: sdkInt,
      primaryRoot:
          raw['primaryRoot'] is String ? raw['primaryRoot']! as String : '',
      publicDownloadsDir: raw['publicDownloadsDir'] is String
          ? raw['publicDownloadsDir']! as String
          : '',
      appExternalDownloadsDir: externalRaw is String ? externalRaw : null,
      volumes: List<StorageVolume>.unmodifiable(volumes),
      appRoots: List<String>.unmodifiable(appRoots),
      hasSharedStorageAccess: raw['hasSharedStorageAccess'] == true,
      requiresAllFilesAccess: raw['requiresAllFilesAccess'] == true,
    );
  }

  @override
  Future<bool> requestSharedStorageAccess() async {
    final raw = await _invokeRaw('requestSharedStorageAccess');
    return raw == true;
  }

  @override
  Future<StoragePathInspection> inspectPath(String path) async {
    final raw = _requireMap(
      await _invokeRaw('inspectPath', <String, Object?>{'path': path}),
      'inspectPath',
    );
    return StoragePathInspection(
      normalizedPath: raw['normalizedPath'] is String
          ? raw['normalizedPath']! as String
          : '',
      exists: raw['exists'] == true,
      isDirectory: raw['isDirectory'] == true,
      protectedPath: raw['protectedPath'] == true,
      requiresPermission: raw['requiresPermission'] == true,
      hasPermission: raw['hasPermission'] == true,
    );
  }

  @override
  Future<List<StorageDirectoryEntry>> listDirectories(String path) async {
    final raw = await _invokeRaw(
      'listDirectories',
      <String, Object?>{'path': path},
    );
    if (raw is! List) {
      throw const LocalStorageException(
        'io_error',
        '原生存储通道返回了非法的 listDirectories 数据',
      );
    }
    final entries = <StorageDirectoryEntry>[];
    for (final item in raw) {
      if (item is! Map) continue;
      final map = item.cast<Object?, Object?>();
      entries.add(
        StorageDirectoryEntry(
          name: map['name'] is String ? map['name']! as String : '',
          path: map['path'] is String ? map['path']! as String : '',
        ),
      );
    }
    return List<StorageDirectoryEntry>.unmodifiable(entries);
  }

  @override
  Future<String> createDirectory(String parent, String name) async {
    final raw = await _invokeRaw(
      'createDirectory',
      <String, Object?>{'parent': parent, 'name': name},
    );
    if (raw is String) return raw;
    throw const LocalStorageException(
      'io_error',
      '原生存储通道返回了非法的 createDirectory 数据',
    );
  }

  @override
  Future<String> prepareDirectory(String path) async {
    final raw = await _invokeRaw(
      'prepareDirectory',
      <String, Object?>{'path': path},
    );
    if (raw is String) return raw;
    throw const LocalStorageException(
      'io_error',
      '原生存储通道返回了非法的 prepareDirectory 数据',
    );
  }

  @override
  Future<void> setAllowedExternalRoots(List<String> paths) async {
    await _invokeRaw(
      'setAllowedExternalRoots',
      <String, Object?>{'paths': paths},
    );
  }
}

/// 把绝对路径转为友好展示（卷标签 + 路径段，`/sdcard` 视同主存储根）。
///
/// 仅用于展示，保存仍使用真实绝对路径；无匹配卷根时返回原路径。
String friendlyStoragePath(String path, StorageLayout layout) {
  if (path.trim().isEmpty) return path;

  final primaryRoot = layout.primaryRoot.trim().isEmpty
      ? ''
      : p.posix.normalize(layout.primaryRoot.trim());
  var normalized = p.posix.normalize(path.trim());
  if (primaryRoot.isNotEmpty && primaryRoot != '/') {
    if (normalized == '/sdcard') {
      normalized = primaryRoot;
    } else if (normalized.startsWith('/sdcard/')) {
      normalized = '$primaryRoot${normalized.substring('/sdcard'.length)}';
    }
  }

  final roots = <({String root, String label})>[];
  for (final volume in layout.volumes) {
    final root = volume.path.trim();
    if (root.isEmpty) continue;
    final normalizedRoot = p.posix.normalize(root);
    roots.add((
      root: normalizedRoot,
      label: volume.label.trim().isEmpty
          ? (normalizedRoot == primaryRoot ? '内部存储' : normalizedRoot)
          : volume.label.trim(),
    ));
  }
  if (primaryRoot.isNotEmpty &&
      primaryRoot != '/' &&
      !roots.any((entry) => entry.root == primaryRoot)) {
    roots.add((root: primaryRoot, label: '内部存储'));
  }

  ({String root, String label})? match;
  for (final candidate in roots) {
    if (!_isWithinStorageRoot(normalized, candidate.root)) continue;
    if (match == null || candidate.root.length > match.root.length) {
      match = candidate;
    }
  }
  if (match == null) return path;

  final root = match.root;
  final remainder = normalized == root
      ? ''
      : normalized.substring(root == '/' ? 1 : root.length + 1);
  final segments = remainder
      .split('/')
      .where((segment) => segment.isNotEmpty)
      .toList(growable: false);
  if (segments.isEmpty) return match.label;
  return '${match.label} › ${segments.join(' › ')}';
}

bool _isWithinStorageRoot(String path, String root) {
  if (root.isEmpty) return false;
  if (path == root) return true;
  if (root == '/') return path.startsWith('/');
  return path.startsWith('$root/');
}
