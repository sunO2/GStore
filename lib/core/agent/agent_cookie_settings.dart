import 'package:shared_preferences/shared_preferences.dart';

import 'agent_cookie_policy.dart';

export 'agent_cookie_policy.dart' show AgentCookieMode;

/// `httpRequest` 是否自动携带 / 回写 WebView 登录 Cookie，以及域名授权表。
///
/// 默认 `sameSite`：只有与当前页面同站点（或子域）的请求才复用登录态。
/// 主助手没有“当前页面”上下文时视为不匹配，不会携带 Cookie；跨站首次需要
/// 用户确认（确认后可加入 [allowedDomainsKey] 的域名 allowlist）。
///
/// 兼容旧数据：
/// - 旧布尔开关 `agent_http_use_webview_cookies`（false → `off`）；
/// - 旧 `agent_http_cookie_mode` 只有 `off` / `sameSite` 时照常读取。
class AgentCookieSettings {
  AgentCookieSettings._();

  static const String key = 'agent_http_use_webview_cookies';
  static const String modeKey = 'agent_http_cookie_mode';

  /// 已授权域名列表（SharedPreferences 字符串列表，只存域名，不存 Cookie 值）。
  static const String allowedDomainsKey = 'agent_cookie_allowlist';

  /// 已确认域名（“本次允许”持久化后不再重复询问）。
  static const String confirmedDomainsKey = 'agent_cookie_confirmed_domains';

  static Future<AgentCookieMode> loadMode() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(modeKey);
    if (raw != null && raw.isNotEmpty) {
      final normalized = raw.trim().toLowerCase();
      for (final mode in AgentCookieMode.values) {
        if (mode.name.toLowerCase() == normalized) return mode;
      }
      // 旧/未来版本写入的别名：开启语义按 sameSite 处理。
      if (normalized == 'on' || normalized == 'true') {
        return AgentCookieMode.sameSite;
      }
    }
    // 兼容旧布尔开关：false → off；true/缺省 → sameSite（不再全局放行）。
    final legacy = prefs.getBool(key);
    if (legacy == false) return AgentCookieMode.off;
    return AgentCookieMode.sameSite;
  }

  static Future<void> saveMode(AgentCookieMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(modeKey, mode.name);
    await prefs.setBool(key, mode != AgentCookieMode.off);
  }

  /// 兼容旧调用：true = sameSite，false = off。
  static Future<bool> loadEnabled() async =>
      await loadMode() != AgentCookieMode.off;

  static Future<void> saveEnabled(bool enabled) =>
      saveMode(enabled ? AgentCookieMode.sameSite : AgentCookieMode.off);

  // ========== 域名授权 ==========

  /// 读取已授权域名（已规范化、去重、排序）。
  static Future<Set<String>> loadAllowedDomains() async {
    final prefs = await SharedPreferences.getInstance();
    return _readDomains(prefs, allowedDomainsKey);
  }

  /// 覆盖写入已授权域名（自动规范化、去重）。
  static Future<void> saveAllowedDomains(Set<String> domains) async {
    final prefs = await SharedPreferences.getInstance();
    await _writeDomains(prefs, allowedDomainsKey, domains);
  }

  /// 添加一个已授权域名；非法域名忽略。同时标记为“已确认”。
  static Future<void> addAllowedDomain(String domain) async {
    final normalized = AgentCookiePolicy.normalizeDomain(domain);
    if (normalized == null) return;
    final prefs = await SharedPreferences.getInstance();
    final domains = _readDomains(prefs, allowedDomainsKey)..add(normalized);
    await _writeDomains(prefs, allowedDomainsKey, domains);
    final confirmed = _readDomains(prefs, confirmedDomainsKey)
      ..add(normalized);
    await _writeDomains(prefs, confirmedDomainsKey, confirmed);
  }

  /// 移除一个已授权域名；同时撤销“已确认”，下次重新询问。
  static Future<void> removeAllowedDomain(String domain) async {
    final normalized = AgentCookiePolicy.normalizeDomain(domain);
    if (normalized == null) return;
    final prefs = await SharedPreferences.getInstance();
    final domains = _readDomains(prefs, allowedDomainsKey)
      ..remove(normalized);
    await _writeDomains(prefs, allowedDomainsKey, domains);
    final confirmed = _readDomains(prefs, confirmedDomainsKey)
      ..remove(normalized);
    await _writeDomains(prefs, confirmedDomainsKey, confirmed);
  }

  /// 域名是否已被用户确认（“本次 / 始终允许”）。
  static Future<bool> isDomainConfirmed(String domain) async {
    final normalized = AgentCookiePolicy.normalizeDomain(domain);
    if (normalized == null) return false;
    final prefs = await SharedPreferences.getInstance();
    return _readDomains(prefs, confirmedDomainsKey).contains(normalized);
  }

  /// 标记域名为已确认（不改 allowlist）。
  static Future<void> confirmDomain(String domain) async {
    final normalized = AgentCookiePolicy.normalizeDomain(domain);
    if (normalized == null) return;
    final prefs = await SharedPreferences.getInstance();
    final confirmed = _readDomains(prefs, confirmedDomainsKey)
      ..add(normalized);
    await _writeDomains(prefs, confirmedDomainsKey, confirmed);
  }

  /// 撤销域名确认（不改 allowlist）。
  static Future<void> unconfirmDomain(String domain) async {
    final normalized = AgentCookiePolicy.normalizeDomain(domain);
    if (normalized == null) return;
    final prefs = await SharedPreferences.getInstance();
    final confirmed = _readDomains(prefs, confirmedDomainsKey)
      ..remove(normalized);
    await _writeDomains(prefs, confirmedDomainsKey, confirmed);
  }

  // ========== 内部 ==========

  static Set<String> _readDomains(SharedPreferences prefs, String key) {
    final out = <String>{};
    final stored = prefs.get(key);
    if (stored is List) {
      for (final value in stored) {
        final normalized = AgentCookiePolicy.normalizeDomain('$value');
        if (normalized != null) out.add(normalized);
      }
      return out;
    }
    // 兼容手写 JSON 数组的旧/异常数据。
    if (stored is String && stored.trim().isNotEmpty) {
      for (final part in stored.split(RegExp(r'[,\[\]"\s]+'))) {
        final normalized = AgentCookiePolicy.normalizeDomain(part);
        if (normalized != null) out.add(normalized);
      }
    }
    return out;
  }

  static Future<void> _writeDomains(
    SharedPreferences prefs,
    String key,
    Set<String> domains,
  ) async {
    final normalized = <String>{};
    for (final domain in domains) {
      final value = AgentCookiePolicy.normalizeDomain(domain);
      if (value != null) normalized.add(value);
    }
    final sorted = normalized.toList()..sort();
    await prefs.setStringList(key, sorted);
  }
}
