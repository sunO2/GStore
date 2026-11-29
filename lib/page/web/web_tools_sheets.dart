// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/editor/app_code_language.dart';
import 'package:gstore/core/webview/site_permissions_store.dart';
import 'package:gstore/core/webview/web_share.dart';
import 'package:qr_flutter/qr_flutter.dart';

/// 字体大小调节（Android `textZoom`）。拖动即生效，关闭弹层保留最后值。
Future<void> showWebFontSizeSheet(
  BuildContext context, {
  required int current,
  required ValueChanged<int> onChanged,
}) {
  return AppSheet.show<void>(
    context: context,
    title: '字体大小',
    icon: const Icon(TablerIcons.typography),
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    content: _FontSizeContent(current: current, onChanged: onChanged),
  );
}

class _FontSizeContent extends StatefulWidget {
  const _FontSizeContent({required this.current, required this.onChanged});

  final int current;
  final ValueChanged<int> onChanged;

  @override
  State<_FontSizeContent> createState() => _FontSizeContentState();
}

class _FontSizeContentState extends State<_FontSizeContent> {
  static const int _min = 70;
  static const int _max = 200;
  static const int _step = 10;

  late int _value = widget.current.clamp(_min, _max);

  void _apply(int next) {
    final value = next.clamp(_min, _max);
    if (value == _value) return;
    setState(() => _value = value);
    widget.onChanged(value);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconButton(
              tooltip: '减小',
              icon: const Icon(TablerIcons.minus),
              onPressed: _value <= _min ? null : () => _apply(_value - _step),
            ),
            SizedBox(
              width: 96,
              child: Text(
                '$_value%',
                textAlign: TextAlign.center,
                style: text.titleMedium,
              ),
            ),
            IconButton(
              tooltip: '增大',
              icon: const Icon(TablerIcons.plus),
              onPressed: _value >= _max ? null : () => _apply(_value + _step),
            ),
          ],
        ),
        Text(
          '只影响网页正文，不影响 App 界面',
          style: text.labelSmall?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
    );
  }
}

/// 页面源码（当前 DOM 的 outerHTML），可复制。
Future<void> showWebSourceSheet(
  BuildContext context, {
  required String html,
  required String url,
}) {
  final trimmed = html.length > 200000
      ? '${html.substring(0, 200000)}\n\n…（已截断，共 ${html.length} 字符）'
      : html;
  return AppSheet.show<void>(
    context: context,
    title: '页面源码',
    subtitle: url,
    icon: const Icon(TablerIcons.code),
    scrollable: false,
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
    actions: [
      TextButton.icon(
        onPressed: () async {
          await Clipboard.setData(ClipboardData(text: trimmed));
          AppDialogs.showSuccess('源码已复制');
        },
        icon: const Icon(TablerIcons.copy, size: 16),
        label: const Text('复制'),
      ),
    ],
    // 用统一的 re_editor 只读视图：行号、语法高亮、双指缩放。
    content: SizedBox(
      height: 420,
      child: AppCodeView(
        text: trimmed,
        language: AppCodeLanguage.xml,
        readOnly: true,
        showLineNumbers: true,
        wordWrap: true,
        dark: Theme.of(context).brightness == Brightness.dark,
        padding: const EdgeInsets.all(AppSpacing.xs),
      ),
    ),
  );
}

/// 页面信息：标题 / 地址 / 证书。
Future<void> showWebInfoSheet(
  BuildContext context, {
  required String title,
  required String url,
  SslCertificate? certificate,
  List<SitePermissionRecord> permissions = const [],
}) {
  final scheme = Theme.of(context).colorScheme;
  final text = Theme.of(context).textTheme;
  Widget row(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 64,
              child: Text(
                label,
                style: text.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            Expanded(
              child: SelectableText(value, style: text.bodySmall),
            ),
          ],
        ),
      );

  return AppSheet.show<void>(
    context: context,
    title: '页面信息',
    icon: const Icon(TablerIcons.info_circle),
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row('标题', title.isEmpty ? '(无标题)' : title),
        row('地址', url),
        if (certificate != null) ...[
          row('颁发给', certificate.issuedTo?.CName ?? '-'),
          row('颁发者', certificate.issuedBy?.CName ?? '-'),
          row('有效期至', _formatDate(certificate.validNotAfterDate)),
        ] else
          row('证书', '非 https 页面'),
        const SizedBox(height: AppSpacing.md),
        Text(
          '网站权限',
          style: text.labelLarge?.copyWith(color: scheme.onSurfaceVariant),
        ),
        if (permissions.isEmpty)
          row('权限', '没有申请记录')
        else
          for (final permission in permissions)
            _PermissionRecordRow(record: permission),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () {
          Navigator.of(context).pop();
          context.push(AppRoute.sitePermissions);
        },
        child: const Text('管理网站权限'),
      ),
    ],
  );
}

