import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/webview/web_download_location.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await WebDownloadLocationStore.instance.debugReset();
  });

  test('默认是应用下载目录并且每次询问', () {
    const location = WebDownloadLocation.defaults;
    expect(location.target, WebDownloadTarget.appDownloads);
    expect(location.isSaf, isFalse);
    expect(location.askEachTime, isTrue);
    expect(location.displayLabel, '应用下载目录');
  });

  test('自选文件夹需要 treeUri 才算生效', () {
    const noUri = WebDownloadLocation(
      target: WebDownloadTarget.safDirectory,
    );
    expect(noUri.isSaf, isFalse);

    const location = WebDownloadLocation(
      target: WebDownloadTarget.safDirectory,
      treeUri: 'content://tree/primary%3ADownload',
      label: 'Download',
    );
    expect(location.isSaf, isTrue);
    expect(location.displayLabel, 'Download');
  });

  test('JSON 往返保留全部字段', () {
    const location = WebDownloadLocation(
      target: WebDownloadTarget.safDirectory,
      treeUri: 'content://tree/x',
      label: '我的文件夹',
      askEachTime: false,
    );
    final restored = WebDownloadLocation.fromJson(location.toJson());
    expect(restored.target, WebDownloadTarget.safDirectory);
    expect(restored.treeUri, 'content://tree/x');
    expect(restored.label, '我的文件夹');
    expect(restored.askEachTime, isFalse);
  });

  test('保存后能重新读取，reset 回默认', () async {
    await WebDownloadLocationStore.instance.save(
      const WebDownloadLocation(
        target: WebDownloadTarget.safDirectory,
        treeUri: 'content://tree/x',
        label: 'Download',
        askEachTime: false,
      ),
    );
    await WebDownloadLocationStore.instance.load(force: true);
    expect(WebDownloadLocationStore.instance.location.isSaf, isTrue);
    expect(WebDownloadLocationStore.instance.location.label, 'Download');

    await WebDownloadLocationStore.instance.reset();
    await WebDownloadLocationStore.instance.load(force: true);
    expect(
      WebDownloadLocationStore.instance.location.target,
      WebDownloadTarget.appDownloads,
    );
  });
}
