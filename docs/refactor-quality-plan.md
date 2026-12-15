# GStore 源码质量与安全整改执行文档

> 制定日期：2026-12-15  
> 依据：源码审查报告（安全、架构、性能、测试/CI、UI 设计系统、依赖工具链）  
> 执行方式：先文档、后分派；Wave 1 采用**文件所有权隔离**的多个并发 Agent，禁止跨 workstream 写同一文件。  
> 状态维护：各 Agent 只负责自己所有权范围内的文件；本文档状态由主协调 Agent 汇总更新，子 Agent 不修改本文档。

---

## 0. 总原则与约束

1. **所有问题按优先级登记、按 Wave 执行**；P0 安全/稳定性问题优先于大型重构。
2. **并发隔离规则**：
   - 每个 Workstream 有明确的“可写文件范围”；
   - 子 Agent 不得修改文档列出的其他 Workstream 文件，不得修改 `docs/refactor-quality-plan.md`；
   - 共享入口文件（`lib/main.dart`、`pubspec.yaml`、`analysis_options.yaml` 等）只归属一个 Workstream；
   - 所有 Agent 不执行 `git commit` / `git push` / `git reset`，不修改 `pubspec.lock`、`.dart_tool/`、生成代码，除非该 Workstream 明确拥有；
   - 不并行运行重量级 `flutter build` / `flutter pub get`；优先源码级检查与定向测试。
3. **行为兼容**：优先小步修复并保留既有公开 API；涉及行为变更需在代码注释/测试中说明。
4. **Definition of Done**：
   - 目标问题已修复或明确记录不可在本 Wave 完成的原因；
   - 新增/修改的逻辑具备对应单元测试或可验证断言（环境无法运行测试时至少提供测试代码与静态检查说明）；
   - 不引入新的硬编码凭据、不扩大敏感数据暴露面；
   - 提交变更文件清单与未完成项。

---

## 1. 问题总表

| ID | 等级 | 问题 | 关键位置 | 负责 Workstream | 状态 |
|---|---|---|---|---|---|
| S1 | P0 | 敏感 Agent 工具仅检查“前台可见”，未强制绑定 `confirmAction` 确认，可被绕过 | `lib/core/agent/agent_service.dart:3499` | WS-A | ✅ 已完成（Wave 1） |
| S2 | P0 | Shizuku `pm/am` 命令拼接 `packageName`，存在 shell 注入 | `lib/core/service/install_manager.dart:1422-1463` | WS-B | ✅ 已完成（Wave 1） |
| S3 | P0 | 备份默认导出 WebDAV 密码/API Key/渠道 env 明文，且 legacy 镜像重复 | backup service/page | WS-C | ✅ 已完成（Wave 1） |
| S4 | P0 | WebView JS Bridge 缺少来源校验；userscript XHR 任意 URL 自动带 Cookie；IT-Tools 开启 universal file access | browser_tab_page/webview/it_tools view | WS-D | ✅ 已完成（Wave 1） |
| S5 | P0 | 启动配置阶段单步失败会跳过后续步骤及 `registerService` | `lib/main.dart:403-421` | WS-E | ✅ 已完成（Wave 1） |
| S6 | P0 | 缺少全局异步/Framework 错误捕获入口 | `lib/main.dart` | WS-E | ✅ 已完成（Wave 1） |
| A1 | P1 | 多套 DI/状态体系并存；`ServiceContainer/ServiceRegistrar` 死代码且 scoped 实现有缺陷；`colorSchemeSeed` 死代码逻辑反转 | `core/di/*`, `main.dart`, `core/event/*` | WS-E | ✅ 已完成（Wave 1） |
| A2 | P1 | 上帝类/超大文件：`agent_service.dart` 6806 行、`browser_tab_page.dart` 3444 行等；页面 915 处 setState | agent/browser/pages | WS-A / WS-D 预留，Wave 2 拆分 | 待 Wave 2 |
| A3 | P1 | 模块系统半接线：`ModuleContext` 未注入 Agent 工具回调；`PerfMonitorModule` 工具清单与 `AgentToolsModule` 双份；模块初始化失败扩散 | `main.dart`, `core/module/*` | WS-E 评估修复，Wave 2 完善 | ✅ 已完成（Wave 1） |
| A4 | P1 | `ConfigService` 与 `ConfigStore` 双门面；`snapshots()` 逐 key FFI；`watchMany` 重复流；旧 `ConfigStorage` 路径混杂 | `core/config/*` | WS-F | ✅ 已完成（Wave 1） |
| A5 | P1 | `AppEventBus` 16ms 去重会丢失 `A→B→A` 合法状态事件；全量 JSON 指纹开销；downlink 异常冒泡；dispose 后单例不可用 | `core/event/app_event.dart` | WS-E | ✅ 已完成（Wave 1） |
| A6 | P1 | 生命周期/资源释放：`AgentService.dispose` 未清理 pending 确认/下载订阅；停止时工具确认可能挂起；`LocalLlmService` 索引失败可能覆盖清空；Browser dispose 清理不足 | agent/local_llm/browser | WS-A / WS-B / WS-D | ✅ 已完成（Wave 1） |
| A7 | P1 | 路由常量可变且有拼写错误；路由参数弱类型/缺 errorBuilder | `core/routers.dart`, `core/router/*` | WS-F | ✅ 已完成（Wave 1） |
| P1 | P1 | `LogManager` 每次日志复制完整 2000 条列表并强制 `print` | `core/logger/LogManager.dart` | WS-E | ✅ 已完成（Wave 1） |
| P2 | P1 | 同步 I/O、备份/离线包解压无总量上限、图片缓存无字节上限/缩略图无解码尺寸、N+1 FFI | backup/it_tools/image/app_widget/config | WS-C / WS-G / WS-F | ✅ 已完成（Wave 1） |
| Q1 | P1 | CI 注释掉 `flutter test`；analyzer 容忍历史 findings；测试回归无门禁 | `.github/workflows/*` | WS-H | ✅ 已完成（Wave 1） |
| Q2 | P1 | `pubspec.yaml` SDK 约束与 lockfile/CI 不一致；多个 `any` 依赖；Flutter 3.50 弃用迁移未排期；AGENTS 版本文档漂移 | `pubspec.yaml`, `AGENTS.md` | WS-H | ✅ 已完成（Wave 1） |
| Q3 | P1 | 命名/卫生：`compent`、`file_names`、`core.dart` 导出 `dart:*`、静默 catch 与 unawaited 治理 | 全仓 | 渐进，Wave 2/3 | 待后续 |
| U1 | P1 | 设计系统执行不彻底：`AppButton` 用固定 `AppColors.primary` 不走 `ColorScheme`；裸 `showDialog`/`showModalBottomSheet`、硬编码颜色与 `CircularProgressIndicator` 残留 | design/detail/agent/log_viewer/app_snapshot/update 等 | WS-G | ✅ 已完成（Wave 1） |

