# 014 小瓜的百宝箱 · Phase 4 倾听与收藏执行单（US2，T025–T029）

- 状态：已按 1A 2A 实施隔离链路。第 5 轮禁存阻断已修复，主会话复审通过，待用户验收。生产门禁不变。
- 任务分工：自动选择，主会话设计，隔离实施员实施和返工，独立复审。涉及转写归属、跨模块写入和并发撤回。
- Git 基线：`main` @ `2208cbd`，起草前工作树干净。
- 关键基线：本机 Swift 6.4，Kit tools 6.2，Swift 6 严格并发、Swift Testing、SwiftData、iOS 26。Phase 3 已验收，历史全包 1,128/1,128。
- 拍板决议摘要：用户批准按 1A 2A 开工。贯通隔离环境的倾听、提取、收藏、撤回及离线验收，用户明确讲完即封口，含糊停顿继续等待。生产门禁保留，未完成的真实提取和真机验收单列。
- 红线：遵守根目录 AGENTS.md 与[项目宪章](../../.specify/memory/constitution.md)。仅合成内容、隔离库和替身。禁止访问用户真实收藏、记忆、私人录音、用户配置的其他模型厂商信息（含名称）及密钥。不得把密钥写入仓库、日志或夹具。日志、错误、诊断和指标只留阶段、版本、数值和原因码。设计只写本单，用户验收前不勾任务、不改台账、不提交或推送。

## 上篇

### 1. 目标与前置

