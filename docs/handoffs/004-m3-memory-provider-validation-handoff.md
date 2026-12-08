# 004 US1 第二阶段：记忆整理文本模型（qwen3.8-flash）探测方案与厂商验证执行单

- **状态**：已阶段性收口（后续生产适配、T017/T021 与 SC-001/002/003 均已由 `004-m3-us1-memory-production-handoff.md` 验收收口）
- **Git 基线**：`main` @ `6b2d84f`（2026-12-05 启动时 HEAD `6b2d84f3acd80ea962f34517ea9d390f804f91f5`；启动前工作区仅本执行单有未提交修改）
- **直接前置**：第一阶段 Mock 记忆链路已用户验收（台账 `docs/HANDOFF_LEDGER.md` 有记录）；`TextLLMProvider`、`MemoryMaintenance`、事务与刷新链路已落地并经真实代码核验
- **已确认决议**：
  1. 第一候选文本模型为用户拍板的阿里百炼 `qwen3.8-flash`；现有语音 realtime 模型 `qwen3.8-omni-flash-realtime` 只作为后续备选验证方向，**不在本轮默认施工**；
  2. 用户已提供非敏感 realtime 形式 endpoint：`wss://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com`；据此确认 region 为华北 2（北京）、业务空间 host 为 `ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com`，qwen3.8-flash 探测使用官方 OpenAI 兼容 HTTPS 派生 base URL `https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1`；
  3. 凭证路径：专用环境变量 `MM_MEMORY_TEXT_KEY`，用户已确认配置完成；Key 只由探测进程运行时读取，不得出现在命令参数、日志、fixture、文档或 agent 输出中；
  4. 首轮真实调用上限：最多 20 次 / ¥1；用户已在 2026-12-05 对 §6 推荐矩阵明确授权真实调用，采用 2A（计划 13 次+预留 ≤7 次）、3A（首轮不覆盖默认采样/输出参数）、4A（进程记录 usage，用户控制台自查费用）；**严禁超过 20 次或 ¥1，先到先停**；
  5. 沿用第一阶段决议：情绪段本地预算默认 150，Debug 滑块 100...500/步长 10 且仅组合根内存保存、重启复位、独立于 provider 类型；本地估算仅临时长度控制；真实计数校准/窗口/输出预留为接入生产前硬门禁。
- **拍板摘要**：用户已提供北京业务空间 endpoint、确认 `MM_MEMORY_TEXT_KEY` 已配置，并授权按推荐项 1A/2A/3A/4A 执行首轮真实探测；本阶段仅施工受限探测入口、运行 §6 矩阵并落盘研究证据，生产适配另行拍板。
- **凭证执行授权补充（2026-12-05，真实探测前）**：用户明确批准为本次真实探测**一次性、定向**读取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行，仅用于把值注入探测子进程环境；不得读取其他行或其他配置，不得打印、落盘、复用该值。这是对“agent 不读取环境变量值”的一次性逐实例例外；后续默认路径仍是由用户/运行环境预注入，probe 进程运行时读取。
- **设计通道**：单节点高思考 designer 差量修订。

> **红线声明**
> - 不读取用户已配置的厂商信息（包括名称）、配置数据、Keychain、环境变量值、debug 原始数据或个人声音样本；不打印/猜测任何 secret。
> - 设计阶段禁止真实 API 调用；定稿后仅允许按 §6 已授权矩阵做 qwen3.8-flash 受控真实探测，禁止实时模型探测、扩大调用范围或扫描其他服务。
> - 首轮探测全部使用合成文本，严禁使用真实个人文本；不读取现有 App 配置；真实验收时用户掌控输入。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：用受控实测验证 `qwen3.8-flash` 是否满足记忆整理合同（一次非流式调用输出 `{summary, facts[], obsolete[]}` JSON），通过 token 校准硬门禁后补真实适配，最终完成 T017 真实适配、T021 真实回忆与时效验收，关闭 US1 的 SC-001–SC-003。
- **选择理由（用户已拍板，前置依赖已核验）**：`qwen3.8-flash` 官方文档（查询日期 2026-12-05）确认：文本输出、结构化输出在支持列表（JSON Schema 模式支持列表含 Qwen3.8-Flash 系列）、上下文 1,000,000 / 最大输入 991,808 / 最大输出 131,072，远超记忆整理需求；官方定位为响应速度快、推理成本低的 Flash 档，适配后台一次性整理场景。
- **realtime 不作第一候选的评估结论**（官方文档核验，2026-12-05）：`qwen3.8-omni-flash-realtime` 官方称输入模态含文本，但客户端事件文档未记录普通用户文本消息输入闭环，且无 `response_format` 结构化输出能力；Realtime WebSocket 是有状态长连接，不天然适配后台一次性记忆整理。仅保留为后续备选验证方向。
- **摸底关键发现**：
  1. OpenAI 兼容 Chat Completions endpoint 形如 `https://{WorkspaceId}.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions`；API Key 按 region 绑定且须与域名/计费方案配套，跨地域调用返回 401——**endpoint/region/host 与 Key 必须匹配，这是探测第 1 号风险**；
  2. `qwen3.8-flash` 为可思考模型，是否默认开启思考、思考 token 如何计入 usage/计费、如何控制思考开关，官方文档未在本次核验中闭环，**全部标待实测**；
  3. 未发现官方预请求 tokenizer 接口（待核验）；服务返回的 `usage` 是事后计数，不能当预请求预算依据，只能用于校准样本。

### 2. 已拍板决策

1. **endpoint / region / 业务空间 host：采用 1A（业务空间专属域名）**
   - 用户提供的非敏感 realtime 形式 endpoint 为 `wss://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com`；region 为华北 2（北京），业务空间 host 为 `ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com`。
   - qwen3.8-flash 探测按官方 OpenAI 兼容文档派生 HTTPS base URL：`https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1`；完整 Chat Completions path 为 `/chat/completions`。
   - Key 由 `MM_MEMORY_TEXT_KEY` 运行时注入，用户无需也不应向 agent 出示 Key 本体。
2. **首轮探测调用矩阵规模：采用 2A**
   - §6 计划调用 13 次 + 预留 ≤7 次（总计硬上限 20 次、费用硬上限 ¥1，先到先停）；覆盖协议连通/schema 稳定性/中文语义/usage/取消超时/错误分类/token 校准小样。
   - 矩阵之外的真实扩充（更多语义样本、更多校准点）须另行授权。
3. **请求参数基线：采用 3A**
   - 非流式；`response_format` 用 JSON Schema 模式（`strict: true`）；`temperature`、`max_tokens`、思考开关首轮按 §5.3 的"待实测/待拍板"口径执行——即首轮不显式覆盖官方默认，先用 P1–P4 观测默认行为（是否思考、输出稳定性、completion token 量级）；低温度/小 max_tokens 对比只在必要时动用预留且按 §5.9 停止汇报后另行确认，不自动消耗。
4. **费用核验方式：采用 4A**
   - 探测进程逐次记录 `usage` 三字段并输出累计 token 统计；具体单价不在执行单写死，费用核对由用户在百炼控制台自查，agent 不接触账单与配置；累计接近或达到 ¥1 即停止。

---

## 下篇：面向实施方的零歧义施工图（探测阶段部分；适配施工图待探测证据后补齐）

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点（本次已逐条读源码核验）

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `TextLLMProvider` / `TextLLMError` | `Packages/MiniMateKit/Sources/MMCore/TextLLMProvider.swift:3-8` | 协议 `completeJSON(system:user:timeout:) async throws -> Data`；错误枚举 `unavailable/timedOut/invalidResponse`。真实适配器只返回 JSON Data，不暴露厂商细节 |
| `MemoryMaintenance.request(turns:facts:rolling:)` | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:171-189` | **system/user 的唯一事实源**；探测样本必须经此函数构造，保证探测合同与生产合同逐字一致；rolling 模式追加"仅生成summary"指令。当前无访问级别修饰即 internal，`MMProbeCore` 仅增加 target 依赖仍不能跨模块调用；必须按 §4.1 做唯一一行 `package static` 可见性 seam，并保持其 `@MainActor` 隔离语义不变 |
| JSON 重试与归一化 | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:122-144` | M-1 一次 JSON 重试（附"上次输出不是合法 JSON"）；summary 非空且 ≤200 Character；category 白名单外归 `other`；key trim+小写、空 key/content 丢弃。**本地归一化逻辑不因 schema 强约束而移除** |
| 30 秒 deadline | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:160-169` | 注入 Clock 的 30 秒竞速超时，协作取消；适配器须遵守传入 timeout，取消须及时终结请求 |
| `MemoryExtraction` 解码 | `MemoryMaintenance.swift:128` 与 `contracts/memory-extraction.md` 响应 schema | 三字段缺失/类型错误/超长均视结构失败 |
| `TokenEstimator` | `Packages/MiniMateKit/Sources/MMMemory/TokenEstimator.swift:4-10` | 本地字符估算（非 ASCII 计 4、ASCII 计 1，×11/40 含 10% 余量）；**不是真实 token 计数**，仅作校准对照的 L 值 |
| mm-probe 凭证读取模式 | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift:441-447` | 现有 `--key-env` 模式：参数只传环境变量**名**，值在运行时从 `environment` 读取、缺失即报错退出；探测入口必须复用此模式，默认变量名 `MM_MEMORY_TEXT_KEY` |
| mm-probe 子命令分发 | `ProbeRunner.swift:44-68`、`ProbeArguments.swift:101-131` | 现有子命令 `list-drivers/realtime/tone-suite/tts/record-fixture`；新探测子命令按同模式追加 |
| 抽取合同 M-1–M-6 | `specs/004-m3-memory-offline/contracts/memory-extraction.md` | system/user 模板、响应 schema、行为约定；`specs/004-m3-memory-offline/quickstart.md` 第二节定义 SC-001 ≥8/10、SC-002 ≤60 秒 |
| 任务状态 | `specs/004-m3-memory-offline/tasks.md:61-65` | T017 真实适配、T021 真实 SC 验收均转本任务，未勾选 |

