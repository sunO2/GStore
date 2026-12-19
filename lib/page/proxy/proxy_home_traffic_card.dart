import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/core.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';

import 'proxy_traffic_chart.dart';

/// 首页实时流量卡的数据快照（由 [ProxyHomePage] 经 [ValueNotifier] 推送）。
///
/// 把实时统计与首页其余静态卡片解耦：`proxy.stats` 事件只更新本快照，
/// 只触发流量卡与活动连接数局部重建，避免整页每秒重建。
@immutable
class ProxyHomeTrafficData {
  const ProxyHomeTrafficData({this.stats, this.evicted = 0});

  final ProxyStatsEvent? stats;

  /// 域名聚合的已淘汰计数（仅 `stats.traffic.get` 快照携带，事件不携带）。
  final int evicted;
}

/// 首页「实时流量」卡片：独立监听 [data]，仅本卡片随统计事件局部刷新。
class ProxyHomeTrafficCard extends StatelessWidget {
  const ProxyHomeTrafficCard({
    super.key,
    required this.data,
    required this.buffer,
  });

  final ValueListenable<ProxyHomeTrafficData> data;

  /// 页面持有的 60 秒折线缓冲（与统计事件共用同一可变对象）。
  final ProxyTrafficBuffer buffer;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ProxyHomeTrafficData>(
      valueListenable: data,
      builder: (context, value, _) => _buildCard(context, value),
    );
  }

  Widget _buildCard(BuildContext context, ProxyHomeTrafficData value) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final stats = value.stats;
    final uploadBytes = stats?.uploadBytes ?? 0;
    final downloadBytes = stats?.downloadBytes ?? 0;
    final upBps = stats?.upBps ?? 0;
    final downBps = stats?.downBps ?? 0;
    final activeConns = stats?.activeConns ?? 0;
    final capacity = stats?.capacity ?? 0;
    final evicted = value.evicted;
    final domainCount = stats?.domainCount ?? 0;
    final flowCount = stats?.flowCount ?? 0;
    final topDomains = stats?.topDomains ?? const <DomainStat>[];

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
                  TablerIcons.arrows_up_down,
                  size: AppTypography.iconMD,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text('实时流量', style: theme.textTheme.titleSmall),
                const Spacer(),
                Text(
                  '最近 60 秒',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            // 60 秒双序列平滑折线（下 = primary，上 = tertiary）。
            ProxyTrafficChart(buffer: buffer),
            const SizedBox(height: AppSpacing.sm),
            _trafficMetricRow(theme, '实时速率', <Widget>[
              _speedValue(
                theme,
                '↑ ${byteSize(upBps)}/s',
                color: scheme.tertiary,
                key: const Key('proxy-upload-speed'),
              ),
              _speedValue(
                theme,
                '↓ ${byteSize(downBps)}/s',
                color: scheme.primary,
                key: const Key('proxy-download-speed'),
              ),
            ]),
            _trafficMetricRow(theme, '累计', <Widget>[
              _totalValue(
                theme,
                '↑ ${byteSize(uploadBytes)}',
                key: const Key('proxy-upload-total'),
              ),
              _totalValue(
                theme,
                '↓ ${byteSize(downloadBytes)}',
                key: const Key('proxy-download-total'),
              ),
            ]),
            _infoRow(
              theme,
              '活动连接',
              '$activeConns',
              valueKey: const Key('proxy-active-conns'),
            ),
            // 已淘汰计数仅由 `stats.traffic.get` 快照携带（事件不含），有值才显示。
            if (evicted > 0)
              _infoRow(
                theme,
                '容量/淘汰',
                '$capacity / $evicted',
                valueKey: const Key('proxy-capacity-evicted'),
                subtle: true,
              ),
            if (domainCount > 0) _infoRow(theme, '已统计域名', '$domainCount'),
            if (flowCount > 0)
              _infoRow(
                theme,
                '跟踪连接',
                '$flowCount',
                valueKey: const Key('proxy-flow-count'),
              ),
            if (topDomains.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Top 3 域名',
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              for (var i = 0; i < topDomains.length && i < 3; i++)
                _infoRow(
                  theme,
                  '${i + 1}',
                  '${topDomains[i].domain} · '
                      '${byteSize(topDomains[i].uploadBytes + topDomains[i].downloadBytes)}',
                  valueKey: i == 0 ? const Key('proxy-top-domain') : null,
                ),
            ],
          ],
        ),
      ),
    );
  }

  /// 流量指标行：左侧标签 + 右侧右对齐的一组数值（窄屏由各数值自身省略）。
  Widget _trafficMetricRow(ThemeData theme, String label, List<Widget> values) {
    return Padding(
      padding: AppSpacing.onlyVerticalXS,
      child: Row(
        children: [
          Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                for (var i = 0; i < values.length; i++) ...[
                  if (i > 0) const SizedBox(width: AppSpacing.md),
                  Flexible(child: values[i]),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 实时速率数值：主题 `headlineMedium` + 等宽数字，颜色取主题令牌。
  Widget _speedValue(
    ThemeData theme,
    String text, {
    required Color color,
    required Key key,
  }) {
    final TextStyle base =
        theme.textTheme.headlineMedium ??
        theme.textTheme.titleLarge ??
        const TextStyle();
    return Text(
      text,
      key: key,
      textAlign: TextAlign.right,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.tabular(
        base.copyWith(color: color, fontWeight: AppTypography.weightSemiBold),
      ),
    );
  }

  /// 累计流量数值：常规 body 强调（**无** `/s`）。
  Widget _totalValue(ThemeData theme, String text, {required Key key}) {
    return Text(
      text,
      key: key,
      textAlign: TextAlign.right,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(
        fontWeight: AppTypography.weightMedium,
      ),
    );
  }

  Widget _infoRow(
    ThemeData theme,
    String label,
    String value, {
    Key? valueKey,
    bool subtle = false,
  }) {
    final Color variantColor = theme.colorScheme.onSurfaceVariant;
    final TextStyle? labelStyle = subtle
        ? theme.textTheme.bodySmall?.copyWith(color: variantColor)
        : theme.textTheme.bodyMedium?.copyWith(color: variantColor);
    final TextStyle? valueStyle = subtle
        ? theme.textTheme.bodySmall?.copyWith(color: variantColor)
        : theme.textTheme.bodyMedium?.copyWith(
            fontWeight: AppTypography.weightMedium,
          );
    return Padding(
      padding: AppSpacing.onlyVerticalXS,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: labelStyle),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              value,
              key: valueKey,
              textAlign: TextAlign.right,
              overflow: TextOverflow.ellipsis,
              style: valueStyle,
            ),
          ),
        ],
      ),
    );
  }
}
