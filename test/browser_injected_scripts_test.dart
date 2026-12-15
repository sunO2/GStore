import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_injected_scripts.dart';
import 'package:gstore/core/webview/web_userscript.dart';

WebUserScript _script({
  String id = 's1',
  String name = 'Test',
  String match = 'https://example.com/*',
}) =>
    WebUserScript(
      id: id,
      name: name,
      matches: match.isEmpty ? const [] : [match],
      code: 'console.log(1);',
      installedAt: 1,
      updatedAt: 1,
    );

void main() {
  group('内建注入脚本', () {
    test('三个内建脚本都只注入主框架并把令牌放在闭包里', () {
      final scripts = buildBrowserInjectedScripts(
        bridgeToken: 'bridge-token',
        enabledScripts: const [],
        tokenForScript: (_) => 'unused',
      );
      expect(scripts, hasLength(3));
      for (final script in scripts) {
        expect(script.forMainFrameOnly, isTrue);
        expect(script.allowedOriginRules, {'*'});
        expect(script.source, contains('bridge-token'));
        expect(script.source.contains('window.__gsToken'), isFalse);
      }
      expect(scripts[0].source, contains("callHandler('gstoreOpenLink'"));
      expect(scripts[1].source, contains("callHandler('gstoreBlobChunk'"));
      expect(scripts[2].source, contains("callHandler(\n        'gstoreScroll'"));
    });

    test('启用用户脚本追加在内建脚本之后，令牌由回调提供', () {
      final tokens = <String, String>{};
      final script = _script();
      final scripts = buildBrowserInjectedScripts(
        bridgeToken: 'bridge-token',
        enabledScripts: [script],
        tokenForScript: (id) => tokens.putIfAbsent(id, () => 'script-token'),
      );
      expect(scripts, hasLength(4));
      expect(tokens['s1'], 'script-token');
      final injected = scripts.last;
      expect(injected.source, contains('script-token'));
      expect(injected.source, contains("callHandler('gstoreUserscript'"));
      expect(injected.forMainFrameOnly, isTrue);
      expect(injected.allowedOriginRules, {'https://example.com'});
    });

    test('没有匹配规则的用户脚本不生成注入项', () {
      final scripts = buildBrowserInjectedScripts(
        bridgeToken: 'bridge-token',
        enabledScripts: [_script(id: 'empty', match: '')],
        tokenForScript: (_) => 'unused',
      );
      expect(scripts, hasLength(3));
    });

    test('资源和性能采集脚本保持可用', () {
      expect(browserResourceScript, contains('document.querySelectorAll'));
      expect(browserResourceScript, contains("JSON.stringify(out.slice(0, 100))"));
      expect(
        browserPerformanceResourcesScript,
        contains('performance.getEntriesByType'),
      );
      expect(browserNightModeCss, contains('filter: invert(1)'));
    });
  });
}
