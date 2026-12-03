import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:gstore/core/agent/agent_cookie_policy.dart';
import 'package:gstore/core/agent/agent_cookie_settings.dart';
import 'package:gstore/core/agent/genkit_read_only_shadow.dart';
import 'package:gstore/core/agent/openai_model_catalog.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/rust/ModuleLoader.dart';
import 'package:gstore/core/websearch/web_search_config.dart';
import 'package:gstore/page/agent/agent_cookie_audit_page.dart';
import 'package:gstore/page/agent/agent_bridge_page.dart';
import 'package:gstore/page/agent/agent_tool_overview.dart';
import 'package:gstore/page/agent/a2ui_lab_page.dart';
import 'package:gstore/page/agent/agent_webview_debug_page.dart';
import 'package:gstore/page/agent/web_search_settings_sheet.dart';

enum _SettingsTab { models, tools }

/// Agent 设置页
///
/// 顶部用分段胶囊切换两个子页面：
/// - 模型：模型列表与回合记录；
/// - 工具：联网检索、文件工作区、WebView 调试、MCP 服务器。
class AgentSettingsPage extends StatefulWidget {
  const AgentSettingsPage({super.key});

  @override
  State<AgentSettingsPage> createState() => _AgentSettingsPageState();
}

class _AgentSettingsPageState extends State<AgentSettingsPage> {
  AgentModelStore? _store;
  bool _loading = true;
  _SettingsTab _tab = _SettingsTab.models;

  /// 两个子页面左右滑动切换。
  late final PageController _pageController;

  /// 联网检索配置（用于卡片副标题）
  WebSearchConfig? _webSearchConfig;

  /// 是否允许 AI 访问文件工作区（用于卡片开关）
  bool _fileAccessEnabled = false;

  /// httpRequest 携带 WebView 登录 Cookie 的模式（关闭 / 同站点）
  AgentCookieMode _cookieMode = AgentCookieMode.sameSite;

  /// 已授权（跨站也允许带 Cookie）的域名列表
  Set<String> _allowedCookieDomains = <String>{};

