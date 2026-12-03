# 003-m2-voice-conversation Phase 6（US4 打断）执行单

- **状态**：已完成并验收收口
- **Git 基线**：`main` @ `4dabd4c`（`feat(m2): implement voice conversation loop, manual turn & TTS retry (003 Phase 4)`）
- **关键基线**：Swift 6.2 tools-version / Swift 6 严格并发（`SWIFT_STRICT_CONCURRENCY = complete`）、Xcode 26 / `iPhoneOS27.0.sdk`、iOS 26+ / macOS 26；实测纯逻辑单测基线 **304/304（37 suites）全过**；001 V2 真机（iPhone 16 Pro Max / iOS 27.2）已验证 `zh_CN` 系统语音识别离线资源已安装；006 Route 1 形象资产已具备 `mouthPucker`、`cheekPuff`、`browDownLeft/Right`、`browInnerUp`、`eyeSquintLeft/Right` 形态键。
- **拍板决议摘要**：用户授权执行单产出后免审直接按推荐项定稿开工 → 全部采纳推荐项 **1A / 2A / 3A**（`ConversationEvent.assistantSpeechInterrupted(BargeInReason)`；1b 停口令命中后 `0.8 s` 尾音抑制窗口；无摄像头/感知 `nil` 时回退允许 1a 声学打断）。

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `.specify/memory/constitution.md` 全部硬性红线：
>   - **隐私与密钥**：API Key 仅存 iOS Keychain / 环境变量，严禁写入仓库、日志或测试夹具；严禁读取 `Assets/voice-samples/`；开发/debug 期间严禁擅自读取用户配置的其他模型厂商任何信息（连厂商名也不得读）。
>   - **本地隐私闸门（PV-1 / PV-2）**：`GateState` 不为 `.open` 时 `RealtimeTextSession.send` 调用次数必须为 0；`muted`/`paused` 状态不得建连或上传；端侧 1b 停口令识别强制 `requiresOnDeviceRecognition = true`，音频绝不上传苹果服务器或云端 LLM。
>   - **架构单向依赖与陪伴原则**：`MMConversation` 严禁依赖 `MMPerception`；感知结果除视线追踪外严禁绕过 `EmotionStateMachine` 直接驱动渲染；不引入第三方依赖；严禁另开第二个 `AVAudioEngine` 或改动 `AVAudioSession`；严禁调用已知会触发系统库 `SIGTRAP` 的纯 `SpeechDetector`-only `SpeechAnalyzer` worker。
>   - **设计阶段只写执行单**：本阶段仅创建本执行单，不改动任何代码、测试、工程配置、`specs/`、`CODEBASE_MAP.md` 或 `HANDOFF_LEDGER.md`；实现阶段未经用户明确确认验收，不得勾选 `tasks.md`、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：交付 `003-m2-voice-conversation` **Phase 6: User Story 4 — 打断（T042–T046）**，落地「最小剩余播放时长保护（默认 `2.0 s`） + 注视/未注视双轨打断（1a 注视插话续聊 / 1b 未注视端侧中文停口令静默停播） + 被打断内部嘟嘴表情反馈（`pout`，默认 `2.0 s`） + 调试面板调参与 `M_bargein` 观测」。
- **选择理由**：主会话已与用户定题先做 Phase 6（暂不做 Phase 5），且已核验全部前置依赖满足——Phase 4 闭环、`AudioIO` 双 lane 与代际追踪、`BailianRealtimeSession` Manual 模式 `cancelResponse` / `clearInputBuffer` FIFO 线性化、`DoubaoTTSProvider.cancelAll()`、006 模型 `mouthPucker`/`cheekPuff` 形态键及 304/304 基线单测均已就绪，无阻断冲突。用户已验收的 `T038` 与配套 `specs/` 同步归入本单 §8 附加产出与验收收口清单。
- **用户已拍板并直接写入下篇终态的产品决议**：
  1. **最小剩余播放时长保护**：默认 `2.0 s`（调试面板可调）；`responseDone` 未到达时默认视为剩余内容仍长（允许打断）；`responseDone` 到达后综合 `AudioIO` 可打断队列精确剩余音频时长 + 已收到未入队文本/预取音频估算时长，`< 阈值` 时一律忽略 1a/1b/服务端打断。
  2. **双轨触发条件**：
     - **1a（注视小瓜 + 插话）**：复用感知层 `isLookingAtScreen` 并带 `1.0 s` 注视宽限（防眨眼/瞬时扫视）；走 `BargeInDetector` 播放期高阈值（`playback`）连续人声 `≥ 250 ms` 或服务端 `speechStarted`（先到者触发，Manual 配置不依赖服务端）；按 B-4 / E-2 停播、清缓存并进入 `Listening` 开启新一轮对话（`M_bargein p50 < 300 ms`）。
     - **1b（未注视小瓜 + 端侧中文停口令）**：使用 iOS `SFSpeechRecognizer(locale: "zh-CN")` 离线模式（`requiresOnDeviceRecognition = true`、`shouldReportPartialResults = true`），直接共享 `AudioIO.input` 已做 AEC 的 PCM 流，仅在「正在播放 + 剩余时长 ≥ 阈值 + 未注视（超过宽限）」窗口激活，其余时刻完全休眠；默认 12 条中文停口令子串匹配（`别说了`/`别讲了`/`不要说了`/`先别说`/`停下`/`停一下`/`暂停`/`安静`/`闭嘴`/`住嘴`/`好了好了`/`行了行了`）；无权限或离线模型不可用时静默降级为仅 1a 生效；命中后仅执行 B-4 停播并结束旧轮回到 Attending/Idle，**不发起新一轮云端对话**，命中后 `< 300 ms` 停播。
  3. **被打断嘟嘴反馈**：1a 与 1b 均触发 `MMEmotion` 内部专用预设 `pout`（默认 `2.0 s` 可调；不改 `EmotionTag` 8 枚举与豆包 TTS 映射）；基于 006 模型 `mouthPucker` + 轻微 `cheekPuff` + 轻微委屈皱眉；1b 保持满时长后自然回 Attending/Idle，1a 叠加在 `Listening` 上并在进入 `Thinking`/`Speaking` 时提前结束。
  4. **调试面板**：`ConversationDebugPanel` 增加最小剩余播放时长、嘟嘴维持时长两个可调滑杆、端侧停口令状态/最近识别文本/命中词展示与 `M_bargein` 指标；`AvatarDebugPanel` 支持嘟嘴权重实时微调与一键预览。
- **摸底关键发现（必知风险）**：
  1. **`App/MiniMate/Info.plist` 并不存在**：工程使用 `GENERATE_INFOPLIST_FILE = YES`，权限文案以 `INFOPLIST_KEY_*` 写在 `App/MiniMate.xcodeproj/project.pbxproj:288-290`（Debug）与 `319-321`（Release）。必须以 `INFOPLIST_KEY_NSSpeechRecognitionUsageDescription` 写入两个构建配置，严禁新建孤立的 `Info.plist` 文件（否则运行时调用 `SFSpeechRecognizer.requestAuthorization` 会直接崩溃）。
  2. **Phase 4 现状存在两处需在 Phase 6 根修的遗留口径**：
     - 现有 `RealtimeTextConversationEngine.swift:562-581` 在 `playbackActive == true` 时仍直接走 `voiceGate`（120 ms 抢占）而非 `BargeInDetector`（250 ms + 剩余时长 + 注视分流），且 `cleanupSupersededTurnResources`（`718-730`）漏掉了 B-4 要求的 `session?.clearInputBuffer()`，同时把 `playbackStoppedAt` 记在 `cancelRuntimeAndPlayback` 之后（混入了网络取消开销）。Phase 6 接入后，既有测试 `RealtimeTextEngineTests.swift:1401`（`supersedingTurnFollowsE2OrderAndDoesNotKillNewTurn`）中仅喂 `0.26 s` 音频 + `120 ms` 人声的 Phase 4 刺激序列需按 Phase 6 契约更新为长音频 + `≥ 250 ms` 人声（断言不变）。
  3. **006 模型 2D 嘴部挂件混叠陷阱**：实读 `build_glb_route1.py:827-903` 确认，`mouthPucker` 会藏起 `omega_ribbon` 并弹出小号圆形 `'o'` 嘴 `open_mouth_disc`，而 `mouthSmileLeft/Right` 与 `jawOpen` 会同步拉伸/放大同一个 `open_mouth_disc`。若在被打断瞬间直接叠加 `pout` 而不衰减旧说话表情淡出层/底色中的 `mouthSmile`/`mouthFrown`/`jawOpen`/`mouthFunnel`，会导致小嘟嘴被拉宽变形；且在 `SFSpeechRecognizer` 停止时严禁持锁调用 `task.cancel()`（同步回调 `resultHandler` 会自锁死锁）。下篇已针对这两处给出确定性防护方案。

### 2. 待用户拍板的决策清单

<!-- 下篇正文已按全部推荐项（1A / 2A / 3A）写成无条件分支终态；若全选推荐项（回复如 "1A 2A 3A"），主会话直接更新顶部元信息即可定稿，无需再次唤醒 designer。 -->

1. **打断反馈事件契约边界（`ConversationEngine` → `EmotionStateMachine`）**
   - **1A（推荐）**：在 `MMCore` 新增 `BargeInReason`（`.userBargeIn` / `.stopPhrase`）与 `ConversationEvent.assistantSpeechInterrupted(BargeInReason)`；引擎仅在 1a/1b 真实用户打断时于 `.assistantSpeechEnded` 之后发出该事件（网络断线、路由变更、手动 `stop` 不发，避免非打断误嘟嘴），状态机收到后叠加内部 `pout` 图层，不改动 `AvatarStateKind`、8 个 `EmotionTag` 或 `FeedbackLatencyTracker`。
   - **1B**：不新增 `ConversationEvent` case，由 `App` 层监听诊断快照或旁路回调直接调用状态机 `triggerPout()`。*权衡：1b 不发 `.userSpeechStarted`，仅靠 `.assistantSpeechEnded` 无法区分正常播完与喊停，旁路通知会割裂单一事件总线并难以在纯逻辑测试中验证事件顺序。差量：若选 1B，移除 §5.1 的 `BargeInReason` 与 `ConversationEvent` 新 case，改为在 `ConversationEngineDiagnostics` 增加打断回调或在 `AvatarScene` 旁路调用 `RuleBasedEmotionStateMachine.triggerPout()`，并同步更新 §5.7/§6/§7/§8。*

