/// Cookie 隐私 P2-7：会话 Cookie 可配置 TTL 的单元测试。
///
/// 覆盖：超龄剔除 / 未超龄保留 / 旧格式兼容（无 `storedAt`）/ 显式
/// `expiresAt` 仍按原语义 / `TTL <= 0` 不限制 / `exportJson` 剔除。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/http/cookie_sync.dart';
import 'package:gstore/core/request_debug/debug_cookie_jar.dart';

class _FakePersistence implements CookiePersistencePort {
  _FakePersistence([this.data]);

  String? data;
  int writes = 0;

  @override
  Future<String?> read() async => data;

  @override
  Future<void> write(String value) async {
    data = value;
    writes++;
  }

  @override
  Future<void> clear() async {
    data = null;
  }
}

/// 构造一条持久化 JSON 中的 Cookie；`includeStoredAt: false` 模拟旧格式。
Map<String, dynamic> _cookie({
  String host = 'example.com',
  String name = 'sid',
  String value = 'abc',
  DateTime? expiresAt,
  DateTime? storedAt,
  bool includeStoredAt = true,
}) {
  final map = <String, dynamic>{
    'host': host,
    'name': name,
    'value': value,
    'domain': host,
    'path': '/',
    'expiresAt': expiresAt?.millisecondsSinceEpoch,
    'hostOnly': true,
    'secure': false,
    'httpOnly': false,
    'sameSite': null,
  };
  if (includeStoredAt) {
    map['storedAt'] = (storedAt ?? DateTime.now()).millisecondsSinceEpoch;
  }
  return map;
}

String _payload(List<Map<String, dynamic>> cookies) =>
    jsonEncode(<String, dynamic>{'version': 1, 'cookies': cookies});

void main() {
  test('超过 TTL 的会话 Cookie 在 ensureLoaded 后被剔除', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(storedAt: DateTime.now().subtract(const Duration(seconds: 2))),
    ]));
    final jar = DebugCookieJar(
      persistence: persistence,
      sessionCookieTtl: const Duration(seconds: 1),
    );

    await jar.ensureLoaded();

    expect(jar.snapshot(), isEmpty);
    expect(jar.cookieHeaderFor('example.com'), isEmpty,
        reason: '超龄会话 Cookie 不得继续回发');
  });

  test('未超过 TTL 的会话 Cookie 保留，导出时带 storedAt', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(storedAt: DateTime.now().subtract(const Duration(minutes: 1))),
    ]));
    final jar = DebugCookieJar(persistence: persistence);

    await jar.ensureLoaded();

    final snapshot = jar.snapshot();
    expect(snapshot['example.com'], hasLength(1));
    expect(snapshot['example.com']!.single.name, 'sid');
    expect(snapshot['example.com']!.single.value, 'abc');
    expect(jar.cookieHeaderFor('example.com'), 'sid=abc');

    final exported = jsonDecode(jar.exportJson()) as Map<String, dynamic>;
    final cookies = exported['cookies'] as List;
    expect(cookies, hasLength(1));
    expect((cookies.single as Map)['storedAt'], isA<int>(),
        reason: '持久化格式必须包含 storedAt，读回后才能继续做 TTL 判定');
  });

  test('旧格式（无 storedAt）按加载时间补齐，不立即剔除', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(includeStoredAt: false),
    ]));
    final jar = DebugCookieJar(
      persistence: persistence,
      sessionCookieTtl: const Duration(seconds: 1),
    );

    await jar.ensureLoaded();

    expect(jar.snapshot()['example.com'], hasLength(1),
        reason: '升级后旧数据不得立即清空，避免全部掉登录态');
    expect(jar.cookieHeaderFor('example.com'), 'sid=abc');
  });

  test('带 expiresAt 的 Cookie 只按自身过期时间判定（TTL 不影响）', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(
        name: 'future',
        expiresAt: DateTime.now().add(const Duration(days: 1)),
        storedAt: DateTime.now().subtract(const Duration(days: 365)),
      ),
      _cookie(
        name: 'past',
        expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
      ),
    ]));
    final jar = DebugCookieJar(
      persistence: persistence,
      sessionCookieTtl: const Duration(seconds: 1),
    );

    await jar.ensureLoaded();

    final cookies = jar.snapshot()['example.com'];
    expect(cookies?.map((c) => c.name).toList(), <String>['future'],
        reason: '未来 expiresAt 必须保留、过去 expiresAt 必须剔除');
  });

  test('TTL <= 0 表示不限制，会话 Cookie 永久保留', () async {
    for (final ttl in <Duration>[
      Duration.zero,
      const Duration(days: -1),
    ]) {
      final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
        _cookie(storedAt: DateTime.now().subtract(const Duration(days: 365))),
      ]));
      final jar = DebugCookieJar(
        persistence: persistence,
        sessionCookieTtl: ttl,
      );

      await jar.ensureLoaded();

      expect(jar.snapshot()['example.com'], hasLength(1),
          reason: 'TTL=$ttl 时不应剔除会话 Cookie');
    }
  });

  test('默认 30 天 TTL 会剔除超龄会话 Cookie', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(storedAt: DateTime.now().subtract(const Duration(days: 31))),
    ]));
    final jar = DebugCookieJar(persistence: persistence);

    await jar.ensureLoaded();

    expect(jar.snapshot(), isEmpty);
  });

  test('exportJson 不导出超过 TTL 的会话 Cookie', () async {
    final persistence = _FakePersistence(_payload(<Map<String, dynamic>>[
      _cookie(name: 'session', storedAt: DateTime.now()),
      _cookie(
        name: 'keep',
        expiresAt: DateTime.now().add(const Duration(days: 1)),
        storedAt: DateTime.now(),
      ),
    ]));
    final jar = DebugCookieJar(
      persistence: persistence,
      sessionCookieTtl: const Duration(milliseconds: 200),
    );

    await jar.ensureLoaded();
    expect(jar.snapshot()['example.com'], hasLength(2));

    // 让会话 Cookie 超过 TTL（此时内存中仍存在）。
    await Future<void>.delayed(const Duration(milliseconds: 400));

    final exported = jsonDecode(jar.exportJson()) as Map<String, dynamic>;
    final names = (exported['cookies'] as List)
        .map((raw) => (raw as Map)['name'])
        .toList();
    expect(names, <String>['keep'], reason: '超龄会话 Cookie 不得落盘');
    expect(jar.snapshot()['example.com']!.map((c) => c.name).toList(),
        <String>['keep'],
        reason: '导出时内存条目也应被清理');
  });
}
