// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';

import 'app_borders.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'app_typography.dart';

// ========== AppSegmentedButton ==========

/// 统一的分段式按钮组件
///
/// 遵循 GStore 设计规范的分段式按钮，提供一致的视觉效果
///
/// 示例：
/// ```dart
/// AppSegmentedButton<AppThemeMode>(
///   value: themeMode,
///   segments: [
///     AppSegment(value: AppThemeMode.system, label: '系统', icon: TablerIcons.brightness_auto),
///     AppSegment(value: AppThemeMode.light, label: '浅色', icon: TablerIcons.sun),
///     AppSegment(value: AppThemeMode.dark, label: '深色', icon: TablerIcons.moon),
///   ],
///   onChanged: (AppThemeMode mode) => setThemeMode(mode),
/// )
/// ```
class AppSegmentedButton<T> extends StatelessWidget {
  const AppSegmentedButton({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
    this.enabled = true,
    this.density,
  });

  /// 当前选中的值
  final T value;

  /// 分段选项列表
  final List<AppSegment<T>> segments;

  /// 选择变化回调
  final ValueChanged<T> onChanged;

  /// 是否启用
  final bool enabled;

  /// 紧凑度（如 AppBar 内使用 [VisualDensity.compact]；null = 保持默认外观）
  final VisualDensity? density;

  /// 标题同行药丸的**统一中等尺寸**令牌（路由模式 / 应用分流共用）。
  ///
  /// 取 [VisualDensity] 的中等档（-2，介于紧凑下限 -4 与 Material 默认 0 之间），
  /// 使药丸与标题同排的同时保持清晰可点的触控尺寸；
  /// 两处调用点必须引用本常量，避免各自散落魔法密度值。
  static const VisualDensity mediumDensity = VisualDensity(
    horizontal: -2,
    vertical: -2,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final themeSide = AppBorders.sideOf(context);

    return SegmentedButton<T>(
      segments: segments
          .map(
            (segment) => ButtonSegment<T>(
              value: segment.value,
              label: Text(segment.label, key: segment.key),
              icon: segment.icon != null
                  ? Icon(segment.icon, size: AppTypography.iconSM)
                  : null,
            ),
          )
          .toList(),
      selected: {value},
      // 选中态仅通过背景/前景高亮表达，保留原始功能图标，不替换为对勾。
      showSelectedIcon: false,
      onSelectionChanged: enabled
          ? (Set<T> newSelection) {
              if (newSelection.isNotEmpty) {
                onChanged(newSelection.first);
              }
            }
          : null,
      style: ButtonStyle(
        // 紧凑度（SegmentedButton 仅通过 style 支持 visualDensity）：
        // null = 不覆盖，保留默认密度（既有调用点外观零变化）
        visualDensity: density,
        // 背景色
        backgroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (!enabled) {
            return colorScheme.surfaceContainerHighest.withValues(alpha: 0.3);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.primaryContainer;
          }
          return Colors.transparent;
        }),
        // 前景色（文字/图标）
        foregroundColor: WidgetStateProperty.resolveWith<Color?>((states) {
          if (!enabled) {
            return colorScheme.onSurface.withValues(alpha: 0.38);
          }
          if (states.contains(WidgetState.selected)) {
            return colorScheme.onPrimaryContainer;
          }
          return colorScheme.onSurface;
        }),
        // 边框（宽度/透明度随主题 borderStyle；无边框档保留 0.5 最小边框，
        // 分段可识别性，颜色回退 outlineVariant 随主题）
        side: WidgetStateProperty.all<BorderSide>(
          BorderSide(
            color: themeSide.style == BorderStyle.none
                ? colorScheme.outlineVariant
                : themeSide.color,
            width: themeSide.width < 0.5 ? 0.5 : themeSide.width,
          ),
        ),
        // 文字统一走主题 TextTheme（labelLarge），不绕过字体/字号缩放。
        textStyle: WidgetStatePropertyAll<TextStyle?>(
          theme.textTheme.labelLarge,
        ),
        shape: const WidgetStatePropertyAll<OutlinedBorder>(
          RoundedRectangleBorder(borderRadius: AppRadius.allMD),
        ),
      ),
    );
  }
}

/// 分段选项数据类
///
/// 用于定义分段式按钮的每个选项
class AppSegment<T> {
  const AppSegment({
    required this.value,
    required this.label,
    this.icon,
    this.key,
  });

  /// 选项的值
  final T value;

  /// 选项的标签文本
  final String label;

  /// 选项的图标（可选）
  final IconData? icon;

  /// 选项标签的挂载 key（可选，用于测试 / 语义定位，不参与分段逻辑）。
  final Key? key;
}

