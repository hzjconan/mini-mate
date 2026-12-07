---
description: "009 小瓜自我介绍问候的任务列表"
---

# Tasks: 小瓜自我介绍问候

**Input**: Design documents from `/specs/009-greeting/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/, quickstart.md；003、004 已完成（005/008 未完成部分不得阻塞本 feature）

**Tests**: `MMAudio`、`MMConversation` 中的纯逻辑与 Loopback/Fake 测试先行（宪章 V）；设备相关部分按 quickstart 真机验收。

## Format: `[ID] [P?] [Story] Description`

路径均相对仓库根；`Kit/` 为 `Packages/MiniMateKit/` 的简写。

## Phase 1: Setup（契约同步与实现前确认）

- [x] T001 [P] 重新阅读 `spec.md` 顶部的默认产品决策，向用户确认两个高风险口径：(a) 主动触发 MVP 只保证有效注视小瓜时的端侧拦截；(b) 固定脚本采用本地脚本 + 当前 TTS，而不是云端自由生成。若用户改口径，先修订 spec/plan/tasks 再开工
- [x] T002 [P] 在 003 `contracts/realtime-session.md` 增补 `updateInstructions` 的 additive 契约；在 003 `contracts/conversation-engine.md` 增补 `performGreeting` 与诊断字段，注明 009 为来源，不改动既有行为语义
- [x] T003 [P] 检查 `specs/009-greeting/contracts/greeting-script.md` 的正向 / 负向说法表，与用户确认固定文案与 5 个候选问题；文案若改，同步 data-model 与测试期望

**Checkpoint**：产品口径冻结；后续不边写边改需求

---

## Phase 2: Foundational（纯逻辑，测试先行）

- [x] T004 [P] `Kit/Tests/MMConversationTests/GreetingPlannerTests.swift`：GS-1–GS-5、GP-1–GP-7（先写失败测试），断言固定两句逐字文本、3 句、`happy/gentle/playful`、开头 `wave`、catalogVersion、跨启动 lastQuestionID 输入排除
- [x] T005 `Kit/Sources/MMConversation/Greeting.swift`：实现 `GreetingQuestion`、`GreetingLine`、`GreetingScript`、`GreetingPlanner` 与默认问题池；不提供网络 / UI 依赖
- [x] T006 [P] `Kit/Tests/MMAudioTests/SelfIntroCommandMatcherTests.swift`：SI-P1–P10 全 true、SI-N1–N10 全 false、空串 / 纯标点 / 只叫“小瓜”/ 长句附加任务（先写失败测试）
- [x] T007 `Kit/Sources/MMAudio/SelfIntroCommandMatcher.swift`：实现 normalize 与保守整句匹配；暴露供识别偏置使用的 `contextualStrings`（匹配本身仍以 matcher 规则为准）
- [x] T008 [P] `Kit/Tests/MMConversationTests/GreetingAutoTriggerPolicyTests.swift`：AT-1–AT-7 与优先级冲突矩阵（先写失败测试）
- [x] T009 `Kit/Sources/MMConversation/GreetingAutoTriggerPolicy.swift`（或并入 `Greeting.swift`）：实现 input / evaluation / policy
- [x] T010 [P] `Kit/Tests/MMConversationTests/GreetingStateStoreTests.swift`：默认值、保存 first、保存/恢复 lastQuestionID、reset、独立 suite 隔离、非法/空 ID 容错（先写失败测试）
- [x] T011 `Kit/Sources/MMConversation/GreetingStateStore.swift`：实现协议、`UserDefaultsGreetingStateStore`、`InMemoryGreetingStateStore`；UserDefaults key 使用 `minimate.greeting.` 前缀且线程安全
- [x] T012 [P] `Kit/Tests/MMConversationTests/GreetingContextTrackerTests.swift`：begin 后 suffix 含固定脚本与问题 ID、第一行未出声时 discard 清空、第一轮完成后清空、未 begin 时为空、重复 begin 覆盖（先写失败测试）
- [x] T013 `Kit/Sources/MMConversation/GreetingContextTracker.swift`（或并入 `Greeting.swift`）：实现 note / tracker / instructionsSuffix；suffix 不包含用户语音或隐私推断
- [x] T055 [P] `Kit/Tests/MMEmotionTests/ConversationTransitionTests.swift`（或对应迁移后 Swift Testing 文件）：新增 idle 直接收到 `.assistantSpeechStarted` 应进入 speaking 的失败测试，覆盖主动发言入口
- [x] T056 `Kit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`：允许 `.assistantSpeechStarted` 从 idle 进入 speaking；不伪造 user speech，也不改变既有 listening/thinking/reactive 转移规则

**Checkpoint**：`swift test` 中新增纯逻辑测试全绿；App 行为尚未改变

---

## Phase 3: Foundational（Realtime instructions update）

- [x] T014 [P] `Kit/Tests/MMConversationTests/RealtimeDecodingTests.swift` 增补：mid-session `session.update` frame 与初始配置 frame 结构一致且 instructions 完整替换；不含密钥；序列化稳定（先写）
- [x] T015 [P] `Kit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` 或新 `RealtimeSessionUpdateTests.swift`：Fake/Loopback 记录 updateInstructions；ack 成功、server error、close/cancel 唤醒 waiter；并发 update 串行或被拒绝；update 与 append/clear/commit 经 FIFO 保持顺序（先写）
- [x] T016 `Kit/Sources/MMConversation/Realtime/RealtimeTextSession.swift`：新增 `updateInstructions(_:) async throws` 与默认 unsupported extension；更新相关注释
- [x] T017 `Kit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift`：实现 / 记录 updateInstructions，满足 T015 测试
- [x] T018 `Kit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift`：实现 mid-session update ack 协调（最多一个 pending waiter；`session.updated` 完成；error/close/epoch 失败唤醒；outbound serializer 保序；日志脱敏）
- [x] T019 真机或 `mm-probe` 最小验证 R1：连接后发 mid-session update，再完成 3 轮普通对话；把结果填入 `research.md`。若失败，暂停上下文依赖验收并向用户报告，不进入 SC-006 宣称

**Checkpoint**：macOS 协议 / fake 测试全绿；生产驱动 R1 有明确结论

---

## Phase 4: Foundational（统一 greeting playback 引擎能力）

- [x] T020 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：busy / notConnected / offline / mutedOrPaused rejection；同时刻第二个 trigger 不叠放（先写）
- [x] T021 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：`.started` 只在第一行脚本首个非空音频块入队后返回；第一行空流 / 抛错返回 `.synthesisUnavailable`；失败句不得跳过后续播放；interrupt-before-first-audio / stop 不泄漏 continuation 或 playback task；update 等待期间用户开始说话时重新校验并拒绝，不抢插（先写）
- [x] T022 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：greeting 使用在线 Active TTS，`.assistantSpeechStarted`、`.assistantEmotion`、`.assistantAction(.wave)`、audio level 事件按普通回答语义出现；不使用 `assistantCue`（先写）
- [x] T023 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：greeting 不增加 LatencyRecorder M_answer/M_feedback、不产生普通 recording turn、不写长期记忆事件；DEBUG recentTurns 能识别 trigger/questionID（先写）
- [x] T024 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：第一行出声后、返回 `.started` 前写入 lastQuestionID；`.firstSetup` / `.userRequest` 同步消费 first；DEBUG 不消费 first；连续两次脚本问题不重复（先写）
- [x] T025 `Kit/Sources/MMConversation/ConversationEngine.swift`：新增 greeting trigger/result 类型、`performGreeting` 协议默认实现、`ConversationDiagnosticsSnapshot.turnPhase` 与 greeting 诊断字段（保持既有 init 兼容或同步修调用点）
- [x] T026 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：把 `createTurnArtifacts` 拆出 scripted-greeting 模式（普通事件但排除 metrics/recording），实现 greeting 伪轮创建、三句 enqueue、queue finish、严格顺序失败语义与 cleanup
- [x] T027 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：实现第一行脚本首个非空音频块 start waiter；所有 cancel/finish/stop/interrupt 路径统一 complete waiter；补 actor 测试要求的零泄漏语义
- [x] T028 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：实现 `performGreeting` 的状态校验、串行化、脚本生成、TTS 播放、store 更新与 DEBUG 状态
- [x] T029 `Kit/Sources/MMConversation/OfflineConversationEngine.swift`：转发 `performGreeting`；离线 transport 时按契约拒绝，在线时透传底层结果
- [x] T057 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：`.firstSetup` 保护播放测试——普通插话 / 普通停口令 / 语音静音指令均不打断、不创建云端轮次、不上传、不启动语音命令识别窗口；`.userRequest` 仍按 1a/1b 普通打断（先写）
- [x] T058 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：实现 `protectedFirstSetup` interruption policy；播放期语音输入不进入 barge-in / stop-phrase / voice-command / cloud-turn 路径，同时保留非语音 setMuted、后台、音频中断与收音暂停全局路径

**Checkpoint**：Loopback/Fake engine 测试全绿；greeting 能离线可测地播放，首次自动保护播放语义明确，但 App 尚未自动触发

---

## Phase 5: Foundational（上下文同步接入）

- [x] T030 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：performGreeting 前发送完整 instructions（persona + extraInstructions + note），不是 note-only；update 失败仍播放但诊断 failed（先写）
- [x] T031 [P] `Kit/Tests/MMConversationTests/GreetingEngineTests.swift`：greeting 后第一轮用户回应完成前重连仍携带 note；完成后重连不再携带；打断轮视为第一轮后续回应；第一行未出声或第三句问题未出声即结束会撤销 note（先写）
- [x] T032 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：实现 `makeCurrentInstructions()` helper，并把初始 connect、普通重连、rolling memory reconnect、adaptive probe 全部切到该 helper
- [x] T033 `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：接入 `GreetingContextTracker`、updateInstructions 调用、未出声 / 问题未听到时 discard 与 sync 状态；初版按契约等待 ack / 3 s timeout 再播放；若 R4 实测不达标而改并行播放，需回写 research/plan/contracts

