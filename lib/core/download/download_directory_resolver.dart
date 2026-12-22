import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'package:gstore/core/config/config_registry.dart';
import 'package:gstore/core/config/config_service.dart';
import 'package:gstore/core/download/download_storage_platform.dart';

/// 下载目录模式（对应配置 `download.directory.mode`）。
enum DownloadDirectoryMode {
  /// 应用私有目录（`getApplicationSupportDirectory()`，Android 为 `files/`）。
  appDefault('app_default'),

  /// 应用私有目录下的自定义安全子目录。
  appSubdir('app_subdir'),

  /// 应用专属外部目录（`getExternalFilesDir(DIRECTORY_DOWNLOADS)`）。
  externalApp('external_app'),

  /// 用户指定的任意绝对外部目录（经 `prepareDirectory` 写探针校验）。
  externalPath('external_path');

  const DownloadDirectoryMode(this.wireValue);

  /// 配置中的 wire 值（`download.directory.mode`）。
  final String wireValue;

  static DownloadDirectoryMode? fromWire(String raw) {
    for (final mode in DownloadDirectoryMode.values) {
      if (mode.wireValue == raw) return mode;
    }
    return null;
  }
}

/// 子目录校验结果。
@immutable
class DownloadDirectoryValidation {
  const DownloadDirectoryValidation({
    required this.valid,
    required this.normalizedSubdir,
    this.error,
  });

  final bool valid;
  final String normalizedSubdir;
  final String? error;
}

/// 解析后的下载目录。
@immutable
class ResolvedDownloadDirectory {
  const ResolvedDownloadDirectory({
    required this.baseDir,
    required this.mode,
    required this.subdir,
    this.usedFallback = false,
    this.warning,
  });

  final String baseDir;
  final DownloadDirectoryMode mode;
  final String subdir;
  final bool usedFallback;
  final String? warning;
}

/// 统一解析下载落盘目录。
///
/// 默认仍为应用私有 `files/`（[getApplicationSupportDirectory]）。外部模式
/// （`external_app` / `external_path`）会经 [DownloadStoragePlatform] 做真实
/// 写探针校验，返回 canonical 绝对路径；FileProvider 由 `GStoreFileProvider`
/// 动态根覆盖（配置外部根会 best-effort 同步给原生侧），APK 可正常安装。
/// 任何配置非法、权限不足、目录不可写或通道异常都会回退默认私有目录并附带
/// warning，且绝不阻断下载。
class DownloadDirectoryResolver {
  DownloadDirectoryResolver({
    Future<Directory> Function()? baseDirProvider,
    Future<String?> Function(String key)? configReader,
    DownloadStoragePlatform? storagePlatform,
  }) : this._internal(
          baseDirProvider: baseDirProvider,
          configReader: configReader,
          storagePlatform: storagePlatform,
        );

  DownloadDirectoryResolver._internal({
    this._baseDirProvider,
    this._configReader,
    this._storagePlatform,
  });

  static final DownloadDirectoryResolver instance = DownloadDirectoryResolver();

  final Future<Directory> Function()? _baseDirProvider;
  final Future<String?> Function(String key)? _configReader;
  final DownloadStoragePlatform? _storagePlatform;

  /// 每次访问时读取 [DownloadStoragePlatform.instance]，以便测试运行时替换。
  DownloadStoragePlatform get _platform =>
      _storagePlatform ?? DownloadStoragePlatform.instance;

  /// 读取配置并解析最终目录（确保目录存在；非法/不可用时回退默认目录）。
  Future<ResolvedDownloadDirectory> resolve() async {
    final String? rawMode;
    final String? rawSubdir;
    final String? rawExternalPath;
    try {
      rawMode = await _readConfig(ConfigKeys.downloadDirectoryMode);
      rawSubdir = await _readConfig(ConfigKeys.downloadDirectorySubdir);
      rawExternalPath =
          await _readConfig(ConfigKeys.downloadDirectoryExternalPath);
    } catch (error) {
      debugPrint('DownloadDirectoryResolver: 读取下载目录配置失败，回退默认目录 - $error');
      return _fallback(warning: '读取下载目录配置失败，已回退应用私有目录');
    }

    if (rawMode == null) {
      return _resolveMode(
        mode: DownloadDirectoryMode.appDefault,
        rawSubdir: rawSubdir ?? '',
      );
    }
    final mode = _parseMode(rawMode);
    if (mode == null) {
      return _fallback(warning: '未知的下载目录模式 "$rawMode"，已回退应用私有目录');
    }
    return _resolveMode(
      mode: mode,
      rawSubdir: rawSubdir ?? '',
      rawExternalPath: rawExternalPath ?? '',
    );
  }

