/// 「请求调试」HTTPDNS 域名映射：校验、匹配与地址解析。
///
/// 语义：把请求域名（精确或 `*.example.com` 通配）解析到用户指定的 IPv4 /
/// IPv6；只替换「连接目标 IP」，请求 URL、`Host` 头、HTTPS SNI 与证书校验
/// 始终使用原始域名。同一域名同时配置 IPv4 / IPv6 时，按 IPv4 → IPv6 顺序
/// 尝试连接（前者失败自动回退下一个）。
library;

import 'dart:io';

import 'debug_models.dart';

/// 规范化域名：去空白、转小写、去尾部点与 IPv6 方括号。
String normalizeDebugHttpDnsDomain(String raw) {
  var value = raw.trim().toLowerCase();
  if (value.startsWith('[') && value.endsWith(']')) {
    value = value.substring(1, value.length - 1);
  }
  while (value.endsWith('.')) {
    value = value.substring(0, value.length - 1);
  }
  return value;
}

/// 校验单个域名映射条目（精确域名或 `*.` 通配子域）。
///
/// 返回 `null` 表示通过，否则为面向用户的中文错误文案。
String? validateDebugHttpDnsDomain(String raw) {
  final value = normalizeDebugHttpDnsDomain(raw);
  if (value.isEmpty) return '域名不能为空';
  final wildcard = value.startsWith('*.');
  final host = wildcard ? value.substring(2) : value;
  if (host.isEmpty) return '通配域名缺少主体（如 *.example.com）';
  if (RegExp(r'[\s/:?#@\[\]]').hasMatch(host)) {
    return '域名不能包含协议、端口、路径或特殊字符';
  }
  if (InternetAddress.tryParse(host) != null) {
    return '请填写域名；IP 地址无需映射';
  }
  if (host.length > 253) return '域名长度不能超过 253';
  for (final label in host.split('.')) {
    if (label.isEmpty) return '域名标签不能为空（不能出现连续点）';
    if (label.length > 63) return '域名标签不能超过 63 个字符';
    if (!RegExp(r'^[a-z0-9_]([a-z0-9_-]*[a-z0-9_])?$').hasMatch(label)) {
      return '域名包含非法字符：$label';
    }
  }
  return null;
}

/// 校验 IPv4 字段（空串视为未配置，合法返回 `null`）。
String? validateDebugHttpDnsIpv4(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  final parsed = InternetAddress.tryParse(value);
  if (parsed == null || parsed.type != InternetAddressType.IPv4) {
    return 'IPv4 格式无效：$value';
  }
  return null;
}

/// 校验 IPv6 字段（空串视为未配置，合法返回 `null`）。
String? validateDebugHttpDnsIpv6(String raw) {
  final value = raw.trim();
  if (value.isEmpty) return null;
  final parsed = InternetAddress.tryParse(value);
  if (parsed == null || parsed.type != InternetAddressType.IPv6) {
    return 'IPv6 格式无效：$value';
  }
  return null;
}

/// 校验整份 HTTPDNS 配置（仅校验已启用且非空配置；返回 `null` 表示通过）。
String? validateDebugHttpDnsConfig(DebugHttpDnsConfig? config) {
  if (config == null || !config.enabled) return null;
  if (config.entries.isEmpty) return '启用 HTTPDNS 前请至少添加一条域名映射';
  final seen = <String>{};
  for (var i = 0; i < config.entries.length; i++) {
    final entry = config.entries[i];
    final label = '第 ${i + 1} 条映射';
    final domainError = validateDebugHttpDnsDomain(entry.domain);
    if (domainError != null) return '$label：$domainError';
    final domain = normalizeDebugHttpDnsDomain(entry.domain);
    if (!seen.add(domain)) return '$label：域名重复（$domain）';
    final ipv4 = entry.ipv4?.trim() ?? '';
    final ipv6 = entry.ipv6?.trim() ?? '';
    if (ipv4.isEmpty && ipv6.isEmpty) {
      return '$label：至少填写一个 IPv4 或 IPv6';
    }
    final v4Error = validateDebugHttpDnsIpv4(ipv4);
    if (v4Error != null) return '$label：$v4Error';
    final v6Error = validateDebugHttpDnsIpv6(ipv6);
    if (v6Error != null) return '$label：$v6Error';
  }
  return null;
}

