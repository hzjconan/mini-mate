# 004 M3 记忆文本 prompt 快速迭代执行单

- **状态**：已完成并收口（快速 prompt 迭代实验已完成；生产适配未授权）
- **Git 基线**：`main` @ `6b2d84f`（设计时工作区已有上一轮未提交实施/文档改动，严禁 revert/清理：`.devin/agents/designer.md`、`Packages/MiniMateKit/Package.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift`、`Packages/MiniMateKit/Sources/MMProbeCore/{ProbeArguments,ProbeReport,ProbeRunner}.swift`、`docs/handoffs/004-m3-memory-provider-validation-handoff.md`、`specs/004-m3-memory-offline/research.md` 已修改；`MemoryTextProbe.swift`、`MemoryTextProbeTests.swift`、thinking-control/prompt-diagnostics 执行单为未跟踪文件）
- **关键基线**：qwen3.8-flash + thinking-off，probe-only；上一轮 12/12 JSON/schema pass，production S2/S3 均 0/2，merge-aware S2 2/2 且 S3 0/2，merge-aware-strict S2 1/2 且 S3 2/2；上一轮 usage 合计 3774/1646/5420、粗估 ¥0.00746；用户已授权本轮新增真实调用总硬上限 **16 次 / ¥0.08**
- **拍板决议摘要**：用户已明确要求继续 prompt 快速试错、授权 16 次/¥0.08 且不要求逐轮 review；据此按推荐项 1A 定稿：新增 `merge-aware-strict-v2` 与 `merge-aware-strict-example`，首批固定 8 次真实调用。
- **设计通道**：独立 `designer` 当前会话，SWE-2.1 XHigh

> **红线声明**
> - API Key 只能由用户已明确授权的本实验凭证路径一次性、定向读取并内存注入 probe 子进程；严禁写入仓库、日志、测试夹具、report、research 或 agent 输出；严禁读取 Keychain、用户厂商配置或其他模型厂商信息。
> - report/research/日志不得包含 secret、完整 prompt/response、reasoning/facts/summary 原文；只允许 hash 前缀、计数、布尔、controlled codes、usage/latency 与状态。
> - 上一轮执行单与 research 已落盘证据是冻结事实；本任务只能追加新证据，不得重写历史结论。
> - **临时流程偏差（用户明确指令，仅限本轮 prompt 实验）**：本轮实验实现后不要求每次唤起 task-review-loop，也不要求每次跑全量 test/xcodebuild；可先跑 §7.2 快速离线门禁并直接进入授权矩阵。最终候选或实验收口前必须补统一 review、完整门禁、ledger/map 收口检查。这不是永久豁免。
> - 设计阶段仅创建本执行单；未经用户拍板定稿不得开工，未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选项目任务追踪项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：在 probe-only seam 中新增两个 prompt variants（`merge-aware-strict-v2` 与 `merge-aware-strict-example`），用首批固定 8 次真实调用快速检验它们能否同时稳定 S2/S3；保留剩余 8 次为受控第二批快速迭代额度。
- **选择理由（主会话已定题，前置依赖已核验）**：上一轮 controlled diagnostics 已分离出两个方向：merge-aware 修 S2、strict 修 S3，但 strict 的 S2 同 key 更新不稳定；用户授权实验阶段快速试错，暂不进入生产适配。
- **摸底关键发现**：
  1. strict 唯一失败的 S2 是 `k=0/1;o=0/0;f=0`、facts=2、obsolete=0；在脱敏约束下最可能是原 key 未逐字沿用、关键年份/月份缺失，或模型未把对话识别为已知事实更新。
  2. 现有 semantic S2 已接受多种 `2026/9` 格式，不应为了通过率再放宽 scorer；本轮只改 prompt，不改 semantic rules。
  3. `ProbeReport` 已按 `promptVariant.rawValue` 渲染 header，预期无需改 report 实现；hash 只随实际 system+user 变化，不混入 variant 名。

### 2. 待用户拍板的决策清单

1. **两个新 variant 的固定设计**
   - **1A（推荐）**：按 §5.2 写死 `merge-aware-strict-v2`（强化同 key/完整新值指令）与 `merge-aware-strict-example`（strict + 一个带反照抄守卫的极简虚构 input/output 示例）。理由：两臂分别检验“显式规则强化”与“few-shot 示例引导”，且都能直接对照已有 strict 基线。
   - **1B**：调整 variant 命名、示例或规则文案。*差量：若选 1B，必须先修订 §5.2、hash 冻结值、测试矩阵与真实命令，不得在施工时临场改 prompt。*

预算、凭证路径、首批 8 次 + 第二批 8 次冻结治理、以及本轮暂缓 review loop 均按用户最新裁决继承，不再重复开放拍板。

---

## 下篇：面向实施方的零歧义施工图

> 以下正文按推荐项 **1A** 与用户已裁决的流程/预算治理写成无条件终态。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点（本设计已逐条读源码核验）

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| production prompt | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:171-188` | probe 的 production system/user 唯一来源；本任务严禁修改 |
| `FactMerger.merge` | `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift:22-35` | obsolete 优先、同 key 新值会替换旧 active fact；解释 S2 scorer 的生产契约，严禁修改 |
| S2/S3 合成样本 | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:335-355` | 本轮真实矩阵仍只用 P5/S2、P6/S3；样本不变 |
| prompt variant seam | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:507-551` | 现有 deterministic single-site replacement 与 production 逐字复用点；本轮核心修改点 |
| request factory/hash | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:563-641` | 只能改 system 文本；user、schema、thinking-off wire、headers 均不变 |
| S2/S3 semantic rules | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:1360-1422` | `v2-production-merge` 已冻结；本任务不得移动球门 |
| CLI enum/options/parse | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift:93-127,508-598` | 增加 enum case、usage、parse/error 文案；默认 production 不变 |
| report renderer | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift:173-289` | 已渲染 `Prompt Variant`/`Semantic Rules` 与 `sem diag`；预期零修改 |
| CLI 凭证分发 | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift:441-468` | 只按变量名读取 environment；预期零修改 |
| fake transport/tests | `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift:12-302,834-1408` | 复用 fake transport/manual clock 与 variant 测试基础设施 |
| 上轮冻结证据 | `specs/004-m3-memory-offline/research.md:231-281` | 12 次 variant 诊断结果与本轮方向性对照；只追加不改写 |
| 上轮执行纪律 | `docs/handoffs/004-m3-memory-prompt-diagnostics-handoff.md:290-336` | 凭证 wrapper、hard-stop、矩阵判定口径的冻结模板；本轮按 §5.4 精简继承 |

