# 004 M3 记忆文本模型 thinking-off 小矩阵续探执行单

- **状态**：已完成并收口（thinking-off probe 实验已完成；生产适配未授权）
- **Git 基线**：`main` @ `6b2d84f`（HEAD `6b2d84f3acd80ea962f34517ea9d390f804f91f5`；设计时工作区已存在上一轮未提交实施与文档改动，严禁 revert/清理：`.devin/agents/designer.md`、`Packages/MiniMateKit/Package.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/{ProbeArguments,ProbeReport,ProbeRunner}.swift`、`docs/handoffs/004-m3-memory-provider-validation-handoff.md`、`specs/004-m3-memory-offline/research.md` 已修改，`MemoryTextProbe.swift` 与 `MemoryTextProbeTests.swift` 为未跟踪新文件）
- **关键基线**：首轮 qwen3.8-flash 受控探测 13/13 exit0 且证据已落 `specs/004-m3-memory-offline/research.md`；适配前置因 S2/S3 语义 fail 与 token 校准覆盖不足而不通过；生产适配未授权
- **拍板决议摘要**：用户确认不单独审阅执行单并直接开工，按推荐项执行：1A 使用请求体顶层 `enable_thinking: false`；2A 采用一次性定向读取 `MM_MEMORY_TEXT_KEY` 赋值行注入 probe 子进程，但真实执行前仍需按红线当场逐实例确认。
- **设计通道**：单节点 `designer`，SWE-2.1 High

> **红线声明**
> - 不读取用户已配置的厂商信息（连厂商名称也不行）、Keychain、环境变量值、debug 原始数据、个人文本或个人声音样本；不打印/猜测/落盘任何 secret。
> - 设计阶段仅创建本执行单；本执行单未修改代码、测试、research、台账、地图或 Git 状态。
> - 前一轮一次性定向读取 `~/.zshrc` 的授权已消耗，**不得默认延续**。真实执行前必须按 §5.5 与 Step 5 当场确认本次凭证注入方式；未确认立即停止。
> - 本轮真实调用授权上限为额外 6 次，不是必须花完的额度。此前已发生 19 次真实调用（首轮 13 + 用户网络对比 6），累计硬上限写死 25 次且总费用不得超过 ¥1，先到先停；6 次之外不得自动重试、补跑、扩矩阵或改跑其他 probe。
> - 不改变默认 probe 行为，不改生产 `MemoryMaintenance` prompt/逻辑，不接生产适配；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：在不改变 `memory-text` 默认请求行为的前提下，增加显式 thinking-off 探测开关与脱敏观测字段，然后按用户已授权的“方案 B”执行最多 6 次小矩阵，验证 qwen3.8-flash 关闭思考后对记忆抽取语义、schema 稳定性、latency 与 output tokens 的影响，并把证据追加到 research；本轮仍不进入生产适配。
- **选择理由（主会话已定题，前置依赖已核验）**：首轮真实探测证实协议/鉴权/JSON Schema 基本可用，但 11 个成功响应均有 reasoning 类字段、completion tokens 均值约 708、成功 HTTP200 p50≈10.05s/p90≈19.75s，且 S2/S3 语义 fail。用户已明确授权在主会话提议的 6 次小矩阵基础上再测 thinking 控制。
- **摸底关键发现**：
  1. 现有 probe request body 精确只有 `model,messages,response_format` 三个顶层 key，测试明确禁止 `enable_thinking` 等参数；因此必须做显式、默认行为完全不变的 CLI/请求 seam，不能顺手改变默认行为。
  2. 阿里云百炼官方文档（本次重新核验，查询日期 2026-12-05）确认 qwen3.8-flash 是混合思考模型且默认开启思考；直接 HTTP/curl 调用时 `enable_thinking` 应放在请求体顶层，Python SDK 才放 `extra_body`。
  3. 官方 FAQ 用 `reasoning_content` 与 `usage.completion_tokens_details.reasoning_tokens` 判断思考是否实际启用；现有 probe 只记录“任意 key 含 reasoning”的布尔值，可能被 usage 细粒度字段本身触发，需补 numeric/precise 观测才能可靠判定。
  4. 原执行单已冻结并附有复审闭环记录；直接改写其 §5/§6 会污染已执行基线。因此本单采用续篇，不修改原执行单。

### 2. 待用户拍板的决策清单

1. **thinking-off 的 wire 参数**
   - **1A（推荐）**：`--thinking off` 映射为直接 HTTP 请求体顶层 `"enable_thinking": false`。理由：官方文档对该参数的直接 HTTP 顶层位置、true/false 语义和 qwen3.8-flash 混合思考默认开启均有闭环说明；本轮只验证二元关闭，不混入 `reasoning_effort`/`thinking_budget`。
   - **1B**：改用顶层 `"reasoning_effort": "none"`。它也经官方文档确认可关闭 qwen3.8-flash 思考，可同时表达档位，并与 Responses API 文档推荐的长期方向更一致；但阿里云 Chat Completions 文档没有像 `enable_thinking` 那样对该参数的直接 HTTP 顶层位置给出逐字说明，且会引入档位语义。*差量：若选 1B，CLI 表面仍是 `--thinking off`、parse 测试不变；只需把 §5.2–§5.4 的 wire key、report 文案与请求 body 测试从 `enable_thinking:false` 改为 `reasoning_effort:"none"`。仍不得同时发送 `thinking_budget`。*