/// 已编译的 HTTPDNS 解析器：按配置生成「域名 → 候选 IP 列表」。
class DebugHttpDnsResolver {
  DebugHttpDnsResolver._(this._exact, this._wildcards);

  final Map<String, List<InternetAddress>> _exact;
  final Map<String, List<InternetAddress>> _wildcards;

  /// 空解析器（未启用 / 无有效映射）。
  static final DebugHttpDnsResolver empty = DebugHttpDnsResolver._(
    const <String, List<InternetAddress>>{},
    const <String, List<InternetAddress>>{},
  );

  /// 从配置构建解析器；非法条目被忽略（不抛异常）。
  factory DebugHttpDnsResolver.fromConfig(DebugHttpDnsConfig? config) {
    if (config == null || !config.isActive) return DebugHttpDnsResolver.empty;
    final exact = <String, List<InternetAddress>>{};
    final wildcards = <String, List<InternetAddress>>{};
    for (final entry in config.entries) {
      if (validateDebugHttpDnsDomain(entry.domain) != null) continue;
      final addresses = _addressesOf(entry);
      if (addresses.isEmpty) continue;
      final domain = normalizeDebugHttpDnsDomain(entry.domain);
      if (domain.startsWith('*.')) {
        wildcards[domain.substring(2)] = addresses;
      } else {
        exact[domain] = addresses;
      }
    }
    if (exact.isEmpty && wildcards.isEmpty) {
      return DebugHttpDnsResolver.empty;
    }
    return DebugHttpDnsResolver._(exact, wildcards);
  }

  static List<InternetAddress> _addressesOf(DebugHttpDnsEntry entry) {
    final out = <InternetAddress>[];
    void add(String? raw, InternetAddressType type) {
      final value = raw?.trim() ?? '';
      if (value.isEmpty) return;
      final parsed = InternetAddress.tryParse(value);
      if (parsed != null && parsed.type == type) out.add(parsed);
    }

    // 先 IPv4 后 IPv6：连接层失败时按序回退下一条地址。
    add(entry.ipv4, InternetAddressType.IPv4);
    add(entry.ipv6, InternetAddressType.IPv6);
    return out;
  }

  /// 是否有任何可用映射。
  bool get isActive => _exact.isNotEmpty || _wildcards.isNotEmpty;

  /// 已配置的精确域名（规范化后）。
  Iterable<String> get exactDomains => _exact.keys;

  /// 已配置的通配后缀（规范化后，不含 `*.`）。
  Iterable<String> get wildcardDomains => _wildcards.keys;

  /// 返回 [host] 命中的候选地址（IPv4 在前、IPv6 在后）；未命中返回 `null`。
  ///
  /// 精确匹配优先于通配；通配取最长后缀且只匹配子域名（`*.example.com`
  /// 不匹配裸域 `example.com`）。IP 字面量不参与映射。
  List<InternetAddress>? addressesForHost(String host) {
    if (!isActive) return null;
    final normalized = normalizeDebugHttpDnsDomain(host);
    if (normalized.isEmpty || InternetAddress.tryParse(normalized) != null) {
      return null;
    }
    final exact = _exact[normalized];
    if (exact != null) return exact;
    String? bestSuffix;
    List<InternetAddress>? best;
    for (final entry in _wildcards.entries) {
      final suffix = entry.key;
      if (normalized.endsWith('.$suffix') &&
          (bestSuffix == null || suffix.length > bestSuffix.length)) {
        bestSuffix = suffix;
        best = entry.value;
      }
    }
    return best;
  }
}
