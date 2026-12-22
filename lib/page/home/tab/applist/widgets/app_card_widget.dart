import 'package:flutter/material.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/design/app_borders.dart';

class AppCardWidget extends StatelessWidget {
  final AggregatedAppInfo app;
  final VoidCallback onTap;

  /// 是否有更新（显示红点角标，数据来自 UpdateManager）
  final bool hasUpdate;

  const AppCardWidget({
    super.key,
    required this.app,
    required this.onTap,
    this.hasUpdate = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textTheme = theme.textTheme;
    final icon = app.appInfo.icon;
    final description = app.appInfo.des;

    // 首页网格卡片不再做按压缩放动画：避免每张卡常驻 State/TickerProvider
    // 以及 Listener + GestureDetector + Transform 多层手势/变换节点，只保留
    // 单一 GestureDetector，降低滚动时的 build/layout 与内存开销。
    // 另：首页卡片没有匹配的详情页 Hero tag，不再包 Hero 减少每项构建开销。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Padding(
            padding: AppSpacing.onlyBottomMD,
            child: _buildIconTile(context, scheme, icon),
          ),
          Text(
            app.appInfo.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: textTheme.labelMedium?.copyWith(
              fontWeight: AppTypography.weightSemiBold,
              color: scheme.onSurface,
            ),
          ),
          // 一行描述（增强信息量）
          if (description.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(
                top: 2,
                left: AppSpacing.sm,
                right: AppSpacing.sm,
              ),
              child: Text(
                description,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildIconTile(BuildContext context, ColorScheme scheme, String icon) {
    final tile = SizedBox(
      width: 64,
      height: 64,
      child: ClipRRect(
        borderRadius: AppRadius.allLG,
        child: ColoredBox(
          color: scheme.primaryContainer,
          child: icon.isNotEmpty
              ? AppIcon(
                  url: icon,
                  width: 64,
                  height: 64,
                  fit: BoxFit.fill,
                  borderRadius: 0,
                )
              : null,
        ),
      ),
    );
    if (!hasUpdate) return tile;
    // 可更新红点（右上角，数据来自 UpdateManager）
    return SizedBox(
      width: 64,
      height: 64,
      child: Stack(
        children: [
          Positioned.fill(child: tile),
          Positioned(
            top: 0,
            right: 0,
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                color: scheme.error,
                shape: BoxShape.circle,
                border: AppBorders.all(context, color: scheme.surfaceCard),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
