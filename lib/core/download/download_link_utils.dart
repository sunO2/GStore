/// 手动下载链接解析、文件名清洗、请求头校验与文件类型分类工具。
///
/// 全部为无副作用纯函数，供添加下载表单、预览、复制与 Rust 下载服务共用。
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 下载文件类型（按扩展名分类）。
enum DownloadFileKind {
  apk,
  archive,
  image,
  video,
  audio,
  document,
  text,
  code,
  model,
  other,
}

/// cURL 解析结果：出错时 [error] 非空但不抛异常。
class CurlParseResult {
  final String? url;
  final Map<String, String> headers;
  final String? error;
  final List<String> warnings;

  const CurlParseResult({
    this.url,
    this.headers = const <String, String>{},
    this.error,
    this.warnings = const <String>[],
  });
}

/// 下载链接相关纯函数集合。
class DownloadLinkUtils {
  DownloadLinkUtils._();

  static final RegExp _urlPattern = RegExp(
    r'''https?://[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]+''',
    caseSensitive: false,
  );
  static final RegExp _trailingUrlPunctuation =
      RegExp(r'''[.,;:!?)\]}'"'>，。；：！？）】》」』]+$''');
  static final RegExp _headerNamePattern =
      RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");
  static final RegExp _sha256Pattern = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _illegalFileChars =
      RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]');

  static const int maxFileNameLength = 160;

  static const Set<String> _reservedHeaders = <String>{
    'range',
    'host',
    'content-length',
    'content-range',
    'connection',
    'transfer-encoding',
    'proxy-connection',
    'keep-alive',
    'te',
    'trailer',
    'upgrade',
    'expect',
  };

  /// 提取文本中首个 http(s) URL，并去掉末尾标点。
  static String? extractFirstUrl(String text) {
    final input = text.trim();
    if (input.isEmpty) return null;
    final match = _urlPattern.firstMatch(input);
    if (match == null) return null;
    var candidate = match.group(0) ?? '';
    while (candidate.isNotEmpty) {
      final trimmed = candidate.replaceFirst(_trailingUrlPunctuation, '');
      if (trimmed == candidate) break;
      candidate = trimmed;
    }
    return validateHttpUrl(candidate);
  }

  /// 校验并规范化 http(s) URL；非法返回 null。
  static String? validateHttpUrl(String input) {
    final trimmed = input.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.contains(RegExp(r'\s'))) return null;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return null;
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    if (uri.host.isEmpty) return null;
    return uri.toString();
  }

  /// 清洗文件名：去路径分隔符/非法字符/控制字符/首尾点空格，限制长度并保留扩展名。
  static String sanitizeFileName(String raw, {String fallback = 'download'}) {
    var value = raw.trim();
    if (value.isEmpty) return _safeFallback(fallback);
    value = value.replaceAll(_illegalFileChars, '_');
    value = _trimDotsAndSpaces(value);
    if (value.isEmpty) return _safeFallback(fallback);

    if (value.length > maxFileNameLength) {
      final dot = value.lastIndexOf('.');
      String base;
      String extension = '';
      if (dot > 0 && dot < value.length - 1) {
        base = value.substring(0, dot);
        extension = value.substring(dot);
      } else {
        base = value;
      }
      if (extension.length >= maxFileNameLength) {
        extension = '';
        base = value;
      }
      final remaining = maxFileNameLength - extension.length;
      var truncated =
          base.length > remaining ? base.substring(0, remaining) : base;
      // Avoid splitting a UTF-16 surrogate pair.
      if (truncated.isNotEmpty) {
        final last = truncated.codeUnitAt(truncated.length - 1);
        if (last >= 0xD800 && last <= 0xDBFF) {
          truncated = truncated.substring(0, truncated.length - 1);
        }
      }
      value = '${_trimDotsAndSpaces(truncated)}$extension';
    }
    value = _trimDotsAndSpaces(value);
    return value.isEmpty ? _safeFallback(fallback) : value;
  }

  /// 从 URL 末段推导文件名（percent-decode 后清洗）。
  static String deriveFileNameFromUrl(String url, {String fallback = 'download'}) {
    final trimmed = url.trim();
    if (trimmed.isEmpty) return sanitizeFileName(fallback, fallback: 'download');
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return sanitizeFileName(fallback, fallback: 'download');
    final segments = uri.pathSegments;
    final segment = segments.isEmpty ? '' : segments.last.trim();
    if (segment.isEmpty) {
      return sanitizeFileName(fallback, fallback: 'download');
    }
    return sanitizeFileName(segment, fallback: fallback);
  }

  /// 是否 APK 文件（大小写无关）。
  static bool isApkFileName(String name) =>
      name.trim().toLowerCase().endsWith('.apk');

  /// 归一化 SHA-256：64 位 hex 小写，否则 null。
  static String? normalizeSha256(String? input) {
    if (input == null) return null;
    final value = input.trim().toLowerCase();
    if (value.isEmpty) return null;
    return _sha256Pattern.hasMatch(value) ? value : null;
  }

  /// RFC 7230 token 字符组成的合法请求头名。
  static bool isValidHeaderName(String name) =>
      name.isNotEmpty && _headerNamePattern.hasMatch(name);

  /// 请求头值不得包含 CR/LF/NUL。
  static bool isValidHeaderValue(String value) =>
      !value.contains('\r') &&
      !value.contains('\n') &&
      !value.contains('\u0000');

  /// 禁止用户覆盖的保留头（核心/HTTP 栈自行管理）。
  static bool isReservedHeaderName(String name) =>
      _reservedHeaders.contains(name.trim().toLowerCase());

  /// 敏感请求头（UI 默认遮蔽）。
  static bool isSensitiveHeaderName(String name) {
    final lower = name.trim().toLowerCase();
    if (lower.isEmpty) return false;
    if (lower == 'authorization' ||
        lower == 'proxy-authorization' ||
        lower == 'cookie' ||
        lower == 'set-cookie') {
      return true;
    }
    const needles = <String>[
      'token',
      'secret',
      'password',
      'passwd',
      'api-key',
      'apikey',
      'credential',
    ];
    for (final needle in needles) {
      if (lower.contains(needle)) return true;
    }
    return lower.endsWith('-cookie') ||
        lower.startsWith('cookie-') ||
        lower == 'authentication' ||
        lower == 'x-auth' ||
        lower.endsWith('-auth');
  }

  /// 清洗请求头：trim、去非法/保留头、大小写无关去重（后写覆盖）。
  static Map<String, String> sanitizeHeaders(Map raw) {
    final result = <String, String>{};
    final lowerToKey = <String, String>{};
    for (final entry in raw.entries) {
      final key = entry.key?.toString().trim() ?? '';
      final value = entry.value?.toString().trim() ?? '';
      if (!isValidHeaderName(key)) continue;
      if (isReservedHeaderName(key)) continue;
      if (!isValidHeaderValue(value)) continue;
      final lower = key.toLowerCase();
      final existing = lowerToKey[lower];
      if (existing != null) {
        result[existing] = value;
      } else {
        result[key] = value;
        lowerToKey[lower] = key;
      }
    }
    return result;
  }

  /// 手动下载任务稳定指纹：`manual:<sha256(规范化URL + '\n' + destPath)>`。
  static String manualDedupKey({
    required String url,
    required String destPath,
  }) {
    final normalized = validateHttpUrl(url) ?? url.trim();
    final digest = sha256.convert(utf8.encode('$normalized\n$destPath'));
    return 'manual:$digest';
  }

  /// 解析 cURL 命令；非 curl 输入返回 null，解析错误放在 [CurlParseResult.error]。
  static CurlParseResult? tryParseCurl(String input) {
    var text = input.trim();
    if (text.isEmpty) return null;
    if (text.startsWith(r'$ ')) text = text.substring(2).trim();
    if (!RegExp(r'^curl(?:\s|$)', caseSensitive: false).hasMatch(text)) {
      return null;
    }

    final tokenized = _tokenizeShell(text);
    if (tokenized.error != null) {
      return CurlParseResult(
        url: null,
        headers: const <String, String>{},
        error: tokenized.error,
        warnings: const <String>[],
      );
    }
    final tokens = tokenized.tokens;
    if (tokens.isEmpty) return null;

    final rawHeaders = <String, String>{};
    final warnings = <String>[];
    String? url;
    String? method;
    var hasBody = false;
    String? error;
    var index = 1; // skip curl
    var endOfOptions = false;

    void setHeader(String line) {
      final colon = line.indexOf(':');
      if (colon <= 0) {
        warnings.add('忽略无效请求头：$line');
        return;
      }
      final name = line.substring(0, colon).trim();
      final value = line.substring(colon + 1).trim();
      if (!isValidHeaderName(name) || !isValidHeaderValue(value)) {
        warnings.add('忽略无效请求头：$name');
        return;
      }
      rawHeaders[name] = value;
    }

    String? needValue(String option) {
      if (index + 1 >= tokens.length) {
        error ??= '选项 $option 缺少参数';
        return null;
      }
      index++;
      return tokens[index];
    }

    while (index < tokens.length) {
      final token = tokens[index];
      if (!endOfOptions && token == '--') {
        endOfOptions = true;
        index++;
        continue;
      }
      if (!endOfOptions && token.startsWith('-') && token != '-') {
        var option = token;
        String? inlineValue;
        if (option.startsWith('--')) {
          final eq = option.indexOf('=');
          if (eq > 0) {
            inlineValue = option.substring(eq + 1);
            option = option.substring(0, eq);
          }
        }
        String? valueFor(String opt) {
          if (inlineValue != null) return inlineValue;
          return needValue(opt);
        }

        void assignUrl(String? candidate) {
          final normalized = candidate == null
              ? null
              : DownloadLinkUtils.validateHttpUrl(candidate);
          if (normalized == null) {
            error ??= '仅支持 http/https 链接';
            return;
          }
          if (url == null) {
            url = normalized;
          } else if (url != normalized) {
            warnings.add('忽略多余的 URL：$candidate');
          }
        }

        switch (option) {
          case '-H':
          case '--header':
            final value = valueFor(option);
            if (value != null) setHeader(value);
            break;
          case '--url':
            assignUrl(valueFor(option));
            break;
          case '-A':
          case '--user-agent':
            final value = valueFor(option);
            if (value != null) rawHeaders['User-Agent'] = value;
            break;
          case '-e':
          case '--referer':
            final value = valueFor(option);
            if (value != null) rawHeaders['Referer'] = value;
            break;
          case '-b':
          case '--cookie':
            final value = valueFor(option);
            if (value != null) rawHeaders['Cookie'] = value;
            break;
          case '-u':
          case '--user':
            final value = valueFor(option);
            if (value != null) {
              final credentials = value.contains(':') ? value : '$value:';
              rawHeaders['Authorization'] =
                  'Basic ${base64Encode(utf8.encode(credentials))}';
            }
            break;
          case '-X':
          case '--request':
            final value = valueFor(option);
            if (value != null) method = value.trim().toUpperCase();
            break;
          case '-d':
          case '--data':
          case '--data-raw':
          case '--data-binary':
          case '--data-urlencode':
            hasBody = true;
            final value = valueFor(option);
            if (value == null && error != null) {
              // missing value already recorded
            }
            break;
          case '-L':
          case '--location':
          case '-s':
          case '--silent':
          case '-k':
          case '--insecure':
          case '--compressed':
            break;
          case '-o':
          case '--output':
          case '--output-dir':
          case '--connect-timeout':
          case '--max-time':
          case '-m':
          case '--retry':
          case '--retry-delay':
          case '--retry-max-time':
          case '--proxy':
          case '-x':
          case '--interface':
          case '--resolve':
          case '--cacert':
          case '--capath':
          case '--cert':
          case '--key':
          case '--write-out':
          case '-w':
            warnings.add('已忽略选项 $option');
            valueFor(option);
            break;
          default:
            if (option.startsWith('--') && inlineValue != null) {
              warnings.add('已忽略选项 $option');
            } else if (RegExp(r'^-[A-Za-z]+$').hasMatch(option) &&
                option.length > 2) {
              // Combined short flags such as -Ls / -sSL.
              for (final flag in option.substring(1).split('')) {
                if (flag == 'd') {
                  hasBody = true;
                } else if (flag != 'L' &&
                    flag != 's' &&
                    flag != 'k' &&
                    flag != 'S') {
                  warnings.add('已忽略选项 -$flag');
                }
              }
            } else {
              warnings.add('已忽略未知选项 $option');
            }
            break;
        }
        index++;
        continue;
      }

      // Positional argument: URL.
      if (url == null) {
        final normalized = validateHttpUrl(token);
        if (normalized == null) {
          error ??= '仅支持 http/https 链接';
        } else {
          url = normalized;
        }
      } else {
        warnings.add('忽略多余的参数：$token');
      }
      index++;
    }

    if (method != null && method != 'GET') {
      error ??= '仅支持 GET 请求（检测到 -X $method）';
    }
    if (hasBody) {
      error ??= '不支持包含请求体的 cURL（-d/--data）';
    }
    if (url == null && error == null) {
      error = '未找到有效的 http/https 链接';
    }

    final cleanHeaders = sanitizeHeaders(rawHeaders);
    return CurlParseResult(
      url: url,
      headers: cleanHeaders,
      error: error,
      warnings: List<String>.unmodifiable(warnings),
    );
  }

  static String _trimDotsAndSpaces(String value) {
    var start = 0;
    var end = value.length;
    bool trimmable(int unit) =>
        unit == 0x20 || unit == 0x09 || unit == 0x2E; // space / tab / dot
    while (start < end && trimmable(value.codeUnitAt(start))) {
      start++;
    }
    while (end > start && trimmable(value.codeUnitAt(end - 1))) {
      end--;
    }
    return value.substring(start, end);
  }

  static String _safeFallback(String fallback) {
    final cleaned = fallback
        .trim()
        .replaceAll(_illegalFileChars, '_')
        .replaceAll(RegExp(r'^[.\s]+|[.\s]+$'), '');
    if (cleaned.isEmpty) return 'download';
    final runes = cleaned.runes.toList(growable: false);
    return runes.length <= maxFileNameLength
        ? cleaned
        : String.fromCharCodes(runes.take(maxFileNameLength));
  }

  /// 分类下载文件类型。
  static DownloadFileKind classifyDownloadFile(String fileName) {
    final name = fileName.trim().toLowerCase();
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return DownloadFileKind.other;
    final ext = name.substring(dot + 1);
    if (_apkExts.contains(ext)) return DownloadFileKind.apk;
    if (_archiveExts.contains(ext)) return DownloadFileKind.archive;
    if (_imageExts.contains(ext)) return DownloadFileKind.image;
    if (_videoExts.contains(ext)) return DownloadFileKind.video;
    if (_audioExts.contains(ext)) return DownloadFileKind.audio;
    if (_documentExts.contains(ext)) return DownloadFileKind.document;
    if (_textExts.contains(ext)) return DownloadFileKind.text;
    if (_codeExts.contains(ext)) return DownloadFileKind.code;
    if (_modelExts.contains(ext)) return DownloadFileKind.model;
    return DownloadFileKind.other;
  }
}

