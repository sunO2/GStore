// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';

import 'package:gstore/compent/banner_merge.dart';
import 'package:gstore/core/design/app_button.dart';
import 'package:gstore/core/design/app_card.dart';
import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_loading.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/router/module_route_guard.dart';
import 'package:gstore/core/rust/ModuleBootstrap.dart';
import 'package:gstore/core/rust/module_progress_ownership.dart';
import 'package:gstore/core/routers.dart';

/// 模块名 → 图标（与 [moduleInstallLabels] 对齐）。
const Map<String, IconData> _moduleIcons = <String, IconData>{
  'qr': TablerIcons.qrcode,
  'analyzer': TablerIcons.chart_dots,
  'repo': TablerIcons.source_code,
  'download': TablerIcons.download,
  'llm': TablerIcons.brain,
  'proxy': TablerIcons.shield_check,
  'perf': TablerIcons.gauge,
};

IconData _iconForModule(String module) =>
    _moduleIcons[module] ?? TablerIcons.puzzle;

/// 路由守卫的插件准备中转页。
///
/// 由全局 `redirect` 在目标路由所需原生模块未就绪时定向到这里。页面拿到
/// 一次性 handoff token 后：
/// 1. 调用 [ModuleBootstrap.prepareRouteModule] 依次确保模块安装 + 加载；
/// 2. 订阅 [ModuleBootstrap.states] 展示阶段与下载进度；
/// 3. 成功后 `pushReplacement` 回到原始目标路由并原样恢复 `extra`；
/// 4. 失败/拒绝时停留当前页展示错误与重试，用户可返回来源页。
class ModulePreparePage extends StatefulWidget {
  const ModulePreparePage({super.key, required this.token});

  /// `redirect` 写入 [ModuleRouteHandoff] 时返回的一次性 token。
  final String token;

  @override
  State<ModulePreparePage> createState() => _ModulePreparePageState();
}

class _ModulePreparePageState extends State<ModulePreparePage> {
  ModuleRouteHandoffEntry? _entry;
  StreamSubscription<List<ModuleBootstrapState>>? _statesSub;
  final Map<String, ModuleBootstrapState> _states =
      <String, ModuleBootstrapState>{};

  String? _currentModule;
  bool _preparing = false;
  bool _done = false;
  bool _declined = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    final entry = ModuleRouteHandoff.instance.take(widget.token);
    _entry = entry;
    if (entry == null) return;

    for (final module in entry.modules) {
      ModuleProgressOwnership.instance.begin(module);
      final cached = ModuleBootstrap.instance.stateOf(module);
      if (cached != null) _states[module] = cached;
    }

    _statesSub = ModuleBootstrap.instance.states.listen((states) {
      if (!mounted) return;
      final relevant = <String>{...entry.modules};
      final next = Map<String, ModuleBootstrapState>.from(_states);
      for (final state in states) {
        if (relevant.contains(state.module)) next[state.module] = state;
      }
      setState(() {
        _states
          ..clear()
          ..addAll(next);
      });
    });

    if (entry.modules.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _openTarget());
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _startPreparation());
    }
  }

  @override
  void dispose() {
    _statesSub?.cancel();
    final entry = _entry;
    if (entry != null) {
      for (final module in entry.modules) {
        ModuleProgressOwnership.instance.end(module);
      }
    }
    super.dispose();
  }

  Future<void> _startPreparation() async {
    final entry = _entry;
    if (entry == null || _preparing || _done || !mounted) return;

    setState(() {
      _preparing = true;
      _error = null;
      _declined = false;
    });

    try {
      for (final module in entry.modules) {
        if (!mounted) return;
        setState(() => _currentModule = module);
        await ModuleBootstrap.instance.prepareRouteModule(module);
      }
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _currentModule = null;
      });
      _openTarget();
    } on ModuleInstallDeclinedException catch (error) {
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _declined = true;
        _error = error;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _preparing = false;
        _error = error;
      });
    }
  }

  void _openTarget() {
    final entry = _entry;
    if (entry == null || _done || !mounted) return;
    _done = true;
    // 使用 pushReplacement 兼顾 push/go 两种进入方式：
    // * push 进入：来源页 → 中转页 → 目标页（返回回来源页）；
    // * go/冷启动：中转页为栈顶/首路由 → 目标页（返回退出或维持 go 语义）。
    context.pushReplacement(entry.targetLocation, extra: entry.extra);
  }

  void _leave() {
    final router = GoRouter.maybeOf(context);
    if (router != null && router.canPop()) {
      router.pop();
      return;
    }
    final routerForGo = router;
    if (routerForGo != null) {
      routerForGo.go(AppRoute.home);
      return;
    }
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final entry = _entry;

    return Scaffold(
      key: const Key('module_prepare_page'),
      appBar: AppBar(title: const Text('准备插件')),
      body: SafeArea(
        child: entry == null
            ? _buildInvalidToken(context, theme, scheme)
            : SingleChildScrollView(
                padding: AppSpacing.allXL,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Text(
                      '正在准备所需插件',
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: AppTypography.weightSemiBold,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '首次使用需要下载并加载插件，完成后会自动进入页面。',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xl),
                    for (final module in entry.modules) ...<Widget>[
                      _ModuleProgressCard(
                        module: module,
                        state: _states[module],
                        active: _preparing && _currentModule == module,
                        failed:
                            _error != null &&
                            !_declined &&
                            _currentModule == module,
                      ),
                      const SizedBox(height: AppSpacing.md),
                    ],
                    if (_error != null) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      _ErrorCard(
                        declined: _declined,
                        error: _error,
                        onRetry: _preparing ? null : _startPreparation,
                        onLeave: _leave,
                      ),
                    ] else if (_preparing) ...<Widget>[
                      const SizedBox(height: AppSpacing.xs),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          const AppLoading(size: AppLoadingSize.small),
                          const SizedBox(width: AppSpacing.sm),
                          Text(
                            '请保持网络连接，可返回后继续后台下载',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  Widget _buildInvalidToken(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              TablerIcons.alert_triangle,
              size: AppTypography.iconXXXL,
              color: scheme.error,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(
              '准备任务已失效',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '请返回上一页重新进入。',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.xl),
            AppButton(
              text: '返回',
              style: AppButtonStyle.secondary,
              onPressed: _leave,
            ),
          ],
        ),
      ),
    );
  }
}

