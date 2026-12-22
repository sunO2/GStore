// Behavioural tests for [DownloadNotificationService] after the download
// cutover: the Dart service is the only notification poster, so every entry
// point must reach the platform channels — but only after `init()`.
//
// The plugin method channels are mocked (no real Android channels): the
// assertions are about observable behaviour — post counts, channel creation
// arguments, and foreground-service start/stop calls.
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/services.dart' show MethodChannel, MethodCall;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/core_flags.dart';
import 'package:gstore/core/service/download_notification_service.dart';

const MethodChannel _notificationsChannel = MethodChannel(
  'dexterous.com/flutter/local_notifications',
);
const MethodChannel _foregroundChannel = MethodChannel(
  'flutter_foreground_task/methods',
);

class _FakeFlagsBackend implements CoreFlagsBackend {
  _FakeFlagsBackend(this.snapshot);

  CoreFlagsSnapshot snapshot;

  @override
  Future<CoreFlagsSnapshot> read() async => snapshot;

  @override
  Future<void> write(CoreFlagsPatch patch) async {
    snapshot = CoreFlagsSnapshot(
      channels: patch.channel ?? snapshot.channels,
      catalog: patch.catalog ?? snapshot.catalog,
      update: patch.update ?? snapshot.update,
      download: patch.download ?? snapshot.download,
      install: patch.install ?? snapshot.install,
      jsChannel: patch.jsChannel ?? snapshot.jsChannel,
      coreWrites: snapshot.coreWrites,
    );
  }
}

class _ChannelLog {
  final List<MethodCall> calls = <MethodCall>[];

  List<String> get methods => calls.map((c) => c.method).toList();

  MethodCall? callOf(String method) {
    for (final call in calls) {
      if (call.method == method) return call;
    }
    return null;
  }

  List<MethodCall> callsOf(String method) =>
      calls.where((call) => call.method == method).toList();

  List<MethodCall> showCallsFor(int id) => calls.where((call) {
    if (call.method != 'show') return false;
    final args = call.arguments as Map<Object?, Object?>;
    return args['id'] == id;
  }).toList();
}

late _ChannelLog _notifications;
late _ChannelLog _foreground;
bool _foregroundRunning = false;