2. **本次真实执行的凭证注入方式**
   - **2A（推荐）**：真实执行前，主会话当场询问并获得用户对本实例的明确同意后，才一次性、定向读取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行，仅注入最多 6 条 probe 子进程环境；不读取其他配置，不打印、不落盘、不复用。每次后续新授权期都必须重新询问。
   - **2B**：用户自行在运行环境中预注入/自行执行 6 条命令并提供脱敏报告，agent 完全不接触 `.zshrc` 或 Key。*差量：若选 2B，Step 5 的真实执行主体改为用户，实施方只负责命令、判读模板与 research 汇总；不得在缺失凭证时自行读取 `.zshrc`。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点（本设计已逐条读源码核验）

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `MemoryTextProbeOptions` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift:88-111` | 现有 public options 含 baseURL/model/keyEnv/maxCalls/timeout/only；新增 thinking mode 时必须把新参数放在 initializer 末尾并给默认值，避免破坏现有调用 |
| `parseMemoryText` | `ProbeArguments.swift:490-554` | 现有 CLI 只识别 `--base-url/--model/--key-env/--max-calls/--timeout-s/--only`；`--key` 等 secret 参数继续未知 |
| `MemoryTextProbeValidatedConfiguration` | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:210-243` | 程序化配置边界；maxCalls/timeout 已有强制校验，thinking mode 为类型安全枚举，无需字符串校验 |
| `MemoryTextProbePlan.networkCalls()` | `MemoryTextProbe.swift:435-491` | 13 个网络 probe canonical order 与样本定义；本轮不改 plan、不新增 probe、不加 repeat |
| `MemoryTextProbeRequestFactory.prepare` | `MemoryTextProbe.swift:545-581` | 请求 body 当前精确三顶层 key；必须由 configuration 控制是否追加 thinking key，P10 的 modelOverride 逻辑保持不变 |
| `MemoryTextProbeRunner.run` | `MemoryTextProbe.swift:617-680` | `--only` 对同一 probe 单进程最多执行一次；不得在此加自动重试或隐式 repeat |
| usage/envelope 解析 | `MemoryTextProbe.swift:931-1038` | 现有只解析 usage 三字段并以递归 key scan 得到 broad `hasReasoningField`；需补 precise reasoning content 与 numeric reasoning tokens，不能记录其原文 |
| `ProbeRunner.runMemoryText` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift:441-468` | 凭证只按变量名从 environment 读取；transport seam 已可供离线测试；本任务预期无需修改该文件 |
| `ProbeReport.renderMemoryTextReport` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift:173-267` | 现有 Markdown 表和脱敏尾部；本任务只增加 controlled setting 与 numeric/precise reasoning 观测列，不输出原文 |
| 离线测试 suite | `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift:8-829` | fake transport/manual clock 基础设施已齐备；新增测试必须沿用，禁止真实网络/真实 sleep |
| 原冻结基线 | `docs/handoffs/004-m3-memory-provider-validation-handoff.md` | 首轮施工图、真实探测复审和偏差止损已冻结；本任务不得改写该文件 |

#### 3.2 官方文档核验与实测陷阱（查询日期 2026-12-05）

