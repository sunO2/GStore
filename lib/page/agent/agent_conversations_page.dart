// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/agent/agent_conversation_export.dart';
import 'package:gstore/core/core.dart';

/// 会话中心：跨模块查看、导出与管理完整会话
/// （AI 助手 / 浏览器问答 / 子 Agent）。
///
/// 能力：
/// - 按模块筛选 + 按标题/消息内容搜索；
/// - 导出：复制 JSON / 复制 Markdown / 另存为文件（详情页 AppBar「导出」）；
/// - 管理：归档/恢复（`setSessionStatus`）、软删除、详情页「彻底删除」；
/// - 软删除的会话默认隐藏，可通过「已删除」筛选找回。
///
/// 会话归属不可变；写操作只改会话状态，不改归属，也不触碰主助手/页面问答的
/// 生成逻辑。
class AgentConversationsPage extends StatefulWidget {
  const AgentConversationsPage({super.key});

  @override
  State<AgentConversationsPage> createState() => _AgentConversationsPageState();
}

class _AgentConversationsPageState extends State<AgentConversationsPage> {
  static const String _all = 'all';
  static const String _assistant = 'assistant';
  static const String _pageQa = 'browser.page_qa';
  static const String _subAgent = 'assistant.subagent';

  /// 每次「加载更多」追加的会话条数。
  static const int _pageSize = 50;

  AgentSessionStore? _store;
  AgentService? _service;
  final TextEditingController _search = TextEditingController();
  Timer? _searchDebounce;
  Set<String>? _searchIds;
  bool _loading = true;
  bool _showDeleted = false;
  String _module = _all;
  String _query = '';