#### 3.2 环境与实测陷阱

- **Swift 6.4 时钟命名**：若触碰测试/运行器时钟类型，必须写 `any MMCore.Clock`。
- **沙盒测试缓存**：`swift test`/`swift build` 使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache ... --disable-sandbox`。
- **工作区脏基线**：在现有未提交内容上增量修改，严禁 revert、清理或重写上一轮文件。
- **`--max-calls` 不是总预算**：它只限制单进程；本轮真实预算由 §5.4/§5.5 的固定顺序与硬停止控制。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | 修改 | 新增两个 `MemoryTextPromptVariant` case；扩展 usage、parse accepted values 与 invalid error 文案；默认 production 不变 |
| `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift` | 修改 | 新增 v2 rule3 replacement 与 synthetic example 常量；扩展 `MemoryTextPromptVariantRules.apply` 分支；不改 request/scorer/runner 逻辑 |
| `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift` | 修改 | 扩展 fake transport/manual clock 离线测试：CLI、variant replacement/example、精确 hash、wire invariant、report header、CLI end-to-end |
| `specs/004-m3-memory-offline/research.md` | 修改（仅真实矩阵后追加） | 追加首批结果；若第二批被启用，再追加第二批记录与结果；严禁改写历史 |
| `docs/handoffs/004-m3-memory-prompt-fast-iteration-handoff.md` | 修改（仅第二批执行前可选追加） | 若使用剩余额度，先 append-only 记录用户确认的第二批固定矩阵/理由/预算；不得改动首批契约 |

#### 4.2 明确不做清单（Non-Goals）

- 严禁修改：`MemoryMaintenance.swift`、`FactMerger.swift`、其他 `MMMemory` 生产代码、生产合同/spec、App 接线、生产 `TextLLMProvider`、`ProbeRunner.swift`、`ProbeReport.swift`、`tasks.md`、原冻结执行单、`CODEBASE_MAP.md`、`HANDOFF_LEDGER.md`。
- 不做：生产接入、生产 prompt 变更、模型/厂商重选、采样参数/seed/cache 扫描、`reasoning_effort`/`thinking_budget` 实验、新 probe 样本、scorer 放宽、`--repeat`、runner 自动重试、并发矩阵。
- 严禁读取 Keychain、用户厂商配置、其他环境变量值或 secret；严禁把 API Key 放入命令行、日志、fixture、report、research。
- 严禁用真实网络调试离线测试；真实调用只能发生在 §7.2 快速离线门禁绿且二进制由同一源码重新 build 之后。

### 5. 精确接口与行为契约

#### 5.1 CLI enum/usage 契约（向后兼容）

`MemoryTextPromptVariant` 精确扩展为：

```swift
public enum MemoryTextPromptVariant: String, CaseIterable, Sendable, Equatable {
    case production
    case mergeAware = "merge-aware"
    case mergeAwareStrict = "merge-aware-strict"
    case mergeAwareStrictV2 = "merge-aware-strict-v2"
    case mergeAwareStrictExample = "merge-aware-strict-example"
}
```

usage 的 memory-text 末行保持现有 continuation indentation；该行的参数部分精确改为：

```text
[--thinking <default|off>] [--prompt-variant <production|merge-aware|merge-aware-strict|merge-aware-strict-v2|merge-aware-strict-example>]
```

解析规则：

- 默认仍为 `.production`；既有三个 raw values 行为不变；大小写不敏感；重复出现时最后一次生效。
- 新值只接受 `merge-aware-strict-v2`、`merge-aware-strict-example`。
- 非法值抛 `invalidValue(option: "--prompt-variant", ..., reason: "expected 'production', 'merge-aware', 'merge-aware-strict', 'merge-aware-strict-v2', or 'merge-aware-strict-example'")`。
- 不新增 `--key` 或任何 secret 参数；退出码语义不变。

#### 5.2 prompt variant 精确构造契约

现有 `rule3Source/rule3Replacement/rule4Source/rule4Replacement` 常量与 production 逐字行为不得改。新增两个常量；`rule3ReplacementV2` 必须是一行，文本逐字为：

```text
3. facts 与 obsolete 的分工：已知事实的 key 是该事实的稳定身份。如果对话为已知事实提供了新的或更正后的值（例如时间改期、名称更正、数量或对象变化），必须把它视为同一事实的更新：在 facts 中逐字沿用该已知事实的原 key；即使你认为原 key 不够规范，也不得改写、翻译、增删路径段或创建相近新 key。该条事实的 content 只写更新后的完整事实，必须完整保留新值中的关键时间、对象、用途等重要限定，不得残留旧值；不要把该 key 放入 obsolete。只有当已知事实被明确否定或已经过时且没有替代值时，才把它的 key 放入 obsolete。
```

`syntheticUpdateExample` 必须逐字为以下七行，块末无尾随换行：

```text
示例（完全虚构，仅说明同 key 更新；它只是格式示范，实际输出只能使用用户消息中的已知事实与对话，禁止把示例中的事实、key 或措辞带入实际输出）：
【已知事实】
- [fitness.course] 用户原定 2025 年 3 月上游泳课
【对话记录】
#1 用户（语气：calm）：游泳课改到 2025 年 6 月了。
#1 助手：好的，记下了。
正确输出：{"summary":"用户的游泳课时间发生调整。","facts":[{"category":"event","key":"fitness.course","content":"用户的游泳课改到 2025 年 6 月"}],"obsolete":[]}
```

各 variant 对 production system 的 deterministic transformation：

| variant | rule 3 替换 | rule 4 替换 |
| :--- | :--- | :--- |
| `production` | 不替换 | 不替换 |
| `merge-aware` | 现有 `rule3Replacement` | 不替换 |
| `merge-aware-strict` | 现有 `rule3Replacement` | 现有 `rule4Replacement` |
| `merge-aware-strict-v2` | 新 `rule3ReplacementV2` | 现有 `rule4Replacement` |
| `merge-aware-strict-example` | 现有 `rule3Replacement` | `rule4Replacement + "\n\n" + syntheticUpdateExample` |

约束：

- user 必须逐字复用 production user；rolling 样本末尾追加的 `仅生成summary，facts与obsolete为空` 必须仍是 system 最后一个后缀。因为 example 是随 rule 4 内联插入，rolling suffix 自然保持在 example 之后。
- 每个 source rule 必须在 production system 中恰好出现一次，否则 `precondition` 快速失败；严禁静默 fallback 或近似替换。
- variant 只能改 system prompt 文本；`messages` 仍 exactly system+user 两条；user、样本、JSON schema、`response_format`、thinking-off wire 参数、model、endpoint、HTTP headers 全部不变。严禁新增 seed/temperature/top_p/max tokens/cache 参数。
- 若显式选择 P10，variant 也同样应用于 invalid-model 请求；本轮真实矩阵不选择 P10。
- `promptSHA256Prefix` 仍只 hash 实际 `system + "\n---\n" + user`。在样本/生产 prompt不变且上述文本逐字实现时，P5/P6 hash prefix 冻结值必须精确为：

| variant | P5/S2 hash prefix | P6/S3 hash prefix |
| :--- | :--- | :--- |
| `production` | `f06c3e61037a0dad` | `2744775bf8ebf35a` |
| `merge-aware` | `f245cc6d5c6272dd` | `a8a604d4401d0ca1` |
| `merge-aware-strict` | `682c989d1804c6dc` | `cb16aec138aa3698` |
| `merge-aware-strict-v2` | `36253cb096c168f5` | `7a3bf69a4b770578` |
| `merge-aware-strict-example` | `4e0c7931ed6f411c` | `d52478de6d30b47c` |

#### 5.3 semantic/report 契约

- `semanticRuleVersion` 保持 `v2-production-merge`；S1/S2/S3/rolling scorer、controlled codes、expected key/date/cilantro 判定一律不改。
- `ProbeReport.swift` 预期零修改；header 继续精确输出 `- **Prompt Variant**: \`<raw-value>\`` 与 `- **Semantic Rules**: \`v2-production-merge\``，表格与脱敏尾部不变。
- report/research 不得渲染完整 prompt/response、模型原文、fact key/content、summary、reasoning 或 secret；hash prefix、variant 名、计数、controlled codes、usage/latency 可以渲染。

