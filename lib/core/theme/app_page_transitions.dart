import 'package:flutter/material.dart';

import 'package:gstore/core/design/paper_background.dart';

/// 仅平移的页面转场（无缩放、无透明度渐变）。
///
/// 为什么不用默认的 Zoom：整页缩放会让新页文字在每一帧以不同字号重新光栅化，
/// 并反复重建字形图集；淡入淡出又需要整页离屏图层，单帧出现 10ms+ 的
/// `BlitPassGLES`。两者叠加在 90Hz 设备上表现为 push/pop 前 150ms 的 4–6 帧
/// 掉帧（实测与页面内容无关，空页面也一样）。
///
/// 这里只做水平平移：新页从右侧滑入、旧页保持不动。全程 scale = 1、
/// 无 Opacity 层，因此字形图集只构建一次、没有全屏离屏拷贝；
/// 曲线与时长沿用 Material 的 300ms `easeOutCubic` 手感。
class SlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const SlidePageTransitionsBuilder({this.duration});

  /// 覆盖默认转场时长；为空时使用路由自身的 `transitionDuration`（Material 300ms）。
  final Duration? duration;

  @override
  Duration get transitionDuration => duration ?? super.transitionDuration;

  @override
  Widget buildTransitions<T>(
    PageRoute<T>? route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    // paperTexture=canvas 时根层把 Scaffold/AppBar 主题置为透明以透出纸纹；
    // 路由转场期间新页必须自带不透明纸面（纸基色 + 颗粒），否则会透出旧页面。
    // overlay/off 模式下 Scaffold 本身不透明，不需要额外包装。
    final isTransparentCanvas =
        Theme.of(context).scaffoldBackgroundColor == Colors.transparent;
    return _PaperAwareSlideTransition(
      animation: animation,
      position: Tween<Offset>(
        begin: const Offset(1, 0),
        end: Offset.zero,
      ).animate(curved),
      isTransparentCanvas: isTransparentCanvas,
      child: child,
    );
  }
}

/// 仅平移动画包装：路由转场期间为新页提供不透明纸面，转场完成后交给根层
/// [PaperBackdrop]，避免常态页面长期叠加第二层全屏纸纹（滚动掉帧来源之一）。
///
/// 监听 animation 的 status 而非每帧 value：SlideTransition 自己逐帧驱动位置，
/// 这里只在「进行中 ↔ completed」切换时重建一次纸面显隐。
class _PaperAwareSlideTransition extends StatefulWidget {
  const _PaperAwareSlideTransition({
    required this.animation,
    required this.position,
    required this.isTransparentCanvas,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<Offset> position;
  final bool isTransparentCanvas;
  final Widget child;

  @override
  State<_PaperAwareSlideTransition> createState() =>
      _PaperAwareSlideTransitionState();
}

class _PaperAwareSlideTransitionState
    extends State<_PaperAwareSlideTransition> {
  @override
  void initState() {
    super.initState();
    widget.animation.addStatusListener(_onStatusChanged);
  }

  @override
  void didUpdateWidget(covariant _PaperAwareSlideTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.animation != widget.animation) {
      oldWidget.animation.removeStatusListener(_onStatusChanged);
      widget.animation.addStatusListener(_onStatusChanged);
    }
  }

  @override
  void dispose() {
    widget.animation.removeStatusListener(_onStatusChanged);
    super.dispose();
  }

  void _onStatusChanged(AnimationStatus _) {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final showSurface =
        widget.isTransparentCanvas &&
        widget.animation.status != AnimationStatus.completed;
    return SlideTransition(
      position: widget.position,
      child: widget.isTransparentCanvas
          ? PaperPageSurface(
              showBackground: showSurface,
              child: widget.child,
            )
          : widget.child,
    );
  }
}