  /// 用显式 mode/subdir/externalPath 计算（供 UI 预览/校验），不读配置。
  Future<ResolvedDownloadDirectory> resolveForConfig({
    required String mode,
    String subdir = '',
    String externalPath = '',
  }) async {
    final parsed = _parseMode(mode);
    if (parsed == null) {
      return _fallback(warning: '未知的下载目录模式 "$mode"，已回退应用私有目录');
    }
    return _resolveMode(
      mode: parsed,
      rawSubdir: subdir,
      rawExternalPath: externalPath,
    );
  }

  /// 校验子目录：trim；禁止空、绝对路径（以 / 开头）、`..`/`.` 路径段、
  /// 反斜杠、空段、控制字符；合法时返回规范化后的相对路径。
  static DownloadDirectoryValidation validateSubdir(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return const DownloadDirectoryValidation(
        valid: false,
        normalizedSubdir: '',
        error: '子目录不能为空',
      );
    }
    if (trimmed.startsWith('/')) {
      return const DownloadDirectoryValidation(
        valid: false,
        normalizedSubdir: '',
        error: '子目录必须是相对路径，不能以 / 开头',
      );
    }
    if (trimmed.contains('\\')) {
      return const DownloadDirectoryValidation(
        valid: false,
        normalizedSubdir: '',
        error: '子目录不能包含反斜杠',
      );
    }
    for (final unit in trimmed.codeUnits) {
      if (unit < 0x20 || (unit >= 0x7f && unit <= 0x9f)) {
        return const DownloadDirectoryValidation(
          valid: false,
          normalizedSubdir: '',
          error: '子目录不能包含控制字符',
        );
      }
    }

