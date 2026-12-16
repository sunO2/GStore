import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_dialogs.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';
import 'package:gstore/page/proxy/proxy_active_profile_store.dart';
import 'package:gstore/page/proxy/proxy_profiles_facade.dart';
import 'package:gstore/page/proxy/proxy_profiles_page.dart';

class _FakeProfilesFacade implements ProxyProfilesFacade {
  final StreamController<ProxyEvent> eventsController =
      StreamController<ProxyEvent>.broadcast(sync: true);

  int listCount = 0;
  final List<ProfileSummary> profiles = <ProfileSummary>[
    const ProfileSummary(
      id: 'p1',
      name: '订阅A',
      format: 'clash',
      nodeCount: 3,
      groupCount: 1,
      createdAtMs: 1000,
      updatedAtMs: 2000,
    ),
  ];

  @override
  Stream<ProxyEvent> get events => eventsController.stream;

  @override
  Future<ProfileList> profileList() async {
    listCount++;
    return ProfileList(count: profiles.length, profiles: List.of(profiles));
  }

  @override
  Future<ImportedProfile> profileImportUrl({
    required String url,
    String? name,
    String? userAgent,
  }) async =>
      const ImportedProfile(name: 'x', format: 'clash');

  @override
  Future<ImportedProfile> profileImportText({
    required String text,
    String? name,
    String? contentType,
  }) async =>
      const ImportedProfile(name: 'x', format: 'clash');

  @override
  Future<ImportedProfile> profileImportLink({
    required String link,
    String? name,
  }) async =>
      const ImportedProfile(name: 'x', format: 'clash');

  @override
  Future<StoredProfile> profileCreate(ProfileCreateRequest request) async =>
      StoredProfile(id: 'new', profile: request.profile);

  @override
  Future<ProfileDeleteResult> profileDelete(String id) async =>
      ProfileDeleteResult(ok: true, id: id, deleted: true);

  @override
  Future<RefreshResult> profileRefresh(String id, {bool force = false}) async =>
      RefreshResult(profileId: id, state: 'done');

  @override
  Future<RefreshAllResult> profileRefreshAll({
    bool force = false,
    int? limit,
  }) async =>
      const RefreshAllResult();

  @override
  Future<StoredProfile> profileUpdate(Map<String, dynamic> payload) async =>
      const StoredProfile(
        id: 'p1',
        profile: ImportedProfile(name: '', format: 'clash'),
      );

  @override
  Future<GeneratedConfig> profileExportClash(ProfileExportRequest request) async =>
      const GeneratedConfig(config: '');

  @override
  Future<StoredProfile> profileSetSchedule(String id, int intervalMs) async =>
      StoredProfile(
        id: id,
        profile: const ImportedProfile(name: '', format: 'clash'),
      );

  @override
  Future<void> applyProfile(String profileId) async {}

  Future<void> dispose() => eventsController.close();
}

class _FakeProfileStore implements ProxyActiveProfileStore {
  String? value = 'p1';

  @override
  Future<String?> read() async => value;

  @override
  Future<void> write(String id) async => value = id;

  @override
  Future<void> clear() async => value = null;
}

Widget _host(Widget child) => MaterialApp(
      navigatorKey: appNavigatorKey,
      scaffoldMessengerKey: AppDialogs.scaffoldMessengerKey,
      home: child,
    );

ProxySubscriptionUpdatedEvent _updatedEvent() => const ProxySubscriptionUpdatedEvent(
      profileId: 'p1',
      nodeCount: 4,
      traffic: ProxyTraffic(),
      expireAtMs: 0,
    );

void main() {
  testWidgets('事件刷新防抖合并：短时间多条订阅事件只触发一次 profile.list',
      (WidgetTester tester) async {
    final facade = _FakeProfilesFacade();
    addTearDown(facade.dispose);
    await tester.pumpWidget(_host(ProxyProfilesPage(
      facade: facade,
      profileStore: _FakeProfileStore(),
    )));
    await tester.pumpAndSettle();
    expect(facade.listCount, 1);

    // 事件风暴：updated / added / removed / progress(succeeded) 合并为一次。
    facade.eventsController.add(_updatedEvent());
    facade.eventsController.add(const ProxySubscriptionAddedEvent(
      profileId: 'p2',
      name: '新订阅',
    ));
    facade.eventsController.add(const ProxySubscriptionRemovedEvent(
      profileId: 'p2',
    ));
    facade.eventsController.add(const ProxySubscriptionProgressEvent(
      profileId: 'p1',
      phase: ProxySubscriptionPhase.fetch,
      state: ProxySubscriptionProgressState.succeeded,
      attempts: 1,
    ));

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(facade.listCount, 1, reason: '防抖窗口内不应触发刷新');

    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    await tester.pump();
    expect(facade.listCount, 2, reason: '多条事件应合并为一次刷新');
    expect(tester.takeException(), isNull);
  });

  testWidgets('可见性：后台期间事件只挂起刷新，恢复后补一次', (WidgetTester tester) async {
    final facade = _FakeProfilesFacade();
    addTearDown(facade.dispose);
    addTearDown(() {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    });
    await tester.pumpWidget(_host(ProxyProfilesPage(
      facade: facade,
      profileStore: _FakeProfileStore(),
    )));
    await tester.pumpAndSettle();
    expect(facade.listCount, 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    facade.eventsController.add(_updatedEvent());
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(facade.listCount, 1, reason: '后台不得事件驱动刷新');

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump();
    expect(facade.listCount, 2, reason: '恢复可见应补一次刷新');
    expect(tester.takeException(), isNull);
  });
}
