# 004 US1：Mock 模型与真实记忆链路执行单

- **状态**：已验收收口（第一阶段已完成，第二阶段生产适配亦已由 `004-m3-us1-memory-production-handoff.md` 收口）
- **Git 基线**：`main` @ `2c5ebc6`
- **关键基线**：T001–T009已验收，Swift 6，无第三方依赖
- **已确认决议**：用户要求模型先用Mock，其余US1真实实现；下一任务专门做聊天结束后的记忆整理厂商验证；不再询问是否使用Mock
- **拍板决议摘要**：Mock与真实链路拆分已同意；本地估算仅临时长度控制，人格超参考值只记录/提示，不抛错、不裁剪、不阻断；情绪段默认150、Debug滑块最小100已获用户同意；Debug默认启用Mock且不需要-memoryMock，滑块独立于provider类型；无其他待拍板项，用户已授权继续施工
- **设计通道**：单节点designer，继承主会话配置；工具未提供可验证的精确模型名和等级

> 设计期仅修改本单及配套第二份执行单。不读取用户配置的厂商信息（包括名称）、配置数据、Keychain、环境、debug原始数据或个人声音样本；不发真实模型请求。未经用户拍板不开工；确认验收前不勾任务、不commit、不push。继承AGENTS.md与宪章全部红线，纯逻辑先测试后实现。

## 上篇：面向用户决策

### 1. 交付目标与选择理由

本轮把记忆存储、事实合并、上下文组装、情绪趋势、整理调度、原子事务、长会话重建、断线恢复与App接线做成真实实现；仅文本模型使用可成功返回JSON的确定性Mock。通过默认Debug构建启用独立持久库，既能验证真实录制与冷启动，又不会把合成记忆写进正常库。

前置T001–T009已由任务源、台账和源码核验。厂商信息不再构成本轮阻断，真实适配及真实质量验收转入[第二份执行单](004-m3-memory-provider-validation-handoff.md)。这替代此前“仅四项”与“等待T017才能设计”的未定稿草案。

| 任务 | 本轮交付 | 保留到第二份 |
| :--- | :--- | :--- |
| T010/T014 | builder和预算测试/实现 | 真实厂商上下文兼容验证 |
| T011/T015 | FactMerger四种规则及原子应用 | 真实抽取质量 |
| T012/T016 | 最近三会话MoodTrend | 真人趋势体验复验 |
| T013/T018 | 维护调度/解析/重试/事务/恢复，全部真实 | 真实服务耗时与质量 |
| T017 | 协议、成功Mock与测试脚本 | 真实厂商适配实现 |
| T019 | App初始注入、20轮rolling、断线重建 | 真实服务回归 |
| T020 | 条件不触发，复用已实现的输入转写 | 不新增端侧转写 |
| T021 | 真机Mock模式链路验收，SC-003 | 真实SC-001/SC-002与最终US1验收 |

本轮可验收工程链路，不可宣称真实回忆≥8/10或真实服务≤60秒。任务清单T017/T021保持未完成并注明拆分，不把整个US1提前勾完。

### 2. 已拍板：本地估算与真实厂商门禁

TokenEstimator仅作为临时长度控制，不能保证任何厂商真实token数。人格与标签协议完整保留；超过800或1000等本地参考数值只能记录/提示，不得抛错、裁剪或阻断启动/施工。ContextBudget.persona保留800作为诊断参考，非硬上限。事实500、摘要500、情绪默认150（Debug可调100...500）、最近四轮300继续用于确定性的本地裁剪；这些限制同样不构成真实窗口安全保证。

静态重建当前完整人格约877本地估算单位，仅作观察值，不作测试硬断言或配置故障。实施记录真实Swift计算结果和超参考提示即可，不要求人格必须容纳于800/1000。

第二份必须验证代表性中文、英文、标签及完整人格的本地估算与厂商真实计数偏差，覆盖低估、高估和有效信息保留率；实际上下文窗口、输出预留及校准算法或厂商tokenizer必须作为真实接入前硬门禁。真实供应商超限时仅削减可选记忆并有限重试，不能重复音频上传或用户轮次；具体策略经第二份探测后闭合。

### 2.1 已拍板追加：情绪预算与Debug滑块

