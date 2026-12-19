# Tasks · 014 小瓜的百宝箱

**2026-12-19 · 个人版交付至 Phase 6，进入使用观察。** 见[交付范围与待验项](research.md#phase-6-个人版交付)。[T034 与 Phase 6A](spec.md#个人版暂缓项回看)暂缓。保留正式任务及依赖，Phase 7 尚未完成。

## 个人版日常接梗

- [x] T035-P 个人版日常接梗[已验收](research.md#个人版日常接梗)。按[现行决议](contracts/capabilities.md#个人版日常接梗)完成原作入库后单件派生（笑话联合提取，脑筋急转弯只提梗点）、存储、抽样、实时接梗、反馈建议和撤权。正式 T035 与 R8 继续保留，主动邀请单独交付，通用偏好和 6A 暂缓。

## 5F 库存挑战

- [x] [方案 A 猜谜确认](../../docs/handoffs/014-treasure-guess-confirmation-handoff.md) 已独立接入，保留权限检查和冷启动限制。
- [ ] 真机复测重猜后的明确确认与亲口揭晓。
- [x] [5F-1 出题与 5F-2 在线判题](../../docs/handoffs/014-phase5f-treasure-challenge-handoff.md#个人版验收)个人版已验收。包含用户确认与亲口揭晓的收藏、提示与揭晓、整理详情和默认启用调整。
- 5F-3 暂缓（T032）。用户出题、小瓜猜沿用普通对话。挑战中途无缝切换保留为优化项，不新增胜负记录。

## 5E 列举和来源点播

- [x] [语音列举、按来源点播与 Release 随机重温](../../docs/handoffs/014-phase5e-treasure-shelf-handoff.md)。与 T031、T033 的完整验证分开记录。

## 整理链路预览

- [x] [本机整理链路预览](../../docs/handoffs/014-phase5-memory-request-preview-handoff.md)。核对真实发送边界、模型回包、失败定位和清理。

## 长对话整理

- [x] [用户原话预算和播放后继续收藏](../../docs/handoffs/014-phase5-memory-batch-limit-handoff.md)。验证完整切批、超限截断、双构建和播放后授权。

## 5D 个人版

- [x] [点名找回后的跨轮指代](../../docs/handoffs/014-phase5d-treasure-followup-handoff.md)。与 5C 一起验收两种构建的确认、选择和失效。

## 5C 个人版

- [x] [独立 K 只提取主体](../../docs/handoffs/014-phase5c-treasure-lookup-handoff.md#追加决议--独立-k-只提取主体)。核对类型冲突回归、冷启动补收及两种构建。

- [x] [点名找回 1A](../../docs/handoffs/014-phase5c-treasure-lookup-handoff.md)。双构建验证 K、Q、询问与复述。

## 当前工作

- [x] 5C [静态 K 与查询 Q 小样本实验](../../docs/handoffs/014-phase5c-treasure-kq-pilot-handoff.md)。先验算字段隔离和规则，再用合成文本两轮实测。仅探针探索，T031 生产找回另行验证。
- [x] 5C [主体归一化对照](contracts/retrieval.md#5c-主体归一化对照)。保留单主体，对照漏查、歧义和误合并，按合成字段逐题查错。用户接受[新提示 15/18](experiments/kq-normalization.md)，个人初版采用。

**[Phase 5 · US3 重温与挑战](#phase-5--us3-重温与挑战fr-0709依赖-t013先用合成快照启用前核-r7)，[个人版已收口](research.md#phase-5-个人版收口)。** 5F-3 暂缓。[Phase 6 专属趣梗与主动邀请](#phase-6--us5-专属趣梗与主动邀请fr-1214)已交付个人版。

正式验收仍保留。T030a、T030b 检索注入须先核对 R9–R11。T031 完整找回、T032 挑战与 R7、T033 集成验收仍待完成。开工前核对[现行架构决策](contracts/capabilities.md#现行架构决策)和[按问题查证据](research.md#按问题查证据)。详细依赖和代码入口在对应阶段的任务前。

### Phase 4 个人 Debug 已收口

2026-12-16 用户确认 P01、[P07 接话](../../docs/handoffs/014-phase4d-interrupted-final-handoff.md#p07-验收结论)和[同场取消后继续分享](../../docs/handoffs/014-phase4d-work-disable-handoff.md#真机验收结论)通过。[P02 重复收藏](../../docs/issues/007-treasure-retelling-duplicates.md)未通过，按已知问题暂缓。

T025–T029 按个人版实际交付范围验收。完整 Q2、Q4/R4 分别保留为[正式验收待办](#正式验收待办) T028a 和 T029a。两项不阻塞 T030，T033 仍须等待 T029a。4D 期间 Release 自动收藏保持关闭。5A 个人版见下文。

### 4C-2 既有范围

4C-2 接入了 Debug 日常库、会话末整理与持久关联。下文仅追溯当时范围，已由 [4D 个人版](research.md#4d-实验结论与下一步)更新。

4C-1 在 T026–T029 内验证[当次 final](contracts/capabilities.md#4c-1-包内-final)。当时仅限合成输入，后续接入见上文 4C-2。

T026–T029 的[关联基础](../../docs/handoffs/014-phase4-memory-links-handoff.md)只验证包内可替换发现与临时关联。日常库改用持久引用，生产分流、真实播放和真机门禁仍待独立验收。

In Progress · Phase 0–3 已验收，Phase 4 已按个人 Debug 范围收口。目标是空箱也能少重复，用户分享后能得到具体回应，跨会话可受控重温。此清单替换初稿的 16 项任务，旧编号不沿用。未勾选不代表已验收。

实施和复审先读[收口时的决策与后续确认](experiment-closeout.md#已确认的架构决策)，再核对[现行架构决策](contracts/capabilities.md#现行架构决策)。旧执行单和代码不能覆盖现行规则。Phase 3、4A、4B 的手写语义判断是历史偏离，不可作为先例。

## 历史阶段与通用要求

[T005d 离线探针](../../docs/handoffs/014-t005d-treasure-policy-probe-handoff.md)已按 1B 验收，[精简 Phase 1](../../docs/handoffs/014-phase1-treasure-handoff.md) 已验收，[Phase 2 用户控制与数据基础](../../docs/handoffs/014-phase2-treasure-foundation-handoff.md) 已按 1A 2A 3A 验收（T014–T019），[Phase 3 受控播放与空箱去重](../../docs/handoffs/014-phase3-treasure-playback-handoff.md) 已按 1A 2A 3A 验收（T020–T024）。生产装配保持默认关闭与 `disabledBaseline` 门禁（未开放自动收藏写入与生产随机重温旧作）。自动收藏和随机重温均为首版要求，不能以显式请求路径代替。Phase 4 个人版范围和未完成的正式门槛见[个人版收口记录](#phase-4-个人-debug-已收口)。

**所有后续执行单共同要求。** 逐项标出 [K1–K5](contracts/capabilities.md) 的受影响注入点、宿主不可绕过的限制、当前实现和至少一个替身、允许的输入和副作用、取消与迁移行为。验收包含相同输入换实现、越权返回、旧结果迟到和禁用降级。没有能力变化时说明沿用哪些契约。不可将模型 ID、评分阈值、两次调用或厂商协议固化在功能代码和存储中。

## 接手必读

1. 先定位本次任务及直接依赖，按需查[规格](spec.md)、[计划](plan.md)、[数据模型](data-model.md)和[能力契约](contracts/capabilities.md)。按任务对应的编号查[探针](contracts/probe.md)、[对话](contracts/conversation.md)、[存储](contracts/storage.md)、[检索](contracts/retrieval.md)、[研究门槛](research.md)与[验收](quickstart.md)。无需遍历实验目录。
2. Kit = Packages/MiniMateKit，模块名默认指 Kit/Sources/同名目录，测试位于 Kit/Tests/对应模块名加 Tests。App = App/MiniMate。新增文件名为建议，开工前核对实际调用方、协议实现与 fake。遵守根目录 AGENTS.md 的执行单、复审与验收流程。
3. 默认按阶段内顺序推进，标有独立依赖的任务可在满足所列前提后先行。纯逻辑先写失败测试，记录失败原因，再实现并复跑；包内用 Swift Testing。测试时钟、随机样本、文本响应、事件顺序可控。禁止接触用户真实收藏、模型配置及私人录音。工程测试用临时合成库。用户按[真机步骤](quickstart.md#debug-真机复测-p01p12)在 Debug 日常库使用新合成素材，不清库。
4. 每次交接记录最后通过的任务、研究运行 ID、失败 caseID、遗留风险和下一个可执行任务。未测不得视作通过。禁止在任务未验收时勾选、提交或推送。

## Phase 0 · 可重复的探测工具（不依赖生产功能）

- [x] T001 [P1] 在 MMConversationTests/TreasureProbeTests.swift 先验证 CLI 参数、模式与套件组合、缺凭据退出码、fixture 零网络、报告无敏感数据。复用已有 MMProbeCore 测试依赖。
- [x] T002 [P2] 在 MMProbeCore/TreasureFixtures.swift 建立分轮合成语料和预标答案。用测试断言两集合无家族交叉、样本数满足各 R 项、请求不含未来轮次或评分键。语音用合成输入，禁止使用私人样本。
- [x] T003 [P3] 先测漏样本、超时、乱序、同包袱改写和错误答案能使评分失败，再实现 TreasureProbeReport。覆盖最近秩 p90、硬错误优先、未评状态、按运行分组和脱敏。
- [x] T004 [P1] 在 MMProbeCLI/main.swift 与 MMProbeCore/TreasureProbe.swift 接入 treasure。实现 fixture 和独立的实时、文本测试路径。沿用已有会话及结构化请求协议，探测提示与校验策略需可在后续逐字复用，不引入 App 对探针模块的依赖。
- [x] T005 [P1–3] 在 Kit 下执行 swift test --filter TreasureProbe 和契约的 fixture 命令。验证手工注入一个硬错误后报告标失败，恢复正常夹具后通过。无真实服务仍可完成本阶段。

## Phase 0B · 先跑本地检索（FR-15–17，依赖 T005）

- [ ] T005a 先在 MMConversationTests 验证排名、并列、空集、负例、歧义和隐私断言，再在 MMProbeCore 与 CLI 实现 retrieval/local。复核 [初测](experiments/retrieval-pilot.md) 的 36 条正例和 12 条负例，仅作开发回归。
- [ ] T005b 生成独立家族的嵌套库，按 R9 运行 B/C/E 人工字段基线，对照 D/F。记录向量缺失、冷启动、内存、p50/p90 和各路排序。按组校准拒绝与歧义门槛，冻结开发参数。
- [ ] T005c [条件启动，暂缓] 候选路线在全新留出集双轮达到适用质量门槛后，真机复测热查询、内存及无向量降级。按 R9 记录人工索引结果，隔离开发集与留出集。不得拿人工字段成绩代替真实提取。

## Phase 0C · 可替换能力的离线核验（仅依赖 T005）

- [x] T005d 在 MMConversationTests/TreasureProbePolicyTests.swift 先写失败测试，MMProbeCore 内实现仅测试可达的合成决策宿主。按 [P7](contracts/probe.md#p7-能力替换探针) 和执行单验证 trigger、extract、assess、select 的独立替换、自动闭环、权限收紧与版本失效。无网络、无 CLI 扩展、不连接实际存储或播放。此项不能替代 R0、R1、R2 或 T013。

## Phase 1 · 两个工程缺口与路线决策

[统一执行单](../../docs/handoffs/014-phase1-treasure-handoff.md) · 依赖已验收的 T005、T005d。本阶段仅 T007、T008 有可能新增离线验证，T013 汇总。**不发模型请求、不做人工盲评、不上真机、不生成检索库、不重跑历史实验。** 不新增实验框架或 CLI 批次。普通工程回归与历史模型实验分开。

先对照[收口评估](experiment-closeout.md)、现有测试与实现。对每个缺口登记“已有证据 → 未覆盖的边界 → 会改变的实现选择”。三项不齐不新增用例。同一分支、输入条件和观察结果已有证据时直接引用，禁止改题换名重复测。没有可观察入口时写明受阻和缺失信号，不能用预填的成功结果顶替。

- [x] T007 [R1 工程部分] 核对无工具时，真实可观察的最终转写与首个可播片段之间能否交给选择器。只验证未覆盖的交接窗口、播出权和迟到退让，不重测意图准确率、工具命中率或 T005d 已验证的桶与权限。指出最早可用信号、最晚接管点和安全回退。预设已取得播出权的 Demand 不构成证据。
- [x] T008 [R2 工程部分] 追踪 onRecordingEvent 至 TurnRecorder.enqueue、rolling、final 的数据去向，确认在普通写入前能否分离分享、保留普通事实及阻止受限片段二次发送。仅补缺失的时序和兼容性证据。不得用已分类的夹具证明能识别分享，不重做 W1–W2、M1–M4 或 T005d 的模型与策略验证。
- [x] T013 [阶段决策] 引用 T005d、T007、T008 及既有基线，逐项写明可复用结论、证据位置、接入点、未决风险和下一阶段最小验证。分别判定能否进入隔离开发、能否实际启用。缺口标受阻，不自动补跑。不得凭此宣布未测的 R 项通过或关闭首版必需的自动收藏与随机重温来换取通过。

### 范围外任务去向

以下编号保留追踪，不计入本阶段完成条件。后续只在真实接线产生新证据或明确需要时补缺。不得按此表自动启动另一轮实验。

| 编号 | 已有依据与后续落点 |
|---|---|
| T006 / R0 | 只引用已有点播、转写与时序记录，缺项标未测。Q1/Q6 对照使用同机、同条件、未启用新路径的基线。没有可比基线不得宣称改善。 |
| T009 / R3 | 复用历史去重结论与 T005d 近期窗口，T022–024 只核生产播放记录与新作实际交付。 |
| T010 / R6 | 倾听体验的正式核验留到 T028a、Q2/Q7，结合真实切轮与声音，文本成绩不能抵扣。 |
| T011 / R7 | 引用 RT-3，T033 的 W3、Q3/Q7 检查跨会话来源、失配与谜底。 |
| T012 / R8 | 接梗、偏好、邀请随 Phase 6 单独评估，未通过保持关闭。 |
| T012a / R9 | 已有本地结果未通过。模糊检索如需恢复，先核 T005b 冻结及真实提取字段，再按检索契约验收。T005c 和大库性能均暂缓。 |
| T012b、T012c / R10–R11 | 真实候选、表达和时序在相应集成分支验证。实际召回依赖 T012a，时序依赖 T007 和候选表达。无全量提示消融计划。 |
| T012d、T012e / US6 | 直接创作随播放链路核验来源与换新。个性化增强依赖相应授权、检索与隔离证据，留 Phase 6A。 |

**分支门槛** T013 已明确隔离开发范围，T014 另行安排。未测的质量项保留在[研究矩阵](research.md)，约束对应功能实际启用和验收。隔离测试可以使用替身，实际功能不能靠替身放行。端侧限制、隐私、来源与撤回要求不降级。

## Phase 2 · US4 用户控制与数据基础（FR-10–11，依赖 T013 的隔离开发结论）

- [x] T014 在 MMMemoryTests/TreasureStoreTests.swift 建立 012 旧库与独立临时库。先测迁移、版本冲突、重复保存、停用、冷启动清理、删除并发、全清事务失败与回滚。
- [x] T015 以 K1 的值类型和可注入函数为边界，保存 RecallPolicy、来源和策略版本，隔离探针内部类型。在 MMCore 定义跨模块快照、来源、内容类型和版本标识。在 MMMemory 注册独立 SwiftData 模型，扩展 MemoryStore 读取、提交、停用、删除和清空。按数据模型验证多源关联、删除单一来源与已有记录升级。证明旧事实未丢、收藏不随会话级联删除。
- [x] T016 在 App 的 onRecordingEvent 与 enqueue 之间验证 S1.1 的序列、隔离和封口，覆盖 rolling、final 及崩溃恢复。在 MMMemoryTests 先测 S1，随后核对 MemoryStore.append、MemoryMaintenance、上下文重建、012 导入导出。娱乐正文和隐藏答案不可复制进普通记忆；混合轮保留可安全分离部分。
- [x] T017 在 MMConversationTests 先覆盖“别记”“只在点名时讲”“别再讲”“忘掉”、对象歧义和迟到回调，再实现控制状态与撤销。用假存储模拟失败，确认不谎称删除或保存成功。
- [x] T018 在 App/AppComposition.swift 装配 K1 能力、时钟和样本，注入快照与变更闭包，App/Screens/Settings/MemoryView 增加管理页。完成功能开关、使用范围、分类、来源、详情、恢复、单删、确认清空及备份限制提示。离线可管理。
- [x] T019 [R4] 执行 swift test --package-path Packages/MiniMateKit --filter TreasureStore 与 Q4 的迁移、归档、清空子集。记录结果；播放中撤销及语音控制由 T023、T029 和 T029a 联合验证，未通过不得对用户开放写入。

## Phase 3 · US1 受控播放与空箱去重（FR-01–03）

T021 的无工具路径仍需模型意图信号。按 C1 核对，转写本身不能触发点播。

- [x] T020 [依赖 T013、T007，实际启用前核 R1] MMConversationTests 先测 C1 分片指令、转写先后、超时、重复事件、迟到指令与普通正文抢占。加入 005、009、011 互斥回归。
- [x] T021 [依赖 T020] 在 MMCore/AssistantCommand 所在声明、MMConversation 的 Persona、TagParser、RealtimeTextConversationEngine 接入可替换的意图信号，验证没有工具事件时仍可进入点播选择。同步 EngineSwitcher、离线实现和 fake。每轮最多一个回答，普通聊天仍流式。
- [x] T022 [依赖 T013，交付验收核 R3] 测试跨会话最近两次来源排除、空箱、强制换新、点名例外、首音前取消与打断。实现轻量历史，验证现场生成不为避重追加调用。
- [x] T023 [依赖 T017–022] 接入 AppComposition 与引擎。首句前保留候选，首个可听音频才登记，首音前取消释放，首音后打断避重。连接控制语与在播撤销，复核数据版本，防止预取旧句泄漏。
- [x] T024 执行 Q1、Q4 在播与语音控制子集。对照 R0 列出完整交付、重复和耗时，另测“再来一个”与“再讲一遍”。空箱不依赖 US2 的收藏。

## Phase 4 · US2 倾听与收藏（FR-04–06，依赖 T019、T021、T008 的隔离方案，启用前核 R2、R6）

**2026-12-16 个人版验收。** 以下五项按[现行架构决策](contracts/capabilities.md#现行架构决策)记录实际交付。原有 [S1 时序问题](experiment-closeout.md#开工前最重要的冲突)按[普通记录与独立提取的边界](contracts/storage.md#s1-输入与隔离)处理。实验依据、混合对话的证据限制和未启动的 4D-2 评估见[4D 研究结论](research.md#4d-实验结论与下一步)。

- [x] T025 [倾听测试](../../Packages/MiniMateKit/Tests/MMConversationTests/TreasureListeningTests.swift)与[引擎回归](../../Packages/MiniMateKit/Tests/MMConversationTests/TreasurePlaybackEngineTests.swift)覆盖分轮分享、停顿、助手插话、拒绝和超限。核对无需例行确认、用户原话编号及排除助手补写。
- [x] T026 以 [TreasureFinalBridge](../../Packages/MiniMateKit/Sources/MMMemory/TreasureFinalBridge.swift) 配对可归属的终稿，保留实时倾听反馈。明确接话时保留已完成转写，排除归属不明的轮次。模型判断完整性，宿主复核来源、授权和超时。旧 ShareDraft 保留为历史路径。[P07 真机复测通过](../../docs/handoffs/014-phase4d-interrupted-final-handoff.md#p07-验收结论)。
- [x] T027 落实 [K2](contracts/capabilities.md#k2-分支与时序) 的发现、独立提取、评估和原话校验。[回归测试](../../Packages/MiniMateKit/Tests/MMMemoryTests/TreasureFinalCollectionTests.swift)覆盖无信号、inline 对照、口头限制、撤权、版本变化、关停、重复来源、谜底纠正与迟到结果。失败保留普通记忆。[P05](quickstart.md#p05-明说原创)只确认分享来源，不认定原创身份。
- [x] T028 [个人版 Q2](quickstart.md#q2--us2) 核对自然分享、收藏内容和改口纠正。P01、P07 真机通过，[P02](../../docs/issues/007-treasure-retelling-duplicates.md) 同义重讲重复收藏未通过，按已知问题暂缓。跨会话点名与随机重温交给 T033。
- [x] T029 [依赖 T023、T028] 个人版验证同一会话口头取消 A 后继续收藏 B，[复测通过](../../docs/handoffs/014-phase4d-work-disable-handoff.md#真机验收结论)。[临时库回归](../../Packages/MiniMateKit/Tests/MMMemoryTests/TreasureSharedLibraryTests.swift)覆盖迁移、重启、关联与归档隔离；停用恢复、关闭授权及在途失效按 T027 核对。普通记忆独立保留。

## 正式验收待办

原任务的正式要求继续保留。复用[既有工程证据](research.md#按问题查证据)，对照现行路径补缺。统计与失败项写回 research.md，合成回放与真机结果分别记录。

- [ ] T028a [依赖 T028] 完整执行 [Q2](quickstart.md#q2--us2)，四类各三组，逐项检查语气、形象、反应时机、题面与结局、来源、重启读库及跨会话找回。分别报告严格分和容错分，核对 R2、R6 与 Q7 的实测缺口。实际点名及随机播出在 T033 验证。
- [ ] T029a [依赖 T023、T028a、T029] 完整执行 [Q4](quickstart.md#q4--us4)，给出 R4 结论。核对隐私与外发、按作品停用和恢复、硬撤权、全清或单删后的异步结果、播放中撤销、重连、迁移与备份隔离。在临时合成库执行破坏性场景，保留未测项及阻断范围。

## Phase 5 · US3 重温与挑战（FR-07–09，依赖 T013，先用合成快照，启用前核 R7）

- [x] 个人版[跨会话集成复核](quickstart.md#phase-5-个人版集成复核)。从空库自然分享后自动提取，重开库验证普通抽样、点名复述和挑战。与正式 T033 分开记录。

**[T030 与 T031 基础抽样](../../docs/handoffs/014-phase5-treasure-sampling-handoff.md)已通过合成快照和引擎测试，5A 个人版已收口。** 首版的[普通点播随机重温、点名找回、猜谜挑战](spec.md#us3--你还记得那个鸡蛋吗p1)分别验收。核对 [C2 选择与查重](contracts/conversation.md#c2-选择与查重)和 [K3 权限表](contracts/capabilities.md#k3-收藏和使用分权)。这里的 C2 是播放规则，4D 的 C2 是收藏发现提示，40 分只决定是否值得进一步提取。

先读[现行架构决策](contracts/capabilities.md#现行架构决策)。在具备实测合格的端侧 AI 前，不用本地词表、正则或句式推断语义。模型能力必须可替换，宿主负责权限、来源、版本、取消和播出权。依赖模型的新设计先核对[宪章 III](../../.specify/memory/constitution.md#iii-度量先于假设)和[证据索引](research.md#按问题查证据)。历史报告中的“下一步”仅代表当时的建议。

| 任务 | 实施起点与限制 |
|---|---|
| T030 → T031 基础库存抽样 | [T013](research.md#t013--phase-1-工程决策基线-22773ed已验收) 已允许隔离开发。先核对初始偏移 d=0 时的 79/80、94/95、无候选、14 天边界、同类最近两次、停用和越权返回。已有 [T005d 测试](../../Packages/MiniMateKit/Tests/MMConversationTests/TreasureProbePolicyTests.swift)是对照，生产宿主仍需验证。基础抽样不依赖模糊检索或工具调用。 |
| T030a、T030b → T031 检索注入 | [R9–R11](contracts/retrieval.md) 分别约束检索、提示和本轮生效。R9 未通过，旧冻结不复用。按对应任务依赖推进，不自动重跑历史实验。 |
| T032 和 T033 | 题面、提示和揭晓见 [C3](contracts/conversation.md#c3-互动规则)。实际启用前核 [R7](research.md#分支启用与集成验收参考)。T033 依赖 T023、T029a、T031、T032，按 [Q3 与 W3](quickstart.md#q3--us3)验证真实入库后新会话的普通点播。点名复述、手工传入正确 ID 或只验证选择器均不能替代该路径。 |

- [x] 5A 个人版[持久化收藏偏好和普通重温](../../docs/handoffs/014-phase5a-treasure-device-handoff.md)、[点播标记与本机预览](../../docs/handoffs/014-phase5a-treasure-signal-handoff.md)。用户确认重温有成功案例，连续同类强制换新符合预期。保留 T031 找回与 T033 完整验收。
- [x] 5B [空闲自动整理与冷启动补收](../../docs/handoffs/014-phase5b-treasure-idle-handoff.md#真机验收)。用户确认留在形象页自动收藏、杀掉 App 后重启两项真机场景通过。补收最多仅点名，关闭时只做普通记忆。手动提前触发限 Debug。

- [x] T030 在 MMConversationTests 穷举 C2 桶边界、权限、缺池、近期两次、跨会话冷却、重听和停用。换选择实现强返已过滤 ID，宿主必须拒绝。
- [ ] T030a [依赖 T019、T030、R9] 在 MMMemoryTests 先测 S3 失效与零候选，再实现已选索引、查询和排序。复用探针验证过的纯算法，不链接 MMProbeCore 到 App。
- [ ] T030b [依赖 T030a、R10、R11] 在 MMConversationTests 覆盖 C4 乱序与跨轮，再接入选定提示与时序。确认旧候选不可见、普通首句不等待。
- [ ] T031 [基础库存抽样依赖 T019、T030；涉及检索注入另依赖 T030b] 在 MMConversation/Treasure 实现选择器和按类型、来源、线索检索。覆盖无结果、两条线索消歧、直接复述、改编授权撤回及没有偏好证据的回答。
- [ ] T032 [依赖 T031] 先测再实现题面、等待、提示、同义答案、揭晓、退出、角色互换。检查 TTS 输入和上下文在揭晓前不含谜底；只有真实答题事件可更新胜负依据。
- [ ] T033 [依赖 T023、T029a、T031–032] 执行 Q0、Q3 与 W3 隔离集成。用实际自动提取的原文跨会话验证普通点播随机重温，另验点名复述和挑战。不得手工补正确候选，记录首个丢失阶段。

## Phase 6 · US5 专属趣梗与主动邀请（FR-12–14）

- [x] 个人版[主动邀请](../../docs/handoffs/014-phase6-treasure-invitation-handoff.md)和 [Debug 邀请链路](../../docs/handoffs/014-phase6-invitation-preview-handoff.md)已交付。两种构建均已通过。用户在真机收到过邀请，并核对了模型选择 `none` 的详情。
- [ ] 补齐[真机观察](quickstart.md#个人版主动邀请)，包括打断、离页、无人、频控、回应承接和预览清理。个人试用不替代 T036–T038、R0、T028a、R5 和 Q5。

接续时先看 [T035-P 个人版日常接梗](#个人版日常接梗)和 [Phase 5 的结论与可复用范围](research.md#phase-6-接续索引)，再查[现行架构决策](contracts/capabilities.md#现行架构决策)、[互动规则](contracts/conversation.md#c3-互动规则)和 [Q5 验收](quickstart.md#q5--us5)。个人版收口未解除下列正式依赖。

- [ ] T034 [依赖 T013、R8] **暂缓（2026-12-19）**。[偏好学习与收藏层次](spec.md#t034-偏好学习与收藏层次)当前收益有限，不纳入个人版 Phase 6 收口范围。正式 T035 的依赖保留。恢复时先测反馈作用域、重复事件、分值上下限、沉默与双方跨会话引用，再实现偏好及收藏层次。用户喜欢与小瓜偏好使用不同证据。
- [ ] T035 [依赖 T033–034] 在普通回复中接入语境判断、专属梗匹配与低频引用。先测相同关键词的正反情境、迟到、停用与不中断普通首句，再接入引擎。
- [ ] T036 [依赖 T013、R0] 用假时钟先测邀请由头过期、跨日、重启、关闭与互斥，再写独立邀请策略。只输出提议或放弃，不直接驱动声音或形象。
- [ ] T037 [依赖 T028a、T036] 在 App 形象页与设置页接入邀请及关闭开关。复用普通打断，拒绝或沉默后消费由头。禁止套用 009 首次问候不可打断行为。
- [ ] T038 [依赖 T035、T037] 执行 Q5 与 R5，记录禁用场景、抢占、忽略和恢复。任何误发声阻断主动邀请发布。

## Phase 6A · US6 原创与个性化（FR-18–22，依赖 T013 对应分支放行）

**整阶段暂缓（2026-12-19）**。T038a、T038b 均不在本版实施。使用当前版本一段时间后，结合[实际场景与预期价值](spec.md#phase-6a-原创与个性化)分别评估是否恢复。保留下列原任务和依赖。

- [ ] T038a [依赖 T021–024，同步核查 T012d 的接入缺口] 在 MMCore 和 MMConversation 先测任务与素材策略组合，再让直接原创共用候选校验、单次播放、取消和避重登记。用假时钟证明不等待可选检索，测试停用、无历史模式、偶发重复的反馈与无法安全判定时的处理。无个性化能力也应能在空箱完成新作。
- [ ] T038b [依赖 T038a、T012e、T019、T031–033] 在 MMMemory 和 MMConversation 先验证必要线索、权限范围、来源失效和虚构隔离，再接入个性化。用用户原作、许可角色、不可用材料、迟到、改口和多源单删跑 Q9。可选增强受阻时只交付安全的自由创作，指定素材不得悄悄替换。

## Phase 7 · 联合验证（依赖 T024、T029a、T033、T038 及已放行的 US6 分支）

- [ ] T039 执行 Q0 完整包测试与两种构建，回归既有指令、断网、重连、打断和普通记忆。核对探针选用的策略与生产版本一致。
- [ ] T040 执行 Q0–Q9，逐条记录 SC-1–10 的分母、实测、失败例与修复后复测。用新脚本盲评，禁止直接引用探测成绩作为发布成绩。
- [ ] T041 将结论写回 research.md，核对 003 标签与引擎契约、004/012 数据边界和 specs 索引。实测推翻选型时修订 docs/tech-selection.md。按项目要求独立复审，等待用户验收。
