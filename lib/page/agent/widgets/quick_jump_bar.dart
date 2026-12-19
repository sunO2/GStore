// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/design/app_colors.dart';

/// 长会话轻量快捷定位条：目前提供「上一条提问」入口。
///
/// 仅作为列表上的悬浮轻量控件，不改变消息列表布局；位于列表右上角，
/// 与右下角「回到底部」按钮互不遮挡。全部颜色/文字使用主题令牌。
class QuickJumpBar extends StatelessWidget {
  /// 点击「上一条提问」时触发。
  final VoidCallback onJumpToPreviousQuestion;

  const QuickJumpBar({super.key, required this.onJumpToPreviousQuestion});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Tooltip(
      message: '上一条提问',
      child: Material(
        color: scheme.surfaceOverlay.withValues(alpha: 0.94),
        elevation: 1,
        shape: StadiumBorder(side: BorderSide(color: scheme.outlineVariant)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey('agent-quick-jump-prev-question'),
          onTap: onJumpToPreviousQuestion,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(TablerIcons.arrow_up, size: 14, color: scheme.primary),
                const SizedBox(width: 4),
                Text(
                  '上一条提问',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurface,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
