/// 请求记录列表的纯数据模型、过滤/排序/统计与格式化辅助。
///
/// 从 `proxy_requests_page.dart` 拆出，保持与页面状态解耦、可独立单测；
/// 所有函数均为纯计算（除读取应用身份解析器缓存外），不触碰 UI。
library;

// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';

import 'package:gstore/core/rust/proxy/ProxyContract.dart';

import 'proxy_app_identity.dart';
import 'proxy_requests_paging.dart';

/// 单次 `requests.get` 拉取上限（游标前向分页的页大小）。
const int kProxyRequestsPageLimit = 200;

/// 单次 `captures.get` 拉取上限；与 [kProxyRequestsPageLimit] **独立**（两条流
/// 各自分页，join 只在展示层，不落盘）。
const int kProxyCapturesPageLimit = 200;

/// 自动前向翻页的页数上限（保护：坏后端重复返回满页时不会死循环）。
/// 单流上限：200 × 64 = 12800 条，覆盖 ring/DB 的保留上限。
const int kProxyRequestsMaxAutoPages = 64;

/// 分组视图（Top 应用 / 域名 / IP、出站 / 规则分布）展示条数。
const int kProxyRequestsGroupLimit = 5;

/// 时间线趋势的桶数量与桶宽（按分钟聚合）。
const int kProxyRequestsTrendBucketCount = 24;
const int kProxyRequestsTrendBucketMs = 60 * 1000;

/// 单次渲染请求行上限，避免超长列表一次性 build（取最新 N 条）。
const int kProxyRequestsMaxRendered = 500;

/// 列表排序方式（稳定排序：相等键保持原相对顺序）。
enum ProxyRequestsSortMode {
  order('默认', TablerIcons.list),
  newest('最新优先', TablerIcons.arrow_down),
  oldest('最早优先', TablerIcons.arrow_up),
  largest('按大小', TablerIcons.arrows_sort);

