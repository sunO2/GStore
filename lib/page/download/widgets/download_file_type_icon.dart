// ignore_for_file: deprecated_member_use
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/download/download_link_utils.dart';

/// 按文件名类型展示图标/缩略图的下载条目图标。
///
/// - 通用文件任务按 [classifyDownloadFile] 分类映射 Tabler 图标与主题色容器；
/// - 已完成且本地存在的图片文件优先展示 [Image.file] 缩略图（按展示尺寸解码），
///   加载失败自动回退为类型图标；
/// - 所有颜色/字号均来自主题令牌，不硬编码；
/// - 通过 [Tooltip] / [Semantics] 暴露中文文件类型标签。
class DownloadFileTypeIcon extends StatelessWidget {
  const DownloadFileTypeIcon({
    super.key,
    required this.fileName,
    this.filePath,
    this.size = 48,
    this.completed = false,
  });

  final String fileName;
  final String? filePath;
  final double size;
  final bool completed;

  @override
  Widget build(BuildContext context) {
    final kind = classifyDownloadFile(fileName);
    final label = downloadFileKindLabel(kind);
    final localPath = filePath?.trim() ?? '';
    final canShowThumbnail =
        completed && kind == DownloadFileKind.image && localPath.isNotEmpty;

    final Widget child;
    if (canShowThumbnail) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final rawPx = (size * dpr).round();
      final decodePx = rawPx < 1 ? 1 : rawPx;
      final file = File(localPath);
      child = file.existsSync()
          ? Image.file(
              file,
              width: size,
              height: size,
              fit: BoxFit.cover,
              cacheWidth: decodePx,
              cacheHeight: decodePx,
              errorBuilder: (context, error, stackTrace) =>
                  _TypeIcon(kind: kind, size: size),
            )
          : _TypeIcon(kind: kind, size: size);
    } else {
      child = _TypeIcon(kind: kind, size: size);
    }

    return Tooltip(
      message: label,
      child: Semantics(
        label: label,
        image: canShowThumbnail,
        child: SizedBox(
          width: size,
          height: size,
          child: ClipRRect(borderRadius: _radiusFor(size), child: child),
        ),
      ),
    );
  }

  BorderRadius _radiusFor(double size) {
    if (size >= 40) return AppRadius.allMD;
    if (size >= 24) return AppRadius.allSM;
    return AppRadius.allXS;
  }
}

class _TypeIcon extends StatelessWidget {
  const _TypeIcon({required this.kind, required this.size});

  final DownloadFileKind kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final palette = _paletteFor(kind, scheme);
    final iconSize = size >= 48 ? size * 0.5 : size * 0.56;
    return Container(
      width: size,
      height: size,
      color: palette.$1,
      alignment: Alignment.center,
      child: Icon(_iconFor(kind), size: iconSize, color: palette.$2),
    );
  }

  /// 类型 → (容器底色, 图标前景色)，全部来自 ColorScheme 令牌。
  static (Color, Color) _paletteFor(DownloadFileKind kind, ColorScheme scheme) {
    switch (kind) {
      case DownloadFileKind.apk:
        return (scheme.primaryContainer, scheme.onPrimaryContainer);
      case DownloadFileKind.archive:
        return (scheme.secondaryContainer, scheme.onSecondaryContainer);
      case DownloadFileKind.image:
        return (scheme.tertiaryContainer, scheme.onTertiaryContainer);
      case DownloadFileKind.video:
        return (scheme.primaryContainer, scheme.onPrimaryContainer);
      case DownloadFileKind.audio:
        return (scheme.secondaryContainer, scheme.onSecondaryContainer);
      case DownloadFileKind.document:
        return (scheme.tertiaryContainer, scheme.onTertiaryContainer);
      case DownloadFileKind.text:
        return (scheme.surfaceRaised, scheme.onSurfaceVariant);
      case DownloadFileKind.code:
        return (scheme.secondaryContainer, scheme.onSecondaryContainer);
      case DownloadFileKind.model:
        return (scheme.tertiaryContainer, scheme.onTertiaryContainer);
      case DownloadFileKind.other:
        return (scheme.surfaceRaised, scheme.onSurfaceVariant);
    }
  }

  static IconData _iconFor(DownloadFileKind kind) {
    switch (kind) {
      case DownloadFileKind.apk:
        return TablerIcons.package;
      case DownloadFileKind.archive:
        return TablerIcons.file_zip;
      case DownloadFileKind.image:
        return TablerIcons.photo;
      case DownloadFileKind.video:
        return TablerIcons.movie;
      case DownloadFileKind.audio:
        return TablerIcons.music;
      case DownloadFileKind.document:
        return TablerIcons.file_description;
      case DownloadFileKind.text:
        return TablerIcons.file_text;
      case DownloadFileKind.code:
        return TablerIcons.braces;
      case DownloadFileKind.model:
        return TablerIcons.cube;
      case DownloadFileKind.other:
        return TablerIcons.file;
    }
  }
}
