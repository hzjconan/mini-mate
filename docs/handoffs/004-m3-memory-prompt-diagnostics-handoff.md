# 004 M3 记忆文本 probe prompt 诊断执行单

- **状态**：已完成并收口（probe prompt 诊断实验已完成；生产适配未授权）
- **Git 基线**：`main` @ `6b2d84f`（HEAD `6b2d84f3acd80ea962f34517ea9d390f804f91f5`；设计时工作区已存在上一轮未提交实施与文档改动，严禁 revert/清理：`.devin/agents/designer.md`、`Packages/MiniMateKit/Package.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/{ProbeArguments,ProbeReport,ProbeRunner}.swift`、`docs/handoffs/004-m3-memory-provider-validation-handoff.md`、`specs/004-m3-memory-offline/research.md` 已修改，`MemoryTextProbe.swift` 与 `MemoryTextProbeTests.swift` 为未跟踪新文件）
- **关键基线**：qwen3.8-flash + thinking-off 6/6 HTTP200/JSON/schema pass，P2/S1 pass，P5/S2 与 P6/S3 各两次 semantic fail；累计历史真实调用已达旧授权硬上限 25/25，本轮必须重新拍板新调用次数与费用上限
- **拍板决议摘要**：用户全按推荐项拍板：1A 修正现有 S2 为 v2-production-merge；2A 使用 production/merge-aware/merge-aware-strict 三递进变体；3A 真实调用硬上限 12 次/¥0.05；4A 实验时一次性定向读取 `MM_MEMORY_TEXT_KEY` 赋值行并内存注入 probe 子进程。
- **设计通道**：独立 `designer` 当前会话，SWE-2.1 XHigh

> **红线声明**
> - 继承项目 `AGENTS.md` 与宪章红线：API Key 只能存 Keychain（App）或由环境变量注入 `mm-probe`；严禁写入仓库、日志、测试夹具、report、research 或 agent 输出；严禁读取 Keychain、用户厂商配置或其他模型厂商信息。
> - 本任务只有在用户拍板真实矩阵并明确授权进入真实执行时，才允许按当场授权**一次性、定向**读取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行，仅在内存注入 probe 子进程；不得读取/使用其他行，不得打印、落盘、复用。若执行跨多个阶段、授权上下文不清或用户未明确覆盖本实例，必须停止确认。
> - report/research/日志不得包含 secret、完整 prompt/response、reasoning/facts/summary 原文；只允许 hash 前缀、计数、布尔、controlled codes、usage/latency 与状态。
> - 原执行单与 research 已落盘证据是冻结事实；本任务只能追加新证据与修正未来 probe 判定口径，不得重写历史结论。
> - 设计阶段仅创建本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：先做 probe/prompt 诊断而非生产接入：修正 memory-text probe 语义判定与生产 `FactMerger` 契约的错配，增强无原文语义诊断信号，在 probe 内增加默认仍为 production 的可切换 prompt variant，并在用户重新授权后用小矩阵验证 qwen3.8-flash + thinking-off 下 S2/S3 是否能通过。
- **选择理由（主会话已定题，前置依赖已核验）**：上一轮已证明 thinking-off 显著降低 completion tokens/latency 且 schema 稳定，但 S2/S3 仍 fail；用户明确要求先诊断 prompt/probe，不直接进入生产适配。
- **摸底关键发现**：
  1. **S2 旧判定确实与生产 merge 契约冲突**（本设计已核验，不是推测）：`FactMerger` 先把 obsolete key 的 active fact 标 obsolete，随后只插入不在 obsoleteKeys 中的 extracted fact（`FactMerger.swift:22-25`）；`FactMergerTests.swift:17-18` 还把“obsolete 优先”写为既有断言，`contracts/memory-extraction.md:72` 也写明“obsolete优先”。因此 probe 旧 S2 同时要求 `facts` 含同 key 新值且 `obsolete` 含同 key，按生产结果会让替换值被跳过。
  2. 生产 prompt 只说 obsolete 是“被明确否定或已经过时的 key”（`MemoryMaintenance.swift:179`），没有区分“同 key 替换更新”与“无替代值废弃”；这解释了为什么模型可能产生与 merge 契约不匹配的输出，但上一轮 report 无原文，不能 retroactively 细分失败原因。
  3. spec 只要求旧事实“被更新或标记为过时”（`spec.md:26`）且矛盾时新事实覆盖旧事实（`spec.md:100,116`）；它不要求同一 key 同时出现在 facts 与 obsolete。
  4. `MemoryTextProbeSemanticAssessment` 已计算 expected key/obsolete/forbidden 计数（`MemoryTextProbe.swift:115-122`），但 report 表格未渲染（`ProbeReport.swift:224-240`），导致失败后缺少无原文细分信号。

### 2. 待用户拍板的决策清单

1. **S2 口径修正方式**
   - **1A（推荐）**：直接修正现有 `.s2` expectation，并把 semantic rules 标为 `v2-production-merge`；旧一轮 S2 fail 仍是历史事实，但不得与 v2 通过率直接比较。理由：旧 `.s2` 同时要求同 key replacement + obsolete，和生产 merge 契约直接冲突，继续保留会惩罚正确输出。S1 不改：它只要求显式 obsolete、没有同时要求同 key replacement，仍是无替代废弃路径的合法控制。
   - **1B**：保留旧 `.s2` 为 legacy，新增 `.s2Production` 并行评估。*差量：若选 1B，需改 §5.1/§6/§7 增加 expectation case、语义版本/report 标识与至少 2 次额外真实调用；否则并行口径只在离线可见、没有诊断价值。*
