
import 'package:gstore/core/catalog/catalog_update_checker.dart';
import 'package:gstore/core/core.dart';

/// 红点键（未来可扩展：新增枚举值即可）
enum BadgeKey {
  /// 应用更新数量
  appUpdate('app_update'),

  /// 数据库版本更新（0/1）
  dbUpdate('db_update');

  final String code;
  const BadgeKey(this.code);
}

/// 红点服务
/// 统一管理各功能入口的红点状态，供 UI 通过监听刷新
class BadgeService {
  static BadgeService? _instance;

  /// 全局访问：模块注册表优先（模块 bind / 测试注入 fake），未注册则懒创建单例
  static BadgeService get instance {
    final registered = ModuleManager.instance.get<BadgeService>();
    if (registered != null) return registered;
    return _instance ??= BadgeService();
  }

  /// 测试可自由构造自建实例；生产统一走 [instance]
  BadgeService();

  /// 红点数据（key -> 数量，>0 显示红点）
  final Map<String, int> _badges = <String, int>{};

  /// 红点变更通知（broadcast）
  final _badgesController = StreamController<Map<String, int>>.broadcast();

  /// 红点数据（只读访问）
  Map<String, int> get badges => _badges;

  /// 红点变更流（每次变更推送完整快照）
  Stream<Map<String, int>> get badgesStream => _badgesController.stream;

  /// 获取指定红点数量
  int countOf(BadgeKey key) => _badges[key.code] ?? 0;

  /// 是否有红点
  bool hasBadge(BadgeKey key) => (countOf(key) > 0);

  /// 设置红点数量（0 表示清除）
  void setBadge(BadgeKey key, int count) {
    if (count <= 0) {
      _badges.remove(key.code);
    } else {
      _badges[key.code] = count;
    }
    _badgesController.add(Map.of(_badges));
  }

  /// 增加红点数量
  void addBadge(BadgeKey key, int count) {
    setBadge(key, countOf(key) + count);
  }

  /// 清除指定红点
  void clearBadge(BadgeKey key) {
    _badges.remove(key.code);
    _badgesController.add(Map.of(_badges));
  }

  /// 清空所有红点
  void clearAll() {
    _badges.clear();
    _badgesController.add(Map.of(_badges));
  }

  /// 启动后检测所有红点来源
  /// 后台异步执行，不阻塞 UI
  Future<void> checkAll() async {
    // 应用更新红点由 UpdateManager 驱动（订阅 updateList），
    // 这里仅触发一次懒检测（锁+时间窗防重），随后订阅同步
    await UpdateFacade.instance.ensureChecked();
    _subscribeUpdateFacade();
    unawaited(_checkDbUpdateBadge());
  }

  Future<void> _checkDbUpdateBadge() async {
    try {
      final info = await CatalogUpdateChecker.check();
      if (info == null) return;
      final hasUpdate = compareVersion(info.current, info.latest) == 1;
      setBadge(BadgeKey.dbUpdate, hasUpdate ? 1 : 0);
      appLog.info(
        'BadgeService: 数据库更新红点 = $hasUpdate '
        '(${info.current} -> ${info.latest})',
      );
    } catch (e) {
      appLog.error('BadgeService: 检测数据库更新红点失败 - $e');
    }
  }

  /// 是否已订阅 UpdateManager
  bool _subscribed = false;

  /// 订阅 UpdateCenter：可更新数量变化 → 同步红点
  void _subscribeUpdateFacade() {
    if (_subscribed) return;
    _subscribed = true;
    final center = UpdateCenter.instance;
    center.ensureStarted();
    center.snapshotStream.listen((snapshot) {
      final count = snapshot.updateList.length;
      setBadge(BadgeKey.appUpdate, count);
      appLog.info('BadgeService: 应用更新红点数量 = $count');
    });
    // 立即同步当前值：snapshotStream 只响应后续变化，
    // 而启动时缓存恢复（UpdateFacade 启动恢复）可能已在订阅前完成，
    // 否则有可更新应用时红点不亮（直到下一次检测变化才出现）
    setBadge(BadgeKey.appUpdate, center.snapshot.updateList.length);
  }
}
