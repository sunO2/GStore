/// HTTPDNS 域名映射：模型往返、校验与解析器匹配测试。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/request_debug/debug_http_dns.dart';
import 'package:gstore/core/request_debug/debug_models.dart';

void main() {
  group('HTTPDNS 校验', () {
    test('域名：接受精确域、通配子域与规范化输入', () {
      expect(validateDebugHttpDnsDomain('api.example.com'), isNull);
      expect(validateDebugHttpDnsDomain('*.Example.COM.'), isNull);
      expect(validateDebugHttpDnsDomain('localhost'), isNull);
      expect(
        normalizeDebugHttpDnsDomain(' API.Example.COM. '),
        'api.example.com',
      );
    });

    test('域名：拒绝空值、协议、端口、路径、非法字符与 IP', () {
      expect(validateDebugHttpDnsDomain(''), isNotNull);
      expect(validateDebugHttpDnsDomain('*.'), isNotNull);
      expect(validateDebugHttpDnsDomain('https://a.com'), isNotNull);
      expect(validateDebugHttpDnsDomain('a.com:8080'), isNotNull);
      expect(validateDebugHttpDnsDomain('a.com/path'), isNotNull);
      expect(validateDebugHttpDnsDomain('a..com'), isNotNull);
      expect(validateDebugHttpDnsDomain('1.2.3.4'), isNotNull);
      expect(validateDebugHttpDnsDomain('-bad.com'), isNotNull);
    });

    test('IP 字段：严格区分 IPv4 与 IPv6，空值视为未配置', () {
      expect(validateDebugHttpDnsIpv4(''), isNull);
      expect(validateDebugHttpDnsIpv4('10.0.0.1'), isNull);
      expect(validateDebugHttpDnsIpv4('2001:db8::1'), isNotNull);
      expect(validateDebugHttpDnsIpv4('999.1.1.1'), isNotNull);
      expect(validateDebugHttpDnsIpv6(''), isNull);
      expect(validateDebugHttpDnsIpv6('2001:db8::1'), isNull);
      expect(validateDebugHttpDnsIpv6('10.0.0.1'), isNotNull);
    });

    test('整份配置：重复域名 / 空映射 / 未启用不生效', () {
      expect(
        validateDebugHttpDnsConfig(
          const DebugHttpDnsConfig(
            enabled: true,
            entries: <DebugHttpDnsEntry>[
              DebugHttpDnsEntry(domain: 'a.com', ipv4: '1.1.1.1'),
              DebugHttpDnsEntry(domain: 'A.COM', ipv6: '::1'),
            ],
          ),
        ),
        contains('域名重复'),
      );
      expect(
        validateDebugHttpDnsConfig(
          const DebugHttpDnsConfig(
            enabled: true,
            entries: <DebugHttpDnsEntry>[DebugHttpDnsEntry(domain: 'a.com')],
          ),
        ),
        contains('至少填写'),
      );
      expect(
        validateDebugHttpDnsConfig(const DebugHttpDnsConfig(enabled: true)),
        contains('至少添加'),
      );
      expect(
        validateDebugHttpDnsConfig(const DebugHttpDnsConfig(enabled: false)),
        isNull,
      );
    });
  });

  group('DebugHttpDnsResolver', () {
    test('未启用 / 空配置：不生效', () {
      final disabled = DebugHttpDnsResolver.fromConfig(
        const DebugHttpDnsConfig(
          enabled: false,
          entries: <DebugHttpDnsEntry>[
            DebugHttpDnsEntry(domain: 'a.com', ipv4: '127.0.0.1'),
          ],
        ),
      );
      expect(disabled.isActive, isFalse);
      expect(disabled.addressesForHost('a.com'), isNull);

      final empty = DebugHttpDnsResolver.fromConfig(
        const DebugHttpDnsConfig(enabled: true),
      );
      expect(empty.isActive, isFalse);
    });

    test('精确匹配大小写 / 尾点无关，IPv4 在前 IPv6 在后', () {
      final resolver = DebugHttpDnsResolver.fromConfig(
        const DebugHttpDnsConfig(
          enabled: true,
          entries: <DebugHttpDnsEntry>[
            DebugHttpDnsEntry(
              domain: 'API.Example.com.',
              ipv4: '10.0.0.1',
              ipv6: '2001:db8::1',
            ),
          ],
        ),
      );
      final addresses = resolver.addressesForHost('api.example.com');
      expect(addresses, isNotNull);
      expect(addresses!.map((e) => e.address).toList(), <String>[
        '10.0.0.1',
        '2001:db8::1',
      ]);
      expect(resolver.addressesForHost('api.example.com.'), isNotNull);
      expect(resolver.addressesForHost('other.example.com'), isNull);
    });

    test('通配只匹配子域并取最长后缀；精确域优先；IP 字面量不匹配', () {
      final resolver = DebugHttpDnsResolver.fromConfig(
        const DebugHttpDnsConfig(
          enabled: true,
          entries: <DebugHttpDnsEntry>[
            DebugHttpDnsEntry(domain: '*.example.com', ipv4: '10.0.0.1'),
            DebugHttpDnsEntry(domain: '*.api.example.com', ipv4: '10.0.0.2'),
            DebugHttpDnsEntry(
              domain: 'fixed.api.example.com',
              ipv4: '10.0.0.3',
            ),
          ],
        ),
      );
      expect(
        resolver.addressesForHost('x.example.com')!.single.address,
        '10.0.0.1',
      );
      expect(
        resolver.addressesForHost('v1.api.example.com')!.single.address,
        '10.0.0.2',
      );
      expect(
        resolver.addressesForHost('fixed.api.example.com')!.single.address,
        '10.0.0.3',
      );
      expect(resolver.addressesForHost('example.com'), isNull);
      expect(resolver.addressesForHost('127.0.0.1'), isNull);
    });

    test('非法条目被忽略，有效条目仍可用', () {
      final resolver = DebugHttpDnsResolver.fromConfig(
        const DebugHttpDnsConfig(
          enabled: true,
          entries: <DebugHttpDnsEntry>[
            DebugHttpDnsEntry(domain: 'bad host', ipv4: '10.0.0.1'),
            DebugHttpDnsEntry(domain: 'bad-ip.com', ipv4: '999.1.1.1'),
            DebugHttpDnsEntry(domain: 'good.com', ipv6: '2001:db8::2'),
          ],
        ),
      );
      expect(resolver.isActive, isTrue);
      expect(resolver.addressesForHost('bad host'), isNull);
      expect(resolver.addressesForHost('bad-ip.com'), isNull);
      expect(
        resolver.addressesForHost('good.com')!.single.address,
        '2001:db8::2',
      );
    });
  });

  group('DebugRequest HTTPDNS 序列化', () {
    test('toJson / fromJson 往返保留配置，缺省旧数据为 null', () {
      final request = DebugRequest(
        id: 'r1',
        name: 'n',
        url: 'https://api.example.com/x',
        httpDns: const DebugHttpDnsConfig(
          enabled: true,
          entries: <DebugHttpDnsEntry>[
            DebugHttpDnsEntry(
              domain: 'api.example.com',
              ipv4: '10.0.0.1',
              ipv6: '2001:db8::1',
            ),
          ],
        ),
      );
      final decoded = DebugRequest.fromJson(request.toJson());
      expect(decoded.httpDns, isNotNull);
      expect(decoded.httpDns!.enabled, isTrue);
      expect(decoded.httpDns!.entries.single.domain, 'api.example.com');
      expect(decoded.httpDns!.entries.single.ipv4, '10.0.0.1');
      expect(decoded.httpDns!.entries.single.ipv6, '2001:db8::1');

      final legacy = DebugRequest.fromJson(<String, dynamic>{
        'id': 'r2',
        'name': 'old',
        'url': 'https://legacy.example/x',
      });
      expect(legacy.httpDns, isNull);
    });

    test('copyWith 支持显式 null 清空 HTTPDNS 配置', () {
      const config = DebugHttpDnsConfig(
        enabled: true,
        entries: <DebugHttpDnsEntry>[
          DebugHttpDnsEntry(domain: 'a.com', ipv4: '1.1.1.1'),
        ],
      );
      final request = DebugRequest(id: 'r1', name: 'n', httpDns: config);
      expect(request.copyWith(name: 'x').httpDns, same(config));
      expect(request.copyWith(httpDns: null).httpDns, isNull);
    });
  });
}
