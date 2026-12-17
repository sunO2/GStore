// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';

/// 发现页渠道导航项（一次性在页面顶层计算，子组件不回调 notifier getter）。
class DiscoveryChannelEntry {
  final String? code;
  final IconData icon;
  final String label;
  final String tooltip;
  final int count;
  final bool selected;

  const DiscoveryChannelEntry({
    required this.code,
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.count,
    required this.selected,
  });
}

/// 宽屏左侧渠道导航栏。
class DiscoverySidebar extends StatelessWidget {
  final List<DiscoveryChannelEntry> entries;
  final ValueChanged<String?> onSelected;

  const DiscoverySidebar({
    super.key,
    required this.entries,
    required this.onSelected,
  });

  static const double width = 96;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final scheme = Theme.of(context).colorScheme;

    return Container(
      width: width,
      decoration: BoxDecoration(
        border: Border(
          right: AppBorders.sideOf(context, color: scheme.outlineVariant),
        ),
      ),
      child: Column(
        children: [
          _SidebarItem(
            entry: entries.first,
            onTap: () => onSelected(entries.first.code),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              padding: EdgeInsets.zero,
              itemCount: entries.length - 1,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final entry = entries[index + 1];
                return _SidebarItem(
                  entry: entry,
                  onTap: () => onSelected(entry.code),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  final DiscoveryChannelEntry entry;
  final VoidCallback onTap;

  const _SidebarItem({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = entry.selected
        ? scheme.primary
        : scheme.onSurfaceVariant;

    return Semantics(
      button: true,
      selected: entry.selected,
      label: '${entry.tooltip}，${entry.count} 个应用',
      child: Tooltip(
        message: '${entry.tooltip}（${entry.count}）',
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 76),
            width: double.infinity,
            decoration: BoxDecoration(
              color: entry.selected
                  ? scheme.primaryContainer.withValues(alpha: 0.5)
                  : null,
              border: entry.selected
                  ? Border(
                      left: AppBorders.sideOf(context, color: scheme.primary),
                    )
                  : null,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.xs,
                vertical: AppSpacing.sm,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  BrandBadge3D(
                    size: 32,
                    textureIcon: entry.icon,
                    textureIconColor: foreground,
                    autoRotate: false,
                    tapToSpin: false,
                    semanticLabel: entry.label,
                    fallbackChild: Icon(
                      entry.icon,
                      size: AppTypography.iconLG,
                      color: foreground,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    entry.label,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: foreground,
                      fontWeight: AppTypography.weightMedium,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '${entry.count}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                    maxLines: 1,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 窄屏顶部横向渠道条。
class DiscoveryChannelChips extends StatelessWidget {
  final List<DiscoveryChannelEntry> entries;
  final ValueChanged<String?> onSelected;

  const DiscoveryChannelChips({
    super.key,
    required this.entries,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();

    return SizedBox(
      height: 52,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.sm,
        ),
        itemCount: entries.length,
        separatorBuilder: (_, __) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (context, index) {
          final entry = entries[index];
          return _ChannelChip(
            entry: entry,
            onTap: () => onSelected(entry.code),
          );
        },
      ),
    );
  }
}

class _ChannelChip extends StatelessWidget {
  final DiscoveryChannelEntry entry;
  final VoidCallback onTap;

  const _ChannelChip({required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final foreground = entry.selected
        ? scheme.onPrimaryContainer
        : scheme.onSurfaceVariant;

    return Semantics(
      button: true,
      selected: entry.selected,
      label: '${entry.tooltip}，${entry.count} 个应用',
      child: Tooltip(
        message: '${entry.tooltip}（${entry.count}）',
        child: Material(
          color: entry.selected
              ? scheme.primaryContainer
              : scheme.surfaceContainerHighest,
          borderRadius: AppRadius.allXL,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: AppSpacing.huge),
              child: Padding(
                padding: AppSpacing.chipPadding,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      entry.icon,
                      size: AppTypography.iconMD,
                      color: entry.selected
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      entry.label,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: foreground,
                        fontWeight: AppTypography.weightMedium,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Text(
                      '${entry.count}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: foreground.withValues(alpha: 0.8),
                      ),
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
