import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as p;

import 'package:gstore/core/design/design_tokens.dart';
import 'package:gstore/core/service/it_tools_service.dart';
import 'package:gstore/core/webview/it_tools_webview_policy.dart';

import 'tool_list.dart';

/// 可选语言（与 it-tools 仓库的 `locales/` 目录一致）。
const Map<String, String> _availableLocales = {
  'zh': '中文',
  'en': 'English',
  'de': 'Deutsch',
  'es': 'Español',
  'fr': 'Français',
  'no': 'Norwegian',
  'pt': 'Português',
  'uk': 'Українська',
  'vi': 'Tiếng Việt',
};

/// 开发者工具箱（IT Tools 离线内嵌页）。
///
/// 入口：「我的 → 工具 → 开发者工具箱」。
///
/// 首次进入会先把宿主资产里的离线包解压到应用私有目录（见 [ItToolsService]），
/// 再用 WebView 以 `file://` 加载该目录下的 `index.html`。
///
/// **导航头**：页面以 `hostEmbed=1` 加载，it-tools 侧会隐藏自己的页内导航头，
/// 由本页 AppBar 承担导航职责，并通过 `window.ItTools` 反向驱动页面：
///
/// | AppBar | 调用的桥接 API |
/// |---|---|
/// | ☰ 工具列表 | 用本页原生弹层展示（清单由页面推来），选中后 `navigateTo(path)` |
/// | 🔍 搜索 | `window.ItTools.openSearch()` |
/// | 🌐 语言 | `window.ItTools.setLocale(code)` |
///
/// 页面状态经 `itToolsState` handler 回传（当前路径/语言等），
/// 工具清单经 `itToolsTools` handler 推来，主题则由本页主动下发。
class ItToolsPage extends StatefulWidget {
  const ItToolsPage({super.key});

  @override
  State<ItToolsPage> createState() => _ItToolsPageState();
}

class _ItToolsPageState extends State<ItToolsPage> {
  /// 入口文件的本地路径（解压完成后才有值）
  String? _entryPath;
  bool _loading = true;
  String? _error;

  /// 入口就绪后建立的导航/资源白名单（file 访问只能落在解压目录内）。
  ItToolsWebViewPolicy? _policy;

  InAppWebViewController? _controller;

  /// 页面桥接已就绪（未就绪时 AppBar 上的动作禁用，避免点了没反应）
  bool _bridgeReady = false;

  /// 页面当前语言（用于语言弹层的选中标记）
  String _pageLocale = 'en';

  /// 页面当前所在路径（用于工具列表里标出当前项）
  String _currentPath = '/';

  /// 页面推来的工具清单：内嵌模式下由本页原生弹层展示、选择
  List<ItToolGroup> _toolGroups = const [];

  /// 上次下发给页面的主题指纹，用于只在主题变化时重新下发
  String? _appliedTheme;

  /// WebView 平台视图只构建一次后缓存：父级 `setState`（主题同步 / JS 桥回调）
  /// 复用同一 widget 实例时 Flutter 会跳过该子树，避免 `didUpdateWidget` 触发的
  /// 平台视图重建开销。
  Widget? _webView;

  /// WebView 初始化设置（构建一次后复用）。
  late final InAppWebViewSettings _webViewSettings = InAppWebViewSettings(
    javaScriptEnabled: true,
    transparentBackground: true,
    // 保留 file 源能力的原因：离线包入口是 `<script type="module" crossorigin>`
    // 且资源用相对路径加载；Android System WebView 在 file 源下关闭
    // allowUniversalAccessFromFileURLs 会白屏且无报错（见开发文档 §2/§8）。
    // 作为补偿控制：关闭 content 访问与外开窗口，并在下方通过
    // ItToolsWebViewPolicy 把主框架导航限制为 index.html、子资源限制为解压目录
    // 内的 file 以及 data/blob，禁止 http(s) 外联与其它协议。
    allowFileAccess: true,
    allowFileAccessFromFileURLs: true,
    allowUniversalAccessFromFileURLs: true,
    allowContentAccess: false,
    supportMultipleWindows: false,
    javaScriptCanOpenWindowsAutomatically: false,
    useShouldInterceptRequest: true,
    mixedContentMode: MixedContentMode.MIXED_CONTENT_NEVER_ALLOW,
  );

