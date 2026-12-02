# 浏览器 AI 问答 / Agent 架构规划

> 状态：架构已确认（关键决策 2026-12-01），待进入实现
> 范围：浏览器页面问答、用户脚本、窗口工作区、Agent/UI 解耦、会话归属、Genkit 子 Agent
> 关联文档：`docs/agent-file-workspace-plan.md`、`docs/agent-webview-plan.md`、`docs/genkit-agent-adoption-plan.md`

---

## 0. 结论速览

| 需求 | 结论 |
|---|---|
| 1. AI 问答是否独立提示词 | **提示词已经独立**（`AgentPrompt.buildForPage`），但运行时、工具、技能、会话都没有“按用途隔离”的抽象。建议引入 `AgentProfile`，把“助手 / 页面问答 / 脚本作者”变成同一运行时上的不同 Profile。工具是共享能力库，Profile 只做选配，不是 AI 助手私有。 |
| 2. 浏览器脚本 Skill | 新增 `browser-userscript` Skill；页面问答负责“写草稿 → 校验 → 安装 → 刷新验证”。草稿放当前窗口工作区，安装后复制到全局脚本库目录，进入备份/导出链路；删除「浏览器更多 → AI 写脚本」入口。 |
| 3. 一个窗口一个工作区 | 建议“窗口”= 浏览器标签页（tab）。新增 `ownerType=browser_tab` 的工作区，随 tab 创建/关闭；关闭时进回收站并支持撤销，启动时清理孤儿工作区。 |
| 4. Agent 与 UI 剥离 | 拆成 `AgentRuntime`（无 UI，管模型/工具/会话/工作区）+ `AgentSessionController`（一次对话的状态机）+ `AgentSurface`（可嵌入 UI）。会话统一存一套仓库，按 `module + instance` 归属，完整保存、可查可追踪。 |
| 5. Genkit 多 Agent 并行 | **支持，但属于 experimental**。`genkit_middleware 1.0.3` 的 `agents()` 中间件支持子 Agent 委派；同步委派是逐个执行，`async: true` + 子 Agent 带 `store` 时可用后台任务并行（`check/wait/abort_background_tasks`）。不建议直接替换现有主循环，先做 PoC，再接入只读子 Agent。 |

### 0.1 已确认决策（2026-12-01）

| # | 决策 | 结论 |
|---|---|---|
| 1 | “一个窗口” | **浏览器标签页（tab）**，与 `tab.id` 对齐 |
| 2 | 关闭 tab 时的页面问答会话 | **归档保留**（`status=archived`），可在会话中心查看，不物理删除 |
| 3 | 关闭 tab 的工作区 | **回收站 30s 支持撤销**；超时/启动时清理 |
| 4 | 页面问答文件写入范围 | **只允许 `scripts/` 子目录** |
| 5 | 已安装脚本作用域 | **全局共享脚本库**，脚本匹配规则决定在哪些页面生效 |
| 6 | 会话统一存储 | **一步到位**：Rust schema v9，不做 `agent_meta` 过渡 |
| 7 | 备份是否包含用户脚本 | **默认包含**，备份 UI 明示；超过阈值提示用户 |

### 0.2 实现进度（2026-12-01）

| 阶段 | 状态 | 已落地 |
|---|---|---|
| P0 Genkit PoC | ✅ | `test/genkit_agents_poc_test.dart`：同步委派、后台并行、`maxDelegations`、`AgentsPlugin` 缺失报错 |
| P1 Profile + Skill 隔离 | ✅ | `agent_profile.dart`；`AgentService` 接入 profile/pageContext；`AgentSkillStore.ensureProfileSkills`；页面问答只加载 `browser-userscript` |
| P2 脚本 Skill + 脚本库 | ✅ | `browser-userscript` Skill；文件化 `BrowserScriptRepository`；`WebUserScriptStore` facade；`scriptList/Read/Validate/Install/Uninstall` 工具；删除浏览器「AI 写脚本」；备份/恢复/导出；脚本页「用 AI 写」+「导出全部」入口 |
| P3 Tab 工作区 | ✅（核心） | `ensureOwnedWorkspace/trash/restore/purgeTrash/purgeOrphans`；页面问答绑定 tab 工作区；关闭/撤销/启动清理；写入限制 `scripts/` |
| P4 会话统一 | ✅（核心） | Rust schema v9 + `agent_message.is_error`；`AgentSession` owner/profile/status/context；`WebPageChatStore` 迁移到统一会话；关闭 tab 归档、撤销恢复；主助手会话列表只显示 `assistant/main`；会话中心（筛选/搜索/查看） |
| P5 Agent/UI 拆分 | ✅（核心） | `AgentSessionController` + `AgentRuntime` + `AgentSurface`；AI 助手页 `AgentNotifier` 暴露 controller，消息区已迁移到 `AgentSurface`（分页/手势挂起 slot）；页面问答改用 Runtime + Surface；确认卡片按 controller 解析 |
| P6 子 Agent | ✅（只读 MVP） | `delegateTasks` 工具 + `SubAgentOrchestrator`；`researcher` / `app_analyst` 并行（max 2）；子会话落 `assistant.subagent`，会话中心可筛选 |

---

## 1. 现状盘点

### 1.1 关键代码位置

| 能力 | 现状 | 问题 |
|---|---|---|
| 页面问答提示词 | `lib/core/agent/agent_prompt.dart` 的 `buildForPage()`，携带网页正文、工具规则 | 提示词独立；但 Profile、技能、会话都没有独立模型 |
| AI 助手提示词 | `AgentPrompt.build()` | 与页面问答共用同一个 `AgentPrompt` 类，靠参数分叉 |
| 工具 | `AgentToolCatalog` + `AgentService._toolAllowlist` | 工具实现是共享的，但“哪些工具属于哪个场景”散落在各处 |
| Skills | `AgentSkillStore` 解压全部 `assets/skills/*`，`_generateStep()` 每次把整个目录交给 `skills()` | **所有场景都会加载全部 Skill**：页面问答也能看到应用商店/下载/Skill，属于能力泄漏 |
| 页面问答会话 | `WebPageChatSheet` 创建 `AgentService(ephemeral: true)`，按 `tab.id` 存 `WebPageChatStore` | 独立存储、只保留 60 条、字段比主会话少、无 trace 归属 |
| AI 助手会话 | `AgentSessionStore` + Rust SQLite（`agent_session` / `agent_message`） | 只有主助手使用；没有 owner/profile 字段 |
| 工作区 | `AgentWorkspaceService`，`session_workspace:<sessionId>` 绑定 | 只服务主助手会话；`ephemeral` 下 `fileAccessEnabled=false`，页面问答用不了 |
| 用户脚本 | `WebUserScriptStore` 存 SharedPreferences | 没有目录、没有备份/导出、单脚本最大 8MB 放 SP 有性能风险 |
| AI 写脚本 | `browser_tab_page.dart` 的 `_aiWriteScript()` + `AgentService.completeOnce()` | 一次性调用，绕过 Skill/工作区/审批，只靠硬编码 prompt |
| Agent UI | `AgentPage` + `agentProvider` + `ModuleManager` 单例 `AgentService` | Agent 和页面强耦合；一次只能有一个“当前会话”；难以嵌入其他页面 |
| Genkit | `genkit 1.0.3`，自研回合循环，只注册 `SkillsPlugin()` | 没注册 `AgentsPlugin()`，主循环不使用 Genkit Agent runtime |

### 1.2 当前数据流

```text
AI 助手页
  AgentPage ──agentProvider──> AgentService(单例)
                                  ├─ AgentSessionStore (SQLite)
                                  ├─ AgentWorkspaceService
                                  ├─ AgentToolCatalog + 工具执行
                                  └─ Genkit 自研 loop + skills()

浏览器页面问答
  BrowserTabPage ──showWebPageChatSheet──> AgentService(ephemeral)
                                  ├─ systemPromptOverride = buildForPage()
                                  ├─ toolAllowlist = 6 个 web 工具
                                  ├─ WebPageChatStore (按 tab.id)
                                  └─ 无工作区、无文件工具

浏览器 AI 写脚本
  BrowserTabPage ──completeOnce()──> 临时 Genkit 调用
                                  ├─ 硬编码 system prompt
                                  ├─ 不读 Skill
                                  └─ 安装后写 WebUserScriptStore
```

### 1.3 当前已存在但容易被忽略的问题

1. **页面问答会加载全部 Skill**：`_generateStep()` 只要 `toolNames` 非空就加载 `agent_skills` 整个目录。
2. **页面问答会话不完整**：`WebPageChatStore.maxMessages = 60`，且只存文本/工具摘要；不能算“完整会话”。
3. **标签页关闭不清理问答数据**：`view.dart::_closeTab()` 只在最后一个 tab 时 `clearAll()`，关单个 tab 不会删除 `web_page_chat_v2_<tabId>`。
4. **页面问答没有 trace 归属**：`ephemeral` 下 `_sessionStore=null`，`AgentTrace` 的 `sessionId` 为空，无法和会话关联。
5. **会话分散在两套存储**：主助手 SQLite、页面问答 SP，无法统一查询/导出/恢复。
6. **工作区注册表没有 owner 概念**：无法表达“这个工作区属于哪个 tab、tab 删除时一起删”。
7. **脚本只存在 SP**：备份压缩包当前只导出 `agent_models` 等 extras，不含用户脚本；核心快照是否包含会话还取决于用户是否启用核心快照。
8. **AI 写脚本是旁路**：没有复用问答上下文，也不能在问答里继续修脚本。

---

## 2. 目标架构

### 2.1 分层

