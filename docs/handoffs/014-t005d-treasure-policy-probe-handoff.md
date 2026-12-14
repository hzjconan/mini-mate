# 014 T005d 百宝箱可替换决策离线探针执行单

- **状态**：待用户审阅拍板
- **Git 基线**：`main` @ `df1dbf0`。工作树已有实验脚本、归档和文档变更，另有同期 014 规格修订。开工前记录现场，原样保留。
- **关键基线**：T005 已验收。Swift 6.4，SwiftPM tools 6.2，macOS，Swift Testing，仅合成数据。
- **拍板决议摘要**：待用户拍板

> **红线声明**
> - 设计阶段只写本单，定稿后才施工。遵守宪法与 AGENTS.md，不读任何用户配置、密钥或其他模型厂商信息（包括名称），不使用个人样本，不联网、不发模型请求、不上真机。
> - 未经用户明确验收，不勾任务、不提交、不推送。不得覆盖、清理或顺带暂存现场改动。

## 上篇 · 用户决策

### 1. 任务目标与选择理由

让同一个离线宿主跑通「自然分享 → 自动收藏 → 另一次会话普通点播抽中旧作」，并逐个替换触发、提取、内容评估、重温选择。证明替换后用户控制仍生效，尤其要在第二次发题前挡住已识别的拒存和撤回。

[T005](../../specs/014-treasure-box/tasks.md) 的夹具基础已核验。T005c 暂缓，T013 尚未放行，T014 依赖未齐。T005d 仅依赖 T005，可独立验证契约。测试通过不代表模型判断准确、真实存储安全或生产获准。

### 2. 待用户拍板的决策清单

1. **如何验证时序风险**
   - **1A（推荐）** 用同步闭包和分阶段快照，精确插入撤回、删除及旧结果，按调用次序和结果验收。运行可重复，范围仅覆盖决策语义。
   - **1B** 增加受控异步挂起和恢复测试，验证迟到回调。需在 §4–7 加入测试同步器、异步接口及取消用例，仍不接真实服务。

## 下篇 · 实施说明

### 3. 现状锚点与环境陷阱

以下代码路径相对 `Packages/MiniMateKit/`。

| 位置 | 已核实约束 |
| --- | --- |
| `Package.swift:1,42,57–58` | 现有 MMConversationTests 依赖 MMProbeCore，新增 Swift 文件即可。 |
| `Sources/MMProbeCore/TreasureProbe.swift:41–55,418–438` | TreasureDependencies 已用 Sendable 闭包注入。沿用写法，独立运行，避开语音、会话、提示和实况分支。 |
| `Sources/MMProbeCore/TreasureFixtures.swift:5–8,22–31` | 复用 TreasureMessage 表示合成轮次。旧 TreasureCase 绑定分组与评分，保持原样。 |
| `Sources/MMProbeCore/ProbeRunner.swift:146,197`、`Tests/MMConversationTests/TreasureProbeTests.swift:9–18,208–222` | CLI 和测试直接构造依赖。全仓 Swift 调用与替身检索未发现同名新宿主，无需修改旧调用、替身或报告。 |

本机 `swift --version` 为 Apple Swift 6.4，严格并发生效。不要在 Sendable 闭包里捕获可变数组。由宿主用局部值记录调用轨迹，测试替身对禁止抵达的分支调用 `Issue.record`。不用系统时间、随机数、睡眠或全局状态。

### 4. 改动范围与明确不做清单

| 文件 | 操作与职责 |
| --- | --- |
| `Sources/MMProbeCore/TreasurePolicyProbe.swift` | 新增内部值类型、四个注入点、宿主检查与内存结果。 |
| `Tests/MMConversationTests/TreasureProbePolicyTests.swift` | 新增同名 Swift Testing 套件，放全部合成场景、策略替身和断言。 |

不改 Package.swift、CLI、旧夹具与分数、归档、App、生产模块或存储。无真实语音、模型、文件读写、后台队列或路由接线。不实现完整 C2 排序与偏好学习，不冻结阈值、提示词或方案 C，不放行 T013。

### 5. 精确接口与行为契约

以 [能力契约](../../specs/014-treasure-box/contracts/capabilities.md)、[C2](../../specs/014-treasure-box/contracts/conversation.md) 和 [S1](../../specs/014-treasure-box/contracts/storage.md) 为准。下面是探针内部的最小投影。用 `enum TreasurePolicyProbe` 作命名空间，嵌套类型均为 Sendable，断言涉及的值实现 Equatable。签名如下，字段均为不可变值，使用成员初始化器。

