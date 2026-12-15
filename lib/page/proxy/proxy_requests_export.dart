/// 请求记录导出/另存的系统 IO 辅助。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// 生产默认另存：系统保存对话框（与日志 / 备份导出同机制）。
Future<String?> defaultProxyRequestsSaveFile({
  required String fileName,
  required Uint8List bytes,
  required List<String> allowedExtensions,
}) async {
  final uri = await FilePicker.saveFile(
    dialogTitle: '保存请求记录',
    fileName: fileName,
    bytes: bytes,
  );
  return uri?.toString();
}

/// 生产默认读取：读 Rust 侧生成的导出文件字节。
Future<Uint8List> defaultProxyRequestsReadFile(String path) =>
    File(path).readAsBytes();