**Checkpoint**：fake session 断言上下文生命周期正确；生产 R1 若通过则具备 SC-006 验收前提

---

## Phase 6: User Story 1 - 首次自动问候 (P1) 🎯

**Goal**：首次有效配置连接后，在形象页前台空闲自动播放一次，且只播放一次。

**Independent Test**：quickstart 第 3 节。

- [x] T034 [US1] `App/MiniMate/AppComposition.swift`：创建并持有共享 `GreetingStateStore`；注入 `OfflineConversationEngine` / `RealtimeTextConversationEngine`（构造函数按需增补），不暴露密钥或厂商信息
- [x] T035 [P] [US1] `App/MiniMate/Screens/AvatarScreen.swift`：增加 `isAvatarScreenVisible` 维护；在 start 成功拿到 initial diagnostics 后、diagnostics stream 更新后、foreground/visible 后统一调用首次问候评估
- [x] T036 [US1] `AvatarScene` 实现首次触发协调：读取 snapshot + store，构造 `GreetingAutoTriggerInput`；防重入；`.started` 后确认已消费并结束本次触发；rejected 不消费
- [x] T037 [US1] `AvatarScene` 实现 MT-4 节流：同一连接 synthesis failure 最多自动重试 3 次、间隔 ≥ 10 s；连接断开/重建或重新进入前台重置计数
- [x] T038 [P] [US1] `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`：DEBUG 增加“重置首次问候”和“播放自我介绍”（`.debugPreview`，不消费 first）；显示 trigger/questionID/context sync/interception 状态
- [x] T039 [US1] 真机执行 quickstart 3.1–3.4：首次触发延迟 5 次、只播一次、未出声不消费、推迟场景；结果填入 `research.md`（SC-001/002/003）

