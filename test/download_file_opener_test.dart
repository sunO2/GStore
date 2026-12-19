import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_file_opener.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const testChannel = MethodChannel('test/gstore_open_file');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    DownloadFileOpener.channel = testChannel;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(testChannel, null);
    DownloadFileOpener.channel =
        const MethodChannel(DownloadFileOpener.channelName);
  });

  group('mimeTypeForPath', () {
    test('infers common extensions case-insensitively', () {
      expect(DownloadFileOpener.mimeTypeForPath('/tmp/app.apk'),
          'application/vnd.android.package-archive');
      expect(DownloadFileOpener.mimeTypeForPath('/tmp/APP.APK'),
          'application/vnd.android.package-archive');
      expect(DownloadFileOpener.mimeTypeForPath('doc.pdf'), 'application/pdf');
      expect(DownloadFileOpener.mimeTypeForPath('a.zip'), 'application/zip');
      expect(DownloadFileOpener.mimeTypeForPath('a.txt'), 'text/plain');
      expect(DownloadFileOpener.mimeTypeForPath('a.json'), 'application/json');
      expect(DownloadFileOpener.mimeTypeForPath('a.png'), 'image/png');
      expect(DownloadFileOpener.mimeTypeForPath('a.jpg'), 'image/jpeg');
      expect(DownloadFileOpener.mimeTypeForPath('a.JPEG'), 'image/jpeg');
      expect(DownloadFileOpener.mimeTypeForPath('a.mp4'), 'video/mp4');
    });

    test('falls back to application/octet-stream for unknown/missing ext', () {
      expect(DownloadFileOpener.mimeTypeForPath('/tmp/file.unknown'),
          'application/octet-stream');
      expect(DownloadFileOpener.mimeTypeForPath('/tmp/noext'),
          'application/octet-stream');
      expect(
          DownloadFileOpener.mimeTypeForPath('/tmp/trailing.'), 'application/octet-stream');
    });
  });

  group('shareFile channel', () {
    test('returns false for empty/blank path without touching channel',
        () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        calls++;
        return true;
      });

      expect(await DownloadFileOpener.shareFile(''), isFalse);
      expect(await DownloadFileOpener.shareFile('   '), isFalse);
      expect(calls, 0);
    });

    test('invokes shareFile with inferred mime, title and subject', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        received = call;
        return true;
      });

      final ok = await DownloadFileOpener.shareFile(
        '/storage/report.PDF',
        title: '分享报告',
        subject: '报告标题',
      );

      expect(ok, isTrue);
      expect(received?.method, 'shareFile');
      expect(received?.arguments, <String, dynamic>{
        'path': '/storage/report.PDF',
        'mimeType': 'application/pdf',
        'title': '分享报告',
        'subject': '报告标题',
      });
    });

    test('explicit mimeType overrides extension inference', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        received = call;
        return true;
      });

      final ok = await DownloadFileOpener.shareFile(
        '/storage/file.bin',
        mimeType: ' application/x-custom ',
      );

      expect(ok, isTrue);
      expect((received?.arguments as Map)['mimeType'], 'application/x-custom');
      expect((received?.arguments as Map)['path'], '/storage/file.bin');
    });

    test('returns false when host returns null', () async {
      messenger.setMockMethodCallHandler(testChannel, (call) async => null);

      expect(await DownloadFileOpener.shareFile('/storage/app.apk'), isFalse);
    });

    test('returns false when channel throws', () async {
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        throw PlatformException(code: 'SHARE_FILE', message: 'failed');
      });

      expect(await DownloadFileOpener.shareFile('/storage/app.apk'), isFalse);
    });
  });

  group('openFile channel', () {
    test('returns false for empty/blank path without touching channel',
        () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        calls++;
        return true;
      });

      expect(await DownloadFileOpener.openFile(''), isFalse);
      expect(await DownloadFileOpener.openFile('   '), isFalse);
      expect(calls, 0);
    });

    test('invokes openFile with inferred mime type and returns true', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        received = call;
        return true;
      });

      final ok = await DownloadFileOpener.openFile('/storage/app.APK');

      expect(ok, isTrue);
      expect(received?.method, 'openFile');
      expect(received?.arguments, <String, dynamic>{
        'path': '/storage/app.APK',
        'mimeType': 'application/vnd.android.package-archive',
      });
    });

    test('explicit mimeType overrides extension inference', () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        received = call;
        return true;
      });

      final ok = await DownloadFileOpener.openFile(
        '/storage/file.bin',
        mimeType: 'application/x-custom',
      );

      expect(ok, isTrue);
      expect(
        received?.arguments,
        <String, dynamic>{
          'path': '/storage/file.bin',
          'mimeType': 'application/x-custom',
        },
      );
    });

    test('returns false when host returns null', () async {
      messenger.setMockMethodCallHandler(testChannel, (call) async => null);

      expect(await DownloadFileOpener.openFile('/storage/app.apk'), isFalse);
    });

    test('returns false when channel throws', () async {
      messenger.setMockMethodCallHandler(testChannel, (call) async {
        throw PlatformException(code: 'OPEN_FILE', message: 'failed');
      });

      expect(await DownloadFileOpener.openFile('/storage/app.apk'), isFalse);
    });
  });
}