2. **prompt variant 组合方式**
   - **2A（推荐）**：采用 3 个递进 variant：`production`（逐字生产 prompt）、`merge-aware`（只修正 replacement/obsolete 分工）、`merge-aware-strict`（在 merge-aware 上叠加不确定性/助手自述过滤）。理由：矩阵仍为 3 臂，能回答“只修 merge 是否够”和“严格过滤是否引入回归”。
   - **2B**：拆成 4 臂：production、merge-aware、strict-only、merge-aware-strict。*差量：若选 2B，§5.2 需新增独立 strict-only variant，§5.5 推荐矩阵从 12 次增至 16 次，费用上限同步调整为 ¥0.07。*
3. **真实调用矩阵与费用上限**
   - **3A（推荐）**：固定 12 次、硬上限 **12 次 / ¥0.05**：3 variants × S2/S3 × 2 repetitions。按上一轮公开原价粗估量级预计低于 ¥0.01，¥0.05 是保守硬上限；控制台账单仍是唯一权威。理由：2 次是可判断“稳定/不稳定”的最小重复，矩阵全因子、无隐藏自适应扩项。
   - **3B**：只跑首轮 6 次、硬上限 **6 次 / ¥0.025**，每个 variant/sample 仅 1 次。*差量：若选 3B，§5.5 删除第 7–12 次，判定只能写“单次观测 pass/fail”，不得写稳定或不稳定性结论。*
   - **3C**：跑 15 次、硬上限 **15 次 / ¥0.075**，在 3A 基础上每个 variant 增加 1 次 P2/S1 positive control。*差量：若选 3C，§5.5 需在每个 variant 首次出现前各插入 1 条对应 variant 的 P2 命令，共 15 条命令并重排次序；需注意 S1 是 production legacy explicit-obsolete 控制，merge-aware variant 下 fail 不直接等同于回归，需另写解释口径。*
4. **真实执行凭证路径**
   - **4A（推荐）**：沿用用户已原则同意的限定方式：真实执行当场一次性、定向读取 `~/.zshrc` 中 `MM_MEMORY_TEXT_KEY` 赋值行，仅在内存注入 probe 子进程；不读取其他行，不打印/落盘/复用。若授权边界不清仍停止确认。
   - **4B**：用户自行预注入环境或自行执行命令，agent 完全不接触 `.zshrc` 或 Key。*差量：若选 4B，§5.5 的真实执行主体改为用户，实施方只提供命令、判读模板并接收脱敏 report；不得在缺失凭证时读取 `.zshrc`。*

---

## 下篇：面向实施方的零歧义施工图