  /// 当前已展示的会话条数上限（筛选/搜索/刷新时重置为 [_pageSize]）。
  int _visibleLimit = _pageSize;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final service = ModuleManager.instance.get<AgentService>();
    // 有运行中的 AgentService 时复用它的 store，保证会话中心的操作与主助手
    // 看到的是同一份内存状态；否则（助手未初始化）独立读盘。
    final store = service?.sessionStore ?? await AgentSessionStore.load();
    if (!mounted) return;
    setState(() {
      _service = service;
      _store = store;
      _loading = false;
      _searchIds = null;
      _visibleLimit = _pageSize;
    });
  }

  /// 操作后刷新：优先切到 AgentService 的 store 实例，避免两套 store 各自为政。
  void _refreshInPlace() {
    final service = ModuleManager.instance.get<AgentService>();
    final shared = service?.sessionStore;
    setState(() {
      if (shared != null) {
        _service = service;
        _store = shared;
      }
    });
  }

  void _onSearchChanged(String value) {
    setState(() {
      _query = value;
      // 输入过程中先用内存过滤，FTS 结果回来后再替换。
      _searchIds = null;
      _visibleLimit = _pageSize;
    });
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_runSearch(value));
    });
  }

  Future<void> _runSearch(String value) async {
    final query = value.trim();
    final store = _store;
    if (query.isEmpty || store == null) {
      if (mounted) setState(() => _searchIds = null);
      return;
    }
    final results = await store.search(query);
    if (!mounted || _query.trim() != query) return;
    setState(() {
      _searchIds = {for (final session in results) session.id};
      _visibleLimit = _pageSize;
    });
  }

  int get _deletedCount =>
      _store?.sessions
          .where((session) => session.status == AgentSession.statusDeleted)
          .length ??
      0;

  List<AgentSession> get _visible {
    final store = _store;
    if (store == null) return const [];
    final query = _query.trim().toLowerCase();
    final list = <AgentSession>[
      for (final session in store.sessions)
        if (_showDeleted || session.status != AgentSession.statusDeleted)
          if (_module == _all || session.ownerModule == _module)
            if (query.isEmpty ||
                (_searchIds?.contains(session.id) ??
                    (session.title.toLowerCase().contains(query) ||
                        session.messages.any(
                          (message) =>
                              message.text.toLowerCase().contains(query),
                        ))))
              session,
    ]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final visible = _visible;
    final hasMore = visible.length > _visibleLimit;
    final page = hasMore ? visible.sublist(0, _visibleLimit) : visible;
    return Scaffold(
      appBar: AppBar(
        title: const Text('会话中心'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(TablerIcons.refresh),
            onPressed: _loading
                ? null
                : () {
                    setState(() => _loading = true);
                    _load();
                  },
          ),
        ],
      ),
      body: _loading
          ? const Center(child: AppLoading())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    AppSpacing.md,
                    AppSpacing.sm,
                    AppSpacing.md,
                    0,
                  ),
                  child: TextField(
                    controller: _search,
                    decoration: InputDecoration(
                      hintText: '搜索标题或消息内容',
                      prefixIcon: const Icon(TablerIcons.search, size: 20),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空',
                              icon: const Icon(TablerIcons.x, size: 18),
                              onPressed: () {
                                _search.clear();
                                _searchDebounce?.cancel();
                                setState(() {
                                  _query = '';
                                  _searchIds = null;
                                  _visibleLimit = _pageSize;
                                });
                              },
                            ),
                    ),
                    onChanged: _onSearchChanged,
                  ),
                ),
                SizedBox(
                  height: 56,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: AppSpacing.sm,
                    ),
                    children: [
                      _filterChip('全部', _all),
                      const SizedBox(width: AppSpacing.xs),
                      _filterChip('AI 助手', _assistant),
                      const SizedBox(width: AppSpacing.xs),
                      _filterChip('浏览器问答', _pageQa),
                      const SizedBox(width: AppSpacing.xs),
                      _filterChip('子 Agent', _subAgent),
                      const SizedBox(width: AppSpacing.xs),
                      FilterChip(
                        avatar: const Icon(TablerIcons.trash, size: 16),
                        label: Text(
                          _deletedCount > 0 ? '已删除 $_deletedCount' : '已删除',
                        ),
                        selected: _showDeleted,
                        onSelected: (value) => setState(() {
                          _showDeleted = value;
                          _visibleLimit = _pageSize;
                        }),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: visible.isEmpty
                      ? Center(
                          child: Text(
                            _query.isEmpty
                                ? (_showDeleted ? '没有已删除的会话' : '还没有会话')
                                : '没有匹配的会话',
                            style: Theme.of(context)
                                .textTheme
                                .bodyMedium
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.only(
                            bottom: AppSpacing.xxl,
                          ),
                          itemCount: page.length + (hasMore ? 1 : 0),
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            if (index >= page.length) {
                              return _loadMoreTile(visible.length - page.length);
                            }
                            return _sessionTile(page[index]);
                          },
                        ),
                ),
              ],
            ),
    );
  }

  Widget _filterChip(String label, String value) {
    final selected = _module == value;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => setState(() {
        _module = value;
        _visibleLimit = _pageSize;
      }),
    );
  }

  /// 列表底部「加载更多」：一次追加 [_pageSize] 条，避免长列表一次渲染全部。
  Widget _loadMoreTile(int remaining) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
      child: Center(
        child: TextButton.icon(
          onPressed: () => setState(() => _visibleLimit += _pageSize),
          icon: const Icon(TablerIcons.chevron_down, size: 18),
          label: Text(
            '加载更多（剩余 $remaining）',
            style: Theme.of(context)
                .textTheme
                .bodySmall
                ?.copyWith(color: scheme.primary),
          ),
        ),
      ),
    );
  }

  Widget _sessionTile(AgentSession session) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final archived = session.status == AgentSession.statusArchived;
    final deleted = session.status == AgentSession.statusDeleted;
    final moduleLabel = switch (session.ownerModule) {
      _assistant => 'AI 助手',
      _pageQa => '浏览器问答',
      _subAgent => '子 Agent',
      _ => session.ownerModule,
    };
    final titleColor = deleted
        ? scheme.onSurfaceVariant
        : archived
            ? scheme.onSurfaceVariant
            : null;
    return ListTile(
      leading: Icon(
        session.ownerModule == _pageQa
            ? TablerIcons.browser
            : session.ownerModule == _subAgent
                ? TablerIcons.users
                : TablerIcons.message_chatbot,
        color: deleted ? scheme.outline : scheme.primary,
      ),
      title: Text(
        session.title.isEmpty ? '未命名会话' : session.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: titleColor == null ? null : TextStyle(color: titleColor),
      ),
      subtitle: Text(
        [
          moduleLabel,
          if (session.ownerInstance.isNotEmpty) session.ownerInstance,
          '${session.messages.length} 条',
          if (archived) '已归档',
          if (deleted) '已删除',
          '更新 ${formatConversationTime(session.updatedAt)}',
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: IconButton(
        tooltip: '更多操作',
        icon: const Icon(TablerIcons.dots_vertical),
        onPressed: () => _showSessionActions(session),
      ),
      onTap: () => _openDetail(session),
      onLongPress: () => _showSessionActions(session),
    );
  }

  Future<void> _openDetail(AgentSession session) async {
    final store = _store;
    if (store == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => _AgentConversationDetailPage(
          session: session,
          store: store,
        ),
      ),
    );
    // 详情页可能归档/恢复/软删/彻底删除了会话：重新读一遍列表。
    if (!mounted) return;
    await _load();
  }

  /// 列表项操作菜单（长按或「更多」按钮）。
  Future<void> _showSessionActions(AgentSession session) async {
    final deleted = session.status == AgentSession.statusDeleted;
    final archived = session.status == AgentSession.statusArchived;
    final action = await AppDialogs.showBottomSheet<_SessionAction>(
      title: session.title.isEmpty ? '未命名会话' : session.title,
      children: [
        _sheetActionTile(
          context: context,
          icon: TablerIcons.eye,
          label: '查看详情',
          result: _SessionAction.open,
        ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.file_code,
          label: '复制 JSON 导出',
          result: _SessionAction.copyJson,
        ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.file_text,
          label: '复制 Markdown 导出',
          result: _SessionAction.copyMarkdown,
        ),
        if (!deleted)
          archived
              ? _sheetActionTile(
                  context: context,
                  icon: TablerIcons.archive_off,
                  label: '恢复（取消归档）',
                  result: _SessionAction.setActive,
                )
              : _sheetActionTile(
                  context: context,
                  icon: TablerIcons.archive,
                  label: '归档（保留历史，可恢复）',
                  result: _SessionAction.setArchived,
                ),
        if (deleted)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.restore,
            label: '恢复到会话列表',
            result: _SessionAction.setActive,
          )
        else
          _sheetActionTile(
            context: context,
            icon: TablerIcons.trash,
            label: '删除（可在「已删除」中找回）',
            result: _SessionAction.setDeleted,
            danger: true,
          ),
      ],
    );
    if (action == null) return;
    await _applyAction(session, action);
  }

  Future<void> _applyAction(
    AgentSession session,
    _SessionAction action,
  ) async {
    switch (action) {
      case _SessionAction.open:
        await _openDetail(session);
        return;
      case _SessionAction.copyJson:
        await _ConversationExport.copyJson(session);
        return;
      case _SessionAction.copyMarkdown:
        await _ConversationExport.copyMarkdown(session);
        return;
      case _SessionAction.setActive:
        await _changeStatus(session, AgentSession.statusActive);
        return;
      case _SessionAction.setArchived:
        await _changeStatus(session, AgentSession.statusArchived);
        return;
      case _SessionAction.setDeleted:
        await _softDelete(session);
        return;
    }
  }

  /// 归档 / 恢复（单条改状态）。
  Future<void> _changeStatus(AgentSession session, String status) async {
    final store = _store;
    if (store == null) return;
    final busyReason = _busyReason(session);
    if (busyReason != null) {
      AppDialogs.showWarning(busyReason);
      return;
    }
    await store.setSessionStatus(session.id, status);
    if (!mounted) return;
    _refreshInPlace();
    AppDialogs.showSuccess(
      status == AgentSession.statusActive ? '已恢复到会话列表' : '已归档，可随时恢复',
    );
  }

  /// 软删除：只改状态，历史仍保留，可在「已删除」里找回。
  Future<void> _softDelete(AgentSession session) async {
    final store = _store;
    if (store == null) return;
    final busyReason = _busyReason(session);
    if (busyReason != null) {
      AppDialogs.showWarning(busyReason);
      return;
    }
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除会话',
      message: '「${session.title.isEmpty ? '未命名会话' : session.title}」'
          '将从会话列表隐藏，可在「已删除」中找回；'
          '如需彻底删除请进入详情页。',
      confirmText: '删除',
      isDangerous: true,
    );
    if (ok != true) return;
    await _detachCurrentPointer(store, session);
    await store.setSessionStatus(session.id, AgentSession.statusDeleted);
    if (!mounted) return;
    _refreshInPlace();
    AppDialogs.showSuccess('已删除，可在「已删除」中恢复');
  }

  /// 软删/归档当前会话前，先把该归属的「当前会话」指针让给其它 active 会话。
  ///
  /// `setSessionStatus` 不会改指针；若指针仍指着被软删的会话，
  /// `currentFor(owner)` 会返回 null，主助手下次读取时可能没有可用会话。
  Future<void> _detachCurrentPointer(
    AgentSessionStore store,
    AgentSession session,
  ) async {
    final owner = session.owner;
    if (store.currentFor(owner)?.id != session.id) return;
    final rest = store.sessionsFor(owner).where((s) => s.id != session.id);
    if (rest.isEmpty) return;
    await store.selectFor(owner, rest.first.id);
  }

  /// 正在生成的会话不允许归档/删除，避免打断主助手的当前回合。
  String? _busyReason(AgentSession session) {
    final service = _service;
    if (service == null || !service.isBusy) return null;
    if (service.currentSession?.id != session.id) return null;
    return '助手正在生成回复，请稍后再操作该会话';
  }
}