2. **1b 停口令命中后的尾音防误触窗口**
   - **2A（推荐）**：1b 命中停口令停播后，启用 **`0.8 s` 尾音抑制窗口**（`BargeInParams.postStopPhraseSuppressionDuration = 0.8`），期间保持 `voiceGate` 复位闭合且不上传音频，防止用户说“好了好了，别说了”在前半句 partial 命中停播后，后半句尾音立刻以 120 ms 正常阈值打开 `voiceGate` 触发一轮意外云端对话。
   - **2B**：不设尾音抑制窗口，1b 停播后立即恢复 `voiceGate` 正常 120 ms 监听。*权衡：partial 命中极快（如刚说到“停一”或“好了好了”就停播），紧随其后的尾音（“下呀”“别说了”）在真实外放场景大概率再次打开闸门。差量：若选 2B，将 `BargeInParams.postStopPhraseSuppressionDuration` 默认值改为 `0.0`，下篇移除尾音抑制分支与对应单测。*

3. **摄像头权限被拒或无感知流时的注视信号回退策略**
   - **3A（推荐）**：`ConversationEngine.setUserLookingAtScreen(_ isLooking: Bool?)` 区分 `nil`（感知未运行/无摄像头权限）与 `false`（感知运行中但未注视/无人脸）。仅当 `nil` 时默认回退允许 1a 声学打断（避免拒开摄像头权限后完全无法打断，且保持未注入感知的既有单测兼容）；只要 ARKit 正常出帧，一律严格按 `isFaceTracked && isLookingAtScreen` + `1.0 s` 宽限分流 1a/1b。
   - **3B**：摄像头不可用（`nil`）时一律视为未注视，禁用 1a 声学打断，仅允许 1b 停口令。*权衡：未授权摄像头权限的纯语音用户无法通过自然插话接续下一轮。差量：若选 3B，将 `BargeInGazeTracker` 的 `fallbackWhenUnavailable` 设为 `false`，并同步修改既有 `RealtimeTextEngineTests` 中 1a 用例显式调用 `setUserLookingAtScreen(true)`。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ConversationEvent` | `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift:2-24` | 对话事件唯一枚举；穷尽 `switch` 处：`RuleBasedEmotionStateMachine.swift:195`（其他两处 `AvatarScreen.swift:930,968` 已有 `default`） |
| `EmotionTag` | `Packages/MiniMateKit/Sources/MMCore/EmotionTag.swift:2-11` | 云端 `<emo>` 与豆包 TTS 的 8 情绪契约；**严禁新增 `pout` 到此枚举** |
| `GateThreshold` / `GateState` | `Packages/MiniMateKit/Sources/MMCore/GateState.swift:2-35` | 已有 `.playback` 档位；`PV-1` 仅 `.open` 允许上传 |
| `PlaybackLaneTracker` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:62-167` | 代际号保护双 lane 队列；现有测试 `EnergyVoiceGateTests.swift:329-377` 调用无时长参数的 `enqueue(turnID:lane:)` 与 `completeBuffer(in:generation:)`，扩展时必须保留默认参数兼容 |
| `AudioIO` / `FakeAudioIO` / `AVAudioEngineIO` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:170-200, 203-451, 457-876` | 单 `AVAudioEngine` 采集（已启用 AEC）+ 双 `AVAudioPlayerNode` 播放；`AVAudioEngineIO` 锁序恒为 `lifecycleLock -> playbackState` |
| `VoiceGateParams` / `VoiceGateStateMachine` / `EnergyVoiceGate` | `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:11-196` | 提供 `effectiveThresholdDB(for: .playback)` 与 `EnergyVoiceGate.measureSignal(_:)`，**必须复用**，禁止重写 RMS/ZCR 算法 |
| `SpeechDetectorGate` | `Packages/MiniMateKit/Sources/MMAudio/SpeechDetectorGate.swift:12-292` | `internal static resolveValidAudioFormat(_:)`（`L186`）与 `makePCMBuffer(from:targetFormat:)`（`L204`）为纯 `AVFoundation` 转换逻辑，同模块 `OnDeviceStopPhraseRecognizer` 直接复用；严禁解除 `L60-81` 对纯 `SpeechDetector` worker 的阻断 |
| `SentenceSplitter` | `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:39-288` | 流式分句器，私有 `buffer: [Character]`（`L50`）与 `hasSpeakableContent`（`L188`）；可暴露只读 `pendingSpeakableCharacterCount` 供剩余时长估算 |
| `ConversationEngine` / `ConversationDiagnosticsSnapshot` / `ConversationEngineDiagnostics` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:17-155` | 对话引擎协议与诊断快照；全仓唯一实现为 `RealtimeTextConversationEngine`，唯一快照构造点在 `ConversationEngine.swift:129` 与 `RealtimeTextConversationEngine.swift:1539` |
| `TurnCoordinator` | `Packages/MiniMateKit/Sources/MMConversation/TurnCoordinator.swift:12-87` | 轮次生命周期；`cancelActiveTurn()`（`L71`）与 `beginUserSpeech()`（`L21`）支撑 1a/1b 切换 |
| `TurnMetrics` | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:5-103` | 已内置 `bargeInMetricKey = "M_bargein"`（`L8`）、`bargeInDetectedAt`（`L22`）、`playbackStoppedAt`（`L23`）、`mBargeIn`（`L57-59`）与 `record(into:)`（`L81-83`） |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:6-1554` | `processInputChunk`（`L532-595`）、`cleanupSupersededTurnResources`（`L718-730`）、`handleServerSpeechStarted`（`L822-857`）、`runPlaybackLoop` / `playSentence`（`L991-1091`）、`finishTurnPlayback`（`L1166-1194`）、`interruptActiveTurn`（`L1224-1261`） |
| `BailianRealtimeSession` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:655-696` | 已实现 FIFO 线性化 `cancelResponse()`（`L655`）与 epoch 边界 `clearInputBuffer()`（`L680`），无需修改 |
| `RuleBasedEmotionStateMachine` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:7-1393` | 状态机 actor：`handle(_ event:)`（`L190-422`）、`pose(at:)`（`L502-760`）、`pruneTransientLayers`（`L940-950`）、`updatePreset`（`L425`）、`updateCooldown`（`L430`）；`.thinking` 强清嘴/颌/舌键在 `L649-651` |
| `ExpressionPreset` | `Packages/MiniMateKit/Sources/MMEmotion/ExpressionPreset.swift:12-129` | `loadBundled()` 强校验 `EmotionTag.allCases`（8 个）；`pout` 必须作为独立内部预设类型，不得混入 `expression-presets.json` |
| `NoMirroringTests` | `Packages/MiniMateKit/Tests/MMEmotionTests/NoMirroringTests.swift:186-192` | 断言 30 s 纯感知回放期间 `cheekPuff == 0` 且 `mouthPucker == 0`；`pout` 仅由 `.assistantSpeechInterrupted` 触发，天然满足 |
| `RealtimeTextEngineTests` | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:1401-1490` | 唯一在播放期间注入人声抢占的既有测试（`supersedingTurnFollowsE2OrderAndDoesNotKillNewTurn`），原刺激为 `0.26 s` 音频 + `120 ms` 人声，需同步升级为长音频 + `≥ 250 ms` 人声 |
| `AppComposition` | `App/MiniMate/AppComposition.swift:58-135` | 组合根：构造 `RuleBasedEmotionStateMachine`、`AVAudioEngineIO`、`RealtimeTextConversationEngine` |
| `AvatarScreen` / `AvatarScene` | `App/MiniMate/Screens/AvatarScreen.swift:22-160, 582-823, 929-1214` | `handleIncomingFeatures`（`L582`）、`startConversation`（`L672`）、`mergeCompletedConversationMetrics`（`L760` 已自动合入 `M_bargein`）、`syncTunedPreset`（`L1182`） |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:10-275` | `metricKeys`（`L10-17` 尚未列出 `M_bargein`）、`闸门与回声调参`（`L127-184`）、`最近对话轮次`（`L209-271`） |
| `AvatarDebugPanel` | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:492-595` | `表情幅值微调（实时生效）`（`L518-594`）已有 `concerned`/`surprised` 滑杆范式 |
| `project.pbxproj` | `App/MiniMate.xcodeproj/project.pbxproj:288-293, 319-324` | `GENERATE_INFOPLIST_FILE = YES`，Debug 与 Release 配置分别声明 `INFOPLIST_KEY_*` |

#### 3.2 环境与第三方依赖实测陷阱
- **Swift 6.4 `Swift.Clock` 命名冲突**：所有新增代码与测试必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **沙盒内 `swift test` 缓存路径**：沙盒内执行单测须传 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **`GENERATE_INFOPLIST_FILE = YES` 权限键陷阱**：`App/MiniMate/Info.plist` 不存在；调用 `SFSpeechRecognizer.requestAuthorization` 前必须在 `App/MiniMate.xcodeproj/project.pbxproj` 的 Debug 与 Release 两个配置中同时写入 `INFOPLIST_KEY_NSSpeechRecognitionUsageDescription`，否则真机必崩。
- **`SFSpeechRecognizer` 并发锁死锁与主线程阻塞陷阱（iOS 26/27 SDK 实查）**：
  1. `SFSpeechRecognizer.queue` 默认为 `OperationQueue.main`，必须改为专用串行后台 `OperationQueue`（`maxConcurrentOperationCount = 1`, `qualityOfService = .userInitiated`），避免识别回调阻塞 60 Hz RealityKit 渲染。
  2. 调用 `task.cancel()` 或 `request.endAudio()` 可能在调用线程同步触发 `resultHandler` 回调。**严禁在持有 `OSAllocatedUnfairLock` 期间调用 `endAudio()` / `cancel()` / `append(_:)`**，必须先在锁内换出局部变量并递增 `generation`，释放锁后再调用 ObjC 方法。
  3. 严禁新建第二个 `AVAudioEngine` 或触碰 `AVAudioSession`；也严禁触碰 `SpeechDetector`-only `SpeechAnalyzer`（会触发不可捕获 `SIGTRAP`）。
- **006 模型 `mouthPucker` 与 `mouthSmile`/`jawOpen` 挂件混叠陷阱（实读 `build_glb_route1.py:827-903`）**：`mouthPucker` 与 `mouthSmileLeft/Right`、`jawOpen` 共用同一个 2D 嘴部挂件 `open_mouth_disc`。`pout` 生效期间必须按 `(1 - poutFactor)` 衰减残余的 `mouthSmileLeft/Right`、`mouthFrownLeft/Right`、`jawOpen`、`mouthFunnel`，否则嘟嘴 `'o'` 会被说话残影拉变形。
- **`AudioIO.flush()` 与 `M_bargein` 计时点陷阱**：`M_bargein` 衡量「打断命中 → 停播完成」，`playbackStoppedAt` 必须在 `await audioIO.flush()` 返回后立即记录，不得延后到 `session.cancelResponse()` / `clearInputBuffer()` 网络调用之后。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift` | 修改 | 新增 `BargeInReason`（`.userBargeIn` / `.stopPhrase`）与 `ConversationEvent.assistantSpeechInterrupted(BargeInReason)` |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 修改 | 扩展 `PlaybackLaneTracker` 追踪可打断缓冲剩余时长；`AudioIO` 协议新增 `remainingInterruptiblePlaybackDuration`（附默认扩展）；`FakeAudioIO` 与 `AVAudioEngineIO` 实现精确剩余时长 |
| `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift` | 修改 | 为 `VoiceGateStateMachine`、`VoiceActivityGate`（及 `EnergyVoiceGate`）新增 `forceOpen()`，供 1a 声学打断后无缝续传用户新话 |
| `Packages/MiniMateKit/Sources/MMAudio/SpeechDetectorGate.swift` | 微调 | 实现 `VoiceActivityGate.forceOpen()`（锁内调用 `machine.forceOpen()`）；不改动 `start()` 安全降级逻辑 |
| `Packages/MiniMateKit/Sources/MMAudio/BargeInDetector.swift` | 新增 | 纯逻辑 `BargeInParams`、`BargeInSource`、`BargeInDecision`、`BargeInGazeTracker`、`BargeInDetector`（T044，覆盖 B-1/B-2/B-3、宽限计时与单次锁存） |
| `Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift` | 新增 | 纯逻辑 `StopPhraseMatcher`（12 条默认中文停口令 + 规范化子串匹配）、`StopPhraseRecognizerStatus`、`StopPhraseMatch`、`StopPhraseRecognizer` 协议、`FakeStopPhraseRecognizer`，以及 `#if os(iOS) OnDeviceStopPhraseRecognizer`（离线 `SFSpeechRecognizer` 共享 `AudioIO.input` PCM） |
| `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift` | 微调 | 暴露只读属性 `pendingSpeakableCharacterCount: Int` 供剩余待播时长估算 |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | `ConversationEngine` 新增 `setUserLookingAtScreen(_ isLooking: Bool?)`（附默认空实现）；`TurnDebugRecord` 新增 `bargeInTrigger: BargeInTriggerKind?`；`ConversationDiagnosticsSnapshot` 新增打断/停口令只读状态与 `bargeInParams`；`ConversationEngineDiagnostics` 新增 `updateBargeInParams(_:)` |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 接入剩余播放时长估算（4 桶零重算零盲区）、双轨 1a/1b 打断管线、B-4 完整顺序（补齐 `clearInputBuffer()` 与即时 `playbackStoppedAt`）、1a `forceOpen()` + `bargeInPreRoll` 续传、1b 停播不续轮 + `0.8 s` 尾音抑制、`M_bargein` 记录（T045） |
| `Packages/MiniMateKit/Sources/MMEmotion/InternalExpressionPreset.swift` | 新增 | `InternalExpressionKind`（`.pout`）与 `InternalExpressionPreset`（006 校准默认 `pout` 权重与 blendIn/Out） |
| `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` | 修改 | 接入 `poutOverlay`、`assistantSpeechInterrupted` 触发、1a 进 `Thinking`/`Speaking` 提前退出、1b 保持满时长自然回退、冲突嘴型衰减、`updatePoutDuration(_:)`、`updateInternalPreset(_:)` 与 `isPouting` |
| `App/MiniMate.xcodeproj/project.pbxproj` | 修改 | 在 Debug（`L290` 后）与 Release（`L321` 后）配置同时新增 `INFOPLIST_KEY_NSSpeechRecognitionUsageDescription` |
| `App/MiniMate/AppComposition.swift` | 修改 | `#if os(iOS)` 注入 `OnDeviceStopPhraseRecognizer(clock: clock)`，透传 `bargeInParams` 构造 `RealtimeTextConversationEngine` |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 感知注视边沿转发至 `engine.setUserLookingAtScreen(_:)`；持有并同步 `poutDuration`、`bargeInParams` 与嘟嘴微调权重；提供嘟嘴预览/模拟触发方法 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 新增「打断与停口令」区块（最小剩余播放时长滑杆、嘟嘴时长滑杆、注视/剩余时长/端侧识别状态与最近文本/命中词）；指标列表补入 `M_bargein`；轮次明细补入 `M_bargein` 与打断来源 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 微调 | 在「表情幅值微调」区块增加嘟嘴权重滑杆（`mouthPucker`/`cheekPuff`/`browDown`/`browInnerUp`）、预览按钮与模拟打断触发按钮 |
| `Packages/MiniMateKit/Tests/MMCoreTests/MMCoreTests.swift` | 修改 | 补充 `BargeInReason` 与 `ConversationEvent.assistantSpeechInterrupted` 相等性测试 |
| `Packages/MiniMateKit/Tests/MMAudioTests/BargeInDetectorTests.swift` | 新增 | T042：B-1/B-2/B-3、`BargeInGazeTracker`、`StopPhraseMatcher`、`PlaybackLaneTracker` 剩余时长、`VoiceGate.forceOpen()` 全套纯逻辑测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | T043：新增 1a/1b 打断、最小剩余时长保护、B-4 严格调用序、TTS-5、E-2、`M_bargein`、尾音抑制、端侧识别器降级、1b 不上传 PV-1 等测试；同步更新 `L1401` 既有抢占用例刺激时长 |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 修改 | 新增 1a/1b 嘟嘴叠加、提前结束、冲突嘴型衰减、时长热更新、Cue 优先级与 `poutDuration == 0` 禁用测试 |
| `specs/003-m2-voice-conversation/{spec.md,quickstart.md,contracts/audio-gating.md,contracts/conversation-engine.md}` 与 `specs/002-m1-presence/contracts/emotion-state-machine.md` | 修改 | 随实现同步修订规格、契约与真机验收脚本（见 §8） |