class _PermissionRecordRow extends StatelessWidget {
  const _PermissionRecordRow({required this.record});

  final SitePermissionRecord record;

  IconData get _icon => switch (record.kind) {
        SitePermissionKind.camera => TablerIcons.camera,
        SitePermissionKind.microphone => TablerIcons.microphone,
        SitePermissionKind.geolocation => TablerIcons.map_pin,
      };

  String _time(int millis) {
    if (millis <= 0) return '-';
    final date = DateTime.fromMillisecondsSinceEpoch(millis);
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.month)}-${two(date.day)} '
        '${two(date.hour)}:${two(date.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final allowed = record.decision == SitePermissionDecision.allow;
    final countLabel =
        record.requestCount > 1 ? ' · 共 ${record.requestCount} 次' : '';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            _icon,
            size: 18,
            color: allowed ? scheme.primary : scheme.error,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${kSitePermissionLabels[record.kind]} · '
                  '${allowed ? '允许' : '拒绝'} · ${record.scopeLabel}',
                  style: text.bodySmall,
                ),
                Text(
                  '最后申请 ${_time(record.lastRequestedAt)}$countLabel',
                  style: text.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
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

String _formatDate(DateTime? date) {
  if (date == null) return '-';
  final local = date.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// 资源列表（图片/音视频/附件链接），点条目打开，右侧按钮复制。
Future<void> showWebResourcesSheet(
  BuildContext context, {
  required List<String> urls,
  required ValueChanged<String> onOpen,
}) {
  return AppSheet.show<void>(
    context: context,
    title: '资源嗅探',
    subtitle: urls.isEmpty ? null : '共 ${urls.length} 个地址',
    icon: const Icon(TablerIcons.photo_search),
    contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
    content: _ResourcesBody(urls: urls, onOpen: onOpen),
  );
}

enum _ResourceKind { image, video, audio, file }

class _ResourceItem {
  _ResourceItem(this.url) : uri = Uri.tryParse(url) ?? Uri();

  final String url;
  final Uri uri;

  String get host => uri.host;

  List<String> get _segments =>
      [for (final segment in uri.pathSegments) if (segment.isNotEmpty) segment];

  /// 文件名（解码后）；没有路径时退回域名。
  String get fileName {
    final segments = _segments;
    if (segments.isEmpty) return host.isEmpty ? url : host;
    return Uri.decodeComponent(segments.last);
  }

  /// 目录部分，帮助辨认同名文件。
  String get directory {
    final segments = _segments;
    if (segments.length <= 1) return '/';
    return '/${segments.take(segments.length - 1).join('/')}';
  }

  String get extension {
    final name = fileName;
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  _ResourceKind get kind {
    const images = {
      'jpg', 'jpeg', 'png', 'gif', 'webp', 'svg', 'bmp', 'ico', 'avif', 'heic',
    };
    const videos = {'mp4', 'webm', 'mkv', 'mov', 'm3u8', 'ts', 'avi', 'flv'};
    const audios = {'mp3', 'm4a', 'aac', 'ogg', 'wav', 'flac', 'opus'};
    final value = extension;
    if (images.contains(value)) return _ResourceKind.image;
    if (videos.contains(value)) return _ResourceKind.video;
    if (audios.contains(value)) return _ResourceKind.audio;
    return _ResourceKind.file;
  }

  String get kindLabel => switch (kind) {
        _ResourceKind.image => '图片',
        _ResourceKind.video => '视频',
        _ResourceKind.audio => '音频',
        _ResourceKind.file => '文件',
      };

  IconData get icon => switch (kind) {
        _ResourceKind.image => TablerIcons.photo,
        _ResourceKind.video => TablerIcons.video,
        _ResourceKind.audio => TablerIcons.music,
        _ResourceKind.file => TablerIcons.file,
      };
}

class _ResourcesBody extends StatefulWidget {
  const _ResourcesBody({required this.urls, required this.onOpen});

  final List<String> urls;
  final ValueChanged<String> onOpen;

  @override
  State<_ResourcesBody> createState() => _ResourcesBodyState();
}

class _ResourcesBodyState extends State<_ResourcesBody> {
  late final List<_ResourceItem> _items = [
    for (final url in widget.urls) _ResourceItem(url),
  ];
  _ResourceKind? _filter;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    if (_items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: Text(
          '当前页面没有可识别的资源',
          textAlign: TextAlign.center,
          style: textTheme.bodyMedium?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      );
    }

    final counts = <_ResourceKind, int>{};
    for (final item in _items) {
      counts[item.kind] = (counts[item.kind] ?? 0) + 1;
    }
    final visible = _filter == null
        ? _items
        : [for (final item in _items) if (item.kind == _filter) item];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: AppSpacing.xs,
          runSpacing: AppSpacing.xs,
          children: [
            ChoiceChip(
              label: Text('全部 ${_items.length}'),
              selected: _filter == null,
              onSelected: (_) => setState(() => _filter = null),
            ),
            for (final kind in _ResourceKind.values)
              if ((counts[kind] ?? 0) > 0)
                ChoiceChip(
                  label: Text('${_kindName(kind)} ${counts[kind]}'),
                  selected: _filter == kind,
                  onSelected: (_) => setState(() => _filter = kind),
                ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        for (final item in visible)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(item.icon, size: 20),
            title: Text(
              item.fileName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.bodyMedium,
            ),
            subtitle: Text(
              '${item.kindLabel} · ${item.host}${item.directory}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            trailing: IconButton(
              tooltip: '复制地址',
              icon: const Icon(TablerIcons.copy, size: 18),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: item.url));
                AppDialogs.showSuccess('已复制资源地址');
              },
            ),
            onTap: () {
              Navigator.of(context).pop();
              widget.onOpen(item.url);
            },
          ),
      ],
    );
  }

  String _kindName(_ResourceKind kind) => switch (kind) {
        _ResourceKind.image => '图片',
        _ResourceKind.video => '视频',
        _ResourceKind.audio => '音频',
        _ResourceKind.file => '文件',
      };
}


