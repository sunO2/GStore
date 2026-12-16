/// 统一的应用详情数据模型
/// 用于不同渠道的应用详情页面展示
library;

import 'package:gstore/core/channel/model/ChannelType.dart';
import 'package:gstore/core/download/apk_integrity.dart';
import 'package:gstore/core/model/StatTag.dart';

/// 单个动态展示标签（跨渠道统一模型）。
///
/// 与 Rust `Label` / FRB `ChannelLabel` 同构：`key` 为稳定标识，`label` 为展示名，
/// `value` 为展示值，`icon` 为可选 Material 图标名。模型层只做**逐字段透传**：
/// 空 `labels` 保持为空，绝不合成、猜测或补齐任何标签。
class AppLabel {
  /// 稳定标识（渠道内唯一，如 'version' / 'downloads'）。
  final String key;

  /// 展示名（如 '版本' / '下载量'）。
  final String label;

  /// 展示值（如 '1.2.3' / '1.2万'）。
  final String value;

  /// 可选 Material 图标名（如 'tag'），null → UI 默认图标。
  final String? icon;

  const AppLabel({
    required this.key,
    required this.label,
    required this.value,
    this.icon,
  });

  /// 序列化（round-trip / 持久化用）；`icon` 为 null 时省略。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'key': key,
        'label': label,
        'value': value,
        if (icon != null) 'icon': icon,
      };

  @override
  String toString() =>
      'AppLabel{key: $key, label: $label, value: $value, icon: $icon}';
}

/// 详情页可展示的区块类型
enum DetailSection {
  /// 版本信息
  version,

  /// 统计数据（GitHub: stars/forks, vivo: 下载量/评分）
  statistics,

  /// 应用截图（vivo等应用商店）
  screenshots,

  /// README/详情文本（GitHub: README.md, vivo: 应用介绍）
  readme,

  /// 下载链接列表
  downloads,

  /// 评分信息（应用商店）
  rating,

  /// 开发者信息
  developer,

  /// 更新日志
  changelog,

  /// 权限说明
  permissions,
}

/// 下载项扩展标签（脚本渠道传入，带可选图标名）
class DownloadTag {
  /// 标签文本
  final String text;

  /// Material 图标名（如 'build'/'cloud'），null → UI 默认
  final String? iconName;

  const DownloadTag({required this.text, this.iconName});
}

/// 下载信息
class DownloadInfo {
  /// 下载链接
  final String url;

  /// 文件名
  final String name;

  /// 文件大小（字节）
  final int? size;

  /// 下载次数
  final int? downloadCount;

  /// 版本号/标签
  final String? version;

  /// 版本代码（数字）
  final int? versionCode;

  /// 发布时间
  final DateTime? publishedAt;

  /// 平台标识（如：android, universal, arm64-v8a）
  final String? platform;

  /// 文件哈希值
  final String? hash;

  /// 哈希类型（如：sha256, md5）
  final String? hashType;

  /// 期望的 APK 文件 SHA-256（可选；未显式提供时可回退 [hash]/[hashType]）
  final String? expectedSha256;

  /// 期望的 APK 签名证书 SHA-256 指纹（可选；无期望时跳过安装前签名校验）
  final String? expectedSignerSha256;

  /// 是否可下载（脚本渠道可标记不可下载，如未配置凭证/认证失败；默认 true）
  final bool downloadable;

  /// 不可下载原因提示（脚本渠道提供，如"需在渠道环境变量配置 PINGAN_USER/PINGAN_PASS 后下载"）
  final String? note;

  /// 扩展标签映射（key=唯一标识，value=标签；支持 icon+text）
  final Map<String, DownloadTag>? extra;

  DownloadInfo({
    required this.url,
    required this.name,
    this.size,
    this.downloadCount,
    this.version,
    this.versionCode,
    this.publishedAt,
    this.platform,
    this.hash,
    this.hashType,
    this.expectedSha256,
    this.expectedSignerSha256,
    this.downloadable = true,
    this.note,
    this.extra,
  });

