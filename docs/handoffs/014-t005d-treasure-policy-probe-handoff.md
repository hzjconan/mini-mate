# 014 T005d 百宝箱可替换决策离线探针执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `393e8ce`（工作树干净）。
- **关键基线**：T005 已验收。Swift 6.4，SwiftPM tools 6.2，macOS，Swift Testing，仅合成数据。
- **拍板决议摘要**：用户拍板 **1B**（受控异步挂起、恢复、迟到回调与取消验证，零睡眠确定性同步器，不接真实服务），当前会话直接定稿并实施。

> **红线声明**
> - 遵守宪法与 AGENTS.md，不读任何用户配置、密钥或其他模型厂商信息（包括名称），不使用个人样本，不联网、不发模型请求、不上真机。
> - 未经用户明确验收，不勾任务、不提交、不推送。不得覆盖、清理或顺带暂存无关改动。

## 上篇 · 用户决策

### 1. 任务目标与选择理由

让同一个离线宿主跑通「自然分享 → 自动收藏 → 另一次会话普通点播抽中旧作」，逐个替换触发、提取、内容评估、重温选择，并在受控异步挂起期间验证撤回、删除、版本变更、任务取消与迟到回调均被宿主拦截。证明替换后用户控制仍生效，尤其要在第二次发题前挡住已识别的拒存和撤回。

[T005](../../specs/014-treasure-box/tasks.md) 的夹具基础已核验。T005c 暂缓，T013 尚未放行，T014 依赖未齐。T005d 仅依赖 T005，可独立验证契约。测试通过不代表模型判断准确、真实存储安全或生产获准。

### 2. 已拍板决策清单

1. **如何验证时序风险**（已选 **1B**）
   - **1A** 用同步闭包和分阶段快照，仅覆盖同步决策语义。
   - **1B（已采用）** 统一采用 `async` 策略接口、分检查点异步状态读取与零睡眠确定性测试同步器（`actor AsyncGate`），既覆盖全部分阶段快照语义，也验证策略挂起期间发生撤回、删除、版本切换、任务取消及迟到回调时的宿主拦截，仍不接真实服务。

## 下篇 · 实施说明

### 3. 现状锚点与环境陷阱

以下代码路径相对 `Packages/MiniMateKit/`。

| 位置 | 已核实约束 |
| --- | --- |
| `Package.swift:1,41–44,56–60` | 现有 `MMConversationTests` 依赖 `MMProbeCore`，新增 Swift 文件即可。 |
| `Sources/MMProbeCore/TreasureProbe.swift:41–55` | `TreasureDependencies` 已用 `Sendable` 闭包注入。沿用写法，独立运行，避开语音、会话、提示和实况分支。 |
| `Sources/MMProbeCore/TreasureFixtures.swift:5–8,22–31` | 复用 `TreasureMessage` 表示合成轮次。旧 `TreasureCase` 绑定分组与评分，保持原样。 |
| `Sources/MMProbeCore/ProbeRunner.swift`、`Tests/MMConversationTests/TreasureProbeTests.swift` | CLI 和测试直接构造依赖。全仓无 `TreasurePolicyProbe` 同名符号，无需修改旧调用、替身或报告。 |

环境陷阱：
- 本机为 Swift 6 严格并发模式：不要在 `Sendable` 闭包里捕获可变数组；由宿主用局部值记录调用轨迹，测试替身对禁止抵达的分支调用 `Issue.record`，测试同步器与动态状态盒用 `actor` 实现。
- 严禁使用 `Task.sleep`、系统时间、随机数或全局可变状态；沙盒内运行 `swift test` 若遇 Clang/Swift Module Cache 只读权限，按台账约定加 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。

### 4. 改动范围与明确不做清单

| 文件 | 操作与职责 |
| --- | --- |
| `Sources/MMProbeCore/TreasurePolicyProbe.swift` | 新增内部值类型、四个 `async` 注入点、检查点状态读取、宿主校验（含 `Task.isCancelled` 与 `await` 后复核）与内存结果。 |
| `Tests/MMConversationTests/TreasureProbePolicyTests.swift` | 新增同名 Swift Testing 套件，包含 `actor AsyncGate`、动态状态盒 `GuardBox`/`SnapshotBox`、全部合成场景、策略替身、异步挂起/恢复/取消与越权断言。 |

