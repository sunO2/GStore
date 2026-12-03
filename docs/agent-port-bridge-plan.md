# Agent 端口暴露与外部调用方案

> 目标：把 App 内的 AI 助手（Genkit + 工具 + 会话）以端口（HTTP）形式暴露，
> 让本机/局域网的其它 Agent（Claude、OpenCode、LangChain、Open WebUI、MCP Host 等）
> 可以直接调用。

## 0. P1 实现状态（分支 `feat/agent-http-bridge`）

已落地：

- `AgentEvent` 回合事件流（`lib/core/agent/agent_event.dart`）
- `AgentService` 事件埋点、单回合确认代理、单回合工具白名单
- `AgentBridgeServer`：Bearer token、回环/局域网绑定、串行队列、SSE、OpenAI 兼容层
- 端口服务挂载到 `AgentToolsModule`：随 AI 工具模块上线创建/启动、下线先停止
- 设置页「开放接口」（`lib/page/agent/agent_bridge_page.dart`）

P1 端点：`/healthz`、`/v1/agent/info`、`/v1/agent/models`、`/v1/agent/chat`、
`/v1/agent/chat/stream`、`/v1/agent/cancel`、`/v1/agent/tools`、
`/v1/agent/tools/:name`、`/v1/chat/completions`。

未包含（P2/P3）：会话列表/切换、MCP Server、确认回调、请求审计页、Android 前台服务保活。

## 1. 现状结论

| 事实 | 位置 | 影响 |
| --- | --- | --- |
| 已有「Dart 内起 HTTP 服务」先例：本地模型 OpenAI 兼容端点 `127.0.0.1:18321`，Bearer token，支持 `/v1/models`、`/v1/chat/completions` | `lib/core/llm/local_llm_service.dart:288-410` | 端口暴露不需要引入新框架，照此模式实现即可 |
| 助手核心是 `AgentService`，由 `AgentToolsModule` 持有并绑定到 `ModuleManager` | `lib/core/module/app_modules.dart:326-381` | 新服务可作为兄弟模块依赖 `agent_tools`，通过注册表拿实例 |
| `AgentService.chat()` 是**单飞**的：`if (_busy) return;` | `lib/core/agent/agent_service.dart:6421-6440` | 端口服务必须做请求队列，不能直接并发调用 |
| 流式文本通过 `ValueNotifier<List<AgentMessage>> messages` 通知，通知是**全量快照** | `agent_service.dart:1885`、`_notifyMessages` 1911 | 可直接 diff 出增量，但更稳妥是给 `AgentService` 增加显式事件流 |
| 工具可直接执行：`runTool(name, params)`；工具有 `inputJsonSchema`、`readOnly`、`alwaysSensitive` 等元数据 | `agent_service.dart:1361`；`agent_tool_spec.dart:190-193` | 可做工具直调与 MCP `tools/list` / `tools/call` |
| 会话存储 `AgentSessionStore` 每次 `load()` 是独立实例，默认 owner 是 `assistant:main` | `agent_session_store.dart:455-520`、`305-360` | 多客户端并发写同一会话需串行；API 会话默认会出现在主助手列表里 |
| 配置注册表以 Rust `schema.rs` 为唯一事实来源，Dart 只做镜像 | `lib/core/config/config_registry.dart:1-15` | 端口开关/密钥不要随手加 `ConfigKeys`，先用独立文件存储更稳 |
| macOS 仅 Debug entitlements 有 `com.apple.security.network.server` | `macos/Runner/DebugProfile.entitlements` | 打包 macOS Release 需补 Release entitlement |
| Android 已有 `INTERNET` 权限与前台服务声明 | `android/app/src/main/AndroidManifest.xml` | 回环/局域网监听本身不需要新权限；保活才需要前台服务 |

**结论**：最合适的做法是**在 App 进程内新增一个本机 HTTP Bridge**，复用现有
`AgentService` 与工具链，而不是另起一个脱离 App 的后端。原因：助手深度依赖 Flutter
插件（`path_provider`、`flutter_secure_storage`、`installed_apps`、WebView、Shizuku 等）
与 App 的模块/配置体系，拆成 headless 服务的改造成本远高于收益。

## 2. 方案对比

