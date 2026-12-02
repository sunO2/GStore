# GStore 用户脚本兼容性参考

GStore 内置浏览器实现的是 Tampermonkey 能力的一个**子集**。本文件记录实际支持
的元数据、匹配语法、GM API 以及与 Tampermonkey 的差异，写脚本和排错时对照使用。

## 元数据

| 字段 | 支持 | 说明 |
|---|---|---|
| `@name` | ✅ | 缺省时用 URL 文件名兜底 |
| `@namespace` | ✅ | 与 `@name` 组成去重键；空 = `local` |
| `@version` | ✅ | 默认 `0.0.1` |
| `@description` | ✅ | 仅展示 |
| `@author` | ✅ | 仅展示 |
| `@icon` / `@iconUrl` | ✅ | 仅展示 |
| `@match` | ✅ | Chrome match pattern 子集 |
| `@include` | ✅ | glob 或 `/regex/` |
| `@exclude` | ✅ | glob 或 `/regex/`，命中即不注入 |
| `@run-at` | ✅ | `document-start` / `document-end` / `document-idle` |
| `@grant` | ✅ | 仅作展示与安装提示，不改变实际能力 |
| `@require` | ⚠️ | 字段可解析；从 URL 安装时会抓取并拼进 prelude。**AI 手写脚本不要用**（离线、不可审计） |
| `@resource` | ❌ | 不支持 |
| `@connect` | ❌ | 不支持（`GM_xmlhttpRequest` 不校验域名） |
| `@updateURL` / `@downloadURL` | ⚠️ | 只记录到 `sourceUrl`，**不会自动更新** |
| `@noframes` | ❌ | 无 iframe 注入 |
| `@grant none` | ✅ | 与不写等价 |

## 匹配语法

`@match`：`scheme://host/path`

- `scheme`：`http`、`https`、`*`（`*` 等价 `https?`，**不含** ftp/file 的语义差异）
- `host`：精确域名、`*`（任意主机）、`*.example.com`（含根域与子域）
- `path`：glob，`*` 匹配任意字符；缺省等价 `/*`

```text
https://example.com/*           # 仅根域
https://*.example.com/*         # 根域 + 所有子域
*://example.com/app/*           # http/https 均可
```

`@include` / `@exclude`：普通 glob（`*` 即 `.*`，其余字符按字面量），或
`/正则/` 形式直接当 JS 正则源使用（不区分大小写）。

注入判断在 Dart 侧与页面内各做一次，两边使用同一份正则源；`@exclude` 优先。

## GM API

GM 函数都是注入闭包内的局部变量，不挂 `window`，页面脚本拿不到。

### GM_info

```js
GM_info = {
  scriptHandler: 'GStore 用户脚本',
  version: '1.0',
  script: { name, namespace, version, description, matches }
};
```

### 存储

```js
GM_getValue(key, fallback)  // 同步返回；不存在时返回 fallback
GM_setValue(key, value)     // 返回 Promise，值必须 JSON 可序列化
GM_deleteValue(key)         // 返回 Promise
GM_listValues()             // string[]
```

存储按脚本 id 隔离，落盘在脚本库的 `values/<id>.json`。重启、更新脚本都会保留。

### 样式 / 通知 / 剪贴板 / 标签页

```js
GM_addStyle('body { color: red }');          // 返回 <style> 元素
GM_notification({ title: '标题', text: '内容' });
GM_setClipboard('文本');
GM_openInTab('https://example.com');
GM_log('任意', '参数');                       // 写入 GStore 日志
GM_registerMenuCommand('名字', fn);           // 占位，返回 0，不会注册
```

### GM_xmlhttpRequest

```js
GM_xmlhttpRequest({
  method: 'GET',                  // 默认 GET
  url: 'https://api.example.com/data',
  headers: { Accept: 'application/json' },
  data: null,                     // 字符串
  timeout: 30000,                 // 毫秒
  onload(response) {},            // {status, statusText, body, headers, url}
  onerror(error) {}
});
```

返回 Promise，同时兼容回调写法。请求由 App 侧发起（带 App 的网络栈），不受页面
CORS 限制；响应体是字符串，JSON 需要自己 `JSON.parse`。非 2xx 不会进 `onerror`，
需要自己判断 `status`。

## 与 Tampermonkey 的差异

- 没有脚本菜单（`GM_registerMenuCommand` 是空实现）。
- 没有 `GM_download`、`GM_getResourceURL/Text`、`GM_addValueChangeListener`、
  `GM_cookie`、`unsafeWindow` 的真实隔离（`unsafeWindow` 就是 `window`）。
- 没有自动更新、没有 `@require` 版本校验、没有 CSP/沙箱开关。
- 脚本运行在页面主世界（与页面 JS 同一个上下文），所以不能依赖 `chrome.*`。
- 同一文档内每个脚本只执行一次（用 `window.__gstoreUserScripts` 去重）。

## 常见报错

| 现象 | 原因 | 处理 |
|---|---|---|
| 「不是用户脚本：缺少 // ==UserScript== 元数据块」 | 注释块被删/被包在字符串里 | 补完整 `==UserScript== ... ==/UserScript==` |
| 「脚本太大（超过 8MB）」 | 内联了库或 base64 | 精简，去掉资源内嵌 |
| 脚本没执行 | `@match` 不匹配当前 URL，或 `@exclude` 命中 | 检查协议/域名/路径；必要时逐条列 `@match` |
| 元素拿到了但改不动 | 页面是 SPA，节点被重新渲染 | 用 `MutationObserver` + 防抖，重复应用 |
| 样式被覆盖 | 站点样式优先级更高 | 用更具体的选择器或 `!important` |
| 请求 401/403 | 缺少站点 cookie | `GM_xmlhttpRequest` 不带页面 cookie，需要自己从页面取可公开的参数 |