class _ModuleProgressCard extends StatelessWidget {
  const _ModuleProgressCard({
    required this.module,
    required this.state,
    required this.active,
    required this.failed,
  });

  final String module;
  final ModuleBootstrapState? state;
  final bool active;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final phase = state?.phase ?? ModuleBootstrapPhase.absent;
    final progress = state?.progress;
    final label = moduleInstallLabel(module);
    final purpose = modulePurposeLabel(module);
    final sizeLabel = formatBytes(state?.sizeBytes);
    final ready = phase == ModuleBootstrapPhase.ready;

    final String stage;
    switch (phase) {
      case ModuleBootstrapPhase.downloading:
        stage = progress != null
            ? '正在下载 ${(progress * 100).clamp(0, 100).round()}%'
            : '正在下载…';
      case ModuleBootstrapPhase.initializing:
        stage = '正在加载模块…';
      case ModuleBootstrapPhase.ready:
        stage = '已就绪';
      case ModuleBootstrapPhase.failed:
        stage = '准备失败';
      case ModuleBootstrapPhase.absent:
        stage = active ? '正在检查本地模块…' : '等待准备';
    }

    final detailParts = <String>[
      if (purpose != null) purpose,
      if (sizeLabel != null) '约 $sizeLabel · 仅需一次',
    ];

    return AppCard(
      padding: AppSpacing.allLG,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                padding: AppSpacing.allMD,
                decoration: BoxDecoration(
                  color: ready
                      ? scheme.primaryContainer
                      : scheme.surfaceRaised,
                  borderRadius: AppRadius.allMD,
                ),
                child: Icon(
                  failed ? TablerIcons.alert_triangle : _iconForModule(module),
                  size: AppTypography.iconXL,
                  color: failed
                      ? scheme.error
                      : ready
                      ? scheme.onPrimaryContainer
                      : scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      label,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: AppTypography.weightSemiBold,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      stage,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: failed
                            ? scheme.error
                            : ready
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              if (ready)
                Icon(
                  TablerIcons.circle_check_filled,
                  size: AppTypography.iconXL,
                  color: scheme.primary,
                )
              else if (active)
                const AppLoading(size: AppLoadingSize.small),
            ],
          ),
          if (detailParts.isNotEmpty) ...<Widget>[
            const SizedBox(height: AppSpacing.sm),
            Text(
              detailParts.join(' · '),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
          if (!ready && phase != ModuleBootstrapPhase.failed) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            ClipRRect(
              borderRadius: AppRadius.allXS,
              child: LinearProgressIndicator(
                key: Key('module_progress_$module'),
                value: phase == ModuleBootstrapPhase.downloading
                    ? progress
                    : null,
                minHeight: AppSpacing.xs,
                color: scheme.primary,
                backgroundColor: scheme.onSurface.withValues(alpha: 0.12),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ErrorCard extends StatelessWidget {
  const _ErrorCard({
    required this.declined,
    required this.error,
    required this.onRetry,
    required this.onLeave,
  });

  final bool declined;
  final Object? error;
  final VoidCallback? onRetry;
  final VoidCallback onLeave;

  String _message() {
    if (declined) return '已取消下载该插件。';
    final raw = error?.toString().trim();
    if (raw == null || raw.isEmpty) return '插件准备失败，请稍后重试。';
    return raw;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: AppSpacing.allLG,
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: AppRadius.allLG,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(
                declined
                    ? TablerIcons.circle_minus
                    : TablerIcons.alert_triangle,
                size: AppTypography.iconLG,
                color: scheme.onErrorContainer,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  _message(),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: <Widget>[
              AppButton(
                text: '返回',
                style: AppButtonStyle.secondary,
                onPressed: onLeave,
              ),
              const SizedBox(width: AppSpacing.sm),
              AppButton(text: declined ? '重新下载' : '重试', onPressed: onRetry),
            ],
          ),
        ],
      ),
    );
  }
}
