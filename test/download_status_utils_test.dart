import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/model/download_task.dart';
import 'package:gstore/page/download/download_status_utils.dart';

DownloadTask _item(
  DownloadStatusEnum status, {
  String fileName = 'app.apk',
  String appId = 'com.example.app',
  String version = '1.0.0',
  String resourceId = '',
  String resourceVersion = '',
  String filePath = '/data/media/0/Download/app.apk',
}) {
  return DownloadTask(
    id: 1,
    appId: appId,
    appName: '示例应用',
    version: version,
    fileName: fileName,
    url: 'https://example.com/$fileName',
    filePath: filePath,
    total: 1000,
    received: 500,
    status: status,
    speedBps: 0,
    etaSec: null,
    error: null,
    segments: null,
    resourceId: resourceId,
    resourceVersion: resourceVersion,
    createdAt: DateTime.now(),
    updatedAt: DateTime.now(),
  );
}

void main() {
  group('matchesFilter', () {
    test('downloading 匹配 DOWNLOAD_LOADING 和 DOWNLOAD_READY', () {
      final loading = _item(DownloadStatusEnum.downloading);
      final ready = _item(DownloadStatusEnum.paused);
      expect(matchesFilter(loading, DownloadFilter.downloading), isTrue);
      expect(matchesFilter(ready, DownloadFilter.downloading), isTrue);
    });

    test('downloading 匹配 DOWNLOAD_QUEUED', () {
      final queued = _item(DownloadStatusEnum.queued);
      expect(matchesFilter(queued, DownloadFilter.downloading), isTrue);
    });

    test('downloading 不匹配 DOWNLOAD_SUCCESS 和 DOWNLOAD_ERROR', () {
      final success = _item(DownloadStatusEnum.completed);
      final error = _item(DownloadStatusEnum.failed);
      expect(matchesFilter(success, DownloadFilter.downloading), isFalse);
      expect(matchesFilter(error, DownloadFilter.downloading), isFalse);
    });

    test('completed 仅匹配 DOWNLOAD_SUCCESS', () {
      final success = _item(DownloadStatusEnum.completed);
      final loading = _item(DownloadStatusEnum.downloading);
      final ready = _item(DownloadStatusEnum.paused);
      final error = _item(DownloadStatusEnum.failed);
      expect(matchesFilter(success, DownloadFilter.completed), isTrue);
      expect(matchesFilter(loading, DownloadFilter.completed), isFalse);
      expect(matchesFilter(ready, DownloadFilter.completed), isFalse);
      expect(matchesFilter(error, DownloadFilter.completed), isFalse);
    });

    test('failed 仅匹配 DOWNLOAD_ERROR，READY 必须排除（回归 bug）', () {
      final error = _item(DownloadStatusEnum.failed);
      final ready = _item(DownloadStatusEnum.paused);
      final loading = _item(DownloadStatusEnum.downloading);
      final success = _item(DownloadStatusEnum.completed);
      expect(matchesFilter(error, DownloadFilter.failed), isTrue);
      expect(matchesFilter(ready, DownloadFilter.failed), isFalse);
      expect(matchesFilter(loading, DownloadFilter.failed), isFalse);
      expect(matchesFilter(success, DownloadFilter.failed), isFalse);
    });

    test('all 匹配所有状态', () {
      final loading = _item(DownloadStatusEnum.downloading);
      final ready = _item(DownloadStatusEnum.paused);
      final success = _item(DownloadStatusEnum.completed);
      final error = _item(DownloadStatusEnum.failed);
      final queued = _item(DownloadStatusEnum.queued);
      expect(matchesFilter(loading, DownloadFilter.all), isTrue);
      expect(matchesFilter(ready, DownloadFilter.all), isTrue);
      expect(matchesFilter(success, DownloadFilter.all), isTrue);
      expect(matchesFilter(error, DownloadFilter.all), isTrue);
      expect(matchesFilter(queued, DownloadFilter.all), isTrue);
    });

    test('completed 不匹配 DOWNLOAD_QUEUED', () {
      final queued = _item(DownloadStatusEnum.queued);
      expect(matchesFilter(queued, DownloadFilter.completed), isFalse);
    });

    test('failed 不匹配 DOWNLOAD_QUEUED', () {
      final queued = _item(DownloadStatusEnum.queued);
      expect(matchesFilter(queued, DownloadFilter.failed), isFalse);
    });
  });

  group('downloadGroupKey', () {
    test('appId 非空按 app:<appId>\\u001F<version>，不因下划线碰撞', () {
      final a = _item(
        DownloadStatusEnum.paused,
        appId: 'a_1',
        version: '2',
      );
      final b = _item(
        DownloadStatusEnum.paused,
        appId: 'a',
        version: '1_2',
      );
      expect(downloadGroupKey(a), 'app:a_1\u001F2');
      expect(downloadGroupKey(b), 'app:a\u001F1_2');
      expect(downloadGroupKey(a), isNot(downloadGroupKey(b)));

      final sameA = _item(
        DownloadStatusEnum.downloading,
        appId: 'a_1',
        version: '2',
      );
      expect(downloadGroupKey(sameA), downloadGroupKey(a));
    });

    test('appId 为空但 resourceId 非空按 res 键，不同资源不合并', () {
      final r1 = _item(
        DownloadStatusEnum.paused,
        appId: '',
        resourceId: 'res-1',
        resourceVersion: '1.0',
        fileName: 'a.bin',
      );
      final r2 = _item(
        DownloadStatusEnum.paused,
        appId: '',
        resourceId: 'res-2',
        resourceVersion: '1.0',
        fileName: 'a.bin',
      );
      final r1OtherVersion = _item(
        DownloadStatusEnum.paused,
        appId: '',
        resourceId: 'res-1',
        resourceVersion: '2.0',
        fileName: 'a.bin',
      );
      expect(downloadGroupKey(r1), 'res:res-1\u001F1.0\u001Fa.bin');
      expect(downloadGroupKey(r1), isNot(downloadGroupKey(r2)));
      expect(downloadGroupKey(r1), isNot(downloadGroupKey(r1OtherVersion)));
    });

    test('appId 与 resourceId 均为空时按 file:<filePath>\\u001F<fileName>', () {
      final f1 = _item(
        DownloadStatusEnum.completed,
        appId: '',
        fileName: 'a.apk',
        filePath: '/tmp/a.apk',
      );
      final f2 = _item(
        DownloadStatusEnum.completed,
        appId: '',
        fileName: 'a.apk',
        filePath: '/tmp/b.apk',
      );
      final f1Same = _item(
        DownloadStatusEnum.failed,
        appId: '',
        fileName: 'a.apk',
        filePath: '/tmp/a.apk',
      );
      expect(downloadGroupKey(f1), 'file:/tmp/a.apk\u001Fa.apk');
      expect(downloadGroupKey(f1), downloadGroupKey(f1Same));
      expect(downloadGroupKey(f1), isNot(downloadGroupKey(f2)));
    });

    test('appId 优先于 resourceId', () {
      final item = _item(
        DownloadStatusEnum.paused,
        appId: 'com.example',
        version: '3.0',
        resourceId: 'res',
        resourceVersion: '9',
      );
      expect(downloadGroupKey(item), 'app:com.example\u001F3.0');
    });
  });

  group('computeFilterCounts', () {
    test('按原始分组统计全部/进行中/已完成/失败', () {
      final groups = <List<DownloadTask>>[
        [
          _item(DownloadStatusEnum.downloading),
          _item(DownloadStatusEnum.paused),
        ],
        [
          _item(DownloadStatusEnum.completed),
          _item(DownloadStatusEnum.failed),
          _item(DownloadStatusEnum.queued),
        ],
      ];
      final counts = computeFilterCounts(groups);
      expect(counts[DownloadFilter.all], 5);
      expect(counts[DownloadFilter.downloading], 3);
      expect(counts[DownloadFilter.completed], 1);
      expect(counts[DownloadFilter.failed], 1);
    });

    test('空分组返回全部 0', () {
      final counts = computeFilterCounts(const []);
      for (final filter in DownloadFilter.values) {
        expect(counts[filter], 0);
      }
    });
  });

  group('statusKindOf', () {
    test('四状态映射', () {
      final loading = _item(DownloadStatusEnum.downloading);
      final ready = _item(DownloadStatusEnum.paused);
      final success = _item(DownloadStatusEnum.completed);
      final error = _item(DownloadStatusEnum.failed);
      expect(statusKindOf(loading), DownloadStatusKind.downloading);
      expect(statusKindOf(ready), DownloadStatusKind.waiting);
      expect(statusKindOf(success), DownloadStatusKind.completed);
      expect(statusKindOf(error), DownloadStatusKind.failed);
    });

    test('DOWNLOAD_QUEUED 映射到 queued', () {
      final queued = _item(DownloadStatusEnum.queued);
      expect(statusKindOf(queued), DownloadStatusKind.queued);
    });
  });

  group('primaryActionFor', () {
    test('LOADING → pause', () {
      final loading = _item(DownloadStatusEnum.downloading);
      expect(primaryActionFor(loading), DownloadAction.pause);
    });

    test('READY → resume', () {
      final ready = _item(DownloadStatusEnum.paused);
      expect(primaryActionFor(ready), DownloadAction.resume);
    });

    test('ERROR → retry', () {
      final error = _item(DownloadStatusEnum.failed);
      expect(primaryActionFor(error), DownloadAction.retry);
    });

    test('SUCCESS 且 .apk 结尾 → install', () {
      final successApk = _item(DownloadStatusEnum.completed);
      expect(primaryActionFor(successApk), DownloadAction.install);
    });

    test('SUCCESS 且非 .apk 结尾 → null', () {
      final successPdf = _item(
        DownloadStatusEnum.completed,
        fileName: 'manual.pdf',
      );
      expect(primaryActionFor(successPdf), isNull);
    });

    test('DOWNLOAD_QUEUED → cancel', () {
      final queued = _item(DownloadStatusEnum.queued);
      expect(primaryActionFor(queued), DownloadAction.cancel);
    });

    test('SUCCESS 且大写 .APK 结尾 → install', () {
      final upper = _item(
        DownloadStatusEnum.completed,
        fileName: 'APP.APK',
      );
      expect(upper.isApk, isTrue);
      expect(primaryActionFor(upper), DownloadAction.install);
    });

    test('isApk 大小写无关且非 apk 为 false', () {
      expect(_item(DownloadStatusEnum.completed, fileName: 'app.Apk').isApk,
          isTrue);
      expect(_item(DownloadStatusEnum.completed, fileName: 'app.zip').isApk,
          isFalse);
    });
  });

  group('downloadStatusLabel', () {
    test('各原始状态精确标签', () {
      expect(downloadStatusLabel(_item(DownloadStatusEnum.queued)), '排队中');
      expect(
          downloadStatusLabel(_item(DownloadStatusEnum.connecting)), '连接中');
      expect(downloadStatusLabel(_item(DownloadStatusEnum.downloading)), '下载中');
      expect(downloadStatusLabel(_item(DownloadStatusEnum.paused)), '已暂停');
      expect(
          downloadStatusLabel(_item(DownloadStatusEnum.cancelled)), '已取消');
      expect(
          downloadStatusLabel(_item(DownloadStatusEnum.completed)), '已完成');
      expect(downloadStatusLabel(_item(DownloadStatusEnum.failed)), '失败');
    });

    test('missing 优先显示已删除', () {
      expect(
        downloadStatusLabel(_item(DownloadStatusEnum.completed), missing: true),
        '已删除',
      );
      expect(
        downloadStatusLabel(_item(DownloadStatusEnum.downloading), missing: true),
        '已删除',
      );
    });
  });

  group('formatBytes', () {
    test('0 与负值', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(-1), '0 B');
    });

    test('B 范围', () {
      expect(formatBytes(1), '1 B');
      expect(formatBytes(1023), '1023 B');
    });

    test('KB / MB 1 位小数', () {
      expect(formatBytes(1024), '1.0 KB');
      expect(formatBytes(1536), '1.5 KB');
      expect(formatBytes(1024 * 1024), '1.0 MB');
      expect(formatBytes(1536 * 1024), '1.5 MB');
    });

    test('GB 2 位小数', () {
      expect(formatBytes(1024 * 1024 * 1024), '1.00 GB');
      expect(formatBytes(1536 * 1024 * 1024), '1.50 GB');
    });
  });

  group('formatDateTime', () {
    test('yyyy-MM-dd HH:mm 补零', () {
      expect(
        formatDateTime(DateTime(2026, 1, 2, 3, 4)),
        '2026-01-02 03:04',
      );
      expect(
        formatDateTime(DateTime(2026, 12, 31, 23, 59)),
        '2026-12-31 23:59',
      );
    });
  });

  group('formatEta', () {
    test('复用 formatDuration 并去掉剩余前缀', () {
      expect(formatEta(0), '');
      expect(formatEta(-5), '');
      expect(formatEta(30), '30s');
      expect(formatEta(135), '2m 15s');
      expect(formatEta(3660), '1h 1m');
    });
  });

  group('inferChannelLabel', () {
    test('GitHub API 链接 → GitHub', () {
      expect(
        inferChannelLabel(
            'https://api.github.com/repos/gkd-kit/gkd/releases/download/v1.0/gkd.apk'),
        'GitHub',
      );
    });

    test('GitHub raw 链接 → GitHub', () {
      expect(
        inferChannelLabel(
            'https://raw.githubusercontent.com/sunO2/GStore-Repositorys/main/README.md'),
        'GitHub',
      );
    });

    test('带代理前缀的 GitHub 链接仍识别为 GitHub（内含 github.com）', () {
      expect(
        inferChannelLabel(
            'https://ghfast.top/https://github.com/sunO2/GStore/releases/download/v1/app.apk'),
        'GitHub',
      );
    });

    test('vivo 域名 → vivo 应用市场', () {
      expect(
        inferChannelLabel(
            'https://app.vss.cn/pp/xx.apk'),
        'vivo 应用市场',
      );
    });

    test('F-Droid 域名 → F-Droid', () {
      expect(
        inferChannelLabel('https://f-droid.org/repo/com.example.apk'),
        'F-Droid',
      );
    });

    test('OPPO 相关域名 → OPPO', () {
      expect(
        inferChannelLabel('https://app.oppo.com/download/app.apk'),
        'OPPO',
      );
      expect(
        inferChannelLabel('https://cdn.heytapmobi.com/app.apk'),
        'OPPO',
      );
      expect(
        inferChannelLabel('https://store.oppomobile.com/app.apk'),
        'OPPO',
      );
    });

    test('ModelScope → ModelScope', () {
      expect(
        inferChannelLabel('https://modelscope.cn/datasets/a/b/file'),
        'ModelScope',
      );
    });

    test('Hugging Face → Hugging Face', () {
      expect(
        inferChannelLabel('https://huggingface.co/user/model/resolve/main/a.apk'),
        'Hugging Face',
      );
    });

    test('Gitee → Gitee', () {
      expect(
        inferChannelLabel('https://gitee.com/user/repo/releases/download/v1/a.apk'),
        'Gitee',
      );
    });

    test('未知域名 → null', () {
      expect(inferChannelLabel('https://example.com/app.apk'), isNull);
    });

    test('空链接 → null', () {
      expect(inferChannelLabel(''), isNull);
    });
  });

  group('formatSpeed', () {
    test('零速度返回空字符串', () {
      expect(formatSpeed(0), '');
    });

    test('负值返回空字符串', () {
      expect(formatSpeed(-100), '');
    });

    test('B/s 范围 (0 < x < 1024)', () {
      expect(formatSpeed(512), '512 B/s');
      expect(formatSpeed(1), '1 B/s');
      expect(formatSpeed(1023), '1023 B/s');
    });

    test('KB/s 范围 (1024 <= x < 1048576)', () {
      expect(formatSpeed(1024), '1 KB/s');
      expect(formatSpeed(856 * 1024), '856 KB/s');
      expect(formatSpeed(1024 * 1024 - 1), '1024 KB/s');
    });

    test('MB/s 范围 (x >= 1048576)', () {
      expect(formatSpeed(10 * 1024 * 1024), '10.0 MB/s');
      expect(formatSpeed(12.5 * 1024 * 1024), '12.5 MB/s');
      expect(formatSpeed(1024 * 1024), '1.0 MB/s');
    });
  });

  group('formatDuration', () {
    test('零秒返回空字符串', () {
      expect(formatDuration(0), '');
    });

    test('负秒返回空字符串', () {
      expect(formatDuration(-5), '');
    });

    test('秒级 (< 60s)', () {
      expect(formatDuration(1), '剩余 1s');
      expect(formatDuration(30), '剩余 30s');
      expect(formatDuration(59), '剩余 59s');
    });

    test('分钟级 (60s <= x < 3600s)', () {
      expect(formatDuration(60), '剩余 1m');
      expect(formatDuration(135), '剩余 2m 15s');
      expect(formatDuration(300), '剩余 5m');
    });

    test('小时级 (x >= 3600s)', () {
      expect(formatDuration(3600), '剩余 1h');
      expect(formatDuration(3660), '剩余 1h 1m');
      expect(formatDuration(7200), '剩余 2h');
      expect(formatDuration(5400), '剩余 1h 30m');
    });
  });
}
