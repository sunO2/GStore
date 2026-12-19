import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/page/home/logic.dart';

class EmptyStateWidget extends ConsumerWidget {
  final VoidCallback onImportSample;

  const EmptyStateWidget({super.key, required this.onImportSample});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              TablerIcons.apps,
              size: AppTypography.iconXXXL,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '还没有添加任何应用',
              style: textTheme.titleMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '3种方式快速添加应用：',
              style: textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: AppTypography.weightMedium,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            _buildQuickAddOption(
              context,
              icon: TablerIcons.search,
              title: '快速搜索',
              description: '点击上方搜索栏直接搜索',
              onTap: () => _showQuickSearchGuide(context),
            ),
            const SizedBox(height: AppSpacing.sm),
            _buildQuickAddOption(
              context,
              icon: TablerIcons.compass_filled,
              title: '浏览发现页',
              description: '切换到"发现"标签浏览应用',
              onTap: () {
                ref.read(homeProvider.notifier).jumpToPage(1);
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            _buildQuickAddOption(
              context,
              icon: TablerIcons.category,
              title: '我的频道',
              description: '管理已添加的应用频道',
              onTap: () {
                ref.read(homeProvider.notifier).jumpToPage(2);
              },
            ),
            const SizedBox(height: AppSpacing.xl),
            FilledButton.icon(
              onPressed: onImportSample,
              icon: const Icon(TablerIcons.download, size: 18),
              label: const Text('导入示例应用'),
              style: FilledButton.styleFrom(
                padding: AppSpacing.horizontalXL_verticalMD,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickAddOption(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String description,
    required VoidCallback onTap,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      borderRadius: AppRadius.allMD,
      child: AppCard(
        padding: AppSpacing.horizontalLG_verticalMD,
        border: AppBorders.all(context, color: scheme.outlineVariant),
        borderRadius: AppRadius.allMD,
        onTap: onTap,
        child: Row(
          children: [
            Container(
              width: AppSpacing.xl + AppSpacing.xxl,
              height: AppSpacing.xl + AppSpacing.xxl,
              decoration: BoxDecoration(
                color: scheme.primaryContainer,
                borderRadius: AppRadius.allSM,
              ),
              child: Icon(
                icon,
                color: scheme.primary,
                size: AppTypography.iconLG,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: AppTypography.weightSemiBold,
                      color: scheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    description,
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            Icon(TablerIcons.chevron_right, color: scheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }

  void _showQuickSearchGuide(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    AppSheet.show<void>(
      context: context,
      title: '快速搜索应用',
      icon: const Icon(TablerIcons.search),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('点击上方的"快速搜索"按钮，然后：', style: textTheme.bodyMedium),
          const SizedBox(height: AppSpacing.md),
          _buildGuideStep(context, '1', '选择要搜索的渠道'),
          _buildGuideStep(context, '2', '输入应用名称关键词'),
          _buildGuideStep(context, '3', '点击添加按钮添加应用'),
          const SizedBox(height: AppSpacing.md),
          Text(
            '💡 提示：也可以切换到"发现"页面浏览更多应用',
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('知道了'),
        ),
      ],
    );
  }

  Widget _buildGuideStep(BuildContext context, String number, String text) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Padding(
      padding: AppSpacing.onlyVerticalSM,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: AppSpacing.lg + AppSpacing.sm,
            height: AppSpacing.lg + AppSpacing.sm,
            decoration: BoxDecoration(
              color: scheme.primary,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                number,
                style: textTheme.labelMedium?.copyWith(
                  color: scheme.onPrimary,
                  fontWeight: AppTypography.weightBold,
                ),
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(child: Text(text, style: textTheme.bodyMedium)),
        ],
      ),
    );
  }
}
