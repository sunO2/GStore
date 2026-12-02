/// Cookie 隐私（P2-1 / P2-2）：Cookie 管理弹层与响应 Cookie 页签的值默认打码。
///
/// 覆盖：
/// - [CookieManagerSheet] 默认渲染 `••••••`，不出现明文；
/// - 点击「显示」先弹二次确认，确认后仅该条转明文，再次点击「隐藏」立即复原；
/// - [ResponseViewer] 响应 Cookie 页签同样默认打码，确认后显示原值，切换页签复原。
///
/// 全程无网络：Cookie 由 [DebugCookieJar] 内存 store 构造，响应由
/// [DebugResponse] 构造；弹层复用 `appNavigatorKey` 全局通道（与生产一致）。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/request_debug/debug_cookie_jar.dart';
import 'package:gstore/core/request_debug/debug_models.dart';
import 'package:gstore/core/request_debug/debug_response.dart';
import 'package:gstore/page/request_debug/cookie_manager_sheet.dart';
import 'package:gstore/page/request_debug/response_viewer.dart';

const String _mask = '••••••';

/// 测试宿主：与 `lib/main.dart` 相同的全局通道（Navigator / ScaffoldMessenger），
/// 否则 [AppDialogs] 的统一底部弹层拿不到呈现宿主。
Widget _host(Widget child) => MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: Scaffold(body: child),
    );

/// 读取某个 key 下文本控件的纯文本（`Text` / `SelectableText`）。
String _plainTextOf(WidgetTester tester, String key) {
  final widget = tester.widget(find.byKey(Key(key)));
  if (widget is SelectableText) return widget.data ?? '';
  if (widget is Text) return widget.data ?? '';
  if (widget is RichText) return widget.text.toPlainText();
  return '';
}