    final segments = trimmed.split('/');
    for (final segment in segments) {
      if (segment.isEmpty) {
        return const DownloadDirectoryValidation(
          valid: false,
          normalizedSubdir: '',
          error: '子目录不能包含空路径段',
        );
      }
      if (segment == '.' || segment == '..') {
        return const DownloadDirectoryValidation(
          valid: false,
          normalizedSubdir: '',
          error: '子目录不能包含 . 或 .. 路径段',
        );
      }
    }
    return DownloadDirectoryValidation(
      valid: true,
      normalizedSubdir: segments.join('/'),
    );
  }

  DownloadDirectoryMode? _parseMode(String raw) =>
      DownloadDirectoryMode.fromWire(raw);

  Future<String?> _readConfig(String key) {
    final reader = _configReader;
    if (reader != null) {
      return reader(key);
    }
    return ConfigService.instance.getT<String>(key);
  }

  Future<ResolvedDownloadDirectory> _resolveMode({
    required DownloadDirectoryMode mode,
    required String rawSubdir,
    String rawExternalPath = '',
  }) async {
    switch (mode) {
      case DownloadDirectoryMode.appDefault:
        final base = await _obtainBaseDir();
        final basePath = p.normalize(base.path);
        await _ensureDirectoryExists(Directory(basePath));
        return ResolvedDownloadDirectory(
          baseDir: basePath,
          mode: DownloadDirectoryMode.appDefault,
          subdir: '',
        );
      case DownloadDirectoryMode.externalApp:
        return _resolveExternalApp();
      case DownloadDirectoryMode.externalPath:
        return _resolveExternalPath(rawExternalPath);
      case DownloadDirectoryMode.appSubdir:
        break;
    }

    final validation = validateSubdir(rawSubdir);
    if (!validation.valid) {
      return _fallback(
        warning: validation.error ?? '下载子目录无效，已回退应用私有目录',
      );
    }

    final base = await _obtainBaseDir();
    final basePath = p.normalize(base.path);
    final finalPath = p.normalize(p.join(basePath, validation.normalizedSubdir));
    if (!p.isWithin(basePath, finalPath)) {
      return _fallback(
        warning: '下载子目录越界，已回退应用私有目录',
      );
    }

    try {
      await Directory(finalPath).create(recursive: true);
    } catch (error) {
      debugPrint(
        'DownloadDirectoryResolver: 创建下载子目录失败，回退默认目录 - '
        '$finalPath: $error',
      );
      return _fallback(
        knownBasePath: basePath,
        warning: '创建下载子目录失败，已回退应用私有目录',
      );
    }

    return ResolvedDownloadDirectory(
      baseDir: finalPath,
      mode: DownloadDirectoryMode.appSubdir,
      subdir: validation.normalizedSubdir,
    );
  }

  Future<ResolvedDownloadDirectory> _resolveExternalApp() async {
    try {
      final layout = await _platform.getLayout();
      final externalDir = layout.appExternalDownloadsDir?.trim() ?? '';
      if (externalDir.isEmpty) {
        return await _fallback(
          warning: '应用专属外部目录不可用，已回退应用私有目录',
        );
      }
      final canonical = (await _platform.prepareDirectory(externalDir)).trim();
      if (canonical.isEmpty) {
        return await _fallback(
          warning: '应用专属外部目录校验失败，已回退应用私有目录',
        );
      }
      return ResolvedDownloadDirectory(
        baseDir: canonical,
        mode: DownloadDirectoryMode.externalApp,
        subdir: '',
      );
    } catch (error) {
      debugPrint('DownloadDirectoryResolver: 解析应用专属外部目录失败，回退默认目录 - $error');
      return _fallback(
        warning:
            '应用专属外部目录不可用，已回退应用私有目录：${_describeStorageError(error)}',
      );
    }
  }

  Future<ResolvedDownloadDirectory> _resolveExternalPath(
    String rawExternalPath,
  ) async {
    final raw = rawExternalPath.trim();
    if (raw.isEmpty) {
      return _fallback(
        warning: '未配置自定义外部下载目录，已回退应用私有目录',
      );
    }
    if (!p.isAbsolute(raw)) {
      return _fallback(
        warning: '自定义外部下载目录不是绝对路径，已回退应用私有目录',
      );
    }
    try {
      final canonical = (await _platform.prepareDirectory(raw)).trim();
      if (canonical.isEmpty) {
        return await _fallback(
          warning: '自定义外部下载目录校验失败，已回退应用私有目录',
        );
      }
      // best-effort：同步给 FileProvider 动态根；失败只记日志，不影响解析结果。
      try {
        await _platform.setAllowedExternalRoots(<String>[canonical]);
      } catch (error) {
        debugPrint(
          'DownloadDirectoryResolver: 同步 FileProvider 外部根失败（不影响下载） - '
          '$canonical: $error',
        );
      }
      return ResolvedDownloadDirectory(
        baseDir: canonical,
        mode: DownloadDirectoryMode.externalPath,
        subdir: '',
      );
    } catch (error) {
      debugPrint('DownloadDirectoryResolver: 解析自定义外部目录失败，回退默认目录 - $raw: $error');
      return _fallback(
        warning:
            '自定义外部下载目录不可用，已回退应用私有目录：${_describeStorageError(error)}',
      );
    }
  }

  String _describeStorageError(Object error) {
    if (error is LocalStorageException) {
      final message = error.message.trim();
      return message.isEmpty ? error.code : '$message（${error.code}）';
    }
    return error.toString();
  }

  Future<ResolvedDownloadDirectory> _fallback({
    String? knownBasePath,
    required String warning,
  }) async {
    debugPrint('DownloadDirectoryResolver: $warning');
    final String basePath;
    if (knownBasePath != null) {
      basePath = knownBasePath;
    } else {
      final base = await _obtainBaseDir();
      basePath = p.normalize(base.path);
    }
    await _ensureDirectoryExists(Directory(basePath));
    return ResolvedDownloadDirectory(
      baseDir: basePath,
      mode: DownloadDirectoryMode.appDefault,
      subdir: '',
      usedFallback: true,
      warning: warning,
    );
  }

  Future<Directory> _obtainBaseDir() async {
    final provider = _baseDirProvider;
    if (provider != null) {
      try {
        return await provider();
      } catch (error) {
        debugPrint(
          'DownloadDirectoryResolver: baseDirProvider 失败，尝试系统默认目录 - $error',
        );
        return getApplicationSupportDirectory();
      }
    }
    return getApplicationSupportDirectory();
  }

  Future<void> _ensureDirectoryExists(Directory dir) async {
    try {
      await dir.create(recursive: true);
    } catch (error) {
      // 不阻断下载：引擎落盘前也会创建父目录，这里尽力而为。
      debugPrint(
        'DownloadDirectoryResolver: 创建默认目录失败（不阻断下载） - '
        '${dir.path}: $error',
      );
    }
  }
}
