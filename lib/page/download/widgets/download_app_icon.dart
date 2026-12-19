import 'dart:collection';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/service/app_icon_service.dart';

/// 下载列表中的应用图标。
///
/// 取图优先级：
/// 1. 本地文件路径（catalog 已缓存 / `file://`）→ [Image.file]
/// 2. 合法 http(s) 图标 URL → [CachedNetworkImage]
/// 3. 已安装应用图标（[AppIconService]，仅 Android）
/// 4. 应用名首字母头像（兜底，保证任何情况下都有"正常"图标，而不是空白/机器人）
///
/// 图片按 `size * devicePixelRatio` 限定解码尺寸，避免列表小图标按原图解码；
/// 已安装图标解析结果做有界 LRU 缓存，避免滚动/重建反复触发平台调用。
class DownloadAppIcon extends StatelessWidget {
  const DownloadAppIcon({
    super.key,
    required this.appId,
    required this.appName,
    required this.iconUrl,
    this.size = 48,
  });

  final String appId;
  final String appName;
  final String? iconUrl;
  final double size;

  /// 已安装应用图标解析缓存上限（LRU）。
  static const int maxInstalledIconCacheEntries = 128;

  /// packageName → 解析结果（可能为 null）的 Future，去重并发/重复解析。
  static final LinkedHashMap<String, Future<String?>> _installedIconCache =
      LinkedHashMap<String, Future<String?>>();

  /// 仅测试注入：替代平台通道解析已安装图标（测试宿主非 Android）。
  @visibleForTesting
  static Future<String?> Function(String appId)? debugInstalledIconResolver;

  /// 仅测试：读取当前缓存条目数。
  @visibleForTesting
  static int get debugInstalledIconCacheLength => _installedIconCache.length;

  /// 仅测试：清空已安装应用图标缓存。
  @visibleForTesting
  static void resetInstalledIconCacheForTesting() {
    _installedIconCache.clear();
  }

  /// 解析已安装应用图标路径（带 LRU 缓存）。
  ///
  /// 命中时把条目移到末尾标记为最近使用；插入超过上限时淘汰最久未用条目。
  static Future<String?> resolveInstalledIconPath(String appId) {
    final cached = _installedIconCache.remove(appId);
    if (cached != null) {
      _installedIconCache[appId] = cached;
      return cached;
    }
    final future = _loadInstalledIconPath(appId);
    _installedIconCache[appId] = future;
    if (_installedIconCache.length > maxInstalledIconCacheEntries) {
      _installedIconCache.remove(_installedIconCache.keys.first);
    }
    return future;
  }

  static Future<String?> _loadInstalledIconPath(String appId) async {
    final override = debugInstalledIconResolver;
    if (override != null) {
      try {
        final path = await override(appId);
        return (path == null || path.isEmpty) ? null : path;
      } catch (_) {
        return null;
      }
    }
    // 测试宿主 / 非 Android 不触碰平台通道，直接走首字母头像。
    if (!Platform.isAndroid) return null;
    try {
      final path = await AppIconService.instance.getInstalledAppIcon(appId);
      return (path == null || path.isEmpty) ? null : path;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final url = iconUrl?.trim() ?? '';
    final localPath = _localPathOf(url);
    final networkUrl = _networkUrlOf(url);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final rawDecodePx = (size * dpr).round();
    final decodePx = rawDecodePx < 1 ? 1 : rawDecodePx;

    return SizedBox(
      width: size,
      height: size,
      child: ClipRRect(
        borderRadius: AppRadius.allMD,
        child: localPath != null
            ? Image.file(
                File(localPath),
                fit: BoxFit.cover,
                cacheWidth: decodePx,
                cacheHeight: decodePx,
                errorBuilder: (_, __, ___) => _InstalledIconFallback(
                  appId: appId,
                  appName: appName,
                  decodeSize: decodePx,
                ),
              )
            : networkUrl != null
            ? CachedNetworkImage(
                imageUrl: networkUrl,
                width: size,
                height: size,
                fit: BoxFit.cover,
                memCacheWidth: decodePx,
                memCacheHeight: decodePx,
                maxWidthDiskCache: decodePx,
                maxHeightDiskCache: decodePx,
                placeholder: (_, __) => const _NetworkIconPlaceholder(),
                errorWidget: (_, __, ___) => _InstalledIconFallback(
                  appId: appId,
                  appName: appName,
                  decodeSize: decodePx,
                ),
              )
            : _InstalledIconFallback(
                appId: appId,
                appName: appName,
                decodeSize: decodePx,
              ),
      ),
    );
  }

  /// `file://` 或绝对路径 → 本地文件路径。
  static String? _localPathOf(String url) {
    if (url.isEmpty) return null;
    final path = url.startsWith('file://') ? url.substring(7) : url;
    return path.startsWith('/') ? path : null;
  }

  /// 仅接受完整的 http(s) URL（相对路径交给已安装应用图标兜底）。
  static String? _networkUrlOf(String url) {
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    return null;
  }
}

/// 网络图标加载中的静态轻量占位（无无限动画，避免列表加载持续触发帧）。
class _NetworkIconPlaceholder extends StatelessWidget {
  const _NetworkIconPlaceholder();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ColoredBox(
      key: const Key('download_app_icon_placeholder'),
      color: scheme.surfaceRaised,
      child: const SizedBox.expand(),
    );
  }
}

/// 已安装应用图标兜底：解析失败 / 非 Android 时显示应用名首字母头像。
class _InstalledIconFallback extends StatefulWidget {
  const _InstalledIconFallback({
    required this.appId,
    required this.appName,
    required this.decodeSize,
  });

  final String appId;
  final String appName;
  final int decodeSize;

  @override
  State<_InstalledIconFallback> createState() => _InstalledIconFallbackState();
}

class _InstalledIconFallbackState extends State<_InstalledIconFallback> {
  String? _installedPath;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(covariant _InstalledIconFallback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.appId != widget.appId) {
      _installedPath = null;
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final appId = widget.appId;
    final path = await DownloadAppIcon.resolveInstalledIconPath(appId);
    if (!mounted || widget.appId != appId || path == null) return;
    setState(() => _installedPath = path);
  }

  @override
  Widget build(BuildContext context) {
    final path = _installedPath;
    if (path == null) {
      return _MonogramAvatar(name: widget.appName);
    }
    return Image.file(
      File(path),
      fit: BoxFit.cover,
      cacheWidth: widget.decodeSize,
      cacheHeight: widget.decodeSize,
      errorBuilder: (_, __, ___) => _MonogramAvatar(name: widget.appName),
    );
  }
}

/// 应用名首字母头像（无图标时的稳定兜底）。
class _MonogramAvatar extends StatelessWidget {
  const _MonogramAvatar({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final trimmed = name.trim();
    final letter = trimmed.isEmpty
        ? '?'
        : String.fromCharCode(trimmed.runes.first).toUpperCase();

    return Container(
      color: scheme.primaryContainer,
      alignment: Alignment.center,
      child: Text(
        letter,
        maxLines: 1,
        style: Theme.of(context).textTheme.titleMedium?.copyWith(
          color: scheme.onPrimaryContainer,
          fontWeight: AppTypography.weightSemiBold,
        ),
      ),
    );
  }
}