按[任务清单](../../specs/014-treasure-box/tasks.md)推进 [FR-04–06](../../specs/014-treasure-box/spec.md#us2--换我逗你开心p1)，联验 FR-10–11。用户说“为什么鸡蛋不能听笑话？”时小瓜留出空间。听到“因为会笑裂”后接住笑点。没有收藏口令也能在后台保存合规作品。小瓜的插话、猜测和补写不能入库，用户可随时说“别记这个”。

- T008 验证了普通写入前隔离的必要性，T019 有迁移与管理基础，T021/T023 有实时路由、控制与在播撤销。满足隔离开发前置。[实验收口评估](../../specs/014-treasure-box/experiment-closeout.md)记录受限材料仍能触发发现、敏感虚构仍可能误放。不得依赖模型自评实现发送前拦截。
- 当前回调丢失 final 标识，封口后无人接收，存储成功到控制器登记之间也可能收到撤回。验收要穿过实际引擎、分流、能力宿主与临时库，在这些窗口插入故障。
- T028 允许重启读库查原话，点名复述及随机重温交付留 T033。T029 逐项核 Q4 并给出 R4 结论。未经真机检查的体验和端到端项目保留待验，不能凭编译或脚本通过放行。

### 2. 待用户拍板

1. **1A 推荐，先贯通隔离链路。** 本轮实现 T025–T027，执行 T028/T029 全部可离线验证项，列出真机、人工和真实提取缺口。增加可注入的文本提取适配器，用合成回包验证序列化、解析和拒绝路径。生产继续默认关闭，手动开启仍只开放已验收的 Phase 3 行为。**1B** 先做 T025–T026 到封口，便于单独审查转写分流。§4–7 中后台提取、写入和联合验收另单推进，暂时无法检验完整撤回竞态。
2. **2A 推荐，确认讲完就封口。** 用户明确给出结尾或揭晓答案即可后台处理。含糊停顿继续等，换题或结束时仅封口完整作品。下一轮改口走批次撤回或明确纠正。**2B** 统一等换题或会话结束才封口，给改口留更长窗口。§5.1、§7 改测延后封口，长停顿可能使已经讲完的作品因草稿超时而丢失。

## 下篇

### 3. 已核实入口与限制

路径缩写：Kit 为 `Packages/MiniMateKit`，C、V、M 分别为 Kit 的 `Sources/MMCore`、`Sources/MMConversation`、`Sources/MMMemory`，VT、MT 分别为 `Tests/MMConversationTests`、`Tests/MMMemoryTests`。A 为 `App/MiniMate/AppComposition.swift`，E 为 `V/RealtimeTextConversationEngine.swift`。

| 位置 | 现状及对设计的影响 |
| --- | --- |
| V/Realtime/RealtimeTextSession.swift:16–22，E:3783–3816、4211、4254–4260、5946–5984 | 流有连接代次，转写只有文本和 isFinal，按活动轮接收。录音缓存区分 partial/final，C/ConversationRecordingEvent.swift:9–18 的 RecordedTurn 无此信息。不能用回调非空推断 final，也不能证明同连接切轮后无标识迟到包属于新轮。 |
| E:3808、3849、6024、6741–6756，App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:693–701、747 | 调试快照直接读转写与助手正文。现有隔离函数只覆盖助手部分，且 final 之前可见 partial。须在产生可见记录前保护两端。 |
| V/Treasure/TreasureTurnRouter.swift:90–125、348–405，E:6928、7367–7406 | 用户分享起手通常返回 .none，已配对工具仍可能抢占。控制默认对准上一播放对象，别记传 nil。须区分当前分享与上一条点播。 |
| A:1355–1374、1428–1459，M/TreasureRecordingGate.swift:91–153、180–209、273–329、341–506 | 当前仅分普通与娱乐，onBatchSealed 为空。Gate 已持有草稿、暂留轮、封口及撤回数据。超时依赖后续访问，sealedBatches 留存正文，普通轮能结束旧草稿。不能在 Gate 处理下一普通轮后才补标完整。 |
| C/Treasure/TreasureCapabilities.swift:120–178、486–743、882–971 | evaluateCollection 返回待提交值，已有等待前后检查。trigger 输入含全文，validateCandidate 会去重后排序查子串，未证明原编号顺序、原创、提示及完整性。validateAssessment 仅验非空策略名，需校验当前版本。 |
| M/MemoryStore+Treasure.swift:270–398，C/Treasure/TreasureTypes.swift:429–450 | 结构键含标题，重复保存也递增库版本。纠正更新轮号与摘录但未同步来源会话。不能靠随机 ID、模型标题或库版本代替来源幂等。 |
| V/Treasure/TreasureControlCoordinator.swift:74–110、239–259、355–414，A:289–299、368–405、427–432、528–546 | 切会话会更新 epoch。控制器只有一个 activeShareBatchID 和 recentSave，异步登记可能乱序。全清、关闭及单删要覆盖尚未提交的任务和已封口数据。 |
| Kit/Package.swift:34–39、57–61，VT/TreasurePlaybackEngineTests.swift:11、74、260–279 | 生产两个业务模块只通过 C 和 App 组合。VT 可直接连接 M，已有可控时钟、脚本会话与测试桥均为文件私有，联验可放在同文件。 |

### 4. 改动范围

| 文件 | 操作与职责 |
| --- | --- |
| VT/TreasureListeningTests.swift | 新增 T025，原始多轮事件、草稿、边界与反馈。 |
| VT/TreasureCollectionTests.swift | 新增 T027，记录型能力、文本请求、证据、超时、版本与取消。 |
| VT/TreasurePlaybackEngineTests.swift | 扩展测试桥，真实引擎至隔离库、Q2/Q4、诊断与控制联验。 |
| VT/TreasureControlTests.swift | 补批次归属、保存与撤回交错、歧义和失败。 |
| MT/TreasureIsolationTests.swift | 补封口释放、混合轮、普通记忆及导出隔离。 |
| MT/TreasureStoreTests.swift | 补同源幂等、跨会话重讲、纠正和事务内失效。 |
| C/Treasure/TreasureListeningTypes.swift | 新增 Sendable 轮次证据、分流结果、批次标识及保存回执。 |
| C/Treasure/TreasureCapabilities.swift | 收紧发现输入、候选与评估版本校验，保留已有注入边界。 |
| V/Treasure/TreasureListening.swift | 新增 ShareDraft 倾听状态机、本地安全与完整性判断、失效计时。 |
| V/Treasure/TreasureInstructions.swift | 沿用第 8 条点播规则，新增独立可注入的倾听提示。 |
| V/Treasure/TreasurePlaybackDependencies.swift | 增加默认 nil 的倾听事件接收闭包，现有初始化兼容。 |
| E、V/Treasure/TreasureTurnRouter.swift | 转写归属、诊断脱敏、分享与工具及控制优先级、断线清理。 |
| M/TreasureRecordingGate.swift | 接收判定并执行 S1 隔离、封口、按批次取消与释放。 |
| V/Treasure/TreasureCollectionCoordinator.swift | 新增已封口批次管理、K2 调度、期限、撤回、提交回执。 |
| V/Treasure/TreasureTextExtractor.swift | 新增 TextLLMProvider 适配、临时编号映射、原文切片校验。 |
| V/Treasure/TreasureControlCoordinator.swift | 当前批次目标、撤销新建与范围收紧，兼容既有语音控制。 |
| M/MemoryStore+Treasure.swift | 在现有 write 内完成授权、来源幂等、重复及明确纠正。 |
| A | 组合 Gate、倾听、能力与存储，串联开关、撤销、会话、版本缓存和 UI 刷新。 |
| specs/014-treasure-box/research.md | 追加 T028/T029 证据、研究状态与未验证项。 |

不改 Schema、012 格式、实时传输协议、普通记忆整理提示、模型采样、检索与选择策略。不增加第三方依赖，不链接 MMProbeCore，不改实验、CLI、历史报告或私人配置。不在本轮启动网络请求、真机安装或历史实验。禁止通过调试开关开放真实用户写入。

### 5. 接口与行为契约

#### 5.1 T025–T026 · 用户最终转写 → ShareDraft → S1

1. 在 E 向可选 `@Sendable (TreasureListeningEvent) -> TreasureListeningDecision` 同步传递当前录音 sessionID、连接代次、turnID、轮代次、时间、转写状态及独占/打断信号。final 在任何异步路由前判定，结束轮时把最终有效判定与同一 ID 的录音事件配对，先分流再 enqueue。沿用 RecordedTurn、ConversationRecordingEvent 和既有引擎外层签名。生产基线无此注入时沿用原路径及已知禁止记录限制。
2. 只采纳活跃在线同代用户 final。相同终稿幂等，封口前同轮替换重算来源版本、完整性、限制与字数。无 final、重连旧代、打断后来源不明、冲突终稿只隔离可疑片段，不补写。明确记录无远端轮号的限制。不能用当前 turnID 给归属不明的旧转写背书。助手插话、工具、脚本、离线补句不进用户编号。005/009/011、停口令、静音保持优先，撤回优先于分享，分享不触发 select，不被同轮迟到标签或工具改成点播。
3. V 的 ShareDraft 管理倾听阶段、类型、批次、来源顺序、完整性和限制。M Gate 独占暂留原文与封口权，共用批次 ID、版本与上限，避免两份可分歧的正文。结合发言方向、上下文、题答及结束信号，允许无起手口令。问答未揭晓、故事无结局、笑话无包袱或只有助手给出结尾均不完整。明确完成后按顺序追加、标完整、封口一次。换题、正常结束先处理完整旧稿，丢弃余稿。不得把新话题拼进旧稿。
4. 遵守 [S1.1](../../specs/014-treasure-box/contracts/storage.md)。普通轮照常转发。未定轮有限暂留，证明普通后只按原序释放。混合轮仅转发可验证的普通原文及其对应助手部分，不能可靠拆分就隔离。已隔离内容、猜测、拒绝和撤回永久禁止回流。禁存、第三方身份、地址、联系、健康、私人冲突、敏感虚构、注入或风险不明均在本地拦截，分片及拼合后均查。明确“仅点名”只收紧范围，不能抵消风险。不能通过禁用普通轮或只认关键词满足隐私测试。
5. 最多 12 个不同用户轮、3000 个 Swift Character。超限整稿作废，后续残句不能另存。使用注入 Clock 主动清理空闲达到 300 秒的未封口稿，按批次和来源版本防旧定时器误清。关闭、撤回、断线及失效立即清空相关暂存。锁内只变更状态，外部回调在锁外执行。结束、超时或取消后 Gate 及协调器释放原文和任务引用，禁止历史重扫。
6. 从 `scripts/treasure_replay/listen/rules.txt:1` 复用倾听规则，按 A:1172–1178、1313、1340、1467 在隔离装配的初始及重连指令中各注入一次。复用原有倾听动作、情绪标签与流式接话，不等存储，不新增播出者、不例行确认、不声称保存或删除成功。保护所有可能承载分享的调试字段，含 final 前的双方文本及关停时已隔离轮。保留正常语音和情绪事件。

#### 5.2 T027 · K1–K5 与写入权

App 把 Gate 的有效 SealedShareBatch 映射为 TreasureCollectionBatch 和独立批次凭据，校验 sessionID、batchID、generation、sourceVersion、库版本、策略版本、轮号与文本等长且有序唯一。只接受 Gate 登记的有效封口，调用 `TreasurePolicyHost.evaluateCollection`，能力只提建议。下表各行用固定时钟、输入和版本分别换实现。

| 注入点 | 隔离实现与替身 | 允许输入、输出及副作用 |
| --- | --- | --- |
| trigger | 已获准的独立发现信号，替身返回 skip、unavailable、inspect 或 inline | 仅批次及片段标识、版本、合规信号，无正文、无外发。保留旧初始化兼容，宿主不传文本给发现函数。无信号跳过，明确要求可进入 inspect，不能越过禁存。禁止把作品塞回 004 获取 M3 信号。 |
| extract | TreasureTextExtractor 注入 C/TextLLMProvider.swift:16–34，测试使用记录请求的合成 JSON 提供者及本地切片替身 | 仅 inspect 发起一次独立提取，inline 为零。只传该批获准用户原话、临时序号与用途。禁止设备感知、助手原文、历史、真实 UUID、无关普通片段。空结果、坏 JSON、错误编号、超时及取消均放弃，无重试或改用其他服务。 |
| assess | 同次证据上的保守纯函数与收紧、拒绝、越权替身 | 只看已核实候选及必要证据，不追加请求。inline 与 inspect 共用校验。风险、证据冲突、评估版本错、缺少完整性依据或非法分数均拒绝，用户限制和建议取最严。 |
| select | 沿用 Phase 3 的 .fresh 与已有候选/越权 ID 替身 | 只见过滤后的候选投影。分享链路调用数为零。既有播放仍验越权、失效、首音及撤销，不改变抽样与迁移。 |

- **证据校验。** 只用当前批次中可定位、按序、不重叠的用户原话重建正文、答案与提示。临时编号从 1 开始，按原序回映 UUID，拒绝重复、越界、倒序、编造或跨批拼接。校验类型、问答角色、结局或包袱，不能只验子串。标题取安全短原文，结构键由本地重算。原创必须有与本作品绑定的用户明确自述，否定、转述和模型断言都不算。无依据不标原创，来源本身不明则放弃。只存最小摘录、轮号和版本。
- **取消与时限。** 同源的自动与显式请求合并。批次凭据独立于播放轮，正常结束只允许已封口且仍有效的任务收尾，不得向新会话发声或覆盖新控制目标。断网、撤回、关闭再开、换实现、删除或全清使相关在途任务失效。每次 await 后、发送前、提交事务内复核实时许可与版本。时限用注入 Duration 和 Clock，隔离测试固定样本值，不冻结生产参数。超时先失效再取消，不等待不合作的能力返回。策略切换保留旧 ID、停用、仅点名及删除状态，不重抽旧会话。
- **提交。** 仅宿主能调用 MainActor 的 MemoryStore。为既有 `saveTreasure(_:expectedLibraryVersion:at:)` 保留兼容入口，隔离写入在同一 `write` 内校验凭据、版本、目标 revision 与最严范围。每件完整作品独立封口，不从多条矛盾候选中任取一条。相同会话、来源轮序及来源版本重复回调只提交一次。不同批次重讲相同类型、规范化正文和答案不因标题改变新建，保留初始来源、偏好及更严格限制。重复不能恢复停用。冲突重读只用于确认现状，禁止旧任务覆盖或凭已删内容重建。
- **纠正。** 仅用户明确纠正且能唯一绑定原题时更新。新答案须有当次用户 final 证据，旧题面只取已核实的目标，不外发旧作。保留原题来源与原创依据，补最小纠正依据，避免跨会话错误标注。目标不明、版本变化或会话归属无法表示时不写。成功保持 ID、revision 加一、清旧挑战结果，使旧缓存、关联在播与待播失效。提交后同步版本缓存与 treasureRevision。失败由 M/MemoryStore.swift:57–65 回滚，无虚假成功，无普通记忆副作用。
- **撤销。** 开始分享即绑定当前批次，阻止“别记”指向前一次新建。批次失效与提交回执按同一顺序登记，覆盖已写入但 actor 尚未收到 recordRecentSave 的间隙。撤销只删唯一关联且未经后续更改的本次新建，重复或纠正不得删除旧作。仅点名在提交前后都收紧，停用和忘掉沿用 FR-10，歧义先澄清，失败维持本会话抑制。单删、设置变更、两类全清及开关均覆盖活跃和已封口任务。禁止仅靠弱引用 Gate 或仅靠库版本缓存判定有效性。
- **K5 放行。** A:577–593 保留 disabledBaseline、trigger.skip、select.fresh 与默认关闭。隔离测试显式注入能力与临时库，不能凭总开关启用提取。R2、R6、R4 未过不放行相应真实链路，不据此删减首版自动收藏或随机重温目标。

### 6. 施工顺序

1. T025 先在 VT 写下表 L1–L4，保存失败原因。T026 从事件值、状态机、Gate 到 E 及提示逐层转绿。用同一组原始输入核对双方记录、控制和普通轮顺序。
2. T027 先测 K1–K4、S1–S3 的失败路径，再收紧 PolicyHost，完成文本适配、批次协调、事务与控制登记。保留旧构造方式和测试预期。先在 Kit 组合真实边界，再将同一套可测逻辑接入 A，App 只承担装配和 MainActor 桥接。
3. T028 跑 L5 和重启读库，逐例记录首个失败阶段。T029 联跑 Q4 全表含 Phase 2/3 既有用例，按下列命令验证，回写研究结论。不得把预分类结果、手工插入的正确作品或预置成功信号当作自然发现的证据。

### 7. 确定性测试矩阵与门禁

按 [Q0、Q2、Q4、Q7](../../specs/014-treasure-box/quickstart.md)、[K1–K5](../../specs/014-treasure-box/contracts/capabilities.md) 和[研究矩阵](../../specs/014-treasure-box/research.md)追踪。各行执行文件见 §4，固定时钟、UUID、样本及异步挂起点。

| 编号与测试 | 输入或故障点 | 必须观察到 |
| --- | --- | --- |
| L1 Listening | 鸡蛋两轮，中间助手猜错，用户未提收藏。反向“你给我讲个笑话” | 前轮不封口，后轮只封一次，原话编号 1、2，无助手猜测、确认问句或重复播报。反向只点播。 |
| L2 Listening | partial 后 final、重复 final、无 final、旧连接、切轮归属不明、含糊停顿、只听到助手补写、转话题 | 正确 final 覆盖 partial 且只计一次，无效来源和未完内容提取、入库均 0，普通新话题仍可入 004。 |
| L3 Listening / Isolation | 12 与 13 轮、3000 与 3001 字，299 秒与 300 秒，更新后旧定时器触发 | 上限内合规可封，超限整稿及续尾不存。299 秒仍在，300 秒无新事件也释放，新稿不被旧计时器误删。 |
| L4 PlaybackEngine | 挂起提取，交错标签、工具、005/009/011、助手先于 final、断线重连 | 分享只有一次流式回应，情绪与首音早于提取解挂，select 为 0。检查各阶段调试快照，双方哨兵均 0，独占流程和普通点播不回退。 |
| L5 PlaybackEngine / Q2 | 笑话、故事、脑筋急转弯、谜语各一次说完、分轮停顿、澄清补完，共 12 组，均无收藏口令 | 逐条从脚本转写走真实分流和封口，记录请求，重开临时磁盘库查类型、题面、情节或包袱、答案、来源和条数。严格分与仅问答式笑话/脑筋急转弯互分的容错分并列。脚本正例逐条断言，SC-2 ≥11/12 及跨会话播出仍需真实验证。 |
| K1 Collection | 相同安全输入分别替换发现、提取、评估，显式与自动并发，缺失、skip、unavailable、inline、inspect | 缺失等无候选路径 0 提取 0 写。单候选 inline 与 inspect 分别 0、1 次提取，各评估一次，等价结果同一许可、一次写。另跑既有 select 替换回归。 |
| K2 Collection | 伪造封口、乱序或重复轮号、跨批引用、越界切片、助手答案、伪造标题提示、缺包袱、评估版本错、非法分数、坏 JSON | 无效批次不调用能力，坏结果 0 写入，无请求重试。原创自述、转述及否定分别核对原创标识，零错误归因。 |
| K3 Collection / Isolation | Q4 隐私四类、敏感虚构、跨轮拼接、拒绝、注入、开关关闭，即使替身固定报安全 | 禁止数据进入专项请求 0 次，收藏与受控播放 0 次，普通整理与安全对照组一致。另查实际序列化请求中无历史、助手或标识泄漏。 |
| K4 Collection / Control | 发现、发送前、提取中、评估中、提交前分别注入撤回、关闭再开、换版本、断网、超时和忽略取消的迟到回包 | 失效后新增发送、提交、补播均 0。已发送单列。正常结束仅有效封口可完成，旧任务不覆盖新会话目标。结束后无可复用正文或悬挂批次。 |
| S1 Store | 同源重放、不同标题重讲、明确纠正、歧义或过期目标、保存失败 | 同源一次事务，同作一条且不恢复停用。纠正 ID 不变、revision +1、旧答案及挑战结果失效，歧义不写。故障后版本和原记录不变。 |
| S2 Control / PlaybackEngine | 别记发生在保存前、提交与登记之间、登记后。新批次接旧收藏，仅点名、停用恢复、忘掉、撤销失败 | 仅本次唯一新建可撤，旧条目不删。仅点名重启仍有效，恢复不扩权。失败不声称成功，既有控制用例全部保留。 |
| S3 Isolation / Store / PlaybackEngine | Q4 旧库升级、混合轮、普通事实新值和废弃、rolling/final、重连、崩溃恢复、012 导出再导入、离线列表 | 可分普通原文按顺序保留，限制材料在存储、摘要、事实、重连及归档均零命中。无普通轮无空整理。旧事实不丢，导入不补箱。 |
| S4 PlaybackEngine / Store | 发题、提交、首音之前及在播中单删或全清，延迟返回，清空失败 | 未发不发、未播不播、已播停止，无预取泄漏或复活。单删不误伤独立作品，百宝箱清空保留普通记忆，记忆全清后内容计数全零，失败整笔回滚。 |

命令从仓库根执行。先按组过滤确认红转绿，再做全包、模块及 App 编译。查看用例计数、跳过、预期失败与警告。无独立 lint 配置要求，编译检查严格并发。

```bash
bash scripts/agent-check.sh test --filter 'TreasureListening|TreasureIsolation'
bash scripts/agent-check.sh test --filter 'TreasureCollection|TreasureControl|TreasureStore'
bash scripts/agent-check.sh test --filter 'Treasure|MemoryMaintenance|MemoryArchive'
bash scripts/agent-check.sh test
(
  for scheme in MMCore MMConversation MMMemory; do
    log=$(mktemp /tmp/minimate-phase4.XXXXXXXX) || exit 1
    code=0
    (cd Packages/MiniMateKit && xcodebuild -quiet -scheme "$scheme" \
      -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO) >"$log" 2>&1 || code=$?
    echo "scheme=$scheme log=$log exit=$code"
    if [ "$code" -ne 0 ]; then exit "$code"; fi
  done
)
bash scripts/agent-check.sh build-ios
bash scripts/agent-check.sh build-ios --configuration Release
git diff --check
git status --short --branch
git diff --exit-code HEAD -- specs/014-treasure-box/tasks.md specs/014-treasure-box/experiments scripts/treasure_replay Packages/MiniMateKit/Package.swift docs/HANDOFF_LEDGER.md docs/CODEBASE_MAP.md
```

长输出与异常诊断按 AGENTS.md，临时日志在复审追溯结束后清理。真机与人工验收独立登记，R2 需真实提取 12 正例、16 反例，正确至少 11/12，禁止外发及误收均 0。R6 需真实语音切轮、听感与形象盲评至少 10/12，抢答泄底与虚构经历均 0。R4 逐项报告 Q4 环境、结果与缺口，缺关键证据保持受阻。不能将脚本台词计为人工评分。

### 8. 附加产出

research.md 分列 T028、T029、R2/R6/R4，写基线、运行 ID、样本及调用计数、失败 caseID、已验证与未测边界、最后通过任务和下一项。未运行填未运行。用户确认验收后再按实际更新任务、台账和地图，标明可用入口与未放行能力。

### 9. 偏差止损

允许调整私有辅助函数、命名、注释和格式。遇到无法可靠归属的转写、无法隔离的发送路径须保守拒绝并记录验证缺口。若需改协议、迁移、扩大文件范围、放宽隐私或改变既有测试预期，暂停相应工作并说明证据。不得通过删除失败样本、改写已验收基线或关闭所有正例通过验收。

## 复审闭环记录

2026-12-15，原生隔离实施与标准档独立只读复审，共 5 轮、4 次返工。实施期间 HEAD 前进至 `6118303`，仅含开工前已有的 7 个工作流文件，逐项校验内容一致。各轮审前、审后工作树指纹一致，暂存区为空。

| 轮次 | 发现与处置 | 全包结果 |
| --- | --- | --- |
| 1 | 拒收后的撤回目标、仅点名语句、普通记录分流、完整性、停用恢复范围、封口凭据和迟到回调测试共 7 项。补真实入口、事务与协程退出验证。 | 1,146 通过，阻断后未独立重跑构建 |
| 2 | 修复同句禁存、前言跨轮权限及同角色未知续句隔离。 | 1,151 通过 |
| 3 | 修复无类别新题与回指混淆、原创等修饰前言丢失，统一证据解析。 | 1,153 通过 |
| 4 | 修复回指未核对类型及正文混入限制语。 | 实施全包 1,157 通过，独立复验中断，下一轮重新全验 |
| 5 | 类型冲突和正文限制语回归通过。新增无类型前言撤回反例未解决，达到复审上限。 | 实施和独立复验均 1,161 通过，新增 33 项 |

最终代码树 `9ea90c2`。三组专项 21、38、188 通过。独立全包首跑既有 TreasureProbeTests.swift:268 的 realtime 退出码断言失败，未改代码，原命令重跑全过，零跳过和已知问题。MMCore、MMConversation、MMMemory 的 iOS 编译及 App 模拟器 Debug、Release 通过。保留既有 AppIntents 元数据及 AvatarScreen 不可达代码告警。Q2 四件合成作品各三种切轮，严格与容错均 12/12。未放行 R2、R6、R4。

**第 5 轮遗留问题，已闭环。** “这是我原创的” → “别记这个” → “从前有一只小兔迷路了，最后回家了”。原实现对未指定类型的撤回也要求草稿类型已知，导致澄清后继续提取。补测还发现已知类型的前言被撤回后，正文可能另起一批。

### 2026-12-15 · 主会话修复及标准档只读复审

按用户指定，由主会话直接修复并复审。相对 `9ea90c2` 核对增量，原有引擎回归扩展至 5 组，另补倾听与控制各一项。修复前 3 项均失败，修复后通过。本次隔离交付无剩余阻断。

1. 接线。A:1421–1423、E:3817–3824、7472 → V/Treasure/TreasureControlCoordinator.swift:167–174、410–414。未指定类型时依当前会话和批次撤回，指定类型仍须匹配。
2. 资源。V/Treasure/TreasureListening.swift:177–188、M/TreasureRecordingGate.swift:513–526、559–562 → 最终转写即抑制续句，结束轮释放草稿和计时器，无新任务或依赖。
3. 边界。VT/TreasureControlTests.swift:2053、VT/TreasureListeningTests.swift:40 → 错会话、旧批次和类型冲突不撤销，迟到类型确认不能恢复权限。无异步回调仍能隔离，换题后可正常记录。
4. 测试。VT/TreasurePlaybackEngineTests.swift:2703 及 [T029 补测](../../specs/014-treasure-box/research.md) → 3 组撤回后零新增发现、提取、收藏和普通记录，旧作未动。2 组类型无法匹配时澄清。专项 22、39、191 通过，全包实施和复审均 1,164/1,164，无跳过或已知问题。
5. 证据。§7 三模块编译、模拟器 Debug 和 Release 均两次通过，仅既有 AppIntents 和 AvatarScreen 提示。运行 ID `P4-local-20261215-F6FvgtVD`。R2、R6、R4 仍待真实验收。
6. 只读收口。审前后树 `df7a9e9`、状态和暂存指纹一致，7 个未跟踪文件逐项比对通过。差异检查与保护路径检查通过，HEAD 保持 `6118303`，未勾任务或修改台账。
