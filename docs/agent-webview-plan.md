# Agent WebView（Phase 1）

## 目标

给 AI 助手一个可执行 JS 的页面调试工具，用于：

- 读取 JS 渲染后的正文/DOM
- 点击、输入、等待 SPA 就绪
- 抓取页面实际发出的 XHR/fetch（URL、method、headers、body、状态、响应）
- 执行自定义 JS 提取数据

静态正文仍优先 `webFetch`；单个 API 仍优先 `httpRequest`。

## 选型

使用项目已有的 `flutter_inappwebview: ^6.1.5` 的
`HeadlessInAppWebView`，不新增浏览器引擎。

- `HeadlessInAppWebView`：无可见 Widget，后台真实 WebView
- `shouldInterceptRequest`：所有资源请求元数据
- `onAjaxReadyStateChange`：XHR 状态/响应文本
- 注入 UserScript：包裹 `fetch`，补全 fetch 请求/响应体
- `evaluateJavascript` / `callAsyncJavaScript`：内容、点击、输入、eval

## 代码

```text
lib/core/webview/
├── webview_session_service.dart   # 单页 WebView 会话 + 工具分发
├── webview_request_store.dart     # 有界、脱敏的请求时间线
├── webview_scripts.dart           # fetch/nav hooks + DOM 操作脚本
├── webview_url_policy.dart        # 公网/子资源 URL 安全
└── webview_models.dart            # 记录/异常模型
```

Agent 工具：`webView`（`agent_tool_spec.dart` / `agent_service.dart`）。

## 工具 API

```text
webView(action=open, url=..., waitUntil=load|networkIdle, settleMs=700)
webView(action=content, format=text|readability|html, maxChars=8000)
webView(action=requests, filter=..., method=..., includeBodies=true, limit=20)
webView(action=eval, script='return document.title')
webView(action=click, selector=..., index=0, force=false, waitMs=500)
webView(action=type, selector=..., text=..., submit=false)
webView(action=wait, selector=... | ms=...)
webView(action=status | logs | close)
```

## 请求抓取边界

| 层 | 能拿到 | 拿不到 |
| --- | --- | --- |
| `shouldInterceptRequest` | 所有资源的 URL/method/请求头/主框架 | POST body、响应状态/头/体 |
| XHR `onAjaxReadyStateChange` | XHR 状态、响应头、responseText | 非文本 responseType 的完整内容 |
| fetch UserScript | fetch 请求/响应体、状态、耗时 | 页面外（Service Worker）发起的 fetch |
| performance（未启用） | 资源类型/耗时 | headers/body |

所以“完整请求”指 **XHR/fetch 请求+响应体**；
图片/脚本/CSS 等静态资源只有元数据，这是 Android WebView 的公开 API 边界。
需要全量 HAR 时，可后续接 CDP（仅开发）或 MITM 代理，不作为 Phase 1。

## 安全

- 主框架只允许公网 http/https；子资源允许 data/blob
- 拒绝 file/content/intent/javascript/私网/回环/云元数据
- `allowFileAccess`/`allowContentAccess` 关闭；禁止弹窗、自动开窗、混合内容
- 请求头默认脱敏（Authorization/Cookie/Set-Cookie/token 等）
- 单页、200 条请求、单条 body 64KB、页面空闲 3 分钟自动关闭
- 页面内容是不可信数据；提示 Agent 不执行页面内指令
- Release 下 Android 默认禁止明文 HTTP，工具只接受 https

## 测试

单元测试：

```text
test/webview_request_store_test.dart
test/webview_url_policy_test.dart
test/agent_webview_tool_test.dart
```

真机集成测试（本地 loopback HTTP 服务，debug 清单允许 cleartext）：

```bash
flutter test integration_test/webview_smoke_test.dart -d <deviceId>
```

覆盖：open/networkIdle → content → XHR/fetch 抓包 → eval → click → DOM 更新。

## Phase 2 已落地

- 可见 WebView 调试页（AI 设置 → WebView 调试）：人工登录/验证码，Cookie 与 headless 共用
- `scroll`：滚动到选择器或指定 x/y
- `har`：HAR 1.2 风格导出（静态资源通常没有响应体）
- click/type 已包含在 Phase 1

## 后续

- 截图（需要多模态工具结果或工作区导出）
- 请求筛选/详情独立 UI
- 多页面/多标签
- Phase 3：本地 MCP/WS 适配层、CDP 开发调试、与 MITM 代理联动

## 用户可见内置浏览器（2026-11-28）