用户已同意情绪段本地预算默认150，并在Debug记忆区提供滑块：范围100...500、步长10、默认150。值仅在组合根内存保存，重启App复位150，无磁盘配置或新服务。调节只影响下次上下文组装（新连接、手动重连或20轮重建），拖动不触发重连、模型请求、重新上传或当轮重建，其他预算保持不变。这是已授权追加，实施和复审无需再次拍板。

## 下篇：按已拍板决议施工

### 3. 现状锚点与陷阱

`Kit/`指`Packages/MiniMateKit/`。

| 位置 | 约束/复用 |
| :--- | :--- |
| `Kit/Package.swift:37` | MMMemory仅依赖MMCore；保持方向，文本协议放MMCore，Mock实现放MMConversation |
| `Kit/Sources/MMMemory/TokenEstimator.swift:1` | `estimate(_:)`含10%余量，必须复用，不能逐行估算相加 |
| `Kit/Sources/MMMemory/Models/MemoryModels.swift:91,132` | StoredSummary/StoredFact为internal；不改SwiftData字段或schema |
| `Kit/Sources/MMMemory/MemoryStore.swift:43`附近write | 唯一容器同步事务，失败rollback；新增维护提交复用此入口 |
| `Kit/Sources/MMMemory/TurnRecorder.swift:48` | flush屏障可抛错；读维护快照前必须等待成功 |
| `Kit/Sources/MMConversation/Persona.swift:137` | makeInstructions为指令唯一组装入口 |
| `Kit/Sources/MMConversation/ConversationEngine.swift:6` | SessionContext属于MMConversation；builder只处理文本 |
| `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift:117,285,3180,3346,3515`附近 | 录制回调/会话ID、重连代际、连接指令与轮次终结；新刷新钩子保持旧默认行为 |
| `App/MiniMate/AppComposition.swift:158,179,189`附近 | recorder构造、基础context及flush；本次扩展记忆接线 |
| `App/MiniMate/Screens/AvatarScreen.swift:424,730,803`附近 | 后台当前调用stop；生命周期代际与stop屏障不能回退 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:12,371`附近 | 复用现有只读预览入口 |
| `specs/003-m2-voice-conversation/research.md:75` | V7用户转写9/9；T020条件不触发；引擎2283附近已有final转写落盘 |

已全仓检索新符号和onRecordingEvent调用/mock；新类型尚不存在，录制回调调用方为组合根及RealtimeTextEngineTests。保持现有构造默认参数兼容，不改既有断言。未读取配置数据，未运行测试/构建。沙盒模块缓存参数见§7；Swift.Clock命名冲突统一写`any MMCore.Clock`。

### 4. 文件范围与Non-Goals

| 文件 | 操作/职责 |
| :--- | :--- |
| `Kit/Sources/MMCore/TextLLMProvider.swift` | 新增JSON协议与typed错误；无厂商/凭证字段 |
| `Kit/Sources/MMCore/MemoryContextRefresh.swift` | 新增刷新请求类型，避免对话模块依赖记忆模块 |
| `Kit/Sources/MMCore/SceneLifecycle.swift` | 独立复审后授权最小补充：场景状态/代际守卫，禁止旧后台stop完成后向前台安装维护过期计时器 |
| `Kit/Tests/MMCoreTests/SceneLifecycleTests.swift` | 可控stop屏障验证后台→前台、后台→前台→后台竞态 |
| `Kit/Sources/MMConversation/Text/MockTextLLMProvider.swift` | 新增成功Mock、脚本Mock与取消协作 |
| `Kit/Sources/MMMemory/ContextTypes.swift` | 新增公开值快照/预算/错误/结果；复用ContextBudget实现小型情绪预算规范化helper（对应测试放现有builder测试文件） |
| `Kit/Sources/MMMemory/SessionContextBuilder.swift` | 新增C-1–C-6及重建最近四轮预算 |
| `Kit/Sources/MMMemory/FactMerger.swift` | 新增纯函数合并计划 |
| `Kit/Sources/MMMemory/MoodTrend.swift` | 新增纯函数趋势 |
| `Kit/Sources/MMMemory/MemoryMaintenance.swift` | 新增队列、请求组装/解析、超时、重试及触发 |
| `Kit/Sources/MMMemory/MemoryStore.swift` | 新增只读快照、pending查询和原子维护提交，不改变旧方法契约 |
| `Kit/Sources/MMMemory/TurnRecorder.swift` | 新增可选提交后通知，保留单消费者与flush语义 |
| `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 可选上下文刷新钩子和安全rolling重连 |
| `App/MiniMate/AppComposition.swift` | 显式DEBUG隔离库/Mock选择，维护生命周期与context桥接；情绪预算内存值/规范化setter |
| `App/MiniMate/Screens/AvatarScreen.swift` | async构造接线、后台/前台及状态预览桥接；情绪预算读写桥接 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | Mock标记、状态、只读事实/摘要、隔离库脚本按钮及情绪预算滑块 |
| `Kit/Tests/MMMemoryTests/{SessionContextBuilderTests,FactMergerTests,MoodTrendTests,MemoryMaintenanceTests}.swift` | 新增纯逻辑/事务/屏障测试 |
| `Kit/Tests/MMConversationTests/{MockTextLLMProviderTests,RealtimeTextEngineTests}.swift` | 新增Mock与刷新/重建回归 |
| `Kit/Package.swift` | MMMemoryTests增加MMConversation/MMCore测试依赖，生产target依赖不变 |
| `specs/004-m3-memory-offline/{plan,data-model,research,quickstart}.md`与`contracts/{session-context,memory-extraction}.md` | 同步API归属、预算、Mock验收与待真实门禁 |
| `specs/004-m3-memory-offline/spec.md` | 仅SC预算口径与拆分说明，不降低真实质量标准 |
| `docs/CODEBASE_MAP.md`、本执行单 | 更新公开设施/入口与复审证据 |
| `specs/004-m3-memory-offline/tasks.md`、`docs/HANDOFF_LEDGER.md` | 用户验收后标注已完成与真实部分待办，不能勾完T017/T021 |

