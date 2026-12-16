import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/fdroid/FdroidRepoModels.dart';

void main() {
  group('v1 index 归一化产物与 Dart 下游解析兼容', () {
    test('versions 归一化为 v2-like map，可解析版本/下载包/ABI/SDK', () {
      // 与 Rust parse_index_v1_json 对 v1 packages 的归一化输出一致
      final versionsJson = jsonEncode({
        '123': {
          'file': {
            'name': 'com.example.v1_123.apk',
            'size': 4321,
            'sha256': 'abc123',
          },
          'manifest': {
            'versionCode': 123,
            'versionName': '1.2.3',
            'usesSdk': {'minSdkVersion': 21, 'targetSdkVersion': 33},
            'nativecode': ['arm64-v8a', 'armeabi-v7a'],
            'signer': 'deadbeef',
          },
          'added': 1700000000,
        },
      });
      final list = FdroidAppVersion.parseAll(versionsJson);
      expect(list, hasLength(1));
      final v = list.single;
      expect(v.versionCode, 123);
      expect(v.versionName, '1.2.3');
      expect(v.apkName, 'com.example.v1_123.apk');
      expect(v.size, 4321);
      expect(v.sha256, 'abc123');
      expect(v.minSdk, 21);
      expect(v.targetSdk, 33);
      expect(v.nativecode, ['arm64-v8a', 'armeabi-v7a']);
      expect(v.isCompatible(deviceAbi: 'arm64-v8a', deviceSdk: 26), isTrue);
      expect(v.supportsAbi('x86'), isFalse);
    });

    test('metadata 归一化字段可被 FdroidAppMeta 解析', () {
      final metadataJson = jsonEncode({
        'name': 'V1 App',
        'summary': 'v1 summary',
        'description': 'long desc',
        'icon': 'com.example.v1/en-US/icon.png',
        'license': 'GPL-3.0',
        'authorName': 'Author',
        'sourceCode': 'https://example.org/src',
        'webSite': 'https://example.org',
        'categories': ['Tools'],
        'added': 1600000000,
        'lastUpdated': 1700000000,
        'antiFeatures': {'Tracking': []},
        'screenshots': ['s1.png', 's2.png'],
        'featureGraphic': 'fg.png',
        'promoGraphic': 'pg.png',
      });
      final meta = FdroidAppMeta.parse(metadataJson);
      expect(meta.antiFeatures, ['Tracking']);
      expect(meta.screenshots, ['s1.png', 's2.png']);
      expect(meta.featureGraphic, 'fg.png');
      expect(meta.promoGraphic, 'pg.png');
      expect(meta.localizedName, 'V1 App');
      expect(meta.localizedSummary, 'v1 summary');
    });
  });
}
