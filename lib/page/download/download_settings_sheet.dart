import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/config_reactive.dart';
import 'package:gstore/page/download/widgets/local_directory_picker_sheet.dart';

/// GitHub 代理预设地址
const List<String> presetProxyHosts = [
  'https://gh-proxy.org/',
  'https://v4.gh-proxy.org/',
  'https://v6.gh-proxy.org/',
  'https://cdn.gh-proxy.org/',
  'https://axisnow.gh-proxy.org/',
];

/// 显示统一「下载设置」弹层（传输 + 存储 + 网络/代理）。
///
/// 这是全应用**唯一**的可编辑下载/代理设置入口：设置页只保留一个跳转项，
/// 下载管理页 AppBar 也打开同一个弹层，避免两处重复控件。
Future<void> showDownloadSettingsSheet(BuildContext context) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (_) => const _DownloadSettingsSheet(),
  );
}

/// 下载设置弹层主体（统一 [AppSheetScaffold] 骨架）。
class _DownloadSettingsSheet extends StatelessWidget {
  const _DownloadSettingsSheet();

  /// 分组标题（主题色 + 半粗，带轻微上下留白）
  Widget _sectionLabel(BuildContext context, String title) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md, bottom: AppSpacing.sm),
      child: Text(
        title,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: AppTypography.weightSemiBold,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppSheetScaffold(
      title: '下载设置',
      subtitle: '传输、存储与代理设置',
      icon: const Icon(TablerIcons.adjustments),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('完成'),
        ),
      ],
      // Material 承载 ListTile 的底色与水波纹：AppSheetScaffold 外层是带底色的
      // DecoratedBox，若不在此处提供 Material，ListTile 会命中框架的
      // 「背景/水波纹不可见」断言（debug 下直接报错）。
      content: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sectionLabel(context, '传输'),
            // 多段下载开关
            const ConfigReactive(
              keys: <String>{ConfigKeys.downloadMultiSegmentEnabled},
              child: _MultiSegmentDownloadTile(),
            ),
            const Divider(height: 1),
            // 最大并发下载数
            const ConfigReactive(
              keys: <String>{ConfigKeys.downloadMaxConcurrent},
              child: _MaxConcurrentDownloadTile(),
            ),
            const Divider(height: 1),
            // 仅WiFi下载
            const ConfigReactive(
              keys: <String>{ConfigKeys.downloadWifiOnly},
              child: _WifiOnlyDownloadTile(),
            ),
            const Divider(height: 1),
            // 最大重试次数
            const ConfigReactive(
              keys: <String>{ConfigKeys.downloadMaxRetries},
              child: _MaxRetryCountTile(),
            ),
            const SizedBox(height: AppSpacing.xl),
            _sectionLabel(context, '存储'),
            // 下载目录（应用私有目录 / 自定义子目录 / 外部目录）
            const ConfigReactive(
              keys: <String>{
                ConfigKeys.downloadDirectoryMode,
                ConfigKeys.downloadDirectorySubdir,
                ConfigKeys.downloadDirectoryExternalPath,
              },
              child: _DownloadDirectoryTile(),
            ),
            const SizedBox(height: AppSpacing.xl),
            _sectionLabel(context, '网络'),
            const _GitHubProxySection(),
          ],
        ),
      ),
    );
  }
}

/// GitHub 代理内联区块（不再嵌套二级弹层）。
///
/// 复刻原设置页代理弹层的交互：输入框/预设下拉即生效，单独「应用代理」
/// 按钮归一化保存；「下载自动使用代理」开关在代理前缀为空时置灰。
class _GitHubProxySection extends StatefulWidget {
  const _GitHubProxySection();

  @override
  State<_GitHubProxySection> createState() => _GitHubProxySectionState();
}

class _GitHubProxySectionState extends State<_GitHubProxySection> {
  late final TextEditingController _controller = TextEditingController(
    text: getProxy(),
  );
  bool _autoProxyEnabled = true;
  bool _loaded = false;

  /// 最近一次已应用的代理值（归一化后）；用于判断「应用代理」是否可点。
  late String _appliedProxy = _normalizeProxy(getProxy());

  /// 归一化：trim；非空时补尾部 '/'；空串表示不使用代理。
  static String _normalizeProxy(String raw) {
    final value = raw.trim();
    if (value.isNotEmpty && !value.endsWith('/')) {
      return '$value/';
    }
    return value;
  }

  /// 输入框内容是否与已应用值不同（决定「应用代理」置灰/高亮）。
  bool get _hasProxyChanges =>
      _normalizeProxy(_controller.text) != _appliedProxy;

