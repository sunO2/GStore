// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';

/// 页面问答：以网页正文为上下文的多轮对话。
///
/// 打开时自动总结当前页，之后用户可以在输入框里追问；每次请求都带
/// 网页正文（截断 12k 字）作为 system 上下文，不进入主对话历史。
class WebPageChatPage extends StatefulWidget {
  const WebPageChatPage({
    super.key,
    required this.text,
    this.title = '',
    this.url = '',
  });

  final String text;
  final String title;
  final String url;

  @override
  State<WebPageChatPage> createState() => _WebPageChatPageState();
}

class _ChatBubble {
  _ChatBubble({
    required this.text,
    required this.fromUser,
    this.isError = false,
    this.pending = false,
  });

  String text;
  final bool fromUser;
  bool isError;
  bool pending;
}

class _WebPageChatPageState extends State<WebPageChatPage> {
  final List<_ChatBubble> _messages = <_ChatBubble>[];
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _send(
        prompt: '请用中文总结这个页面的要点，分 3-6 条。',
        display: '总结这个页面',
      );
    });
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  String get _systemPrompt {
    final clipped = widget.text.length > 12000
        ? widget.text.substring(0, 12000)
        : widget.text;
    return '你是一个网页阅读助手。下面是用户正在浏览的网页正文（可能被截断）。'
        '只依据网页内容回答；内容不足时直接说明。回答用中文，简洁。\n\n'
        '标题：${widget.title}\nURL：${widget.url}\n\n正文：\n$clipped';
  }

  Future<void> _send({required String prompt, String? display}) async {
    final text = prompt.trim();
    if (text.isEmpty || _busy) return;
    setState(() {
      _messages.add(_ChatBubble(text: display ?? text, fromUser: true));
      _input.clear();
    });
    final agent = ModuleManager.instance.get<AgentService>();
    if (agent == null) {
      setState(() {
        _messages.add(
          _ChatBubble(text: 'AI 助手未启用', fromUser: false, isError: true),
        );
      });
      _scrollToEnd();
      return;
    }
    setState(() {
      _messages.add(_ChatBubble(text: '', fromUser: false, pending: true));
      _busy = true;
    });
    _scrollToEnd();

    final turns = <({bool fromUser, String text})>[
      for (final message in _messages)
        if (!message.pending &&
            !message.isError &&
            message.text.trim().isNotEmpty)
          // 首条「总结这个页面」只用于展示，真正发给模型的是总结指令。
          (
            fromUser: message.fromUser,
            text: message.fromUser &&
                    identical(message, _messages.first) &&
                    message.text == '总结这个页面'
                ? '请用中文总结这个页面的要点，分 3-6 条。'
                : message.text,
          ),
    ];
    final trimmed =
        turns.length > 12 ? turns.sublist(turns.length - 12) : turns;

    final reply = await agent.completeChat(
      turns: trimmed,
      system: _systemPrompt,
    );
    if (!mounted) return;
    setState(() {
      _busy = false;
      final placeholder = _messages.lastWhere(
        (message) => message.pending,
        orElse: () => _messages.last,
      );
      placeholder.pending = false;
      if (reply == null || reply.trim().isEmpty) {
        placeholder
          ..text = '没有拿到回复（请先在 AI 助手设置里配置模型，或稍后重试）'
          ..isError = true;
      } else {
        placeholder.text = reply.trim();
      }
    });
    _scrollToEnd();
  }

  void _submit() {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _send(prompt: text);
  }

  void _restart() {
    if (_busy) return;
    setState(() => _messages.clear());
    _send(
      prompt: '请用中文总结这个页面的要点，分 3-6 条。',
      display: '总结这个页面',
    );
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final host = Uri.tryParse(widget.url)?.host ?? '';
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title.isEmpty ? '页面问答' : widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.titleMedium,
            ),
            if (host.isNotEmpty)
              Text(
                host,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '重新开始',
            icon: const Icon(TablerIcons.refresh),
            onPressed: _busy ? null : _restart,
          ),
        ],
      ),
      // 输入栏放在 body 里而不是 bottomNavigationBar：Scaffold 的
      // bottomNavigationBar 贴屏幕底，键盘弹出时会被盖住；body 会随键盘
      // 收缩，输入栏自然跟到键盘上方。
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                itemCount: _messages.length,
                itemBuilder: (context, index) =>
                    _Bubble(message: _messages[index]),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.xs,
                AppSpacing.md,
                AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: scheme.surface,
                border: Border(
                  top: BorderSide(color: scheme.outlineVariant),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _submit(),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '继续问这个页面…',
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.sm,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.xs),
                  SizedBox(
                    width: 44,
                    height: 44,
                    child: _busy
                        ? const Center(
                            child: AppLoading(size: AppLoadingSize.small),
                          )
                        : IconButton.filled(
                            tooltip: '发送',
                            onPressed: _submit,
                            icon: const Icon(TablerIcons.arrow_up),
                          ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message});

  final _ChatBubble message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final user = message.fromUser;
    final background = message.isError
        ? scheme.errorContainer
        : user
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest;
    final foreground = message.isError
        ? scheme.onErrorContainer
        : user
            ? scheme.onPrimaryContainer
            : scheme.onSurface;
    final bubble = Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width * 0.84,
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(user ? 16 : 4),
          bottomRight: Radius.circular(user ? 4 : 16),
        ),
      ),
      child: message.pending
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const AppLoading(size: AppLoadingSize.small),
                const SizedBox(width: AppSpacing.sm),
                Text('正在思考…', style: textTheme.bodySmall),
              ],
            )
          : SelectableText(
              message.text,
              style: textTheme.bodyMedium?.copyWith(
                color: foreground,
                height: 1.55,
              ),
            ),
    );
    final canCopy = !user &&
        !message.pending &&
        !message.isError &&
        message.text.isNotEmpty;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs),
        child: Column(
          crossAxisAlignment:
              user ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            bubble,
            if (canCopy)
              SizedBox(
                height: 28,
                child: TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: message.text));
                    AppDialogs.showSuccess('已复制');
                  },
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.xs,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    foregroundColor: scheme.onSurfaceVariant,
                  ),
                  icon: const Icon(TablerIcons.copy, size: 14),
                  label: Text('复制', style: textTheme.labelSmall),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