  /// 本地推理模块是否可用（APK 内置或已下载）；不可用则不显示入口
  late final Future<bool> _llmAvailable =
      RustModuleLoader.instance.isAvailable('llm');

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: _tab.index);
    _load();
  }

  Future<void> _load() async {
    final store = await AgentModelStore.load();
    if (_store != store) {
      _store?.removeListener(_onStoreChanged);
    }
    store.addListener(_onStoreChanged);
    final webSearchConfig = await WebSearchConfig.load();
    final service = ModuleManager.instance.get<AgentService>();
    final fileAccessEnabled = service?.fileAccessEnabled.value ??
        await AgentFileSettings.loadEnabled();
    final cookieMode = await AgentCookieSettings.loadMode();
    final allowedCookieDomains = await AgentCookieSettings.loadAllowedDomains();
    if (mounted) {
      setState(() {
        _store = store;
        _webSearchConfig = webSearchConfig;
        _fileAccessEnabled = fileAccessEnabled;
        _cookieMode = cookieMode;
        _allowedCookieDomains = allowedCookieDomains;
        _loading = false;
      });
    }
  }

  Future<void> _toggleFileAccess(bool enabled) async {
    final service = ModuleManager.instance.get<AgentService>();
    if (service != null) {
      await service.setFileAccessEnabled(enabled);
    } else {
      await AgentFileSettings.saveEnabled(enabled);
    }
    if (mounted) setState(() => _fileAccessEnabled = enabled);
  }

  /// 切换 Cookie 发送模式（关闭 / 同站点 / 仅白名单）。
  Future<void> _setCookieMode(AgentCookieMode mode) async {
    if (mode == _cookieMode) return;
    await AgentCookieSettings.saveMode(mode);
    if (mounted) setState(() => _cookieMode = mode);
  }

  /// 当前模式的一句话说明（卡片副标题）。
  String get _cookieModeDescription {
    return switch (_cookieMode) {
      AgentCookieMode.off => '已关闭：httpRequest 不读取/写入 WebView Cookie',
      AgentCookieMode.sameSite => '同站点（含子域）自动携带；跨站首次会先询问',
      AgentCookieMode.allowlist => '仅已授权域名携带；其他站点首次会先询问',
    };
  }

  /// 打开凭证边界审计（只读日志，不涉及 Cookie 值）。
  void _openCookieAudit() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const AgentCookieAuditPage(),
      ),
    );
  }

  /// 添加授权域名（统一底部弹层输入）。
  Future<void> _addAllowedCookieDomain() async {
    final domain = await AppSheet.showCustom<String>(
      context: context,
      builder: (_) => const _CookieDomainSheet(),
    );
    if (domain == null || !mounted) return;
    await AgentCookieSettings.addAllowedDomain(domain);
    final domains = await AgentCookieSettings.loadAllowedDomains();
    if (mounted) setState(() => _allowedCookieDomains = domains);
  }

  /// 移除授权域名（下次跨站请求重新询问）。
  Future<void> _removeAllowedCookieDomain(String domain) async {
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '移除授权域名？',
      message: '移除后 $domain 的跨站请求需要重新确认才会携带登录 Cookie。',
      confirmText: '移除',
      isDangerous: true,
    );
    if (confirmed != true || !mounted) return;
    await AgentCookieSettings.removeAllowedDomain(domain);
    final domains = await AgentCookieSettings.loadAllowedDomains();
    if (mounted) setState(() => _allowedCookieDomains = domains);
  }

  Future<void> _openWebSearchSettings() async {
    final config = _webSearchConfig ?? await WebSearchConfig.load();
    if (!mounted) return;
    final updated = await WebSearchSettingsSheet.show(context, config: config);
    if (updated != null && mounted) {
      setState(() => _webSearchConfig = updated);
    }
  }

  /// 共享 store 变化 → 刷新页面（新增/编辑/删除/外部恢复都能同步）
  void _onStoreChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store?.removeListener(_onStoreChanged);
    _pageController.dispose();
    super.dispose();
  }

  /// 选择模型并立即生效（AgentService 监听 store 变化后自动重配）
  Future<void> _selectModel(AgentModel model) async {
    await _store!.select(model.id);
    if (mounted) setState(() {});
  }

  /// 打开添加/编辑对话框
  Future<void> _openModelDialog([AgentModel? existing]) async {
    final result = await ModelEditSheet.show(
      context,
      store: _store!,
      existing: existing,
    );

    if (result != null && mounted) {
      setState(() {});
    }
  }

  /// 删除模型
  Future<void> _deleteModel(AgentModel model) async {
    await _store!.remove(model.id);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('AI 设置'),
        actions: [
          // 与主题切换同款的分段式开关胶囊
          Center(
            child: AppSegmentedButton<_SettingsTab>(
              value: _tab,
              enabled: !_loading,
              density: AppSegmentedButton.mediumDensity,
              segments: const [
                AppSegment(
                  value: _SettingsTab.models,
                  label: '模型',
                  icon: TablerIcons.brain,
                  key: Key('agent-settings-tab-models'),
                ),
                AppSegment(
                  value: _SettingsTab.tools,
                  label: '工具',
                  icon: TablerIcons.tool,
                  key: Key('agent-settings-tab-tools'),
                ),
              ],
              onChanged: _goToTab,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
      ),
      floatingActionButton: _loading || _tab != _SettingsTab.models
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openModelDialog(),
              icon: const Icon(TablerIcons.plus),
              label: const Text('添加模型'),
            ),
      body: _buildBody(context),
    );
  }

  /// 分段胶囊切换：同时驱动 PageView 动画。
  void _goToTab(_SettingsTab tab) {
    if (tab == _tab) return;
    setState(() => _tab = tab);
    _pageController.animateToPage(
      tab.index,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: AppLoading(size: AppLoadingSize.medium));
    }
    return PageView(
      controller: _pageController,
      onPageChanged: (index) {
        final tab = _SettingsTab.values[index];
        if (tab != _tab) setState(() => _tab = tab);
      },
      children: [
        _buildModelsBody(context),
        _buildToolsBody(context),
      ],
    );
  }

  Widget _buildModelsBody(BuildContext context) {
    // Agent 模块未启用：模型选择区显示未启用文案（禁用编辑）
    if (ModuleManager.instance.get<AgentService>() == null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              TablerIcons.robot,
              size: AppTypography.iconXXXL,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Agent 模块未启用',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '请在模块管理中启用 Agent 助手后配置模型',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
          ],
        ),
      );
    }

    final store = _store!;

    if (store.models.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(
              TablerIcons.brain,
              size: AppTypography.iconXXXL,
              color: AppColors.grey400,
            ),
            const SizedBox(height: AppSpacing.lg),
            Text('还没有配置模型', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              '点击右下角"添加模型"按钮开始配置',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: AppColors.textSecondary,
                  ),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: AppSpacing.allLG,
      children: [
        // 使用提示
        Padding(
          padding: AppSpacing.onlyBottomMD,
          child: Text(
            '选择要使用的模型，当前共 ${store.models.length} 个',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
          ),
        ),

        // 模型列表
        ...store.models.map((model) {
          final isSelected = store.selectedId == model.id;
          return _buildModelTile(context, model, isSelected);
        }),

        const SizedBox(height: AppSpacing.xl),

        // 本地模型入口（仅当 llm 模块内置或已下载时显示）
        FutureBuilder<bool>(
          future: _llmAvailable,
          builder: (context, snap) {
            if (snap.data != true) return const SizedBox.shrink();
            return Card(
              elevation: 0,
              margin: const EdgeInsets.only(bottom: AppSpacing.md),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.md),
                side: BorderSide(
                  color: Theme.of(context)
                      .colorScheme
                      .outlineVariant
                      .withValues(alpha: 0.5),
                ),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: ListTile(
                  onTap: () => context.push(AppRoute.localLlm),
                  leading: CircleAvatar(
                    backgroundColor:
                        Theme.of(context).colorScheme.primaryContainer,
                    child: Icon(
                      TablerIcons.cpu_2,
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                  title: const Text('本地模型'),
                  subtitle: const Text('下载或管理本地推理模型'),
                  trailing: const Icon(TablerIcons.chevron_right),
                ),
              ),
            );
          },
        ),

        // 回合记录（P3-1 可观测性）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => context.push(AppRoute.agentConversations),
              leading: CircleAvatar(
                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                child: Icon(
                  TablerIcons.messages,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
              ),
              title: const Text('会话中心'),
              subtitle: const Text('跨模块查看完整会话、搜索与追踪'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => context.push(AppRoute.agentTraces),
              leading: CircleAvatar(
                backgroundColor:
                    Theme.of(context).colorScheme.tertiaryContainer,
                child: Icon(
                  TablerIcons.activity,
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
              ),
              title: const Text('回合记录'),
              subtitle: const Text('查看每轮耗时、token 与工具调用（诊断用）'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        if (genkitReadOnlyShadowEnabled)
          Card(
            elevation: 0,
            margin: const EdgeInsets.only(bottom: AppSpacing.md),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
              side: BorderSide(
                color: Theme.of(context)
                    .colorScheme
                    .outlineVariant
                    .withValues(alpha: 0.5),
              ),
            ),
            child: Material(
              type: MaterialType.transparency,
              child: ListTile(
                onTap: () => context.push(AppRoute.agentShadowCompare),
                leading: CircleAvatar(
                  backgroundColor:
                      Theme.of(context).colorScheme.secondaryContainer,
                  child: Icon(
                    TablerIcons.scale,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
                title: const Text('Genkit 对比实验'),
                subtitle: const Text('同一问题对比现有 Loop 与 defineCustomAgent'),
                trailing: const Icon(TablerIcons.chevron_right),
              ),
            ),
          ),

        // 清除全部
        TextButton.icon(
          onPressed: () async {
            await _store!.clearAll();
            if (mounted) setState(() {});
          },
          icon: const Icon(TablerIcons.trash_x),
          label: const Text('清除所有模型'),
          style: TextButton.styleFrom(foregroundColor: AppColors.error),
        ),
      ],
    );
  }

  Widget _buildToolsBody(BuildContext context) {
    return ListView(
      padding: AppSpacing.allLG,
      children: [
        Padding(
          padding: AppSpacing.onlyBottomMD,
          child: Text(
            '管理 AI 可用的外部能力与调试入口。',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: AppColors.textSecondary,
                ),
          ),
        ),
        // 联网检索（P3-7）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: _openWebSearchSettings,
              leading: CircleAvatar(
                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                child: Icon(
                  TablerIcons.world,
                  color: Theme.of(context).colorScheme.onPrimaryContainer,
                ),
              ),
              title: const Text('联网检索'),
              subtitle: Text(
                _webSearchConfig == null
                    ? 'Tavily 搜索与网页抓取'
                    : (_webSearchConfig!.enabled
                        ? (_webSearchConfig!.isKeyless
                            ? 'Tavily keyless（免费，有限速）'
                            : 'Tavily API Key 已配置')
                        : '已关闭'),
              ),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        // 文件工作区
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Column(
            children: [
              Material(
                type: MaterialType.transparency,
                child: ListTile(
                  onTap: () => context.push(AppRoute.agentWorkspace),
                  leading: CircleAvatar(
                    backgroundColor:
                        Theme.of(context).colorScheme.primaryContainer,
                    child: Icon(
                      TablerIcons.folder,
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                    ),
                  ),
                  title: const Text('文件工作区'),
                  subtitle: const Text('查看 AI 工作区文件与最近操作记录'),
                  trailing: const Icon(TablerIcons.chevron_right),
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                value: _fileAccessEnabled,
                onChanged: _toggleFileAccess,
                secondary: Icon(
                  TablerIcons.shield_lock,
                  color: _fileAccessEnabled
                      ? AppColors.warning
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
                title: const Text('允许 AI 读写文件'),
                subtitle: Text(
                  _fileAccessEnabled
                      ? '仅访问应用内工作区；写入/创建会逐次确认'
                      : '默认关闭，文件工具不会下发给模型',
                ),
              ),
            ],
          ),
        ),

        // WebView 调试（登录/验证码）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AgentWebViewDebugPage(),
                ),
              ),
              leading: CircleAvatar(
                backgroundColor:
                    Theme.of(context).colorScheme.tertiaryContainer,
                child: Icon(
                  TablerIcons.world,
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
              ),
              title: const Text('WebView 调试'),
              subtitle: const Text('可视化打开网页/登录；与 AI 的 webView 共用 Cookie'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        // A2UI 实验室（生成式界面 PoC）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const A2uiLabPage(),
                ),
              ),
              leading: CircleAvatar(
                backgroundColor:
                    Theme.of(context).colorScheme.secondaryContainer,
                child: Icon(
                  TablerIcons.flask,
                  color: Theme.of(context).colorScheme.onSecondaryContainer,
                ),
              ),
              title: const Text('A2UI 实验室'),
              subtitle: const Text('用 A2UI 协议渲染生成式卡片 / 表单（实验）'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        // MCP 服务器（外部工具接入）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => context.push(AppRoute.agentMcp),
              leading: CircleAvatar(
                backgroundColor:
                    Theme.of(context).colorScheme.secondaryContainer,
                child: Icon(
                  TablerIcons.plug_connected,
                  color: Theme.of(context).colorScheme.onSecondaryContainer,
                ),
              ),
              title: const Text('MCP 服务器'),
              subtitle: const Text('接入外部 MCP 工具（远程 Streamable HTTP）'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        // 开放接口（App 内 Agent Bridge）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const AgentBridgePage(),
                ),
              ),
              leading: CircleAvatar(
                backgroundColor:
                    Theme.of(context).colorScheme.tertiaryContainer,
                child: Icon(
                  TablerIcons.plug_connected,
                  color: Theme.of(context).colorScheme.onTertiaryContainer,
                ),
              ),
              title: const Text('开放接口'),
              subtitle: const Text('通过本机 HTTP 端口调用 AI 助手（默认关闭）'),
              trailing: const Icon(TablerIcons.chevron_right),
            ),
          ),
        ),

        // httpRequest 是否复用 WebView 登录态 + 域名授权（三态）
        Card(
          elevation: 0,
          margin: const EdgeInsets.only(bottom: AppSpacing.md),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
            side: BorderSide(
              color: Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
            ),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: _cookieMode != AgentCookieMode.off
                        ? Theme.of(context).colorScheme.primaryContainer
                        : Theme.of(context).colorScheme.surfaceContainerHighest,
                    child: Icon(
                      _cookieMode != AgentCookieMode.off
                          ? TablerIcons.cookie
                          : TablerIcons.cookie_off,
                      color: _cookieMode != AgentCookieMode.off
                          ? Theme.of(context).colorScheme.onPrimaryContainer
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  title: const Text('httpRequest 同站点登录态'),
                  subtitle: Text(_cookieModeDescription),
                ),
                Padding(
                  padding: AppSpacing.onlyHorizontalXL +
                      const EdgeInsets.only(bottom: AppSpacing.md),
                  child: SegmentedButton<AgentCookieMode>(
                    segments: const [
                      ButtonSegment(
                        value: AgentCookieMode.off,
                        label: Text('关闭'),
                      ),
                      ButtonSegment(
                        value: AgentCookieMode.sameSite,
                        label: Text('同站点'),
                      ),
                      ButtonSegment(
                        value: AgentCookieMode.allowlist,
                        label: Text('仅白名单'),
                      ),
                    ],
                    selected: {_cookieMode},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) {
                      if (selection.isNotEmpty) {
                        _setCookieMode(selection.first);
                      }
                    },
                  ),
                ),
                if (_cookieMode != AgentCookieMode.off) ...[
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(TablerIcons.shield_check),
                    title: const Text('已授权域名'),
                    subtitle: Text(
                      _allowedCookieDomains.isEmpty
                          ? (_cookieMode == AgentCookieMode.allowlist
                              ? '暂无授权域名：所有站点都会先询问'
                              : '暂无。跨站请求首次确认后可加入这里')
                          : (_cookieMode == AgentCookieMode.allowlist
                              ? '${_allowedCookieDomains.length} 个域名可携带登录 Cookie；'
                                  '其余站点首次会先询问'
                              : '${_allowedCookieDomains.length} 个域名可跨站携带登录 Cookie'),
                    ),
                    trailing: TextButton.icon(
                      onPressed: _addAllowedCookieDomain,
                      icon: const Icon(TablerIcons.plus, size: 18),
                      label: const Text('添加'),
                    ),
                  ),
                  for (final domain in (_allowedCookieDomains.toList()..sort()))
                    ListTile(
                      dense: true,
                      contentPadding: AppSpacing.onlyHorizontalXL,
                      leading: const Icon(TablerIcons.world, size: 20),
                      title: Text(domain),
                      trailing: IconButton(
                        tooltip: '移除授权',
                        icon: const Icon(TablerIcons.trash, size: 20),
                        color: Theme.of(context).colorScheme.error,
                        onPressed: () => _removeAllowedCookieDomain(domain),
                      ),
                    ),
                  Padding(
                    padding: AppSpacing.onlyHorizontalXL +
                        const EdgeInsets.only(bottom: AppSpacing.md),
                    child: Text(
                      '主助手没有页面上下文时默认不带 Cookie；跨站请求需要授权。'
                      '授权只记录域名，不保存任何 Cookie 值。',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                ],
                const Divider(height: 1),
                ListTile(
                  onTap: _openCookieAudit,
                  leading: Icon(
                    TablerIcons.shield_lock,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  title: const Text('查看凭证边界审计'),
                  subtitle: const Text('只记录域名与判定，不保存 Cookie 值'),
                  trailing: const Icon(TablerIcons.chevron_right),
                ),
              ],
            ),
          ),
        ),

        // 当前模型可用的全部工具与说明（内置 + 已注册 MCP）
        const SizedBox(height: AppSpacing.sm),
        const AgentToolOverview(),
      ],
    );
  }

  Widget _buildModelTile(
      BuildContext context, AgentModel model, bool isSelected) {
    final providerLabel =
        model.provider == AgentLlmProvider.google ? 'Gemini' : 'OpenAI 兼容';

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: isSelected
              ? Theme.of(context).colorScheme.primary
              : Theme.of(context)
                  .colorScheme
                  .outlineVariant
                  .withValues(alpha: 0.5),
          width: isSelected ? 2 : 1,
        ),
      ),
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      child: ListTile(
        onTap: () => _selectModel(model),
        leading: CircleAvatar(
          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
          child: Icon(
            model.provider == AgentLlmProvider.google
                ? TablerIcons.sparkles
                : TablerIcons.cloud,
            size: AppTypography.iconMD,
            color: Theme.of(context).colorScheme.primary,
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                model.displayName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      fontWeight: AppTypography.weightSemiBold,
                    ),
              ),
            ),
            if (isSelected)
              Container(
                padding: AppSpacing.horizontalXS_verticalXS,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Text(
                  '使用中',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onPrimary,
                      ),
                ),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${model.effectiveModel} · $providerLabel',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            if (model.provider == AgentLlmProvider.openai &&
                model.baseUrl.isNotEmpty)
              Text(
                model.baseUrl,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: AppColors.textSecondary,
                    ),
              ),
          ],
        ),
        isThreeLine: model.provider == AgentLlmProvider.openai &&
            model.baseUrl.isNotEmpty,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(TablerIcons.pencil, size: AppTypography.iconSM),
              tooltip: '编辑',
              onPressed: () => _openModelDialog(model),
            ),
            IconButton(
              icon: const Icon(TablerIcons.trash, size: AppTypography.iconSM),
              tooltip: '删除',
              onPressed: () => _deleteModel(model),
            ),
          ],
        ),
      ),
    );
  }
}

