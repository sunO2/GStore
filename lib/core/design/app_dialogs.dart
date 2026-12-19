import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter/material.dart' as m show showDialog;

import 'package:gstore/core/navigation/nav_key.dart';

import 'app_colors.dart';
import 'app_borders.dart';
import 'app_motion.dart';
import 'app_spacing.dart';
import 'app_radius.dart';
import 'app_typography.dart';
import 'app_components.dart';
import 'app_sheet.dart';

/// 统一弹层组件（GStore 设计规范）
///
/// 提供符合 GStore 设计规范的 Snackbar、BottomSheet、确认/提示框与 Loading。
///
/// ## 统一约定（新代码务必遵守）
/// - **确认框 / 提示框 / 选择器 / 表单**：一律走底部弹层（BottomSheet）——
///   即本类的 [showConfirmSheet] / [showAlertSheet] / [showContentSheet] /
///   [showBottomSheet]，其底层统一使用 [AppSheetScaffold]（见 app_sheet.dart）。
///   **禁止**再直接使用 `showDialog` + `AlertDialog` 手写弹框。
/// - **仅 Loading 遮罩**保留居中 Dialog（[showLoading]），因为它不是交互框。
/// - 提示类消息（成功/失败/警告）用 [showSuccess] / [showError] 等 Snackbar。
///
/// 兼容说明：[showDialog] 保留了旧签名（返回 bool?、支持 onConfirm/onCancel），
/// 但呈现方式已改为统一底部弹层，因此既有调用点会自动获得统一风格，无需改动。
/// 新代码建议直接用语义化方法 [showConfirmSheet] / [showAlertSheet]。
///
/// 呈现通道：生产（MaterialApp.router）与测试宿主（MaterialApp +
/// appNavigatorKey / scaffoldMessengerKey）均经全局 key 呈现。
class AppDialogs {
  AppDialogs._();

  /// Snackbar 显示通道：挂载到 MaterialApp.router（main.dart）。
  static final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
      GlobalKey();

  // ========== 上下文与主题获取 ==========

  /// 全局 Navigator context（MaterialApp.router 挂载后可用；测试环境为 null）。
  static BuildContext? get _navContext => appNavigatorKey.currentContext;

  /// 解析调用上下文：优先显式传入的 [context]，否则回退全局 key。
  ///
  /// 无可用上下文时不再完全静默：通过 debugPrint 记录被丢弃的调用，
  /// 便于排查全局 key 未挂载导致的提示/弹层缺失（不抛异常以保持兼容）。
  static BuildContext? _resolveContext(BuildContext? context, String caller) {
    if (context != null) {
      if (context.mounted) return context;
      debugPrint('[AppDialogs] $caller: 传入的 BuildContext 已卸载，忽略本次调用');
      return null;
    }
    final ctx = _navContext;
    if (ctx == null) {
      debugPrint(
        '[AppDialogs] $caller: 导航上下文未挂载'
        '（appNavigatorKey.currentContext == null），忽略本次调用',
      );
    }
    return ctx;
  }

  /// 解析 Navigator：优先显式 context，否则回退全局 navigator key。
  static NavigatorState? _resolveNavigator(
    BuildContext? context,
    String caller,
  ) {
    if (context != null) {
      if (!context.mounted) {
        debugPrint('[AppDialogs] $caller: 传入的 BuildContext 已卸载，忽略本次调用');
        return null;
      }
      final navigator = Navigator.maybeOf(context);
      if (navigator != null) return navigator;
    }
    final navigator = appNavigatorKey.currentState;
    if (navigator == null) {
      debugPrint(
        '[AppDialogs] $caller: Navigator 未挂载'
        '（appNavigatorKey.currentState == null），忽略本次调用',
      );
    }
    return navigator;
  }

  static ThemeData get _theme {
    final ctx = _navContext;
    if (ctx != null) return Theme.of(ctx);
    return ThemeData.light();
  }

  /// 优先使用显式传入的上下文主题，否则回退全局导航上下文主题。
  static ThemeData _resolveTheme(BuildContext? context) {
    if (context != null && context.mounted) return Theme.of(context);
    return _theme;
  }

