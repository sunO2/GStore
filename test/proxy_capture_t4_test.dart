// T4 capture 性能 / 交互补充测试：
// * Body 搜索防抖与派生结果稳定；
// * 大正文截断预览、显示全部、hex 预览上限、保存 / 复制 / 改写仍用完整数据；
// * 格式化失败回退原文；
// * CA 页安装后 / 回前台静默重探信任状态（不整页 loading 闪烁）；
// * 抓包设置 AppBar 保存按钮、未保存提示与保存中禁用。

import 'dart:async';
import 'dart:convert';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gstore/core/design/app_components.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/service/proxy_ca_service.dart';
import 'package:gstore/page/proxy/proxy_capture_ca_page.dart';
import 'package:gstore/page/proxy/proxy_capture_detail_page.dart';
import 'package:gstore/page/proxy/proxy_capture_settings_page.dart';
import 'package:gstore/page/proxy/proxy_settings_facade.dart';

// ==================== 测试宿主 / 工具 ====================

Widget _host(Widget child) => MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: child,
    );

void _useTallSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(1200, 3600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settleLoad(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
  await tester.pump();
}

Future<void> _tapSegment(WidgetTester tester, String name) async {
  await tester.tap(find.byKey(Key('seg_$name')));
  await tester.pump();
  await tester.pump();
}

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

String _selectableText(WidgetTester tester, String key) {
  final editable = tester.widget<EditableText>(
    find.descendant(
      of: find.byKey(Key(key)),
      matching: find.byType(EditableText),
    ),
  );
  return editable.controller.text;
}

// ==================== 详情页假实现 ====================

class _FakeDetailFacade implements ProxyCaptureDetailFacade {
  _FakeDetailFacade(this.value);

  final CaptureDetail value;

  @override
  Future<CaptureDetail> detail(int recordId) async => value;
}

CaptureDetail _detail({
  List<int> reqBody = const <int>[],
  List<int> respBody = const <int>[],
  String contentType = 'text/plain',
  String respHeaders = 'Content-Type: text/plain',
}) {
  return CaptureDetail(
    recordId: 7,
    requestRecordId: 3,
    connId: 'conn-1',
    host: 'example.com',
    method: 'GET',
    scheme: 'https',
    url: 'https://example.com/api/data',
    statusCode: 200,
    protocol: 'h2',
    reqHeaders: 'Accept: */*',
    respHeaders: respHeaders,
    reqBody: reqBody,
    respBody: respBody,
    contentType: contentType,
    startedAtMs: 1700000000000,
    finishedAtMs: 1700000000100,
    durationMs: 100,
  );
}

List<String> _captureClipboard(WidgetTester tester) {
  final captured = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        final args = call.arguments;
        if (args is Map && args['text'] is String) {
          captured.add(args['text'] as String);
        }
      }
      return null;
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });
  return captured;
}

// ==================== CA 假实现 ====================

const String _caPem =
    '-----BEGIN CERTIFICATE-----\nABC\n-----END CERTIFICATE-----\n';
final Uint8List _caDer = Uint8List.fromList(<int>[1, 2, 3, 4]);
const String _caFingerprint = 'AA:BB:CC:DD';

CaptureCaInfo _generatedCa() => CaptureCaInfo(
      generated: true,
      pem: _caPem,
      derBase64: base64Encode(_caDer),
      fingerprintSha256: _caFingerprint,
    );

class _FakeCaFacade implements ProxyCaptureCaFacade {
  _FakeCaFacade({CaptureCaInfo? info}) : info = info ?? const CaptureCaInfo();

  CaptureCaInfo info;

  @override
  Future<CaptureCaInfo> caGet() async => info;

  @override
  Future<CaptureCaInfo> caGenerate({bool regenerate = false}) async {
    info = _generatedCa();
    return info;
  }

  @override
  Future<CaptureCaResetResult> caReset() async {
    info = const CaptureCaInfo();
    return const CaptureCaResetResult(ok: true, cleared: true);
  }
}

class _FakeCaService implements ProxyCaService {
  bool installed = false;
  int installedCalls = 0;
  Completer<bool>? pendingProbe;

  @override
  Future<CaInstallResult> installUserCa(Uint8List bytes) async {
    installed = true;
    return const CaInstallResult(
      ok: true,
      code: 'USER_KEYCHAIN_LAUNCHED',
      action: 'keychain',
      userActionRequired: true,
      installed: false,
    );
  }