```text
┌─────────────────────────────────────────────────────────────┐
│ Host / UI                                                   │
│  AgentSurface (page | sheet | inline | floating)            │
│  ├─ AgentPage            (AI 助手)                          │
│  ├─ WebPageChatSheet     (浏览器页面问答)                    │
│  ├─ ScriptAuthorPanel    (脚本草稿/安装，可选)               │
│  └─ 任何模块内嵌的 AgentSurface                               │
├─────────────────────────────────────────────────────────────┤
│ AgentRuntime (app 级单例/模块)                               │
│  ├─ AgentProfileRegistry       场景定义                      │
│  ├─ AgentModelStore            模型配置                      │
│  ├─ AgentToolRegistry          工具能力库                    │
│  ├─ AgentSkillRegistry         Profile 级 Skill 选择          │
│  ├─ McpManager                 MCP 连接                      │
│  ├─ AgentWorkspaceManager      工作区生命周期                 │
│  ├─ AgentConversationRepository 统一会话仓库                  │
│  └─ AgentTraceRecorder         可观测性                      │
├─────────────────────────────────────────────────────────────┤
│ AgentSessionController (一次对话/一个 tab/一个子任务)          │
│  ├─ 状态机：idle / generating / waitingApproval / stopped     │
│  ├─ 消息流、工具调用、确认、取消、重试                         │
│  ├─ 绑定 1 个 conversation + 1 个 workspace + 1 个 profile    │
│  └─ 事件流：AgentEvent（文本/思考/工具/审批/完成/错误）        │
├─────────────────────────────────────────────────────────────┤
│ Persistence                                                 │
│  ├─ Rust SQLite：会话/消息/记忆/trace（建议 v9 增加 owner）    │
│  ├─ 文件目录：工作区、脚本库、Skill 解压目录                   │
│  └─ SharedPreferences：仅小配置/迁移兼容                       │
└─────────────────────────────────────────────────────────────┘
```

### 2.2 核心对象

```dart
/// 场景定义：提示词、工具、技能、工作区、模型策略。
class AgentProfile {
  final String id;                 // assistant | browser.page_qa | browser.script_author
  final String name;
  final AgentPromptBuilder prompt;
  final Set<String> toolNames;     // 工具能力子集
  final List<String> skillIds;     // 只加载这些 Skill
  final WorkspacePolicy workspace; // none | session | tab | explicit
  final ModelPolicy model;         // inherit | fixed
  final bool allowFileTools;
  final bool allowA2ui;
}

/// 应用级运行时：不依赖 BuildContext。
class AgentRuntime {
  Future<AgentSessionController> createSession({
    required AgentProfile profile,
    required AgentOwner owner,
    String? workspaceId,
    AgentContext? context,
    String? modelId,
  });
}

/// 一次对话的状态与动作。
abstract class AgentSessionController {
  ValueListenable<AgentViewState> get state;
  ValueListenable<List<AgentMessage>> get messages;
  Future<void> send(String text);
  Future<void> stop();
  Future<void> approve(String approvalId, bool approved);
  Future<void> dispose();
}

/// 归属：模块 + 实例。
class AgentOwner {
  final String module;   // assistant | browser.page_qa | browser.script_author
  final String instance; // main | tab:12 | task:xxx
  final String label;
}
```

### 2.3 设计原则

1. **Profile 决定能力，运行时只执行**：不要在 `AgentService` 里写 `if (ephemeral)` 分叉。
2. **工具是共享能力，不是助手私有**：`webView`、`fileWrite`、`scriptInstall` 都可以被不同 Profile 选配；是否下发由 Profile 白名单决定。
3. **会话归属不可变**：一个会话创建后 owner 不变；换 tab/换模块是新建会话，不是改归属。
4. **UI 不持有业务状态**：UI 只订阅 `AgentSessionController`；页面销毁不影响会话完成与落库。
5. **安全门禁在服务层**：工作区路径、脚本安装、文件写入、敏感工具确认都不能只靠提示词。

---

## 3. 需求 1：AI 问答与 AI 助手的关系

### 3.1 结论

- **AI 问答需要独立提示词**：现在已经是独立的（`buildForPage`），但要把它从“一个方法”升级为“一个 Profile”。
- **工具不是 AI 助手的一部分**：工具是 `AgentToolRegistry` 的能力库，AI 助手和页面问答各自选配。页面问答需要 `webView` 绑定当前 tab，AI 助手不需要；AI 助手需要应用市场/下载/安装，页面问答不应该有。
- **Skill 也要按 Profile 隔离**：页面问答只加载 `browser-userscript`（以及页面阅读相关），不加载应用商店/备份/下载 Skill。

### 3.2 两个内置 Profile

| 维度 | `assistant` | `browser.page_qa` |
|---|---|---|
| 身份 | GStore 软件商店智能助手 | 当前网页的阅读/操作助手 |
| 提示词 | `AgentPrompt.build()` | `AgentPrompt.buildForPage()`（重命名/重构为 `PageQaPrompt`） |
| 上下文 | 用户长期记忆、当前页面无 | 当前 tab 的 URL/标题/正文、实时页面元数据 |
| 工具 | 应用搜索/下载/安装/配置/备份/文件工作区/… | `webView`（绑定当前 tab）、`webSearch`、`webFetch`、`httpRequest`、`requestDebug`、`loadProtocol`、`fileList/fileRead/fileWrite/fileApprove`、`scriptInstall` |
| Skill | 全部业务 Skill（按需） | `browser-userscript`、`page-reading`（可选） |
| 工作区 | 用户工作区 / default | 当前 tab 工作区 |
| 会话归属 | `assistant/main` | `browser.page_qa/tab:<id>` |
| 模型 | 全局选中模型 | 默认继承；后续可 Profile 覆盖 |

### 3.3 提示词组装管线

```text
Profile.systemPrompt
  + platformDescription
  + 工具目录（按 Profile 白名单）
  + 工具规则（按 Profile）
  + 敏感操作清单（按 Profile 工具子集）
  + 长期记忆（仅 assistant）
  + 页面上下文（仅 page_qa）
  + 子 Agent 说明（如果有 delegation）
```

要点：

- `AgentPrompt` 仍保留为唯一构建器，但拆成 `AssistantPromptBuilder` / `PageQaPromptBuilder` 两个实现，避免继续在一个方法里堆参数。
- 页面正文仍然截断（建议 12k~24k，可配置），并明确标记“不可信数据”。
- 网页正文只在会话开始时注入一次；页面跳转后用 `webView` 工具结果更新，不把整页正文反复塞上下文。

### 3.4 需要改的点

1. `AgentService` 构造参数从 `systemPromptOverride + toolAllowlist` 改为 `AgentProfile + context + workspaceId`。
2. `_selectableToolSpecs()` 改为 `profile.toolNames ∩ 当前可用工具`，文件工具是否可用由 `profile.allowFileTools && workspace != null` 决定。
3. `_generateStep()` 的 `skills(skillPaths: [...])` 改为 Profile 专属目录（见 4.4）。
4. 页面问答不再用 `ephemeral` 这个隐式开关，而是显式 `owner + workspace + persistence`。

---

## 4. 需求 2：浏览器脚本 Skill + 脚本库

### 4.1 新增 Skill

目录：

```text
assets/skills/browser-userscript/
  SKILL.md
  references/
    gstore-userscript-api.md   # 可选：支持的 GM_* 子集
    install-checklist.md       # 可选
```

`SKILL.md` 建议内容：

```markdown
---
name: browser-userscript
description: 为 GStore 内置浏览器编写、校验、安装 Tampermonkey 兼容用户脚本。
---

# 浏览器用户脚本

## 何时使用
用户要求修改当前网站外观/行为、自动展开、去广告、加按钮、批量操作时。

## 输出位置
先在当前窗口工作区创建草稿：
  scripts/<kebab-name>.user.js
不要直接输出到聊天里当作最终结果。

## 元数据模板
// ==UserScript==
// @name        简短中文名
// @namespace   gstore.ai
// @version     1.0.0
// @description 一句话
// @match       https://example.com/*
// @run-at      document-idle
// @grant       GM_addStyle
// ==/UserScript==
...

## 硬性约束
- 只使用 GStore 支持的 GM_* 子集（见 references）
- 不使用 chrome.*、@require、@resource、import/export
- 用 IIFE 包裹；元素不存在/异常时安全退出
- 不读取页面密码、token、cookie 并外发
- @match 必须收敛到当前站点，不要用 *://*/*

## 工作流
1. fileWrite 草稿（需要 fileApprove 审批）
2. scriptValidate(path) 校验元数据与 @match
3. scriptInstall(path) 触发用户确认
4. 安装成功后提示刷新验证；失败时读取错误并修复草稿
```

### 4.2 页面问答里的脚本工作流

```text
用户：帮我把这个站点的侧边栏去掉

PageQa Agent
  → 读取 Skill（browser-userscript）
  → 分析当前页面 DOM（webView eval / content）
  → fileApprove(scripts/hide-sidebar.user.js)
  → fileWrite(...)
  → scriptValidate(path)
  → scriptInstall(path)  ── 触发统一确认弹层
  → 用户确认
  → 脚本库写入 + 当前 tab 刷新
  → webView 重新读取页面，确认效果
```

关键点：

- **草稿在工作区**：可被用户查看、编辑、导出；tab 关闭时随工作区删除。
- **安装后复制到脚本库**：脚本库是全局的，不随 tab 删除。
- **安装必须确认**：`scriptInstall` 标记为 sensitive，后台/不可见时拒绝。
- **失败可修复**：脚本解析错误返回结构化错误（行号/缺失字段），Agent 继续改草稿，而不是重新生成整段。

### 4.3 新增工具

| 工具 | 作用 | 敏感性 |
|---|---|---|
| `scriptList` | 列出已安装脚本/当前 tab 命中的脚本 | 只读 |
| `scriptRead` | 读取脚本源码（已安装或工作区草稿） | 只读 |
| `scriptValidate` | 解析 `==UserScript==`、检查 `@match`/`@grant`/大小 | 只读 |
| `scriptInstall` | 从工作区路径安装/更新到脚本库 | **敏感，必须确认** |
| `scriptUninstall` | 卸载脚本 | **敏感，必须确认** |

文件工具继续复用现有 `fileList/fileRead/fileApprove/fileWrite/fileEdit/fileMkdir/fileDelete`，但页面问答的文件工具应限制在 `scripts/` 子目录。

### 4.4 Skill 按 Profile 隔离

当前 `AgentSkillStore` 把所有 Skill 解压到一个目录，`skills(skillPaths: [dir])` 全量注入。建议：

**方案 A（推荐，改动小）**：`AgentSkillStore` 增加按 Profile 生成目录：

```text
<support>/agent_skills/
  _all/                      # 解压后的全量
  profiles/
    assistant/               # 软链接/复制 assistant 需要的 Skill
    browser.page_qa/         # 只有 browser-userscript
    browser.script_author/
```

`_generateStep()` 传 `skills(skillPaths: [profileSkillDir])`。