  // ========== 确认 / 提示框（统一底部弹层）==========

  /// 显示确认弹层（危险/普通操作的通用入口）。
  ///
  /// [title] 标题
  /// [message] 文本内容（与 [content] 二选一）
  /// [content] 自定义内容 Widget（内容过长会自动内部滚动）
  /// [confirmText] 确认按钮文字，默认"确定"；传 null 时不显示确认按钮
  /// [cancelText] 取消按钮文字，默认"取消"；传 null 时不显示取消按钮
  /// [onConfirm] / [onCancel] 对应按钮的回调
  /// [isDangerous] 危险操作（确认按钮红色）
  ///
  /// 返回：确认 true / 取消或遮罩关闭 false|null。
  static Future<bool?> showConfirmSheet({
    required String title,
    String? message,
    Widget? content,
    String? confirmText = '确定',
    String? cancelText = '取消',
    VoidCallback? onConfirm,
    VoidCallback? onCancel,
    bool isDangerous = false,
    Widget? icon,
    Color? iconColor,
    BuildContext? context,
  }) {
    return showDialog(
      title: title,
      content: content ?? (message ?? ''),
      confirmText: confirmText,
      cancelText: cancelText,
      onConfirm: onConfirm,
      onCancel: onCancel,
      isDangerous: isDangerous,
      icon: icon,
      iconColor: iconColor,
      context: context,
    );
  }

  /// 显示单按钮提示弹层（纯告知，无取消）。
  static Future<void> showAlertSheet({
    required String title,
    String? message,
    Widget? content,
    String confirmText = '知道了',
    Widget? icon,
    Color? iconColor,
    BuildContext? context,
  }) async {
    await showDialog(
      title: title,
      content: content ?? (message ?? ''),
      confirmText: confirmText,
      cancelText: null,
      icon: icon,
      iconColor: iconColor,
      context: context,
    );
  }

  /// 显示自定义内容弹层（表单 / 详情 / 列表等）。
  ///
  /// [content] 内容区，超出限高时自动内部滚动；
  /// [actions] 底部固定操作按钮；[scrollable] 内容自带滚动区时传 false。
  /// [context] 显式上下文（新代码建议传入；不传回退全局 appNavigatorKey）。
  static Future<T?> showContentSheet<T>({
    String? title,
    String? subtitle,
    Widget? icon,
    Color? iconColor,
    required Widget content,
    List<Widget> actions = const <Widget>[],
    bool scrollable = true,
    double maxHeightFactor = 0.8,
    BuildContext? context,
  }) {
    final ctx = _resolveContext(context, 'showContentSheet');
    if (ctx == null) return Future<T?>.value(null);
    return AppSheet.show<T>(
      context: ctx,
      title: title,
      subtitle: subtitle,
      icon: icon,
      iconColor: iconColor,
      content: content,
      actions: actions,
      scrollable: scrollable,
      maxHeightFactor: maxHeightFactor,
    );
  }

  /// 显示标准弹层（旧 API，保留签名以兼容既有调用点）。
  ///
  /// 呈现方式已统一为底部弹层（BottomSheet）。新代码建议使用
  /// [showConfirmSheet] / [showAlertSheet] / [showContentSheet]。
  static Future<bool?> showDialog({
    String? title,
    dynamic content,
    String? confirmText = '确定',
    String? cancelText,
    VoidCallback? onConfirm,
    VoidCallback? onCancel,
    bool isDangerous = false,
    Widget? icon,
    Color? iconColor,
    BuildContext? context,
  }) {
    final ctx = _resolveContext(context, 'showDialog');
    if (ctx == null) {
      return Future.value(null);
    }
    final theme = Theme.of(ctx);
    return AppSheet.showCustom<bool>(
      context: ctx,
      builder: (sheetContext) => AppSheetScaffold(
        title: title,
        icon: icon,
        iconColor: iconColor,
        content: _buildContent(content, theme.textTheme),
        actions: [
          if (cancelText != null)
            TextButton(
              onPressed: () {
                Navigator.of(sheetContext).pop(false);
                onCancel?.call();
              },
              child: Text(cancelText),
            ),
          if (confirmText != null)
            FilledButton(
              style: isDangerous
                  ? FilledButton.styleFrom(
                      backgroundColor: theme.colorScheme.error,
                    )
                  : null,
              onPressed: () {
                Navigator.of(sheetContext).pop(true);
                onConfirm?.call();
              },
              child: Text(confirmText),
            ),
        ],
      ),
    );
  }