| 方案 | 优点 | 缺点 | 结论 |
| --- | --- | --- | --- |
| **A. App 内 HTTP Bridge（推荐）** | 复用全部工具/会话/模型能力；实现量小；桌面与 Android 同一套 | App 必须运行；Android 后台可能被系统杀 | ✅ 首选 |
| B. 只暴露模型网关（OpenAI 兼容） | 最简单；已有本地模型端点可参考 | 没有工具/会话，不算「Agent」 | 作为兼容层附带 |
| C. 独立 Dart/Rust 无头服务 | 可部署到服务器 | Agent 依赖大量 Flutter 插件，需重写存储/工具层 | 暂不做 |
| D. 只做 MCP Client | 已有实现 | 方向相反：是 App 调外部工具，不是外部调 App | 不满足需求 |
| E. Rust 模块内起 axum + FFI 回 Dart | 性能好 | 跨 FFI 回调复杂，Dart 侧已有 `HttpServer` 先例 | 不划算 |

## 3. 推荐架构

```
外部 Agent / curl / Open WebUI / MCP Host
        │  HTTP (loopback 或 LAN)
        ▼
┌──────────────────────────────────────────────┐
│ AgentBridgeServer (dart:io HttpServer)        │
│  ├─ auth: Bearer token / Host / Origin        │
│  ├─ router: chat / sessions / tools / models  │
│  ├─ SSE writer                                │
│  ├─ FIFO turn queue (AgentService 单飞)        │
│  └─ policy: 只读默认 / 敏感工具门禁            │
└───────────────┬──────────────────────────────┘
                │ 进程内调用
                ▼
        AgentService（单例，ModuleManager 注册）
        ├─ Genkit + 模型
        ├─ AgentToolCatalog / runTool
        └─ AgentSessionStore / Trace / MCP
```

### 3.1 为什么是「应用内服务」

- 端口服务与 UI 共用同一个 `AgentService`，外部调用会实时出现在 App 对话里，
  用户可观察、可中断、可确认，符合「AI 助手」的产品形态。
- 不重复初始化 Genkit、模型客户端、工具与 MCP 连接。
- 本地模型已有 `127.0.0.1:18321` 的先例，端口/鉴权/生命周期模式可以直接照搬。

### 3.2 端口与绑定

| 项 | 默认 | 说明 |
| --- | --- | --- |
| 端口 | `18322` | 与本地模型 `18321` 相邻，便于记忆；被占用则回退随机端口并在 UI 显示 |
| 绑定 | `127.0.0.1` | 默认只允许本机；Android 通过 `adb forward tcp:18322 tcp:18322` 从电脑访问 |
| 局域网 | 显式开关 → `0.0.0.0` | 需要提示风险；iOS 需 `NSLocalNetworkUsageDescription`，macOS 需 Release entitlement |
| 鉴权 | `Authorization: Bearer <token>` | token 首次生成后落盘，跨启动不变；UI 可复制/轮换 |
| 开关 | 默认关闭 | 设置页手动开启；可选「开机自启」 |

## 4. API 设计

### 4.1 原生 Agent API（推荐主入口）

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/healthz` | 无鉴权，仅返回 `{"status":"ok"}` |
| GET | `/v1/agent/info` | 当前模型、会话、是否忙碌、工具数量、版本 |
| GET | `/v1/agent/models` | 已配置模型列表（不含 apiKey） |
| POST | `/v1/agent/chat` | 非流式对话，返回最终文本与工具摘要 |
| POST | `/v1/agent/chat/stream` | SSE 流式对话（推荐） |
| POST | `/v1/agent/cancel` | 停止当前生成 |
| POST | `/v1/agent/confirm` | 回复确认卡片：`{message_id, choice}` |
| GET | `/v1/agent/sessions` | 会话列表 |
| POST | `/v1/agent/sessions` | 新建会话 |
| POST | `/v1/agent/sessions/switch` | 切换当前会话 |
| GET | `/v1/agent/sessions/:id/messages` | 会话消息 |
| GET | `/v1/agent/tools` | 工具清单（name/brief/inputSchema/readOnly） |
| POST | `/v1/agent/tools/:name` | 直接执行工具（默认只读，敏感需显式开启） |

对话请求：

```json
{
  "message": "帮我找几个开源的笔记应用",
  "session_id": "optional-session-id",
  "stream": false,
  "confirm_policy": "deny"   // deny | allow | callback
}
```

非流式响应：

```json
{
  "id": "resp-...",
  "session_id": "...",
  "text": "……",
  "reasoning": "……",
  "tool_calls": [
    {"name": "searchApp", "args": {"keyword": "笔记"}, "ok": true, "result": "..."}
  ],
  "finish_reason": "stop",
  "usage": {"input_tokens": 0, "output_tokens": 0}
}
```

SSE 事件：

```
event: turn_start
data: {"turn_id":"turn-...","session_id":"..."}

