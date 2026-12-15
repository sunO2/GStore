/// `.tar.gz` 备份归档的解码与边界校验（WS-C P2.2）。
///
/// 纯函数/无状态实现，便于独立测试；所有限制由调用方传入，[BackupService]
/// 保留 `@visibleForTesting` 的 `debugMax*` 字段以兼容现有测试接缝。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

import 'backup_exception.dart';

/// 解压后的备份归档内容。
typedef ExtractedBackupArchive = ({
  String jsonString,
  Map<String, dynamic>? configData,
  Map<String, List<int>> channelZipEntries,
  Map<String, List<int>> userScriptEntries,
});

/// 备份归档导入边界默认值。
class BackupArchiveLimits {
  const BackupArchiveLimits({
    required this.maxCompressedBytes,
    required this.maxDecompressedBytes,
    required this.maxTarEntries,
    required this.maxEntryBytes,
    required this.maxAppsJsonBytes,
    required this.maxAppConfigJsonBytes,
    required this.maxChannelZipEntryBytes,
    required this.maxUserScriptEntryBytes,
  });

  final int maxCompressedBytes;
  final int maxDecompressedBytes;
  final int maxTarEntries;
  final int maxEntryBytes;
  final int maxAppsJsonBytes;
  final int maxAppConfigJsonBytes;
  final int maxChannelZipEntryBytes;
  final int maxUserScriptEntryBytes;
}

/// 归档编解码与大小/条目边界校验。
class BackupArchiveCodec {
  const BackupArchiveCodec._();

  /// Decodes and validates a `.tar.gz` backup archive under strict size/count
  /// limits before any content is parsed or restored.
  ///
  /// 超限统一抛出带明确原因的 [BackupException]，避免 gzip/tar bomb 耗尽内存。
  static ExtractedBackupArchive extract(
    Uint8List bytes,
    BackupArchiveLimits limits,
  ) {
    if (bytes.length > limits.maxCompressedBytes) {
      throw BackupException(
        '备份压缩体积超过上限（${bytes.length} bytes > '
        '${limits.maxCompressedBytes} bytes）',
      );
    }
    if (bytes.isEmpty) {
      throw BackupException('备份文件为空');
    }

    final decompressedBytes = decodeGzipLimited(bytes, limits);
    debugPrint(
      'BackupService: Gzip 解压完成，大小: ${decompressedBytes.length} bytes',
    );

    // 在 TarDecoder 真正创建 ArchiveFile 之前先扫描 tar header，拒绝条目数超限。
    preflightTar(decompressedBytes, limits);
    final archive = TarDecoder().decodeBytes(decompressedBytes);
    if (archive.files.length > limits.maxTarEntries) {
      throw BackupException(
        '备份归档条目数超过上限（${archive.files.length} > '
        '${limits.maxTarEntries}）',
      );
    }
    debugPrint('BackupService: Tar 解包完成，包含 ${archive.files.length} 个文件');

    var jsonString = '';
    Map<String, dynamic>? configData;
    final channelZipEntries = <String, List<int>>{};
    final userScriptEntries = <String, List<int>>{};

    for (final archiveFile in archive.files) {
      final name = archiveFile.name;
      if (archiveFile.size > limits.maxEntryBytes) {
        throw BackupException(
          '备份条目 $name 超过单项大小上限（${archiveFile.size} bytes）',
        );
      }
      if (name == 'apps.json') {
        final fileBytes = readEntryBytes(
          archiveFile,
          limits.maxAppsJsonBytes,
          'apps.json',
        );
        jsonString = utf8.decode(fileBytes);
        debugPrint('BackupService: apps.json 已加载');
      } else if (name == 'app_config.json') {
        final fileBytes = readEntryBytes(
          archiveFile,
          limits.maxAppConfigJsonBytes,
          'app_config.json',
        );
        final decoded = jsonDecode(utf8.decode(fileBytes));
        if (decoded is! Map) {
          throw BackupException('app_config.json 格式无效');
        }
        configData = Map<String, dynamic>.from(decoded);
        debugPrint('BackupService: app_config.json 已加载，包含 ${configData.length} 项配置');
      } else if (name.startsWith('channels/')) {
        // JS 脚本渠道 zip 包：暂存，数据导入完成后写回渠道包目录
        final fileBytes = readEntryBytes(
          archiveFile,
          limits.maxChannelZipEntryBytes,
          name,
        );
        channelZipEntries[name] = fileBytes;
        debugPrint('BackupService: 捕获渠道包条目 $name (${fileBytes.length} bytes)');
      } else if (name.startsWith('userscripts/')) {
        // 用户脚本文件库：暂存，应用数据恢复成功后写入脚本库。
        final fileBytes = readEntryBytes(
          archiveFile,
          limits.maxUserScriptEntryBytes,
          name,
        );
        userScriptEntries[name] = fileBytes;
        debugPrint(
          'BackupService: 捕获用户脚本条目 $name (${fileBytes.length} bytes)',
        );
      }
    }

    return (
      jsonString: jsonString,
      configData: configData,
      channelZipEntries: channelZipEntries,
      userScriptEntries: userScriptEntries,
    );
  }