  @override
  Future<CaInstallResult> installSystemCa(String pem) async {
    installed = true;
    return const CaInstallResult(
      ok: true,
      code: 'SYSTEM_CA_INSTALLED',
      installed: true,
    );
  }

  @override
  Future<bool> detectRoot() async => true;

  @override
  Future<bool> systemCaInstalled({String? pem}) async {
    installedCalls++;
    final pending = pendingProbe;
    if (pending != null) return pending.future;
    return installed;
  }
}

// ==================== 抓包设置假实现 ====================

class _FakeInstalledAppsProvider implements ProxyInstalledAppsProvider {
  @override
  Future<List<InstalledAppOption>> list() async => const <InstalledAppOption>[];
}

class _FakeSettingsFacade implements ProxyCaptureSettingsFacade {
  CaptureConfig config = const CaptureConfig();
  Completer<CaptureConfig>? pendingSave;
  int setCalls = 0;
  CaptureConfig? lastSet;

  @override
  Future<CaptureConfig> configGet() async => config;

  @override
  Future<CaptureConfig> configSet(CaptureConfig next) async {
    setCalls++;
    lastSet = next;
    final pending = pendingSave;
    if (pending != null) {
      final result = await pending.future;
      config = result;
      return result;
    }
    config = next;
    return next;
  }

  @override
  Future<CaptureStorageStats> storageStats() async =>
      const CaptureStorageStats(retained: 1, capacity: 8);
}