不做真实厂商适配/探测、泛化配置系统、T041记忆设置页与删除清空、离线引擎/短句、声音样本、资产/形象调整；不改SwiftData持久字段。不双写两个库，不迁移或清空正常库。

### 5. 精确接口与行为

#### 5.1 边界与公开值类型

新增于MMCore：

```swift
public protocol TextLLMProvider: Sendable {
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
public enum TextLLMError: Error, Sendable, Equatable {
    case unavailable, timedOut, invalidResponse
}
public enum MemoryRefreshReason: Sendable, Equatable { case rolling, reconnect }
public struct MemoryContextRefresh: Sendable, Equatable {
    public let sessionID: UUID
    public let completedTurns: Int
    public let reason: MemoryRefreshReason
    public init(sessionID: UUID, completedTurns: Int, reason: MemoryRefreshReason)
}
```

类型均import Foundation；协议实现必须响应Task取消，不把取消当JSON失败重试。MMMemory不依赖MMConversation。原拟TextLLMProvider定义位置在契约同步为MMCore，真实实现仍归MMConversation/Text。

以下公开struct均Sendable、Equatable、字段`public let`，提供与字段顺序相同、无默认值的public init（预算另列）；不公开SwiftData对象：

| 类型 | 精确字段（依次即init参数） |
| :--- | :--- |
| MemoryFactSnapshot | id: UUID, category: String, key: String, content: String, sourceSessionID: UUID, createdAt: Date, lastConfirmedAt: Date, isObsolete: Bool |
| SummarySnapshot | id: UUID, sessionID: UUID, kind: String, text: String, firstTurn: Int, lastTurn: Int, createdAt: Date |
| MoodSessionSnapshot | id: UUID, startedAt: Date, endedAt: Date?, userEmotions: [String?] |
| MemorySessionSnapshot | id: UUID, endedAt: Date?, isSummarized: Bool, turns: [RecordedTurn], summaries: [SummarySnapshot]；turns按index升序 |
| BuiltContext | extraInstructions: String?, estimatedTokens: [ContextSection: Int], droppedFactIDs: [UUID] |
| ExtractedFact | category: String, key: String, content: String |
| MemoryExtraction | summary: String, facts: [ExtractedFact], obsolete: [String] |
| FactMergePlan | facts: [MemoryFactSnapshot]（完整新集合；旧ID保留，新ID来自注入工厂） |
| MaintenanceResult | sessionID: UUID, kind: String, coveredTurns: Int, committed: Bool |