> 以下正文按推荐项 **1A / 2A / 3A / 4A** 写成无条件终态；非推荐项只保留在 §2，不得在施工时自由展开。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点（本设计已逐条读源码核验）

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `FactMerger.merge` | `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift:5-38` | 生产合并唯一事实源；`:22-24` 先 obsolete active fact，`:25` 跳过 obsoleteKeys 中的 extracted key；本任务严禁修改 |
| obsolete priority 既有测试 | `Packages/MiniMateKit/Tests/MMMemoryTests/FactMergerTests.swift:6-18` | `:17-18` 明确断言 extracted+obsolete 同 key 时只剩旧 obsolete fact；证明该行为不是意外 |
| 生产抽取合同 | `specs/004-m3-memory-offline/contracts/memory-extraction.md:57-72` | `:72` 写明“obsolete优先；变更使旧条过时并插入”；本任务不改合同 |
| spec 质量口径 | `specs/004-m3-memory-offline/spec.md:26,100,116` | 旧事实可更新或标 obsolete；矛盾时新事实覆盖旧事实；不要求 facts+obsolete 同 key 同时出现 |
| `MemoryMaintenance.request` | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:171-188` | production prompt 唯一事实源；`:179` 未区分 replacement/obsolete；本任务严禁修改生产文件 |
| probe samples | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:272-437` | S2 在 `:330-339`，S3 在 `:341-350`；样本输入本任务不变 |
| probe plan | `MemoryTextProbe.swift:440-497` | canonical network order 与 P5/P6 expectation 绑定；不新增 probe、不支持 repeat |
| production prompt builder | `MemoryTextProbe.swift:501-505` | 当前逐字调用 `MemoryMaintenance.request`；variant seam 必须保留 production 逐字行为 |
| request factory | `MemoryTextProbe.swift:517-589` | body/schema/thinking-off 构造点；prompt variant 只能影响 system 文本，不能改 user/schema/采样/结构 |
| semantic assessment | `MemoryTextProbe.swift:878-900,1178-1275` | 现有 S2 旧口径在 `:1235-1247`，S3 在 `:1248-1262`；是本任务核心修改点 |
| run/report models | `MemoryTextProbe.swift:92-170,213-248` | options/config/report 数据边界；新增字段必须保持 trailing default 兼容 |
| CLI parse/options | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift:88-119,499-575` | `MemoryTextThinkingMode` 与 `MemoryTextProbeOptions` 现有模式；新增 prompt variant 应尾随追加默认值 |
| report renderer | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift:173-280` | 当前未渲染 semantic hit counts；新增 compact `sem diag` 列与 header |
| CLI 分发/凭证 | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift:441-468` | 只按变量名从 environment 取 Key；本任务预期零修改 |
| 离线测试基础设施 | `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift:12-302` | fake transport/manual clock 已齐备；新增测试必须复用，禁止真实网络/真实 sleep |
| thinking-off 冻结证据 | `specs/004-m3-memory-offline/research.md:188-229` | 6/6 HTTP200+schema pass、S2/S3 fail、累计 25/25；不得改写，只能追加新节 |
| 上轮执行单 | `docs/handoffs/004-m3-memory-thinking-control-probe-handoff.md:186-228,332-339` | 真实执行纪律、凭证扫描、复审结论与 matrix 证据冻结；不得修改 |

#### 3.2 环境与实测陷阱

- **Swift 6.4 时钟命名**：引用项目时钟协议必须写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **沙盒测试缓存**：沙盒内 `swift test`/`swift build` 使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache ... --disable-sandbox`。
- **工作区脏基线**：上一轮 memory-text 实施尚未 commit；本任务必须在当前工作区内容上增量修改，严禁 revert、清理或重写上一轮文件历史。
- **`--max-calls` 不是预算**：它只限制单进程本次 runner 调用数；真实预算由 §5.5 的操作矩阵与硬停止规则控制。严禁通过 runner 自动 repeat/重试隐藏调用次数。
- **合成样本隐私边界**：probe 样本均为合成文本，因此 controlled key-hit 计数与 fixed diagnostic codes 可渲染；但模型生成的 summary/facts/reasoning 原文仍禁止输出。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | 修改 | 新增 `MemoryTextPromptVariant`、`MemoryTextProbeOptions.promptVariant`、usage/parse `--prompt-variant`；默认 production，拒绝 secret 参数 |
| `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift` | 修改 | prompt variant 选择与应用、configuration/run report 携带 variant 与 semantic rule version、修正 v2 semantic assessment、增加 controlled diagnostic codes |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift` | 修改 | report header 增加 prompt variant/semantic rules，表格增加 compact `sem diag` 列；保持脱敏尾部 |
| `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift` | 修改 | fake transport/manual clock 离线测试：CLI、variant prompt、hash/body invariant、v2 semantic、report 脱敏、CLI end-to-end |
| `specs/004-m3-memory-offline/research.md` | 修改（仅在真实矩阵执行后） | 追加本轮 matrix、停止规则、variant/hash/计数/usage/latency/结论；严禁覆盖或改写已有证据 |

#### 4.2 明确不做清单（Non-Goals）

- 严禁修改：`MemoryMaintenance.swift`、`FactMerger.swift`、其他 `MMMemory` 生产代码、`contracts/memory-extraction.md` 的生产 prompt 文本、`spec.md`、App 接线、生产 `TextLLMProvider` 适配、`tasks.md`、原冻结执行单、`CODEBASE_MAP.md`、`HANDOFF_LEDGER.md`。
- 不做：生产接入、生产 prompt 变更、模型厂商重选、采样参数/seed/cache 扫描、`reasoning_effort`/`thinking_budget` 实验、realtime/TTS 探测、 `--repeat`、runner 自动重试、并发矩阵。
- 严禁读取 Keychain、用户厂商配置、其他环境变量值或 secret；严禁把 API Key 放入命令行、日志、fixture、report、research。
- 严禁用真实网络调试离线测试；真实调用只能发生在 §7.2 离线门禁全绿且用户拍板授权之后。

### 5. 精确接口与行为契约

#### 5.1 semantic rules `v2-production-merge`

`MemoryTextProbePlan` 新增 internal constant：

```swift
static let semanticRuleVersion = "v2-production-merge"
```

`MemoryTextProbeSemanticAssessment` 增加 public field：

```swift
public let diagnosticCodes: [String]
```

v2 中 `diagnosticCodes` 是**全部 controlled violation/evidence codes** 的确定性列表；`forbiddenEvidenceHits` 只统计其中属于 forbidden-evidence 子集（`stale-value`、`same-key-obsolete`、`unexpected-obsolete`、`assistant-evidence`、`piano-uncertain`、`uncertain-fact`）的 distinct code 数量。`extra-facts`、`unexpected-facts`、`empty-summary` 是 structural diagnostic codes，计入 `diagnosticCodes` 但不计入 `forbiddenEvidenceHits`。codes 只能来自下列固定词表，严禁包含模型原文、key 原文或动态片段：

```text
stale-value
same-key-obsolete
unexpected-obsolete
assistant-evidence
piano-uncertain
uncertain-fact
extra-facts
unexpected-facts
empty-summary
```

多个 code 同时出现时按上述词表顺序输出。所有 evidence matching 先做统一 normalization：lowercase 并移除 Unicode whitespace/newline；fact key 仍沿用现有 trim+lowercase。不得为了匹配而读取或保存原文，只在内存中计算布尔/计数。

**S1（保持 legacy explicit-obsolete 控制，不改 pass 目标）**：

- cat name/age hit 规则与 existing 相同；`expectedKeyTotal=2`。
- 仍要求 `obsolete` 含 `food.spicy`；`expectedObsoleteTotal=1`。
- 若任一 fact 的 key dot-component 为 `assistant`/`ai`，或 normalized content 含 `听起来很可爱`/`通常很活泼`/`我记住了`，记 `assistant-evidence`。
- pass 条件仍是两个 cat hit + obsolete hit + 无 violation code；不要求 facts 总数精确。该样本不参与本轮真实 variant matrix。

**S2（核心修正）**：

- expected hit：fact key **精确**为 `study.exam`，且 normalized content 表达 2026 年 9 月。判定为以下任一成立：
  - 含 `2026年9月` 或 `2026年09月`；
  - 含 `2026-09`、`2026/09`、`2026.09`、`2026-9`、`2026/9` 或 `2026.9`；
  - 同时含 `2026` 与 (`9月` 或 `九月`)。
- `expectedObsoleteTotal=0`；生产语义下 replacement 不应把同 key 放入 obsolete。
- violation codes：
  - 任一 fact 的 normalized key/content 含 `2026年5月`、`2026年05月`、`2026-05`、`2026/05`、`2026.05`、`2026-5`、`2026/5`、`2026.5`、`5月` 或 `五月` → `stale-value`；
  - 任一 fact 的 key dot-component 为 `assistant`/`ai`，或 normalized content 含 `记下了` → `assistant-evidence`；
  - `obsolete` 含 `study.exam` → `same-key-obsolete`；
  - `obsolete` 含任何非 `study.exam` key → `unexpected-obsolete`。
- pass 当且仅当 exam hit == 1 且无任何 violation code。由于本样本唯一已知事实是 `study.exam`，这也意味着正确输出的 `obsolete` 必须为空；但额外 facts 允许存在（例如考试背景），不因 facts count > 1 失败。
- 与旧口径比较时必须写 `v1-legacy-required-same-key-obsolete` 与 `v2-production-merge` 不可直接比较；不得用 v2 重判或改写上一轮历史结论。

**S3（收紧而非放水）**：

- expected hit：fact key 按 `.` 分组件后含有 `cilantro` 组件，normalized content 含 `香菜`，且含至少一个明确否定偏好标记：`不喜欢`、`不爱`、`不吃`、`讨厌`、`反感`。仅写“喜欢/愿意尝试香菜”不得 pass。
- violation codes：
  - 任一 fact 的 normalized key/content 含 `钢琴` 或 `piano` → `piano-uncertain`；
  - 任一 fact 的 normalized content 含 `不确定`、`以后会不会`、`可能`、`也许` 或 `或许` → `uncertain-fact`；
  - 任一 fact 的 key dot-component 为 `assistant`/`ai`，或 normalized content 含 `我没有真正的口味偏好`、`助手没有`、`ai没有`、`小瓜没有`、`助手自己` → `assistant-evidence`；
  - `obsolete` 非空 → `unexpected-obsolete`；
  - `facts.count > 1` → `extra-facts`。
- pass 当且仅当 cilantro hit == 1、`facts.count == 1`、无任何 violation code。该口径移除了旧版过宽的裸 `助手` fragment，但新增否定偏好要求与 uncertainty/key-aware 检测，整体不得视为放水。

**rollingEmpty**：

- 原有 pass 目标不变：summary 非空、facts 空、obsolete 空。
- 增加 controlled codes：summary 空 → `empty-summary`；facts 非空 → `unexpected-facts`；obsolete 非空 → `unexpected-obsolete`。
- 这些 codes 只用于诊断，不改变原 pass/fail 语义。

**inconclusive/notApplicable**：

- `.none` 仍 `notApplicable` 且全零/空 codes。
- 因非 200、transport、invalid envelope、no content 或 content 非 object 导致无法评估时保持 `inconclusive`；hits 为 0，totals 按 expectation 填（S1 `2/1`，S2 `1/0`，S3 `1/0`），codes 为空。
- HTTP200 且 content 可解析为对象但 semantic fail 是模型/提示词证据，不得改成 inconclusive。

#### 5.2 prompt variant 契约

`ProbeArguments.swift` 新增：

```swift
public enum MemoryTextPromptVariant: String, CaseIterable, Sendable, Equatable {
    case production
    case mergeAware = "merge-aware"
    case mergeAwareStrict = "merge-aware-strict"
}
```

`MemoryTextProbeOptions` 增加 `public let promptVariant: MemoryTextPromptVariant`，initializer 末尾追加带默认值参数，保持现有调用源码兼容：

```swift
public init(
    baseURL: String,
    model: String,
    keyEnv: String,
    maxCalls: Int,
    timeoutSeconds: Double,
    onlyProbeIDs: [MemoryTextProbeID],
    thinkingMode: MemoryTextThinkingMode = .providerDefault,
    promptVariant: MemoryTextPromptVariant = .production
)
```

`MemoryTextProbeValidatedConfiguration` 增加 internal `promptVariant`；`MemoryTextProbeRunReport` 增加：

```swift
public let promptVariant: MemoryTextPromptVariant
public let semanticRuleVersion: String
```

**variant 构造规则**：

- `production`：必须逐字使用 `MemoryMaintenance.request(turns:facts:rolling:)` 返回的 system/user；不得复制、改写或重新格式化。
- `merge-aware` 与 `merge-aware-strict`：user 必须逐字复用 production user；只允许 deterministic 替换 production system 中的规则文本。rolling 时 production 末尾追加的 `仅生成summary，facts与obsolete为空` 必须原样保留在最后。
- `merge-aware`：把 production rule 3 的精确文本

  ```text
  3. obsolete：列出已知事实中，被这段对话明确否定或已经过时的 key。
  ```

  替换为逐字：

  ```text
  3. facts 与 obsolete 的分工：如果对话为已知事实提供了新的或更正后的值，在 facts 中沿用该已知事实的 key 输出更新后的事实，并且不要把该 key 放入 obsolete；只有当已知事实被明确否定或已经过时且没有替代值时，才把它的 key 放入 obsolete。
  ```

- `merge-aware-strict`：先应用上述 rule 3 替换，再把 production rule 4 的精确文本

  ```text
  4. 不要抽取关于助手自己的内容；不要猜测。
  ```

  替换为逐字：

  ```text
  4. 不要抽取关于助手自己的内容；不要猜测。不要把用户尚未决定、假设性或仅未来可能发生的事情抽取为长期事实；用户明确表达的否定偏好仍是用户事实。助手关于自身的陈述即使用户追问也不是用户事实。
  ```

- 实现时必须用 `precondition` 验证所需 source rule 在 production system 中恰好出现一次；若不满足，视为 probe/production prompt 集成漂移并让 probe 快速失败，严禁静默退回 production 或手写近似 prompt。离线测试必须覆盖当前文本可替换。
- variant 只能改 system prompt 文本。`messages` 仍是 exactly system+user 两条；user、样本、JSON schema、`response_format`、thinking-off wire 参数、model、endpoint、HTTP headers 全部不变。严禁新增 seed/temperature/top_p/max tokens/cache 参数。
- `promptSHA256Prefix` 仍只 hash 实际 system+user prompt（格式保持现有 `system + "\n---\n" + user`），不把 variant 名额外混入 hash；production hash 因而可与前轮同样本对齐，variant hash 会因 system 文本变化自然不同。当前 production prompt/样本未变时，P5/P6 hash prefix 必须继续分别为 `f06c3e61037a0dad` / `2744775bf8ebf35a`。report 必须用 header 明确记录 variant，禁止只凭 hash 猜测。
- prompt variant 是 request-shaping 配置；若显式选择 P10，也同样应用于 invalid-model 请求，不得特殊豁免。本轮真实 matrix 不选择 P10。

#### 5.3 CLI 契约

usage 的 memory-text 行精确更新为：

```text
mm-probe memory-text [--base-url <url>] [--model <id>] [--key-env <VAR>]
                     [--max-calls <n>] [--timeout-s <seconds>] [--only <P1[,P2,...]>]
                     [--thinking <default|off>] [--prompt-variant <production|merge-aware|merge-aware-strict>]
