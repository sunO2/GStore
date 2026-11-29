// 全仓库仍使用 flutter/material.dart；迁移 material_ui 单独排期。
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/webview/site_permissions_store.dart';

/// 站点级权限确认弹层：**每次只对当前域名生效**。
///
/// 返回是否允许；「记住」的选择由弹层自己写进 [SitePermissionStore]，
/// 避免把结果再跨层传出去（早前那版在异步回调里丢过结果）。
Future<bool?> showSitePermissionSheet(
  BuildContext context, {
  required String origin,
  required List<SitePermissionKind> kinds,
}) {
  return AppSheet.showCustom<bool>(
    context: context,
    builder: (_) => _SitePermissionSheet(origin: origin, kinds: kinds),
  );
}

class _SitePermissionSheet extends StatefulWidget {
  const _SitePermissionSheet({required this.origin, required this.kinds});

  final String origin;
  final List<SitePermissionKind> kinds;

  @override
  State<_SitePermissionSheet> createState() => _SitePermissionSheetState();
}

class _SitePermissionSheetState extends State<_SitePermissionSheet> {
  bool _remember = true;
  bool _busy = false;

  Future<void> _finish(bool allow) async {
    if (_busy) return;
    setState(() => _busy = true);
    if (_remember) {
      await SitePermissionStore.instance.set(
        widget.origin,
        widget.kinds,
        allow ? SitePermissionDecision.allow : SitePermissionDecision.deny,
      );
    }
    if (!mounted) return;
    Navigator.of(context).pop(allow);
  }

  IconData _iconFor(SitePermissionKind kind) => switch (kind) {
        SitePermissionKind.camera => TablerIcons.camera,
        SitePermissionKind.microphone => TablerIcons.microphone,
        SitePermissionKind.geolocation => TablerIcons.map_pin,
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    return AppSheetScaffold(
      title: '网站权限',
      subtitle: widget.origin,
      icon: const Icon(TablerIcons.shield_lock),
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => _finish(false),
          child: const Text('拒绝'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _finish(true),
          child: const Text('允许'),
        ),
      ],
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '这个网站请求使用：',
            style: textTheme.bodyMedium,
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final kind in widget.kinds)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.xs),
              child: Row(
                children: [
                  Icon(_iconFor(kind), size: 20, color: scheme.primary),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    kSitePermissionLabels[kind] ?? kind.name,
                    style: textTheme.bodyLarge,
                  ),
                ],
              ),
            ),
          const SizedBox(height: AppSpacing.md),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: _remember,
            onChanged: (value) => setState(() => _remember = value ?? true),
            title: const Text('记住这个网站的选择'),
          ),
          Text(
            '只对 ${widget.origin} 生效，可在「浏览器设置 → 网站权限」里修改。',
            style: textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 网站权限管理页：按域名查看/清除已记住的允许与拒绝。
class SitePermissionsPage extends StatefulWidget {
  const SitePermissionsPage({super.key});

  @override
  State<SitePermissionsPage> createState() => _SitePermissionsPageState();
}

class _SitePermissionsPageState extends State<SitePermissionsPage> {
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    SitePermissionStore.instance.load().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
    });
  }

  Future<void> _clearOrigin(String origin) async {
    await SitePermissionStore.instance.clearOrigin(origin);
    if (!mounted) return;
    setState(() {});
  }

  Future<void> _clearAll() async {
    final ok = await AppDialogs.showConfirmSheet(
      title: '清除网站权限',
      message: '所有网站的摄像头/麦克风/定位授权都会被清除，下次访问会重新询问。',
      confirmText: '清除',
      isDangerous: true,
    );
    if (ok != true) return;
    await SitePermissionStore.instance.clearAll();
    if (!mounted) return;
    setState(() {});
  }

  String _summary(Map<SitePermissionKind, SitePermissionDecision> decisions) {
    return [
      for (final kind in SitePermissionKind.values)
        if (decisions[kind] != null)
          '${kSitePermissionLabels[kind]}：${kSitePermissionDecisionLabels[decisions[kind]]}',
    ].join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final entries = SitePermissionStore.instance.entries;
    return Scaffold(
      appBar: AppBar(
        title: const Text('网站权限'),
        actions: [
          if (entries.isNotEmpty)
            TextButton(
              onPressed: _clearAll,
              style: TextButton.styleFrom(foregroundColor: scheme.error),
              child: const Text('清除全部'),
            ),
        ],
      ),
      body: !_ready
          ? const Center(child: AppLoading())
          : entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: AppSpacing.allXL,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          TablerIcons.shield_check,
                          size: 40,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Text('还没有记录', style: textTheme.titleSmall),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          '网站请求摄像头、麦克风或定位时，会先询问你；'
                          '选择「记住」后会出现在这里。',
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                          textAlign: TextAlign.center,
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
                  itemCount: entries.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final origin = entries.keys.elementAt(index);
                    final decisions = entries[origin]!;
                    return ListTile(
                      leading: const Icon(TablerIcons.world, size: 20),
                      title: Text(
                        origin,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        _summary(decisions),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: '清除',
                        icon: Icon(TablerIcons.trash, color: scheme.error),
                        onPressed: () => _clearOrigin(origin),
                      ),
                    );
                  },
                ),
    );
  }
}
