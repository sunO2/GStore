import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';
import 'package:gstore/core/theme/theme_provider.dart';
import 'package:gstore/core/theme/app_theme_config.dart';
import 'package:gstore/core/theme/theme_reveal.dart';
import 'package:gstore/page/settings/widgets/font_settings_section.dart';

/// Theme settings page with live preview
class ThemeSettingsPage extends ConsumerStatefulWidget {
  const ThemeSettingsPage({super.key});

  @override
  ConsumerState<ThemeSettingsPage> createState() => _ThemeSettingsPageState();
}

class _ThemeSettingsPageState extends ConsumerState<ThemeSettingsPage> {
  /// theme 模块是否在线（随模块上下线实时更新；下线时整页未启用占位）
  bool _moduleOnline = false;

  /// theme 模块上下线事件订阅（dispose 取消，防泄漏）
  StreamSubscription<ModuleEvent>? _moduleSub;

  /// 最近一次按下的全局坐标：主题揭示动画以它为圆心。
  Offset? _lastPointerDown;

  /// 纸张纹理强度拖动草稿（拖动时仅本地预览，松手后持久化）。
  double? _paperIntensityDraft;

  @override
  void initState() {
    super.initState();
    _moduleOnline = ModuleManager.instance.isModuleEnabled('theme');
    _moduleSub = ModuleManager.instance.watchModule('theme').listen((_) {
      if (!mounted) return;
      setState(() {
        _moduleOnline = ModuleManager.instance.isModuleEnabled('theme');
      });
    });
  }

