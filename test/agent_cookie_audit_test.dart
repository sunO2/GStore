import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_cookie_audit.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('AgentCookieAudit', () {
    test('record 后 load：最新在前，字段完整', () async {
      await AgentCookieAudit.record(
        domain: 'example.com',
        reason: 'same_site',
        attach: true,
        requiresConfirmation: false,
        confirmed: false,
        time: 1000,
      );
      await AgentCookieAudit.record(
        domain: 'evil.test',
        reason: 'cross_site',
        attach: false,
        requiresConfirmation: true,
        confirmed: false,
        time: 2000,
      );

      final entries = await AgentCookieAudit.load();
      expect(entries, hasLength(2));

      final latest = entries.first;
      expect(latest.time, 2000);
      expect(latest.domain, 'evil.test');
      expect(latest.reason, 'cross_site');
      expect(latest.attach, isFalse);
      expect(latest.requiresConfirmation, isTrue);
      expect(latest.confirmed, isFalse);

      final older = entries.last;
      expect(older.time, 1000);
      expect(older.domain, 'example.com');
      expect(older.reason, 'same_site');
      expect(older.attach, isTrue);
      expect(older.requiresConfirmation, isFalse);
      expect(older.reasonLabel, '同站点');
    });

    test('超过 maxEntries 只保留最新的记录', () async {
      const total = AgentCookieAudit.maxEntries + 5;
      for (var i = 0; i < total; i++) {
        await AgentCookieAudit.record(
          domain: 'd$i.test',
          reason: 'same_site',
          attach: true,
          requiresConfirmation: false,
          confirmed: false,
          time: i,
        );
      }

      final entries = await AgentCookieAudit.load();
      expect(entries, hasLength(AgentCookieAudit.maxEntries));
      // 最新在前：第 total-1 条在首位，最旧的 5 条被截断。
      expect(entries.first.domain, 'd${total - 1}.test');
      expect(entries.first.time, total - 1);
      expect(entries.last.domain, 'd5.test');
      expect(entries.last.time, 5);
    });

    test('只存域名/原因/布尔/时间，不包含任何 Cookie 值', () async {
      await AgentCookieAudit.record(
        domain: 'api.example.com',
        reason: 'allowlisted',
        attach: true,
        requiresConfirmation: false,
        confirmed: true,
        time: 3000,
      );

      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(AgentCookieAudit.key) ?? '';
      expect(raw, isNotEmpty);

      final decoded = jsonDecode(raw) as List;
      final item = Map<String, dynamic>.from(decoded.single as Map);
      expect(
        item.keys.toSet(),
        <String>{
          'time',
          'domain',
          'reason',
          'attach',
          'requiresConfirmation',
          'confirmed',
        },
      );
      expect(item['domain'], 'api.example.com');
      expect(item['reason'], 'allowlisted');
      expect(item['attach'], isTrue);
      expect(item['confirmed'], isTrue);

      // 防御性断言：审计内容里不能出现 Cookie 名值对或常见凭证字段。
      final lower = raw.toLowerCase();
      for (final forbidden in const [
        'cookie=',
        'set-cookie',
        'sid=',
        'session=',
        'authorization',
        'bearer ',
      ]) {
        expect(lower, isNot(contains(forbidden)), reason: forbidden);
      }
    });

    test('clear 清空全部记录', () async {
      await AgentCookieAudit.record(
        domain: 'example.com',
        reason: 'off',
        attach: false,
        requiresConfirmation: false,
        confirmed: false,
      );
      expect(await AgentCookieAudit.load(), isNotEmpty);

      await AgentCookieAudit.clear();
      expect(await AgentCookieAudit.load(), isEmpty);
    });

    test('损坏的 JSON 安全回退为空列表', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        AgentCookieAudit.key: 'not-a-json-array',
      });
      expect(await AgentCookieAudit.load(), isEmpty);
    });

    test('reason 标签覆盖常见判定，未知原因原样返回', () {
      expect(cookieAuditReasonLabel('same_site'), '同站点');
      expect(cookieAuditReasonLabel('cross_site'), '跨站');
      expect(cookieAuditReasonLabel('allowlisted'), '已授权域名');
      expect(cookieAuditReasonLabel('no_page_context'), '无页面上下文');
      expect(cookieAuditReasonLabel('off'), '已关闭');
      expect(cookieAuditReasonLabel('something_new'), 'something_new');
    });
  });
}
