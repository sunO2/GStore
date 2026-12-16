/// F-Droid 版本/更新选择语义（纯逻辑，便于单测）
///
/// 选择规则（与 F-Droid 客户端语义对齐）：
/// 1. 只考虑版本号 > 0 的版本；
/// 2. ABI 兼容性以 `manifest.nativecode` 为准（不是文件名猜测）：
///    - nativecode 为空 / `universal` / `noarch` → 通用，任何设备可装；
///    - 设备 ABI 未知时不误判为不兼容；
/// 3. SDK 兼容性只看 `minSdk <= deviceSdk`；`targetSdk` 仅作信息，不用于拒绝；
/// 4. 发布通道：`releaseChannels` 非空且不含 `stable` 视为测试/预览版，
///    默认不自动选择；调用方显式 `allowBeta: true` 才允许；
/// 5. 排序以 `versionCode` 为第一优先级（不按 `added` 时间决定"最新"），
///    同 versionCode 优先与设备 ABI 精确匹配的包，再做确定性排序；
/// 6. 推荐版本：优先 `suggestedVersionCode`（需同时满足 ABI/SDK/通道），
///    否则取满足条件的最高 versionCode 版本；都不满足返回 null。
library;

import 'dart:convert';

import 'package:gstore/core/fdroid/FdroidRepoModels.dart';

/// 版本选择结果
class FdroidVersionSelection {
  const FdroidVersionSelection({
    required this.recommended,
    required this.all,
    required this.compatible,
    this.suggestedVersionCode,
  });

  /// 推荐/自动更新使用的版本；无兼容稳定版本时为 null
  final FdroidAppVersion? recommended;

  /// 全部已解析并按版本语义排序的版本
  final List<FdroidAppVersion> all;

  /// 满足设备 ABI/SDK 兼容性的版本（未过滤发布通道）
  final List<FdroidAppVersion> compatible;

  /// 从 metadata 或调用方解析出的建议版本号
  final int? suggestedVersionCode;
}

abstract final class FdroidVersionSelector {
  FdroidVersionSelector._();

  /// 选择当前设备的推荐版本。
  ///
  /// [versions] 支持：原始 versions JSON 字符串、解码后的 Map/List、
  /// 或已解析的 `List<FdroidAppVersion>`。
  /// [metadata] 支持 metadata JSON 字符串或 Map（读取 suggestedVersionCode /
  /// currentVersionCode），也可通过 [suggestedVersionCode] 显式传入。
  static FdroidVersionSelection select({
    required Object? versions,
    Object? metadata,
    int? suggestedVersionCode,
    String? deviceAbi,
    int? deviceSdk,
    bool allowBeta = false,
  }) {
    final all = _coerceAndSort(versions, deviceAbi);
    final compatible = <FdroidAppVersion>[
      for (final v in all)
        if (v.versionCode > 0 &&
            isCompatible(v, deviceAbi: deviceAbi, deviceSdk: deviceSdk))
          v,
    ];

    final suggested =
        suggestedVersionCode ?? extractSuggestedVersionCode(metadata);
    final allowed = compatible
        .where((v) => allowBeta || isStableChannel(v))
        .toList();

    FdroidAppVersion? recommended;
    if (suggested != null && suggested > 0) {
      for (final v in allowed) {
        if (v.versionCode == suggested) {
          recommended = v;
          break;
        }
      }
    }
    if (recommended == null && allowed.isNotEmpty) {
      recommended = allowed.first;
    }

    return FdroidVersionSelection(
      recommended: recommended,
      all: all,
      compatible: compatible,
      suggestedVersionCode: suggested,
    );
  }

  /// 解析并排序版本（versionCode 降序优先；同 versionCode 按 ABI 匹配度）
  static List<FdroidAppVersion> parseAndSort(
    Object? versions, {
    String? deviceAbi,
  }) => _coerceAndSort(versions, deviceAbi);

  /// 从 metadata（JSON 字符串 / Map）读取建议版本号
  static int? extractSuggestedVersionCode(Object? metadata) {
    if (metadata == null) return null;
    if (metadata is num) {
      final v = metadata.toInt();
      return v > 0 ? v : null;
    }
    if (metadata is String) {
      final s = metadata.trim();
      if (s.isEmpty) return null;
      try {
        final decoded = jsonDecode(s);
        if (decoded is Map) return extractSuggestedVersionCode(decoded);
        if (decoded is String || decoded is num) {
          return _asPositiveInt(decoded);
        }
      } catch (_) {
        return _asPositiveInt(s);
      }
      return null;
    }
    if (metadata is Map) {
      for (final key in const ['suggestedVersionCode', 'currentVersionCode']) {
        final parsed = _asPositiveInt(metadata[key]);
        if (parsed != null) return parsed;
      }
      // 兼容传入整个 appData（metadata 嵌在 metadata 字段里）
      final nested = metadata['metadata'];
      if (nested is String || nested is Map) {
        final parsed = extractSuggestedVersionCode(nested);
        if (parsed != null) return parsed;
      }
    }
    return null;
  }