#### 5.4 首批真实矩阵、硬上限与停止规则

真实执行只能发生在 §7.2 快速离线门禁绿、`.build/debug/mm-probe` 已由同一源码重新 build、且用户已拍板本执行单之后。总授权硬上限为**新增 16 次真实调用 / ¥0.08**；首批 operational cap 为 **8 次 / 按同一公开原价粗估 ¥0.04**。粗估口径沿用上一轮：输入 ¥0.8/百万 tokens + 输出 ¥2.7/百万 tokens，不假设缓存命中；控制台账单仍是唯一权威。¥0.04 不是额外授权，只是首批保守护栏；先到先停。未用次数/费用不得自动转为其他实验。

固定命令模板（均在 `Packages/MiniMateKit` 下执行，凭证只注入子进程环境）：

```bash
.build/debug/mm-probe memory-text --only <P5|P6> --max-calls 1 --timeout-s 30 --thinking off --prompt-variant <variant>
```

执行顺序固定为 8 条彼此独立、串行的单调用命令；不得新增第 9 次，不得 runner repeat/自动重试，不得因边界结果补跑：

| 次序 | variant | probe/sample | repetition | 日志名 `/tmp/minimate-m3-promptfast-...` |
| ---: | :--- | :--- | ---: | :--- |
| 1 | `merge-aware-strict-v2` | P5/S2 | 1 | `01-merge-aware-strict-v2-p5-r1.log` |
| 2 | `merge-aware-strict-v2` | P6/S3 | 1 | `02-merge-aware-strict-v2-p6-r1.log` |
| 3 | `merge-aware-strict-example` | P5/S2 | 1 | `03-merge-aware-strict-example-p5-r1.log` |
| 4 | `merge-aware-strict-example` | P6/S3 | 1 | `04-merge-aware-strict-example-p6-r1.log` |
| 5 | `merge-aware-strict-v2` | P5/S2 | 2 | `05-merge-aware-strict-v2-p5-r2.log` |
| 6 | `merge-aware-strict-v2` | P6/S3 | 2 | `06-merge-aware-strict-v2-p6-r2.log` |
| 7 | `merge-aware-strict-example` | P5/S2 | 2 | `07-merge-aware-strict-example-p5-r2.log` |
| 8 | `merge-aware-strict-example` | P6/S3 | 2 | `08-merge-aware-strict-example-p6-r2.log` |

凭证 wrapper 最低纪律（沿用上轮，不是可选建议）：

