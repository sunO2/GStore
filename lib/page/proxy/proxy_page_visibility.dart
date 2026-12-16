import 'package:flutter/widgets.dart';

/// 页面可见性追踪：App 在前台且所在路由仍在栈顶时视为「可见」。
///
/// 网络调试相关页面都订阅了全局 `proxy.*` 事件流或持有定时器；被详情/设置页
/// 覆盖或 App 退到后台时页面仍保持挂载。使用本 mixin 后，页面可在
/// [onPageVisibilityChanged] 中暂停/恢复轮询与事件刷新，避免后台空转、重复
/// `setState` 与额外 FFI 调用。
///
/// 使用方式：
/// ```dart
/// class _FooPageState extends State<FooPage>
///     with ProxyPageVisibilityMixin<FooPage> {
///   @override
///   void onPageVisibilityChanged(bool visible) {
///     if (visible) unawaited(_refresh());
///   }
/// }
/// ```
mixin ProxyPageVisibilityMixin<T extends StatefulWidget> on State<T> {
  bool _appResumed = true;
  bool _routeCurrent = true;
  bool _initialized = false;
  bool _lastVisible = true;
  late final _ProxyVisibilityLifecycleObserver _lifecycleObserver =
      _ProxyVisibilityLifecycleObserver(_handleLifecycleState);

  /// 当前是否可见：App 处于 resumed 且所在路由为当前路由（无路由约束时为真）。
  bool get isPageVisible => _appResumed && _routeCurrent;

  @override
  void initState() {
    super.initState();
    final state = WidgetsBinding.instance.lifecycleState;
    _appResumed = state == null || state == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(_lifecycleObserver);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    _routeCurrent = route == null || route.isCurrent;
    if (!_initialized) {
      _initialized = true;
      _lastVisible = isPageVisible;
      return;
    }
    _notifyVisibilityIfChanged();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(_lifecycleObserver);
    super.dispose();
  }

  /// 可见性发生变化时回调（首帧初始化不触发）。
  ///
  /// [visible] 为 `true` 表示回到前台且路由重新位于栈顶，可补一次静默刷新；
  /// 为 `false` 表示进入后台或被新路由覆盖，应暂停定时器/事件刷新。
  void onPageVisibilityChanged(bool visible) {}

  void _handleLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _appResumed) return;
    _appResumed = resumed;
    _notifyVisibilityIfChanged();
  }

  void _notifyVisibilityIfChanged() {
    final visible = isPageVisible;
    if (visible == _lastVisible) return;
    _lastVisible = visible;
    if (!mounted) return;
    onPageVisibilityChanged(visible);
  }
}

/// 独立的 [WidgetsBindingObserver]，避免 mixin 与 State 自身的 observer 声明冲突。
class _ProxyVisibilityLifecycleObserver with WidgetsBindingObserver {
  _ProxyVisibilityLifecycleObserver(this._onStateChanged);

  final void Function(AppLifecycleState state) _onStateChanged;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _onStateChanged(state);
  }
}