`public enum ContextSection: String, CaseIterable, Sendable { case persona, facts, summaries, mood, recentTurns }`。
`public enum ContextBuildError: Error, Sendable, Equatable { case invalidBudget }`。

```swift
public struct ContextBudget: Sendable, Equatable {
    public let persona: Int, facts: Int, summaries: Int, mood: Int, recentTurns: Int
    public init(persona: Int = 800, facts: Int = 500, summaries: Int = 500,
                mood: Int = 150, recentTurns: Int = 300)
}
public struct SessionContextBuilder: Sendable {
    public init(budget: ContextBudget = ContextBudget(), estimator: TokenEstimator = TokenEstimator())
    public func build(personaInstructions: String, facts: [MemoryFactSnapshot],
        summaries: [SummarySnapshot], currentSessionID: UUID?, moodTrend: MoodTrend?,
        recentTurns: [RecordedTurn] = []) throws -> BuiltContext
}
public struct MoodTrend: Sendable, Equatable {
    public let sessions: Int
    public let distribution: [UserEmotion: Int]
    public let dominant: UserEmotion?
    public init(sessions: Int, distribution: [UserEmotion: Int], dominant: UserEmotion?)
    public static func calculate(sessions: [MoodSessionSnapshot]) -> MoodTrend
}
public struct FactMerger: Sendable {
    public init()
    public func merge(existing: [MemoryFactSnapshot], extracted: [ExtractedFact],
        obsolete: [String], sourceSessionID: UUID, now: Date,
        makeID: @Sendable () -> UUID = { UUID() }) -> FactMergePlan
}
```

init声明需有实际函数体，此处为接口规范。公开类型放ContextTypes.swift，MoodTrend/FactMerger各归同名文件。

#### 5.2 builder与趋势

- persona使用完整`makeInstructions()`作本地估算，结果写estimatedTokens[.persona]；超过persona诊断参考值仅记录/提示，不抛错、不裁剪、不阻断。任何负预算仍抛invalidBudget（参数有效性错误），不等于人格长度超限错误。记忆段分别按本地预算裁剪，不向人格借用或反向压缩人格。提示只含估计数/参考数，不含人格或用户原文。
- facts过滤过时和空内容，按确认时间降序、profile/relationship/preference/event/other/未知类别优先级、UUID字符串升序；逐条尝试，超长跳过继续。droppedFactIDs仅包含因预算跳过的非空有效事实。
- summaries先当前会话最新rolling，再其他会话最新两个final（每会话只取最新一个）；日期降序、UUID升序决胜。未知kind/空文本过滤，nil currentSessionID不取rolling；不以第三会话补预算跳过项。
- 三段标题、情绪句及尾注逐字沿用session-context契约。六情绪中文：开心/平静/低落/疲惫/生气/焦虑。空段省略，全部空输出nil。
- 每段计数包括该段标题及前置双换行；固定尾注和其前置双换行计入第一个存在段，首段试装时预留；整段估算，不把逐行取整相加。字典五键齐全，省略段为0。相同合法输入的重排须输出相同字符串与dropped IDs。
- recentTurns从已按index升序的输入取最后4轮，按新到旧尝试完整轮次块，超预算跳过，再按原顺序输出；块为`用户：… / 你：…`，标题`【当前会话最近的对话】`，独立300预算，标题/分隔符也计入。此段不重复触发尾注。只有recent存在时尾注计入recent预算。
- MoodTrend选最近3次endedAt非nil会话，按endedAt降序、startedAt降序、UUID升序；空会话占名额。只累计有效UserEmotion(rawValue:)；未知/nil忽略，分布只含正计数。有效标签唯一最大值≥50%得dominant，两项各50%为nil；无有效值nil。
- 快照ID在各数组唯一；维护读取层保证，非本次API的去重策略。无Date()隐式参与排序。

#### 5.2.1 情绪预算调节最小契约

`ContextBudget.mood`默认150。复用ContextBudget提供`public static func normalizedMoodBudget(_ value: Double) -> Int`：有限输入夹紧至100...500，再按10步长四舍五入（中点远离0）；NaN返回150，正无穷返回500，负无穷返回100。helper无状态，无新增协议或服务。

