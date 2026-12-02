import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/security/secret_redactor.dart';
import 'package:gstore/core/webview/webview_session_service.dart';

void main() {
  group('WebView eval 结果凭证扫描', () {
    test('document.cookie 形态的字符串值被打码，名称保留', () {
      final result = WebViewSessionService.debugRedactEvalResult(
        'sid=abcdef123456; theme=dark',
      );
      expect(result, contains('sid=${SecretRedactor.placeholder}'));
      expect(result, contains('theme=${SecretRedactor.placeholder}'));
      expect(result, isNot(contains('abcdef123456')));
      expect(result, isNot(contains('dark')));
    });

    test('单个键值对只有在值足够长时才当作凭证', () {
      expect(
        WebViewSessionService.debugRedactEvalResult('sid=abcdef123456'),
        'sid=${SecretRedactor.placeholder}',
      );
      expect(
        WebViewSessionService.debugRedactEvalResult('status=ok'),
        'status=ok',
      );
    });

    test('localStorage token JSON 被深脱敏', () {
      final result = WebViewSessionService.debugRedactEvalResult(
        '{"token":"local-token-value","name":"alice"}',
      );
      expect(result, contains('"token": "${SecretRedactor.placeholder}"'));
      expect(result, contains('"name": "alice"'));
      expect(result, isNot(contains('local-token-value')));
    });

    test('cookie 字符串数组（document.cookie.split）也逐个打码', () {
      final result = WebViewSessionService.debugRedactEvalResult(
        <Object?>['sid=cookie-value-123', 'theme=dark-mode'],
      );
      expect(result, isNot(contains('cookie-value-123')));
      expect(result, isNot(contains('dark-mode')));
      expect(result, contains('sid=${SecretRedactor.placeholder}'));
    });

    test('Map 结果深脱敏且普通字段保留', () {      final result = WebViewSessionService.debugRedactEvalResult(
        <String, Object?>{
          'access_token': 'secret-token',
          'user': {'name': 'alice', 'password': 'pw-123456'},
        },
      );
      expect(result, isNot(contains('secret-token')));
      expect(result, isNot(contains('pw-123456')));
      expect(result, contains('alice'));
    });

    test('普通文本与普通 JSON 不受影响', () {
      expect(
        WebViewSessionService.debugRedactEvalResult('hello world'),
        'hello world',
      );
      expect(
        WebViewSessionService.debugRedactEvalResult('{"count":3}'),
        contains('"count": 3'),
      );
    });

    test('Authorization 文本被脱敏', () {
      final result = WebViewSessionService.debugRedactEvalResult(
        'Authorization: Bearer abc.def.ghi',
      );
      expect(result, isNot(contains('abc.def.ghi')));
      expect(result, contains(SecretRedactor.placeholder));
    });
  });
}