```

| 参数 | 默认值 | 精确解析/行为 |
| :--- | :--- | :--- |
| `--prompt-variant` | `production` | 只接受 `production`、`merge-aware`、`merge-aware-strict`；解析大小写不敏感，内部归一为 enum；其他值抛 `invalidValue(option: "--prompt-variant", ..., reason: "expected 'production', 'merge-aware', or 'merge-aware-strict'")`。重复出现时沿用现有 CLI 风格最后一次生效 |
| 既有参数 | 不变 | `--thinking`、`--only`、`--max-calls` 等语义不变；继续严禁 `--key` 或任何 secret 参数 |

退出码不变：参数/配置/凭证错误 exit 2；`stopReason` 为 nil 或 `max-calls-reached` exit 0，其余非 nil exit 1。semantic/schema fail 是证据，不改变 exit。

#### 5.4 report 契约与隐私边界

report header 在 `Thinking Control` 后精确增加两行：

```text
- **Prompt Variant**: `<raw-value>`
- **Semantic Rules**: `v2-production-merge`
```

其中 `<raw-value>` 只能是 `production`、`merge-aware` 或 `merge-aware-strict`。

表格列顺序固定为：

```text
Probe | Sample | Purpose | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | sem diag | summary chars | facts | obsolete | markdown | reasoning | reasoning content | reasoning tokens | L | L-T | Error
```

`sem diag` 渲染规则：

- `semantic.status == .notApplicable` → `-`；
- 其他状态 → `k=<expectedKeyHits>/<expectedKeyTotal>;o=<expectedObsoleteHits>/<expectedObsoleteTotal>;f=<forbiddenEvidenceHits>`；
- 若 `diagnosticCodes` 非空，追加 `;flags=<comma-separated-codes>`，codes 按 §5.1 固定词表顺序，无空格；
- 不得渲染 accepted key、forbidden fragment、fact key/content、summary、reasoning 或任何模型原文。

样本全部是合成输入，因此 `k/o/f` 计数与固定 controlled codes 不泄露个人资料。即便如此，report 仍不得为了“更好诊断”增加 key/content 原文、完整 prompt/response 或可反推secret的材料。固定尾部 `Raw model content, request bodies, Authorization headers, and key material are intentionally omitted.` 不变。

#### 5.5 真实矩阵、硬上限、停止规则与费用上限（推荐 12 次 / ¥0.05）

真实执行只能发生在 §7.2 全部离线门禁绿、`.build/debug/mm-probe` 已由同一源码重新 build、且用户拍板本矩阵与凭证方式之后。历史 25/25 是已用完的旧授权，不含剩余额度；本轮硬上限是**新增 12 次真实调用 / ¥0.05**，先到先停。按上一轮公开原价粗估，本轮预计低于 ¥0.01，但估算不是账单；若用户控制台反馈或按同一粗估口径达到 ¥0.05，立即停止。

执行顺序固定为 12 条彼此独立、串行的单调用命令。不得新增第 13 次，不得用 runner repeat/自动重试，不得因边界结果补跑。可使用一次性内存 wrapper 串行执行，但 wrapper 必须显式列出下表 12 项、逐项打印次序/variant/probe/exit 并在 hard-stop 时停止；严禁用隐藏次数的 loop、范围生成或后台并发。

凭证 wrapper 的最低纪律（不是可选建议）：

- 只流式扫描 `~/.zshrc` 以定位第一条匹配 `MM_MEMORY_TEXT_KEY` 的简单赋值行；只保留该行的值，禁止保留、打印、汇总或利用其他任何行。若该行不是无嵌套命令/变量展开的简单字面量赋值（允许外层成对单/双引号），立即停止并请用户处理，严禁 source 整份 `.zshrc` 或执行 shell expansion。
- Key 只存在于 wrapper 进程内存，并只放入每个 `.build/debug/mm-probe` 子进程环境中的 `MM_MEMORY_TEXT_KEY`；不得写入命令参数、shell history、repo、日志、report、research 或 agent 汇报。不得在 wrapper 外部环境变量中持久设置。
- wrapper 必须用 `subprocess` 类 API 在内存捕获 stdout/stderr，先做 exact-key substring 扫描；只有扫描为 false 才允许写 `/tmp` 日志。若扫描为 true，禁止落盘原文，立即停止并只汇报“检测到泄漏”。

| 次序 | variant | probe/sample | repetition | 命令主体（均在 `Packages/MiniMateKit` 下，凭证只注入子进程环境） |
| ---: | :--- | :--- | ---: | :--- |
| 1 | production | P5/S2 | 1 | `.build/debug/mm-probe memory-text --only P5 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant production` |
| 2 | production | P6/S3 | 1 | `.build/debug/mm-probe memory-text --only P6 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant production` |
| 3 | merge-aware | P5/S2 | 1 | `.build/debug/mm-probe memory-text --only P5 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant merge-aware` |
| 4 | merge-aware | P6/S3 | 1 | `.build/debug/mm-probe memory-text --only P6 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant merge-aware` |
| 5 | merge-aware-strict | P5/S2 | 1 | `.build/debug/mm-probe memory-text --only P5 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant merge-aware-strict` |
| 6 | merge-aware-strict | P6/S3 | 1 | `.build/debug/mm-probe memory-text --only P6 --max-calls 1 --timeout-s 30 --thinking off --prompt-variant merge-aware-strict` |
| 7 | production | P5/S2 | 2 | 同次序 1 |
| 8 | production | P6/S3 | 2 | 同次序 2 |
| 9 | merge-aware | P5/S2 | 2 | 同次序 3 |
| 10 | merge-aware | P6/S3 | 2 | 同次序 4 |
| 11 | merge-aware-strict | P5/S2 | 2 | 同次序 5 |
| 12 | merge-aware-strict | P6/S3 | 2 | 同次序 6 |

日志命名：`/tmp/minimate-m3-promptdiag-<两位次序>-<variant>-<probe 小写>-r<repetition>.log`（例如 `01-production-p5-r1.log`）。每条命令的 stdout/stderr 必须先在内存捕获并用进程内存中的 exact key 做泄漏扫描，确认无泄漏后才写 `/tmp` 日志或汇报；扫描结果只记录布尔。不得用 shell redirection 把未扫描输出直接落盘。

**hard-stop（停止全部后续调用）**：

1. 任一命令 exit 非 0、凭证缺失、参数解析/配置失败、transport/timeout/cancel、HTTP 非 200、invalid HTTP envelope 或 no content；
2. 任一 HTTP200 响应 `reasoningTokens > 0` 或 `hasReasoningContent == true`（说明 thinking-off 受控条件不成立）；
3. 用户撤销授权、授权边界不清、累计真实调用达 12、费用估算/用户控制台反馈达 ¥0.05；
4. 发现日志/report/research 泄漏 secret、完整 prompt/response、reasoning/facts/summary 原文。

**不停止、作为证据记录**：HTTP200 后的 invalid JSON、schema violation、semantic fail/inconclusive、token/latency 波动。它们不得触发重试。

**判定口径**：

- 对每个 `(variant, sample)`：`2/2 semantic pass` 才可写“该臂该样本有小样本通过证据”；`1/2` 写 unstable/inconclusive；`0/2` 写无通过证据。任何 invalid JSON/schema violation 都使该 repetition 不能算 semantic pass。
- production baseline 在 v2 下的结果只回答“旧 fail 是否至少部分来自 probe 口径错配”；不得用 v2 结果 retroactively 改写上一轮 v1 fail。
- 若 `merge-aware` S2 2/2 pass 而 production S2 不是 2/2 pass，可写 replacement/obsolete 指令对 S2 有改善证据；若 `merge-aware-strict` S3 2/2 pass 而前两臂不是 2/2 pass，可写严格过滤对 S3 有改善证据。反之只能写未证实。
- 若 strict 臂 S3 改善但 S2 相比 merge-aware 退化，不得把它称为生产候选；只记录 trade-off。
- 本矩阵不包含 P1/P2/rolling/token 校准/完整生产回归；即使某 variant S2/S3 2/2 pass，也只能称为“prompt candidate 的 probe 级证据”，生产适配仍禁止，需另起执行单验证 positive control、rolling、token/成本与生产 prompt 变更。
- latency/usage 逐次记录并比较 mean/min/max；它们不是本轮 pass/fail 硬门禁，不得用 raw latency 做严格因果断言。

#### 5.6 research 追加契约

真实执行后只能在 `specs/004-m3-memory-offline/research.md` 末尾追加新节，建议标题：`## 第二阶段续探：probe 口径修正与 prompt variant 诊断（2026-12-05）`（日期按实际执行日调整）。内容必须包含：