/// 添加/编辑模型的底部弹出表单
///
/// 走应用统一弹层骨架 [AppSheetScaffold]（拖拽条 + 标题 + 限高可滚动内容 +
/// 固定底部操作区），与「添加 F-Droid 源」等表单同一套设计；
/// 关闭用 `Navigator.pop(result)` 返回保存后的模型。
class ModelEditSheet extends StatefulWidget {
  final AgentModelStore store;
  final AgentModel? existing;

  /// 拉取模型列表的实现（默认走真实接口，测试可注入假实现）
  final Future<List<String>> Function({
    required String baseUrl,
    required String apiKey,
  })? fetchModels;

  const ModelEditSheet({
    super.key,
    required this.store,
    this.existing,
    this.fetchModels,
  });

  /// 弹出表单（统一底部弹层）；返回保存后的模型，取消返回 null
  static Future<AgentModel?> show(
    BuildContext context, {
    required AgentModelStore store,
    AgentModel? existing,
  }) {
    return AppSheet.showCustom<AgentModel>(
      context: context,
      builder: (_) => ModelEditSheet(store: store, existing: existing),
    );
  }

  @override
  State<ModelEditSheet> createState() => ModelEditSheetState();
}

class ModelEditSheetState extends State<ModelEditSheet> {
  late AgentLlmProvider _provider;
  late final TextEditingController _nameController;
  late final TextEditingController _apiKeyController;
  late final TextEditingController _modelController;
  late final TextEditingController _baseUrlController;
  late final TextEditingController _contextWindowController;
  late bool _toolsEnabled;
  late bool _showReasoning;