  void _onProxyTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onProxyTextChanged);
    _loadAutoProxy();
  }

  Future<void> _loadAutoProxy() async {
    try {
      _autoProxyEnabled =
          await ConfigService.instance.getT<bool>(
            ConfigKeys.downloadAutoProxyEnabled,
          ) ??
          true;
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取下载自动代理开关失败 - $e');
      _autoProxyEnabled = true;
    }
    if (mounted) {
      setState(() => _loaded = true);
    } else {
      _loaded = true;
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onProxyTextChanged);
    _controller.dispose();
    super.dispose();
  }

  /// 归一化（trim；非空补尾部 '/'；空串 = 禁用）并立即持久化。
  Future<void> _applyProxy() async {
    final value = _normalizeProxy(_controller.text);
    // 空串表示「显式禁用代理」；不能用 null（null 会清除配置并回退默认代理）。
    await updateProxy(value);
    if (!mounted) return;
    _appliedProxy = value;
    if (_controller.text != value) {
      _controller.text = value;
    }
    setState(() {});
    AppDialogs.showInfo(value.isEmpty ? '已禁用 GitHub 代理' : '代理已更新: $value');
  }

  /// 保存「下载自动使用代理」开关（乐观更新，失败回滚）。
  Future<void> _setAutoProxy(bool enabled) async {
    final previous = _autoProxyEnabled;
    setState(() => _autoProxyEnabled = enabled);
    try {
      final result = await ConfigService.instance.set(
        ConfigKeys.downloadAutoProxyEnabled,
        enabled,
        source: ConfigChangeSource.user,
      );
      if (!result.success) {
        if (!mounted) return;
        setState(() => _autoProxyEnabled = previous);
        AppDialogs.showError(result.message);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _autoProxyEnabled = previous);
      AppDialogs.showError('保存下载自动代理开关失败: $e');
    }
  }

  /// 选中预设：立即生效并同步「已应用值」（按钮回到置灰态）。
  void _selectPreset(String value) {
    _controller.text = value;
    _appliedProxy = _normalizeProxy(value);
    unawaited(updateProxy(value));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(
              'GitHub 代理',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: AppTypography.weightSemiBold,
              ),
            ),
            const Spacer(),
            // 未修改时置灰不可点；输入变化后才高亮可点。
            TextButton(
              key: const Key('download_settings_apply_proxy'),
              onPressed: _hasProxyChanges ? _applyProxy : null,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
              ),
              child: const Text('应用代理'),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '设置 GitHub 相关下载的代理前缀，用于加速国内访问；留空表示不使用代理。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        // 代理输入框：点击只聚焦编辑；仅右侧箭头弹出预设列表。
        // 背景由外层 Container 绘制（TextField 自身 filled=false → 输入内容
        // 不再被 4px 的 filled 内缩偏移，严格与标题左对齐）。
        Container(
          decoration: BoxDecoration(
            color: scheme.inputFill,
            borderRadius: BorderRadius.circular(AppRadius.circle),
          ),
          child: TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _applyProxy(),
            decoration: InputDecoration(
              hintText: 'https://gh-proxy.org/',
              hintStyle: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
              filled: false,
              // 主题默认给 enabled/focused 配了 OutlineInputBorder，这里必须
              // 逐个置 none，否则仍会画出边框。
              border: InputBorder.none,
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              disabledBorder: InputBorder.none,
              errorBorder: InputBorder.none,
              focusedErrorBorder: InputBorder.none,
              // 左侧不缩进：输入内容与「GitHub 代理」标题左对齐。
              contentPadding: const EdgeInsets.only(
                right: AppSpacing.sm,
                top: AppSpacing.md,
                bottom: AppSpacing.md,
              ),
              suffixIcon: PopupMenuButton<String>(
                tooltip: '选择预设代理',
                icon: Icon(
                  TablerIcons.chevron_down,
                  color: scheme.onSurfaceVariant,
                ),
                onSelected: _selectPreset,
                itemBuilder: (context) => [
                  for (final host in presetProxyHosts)
                    PopupMenuItem<String>(
                      value: host,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_controller.text == host)
                            Text(
                              '✅ ',
                              style: theme.textTheme.bodyMedium,
                            ),
                          Flexible(
                            child: Text(host, overflow: TextOverflow.ellipsis),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        // 下载自动套代理开关：代理前缀为空时置灰（不修改已保存开关值）。
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) {
            final hasProxy = value.text.trim().isNotEmpty;
            return SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('下载自动使用代理'),
              subtitle: const Text('开启后下载服务会自动为 GitHub 资源添加代理前缀；关闭则使用原始地址'),
              value: _autoProxyEnabled,
              onChanged: (hasProxy && _loaded) ? _setAutoProxy : null,
            );
          },
        ),
      ],
    );
  }
}

/// 多段下载开关 Tile
///
/// 控制是否启用多段并行下载（自适应分段，可显著加速大文件下载）。
/// 弱网/网络不稳定时可关闭，回退为单连接下载。
class _MultiSegmentDownloadTile extends StatefulWidget {
  const _MultiSegmentDownloadTile();

  @override
  State<_MultiSegmentDownloadTile> createState() =>
      _MultiSegmentDownloadTileState();
}