**方案 B**：自己实现 `GenerateMiddleware`，按 `skillIds` 过滤 `use_skill` 工具。工作量大，不建议首期。

注意：桌面/Android 对 symlink 支持不一致，建议直接复制（Skill 很小）。

### 4.5 用户脚本库（文件化）

目标目录：

```text
<app support>/browser/userscripts/
  index.json                     # 元数据索引
  scripts/<id>.user.js           # 脚本体
  prelude/<id>.js                # @require 缓存（可选）
  values/<id>.json               # GM_setValue 数据（可选）
```

`index.json` 示例：

```json
{
  "version": 1,
  "scripts": [
    {
      "id": "us-...",
      "name": "隐藏侧边栏",
      "namespace": "gstore.ai",
      "version": "1.0.0",
      "matches": ["https://example.com/*"],
      "grants": ["GM_addStyle"],
      "enabled": true,
      "file": "scripts/us-....user.js",
      "sourceUrl": "workspace://tab-12/scripts/hide-sidebar.user.js",
      "installedAt": 0,
      "updatedAt": 0,
      "hash": "sha256:..."
    }
  ]
}
```

`BrowserScriptRepository` API：

```dart
Future<List<WebUserScript>> load();
Future<WebUserScript> install(WebUserScript script, {String? sourcePath});
Future<WebUserScript> update(String id, WebUserScript script);
Future<void> setEnabled(String id, bool enabled);
Future<void> remove(String id);
Future<String> readCode(String id);
Future<Uint8List> exportZip({Iterable<String>? ids});
Future<void> importZip(Uint8List bytes, {bool overwrite = false});
```

迁移：

- 首次 `load()` 检测 `SharedPreferences['web_userscripts_v1']`，解析后写入文件库，成功后删除旧 key（失败保留，下次重试）。
- `WebUserScriptStore` 保留为兼容 facade，内部委托 `BrowserScriptRepository`，避免一次性改所有调用点。
- `WebUserScriptFetcher` 不变，仍负责从 URL 抓取 `.user.js` 和 `@require`。

### 4.6 删除「AI 写脚本」入口

删除点：

- `lib/page/web/web_sheets.dart`：`WebMoreAction.aiScript`、`_aiTools` 里的「AI 写脚本」。
- `lib/page/web/browser_tab_page.dart`：`_aiWriteScript()`、`_buildScriptPrompt()`、`case WebMoreAction.aiScript`。
- `lib/page/web/web_ai_sheets.dart`：`showAiScriptPromptSheet` 可保留给脚本管理页的「新建脚本」入口，或一起删除。

替代入口：

- 用户脚本管理页增加「用 AI 写脚本」→ 打开页面问答 sheet，并预填：
  `帮我为当前站点写一个用户脚本：<需求>`。
- 或者在页面问答的快捷指令里增加 `/写脚本`。

### 4.7 备份 / 恢复 / 导出

**备份（压缩包路径）**：

在 `exportCompressedBackup()` 里增加：

```text
userscripts/index.json
userscripts/scripts/<id>.user.js
userscripts/values/<id>.json
```

同时在 `apps.json.extras` 放一个轻量索引（便于旧版本/部分恢复）：

```json
{
  "browser_userscripts": {
    "count": 3,
    "totalBytes": 12345,
    "omitted": []
  }
}
```

**已确认**：备份默认包含用户脚本。

- `BackupOptions` 新增 `includeUserScripts = true`；备份页显示「包含用户脚本（N 个 / X KB）」开关，默认开。
- 总大小 ≤ 8MB 时脚本体可同时进归档与轻量索引；> 8MB 只进归档；> 32MB 弹确认，用户可选择“不含脚本继续备份”。
- 恢复时先恢复脚本库，再恢复 `WebUserScriptStore` facade；同名同 namespace 按 `version` 决定覆盖/跳过。
- 导出到指定目录：脚本管理页提供「导出全部/导出选中」，用 SAF `FilePicker.saveFile` 保存 `.zip` 或单个 `.user.js`。
- 脚本可能包含用户隐私（页面选择器、API 地址）；UI 必须明示，关闭开关则不写入归档。

### 4.8 安全边界

- 页面问答的 `fileWrite` 只能写 `scripts/` 子目录（`WorkspaceFs` 增加 `subdir` 限制或 Approval 绑定 `scripts/` 前缀）。
- `scriptInstall` 安装前重新解析、校验 `@match` 收敛到当前站点；拒绝 `*://*/*`。
- 脚本安装后默认 `enabled=true`，但首次注入前展示权限（`@grant`、`@match`）。
- 禁止脚本读取 `document.cookie` 后通过 `GM_xmlhttpRequest` 外发？这属于脚本能力边界，至少提示用户；服务层无法完全阻止，需在安装确认里展示 `GM_xmlhttpRequest` 权限。
- AI 生成的脚本必须经过 `scriptValidate`；解析失败不允许安装。

---

## 5. 需求 3：一个窗口一个工作区

### 5.1 “窗口”的定义

当前浏览器是“一个页面 + 多个标签页”。建议：

- **一个标签页 = 一个窗口 = 一个工作区**，与 `WebPageChatStore` 的 `tab.id` 对齐。
- 如果未来支持多个浏览器实例/分屏，再给实例加前缀 `browser:<instanceId>:tab:<id>`。

### 5.2 工作区模型扩展

```dart
enum AgentWorkspaceKind { defaultWorkspace, user, browserTab, temporary }

class AgentWorkspaceInfo {
  final String id;
  final String name;
  final AgentWorkspaceKind kind;
  final String ownerType;   // '' | 'browser_tab' | 'session'
  final String ownerId;     // tab id / session id
  final bool autoDelete;
  // ... existing fields
}
```

ID 建议：

```text
ws-tab-<tabId>          # 浏览器标签页
ws-user-<timestamp>     # 用户手动创建
default                 # 默认
```

### 5.3 生命周期

| 事件 | 动作 |
|---|---|
| 打开 tab / 首次使用 AI | `ensureOwnedWorkspace('browser_tab', tabId)` 懒创建 |
| 页面问答首次写文件 | 同上；确保 `fileAccessEnabled=true` |
| 关闭 tab | `trashOwnedWorkspace('browser_tab', tabId)`，进入 `agent_workspaces_trash/`，保留 30s 供撤销 |
| 撤销关闭 | `restoreOwnedWorkspace('browser_tab', tabId)` |
| 撤销超时 | 永久删除回收站中的 tab 工作区（30s TTL） |
| 浏览器会话恢复 | 恢复 tab 后，校验 `ws-tab-<id>` 存在；不存在的按需重建 |
| 启动清理 | 对比 `BrowserSessionStore` 的 tab id，删除无主 tab 工作区；回收站中超过 7 天的先清 |
| 用户手动删除 | 删除工作区 + 绑定的会话解绑（不删会话） |

### 5.4 页面问答使用工作区

当前 `AgentService(ephemeral: true)` 会强制：

```dart
fileAccessEnabled.value = false;
_sessionStore = null;
```

需要改为显式参数：

```dart
AgentService(
  profile: AgentProfiles.browserPageQa,
  ephemeral: true,                 // 仍不写主会话表
  workspaceId: 'ws-tab-$tabId',
  fileAccessEnabled: true,
  fileSubdir: 'scripts',
)
```

或者更好：由 `AgentRuntime.createSession(profile, owner, workspaceId)` 统一处理，`ephemeral` 只表示“不创建主助手会话”，不再等于“禁用文件/工作区”。

### 5.5 配额与隔离

| 项 | 建议 |
|---|---|
| 单文件写入 | 512KB（沿用） |
| tab 工作区总量 | 2MB |
| tab 工作区文件数 | 50 |
| 可写子目录 | `scripts/`（页面问答 Profile） |
| 审批 token | 绑定 workspaceId + 相对路径；切换/删除工作区即失效 |
| 并发 | 同一 tab 只允许一个生成中的会话；不同 tab 可并行 |

### 5.6 已确认行为

- 关闭 tab：会话 **归档保留**（见 6.4），工作区 **进回收站 30s**，可撤销。
- 撤销关闭：恢复工作区；同时把该 tab 的归档会话恢复为 `active`。
- 启动清理：删除无主 tab 工作区；回收站中超过 7 天的条目先清理。
- 页面问答文件写入：只允许 `scripts/` 子目录。

---

## 6. 需求 4：Agent/UI 解耦 + 会话归属

### 6.1 拆分目标

当前 `AgentService` 约 7000 行，混合了：

- 模型/插件初始化
- 会话加载/切换/持久化
- 工具定义/调度/执行/审批
- 工作区
- UI 消息通知（`ValueNotifier`）
- 下载等异步任务
- trace

拆分建议：

| 新组件 | 职责 | 迁移来源 |
|---|---|---|
| `AgentRuntime` | 应用级：模型、插件、工具注册、MCP、Skill、会话工厂 | `AgentService` 初始化部分 |
| `AgentSessionController` | 会话级：消息、生成、取消、审批、工作区绑定 | `AgentService` 的 `chat/stop/...` |
| `AgentToolExecutor` | 工具目录、并行调度、审批、结果回灌 | `_executeToolRequests` / scheduler |
| `AgentConversationRepository` | 会话 CRUD、按 owner 查询、全文搜索 | `AgentSessionStore` + `WebPageChatStore` |
| `AgentWorkspaceManager` | 工作区生命周期、owner、回收站 | `AgentWorkspaceService` |
| `AgentTraceRecorder` | trace 归属、查询 | `AgentTraceStore` |
| `AgentSurface` | UI 渲染、输入、确认、工具卡 | `AgentPage` + `chat_list_view` |

### 6.2 可嵌入 UI

```dart
AgentSurface(
  controller: controller,
  mode: AgentSurfaceMode.page,       // page | sheet | inline | floating
  header: AgentHeader(title: '页面问答', subtitle: host),
  input: AgentCapsuleInput(hint: '继续问这个页面…'),
  toolBindings: {
    'webView': PageWebViewToolHandler(tabController),
  },
  onOpenSettings: ...,
)
```

宿主只需要：

1. 创建/获取一个 `AgentSessionController`；
2. 提供上下文（页面正文、URL、标题）；
3. 绑定页面专属工具；
4. 渲染 `AgentSurface`。

### 6.3 会话统一模型