- 只流式定位 `~/.zshrc` 第一条 `MM_MEMORY_TEXT_KEY` 简单字面量赋值行（允许可选 `export` 前缀与外层成对单/双引号；禁止命令替换、变量展开、拼接或任何嵌套 expansion）；不得 source 整份 `.zshrc`，不得读取/利用其他行。
- Key 只存在于 wrapper 进程内存，并只放入每个 probe 子进程环境中的 `MM_MEMORY_TEXT_KEY`；不得写入命令参数、shell history、repo、日志、report、research 或汇报。
- stdout/stderr 先在内存捕获并做 exact-key substring scan；扫描 false 后才写对应 `/tmp` 日志。扫描 true 禁止落盘原文，立即停止并只汇报“检测到泄漏”。
- 可用手工逐条串行或显式列出上述 8 项的 wrapper；严禁隐藏次数的 loop、范围生成、后台并发或自动重试。

**hard-stop（停止全部后续调用）**：

1. 任一命令 exit 非 0、凭证缺失、参数解析/配置失败、transport/timeout/cancel、HTTP 非 200、invalid HTTP envelope 或 no content；
2. 任一 HTTP200 响应 `reasoningTokens > 0` 或 `hasReasoningContent == true`；
3. 用户撤销授权、授权边界不清、首批累计达 8、全轮累计达 16、首批粗估费用达 ¥0.04 或全轮粗估/控制台反馈达 ¥0.08；
4. 发现日志/report/research 泄漏 secret、完整 prompt/response、reasoning/facts/summary 原文。

**不停止、作为证据记录**：HTTP200 后的 invalid JSON、schema violation、semantic fail/inconclusive、token/latency 波动；不得重试。

**判定口径**：

- 每个 `(variant, sample)`：`2/2 semantic pass` 才可写“小样本通过证据”；`1/2` 写 unstable/inconclusive；`0/2` 写无通过证据。invalid JSON/schema violation 不计 semantic pass。
- 既有同日 production/merge-aware/merge-aware-strict 结果只作方向性对照；它们不是同批随机对照，不能作严格因果断言。
- 只有同一 variant 同时 S2 2/2 且 S3 2/2，才可称为“prompt candidate 的 probe 级证据”。若两臂都达到该口径，strict-v2 因 prompt 更短且无示例污染风险而作为后续验证的优先臂；若均未达到则无候选。即使出现候选也禁止生产适配，仍需后续 positive control、rolling、token/成本、生产 prompt 变更验证与统一 review。

#### 5.5 第二批 8 次额度的冻结使用规则

首批 8 次结束后，无论结果如何，必须先停止真实调用、按 §5.6 追加 research、向用户汇报。剩余最多 8 次与剩余费用**冻结**，不属实施方可自由支配额度。

若要使用第二批，必须先满足全部条件：

1. 基于首批脱敏结果形成一个很小的固定方案：最多 8 次、最多 2 个 variant 臂、每条仍 single-call/serial/no retry，只允许 qwen3.8-flash + thinking-off + probe-only；
2. 只允许使用 P2/S1、P5/S2、P6/S3、P7/S4 中与首批结论直接相关的 probe；不得新增样本维度、模型维度、采样维度或 scorer 变更；
3. 若需新增/微调 probe-only variant，只能沿用 §5.2 的 prompt replacement seam，改动仍限制在 §4.1 前三个代码/测试文件；不得碰生产 prompt/MemoryMaintenance/FactMerger；第二批记录必须先写死 prompt delta，实施后离线测试必须精确 pin 新 transformation 与 hash，不得只靠“有变化”弱断言；
4. 在任何第二批真实调用前，主会话必须把首批依据、用户当场确认的固定矩阵、variant/prompt delta、次数顺序、费用护栏 append 到本执行单末尾的“第二批快速迭代记录”；没有该记录即禁止调用；
5. 第二批实施或变体变更后仍至少重跑 §7.2 快速离线门禁；总次数/费用不得突破 16 次 / ¥0.08。

#### 5.6 research 追加契约

每个真实批次执行或 hard-stop 后，只能在 `specs/004-m3-memory-offline/research.md` 末尾追加新节；首批建议标题：`## 第二阶段续探：prompt fast iteration 首批矩阵（2026-12-05）`（日期按实际执行日调整）。内容必须包含：

- 本执行单路径、批次类型、variant 定义摘要（不得复制完整 prompt）、计划矩阵与实际执行次数、停止点；
- 凭证边界、exact-key scan 布尔、日志路径；
- 逐次表格：次序/variant/probe/repetition/hash prefix/HTTP/ms/usage p/c/t/JSON/schema/semantic/sem diag/facts count/obsolete count/reasoning content/reasoning tokens/exit；
- 每个 `(variant,sample)` 的 0/1/2 pass 汇总、usage/latency mean/min/max、与上一轮同日三 variants 的方向性对比及非严格因果声明；
- 明确写出是否出现同一 variant 同时 S2/S3 2/2；无论结果如何都不得写成生产适配批准。

### 6. 原子化施工步骤（自底向上）

- **Step 1：先扩展离线红灯测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift`
  - 改动要点：按 §7.1 扩展 CLI、variant transformation/example、精确 hash、wire invariant、report header、CLI end-to-end；全部 fake transport/manual clock。
  - 最小验证：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MemoryTextProbeTests`（预期先失败）
- **Step 2：实现 enum/CLI 与 prompt transformation**
  - 改动文件：`ProbeArguments.swift`、`MemoryTextProbe.swift`
  - 改动要点：严格按 §5.1/§5.2；不改 scorer、runner、report、生产代码。
  - 最小验证：同 Step 1，测试转绿。
- **Step 3：快速离线门禁与二进制重建**
  - 改动文件：无
  - 改动要点：执行 §7.2 快速门禁；其中第 2 条 `swift build --disable-sandbox --product mm-probe` 即真实矩阵所需当前二进制，不另行重复构建。