event: message_start
data: {"message_id":"...","role":"assistant"}

event: text_delta
data: {"message_id":"...","delta":"……"}

event: reasoning_delta
data: {"message_id":"...","delta":"……"}

event: tool_call
data: {"message_id":"...","name":"searchApp","args":{...}}

event: tool_result
data: {"message_id":"...","name":"searchApp","ok":true,"result":"..."}

event: confirmation_required
data: {"message_id":"...","question":"是否允许安装？","options":["允许","拒绝"]}

event: turn_end
data: {"status":"ok","finish_reason":"stop","usage":{...}}

event: error
data: {"message":"..."}
```

关键实现：给 `AgentService` 增加一个 `Stream<AgentEvent>`（broadcast），在现有
流式/工具/确认/回合结束节点 `add` 事件。相比在 Bridge 里 diff `messages` 快照，
显式事件能准确区分「重试清空」「工具消息插入」「A2UI」等情况。

建议埋点（都是现成位置）：

| 事件 | 埋点 |
| --- | --- |
| `turn_start` | `chat()` 开头（`agent_service.dart:6421` 附近） |
| `message_start` | `_ensureActiveStreamMessage()`（`agent_service.dart:6180` 附近） |
| `text_delta` / `reasoning_delta` | `_applyStreamText()`（`agent_service.dart:3751`） |
| `tool_call` | `_executeToolRequest()` 执行前（`agent_service.dart:6317`） |
| `tool_result` | `_executeToolRequest()` 返回后 |
| `confirmation_required` | `_requestUserConfirmation()`（`agent_service.dart:3185`） |
| `turn_end` / `error` | `chat()` 的 `finally` / `catch`（`agent_service.dart:6630` 附近） |

### 4.2 OpenAI 兼容层（低成本高收益）

外部很多 Agent 框架默认只会说 OpenAI 协议，因此附带：

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/v1/models` | 返回当前助手模型 |
| POST | `/v1/chat/completions` | 把最后一条 user 消息送进 `AgentService.chat`，按 OpenAI 格式返回/流式 |

限制要说清楚：模型侧会带 App 的 system prompt 与工具，不是裸模型；`tools` 参数
暂不透传。可加 `?raw=1` 只做纯文本对话（不启用工具），或后续做真正的消息历史映射。

### 4.3 MCP Server（面向「让别的 Agent 调 GStore」）

MCP 是外部 Agent 调用工具最通用的方式。实现 Streamable HTTP：

- `POST /mcp`，JSON-RPC 2.0，Bearer 鉴权，可选 `Mcp-Session-Id`。
- `initialize` 返回 `protocolVersion: 2025-06-18`、`capabilities.tools`。
- `tools/list` 由 `AgentToolCatalog.enabled` 生成，`inputSchema` 直接用
  `spec.inputJsonSchema`（`agent_tool_spec.dart:190`）。
- `tools/call` 调 `service.runTool`，按策略拦截敏感工具。

这样 OpenCode / Claude Desktop / 其它 MCP Host 可以把 GStore 的
`searchApp`、`getAppInfo`、`installedApps`、`webFetch` 等当成自己的工具使用，
而 App 侧仍然保留审计与确认能力。

## 5. 核心改造点

### 5.1 事件流（必须先做）

```dart
sealed class AgentEvent {
  const AgentEvent(this.turnId);
  final String turnId;
}

class AgentTextDelta extends AgentEvent {
  const AgentTextDelta(super.turnId, this.messageId, this.delta);
  final String messageId;
  final String delta;
}

class AgentToolCall extends AgentEvent {
  const AgentToolCall(super.turnId, this.messageId, this.name, this.args);
  final String messageId;
  final String name;
  final Map<String, dynamic> args;
}

class AgentTurnEnd extends AgentEvent {
  const AgentTurnEnd(super.turnId, {this.error, this.finishReason});
  final String? error;
  final String? finishReason;
}
```

`AgentService` 内：

