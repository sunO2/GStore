import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_cookie_audit.dart';

void main() {
  group('exportCookieAuditJson', () {
    const entries = <AgentCookieAuditEntry>[
      AgentCookieAuditEntry(
        time: 1700000000000,
        domain: 'api.example.com',
        reason: 'same_site',
        attach: true,
        requiresConfirmation: false,
        confirmed: false,
      ),
      AgentCookieAuditEntry(
        time: 1700000001000,
        domain: 'evil.test',
        reason: 'not_allowlisted',
        attach: false,
        requiresConfirmation: true,
        confirmed: false,
      ),
      AgentCookieAuditEntry(
        time: 1700000002000,
        domain: 'cdn.example.com',
        reason: 'confirmed',
        attach: true,
        requiresConfirmation: true,
        confirmed: true,
      ),
    ];

    test('输出可解析的 JSON 数组，字段完整', () {
      final raw = exportCookieAuditJson(entries);
      final decoded = jsonDecode(raw);
      expect(decoded, isA<List<dynamic>>());

      final list = decoded as List<dynamic>;
      expect(list, hasLength(entries.length));

      const expectedKeys = <String>{
        'time',
        'domain',
        'reason',
        'attach',
        'requiresConfirmation',
        'confirmed',
      };

      for (var i = 0; i < entries.length; i++) {
        final item = Map<String, dynamic>.from(list[i] as Map);
        // 字段集合严格等于白名单：多一个都算泄露面。
        expect(item.keys.toSet(), expectedKeys);

        final entry = entries[i];
        expect(item['time'], entry.time);
        expect(item['domain'], entry.domain);
        expect(item['reason'], entry.reason);
        expect(item['attach'], entry.attach);
        expect(item['requiresConfirmation'], entry.requiresConfirmation);
        expect(item['confirmed'], entry.confirmed);
      }
    });

    test('保持传入顺序与记录类型（不把 bool 序列化成字符串）', () {
      final raw = exportCookieAuditJson(entries);
      final list = jsonDecode(raw) as List<dynamic>;

      expect((list.first as Map)['domain'], 'api.example.com');
      expect((list.last as Map)['domain'], 'cdn.example.com');
      expect((list.first as Map)['attach'], isA<bool>());
      expect((list.first as Map)['time'], isA<int>());
    });

    test('没有任何 Cookie / Header / 凭证值', () {
      final raw = exportCookieAuditJson(entries);
      final lower = raw.toLowerCase();

      for (final forbidden in const <String>[
        'cookie=',
        'set-cookie',
        'cookie:',
        'sid=',
        'session=',
        'authorization',
        'bearer ',
        'header',
        'token=',
        'password',
      ]) {
        expect(lower, isNot(contains(forbidden)), reason: forbidden);
      }
    });

    test('空列表导出为合法空数组', () {
      final raw = exportCookieAuditJson(const <AgentCookieAuditEntry>[]);
      expect(jsonDecode(raw), isEmpty);
    });
  });
}
