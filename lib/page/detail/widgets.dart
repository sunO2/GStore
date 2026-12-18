/// 详情页面可复用的 Section 组件
library;

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/model/AppDetailInfo.dart';
import 'package:gstore/core/model/StatTag.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/core.dart';
import 'package:qr_flutter/qr_flutter.dart';

export 'readme_view.dart';

/// 统一的详情页 Section 卡片容器
///
/// 详情页各 Section 统一复用，替代手写容器样式：
/// - surface 背景 + outlineVariant 细边框 + AppRadius.lg 圆角（非 primaryContainer 色块）
/// - 标题行：可选 icon（primary 色 iconMD）+ 标题（titleSmall 加粗）+ 可选 count + Spacer + 可选 trailing
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    this.icon,
    this.count,
    this.trailing,
    required this.children,
  });

  /// 标题文本
  final String title;

  /// 标题左侧图标（可选）
  final IconData? icon;

  /// 标题右侧计数（可选，位于标题与 trailing 之间）
  final Widget? count;

  /// 标题行最右侧内容（可选）
  final Widget? trailing;

  /// 卡片内容区子组件
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Container(
      margin: AppSpacing.onlyBottomSM,
      padding: AppSpacing.allLG,
      decoration: BoxDecoration(
        color: colorScheme.surface,
        border: AppBorders.all(context, color: colorScheme.outlineVariant),
        borderRadius: AppRadius.allLG,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: AppTypography.iconMD,
                  color: colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: AppTypography.weightSemiBold,
                ),
              ),
              if (count != null) ...[
                const SizedBox(width: AppSpacing.xs),
                count!,
              ],
              const Spacer(),
              if (trailing != null) trailing!,
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          ...children,
        ],
      ),
    );
  }
}

/// 统计标签 chip：语义类型映射当前主题 ColorScheme（不硬编码颜色）
class _StatTagChip extends StatelessWidget {
  final StatTag tag;

  const _StatTagChip({required this.tag});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = switch (tag.kind) {
      StatTagKind.stars => scheme.tertiary,
      StatTagKind.watchers => scheme.primary,
      StatTagKind.forks => scheme.secondary,
      StatTagKind.downloads => scheme.primary,
      StatTagKind.rating => scheme.tertiary,
      StatTagKind.favorites => scheme.error,
    };
    return Container(
      padding: AppSpacing.horizontalMD_verticalXS,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: AppRadius.allMD,
        // 语义色背景/边框随主题，宽度随 borderStyle
        border: AppBorders.all(
          context,
          color: color.withValues(alpha: 0.32),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(tag.icon, size: AppTypography.iconXS, color: color),
          const SizedBox(width: AppSpacing.xs),
          Text(
            tag.text,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color,
                  fontWeight: AppTypography.weightMedium,
                ),
          ),
        ],
      ),
    );
  }
}

/// 应用信息区的一条轻量标签（来自 `extra.infoTags` / 下载项 / 渠道扩展字段）。
class _InfoTag {
  const _InfoTag({
    required this.key,
    required this.label,
    required this.value,
    this.icon,
  });

  final String key;
  final String label;
  final String value;
  final IconData? icon;
}

/// 通用信息标签 chip（与统计 chip 区分：使用主题 surface 色，不占用统计语义色）。
class _InfoTagChip extends StatelessWidget {
  const _InfoTagChip({required this.tag});

  final _InfoTag tag;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: AppTypography.weightMedium,
        );
    return Tooltip(
      message: '${tag.label} ${tag.value}',
      child: LayoutBuilder(
        builder: (context, constraints) {
          return Container(
            constraints: BoxConstraints(maxWidth: constraints.maxWidth),
            padding: AppSpacing.horizontalMD_verticalXS,
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: AppRadius.allMD,
              border: AppBorders.all(context, color: scheme.outlineVariant),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tag.icon != null) ...[
                  Icon(tag.icon,
                      size: AppTypography.iconXS,
                      color: scheme.onSurfaceVariant),
                  const SizedBox(width: AppSpacing.xs),
                ],
                Flexible(
                  child: Text(
                    '${tag.label} ${tag.value}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    softWrap: true,
                    style: textStyle,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 详情页轻量骨架占位条（主题色，无 shimmer 动画，避免列表滚动额外光栅开销）。
class DetailSkeletonBar extends StatelessWidget {
  const DetailSkeletonBar({
    super.key,
    this.width,
    this.height = 12,
    this.radius = AppRadius.sm,
  });

  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      width: width ?? double.infinity,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(radius),
        ),
      ),
    );
  }
}

/// 应用信息区加载占位：结构/行高与真实 [AppInfoSection] 的折叠态一致
/// （标题 + 4 行基础信息 + 标签行），数据到达后原地填充，减少区块高度跳动；
/// 若真实数据缺失某行，区块通过外层 AnimatedSize 平滑收起。
class AppInfoSectionPlaceholder extends StatelessWidget {
  const AppInfoSectionPlaceholder({super.key});

  @override
  Widget build(BuildContext context) {
    Widget row({required double labelWidth, required double valueWidth}) {
      return Padding(
        padding: AppSpacing.onlyBottomSM,
        child: Row(
          children: [
            const DetailSkeletonBar(width: 14, height: 14, radius: 7),
            const SizedBox(width: AppSpacing.sm),
            DetailSkeletonBar(width: labelWidth, height: 12),
            const SizedBox(width: AppSpacing.sm),
            DetailSkeletonBar(width: valueWidth, height: 12),
          ],
        ),
      );
    }

    return SectionCard(
      title: '应用信息',
      icon: TablerIcons.info_circle,
      children: [
        row(labelWidth: 36, valueWidth: 132),
        row(labelWidth: 60, valueWidth: 96),
        row(labelWidth: 48, valueWidth: 120),
        row(labelWidth: 36, valueWidth: 72),
        const Padding(
          padding: EdgeInsets.only(top: AppSpacing.sm),
          child: Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              DetailSkeletonBar(width: 64, height: 20, radius: AppRadius.md),
              DetailSkeletonBar(width: 84, height: 20, radius: AppRadius.md),
              DetailSkeletonBar(width: 56, height: 20, radius: AppRadius.md),
            ],
          ),
        ),
      ],
    );
  }
}

