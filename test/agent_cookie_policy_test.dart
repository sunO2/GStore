import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_cookie_policy.dart';

void main() {
  group('AgentCookiePolicy.evaluate', () {
    test('off：任何请求都不携带，也不需要确认', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://example.com/api',
        mode: AgentCookieMode.off,
      );
      expect(decision.attach, isFalse);
      expect(decision.requiresConfirmation, isFalse);
      expect(decision.reason, 'off');
      expect(decision.domain, 'example.com');
    });

    test('sameSite：同站点携带', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://example.com/api',
        mode: AgentCookieMode.sameSite,
      );
      expect(decision.attach, isTrue);
      expect(decision.requiresConfirmation, isFalse);
      expect(decision.reason, 'same_site');
    });

    test('sameSite：子域 / www / 大小写 / 端口都算同站点', () {
      expect(
        AgentCookiePolicy.evaluate(
          pageUrl: 'https://www.Example.com:443/page',
          targetUrl: 'https://api.example.com:8443/v1',
          mode: AgentCookieMode.sameSite,
        ).attach,
        isTrue,
      );
      expect(
        AgentCookiePolicy.evaluate(
          pageUrl: 'https://api.example.com/page',
          targetUrl: 'https://example.com/v1',
          mode: AgentCookieMode.sameSite,
        ).attach,
        isTrue,
      );
    });

    test('sameSite：跨站默认不带，首次需要确认', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://evil.test/collect',
        mode: AgentCookieMode.sameSite,
      );
      expect(decision.attach, isFalse);
      expect(decision.requiresConfirmation, isTrue);
      expect(decision.reason, 'cross_site');
      expect(decision.domain, 'evil.test');
    });

    test('sameSite：目标在 allowlist 时跨站也允许', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://api.other.test/v1',
        mode: AgentCookieMode.sameSite,
        allowedDomains: const {'https://WWW.Api.Other.test:443/'},
      );
      expect(decision.attach, isTrue);
      expect(decision.reason, 'allowlisted');
    });

    test('allowlist：命中允许，未命中需要确认', () {
      final allowed = AgentCookiePolicy.evaluate(
        pageUrl: null,
        targetUrl: 'https://api.example.com/v1',
        mode: AgentCookieMode.allowlist,
        allowedDomains: const {'api.example.com'},
      );
      expect(allowed.attach, isTrue);
      expect(allowed.requiresConfirmation, isFalse);
      expect(allowed.reason, 'allowlisted');

      final denied = AgentCookiePolicy.evaluate(
        pageUrl: null,
        targetUrl: 'https://api.example.com/v1',
        mode: AgentCookieMode.allowlist,
      );
      expect(denied.attach, isFalse);
      expect(denied.requiresConfirmation, isTrue);
      expect(denied.reason, 'not_allowlisted');
    });

    test('allowlist：同站点也不会自动携带，必须显式授权', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://api.example.com/v1',
        mode: AgentCookieMode.allowlist,
      );
      expect(decision.attach, isFalse);
      expect(decision.requiresConfirmation, isTrue);
      expect(decision.reason, 'not_allowlisted');
    });

    test('allowlist：已确认（本次/始终）但未落白名单时放行', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: null,
        targetUrl: 'https://api.example.com/v1',
        mode: AgentCookieMode.allowlist,
        domainConfirmed: true,
      );
      expect(decision.attach, isTrue);
      expect(decision.requiresConfirmation, isFalse);
      expect(decision.reason, 'confirmed');
    });

    test('主助手没有页面上下文：默认不带并提示需要页面上下文', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: null,
        targetUrl: 'https://api.example.com/v1',
        mode: AgentCookieMode.sameSite,
      );
      expect(decision.attach, isFalse);
      expect(decision.requiresConfirmation, isTrue);
      expect(decision.reason, 'no_page_context');
    });

    test('已确认过的域名（本次/始终）放行', () {
      final decision = AgentCookiePolicy.evaluate(
        pageUrl: 'https://example.com/page',
        targetUrl: 'https://evil.test/collect',
        mode: AgentCookieMode.sameSite,
        domainConfirmed: true,
      );
      expect(decision.attach, isTrue);
      expect(decision.requiresConfirmation, isFalse);
      expect(decision.reason, 'confirmed');
    });

    test('非法 URL 返回安全默认值，不抛异常', () {
      for (final target in ['', 'not a url', '://', 'https://']) {
        final decision = AgentCookiePolicy.evaluate(
          pageUrl: 'https://example.com',
          targetUrl: target,
          mode: AgentCookieMode.sameSite,
          allowedDomains: const {'example.com'},
          domainConfirmed: true,
        );
        expect(decision.attach, isFalse, reason: target);
        expect(decision.requiresConfirmation, isFalse, reason: target);
        expect(decision.reason, 'invalid_url', reason: target);
        expect(decision.domain, isNull, reason: target);
      }
    });
  });

  group('AgentCookiePolicy.siteDomain', () {
    test('去 www / 小写 / 去端口 / 去尾点', () {
      expect(
        AgentCookiePolicy.siteDomain('https://WWW.Example.COM:8443/a?b=1'),
        'example.com',
      );
      expect(
        AgentCookiePolicy.siteDomain('https://api.example.com./v1'),
        'api.example.com',
      );
      expect(AgentCookiePolicy.siteDomain('example.com/path'), 'example.com');
    });

    test('非法输入返回 null', () {
      expect(AgentCookiePolicy.siteDomain(''), isNull);
      expect(AgentCookiePolicy.siteDomain('https://'), isNull);
      expect(AgentCookiePolicy.siteDomain('not a url'), isNull);
    });

    test('normalizeDomain / isSameSite', () {
      expect(AgentCookiePolicy.normalizeDomain('www.Foo.test'), 'foo.test');
      expect(AgentCookiePolicy.isSameSite('example.com', 'api.example.com'),
          isTrue);
      expect(AgentCookiePolicy.isSameSite('example.com', 'evil.test'), isFalse);
    });
  });
}
