// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/web_suggestions.dart';
import 'package:gstore/core/webview/web_view_settings.dart';

import 'web_sheets.dart';

/// 搜索建议加载器（测试可注入）。
typedef WebSuggestionLoader = Future<List<WebSuggestion>> Function(
  String query,
);

/// 键盘上方的地址/搜索栏。
///
/// 点击导航头时插入到页面底部（Scaffold 会随键盘缩小，所以它自动贴在键盘
/// 顶部）：输入框 + 向右箭头；输入过程中建议列表出现在输入框**上方**。
class WebAddressBar extends StatefulWidget {
  const WebAddressBar({
    super.key,
    required this.initialText,
    required this.onSubmit,
    this.suggestionLoader,
    this.searchEngine = WebSearchEngine.bing,
    this.onSearchEngineChanged,
    this.bottomInset = 0,
  });

  final String initialText;
  final ValueChanged<String> onSubmit;
  final WebSuggestionLoader? suggestionLoader;

  /// 当前默认搜索引擎（地球按钮弹选择器时显示勾选）。
  final WebSearchEngine searchEngine;

  /// 用户切换搜索引擎后回调（由浏览器页持久化并更新本页设置）。
  final Future<void> Function(WebSearchEngine)? onSearchEngineChanged;

  /// 底部固定留白（安全区 + 4）。浏览器页通过整体平移贴住键盘，
  /// 所以这里是一个常量，不随键盘动画逐帧变化。
  final double bottomInset;

  @override
  State<WebAddressBar> createState() => _WebAddressBarState();
}

class _WebAddressBarState extends State<WebAddressBar> {
  static const Duration _debounce = Duration(milliseconds: 260);

