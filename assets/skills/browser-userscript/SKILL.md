---
name: browser-userscript
description: 为 GStore 内置浏览器编写、校验、安装 Tampermonkey 兼容用户脚本（改页面样式、去广告、加按钮、批量操作）。
---

# 浏览器用户脚本

GStore 内置浏览器支持 Tampermonkey 的用户脚本子集。写脚本前先确认：这个需求用
CSS / 一次性的 `webView` eval 就能解决时，不要装脚本；只有「每次打开站点都要生效」
才值得写成用户脚本。

## 何时使用

- 用户要求长期改变某个网站的外观或行为：隐藏侧边栏 / 广告、自动展开、加按钮、
  批量操作、跳过确认弹窗、统一字体或深色适配。
- 用户已经有一份 `.user.js`，需要检查兼容性、修 `@match`、装进脚本库。

不要在下列场景使用：只针对当前这一条数据的一次性操作（用 `webView` 直接操作即
可）、需要登录态以外凭据的爬取、绕过站点付费/风控的功能。

## 草稿位置

草稿写在当前窗口工作区的 `scripts/` 子目录，文件名用 kebab-case：

```text
scripts/<kebab-name>.user.js
```

例如 `scripts/hide-sidebar.user.js`。**不要**把脚本直接当成聊天回复的最终产物：
聊天里只给一句说明和脚本名，正文必须落到文件，后续工具都按路径工作。

## 元数据模板

```js
// ==UserScript==
// @name         隐藏侧边栏
// @namespace    gstore.ai
// @version      1.0.0
// @description  隐藏 example.com 的右侧推荐栏
// @author       GStore AI
// @match        https://example.com/*
// @run-at       document-idle
// @grant        GM_addStyle
// ==/UserScript==

(function () {
  'use strict';
  // 具体逻辑
})();
```

字段说明：

- `@name` + `@namespace` 是脚本身份。同 `namespace + name` 视为同一个脚本，
  再次安装是「更新」（保留启用状态和 GM 存储值）。`@namespace` 留空视为
  `local`。
- `@match` 优先于 `@include`：`*://*.example.com/*` 这类匹配规则见
  `references/gstore-userscript-api.md`。
- `@run-at` 只支持 `document-start` / `document-end` / `document-idle`，
  缺省按 `document-idle`。
- `@version` 用 `1.0.0` 这类三段式，更新时递增。

## 支持的 GM_* 子集

| API | 说明 |
|---|---|
| `GM_info` | `scriptHandler` / `version` / `script.{name,namespace,version,description,matches}` |
| `GM_addStyle(css)` | 插入 `<style>`，返回元素 |
| `GM_getValue(key, default)` | 读当前脚本的存储值（同步） |
| `GM_setValue(key, value)` | 写存储值（返回 Promise） |
| `GM_deleteValue(key)` | 删除存储值 |
| `GM_listValues()` | 列出所有 key |
| `GM_log(...args)` | 写到 GStore 日志 |
| `GM_notification({title,text})` | 应用内通知 |
| `GM_openInTab(url)` | 打开新标签页 |
| `GM_setClipboard(text)` | 写剪贴板 |
| `GM_registerMenuCommand()` | 占位实现，返回 0，**不会真的注册菜单** |
| `GM_xmlhttpRequest({method,url,headers,data,timeout,onload,onerror})` | 跨域请求，返回 Promise；`onload` 收到 `{status,statusText,body,headers,url}` |

`GM` 对象上也挂了同名小驼峰方法（`GM.getValue` 等）。存储值按脚本隔离，只支持
JSON 可序列化的值。

## 硬性约束

- **不要**使用 `chrome.*`、`browser.*`、`@require`、`@resource`、`@connect`、
  顶层 `import` / `export`。GStore 不支持，脚本会直接注入失败。
- 只使用上表中的 GM API。`GM_download`、`GM_getResourceText`、
  `GM_setValue` 存 DOM 节点等能力不存在。
- 整个脚本用 IIFE 包裹，`'use strict'`，不污染全局变量。
- 异常安全：目标元素可能不存在、页面是 SPA 会重复渲染。取值前判空，观察 DOM
  时用 `MutationObserver` 并做防抖/去重；任何异常都要 `try/catch`，不能让页面
  脚本崩掉。
- `@match` 必须收敛到当前站点（精确域名 + 必要路径）。**禁止** `*://*/*`、
  `*://*/*/*` 这类全域匹配；需要多个站点就逐条列出。
- 不读取页面密码、token、cookie、localStorage 里的凭据并外发；`GM_xmlhttpRequest`
  只发往脚本功能必需的域。
- 单脚本不超过 8MB。不要内联压缩过的整个库，需要库时手写最小实现。

## 工作流

1. 明确需求与目标站点，先读当前页面结构（`webView` 取 DOM / 文本），确认选择器。
2. `fileApprove` 申请写入 `scripts/<kebab-name>.user.js`（敏感操作，等用户同意）。
3. `fileWrite` 写草稿。内容必须包含完整 `==UserScript==` 元数据块。
4. `scriptValidate(path)` 校验元数据、`@match`、`@grant`、体积。**必须返回 ok
   才能继续**；报错时按提示改草稿，不要重新生成整段。
5. `scriptInstall(path)` 触发用户确认，确认后写入全局脚本库（默认启用）。
6. 提示用户刷新页面；刷新后用 `webView` 重新读取页面确认效果。
7. 没生效或报错时：`scriptRead` 读回脚本 / 看日志，`fileEdit` 修草稿，回到第 4 步。
   仍然不行就说明限制（例如站点用 Shadow DOM、跨域被拦），不要反复盲目重试。

## 校验清单

- [ ] 元数据块完整，`@name`、`@namespace`、`@version`、`@match` 齐备
- [ ] `@match` 收敛到目标站点，没有全域通配
- [ ] 只用支持的 GM API，没有 `chrome.*` / `@require` / `import`
- [ ] IIFE 包裹，严格模式，不泄漏全局变量
- [ ] 元素缺失、重复执行、网络失败都有兜底
- [ ] 样式用 `GM_addStyle` 注入，能跟随深色模式时用 `prefers-color-scheme`
- [ ] 脚本体 < 8MB，没有大段 base64

## 参考

- `references/gstore-userscript-api.md`：`@match` 语法、GM API 细节、
  与 Tampermonkey 的差异、常见报错。