/// 应用信息 Section（可折叠）
///
/// 展示应用基础信息（包名/当前版本/开发者/渠道，字段非空才渲染），
/// 存在可展开内容（项目主页/统计标签）时提供展开/收起按钮：
/// - 默认收起：仅渲染基础行
/// - 展开追加：项目主页（primary 色）+ 统计 StatTag chips
///   （优先 info.buildStatTags()，为空 fallback 到 info.statistics?.buildStatTags()）
/// - 无可展开内容 → 隐藏展开按钮
/// - 基础行与可展开内容全空 → SizedBox.shrink
///
/// 占位填充策略：折叠态限制基础行 4 行、标签 4 个（对应加载占位容量）；
/// 超出部分统一收进展开区，数据字段缺失时不占位、不渲染空行。
/// 详情页归一化兜底数据：当详情对象某字段为空时，由 [DetailState] 解析好的
/// 上一次非空详情值 / 路由请求值补位，避免应用信息区出现空白行。
class DetailInfoFallback {
  const DetailInfoFallback({
    this.packageName,
    this.version,
    this.developer,
    this.channelId,
    this.projectUrl,
  });

  final String? packageName;
  final String? version;
  final String? developer;
  final String? channelId;
  final String? projectUrl;
}

String? _firstNonEmpty(Iterable<String?> values) {
  for (final value in values) {
    if (value != null && value.trim().isNotEmpty) return value;
  }
  return null;
}

class AppInfoSection extends StatefulWidget {
  final IDetailInfo info;

  /// 详情字段缺失时的兜底（来自上一次有效详情或路由 request）。
  final DetailInfoFallback? fallback;

  const AppInfoSection({
    super.key,
    required this.info,
    this.fallback,
  });

  @override
  State<AppInfoSection> createState() => _AppInfoSectionState();
}

class _AppInfoSectionState extends State<AppInfoSection> {
  bool _expanded = false;

  /// 与加载占位容量对齐的折叠上限。
  static const int _maxCollapsedRows = 4;
  static const int _maxCollapsedChips = 4;

