---
description: "011 小瓜唱歌的任务列表"
---

# Tasks: 小瓜唱歌

**Input**: Design documents from `/specs/011-singing/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md；003、004、009 已完成

**Tests**: `MMConversation` / `MMCore` 中的纯逻辑、创作器、协调器、引擎与文件歌本测试先行（宪章 V）；设备相关部分按 quickstart 真机验收。

**硬门禁**：Phase 4 及之后的任务必须在 T012（R1 路线选定）完成且结论写入 `research.md` 后才能开始。

## Format: `[ID] [P?] [Story] Description`

路径均相对仓库根；`Kit/` 为 `Packages/MiniMateKit/` 的简写。

## Phase 1: Setup（口径冻结与契约同步）

- [x] T001 [P] 向用户确认 spec 顶部默认产品决策中的高风险口径：(a) `<cmd:sing>` 由对话大脑语义触发、不做端侧拦截；(b) 创作复用记忆模型配置、未配置即关闭唱歌；(c) 被打断的歌也进歌本；(d) 演唱使用普通打断规则。用户改口径则先修订 spec / plan / tasks
- [x] T002 [P] 在 003 `contracts/tag-protocol.md` 与 `contracts/conversation-engine.md` 增补 `sing` / `singAgain`、`performSong` 族与诊断字段的 additive 契约，注明 011 为来源
- [x] T003 [P] `.gitignore` 增加 `Assets/song-probes/`
- [x] T004 [P] 与用户确认 `SongNotice` 三句文案、唱歌说明文案（contracts/song-performance.md）与内置温和主题池初稿

**Checkpoint**：产品口径冻结

---

## Phase 2: R1 歌声路线探针（可与 Phase 3 并行）

- [x] T005 [P] `Kit/Tests/MMConversationTests/`（或 `MMProbeCore` 测试）：`mm-probe sing` 参数解析（route / lyrics-set / out）、缺失环境变量报错、输出文件命名与不含密钥（先写）
- [x] T006 `Kit/Sources/MMProbeCore/SongProbe.swift` + `MMProbeCLI`：实现 `sing` 子命令框架与默认 5 首原创歌词集（PR-1–PR-3）
- [x] T007 路线 a：经现有 Seed-TTS 3.0 驱动以唱歌 `instructions` 整段合成，输出 WAV 与耗时（PR-4）
- [x] T008 [P] `Kit/Tests/MMConversationTests/MelodySketcherTests.swift`：确定性、每字一音、音域、句尾主音（先写；路线 c / b-manual 需要）
- [x] T009 `Kit/Sources/MMConversation/Song/MelodySketcher.swift`：实现五声音阶旋律草图（若 R1 最终不选 c / b-manual，于 T012 后移除或保留为探针私有代码，不进入 App target）
- [x] T010 路线 c：逐句 TTS + 字级 marks + `AVAudioUnitTimePitch` 离线渲染逐字变调变速拼接，输出 WAV 与耗时
- [x] T011 [P] 路线 b / e：仅在用户显式提供凭证 / 资源 ID 时实现最小请求并出样本；否则在 research 记为“未测（无凭证）”
- [x] T012 打乱样本交用户盲听（quickstart 第 2 节），汇总评分与耗时写入 `research.md` R1；按 SC-007 选定路线；异音色路线需记录用户拍板；需新云服务驱动时先补 plan Complexity Tracking

**Checkpoint**：R1 有明确结论与选定路线；否则暂停 Phase 4+ 并向用户报告

---

## Phase 3: Foundational（纯逻辑、创作、歌本存储，测试先行）

- [x] T013 [P] `Kit/Tests/MMCoreTests/`：`AssistantCommand` 新增 `sing` / `singAgain` 的 rawValue 与 CaseIterable 回归；`Kit/Tests/MMConversationTests/TagParserTests.swift` 增补两值的 T-8–T-10 与随机切分用例（先写）
- [x] T014 `Kit/Sources/MMCore/AssistantCommand.swift`：新增两个取值；确认 005 拍照消费方对未知命令无副作用
- [x] T015 [P] `SensitiveTopicFilterTests.swift`：SF 正 / 负例、主题键前缀、文本检查（先写）
- [x] T016 `Kit/Sources/MMConversation/Song/SensitiveTopicFilter.swift`
- [x] T017 [P] `SongBriefBuilderTests.swift`：BR-1–BR-11、优先级冲突矩阵、ExplicitThemeDetector 正负例、SC-M 6 行、节日 / 生日 / 深夜、排除主题、随机源与时钟注入（先写）
- [x] T018 `Kit/Sources/MMConversation/Song/SongTypes.swift`、`SongMoodDirection.swift`、`SongBriefBuilder.swift`：实现类型、对症映射表、简报编排与固定节日表
- [x] T019 [P] `SongDraftValidatorTests.swift`：每种违规 + 合规样例（先写）
- [x] T020 `Kit/Sources/MMConversation/Song/SongDraftValidator.swift`
- [x] T021 [P] `TextLLMSongComposerTests.swift`：fake `TextLLMProvider` 覆盖 CM-1–CM-4（非法 JSON 重试成功、两次违规失败、超时、取消、共享 deadline、请求不含禁止数据）（先写）
- [x] T022 `Kit/Sources/MMConversation/Song/TextLLMSongComposer.swift`：system prompt `song-compose-v1`、JSON Schema、重试与 deadline
- [x] T023 [P] `SongBookStoreTests.swift`：SB-1–SB-6、SB-9、跨实例持久化、InMemory 与文件实现共享参数化用例（先写）
- [x] T024 `Kit/Sources/MMConversation/Song/SongBookStore.swift`：协议、`FileSongBookStore`（CryptoKit SHA-256、staging + 原子 rename、启动清理、损坏备份）、`InMemorySongBookStore`
- [x] T025 `Kit/Sources/MMConversation/Song/SongInstructions.swift`：唱歌说明、`SongNotice` 文案、song context note 模板（单源）；对应文本快照测试
- [x] T026 `mm-probe song-compose`：用固定简报夹具跑 20 次创作，统计合规率 / 细节织入 / 来源正确，结果写入 `research.md` R4

**Checkpoint**：`swift test` 新增纯逻辑与创作 / 存储测试全绿；App 行为未改变

---

## Phase 4: Foundational（选定路线 SongRenderer）— 需 T012 通过

- [x] T027 [P] `SongRendererTests.swift`：`FakeSongRenderer` 与选定路线的格式转换、哈希、时长校验（RD-2 / RD-3）、超时、取消后无结果（RD-4）；路线 a 时增加“instructions 不泄漏到普通句子”回归（RD-8）（先写）
- [x] T028 `Kit/Sources/MMConversation/Song/SongRenderer.swift`（协议 + Fake）与 `<SelectedRoute>SongRenderer.swift`：实现 RD-1–RD-9；厂商细节收敛在驱动内部，错误脱敏
- [x] T029 若路线需要新 Profile / 凭证：按既有 `ProviderRegistry` / `ProviderProfile` 机制新增，Key 只存 Keychain；同步 Complexity Tracking

**Checkpoint**：选定路线可在 macOS 测试与 `mm-probe` 中稳定产出合规 `SongAudio`

---

## Phase 5: Foundational（引擎演唱入口与上下文泛化）

- [x] T030 [P] `SongEngineTests.swift`：SP-2 拒绝矩阵；同一时刻第二首拒绝；与 greeting 互斥（先写）
- [x] T031 [P] `SongEngineTests.swift`：SP-4 唱前一句 → 歌声顺序、唱前一句失败跳过、`openingAction` / `closingAction` 事件、`assistantEmotion(songEmotion)`、口型电平事件；SP-5 `.started` 时机；`.emptyAudio`（先写）
- [x] T032 [P] `SongEngineTests.swift`：SP-6 1a / 1b 打断、静音 / stop 退场与 `waitForSongEnd` outcome；SP-7 上传字节 0；SP-8 不增加 M_answer / M_feedback、不产生 recording turn；DEBUG 记录标记 song / origin（先写）
- [x] T033 [P] `SongEngineTests.swift`：SP-9 `setSongComposing` cue 幂等、用户开口时 listening 正常；SP-10 `performSongNotice` 三种文案与 started 语义（先写）
- [x] T034 [P] `ScriptedContextTrackerTests.swift`：greeting / song note 互斥覆盖、song note 模板、未出声撤销、首轮后续完成清除；009 `GreetingContextTrackerTests` 原样通过（先写）
- [x] T035 `Kit/Sources/MMConversation/ConversationEngine.swift`：新增 `performSong` / `waitForSongEnd` / `setSongComposing` / `performSongNotice` 协议成员与默认实现、类型、`SongDiagnostics` 相关诊断字段（additive）
- [x] T036 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：把 scripted-greeting 伪轮泛化为 scripted-performance（greeting / song / notice），实现歌声分块入队、首块 waiter、closingAction 调度、outcome 记录与 cleanup
- [x] T037 `GreetingContextTracker` 泛化为 `ScriptedContextTracker`，接入 `makeCurrentInstructions()` 与 `updateInstructions`（CX-S1–S5）
- [x] T038 `Kit/Sources/MMConversation/OfflineConversationEngine.swift`：转发；离线 transport 时拒绝
- [x] T039 全量 `swift test`：009 greeting / 003 打断 / 005 指令既有测试零回归

**Checkpoint**：Loopback / Fake 下可完整演唱一首预渲染歌曲；greeting 行为不变

---

## Phase 6: User Story 1 - 明确要求唱歌 (P1) 🎯

**Goal**：用户明确要求时，小瓜按描述写一首原创清唱短歌并唱出来。

**Independent Test**：quickstart 第 3 节。

- [ ] T040 [P] [US1] `SongCoordinatorTests.swift`：CO-2 转写等待 / 超时、CO-4 并发忽略、CO-5 各取消源不写歌本不播说明、CO-6 失败说明与忙时静默、CO-7 首块后入库与完成标记、CO-9 动作映射、CO-10 思考姿态时延（fake clock）（先写）
- [ ] T041 [US1] `Kit/Sources/MMConversation/Song/SongCoordinator.swift`：实现 CO-1–CO-7、CO-9、CO-10 与 `SongDiagnostics`
- [ ] T042 [US1] `App/MiniMate/AppComposition.swift`：计算 `SongCapability`；能力可用时把 `SongInstructions.text` 追加进 `extraInstructions`；组装 composer（独立 TextLLM 实例，遥测标记 song）、renderer、`FileSongBookStore`、coordinator；`contextSource` 在 MainActor 读取 MemoryStore 并转换为值类型
- [ ] T043 [US1] `App/MiniMate/Screens/AvatarScreen.swift`：事件循环转发相关事件给 coordinator；静音、离页、后台、停止会话时 `cancel`
- [ ] T044 [P] [US1] `ConversationDebugPanel.swift`：唱歌分组（capability、phase、分段耗时、来源、违规、sync 状态、模拟创作失败开关、唱歌预览 / 创作预览按钮）
- [ ] T045 [US1] 真机 R3：记录 `<cmd:sing>` 与最终转写时间差 10 次，回写 `transcriptWait` 与 research
- [ ] T046 [US1] 真机执行 quickstart 3.1–3.4（SC-001 / 002 / 006 / 010，R2 / R5 / R8），结果写入 `research.md`；R2 不达标时只调整说明文案并重测

**Checkpoint**：US1 可独立验收

---

## Phase 7: User Story 2 - 没说唱什么时的选题 (P1)

**Goal**：无主题时按心情 / 记忆 / 环境 / 偏好选题，敏感过滤、不重复。

**Independent Test**：quickstart 第 4 节。

- [ ] T047 [P] [US2] `SongCoordinatorTests.swift` / `SongBriefBuilderTests.swift` 增补：`recentThemes` 由歌本提供并生效；`contextSource` 转换后的敏感事实被过滤；calm 落到下一级（先写）
- [ ] T048 [US2] DEBUG“注入情绪”“注入夹具记忆”入口（仅 DEBUG，不写真实记忆库）
- [ ] T049 [US2] 真机执行 quickstart 4.1–4.3（SC-003 / 004 / 005），结果写入 `research.md`；问题只改 builder / filter / prompt 与测试

**Checkpoint**：US2 可独立验收

---

## Phase 8: User Story 3 - 呈现、打断与上下文 (P2)

**Independent Test**：quickstart 第 5 节。

- [ ] T050 [US3] 真机执行 quickstart 5.1 呈现主观验收
- [ ] T051 [US3] 真机执行 quickstart 5.2（SC-008 / R6），只允许调整播放增益 / 闸门参数
- [ ] T052 [US3] 真机执行 quickstart 5.3（SC-012 / R7），只统计 synced 样本
- [ ] T053 [US3] 真机执行 quickstart 5.4（SC-011）

**Checkpoint**：US3 可独立验收

---

## Phase 9: User Story 4 - 歌本与再唱一遍 (P2)

**Independent Test**：quickstart 第 6 节。

- [ ] T054 [P] [US4] `SongCoordinatorTests.swift`：CO-8 replay（started 后 markPerformed、完成标记、条目数不变）与空歌本说明（先写）
- [ ] T055 [US4] `SongCoordinator` 实现 CO-8
- [ ] T056 [US4] `App/MiniMate/Screens/Settings/SongBookView.swift` + `SettingsView.swift` 入口：UI-1–UI-7；回听播放器复用 `PresetAuditionPlayer` 模式（如抽取共享播放器，`PresetPhrasesView` 同步改用且行为不变）
- [ ] T057 [US4] 真机执行 quickstart 第 6 节（SC-009 / 013），结果写入 `research.md`

**Checkpoint**：四条用户故事全部真机验收

---

## Phase 10: Polish

- [ ] T058 `cd Packages/MiniMateKit && swift test` 全量通过；修复 strict concurrency / Sendable 警告
- [ ] T059 `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO` 通过（Debug / Release）
- [ ] T060 [P] 回填 `research.md` R1–R8 与全部 SC 实测；若实测改变协议 / 文案 / 时序结论，同步修订 spec / plan / contracts / quickstart
- [ ] T061 [P] `docs/tech-selection.md` 增补“歌声生成”能力条目（选定路线、门槛、实测结论）并写修订记录；若推翻既有 TTS / 实时协议结论一并修订
- [ ] T062 [P] `docs/HANDOFF_LEDGER.md` 记账：音色商用授权、生成内容商用条款、上架后端代理与 AIGC 标识（上架前置）；主动提议唱歌、前后呼应、标志性旋律、农历节日（后续迭代）
- [ ] T063 按项目工作流执行 task-review-loop；用户明确验收后再更新 `docs/HANDOFF_LEDGER.md` / `docs/CODEBASE_MAP.md` 与 `specs/README.md` 状态并提交

---

## Dependencies & Execution Order

- Phase 1 先于一切；Phase 2（R1 探针）与 Phase 3（纯逻辑 / 创作 / 存储）可并行
- **Phase 4 依赖 T012（R1 选定路线）**；Phase 5 可在 Phase 3 后先行开发并用 `FakeSongRenderer` 测试，但不得在 R1 前接入真实路线
- US1（Phase 6）依赖 Phase 3–5；US2（Phase 7）依赖 US1 的协调器与 App 接线
- US3（Phase 8）是跨故事真机验收，依赖 US1
- US4（Phase 9）依赖 Phase 3 的歌本存储与 US1 的入库路径
- R1 不通过：暂停 Phase 4、6–9 并向用户报告，由用户重新决策路线或范围

## Implementation Strategy

1. 冻结口径（Phase 1），立刻启动 R1 探针拿到最大不确定项的答案
2. 探针等待盲听期间，测试先行完成选题 / 过滤 / 校验 / 创作 / 歌本存储
3. R1 通过后实现唯一 Renderer，再接引擎演唱入口
4. 先打通 US1 主路径并真机测延迟，再细化 US2 选题、US3 呈现、US4 歌本
5. 每个 user story 独立验收；真机结果回填 research；验收前必须走独立 review-loop
