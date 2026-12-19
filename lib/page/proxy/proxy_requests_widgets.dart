/// 请求记录页的纯展示子组件（行卡片、角标、分组/趋势/DNS 卡、详情弹层内容、
/// 空状态与降级提示）。
///
/// 从 `proxy_requests_page.dart` 拆出；所有颜色/字号/间距使用主题令牌与设计
/// 令牌，不持有页面状态。
library;

// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/design/app_colors.dart';
import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_radius.dart';
import 'package:gstore/core/design/app_spacing.dart';
import 'package:gstore/core/design/app_typography.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/utils/unit.dart';

import 'proxy_requests_model.dart';

/// 统一列表行：`方法徽标 · 域名/路径 · 状态 · 大小 · 耗时 · 时间`。
class ProxyRequestsRowCard extends StatelessWidget {
  const ProxyRequestsRowCard({
    super.key,
    required this.row,
    required this.onTap,
    this.onLongPress,
  });

  final ProxyRequestRow row;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final capture = row.capture;
    final request = row.request;

    final method = row.method.isEmpty ? '—' : row.method;
    final host = row.host.isEmpty ? '(未知)' : row.host;
    final path = row.path;
    final statusText = capture == null
        ? '未解密'
        : (capture.statusCode == 0 ? '—' : '${capture.statusCode}');
    final durationText = row.durationMs == null ? '进行中' : '${row.durationMs} ms';
    final meta = capture == null
        ? '流级信息'
        : '${capture.protocol.isEmpty ? 'http' : capture.protocol} · ${capture.scheme}';
    final appLine = request != null
        ? '${proxyAppLabelForRequest(request)} · ${request.outbound.isEmpty ? '未匹配' : request.outbound}'
        : '孤儿记录（无流骨架）';
    final appIconPath = request == null ? null : proxyAppIconPathForRequest(request);

