import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/agent/agent_cookie_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('AgentCookieSettings 模式', () {
    test('默认 sameSite', () async {
      expect(await AgentCookieSettings.loadMode(), AgentCookieMode.sameSite);
      expect(await AgentCookieSettings.loadEnabled(), isTrue);
    });

    test('兼容旧布尔开关：false → off，true → sameSite', () async {
      SharedPreferences.setMockInitialValues(
        <String, Object>{AgentCookieSettings.key: false},
      );
      expect(await AgentCookieSettings.loadMode(), AgentCookieMode.off);

      SharedPreferences.setMockInitialValues(
        <String, Object>{AgentCookieSettings.key: true},
      );
      expect(await AgentCookieSettings.loadMode(), AgentCookieMode.sameSite);
    });

    test('兼容旧模式字符串 off / sameSite', () async {
      for (final mode in const ['off', 'sameSite']) {
        SharedPreferences.setMockInitialValues(
          <String, Object>{AgentCookieSettings.modeKey: mode},
        );
        expect(
          (await AgentCookieSettings.loadMode()).name,
          mode,
        );
      }
    });

    test('saveMode 往返，包含 allowlist', () async {
      for (final mode in AgentCookieMode.values) {
        await AgentCookieSettings.saveMode(mode);
        expect(await AgentCookieSettings.loadMode(), mode);
      }
      await AgentCookieSettings.saveMode(AgentCookieMode.off);
      expect(await AgentCookieSettings.loadEnabled(), isFalse);
    });
  });

  group('AgentCookieSettings 域名授权', () {
    test('默认空列表', () async {
      expect(await AgentCookieSettings.loadAllowedDomains(), isEmpty);
    });

    test('添加时规范化（小写 / 去 www / 去端口 / 去 scheme）', () async {
      await AgentCookieSettings.addAllowedDomain('https://WWW.Example.com:8443');
      await AgentCookieSettings.addAllowedDomain('api.example.com');
      await AgentCookieSettings.addAllowedDomain('example.com.');

      expect(
        await AgentCookieSettings.loadAllowedDomains(),
        {'example.com', 'api.example.com'},
      );
    });

    test('重复添加去重，非法域名忽略', () async {
      await AgentCookieSettings.addAllowedDomain('example.com');
      await AgentCookieSettings.addAllowedDomain('EXAMPLE.com');
      await AgentCookieSettings.addAllowedDomain('not a url');
      expect(await AgentCookieSettings.loadAllowedDomains(), {'example.com'});
    });

    test('移除域名并撤销确认', () async {
      await AgentCookieSettings.addAllowedDomain('example.com');
      expect(await AgentCookieSettings.isDomainConfirmed('example.com'), isTrue);

      await AgentCookieSettings.removeAllowedDomain('www.Example.com');
      expect(await AgentCookieSettings.loadAllowedDomains(), isEmpty);
      expect(await AgentCookieSettings.isDomainConfirmed('example.com'), isFalse);
    });

    test('confirmDomain / unconfirmDomain 不影响 allowlist', () async {
      await AgentCookieSettings.confirmDomain('https://WWW.Foo.test:443');
      expect(await AgentCookieSettings.isDomainConfirmed('foo.test'), isTrue);
      expect(await AgentCookieSettings.loadAllowedDomains(), isEmpty);

      await AgentCookieSettings.unconfirmDomain('foo.test');
      expect(await AgentCookieSettings.isDomainConfirmed('foo.test'), isFalse);
    });

    test('兼容手写 JSON 数组字符串', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        AgentCookieSettings.allowedDomainsKey: '["WWW.Example.com", "foo.test"]',
      });
      expect(
        await AgentCookieSettings.loadAllowedDomains(),
        {'example.com', 'foo.test'},
      );
    });
  });
}