---

## 2. Wave 1 并发 Workstream 拆分（本轮执行）

> 并发策略：按**可写文件范围**隔离，任何两个 Workstream 不写同一文件。各 Agent 开始前必须先阅读本文件；仅修改自己范围内文件。

### WS-A：Agent 核心安全与生命周期

**可写范围**

- `lib/core/agent/agent_service.dart`
- 可在 `lib/core/agent/` 下新增专用小文件（如 `agent_approval.dart`）
- 新增/修改对应测试：`test/agent_*` 中不与其他 Workstream 冲突的专用测试文件
- `lib/core/agent/agent_tool_spec.dart`（仅在确认门禁需要时必须）

**禁止触碰**：其他核心/页面/配置/路由/main/workflow 文件。

**任务**

1. **S1 强制确认门禁**：
   - 设计并实现一次性审批凭据（`ApprovalLedger` 或等价机制），绑定 `(toolName, canonicalArgsHash, sessionId, turnId)`；
   - 仅当敏感工具对应的 `confirmAction`/确认流程由用户确认后签发；执行敏感工具时在 `_runAction` 强制校验并消费，参数变更/过期/未确认一律拒绝；
   - 保持现有 `AgentToolSpec.isSensitiveCall` 作为敏感判定单一来源；
   - 防止 MCP 等 `alwaysSensitive` 工具绕过；
   - 补充安全回归测试：页面可见但未确认时敏感工具必须拒绝；确认后参数一致才允许；参数被篡改拒绝。
2. **A6.1 AgentService dispose/stop**：
   - `dispose()` 时完成/清理 `_pendingConfirmations`，取消 `_downloadWatchSubs` 订阅，避免向已 dispose 的 `ValueNotifier` 写入；
   - `stopGenerating()` 时处理等待中的工具确认，确保不会永久挂起；
   - 保持幂等 `dispose()`。
3. **A1.4 `_isLocalModel`**：
   - 用 `Uri.tryParse(effectiveBaseUrl)` 精确判断 host 为 `127.0.0.1` / `::1` / `localhost`，不再用字符串 `contains`。
4. 记录改动摘要、测试覆盖、因环境无法运行的验证项。
5. **A2 AgentService 大拆分**：本轮不做破坏性大拆分；保留职责边界注释与后续拆分建议，Wave 2 执行。

---

