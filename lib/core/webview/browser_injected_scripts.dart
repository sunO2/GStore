/// 内置浏览器注入脚本与纯脚本构造：新窗口链接、blob 下载分片、页面滚动、
/// 资源/性能采集和用户脚本注入列表。
///
/// 把脚本源码和 `UserScript` 组装从 `BrowserTabPageState` 拆出，便于单测
/// 验证每标签页能力令牌只出现在主框架闭包里、注入顺序与 origin 规则不变。
library;

import 'dart:convert';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'web_userscript.dart';
import 'webview_scripts.dart';

/// 夜间模式样式（`_applyNightMode` 会插到页面 `<style>` 里）。
const String browserNightModeCss = '''
html { filter: invert(1) hue-rotate(180deg) !important; background: #111 !important; }
img, video, picture, canvas, svg, iframe {
  filter: invert(1) hue-rotate(180deg) !important;
}
''';

/// 页面资源列表采集脚本（「查看资源」面板）。
const String browserResourceScript = r'''
(function () {
  var out = [];
  var seen = {};
  function add(u) {
    if (!u) return;
    if (!/^https?:/i.test(u)) return;
    if (seen[u]) return;
    seen[u] = 1;
    out.push(u);
  }
  document.querySelectorAll('img[src]').forEach(function (e) {
    add(e.currentSrc || e.src);
  });
  document.querySelectorAll('video[src], audio[src], source[src]').forEach(function (e) {
    add(e.src);
  });
  document.querySelectorAll('a[href]').forEach(function (e) {
    var u = e.href;
    if (/\.(apk|zip|pdf|mp4|webm|mp3|m4a|png|jpe?g|gif|webp|svg)(\?|$)/i.test(u)) add(u);
  });
  return JSON.stringify(out.slice(0, 100));
})();
''';

/// Resource Timing 采集脚本（页面问答抓包开启时 seed 已有请求）。
const String browserPerformanceResourcesScript = r'''
(function () {
  try {
    var out = [];
    performance.getEntriesByType('resource').forEach(function (e) {
      if (!/^https?:/i.test(e.name)) return;
      out.push({
        url: e.name,
        type: e.initiatorType || '',
        duration: Math.round(e.duration || 0),
        size: e.transferSize || 0
      });
    });
    return JSON.stringify(out.slice(-100));
  } catch (e) {
    return '[]';
  }
})();
''';

/// 把 `target=_blank` / `window.open` 交给 shell 开新标签页。
///
/// 令牌放在闭包变量里，只有主框架注入的这份脚本能取到。
String buildBrowserLinkHookScript(String token) => r'''
(function () {
  if (window.__gstoreLinkHook) return;
  window.__gstoreLinkHook = true;
  var __gsToken = __TOKEN__;
  function open(url) {
    try {
      var href = String(url || '');
      if (!/^https?:/i.test(href)) return false;
      window.flutter_inappwebview.callHandler('gstoreOpenLink', href, __gsToken);
      return true;
    } catch (e) {
      return false;
    }
  }
  document.addEventListener('click', function (e) {
    var node = e.target;
    while (node && node !== document) {
      if (node.tagName === 'A') break;
      node = node.parentNode;
    }
    if (!node || node.tagName !== 'A') return;
    var target = (node.getAttribute('target') || '').toLowerCase();
    if (target !== '_blank' && target !== '_new') return;
    var href = node.href || node.getAttribute('href');
    if (open(href)) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, true);
  var origOpen = window.open;
  window.open = function (url) {
    if (open(url)) return null;
    return origOpen ? origOpen.apply(window, arguments) : null;
  };
})();
'''.replaceFirst('__TOKEN__', jsonEncode(token));

/// 把 `blob:` 下载（导出 CSV/PDF、画布图片等）分片交给 Dart 落盘。
String buildBrowserBlobHookScript(String token) => r'''
(function () {
  if (window.__gstoreBlobHook) return;
  window.__gstoreBlobHook = true;
  var __gsToken = __TOKEN__;
  function closestLink(node) {
    while (node && node !== document) {
      if (node.tagName === 'A') return node;
      node = node.parentNode;
    }
    return null;
  }
  function transfer(url, name) {
    var id = 'b' + Date.now() + '_' + Math.floor(Math.random() * 1000);
    fetch(url).then(function (response) {
      return response.blob();
    }).then(function (blob) {
      if (blob.size > 20 * 1024 * 1024) {
        try {
          window.flutter_inappwebview.callHandler('gstoreBlobTooLarge', {
            name: name, size: blob.size, token: __gsToken
          });
        } catch (e) {}
        return;
      }
      var reader = new FileReader();
      reader.onload = function () {
        var dataUrl = String(reader.result || '');
        var comma = dataUrl.indexOf(',');
        var payload = comma >= 0 ? dataUrl.substring(comma + 1) : '';
        var chunk = 300 * 1024;
        var index = 0;
        for (var i = 0; i < payload.length; i += chunk) {
          var last = i + chunk >= payload.length;
          try {
            window.flutter_inappwebview.callHandler('gstoreBlobChunk', {
              id: id, name: name, mime: blob.type || '', index: index,
              last: last, data: payload.substring(i, i + chunk),
              token: __gsToken
            });
          } catch (e) { return; }
          index++;
        }
        if (payload.length === 0) {
          try {
            window.flutter_inappwebview.callHandler('gstoreBlobChunk', {
              id: id, name: name, mime: blob.type || '', index: 0,
              last: true, data: '', token: __gsToken
            });
          } catch (e) {}
        }
      };
      reader.readAsDataURL(blob);
    }).catch(function () {});
  }
  document.addEventListener('click', function (e) {
    var link = closestLink(e.target);
    if (!link) return;
    var href = link.href || '';
    if (!/^blob:/i.test(href)) return;
    e.preventDefault();
    e.stopPropagation();
    var name = link.getAttribute('download') || ('download-' + Date.now());
    transfer(href, name);
  }, true);
})();
'''.replaceFirst('__TOKEN__', jsonEncode(token));

/// 组装当前标签页要注入的全部 [UserScript]：
/// 顺序固定为内建链接钩子、内建 blob 钩子、内建滚动钩子、已启用用户脚本。
List<UserScript> buildBrowserInjectedScripts({
  required String bridgeToken,
  required List<WebUserScript> enabledScripts,
  required String Function(String scriptId) tokenForScript,
}) {
  final result = <UserScript>[
    // 内建：新窗口链接 → 新标签页。只注入主框架，闭包携带能力令牌。
    UserScript(
      source: buildBrowserLinkHookScript(bridgeToken),
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      allowedOriginRules: const {'*'},
      forMainFrameOnly: true,
    ),
    // 内建：blob: 下载分片回传。只注入主框架，闭包携带能力令牌。
    UserScript(
      source: buildBrowserBlobHookScript(bridgeToken),
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      allowedOriginRules: const {'*'},
      forMainFrameOnly: true,
    ),
    // 内建：页面滚动方向 → 收起/展开底部操作区。只注入主框架。
    UserScript(
      source: buildWebViewScrollHookScript(token: bridgeToken),
      injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
      allowedOriginRules: const {'*'},
      forMainFrameOnly: true,
    ),
  ];
  for (final script in enabledScripts) {
    final source = buildUserScriptBootstrap(
      script,
      token: tokenForScript(script.id),
    );
    if (source.isEmpty) continue;
    result.add(
      UserScript(
        source: source,
        injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
        allowedOriginRules: script.originRules,
        // 桥令牌只出现在主框架闭包里，避免子框架借脚本令牌调用原生桥。
        forMainFrameOnly: true,
      ),
    );
  }
  return result;
}