```dart
class AgentConversation {
  final String id;
  final String profileId;          // assistant / browser.page_qa / browser.script_author
  final AgentOwner owner;          // module + instance
  final String? parentId;          // 子 Agent 会话指向父会话
  final String? rootId;            // 同一棵任务树
  final String title;
  final int createdAt;
  final int updatedAt;
  final ConversationStatus status; // active | archived | deleted
  final String? workspaceId;
  final Map<String, dynamic> context; // url/title/tabId/pageHash
  final List<SessionMessage> messages;
  final List<String> traceIds;
}
```

归属规则：

| 场景 | module | instance | 说明 |
|---|---|---|---|
| AI 助手 | `assistant` | `main` | 现有 `agent_sessions` 全部归到这里 |
| 页面问答 | `browser.page_qa` | `tab:<id>` | 关闭 tab 后归档 |
| 脚本作者（若拆子 Agent） | `browser.script_author` | `task:<id>` | 归属父会话 `rootId` |
| 其他模块内嵌助手 | `module.<id>` | 业务 id | 例如详情页、下载中心 |

### 6.4 删除/归档策略

需求原文：“对话都要保存完整会话，可查询可跟踪可查看，但都是归属于相关模块”。

建议：

- **工作区**：关闭 tab 时删除（按需求），进回收站支持撤销。
- **会话**：关闭 tab 时标记 `archived` + `ownerDeletedAt`，不物理删除；在“会话中心”仍可查看，在页面问答里不再出现。
- **模块禁用/卸载**：会话归档，不删除。
- **用户主动清理**：提供“清理浏览器问答记录”“清空某模块会话”“彻底删除会话”。
- **浏览器清除数据**：可选是否连带删除页面问答会话。

这样既满足“完整保存、可查可追踪”，又避免 tab 关闭后数据无限增长。

### 6.5 存储方案（已确认：一步到位 Rust schema v9）

不做 `agent_meta` 过渡。直接扩展 `agent_session`，让主助手、页面问答、脚本作者、子 Agent 共用一张会话表。

#### 6.5.1 迁移文件

```text
rust/gstore_core/migrations/V9__agent_conversations.sql
```

```sql
-- Agent 会话归属 / Profile / 工作区 / 归档。
-- 旧数据默认归到 assistant/main，行为与升级前一致。
ALTER TABLE agent_session ADD COLUMN profile_id TEXT NOT NULL DEFAULT 'assistant';
ALTER TABLE agent_session ADD COLUMN owner_module TEXT NOT NULL DEFAULT 'assistant';
ALTER TABLE agent_session ADD COLUMN owner_instance TEXT NOT NULL DEFAULT 'main';
ALTER TABLE agent_session ADD COLUMN parent_id TEXT;
ALTER TABLE agent_session ADD COLUMN root_id TEXT;
ALTER TABLE agent_session ADD COLUMN workspace_id TEXT;
ALTER TABLE agent_session ADD COLUMN status TEXT NOT NULL DEFAULT 'active';
ALTER TABLE agent_session ADD COLUMN context_json TEXT;
ALTER TABLE agent_session ADD COLUMN archived_at INTEGER;
ALTER TABLE agent_session ADD COLUMN deleted_at INTEGER;

CREATE INDEX IF NOT EXISTS ix_agent_session_owner
    ON agent_session(owner_module, owner_instance, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS ix_agent_session_profile
    ON agent_session(profile_id, status, updated_at DESC);
CREATE INDEX IF NOT EXISTS ix_agent_session_root
    ON agent_session(root_id);

-- 会话全文搜索（可选但建议；与 agent_memory_fts 同款 trigram）。
CREATE VIRTUAL TABLE IF NOT EXISTS agent_message_fts USING fts5(
    text,
    content='agent_message',
    content_rowid='rowid',
    tokenize='trigram'
);
CREATE TRIGGER IF NOT EXISTS agent_message_fts_ai AFTER INSERT ON agent_message BEGIN
    INSERT INTO agent_message_fts(rowid, text) VALUES (new.rowid, new.text);
END;
CREATE TRIGGER IF NOT EXISTS agent_message_fts_ad AFTER DELETE ON agent_message BEGIN
    INSERT INTO agent_message_fts(agent_message_fts, rowid, text)
        VALUES ('delete', old.rowid, old.text);
END;
CREATE TRIGGER IF NOT EXISTS agent_message_fts_au AFTER UPDATE ON agent_message BEGIN
    INSERT INTO agent_message_fts(agent_message_fts, rowid, text)
        VALUES ('delete', old.rowid, old.text);
    INSERT INTO agent_message_fts(rowid, text) VALUES (new.rowid, new.text);
END;
```

同步更新：

- `rust/gstore_core/src/migration.rs`：`CORE_SCHEMA_VERSION = 9`。
- `docs/core-schema.sql`：补上新增列/索引/FTS，保持文档与迁移一致。
- `rust/gstore_core/src/agent/store.rs` 的 `AgentSession` 结构体、`sessions()`、`insert_session()`、`upsert_session()`、`messages_for()`。

#### 6.5.2 Rust 结构体

```rust
pub struct AgentSession {
    pub id: String,
    #[serde(default)]
    pub title: String,
    pub created_at: i64,
    pub updated_at: i64,
    #[serde(default = "default_profile_id")]
    pub profile_id: String,
    #[serde(default = "default_owner_module")]
    pub owner_module: String,
    #[serde(default = "default_owner_instance")]
    pub owner_instance: String,
    #[serde(default)]
    pub parent_id: Option<String>,
    #[serde(default)]
    pub root_id: Option<String>,
    #[serde(default)]
    pub workspace_id: Option<String>,
    #[serde(default = "default_status")]
    pub status: String,
    #[serde(default)]
    pub context_json: Option<String>,
    #[serde(default)]
    pub archived_at: Option<i64>,
    #[serde(default)]
    pub deleted_at: Option<i64>,
    #[serde(default)]
    pub messages: Vec<AgentMessage>,
}
```

所有新字段都有 `serde(default)`，旧 JSON 能直接反序列化；`upsert_session` 写全列，升级后第一次保存即回填默认值。

#### 6.5.3 Rust 查询接口

```rust
impl AgentStore {
    /// 按 owner/状态筛选，默认只返回 active；limit/offset 分页。
    pub fn sessions_for(
        &self,
        owner_module: Option<&str>,
        owner_instance: Option<&str>,
        status: Option<&str>,
        limit: i64,
        offset: i64,
    ) -> Result<Vec<AgentSession>, Error>;

    /// 会话全文搜索：返回命中的 session id 列表。
    pub fn search_sessions(
        &self,
        query: &str,
        limit: i64,
    ) -> Result<Vec<String>, Error>;
}
```

桥接层（`rust/gstore_host/src/bridge.rs`）新增：

```rust
AgentStoreApi::sessions_json_filtered(module, instance, status, limit, offset)
AgentStoreApi::search_sessions_json(query, limit)
```

`AgentStoreBackend` 扩展：

```dart
Future<String> sessionsJsonFiltered({
  String? ownerModule,
  String? ownerInstance,
  String? status,
  int limit = 100,
  int offset = 0,
});
Future<String> searchSessionsJson(String query, {int limit = 50});
```

保留现有 `sessionsJson()`（全量）供启动迁移/兼容；UI 列表优先用过滤接口。

#### 6.5.4 Dart 会话模型扩展

`lib/core/agent/agent_session_store.dart`：

```dart
class AgentSession {
  final String id;
  String title;
  final int createdAt;
  int updatedAt;

  String profileId;        // assistant | browser.page_qa | browser.script_author
  String ownerModule;      // module id
  String ownerInstance;    // main | tab:<id> | task:<id>
  String? parentId;
  String? rootId;
  String? workspaceId;
  String status;           // active | archived | deleted
  Map<String, dynamic>? context;
  int? archivedAt;
  int? deletedAt;

  List<SessionMessage> messages;
}
```

`toJson/fromJson` 使用 camelCase（与 Rust `serde(rename_all = "camelCase")` 对齐）。

当前会话不再只有一个 `currentSessionId`：

```dart
AgentSession? currentFor(AgentOwner owner);
Future<void> selectFor(AgentOwner owner, String id);

/// assistant/main 仍走 currentSessionId，保持现有页面兼容。
AgentSession? get current => currentFor(const AgentOwner('assistant', 'main'));
```

`agent_meta` 只需存每个 owner 的当前会话指针：

```text
current_session:<module>:<instance> = <sessionId>
```

#### 6.5.5 页面问答迁移

1. 首次启动检测 `SharedPreferences['web_page_chat_v2_<tabId>']`。
2. 解析为 `AgentSession`：
   - `profileId = 'browser.page_qa'`
   - `ownerModule = 'browser.page_qa'`
   - `ownerInstance = 'tab:<tabId>'`
   - `context = {url, title, tabId}`
   - `messages` 全量导入（去掉 60 条上限）
3. 写入 SQLite 成功后再删除旧 key；失败保留，下次重试。
4. `WebPageChatStore` 改为兼容适配器：
   - `load(tabId)` → `conversationStore.latestFor(owner)`
   - `save(tabId, session)` → `conversationStore.upsert(session)`
   - 新代码直接使用 `AgentConversationStore`，不再走 `WebPageChatStore`。

#### 6.5.6 归档/删除行为

| 操作 | SQL |
|---|---|
| 关闭 tab | `UPDATE agent_session SET status='archived', archived_at=? WHERE owner_module='browser.page_qa' AND owner_instance='tab:<id>' AND status='active'` |
| 撤销关闭 | `UPDATE ... SET status='active', archived_at=NULL WHERE ...` |
| 用户删除会话 | `status='deleted', deleted_at=?`（软删）；会话中心提供“彻底删除”再物理删除 |
| 启动清理 | 物理删除 `status='deleted'` 且 `deleted_at < now-30d` 的会话 |

这样关闭 tab 不丢历史，页面问答默认只查 `status='active'`，会话中心可以查全部。

### 6.6 查询/追踪/查看

新增“会话中心”（可放在 AI 助手设置页或“我的”）：

- 按模块筛选：AI 助手 / 浏览器问答 / 脚本作者 / 其他模块。
- 按实例筛选：tab、页面 URL、时间。
- 搜索：标题 + 消息全文（SQLite FTS5 可复用 `agent_memory_fts` 的思路，新增 `agent_message_fts`）。
- 查看：完整消息流（含工具调用、确认、reasoning）、trace 详情。
- 操作：继续对话（若 owner 仍存在）、导出 JSON/Markdown、归档、删除。