/// 列表项操作（底部弹层返回）。
enum _SessionAction {
  open,
  copyJson,
  copyMarkdown,
  setActive,
  setArchived,
  setDeleted,
}

/// 详情页「更多」操作。
enum _DetailAction {
  setActive,
  setArchived,
  setDeleted,
  deleteForever,
  archiveOwner,
  unarchiveOwner,
}

/// 详情页「导出」操作。
enum _ExportAction { copyJson, copyMarkdown, saveJson, saveMarkdown }

/// 弹层里的单个操作项。
///
/// [AppDialogs.showBottomSheet] 的 children 拿不到弹层自身 context，
/// 统一用 [AppDialogs.popSheet] 关闭并回传结果。
Widget _sheetActionTile<T>({
  required BuildContext context,
  required IconData icon,
  required String label,
  required T result,
  bool danger = false,
}) {
  final scheme = Theme.of(context).colorScheme;
  return ListTile(
    contentPadding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.xl,
      vertical: AppSpacing.xs,
    ),
    leading: Icon(icon, color: danger ? scheme.error : scheme.primary),
    title: Text(
      label,
      style: danger ? TextStyle(color: scheme.error) : null,
    ),
    onTap: () => AppDialogs.popSheet<T>(result),
  );
}

class _AgentConversationDetailPage extends StatefulWidget {
  const _AgentConversationDetailPage({
    required this.session,
    required this.store,
  });

