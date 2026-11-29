import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BrowserSessionStore.instance.debugReset();
    final directory = await Directory.systemTemp.createTemp('gstore-tabs');
    BrowserSessionStore.instance.debugSetDirectory(directory);
    addTearDown(() async {
      if (directory.existsSync()) await directory.delete(recursive: true);
    });
  });

  test('没有会话时返回空', () async {
    final session = await BrowserSessionStore.instance.load(force: true);
    expect(session.isEmpty, isTrue);
    expect(session.active, 0);
  });

  test('保存后能恢复 URL、标题与活动索引', () async {
    await BrowserSessionStore.instance.save(
      tabs: const [
        BrowserSessionTab(id: 1, url: 'https://a.com', title: 'A'),
        BrowserSessionTab(id: 2, title: '新标签页'),
        BrowserSessionTab(id: 3, url: 'https://b.com', title: 'B'),
      ],
      active: 2,
    );

    final session = await BrowserSessionStore.instance.load(force: true);
    expect(session.tabs, hasLength(3));
    expect(session.tabs[0].url, 'https://a.com');
    expect(session.tabs[1].url, isNull);
    expect(session.tabs[1].title, '新标签页');
    expect(session.active, 2);
  });

  test('活动索引与标签数都被夹紧', () async {
    await BrowserSessionStore.instance.save(
      tabs: [
        for (var i = 0; i < 20; i++)
          BrowserSessionTab(id: i + 1, url: 'https://s$i.com'),
      ],
      active: 99,
    );
    final session = await BrowserSessionStore.instance.load(force: true);
    expect(session.tabs.length, BrowserSessionStore.maxTabs);
    expect(session.active, BrowserSessionStore.maxTabs - 1);
  });

  test('缩略图写盘并能随会话读回', () async {
    final name = await BrowserSessionStore.instance.saveThumbnail(
      7,
      Uint8List.fromList([1, 2, 3, 4]),
    );
    expect(name, isNotEmpty);

    await BrowserSessionStore.instance.save(
      tabs: [BrowserSessionTab(id: 7, url: 'https://a.com', thumbFile: name)],
      active: 0,
    );
    final session = await BrowserSessionStore.instance.load(force: true);
    final thumbs = await BrowserSessionStore.instance.readThumbnails(
      session.tabs,
    );
    expect(thumbs[7], [1, 2, 3, 4]);
  });

  test('clear 会清掉 prefs 与缩略图', () async {
    final name = await BrowserSessionStore.instance.saveThumbnail(
      1,
      Uint8List.fromList([9]),
    );
    await BrowserSessionStore.instance.save(
      tabs: [BrowserSessionTab(id: 1, url: 'https://a.com', thumbFile: name)],
      active: 0,
    );
    await BrowserSessionStore.instance.clear();

    final session = await BrowserSessionStore.instance.load(force: true);
    expect(session.isEmpty, isTrue);
    expect(
      await BrowserSessionStore.instance.readThumbnails(session.tabs),
      isEmpty,
    );
  });

  test('没有缩略图文件时忽略', () async {
    await BrowserSessionStore.instance.save(
      tabs: const [
        BrowserSessionTab(id: 1, url: 'https://a.com', thumbFile: 'missing.png'),
      ],
      active: 0,
    );
    final session = await BrowserSessionStore.instance.load(force: true);
    expect(
      await BrowserSessionStore.instance.readThumbnails(session.tabs),
      isEmpty,
    );
    expect(session.tabs, hasLength(1));
  });
}
