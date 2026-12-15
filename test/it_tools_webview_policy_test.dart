import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/it_tools_webview_policy.dart';

void main() {
  const entryPath = '/data/user/0/app/app_flutter/it_tools/index.html';
  final policy = ItToolsWebViewPolicy(entryPath: entryPath);

  group('IT-Tools 主框架导航白名单', () {
    test('只允许入口文件（含 query/hash）与 about:blank', () {
      expect(
        policy.allowNavigation(
          Uri.parse('file://$entryPath?hostTheme=%2318a058&hostEmbed=1#/json'),
        ),
        isTrue,
      );
      expect(policy.allowNavigation(Uri.parse('file://$entryPath')), isTrue);
      expect(policy.allowNavigation(Uri.parse('about:blank')), isTrue);
    });

    test('拒绝其它本地文件、目录穿越、外部网络与危险协议', () {
      for (final raw in [
        'file:///data/user/0/app/app_flutter/it_tools/other.html',
        'file:///data/user/0/app/app_flutter/it_tools/../secret.html',
        'file:///data/user/0/app/app_flutter/it_tools/%2e%2e/secret.html',
        'file:///data/user/0/app/app_flutter/it_tools/%2e%2e%2fsecret.html',
        'file:///data/user/0/app/app_flutter/it_tools_evil/a.js',
        'file:///etc/passwd',
        'https://example.com/',
        'http://127.0.0.1/',
        'content://com.example/x',
        'javascript:alert(1)',
        'intent://scan/#Intent;end',
        'data:text/html,<b>x</b>',
        'about:srcdoc',
      ]) {
        expect(
          policy.allowNavigation(Uri.parse(raw)),
          isFalse,
          reason: raw,
        );
      }
    });
  });

  group('IT-Tools 子资源协议白名单', () {
    test('允许解压目录内 file 以及 data/blob/about:blank', () {
      for (final raw in [
        'file:///data/user/0/app/app_flutter/it_tools/assets/index-abc.js',
        'file://$entryPath',
        'data:font/woff2;base64,AA',
        'blob:file:///data/user/0/app/app_flutter/it_tools/x',
        'about:blank',
      ]) {
        expect(policy.allowResource(Uri.parse(raw)), isTrue, reason: raw);
      }
    });

    test('拒绝目录外 file、目录穿越、外联网络与其它协议', () {
      for (final raw in [
        'file:///data/user/0/app/app_flutter/it_tools/../secret.txt',
        'file:///data/user/0/app/app_flutter/it_tools/%2e%2e/secret.txt',
        'file:///data/user/0/app/app_flutter/it_tools_evil/a.js',
        'file:///etc/passwd',
        'https://example.com/tracker.js',
        'http://example.com/a',
        'content://com.example/x',
        'intent://scan/#Intent;end',
        'javascript:alert(1)',
      ]) {
        expect(
          policy.allowResource(Uri.parse(raw)),
          isFalse,
          reason: raw,
        );
      }
    });
  });
}