// ========== AppTabBar ==========

/// 统一的可滚动标签栏
///
/// 与 [AppSegmentedButton] 的关键区别：本组件基于 Material [TabBar] 且
/// `isScrollable: true`，每个标签宽度由自身文本内容决定，选中较宽的标签
/// **不会**强制拉伸其余标签（消除分段按钮等宽回流问题）。
///
/// - 自行持有 [TabController]，无需外层 `DefaultTabController`。
/// - 仅用户点按标签时触发 [onChanged]；外部 [value] 的程序化变更只同步选中态，
///   不触发回调（供发送后自动切换等场景使用）。
/// - [AppSegment.key] 透传给渲染出的 [Tab]，使 `find.byKey` / `getSize` 可用。
///
/// 示例：
/// ```dart
/// AppTabBar<MyTab>(
///   value: tab,
///   segments: const [
///     AppSegment(value: MyTab.a, label: 'A', key: Key('tab-a')),
///     AppSegment(value: MyTab.b, label: 'B', key: Key('tab-b')),
///   ],
///   onChanged: (t) => setState(() => tab = t),
/// )
/// ```
class AppTabBar<T> extends StatefulWidget {
  const AppTabBar({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
  });

  /// 当前选中值
  final T value;

  /// 标签列表（顺序即渲染顺序）
  final List<AppSegment<T>> segments;

  /// 用户点按标签时的回调
  final ValueChanged<T> onChanged;

  @override
  State<AppTabBar<T>> createState() => _AppTabBarState<T>();
}

class _AppTabBarState<T> extends State<AppTabBar<T>>
    with SingleTickerProviderStateMixin {
  late TabController _controller;

  int _indexOf(T value) {
    final index = widget.segments.indexWhere(
      (segment) => segment.value == value,
    );
    return index < 0 ? 0 : index;
  }

  @override
  void initState() {
    super.initState();
    _controller = TabController(
      length: widget.segments.length,
      initialIndex: _indexOf(widget.value),
      vsync: this,
    );
  }

  @override
  void didUpdateWidget(covariant AppTabBar<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.segments.length != oldWidget.segments.length) {
      _controller.dispose();
      _controller = TabController(
        length: widget.segments.length,
        initialIndex: _indexOf(widget.value),
        vsync: this,
      );
      return;
    }
    // 程序化 value 变更：仅同步选中索引，绝不触发 onChanged。
    if (widget.value != oldWidget.value) {
      final target = _indexOf(widget.value);
      if (target != _controller.index) {
        _controller.index = target;
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return TabBar(
      controller: _controller,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      indicatorColor: colorScheme.primary,
      labelColor: colorScheme.primary,
      unselectedLabelColor: colorScheme.onSurfaceVariant,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: colorScheme.outlineVariant,
      onTap: (index) => widget.onChanged(widget.segments[index].value),
      tabs: [
        for (final segment in widget.segments)
          Tab(key: segment.key, text: segment.label),
      ],
    );
  }
}

// ========== AppPillToggle ==========

/// 小型内容尺寸的两态药丸切换
///
/// 用于响应视图「格式化 / 原始」这类紧凑二元切换：
/// - 宽度随内容（无 `Expanded`、不强制等宽），切换选中不会改变任何宽度；
/// - 选中态使用 `primaryContainer` / `onPrimaryContainer`；
/// - 不注入勾选图标（区别于 Material `SegmentedButton`）。
class AppPillToggle<T> extends StatelessWidget {
  const AppPillToggle({
    super.key,
    required this.value,
    required this.segments,
    required this.onChanged,
    this.enabled = true,
  });

  /// 当前选中值
  final T value;

  /// 选项列表
  final List<AppSegment<T>> segments;

  /// 选择变化回调
  final ValueChanged<T> onChanged;

  /// 是否启用
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final segment in segments) _buildSegment(context, segment),
      ],
    );
  }

  Widget _buildSegment(BuildContext context, AppSegment<T> segment) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final selected = segment.value == value;

    return InkWell(
      key: segment.key,
      borderRadius: AppRadius.allCircle,
      onTap: enabled ? () => onChanged(segment.value) : null,
      child: Container(
        padding: AppSpacing.horizontalSM_verticalXS,
        decoration: BoxDecoration(
          color: selected ? colorScheme.primaryContainer : null,
          borderRadius: AppRadius.allCircle,
        ),
        child: Text(
          segment.label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: !enabled
                ? colorScheme.onSurface.withValues(alpha: 0.38)
                : selected
                ? colorScheme.onPrimaryContainer
                : colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}