#### 4.2 明确不做清单（Non-Goals）
- **严禁实施 Phase 5（T039–T041）**：不改动 `persona.md`、`TagParser.swift` 或 `<user>` 语气策略。
- **严禁实施 Phase 7（T047–T052 `GazeGatePolicy` / 主界面静音按钮 / 静音姿态）**与 **Phase 8（T053–T055 口型 `outputLevel` 接线 / `<act>` 时间戳对齐）**。
- **严禁改动云端协议与 TTS 映射**：不改动 `EmotionTag` 8 个 case、`expression-presets.json`、`BailianRealtimeSession.swift`、`DoubaoTTSProvider.swift`、`tts-emotion-doubao-tts.json`、`ProviderRegistry`、`MMProbeCore`、`MMProbeCLI`。
- **严禁移除 DEBUG TTS 网络探针**（留待后续单独清理）或修改 `RealityKitAvatarRenderer.swift` 与 3D 资产。
- **严禁改动只读/禁读目录**：不触碰 `Assets/voice-samples/`、`Assets/avatar/`、`debug/`、`docs/handoffs/` 既有文件。
- **验收前严禁勾选 `specs/003-m2-voice-conversation/tasks.md`、严禁 `git commit` / `git push`**。

---

### 5. 精确接口与行为契约

#### 5.1 `MMCore` — `BargeInReason` 与 `ConversationEvent`
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift`
  ```swift
  /// 助手说话被打断的触发来源（003 US4）。
  public enum BargeInReason: String, CaseIterable, Codable, Sendable {
      /// 1a：注视小瓜期间插话或服务端打断，随后进入 Listening 开启新轮。
      case userBargeIn
      /// 1b：未注视期间命中端侧停口令，仅停播结束旧轮，不开启新轮。
      case stopPhrase
  }

  public enum ConversationEvent: Sendable, Equatable {
      // ... 既有 15 个 case 保持原样 ...
      /// 003 US4：助手正在说话时被用户打断（用于触发内部嘟嘴反馈，E-2 / 1b 均适用）。
      case assistantSpeechInterrupted(BargeInReason)
  }
  ```
- **边界口径**：仅当旧轮处于真实播报（`hadStartedAssistantSpeech == true`）且被 1a 或 1b 触发打断时发出；主动 `stop()`、网络断线重连、音频路由变化、系统音频中断、`paused`/`muted` 或抢占 `.thinking`（尚未开播）一律**不得**发出该事件。

#### 5.2 `MMAudio` — `AudioIO` 剩余时长与 `VoiceActivityGate.forceOpen()`
- **位置与精确签名**：
  1. `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
     - `PlaybackLaneTracker`：
       ```swift
       private struct QueuedBuffer: Sendable {
           let turnID: UUID
           let duration: TimeInterval
       }
       // 保留默认参数，确保既有 EnergyVoiceGateTests.swift:336-376 零改动编译通过
       mutating func enqueue(
           turnID: UUID,
           lane: PlaybackLane,
           duration: TimeInterval = 0,
           at now: TimeInterval = 0
       ) -> UInt64

       @discardableResult
       mutating func completeBuffer(
           in lane: PlaybackLane,
           generation: UInt64,
           at now: TimeInterval = 0
       ) -> Bool

       /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒，>= 0）。
       func remainingInterruptibleDuration(at now: TimeInterval) -> TimeInterval
       ```
       - 逻辑口径：`interruptibleOrder` 从空变非空时记录 `interruptibleHeadStartedAt = now`；`completeBuffer` 弹出首块后，若队列仍非空更新 `interruptibleHeadStartedAt = now`，否则置 `nil`；`flushInterruptible()` / `clearLanes(interruptible: true, ...)` / `resetAll()` 清空 `interruptibleHeadStartedAt = nil`。
       - `remainingInterruptibleDuration(at now:)`：队列为空返回 `0`；否则 `total = sum(buffer.duration)`，`elapsedInHead = min(head.duration, max(0, now - (interruptibleHeadStartedAt ?? now)))`，返回 `max(0, total - elapsedInHead)`。对非有限 `duration`/`now` 按 `0` 防御。
     - `AudioIO` 协议及默认扩展：
       ```swift
       public protocol AudioIO: Sendable {
           // ... 既有成员保持原样 ...
           /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒）。
           var remainingInterruptiblePlaybackDuration: TimeInterval { get async }
       }
       public extension AudioIO {
           var remainingInterruptiblePlaybackDuration: TimeInterval {
               get async { 0 }
           }
       }
       ```
     - `FakeAudioIO`：
       - `PendingItem` 增加 `let duration: TimeInterval` 与 `let enqueuedAt: TimeInterval`。
       - 新增测试专用覆盖：`public func setRemainingInterruptibleDurationOverride(_ seconds: TimeInterval?)`（传非 `nil` 时夹紧 `>= 0` 直接返回，便于单测精确构造 `1.99 s` vs `2.00 s` 边界）。
       - 无覆盖时计算：`interruptible` 待播项为空返回 `0`；否则 `total = sum(item.duration)`，`earliest = min(item.enqueuedAt)`，`elapsed = max(0, clock.now.timeIntervalSince1970 - earliest)`，返回 `max(0, total - elapsed)`。
     - `AVAudioEngineIO`：
       - `enqueue` 与 `playbackBufferDidComplete` 使用单调时钟 `ProcessInfo.processInfo.systemUptime`（免疫系统校时跳变）及 `chunk.duration` 更新 `PlaybackLaneTracker`。
       - `remainingInterruptiblePlaybackDuration` 返回 `playbackState.withLock { $0.tracker.remainingInterruptibleDuration(at: ProcessInfo.processInfo.systemUptime) }`。
  2. `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift` & `SpeechDetectorGate.swift`：
     - `VoiceGateStateMachine` 新增 `public mutating func forceOpen()`：置 `isOpen = true`、`consecutiveSpeech = 0`、`trailingSilence = 0`、`preRoll.clear()`。
     - `VoiceActivityGate` 新增 `mutating func forceOpen()`（并在 `public extension VoiceActivityGate` 提供默认空操作保障任何外部 mock 兼容；`EnergyVoiceGate` 与 `SpeechDetectorGate` 均显式转发至 `stateMachine.forceOpen()`）。