/// 当前页面的二维码（扫码在手机上打开/分享）。
Future<void> showWebQrSheet(
  BuildContext context, {
  required String url,
  String title = '',
}) {
  return AppSheet.showCustom<void>(
    context: context,
    builder: (_) => _WebQrSheet(url: url, title: title),
  );
}

class _WebQrSheet extends StatelessWidget {
  const _WebQrSheet({required this.url, required this.title});

  final String url;
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return AppSheetScaffold(
      title: '二维码',
      subtitle: title.isEmpty ? null : title,
      icon: const Icon(TablerIcons.qrcode),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
      ],
      content: Column(
        children: [
          Center(
            child: Container(
              padding: AppSpacing.allMD,
              // 二维码必须深色码点 + 浅色底，不能跟随暗色主题。
              decoration: const BoxDecoration(
                color: Colors.white,
                borderRadius: AppRadius.allMD,
              ),
              child: QrImageView(
                data: url,
                size: 220,
                backgroundColor: Colors.white,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          SelectableText(
            url,
            textAlign: TextAlign.center,
            style: textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: url));
                  AppDialogs.showSuccess('已复制链接');
                },
                icon: const Icon(TablerIcons.copy, size: 18),
                label: const Text('复制链接'),
              ),
              const SizedBox(width: AppSpacing.sm),
              OutlinedButton.icon(
                onPressed: () async {
                  final ok = await WebShare.shareText(
                    url,
                    subject: title,
                    title: '分享链接',
                  );
                  if (!ok) AppDialogs.showError('没有可用的分享应用');
                },
                icon: const Icon(TablerIcons.share, size: 18),
                label: const Text('分享'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