class _MultiSegmentDownloadTileState extends State<_MultiSegmentDownloadTile> {
  bool _enabled = true;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final enabled = await ConfigService.instance.getT<bool>(
        ConfigKeys.downloadMultiSegmentEnabled,
      );
      if (mounted) {
        setState(() {
          _enabled = enabled ?? true;
          _loaded = true;
        });
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取多段下载配置失败 - $e');
      if (mounted) {
        setState(() {
          _enabled = true;
          _loaded = true;
        });
      }
    }
  }

  Future<void> _toggle(bool value) async {
    setState(() => _enabled = value);
    try {
      final result = await ConfigService.instance.set(
        ConfigKeys.downloadMultiSegmentEnabled,
        value,
        source: ConfigChangeSource.user,
      );
      if (result.success) {
        appLog.info('DownloadSettingsSheet: 多段下载已${value ? "开启" : "关闭"}');
      } else {
        debugPrint('DownloadSettingsSheet: 保存多段下载配置失败 - ${result.message}');
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 保存多段下载配置失败 - $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: Icon(
        TablerIcons.route,
        size: AppTypography.iconMD,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: const Text('多段下载'),
      subtitle: const Text('自适应分段并行下载（最大 8 段），大文件下载更快。弱网或不稳定时可关闭'),
      value: _enabled,
      onChanged: _loaded ? _toggle : null,
    );
  }
}

/// 最大并发下载数 Tile
///
/// 滑块控制同时下载的最大任务数（范围 1-10），
/// 多任务同时下载可提高总带宽利用率，但过高可能导致网络拥塞。
class _MaxConcurrentDownloadTile extends StatefulWidget {
  const _MaxConcurrentDownloadTile();

  @override
  State<_MaxConcurrentDownloadTile> createState() =>
      _MaxConcurrentDownloadTileState();
}

class _MaxConcurrentDownloadTileState
    extends State<_MaxConcurrentDownloadTile> {
  int _value = 3;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await ConfigService.instance.getT<int>(
        ConfigKeys.downloadMaxConcurrent,
      );
      if (mounted) {
        setState(() {
          _value = value ?? 3;
          _loaded = true;
        });
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取并发数配置失败 - $e');
      if (mounted) {
        setState(() {
          _value = 3;
          _loaded = true;
        });
      }
    }
  }

  Future<void> _update(int value) async {
    // 滑块已限定 1-10；这里再 clamp 一次，避免程序化调用写入越界值
    // （ConfigService 仍会按注册表范围校验并拒绝非法写入）。
    final clamped = value.clamp(1, 10);
    setState(() => _value = clamped);
    try {
      final result = await ConfigService.instance.set(
        ConfigKeys.downloadMaxConcurrent,
        clamped,
        source: ConfigChangeSource.user,
      );
      if (!result.success) {
        debugPrint('DownloadSettingsSheet: 保存并发数配置失败 - ${result.message}');
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 保存并发数配置失败 - $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        TablerIcons.download,
        size: AppTypography.iconMD,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: const Text('最大并发下载数'),
      subtitle: Text('同时下载的最大任务数: $_value'),
      trailing: SizedBox(
        width: 150,
        child: Row(
          children: [
            Expanded(
              child: Slider(
                value: _value.toDouble(),
                min: 1,
                max: 10,
                divisions: 9,
                label: '$_value',
                onChanged: _loaded ? (v) => _update(v.round()) : null,
              ),
            ),
            Text('$_value', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

/// 仅WiFi下载 Tile
///
/// 开关控制是否仅在 WiFi 环境下下载，
/// 开启后可避免消耗移动数据流量。
///
/// **已知 UI-only 设置**：`download.wifi_only` 是 Dart 侧偏好，Rust 下载引擎
/// 当前不消费该键（见 `gstore_mod_download/src/config/mod.rs`）；此处仅负责
/// 通过 [ConfigService] 持久化，供下载入口/后续消费方读取。不要静默删除键或
/// Tile——迁移工具与备份仍需要它。
class _WifiOnlyDownloadTile extends StatefulWidget {
  const _WifiOnlyDownloadTile();

  @override
  State<_WifiOnlyDownloadTile> createState() => _WifiOnlyDownloadTileState();
}

class _WifiOnlyDownloadTileState extends State<_WifiOnlyDownloadTile> {
  bool _enabled = false;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final enabled = await ConfigService.instance.getT<bool>(
        ConfigKeys.downloadWifiOnly,
      );
      if (mounted) {
        setState(() {
          _enabled = enabled ?? false;
          _loaded = true;
        });
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取WiFi-only配置失败 - $e');
      if (mounted) {
        setState(() {
          _enabled = false;
          _loaded = true;
        });
      }
    }
  }

  Future<void> _toggle(bool value) async {
    setState(() => _enabled = value);
    try {
      final result = await ConfigService.instance.set(
        ConfigKeys.downloadWifiOnly,
        value,
        source: ConfigChangeSource.user,
      );
      if (!result.success) {
        debugPrint(
          'DownloadSettingsSheet: 保存WiFi-only配置失败 - ${result.message}',
        );
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 保存WiFi-only配置失败 - $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      secondary: Icon(
        TablerIcons.wifi,
        size: AppTypography.iconMD,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: const Text('仅WiFi下载'),
      subtitle: const Text('开启后仅在WiFi环境下下载，避免消耗移动数据'),
      value: _enabled,
      onChanged: _loaded ? _toggle : null,
    );
  }
}

/// 最大重试次数 Tile
///
/// 滑块控制下载失败后的自动重试次数（范围 0-5），
/// 设为 0 表示不重试，较高的重试次数可提高弱网环境下的成功率。
class _MaxRetryCountTile extends StatefulWidget {
  const _MaxRetryCountTile();

  @override
  State<_MaxRetryCountTile> createState() => _MaxRetryCountTileState();
}

class _MaxRetryCountTileState extends State<_MaxRetryCountTile> {
  int _value = 3;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await ConfigService.instance.getT<int>(
        ConfigKeys.downloadMaxRetries,
      );
      if (mounted) {
        setState(() {
          _value = value ?? 3;
          _loaded = true;
        });
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取重试次数配置失败 - $e');
      if (mounted) {
        setState(() {
          _value = 3;
          _loaded = true;
        });
      }
    }
  }

  Future<void> _update(int value) async {
    // 滑块已限定 0-5；这里再 clamp 一次，避免程序化调用写入越界值
    // （ConfigService 仍会按注册表范围校验并拒绝非法写入）。
    final clamped = value.clamp(0, 5);
    setState(() => _value = clamped);
    try {
      final result = await ConfigService.instance.set(
        ConfigKeys.downloadMaxRetries,
        clamped,
        source: ConfigChangeSource.user,
      );
      if (!result.success) {
        debugPrint('DownloadSettingsSheet: 保存重试次数配置失败 - ${result.message}');
      }
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 保存重试次数配置失败 - $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        TablerIcons.reload,
        size: AppTypography.iconMD,
        color: Theme.of(context).colorScheme.primary,
      ),
      title: const Text('最大重试次数'),
      subtitle: Text('下载失败后自动重试: $_value 次'),
      trailing: SizedBox(
        width: 150,
        child: Row(
          children: [
            Expanded(
              child: Slider(
                value: _value.toDouble(),
                min: 0,
                max: 5,
                divisions: 5,
                label: '$_value',
                onChanged: _loaded ? (v) => _update(v.round()) : null,
              ),
            ),
            Text('$_value', style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }
}

/// 下载目录模式常量（与配置枚举/解析器约定保持一致）。
const String _downloadDirectoryModeAppDefault = 'app_default';
const String _downloadDirectoryModeAppSubdir = 'app_subdir';
const String _downloadDirectoryModeExternalApp = 'external_app';
const String _downloadDirectoryModeExternalPath = 'external_path';

String _normalizeDownloadDirectoryMode(String raw) {
  switch (raw) {
    case _downloadDirectoryModeAppSubdir:
    case _downloadDirectoryModeExternalApp:
    case _downloadDirectoryModeExternalPath:
      return raw;
    default:
      return _downloadDirectoryModeAppDefault;
  }
}

String _downloadStorageErrorMessage(Object error) {
  if (error is LocalStorageException) {
    final message = error.message.trim();
    if (message.isNotEmpty) return message;
    switch (error.code) {
      case 'invalid_path':
        return '路径无效';
      case 'not_absolute':
        return '必须是绝对路径';
      case 'protected_path':
        return '系统保护目录不可选择';
      case 'permission_required':
        return '需要授予存储权限';
      case 'not_writable':
        return '目录不可写';
      case 'not_found':
        return '目录不存在';
      case 'not_directory':
        return '目标不是文件夹';
      case 'already_exists':
        return '文件夹已存在';
      case 'invalid_name':
        return '文件夹名称无效';
      case 'io_error':
        return '读写目录失败';
      case 'timeout':
        return '操作超时，请重试';
      case 'no_activity':
        return '无法打开系统权限设置';
      case 'unsupported':
        return '当前平台不支持此操作';
      default:
        return '存储操作失败（${error.code}）';
    }
  }
  return error.toString();
}

/// 下载目录 Tile
///
/// 展示当前下载目录模式与解析后的实际保存路径；点击打开统一底部弹层选择
/// 「应用私有目录（默认）」「应用私有目录下的自定义子目录」「应用专属外部
/// 目录」或「自定义外部目录」。
class _DownloadDirectoryTile extends StatefulWidget {
  const _DownloadDirectoryTile();

  @override
  State<_DownloadDirectoryTile> createState() => _DownloadDirectoryTileState();
}

class _DownloadDirectoryTileState extends State<_DownloadDirectoryTile> {
  String _mode = _downloadDirectoryModeAppDefault;
  String _subdir = '';
  String _externalPath = '';
  ResolvedDownloadDirectory? _resolved;
  String? _loadError;
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final seq = ++_loadSeq;
    try {
      final mode =
          await ConfigService.instance.getT<String>(
            ConfigKeys.downloadDirectoryMode,
          ) ??
          _downloadDirectoryModeAppDefault;
      final subdir =
          await ConfigService.instance.getT<String>(
            ConfigKeys.downloadDirectorySubdir,
          ) ??
          '';
      final externalPath =
          await ConfigService.instance.getT<String>(
            ConfigKeys.downloadDirectoryExternalPath,
          ) ??
          '';
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _mode = _normalizeDownloadDirectoryMode(mode);
        _subdir = subdir;
        _externalPath = externalPath.trim();
      });
      final resolved = await DownloadDirectoryResolver.instance.resolve();
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _resolved = resolved;
        _loadError = null;
      });
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 解析下载目录失败 - $e');
      if (!mounted || seq != _loadSeq) return;
      setState(() {
        _resolved = null;
        _loadError = '无法解析当前下载目录：$e';
      });
    }
  }

  String get _modeLabel {
    switch (_mode) {
      case _downloadDirectoryModeAppSubdir:
        if (_subdir.trim().isNotEmpty) {
          return '应用私有目录 / ${_subdir.trim()}';
        }
        return '应用私有目录（默认）';
      case _downloadDirectoryModeExternalApp:
        return '应用专属外部目录';
      case _downloadDirectoryModeExternalPath:
        return '外部目录';
      default:
        return '应用私有目录（默认）';
    }
  }

  Future<void> _openPicker() async {
    final saved = await AppSheet.showCustom<bool>(
      context: context,
      builder: (_) => _DownloadDirectoryPickerSheet(
        initialMode: _mode,
        initialSubdir: _subdir,
        initialExternalPath: _externalPath,
      ),
    );
    if (!mounted || saved != true) return;
    // ConfigReactive 会在配置变更后重建本子树；这里无需手动 reload。
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final resolved = _resolved;
    final warning = resolved?.usedFallback == true
        ? (resolved?.warning ?? '配置的目录不可用，已回退到应用私有默认目录')
        : null;
    final path = resolved?.baseDir;

    return ListTile(
      key: const Key('download_directory_tile'),
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        TablerIcons.folder,
        size: AppTypography.iconMD,
        color: scheme.primary,
      ),
      title: const Text('下载目录'),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(_modeLabel),
          if (path != null && path.isNotEmpty)
            Text(
              path,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else if (_loadError != null)
            Text(
              _loadError!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          if (warning != null)
            Text(
              warning,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
        ],
      ),
      trailing: Icon(
        TablerIcons.chevron_right,
        size: AppTypography.iconSM,
        color: scheme.onSurfaceVariant,
      ),
      onTap: _openPicker,
    );
  }
}

/// 下载目录选择器（统一底部弹层，经 [AppSheet.showCustom] 打开）。
class _DownloadDirectoryPickerSheet extends StatefulWidget {
  const _DownloadDirectoryPickerSheet({
    required this.initialMode,
    required this.initialSubdir,
    required this.initialExternalPath,
  });

  final String initialMode;
  final String initialSubdir;
  final String initialExternalPath;

  @override
  State<_DownloadDirectoryPickerSheet> createState() =>
      _DownloadDirectoryPickerSheetState();
}

class _DownloadDirectoryPickerSheetState
    extends State<_DownloadDirectoryPickerSheet>
    with WidgetsBindingObserver {
  late String _mode;
  late String _externalPath;
  late final TextEditingController _subdirController;
  String? _error;
  ResolvedDownloadDirectory? _preview;
  String? _previewError;
  bool _previewLoading = true;
  bool _saving = false;
  int _previewSeq = 0;

  StorageLayout? _layout;
  bool _layoutLoading = false;
  String? _layoutError;
  int _layoutSeq = 0;
  bool _requestingPermission = false;
  bool _choosingExternal = false;
  Timer? _permissionRecheckTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _mode = _normalizeDownloadDirectoryMode(widget.initialMode);
    _externalPath = widget.initialExternalPath.trim();
    _subdirController = TextEditingController(text: widget.initialSubdir);
    _subdirController.addListener(_onSubdirChanged);
    if (_mode == _downloadDirectoryModeAppSubdir) {
      final validation = DownloadDirectoryResolver.validateSubdir(
        _subdirController.text,
      );
      _error = validation.valid ? null : validation.error;
    }
    unawaited(_loadLayout(notify: false));
    unawaited(_refreshPreview(notify: false));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _permissionRecheckTimer?.cancel();
    _subdirController.removeListener(_onSubdirChanged);
    _subdirController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (_mode != _downloadDirectoryModeExternalPath) return;
    unawaited(_handleResumed());
  }

  Future<void> _handleResumed() async {
    await _loadLayout(notify: false);
    if (!mounted || _mode != _downloadDirectoryModeExternalPath) return;
    unawaited(_refreshPreview());
    if (_layout?.hasSharedStorageAccess == true ||
        _externalPath.trim().isEmpty) {
      _permissionRecheckTimer?.cancel();
      _permissionRecheckTimer = null;
      return;
    }
    _permissionRecheckTimer?.cancel();
    _permissionRecheckTimer = Timer(const Duration(milliseconds: 250), () {
      if (!mounted || _mode != _downloadDirectoryModeExternalPath) return;
      unawaited(_loadLayout(notify: false));
      unawaited(_refreshPreview());
    });
  }

  Future<void> _loadLayout({bool notify = true}) async {
    final seq = ++_layoutSeq;
    if (notify && mounted) {
      setState(() {
        _layoutLoading = true;
        _layoutError = null;
      });
    }
    try {
      final layout = await DownloadStoragePlatform.instance.getLayout();
      if (!mounted || seq != _layoutSeq) return;
      setState(() {
        _layout = layout;
        _layoutLoading = false;
        _layoutError = null;
      });
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 读取存储权限布局失败 - $e');
      if (!mounted || seq != _layoutSeq) return;
      setState(() {
        _layoutLoading = false;
        _layoutError = _downloadStorageErrorMessage(e);
      });
    }
  }

  Future<void> _requestSharedStoragePermission() async {
    if (_requestingPermission) return;
    setState(() => _requestingPermission = true);
    try {
      final granted =
          await DownloadStoragePlatform.instance.requestSharedStorageAccess();
      if (!mounted) return;
      await _loadLayout(notify: false);
      if (!mounted) return;
      if (_mode == _downloadDirectoryModeExternalPath) {
        unawaited(_refreshPreview());
      }
      if (granted || (_layout?.hasSharedStorageAccess ?? false)) {
        _permissionRecheckTimer?.cancel();
        _permissionRecheckTimer = null;
      } else {
        _permissionRecheckTimer?.cancel();
        _permissionRecheckTimer = Timer(const Duration(milliseconds: 400), () {
          if (!mounted || _mode != _downloadDirectoryModeExternalPath) return;
          unawaited(_loadLayout(notify: false));
          unawaited(_refreshPreview());
        });
      }
    } catch (e) {
      if (!mounted) return;
      AppDialogs.showError(
        '请求存储权限失败：${_downloadStorageErrorMessage(e)}',
        context: context,
      );
    } finally {
      if (mounted) setState(() => _requestingPermission = false);
    }
  }

  Future<void> _chooseExternalDirectory() async {
    if (_choosingExternal || _saving) return;
    setState(() => _choosingExternal = true);
    try {
      final picked = await showLocalDirectoryPickerSheet(
        context,
        initialPath: _externalPath.trim().isEmpty ? null : _externalPath.trim(),
      );
      if (!mounted || picked == null) return;
      final canonical = picked.trim();
      if (canonical.isEmpty) return;
      setState(() {
        _externalPath = canonical;
        _preview = null;
        _previewError = null;
      });
      await _loadLayout(notify: false);
      if (!mounted) return;
      await _refreshPreview();
    } finally {
      if (mounted) setState(() => _choosingExternal = false);
    }
  }

  void _onSubdirChanged() {
    if (!mounted || _mode != _downloadDirectoryModeAppSubdir) return;
    final validation = DownloadDirectoryResolver.validateSubdir(
      _subdirController.text,
    );
    if (!validation.valid) {
      _previewSeq++;
    }
    setState(() {
      _error = validation.valid ? null : validation.error;
      if (!validation.valid) {
        _preview = null;
        _previewError = null;
        _previewLoading = false;
      }
    });
    if (validation.valid) {
      unawaited(_refreshPreview());
    }
  }

  void _selectMode(String mode) {
    final normalized = _normalizeDownloadDirectoryMode(mode);
    if (_mode == normalized) return;
    final validation = normalized == _downloadDirectoryModeAppSubdir
        ? DownloadDirectoryResolver.validateSubdir(_subdirController.text)
        : null;
    setState(() {
      _mode = normalized;
      _error = validation == null || validation.valid ? null : validation.error;
      _preview = null;
      _previewError = null;
    });
    if (normalized == _downloadDirectoryModeExternalApp ||
        normalized == _downloadDirectoryModeExternalPath) {
      unawaited(_loadLayout(notify: true));
    }
    unawaited(_refreshPreview());
  }

  Future<void> _refreshPreview({bool notify = true}) async {
    final seq = ++_previewSeq;
    final mode = _mode;
    var subdir = '';
    var externalPath = '';
    if (mode == _downloadDirectoryModeAppSubdir) {
      final validation = DownloadDirectoryResolver.validateSubdir(
        _subdirController.text,
      );
      if (!validation.valid) {
        if (!mounted || seq != _previewSeq) return;
        setState(() {
          _preview = null;
          _previewError = null;
          _previewLoading = false;
        });
        return;
      }
      subdir = validation.normalizedSubdir;
    } else if (mode == _downloadDirectoryModeExternalPath) {
      externalPath = _externalPath.trim();
      if (externalPath.isEmpty) {
        if (!mounted || seq != _previewSeq) return;
        setState(() {
          _preview = null;
          _previewError = null;
          _previewLoading = false;
        });
        return;
      }
    }
    if (notify && mounted && seq == _previewSeq) {
      setState(() {
        _previewLoading = true;
        _previewError = null;
      });
    }
    try {
      final resolved = await DownloadDirectoryResolver.instance
          .resolveForConfig(
            mode: mode,
            subdir: subdir,
            externalPath: externalPath,
          );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = resolved;
        _previewError = null;
        _previewLoading = false;
      });
    } catch (e) {
      debugPrint('DownloadSettingsSheet: 预览下载目录失败 - $e');
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _preview = null;
        _previewError = '无法解析目录预览：$e';
        _previewLoading = false;
      });
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    final mode = _mode;
    var normalized = '';
    var persistedExternal = _externalPath.trim();
    String? canonicalExternal;
    if (mode == _downloadDirectoryModeAppSubdir) {
      final validation = DownloadDirectoryResolver.validateSubdir(
        _subdirController.text,
      );
      if (!validation.valid) {
        setState(() => _error = validation.error);
        return;
      }
      normalized = validation.normalizedSubdir;
    } else if (mode == _downloadDirectoryModeExternalPath) {
      final raw = _externalPath.trim();
      if (raw.isEmpty) {
        AppDialogs.showError('请先选择外部目录', context: context);
        return;
      }
      try {
        final canonical = (await DownloadStoragePlatform.instance
                .prepareDirectory(raw))
            .trim();
        if (canonical.isEmpty) {
          throw const LocalStorageException('io_error', '无法校验外部目录');
        }
        canonicalExternal = canonical;
        persistedExternal = canonical;
      } on LocalStorageException catch (e) {
        if (!mounted) return;
        if (e.code == 'permission_required') {
          unawaited(_loadLayout(notify: false));
        }
        AppDialogs.showError(
          _downloadStorageErrorMessage(e),
          context: context,
        );
        return;
      } catch (e) {
        if (!mounted) return;
        AppDialogs.showError(
          '无法校验外部目录：${_downloadStorageErrorMessage(e)}',
          context: context,
        );
        return;
      }
      if (mounted) {
        setState(() => _externalPath = persistedExternal);
      }
    } else if (mode == _downloadDirectoryModeExternalApp) {
      try {
        final resolved = await DownloadDirectoryResolver.instance
            .resolveForConfig(mode: _downloadDirectoryModeExternalApp);
        if (!mounted) return;
        if (resolved.usedFallback ||
            resolved.mode != DownloadDirectoryMode.externalApp ||
            resolved.baseDir.trim().isEmpty) {
          AppDialogs.showError(
            resolved.warning ?? '应用专属外部目录不可用',
            context: context,
          );
          return;
        }
      } catch (e) {
        if (!mounted) return;
        AppDialogs.showError(
          '无法校验应用专属外部目录：${_downloadStorageErrorMessage(e)}',
          context: context,
        );
        return;
      }
    }
    await _persist(
      mode: mode,
      normalizedSubdir: normalized,
      externalPath: persistedExternal,
      canonicalExternalPath: canonicalExternal,
    );
  }

  Future<void> _reset() async {
    if (_saving) return;
    await _persist(
      mode: _downloadDirectoryModeAppDefault,
      normalizedSubdir: '',
      externalPath: _externalPath.trim(),
    );
  }

  Future<void> _persist({
    required String mode,
    required String normalizedSubdir,
    required String externalPath,
    String? canonicalExternalPath,
  }) async {
    setState(() => _saving = true);
    try {
      // 先写子目录、再写外部路径、最后写模式：避免半更新状态被短暂解析。
      final subdirResult = await ConfigService.instance.set(
        ConfigKeys.downloadDirectorySubdir,
        normalizedSubdir,
        source: ConfigChangeSource.user,
      );
      if (!subdirResult.success) {
        if (!mounted) return;
        setState(() => _saving = false);
        AppDialogs.showError(subdirResult.message, context: context);
        return;
      }
      final externalResult = await ConfigService.instance.set(
        ConfigKeys.downloadDirectoryExternalPath,
        externalPath,
        source: ConfigChangeSource.user,
      );
      if (!externalResult.success) {
        if (!mounted) return;
        setState(() => _saving = false);
        AppDialogs.showError(externalResult.message, context: context);
        return;
      }
      final modeResult = await ConfigService.instance.set(
        ConfigKeys.downloadDirectoryMode,
        mode,
        source: ConfigChangeSource.user,
      );
      if (!modeResult.success) {
        if (!mounted) return;
        setState(() => _saving = false);
        AppDialogs.showError(modeResult.message, context: context);
        return;
      }
      if (mode == _downloadDirectoryModeExternalPath) {
        final rootPath = (canonicalExternalPath ?? externalPath).trim();
        if (rootPath.isNotEmpty) {
          try {
            await DownloadStoragePlatform.instance.setAllowedExternalRoots(
              <String>[rootPath],
            );
          } catch (e) {
            debugPrint(
              'DownloadSettingsSheet: 同步外部目录根失败（best-effort） - $e',
            );
          }
        }
      }
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppDialogs.showError(
        '保存下载目录失败: ${_downloadStorageErrorMessage(e)}',
        context: context,
      );
    }
  }

  Widget _buildExternalSection(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final layout = _layout;
    final path = _externalPath.trim();
    final requiresAllFiles = layout?.requiresAllFilesAccess ?? true;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          '外部目录说明',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: AppTypography.weightSemiBold,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          '下载本体直接写入该目录（不保留第二份副本）；公共目录需授权；卸载应用不会自动删除外部公共目录中的文件；仅影响新下载任务。',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Container(
          key: const Key('download_directory_external_path_card'),
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: BoxDecoration(
            color: scheme.inputFill,
            borderRadius: AppRadius.allMD,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '已选外部目录',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                path.isEmpty ? '尚未选择外部目录' : path,
                key: const Key('download_directory_external_path_value'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: path.isEmpty ? scheme.onSurfaceVariant : scheme.onSurface,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('download_directory_choose_external'),
            onPressed: _saving || _choosingExternal
                ? null
                : _chooseExternalDirectory,
            icon: const Icon(TablerIcons.folder_open, size: AppTypography.iconMD),
            label: Text(path.isEmpty ? '选择目录' : '更换目录'),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        if (layout == null &&
            (_layoutLoading || _layoutError == null))
          Row(
            children: [
              const AppLoading(size: AppLoadingSize.small),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '正在检查存储权限…',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          )
        else if (layout == null)
          Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.sm,
              ),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: AppRadius.allMD,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '无法读取存储权限状态：${_layoutError ?? ''}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const Key('download_directory_external_layout_retry'),
                    onPressed: () => unawaited(_loadLayout(notify: true)),
                    child: const Text('重试'),
                  ),
                ],
              ),
            )
        else ...[
          if (!layout.hasSharedStorageAccess)
            Container(
              key: const Key('download_directory_external_permission_banner'),
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: scheme.errorContainer,
                borderRadius: AppRadius.allMD,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        TablerIcons.shield_lock,
                        size: AppTypography.iconMD,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Text(
                          requiresAllFiles
                              ? '写入公共外部目录需要授予「所有文件访问」权限'
                              : '写入公共外部目录需要授予存储权限',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: FilledButton.tonal(
                      key: const Key(
                        'download_directory_external_permission_button',
                      ),
                      onPressed: _requestingPermission
                          ? null
                          : _requestSharedStoragePermission,
                      child: Text(
                        _requestingPermission
                            ? '正在请求…'
                            : (requiresAllFiles
                                  ? '授予所有文件访问权限'
                                  : '授予存储权限'),
                      ),
                    ),
                  ),
                ],
              ),
            )
          else
            Row(
              key: const Key('download_directory_external_permission_granted'),
              children: [
                Icon(
                  TablerIcons.circle_check,
                  size: AppTypography.iconMD,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    '已获得存储权限，可访问公共目录',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          if (_layoutError != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              '无法刷新存储权限状态：$_layoutError',
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildPreview(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final preview = _preview;
    final warning =
        _previewError ??
        (preview?.usedFallback == true
            ? (preview?.warning ?? '配置的目录不可用，已回退到应用私有默认目录')
            : null);
    final path = preview?.baseDir;
    final isExternalMode =
        _mode == _downloadDirectoryModeExternalApp ||
        _mode == _downloadDirectoryModeExternalPath;

    final emptyHint = switch (_mode) {
      _downloadDirectoryModeExternalPath => '选择外部目录后显示完整保存路径',
      _downloadDirectoryModeExternalApp =>
        '应用专属外部目录不可用时将回退默认目录',
      _ => '输入合法的子目录后显示完整保存路径',
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: scheme.inputFill,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '保存路径预览',
            style: theme.textTheme.labelMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (_previewLoading)
            Text(
              '正在解析目录…',
              key: const Key('download_directory_preview_loading'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else if (path != null && path.isNotEmpty) ...[
            Text(
              path,
              key: const Key('download_directory_preview_path'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurface,
              ),
            ),
            if (isExternalMode && _layout != null)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  friendlyStoragePath(path, _layout!),
                  key: const Key('download_directory_preview_friendly'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
          ] else if (warning == null)
            Text(
              emptyHint,
              key: const Key('download_directory_preview_empty'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          if (warning != null)
            Padding(
              padding: EdgeInsets.only(
                top: (path != null && path.isNotEmpty) ? AppSpacing.xs : 0,
              ),
              child: Text(
                warning,
                key: const Key('download_directory_preview_warning'),
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildModeOption(
    BuildContext context, {
    required Key key,
    required String mode,
    required String title,
    required String subtitle,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final selected = _mode == mode;
    return ListTile(
      key: key,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        selected ? TablerIcons.circle_check : TablerIcons.circle,
        size: AppTypography.iconLG,
        color: selected ? scheme.primary : scheme.onSurfaceVariant,
      ),
      title: Text(title, style: theme.textTheme.bodyLarge),
      subtitle: Text(
        subtitle,
        style: theme.textTheme.bodySmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      onTap: () => _selectMode(mode),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isSubdirMode = _mode == _downloadDirectoryModeAppSubdir;
    final isExternalPathMode = _mode == _downloadDirectoryModeExternalPath;

    return AppSheetScaffold(
      title: '下载目录',
      subtitle: '选择新下载任务的保存位置',
      icon: const Icon(TablerIcons.folder),
      actions: [
        TextButton(
          key: const Key('download_directory_reset'),
          onPressed: _saving ? null : _reset,
          child: const Text('恢复默认'),
        ),
        FilledButton(
          key: const Key('download_directory_save'),
          onPressed: _saving ? null : _save,
          child: const Text('保存'),
        ),
      ],
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '仅影响新下载任务，旧任务保留原路径；APK 可正常安装，外部目录会在保存前做真实写入校验。',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _buildModeOption(
            context,
            key: const Key('download_directory_option_default'),
            mode: _downloadDirectoryModeAppDefault,
            title: '应用私有目录（默认）',
            subtitle: '直接保存到应用私有 files 目录',
          ),
          _buildModeOption(
            context,
            key: const Key('download_directory_option_subdir'),
            mode: _downloadDirectoryModeAppSubdir,
            title: '应用私有目录下的自定义子目录',
            subtitle: '在应用私有 files 目录内使用相对子目录',
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            key: const Key('download_directory_subdir_field'),
            controller: _subdirController,
            enabled: isSubdirMode,
            keyboardType: TextInputType.text,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (isSubdirMode) unawaited(_refreshPreview());
            },
            decoration: InputDecoration(
              labelText: '子目录（相对路径）',
              hintText: '例如 downloads/apk',
              errorText: isSubdirMode ? _error : null,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _buildModeOption(
            context,
            key: const Key('download_directory_option_external_app'),
            mode: _downloadDirectoryModeExternalApp,
            title: '应用专属外部目录',
            subtitle: 'FluxDown 默认外部位置，无需存储权限',
          ),
          _buildModeOption(
            context,
            key: const Key('download_directory_option_external_path'),
            mode: _downloadDirectoryModeExternalPath,
            title: '自定义外部目录',
            subtitle: '真实路径直写，需要存储权限',
          ),
          if (isExternalPathMode) ...[
            const SizedBox(height: AppSpacing.md),
            _buildExternalSection(context),
          ],
          const SizedBox(height: AppSpacing.md),
          _buildPreview(context),
        ],
      ),
    );
  }
}
