import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_borders.dart';
import 'app_colors.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

/// ============================================================================
/// GStore 统一底部弹层骨架（BottomSheet）
/// ============================================================================
///
/// 这是全应用**唯一**的弹层骨架。所有「确认框 / 提示框 / 选择器 / 表单」都必须
/// 通过本骨架（或 [AppDialogs] 里的语义化封装）呈现，**禁止**再直接使用
/// `showDialog` + `AlertDialog`，也不要手写 `showModalBottomSheet`。
///
/// ## 为什么统一用 BottomSheet（而不是 AlertDialog）
/// - 单手可达：操作按钮固定在屏幕底部拇指区，符合移动端交互习惯；
/// - 风格统一：圆角、拖拽条、标题、按钮全部取自设计令牌（app_radius /
///   app_spacing / app_typography），随主题（浅色/深色/边框风格）自动切换；
/// - 内容自适应：内容过长时自动「限高 + 内部滚动」，不会顶出屏幕、不会溢出。
///
/// ## 布局结构
/// ```
/// ┌────────────────────────────────┐
/// │              ▁▁▁▁               │  ← 拖拽指示条（showHandle）
/// │  [icon]  标题                   │  ← 标题区（固定，不随内容滚动）
/// │         副标题                  │
/// │ ────────────────────────────── │
/// │  内容区（超出限高时内部滚动）   │  ← Flexible + SingleChildScrollView
/// │                                │
/// │ ────────────────────────────── │
/// │                  [取消] [确认]  │  ← 操作区（固定，不随内容滚动）
/// └────────────────────────────────┘
/// ```
///
/// ## 接入方式（推荐从 [AppDialogs] 的语义化方法入手）
/// ```dart
/// // 1) 确认/危险操作框
/// final ok = await AppDialogs.showConfirmSheet(
///   title: '清空日志',
///   message: '确定要清空所有日志吗？',
///   confirmText: '清空',
///   isDangerous: true,
/// );
///
/// // 2) 单按钮提示框
/// await AppDialogs.showAlertSheet(
///   title: '提示',
///   message: '当前没有可用的搜索渠道',
/// );
///
/// // 3) 自定义内容（内容过长会自动内部滚动）
/// await AppDialogs.showContentSheet(
///   title: '配置镜像',
///   content: Column(children: [ ... ]),
///   actions: [ TextButton(onPressed: ..., child: const Text('取消')) ],
/// );
/// ```
///
/// ## 直接使用（需要自定义更多呈现参数时）
/// ```dart
/// final result = await AppSheet.show<String>(
///   context: context,
///   title: '更多',
///   content: Column(children: [ ... ]),
/// );
/// ```
///
/// 只要调用方遵守「标题用 [AppSheetScaffold.title]、操作按钮用
/// [AppSheetScaffold.actions]」，长内容无需任何额外处理即可获得内部滚动。
class AppSheet {
  AppSheet._();

  /// 弹出统一风格的底部弹层，返回关闭时的结果（点击遮罩/下拉关闭返回 null）。
  ///
  /// - [content]：内容区；内容超出 [maxHeightFactor] 限高时自动内部滚动。
  /// - [actions]：底部操作按钮（固定在底部，不随内容滚动）；不传则不显示操作区。
  /// - [scrollable]：内容区是否包裹滚动视图（默认 true）。若内容自带固定高度
  ///   滚动区（如 ListView），可传 false 避免嵌套滚动。
  /// - [maxHeightFactor]：弹层最大高度占屏幕高度比例（默认 0.8）。
  /// - [isDismissible] / [enableDrag]：点击遮罩 / 下拉是否可关闭（默认均可）。
  static Future<T?> show<T>({
    required BuildContext context,
    String? title,
    String? subtitle,
    Widget? icon,
    Color? iconColor,
    Widget? header,
    EdgeInsetsGeometry? headerPadding,
    Widget? content,
    List<Widget> actions = const <Widget>[],
    Widget? footer,
    EdgeInsetsGeometry? actionsPadding,
    bool scrollable = true,
    bool showHandle = true,
    double maxHeightFactor = 0.8,
    bool isDismissible = true,
    bool enableDrag = true,
    bool useRootNavigator = false,
    EdgeInsetsGeometry? contentMargin,
    EdgeInsetsGeometry? contentPadding,
    Color? contentBackgroundColor,
    BorderRadiusGeometry? contentBorderRadius,
    bool contentCard = true,
  }) {
    return showCustom<T>(
      context: context,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      useRootNavigator: useRootNavigator,
      builder: (sheetContext) => AppSheetScaffold(
        title: title,
        subtitle: subtitle,
        icon: icon,
        iconColor: iconColor,
        header: header,
        headerPadding: headerPadding,
        content: content,
        actions: actions,
        footer: footer,
        actionsPadding: actionsPadding,
        scrollable: scrollable,
        showHandle: showHandle,
        maxHeightFactor: maxHeightFactor,
        contentMargin: contentMargin,
        contentPadding: contentPadding,
        contentBackgroundColor: contentBackgroundColor,
        contentBorderRadius: contentBorderRadius,
        contentCard: contentCard,
      ),
    );
  }

