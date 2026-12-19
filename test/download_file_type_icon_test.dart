import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/page/download/widgets/download_file_type_icon.dart';

/// 1x1 透明 PNG，用于验证本地图片缩略图路径。
const List<int> _onePixelPng = [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

Future<void> _pumpIcon(
  WidgetTester tester,
  Widget child, {
  Size viewSize = const Size(400, 400),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = viewSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) {
          final media = MediaQuery.of(context);
          return MediaQuery(
            data: media.copyWith(textScaler: TextScaler.linear(textScale)),
            child: Scaffold(body: Center(child: child)),
          );
        },
      ),
    ),
  );
  await tester.pump();
}

void main() {
  group('类型映射', () {
    const cases = <(String, String, IconData)>[
      ('app.apk', '安装包', TablerIcons.package),
      ('bundle.zip', '压缩包', TablerIcons.file_zip),
      ('photo.png', '图片', TablerIcons.photo),
      ('movie.mp4', '视频', TablerIcons.movie),
      ('song.mp3', '音频', TablerIcons.music),
      ('report.pdf', '文档', TablerIcons.file_description),
      ('readme.txt', '文本', TablerIcons.file_text),
      ('main.dart', '代码', TablerIcons.braces),
      ('model.onnx', '模型', TablerIcons.cube),
      ('unknown.abcd', '文件', TablerIcons.file),
    ];

    for (final (fileName, label, icon) in cases) {
      testWidgets('$fileName → $label', (tester) async {
        final semantics = tester.ensureSemantics();
        await _pumpIcon(
          tester,
          DownloadFileTypeIcon(fileName: fileName, size: 48),
        );

        expect(find.byTooltip(label), findsOneWidget);
        expect(find.byIcon(icon), findsOneWidget);
        expect(find.bySemanticsLabel(label), findsOneWidget);
        expect(
          tester.getSize(find.byType(DownloadFileTypeIcon)),
          const Size(48, 48),
        );
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  });

  group('图片缩略图', () {
    testWidgets('completed + 本地图片文件展示 Image.file 缩略图（按尺寸解码）', (tester) async {
      final dir = Directory.systemTemp.createTempSync('gstore_icon_test_');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/pic.png')..writeAsBytesSync(_onePixelPng);

      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: DownloadFileTypeIcon(
              fileName: 'pic.png',
              filePath: file.path,
              size: 48,
              completed: true,
            ),
          ),
        ),
      );
      await tester.pump();

      final imageFinder = find.descendant(
        of: find.byType(DownloadFileTypeIcon),
        matching: find.byType(Image),
      );
      expect(imageFinder, findsOneWidget);
      final image = tester.widget<Image>(imageFinder);
      expect(image.image, isA<ResizeImage>());
      final resize = image.image as ResizeImage;
      expect(resize.width, isNotNull);
      expect(resize.height, isNotNull);
      expect(resize.width, resize.height);
      expect(find.byIcon(TablerIcons.photo), findsNothing);
      expect(find.byTooltip('图片'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未完成 / 无路径 / 文件不存在回退类型图标', (tester) async {
      await _pumpIcon(
        tester,
        const DownloadFileTypeIcon(
          fileName: 'pic.png',
          filePath: '/tmp/not-exists-gstore/pic.png',
          size: 48,
          completed: false,
        ),
      );
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(TablerIcons.photo), findsOneWidget);

      await _pumpIcon(
        tester,
        const DownloadFileTypeIcon(
          fileName: 'pic.png',
          filePath: '/tmp/not-exists-gstore/pic.png',
          size: 48,
          completed: true,
        ),
      );
      expect(find.byType(Image), findsNothing);
      expect(find.byIcon(TablerIcons.photo), findsOneWidget);
      expect(find.byTooltip('图片'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('320dp + 大字体不溢出且支持自定义 size', (tester) async {
    await _pumpIcon(
      tester,
      const SizedBox(
        width: 320,
        child: Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            DownloadFileTypeIcon(fileName: 'a.apk', size: 64),
            DownloadFileTypeIcon(fileName: 'b.zip', size: 64),
            DownloadFileTypeIcon(fileName: 'c.png', size: 64),
            DownloadFileTypeIcon(fileName: 'd.mp4', size: 64),
            DownloadFileTypeIcon(fileName: 'e.pdf', size: 64),
          ],
        ),
      ),
      viewSize: const Size(320, 640),
      textScale: 1.8,
    );

    expect(
      tester.getSize(find.byType(DownloadFileTypeIcon).first),
      const Size(64, 64),
    );
    expect(tester.takeException(), isNull);
  });
}