/// 文件类型中文标签。
String downloadFileKindLabel(DownloadFileKind kind) {
  switch (kind) {
    case DownloadFileKind.apk:
      return '安装包';
    case DownloadFileKind.archive:
      return '压缩包';
    case DownloadFileKind.image:
      return '图片';
    case DownloadFileKind.video:
      return '视频';
    case DownloadFileKind.audio:
      return '音频';
    case DownloadFileKind.document:
      return '文档';
    case DownloadFileKind.text:
      return '文本';
    case DownloadFileKind.code:
      return '代码';
    case DownloadFileKind.model:
      return '模型';
    case DownloadFileKind.other:
      return '文件';
  }
}

class _ShellTokenizeResult {
  final List<String> tokens;
  final String? error;

  const _ShellTokenizeResult(this.tokens, this.error);
}

_ShellTokenizeResult _tokenizeShell(String input) {
  final tokens = <String>[];
  final current = StringBuffer();
  var inToken = false;
  var inSingle = false;
  var inDouble = false;
  var i = 0;

  void flush() {
    if (inToken) {
      tokens.add(current.toString());
      current.clear();
      inToken = false;
    }
  }

  while (i < input.length) {
    final ch = input[i];
    if (inSingle) {
      if (ch == "'") {
        inSingle = false;
      } else {
        current.write(ch);
      }
      i++;
      continue;
    }
    if (inDouble) {
      if (ch == '"') {
        inDouble = false;
        i++;
        continue;
      }
      if (ch == '\\' && i + 1 < input.length) {
        final next = input[i + 1];
        if (next == '\n' || next == '\r') {
          // Shell line continuation inside double quotes.
          i += next == '\r' && i + 2 < input.length && input[i + 2] == '\n'
              ? 3
              : 2;
          continue;
        }
        if (next == '"' || next == '\\' || next == r'$' || next == '`') {
          current.write(next);
          i += 2;
          continue;
        }
      }
      current.write(ch);
      i++;
      continue;
    }

    if (ch == "'") {
      inToken = true;
      inSingle = true;
      i++;
      continue;
    }
    if (ch == '"') {
      inToken = true;
      inDouble = true;
      i++;
      continue;
    }
    if (ch == '\\') {
      if (i + 1 < input.length) {
        final next = input[i + 1];
        if (next == '\n') {
          i += 2;
          continue;
        }
        if (next == '\r') {
          i += (i + 2 < input.length && input[i + 2] == '\n') ? 3 : 2;
          continue;
        }
        inToken = true;
        current.write(next);
        i += 2;
        continue;
      }
      current.write(ch);
      inToken = true;
      i++;
      continue;
    }
    if (ch == '\r' || ch == '\n') {
      // Newlines separate commands/tokens only outside quotes.
      flush();
      i++;
      continue;
    }
    if (ch == ' ' || ch == '\t') {
      flush();
      i++;
      continue;
    }
    inToken = true;
    current.write(ch);
    i++;
  }
  if (inSingle || inDouble) {
    return const _ShellTokenizeResult(<String>[], '引号未闭合');
  }
  flush();
  return _ShellTokenizeResult(tokens, null);
}

