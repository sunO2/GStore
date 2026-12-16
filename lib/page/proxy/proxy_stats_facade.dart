/// 域名统计看板（Todo 22c）展示层门面契约。
///
/// 冻结的 [ProxyFacade] 只暴露 `ping` / `version` / `events`；统计页需要
/// `stats.traffic.get` / `stats.domain.get` / `stats.domain.reset`。为**不改动冻结契约**，
/// 这里定义窄接口 [ProxyStatsFacade] 并由 [ProxyModuleStatsFacade] 适配 [ProxyModule]。
///
/// **纯展示层**：排序 / 时间范围 / 重置都只是转发参数；字节等口径由 Rust
/// 计算（`stats.traffic.get` / `stats.domain.get`），Dart 仅按字段展示，
/// **不聚合任何总量**。
library;

import 'package:gstore/core/rust/proxy/ProxyContract.dart';
import 'package:gstore/core/rust/proxy/ProxyModule.dart';

/// 统计页所需的模块能力（`stats.traffic.get` / `stats.domain.get` /
/// `stats.domain.reset`）。
abstract class ProxyStatsFacade {
  /// `stats.domain.get`：按域名聚合统计（含 Rust 排序）。
  Future<DomainPage> statsDomainGet(StatsDomainGetRequest request);

  /// `stats.traffic.get`：聚合流量快照（总量 / 速率 / 活动连接 / Top 域名）。
  Future<TrafficSnapshot> statsTrafficGet(StatsTrafficGetRequest request);

  /// `stats.domain.reset`：清空聚合与持久化行。
  Future<StatsResetResult> statsDomainReset();
}

/// Optional persistent traffic-ledger capability (`stats.ledger.*`).
abstract class ProxyLedgerFacade {
  Future<LedgerReport> statsLedgerGet(StatsLedgerGetRequest request);
  Future<OkResult> statsLedgerClear();
}

/// 生产适配器：[ProxyModule] → [ProxyStatsFacade] 的薄转发。
class ProxyModuleStatsFacade implements ProxyStatsFacade, ProxyLedgerFacade {
  ProxyModuleStatsFacade([ProxyModule? module])
    : _module = module ?? ProxyModule.instance;

  final ProxyModule _module;

  @override
  Future<DomainPage> statsDomainGet(StatsDomainGetRequest request) =>
      _module.statsDomainGet(request);

  @override
  Future<TrafficSnapshot> statsTrafficGet(StatsTrafficGetRequest request) =>
      _module.statsTrafficGet(topDomains: request.topDomains);

  @override
  Future<StatsResetResult> statsDomainReset() => _module.statsDomainReset();

  @override
  Future<LedgerReport> statsLedgerGet(StatsLedgerGetRequest request) =>
      _module.statsLedgerGet(request);

  @override
  Future<OkResult> statsLedgerClear() => _module.statsLedgerClear();
}
