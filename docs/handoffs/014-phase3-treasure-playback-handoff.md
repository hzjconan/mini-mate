# 014-treasure-box Phase 3（US1 受控播放与空箱去重 · T020–T024）执行单

- **状态**：已验收收口（1A 2A 3A）
- **任务分工**：自动选择 → 主会话设计 + 独立复审（因涉及 `MMCore`/`MMConversation` 核心契约与复杂并发/打断/预取竞态；实施与返工由隔离实施员执行）
- **Git 基线**：`main` @ `8637ff8`
- **关键基线**：Swift 6.4（`swift-tools-version: 6.2` 严格并发）、SwiftData、Swift Testing；前置 T005、T005d（1B）、Phase 1（T007/T008/T013）、Phase 2（T014–T019，1A 2A 3A，全包 1,106/1,106）均已验收
- **拍板决议摘要**：`1A 2A 3A`（用户批准按全部推荐项实施：一次交付完整 Phase 3 T020–T024 且生产保持默认关闭/`trigger = .skip`/`select = .fresh` 保守基线；`TreasureInstructions` 单源维护第 8 条并经 `Persona` 开关与 `AppComposition` 条件注入；T024 执行离线 Q1/Q4/SC-10 确定性子集与全量单测/构建并在 `research.md` 如实记录离线结论与真机 R0/R1/R3 缺口）
- **红线**：
  - 完整继承根目录 `AGENTS.md` 与 `.specify/memory/constitution.md` 全部红线：严禁读取或触碰用户真实收藏/记忆库、其他模型厂商配置（连厂商名称也不行）、私人录音（`Assets/voice-samples/`）；严禁把 API Key 写入仓库/日志/夹具；严禁向日志、调试面板、指标或错误消息输出百宝箱正文、标题、答案、提示和结构键（仅记录数值、阶段、版本与原因码）。
  - 严禁在生产模块（`MMCore`、`MMMemory`、`MMConversation`、`App`）链接或引用 `MMProbeCore`；严禁将模型 ID、评分阈值、两次调用假设或厂商协议固化在功能代码与存储中。
  - 遵守 T013 / K1–K5 门禁：生产装配保持默认功能开关关闭（`isTreasureBoxEnabled == false`）、自动收藏 `trigger` 保持 `.skip`、生产随机重温 `select` 保持 `.fresh` 保守基线（不提前开放自动收藏写入与生产随机重温旧作，直至对应 Phase 4/5 与 R1/R2 放行）；本阶段仅在离线测试中用替身验证可替换 `select` 回放/越权/迟到路径，并在用户手动开启总开关时运行 US1 空箱受控播放、轻量避重历史、语音控制与在播撤销。
  - 设计期只写本执行单，不改代码、测试、配置或历史产物；未经用户明确确认验收，不勾选 `specs/014-treasure-box/tasks.md`，不提交、推送或修改台账。

---

## 上篇

### 1. 任务目标与选择理由
- **交付目标**：完成 `014-treasure-box` Phase 3（`T020`–`T024`），交付 US1「今天讲点新的」（FR-01–03）与 C1/C2 生产受控播放闭环：
  1. `MMCore` 扩展 `AssistantCommand.treasure` 与跨模块播放/意图/交付完成契约；`MMConversation` 同步 `TagParser`、`Persona`（含受限作用域 `TreasureInstructions`）、`SongCoordinator`、`OfflineConversationEngine`、`EngineSwitcher` 与测试 fake。
  2. 落地可替换意图信号 + `TreasureTurnSignalRouter`（C1 跨分片标签、无工具最终转写进入点播、仅工具 1 秒超时与轮次校验、重复与迟到事件、原子播出权、005/009/011 互斥）。
  3. 落地跨会话轻量避重历史（`TreasureRecentHistory`）与 `MemoryStore+Treasure` 完成态更新，实现首句前保留候选、首个可听实质音频才登记、首音前取消释放、首音后打断避重、现场生成零额外 LLM 重抽调用，以及 `"再来一个"` / `"再讲一遍"`（FR-02/03）。
  4. 接线 `RealtimeTextConversationEngine` 与 `AppComposition`，贯通 FR-10 语音控制、设置页在播撤销、数据版本复核与**预取旧句防泄漏**。
  5. 执行 T024 确定性离线验收（Q1 空箱 3×10 跨会话子集、Q4 在播与语音控制子集、SC-10 替换性、全包单测与 iOS 模块/Simulator Debug & Release 构建），将离线结论与剩余真机 R0/R1/R3 缺口如实记录回 `specs/014-treasure-box/research.md`。
- **选择理由与前置核验**：用户指定推进 `014-treasure-box phase 3`。上游依赖 T007/T013（Phase 1）与 T014–T019（Phase 2）均已验收；`MMCore/Treasure`、`MMMemory/MemoryStore+Treasure`、`MMConversation/Treasure/TreasureControlCoordinator` 与 `AppComposition` 门禁底座均已就位，满足 T020–T024 全部工程前置。
- **摸底关键发现与风险**：
  1. **垫场短句（`playFiller`）与实质首音混同陷阱**：`RealtimeTextConversationEngine.swift:4426` 在播完垫场词（如“嗯…”）时即调用 `markTurnHasPlayedAudio(turnID)` 置 `hasPlayedAudio = true`。若百宝箱把 `hasPlayedAudio` 当作「首个可听音频」，会在实质内容尚未开播、被取消或撤销前错误登记避重历史。必须为百宝箱独立维护 `hasPlayedTreasureContentAudio`，仅在 `playSentence` 实质内容首个非空音频块入队 `audioIO` 时触发登记。
  2. **首音登记递增 `libraryVersion` 自失效陷阱**：`MemoryStore.recordTreasureDelivery`（`MemoryStore+Treasure.swift:724-725`）在首音落库时会把 `libraryVersion` 递增（`v → v + 1`）。若在播保留仍拿登记前的旧 `v` 去复核句 2（含已预取句），会导致正常多句播报在第 2 句误自杀。必须在首音登记成功后，把该次保留的 `expectedLibraryVersion` 原子推进为写入返回的新版本号 `v + 1`，此后仅外部变更（停用/删除/全清/关闭）会触发版本号失配并立即拦截预取句。
  3. **既有枚举与指令测试硬约束**：`AssistantCommand.allCases` 在 `MMCoreTests.swift:10`、`AssistantCommandTests.swift:9-15` 有精确数组断言；`SongCoordinator.swift:328-335` 对 `AssistantCommand` 做穷举 `switch`；`FoundationalTests.swift:172-178` 断言 `Persona.makeInstructions()` 默认不含非拍照 `<cmd:...>`。上述位置须同步维护，且百宝箱指令须遵守「Prompt 长度规则作用域陷阱」不得泛化缩短普通聊天或故事长度。

### 2. 待用户拍板的决策清单

1. **Phase 3 交付粒度与生产 `select` 门禁边界**
   - **1A（推荐）**：本单一次交付完整 Phase 3（`T020`–`T024` 全链路），生产 `AppComposition` 保持 `isTreasureBoxEnabled` 默认关闭、`trigger` 为 `.skip`（未开放自动收藏）、生产 `select` 继续沿用保守 `.fresh` 基线（未在 R1 与 Phase 5 通过前开放随机重温旧收藏）；开启总开关后启用 US1 空箱受控播放、轻量交付历史、`"再来一个"`/`"再讲一遍"`、语音控制与在播撤销；引擎层与测试完整验证可替换 `select` 回放/越权/迟到路径。
   - **1B**：拆为两单，先做包内核心 `T020`–`T022`（不改 `AppComposition` 与 `MemoryStore+Treasure` 完成态更新，暂不接在播撤销与 Q4 联动），验收后再开 `T023`–`T024`。*差量：移除下篇 `MemoryStore+Treasure.swift`、`AppComposition.swift` 对应改动、Step 6 与 Q4 在播撤销/App 联调用例，仅保留 `MMCore`/`MMConversation` 路由、轻量历史与引擎基础接线。*