const Set<String> _apkExts = <String>{
  'apk',
  'apks',
  'xapk',
  'apkm',
  'aab',
};

const Set<String> _archiveExts = <String>{
  'zip',
  'rar',
  '7z',
  'tar',
  'gz',
  'gzip',
  'tgz',
  'bz2',
  'xz',
  'zst',
  'lz4',
  'cab',
  'iso',
};

const Set<String> _imageExts = <String>{
  'jpg',
  'jpeg',
  'png',
  'gif',
  'webp',
  'bmp',
  'svg',
  'ico',
  'tif',
  'tiff',
  'heic',
  'avif',
};

const Set<String> _videoExts = <String>{
  'mp4',
  'mkv',
  'webm',
  'avi',
  'mov',
  'flv',
  'wmv',
  'm4v',
  'mpg',
  'mpeg',
  'ts',
  '3gp',
};

const Set<String> _audioExts = <String>{
  'mp3',
  'wav',
  'ogg',
  'flac',
  'm4a',
  'aac',
  'opus',
  'wma',
  'amr',
};

const Set<String> _documentExts = <String>{
  'pdf',
  'doc',
  'docx',
  'xls',
  'xlsx',
  'ppt',
  'pptx',
  'odt',
  'ods',
  'odp',
  'rtf',
  'epub',
  'mobi',
};