- **Step 4：首批真实矩阵**
  - 改动文件：无仓库文件；仅 `/tmp` 日志
  - 改动要点：按 §5.4 执行 8 条命令；任何 hard-stop 立即停。
- **Step 5：首批 research 落盘并停止汇报**
  - 改动文件：`specs/004-m3-memory-offline/research.md`
  - 改动要点：按 §5.6 追加；不得自动进入第二批或生产适配。
- **Step 6（条件步骤）：第二批**
  - 只有满足 §5.5 全部冻结使用规则才执行；否则严禁使用剩余额度。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 离线测试矩阵（全部 fake transport/manual clock，禁止真实网络/真实 sleep）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- | :--- |
| `MemoryTextProbeTests.swift` | CLI 正例/兼容 | 默认、production/merge-aware/merge-aware-strict/merge-aware-strict-v2/merge-aware-strict-example、大小写变体、重复最后生效 | 默认 `.production`；五个 raw value 精确归一；usage 含完整五值列表；既有 thinking/default/max-calls/only 行为不变 |
| `MemoryTextProbeTests.swift` | CLI 反例 | `--prompt-variant` 缺值、非法值（至少 `strict`、`merge`、`foo`、`off`、`mergeaware`、`merge-aware-example`、`merge-aware-strict-v3`）、未知 `--key` | 精确 `missingValue/invalidValue/unknownOption`；invalid reason 与 §5.1 逐字一致；不接受 secret 参数 |
| `MemoryTextProbeTests.swift` | production 兼容回归 | `.production` 与省略 variant 构造 P5/P6 | system/user 与 `MemoryMaintenance.request` 逐字一致；body 顶层 key 仍恰好 `model,messages,response_format`；hash 精确保持 `f06c3e61037a0dad`/`2744775bf8ebf35a` |
| `MemoryTextProbeTests.swift` | variant replacement/example 正例 | 五个 variants × P5；关键 variants × P7 rolling | user 逐字相同；各 system 精确等于按 §5.2 对 production system 的替换结果；strict-v2 含 v2 rule 且不含原 rule3 replacement；example 恰好含一次 `syntheticUpdateExample` 且 production/strict-v2 不含；P7 suffix 仍在末尾 |
| `MemoryTextProbeTests.swift` | hash 精确回归 | 五个 variants × P5/P6 prepare | hash prefix 精确等于 §5.2 表；长度 16；任意两 variant hash 不同 |
| `MemoryTextProbeTests.swift` | wire invariant | 五个 variants × thinking off | body 顶层 key 恰好 `model,messages,response_format,enable_thinking`；`enable_thinking == false`；无 `extra_body/reasoning_effort/thinking_budget/chat_template_kwargs/stream/temperature/max_tokens/max_completion_tokens/top_p/presence_penalty` |
| `MemoryTextProbeTests.swift` | P10 边界 | `merge-aware-strict-v2` 与 `merge-aware-strict-example` 构造 P10 | model 仍为 invalid probe model；variant system 应用且无特殊豁免 |
| `MemoryTextProbeTests.swift` | report 正例/脱敏 | 两个新 variant fake report，嵌 fake key/summary/fact/reasoning canary | header raw value 精确；`Semantic Rules` 不变；不含 key、Bearer、prompt、summary/fact/reasoning 原文；脱敏尾部不变 |
| `MemoryTextProbeTests.swift` | CLI 离线端到端 | fake transport 运行 `--only P5 --max-calls 1 --thinking off --prompt-variant merge-aware-strict-example` | exit0；恰好 1 次 send；捕获 body system 为 example variant、含 false；stdout 有 variant/header/sem diag/脱敏尾部，无 canary/secret |
| `MemoryTextProbeTests.swift` | scorer/兼容回归 | 既有 S1/S2/S3/rolling、取消、超时、P8/P11、schema、usage、CLI 缺凭证用例 | 除新增 enum/usage/header raw value 覆盖外全部保持；无真实网络/真实 sleep/真实环境变量值 |

#### 7.2 本轮快速离线门禁（用户批准的临时精简门禁）

```bash
# 1. 目标测试
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter MemoryTextProbeTests

# 2. mm-probe 可执行产物编译（真实矩阵前必须重跑）
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift build --disable-sandbox --product mm-probe

# 3. 补丁格式
cd ../..
git diff --check
```

如编译/测试暴露跨模块疑点，可追加 targeted regression：

```bash
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter 'ProviderInfrastructureTests|MockTextLLMProviderTests|MemoryMaintenanceTests|FactMergerTests'
```

本轮快速实验**不要求每次**跑全量 `swift test` 或 xcodebuild；这是用户明确批准的临时偏差。最终候选/实验收口前必须补：全量 `swift test --disable-sandbox`、App Debug/Release iOS Simulator build、统一 task-review-loop、`git diff --check` 与仓库状态核对。

### 8. 项目附加产出要求

- research 追加要求见 §5.6；只追加，不改写历史段落。
- 本快速迭代阶段不更新 `docs/HANDOFF_LEDGER.md`、不更新 `docs/CODEBASE_MAP.md`、不勾选 `specs/004-m3-memory-offline/tasks.md`。
- 若最终形成候选并由用户确认进入收口，必须先补统一 review 与完整门禁，再按项目收口规则同步 ledger/map（如需）并由用户决定是否提交。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：私有 helper 命名、测试局部 fixture 拆分、注释与格式调整；不得改变 CLI/prompt variant/semantic/report/matrix/隐私契约。
- **必须立即停工上报**：
  1. production prompt source rule 无法恰好唯一替换，或 §5.2 冻结 hash 与逐字实现不一致；
  2. 需要修改文件改动表之外的文件，尤其 `MemoryMaintenance`、`FactMerger`、生产合同、App、`ProbeRunner.swift`、`ProbeReport.swift`、tasks、map/ledger；
  3. 想放宽 S2/S3 scorer、删除 forbidden/negative 条件、扩宽 accepted key/date 判定，或改写历史 v1/v2 结论；
  4. 想新增 `--repeat`、runner 自动重试/并发、额外 probe、首批第 9 次或全轮第 17 次真实调用、采样/seed/cache/其他 thinking 参数；
  5. 需要读取 `.zshrc`/Keychain/环境变量值但授权边界不清，或需要将 Key 放入命令参数/日志/fixture/report/research；
  6. 真实执行出现 §5.4 hard-stop，或任一结果表明 report/log/research 泄漏 secret/原文；
  7. 想在首批后直接使用第二批额度而没有 §5.5 的事前固定记录；
  8. 想把本轮“暂缓 review loop”解释成永久豁免，或在无候选验证/统一 review 前修改生产 prompt 或接线生产。