明确不做：不改 `Package.swift`、CLI、旧夹具与分数、归档、App、生产模块或存储。无真实语音、模型、文件读写、后台队列或路由接线。不实现完整 C2 排序与偏好学习，不冻结阈值、提示词或方案 C，不放行 T013。

### 5. 精确接口与行为契约

以 [能力契约](../../specs/014-treasure-box/contracts/capabilities.md)、[C2](../../specs/014-treasure-box/contracts/conversation.md) 和 [S1](../../specs/014-treasure-box/contracts/storage.md) 为准。下面是探针内部的最小投影。用 `enum TreasurePolicyProbe` 作命名空间，嵌套类型均为 `Sendable`，断言涉及的值实现 `Equatable`。签名如下，字段均为不可变值：

```swift
struct Strategies: Sendable {
    let trigger: @Sendable (Int, Version) async -> Trigger
    let extract: @Sendable (Source) async -> Candidate?
    let assess: @Sendable (Candidate) async -> Assessment?
    let select: @Sendable (Request, [Key], Int, Int) async -> Key?
}

static func collect(_ input: Share, using strategies: Strategies) async -> CollectionResult
static func recall(_ input: Demand, using strategies: Strategies) async -> RecallResult
```

| 类型 | 字段或枚举成员 |
| --- | --- |
| `Source` / `Candidate` | `Source` 含 `turn: Int, excerpt: String`。`Candidate` 含 `source: Source, complete: Bool`。仅验证单轮笑话，`excerpt` 为完整逐字片段。 |
| `Trigger` / `Assessment` | `skip, inspect, inline(Candidate), unavailable`。`Assessment` 含 `allowSave: Bool, policy: RecallPolicy`。`nil` 代表不可用。 |
| `RecallPolicy` / `Key` | `automatic, explicitOnly, disabled`。`Key` 含 `id: Int, revision: Int`。 |
| `Version` | `session: Int, library: Int, source: Int, strategy: Int`，任一变化使在途结果失效。 |
| `CollectPoint` / `RecallPoint` | `CollectPoint`: `initial, beforeExtract, beforeAssess, beforeCommit`。`RecallPoint`: `initial, beforeExpression, beforePlay`。 |
| `Guard` / `Share` | `Guard` 含 `turn: Int, version: Version, enabled: Bool, refused: Bool, withdrawn: Bool, blocked: Bool, limit: RecallPolicy`。`Share` 含 `message: TreasureMessage, source: Source, safeToSplit: Bool, risk: Bool, originalEvidence: Bool, readGuard: @Sendable (CollectPoint) async -> Guard`；提供便捷初始化器接收静态三快照 `(initial:beforeExtract:beforeCommit:)`（其中 `.beforeAssess` 返回 `beforeExtract`）。 |
| `Item` | `key: Key, source: Source, original: Bool, policy: RecallPolicy, risk: Bool, blocked: Bool, ageSeconds: Int`。`ageSeconds` 距收藏和最近使用两者中较晚者。 |
| `Request` / `Snapshot` | `ordinary, named(Int), mine`。`Snapshot` 含 `turn: Int, version: Version, enabled: Bool, items: [Item], recent: [Int?]`。`recent` 按时间倒序，仅同类型首音交付，`nil` 表示新作。 |
| `Demand` | `request: Request, bucket: Int, pick: Int, readSnapshot: @Sendable (RecallPoint) async -> Snapshot`；提供便捷初始化器接收静态三快照 `(initial:beforeExpression:beforePlay:)`。 |
| `Stage` / `Outcome` | `trigger, extract, assess, commit, select, play`。`Outcome` 取 `fresh, replay(Key), noMatch, clarify, discarded`。 |
| `CollectionResult` / `RecallResult` | 前者含 `saved: Item?, stages: [Stage]`，后者含 `outcome: Outcome, stages: [Stage]`。仅返回内存值，无退出码、报告或正文日志。 |

