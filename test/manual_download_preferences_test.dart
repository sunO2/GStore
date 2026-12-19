import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/manual_download_preferences.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('storageKey is stable', () {
    expect(ManualDownloadPreferences.storageKey,
        'manual_download_destination_v1');
  });

  test('load falls back to appDirectory when missing', () async {
    final destination = await ManualDownloadPreferences.load();
    expect(destination, const ManualDownloadDestination.appDirectory());
  });

  test('save/load round-trips SAF destination and reset restores default',
      () async {
    const saf = ManualDownloadDestination.saf(
      treeUri: 'content://tree/primary%3ADownload',
      label: '下载',
    );
    await ManualDownloadPreferences.save(saf);
    expect(await ManualDownloadPreferences.load(), saf);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString(ManualDownloadPreferences.storageKey), isNotNull);

    await ManualDownloadPreferences.reset();
    expect(
      await ManualDownloadPreferences.load(),
      const ManualDownloadDestination.appDirectory(),
    );
    expect(prefs.getString(ManualDownloadPreferences.storageKey), isNull);
  });

  test('corrupted stored data falls back to appDirectory', () async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ManualDownloadPreferences.storageKey: '{not valid json',
    });
    expect(
      await ManualDownloadPreferences.load(),
      const ManualDownloadDestination.appDirectory(),
    );

    SharedPreferences.setMockInitialValues(<String, Object>{
      ManualDownloadPreferences.storageKey: jsonEncode(<int>[1, 2, 3]),
    });
    expect(
      await ManualDownloadPreferences.load(),
      const ManualDownloadDestination.appDirectory(),
    );

    SharedPreferences.setMockInitialValues(<String, Object>{
      ManualDownloadPreferences.storageKey: jsonEncode(<String, Object?>{
        'kind': 'safDirectory',
        'treeUri': '',
        'label': '无效',
      }),
    });
    expect(
      await ManualDownloadPreferences.load(),
      const ManualDownloadDestination.appDirectory(),
    );
  });
}