每个模块自己的入口只显示自己的会话，但可以跳转“会话中心”看全部。

### 6.7 UI 迁移

- `AgentPage` 改为：`AgentSurface(controller: runtime.assistantController)`。
- `AgentNotifier` 可以保留为 UI 适配层（滚动、键盘、输入），但不再直接持有 `AgentService`。
- `WebPageChatSheet` 改为：`AgentSurface(controller: runtime.createPageQaSession(tabId), mode: sheet)`。
- `ModuleManager` 注册 `AgentRuntime`，不再注册“单例 AgentService”作为会话本身。

---

## 7. 需求 5：Genkit 子 Agent / 多任务并行调研

### 7.1 版本与能力

当前依赖：

```yaml
genkit: ^1.0.3
genkit_middleware: ^1.0.3
genkit_openai: ^1.0.3
genkit_google_genai: ^1.2.0
```

`genkit 1.0.3` 提供（experimental）：

- `ai.defineAgent(...)`：prompt/model/system/tools/store
- `ai.defineCustomAgent(...)`：自定义回合循环，保留 Agent 外壳
- `SessionRunner` / `Session` / `Snapshot`
- `SessionStore`：`InMemorySessionStore`、`FileSessionStore`、`FirestoreSessionStore`
- interrupts / resume / abort
- `AgentFinishReason`、snapshot 历史

`genkit_middleware 1.0.3` 提供：

- `AgentsPlugin()` + `agents(agents: [...], async: true, maxDelegations: ...)`
- 每个子 Agent 注入一个 `delegate_to_<name>` 工具
- 系统提示词追加 `<sub-agents>` 说明
- 子 Agent 失败/中断作为 tool response 返回，不抛异常
- `artifactStrategy: inline | session`
- `async: true` 时：
  - 委派工具支持 `background: true`，立即返回 `taskId`
  - 新增 `check_background_tasks` / `wait_for_background_tasks` / `abort_background_tasks`
  - `wait_for_background_tasks` 支持 `waitFor: all | first`、`timeoutSeconds`
  - 需要子 Agent 带 `store`（官方称 server-managed / detach-capable；`InMemorySessionStore` 即可支持进程内后台）

### 7.2 并行语义（P0 实测校正）

- **同一轮多个工具调用是顺序执行的**：`genkit 1.0.3` 的 `generate.dart::_executeTools` 是串行 `for` 循环，不是 `Future.wait`。
- **同步委派**：模型一次调用一个子 Agent，子 Agent 跑完后作为 tool result 返回；多个子 Agent 串行。
- **异步/后台委派**：`background: true` 的委派通过 detach 立即返回 `pending` + `taskId`，子 Agent 在事件循环上并行推进；模型可以在同一轮发多个后台委派，之后用 `wait_for_background_tasks(waitFor: all/first)` 收集。
- **并行度**：= 同一轮发出的 `background: true` 委派数；没有并发池。`maxDelegations` 是唯一硬上限，且只约束单次 `generate()`（同步/后台/`continue_task` 都计数，跨 generate 不累计）。
- **后台资格**：不是“有 `SessionStore` 就行”。`agent.dart` 用 metadata 的 `abortable` 判断，而它由 `store is SnapshotChangeNotifier` 派生；只实现 `SessionStore` 的自定义 store 仍会被拒。`InMemorySessionStore` 同时实现 `SnapshotChangeNotifier` + `SnapshotMetadataReader`，进程内可用。
- **进程边界**：Flutter 里没有 HTTP server，但 `defineAgent` / `agents()` 可以在进程内运行。所谓“后台”是 **App 进程内后台任务**，不是 Android 后台服务；进程被杀后任务只剩 `expired`，需要持久化 store + 启动恢复。
- **中断/审批**：子 Agent 的 `interrupt` 只会被折成文本 tool response，不会冒泡到父会话；同步委派期间也无法单独取消（只能取消父 generate）。写操作子 Agent 的审批需要应用层自己做。
- **默认限制**：`wait_for_background_tasks` 不传 `timeoutSeconds` 会无界轮询；Genkit 默认 `maxTurns: 5`，委派 + 收集很容易触顶，生产必须显式 `maxTurns` + 超时 + 并发上限（建议 2~3）。
- **其他 API**：后台模式还会注册 `continue_task`；`artifactStrategy` 是字面量比较，只有 `'inline'` 才内联，拼错会退化为 session；`historyLength` 只对 client-managed（无 store）子 Agent 生效。

> P0 测试：`test/genkit_agents_poc_test.dart`（5 个用例，fake model，验证同步委派、后台并行、`maxDelegations`、未注册 `AgentsPlugin` 报错）。

### 7.3 在 GStore 的可行性

可行，但需要解决：

| 问题 | 说明 | 建议 |
|---|---|---|
| 主循环未使用 Genkit Agent | 现在是自研 `_runAgentLoop` | 不直接替换；新增 `SubAgentOrchestrator`，先只读任务 |
| 子 Agent 工具执行 | 子 Agent 需要自己的工具集（webView/file/script） | 用 `defineCustomAgent` 包装现有 `AgentToolExecutor`，或 prompt agent + 工具 |
| 审批/确认 | 子 Agent 触发的 `fileApprove/confirmAction` 如何回到 UI | 每个子任务独立事件通道；审批绑定父会话/任务 id |
| 事件流 | 当前 UI 只订阅一个 `messages` | `AgentSessionController` 按 taskId 分流；父会话显示“子任务卡片” |
| 取消 | 当前 `_cancelRequested` 是实例级 | 每任务一个 `CancellationController`；`abort_background_tasks` 映射到它 |
| 持久化 | 子 Agent 需要 `store` 才能后台 | 先 `InMemorySessionStore`（进程内）；要跨重启再实现文件/SQLite store |
| 成本 | 并行子 Agent 会放大 token | 每轮预算、最大并发 2~3、超时、只读优先 |
| 工具冲突 | 多个子 Agent 同时写工作区 | 子任务独立子目录或写锁；写操作串行 |
| 模型供应商 | OpenAI 兼容网关并发/流式稳定性 | 限制并发、失败重试、非流式兜底 |

### 7.4 建议的 PoC

不改生产路径，先写测试/PoC：

1. 在 `test/` 里用 fake model 定义两个子 Agent + 一个 orchestrator，验证：
   - `<sub-agents>` 注入
   - `delegate_to_*` 工具调用
   - `async: true` + 两个 `background: true` 并行
   - `wait_for_background_tasks(waitFor: all)` 收集结果
2. 用真实模型（OpenAI 兼容）跑一个只读场景：页面资料研究 + 脚本草稿评审，两个子 Agent 并行。
3. 记录 token、延迟、失败率，再决定是否接入生产。

### 7.5 推荐落地顺序

- **Phase 5A**：只读子 Agent（`page_researcher`、`script_reviewer`），同步委派即可，不上后台。
- **Phase 5B**：`async: true` 并行，用于“多来源调研/多方案对比”，限制 2 个并发。
- **Phase 5C**：写操作子 Agent（脚本作者），必须独立工作区 + 审批 + 串行写。

---

## 8. 分阶段落地

### P0：设计确认 + PoC（1~2 天）

- 关键决策已确认（见 10.1）。
- 写 Genkit `agents()` 的 fake model 测试，验证并行能力。
- 输出接口草图：`AgentProfile`、`AgentSessionController`、`AgentConversation`。

验收：PoC 测试通过；接口草图确认。

### P1：运行时/Profile 基础（3~5 天）

- 引入 `AgentProfile` + `AgentProfileRegistry`。
- `AgentService` 支持 `profile + workspaceId + fileAccessEnabled + owner`。
- `AgentSkillStore` 支持按 Profile 目录。
- 页面问答迁移到 Profile（行为不变）。
- 修复页面问答加载全部 Skill 的问题。

验收：页面问答只加载 `browser-userscript`；AI 助手行为不变；`dart analyze` / 单测通过。

### P2：脚本 Skill + 脚本库（3~5 天）

- 新增 `assets/skills/browser-userscript/SKILL.md`。
- 新增 `BrowserScriptRepository` 文件库 + SP 迁移。
- 新增 `scriptValidate/scriptInstall/scriptUninstall` 工具。
- 页面问答接入文件工具（限制 `scripts/`）。
- 删除 `WebMoreAction.aiScript` / `_aiWriteScript`。
- 备份归档 `userscripts/` + 恢复；SAF 导出。

验收：AI 在问答里写脚本 → 确认安装 → 刷新验证；重启后脚本仍在；备份/恢复/导出可用。

### P3：Tab 工作区（2~3 天）

- `AgentWorkspaceInfo` 增加 `kind/owner/autoDelete`。
- `ensureTabWorkspace/trash/restore/purge`。
- `view.dart` 关闭/撤销/恢复/启动清理接入。
- 页面问答使用 tab 工作区。

验收：每个 tab 独立工作区；关闭 tab 删除/回收；撤销恢复；重启清理孤儿。

### P4：会话统一 + 会话中心（7~10 天）

- Rust schema v9：`V9__agent_conversations.sql` + `AgentSession` 结构体 + `sessions_for/search_sessions` + bridge。
- `AgentSessionStore` 扩展 owner/profile/status/context；`currentFor(owner)`。
- 页面问答迁移到统一会话（完整消息、trace 关联）；`WebPageChatStore` 降级为迁移适配器。
- 关闭 tab 归档会话；模块筛选/搜索/查看/导出。
- AI 助手页会话列表改为按 owner 查询。

验收：两套存储合一；页面问答会话完整可查；trace 能定位；关闭 tab 后仍可查看归档；升级后旧会话默认归到 `assistant/main`。

### P5：Agent/UI 解耦（5~7 天，可与 P4 并行）

- `AgentRuntime` / `AgentSessionController` / `AgentSurface`。
- `AgentPage`、`WebPageChatSheet` 迁移。
- `AgentNotifier` 降级为 UI 适配层。

验收：同一套 UI 可嵌入 AI 助手页、浏览器 sheet、其他模块；多会话可同时运行。

### P6：子 Agent（按 PoC 结果，5~10 天）

