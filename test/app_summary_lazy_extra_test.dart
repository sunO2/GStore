/// Agent D (data mapping layer) — lazy `extraJson` decoding on summary pages.
///
/// `appSummaryFromRust` defaults to decoding `extraJson` (preserving the detail
/// contract). The home paging path (`FrbAddedAppsBackend.page`) opts out with
/// `decodeExtra: false` so page arrival skips up to one `jsonDecode` per row
/// while summary cards keep all rendered fields and labels.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/aggregate/added_apps_facade.dart';
import 'package:gstore/core/catalog/catalog_facade.dart'
    show appSummaryFromRust;
import 'package:gstore/core/channel/rust_channel_facade.dart';
import 'package:gstore/core/rust/generated/bridge.dart' as rust;

import 'support/library_api_seam.dart';

rust.ChannelAppInfo _app({
  String appId = 'com.example.one',
  String? extraJson = '{"version":"1.2.3","nested":{"k":"v"}}',
}) =>
    rust.ChannelAppInfo(
      appId: appId,
      packageName: 'com.example.one.pkg',
      name: 'Example App',
      user: 'owner',
      repositories: 'repo',
      icon: 'icon://example',
      des: 'example description',
      readme: 'readme text',
      category: const <String>['tool', 'demo'],
      extraJson: extraJson,
      labels: const <rust.ChannelLabel>[
        rust.ChannelLabel(
            key: 'stars', label: 'Star', value: '42', icon: 'star'),
      ],
    );

rust.LibraryEntry _entry({
  required rust.ChannelAppInfo app,
  String channel = 'fdroid',
}) =>
    rust.LibraryEntry(
      added: rust.AddedAppEntry(
        id: 1,
        channelId: channel,
        appId: app.appId,
        addTime: 1000,
        sortOrder: 0,
        isEnabled: true,
      ),
      app: app,
      channelCode: channel,
      channelKind: channel,
      isFromCache: false,
      metadataState: 'resolved',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    RustChannelFacade.resetBackend();
  });

  group('appSummaryFromRust extra decoding', () {
    test('defaults to decoding extraJson and keeps every summary field', () {
      final summary = appSummaryFromRust(_app());

      expect(summary.extra, {'version': '1.2.3', 'nested': {'k': 'v'}});
      expect(summary.appId, 'com.example.one');
      expect(summary.packageName, 'com.example.one.pkg');
      expect(summary.name, 'Example App');
      expect(summary.user, 'owner');
      expect(summary.repositories, 'repo');
      expect(summary.icon, 'icon://example');
      expect(summary.des, 'example description');
      expect(summary.readme, 'readme text');
      expect(summary.category, const ['tool', 'demo']);
      expect(summary.labels, hasLength(1));
      expect(summary.labels.single.key, 'stars');
    });

    test('decodeExtra: false leaves extra null but keeps fields and labels', () {
      final summary = appSummaryFromRust(_app(), decodeExtra: false);

      expect(summary.extra, isNull);
      expect(summary.appId, 'com.example.one');
      expect(summary.packageName, 'com.example.one.pkg');
      expect(summary.name, 'Example App');
      expect(summary.user, 'owner');
      expect(summary.repositories, 'repo');
      expect(summary.icon, 'icon://example');
      expect(summary.des, 'example description');
      expect(summary.readme, 'readme text');
      expect(summary.category, const ['tool', 'demo']);
      expect(summary.labels.map((l) => l.value), ['42']);
    });

    test('decodeExtra: false skips malformed extraJson without throwing', () {
      final summary = appSummaryFromRust(
        _app(extraJson: '{not valid json'),
        decodeExtra: false,
      );
      expect(summary.extra, isNull);
      expect(summary.name, 'Example App');
    });

    test('default decode still surfaces malformed extraJson as FormatException',
        () {
      expect(
        () => appSummaryFromRust(_app(extraJson: '{not valid json')),
        throwsFormatException,
      );
    });
  });

  group('aggregatedAppFromLibraryEntry extra decoding', () {
    test('defaults to decoding extraJson', () {
      final aggregated = aggregatedAppFromLibraryEntry(_entry(app: _app()));
      expect(aggregated.appInfo.extra, hasLength(2));
      expect(aggregated.appInfo.labels.single.key, 'stars');
    });

    test('decodeExtra: false does not decode extraJson', () {
      final aggregated = aggregatedAppFromLibraryEntry(
        _entry(app: _app(extraJson: '{not valid json')),
        decodeExtra: false,
      );
      expect(aggregated.appInfo.extra, isNull);
      expect(aggregated.appInfo.name, 'Example App');
      expect(aggregated.addedAppInfo.appId, 'com.example.one');
      expect(aggregated.channelCode, 'fdroid');
    });
  });

  group('FrbAddedAppsBackend.page uses lazy extra mapping', () {
    test('returns page entries with extra == null even for invalid extraJson',
        () async {
      final library = FakeLibraryApi()
        ..pageEntries = [
          _entry(
            app: _app(
              appId: 'com.first',
              extraJson: '{"k":"v"}',
            ),
          ),
          _entry(
            app: _app(
              appId: 'com.second',
              // Would throw FormatException if the page path decoded extra.
              extraJson: '{not valid json',
            ),
          ),
        ];
      final channels = FakeChannelApiBackend(library);
      RustChannelFacade.installBackend(channels);

      final (apps, total) = await FrbAddedAppsBackend().page(
        offset: 0,
        limit: 20,
      );

      expect(total, 2);
      expect(apps, hasLength(2));
      expect(apps.map((a) => a.appInfo.appId), ['com.first', 'com.second']);
      for (final app in apps) {
        expect(app.appInfo.extra, isNull,
            reason: 'page mapping must not decode extraJson');
        expect(app.appInfo.name, 'Example App');
        expect(app.appInfo.labels, hasLength(1));
      }
      expect(channels.getAppInfoCalls, isEmpty);
    });
  });
}