#### 5.3 `MMAudio` — `BargeInDetector.swift`（T044 纯逻辑）
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/BargeInDetector.swift`
  ```swift
  public enum BargeInSource: String, Codable, Sendable, Equatable {
      case localVoice
      case serverEvent
  }

  public enum BargeInDecision: Sendable, Equatable {
      case none
      case triggered(source: BargeInSource)
  }

  public struct BargeInParams: Sendable, Equatable {
      /// 允许打断所需的最小剩余待播时长（秒，默认 2.0；<= 0 表示关闭保护）。
      public var minRemainingPlaybackDuration: TimeInterval
      /// 1a 播放期间判定打断所需连续人声时长（秒，B-2 默认 0.25）。
      public var consecutiveSpeechDuration: TimeInterval
      /// 视线从“注视”离开后的宽限时长（秒，默认 1.0，防瞬时眨眼/扫视）。
      public var gazeGraceDuration: TimeInterval
      /// 1b 停口令命中停播后的尾音抑制时长（秒，默认 0.8）。
      public var postStopPhraseSuppressionDuration: TimeInterval
      /// 待合成文本语速估算系数（秒/可播字符，默认 0.22 ≈ 4.5 字/秒）。
      public var estimatedSecondsPerCharacter: TimeInterval
      /// 1b 端侧停口令词表（默认 12 条中文停口令）。
      public var stopPhrases: [String]

      public init(
          minRemainingPlaybackDuration: TimeInterval = 2.0,
          consecutiveSpeechDuration: TimeInterval = 0.25,
          gazeGraceDuration: TimeInterval = 1.0,
          postStopPhraseSuppressionDuration: TimeInterval = 0.8,
          estimatedSecondsPerCharacter: TimeInterval = 0.22,
          stopPhrases: [String] = StopPhraseMatcher.defaultStopPhrases
      )
  }

  /// 纯逻辑注视宽限追踪器（支持 1.0 s 宽限与无摄像头传感器回退）。
  public struct BargeInGazeTracker: Sendable, Equatable {
      public let fallbackWhenUnavailable: Bool
      public private(set) var rawIsLooking: Bool?
      public private(set) var lastLookingAt: TimeInterval?

      public init(fallbackWhenUnavailable: Bool = true)
      public mutating func update(isLooking: Bool?, at now: TimeInterval)
      /// 返回在 `now` 时刻是否视作正在注视小瓜；`nil` 表示无传感器且未回退（`fallbackWhenUnavailable == true` 时返回 `true`）。
      public func isEffectivelyLooking(at now: TimeInterval, graceDuration: TimeInterval) -> Bool
      public mutating func reset()
  }

  /// 播放期纯逻辑声学/服务端双源打断检测器（contracts/audio-gating.md B-1–B-3）。
  public struct BargeInDetector: Sendable, Equatable {
      public var consecutiveSpeechDuration: TimeInterval
      public private(set) var accumulatedSpeechDuration: TimeInterval = 0
      public private(set) var hasTriggeredForCurrentPlayback: Bool = false

      public init(consecutiveSpeechDuration: TimeInterval = 0.25)

      /// B-1 / B-2：仅 `isPlaying == true` 时累积人声；使用 `EnergyVoiceGate.measureSignal` 与 `voiceGateParams.effectiveThresholdDB(for: .playback)` + ZCR 区间。
      public mutating func process(
          _ chunk: AudioChunk,
          isPlaying: Bool,
          voiceGateParams: VoiceGateParams
      ) -> BargeInDecision

      /// B-3：服务端 `speechStarted` 在播放期间先到即触发；同一播放期仅触发一次。
      public mutating func processServerSpeechStarted(isPlaying: Bool) -> BargeInDecision

      public mutating func reset()
  }
  ```
- **复用约束**：`BargeInDetector.process` **必须**复用 `EnergyVoiceGate.measureSignal(chunk)` 与 `voiceGateParams.effectiveThresholdDB(for: .playback)` / `minZCRFrequencyHz` / `maxZCRFrequencyHz`，严禁另写一套 dBFS/ZCR 计算。
- **边界口径**：
  - `isPlaying == false` 时，无论 `process` 还是 `processServerSpeechStarted` 均必须清零 `accumulatedSpeechDuration = 0`、`hasTriggeredForCurrentPlayback = false` 并返回 `.none`（B-1）。
  - 空 chunk（`samples.isEmpty` 或 `sampleRate <= 0`）不推进累计时长，返回 `.none`。
  - 单次播放内一旦由 `.localVoice` 或 `.serverEvent` 任一先触发，置 `hasTriggeredForCurrentPlayback = true`，同一次播放内后续任一源再到来一律返回 `.none`（B-3），直到 `reset()` 或 `isPlaying == false`。
  - `BargeInGazeTracker.update(isLooking: false, at: t)` 在前态为 `true` 时锁定 `lastLookingAt = t`；`update(isLooking: nil, at: t)` 清空 `rawIsLooking = nil`、`lastLookingAt = nil`；非有限 `now` 或负 `graceDuration` 安全夹紧处理（不产生 NaN）。

#### 5.4 `MMAudio` — `StopPhraseRecognizer.swift`（1b 端侧停口令）
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift`
  ```swift
  public struct StopPhraseMatcher: Sendable, Equatable {
      public static let defaultStopPhrases: [String] = [
          "别说了", "别讲了", "不要说了", "先别说",
          "停下", "停一下", "暂停", "安静",
          "闭嘴", "住嘴", "好了好了", "行了行了",
      ]

      public let phrases: [String]
      public init(phrases: [String] = Self.defaultStopPhrases)
      /// 剥离空白、换行、标点与符号并小写，确保“好了，好了”/“停 下”稳定命中“好了好了”/“停下”。
      public static func normalize(_ text: String) -> String
      /// 返回首个命中的原始停口令；无命中或空文本返回 `nil`。
      public func match(in transcript: String) -> String?
  }

  public enum StopPhraseRecognizerStatus: Sendable, Equatable {
      case idle
      case requestingPermission
      case listening
      case permissionDenied
      case unavailable(reason: String)
  }

  public struct StopPhraseMatch: Sendable, Equatable {
      public let matchedPhrase: String
      public let transcript: String
      public let isFinal: Bool
      public let detectedAt: TimeInterval
  }

  public protocol StopPhraseRecognizer: Sendable {
      var status: StopPhraseRecognizerStatus { get async }
      var lastTranscript: String? { get async }
      var matches: AsyncStream<StopPhraseMatch> { get }
      func prepare() async
      func startListening(stopPhrases: [String]) async
      func append(_ chunk: AudioChunk) async
      func stopListening() async
  }

  public final class FakeStopPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable { ... }
  ```
- **iOS 生产实现 `#if os(iOS) public final class OnDeviceStopPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable`**：
  - 构造：`public init(locale: Locale = Locale(identifier: "zh-CN"), clock: any MMCore.Clock = SystemClock())`。
  - `prepare()`：
    1. 读取 `SFSpeechRecognizer.authorizationStatus()`：若 `.notDetermined`，置 `.requestingPermission` 并经 `withCheckedContinuation` 调用 `SFSpeechRecognizer.requestAuthorization`；若结果不为 `.authorized`，置 `.permissionDenied` 并返回（**绝不抛错**）。
    2. 构造 `SFSpeechRecognizer(locale: locale)` 并挂载专用串行后台 `OperationQueue`（`maxConcurrentOperationCount = 1`, `qualityOfService = .userInitiated`）。
    3. 检查 `recognizer != nil && recognizer.supportsOnDeviceRecognition && recognizer.isAvailable`；任一不满足则置 `.unavailable(reason: ...)` 并返回（静默降级仅 1a）；全部满足则置 `.idle` 就绪。
  - `startListening(stopPhrases:)`：
    - 仅当 `status == .idle` 且已授权、支持离线识别时启动；若已是 `.listening` 仅刷新 `activePhrases` 幂等返回；若处于 `.permissionDenied` / `.unavailable` 直接空操作。
    - 构造 `SFSpeechAudioBufferRecognitionRequest`：`requiresOnDeviceRecognition = true`、`shouldReportPartialResults = true`、`addsPunctuation = false`、`taskHint = .confirmation`、`contextualStrings = stopPhrases`。
    - 复用 `SpeechDetectorGate.resolveValidAudioFormat(request.nativeAudioFormat)` 确定 `targetFormat`。
    - 递增 `generation &+= 1`，发起 `recognizer.recognitionTask(with: request)`；回调内先持锁核验 `s.generation == gen && !s.hasMatchedInCurrentWindow`：
      - 若有 `result`：更新 `lastTranscript = result.bestTranscription.formattedString`，经 `StopPhraseMatcher(phrases: s.activePhrases).match(in: text)` 命中时立即锁存 `hasMatchedInCurrentWindow = true`，在锁外 `matchesContinuation.yield(StopPhraseMatch(..., detectedAt: clock.now.timeIntervalSince1970))`。
      - 若有 `error`：忽略取消类错误（`301` 或 `generation` 已变）；永久性权限/资源错误（`kLSRErrorDomain` 102/201、`kAFAssistantErrorDomain` 1700）转为 `.permissionDenied` / `.unavailable(reason:)`；瞬态错误（如 `1110` 无语音）结束当前 task 回 `.idle`，记录 `nextRestartAllowedAt = now + 0.3` 防错误死循环。
  - `append(_ chunk:)`：
    - 先在锁内快照 `(isListening, request, targetFormat)`；未监听或无 `request` 直接返回；在锁外调用 `SpeechDetectorGate.makePCMBuffer(from: chunk, targetFormat: targetFormat)` 并调用 `request.append(buffer)`。
  - `stopListening()`：
    - 锁内递增 `generation &+= 1`，取出 `(request, task)` 并置 `nil`，复位 `hasMatchedInCurrentWindow = false`，仅当原状态为 `.listening` 时改回 `.idle`（保留 `.permissionDenied`/`.unavailable`）；**释放锁后**依次调用 `request?.endAudio()` 与 `task?.cancel()`。