    return Card(
      margin: AppSpacing.onlyVerticalXS,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: AppSpacing.allMD,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (appIconPath != null) ...[
                AppIcon(
                  url: appIconPath,
                  width: AppTypography.iconXXL,
                  height: AppTypography.iconXXL,
                  borderRadius: AppRadius.circle,
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              ProxyRequestsMethodBadge(
                method: method,
                orphan: request == null,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            host,
                            style: theme.textTheme.bodyMedium,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (path.isNotEmpty) ...[
                          const SizedBox(width: AppSpacing.xs),
                          Flexible(
                            child: Text(
                              path,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Row(
                      children: [
                        Text(
                          statusText,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: row.isError ? scheme.error : scheme.onSurface,
                          ),
                        ),
                        if (capture != null && capture.mitmFailed) ...[
                          const SizedBox(width: AppSpacing.sm),
                          const ProxyRequestsUpstreamFailedBadge(),
                        ],
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            '$meta · ${byteSize(row.sizeBytes)} · $durationText',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      appLine,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                proxyFormatTime(row.timeMs),
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 「上游失败」角标：已拦截但上游拨号失败的 capture，区别于从未解密的流。
class ProxyRequestsUpstreamFailedBadge extends StatelessWidget {
  const ProxyRequestsUpstreamFailedBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: const Key('capture_upstream_failed_badge'),
      padding: AppSpacing.horizontalSM_verticalXS,
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: AppRadius.allSM,
      ),
      alignment: Alignment.center,
      child: Text(
        '上游失败',
        style: theme.textTheme.labelSmall?.copyWith(
          color: scheme.onErrorContainer,
          fontWeight: AppTypography.weightBold,
        ),
      ),
    );
  }
}

/// 方法徽标（等宽、固定最小宽度；未解密流显示 `—`）。
class ProxyRequestsMethodBadge extends StatelessWidget {
  const ProxyRequestsMethodBadge({
    super.key,
    required this.method,
    required this.orphan,
  });

  final String method;
  final bool orphan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      constraints: const BoxConstraints(minWidth: AppSpacing.huge),
      padding: AppSpacing.horizontalSM_verticalXS,
      decoration: BoxDecoration(
        color: orphan ? scheme.tertiaryContainer : scheme.primaryContainer,
        borderRadius: AppRadius.allSM,
      ),
      alignment: Alignment.center,
      child: Text(
        method,
        style: theme.textTheme.labelMedium?.copyWith(
          color: orphan ? scheme.onTertiaryContainer : scheme.onPrimaryContainer,
          fontWeight: AppTypography.weightBold,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}

/// `captures.get` 失败时的降级提示条（requests 列表仍然可用）。
class ProxyRequestsDegradedNotice extends StatelessWidget {
  const ProxyRequestsDegradedNotice({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      key: const Key('requests_captures_degraded'),
      margin: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        0,
      ),
      padding: AppSpacing.horizontalMD_verticalSM,
      decoration: BoxDecoration(
        color: scheme.surfaceRaised,
        borderRadius: AppRadius.allMD,
      ),
      child: Row(
        children: [
          Icon(
            TablerIcons.alert_triangle,
            size: AppTypography.iconMD,
            color: scheme.onSurfaceVariant,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'HTTP 详情不可用，仅显示流级信息',
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 总览指标（图标 + 标签 + 值 + 可选副值）。
class ProxyRequestsOverviewMetric extends StatelessWidget {
  const ProxyRequestsOverviewMetric({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    this.sub,
  });

  final IconData icon;
  final String label;
  final String value;
  final String? sub;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: AppTypography.iconXS, color: scheme.primary),
            const SizedBox(width: AppSpacing.xs),
            Text(
              label,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(value, style: theme.textTheme.titleSmall),
        if (sub != null)
          Text(
            sub!,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 通用分组卡（Top 列表：标签 + 计数 + 字节）。
class ProxyRequestsGroupCard extends StatelessWidget {
  const ProxyRequestsGroupCard({
    super.key,
    required this.title,
    required this.icon,
    required this.rows,
  });

  final String title;
  final IconData icon;
  final List<ProxyRequestGroupRow> rows;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: AppSpacing.onlyVerticalXS,
      child: Padding(
        padding: AppSpacing.allMD,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ColoredAliIcon(
                  icon: icon,
                  size: AppTypography.iconSM,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text(title, style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            if (rows.isEmpty)
              Text(
                '暂无数据',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              for (final row in rows) ProxyRequestsGroupRowTile(row: row),
          ],
        ),
      ),
    );
  }
}

class ProxyRequestsGroupRowTile extends StatelessWidget {
  const ProxyRequestsGroupRowTile({super.key, required this.row});

  final ProxyRequestGroupRow row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: AppSpacing.onlyVerticalXS,
      child: Row(
        children: [
          Expanded(
            child: Text(
              row.label,
              style: theme.textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '${row.count} · ${byteSize(row.bytes)}',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

/// 时间线趋势卡（自绘等高柱状，纯展示）。
class ProxyRequestsTrendCard extends StatelessWidget {
  const ProxyRequestsTrendCard({super.key, required this.counts});

  final List<int> counts;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final maxCount =
        counts.isEmpty ? 0 : counts.reduce((a, b) => a > b ? a : b);
    return Card(
      margin: AppSpacing.onlyVerticalXS,
      child: Padding(
        padding: AppSpacing.allMD,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ColoredAliIcon(
                  icon: TablerIcons.chart_line,
                  size: AppTypography.iconSM,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text('时间线趋势', style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            if (counts.isEmpty)
              Text(
                '暂无数据',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              )
            else
              SizedBox(
                height: AppSpacing.huge,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final count in counts)
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 1,
                          ),
                          child: FractionallySizedBox(
                            alignment: Alignment.bottomCenter,
                            heightFactor: maxCount == 0
                                ? 0.0
                                : (count / maxCount).clamp(0.02, 1.0).toDouble(),
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: scheme.primary,
                                borderRadius: AppRadius.allXS,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// DNS 质量卡（`domainKnown` 命中率）。
class ProxyRequestsDnsQualityCard extends StatelessWidget {
  const ProxyRequestsDnsQualityCard({
    super.key,
    required this.known,
    required this.total,
  });

  final int known;
  final int total;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final unknown = total - known;
    final ratio = total == 0 ? 0 : ((known / total) * 100).round();
    return Card(
      margin: AppSpacing.onlyVerticalXS,
      child: Padding(
        padding: AppSpacing.allMD,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ColoredAliIcon(
                  icon: TablerIcons.shield_check,
                  size: AppTypography.iconSM,
                  color: scheme.primary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Text('DNS 质量', style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '域名可解析 $ratio% · 已解析 $known · 未知 $unknown / 共 $total',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 请求详情（统一弹层内容，完整字段）。
class ProxyRequestsRequestDetail extends StatelessWidget {
  const ProxyRequestsRequestDetail({super.key, required this.record});

  final RequestRecord record;

  @override
  Widget build(BuildContext context) {
    final appIconPath = proxyAppIconPathForRequest(record);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ProxyRequestsDetailField(label: '记录 ID', value: '${record.recordId}'),
        ProxyRequestsDetailField(label: '连接 ID', value: record.connId),
        ProxyRequestsDetailField(label: '域名', value: record.domain),
        ProxyRequestsDetailField(
          label: '域名状态',
          value: record.domainKnown ? '已解析' : '未知（显示目标 IP）',
        ),
        ProxyRequestsDetailField(
          label: '目标地址',
          value: '${record.dstIp}:${record.dstPort}',
        ),
        ProxyRequestsDetailField(label: '入站（源）', value: record.src),
        ProxyRequestsDetailField(label: '网络', value: record.network),
        ProxyRequestsDetailField(
          label: '应用',
          value: proxyAppLabelForRequest(record),
          leading: appIconPath == null
              ? null
              : AppIcon(
                  url: appIconPath,
                  width: AppTypography.iconXL,
                  height: AppTypography.iconXL,
                  borderRadius: AppRadius.circle,
                ),
        ),
        ProxyRequestsDetailField(
          label: 'UID',
          value: record.uid?.toString() ?? '—',
        ),
        ProxyRequestsDetailField(
          label: 'UID 状态',
          value: record.uidState.wire,
        ),
        if (record.packages.isNotEmpty)
          ProxyRequestsDetailField(
            label: '包名',
            value: record.packages.join(', '),
          ),
        ProxyRequestsDetailField(label: '出站', value: record.outbound),
        ProxyRequestsDetailField(label: '规则', value: record.rule),
        ProxyRequestsDetailField(label: '规则载荷', value: record.rulePayload),
        ProxyRequestsDetailField(
          label: '上传',
          value: byteSize(record.uploadBytes),
        ),
        ProxyRequestsDetailField(
          label: '下载',
          value: byteSize(record.downloadBytes),
        ),
        ProxyRequestsDetailField(
          label: '总计',
          value: byteSize(record.uploadBytes + record.downloadBytes),
        ),
        ProxyRequestsDetailField(
          label: '耗时',
          value: record.durationMs == null ? '进行中' : '${record.durationMs} ms',
        ),
        ProxyRequestsDetailField(
          label: '开始',
          value: proxyFormatDateTime(record.openTsMs),
        ),
        if (record.closeTsMs != null)
          ProxyRequestsDetailField(
            label: '结束',
            value: proxyFormatDateTime(record.closeTsMs!),
          ),
        ProxyRequestsDetailField(label: '结束原因', value: record.closeReason),
      ],
    );
  }
}

/// 详情字段：标签 + 值（值用等宽字体）。
class ProxyRequestsDetailField extends StatelessWidget {
  const ProxyRequestsDetailField({
    super.key,
    required this.label,
    required this.value,
    this.leading,
  });

  final String label;
  final String value;

  /// 可选的字段前置元素（如应用图标）；为 `null` 时布局与原来完全一致。
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final display = value.trim().isEmpty ? '—' : value;
    return Padding(
      padding: AppSpacing.onlyBottomMD,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (leading == null)
            Text(
              display,
              style: AppTypography.code.copyWith(
                color: theme.colorScheme.onSurface,
              ),
            )
          else
            Row(
              children: [
                leading!,
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    display,
                    style: AppTypography.code.copyWith(
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class ProxyRequestsEmptyState extends StatelessWidget {
  const ProxyRequestsEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.actionLabel,
    this.onAction,
  });

  final IconData icon;
  final String title;
  final String message;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: Padding(
        padding: AppSpacing.allXL,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ColoredAliIcon(
              icon: icon,
              size: AppTypography.iconXXXL,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: AppSpacing.md),
            Text(title, style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: AppSpacing.lg),
              FilledButton(onPressed: onAction, child: Text(actionLabel!)),
            ],
          ],
        ),
      ),
    );
  }
}