**Checkpoint**：US1 可独立验收；首次问候不会重复打扰

---

## Phase 7: User Story 2 - 用户主动要求介绍 (P1)

**Goal**：注视小瓜的自我介绍请求在云端 commit 前拦截，播放同一固定脚本且不重复回答。

**Independent Test**：quickstart 第 4 节。

- [x] T040 [P] [US2] `Kit/Tests/MMConversationTests/GreetingInterceptionTests.swift`：fake recognizer 最新可用转写命中时 clearInputBuffer、不 finishUserTurn、播放 `.userRequest`；mute 优先于 selfIntro；纯停口令优先级不回退；未命中仍普通 commit（先写）
- [x] T041 [P] [US2] `Kit/Tests/MMConversationTests/GreetingInterceptionTests.swift`：识别器 unavailable / 空转写 / 权限 denied 时按普通在线路径且诊断不保存转写；holdReplies 或硬阻塞时不拦截而普通 commit；极端拒绝不崩溃（先写）
- [x] T042 [US2] `Kit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：在 `interceptVoiceCommandOnGateCloseIfNeeded` 现有 mute / stop 判断后追加 selfIntro 匹配；先线性化确认可播放，再清输入、取消旧轮、播放 greeting
- [x] T043 [US2] `RealtimeTextConversationEngine` 启动 `listeningMuteCheck` / `postBargeIn1a` 端侧窗口时，把 `SelfIntroCommandMatcher.contextualStrings` 合并进 contextualStrings（去重，只作识别偏置）
- [x] T044 [US2] 真机执行 quickstart 4.1–4.3：SI-P/SI-N corpus 与识别不可用降级；结果填入 `research.md` R2（SC-004/005）

**Checkpoint**：US2 可独立验收；命中路径无云端重复回答

---

## Phase 8: User Story 3 - 角色呈现、打断与后续上下文 (P2)

**Goal**：greeting 听起来/看起来就是小瓜在正常说话；首次自动播放按拍板保护不被普通插话切断，用户主动 / DEBUG 播放仍可被普通规则打断；后续短答能理解上下文。

**Independent Test**：quickstart 第 5、6、7 节。

- [x] T045 [US3] 真机执行 quickstart 5.1：DEBUG 连续 10 次播放并记录 questionID；相邻不重复且至少 3 种（SC-007）
- [x] T046 [US3] 真机执行 quickstart 5.2–5.3：至少 6 轮短答上下文与重连窗口测试；只有 sync=synced 样本计入，结果填入 `research.md`（SC-006）
- [x] T047 [US3] 真机执行 quickstart 6：用户主动 / DEBUG greeting 10 次注视插话与未注视停口令；首次自动 greeting 普通插话 / 普通停口令 / 语音静音指令均忽略；音色/情绪/动作/口型主观验收；结果填入 `research.md` R3/R5 与 SC-008
- [x] T048 [US3] 真机执行 quickstart 7：M_answer/M_feedback、长期记忆、上传音频字节数、诊断脱敏检查（SC-009/010）
- [x] T049 [P] [US3] 若 R2/R3 暴露文案或 matcher 问题，只修改 `Greeting.swift` / `SelfIntroCommandMatcher.swift` 与对应测试；不得为了通过率引入云端生成或降低负例要求（验收未暴露需要修改的问题，未触发返工）

**Checkpoint**：三条用户故事全部真机验收

---

## Phase 9: Polish

- [x] T050 `cd Packages/MiniMateKit && swift test` 全量通过；修复 strict concurrency / Sendable 警告
- [x] T051 `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO` 通过
- [x] T052 [P] 回填 `research.md` R1–R5 与所有 SC 实测；若实测改变协议 / 文案 / 时序结论，同步修订 spec/plan/contracts/quickstart（契约/quickstart 修订已随实现与验收口径同步）
- [x] T053 [P] 若实测推翻 `docs/tech-selection.md` 的实时协议或 TTS 结论，同步修订该文档（009 实测未推翻既有实时协议或 TTS 选型结论，无需修订）
- [x] T054 按项目工作流执行 task-review-loop；用户明确验收后再更新 `docs/HANDOFF_LEDGER.md` / `docs/CODEBASE_MAP.md` 并提交

---

## Dependencies & Execution Order

- Phase 2 纯逻辑各任务可并行，但必须先于 engine / App 集成；T055/T056 的情绪主动入口也必须在 engine playback 联调前完成
- T014–T019 与 T020–T029/T057–T058 可在 Phase 2 后并行；T030–T033 依赖两者
- US1（T034–T039）依赖 T020–T033 与 T057–T058 的 engine 能力，以及 T008–T011 的 policy/store
- US2（T040–T044）依赖 T006–T007 matcher 与 T020–T029 playback；可与 US1 部分并行，但真机验收建议先 US1
- US3 是跨故事验收，依赖 US1/US2 基本实现
- R1 生产实测（T019）应尽早做；若不通过，T046 的 SC-006 不得宣称通过，需向用户报告并重新决策

## Implementation Strategy

1. 先冻结口径（Phase 1），纯逻辑全部测试先行（Phase 2）
2. 同时推进 session update 与 playback engine 两条基础线；合流后接上下文生命周期
3. 先做首次自动触发这条产品主路径，再做用户主动拦截
4. 每完成一个 user story 就按 quickstart 独立验收；不要把所有真机风险堆到最后
5. 所有真机结果回填 research；验收前必须走独立 review-loop