  const ProxyRequestsSortMode(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// 列表统一行：`requests` 骨架 + 可选的 `captures` HTTP 详情。
///
/// [request] 为 `null` 时是 capture 驱动行（孤儿 capture）。
class ProxyRequestRow {
  const ProxyRequestRow({this.request, this.capture});

  final RequestRecord? request;
  final CaptureRecord? capture;

  bool get isOrphan => request == null;

  /// 稳定 key：骨架行沿用 `request_row_<recordId>`，孤儿行用
  /// `capture_row_<recordId>`（两者不会同 id 冲突）。
  String get rowKey => isOrphan
      ? 'capture_row_${capture!.recordId}'
      : 'request_row_${request!.recordId}';

  String get method => capture?.method ?? '';

  String get host {
    final captureHost = capture?.host ?? '';
    if (captureHost.isNotEmpty) return captureHost;
    final domain = request?.domain ?? '';
    if (domain.isNotEmpty) return domain;
    return request?.dstIp ?? '';
  }

  String get path => capture?.path ?? '';

  int get statusCode => capture?.statusCode ?? 0;

  bool get isError =>
      capture != null && (capture!.mitmFailed || capture!.statusCode >= 400);

  bool get decrypted => capture != null;

  int get sizeBytes => capture != null
      ? capture!.reqBytes + capture!.respBytes
      : (request?.uploadBytes ?? 0) + (request?.downloadBytes ?? 0);

  int? get durationMs =>
      capture != null ? capture!.durationMs : request?.durationMs;

  int get timeMs {
    final started = capture?.startedAtMs ?? 0;
    if (started > 0) return started;
    return request?.openTsMs ?? 0;
  }
}

/// 分组统计行（标签 + 计数 + 字节）。
class ProxyRequestGroupRow {
  const ProxyRequestGroupRow({
    required this.label,
    required this.count,
    required this.bytes,
  });

  final String label;
  final int count;
  final int bytes;
}

/// 骨架行 + 孤儿 capture 行（未套用筛选、未截断）。
List<ProxyRequestRow> buildProxyRequestRows({
  required List<RequestRecord> requests,
  required List<CaptureRecord> captures,
}) {
  // `requestRecordId -> 最新 capture`（recordId 单调，取最大者作摘要）。
  final byRequestId = <int, CaptureRecord>{};
  for (final capture in captures) {
    if (capture.requestRecordId == 0) continue;
    final existing = byRequestId[capture.requestRecordId];
    if (existing == null || capture.recordId > existing.recordId) {
      byRequestId[capture.requestRecordId] = capture;
    }
  }

  final skeletonIds = requests.map((record) => record.recordId).toSet();
  final rows = <ProxyRequestRow>[
    for (final record in requests)
      ProxyRequestRow(request: record, capture: byRequestId[record.recordId]),
  ];
  // 未被骨架匹配的 capture（含孤儿 `requestRecordId == 0`）自成一行，绝不丢弃。
  for (final capture in captures) {
    if (capture.requestRecordId != 0 &&
        skeletonIds.contains(capture.requestRecordId)) {
      continue;
    }
    rows.add(ProxyRequestRow(capture: capture));
  }
  return rows;
}

bool proxyRequestMatchesSearch(ProxyRequestRow row, String searchQuery) {
  if (searchQuery.isEmpty) return true;
  final haystack = <String>[
    row.host,
    row.path,
    row.method,
    row.request?.domain ?? '',
    row.request?.dstIp ?? '',
  ].join(' ').toLowerCase();
  return haystack.contains(searchQuery);
}

bool proxyRequestMatchesFilters(
  ProxyRequestRow row, {
  required int nowMs,
  String? protocol,
  int? statusClass,
  String? method,
  bool errorsOnly = false,
  String? network,
  String appQuery = '',
  String outboundQuery = '',
  int rangeMs = 0,
}) {
  final capture = row.capture;
  final request = row.request;
  if (protocol != null) {
    if (capture == null ||
        capture.protocol.toLowerCase() != protocol.toLowerCase()) {
      return false;
    }
  }
  if (statusClass != null) {
    if (capture == null || capture.statusCode ~/ 100 != statusClass) {
      return false;
    }
  }
  if (method != null) {
    if (capture == null ||
        capture.method.toUpperCase() != method.toUpperCase()) {
      return false;
    }
  }
  if (errorsOnly) {
    final isError =
        capture != null && (capture.mitmFailed || capture.statusCode >= 400);
    if (!isError) return false;
  }
  if (network != null) {
    if (request == null || request.network != network) return false;
  }
  if (appQuery.isNotEmpty) {
    if (request == null) return false;
    final labels = request.packages
        .map((pkg) => ProxyAppIdentityResolver.instance.lookup(pkg)?.label)
        .whereType<String>();
    final haystack =
        '${request.packages.join(' ')} ${labels.join(' ')} ${request.uid ?? ''}'
            .toLowerCase();
    if (!haystack.contains(appQuery)) return false;
  }
  if (outboundQuery.isNotEmpty) {
    if (request == null ||
        !request.outbound.toLowerCase().contains(outboundQuery)) {
      return false;
    }
  }
  if (rangeMs > 0) {
    final ts = row.timeMs;
    if (ts > 0 && ts < nowMs - rangeMs) return false;
  }
  return true;
}

/// 稳定排序（相等键保持原相对顺序）。
List<ProxyRequestRow> sortProxyRequestRows(
  List<ProxyRequestRow> rows,
  ProxyRequestsSortMode sortMode,
) {
  switch (sortMode) {
    case ProxyRequestsSortMode.order:
      return rows;
    case ProxyRequestsSortMode.newest:
      return stableSortBy(rows, (a, b) => b.timeMs.compareTo(a.timeMs));
    case ProxyRequestsSortMode.oldest:
      return stableSortBy(rows, (a, b) => a.timeMs.compareTo(b.timeMs));
    case ProxyRequestsSortMode.largest:
      return stableSortBy(rows, (a, b) => b.sizeBytes.compareTo(a.sizeBytes));
  }
}

/// 当前窗口经本地筛选后的行（同时转发后端可支持的过滤字段）。
List<ProxyRequestRow> visibleProxyRequestRows({
  required List<ProxyRequestRow> allRows,
  required String searchQuery,
  required int nowMs,
  String? protocol,
  int? statusClass,
  String? method,
  bool errorsOnly = false,
  String? network,
  String appQuery = '',
  String outboundQuery = '',
  int rangeMs = 0,
  ProxyRequestsSortMode sortMode = ProxyRequestsSortMode.order,
  int maxRendered = kProxyRequestsMaxRendered,
}) {
  final matched = allRows.where((row) {
    if (!proxyRequestMatchesSearch(row, searchQuery)) return false;
    if (!proxyRequestMatchesFilters(
      row,
      nowMs: nowMs,
      protocol: protocol,
      statusClass: statusClass,
      method: method,
      errorsOnly: errorsOnly,
      network: network,
      appQuery: appQuery,
      outboundQuery: outboundQuery,
      rangeMs: rangeMs,
    )) {
      return false;
    }
    return true;
  }).toList();
  final sorted = sortProxyRequestRows(matched, sortMode);
  return sorted.length <= maxRendered
      ? sorted
      : sorted.sublist(0, maxRendered);
}

/// 按 [keyOf] 聚合为 Top [limit] 行（计数降序，字节次序）。
List<ProxyRequestGroupRow> proxyGroupTop(
  List<RequestRecord> records,
  String Function(RequestRecord record) keyOf, {
  int limit = kProxyRequestsGroupLimit,
}) {
  final counts = <String, int>{};
  final bytes = <String, int>{};
  for (final record in records) {
    final key = keyOf(record);
    counts[key] = (counts[key] ?? 0) + 1;
    bytes[key] =
        (bytes[key] ?? 0) + record.uploadBytes + record.downloadBytes;
  }
  final rows = counts.keys
      .map((key) => ProxyRequestGroupRow(
            label: key,
            count: counts[key]!,
            bytes: bytes[key]!,
          ))
      .toList()
    ..sort((a, b) {
      final byCount = b.count.compareTo(a.count);
      return byCount != 0 ? byCount : b.bytes.compareTo(a.bytes);
    });
  return rows.take(limit).toList();
}

/// 时间线趋势：按分钟分桶计数，取最近 [kProxyRequestsTrendBucketCount] 个桶。
List<int> proxyTrendBuckets(List<RequestRecord> records) {
  final buckets = <int, int>{};
  for (final record in records) {
    if (record.openTsMs <= 0) continue;
    final bucket = record.openTsMs ~/ kProxyRequestsTrendBucketMs;
    buckets[bucket] = (buckets[bucket] ?? 0) + 1;
  }
  if (buckets.isEmpty) return const <int>[];
  final keys = buckets.keys.toList()..sort();
  final recent = keys.length <= kProxyRequestsTrendBucketCount
      ? keys
      : keys.sublist(keys.length - kProxyRequestsTrendBucketCount);
  return recent.map((key) => buckets[key]!).toList();
}

/// App 归属展示：可解析时优先人类可读应用名，其次包名，再次 `UID <n>`，
/// 无包名且 `uid == null` 时显式「未知应用」。
String proxyAppLabelForRequest(RequestRecord record) {
  if (record.packages.isNotEmpty) {
    final packageName = record.packages.first;
    final identity = ProxyAppIdentityResolver.instance.lookup(packageName);
    if (identity != null && identity.label.isNotEmpty) return identity.label;
    return packageName;
  }
  if (record.uid != null) return 'UID ${record.uid}';
  return '未知应用';
}

/// 记录归属应用的图标路径；无包名 / 未解析 / 无图标 → `null`（不渲染前导图标）。
String? proxyAppIconPathForRequest(RequestRecord record) {
  if (record.packages.isEmpty) return null;
  return ProxyAppIdentityResolver.instance
      .lookup(record.packages.first)
      ?.iconPath;
}

/// 单条请求的分享文本摘要。
String proxyRequestShareText(ProxyRequestRow row) {
  final buffer = StringBuffer()
    ..writeln('${row.method.isEmpty ? '—' : row.method} ${row.host}')
    ..write(row.path.isEmpty ? '' : row.path);
  final capture = row.capture;
  if (capture != null && capture.url.isNotEmpty) {
    buffer
      ..writeln()
      ..write(capture.url);
  }
  return buffer.toString().trim();
}

/// 导出文件名时间戳（`yyyyMMdd_HHmmss`）。
String proxyExportTimestamp(DateTime now) {
  return '${now.year}${_two(now.month)}${_two(now.day)}_'
      '${_two(now.hour)}${_two(now.minute)}${_two(now.second)}';
}

/// 两位补零。
String proxyTwoDigits(int value) => value.toString().padLeft(2, '0');

String _two(int value) => proxyTwoDigits(value);

/// 毫秒时间戳 → `HH:mm:ss`（0 = 空）。
String proxyFormatTime(int tsMs) {
  if (tsMs <= 0) return '';
  final time = DateTime.fromMillisecondsSinceEpoch(tsMs).toLocal();
  return '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';
}

/// 毫秒时间戳 → `yyyy-MM-dd HH:mm:ss`（0 = 空）。
String proxyFormatDateTime(int tsMs) {
  if (tsMs <= 0) return '';
  final time = DateTime.fromMillisecondsSinceEpoch(tsMs).toLocal();
  return '${time.year}-${_two(time.month)}-${_two(time.day)} '
      '${_two(time.hour)}:${_two(time.minute)}:${_two(time.second)}';
}