```dart
final StreamController<AgentEvent> _events =
    StreamController<AgentEvent>.broadcast();
Stream<AgentEvent> get events => _events.stream;

void _emit(AgentEvent event) {
  if (!_events.isClosed) _events.add(event);
}
```

注意：`chat()` 会把异常吞掉并转成一条「抱歉，请求失败」消息（`agent_service.dart:6630`
附近），所以必须在 `catch` 里记录并 `_emit` 一个 `error` 事件，Bridge 才能返回
非 200。

### 5.2 请求队列

`AgentService.chat()` 在 `_busy` 时直接 return（`agent_service.dart:6435`）。
Bridge 必须串行化：

```dart
Future<void> _tail = Future.value();

Future<T> _enqueue<T>(Future<T> Function() task) {
  final next = _tail.then((_) => task());
  _tail = next.then((_) {}, onError: (_) {});
  return next;
}
```

队列满/等待超时返回 `429`，并带 `Retry-After`。

### 5.3 工具策略（安全核心）

新增一个 Profile：`AgentProfiles.externalApi`（`agent_profile.dart`）：

- 默认只读白名单：`searchApp`、`getAppInfo`、`updateApps`(只读检测)、`installedApps`、
  `fdroidRepo`、`webSearch`、`webFetch`、`httpRequest`、`fileList`、`fileRead`、
  `loadProtocol`、`use_skill`。
- 写操作（`downloadApp`、`installApp`、`manageApp`、`fileWrite`、`fileDelete`、
  `themeControl`、`configManager`、`webdavSync`、`backup`、`proxy` 等）默认不暴露。
- 设置页提供「允许写操作」总开关；开启后仍要求每次请求带
  `"allow_mutations": true`，且 `alwaysSensitive` 工具需要 `"confirm": true`。
- API 模式无法弹 UI，确认策略三选一：
  - `deny`（默认）：直接拒绝敏感操作；
  - `allow`：仅对白名单内的敏感操作放行（高风险，需二次确认开启）；
  - `callback`：SSE 发 `confirmation_required`，客户端 `POST /v1/agent/confirm`
    回复，超时（如 60s）自动拒绝。

### 5.4 模块与生命周期

端口服务直接挂在 `AgentToolsModule` 上，**不新增 `agent_bridge` 模块**：否则
`agent_tools` 会多出一个活跃依赖者，`ModuleManager` 的依赖者检查会拒绝关闭
AI 工具模块。集成方式：

```dart
class AgentToolsModule extends AppModule {
  AgentService? _agentService;
  AgentBridgeServer? _bridgeServer;

  @override
  Future<void> onInit(ModuleContext context) async {
    _agentService ??= AgentService();
    _bridgeServer = await AgentBridgeServer.create(
      AgentServiceBridgeBackend(_agentService!),
    );
  }

  @override
  Future<void> onRegister(ModuleContext context) async {
    context.bindService?.call(AgentService, _agentService!);
    context.bindService?.call(AgentBridgeServer, _bridgeServer!);
    if (_bridgeServer!.settings.enabled) await _bridgeServer!.start();
  }

  @override
  Future<void> onUnregister(ModuleContext context) async {
    await _bridgeServer?.stop();   // 必须先停，避免端口指向已 dispose 的服务
    _bridgeServer = null;
    _agentService?.dispose();
    _agentService = null;
  }
}
```

这样关闭 AI 工具模块时端口服务也会一起停止，不会留下悬空后端。

### 5.5 设置存储

不要急着改 Rust `schema.rs` 与 Dart 镜像（配置注册表有严格校验测试）。MVP 用：

```
<ApplicationSupport>/agent_bridge/settings.json   # enabled/port/bind/allowMutations/...
<ApplicationSupport>/agent_bridge/token            # 32 字节随机 token
```

与 `LocalLlmService` 的 `.local_llm_token` 模式一致。稳定后再迁移为
`agent.bridge.*` 配置项。

### 5.6 UI

在 `lib/page/agent/agent_settings_page.dart` 增加「开放接口」分组：

- 开关、端口、绑定地址、令牌（复制/轮换）、实际监听地址；
- 允许写操作开关（危险样式 + 确认弹层）；
- 请求日志（最近 N 条：时间/路径/状态/耗时/工具）；
- 「复制 curl 示例」。

## 6. 文件布局建议

