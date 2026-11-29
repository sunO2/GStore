import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/site_permissions_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await SitePermissionStore.instance.debugReset();
  });

  test('默认每个站点都是询问', () {
    expect(
      SitePermissionStore.instance.decisionFor(
        'https://a.com',
        SitePermissionKind.camera,
      ),
      SitePermissionDecision.ask,
    );
    expect(SitePermissionStore.instance.recordsFor('https://a.com'), isEmpty);
  });

  test('origin 规范化去掉路径和结尾斜杠', () {
    expect(
      SitePermissionStore.originOf('https://a.com/path/page?x=1'),
      'https://a.com',
    );
    expect(SitePermissionStore.originOf('https://a.com/'), 'https://a.com');
    expect(SitePermissionStore.originOf('http://a.com:8080/x'),
        'http://a.com:8080');
  });

  test('按域名隔离：允许 a 不影响 b', () async {
    await SitePermissionStore.instance.record(
      origin: 'https://a.com',
      kinds: [SitePermissionKind.camera],
      allow: true,
      persistent: true,
    );
    await SitePermissionStore.instance.record(
      origin: 'https://b.com',
      kinds: [SitePermissionKind.camera],
      allow: false,
      persistent: true,
    );
    expect(
      SitePermissionStore.instance.decisionFor(
        'https://a.com/page',
        SitePermissionKind.camera,
      ),
      SitePermissionDecision.allow,
    );
    expect(
      SitePermissionStore.instance.decisionFor(
        'https://b.com',
        SitePermissionKind.camera,
      ),
      SitePermissionDecision.deny,
    );
    expect(
      SitePermissionStore.instance.decisionFor(
        'https://c.com',
        SitePermissionKind.camera,
      ),
      SitePermissionDecision.ask,
    );
  });

  test('记录保留最后申请时间、次数与是否总是', () async {
    final before = DateTime.now().millisecondsSinceEpoch;
    await SitePermissionStore.instance.record(
      origin: 'https://a.com',
      kinds: [SitePermissionKind.camera],
      allow: true,
      persistent: true,
    );
    await SitePermissionStore.instance.record(
      origin: 'https://a.com',
      kinds: [SitePermissionKind.camera],
      allow: true,
      persistent: true,
    );
    final record = SitePermissionStore.instance.recordFor(
      'https://a.com',
      SitePermissionKind.camera,
    )!;
    expect(record.decision, SitePermissionDecision.allow);
    expect(record.persistent, isTrue);
    expect(record.scopeLabel, '总是');
    expect(record.requestCount, 2);
    expect(record.lastRequestedAt, greaterThanOrEqualTo(before));
  });

  test('「仅本次」只在会话内有效，不落盘', () async {
    await SitePermissionStore.instance.record(
      origin: 'https://a.com',
      kinds: [SitePermissionKind.microphone],
      allow: true,
      persistent: false,
    );
    final record = SitePermissionStore.instance.recordFor(
      'https://a.com',
      SitePermissionKind.microphone,
    )!;
    expect(record.persistent, isFalse);
    expect(record.scopeLabel, '仅本次');

    // 不落盘：prefs 里不应该出现这个 origin。
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('web_site_permissions_v1') ?? '';
    expect(raw.contains('a.com'), isFalse);
  });

  test('持久化后能读回，clear 生效', () async {
    await SitePermissionStore.instance.record(
      origin: 'https://a.com',
      kinds: [SitePermissionKind.microphone, SitePermissionKind.geolocation],
      allow: true,
      persistent: true,
    );
    await SitePermissionStore.instance.load(force: true);
    expect(
      SitePermissionStore.instance.recordsFor('https://a.com'),
      hasLength(2),
    );

    await SitePermissionStore.instance.clearOrigin('https://a.com');
    await SitePermissionStore.instance.load(force: true);
    expect(SitePermissionStore.instance.entries, isEmpty);
  });
}