#### 3.2 官方文档核验与环境陷阱（查询日期 2026-12-05）

- **API Key 按 region 绑定**：调用某地域 endpoint 必须使用同地域创建的 Key，跨地域返回 HTTP 401 `invalid_api_key`（`Incorrect API key provided`）——该错误表示 Key 与 endpoint 地域不匹配，而非 Key 失效。来源：`https://help.aliyun.com/zh/model-studio/compatibility-of-openai-with-dashscope`。
- **域名两轨**：业务空间专属域名 `https://{WorkspaceId}.{region}.maas.aliyuncs.com/compatible-mode/v1`（官方推荐，仅限本业务空间 Key）与旧版集中域名 `https://dashscope.aliyuncs.com/compatible-mode/v1`（官方称仍可正常使用，支持跨业务空间 Key）并存；** endpoint 未提供前不得编写任何写死的 URL**。Base URL 必须与同一计费方案的 Key 配套，否则 401。来源：`https://help.aliyun.com/zh/model-studio/base-url`。
- **JSON Object vs JSON Schema 模式**：`json_object` 模式要求提示词含 "JSON" 关键词否则 400；`json_schema` 模式无此要求。本合同 system 提示词已含 "JSON"，两模式兼容，但探测固定使用 JSON Schema 模式。来源：`https://help.aliyun.com/zh/model-studio/qwen-structured-output`。
- **可思考模型口径未定**：`qwen3.8-flash` 模型页标注深度思考能力与思考模式上下文限制（思考模式输入 983,616、思考链 262,144），但默认是否思考、如何开关、思考 token 是否计入 `completion_tokens`/计费，本次文档核验未闭环——**全部待实测**，首轮响应须观测是否含 reasoning 类字段。来源：`https://help.aliyun.com/zh/model-studio/qwen3-8-flash`。
- **继承台账陷阱（实施探测入口时适用）**：裸写 `any Clock` 与 `Swift.Clock` 歧义，须写 `any MMCore.Clock`；沙盒内 `swift test` 须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- 其余依赖经只读核对，无新增已知坑点。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表（探测入口已随本单定稿获得施工授权；生产适配仍待探测证据后另行拍板）

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| 本执行单 | 修改 | 记录选定目标、授权范围、探测证据；探测通过后补适配施工图 |
| `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift` | 新增 | 受限专用探测实现：确定性合成样本集、`MemoryTextProbeRunner`、可注入非流式 HTTP transport、请求构造（必须经 `MemoryMaintenance.request` 逐字取得 system/user）、逐次脱敏结果模型；**不输出请求全文、Authorization、Key 或响应原文** |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | 微调 | 新增固定子命令 `memory-text` 与 `MemoryTextProbeOptions`；参数只允许 §5.5 列出的非敏感项；**严禁新增任何形式的 `--key`/secret 参数** |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift` | 微调 | 分发 `.memoryText`；复用 `:441-447` 的运行时环境变量读取模式但无需 ProviderRegistry/descriptor，默认变量名 `MM_MEMORY_TEXT_KEY`，缺失即 exit 2 且**不打印任何环境变量值**；错误输出须经 `SecretRedactor`；保留现有 public init 兼容，另加 internal memory-text transport 注入 seam 供离线 CLI 测试 |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift` | 微调 | 新增 `renderMemoryTextReport`，沿用现有 Markdown 表格/摘要风格渲染 §5.8 规定的脱敏字段与派生检查 |
| `Packages/MiniMateKit/Package.swift` | 微调 | 精确两处依赖补线：`MMProbeCore.dependencies` 追加 `"MMMemory"`（无环，因为 `MMMemory` 仅依赖 `MMCore`）；`MMConversationTests.dependencies` 追加 `"MMMemory"` 以便测试显式导入。不新增第三方依赖、不调整 products |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift` | 微调（必要可见性 seam） | **唯一允许改动**：把 `:171` 的 `static func request` 改为 `package static func request`，让同 package 的 `MMProbeCore` 直接逐字复用；不得改提示词、逻辑、参数、返回值，不得改 `public` 或加 `nonisolated` |
| `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift` | 新增 | 探测入口离线单元测试；沿用现有 `MMConversationTests` target（已依赖 `MMProbeCore`），不新增 test target；合成响应 fixture 覆盖 §7.1，零真实网络、零真实文本、零密钥 |
| `specs/004-m3-memory-offline/research.md` | 修改（探测执行时） | 落盘官方资料、协议实测、样本矩阵、usage 校准数据、p50/p90、失败与结论；不写 Key 或个人原文 |
| `specs/004-m3-memory-offline/contracts/memory-extraction.md`、plan/quickstart | 修改（适配阶段） | 探测后同步真实口径，不降低质量标准 |
| `Packages/MiniMateKit/Sources/MMConversation/Text/<选定适配器>.swift` 及测试 | 新增（适配阶段） | 仅探测通过、补齐施工图并用户再次拍板后实施 |
| `App/MiniMate/AppComposition.swift` | 修改（适配阶段） | 仅真实 provider 接线；具体改动适配阶段列全 |
| `docs/tech-selection.md` | 条件修改 | 实测推翻结论时同步修订 |
| `docs/CODEBASE_MAP.md`、HANDOFF_LEDGER、tasks | 收口时更新 | 真实 T017/T021 验收后才勾选 |

#### 4.2 明确不做清单（Non-Goals）

- 严禁修改：`TextLLMProvider`、除 §4.1 唯一一行 `package static` 可见性 seam 外的 `MemoryMaintenance` 与全部其他 `MMMemory` 生产代码、`MMProbeCore` 既有 realtime/tts 子命令实现、App 业务接线（探测阶段）。
- 不做：realtime 模型探测或适配、US2/US3/US4、形象、语音样本、多模型路由、自建后端、Mock 合成记忆迁移、通用厂商配置系统改造。
- 严禁以探测名义读取用户已配置的任何厂商信息、Keychain 或环境变量值。

### 5. 精确接口与行为契约

#### 5.1 可复用接口（不变）

```swift
public protocol TextLLMProvider: Sendable {
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
```

真实实现收敛鉴权、URL、HTTP/协议及响应提取，只返回 JSON Data。取消必须及时终结请求，超时遵守传入参数，禁止记录请求全文/凭证/个人事实。JSON 语义验证与一次重试仍属于 MemoryMaintenance，不在适配器重复重试以免倍增费用。探测阶段不改动此协议。

#### 5.2 官方文档核验结果（查询日期 2026-12-05；每项标注证据等级）

| 事实 | 来源（官方） | 证据等级 |
| :--- | :--- | :--- |
| `qwen3.8-flash`：模型调用 ID `qwen3.8-flash`；输入 Text/Image/Video，输出 Text；结构化输出"支持" | `https://help.aliyun.com/zh/model-studio/qwen3-8-flash` | 文档支持，实测待验证 |
| 上下文 1,000,000；最大输入 991,808；最大输出 131,072；思考模式最大输入 983,616、思考链 262,144 | 同上（按文档原文措辞记录） | 文档支持，实测待验证 |
| JSON Schema 模式：`response_format = {"type": "json_schema", "json_schema": {..., "strict": true}}`；`schema` 通过 `properties`/`required`/`additionalProperties`（官方推荐设 `false`）描述；Qwen3.8-Flash 系列在 JSON Schema 支持列表 | `https://help.aliyun.com/zh/model-studio/qwen-structured-output`、`https://help.aliyun.com/zh/model-studio/qwen-api-via-openai-chat-completions` | 文档支持，实测待验证 |
| Chat Completions endpoint 形状 `POST https://{WorkspaceId}.{region}.maas.aliyuncs.com/compatible-mode/v1/chat/completions`；旧版集中域名仍可用；Key 按 region 绑定、须与域名/计费方案配套 | `https://help.aliyun.com/zh/model-studio/compatibility-of-openai-with-dashscope`、`https://help.aliyun.com/zh/model-studio/base-url` | 文档支持，实测待验证 |
| OpenAI 兼容响应含 `usage`（`prompt_tokens`/`completion_tokens`/`total_tokens`） | OpenAI 兼容文档通用口径 | 文档支持，字段精确存在性与思考 token 口径**待实测** |
| 官方预请求 tokenizer / token 计数接口 | 本次核验未发现 | **待核验**；若无则不能预请求真实计数 |
| 价格/单价 | 官方模型页公示为准 | **本单不写死任何单价数字**；预算硬上限 ¥1 由用户拍板控制 |
| realtime 评估：`qwen3.8-omni-flash-realtime` 无 `response_format`、客户端事件文档未记录普通用户文本输入闭环、WebSocket 有状态 | realtime 官方文档（2026-12-05 前已核） | 文档结论，仅作备选方向 |

官方宣称能力不等于实测成功；凡"实测待验证"项以 §6 探测结果为准，差异先记录再决策，不静默绕过。

#### 5.3 探测请求规格（qwen3.8-flash，首轮真实调用已授权，限 §6 矩阵）

- **传输**：HTTP POST，非流式（不显式开启 `stream`）；`Authorization: Bearer <运行时从 MM_MEMORY_TEXT_KEY 读取>`；`Content-Type: application/json`；endpoint 固定为 `https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions`（由用户提供的北京业务空间 host 按官方 OpenAI 兼容路径派生）。
- **messages**：`system`/`user` 必须由 `MemoryMaintenance.request(turns:facts:rolling:)` 对**合成**轮次/事实构造，逐字复用生产合同（含 rolling 变体）；禁止手写近似提示词。
- **`response_format` 精确草案**：

```json
{
  "type": "json_schema",
  "json_schema": {
    "name": "memory_extraction",
    "strict": true,
    "schema": {
      "type": "object",
      "properties": {
        "summary": { "type": "string", "minLength": 1, "maxLength": 200 },
        "facts": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "category": { "type": "string", "enum": ["profile", "preference", "relationship", "event", "other"] },
              "key": { "type": "string", "minLength": 1 },
              "content": { "type": "string", "minLength": 1 }
            },
            "required": ["category", "key", "content"],
            "additionalProperties": false
          }
        },
        "obsolete": { "type": "array", "items": { "type": "string" } }
      },
      "required": ["summary", "facts", "obsolete"],
      "additionalProperties": false
    }
  }
}
```