停止时保留已获得的 partial report 与精确停止原因；未执行次数自动冻结，不得转为其他实验。

---

## 第二批快速迭代记录（2026-12-05）

### 首批依据

首批 8/8 完成，无 hard-stop、无泄漏、无 reasoning 反证；`merge-aware-strict-v2` 与 `merge-aware-strict-example` 均在 S2/S3 达到 2/2 小样本通过证据。按执行单判定口径，`merge-aware-strict-v2` 因 prompt 更短且不带 few-shot 示例污染风险，作为第二批唯一优先臂。首批逐格证据已追加至 `specs/004-m3-memory-offline/research.md` 的“prompt fast iteration 首批矩阵”节。

### 用户当场确认的固定矩阵

用户已确认使用剩余 8 次执行以下固定矩阵。仍为 qwen3.8-flash + `--thinking off` + probe-only；每条 single-call/serial/no retry；不修改 scorer、样本、生产 prompt、`MemoryMaintenance` 或 `FactMerger`；不新增 variant。总硬上限仍为本轮新增 16 次 / ¥0.08，第二批 operational cap 为 8 次 / 按同一公开原价粗估 ¥0.04，先到先停。

固定命令模板（均在 `Packages/MiniMateKit` 下执行，凭证只注入子进程环境）：

```bash
.build/debug/mm-probe memory-text --only <P2|P5|P6|P7> --max-calls 1 --timeout-s 30 --thinking off --prompt-variant merge-aware-strict-v2
```

执行顺序固定为 8 条彼此独立、串行的单调用命令；不得新增第 9 次、不得 runner repeat/自动重试、不得因边界结果补跑：

| 次序 | variant | probe/sample | repetition | 日志名 `/tmp/minimate-m3-promptfast2-...` |
| ---: | :--- | :--- | ---: | :--- |
| 1 | `merge-aware-strict-v2` | P5/S2 | 3 | `01-merge-aware-strict-v2-p5-r3.log` |
| 2 | `merge-aware-strict-v2` | P6/S3 | 3 | `02-merge-aware-strict-v2-p6-r3.log` |
| 3 | `merge-aware-strict-v2` | P5/S2 | 4 | `03-merge-aware-strict-v2-p5-r4.log` |
| 4 | `merge-aware-strict-v2` | P6/S3 | 4 | `04-merge-aware-strict-v2-p6-r4.log` |
| 5 | `merge-aware-strict-v2` | P2/S1 | 1 | `05-merge-aware-strict-v2-p2-r1.log` |
| 6 | `merge-aware-strict-v2` | P2/S1 | 2 | `06-merge-aware-strict-v2-p2-r2.log` |
| 7 | `merge-aware-strict-v2` | P7/S4 | 1 | `07-merge-aware-strict-v2-p7-r1.log` |
| 8 | `merge-aware-strict-v2` | P7/S4 | 2 | `08-merge-aware-strict-v2-p7-r2.log` |

凭证 wrapper、exact-key scan、日志脱敏与 hard-stop 规则沿用 §5.4；任一 hard-stop 立即停，不因 semantic fail 停止或重试。第二批结束后立即停止真实调用，并按 §5.6 在 research 末尾追加新节。即使全部通过，也只构成更广 probe 级候选证据；仍禁止生产适配，后续生产 prompt 修改、完整门禁与统一 review 必须另起/补充执行单。

---

## 第三轮扩展验证记录（2026-12-05）

### 第二批依据与用户授权

第二批显示 `merge-aware-strict-v2` 扩展口径不稳定：S2/S3 累计各 3/4，rolling S4 2/2，但 S1 positive control 0/2；failure mode 包括 `same-key-obsolete`、piano/uncertain 过抽、S1 cat hit 缺失与 obsolete 不稳定。首批 `merge-aware-strict-example` 仅在 S2/S3 各 2/2，尚未验证 S1/S4。用户已明确授权下一轮新增 **16 次真实调用 / ¥0.08**，仍是 qwen3.8-flash + `--thinking off` + probe-only；凭证纪律不变。

### 第三轮设计决策

1. 保留并扩展验证既有 `merge-aware-strict-example`，不修改其 prompt。
2. 新增一个 probe-only variant：`compact-contract`。它不再在 production prompt 上做长规则拼接，而是用下面的完整 system prompt 替换非 rolling system；rolling 时仍逐字追加 `仅生成summary，facts与obsolete为空` 作为最后后缀。user、样本、schema、wire 参数均不变。

```text
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户明确表达的否定偏好仍是用户事实，但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认没有输出未决定事项或已替换旧值。
```

`compact-contract` 冻结 hash prefix：P2/S1 `70e3fe8709aee3d6`，P5/S2 `d1f874815818ba46`，P6/S3 `4f1861faff1dc169`，P7/S4 `bf7d190526415dea`。

