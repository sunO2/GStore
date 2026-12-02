import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/security/secret_redactor.dart';

void main() {
  group('SecretRedactor headers', () {
    test('cookies summarize, auth redacts, normal headers survive', () {
      final out = SecretRedactor.redactHeaders({
        'Cookie': 'sid=abc; theme=dark',
        'Set-Cookie': 'sid=abc; HttpOnly',
        'Authorization': 'Bearer xyz',
        'Content-Type': 'application/json',
      });
      expect(out['Cookie'], '<redacted: 2 cookies>');
      expect(out['Set-Cookie'], '<redacted: 2 cookies>');
      expect(out['Authorization'], SecretRedactor.placeholder);
      expect(out['Content-Type'], 'application/json');
    });
  });

  group('SecretRedactor json', () {
    test('deep redacts sensitive keys but keeps structure', () {
      final out = SecretRedactor.redactJson({
        'user': 'alice',
        'password': 'p@ss',
        'nested': {
          'access_token': 'abc',
          'safe': 1,
        },
        'list': [
          {'api_key': 'k1'},
          {'value': 'ok'},
        ],
      }) as Map<String, Object?>;

      expect(out['user'], 'alice');
      expect(out['password'], SecretRedactor.placeholder);
      final nested = out['nested'] as Map<String, Object?>;
      expect(nested['access_token'], SecretRedactor.placeholder);
      expect(nested['safe'], 1);
      final list = out['list'] as List<Object?>;
      expect((list[0] as Map<String, Object?>)['api_key'],
          SecretRedactor.placeholder);
      expect((list[1] as Map<String, Object?>)['value'], 'ok');
    });
  });

  group('SecretRedactor text', () {
    test('redacts header lines and bearer tokens', () {
      final text = '''
GET /api HTTP/1.1
Cookie: sid=abc; theme=dark
Authorization: Bearer xyz
Content-Type: application/json

token 数量 3 不应该被误伤
''';
      final out = SecretRedactor.redactText(text);
      expect(out, isNot(contains('sid=abc')));
      expect(out, contains('Cookie: <redacted: 2 cookies>'));
      expect(out, isNot(contains('Bearer xyz')));
      expect(out, contains('token 数量 3 不应该被误伤'));
    });

    test('redacts sensitive key=value and JSON-like values', () {
      final out = SecretRedactor.redactText(
        'password=p@ss&access_token=abc&name=alice '
        '{"api_key":"k1","safe":"ok"}',
      );
      expect(out, isNot(contains('p@ss')));
      expect(out, isNot(contains('abc')));
      expect(out, isNot(contains('k1')));
      expect(out, contains('password=<redacted>'));
      expect(out, contains('name=alice'));
      expect(out, contains('"safe":"ok"'));
    });
  });

  group('SecretRedactor url', () {
    test('redacts sensitive query values only', () {
      final out = SecretRedactor.redactUrl(
        'https://example.com/a?token=abc&name=alice&x-api-key=k1',
      );
      expect(out, contains('https://example.com/a'));
      expect(out, isNot(contains('token=abc')));
      expect(out, isNot(contains('k1')));
      expect(out, contains('name=alice'));
    });
  });

  test('summarizeCookies counts non-empty parts', () {
    expect(SecretRedactor.summarizeCookies('a=1; b=2; '),
        '<redacted: 2 cookies>');
    expect(SecretRedactor.summarizeCookies(''), SecretRedactor.placeholder);
  });
}
