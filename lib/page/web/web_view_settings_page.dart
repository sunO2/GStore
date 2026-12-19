// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:file_picker/file_picker.dart';
import 'package:go_router/go_router.dart';
// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:gstore/core/webview/web_home.dart';
import 'package:gstore/core/webview/web_search_history_store.dart';
import 'package:gstore/core/webview/web_userscript_store.dart';
import 'package:gstore/core/webview/web_view_settings.dart';

import 'web_sheets.dart';

/// 内置浏览器设置页。
///
/// 这些配置既影响新打开的页面（WebView 初始设置），也尽量实时应用到当前页面
/// （`setSettings` / 重新注入夜间模式 / 重载 UA）。后续新增浏览器能力时，
/// 在 [WebViewSettings] 加字段、在这里加一行即可。
class WebViewSettingsPage extends StatefulWidget {
  const WebViewSettingsPage({super.key});

  @override
  State<WebViewSettingsPage> createState() => _WebViewSettingsPageState();
}

class _WebViewSettingsPageState extends State<WebViewSettingsPage> {
  WebViewSettings _settings = WebViewSettings.defaults;
  WebHomeConfig _homeConfig = WebHomeConfig.defaults;
  WebDownloadLocation _downloadLocation = WebDownloadLocation.defaults;
  int _scriptCount = 0;
  int _searchHistoryCount = 0;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WebViewSettingsStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() {
        _settings = WebViewSettingsStore.instance.settings;
        _ready = true;
      });
    });
    WebHomeStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() => _homeConfig = WebHomeStore.instance.config);
    });
    WebDownloadLocationStore.instance.load().then((_) {
      if (!mounted) return;
      setState(
        () => _downloadLocation = WebDownloadLocationStore.instance.location,
      );
    });
    WebSearchHistoryStore.instance.load().then((_) {
      if (!mounted) return;
      setState(
        () =>
            _searchHistoryCount = WebSearchHistoryStore.instance.entries.length,
      );
    });
    WebUserScriptStore.instance.addListener(_onUserScriptsChanged);
    WebUserScriptStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() => _scriptCount = WebUserScriptStore.instance.scripts.length);
    });
  }

  @override
  void dispose() {
    WebUserScriptStore.instance.removeListener(_onUserScriptsChanged);
    super.dispose();
  }

  void _onUserScriptsChanged() {
    if (!mounted) return;
    setState(() => _scriptCount = WebUserScriptStore.instance.scripts.length);
  }

  /// 「地址栏可检索」的当前选择摘要。
  String _searchSourcesSummary() {
    final labels = [
      for (final source in WebSearchSource.values)
        if (_settings.searchSources.contains(source))
          webSearchSourceLabel(source),
    ];
    return labels.isEmpty ? '未选择（不检索本地数据）' : labels.join(' · ');
  }

  Future<void> _editSearchSources() async {
    await showSearchSourcesSheet(
      context,
      sources: _settings.searchSources,
      onChanged: (next) => _update(_settings.copyWith(searchSources: next)),
      searchHistoryCount: _searchHistoryCount,
      onClearSearchHistory: _clearSearchHistory,
    );
    if (!mounted) return;
    setState(() => _settings = WebViewSettingsStore.instance.settings);
  }

  Future<void> _clearSearchHistory() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清空搜索记录',
      message: '只会清掉地址栏里搜索过的关键词，不影响浏览历史与书签。',
      confirmText: '清空',
      isDangerous: true,
    );
    if (ok != true) return;
    await WebSearchHistoryStore.instance.clear();
    if (!mounted) return;
    setState(() => _searchHistoryCount = 0);
    AppDialogs.showSuccess('搜索记录已清空');
  }

  Future<void> _update(WebViewSettings next) async {
    setState(() => _settings = next);
    await WebViewSettingsStore.instance.save(next);
  }

  Future<void> _pickEngine() async {
    final picked = await showSearchEngineSheet(
      context,
      current: _settings.searchEngine,
    );
    if (picked == null) return;
    await _update(_settings.copyWith(searchEngine: picked));
    if (picked == WebSearchEngine.custom &&
        !_settings.customSearchTemplate.contains('%s')) {
      if (!mounted) return;
      await _editCustomTemplate();
    }
  }

  Future<void> _editCustomTemplate() async {
    final template = await AppSheet.showCustom<String>(
      context: context,
      builder: (_) => _TemplateSheet(initial: _settings.customSearchTemplate),
    );
    if (template == null) return;
    await _update(
      _settings.copyWith(
        customSearchTemplate: template,
        searchEngine: WebSearchEngine.custom,
      ),
    );
  }

  Future<void> _pickUserAgent() async {
    // 与搜索引擎/地址栏检索等选择弹层保持同一套 AppSheet 风格。
    final next = await AppSheet.show<WebViewSettings>(
      context: context,
      title: '浏览器 UA',
      subtitle: '长按 UA 可复制；自定义 UA 会覆盖电脑模式',
      icon: const Icon(TablerIcons.user),
      content: _UserAgentSheet(settings: _settings),
    );
    if (next == null) return;
    await _update(next);
  }

  Future<void> _pickHomeMode() async {
    final picked = await AppSheet.show<WebHomeMode>(
      context: context,
      title: '主页来源',
      icon: const Icon(TablerIcons.home),
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            for (final mode in WebHomeMode.values)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Builder(
                  builder: (context) {
                    final selected = mode == _homeConfig.mode;
                    final scheme = Theme.of(context).colorScheme;
                    return Semantics(
                      selected: selected,
                      child: AppSelectionStyle.wrapRow(
                        context: context,
                        selected: selected,
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            selected: selected,
                            selectedColor: scheme.primary,
                            title: Text(
                              kWebHomeModeLabels[mode] ?? mode.name,
                              style: TextStyle(
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurface,
                              ),
                            ),
                            subtitle: Text(
                              _homeModeHint(mode),
                              style: TextStyle(
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            onTap: () => Navigator.of(context).pop(mode),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    switch (picked) {
      case WebHomeMode.builtin:
        await _saveHome(const WebHomeConfig());
      case WebHomeMode.online:
        final url = await AppSheet.showCustom<String>(
          context: context,
          builder: (_) => _HomeUrlSheet(
            initial: _homeConfig.mode == WebHomeMode.online
                ? _homeConfig.location
                : '',
          ),
        );
        if (url == null) return;
        await _saveHome(WebHomeConfig(mode: WebHomeMode.online, location: url));
      case WebHomeMode.local:
        await _pickHomeFile();
    }
  }

  String _homeModeHint(WebHomeMode mode) {
    switch (mode) {
      case WebHomeMode.builtin:
        return '内置本地 HTML，跟随 App 主题';
      case WebHomeMode.online:
        return '填写一个网址，使用在线主页或主题';
      case WebHomeMode.local:
        return '选择本机 HTML 文件，可自带样式和脚本';
    }
  }

  Future<void> _pickHomeFile() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['html', 'htm'],
    );
    if (files.isEmpty) return;
    final path = files.first.path;
    if (path == null) return;
    try {
      final saved = await importLocalHomeHtml(path);
      await _saveHome(WebHomeConfig(mode: WebHomeMode.local, location: saved));
    } catch (error) {
      AppDialogs.showError('导入主页失败：$error');
    }
  }

  Future<void> _saveHome(WebHomeConfig config) async {
    await WebHomeStore.instance.save(config);
    if (!mounted) return;
    setState(() => _homeConfig = config);
    AppDialogs.showSuccess('主页已更新');
  }

  Future<void> _saveDownloadLocation(WebDownloadLocation next) async {
    await WebDownloadLocationStore.instance.save(next);
    if (!mounted) return;
    setState(() => _downloadLocation = next);
  }

  Future<void> _pickDownloadLocation() async {
    final picked = await AppSheet.show<WebDownloadTarget>(
      context: context,
      title: '默认保存位置',
      icon: const Icon(TablerIcons.download),
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            for (final target in WebDownloadTarget.values)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Builder(
                  builder: (context) {
                    final selected = target == _downloadLocation.target;
                    final scheme = Theme.of(context).colorScheme;
                    final subtitle =
                        target == WebDownloadTarget.appDownloads
                        ? '应用私有目录，下载中心可直接打开'
                        : (_downloadLocation.label.isEmpty
                              ? '选择一个文件夹，下载后复制一份过去'
                              : _downloadLocation.label);
                    return Semantics(
                      selected: selected,
                      child: AppSelectionStyle.wrapRow(
                        context: context,
                        selected: selected,
                        child: Material(
                          type: MaterialType.transparency,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            selected: selected,
                            selectedColor: scheme.primary,
                            title: Text(
                              kWebDownloadTargetLabels[target] ?? target.name,
                              style: TextStyle(
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurface,
                              ),
                            ),
                            subtitle: Text(
                              subtitle,
                              style: TextStyle(
                                color: selected
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                            onTap: () => Navigator.of(context).pop(target),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !mounted) return;
    if (picked == WebDownloadTarget.appDownloads) {
      await _saveDownloadLocation(
        _downloadLocation.copyWith(target: WebDownloadTarget.appDownloads),
      );
      return;
    }
    final directory = await SafWorkspaceFs.pickDirectory();
    if (directory == null || !mounted) return;
    await _saveDownloadLocation(
      _downloadLocation.copyWith(
        target: WebDownloadTarget.safDirectory,
        treeUri: directory.uri,
        label: directory.name,
      ),
    );
  }

  Future<void> _clearData() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清除浏览数据',
      message:
          '将清除所有网站的 Cookie、本地存储与缓存。'
          '所有站点（包括 AI 网页工具）都会退出登录，且不可恢复。',
      confirmText: '清除',
      isDangerous: true,
    );
    if (ok != true) return;
    await CookieManager.instance().deleteAllCookies();
    await WebStorageManager.instance().deleteAllData();
    await InAppWebViewController.clearAllCache();
    await BrowserSessionStore.instance.clear();
    if (mounted) AppDialogs.showSuccess('浏览数据已清除');
  }

  Future<void> _reset() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '恢复默认设置',
      message: '搜索、显示、内容与隐私选项都会恢复默认值。',
      confirmText: '恢复',
    );
    if (ok != true) return;
    await WebViewSettingsStore.instance.reset();
    if (!mounted) return;
    setState(() => _settings = WebViewSettingsStore.instance.settings);
    AppDialogs.showSuccess('已恢复默认设置');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('浏览器设置')),
      body: !_ready
          ? const Center(child: AppLoading())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.xxl,
              ),
              children: [
                _SectionCard(
                  icon: TablerIcons.search,
                  title: '搜索',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('默认搜索引擎'),
                      subtitle: Text(
                        kSearchEngineLabels[_settings.searchEngine] ??
                            _settings.searchEngine.name,
                      ),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: _pickEngine,
                    ),
                    if (_settings.searchEngine == WebSearchEngine.custom)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('自定义搜索地址'),
                        subtitle: Text(
                          _settings.customSearchTemplate.isEmpty
                              ? '未设置（暂用必应）'
                              : _settings.customSearchTemplate,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: const Icon(
                          TablerIcons.chevron_right,
                          size: 18,
                        ),
                        onTap: _editCustomTemplate,
                      ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('地址栏可检索'),
                      subtitle: Text(_searchSourcesSummary()),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: _editSearchSources,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.home,
                  title: '主页',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('主页来源'),
                      subtitle: Text(
                        _homeConfig.mode == WebHomeMode.builtin ||
                                !_homeConfig.isUsable
                            ? '内置主页'
                            : '${kWebHomeModeLabels[_homeConfig.mode] ?? ''}'
                                  ' · ${_homeConfig.trimmedLocation}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: _pickHomeMode,
                    ),
                    Text(
                      '主页是一个独立的 HTML 文件，可以换成在线主题或本机页面。'
                      '页面通过 gstoreHome 通道拿到常用网站、书签和主题色。',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.palette,
                  title: '显示',
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('夜间模式'),
                      subtitle: const Text('对网页做智能反色，换页后保持'),
                      value: _settings.nightMode,
                      onChanged: (v) =>
                          _update(_settings.copyWith(nightMode: v)),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('电脑模式'),
                      subtitle: const Text('使用桌面浏览器标识，页面按桌面版渲染'),
                      value: _settings.desktopMode,
                      onChanged: (v) => _update(
                        _settings.copyWith(
                          desktopMode: v,
                          // 电脑模式与自定义 UA 互斥。
                          userAgent: v ? '' : null,
                        ),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('网站主题色'),
                      subtitle: const Text('底栏和状态栏用网页自己的颜色，取到什么用什么'),
                      value: _settings.siteColorEnabled,
                      onChanged: (v) =>
                          _update(_settings.copyWith(siteColorEnabled: v)),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('字体大小'),
                      subtitle: Slider(
                        value: _settings.textZoom.toDouble(),
                        min: 70,
                        max: 200,
                        divisions: 13,
                        label: '${_settings.textZoom}%',
                        onChanged: (v) =>
                            _update(_settings.copyWith(textZoom: v.round())),
                      ),
                      trailing: Text(
                        '${_settings.textZoom}%',
                        style: textTheme.labelLarge,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.user,
                  title: '浏览器标识（UA）',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('当前 UA'),
                      subtitle: Text(
                        '${_settings.userAgentLabel}\n'
                        '${_settings.effectiveUserAgent ?? '系统默认'}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: _pickUserAgent,
                    ),
                    Text(
                      '内置 Android / iOS / HarmonyOS 预设，可长按复制，也可添加自定义 UA。'
                      '自定义 UA 会覆盖电脑模式。',
                      style: textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.code,
                  title: '扩展',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('用户脚本'),
                      subtitle: Text(
                        _scriptCount == 0 ? '未安装' : '已安装 $_scriptCount 个',
                      ),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: () async {
                        await context.push(AppRoute.webViewUserscripts);
                        if (!mounted) return;
                        await WebUserScriptStore.instance.load(force: true);
                        if (!mounted) return;
                        setState(() {
                          _scriptCount =
                              WebUserScriptStore.instance.scripts.length;
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.download,
                  title: '下载',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('默认保存位置'),
                      subtitle: Text(_downloadLocation.displayLabel),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: _pickDownloadLocation,
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('每次下载询问'),
                      subtitle: const Text('关闭后直接使用默认位置'),
                      value: _downloadLocation.askEachTime,
                      onChanged: (value) => _saveDownloadLocation(
                        _downloadLocation.copyWith(askEachTime: value),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.photo,
                  title: '内容',
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('加载图片'),
                      subtitle: const Text('关闭后进入无图模式，省流量'),
                      value: _settings.loadImages,
                      onChanged: (v) =>
                          _update(_settings.copyWith(loadImages: v)),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('JavaScript'),
                      subtitle: const Text('关闭后部分网站无法正常显示'),
                      value: _settings.javaScriptEnabled,
                      onChanged: (v) =>
                          _update(_settings.copyWith(javaScriptEnabled: v)),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.shield,
                  title: '隐私与数据',
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('缓存'),
                      subtitle: const Text('关闭后每次都会重新下载页面资源'),
                      value: _settings.cacheEnabled,
                      onChanged: (v) =>
                          _update(_settings.copyWith(cacheEnabled: v)),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('第三方 Cookie'),
                      subtitle: const Text('部分站点的登录/嵌入内容依赖它'),
                      value: _settings.thirdPartyCookies,
                      onChanged: (v) =>
                          _update(_settings.copyWith(thirdPartyCookies: v)),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('网站权限'),
                      subtitle: const Text('按域名管理摄像头 / 麦克风 / 定位授权'),
                      trailing: const Icon(TablerIcons.chevron_right, size: 18),
                      onTap: () => context.push(AppRoute.sitePermissions),
                    ),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(
                        TablerIcons.trash,
                        color: scheme.error,
                        size: 20,
                      ),
                      title: Text(
                        '清除浏览数据',
                        style: TextStyle(color: scheme.error),
                      ),
                      subtitle: const Text('Cookie / 本地存储 / 缓存'),
                      onTap: _clearData,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _SectionCard(
                  icon: TablerIcons.settings,
                  title: '其他',
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('恢复默认设置'),
                      subtitle: const Text('不会删除历史记录和书签'),
                      onTap: _reset,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  '这些设置只影响内置浏览器，不影响 App 其他网络请求与 AI 网页工具。',
                  style: textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.title,
    required this.children,
  });

  final IconData icon;
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: AppSpacing.allLG,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  icon,
                  size: AppTypography.iconMD,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// 在线主页地址输入（必须是 http/https）。
class _HomeUrlSheet extends StatefulWidget {
  const _HomeUrlSheet({required this.initial});

  final String initial;

  @override
  State<_HomeUrlSheet> createState() => _HomeUrlSheetState();
}

class _HomeUrlSheetState extends State<_HomeUrlSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    final uri = Uri.tryParse(text);
    if (uri == null ||
        uri.host.isEmpty ||
        (uri.scheme != 'http' && uri.scheme != 'https')) {
      setState(() => _error = '请输入完整的 http(s) 地址');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '在线主页',
      subtitle: '示例：https://example.com/home.html',
      icon: const Icon(TablerIcons.world),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: 'https://example.com/home.html',
              errorText: _error,
            ),
          ),
        ],
      ),
    );
  }
}

/// 自定义搜索模板输入（必须包含 `%s`，否则不允许保存）。
class _TemplateSheet extends StatefulWidget {
  const _TemplateSheet({required this.initial});

  final String initial;

  @override
  State<_TemplateSheet> createState() => _TemplateSheetState();
}

class _TemplateSheetState extends State<_TemplateSheet> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final text = _controller.text.trim();
    if (!text.contains('%s')) {
      setState(() => _error = '地址里必须包含 %s 作为关键词占位符');
      return;
    }
    final uri = Uri.tryParse(text.replaceFirst('%s', 'termux'));
    if (uri == null || uri.host.isEmpty) {
      setState(() => _error = '请输入完整的 http(s) 地址');
      return;
    }
    Navigator.of(context).pop(text);
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '自定义搜索地址',
      subtitle: '示例：https://example.com/search?q=%s',
      icon: const Icon(TablerIcons.world),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _controller,
            autofocus: true,
            keyboardType: TextInputType.url,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              hintText: 'https://example.com/search?q=%s',
              errorText: _error,
            ),
          ),
        ],
      ),
    );
  }
}

/// UA 选择弹层：系统默认 + 3 个内置预设 + 自定义 UA。
///
/// 长按任意有值的 UA 可复制；自定义 UA 可删除；「添加自定义 UA」会立即选中。
class _UserAgentSheet extends StatefulWidget {
  const _UserAgentSheet({required this.settings});

  final WebViewSettings settings;

  @override
  State<_UserAgentSheet> createState() => _UserAgentSheetState();
}

class _UserAgentSheetState extends State<_UserAgentSheet> {
  late final List<WebUserAgentEntry> _customs = List<WebUserAgentEntry>.of(
    widget.settings.customUserAgents,
  );

  void _select(WebUserAgentEntry entry) {
    Navigator.of(context).pop(
      widget.settings.copyWith(
        userAgent: entry.value,
        desktopMode: false,
        customUserAgents: _customs,
      ),
    );
  }

  Future<void> _copy(String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    AppDialogs.showSuccess('UA 已复制');
  }

  Future<void> _addCustom() async {
    final entry = await AppSheet.showCustom<WebUserAgentEntry>(
      context: context,
      builder: (_) => const _CustomUserAgentSheet(),
    );
    if (entry == null || !mounted) return;
    final next = [..._customs, entry];
    Navigator.of(context).pop(
      widget.settings.copyWith(
        userAgent: entry.value,
        desktopMode: false,
        customUserAgents: next,
      ),
    );
  }

  void _deleteCustom(WebUserAgentEntry entry) {
    final next = [
      for (final item in _customs)
        if (item.id != entry.id) item,
    ];
    final selected = widget.settings.userAgent.trim() == entry.value.trim();
    Navigator.of(context).pop(
      widget.settings.copyWith(
        userAgent: selected ? '' : null,
        desktopMode: selected ? false : null,
        customUserAgents: next,
      ),
    );
  }

  Widget _tile(
    WebUserAgentEntry entry, {
    required bool selected,
    bool removable = false,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Semantics(
        selected: selected,
        child: AppSelectionStyle.wrapRow(
          context: context,
          selected: selected,
          child: Material(
            type: MaterialType.transparency,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              selected: selected,
              selectedColor: scheme.primary,
              title: Text(
                entry.name,
                style: TextStyle(
                  color: selected ? scheme.primary : scheme.onSurface,
                ),
              ),
              subtitle: Text(
                entry.value.isEmpty ? '跟随系统 WebView' : entry.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: selected
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
              ),
              onTap: () => _select(entry),
              onLongPress: entry.value.trim().isEmpty
                  ? null
                  : () => _copy(entry.value),
              trailing: removable
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '删除自定义 UA',
                          icon: Icon(
                            TablerIcons.trash,
                            size: 18,
                            color: scheme.error,
                          ),
                          onPressed: () => _deleteCustom(entry),
                        ),
                      ],
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userAgent = widget.settings.userAgent.trim();
    final systemSelected = userAgent.isEmpty && !widget.settings.desktopMode;
    return Material(
      type: MaterialType.transparency,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _tile(
            const WebUserAgentEntry(
              id: 'system',
              name: '系统默认',
              value: '',
              builtin: true,
            ),
            selected: systemSelected,
          ),
          for (final entry in kWebUserAgentPresets)
            _tile(entry, selected: userAgent == entry.value),
          if (_customs.isNotEmpty) const Divider(height: 1),
          for (final entry in _customs)
            _tile(
              entry,
              selected: userAgent == entry.value.trim(),
              removable: true,
            ),
          const Divider(height: 1),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(TablerIcons.plus, size: 20),
            title: const Text('添加自定义 UA'),
            subtitle: const Text('保存后可随时切换/长按复制'),
            onTap: _addCustom,
          ),
        ],
      ),
    );
  }
}

/// 自定义 UA 输入：名称（可选）+ UA 字符串。
class _CustomUserAgentSheet extends StatefulWidget {
  const _CustomUserAgentSheet();

  @override
  State<_CustomUserAgentSheet> createState() => _CustomUserAgentSheetState();
}

class _CustomUserAgentSheetState extends State<_CustomUserAgentSheet> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _value = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _value.dispose();
    super.dispose();
  }

  void _submit() {
    final value = _value.text.trim();
    if (value.isEmpty) {
      setState(() => _error = 'UA 不能为空');
      return;
    }
    final name = _name.text.trim();
    Navigator.of(context).pop(
      WebUserAgentEntry(
        id: 'custom-${DateTime.now().microsecondsSinceEpoch}',
        name: name.isEmpty ? '自定义 UA' : name,
        value: value,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '添加自定义 UA',
      subtitle: '例如某个 App 的内置浏览器标识',
      icon: const Icon(TablerIcons.user_plus),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _submit, child: const Text('保存')),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _name,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: '名称（可选）',
              hintText: '例如 某 App 内嵌浏览器',
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: _value,
            minLines: 3,
            maxLines: 6,
            keyboardType: TextInputType.multiline,
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            decoration: InputDecoration(
              labelText: 'User-Agent',
              hintText: 'Mozilla/5.0 (...)',
              errorText: _error,
            ),
          ),
        ],
      ),
    );
  }
}
