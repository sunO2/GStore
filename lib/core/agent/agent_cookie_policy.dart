/// `httpRequest` 携带 WebView 登录 Cookie 的发送边界策略（纯逻辑，可单测）。
///
/// 目标（见 `docs/agent-cookie-privacy-plan.md` P1）：
/// - 默认只允许**同站点（含子域）**自动携带登录态；
/// - 跨站 / 主助手无页面上下文时默认不带，首次需要用户确认；
/// - 用户确认过的域名可以加入 allowlist（持久化在 [AgentCookieSettings]）。
///
/// 本文件不依赖 Flutter / SharedPreferences / WebView，只做“该不该带”的判定，
/// 真正的 Cookie 读写仍由 `UnifiedCookieJar` 完成。
library;

/// Cookie 发送模式。
enum AgentCookieMode {
  /// 完全不带。
  off,

  /// 仅同站点（页面 host 相同 / 互为子域）带；跨站需首次确认。
  sameSite,

  /// 仅 allowlist 内的域名带（其余需首次确认）。
  allowlist,
}

/// 一次 Cookie 发送判定的结果。
class AgentCookieDecision {
  const AgentCookieDecision({
    required this.attach,
    required this.requiresConfirmation,
    required this.reason,
    this.domain,
  });

  /// 是否允许携带 Cookie。
  final bool attach;

  /// 是否需要先向用户确认（首次跨站 / 未授权域名）。
  ///
  /// 用户确认后应调用 `AgentCookieSettings.addAllowedDomain`（“始终允许”）或
  /// 在本次会话内记住（“本次允许”），再重新判定即可得到 `attach=true`。
  final bool requiresConfirmation;

  /// 判定原因（用于审计日志，不含任何 Cookie 值）。
  ///
  /// 取值：`off` / `allowlisted` / `same_site` / `confirmed` / `cross_site` /
  /// `not_allowlisted` / `no_page_context` / `invalid_url`。
  final String reason;

  /// 规范化后的目标站点域名（`example.com`）；目标 URL 非法时为 `null`。
  final String? domain;

  bool get denied => !attach;

  @override
  String toString() => 'AgentCookieDecision(attach: $attach, '
      'requiresConfirmation: $requiresConfirmation, reason: $reason, '
      'domain: $domain)';
}

/// Cookie 发送策略（纯函数集合）。
class AgentCookiePolicy {
  AgentCookiePolicy._();

  /// 判定是否给 [targetUrl] 携带 Cookie。
  ///
  /// - [pageUrl]：当前 WebView 页面 URL；主助手没有页面上下文时传 `null`。
  /// - [mode]：用户设置的发送模式。
  /// - [allowedDomains]：已授权域名（会被规范化后比较）。
  /// - [domainConfirmed]：目标域名是否已被用户确认过（本次/始终）。
  ///
  /// 永不抛异常：非法 URL 一律返回不携带的安全默认值。
  static AgentCookieDecision evaluate({
    required String? pageUrl,
    required String targetUrl,
    required AgentCookieMode mode,
    Set<String> allowedDomains = const <String>{},
    bool domainConfirmed = false,
  }) {
    final target = siteDomain(targetUrl);
    if (target == null) {
      return const AgentCookieDecision(
        attach: false,
        requiresConfirmation: false,
        reason: 'invalid_url',
      );
    }

    if (mode == AgentCookieMode.off) {
      return AgentCookieDecision(
        attach: false,
        requiresConfirmation: false,
        reason: 'off',
        domain: target,
      );
    }

    final allowed = <String>{};
    for (final domain in allowedDomains) {
      final normalized = normalizeDomain(domain);
      if (normalized != null) allowed.add(normalized);
    }
    if (allowed.contains(target)) {
      return AgentCookieDecision(
        attach: true,
        requiresConfirmation: false,
        reason: 'allowlisted',
        domain: target,
      );
    }

    final pageDomain = pageUrl == null ? null : siteDomain(pageUrl);
    final sameSite =
        pageDomain != null && _sameSiteDomain(pageDomain, target);

    if (mode == AgentCookieMode.sameSite && sameSite) {
      return AgentCookieDecision(
        attach: true,
        requiresConfirmation: false,
        reason: 'same_site',
        domain: target,
      );
    }

    // 用户此前确认过（本次会话或“始终允许”但未落 allowlist）→ 放行。
    if (domainConfirmed) {
      return AgentCookieDecision(
        attach: true,
        requiresConfirmation: false,
        reason: 'confirmed',
        domain: target,
      );
    }

    final String reason;
    if (mode == AgentCookieMode.sameSite && pageDomain == null) {
      reason = 'no_page_context';
    } else if (mode == AgentCookieMode.sameSite) {
      reason = 'cross_site';
    } else {
      reason = 'not_allowlisted';
    }
    return AgentCookieDecision(
      attach: false,
      requiresConfirmation: true,
      reason: reason,
      domain: target,
    );
  }

  /// URL → 规范化站点域名；非法 / 空返回 `null`。
  ///
  /// 规则：小写、去端口（[Uri.host] 已不含端口）、去尾点、去 `www.`。
  /// 无 scheme 的裸域名（`example.com/path`）按 `https://` 解析。
  static String? siteDomain(String url) {
    final raw = url.trim();
    if (raw.isEmpty) return null;

    Uri? uri = Uri.tryParse(raw);
    if (uri == null || uri.host.isEmpty) {
      if (!raw.contains('://') && !raw.startsWith('/')) {
        uri = Uri.tryParse('https://$raw');
      }
    }
    var host = uri?.host.trim().toLowerCase() ?? '';
    if (host.isEmpty) return null;
    // 明显的非法 host（空格 / 路径分隔符 / 百分号转义）直接拒绝，避免把整段
    // 文本（如 `not a url` → `not%20a%20url`）当成域名。
    if (RegExp(r'[\s/?#%]').hasMatch(host)) return null;
    while (host.endsWith('.')) {
      host = host.substring(0, host.length - 1);
    }
    if (host.startsWith('www.')) host = host.substring(4);
    if (host.isEmpty || !host.contains('.')) {
      // `localhost` 等无点 host 仍可能是合法的本地调试目标，但 Agent 侧
      // SSRF 已拦截内网，这里保守地保留单标签 host。
      return host.isEmpty ? null : host;
    }
    return host;
  }

  /// 域名规范化（与 [siteDomain] 一致，但接受裸域名）。
  static String? normalizeDomain(String domain) => siteDomain(domain);

  /// 两个**已规范化**域名是否同站点（相同或互为子域）。
  static bool isSameSite(String pageDomain, String targetDomain) =>
      _sameSiteDomain(
        normalizeDomain(pageDomain) ?? pageDomain.toLowerCase(),
        normalizeDomain(targetDomain) ?? targetDomain.toLowerCase(),
      );

  static bool _sameSiteDomain(String pageBase, String targetBase) {
    if (pageBase.isEmpty || targetBase.isEmpty) return false;
    return pageBase == targetBase ||
        targetBase.endsWith('.$pageBase') ||
        pageBase.endsWith('.$targetBase');
  }
}