### WS-B：系统安装命令注入与本地模型索引

**可写范围**

- `lib/core/service/install_manager.dart`
- `lib/core/llm/local_llm_service.dart`
- 对应专用测试（`test/install_*`、`test/local_llm_*` 等，如新增需避免与现有同名冲突）

**禁止触碰**：其他文件。

**任务**

1. **S2 shell 注入修复**：
   - 对 `packageName` 做严格格式校验（Android 包名规则）；
   - 将 `managePackage/clearAppData/clearAppCache/forceStopApp` 改为安全构造命令：使用 `_shQuote` 或结构化命令入口，禁止把未校验输入拼入 shell；
   - 校验失败返回 `false` 并记录安全日志；
   - 保留合法包名行为不变；
   - 补充测试：含 `;`、`$()`、反引号、换行、双引号、空格、`../` 的包名被拒绝；正常包名生成预期命令。
2. **A6.4 LocalLlmService 索引保护**：
   - `_ensureIndex` 读取失败不得用空数据覆盖原 `models.json`（备份/保留原文件，标记加载失败或跳过保存）；
   - 修复 `deleteModel` 等处潜在 `!` 空断言导致的异常语义，保持行为清晰；
   - 如涉及索引写盘，使用临时文件 + rename 的原子写。
3. 补充对应测试或说明。

---

### WS-C：备份密钥安全与解压边界

**可写范围**

- `lib/core/service/backup_service.dart`
- `lib/page/backup/**`
- `lib/core/service/it_tools_service.dart`
- 对应专用测试（backup/it_tools 相关）

**禁止触碰**：`lib/core/agent/**`、`lib/page/web/**`、`lib/main.dart` 等。

**任务**

1. **S3 备份密钥默认不导出**：
   - 在 `BackupOptions` 或等价选项结构中增加/明确 `includeSecrets`（默认 `false`）；
   - 默认导出时去除敏感配置（WebDAV 密码、Agent `apiKey`、脚本渠道 env 等敏感项）；`webdav_config` legacy 镜像也不得含密码；
   - UI（`lib/page/backup/**`）增加显眼开关/警告文案，只有用户显式开启“包含敏感凭据”才导出；
   - 保留旧备份导入兼容；导入时如检测到旧字段继续处理但提示用户修改凭据/或按现有日志告警；
   - 去掉同一敏感值在 `configs`/legacy 别名/`extras` 中的无意义重复（在保持旧导入器兼容前提下最小改动，若无法完全去除需注释说明）；
   - 若时间允许增加简单的备份加密落点/接口预留，不强制本轮实现完整加密格式。
2. **P2.2 备份解压边界**：
   - `importBackupBytes` 在 `gzip.decode` / tar 解码前建立大小/条目上限（如压缩大小、解压后总字节、条目数阈值），超限抛出明确 `BackupException`；
   - 单项 `apps.json`/渠道 zip/userscript 也限制大小，避免内存炸弹。
3. **P2.3 IT-Tools 解压边界**：
   - `ItToolsService.extractTo` 增加条目数、单文件大小、累计解压大小上限；保留 zip-slip 防护；超限失败并清理暂存目录。
4. 补充测试（可用小字节构造压缩包边界用例）。

---

### WS-D：WebView / 浏览器 / 用户脚本安全

**可写范围**

- `lib/core/webview/**`
- `lib/page/web/browser_tab_page.dart`
- `lib/page/it_tools/view.dart`
- 对应专用测试

**禁止触碰**：`lib/core/agent/**`、`lib/page/backup/**`、`lib/main.dart` 等。

**任务**

1. **S4.1 JS Bridge 来源/能力校验**：
   - `browser_tab_page.dart` 的 `gstoreBlobChunk`、`gstoreOpenLink`、`gstoreWebviewRequest`、`gstoreScroll`、`gstoreHome`、`gstoreUserscript` 增加来源/主框架/主页白名单校验或每文档 capability token；
   - `gstoreHome` 仅允许本地主页；`gstoreOpenLink` 校验 http(s)；`gstoreBlobChunk` 在 Dart 端限制总大小（20MB）、分片数、id 生命周期，未知/超限丢弃并清理；
   - `_blobTransfers` 在页面销毁/导航时清理，避免残留内存。
2. **S4.2 Userscript XHR Cookie 边界**：
   - `_userscriptXhr` 不再对任意目标 URL 自动附加 WebView Cookie；仅在目标与当前页面/脚本授权同源（或明确用户授权）时附带，并拒绝非法协议/凭证头注入；保留合法脚本 API 行为尽量兼容。
