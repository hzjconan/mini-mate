# 009 US1 / 首次自动问候 执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `71e0240`（`docs(009): add greeting feature specification`）
- **关键基线**：全量单测基线 549/549（61 suites，台账 `[009-avatar-first-launch]` 口径，其后 app-icon 无测试变更）；无特殊外部依赖基线；生产驱动 mid-session `session.update`（R1）**未实测**，本单不得宣称其通过
- **拍板决议摘要**：用户已授权按 009 冻结规格直接实施 US1；无新增待拍板决策，全部按推荐项与已冻结口径执行

> **红线声明**
> - 继承项目红线：API Key 只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具；开发 / Debug 期间严禁擅自读取用户配置的其他模型厂商任何信息（连厂商名称都不行）。
> - 严禁读取 `Assets/voice-samples/`；不引入第三方依赖；`docs/handoffs/` 历史执行单只读。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/009-greeting/tasks.md` 任务项。
> - 009 产品口径已冻结（固定第二句文案、`.firstSetup` 语音层面不可打断、本地固定脚本 + Active TTS + `session.update` 上下文同步），实施不得边写边改需求。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：`specs/009-greeting` User Story 1（T001–T005、T008–T038 中 US1 所需部分，不含 US2 拦截与 US3 真机综合验收）——两类 Active Profile 配置有效、实时会话 `.connected`、形象页前台且引擎空闲时，自动播放一次且仅一次固定三句自我介绍（第一句 `happy`+`wave`，第二句 `gentle`，第三句 `playful` 随机问题）；`.firstSetup` 播放期间语音层面不可打断；播放前经 `session.update` 同步脚本上下文；greeting 不计云端延迟指标、不写长期记忆；DEBUG 提供重置与预览。
- **选择理由**：主会话已定题（用户明确授权拆分，本单只覆盖 US1）；前置依赖 003/004 已收口并核验，009 spec/plan/research/data-model/contracts/tasks/quickstart 已在 git 基线中。
- **摸底关键发现**：
  1. **伪轮机制可直接泛化但不可照抄**：`beginSwitchCue`（`RealtimeTextConversationEngine.swift:4466-4475`）证明了「`beginUserSpeech` + 立即 `markUserSpeechEnded` + 统一 playback pipeline」可行；但 `createTurnArtifacts`（`RealtimeTextConversationEngine.swift:2696-2737`）目前用 `cue == nil` 同时控制「metrics / recording / debugRecords / turnOrder」四件事，greeting 需要「无 metrics、无 recording、**有** DEBUG 记录」的第三种组合，且 `cue != nil` 会抑制 `.assistantSpeechStarted` / `.assistantEmotion`（`emitSentencePlaybackEventsIfNeeded`，`:2981-3006`）并改走 `.assistantCue` 事件——必须新增显式 scripted-greeting 模式而不是复用 cue 参数。
  2. **instructions 装配是全仓唯一单点**：`establishConnectedSession`（`:3617-3638`，装配在 `:3622`）覆盖初始连接、普通重连、rolling memory 重连与 adaptive probe 拨号（`dialAdaptiveSession` `:4281-4318`），把 `:3622` 换成 `makeCurrentInstructions()` 即可满足 CX-4「重连携带 note」，无第二条遗漏路径。
  3. **保护播放的正确抑制点在 `processInputChunk` 而非 `processPlaybackInputChunk`**：首块音频前 greeting 处于 `.thinking`、`playbackActive == false`，用户语音会走正常 listening 路径并经 `beginUserSpeechLocally`（`:2322-2372`）**抢占** greeting 伪轮；因此抑制守卫必须放在 `processInputChunk` 的 playback 分支之前（`:1039` 附近），同时覆盖 `.thinking` 与 `.speaking` 两个阶段。
  4. **Bailian `session.updated` 目前在 receive loop 被静默忽略**（`decodeInboundFrame` 白名单 `BailianRealtimeSession.swift:171-183`），mid-session update 必须在 receive loop 增加 ack 拦截 + 单 pending waiter，且出站必须复用 `OutboundFrameSerializer`（`:378-412`）与 append/clear/commit 保序。
  5. **`.connected` 早到不遗漏已有地基**：引擎 `start` 内 `:561-569` 在 stream listener  Attach 前就 emit `.connected` 与 diagnostics，但 diagnostics stream 是 `bufferingNewest(32)` 且 `AvatarScene.startConversation` 在 `:844-854` 已取 `currentDiagnostics()` 初始快照——在该快照处增加首次评估即可闭合竞态。
  6. **设置页 push 会触发形象页 `.onDisappear`**（项目既有实测结论，见 `docs/handoffs/009-avatar-first-launch-handoff.md` §3.2），`handleScreenDisappear`（`AvatarScreen.swift:591-599`）非调试面板离场会停对话——「设置页中不出声」天然成立；`isAvatarScreenVisible` 用 `.onAppear/.onDisappear` 维护即可，调试面板保活不视为可见。

### 2. 待用户拍板的决策清单

**无新增待拍板决策；推荐按已冻结 009 口径实施。** 固定第二句文案、`.firstSetup` 保护播放例外、本地脚本 + Active TTS + `session.update` 路线均已经用户拍板，本单下篇全部按该口径写死。以下两点属于设计师在冻结口径内的细化解释，如用户不认可请指出（不视为阻塞拍板项）：

- **上下文 note 的「失效」实现**：plan 明确「该上下文在用户第一轮后续回应完成后失效」。仅靠重连不携带无法满足「不重连时当前会话 instructions 仍残留 note」，因此本单规定第一轮后续回应完成后**补发一次不含 note 的 best-effort `updateInstructions`**（不等待、不阻断、失败仅记诊断）。这是对「失效」语义的忠实实现，不是新增产品行为。
- **UI `interrupt()` 与「停止对话」按钮**：属于非语音全局控制，`.firstSetup` 保护播放期间**仍然生效**（规格只豁免语音类打断；禁语音清单未包含 UI 打断）。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `RealtimeTextConversationEngine` 公开壳与两个 init | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:103-164` | convenience init `:111-126` 与 internal init `:128-164`；greeting store 参数须两个都穿透 |
| `RealtimeTextConversationEngineConfig` | 同文件 `:8-45` | 不新增 greeting 配置项；ack 超时 3 s 写死常量 |
| `SentenceQueue` | 同文件 `:52-88` | 有界异步句队列；`finish()` 唤醒所有 waiter |
| `TurnRuntime` | 同文件 `:278-304` | greeting 需新增 `greetingStartContinuation`、策略标记等字段；`init(turnID:)` 唯一构造点 |
| `EngineActor` 状态区 | 同文件 `:306-442` | 新增 `greetingInFlight`、`greetingContextTracker`、`lastGreeting*` 诊断状态于此 |
| `start` / 连接建立 | 同文件 `:485-583` | `.connected` emit 于 `:561-562` |
| `processInputChunk` | 同文件 `:920-1203` | muted `:928`、paused `:984`、wake `:994`/`:1022`、`canAcceptTurnInput` 守卫 `:1039`、discard 守卫 `:1051`、playback 分支 `:1076-1080`、gate open `:1120`、close+拦截 `:1192-1200` |
| `processPlaybackInputChunk` | 同文件 `:1205-1337` | 1a/1b 打断检测；保护播放经上游守卫根本到不了这里 |
| `handleServerSpeechStarted` | 同文件 `:2515-2575` | 播放期 server 侧 1a 与 `.thinking` 抢占路径；保护播放须在其入口整体忽略 |
| `interceptVoiceCommandOnGateCloseIfNeeded` | 同文件 `:1891-2008` | US2 才改；US1 **严禁改此函数** |
| `createTurnArtifacts` | 同文件 `:2696-2737` | `local = isOfflineTransport \|\| cue != nil`；metrics/recording/debugRecords/turnOrder 四个 `cue == nil` 条件是改造点 |
| `runPlaybackLoop` | 同文件 `:2739-2798` | 串行播放 + 预取下一句；严格顺序失败语义在此实现 |
| `playSentence` | 同文件 `:2800-2959` | 流式首块 enqueue `:2910`、预取路径 enqueue `:2845`、空流返回 `:2948`、`.skipped` `:2957` |
| `markTurnHasPlayedAudio` | 同文件 `:3187-3191` | 两个 enqueue 路径之后都会调用（`:2848`/`:2930`）——首块 waiter 成功完成点 |
| `emitSentencePlaybackEventsIfNeeded` | 同文件 `:2981-3006` | `.assistantSpeechStarted` / `.assistantEmotion` 发射点，`cue == nil` 才发——greeting 事件语义自动正确 |
| `finishTurnPlayback` | 同文件 `:3202-3252` | waiter 失败兜底完成点之一；`completeFirstFollowupTurn` 钩子点之一 |
| `cancelRuntimeAndPlayback` | 同文件 `:3266-3284` | 所有取消/打断/断线/stop 的唯一汇聚点；waiter 失败完成点之二 |
| `interruptActiveTurn` | 同文件 `:3286-3335` | UI interrupt 路径；非 greeting 轮 finalize 时清 note 钩子点之一 |
| `executeBargeIn1a` | 同文件 `:2060-2152` | 用户打断 finalize 钩子点之一 |
| `cleanupTurnAfterConnectionLoss` | 同文件 `:3588-3615` | 断线/静音/暂停清场；**不得**在此清 note（CX-4 要求 note 跨重连存活） |
| `establishConnectedSession` | 同文件 `:3617-3638` | instructions 唯一装配点 `:3622`，改走 `makeCurrentInstructions()` |
| `canSendToCloud` / `canAcceptTurnInput` / `canReactToSwitch` | 同文件 `:3913-3932` | greeting 状态校验复用 |
| `synthesisProvider` / `synthesisStream` / `cancelSynthesis` | 同文件 `:4437-4459` | `localTurn == false` 时自动走在线 Active TTS——greeting 不得设 `localTurn = true` |
| `playSwitchCue` / `beginSwitchCue` / `enqueueSwitchCue` | 同文件 `:4461-4481` | 伪轮创建范式参考；greeting **不复用** `cue` 参数 |
| `mutateMetrics` | 同文件 `:3769-3777` | `metricsByTurn` 无条目时整体 no-op——metrics 排除天然成立 |
| `finishRecordingTurn` / `startRecordingSession` | 同文件 `:3798-3829` | `recordingTurns` 无条目时 no-op——记忆排除天然成立 |
| `archiveTurnIfNeeded` | 同文件 `:3831-3841` | 无 metrics 时不写 `latencyRecorder` |
| `makeDiagnosticsSnapshot` | 同文件 `:3857-3906` | 新增 `turnPhase` 与 greeting 诊断字段的唯一出口 |
| `ConversationEngine` 协议 | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:17-41` | 既有 extension 在 `:43-45`；`performGreeting` 以同样模式 additive |
| `TurnDebugRecord` | 同文件 `:55-100` | 新增 `greetingTrigger` 字段须给默认值保兼容 |
| `ConversationDiagnosticsSnapshot` | 同文件 `:115-220` | 新字段一律带默认值的尾部 init 参数，零破坏既有构造点 |
| `RealtimeTextSession` 协议 | `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift:25-38` | `updateInstructions` 新增 + protocol extension 默认抛 `.unsupportedConfiguration` |
| `BailianRealtimeSession` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:415-1002` | `State` `:416-437`、`connect` `:505-600`、`waitForSessionUpdated` `:776-809`、receive loop `:811-869`、`recordDecodedFrame` `:877-930`、`close` `:753-774`、`finishAfterReceiveError` `:951-971`、`makeSessionUpdateFrame` `:96-121` |
| `OutboundFrameSerializer` | 同文件 `:378-412` | mid-session update 出站必须经 `enqueue` 保序 |
| `FakeRealtimeTextSession` / `LoopbackMockWebSocketTransport` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift:93-103, 294-511` | Fake 记录 `updateInstructions` 历史；Loopback 增补 `session.update → session.updated` 回显 |
| `OfflineConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift:93-161` | 两个 init `:99-135` 穿透 store 参数并转发 `performGreeting` |
| `TurnCoordinator` | `Packages/MiniMateKit/Sources/MMConversation/TurnCoordinator.swift:12-87` | 伪轮 `beginUserSpeech`+`markUserSpeechEnded` 复用；`phase` 供 `turnPhase` 诊断 |
| `RuleBasedEmotionStateMachine` `.assistantSpeechStarted` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:291-317` | 当前仅 `.thinking`/`.listening`（或 reacting 底色为其一）可入 speaking；需扩 idle/attending |
| `Persona.makeInstructions` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:137-159` | `makeCurrentInstructions()` 的唯一上游 |
| `FakeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/TTS/FakeTTSProvider.swift:7-60+` | `recordedRequests` / `failureRule` / `millisecondsPerCharacter` 支撑失败注入测试 |
| `FakeAudioIO` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:380-560+` | `enqueuedItems`、`emitInput`(`:399`)、`playbackWaiterCount`、无 playback delay 时 `enqueue` 同步记录 |
| 引擎测试 harness（private） | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:108-542` | `ControlledRealtimeSession` `:108-337`、`makeEngine` `:484-522`、`spinUntil` `:430-450`、`driveUserSpeech` `:530-542` 均为 `private` 文件级——新测试文件须自备等效夹具 |
| Bailian 协议测试 harness（private） | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift:19-245` | `ScriptedWebSocketTransport/Connection` 为 `private`；session update 协议测试**必须写在本文件内**才能复用 |
| `AppComposition.makeConversationEngine` | `App/MiniMate/AppComposition.swift:298-440` | 引擎组装 `:413-438`；组合根持有共享 greeting store |
| `AvatarScene.startConversation` | `App/MiniMate/Screens/AvatarScreen.swift:734-856` | 初始 diagnostics `:844-854`；stream 任务 `:911-934` |
| `AvatarScene` 生命周期 | 同文件 `handleBackground :426-476`、`handleForeground :478-487`、`handleScreenDisappear :591-599`、`.task :1771-1777`、`.onDisappear :1778-1780`、scenePhase `:1781-1791` | 可见性与前后台评估挂点 |
| `mergeCompletedConversationMetrics` | 同文件 `:936-942` | 依赖 `playbackStoppedAt != nil`；greeting 无 metrics 自然跳过——**严禁**为 greeting 写入该字段 |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:8-100` | `Section` 结构与按钮范式（`:66-93`）；新增 greeting 区块 |
| 003 契约文件 | `specs/003-m2-voice-conversation/contracts/realtime-session.md`、`conversation-engine.md` | T002 增补目标，仅 additive、注明来源 009 |

#### 3.2 环境与第三方依赖实测陷阱
- **Swift 6.4 `Swift.Clock` 命名冲突**：所有 `Clock` 引用必须写 `any MMCore.Clock`（含新文件与新测试）。
- **沙盒内 `swift test` Module Cache 权限**：沙盒内运行须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；常规终端直接 `swift test`。
- **`UserDefaults(suiteName:)` 测试隔离**：测试必须用唯一 suite 名（如 `minimate.greeting.test.<UUID>`）并在 tearDown/测试尾 `removePersistentDomain`，严禁污染 `standard`。
- **continuation 泄漏红线**：首块 waiter 是 `CheckedContinuation`，任何路径泄漏即死锁 hang 测试；所有完成路径必须「先从 runtime 取出置 nil 再 resume」，exactly-once。
- **R1 未实测**：百炼 mid-session `session.update` 的生产时序未验证；本单施工只要求协议/假实现层正确，T019 实测列为实施后的用户验收环节，不得在施工中断言其通过。
- **objectVersion 77 文件系统同步组**：`App/MiniMate/` 下不需新增文件（本单只改既有 3 个 App 文件），无需动 Xcode 工程文件。
- **无新增第三方依赖**；日志/诊断不得含密钥；`session.update` 帧只含 instructions 文本。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift` | 新增 | `GreetingQuestion`（含 `defaultBank` 5 题）、`GreetingLine`、`GreetingScript`、`GreetingPlanner`、`GreetingTrigger`、`GreetingRejectionReason`、`GreetingPlaybackResult`、`GreetingInterruptionPolicy`、`GreetingContextNote`、`GreetingContextTracker` |
| `Packages/MiniMateKit/Sources/MMConversation/GreetingAutoTriggerPolicy.swift` | 新增 | `GreetingAutoTriggerInput`/`Reason`/`Evaluation`/`Policy`（AT-1–AT-7） |
| `Packages/MiniMateKit/Sources/MMConversation/GreetingStateStore.swift` | 新增 | `GreetingStateSnapshot`、`GreetingStateStore` 协议、`UserDefaultsGreetingStateStore`、`InMemoryGreetingStateStore` |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | `performGreeting` 协议要求 + 默认 `.rejected(.unsupported)` extension；`TurnDebugRecord.greetingTrigger`；`ConversationDiagnosticsSnapshot` 新增 `turnPhase` 与 greeting 诊断字段（默认值尾部参数） |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift` | 修改 | 新增 `updateInstructions(_:) async throws` + 默认抛 `.unsupportedConfiguration` 的 extension |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift` | 修改 | mid-session update + 单 pending ack waiter + FIFO 保序 + error/close/取消唤醒 |
| `Packages/MiniMateKit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift` | 修改 | Fake 记录 updates；Loopback 增补 `session.update → session.updated` 回显 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | greeting 伪轮、严格顺序、首块 waiter、保护播放、上下文生命周期、诊断；**不改动** `interceptVoiceCommandOnGateCloseIfNeeded` 与任何 US2 通道 |
| `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 修改 | init 穿透 store + 转发 `performGreeting` |
| `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` | 微调 | `.assistantSpeechStarted` 允许从 `.idle`/`.attending`（及 reacting 底色为 idle/attending）进入 speaking |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingPlannerTests.swift` | 新增 | GS-1–GS-5、GP-1–GP-7 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingAutoTriggerPolicyTests.swift` | 新增 | AT-1–AT-7 与优先级冲突矩阵 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingStateStoreTests.swift` | 新增 | 默认值/持久化/跨实例/reset/独立 suite/非法 ID 容错 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingContextTrackerTests.swift` | 新增 | begin/discard/complete/suffix 内容与覆盖 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingEngineTests.swift` | 新增 | 引擎级 greeting 全部行为（自备 controlled session 夹具，可复制既有 harness 模式） |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | 仅增补 session update 引擎侧用例（T015，可复用文件内 private 夹具）；**不得改写既有用例断言** |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift` | 修改 | 仅增补 mid-session frame 与 ack waiter 用例（T014/T018）；**不得改写既有用例断言** |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 修改 | 仅增补 idle/attending 直接 `.assistantSpeechStarted` 用例（T055） |
| `Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift` 与对应测试 | **不新增** | US2 范围，本单不做 |
| `App/MiniMate/AppComposition.swift` | 修改 | 持有共享 `UserDefaultsGreetingStateStore`；注入引擎构造；暴露给 scene |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | `isAvatarScreenVisible` 维护、首次触发评估挂点、节流、DEBUG 方法 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 「重置首次问候」「播放自我介绍」按钮与 greeting 状态展示 |
| `specs/003-m2-voice-conversation/contracts/realtime-session.md` | 修改 | additive 增补 `updateInstructions` 契约（注明来源 009） |
| `specs/003-m2-voice-conversation/contracts/conversation-engine.md` | 修改 | additive 增补 `performGreeting` 与诊断字段契约（注明来源 009） |
| `docs/CODEBASE_MAP.md` / `docs/HANDOFF_LEDGER.md` | 验收后收口同步 | 见 §8；实施阶段不改 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁实施 US2**：`SelfIntroCommandMatcher`、gate close 自我介绍拦截、`contextualStrings` 偏置、`GreetingInterceptionTests` 全部不做；`interceptVoiceCommandOnGateCloseIfNeeded`（`RealtimeTextConversationEngine.swift:1891-2008`）一行不改。
- **严禁做 US3 真机综合验收与跨故事收尾**：T039/T044–T049 的真机验收只列为用户后续验收；R1（T019）实测同样属于实施后用户验收，不在施工内宣称。
- 不新增/修改离线 greeting 路径；离线 transport 只按契约 `.rejected(.offlineTransport)`。
- 不改 `persona.md`、不改 TTS 驱动、不改 `GazeGatePolicy`/收音隐私闸门/停口令识别器。
- 不改 `specs/009-greeting/` 下任何已冻结文件（spec/plan/research/data-model/contracts/tasks/quickstart）；实测回填 `research.md` 属于验收后 T052。
- 不新增设置页/主界面用户入口；DEBUG 按钮仅限 DEBUG panel。
- 不做 005 `holdReplies` 真实实现（当前 `:770-779` 为空操作桩）；engine 校验仅读取 `repliesHeld` 标志视为 busy。
- 不重构既有测试 harness 为共享模块（避免大范围 churn）；新测试文件自备夹具。

### 5. 精确接口与行为契约

#### 5.1 `Greeting.swift` 纯逻辑类型（MMConversation）
- **位置**：`Packages/MiniMateKit/Sources/MMConversation/Greeting.swift`（新增）。
- **精确签名**（与 `specs/009-greeting/data-model.md` 逐字对齐，以下为本单写死的实现口径）：
  ```swift
  public struct GreetingQuestion: Sendable, Equatable, Identifiable {
      public let id: String
      public let text: String
      public init(id: String, text: String)
      public static let defaultBank: [GreetingQuestion]  // 精确 5 题，id/text 见下
  }
  public struct GreetingLine: Sendable, Equatable {
      public var text: String
      public var emotion: EmotionTag
      public var actions: [SentenceAction]
  }
  public struct GreetingScript: Sendable, Equatable {
      public var catalogVersion: Int      // 初版 == 1
      public var lines: [GreetingLine]    // 恒 3 行
      public var questionID: String
      public var plainText: String        // 三句按空格拼接
  }
  public struct GreetingPlanner: Sendable, Equatable {
      public var questionBank: [GreetingQuestion]
      public init(questionBank: [GreetingQuestion] = GreetingQuestion.defaultBank)
      public func makeScript(lastQuestionID: String? = nil, selectionIndex: Int? = nil) -> GreetingScript
  }
  ```
- **写死文案**：
  - 第 1 句 `你好呀，我是小瓜。`，`emotion = .happy`，`actions == [SentenceAction(action: .wave, charOffset: 0)]`；
  - 第 2 句 `我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。`，`emotion = .gentle`，无动作；
  - 第 3 句为选中问题文本，`emotion = .playful`，无动作；
  - `defaultBank`：`question.joke` 我讲个笑话给你听，好不好呀？ / `question.chat` 我们要不要先随便聊一会儿呀？ / `question.today` 你愿意跟我说说，今天过得怎么样吗？ / `question.riddle` 我出个脑筋急转弯给你猜，要不要呀？ / `question.mood` 要不要猜猜，我现在是什么心情呀？
- **行为契约**：
  - `makeScript`：bank ≥ 2 且 `lastQuestionID` 命中候选时，先在**保持原顺序**的候选中排除该 id，再取 `selectionIndex`（若提供）对剩余候选取模或直接索引（`0 <= i < M` 时必须精确选第 i 个）；未提供 `selectionIndex` 时用 `Int.random(in:)` 系统随机源。bank == 1 时允许重复（GP-3）。bank 为空、任一文本为空、id 重复时 `preconditionFailure`（GP-6，编程错误，不得静默产出坏脚本）。
  - `plainText` = 三句文本用单个空格连接；不得含 `<`、`>`。
- **复用约束**：`SentenceAction`/`EmotionTag`/`ActionTag` 直接用既有类型（`MMCore/ActionTag.swift:4` `.wave` 已存在），严禁新增枚举。

#### 5.2 `GreetingAutoTriggerPolicy`（MMConversation）
- **签名**与 data-model 逐字一致（`GreetingAutoTriggerInput` 9 字段、`Reason` 7 case、`Evaluation`、`Policy.evaluate` 静态方法）。
- **优先级严格按 contracts AT-1→AT-7 顺序短路**：alreadyConsumed → offline → notConnected → notForeground → mutedOrPaused → engineBusy → ready。`connectionState != .connected` 用模式匹配而非 Equatable 全等（`.reconnecting(attempt:)` 含关联值）。

#### 5.3 `GreetingStateStore`（MMConversation）
```swift
public struct GreetingStateSnapshot: Sendable, Equatable {
    public var hasConsumedFirstGreeting: Bool
    public var lastQuestionID: String?
}
public protocol GreetingStateStore: Sendable {
    func load() -> GreetingStateSnapshot
    func saveFirstGreetingConsumed()
    func saveLastQuestionID(_ id: String)
    func reset()
}
public final class UserDefaultsGreetingStateStore: GreetingStateStore, @unchecked Sendable {
    public init(suiteName: String = "minimate.greeting")  // 内部 UserDefaults(suiteName:)，key 前缀 minimate.greeting.
}
public final class InMemoryGreetingStateStore: GreetingStateStore, @unchecked Sendable {
    public init()
}
```
- **行为契约**：默认 `hasConsumedFirstGreeting == false`、`lastQuestionID == nil`；写入后跨实例（同 suite 新建 store）可读回；`reset()` 两者清空；`lastQuestionID` 为空串/不存在于 bank 时 planner 不崩溃（按无 last 处理——planner 侧对未命中候选的 id 本就不排除，天然容错）；`UserDefaultsGreetingStateStore` 读写须线程安全（`OSAllocatedUnfairLock` 或依赖 `UserDefaults` 自身线程安全 + 单 key 原子读写）。只存布尔与问题 id，**严禁**写入密钥/文本/厂商信息。

#### 5.4 `GreetingContextTracker`（MMConversation，放 `Greeting.swift`）
```swift
public struct GreetingContextNote: Sendable, Equatable {
    public var questionID: String
    public var scriptPlainText: String
}
public struct GreetingContextTracker: Sendable, Equatable {
    public private(set) var activeNote: GreetingContextNote?
    public init()
    public mutating func begin(script: GreetingScript)          // 重复 begin 覆盖旧 note
    public mutating func discardActiveNote()
    public mutating func completeFirstFollowupTurn()            // 清空 note
    public func instructionsSuffix() -> String?                 // 无 note 返回 nil
}
```
- `instructionsSuffix()` 模板写死（`{scriptPlainText}`、`{questionID}` 插值）：
  ```text
  【固定问候上下文】
  小瓜刚刚由 App 的固定自我介绍功能对用户说过：“{scriptPlainText}”。这不是模型生成的上一轮回答，也不改变小瓜通常不主动开口的规则；如果用户紧接着用“好呀”“不要”“为什么”等短句回应，应把它理解为对这段口播的回答。（问题 ID：{questionID}）
  ```
- note 严禁包含用户语音转写或任何隐私推断（CX-2）。

#### 5.5 `RealtimeTextSession.updateInstructions`
- **位置**：`Realtime/RealtimeTextSession.swift` → 协议新增 `func updateInstructions(_ instructions: String) async throws`；同文件 protocol extension 默认实现 `throw RealtimeError.unsupportedConfiguration("instructions update unsupported")`。
- **语义**：在不重建连接的前提下**完整替换**会话 instructions；成功仅表示服务端已确认（ack），不承诺逐字回显。

#### 5.6 `BailianRealtimeSession` mid-session update（高风险点 ①：ack waiter 与 FIFO 线性化）
- **帧**：复用 `BailianRealtimeProtocol.makeSessionUpdateFrame`（`BailianRealtimeSession.swift:96-121`），mid-session 帧结构与初始配置帧完全一致（同样的 modalities/turn_detection/transcription/audio 字段 + 新 instructions）——这是 CX-1「完整替换不丢配置」的协议层保证。
- **State 增补**（`:416-437` 的 struct 内）：`var pendingInstructionsUpdate: (id: UInt64, continuation: CheckedContinuation<Void, any Error>)?` 与 `var nextInstructionsUpdateID: UInt64 = 0`。**严禁**在锁内 resume；一律锁内取出置 nil、锁外 resume（既有 `ScriptedWebSocketConnection` 同款模式）。
- **`updateInstructions` 精确流程**：
  1. 锁内校验 `connected && !closed && pendingInstructionsUpdate == nil`，否则抛 `.notConnected` 或 `.unsupportedConfiguration("instructions update already in flight")`；
  2. 分配自增 id，在 `withCheckedThrowingContinuation` 内把 `(id, continuation)` 原子存入 State——**必须先注册再发送**，消除「ack 先于注册到达」竞态；
  3. 出站经 `outboundSerializer.enqueue`（`:378-412`）发送帧，与 append/clear/commit 严格 FIFO 线性化；发送失败时按 id 取出 waiter 并以 `mapTransportError` 后错误 resume；
  4. 外层包 `withTaskCancellationHandler`：调用方任务取消时按 id 取出 waiter 并以 `CancellationError` resume（exactly-once 由「按 id 取出」保证，后到的 ack 发现 slot 空则丢弃）。
- **receive loop 拦截**（`:811-869`）：在 `decodeInboundFrame` 之前判断 `eventType == "session.updated"`——有 pending waiter 则取出并成功 resume（不再走 decode）；无 pending 则维持现状忽略。收到解码为 `.error` 的输出时，若有 pending waiter 一并取出并以该 `RealtimeError` 失败 resume（保守失败，不阻断播放），error output 仍照常 yield 给上层。
- **失败唤醒**：`close()`（`:753-774`）、`deinit`（`:464-487`）、`finishAfterReceiveError`（`:951-971`）三处都必须取出 pending waiter 并以 `.notConnected`（或脱敏后的底层错误）resume——这是「close/error 必唤醒」的硬契约。
- **兼容性约束**：`connect` 的 `waitForSessionUpdated`（`:776-809`）在 receive loop 启动前消费初始 ack，两者无冲突；不得改变既有 append/commit/cancel/clear 任何行为。测试可复用 `RealtimeDecodingTests.swift:19-245` 的 Scripted transport，因此**协议测试必须增补在该文件内**。

#### 5.7 `FakeRealtimeTextSession` / Loopback 支持
- Fake `State` 增加 `instructionsUpdates: [String]`，公开 `var instructionsUpdates: [String]`；`updateInstructions` 两种 mode 均记录后立即成功返回（transport mode 不要求真正上送）。
- `LoopbackMockWebSocketConnection.send`（`FakeRealtimeTextSession.swift:124-193`）switch 增补 `case "session.update"`：回显 `.text(#"{"type":"session.updated"}"#)` 入队，供未来真实 Bailian session 对 Loopback 的联调用；不影响既有 mock 协议帧。

#### 5.8 `ConversationEngine.performGreeting` 与诊断增补
```swift
// ConversationEngine.swift
public enum GreetingTrigger: String, Sendable, Equatable { case firstSetup, userRequest, debugPreview }   // 放 Greeting.swift
public enum GreetingRejectionReason: Sendable, Equatable {
    case notConnected, engineBusy, mutedOrPaused, offlineTransport, unsupported, synthesisUnavailable
}
public enum GreetingPlaybackResult: Sendable, Equatable {
    case started(questionID: String)
    case rejected(GreetingRejectionReason)
}
public enum GreetingInterruptionPolicy: String, Sendable, Equatable { case protectedFirstSetup, standard }

// 协议新增（ConversationEngine.swift:17-41 内）+ extension 默认：
func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult
// extension 默认返回 .rejected(.unsupported)
```
- `TurnDebugRecord` 新增 `public var greetingTrigger: GreetingTrigger?`（init 尾部默认 `nil`）。
- `ConversationDiagnosticsSnapshot` 新增（全部尾部默认参数，`:145-203` init 末尾追加）：
  - `turnPhase: TurnPhase = .idle`
  - `lastGreetingTrigger: GreetingTrigger? = nil`
  - `lastGreetingQuestionID: String? = nil`
  - `greetingContextSyncStatus: GreetingContextSyncStatus = .notNeeded`
  - `lastGreetingFirstAudioLatencyMs: Double? = nil`
  - 另新增 `public enum GreetingContextSyncStatus: Sendable, Equatable { case notNeeded, pending, synced, failed(String) }`（放 `ConversationEngine.swift`）。
- **不新增** `greetingInterceptionStatus`（US2 时再补）。

#### 5.9 `RealtimeTextConversationEngine.performGreeting`（高风险点 ②：伪轮 + 首块 waiter）
- **入口校验**（actor 内，顺序写死）：`isStarted && !isStopping` → `!greetingInFlight`（否则 `.engineBusy`）→ `connectionState == .connected && session != nil && !isReconnecting`（否则 `.notConnected`）→ `!isOfflineTransport`（否则 `.offlineTransport`）→ `!isMuted && gazeDecision != .paused && !isInterruptedBySystem`（否则 `.mutedOrPaused`）→ `turnCoordinator.activeTurnID == nil && !playbackActive && !repliesHeld`（否则 `.engineBusy`）→ store 非 nil（否则 `.unsupported`）。任一失败直接返回对应 `.rejected`，**不得** begin note、不得创建伪轮。
- **主流程**（写死顺序）：
  1. 置 `greetingInFlight = true`（defer 清理），记录进入时间戳；
  2. `let script = GreetingPlanner().makeScript(lastQuestionID: store.load().lastQuestionID)`；
  3. `greetingContextTracker.begin(script: script)`；`greetingContextSyncStatus = .pending`；
  4. `try await session.updateInstructions(makeCurrentInstructions())`——用 `withThrowingTaskGroup` 竞速 `clock.sleep(for: .seconds(3))`（复用 `withLocalDeadline` `:4322-4335` 同款模式，超时不抛错而记为失败）；成功 → `.synced`，失败/超时/unsupported → `.failed(脱敏原因)`；**任何结果都不阻断播放**（CX-3）；
  5. **PB-7 重校验**（actor 内重跑第 1 步全部条件 + `sessionGeneration` 未变）：失败则 `greetingContextTracker.discardActiveNote()` 并返回相应 `.rejected`；
  6. 创建伪轮：`let result = turnCoordinator.beginUserSpeech()`；`_ = turnCoordinator.markUserSpeechEnded(for: result.turnID)`；**严禁** emit `.userSpeechStarted` / `.userSpeechEnded`（PL-7）；调 `createTurnArtifacts(turnID:startedAt:scriptedGreeting:)`（见 5.10）；把 `trigger` 对应策略写入 runtime（`.firstSetup → .protectedFirstSetup`，其余 `.standard`）与 `greetingStartContinuation` 槽位；
  7. 逐行构造 `Sentence(turnID:index:text:emotion:actions:)`（index 0/1/2），每行 emit `.assistantText(line.text)` 并同步填入 debugRecords 的 `assistantText`/`emotionTags`/`actionTags`（沿用 `finishLocalRecognition` `:4408-4422` 的离线范式），`await enqueueSentence(...)` 后 `await queue.finish()`，并置 `runtimes[turnID]?.isResponseDone = true`；
  8. 挂起等待首块 waiter（`withCheckedContinuation` 存入 runtime 槽位）；成功 → 先 `store.saveLastQuestionID(script.questionID)`，非 `.debugPreview` 再 `store.saveFirstGreetingConsumed()`（MT-3：**先写 store 再返回**），写 `lastGreetingTrigger/QuestionID/FirstAudioLatencyMs` 诊断，返回 `.started(questionID:)`；失败 → 返回 `.rejected(.synthesisUnavailable)`（若此时 note 仍在且问题未出声，由清理路径负责 discard，见 5.12）。
- **首块 waiter 完成规则**（exactly-once，全部走同一 helper `completeGreetingStartWaiter(turnID:success:)`：锁内/actor 内取出 runtime 槽位置 nil 后 resume）：
  - **成功**：`markTurnHasPlayedAudio`（`:3187-3191`）在本轮第一次 false→true 翻转时调用 helper——两个 enqueue 路径（`:2848`/`:2930`）都汇于此，且串行播放保证首块必然属于第一行；
  - **失败**：`finishTurnPlayback`（`:3202`）与 `cancelRuntimeAndPlayback`（`:3266-3284`，在 `await playbackTask.value` 之后）统一调 helper——覆盖 interrupt/barge-in/stop/断线/静音/暂停/空队列全部路径；`stop()`（`:585-663`）与 `cleanupTurnAfterConnectionLoss`（`:3588-3615`）都汇聚到 `cancelRuntimeAndPlayback`，无需重复挂钩。
- **兼容性约束**：`performGreeting` 调用方任务被取消不撤销已开始的播放；waiter 由引擎路径保证必完成，调用方不会悬死。

#### 5.10 `createTurnArtifacts` scripted-greeting 模式（高风险点 ③：指标/记忆排除）
- 签名改为 `private func createTurnArtifacts(turnID: UUID, startedAt: TimeInterval, cue: AvatarCue? = nil, scriptedGreeting: GreetingTrigger? = nil)`。
- 行为矩阵（写死）：

| 维度 | 普通轮 | cue 轮 | scriptedGreeting 轮 |
|---|---|---|---|
| `recordingTurns` | 创建（在线时） | 不创建 | **不创建** |
| `metricsByTurn` | 创建 | 不创建 | **不创建** |
| `debugRecords` + `turnOrder` | 创建 | 不创建 | **创建**（`greetingTrigger` 填 trigger，metrics 给默认空 `TurnMetrics`） |
| `runtime.localTurn` | 按现有逻辑 | true | **false**（保在线 Active TTS，`synthesisProvider` `:4437-4440` 自动正确） |
| `runtime.cue` | nil | cue | **nil**（保 `.assistantSpeechStarted`/`.assistantEmotion` 正常事件，`:2994`/`:3004`） |

- 排除正确性依赖既有性质，测试必须锁死：`mutateMetrics`（`:3769-3777`）、`finishRecordingTurn`（`:3807`）、`archiveTurnIfNeeded`（`:3831`）、`AvatarScene.mergeCompletedConversationMetrics`（`AvatarScreen.swift:936-942`）在无 `metricsByTurn`/`recordingTurns` 条目时全部 no-op。严禁为 greeting 伪轮写入 `playbackStoppedAt` 等任何 metrics 字段（包括 DEBUG record 的 metrics 副本）。

#### 5.11 严格三句顺序与失败语义（PL-6 / D9）
- `SentencePlayOutcome`（private enum `:96-100`）新增 `case completedWithoutAudio`：`playSentence` 流式路径 `didStartAudio == false` 收场（`:2948`）与预取路径 `audioChunks.isEmpty`（`:2816-2819`）改返回该 case。
- `runPlaybackLoop`（`:2739-2798`）：普通轮对 `.completedWithoutAudio` 与 `.completed` 同义处理（行为不变）；**greeting 轮**（runtime 带 greeting 标记）遇 `.skipped` 或 `.completedWithoutAudio` 立即停止本回合：不再取下一句、按取消语义清理后 `finishTurnPlayback`，并在 `lastErrorMessage` 记脱敏「greeting 第 N 句合成失败/无音频」。
- 结果映射：第一行未出声 → waiter 失败 → `.rejected(.synthesisUnavailable)`，first 状态不消费；第一行已出声后第二/三行失败 → 提前结束播放、first 状态已消费、诊断记部分失败——**严禁**跳过失败句继续播后续句。

#### 5.12 上下文 note 生命周期（CX-4/CX-7）
- `makeCurrentInstructions()`（新增 private helper）：`context.persona.makeInstructions(extraInstructions: context.extraInstructions)` + 非空 `greetingContextTracker.instructionsSuffix()` 以 `\n\n` 追加；`establishConnectedSession` `:3622` 改调它——初始连接/普通重连/rolling memory/probe 全覆盖。
- **discard**（`discardActiveNote()`）触发点：PB-7 重校验失败；waiter 失败（第一行未出声）；greeting 轮结束（`finishTurnPlayback` 或任何取消路径）时**第三行问题尚未出声**。第三行出声的判定：runtime 记录 `greetingQuestionAudible`，在 `emitSentencePlaybackEventsIfNeeded` 命中 `sentence.index == 2` 且属 greeting 轮时置 true。
- **保留**：第三行已出声后 note 存活；`cleanupTurnAfterConnectionLoss`（断线/静音/暂停清场）**不得**清 note——重连 instructions 必须继续携带（CX-4）。
- **completeFirstFollowupTurn()** 触发点（全部仅限「非 greeting 轮」被 finalize 时）：`finishTurnPlayback` 正常结束、`executeBargeIn1a`/`interruptActiveTurn` 中旧轮被取消清理时。触发后追加一次 **best-effort** `session.updateInstructions(makeCurrentInstructions())`（此时 suffix 已为 nil）：fire-and-forget 存入 actor 持有的 `Task`，不等待、不阻塞、失败仅写脱敏 `lastErrorMessage`、**不回改** `greetingContextSyncStatus`；session 为 nil 或未连接时静默跳过。
- `.userRequest`/`.debugPreview` greeting 被普通打断时，打断新轮即第一轮后续回应；其 finalize 同样触发 complete——与 plan 一致。

#### 5.13 `.firstSetup` 保护播放（高风险点 ④）
- runtime 存 `greetingInterruptionPolicy`；**唯一抑制守卫**插在 `processInputChunk` 的 wake-flush 分支之后、`guard canAcceptTurnInput`（`:1039`）之前：
  ```text
  if activeTurn 的 runtime 策略 == .protectedFirstSetup {
      voiceGate.reset(); bargeInDetector.reset(); bargeInPreRoll.clear()
      若 isStopPhraseListening || isStopPhraseWindowStarting → await stopStopPhraseWindow()
      updateGateState(resolvedClosedGateState())
      emitCurrentDiagnostics()
      return   // 不开闸、不开轮、不上传、不启动任何识别窗口
  }
  ```
  该守卫同时覆盖 `.thinking`（首块前）与 `.speaking`（playbackActive）两阶段；`latestInputLevelDB` 测量在函数顶部已更新，不受影响。
- `handleServerSpeechStarted`（`:2515`）入口同样判守卫直接 return（防御性：保护期间本无上送音频，server 事件不应发生）。
- **保持生效**（全部既有路径，不得削弱）：`setMuted`/`setGazeDecision(.paused)`（`:726-764`/`:667-703`）、系统音频中断（`handleAudioSessionEvent` `:3717-3765`）、后台（App 层 stop）、UI `interrupt()`（`:766-768`）、`stop()`——它们经 `cancelActiveTurn`/`cleanupTurnAfterConnectionLoss` 取消 greeting 轮，已出声则 first 状态已消费、不补播。
- `.userRequest`/`.debugPreview`（`.standard`）：1a/1b/语音命令/云端轮全部按 003 既有规则，不得受上述守卫影响。

#### 5.14 `RuleBasedEmotionStateMachine` 主动发言入口
- 修改 `:291-317` 的 `canStart` 判定：`.idle`、`.attending` 直接允许；`.reacting` 底色（`Self.underlyingStateKind(of: r.returnTo)`）为 `.idle`/`.attending`/`.thinking`/`.listening` 均允许。其余规则（事件序列、cooldown 清理、speakingOverlay/poutOverlay 清理）一行不动。
- **严禁**伪造 `.userSpeechStarted`；严禁改变 listening/thinking/reactive 既有转移。

#### 5.15 App 组合与首次触发协调
- `AppComposition`：新增 `@ObservationIgnored let greetingStateStore: any GreetingStateStore = UserDefaultsGreetingStateStore()`（`init` 内或惰性，唯一实例）；`makeConversationEngine` 构造 `OfflineConversationEngine`（`:413-438`）时透传 `greetingStateStore:`（两个 init 链都需加尾部默认参数 `greetingStateStore: (any GreetingStateStore)? = nil` 并穿透到 `RealtimeTextConversationEngine`——nil 时引擎 `performGreeting` 返回 `.unsupported`）。
- `AvatarScene` 新增状态（全部 `@ObservationIgnored`）：`isAvatarScreenVisible`、`firstGreetingTask: Task<Void, Never>?`、`firstGreetingFailureCount`、`lastFirstGreetingFailureAt: TimeInterval`、`lastGreetingConnectionState: ConnectionState`。
- **可见性**：`AvatarScreen.body` 增补 `.onAppear { scene.handleScreenAppear() }`（`:1778` 的 `.onDisappear` 旁）；`handleScreenAppear` 置 true 并评估，`handleScreenDisappear`（`:591-599`）内置 false——调试面板保活路径不恢复可见。
- **评估挂点（4 处，共用 `evaluateFirstGreetingTrigger()`）**：① `startConversation` 初始 diagnostics 赋值后（`:854` 之后）；② diagnostics stream 每条快照（`:927-933` 的 loop 内）；③ `handleForeground`（`:478-487`）尾部；④ DEBUG 重置方法内。
- **评估逻辑**：store/diagnostics/引擎缺一即返；`firstGreetingTask != nil` 即返；连接状态从非 `.connected` 变为 `.connected` 或重新进入前台/可见时清零失败计数；构造 `GreetingAutoTriggerInput`（`isMuted`/`isCapturePaused` 由 `gateState` 模式匹配 `.muted`/`.paused` 推导，`isOfflineTransport` 由 `offlineStatus != .inactive` 推导，`isAppActive = isSceneActive`）；仅 `.shouldFire` 且通过 MT-4 节流（同一连接 `.synthesisUnavailable` 最多 3 次、间隔 ≥ 10 s，用 `clock.now` 判定）才起 `firstGreetingTask` 调 `performGreeting(trigger: .firstSetup)`：
  - `.started` → 确认 `store.load().hasConsumedFirstGreeting == true`，结束；
  - `.rejected(.synthesisUnavailable)` → 计数 + 记时间；
  - 其他 rejected → 不计数、保持 pending 待下次评估；
  - 任务结束置 `firstGreetingTask = nil`。
- **清理**：`detachAndBeginConversationStop`（`:858-877`）与 `handleBackground` 中 `firstGreetingTask?.cancel(); firstGreetingTask = nil`。
- `ConversationDebugPanel`：新增 Section「自我介绍问候（009）」：「播放自我介绍」按钮（`performGreeting(.debugPreview)`，不消费 first、不受 MT-4 节流但受引擎 busy 限制）、「重置首次问候」按钮（store reset + 立即评估，`#if DEBUG` 下可用）、`LabeledContent` 展示 trigger/questionID/sync 状态/首块延迟/turnPhase。按钮经 scene 转发方法，Panel 不直接持引擎。

### 6. 原子化施工步骤（自底向上）

- **Step 1：契约文档增补（T002）**
  - 改动文件：`specs/003-m2-voice-conversation/contracts/realtime-session.md`、`conversation-engine.md`
  - 要点：additive 增补 `updateInstructions`（含 ack/FIFO/失败唤醒口径）与 `performGreeting` + 诊断字段，注明「来源 009，不改变既有行为语义」。
  - 最小验证命令：纯文档，`git diff --stat` 确认仅两文件。
- **Step 2：纯逻辑类型 + 测试（T004/T005/T008–T013）**
  - 改动文件：`Greeting.swift`、`GreetingAutoTriggerPolicy.swift`、`GreetingStateStore.swift` 与 4 个新测试文件
  - 要点：先写失败测试（GS/GP/AT/store/tracker 全矩阵）再实现；store 测试用唯一 suite。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "GreetingPlannerTests|GreetingAutoTriggerPolicyTests|GreetingStateStoreTests|GreetingContextTrackerTests"`
- **Step 3：情绪主动发言入口（T055/T056）**
  - 改动文件：`RuleBasedEmotionStateMachine.swift`、`ConversationTransitionTests.swift`
  - 要点：先写 idle/attending 直接 `.assistantSpeechStarted` 失败测试；改 `canStart`。
  - 最小验证命令：`swift test --filter ConversationTransitionTests`
- **Step 4：session 协议与 Fake/Loopback（T014–T017）**
  - 改动文件：`RealtimeTextSession.swift`、`FakeRealtimeTextSession.swift`、测试增补 `RealtimeDecodingTests.swift`/`RealtimeTextEngineTests.swift`
  - 要点：协议 + 默认 extension；Fake 记录；Loopback 回显；mid-session frame 结构测试。
  - 最小验证命令：`swift test --filter RealtimeDecodingTests`
- **Step 5：Bailian ack 协调（T018）**
  - 改动文件：`BailianRealtimeSession.swift`、测试增补 `RealtimeDecodingTests.swift`
  - 要点：按 §5.6 实现；测试覆盖 ack 成功、server error 唤醒、close 唤醒、并发第二个 update 拒绝、与 append/clear/commit 的 FIFO 顺序、调用方取消唤醒。
  - 最小验证命令：`swift test --filter RealtimeDecodingTests`
- **Step 6：引擎 playback 基础（T020–T029、T055 不含 US2）**
  - 改动文件：`ConversationEngine.swift`、`RealtimeTextConversationEngine.swift`、`OfflineConversationEngine.swift`、`GreetingEngineTests.swift`
  - 要点：先写 GreetingEngineTests 失败测试（rejection 矩阵/首块回执/严格顺序/指标记忆排除/store 写入/事件语义）；再实现 §5.8–§5.11。`completedWithoutAudio` 改造须跑通既有引擎全量回归。
  - 最小验证命令：`swift test --filter GreetingEngineTests && swift test --filter RealtimeTextEngineTests`
- **Step 7：保护播放（T057/T058）**
  - 改动文件：`RealtimeTextConversationEngine.swift`、`GreetingEngineTests.swift`
  - 要点：§5.13 两处守卫；测试覆盖播放中语音输入零上传/零新轮/零打断、`.userRequest` 普通 1a 仍生效。
  - 最小验证命令：`swift test --filter GreetingEngineTests`
- **Step 8：上下文同步接入（T030–T033）**
  - 改动文件：`RealtimeTextConversationEngine.swift`、`GreetingEngineTests.swift`
  - 要点：`makeCurrentInstructions()` 切换 `:3622`；update/ack 等待/重校验；note discard/complete/best-effort 清除更新。
  - 最小验证命令：`swift test --filter GreetingEngineTests`
- **Step 9：App 接线（T034–T038）**
  - 改动文件：`AppComposition.swift`、`AvatarScreen.swift`、`ConversationDebugPanel.swift`
  - 要点：§5.15；iOS 编译验证。
  - 最小验证命令：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- **Step 10：全量门禁**
  - 最小验证命令：见 §7.2 全量四条。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（强断言底线）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- | :--- |
| `GreetingPlannerTests` | 正例 | GS-1–GS-5 | bank == 精确 5 题；lines == 3；第 1/2 句逐字等于 §5.1 写死文案；emotion 精确 `happy/gentle/playful`；`actions == [.init(action: .wave, charOffset: 0)]`；`catalogVersion == 1`；plainText 无 `<`/`>` |
| 同上 | 正例/边界 | GP-1–GP-7 | 注入 selectionIndex 序列输出精确可断言；排除 last 后 M 候选按原序第 i 个；bank==1 不崩溃；连续两次 questionID 不同（bank>1） |
| `GreetingAutoTriggerPolicyTests` | 正例/边界 | AT-1–AT-7 + 冲突 | 7 条优先级逐一命中；多条件同现时高优先级胜出（如 consumed+notConnected → alreadyConsumed） |
| `GreetingStateStoreTests` | 正例/异常 | 默认/持久化/reset/隔离 | 默认 false+nil；同 suite 新实例读回；reset 后复原；非法/空 lastQuestionID 不崩溃；测试 suite 与 standard 互不可见 |
| `GreetingContextTrackerTests` | 正例/边界 | suffix 生命周期 | begin 后 suffix 含全部三句文本与问题 id、不含用户文本；discard/complete 后 nil；重复 begin 覆盖；未 begin 为 nil |
| `ConversationTransitionTests` | 正例/兼容 | idle/attending 主动发言 | idle 与 attending 直接 `.assistantSpeechStarted` → `.speaking`；既有 listening/thinking 用例不改断言全绿 |
| `RealtimeDecodingTests` | 正例 | mid-session frame | update 帧 JSON 含 modalities `["text"]`、`turn_detection` null、transcription/audio 配置与初始帧一致、instructions 精确替换、无密钥字段 |
| 同上 | 正例/异常 | ack waiter | `session.updated` → 成功返回；server error → 抛脱敏错误；close/连接错误 → 抛错唤醒；第二个并发 update → 抛 already-in-flight；append→update→commit 的 sentMessages 帧序严格 FIFO |
| `RealtimeTextEngineTests`（增补） | 正例 | fake session updates | engine 触发后 `instructionsUpdates` 记录完整 instructions（含 persona 文本 + note），非 note-only |
| `GreetingEngineTests` | 异常反例 | rejection 矩阵 | notConnected/engineBusy（普通轮进行中）/mutedOrPaused/offlineTransport/无 store unsupported；正在播放时第二个 trigger → `.engineBusy` 且不叠放（TTS 请求数不增加） |
| 同上 | 正例 | 首块回执 | `.started` 只在 `audioIO.enqueuedItems` 出现第一轮首个非空块后返回；返回时 `saveLastQuestionID` 已写入；`.firstSetup`/`.userRequest` 已消费 first、`.debugPreview` 未消费 |
| 同上 | 异常 | 合成失败 | `failureRule` 使第一行抛错/空流 → `.rejected(.synthesisUnavailable)`、first 未消费、第二三行**零** TTS 播放入队；第二行失败 → 第一行已播、第三行不入队、first 已消费 |
| 同上 | 异常 | waiter 零泄漏 | interrupt-before-first-audio / `stop()` during synthesis → `performGreeting` 均返回 rejected 不悬死；`activePlaybackTaskCount() == 0`、`audioIO.playbackWaiterCount == 0` |
| 同上 | 正例 | 事件与 TTS | `recordedRequests` 使用在线 tts（非 offline）；事件序列含 `.assistantSpeechStarted`、`.assistantEmotion(.happy/.gentle/.playful)` 各一次、`.assistantAction(.wave)`；**不含** `.assistantCue`/`.userSpeechStarted`/`.userSpeechEnded` |
| 同上 | 正例 | 指标/记忆排除 | greeting 完成前后 `latencyRecorder` 的 `M_answer`/`M_feedback` 样本数不变；`RecordedEvents.turns` 无该轮；diagnostics `recentTurns` 首条 `greetingTrigger` 正确 |
| 同上 | 正例 | 上下文 | update 指令含 note；第一行未出声或第三句未出声即结束 → 重连 instructions **不含** note；第三句出声后重连**含** note；第一轮后续完成后再重连**不含** note 且收到一次清除 update |
| 同上 | 正例 | 保护播放 | `.firstSetup` 播放中注入语音块：`sentChunkCount`/`uploadedAudioBytes` 零增长、`finishUserTurnAttemptCount == 0`、无 `.userSpeechStarted`、播放完整三句；`.userRequest` 播放中 1a 注视插话仍打断（对照） |
| 同上 | 边界 | ack 等待重校验 | update 挂起期间注入用户语音开门/静音 → 返回 rejected 不抢插、note 已撤销 |
| `RealtimeTextEngineTests`（全量） | 兼容回归 | 既有全部用例 | 零断言修改全绿；`completedWithoutAudio` 重构不改变普通轮行为 |

#### 7.2 完整门禁命令清单
```bash
# 1. 新增目标单测
cd Packages/MiniMateKit && swift test --filter "Greeting"
# 2. 全量测试（不得少于基线 549 + 本任务新增数，且零失败）
cd Packages/MiniMateKit && swift test
# 3. iOS 模块条件编译（#if os(iOS) 分支不受影响验证）
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
# 4. App 模拟器编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
# 5. 脱敏自查：新增代码/测试无密钥、无厂商隐私新增读取
grep -rn "apiKey\|Authorization\|Bearer" Packages/MiniMateKit/Sources/MMConversation/Greeting*.swift || echo "clean"
# 6. 仓库状态
git status
```
（沙盒内跑 `swift test` 按 §3.2 加 cache 环境变量与 `--disable-sandbox`。）

### 8. 项目附加产出要求
- **T019/R1 与 T039 真机验收**：列为实施后用户验收环节（quickstart 2、3 节），结果由用户确认后回填 `research.md`（属 T052，不在本单施工范围）。
- 验收收口时同步 `docs/CODEBASE_MAP.md`：`MMConversation` 行补 greeting 组件与 `updateInstructions`；`App/MiniMate/Screens/` 行补首次问候触发协调；§3 公共复用设施表补 `GreetingStateStore`/固定脚本单源条目。
- 验收收口时按项目规则在 `docs/HANDOFF_LEDGER.md` 补一条契约变更（含新全量测试基线数），并登记「R1 生产实测结论」与「note 清除 best-effort update」两条关键事实。

### 9. 实施方偏差止损规则
- **可自决微调**：私有变量/helper 命名、注释格式、测试内夹具组织方式、DEBUG 面板 Section 内行序（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突（含行号漂移导致的语义不符）；
  2. 需要修改文件改动表之外的文件（特别是 `interceptVoiceCommandOnGateCloseIfNeeded` 或任何 US2 通道）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽隐私/脱敏/只读红线，或 greeting 需要绕过收音/注视/静音闸门；
  5. 实测发现 `session.update` 帧结构、Fake/Loopback 或 AVAudio 行为与本单假设不符；
  6. 发现 greeting 伪轮无法在不改 `interceptVoiceCommandOnGateCloseIfNeeded` 的前提下满足保护播放。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 复审通道：隔离 implementer 施工 + 独立只读 reviewer（SWE-2.1 High，标准档，共 4 轮）；审查员各轮零修改核验通过。
- Round 1：4 项阻断——CX-7 当前会话 note 未清除、firstSetup 误用 non-interruptible lane、Greeting 测试竞态、测试夹具共享越界；均已根因修复并补回归。
- Round 2：1 项阻断——ack timeout/cancellation 后 note/clear 在真实 Bailian send pipeline 可能乱序；重构为 FIFO sender loop 修复。
- Round 3：1 项阻断——不相关 server error 可能消费 ACK shadow 并让 stale ack 误完成 replacement；以 benign error 精确豁免 + unknown error 保守 poison ACK channel 修复。
- Round 4：通过，阻断项 0；确认 poisoned update 仍按 FIFO best-effort 写线但绝不误报成功，符合 CX-3/CX-7。
- 已披露并接受的解释：D4 允许第二句 TTS prefetch，但失败句之后零 playback enqueue/output；offlineTransport 检查前置以兑现 offline rejection matrix。
- 最终门禁：`swift test --filter "Greeting"` 53 tests 连续 5 次通过；全量 `swift test` 619 tests / 0 failures；MMConversation iOS xcodebuild 与 App simulator xcodebuild 均 BUILD SUCCEEDED；敏感词 grep clean。
- 收口提醒：本任务尚未经用户确认验收；不得勾选 tasks、commit/push。收口时需更新 `docs/CODEBASE_MAP.md` 与 `docs/HANDOFF_LEDGER.md`，并保留 R1/T019 真机实测未完成的非阻断待办。

### 真机验收返工复审记录（标签漏读 + 互动短答承接）

- 初次返工曾同时修改 `TagParser` 剥离 `</kind:value>` 并强化固定问候上下文 note；独立只读 reviewer（SWE-2.1 High，轻量模式，1 轮）当时结论通过、阻断项 0。
- 用户随后拍板：`</kind:value>` 优先视为模型输出问题，不通过 parser 语义兼容就地修复；相关 parser 改动与回归测试已回退，问题转记 `issues/model-valued-closing-tags.md` 后续单独处理。当前有效代码返工仅为固定问候上下文 note 强化。
- 复审已确认：问候 note 播放前已 await update，第三句出声后不会早清，第一轮后续回答生成期间 note 仍在 instructions 中；未发现比 prompt 指令性不足更能解释“好的 → 嗯，知道啦”的生命周期 bug。
- 非阻断残余风险：prompt 强化无法由单测证明模型必然承接，需用户真机复验“好的 → 讲笑话/自然接续”；若 DEBUG「上下文同步」非已同步，则需另查生产 session.update 链路。
- 当前门禁（parser 回退后）：全量 `swift test` 620 tests / 0 failures；`swift test --filter 'GreetingContextTracker|TagParser'` 20 tests / 2 suites / 0 failures；MMConversation iOS xcodebuild 与 App simulator xcodebuild 均 BUILD SUCCEEDED。
- 2026-12-06 用户确认真机验收并授权收口：提交前同步勾选已完成的 US1/基础任务，保留 T019/T039 等量化真机矩阵与 US2/US3 未勾选；`</kind:value>` 标签漏读作为 open issue 延后专项处理。
- 2026-12-06 用户进一步确认 T019/R1 真机正常：mid-session update 后 3+ 轮普通对话无连接、转写或回答异常；已补勾 T019，SC-006 完整统计仍待 US3 矩阵。
- 2026-12-06 用户完成 T039/quickstart 3.1–3.4 验收：首块延迟样本 398/303/320/342/407 ms（nearest-rank p50=342 ms、p90=407 ms，均 < 3 s），只播一次、未出声不消费与推迟触发均确认通过；已补勾 T039。