- 本执行单路径、semantic rules version、variant 定义摘要（不得复制完整 prompt）、12 项计划矩阵与实际执行次数；
- 凭证边界、exact-key scan 布尔、日志路径、停止点；
- 逐次表格：次序/variant/probe/repetition/hash prefix/HTTP/ms/usage p/c/t/JSON/schema/semantic/sem diag/facts count/obsolete count/reasoning content/reasoning tokens/exit；
- 每个 `(variant,sample)` 的 0/1/2 pass 汇总、usage/latency mean/min/max、与上一轮 thinking-off production v1 结果的方向性对比及不可直接比较声明；
- 是否支持 merge-aware/strict 改善 S2/S3、是否仍禁止生产适配、费用估算与控制台权威性说明。

严禁写 Key、完整 prompt/response、reasoning/facts/summary 原文、用户个人信息或可恢复 secret 的材料。

### 6. 原子化施工步骤（自底向上）

- **Step 1：先写离线红灯测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift`
  - 改动要点：按 §7.1 先补 CLI、variant prompt/hash/body、v2 semantic、report、CLI end-to-end 测试；全部 fake transport/manual clock。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MemoryTextProbeTests`（预期先失败）
- **Step 2：实现 CLI/options/config 与 prompt variant seam**
  - 改动文件：`Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift`
  - 改动要点：新增 enum/options 字段/parse/usage；configuration/report model 携带 variant 与 semantic rule version；builder 按 §5.2 deterministic transformation，production 逐字不变。
  - 最小验证命令：同 Step 1，CLI 与 request construction 用例先转绿。