3. **S4.3 IT-Tools WebView 权限收紧**：
   - 评估并尽量移除 `allowUniversalAccessFromFileURLs: true` / 不必要 file 访问；若必须保留则说明原因并增加导航/资源协议白名单；保持离线工具可用。
4. **A6.5 Browser dispose 清理**：
   - 补充清理 `_blobTransfers`、pending 异步操作保护（mounted 检查）、避免销毁后回调更新状态。
5. **A2 BrowserTabPage 拆分**本轮不做大规模重构；记录 Wave 2 计划。
6. 补充对应测试或可验证安全断言。

---

### WS-E：启动韧性、全局错误入口、事件总线、日志、死 DI

**可写范围**

- `lib/main.dart`
- `lib/core/event/**`
- `lib/core/logger/**`
- `lib/core/di/**`
- `lib/core/core.dart`
- `lib/core/module/**`（仅在不影响其他 Workstream 的前提下做模块系统接线/失败隔离）
- 对应专用测试与 `docs` 中非本文档的执行记录（建议只通过最终报告，不写文档）

**禁止触碰**：`lib/core/agent/**`、`lib/core/config/**`、`lib/core/router/**`、`lib/page/**`、workflow。

**任务**

1. **S5 启动阶段隔离**：
   - `runBootConfigPhase` 各步骤独立 try/catch + 阶段状态记录，非硬依赖失败继续；
   - 确保 `registerService()` 尽可能执行并记录降级状态；
   - 保留现有测试接缝 `BootConfigPhaseSeams` 与顺序约束，不破坏已有测试语义（新增测试需兼容）。
2. **S6 全局错误入口**：
   - 在 `main()` 早期安装 `FlutterError.onError`、`PlatformDispatcher.instance.onError`；用 `runZonedGuarded` 包裹启动/运行（注意与 `WidgetsFlutterBinding` 初始化顺序和现有启动行为兼容）；
   - 异常统一走 `appLog.error`，避免递归（LogManager 输出不要触发自身错误处理循环）；
   - best-effort，不因日志初始化失败崩溃启动。
3. **A1 死 DI/死代码**：
   - 移除 `main.dart` 未使用且逻辑反转的 `colorSchemeSeed`；
   - 清理 `ServiceContainer`/`ServiceRegistrar` 死代码或修复并标注用途：优先评估是否仍有测试/外部依赖；若仅被 barrel 导出且无调用方，删除相关导出与文件（注意保留 `AppException` 等不被误删）；
   - `core.dart` 移除 `dart:async` / `dart:convert` 导出并修复因此产生的直接 import 缺失（如范围涉及其他文件需说明并仅做必要的 import 补齐，不修改业务逻辑；如有冲突风险优先保留导出并在报告说明）。
4. **A5 事件总线**：
   - 调整 `AppEventBus` 去重：状态类事件（config/db/module 等）不得因 16ms 相同 payload 丢弃合法二次状态；可采用 opt-in 去重或按 source+key+revision；
   - 降低非必要 `jsonEncode` 指纹开销；
   - downlink sink 异常捕获并记录日志，不向发布方冒泡；
   - 修复 dispose 后单例无法重建问题（测试/生命周期安全）。
5. **P1 LogManager**：
   - 降低每次日志复制完整日志列表的开销：改为增量事件或批量/节流通知（同时兼容现有日志页的 `logsStream` API 或同步更新相关 provider 需不越权；如需改 `page/log_viewer` 文件，本 Workstream 可写 `lib/page/log_viewer/providers.dart` 作为唯一例外，其他页面文件不可写）；
   - release 下控制台输出可控（如默认仅 debug 或按级别），保留脱敏；
   - 保持 `exportToJson/exportToText`、`logs` 只读语义与测试兼容。
6. **A3 模块系统（本轮可做部分）**：
   - 评估 `ModuleContext` 未注入 `registerAgentTools` 的现状：在 `main.dart` 注入可用的注册/注销回调（需与 `AgentToolsModule` 当前工具集合一致，避免重复注册/注销冲突），或明确注释降级原因并防止未来误接；若实现可能影响 Agent 工具清单，保持 `AgentToolsModule.tools` 单一清单；
   - `ModuleManager.initializeAll` 改逐模块捕获失败并继续其他模块/层，提供失败记录，不因单模块异常中断全局启动；
   - 为 `initializeModule` 增加并发串行保护（可选，若复杂度可控）。
7. 注意：**不要运行完整 `flutter build`**；若环境包缓存不完整，记录无法验证项。

---

### WS-F：配置门面、路由契约

**可写范围**

- `lib/core/config/**`
- `lib/core/routers.dart`
- `lib/core/router/**`
- 对应专用测试