2. **`<cmd:treasure>` 指令说明的注入方式**
   - **2A（推荐）**：参照 `011` `SongInstructions` 范式，在 `MMConversation/Treasure/TreasureInstructions.swift` 单源维护第 8 条指令说明，同时在 `Persona.makeInstructions(..., includeTreasureInstructions: Bool = false)` 提供显式开关入口（默认 `false`，100% 兼容既有 `FoundationalTests`），`AppComposition` 仅在 `isTreasureBoxEnabled == true` 时将其追加到 `extraInstructions`（含首连与 rolling/reconnect 刷新）。
   - **2B**：直接将 `<cmd:treasure>` 说明并入 `Persona.tagProtocolInstructions()` 默认正文（无论总开关是否打开均下发给实时模型）。*差量：修改 `Persona.swift:102-137` 默认输出并更新 `FoundationalTests.swift:172-178` 断言，移除 `AppComposition` 的条件追加逻辑。*

3. **T024 验收口径（离线确定性子集 vs 真机实时语音 Q1/R0）**
   - **3A（推荐）**：沿用 Phase 2 `T019` 口径，本单在离线环境完整执行 **Q1 空箱 3×10 跨会话确定性子集 + Q4 在播与语音控制子集 + SC-10 替换性 + 全包单测 + iOS 模块及 Simulator Debug/Release 构建**，并在 `specs/014-treasure-box/research.md` 如实记录离线通过项与仍待真机补采的 R0/R1/R3 实时语音盲评缺口（零云端请求、不以替身宣称 R0/R1/R3 通过）。
   - **3B**：完成全部离线实现与构建后暂不勾选/收口 T024，挂起等待用户在真机跑完 Q1（3×10 实时语音笑话 + 同机 R0 对照）并回填人工标注后再验收。*差量：下篇代码与单测零变化；仅在 Step 7 结束时增加人工真机 Q1/R0 采数回填阻塞点。*

---

## 下篇

### 3. 现状锚点、K1–K5 契约对齐与环境陷阱

#### 3.1 现状代码锚点（均已核对真实源码）
| 符号 / 模块 | 精确位置 | 职责与约束说明 |
| :--- | :--- | :--- |
| `AssistantCommand` | `Packages/MiniMateKit/Sources/MMCore/AssistantCommand.swift:2-8` | 现有 5 个枚举值；新增 `case treasure`（`"<cmd:treasure>".count == 14 <= 24`） |
| `TreasureTypes` / `TreasureCapabilities` | `Packages/MiniMateKit/Sources/MMCore/Treasure/{TreasureTypes,TreasureCapabilities}.swift` | Phase 2 已建跨模块快照、K1 四注入点、`TreasurePolicyHost.evaluateRecall` 与 `filterAllowedCandidates` |
| `TagParser` | `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift:33-110` | `case "cmd"` 直接调用 `AssistantCommand(rawValue:)`，新增枚举后天然支持跨分片解析 `<cmd:treasure>` |
| `Persona` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:102-163` | 1–6 条标签协议；新增 `includeTreasureInstructions: Bool = false` 保持默认兼容 |
| `SongInstructions` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongInstructions.swift:5-16` | 第 7 条唱歌指令单源范式；`TreasureInstructions` 参照实现第 8 条 |
| `SongCoordinator` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongCoordinator.swift:327-336` | 穷举 `switch command`，须补 `.treasure` 静默忽略，保障 011 互斥 |
| `ConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:17-83` | 扩展默认空实现 `invalidateTreasurePlayback(treasureID:playID:)` 保持第三方/测试 fake 兼容 |
| `OfflineConversationEngine` / `EngineSwitcher` | `Packages/MiniMateKit/Sources/MMConversation/{OfflineConversationEngine,EngineSwitcher}.swift` | 透传 `treasurePlayback` 与 `invalidateTreasurePlayback`；离线态不触发在线百宝箱接管 |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:158-226, 1054-1242, 3199-3370, 3726-3998, 4075-4667, 4852-5173, 5973` | 唯一语音轮次与播放运行体；核心接线点为 `.userTranscript`（3726）、`processTaggedSegments`（3869）、`enqueueSentence`（3934）、`runPlaybackLoop`（4075）、`playSentence`（4443）、`finishTurnPlayback`（4966）、`interruptActiveTurn`（5118）、`executeBargeIn1a/1b`（3199/3317）、`setMuted`（1054）、`enterOffline`（5973） |
| `TreasureControlCoordinator` / `TreasureControlBridgeGuard` | `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureControlCoordinator.swift:11-114, 174-723` | Phase 2 已落地 FR-10 协调器与同步代际守卫；Phase 3 直接接入引擎控制语与在播撤销 |
| `MemoryStore+Treasure` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore+Treasure.swift:600-785, 878-895` | 已有 `recordTreasureDelivery`、`promoteFreshDeliveryToDisabledMarker`、`deleteTreasureDelivery`；新增 `markTreasureDeliveryCompleted` |
| `AppComposition` | `App/MiniMate/AppComposition.swift:285-520, 1139-1147, 1255-1381` | 持有 `treasureSettingsStore`/`treasureCapabilities`/`treasureControlGuard`/`treasureControlCoordinator` 与 `cachedTreasureLibraryVersion`；Phase 3 接入 `activeTreasureEngines`、条件指令与 `TreasurePlaybackDependencies` |
| `MMCoreTests` / `AssistantCommandTests` / `FoundationalTests` | `Packages/MiniMateKit/Tests/MMCoreTests/{MMCoreTests,AssistantCommandTests}.swift`、`Tests/MMConversationTests/FoundationalTests.swift:172-178` | `AssistantCommand.allCases` 精确断言需同步加 `.treasure`；`FoundationalTests` 保持默认兼容并新增开启开关覆盖 |

#### 3.2 K1–K5 能力替换与宿主约束声明（014 必含）
| 注入点（K1 / C1） | 受影响状态与输入边界 | 当前生产实现（Phase 3） | 至少一个测试替身（离线确定性） | 宿主不可绕过的限制与副作用边界 | 取消、迟到与迁移行为 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `intentRecognizer`（C1/K2 意图信号，本阶段新增） | 输入：`TreasureIntentSignalInput`（同轮最终转写、`<cmd:treasure>` 标记、可选工具事件与时间戳、最近交付类型、是否已有可重听新作、时钟）；输出：`TreasureTurnIntent`（`.none` / `.control` / `.repeatLast` / `.recall`） | `DefaultTreasureIntentRecognizer`：纯本地同步规则分类器，不发网络、不增串行 LLM、无存储/UI/凭据引用 | `ScriptedTreasureIntentRecognizer`（按转写/指令输出预设意图或 `.none`）与 `UnreliableToolIntentRecognizer`（模拟缺失/越权/冲突意图） | 宿主先验 005/009/011/静音/离线/暂缓等独占流程；工具信号缺转写或 >1.0s 或轮次/generation 失配时宿主拒绝执行收藏或抢占普通聊天；普通聊天返回 `.none` 零缓冲直出 | 切轮、打断、静音、切离线立即递增轮次 generation 并废弃未决意图；迟到娱乐信号不得补播，迟到控制信号可取消在途/在播 |
| `select`（K1 重温选择，本阶段接入引擎） | 输入：宿主按 K3 与近两次跨会话窗口预过滤后的 `TreasureSelectInput`；输出：`TreasureSelectionProposal` | 生产 `AppComposition` 继续注入 `TreasureCapabilities.disabledBaseline` 的 `select`（恒返 `.fresh`，R1/Phase 5 放行前不开放生产随机重温）；包内另提供 `TreasureRecentHistory.defaultPhase3Selector` 供测试及后续演进复用 | `ScriptedSelector`（返回合法 `.replay(key)` / `.fresh` / `.noMatch`、强返越权/停用/旧版本 `key`、或挂起迟到返回） | 经 `TreasurePolicyHost.evaluateRecall` 执行初始/表达前/首音前三道检查；宿主拒绝一切不在 `allowedKeys`、已停用、已删、版本过期或强制换新下的非 `.fresh` 提议；每轮最多交付 1 个回答 | 选择挂起超时（默认 `0.5s` 可注入时钟）回退 `.fresh` 并丢弃迟到返回；首音前取消释放保留不落库；切换实现或策略版本不改条目 ID 与用户限制 |
| `trigger` / `extract` / `assess`（K1 收藏链路，本阶段沿用） | 沿用 Phase 2 契约，无新增自动收藏写入 | 生产沿用 `TreasureCapabilities.disabledBaseline`（`trigger = .skip`、`extract = []`、`assess = conservativeAssess`） | 沿用 Phase 2 `TreasureControlTests` 替身 | 严禁在本阶段开放自动收藏写入或绕过 `TreasureRecordingGate`（留 Phase 4） | 沿用 Phase 2 批次代际与 `libraryVersion` 失效行为 |

- **SC-10 替换性验收要求**：T020–T024 单测必须以固定时钟/样本/版本验证：① 替换 `intentRecognizer`（无工具仅最终转写 vs 显式 `<cmd:treasure>`）与替换 `select`（不同实现给出等价 `.fresh` / `.replay(key)`）产生完全一致的播出与落库副作用；② `select` 返回未授权/停用/过期 `key` 被宿主拒绝且普通点播安全回落 `.fresh`；③ 异步 `select` 挂起期间发生撤回/停用/删库/全清/超时后迟到返回零补播零落库；④ 关闭 `isTreasureBoxEnabled` 时零交付写入、零重温、零指令注入且普通聊天流式无损。

#### 3.3 环境与实现陷阱
- **Swift 6.4 `Swift.Clock` 冲突**：全部源码与测试必须显式写 `any MMCore.Clock`。
- **沙盒 `swift test` 缓存目录**：沙盒终端运行单测需带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **`objectVersion 77` 文件系统同步组**：`App/MiniMate/` 下文件自动纳入 target，严禁手工编辑 `App/MiniMate.xcodeproj/project.pbxproj`。
- **SwiftData `#Predicate` 限制**：`markTreasureDeliveryCompleted` 查记录仅用本地捕获 `let targetPlayID = playID` 比较标量字段。
- **单向依赖红线**：`MMConversation` 严禁 import `MMMemory` 或 `MMProbeCore`；所有跨模块类型经 `MMCore`，读写与控制桥接全部由 `AppComposition` 以 `@Sendable` 闭包注入。
- **Swift 6 并发与 `OSAllocatedUnfairLock`**：锁内严禁 `await` 或调用外部回调/continuation yield。