#### 5.5 `MMConversation` — `SentenceSplitter`、`ConversationEngine` 与诊断契约
- **`SentenceSplitter.swift`**：
  ```swift
  /// 当前缓冲区内尚未切出为完整 `Sentence` 的可播字符数（字母或数字/汉字），用于剩余待播时长估算。
  public var pendingSpeakableCharacterCount: Int {
      buffer.reduce(into: 0) { count, ch in
          if ch.isLetter || ch.isNumber { count += 1 }
      }
  }
  ```
- **`ConversationEngine.swift`**：
  - `ConversationEngine` 协议新增（附默认扩展空实现，保证 100% 源码兼容）：
    ```swift
    /// 同步感知层的瞬时注视状态（`nil` 表示无摄像头/感知不可用），供 US4 双轨打断宽限判定。
    func setUserLookingAtScreen(_ isLooking: Bool?)
    ```
  - 新增 `BargeInTriggerKind`：
    ```swift
    public enum BargeInTriggerKind: Sendable, Equatable {
        case userAcoustic
        case serverEvent
        case stopPhrase(String)
    }
    ```
  - `TurnDebugRecord` 新增默认 `nil` 字段 `public var bargeInTrigger: BargeInTriggerKind? = nil`。
  - `ConversationDiagnosticsSnapshot` 新增带默认值的字段（保持既有构造调用兼容）：
    ```swift
    public var bargeInParams: BargeInParams = BargeInParams()
    public var isUserEffectivelyLooking: Bool? = nil
    public var estimatedRemainingPlaybackDuration: TimeInterval? = nil
    public var isResponseTextStreaming: Bool = false
    public var stopPhraseStatus: StopPhraseRecognizerStatus = .idle
    public var lastStopPhraseTranscript: String? = nil
    public var lastMatchedStopPhrase: String? = nil
    ```
  - `ConversationEngineDiagnostics` 新增 `func updateBargeInParams(_ params: BargeInParams) async`（附默认扩展空实现）。

#### 5.6 `MMConversation` — `RealtimeTextConversationEngine`（T045）
- **配置与构造兼容**：
  - `RealtimeTextConversationEngineConfig` 新增 `public var bargeInParams: BargeInParams = BargeInParams()`（放最后带默认值）。
  - `RealtimeTextConversationEngine.init` 新增 `stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil`（带默认值）。
- **四桶精确剩余待播时长估算（零重算、零盲区）**：
  - `TurnRuntime` 新增状态：
    - `var isResponseDone = false`（仅在 `finishTextPipeline(turnID:)` 末尾设为 `true`）
    - `var unstartedSentenceEstimates: [Int: UnstartedSentenceDuration] = [:]`（`.textChars(Int)` 在 `enqueueSentence` 写入；`prefetchTask` 合成完成后升级为 `.exactAudio(TimeInterval)`；进入 `playSentence` 时移除）
    - `var activeSentenceRemaining: ActiveSentenceRemaining? = nil`（预取句按精确总音频时长逐块扣减 `chunk.duration`；流式首句按 `speakableChars * estimatedSecondsPerCharacter` 减去累计已入队 `chunk.duration` 且夹紧 `>= 0`；循环结束进入 `waitForTurnPlaybackEndCancellable` 或跳句时置 `nil`）
  - 判定函数 `evaluateBargeInEligibility(turnID: UUID) async -> (eligible: Bool, remaining: TimeInterval?, isStreaming: Bool)`：
    - 若 `runtimes[turnID]?.isResponseDone != true` → 返回 `(true, nil, true)`（模型尚未出完字，默认允许打断）。
    - 否则：`audioRemaining = await audioIO.remainingInterruptiblePlaybackDuration`，`pendingTextAndAudio = activeSentenceRemainingDuration + sum(unstartedSentenceEstimates) + Double(splitter.pendingSpeakableCharacterCount) * secondsPerChar`，`total = max(0, audioRemaining + pendingTextAndAudio)`。
    - 若 `config.bargeInParams.minRemainingPlaybackDuration <= 0` → `eligible = true`；否则 `eligible = total + 1e-9 >= config.bargeInParams.minRemainingPlaybackDuration`。
- **播放期输入路由与双轨执行契约**：
  1. `start(context:)` 成功后启动 `stopPhraseMatchTask` 消费 `stopPhraseRecognizer.matches`，并以非阻塞子 `Task` 调用 `await stopPhraseRecognizer?.prepare()`（权限拒绝或模型缺失不得影响建连与收音）。
  2. `processInputChunk(_ chunk:)`：
     - 尾音抑制检查：若 `let until = suppressVoiceGateUntil`，当 `now < until` 时仅更新 `latestInputLevelDB`、复位 `voiceGate`/`bargeInDetector`、保持 1b 休眠并返回；否则清零 `suppressVoiceGateUntil = nil`。
     - 当 `playbackActive == false`：确保 `bargeInDetector.reset()`、`bargeInPreRoll.clear()`、1b 停止，走既有 `voiceGate.process(chunk, threshold: currentThreshold())` 路径（保留 `.thinking` 抢占 120 ms 逻辑）。
     - 当 `playbackActive == true`：
       - `bargeInPreRoll.append(chunk)`；
       - 调用 `evaluateBargeInEligibility` 并记录最新估算值到诊断快照；
       - 若 `!eligible`：复位 `bargeInDetector`、停止 1b、保持 `.closed(threshold: .playback)` 并返回（**一律不打断**）；
       - 若 `eligible && isEffectivelyLooking(at: now)`（**1a 轨**）：停止 1b、将 `chunk` 送入 `bargeInDetector.process(chunk, isPlaying: true, voiceGateParams: config.voiceGateParams)`，触发则执行 `executeBargeIn1a(source: .localVoice, detectedAt: clock.now.timeIntervalSince1970, preRoll: bargeInPreRoll.drain())`；
       - 若 `eligible && !isEffectivelyLooking(at: now)`（**1b 轨**）：复位 `bargeInDetector`、保持 `.closed(threshold: .playback)`（PV-1 零上传）、若未开启则 `await startStopPhraseWindow()`，随后 `await stopPhraseRecognizer?.append(chunk)`。
  3. **`executeBargeIn1a` 严格顺序（B-4 + E-2）**：
     - 首个 `await` 前同步完成：`turnCoordinator.cancelActiveTurn()`、`playbackActive = false`、`bargeInDetector.reset()`、`bargeInPreRoll.clear()`、`voiceGate.reset()`、`updateGateState(resolvedClosedGateState())`、`inputDiscardDepth += 1`（`defer` 减一）、写入 `metrics.bargeInDetectedAt = detectedAt` 与 `debugRecords[oldTurnID]?.bargeInTrigger`。
     - 依次执行：`await stopStopPhraseWindow()` → **`await audioIO.flush()`** → **立即写入 `metrics.playbackStoppedAt = clock.now.timeIntervalSince1970`** → **`await ttsProvider.cancelAll()`** → **`await session?.cancelResponse()`** → **`await session?.clearInputBuffer()`** → `await cancelRuntimeAndPlayback(turnID: oldTurnID)` → `archiveTurnIfNeeded(oldTurnID)`。
     - 复检生命周期健康后：若 `source == .localVoice` 调用 `voiceGate.forceOpen()` 与 `updateGateState(.open(threshold: currentThreshold()))`；调用 `turnCoordinator.beginUserSpeech()`，严格按序发 **`.userSpeechStarted` →（若旧轮已开播）`.assistantSpeechEnded` → `.assistantSpeechInterrupted(.userBargeIn)`**；若 `source == .localVoice` 将 `preRoll` 逐块经 `sendIfAllowed` 推送至云端。
  4. **`executeBargeIn1b` 严格顺序（B-4 + 静默停播不续轮）**：
     - 入口核验：`isStarted && !isStopping && !isMuted && gazeDecision != .paused && !isInterruptedBySystem && isStopPhraseListening && playbackActive`，且当前 `turnID` 仍满足 `evaluateBargeInEligibility().eligible`。
     - 首个 `await` 前同步完成：`turnCoordinator.cancelActiveTurn()`、`playbackActive = false`、`suppressVoiceGateUntil = clock.now.timeIntervalSince1970 + config.bargeInParams.postStopPhraseSuppressionDuration`、`lastMatchedStopPhrase = match.matchedPhrase`、`lastStopPhraseTranscript = match.transcript`、写入 `metrics.bargeInDetectedAt = match.detectedAt` 与 `bargeInTrigger = .stopPhrase(match.matchedPhrase)`、复位 `bargeInDetector`/`bargeInPreRoll`/`voiceGate`、`updateGateState(resolvedClosedGateState())`、`inputDiscardDepth += 1`（`defer` 减一）。
     - 依次执行：`await stopStopPhraseWindow()` → **`await audioIO.flush()`** → **立即写入 `metrics.playbackStoppedAt = clock.now.timeIntervalSince1970`** → **`await ttsProvider.cancelAll()`** → **`await session?.cancelResponse()`** → **`await session?.clearInputBuffer()`** → `await cancelRuntimeAndPlayback(turnID: oldTurnID)` → `archiveTurnIfNeeded(oldTurnID)`。
     - **绝不开启新 turn、绝不发 `.userSpeechStarted`、绝不调用 `session.send` / `finishUserTurn`**；若旧轮曾开播，依次发 **`.assistantSpeechEnded` → `.assistantSpeechInterrupted(.stopPhrase)`**。
  5. **补齐既有清理路径**：
     - `handleServerSpeechStarted()` 在 `playbackActive == true` 时走 `evaluateBargeInEligibility` + `isEffectivelyLooking` + `bargeInDetector.processServerSpeechStarted(isPlaying: true)` → `executeBargeIn1a(source: .serverEvent, ..., preRoll: [])`。
     - `cleanupSupersededTurnResources` 补齐 `await session?.clearInputBuffer()`。
     - `finishTurnPlayback`、`stop()`、`interruptActiveTurn`、`cleanupTurnAfterConnectionLoss`、`closeSessionForPausedOrMuted`、`interruptionBegan` 均须复位 `bargeInDetector`、清空 `bargeInPreRoll` 并 `await stopStopPhraseWindow()`；`stop()` 额外取消 `stopPhraseMatchTask`。
     - `updateBargeInParams(_:)` 热更新 `config.bargeInParams`，同步更新 `bargeInDetector.consecutiveSpeechDuration`；若 1b 正在监听且 `stopPhrases` 变化则同步更新词表。