  // 搜索引擎品牌色：logo 颜色属于品牌识别，不随主题变化。
  static const Color _bingBrand = Color(0xFF00809D);
  static const Color _baiduBrand = Color(0xFF2932E1);
  static const Color _googleBlue = Color(0xFF4285F4);
  static const Color _googleRed = Color(0xFFEA4335);
  static const Color _googleYellow = Color(0xFFFBBC05);
  static const Color _googleGreen = Color(0xFF34A853);
  static const Color _ddgBrand = Color(0xFFDE5833);

  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  )..selection = TextSelection(
      baseOffset: widget.initialText.length,
      extentOffset: widget.initialText.length,
    );
  final FocusNode _focus = FocusNode();

  Timer? _timer;
  List<WebSuggestion> _suggestions = const [];
  int _requestId = 0;
  late bool _showClear = widget.initialText.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onChanged);
    // 地址栏一出现就请求焦点：键盘和地址栏一起上来，避免「先滑入、
    // 停一下、再被键盘顶上去」的两段式运动。地址栏位移只做 transform，
    // 不会和键盘抢布局，也不需要等 WebView。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller
      ..removeListener(_onChanged)
      ..dispose();
    _focus.dispose();
    super.dispose();
  }

  bool _looksLikeUrl(String text) => text.contains('.') && !text.contains(' ');

  void _onChanged() {
    _timer?.cancel();
    final showClear = _controller.text.isNotEmpty;
    if (showClear != _showClear) {
      setState(() => _showClear = showClear);
    }
    final text = _controller.text.trim();
    // 只有「像网址」时才收起联想；带空格的搜索词也要能出本地检索结果。
    if (text.isEmpty || _looksLikeUrl(text)) {
      if (_suggestions.isNotEmpty) setState(() => _suggestions = const []);
      return;
    }
    _timer = Timer(_debounce, () => _fetch(text));
  }

  Future<void> _fetch(String text) async {
    final id = ++_requestId;
    final loader = widget.suggestionLoader ??
        ((query) async {
          final items = await fetchSearchSuggestions(
            query,
            engine: widget.searchEngine,
          );
          return [
            for (final text in items)
              WebSuggestion(text: text, kind: WebSuggestionKind.search),
          ];
        });
    final items = await loader(text);
    if (!mounted || id != _requestId) return;
    setState(() => _suggestions = items);
  }

  /// 联想条目类型 → 图标。
  IconData _suggestionIcon(WebSuggestionKind kind) {
    switch (kind) {
      case WebSuggestionKind.search:
        return TablerIcons.search;
      case WebSuggestionKind.searchHistory:
        return TablerIcons.history;
      case WebSuggestionKind.history:
        return TablerIcons.clock;
      case WebSuggestionKind.bookmark:
        return TablerIcons.star;
      case WebSuggestionKind.topSite:
        return TablerIcons.world;
    }
  }

  void _submit([String? value]) {
    final text = (value ?? _controller.text).trim();
    if (text.isEmpty) return;
    widget.onSubmit(text);
  }

  /// 当前搜索引擎的 logo（自定义引擎用地球兜底）。
  Widget _engineLogo(WebSearchEngine engine) {
    switch (engine) {
      case WebSearchEngine.bing:
        return const Icon(
          TablerIcons.brand_bing,
          size: 20,
          color: _bingBrand,
        );
      case WebSearchEngine.baidu:
        return const Icon(
          TablerIcons.brand_baidu,
          size: 20,
          color: _baiduBrand,
        );
      case WebSearchEngine.google:
        return ShaderMask(
          blendMode: BlendMode.srcIn,
          shaderCallback: (bounds) => const LinearGradient(
            colors: [
              _googleBlue,
              _googleRed,
              _googleYellow,
              _googleGreen,
            ],
          ).createShader(bounds),
          child: const Icon(TablerIcons.brand_google, size: 20),
        );
      case WebSearchEngine.duckduckgo:
        return Container(
          width: 20,
          height: 20,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            color: _ddgBrand,
            shape: BoxShape.circle,
          ),
          child: const Text(
            'D',
            style: TextStyle(
              // 品牌标固定白字（DuckDuckGo 品牌橙色圆底，不随主题切换）。
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
              height: 1,
            ),
          ),
        );
      case WebSearchEngine.custom:
        return Icon(
          TablerIcons.world,
          size: 20,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        );
    }
  }

  /// 地球按钮：切换默认搜索引擎。
  Future<void> _pickEngine() async {
    _focus.unfocus();
    final picked = await showSearchEngineSheet(
      context,
      current: widget.searchEngine,
    );
    if (!mounted || picked == null) return;
    final callback = widget.onSearchEngineChanged;
    if (callback != null) {
      await callback(picked);
    } else {
      await WebViewSettingsStore.instance.save(
        WebViewSettingsStore.instance.settings.copyWith(searchEngine: picked),
      );
    }
    if (!mounted) return;
    _focus.requestFocus();
  }

  /// 扫码后把识别内容填进输入框，交给用户确认后再打开。
  Future<void> _scan() async {
    _focus.unfocus();
    final result = await QrScanPage.scan(context, title: '扫码填入网址');
    if (!mounted || result == null) return;
    final value = result.trim();
    if (value.isEmpty) return;
    _controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Material(
      color: scheme.surface,
      elevation: 8,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_suggestions.isNotEmpty) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: _suggestions.length,
                itemBuilder: (context, index) {
                  final item = _suggestions[index];
                  return InkWell(
                    onTap: () => _submit(item.url ?? item.text),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                        vertical: AppSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _suggestionIcon(item.kind),
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  item.text,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: textTheme.bodyMedium,
                                ),
                                if (item.subtitle.isNotEmpty)
                                  Text(
                                    item.subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          Icon(
                            TablerIcons.arrow_up_left,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.4),
            ),
          ],
          Padding(
            padding: EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.xs,
              AppSpacing.sm,
              // 和底部操作区保持一致：max(最小内边距, 安全区)。
              widget.bottomInset > AppSpacing.xs
                  ? widget.bottomInset
                  : AppSpacing.xs,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    key: const Key('web-address-input-shell'),
                    height: 48,
                    padding: const EdgeInsets.only(
                      left: AppSpacing.sm,
                      right: 2,
                    ),
                    decoration: BoxDecoration(
                      // 输入框填充走 Input 令牌（surfaceContainerHighest）。
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                      // 外框保留；内层输入框本身不再有边框。
                      border: Border.all(
                        color: scheme.outlineVariant.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: '选择搜索引擎',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints.tightFor(
                            width: 36,
                            height: 36,
                          ),
                          padding: EdgeInsets.zero,
                          icon: _engineLogo(widget.searchEngine),
                          onPressed: _pickEngine,
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            focusNode: _focus,
                            textInputAction: TextInputAction.go,
                            keyboardType: TextInputType.url,
                            onSubmitted: (_) => _submit(),
                            style: textTheme.bodyLarge,
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '输入网址或搜索',
                              border: InputBorder.none,
                              enabledBorder: InputBorder.none,
                              focusedBorder: InputBorder.none,
                              disabledBorder: InputBorder.none,
                              contentPadding: EdgeInsets.zero,
                              hintStyle: textTheme.bodyLarge?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                        if (_showClear)
                          IconButton(
                            tooltip: '清除',
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(TablerIcons.x, size: 18),
                            onPressed: () {
                              _controller.clear();
                              _focus.requestFocus();
                            },
                          ),
                        IconButton(
                          tooltip: '扫码填入',
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(TablerIcons.scan, size: 20),
                          onPressed: _scan,
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                SizedBox(
                  width: 48,
                  height: 48,
                  child: IconButton.filled(
                    tooltip: '打开',
                    onPressed: _submit,
                    icon: const Icon(TablerIcons.arrow_right),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
