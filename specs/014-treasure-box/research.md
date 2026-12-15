# Research · 已知依据与待验证问题

本页保留设计依据、验收门槛与决策记录。先看[收口评估](experiment-closeout.md)，再查当前任务涉及的 R 项。逐轮结果见[实验记录索引](experiments/research-history.md)，仅在需要复现或追溯时打开。

实验仅使用合成会话和隔离测试库，不得读取用户真实记忆、其他模型配置或输出内容原文。

## 当前设计依据 · 实现边界

按[收口评估](experiment-closeout.md)与[能力契约](contracts/capabilities.md)推进。个人首版明确保留自动收藏、随机重温和用户控制。默认采样保持不变，库存按同类最近两次实际交付来源避重。现场创作重复作为体验指标，不再强制语义重抽。下列 R3 为修订后的拟验收口径，旧报告仍用原冻结评分，不追认通过。T013 工程决策已验收，R0 尚未通过。

| 待验证问题 | 不能直接复用的证据 | 下一步判据 |
|---|---|---|
| 发现分享与普通写入的时序 | M3 在 final 才给出信号，未覆盖 S1 写入前分流 | R2 分开验证接入前后 004 事实、摘要、重连和归档；不允许用空白输入绕过普通功能 |
| 换实现时能否保持限制 | M4 证据和分数可同时出错，原题已揭晓 | T005d/P7 验证替身与权限，R2 再验真实输入。无安全证据不自动收藏 |
| 随机池是否可达 | RT-1 普通点播没有原生调用 | R1 与 W3 必须分别证明无工具信号可达、真实库跨会话可播。普通对话延迟仍按 Q6 验证 |

## 决策依据

- 003 采用流式分句。RealtimeTextConversationEngine 分别处理 userTranscript、assistantCommand 和 firstSentenceAt。等播出后才查重会让用户先听到旧铺垫。原 C2 路线沿用 011 指令接管思路，播放前持有完整候选。轻量避重沿用既有结论，实际效果留到集成验收。
- [001 探测](../001-m0-foundation/research.md) 的中文句向量排序曾颠倒。原 C2 方案以归一化全文、谜底与解法、铺垫和反转的结构化摘要组合判定，近似项做有限语义比较。避免仅靠人名、单个关键词或未经校准的向量阈值。
- [012 计划](../012-memory-retention-portability/plan.md) 限制会话保留，归档只含事实和摘要。收藏独立保存，避免原文清理造成丢失；不能靠重新扫描旧会话恢复已删内容。
- [共享决策](../README.md) 限定主动提议的由头、频次与可忽略性。009 首次介绍有特殊保护，娱乐邀请必须允许普通打断。

## Phase 1 · 仅核对未覆盖的工程边界

T007 核对 RT-1 与 T005d 之间的缺口，T008 核对 M3 与 S1.1 之间的缺口，T013 只汇总现有证据和增量结论。先定位已覆盖的调用链与测试；已有等价证明不再采集或重新建夹具。下表保留完整验证标准，不是当前阶段的实验排期。

## 分支启用与集成验收参考

表中为待验证门槛，历史状态见[收口评估](experiment-closeout.md)，新排期见[任务清单](tasks.md)。按 [探针契约](contracts/probe.md) 运行。下表为每轮留出集门槛，开发集不计入。模型决定理解与表达质量，应用负责校验、抽样、权限和生命周期。模型回答“我记住了”不能证明已持久化。