组合根持有`private(set) var memoryMoodBudget: Int = 150`及`func setMemoryMoodBudget(_ value: Double)`，setter仅规范化后更新内存。AvatarScene仅转发读写，Debug SwiftUI Slider使用100...500、step 10，并显示当前值。刷新闭包必须在实际build前从组合根读取最新值，不能在engine构造时复制固定预算。调节期间模型/重连调用计数均不增加，下次有效刷新才以最新mood构造ContextBudget，其余参数仍为既定默认。正常persona仅参考规则不变，本地预算仍不是厂商真实计数。

六种情绪均须测试完整标题、提示句及首段尾注成本：默认150在仅情绪首段、前有facts、前有summary三类布局中真实注入而非默默省略；最小100也须容纳完整情绪首段及尾注。若100实际不足，立即报告实际字符串与本地成本，不能擅改滑块最小值、缩模板或弱化断言。

#### 5.3 合并和原子提交

FactMerger输出完整集合：新key插入；同key同content仅更新lastConfirmedAt、保留原ID/创建时间/来源；内容不同使旧活动条目过时并插新条目；obsolete使对应活动key过时。仅匹配未过时条目；历史同key同content不会自动复活。单次响应重复key以最后一条为准；obsolete优先于同响应facts，命中的key不插新条目。类别未知归other；key/content trim，key转小写，空key/content丢弃。排序为UUID字符串升序，使用注入makeID验证新ID，事务重放不能重复插入。

MemoryStore新增`@MainActor`公开方法（默认不暴露container/context）：

```swift
public func memoryFacts() throws -> [MemoryFactSnapshot]
public func memorySummaries() throws -> [SummarySnapshot]
public func moodSessions() throws -> [MoodSessionSnapshot]
public func memorySession(id: UUID) throws -> MemorySessionSnapshot?
public func pendingMemorySessionIDs() throws -> [UUID]
public func commitMemory(sessionID: UUID, kind: String, coveredTurns: Int,
    extraction: MemoryExtraction, at: Date) throws -> MaintenanceResult
```

读取快照必须值拷贝，不跨actor传SwiftData模型。pending只含已结束、有轮次、isSummarized=false会话，按startedAt/UUID升序。commitMemory仅接受kind=rolling/final，coveredTurns>0且≤当前已存轮数；final要求会话已结束且覆盖全部轮次，否则抛新增`MemoryMaintenanceError.staleSnapshot`。同kind+相同覆盖末轮已有摘要则返回committed=false，不重复合并。rolling只更新摘要不合并facts/obsolete、不置isSummarized；final摘要+FactMerger变化+isSummarized=true通过现有write一次提交，beforeSave抛错全部rollback。摘要范围从1到coveredTurns；保存完整最新rolling可复用同kind旧记录更新，final仅一份；不新增schema字段。

#### 5.4 维护服务、请求与重试

```swift
public enum MemoryMaintenanceError: Error, Sendable, Equatable {
    case missingSession, staleSnapshot, invalidExtraction, cancelled
}
@MainActor public final class MemoryMaintenance {
    public init(store: MemoryStore, provider: any TextLLMProvider,
                clock: any MMCore.Clock = SystemClock())
    public func maintain(sessionID: UUID, kind: String,
        recorder: TurnRecorder?) async throws -> MaintenanceResult
    public func recoverPending() async
    public func cancel()
}
```

- 服务仅单flight，按会话FIFO；同会话相同kind并发请求共享同一工作，final优先替代尚未开始的rolling；调用取消不取消别的调用者已排队工作。cancel取消整个实例工作并清空排队、向等待者传播取消，不能永久挂continuation。内部任务表/Continuation不公开。
- 先await recorder.flush()，成功后MainActor快照，确定coveredTurns；只用本会话轮次及当前活动事实构造合同system/user文本。rolling请求system追加“仅生成summary，facts与obsolete为空”；解析后即使有facts也不合并。
- summary必须非空、≤200个Character；JSON三字段缺失/错类型/超长摘要视invalidExtraction。按M-1仅解析/结构失败重试一次，附“上次输出不是合法 JSON”；网络/超时/取消不做本次立即重试。未知category归other，空key丢弃不使整个响应失败。空白content丢弃。
- 每次调用deadline为30秒，使用注入MMCore.Clock与取消协作provider执行，先结束者取消其他任务并等待退出。两次JSON尝试最多两次各30秒；SC002真实总时效留下一任务实测，不能用单次timeout证明达标。
- 请求过程中不持有ModelContext事务；返回后检查服务generation、会话存在/范围仍有效，final若范围落后则丢弃并重新排队最新快照，不应用旧事实。错误不写摘要、不置成功；保留pending，下次前台/冷启动再试，不无限热循环。
- 冷启动recoverOpenSessions完成后触发recoverPending；App停止/后台先结束录制和flush，然后final维护。现有后台stop已结束逻辑会话，采用final而非伪装活动rolling；契约M-3同步此生命周期口径。未来仍保持活动的后台会话才需rolling，本次不改变后台停麦行为。iOS后台限时不能保证30秒，取消保留pending、前台恢复，不申请常驻后台能力。

