// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import '../logic.dart';

/// "回到底部"悬浮按钮：普通圆钮 + 挂起状态文案胶囊（严格使用主题令牌）。
///
/// - [status] 为 [AgentScrollStatus.generating] → 主题色圆点 + "AI 正在回复…"；
/// - [status] 为 [AgentScrollStatus.newContent] → 主题色圆点 + "有新内容"；
/// - [status] 为 [AgentScrollStatus.idle] → 仅箭头圆钮。
///
/// [visible] 控制平滑出现/消失（AnimatedOpacity + AnimatedScale），隐藏时忽略
/// 指针事件，显隐滞后阈值仍由页面滚动监听决定。
class ScrollToBottomButton extends StatelessWidget {
  final AgentScrollStatus status;
  final bool visible;
  final VoidCallback onTap;

  const ScrollToBottomButton({
    super.key,
    required this.status,
    required this.visible,
    required this.onTap,
  });

  static const Key buttonKey = Key('agent-scroll-to-bottom-button');
  static const Key labelKey = Key('agent-scroll-to-bottom-label');
  static const Key dotKey = Key('agent-scroll-to-bottom-dot');
  static const Key ignorePointerKey = Key(
    'agent-scroll-to-bottom-ignore-pointer',
  );

  static const Duration animationDuration = Duration(milliseconds: 180);
  static const Curve animationCurve = Curves.easeOutCubic;

  String? get _statusLabel => switch (status) {
    AgentScrollStatus.generating => 'AI 正在回复…',
    AgentScrollStatus.newContent => '有新内容',
    AgentScrollStatus.idle => null,
  };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final label = _statusLabel;
    final hasStatus = label != null;
    final dotColor = switch (status) {
      AgentScrollStatus.generating => scheme.primary,
      AgentScrollStatus.newContent => scheme.tertiary,
      AgentScrollStatus.idle => scheme.primary,
    };

    return IgnorePointer(
      key: ignorePointerKey,
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: animationDuration,
        curve: animationCurve,
        child: AnimatedScale(
          scale: visible ? 1 : 0.86,
          duration: animationDuration,
          curve: animationCurve,
          alignment: Alignment.bottomRight,
          child: Material(
            key: buttonKey,
            color: scheme.surfaceContainerHighest,
            elevation: 3,
            clipBehavior: Clip.antiAlias,
            shape: StadiumBorder(
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: InkWell(
              customBorder: const StadiumBorder(),
              onTap: onTap,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: hasStatus ? AppSpacing.md : 10,
                  vertical: 10,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasStatus) ...[
                      Container(
                        key: dotKey,
                        width: AppSpacing.sm,
                        height: AppSpacing.sm,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: dotColor,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Text(
                        label,
                        key: labelKey,
                        style: textTheme.labelMedium?.copyWith(
                          color: scheme.onSurface,
                          fontWeight: AppTypography.weightMedium,
                        ),
                      ),
                      const SizedBox(width: AppSpacing.xs),
                    ],
                    Icon(
                      TablerIcons.arrow_down,
                      size: AppTypography.iconMD,
                      color: scheme.primary,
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