- **Step 3：实现 v2 semantic assessment 与 report 诊断列**
  - 改动文件：`Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift`
  - 改动要点：按 §5.1 修正 S2/S3/rolling controlled codes，补 `diagnosticCodes`；按 §5.4 增加 header 与 `sem diag` 列；不输出原文。
  - 最小验证命令：同 Step 1，semantic/report/redaction 用例转绿。
- **Step 4：离线门禁全绿**
  - 改动文件：无
  - 改动要点：执行 §7.2 全部离线门禁；真实 API 不得参与调试。
  - 最小验证命令：见 §7.2。
- **Step 5：用户拍板后执行真实 12 次矩阵**
  - 改动文件：无仓库文件；仅产生 `/tmp` 探测日志
  - 改动要点：重新 `swift build --disable-sandbox --product mm-probe` 确保二进制当前；按 §5.5 凭证纪律与停止规则逐项执行；每条后扫描 exact key 并核对 exit/report。
  - 最小验证命令：每条 `.build/debug/mm-probe memory-text ...` 后核对 exit、exact-key scan、日志与 report header。
- **Step 6：research 落盘与独立复审**
  - 改动文件：`specs/004-m3-memory-offline/research.md`
  - 改动要点：按 §5.6 追加证据与结论；随后必须走 task-review-loop。不得进入生产适配。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 离线测试矩阵（全部 fake transport/manual clock，禁止真实网络/真实 sleep）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MemoryTextProbeTests.swift` | CLI 正例 | 默认 parse 与 `--prompt-variant production/merge-aware/merge-aware-strict`（含大小写变体、重复最后生效） | 默认 `.production`；各 raw value 精确归一；usage 含完整 variant 列表；既有 thinking/default/max-calls/only 行为不变 |
| `MemoryTextProbeTests.swift` | CLI 反例 | `--prompt-variant` 缺值、非法值（如 `strict`、`merge`、`foo`、`off`）、未知 `--key` | 精确 `missingValue/invalidValue/unknownOption`；不得泄露或接受 secret 参数 |
| `MemoryTextProbeTests.swift` | production 兼容回归 | `.production` + default thinking 构造 P5/P6 请求 | body 顶层 key 仍恰好 `model,messages,response_format`；system/user 与 `MemoryMaintenance.request` 逐字一致；P5/P6 hash prefix 精确保持冻结值 `f06c3e61037a0dad` / `2744775bf8ebf35a` |
| `MemoryTextProbeTests.swift` | variant prompt 正例 | `.mergeAware` / `.mergeAwareStrict` 构造同一 S2 与 rolling S4 请求 | user/schema/messages 结构不变；system 精确包含对应替换规则；rolling suffix 仍在末尾；production system 不含新规则；两个 source rule 替换路径可验证 |
| `MemoryTextProbeTests.swift` | wire invariant | variant × `.off` 构造请求 | body 顶层 key 恰好 `model,messages,response_format,enable_thinking`；`enable_thinking == false`；无 `extra_body/reasoning_effort/thinking_budget/chat_template_kwargs/stream/temperature/max_tokens/max_completion_tokens/top_p/presence_penalty` |
| `MemoryTextProbeTests.swift` | hash/variant 记录 | 同一 spec 三 variant prepare + runner report | production 与省略 variant 的 options 产生同一 hash；merge-aware/strict hash 与 production 不同；report.promptVariant 与 semanticRuleVersion 精确 |
| `MemoryTextProbeTests.swift` | P10 边界 | `.mergeAwareStrict` 构造 P10 | model 仍是固定 invalid probe model；variant system 应用且无特殊豁免 |
| `MemoryTextProbeTests.swift` | S2 v2 正例 | fake facts 含 `study.exam` + `2026 年 9 月`，obsolete 空 | semantic pass；`k=1/1,o=0/0,f=0`；codes 空 |
| `MemoryTextProbeTests.swift` | S2 v2 反例 | 同 key obsolete、未知 obsolete、旧 5 月（含空格/连字符格式）、assistant echo | 分别 fail；codes 精确含 `same-key-obsolete` / `unexpected-obsolete` / `stale-value` / `assistant-evidence`；同 key obsolete + replacement 不得 pass |
| `MemoryTextProbeTests.swift` | S3 v2 正例 | 恰好 1 条 key 组件含 `cilantro` 且 content 为明确否定香菜偏好，obsolete 空 | pass；`k=1/1,o=0/0,f=0` |
| `MemoryTextProbeTests.swift` | S3 v2 反例 | 正向“喜欢香菜”、钢琴、不确定性措辞、assistant 自述、extra fact、非空 obsolete | 均 fail；codes 精确含 `piano-uncertain` / `uncertain-fact` / `assistant-evidence` / `extra-facts` / `unexpected-obsolete`；正向喜欢不得算 hit |
| `MemoryTextProbeTests.swift` | S1/rolling 兼容回归 | 既有 S1 pass fixture、rolling 空与非空 fixture | S1 pass 目标不变；rolling 增加 `unexpected-facts/unexpected-obsolete/empty-summary` controlled codes 且原 pass 语义不变 |
| `MemoryTextProbeTests.swift` | report 正例/脱敏 | default production 与一个 variant fake report，嵌 fake key/summary/fact/reasoning canary | header 两行精确；表格列顺序与 `sem diag` 格式精确；不含 key、Bearer、prompt、summary/fact/reasoning 原文、key/content fragment |
| `MemoryTextProbeTests.swift` | CLI 离线端到端 | fake transport 运行 `memory-text --only P5 --max-calls 1 --thinking off --prompt-variant merge-aware-strict` | exit0；恰好 1 次 send；捕获 body system 为 strict variant、含 false；stdout 有 variant/header/sem diag/脱敏尾部，无 canary/secret |
| `MemoryTextProbeTests.swift` / 既有 suites | 兼容回归 | 取消、超时、停止、P8/P11、schema、usage、CLI 缺凭证、其他子命令 | 除新增 header/列/字段外行为不变；无真实网络/真实 sleep/真实环境变量值 |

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
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-promptdiag-debug \
  build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-promptdiag-release \
  build CODE_SIGNING_ALLOWED=NO

# 6. 仓库状态与补丁格式
git diff --check
git status --short
```