  /// 自定义弹层：由调用方自行返回弹层主体（通常是 [AppSheetScaffold]）。
  ///
  /// 用于「弹层内容需要访问自身 context 才能关闭 / 返回结果」的有状态表单，
  /// 调用方在 [builder] 返回的组件里用 `Navigator.of(context).pop(result)` 关闭。
  ///
  /// 注意：仍走统一的透明背景 + 键盘上推处理，风格与 [show] 一致。
  static Future<T?> showCustom<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    bool isDismissible = true,
    bool enableDrag = true,
    bool useRootNavigator = false,
    Color? barrierColor,
  }) {
    return showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: barrierColor,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      useRootNavigator: useRootNavigator,
      // 默认 250ms 在含 platform view（浏览器 WebView）的页面上，每多动画
      // 一帧就多一次 overlay 合成，掉帧更明显；缩到 160ms 既保持有动画，
      // 又把「可能掉帧的窗口」压掉近一半。
      sheetAnimationStyle: const AnimationStyle(
        duration: Duration(milliseconds: 160),
        reverseDuration: Duration(milliseconds: 140),
      ),
      // 键盘弹出时整体上推，输入框不会被遮挡
      // 弹层内容大多是静态的：用 RepaintBoundary 单独成层，
      // platform view（浏览器 WebView）每帧失效时就不用重画整个弹层。
      builder: (sheetContext) => RepaintBoundary(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(sheetContext).viewInsets.bottom,
          ),
          child: builder(sheetContext),
        ),
      ),
    );
  }
}

/// 统一弹层骨架（真正的三段式脚手架）：
///
/// ┌──────────────────────────────────────────────┐
/// │              ▁▁▁▁ 拖拽条（showHandle）         │
/// │  [icon] 标题 / 副标题            [headerTrailing] │ ← Header 固定区
/// │ ┌──────────────────────────────────────────┐ │
/// │ │ 内容卡片（默认圆角 + 浅主题色背景 + 裁切）  │ │ ← Content 区域
/// │ │  · contentMargin：卡片外边距（露出圆角）   │ │
/// │ │  · contentPadding：卡片内部默认内边距      │ │
/// │ │  · scrollable：内部滚动                    │ │
/// │ └──────────────────────────────────────────┘ │
/// │                         [取消] [确认]         │ ← Footer Actions 固定区
/// └──────────────────────────────────────────────┘
///
/// 默认行为：
/// - 外层弹层统一顶部圆角、外层底色（[ColorSchemeExtensions.sheetSurface]）；
/// - Header / Footer 在外层底色上，不进入内容卡片；
/// - 内容区默认包一层圆角卡片（[ColorSchemeExtensions.sheetContentSurface]），
///   独立裁切内容，避免 ListView/图片/自带背景内容遮挡圆角；
/// - 内容卡片默认左右 margin 8 + 内部 padding 12，使内容距弹层左缘保持
///   20px（与标题区 XL 对齐）；
/// - 全宽/自带背景的特殊弹层可传 `contentCard: false`（透传内容，不套卡片），
///   或分别覆盖 `contentMargin` / `contentPadding` / `contentBackgroundColor` /
///   `contentBorderRadius`。
class AppSheetScaffold extends StatelessWidget {
  const AppSheetScaffold({
    super.key,
    this.title,
    this.subtitle,
    this.icon,
    this.iconColor,
    this.header,
    this.headerPadding,
    this.headerTrailing,
    this.content,
    this.actions = const <Widget>[],
    this.footer,
    this.actionsPadding,
    this.scrollable = true,
    this.showHandle = true,
    this.maxHeightFactor = 0.8,
    this.contentMargin,
    this.contentPadding,
    this.contentBackgroundColor,
    this.contentBorderRadius,
    this.contentCard = true,
  });

  /// 标题（固定区，不随内容滚动）
  final String? title;

  /// 副标题（可选，位于标题下方）
  final String? subtitle;