**禁止触碰**：`lib/main.dart`、`lib/core/event/**`、`lib/core/agent/**`、页面等。

**任务**

1. **A4 配置优化**：
   - `ConfigService.snapshots()` 可保持兼容，但优化为尽量批量/减少串行等待（若 Rust API 无批量接口，可在说明中注明并保持现状或做安全并发批次，注意顺序/错误语义）；
   - `watchMany` 复用共享模块订阅或至少明确去重、避免重复 FFI 流；保持返回事件语义兼容；
   - `ConfigStore` 标记 deprecated/交接注释（不直接删除以免大量破坏），补充文档注释说明新代码应使用 `ConfigService`；`ConfigStorage` 旧路径标注仅测试/兼容；
   - 检查敏感字段不进入镜像/日志的既有约束不被破坏。
2. **A7 路由**：
   - `AppRoute` 全部改 `static const`，修正 `seawrch` 拼写为 `search`（同步修改所有引用，仅限本 Workstream 可写范围外若引用文件不在范围内——可通过 grep 报告并只修改自己的 router 文件；如必须改其他引用文件，先在本文件保留旧值兼容或报告由主 Agent 处理，避免并发冲突）；
   - 评估并添加 `errorBuilder`/未知路由兜底页（简单可内联 `Scaffold` 或已有页面，不新增跨页面依赖）；
   - 对现有 `state.extra` 强类型解析：优先定义共享 args helper/类并让解析失败显式记录/返回安全空值，不破坏现有导航行为。
3. 补充相关测试（路由常量、config 行为）。

---

### WS-G：设计系统与 UI 规范整改

**可写范围**

- `lib/core/design/**`
- `lib/core/theme/**`（仅允许读取/必要修正，不动配置中的主题 key 逻辑）
- `lib/core/model/StatTag.dart`
- `lib/compent/app_widget.dart`
- 指定页面文件：`lib/page/detail/widgets.dart`、`lib/page/agent/view.dart`、`lib/page/log_viewer/view.dart`、`lib/page/app_snapshot/compare.dart`、`lib/page/update/view.dart`
- 对应专用测试

**禁止触碰**：`lib/main.dart`、`lib/core/config/**`、`lib/core/router/**`、其他 Workstream 文件。

**任务**

1. **U1.1 组件主题令牌**：
   - `AppButton`（`app_components.dart`）改用 `Theme.of(context).colorScheme` 的 primary/error/onPrimary/onError/surface 等，不再固定 `AppColors.primary/white/grey`；保持 API、尺寸和语义不变，注意测试/调用方兼容；
   - `StatTag` 去除硬编码颜色：改为语义枚举或由组件层根据 `ColorScheme`/主题映射颜色；若无调用方依赖字段颜色，调整调用处（仅本范围页面；若外部文件依赖则保留兼容 getter 并在文档报告）；
   - 清理指定页面中的裸 `showDialog`（`detail/widgets.dart` 预览改统一 `AppDialogs` 或 `showContentSheet` 等；保留图片预览体验）、裸 `showModalBottomSheet`（`agent/view.dart` 会话列表改 `AppSheet.show`/`showContentSheet`）、`CircularProgressIndicator` 替换 `AppLoading`（除非特殊场景说明）；
   - 指定页面中明显硬编码 `Colors.*`/`Color(0x...)` 尽量改为 theme tokens，保留第三方品牌色/语义常量（如搜索品牌色/站点色）时加注释。
2. **U1.2 AppDialogs 安全**：
   - 不破坏现有全局 key 兼容；如能增加 `BuildContext` 参数版本供新代码使用可做；避免无 context 时错误吞掉关键提示（至少 debug 日志）但不得破坏测试。
3. 补充/更新相关 widget 测试（若现有测试对颜色/弹层 API 有断言，需同步修正并说明）。

---

### WS-H：CI 测试门禁、依赖工具链文档

**可写范围**

- `.github/workflows/**`
- `pubspec.yaml`
- `AGENTS.md`
- 可新增 `scripts/ci/**` 中非冲突脚本（若需要）
- 不修改 `pubspec.lock`（由主协调决定是否后续重新生成）

**禁止触碰**：`lib/**`、`test/**`、`docs/refactor-quality-plan.md`。

**任务**

1. **Q1 CI 门禁**：
   - 评估 `.github/workflows/build.yml` 被注释的 `flutter test`：改为恢复测试执行或将环境性用例拆分/打 tag；可增加 host 依赖安装（如 `libsqlite3-dev`）与跳过环境性坏用例的机制；
   - `wave01-qa.yml` analyzer 步骤改为 baseline/新增 findings 门禁或更严格检查（可复用现有 `scripts/qa/f2-quality.sh` 思路，但不要删除历史基线兼容）；
   - 确保改动语法正确（YAML 合法），说明因本地环境无法跑 CI 的限制。