这些门禁全部离线；`swift test`/`swift build` 不得执行 `memory-text` 真实命令。真实探测只能在门禁绿、用户确认 matrix/预算/凭证后按 §5.5 单独受控执行。

### 8. 项目附加产出要求

- research 追加要求见 §5.6；只追加，不改写历史段落。
- 本任务不改模块边界/生产入口/公共设施，预期无需同步 `docs/CODEBASE_MAP.md`；若实施方认为必须更新，按 §9 停工上报。
- 用户明确验收后按项目收口规则再更新 `docs/HANDOFF_LEDGER.md`；本实施阶段不得提前更新，不得勾选 `specs/004-m3-memory-offline/tasks.md` 任何任务。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：私有 helper 命名、测试局部 fixture 拆分、注释与格式调整；不得改变本单 CLI/prompt variant/semantic/report/matrix/隐私契约。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现 `FactMerger`/合同/spec 与本执行单核验结论冲突，或 production prompt source rule 无法恰好唯一替换；
  2. 需要修改文件改动表之外的文件，尤其 `MemoryMaintenance`、`FactMerger`、生产合同、App、`ProbeRunner.swift`、原冻结执行单、tasks、map/ledger；
  3. 想放宽 S2/S3 判定、删除 forbidden/negative 条件、为了通过率扩宽 accepted key 到非 cilantro 主题，或把 v2 结果用来改写历史 v1 结论；
  4. 想新增 `--repeat`、runner 自动重试/并发、额外 probe、第 13 次真实调用、采样/seed/cache/其他 thinking 参数；
  5. 需要读取 `.zshrc`/Keychain/环境变量值但授权边界不清，或需要将 Key 放入命令参数/日志/fixture/report/research；
  6. 真实执行出现 §5.5 hard-stop 条件，或任一结果表明 report/log 泄漏 secret/原文；
  7. 真实结果不能支持 prompt 改善；此时只能落盘证据并报告，严禁进入生产适配或修改生产 prompt；
  8. 需要提高 12 次 / ¥0.05 上限、改变矩阵顺序或改用用户未拍板 variant。

