// ignore_for_file: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_tabler_icons/flutter_tabler_icons.dart';
import 'package:gstore/core/channel/channel.dart';
import 'package:gstore/core/core_flags.dart';
import 'package:gstore/core/script/rust_script_lane.dart';

import 'search_channel.dart';

/// 发现页渠道展示/选择辅助：渠道图标、展示名、侧栏排序与搜索选择器选项。
///
/// 保持与既有 [DiscoveryNotifier] 及 `_AddAppSearchSheet` 一致的映射语义。

/// 渠道类型 → 图标（发现页通用展示）。
IconData discoveryChannelTypeIcon(ChannelType type) {
  switch (type) {
    case ChannelType.localDb:
      return TablerIcons.database;
    case ChannelType.gstore:
      return TablerIcons.database;
    case ChannelType.github:
      return TablerIcons.code;
    case ChannelType.http:
      return TablerIcons.cloud_filled;
    case ChannelType.vivo:
      return TablerIcons.device_mobile;
    case ChannelType.fdroid:
      return TablerIcons.brand_android;
    case ChannelType.custom:
      return TablerIcons.apps_filled;
  }
}

/// 渠道 code → 发现页图标（注意 fdroid 使用 puzzle_filled，与类型映射不同）。
IconData discoveryChannelIconForCode(String code) {
  switch (ChannelType.fromCode(code)) {
    case ChannelType.localDb:
      return TablerIcons.database;
    case ChannelType.gstore:
      return TablerIcons.database;
    case ChannelType.github:
      return TablerIcons.code;
    case ChannelType.http:
      return TablerIcons.cloud_filled;
    case ChannelType.vivo:
      return TablerIcons.device_mobile;
    case ChannelType.fdroid:
      return TablerIcons.puzzle_filled;
    case ChannelType.custom:
      return TablerIcons.apps_filled;
    case null:
      // 脚本渠道
      return TablerIcons.apps_filled;
  }
}

/// 渠道 code → 展示名。
///
/// 脚本/Rust 通道包优先取通道包名，其次 Dart 渠道名，缺失回退 code。
String discoveryChannelName(String code, {ChannelManager? manager}) {
  switch (ChannelType.fromCode(code)) {
    case ChannelType.localDb:
      return '本地数据库';
    case ChannelType.gstore:
      return 'GStore';
    case ChannelType.github:
      return 'GitHub';
    case ChannelType.http:
      return 'HTTP API';
    case ChannelType.vivo:
      return 'vivo';
    case ChannelType.fdroid:
      return 'F-Droid';
    case ChannelType.custom:
      return '自定义';
    case null:
      // 脚本渠道：Rust 通道包名优先（flag on 时 Dart 渠道已注销），
      // 其次取 Dart 渠道名，缺失回退 code
      final rustPack = RustScriptChannelLane.instance.packFor(code);
      if (rustPack != null && rustPack.name.isNotEmpty) {
        return rustPack.name;
      }
      return manager?.getChannelByCode(code)?.info.name ?? code;
  }
}

/// 构造发现页侧栏渠道 code 列表（已加载 + 动态脚本 + 启用枚举 + Rust 通道包）。
///
/// 合并去重并排序；移除内部 local_db 渠道。
List<String> buildSortedDiscoveryChannelCodes({
  required Iterable<String> loadedCodes,
  ChannelManager? manager,
}) {
  final codes = <String>{};
  final channelManager = manager ?? ChannelManager.instance;
  // 已加载数据的渠道
  codes.addAll(loadedCodes);
  // 动态脚本渠道（type=custom）并入：即使数据未加载也占位显示
  for (final channel in channelManager.dynamicChannels) {
    codes.add(channelCode(channel));
  }
  // 其余已注册启用渠道（枚举渠道未加载也占位）
  for (final channel in channelManager.enabledChannels) {
    codes.add(channelCode(channel));
  }
  // Rust 脚本通道（CoreFlags.jsChannel=true 时 Rust ScriptApi 拥有渠道包，
  // Dart dynamicChannels 为空）→ 把已安装的 js_* 渠道包并入；Set 天然去重。
  codes.addAll(RustScriptChannelLane.instance.codes);
  // gstore 由 Rust core 注册、Dart 无 IChannel 实例：flag on 时显式并入，
  // 使「GStore」在侧栏可见（数据源 = 本地 catalog）。
  if (CoreFlags.channels) {
    codes.add(ChannelType.gstore.code);
  }
  // local_db 只是内部目录读取器（Rust 仍注册其 driver），不是发现页渠道。
  codes.remove(ChannelType.localDb.code);
  return codes.toList()..sort();
}

/// 搜索选择器可选渠道（Dart 渠道 + Rust 脚本通道包），按 code 去重并排序。
///
/// Rust 脚本通道（`CoreFlags.jsChannel == true` 时 `dynamicChannels` 为空）的
/// 已安装通道包并入，使导入的 `js_*` 渠道在选择器里可选——与渠道列表用同一个
/// 真相源 [RustScriptChannelLane]。展示名取通道包名，缺失回退 code。
/// Dart 渠道与通道包按 code 去重。
List<SearchChannelOption> buildDiscoverySearchChannelOptions(
  ChannelManager? manager,
) {
  if (manager == null) return const [];
  final options = <String, SearchChannelOption>{};
  for (final channel in manager.dynamicChannels) {
    if (!channel.info.enabled) continue;
    final code = channelCode(channel);
    options.putIfAbsent(
      code,
      () => SearchChannelOption(code: code, name: channel.info.name),
    );
  }
  for (final channel in manager.enabledChannels) {
    final code = channelCode(channel);
    if (code == ChannelType.localDb.code) continue;
    options.putIfAbsent(
      code,
      () => SearchChannelOption(code: code, name: channel.info.name),
    );
  }
  // gstore：core 注册的可写渠道，Dart 无实例；flag on 时提供搜索项。
  if (CoreFlags.channels) {
    options.putIfAbsent(
      ChannelType.gstore.code,
      () => SearchChannelOption(
        code: ChannelType.gstore.code,
        name: ChannelType.gstore.description,
      ),
    );
  }
  options.remove(ChannelType.localDb.code);
  final rustLane = RustScriptChannelLane.instance;
  if (rustLane.enabled) {
    for (final pack in rustLane.packs) {
      options.putIfAbsent(
        pack.key,
        () => SearchChannelOption(
          code: pack.key,
          name: pack.name.isNotEmpty ? pack.name : pack.key,
        ),
      );
    }
  }
  return options.values.toList()..sort((a, b) => a.code.compareTo(b.code));
}
