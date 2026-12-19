/// 应用字体目录（系统默认 + 可在线下载的开源西文字体）。
///
/// 所有可下载字体均来自 Google Fonts 公开仓库；字体本身为西文字体，
/// 中文由平台系统字体自动回退显示。应用不内置任何字体二进制，字体由
/// [AppFontManager] 按需下载、校验并持久化到应用私有目录。
library;

/// 单个字体选项。
class AppFontOption {
  const AppFontOption({
    required this.id,
    required this.displayName,
    required this.family,
    required this.description,
    required this.licenseName,
    required this.licenseUrl,
    required this.downloadable,
    required this.url,
    required this.fileName,
    required this.sizeBytes,
    required this.sha256,
    required this.previewText,
  });

  /// 稳定字体 id：'system' | 'ubuntu' | 'jetbrains_mono' | 'roboto' | 'inter'。
  final String id;

  /// 展示名称。
  final String displayName;

  /// Flutter fontFamily；null 表示使用系统字体。
  final String? family;

  /// 风格/用途说明。
  final String description;

  /// 许可证名称。
  final String licenseName;

  /// 许可证原文链接；系统字体为 null。
  final String? licenseUrl;

  /// 是否需要/允许在线下载。
  final bool downloadable;

  /// 固定 HTTPS 下载地址。
  final String? url;

  /// 本地保存文件名。
  final String? fileName;

  /// 下载文件字节数（用于展示与完整性校验）。
  final int? sizeBytes;

  /// 下载文件 SHA-256（小写 hex，64 位）。
  final String? sha256;

  /// 预览文案（西文字体示例）。
  final String previewText;
}

/// 字体目录。
class AppFontCatalog {
  AppFontCatalog._();

  /// 系统默认字体 id。
  static const String systemFontId = 'system';

  static const AppFontOption _system = AppFontOption(
    id: systemFontId,
    displayName: '系统默认',
    family: null,
    description: '使用设备系统字体，无需下载，兼容性最佳',
    licenseName: '系统字体',
    licenseUrl: null,
    downloadable: false,
    url: null,
    fileName: null,
    sizeBytes: null,
    sha256: null,
    previewText: 'The quick brown fox jumps over the lazy dog 0123456789',
  );

  static const AppFontOption _ubuntu = AppFontOption(
    id: 'ubuntu',
    displayName: 'Ubuntu',
    family: 'Ubuntu',
    description: '经典开源西文字体，圆润现代；中文自动回退系统字体',
    licenseName: 'Ubuntu Font Licence 1.0',
    licenseUrl: 'https://raw.githubusercontent.com/google/fonts/main/ufl/ubuntu/LICENCE.txt',
    downloadable: true,
    url: 'https://raw.githubusercontent.com/google/fonts/main/ufl/ubuntu/Ubuntu-Regular.ttf',
    fileName: 'Ubuntu-Regular.ttf',
    sizeBytes: 351884,
    sha256: '3128df86a31805618436d0ae5651ba4285d0c9de0a39057d025f64ee33bceb64',
    previewText: 'Ubuntu — The quick brown fox jumps over the lazy dog 0123456789',
  );

  static const AppFontOption _jetBrainsMono = AppFontOption(
    id: 'jetbrains_mono',
    displayName: 'JetBrains Mono（IntelliJ IDEA 代码字体）',
    family: 'JetBrainsMono',
    description: 'JetBrains 开源等宽编程字体，适合代码、日志与终端；中文自动回退系统字体',
    licenseName: 'SIL OFL 1.1',
    licenseUrl: 'https://raw.githubusercontent.com/google/fonts/main/ofl/jetbrainsmono/OFL.txt',
    downloadable: true,
    url: 'https://raw.githubusercontent.com/google/fonts/main/ofl/jetbrainsmono/JetBrainsMono%5Bwght%5D.ttf',
    fileName: 'JetBrainsMono-Variable.ttf',
    sizeBytes: 187208,
    sha256: '48715a42ec242c21e9f02692891e147d022299a52e48d5e413e1a942193ffeda',
    previewText: 'const answer = 42; // The quick brown fox jumps over the lazy dog',
  );

  static const AppFontOption _roboto = AppFontOption(
    id: 'roboto',
    displayName: 'Roboto',
    family: 'Roboto',
    description: 'Android / Material 经典无衬线西文字体，界面清晰；中文自动回退系统字体',
    licenseName: 'SIL OFL 1.1',
    licenseUrl: 'https://raw.githubusercontent.com/google/fonts/main/ofl/roboto/OFL.txt',
    downloadable: true,
    url: 'https://raw.githubusercontent.com/google/fonts/main/ofl/roboto/Roboto%5Bwdth%2Cwght%5D.ttf',
    fileName: 'Roboto-Variable.ttf',
    sizeBytes: 488584,
    sha256: 'd7598e12c5dbef095ff8272cfc55da0250bd07fbdecbac8a530b9b277872a134',
    previewText: 'Roboto — The quick brown fox jumps over the lazy dog 0123456789',
  );

  static const AppFontOption _inter = AppFontOption(
    id: 'inter',
    displayName: 'Inter',
    family: 'Inter',
    description: '现代界面西文字体，字母与数字清晰易读；中文自动回退系统字体',
    licenseName: 'SIL OFL 1.1',
    licenseUrl: 'https://raw.githubusercontent.com/google/fonts/main/ofl/inter/OFL.txt',
    downloadable: true,
    url: 'https://raw.githubusercontent.com/google/fonts/main/ofl/inter/Inter%5Bopsz%2Cwght%5D.ttf',
    fileName: 'Inter-Variable.ttf',
    sizeBytes: 876576,
    sha256: '29160a80ff49ddcab2c97711247e08b1fab27a484a329ce8b813d820dc559031',
    previewText: 'Inter — The quick brown fox jumps over the lazy dog 0123456789',
  );

  /// 可选字体列表：系统默认 + 4 个可在线下载的开源西文字体。
  static const List<AppFontOption> options = <AppFontOption>[
    _system,
    _ubuntu,
    _jetBrainsMono,
    _roboto,
    _inter,
  ];

  /// 按 id 查找；未知/空 id 回退到系统默认。
  static AppFontOption byId(String? id) {
    final normalized = id?.trim();
    if (normalized != null && normalized.isNotEmpty) {
      for (final option in options) {
        if (option.id == normalized) return option;
      }
    }
    return _system;
  }

  /// 按 id 解析 Flutter fontFamily；系统默认/未知返回 null。
  static String? familyFor(String? id) {
    final option = byId(id);
    return option.id == systemFontId ? null : option.family;
  }
}