#### 5.7 `MMEmotion` — `InternalExpressionPreset` 与 `RuleBasedEmotionStateMachine`
- **位置与精确签名**：
  1. `Packages/MiniMateKit/Sources/MMEmotion/InternalExpressionPreset.swift`：
     ```swift
     public enum InternalExpressionKind: String, CaseIterable, Codable, Sendable {
         case pout
     }

     public struct InternalExpressionPreset: Codable, Sendable, Equatable {
         public let kind: InternalExpressionKind
         public var weights: [String: Float]
         public var blendIn: Duration
         public var blendOut: Duration

         public static let defaultPout = InternalExpressionPreset(
             kind: .pout,
             weights: [
                 "mouthPucker": 0.85,
                 "cheekPuff": 0.35,
                 "browDownLeft": 0.30,
                 "browDownRight": 0.30,
                 "browInnerUp": 0.35,
                 "eyeSquintLeft": 0.20,
                 "eyeSquintRight": 0.20,
             ],
             blendIn: .milliseconds(180),
             blendOut: .milliseconds(300)
         )

         public static let defaults: [InternalExpressionKind: InternalExpressionPreset] = [
             .pout: .defaultPout,
         ]
     }
     ```
  2. `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`：
     - `init` 新增带默认值参数：`internalPresets: [InternalExpressionKind: InternalExpressionPreset] = InternalExpressionPreset.defaults`、`poutDuration: TimeInterval = 2.0`。
     - 新增只读与热调方法：
       - `public var isPouting: Bool`
       - `public func updatePoutDuration(_ seconds: TimeInterval)`（有限值夹紧 `0.0...6.0`；若设为 `0` 立即清除当前 `poutOverlay`）
       - `public func updateInternalPreset(_ preset: InternalExpressionPreset)`（校验并夹紧权重到 `[0, 1]`）
     - **触发与提前退出规则**：
       - `handle(.assistantSpeechInterrupted(_))`：若 `poutDuration > 0`、`!isCueActive`、且当前状态不是 `.thinking` 且不是 `.speaking`，激活 `poutOverlay = PoutOverlay(startedAt: now, duration: poutDuration)` 并清空待触发 `scheduled` 反应。
       - 提前清除 `poutOverlay = nil` 的全部边界：
         - `.userSpeechEnded`（进入 `.thinking`）；
         - `.assistantSpeechStarted`（进入 `.speaking`）；
         - `.userSpeechStarted`（新话开始先清除旧残余 pout；若属 1a 打断，紧随其后的 `.assistantSpeechInterrupted(.userBargeIn)` 立即重新武装）；
         - `.assistantCue` 进入即时 `.reacting(cue)`；
         - 感知手势/表情真正进入 `.reacting`；
         - `resetToIdle` 与 `transitionToIdleWithLookAround`（仅在人脸丢失离开时）；
         - `pruneTransientLayers(at:)` 检测到 `evalTime - pout.startedAt + 1e-9 >= pout.duration`。
     - **`pose(at:)` 合成顺序**：
       - 位于 Step 3（状态层 + fadingLayers）之后、Step 4（口型层）之前；
       - 计算 `poutFactor = Self.envelope(elapsed: evalTime - pout.startedAt, duration: pout.duration, blendIn: ..., blendOut: ...)`；
       - 若 `poutFactor > 0`：先将冲突嘴部键（`mouthSmileLeft`, `mouthSmileRight`, `mouthFrownLeft`, `mouthFrownRight`, `jawOpen`, `mouthFunnel`）乘以 `(1 - poutFactor)`，再按 `max(weights[name] ?? 0, value * poutFactor)` 叠加 `poutPreset.weights`；
       - 严格保留 Step 5 眨眼与 S-6 `[0, 1]` 夹紧；严禁读取 `features.rawBlendShapes`（S-1）。

#### 5.8 `App/MiniMate` 接线、权限与调试面板
- **`App/MiniMate.xcodeproj/project.pbxproj`**：
  - 在 `202020202020202020200003 /* Debug */`（`L290` 后）与 `202020202020202020200004 /* Release */`（`L321` 后）两处同时添加：
    ```
    INFOPLIST_KEY_NSSpeechRecognitionUsageDescription = "用于在你未注视小瓜时离线识别「别说了」「停下」等停口令以立即停播，全程端侧处理不上传。";
    ```
- **`App/MiniMate/AppComposition.swift`**：
  - `makeConversationEngine` 新增 `bargeInParams: BargeInParams = BargeInParams()` 参数；`#if os(iOS)` 创建 `OnDeviceStopPhraseRecognizer(clock: clock)` 传入 `RealtimeTextConversationEngine`。
- **`App/MiniMate/Screens/AvatarScreen.swift`**：
  - `AvatarScene` 新增状态：
    - `private(set) var poutDurationSeconds: Double = 2.0`
    - `private(set) var poutMouthPucker: Float` / `poutCheekPuff: Float` / `poutBrowDown: Float` / `poutBrowInnerUp: Float`（初值来自 `InternalExpressionPreset.defaultPout.weights`）
    - `@ObservationIgnored private var lastForwardedLookingAtScreen: Bool?`
  - 感知接线：
    - `handleIncomingFeatures` 计算 `let looking = features.isFaceTracked && features.isLookingAtScreen`，仅在 `looking != lastForwardedLookingAtScreen` 时缓存并调用 `conversationEngine?.setUserLookingAtScreen(looking)`（零 60 Hz Task 洪峰）。
    - `startConversation()` 启动后，若 `perceptionTask != nil` 立即同步当前 `lastForwardedLookingAtScreen ?? (isFaceTracked && isLookingAtScreen)`；若感知未启动传 `nil`。
    - `stopPerception()` / `handleBackground()` 将 `lastForwardedLookingAtScreen = nil` 并同步 `conversationEngine?.setUserLookingAtScreen(nil)`。
  - 调参方法：
    - `updateBargeInParams(_ params: BargeInParams)` → 乐观更新 `conversationDiagnostics.bargeInParams` 并异步调用 `engine.updateBargeInParams(params)`。
    - `setPoutDuration(_ seconds: Double)` → 夹紧 `0...5 s`，调用 `ruleBasedStateMachine.updatePoutDuration(clamped)`（在 `init` 与 `configure(from:)` 同步初始值）。
    - `setPoutPresetTuning(mouthPucker:cheekPuff:browDown:browInnerUp:)` → 同步 `ruleBasedStateMachine.updateInternalPreset(...)`，若正在预览嘟嘴同步刷新 `debugWeights`。
    - `applyPoutPresetToDebugWeights()` 与 `triggerDebugPout()`（调用 `injectConversationEvent(.assistantSpeechInterrupted(.stopPhrase))`）。
- **`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`**：
  - `Self.metricKeys` 补入 `TurnMetrics.bargeInMetricKey`（放在 `answerMetricKey` 之后）。
  - 新增 `Section("打断与停口令（US4 / SC-006）")`：
    - 展示：注视状态（含 1 s 宽限）、当前剩余待播估算、端侧停口令状态（休眠/监听中/无权限降级/离线模型不可用降级）、最近识别文本、最近命中停口令；
    - 滑杆 1：`最小剩余播放时长`（`0.0...5.0 s`，默认 `2.00 s`）→ `scene.updateBargeInParams(...)`；
    - 滑杆 2：`被打断嘟嘴时长`（`0.0...5.0 s`，默认 `2.00 s`）→ `scene.setPoutDuration(...)`；
    - 快捷按钮：`模拟被打断嘟嘴`（调用 `scene.triggerDebugPout()`）。
  - `最近对话轮次` 详情行新增 `M_bargein` 与 `打断来源`（若有）。
- **`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`**：
  - 在 `Section("表情幅值微调（实时生效）")` 末尾增加 4 个嘟嘴权重滑杆（`mouthPucker`、`cheekPuff`、`browDown`、`browInnerUp`）与「预览嘟嘴」按钮；「重置微调为当前默认值」一并复位嘟嘴权重。

---

### 6. 原子化施工步骤（自底向上，严格遵守宪章 V Test-First）

- **Step 1：`MMCore` 扩展打断原因与事件模型（先测试后实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMCoreTests/MMCoreTests.swift` → `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift`
  - 改动要点：先在 `MMCoreTests` 补写 `BargeInReason` 与 `ConversationEvent.assistantSpeechInterrupted` 用例并确认编译失败，再实现 `MMCore` 类型。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMCoreTests`

- **Step 2：`MMAudio` 底层设施与纯逻辑（T042 先写测试 → T044 实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/BargeInDetectorTests.swift`（先建）→ `Packages/MiniMateKit/Sources/MMAudio/{AudioIO.swift,VoiceActivityGate.swift,SpeechDetectorGate.swift,BargeInDetector.swift,StopPhraseRecognizer.swift}`
  - 改动要点：
    1. 先写全量纯逻辑测试（`BargeInDetector` B-1/B-2/B-3、`BargeInGazeTracker` 宽限与 `nil` 回退、`StopPhraseMatcher` 12 词与标点空白规范化、`PlaybackLaneTracker` 精确剩余时长、`FakeAudioIO` 剩余时长、`VoiceGate.forceOpen()`）并确认红灯；
    2. 按 §5.2–§5.4 实现 `AudioIO`、`VoiceActivityGate`、`SpeechDetectorGate`、`BargeInDetector`、`StopPhraseRecognizer`（含 `#if os(iOS) OnDeviceStopPhraseRecognizer`）。
  - 最小验证命令：
    - `cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMAudioTests`
    - `cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`（验证 `#if os(iOS)` 分支含 `OnDeviceStopPhraseRecognizer` 与 `AVAudioEngineIO` 严格并发编译通过）