  /// 内置常用模型（接口不支持 /models 时的兜底预设）
  static const List<String> _presetModels = [
    'gpt-4o-mini',
    'gpt-4o',
    'deepseek-chat',
    'qwen-plus',
    'glm-4-flash',
  ];

  /// 正在拉取模型列表（按钮转圈并禁用，防连点）
  bool _loadingModels = false;

  /// 全部已缓存的模型列表（key = baseUrl，空串按默认地址归并）
  Map<String, List<String>> _catalogCache = {};

  /// 当前 Base URL 对应的可用模型；null 表示无缓存 → 显示内置预设
  List<String>? _fetchedModels;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _provider = existing?.provider ?? AgentLlmProvider.openai;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _apiKeyController = TextEditingController(text: existing?.apiKey ?? '');
    _modelController = TextEditingController(text: existing?.model ?? '');
    _baseUrlController = TextEditingController(text: existing?.baseUrl ?? '');
    _contextWindowController = TextEditingController(
      text: (existing?.contextWindow ?? 0) > 0
          ? existing!.contextWindow.toString()
          : '',
    );
    _toolsEnabled = existing?.toolsEnabled ?? true;
    _showReasoning = existing?.showReasoning ?? true;
    // Base URL 改变后要换成该端点的缓存列表（否则会显示上一个端点的模型）
    _baseUrlController.addListener(_onBaseUrlChanged);
    _loadCachedModels();
  }

  @override
  void dispose() {
    _baseUrlController.removeListener(_onBaseUrlChanged);
    _nameController.dispose();
    _apiKeyController.dispose();
    _modelController.dispose();
    _baseUrlController.dispose();
    _contextWindowController.dispose();
    super.dispose();
  }

  /// 载入已缓存的模型列表；下次打开表单可直接用缓存替换预设
  Future<void> _loadCachedModels() async {
    final cache = await loadModelCatalogCache();
    if (!mounted) return;
    setState(() {
      _catalogCache = cache;
      _applyCatalog();
    });
  }

  void _onBaseUrlChanged() {
    if (!mounted) return;
    setState(_applyCatalog);
  }

  /// 按当前 Base URL 选出要展示的模型列表（无缓存 → null，回落到内置预设）
  void _applyCatalog() {
    final cached =
        _catalogCache[modelCatalogKey(_baseUrlController.text.trim())];
    _fetchedModels = (cached == null || cached.isEmpty) ? null : cached;
  }

  /// 切换 provider 时更新默认提示
  String get _modelHint {
    return _provider == AgentLlmProvider.google
        ? 'gemini-2.0-flash'
        : 'gpt-4o-mini';
  }

  String get _baseUrlHint {
    return _provider == AgentLlmProvider.google
        ? 'Gemini 官方接口（留空）'
        : 'https://api.openai.com/v1';
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: widget.existing == null ? '添加模型' : '编辑模型',
      contentPadding: AppSpacing.onlyHorizontalXL,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 服务商
          Text('服务商', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          SegmentedButton<AgentLlmProvider>(
            segments: const [
              ButtonSegment(
                value: AgentLlmProvider.google,
                label: Text('Google Gemini'),
                icon: Icon(TablerIcons.sparkles),
              ),
              ButtonSegment(
                value: AgentLlmProvider.openai,
                label: Text('OpenAI 兼容'),
                icon: Icon(TablerIcons.cloud),
              ),
            ],
            selected: {_provider},
            onSelectionChanged: (selection) {
              setState(() => _provider = selection.first);
            },
          ),
          const SizedBox(height: AppSpacing.lg),

          // 显示名称（可选）
          TextField(
            controller: _nameController,
            decoration: const InputDecoration(
              labelText: '显示名称（可选）',
              hintText: '例如：Gemini Flash / DeepSeek',
              border: OutlineInputBorder(),
              prefixIcon: Icon(TablerIcons.id_badge),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // API Key
          TextField(
            controller: _apiKeyController,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'API Key',
              border: OutlineInputBorder(),
              prefixIcon: Icon(TablerIcons.key),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // Base URL（先填地址，再据此拉取/选择模型）
          TextField(
            controller: _baseUrlController,
            decoration: InputDecoration(
              labelText: 'Base URL',
              hintText: _baseUrlHint,
              helperText: _provider == AgentLlmProvider.openai
                  ? '填写 OpenAI 兼容服务的接口地址'
                  : null,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(TablerIcons.link),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // 模型名称（OpenAI 兼容：右侧刷新按钮拉取 /models 列表后选择）
          TextField(
            controller: _modelController,
            decoration: InputDecoration(
              labelText: '模型名称',
              hintText: _modelHint,
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(TablerIcons.brain),
              suffixIcon: _provider == AgentLlmProvider.openai
                  ? IconButton(
                      tooltip: '拉取可用模型列表',
                      onPressed: _loadingModels ? null : _refreshModels,
                      icon: _loadingModels
                          ? const AppLoading(size: AppLoadingSize.small)
                          : const Icon(TablerIcons.refresh),
                    )
                  : null,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),

          // 模型候选：拉取成功后整块替换为接口返回的列表，用户点选即回填；
          // 未拉取（或接口不支持 /models）时显示内置常用模型
          if (_provider == AgentLlmProvider.openai) ...[
            Text(
              _fetchedModels == null
                  ? '常用模型'
                  : '可用模型（接口返回 ${_fetchedModels!.length} 个）',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
            ),
            const SizedBox(height: AppSpacing.xs),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              children: [
                for (final m in _fetchedModels ?? _presetModels)
                  ActionChip(
                    label: Text(m),
                    onPressed: () {
                      setState(() => _modelController.text = m);
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.md),

          // 上下文窗口：只影响提示裁剪预算（P3-2），留空 = 自动
          TextField(
            controller: _contextWindowController,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: '上下文窗口（tokens）',
              hintText: '例如 128000，留空 = 自动',
              helperText: '只用于估算提示预算；按 60% 作为提示上限，其余留给输出',
              border: OutlineInputBorder(),
              prefixIcon: Icon(TablerIcons.window_maximize),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // 工具调用开关：本地小模型 tool calling 不可靠，可关闭走纯问答降级
          // （ListTile 需自带 Material：骨架的 DecoratedBox 背景会遮住 ink）
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _toolsEnabled,
              onChanged: (v) => setState(() => _toolsEnabled = v),
              title: const Text('启用工具调用'),
              subtitle: const Text('关闭后模型只做问答（本地小模型建议关闭）'),
            ),
          ),
          const SizedBox(height: AppSpacing.md),

          // 思考过程开关：展示模型 reasoning / think 内容（Gemini 思考、内联 think 标签）
          Material(
            type: MaterialType.transparency,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _showReasoning,
              onChanged: (v) => setState(() => _showReasoning = v),
              title: const Text('显示思考过程'),
              subtitle: const Text('在对话中展示模型的推理内容（可折叠）'),
            ),
          ),
        ],
      ),
      // 操作区固定在底部，不随内容滚动（统一弹层规范）
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }

  /// 拉取 OpenAI 兼容服务的可用模型列表（GET `{baseUrl}/models`）。
  ///
  /// 成功后**直接替换掉预设模型 chips**（不弹二级选择弹层）并写入缓存，
  /// 下次编辑同一端点时打开表单即用缓存的列表替换预设。
  Future<void> _refreshModels() async {
    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      AppDialogs.showError('请先填写 API Key');
      return;
    }
    final baseUrl = _baseUrlController.text.trim();
    setState(() => _loadingModels = true);
    try {
      final fetch = widget.fetchModels ?? fetchOpenAiModelIds;
      final ids = await fetch(baseUrl: baseUrl, apiKey: apiKey);
      if (!mounted) return;
      if (ids.isEmpty) {
        AppDialogs.showWarning('接口未返回任何模型，请检查 Base URL');
        return;
      }
      setState(() {
        _catalogCache = {
          ..._catalogCache,
          modelCatalogKey(baseUrl): ids,
        };
        _applyCatalog();
      });
      // 落库（失败只记日志，不影响本次选择）
      await cacheModelIds(baseUrl, ids);
    } catch (e) {
      if (mounted) AppDialogs.showError('拉取模型列表失败：$e');
    } finally {
      if (mounted) {
        setState(() => _loadingModels = false);
      }
    }
  }

  Future<void> _save() async {
    final apiKey = _apiKeyController.text.trim();
    if (apiKey.isEmpty) {
      AppDialogs.showError('请填写 API Key');
      return;
    }

    final existing = widget.existing;
    final rawWindow = int.tryParse(_contextWindowController.text.trim()) ?? 0;
    final contextWindow = rawWindow < 0 ? 0 : rawWindow;
    final model = AgentModel(
      id: existing?.id ?? generateModelId(),
      name: _nameController.text.trim(),
      provider: _provider,
      apiKey: apiKey,
      model: _modelController.text.trim(),
      baseUrl: _baseUrlController.text.trim(),
      toolsEnabled: _toolsEnabled,
      showReasoning: _showReasoning,
      contextWindow: contextWindow,
    );

    if (existing != null) {
      await widget.store.update(model);
    } else {
      await widget.store.add(model);
    }

    if (mounted) {
      Navigator.pop(context, model);
    }
  }
}

/// 添加「已授权域名」的底部弹层表单。
///
/// 只接受域名（可带 scheme / 端口 / `www.`），保存前统一规范化；返回规范化后的
/// 域名，取消返回 null。
class _CookieDomainSheet extends StatefulWidget {
  const _CookieDomainSheet();

  @override
  State<_CookieDomainSheet> createState() => _CookieDomainSheetState();
}

class _CookieDomainSheetState extends State<_CookieDomainSheet> {
  final TextEditingController _controller = TextEditingController();
  String? _error;

  void _submit() {
    final normalized = AgentCookiePolicy.normalizeDomain(_controller.text);
    if (normalized == null) {
      setState(() => _error = '请输入合法域名，例如 api.example.com');
      return;
    }
    Navigator.of(context).pop(normalized);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '添加授权域名',
      subtitle: '只记录域名，不保存任何 Cookie 值',
      icon: const Icon(TablerIcons.world),
      contentPadding: AppSpacing.onlyHorizontalXL,
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: '域名',
          hintText: 'api.example.com',
          errorText: _error,
          border: const OutlineInputBorder(),
          prefixIcon: const Icon(TablerIcons.world),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('添加')),
      ],
    );
  }
}
