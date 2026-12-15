import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/browser_session_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await BrowserSessionStore.instance.debugReset();
    directory = await Directory.systemTemp.createTemp('gstore-tabs');
    BrowserSessionStore.instance.debugSetDirectory(directory);
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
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

  test('前进/后退记录可持久化，并保留当前索引', () async {
    await BrowserSessionStore.instance.save(
      tabs: const [
        BrowserSessionTab(
          id: 1,
          url: 'https://b.com',
          history: [
            BrowserSessionHistoryEntry(url: 'https://a.com', title: 'A'),
            BrowserSessionHistoryEntry(url: 'https://b.com', title: 'B'),
          ],
          historyIndex: 1,
        ),
      ],
      active: 0,
    );

    final tab =
        (await BrowserSessionStore.instance.load(force: true)).tabs.single;
    expect(tab.history, hasLength(2));
    expect(tab.history.map((e) => e.url), ['https://a.com', 'https://b.com']);
    expect(tab.history.first.title, 'A');
    expect(tab.historyIndex, 1);
  });

  test('历史记录超长时丢最旧的，索引跟着平移', () async {
    final history = [
      for (var i = 0; i < BrowserSessionTab.maxHistory + 10; i++)
        BrowserSessionHistoryEntry(url: 'https://p$i.com'),
    ];
    await BrowserSessionStore.instance.save(
      tabs: [
        BrowserSessionTab(
          id: 1,
          url: 'https://p${history.length - 1}.com',
          history: history,
          historyIndex: history.length - 1,
        ),
      ],
      active: 0,
    );

    final tab =
        (await BrowserSessionStore.instance.load(force: true)).tabs.single;
    expect(tab.history, hasLength(BrowserSessionTab.maxHistory));
    expect(tab.history.last.url, 'https://p${history.length - 1}.com');
    expect(tab.historyIndex, BrowserSessionTab.maxHistory - 1);
  });

  test('空 url 的历史条目会被丢掉', () {
    final tab = BrowserSessionTab.fromJson({
      'id': 1,
      'url': 'https://a.com',
      'history': [
        {'url': 'https://a.com'},
        {'url': ''},
      ],
      'historyIndex': 1,
    });
    expect(tab.history, hasLength(1));
    expect(tab.historyIndex, 0);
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

  test('缩略图按文件头选择扩展名', () async {
    final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 0, 0, 0]);
    expect(
      await BrowserSessionStore.instance.saveThumbnail(2, jpeg),
      endsWith('.jpg'),
    );
    final png = Uint8List.fromList(
      [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
    );
    expect(
      await BrowserSessionStore.instance.saveThumbnail(3, png),
      endsWith('.png'),
    );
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
        BrowserSessionTab(
            id: 1, url: 'https://a.com', thumbFile: 'missing.png'),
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

  test('保存时异步清理过期孤立缩略图，保留引用与近期文件', () async {
    final old = File('${directory.path}/old.png')
      ..writeAsBytesSync(<int>[1]);
    old.setLastModifiedSync(
      DateTime.now().subtract(const Duration(minutes: 30)),
    );
    final recent = File('${directory.path}/recent.png')
      ..writeAsBytesSync(<int>[2]);
    final name = await BrowserSessionStore.instance.saveThumbnail(
      1,
      Uint8List.fromList(<int>[3]),
    );

    await BrowserSessionStore.instance.save(
      tabs: [BrowserSessionTab(id: 1, url: 'https://a.com', thumbFile: name)],
      active: 0,
    );

    expect(await old.exists(), isFalse);
    expect(await recent.exists(), isTrue);
    expect(await File('${directory.path}/$name').exists(), isTrue);
  });
}