- **Step 3：`MMEmotion` 内部嘟嘴预设与状态机叠加层（先测试后实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` → `Packages/MiniMateKit/Sources/MMEmotion/{InternalExpressionPreset.swift,RuleBasedEmotionStateMachine.swift}`
  - 改动要点：
    1. 先在 `ConversationTransitionTests` 补充 1a 嘟嘴叠加+提前退出、1b 满时长回退、冲突嘴型衰减、`poutDuration` 热调与 0 禁用、Cue 保护用例；
    2. 实现 `InternalExpressionPreset.swift` 与 `RuleBasedEmotionStateMachine.swift`（同时在 `handle(_ event:)` 处理 `.assistantSpeechInterrupted`）。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMEmotionTests`

- **Step 4：`MMConversation` 双轨打断与剩余时长保护（T043 先写测试 → T045 实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` → `Packages/MiniMateKit/Sources/MMConversation/{SentenceSplitter.swift,ConversationEngine.swift,RealtimeTextConversationEngine.swift}`
  - 改动要点：
    1. 先在 `RealtimeTextEngineTests` 按 §7.1 补齐 T043 全部测试（含 B-4 调用序 spy、TTS-5、1a 续传、1b 停播不续轮与尾音抑制、剩余时长 `< 2 s` 保护、`responseDone` 前允许打断、端侧识别器降级、1b 期间 PV-1 零上传、`M_bargein` 精确记录），并将 `L1401` 既有抢占用例刺激时长升级为长音频 + `≥ 250 ms` 人声；
    2. 按 §5.5–§5.6 实现 `SentenceSplitter`、`ConversationEngine` 与 `RealtimeTextConversationEngine`。
  - 最小验证命令：`cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMConversationTests`

- **Step 5：`App/MiniMate` 权限、组合根、感知接线与调试面板**
  - 改动文件：`App/MiniMate.xcodeproj/project.pbxproj`、`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：按 §5.8 写入 `INFOPLIST_KEY_NSSpeechRecognitionUsageDescription`（Debug + Release）、组合根注入 `OnDeviceStopPhraseRecognizer`、边沿转发 `isLookingAtScreen`、接入最小剩余时长/嘟嘴时长/嘟嘴权重调参与状态显示、补全 `M_bargein` 指标展示。
  - 最小验证命令：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`

- **Step 6：同步规格/契约文档与全量门禁复核**
  - 改动文件：§8 列出需随代码同步的 5 份 `specs/` 文档（不勾选 `tasks.md`）。
  - 最小验证命令：执行 §7.2 全部门禁命令。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言，严禁使用真实 `Task.sleep` 赌时序）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMCoreTests/MMCoreTests.swift` | 正例 | `BargeInReason` 与 `ConversationEvent.assistantSpeechInterrupted` | `.assistantSpeechInterrupted(.userBargeIn) != .assistantSpeechInterrupted(.stopPhrase)` 且 `!= .assistantSpeechEnded`；`BargeInReason.allCases == [.userBargeIn, .stopPhrase]` |
| `MMAudioTests/BargeInDetectorTests.swift` | 正例（B-1/B-2） | 播放期 `playback` 阈值连续人声判定 | `isPlaying == false` 时喂 500 ms 强人声返回 `.none`；`isPlaying == true` 时 `-35 dBFS`（< `-32 dBFS` 播放门槛）喂 500 ms 返回 `.none`；`-28 dBFS` 440 Hz 喂 240 ms（12×20 ms）返回 `.none`，第 13 块（260 ms ≥ 250 ms）精确返回 `.triggered(source: .localVoice)` |
| `MMAudioTests/BargeInDetectorTests.swift` | 正例（B-3） | 本地检测与服务端 `speechStarted` 先到者触发、仅触发一次 | 服务端先到返回 `.triggered(source: .serverEvent)`，随后喂 300 ms 强人声返回 `.none`；反之本地先触发后，再调 `processServerSpeechStarted(isPlaying: true)` 返回 `.none`；`reset()` 或 `isPlaying == false` 后可再次触发 |
| `MMAudioTests/BargeInDetectorTests.swift` | 边界 | 中途静音/DC/高频噪声打断连续累计 | 累计 200 ms 人声后插入 1 块 20 ms 静音或高频交替噪声，`accumulatedSpeechDuration == 0`，再喂 240 ms 仍为 `.none`，满 260 ms 才触发 |
| `MMAudioTests/BargeInDetectorTests.swift` | 边界 | `BargeInGazeTracker` `1.0 s` 宽限与 `nil` 回退 | 初始 `nil`（`fallbackWhenUnavailable == true`）返回 `true`；`true`→`false` 于 `t = 10.0`：`t = 10.99` 为 `true`、`t = 11.00` 为 `true`、`t = 11.01` 为 `false`；再次 `true` 立即恢复 `true`；`nil` 重置回退语义 |
| `MMAudioTests/BargeInDetectorTests.swift` | 正例/边界 | `StopPhraseMatcher` 12 停口令与标点空白规范化 | 12 个默认词全命中；`"好了，好了！"` 命中 `"好了好了"`、`"停 一下"` 命中 `"停一下"`、`"先别说啦"` 命中 `"先别说"`；空串/纯标点/无关句（`"今天天气不错"`）返回 `nil` |
| `MMAudioTests/BargeInDetectorTests.swift` | 正例/边界 | `PlaybackLaneTracker` 精确剩余时长与 `VoiceGate.forceOpen()` | 依次入队 `0.8 s` + `1.2 s` 于 `t = 0`：`t = 0` 余 `2.0 s`，`t = 0.5` 余 `1.5 s`，`t = 0.8` 块 0 完成余 `1.2 s`，`t = 1.5` 余 `0.5 s`，`flushInterruptible()` 后余 `0.0 s`；`EnergyVoiceGate` 与 `SpeechDetectorGate` `forceOpen()` 后静音 780 ms 返回 `.forward`，第 800 ms 返回 `.close` |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例（1a + B-4 + E-2） | 注视中 + 剩余 ≥ 2.0 s 声学插话全链路 | 顺序记录 spy 严格验证调用序：`audioIO.flush` < `tts.cancelAll` < `session.cancelResponse` < `session.clearInputBuffer`；事件序严格验证新轮 `.userSpeechStarted` < 旧轮 `.assistantSpeechEnded` < `.assistantSpeechInterrupted(.userBargeIn)`；`preRoll` 在 `clearInputBuffer` 之后上传（`sentChunkCount > sentChunkCountAtLastClear`）；`M_bargein` 已写入 `TurnMetrics` 与 `LatencyRecorder` 且 `>= 0` |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例（TTS-5） | 被打断后旧 turn 预取/流式 TTS 块严禁再入队 | 注入带延迟的 `FakeTTSProvider` 多句回复，1a/1b 完成后推进时钟并产出迟到 textDelta/TTS 块，断言 `audioIO.enqueuedItems` 中属于 `oldTurnID` 的数量与打断完成瞬间严格相等 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 边界（剩余时长保护） | `responseDone` 后剩余 `< 2.0 s` 一律不打断；`responseDone` 未到达始终允许打断 | 构造 `responseDone` 后剩余 `1.5 s` 音频：喂 400 ms 强人声（1a）、发服务端 `.speechStarted`、触发 1b 停口令均不触发打断（`audioIO.flushCount == 0`、`userSpeechStarted` 未增、1b 未启动）；另测 `responseDone` 未到时即使已入队仅 `0.5 s` 仍允许 1a 打断 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例（1b 停口令 + PV-1 + 尾音抑制） | 未注视超过 `1.0 s` 宽限后激活 1b，命中 `"别说了"` 静默停播 | 1) 注视关闭 `1.1 s` 后喂强人声 400 ms 不触发 1a 且 `session.sentChunkCount` 增加为 `0`（PV-1）；`FakeStopPhraseRecognizer.startListeningCount == 1` 且收到音频块；2) 注入 partial `"别说了"` 后立即执行 B-4（`flush -> cancelAll -> cancelResponse -> clearInputBuffer`），发出 `.assistantSpeechEnded` 与 `.assistantSpeechInterrupted(.stopPhrase)`，**不发 `.userSpeechStarted`**、`finishUserTurnCount` 不增加、`M_bargein` 已记录且 `stopListeningCount >= 1`；3) 停播后 `0.3 s` 内继续喂强人声尾音仍被抑制（不开启新轮），推进时钟 `> 0.8 s` 后正常开口可开启下一轮 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 异常反例（静默降级） | 1b 无权限 / 离线模型不可用时静默降级仅 1a 生效 | `FakeStopPhraseRecognizer` 返回 `.permissionDenied` 或 `.unavailable(reason:)` 时 `engine.start` 不抛错、诊断快照准确暴露降级状态；未注视播放期不崩且不误触发 1a；恢复注视后 1a 打断正常生效 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 兼容回归 | 非打断退场不误发 `.assistantSpeechInterrupted` & 既有用例全绿 | 正常播完、`stop()`、网络断线、手动 `interrupt()`、抢占 `.thinking` 均不得发出 `.assistantSpeechInterrupted`；既有 `supersedingTurnFollowsE2OrderAndDoesNotKillNewTurn`（更新长音频 + 260 ms 播放期刺激后）及全部既有引擎测试全过 |
| `MMEmotionTests/ConversationTransitionTests.swift` | 正例（1a/1b 嘟嘴） | 1a 叠加于 `Listening` 且进 `Thinking`/`Speaking` 提前退出；1b 满 `2.0 s` 自然回退 | 1) 1a：`.speaking(.happy)` → `.userSpeechStarted` → `.assistantSpeechEnded` → `.assistantSpeechInterrupted(.userBargeIn)`：`state.kind == .listening`，`+0.3 s` 时 `mouthPucker >= 0.80`、`cheekPuff >= 0.30` 且残余 `mouthSmileLeft < 0.05`；`+0.6 s` 收到 `.userSpeechEnded` 进入 `.thinking` 立即 `mouthPucker == 0`、`cheekPuff == 0`；同理验证 `+0.6 s` 直接进 `.speaking` 时 `mouthPucker == 0`；2) 1b：`.speaking(.happy)` → `.assistantSpeechEnded` → `.assistantSpeechInterrupted(.stopPhrase)`：`state.kind == .attending`（无人脸时 `.idle`），`+0.5 s` 时 `isPouting == true` 且 `mouthPucker >= 0.80`，`+2.05 s` 时 `isPouting == false` 且 `mouthPucker == 0` |
| `MMEmotionTests/ConversationTransitionTests.swift` | 边界/兼容 | `poutDuration == 0` 禁用、热调参、heldCue 保护与 S-1/S-6 不变式 | `updatePoutDuration(0)` 后 `.assistantSpeechInterrupted` 不激活嘟嘴；`updateInternalPreset` 立即反映到 `pose` 且越界权重夹紧 `[0, 1]`；`heldCue` 活跃期间 `.assistantSpeechInterrupted` 不覆盖 Cue；既有 `NoMirroringTests` 仍断言纯感知全程 `mouthPucker == 0`、`cheekPuff == 0` |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（纯逻辑）
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MMCoreTests|MMAudioTests|MMEmotionTests|MMConversationTests"

