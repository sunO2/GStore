import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

/// GStore 浏览页的单行应用条目。
///
/// 只负责展示（图标/名称/描述/加入按钮）与动作回传，不持有任何状态：
/// 「加入/已加入」由父页面根据后端状态传入，避免行内重复请求。
class GStoreAppRow extends StatelessWidget {
  const GStoreAppRow({
    super.key,
    required this.app,
    required this.isAdded,
    required this.isBusy,
    required this.onAdd,
    required this.onRemove,
    this.onTap,
  });

  final AppSummary app;
  final bool isAdded;
  final bool isBusy;
  final VoidCallback onAdd;
  final VoidCallback onRemove;

  /// 点击左侧应用信息区域进入详情；右侧加入/移除按钮保持独立动作。
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final displayName = app.name.isEmpty ? app.appId : app.name;
    return Card(
      elevation: 0,
      margin: AppSpacing.onlyVerticalXS,
      color: theme.colorScheme.surfaceCard,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.allMD,
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: AppSpacing.allMD,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Tooltip(
                message: '查看 $displayName 详情',
                child: Semantics(
                  button: true,
                  child: InkWell(
                    onTap: onTap,
                    borderRadius: AppRadius.allMD,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        AppIcon(
                          url: app.icon,
                          width: 44,
                          height: 44,
                          borderRadius: AppRadius.sm,
                        ),
                        const SizedBox(width: AppSpacing.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                displayName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall,
                              ),
                              if (app.des.isNotEmpty) ...[
                                const SizedBox(height: AppSpacing.xs),
                                Text(
                                  app.des,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _ActionButton(
              isAdded: isAdded,
              isBusy: isBusy,
              onAdd: onAdd,
              onRemove: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}

/// 加入/已加入动作按钮：已加入点击走移除确认（由父页面弹确认层）。
class _ActionButton extends StatelessWidget {
  const _ActionButton({
    required this.isAdded,
    required this.isBusy,
    required this.onAdd,
    required this.onRemove,
  });

  final bool isAdded;
  final bool isBusy;
  final VoidCallback onAdd;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const busyIndicator = SizedBox(
      width: AppTypography.iconSM,
      height: AppTypography.iconSM,
      child: AppLoading(size: AppLoadingSize.small),
    );
    if (isAdded) {
      final icon = isBusy
          ? busyIndicator
          : Icon(
              TablerIcons.circle_check_filled,
              size: AppTypography.iconSM,
              color: theme.colorScheme.primary,
            );
      return Tooltip(
        message: isBusy ? '正在移出...' : '移出 GStore',
        child: Semantics(
          button: true,
          enabled: !isBusy,
          child: OutlinedButton.icon(
            onPressed: isBusy ? null : onRemove,
            icon: icon,
            label: const Text('已加入'),
          ),
        ),
      );
    }
    return Tooltip(
      message: isBusy ? '正在加入...' : '加入 GStore',
      child: Semantics(
        button: true,
        enabled: !isBusy,
        child: FilledButton(
          onPressed: isBusy ? null : onAdd,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isBusy) ...[
                busyIndicator,
                const SizedBox(width: AppSpacing.xs),
              ],
              const Text('加入'),
            ],
          ),
        ),
      ),
    );
  }
}