3. 零真实调用先增强 S1 controlled diagnostics，但**不得改变 pass/fail 判定**：在现有 `v2-production-merge` 结果中只允许新增以下诊断 code：`missing-cat-name`、`missing-cat-age`、`missing-spicy-obsolete`、`digit-age-candidate`、`merged-cat-fact`。这些 code 用于区分缺失、obsolete miss、数字格式或合并事实疑点；不得放宽 scorer，不得渲染 fact/key/content 原文。
4. 本轮仍不改生产 prompt、`MemoryMaintenance`、`FactMerger`、样本、schema、runner 或真实矩阵外参数。

### 用户当场确认的固定 16 次矩阵

每条仍 single-call/serial/no retry；顺序固定如下。不得新增第 17 次、不得因边界结果补跑。第三批 operational cap 为 16 次 / 按公开原价粗估 ¥0.08，先到先停。

| 次序 | variant | probe/sample | repetition | 日志名 `/tmp/minimate-m3-promptfast3-...` |
| ---: | :--- | :--- | ---: | :--- |
| 1 | `merge-aware-strict-example` | P2/S1 | 1 | `01-merge-aware-strict-example-p2-r1.log` |
| 2 | `compact-contract` | P2/S1 | 1 | `02-compact-contract-p2-r1.log` |
| 3 | `merge-aware-strict-example` | P5/S2 | 1 | `03-merge-aware-strict-example-p5-r1.log` |
| 4 | `compact-contract` | P5/S2 | 1 | `04-compact-contract-p5-r1.log` |
| 5 | `merge-aware-strict-example` | P6/S3 | 1 | `05-merge-aware-strict-example-p6-r1.log` |
| 6 | `compact-contract` | P6/S3 | 1 | `06-compact-contract-p6-r1.log` |
| 7 | `merge-aware-strict-example` | P7/S4 | 1 | `07-merge-aware-strict-example-p7-r1.log` |
| 8 | `compact-contract` | P7/S4 | 1 | `08-compact-contract-p7-r1.log` |
| 9 | `merge-aware-strict-example` | P2/S1 | 2 | `09-merge-aware-strict-example-p2-r2.log` |
| 10 | `compact-contract` | P2/S1 | 2 | `10-compact-contract-p2-r2.log` |
| 11 | `merge-aware-strict-example` | P5/S2 | 2 | `11-merge-aware-strict-example-p5-r2.log` |
| 12 | `compact-contract` | P5/S2 | 2 | `12-compact-contract-p5-r2.log` |
| 13 | `merge-aware-strict-example` | P6/S3 | 2 | `13-merge-aware-strict-example-p6-r2.log` |
| 14 | `compact-contract` | P6/S3 | 2 | `14-compact-contract-p6-r2.log` |
| 15 | `merge-aware-strict-example` | P7/S4 | 2 | `15-merge-aware-strict-example-p7-r2.log` |
| 16 | `compact-contract` | P7/S4 | 2 | `16-compact-contract-p7-r2.log` |

实施后至少重跑快速离线门禁：`MemoryTextProbeTests`、`swift build --disable-sandbox --product mm-probe`、`git diff --check`；真实执行必须由同一源码重建二进制。凭证 wrapper、exact-key scan、日志脱敏与 hard-stop 规则沿用 §5.4；任一 hard-stop 立即停，不因 semantic fail 停止或重试。结束后立即停止真实调用并在 research 末尾追加新节。即使出现全 pass，也只构成 probe 级候选证据；生产适配、生产 prompt 修改、完整门禁与统一 review 仍须另行收口。

---

## 第四轮 compact-v2 设计记录（2026-12-05，真实矩阵待授权）

### 第三轮依据

第三轮显示：`merge-aware-strict-example` S2 累计 4/4 但 S1 0/2、S3 累计 3/4、rolling 1/2，不是稳定候选；`compact-contract` input tokens 更低且 S2 2/2，但 S1/S3/rolling 各 1/2。新增 S1 diagnostics 表明至少一个 compact S1 失败不是 digit-age scorer 问题，而更可能是 key 偏离/合并事实形态；S3 的 facts=1 但 cilantro hit=0 也需要区分 key 偏离还是否定词缺失。rolling 偶发 unexpected facts/obsolete，说明“完整抽取契约 + 末尾反向 suffix”不够可靠。

### 零真实调用设计（可先实施）

1. 继续只增强 controlled diagnostics，不改变 pass/fail：
   - S1 新增 `cat-key-deviation`：内容命中猫名/年龄线索但 key 不在 accepted cat keys 时的脱敏提示；
   - S3 新增 `cilantro-key-deviation` 与 `cilantro-negative-missing`：区分香菜 key 偏离与否定词缺失；
   - 上述 codes 不进入 forbidden evidence subset，不渲染 fact/key/content 原文。
2. 新增 probe-only variant `compact-contract-v2`。非 rolling system 逐字为：

```text
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
规则：
1. summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
2. facts：只抽取用户本人明确表达、之后可能有用的事实；一条 facts 只描述一个属性、偏好、关系或事件；每条一句话；为每条给出 category 与 key。category 只能是 profile / preference / relationship / event / other；key 用小写英文点分路径表示主题，必须具体到对象或事项，如 pet.cat.name、study.exam。
3. 已知事实更新：如果对话为某个已知事实提供新值或更正，必须在 facts 中逐字沿用该已知事实的原 key，输出完整新事实；不得改写 key、创建相近 key 或残留旧值。facts 和 obsolete 不得包含同一个 key。
4. obsolete：只有当已知事实被用户明确否定、停止或改掉，且对话没有提供替代值时，才列出该事实的原 key。
5. 过滤：不要抽取助手关于自身的内容；不要猜测；不要把用户尚未决定、假设性或未来可能发生的事情抽取为事实；用户明确表达的否定偏好仍是用户事实，且 key 必须具体到被否定的对象；但如果它是在否定、停止或改掉某个已知事实，则按规则 4 处理，不重复抽取为新事实。
6. 输出前检查：确认 facts 与 obsolete 没有重复 key；确认 key 具体到对象或事项；确认没有输出未决定事项或已替换旧值。
```