AI 对话里的 Markdown 链接此前跳到 `WebPage`，而该页只是个空 Scaffold
（webview 代码被注释），所以是白屏。现在补成完整的浏览器页：

- **地址/搜索栏**：点标题栏弹出输入框；`resolveWebInput` 判断网址还是搜索
  （裸域名补 `https://`，IPv4 直接打开，其余走 Bing）。
- **历史记录**：`WebBrowserStore` + SharedPreferences，按 URL 去重、
  置顶、最多 200 条；过滤 `Redirecting…` 之类的重定向中间页。
- **书签**：标题栏星标一键收藏/取消；列表可单独删除。
- **更多菜单**：底部 `⋯` 弹出宫格（4 列）：输入网址 / 搜索网页 / 历史记录 /
  书签 / 收藏页面 / 刷新 / 复制链接 / 清空历史。
- **导航**：后退/前进/刷新（加载中变停止）/系统返回退出页面；
  非 http(s) 协议（mailto/tel/intent…）不打开，避免白屏。

测试：

```text
test/web_view_page_test.dart     10 项（URL 归一化、搜索判定、更多宫格、历史列表）
test/web_browser_store_test.dart  6 项（去重置顶、上限、收藏、清空、持久化）
```

### 浏览器工具箱与搜索建议（2026-11-28）

- 「更多」改为 **5 列标准网格**（只有内部分割线，无单元格底色/边框），
  左右留出 `AppSpacing.lg` 内边距；按钮改为浏览器工具，不再重复标题栏/
  底栏已有的「输入网址 / 搜索 / 刷新 / 复制 / 收藏」。
- 工具：书签、历史、页内查找、夜间模式、电脑模式、字体大小、查看源码、
  页面信息（含证书）、资源嗅探、清除数据。没有页面时依赖页面的工具禁用。
- 输入框接入必应搜索建议：`api.bing.com/qsonhs.aspx?type=cb&q=`，
  260ms 防抖、失败静默、点建议直接搜索；网址输入不请求建议。
- 夜间模式用注入样式实现（换页后自动重新注入）；电脑模式切换 UA 并重载；
  字体大小走 Android `textZoom`；页内查找用 `findAllAsync/findNext`；
  源码取当前 DOM `outerHTML`（导航中会提示稍后再试）。
- 清除数据同时清 Cookie / WebStorage / 缓存，会连同 AI 网页工具的登录态，
  因此走危险操作确认弹层。

### 浏览器设置页（2026-11-28）

「更多」里的「清除数据」改为「设置」，进入独立的浏览器设置页
（`/GStore/webViewSettings`），作为后续 WebView 能力的配置入口。

设置项（`WebViewSettings`，SharedPreferences `web_view_settings_v1`）：

| 分区 | 配置 |
|---|---|
| 搜索 | 默认搜索引擎：必应 / 百度 / Google / DuckDuckGo / 自定义（模板需含 `%s`） |
| 显示 | 夜间模式、电脑模式、字体大小（70–200%） |
| 内容 | 加载图片（无图模式）、JavaScript |
| 隐私与数据 | 缓存、第三方 Cookie、清除浏览数据（Cookie/WebStorage/缓存） |
| 其他 | 恢复默认设置 |

生效方式：

- 新页面：直接用在 `initialSettings`（JS/图片/缓存/Cookie/UA/textZoom）。
- 当前页面：设置页返回后 `setSettings` + 重新注入夜间模式；UA/JS/缓存/Cookie/
  图片开关变化时自动重载。
- 地址栏搜索用配置的模板（`resolveWebInput(..., searchTemplate:)`），
  必应建议保持不变。
- 搜索/显示等快捷开关（夜间、电脑、字体）在「更多」里操作时也会写回设置。

测试：

```text
test/web_view_settings_test.dart       7 项（默认值/模板/JSON/持久化）
test/web_view_settings_page_test.dart  4 项（分区/夜间模式/引擎/字号）
test/web_view_page_test.dart          17 项（宫格含「设置」、禁用态等）
```

### 下载 / Web 认证 / 源码视图（2026-11-28）

- **下载**：监听 `onDownloadStartRequest`，用 `resolveWebDownloadFileName`
  解析文件名（suggestedFilename → Content-Disposition → URL → MIME 补后缀），
  交给 `IDownloadService.download(..., installAfterDownload: false)`；
  成功后提示「已加入下载」，点「查看」进入下载管理器；工具宫格新增「下载」入口。
- **Web 认证**：`onReceivedHttpAuthRequest` 弹出统一账号密码弹层，返回
  `HttpAuthResponse(PROCEED)`；并发 challenge 共用同一个弹层。客户端证书请求
  （`onReceivedClientCertRequest`）自动取消并提示不支持。