  /// ABI 兼容判断：基于 manifest.nativecode（空视为通用）
  static bool supportsAbi(FdroidAppVersion version, String? deviceAbi) {
    final native = version.nativecode
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (native.isEmpty) return true;
    final device = _normalizeAbi(deviceAbi);
    if (device == null) return true;

    for (final raw in native) {
      final code = _normalizeAbi(raw);
      if (code == null) continue;
      if (code == 'universal' ||
          code == 'all' ||
          code == 'any' ||
          code == 'noarch') {
        return true;
      }
      if (code == device) return true;
    }
    return false;
  }

  /// SDK 兼容判断：只看 minSdk；targetSdk 不参与拒绝
  static bool supportsSdk(FdroidAppVersion version, int? deviceSdk) {
    if (version.minSdk <= 0 || deviceSdk == null) return true;
    return version.minSdk <= deviceSdk;
  }

  static bool isCompatible(
    FdroidAppVersion version, {
    String? deviceAbi,
    int? deviceSdk,
  }) => supportsAbi(version, deviceAbi) && supportsSdk(version, deviceSdk);

  /// 稳定通道判断：releaseChannels 为空或不含非稳定标记视为稳定。
  /// 只要显式声明了 stable 也视为稳定（如 ["stable", "beta"]）。
  static bool isStableChannel(FdroidAppVersion version) {
    if (version.releaseChannels.isEmpty) return true;
    for (final channel in version.releaseChannels) {
      if (channel.trim().toLowerCase() == 'stable') return true;
    }
    return false;
  }

  static List<FdroidAppVersion> _coerceAndSort(
    Object? versions,
    String? deviceAbi,
  ) {
    final out = <FdroidAppVersion>[];
    void addRaw(Object? raw, {int? fallbackCode}) {
      if (raw is FdroidAppVersion) {
        out.add(raw);
        return;
      }
      if (raw is Map) {
        final parsed = FdroidAppVersion.fromJson(
          raw,
          fallbackCode: fallbackCode,
        );
        if (parsed != null) out.add(parsed);
      }
    }

    if (versions is String) {
      final s = versions.trim();
      if (s.isNotEmpty) {
        try {
          addRawList(jsonDecode(s), addRaw);
        } catch (_) {
          // 非法 JSON → 空选择
        }
      }
    } else if (versions is Map) {
      versions.forEach((key, raw) {
        addRaw(raw, fallbackCode: int.tryParse(key.toString()));
      });
    } else if (versions is Iterable) {
      addRawList(versions, addRaw);
    }

    out.sort((a, b) => compareVersions(a, b, deviceAbi: deviceAbi));
    return out;
  }

  static void addRawList(
    Object? decoded,
    void Function(Object? raw, {int? fallbackCode}) addRaw,
  ) {
    if (decoded is Map) {
      decoded.forEach((key, raw) {
        addRaw(raw, fallbackCode: int.tryParse(key.toString()));
      });
    } else if (decoded is Iterable) {
      for (final raw in decoded) {
        addRaw(raw);
      }
    }
  }

  /// 版本排序：versionCode 降序优先；同 versionCode 按 ABI 匹配度、文件名排序。
  /// 不使用 `added` 时间作为"最新"判断，避免旧包晚入库/测试包时间更新导致误选。
  static int compareVersions(
    FdroidAppVersion a,
    FdroidAppVersion b, {
    String? deviceAbi,
  }) {
    final byCode = b.versionCode.compareTo(a.versionCode);
    if (byCode != 0) return byCode;
    final byAbi = _abiMatchScore(
      b,
      deviceAbi,
    ).compareTo(_abiMatchScore(a, deviceAbi));
    if (byAbi != 0) return byAbi;
    return a.apkName.compareTo(b.apkName);
  }

  static int _abiMatchScore(FdroidAppVersion v, String? deviceAbi) {
    final device = _normalizeAbi(deviceAbi);
    if (device == null) return 0;
    final native = v.nativecode
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (native.isEmpty) return 1; // 通用包
    for (final raw in native) {
      final code = _normalizeAbi(raw);
      if (code == device) return 2; // 精确匹配优先
      if (code == 'universal' ||
          code == 'all' ||
          code == 'any' ||
          code == 'noarch') {
        return 1;
      }
    }
    return 0;
  }

  static String? _normalizeAbi(String? abi) {
    if (abi == null) return null;
    final s = abi.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (s == 'universal' || s == 'all' || s == 'any' || s == 'noarch') {
      return s == 'noarch' ? 'noarch' : s;
    }
    if (s.contains('arm64') || s == 'aarch64') return 'arm64-v8a';
    if (s.contains('armeabi-v7a') || s == 'arm32' || s == 'armv7l') {
      return 'armeabi-v7a';
    }
    if (s.contains('x86_64') || s == 'amd64') return 'x86_64';
    if (s == 'x86' || s == 'i386' || s == 'i686') return 'x86';
    return s;
  }

  static int? _asPositiveInt(Object? v) {
    int? parsed;
    if (v is int) {
      parsed = v;
    } else if (v is num) {
      parsed = v.toInt();
    } else if (v is String) {
      parsed = int.tryParse(v.trim());
    }
    if (parsed == null || parsed <= 0) return null;
    return parsed;
  }
}