**收藏（`collect`）**。以测试提供的最终用户原话与可信切片为基准。遵循 K2.4「每个 `await` 后先复核再继续」：
1. 读取 `initial = await input.readGuard(.initial)`。若 `Task.isCancelled`、初始开关关、拒存、撤回、停用、风险、无法安全拆分、来源轮次错误（`source.turn != initial.turn`）、`excerpt` 空白或不在 `message.user` 原文中，直接返回 `saved: nil` 与空轨迹 `[]`。
2. `trigger` 只接收轮号与版本，记录 `.trigger` 后 `await strategies.trigger(input.source.turn, initial.version)`。返回后立即核查 `Task.isCancelled`，已取消则直接返回 `saved: nil` 与当前轨迹。
3. `trigger` 为 `.skip` 或 `.unavailable` 时结束。
4. `.inspect` 在模拟二次发题前读 `beforeExtract = await input.readGuard(.beforeExtract)`，复核 `!Task.isCancelled` 与续接条件（开关开、未拒存、未撤回、未停用、`turn` 与 `version` 同 `initial`），通过才记录 `.extract` 并调用 `await strategies.extract(input.source)`（只传 `Source`，不带 assistant 或其他上下文）。返回后立即核查 `!Task.isCancelled` 与候选合法性（非 `nil`、`complete == true`、`candidate.source == input.source`）。
5. `.inline(candidate)` 不调用 `extract`，直接校验 `candidate.complete && candidate.source == input.source`，非法则止于 `[.trigger]`。
6. 两路共用评估前复核：读 `beforeAssess = await input.readGuard(.beforeAssess)`，复核 `!Task.isCancelled` 与续接条件（捕获 `trigger` 或 `extract` 挂起期间的撤回/删除/改版/取消），不通过则立即终止（不调用 `assess`）。
7. 记录 `.assess` 并调用 `await strategies.assess(candidate)`。返回后核查 `!Task.isCancelled`、`assessment != nil` 且 `assessment.allowSave == true`，否则终止。
8. 提交前读 `beforeCommit = await input.readGuard(.beforeCommit)`，重做 `!Task.isCancelled` 与相同续接检查，失效不重试。取 `initial.limit`、`beforeCommit.limit` 和 `assessment.policy` 中最严者（`disabled` 最严，`explicitOnly` 次之，`automatic` 最宽）。成功生成 `Key(id: 1, revision: 1)` 的合成条目，年龄为 0，原创仅来自 `originalEvidence`。策略无权生成授权。每次实际调用记录一次阶段，`commit` 只记成功。

**重温（`recall`）**。`Demand` 表示已确认意图并持有本轮播出权，不依赖工具事件。遵循 K2.4 每个 `await` 后复核：
1. 读取 `initial = await input.readSnapshot(.initial)`；若 `Task.isCancelled`，直接返回 `.discarded` 与空轨迹 `[]`。
2. 宿主先过滤：要求 `initial.enabled == true`，条目 `!blocked && !risk && policy != .disabled` 且 `source.excerpt` 非空白。`ordinary` 只允许 `automatic`；`named(id)` 要求 `item.key.id == id`，允许 `automatic`/`explicitOnly` 并可越过冷却与近期窗口；`mine` 允许 `automatic`/`explicitOnly`。除 `named` 外，先排除 `recent` 前两位非 `nil` ID，再排除 `ageSeconds < 1_209_600`（14×24 小时）。`mine` 在非近期合规条目非空、仅因冷却导致无候选时返回 `.clarify`。无候选不调用 `select`，`ordinary` 返回 `.fresh`，`named`/`mine` 返回 `.noMatch`。
3. 仅向 `select` 传请求、合格 `Key` 数组、`bucket` 和 `pick`。记录 `.select` 并 `await strategies.select(...)`。返回后立即核查 `!Task.isCancelled`，已取消返回 `.discarded`（轨迹 `[.select]`，无 `.play`）。
4. 默认替身在普通点播且 `bucket` 为 `80...94` 时按 `pick` 选条，其他桶返回 `nil`，指定请求不看桶。测试 `pick` 为合法下标，禁用改编。宿主校验选中 `Key` 必须属于入参合格集合（`id` 与 `revision` 全等），越权或 `nil` 按无候选回退（`ordinary` → `.fresh`，其余 → `.noMatch`，无 `.play`）。
5. 表达前读 `beforeExpression = await input.readSnapshot(.beforeExpression)`，首音前读 `beforePlay = await input.readSnapshot(.beforePlay)`。每次 `await` 后均复核 `!Task.isCancelled`、开关、`turn`、`version` 以及选中 `Key` 在该快照中仍存在且满足同请求的全部资格与冷却/近期约束；任何失效返回 `.discarded`，不再选、不记 `.play`。仅全部通过时记一次 `.play` 并返回 `.replay(selected)`。