rolling 时不再在完整抽取契约末尾追加反向 suffix，而逐字使用专用 summary-only system：

```text
你是对话记忆整理助手。根据给出的对话记录与已知事实，只输出 JSON，不要输出任何其他内容。
本轮只需要 summary：用第三人称概括这段对话，不超过 200 字，保留情绪与重要事件。
facts 必须是空数组；obsolete 必须是空数组；不要抽取、更新或废弃任何事实。
```

`compact-contract-v2` 冻结 hash prefix：P2/S1 `9c30414efd2b703c`，P5/S2 `bc8965f6220be9c4`，P6/S3 `2923a5e727b51290`，P7/S4 `a3f6f6f7a7eb6605`。

3. 仍不改生产 prompt、`MemoryMaintenance`、`FactMerger`、样本、schema、runner 或 semantic pass/fail 规则。默认 variant 仍是 production。

### 待用户授权的固定矩阵建议

建议第四轮只测 `compact-contract-v2`，S1/S2/S3/S4 × 3 repetitions，共 12 次；理由：前两轮 2/2 多次被第三次/扩展样本打破，2 次重复不足以筛掉偶发失败。预算建议 12 次 / 按公开原价粗估 ¥0.06，实际按第三轮量级预计低于 ¥0.01。**在用户当场确认前不得真实调用。** 若用户确认，执行前必须把 exact order、日志名与费用护栏追加到本节；执行后立即停止并追加 research。

#### 用户当场确认的第四轮固定矩阵（2026-12-05）

用户已授权第四轮 **12 次真实调用 / ¥0.06** 硬上限；仍只测 qwen3.8-flash + `--thinking off` + probe-only `compact-contract-v2`。每条 single-call/serial/no retry；不得新增第 13 次、不得因边界结果补跑。凭证 wrapper、exact-key scan、日志脱敏与 hard-stop 规则沿用 §5.4；任一 hard-stop 立即停，不因 semantic fail 停止或重试。

固定命令模板（均在 `Packages/MiniMateKit` 下执行，凭证只注入子进程环境）：

```bash
.build/debug/mm-probe memory-text --only <P2|P5|P6|P7> --max-calls 1 --timeout-s 30 --thinking off --prompt-variant compact-contract-v2
```

| 次序 | variant | probe/sample | repetition | 日志名 `/tmp/minimate-m3-promptfast4-...` |
| ---: | :--- | :--- | ---: | :--- |
| 1 | `compact-contract-v2` | P2/S1 | 1 | `01-compact-contract-v2-p2-r1.log` |
| 2 | `compact-contract-v2` | P5/S2 | 1 | `02-compact-contract-v2-p5-r1.log` |
| 3 | `compact-contract-v2` | P6/S3 | 1 | `03-compact-contract-v2-p6-r1.log` |
| 4 | `compact-contract-v2` | P7/S4 | 1 | `04-compact-contract-v2-p7-r1.log` |
| 5 | `compact-contract-v2` | P2/S1 | 2 | `05-compact-contract-v2-p2-r2.log` |
| 6 | `compact-contract-v2` | P5/S2 | 2 | `06-compact-contract-v2-p5-r2.log` |
| 7 | `compact-contract-v2` | P6/S3 | 2 | `07-compact-contract-v2-p6-r2.log` |
| 8 | `compact-contract-v2` | P7/S4 | 2 | `08-compact-contract-v2-p7-r2.log` |
| 9 | `compact-contract-v2` | P2/S1 | 3 | `09-compact-contract-v2-p2-r3.log` |
| 10 | `compact-contract-v2` | P5/S2 | 3 | `10-compact-contract-v2-p5-r3.log` |
| 11 | `compact-contract-v2` | P6/S3 | 3 | `11-compact-contract-v2-p6-r3.log` |
| 12 | `compact-contract-v2` | P7/S4 | 3 | `12-compact-contract-v2-p7-r3.log` |

执行后立即停止真实调用并在 research 末尾追加新节。即使 12/12 semantic pass，也只构成较强 probe 级候选证据；生产适配、生产 prompt 修改、完整门禁与统一 review 仍须另行收口。

---

## 复审闭环记录（最终统一复审时追加）

本轮快速 prompt 实验按用户明确指令暂不逐轮唤起 task-review-loop；该偏差仅限本轮实验。最终候选/实验收口前必须补统一复审、完整门禁与验收证据，并记录于此。

### 统一复审闭环记录（2026-12-05）

- Round 1：标准档，独立只读 reviewer（SWE-2.1 High 档位通道）；送审整树快照 `T_CUR=1b1cf2c68a6985be9fce1bd14f081fd4e947c5c3`，复审后重算一致，真实暂存区 hash 未变。
- 结果：阻断项 0，一致通过；未发现 secret/原文泄漏、隐藏真实调用、scorer 移动球门、生产接线或过度宣称。
- 非阻断遗留 3 项：① 可后续补齐执行单字面提到的个别 CLI variant 端到端/反例拼写；② 既有 TTSNetworkProbe 两个测试首次全量运行出现时间敏感失败、复跑通过，需单独治理非确定性；③ `.devin/agents/designer.md` 的 High/XHigh pin 漂移需收口时由用户确认是否保留。
- 最终门禁实测：`MemoryTextProbeTests` 44/44 通过；全量 `swift test --disable-sandbox` 复跑 477 项通过、0 失败（首次仅既有 TTS 时间敏感失败）；`mm-probe` build 通过；App Debug/Release iOS Simulator build 均 `BUILD SUCCEEDED`；`git diff --check` 通过。
- 审查限制：reviewer 后台环境无法独立复跑 swift/git 快照命令，其结论基于当前源码、定向 diff、最终日志、12 份第四轮真实调用日志与 research 数字交叉核验；主会话已完成快照一致性核验。
