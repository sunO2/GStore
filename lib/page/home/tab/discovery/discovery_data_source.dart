import 'package:flutter/foundation.dart';

import 'package:gstore/core/channel/channel.dart';
import 'package:gstore/core/core_flags.dart';
import 'package:gstore/core/logger/LogManager.dart';
import 'package:gstore/core/model/AppSummary.dart';
import 'package:gstore/core/script/rust_script_lane.dart';

/// 发现页数据来源辅助：加载所有渠道应用列表。
///
/// 数据源：ChannelManager（逐渠道） + Rust 脚本通道（已安装 `js_*` 通道包）。
/// 保持既有日志、错误降级（失败时写入空列表）与槽位 key 语义不变。
Future<Map<String, List<AppSummary>>> loadDiscoveryChannelApps({
  required ChannelManager manager,
  required Map<String, List<AppSummary>> current,
}) async {
  // Rust 脚本通道（flag on 时 dynamicChannels 为空）：刷新已安装渠道包缓存。
  final rustLane = RustScriptChannelLane.instance;
  if (rustLane.enabled) {
    await rustLane.refresh();
  }
  debugPrint(
      'DiscoveryNotifier: _loadAllChannelApps 开始 - dynamicChannels=${manager.dynamicChannels.length}, enabledChannels=${manager.enabledChannels.length}, rustPacks=${rustLane.codes.length}');

  final codes = <String>[];
  for (final channel in manager.dynamicChannels) {
    final code = channelCode(channel);
    if (!codes.contains(code)) codes.add(code);
  }
  for (final channel in manager.enabledChannels) {
    final code = channelCode(channel);
    if (!codes.contains(code)) codes.add(code);
  }
  for (final code in rustLane.codes) {
    if (!codes.contains(code)) codes.add(code);
  }
  // gstore 由 Rust core 注册（Dart 无实例）：flag on 时显式加载已加入行，
  // 与侧栏条目保持一致；local_db 是内部目录读取器，发现页永不加载它。
  if (CoreFlags.channels && !codes.contains(ChannelType.gstore.code)) {
    codes.add(ChannelType.gstore.code);
  }
  codes.remove(ChannelType.localDb.code);

  var updated = current;
  for (final code in codes) {
    try {
      // Rust 脚本渠道：读 Rust `channel_apps` 已保存行（等价 JsChannel.getAllApps
      // 只读本地库语义），不再经 ChannelManager（其 facade 走 channel 域）。
      if (rustLane.enabled && rustLane.packFor(code) != null) {
        final apps = await rustLane.storedApps(code);
        updated = {...updated, code: apps};
        debugPrint(
            'DiscoveryNotifier: 加载 Rust 脚本渠道 $code - count=${apps.length}');
        continue;
      }
      final result = await manager.getAllAppsByCode(code);
      debugPrint(
          'DiscoveryNotifier: 加载渠道 $code - success=${result.success}, count=${result.data?.length ?? 0}');

      if (result.success && result.data != null) {
        updated = {...updated, code: result.data!};
      }
    } catch (e) {
      appLog.error('DiscoveryNotifier: 加载 $code 失败 - $e');
      debugPrint('DiscoveryNotifier: 加载渠道 $code - 异常: $e');
      // 即使失败也添加空列表
      updated = {...updated, code: []};
    }
  }
  return updated;
}