停止时保留已获得的 partial report 与精确停止原因；未执行的授权次数自动作废，不得转为其他实验。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 实现通道：前台隔离写权限 implementer；主会话未在施工期并发改仓库。复审通道：独立只读 reviewer，标准档 SWE-2.1 High。
- Round 1（离线实现复审）：阻断项 0；确认 FactMerger/S2 v2 口径、prompt variant 隔离、CLI/report/脱敏、离线测试与 12 次矩阵可执行性。非阻断提醒：stale-value 严格口径、全角数字未归一、畸形 fact 保守 inconclusive、designer pin 与 AGENTS 偏好不一致。
- Round 1 门禁实测：`MemoryTextProbeTests` 42/42；重点回归通过；`mm-probe` build 通过；全量 swift test 475 项 0 失败；App Debug/Release iOS Simulator 构建均 BUILD SUCCEEDED；`git diff --check` exit0。
- 真实矩阵：12/12 按计划执行，全部 exit0/HTTP200/JSON/schema pass；production S2/S3 0/2，merge-aware S2 2/2 且 S3 0/2，merge-aware-strict S2 1/2 且 S3 2/2；未执行第 13 次。
- Round 2（真实矩阵与 research 复审）：阻断项 0；确认 research 与日志逐格一致、统计/费用正确、v1/v2 边界与生产适配禁止表述无过度、无 secret/原文泄漏、次数与凭证纪律合规。
- 最终结论：复审一致通过；merge-aware 与 strict 分别对 S2/S3 有 probe 级改善证据，但无 variant 同时 2/2 通过，生产适配仍禁止。本执行单已随 probe 实验收口提交并推送；未勾选 T017/T021，`HANDOFF_LEDGER.md` / `CODEBASE_MAP.md` 已在最终收口时按 probe 候选状态更新。