// ==================== 测试 ====================

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('抓包详情 Body 性能', () {
    testWidgets('搜索防抖：期间不扫描，最后一次输入生效', (tester) async {
      _useTallSurface(tester);
      final body = utf8.encode('alpha beta alpha gamma');
      await tester.pumpWidget(_host(ProxyCaptureDetailPage(
        recordId: 7,
        facade: _FakeDetailFacade(_detail(respBody: body)),
      )));
      await _settleLoad(tester);
      await _tapSegment(tester, 'response');

      final field = find.byKey(const Key('body_search_resp'));
      await tester.enterText(field, 'alpha');
      await tester.pump();
      expect(find.byKey(const Key('body_search_hit_resp')), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('body_search_hit_resp')), findsNothing);

      // 防抖计时内再次输入 → 前一次 alpha 统计被取消，只保留 beta。
      await tester.enterText(field, 'beta');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('body_search_hit_resp')), findsNothing);
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const Key('body_search_hit_resp')), findsOneWidget);
      expect(find.textContaining('命中 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('格式化视图稳定重建不丢缓存结果；非法 JSON 回退原文不崩', (tester) async {
      _useTallSurface(tester);
      const raw = '{"a":1,"b":2}';
      final detail = _detail(
        respBody: utf8.encode(raw),
        contentType: 'application/json',
        respHeaders: 'Content-Type: application/json',
      );
      await tester.pumpWidget(_host(ProxyCaptureDetailPage(
        recordId: 7,
        facade: _FakeDetailFacade(detail),
      )));
      await _settleLoad(tester);
      await _tapSegment(tester, 'response');
      await tester.tap(find.byKey(const Key('body_format_resp')));
      await tester.pump();
      const formatted = '{\n  "a": 1,\n  "b": 2\n}';
      expect(_selectableText(tester, 'body_text_resp'), formatted);

      // 相同输入重建（bytes 引用不变）仍展示已缓存格式化结果。
      await tester.pumpWidget(_host(ProxyCaptureDetailPage(
        recordId: 7,
        facade: _FakeDetailFacade(detail),
      )));
      await tester.pump();
      expect(_selectableText(tester, 'body_text_resp'), formatted);
      expect(tester.takeException(), isNull);

      // 非法 JSON：格式化回退原文，不抛异常。
      await tester.pumpWidget(_host(ProxyCaptureDetailPage(
        key: const ValueKey<int>(2),
        recordId: 7,
        facade: _FakeDetailFacade(_detail(
          respBody: utf8.encode('{"broken":'),
          contentType: 'application/json',
          respHeaders: 'Content-Type: application/json',
        )),
      )));
      await _settleLoad(tester);
      await _tapSegment(tester, 'response');
      await tester.tap(find.byKey(const Key('body_format_resp')));
      await tester.pump();
      expect(_selectableText(tester, 'body_text_resp'), '{"broken":');
      expect(tester.takeException(), isNull);
    });

    testWidgets('大正文默认截断预览；显示全部 / hex 预览上限；保存 / 复制 / 改写用完整数据',
        (tester) async {
      _useTallSurface(tester);
      final clipboard = _captureClipboard(tester);
      final full = Uint8List.fromList(List<int>.filled(70000, 65)); // 70000 × 'A'
      Uint8List? savedBytes;
      String? savedName;
      String? rewriteBody;
      await tester.pumpWidget(_host(ProxyCaptureDetailPage(
        recordId: 7,
        facade: _FakeDetailFacade(_detail(
          respBody: full,
          contentType: 'text/plain',
          respHeaders: 'Content-Type: text/plain',
        )),
        onUseAsRewriteResponse: (body) => rewriteBody = body,
        saveFile: ({
          required String fileName,
          required Uint8List bytes,
          required List<String> allowedExtensions,
        }) async {
          savedName = fileName;
          savedBytes = bytes;
          return '/tmp/$fileName';
        },
      )));
      await _settleLoad(tester);
      await _tapSegment(tester, 'response');

      expect(find.byKey(const Key('body_truncated_resp')), findsOneWidget);
      expect(find.textContaining('已截断预览'), findsOneWidget);
      expect(find.byKey(const Key('body_show_all_resp')), findsOneWidget);
      expect(find.byKey(const Key('body_save_full_resp')), findsOneWidget);

      // 默认仅渲染 64 KiB 预览。
      final preview = _selectableText(tester, 'body_text_resp');
      expect(preview.length, 64 * 1024);
      expect(preview.length, lessThan(full.length));

      // 「保存到文件」写完整原始字节。
      await tester.tap(find.byKey(const Key('body_save_full_resp')));
      await _flush(tester);
      expect(savedBytes, isNotNull);
      expect(savedBytes!.length, full.length);
      expect(savedBytes, equals(full));
      expect(savedName, isNotNull);

      // 复制与改写使用完整解码文本，而非截断预览。
      await tester.tap(find.byKey(const Key('body_copy_resp')));
      await _flush(tester);
      expect(clipboard.last.length, full.length);

      await tester.tap(find.byKey(const Key('body_rewrite_resp')));
      await tester.pump();
      expect(rewriteBody, isNotNull);
      expect(rewriteBody!.length, full.length);

      // hex 模式预览按同一上限生成，不含超出预览的最后部分。
      await tester.tap(find.byKey(const Key('body_hex_resp')));
      await tester.pump();
      final hexPreview = _selectableText(tester, 'body_hex_view_resp');
      expect(hexPreview, contains('0000fff0'));
      expect(hexPreview, isNot(contains('00010000')));

      // 显示全部后提示消失，当前 hex 与原始视图均展示完整内容。
      await tester.tap(find.byKey(const Key('body_show_all_resp')));
      await tester.pump();
      expect(find.byKey(const Key('body_truncated_resp')), findsNothing);
      final hexFull = _selectableText(tester, 'body_hex_view_resp');
      expect(hexFull, contains('00010000'));

      await tester.tap(find.byKey(const Key('body_raw_resp')));
      await tester.pump();
      expect(_selectableText(tester, 'body_text_resp').length, full.length);
      expect(tester.takeException(), isNull);
    });
  });

  group('抓包 CA 信任重探', () {
    testWidgets('安装系统证书后自动重探信任状态（不整页 loading）', (tester) async {
      _useTallSurface(tester);
      final service = _FakeCaService();
      await tester.pumpWidget(_host(ProxyCaptureCaPage(
        facade: _FakeCaFacade(info: _generatedCa()),
        caService: service,
      )));
      await _settleLoad(tester);
      await tester.pump();
      expect(service.installedCalls, 1);
      expect(
        find.byKey(const Key('capture_ca_trust_not_installed')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('capture_ca_install_system')));
      await _flush(tester);
      await tester.pump();

      expect(service.installedCalls, 2);
      expect(
        find.byKey(const Key('capture_ca_trust_installed')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('capture_ca_trust_not_installed')),
        findsNothing,
      );
      expect(find.byType(AppLoading), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('安装用户证书后自动重探信任状态', (tester) async {
      _useTallSurface(tester);
      final service = _FakeCaService();
      await tester.pumpWidget(_host(ProxyCaptureCaPage(
        facade: _FakeCaFacade(info: _generatedCa()),
        caService: service,
      )));
      await _settleLoad(tester);
      await tester.pump();
      expect(service.installedCalls, 1);

      await tester.tap(find.byKey(const Key('capture_ca_install_user')));
      await _flush(tester);
      await tester.pump();

      expect(service.installedCalls, 2);
      expect(
        find.byKey(const Key('capture_ca_trust_installed')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('后台返回前台自动静默重探（保留旧状态直到结果返回）', (tester) async {
      _useTallSurface(tester);
      final service = _FakeCaService();
      await tester.pumpWidget(_host(ProxyCaptureCaPage(
        facade: _FakeCaFacade(info: _generatedCa()),
        caService: service,
      )));
      await _settleLoad(tester);
      await tester.pump();
      expect(service.installedCalls, 1);
      expect(
        find.byKey(const Key('capture_ca_trust_not_installed')),
        findsOneWidget,
      );

      final pending = Completer<bool>();
      service
        ..installed = true
        ..pendingProbe = pending;

      // 完整合法的前台 → 后台 → 前台生命周期序列（页面内 SelectableText 的
      // EditableText 注册了 AppLifecycleListener，会校验状态转换合法性）。
      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      // 重探进行中：不切整页 loading，不 flicker 成 unknown。
      expect(service.installedCalls, 2);
      expect(find.byType(AppLoading), findsNothing);
      expect(
        find.byKey(const Key('capture_ca_trust_not_installed')),
        findsOneWidget,
      );

      pending.complete(true);
      await tester.pump();
      await tester.pump();
      expect(
        find.byKey(const Key('capture_ca_trust_installed')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('capture_ca_trust_not_installed')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('抓包设置 AppBar 保存 / dirty 提示', () {
    testWidgets('AppBar 保存按钮与底部保存共享 _save；dirty 时显示未保存提示', (tester) async {
      _useTallSurface(tester);
      final facade = _FakeSettingsFacade();
      await tester.pumpWidget(_host(ProxyCaptureSettingsPage(
        facade: facade,
        installedApps: _FakeInstalledAppsProvider(),
      )));
      await _settleLoad(tester);

      expect(find.byKey(const Key('capture_settings_save_appbar')), findsOneWidget);
      expect(find.byKey(const Key('capture_settings_save')), findsOneWidget);
      expect(find.byKey(const Key('capture_settings_dirty')), findsNothing);

      await tester.tap(find.byKey(const Key('capture_toggle_body')));
      await tester.pump();
      expect(find.byKey(const Key('capture_settings_dirty')), findsOneWidget);
      expect(find.text('未保存'), findsOneWidget);

      await tester.tap(find.byKey(const Key('capture_settings_save_appbar')));
      await tester.pump();
      await tester.pump();

      expect(facade.setCalls, 1);
      expect(facade.lastSet!.captureBody, isFalse);
      expect(find.byKey(const Key('capture_settings_dirty')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('保存中 AppBar 与底部保存按钮均禁用，完成后恢复', (tester) async {
      _useTallSurface(tester);
      final facade = _FakeSettingsFacade();
      await tester.pumpWidget(_host(ProxyCaptureSettingsPage(
        facade: facade,
        installedApps: _FakeInstalledAppsProvider(),
      )));
      await _settleLoad(tester);

      await tester.tap(find.byKey(const Key('capture_toggle_body')));
      await tester.pump();

      final pending = Completer<CaptureConfig>();
      facade.pendingSave = pending;
      await tester.tap(find.byKey(const Key('capture_settings_save_appbar')));
      await tester.pump();

      expect(
        tester
            .widget<IconButton>(
              find.byKey(const Key('capture_settings_save_appbar')),
            )
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('capture_settings_save')))
            .onPressed,
        isNull,
      );

      pending.complete(facade.lastSet!);
      await tester.pump();
      await tester.pump();

      expect(facade.setCalls, 1);
      expect(find.byKey(const Key('capture_settings_dirty')), findsNothing);
      expect(
        tester
            .widget<IconButton>(
              find.byKey(const Key('capture_settings_save_appbar')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