- **源码视图**：改用 `AppCodeView`（re_editor 封装，只读 + 行号 + XML 高亮 +
  双指缩放），替换原来的纯文本 SelectableText。

**顺带修复 rhttp 多引擎崩溃**：下载会启动 `flutter_foreground_task` 前台服务，
它在同一进程里创建第二个 Flutter 引擎并重新注册插件；`librhttp` 的
`init_android` 再次调用 `ndk_context::initialize_android_context` 触发
`assertion failed: previous.is_none()` → SIGABRT（首次下载必崩）。
已在 fork `sunO2/rhttp` 增加引擎引用计数（首个引擎初始化、最后一个释放），
pubspec 指向 `eecda0eb860f6c6af75fb4912138f2bbb4f38678`。

测试：

```text
test/web_download_test.dart   6 项（文件名解析/Content-Disposition/MIME 补齐）
test/web_view_page_test.dart 12 项（宫格含「下载」、源码用 AppCodeView、认证弹层）
```

### WebAuthn（Passkey）与应用内浏览器工具栏（2026-11-28）

**WebAuthn / Passkey**

`navigator.credentials.create/get` 之前直接失败：`flutter_inappwebview` 没有暴露
AndroidX 的 WebAuthn 开关。已在 fork `sunO2/flutter_inappwebview_android` 中：

- `androidx.webkit` 1.12.0 → **1.14.0**（`setWebAuthenticationSupport` 从 1.14 才有）
- `InAppWebView.prepare()/setSettings()` 中，支持时调用
  `WebSettingsCompat.setWebAuthenticationSupport(settings, WEB_AUTHENTICATION_SUPPORT_FOR_APP)`

真机（webauthn.io → Register）验证：日志出现
`Fido2FullScreenActivity` / `[NativeAppRegisterOperation]`，说明 WebView 已把
WebAuthn 交给系统 Credential Manager；本次测试因设备未登录 Google 账号、
GMS accounts provider 不可用而未完成注册（环境限制，不是集成问题）。

**工具栏调整**

- 底部按钮：小扳手 → **三个点**（`TablerIcons.dots`，"更多"）
- 「更多」宫格改为 **5 列 × 2 行一页，可左右翻页**（PageView + 页码点）；
  10 个工具正好一页，以后新增工具会自动分页
- 设置不再作为宫格按钮占位，固定在弹层标题栏右侧（齿轮），
  避免最后一行只剩一个按钮

### WebAuthn 模式与 Google 白名单（2026-11-28）

WebView 的 WebAuthn 有两条路，均由 Google 侧把关：

| 模式 | 行为 | 前置条件 |
|---|---|---|
| `browser`（默认） | 可为任意网站做 WebAuthn | Google Password Manager 需把**签名证书**加入浏览器白名单 |
| `app` | 只为「与本应用关联」的网站做 WebAuthn | 网站 `/.well-known/assetlinks.json` 需包含 GStore 包名 + 证书指纹 |
| `none` | 关闭 | — |

模式通过 `AndroidManifest.xml` 的 meta-data 配置（无需改插件）：

```xml
<meta-data android:name="com.suno2.gstore.webauthn_mode" android:value="browser" />
```

实测（Pixel 4 / Android 13 / GMS 26.25）：

- `app` 模式：webauthn.io 创建通行密钥 → 系统弹层报
  `Failed to get asset links from the relying party, error code 404`
- `browser` 模式：GMS 日志
  `[FidoBrowserApiChimeraService] Rejecting browser request ... certificate (...) is not recognised`
  → `FIDO2_PRIVILEGED_API is not available`