  final AgentSession session;
  final AgentSessionStore store;

  @override
  State<_AgentConversationDetailPage> createState() =>
      _AgentConversationDetailPageState();
}

class _AgentConversationDetailPageState
    extends State<_AgentConversationDetailPage> {
  AgentSession get _session => widget.session;

  String get _title => _session.title.trim().isEmpty ? '未命名会话' : _session.title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_session.title.isEmpty ? '会话详情' : _session.title),
        actions: [
          IconButton(
            tooltip: '导出',
            icon: const Icon(TablerIcons.download),
            onPressed: _showExportSheet,
          ),
          IconButton(
            tooltip: '更多操作',
            icon: const Icon(TablerIcons.dots_vertical),
            onPressed: _showMoreSheet,
          ),
        ],
      ),
      body: ListView.separated(
        padding: const EdgeInsets.all(AppSpacing.md),
        itemCount: _session.messages.length + 1,
        separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.sm),
        itemBuilder: (context, index) {
          if (index == 0) return _header(context);
          final message = _session.messages[index - 1];
          return _messageCard(context, message);
        },
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.all(AppSpacing.md),
        child: Text(
          '归属：${_session.ownerModule} / ${_session.ownerInstance}'
          '${_session.workspaceId == null ? '' : ' · ${_session.workspaceId}'}'
          '\n会话 ID：${_session.id}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }

  // ========== 导出 ==========

  Future<void> _showExportSheet() async {
    final action = await AppDialogs.showBottomSheet<_ExportAction>(
      title: '导出会话',
      children: [
        _sheetActionTile(
          context: context,
          icon: TablerIcons.copy,
          label: '复制 JSON',
          result: _ExportAction.copyJson,
        ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.copy,
          label: '复制 Markdown',
          result: _ExportAction.copyMarkdown,
        ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.file_code,
          label: '保存 JSON 文件',
          result: _ExportAction.saveJson,
        ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.file_text,
          label: '保存 Markdown 文件',
          result: _ExportAction.saveMarkdown,
        ),
      ],
    );
    if (action == null) return;
    switch (action) {
      case _ExportAction.copyJson:
        await _ConversationExport.copyJson(_session);
      case _ExportAction.copyMarkdown:
        await _ConversationExport.copyMarkdown(_session);
      case _ExportAction.saveJson:
        await _ConversationExport.saveFile(_session, markdown: false);
      case _ExportAction.saveMarkdown:
        await _ConversationExport.saveFile(_session, markdown: true);
    }
  }

  // ========== 状态管理 ==========

  Future<void> _showMoreSheet() async {
    final deleted = _session.status == AgentSession.statusDeleted;
    final archived = _session.status == AgentSession.statusArchived;
    final owner = _session.owner;
    final activeCount = widget.store.sessionsFor(owner).length;
    final archivedCount = widget.store
        .sessionsFor(owner, includeArchived: true)
        .where((session) => session.status == AgentSession.statusArchived)
        .length;
    final action = await AppDialogs.showBottomSheet<_DetailAction>(
      title: _title,
      children: [
        if (!archived && !deleted)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.archive,
            label: '归档本会话',
            result: _DetailAction.setArchived,
          ),
        if (archived)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.archive_off,
            label: '恢复（取消归档）',
            result: _DetailAction.setActive,
          ),
        if (deleted)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.restore,
            label: '恢复到会话列表',
            result: _DetailAction.setActive,
          ),
        if (!deleted)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.trash,
            label: '删除（可在「已删除」中找回）',
            result: _DetailAction.setDeleted,
            danger: true,
          ),
        if (activeCount > 0)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.archive,
            label: '归档此归属全部会话（$activeCount 条）',
            result: _DetailAction.archiveOwner,
          ),
        if (archivedCount > 0)
          _sheetActionTile(
            context: context,
            icon: TablerIcons.archive_off,
            label: '恢复此归属全部归档会话（$archivedCount 条）',
            result: _DetailAction.unarchiveOwner,
          ),
        _sheetActionTile(
          context: context,
          icon: TablerIcons.trash,
          label: '彻底删除（不可恢复）',
          result: _DetailAction.deleteForever,
          danger: true,
        ),
      ],
    );
    if (action == null) return;
    switch (action) {
      case _DetailAction.setActive:
        await _changeStatus(AgentSession.statusActive);
      case _DetailAction.setArchived:
        await _changeStatus(AgentSession.statusArchived);
      case _DetailAction.setDeleted:
        await _softDelete();
      case _DetailAction.deleteForever:
        await _deleteForever();
      case _DetailAction.archiveOwner:
        await _archiveOwner(archive: true);
      case _DetailAction.unarchiveOwner:
        await _archiveOwner(archive: false);
    }
  }

  Future<void> _changeStatus(String status) async {
    if (_isBusy) {
      AppDialogs.showWarning('助手正在生成回复，请稍后再操作该会话');
      return;
    }
    await widget.store.setSessionStatus(_session.id, status);
    if (!mounted) return;
    setState(() {});
    AppDialogs.showSuccess(
      status == AgentSession.statusActive ? '已恢复到会话列表' : '已归档，可随时恢复',
    );
  }

  Future<void> _softDelete() async {
    if (_isBusy) {
      AppDialogs.showWarning('助手正在生成回复，请稍后再操作该会话');
      return;
    }
    final ok = await AppDialogs.showConfirmSheet(
      title: '删除会话',
      message: '「$_title」将从会话列表隐藏，可在「已删除」中找回。',
      confirmText: '删除',
      isDangerous: true,
    );
    if (ok != true) return;
    await _detachCurrentPointer();
    await widget.store.setSessionStatus(
      _session.id,
      AgentSession.statusDeleted,
    );
    if (!mounted) return;
    Navigator.of(context).pop();
    AppDialogs.showSuccess('已删除，可在「已删除」中恢复');
  }

  Future<void> _deleteForever() async {
    if (_isBusy) {
      AppDialogs.showWarning('助手正在生成回复，请稍后再操作该会话');
      return;
    }
    final ok = await AppDialogs.showConfirmSheet(
      title: '彻底删除会话',
      message: '「$_title」及其 ${_session.messages.length} 条消息、'
          '上下文与摘要都会被永久删除，无法恢复。',
      confirmText: '彻底删除',
      isDangerous: true,
    );
    if (ok != true) return;
    await widget.store.deleteForever(_session.id);
    if (!mounted) return;
    Navigator.of(context).pop();
    AppDialogs.showSuccess('会话已彻底删除');
  }

  Future<void> _archiveOwner({required bool archive}) async {
    if (_isBusy) {
      AppDialogs.showWarning('助手正在生成回复，请稍后再操作该会话');
      return;
    }
    final owner = _session.owner;
    final ok = await AppDialogs.showConfirmSheet(
      title: archive ? '归档此归属的会话' : '恢复此归属的会话',
      message: '归属：${owner.module} / ${owner.instance}\n'
          '将${archive ? '归档' : '恢复'}该归属下所有${archive ? '进行中' : '已归档'}的会话。',
      confirmText: archive ? '归档' : '恢复',
    );
    if (ok != true) return;
    final changed = archive
        ? await widget.store.archiveOwner(owner)
        : await widget.store.unarchiveOwner(owner);
    if (!mounted) return;
    setState(() {});
    AppDialogs.showSuccess('${archive ? '已归档' : '已恢复'} $changed 个会话');
  }

  bool get _isBusy {
    final service = ModuleManager.instance.get<AgentService>();
    if (service == null || !service.isBusy) return false;
    return service.currentSession?.id == _session.id;
  }

  Future<void> _detachCurrentPointer() async {
    final owner = _session.owner;
    if (widget.store.currentFor(owner)?.id != _session.id) return;
    final rest = widget.store
        .sessionsFor(owner)
        .where((session) => session.id != _session.id);
    if (rest.isEmpty) return;
    await widget.store.selectFor(owner, rest.first.id);
  }

  // ========== 详情展示 ==========

  Widget _header(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = _session;
    final labelStyle = theme.textTheme.labelSmall?.copyWith(
      color: scheme.onSurfaceVariant,
    );
    final valueStyle = theme.textTheme.bodySmall;
    final (statusBackground, statusForeground) = switch (session.status) {
      AgentSession.statusArchived => (
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer,
        ),
      AgentSession.statusDeleted => (
          scheme.errorContainer,
          scheme.onErrorContainer,
        ),
      _ => (scheme.primaryContainer, scheme.onPrimaryContainer),
    };
    final sessionContext = session.context;

    Widget meta(String label, String value) => Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 72, child: Text(label, style: labelStyle)),
              Expanded(child: Text(value, style: valueStyle)),
            ],
          ),
        );

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: AppRadius.allMD,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 2,
                ),
                decoration: BoxDecoration(
                  color: statusBackground,
                  borderRadius: AppRadius.allSM,
                ),
                child: Text(
                  conversationStatusLabel(session.status),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: statusForeground,
                  ),
                ),
              ),
              const Spacer(),
              Text('${session.messages.length} 条消息', style: labelStyle),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          meta('归属', '${session.ownerModule} / ${session.ownerInstance}'),
          meta('Profile', session.profileId),
          if (session.workspaceId != null && session.workspaceId!.isNotEmpty)
            meta('工作区', session.workspaceId!),
          if (session.parentId != null && session.parentId!.isNotEmpty)
            meta('父会话', session.parentId!),
          meta('创建', formatConversationTime(session.createdAt)),
          meta('更新', formatConversationTime(session.updatedAt)),
          if (session.archivedAt != null)
            meta('归档', formatConversationTime(session.archivedAt!)),
          if (session.deletedAt != null)
            meta('删除', formatConversationTime(session.deletedAt!)),
          meta('会话 ID', session.id),
          if (sessionContext != null && sessionContext.isNotEmpty) ...[
            const Divider(height: AppSpacing.xl),
            Text('上下文', style: labelStyle),
            const SizedBox(height: AppSpacing.xs),
            SelectableText(
              const JsonEncoder.withIndent('  ').convert(sessionContext),
              style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
            ),
          ],
        ],
      ),
    );
  }

  Widget _messageCard(BuildContext context, SessionMessage message) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isUser = message.isUser;
    final isTool = message.isToolResult;
    final label = conversationMessageRoleLabel(message);
    final background = isUser
        ? scheme.primaryContainer
        : (isTool ? scheme.surfaceContainerHighest : scheme.surfaceContainer);
    final foreground =
        isUser ? scheme.onPrimaryContainer : scheme.onSurfaceVariant;
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 560),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: background,
          borderRadius: AppRadius.allMD,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                label,
                if (isTool && message.toolName != null) message.toolName!,
                if (isTool && message.toolStatus != null) message.toolStatus!,
                if (message.isError) '失败',
              ].join(' · '),
              style: theme.textTheme.labelSmall?.copyWith(color: foreground),
            ),
            if (message.text.trim().isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              SelectableText(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
              ),
            ],
            if (message.toolResult != null &&
                message.toolResult!.trim().isNotEmpty &&
                message.toolResult != message.text) ...[
              const SizedBox(height: AppSpacing.xs),
              SelectableText(
                message.toolResult!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: foreground,
                  height: 1.45,
                ),
              ),
            ],
            if (message.reasoning != null &&
                message.reasoning!.trim().isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: EdgeInsets.zero,
                title: Text(
                  '思考过程',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: foreground,
                  ),
                ),
                children: [
                  SelectableText(
                    message.reasoning!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: foreground,
                      height: 1.45,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 导出动作（复制 / 另存文件）：列表与详情页共用。
class _ConversationExport {
  const _ConversationExport._();

  static Future<void> copyJson(AgentSession session) async {
    final text = exportConversationJson(session);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      AppDialogs.showSuccess('已复制 JSON（${text.length} 字符）');
    } catch (error) {
      AppDialogs.showError('复制失败：$error');
    }
  }

  static Future<void> copyMarkdown(AgentSession session) async {
    final text = exportConversationMarkdown(session);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      AppDialogs.showSuccess('已复制 Markdown（${text.length} 字符）');
    } catch (error) {
      AppDialogs.showError('复制失败：$error');
    }
  }

  /// 另存为文件（SAF，无需存储权限）。
  static Future<void> saveFile(
    AgentSession session, {
    required bool markdown,
  }) async {
    final content = markdown
        ? exportConversationMarkdown(session)
        : exportConversationJson(session);
    final fileName = conversationExportFileName(
      session,
      extension: markdown ? 'md' : 'json',
    );
    try {
      final uri = await FilePicker.saveFile(
        dialogTitle: '导出会话',
        fileName: fileName,
        bytes: Uint8List.fromList(utf8.encode(content)),
      );
      if (uri == null) {
        AppDialogs.showSnackbar('已取消导出', title: '已取消');
        return;
      }
      AppDialogs.showSuccess('已导出 $fileName');
    } catch (error) {
      AppDialogs.showError('导出失败：$error');
    }
  }
}