# 2. 全量 macOS 纯逻辑单测（预期 > 304 项全部通过，0 跳过）
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox

# 3. iOS 条件编译校验（重点验证 OnDeviceStopPhraseRecognizer 与 AVAudioEngineIO）
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. iOS App 模拟器全工程编译（验证 Info.plist 键值生成、组合根与 SwiftUI 调试面板）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 隐私/红线与仓库状态检查（无新增 Info.plist 冲突文件、无密钥泄漏、未触碰禁改目录）
git grep -n "INFOPLIST_KEY_NSSpeechRecognitionUsageDescription" App/MiniMate.xcodeproj/project.pbxproj
git status
```

---

### 8. 项目附加产出要求

1. **实施阶段随代码同步更新的规格与契约文档**（纳入 `task-review-loop` 一起复审）：
   - `specs/003-m2-voice-conversation/spec.md`：更新 US4（FR-014 与验收场景）纳入最小剩余时长保护（默认 2 s）、注视 1a 插话与未注视 1b 端侧停口令静默停播（命中后 `< 300 ms` 停播）、以及被打断内部嘟嘴反馈。
   - `specs/003-m2-voice-conversation/contracts/audio-gating.md`：补充 `AudioIO.remainingInterruptiblePlaybackDuration`、`VoiceActivityGate.forceOpen()`、`BargeInDetector` / `BargeInGazeTracker` / `StopPhraseRecognizer` 契约与 B-1–B-6 条款。
   - `specs/003-m2-voice-conversation/contracts/conversation-engine.md`：补充 `setUserLookingAtScreen(_:)`、`BargeInReason`、`ConversationEvent.assistantSpeechInterrupted(_:)` 及 1a（E-2）与 1b 静默停播事件序。
   - `specs/003-m2-voice-conversation/quickstart.md`：扩展第五节第 1 步，增加 1a 注视插话（10 次 `M_bargein p50 < 300 ms`）、1b 未注视喊停（停播 `< 300 ms` 且不触发新云端回复）、尾声 `< 2 s` 不打断保护、以及嘟嘴表情与调试滑杆验证步骤。
   - `specs/002-m1-presence/contracts/emotion-state-machine.md`：在状态转换表与姿态合成顺序中补充 `assistantSpeechInterrupted` 驱动内部 `pout` 叠加层及提前结束规则。
2. **用户真机验收并明确确认收口后再执行的台账与清单落盘**（实施/复审阶段严禁提前勾选或提交）：
   - `specs/003-m2-voice-conversation/tasks.md`：将用户已验收的 `T038` 与本次交付的 `T042`–`T045` 标为 `[x]`；待用户真机跑完 `T046` 并确认 SC-006 后再勾选 `T046` 并回填 `specs/003-m2-voice-conversation/research.md`。
   - `docs/CODEBASE_MAP.md`：同步 `MMCore`（`BargeInReason`/`assistantSpeechInterrupted`）、`MMAudio`（`BargeInDetector`/`BargeInGazeTracker`/`StopPhraseRecognizer`/`OnDeviceStopPhraseRecognizer`/`remainingInterruptiblePlaybackDuration`）、`MMEmotion`（`InternalExpressionPreset` 内部 `pout`）与 `App`（`ConversationDebugPanel` / `AvatarDebugPanel` 调参项）的新增边界。
   - `docs/HANDOFF_LEDGER.md`：清理已验收的 `T038` 遗留条目，新增本轮 Phase 6 契约变更摘要与 `SFSpeechRecognizer` / `GENERATE_INFOPLIST_FILE` 陷阱记录。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、调试面板文案与排版微调、注释与格式调整（不改变对外契约、默认值与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件；
  3. 需要改写 §4.1 未明确授权的既有测试预期断言；
  4. 需要放宽隐私（PV-1/PV-2/纯端侧识别）、只读或禁读红线；
  5. 实测发现新的系统框架（如 iOS 27 `SFSpeechRecognizer` 离线行为）或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->


---

## 复审闭环记录（Task Review Loop）

- **执行通道**：
  - 设计（`task-handoff`）：独立单节点 `designer`（`gemini-4-neon-xhigh` / `Gemini 4 Neon (XHigh)`），用户授权免审直接按推荐项 `1A / 2A / 3A` 定稿锁版。
  - 实现（`task-implement`）：隔离单节点 `implementer`（`gemini-4-neon-medium` / `Gemini 4 Neon (Medium)`，`workspace="inherit"`）。
  - 独立只读复审（`task-review-loop`）：隔离单节点 `reviewer`（`gemini-4-neon-high` / `Gemini 4 Neon (High)`，`workspace="inherit"`）。
- **闭环结果**：**2 轮一致通过**（Round 2 阻断项 = 0，非阻断建议 = 0；每轮均核验只读指纹 `T_CUR` 字节级零修改）。
- **Round 1（`T_CUR = 5dc2e216...`）发现 3 项阻断 + 2 项非阻断，全部根因修复**：
  1. **[阻断 #1 · 交错格式导致真机 1b 零音频喂入]** 审查员实测 `SFSpeechAudioBufferRecognitionRequest().nativeAudioFormat` 为 `16 kHz / 1 ch / Int16 / interleaved=true`，导致 `SpeechDetectorGate.makePCMBuffer` 返回 `nil` → 已在 `SpeechDetectorGate.swift:193-218` 增加 `!preferred.isInterleaved` 校验与非交错转换，并在 `BargeInDetectorTests.swift:322-366` 补充 Int16/Float32 交错格式转换确定性测试。
  2. **[阻断 #2 · 1b 瞬态错误/`isFinal`/`code == 301` 永久失明]** `RealtimeTextConversationEngine` 未同步底层 `.idle` 退回，且 `StopPhraseRecognizer` 同代际 `code == 301` 残留僵尸 `.listening` → 已在 `StopPhraseRecognizer.swift:469-496` 统一清理同代际取消/瞬态错误并退回 `.idle` + 退避，`RealtimeTextConversationEngine.swift:835-841` 同步 `isStopPhraseListening`，并在 `RealtimeTextEngineTests.swift:2390-2454` 补充 1b 退回 `.idle` 自愈回归测试。
  3. **[阻断 #3 · Actor 重入竞态泄漏]** `startStopPhraseWindow()` 挂起期触发 `stop()` / `setMuted(true)` / `paused` / 播完会导致底层识别器泄漏运行 → 已在 `RealtimeTextConversationEngine.swift` 引入 `stopPhraseWindowGeneration` 与 `isStopPhraseWindowStarting` 并在跨 `await` 恢复后复检守卫，在 `RealtimeTextEngineTests.swift:2456-2569` 补充挂起期 `setMuted`/`stop` 零泄漏回归测试。
  4. **[非阻断 #1/#2 顺带采纳]** `interruptActiveTurn` 清零剩余时长诊断字段；`AvatarScene.init` 对称调用 `syncPoutSettingsToStateMachine()`。
- **Round 2（`T_CUR = dd77e1a8...`）终检实测**：
  - `Packages/MiniMateKit` 全量 `swift test`：**324/324 tests（38 suites）全通过**（0 失败、0 跳过；较基线 304/37 净增 20 项测试 / 1 suite）；
  - `MMAudio` iOS 编译：`** BUILD SUCCEEDED **`（且审查员独立用 `iPhoneOS27.0.sdk` `swiftc -swift-version 6 -strict-concurrency=complete -typecheck` 验证通过）；
  - `App/MiniMate` iOS Simulator 编译：`** BUILD SUCCEEDED **`；
  - `INFOPLIST_KEY_NSSpeechRecognitionUsageDescription` 已写入 `App/MiniMate.xcodeproj/project.pbxproj` Debug（L291）与 Release（L323），无孤立 `Info.plist`，无密钥泄漏。


### 真机反馈返工复审闭环（v2：1a 纯停口令拦截 + 1b 远场召回优化 + `TagParser` 畸形标签容错）

- **执行通道**：
  - 返工实现（`task-implement`）：隔离单节点 `implementer-v2`（`gemini-4-neon-medium` / `Gemini 4 Neon (Medium)`，`workspace="inherit"`）。
  - 独立只读复审（`task-review-loop`）：隔离单节点 `reviewer-v2`（`gemini-4-neon-high` / `Gemini 4 Neon (High)`，`workspace="inherit"`）。
- **闭环结果**：**2 轮一致通过**（Round 2 阻断项 = 0，非阻断建议 = 0；每轮均核验只读指纹 `T_CUR` 字节级零修改）。
- **Round 1（`T_CUR = 417a9a86...`）发现 2 项阻断 + 4 项非阻断，全部根因修复**：
  1. **[阻断 #1 · 1a 纯停口令拦截漏清 `TurnRuntime.playbackTask`]** `interceptPureStopPhraseAfterBargeIn1aIfNeeded()` 未调用 `cancelRuntimeAndPlayback(turnID:)` 导致 `SentenceQueue` + `CheckedContinuation` 强引用环泄漏，且 `await` 后未复核停机状态 → 已补齐 `await cancelRuntimeAndPlayback(turnID:)` 与 `guard isStarted, !isStopping` 并增加 `activePlaybackTaskCount() == 0` 回归断言。
  2. **[阻断 #2 · `postBargeIn1a` 启动失败/降级或中途退回 `.idle` 残留 `bargeIn1aListeningTurnID`]** 会误读上一轮过期或前半句残缺转写误杀正常提问 → 已改为仅成功进入 `.listening` 后置位、全失败出口与中途退回 `.idle` 且继续人声时清零，并补齐 2 项反例回归测试。
  3. **[非阻断 #1–#4 顺带采纳]** `OnDeviceStopPhraseRecognizer` 防空 `formattedString` 冲空已识别文本；`RuleBasedEmotionStateMachine` 恢复 `storedCue` 清 `poutOverlay`；`BargeInDetector.swift:28` 注释同步为 18 条；`finishTextPipeline` 同步 `parser.finish()` 尾残 `tagWarnings` 并补 `<act>>` / 超长畸形单测。
- **Round 2（`T_CUR = 61ca8ead...`）终检实测**：
  - `Packages/MiniMateKit` 全量 `swift test`：**334/334 tests passed（38 suites）**（0 失败、0 跳过；较 304/37 基线净增 30 项测试 / 1 suite）；
  - `MMAudio` iOS 编译：`** BUILD SUCCEEDED **`；
  - `App/MiniMate` iOS Simulator 编译：`** BUILD SUCCEEDED **`。