const Set<String> _textExts = <String>{
  'txt',
  'md',
  'markdown',
  'log',
  'csv',
  'tsv',
  'nfo',
  'srt',
  'vtt',
};

const Set<String> _codeExts = <String>{
  'dart',
  'js',
  'mjs',
  'cjs',
  'ts',
  'tsx',
  'jsx',
  'py',
  'java',
  'kt',
  'kts',
  'c',
  'cc',
  'cpp',
  'cxx',
  'h',
  'hpp',
  'cs',
  'go',
  'rs',
  'rb',
  'php',
  'swift',
  'm',
  'mm',
  'sh',
  'bash',
  'zsh',
  'fish',
  'json',
  'yaml',
  'yml',
  'xml',
  'html',
  'htm',
  'css',
  'scss',
  'less',
  'sql',
  'gradle',
  'toml',
  'ini',
  'conf',
  'properties',
  'vue',
  'svelte',
  'lua',
  'r',
  'pl',
  'proto',
};

const Set<String> _modelExts = <String>{
  'gguf',
  'ggml',
  'safetensors',
  'onnx',
  'pt',
  'pth',
  'ckpt',
  'tflite',
  'mlmodel',
  'h5',
  'pb',
};

// Top-level convenience wrappers (UI/tests may import either form).
String? extractFirstUrl(String text) => DownloadLinkUtils.extractFirstUrl(text);
String? validateHttpUrl(String input) => DownloadLinkUtils.validateHttpUrl(input);
String sanitizeFileName(String raw, {String fallback = 'download'}) =>
    DownloadLinkUtils.sanitizeFileName(raw, fallback: fallback);
