// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/design_tokens.dart';

/// Paperlight（轻纸）设计系统预览页。
///
/// 用于 debug / 实验室页面独立挂载（无需注册路由），集中展示：
/// 色板与表面阶梯、状态语义色、字体阶梯、圆角/间距、按钮、输入框、
/// Chip/分段、选中行、卡片、Snackbar/AppSheet、空态/加载与动效令牌。
///
/// 全部样式来自 `Theme.of(context)` 与主题令牌，随亮/暗主题与
/// 字体/圆角/边框配置实时变化。
class AppDesignPreviewPage extends StatelessWidget {
  const AppDesignPreviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Paperlight 设计预览')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.xxxl,
        ),
        children: [
          _buildPalette(context, theme),
          _buildTypography(context, theme),
          _buildRadius(context, theme),
          _buildSpacing(context, theme),
          _buildButtons(context),
          _buildInputs(context),
          _buildSelectionControls(context),
          _buildSelectedRows(context, theme),
          _buildCards(context, theme),
          _buildSnackbarDemo(context),
          _buildSheetDemo(context),
          _buildStateDemo(context, theme),
          _buildMotionDemo(context, theme),
        ],
      ),
    );
  }

  // ========== 色板 ==========
  Widget _buildPalette(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final status = theme.statusColors;

    final coreColors = <({String name, Color color})>[
      (name: 'primary', color: scheme.primary),
      (name: 'onPrimary', color: scheme.onPrimary),
      (name: 'primaryContainer', color: scheme.primaryContainer),
      (name: 'secondary', color: scheme.secondary),
      (name: 'tertiary', color: scheme.tertiary),
      (name: 'error', color: scheme.error),
      (name: 'errorContainer', color: scheme.errorContainer),
    ];
    final surfaceColors = <({String name, Color color})>[
      (name: 'L0 surfaceCanvas', color: scheme.surfaceCanvas),
      (name: 'L1 surfaceCard', color: scheme.surfaceCard),
      (name: 'L2 surfaceRaised', color: scheme.surfaceRaised),
      (name: 'L3 surfaceOverlay', color: scheme.surfaceOverlay),
      (name: 'Input', color: scheme.inputFill),
    ];
    final statusColors = <({String name, Color color})>[
      (name: 'success', color: status.success),
      (name: 'successContainer', color: status.successContainer),
      (name: 'warning', color: status.warning),
      (name: 'warningContainer', color: status.warningContainer),
      (name: 'info', color: status.info),
      (name: 'infoContainer', color: status.infoContainer),
    ];

    return _PreviewSection(
      title: '色板 · Palette',
      sectionKey: const ValueKey('preview_section_palette'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCard(
            margin: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _subHeading(context, '核心色'),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.md,
                  children: [
                    for (final c in coreColors)
                      _ColorSwatch(
                        key: ValueKey('preview_swatch_${c.name}'),
                        name: c.name,
                        color: c.color,
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                _subHeading(context, '表面阶梯 L0-L3 + Input'),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.md,
                  children: [
                    for (final c in surfaceColors)
                      _ColorSwatch(
                        key: ValueKey('preview_swatch_${c.name}'),
                        name: c.name,
                        color: c.color,
                      ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                _subHeading(context, '状态语义色 · theme.statusColors'),
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.md,
                  children: [
                    for (final c in statusColors)
                      _ColorSwatch(
                        key: ValueKey('preview_swatch_${c.name}'),
                        name: c.name,
                        color: c.color,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ========== 字体阶梯 ==========
  Widget _buildTypography(BuildContext context, ThemeData theme) {
    final textTheme = theme.textTheme;
    final entries = <({String label, TextStyle? style})>[
      (label: 'displaySmall · 28/1.2 w700', style: textTheme.displaySmall),
      (label: 'headlineLarge · 22/1.3 w600', style: textTheme.headlineLarge),
      (label: 'headlineMedium · 18/1.35 w600', style: textTheme.headlineMedium),
      (label: 'titleLarge · 16/1.4 w600', style: textTheme.titleLarge),
      (label: 'titleMedium · 15/1.4 w500', style: textTheme.titleMedium),
      (label: 'titleSmall · 14/1.4 w600', style: textTheme.titleSmall),
      (label: 'bodyLarge · 15/1.55 w400', style: textTheme.bodyLarge),
      (label: 'bodyMedium · 14/1.55 w400', style: textTheme.bodyMedium),
      (label: 'bodySmall · 12/1.6 w400', style: textTheme.bodySmall),
      (label: 'labelLarge · 14/1.3 w500', style: textTheme.labelLarge),
      (label: 'labelMedium · 12/1.3 w500', style: textTheme.labelMedium),
      (label: 'labelSmall · 11/1.3 w500', style: textTheme.labelSmall),
    ];

    return _PreviewSection(
      title: '字体阶梯 · Typography',
      sectionKey: const ValueKey('preview_section_typography'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final entry in entries) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text('Aa', style: entry.style),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '轻纸 Paperlight 0123456789',
                          style: entry.style,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          entry.label,
                          style: textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (entry != entries.last)
                const SizedBox(height: AppSpacing.md),
            ],
          ],
        ),
      ),
    );
  }

  // ========== 圆角 ==========
  Widget _buildRadius(BuildContext context, ThemeData theme) {
    final textTheme = theme.textTheme;
    final samples = <({String label, double radius})>[
      (label: 'xs · ${AppRadius.xs.toInt()}', radius: AppRadius.xs),
      (label: 'sm · ${AppRadius.sm.toInt()}', radius: AppRadius.sm),
      (label: 'md · ${AppRadius.md.toInt()}', radius: AppRadius.md),
      (label: 'lg · ${AppRadius.lg.toInt()}', radius: AppRadius.lg),
      (label: 'xl · ${AppRadius.xl.toInt()}', radius: AppRadius.xl),
      (label: 'xxl/sheet · ${AppRadius.xxl.toInt()}', radius: AppRadius.xxl),
      (label: 'circle · ${AppRadius.circle.toInt()}', radius: AppRadius.circle),
    ];

    return _PreviewSection(
      title: '圆角 · Radius',
      sectionKey: const ValueKey('preview_section_radius'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.md,
              children: [
                for (final s in samples)
                  _RadiusSample(label: s.label, radius: s.radius),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              '角色：按钮 ${AppRadius.radiusButton.toInt()} · '
              '输入 ${AppRadius.radiusInput.toInt()} · '
              '卡片 ${AppRadius.radiusCard.toInt()} · '
              '弹层 ${AppRadius.radiusSheet.toInt()} · '
              '胶囊 ${AppRadius.circle.toInt()}',
              style: textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ========== 间距 ==========
  Widget _buildSpacing(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final steps = <({String label, double value})>[
      (label: 'xs', value: AppSpacing.xs),
      (label: 'sm', value: AppSpacing.sm),
      (label: 'md', value: AppSpacing.md),
      (label: 'lg', value: AppSpacing.lg),
      (label: 'xl', value: AppSpacing.xl),
      (label: 'xxl', value: AppSpacing.xxl),
      (label: 'xxxl', value: AppSpacing.xxxl),
      (label: 'huge', value: AppSpacing.huge),
    ];

    return _PreviewSection(
      title: '间距 · Spacing',
      sectionKey: const ValueKey('preview_section_spacing'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final step in steps)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Row(
                  children: [
                    SizedBox(
                      width: AppSpacing.huge + AppSpacing.xxl,
                      child: Text(
                        '${step.label} · ${step.value.toInt()}',
                        style: textTheme.labelSmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Container(
                      width: step.value,
                      height: AppSpacing.sm,
                      decoration: BoxDecoration(
                        color: scheme.primary,
                        borderRadius: AppRadius.allCircle,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '页面左右 16 · 卡片间 12 · 卡片内 16 · 章节之间 24',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ========== 按钮 ==========
  Widget _buildButtons(BuildContext context) {
    return _PreviewSection(
      title: '按钮 · Button',
      sectionKey: const ValueKey('preview_section_buttons'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            AppButton(
              key: const ValueKey('preview_button_primary'),
              text: '主操作',
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_secondary'),
              text: '次要操作',
              style: AppButtonStyle.secondary,
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_text'),
              text: '文字按钮',
              style: AppButtonStyle.text,
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_danger'),
              text: '危险操作',
              style: AppButtonStyle.danger,
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_small'),
              text: '小按钮',
              size: AppButtonSize.small,
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_large'),
              text: '大按钮',
              size: AppButtonSize.large,
              onPressed: () {},
            ),
            AppButton(
              key: const ValueKey('preview_button_disabled'),
              text: '禁用',
              onPressed: () {},
              isDisabled: true,
            ),
            AppButton(
              key: const ValueKey('preview_button_loading'),
              text: '加载中',
              onPressed: () {},
              isLoading: true,
            ),
            AppButton(
              key: const ValueKey('preview_button_icon'),
              text: '带图标',
              icon: TablerIcons.download,
              onPressed: () {},
            ),
          ],
        ),
      ),
    );
  }

  // ========== 输入框 ==========
  Widget _buildInputs(BuildContext context) {
    return const _PreviewSection(
      title: '输入框 · Input',
      sectionKey: ValueKey('preview_section_inputs'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            AppTextField(
              key: ValueKey('preview_input_normal'),
              label: '正常输入',
              hint: '输入应用名称',
              helperText: '辅助说明文字',
              prefixIcon: TablerIcons.search,
            ),
            SizedBox(height: AppSpacing.lg),
            AppTextField(
              key: ValueKey('preview_input_error'),
              label: '错误输入',
              hint: '必填项',
              errorText: '请输入有效内容',
              prefixIcon: TablerIcons.alert_circle,
            ),
          ],
        ),
      ),
    );
  }

  // ========== Chip / 分段 ==========
  Widget _buildSelectionControls(BuildContext context) {
    final theme = Theme.of(context);
    return _PreviewSection(
      title: 'Chip 与分段 · Selection',
      sectionKey: const ValueKey('preview_section_selection_controls'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                Chip(
                  label: Text(
                    '已安装',
                    style: theme.textTheme.labelMedium,
                  ),
                ),
                Chip(
                  avatar: Icon(
                    TablerIcons.star,
                    size: AppTypography.iconSM,
                    color: theme.colorScheme.primary,
                  ),
                  label: Text(
                    '推荐',
                    style: theme.textTheme.labelMedium,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            const _SegmentedPreview(),
          ],
        ),
      ),
    );
  }

  // ========== 选中行（AppSelectionStyle） ==========
  Widget _buildSelectedRows(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    return _PreviewSection(
      title: '选中行 · AppSelectionStyle',
      sectionKey: const ValueKey('preview_section_selected_rows'),
      child: AppCard(
        margin: EdgeInsets.zero,
        padding: EdgeInsets.zero,
        child: Column(
          children: [
            Semantics(
              selected: true,
              child: AppSelectionStyle.wrapRow(
                context: context,
                selected: true,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    key: const ValueKey('preview_selection_selected'),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    leading: Icon(
                      TablerIcons.check,
                      color: scheme.primary,
                    ),
                    title: Text(
                      '选项 A（已选中）',
                      style: textTheme.bodyLarge?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                    trailing: Text(
                      '选中',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.primary,
                      ),
                    ),
                    onTap: () {},
                  ),
                ),
              ),
            ),
            AppSelectionStyle.wrapRow(
              context: context,
              selected: false,
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  key: const ValueKey('preview_selection_unselected'),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.xs,
                  ),
                  leading: Icon(
                    TablerIcons.circle,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text('选项 B', style: textTheme.bodyLarge),
                  onTap: () {},
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ========== 卡片 ==========
  Widget _buildCards(BuildContext context, ThemeData theme) {
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    return _PreviewSection(
      title: '卡片 · Card',
      sectionKey: const ValueKey('preview_section_cards'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppCard(
            margin: EdgeInsets.zero,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('卡片标题', style: textTheme.titleLarge),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'L1 底色 + 发丝描边，默认 elevation 0',
                  style: textTheme.bodyMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Container(
                  width: double.infinity,
                  padding: AppSpacing.allMD,
                  decoration: BoxDecoration(
                    color: scheme.surfaceRaised,
                    borderRadius: AppRadius.allMD,
                    border: Border.all(color: scheme.outlineVariant),
                  ),
                  child: Text(
                    '嵌套信息块（L2 surfaceRaised）',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppCard(
            key: const ValueKey('preview_card_tappable'),
            margin: EdgeInsets.zero,
            onTap: () {},
            child: Row(
              children: [
                Icon(
                  TablerIcons.pointer,
                  color: scheme.onSurfaceVariant,
                  size: AppTypography.iconLG,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('可点击卡片', style: textTheme.titleMedium),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        '整卡 InkWell，水波纹裁切在圆角内',
                        style: textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Icon(
                  TablerIcons.chevron_right,
                  color: scheme.onSurfaceVariant,
                  size: AppTypography.iconLG,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ========== Snackbar 演示 ==========
  Widget _buildSnackbarDemo(BuildContext context) {
    return _PreviewSection(
      title: '反馈 · Snackbar',
      sectionKey: const ValueKey('preview_section_snackbar'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            AppButton(
              key: const ValueKey('preview_snackbar_success'),
              text: '成功提示',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => AppDialogs.showSuccess(
                '预览成功提示',
                context: context,
              ),
            ),
            AppButton(
              key: const ValueKey('preview_snackbar_error'),
              text: '错误提示',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => AppDialogs.showError(
                '预览错误提示',
                context: context,
              ),
            ),
            AppButton(
              key: const ValueKey('preview_snackbar_warning'),
              text: '警告提示',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => AppDialogs.showWarning(
                '预览警告提示',
                context: context,
              ),
            ),
            AppButton(
              key: const ValueKey('preview_snackbar_info'),
              text: '信息提示',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => AppDialogs.showInfo(
                '预览信息提示',
                context: context,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ========== AppSheet 演示 ==========
  Widget _buildSheetDemo(BuildContext context) {
    return _PreviewSection(
      title: '弹层 · AppSheet',
      sectionKey: const ValueKey('preview_section_sheet'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            AppButton(
              key: const ValueKey('preview_sheet_content'),
              text: '打开内容弹层',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => _showContentSheet(context),
            ),
            AppButton(
              key: const ValueKey('preview_sheet_confirm'),
              text: '确认弹层',
              style: AppButtonStyle.secondary,
              size: AppButtonSize.small,
              onPressed: () => _showConfirmSheet(context),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _showContentSheet(BuildContext context) {
    final theme = Theme.of(context);
    return AppDialogs.showContentSheet<void>(
      context: context,
      title: 'Paperlight 弹层',
      subtitle: '统一底部弹层 · 限高 80% 内部滚动',
      icon: const Icon(TablerIcons.layout_bottombar),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '内容卡片使用 sheetContentSurface，圆角、间距与文字均来自主题。',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.md),
          for (var i = 1; i <= 6; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Text(
                '清单项 $i',
                style: theme.textTheme.bodyLarge,
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => AppDialogs.popSheet<void>(null, context: context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: () => AppDialogs.popSheet<void>(null, context: context),
          child: const Text('确定'),
        ),
      ],
    );
  }

  Future<void> _showConfirmSheet(BuildContext context) {
    return AppDialogs.showConfirmSheet(
      context: context,
      title: '清空日志？',
      message: '此操作无法撤销，确定要清空所有日志吗？',
      confirmText: '清空',
      isDangerous: true,
    );
  }

  // ========== 空态 / 加载 ==========
  Widget _buildStateDemo(BuildContext context, ThemeData theme) {
    final textTheme = theme.textTheme;
    return _PreviewSection(
      title: '空态与加载 · State',
      sectionKey: const ValueKey('preview_section_state'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          children: [
            EmptyState(
              key: const ValueKey('preview_empty_state'),
              icon: TablerIcons.inbox,
              message: '暂无内容',
              actionLabel: '主操作',
              onActionPressed: () {},
            ),
            const Divider(height: AppSpacing.xxxl),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _LoadingDemo(label: 'small', size: AppLoadingSize.small),
                SizedBox(width: AppSpacing.xl),
                _LoadingDemo(label: 'medium', size: AppLoadingSize.medium),
                SizedBox(width: AppSpacing.xl),
                _LoadingDemo(label: 'large', size: AppLoadingSize.large),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              'AppLoading · 禁止裸 CircularProgressIndicator',
              style: textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ========== 动效 ==========
  Widget _buildMotionDemo(BuildContext context, ThemeData theme) {
    final textTheme = theme.textTheme;
    final scheme = theme.colorScheme;
    final tokens = <({String label, Duration duration})>[
      (label: 'instant', duration: AppMotion.instant),
      (label: 'fast', duration: AppMotion.fast),
      (label: 'medium', duration: AppMotion.medium),
      (label: 'slow', duration: AppMotion.slow),
      (label: 'snackBar', duration: AppMotion.snackBar),
    ];
    return _PreviewSection(
      title: '动效 · Motion',
      sectionKey: const ValueKey('preview_section_motion'),
      child: AppCard(
        margin: EdgeInsets.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                for (final token in tokens)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.xs,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceRaised,
                      borderRadius: AppRadius.allCircle,
                      border: Border.all(color: scheme.outlineVariant),
                    ),
                    child: Text(
                      '${token.label} ${token.duration.inMilliseconds}ms',
                      style: textTheme.labelMedium,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '曲线：standard / emphasized / exit · 尊重系统移除动画',
              style: textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _subHeading(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.titleSmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}

// ========== 私有展示组件 ==========

class _PreviewSection extends StatelessWidget {
  const _PreviewSection({
    required this.title,
    required this.child,
    this.sectionKey,
  });

  final String title;
  final Widget child;
  final Key? sectionKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(
              left: AppSpacing.xs,
              bottom: AppSpacing.sm,
            ),
            child: Text(
              title,
              key: sectionKey,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          child,
        ],
      ),
    );
  }
}

class _ColorSwatch extends StatelessWidget {
  const _ColorSwatch({
    super.key,
    required this.name,
    required this.color,
  });

  final String name;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: AppSpacing.massive * 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: AppSpacing.massive,
            decoration: BoxDecoration(
              color: color,
              borderRadius: AppRadius.allSM,
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            name,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}

class _RadiusSample extends StatelessWidget {
  const _RadiusSample({required this.label, required this.radius});

  final String label;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: AppSpacing.massive * 2,
          height: AppSpacing.massive,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceRaised,
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}

class _SegmentedPreview extends StatefulWidget {
  const _SegmentedPreview();

  @override
  State<_SegmentedPreview> createState() => _SegmentedPreviewState();
}

class _SegmentedPreviewState extends State<_SegmentedPreview> {
  int _value = 0;

  @override
  Widget build(BuildContext context) {
    return AppSegmentedButton<int>(
      value: _value,
      segments: const [
        AppSegment(value: 0, label: '列表', icon: TablerIcons.list),
        AppSegment(value: 1, label: '网格', icon: TablerIcons.grid_dots),
        AppSegment(value: 2, label: '卡片', icon: TablerIcons.layout_cards),
      ],
      onChanged: (value) => setState(() => _value = value),
    );
  }
}

class _LoadingDemo extends StatelessWidget {
  const _LoadingDemo({required this.label, required this.size});

  final String label;
  final AppLoadingSize size;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppLoading(size: size),
        const SizedBox(height: AppSpacing.sm),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
