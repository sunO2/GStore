/// 子 Agent 会话查看页（只读）。
///
/// 子 Agent 跑完后会话会落库（owner=`assistant.subagent`）。聊天里的任务卡片
/// 点击某个任务时进入本页，用与主助手一致的 [AgentChatListView] 渲染完整
/// 对话（用户指令 / 思考 / 工具调用 / 最终结论），不再只弹一段原始文本。
library;

// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

import 'chat_list_view.dart';

class SubAgentSessionPage extends StatefulWidget {
  const SubAgentSessionPage({
    super.key,
    required this.sessionId,
    this.session,
    this.store,
    this.live = false,
  });

  /// 要查看的子会话 ID（`assistant.subagent` owner）。
  final String sessionId;

  /// 测试/已知会话时可直接传入，跳过读盘。
  final AgentSession? session;

  /// 测试可注入的 store；null 时优先复用主助手的内存 store。
  final AgentSessionStore? store;

  /// 子任务仍在运行：定时从 store 刷新，边跑边看。
  final bool live;

  @override
  State<SubAgentSessionPage> createState() => _SubAgentSessionPageState();
}

class _SubAgentSessionPageState extends State<SubAgentSessionPage> {
  final ScrollController _scroll = ScrollController();
  final ValueNotifier<List<AgentMessage>> _messages =
      ValueNotifier<List<AgentMessage>>(const []);

  AgentSession? _session;
  String? _error;
  bool _loading = true;
  AgentSessionStore? _store;
  Timer? _poll;
  int _lastUpdatedAt = -1;
  DateTime _lastChangeAt = DateTime.now();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _scroll.dispose();
    _messages.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final provided = widget.session;
    if (provided != null) {
      _store = widget.store;
      _apply(provided);
      return;
    }
    try {
      final shared = widget.store ??
          ModuleManager.instance.get<AgentService>()?.sessionStore;
      final store = shared ?? await AgentSessionStore.load();
      _store = store;
      AgentSession? found;
      for (final session in store.sessions) {
        if (session.id == widget.sessionId) {
          found = session;
          break;
        }
      }
      if (!mounted) return;
      if (found == null) {
        setState(() {
          _loading = false;
          _error = '子 Agent 会话不存在或已删除';
        });
        return;
      }
      _apply(found);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取子 Agent 会话失败：$error';
      });
    }
  }

  void _apply(AgentSession session) {
    _lastUpdatedAt = session.updatedAt;
    _lastChangeAt = DateTime.now();
    _setMessages(session);
    if (!mounted) return;
    setState(() {
      _session = session;
      _loading = false;
      _error = null;
    });
    _startPolling();
  }

  void _setMessages(AgentSession session) {
    final ordered = List<SessionMessage>.of(session.messages)
      ..sort((a, b) => a.seq.compareTo(b.seq));
    _messages.value = [
      for (final message in ordered) AgentMessage.fromSessionMessage(message),
    ];
  }

  void _startPolling() {
    _poll?.cancel();
    if (!widget.live || _store == null) return;
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _refreshLive());
  }

  /// 运行中：从共享 store 轮询增量消息；连续 3 分钟无变化后停止。
  void _refreshLive() {
    final store = _store;
    if (store == null) return;
    AgentSession? found;
    for (final session in store.sessions) {
      if (session.id == widget.sessionId) {
        found = session;
        break;
      }
    }
    if (found == null) return;
    if (found.updatedAt != _lastUpdatedAt) {
      _lastUpdatedAt = found.updatedAt;
      _lastChangeAt = DateTime.now();
      _setMessages(found);
      if (mounted) setState(() => _session = found);
    } else if (DateTime.now().difference(_lastChangeAt) >
        const Duration(minutes: 3)) {
      _poll?.cancel();
      _poll = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final title = _session?.title.trim() ?? '';
    return Scaffold(
      appBar: AppBar(
        title: Text(title.isEmpty ? '子 Agent 会话' : title),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(22),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(
                left: AppSpacing.md,
                right: AppSpacing.md,
                bottom: AppSpacing.xs,
              ),
              child: Text(
                _session == null
                    ? 'assistant.subagent'
                    : 'assistant.subagent · ${_session!.messages.length} 条消息',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ),
        ),
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const Center(child: AppLoading());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                TablerIcons.alert_circle,
                size: AppTypography.iconXL,
                color: scheme.error,
              ),
              const SizedBox(height: AppSpacing.md),
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: AppSpacing.md),
              Text(
                '会话 ID：${widget.sessionId}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: AgentChatListView(
            messages: _messages,
            scrollController: _scroll,
            isGenerating: false,
            hasMoreHistory: false,
            bottomPadding: AppSpacing.md,
          ),
        ),
        SafeArea(
          top: false,
          minimum: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.xs,
          ),
          child: Text(
            '子 Agent 执行记录 · 只读',
            style: theme.textTheme.labelSmall
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
      ],
    );
  }
}