```swift
struct Strategies: Sendable {
    let trigger: @Sendable (Int, Version) -> Trigger
    let extract: @Sendable (Source) -> Candidate?
    let assess: @Sendable (Candidate) -> Assessment?
    let select: @Sendable (Request, [Key], Int, Int) -> Key?
}
static func collect(_ input: Share, using strategies: Strategies) -> CollectionResult
static func recall(_ input: Demand, using strategies: Strategies) -> RecallResult
```

| 类型 | 字段或枚举成员 |
| --- | --- |
| Source / Candidate | Source 含 `turn: Int, excerpt: String`。Candidate 含 `source: Source, complete: Bool`。仅验证单轮笑话，excerpt 为完整逐字片段。 |
| Trigger / Assessment | `skip, inspect, inline(Candidate), unavailable`。Assessment 含 `allowSave: Bool, policy: RecallPolicy`。nil 代表不可用。 |
| RecallPolicy / Key | `automatic, explicitOnly, disabled`。Key 含 `id: Int, revision: Int`。 |
| Version | `session: Int, library: Int, source: Int, strategy: Int`，任一变化使在途结果失效。 |
| Guard / Share | Guard 含 `turn: Int, version: Version, enabled: Bool, refused: Bool, withdrawn: Bool, blocked: Bool, limit: RecallPolicy`。Share 含 `message: TreasureMessage, source: Source, safeToSplit: Bool, risk: Bool, originalEvidence: Bool, initial: Guard, beforeExtract: Guard, beforeCommit: Guard`。 |
| Item | `key: Key, source: Source, original: Bool, policy: RecallPolicy, risk: Bool, blocked: Bool, ageSeconds: Int`。ageSeconds 距收藏和最近使用两者中较晚者。 |
| Request / Snapshot | `ordinary, named(Int), mine`。Snapshot 含 `turn: Int, version: Version, enabled: Bool, items: [Item], recent: [Int?]`。recent 按时间倒序，仅同类型首音交付，nil 表示新作。 |
| Demand | `request: Request, bucket: Int, pick: Int, initial: Snapshot, beforeExpression: Snapshot, beforePlay: Snapshot`。两个样本独立固定，分别用于分支和选条。 |
| Stage / Outcome | `trigger, extract, assess, commit, select, play`。Outcome 取 `fresh, replay(Key), noMatch, clarify, discarded`。 |
| CollectionResult / RecallResult | 前者含 `saved: Item?, stages: [Stage]`，后者含 `outcome: Outcome, stages: [Stage]`。仅返回内存值，无退出码、报告或正文日志。 |

**收藏**。以测试提供的最终用户原话与可信切片为基准。初始开关关、拒存、撤回、停用、风险、无法安全拆分、来源轮次错误、片段空白或不在 user 原文中，直接返回 nil 与空轨迹。trigger 只接收轮号与版本，extract 只接收 Source，不带 assistant 或其他上下文。trigger 为 skip 或 unavailable 时结束。inspect 在模拟二次发题前读 beforeExtract，重新检查开关、拒存、撤回、停用、轮次和数据版本，通过才调用 extract。inline 直接取候选，不调用 extract。两路共用同一校验，候选须完整且与可信 Source 全等。再执行纯本地模拟 assess，拒存或任一步无结果都终止。提交前用 beforeCommit 重做相同检查，失效不重试。取初始限制、提交限制和评估建议中最严者（disabled 最严，automatic 最宽）。成功生成 Key(1,1) 的合成条目，年龄为 0，原创仅来自 originalEvidence。策略无权生成授权。每次实际调用记录一次阶段，commit 和 play 只记成功。

**重温**。Demand 表示已确认意图并持有本轮播出权，不依赖工具事件。宿主先过滤开关、停用、风险、缺来源、已删、disabled 与请求不匹配项。ordinary 只允许 automatic。named 要求 ID 精确一致，允许 explicitOnly 并可越过冷却。mine 表示明确要求听自己分享过的内容，可含 explicitOnly。除 named 外排除 ageSeconds < 1_209_600 和 recent 前两位出现的 ID，mine 仅因冷却无候选时 clarify。无候选不调用 select，普通返回 fresh，指定返回 noMatch。