  @override
  Widget build(BuildContext context) {
    final info = widget.info;
    final extra = info.extra;
    final fallback = widget.fallback;

    // labels 仍保持渠道返回顺序；空 label/value 视为缺失直接过滤，避免空行。
    // 若 labels 缺少基础字段，再用模型/extra/兜底补齐。
    final labels = [
      for (final label in info.labels)
        if (label.label.trim().isNotEmpty && label.value.trim().isNotEmpty)
          label,
    ];
    final hasLabels = labels.isNotEmpty;
    final labelKeys = labels.map((label) => label.key).toSet();

    final version = _firstNonEmpty([
      info.version,
      extra['version']?.toString(),
      fallback?.version,
    ]);
    final developer = _firstNonEmpty([
      info.developer,
      extra['developer']?.toString(),
      fallback?.developer,
    ]);
    final projectUrl = _firstNonEmpty([
      info.projectUrl,
      extra['projectUrl']?.toString(),
      fallback?.projectUrl,
    ]);
    final webSite = _firstNonEmpty([
      extra['webSite']?.toString(),
      extra['website']?.toString(),
    ]);
    final channelId = _firstNonEmpty([
          info.channelId,
          extra['channelId']?.toString(),
          fallback?.channelId,
        ]) ??
        '';
    final packageName = _firstNonEmpty([
          info.packageName,
          extra['packageName']?.toString(),
          fallback?.packageName,
        ]) ??
        '';

    final infoTags = _buildInfoTags(info);
    var statTags = info.buildStatTags();
    if (statTags.isEmpty) {
      statTags = info.statistics?.buildStatTags() ?? const [];
    }
    // 安装包大小/下载量已由下载文件列表展示，信息区不再重复。
    statTags =
        statTags.where((tag) => tag.tooltip != '下载量').toList(growable: false);

    // 按「基础行 / 标签 chips」分组；缺失字段不生成任何行，避免占位空洞。
    final basicRows = <Widget>[];
    if (hasLabels) {
      for (final label in labels) {
        if (_isSuppressedDetailLabel(label.key, label.label)) continue;
        basicRows.add(
          _InfoRow(
            icon: _labelIcon(label.icon),
            label: label.label,
            value: label.value,
          ),
        );
      }
    } else {
      if (packageName.isNotEmpty) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.package,
            label: '包名',
            value: packageName,
          ),
        );
      }
      if (version != null) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.tag,
            label: '当前版本',
            value: version,
          ),
        );
      }
      if (developer != null) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.user,
            label: '开发者',
            value: developer,
          ),
        );
      }
      if (channelId.isNotEmpty) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.building_store,
            label: '渠道',
            value: channelId,
          ),
        );
      }
    }
    // labels 已存在但缺字段时补齐，不覆盖 labels 的顺序与值。
    if (hasLabels) {
      if (!labelKeys.contains('package') && packageName.isNotEmpty) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.package,
            label: '包名',
            value: packageName,
          ),
        );
      }
      if (!labelKeys.contains('version') && version != null) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.tag,
            label: '当前版本',
            value: version,
          ),
        );
      }
      if (!labelKeys.contains('developer') &&
          developer != null &&
          developer.isNotEmpty) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.user,
            label: '开发者',
            value: developer,
          ),
        );
      }
      if (!labelKeys.contains('channel') && channelId.isNotEmpty) {
        basicRows.add(
          _InfoRow(
            icon: TablerIcons.building_store,
            label: '渠道',
            value: channelId,
          ),
        );
      }
    }

    final chipWidgets = <Widget>[
      for (final tag in infoTags) _InfoTagChip(tag: tag),
      for (final tag in statTags) _StatTagChip(tag: tag),
    ];

    if (basicRows.isEmpty &&
        chipWidgets.isEmpty &&
        projectUrl == null &&
        webSite == null) {
      return const SizedBox.shrink();
    }

    // 折叠态容量对齐加载占位（4 行基础信息 + 4 个标签）；超出部分收进展开区。
    final visibleRows =
        basicRows.take(_maxCollapsedRows).toList(growable: false);
    final hiddenRows =
        basicRows.skip(_maxCollapsedRows).toList(growable: false);
    final visibleChips =
        chipWidgets.take(_maxCollapsedChips).toList(growable: false);
    final hiddenChips =
        chipWidgets.skip(_maxCollapsedChips).toList(growable: false);
    final hasExpandable =
        projectUrl != null ||
        webSite != null ||
        hiddenRows.isNotEmpty ||
        hiddenChips.isNotEmpty;

    final primary = Theme.of(context).colorScheme.primary;

    return SectionCard(
      title: '应用信息',
      icon: TablerIcons.info_circle,
      trailing: hasExpandable
          ? IconButton(
              onPressed: () => setState(() => _expanded = !_expanded),
              tooltip: _expanded ? '收起' : '展开',
              icon: AnimatedRotation(
                turns: _expanded ? 0.5 : 0.0,
                duration: AppAnimation.fast,
                curve: AppAnimation.curve,
                child: Icon(
                  _expanded ? TablerIcons.chevron_up : TablerIcons.chevron_down,
                  color: primary,
                ),
              ),
            )
          : null,
      children: [
        ...visibleRows,
        // 信息标签 + 统计 chips（折叠态最多展示 4 个，其余收进展开区）。
        if (visibleChips.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: visibleChips,
            ),
          ),
        // 展开区：超出占位容量的行/标签 + 项目主页/官网链接。
        AnimatedSize(
          duration: AppAnimation.medium,
          curve: AppAnimation.curve,
          alignment: Alignment.topCenter,
          child: _expanded
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ...hiddenRows,
                    if (hiddenChips.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.sm),
                        child: Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.xs,
                          children: hiddenChips,
                        ),
                      ),
                    if (projectUrl != null)
                      _InfoRow(
                        icon: TablerIcons.link,
                        label: '项目主页',
                        value: projectUrl,
                        valueColor: primary,
                      ),
                    if (webSite != null)
                      _InfoRow(
                        icon: TablerIcons.world,
                        label: '官网',
                        value: webSite,
                        valueColor: primary,
                      ),
                  ],
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  bool _isSuppressedDetailLabel(String key, String label) {
    final normalizedKey = key.trim().toLowerCase();
    final normalizedLabel = label.trim();
    return normalizedKey == 'size' ||
        normalizedKey == 'downloadcount' ||
        normalizedKey == 'downloads' ||
        normalizedKey == 'pushedat' ||
        normalizedKey == 'publishedat' ||
        normalizedKey == 'updatedat' ||
        normalizedLabel == '安装包' ||
        normalizedLabel == '下载量' ||
        normalizedLabel == '最近更新' ||
        normalizedLabel == '更新时间' ||
        normalizedLabel == '发布';
  }

  List<_InfoTag> _buildInfoTags(IDetailInfo info) {
    final out = <_InfoTag>[];
    final seen = <String>{};
    final extra = info.extra;

    void add(String key, String label, String? value, {IconData? icon}) {
      final text = value?.trim() ?? '';
      if (key.isEmpty || label.isEmpty || text.isEmpty) return;
      if (_isSuppressedDetailLabel(key, label)) return;
      if (!seen.add('$label:$text')) return;
      out.add(_InfoTag(key: key, label: label, value: text, icon: icon));
    }

    final rawTags = extra['infoTags'];
    if (rawTags is List) {
      for (final raw in rawTags) {
        if (raw is! Map) continue;
        final label = raw['label']?.toString() ?? '';
        final value = raw['value']?.toString() ?? '';
        final key = raw['key']?.toString() ?? label;
        final icon = _labelIcon(raw['icon']?.toString());
        add(key, label, value, icon: icon);
      }
    }

    final categories = extra['categories'] ?? extra['category'];
    if (categories is List) {
      add(
          'categories',
          '分类',
          categories
              .map((value) => value.toString())
              .where((v) => v.isNotEmpty)
              .join(' / '),
          icon: TablerIcons.category);
    } else if (categories != null) {
      add('categories', '分类', categories.toString(),
          icon: TablerIcons.category);
    }

    add('license', '许可证', extra['license']?.toString(),
        icon: TablerIcons.file_text);
    add('language', '语言', extra['language']?.toString(),
        icon: TablerIcons.language);
    add('openIssues', 'Issues', extra['openIssues']?.toString(),
        icon: TablerIcons.message_circle);
    add('builtBy', '构建者', extra['builtBy']?.toString(), icon: TablerIcons.user);
    final buildNum = extra['num'];
    if (buildNum != null && buildNum.toString().trim().isNotEmpty) {
      add('buildNum', '构建号', '#${buildNum.toString()}', icon: TablerIcons.tag);
    }
    final installTimes = extra['installTimes'];
    if (installTimes is num) {
      add('installTimes', '安装次数', formatFileCount(installTimes.toInt()),
          icon: TablerIcons.cloud_download);
    }
    add('env', '环境', extra['env']?.toString(), icon: TablerIcons.world);

    final permissions = info.permissions;
    if (permissions != null && permissions.isNotEmpty) {
      add('permissions', '权限', '${permissions.length} 项',
          icon: TablerIcons.shield);
    }
    final screenshots = info.screenshots;
    if (screenshots != null && screenshots.isNotEmpty) {
      add('screenshots', '截图', '${screenshots.length} 张',
          icon: TablerIcons.photo);
    }

    final download = _latestDownload(info.downloads);
    if (download != null) {
      add('platform', '平台', download.platform, icon: TablerIcons.device_mobile);
    }

    return out;
  }

  DownloadInfo? _latestDownload(List<DownloadInfo> downloads) {
    if (downloads.isEmpty) return null;
    var best = downloads.first;
    for (final item in downloads.skip(1)) {
      final bestAt = best.publishedAt?.millisecondsSinceEpoch ?? 0;
      final itemAt = item.publishedAt?.millisecondsSinceEpoch ?? 0;
      if (itemAt > bestAt) best = item;
    }
    return best;
  }
}

