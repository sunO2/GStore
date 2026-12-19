import 'package:flutter/material.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';

class AppCardWidget extends StatelessWidget {
  final AggregatedAppInfo app;
  final VoidCallback onTap;

  /// 是否有更新（显示红点角标，数据来自 UpdateManager）
  final bool hasUpdate;

  const AppCardWidget({
    super.key,
    required this.app,
    required this.onTap,
    this.hasUpdate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final icon = app.appInfo.icon;
    final description = app.appInfo.des;

    // 按压反馈使用卡片专用的懒加载动画：未按压前不创建 AnimationController /
    // Ticker（首页同时可见/预取几十张卡片，旧 PressableScale 的 AnimatedScale
    // 会为每张卡片常驻控制器与多层 State）。视觉与 PressableScale 一致。
    // 另：首页卡片没有匹配的详情页 Hero tag，不再包 Hero 减少每项构建开销。
    return _CardPressScale(
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Padding(
            padding: AppSpacing.onlyBottomMD,
            child: _buildIconTile(context, scheme, icon),
          ),
          Text(
            app.appInfo.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelMedium?.copyWith(
              fontWeight: AppTypography.weightSemiBold,
              color: scheme.onSurface,
            ),
          ),
          // 一行描述（增强信息量）
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(
                top: 2,
                left: AppSpacing.sm,
                right: AppSpacing.sm,
              ),
              child: Text(
                description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildIconTile(BuildContext context, ColorScheme scheme, String icon) {
    final tile = SizedBox(
      width: 64,
      height: 64,
      child: ClipRRect(
        borderRadius: AppRadius.allLG,
        child: ColoredBox(
          color: scheme.primaryContainer,
          child: icon.isNotEmpty
              ? AppIcon(
                  url: icon,
                  width: 64,
                  height: 64,
                  fit: BoxFit.fill,
                  borderRadius: 0,
                )
              : null,
        ),
      ),
    );
    if (!hasUpdate) return tile;
    // 可更新红点（右上角，数据来自 UpdateManager）
    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        children: [
          Positioned.fill(child: tile),
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: scheme.error,
                shape: BoxShape.circle,
                border: AppBorders.all(context, color: scheme.surfaceCard),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 首页卡片专用按压缩放：首次按压才创建 AnimationController，未按压卡片
/// 零 Ticker / 零额外 State 重建；动画期间仅触发自身 setState。
class _CardPressScale extends StatefulWidget {
  const _CardPressScale({required this.child, required this.onTap});

  final Widget child;
  final VoidCallback onTap;

  @override
  State<_CardPressScale> createState() => _CardPressScaleState();
}

class _CardPressScaleState extends State<_CardPressScale>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  void _ensureController() {
    if (_controller != null) return;
    final controller = AnimationController(
      vsync: this,
      duration: AppMotion.fast,
    );
    controller.addListener(_onTick);
    _controller = controller;
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  void _press(bool pressed) {
    _ensureController();
    final controller = _controller!;
    if (pressed) {
      controller.forward();
    } else {
      controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = _controller == null
        ? 0.0
        : AppMotion.standard.transform(_controller!.value);
    final scale = 1.0 - 0.03 * t;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _press(true),
      onPointerUp: (_) => _press(false),
      onPointerCancel: (_) => _press(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: Transform.scale(scale: scale, child: widget.child),
      ),
    );
  }
}