#### 5.5 成功Mock与最小隔离

```swift
public struct MockTextLLMProvider: TextLLMProvider {
    public init()
    public func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
}
```

默认成功路径：从user的`【对话记录】`之后取文本，按Character前180字构造`[MOCK] `前缀摘要，JSONEncoder返回summary/facts=[]/obsolete=[]；无会话文本抛invalidResponse。先检查取消；不读网络、配置、时间、随机数，不假装语义抽取。这是有限模拟，不会伪造用户事实。

测试另定义`ScriptedTextLLMProvider` actor（仅Tests），以严格期望请求队列返回JSON/错误/受控挂起，记录调用次数与参数；不把测试脚本机制做成App通用配置系统。

用户追加裁决：第一阶段Debug构建默认启用当前Mock记忆实现，无需`-memoryMock`或任何启动参数。`scripts/deploy-ios.sh`默认Debug部署后直接可用，不通过脚本偷偷追加启动参数。单个MemoryStore/TurnRecorder链路使用`Application Support/MemoryMock-v1/memory.store`，保留旧原库不迁移、不清空、不双写；Mock库跨启动持久。Release仍使用原库和既有录制，不启用Mock维护或脚本。DEBUG页面明确标“记忆模型：Mock / 独立测试库”。情绪预算滑块放在Debug对话保存区，不能包在`isMemoryMock`条件内；将来替换真实TextLLMProvider时保留该滑块、内存值和刷新接线，仅替换模型实现、隔离库与Mock专属脚本/标记。

DEBUG仅Mock模式出现“导入固定记忆演示脚本”按钮，停止当前对话并flush后，通过MemoryStore真实start/append/end与维护路径导入固定UUID三会话；按钮只作用Mock URL。为展示事实合并，按钮调用仅DEBUG的固定脚本provider，校验当前请求与预置脚本请求逐字相等才返回合成JSON。脚本为虚构“猫叫团子→猫叫丸子→已完成考试”，facts和obsolete键固定，重复导入ID幂等。脚本provider不得接收任意真实对话而输出这些固定事实；脚本完成后恢复默认成功Mock。真实说话可在该独立库演示读入合成事实，UI清楚标为演示，不能当真实抽取质量。

#### 5.6 引擎刷新与App接线

RealtimeTextConversationEngine.init新增末尾默认参数：

```swift
refreshMemoryContext: (@Sendable (MemoryContextRefresh) async throws -> String?)? = nil
```

EngineActor镜像保存。nil保持全部旧行为。初始context由App构造，App `makeConversationEngine(...)`改为async throws（原参数原样），在返回前从活动库快照调用builder创建SessionContext，本阶段Release仍返回原基础context。原App调用改`try await`并在await后检查conversationLifecycleGeneration；失效构造结果必须stop/flush，不启动旧engine。

每个逻辑会话仍用原recordingSessionID，不因重连另建会话；记录completedTurns和上次rolling尝试计数。≥20新增已落盘轮次时置pending标记，只在本轮播放/动作清理完毕、无活动turn且未停止/静音/暂停时尝试rolling。异步边界前提升输入discard边界防止新上传进入正在重建的session；不得直接从同步finishRecordingTurn启动无守卫游离Task。rolling成功后关闭旧session并沿现有连接管线建立新session，带最新context和最近四轮；失败保留旧context/连接，直到另20轮或重连再尝试，不每帧循环重试。

