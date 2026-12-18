// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'app_borders.dart';

/// AliIcon（COLR 彩色字体）染色图标
/// AliIcon 字体包含 COLR/CPAL 表，自带黑色填充，不响应 IconTheme 颜色。
/// 使用 ColorFiltered 强制染色，使图标在夜间模式等场景下颜色正常。
class ColoredAliIcon extends StatelessWidget {
  /// 图标数据（AliIcon 系列）
  final IconData icon;

  /// 图标大小
  final double size;

  /// 图标颜色（默认使用 onSurface）
  final Color? color;

  const ColoredAliIcon({
    super.key,
    required this.icon,
    this.size = 24,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final effectiveColor = color ?? Theme.of(context).colorScheme.onSurface;
    return ColorFiltered(
      colorFilter: ColorFilter.mode(effectiveColor, BlendMode.srcATop),
      child: Icon(icon, size: size),
    );
  }
}

/// 红点角标（叠加在功能入口图标右上角）
/// count > 0 时显示，count > 99 显示 "99+"
class AppBadge extends StatelessWidget {
  /// 红点数量（<=0 不显示）
  final int count;

  /// 被叠加的内容（图标等）
  final Widget child;

  /// 红点颜色（默认 error 红）
  final Color? color;

  /// 是否显示数字（false 仅显示圆点，count>0 即显示）
  final bool showCount;

  /// 圆点模式的最大数字
  final int maxCount;

  const AppBadge({
    super.key,
    required this.count,
    required this.child,
    this.color,
    this.showCount = true,
    this.maxCount = 99,
  });

  @override
  Widget build(BuildContext context) {
    final badgeColor = color ?? Theme.of(context).colorScheme.error;
    final visible = count > 0;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        if (visible)
          Positioned(
            top: -4,
            right: -8,
            child: showCount
                ? Container(
                    constraints: const BoxConstraints(minWidth: 16),
                    height: 16,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: badgeColor,
                      borderRadius: BorderRadius.circular(8),
                      border: AppBorders.all(
                        context,
                        color: Theme.of(context).colorScheme.surface,
                      ),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      count > maxCount ? '$maxCount+' : '$count',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: Theme.of(context).colorScheme.onError,
                        height: 1,
                      ),
                    ),
                  )
                : Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: badgeColor,
                      shape: BoxShape.circle,
                      border: AppBorders.all(
                        context,
                        color: Theme.of(context).colorScheme.surface,
                      ),
                    ),
                  ),
          ),
      ],
    );
  }
}

/// 统一应用图标组件
/// 支持：网络 URL（CachedNetworkImage）、本地文件路径（FileImage）、默认图标
class AppIcon extends StatelessWidget {
  /// 图标地址：http(s):// 网络 URL 或本地文件路径（/ 或 file:// 开头）
  final String? url;

  /// 图标尺寸
  final double width;
  final double height;

  /// 圆角
  final double borderRadius;

  /// 填充方式
  final BoxFit fit;

  /// 是否显示默认图标（url 为空时）
  final bool showDefaultIcon;

  const AppIcon({
    super.key,
    this.url,
    this.width = 48,
    this.height = 48,
    this.borderRadius = 8,
    this.fit = BoxFit.cover,
    this.showDefaultIcon = true,
  });

  /// 是否为本地文件路径
  bool get _isLocalPath {
    if (url == null || url!.isEmpty) return false;
    return url!.startsWith('/') || url!.startsWith('file://');
  }

  /// 复用 ImageProvider：列表滚动时每张卡片重建都会调用 build，避免反复
  /// 创建 File / ResizeImage / CachedNetworkImageProvider 造成垃圾回收尖峰。
  /// 以 (地址, 解码边长) 为键；有界 256 条，避免长期持有旧图标。
  static final Map<String, ImageProvider> _providerCache =
      <String, ImageProvider>{};

  ImageProvider _providerFor({
    required String key,
    required ImageProvider Function() create,
  }) {
    final cached = _providerCache[key];
    if (cached != null) return cached;
    if (_providerCache.length >= 256) {
      _providerCache.remove(_providerCache.keys.first);
    }
    final provider = create();
    _providerCache[key] = provider;
    return provider;
  }

  @override
  Widget build(BuildContext context) {
    // 空地址 → 默认图标
    if (url == null || url!.isEmpty) {
      return _default(Theme.of(context).colorScheme);
    }

    // 按物理像素解码：图标源图常为 512/1024px，而槽位只有几十 dp。
    // 不限制解码尺寸会把整张原图作为纹理上传，列表滚动时每进一行就多一次
    // 解码 + 纹理上传尖峰。
    final decodePx = (width * MediaQuery.devicePixelRatioOf(context)).round();

    // 本地文件路径（如应用图标缓存 app_icons/*.png）或网络 URL。
    //
    // 网络图标直接用 CachedNetworkImageProvider + Image，而不是
    // CachedNetworkImage：后者在 OctoImage 中为每张异步加载的图片始终保留
    // FadeTransition / OpacityLayer（默认图占位还会跑 1s 淡出），快速滑动
    // 一段网格会同时积累几十个合成层和动画，在 120Hz 等高刷设备上挤压帧预算。
    // 这里保留磁盘缓存与按物理像素解码，但图标就绪即显示、不做淡入淡出。
    final Widget image;
    if (_isLocalPath) {
      final raw = url!;
      final path = raw.startsWith('file://') ? raw.substring(7) : raw;
      final provider = _providerFor(
        key: 'local:$path:$decodePx',
        create: () =>
            ResizeImage.resizeIfNeeded(decodePx, null, FileImage(File(path))),
      );
      image = Image(
        image: provider,
        width: width,
        height: height,
        fit: fit,
        filterQuality: FilterQuality.low,
        errorBuilder: (context, _, __) =>
            _default(Theme.of(context).colorScheme),
      );
    } else {
      final provider = _providerFor(
        key: 'net:$url:$decodePx',
        create: () => ResizeImage.resizeIfNeeded(
          decodePx,
          decodePx,
          CachedNetworkImageProvider(
            url!,
            maxWidth: decodePx,
            maxHeight: decodePx,
          ),
        ),
      );
      image = Image(
        image: provider,
        width: width,
        height: height,
        fit: fit,
        filterQuality: FilterQuality.low,
        // 就绪前显示纯色占位；frame 到达后直接替换，不启动淡入动画。
        frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
          if (wasSynchronouslyLoaded || frame != null) return child;
          return SizedBox(
            width: width,
            height: height,
            child: ColoredBox(
              color: Theme.of(context).colorScheme.surfaceContainerHighest,
            ),
          );
        },
        errorBuilder: (context, _, __) =>
            _default(Theme.of(context).colorScheme),
      );
    }

    // 调用方已有父级裁剪（如 AppCardWidget 的圆角 ClipRRect）时会传
    // borderRadius: 0；此时不要再套一层无意义的 ClipRRect。
    if (borderRadius <= 0) return image;
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: image,
    );
  }

  /// 默认图标（安卓）
  Widget _default(ColorScheme scheme) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(borderRadius),
      ),
      child: const Icon(TablerIcons.brand_android, color: Colors.grey),
    );
  }
}
