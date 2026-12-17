import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' show WebUri;
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:go_router/go_router.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/page/about/widgets/about_brand_header.dart';
import 'package:gstore/page/web/browser.dart';

/// 项目主页（README / Release 徽章使用同一地址）。
const String kProjectHomepage = 'https://github.com/sunO2/GStore';

/// 关于页：应用信息、项目入口与本地诊断/数据维护入口。
///
/// 从「我的 → 设置」下方进入；查看日志与数据库管理集中在这里，
/// 避免散落在「工具」和「设置」两处。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  late final Future<String?> _version = AppVersionService.versionName();
  late final Future<int?> _coreVersion = CoreVersionService.schemaVersion();

  void _openProjectHomepage() {
    unawaited(GStoreInAppBrowser().open(url: WebUri(kProjectHomepage)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: AppSpacing.xl),
        children: [
          AboutBrandHeader(
            appVersion: _version,
            coreVersion: _coreVersion,
          ),
          _buildSectionHeader(context, '应用信息'),
          _buildAppInfoCard(context),
          const SizedBox(height: AppSpacing.xxl),
          _buildSectionHeader(context, '诊断与数据'),
          _buildDiagnosticsCard(context),
          const SizedBox(height: AppSpacing.xxl),
          Center(
            child: Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.sm,
              children: [
                BrandBadge3D(
                  semanticLabel: 'GStore',
                  textureAsset: 'assets/app/gstore_monochrome.png',
                  rotationPhase: 0.0,
                  fallbackChild: Image.asset(
                    'assets/app/gstore_monochrome.png',
                    width: 40,
                    height: 40,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true,
                  ),
                ),
                const _BrandDot(),
                BrandBadge3D(
                  semanticLabel: 'Flutter',
                  textureAsset: 'assets/app/flutter_logo.png',
                  rotationPhase: 0.12,
                  fallbackChild: Image.asset(
                    'assets/app/flutter_logo.png',
                    width: 26,
                    height: 26,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true,
                  ),
                ),
                const _BrandDot(),
                BrandBadge3D(
                  semanticLabel: 'Rust',
                  textureAsset: 'assets/app/rust_logo.png',
                  rotationPhase: 0.24,
                  fallbackChild: Image.asset(
                    'assets/app/rust_logo.png',
                    width: 26,
                    height: 26,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    excludeFromSemantics: true,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: AppSpacing.onlyHorizontalLG,
      child: Text(
        title,
        style: TextStyle(
          fontSize: AppTypography.sizeSM,
          fontWeight: AppTypography.weightMedium,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildAppInfoCard(BuildContext context) {
    return Card(
      margin: AppSpacing.allLG,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(TablerIcons.world, size: AppTypography.iconMD),
            title: const Text('项目主页'),
            subtitle: const Text(kProjectHomepage),
            trailing: const Icon(TablerIcons.chevron_right,
                size: AppTypography.iconSM),
            onTap: _openProjectHomepage,
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(TablerIcons.file_description,
                size: AppTypography.iconMD),
            title: const Text('开源许可'),
            subtitle: const Text('第三方依赖的许可证清单'),
            trailing: const Icon(TablerIcons.chevron_right,
                size: AppTypography.iconSM),
            onTap: () => context.push(AppRoute.licenses),
          ),
        ],
      ),
    );
  }

  Widget _buildDiagnosticsCard(BuildContext context) {
    return Card(
      margin: AppSpacing.allLG,
      child: Column(
        children: [
          ListTile(
            leading: const Icon(TablerIcons.bug, size: AppTypography.iconMD),
            title: const Text('查看日志'),
            subtitle: const Text('查看应用运行日志并导出'),
            trailing: const Icon(TablerIcons.chevron_right,
                size: AppTypography.iconSM),
            onTap: () => context.push(AppRoute.logViewer),
          ),
          const Divider(height: 1),
          ListTile(
            leading:
                const Icon(TablerIcons.database, size: AppTypography.iconMD),
            title: const Text('数据库管理'),
            subtitle: const Text('浏览本地 SQLite 数据库，含 Rust 核心库'),
            trailing: const Icon(TablerIcons.chevron_right,
                size: AppTypography.iconSM),
            onTap: () => context.push(AppRoute.databaseManage),
          ),
        ],
      ),
    );
  }
}

/// 图标之间的分隔圆点，延续 `GStore · Flutter + Rust` 的视觉分隔。
class _BrandDot extends StatelessWidget {
  const _BrandDot();

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: 4,
        height: 4,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.outline,
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