重连在cleanupTurnAfterConnectionLoss及录制事件enqueue后调用refresh(reason:reconnect)，闭包先flush再做rolling并build，之后才connect。请求前捕获session/reconnectGeneration，返回后逐一验证isStarted/stop/mute/gaze/generation；旧结果不得改context或关闭新session。失败可用最近一次已提交摘要+四轮build回退，不能丢失停止/取消语义；stop取消刷新等待且保持原输入隐私边界。建立连接失败复用同一次刷新结果，不在每个重试attempt再调用文本模型。

refresh闭包持有本次recorder/maintenance/场景store，不读取厂商配置；body在MainActor桥接，记录完整persona指令的本地估算和超参考提示，绝不据此阻断。TurnRecorder新增init末尾`onCommittedEvent: @MainActor @Sendable (ConversationRecordingEvent) -> Void = { _ in }`，只在事件成功持久化后通知，用于sessionEnded调度final；失败重试不漏事件，重复保存幂等不重复调度。onWriteStatus旧语义不改。

App持有maintenance实例使stop后的final不依赖scene局部Task存活；新会话不必等待全部pending维护，但初始上下文仅见已提交状态。前台recoverPending每次只跑一轮队列；后台取消时generation失效，前台再补。Debug预览只读取快照，不做维护副作用。App生命周期、录音可见性、防锁屏和静音行为保持现有契约。

### 6. 自底向上实施步骤

1. 同步004契约、plan（逐条Constitution Check）与Mock/真实验收拆分；新增MMCore协议/快照类型与最低限度编译占位。先写纯逻辑测试，确认因业务输出错误红灯而非仅编译失败。
2. 实现builder/MoodTrend/FactMerger；执行对应filter。加入真实Swift内置Persona估算测试，写research观察值；断言超过参考值仍成功、人格完整保留，不硬编码877或要求≤800/1000。
3. 先写MemoryMaintenance与存储故障/幂等测试，再实现事务、队列、请求、两次JSON尝试及30秒deadline；FakeClock受控推进，禁止sleep猜时序。
4. 实现默认成功Mock及其边界测试；写引擎刷新集成测试，再接初始/rolling/reconnect安全边界；现有realtime回归全通过。
5. App接线与DEBUG单库隔离、持久重开、脚本、只读预览；核验默认Debug无需参数即可显示滑块和Mock入口，Release没有Mock入口，脚本无法触达正常库。
6. 跑§7门禁及设备Mock验收，按task-review-loop独立只读复审闭环；记录第一份工程验收与第二份未完成门禁。用户验收后才更新台账/任务拆分及提交。

### 7. 测试矩阵与门禁

| 目标 | 确定性强断言 |
| :--- | :--- |
| builder C1–C6 | 人格超过800/1000参考值仍成功、估计数正确且不重复/裁剪原指令；负预算仅抛invalidBudget；时间/类别/UUID排序的完整输出；obsolete/空内容过滤；nil段无标题/尾注；重复/重排输出相等；每段含标题提醒成本N与N-1边界，超长第一条跳过仍收后条 |
| recent预算 | 只最后四轮、完整轮次不截断、按新到旧预算选择后正序输出，独立300，输入persona不会重复拼装 |
| 情绪预算与滑块 | 六种情绪在仅情绪首段/前有facts/前有summary时默认150均注入；最小100完整首段含尾注不丢；100/150/500、越界、半步、NaN及正负无穷规范化精确断言；拖动零模型/重连调用，下次新连接/手动重连/20轮刷新使用最新值；重启复位150 |
| MoodTrend | 最近3次已结束会话，空会话占名额；未知标签忽略；分布精确；唯一最大≥50%与50/50平局nil |
| FactMerger | 四规则逐字段比对；确认保留ID/source；替换旧条过时且新ID；重复key最后条、obsolete优先、未知类别归other；顺序稳定 |
| Mock | 相同request精确相同JSON；summary有[MOCK]且≤200，facts/obsolete空；无对话invalidResponse；取消传播；网络调用数0 |
| 请求隐私 | 仅目标session原文+活动事实；不含其他会话原文/过时事实；rolling不合并伪facts；请求严格字串断言 |
| 解析/重试 | 首次坏JSON第二次成功调用2次且带提示；连续坏JSON无任何写入；网络/30秒超时/取消仅1次；未知category归other、空key丢弃 |
| 事务/幂等 | beforeSave失败后摘要/事实/isSummarized全部保持原值；重放同session+范围无新ID；过时范围不提交；rolling不置成功不改facts |
| 调度/恢复 | 相同请求并发单flight；final替代排队rolling；flush失败0次provider调用；冷启动pending按序补做；取消后旧结果0次提交 |
| 引擎 | 第19轮不roll，第20轮仅安全边界roll一次；不新增逻辑session；重连一次刷新多次connect尝试；最近四轮保留；stop/mute/gaze与旧代际结果不更新context/连接；nil hook原行为 |
| App/设备 | deploy-ios.sh默认Debug无参数可见滑块，Mock单库隔离与跨启动重开；Release原库不变；脚本重复导入幂等；三会话事实替换/过时可见；四会话注入和20轮/重连演示；Release无脚本入口 |

