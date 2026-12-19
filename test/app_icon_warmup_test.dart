// ignore_for_file: deprecated_member_use
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/design/app_icons.dart';

/// 1x1 透明 PNG，用于真实图片解码测试。
const String _kPng1x1Base64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';

File _writeTempPng(Directory dir, String name) {
  final file = File('${dir.path}/$name');
  file.writeAsBytesSync(base64Decode(_kPng1x1Base64), flush: true);
  return file;
}

Future<BuildContext> _pumpContext(WidgetTester tester) async {
  late BuildContext captured;
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return captured;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    AppIcon.resetProviderCacheForTesting();
    tempDir = Directory.systemTemp.createTempSync('gstore_icon_warmup_');
  });

  tearDown(() {
    AppIcon.resetProviderCacheForTesting();
    PaintingBinding.instance.imageCache
      ..clear()
      ..clearLiveImages();
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  testWidgets('warmUpIcons 空列表/null/空串立即完成且不抛异常', (tester) async {
    final context = await _pumpContext(tester);

    await AppIcon.warmUpIcons(context, const []);
    await AppIcon.warmUpIcons(context, const [null, '', null, '']);

    expect(AppIcon.debugProviderCacheLength, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warmUpIcons 卸载后的 context 安全返回', (tester) async {
    final context = await _pumpContext(tester);
    final file = _writeTempPng(tempDir, 'unmounted.png');

    await tester.pumpWidget(const SizedBox.shrink());
    expect(context.mounted, isFalse);

    await expectLater(
      AppIcon.warmUpIcons(context, [file.path]),
      completes,
    );
    expect(AppIcon.debugProviderCacheLength, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warmUpIcons 预热本地图标进入 ImageCache 且重复 url 去重',
      (tester) async {
    final context = await _pumpContext(tester);
    final file = _writeTempPng(tempDir, 'icon.png');
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodePx = (64 * dpr).round();
    final provider = AppIcon.debugProviderFor(file.path, decodePx);
    final key = await provider.obtainKey(
      createLocalImageConfiguration(context),
    );

    expect(PaintingBinding.instance.imageCache.statusForKey(key).tracked,
        isFalse);

    await tester.runAsync(() async {
      await AppIcon.warmUpIcons(
        context,
        [file.path, file.path, null, '', file.path],
        size: 64,
        maxConcurrent: 2,
      );
    });

    expect(AppIcon.debugProviderCacheLength, 1);
    expect(PaintingBinding.instance.imageCache.containsKey(key), isTrue);
    expect(
      PaintingBinding.instance.imageCache.statusForKey(key).tracked,
      isTrue,
    );

    // 再次预热同一地址直接命中缓存跳过，不应抛异常。
    await tester.runAsync(() async {
      await AppIcon.warmUpIcons(context, [file.path]);
    });
    expect(AppIcon.debugProviderCacheLength, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warmUpIcons file:// 地址与本地路径解析一致', (tester) async {
    final context = await _pumpContext(tester);
    final file = _writeTempPng(tempDir, 'uri.png');

    expect(AppIcon.debugLocalPathFor(file.path), file.path);
    expect(AppIcon.debugLocalPathFor('file://${file.path}'), file.path);
    expect(AppIcon.debugLocalPathFor('https://example.com/a.png'), isNull);
    expect(AppIcon.debugLocalPathFor(''), isNull);
    expect(AppIcon.debugLocalPathFor(null), isNull);

    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodePx = (64 * dpr).round();
    final provider = AppIcon.debugProviderFor(file.path, decodePx);
    final key = await provider.obtainKey(
      createLocalImageConfiguration(context),
    );

    await tester.runAsync(() async {
      await AppIcon.warmUpIcons(context, ['file://${file.path}']);
    });

    expect(PaintingBinding.instance.imageCache.containsKey(key), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('warmUpIcons 加载失败与 maxConcurrent<=0 均安全完成',
      (tester) async {
    final context = await _pumpContext(tester);
    final missing = '${tempDir.path}/not_found.png';
    final file = _writeTempPng(tempDir, 'clamped.png');

    await tester.runAsync(() async {
      await AppIcon.warmUpIcons(context, [missing], maxConcurrent: 0);
      await AppIcon.warmUpIcons(context, [file.path], maxConcurrent: -1);
    });
    await tester.pump();

    final provider = AppIcon.debugProviderFor(
      file.path,
      (64 * MediaQuery.devicePixelRatioOf(context)).round(),
    );
    final key = await provider.obtainKey(
      createLocalImageConfiguration(context),
    );
    expect(PaintingBinding.instance.imageCache.containsKey(key), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppIcon 空 url 显示默认图标，本地文件可渲染无异常',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Row(
            children: [
              AppIcon(url: ''),
              AppIcon(url: null),
            ],
          ),
        ),
      ),
    );

    expect(find.byType(AppIcon), findsNWidgets(2));
    expect(find.byIcon(TablerIcons.brand_android), findsNWidgets(2));
    expect(tester.takeException(), isNull);

    final file = _writeTempPng(tempDir, 'widget.png');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: AppIcon(
              url: file.path,
              width: 64,
              height: 64,
              borderRadius: 0,
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();

    expect(find.byType(AppIcon), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