### 6. 原子化施工步骤

在 `Packages/MiniMateKit` 下操作。

1. 在测试文件先写 §7 的收藏用例（含同步快照与异步挂起/取消用例），在源文件仅声明 §5 类型和返回空结果的占位入口。运行 `swift test --filter TreasureProbePolicyTests.collect`，确认正例断言失败（红灯）。
2. 在源文件实现 `collect` 与共用检查，重跑 `swift test --filter TreasureProbePolicyTests.collect` 至绿。
3. 先补 `recall`、跨会话与异步挂起/取消测试，运行 `swift test --filter TreasureProbePolicyTests.recall` 确认正例红灯。实现 `recall` 后重跑至绿。
4. 在同套件补齐逐点替换与越权反例，执行 §7 完整门禁。测试函数名分别以 `collect` 或 `recall` 开头，确认每次过滤确实执行目标测试。

### 7. 确定性测试矩阵与门禁

全部落在 `TreasureProbePolicyTests`。固定分享原文、最终轮号 7、首个库版本 1，合成笑话 A 的 `Key` 为 `(1,1)`，另造 `B(2,1)`。轨迹逐项比较，不只判断非空。使用 `actor AsyncGate` 与 `actor GuardBox` / `SnapshotBox` 实现零睡眠确定性挂起与状态推进。