/// 版本角标组件
///
/// 展示当前安装版本与最新版本对比（仅由调用方在应用已安装时渲染）：
/// - chip 标签 '当前版本 {installedVersion}'
/// - 已安装且 latest != installed → 右上角小胶囊角标 'v{latestVersion}'
/// - 两者皆空 → SizedBox.shrink
class VersionBadge extends StatelessWidget {
  final String? latestVersion;
  final String? installedVersion;

  const VersionBadge({
    super.key,
    required this.latestVersion,
    required this.installedVersion,
  });

  @override
  Widget build(BuildContext context) {
    final latest = latestVersion;
    final installed = installedVersion;
    if (latest == null && installed == null) {
      return const SizedBox.shrink();
    }

    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;

    final chip = Container(
      padding: AppSpacing.horizontalMD_verticalXS,
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer.withValues(alpha: 0.4),
        borderRadius: AppRadius.allMD,
        border: AppBorders.all(context, color: colorScheme.primary),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            TablerIcons.tag,
            size: AppTypography.iconXS,
            color: colorScheme.primary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Text(
            installed != null ? '当前版本 $installed' : latest ?? '',
            style: textTheme.labelMedium?.copyWith(
              color: colorScheme.primary,
              fontWeight: AppTypography.weightMedium,
            ),
          ),
        ],
      ),
    );

    final showBadge = installed != null &&
        latest != null &&
        latest.isNotEmpty &&
        installed != latest;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        chip,
        if (showBadge)
          Positioned(
            top: -AppSpacing.sm - 2,
            right: -AppSpacing.sm - 4,
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 3,
                vertical: 1,
              ),
              decoration: BoxDecoration(
                color: colorScheme.primaryContainer,
                borderRadius: AppRadius.allMD,
              ),
              child: Text(
                'v$latest',
                style: textTheme.labelSmall?.copyWith(
                  color: colorScheme.onPrimaryContainer,
                  fontSize: 9,
                  fontWeight: AppTypography.weightSemiBold,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 下载链接 Section
class DownloadsSection extends StatelessWidget {
  final IDetailInfo info;
  final void Function(DownloadInfo)? onDownloadTap;
  final void Function(DownloadInfo)? onLongPress;

  /// 是否加载中（分块加载未就绪时渲染骨架占位，完成态渲染真实列表）
  final bool loading;

  const DownloadsSection({
    super.key,
    required this.info,
    this.onDownloadTap,
    this.onLongPress,
    this.loading = false,
  });

  /// 过滤出当前平台的可下载文件
  /// 显示 .apk、.xapk、.aab (Android App Bundle) 或 .zip 文件
  List<DownloadInfo> _filterPlatformDownloads(List<DownloadInfo> downloads) {
    return downloads.where((download) {
      final fileName = download.name.toLowerCase();
      // 检查文件扩展名
      if (fileName.endsWith('.apk')) return true;
      if (fileName.endsWith('.xapk')) return true; // Android 分包安装包
      if (fileName.endsWith('.aab')) return true; // Android App Bundle
      if (fileName.endsWith('.ipa')) return true; // iOS
      if (fileName.endsWith('.hap')) return true; // Harmony
      if (fileName.endsWith('.zip')) {
        // zip 文件需要进一步检查名称
        // 通常包含 "universal", "android", "arm" 等关键词的是 Android 包
        final keywords = ['universal', 'android', 'arm', 'mobile', 'app'];
        return keywords.any((keyword) => fileName.contains(keyword));
      }
      return false;
    }).toList();
  }

  /// 加载中骨架：卡片标题/图标保持稳定（避免完成态布局跳动），
  /// 内容区渲染 3 行轻量骨架（AppLoading 圆环 + 主题色灰条），与 _DownloadItem 行结构对齐
  Widget _buildLoadingSkeleton(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final skeletonColor = colorScheme.surfaceContainerHighest;

    Widget bar({required double height, double? width}) {
      return Container(
        height: height,
        width: width,
        decoration: BoxDecoration(
          color: skeletonColor,
          borderRadius: AppRadius.allSM,
        ),
      );
    }

    return SectionCard(
      title: '下载文件',
      icon: TablerIcons.download,
      children: [
        for (var i = 0; i < 3; i++)
          Padding(
            padding: AppSpacing.onlyBottomSM,
            child: Row(
              children: [
                // 与 _DownloadItem 图标位对齐的加载指示
                const AppLoading(size: AppLoadingSize.small),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 文件名灰条
                      bar(height: 14),
                      const SizedBox(height: AppSpacing.xs),
                      // 版本信息灰条
                      bar(height: 10, width: 120),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  DateTime? _updatedAt(List<DownloadInfo> downloads) {
    for (final download in downloads) {
      if (download.publishedAt != null) return download.publishedAt;
    }
    final raw = info.extra['pushedAt'] ??
        info.extra['updatedAt'] ??
        info.extra['updateTime'];
    if (raw is num) {
      return DateTime.fromMillisecondsSinceEpoch(raw.toInt());
    }
    if (raw is String) {
      return DateTime.tryParse(raw);
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    if (loading) return _buildLoadingSkeleton(context);

    final colorScheme = Theme.of(context).colorScheme;
    // 过滤出当前平台的文件
    final filteredDownloads = _filterPlatformDownloads(info.downloads);

    if (filteredDownloads.isEmpty) {
      return SectionCard(
        title: '下载文件',
        icon: TablerIcons.download,
        children: [
          Row(
            children: [
              Icon(
                TablerIcons.info_circle,
                size: AppTypography.iconMD,
                color: colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  info.downloads.isEmpty ? '该应用暂无可下载文件' : '该应用暂无适配当前平台的文件',
                  style: TextStyle(
                    color: colorScheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                  ),
                ),
              ),
            ],
          ),
        ],
      );
    }

    final updatedAt = _updatedAt(filteredDownloads);
    return SectionCard(
      title: '下载文件',
      icon: TablerIcons.download,
      count: Container(
        padding:
            EdgeInsets.symmetric(horizontal: AppSpacing.sm * 1.5, vertical: 1),
        decoration: BoxDecoration(
          color: colorScheme.primary.withAlpha(AppColors.alphaLow),
          borderRadius: AppRadius.allMD,
        ),
        child: Text(
          '${filteredDownloads.length} 个文件',
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: colorScheme.primary,
                fontSize: AppTypography.sizeXXS,
              ),
        ),
      ),
      trailing: updatedAt != null
          ? Text(
              '更新于 ${_formatDate(updatedAt)}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    fontSize: AppTypography.sizeXXS,
                    color: colorScheme.onSurfaceVariant,
                  ),
            )
          : null,
      children: [
        ...filteredDownloads.map((download) => _DownloadItem(
              download: download,
              onTap: onDownloadTap,
              onLongPress: onLongPress,
            )),
      ],
    );
  }

  String _formatDate(DateTime date) {
    final now = DateTime.now();
    final difference = now.difference(date);

    if (difference.inDays == 0) {
      if (difference.inHours == 0) {
        if (difference.inMinutes == 0) {
          return '刚刚';
        }
        return '${difference.inMinutes} 分钟前';
      }
      return '${difference.inHours} 小时前';
    } else if (difference.inDays < 7) {
      return '${difference.inDays} 天前';
    } else {
      return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
    }
  }
}

class _DownloadItem extends StatelessWidget {
  final DownloadInfo download;
  final void Function(DownloadInfo)? onTap;
  final void Function(DownloadInfo)? onLongPress;

  const _DownloadItem({
    required this.download,
    this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final fileName = download.name;

    return Container(
      margin: AppSpacing.onlyBottomSM,
      child: InkWell(
        onLongPress: onLongPress != null ? () => onLongPress!(download) : null,
        borderRadius: AppRadius.allMD,
        child: Container(
          padding: AppSpacing.allMD,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Theme.of(context).colorScheme.surfaceContainerHighest,
                Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withAlpha(AppColors.alphaMedium),
              ],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            border: AppBorders.all(
              context,
              color: Theme.of(context)
                  .colorScheme
                  .primary
                  .withAlpha(AppColors.alphaLower),
            ),
            borderRadius: AppRadius.allMD,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 文件名
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Tooltip(
                          message: fileName,
                          child: Text(
                            fileName,
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(
                                  fontWeight: AppTypography.weightMedium,
                                ),
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (download.version != null) ...[
                          SizedBox(height: AppSpacing.xs),
                          Row(
                            children: [
                              Icon(
                                TablerIcons.tag,
                                size: AppTypography.iconXS,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                              SizedBox(width: AppSpacing.xs),
                              Text(
                                download.version!,
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurfaceVariant,
                                      fontSize: AppTypography.sizeXXS,
                                    ),
                              ),
                            ],
                          ),
                        ],

                        // 不可下载原因提示（脚本渠道：未配置凭证/认证失败）
                        if (!download.downloadable &&
                            download.note?.isNotEmpty == true) ...[
                          SizedBox(height: AppSpacing.xs),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(
                                TablerIcons.info_circle,
                                size: AppTypography.iconXS,
                                color: Theme.of(context).colorScheme.error,
                              ),
                              SizedBox(width: AppSpacing.xs),
                              Expanded(
                                child: Text(
                                  download.note!,
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(
                                        color:
                                            Theme.of(context).colorScheme.error,
                                        fontSize: AppTypography.sizeXXS,
                                      ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  // 下载按钮（不可下载时禁用：脚本未生成下载地址，如未配置凭证/认证失败）
                  if (onTap != null)
                    InkWell(
                      onTap:
                          download.downloadable ? () => onTap!(download) : null,
                      borderRadius: AppRadius.allXL,
                      child: Container(
                        padding: AppSpacing.allSM,
                        child: Icon(
                          download.downloadable
                              ? TablerIcons.download
                              : TablerIcons.ban,
                          size: AppTypography.iconLG,
                          color: download.downloadable
                              ? Theme.of(context).colorScheme.primary
                              : Theme.of(context).colorScheme.outline,
                        ),
                      ),
                    ),
                ],
              ),
              // 详细信息行（自动换行，防标签越界）
              SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  // extra 标签（优先，带 icon）
                  if (download.extra != null)
                    ...download.extra!.entries.map((e) => _buildInfoChip(
                          context,
                          _iconFromName(e.value.iconName) ??
                              TablerIcons.info_circle,
                          e.value.text,
                          _colorForTag(e.key, Theme.of(context).colorScheme),
                        )),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Material 图标名 → IconData 映射（未知返回 null）
  IconData? _iconFromName(String? name) {
    switch (name) {
      case 'sd_card':
        return TablerIcons.device_sd_card;
      case 'sd_storage':
        return TablerIcons.device_sd_card;
      case 'phone_android':
        return TablerIcons.device_mobile;
      case 'build':
        return TablerIcons.tool;
      case 'cloud':
        return TablerIcons.cloud_filled;
      case 'download':
        return TablerIcons.download;
      case 'cloud_download':
        return TablerIcons.cloud_download;
      case 'schedule':
        return TablerIcons.clock;
      case 'label':
        return TablerIcons.tag;
      case 'install':
        return TablerIcons.download;
      default:
        return null;
    }
  }

  /// 标签 key → 主题色（稳定映射，M3 色彩角色，禁止硬编码颜色）
  Color _colorForTag(String key, ColorScheme scheme) {
    switch (key) {
      case 'size':
        return scheme.primary;
      case 'platform':
        return scheme.secondary;
      case 'env':
        // 环境标识：中性色（非错误/危险语义）
        return scheme.onSurfaceVariant;
      case 'build':
      case 'installTimes':
      case 'install':
      case 'download_count':
      case 'downloadCount':
        // 构建号与各类计数同族
        return scheme.tertiary;
      default:
        return scheme.outline;
    }
  }

  Widget _buildInfoChip(
    BuildContext context,
    IconData icon,
    String label,
    Color color,
  ) {
    return Container(
      padding: EdgeInsets.symmetric(
          horizontal: AppSpacing.sm * 1.5, vertical: AppSpacing.xs),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: AppRadius.allXS,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: AppTypography.iconXXS, color: color),
          SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: color,
                  fontSize: AppTypography.sizeXXS,
                  fontWeight: AppTypography.weightMedium,
                ),
          ),
        ],
      ),
    );
  }
}

/// 动态标签图标名（`AppLabel.icon`）→ IconData。
///
/// 未知或 null → null（`_InfoRow` 不渲染图标）。名称集与下载项 `_iconFromName`
/// 保持一致的语义；不引入新图标名，仅做安全映射。
IconData? _labelIcon(String? name) {
  switch (name) {
    case 'tag':
    case 'label':
      return TablerIcons.tag;
    case 'user':
      return TablerIcons.user;
    case 'package':
      return TablerIcons.package;
    case 'store':
    case 'building_store':
      return TablerIcons.building_store;
    case 'download':
    case 'cloud_download':
      return TablerIcons.cloud_download;
    case 'link':
      return TablerIcons.link;
    default:
      return null;
  }
}

/// 信息行：[可选 xs icon + onSurfaceVariant label + onSurface value]
///
/// `icon` 可选：动态标签（`AppLabel.icon`）为 null / 未识别时不渲染图标，
/// label 直接顶格（仍保留 label/value 间距），既有固定键调用方传 icon 行为不变。
class _InfoRow extends StatelessWidget {
  final IconData? icon;
  final String label;
  final String value;
  final Color? valueColor;

  const _InfoRow({
    this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final icon = this.icon;
    return Padding(
      padding: AppSpacing.onlyBottomSM,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Icon(icon,
                size: AppTypography.iconXS,
                color: colorScheme.onSurfaceVariant),
            const SizedBox(width: AppSpacing.sm),
          ],
          Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: valueColor ?? colorScheme.onSurface,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 开发者信息 Section
class DeveloperSection extends StatelessWidget {
  final IDetailInfo info;

  const DeveloperSection({super.key, required this.info});

  @override
  Widget build(BuildContext context) {
    final extra = info.extra;
    final developer = extra['developer']?.toString();
    final projectUrl = extra['projectUrl']?.toString();
    final version = extra['version']?.toString();
    final channelId = extra['channelId']?.toString() ?? '';

    // 四字段全空才隐藏
    if (developer == null &&
        projectUrl == null &&
        version == null &&
        channelId.isEmpty) {
      return const SizedBox.shrink();
    }

    final primary = Theme.of(context).colorScheme.primary;
    return SectionCard(
      title: '开发者',
      icon: TablerIcons.user,
      children: [
        if (developer != null)
          _InfoRow(
            icon: TablerIcons.user,
            label: '开发者',
            value: developer,
          ),
        if (projectUrl != null)
          _InfoRow(
            icon: TablerIcons.link,
            label: '项目主页',
            value: projectUrl,
            valueColor: primary,
          ),
        if (version != null)
          _InfoRow(
            icon: TablerIcons.tag,
            label: '版本',
            value: version,
          ),
        if (channelId.isNotEmpty)
          _InfoRow(
            icon: TablerIcons.building_store,
            label: '渠道',
            value: channelId,
          ),
      ],
    );
  }
}

/// 更新日志 Section
class ChangelogSection extends StatelessWidget {
  final IDetailInfo info;

  const ChangelogSection({super.key, required this.info});

  @override
  Widget build(BuildContext context) {
    final changelog = info.extra['changelog']?.toString();
    if (changelog == null || changelog.isEmpty) {
      return const SizedBox.shrink();
    }

    return SectionCard(
      title: '更新日志',
      icon: TablerIcons.refresh_dot,
      children: [
        Text(
          changelog,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ],
    );
  }
}

/// 权限说明 Section
class PermissionsSection extends StatelessWidget {
  final IDetailInfo info;

  const PermissionsSection({super.key, required this.info});

  @override
  Widget build(BuildContext context) {
    final raw = info.extra['permissions'];
    final permissions =
        raw is List ? raw.map((e) => e.toString()).toList() : null;
    if (permissions == null || permissions.isEmpty) {
      return const SizedBox.shrink();
    }

    return SectionCard(
      title: '权限说明',
      icon: TablerIcons.shield_lock,
      children: [
        ...permissions.map((permission) => Padding(
              padding: AppSpacing.onlyBottomSM,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(TablerIcons.shield_lock,
                      size: AppTypography.sizeSM),
                  SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      permission,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
                ],
              ),
            )),
      ],
    );
  }
}

/// 下载二维码弹窗内容
///
/// 白底 QR 平板（AppColors.white 保证夜间模式可扫码）+ 应用图标与名称：
/// - QrImageView(data: 当前二维码数据, size: 108)，无 embeddedImage
/// - 实际走代理的链接（GitHub/localdb）提供"代理前缀"开关：默认开启（代理 URL
///   生成二维码），关闭后切换原始 URL 重新生成；状态为弹框内临时状态，不持久化
/// - AppIcon(24×24) + SizedBox(sm) + 应用名称（bodySmall）
Widget buildQrDialogContent(IDetailInfo detail, DownloadInfo download) {
  return _QrDialogContent(detail: detail, download: download);
}

/// 下载二维码弹窗内容（代理开关为弹框内临时 StatefulWidget 状态）
class _QrDialogContent extends StatefulWidget {
  const _QrDialogContent({required this.detail, required this.download});

  final IDetailInfo detail;
  final DownloadInfo download;

  @override
  State<_QrDialogContent> createState() => _QrDialogContentState();
}

class _QrDialogContentState extends State<_QrDialogContent> {
  /// 默认使用代理前缀生成二维码（关闭弹框即丢弃，不持久化）
  bool _useProxy = true;

  @override
  Widget build(BuildContext context) {
    final detail = widget.detail;
    final download = widget.download;
    final proxied = applyProxyIfNeeded(download.url, getProxy());
    final canProxy = proxied != download.url;
    final qrData = _useProxy ? proxied : download.url;

    return Container(
      padding: AppSpacing.allLG,
      decoration: const BoxDecoration(
        color: AppColors.white,
        borderRadius: AppRadius.allSM,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 200×200：长代理 URL 会生成高版本二维码，108px 时模块过小无法识别
          //（实测 180px+ 才稳定），放大保证可扫。
          SizedBox(
            width: 200,
            height: 200,
            child: Stack(
              alignment: Alignment.center,
              children: [
                QrImageView(
                  data: qrData,
                  version: QrVersions.auto,
                  size: 200,
                  // 中心图标覆盖数据区须用高纠错（H）才能恢复
                  errorCorrectionLevel: QrErrorCorrectLevel.H,
                ),
                // 白底圆角衬板 + 当前应用图标（标准 QR logo 样式；白衬板使图标
                // 边缘不直接触碰模块，解码器将其视为干净的"空白损坏区"）
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    // QR 白底衬板需保持纯白以保证夜间模式可扫码
                    color: AppColors.white,
                    borderRadius: AppRadius.allSM,
                  ),
                  alignment: Alignment.center,
                  padding: const EdgeInsets.all(6),
                  child: AppIcon(
                    url: widget.detail.icon,
                    width: 32,
                    height: 32,
                    borderRadius: AppRadius.xs,
                  ),
                ),
              ],
            ),
          ),
          // 当前二维码 URL 小字（便于确认代理前后差异）
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: Text(
              qrData,
              key: const Key('qr_data_caption'),
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          // 实际走代理的链接才显示代理开关
          if (canProxy)
            Row(
              children: [
                Text(
                  '代理前缀',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
                const Spacer(),
                Switch(
                  value: _useProxy,
                  onChanged: (v) => setState(() => _useProxy = v),
                ),
              ],
            ),
          const SizedBox(height: AppSpacing.sm),
          Builder(
            builder: (context) => Row(
              children: [
                AppIcon(
                  url: detail.icon,
                  width: 24,
                  height: 24,
                  borderRadius: AppRadius.xs,
                ),
                const SizedBox(width: AppSpacing.sm),
                Flexible(
                  child: Text(
                    detail.appName,
                    // 白板为强制白色（保证夜间可扫码），文字用固定深色保证可读
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: AppColors.textPrimary),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 判断头部 description 是否与 readme 重复
///
/// readme 非空且（description.trim() == readme.trim() ||
/// readme.trim() 以 description.trim() 开头）→ true
bool isDescriptionDuplicated(IDetailInfo? info, String description) {
  final readme = info?.readme;
  final trimmedDescription = description.trim();
  if (readme == null || readme.isEmpty || trimmedDescription.isEmpty) {
    return false;
  }
  final trimmedReadme = readme.trim();
  return trimmedDescription == trimmedReadme ||
      trimmedReadme.startsWith(trimmedDescription);
}