  /// 内容标准化：Widget 原样使用，其余转文本。
  static Widget _buildContent(dynamic content, TextTheme textTheme) {
    if (content is Widget) return content;
    return Text(content.toString(), style: textTheme.bodyMedium);
  }

  // ========== Snackbar ==========

  /// 显示成功提示
  static void showSuccess(
    String message, {
    String? title,
    Duration duration = AppMotion.snackBar,
    String? actionLabel,
    VoidCallback? onAction,
    BuildContext? context,
  }) {
    _showSnackbar(
      title: title ?? '成功',
      message: message,
      type: _SnackbarType.success,
      duration: duration,
      actionLabel: actionLabel,
      onAction: onAction,
      context: context,
    );
  }

  /// 显示错误提示
  static void showError(
    String message, {
    String? title,
    Duration duration = AppMotion.snackBar,
    BuildContext? context,
  }) {
    _showSnackbar(
      title: title ?? '错误',
      message: message,
      type: _SnackbarType.error,
      duration: duration,
      context: context,
    );
  }

  /// 显示警告提示
  static void showWarning(
    String message, {
    String? title,
    Duration duration = AppMotion.snackBar,
    BuildContext? context,
  }) {
    _showSnackbar(
      title: title ?? '警告',
      message: message,
      type: _SnackbarType.warning,
      duration: duration,
      context: context,
    );
  }

  /// 显示信息提示
  static void showInfo(
    String message, {
    String? title,
    Duration duration = AppMotion.snackBar,
    BuildContext? context,
  }) {
    _showSnackbar(
      title: title ?? '提示',
      message: message,
      type: _SnackbarType.info,
      duration: duration,
      context: context,
    );
  }

  /// 显示普通提示
  static void showSnackbar(
    String message, {
    String? title,
    Duration duration = AppMotion.snackBar,
    BuildContext? context,
  }) {
    _showSnackbar(
      title: title,
      message: message,
      type: _SnackbarType.normal,
      duration: duration,
      context: context,
    );
  }