---

### 4. 文件改动表与不做清单

| 路径 | 操作 | 职责与边界 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMCore/AssistantCommand.swift` | 修改 | 新增 `case treasure`（`rawValue == "treasure"`） |
| `Packages/MiniMateKit/Sources/MMCore/Treasure/TreasurePlaybackTypes.swift` | 新增 | 跨模块 `Sendable` 类型：`TreasureControlIntent`、`TreasureTurnIntent`、`TreasureIntentEvidenceSource`、`TreasureToolSignal`、`TreasureIntentSignalInput`、`TreasurePlaybackOwnership`、`TreasureDeliveryWriteResult`、`TreasureDeliveryCompletion`、`TreasurePlayReservation` |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryStore+Treasure.swift` | 修改 | 新增 `markTreasureDeliveryCompleted(playID:structureKey:contentHash:expectedLibraryVersion:)`（仅更新既有交付，已删或版本冲突拒绝且绝不复活） |
| `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureInstructions.swift` | 新增 | 单源维护第 8 条 `<cmd:treasure>` 指令说明（显式限定作用域，严禁缩短笑话/故事或干扰普通聊天） |
| `Packages/MiniMateKit/Sources/MMConversation/Persona.swift` | 修改 | `makeInstructions` 增加可选参数 `includeTreasureInstructions: Bool = false`（默认 `false` 零破坏兼容，为 `true` 时拼入 `TreasureInstructions.text`） |
| `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureTurnRouter.swift` | 新增 | C1 路由状态机与可替换 `DefaultTreasureIntentRecognizer`：跨分片标签/最终转写/工具事件归并、1.0s 工具超时与 `(turnID, generation)` 校验、优先级裁决（独占 > 控制 > 明确重听 > 普通点播 > 普通聊天）、原子播出权、去重与迟到抑制 |
| `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasureRecentHistory.swift` | 新增 | T022 轻量交付历史与 C2 近期窗助手：跨会话同类型最近两次来源 ID 展开、新作占槽与连续旧作强制换新判定、点名/重听例外（仍受停用/撤回硬约束）、会话内完整新作缓存（供 `"再讲一遍"`，未播完/被停用/全清即失效） |
| `Packages/MiniMateKit/Sources/MMConversation/Treasure/TreasurePlaybackDependencies.swift` | 新增 | 注入给 `RealtimeTextConversationEngine` / `OfflineConversationEngine` 的 `@Sendable` 依赖包（开关读取、版本缓存读取、`TreasureCapabilities`、可替换 `intentRecognizer`、快照读取、首音落库、完成态更新、`TreasureControlCoordinator`、可配置选择超时与工具窗时长） |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | 协议新增 `func invalidateTreasurePlayback(treasureID: UUID?, playID: UUID?) async` 及默认空扩展实现 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 接入 `treasurePlayback`、C1 路由与原子播出权（普通聊天零缓冲、接管时抑制直答并 `cancelResponse`）、首句前保留、实质首音复核并登记交付（同步推进 `expectedLibraryVersion`）、首音前取消释放、首音后打断保留避重、在播控制语/外部撤销立即停播并拦截已预取句、切离线/静音/停止清理；暴露 `internal` 测试注入点（投递工具信号、观察路由与保留状态） |
| `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 修改 | 透传 `treasurePlayback: TreasurePlaybackDependencies? = nil` 与 `invalidateTreasurePlayback(treasureID:playID:)` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongCoordinator.swift` | 修改 | `case .photo, .photoReady, .photoCancel, .treasure: break` 保持 011 互斥与穷举编译通过 |
| `App/MiniMate/AppComposition.swift` | 修改 | 维护 `activeTreasureEngines` 弱引用表；所有停用/删除/全清/关闭开关及 `TreasureControlHooks.invalidateActivePlaybackAndContext` 联动 `invalidateTreasurePlayback`；`makeConversationEngine` 组装 `TreasurePlaybackDependencies`（生产保持默认关闭、`trigger = .skip`、`select = .fresh`）并按开关条件追加 `TreasureInstructions.text` |
| `Packages/MiniMateKit/Tests/MMCoreTests/AssistantCommandTests.swift` | 修改 | 同步 `AssistantCommand.allCases` 包含 `.treasure` 与 24 字符上限校验 |
| `Packages/MiniMateKit/Tests/MMCoreTests/MMCoreTests.swift` | 修改 | 同步 `AssistantCommand.allCases` 包含 `.treasure` |
| `Packages/MiniMateKit/Tests/MMConversationTests/TagParserTests.swift` | 修改 | 新增 `<cmd:treasure>` 整段/跨分片/随机切分回归 |
| `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift` | 修改 | 保持默认不含 `<cmd:treasure>` 断言，并新增 `includeTreasureInstructions: true` 作用域与文案断言 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/TreasureStoreTests.swift` | 修改 | 新增 `markTreasureDeliveryCompleted` 正例、版本冲突拒绝与已删不复活单测 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TreasureRouterAndHistoryTests.swift` | 新增 | T020/T022 纯逻辑 TDD 单测：C1 分片指令、转写先后、工具超时/失配、重复/迟到事件、优先级与 005/009/011 互斥；C2 跨会话最近两次来源排除、空箱、强制换新、点名例外、首音前取消释放、首音后打断占槽、`"再讲一遍"` 撤销约束 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TreasurePlaybackEngineTests.swift` | 新增 | T021/T023/T024 引擎全链路与离线验收单测：无工具仅最终转写进入选择、普通聊天流式无损、单轮最多一答、首句前保留/首音才登记/首音前取消释放/首音后打断避重、零额外 LLM 调用、`EngineSwitcher` 切离线与恢复、005/009/011 引擎级互斥、语音控制与在播撤销（含预取句 2 零泄漏）、SC-10 替换性、Q1 空箱 3×10（24 窗口）跨会话重启与 Q4 在播控制子集 |
| `specs/014-treasure-box/research.md` | 修改 | 追加「T024 · Phase 3 离线核验结果」记录（如实标注离线子集结论及仍待真机补采的 R0/R1/R3 缺口） |

**明确不做（Non-Goals）**：
- 不实现 Phase 4（US2 自动倾听、分享收集草稿、后台 `extract` LLM 调用、自动入库）。
- 不实现 Phase 5（US3 完整 80/15/5 抽样加权随机池上线、线索/语义检索、猜谜等猜多轮状态机与谜底揭晓）。
- 不实现 Phase 6/6A（玩梗、偏好调分、主动邀请、个性化原创改编）。
- 不改动 `MMProbeCore`、`MMProbeCLI`、`MemoryModels.swift`（既有 SwiftData 表结构零变更）、`MemoryArchiveCodec`、或 `App/MiniMate.xcodeproj/project.pbxproj`。
- 不发起任何真实云端 LLM/Realtime/TTS 请求，不读取任何用户模型配置或真实记忆库。

---

### 5. 接口与行为契约

#### 5.1 `AssistantCommand.treasure` 与 `TreasureInstructions`
- **定义与签名**：
  - `MMCore/AssistantCommand.swift`: 新增 `case treasure`（`rawValue == "treasure"`）。
  - `MMConversation/Treasure/TreasureInstructions.swift`: `public enum TreasureInstructions { public static let text: String }`。
  - `Persona.swift`: `public func makeInstructions(extraInstructions: String? = nil, includeCommandInstructions: Bool = true, includeTreasureInstructions: Bool = false) -> String`。
- **接线与复用**：`TagParser` 自动解析 `<cmd:treasure>` 为 `.command(.treasure)`；`AppComposition` 仅当 `isTreasureBoxEnabled == true` 时将 `TreasureInstructions.text` 拼入 `extraInstructions`（含首次启动、`refreshMemoryContext` 与 `refreshRecoveryContext`）。
- **边界与异常**：`TreasureInstructions.text` 必须显式注明仅在用户明确点播笑话/故事/脑筋急转弯/谜语或要求换新/重讲时才附 `<cmd:treasure>`，普通闲聊和用户分享绝不输出，且绝不缩短笑话/故事的完整讲完规则。
- **兼容性**：默认 `includeTreasureInstructions = false`，既有 `Persona` 调用方与 `FoundationalTests` 行为不变；`SongCoordinator` 显式忽略 `.treasure`。

#### 5.2 `TreasurePlaybackTypes`（`MMCore/Treasure/TreasurePlaybackTypes.swift`）
- **定义与签名**：
  ```swift
  public enum TreasureControlIntent: Sendable, Equatable {
      case doNotRemember
      case explicitOnly(cue: String?)
      case stopTelling(cue: String?)
      case forget(cue: String?)
  }

  public enum TreasureTurnIntent: Sendable, Equatable {
      case none
      case control(TreasureControlIntent)
      case repeatLast
      case recall(TreasureRecallRequest)
  }

  public enum TreasureIntentEvidenceSource: String, Sendable, Equatable {
      case finalTranscript
      case commandTag
      case toolEvent
      case composite
  }

  public struct TreasureToolSignal: Sendable, Equatable {
      public let turnID: UUID
      public let generation: UInt64
      public let intent: TreasureTurnIntent
      public let receivedAt: Date
      public let requiresTranscriptMatch: Bool
  }

  public struct TreasureIntentSignalInput: Sendable, Equatable {
      public let finalTranscript: String?
      public let hasCommandTag: Bool
      public let lastDeliveredKind: TreasureKind?
      public let lastDeliveryUsedStoredSource: Bool
  }

  public enum TreasurePlaybackOwnership: Sendable, Equatable {
      case unclaimed
      case directStreaming
      case treasureFreshDirect(playID: UUID)
      case treasureOwned(playID: UUID)
      case yieldedToExclusiveFlow
      case cancelled
  }

  public struct TreasureDeliveryWriteResult: Sendable, Equatable {
      public let delivery: TreasureDeliverySnapshot
      public let libraryVersion: Int64
  }

  public struct TreasureDeliveryCompletion: Sendable, Equatable {
      public let playID: UUID
      public let structureKey: String
      public let contentHash: String
      public let expectedLibraryVersion: Int64
  }

  public struct TreasurePlayReservation: Sendable, Equatable {
      public let playID: UUID
      public let turnID: UUID
      public let generation: UInt64
      public let kind: TreasureKind
      public let source: TreasureDeliverySource
      public let primaryTreasureID: UUID?
      public let sourceRefs: [TreasureSourceRef]
      public var expectedLibraryVersion: Int64
      public var hasRegisteredAudibleDelivery: Bool
      public let safeShortTitle: String?
  }
  ```
- **边界与异常**：所有字段均 `Sendable + Equatable`；`safeShortTitle` 仅限安全短标题且不记录到日志。

#### 5.3 `MemoryStore.markTreasureDeliveryCompleted`（`MMMemory/MemoryStore+Treasure.swift`）
- **定义与签名**：
  ```swift
  @discardableResult
  public func markTreasureDeliveryCompleted(
      playID: UUID,
      structureKey: String?,
      contentHash: String?,
      expectedLibraryVersion: Int64?
  ) throws -> (delivery: TreasureDeliverySnapshot, libraryVersion: Int64)
  ```
- **接线与复用**：复用 `write { ... }`、`checkExpectedVersion`、`findDelivery(playID:)`、`ensureLibraryStateInTransaction`。
- **边界与异常**：
  - 找不到 `playID`（如在播期间已被单删或全清）抛 `TreasureStoreError.deliveryNotFound(playID)`，**严禁新建记录复活**。
  - `expectedLibraryVersion` 与实际 `libraryVersion` 不符抛 `TreasureStoreError.versionConflict(expected:actual:)`。
  - `structureKey` / `contentHash` 非空时更新；设 `record.completed = true` 并递增 `state.libraryVersion += 1`。
- **中途失败**：由 `write { ... }` 事务回滚，不留脏写。

#### 5.4 `TreasureTurnSignalRouter` 与可替换意图信号（`MMConversation/Treasure/TreasureTurnRouter.swift`）
- **定义与签名**：
  - `public typealias TreasureIntentRecognizer = @Sendable (TreasureIntentSignalInput) -> TreasureTurnIntent`
  - `public enum DefaultTreasureIntentRecognizer { public static func recognize(_ input: TreasureIntentSignalInput) -> TreasureTurnIntent }`
  - `public struct TreasureTurnSignalRouter: Sendable`：按 `(turnID, generation)` 维护本轮信号与原子 `ownership`：
    - `mutating func beginTurn(turnID: UUID, generation: UInt64, isExclusiveFlowActive: Bool)`
    - `mutating func markExclusiveFlow(turnID: UUID, generation: UInt64)`（收到 `.photo`/`.photoReady`/`.photoCancel`/`.sing`/`.singAgain`、静音、`holdReplies`、问候或唱歌时调用）
    - `mutating func receiveFinalTranscript(_ text: String, at: Date, turnID: UUID, generation: UInt64, context: ... ) -> TreasureRouteAction`
    - `mutating func receiveCommandTag(at: Date, turnID: UUID, generation: UInt64, context: ... ) -> TreasureRouteAction`
    - `mutating func receiveToolSignal(_ signal: TreasureToolSignal, context: ...) -> TreasureRouteAction`
    - `mutating func claimDirectStreaming(turnID: UUID, generation: UInt64) -> Bool`（仅 `.unclaimed` 时成功；已被 `.treasureOwned` 或 `.cancelled` 占领返回 `false`）
    - `mutating func claimTreasureFreshDirect(playID: UUID, turnID: UUID, generation: UInt64) -> Bool`
    - `mutating func claimTreasureOwned(playID: UUID, turnID: UUID, generation: UInt64) -> Bool`
    - `mutating func cancelTurn(turnID: UUID, generation: UInt64)`
- **路由与优先级契约（C1）**：
  1. **独占最高**：`yieldedToExclusiveFlow` 一经置位，同轮任何后续百宝箱转写/标签/工具均返回 `.ignore`。
  2. **无工具直达**：仅收到最终转写（无工具事件、无 `<cmd:treasure>`）且 `intentRecognizer` 返回非 `.none` 时，立即返回 `.executeControl(...)` / `.executeRepeatLast` / `.evaluateRecall(...)`。
  3. **工具校验（C1 1 秒窗）**：仅收到工具事件而无同轮最终转写时，处于待配对态（绝不提前执行收藏/控制）；若最终转写到达且 `abs(transcriptAt - toolAt) <= toolTranscriptTimeout`（默认 `1.0s`）且 `(turnID, generation)` 一致，才放行；缺失或超时（`> 1.0s`）或轮次/代际不符一律丢弃，返回 `.ignore`（不得操作收藏、不得抢占普通聊天）。
  4. **重复与迟到**：同轮重复 `<cmd:treasure>` 或重复工具/转写幂等忽略；一旦 `ownership == .directStreaming` 或已进入播放，迟到的娱乐点播/重听/标签一律返回 `.discardLateEntertainment`（零补播、零第二回答）；但**迟到的控制信号**（`.control`）返回 `.executeLateControl(...)` 以取消仍在处理或正在播放的百宝箱操作。
  5. **普通聊天零阻塞**：`DefaultTreasureIntentRecognizer` 对普通聊天（含用户讲述自己故事如“我给你讲个笑话，我们公司今天……”或普通问答）返回 `.none`，绝不抢占、绝不缓冲首句。
  6. **默认本地意图识别覆盖（FR-01–03 / FR-10）**：
     - 控制语优先：`"别记"`/`"不要记"`/`"别收藏"` → `.control(.doNotRemember)`；`"只在我点名时"`/`"点名时再讲"` → `.control(.explicitOnly(cue:))`；`"以后别讲"`/`"别再讲"`/`"别讲这个"` → `.control(.stopTelling(cue:))`；`"忘掉"`/`"忘记"` → `.control(.forget(cue:))`。
     - 重听：`"再讲一遍"`/`"再说一遍"`/`"重讲一遍"` → `.repeatLast`。
     - 换新点播：`"再来一个"`/`"换一个"`/`"讲个新的"`/`"讲个没听过的"`/`"这个讲过了"`/`"听过了"` → `.recall(.ordinary(kind: resolvedKind, forceFresh: true))`。
     - 普通点播（非分享起手、非否定）：`"讲个笑话"`/`"来个笑话"`/`"逗我笑"` → `.joke`；`"讲个故事"`/`"来个故事"`/`"编个故事"` → `.story`；`"脑筋急转弯"` → `.brainTeaser`；`"谜语"`/`"猜谜"` → `.riddle`；若上一条已用旧素材（`lastDeliveryUsedStoredSource == true`），普通点播自动置 `forceFresh: true`（C2 #2）。
     - 显式排除用户分享起手（如 `"我给你讲"` / `"换我给你讲"` / `"我来给你讲"` / `"我教你"`）与否定（`"别讲笑话"` / `"不想听"`），不误判为点播。

#### 5.5 `TreasureRecentHistory`（`MMConversation/Treasure/TreasureRecentHistory.swift`）
- **定义与签名**：
  - `public struct TreasureCompletedFreshCache: Sendable, Equatable`：`playID: UUID`, `kind: TreasureKind`, `text: String`, `emotion: EmotionTag`, `libraryVersionAtCompletion: Int64`
  - `public struct TreasureRecentHistory: Sendable`：
    - `public static func excludedSourceIDs(in deliveries: [TreasureDeliverySnapshot], kind: TreasureKind, limit: Int = 2) -> Set<UUID>`：取同类型按 `startedAt` 降序（同时间按 `playID.uuidString` 升序）前 `limit` 条已首音交付；**新作无 `sourceRefs` 也占 1 格**，多来源全部展开进排除集，跨会话直接由持久化 `deliveries` 计算。
    - `public static func wasLastDeliveryStoredSource(in deliveries: [TreasureDeliverySnapshot], kind: TreasureKind) -> Bool`：检查同类型最近 1 条已首音交付是否为 `.userRetell` / `.adaptation`（用于 C2 #2 避免连续怀旧）。
    - `public static func isPlayIDDisabledOrMissing(_ playID: UUID, in snapshot: TreasureSnapshot, suppressedPlayIDs: Set<UUID>) -> Bool`：用于 `"再讲一遍"` 前复核撤回/全清/新作停用标记。
    - `public static func isItemAvailableForNamedRepeat(_ itemID: UUID, in snapshot: TreasureSnapshot, suppressedTreasureIDs: Set<UUID>) -> TreasureItemSnapshot?`：点名/重听可越过冷却与近期窗口，但 `recallPolicy == .disabled`、已删、缺来源或本地抑制一律返回 `nil`。
    - `public mutating func recordCompletedFresh(_ cache: TreasureCompletedFreshCache)` / `public mutating func recordCompletedStored(itemID: UUID, revision: Int, kind: TreasureKind)` / `public mutating func invalidate(treasureID: UUID?, playID: UUID?)` / `public mutating func clearSession()`。

#### 5.6 `RealtimeTextConversationEngine` & `OfflineConversationEngine` 受控播放接线
- **新增初始化参数**：
  - `RealtimeTextConversationEngine` 与 `OfflineConversationEngine` 均新增可选参数 `treasurePlayback: TreasurePlaybackDependencies? = nil`（默认 `nil`，零破坏兼容）。
- **核心时序契约（T021 / T023）**：
  1. **首句前保留与决策**：
     - 当 `treasurePlayback != nil && isFeatureEnabled() && !isOfflineTransport` 且本轮进入 `.evaluateRecall` / `.executeRepeatLast` / `.executeControl` 时，在首句进入 `PlaybackQueue` 之前完成裁决：
       - 若正在异步裁决，仅对**本轮已识别出娱乐/控制意图**的直答句子暂存到 `runtime.pendingTreasureDirectSentences`（最长受 `selectionTimeout` 限制，默认 `0.5s`，使用注入的 `clock.sleep`）；普通聊天（`.none`）绝不进入此缓冲。
       - **`.fresh` 分支**：以当前 `libraryVersion` 创建 `TreasurePlayReservation(source: .fresh, ...)`，标记 `ownership = .treasureFreshDirect(playID)`，将 `pendingTreasureDirectSentences` 按 FIFO 冲入 `queue`，后续 `textDelta` 继续流式直出——**零额外 LLM 调用**。
       - **`.replay(key)` / `.repeatLast` / `.control` 分支**：原子占领 `ownership = .treasureOwned(playID)`，取消 `fillerTask`，丢弃 `pendingTreasureDirectSentences`，异步调用 `session?.cancelResponse()`（不阻塞本地播报），抑制本轮后续任何云端 `textDelta` 入队，确保**每轮最多一个回答**；将本地选定正文（谜题/脑筋急转弯**仅取 `body`，严禁拼接 `answer`**）经 `SentenceSplitter` 切句入队；若为 `.replay(key)` 则创建带 `primaryTreasureID` 与 `sourceRefs` 的 `TreasurePlayReservation`。
       - **超时 / 取消 / 版本失效**：立即取消在途裁决任务，冲出未播放的直答或安全退出，绝不补播迟到候选。
  2. **首个可听实质音频才登记（排除 filler）**：
     - 在 `playSentence`（`RealtimeTextConversationEngine.swift:4443`）即将向 `audioIO.enqueue` 送入本轮第 1 个实质非空音频块前：
       - 复核 `isFeatureEnabled()`、`!isRevoked`、`currentLibraryVersion() == reservation.expectedLibraryVersion` 以及（若有 `primaryTreasureID`）未被 `controlCoordinator.isSuppressed`。
       - 若复核失败：**直接取消播放并返回 `.cancelled`**，释放保留，**不登记交付**，阻止任何音频入队！
       - 若复核通过：向 `audioIO.enqueue` 送入首个实质音频块后置 `hasPlayedTreasureContentAudio = true`，并登记该次交付（`completed: false`）；登记成功后将 `reservation.expectedLibraryVersion` 原子推进至 `writeResult.libraryVersion`。若写库抛错（如版本冲突/停用），立即取消后续播报避免继续播失效内容。
  3. **首音前取消 vs 首音后打断**：
     - **首音前取消**（`interruptActiveTurn` / `executeBargeIn1a` / `executeBargeIn1b` / `setMuted(true)` / `setGazeDecision(.paused)` / `enterOffline` / `stop` / `invalidateTreasurePlayback` 且 `hasPlayedTreasureContentAudio == false`）：仅释放保留，**零交付落库**。
     - **首音后打断**（上述任一中断且 `hasPlayedTreasureContentAudio == true`）：已登记的 `completed: false` 记录保留在持久化历史中继续占据近两次避重槽位；不调用 `completeDelivery`，不刷新会话内 `"再讲一遍"` 完整新作缓存，也不自动续讲。
     - **自然完整播完**（`finishTurnPlayback` 且 `hasPlayedTreasureContentAudio == true` 且非打断/撤销）：调用 `completeDelivery`（更新 `completed = true` 与完整正文计算的 `structureKey`/`contentHash`），若失败静默吞错不崩会话且不复活已删数据；若为完整新作且当前版本仍有效，写入会话内 `TreasureCompletedFreshCache` 供 `"再讲一遍"`。
  4. **预取旧句防泄漏（关键并发守卫）**：
     - 在 `runPlaybackLoop` 拿到 `currentPrefetched` 准备进入下一句 `playSentence` 之前，以及 `playSentence` 遍历 `prefetched.chunks` 的每个 chunk 之前，**强制执行 `isTreasureReservationStillValid(turnID:)` 检查**（同步核对 `isFeatureEnabled()`、`currentLibraryVersion() == reservation.expectedLibraryVersion`、`!reservation.isRevoked`）。
     - `invalidateTreasurePlayback(treasureID:playID:)`：同步标记匹配（或全量 `nil, nil`）保留为 `isRevoked = true`，清除匹配的会话内 `"再讲一遍"` 缓存，若该轮正是当前活跃轮则立即调用 `interruptActiveTurn(markPlaybackStopped: false)` 冲刷 `audioIO` 并取消 `prefetchTask`。
  5. **连接 FR-10 控制语与在播撤销**：
     - 收到 `.control(intent)` 时，自动解析隐式目标：当用户未给 `cue` 且本会话存在当前在播或最近刚播的百宝箱条目/新作时，绑定其 `explicitTargetID` 或 `freshPlayID + safeShortTitle`；对 `.stopTelling` / `.forget` / `.doNotRemember` 先即时中断在播内容，再调用 `TreasureControlCoordinator.handle(...)`，把协调器返回的诚实确认/澄清/引导/失败文案作为本轮唯一回答播报（绝不谎称删除或保存成功）。
  6. **离线切换同步（`EngineSwitcher` / `OfflineConversationEngine`）**：
     - `enterOffline` 触发时，立即取消在途百宝箱选择任务、释放未开播保留、清掉在途控制等待；离线模式不调用在线 `treasurePlayback`，保持 004 离线闭集意图与预置短句行为不变；重连回到在线模式后可重新参与受控播放。

#### 5.7 `AppComposition` 接线（`App/MiniMate/AppComposition.swift`）
- **定义与签名**：
  - 新增 `private struct WeakConversationEngine { weak var value: (any ConversationEngine)? }` 与 `@ObservationIgnored private var activeTreasureEngines: [WeakConversationEngine] = []`。
  - 新增 `@MainActor private func invalidateActiveTreasurePlayback(treasureID: UUID?, playID: UUID?)`，同步清理已释放弱引用并向所有存活引擎派发 `engine.invalidateTreasurePlayback(treasureID: treasureID, playID: playID)`。
  - 新增 `@MainActor private func appendTreasureInstructionsIfEnabled(_ base: String?) -> String?`：仅在 `isTreasureBoxEnabled` 为 `true` 时追加 `TreasureInstructions.text`。
- **接线与复用**：
  - 在 `setTreasureBoxEnabled(false)`、`updateTreasureRecallPolicy`（当 `policy != .automatic`）、`disableFreshTreasureDelivery`、`deleteTreasure`、`deleteTreasureDelivery`、`clearTreasureBox`、`clearAllMemory` 以及 `makeTreasureControlHooks` 的 `invalidateActivePlaybackAndContext` 中，于更新 `cachedTreasureLibraryVersion` 后立即调用 `invalidateActiveTreasurePlayback`。
  - 在 `makeConversationEngine` 构造 `TreasurePlaybackDependencies`：
    - `isFeatureEnabled`: `{ settingsStore.load().isEnabled }`
    - `currentLibraryVersion`: `{ versionCache.withLock { $0 } }`
    - `capabilities`: `treasureCapabilities`（Phase 3 生产仍为 `disabledBaseline`，保持 `.skip`/`.fresh` 门禁）
    - `intentRecognizer`: `DefaultTreasureIntentRecognizer.recognize`
    - `readSnapshot`: `@MainActor` 读取 `memoryStore.treasureSnapshot()` 并同步 `cachedTreasureLibraryVersion`
    - `recordDelivery`: `@MainActor` 调用 `memoryStore.recordTreasureDelivery(...)`，同步 `cachedTreasureLibraryVersion` 并返回 `TreasureDeliveryWriteResult(delivery:libraryVersion:)`
    - `completeDelivery`: `@MainActor` 调用 `memoryStore.markTreasureDeliveryCompleted(...)` 并同步 `cachedTreasureLibraryVersion`
    - `controlCoordinator`: `treasureControlCoordinator`
  - 将新建的 `OfflineConversationEngine` 注册进 `activeTreasureEngines`，并把 `appendTreasureInstructionsIfEnabled` 接到首连 `extra`、`refreshMemoryContext` 与 `refreshRecoveryContext`。

---

### 6. 自底向上施工步骤

1. **Step 1 · MMCore 契约与基础测试（TDD 先红后绿）**
   - 修改 `AssistantCommand.swift` 新增 `.treasure`，新增 `TreasurePlaybackTypes.swift`。
   - 同步更新 `MMCoreTests/AssistantCommandTests.swift`、`MMCoreTests/MMCoreTests.swift` 与 `SongCoordinator.swift` 的穷举 `switch`。
   - 验证：`swift test --package-path Packages/MiniMateKit --filter MMCoreTests`。

2. **Step 2 · MMMemory 完成态更新（TDD 先红后绿）**
   - 在 `MMMemoryTests/TreasureStoreTests.swift` 先写 `markTreasureDeliveryCompleted` 失败测试（正例、版本冲突、已删不复活）。
   - 在 `MMMemory/MemoryStore+Treasure.swift` 实现 `markTreasureDeliveryCompleted`。
   - 验证：`swift test --package-path Packages/MiniMateKit --filter TreasureStoreTests`。

3. **Step 3 · TagParser、Persona 与 TreasureInstructions（TDD 先红后绿）**
   - 在 `TagParserTests.swift` 与 `FoundationalTests.swift` 先补 `<cmd:treasure>` 跨分片/随机切分与 `includeTreasureInstructions` 测试。
   - 新增 `MMConversation/Treasure/TreasureInstructions.swift` 并更新 `Persona.swift`。
   - 验证：`swift test --package-path Packages/MiniMateKit --filter TagParserTests` 与 `--filter FoundationalTests`。

4. **Step 4 · T020 / T022 纯逻辑路由与轻量历史（TDD 先红后绿）**
   - 先新建 `MMConversationTests/TreasureRouterAndHistoryTests.swift` 覆盖 C1 全矩阵（分片、转写先后、工具 1 秒超时与轮次校验、重复与迟到、优先级、005/009/011 互斥）与 C2 轻量历史（跨会话近两次来源排除、新作占格、空箱、强制换新、点名/重听例外与停用撤回约束），确认编译/测试先失败。
   - 实现 `TreasureTurnRouter.swift`、`TreasureRecentHistory.swift`、`TreasurePlaybackDependencies.swift`。
   - 验证：`swift test --package-path Packages/MiniMateKit --filter TreasureRouterAndHistoryTests`。

5. **Step 5 · T021 / T023 引擎与离线切换接线（TDD 先红后绿）**
   - 先新建 `MMConversationTests/TreasurePlaybackEngineTests.swift` 覆盖：无工具仅最终转写触发选择、普通聊天流式无阻塞、单轮最多一答、首句前保留/首音才登记/首音前取消释放/首音后打断避重、零额外 LLM 调用、`EngineSwitcher` 切离线与恢复、005/009/011 引擎级互斥、语音控制与在播撤销（含预取句 2 零泄漏）、SC-10 替换性、Q1 空箱 3×10（24 窗口）跨会话重启与 Q4 在播控制子集。
   - 更新 `ConversationEngine.swift`、`RealtimeTextConversationEngine.swift`、`OfflineConversationEngine.swift`。
   - 验证：`swift test --package-path Packages/MiniMateKit --filter TreasurePlaybackEngineTests` 与 `--filter EngineSwitcherTests`。

6. **Step 6 · T023 `AppComposition` 生产装配与门禁核查**
   - 更新 `App/MiniMate/AppComposition.swift` 接入 `activeTreasureEngines`、条件指令、`TreasurePlaybackDependencies` 与全路径在播撤销联动，确认生产仍保持 `isTreasureBoxEnabled == false`、`trigger == .skip`、`select == .fresh`。
   - 验证 iOS 单模块与 Simulator Debug/Release 编译。

7. **Step 7 · T024 全量门禁与 `research.md` 记录**
   - 执行 §7 全部测试与构建门禁，无回归通过后，在 `specs/014-treasure-box/research.md` 追加「T024 · Phase 3 离线核验结果」简报（不勾 `tasks.md`、不提交、不改台账）。

---

### 7. 确定性测试矩阵与门禁

| 测试文件 / 用例 | 类别 | 输入或故障点 | 必须断言 |
| :--- | :--- | :--- | :--- |
| `MMCoreTests` (`AssistantCommandTests`, `MMCoreTests`) | 兼容回归 | `AssistantCommand.allCases` 与 JSON 编解码 | 精确包含 `.treasure`，`rawValue == "treasure"`，`"<cmd:treasure>".count == 14 <= 24`，Codable 往返相等 |
| `TagParserTests` (`treasureCommandAcrossChunks`) | 正例 / 边界 | `"<cm"`, `"d:trea"`, `"sure>"` 及 25 种随机切分策略 | 产出 `.command(.treasure)`、零 `warnings`、TTS 正文零标签残余 |
| `FoundationalTests` (`personaTreasureInstructionsScope`) | 兼容回归 | `includeTreasureInstructions: false` vs `true` | 默认不含 `<cmd:treasure>`；开启后含 `<cmd:treasure>` 且明示不缩短笑话/故事、不泛化普通聊天 |
| `TreasureStoreTests` (`markDeliveryCompletedAndRejectDeletedOrStale`) | 正例 / 异常反例 | 正常完成更新、旧 `libraryVersion`、已删 `playID` | 正例 `completed == true` 且版本 +1；旧版本抛 `.versionConflict`；已删抛 `.deliveryNotFound` 且库内记录数仍为 0（零复活） |
| `TreasureRouterAndHistoryTests` (`c1SignalOrderingTimeoutAndDedup`) | 正例 / 边界 / 异常 | final 先到无工具、首句先到 final 迟到、仅工具无转写、转写晚于工具 1.001s、同轮双 `<cmd:treasure>`、跨轮迟到工具 | 无工具 final 先到进入 `.evaluateRecall`；首句先到后迟到娱乐返回 `.discardLateEntertainment`；仅工具缺失或 >1.0s 返回 `.ignore`；重复指令仅裁决一次 |
| `TreasureRouterAndHistoryTests` (`c1MutualExclusionWith005_009_011`) | 兼容回归 | 同轮含 `<cmd:photo>`/`<cmd:sing>`/`<cmd:singAgain>` 或独占态激活 | 路由立刻转 `.yieldedToExclusiveFlow`，零百宝箱接管；`SongCoordinator` 收到 `.assistantCommand(.treasure)` 零状态变化 |
| `TreasureRouterAndHistoryTests` (`c2RecentTwoExclusionAndExceptions`) | 正例 / 边界 | 跨会话持久化交付（含新作占格、多来源展开）、空箱、强制换新、点名/重听例外（含已停用项） | 同类型近两次来源全部排除；新作占 1 格把更早来源挤出窗口；强制换新返回空允许集；点名/重听越过冷却和近两次，但 `.disabled`/已删/本地抑制均被拒绝 |
| `TreasurePlaybackEngineTests` (`noToolFinalTranscriptEntersSelectionAndSingleReply`) | 正例 / SC-10 | 仅投递 `.userTranscript("来个笑话", isFinal: true)`（零工具、零 `<cmd:treasure>`）+ 替身 `select` 返回合法 `.replay(key)` | 仅播放 1 个回答（选定收藏正文），云端直答被抑制且 `cancelResponseCount >= 1`，普通聊天 `"今天好开心"` 零缓冲流式输出 |
| `TreasurePlaybackEngineTests` (`firstAudibleAudioLifecycleAndZeroExtraLLMCalls`) | 正例 / 边界 | 空箱点播：① 首音前打断/静音；② 垫场播放期间取消；③ 首音后 1a/1b 打断；④ 完整播完 | ①② 交付记录数 == 0 且保留释放；③ 登记 `completed == false` 占近两次窗且不刷新 `"再讲一遍"` 缓存；④ 登记 `completed == true` 且支持 `"再讲一遍"`；全程额外 LLM 调用 == 0 |
| `TreasurePlaybackEngineTests` (`inPlaybackRevocationBlocksPrefetchedSentence2`) | 异常反例 / 并发 | 多句播报句 1 正在播放且句 2 已被 `FakeTTSProvider` 预取完成，分别触发：① 语音 `"以后别讲这个"`；② 外部单删/停用/全清（`libraryVersion` 递增 + `invalidateTreasurePlayback`）；③ 关闭总开关 | 句 2 零音频进入 `FakeAudioIO.enqueuedChunks`；活跃播放立即中止；后续 `"再讲一遍"` 返回无可用上文提示；假存储写失败时诚实播报失败文案且本会话保持本地抑制 |
| `TreasurePlaybackEngineTests` (`sc10ReplacementUnauthorizedLateAndDisabled`) | SC-10 替换性 | 固定时钟/样本/版本：换 `intentRecognizer`、换 `select`、越权返回未授权/停用/过期 ID、挂起 `select` 超时后迟到返回、开关关闭 | 等价实现输出一致；越权返回被宿主拒绝并安全回落 `.fresh`；超时/取消后迟到返回零补播零落库；关闭开关零写入零重温 |
| `TreasurePlaybackEngineTests` (`q1EmptyBoxThreeSessions30TurnsAndRepeatAndOfflineSwitch`) | Q1 / 兼容性 | 独立临时库 3 次独立引擎会话 × 各 10 次空箱笑话点播（共 30 次，3×8 = 24 个三条窗口）+ `"讲过了"`/`"再来一个"`/`"再讲一遍"` + `EngineSwitcher` 断网切离线与恢复 | 30/30 完整交付、24 个窗口分会话统计无跨段拼接、跨重启持久化近两次历史连续有效、零额外调用、切离线释放未播保留且离线闭集无回归 |
| `TreasurePlaybackEngineTests` (`q4InPlaybackVoiceControlAndClearRace`) | Q4 子集 | 播放中 `"忘掉这个"`、首音前全清、全清后旧回调恢复、写入失败 | `"忘掉这个"` 仅持久化停用并播报设置页删除引导（不谎称已删除）；首音前全清零写入零播放；全清后旧回调零复活 |

**门禁命令（仓库根目录执行；沙盒环境自动附 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache` 与 `--disable-sandbox`）**：
```bash
# 1. 目标专项单测
swift test --package-path Packages/MiniMateKit --filter "AssistantCommandTests|MMCoreContractTests|TagParserTests|FoundationalTests|TreasureStoreTests|TreasureRouterAndHistoryTests|TreasurePlaybackEngineTests|TreasureControlTests|EngineSwitcherTests|SongCoordinatorTests"

# 2. 全量包单测（回归 003/004/005/009/011/012/014）
swift test --package-path Packages/MiniMateKit

# 3. iOS 单模块编译（验证 #if os(iOS) 分支）
xcodebuild -quiet -scheme MMCore -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
#（以上三条在 Packages/MiniMateKit 目录执行）

# 4. iOS App 模拟器 Debug + Release 编译
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 格式与只读基线检查
git diff --check
git status --short
```