  @override
  void initState() {
    super.initState();
    // 存活保护：页面/WebView 存活期间，缓存清理不得删除正在使用的离线目录
    ItToolsService.beginUse();
    // 延后到首帧之后再解压/准备：路由转场的前几帧不承载 `ensureExtracted` 的发起
    // 与随后重内容（WebView 平台视图）的构建，降低进入页面时的卡顿。
    // `mounted` 守卫避免销毁后仍启动准备。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _prepare();
    });
  }

  @override
  void dispose() {
    _controller = null;
    _webView = null;
    // 与 initState 的 beginUse 成对；若期间有清理请求，这里兑现（延迟清理）
    unawaited(ItToolsService.endUse());
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncTheme();
  }

  /// 确保离线包已解压（首次/升级后才会真正解压）
  Future<void> _prepare() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final dir = await ItToolsService.ensureExtracted();
      final entryPath = p.join(dir.path, ItToolsService.entryFile);

      if (!mounted) return;
      setState(() {
        _entryPath = entryPath;
        _policy = ItToolsWebViewPolicy(entryPath: entryPath);
        _loading = false;
      });
      debugPrint('ItToolsPage: 入口 $entryPath');
      // WebView 按进场转场结束后再挂载：转场期间创建 Android 平台视图会与动画
      // 同帧竞争合成层，导致进场/返回掉帧（登录页与开发者工具箱均为此形态）。
      Future<void>.delayed(const Duration(milliseconds: 350), () {
        if (mounted) {
          setState(() {
            _webView ??= _buildWebView();
          });
        }
      });
    } catch (e) {
      debugPrint('ItToolsPage: 准备离线资源失败 - $e');
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 当前 App 主题的主色（#rrggbb）
  String _primaryHex() {
    final primary = Theme.of(context).colorScheme.primary;
    return '#${(primary.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  }

  bool _isDark() => Theme.of(context).brightness == Brightness.dark;

  /// App 主题（明暗/主色）变化时同步给页面，让内嵌页始终跟随 App
  void _syncTheme() {
    final key = '${_primaryHex()}-${_isDark()}';
    if (key == _appliedTheme) return;
    _appliedTheme = key;
    _pushTheme();
  }

  Future<void> _pushTheme() async {
    if (!mounted) return;
    final controller = _controller;
    if (controller == null) return;

    await _call(
      "window.ItTools && window.ItTools.setTheme({ "
      "primaryColor: '${_primaryHex()}', isDark: ${_isDark()} });",
    );
  }

  /// 调用页面桥接 API（页面未接桥时静默失败）
  Future<void> _call(String expression) async {
    if (!mounted) return;
    try {
      await _controller?.evaluateJavascript(source: expression);
    } catch (e) {
      debugPrint('ItToolsPage: 调用页面失败 - $e');
    }
  }

  /// 弹出原生工具列表；选中后驱动页面跳转。
  Future<void> _showToolList() async {
    final picked = await AppSheet.showCustom<String>(
      context: context,
      builder: (sheetContext) =>
          ItToolListSheet(groups: _toolGroups, currentPath: _currentPath),
    );

    if (picked == null || !mounted || picked == _currentPath) return;
    await _call("window.ItTools && window.ItTools.navigateTo('$picked')");
  }

  /// file:// 入口地址，带上宿主主题与内嵌模式
  Uri _entryUri() {
    return Uri.file(_entryPath!).replace(
      queryParameters: {
        'hostTheme': _primaryHex(),
        'hostDark': _isDark() ? '1' : '0',
        // 内嵌模式：隐藏页内导航头，改由本页 AppBar 承担
        'hostEmbed': '1',
      },
    );
  }

  Future<void> _pickLocale() async {
    final picked = await AppSheet.showCustom<String>(
      context: context,
      builder: (sheetContext) => AppSheetScaffold(
        title: '语言',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final entry in _availableLocales.entries)
              _buildLocaleTile(sheetContext, entry),
          ],
        ),
      ),
    );

    if (picked == null || !mounted) return;
    await _call("window.ItTools && window.ItTools.setLocale('$picked')");
    if (mounted) {
      setState(() => _pageLocale = picked);
    }
  }

  Widget _buildLocaleTile(
    BuildContext sheetContext,
    MapEntry<String, String> entry,
  ) {
    final selected = entry.key == _pageLocale;
    final theme = Theme.of(sheetContext);
    return AppSelectionStyle.wrapRow(
      context: sheetContext,
      selected: selected,
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          selected: selected,
          contentPadding: const EdgeInsetsDirectional.only(
            start: AppSpacing.md,
            end: AppSpacing.md,
          ),
          title: Text(
            entry.value,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: AppSelectionStyle.foregroundColor(
                sheetContext,
                selected: selected,
              ),
              fontWeight: selected ? AppTypography.weightMedium : null,
            ),
          ),
          onTap: () => Navigator.of(sheetContext).pop(entry.key),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('开发者工具箱'),
        actions: [
          IconButton(
            tooltip: '工具列表',
            icon: const Icon(TablerIcons.menu_2),
            // 清单未就绪时不弹空列表
            onPressed: _toolGroups.isEmpty ? null : _showToolList,
          ),
          IconButton(
            tooltip: '搜索工具',
            icon: const Icon(TablerIcons.search),
            onPressed: _bridgeReady
                ? () => _call('window.ItTools && window.ItTools.openSearch()')
                : null,
          ),
          IconButton(
            tooltip: '语言',
            icon: const Icon(TablerIcons.language),
            onPressed: _pickLocale,
          ),
        ],
      ),
      body: _buildBody(context),
    );
  }

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AppLoading(size: AppLoadingSize.medium),
            const SizedBox(height: AppSpacing.md),
            Text(
              '正在准备离线资源…',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return _buildError(context);
    }

    return _webView ?? const SizedBox.expand();
  }

  /// 构建（并缓存）WebView 平台视图：仅在 [_entryPath] 首次可用时调用一次。
  Widget _buildWebView() {
    return InAppWebView(
      initialUrlRequest: URLRequest(url: WebUri(_entryUri().toString())),
      initialSettings: _webViewSettings,
      onWebViewCreated: (controller) {
        _controller = controller;
        // 页面通过 itToolsState 回传自身状态（导航头据此同步）
        controller.addJavaScriptHandler(
          handlerName: 'itToolsState',
          callback: (args) {
            final raw = args.isNotEmpty ? args.first : null;
            if (raw is! Map) return null;
            final locale = raw['locale'];
            final path = raw['path'];
            if (!mounted) return null;
            setState(() {
              _bridgeReady = true;
              if (locale is String && locale.isNotEmpty) {
                _pageLocale = locale;
              }
              if (path is String && path.isNotEmpty) {
                _currentPath = path;
              }
            });
            return null;
          },
        );
        // 工具清单：内嵌模式下抽屉由本页原生弹层替代，清单必须来自页面
        controller.addJavaScriptHandler(
          handlerName: 'itToolsTools',
          callback: (args) {
            final groups = parseItToolsToolGroups(
              args.isNotEmpty ? args.first : null,
            );
            if (!mounted) return null;
            setState(() => _toolGroups = groups);
            debugPrint(
              'ItToolsPage: 收到工具清单 ${groups.length} 类 / '
              '${groups.fold(0, (s, g) => s + g.tools.length)} 个',
            );
            return null;
          },
        );
      },
      onLoadStop: (controller, url) {
        // 页面脚本就绪后补一次主题（首帧前的主题已随 URL query 下发）
        if (mounted) _pushTheme();
      },
      shouldOverrideUrlLoading: (controller, action) async {
        final raw = action.request.url;
        final policy = _policy;
        if (raw == null || policy == null) {
          return NavigationActionPolicy.CANCEL;
        }
        final uri = Uri.tryParse(raw.toString());
        if (uri == null || !policy.allowNavigation(uri)) {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
      shouldInterceptRequest: (controller, request) async {
        final policy = _policy;
        final uri = Uri.tryParse(request.url.toString());
        if (policy != null && uri != null && policy.allowResource(uri)) {
          return null;
        }
        return WebResourceResponse(
          contentType: 'text/plain',
          contentEncoding: 'utf-8',
          data: Uint8List(0),
          statusCode: 403,
          reasonPhrase: 'Forbidden',
          headers: const <String, String>{'content-type': 'text/plain'},
        );
      },
    );
  }

  Widget _buildError(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Center(
      child: Padding(
        padding: AppSpacing.allLG,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(TablerIcons.alert_circle, size: 40, color: scheme.error),
            const SizedBox(height: AppSpacing.md),
            Text('离线资源准备失败', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              _error ?? '',
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: AppSpacing.lg),
            FilledButton(onPressed: _prepare, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
