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
  void Function(String code, List<AppSummary> apps)? onChannelLoaded,
}) async {
  // Rust 脚本通道（flag on 时 dynamicChannels 为空）：刷新已安装渠道包缓存。
  final rustLane = RustScriptChannelLane.instance;
  if (rustLane.enabled) {
    await rustLane.refresh();
  }

  final codes = <String>{};
  for (final channel in manager.dynamicChannels) {
    codes.add(channelCode(channel));
  }
  for (final channel in manager.enabledChannels) {
    codes.add(channelCode(channel));
  }
  for (final code in rustLane.codes) {
    codes.add(code);
  }
  // gstore 由 Rust core 注册（Dart 无实例）：flag on 时显式加载已加入行，
  // 与侧栏条目保持一致；local_db 是内部目录读取器，发现页永不加载它。
  if (CoreFlags.channels && !codes.contains(ChannelType.gstore.code)) {
    codes.add(ChannelType.gstore.code);
  }
  codes.remove(ChannelType.localDb.code);

  // 只复制一次 current，后续每个渠道直接写槽位，避免逐渠道展开 Map。
  final updated = Map<String, List<AppSummary>>.of(current);
  final codeList = codes.toList(growable: false);
  if (codeList.isEmpty) return updated;

  var nextIndex = 0;

  Future<void> loadOne(String code) async {
    List<AppSummary> apps;
    var shouldWrite = false;
    try {
      // Rust 脚本渠道：读 Rust `channel_apps` 已保存行（等价 JsChannel.getAllApps
      // 只读本地库语义），不再经 ChannelManager（其 facade 走 channel 域）。
      if (rustLane.enabled && rustLane.packFor(code) != null) {
        apps = await rustLane.storedApps(code);
        shouldWrite = true;
      } else {
        final result = await manager.getAllAppsByCode(code);
        if (result.success && result.data != null) {
          apps = result.data!;
          shouldWrite = true;
        } else {
          // 失败也写空列表
          apps = const <AppSummary>[];
          shouldWrite = true;
        }
      }
    } catch (e) {
      appLog.error('DiscoveryNotifier: 加载 $code 失败 - $e');
      // 即使失败也添加空列表
      apps = const <AppSummary>[];
      shouldWrite = true;
    }

    if (shouldWrite) {
      updated[code] = apps;
    }
    if (onChannelLoaded != null) {
      try {
        onChannelLoaded(code, apps);
      } catch (e) {
        appLog.error('DiscoveryNotifier: 渠道 $code 增量回调失败 - $e');
      }
    }
  }

  Future<void> worker() async {
    while (nextIndex < codeList.length) {
      final code = codeList[nextIndex++];
      await loadOne(code);
    }
  }

  // 限制并发为 4，兼顾首屏加载速度与渠道接口压力。
  const maxConcurrency = 4;
  final workerCount =
      codeList.length < maxConcurrency ? codeList.length : maxConcurrency;
  await Future.wait([
    for (var i = 0; i < workerCount; i++) worker(),
  ]);

  return updated;
}