- 只读子 Agent → 并行 → 写操作子 Agent。
- 任务卡片、取消、预算、trace。

---

## 9. 测试与验收

### 9.1 单元/集成测试

- `AgentProfile` 工具/Skill 选择：页面问答不包含 `downloadApp`，AI 助手不包含 `webView`。
- `AgentSkillStore` 按 Profile 目录：页面问答目录只有 `browser-userscript`。
- `BrowserScriptRepository`：SP 迁移、安装/更新/删除/启用、导入导出、损坏 index 恢复。
- `AgentWorkspaceService`：tab 工作区创建/回收/恢复/孤儿清理；路径沙箱；审批失效。
- `AgentConversationRepository`：owner 过滤、完整消息、归档、搜索、删除。
- Genkit `agents()`：fake model 并行、`wait_for_background_tasks`、`maxDelegations`。
- 页面问答：关闭 tab 后会话归档、工作区删除、撤销恢复。

### 9.2 手工验收

1. 页面问答里让 AI 写一个“隐藏侧边栏”脚本 → 确认安装 → 页面刷新生效。
2. 关闭 tab → 工作区删除；撤销 → 脚本草稿恢复；已安装脚本仍在。
3. 重启 App → 脚本仍在；备份 → 清空 → 恢复 → 脚本/启用状态恢复。
4. AI 助手和页面问答同时生成 → 互不串消息、互不阻塞。
5. 会话中心按模块筛选、搜索、查看工具调用和 trace。

### 9.3 命令

```bash
dart analyze lib/
flutter test
flutter build apk --release --target-platform android-arm64
```

---

## 10. 决策记录

### 10.1 已确认（2026-12-01）

| # | 决策 | 结论 |
|---|---|---|
| 1 | “一个窗口” | **浏览器标签页（tab）** |
| 2 | 关闭 tab 时的页面问答会话 | **归档保留**（`status=archived`），可在会话中心查看 |
| 3 | 关闭 tab 的工作区 | **回收站 30s 支持撤销**；超时/启动清理 |
| 4 | 页面问答文件写入范围 | **只允许 `scripts/` 子目录** |
| 5 | 已安装脚本作用域 | **全局共享脚本库** |
| 6 | 会话统一存储 | **一步到位 Rust schema v9**，不做 `agent_meta` 过渡 |
| 7 | 备份包含用户脚本 | **默认包含**，UI 明示 + 超阈值提示 |

### 10.2 未单独追问、按以下默认执行

| # | 问题 | 采用 |
|---|---|---|
| 8 | 脚本库存储 | **文件 + `index.json`**（便于备份/导出/用户查看） |
| 9 | 页面问答模型 | **继承 AI 助手当前模型**；后续支持 Profile 覆盖 |
| 10 | 子 Agent 首批场景 | **只读：页面调研、脚本评审**；写操作最后 |
| 11 | 「AI 写脚本」入口 | 删除浏览器“更多”入口；**保留脚本管理页“用 AI 写”**（打开页面问答并预填） |
| 12 | 浏览器清除数据 | **默认不删**页面问答会话；单独提供“清理问答记录” |

---

## 11. 不建议做的事

1. **不要直接把 `AgentService` 换成 `ai.defineAgent`**：现有工具审批、下载进度、UI 消息卡、MCP 动态注册都依赖自研循环；先拆 Profile/Controller，再评估。
2. **不要用 SharedPreferences 存大脚本**：8MB 上限 + SP 全量读写会拖慢启动。
3. **不要关闭 tab 只删工作区不处理会话**：会留下不可见数据；至少归档并可在会话中心查看。
4. **不要让页面问答默认拿到全部工具/Skill**：网页内容是不可信输入，能力越大越危险。
5. **不要在没有 store/事件隔离的情况下开子 Agent 并行写**：会出现消息串台、审批找不到归属、工作区互相覆盖。

---

## 12. 最小可行路径（如果时间紧）

```text
1. 加 browser-userscript Skill + Profile 级 Skill 目录
2. 页面问答加 fileApprove/fileWrite/scriptInstall，限制 scripts/
3. 脚本库文件化 + SP 迁移 + 备份/导出
4. tab 工作区 + 关闭/撤销
5. 会话统一（Rust v9 一步到位）
6. 删除「AI 写脚本」入口
7. 再排期 Agent/UI 拆分和子 Agent
```

这样第 2、3 个需求能最快闭环，第 4 个需求（会话统一 + Agent/UI 拆分）作为结构性改造排后，避免一次性大重构。

---

## 13. 下一步接口清单（P1/P2 先行）

### 13.1 Profile

```dart
// lib/core/agent/agent_profile.dart
class AgentPromptContext {
  final String platformDescription;
  final Iterable<String> toolNames;
  final String? title;
  final String? url;
  final String? pageText;
  final String? memories;
  final String? extraToolLines;
}

abstract class AgentPromptBuilder {
  String build(AgentPromptContext context);
}

class AssistantPromptBuilder implements AgentPromptBuilder { ... }
class PageQaPromptBuilder implements AgentPromptBuilder { ... }

class AgentProfile {
  const AgentProfile({
    required this.id,
    required this.name,
    required this.prompt,
    this.toolNames,              // null = 全量（assistant 保持现状）
    this.skillIds,               // null = 全量；非空 = 只加载这些
    this.workspacePolicy = WorkspacePolicy.none,
    this.allowFileTools = false,
    this.writeSubdir,            // 页面问答 = 'scripts'
    this.modelPolicy = ModelPolicy.inherit,
  });
}

class AgentProfiles {
  static const assistant = AgentProfile(
    id: 'assistant',
    name: 'AI 助手',
    prompt: AssistantPromptBuilder(),
    toolNames: null,
    skillIds: null,
  );

  static const browserPageQa = AgentProfile(
    id: 'browser.page_qa',
    name: '页面问答',
    prompt: PageQaPromptBuilder(),
    toolNames: {
      'webSearch', 'webFetch', 'httpRequest', 'webView',
      'requestDebug', 'loadProtocol',
      'fileList', 'fileRead', 'fileApprove', 'fileWrite', 'fileEdit',
      'scriptList', 'scriptRead', 'scriptValidate',
      'scriptInstall', 'scriptUninstall',
    },
    skillIds: {'browser-userscript'},
    workspacePolicy: WorkspacePolicy.tab,
    allowFileTools: true,
    writeSubdir: 'scripts',
  );
}
```

### 13.2 脚本库

```dart
// lib/core/webview/browser_script_repository.dart
class BrowserScriptRepository {
  static final BrowserScriptRepository instance = ...;

  Future<void> ensureLoaded();
  List<WebUserScript> get scripts;
  List<WebUserScript> scriptsForUrl(String url);

  Future<WebUserScript> install(WebUserScript script, {String? sourcePath});
  Future<WebUserScript> update(String id, WebUserScript script);
  Future<void> setEnabled(String id, bool enabled);
  Future<void> remove(String id);
  Future<String> readCode(String id);

  Future<Uint8List> exportZip({Iterable<String>? ids});
  Future<void> importZip(Uint8List bytes, {bool overwrite = false});
}
```

### 13.3 工具

```text
scriptList   {}                         -> 脚本列表
scriptRead   {id? | path}               -> 源码
scriptValidate {path}                   -> {ok, error, name, matches, grants}
scriptInstall  {path}                   -> 确认卡片 -> 安装结果
scriptUninstall {id}                    -> 确认卡片 -> 删除结果
```

### 13.4 工作区

```dart
// lib/core/agent/agent_workspace_service.dart
Future<AgentWorkspaceInfo> ensureOwnedWorkspace({
  required String ownerType,   // browser_tab
  required String ownerId,     // tab id
  String? name,
});

Future<void> trashOwnedWorkspace(String ownerType, String ownerId);
Future<void> restoreOwnedWorkspace(String ownerType, String ownerId);
Future<void> purgeTrash({Duration olderThan = const Duration(days: 7)});
Future<void> purgeOrphans({required Set<String> liveTabIds});
```

### 13.5 会话

```dart
// lib/core/agent/agent_session_store.dart
class AgentOwner {
  final String module;
  final String instance;
}

AgentSession? currentFor(AgentOwner owner);
List<AgentSession> sessionsFor(AgentOwner owner, {bool includeArchived = false});
Future<AgentSession> createFor(AgentOwner owner, AgentProfile profile);
Future<void> archiveOwner(AgentOwner owner);
Future<void> unarchiveOwner(AgentOwner owner);
Future<void> deleteForever(String id);
```

### 13.6 P1 首个提交（Profile + Skill 隔离）

新增：

```text
lib/core/agent/agent_profile.dart
test/agent_profile_test.dart
test/agent_skill_profile_test.dart
```

修改：

```text
lib/core/agent/agent_prompt.dart      # 拆 AssistantPromptBuilder / PageQaPromptBuilder
lib/core/agent/agent_skills.dart      # ensureProfileSkills(profileId, skillIds)
lib/core/agent/agent_service.dart     # 构造参数接入 profile；_selectableToolSpecs/_generateStep 使用 profile
lib/page/web/web_page_chat_sheet.dart # 使用 AgentProfiles.browserPageQa
```

验收：

- 页面问答提示词不变，但只加载 `browser-userscript` Skill。
- AI 助手行为不变，仍加载全量 Skill。
- 页面问答工具白名单不包含 `downloadApp/installApp` 等应用商店工具。
- `dart analyze lib/` 与相关单测通过。

### 13.7 P2 首个提交（脚本 Skill + 安装）

新增：

```text
assets/skills/browser-userscript/SKILL.md
assets/skills/browser-userscript/references/gstore-userscript-api.md
lib/core/webview/browser_script_repository.dart
lib/core/agent/tools/script_tools.dart
test/browser_script_repository_test.dart
```

修改：

```text
lib/core/webview/web_userscript_store.dart   # 兼容 facade -> repository
lib/page/web/browser_tab_page.dart           # 删除 _aiWriteScript/_buildScriptPrompt/case aiScript
lib/page/web/web_sheets.dart                 # 删除 WebMoreAction.aiScript
lib/page/web/web_userscripts_page.dart       # 增加“用 AI 写”入口
lib/core/service/backup_service.dart         # userscripts/ 归档 + 恢复
lib/core/model/BackupData.dart               # includeUserScripts 选项
```

验收：