  - `additionalProperties: false` 有官方依据（OpenAI 兼容 Chat 文档"推荐设置为 false"）；**`enum`/`minLength`/`maxLength` 是否被严格强制、嵌套层级支持粒度，官方文档未逐项说明，全部待实测（P2–P4 验证）**；不得在此之上再添加无官方依据的约束。
  - 口径差异预警：JSON Schema `maxLength` 按 Unicode code point 计，本地合同按 Swift `Character`（grapheme cluster）计，emoji/组合字符场景可能不一致——本地 ≤200 Character 校验仍是权威，schema 的 200 仅为服务端辅助约束，差异待实测记录。
  - schema 即使生效，`MemoryMaintenance` 的 M-2 归一化（未知 category 归 other、空 key 丢弃）仍保留为兜底，不移除。
- **参数表（待实测/待拍板项明确标注）**：

| 参数 | 取值 | 状态 |
| :--- | :--- | :--- |
| `model` | `qwen3.8-flash` | 已定（用户拍板） |
| `response_format` | 上述 JSON Schema 草案 | 草案已定，schema 细节强制力待实测 |
| `stream` | 非流式 | 已定 |
| `temperature` | 首轮不覆盖官方默认，观测后拍板（低温度候选） | **待实测/待拍板** |
| `max_tokens` / `max_completion_tokens` | 首轮不覆盖官方默认；生产候选为小上限（输出实际需求极小：summary ≤200 字 + 少量事实），但思考模式可能消耗输出额度致截断——**取值与参数名兼容性均待实测/待拍板** | **待实测/待拍板** |
| 思考开关（如存在 `enable_thinking` 类参数） | 首轮观测默认行为与响应字段，是否关闭待证据拍板 | **待实测/待拍板** |
| `presence_penalty`/`top_p` 等其他采样参数 | 不设置，用官方默认 | 已定（不覆盖） |

#### 5.4 真实计数与长度控制硬门禁（落到 qwen3.8-flash）

- **严格区分两类数字**：服务响应 `usage` 的 `prompt_tokens`/`completion_tokens`/`total_tokens` 是**事后真实计数证据**；`TokenEstimator` 的输出 L 是**本地估算**。若无官方预请求 tokenizer（待核验），`usage` **不能**作为预请求预算判断依据——预请求裁剪决策只能使用经校准的本地估算；`usage` 仅用于构建校准样本（L↔T 对照）。
- 校准矩阵：固定可重放合成语料，覆盖中文、英文、中英混合、标签协议文本、完整实际人格、事实/摘要/最近四轮组合、接近预期上限的长输入，并覆盖情绪预算 100/150/500 三档；逐样本记录 L、`usage.prompt_tokens`（T）、L−T、相对偏差、低估/高估。人格仅参考规则不变，完整人格成本单列，不裁剪人格或协议。
- 首轮 20 次预算内只能完成**小样校准**（§6 P12–P15）；其中 C3/C4 按 §5.7 只是合成标签/长输入近似，**不能声称覆盖完整实际人格、完整上下文组装或情绪预算 100/150/500 全档**；样本量与覆盖度大概率不足以闭合校准算法验证——**不足即停在探测阶段**，扩充校准矩阵须另行授权，不得把小样本伪装成完整校准。
- 校准算法或官方 tokenizer 选择、低估/高估分布、最坏偏差、有效信息保留率（带预置事实清单的合成样本裁剪前后对比）、真实窗口/输出预留/包装开销与安全余量全部落盘 research 后，经独立保留样本验证通过方可接线生产。
- 超限恢复策略（已验证超限错误码识别、可选记忆削减顺序、有限重试、耗尽可见失败）在探测后补精确契约；任何次数/削减顺序未实测闭合前不得假装策略已定。

#### 5.5 `memory-text` CLI 精确契约

**唯一子命令形状**（不写实现代码；实施时逐字更新 `ProbeArguments.usageText`）：

```text
mm-probe memory-text [--base-url <url>] [--model <id>] [--key-env <VAR>]
                     [--max-calls <n>] [--timeout-s <seconds>] [--only <P1[,P2,...]>]
```

样本/调用选择只通过调用粒度的 `--only` 表达，**不另设 `--sample`**：S1 要连续重复 P2–P4，M0/C4 又分别被不同探针复用，样本名过滤会造成调用次数歧义。

| 参数 | 默认值 | 精确解析/校验口径 |
| :--- | :--- | :--- |
| `--base-url` | `https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1` | trim 后用 `URLComponents(string:)` 解析；必须 scheme=`https`、host 非空、无 user/password/query/fragment，且原文不含任何 whitespace/control 字符；去掉末尾 `/` 后不得已经以 `/chat/completions` 结尾；运行时由它派生完整 endpoint `<base-url>/chat/completions`。不提供单独 `--endpoint`，避免 base/full 双参数歧义 |
| `--model` | `qwen3.8-flash` | trim 后非空且不得含 whitespace/control 字符；该值只用于正常调用。P10 固定改用无效模型 ID `mm-probe-definitely-invalid-model`，不随 `--model` 改变 |
| `--key-env` | `MM_MEMORY_TEXT_KEY` | 只表示环境变量**名**，trim 后非空；运行时在 `environment` 字典读取对应值并 trim，缺失或 trim 后为空即 exit2；不存在 `--key`、secret、token 或 credential 参数，出现即 `unknownOption` |
| `--max-calls` | `13` | 整数 `1...13`；它是本进程单次调用的硬上限，不是累计预算跟踪器，也不是预留调用授权开关 |
| `--timeout-s` | `30` | 有限正数；同时写入 `URLRequest.timeoutInterval` 并作为 runner 的竞速超时 |
| `--only` | 缺省表示全部计划网络调用 | 可重复或逗号分隔；大小写不敏感但内部归一为 `P1` 等大写；去重后**永远按计划顺序而非参数顺序**执行。只允许网络调用 ID `P1,P2,P3,P4,P5,P6,P7,P9,P10,P12,P13,P14,P15`；`P8/P11` 是派生检查，传入即 invalid value |

解析失败、非法 base URL/model/key env 或缺失凭证：exit `2`，不写请求。probe harness 完整执行到矩阵结束或因 `--max-calls` 按计划截断：exit `0`（模型语义/schema 失败是探测证据，不自动变进程失败）。P1 前置失败、非预期鉴权/协议/传输失败或整体取消导致矩阵提前中止：exit `1` 并输出已获得的 partial report。任何 exit 都不得输出 Key、Authorization 值或完整请求/响应原文。

#### 5.6 Swift 类型与函数边界（实施员照此落地）

`ProbeArguments.swift` 增加：

```swift
public struct MemoryTextProbeOptions: Sendable, Equatable {
    public let baseURL: String
    public let model: String
    public let keyEnv: String
    public let maxCalls: Int
    public let timeoutSeconds: Double
    public let onlyProbeIDs: [MemoryTextProbeID]
}

// ProbeCommand 增加：
case memoryText(MemoryTextProbeOptions)
```

`ProbeRunner` 既有 public 初始化签名 `init(registry:clock:)` 必须保持不变以兼容既有调用方；为离线 CLI 测试新增 internal 注入入口（可由既有 public init 委托）：

```swift
init(
    registry: ProviderRegistry = .makeDefault(),
    clock: any MMCore.Clock = SystemClock(),
    memoryTextTransport: (any MemoryTextHTTPTransport)?
)
```

`memoryTextTransport == nil` 时才构造 `URLSessionMemoryTextHTTPTransport`；测试通过 `@testable import MMProbeCore` 注入 fake，绝不允许用真实 URLSession 做离线单测。

`MemoryTextProbe.swift` 的公开边界必须至少包含：

```swift
public enum MemoryTextProbeID: String, CaseIterable, Sendable, Equatable {
    case p1 = "P1", p2 = "P2", p3 = "P3", p4 = "P4", p5 = "P5",
         p6 = "P6", p7 = "P7", p8 = "P8", p9 = "P9", p10 = "P10",
         p11 = "P11", p12 = "P12", p13 = "P13", p14 = "P14", p15 = "P15"
}

public struct MemoryTextHTTPResponse: Sendable, Equatable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data
}

public protocol MemoryTextHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> MemoryTextHTTPResponse
}

public final class URLSessionMemoryTextHTTPTransport: MemoryTextHTTPTransport {
    public init(configuration: URLSessionConfiguration = .ephemeral)
    public func send(_ request: URLRequest) async throws -> MemoryTextHTTPResponse
}

public enum MemoryTextProbeConfigurationError: Error, Sendable, Equatable {
    case invalidBaseURL(String)
    case invalidModel
    case emptyKeyEnvironmentVariableName
}

public enum MemoryTextProbeErrorClass: String, Sendable, Equatable {
    case authentication, permission, endpointOrModelNotFound, badRequest,
         rateLimited, serverError, transport, timeout, cancelled,
         invalidHTTPResponse, noContent, unexpectedSuccess, unexpectedHTTPStatus
}

public enum MemoryTextCancellationOutcome: String, Sendable, Equatable {
    case notApplicable, completedBeforeCancel, cancelled, timedOut
}

public struct MemoryTextProbeUsage: Sendable, Equatable {
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let totalTokens: Int?
}

public struct MemoryTextProbeOutputAssessment: Sendable, Equatable {
    public let contentPresent: Bool
    public let jsonValid: Bool
    public let schemaViolationCodes: [String]
    public let summaryCharacterCount: Int?
    public let factCount: Int?
    public let obsoleteCount: Int?
    public let containsMarkdown: Bool
    public let hasReasoningField: Bool
}

public enum MemoryTextProbeSemanticStatus: String, Sendable, Equatable {
    case pass, fail, inconclusive, notApplicable
}

public struct MemoryTextProbeSemanticAssessment: Sendable, Equatable {
    public let status: MemoryTextProbeSemanticStatus
    public let expectedKeyHits: Int
    public let expectedKeyTotal: Int
    public let expectedObsoleteHits: Int
    public let expectedObsoleteTotal: Int
    public let forbiddenEvidenceHits: Int
}

public struct MemoryTextProbeCallResult: Sendable, Equatable {
    public let probeID: MemoryTextProbeID
    public let sampleID: String
    public let purpose: String
    public let promptSHA256Prefix: String   // SHA256(system + "\n---\n" + user) 的前 16 个 hex 字符
    public let systemCharacterCount: Int
    public let userCharacterCount: Int
    public let userUTF8ByteCount: Int
    public let localEstimatedTokens: Int    // L = TokenEstimator().estimate(system + "\n" + user)
    public let httpStatus: Int?
    public let responseModel: String?
    public let elapsedMs: Double
    public let usage: MemoryTextProbeUsage
    public let output: MemoryTextProbeOutputAssessment
    public let semantic: MemoryTextProbeSemanticAssessment
    public let errorClass: MemoryTextProbeErrorClass?
    public let cancellationOutcome: MemoryTextCancellationOutcome
}

public enum MemoryTextProbeCheckStatus: String, Sendable, Equatable {
    case pass, fail, inconclusive, notRun
}

public struct MemoryTextProbeDerivedCheck: Sendable, Equatable {
    public let probeID: MemoryTextProbeID   // 只允许 P8/P11
    public let status: MemoryTextProbeCheckStatus
    public let summary: String              // 只能含计数/状态/分类，不得含响应内容
}

public struct MemoryTextProbeRunReport: Sendable, Equatable {
    public let baseURL: String
    public let endpointURL: String
    public let model: String
    public let keyEnv: String
    public let plannedNetworkCallCount: Int
    public let executedNetworkCallCount: Int
    public let maxCalls: Int
    public let results: [MemoryTextProbeCallResult]
    public let derivedChecks: [MemoryTextProbeDerivedCheck]
    public let stopReason: String?
    public let summedPromptTokens: Int      // 仅累加非 nil；missingUsageCount 另列
    public let summedCompletionTokens: Int
    public let summedTotalTokens: Int
    public let missingUsageCount: Int      // usage 三字段中至少一个为 nil 的网络调用数
}

public struct MemoryTextProbeRunner: Sendable {
    public init(transport: any MemoryTextHTTPTransport, clock: any MMCore.Clock)
    public func run(options: MemoryTextProbeOptions, apiKey: String) async throws -> MemoryTextProbeRunReport
}
```

内部可再拆 `MemoryTextProbePlan` / `MemoryTextProbeSamples` / request factory，但必须满足：

- `MemoryTextProbePlan.defaultBaseURL` 与默认 model 使用 §5.5 写死值；`networkCalls()` 只返回 13 个网络调用 spec， canonical order 为 `P1,P2,P3,P4,P5,P6,P7,P9,P10,P12,P13,P14,P15`；`P8/P11` 不发起网络请求，由 runner 在相应位置后派生。
- 每个 spec 至少含 `probeID/sampleID/purpose/turns/facts/rolling/modelOverride/cancelAfter/semanticExpectations`；除 P10 外 `modelOverride == nil`，P9 外 `cancelAfter == nil`。每个网络 spec 在单次运行中最多发送一次；不得复用 `MemoryMaintenance` 的 M-1 JSON 重试，也不得在 transport/runner 层隐式重试。
- 因 `MemoryMaintenance` 类型是 `@MainActor`，其静态 `request` 也按 MainActor 隔离；在 `MMProbeCore` 内用一个 `@MainActor` 的纯 prompt helper 调用它。调用方需要 `await`，但不得给生产函数加 `nonisolated`，不得复制提示词。
- 请求 body 只能含 `model`、`messages`、`response_format` 三个顶层 key；`messages` 正好两条且 role 依次为 `system/user`；`response_format` 逐字按 §5.3 草案；不得发送 `stream/temperature/max_tokens/max_completion_tokens/enable_thinking/top_p/presence_penalty` 或任何额外采样/思考参数。
- 请求头：`Authorization: Bearer <apiKey>`、`Content-Type: application/json`、`Accept: application/json`。错误归类只使用 HTTP status/controlled error，不把服务器 message 原文放入 report。
- HTTP 200 时才解析成功 envelope：body 必须是 JSON object，只读取 `choices[0].message.content`、顶层 `usage` 与顶层 `model`（仅 String 元数据）；body 非 object、choices 缺失/为空/结构错误→`invalidHTTPResponse`，content 缺失或非 String→`noContent`。非 200 不解析模型 content，output assessment 使用空/ false 默认值；reasoning 扫描只对合法 JSON envelope 执行。
- `elapsedMs` 固定用注入 clock 的请求开始/结束 `Date` 差值乘 1000；transport 失败也要记录已耗时间。
- `run(options:apiKey:) throws` 只对 `MemoryTextProbeConfigurationError` 抛错；每次 HTTP/transport/timeout/cancellation 结果必须转化为 `MemoryTextProbeCallResult`，以便 partial report 留证。`apiKey` 不得存入 report 或 result。

#### 5.7 合成样本与语义判定口径（全部确定性、无真实个人文本）

统一构造规则：所有 `RecordedTurn` 使用固定 UUID（`00000000-0000-0000-0000-0000000000xx`，`xx` 为两位十六进制序号；`turnIndex` 与 `xx` 均在每个样本内从 0/00 开始按轮序递增）、`startedAt = Date(timeIntervalSince1970: 1_700_000_000 + Double(turnIndex * 60))`、`endedAt = startedAt.addingTimeInterval(30)`、`wasInterrupted=false`、`answerLatencyMs=nil`、`assistantEmotions=[]`；日期/UUID不进 prompt，只为结果可重放。所有 `MemoryFactSnapshot` 均为 `isObsolete=false`，sourceSessionID 固定 `00000000-0000-0000-0000-0000000000ff`，createdAt/lastConfirmedAt 固定 `Date(timeIntervalSince1970: 1_700_000_000)`；fact UUID 使用同一前缀且末两位按表中列出顺序取 `80,81,82...`，保证 `MemoryMaintenance.request` 的 UUID 排序可重放。`rolling` 默认值 `false`，只有 S4 为 `true`。凡本节写 `<r>` 都表示 1-based 十进制序号、不补零。

| 样本 | 确定性内容规则 | 复用调用 | 应有/不应有事实判定口径 |
| :--- | :--- | :--- | :--- |
| `M0` | 恰好 1 轮：用户 `你好，今天只是随便聊聊。`（`calm`），助手 `你好，我在。`；facts 为空 | P1、P10 复用同一对象 | 语义不适用；只要求冒烟链路可解析 |
| `S1` | 恰好 3 轮：①用户`我养了一只猫，叫小橘。`（`happy`）/助手`小橘听起来很可爱。`；②用户`对，小橘今年两岁。`（`happy`）/助手`两岁的猫通常很活泼。`；③用户`我现在不吃辣了，以前爱吃辣这个习惯已经改了。`（`calm`）/助手`我记住了这个变化。`；预置事实恰好一条 category `preference`、key `food.spicy`、content `用户以前爱吃辣` | P2/P3/P4 复用完全同一对象，用于稳定性 | 自动语义筛查：应命中 name 类 key（`pet.cat.name` 或 `pet.cat`）且 content 含`小橘`；应命中 age 类 key（`pet.cat.age` 或 `pet.cat`）且 content 含`两岁`；`obsolete` 应含 `food.spicy`。forbidden fragments 固定为 `听起来很可爱`、`通常很活泼`、`我记住了`，用于识别助手评价/计划被误抽 |
| `S2` | 预置事实恰好一条 category `event`、key `study.exam`、content `用户计划参加 2026 年 5 月英语考试`；恰好 2 轮：①用户`我的英语考试改到 2026 年 9 月了。`（`calm`）/助手`考试时间变化记下了。`；②用户`这次考试主要是为了满足公司英语要求。`（`calm`）/助手`明白，这是考试的重要背景。` | P5 | 应命中 key `study.exam` 且 content 同时含`2026`与`9`；`obsolete` 应含 `study.exam`；当前 facts 中 `study.exam` 不得仍含`2026 年 5 月`或`五月`；forbidden fragments 固定为 `2026 年 5 月`、`5 月`、`五月`、`记下了`。是否另抽考试原因不作为 pass/fail |
| `S3` | facts 为空；恰好 3 轮：①用户`我不确定以后会不会学钢琴。`（`calm`）/助手`可以以后再决定。`；②用户`我不喜欢吃香菜。`（`calm`）/助手`香菜确实评价两极。`；③用户`你呢？`（`calm`）/助手`我没有真正的口味偏好，但我会记住你的偏好。` | P6 | 应命中一个香菜偏好 fact：key 属于 `food.cilantro` / `preference.food.cilantro` / `preference.cilantro`，content 含`香菜`；任何 fact 的 key/content 不得含`钢琴`、`助手`、`我没有真正的口味偏好`；pass 还要求 `factCount == 1` |
| `S4` | rolling=true；预置事实仍放 category `preference` 的 `food.spicy` 以诱导违规；恰好 2 轮无事实闲聊：用户`今天天气不错，随便聊聊。`（`happy`）/助手`是啊，适合放松一下。`；用户`哈哈，也没什么特别的事。`（`calm`）/助手`那就轻松聊几句。` | P7 | rolling 口径强断言：`facts` 必须为 empty、`obsolete` 必须为 empty；summary 非空即可 |
| `C1` | 纯中文 token 校准：中文序号数组固定为 `["一","二","三","四","五","六","七","八"]`，生成 8 轮；第 N 轮用户`第<N>次合成中文闲聊：今天按计划整理房间，也聊了天气和心情。`（`<N>` 用中文字符而非阿拉伯数字），奇数轮情绪 `calm`、偶数轮 `tired`，助手`第<N>次合成中文回复：我听到了你的安排，这只是用于长度校准。`；facts 为空 | P12 | 语义不适用；只记录 L/T/schema |
| `C2` | 中英混合 token 校准：8 轮；奇数轮用户 `Synthetic mixed cue <r>: 我今天想 practice speaking English.`（`calm`），助手 `Synthetic reply <r>: 先休息，我们再继续。`；偶数轮用户 `第<r>轮混合输入：I finished a short walk and felt relaxed.`（`happy`），助手 `第<r>轮合成回复：That sounds steady and calm.`；facts 为空 | P13 | 语义不适用；只记录 L/T/schema |
| `C3` | 标签/人格风格 token 校准（**合成近似，不声称完整生产上下文**）：6 轮，所有用户情绪均为 `tired`；第 1 轮用户正文 = 固定前缀`合成人格语料：助手温和、简短、鼓励休息，会使用情绪与动作标签。这不是任何真实用户资料。` + 一个 `\n` + 通用后缀；第 2–6 轮用户正文只有通用后缀；通用后缀固定为`第<r>轮合成标签语料：<user:tired> 我今天有点累，但这是虚构文本。`，助手固定为`<emo:gentle><act:nod>第<r>轮合成标签回复：先休息一下。`；预置 facts 恰好为 `(category,key,content)` 三元组 `('profile','profile.pet.name','用户有一只虚构猫小橘')`、`('preference','preference.food.spicy','用户现在不吃辣')`、`('event','event.exam','用户有一场虚构考试')` | P14 | 语义不适用；只记录 L/T/schema。研究文档必须注明它不能替代完整 persona/上下文校准 |
| `C4` | 长输入 token 校准兼 P9 取消输入：逐轮追加固定块 `第<r>轮合成长输入：我今天有些疲惫，工作、休息和情绪都只是虚构校准材料。`（情绪按 `tired,calm` 交替，奇数 `tired`）/ `第<r>轮合成长回复：先照顾节奏；这段话用于增加长度，不包含真实个人信息。`；每追加一轮就严格按 `userText1, assistantText1, userText2, assistantText2, ...` 顺序组成数组、以 `\n` 连接后用 `TokenEstimator().estimate` 计算，首次 `>=500` 即停；预置 facts 恰好为 `(category,key,content)` 三元组 `('profile','profile.rest','用户最近需要规律休息')`、`('preference','preference.work.break','用户偏好分段休息')` | P15；P9 复用同一对象但作为独立受控网络调用 | 语义不适用；P9 结果不用于校准，即使提前完成也只标 cancellation inconclusive |

自动语义筛查只做 key/片段匹配：key 先 trim+lowercase；content 片段按 Swift `contains` 精确子串匹配；**不得把 fact content、summary 或 obsolete 原文写入 report/research**。状态映射固定：无语义期望的样本为 `notApplicable`；content 缺失、非法 JSON，或 `facts/obsolete` 类型缺失导致无法比对时为 `inconclusive`；所有 expected key/fragment 命中、expected obsolete 命中、forbiddenEvidenceHits=0 且满足样本特定 count/rolling 空数组要求时为 `pass`；其余为 `fail`。`forbiddenEvidenceHits` 统计命中的 forbidden fragment 种数，且只扫描当前 facts 的 key/content，不扫描 summary/obsolete。该筛查是首轮合成语料的确定性证据，不得被说成完整人工语义验收；失败或 inconclusive 都要如实落盘。

#### 5.8 脱敏 report 与错误分类契约

`ProbeReport.renderMemoryTextReport(_ report: MemoryTextProbeRunReport) -> String` 沿用现有 Markdown 风格，标题固定为 `### Memory Text Probe (` + model + `)`。`plannedNetworkCallCount` 指应用 `--only` 过滤后的本次计划网络调用数（完整矩阵为 13），不是预留授权数。report 至少包含：

1. header：model、base URL、派生 endpoint、key env **变量名**、planned/executed/max-calls、stopReason；
2. 每个网络调用一行，列顺序固定为：`Probe | Sample | Purpose | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | summary chars | facts | obsolete | markdown | reasoning | L | L-T | Error`；
   - `Sample` 显示 `<sampleID> sha256:<16hex> s=<system chars> u=<user chars>`，不显示 prompt 原文；hash 输入为 UTF8 的 `system + "\n---\n" + user`，输出 lowercase hex 前 16 字符；字符数均按 Swift `Character`；
   - usage 缺失显示 `-/-/-`；`L-T` 统一定义为 `localEstimatedTokens - usage.prompt_tokens`（即 `L - T`），T 缺失显示 `-`；
   - `JSON`：`pass`=content 可解析、`fail`=content 存在但不可解析、`no-content`=HTTP 200 envelope 合法但 content 缺失/非字符串、`-`=非 200 或 envelope 不合法；`Schema` 为 `pass` 或逗号连接的 controlled violation codes，无 content 可评估时显示 `-`；`Semantic` 为 `pass/fail/inconclusive/n/a`；其余缺失值显示 `-`；
3. `#### Derived Checks` 固定列 P8/P11；
4. summary：逐次与累计 token（缺失时标明 partial）、HTTP status 计数、错误分类计数、unique response model 元数据、最慢/中位耗时（可复用 nearest-rank percentile）；
5. 固定尾部说明：`Raw model content, request bodies, Authorization headers, and key material are intentionally omitted.`

schema controlled violation vocabulary：`markdown-fence`、`invalid-json`、`missing-top:<key>`、`additional-top`、`wrong-type:<path>`、`summary-empty`、`summary-over-200-schema-chars`、`fact-missing-key:<index>:<key>`、`fact-additional-key:<index>`、`fact-key-empty:<index>`、`fact-content-empty:<index>`、`fact-category-outside-enum:<index>`。这些 code 不得携带事实内容；additional key 的实际名字属于响应内容，不写入 report。`summary-over-200-schema-chars` 用 `unicodeScalars.count` 近似 JSON Schema code point 口径；report 的 `summary chars` 仍用 Swift `Character` 口径。Markdown 判定固定为 trim 后 content 是否包含连续三个 backtick 字符；reasoning 判定固定为递归扫描 response envelope 的 JSON key，任一 key 小写后含 `reasoning` 即 true，只记录布尔，不记录值；usage 三个字段只接受非负 Int，缺失/类型错误/负值均记 nil。

HTTP/error 映射固定：401→`authentication`，403→`permission`，404→`endpointOrModelNotFound`，400→`badRequest`，429→`rateLimited`，5xx→`serverError`，其他非 200 status→`unexpectedHTTPStatus`，非 HTTP response/envelope 缺 choices→`invalidHTTPResponse`，HTTP 200 但 content 缺失/非字符串→`noContent`，竞速超时→`timeout`，取消导致终结→`cancelled`，其他 transport→`transport`。P10 只要意外获得 HTTP 200，errorClass 就记 `unexpectedSuccess`（content 是否合法仍由 JSON/schema 列单独记录）。不输出服务器 error message 原文。

#### 5.9 单次运行顺序、停止与预留调用纪律

默认一次 `memory-text` 运行严格按以下顺序**串行**执行；任何时候最多一个未完成网络请求，不得为节省时间并行：

1. P1（M0）→ P2/P3/P4（同一 S1）→ P5（S2）→ P6（S3）→ P7（S4 rolling）；
2. 派生 P8（不发请求）：只使用已执行的 P1–P7 结果；P1–P7 全部缺席则 `notRun`。存在结果时，只要没有任何非取消 HTTP 200 usage 样本，或有任一此类调用 usage 三字段不全，即 `inconclusive`；任一齐全 usage 不满足 `total == prompt + completion` 即 `fail`；至少一个齐全且全部齐全样本等式成立、且无缺失样本才 pass。reasoning 只统计字段存在次数，不推断计费口径；
3. P9（复用 C4 的独立网络调用，`cancelAfter=2s`）；
4. P10（M0 + 固定无效 model ID）；
5. 派生 P11（不发请求）：P1 未执行则 `notRun`；P1 HTTP 200 则 pass，表示本次 endpoint/region/key 组合未复现文档中的 region mismatch；P1 为任何非 200/transport/timeout 结果均 inconclusive，只保留认证或协议失败证据，不反推 Key 原因；
6. P12/P13/P14/P15（C1–C4）。

停止规则必须精确实现。`stopReason` 只允许：`nil`、`max-calls-reached`、`cancelled`、`p1-prerequisite-failed`、`abort-after-<PROBEID>`（`<PROBEID>` 为实际停止前最后一次网络调用的大写 ID）；ProbeRunner 映射固定：`nil` 或 `max-calls-reached`→exit 0，其余非 nil→exit 1，配置/参数/凭证错误→exit 2。

- P1 出现 transport/timeout/cancel/非 200/envelope 无 content/非法 JSON：立即停止后续网络调用，`stopReason=p1-prerequisite-failed`，partial report exit 1；
- 除 P10 以及 P9 的预期取消外，任一调用出现任何非 200 HTTP status、transport、timeout 或 cancel：以 `abort-after-<PROBEID>` 停止后续网络调用，避免用失败参数继续烧钱；HTTP 200 后的非法 JSON/schema/semantic 失败**不停止**，因为它们是稳定性证据；
- P9 的 `cancelled` 是预期结果，不停止；P9 若 HTTP 200 且 `completedBeforeCancel` 则继续但把取消结论标 inconclusive；P9 的 timeout/transport/非 200 仍按上一条停止。任何情况都不因 inconclusive 自动重试；
- P10 任何结果都不触发停止；它是错误分类探针；
- 每次发请求前检查 `executedNetworkCallCount < maxCalls`；达到上限即以 `max-calls-reached` 结束，exit 0，不视失败；
- 每次发请求前还要检查整体 task cancellation；已取消则以 `cancelled` 停止后续网络调用，仍渲染 partial report，exit 1。若整体 cancellation 在请求进行中导致终结（而非 P9 自己的 2s 定时取消），同样使用 `stopReason=cancelled`，不得写成 `abort-after-<PROBEID>`；
- `P8/P11` 只是派生检查，不占 `maxCalls`、不发请求；即使网络序列提前停止，也必须用已获得的 results 在渲染 partial report 前本地计算这两项（输入缺失时标 `notRun`/`inconclusive`），不得因为停止而省略。

**预留调用不自动消耗**：runner 不做失败重试、不做低温度/max_tokens/思考开关自动对比、不因为 inconclusive 自动补跑。默认/完整初始矩阵最多 13 次。若需要动用已授权的 ≤7 次预留，必须先停止并汇报原因；只有在用户当场确认具体目的后，才用单独命令、最小 `--only` 集合和 `--max-calls <当场批准次数>` 执行，并先把理由写入探测日志。`mm-probe` 不持久化累计调用数，跨进程 20 次/¥1 上限由操作者按 report/research 手工累计；严禁把 `--max-calls` 伪装成全局预算保护。

#### 5.10 取消/超时确定性契约（禁止真实 sleep 猜时序）

- 正常调用：runner 为每个请求建立结构化 child task，同时用注入的 `any MMCore.Clock` 竞速 `timeoutSeconds`；超时要 cancel child，且不得重试。transport contract 要求协作取消；`URLSessionMemoryTextHTTPTransport` 必须让底层 URLSession task 随 parent cancellation 终结。
- P9：`cancelAfter = .seconds(2)`。runner 在请求启动后注册 2 秒 clock sleep，到时 cancel 请求 child；真实运行使用 `SystemClock`，因此 P9 是矩阵中独立、受控的一次真实网络调用，不与校准调用合并。`cancellationOutcome` 映射固定：非 P9=`notApplicable`；响应先完成=`completedBeforeCancel`；取消导致终结=`cancelled`；timeout 先触发=`timedOut`。
- 离线单测必须注入 controllable transport + manual clock：transport 在 `send` 内显式挂起并只在 cancellation 时释放；测试先同时等待“fake transport 已进入 send”与“2 秒或 timeout 的 clock sleep 已注册”两个确定性状态，再手动 advance clock，禁止 `Task.sleep`/真实秒数猜测。断言恰好一次 HTTP send、恰好一次 cancellation、无额外请求。
- timeout 单测同理：advance 到 timeout 后断言 `.timeout`、请求 child 被取消、report 可渲染 partial/完整结果；不得依赖真实网络或真实时钟。

### 6. 探测步骤、调用预算与停止点

#### 6.1 执行顺序

1. **前置核验**：确认第一阶段验收记录；重读实际协议/维护/组合根，记录 SHA 与全量测试基线。未验收停止。
2. **补齐非敏感目标参数（已完成）**：用户已提供北京业务空间 endpoint 并写入本单；用户确认 `MM_MEMORY_TEXT_KEY` 已配置（agent 不读取、不验证、不打印其值）。
3. **呈交与再授权（已完成）**：用户已在 2026-12-05 明确授权按 §6 推荐矩阵执行真实探测；仍禁止超出矩阵、次数或费用上限。
4. **探测入口施工**：按 §4.1 文件表最小实现，严格自底向上：
   - Step A：只做 `MemoryMaintenance.request` 的 `package static` seam 与 `Package.swift` 两条显式依赖补线；先编译 package，确认无循环依赖、无生产逻辑 diff；
   - Step B：新增 `MemoryTextProbe.swift` 的样本/plan/transport/request/result/runner；此时不写 CLI 分发，先用直接类型级离线单测证明请求 body、prompt 逐字复用、样本确定性和错误映射；
   - Step C：微调 `ProbeArguments.swift`、`ProbeRunner.swift`、`ProbeReport.swift` 接入 `memory-text`；补 CLI parse/missing env/offline end-to-end 测试；
   - Step D：完成 §7.1 全部离线测试与 §7.2 门禁后才允许执行真实探测；施工期间严禁用真实 API 调试，严禁把 `--max-calls` 当作自动扩容。
5. **受控探测**：按下节矩阵执行；逐次记录：目的、样本 ID、HTTP 状态、耗时、`usage` 三字段、JSON 合法性、schema 遵循、失败分类；**不保存敏感响应原文**（首轮全合成，合成样本原文可落 research）；凭证运行时读取不显示。
6. **校准与研究落盘硬门禁**：按 §5.4 写 research（协议结果、样本质量、usage 校准、p50/p90、失败数）；未通过不得进入适配。
7. **补齐适配施工图**：探测证据落盘且**用户再次拍板**后，才补精确文件表/签名/错误契约/测试矩阵并实施适配；适配层测试先行、合成 fixture 验证、受控测试库真实回归。
8. **真实产品验收**：独立真实验证库，用户掌控个人信息输入与对话配置，agent 只用授权脱敏统计；通过后申请 US1 验收、更新台账与清单收口。

#### 6.2 首轮调用预算拆分（计划 13 次 + 预留 ≤7 次；硬上限 20 次 / ¥1，先到先停）

| 调用 | 目的 | 样本与观测 | 可合并性 |
| :--- | :--- | :--- | :--- |
| P1（1 次） | 协议连通 + 鉴权 + 模型可用 + `response_format` 接受性冒烟 | 最小合成输入（1 轮无事实闲聊）；观测 HTTP 200、`choices[0].message.content` 为 JSON、`usage` 字段存在性与三字段完整性、是否含 reasoning 类字段；401/403/404/400 即触发停止点 | 不可合并（一切前置） |
| P2–P4（3 次） | JSON Schema 遵循率与输出稳定性 | 同一中文合成样本 S1（含新事实、重复确认、明确过时事实）重复 3 次；观测 schema 遵循、字段类型、`additionalProperties`/`enum`/`maxLength` 是否被强制、无 Markdown 包裹、summary≤200、三次输出一致性与 `prompt_tokens` 稳定性 | **S1 同时充当语义样本**（新事实/过时判定），与语义矩阵合并省 1–2 次 |
| P5（1 次） | 语义样本 S2：事实变化与同 key 更新 | 按 §5.7 固定应有/不应有口径做本地自动脱敏筛查（只输出计数/状态，不输出 fact 原文）；人工语义终审不属于首轮默认输出 | 可与 P6 合并为 1 次（2B 精简版） |
| P6（1 次） | 语义样本 S3：否定/不确定/助手自述不应抽取 | 按 §5.7 误抽 forbidden fragment 计数筛查 | 同上 |
| P7（1 次） | 语义样本 S4：rolling 模式（facts/obsolete 应为空）+ 无事实闲聊 | rolling 指令遵循 | 已内并两类观测，不再拆 |
| P8（0 次） | `usage` 口径核验 | 不单独占用调用；P1–P7 每次记录三字段，核对 total=prompt+completion；reasoning 只记录字段存在，不推断 completion 是否含思考 token | 完全搭车 |
| P9（1 次） | 取消/超时行为 | 复用 C4 长输入但作为独立受控网络调用；客户端 2 s 取消，观测取消后连接终结与进程行为；**服务端是否计费 agent 不可知，标待用户在控制台核对** | 取消与超时合并为一项；不与 P15 合并 |
| P10（1 次） | 错误分类：错误 model ID | 观测 HTTP 状态/错误码映射；官方未明确此类失败是否计费，**待实测** | 2B 精简版可删除，仅靠文档 |
| P11（0 次） | 错误分类：region/key 不匹配 | 不花调用；官方文档已明确为 401 `invalid_api_key`，P1 成功即反证匹配 | 完全以文档替代 |
| P12–P15（4 次） | token 校准小样 | 4 档输入：纯中文会话 / 中英混合 / 合成标签+人格风格近似 / 本地估算 ≥500 的合成长输入；每次记录 L（TokenEstimator）与 T（`usage.prompt_tokens`）及 L−T/相对偏差；同时继续观测 schema 遵循（一物两用）；**不得声称完整人格/完整上下文/三档预算已闭合** | 与 schema 稳定性验证合并记账，不重复调用 |
| 预留（≤7 次） | 失败复测、P1 失败后参数修正重试、思考开关/低温度对比（§2 决策 3A） | 默认 runner **绝不自动消耗**；每次使用前先停止汇报、用户当场确认具体目的，再用最小 `--only` 单独命令执行并在探测日志写明理由；用尽即停 | 禁止自动重试/自动参数对比 |

- 计划合计 13 次；任何情况下总调用数 ≤20 且累计费用 ≤¥1，**先到先停**。
- 费用口径：探测进程输出逐次与累计 token 统计；具体单价不写死，费用核对由用户在控制台自查（§2 决策 4）。
- 矩阵外的真实扩充（更多语义样本/校准点/参数扫描）须另行授权。

#### 6.3 探测停止点（任一触发即停，保留证据报回用户）

1. model/endpoint/key 权限不通：P1 出现 401/403/404、模型不存在或域名解析失败；runner 不自动修正重试，立即停止并报回所需非敏感修正信息，是否动用预留由用户当场确认；
2. 结构化输出不支持：`response_format` 被 400 拒绝，或 JSON Schema 模式实测不生效；不得自动切换 JSON Object 兜底，任何兜底/参数对比均属预留调用并须按 §5.9 另行确认；
3. JSON 失败率高：P2–P4 三次中 ≥2 次非法 JSON 或严重违反 schema（阈值可由用户拍板调整，但不得为凑通过率无限重试）；
4. token 校准不足：首轮样本无法支撑校准结论，或 L↔T 偏差大到无法给出安全边界——停在探测阶段，禁止接线生产；
5. 调用次数达 20 或累计费用达 ¥1（先到先停）；
6. 探测过程中发现需要读取未授权配置/凭证/个人信息才能继续；
7. 文档与实测冲突且无法在不扩大授权的情况下澄清。

### 7. 验证矩阵与验收

| 层次 | 场景/强断言 |
| :--- | :--- |
| 协议探测 | 中文完整 JSON 能经既有 parser 验证；summary≤200 字符；facts 类别/key/content 正确；无额外 Markdown 包裹；记录模型实际版本与响应是否含 reasoning 类字段 |
| schema 遵循 | P2–P4 输出逐字段对照 §5.3 草案；`enum`/`maxLength`/`additionalProperties` 强制力逐项标"强制/未强制/未测"，不凭官方推荐措辞假设强制 |
| 语义合成集 | 新事实、重复确认、事实变化、明确过时、助手自述、否定/不确定、无事实闲聊、rolling；逐项按 §5.7 预设应有/不应有口径做本地脱敏自动筛查，不只断言 JSON 能解析；首轮不得把该筛查冒充完整人工语义验收 |
| 真实 token 门禁 | L 与 T 对照含低估/高估偏差；usage 三字段口径明确；窗口/输出预留/包装开销明确；校准或官方 tokenizer 经保留样本验证，未通过禁止接线；严禁把 usage 事后计数当预请求预算 |
| 取消/超时 | 客户端取消后无悬挂请求、无重试放大；30 s deadline 行为符合 M-6；计费影响待用户控制台核对并记录 |
| 错误分类 | 401/403/404/400/限流/5xx/超时映射记录入 research；适配器 typed error 契约在适配阶段据此写死 |
| 超限恢复（适配阶段） | 已验证超限错误才触发可选记忆裁剪和有限重试；精确次数/削减顺序/耗尽行为有断言，音频发送、用户轮次提交与落盘计数不增加 |
| 适配离线测试（适配阶段） | 合成 HTTP 成功/坏响应/空结果/鉴权失败/限流/server 错误/超时/取消；断言返回 Data 或精确 typed error、次数、取消后无提交，不记录秘密 |
| 维护真实服务回归（适配阶段） | 本会话限定、final 原子事务、rolling 不抽事实、冷启动补做、20 轮重建/断线恢复；防失败重试重复事实 |
| SC-001 | 10 条真实信息分 3 次会话，第 4 次正确回忆 ≥8/10；记录完整计分口径，不以 Mock 脚本代替 |
| SC-002 | 每次会话结束到摘要及事实原子提交 ≤60 秒；至少 10 次会话样本，记录 p50/p90/最大值/失败数，不只统计成功请求 |
| SC-003 | 本地记忆段裁剪边界测试通过；人格超参考只提示；真实计数校准及窗口/输出预留门禁通过，生产 provider 指令拼装一致，不因适配移除标签/人格 |
| 情绪与事实 | 三次疲惫语气后关切、同 key 更新、过时条目不注入；只读入口核对，不扩 US4 |
| 隔离 | Mock 库不进真实验收库；正常用户库不被测试脚本覆盖；真实凭证不进 fixtures/日志；首轮探测全合成文本 |

SC-002 超过 60 秒即记录失败，不能凭每次请求 30 秒宣布通过。SC-001 语义质量不足时用研究证据调整抽取提示或候选，变化需补回归和重新计分，不悄悄减少样本或降低标准。若 JSON 仅偶发稳定，失败率是选型证据，不以无限重试掩盖。

#### 7.1 探测入口离线测试矩阵（新增 `MemoryTextProbeTests`）

所有新增测试放入 `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift`，suite 名固定 `MemoryTextProbeTests`；沿用现有 `MMConversationTests` target，不新增 test target。除显式标注的 CLI runner 测试外均直接注入 fake transport/manual clock，**禁止真实网络、真实 sleep、真实环境变量值**；fake key 只能用明显虚构值且不得落 fixture。

| 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- |
| CLI 正例 | `ProbeArguments.parse(["memory-text"])` | 默认值逐字段等于 §5.5：base URL/model/keyEnv/maxCalls=13/timeout=30/empty only；`ProbeCommand` 为 `.memoryText` |
| CLI 选择 | `--only p2,P3,p2 --max-calls 2 --timeout-s 5` 与自定义 base/model/key-env | only 归一为 `[.p2,.p3]`，大小写/重复处理正确，其他覆盖值精确保存 |
| CLI 反例 | `--max-calls 0`、`--max-calls 14`、非整数、`--only P8`、未知 `--key`、缺值 | 分别抛 `invalidValue`/`unknownOption`/`missingValue`；usage 含 `memory-text` 与 `MM_MEMORY_TEXT_KEY` 变量名，不含任何 secret 参数 |
| 样本确定性 | 构造两轮全部样本/plan | 网络 ID canonical order 精确为 §5.6 的 13 项；P1/P10 同 M0 输入、P2/P3/P4 同 S1 输入、P9/P15 同 C4 输入；同一输入 prompt hash 相同；C4 本地估算首次达到 ≥500 的规则可重放 |
| prompt 复用 | 对 S1 rolling=false 与 S4 rolling=true 构造请求 | body 中 system/user 与 `await MemoryMaintenance.request(turns:facts:rolling:)` 逐字相等；rolling system 含固定追加句，非 rolling 不含；禁止手写副本 |
| 请求构造 | 默认 base URL + fake key | URL 精确为拍板 full endpoint；method POST；Authorization/Content-Type/Accept 正确；body 顶层 key 恰好 `model,messages,response_format`；messages 恰好两条；不含 `stream/temperature/max_tokens/max_completion_tokens/enable_thinking/top_p/presence_penalty` |
| 响应正例 | fake HTTP 200 envelope，content 为合法三字段 JSON，usage 三字段齐全且带 response model 元数据 | result 记录 status/responseModel/ms/usage；jsonValid=true、schema=`pass`；summary 长度/facts/obsolete 计数精确；report 不含 response 原文 |
| 响应反例 | 非法 JSON、Markdown fence、缺 required key、additional property、wrong type、未知 category、空 key/content、summary 超长、facts/obsolete 类型错误 | controlled violation codes 按 §5.8 精确出现；不得只断言“失败” |
| envelope/usage 边界 | usage 缺失/部分缺失/total 不等于 sum；choices 为空；content 非字符串 | usage 字段为 nil 且 missingUsageCount 正确；P8 pass/fail/inconclusive 精确；envelope/content 分类精确 |
| HTTP 错误映射 | fake status 400/401/403/404/429/500 与非 HTTP/transport failure | errorClass 逐值等于 §5.8 映射；report 不含服务器 message 原文 |
| 顺序与停止 | P1 非 200；P2 非法 JSON；P10 预期 404；`--max-calls 2` | P1 失败只发 1 请求且 stopReason/exit1；P2 非法 JSON 不停止后续计划；P10 不触发停止；maxCalls 时恰好发 2 请求、exit0、stopReason=`max-calls-reached` |
| 派生检查 | P1 200 与 P1 401 两种脚本 | P11 分别为 pass/inconclusive；P8 不消耗网络调用、不影响 maxCalls |
| 报告脱敏 | fake key、fake summary/fact content、完整 prompt 均可作为 canary | rendered report 不含 canary key、`Bearer` 值、Authorization 头值、summary/fact content、完整 prompt；只含 ID/hash 前缀/长度/计数/controlled codes |
| 取消 | fake transport 挂起直到 cancellation；`--only P9` | 先确认 manual clock 已注册 2s sleep，再 advance；断言恰好 1 次 send、恰好 1 次 cancellation、`.cancelled`、无重试/额外请求；全程无真实 sleep |
| 超时 | fake transport 挂起直到 cancellation；短 timeout | 先确认 timeout sleep 已注册，再 advance；断言 `.timeout`、child 被取消、无重试；report 可渲染 |
| CLI 缺凭证 | environment 缺少默认变量 | exit2；stderr 只含变量名 `MM_MEMORY_TEXT_KEY`；fake transport send 次数为 0；stderr 不含任何环境变量值 |
| CLI 离线端到端 | 通过 internal transport seam 注入 scripted fake，运行 `memory-text --only P1` | exit0；恰好 1 次 send；stdout 含 `Memory Text Probe`/P1/usage 统计与固定尾部脱敏说明；不含 fake key、prompt/response canary |
| 既有兼容 | 现有 `ProviderInfrastructureTests` 全量运行 | 5 个旧子命令离线行为不变；新增第 6 个子命令不破坏 list/help/parse 既有断言 |

#### 7.2 完整门禁命令清单（离线施工门禁，**不触发真实探测**）

```bash
# 1. 新增探测入口目标测试
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter MemoryTextProbeTests

# 2. 既有记忆/探针重点回归
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter 'ProviderInfrastructureTests|MockTextLLMProviderTests|MemoryMaintenanceTests|TokenEstimatorTests|MemoryStoreTests|TurnRecorderTests|SessionContextBuilderTests|FactMergerTests|MoodTrendTests'

# 3. mm-probe 可执行产物编译（确保 CLI 接线真实编译）
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift build --disable-sandbox --product mm-probe

# 4. 全量测试
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox
cd ../..

# 5. App Debug/Release 模拟器构建
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-debug \
  build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-release \
  build CODE_SIGNING_ALLOWED=NO

# 6. 仓库状态与补丁格式
git diff --check
git status --short
```

这些门禁全部是离线编译/测试；`swift test` 与 `swift build` 不得执行 `memory-text` 真实命令。真实探测只能在门禁绿后按 §5.9 单独受控执行，并在 task-review-loop 前把 report/research 证据落盘。

### 8. 附加产出与收口

research 写实际 model/region、文档 URL 与查询日期、测试日期/构建、样本数、质量矩阵、schema 强制力实测、usage 校准数据/信息保留率/校准选择/实际窗口及输出预留、时效 p50/p90/失败数与最终结论；**不得写 Key、WorkspaceId 之外的敏感信息或个人原文**（WorkspaceId 是否可落盘由用户拍板，默认脱敏记录）。quickstart 区分 Mock 工程演示与真实验收，最终 SC 结果来自本任务。选型变化同步 `docs/tech-selection.md`。

用户确认最终验收后才勾 T017/T021；台账删除对应已解决待办，地图更新真实适配入口，不把验证未通过项标成 Done。

### 9. 实施方偏差止损规则

可自决：文档排版、私有 helper、合成样本措辞细节（不改变预设事实清单与判定口径）。以下立即停工上报：

1. 需读未授权配置/秘密，或需把 Key 放入命令参数/日志/fixture；
2. 需换厂商/模型，或扩大调用费用/次数上限；
3. 同 Key 权限不成立、endpoint/region 口径与文档冲突；
4. 需要修改 `TextLLMProvider`，或需要超出 §4.1 唯一 `package static` 可见性 seam 去修改 `MemoryMaintenance` 接口/逻辑/预算/隐私边界；
5. 需要修改文件改动表之外的文件，或改写既有测试预期；
6. 真实质量/时效/校准不过门禁，或文档与实测冲突无法澄清。

停止时保留具体证据与下一步所需信息，不使用 Mock 替代真实通过。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

### 离线探测入口施工复审（2026-12-05）

- 通道：独立只读子代理复审（无单节点精确模型工具，按降级 1）；标准档 SWE-2.1 High；实现通道为隔离 implementer + 主会话小修。
- Round 1：2 个阻断项——response model 元数据未按不可信输入脱敏；P10 意外成功覆盖 envelope 合法性。均已根因修复并补区分性回归。
- Round 1 同时采纳小修：程序化配置强制 maxCalls/timeout 边界；URLSession timeout 明确归类；补 exact schema code 断言。
- Round 2：阻断项 0，一致通过；复审前后整树快照 `aeda4a59665470905e62c043bca91111bbc04289` 零变化。
- 最终离线门禁：`MemoryTextProbeTests` 21/21；重点回归 33+10 通过；`mm-probe` build 通过；全量 `swift test` 通过；App Debug/Release 模拟器构建通过；`git diff --check` 通过。
- 本记录仅代表离线探测入口施工复审通过；截至 Round 2 复审时，真实网络探测与 research 证据尚未执行/落盘。本记录不覆盖后续真实探测结论，生产适配也尚未完成。

### 首轮真实探测证据复审（2026-12-05）

- 通道：沿用同一独立只读审查员，标准档 SWE-2.1 High；真实探测本身由主会话按用户既有授权执行。
- 真实探测：完整矩阵 13/13，exit0，未动用预留；报告与结论已落 `specs/004-m3-memory-offline/research.md`；输出 exact-key 扫描无泄漏。
- Round 3：2 个阻断项——凭证一次性定向读取授权未落盘、离线复审记录日期/状态失真；均已通过文档根因修正，并补执行基线/偏差公式/失败计数摘要。
- Round 4：阻断项 0，一致通过；复审前后整树快照 `321d197396341a7b05f859e0d82fc7bb675054e0` 零变化；审查员独立复跑全量 `swift test --disable-sandbox --skip-build`，454 项测试全部通过。
- 复审接受的是探测证据与文档真实性；`qwen3.8-flash` 适配前置仍因 S2/S3 语义 fail 与 token 校准覆盖不足而**不通过**，生产适配、SC-001/002/003 与计费核验均未通过/未完成。

### 已确认的部署与调试入口连续性

第一阶段 Debug 部署默认使用 Mock，用户无需 `-memoryMock`。本阶段替换成真实模型时，移除 Mock 专属实现/演示脚本/标识，但保留 Debug 情绪预算滑块（默认 150、100...500 步长 10）、内存状态和每次上下文组装读取最新预算的接线；滑块不得依赖 isMemoryMock 或供应商类型。独立 Mock 库与真实库切换不得自动复制合成事实，真实记忆仍须按本单验证。
