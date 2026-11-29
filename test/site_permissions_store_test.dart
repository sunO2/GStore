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
    await SitePermissionStore.instance.set(
      'https://a.com',
      [SitePermissionKind.camera],
      SitePermissionDecision.allow,
    );
    await SitePermissionStore.instance.set(
      'https://b.com',
      [SitePermissionKind.camera],
      SitePermissionDecision.deny,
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

  test('持久化后能读回，clear 生效', () async {
    await SitePermissionStore.instance.set(
      'https://a.com',
      [SitePermissionKind.microphone, SitePermissionKind.geolocation],
      SitePermissionDecision.allow,
    );
    await SitePermissionStore.instance.load(force: true);
    expect(
      SitePermissionStore.instance.decisionFor(
        'https://a.com',
        SitePermissionKind.microphone,
      ),
      SitePermissionDecision.allow,
    );
    expect(
      SitePermissionStore.instance.entries['https://a.com'],
      hasLength(2),
    );

    await SitePermissionStore.instance.clearOrigin('https://a.com');
    await SitePermissionStore.instance.load(force: true);
    expect(SitePermissionStore.instance.entries, isEmpty);
  });
}