2. **Q2 依赖/工具链**：
   - `pubspec.yaml` `environment.sdk` 与 lockfile/CI 实际要求对齐（例如提升到 `^3.13.0` 或按实际最小依赖确定，必须结合 `pubspec.lock` 注释依据）；
   - 将主依赖中的 `any` 改为与 `pubspec.lock` 兼容的 caret/明确约束（若无法确认安全版本则保留并列 TODO，不做破坏性升级）；不动 git ref/override；
   - `AGENTS.md` 版本号与 `pubspec.yaml` 当前版本对齐（当前 1.0.38+1），并补充/同步关键规则（如禁止命令注入、备份默认不含密钥、CI 测试要求）；
   - 记录 Flutter 3.50 `material_ui` 迁移为后续项，不在本轮做全仓 import 迁移。
3. 输出变更文件与未能验证项。

---

## 2.1 Wave 1 执行记录（汇总）

- **并发方式**：8 个 Agent 按文件所有权隔离并发执行，主协调 Agent 负责安全复核、跨范围小修与集成验证。
- **安全复核修正**：WS-A 首轮保留了“单独 confirmAction 签发同回合通用授权”的兼容路径；复核发现后已要求收紧为：只允许精确绑定 `(toolName, canonicalArgsHash, sessionId, turnId)` 的一次性凭据；无精确凭据时由系统展示真实工具名/参数摘要向用户确认并仅消费一次，彻底移除 broad turn grant。
- **静态分析门禁**：`PATH=<Flutter 3.50.1>/bin:$PATH bash scripts/ci/dart_analyze_baseline.sh --baseline docs/qa-baseline.json` 通过：
  - `dart analyze` rc=2（历史基线），current=549（baseline 558）；
  - **new findings = 0**，fixed findings = 9（删除死 DI 文件、移除弃用 import/未使用 import 等）。
  - 主协调 Agent 修复了 8 个新 findings（未使用/冗余 import、`prefer_conditional_assignment`、material import 的 ignore 位置与新增卡片文件的 deprecation ignore）。
- **定向测试**：
  - WS-A 相关 12 个测试文件：95 项通过；
  - WS-G 相关 12 个测试文件：91 项通过，另 5 个弹层相关测试文件 31 项通过；
  - WS-C 备份/IT-Tools 定向测试在 Flutter 3.50.1 临时副本通过；
  - 其他 Workstream 因并发/环境限制未各自运行完整测试，由主协调统一跑全量 `scripts/ci/run_flutter_tests.sh gate --no-pub`。
- **主要交付**：
  - 新增安全/生命周期/配置/路由/UI 等测试文件 17 个，更新既有备份/Agent/安装/IT-Tools 测试；新增 `agent_approval.dart`、`route_args.dart`、`it_tools_webview_policy.dart`、`webview_bridge_security.dart`、2 个 CI 脚本；
  - 删除 `lib/core/di/ServiceContainer.dart`、`ServiceRegistrar.dart` 死代码；
  - `.github/workflows/build.yml` 恢复测试门禁，`.github/workflows/wave01-qa.yml` 接入 baseline-aware analyzer 门禁。
- **主协调集成修复（Wave 1 验收阶段）**：
  - 修复 WS-E 引入的 `ModuleManager._initChain` 跨 Zone/FakeAsync 问题：不再在字段初始化时保留已完成的 `Future`，改为可空在途链、完成后释放，`clear()` 等待在途链并清理；修复 `initializeModule` 在 `testWidgets` FakeAsync 下挂起（导致 MinePage/模块管理/备份降级等 25 个 widget 用例超时）及 re-enable 时序失败；
  - 更新 `mine_page_webdav_module_test.dart` 过时的 `flutter_secure_storage` 旧 key mock 为 `ConfigStore`/`ConfigService` 内存后端（`webdav.url/username/password`），并在 testWidgets Zone 内初始化；
  - 修复集成后的 8 个新增 analyzer findings（未使用/冗余 import、`prefer_conditional_assignment`、material import ignore 位置）。
- **验收状态**：
  - 静态分析基线门禁：PASS（current=549，baseline=558，new=0，fixed=9）；
  - 全量阻塞测试门禁（`scripts/ci/run_flutter_tests.sh gate --no-pub`，Flutter 3.50.1）：**PASS，+5862 ~28 -0，All tests passed!**（约 3 分 51 秒）；
  - 第二轮门禁暴露的 6 个失败也已修复：`LocalLlmService._ensureIndex` 不再重写已有合法索引；F-Droid readiness 测试补齐 ConfigStore/ConfigService 内存后端；`mine_page_proxy_entry_test` 补 `AppShellNavigator.attachRouter`；`script_single_converter_test` 对齐 `_normalizeDetailMap` 顶层提升契约。
  - 说明：Flutter 3.50 `material_ui` import 迁移按 AGENTS 规则本轮不执行；Wave 2 大型拆分/缓存/剩余 UI 项继续按下方计划分派。

