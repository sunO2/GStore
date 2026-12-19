import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:gstore/compent/app_label_chips.dart';
import 'package:gstore/core/core.dart';
import 'package:gstore/core/model/AppDetailInfo.dart' show AppLabel;

class AppItemWidget extends StatelessWidget {
  final String? appName;
  final String? appIcon;
  final GestureTapCallback? onTap;

  /// 动态标签（来自渠道 typed DTO；有界，空即不渲染）。
  final List<AppLabel> labels;

  const AppItemWidget({
    super.key,
    this.appName,
    this.appIcon,
    this.onTap,
    this.labels = const [],
  });

  @override
  Widget build(BuildContext context) {
    // 图标显示槽位固定为 84dp；按物理像素解码，避免列表图标按原图
    // （常见 512/1024px）解码上传纹理。
    const iconSize = AppSpacing.xxl * 3.5;
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
    final decodePx = (iconSize * dpr).round();
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: (appIcon != null)
                ? Hero(
                    tag: appIcon!,
                    child: ClipRRect(
                      borderRadius: AppRadius.allLG,
                      child: Container(
                        decoration: BoxDecoration(
                            color:
                                Theme.of(context).colorScheme.primaryContainer,
                            // border: Border.all(width: 0),
                            borderRadius: AppRadius.allLG),
                        child: SizedBox(
                          width: iconSize,
                          height: iconSize,
                          child: CachedNetworkImage(
                            fit: BoxFit.fill,
                            placeholder: (context, url) {
                              return const AppLoading(
                                size: AppLoadingSize.small,
                              );
                            },
                            imageUrl: appIcon!,
                            width: iconSize,
                            height: iconSize,
                            memCacheWidth: decodePx,
                            memCacheHeight: decodePx,
                            maxWidthDiskCache: decodePx,
                            maxHeightDiskCache: decodePx,
                          ),
                        ),
                      ),
                    ))
                : const SizedBox(
                    width: iconSize,
                    height: iconSize,
                  ),
          ),
          Hero(
              tag: appName ?? "",
              child: Text(
                appName ?? "",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontWeight: AppTypography.weightExtraBold,
                ),
              )),
          // 动态标签（来自渠道 typed DTO；有界，空即不渲染）
          if (labels.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            AppLabelChips(labels: labels),
          ],
        ],
      ),
    );
  }
}
