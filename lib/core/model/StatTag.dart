import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

/// 统计标签语义类型。
///
/// 模型层只描述语义，具体颜色由组件层按当前主题 `ColorScheme` 映射，
/// 避免在数据模型中硬编码颜色（便于亮/暗主题与自定义主题适配）。
enum StatTagKind {
  stars,
  watchers,
  forks,
  downloads,
  rating,
  favorites,
}

/// 统计标签数据模型
/// 用于统一不同渠道的统计数据展示
class StatTag {
  /// 标签文本
  final String text;

  /// 图标
  final IconData icon;

  /// 语义类型（由组件层映射为主题颜色）
  final StatTagKind kind;

  /// 提示文字（可选）
  final String? tooltip;

  StatTag({
    required this.text,
    required this.icon,
    required this.kind,
    this.tooltip,
  });

  /// 创建 stars 标签（GitHub）
  factory StatTag.stars(int count) {
    String formattedCount;
    if (count >= 1000) {
      formattedCount = '${(count / 1000).toStringAsFixed(1)}k';
    } else {
      formattedCount = '$count';
    }

    return StatTag(
      text: formattedCount,
      icon: TablerIcons.star_filled,
      kind: StatTagKind.stars,
      tooltip: 'Stars',
    );
  }

  /// 创建 watchers 标签（GitHub）
  factory StatTag.watchers(int count) {
    String formattedCount;
    if (count >= 1000) {
      formattedCount = '${(count / 1000).toStringAsFixed(1)}k';
    } else {
      formattedCount = '$count';
    }

    return StatTag(
      text: formattedCount,
      icon: TablerIcons.eye,
      kind: StatTagKind.watchers,
      tooltip: 'Watchers',
    );
  }

  /// 创建 forks 标签（GitHub）
  factory StatTag.forks(int count) {
    String formattedCount;
    if (count >= 1000) {
      formattedCount = '${(count / 1000).toStringAsFixed(1)}k';
    } else {
      formattedCount = '$count';
    }

    return StatTag(
      text: formattedCount,
      icon: TablerIcons.arrows_split,
      kind: StatTagKind.forks,
      tooltip: 'Forks',
    );
  }

  /// 创建下载量标签（应用商店）
  factory StatTag.downloads(int count) {
    String formattedCount;
    if (count >= 100000000) {
      formattedCount = '${(count / 100000000).toStringAsFixed(1)}亿';
    } else if (count >= 10000) {
      formattedCount = '${(count / 10000).toStringAsFixed(1)}万';
    } else {
      formattedCount = '$count';
    }

    return StatTag(
      text: formattedCount,
      icon: TablerIcons.cloud_download,
      kind: StatTagKind.downloads,
      tooltip: '下载量',
    );
  }

  /// 创建评分标签（应用商店）
  factory StatTag.rating(double rating, [int? ratingCount]) {
    String text = rating.toStringAsFixed(1);
    if (ratingCount != null && ratingCount > 0) {
      text += ' ($ratingCount)';
    }

    return StatTag(
      text: text,
      icon: TablerIcons.star_filled,
      kind: StatTagKind.rating,
      tooltip: '评分',
    );
  }

  /// 创建收藏标签（应用商店）
  factory StatTag.favorites(int count) {
    String formattedCount;
    if (count >= 10000) {
      formattedCount = '${(count / 10000).toStringAsFixed(1)}万';
    } else {
      formattedCount = '$count';
    }

    return StatTag(
      text: formattedCount,
      icon: TablerIcons.heart,
      kind: StatTagKind.favorites,
      tooltip: '收藏',
    );
  }

  @override
  String toString() {
    return 'StatTag{text: $text, icon: $icon}';
  }
}
