import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_favicon_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebFaviconStore.instance.debugReset();
    final directory = await Directory.systemTemp.createTemp('gstore-favicon');
    WebFaviconStore.instance.debugSetDirectory(directory);
    addTearDown(() async {
      if (directory.existsSync()) await directory.delete(recursive: true);
    });
  });

  test('没有缓存时返回 null 并且需要抓取', () {
    expect(WebFaviconStore.instance.dataUriFor('example.com'), isNull);
    expect(WebFaviconStore.instance.needsFetch('example.com'), isTrue);
  });

  test('命中缓存后返回 data URI', () async {
    await WebFaviconStore.instance.debugPut(
      host: 'example.com',
      bytes: Uint8List.fromList([1, 2, 3]),
    );
    expect(
      WebFaviconStore.instance.dataUriFor('example.com'),
      'data:image/png;base64,AQID',
    );
    expect(WebFaviconStore.instance.needsFetch('example.com'), isFalse);
  });

  test('过期缓存不再使用并重新抓取', () async {
    await WebFaviconStore.instance.debugPut(
      host: 'example.com',
      bytes: Uint8List.fromList([1, 2, 3]),
      age: const Duration(days: 8),
    );
    expect(WebFaviconStore.instance.dataUriFor('example.com'), isNull);
    expect(WebFaviconStore.instance.needsFetch('example.com'), isTrue);
  });

  test('失败结果缓存一天，避免每次重试', () async {
    await WebFaviconStore.instance.debugPut(
      host: 'broken.example',
      bytes: Uint8List(0),
      ok: false,
    );
    expect(WebFaviconStore.instance.needsFetch('broken.example'), isFalse);

    await WebFaviconStore.instance.debugPut(
      host: 'broken.example',
      bytes: Uint8List(0),
      ok: false,
      age: const Duration(days: 2),
    );
    expect(WebFaviconStore.instance.needsFetch('broken.example'), isTrue);
  });

  test('www 前缀归一化后共用缓存', () async {
    await WebFaviconStore.instance.debugPut(
      host: 'WWW.Example.com',
      bytes: Uint8List.fromList([1]),
    );
    expect(
      WebFaviconStore.instance.dataUriFor('example.com'),
      'data:image/png;base64,AQ==',
    );
  });
}