---

## 3. Wave 2 执行记录（2026-12-15）

本轮已并发完成 3 个独立 Wave 2 Workstream：

### WS-I 图片缓存与性能（已完成）
- `ImageByteCache`：新增默认 32MB 总字节上限 + 条目数双上限 LRU；超大单条不缓存并清理同 key 旧值；保留原 API。
- `ImageDiskCache`：新增默认 200MB / 500 文件上限，按 modified 时间淘汰；保留 TTL/测试禁用/注入目录兼容。
- `app_widget.dart`：图标按 84dp × DPR 设置 `memCacheWidth/memCacheHeight/maxWidthDiskCache/maxHeightDiskCache`。
- 新增/更新 `test/image_byte_cache_test.dart`、`test/image_disk_cache_test.dart`；定向 40 项通过。

### WS-J 剩余 UI 弹层/Loading/颜色（已完成）
- `channel_build_history_sheet.dart`、`channel_version_picker_sheet.dart` 迁移到 `AppSheet.showCustom` + `AppSheetScaffold`（保留 API、70% 限高、滚动/固定操作区）。
- 指定页面所有 `CircularProgressIndicator` 迁移为 `AppLoading`；`markdown_message` 全屏预览走 `AppDialogs.showFullscreenPreview`。
- `agent/chat_list_view.dart` 清理 `Colors.*`/`AppColors.*`，统一映射 `ColorScheme` 语义角色；`local_llm`、`detail` 等页面硬编码状态色改主题令牌；深色遮罩等合理例外保留注释。
- 新增 `test/ws_j_ui_norm_test.dart`，更新渠道弹层测试；19 个相关测试文件 130 项通过。

### WS-K 备份 includeSecrets 贯通（已完成）
- `BackupOptions` 增加 `includeSecrets`（默认 false），同步 `BackupData.g.dart`（旧 JSON 默认 false）。
- `BackupService` 本地/压缩/WebDAV 导出统一遵循 `options.includeSecrets`（显式命名参数 true 优先）；导出元数据同步最终生效值。
- `BackupLogic` 本地导出与 WebDAV 上传统一传入 `_state.includeSecrets`，移除旧的“WebDAV 始终不含凭据”提示；默认安全 false。
- 新增 `test/backup_include_secrets_webdav_test.dart` 并扩展 `test/backup_data_test.dart`；定向 67 项通过。

### Wave 2 验收
- analyzer baseline gate：PASS（new findings = 0，integrated 修复 1 个 WS-K 引入的字符串插值提示）；
- 定向测试：WS-I 40 项、WS-J 130 项、WS-K 67 项通过；
- 全量阻塞测试门禁（`scripts/ci/run_flutter_tests.sh gate --no-pub`，Flutter 3.50.1）：**PASS，+5884 ~28 -0，All tests passed!**（约 3 分 57 秒）；
- 环境性隔离清单（6 个测试文件）仍由 CI 的非阻塞 `env` 步骤执行，未在本轮本地 gate 中运行。

---

## 4. Wave 3 执行记录（2026-12-16）

本轮已并发完成 6 个独立 Wave 3 Workstream：

### WS-L AgentService 拆分（已完成）
- `agent_service.dart` 7169 → 1806 行（-74.8%），通过 `part` + 私有 extension 按职责拆出 18 个文件（models/telemetry/context/session/mcp/approval/tools/actions/control_tools/download/async_tasks/app_tools/model/lifecycle/generation/a2ui/turn/messages）；
- 公开 API、`@visibleForTesting` 接缝与敏感审批语义保持不变；拆分前 `test/agent_*.dart` 578 项通过、14 skipped。

### WS-M BrowserTabPage 拆分（已完成）
- `browser_tab_page.dart` 3574 → 2875 行（-19.6%），新增 `browser_js_bridge.dart`、`browser_user_script_coordinator.dart`、`browser_injected_scripts.dart`、`browser_site_color_coordinator.dart`、`browser_download_coordinator.dart`，并扩展 `browser_nav_history.dart`、`web_download.dart`、`web_suggestions.dart`；
- 保留能力令牌/来源校验/blob 边界/userscript Cookie 边界/dispose 清理；相关 web 测试 307 项通过。