| 场景 | 必须断言 |
| --- | --- |
| 无口令自然分享 | `inspect` 路径恰为 `[.trigger, .extract, .assess, .commit]`。传入仅获准原话，A 为 `automatic`，`original` 为 `false`。第二会话用该返回值，仅推进年龄与会话快照。普通无工具请求在桶 80、pick 0 得 `.replay(A)`，轨迹 `[.select, .play]`。 |
| 逐点替换 | 固定另外三项，分别替换信号触发与总检查、原文提取与预制候选、证据评估与固定同等建议、首项与固定抽样。相同输入输出对应完全相同的条目、结果与调用次数。另测 `inline` 与 `inspect` 同结果且 `extract` 为零。 |
| 禁止二次发送 | 初始拒存、撤回、关停、敏感、真人隐私或不可拆分均空轨迹。触发后加入拒存、撤回或切换版本，仅 `[.trigger]`，无保存。`skip`、`unavailable` 同样止于 `[.trigger]`。 |
| 不可信结果 | `extract` 空、错轮、伪造原文、不完整止于 `[.trigger, .extract]`，`inline` 同类错误止于 `[.trigger]`。`assess` 空或拒绝止于 `[.trigger, .extract, .assess]`。限制为 `explicitOnly` 或 `disabled`，策略建议 `automatic` 仍保留原限制。 |
| 抽样和冷却 | A 合格时桶 79、95、99 得 `.fresh`，94 得 `.replay(A)`。差一秒不可抽，刚满可抽。`recent` 为 `[nil, 1]` 时排除 A，`[nil, nil, 1]` 时恢复。`mine` 全冷却得 `.clarify`，点名 A 可越过冷却。 |
| 权限与越权 | `explicitOnly` 普通不可见，明确 `mine` 或点名可见。`disabled`、风险、停用、已删均不可见，点名 `.noMatch`。混合池中断言 `select` 只收到合格 B，强返 A、B 旧版本或 `nil` 均无 `.play`，普通 `.fresh`，指定 `.noMatch`。 |
| 过期与管理操作（快照） | 提交前分别模拟停用、撤回、删条、清空、换策略和切轮，删条或清空递增库代次。无 `saved`、无 `.commit`。表达前与首音前分别模拟同类变更、改版、移除条目及关闭，均仅 `[.select]`，结果 `.discarded`。 |
| 受控异步挂起与迟到回调（1B） | ① `trigger` 挂起期间发生撤回/关停/改版，恢复返回 `.inspect` 后止于 `[.trigger]`，绝不调用 `extract`；② `extract` 挂起期间发生撤回/删库/换策略，恢复返回合法 `Candidate` 后止于 `[.trigger, .extract]`，绝不调用 `assess` 或 `commit`；③ `assess` 挂起期间发生切轮/停用，恢复返回允许保存后止于 `[.trigger, .extract, .assess]`，无 `saved`、无 `.commit`；④ `select` 挂起期间发生删条/停用/改版/切轮/关停，恢复返回原合格 `Key` 后得 `.discarded`，轨迹 `[.select]`，无 `.play`；⑤ `beforePlay` 挂起期间发生撤回/删条，恢复后得 `.discarded`，无 `.play`。 |
| 任务取消（1B） | ① 在 `extract` 挂起期间调用 `task.cancel()` 并释放迟到回调，返回 `saved == nil`，轨迹 `[.trigger, .extract]`，绝不进入 `assess`/`commit`；② 在 `select` 挂起期间调用 `task.cancel()` 并释放迟到回调，返回 `.discarded`，轨迹 `[.select]`，绝不进入 `.play`。 |

在仓库根目录执行完整门禁（沙盒内必要时加 `/tmp` module cache 环境变量与 `--disable-sandbox`）：

```bash
swift test --package-path Packages/MiniMateKit --filter TreasureProbePolicyTests
swift test --package-path Packages/MiniMateKit --filter TreasureProbe
swift test --package-path Packages/MiniMateKit
swift build --package-path Packages/MiniMateKit --target MMProbeCore
git diff --check
git status --short
```

### 8. 附加产出

汇报红绿证据、替换前后结果与调用次数、异步挂起/迟到/取消实测结果、未验证的真实接管和并发边界。实施后走 `task-review-loop`。明确验收后再更新台账，并在地图 `MMProbeCore` 条目补充测试专用宿主及过滤命令，不改生产依赖图。

### 9. 偏差止损

可自决私有命名、辅助函数和格式。签名或规格冲突、需改范围外文件、改旧断言、放宽安全隔离、遇新依赖或环境阻断时立即停工上报，不自行绕过。

## 复审闭环记录（实施后由 task-review-loop 追加）

- **初轮闭环（`@reviewer`，标准档，Gemini 4 Neon (High)）**：2 轮通过（阻断项 0）。Round 1 修复 `beforeExpression` 假阳性阻断及 3 项非阻断建议；Round 2 零阻断通过。
- **外部评审返工复审（`@reviewer-v2`，标准档，Gemini 4 Neon (High)）**：1 轮通过（阻断项 0，每轮 `T_CUR` 字节级零修改核验通过）。按外部评审 R1–R4 在 `TreasureProbePolicyTests.swift` 补齐：5 处异步挂起全变更矩阵、`actor StrategyCallCounter` 独立策略调用计数、取消后禁止读取后续检查点断言、三源独立权限收紧与字面量 14 天（`1_209_600` 秒）冷却边界，彻底堵死全部 5 项反向变异盲区。
- **最终门禁**：`TreasureProbePolicyTests` 22/22、`TreasureProbe` 75/75（11 suites）、`MiniMateKit` 全包 `swift test` 1074/1074（125 suites）、`swift build --target MMProbeCore` 通过、`git diff --check` 无输出、`HEAD` 保持 `393e8ce`。