  /// Snackbar 类型
  static void _showSnackbar({
    required String? title,
    required String message,
    required _SnackbarType type,
    required Duration duration,
    String? actionLabel,
    VoidCallback? onAction,
    BuildContext? context,
  }) {
    // 解析呈现通道与主题：显式 context 优先，否则使用全局 ScaffoldMessengerKey。
    final explicitContext = context;
    final ThemeData theme;
    if (explicitContext != null) {
      if (!explicitContext.mounted) {
        debugPrint('[AppDialogs] _showSnackbar: 传入的 BuildContext 已卸载，忽略本次调用');
        return;
      }
      theme = Theme.of(explicitContext);
    } else {
      theme = _theme;
    }
    final scheme = theme.colorScheme;
    final statusColors = theme.statusColors;
    final textTheme = theme.textTheme;
    final messenger = explicitContext != null
        ? (ScaffoldMessenger.maybeOf(explicitContext) ??
              scaffoldMessengerKey.currentState)
        : scaffoldMessengerKey.currentState;
    if (messenger == null) {
      debugPrint(
        '[AppDialogs] _showSnackbar: ScaffoldMessenger 不可用，'
        '未能显示 ${type.name} 提示: $message',
      );
      return;
    }

    final IconData? icon;
    final Color indicatorColor;

    switch (type) {
      case _SnackbarType.success:
        icon = TablerIcons.circle_check_filled;
        indicatorColor = statusColors.success;
        break;
      case _SnackbarType.error:
        icon = TablerIcons.alert_circle_filled;
        indicatorColor = scheme.error;
        break;
      case _SnackbarType.warning:
        icon = TablerIcons.alert_triangle_filled;
        indicatorColor = statusColors.warning;
        break;
      case _SnackbarType.info:
        icon = TablerIcons.info_circle_filled;
        indicatorColor = statusColors.info;
        break;
      case _SnackbarType.normal:
        icon = null;
        indicatorColor = Colors.transparent;
        break;
    }

    messenger
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (title != null && title.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Text(
                    title,
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: AppTypography.weightMedium,
                    ),
                  ),
                ),
              Row(
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 20, color: indicatorColor),
                    const SizedBox(width: AppSpacing.sm),
                  ],
                  Expanded(child: Text(message, style: textTheme.bodySmall)),
                ],
              ),
            ],
          ),
          backgroundColor: scheme.surfaceRaised,
          behavior: SnackBarBehavior.floating,
          shape: const RoundedRectangleBorder(
            borderRadius: AppRadius.allMD,
          ),
          margin: AppSpacing.allLG,
          duration: duration,
          action: actionLabel == null || onAction == null
              ? null
              : SnackBarAction(
                  label: actionLabel,
                  textColor: scheme.primary,
                  onPressed: onAction,
                ),
        ),
      );
  }

  // ========== BottomSheet ==========

  /// 显示底部弹层（统一骨架 [AppSheetScaffold]）。
  ///
  /// [title] 弹层标题
  /// [children] 内容组件列表（按 Column 纵向排列，超出限高自动内部滚动）
  ///
  /// [children] 放在统一内容卡片内：骨架默认提供卡片外边距（左右 8）与卡片
  /// 内边距（上下左右 12），内容距弹层左右边缘共 20px，与标题/操作区对齐。
  /// 因此 [children] 一般不要再自行包外层左右 20px padding，避免双重留白；
  /// 需要贴卡片边缘的自定义面板请改用 [AppSheet.showCustom] 并显式控制
  /// `contentPadding` / `contentCard`。关闭弹层并返回结果统一用 [popSheet]。
  ///
  /// 说明：[isScrollControlled] / [onClose] 仅为兼容旧签名保留。
  static Future<T?> showBottomSheet<T>({
    String? title,
    required List<Widget> children,
    bool isScrollControlled = true,
    VoidCallback? onClose,
    BuildContext? context,
  }) {
    final ctx = _resolveContext(context, 'showBottomSheet');
    if (ctx == null) {
      return Future.value(null);
    }
    return AppSheet.show<T>(
      context: ctx,
      title: title,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  /// 关闭底部弹层并返回结果（经 appNavigatorKey 的 Navigator pop）。
  ///
  /// [AppDialogs.showBottomSheet] 的 children 是预构建 widget、拿不到 sheet
  /// 自身的 context，关闭/返回值统一走这里。传入 [context] 时优先使用其
  /// Navigator（不依赖全局 key）。
  static void popSheet<T>(T? result, {BuildContext? context}) {
    final navigator = context != null && context.mounted
        ? Navigator.maybeOf(context)
        : null;
    (navigator ?? appNavigatorKey.currentState)?.pop<T?>(result);
  }

  /// 显示选择列表底部弹层
  ///
  /// [title] 弹层标题
  /// [items] 选择项列表
  /// [selectedItem] 当前选中的项
  /// [onItemSelected] 选中回调
  ///
  /// 布局：内容卡片默认水平外边距 8，卡片内不加额外 padding（InkWell 贴卡片
  /// 边缘铺满宽度），行内水平 padding 12，使文字距弹层左缘 8 + 12 = 20，
  /// 与标题区对齐且不产生双重留白。
  static Future<T?> showSelectionBottomSheet<T>({
    String? title,
    required List<T> items,
    required T? selectedItem,
    required String Function(T item) itemLabel,
    BuildContext? context,
  }) {
    final ctx = _resolveContext(context, 'showSelectionBottomSheet');
    if (ctx == null) return Future<T?>.value(null);
    return AppSheet.showCustom<T>(
      context: ctx,
      builder: (sheetContext) => AppSheetScaffold(
        title: title,
        // 卡片外边距 8 保留；行组件自带水平 12 内边距，合计 20 与标题对齐，
        // 同时让 InkWell 铺满卡片宽度。
        contentPadding: EdgeInsets.zero,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: items
              .map(
                (item) => _SelectionItem(
                  label: itemLabel(item),
                  isSelected: item == selectedItem,
                  onTap: () => Navigator.of(sheetContext).pop<T>(item),
                ),
              )
              .toList(),
        ),
      ),
    );
  }

  // ========== Alert（确认框的语义化封装）==========

  /// 显示确认弹层
  static Future<bool?> showConfirmDialog({
    required String title,
    required String message,
    String confirmText = '确定',
    String cancelText = '取消',
    bool isDangerous = false,
    BuildContext? context,
  }) {
    return showConfirmSheet(
      title: title,
      message: message,
      confirmText: confirmText,
      cancelText: cancelText,
      isDangerous: isDangerous,
      context: context,
    );
  }

  /// 显示成功提示弹层
  static Future<void> showSuccessDialog({
    String title = '操作成功',
    String? message,
    String confirmText = '确定',
    BuildContext? context,
  }) {
    final theme = _resolveTheme(context);
    return showAlertSheet(
      title: title,
      message: message ?? '',
      confirmText: confirmText,
      icon: const Icon(TablerIcons.circle_check_filled),
      iconColor: theme.statusColors.success,
      context: context,
    );
  }

  /// 显示错误提示弹层
  static Future<void> showErrorDialog({
    String title = '操作失败',
    String? message,
    String confirmText = '确定',
    BuildContext? context,
  }) {
    final theme = _resolveTheme(context);
    return showAlertSheet(
      title: title,
      message: message ?? '',
      confirmText: confirmText,
      icon: const Icon(TablerIcons.alert_circle_filled),
      iconColor: theme.colorScheme.error,
      context: context,
    );
  }

  /// 显示警告确认弹层
  static Future<bool?> showWarningDialog({
    required String title,
    String? message,
    String confirmText = '继续',
    String cancelText = '取消',
    BuildContext? context,
  }) {
    final theme = _resolveTheme(context);
    return showConfirmSheet(
      title: title,
      message: message ?? '',
      confirmText: confirmText,
      cancelText: cancelText,
      icon: const Icon(TablerIcons.alert_triangle_filled),
      iconColor: theme.statusColors.warning,
      context: context,
    );
  }

  /// 显示删除确认弹层
  static Future<bool?> showDeleteDialog({
    String title = '确认删除？',
    String message = '此操作无法撤销，确定要删除吗？',
    String confirmText = '删除',
    String cancelText = '取消',
    BuildContext? context,
  }) {
    final theme = _resolveTheme(context);
    return showConfirmSheet(
      title: title,
      message: message,
      confirmText: confirmText,
      cancelText: cancelText,
      isDangerous: true,
      icon: const Icon(TablerIcons.trash),
      iconColor: theme.colorScheme.error,
      context: context,
    );
  }

  // ========== 全屏媒体预览 ==========

  /// 全屏图片/媒体预览（非交互框，保留全屏缩放体验）。
  ///
  /// 页面不得再直接调用 `showDialog` 手写预览；统一经此入口，
  /// 由调用方提供 [context] 与 [builder]（可用 builder 的 context 关闭）。
  static Future<T?> showFullscreenPreview<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    Color? barrierColor,
    bool barrierDismissible = true,
  }) {
    if (!context.mounted) {
      debugPrint(
        '[AppDialogs] showFullscreenPreview: 传入的 BuildContext 已卸载，忽略本次调用',
      );
      return Future<T?>.value(null);
    }
    return m.showDialog<T>(
      context: context,
      barrierColor: barrierColor,
      barrierDismissible: barrierDismissible,
      builder: builder,
    );
  }

  // ========== Loading ==========

  /// 显示加载对话框（可叠加；navigator 未挂载时记录 debug 日志并跳过）。
  ///
  /// 注意：Loading 是遮罩而非交互框，保留居中 Dialog 呈现。
  static void showLoading({String message = '加载中...', BuildContext? context}) {
    final navigator = _resolveNavigator(context, 'showLoading');
    if (navigator == null) {
      return;
    }
    m.showDialog<void>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (dialogContext) => _buildLoadingDialog(message, dialogContext),
    );
  }

  /// 关闭加载对话框（关闭最顶部的对话框）。
  static void dismissLoading({BuildContext? context}) {
    final navigator = context != null && context.mounted
        ? Navigator.maybeOf(context)
        : appNavigatorKey.currentState;
    if (navigator != null) {
      navigator.pop();
    }
  }

  /// 显示不可取消的进度对话框（长任务：迁移 / 恢复）。
  ///
  /// [progress] 由调用方驱动：`message` 为当前步骤文案，`done`/`total` 为进度；
  /// `total <= 0` 时进度条为不确定态（转圈横条）。关闭统一走
  /// [dismissLoading]（与 Loading 共用一个 pop 通道）。
  ///
  /// 与 [showLoading] 相同：navigator 未挂载时记录 debug 日志并跳过。
  static void showProgress({
    required ValueListenable<({int done, int total, String message})> progress,
    BuildContext? context,
  }) {
    final navigator = _resolveNavigator(context, 'showProgress');
    if (navigator == null) {
      return;
    }
    m.showDialog<void>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (dialogContext) => _buildProgressDialog(progress, dialogContext),
    );
  }

  /// 构建进度对话框（主题令牌；不可取消）。
  static Widget _buildProgressDialog(
    ValueListenable<({int done, int total, String message})> progress,
    BuildContext context,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Dialog(
      elevation: 0,
      backgroundColor: scheme.dialogSurface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.allXL,
        side: AppBorders.sideOf(context, color: scheme.borderLight),
      ),
      child: Padding(
        padding: AppSpacing.allXXL,
        child: ValueListenableBuilder<({int done, int total, String message})>(
          valueListenable: progress,
          builder: (context, value, _) {
            final total = value.total;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value.message,
                  style: theme.textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: AppSpacing.lg),
                ClipRRect(
                  borderRadius: AppRadius.allSM,
                  child: LinearProgressIndicator(
                    value: total > 0 ? value.done / total : null,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text('${value.done}/$total', style: theme.textTheme.bodySmall),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 构建加载对话框
  static Widget _buildLoadingDialog(String message, BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Dialog(
      elevation: 0,
      backgroundColor: scheme.dialogSurface,
      shape: RoundedRectangleBorder(
        borderRadius: AppRadius.allXL,
        side: AppBorders.sideOf(context, color: scheme.borderLight),
      ),
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoading(size: AppLoadingSize.medium),
            const SizedBox(height: AppSpacing.lg),
            Text(message, style: theme.textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

// ========== Snackbar 类型枚举 ==========

enum _SnackbarType { success, error, warning, info, normal }

// ========== 底部弹层选择项组件 ==========

class _SelectionItem extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;

  const _SelectionItem({
    required this.label,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const rowPadding = EdgeInsets.symmetric(
      // 外层选中容器无边框，水平 12 直接与卡片外边距 8 组成 20 对齐。
      horizontal: AppSpacing.md,
      vertical: AppSpacing.md,
    );

    return Semantics(
      button: true,
      selected: isSelected,
      child: AppSelectionStyle.wrapRow(
        context: context,
        selected: isSelected,
        child: InkWell(
          onTap: onTap,
          child: Container(
            // 卡片默认水平外边距 8 + 行内 12 = 距弹层左缘 20，与标题对齐。
            padding: rowPadding,
            decoration: BoxDecoration(
              border: Border(
                top: AppBorders.sideOf(context, color: scheme.borderLight),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      color: AppSelectionStyle.foregroundColor(
                        context,
                        selected: isSelected,
                        fallback: scheme.onSurface,
                      ),
                      fontWeight: isSelected
                          ? AppTypography.weightSemiBold
                          : AppTypography.weightRegular,
                    ),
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