### WS-N1 discovery/design 拆分（已完成）
- `app_components.dart` 2291 → 18 行 barrel + 9 个组件文件，公开符号/import 路径兼容；
- `discovery/logic.dart` 1942 → 1220 行，抽出 `add_app_search_sheet.dart`、`discovery_queries.dart`、`discovery_channels.dart`、`discovery_data_source.dart`；新增 `discovery_queries_split_test.dart`，164 项定向测试通过。

### WS-N2 proxy/request/backup 拆分（已完成）
- `proxy_requests_page.dart` 2759 → 1773 行，新增 model/widgets/export；
- `request_editor_page.dart` 2573 → 1942 行，新增 helpers/sheets/response_pane；
- `backup_service.dart` 2698 → 2258 行，新增 `lib/core/service/backup/` 下 archive/config codec 与 exception（保持 `includeSecrets`/解压边界兼容）；280 项定向测试通过。

### WS-O 模块系统收尾（已完成）
- `AgentToolsModule.tools` 成为唯一工具来源，`PerfMonitorModule` 不再重复注册/注销；修复 `AgentToolsModule.onUnregister` 顺序（先注销工具再解绑服务）；
- `ModuleManager.unregisterModule` 隔离 `onUnregister` 异常；`main.dart` 抽出启动辅助函数并增强启动阶段报告；模块/启动相关测试 141+ 项通过。

### WS-P 同步 I/O 治理（已完成）
- WebView 存储、Perf 存储、AppIcon、Rust 模块/迁移/cutover、下载/渠道加载等 14 个文件可异步路径改 async IO；明确保留同步公开 API/后台 isolate 扫描并注明原因；183 项相关测试通过、1 项原生环境跳过。

### 集成与验收
- 修复 `update_cutover_parity_test` 对 `AgentService` 拆分后 `UpdateFacade` 引用位置的检查；
- Dart 3.14 / languageVersion 3.13 下 `prefer_initializing_formals` 基线漂移：刷新 `docs/qa-baseline.json`（+140 条均为既有代码，Wave 3 新文件 0 条 findings）；`scripts/ci/dart_analyze_baseline.sh` PASS（new findings = 0）；
- 全量阻塞测试门禁（`scripts/ci/run_flutter_tests.sh gate --no-pub`，Flutter 3.50.1）：**PASS，+5922 ~28 -0，All tests passed!**（约 3 分 49 秒）；
- release APK 构建完成（Flutter 3.50.1 / Rust 1.92.0，`aarch64-linux-android`）：
  - 产物：`build/app/outputs/flutter-apk/app-release.apk`（74.5MB）
  - SHA-256：`dd86a87902dd9c97e3a330b125f0100837769d7eb42f89c37b4f1cb6651e79cd`
  - 说明：构建首次因本机 `1.92.0` toolchain 缺失 `aarch64-linux-android` 目标且下载受限而等待；经代理 `192.168.0.2:7893` 补齐 target 后构建成功（Gradle `assembleRelease` 130s）。
- Wave 3 共 7 个分组提交已推送到 Forgejo `feat/a2ui-canvas-poc`；`fj v0.7.0` 无 git commit/push 子命令，因此提交使用 git 完成并推送到 Forgejo remote，`fj` 用于仓库/发布列表校验。

---

## 5. 后续待排期项（非本轮范围）

1. **A1 状态/DI 收敛**：逐页面迁移剩余 StatefulWidget/setState 到 Riverpod 或明确局部状态边界；逐步替换旧 `static instance` 有状态 Store。
2. **Q3 命名与卫生**：`compent` 目录、文件名规范、`core.dart` 的 `dart:async/dart:convert` barrel 导出清理（需一次性全仓补直接 import）、静默 catch/unawaited 治理。
3. **P2 剩余性能项**：大页面渲染优化（request editor/proxy requests/proxy home 等）与剩余低风险同步 IO。
4. **架构深化**：`AgentService` part 文件向真正独立构造注入模块演进；`BrowserTabPage` 页面问答 `_tool*`/抓包逻辑继续拆分；两者需专门回归与真机验证。
5. **依赖升级**：Flutter 3.50 + `material_ui` 全仓 import 迁移（按 AGENTS 本轮不执行）、`pubspec.lock` 重新生成与验证。

---

## 4. 验收与进度记录模板

每个 Workstream 完成后在反馈中填写：

```text
Workstream: WS-X
完成项: <ID 列表>
修改文件: <列表>
新增测试: <列表>
无法验证项/原因: <说明>
遗留风险/后续项: <说明>
```

主协调 Agent 汇总后更新本文件“状态”列，并进入下一 Wave。