| 事实 | 官方来源 | 本任务口径 |
| :--- | :--- | :--- |
| qwen3.8-flash 是 Qwen3.8 Flash 系列混合思考模型，默认开启思考 | `https://help.aliyun.com/zh/model-studio/deep-thinking` | 首轮“未显式传参”等价于观察官方默认行为 |
| `enable_thinking` 为 boolean，`true` 开启、`false` 不开启；非 OpenAI 标准参数；Python SDK 放 `extra_body`，不使用 SDK 而直接 HTTP/curl 时无需 `extra_body`，与 `model/messages` 一样放在 body 顶层 | `https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions` | 本 probe 使用 `URLRequest` 直接 HTTP，推荐项固定写顶层 `"enable_thinking": false` |
| qwen3.8-flash 的 `reasoning_effort` 默认值为 `xhigh`；可输入 `none,minimal,low,medium,high,xhigh,max`，实际档位映射为 `minimal/low→low`、`medium→medium`、`high/xhigh/max→xhigh`、`none→关闭思考`；非法值报错 | 同上 | 备选 1B 才使用 `none`；推荐项不发送该参数 |
| qwen3.8-flash 不支持同一请求同时设置 `reasoning_effort` 与 `thinking_budget`，同时设置会报错；两者存在档位/预算映射；两者均未设置时文档写默认 `thinking_budget=131072`、默认 `reasoning_effort=xhigh` | 同上 | 本轮严禁发送 `thinking_budget`，也严禁同时发送两个控制参数 |
| 官方未声明 `enable_thinking` 与 `reasoning_effort`/`thinking_budget` 普遍互斥；deep-thinking FAQ 还说明支持 `reasoning_effort="none"` 的模型同时传 `enable_thinking=False` 可 HTTP200 且无思考内容，示例中也存在 `enable_thinking` 与 `thinking_budget` 同传 | `https://help.aliyun.com/zh/model-studio/deep-thinking` | 这只能证明并非文档级普遍互斥；FAQ 的 `enable_thinking` 示例位于 `chat_template_kwargs` 语境且不是 qwen3.8-flash 专属顶层组合证明。为避免语义叠加，本矩阵每次只使用一个 thinking 控制参数 |
| `usage.completion_tokens_details.text_tokens` 包含 `reasoning_tokens`；`reasoning_tokens` 是思考过程 token 子集；未开启思考时该 details 可能为 null 或不返回 | `https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions` | 新增 numeric `reasoningTokens` 解析；它只作计数证据，不记录 reasoning 原文 |
| deep-thinking FAQ 建议用响应是否有 `reasoning_content`、用量中 `reasoning_tokens` 是否大于 0，以及 latency/completion_tokens 对比来确认思考是否实际开启；思考内容按输出 Token 计费 | `https://help.aliyun.com/zh/model-studio/deep-thinking` | 判定 thinking-off 是否生效必须同时看 precise content 信号、numeric tokens 与 completion/latency，不可只看 legacy broad yes/no |
| Responses API 参考页建议用 `reasoning.effort` 替代 `enable_thinking`，并称后者后续不再支持；该说明位于 **Responses API** 语境，而本 probe 使用的是 Chat Completions | `https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-responses` | 这只是长期 API 迁移信号，不能反推 Chat Completions 当前禁用 `enable_thinking`；本轮不得借机迁移 Responses API |
| qwen3.8-flash 模型页标称 max input 991,808、max output 131,072、thinking mode max input 983,616、max thinking chain 262,144；结构化输出支持，Qwen3.8-Flash 系列在 JSON Schema 支持列表 | `https://help.aliyun.com/zh/model-studio/qwen3-8-flash`、`https://help.aliyun.com/zh/model-studio/qwen-structured-output` | 首轮已实证默认思考下 `response_format` 可共存；thinking-off + schema 共存仍必须经 P1/P2 实测，不预先断言 |

- **累计费用/调用事实口径**：首轮 report 记录 13/13；用户随后自跑 P1 网络对比 6 次（vpn×3、vpn-bypass×3）。截至本单设计时累计 19 次，主会话估算费用约 ¥0.031；该估算是用户转告/控制台口径，agent 未访问账单，不能当作已核验账单事实。qwen3.8-flash 模型页列示华北 2 原价为输入 ¥0.8/百万 tokens、输出 ¥2.7/百万 tokens（缓存命中输入 ¥0.1/百万 tokens）；该公开单价只能用于粗略保守估算，控制台账单仍是唯一权威费用来源。
- **网络/延迟陷阱**：用户网络对比显示 output tokens 与 latency 强相关，归一化约 15 ms/output token，vpn 与 bypass 两组差异约 5%；因此 latency 对比必须同时给 raw elapsed 与 `elapsedMs/completionTokens`，不得把跨日期 raw latency 当严格 controlled benchmark。
- **首轮 reasoning 基线局限**：首轮 probe 未解析 `reasoningTokens` 或非空 `reasoning_content` 精确信号，report 的 broad `reasoning=yes` 不能 retroactively 拆出思考 token 数；本轮只能与首轮 completion/elapsed/schema/semantic 冻结值比较，不能伪造首轮 reasoning-token 对照。
- **取消计费风险（用户转告，designer 未独立核验截图）**：控制台截图显示此前 P9 取消调用仍有 total 840/output 189/status 0、服务端时长约 2.04s。故本轮矩阵**不跑 P9、不做取消实验**；如需取消计费验证必须另行授权。
- **测试环境陷阱**：离线测试必须 fake transport + manual clock；禁止真实网络、真实 sleep、真实环境变量值。`swift test` 沙盒仍沿用缓存环境变量与 `--disable-sandbox` 写法。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| 本执行单 `docs/handoffs/004-m3-memory-thinking-control-probe-handoff.md` | 已新增（设计阶段）/收口时可补充复审记录 | 作为本轮续探唯一执行单；不修改原冻结执行单 |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | 修改 | 新增 `MemoryTextThinkingMode`、options 字段、usage 文案与 `--thinking <default|off>` 解析；拒绝其他值与 secret 参数 |
| `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift` | 修改 | validated configuration 携带 mode；request factory 仅在 `.off` 时追加顶层 `enable_thinking:false`；usage 增加 `reasoningTokens` 解析；output assessment 增加 precise non-empty `reasoning_content` 检测；run report 增加 controlled mode |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift` | 修改 | report header 增加 controlled thinking setting；表格增加 `reasoning content` 与 `reasoning tokens` 两列；不输出任何原文/凭证 |
| `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift` | 修改 | 增补 CLI/body/report/usage/offline end-to-end 测试；保留默认行为兼容回归 |
| `specs/004-m3-memory-offline/research.md` | 修改（仅限真实执行后） | 追加本轮 6 次或实际停止前调用证据、对比指标、停止点与结论；不写 Key、完整响应、事实原文或个人文本 |
| `docs/HANDOFF_LEDGER.md` | 收口时更新 | 用户确认验收后记录本轮续探结论与后续生产适配仍待拍板；设计/施工期间不得提前更新 |

#### 4.2 明确不做清单（Non-Goals）

- 严禁修改：`MemoryMaintenance` 及所有生产 memory prompt/逻辑、`TextLLMProvider`、App 接线、realtime/tts probe、原冻结执行单、`docs/tech-selection.md`、tasks 勾选状态。
- 不做生产适配、不决定生产是否关闭思考、不改默认 probe 行为、不引入 `--reasoning-effort`/`--thinking-budget`/通用参数扫描、不实现 `--repeat` 或 runner 自动重试、不跑 P9/P10/取消/错误模型实验、不读取账单/控制台/其他厂商配置。
- 不新增第三方依赖，不把 API Key 写入命令参数、源码、fixture、日志、research、report 或本执行单。

### 5. 精确接口与行为契约

#### 5.1 CLI 契约

唯一新增选项形状（逐字更新 usage 对齐格式）：

```text
mm-probe memory-text [--base-url <url>] [--model <id>] [--key-env <VAR>]
                     [--max-calls <n>] [--timeout-s <seconds>] [--only <P1[,P2,...]>]
                     [--thinking <default|off>]
