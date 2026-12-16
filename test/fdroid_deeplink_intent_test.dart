import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/fdroid/FdroidRepoDeepLink.dart';
import 'package:gstore/core/fdroid/fdroid_repo_intent_bridge.dart';
import 'package:gstore/core/routers.dart';

void main() {
  group('FdroidRepoIntentBridge：深链解析与 pending 消费', () {
    late List<String> navigatedRoutes;
    late List<String> logs;
    late FdroidRepoIntentBridge bridge;

    setUp(() {
      navigatedRoutes = <String>[];
      logs = <String>[];
      bridge = FdroidRepoIntentBridge(
        navigator: navigatedRoutes.add,
        logger: logs.add,
      );
    });

    tearDown(() {
      bridge.debugReset();
    });

    test('收到 fdroidrepos:// 深链：解析归一化、跳转仓库页并保留 pending', () {
      final link = bridge.debugFeed(
        'fdroidrepos://releases.bitwarden.com/fdroid/repo?fingerprint=Ab:Cd:Ef',
      );

      expect(link, isNotNull);
      expect(link!.url, 'https://releases.bitwarden.com/fdroid/repo');
      expect(link.fingerprint, 'ABCDEF');

      final pending = bridge.consumePending();
      expect(pending, isNotNull);
      expect(pending!.url, 'https://releases.bitwarden.com/fdroid/repo');
      expect(pending.fingerprint, 'ABCDEF');

      expect(navigatedRoutes, [AppRoute.fdroidRepo]);
    });

    test('fdroidrepo:// 深链归一化为 http', () {
      final link = bridge.debugFeed('fdroidrepo://192.168.1.5:8080/fdroid/repo');

      expect(link, isNotNull);
      expect(link!.url, 'http://192.168.1.5:8080/fdroid/repo');
      expect(link.fingerprint, isNull);
      expect(bridge.consumePending()!.url, 'http://192.168.1.5:8080/fdroid/repo');
    });

    test('consumePending 消费后清除，再次调用返回 null', () {
      bridge.debugFeed('fdroidrepos://repo.example.com/fdroid/repo');
      expect(bridge.consumePending(), isNotNull);
      expect(bridge.consumePending(), isNull);
    });

    test('无效深链被忽略：不写 pending、不跳转、不覆盖已有 pending', () {
      final valid = bridge.debugFeed('fdroidrepos://repo.example.com/repo');
      expect(valid, isNotNull);
      navigatedRoutes.clear();

      expect(bridge.debugFeed('   '), isNull);
      expect(bridge.debugFeed('https://'), isNull);
      expect(bridge.debugFeed('fdroidrepos://'), isNull);

      expect(navigatedRoutes, isEmpty);
      expect(bridge.consumePending()!.url, 'https://repo.example.com/repo');
    });

    test('连续收到有效深链时保留最新一条并覆盖旧 pending', () {
      bridge.debugFeed('fdroidrepos://first.example.com/repo');
      final latest = bridge.debugFeed(
        'fdroidrepo://second.example.com:8080/repo?fingerprint=AA:BB',
      );

      expect(latest, isNotNull);
      final pending = bridge.consumePending();
      expect(pending!.url, 'http://second.example.com:8080/repo');
      expect(pending.fingerprint, 'AABB');
      expect(navigatedRoutes, [AppRoute.fdroidRepo, AppRoute.fdroidRepo]);
    });

    test('解析器抛异常时降级忽略，不影响 bridge 状态', () {
      final throwingBridge = FdroidRepoIntentBridge(
        parser: (_) => throw StateError('boom'),
        navigator: navigatedRoutes.add,
        logger: logs.add,
      );
      expect(throwingBridge.debugFeed('fdroidrepos://x.example.com/repo'), isNull);
      expect(throwingBridge.consumePending(), isNull);
      expect(navigatedRoutes, isEmpty);
      expect(logs, isNotEmpty);
    });

    test('导航回调抛异常时仍保留 pending', () {
      final throwingNavBridge = FdroidRepoIntentBridge(
        navigator: (_) => throw StateError('route not ready'),
        logger: logs.add,
      );
      final link = throwingNavBridge.debugFeed('fdroidrepos://x.example.com/repo');
      expect(link, isNotNull);
      expect(throwingNavBridge.consumePending(), isNotNull);
      expect(logs, isNotEmpty);
    });

    test('单例 debugReset / debugFeed 可用（不依赖真实平台通道）', () {
      final singleton = FdroidRepoIntentBridge.instance;
      singleton.debugReset();
      addTearDown(singleton.debugReset);

      final link = singleton.debugFeed(
        'fdroidrepos://singleton.example.com/fdroid/repo',
      );
      expect(link, isNotNull);
      expect(link, isA<FdroidRepoDeepLink>());
      expect(
        singleton.consumePending()!.url,
        'https://singleton.example.com/fdroid/repo',
      );
      expect(singleton.consumePending(), isNull);
    });
  });
}
