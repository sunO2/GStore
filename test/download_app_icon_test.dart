import 'dart:convert';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_loading.dart';
import 'package:gstore/page/download/widgets/download_app_icon.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    home: Scaffold(body: Center(child: child)),
  );
}

/// 写一个合法 1x1 透明 PNG 到临时目录，供真实 Image.file 解码。
String _createTempIconFile(Directory dir, String name) {
  const base64Png =
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
  final file = File('${dir.path}/$name');
  file.writeAsBytesSync(base64Decode(base64Png));
  return file.path;
}

void main() {
  setUp(() {
    DownloadAppIcon.resetInstalledIconCacheForTesting();
    DownloadAppIcon.debugInstalledIconResolver = null;
  });

  tearDown(() {
    DownloadAppIcon.resetInstalledIconCacheForTesting();
    DownloadAppIcon.debugInstalledIconResolver = null;
  });

  testWidgets('无效/缺失图标 URL 时回退应用名首字母头像', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.gstore',
          appName: 'GStore',
          iconUrl: null,
        ),
      ),
    );
    await tester.pump();

    // 测试宿主非 Android：不触碰已安装应用平台通道，直接显示首字母头像。
    expect(find.text('G'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相对路径图标不上网，回退首字母头像', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.relative',
          appName: '相对路径',
          iconUrl: 'icons/app.png',
        ),
      ),
    );
    await tester.pump();

    expect(find.text('相'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('网络图标静态占位无 AppLoading 无限动画，并配置解码/磁盘缓存尺寸', (tester) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.network',
          appName: '网络应用',
          iconUrl: 'https://example.invalid/icon.png',
          size: 48,
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(CachedNetworkImage), findsOneWidget);
    expect(
      find.byKey(const Key('download_app_icon_placeholder')),
      findsOneWidget,
    );
    expect(find.byType(AppLoading), findsNothing);

    final cached = tester.widget<CachedNetworkImage>(
      find.byType(CachedNetworkImage),
    );
    expect(cached.memCacheWidth, 96);
    expect(cached.memCacheHeight, 96);
    expect(cached.maxWidthDiskCache, 96);
    expect(cached.maxHeightDiskCache, 96);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本地文件图标按 DPR*size 解码', (tester) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final tempDir = Directory.systemTemp.createTempSync('gstore_icon_test_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final path = _createTempIconFile(tempDir, 'local.png');

    await tester.pumpWidget(
      _wrap(
        DownloadAppIcon(
          appId: 'com.example.local',
          appName: '本地应用',
          iconUrl: path,
          size: 48,
        ),
      ),
    );
    await tester.pump();

    final image = tester.widget<Image>(find.byType(Image));
    final provider = image.image;
    expect(provider, isA<ResizeImage>());
    final resized = provider as ResizeImage;
    expect(resized.width, 96);
    expect(resized.height, 96);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已安装应用图标解析命中静态缓存，不重复调用平台解析', (tester) async {
    tester.view.devicePixelRatio = 2.0;
    addTearDown(tester.view.reset);
    final tempDir = Directory.systemTemp.createTempSync('gstore_icon_cache_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final iconPath = _createTempIconFile(tempDir, 'installed.png');

    var calls = 0;
    DownloadAppIcon.debugInstalledIconResolver = (appId) async {
      calls++;
      return iconPath;
    };

    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.installed',
          appName: '已安装',
          iconUrl: null,
          size: 48,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(calls, 1);
    expect(DownloadAppIcon.debugInstalledIconCacheLength, 1);
    final image = tester.widget<Image>(find.byType(Image));
    final resized = image.image as ResizeImage;
    expect(resized.width, 96);
    expect(resized.height, 96);

    // 模拟列表滚动：移除后重新挂载同一应用，应命中缓存。
    await tester.pumpWidget(_wrap(const SizedBox()));
    await tester.pump();
    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.installed',
          appName: '已安装',
          iconUrl: null,
          size: 48,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(calls, 1);
    expect(DownloadAppIcon.debugInstalledIconCacheLength, 1);
    expect(find.byType(Image), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已安装图标解析异常/空结果回退首字母头像', (tester) async {
    var calls = 0;
    DownloadAppIcon.debugInstalledIconResolver = (appId) async {
      calls++;
      if (calls == 1) throw StateError('platform error');
      return '';
    };

    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.throw',
          appName: '异常',
          iconUrl: null,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('异'), findsOneWidget);
    expect(find.byType(Image), findsNothing);

    await tester.pumpWidget(
      _wrap(
        const DownloadAppIcon(
          appId: 'com.example.empty',
          appName: '空路径',
          iconUrl: null,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('空'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('已安装图标缓存有界 LRU，超过上限淘汰最久未用条目', () async {
    var calls = 0;
    DownloadAppIcon.debugInstalledIconResolver = (appId) async {
      calls++;
      return null;
    };

    const cap = DownloadAppIcon.maxInstalledIconCacheEntries;
    for (var i = 0; i < cap; i++) {
      await DownloadAppIcon.resolveInstalledIconPath('com.example.$i');
    }
    expect(DownloadAppIcon.debugInstalledIconCacheLength, cap);
    expect(calls, cap);

    // 再次访问第 0 个 → 命中缓存并刷新为最近使用。
    await DownloadAppIcon.resolveInstalledIconPath('com.example.0');
    expect(calls, cap);

    // 插入新条目触发淘汰最久未用的第 1 个。
    await DownloadAppIcon.resolveInstalledIconPath('com.example.new');
    expect(DownloadAppIcon.debugInstalledIconCacheLength, cap);
    expect(calls, cap + 1);

    await DownloadAppIcon.resolveInstalledIconPath('com.example.0');
    expect(calls, cap + 1, reason: '第 0 个刷新过 LRU，应仍在缓存中');

    await DownloadAppIcon.resolveInstalledIconPath('com.example.1');
    expect(calls, cap + 2, reason: '第 1 个最久未用，应被淘汰后重新解析');
  });
}
