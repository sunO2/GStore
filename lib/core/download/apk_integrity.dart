/// APK 完整性与签名指纹归一化工具。
///
/// SHA-256 文件哈希与签名证书指纹都按「64 位十六进制小写」比较：
/// - 文件哈希：允许 `sha256:` / `sha-256:` 前缀、首尾空白、大小写差异；
/// - 签名指纹：额外允许冒号/空白/连字符分隔（Android / F-Droid 常见格式）。
/// 非法值返回 null（调用方按「忽略并记录」处理，不阻断无概览数据的渠道）。
library;

final RegExp _sha256HexPattern = RegExp(r'^[0-9a-f]{64}$');

/// 归一化 APK 文件 SHA-256（64 位小写 hex）；非法返回 null。
String? normalizeApkSha256Hex(String? raw) {
  if (raw == null) return null;
  var value = raw.trim();
  if (value.isEmpty) return null;
  final lower = value.toLowerCase();
  if (lower.startsWith('sha256:')) {
    value = value.substring('sha256:'.length);
  } else if (lower.startsWith('sha-256:')) {
    value = value.substring('sha-256:'.length);
  }
  value = value.trim().toLowerCase();
  if (!_sha256HexPattern.hasMatch(value)) return null;
  return value;
}

/// 归一化 APK 签名证书 SHA-256 指纹（64 位小写 hex）；非法返回 null。
///
/// 接受 `AA:BB:...`、`aa bb ...`、`sha256:...` 等常见写法。
String? normalizeApkSignerSha256Hex(String? raw) {
  if (raw == null) return null;
  var value = raw.trim().toLowerCase();
  if (value.isEmpty) return null;
  if (value.startsWith('sha256:')) {
    value = value.substring('sha256:'.length);
  } else if (value.startsWith('sha-256:')) {
    value = value.substring('sha-256:'.length);
  }
  value = value.replaceAll(RegExp(r'[:\s-]'), '').toLowerCase();
  if (!_sha256HexPattern.hasMatch(value)) return null;
  return value;
}