```
lib/core/agent/bridge/
├── agent_bridge_server.dart      # HttpServer 生命周期 + 路由
├── agent_bridge_backend.dart     # 抽象后端（便于测试）
├── agent_bridge_auth.dart        # Bearer / Host / Origin 校验
├── agent_bridge_settings.dart    # 文件存储 + token
├── agent_bridge_events.dart      # SSE 事件编码
├── agent_bridge_queue.dart       # FIFO 队列 / 取消
├── openai_compat.dart            # /v1/chat/completions
└── mcp_server.dart               # /mcp JSON-RPC（阶段 3）
lib/core/agent/agent_event.dart   # AgentEvent 定义（或在 agent_service 内）
lib/page/agent/agent_bridge_page.dart
test/core/agent/bridge/           # fake backend 单测
```

## 7. 分阶段实施

| 阶段 | 内容 | 工作量 | 价值 |
| --- | --- | --- | --- |
| **P1 MVP** | `AgentEvent` + HttpServer + token + `/healthz` `/info` `/chat` `/chat/stream` + 设置页开关 + 模块生命周期 | 1-2 天 | 立即可用：curl / 脚本可调助手 |
| **P2 会话与工具** | 会话列表/切换、`/tools` 直调、只读 Profile、队列/取消、OpenAI 兼容层 | 2-3 天 | 多客户端、LangChain/Open WebUI 可用 |
| **P3 MCP & 确认** | `/mcp` 服务端、确认回调、审计日志页、限流、LAN 绑定 | 3-4 天 | 其它 Agent 以标准协议调用工具 |
| **P4 保活与多会话** | Android 前台服务、每客户端独立 owner/session、空闲回收 | 2-3 天 | 真正可长期运行 |

## 8. 安全与平台注意事项

- **默认回环 + 默认关闭 + 默认只读**，三者缺一不可；`0.0.0.0` 必须显式开启并二次确认。
- 校验 `Host`（回环时必须是 `127.0.0.1:port` / `localhost:port`），拒绝可疑 `Origin`，
  防 DNS rebinding / 浏览器 drive-by 请求。
- 请求体大小上限（如 1 MB）、单 turn 超时（如 10 分钟）、每 token 速率限制。
- 日志与响应统一走 `SecretRedactor`（`lib/core/security/secret_redactor.dart`），
  不返回 apiKey、Authorization、Cookie。
- 端口服务暴露的是**设备能力**（安装、文件、网络、代理），比普通聊天风险高；
  建议设置页明确列出「当前开放的工具」。
- **Android**：App 被杀死后端口消失；需要长期在线时复现有
  `flutter_foreground_task` 前台服务模式（`AndroidManifest.xml` 已声明多种
  `foregroundServiceType`）。`adb forward tcp:18322 tcp:18322` 可用于真机调试。
- **iOS**：回环可用；局域网绑定需要 `NSLocalNetworkUsageDescription`，且后台会被挂起，
  不适合当常驻服务。
- **macOS**：Release 需补 `com.apple.security.network.server`（Debug 已有）。
- **Web**：`dart:io HttpServer` 在 Web 平台不可用；该功能仅桌面/移动端。

## 9. 验证方式

```bash
# 假设已开启服务，token 为 $TOKEN
curl http://127.0.0.1:18322/healthz

curl -H "Authorization: Bearer $TOKEN" \
     http://127.0.0.1:18322/v1/agent/info

curl -N -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"message":"你好"}' \
     http://127.0.0.1:18322/v1/agent/chat/stream

curl -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"model":"gpt-4o-mini","messages":[{"role":"user","content":"你好"}]}' \
     http://127.0.0.1:18322/v1/chat/completions
```

Android 真机：

```bash
adb forward tcp:18322 tcp:18322
curl http://127.0.0.1:18322/healthz
```

## 10. 需要确认的问题

1. **调用方是谁**：只是本机脚本/另一个 Agent，还是要给局域网/公网访问？
2. **是否需要多客户端并发**：单助手串行够用，还是要每个客户端独立会话？
3. **是否允许外部触发写操作**（下载/安装/改配置），还是只读查询？
4. **是否要 MCP**：如果调用方是 Claude/OpenCode 等 MCP Host，P3 的 MCP Server
   比自定义 REST 更省事。
5. **宿主平台**：Android 真机、macOS 桌面，还是准备部署到服务器？
   （服务器场景需要重新评估 headless 方案。）