Future<void> _setFlags({bool download = true}) async {
  CoreFlags.installBackend(
    _FakeFlagsBackend(CoreFlagsSnapshot(download: download)),
  );
  await CoreFlags.refresh();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    // `flutter test` never runs the generated plugin registrant, so the
    // platform-interface instance is unset (`static late`). Register the
    // Android implementation explicitly; the method channel itself is mocked.
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    _foregroundRunning = false;
    FlutterForegroundTask.resetStatic();
    // Do not poll `isRunningService` for five seconds; the channel mock below
    // reports the state change immediately.
    FlutterForegroundTask.skipServiceResponseCheck = true;

    _notifications = _ChannelLog();
    _foreground = _ChannelLog();

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_notificationsChannel, (call) async {
      _notifications.calls.add(call);
      switch (call.method) {
        case 'initialize':
        case 'requestNotificationsPermission':
          return true;
        default:
          return null;
      }
    });
    messenger.setMockMethodCallHandler(_foregroundChannel, (call) async {
      _foreground.calls.add(call);
      switch (call.method) {
        case 'isRunningService':
          return _foregroundRunning;
        case 'startService':
          _foregroundRunning = true;
          return null;
        case 'stopService':
          _foregroundRunning = false;
          return null;
        default:
          return null;
      }
    });

    await _setFlags(download: true);
    // No cross-test bleed: the singleton's `_initialized`/`_activeDownloads`/
    // throttle table *and* the spies are reset for every test.
    DownloadNotificationService.instance.debugResetForTest();
    expect(DownloadNotificationService.debugPostCount, 0);
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_notificationsChannel, null);
    messenger.setMockMethodCallHandler(_foregroundChannel, null);
    FlutterForegroundTask.resetStatic();
    debugDefaultTargetPlatformOverride = null;
  });

  // Declared first: observes the first (and only) channel-creation calls of the
  // process for this reset instance.
  test(
    'init creates silent progress channel and separate result channel',
    () async {
      expect(
        CoreFlags.download,
        isTrue,
        reason: 'the suppression flag is on, which used to disable the service',
      );

      final service = DownloadNotificationService.instance;
      await service.init();

      expect(_notifications.methods, contains('initialize'));
      final channelCalls = _notifications.callsOf('createNotificationChannel');
      expect(channelCalls, hasLength(2));
      final channels = <String, Map<Object?, Object?>>{
        for (final call in channelCalls)
          (call.arguments as Map<Object?, Object?>)['id'] as String:
              call.arguments as Map<Object?, Object?>,
      };

      final progress = channels['download_progress_v2'];
      expect(
        progress,
        isNotNull,
        reason:
            'progress must use a fresh channel id so old immutable configs '
            'cannot force vibration/sound',
      );
      expect(progress!['importance'], Importance.low.value);
      expect(progress['playSound'], isFalse);
      expect(progress['enableVibration'], isFalse);
      expect(progress['showBadge'], isFalse);

      final result = channels['download_result'];
      expect(
        result,
        isNotNull,
        reason: 'failure notifications must not reuse the silent channel',
      );
      expect(result!['importance'], Importance.defaultImportance.value);
      expect(result['playSound'], isTrue);
      expect(result['enableVibration'], isTrue);

      final fgOptions = FlutterForegroundTask.androidNotificationOptions;
      expect(fgOptions, isNotNull);
      expect(fgOptions!.channelId, 'foreground_service');
      expect(fgOptions.channelImportance, NotificationChannelImportance.LOW);
      expect(fgOptions.priority, NotificationPriority.LOW);
      expect(fgOptions.enableVibration, isFalse);
      expect(fgOptions.playSound, isFalse);
      expect(fgOptions.onlyAlertOnce, isTrue);
    },
  );

  test('on* before init is dropped, on* after init posts', () async {
    final service = DownloadNotificationService.instance;

    service.onDownloadStart(101, 'Example', 'example.apk');
    expect(
      DownloadNotificationService.debugPostCount,
      0,
      reason: 'posting before init must be dropped (init-before-on* order)',
    );

    await service.init();
    service.onDownloadStart(101, 'Example', 'example.apk');
    expect(
      DownloadNotificationService.debugPostCount,
      greaterThan(0),
      reason: 'init() must unblock the posting path',
    );

    service.onDownloadComplete(101);
  });

  test('the five download callbacks each post after init', () async {
    final service = DownloadNotificationService.instance;
    await service.init();

    var posts = DownloadNotificationService.debugPostCount;
    expect(posts, 0, reason: 'init itself posts nothing');

    service.onDownloadStart(201, 'Example', 'example.apk');
    expect(
      DownloadNotificationService.debugPostCount,
      posts + 1,
      reason: 'start posts a progress notification',
    );

    // onDownloadStart arms the 500ms throttle, so wait past it before a
    // changed progress update should be published.
    await Future<void>.delayed(const Duration(milliseconds: 510));
    await pumpEventQueue();
    posts = DownloadNotificationService.debugPostCount;
    service.onDownloadProgress(201, 'Example', 'example.apk', 40, 100);
    expect(
      DownloadNotificationService.debugPostCount,
      posts + 1,
      reason: 'progress posts a progress notification',
    );

    posts = DownloadNotificationService.debugPostCount;
    service.onDownloadComplete(201);
    expect(
      DownloadNotificationService.debugPostCount,
      posts + 1,
      reason: 'complete cancels/posts',
    );

    posts = DownloadNotificationService.debugPostCount;
    service.onDownloadError(202, 'Example');
    expect(
      DownloadNotificationService.debugPostCount,
      posts + 1,
      reason: 'error posts a failure notification',
    );

    posts = DownloadNotificationService.debugPostCount;
    service.onDownloadCancel(203);
    expect(
      DownloadNotificationService.debugPostCount,
      posts + 1,
      reason: 'cancel posts a removal',
    );

    expect(_notifications.methods, contains('show'));
    expect(_notifications.methods, contains('cancel'));
    MethodCall? progressCall;
    for (final call in _notifications.calls) {
      if (call.method != 'show') continue;
      final args = call.arguments as Map<Object?, Object?>;
      final body = args['body'];
      if (body is String && body.contains('40%')) {
        progressCall = call;
        break;
      }
    }
    expect(
      progressCall,
      isNotNull,
      reason: 'the progress callback must publish 40%',
    );
  });

  test('foreground service starts on start and stops when idle', () async {
    final service = DownloadNotificationService.instance;
    await service.init();

    service.onDownloadStart(401, 'Example', 'example.apk');
    await pumpEventQueue();
    expect(
      _foreground.methods,
      contains('startService'),
      reason: 'a download must start the foreground service',
    );
    final startCall = _foreground.callOf('startService')!;
    final startArgs = startCall.arguments as Map<Object?, Object?>;
    expect(startArgs['serviceId'], 997);
    expect(startArgs['notificationContentTitle'], '后台下载中');

    service.onDownloadComplete(401);
    await pumpEventQueue();
    expect(
      _foreground.methods,
      contains('stopService'),
      reason: 'the last completed download must stop the foreground service',
    );
  });

  test(
    'immediate progress after start is throttled and does not re-post',
    () async {
      final service = DownloadNotificationService.instance;
      await service.init();

      service.onDownloadStart(301, 'Example', 'example.apk');
      final afterStart = DownloadNotificationService.debugPostCount;
      expect(afterStart, 1);

      // Same content immediately after start must not publish again.
      service.onDownloadProgress(301, 'Example', 'example.apk', 0, 0);
      expect(DownloadNotificationService.debugPostCount, afterStart);

      // Even changed content is held back by the start-armed throttle window.
      service.onDownloadProgress(301, 'Example', 'example.apk', 40, 100);
      expect(
        DownloadNotificationService.debugPostCount,
        afterStart,
        reason: 'first progress immediately after start must not refresh',
      );

      service.onDownloadComplete(301);
    },
  );

  test(
    'progress content dedup: same content skips, changed content posts',
    () async {
      final service = DownloadNotificationService.instance;
      await service.init();

      service.onDownloadProgress(302, 'Example', 'example.apk', 40, 100);
      final first = DownloadNotificationService.debugPostCount;
      expect(first, 1);

      await Future<void>.delayed(const Duration(milliseconds: 510));
      service.onDownloadProgress(302, 'Example', 'example.apk', 40, 100);
      expect(
        DownloadNotificationService.debugPostCount,
        first,
        reason: 'identical progress content must not call show again',
      );

      await Future<void>.delayed(const Duration(milliseconds: 510));
      service.onDownloadProgress(302, 'Example', 'example.apk', 50, 100);
      expect(
        DownloadNotificationService.debugPostCount,
        first + 1,
        reason: 'changed progress content must still publish',
      );

      await pumpEventQueue();
      final shows = _notifications.showCallsFor(302);
      expect(shows, hasLength(2));
      final details =
          (shows.last.arguments as Map<Object?, Object?>)['platformSpecifics']
              as Map<Object?, Object?>;
      expect(details['channelId'], 'download_progress_v2');
      expect(details['importance'], Importance.low.value);
      expect(details['priority'], Priority.low.value);
      expect(details['playSound'], isFalse);
      expect(details['enableVibration'], isFalse);
      expect(details['silent'], isTrue);
      expect(details['onlyAlertOnce'], isTrue);
      expect(details['showProgress'], isTrue);
      expect(details['progress'], 50);
      expect(details['maxProgress'], 100);
      expect(details['indeterminate'], isFalse);
      expect(details['autoCancel'], isFalse);
      expect(details['channelShowBadge'], isFalse);
    },
  );

  test(
    'download error uses independent result channel and normal post count',
    () async {
      final service = DownloadNotificationService.instance;
      await service.init();

      final before = DownloadNotificationService.debugPostCount;
      service.onDownloadError(501, 'Example');
      expect(
        DownloadNotificationService.debugPostCount,
        before + 1,
        reason: 'failure must still publish exactly one result notification',
      );

      await pumpEventQueue();
      final shows = _notifications.showCallsFor(501);
      expect(shows, hasLength(1));
      final args = shows.single.arguments as Map<Object?, Object?>;
      expect(args['title'], '下载失败');
      expect(args['body'], 'Example');
      final details = args['platformSpecifics'] as Map<Object?, Object?>;
      expect(
        details['channelId'],
        'download_result',
        reason: 'failure must not reuse the low-importance progress channel',
      );
      expect(details['channelName'], '下载结果');
      expect(details['importance'], Importance.high.value);
      expect(details['priority'], Priority.high.value);
      expect(details['playSound'], isTrue);
      expect(details['enableVibration'], isTrue);
      expect(details['autoCancel'], isTrue);
    },
  );

  test('debugResetForTest clears progress dedup state', () async {
    final service = DownloadNotificationService.instance;
    await service.init();

    service.onDownloadProgress(601, 'Example', 'example.apk', 40, 100);
    expect(DownloadNotificationService.debugPostCount, 1);

    service.debugResetForTest();
    await service.init();
    service.onDownloadProgress(601, 'Example', 'example.apk', 40, 100);
    expect(
      DownloadNotificationService.debugPostCount,
      1,
      reason: 'dedup state must not survive an explicit test reset',
    );
  });

  test('requestPermission reaches the platform after init', () async {
    final service = DownloadNotificationService.instance;
    await service.init();

    await service.requestPermission();

    expect(_notifications.methods, contains('requestNotificationsPermission'));
  });
}