  /// 归一化后的期望文件 SHA-256：优先 [expectedSha256]，未提供/非法时在
  /// [hashType] 为空或 `sha256` 的前提下回退 [hash]。非法/非 sha256 返回 null。
  String? get resolvedExpectedSha256 {
    final explicit = normalizeApkSha256Hex(expectedSha256);
    if (explicit != null) return explicit;
    final type = (hashType ?? '').trim().toLowerCase();
    if (type.isNotEmpty && type != 'sha256' && type != 'sha-256') {
      return null;
    }
    return normalizeApkSha256Hex(hash);
  }

  /// 归一化后的期望签名证书 SHA-256 指纹；未提供或非法返回 null。
  String? get resolvedExpectedSignerSha256 =>
      normalizeApkSignerSha256Hex(expectedSignerSha256);

  /// 更新时间文本（读取 extra['updateTime'] 标签，非空才返回）
  String? get updateTimeText {
    final text = extra?['updateTime']?.text ?? '';
    return text.isEmpty ? null : text;
  }

  /// 格式化文件大小
  String get formattedSize {
    if (size == null) return '';
    final bytes = size!;
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

// ==================== 公共格式化工具函数 ====================

/// 格式化文件大小（字节 → 可读文本，与 DownloadInfo.formattedSize 逻辑一致）
String formatFileSize(int? bytes) {
  if (bytes == null) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

/// 格式化计数（千分位 → 万/亿 中文缩写，用于中文商店渠道）
String formatFileCount(int? count) {
  if (count == null || count <= 0) return '';
  if (count >= 100000000) {
    return '${(count / 100000000).toStringAsFixed(1)}亿';
  } else if (count >= 10000) {
    return '${(count / 10000).toStringAsFixed(1)}万';
  }
  return '$count';
}

/// 应用截图信息
class ScreenshotInfo {
  /// 图片URL
  final String url;

  /// 描述文字
  final String? description;

  ScreenshotInfo({
    required this.url,
    this.description,
  });
}

/// 统计数据信息
class StatisticsInfo {
  /// GitHub: stars 数量
  final int? stars;

  /// GitHub: forks 数量
  final int? forks;

  /// GitHub: watchers 数量
  final int? watchers;

  /// 应用商店: 下载量
  final int? downloads;

  /// 应用商店: 评分 (0-5)
  final double? rating;

  /// 应用商店: 评分人数
  final int? ratingCount;

  /// 应用商店: 收藏数
  final int? favorites;

  StatisticsInfo({
    this.stars,
    this.forks,
    this.watchers,
    this.downloads,
    this.rating,
    this.ratingCount,
    this.favorites,
  });

  /// 是否为空
  bool get isEmpty =>
      stars == null &&
      forks == null &&
      watchers == null &&
      downloads == null &&
      rating == null &&
      ratingCount == null &&
      favorites == null;

  /// 构建统计标签列表
  /// 根据当前统计数据生成用于UI展示的标签
  List<StatTag> buildStatTags() {
    final tags = <StatTag>[];

    // GitHub 统计数据
    if (stars != null && stars! > 0) {
      tags.add(StatTag.stars(stars!));
    }
    if (watchers != null && watchers! > 0) {
      tags.add(StatTag.watchers(watchers!));
    }
    if (forks != null && forks! > 0) {
      tags.add(StatTag.forks(forks!));
    }

    // 应用商店统计数据
    if (downloads != null && downloads! > 0) {
      tags.add(StatTag.downloads(downloads!));
    }
    if (rating != null && rating! > 0) {
      tags.add(StatTag.rating(rating!, ratingCount));
    }
    if (favorites != null && favorites! > 0) {
      tags.add(StatTag.favorites(favorites!));
    }

    return tags;
  }
}

/// 统一的应用详情信息
class AppDetailInfo {
  /// 应用ID
  final String appId;

  /// 应用名称
  final String name;

  /// 应用图标URL
  final String icon;

  /// 简短描述
  final String description;

  /// 版本号
  final String? version;

  /// 开发者/作者
  final String? developer;

  /// 应用包名
  final String? packageName;

  /// 项目主页URL
  final String? projectUrl;

  /// 来源渠道
  final ChannelType channel;

  /// 可展示的区块列表
  final List<DetailSection> sections;

  /// 下载信息列表
  final List<DownloadInfo> downloads;

  /// 渠道特有扩展信息
  final Map<String, dynamic> extra;

  /// 动态展示标签（来自渠道 typed DTO 的 `labels`；空即空，不合成）。
  final List<AppLabel> labels;

  AppDetailInfo({
    required this.appId,
    required this.name,
    required this.icon,
    required this.description,
    required this.channel,
    required this.sections,
    this.version,
    this.developer,
    this.packageName,
    this.projectUrl,
    List<DownloadInfo>? downloads,
    Map<String, dynamic>? extra,
    List<AppLabel>? labels,
  })  : downloads = downloads ?? [],
        extra = extra ?? {},
        labels = labels ?? const [];

  /// 从extra获取统计数据
  StatisticsInfo? get statistics {
    if (extra['statistics'] is StatisticsInfo) {
      return extra['statistics'] as StatisticsInfo;
    }
    // 兼容旧格式，从extra中构建StatisticsInfo
    if (extra['stars'] != null ||
        extra['forks'] != null ||
        extra['downloads'] != null ||
        extra['rating'] != null) {
      return StatisticsInfo(
        stars: extra['stars'],
        forks: extra['forks'],
        watchers: extra['watchers'],
        downloads: extra['downloads'],
        rating: extra['rating']?.toDouble(),
        ratingCount: extra['ratingCount'],
        favorites: extra['favorites'],
      );
    }
    return null;
  }

  /// 从extra获取截图列表
  List<ScreenshotInfo>? get screenshots {
    if (extra['screenshots'] is List) {
      final list = extra['screenshots'] as List;
      return list.map((e) {
        if (e is ScreenshotInfo) return e;
        if (e is String) return ScreenshotInfo(url: e);
        if (e is Map) {
          return ScreenshotInfo(
            url: e['url']?.toString() ?? '',
            description: e['description']?.toString(),
          );
        }
        return ScreenshotInfo(url: e.toString());
      }).toList();
    }
    return null;
  }

  /// 从extra获取README/详情文本
  String? get readme {
    return extra['readme']?.toString();
  }

  /// 从extra获取更新日志
  String? get changelog {
    return extra['changelog']?.toString();
  }

  /// 从extra获取权限列表
  List<String>? get permissions {
    if (extra['permissions'] is List) {
      return (extra['permissions'] as List).map((e) => e.toString()).toList();
    }
    return null;
  }

  /// 是否为空（用于检查数据是否有效）
  bool get isValid => appId.isNotEmpty && name.isNotEmpty;

  /// 复制并修改部分字段
  AppDetailInfo copyWith({
    String? appId,
    String? name,
    String? icon,
    String? description,
    ChannelType? channel,
    List<DetailSection>? sections,
    String? version,
    String? developer,
    String? packageName,
    String? projectUrl,
    List<DownloadInfo>? downloads,
    Map<String, dynamic>? extra,
    List<AppLabel>? labels,
  }) {
    return AppDetailInfo(
      appId: appId ?? this.appId,
      name: name ?? this.name,
      icon: icon ?? this.icon,
      description: description ?? this.description,
      channel: channel ?? this.channel,
      sections: sections ?? this.sections,
      version: version ?? this.version,
      developer: developer ?? this.developer,
      packageName: packageName ?? this.packageName,
      projectUrl: projectUrl ?? this.projectUrl,
      downloads: downloads ?? this.downloads,
      extra: extra ?? Map.from(this.extra),
      labels: labels ?? this.labels,
    );
  }

  @override
  String toString() {
    return 'AppDetailInfo{appId: $appId, name: $name, version: $version, channel: $channel, sections: $sections}';
  }
}