  /// Streaming gzip decode with an output byte cap (avoids allocating the
  /// whole decompressed payload before checking the bomb limit).
  static Uint8List decodeGzipLimited(
    Uint8List bytes,
    BackupArchiveLimits limits,
  ) {
    final filter = RawZLibFilter.inflateFilter(gzip: true);
    final builder = BytesBuilder(copy: false);
    var total = 0;

    void drain({bool flush = false, bool end = false}) {
      while (true) {
        final chunk = filter.processed(flush: flush, end: end);
        if (chunk == null) break;
        total += chunk.length;
        if (total > limits.maxDecompressedBytes) {
          throw BackupException(
            '备份解压后体积超过上限（> ${limits.maxDecompressedBytes} bytes）',
          );
        }
        builder.add(chunk);
      }
    }

    const inputChunkSize = 64 * 1024;
    for (var offset = 0; offset < bytes.length; offset += inputChunkSize) {
      final end = offset + inputChunkSize < bytes.length
          ? offset + inputChunkSize
          : bytes.length;
      filter.process(bytes, offset, end);
      drain(flush: false);
    }
    drain(flush: true, end: true);
    return builder.takeBytes();
  }

  /// Lightweight tar header scan to reject too many entries before
  /// `TarDecoder` stores file contents in memory.
  static void preflightTar(Uint8List data, BackupArchiveLimits limits) {
    var offset = 0;
    var entries = 0;
    while (offset + 512 <= data.length) {
      var allZero = true;
      for (var i = offset; i < offset + 512; i++) {
        if (data[i] != 0) {
          allZero = false;
          break;
        }
      }
      if (allZero) break;

      entries++;
      if (entries > limits.maxTarEntries) {
        throw BackupException(
          '备份归档条目数超过上限（> ${limits.maxTarEntries}）',
        );
      }

      final size = parseTarOctal(data, offset + 124, 12);
      if (size < 0) {
        throw BackupException('备份归档 tar header 大小字段非法');
      }
      final contentBlocks = (size + 511) ~/ 512;
      final nextOffset = offset + 512 + contentBlocks * 512;
      if (nextOffset > data.length) {
        // 截断的 tar 交给后续 TarDecoder 处理（保持原有异常语义）。
        break;
      }
      offset = nextOffset;
    }
  }

  static int parseTarOctal(Uint8List data, int start, int length) {
    var index = start;
    final end = start + length;
    while (index < end && data[index] == 0x20) {
      index++;
    }
    final digits = StringBuffer();
    while (index < end) {
      final byte = data[index];
      if (byte == 0 || byte == 0x20) break;
      if (byte < 0x30 || byte > 0x37) return -1;
      digits.writeCharCode(byte);
      index++;
    }
    final raw = digits.toString();
    if (raw.isEmpty) return 0;
    return int.tryParse(raw, radix: 8) ?? -1;
  }

  static Uint8List readEntryBytes(
    ArchiveFile archiveFile,
    int maxBytes,
    String label,
  ) {
    if (archiveFile.size > maxBytes) {
      throw BackupException(
        '备份条目 $label 超过单项大小上限（${archiveFile.size} bytes > '
        '$maxBytes bytes）',
      );
    }
    final content = archiveFile.content;
    final bytes = content is Uint8List
        ? content
        : Uint8List.fromList(content as List<int>);
    if (bytes.length > maxBytes) {
      throw BackupException(
        '备份条目 $label 超过单项大小上限（${bytes.length} bytes > '
        '$maxBytes bytes）',
      );
    }
    return bytes;
  }
}