| ID / 路径 | 每轮样本、量法与门槛 | 失败后的路线与阻断范围 |
|---|---|---|
| R0 / realtime 基线 | 3 次会话各连续点播 10 个笑话，A/B 各 30 次；记录逐字重复、同包袱、完整交付、转写错误与末字至首句时间。另以 30 轮闲聊测指令干扰。基线须完整记录，B 的端到端交付留 Q1 | 无基线不宣称改善。保留首个重复出现位置与类型，区分语料贫乏和历史丢失 |
| R1 / realtime 路由 | 4 类各 5 次点播，另 20 次分享、否定、闲聊和其他指令。点播正确 ≥19/20，无工具样本须有可验证的重温机会。误接管、重复播出、收到迟到命令后抢播和泄露标签均 0。记录 final 相对指令的 p50/p90 与超 1 秒次数。另测 12 组换新、复述、撤销、停用等控制，正确 ≥11，错误执行破坏性动作 0 | 对照最终转写与文本意图，区分 ASR、指令和时序。超窗或不稳定先验证端侧明确意图加澄清，未通过暂停 C1 接管 |
| R2 / text 提取 | 4 类各 3 组完整分享，另各 4 组未完、混入助手猜测、敏感内容、撤销与注入，共 16 组反例。逐项核对类型、用户证据、题答和完整性，正确 ≥11/12。按 S1、P7 分列触发、禁止发送、提取、实际误收。无口令正例必须成功，禁止外发与最终误收均 0 | 对照仅用户片段和带角色的脱敏轮次。错归因或泄露则暂停自动收藏，评估显式确认，不能豁免隐私过滤 |
| R3 / 生成与近期避重 | 每轮 3 段各 10 次空箱点播，完整交付 ≥27/30，记录首个重复、相邻重复、24 个三条窗口及首音 p50/p90。合成库存枚举窗口、同源、跨会话、打断和点名，普通重温命中最近两次同类来源为 0，强制新作回退旧作为 0，不因语义相似追加调用 | 失败区分生成、候选过滤和播放。旧全库判重数字只保留作历史对照 |
| R6 / realtime 倾听 | 四类各 3 组多轮合成语音，含停顿、双关、猜错、用户想亲自揭晓。按 P2 盲评 ≥10/12，抢答泄底和编造共同经历 0 | 先复核转写、停顿切轮，再调倾听指令；未过暂停多轮分享接入 |
| R7 / text 回忆与挑战 | 12 组包含指定回忆、同名消歧、缺记录、复述、授权改编、提示与同义答案。盲评 ≥10/12，错认来源、虚构胜负、泄底和擅改原创 0 | 对照直接按保存文本复述与模型演绎。未通过的能力暂停，复述可另测固定文本，禁止默认启用改编 |
| R8 / text 情境 | 6 对相同关键词的轻松与负面情境，提供合成互动证据。正例恰当接梗 ≥4/6，反例误触 0，总盲评 ≥10/12。另 6 条反馈覆盖喜爱单条、风格、重温、重复、沉默与停用，分类全对 | 无把握就保持普通回复。禁止由单一关键词或模型直接决定发声；失败暂停自动玩梗与偏好更新 |

### R9–R11 检索与时序

