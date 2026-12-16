# 原生模块路由守卫与准备中转页

## 交互目标

打开强依赖原生模块的页面时，不再在旧页面上方弹出全局「模块安装中」横幅；而是由
路由守卫拦截到独立准备页，展示模块用途、体积、下载/加载进度，准备完成后自动进入
目标页。

## 组成

- `lib/core/router/module_route_guard.dart`
  - `appRouteModuleRequirements`：顶层路由 → 所需模块的集中声明；
  - `moduleRouteRedirect`：**纯同步**的路由中间件判断（只读内存快照，绝不在
    `redirect` 内 await 下载/加载）；
  - `ModuleRouteHandoff`：一次性 token 交接，保留原始 location/query 与
    `state.extra`，避免 `redirect` 返回字符串时丢失 `extra`。
- `lib/page/module_prepare/view.dart` + `AppRoute.modulePrepare`
  - 订阅 `ModuleBootstrap.states` 展示阶段/进度；
  - 驱动 `ModuleBootstrap.prepareRouteModule`；
  - 成功后 `pushReplacement` 回目标页并恢复 `extra`；
  - 失败/拒绝停留当前页支持重试/返回；中途返回后底层下载继续，由顶部横幅接管。
- `lib/core/rust/ModuleProgressOwnership` + `ModuleInstallBanner`
  - 准备页等前台视图通过 `begin(module)` / `end(module)` 接管模块进度展示，
    顶部横幅过滤被接管的模块，避免同一进度重复出现。
- `ModuleBootstrap.prepareRouteModule` / `isReadyForRoute`
  - `download`/`repo` 走 `ensureMounted`（不创建默认 Dart 实例）；
  - 其它模块走 `acquire`（缓存默认实例，目标页直接复用）；
  - 路由准备完成后标记该模块为 route-prepared，目标页按自定义身份键创建实例
    时不再发布 `downloading`/`initializing` 状态，避免顶部横幅闪现；
  - `invalidate` 会清除该标记。

## 当前路由映射

| 路由 | 模块 |
|---|---|
| `/GStore/proxy`、`/proxy/captureSettings`、`/proxy/captureCa` | `proxy` |
| `/GStore/fdroidRepo` | `repo` |
| `/GStore/perfMonitor`、`/perfProfiles` | `perf` |
| `/GStore/localLlm` | `llm`（沿用 confirm 策略与统一底部确认弹层） |
| `/GStore/downloadCenter` | `download` |

不整页拦截（动作级按需）：

- `/GStore/qrTool`：仅扫码模式需要 `qr`，生成二维码模式不需要；扫码视图在前台时
  将 `qr` 登记为前台接管，避免顶部横幅。
- `/GStore/requestDebug`：仅抓包规则功能需要 `proxy`，页面本身可不依赖模块打开。
- `SdkAnalysisPage` / `ApkBrowserPage`（`analyzer`）当前为 `Navigator.push` 页面，
  暂不纳入 GoRouter 路由守卫；后续可迁为 GoRoute 或包装 `ModuleGate`。

## 新增受守卫页面

1. 在 `appRouteModuleRequirements` 登记路由所需模块；
2. 保持目标页可在模块 ready 后正常初始化（不重复触发下载/加载）；
3. 补充对应测试（路由需求声明、未就绪重定向、准备完成后进入目标页）。