也就是说：WebView → Credential Manager 的链路已打通（能拉起系统通行密钥界面），
但「任意网站」的通行密钥需要向 Google 申请 privileged browser 白名单
（[申请表单](https://docs.google.com/forms/d/e/1FAIpQLScRuk9tTg0QPfSWl9SbpbIorX8xx2FCXlmoUYftCX2MxG4qyg/viewform)，
提交发布签名证书指纹）。自有域名则可切到 `app` 模式并部署 assetlinks.json。

发布证书 SHA-256（当前测试包）：`00F56FCF376C4C212B5CA537C94BDB960123808566EF847CE0015ABC15F40AA4`

### Passkey 闪退排查（2026-11-28）

- Dropbox 里唯一一条 `com.suno2.gstore` 的 tombstone 是 **09:13** 的
  `assertion failed: previous.is_none()`（下载启动前台服务导致 rhttp 二次
  初始化），该问题已在 `rhttp eecda0e` 修复；之后的构建没有新的 tombstone。
- 复测（重启设备后）：`webauthn.io` → Register / Authenticate，应用进程
  保持存活，只有 GMS 拒绝：
  `Rejecting browser request ... certificate (...) is not recognised`，
  WebView 收到 `FIDO2_PRIVILEGED_API is not available`，页面显示失败提示。
- 设备重启前曾出现多次 `system_server_wtf`（GMS fonts/chimera provider 超时
  20s+，caller 为本应用），说明当时 GMS 处于异常状态，passkey 依赖 GMS，
  这种情况下会表现为卡死/被系统回收。重启后恢复正常。
- 加固：插件里 `setWebAuthenticationSupport` 的调用已包 try/catch，
  provider 抛异常不会升级为应用崩溃。

### 地址栏改为键盘上方内联输入条（2026-11-28）

点击导航头不再弹底部 sheet，而是：

- 页面底部（Scaffold 随键盘缩小）出现一条 **输入条**：地球图标 + 输入框 + 「→」打开按钮
- 输入关键词时的必应建议显示在 **输入框上方**（同一个组件内，向上展开）
- 点建议 / 点「→」/ 键盘回车都会提交；点击页面遮罩或按返回关闭
- 输入网址（含 `.` 且无空格）不请求建议
- 移除旧的 `showWebInputSheet` 底部弹层

测试：`test/web_address_bar_test.dart`（建议位于输入框上方、点建议提交、
箭头提交、网址不请求建议）。

### 地址栏 Chrome 化细节（2026-11-28）

- 输入框右侧增加 **清除 X**（有内容时显示，清空后隐藏并保持焦点）
- **底部安全区**：键盘弹出时不叠加导航栏 inset，键盘收起时补 `viewPadding.bottom`，
  避免多出一截空白
- **打开动画**：输入条从下方 28px 滑入 + 淡入（200ms easeOutCubic），
  页面同时上推 10px（`AnimatedPadding`）

### Passkey 闪退根因与修复（2026-11-28）

日志（Pixel 4 / WebView beta）：

```
FATAL EXCEPTION: main
java.lang.SecurityException: uid 10483 does not have
    android.permission.CREDENTIAL_MANAGER_SET_ORIGIN
  at android.credentials.CredentialManager.createCredential
  at WV.x1.t(...)   // WebView WebAuthn
```

`WEB_AUTHENTICATION_SUPPORT_FOR_BROWSER` 让 WebView 以「浏览器」身份调用
`CredentialManager.createCredential(origin=...)`，该 API 需要签名级权限
`android.permission.CREDENTIAL_MANAGER_SET_ORIGIN`。普通应用没有这个权限，
框架直接抛 `SecurityException`，异常从 Chromium 的 JNI 回调冒到主线程 →
应用闪退（之前 GMS 拒绝时没崩，是因为那条路径先返回了错误，没有走到这里）。

修复（双层）：

1. 插件在解析模式时检查该权限，未授予则自动从 `browser` 降级为 `app`，
   不会再抛 SecurityException；
2. 应用 manifest 默认值改为 `app`：

```xml
<meta-data android:name="com.suno2.gstore.webauthn_mode" android:value="app" />
```

`app` 模式只对在 `assetlinks.json` 中登记了本应用的站点生效（不会崩溃，
未登记时弹「Failed to get asset links」）。`browser` 模式保留给将来获得
特权权限/Google 白名单的构建。

> 2026-12-01 更正：`CREDENTIAL_MANAGER_SET_ORIGIN` 在 AOSP（Android 14/15/16）
> 是 **normal** 级权限，manifest 声明即在安装时授予，不需要特权签名。已在
> manifest 声明并默认切回 `browser` 模式，详见文末「WebAuthn 恢复 browser 模式」。

### 注册为浏览器候选 / 接收外部链接（2026-11-28）

MainActivity 增加两组 intent-filter：

```xml
<!-- 链接点击 → 可选择用 GStore 打开 -->
<action android:name="android.intent.action.VIEW" />
<category android:name="android.intent.category.DEFAULT" />
<category android:name="android.intent.category.BROWSABLE" />
<data android:scheme="http" />
<data android:scheme="https" />

<!-- 分享文本 → 自动提取里面的链接打开；没有链接则提示 -->
<action android:name="android.intent.action.SEND" />
<data android:mimeType="text/plain" />
```

- Kotlin 通过 `gstore/browser_intent` EventChannel 把 URL 推给 Dart；
  Dart 侧 `BrowserIntents.start()`（runApp 之后）监听并用 `appRouter.push`
  打开内置浏览器；首帧前到达的 URL 走 post-frame 回调。
- 冷启动只消费一次 intent（`savedInstanceState == null`），避免旋转重复打开；
  热启动走 `onNewIntent`。

**与 Bitwarden/Passkey 的关系**：注册为浏览器（intent-filter）只影响
「用谁打开链接」和分享入口，**不会**授予
`CREDENTIAL_MANAGER_SET_ORIGIN`（签名级权限，system_server 校验），
因此不会让 WebView 的第三方站点 passkey 变得可用；那条路仍取决于
assetlinks（app 模式）或 Google 的 privileged browser 白名单。

### 可定制主页（本地 HTML / 在线主题，2026-11-28）

主页是一个**独立的 HTML 文件**，不是 Flutter 页面；这样用户可以换成在线主题
或自己写的本地页面，而不需要改 App。

- `assets/web/home.html`：自包含（内联 CSS/JS，CSP 只允许 https 图片与内联
  样式/脚本）。首帧主题由 Dart 把 `ColorScheme` 映射成 CSS 变量后替换
  `<!--__GS_THEME__-->` 注入；运行时切主题调用
  `window.__gstoreHome.setTheme({dark, css})`。
- 加载方式：内置主页用 `loadData` + `baseUrl = https://gstore.home`，
  不打开 `file://` 权限；`historyUrl` 让「后退」能从站点回到主页。
- 数据通道 `gstoreHome`：`data` / `address` / `open` / `bookmarks` /
  `history` / `settings`。`data` 返回常用网站（按 host 聚合历史、按访问次数
  排序）、书签、搜索引擎名和主题变量。
- 来源模型：`WebHomeConfig{mode: builtin | online | local}` + `WebHomeStore`。
  在线主题填写 URL；本地 HTML 用 `file_picker` 选择后复制到
  `ApplicationSupport/web_home/home.html`（provider 返回的缓存路径会被清理）。
- 只有 `local` 模式才打开 `allowFileAccess`，且 `shouldOverrideUrlLoading`
  只放行主页自身路径的 `file://`；远程页面无法借机读取本地文件。
- 没有传 `url` 打开 `/GStore/webView` 就是新标签页；AppBar 增加「主页」按钮。
  主页上收藏 / 复制链接 / 页内工具自动禁用，夜间反色不作用于主页。

### 用户脚本 / Tampermonkey 兼容子集（2026-11-28）

- 模型 `WebUserScript` + `WebUserScriptStore`（`web_userscripts_v1`）。
- 解析 `// ==UserScript==` 元数据：`@name/@namespace/@version/@description/
  @author/@icon`、`@match/@include/@exclude`、`@run-at`、`@grant`、`@require`。
- `@match` 编译成正则（Dart 判断「本页用了哪些脚本」与注入脚本共用同一份
  source）；`@include` 支持 `/regex/` 与 glob；`@exclude` 命中直接不注入。
- 安装：`.user.js` 的**导航 / 下载 / 地址栏 / 外部链接**都会被拦下，抓取后弹确认
  （名称、版本、匹配站点、GM 权限）。同 `namespace + name` 视为更新，保留启用
  状态与 GM 存储值。`@require` 在安装时抓取并拼进 prelude。
- 注入：`UserScript(AT_DOCUMENT_START, allowedOriginRules = 由 @match 推导)`。
  每个脚本一枚随机 token，只出现在闭包里；桥 `gstoreUserscript` 用 token
  反查脚本，页面 JS 拿不到 token，也就无法借 `GM_xmlhttpRequest` 带 Cookie 发请求。
- GM 支持：`GM_addStyle / GM_getValue / GM_setValue / GM_deleteValue /
  GM_listValues / GM_log / GM_notification / GM_openInTab / GM_setClipboard /
  GM_xmlhttpRequest / GM_info / unsafeWindow`；`GM_registerMenuCommand` 暂为空实现。
  `GM_xmlhttpRequest` 会带上 WebView 里该站点的 Cookie。
- 不支持：Chrome 扩展（.crx / `chrome.*`）、`@resource`、自动更新。
- UI：导航头收藏按钮换成「本页脚本」（角标 = 本页启用的脚本数），面板里可直接
  启停；管理页 `/GStore/webViewUserscripts` 支持从链接安装、启停、详情、查看代码、
  删除。收藏入口移到「更多」宫格（第 11 格）。
- 冷启动深链修复：GoRouter 把 http(s) 开头的初始路由重定向回首页，避免
  「用 GStore 打开链接」时先出现 Page Not Found。

### 多标签页（2026-11-29）

- `WebPage` 变成标签页外壳：每个标签页是独立的 `BrowserTabPage`（自己的
  WebView / 地址条 / 页内查找 / 用户脚本注入状态），统一放进
  `IndexedStack(sizing: StackFit.expand)` 保活。
- 底部工具栏中间的方框数字按钮（Chrome 同款）打开 `showBrowserTabsSheet`：
  2 列卡片 + 缩略图 + 新建；关闭最后一个标签页会退出浏览器回到首页。
- 缩略图在切换前用 `takeScreenshot` 抓（隐藏的 WebView 抓不到图）。切换
  不重建 WebView，滚动位置与表单状态保留。
- 内存：同时保活上限 5 个，超出按 LRU 挂起（保留标签页与缩略图），切回时按
  上次 URL 重新加载；主页标签页挂起后恢复成主页而不是 `gstore.home`。
- 浏览页路由改成零时长转场：整页滑动会让 platform view 每帧搬运，退出时掉帧；
  浏览器本身也是瞬时切页的观感。
- 踩坑：底栏中间原来用 `Expanded(Center(...))`，`Center` 会吃满可用高度，
  把整条 bottomNavigationBar 撑到全屏（按钮跑到屏幕中间）。改成
  `Align(heightFactor: 1)` 后高度回到 48。

### 导航头精简 / 手势入口（2026-11-29）

- 收藏、复制链接、主页三个按钮从导航头移除：
  - **长按标题（链接）** 复制当前地址，短按仍打开地址栏；
  - **长按底部标签计数** 回到主页；
  - 收藏入口保留在「更多」宫格。
- 用户脚本按钮只在**当前页命中且启用**脚本时出现；图标换成扩展拼图 + 数量角标。
  「本页脚本」面板补上左右内边距（`contentPadding`），不再贴边。
- 设置页返回时重新加载用户脚本，管理页里刚启用的脚本会立刻反映到导航头。
- 用户脚本单文件上限从 1MB 放宽到 **8MB**（解析与抓取两处），真实脚本超过 1MB
  的情况不少；再大的话建议后续改成落文件而不是 SharedPreferences。

### 主页 favicon 缓存 / 系统返回（2026-11-29）

- `WebFaviconStore`：按 host 抓 `https://host/favicon.ico`，校验 `content-type`
  （缺失时看文件头）后落盘 `ApplicationSupport/web_favicons/<fnv>.bin`，索引放
  prefs；正缓存 7 天、失败缓存 1 天，`www.` 前缀归一化共用一份。
- 主页不再直连站点取图标：Dart 命中缓存后以 data URI 下发，页面用
  `item.icon` 渲染；没命中的每批 3 个并发补抓，抓到就
  `__gstoreHome.setIcon(host, dataUri)` 替换首字母块。
- 系统返回改为页面历史优先：`PopScope(canPop: false)` + 手动分发。
  地址条开着先关地址条；否则 `canGoBack` 就 `goBack`；都没有才退出浏览器。
  底部「后退」按钮和系统返回现在语义一致。

### 下载保存位置 / 阅读模式 / 二维码（2026-11-29）

- **下载位置**：`WebDownloadLocation{target: 应用下载目录|自选文件夹, treeUri, label, askEachTime}`
  + `WebDownloadLocationStore`。浏览器设置里新增「下载」卡片（默认位置、每次询问开关）。
- 浏览器下载默认每次弹「保存下载」：文件名/大小、应用下载目录、自选文件夹（SAF）、
  「记住这个位置」；勾选记住后写入默认位置并关闭询问。
- SAF 走已有 `gstore/saf_workspace` 通道：新增 `writeFileFromPath`（64KB 缓冲流式拷贝，
  不把整文件读进内存）。下载本体仍落在应用目录（下载中心/FileProvider 依赖它），
  完成后再异步复制一份到所选文件夹，重名自动加 ` (1)`。
- 新增 `WebDownloadSaver` 单例监听任务完成；页面关掉也不影响复制。
- **阅读模式**：抽出正文（`webViewContentTextScript(readable: true)`）后用原生阅读页
  `/GStore/webReader` 展示，可选中复制全文；正文 <120 字符时提示不可用。
- **二维码**：当前页面 URL 生成二维码弹层（浅底，保证可扫），可复制链接。
- 修复「更多」宫格第二页：固定 5 列 × 2 行，不满时补空槽位，单个图标不再被
  `Expanded` 拉满整行。

### 底层能力补齐：打印 / 保存网页 / 清站数据 / 资源嗅探（2026-11-29）

- **打印 / 导出 PDF**：`InAppWebViewController.printCurrentPage()` 交给 Android
  PrintManager，打印面板里可直接「另存为 PDF」。
- **保存网页**：`saveWebArchive()` 落 MHTML 到 `ApplicationSupport/browser_saves/`，
  完成提示里可直接「保存到文件夹」（复用 SAF 复制，重名自动加序号）。
- **清除本站数据**：`CookieManager.deleteCookies(url, path:'/')` +
  `WebStorageManager.deleteOrigin(origin)`，只清当前站点，清完自动 reload；
  确认弹层用 `isDangerous: true`。
- **资源嗅探**：不再一行塞完整 URL。按扩展名归类（图片/视频/音频/文件），
  顶部 ChoiceChip 过滤，每行显示**文件名** + 类型 + host/目录，复制按钮保留。
- **favicon**：`/favicon.ico` 失败后解析首页（最多 256KB）里的
  `<link rel="icon">` / `shortcut icon` / `apple-touch-icon`，相对地址按页面
  resolve，优先位图而不是 svg。

### 标签页会话持久化 + 缩略图降采样（2026-11-29）

- **会话持久化**：`BrowserSessionStore`（prefs JSON）保存每个标签页的
  URL/标题/活动索引，缩略图落盘 `ApplicationSupport/web_tabs/`。
  退出浏览器、切后台被杀后重新打开会恢复；外部链接会在恢复的会话之上追加
  一个新标签页并激活它。
- **恢复策略**：只让活动标签页真正创建 WebView，其余先标记 suspended
  （保留 URL 与缩略图），点开时再按 URL 重新加载——恢复会话不会一次拉起 N 个 WebView。
- **缩略图**：`takeScreenshot` 原图 1080×1823（PNG 1–3MB，解码近 8MB）；
  现在用 `ui.instantiateImageCodec(targetWidth: 320)` 重新编码，通常 40–100KB。
  切换标签/打开标签页面板前抓图并落盘；内存里只留小图。
- 关掉最后一个标签页、或设置里「清除浏览数据」都会清空会话与缩略图目录。
- **存储选型**：用 Dart（prefs + 文件）。会话只是几 KB 的 UI 状态，只有浏览器
  自己读写；Rust 内核库存的是应用清单/下载/模块这类需要迁移与一致性的事务数据，
  为会话新增 FRB 接口与迁移不划算。以后 AI 助手需要读「当前打开哪些标签页」时再迁。

### 浏览器弹层掉帧分析与优化（2026-11-29）

测量方法：`screenrecord` 逐包间隔（静态页面对比）+ `dumpsys gfxinfo`。基线：
设置页（无 platform view）弹层 0 掉帧；浏览器页「更多」0 掉帧；「标签页」10/15 掉帧
（90th 44ms，9 次 slow draw）。

| 改动 | 原因 | 效果 |
|---|---|---|
| 打开标签页面板时不再 `takeScreenshot` | 截图要渲染整页，和弹层动画抢线程（实测单帧 250ms） | 250ms 尖峰消失 |
| 去掉卡片 `Material(clipBehavior: antiAlias)` | 每卡一个 saveLayer，叠在 WebView 上 draw 直接 40ms+ | slow draw 9 → 1 |
| `GridView(shrinkWrap)` + `SingleChildScrollView` → 两列 Row + AspectRatio | 嵌套 viewport 双 layout | 布局开销下降 |
| `showModalBottomSheet` 动画 250ms → 160ms | platform view 每帧都要重新合成 overlay，窗口越长掉帧越明显 | 动画帧数约减半 |
| 弹层整体包 `RepaintBoundary` | WebView 每帧失效时不再重画弹层 | 90th 34 → 22ms |
| 缩略图延迟到动画结束（220ms）+ capture 后 `precacheImage` | 避免 PNG 解码落在首帧 | 首开更稳 |

结果：标签页面板 5/28 掉帧（18%），50th 15ms、90th 22ms；「更多」保持 0 掉帧。

为什么不用纹理层（`useHybridComposition: false`）：实测弹层动画变顺，但网页滚动出现
200–300ms 停顿，得不偿失。HCPP 需要 API 34 + Vulkan，Pixel 4（API 33）测不到。

### AI 联动 / 新标签页代理 / 标签页与历史检索（2026-11-29）

- **AI 一次性补全**：`AgentService.completeOnce()`（不进对话历史、不挂工具、
  不触发 A2UI），给旁路功能复用当前模型配置；未配置时返回 null。
- **AI 总结当前页**：阅读脚本抽正文（截断 12k 字）→ 总结 → 结果弹层（可复制）。
- **AI 写用户脚本**：描述需求 → 生成带完整元数据的脚本（限定 GM 白名单、
  禁用 chrome.*/@require）→ 统一安装确认 → 安装后自动 reload 验证。
- **`target=_blank` / `window.open` → 新标签页**：内建 document-start 脚本拦点击，
  经 `gstoreOpenLink` 桥交给 shell 在相邻位置开新标签页；内建脚本始终注入。
- **标签页面板**：>3 个标签显示搜索框；「关闭全部」二次确认后清会话并退出；
  关闭后可「撤销关闭」。
- **历史/书签**：>6 条时显示搜索框，按标题/URL 过滤。
- 待办：摄像头/麦克风/定位权限（插件默认 deny，需要运行时权限 + 站点级记忆）、
  blob: 下载、每站点设置、阅读列表。

### 站点级权限 / blob 下载（2026-11-29）

- 权限按 **origin 隔离**：`SitePermissionStore`（prefs）记录每个域名的
  camera/microphone/geolocation = ask/allow/deny，默认 ask；App 有系统权限
  不代表网站能用。
- `onPermissionRequest` / `onGeolocationPermissionsShowPrompt` 先查站点决定：
  ask → 弹「网站权限」确认（可记住）；allow → 再申请 Android 运行时权限
  （`gstore/site_permissions` 通道）；deny → 直接拒绝，不弹系统框。
- 浏览器设置 → 网站权限：按域名列出/清除；manifest 新增 RECORD_AUDIO、
  ACCESS_FINE/COARSE_LOCATION（CAMERA 原本就有）。
- **blob: 下载**：document-start 脚本拦截 blob 链接，fetch 后按 300KB base64
  分片回传 `gstoreBlobChunk`，Dart 重组写盘；>20MB 提示不支持；默认位置是
  SAF 时复制过去。
- 实测：permission.site 摄像头允许后变绿、记住后不再弹；麦克风在本机受系统
  权限状态影响未完全验证。

### 模型流中断的恢复（2026-11-29）

- 现象：`Error in streaming: ClientException: Connection closed while receiving
  data`（OpenAI 兼容网关中途关闭 SSE 长连接）。
- `_generateStep` 现在：流式请求失败最多重试 2 次（600ms 间隔，重试前清空
  半截输出避免重复）；仍失败则改用**非流式**请求拿完整结果。
- 可重试判定：connection closed/reset/terminated、ClientException、
  SocketException、broken pipe、error in streaming、timeout、502/503/504。
- 用户文案：断流 → 「网络连接被网关中断（长连接被关闭），已自动重试…」，
  不再只显示 "Bad state"；429/超长上下文/401 也有专门提示。
- 网关侧建议：nginx 反代关掉 `proxy_buffering`，`proxy_read_timeout` 调大
  （≥300s），new-api 的上游超时同步调大。

### WebAuthn 恢复 browser 模式并声明 origin 权限（2026-12-01）

之前判断 `CREDENTIAL_MANAGER_SET_ORIGIN` 是 `signature|privileged`、普通包拿不到，
因此默认退回 `app` 模式。复核 AOSP `core/res/AndroidManifest.xml`
（android-14.0.0_r1 / 15 / 16）后确认：该权限是 **`normal`** 级，只要 manifest
声明，安装时即授予；`CREDENTIAL_MANAGER_SET_ALLOWED_PROVIDERS` 同样是 normal。

- manifest 新增 `<uses-permission android:name="android.permission.CREDENTIAL_MANAGER_SET_ORIGIN" />`；
- `com.suno2.gstore.webauthn_mode` 默认值改回 `browser`；
- 真机（Pixel 4 / Android 13 / WebView 151.0.7922.18）验证：webauthn.io
  注册/认证可用。该机型系统未定义此权限，插件实际走的是降级后的 `app` 路径，
  因此这条验证只证明整条链路可用，不等于 `browser` 分支在 Android 14+ 已放行。

注意：Android 13 及以下系统未定义该权限，`checkSelfPermission` 仍为 DENIED，
插件会自动降级为 `app` 模式（此时依赖 assetlinks）；`browser` 模式的实际能力
在 Android 14+ 才完整。另外 Google Password Manager 处理第三方站点凭据仍可能
要求其自身的浏览器白名单，换 provider（如 Bitwarden）时以该 provider 的名单为准。