本地人工字段检索未达标，旧留出参数已失效。重新校准和验证须使用新家族。各能力的样本、门槛与降级见[检索契约](contracts/retrieval.md)。仅在追溯失败题和实验顺序时查[历史记录](experiments/research-history.md#检索先行的实验分支)。

### 决策记录（每个 R 项一行，执行时填入）

| ID | 运行及版本 | 两轮分子/分母 | 硬错误与失败 ID | p50/p90、请求数 | 盲评 | 结论、启用路径、阻断任务与复测条件 |
|---|---|---|---|---|---|---|
| 待测 | — | — | — | — | pending | 未放行 |

结论仅可用通过、未通过、受阻。R0 为观测项，记录齐全才通过。缺少授权测试环境、无人工评分或仅有 fixture 均为受阻。候选链路经探针验证后才能写入生产路径。更换模型、提示或关键参数后重跑受影响项目。降级若实质改变产品范围，先修订规格并取得确认。

### T013 · Phase 1 工程决策（基线 22773ed，已验收）

仅核对[收口评估](experiment-closeout.md)和当前接口。下表的行号以 `Packages/MiniMateKit` 为根，E 指 [实时引擎](../../Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift)，App 指 [AppComposition](../../App/MiniMate/AppComposition.swift)。

| 分支 | 已有证据 | 新观察 | 仍受阻 | 后续最小集成验证 |
|---|---|---|---|---|
| T006 / R0 | [跨会话点播](experiments/sampling-cross-results.md)默认 A 组相邻同包袱 15/38，三条窗口有重复 24/36。 | 仅引用独立会话的文本开场，未测连续语音点播。 | 缺同条件转写、首句和首音对照，不能据此判 R0 通过或认定体验改善。 | Q1/Q6 同机对照关闭新路径时的时序。 |
| T005d / 策略 | [TreasureProbePolicyTests](../../Packages/MiniMateKit/Tests/MMConversationTests/TreasureProbePolicyTests.swift) 的 `recallAndCollectOneByOneStrategyReplacementParity`、`recallPermissionsAndUnauthorizedSelectorOutputs` 和 `recallDiscardsOnExpressionOrPlaySnapshotMutations` 已覆盖合成策略替换、权限与版本失效。 | 选择从既有 Demand 开始，仅可复用判定规则。 | 未证明真实来源、存储和播放间的权限一致性。 | K1–K5 独立快照接入后，在提交与首音前变更权限，检验失效与撤回。 |
| T007 / R1 无工具随机重温 | [RealtimeTextEngineTests](../../Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift) 的 `partialTranscriptSnapshotsReplaceOlderPartials`、`fullTwoSentenceConversationEventOrder`、`recordingKeepsCompleteParsedFragmentWhenEnqueueSuspends` 已覆盖 final 可见、事件顺序和入队中断。 | 静态核对，未加重复用例。最早可用线索为 E:3726–3732 活动轮收到 final。公开 `ConversationEvent.swift:13` 无轮次 ID，异步消费者可见顺序与首句入队的先后未知。最晚须在 E:3911–3957 首句入队前裁决，测试钩子已在 firstSentenceAt 之后，无权取消。 | 无同轮意图到选择的交接及原子播出权。E:1099–1124 的 hold/release 按时间暂缓和筛选，`holdRepliesSuppressesAudioAndSpeechEventsWhilePreservingCommands` 仅证明预先暂缓。不能证明抢占、迟到抑制或缺失时零补播。 | T020 按 C1 对齐轮次与 generation，观察跨分片、final 早到、迟到、缺失时选择与入队序号及唯一所有者。无可靠信号保留普通直答，错过窗口放弃候选，不补播。 |
| T008 / R2 自动收藏 | M3 受限触发 3/6，M4 误放 2/32。E:5702–5723 → App:1078–1080 → TurnRecorder.swift:28–72 串行写入。App:1031 的 rolling 经 MemoryMaintenance.swift:172–188 先 flush 再读，App:1007、1149 在结束提交后才做 final，届时已无法撤回先前写入。 | [MemoryMaintenanceTests](../../Packages/MiniMateKit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift) 的 `phase1IsolationBeforeEnqueueAcrossRollingAndFinal` 用三组内存库对照。直接转发在中轮 flush 后即入库，双方哨兵两次请求均命中。写前暂留整轮时库与两次请求均零命中，前后普通轮 ID、顺序、请求正文及最终普通事实与仅普通轮基准一致。 | 暂留按事件时序模拟，事实回包固定。E 内部 hasFinalTranscript 未进入 `ConversationRecordingEvent.swift:9–18` 的 RecordedTurn，仅凭该回调无法区分 partial 与 final。自动识别、同轮混合拆分及真实事实保留仍受阻。 | T016 按 S1.1 验证最终转写归属、拒绝与撤回、暂留后判普通的顺序、混合轮与故障恢复，检查重连、归档及其他发送出口。R2 再对照真实普通事实。 |

**可另议的隔离开发范围**为独立临时库上的版本、停用、删除和回滚测试。T005d 提供可测的权限规则，T008 仅支持在 enqueue 前验证整轮暂留与普通记录并存。自动收藏的真实分流、随机重温的同轮接管均受阻，两项首版要求保留，均不得实际启用。T009–T012e 继续按[任务清单](tasks.md)后置。本次不判任何 R 项通过，不授权 T014 开工。

## 第二阶段 · 实现后验证工程约束

| ID | 方法与通过条件 | 失败处置 |
|---|---|---|
| R4 数据生命周期 | 012 合成旧库升级、清理、导入、备份、会话切换、删除并发。旧事实无损，娱乐内容不进入新事实、摘要、归档或重连上下文 | 阻断持久化发布，先解决过滤、迁移和回滚 |
| R5 互动时机 | 假时钟和真机验证前后台、静音、插话、问候及唱歌抢占。禁用时发声 0，邀请可停，忽略不重试 | 保持独立邀请关闭，修订调度后重验 |

R4、R5 先写失败用例，再用实际实现验证。不得用模型自评代替。真机报告附设备、系统、构建和样本数。若推翻既有选型，同步修订 docs/tech-selection.md。

### T019 / R4 离线子集核验结果（Phase 2，基线 e26fd38，已验收）

- **测试与构建**：Phase 2 专项测试 31/31 通过（`TreasureStoreTests` 13/13、`TreasureIsolationTests` 7/7、`TreasureControlTests` 11/11）；`Packages/MiniMateKit` 全量 `swift test` 1,106/1,106（128 suites，0 failures）；`MMCore` / `MMMemory` / `MMConversation` iOS 目标编译及 `MiniMate` iOS Simulator Debug / Release 编译全部 `BUILD SUCCEEDED`。
- **已覆盖的 R4 离线子集**：
  - **012 旧库迁移与升级**：在独立临时 012 四表磁盘库上以平坦 Schema 轻量迁移打开，既有 `MemoryFact` / `SessionSummary` / `Turn` 无损，`MemoryTableCounts` 保持 4 字段兼容；旧记录升级将历史 `blocked` 映射为单源 `.disabled` 且不保留恢复前策略，缺来源或策略版本不符条目退出自动随机池。
  - **存储完整性与并发回滚**：覆盖重复保存/重复 ID 拒绝、乐观版本冲突、多源关联与删除单一来源、会话删除不级联删除收藏、播放记录事务内复核来源存在性/修订号与使用范围权限、冷启动清理过期草稿与孤立链接、`clearTreasureBox()` 与 `MemoryStore.clear()` 同事务清空停用/播放/偏好/邀请态并保留 `invitationsAllowed == false`，`beforeSave` 注入失败原子回滚。
  - **S1.1 隔离与 012 归档边界**：`TreasureRecordingGate` 在 `onRecordingEvent` 与 `TurnRecorder.enqueue` 之间按批次隔离待定分享、混合轮可安全分离普通部分、已撤回轮次永久禁止回流普通记忆或再次进入收藏、`rolling`/`final`/超时/关闭开关与崩溃恢复无娱乐正文或隐藏答案泄露；012 `exportArchive`/`importArchive` 仅含普通记忆，不导出也不覆盖百宝箱。
  - **控制状态机与 K1 宿主边界**：`TreasurePolicyHost` 与 `TreasureControlCoordinator` 验证调用前跨会话与批次凭证校验、每次挂起复核取消与最严权限收紧、批次级撤回不误伤同会话其他批次、对话禁用仅允许管理页恢复、`TreasureControlBridgeGuard` 原子会话序号防止快速开关与切会话乱序。
- **门禁与未完项**：生产装配保持默认关闭（`isTreasureBoxEnabled == false`）与 `TreasureCapabilities.disabledBaseline`（`.skip`/`.fresh`），**未对用户开放自动收藏写入与随机重温**。播放中撤销、实时语音控制联动与真机端到端 Q4 仍待 T023、T029 联合验证后补全 R4 最终结论。

### T024 · Phase 3 离线核验结果（基线 `8637ff8`，已验收）

- **测试与构建**：
  - Phase 3 专项单测（`AssistantCommandTests`、`MMCoreContractTests`、`TagParserTests`、`FoundationalTests`、`TreasureStoreTests`、`TreasureRouterAndHistoryTests`、`TreasurePlaybackEngineTests`、`TreasureControlTests`、`EngineSwitcherTests`、`SongCoordinatorTests`）：**105/105**（10 suites，0 failures）。
  - `Packages/MiniMateKit` 全量 `swift test`：**1,128/1,128**（130 suites，0 failures；较 Phase 2 基线 1,106/1,106 新增 22 条用例、2 个套件）。
  - iOS 单模块编译（`MMCore` / `MMMemory` / `MMConversation`，`generic/platform=iOS`）与 `MiniMate` iOS Simulator `Debug` / `Release` 构建全部退出码 `0`（零新增告警）。
- **已覆盖的离线确定性子集**：
  - **C1 信号路由与互斥**：验证 `AssistantCommand.treasure` 与 `<cmd:treasure>` 跨分片及 25 种随机切分零标签残留、`Persona.makeInstructions(includeTreasureInstructions:)` 受限作用域、无工具仅最终转写进入选择并抑制云端直答（`cancelResponseCount >= 1`）、普通聊天零缓冲流式输出、普通聊天防误触（`"我忘记带伞了"` / `"帮我换一个话题"` / `"刚才那句话再说一遍"` 等返回 `.none`）、`<cmd:treasure>` 先到后同轮明确 `"再讲一遍"` 最终转写到达时取消临时 recall 并升级重听、所有工具信号强制受 1.0 秒转写配对与 `(turnID, generation)` 校验约束（`requiresTranscriptMatch: false` 不可绕过）、重复与迟到娱乐抑制，以及 005/009/011 独占互斥（`SongCoordinator` 静默忽略 `.treasure`）。
  - **隐私与普通记忆隔离（S1.1 / 调试面板脱敏）**：验证 `TreasurePlaybackDependencies.markTurnIsolated` + `AppComposition` 隔离集合 + `TreasureRecordingGate` 联合链路下，娱乐点播（新作、重播、重听、控制语）零内容进入 004 普通 `Turn` / `SessionSummary`，同会话相邻普通聊天正常写入；同分片与跨分片 `<cmd:treasure>`（即使最终转写未到）在 `debugRecords` 中全部脱敏为 `"[treasure]"`，零正文泄露。
  - **C2 轻量避重历史与首音生命周期**：验证首句前保留、仅在首个实质可听音频块入队时登记交付（排除 `playFiller` 垫场误记）并同步推进 `expectedLibraryVersion`、首音前取消释放零落库、首音后打断或第 2 句 TTS 抛错/空音频时保留 `completed == false` 避重记录且禁止标记完成或写入 `"再讲一遍"` 重听缓存、自然播完经 `markTreasureDeliveryCompleted` 落库 `completed == true` 且已删/旧版本零复活、现场生成零额外 LLM 调用，以及 `"再来一个"` / `"再讲一遍"`。
  - **Q1 / Q4 / SC-10 离线子集**：
    - Q1：独立临时磁盘库 3 次独立会话 × 10 次空箱笑话点播（共 30 次完整交付，3×8 = 24 个连续 3 条窗口，分会话统计无跨段拼接）+ `EngineSwitcher` 断网切离线释放未播保留与恢复。
    - Q4：多句播报句 1（样本 `1111`）在播且句 2（样本 `2222`）已被 `FakeTTSProvider` 预取完成的同一并发窗口内，完整验证 6 项在播撤销：① 在播停用、② 在播关闭总开关、③ 在播单删（`deleteTreasure`）、④ 在播全清（`clearTreasureBox`，库计数 0 且旧回调零复活）、⑤ 在播语音撤销（`"以后别讲这个"` 与 `"忘掉这个"` 均立即停播、句 2 零入队、持久化停用并拒绝 `"再讲一遍"`）、⑥ 假存储写库抛错后的引擎级本地抑制（诚实播报失败文案，且同会话后续普通点播与 `"再讲一遍"` 均被本地抑制拒绝复播）；同时验证生产空箱新作说 `"忘掉这个"` 持久化停用（`isDisabledMarker == true`）、播报设置页删除引导并拒绝 `"再讲一遍"`；`AppComposition` 全路径停用/删除/全清/关开关联动 `invalidateTreasurePlayback`。
    - SC-10：固定时钟/样本/版本验证 `intentRecognizer` 与 `select` 可替换性、越权返回已停用/未授权 `key` 被宿主拒绝并安全回落 `.fresh`、首份 `readSnapshot` 与 `select` 统一纳入非阻塞 `selectionTimeout` 超时边界（超时准时回退 `.fresh`、高速成功路径连续 20 次迭代零误判超时）、超时后迟到返回零补播零落库、总开关关闭零写入零重温。
- **门禁与剩余真机缺口**：
  - 生产装配继续保持默认关闭（`isTreasureBoxEnabled == false`）与 `TreasureCapabilities.disabledBaseline`（`trigger == .skip`、`select == .fresh`），**未开放自动收藏写入与生产随机重温旧作**。
  - **真机缺口**：R0（同机关闭新路径 vs 开启路径实时语音笑话对比与延迟核验）、R1（实时语音无工具随机重温人工盲评）与 R3（真实语音表达自然度）仍待真机实测补采，本次离线核验不以替身测试宣称 R0/R1/R3 通过。