---

### 8. 附加产出
- **实施期同步**：在 `specs/014-treasure-box/research.md` 末尾追加「T024 · Phase 3 离线核验结果」章节（记录单测/构建结果、Q1 离线 3×10 与 Q4 在播/语音控制子集覆盖、以及仍待真机采数的 R0/R1/R3 缺口与默认关闭/保守基线门禁状态）。
- **用户确认验收后再同步**（验收前严禁修改）：
  - `specs/014-treasure-box/tasks.md` 勾选 `T020`–`T024`（若 3A 获批）。
  - `docs/HANDOFF_LEDGER.md` 更新 014 阶段进度与近期契约变更（含 `AssistantCommand.treasure`、受控播放与防预取旧句泄漏契约）。
  - `docs/CODEBASE_MAP.md` 补充 `MMCore/Treasure/TreasurePlaybackTypes.swift`、`MMConversation/Treasure/{TreasureInstructions,TreasureTurnRouter,TreasureRecentHistory,TreasurePlaybackDependencies}.swift` 与 `AppComposition` 弱引擎在播撤销入口。

---

### 9. 偏差止损
- 不改变公开契约、测试预期与安全边界时，可微调私有类型名、局部辅助函数、注释和代码格式。
- 若发现既有 `RealtimeTextConversationEngine` 测试预期冲突、需修改 `MemoryModels.swift` schema、需动 `project.pbxproj`、需放宽默认关闭/不开放自动写入与随机重温的门禁、或遇新依赖/环境阻断，立即停工上报，严禁擅自绕过或弱化断言。