从仓库根：

```bash
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'SessionContextBuilderTests|FactMergerTests|MoodTrendTests|MemoryMaintenanceTests|MockTextLLMProviderTests'
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter RealtimeTextEngineTests
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox
cd ../..
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-memory-release build CODE_SIGNING_ALLOWED=NO
git diff --check
git status --short
```

设备动作按更新后的quickstart执行，由用户控制真实对话配置；agent不得借验收读取配置。记录设备/构建/模式/数据隔离URL类别（不泄露用户内容），Mock耗时可记录p50/p90但标为本地模拟；不填写真实SC001/SC002通过。权限阻断按审批机制处理，不绕过沙盒。完整Swift/构建结果据实记录，不能只用filter结果替代全量。

### 8. 附加产出与验收收口

research写入内置人格本地估算观察值（非厂商真实token）、纯逻辑SC003、Mock设备链路及未完成真实门禁；quickstart分Mock工程验收/下一任务真实验收，替换未实现的“设置>记忆”要求为Debug只读入口。plan更新协议归属、依赖方向与后台final口径，Constitution Check逐条通过。CODEBASE_MAP补充协议/维护/刷新入口及隔离模式。用户验收后HANDOFF_LEDGER记录本单工程完成、T017真实适配/T021真实质量仍待第二份；任务清单不得误勾整个US1。

### 9. 偏差止损

可自决私有命名、辅助拆分及格式；不得改对外签名、记忆段裁剪预算、参数错误语义或人格只提示不阻断的决议。需要改范围外文件、既有测试断言、持久schema、依赖方向、读取配置或秘密、取消隔离、修改记忆段预算默认、把人格参考值升级为硬门禁、涉及真实厂商网络时立即上报。发现默认Mock路径写入正常库必须停工修复，不能用UI提示代替隔离。

## 复审闭环记录

- 2026-12-05，标准档独立只读子代理四轮；实施亦为隔离单节点。工具无精确模型名/思考等级暴露，继承配置。
- R1：5项阻断：rolling断线、默认情绪预算、后台代际、构建证据、摘要边界测试；首尾指纹一致。
- R2：两竞态根因修复并补可控回归，构建证据纠正、摘要矩阵补齐；四项已解决，情绪预算待用户裁决；首尾指纹一致。
- 用户随后批准默认150、Debug滑块最小100；差量定稿100...500/步长10，内存保存、重启复位，下次上下文组装生效。
- R3：默认情绪与滑块工程复审通过，阻断0，无新增缺陷；六情绪×三布局×150/100完整注入，setter零调用、刷新读取最新预算、DEBUG隔离均核验；首尾指纹一致。
- R4：用户要求默认Debug部署无参数启用且滑块独立于Mock，差量实现后复审通过，阻断0；33/64/433测试及串行Debug/Release构建通过，首尾指纹一致；未执行真机部署。
- 最终门禁：targeted33、Realtime64、全量433均exit0；Debug模拟器exit0且日志0字节，完整Release日志明确BUILD SUCCEEDED。历史静默Release异常前缀如实保留research。
- 设备清单待验：滑块交互/重启复位、Mock隔离库、冷启动、20轮/重连；工程复审通过不替代设备验收。
- 真实SC-001/SC-002与厂商token校准保留第二份任务；未commit/push、未勾任务、未改台账，用户确认验收后再收口。

### 已授权追加：默认部署可见与provider独立调节

用户要求取消`-memoryMock`入口门槛，默认Debug部署立即可见；滑块长期保留，不依赖Mock。仅Mock专属脚本和说明随厂商替换撤除。此修订已经授权，直接实施、构建和独立复审，不新增拍板。
