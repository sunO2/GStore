/// F-Droid 仓库深链意图桥（`fdroidrepo://` / `fdroidrepos://`）。
///
/// ## 职责
/// Android `MainActivity` 在 onCreate（`savedInstanceState == null`）与
/// onNewIntent 收到 `ACTION_VIEW` 且 scheme 为 `fdroidrepo` / `fdroidrepos` 时，
/// 通过 EventChannel `gstore/fdroid_repo_intent` 推送原始 URI（Dart 侧尚未监听
/// 时原生先缓存最新一条，监听后补发）。本桥：
/// 1. 用 [FdroidRepoDeepLink.parse] 解析/归一化（`fdroidrepos://` → https、
///    `fdroidrepo://` → http、提取 `?fingerprint=`）；无效深链仅记录并忽略。
/// 2. 保存**最新一条**有效深链为 pending（覆盖旧值），供仓库页用户确认后添加源。
/// 3. 尝试跳转到 [AppRoute.fdroidRepo]（`/GStore/fdroidRepo`）；若路由/首帧
///    尚未就绪则 postFrame 重试一次，失败仅日志。本桥**绝不自动添加源**，
///    也不绕过确认弹层。
///
/// ## 供 UI 仓库页消费的 API
/// ```dart
/// // 启动时（main.dart，与 BrowserIntents.start() 并列，只调用一次）：
/// FdroidRepoIntentBridge.instance.start();
///
/// // 仓库页 notifier 在启动 / 回前台时调用，取出并清除待处理深链：
/// final link = FdroidRepoIntentBridge.instance.consumePending();
/// if (link != null) {
///   // 打开 AddSourceDialog 预填 link.url / link.fingerprint，由用户确认。
/// }
/// ```
///
/// ## 测试 seam
/// 构造器可注入 [channel] / [parser] / [navigator] / [logger]（不依赖真实平台
/// 通道）；也可在单例上调用 [debugReset] / [debugFeed] 验证解析与 pending 消费。
library;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'package:gstore/core/fdroid/FdroidRepoDeepLink.dart';
import 'package:gstore/core/navigation/nav_key.dart';
import 'package:gstore/core/router/app_router.dart';
import 'package:gstore/core/routers.dart';

/// 深链解析函数（默认 [FdroidRepoDeepLink.parse]）。
typedef FdroidRepoDeepLinkParser = FdroidRepoDeepLink? Function(String input);

/// 路由跳转函数（默认经 `appRouter.push` 跳转仓库页）。
typedef FdroidRepoIntentNavigator = void Function(String route);

/// 日志出口（默认 [debugPrint]）。
typedef FdroidRepoIntentLogger = void Function(String message);

const EventChannel _fdroidRepoIntentChannel = EventChannel(
  'gstore/fdroid_repo_intent',
);

/// F-Droid 仓库深链意图桥。生产代码使用 [instance] 单例。
class FdroidRepoIntentBridge {
  FdroidRepoIntentBridge({
    EventChannel? channel,
    FdroidRepoDeepLinkParser? parser,
    FdroidRepoIntentNavigator? navigator,
    FdroidRepoIntentLogger? logger,
  })  : _channel = channel ?? _fdroidRepoIntentChannel,
        _parse = parser ?? FdroidRepoDeepLink.parse,
        _navigator = navigator ?? _openFdroidRepoPage,
        _logger = logger ?? _defaultLogger;

  /// 全局共享实例（main 启动监听，仓库页消费 pending）。
  static final FdroidRepoIntentBridge instance = FdroidRepoIntentBridge();

  final EventChannel _channel;
  final FdroidRepoDeepLinkParser _parse;
  final FdroidRepoIntentNavigator _navigator;
  final FdroidRepoIntentLogger _logger;

  StreamSubscription<dynamic>? _subscription;
  FdroidRepoDeepLink? _pending;
  bool _started = false;

  /// 是否已启动监听。
  bool get isStarted => _started;

