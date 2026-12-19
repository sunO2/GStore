// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/compent/app_label_chips.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';

/// 发现页应用卡片。
///
/// 结构：RepaintBoundary → Semantics/Tooltip → 根 Container（主题边框）。
/// 边框宽度严格复用 [AppBorders.sideOf]，未选中/未添加颜色为 outlineVariant。
class DiscoveryAppCard extends StatelessWidget {
  final AppSummary app;
  final bool isAdded;
  final bool isSelected;
  final bool isMultiSelect;
  final bool isPending;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final VoidCallback onToggleSelection;

  const DiscoveryAppCard({
    super.key,
    required this.app,
    required this.isAdded,
    required this.isSelected,
    required this.isMultiSelect,
    required this.isPending,
    required this.onTap,
    required this.onLongPress,
    required this.onToggleSelection,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final borderColor = isSelected
        ? scheme.primary
        : isAdded
        ? scheme.primary.withValues(alpha: 0.5)
        : scheme.outlineVariant;
    final borderSide = AppBorders.sideOf(context, color: borderColor);
    final cardColor = isSelected
        ? scheme.primaryContainer.withValues(alpha: 0.35)
        : isAdded
        ? scheme.primaryContainer.withValues(alpha: 0.25)
        : scheme.surfaceCard;
    final nameColor = isAdded || isSelected
        ? scheme.onPrimaryContainer
        : scheme.onSurface;

    final statusSuffix = isPending
        ? '，正在处理'
        : isMultiSelect
        ? (isSelected ? '，已选中' : '，未选中')
        : isAdded
        ? '，已添加'
        : '';
    final semanticsLabel = '${app.name}$statusSuffix';
    final tooltipMessage = isPending ? '${app.name}（处理中）' : app.name;

    return RepaintBoundary(
      child: Semantics(
        button: true,
        selected: isSelected,
        enabled: !isPending,
        label: semanticsLabel,
        child: Tooltip(
          message: tooltipMessage,
          triggerMode: TooltipTriggerMode.manual,
          child: Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: AppRadius.allMD,
              border: Border.all(
                color: borderSide.color,
                width: borderSide.width,
                style: borderSide.style,
              ),
            ),
            child: Material(
              color: cardColor,
              child: InkWell(
                onTap: isPending ? null : onTap,
                onLongPress: isPending ? null : onLongPress,
                borderRadius: AppRadius.allMD,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Padding(
                      padding: AppSpacing.allSM,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Semantics(
                            image: true,
                            label: '${app.name} 图标',
                            child: AppIcon(
                              url: app.icon,
                              width: AppTypography.iconXXL,
                              height: AppTypography.iconXXL,
                              borderRadius: AppRadius.sm,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Flexible(
                            child: Text(
                              app.name,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: AppTypography.weightMedium,
                                color: nameColor,
                              ),
                            ),
                          ),
                          if (app.labels.isNotEmpty) ...[
                            const SizedBox(height: AppSpacing.xs),
                            AppLabelChips(labels: app.labels),
                          ],
                        ],
                      ),
                    ),
                    if (isMultiSelect)
                      Positioned(
                        left: 0,
                        top: 0,
                        child: Tooltip(
                          message: isSelected ? '取消选择' : '选择应用',
                          triggerMode: TooltipTriggerMode.manual,
                          child: SizedBox(
                            width: AppSpacing.massive,
                            height: AppSpacing.massive,
                            child: Checkbox(
                              value: isSelected,
                              onChanged: isPending
                                  ? null
                                  : (_) => onToggleSelection(),
                              materialTapTargetSize:
                                  MaterialTapTargetSize.padded,
                            ),
                          ),
                        ),
                      ),
                    if (!isMultiSelect && isAdded)
                      Positioned(
                        right: AppSpacing.xs,
                        top: AppSpacing.xs,
                        child: ExcludeSemantics(
                          child: Icon(
                            TablerIcons.circle_check_filled,
                            size: AppTypography.iconMD,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    if (isPending)
                      Positioned.fill(
                        child: AbsorbPointer(
                          child: ColoredBox(
                            color: scheme.surfaceCard.withValues(alpha: 0.55),
                            child: const Center(
                              child: AppLoading(size: AppLoadingSize.small),
                            ),
                          ),
                        ),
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