DebugResponse _response() => const DebugResponse(
      statusCode: 200,
      headers: <String, List<String>>{
        'set-cookie': <String>['sid=secret-session-token; Path=/'],
      },
      bodyText: 'ok',
      cookies: <DebugCookie>[
        DebugCookie(name: 'sid', value: 'secret-session-token', path: '/'),
      ],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CookieManagerSheet 默认打码', () {
    testWidgets('初始不出现明文，显示为固定掩码', (tester) async {
      final jar = DebugCookieJar()
        ..store('example.com', <String, List<String>>{
          'set-cookie': <String>[
            'sid=secret-session-token; Path=/',
            'lang=en; Path=/',
          ],
        });

      await tester.pumpWidget(_host(CookieManagerSheet(jar: jar)));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('cookie-manager-reveal-example.com-sid')),
        findsOneWidget,
      );
      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-sid'),
        'sid = $_mask',
      );
      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-lang'),
        'lang = $_mask',
      );
      // 两个字段都不得泄露原值。
      expect(find.textContaining('secret-session-token'), findsNothing);
      expect(find.textContaining('= en'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('点击显示需二次确认，确认后仅该条转明文', (tester) async {
      final jar = DebugCookieJar()
        ..store('example.com', <String, List<String>>{
          'set-cookie': <String>[
            'sid=secret-session-token; Path=/',
            'lang=en; Path=/',
          ],
        });

      await tester.pumpWidget(_host(CookieManagerSheet(jar: jar)));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('cookie-manager-reveal-example.com-sid')),
      );
      await tester.pumpAndSettle();

      // 二次确认弹层出现（标题 + 风险提示）。
      expect(find.text('显示 Cookie 值'), findsOneWidget);
      expect(
        find.text('Cookie 可能包含登录态，确认仅在本人设备查看？'),
        findsOneWidget,
      );
      // 确认前仍是打码态。
      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-sid'),
        'sid = $_mask',
      );

      await tester.tap(find.widgetWithText(FilledButton, '显示'));
      await tester.pumpAndSettle();

      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-sid'),
        'sid = secret-session-token',
      );
      // 仅该条转明文，其他 cookie 仍打码。
      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-lang'),
        'lang = $_mask',
      );
      expect(tester.takeException(), isNull);

      // 再次点击「隐藏」立即恢复打码，不再弹确认。
      await tester.tap(
        find.byKey(const Key('cookie-manager-reveal-example.com-sid')),
      );
      await tester.pumpAndSettle();
      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-sid'),
        'sid = $_mask',
      );
      expect(find.text('显示 Cookie 值'), findsNothing);
      expect(find.textContaining('secret-session-token'), findsNothing);
    });

    testWidgets('取消确认后保持打码', (tester) async {
      final jar = DebugCookieJar()
        ..store('example.com', <String, List<String>>{
          'set-cookie': <String>['sid=secret-session-token; Path=/'],
        });

      await tester.pumpWidget(_host(CookieManagerSheet(jar: jar)));
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('cookie-manager-reveal-example.com-sid')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();

      expect(
        _plainTextOf(tester, 'cookie-manager-value-example.com-sid'),
        'sid = $_mask',
      );
      expect(find.textContaining('secret-session-token'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('ResponseViewer Cookie 页签默认打码', () {
    testWidgets('默认打码 → 确认后显示 → 切换页签复原', (tester) async {
      await tester.pumpWidget(_host(ResponseViewer(response: _response())));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('response-tab-cookies')));
      await tester.pumpAndSettle();

      expect(
        _plainTextOf(tester, 'response-cookie-sid-value'),
        _mask,
      );
      expect(find.textContaining('secret-session-token'), findsNothing);
      expect(
        find.byKey(const Key('response-cookie-reveal-sid-0')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('response-cookie-reveal-sid-0')));
      await tester.pumpAndSettle();
      expect(find.text('显示 Cookie 值'), findsOneWidget);
      // 确认前不打码泄露。
      expect(find.textContaining('secret-session-token'), findsNothing);

      await tester.tap(find.widgetWithText(FilledButton, '显示'));
      await tester.pumpAndSettle();
      expect(
        _plainTextOf(tester, 'response-cookie-sid-value'),
        'secret-session-token',
      );

      // 切到「头」再切回「Cookie」→ 恢复打码。
      await tester.tap(find.byKey(const Key('response-tab-headers')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('response-tab-cookies')));
      await tester.pumpAndSettle();

      expect(_plainTextOf(tester, 'response-cookie-sid-value'), _mask);
      expect(tester.takeException(), isNull);
    });
  });

  group('ResponseViewer 头页签 Set-Cookie 默认打码', () {
    testWidgets('Set-Cookie 打码 → 确认后显示 → 切换页签复原', (tester) async {
      const response = DebugResponse(
        statusCode: 200,
        headers: <String, List<String>>{
          'set-cookie': <String>['sid=secret-session-token; Path=/; HttpOnly'],
          'content-type': <String>['text/plain'],
        },
        bodyText: 'ok',
      );

      await tester.pumpWidget(_host(ResponseViewer(response: response)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('response-tab-headers')));
      await tester.pumpAndSettle();

      // Set-Cookie 默认打码；其他响应头保持原样。
      expect(
        _plainTextOf(tester, 'response-header-set-cookie-0-value'),
        _mask,
      );
      expect(
        _plainTextOf(tester, 'response-header-content-type-1-value'),
        'text/plain',
      );

      await tester.tap(
        find.byKey(const Key('response-header-reveal-set-cookie-0')),
      );
      await tester.pumpAndSettle();

      // 二次确认弹层出现，确认前不打码泄露原值。
      expect(find.text('显示 Cookie 值'), findsOneWidget);
      expect(
        find.text('Cookie 可能包含登录态，确认仅在本人设备查看？'),
        findsOneWidget,
      );
      expect(
        _plainTextOf(tester, 'response-header-set-cookie-0-value'),
        _mask,
      );

      await tester.tap(find.widgetWithText(FilledButton, '显示'));
      await tester.pumpAndSettle();
      expect(
        _plainTextOf(tester, 'response-header-set-cookie-0-value'),
        'sid=secret-session-token; Path=/; HttpOnly',
      );

      // 切走再切回 → 恢复打码。
      await tester.tap(find.byKey(const Key('response-tab-body')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('response-tab-headers')));
      await tester.pumpAndSettle();
      expect(
        _plainTextOf(tester, 'response-header-set-cookie-0-value'),
        _mask,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
