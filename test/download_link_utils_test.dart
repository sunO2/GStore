import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gstore/core/download/download_link_utils.dart';
import 'package:gstore/core/download/model/manual_download_request.dart';

void main() {
  group('extractFirstUrl', () {
    test('extracts plain http(s) url', () {
      expect(
        DownloadLinkUtils.extractFirstUrl('https://example.com/a.zip?x=1'),
        'https://example.com/a.zip?x=1',
      );
      expect(
        extractFirstUrl('http://example.com/file'),
        'http://example.com/file',
      );
    });

    test('extracts from share text and trims trailing punctuation', () {
      expect(
        DownloadLinkUtils.extractFirstUrl(
          '快看这个文件 https://example.com/download/app.apk，很好用！',
        ),
        'https://example.com/download/app.apk',
      );
      expect(
        DownloadLinkUtils.extractFirstUrl('(https://example.com/a.zip).'),
        'https://example.com/a.zip',
      );
      expect(
        DownloadLinkUtils.extractFirstUrl('链接：https://example.com/x.'),
        'https://example.com/x',
      );
    });

    test('returns null when no http(s) url', () {
      expect(DownloadLinkUtils.extractFirstUrl(''), isNull);
      expect(DownloadLinkUtils.extractFirstUrl('magnet:?xt=abc'), isNull);
      expect(DownloadLinkUtils.extractFirstUrl('ftp://example.com/a.zip'), isNull);
      expect(DownloadLinkUtils.extractFirstUrl('hello world'), isNull);
    });
  });

  group('validateHttpUrl', () {
    test('accepts http/https with host and normalizes via Uri', () {
      const input = '  HTTPS://Example.COM/Path/File.zip?x=1#frag  ';
      expect(
        DownloadLinkUtils.validateHttpUrl(input),
        Uri.parse('HTTPS://Example.COM/Path/File.zip?x=1#frag').toString(),
      );
      expect(
        DownloadLinkUtils.validateHttpUrl('http://example.com'),
        'http://example.com',
      );
    });

    test('rejects non-http schemes, empty host and whitespace', () {
      expect(DownloadLinkUtils.validateHttpUrl(''), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('ftp://example.com/a'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('file:///tmp/a'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('content://media/1'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('magnet:?xt=urn:btih:123'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('https://'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('https:///path'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('https://exa mple.com/a'), isNull);
      expect(DownloadLinkUtils.validateHttpUrl('example.com/a.zip'), isNull);
    });
  });

  group('sanitizeFileName / deriveFileNameFromUrl', () {
    test('removes separators, illegal chars and control chars', () {
      expect(DownloadLinkUtils.sanitizeFileName('a/b\\c.apk'), 'a_b_c.apk');
      expect(
        DownloadLinkUtils.sanitizeFileName('bad<name>:"|?*.txt'),
        'bad_name______.txt',
      );
      expect(DownloadLinkUtils.sanitizeFileName('line\nbreak\u0000.zip'),
          'line_break_.zip');
    });

    test('trims leading/trailing dots and spaces', () {
      expect(DownloadLinkUtils.sanitizeFileName('  ..report.pdf  '), 'report.pdf');
      expect(DownloadLinkUtils.sanitizeFileName('.hidden'), 'hidden');
      expect(DownloadLinkUtils.sanitizeFileName('...'), 'download');
    });

    test('falls back when empty and honors custom fallback', () {
      expect(DownloadLinkUtils.sanitizeFileName(''), 'download');
      expect(DownloadLinkUtils.sanitizeFileName('   ', fallback: 'file.bin'),
          'file.bin');
      expect(DownloadLinkUtils.sanitizeFileName('', fallback: 'x'), 'x');
    });

    test('limits length but preserves extension', () {
      final long = '${'a' * 300}.zip';
      final sanitized = DownloadLinkUtils.sanitizeFileName(long);
      expect(sanitized.length, lessThanOrEqualTo(160));
      expect(sanitized.endsWith('.zip'), isTrue);
    });

    test('derives percent-decoded filename from url last segment', () {
      expect(
        DownloadLinkUtils.deriveFileNameFromUrl(
          'https://example.com/files/%E4%B8%AD%E6%96%87%20file.zip?token=1',
        ),
        '中文 file.zip',
      );
      expect(
        DownloadLinkUtils.deriveFileNameFromUrl('https://example.com/'),
        'download',
      );
      expect(
        DownloadLinkUtils.deriveFileNameFromUrl('https://example.com'),
        'download',
      );
      expect(
        DownloadLinkUtils.deriveFileNameFromUrl(
          'https://example.com/dir/',
          fallback: 'fallback.dat',
        ),
        'fallback.dat',
      );
    });
  });

  group('isApkFileName / normalizeSha256', () {
    test('detects apk case-insensitively', () {
      expect(DownloadLinkUtils.isApkFileName('app.apk'), isTrue);
      expect(DownloadLinkUtils.isApkFileName('APP.APK'), isTrue);
      expect(DownloadLinkUtils.isApkFileName(' app.Apk '), isTrue);
      expect(DownloadLinkUtils.isApkFileName('app.apk.zip'), isFalse);
      expect(DownloadLinkUtils.isApkFileName('apk'), isFalse);
    });

    test('normalizes sha256 64 hex only', () {
      final upper = 'A' * 64;
      expect(DownloadLinkUtils.normalizeSha256('  $upper  '), 'a' * 64);
      expect(DownloadLinkUtils.normalizeSha256(''), isNull);
      expect(DownloadLinkUtils.normalizeSha256('   '), isNull);
      expect(DownloadLinkUtils.normalizeSha256(null), isNull);
      expect(DownloadLinkUtils.normalizeSha256('a' * 63), isNull);
      expect(DownloadLinkUtils.normalizeSha256('g' * 64), isNull);
      expect(
        DownloadLinkUtils.normalizeSha256('sha256:${'a' * 64}'),
        isNull,
      );
    });
  });

  group('header validation and sanitize', () {
    test('validates RFC token header names', () {
      expect(DownloadLinkUtils.isValidHeaderName('Authorization'), isTrue);
      expect(DownloadLinkUtils.isValidHeaderName('X-Api_Key.1'), isTrue);
      expect(DownloadLinkUtils.isValidHeaderName(''), isFalse);
      expect(DownloadLinkUtils.isValidHeaderName('bad header'), isFalse);
      expect(DownloadLinkUtils.isValidHeaderName('bad:header'), isFalse);
      expect(DownloadLinkUtils.isValidHeaderName('bad\nheader'), isFalse);
    });

    test('rejects CR/LF/NUL header values', () {
      expect(DownloadLinkUtils.isValidHeaderValue('ok value'), isTrue);
      expect(DownloadLinkUtils.isValidHeaderValue('bad\rvalue'), isFalse);
      expect(DownloadLinkUtils.isValidHeaderValue('bad\nvalue'), isFalse);
      expect(DownloadLinkUtils.isValidHeaderValue('bad\u0000value'), isFalse);
    });

    test('flags reserved and sensitive headers', () {
      for (final name in <String>[
        'Range',
        'Host',
        'Content-Length',
        'Content-Range',
        'Connection',
        'Transfer-Encoding',
      ]) {
        expect(DownloadLinkUtils.isReservedHeaderName(name), isTrue,
            reason: name);
      }
      expect(DownloadLinkUtils.isReservedHeaderName('Accept'), isFalse);
      expect(DownloadLinkUtils.isReservedHeaderName('User-Agent'), isFalse);

      for (final name in <String>[
        'Authorization',
        'Cookie',
        'X-Auth-Token',
        'X-Secret',
        'X-Password',
        'Proxy-Authorization',
        'X-API-Key',
      ]) {
        expect(DownloadLinkUtils.isSensitiveHeaderName(name), isTrue,
            reason: name);
      }
      expect(DownloadLinkUtils.isSensitiveHeaderName('Accept'), isFalse);
      expect(DownloadLinkUtils.isSensitiveHeaderName('User-Agent'), isFalse);
    });

    test('sanitizes trims, drops invalid/reserved and dedups case-insensitively',
        () {
      final cleaned = DownloadLinkUtils.sanitizeHeaders(<dynamic, dynamic>{
        ' Accept ': ' application/json ',
        'accept': 'text/plain',
        'Range': 'bytes=0-10',
        'Bad Header': 'x',
        'X-Bad-Value': 'line1\nline2',
        'User-Agent': 'GStore/1.0',
        '': 'empty-key',
      });
      expect(cleaned, <String, String>{
        'Accept': 'text/plain',
        'User-Agent': 'GStore/1.0',
      });
    });
  });

  group('manualDedupKey', () {
    test('returns stable manual: sha256 over normalized url and destPath', () {
      final key = DownloadLinkUtils.manualDedupKey(
        url: 'https://example.com/a.apk',
        destPath: '/data/files/a.apk',
      );
      final expected = sha256Hex('https://example.com/a.apk\n/data/files/a.apk');
      expect(key, 'manual:$expected');
      expect(key.length, 'manual:'.length + 64);
      expect(
        DownloadLinkUtils.manualDedupKey(
          url: '  HTTPS://Example.COM:443/a.apk  ',
          destPath: '/data/files/a.apk',
        ),
        key,
      );
      expect(
        DownloadLinkUtils.manualDedupKey(
          url: 'https://example.com/a.apk',
          destPath: '/data/files/b.apk',
        ),
        isNot(key),
      );
    });
  });

  group('tryParseCurl', () {
    test('returns null for non-curl input', () {
      expect(DownloadLinkUtils.tryParseCurl(''), isNull);
      expect(DownloadLinkUtils.tryParseCurl('https://example.com/a.zip'), isNull);
      expect(DownloadLinkUtils.tryParseCurl('hello world'), isNull);
    });

    test('parses url, headers and common options', () {
      const command = r"""
      $ curl -L -s -k --compressed \
        --url 'https://example.com/files/app.zip?x=1' \
        -H 'Accept: application/zip' \
        -H "X-Custom: \"quoted\"" \
        -A 'MyAgent/1.0' \
        -e 'https://ref.example.com' \
        -b 'sid=abc' \
        -u 'user:pass'
      """;
      final result = DownloadLinkUtils.tryParseCurl(command);
      expect(result, isNotNull);
      expect(result!.error, isNull);
      expect(result.url, 'https://example.com/files/app.zip?x=1');
      expect(result.headers['Accept'], 'application/zip');
      expect(result.headers['X-Custom'], '"quoted"');
      expect(result.headers['User-Agent'], 'MyAgent/1.0');
      expect(result.headers['Referer'], 'https://ref.example.com');
      expect(result.headers['Cookie'], 'sid=abc');
      expect(
        result.headers['Authorization'],
        'Basic ${base64Encode(utf8.encode('user:pass'))}',
      );
    });

    test('parses positional url and double quotes', () {
      final result = DownloadLinkUtils.tryParseCurl(
        'curl -H "Accept: */*" "https://example.com/a%20b.zip"',
      );
      expect(result?.error, isNull);
      expect(result?.url, 'https://example.com/a%20b.zip');
      expect(result?.headers['Accept'], '*/*');
    });

    test('non-GET method or data body returns error without throwing', () {
      final post = DownloadLinkUtils.tryParseCurl(
        "curl -X POST -H 'Accept: */*' https://example.com/a",
      );
      expect(post, isNotNull);
      expect(post!.error, isNotNull);
      expect(post.url, 'https://example.com/a');

      final put = DownloadLinkUtils.tryParseCurl(
        'curl --request=PUT https://example.com/a',
      );
      expect(put?.error, isNotNull);

      final get = DownloadLinkUtils.tryParseCurl(
        'curl -X GET https://example.com/a',
      );
      expect(get?.error, isNull);
      expect(get?.url, 'https://example.com/a');

      final data = DownloadLinkUtils.tryParseCurl(
        "curl -d 'a=b' https://example.com/a",
      );
      expect(data?.error, isNotNull);
      expect(data?.url, 'https://example.com/a');
    });

    test('reports malformed input as error', () {
      final unterminated = DownloadLinkUtils.tryParseCurl(
        "curl -H 'Accept: */* https://example.com/a",
      );
      expect(unterminated, isNotNull);
      expect(unterminated!.error, contains('引号'));
      expect(unterminated.url, isNull);

      final missing = DownloadLinkUtils.tryParseCurl('curl -H');
      expect(missing?.error, isNotNull);

      final badUrl = DownloadLinkUtils.tryParseCurl('curl ftp://example.com/a');
      expect(badUrl?.error, isNotNull);
      expect(badUrl?.url, isNull);

      final missingUrl = DownloadLinkUtils.tryParseCurl('curl -L -s');
      expect(missingUrl?.error, isNotNull);
    });

    test('sanitizes headers and records warnings', () {
      final result = DownloadLinkUtils.tryParseCurl(
        "curl -H 'Range: bytes=0-1' -H 'Bad Header: x' "
        "-H 'Accept: */*' --max-time 5 https://example.com/a",
      );
      expect(result?.error, isNull);
      expect(result?.headers, <String, String>{'Accept': '*/*'});
      expect(result?.warnings, isNotEmpty);
    });
  });

  group('file kind classification', () {
    test('classifies common extensions case-insensitively', () {
      expect(DownloadLinkUtils.classifyDownloadFile('app.APK'),
          DownloadFileKind.apk);
      expect(DownloadLinkUtils.classifyDownloadFile('a.tar.gz'),
          DownloadFileKind.archive);
      expect(DownloadLinkUtils.classifyDownloadFile('photo.JPG'),
          DownloadFileKind.image);
      expect(DownloadLinkUtils.classifyDownloadFile('movie.mp4'),
          DownloadFileKind.video);
      expect(DownloadLinkUtils.classifyDownloadFile('song.flac'),
          DownloadFileKind.audio);
      expect(DownloadLinkUtils.classifyDownloadFile('doc.pdf'),
          DownloadFileKind.document);
      expect(DownloadLinkUtils.classifyDownloadFile('notes.md'),
          DownloadFileKind.text);
      expect(DownloadLinkUtils.classifyDownloadFile('main.dart'),
          DownloadFileKind.code);
      expect(DownloadLinkUtils.classifyDownloadFile('model.gguf'),
          DownloadFileKind.model);
      expect(DownloadLinkUtils.classifyDownloadFile('blob.unknown'),
          DownloadFileKind.other);
      expect(DownloadLinkUtils.classifyDownloadFile('noext'),
          DownloadFileKind.other);
      expect(DownloadLinkUtils.classifyDownloadFile('.apk'),
          DownloadFileKind.other);
    });

    test('labels are Chinese', () {
      expect(downloadFileKindLabel(DownloadFileKind.apk), '安装包');
      expect(downloadFileKindLabel(DownloadFileKind.archive), '压缩包');
      expect(downloadFileKindLabel(DownloadFileKind.image), '图片');
      expect(downloadFileKindLabel(DownloadFileKind.video), '视频');
      expect(downloadFileKindLabel(DownloadFileKind.audio), '音频');
      expect(downloadFileKindLabel(DownloadFileKind.document), '文档');
      expect(downloadFileKindLabel(DownloadFileKind.text), '文本');
      expect(downloadFileKindLabel(DownloadFileKind.code), '代码');
      expect(downloadFileKindLabel(DownloadFileKind.model), '模型');
      expect(downloadFileKindLabel(DownloadFileKind.other), '文件');
    });
  });

  group('ManualDownloadRequest model', () {
    test('destination defaults, json roundtrip and display label', () {
      const appDir = ManualDownloadDestination.appDirectory();
      expect(appDir.isSaf, isFalse);
      expect(appDir.displayLabel, '应用下载目录');
      expect(
        ManualDownloadDestination.fromJson(appDir.toJson()),
        appDir,
      );

      const saf = ManualDownloadDestination.saf(
        treeUri: 'content://tree/abc',
        label: '我的文件夹',
      );
      expect(saf.isSaf, isTrue);
      expect(saf.displayLabel, '我的文件夹');
      expect(
        ManualDownloadDestination.fromJson(saf.toJson()),
        saf,
      );
      expect(
        const ManualDownloadDestination.saf(treeUri: 'content://tree/abc', label: '')
            .displayLabel,
        '已选文件夹',
      );
      // Empty tree URI falls back to app directory.
      expect(
        ManualDownloadDestination.fromJson(<String, Object?>{
          'kind': 'safDirectory',
          'treeUri': '',
          'label': 'x',
        }),
        appDir,
      );
      expect(
        ManualDownloadDestination.fromJson(<String, Object?>{'kind': 'bogus'}),
        appDir,
      );
    });

    test('request defaults, copyWith clearing nullable fields and equality', () {
      final request = ManualDownloadRequest(
        url: 'https://example.com/a.zip',
        fileName: 'a.zip',
        displayName: '示例',
        headers: <String, String>{'Accept': '*/*'},
        expectedSha256: 'a' * 64,
        connections: 4,
      );
      expect(request.destination, const ManualDownloadDestination.appDirectory());
      expect(request.priority, 0);
      expect(request.conflict, 'keep');
      expect(request.strictDedup, isFalse);
      expect(request.installAfterDownload, isFalse);
      expect(request.applyAutoProxy, isTrue);

      final updated = request.copyWith(
        conflict: 'replace',
        priority: 10,
        connections: null,
        displayName: null,
        expectedSha256: null,
      );
      expect(updated.conflict, 'replace');
      expect(updated.priority, 10);
      expect(updated.connections, isNull);
      expect(updated.displayName, isNull);
      expect(updated.expectedSha256, isNull);
      expect(updated.url, request.url);

      final same = ManualDownloadRequest(
        url: request.url,
        fileName: request.fileName,
        displayName: '示例',
        headers: const <String, String>{'Accept': '*/*'},
        expectedSha256: 'a' * 64,
        connections: 4,
      );
      expect(same, request);
      expect(same.hashCode, request.hashCode);
      expect(same == same.copyWith(priority: 1), isFalse);
    });
  });
}

String sha256Hex(String input) => sha256.convert(utf8.encode(input)).toString();