- 页面问答内 AI 能写草稿、校验、安装、刷新验证。
- 脚本库重启后仍在；备份/恢复/导出可用。
- 浏览器“更多”里不再有「AI 写脚本」。

---

## 14. 实现备注（2026-12-01）

### 14.1 实际接口命名

| 文档早期命名 | 实际实现 |
|---|---|
| `AgentProfile` | `lib/core/agent/agent_profile.dart`：`AgentPromptMode` / `AgentWorkspacePolicy` / `AgentPageContext` / `AgentProfiles` |
| `AgentSkillStore.ensureProfileSkills` | `AgentSkillStore.ensureProfileSkills(profileId, skillIds)`，Profile 目录在 `<support>/agent_skills_profiles/<profile>` |
| `BrowserScriptRepository.install` | `install()` + `installWithResult()`；`exportFiles({ids})` / `importFiles(files, overwrite)` 给备份用 |
| `ensureTabWorkspace` | `ensureOwnedWorkspace(ownerType, ownerId)`；`trash/restore/purgeTrash/purgeOrphans` |
| `AgentConversationRepository` | 复用 `AgentSessionStore`：`AgentOwner`、`currentFor`、`sessionsFor`、`createFor`、`archiveOwner`、`unarchiveOwner` |
| `AgentSurface` | 未拆；当前仍由 `AgentPage` / `WebPageChatSheet` 直接消费 `AgentService` |

### 14.2 已知问题 / 后续

1. **必须重新编译原生库**：Rust bridge 新增 `sessions_json_filtered` / `search_sessions_json`，FRB 生成文件已更新；Android `.so` 需要按 `build_android_rust.sh` 重建，否则运行时 `rustContentHash` 不匹配。
2. **`WebPageChatStore` 已优先复用主 `AgentSessionStore`**：生产环境页面问答与会话中心共享同一内存实例；仅在主助手未初始化时回退独立 load。
3. **页面问答的工作区 ensure 在测试环境会超时**：`path_provider` 无宿主时 Future 不完成，`WebPageChatSheet` 用 3s timeout 兜底并关闭文件访问；真机走正常路径。
4. **会话中心已支持导出/归档/软删/彻底删除 + FTS 搜索**：分页/懒加载仍未做（当前一次性加载全部会话）。
5. **`AgentService` 仍是 7000 行级单体**：Profile/Controller/Surface 已接入，但内部回合循环/工具执行尚未拆成独立组件；P5 深度重构仍待排期。
6. **全量测试基线**：仓库本身有约 51 个环境性失败（baseline 文档），本次新增测试全部通过；已知 `mine_page_webdav_module` / fdroid / module_* 在当前离线环境仍会失败，与本次改动无关。
7. **脚本工具确认**：`scriptInstall` / `scriptUninstall` 是 `alwaysSensitive`，AI 页不在前台时会被安全拦截；页面问答前台会弹统一确认卡。
8. **页面问答确认修复**：`AgentService` 新增 `interactiveSurface`（页面问答/内嵌 Surface 由宿主显式声明可见），`fileApprove` 不再被 `HomeTabVisibility` 误判为后台；`AgentChatListView` 新增 `onResolveConfirmation`，`AgentSurface` 用 `controller.resolveConfirmation` 解析到正确的 ephemeral 实例。

---

## 15. P5 执行计划（文件所有权）

P5 不重写 `AgentService` 的回合循环，先把 UI 依赖收敛到契约，再逐步替换内部实现。并行拆分如下：

| 任务 | 负责文件 | 产出 |
|---|---|---|
| A Runtime/Controller | `lib/core/agent/agent_session_controller.dart`、`agent_runtime.dart`、`test/agent_runtime_test.dart` | 统一会话契约 + Runtime 工厂 + 适配器测试 |
| B AgentSurface | `lib/page/agent/agent_surface.dart`、`test/agent_surface_test.dart` | 可复用消息列表 + 输入胶囊，支持 page/sheet/inline |
| C 会话中心增强 | `lib/page/agent/agent_conversations_page.dart`、`agent_conversation_export.dart`、测试 | 导出 JSON/Markdown、归档/恢复、软删/彻底删除 |
| D AI 助手页迁移 | `lib/page/agent/logic.dart`、`view.dart`、`state.dart` | `AgentNotifier` 暴露 `AgentSessionController`，页面不再直接用 `AgentService` 的消息/发送 API |
| 主 Agent | `lib/page/web/web_page_chat_sheet.dart` | 页面问答改用 `AgentRuntime.pageQa` + `AgentSurface`，保留收起悬浮球/网页工具绑定 |

约束：

- `AgentService` 仍是执行内核；P5 只做“契约 + UI 解耦”，不在本轮拆 7000 行内部循环。
- 模块上下线语义保持不变：AI 助手控制器仍基于 `ModuleManager.get<AgentService>()` 包装，不绕过模块开关。
- 页面问答的 `webView` 工具仍绑定当前 tab；`AgentSurface` 不承载页面工具，由宿主注入。

验收：

- `AgentPage` 通过 `AgentSessionController` 订阅消息/生成状态，仍保留原有滚动/分页/键盘/快捷指令行为。
- `WebPageChatSheet` 通过 `AgentRuntime.pageQa` 创建会话，使用 `AgentSurface` 渲染，仍支持收起为悬浮球、浏览器工具调用、tab 工作区。
- 会话中心可导出/归档/删除，操作后列表刷新。
- `dart analyze lib/` 0 error；P5 相关测试通过；release APK 可构建。

---

## 16. P6 多 Agent 实施记录（只读 + 写脚本）

### 16.1 用户怎么用

不需要新页面或开关，仍然是 AI 助手输入框。编排器根据任务自动决定是否拆子 Agent，例如：

- “帮我并行调研这三个应用的优缺点” → `app_analyst` × 3（最多 3 个）。
- “分别查一下这三个库的文档，再总结” → `researcher` × 3。
- “先查资料，再对比两个应用” → `researcher` + `app_analyst` 并行。
- “给这个站点写一个隐藏侧栏脚本并安装” → `script_author` 写/校验脚本，安装确认冒泡到主会话。

聊天里会出现「子 Agent」工具卡；点开可看每个任务的 agent/name、成功/失败和结论。子会话在「设置 → AI 助手 → 会话中心 → 子 Agent」中查看。

### 16.2 实现

| 组件 | 文件 | 说明 |
|---|---|---|
| 工具协议 | `lib/core/agent/agent_tool_spec.dart` | `delegateTasks`：`tasks=[{agent,name,task}]`，最多 3 个，readOnly |
| 工具执行 | `lib/core/agent/agent_service.dart` | 解析 tasks/JSON、限制 3 个、超时 10~300s、交给编排器 |
| 编排器 | `lib/core/agent/sub_agent_orchestrator.dart` | worker 池并发（默认 2）、结果保序、失败隔离、取消、会话树落库 |
| Profile | `lib/core/agent/agent_profile.dart` | `subAgentResearcher`（webSearch/webFetch/webView）、`subAgentAppAnalyst`（应用搜索/详情/已安装 + 联网）、`subAgentScriptAuthor`（脚本库读/校验/安装 + browser-userscript Skill） |
| UI | `lib/page/agent/chat_list_view.dart` | `AgentToolType.subagent` 图标/标签 |
| 会话中心 | `lib/page/agent/agent_conversations_page.dart` | 「子 Agent」筛选 + 图标 |
| 提示词 | `lib/core/agent/agent_prompt.dart` | 多来源调研/多应用对比时调用 delegateTasks，简单问题不要拆 |

### 16.3 边界与限制

- 权限：`researcher` / `app_analyst` 只读；`script_author` 只拿脚本库工具，安装脚本必须经用户确认。
- 确认冒泡：子 Agent 没有自己的 UI；`AgentService.confirmationHandler` 把确认请求转发给父会话，由父会话确认卡统一处理（可链式嵌套）。
- 并发：默认 2，任务数最多 3；每个任务默认 120s 超时。
- 取消：主 Agent 停止时透传 `cancelled`；子任务未开始的标记已取消，已开始的会等其当前回合结束。
- 会话：子会话 owner=`assistant.subagent`、`instance=task:<id>`，`parentId/rootId` 指向主会话；消息落库前过 `SecretRedactor`。
- 未配置模型：每个子任务独立返回“未初始化”，不影响其他任务。
- 暂不支持嵌套子 Agent（子 Agent 的 toolAllowlist 不含 `delegateTasks`）；单任务取消仍只支持“主 Agent 停止”级别。

---

## 17. P5 深度拆分第一步（2026-12-01）

`AgentService` 仍是回合循环内核，但已把三类工具执行体剥出：

| 新组件 | 文件 | 职责 |
|---|---|---|
| `AgentFileTools` | `lib/core/agent/tools/agent_file_tools.dart` | `fileList/fileRead/fileApprove/fileWrite/fileEdit/fileMkdir/fileDelete/fileMove`、`scripts/` 写入 scope、审批 |
| `AgentScriptTools` | `lib/core/agent/tools/agent_script_tools.dart` | `scriptList/Read/Validate/Install/Uninstall`、脚本库安装/卸载 |
| `AgentSubAgentTool` | `lib/core/agent/tools/agent_subagent_tool.dart` | `delegateTasks` 参数解析、3 个上限、超时/取消、编排器调用 |
| `AgentWebTools` | `lib/core/agent/tools/agent_web_tools.dart` | `webSearch/webFetch/httpRequest/webView/requestDebug`、Cookie 策略/确认/审计、响应脱敏 |

`AgentService._executeTool` 现在先路由到这四个执行体，再进入剩余工具 switch；文件/脚本/Web 旧方法已从 `AgentService` 删除。`AgentService` 约 6770 行；`AgentTurnRunner` 拆分评估后延后（见 §19）。

## 18. Cookie P1 收尾（2026-12-01）

- 设置页 Cookie 卡片改为三态：**关闭 / 同站点 / 仅白名单**；已授权域名增删。
- 新增 `AgentCookieAudit`：只记录 time/domain/reason/attach/requiresConfirmation/confirmed，不记录 Cookie 值；上限 200 条。
- 新增「凭证边界审计」页面；设置页可进入，支持清空。
- `_httpRequest` 在策略判定后记录审计（原始 reason + 最终 attach + 用户是否确认）。
- 测试：`agent_cookie_audit_test`、`agent_cookie_policy_test`、`agent_cookie_settings_test`、`agent_http_request_test`、`agent_settings_tabs_test` 全部通过。