  /// 开始监听原生深链通道（幂等；异常只记录日志，绝不抛出破坏启动）。
  void start() {
    if (_started) return;
    _started = true;
    try {
      _subscription ??= _channel.receiveBroadcastStream().listen(
        (event) {
          if (event is String) {
            _handleRawInput(event);
          } else if (event != null) {
            _logger('[FdroidRepoIntentBridge] 忽略非字符串深链事件: $event');
          }
        },
        onError: (Object error, StackTrace stack) {
          _logger(
            '[FdroidRepoIntentBridge] 监听 F-Droid 深链失败（已忽略）: '
            '$error\n$stack',
          );
        },
        cancelOnError: false,
      );
    } catch (error, stack) {
      _logger(
        '[FdroidRepoIntentBridge] 启动 F-Droid 深链监听失败（已忽略）: '
        '$error\n$stack',
      );
    }
  }

  /// 取出并清除待处理的最新深链；没有则返回 `null`。
  ///
  /// 供仓库页 notifier 在进入页面 / 回到前台时调用；确认添加由 UI 层完成。
  FdroidRepoDeepLink? consumePending() {
    final link = _pending;
    _pending = null;
    return link;
  }

  /// 解析并处理一条原始深链。无效输入返回 `null` 且不覆盖已有 pending。
  FdroidRepoDeepLink? _handleRawInput(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;

    FdroidRepoDeepLink? link;
    try {
      link = _parse(text);
    } catch (error, stack) {
      _logger(
        '[FdroidRepoIntentBridge] 解析深链异常（已忽略）: $error\n$stack',
      );
      return null;
    }
    if (link == null) {
      _logger('[FdroidRepoIntentBridge] 忽略无效 F-Droid 仓库深链: $text');
      return null;
    }

    // 覆盖旧 pending，始终保留最新一条；等待用户在仓库页确认后才添加源。
    _pending = link;
    _logger(
      '[FdroidRepoIntentBridge] 收到 F-Droid 仓库深链，跳转仓库页等待确认: '
      '${link.url}',
    );
    try {
      _navigator(AppRoute.fdroidRepo);
    } catch (error, stack) {
      _logger(
        '[FdroidRepoIntentBridge] 跳转仓库页失败（已忽略）: $error\n$stack',
      );
    }
    return link;
  }

  /// 测试用：清空 pending 并重置监听状态（不触碰真实平台通道）。
  @visibleForTesting
  void debugReset() {
    _pending = null;
    _started = false;
    final sub = _subscription;
    _subscription = null;
    if (sub != null) {
      unawaited(sub.cancel().catchError((Object _) {}));
    }
  }

  /// 测试用：直接注入一条原始深链，等价于原生通道推来事件。
  @visibleForTesting
  FdroidRepoDeepLink? debugFeed(String raw) => _handleRawInput(raw);
}

void _defaultLogger(String message) {
  debugPrint(message);
}

/// 默认跳转实现：首帧后 push 仓库页；若路由尚未就绪则下一帧重试一次。
void _openFdroidRepoPage(String route) {
  _attemptOpenFdroidRepoPage(route, allowRetry: true);
}

void _attemptOpenFdroidRepoPage(String route, {required bool allowRetry}) {
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (appNavigatorKey.currentContext == null) {
      if (allowRetry) {
        _attemptOpenFdroidRepoPage(route, allowRetry: false);
      } else {
        _defaultLogger(
          '[FdroidRepoIntentBridge] 路由尚未就绪，暂不跳转 $route（已保留待处理深链）',
        );
      }
      return;
    }
    try {
      appRouter.push(route);
    } catch (error, stack) {
      _defaultLogger(
        '[FdroidRepoIntentBridge] 跳转 $route 失败（已忽略）: $error\n$stack',
      );
      if (allowRetry) {
        _attemptOpenFdroidRepoPage(route, allowRetry: false);
      }
    }
  });
}