```

| 参数 | 默认值 | 精确解析/行为 |
| :--- | :--- | :--- |
| `--thinking` | `default` | 仅接受 `default` 与 `off`，解析大小写不敏感但内部归一为枚举；其他值（含 `on/true/false/none/low/medium/high/xhigh/max`）均 `invalidValue`。重复出现时按现有 CLI 选项风格最后一次生效。`default` 与不传完全等价：请求不增加任何 thinking key；`off`：请求顶层追加 `"enable_thinking": false` |
| 其他既有参数 | 不变 | 继续沿用原执行单 §5.5；`--max-calls` 仍是单进程上限而非累计预算；`--key-env` 只传变量名 |

退出码不变：参数/配置/凭证错误 exit 2；`stopReason` 为 nil 或 `max-calls-reached` exit 0，其余非 nil exit 1。模型语义/schema fail 是证据，不自动改 exit。

#### 5.2 Swift 类型与 request body 契约

`ProbeArguments.swift` 新增：

```swift
public enum MemoryTextThinkingMode: String, Sendable, Equatable {
    case providerDefault = "default"
    case off
}
```

`MemoryTextProbeOptions` 增加 `public let thinkingMode: MemoryTextThinkingMode`，并把 initializer 末尾改为：

```swift
public init(
    baseURL: String,
    model: String,
    keyEnv: String,
    maxCalls: Int,
    timeoutSeconds: Double,
    onlyProbeIDs: [MemoryTextProbeID],
    thinkingMode: MemoryTextThinkingMode = .providerDefault
)
```

`MemoryTextProbeValidatedConfiguration` 增加 internal `thinkingMode`；`MemoryTextProbeRunReport` 增加 public `thinkingMode`。`MemoryTextProbeUsage` 增加：

```swift
public let reasoningTokens: Int?
```

`MemoryTextProbeOutputAssessment` 增加：

```swift
public let hasReasoningContent: Bool
```

精确 body 规则：

- `thinkingMode == .providerDefault`：body 顶层 key 仍恰好为 `model,messages,response_format`；这是默认兼容回归的强断言。
- `thinkingMode == .off`：body 顶层 key 恰好为 `model,messages,response_format,enable_thinking`；其中 `enable_thinking` 是 JSON boolean `false`。
- 任何模式都不得出现 `extra_body` 这个 wire key（它只是 SDK 概念）、`reasoning_effort`、`thinking_budget`、`chat_template_kwargs`、`stream`、`temperature`、`max_tokens`、`max_completion_tokens`、`top_p`、`presence_penalty` 或其他采样/思考参数。
- `response_format` 与 messages 逐字沿用现有 factory/`MemoryMaintenance.request`；不得为 thinking-off 修改 prompt。
- `--thinking off` 是 request-shaping 配置，若用户显式选择 P10，也同样应用于 P10 的 invalid-model 请求；但本轮真实矩阵不选择 P10。不得为 P10 做特殊豁免。

#### 5.3 usage/reasoning 观测与 report 契约

- `usage.completion_tokens_details.reasoning_tokens` 只在为非负 Int 时记录到 `reasoningTokens`；缺失、null、Bool、负数、类型错误均记 nil。`missingUsageCount` 仍只看原三字段，不因 details 缺失而增加。
- `hasReasoningContent` 精确定义为：`choices[0].message["reasoning_content"]` 存在且不是 NSNull；若值是 String，则 trim 后非空才为 true；其他非 NSNull 类型保守记 true。只记录 Bool，绝不记录内容。
- legacy `hasReasoningField` 保持原递归 broad key-scan 语义不变，便于与首轮 report 列对齐；分析时不得把它单独当作“思考仍开启”的证明，因为 `completion_tokens_details.reasoning_tokens` 这个 key 本身也会命中。
- report header 在 `Key Env` 后增加一行。default 模式逐字为：

  ```text
  - **Thinking Control**: `default (enable_thinking omitted)`
  ```

  off 模式逐字为：

  ```text
  - **Thinking Control**: `off (enable_thinking=false)`
  ```
- 每行表格列顺序固定改为：`Probe | Sample | Purpose | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | summary chars | facts | obsolete | markdown | reasoning | reasoning content | reasoning tokens | L | L-T | Error`。
  - legacy `reasoning` 仍 yes/no/-；`reasoning content` 对 HTTP200 且 protocol error 不是 `invalidHTTPResponse` 时显示 yes/no，否则 `-`；`reasoning tokens` 显示整数或 `-`。
  - 固定尾部 `Raw model content, request bodies, Authorization headers, and key material are intentionally omitted.` 不变。
- report/research 只允许记录 controlled setting、hash 前缀、计数、布尔、usage 数字、latency、schema/semantic 状态；禁止 reasoning/facts/summary/响应原文。

#### 5.4 6 次真实矩阵与判定口径

执行顺序固定为 6 条彼此独立、串行的单调用命令；每条都是 operator-visible 的一次真实调用，**不得写 shell loop 隐去次数，不得改 runner 支持 repeat**。真实矩阵使用门禁已编译的 `.build/debug/mm-probe` 直接二进制，而不用 `swift run` 包装器，以把凭证环境限制在 probe 进程本身并避免每条命令触发构建侧效应：

```bash
# 均在 Packages/MiniMateKit 下执行；凭证必须已通过环境只注入该 mm-probe 子进程，命令行不得出现 Key
.build/debug/mm-probe memory-text --only P1 --max-calls 1 --timeout-s 30 --thinking off
.build/debug/mm-probe memory-text --only P2 --max-calls 1 --timeout-s 30 --thinking off
.build/debug/mm-probe memory-text --only P5 --max-calls 1 --timeout-s 30 --thinking off
.build/debug/mm-probe memory-text --only P6 --max-calls 1 --timeout-s 30 --thinking off
.build/debug/mm-probe memory-text --only P5 --max-calls 1 --timeout-s 30 --thinking off
.build/debug/mm-probe memory-text --only P6 --max-calls 1 --timeout-s 30 --thinking off
```

矩阵次序相对主会话草案做了一处不重排样本、只重排执行顺序的优化：把 P2 提前到第 2 次作为正向控制，并先各跑 1 次 P5/P6 再补第 2 次；这样可在最少调用内同时获得两个首轮失败点的首轮信号，且重复样本被其他调用自然隔开。总次数与样本构成仍是 P1×1、P2×1、P5×2、P6×2，不得扩项。

| 次序 | probe/样本 | 目的 | 继续/停止点与判定 |
| :--- | :--- | :--- | :--- |
| 1 | P1/M0 | 验证 `enable_thinking=false` 能与 endpoint/model/`response_format` 共存，且非流式 envelope 可解析 | 非零 exit、非 200、invalid envelope/no content/invalid JSON 立即停止；若 HTTP200 但已满足（`reasoningTokens>0` 或 `hasReasoningContent=true`），判定 off 未生效并停止，剩余 5 次不得消耗；不换参数重试 |
| 2 | P2/S1 | 正向语义+schema 控制：简单事实抽取在 thinking-off 下不应退化；提供同一样本与首轮 S1 的 token/latency 对照 | HTTP200 后 schema/semantic fail 不中断矩阵，作为证据；若 P1 或 P2 任一满足（`reasoningTokens>0` 或 `hasReasoningContent=true`），判定 off 未生效并停止，剩余 4 次不得消耗 |
| 3 | P5/S2 第 1 次 | 检验事实变化/同 key 更新语义是否改善 | 非零 exit 停止；semantic fail 不中断 |
| 4 | P6/S3 第 1 次 | 检验否定/不确定/助手自述过滤是否改善 | 同上 |
| 5 | P5/S2 第 2 次 | 检验 S2 结果稳定性与 token/latency 波动，不做隐式重试；与第 3 次共同计为两次独立观测 | 同上 |
| 6 | P6/S3 第 2 次 | 检验 S3 结果稳定性与 token/latency 波动；矩阵到此硬停止 | 不得因好奇/边界结果补跑第 7 次 |

判定口径写死：

- **schema 小样本稳定性**：仅当实际执行满 6 次，且本轮所有 HTTP200 且有 content 的响应均 `jsonValid=true`、`schemaViolationCodes` 为空，才可写“6 次小样本内 schema 稳定”；提前停止时只能写“已执行 N 次内 schema ...”的 partial 结论。任一 invalid/no-content/violation 都必须记 fail/部分失败。该结论不能外推为完整生产 schema 强制力证明。
- **语义适配前置**：P2 必须 pass；S2 两次均 pass 才可写“thinking-off 对 S2 有改善证据”；S3 两次均 pass 才可写“thinking-off 对 S3 有改善证据”。任一 fail/inconclusive 或 P2 fail，适配前置仍不通过，不得进入生产适配。
- **thinking-off 生效证据**：优先看 `reasoningTokens` 与 `hasReasoningContent`；任一成功响应 `reasoningTokens>0` 或 `hasReasoningContent=true` 都是思考仍活跃的强反证。若本轮所有成功响应均无非空 reasoning content 且没有任何 `reasoningTokens>0`，按官方 FAQ 可写“支持 off 生效”；其中至少一个响应明确返回 `reasoningTokens==0` 时证据强度写 high，全部缺失该 numeric 字段时只写 medium，并必须同时报告 completion tokens/latency 是否同向下降。completion tokens/latency 只作 corroborating quantitative evidence，不设主观“明显下降”门槛，也不反向覆盖 reasoning 反证。
- **output tokens/latency**：逐次记录 `completionTokens`、`elapsedMs` 与 `elapsedMs/completionTokens`（仅 completionTokens>0 时计算），并和首轮冻结值对比：P1 251 tokens/3837.9ms；S1 三次均值 completion 953.7 tokens、latency 18299.5ms；P5 758/8512.6ms；P6 756/10990.6ms。重复样本写 mean/min/max。由于跨日期网络与队列不可控，这些指标是方向性证据，不设生产硬阈值；不得只用 raw latency 断言模型变快。
- **归因边界**：授权矩阵没有同批次 thinking-on 对照，也不新增 seed/temperature 控制；服务端队列、自动/显式缓存状态也不受控（本轮 probe 不新增 cache 配置）。语义、token 与 latency 差异只能写成相对首轮冻结基线的方向性证据，不能写成严格因果证明。若后续需要同日 A/B、采样固定或缓存对照，必须另行设计并重新授权调用次数。
- **费用/次数**：本轮 executedNetworkCallCount 总计达到 6 或累计真实调用达到 25 即硬停止；任一估算/用户控制台反馈达到 ¥1 也停止。取消、失败、400/404 是否计费不得由 agent 断言。

#### 5.5 真实执行停止与凭证纪律

- 六条命令分别把 stdout/stderr 保存到 `/tmp/minimate-m3-thinking-off-<两位次序>-<probe 小写>.log`；按 §5.4 次序即 `01-p1`、`02-p2`、`03-p5`、`04-p6`、`05-p5`、`06-p6`。每条结束先核对 exit 与 report，再决定是否执行下一条。日志不得包含 Key；必须先在内存捕获 stdout/stderr 并用进程内存中的 exact key 做泄漏扫描，确认无泄漏后才写 `/tmp` 日志或汇报，不得用 shell redirection 把未扫描输出直接落盘；扫描结果只记录布尔。
- 任一命令 exit 非 0、凭证缺失、参数解析失败、传输/timeout/cancel、401/403/404/429/5xx/400，立即停止后续调用并汇报 partial evidence。
- P1 成功后，除 §5.4 前两步的 off 未生效停止规则外，HTTP200 后的 JSON/schema/semantic fail 不自动停止；它们是本轮要测量的证据。
- 真实执行前必须逐实例确认凭证注入授权（推荐 2A）；授权对话本身不得包含 Key。若用户不确认，实施方停止，不得读取 `.zshrc`、Keychain、shell rc、进程环境值打印或要求用户粘贴 Key。

### 6. 原子化施工步骤（自底向上）

- **Step 1：先写离线红灯测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift`
  - 改动要点：按 §7.1 先补 CLI、body、usage/report、P10、CLI end-to-end 测试；不得触碰真实网络。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MemoryTextProbeTests`（预期因新 API/行为未实现而失败）
- **Step 2：实现 CLI/options/config/request body**
  - 改动文件：`Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift`
  - 改动要点：新增 enum/options 字段/usage/parse；configuration 与 report model 携带 mode；factory 只在 `.off` 时追加顶层 boolean false；P10 不豁免；不得改 runner 顺序/retry。
  - 最小验证命令：同 Step 1，至少 CLI/body 用例转绿。
- **Step 3：实现 precise reasoning/usage 观测与 report**
  - 改动文件：`Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift`
  - 改动要点：解析 `completion_tokens_details.reasoning_tokens`；补 `hasReasoningContent`；增加 header 与两列；保持 legacy broad reasoning 和脱敏尾部。
  - 最小验证命令：同 Step 1，usage/report/redaction 用例转绿。
- **Step 4：离线门禁全绿后才可申请真实执行**
  - 改动文件：无（只运行验证）
  - 改动要点：执行 §7.2 全部离线门禁；禁止用真实 API 调试。
  - 最小验证命令：见 §7.2。
- **Step 5：凭证确认后执行 6 次矩阵**
  - 改动文件：无生产/测试改动；仅产生 `/tmp` 探测日志
  - 改动要点：先按 §7.2 同一离线命令重新执行 `swift build --disable-sandbox --product mm-probe`，确保 `.build/debug/mm-probe` 是当前二进制；再按 §5.5 当场询问并确认凭证注入方式；最后逐条执行 §5.4 六条直接二进制命令，最多 6 次。
  - 最小验证命令：每条 `.build/debug/mm-probe memory-text ...` 后核对 exit、日志、exact-key scan。
- **Step 6：research 落盘与独立复审**
  - 改动文件：`specs/004-m3-memory-offline/research.md`
  - 改动要点：追加本轮文档核验、矩阵逐次结果、对比表、停止点、费用/调用累计、结论；明确是否仍禁止生产适配。随后按项目流程走 task-review-loop。
  - 最小验证命令：`git diff --check && git status --short`，并复跑适用的离线测试（可用 `--skip-build` 视复审要求）。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 离线测试矩阵（全部 fake transport/manual clock，禁止真实网络/真实 sleep）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- | :--- |
| `MemoryTextProbeTests.swift` | CLI 正例 | `ProbeArguments.parse(["memory-text"])` | `thinkingMode == .providerDefault`；既有默认值不变；`--thinking off`/`--thinking OFF` 归一为 `.off`，`--thinking default` 归一为 `.providerDefault` |
| `MemoryTextProbeTests.swift` | CLI 反例 | `--thinking` 缺值、值 `on/true/false/none/low/xhigh/foo`、未知 `--enable-thinking` | 分别精确抛 `missingValue/invalidValue/unknownOption`；usage 含 `--thinking <default|off>` 且不含 secret 参数 |
| `MemoryTextProbeTests.swift` | 默认兼容回归 | 不传 thinking 构造 P1/S4 请求 | body 顶层 key 仍恰好 `model,messages,response_format`；无 `enable_thinking`；system/user 与 `MemoryMaintenance.request` 逐字一致 |
| `MemoryTextProbeTests.swift` | 请求正例 | `.off` 构造 P1 请求 | body 顶层 key 恰好 `model,messages,response_format,enable_thinking`；`enable_thinking` 为 Bool false；response_format/messages/hash 输入不变；无 `extra_body/reasoning_effort/thinking_budget/chat_template_kwargs` |
| `MemoryTextProbeTests.swift` | P10 边界 | `.off` 构造 P10 请求 | model 仍是固定 invalid probe model，且同样带 `enable_thinking:false`；不得特殊豁免 |
| `MemoryTextProbeTests.swift` | usage 正例 | fake `completion_tokens_details.reasoning_tokens=17` | result.usage.reasoningTokens == 17；核心三字段与 missingUsageCount 语义不变；表格对应列显示 `17` |
| `MemoryTextProbeTests.swift` | usage 边界 | details 缺失/null、reasoning_tokens 为 Bool/负数/字符串 | reasoningTokens == nil 且表格显示 `-`；missingUsageCount 不因此增加 |
| `MemoryTextProbeTests.swift` | reasoning content 精确检测 | message 中 `reasoning_content` key 缺失、为空字符串、为非空字符串，并叠加合法/非法 reasoning tokens fixture | `hasReasoningContent` 精确 true/false；legacy broad `hasReasoningField` 原语义不丢；report 不含 reasoning 原文 canary |
| `MemoryTextProbeTests.swift` | report 正例/脱敏 | default 与 off 两份 fake report，嵌 fake key、summary/fact/reasoning canary | header 分别精确显示 `default (enable_thinking omitted)` / `off (enable_thinking=false)`；列数与新列顺序正确；不含 key、Bearer 值、prompt、summary/fact/reasoning 原文 |
| `MemoryTextProbeTests.swift` | CLI 离线端到端 | 注入 fake transport，运行 `memory-text --only P1 --max-calls 1 --thinking off` | exit0；恰好 1 次 send；fake 捕获请求 body 含 false；stdout 含 controlled header/脱敏尾部，不含 fake key/内容 canary |
| `MemoryTextProbeTests.swift` | 既有兼容 | 现有取消、超时、停止、P8/P11、P10、schema、semantic、CLI 缺凭证测试 | 除明确新增的 header/列外行为不变；仍无真实网络/真实 sleep/真实环境变量值 |
| `ProviderInfrastructureTests` 等既有测试 | 兼容回归 | 5 个旧子命令与 memory-text 默认路径 | 旧子命令 parse/run 不变；memory-text 不传 `--thinking` 的请求 body 与首轮基线一致 |

#### 7.2 完整门禁命令清单（离线施工门禁，**不触发真实探测**）

```bash
# 1. 新增/修改探测入口目标测试
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter MemoryTextProbeTests