---

## 19. 剩余收尾（2026-12-02）

- 会话中心：每页 50 条 + 「加载更多」；搜索/筛选/刷新重置分页。
- Cookie 审计页：按携带状态/原因筛选；复制 JSON / 保存 JSON（当前筛选结果）。
- P6 聊天内任务卡：`SubAgentTasksCard` 按任务展示 agent/name、运行/完成/失败、结果摘要；超过 3 个可展开；点击看完整结果。
- P5 AI 助手页消息区使用 `AgentSurface`（分页/手势挂起/自动滚底 slot）。
- Cookie P1 三态 UI + `AgentCookieAudit` 审计（只记域名/判定，不记值）。
- P6 写操作子 Agent：新增 `script_author` Profile；`AgentConfirmationHandler` 让子 Agent 的安装确认冒泡到父会话。
- 仍未做（有意延后）：
  - `AgentTurnRunner` 拆分：`chat`/`_generateStep` 与 40+ 私有字段/流式 UI 状态强耦合，继续拆需要暴露大量内部访问器，收益低于回归风险；当前已通过 `AgentRuntime`/`AgentSessionController`/`AgentSurface` 实现 UI 与运行时分离。
  - P6 单任务取消/嵌套：需要新的任务句柄与 UI 注册表，避免只做“取消全部”的假功能。
  - 会话中心后端分页：当前 UI 每页 50 条已避免一次性渲染；store/后端 limit/offset 留到会话量真正变大后再做。

### 19.1 最终验证（2026-12-02）

- 定向回归：275 + 62 + 8（delegateTasks schema/兼容）条测试全部通过（覆盖子 Agent 写脚本/审批冒泡、Web 工具、Cookie 策略/审计/TTL、日志脱敏、会话中心导出、页面问答 Runner）。
- `dart analyze lib/`：0 error（仅既有 warning/info）。
- `flutter build apk --release --target-platform android-arm64`：成功，`build/app/outputs/flutter-apk/app-release.apk`（74.4MB）。
- SHA-256：`ab37e8242db48350a9feefdda5eec02c0de4c3db8c1d196492c62a2b330addfe`。

### 19.2 delegateTasks 参数 Schema 修复（2026-12-02）

现象：主助手调用 `delegateTasks` 连续返回「需要非空 tasks 数组」/「tasks 必须为对象」，数组和对象两种结构都被拒。

原因：`tasks` 在 `AgentToolParam` 中声明为 `type: 'json'`，生成给模型的 JSON Schema 是 `{"type":"object"}`；模型发数组被 schema/ActionController 拒绝，改发 `{"tasks":[...]}` 又被执行器当成非数组拒绝。

修复：
- `AgentToolParam(type: 'array')`，function-calling schema 改为 `array`，ActionController 按 `List` 校验。
- `AgentSubAgentTool` 解析兼容：数组、JSON 字符串数组、`{"tasks":[...]}`、单个任务对象、`{"0":{...}}` 数字键对象；任务项是 JSON 字符串时也会解一次。
- 新增回归：schema 必须是 array；上述四种结构都能执行。

### 19.3 子 Agent 会话直达（2026-12-02）

- 任务**开始执行前**先创建子会话并写入用户任务，`onSessionPrepared` 立即回报
  `index → sessionId`，卡片任务行在运行中就能进入，不必等整批任务结束。
- 运行中每 ~700ms 节流把子 Agent 消息增量写入同一会话；会话页 `live=true` 时
  每秒轮询共享 store，边跑边刷新（连续 3 分钟无变化后停止）。
- `SubAgentBatchResult.toText(includeSessions: true)` 在结束后仍追加机器可读索引块：
  `#0: ses_xxx`；预留空间，保证长结果截断时索引仍在。
- `delegateTasks` 工具结果包含该索引；聊天任务卡优先用运行中的内存索引，结束后回退到文本索引。
- 任务行显示“查看子 Agent 对话”入口，点击 push `SubAgentSessionPage`，用与主助手一致的 `AgentChatListView` 渲染完整子会话（用户指令/思考/工具卡/结论），底部标注“只读”。
- 新增 `AgentMessage.fromSessionMessage`，主助手恢复、会话中心与子会话查看共用同一套 `SessionMessage → AgentMessage` 映射。
- 兼容旧消息：没有会话索引时任务行不可点击；`tasks` 为对象包装/单任务/数字键对象时卡片仍能解析。

### 19.5 子 Agent 并发解压 Skill 竞态修复（2026-12-02）

现象：开启多个子 Agent 时初始化失败，日志为
`PathNotFoundException: Deletion failed, path = '.../files/agent_skills'`，
聊天气泡只显示“子 Agent 未初始化（可能未配置模型）”。

原因：主助手与每个子 Agent 各自 `new AgentSkillStore()`，多个实例同时执行
`ensureExtracted/ensureProfileSkills` 的“删除 + 重建”，后到的实例删除已被
前一个删掉的 `agent_skills` 目录，异常被 `initialize()` 吞成“未初始化”。

修复：
- `AgentSkillStore` 按目标路径维护**进程内共享 Future**（根目录 + Profile 目录），
  同一路径只解压/重建一次，其余实例复用结果。
- 删除目录改为 `_deleteIfExists`，并发下 `PathNotFoundException` 视为成功。
- `AgentService` 记录 `lastInitializeError`；子 Agent 初始化失败时把真实原因
  带回主对话（截断到 240 字），不再只提示“可能未配置模型”。
- 回归：3 个 store 并发解压根目录 + 同 Profile 目录，预置旧文件，全部成功且
  旧文件被清理。

### 19.6 对话列表流式渲染优化（2026-12-02）

问题：持续输出 Markdown 时每个 chunk 都触发列表重建，长回复明显掉帧。

结论：
- 列表本来就是 `ListView.builder`（reverse），**滚动时才创建可视区 + 600px
  cacheExtent 内的条目**；但分组/签名/元数据仍会对全部消息计算，属于 O(n) 的
  轻量遍历，不是一次性构建所有 Widget。
- 真正昂贵的是流式消息的 Markdown 解析/layout，以及外层重复订阅。

优化：
1. `AgentSurface` 去掉包在 `AgentChatListView` 外的 `ValueListenableBuilder`；
   列表内部已是唯一订阅者，避免每个 chunk 双重重建。
2. `AgentChatListView` 生成中合并高频 chunk：首个 chunk 立即渲染，之后 80ms
   窗口内的 chunk 合并为一次 `setState`（约 12fps）；非生成态仍即时刷新，
   生成结束/挂起解除时强制 flush，不丢最后一帧。
3. 流式 Markdown：当前正在生成的文本块关闭 `selectable`（SelectionArea 重建
   成本高），代码块即使已闭合也先走 compact 渲染，生成结束后再切回完整
   代码卡片。
4. `AgentMarkdownMessage` 按 `text + streaming` 缓存已解析 Widget；同一回合
   时间轴重建时，未变化的旧文本块直接复用，不再重复解析。

### 19.7 首页/浏览器双根分支（2026-12-02）

- `app_router.dart` 改为 `StatefulShellRoute.indexedStack`：
  - branch 0：`/` 首页（原有 HomePage / 底部导航 / AI tab）
  - branch 1：`/GStore/webView` 浏览器
- 两个分支的 Navigator 由 Shell 保活：回首页只 `goBranch(0)`，不 pop
  `WebPage`，标签页/WebView/滚动/表单状态保留；再进浏览器 `goBranch(1)`
  恢复上次 RouteMatchList。
- 新增 `AppShellNavigator`（`lib/core/navigation/app_shell_navigator.dart`）：
  - `showHome()` / `showBrowser()` 优先 `goBranch`，shell 未挂载时回退 GoRouter；
  - `browserVisible` 通知 WebPage 在首页时 pause WebView（保留状态，停脚本/媒体/定时器），回来 resume。
- 新增 `BrowserOpenRequests`：浏览器分支已存在时 `GoRouter.extra` 不会重新执行
  `initState`，外部链接/AI 链接改为先放请求，再由已挂载 WebPage 新建标签页。
- 返回键：Shell 把系统返回交给当前分支 Navigator；浏览器先处理地址栏/网页历史，
  到根后切回首页；首页 AI tab 仍先回来源 tab，其余情况退出 App。
- 关闭最后一个/全部标签页：清空会话后保留一个空白标签页并切回首页，不再 pop 浏览器分支。
- 测试：`app_router_branch_test`（路由归属）、`app_shell_navigator_test`
  （分支切换 state 保留）、`browser_open_requests_test`（跨分支 URL 传递）。

### 19.8 启动页偏好（2026-12-02）

- 设置 → 启动 → “启动时进入浏览器”（`SwitchListTile`，默认关闭）。
- 偏好用 SharedPreferences 轻量存储（`startup.open_browser`），`main()` 在
  `runApp` 前 `await StartupPreferences.load()`，避免受 Rust ConfigService
  水合时机影响。
- GoRouter 首次 `redirect` 消费一次：设置开启时把 `/` 改到 `/GStore/webView`，
  只影响冷启动/进程重建；之后回首页不会再次重定向。
- 显式入口优先：管理空间冷启动会 `cancelColdStartRedirect`；外部链接仍由
  `BrowserIntents` 打开浏览器。
- 测试：`startup_preferences_test`（默认值、持久化、单次消费、redirect）。

### 19.9 浏览器 UA 预设与自定义（2026-12-02）

- 浏览器设置新增「浏览器标识（UA）」分区：
  - 系统默认
  - Android · Pixel 10
  - iOS 18 · Pro Max
  - HarmonyOS
  - 用户自定义 UA（可添加/删除，添加后立即选中）
- 长按任意有值的 UA 复制到剪贴板。
- `WebViewSettings` 新增 `userAgent` 与 `customUserAgents`：
  - 优先级：显式 UA（预设/自定义）> 电脑模式 > 系统默认；
  - 开启电脑模式会清空显式 UA，选择预设/自定义会关闭电脑模式；
  - 设置变化返回浏览器后 `setSettings + reload` 生效。
- 测试：`web_view_settings_test`（优先级/JSON 往返）、
  `web_view_settings_page_test`（选择预设、添加自定义 UA）。
