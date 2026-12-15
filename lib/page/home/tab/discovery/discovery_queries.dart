import 'package:gstore/core/model/AppSummary.dart';

import 'state.dart';

/// 发现页查询辅助：纯函数封装关键词匹配、显示模式过滤与搜索结果排序打分。
///
/// 保持与 [DiscoveryNotifier] 既有行为逐字节一致：应用名/描述包含匹配
/// （大小写不敏感）、显示模式三态过滤、渠道内顺序不变。

/// 应用是否匹配搜索关键词（名称为空时返回 true，调用方通常已判空）。
bool discoveryAppMatchesKeyword(AppSummary app, String keyword) {
  if (keyword.isEmpty) return true;
  return _discoveryAppMatchesLowerKeyword(app, keyword.toLowerCase());
}

/// 内部匹配辅助：调用方已把关键词转成小写，避免逐应用重复 lower。
bool _discoveryAppMatchesLowerKeyword(AppSummary app, String lowerKeyword) {
  if (lowerKeyword.isEmpty) return true;
  return app.name.toLowerCase().contains(lowerKeyword) ||
      app.des.toLowerCase().contains(lowerKeyword);
}

/// 应用在指定显示模式下的可见性。
bool discoveryAppVisibleInMode(DisplayMode mode, bool isAdded) {
  switch (mode) {
    case DisplayMode.added:
      return isAdded;
    case DisplayMode.notAdded:
      return !isAdded;
    case DisplayMode.all:
      return true;
  }
}

/// 计算响应式 Grid 列数。
int calculateDiscoveryCrossAxisCount(double width) {
  if (width < 600) return 3; // 手机竖屏
  if (width < 900) return 5; // 手机横屏
  return 7; // 平板
}

/// 扁平化显示列表：按 [codes] 顺序拼接各渠道应用，并应用显示模式/搜索筛选。
///
/// 返回 `(AppSummary, 渠道 code)` 对，保持每个应用对应的渠道信息。
List<(AppSummary, String)> buildDiscoveryDisplayApps({
  required List<String> codes,
  required Map<String, List<AppSummary>> channelApps,
  required DisplayMode displayMode,
  required String searchKeyword,
  required bool Function(String code, String appId) isAdded,
}) {
  final result = <(AppSummary, String)>[];
  final lowerKeyword =
      searchKeyword.isEmpty ? '' : searchKeyword.toLowerCase();

  for (final code in codes) {
    final apps = channelApps[code] ?? const <AppSummary>[];
    for (final app in apps) {
      if (!discoveryAppVisibleInMode(displayMode, isAdded(code, app.appId))) {
        continue;
      }
      if (!_discoveryAppMatchesLowerKeyword(app, lowerKeyword)) {
        continue;
      }
      result.add((app, code));
    }
  }

  return result;
}

/// 按渠道筛选/搜索/显示模式生成 `渠道 code -> 应用列表` 映射。
///
/// 仅保留过滤后非空的渠道；渠道遍历顺序沿用 [channelApps] 的插入顺序。
Map<String, List<AppSummary>> buildDiscoveryFilteredApps({
  required Map<String, List<AppSummary>> channelApps,
  required String? selectedChannel,
  required DisplayMode displayMode,
  required String searchKeyword,
  required bool Function(String code, String appId) isAdded,
}) {
  final result = <String, List<AppSummary>>{};
  final lowerKeyword =
      searchKeyword.isEmpty ? '' : searchKeyword.toLowerCase();

  channelApps.forEach((code, apps) {
    // 渠道筛选
    if (selectedChannel != null && selectedChannel != code) {
      return;
    }

    // 搜索和显示模式筛选
    final filteredApps = apps.where((app) {
      if (!_discoveryAppMatchesLowerKeyword(app, lowerKeyword)) {
        return false;
      }
      return discoveryAppVisibleInMode(displayMode, isAdded(code, app.appId));
    }).toList();

    if (filteredApps.isNotEmpty) {
      result[code] = filteredApps;
    }
  });

  return result;
}

/// 搜索选择器结果打分：名称/包名完全匹配 > 前缀 > 包含 > 描述包含。
///
/// [normalizedKeyword] 需由调用方预先转为小写（与既有排序逻辑一致）。
int scoreDiscoverySearchResult(AppSummary app, String normalizedKeyword) {
  final name = app.name.toLowerCase();
  final pkg = app.appId.toLowerCase();
  final des = app.des.toLowerCase();
  int score = 0;
  if (name == normalizedKeyword) {
    score += 100;
  } else if (name.startsWith(normalizedKeyword)) {
    score += 80;
  } else if (name.contains(normalizedKeyword)) {
    score += 60;
  }
  if (pkg == normalizedKeyword) {
    score += 50;
  } else if (pkg.contains(normalizedKeyword)) {
    score += 40;
  }
  if (des.contains(normalizedKeyword)) {
    score += 20;
  }
  return score;
}
