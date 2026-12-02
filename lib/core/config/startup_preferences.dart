/// 启动页偏好（首页 / 浏览器）。
///
/// 为什么不用 ConfigService：Rust 配置在 `runApp` 之后才水合，而 GoRouter 的
/// 首次 redirect 必须发生在首帧构建前。这里用 SharedPreferences 存一个布尔值，
/// `main()` 在 `runApp` 前 `await load()`，保证首帧就能决定进入哪个分支。
///
/// 只影响**冷启动/进程重建**；后台热恢复保持用户离开时的分支。
library;

import 'package:shared_preferences/shared_preferences.dart';

class StartupPreferences {
  StartupPreferences._();

  static const String _key = 'startup.open_browser';

  static bool _openBrowser = false;

  /// 首次 redirect 是否已消费（每次冷启动只生效一次）。
  static bool _redirectConsumed = false;

  /// 当前设置：true = 冷启动进浏览器，false = 进首页。
  static bool get openBrowser => _openBrowser;

  /// 冷启动读取偏好；同时重置一次性 redirect 标记。
  static Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    _openBrowser = prefs.getBool(_key) ?? false;
    _redirectConsumed = false;
  }

  /// 设置页写入；下次冷启动生效。
  static Future<void> setOpenBrowser(bool value) async {
    _openBrowser = value;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_key, value);
  }

  /// GoRouter 首次 redirect 调用：返回是否应跳到浏览器分支。
  ///
  /// 无论当前 location 是什么都会消费掉一次性标记，避免用户之后回首页时
  /// 又被重定向到浏览器。
  static bool takeColdStartRedirect(String location) {
    if (_redirectConsumed) return false;
    _redirectConsumed = true;
    return _openBrowser && location == '/';
  }

  /// 显式入口（管理空间、外部 intent 等）优先：取消本次冷启动重定向。
  static void cancelColdStartRedirect() {
    _redirectConsumed = true;
  }

  /// 测试隔离。
  static void debugReset() {
    _openBrowser = false;
    _redirectConsumed = false;
  }
}