  /// 标题左侧图标（可选）
  final Widget? icon;

  /// 图标颜色（默认主题 primary）
  final Color? iconColor;

  /// 自定义整个 Header 区域（优先级高于 title/subtitle/icon/headerTrailing）。
  ///
  /// 适合标题栏需要自定义 tabs / 搜索框 / 分段控件等场景；
  /// 默认仍包一层 [headerPadding]（传 EdgeInsets.zero 可自行控制）。
  final Widget? header;

  /// Header 区域外层 padding；为 null 时使用默认标题区 padding。
  final EdgeInsetsGeometry? headerPadding;

  /// 标题行尾部槽位（固定区，不随内容滚动）。
  ///
  /// 与标题/副标题同排、右对齐，并相对整个标题块垂直居中，
  /// 适合放置「测速」等固定在头部的行内动作按钮。
  final Widget? headerTrailing;

  /// 内容区；超限时内部滚动
  final Widget? content;

  /// 底部操作按钮区（固定，不随内容滚动）
  final List<Widget> actions;

  /// 自定义 Footer 区域（优先级高于 [actions]）。
  ///
  /// 默认仍包一层 [actionsPadding] + SafeArea(top: false)。
  final Widget? footer;

  /// Footer / actions 区域 padding；为 null 时使用默认按钮区 padding。
  final EdgeInsetsGeometry? actionsPadding;

  /// 内容区是否包裹滚动视图（内容自带滚动区时传 false）
  final bool scrollable;

  /// 是否显示顶部拖拽指示条
  final bool showHandle;

  /// 弹层最大高度占屏幕高度比例
  final double maxHeightFactor;

  /// 统一内容卡片默认外边距（左右留出 8px，露出卡片圆角）。
  static const EdgeInsets defaultContentMargin = EdgeInsets.symmetric(
    horizontal: AppSpacing.sm,
  );

  /// 统一内容卡片默认内部 padding（左右 12px + 上下 12px）。
  ///
  /// 默认外边距 8 + 内部 padding 12 = 距弹层左右边缘 20px，与标题区、
  /// Footer 的左右 XL（20px）对齐。
  static const EdgeInsets defaultContentPadding = AppSpacing.allMD;

  /// 统一内容卡片默认圆角（外层 24 - 外边距 8 = 内层 16 同心圆角）。
  static const BorderRadius defaultContentBorderRadius = BorderRadius.all(
    Radius.circular(AppRadius.lg),
  );

  /// 统一 Header 默认 padding。
  static const EdgeInsets defaultHeaderPadding = EdgeInsets.fromLTRB(
    AppSpacing.xl,
    AppSpacing.lg,
    AppSpacing.xl,
    AppSpacing.md,
  );

  /// 统一 Footer / actions 默认 padding。
  static const EdgeInsets defaultActionsPadding = EdgeInsets.fromLTRB(
    AppSpacing.xl,
    AppSpacing.md,
    AppSpacing.xl,
    AppSpacing.lg,
  );

  /// 内容卡片外边距；为 null 时使用 [defaultContentMargin]。
  /// 传 `EdgeInsets.zero` 可让卡片铺满弹层宽度（或配合 contentCard:false 全宽）。
  final EdgeInsetsGeometry? contentMargin;

  /// 内容卡片内部 padding；为 null 时使用 [defaultContentPadding]。
  ///
  /// 传 `EdgeInsets.zero` 表示内容自行管理边距（卡片仍负责圆角裁切与背景）。
  final EdgeInsetsGeometry? contentPadding;

  /// 内容卡片背景色；为 null 时使用 `scheme.sheetContentSurface`。
  /// 传入 `Colors.transparent` 可保留圆角裁切/外边距但取消卡片底色。
  final Color? contentBackgroundColor;

  /// 内容卡片圆角；为 null 时使用 [defaultContentBorderRadius]。
  final BorderRadiusGeometry? contentBorderRadius;

  /// 是否启用内容卡片（默认 true）。
  ///
  /// false 时内容直接放在外层弹层内：不套内容卡片外边距/背景/圆角，
  /// 用于全宽聊天面板、自带背景与圆角遮罩的复杂面板等特殊弹层。
  final bool contentCard;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final media = MediaQuery.of(context);
    // 限高：内容再长也不顶出屏幕，超出部分由内容区内部滚动消化。
    final preferredHeight = media.size.height * maxHeightFactor;
    // 键盘弹出 / 顶部安全区会压缩实际可用高度：限高不能超过
    // height - viewInsets.bottom - padding.top，否则弹层被顶出屏幕、
    // 底部操作区（SafeArea）被裁剪。viewInsets.bottom == 0（无键盘）时
    // 可用高度通常大于比例限高，保持原有 maxHeightFactor 行为不变。
    final availableHeight =
        media.size.height - media.viewInsets.bottom - media.padding.top;
    final maxHeight = math.max(
      0.0,
      availableHeight < preferredHeight ? availableHeight : preferredHeight,
    );