  @override
  void dispose() {
    _moduleSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('主题设置')),
      // theme 模块下线 → 整页未启用占位（不渲染 Obx 功能内容，避免 Get.find 异常）
      body: _moduleOnline ? _buildBody(context) : _buildModuleOffline(context),
    );
  }

  /// theme 模块下线占位
  Widget _buildModuleOffline(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              TablerIcons.palette,
              size: AppTypography.iconXXXL,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text('主题模块未启用', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: AppSpacing.md),
            Text(
              '请在「模块管理」中启用主题模块',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    // 主题状态：Riverpod 权威（变化 → 本页 rebuild，selector 以新值渲染）
    final theme = ref.watch(themeProvider);
    final notifier = ref.read(themeProvider.notifier);
    return ListView(
      // 页面统一左右 16；卡片 margin 归零，由列表 padding 控制。
      padding: AppSpacing.pagePadding,
      children: [
        // Info banner
        _buildInfoBanner(context),
        const SizedBox(height: AppSpacing.xxl),

        // Theme mode selector
        _buildSectionHeader('主题模式'),
        _buildThemeModeSelector(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Color customization
        _buildSectionHeader('颜色设置'),
        _buildColorSettings(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Font family
        _buildSectionHeader('字体'),
        FontSettingsSection(
          config: theme.config,
          onSelectFont: notifier.setFontId,
        ),
        const SizedBox(height: AppSpacing.xxl),

        // Font style
        _buildSectionHeader('字体风格'),
        _buildFontStyleSelector(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Radius style
        _buildSectionHeader('圆角风格'),
        _buildRadiusStyleSelector(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Border style
        _buildSectionHeader('边框风格'),
        _buildBorderStyleSelector(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Paper texture
        _buildSectionHeader('纸张纹理'),
        _buildPaperTextureSelector(context, theme, notifier),
        const SizedBox(height: AppSpacing.xxl),

        // Preview section
        _buildSectionHeader('预览'),
        _buildPreviewSection(context),
      ],
    );
  }

  Widget _buildInfoBanner(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: AppSpacing.allMD,
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.5),
        borderRadius: AppRadius.allMD,
      ),
      child: Row(
        children: [
          Icon(
            TablerIcons.info_circle,
            color: scheme.primary,
            size: AppTypography.iconLG,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              '点击下方选项即可立即切换主题，可在预览区域查看效果',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildThemeModeSelector(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Listener(
      // 只记录按下位置（不参与手势竞争），供圆形揭示动画取圆心。
      onPointerDown: (event) {
        _lastPointerDown = event.position;
        ThemeReveal.instance.precapture();
      },
      child: Card(
        margin: EdgeInsets.zero,
        child: Column(
          children: AppThemeMode.values.map((mode) {
            final isSelected = theme.mode == mode;
            final foreground = AppSelectionStyle.foregroundColor(
              context,
              selected: isSelected,
              fallback: scheme.onSurface,
            );
            return Column(
              children: [
                if (mode != AppThemeMode.system) const Divider(height: 1),
                AppSelectionStyle.wrapRow(
                  context: context,
                  selected: isSelected,
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      selected: isSelected,
                      leading: Icon(_getIconForMode(mode), color: foreground),
                      title: Text(
                        mode.displayName,
                        style: textTheme.bodyLarge?.copyWith(
                          color: foreground,
                          fontWeight: isSelected
                              ? AppTypography.weightSemiBold
                              : AppTypography.weightRegular,
                        ),
                      ),
                      onTap: () {
                        if (mode == theme.mode) return;
                        final size = MediaQuery.sizeOf(context);
                        final origin =
                            _lastPointerDown ??
                            Offset(size.width / 2, size.height * 0.35);
                        // 亮度没变化（如深色 → 跟随系统且系统即深色）时不放动画。
                        if (!themeModeChangesBrightness(context, mode)) {
                          notifier.setThemeModeOptimistic(mode);
                          return;
                        }
                        ThemeReveal.instance.run(
                          origin: origin,
                          apply: () => notifier.setThemeModeOptimistic(mode),
                        );
                      },
                    ),
                  ),
                ),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildColorSettings(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final themeData = Theme.of(context);
    final scheme = themeData.colorScheme;
    final textTheme = themeData.textTheme;
    final config = theme.config;
    final useCustom = config.useCustomColors;
    final effectivePrimary =
        config.primaryColor ?? config.seedColor ?? AppColorPresets.defaultSeed;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: [
          // Toggle custom colors
          SwitchListTile(
            title: const Text('自定义颜色'),
            subtitle: Text(useCustom ? '使用自定义颜色搭配' : '跟随壁纸动态取色'),
            value: useCustom,
            onChanged: (value) async {
              await notifier.toggleCustomColors();
              if (!context.mounted) return;
              if (value) {
                AppDialogs.showSuccess(
                  '已启用自定义颜色',
                  context: context,
                  duration: AppMotion.snackBar,
                );
              } else {
                AppDialogs.showInfo(
                  '已恢复动态色',
                  context: context,
                  duration: AppMotion.snackBar,
                );
              }
            },
          ),

          // Custom color options
          if (useCustom) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.lg,
                0,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '预设主色',
                    style: textTheme.titleSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    '选择协调的主题色，也可在下方微调次要色 / 第三色',
                    style: textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.md,
                    children: [
                      for (final preset in AppColorPresets.values)
                        _buildPresetSwatch(
                          context,
                          preset,
                          selected:
                              effectivePrimary.toARGB32() ==
                              preset.color.toARGB32(),
                          onTap: () async {
                            await notifier.setCustomColorTheme(
                              primaryColor: preset.color,
                              secondaryColor: null,
                              tertiaryColor: null,
                            );
                            if (!context.mounted) return;
                            AppDialogs.showSuccess(
                              '已应用${preset.name}主色',
                              context: context,
                              duration: AppMotion.snackBar,
                            );
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(TablerIcons.palette),
              title: const Text('主色'),
              subtitle: Text(
                config.primaryColor != null
                    ? _colorToHex(config.primaryColor!)
                    : '未设置',
              ),
              trailing: _buildColorSwatch(
                context,
                config.primaryColor ?? scheme.primary,
              ),
              onTap: () => _showColorPicker(
                context,
                '主色',
                config.primaryColor ?? scheme.primary,
                (color) => notifier.setCustomColorTheme(
                  primaryColor: color,
                  secondaryColor: config.secondaryColor,
                  tertiaryColor: config.tertiaryColor,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(TablerIcons.palette),
              title: const Text('次要色'),
              subtitle: Text(
                config.secondaryColor != null
                    ? _colorToHex(config.secondaryColor!)
                    : '自动生成',
              ),
              trailing: _buildColorSwatch(
                context,
                config.secondaryColor ?? scheme.secondary,
              ),
              onTap: () => _showColorPicker(
                context,
                '次要色',
                config.secondaryColor ?? scheme.secondary,
                (color) => notifier.setCustomColorTheme(
                  primaryColor: config.primaryColor ?? scheme.primary,
                  secondaryColor: color,
                  tertiaryColor: config.tertiaryColor,
                ),
              ),
            ),
            ListTile(
              leading: const Icon(TablerIcons.brush),
              title: const Text('第三色'),
              subtitle: Text(
                config.tertiaryColor != null
                    ? _colorToHex(config.tertiaryColor!)
                    : '自动生成',
              ),
              trailing: _buildColorSwatch(
                context,
                config.tertiaryColor ?? scheme.tertiary,
              ),
              onTap: () => _showColorPicker(
                context,
                '第三色',
                config.tertiaryColor ?? scheme.tertiary,
                (color) => notifier.setCustomColorTheme(
                  primaryColor: config.primaryColor ?? scheme.primary,
                  secondaryColor: config.secondaryColor,
                  tertiaryColor: color,
                ),
              ),
            ),
          ],

          // Reset button
          if (useCustom) ...[
            const Divider(height: 1),
            ListTile(
              leading: const Icon(TablerIcons.restore),
              title: const Text('恢复默认'),
              subtitle: const Text('恢复为壁纸动态色'),
              onTap: () async {
                await notifier.resetToDefault();
                if (!context.mounted) return;
                AppDialogs.showSuccess(
                  '已恢复为默认主题',
                  context: context,
                  duration: AppMotion.snackBar,
                );
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPresetSwatch(
    BuildContext context,
    AppColorPreset preset, {
    required bool selected,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final borderWidth = AppBorders.sideOf(context).width;
    final ringWidth = borderWidth <= 0 ? 2.0 : borderWidth * 2;
    return Semantics(
      button: true,
      selected: selected,
      label: '${preset.name}主色',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.xl),
        child: SizedBox(
          width: 64,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: AppSpacing.huge,
                  height: AppSpacing.huge,
                  padding: const EdgeInsets.all(AppSpacing.xs),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: scheme.surface,
                    border: Border.all(
                      color: selected
                          ? scheme.primary
                          : scheme.outlineVariant.withValues(alpha: 0.3),
                      width: selected ? ringWidth : borderWidth,
                    ),
                  ),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: preset.color,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  preset.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: selected ? scheme.primary : scheme.onSurfaceVariant,
                    fontWeight: selected
                        ? AppTypography.weightSemiBold
                        : AppTypography.weightRegular,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 24x24 色块预览（边框使用 outlineVariant 系，避免硬编码灰色）。
  Widget _buildColorSwatch(BuildContext context, Color color) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: 24,
      height: 24,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(AppRadius.xs),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
    );
  }

  String _colorToHex(Color color) {
    return '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  Widget _buildFontStyleSelector(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final themeData = Theme.of(context);
    final scheme = themeData.colorScheme;
    final textTheme = themeData.textTheme;
    final currentStyle = theme.config.fontStyle;
    final baseTitleStyle = textTheme.bodyLarge;
    final baseTitleSize = baseTitleStyle?.fontSize ?? AppTypography.sizeMD;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: AppFontStyle.values.map((style) {
          final isSelected = currentStyle == style;
          final styleName = _getFontStyleName(style);
          final foreground = AppSelectionStyle.foregroundColor(
            context,
            selected: isSelected,
            fallback: scheme.onSurface,
          );
          return Column(
            children: [
              if (style != AppFontStyle.default_) const Divider(height: 1),
              AppSelectionStyle.wrapRow(
                context: context,
                selected: isSelected,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    selected: isSelected,
                    title: Text(
                      styleName,
                      style: baseTitleStyle?.copyWith(
                        fontSize: baseTitleSize * _getFontScale(style),
                        color: foreground,
                        fontWeight: isSelected
                            ? AppTypography.weightSemiBold
                            : AppTypography.weightRegular,
                      ),
                    ),
                    subtitle: Text(
                      _getFontStyleDescription(style),
                      style: textTheme.bodySmall?.copyWith(
                        color: isSelected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    onTap: () async {
                      await notifier.setFontStyle(style);
                      if (!context.mounted) return;
                      AppDialogs.showSuccess(
                        '已设置为$styleName',
                        context: context,
                        duration: AppMotion.snackBar,
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        }).toList(),
      ),
    );
  }

  Widget _buildRadiusStyleSelector(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final themeData = Theme.of(context);
    final scheme = themeData.colorScheme;
    final textTheme = themeData.textTheme;
    final currentStyle = theme.config.radiusStyle;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: AppRadiusStyle.values.map((style) {
          final isSelected = currentStyle == style;
          final styleName = _getRadiusStyleName(style);
          final foreground = AppSelectionStyle.foregroundColor(
            context,
            selected: isSelected,
            fallback: scheme.onSurface,
          );
          return Column(
            children: [
              if (style != AppRadiusStyle.default_) const Divider(height: 1),
              AppSelectionStyle.wrapRow(
                context: context,
                selected: isSelected,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    selected: isSelected,
                    title: Text(
                      styleName,
                      style: textTheme.bodyLarge?.copyWith(
                        color: foreground,
                        fontWeight: isSelected
                            ? AppTypography.weightSemiBold
                            : AppTypography.weightRegular,
                      ),
                    ),
                    subtitle: Text(
                      _getRadiusStyleDescription(style),
                      style: textTheme.bodySmall?.copyWith(
                        color: isSelected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    leading: Container(
                      width: AppSpacing.huge,
                      height: AppSpacing.huge,
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(
                          _getRadiusPreview(style),
                        ),
                        border: Border.all(
                          color: isSelected
                              ? scheme.primary
                              : scheme.outline.withValues(alpha: 0.5),
                          width: AppBorders.sideOf(context).width,
                        ),
                      ),
                    ),
                    onTap: () async {
                      await notifier.setRadiusStyle(style);
                      if (!context.mounted) return;
                      AppDialogs.showSuccess(
                        '已设置为$styleName',
                        context: context,
                        duration: AppMotion.snackBar,
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        }).toList(),
      ),
    );
  }

  Widget _buildPaperTextureSelector(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final themeData = Theme.of(context);
    final scheme = themeData.colorScheme;
    final textTheme = themeData.textTheme;
    final current = theme.config.paperTexture;
    final savedIntensity = theme.config.paperTextureIntensity;
    final intensity = AppThemeConfig.normalizePaperTextureIntensity(
      _paperIntensityDraft ?? savedIntensity,
    );
    final intensityPercent = (intensity * 100).round();

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...AppPaperTexture.values.map((mode) {
            final isSelected = current == mode;
            final foreground = AppSelectionStyle.foregroundColor(
              context,
              selected: isSelected,
              fallback: scheme.onSurface,
            );
            return Column(
              children: [
                if (mode != AppPaperTexture.off) const Divider(height: 1),
                AppSelectionStyle.wrapRow(
                  context: context,
                  selected: isSelected,
                  child: Material(
                    type: MaterialType.transparency,
                    child: ListTile(
                      key: ValueKey('theme_paper_item_${mode.name}'),
                      selected: isSelected,
                      leading: ClipRRect(
                        borderRadius: AppRadius.allSM,
                        child: SizedBox(
                          width: AppSpacing.huge,
                          height: AppSpacing.huge,
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              ColoredBox(color: scheme.surfaceCanvas),
                              if (mode != AppPaperTexture.off)
                                PaperGrainOverlay(intensity: intensity),
                            ],
                          ),
                        ),
                      ),
                      title: Text(
                        mode.displayName,
                        style: textTheme.bodyLarge?.copyWith(
                          color: foreground,
                          fontWeight: isSelected
                              ? AppTypography.weightSemiBold
                              : AppTypography.weightRegular,
                        ),
                      ),
                      subtitle: Text(
                        _getPaperTextureDescription(mode),
                        style: textTheme.bodyMedium?.copyWith(
                          color: isSelected
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                      ),
                      onTap: () async {
                        if (mode == current) return;
                        await notifier.setPaperTexture(mode);
                        if (!context.mounted) return;
                        AppDialogs.showSuccess(
                          '已设置纸张纹理：${mode.displayName}',
                          context: context,
                          duration: AppMotion.snackBar,
                        );
                      },
                    ),
                  ),
                ),
              ],
            );
          }),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.md,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '纹理强度',
                            style: textTheme.titleSmall?.copyWith(
                              color: scheme.onSurface,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            '拖动即时预览，松手后保存；100% 为 Paperlight 标准强度',
                            style: textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm,
                        vertical: AppSpacing.xs,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer.withValues(alpha: 0.6),
                        borderRadius: AppRadius.allCircle,
                      ),
                      child: Text(
                        '$intensityPercent%',
                        key: const ValueKey('theme_paper_intensity_value'),
                        style: AppTypography.tabular(
                          (textTheme.labelMedium ?? const TextStyle()).copyWith(
                            color: scheme.primary,
                            fontWeight: AppTypography.weightSemiBold,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    // 纸感预览色块：随强度实时变化
                    ClipRRect(
                      borderRadius: AppRadius.allMD,
                      child: SizedBox(
                        width: AppSpacing.huge + AppSpacing.xxl,
                        height: AppSpacing.huge + AppSpacing.xs,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(color: scheme.surfaceCanvas),
                            if (current != AppPaperTexture.off)
                              PaperGrainOverlay(intensity: intensity),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Slider(
                        key: const ValueKey('theme_paper_intensity_slider'),
                        value: intensity,
                        min: AppThemeConfig.paperTextureIntensityMin,
                        max: AppThemeConfig.paperTextureIntensityMax,
                        divisions: 40,
                        label: '$intensityPercent%',
                        onChanged: (value) {
                          setState(() => _paperIntensityDraft = value);
                        },
                        onChangeEnd: (value) async {
                          await notifier.setPaperTextureIntensity(value);
                          if (!mounted) return;
                          setState(() => _paperIntensityDraft = null);
                          if (!context.mounted) return;
                          AppDialogs.showSuccess(
                            '纸张纹理强度：${(value * 100).round()}%',
                            context: context,
                            duration: AppMotion.snackBar,
                          );
                        },
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text(
                      '关闭',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '标准 100%',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      '增强',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                if ((intensity - AppThemeConfig.paperTextureIntensityDefault)
                        .abs() >
                    1e-9) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      key: const ValueKey('theme_paper_intensity_reset'),
                      onPressed: () async {
                        await notifier.setPaperTextureIntensity(
                          AppThemeConfig.paperTextureIntensityDefault,
                        );
                        if (!mounted) return;
                        setState(() => _paperIntensityDraft = null);
                        if (!context.mounted) return;
                        AppDialogs.showSuccess(
                          '已恢复标准纸张强度',
                          context: context,
                          duration: AppMotion.snackBar,
                        );
                      },
                      child: const Text('恢复标准强度'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _getPaperTextureDescription(AppPaperTexture mode) {
    switch (mode) {
      case AppPaperTexture.off:
        return '纯色纸面，不显示颗粒纹理';
      case AppPaperTexture.canvas:
        return '冷纸底 + 颗粒在内容之下，文字最锐利（默认）';
      case AppPaperTexture.overlay:
        return '颗粒极淡叠加在全部界面之上，卡片也带纸感';
    }
  }

  Widget _buildBorderStyleSelector(
    BuildContext context,
    ThemeState theme,
    ThemeNotifier notifier,
  ) {
    final themeData = Theme.of(context);
    final scheme = themeData.colorScheme;
    final textTheme = themeData.textTheme;
    final currentStyle = theme.config.borderStyle;

    return Card(
      margin: EdgeInsets.zero,
      child: Column(
        children: AppBorderStyle.values.map((style) {
          final isSelected = currentStyle == style;
          final styleName = _getBorderStyleName(style);
          final foreground = AppSelectionStyle.foregroundColor(
            context,
            selected: isSelected,
            fallback: scheme.onSurface,
          );
          return Column(
            children: [
              if (style != AppBorderStyle.default_) const Divider(height: 1),
              AppSelectionStyle.wrapRow(
                context: context,
                selected: isSelected,
                child: Material(
                  type: MaterialType.transparency,
                  child: ListTile(
                    selected: isSelected,
                    title: Text(
                      styleName,
                      style: textTheme.bodyLarge?.copyWith(
                        color: foreground,
                        fontWeight: isSelected
                            ? AppTypography.weightSemiBold
                            : AppTypography.weightRegular,
                      ),
                    ),
                    subtitle: Text(
                      _getBorderStyleDescription(style),
                      style: textTheme.bodySmall?.copyWith(
                        color: isSelected
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                    leading: Container(
                      width: AppSpacing.xxxl,
                      height: AppSpacing.xxxl,
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                          color: isSelected ? scheme.primary : scheme.outline,
                          width: AppBorders.sideOf(context).width,
                        ),
                      ),
                    ),
                    onTap: () async {
                      await notifier.setBorderStyle(style);
                      if (!context.mounted) return;
                      AppDialogs.showSuccess(
                        '已设置为$styleName',
                        context: context,
                        duration: AppMotion.snackBar,
                      );
                    },
                  ),
                ),
              ),
            ],
          );
        }).toList(),
      ),
    );
  }

  Future<void> _showColorPicker(
    BuildContext context,
    String title,
    Color currentColor,
    ValueChanged<Color> onColorSelected,
  ) async {
    var selectedColor = currentColor;
    final confirmed = await AppSheet.showCustom<bool>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: '选择$title',
        content: ColorPicker(
          color: currentColor,
          onColorChanged: (color) => selectedColor = color,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(sheetContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(sheetContext).pop(true),
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      onColorSelected(selectedColor);
    }
  }

  IconData _getIconForMode(AppThemeMode mode) {
    switch (mode) {
      case AppThemeMode.system:
        return TablerIcons.brightness_auto;
      case AppThemeMode.light:
        return TablerIcons.sun;
      case AppThemeMode.dark:
        return TablerIcons.moon;
    }
  }

  String _getFontStyleName(AppFontStyle style) {
    switch (style) {
      case AppFontStyle.default_:
        return '默认';
      case AppFontStyle.compact:
        return '紧凑';
      case AppFontStyle.standard:
        return '标准';
      case AppFontStyle.spacious:
        return '宽松';
      case AppFontStyle.large:
        return '大号';
    }
  }

  String _getFontStyleDescription(AppFontStyle style) {
    switch (style) {
      case AppFontStyle.default_:
        return '使用设计令牌默认设置 (100%)';
      case AppFontStyle.compact:
        return '小字号，紧凑行高 (94%)';
      case AppFontStyle.standard:
        return '标准字号和行高 (100%)';
      case AppFontStyle.spacious:
        return '大字号，宽松行高 (108%)';
      case AppFontStyle.large:
        return '更大字号，适合无障碍 (118%)';
    }
  }

  double _getFontScale(AppFontStyle style) {
    switch (style) {
      case AppFontStyle.default_:
      case AppFontStyle.standard:
        return 1.0;
      case AppFontStyle.compact:
        return 0.94;
      case AppFontStyle.spacious:
        return 1.08;
      case AppFontStyle.large:
        return 1.18;
    }
  }

  String _getRadiusStyleName(AppRadiusStyle style) {
    switch (style) {
      case AppRadiusStyle.default_:
        return '默认';
      case AppRadiusStyle.square:
        return '方形';
      case AppRadiusStyle.slight:
        return '轻微圆角';
      case AppRadiusStyle.standard:
        return '标准圆角';
      case AppRadiusStyle.rounded:
        return '圆润';
      case AppRadiusStyle.circular:
        return '圆形';
    }
  }

  String _getRadiusStyleDescription(AppRadiusStyle style) {
    switch (style) {
      case AppRadiusStyle.default_:
        return '使用设计令牌默认设置';
      case AppRadiusStyle.square:
        return '无圆角 (0%)';
      case AppRadiusStyle.slight:
        return '小圆角 (65%)';
      case AppRadiusStyle.standard:
        return '标准圆角 (100%)';
      case AppRadiusStyle.rounded:
        return '大圆角 (135%)';
      case AppRadiusStyle.circular:
        return '最大圆角 (175%)';
    }
  }

  double _getRadiusScale(AppRadiusStyle style) {
    switch (style) {
      case AppRadiusStyle.default_:
      case AppRadiusStyle.standard:
        return 1.0;
      case AppRadiusStyle.square:
        return 0.0;
      case AppRadiusStyle.slight:
        return 0.65;
      case AppRadiusStyle.rounded:
        return 1.35;
      case AppRadiusStyle.circular:
        return 1.75;
    }
  }

  double _getRadiusPreview(AppRadiusStyle style) {
    // 预览块 40×40（半径上限 20）；以 AppRadius.sm(10) 为基准乘风格倍率，
    // circular 17.5 仍完整保留圆角差异。
    return AppRadius.sm * _getRadiusScale(style);
  }

  String _getBorderStyleName(AppBorderStyle style) {
    switch (style) {
      case AppBorderStyle.default_:
        return '默认';
      case AppBorderStyle.none:
        return '无边框';
      case AppBorderStyle.light:
        return '轻细';
      case AppBorderStyle.standard:
        return '标准';
      case AppBorderStyle.bold:
        return '粗犷';
    }
  }

  String _getBorderStyleDescription(AppBorderStyle style) {
    switch (style) {
      case AppBorderStyle.default_:
        return '使用设计令牌默认设置';
      case AppBorderStyle.none:
        return '无边框';
      case AppBorderStyle.light:
        return '细边框，低透明度 (0.5px, 30%)';
      case AppBorderStyle.standard:
        return '标准边框 (1px, 60%)';
      case AppBorderStyle.bold:
        return '粗边框，高透明度 (1.5px, 70%)';
    }
  }

  Widget _buildPreviewSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final statusColors = theme.statusColors;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: AppSpacing.cardPadding,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Sample card
            Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: AppSpacing.allMD,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('示例卡片', style: textTheme.titleLarge),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '这是一个示例卡片，用于预览当前主题的效果。',
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    Text('标题层级', style: textTheme.titleMedium),
                    Text('正文内容', style: textTheme.bodyMedium),
                    Text(
                      '辅助说明文字',
                      style: textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // Sample buttons（Wrap 避免窄屏/大字号溢出）
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                FilledButton(onPressed: () {}, child: const Text('主要按钮')),
                OutlinedButton(onPressed: () {}, child: const Text('次要按钮')),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.error,
                    foregroundColor: scheme.onError,
                  ),
                  onPressed: () {},
                  child: const Text('危险按钮'),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),

            // Input preview
            const TextField(
              readOnly: true,
              decoration: InputDecoration(
                labelText: '输入框预览',
                hintText: '查看主题填充、圆角与边框',
                prefixIcon: Icon(TablerIcons.search),
              ),
            ),
            const SizedBox(height: AppSpacing.md),

            // Chips / tags / status colors
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                Container(
                  padding: AppSpacing.horizontalSM_verticalXS,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: AppRadius.allCircle,
                  ),
                  child: Text(
                    '标签 Chip',
                    style: textTheme.labelMedium?.copyWith(
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                ),
                _buildStatusChip(
                  context,
                  icon: TablerIcons.circle_check_filled,
                  label: '成功',
                  color: statusColors.success,
                ),
                _buildStatusChip(
                  context,
                  icon: TablerIcons.alert_triangle_filled,
                  label: '警告',
                  color: statusColors.warning,
                ),
                _buildStatusChip(
                  context,
                  icon: TablerIcons.info_circle_filled,
                  label: '信息',
                  color: statusColors.info,
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),

            // Sample navigation bar
            Container(
              decoration: BoxDecoration(
                color: scheme.surfaceRaised,
                borderRadius: AppRadius.allCircle,
                border: AppBorders.all(context, color: scheme.borderLight),
              ),
              padding: AppSpacing.allMD,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceAround,
                children: [
                  _buildNavItem(
                    context,
                    icon: TablerIcons.home_filled,
                    label: '首页',
                    isSelected: true,
                  ),
                  _buildNavItem(
                    context,
                    icon: TablerIcons.compass,
                    label: '发现',
                    isSelected: false,
                  ),
                  _buildNavItem(
                    context,
                    icon: TablerIcons.user,
                    label: '我的',
                    isSelected: false,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusChip(
    BuildContext context, {
    required IconData icon,
    required String label,
    required Color color,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: AppSpacing.horizontalSM_verticalXS,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppRadius.allCircle,
        border: Border.all(
          color: color.withValues(alpha: 0.35),
          width: AppBorders.sideOf(context).width,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: AppTypography.iconSM, color: color),
          const SizedBox(width: AppSpacing.xs),
          Text(
            label,
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNavItem(
    BuildContext context, {
    required IconData icon,
    required String label,
    required bool isSelected,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final color = isSelected
        ? colorScheme.primary
        : colorScheme.onSurfaceVariant;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: AppTypography.iconLG, color: color),
        const SizedBox(height: AppSpacing.xs),
        Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: color,
            fontWeight: isSelected
                ? AppTypography.weightSemiBold
                : AppTypography.weightRegular,
          ),
        ),
      ],
    );
  }
}

/// Simple color picker widget（颜色来自 [AppColorPresets] 主题预设，色块响应 colorScheme）
class ColorPicker extends StatefulWidget {
  final Color color;
  final ValueChanged<Color> onColorChanged;

  const ColorPicker({
    super.key,
    required this.color,
    required this.onColorChanged,
  });

  @override
  State<ColorPicker> createState() => _ColorPickerState();
}

class _ColorPickerState extends State<ColorPicker> {
  late Color _selectedColor;

  @override
  void initState() {
    super.initState();
    _selectedColor = widget.color;
  }

  @override
  void didUpdateWidget(covariant ColorPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.color != widget.color) {
      _selectedColor = widget.color;
    }
  }

  String _colorToHex(Color color) {
    return '#${color.toARGB32().toRadixString(16).padLeft(8, '0').substring(2).toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    const presets = AppColorPresets.values;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 5,
            crossAxisSpacing: AppSpacing.sm,
            mainAxisSpacing: AppSpacing.sm,
          ),
          itemCount: presets.length,
          itemBuilder: (context, index) {
            final preset = presets[index];
            final color = preset.color;
            final isSelected = _selectedColor.toARGB32() == color.toARGB32();
            return Semantics(
              button: true,
              selected: isSelected,
              label: preset.name,
              child: GestureDetector(
                onTap: () {
                  setState(() => _selectedColor = color);
                  widget.onColorChanged(color);
                },
                child: isSelected
                    ? Container(
                        // 选中态：primary 外环 + surface 间隔 + 色块本体（不用对勾）
                        padding: const EdgeInsets.all(AppSpacing.xs),
                        decoration: BoxDecoration(
                          color: scheme.surface,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: scheme.primary,
                            width: AppSelectionStyle.indicatorWidth,
                          ),
                        ),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : Container(
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: scheme.outlineVariant.withValues(alpha: 0.3),
                          ),
                        ),
                      ),
              ),
            );
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        // Current color preview（色块 + 独立十六进制文本，不再硬编码黑白前景）
        Container(
          height: 48,
          decoration: BoxDecoration(
            color: _selectedColor,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          _colorToHex(_selectedColor),
          style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurface),
        ),
      ],
    );
  }
}
