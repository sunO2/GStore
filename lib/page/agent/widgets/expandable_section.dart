/// 通用折叠 / 展开动画组件（Agent 时间轴卡片复用）。
///
/// 使用 [AnimatedSize] + [ClipRect] 平滑过渡高度，避免思考块、子任务列表等
/// 瞬时展开/收起时撑高列表造成视觉跳变。可选 [ExpandableChevron] 提供
/// [AnimatedRotation] 箭头旋转。全部颜色/字号使用主题令牌或项目尺寸常量。
library;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/design/app_typography.dart';

/// 高度平滑展开 / 收起的区域。
///
/// - [expanded] 为 `false` 时默认不构建 [child]（减少折叠态渲染开销）；
/// - 若需要保留子组件状态（例如输入框、滚动位置），可设 [maintainState] 为
///   `true`，此时折叠态仍保留 State 但尺寸为 0；
/// - 动画方向固定从上往下展开（[Alignment.topCenter]），并通过 [ClipRect]
///   与内部裁剪避免动画期间内容溢出。
class ExpandableSection extends StatelessWidget {
  const ExpandableSection({
    super.key,
    required this.expanded,
    required this.child,
    this.duration = defaultDuration,
    this.curve = defaultCurve,
    this.alignment = Alignment.topCenter,
    this.maintainState = false,
  });

  /// 默认动画时长。
  static const Duration defaultDuration = Duration(milliseconds: 180);

  /// 默认动画曲线。
  static const Curve defaultCurve = Curves.easeOutCubic;

  /// 是否展开。
  final bool expanded;

  /// 展开时显示的内容。
  final Widget child;

  /// 高度过渡动画时长。
  final Duration duration;

  /// 高度过渡动画曲线。
  final Curve curve;

  /// 动画对齐方式，默认从顶部对齐向下展开。
  final AlignmentGeometry alignment;

  /// 折叠时是否保留子树状态（默认不构建子树）。
  final bool maintainState;

  @override
  Widget build(BuildContext context) {
    final Widget content;
    if (expanded) {
      content = child;
    } else if (maintainState) {
      content = Visibility(visible: false, maintainState: true, child: child);
    } else {
      content = const SizedBox.shrink();
    }

    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: curve,
        alignment: alignment,
        clipBehavior: Clip.hardEdge,
        child: content,
      ),
    );
  }
}

/// 可随展开态旋转的折叠箭头。
///
/// 默认使用 [TablerIcons.chevron_down]：折叠 0°，展开旋转 180°。
class ExpandableChevron extends StatelessWidget {
  const ExpandableChevron({
    super.key,
    required this.expanded,
    this.icon = TablerIcons.chevron_down,
    this.size,
    this.color,
    this.duration = ExpandableSection.defaultDuration,
    this.curve = ExpandableSection.defaultCurve,
    this.turns = 0.5,
  });

  /// 是否处于展开态。
  final bool expanded;

  /// 箭头图标，默认向下 chevron。
  final IconData icon;

  /// 图标尺寸，默认 [AppTypography.iconSM]。
  final double? size;

  /// 图标颜色，默认 `colorScheme.onSurfaceVariant`。
  final Color? color;

  /// 旋转动画时长。
  final Duration duration;

  /// 旋转动画曲线。
  final Curve curve;

  /// 展开时旋转圈数（0.5 = 180°）。
  final double turns;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return AnimatedRotation(
      turns: expanded ? turns : 0,
      duration: duration,
      curve: curve,
      child: Icon(
        icon,
        size: size ?? AppTypography.iconSM,
        color: color ?? scheme.onSurfaceVariant,
      ),
    );
  }
}