String deriveFileNameFromUrl(String url, {String fallback = 'download'}) =>
    DownloadLinkUtils.deriveFileNameFromUrl(url, fallback: fallback);
bool isApkFileName(String name) => DownloadLinkUtils.isApkFileName(name);
String? normalizeSha256(String? input) =>
    DownloadLinkUtils.normalizeSha256(input);
bool isValidHeaderName(String name) =>
    DownloadLinkUtils.isValidHeaderName(name);
bool isValidHeaderValue(String value) =>
    DownloadLinkUtils.isValidHeaderValue(value);
bool isReservedHeaderName(String name) =>
    DownloadLinkUtils.isReservedHeaderName(name);
bool isSensitiveHeaderName(String name) =>
    DownloadLinkUtils.isSensitiveHeaderName(name);
Map<String, String> sanitizeHeaders(Map raw) =>
    DownloadLinkUtils.sanitizeHeaders(raw);
String manualDedupKey({required String url, required String destPath}) =>
    DownloadLinkUtils.manualDedupKey(url: url, destPath: destPath);
CurlParseResult? tryParseCurl(String input) =>
    DownloadLinkUtils.tryParseCurl(input);
DownloadFileKind classifyDownloadFile(String fileName) =>
    DownloadLinkUtils.classifyDownloadFile(fileName);
