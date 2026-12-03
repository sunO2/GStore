import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_server.dart';
import 'package:gstore/core/agent/bridge/agent_bridge_settings.dart';
import 'package:gstore/core/core.dart';

/// Agent 端口服务设置页。
///
/// 默认关闭、默认只读、默认只绑回环；开启后可用 curl / 其它 Agent 调用
/// `/v1/agent/chat/stream`。
class AgentBridgePage extends StatefulWidget {
  const AgentBridgePage({super.key});

  @override
  State<AgentBridgePage> createState() => _AgentBridgePageState();
}

class _AgentBridgePageState extends State<AgentBridgePage> {
  AgentBridgeServer? _server;
  AgentBridgeSettings _settings = const AgentBridgeSettings();
  String _token = '';
  AgentBridgeStatus _status = const AgentBridgeStatus();
  bool _loading = true;
  late final TextEditingController _portController;

  @override
  void initState() {
    super.initState();
    _portController = TextEditingController();
    _server = ModuleManager.instance.get<AgentBridgeServer>();
    _server?.status.addListener(_onStatusChanged);
    unawaited(_load());
  }

  Future<void> _load() async {
    final server = _server;
    if (server == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final settings = server.settings;
    if (mounted) {
      setState(() {
        _settings = settings;
        _token = server.token;
        _status = server.status.value;
        _portController.text = '${settings.port}';
        _loading = false;
      });
    }
  }

  void _onStatusChanged() {
    if (mounted) setState(() => _status = _server!.status.value);
  }

  @override
  void dispose() {
    _server?.status.removeListener(_onStatusChanged);
    _portController.dispose();
    super.dispose();
  }

  Future<void> _apply(AgentBridgeSettings next, {String? success}) async {
    final server = _server;
    if (server == null) return;
    try {
      await server.applySettings(next);
      if (!mounted) return;
      setState(() {
        _settings = server.settings;
        _token = server.token;
        _portController.text = '${server.settings.port}';
        _status = server.status.value;
      });
      if (success != null) AppDialogs.showSuccess(success);
    } catch (error) {
      AppDialogs.showError('设置失败：$error');
    }
  }

  Future<void> _toggleEnabled(bool enabled) async {
    await _apply(
      _settings.copyWith(enabled: enabled),
      success: enabled ? '端口服务已启动' : '端口服务已停止',
    );
  }

  Future<void> _savePort() async {
    final port = int.tryParse(_portController.text.trim());
    if (port == null || port < 1024 || port > 65535) {
      AppDialogs.showError('端口需在 1024-65535 之间');
      return;
    }
    if (port == _settings.port) return;
    await _apply(_settings.copyWith(port: port), success: '端口已更新');
  }

  Future<void> _toggleBindAny(bool value) async {
    if (value) {
      final confirmed = await AppDialogs.showConfirmSheet(
        title: '允许局域网访问？',
        message:
            '开启后会监听 0.0.0.0，同一网络内的设备都能访问端口。'
            '接口可以操作本应用能力，请确认网络可信并妥善保管令牌。',
        confirmText: '仍然开启',
        isDangerous: true,
      );
      if (confirmed != true) return;
    }
    await _apply(_settings.copyWith(bindAny: value));
  }

  Future<void> _toggleMutations(bool value) async {
    if (value) {
      final confirmed = await AppDialogs.showConfirmSheet(
        title: '允许外部触发写操作？',
        message:
            '开启后，外部调用可以让 AI 下载/安装应用、修改配置、写工作区文件。'
            '建议只在调试时临时开启。',
        confirmText: '允许写操作',
        isDangerous: true,
      );
      if (confirmed != true) return;
    }
    await _apply(_settings.copyWith(allowMutations: value));
  }

  Future<void> _rotateToken() async {
    final server = _server;
    if (server == null) return;
    final confirmed = await AppDialogs.showConfirmSheet(
      title: '轮换访问令牌？',
      message: '旧令牌会立即失效，已配置的客户端需要更新 Authorization。',
      confirmText: '轮换',
      isDangerous: true,
    );
    if (confirmed != true) return;
    await server.rotateToken();
    if (!mounted) return;
    setState(() => _token = server.token);
    AppDialogs.showSuccess('令牌已轮换');
  }

  Future<void> _copy(String text, String label) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) AppDialogs.showSuccess('$label已复制');
  }

  String get _baseUrl {
    final status = _status;
    if (status.running && status.address != null) return status.address!;
    final host = _settings.bindAny ? '0.0.0.0' : '127.0.0.1';
    return 'http://$host:${_settings.port}';
  }

  String get _curlExample {
    return 'curl -N \\\n'
        '  -H "Authorization: Bearer $_token" \\\n'
        '  -H "Content-Type: application/json" \\\n'
        "  -d '{\"message\":\"你好\"}' \\\n"
        '  $_baseUrl/v1/agent/chat/stream';
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    return Scaffold(
      appBar: AppBar(title: const Text('开放接口')),
      body: _loading
          ? const Center(child: AppLoading(size: AppLoadingSize.medium))
          : server == null
          ? _buildUnavailable(context)
          : _buildBody(context, server),
    );
  }

  Widget _buildUnavailable(BuildContext context) {
    return Center(
      child: Padding(
        padding: AppSpacing.allXXL,
        child: Text(
          'Agent 端口服务未启用。请先在「模块管理」中开启 AI 助手工具模块。',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  Widget _buildBody(BuildContext context, AgentBridgeServer server) {
    final theme = Theme.of(context);
    return ListView(
      padding: AppSpacing.allLG,
      children: [
        Text(
          '把 AI 助手以本机 HTTP 端口暴露给外部 Agent / 脚本调用。'
          '默认只绑回环、默认只读；开启前请阅读下方安全说明。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),

        _card(
          context,
          child: SwitchListTile(
            value: _settings.enabled,
            onChanged: _toggleEnabled,
            secondary: Icon(
              _settings.enabled ? TablerIcons.plug_connected : TablerIcons.plug,
              color: _settings.enabled
                  ? theme.colorScheme.primary
                  : theme.colorScheme.onSurfaceVariant,
            ),
            title: const Text('启用端口服务'),
            subtitle: Text(
              _status.running
                  ? '正在监听 ${_status.address}'
                  : (_status.error == null
                        ? '默认关闭；开启后立即监听本机端口'
                        : '启动失败：${_status.error}'),
            ),
          ),
        ),

        _card(
          context,
          child: Column(
            children: [
              ListTile(
                leading: Icon(
                  TablerIcons.network,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                title: const Text('监听地址'),
                subtitle: Text(_baseUrl),
                trailing: IconButton(
                  tooltip: '复制地址',
                  onPressed: () => _copy(_baseUrl, '地址'),
                  icon: const Icon(TablerIcons.copy),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding:
                    AppSpacing.onlyHorizontalXL +
                    const EdgeInsets.symmetric(vertical: AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _portController,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: '端口',
                          hintText: '18322',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    FilledButton(onPressed: _savePort, child: const Text('保存')),
                  ],
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                value: _settings.bindAny,
                onChanged: _toggleBindAny,
                secondary: Icon(
                  TablerIcons.world,
                  color: _settings.bindAny
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
                title: const Text('允许局域网访问'),
                subtitle: Text(
                  _settings.bindAny
                      ? '监听 0.0.0.0；同一网络设备可通过本机 IP 访问'
                      : '仅 127.0.0.1；Android 可用 adb forward 从电脑访问',
                ),
              ),
            ],
          ),
        ),

        _card(
          context,
          child: Column(
            children: [
              ListTile(
                leading: Icon(
                  TablerIcons.key,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                title: const Text('访问令牌'),
                subtitle: Text(
                  _token,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: '复制令牌',
                      onPressed: () => _copy(_token, '令牌'),
                      icon: const Icon(TablerIcons.copy),
                    ),
                    IconButton(
                      tooltip: '轮换令牌',
                      onPressed: _rotateToken,
                      icon: const Icon(TablerIcons.refresh),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              SwitchListTile(
                value: _settings.allowMutations,
                onChanged: _toggleMutations,
                secondary: Icon(
                  TablerIcons.alert_triangle,
                  color: _settings.allowMutations
                      ? theme.colorScheme.error
                      : theme.colorScheme.onSurfaceVariant,
                ),
                title: const Text('允许外部触发写操作'),
                subtitle: Text(
                  _settings.allowMutations
                      ? '外部可下载/安装/改配置/写文件（危险）'
                      : '只读工具集：搜索、详情、已安装列表、网页读取等',
                ),
              ),
            ],
          ),
        ),

        _card(
          context,
          child: Padding(
            padding: AppSpacing.allXL,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text('调用示例', style: theme.textTheme.titleSmall),
                    ),
                    IconButton(
                      tooltip: '复制 curl',
                      onPressed: () => _copy(_curlExample, '示例'),
                      icon: const Icon(TablerIcons.copy),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Container(
                  width: double.infinity,
                  padding: AppSpacing.allMD,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                  ),
                  child: SelectableText(
                    _curlExample,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  '• 流式：POST /v1/agent/chat/stream（SSE）\n'
                  '• 非流式：POST /v1/agent/chat\n'
                  '• OpenAI 兼容：POST /v1/chat/completions\n'
                  '• 工具清单：GET /v1/agent/tools\n'
                  '• 健康检查：GET /healthz',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    height: 1.6,
                  ),
                ),
              ],
            ),
          ),
        ),

        _card(
          context,
          child: Padding(
            padding: AppSpacing.allXL,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  TablerIcons.shield_lock,
                  size: 20,
                  color: theme.colorScheme.error,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text(
                    '端口服务暴露的是本应用的设备能力。请保持默认的回环绑定与只读工具集；'
                    '不要在没有令牌保护的情况下开放到公网。外部调用会写入当前助手会话，'
                    'App 退出后端口会随进程一起消失。',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _card(BuildContext context, {required Widget child}) {
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Material(type: MaterialType.transparency, child: child),
    );
  }
}