---

## 复审闭环记录
- **分工与通道**：自动选择 → 主会话设计（Gemini 4 Neon，High）+ 隔离实施员 `implementer`（Gemini 4 Neon，Medium）+ 独立只读审查员 `reviewer`（Gemini 4 Neon，High，标准档，共 2 轮，实施员与审查员均已回收）。因沙盒 `.git/objects` 只读，指纹比对采用只读 `STATE` 模式且两轮审前/审后均零改动。
- **Round 1（需修改，6 项阻断 + 2 项建议）**：拦截 B1（百宝箱正文/标题写入 `debugRecords` 与待决期云端直答泄漏）、B2（首音写库失败/抑制未 flush 且滞留 `activeTurnID`）、B3（`invalidateTreasurePlayback` 跳过待决轮致挂死及 `holdReplies` 暂缓绕过）、B4（迟到控制语自杀/丢确认文案）、B5（跨会话/跨类型连续旧作未走快照兜底及 `withTaskGroup` 阻塞非协作超时）、B6（句 2 字符数假阳性、SC-10 死路径及多项矩阵缺口）及 2 项守卫建议。
- **Round 2（通过，阻断 0、未决异议 0）**：B1–B6 与 2 项建议全部根治并经回归覆盖；保留 2 条低风险可延期非阻断建议（`runPlaybackLoop` 入口对称取消守卫、句 2 预取窗口内语音控制联调用例）。
- **最终门禁实测（初轮）**：目标专项单测 `97/97`（10 suites，0 failures）；全量 `swift test` `1,120/1,120`（130 suites，0 failures）；iOS 单模块 `MMCore`/`MMMemory`/`MMConversation` 与 `MiniMate` Simulator `Debug`/`Release` 均退出码 `0`（零新增告警）；`git diff --check` 退出码 `0`；未提前勾选 `tasks.md`、改台账或提交。
- **第三方外审返工闭环**：
  - **通道**：隔离实施员 `implementer-v2`（Gemini 4 Neon，Medium）+ 独立只读审查员 `reviewer-v2`（Gemini 4 Neon，High，标准档，共 2 轮，均已回收）；沙盒只读 `STATE` 指纹两轮审前/审后均零改动。
  - **外审 7 项阻断处置**：P0-1（`TreasurePlaybackDependencies.markTurnIsolated` + `AppComposition` 会话级隔离集合接入 `TreasureRecordingGate` 返回 `.entertainmentIsolated`）、P0-2（`TagParser.isBufferingTag` + `.textDelta` 先解析后记录并脱敏同/跨分片 `<cmd:treasure>` 为 `"[treasure]"`）、P1-1（`hadIncompleteTreasureSentence` 拦截残缺句不标完成不入重听缓存）、P1-2（`TreasureControlCommand.forget` 支持 `freshPlayID`/`safeShortTitle` 持久化停用新作并失效重听缓存）、P1-3（增加 `hasRepeatableTreasure` 上下文约束防普通聊天误触、支持 `<cmd:treasure>` 先到未开播 `.treasureFreshDirect` 升级、移除 `requiresTranscriptMatch == false` 绕过强制 1.0s 转写配对）、P1-4（重写 `raceNonBlocking` 显式区分取消/超时并纳入首次 `readSnapshot()`）、P1-5（补齐句 1 在播且句 2 预取窗口内的全部 6 项在播并发测试并同步 `research.md`）。
  - **`reviewer-v2` 轮次**：Round 1（需修改）检出 3 项阻断（B1 未开播 `.treasureFreshDirect` 升级断链与去冻结测试、B2 场景 ⑥ 写失败本地抑制无混淆测试、B3 P0-1 Turn 3 真实走 `.replay` 隔离）及 2 项建议（S1 未开播临时保留不覆盖目标、S2 收紧 `"忘记"` 前缀）；Round 2（通过，阻断 0、建议 0）。
  - **最终门禁实测**：目标专项单测 `105/105`（10 suites，0 failures，0 skipped）；全量 `swift test` `1,128/1,128`（130 suites，0 failures，0 skipped）；iOS 单模块 `MMCore`/`MMMemory`/`MMConversation` 与 `MiniMate` Simulator `Debug`/`Release` 全部退出码 `0`（零新增告警）；`git diff --check` 退出码 `0`；未提前勾选 `tasks.md`、改台账或提交。