# 2. 既有记忆/探针重点回归
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter 'ProviderInfrastructureTests|MockTextLLMProviderTests|MemoryMaintenanceTests|TokenEstimatorTests|MemoryStoreTests|TurnRecorderTests|SessionContextBuilderTests|FactMergerTests|MoodTrendTests'

# 3. mm-probe 可执行产物编译
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift build --disable-sandbox --product mm-probe

# 4. 全量测试
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox
cd ../..

# 5. App Debug/Release 模拟器构建（确认包改动未破坏组合根编译）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-thinking-debug \
  build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-thinking-release \
  build CODE_SIGNING_ALLOWED=NO

# 6. 仓库状态与补丁格式
git diff --check
git status --short
```

这些门禁全部离线；`swift test`/`swift build` 不得执行 `memory-text` 真实命令。真实探测只能在门禁绿、用户确认凭证注入后按 §5.4 单独受控执行。

### 8. 项目附加产出要求

- research 追加内容必须包含：官方文档 URL 与查询日期、参数选择、6 条命令与实际执行次数、每次 probe/HTTP/ms/usage p/c/t/reasoning tokens/reasoning content/schema/semantic、累计 usage、与首轮 P1/S1/P5/P6 的 token/latency 对比表、`elapsedMs/completionTokens`、停止点、累计 19+N 次调用与费用估算口径、是否支持 thinking-off 生效、是否仍禁止生产适配。
- research 不得写 Key、完整 prompt/response、reasoning/fact/summary 原文、账单截图秘密或用户个人信息；合成样本措辞可引用既有 research 的样本 ID/hash，不重复扩散内容。
- 本任务不改模块边界/生产入口，预期无需同步 `docs/CODEBASE_MAP.md`；若实施方认为地图已有 memory-text CLI 细节需更新，必须先按 §9 上报。用户验收后按项目收口规则更新 `docs/HANDOFF_LEDGER.md`；T017/T021 仍不得勾选。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：私有 helper 命名、测试局部 fixture 拆分、格式与注释；不得改变本单对外 CLI/body/report/矩阵/隐私契约。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 官方参数核验与代码现状冲突，或需要改用/追加 `reasoning_effort`、`thinking_budget`、`chat_template_kwargs`、`max_completion_tokens`、采样参数；
  2. 需要修改文件改动表之外的文件，尤其 `ProbeRunner.swift`、`MemoryMaintenance`、生产适配、App、原冻结执行单或 tasks；
  3. 需要读取 `.zshrc`/Keychain/环境变量值但未获得用户对本实例的明确授权，或需要将 Key 放入命令参数/日志/fixture/report；
  4. 想为重复 P5/P6 增加 `--repeat`、runner 自动重试、并发、额外 probe 或第 7 次真实调用；
  5. P1/P2 显示 off 参数被拒绝或思考仍活跃且矩阵规则要求停止，或任一命令 exit 非 0；
  6. 真实结果不能支持语义/schema 改善，或 token/latency 证据不足；此时只能落盘证据并报回用户，严禁进入生产适配；
  7. 发现 report/research/log 泄漏 secret、响应原文或个人信息；
  8. 累计真实调用达 25、费用达 ¥1、用户撤销授权或凭证/网络环境无法在不扩大授权下继续使用。

停止时保留已获得的 partial report 与精确停止原因；未执行的授权次数自动作废，不得转为其他实验。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 实现通道：隔离写权限 implementer 因后台权限无法运行 swift/xcodebuild；主会话按同一最终代码重跑门禁并核验，实际编码仍由隔离 implementer 完成。
- Round 1（离线实现复审，独立只读 reviewer，SWE-2.1 High）：阻断项 0；两个非阻断测试加固建议未采纳（wire 字节级断言、非法值枚举补全），不影响后续真实执行。
- Round 1 门禁实测：`MemoryTextProbeTests` 27/27；重点回归 33+10；`mm-probe` build 通过；全量 swift test 460 项通过；App Debug/Release iOS Simulator 构建均 BUILD SUCCEEDED；`git diff --check` exit0。
- 真实矩阵：按授权执行 P1/P2/P5/P6/P5/P6 共 6 次，全部 exit0/HTTP200；累计真实调用 25/25，未执行第 7 次。
- Round 2（真实矩阵与 research 复审，同一 reviewer）：阻断项 0；确认 research 与日志逐格一致、无 secret/原文泄漏、无过度结论。非阻断格式建议：可补逐次 `elapsedMs/completionTokens` 与重复样本 min/max；wrapper 自动核对形式实质合规，后续执行单可显式允许。
- 最终结论：复审一致通过；生产适配仍因 S2/S3 语义 fail 禁止。本执行单已随 probe 实验收口提交并推送；未勾选 T017/T021，`HANDOFF_LEDGER.md` / `CODEBASE_MAP.md` 已在最终收口时按 probe 候选状态更新。