    final hasDefaultHeader =
        title != null ||
        subtitle != null ||
        icon != null ||
        headerTrailing != null;

    Widget? contentWidget;
    if (content != null) {
      final effectivePadding = contentPadding ?? defaultContentPadding;
      Widget contentBody = Padding(padding: effectivePadding, child: content);
      if (scrollable) {
        contentBody = SingleChildScrollView(child: contentBody);
      }
      if (contentCard) {
        // 默认内容卡片：独立圆角 + 裁切 + 浅主题色背景。
        // 内容写在卡片内部（含 contentPadding），卡片与标题/操作区分离。
        contentWidget = Padding(
          padding: contentMargin ?? defaultContentMargin,
          child: ClipRRect(
            borderRadius: contentBorderRadius ?? defaultContentBorderRadius,
            clipBehavior: Clip.antiAlias,
            child: Material(
              color: contentBackgroundColor ?? scheme.sheetContentSurface,
              surfaceTintColor: Colors.transparent,
              elevation: 0,
              child: contentBody,
            ),
          ),
        );
      } else {
        contentWidget = contentBody;
      }
    }

    const sheetRadius = BorderRadius.vertical(
      top: Radius.circular(AppRadius.xxl),
    );
    final Widget? headerWidget =
        header ??
        (hasDefaultHeader
            ? Row(
                // 有尾部动作（如「测速」）时与标题块垂直居中，否则维持标题顶对齐。
                crossAxisAlignment: headerTrailing != null
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  if (icon != null) ...[
                    IconTheme(
                      data: IconThemeData(
                        color: iconColor ?? scheme.primary,
                        size: AppTypography.iconXL,
                      ),
                      child: icon!,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  if (title != null || subtitle != null)
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (title != null)
                            Text(
                              title!,
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: AppTypography.weightSemiBold,
                              ),
                            ),
                          if (subtitle != null)
                            Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.xs,
                              ),
                              child: Text(
                                subtitle!,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  if (headerTrailing != null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    headerTrailing!,
                  ],
                ],
              )
            : null);

    final EdgeInsetsGeometry effectiveActionsPadding =
        actionsPadding ?? defaultActionsPadding;
    Widget? footerWidget;
    if (footer != null) {
      footerWidget = SafeArea(
        top: false,
        child: Padding(padding: effectiveActionsPadding, child: footer),
      );
    } else if (actions.isNotEmpty) {
      footerWidget = SafeArea(
        top: false,
        child: Padding(
          padding: effectiveActionsPadding,
          // Wrap instead of Row so three or more actions never overflow
          // on narrow devices (they wrap to a second row instead).
          child: Wrap(
            alignment: WrapAlignment.end,
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: actions,
          ),
        ),
      );
    }

    // 外层弹层：统一顶部圆角 + 外层背景；显式 ClipRRect 确保即使宿主不是
    // 标准 modal route / 主题 shape 变化，整张弹层仍严格保持圆角轮廓。
    return ClipRRect(
      borderRadius: sheetRadius,
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: scheme.sheetSurface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        child: Container(
          decoration: BoxDecoration(
            border: Border(
              top: AppBorders.sideOf(context, color: scheme.borderLight),
            ),
          ),
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 顶部拖拽指示条（视觉提示可下拉关闭）
              if (showHandle)
                Center(
                  child: Container(
                    margin: AppSpacing.onlyVerticalMD,
                    width: 32,
                    height: 4,
                    decoration: BoxDecoration(
                      color: scheme.outlineVariant,
                      borderRadius: AppRadius.allXS,
                    ),
                  ),
                ),

              // Header 区域（固定，不进入内容卡片）
              if (headerWidget != null)
                Padding(
                  padding: headerPadding ?? defaultHeaderPadding,
                  child: headerWidget,
                ),

              // 内容区域（默认独立圆角卡片；超出限高由内部滚动消化）
              if (contentWidget != null) Flexible(child: contentWidget),

              // Footer / Actions 区域（固定，不进入内容卡片）
              if (footerWidget != null)
                footerWidget
              else
                SizedBox(height: AppSpacing.lg + media.padding.bottom),
            ],
          ),
        ),
      ),
    );
  }
}
