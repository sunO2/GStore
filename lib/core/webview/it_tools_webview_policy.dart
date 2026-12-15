/// IT-Tools 离线 WebView 的导航/资源协议白名单。
///
/// 离线包解压到应用私有目录后以 `file://.../index.html` 加载。由于首页使用
/// `<script type="module" crossorigin>`，Android System WebView 在 file 源下
/// 必须开启 `allowUniversalAccessFromFileURLs` 才能加载同目录 module 资源
/// （关闭会白屏且无报错）。因此不能简单去掉该设置，改为用本策略把 file 访问
/// 收敛到解压目录内，并禁止主框架/资源请求访问外部网络与其它协议。
library;

import 'package:path/path.dart' as p;

class ItToolsWebViewPolicy {
  ItToolsWebViewPolicy({required String entryPath})
      : entryPath = p.normalize(p.absolute(entryPath)),
        rootDir = p.normalize(p.dirname(p.absolute(entryPath)));

  /// 入口 `index.html` 的规范化绝对路径。
  final String entryPath;

  /// 离线包解压目录（入口所在目录），资源只允许来自这里。
  final String rootDir;

  /// 主框架导航白名单：
  /// * 入口文件本身（允许 hash 路由与 query，path 不变）；
  /// * `about:blank`（WebView 初始化/空白页）。
  ///
  /// 外部 http(s)、content://、intent:、javascript:、其它 file 路径一律拒绝。
  bool allowNavigation(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'about') {
      return uri.toString().toLowerCase() == 'about:blank';
    }
    if (scheme != 'file') return false;
    final localPath = _localPath(uri);
    if (localPath == null) return false;
    return localPath == entryPath && _isWithinRoot(localPath);
  }

  /// 子资源协议白名单：
  /// * `file:` 仅限解压目录内；
  /// * `data:` / `blob:`（页面内生成的字体/图片/worker 等）；
  /// * `about:blank`。
  ///
  /// 禁止 http/https 外联、content://、intent: 等，避免本地页面被注入后外传数据。
  bool allowResource(Uri uri) {
    final scheme = uri.scheme.toLowerCase();
    if (scheme == 'data' || scheme == 'blob') return true;
    if (scheme == 'about') {
      return uri.toString().toLowerCase() == 'about:blank';
    }
    if (scheme != 'file') return false;
    final localPath = _localPath(uri);
    if (localPath == null) return false;
    return _isWithinRoot(localPath);
  }

  String? _localPath(Uri uri) {
    try {
      // `Uri.toFilePath()` 拒绝带 query/fragment 的 file URI（离线包入口会带
      // hostTheme/hostEmbed 查询参数与 hash 路由），这里从 decode 后的 path
      // 取本地路径，并交给 p.normalize 消除 `..` / `%2e%2e` 目录穿越。
      final decoded = Uri.decodeComponent(uri.path);
      if (decoded.contains('\x00')) return null;
      return p.normalize(decoded);
    } catch (_) {
      return null;
    }
  }

  bool _isWithinRoot(String path) {
    final normalized = p.normalize(path);
    if (normalized == rootDir) return true;
    return normalized.startsWith('$rootDir${p.separator}');
  }
}