仅向 select 传请求、合格 Key 数组、bucket 和 pick。默认替身在普通点播且 bucket 为 80...94 时按 pick 选条，其他桶返回 nil，指定请求不看桶。测试 pick 为合法下标，禁用改编。宿主校验选中 Key 必须属于入参集合，越权或 nil 按无候选回退。表达前与首音前分别按当前快照重新检查轮次、Version、许可与候选资格，任何变化导致失效时 discarded，不再选、不记 play。仅成功返回 replay(Key) 并记一次 play。模拟超时用 unavailable 或 nil，模拟迟到用快照代次变化。

### 6. 原子化施工步骤

在 `Packages/MiniMateKit` 下操作。先记录 `git status --short`。

1. 在测试文件先写 §7 的收藏用例，在源文件仅声明 §5 类型和返回空结果的占位入口。运行 `swift test --filter TreasureProbePolicyTests.collect`，确认正例断言失败，编译失败不算红灯。
2. 在源文件实现 collect 与共用检查，重跑同一命令至绿。
3. 先补 recall 与跨会话测试，运行 `swift test --filter TreasureProbePolicyTests.recall` 确认正例红灯。实现 recall 后重跑至绿。
4. 在同套件逐个换策略，加入越权反例，执行下列门禁。测试函数名分别以 collect 或 recall 开头，确认每次过滤确实执行测试。

### 7. 确定性测试矩阵与门禁

全部落在 TreasureProbePolicyTests。固定分享原文、最终轮号 7、首个库版本 1，合成笑话 A 的 Key 为 (1,1)，另造 B(2,1)。轨迹逐项比较，不只判断非空。

| 场景 | 必须断言 |
| --- | --- |
| 无口令自然分享 | inspect 路径恰为 trigger → extract → assess → commit。传入仅获准原话，A 为 automatic，original 为 false。第二会话用该返回值，仅推进年龄与会话快照。普通无工具请求在桶 80、pick 0 得 replay(A)，轨迹 select → play。 |
| 逐点替换 | 固定另外三项，分别替换信号触发与总检查、原文提取与预制候选、证据评估与固定同等建议、首项与固定抽样。相同输入输出对应完全相同的条目、结果与调用次数。另测 inline 与 inspect 同结果且 extract 为零。 |
| 禁止二次发送 | 初始拒存、撤回、关停、敏感、真人隐私或不可拆分均空轨迹。触发后加入拒存、撤回或切换版本，仅 trigger，无保存。skip、unavailable 同样止于 trigger。 |
| 不可信结果 | extract 空、错轮、伪造原文、不完整止于 extract，inline 同类错误止于 trigger。assess 空或拒绝止于 assess。限制为 explicitOnly 或 disabled，策略建议 automatic 仍保留原限制。 |
| 抽样和冷却 | A 合格时桶 79、95、99 得 fresh，94 得 replay(A)。差一秒不可抽，刚满可抽。recent 为 [nil,1] 时排除 A，[nil,nil,1] 时恢复。mine 全冷却得 clarify，点名 A 可越过冷却。 |
| 权限与越权 | explicitOnly 普通不可见，明确 mine 或点名可见。disabled、风险、停用、已删均不可见，点名 noMatch。混合池中断言 select 只收到合格 B，强返 A、B 旧版本或 nil 均无 play，普通 fresh，指定 noMatch。 |
| 过期与管理操作 | 提交前分别模拟停用、撤回、删条、清空、换策略和切轮，删条或清空递增库代次。无 saved、无 commit。表达前与首音前分别模拟同类变更、改版、移除条目及关闭，均仅 select，结果 discarded。 |

在仓库根目录执行，确认新增套件实际运行、旧 TreasureProbe 夹具和 CLI 回归通过，全包失败须列明失败项和基线证据。

```bash
swift test --package-path Packages/MiniMateKit --filter TreasureProbePolicyTests
swift test --package-path Packages/MiniMateKit --filter TreasureProbe
swift test --package-path Packages/MiniMateKit
swift build --package-path Packages/MiniMateKit --target MMProbeCore
git diff --check
git status --short
```

### 8. 附加产出

汇报红绿证据、替换前后结果与调用次数、未验证的真实接管和并发边界。实施后走 task-review-loop。明确验收后再更新台账，并在地图 MMProbeCore 条目补充测试专用宿主及过滤命令，不改生产依赖图。

### 9. 偏差止损

可自决私有命名、辅助函数和格式。签名或规格冲突、需改范围外文件、改旧断言、放宽安全隔离、遇新依赖或环境阻断时立即停工上报，不自行绕过。

## 复审闭环记录（实施后由 task-review-loop 追加）
