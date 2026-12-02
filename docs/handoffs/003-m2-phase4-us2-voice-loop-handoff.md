# 003-m2-voice-conversation Phase 4（US2 - 免唤醒对话闭环，T026–T038）执行单

- **状态**：已完成（已验收收口，T026–T037 Done；T038 完整指标矩阵待择机补填）
- **Git 基线**：`main` @ `19e1f9e`（工作区干净）
- **关键基线**：Swift 6.4（`swift-tools-version: 6.2`，严格并发 `complete`，`.iOS(.v26)` / `.macOS(.v26)`）；iOS 27.0 SDK；立项前纯逻辑单测基线 **227/227（32 suites）**；M2a 选型已定为跨厂商方案 B（阿里百炼 `qwen3.8-omni-flash-realtime` 只出文字 + 火山豆包 `doubao-seed-tts-3.0` 情感 TTS）；注：后续实测 macOS/iOS 26–27 `Speech.framework` 不支持纯 `SpeechDetector`-only worker（调用 `prepareToAnalyze` 触发 `SIGTRAP`），`SpeechDetectorGate` 已安全阻断并回退 `EnergyVoiceGate`
- **拍板决议摘要**：用户已拍板按推荐方案整包实施 Phase 4（T026–T037 代码与调试面板先行落地，真机矩阵 T038 待补测后再勾选收口）

> **红线声明**
> - **开发 / Debug 隐私红线**：严禁读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；严禁读取或提交 `Assets/voice-samples/`；API Key 仅存 Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志、错误文本或测试夹具。
> - **架构红线（宪章 I/II/IV/VII）**：业务层只依赖 `ConversationEngine` / `AudioIO` / `VoiceActivityGate` 协议，不感知厂商；对话只输出 `ConversationEvent` 给情绪状态机，严禁绕过状态机驱动渲染；本地人声闸门未处于 `.open` 时严禁向云端发送音频（PV-1）；收音状态须对用户可见。
> - **只读保护**：`docs/handoffs/` 历史执行单只读；`Assets/avatar/` 原始参考素材禁改；不引入任何第三方依赖。
> - **收口纪律**：设计阶段仅写入本执行单；实施阶段未经用户明确确认验收，不得勾选 `specs/003-m2-voice-conversation/tasks.md`、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：完成 `specs/003-m2-voice-conversation/tasks.md` **Phase 4（US2 - 免唤醒对话闭环，T026–T038）**，在 `MiniMateKit` 与 iOS App 中打通「麦克风采集（系统 AEC 语音处理）→ 400 ms 预缓冲 + 本地人声闸门（`EnergyVoiceGate` + `SpeechDetectorGate`）→ 实时会话（只出文字 + 断线指数退避重连）→ 标签解析/流式分句 → 按句串行 + 1 句预取情感 TTS → 同 `AVAudioEngine` 播放 → `ConversationEvent` 驱动状态机 + `TurnMetrics` / `ConversationDebugPanel`」完整闭环，为真机 T038 验收（SC-003 / SC-004 / SC-008 / V8）做好就绪交付。
- **选择理由**：主会话已定题锁定 `003-m2-voice-conversation` Phase 4（当前唯一主线里程碑，解锁 003 US3–US6、004 M3 与 005 MVP 的关键路径）。**前置依赖已逐项核验通过**：001（28/28，含 V3 `SpeechDetector` 可用）、002（52/52，含 `RuleBasedEmotionStateMachine` 与 `FeedbackLatencyTracker`）、003 Phase 1–3（25/62，含 `MMCore` 契约、`PCMConverter`、`TagParser`、`SentenceSplitter`、`Persona`、`BailianRealtimeSession`、`DoubaoTTSProvider`、`ProviderRegistry` 与 `project.pbxproj` 已链接 `MMAudio`/`MMConversation` 及麦克风权限声明）全部就绪，无阻断冲突。
- **摸底关键发现与最核心技术风险**：
  1. **既有实时会话是一次性对象（不可复用重连）**：实读 `BailianRealtimeSession.swift:426-429` 与 `FakeRealtimeTextSession.swift:424-431` 确认，断线或 `close()` 后 `outputContinuation` 永久结束且禁止再次 `connect()`；同时 `BailianRealtimeSession` 握手尚无内部超时（`HANDOFF_LEDGER.md:10`）。因此引擎**必须**通过 `sessionFactory: @Sendable () throws -> any RealtimeTextSession` 在每次建连/重连创建全新会话，并在引擎侧加 `connect` 握手超时保护（超时立即取消并 `close()`）。
  2. **iOS 26 `SpeechDetector` 为异步 `SpeechAnalyzer` 模型，与同步 `VoiceActivityGate` 存在桥接落差**：实测 SDK `.swiftinterface` 确认 `SpeechDetector` 仅能挂载在 `actor SpeechAnalyzer` 内异步产出 `results`，且 `DetectionOptions(sensitivityLevel:)` 创建后不可变，不支持动态 +6 dB 阈值。因此 `SpeechDetectorGate` 需采用「后台异步分析 + 锁保护最新人声快照 + 与 `EnergyVoiceGate` 共享纯逻辑 `VoiceGateStateMachine` + `raised`/`playback` 档位叠加 +6 dB 能量门槛 + 异常自动降级到 `EnergyVoiceGate`」设计。
  3. **iOS 27 SDK 废弃 API 与外放回声（V8）**：实测 iOS 27 SDK 头文件发现 `AVAudioSession.CategoryOptions.allowBluetooth` 已废弃（须用 `.allowBluetoothHFP`），且 `AVAudioApplication.requestRecordPermission()` 替代了旧权限 API；外放 AEC（V8）是 US2 最大真机风险，因此 `AVAudioEngineIO` 须用双 `AVAudioPlayerNode`（支持 `AF-2` 不可打断通道）经同一 `playbackMixerNode` 接入 `mainMixerNode`（兼顾 AEC 参考信号、`outputLevel` ≥ 30 Hz 与动态播放增益），并在 `ConversationDebugPanel` 提供实时音量增益、`baseThresholdDB`、`playbackBoostDB` 与闸门模式切换以便 T038 免重编译现场调参。

### 2. 待用户拍板的决策清单

1. **实施粒度（Phase 4 整包 vs 拆两段）**
   - **1A（推荐）**：整包实施 Phase 4 全部代码改动（T026–T037，含 `MMAudio`、`MMConversation`、`App` 接线与 `ConversationDebugPanel`），通过全部单测、iOS 编译与独立复审后即可直接部署真机执行 T038。理由：引擎诊断快照与 `ConversationDebugPanel` / `AvatarScreen` 强耦合，整包交付避免两单之间的接口返工。
   - **1B**：拆为两段：本单仅实施 `Packages/MiniMateKit` 层（T026–T035），验收后再另起一单接 `App/MiniMate`（T036–T037）与真机 T038。*差量：若选 1B，需删除下篇 §4.1 中 `App/MiniMate/*` 4 项、§5.9–§5.11、§6 Step 7–8 与 §7.2 真机验收节，并相应删减 §8 中的 App 侧地图同步项。*

2. **运行时默认人声闸门（`EnergyVoiceGate` vs `SpeechDetectorGate`）**
   - **2A（推荐）**：`EnergyVoiceGate`（T030）与 `SpeechDetectorGate`（T032）**同时实现**；App 运行时**默认启用 `EnergyVoiceGate`**，并在 `ConversationDebugPanel` 提供一键切换 `Energy / SpeechDetector`（实时生效）以便真机执行 V3 误开率与延迟对比。理由：001 仅确认 `SpeechDetector` 可构造，其端侧触发延迟与外放回声表现尚未实测（V3），默认走确定性零延迟的能量+过零率闸门可确保 T038 先稳拿 SC-003 / SC-004 / SC-008 基线，再无缝做 V3 A/B。
   - **2B**：两者同时实现，但 App 运行时默认启用 `SpeechDetectorGate`（失败自动回退 `EnergyVoiceGate`），调试面板保留切回 `EnergyVoiceGate` 开关。*差量：若选 2B，需将下篇 §5.9 `AppComposition.defaultVoiceGateKind` 默认值由 `.energy` 改为 `.speechDetector`，并同步调整 §6 Step 7 默认配置说明。*

3. **进入 `AvatarScreen` 时的对话引擎启动策略**
   - **3A（推荐）**：当 `SettingsView` 中 `realtimeBrain` 与 `emotionalTTS` 均已配置有效 Active Profile（且非 `-freezeIdle` 调试启动参数）时，进入 `AvatarScreen` 自动请求麦克风权限并启动免唤醒对话引擎；未配置或拒绝权限时静默降级回 M1 待机态（不阻塞渲染与感知）。主屏顶部叠加轻量化只读状态胶囊（展示连接态与收音闸门态，落实宪章 VII “收音状态始终可见”），手动启停放进 `ConversationDebugPanel`，一键静音按钮与静音姿态留待 Phase 7（US5）。
   - **3B**：进入 `AvatarScreen` 不自动启动对话引擎，仅在 `ConversationDebugPanel` 中手动点击“启动对话”后连接并收音。*差量：若选 3B，需修改下篇 §5.10 `AvatarScreen.task` 与 `handleForeground()` 不再自动调用 `startConversation()`，改为仅由 `ConversationDebugPanel` 按钮触发（与 US2“免唤醒直接开口”验收场景有差异，仅适合保守调试）。*

---

## 下篇：面向实施方的零歧义施工图

> 本篇已按全部推荐项（**1A + 2A + 3A**）展开为无条件分支终态；请严格按此自底向上施工。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `Package.swift` | `Packages/MiniMateKit/Package.swift:23-54` | `MMAudio` 依赖 `MMCore`；`MMConversation` 依赖 `MMCore`/`MMAudio`/`MMSecurity`；系统框架 `AVFoundation`/`Speech` 可直接 `import`，无需改动 `Package.swift` |
| `MMCore.Clock` / `SystemClock` | `Packages/MiniMateKit/Sources/MMCore/MMCore.swift:4-18` | 所有时间/休眠注入必须显式写 `any MMCore.Clock`（禁写裸 `any Clock`） |
| `ConversationEvent` | `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift:2-24` | 已完整包含 `.userSpeechStarted` / `.userSpeechEnded` / `.userTranscript` / `.userEmotion` / `.assistantEmotion` / `.assistantAction` / `.assistantText` / `.assistantSpeechStarted` / `.assistantSpeechEnded` / `.assistantAudioLevel` / `.assistantCommand` / `.connectionStateChanged` / `.gateStateChanged`，**无需新增 case** |
| `ConnectionState` | `Packages/MiniMateKit/Sources/MMCore/ConnectionState.swift:2-7` | `.connecting` / `.connected` / `.reconnecting(attempt: Int)` / `.lost` |
| `GateThreshold` / `GateState` | `Packages/MiniMateKit/Sources/MMCore/GateState.swift:2-28` | `.normal` / `.raised` / `.playback`；`.muted` / `.paused` / `.closed(threshold:)` / `.open(threshold:)`；含 `isUploading`、`threshold`；本任务在此同文件追加 `GazeGateDecision` |
| `LatencyRecorder` | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:4-80` | 统一采集指标、计算 nearest-rank p50/p90 与导出 CSV；禁止重复造百分位统计 |
| `AudioChunk` / `AudioFormatDescription` / `AudioTimeMark` | `Packages/MiniMateKit/Sources/MMAudio/AudioChunk.swift:4-94` | PCM Int16 单声道数据单元，含 `duration`、`byteCount`、`pcmData`、`hostTime`、`marks` |
| `PCMConverter` | `Packages/MiniMateKit/Sources/MMAudio/PCMConverter.swift:13-259` | 流式重采样器（`convert(_: AudioChunk)` / `convert(_: AVAudioPCMBuffer, hostTime:)` / `flush()` / `reset()`）；复用其完成非 24 kHz 播放块重采样或 `SpeechDetector` 输入格式转换 |
| `RealtimeTextSession` / `RealtimeOutput` / `RealtimeError` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift:5-36` | 实时语音转纯文字会话协议；`send` 未连接抛 `.notConnected` |
| `BailianRealtimeSession` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:425-582` | **不可重连的一次性会话**（重连须新建实例）；`send` 内部已自动重采样至 16 kHz 并按 100 ms 分包；`connect` 无内置握手超时 |
| `FakeRealtimeTextSession` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift:307-509` | 离线假会话（`sentChunkCount` / `cancelCount` / `clearCount`），同样为一次性 `outputContinuation` |
| `TTSProvider` / `TTSError` | `Packages/MiniMateKit/Sources/MMConversation/TTS/TTSProvider.swift:6-19` | `synthesize(_:emotion:)`、`outputFormat`、`cancelAll()` |
| `DoubaoTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift:1425-1530` | 24 kHz mono PCM 长会话，内置 `DoubaoTTSEnqueueSerializer` FIFO 串行提交与 `cancelAll()` 清理 |
| `FakeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/TTS/FakeTTSProvider.swift:7-227` | 线程安全测试用 TTS（支持 `chunkDelay`、`clock`、`failureRule`、`recordedRequests`、`cancelCount`） |
| `TagParser` | `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift:5-206` | `feed(_:)` / `finish()` / `reset()`，产出 `TaggedSegment` 与 `warnings` |
| `SentenceSplitter` | `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:5-288` | `init(turnID:)` / `feed(_:)` / `finish()`，产出 `Sentence` 与 `trailingActions` |
| `Persona` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:93-159` | `Persona.loadBundled()` 与 `makeInstructions(extraInstructions:includeCommandInstructions:)` |
| `ProviderRegistry` | `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift:19-127` | `makeDefault()` 已注册 `mock-realtime` / `bailian-realtime` / `mock-tts` / `doubao-tts`；`makeRealtimeSession` / `makeTTSProvider` 动态创建驱动 |
| `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift:5-65` | `redact(_:secrets:)` 与 `sanitizedErrorMessage(_:secrets:)`；所有对外错误/日志必须经过它脱敏（E-5） |
| `RuleBasedEmotionStateMachine` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:190-422` | 处理完整 `ConversationEvent`；注意 `.userSpeechEnded` 进入 `.thinking` 后须收到 `.assistantSpeechStarted` + `.assistantSpeechEnded`（或新一轮 `.userSpeechStarted`）才能退出 `.thinking` |
| `FeedbackLatencyTracker` | `Packages/MiniMateKit/Sources/MMEmotion/FeedbackLatencyTracker.swift:5-67` | 测量 `.userSpeechEnded` → `.thinking` 的 `M_feedback` |
| `AppComposition` | `App/MiniMate/AppComposition.swift:10-52` | 持有 `clock`、`credentialStore`、`profileStore`、`providerRegistry`；本任务新增对话引擎与组件构造工厂 |
| `AvatarScene` / `AvatarScreen` | `App/MiniMate/Screens/AvatarScreen.swift:14-58,219-422,514-518,628-726,1006-1126,1141-1288` | 组合感知、状态机与渲染；已有 FIFO `enqueueConversationItem`、`feedbackLatencyTracker`、`latencyRecorder` 与 `isDebugPanelPresented` 保护 |
| `AvatarDebugPanel` | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:8-46,440-466` | 调试总面板；本任务顶部新增语音对话摘要与进入 `ConversationDebugPanel` 的 `NavigationLink` |
| `project.pbxproj` | `App/MiniMate.xcodeproj/project.pbxproj:16-17,25-29,93-94,290,321` | objectVersion 77 文件系统同步组；已链接 `MMAudio` 与 `MMConversation`；已声明 `NSMicrophoneUsageDescription`，**无需修改** |

#### 3.2 环境与第三方依赖实测陷阱

1. **Swift 6.4 `Swift.Clock` 命名冲突**：所有源码与测试中必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
2. **沙盒内运行 `swift test` 模块缓存权限**：必须附带环境变量与参数：
   `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
3. **iOS 27 SDK `AVAudioSession` 废弃 API 实测**：
   - `AVAudioSession.CategoryOptions.allowBluetooth` 已废弃（`AVAudioSessionTypes.h:502`）→ **必须使用 `[.defaultToSpeaker, .allowBluetoothHFP]`**。
   - `AVAudioSession.sharedInstance().requestRecordPermission` 已废弃 → **必须使用 `AVAudioApplication.shared.recordPermission` 与 `await AVAudioApplication.requestRecordPermission()`**。
4. **`AVAudioEngine` 语音处理（AEC）初始化顺序与实时线程禁忌**：
   - 必须先配置并 `setActive(true)` `AVAudioSession`（`.playAndRecord` / `.voiceChat` / `[.defaultToSpeaker, .allowBluetoothHFP]`），再调用 `try engine.inputNode.setVoiceProcessingEnabled(true)`，最后 `prepare()` + `start()`。
   - `inputNode.outputFormat(forBus: 0)` 在会话未激活或蓝牙路由切换瞬间可能为 `sampleRate == 0` → 安装 tap 前必须校验 `format.sampleRate > 0 && format.channelCount > 0`，并在 `routeChangeNotification` / `AVAudioEngineConfigurationChange` 时先 `removeTap(onBus: 0)` 再按最新硬件格式重装 tap 并恢复运行（IO-4）。
   - `inputNode` 与 `playbackMixerNode` 的 tap 回调运行在实时音频线程，**严禁在回调内 `await` 或持有重锁/大分配**；仅做轻量采样计算并通过 `.bufferingNewest(64)` 的 `AsyncStream.Continuation.yield` 投递。
5. **`BailianRealtimeSession` 不可重连与握手无超时**：
   - `BailianRealtimeSession` 与 `FakeRealtimeTextSession` 均为一次性流，每次重连/恢复必须调用 `sessionFactory()` 创建新实例；
   - `connect(instructions:)` 必须由引擎包一层 `connectTimeout`（默认 10 s，基于 `clock.sleep`），超时后取消并 `await session.close()`，防止挂死重连循环。
6. **过零率（ZCR）必须采样率无关**：
   - 硬件采集可能是 48 kHz、蓝牙 HFP 可能是 16 kHz 或 24 kHz。**严禁**用“每样本过零次数”作固定阈值；必须换算为等效频率 `estimatedFreqHz = Double(crossings) / (2.0 * duration)`（Hz），保证同一正弦波在 16 / 24 / 48 kHz 下判定完全一致。
7. **iOS 26/27 `SpeechDetector` 异步契约实测**：
   - `SpeechDetector` 是 `SpeechModule`，必须运行在 `actor SpeechAnalyzer` 中，输入类型为 `AnalyzerInput(buffer: AVAudioPCMBuffer, bufferStartTime: CMTime?)`，输出为 `detector.results`（元素含 `speechDetected: Bool`、`range: CMTimeRange`）；
   - `SpeechDetector.DetectionOptions(sensitivityLevel:)` 创建后只读，无法动态调 +6 dB → `SpeechDetectorGate` 必须用异步任务驱动 `SpeechAnalyzer` 并以 `OSAllocatedUnfairLock` 缓存最新状态，在 `.raised` / `.playback` 档位叠加与 `EnergyVoiceGate` 一致的 +6 dB 能量门槛，并在 `SpeechAnalyzer` 初始化/运行失败时无缝回退到 `EnergyVoiceGate`。
8. **`AvatarScene` 生命周期与调试面板导航**：
   - `AvatarScreen` push 进入 `AvatarDebugPanel` 再 push 进入 `ConversationDebugPanel` 时，`isDebugPanelPresented` 保持为 `true` → `handleScreenDisappear()` 必须同时保护感知与对话不被停掉；
   - `AvatarScene` 严禁在 `@MainActor deinit` 访问 `UIApplication.shared` 或发起依赖 `self` 的异步清理；
   - 避免 `M_feedback` 双重记入 `scene.latencyRecorder`：主屏已有 `feedbackLatencyTracker` 记录 `"M_feedback"`，合并引擎 `TurnMetrics` 进 `scene.latencyRecorder` 时跳过 `"M_feedback"`（引擎自身 `diagnostics.latencyRecorder` 在收到 `recordThinkingShown(at:)` 后完整保存单轮与汇总 `M_feedback`）。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMCore/GateState.swift` | 微调 | 追加 `GazeGateDecision` 枚举（`.normal` / `.raised` / `.paused`，`String, CaseIterable, Codable, Sendable`） |
| `Packages/MiniMateKit/Tests/MMCoreTests/MMCoreTests.swift` | 微调 | 补充 `GazeGateDecision` `allCases` 与 `Codable` 往返测试 |
| `Packages/MiniMateKit/Sources/MMAudio/PreRollBuffer.swift` | 新增 | T030：按时长（默认 400 ms）保留最近音频块的 FIFO 环形预缓冲（纯逻辑） |
| `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift` | 新增 | T030：`VoiceGateParams`、`VoiceGateKind`、`GateDecision`、`VoiceActivityGate` 协议、共享 `VoiceGateStateMachine` 与 `EnergyVoiceGate`（能量 dBFS + 采样率无关过零率，纯逻辑） |
| `Packages/MiniMateKit/Sources/MMAudio/SpeechDetectorGate.swift` | 新增 | T032：基于 iOS/macOS 26 `SpeechDetector` + `SpeechAnalyzer` 的 `VoiceActivityGate` 实现，共享 `VoiceGateStateMachine`、叠加 `raised`/`playback` +6 dB 能量门、带失败自动回退 `EnergyVoiceGate` 与 `stop()` 资源清理 |
| `Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift` | 新增 | T031：`AudioSessionEvent`（跨平台）、`AudioIOError`（跨平台）、`#if os(iOS)` `AudioSessionController`（IO-1 配置、麦克风权限请求、IO-3 中断与 IO-4 路由变更通知流） |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 新增 | T031：`AudioIO` 协议（完整对齐 `contracts/audio-gating.md` + `AF-1` 默认参数扩展 + `sessionEvents` / `waitForTurnPlaybackEnd` / `setPlaybackGain`）、`FakeAudioIO`（纯逻辑测试假实现）与 `#if os(iOS)` `AVAudioEngineIO`（IO-2 同引擎 AEC + 双 `AVAudioPlayerNode` AF-2/AF-3 + ≥ 30 Hz `outputLevel`） |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 新增 | T034：`SessionContext`、`ConversationEngine` 协议（逐字对齐 `contracts/conversation-engine.md`）、`TurnDebugRecord`、`ConversationDiagnosticsSnapshot`、`ConversationEngineDiagnostics` 协议 |
| `Packages/MiniMateKit/Sources/MMConversation/TurnCoordinator.swift` | 新增 | T033：单轮 `turnID` 生命周期、E-1 `userSpeechEnded` 去重、取消/打断状态机与迟到事件按 `turnID` 丢弃（纯逻辑） |
| `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift` | 新增 | T035：`TurnMetrics` 时间点结构、分段耗时计算、`isPeakHour` 辅助、与 `MMCore.LatencyRecorder` 对接方法 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 新增 | T034：`RealtimeTextConversationEngine`（actor / 严格并发）：闸门与 PV-1 保护 → 实时会话 → `TagParser` → `SentenceSplitter` → 串行+预取 1 句 TTS 队列（D4/TTS-3/TTS-4）→ `AudioIO` 播放（E-3）→ 事件与 `TurnMetrics` 产出 → 指数退避重连（0.5 / 1 / 2 s → `.lost`）→ 中断/路由恢复 |
| `Packages/MiniMateKit/Tests/MMAudioTests/PreRollBufferTests.swift` | 新增 | T027：`PreRollBuffer` 完整确定性单测 |
| `Packages/MiniMateKit/Tests/MMAudioTests/EnergyVoiceGateTests.swift` | 新增 | T026：`EnergyVoiceGate`（G-1–G-3，合成正弦/噪声/静音/DC/高 ZCR）与 `SpeechDetectorGate` 策略核心确定性单测 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift` | 新增 | T029：`TurnMetrics`、`TurnCoordinator` 与 `LatencyRecorder` 对接确定性单测 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 新增 | T028：`RealtimeTextConversationEngine` 全链路单测（事件顺序、E-1、E-3、E-4、E-5、PV-1、C-3、D4 预取、TTS-4 跳句、断线 0.5/1/2 s 重连与 `.lost`、迟到事件丢弃） |
| `App/MiniMate/AppComposition.swift` | 修改 | T036：新增 `ConversationEngineBuildResult` / `ConversationSetupError` 与 `makeConversationEngine(voiceGateKind:voiceGateParams:playbackGain:)`（动态按 Active Profile + Keychain + `ProviderRegistry` 组装，零硬编码厂商） |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | T036：`AvatarScene` 接入 `ConversationEngine` 启停与生命周期（尊重 `debugFreezeIdle` / `isDebugPanelPresented` / 前后台）、转发事件流至 FIFO 状态机队列、采集 `thinkingShownAt`、维护对话诊断快照与实时调参；`AvatarScreen` 顶部叠加轻量化只读连接/收音状态胶囊 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | T037：顶部新增「语音对话（M2）」概要区与进入 `ConversationDebugPanel` 的 `NavigationLink`；保留全部 M1/US5 调试区 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 新增 | T037：展示连接状态、闸门状态与实时输入电平 dBFS、已上传字节数（SC-008）、闸门切换（`Energy` / `SpeechDetector`）与 V8 调参（`playbackGain`、`baseThresholdDB`、`playbackBoostDB`）、每轮文字与标签明细、分段耗时、p50/p90、`ShareLink` CSV 导出、重连/清空按钮 |

#### 4.2 明确不做清单（Non-Goals）

- **严禁实现 Phase 5–10 范围内容**：
  - 不修改 `persona.md` 或 `Persona.swift` 措辞（US3 T039/T041）；
  - 不创建 `BargeInDetector.swift`，不在播放期间自动触发插话打断（US4 T042–T046；但保留 `ConversationEngine.interrupt()` 协议方法可用）；
  - 不创建 `GazeGatePolicy.swift`，不在 `AvatarScreen` 上接入视线→软闸门联动、不添加主屏一键静音按钮、不修改 `RuleBasedEmotionStateMachine` 增加静音姿态（US5 T047–T052）；
  - 不实现 `<act>` 按字符偏移/字级时间戳调度，不在引擎内转发 `AudioIO.outputLevel` 为 `.assistantAudioLevel` 驱动口型（US6 T053–T055；但 `AudioIO.outputLevel` 本身在 T031 必须实现并满足 ≥ 30 Hz）；
  - 不实现方案 C `RealtimeVoiceConversationEngine`（US7 T056–T058）；
  - 不实现 005 `holdReplies()` / `releaseReplies(...)` 暂缓播放队列逻辑（Phase 4 保留协议签名与安全空操作桩，注释标明由 005 补齐 RH-1–RH-5）。
- **严禁修改历史已稳定模块**：不修改 `BailianRealtimeSession.swift`、`DoubaoTTSProvider.swift`、`TagParser.swift`、`SentenceSplitter.swift`、`PCMConverter.swift`、`RuleBasedEmotionStateMachine.swift`、`RealityKitAvatarRenderer.swift`、`SettingsView.swift`、`project.pbxproj`、`Package.swift`、`specs/*`、`docs/tech-selection.md`、`docs/HANDOFF_LEDGER.md`、`docs/CODEBASE_MAP.md`（后两项待验收收口时再更新）。

---

### 5. 精确接口与行为契约

#### 5.1 `GazeGateDecision`（`MMCore/GateState.swift`）
- **位置与签名**：追加到 `Packages/MiniMateKit/Sources/MMCore/GateState.swift` 末尾：
  ```swift
  /// 视线软闸门决策输出（contracts/audio-gating.md）。
  public enum GazeGateDecision: String, CaseIterable, Codable, Sendable {
      case normal
      case raised
      case paused
  }
  ```
- **兼容性约束**：不修改已有 `GateThreshold`、`GateState` 定义，确保 `MMCoreTests.swift:76-119` 零破坏。

#### 5.2 `PreRollBuffer`（`MMAudio/PreRollBuffer.swift`）
- **位置与签名**：
  ```swift
  public struct PreRollBuffer: Sendable {
      public let maxDuration: TimeInterval
      public private(set) var currentDuration: TimeInterval
      public var isEmpty: Bool { get }
      public var chunkCount: Int { get }

      public init(maxDuration: TimeInterval = 0.4)
      public mutating func append(_ chunk: AudioChunk)
      public mutating func drain() -> [AudioChunk]
      public mutating func clear()
  }
  ```
- **行为与边界**：
  - `maxDuration` 若非有限或 `<= 0`，夹紧为 `0`（不保留缓冲，但 `append` 不崩溃）。
  - `append(_:)`: 忽略 `chunk.samples.isEmpty || chunk.sampleRate <= 0`；将 `chunk` 追加至队尾并累加 `currentDuration`；随后循环执行 `while chunks.count > 1 && currentDuration > maxDuration + 1e-9` 移除队首并扣减其 `duration`（若单块自身超过 `maxDuration`，保留这最新 1 块，避免打开时丢失触发块）。
  - `drain()`: 按 FIFO 顺序返回当前所有块并清空内部存储与 `currentDuration = 0`。

#### 5.3 `VoiceActivityGate` / `VoiceGateStateMachine` / `EnergyVoiceGate`（`MMAudio/VoiceActivityGate.swift`）
- **位置与签名**：
  ```swift
  public enum VoiceGateKind: String, CaseIterable, Codable, Sendable {
      case energy
      case speechDetector
  }

  public struct VoiceGateParams: Sendable, Equatable {
      public var preRollDuration: TimeInterval        // 默认 0.40（400 ms）
      public var openSpeechDuration: TimeInterval     // 默认 0.12（120 ms，G-1）
      public var closeSilenceDuration: TimeInterval   // 默认 0.80（800 ms，G-2）
      public var baseThresholdDB: Double              // 默认 -38.0 dBFS
      public var raisedBoostDB: Double                // 默认 6.0 dB（G-3）
      public var playbackBoostDB: Double              // 默认 6.0 dB（G-3）
      public var minZCRFrequencyHz: Double            // 默认 60.0 Hz（拒绝 DC/低频碰撞）
      public var maxZCRFrequencyHz: Double            // 默认 4_500.0 Hz（拒绝高频嘶嘶噪声）

      public init(
          preRollDuration: TimeInterval = 0.40,
          openSpeechDuration: TimeInterval = 0.12,
          closeSilenceDuration: TimeInterval = 0.80,
          baseThresholdDB: Double = -38.0,
          raisedBoostDB: Double = 6.0,
          playbackBoostDB: Double = 6.0,
          minZCRFrequencyHz: Double = 60.0,
          maxZCRFrequencyHz: Double = 4_500.0
      )

      public func effectiveThresholdDB(for threshold: GateThreshold) -> Double
  }

  public enum GateDecision: Sendable, Equatable {
      case stayClosed
      case open(preRoll: [AudioChunk])
      case forward
      case close
  }

  public protocol VoiceActivityGate: Sendable {
      mutating func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision
      mutating func reset()
  }

  /// 供 EnergyVoiceGate 与 SpeechDetectorGate 共用的纯逻辑定时/预缓冲状态机。
  public struct VoiceGateStateMachine: Sendable {
      public var params: VoiceGateParams
      public private(set) var isOpen: Bool
      public init(params: VoiceGateParams = VoiceGateParams())
      public mutating func step(chunk: AudioChunk, isVoice: Bool) -> GateDecision
      public mutating func reset()
  }

  public struct EnergyVoiceGate: VoiceActivityGate, Sendable {
      public var params: VoiceGateParams
      public private(set) var lastMeasuredDBFS: Double
      public private(set) var lastEstimatedZCRHz: Double

      public init(params: VoiceGateParams = VoiceGateParams())
      public mutating func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision
      public mutating func reset()

      /// 公共工具：计算块 RMS 电平（dBFS，静音返 -120.0）与采样率无关等效过零频率（Hz）。
      public static func measureSignal(_ chunk: AudioChunk) -> (dbfs: Double, zcrFrequencyHz: Double)
  }
  ```
- **精确判定口径（G-1–G-3）**：
  - `effectiveThresholdDB`: `.normal` → `baseThresholdDB`；`.raised` → `baseThresholdDB + raisedBoostDB`；`.playback` → `baseThresholdDB + playbackBoostDB`。
  - `measureSignal(_:)`:
    - `samples.isEmpty || sampleRate <= 0` → `(-120.0, 0.0)`。
    - 归一化 RMS：`rms = sqrt(sum((Double(s) / 32768.0)^2) / N)`；若 `rms <= 1e-6` 则 `dbfs = -120.0`，否则 `dbfs = 20.0 * log10(rms)`。
    - 过零统计：遍历相邻样本 `(prev, curr)`，按 `prev` 与 `curr` 符号翻转计数（忽略 0 或用 `s >= 0` vs `s < 0` 判定，避免 0 样本重复计次），`zcrFrequencyHz = Double(crossings) / (2.0 * chunk.duration)`。
  - `EnergyVoiceGate.process`: `isVoice = (dbfs >= effectiveThresholdDB) && (zcrHz >= minZCRFrequencyHz) && (zcrHz <= maxZCRFrequencyHz)`；调用 `stateMachine.step(chunk: chunk, isVoice: isVoice)`。
  - `VoiceGateStateMachine.step(chunk:isVoice:)`:
    - 无效/空块（`chunk.samples.isEmpty || chunk.sampleRate <= 0`）：闭合态返 `.stayClosed`，打开态返 `.forward`（不推进静音计时）。
    - **闭合态（`!isOpen`）**：
      - 先 `preRoll.append(chunk)`；
      - 若 `isVoice`：`consecutiveSpeech += chunk.duration`；若 `consecutiveSpeech + 1e-9 >= params.openSpeechDuration` → `isOpen = true`、`consecutiveSpeech = 0`、`trailingSilence = 0`，返回 `.open(preRoll: preRoll.drain())`（触发块已包含在 `preRoll` 末尾，调用方**不得重复发送** `chunk`）；否则返 `.stayClosed`。
      - 若 `!isVoice`：`consecutiveSpeech = 0`，返 `.stayClosed`。
    - **打开态（`isOpen`）**：
      - 若 `isVoice`：`trailingSilence = 0`，返 `.forward`。
      - 若 `!isVoice`：`trailingSilence += chunk.duration`；若 `trailingSilence + 1e-9 >= params.closeSilenceDuration` → `isOpen = false`、`trailingSilence = 0`、`consecutiveSpeech = 0`、`preRoll.clear()`，返 `.close`（**调用方收到 `.close` 时严禁再发送该块**，严守 PV-1）；否则返 `.forward`。
  - `reset()`：清空 `isOpen = false`、累计时长归 0、`preRoll.clear()`。

#### 5.4 `SpeechDetectorGate`（`MMAudio/SpeechDetectorGate.swift`）
- **位置与签名**：
  ```swift
  /// 基于 iOS/macOS 26 `SpeechDetector` + `SpeechAnalyzer` 的人声闸门实现（T032 / V3）。
  /// 复用 `VoiceGateStateMachine`；在 `.raised`/`.playback` 档位叠加 +6 dB 能量门槛；
  /// 当 SpeechAnalyzer 启动或运行异常时自动平滑降级到 `EnergyVoiceGate`。
  public final class SpeechDetectorGate: VoiceActivityGate, @unchecked Sendable {
      public init(
          params: VoiceGateParams = VoiceGateParams(),
          sensitivity: SpeechDetector.SensitivityLevel = .medium,
          enableSystemAnalyzer: Bool = true
      )

      /// 当前是否正使用系统 `SpeechDetector` 结果（`false` 表示处于待命/已降级能量模式）。
      public var isAnalyzerActive: Bool { get }
      public var params: VoiceGateParams { get set }

      public func start() async
      public func stop() async
      public func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision
      public func reset()

      /// 纯逻辑可测入口：允许测试直接注入模拟检测器布尔值，验证组合门槛与降级逻辑。
      internal func injectDetectionResult(_ speechDetected: Bool, isHealthy: Bool)
  }
  ```
- **精确行为**：
  - `start()`：当 `enableSystemAnalyzer == true` 时，创建 `SpeechDetector(detectionOptions: .init(sensitivityLevel: sensitivity), reportResults: true)` 与 `SpeechAnalyzer(modules: [detector])`，通过 `await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [detector])` 获取推荐格式，创建 `AsyncStream<AnalyzerInput>`（`.bufferingNewest(32)`），调用 `try await analyzer.prepareToAnalyze(in: format)` 与 `try await analyzer.start(inputSequence: inputStream)`，并拉起后台 `resultTask` 消费 `detector.results` 更新锁内 `latestSpeechDetected` 与 `analyzerHealthy = true`。任何一步抛错 → 记录日志、置 `analyzerHealthy = false`，不向调用方抛崩溃，自动降级至能量判定。
  - `process(_:threshold:)`:
    1. 用 `EnergyVoiceGate.measureSignal(chunk)` 测 `dbfs` 与 `zcrHz`；
    2. 若 `analyzerHealthy` 且流已启动，非阻塞将 `chunk` 转换为分析器格式 `AVAudioPCMBuffer` 并 `yield(AnalyzerInput(buffer:))`（失败则忽略该帧不阻塞音频线程）；
    3. 计算 `isVoice`：
       - 若 `analyzerHealthy` 且已收到至少 1 条结果：
         - `.normal`：`latestSpeechDetected`；
         - `.raised` / `.playback`：`latestSpeechDetected && (dbfs >= params.effectiveThresholdDB(for: threshold))`（确保外放/电视声场景下 +6 dB 门槛依然生效！）。
       - 否则（未启动/降级）：按 `EnergyVoiceGate` 同口径 `dbfs >= effectiveThresholdDB && zcrHz in [min, max]`。
    4. 交由锁内 `VoiceGateStateMachine.step(chunk: chunk, isVoice: isVoice)` 产出 `GateDecision`。
  - `stop()` / `deinit`：结束 `AnalyzerInput` continuation、取消 `resultTask`、异步 `await analyzer.cancelAndFinishNow()`，确保无 Task/资源泄漏。

#### 5.5 `AudioSessionController` 与 `AudioIO`（`MMAudio/AudioSessionController.swift`, `MMAudio/AudioIO.swift`）
- **跨平台公共类型与协议**：
  ```swift
  // AudioSessionController.swift
  public enum AudioSessionEvent: Sendable, Equatable {
      case interruptionBegan
      case interruptionEnded(shouldResume: Bool)
      case routeChanged(reason: String)
  }

  public enum AudioIOError: Error, Sendable, Equatable {
      case microphonePermissionDenied
      case audioSessionConfigurationFailed(String)
      case engineStartFailed(String)
      case invalidInputFormat
  }

  // AudioIO.swift
  public protocol AudioIO: Sendable {
      var input: AsyncStream<AudioChunk> { get }
      func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async
      func flush() async
      func cancel(turnID: UUID) async
      var outputLevel: AsyncStream<Float> { get }
      var isPlaying: Bool { get async }
      func start() async throws
      func stop() async

      /// 系统音频中断与路由变更通知流（IO-3 / IO-4）。
      var sessionEvents: AsyncStream<AudioSessionEvent> { get }
      /// 挂起直至指定 turn 当前已入队的全部音频缓冲播放结束、被 flush/cancel 或引擎停止。
      func waitForTurnPlaybackEnd(_ turnID: UUID) async
      /// 动态调整 TTS 播放增益（0.0...1.0），用于 V8 回声调参。
      func setPlaybackGain(_ gain: Float) async
  }

  public extension AudioIO {
      /// AF-1：默认 `interruptible = true`。
      func enqueue(_ chunk: AudioChunk, turnID: UUID) async {
          await enqueue(chunk, turnID: turnID, interruptible: true)
      }
      var sessionEvents: AsyncStream<AudioSessionEvent> {
          AsyncStream { $0.finish() }
      }
      func waitForTurnPlaybackEnd(_ turnID: UUID) async {}
      func setPlaybackGain(_ gain: Float) async {}
  }
  ```
- **`#if os(iOS)` `AudioSessionController`（IO-1 / IO-3 / IO-4）**：
  - `requestMicrophonePermission() async -> Bool`：检查 `AVAudioApplication.shared.recordPermission`，`.undetermined` 时调用 `await AVAudioApplication.requestRecordPermission()`。
  - `configureAndActivate() throws`：`session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])`、`session.setPreferredIOBufferDuration(0.02)`、`session.setActive(true)`。
  - `deactivate()`：`try? session.setActive(false, options: .notifyOthersOnDeactivation)`。
  - 监听 `AVAudioSession.interruptionNotification` 与 `AVAudioSession.routeChangeNotification`，转译为 `AudioSessionEvent` 推送到 `events: AsyncStream<AudioSessionEvent>`；`stopObserving()` 移除全部 observer token。
- **`#if os(iOS)` `AVAudioEngineIO`（IO-1–IO-5 / AF-1–AF-4）**：
  - 图结构（**单一 `AVAudioEngine`，满足 IO-2 系统 AEC 参考信号**）：
    - `interruptiblePlayerNode`（`AVAudioPlayerNode`）+ `nonInterruptiblePlayerNode`（`AVAudioPlayerNode`）→ `playbackMixerNode`（`AVAudioMixerNode`，`outputVolume = playbackGain`）→ `engine.mainMixerNode` → `engine.outputNode`。
    - 两条 player node 均以固定播放格式 `playbackFormat = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!` 连接到 `playbackMixerNode`（由 `AVAudioEngine` 内部无缝适配 48 kHz 外放或 16 kHz 蓝牙 HFP）。
  - `start()`：
    1. 申请麦克风权限，拒绝抛 `AudioIOError.microphonePermissionDenied`；
    2. `try sessionController.configureAndActivate()`；
    3. `try engine.inputNode.setVoiceProcessingEnabled(true)`（必须在 `prepare()` 之前）；
    4. 安装 `inputNode` bus 0 tap（`bufferSize: 1024`, `format: nil`；校验 `sampleRate > 0 && channelCount > 0`），回调将通道 0 转为 `Int16` `AudioChunk`（保留硬件 `sampleRate` 与 `time.hostTime`）并 `yield` 到 `input`（`.bufferingNewest(64)`）；
    5. 安装 `playbackMixerNode` bus 0 tap（`bufferSize: 1024`, `format: nil`；最小间隔 25 ms 节流以稳定 ≥ 30 Hz 且不淹没主线程），播放时计算归一化 RMS（映射到 `0...1`），未播放时输出 `0`，`yield` 到 `outputLevel`（`.bufferingNewest(8)`）；
    6. `engine.prepare()` → `try engine.start()`；启动 `sessionEvents` 转发与路由/中断恢复监听（收到 `.interruptionBegan` 时暂停引擎并向下游发事件；收到 `.interruptionEnded(shouldResume: true)` 或 `.routeChanged` / `AVAudioEngineConfigurationChange` 时安全重建 input tap 并重启引擎，**不丢失未完成队列**，IO-3 / IO-4）。
  - `enqueue(_:turnID:interruptible:)`:
    - 忽略空块或无效采样率；若 `chunk.sampleRate != 24_000`，复用 `PCMConverter(targetSampleRate: 24_000)` 转换；将 `Int16` 转为 Float32 `AVAudioPCMBuffer`。
    - 根据 `interruptible` 选择 `interruptiblePlayerNode` 或 `nonInterruptiblePlayerNode`，递增该 lane 与该 `turnID` 的 `inFlightBuffers` 计数，在 `scheduleBuffer(_:completionCallbackType: .dataPlayedBack)` 完成回调中扣减计数，当该 `turnID` 计数归 0 时唤醒所有等待 `waitForTurnPlaybackEnd(turnID)` 的 continuations；若 player 未在播放则调用 `player.play()`。
  - `flush()`（IO-5 / AF-2）：仅停止 `interruptiblePlayerNode`（`stop()`），清空 `interruptible` 队列计数并唤醒相关 `waitForTurnPlaybackEnd` waiters；**绝对不停止 `nonInterruptiblePlayerNode`**。
  - `cancel(turnID:)`（IO-5 / AF-3）：检查两条 lane，凡包含该 `turnID` 的 lane 立即停止并移除该 `turnID` 全部待播块，唤醒该 `turnID` 的 waiters。
  - `isPlaying`: `interruptibleInFlight > 0 || nonInterruptibleInFlight > 0`。
  - `stop()`: 停止两条 player、唤醒所有 waiters、移除全部 tap、`engine.stop()`、`sessionController.stopObserving()`、`sessionController.deactivate()`。
- **`FakeAudioIO`（跨平台，位于 `MMAudio/AudioIO.swift` 末尾，供 `MMConversationTests` 复用）**：
  - 线程安全（`OSAllocatedUnfairLock`）；暴露 `emitInput(_:)`, `finishInput()`, `emitSessionEvent(_:)`, `emitOutputLevel(_:)`；记录 `enqueuedItems: [(chunk: AudioChunk, turnID: UUID, interruptible: Bool, enqueuedAt: TimeInterval)]`、`flushCount`、`cancelledTurnIDs`、`startCount`、`stopCount`、`playbackGain`；支持可配置 `simulatedPlaybackDelay: Duration = .zero` + `clock: any MMCore.Clock` 模拟真实播放耗时与 `waitForTurnPlaybackEnd` / `flush` 抢占！

#### 5.6 `ConversationEngine` 与诊断契约（`MMConversation/ConversationEngine.swift`）
- **位置与精确签名**（`ConversationEngine` 与 `SessionContext` 逐字对齐 `contracts/conversation-engine.md:8-35`）：
  ```swift
  public struct SessionContext: Sendable, Equatable {
      public var persona: Persona
      public var extraInstructions: String?

      public init(persona: Persona, extraInstructions: String? = nil)
  }

  public protocol ConversationEngine: Sendable {
      var events: AsyncStream<ConversationEvent> { get }
      func start(context: SessionContext) async throws
      func setGazeDecision(_ decision: GazeGateDecision)
      func setMuted(_ muted: Bool)
      func interrupt()
      func holdReplies()
      func releaseReplies(discardingTurnsStartedBefore t: TimeInterval)
      func stop() async
  }

  public struct TurnDebugRecord: Sendable, Equatable, Identifiable {
      public var id: UUID { turnID }
      public let turnID: UUID
      public let startedAt: TimeInterval
      public var userTranscript: String
      public var userEmotion: UserEmotion?
      public var assistantText: String
      public var emotionTags: [EmotionTag]
      public var actionTags: [ActionTag]
      public var commandTags: [AssistantCommand]
      public var skippedSentenceCount: Int
      public var metrics: TurnMetrics
  }

  public struct ConversationDiagnosticsSnapshot: Sendable, Equatable {
      public var connectionState: ConnectionState
      public var gateState: GateState
      public var gateKind: VoiceGateKind
      public var isSpeechDetectorActive: Bool
      public var voiceGateParams: VoiceGateParams
      public var playbackGain: Float
      public var latestInputLevelDB: Double
      public var uploadedAudioBytes: Int64
      public var lastErrorMessage: String?
      public var recentTurns: [TurnDebugRecord]
      public var latencyRecorder: LatencyRecorder
  }

  public protocol ConversationEngineDiagnostics: Sendable {
      var diagnostics: AsyncStream<ConversationDiagnosticsSnapshot> { get }
      func currentDiagnostics() async -> ConversationDiagnosticsSnapshot
      func recordThinkingShown(at timestamp: TimeInterval) async
      func updateVoiceGateKind(_ kind: VoiceGateKind) async
      func updateVoiceGateParams(_ params: VoiceGateParams) async
      func updatePlaybackGain(_ gain: Float) async
      func resetDiagnostics() async
      func reconnectNow() async
  }
  ```
  - **注意**：`LatencyRecorder` 当前未遵循 `Equatable`（`LatencyRecorder.swift:4`）；若 `ConversationDiagnosticsSnapshot` 不直接标 `Equatable`（只需 `Sendable`），则无需修改 `MMCore/Metrics/LatencyRecorder.swift`！**遵循最小改动原则**：`ConversationDiagnosticsSnapshot: Sendable`（不改 `LatencyRecorder.swift`）。

#### 5.7 `TurnCoordinator` 与 `TurnMetrics`（`MMConversation/TurnCoordinator.swift`, `MMConversation/TurnMetrics.swift`）
- **`TurnCoordinator`（纯逻辑 struct，`Sendable`）**：
  ```swift
  public enum TurnPhase: Sendable, Equatable {
      case idle
      case listening
      case thinking
      case speaking
  }

  public struct TurnCoordinator: Sendable {
      public private(set) var activeTurnID: UUID?
      public private(set) var phase: TurnPhase
      public private(set) var hasEmittedUserSpeechEnded: Bool
      public private(set) var hasEmittedAssistantSpeechStarted: Bool

      public init()

      /// 开启或沿用当前 listening 轮次；若此前处于 thinking/speaking 则作废旧 turn 并返回 `(newTurnID, supersededTurnID, shouldEmitOldAssistantSpeechEnded)`。
      public mutating func beginUserSpeech(
          turnID: UUID = UUID()
      ) -> (turnID: UUID, supersededTurnID: UUID?, shouldEmitOldAssistantSpeechEnded: Bool, isNewListeningTurn: Bool)

      /// E-1：本地闸门关闭或服务端 speechEnded 取先到者；仅首次返回 `true`（应发出 `.userSpeechEnded`）。
      public mutating func markUserSpeechEnded(for turnID: UUID) -> Bool

      /// 校验事件是否属于当前活跃轮次（用于丢弃迟到的文字/TTS/播放事件）。
      public func isActive(_ turnID: UUID) -> Bool

      /// 首次进入播报时返回 `true`（应发出 `.assistantSpeechStarted`）。
      public mutating func markAssistantSpeechStarted(for turnID: UUID) -> Bool

      /// 正常播报结束；仅当 `turnID` 仍活跃且曾发出 `assistantSpeechStarted` 时返回 `true` 并回到 `.idle`。
      public mutating func finishTurn(_ turnID: UUID) -> Bool

      /// 主动取消/打断当前轮次，返回 `(cancelledTurnID, shouldEmitAssistantSpeechEnded)`。
      public mutating func cancelActiveTurn() -> (cancelledTurnID: UUID?, shouldEmitAssistantSpeechEnded: Bool)

      public mutating func reset()
  }
  ```
- **`TurnMetrics`（纯逻辑 struct，`Sendable, Equatable`）**：
  ```swift
  public struct TurnMetrics: Sendable, Equatable {
      public static let feedbackMetricKey = "M_feedback"
      public static let answerMetricKey = "M_answer"
      public static let bargeInMetricKey = "M_bargein"
      public static let endpointMetricKey = "turn_endpoint"
      public static let firstTextMetricKey = "turn_first_text"
      public static let firstSentenceMetricKey = "turn_first_sentence"
      public static let ttsFirstChunkMetricKey = "turn_tts_first_chunk"

      public let turnID: UUID
      public var userStoppedAt: TimeInterval?
      public var thinkingShownAt: TimeInterval?
      public var serverSpeechEndAt: TimeInterval?
      public var firstTextAt: TimeInterval?
      public var firstSentenceAt: TimeInterval?
      public var firstAudioChunkAt: TimeInterval?
      public var firstAudioPlayedAt: TimeInterval?
      public var bargeInDetectedAt: TimeInterval?
      public var playbackStoppedAt: TimeInterval?
      public var driverID: String
      public var isPeakHour: Bool

      public init(turnID: UUID, driverID: String = "", isPeakHour: Bool = false)

      public var mFeedback: TimeInterval?         // thinkingShownAt - userStoppedAt
      public var mAnswer: TimeInterval?           // firstAudioPlayedAt - userStoppedAt
      public var endpointLatency: TimeInterval?   // serverSpeechEndAt - userStoppedAt
      public var firstTextLatency: TimeInterval?  // firstTextAt - (serverSpeechEndAt ?? userStoppedAt)
      public var firstSentenceLatency: TimeInterval? // firstSentenceAt - firstTextAt
      public var ttsFirstChunkLatency: TimeInterval? // firstAudioChunkAt - firstSentenceAt
      public var mBargeIn: TimeInterval?          // playbackStoppedAt - bargeInDetectedAt

      /// 仅记录非 nil 且非负的有限耗时到 `LatencyRecorder`；`includeFeedback` 允许 App 层避免与 `FeedbackLatencyTracker` 重复记入 `M_feedback`。
      public func record(into recorder: inout LatencyRecorder, includeFeedback: Bool = true)

      /// 判断给定时刻是否处于晚间高峰（本地时间 20:00–22:00，quickstart §7）。
      public static func isPeakHour(for date: Date, calendar: Calendar = .current) -> Bool
  }
  ```
  - **边界口径**：任何起止点缺失、非有限或 `end < start` 时对应耗时属性返回 `nil`，绝不向 `LatencyRecorder` 写入负数或 `NaN`。

#### 5.8 `RealtimeTextConversationEngine`（`MMConversation/RealtimeTextConversationEngine.swift`）
- **位置与签名**：
  ```swift
  public struct RealtimeTextConversationEngineConfig: Sendable, Equatable {
      public var driverID: String
      public var reconnectDelays: [Duration]        // 默认 [.milliseconds(500), .seconds(1), .seconds(2)]
      public var connectTimeout: Duration           // 默认 .seconds(10)
      public var maxRecentTurns: Int                // 默认 20
      public var voiceGateKind: VoiceGateKind       // 默认 .energy
      public var voiceGateParams: VoiceGateParams   // 默认 VoiceGateParams()
      public var playbackGain: Float                // 默认 0.85

      public init(...)
  }

  public final class RealtimeTextConversationEngine: ConversationEngine, ConversationEngineDiagnostics, @unchecked Sendable {
      public init(
          audioIO: any AudioIO,
          sessionFactory: @escaping @Sendable () throws -> any RealtimeTextSession,
          ttsProvider: any TTSProvider,
          voiceGateFactory: (@Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate)? = nil,
          clock: any MMCore.Clock = SystemClock(),
          config: RealtimeTextConversationEngineConfig = RealtimeTextConversationEngineConfig()
      )
  }
  ```
  - 说明：内部用私有 `actor EngineActor` 封装全部可变状态与异步生命周期，外层 `final class` 仅提供非隔离同步协议入口（`events`、`diagnostics`、`setGazeDecision`、`setMuted`、`interrupt`、`holdReplies`、`releaseReplies`）并将命令派发给 `EngineActor`（彻底满足 Swift 6 严格并发且无数据竞争）。
- **核心流程与不变量**：
  1. **PV-1（绝对隐私红线）**：只有当 `gateState.isUploading == true`（即 `.open`）且当前 `connectionState == .connected` 且会话非空时，才允许调用 `session.send(chunk)`；每次发送成功累加 `uploadedAudioBytes += Int64(chunk.byteCount)`。`gateState` 为 `.closed` / `.paused` / `.muted` 时 `session.send` 调用次数**严格为 0**。
  2. **闸门阈值选择**：`isPlaybackActive == true` → `.playback`（G-3 +6 dB，防 V8 外放自问自答）；否则 `gazeDecision == .raised` → `.raised`；否则 `.normal`。
  3. **E-1（`userSpeechEnded` 先到者去重）**：本地闸门 `.close` 或服务端 `.speechEnded` 任一先到，即记录 `userStoppedAt`（本地先到时取本地时刻；服务端先到时取服务端到达时刻）并仅发一次 `.userSpeechEnded`。
  4. **单轮标签→分句→D4 串行+预取 1 句 TTS 管线**：
     - 收到 `.textDelta` → `TagParser.feed`：
       - `.userEmotion(u)` 立即发 `.userEmotion(u)`（必早于首次 `.assistantSpeechStarted`）；
       - `.command(c)` 立即发 `.assistantCommand(c)`（C-1）；
       - `.text(t)` 立即发 `.assistantText(t)`；
       - 全部片段送入 `SentenceSplitter.feed`；
     - 每个产出 `Sentence` 推入本轮 `sentenceStream`：
       - 播放协程串行处理 `s_0, s_1, ...`，当前播放 `s_i` 时最多同时启动 1 个 `prefetchTask` 消费 `ttsProvider.synthesize(s_{i+1}.text, emotion: s_{i+1}.emotion)`（D4，严禁并发预取 ≥ 2 句！）；
       - `s_i` 首块 PCM 到达即播（TTS-3）：先检查 `turnCoordinator.isActive(turnID)`，首次发 `.assistantSpeechStarted`，紧接发 `.assistantEmotion(s_i.emotion)`（E-3：距 `audioIO.enqueue` < 50 ms！），本轮首次记录 `firstAudioPlayedAt`，触发 `s_i.actions`，置 `isPlaybackActive = true`，调用 `audioIO.enqueue(chunk, turnID: turnID, interruptible: true)`；
       - `s_i` 全部块入队后执行 `await audioIO.waitForTurnPlaybackEnd(turnID)`，待 `s_i` 播完后再切到预取好的 `s_{i+1}` 发下一句 `.assistantEmotion`；
       - **TTS-4 异常跳句**：单句 `ttsProvider.synthesize` 抛错时，经 `SecretRedactor` 脱敏写入 `lastErrorMessage`、递增 `skippedSentenceCount` 并继续下一句，不中断整轮或引擎；
       - **C-3 空播安全**：`responseDone` 刷完 `TagParser.finish()` + `SentenceSplitter.finish()` 后若整轮没有任何可播音频（且未被取消），仍按顺序发 `.assistantSpeechStarted` → `.assistantSpeechEnded`，防止 `RuleBasedEmotionStateMachine` 卡死在 `.thinking`；
       - 播完最后一句且 `turnID` 仍活跃：置 `isPlaybackActive = false`、发 `.assistantSpeechEnded`、归档 `TurnMetrics` 至 `diagnostics.latencyRecorder`。
  5. **断线指数退避重连（`0.5 s / 1 s / 2 s` → `.lost`）**：
     - 当 `session.output` 异常抛出或非主动关闭而结束时（非 `stopping` / `paused` / `muted`）：
       - 清理当前受损轮次（若处于 `speaking` 则发 `.assistantSpeechEnded`，取消当前 TTS 任务并 `audioIO.flush()`）；
       - 若错误为 `.authFailed` 或 `.unsupportedConfiguration`，不重试，直接脱敏记录并 emit `.connectionStateChanged(.lost)`；
       - 否则遍历 `reconnectDelays`（默认 3 次：`0.5s`, `1s`, `2s`）：emit `.connectionStateChanged(.reconnecting(attempt: idx + 1))` → `try await clock.sleep(for: delay)` → 关闭旧 session → `sessionFactory()` 新建实例 → `connectWithTimeout` → 成功则 emit `.connectionStateChanged(.connected)` 并重启输出消费循环；3 次全失败则 emit `.connectionStateChanged(.lost)`。
  6. **系统音频中断（IO-3）**：
     - 收到 `.interruptionBegan`：暂停收音上传（闸门 reset），若正在播报则结束当前轮次，主动关闭会话（不触发断线报错）；
     - 收到 `.interruptionEnded(shouldResume: true)`：若非 `muted`/`paused`，重建会话并恢复监听。
  7. **`stop()`**：幂等停止全部任务、取消当前 turn、`await audioIO.flush()`、`await ttsProvider.cancelAll()`、`await session?.close()`、`await audioIO.stop()`、停止 `SpeechDetectorGate`（若有）。

#### 5.9 `AppComposition` 扩展（`App/MiniMate/AppComposition.swift`）
- **新增类型与方法**：
  ```swift
  enum ConversationSetupError: Error, Equatable {
      case missingActiveProfile(ProviderRole)
      case missingCredentials(profileName: String, role: ProviderRole)
      case invalidConfiguration(String)
      case personaLoadFailed(String)
  }

  func makeConversationEngine(
      voiceGateKind: VoiceGateKind = .energy,
      voiceGateParams: VoiceGateParams = VoiceGateParams(),
      playbackGain: Float = 0.85
  ) throws -> (engine: any ConversationEngine & ConversationEngineDiagnostics, context: SessionContext)
  ```
- **精确行为**：
  1. 从 `profileStore.activeProfile(for: .realtimeBrain)` 与 `.emotionalTTS` 读取当前启用配置；缺失则抛 `.missingActiveProfile(role)`；
  2. 通过 `credentialStore.load(for: profile.id)` 加载凭证；若驱动 `descriptor.requiresPrimarySecret == true` 但无主凭证，抛 `.missingCredentials(...)`；
  3. 预校验 `providerRegistry.makeRealtimeSession(...)` 与 `providerRegistry.makeTTSProvider(...)`（若配置非法立即抛 `.invalidConfiguration(SecretRedactor.sanitizedErrorMessage(error))`，绝不暴露密钥）；
  4. 构造 `sessionFactory` 闭包每次返回新的 `RealtimeTextSession`（复用已解析的非敏感 `profile`、实时读取 `credentialStore` 或捕获该配置对应凭证并经 `providerRegistry.makeRealtimeSession` 构造）；
  5. 加载 `Persona.loadBundled()` 构造 `SessionContext(persona: persona)`；
  6. `#if os(iOS)` 创建 `AVAudioEngineIO()`（非 iOS 仅用于 Preview 可用 `FakeAudioIO()`），返回 `RealtimeTextConversationEngine`（默认 `voiceGateKind: .energy`，`voiceGateFactory` 同时支持 `.energy` 与 `.speechDetector`）与 `SessionContext`。

#### 5.10 `AvatarScene` 与 `AvatarScreen` 接线（`App/MiniMate/Screens/AvatarScreen.swift`）
- **`AvatarScene` 新增可观测状态与方法**：
  - `private(set) var isConversationRunning: Bool = false`
  - `private(set) var conversationStatusMessage: String?`（未配置 / 权限拒绝 / 断线提示，全部脱敏）
  - `private(set) var conversationDiagnostics: ConversationDiagnosticsSnapshot = .initial`
  - `func startConversation() async`：若 `debugFreezeIdle` 或已运行则直接返回；通过 `composition?.makeConversationEngine(...)` 构造引擎与 `SessionContext`，启动 `engine.start(context:)`；失败时若为 `AudioIOError.microphonePermissionDenied` 显示清晰中文提示，若为未配置则静默写入 `conversationStatusMessage = "未配置语音模型，请前往设置添加"` 不打断 M1 体验；启动 `conversationStreamTask` 消费 `engine.events`（每条事件交 `enqueueConversationItem(.event(event))` 转发至状态机）和 `conversationDiagnosticsTask` 消费 `engine.diagnostics` 更新 `conversationDiagnostics`（同步将最新已完成轮次的 `TurnMetrics` 非 `M_feedback` 指标合入 `latencyRecorder`）。
  - `func stopConversation() async`：取消 `conversationStreamTask` 与 `conversationDiagnosticsTask`，`await conversationEngine?.stop()`，清空引擎引用，`isConversationRunning = false`。
  - `processConversationEvent` & `tick()`：当 `feedbackLatencyTracker.observeAppliedState(.thinking, at: now)` 成功产出样本时，同步调用 `Task { await engine.recordThinkingShown(at: now) }`，保证 `ConversationDebugPanel` 单轮明细中的 `M_feedback` 与主屏 `FeedbackLatencyTracker` 完全同源且不重复记入 `scene.latencyRecorder`。
  - **调参转发方法**（供 `ConversationDebugPanel` 调用）：`setVoiceGateKind(_:)`, `updateVoiceGateParams(_:)`, `setPlaybackGain(_:)`, `reconnectConversation()`, `resetConversationDiagnostics()`, `restartConversation()`。
  - **生命周期联动**：
    - `AvatarScreen.task`: `await scene.startPerception()` 后紧接 `await scene.startConversation()`；
    - `handleScreenDisappear()`: 仅在 `!isDebugPanelPresented` 时停止感知并 `Task { await stopConversation() }`；
    - `handleBackground()`: `await stopConversation()` + 原有状态重置；
    - `handleForeground()`: 恢复感知后 `await startConversation()`。
- **`AvatarScreen` 顶栏状态胶囊（3A，宪章 VII）**：
  - 在现有 `.overlay(alignment: .top)` `VStack` 内顶部显示一行紧凑胶囊（仅在 `isConversationRunning` 或 `conversationStatusMessage != nil` 时展示）：圆点颜色 + 简短文案（`连接中` / `待机监听` / `正在收音` / `重连中(n/3)` / `网络不太好` / `未配置语音`）。

#### 5.11 `ConversationDebugPanel` 与 `AvatarDebugPanel` 入口（`App/MiniMate/Screens/Debug/`）
- `AvatarDebugPanel.swift`：在「状态与感知」之后新增 `Section("语音对话（M2）")`，显示连接态、闸门态、已上传字节数与 `NavigationLink("打开对话调试面板") { ConversationDebugPanel(scene: scene) }`。
- `ConversationDebugPanel.swift`（T037 全项覆盖）：
  1. **状态与隐私（SC-008）**：连接状态、闸门状态 + 当前阈值档位、实时麦克风电平（dBFS）、**已上传音频字节数**（`ByteCountFormatter` + 精确字节数字，静默 1 分钟须为 `0 B`）、最近脱敏错误提示、启停/重连按钮；
  2. **闸门与回声调参（V3 / V8 / T038）**：`Picker("人声闸门", .energy / .speechDetector)`（标注 `SpeechDetector` 实际激活或已降级）、`Slider` 调节 `playbackGain`（0.2–1.0）、`baseThresholdDB`（-55 至 -20 dBFS）、`playbackBoostDB`（+3 至 +18 dB）与 `closeSilenceDuration`（0.5–1.5 s）；
  3. **延迟指标（p50 / p90 / FR-018）**：表格展示 `M_feedback`、`M_answer`、`turn_endpoint`、`turn_first_text`、`turn_first_sentence`、`turn_tts_first_chunk` 的样本数 / p50 / p90（ms），提供 `ShareLink(item: csv)` 导出 CSV 与「清空指标与字节计数」按钮；
  4. **最近对话轮次明细**：按最新在前列出每轮的用户转写、`<user:…>`、助手文字、解析到的 `<emo>` / `<act>` / `<cmd>` 标签、跳过句数，以及该轮分段耗时（端点 / 首字 / 首句 / TTS 首包 / `M_feedback` / `M_answer`）。

---

### 6. 原子化施工步骤（自底向上，严格遵守宪章 V 测试先行）

- **Step 1：补充 `MMCore.GazeGateDecision` 与测试**
  - 改动文件：`Packages/MiniMateKit/Sources/MMCore/GateState.swift`, `Packages/MiniMateKit/Tests/MMCoreTests/MMCoreTests.swift`
  - 改动要点：按 §5.1 追加 `GazeGateDecision` 并补测试。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMCoreTests
    ```

- **Step 2：先写 `MMAudio` 闸门与预缓冲测试（T026 / T027，红灯先行）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/PreRollBufferTests.swift`, `Packages/MiniMateKit/Tests/MMAudioTests/EnergyVoiceGateTests.swift`
  - 改动要点：按 §7.1 编写完整确定性测试（先不写实现或确认编译失败，严格遵守宪章 V）。

- **Step 3：实现 `MMAudio` 闸门与音频层（T030 / T031 / T032）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/PreRollBuffer.swift`, `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift`, `Packages/MiniMateKit/Sources/MMAudio/SpeechDetectorGate.swift`, `Packages/MiniMateKit/Sources/MMAudio/AudioSessionController.swift`, `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
  - 改动要点：按 §5.2–§5.5 实现 `PreRollBuffer`、`VoiceGateStateMachine`、`EnergyVoiceGate`、`SpeechDetectorGate`、`AudioSessionController`（`#if os(iOS)`）、`AudioIO` 协议、`FakeAudioIO` 与 `AVAudioEngineIO`（`#if os(iOS)`）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMAudioTests
    cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 4：先写 `MMConversation` 指标与引擎测试（T028 / T029，红灯先行）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/TurnMetricsTests.swift`, `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - 改动要点：使用受控手动时钟（实现 `MMCore.Clock`）、`FakeAudioIO`、可控假 `RealtimeTextSession`（支持脚本化流与多会话重连工厂）与 `FakeTTSProvider`，完整编写 §7.1 测试矩阵（含 PV-1、E-1、E-3、E-4、E-5、C-3、D4 预取、TTS-4、重连退避 0.5/1/2 s、迟到事件丢弃）。

- **Step 5：实现 `TurnCoordinator` 与 `TurnMetrics`（T033 / T035）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/TurnCoordinator.swift`, `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift`
  - 改动要点：按 §5.7 实现轮次协调、E-1 去重、取消与迟到过滤、时间点与 `LatencyRecorder` 对接。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter TurnMetricsTests
    ```

- **Step 6：实现 `ConversationEngine` 协议与 `RealtimeTextConversationEngine`（T034）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`, `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：按 §5.6 与 §5.8 完成全链路编排、D4 预取 1 句、PV-1 铁律、握手超时、0.5/1/2 s 指数退避重连、中断恢复与诊断快照流。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter MMConversationTests
    ```

- **Step 7：App 组合根与 `AvatarScreen` 接线（T036）**
  - 改动文件：`App/MiniMate/AppComposition.swift`, `App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：按 §5.9–§5.10 实现引擎构造（按 Active Profile 动态创建，缺失安全降级）、生命周期启停、事件流转 FIFO 状态机队列、`thinkingShownAt` 回填与顶部轻量化只读状态胶囊。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 8：实现 `ConversationDebugPanel` 并接入 `AvatarDebugPanel`（T037）**
  - 改动文件：`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`, `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：按 §5.11 实现完整对话调试页与 `AvatarDebugPanel` 入口。
  - 最小验证命令：运行 §7.2 全部门禁命令。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言与 `Task.sleep` 竞态）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMCoreTests.swift` | 兼容回归 | `GazeGateDecision` 枚举与 Codable | `allCases == [.normal, .raised, .paused]`；JSON 编解码全值精确往返；既有 `GateState` 测试全绿 |
| `PreRollBufferTests.swift` | 正例 | 持续追加 20 ms / 100 ms 音频块超 400 ms | `currentDuration == 0.4`（容差 `1e-9`）；`drain()` 返回最后 400 ms 的精确 FIFO 序列（校验各块 `hostTime`）；`drain()` 后 `isEmpty == true` 且 `currentDuration == 0` |
| `PreRollBufferTests.swift` | 边界 | 空块、`sampleRate <= 0`、单块 600 ms > `maxDuration`、`maxDuration <= 0` | 空/非法块被忽略不计入；单块 600 ms 保留该 1 块不丢弃；`clear()` 清零 |
| `EnergyVoiceGateTests.swift` | 正例 (G-1) | 400 ms 静音 + 连续 120 ms 440 Hz 正弦人声（-20 dBFS） | 前 100 ms 均为 `.stayClosed`；满 120 ms 恰好返回 `.open(preRoll:)`，且 `preRoll` 总时长约 400 ms、末块为触发块、后续人声块返回 `.forward` |
| `EnergyVoiceGateTests.swift` | 正例 (G-2) | 打开后连续 800 ms 静音拖尾 | 0..760 ms 静音均返回 `.forward`；满 800 ms 精确返回 `.close`；若中途在 400 ms 插入 40 ms 人声则静音计时归零不关闭 |
| `EnergyVoiceGateTests.swift` | 正例 (G-3) | `normal` vs `raised` / `playback` 阈值提高 +6 dB | 合成 `-35 dBFS` 440 Hz 正弦：`normal`（-38 dBFS）连续 120 ms 触发 `.open`；同信号在 `raised` 与 `playback`（-32 dBFS）持续 300 ms 仍全部返回 `.stayClosed`；提升至 `-29 dBFS` 在 `playback` 正常触发 `.open` |
| `EnergyVoiceGateTests.swift` | 反例 / 采样率无关 | 静音、-50 dBFS 宽带噪声、高幅度 DC（0 Hz）、高频交替噪声（> 4.5 kHz）；16 kHz 与 48 kHz 对比 | 静音/低噪声/DC/高频噪声均全返 `.stayClosed`；同一 440 Hz 正弦在 16 kHz 与 48 kHz 下测得 `zcrFrequencyHz` 均在 `440 ± 25 Hz` 且均可触发 `.open` |
| `EnergyVoiceGateTests.swift` | 边界 | `SpeechDetectorGate` 组合门槛与降级 | 注入 `speechDetected=true, isHealthy=true`：`.normal` 放行，`.playback` 下低能量块（-35 dBFS）被 +6 dB 门槛拦住；注入 `isHealthy=false` 时自动按能量+ZCR 回退生效 |
| `TurnMetricsTests.swift` | 正例 | 完整单轮时间点填充 + `LatencyRecorder` 对接 | `mFeedback` / `mAnswer` / `endpointLatency` / `firstTextLatency` / `firstSentenceLatency` / `ttsFirstChunkLatency` / `mBargeIn` 精确等于对应差值（容差 `1e-9`）；`record(into:)` 后 `LatencyRecorder.count` 与 `p50`/`p90`/`csv()` 均包含精确指标键与毫秒值；`includeFeedback: false` 时不写入 `"M_feedback"` |
| `TurnMetricsTests.swift` | 边界 / 反例 | 缺失字段、逆序时间戳（`end < start`）、高峰时段边界 | 逆序/缺失一律返 `nil` 且 `LatencyRecorder.count == 0`；`isPeakHour` 对 19:59 返 `false`、20:00 返 `true`、21:59 返 `true`、22:00 返 `false` |
| `TurnMetricsTests.swift` | 正例 | `TurnCoordinator` 状态转换、E-1 去重、取消与迟到过滤 | 同一 `turnID` 两次 `markUserSpeechEnded` 仅首次返 `true`；`cancelActiveTurn` 后 `isActive(oldTurnID) == false`；新轮抢占旧 `speaking` 轮返 `shouldEmitOldAssistantSpeechEnded == true` |
| `RealtimeTextEngineTests.swift` | 隐私 (PV-1) | 连续注入 60 s 静音/低噪声（闸门始终关闭） | `fakeSession.sentChunkCount == 0`；`diagnostics.uploadedAudioBytes == 0`；无任何 `.userSpeechStarted` 发出 |
| `RealtimeTextEngineTests.swift` | 正例 (事件顺序 + E-1 + E-3) | 完整 2 句多标签对话：`<user:tired><emo:gentle>今天累坏了吧？<emo:happy><act:nod>先歇会儿。` | 事件严格按序：`connectionStateChanged(.connecting/.connected)` → `gateStateChanged(.open)` → `userSpeechStarted` → `userSpeechEnded`（**仅 1 次**，即使本地 `.close` 与服务端 `.speechEnded` 都到达）→ `userEmotion(.tired)`（必在 `assistantSpeechStarted` 之前）→ `assistantText` → `assistantSpeechStarted` → `assistantEmotion(.gentle)` → `assistantEmotion(.happy)`（在第 1 句播放完成后、第 2 句入队前发出，与第 2 句首块 `enqueuedAt` 差值 `< 50 ms`）→ `assistantSpeechEnded` |
| `RealtimeTextEngineTests.swift` | 正例 (D4 预取 1 句) | 3 句回答 + `FakeAudioIO` 阻塞第 1 句播放 | 第 1 句播放未完成时，`fakeTTS.recordedRequests.count == 2`（仅当前句 + 预取 1 句，**严禁达到 3**）；第 1 句播完后立即发出第 3 句合成请求 |
| `RealtimeTextEngineTests.swift` | 异常反例 (TTS-4 & C-3) | (a) 2 句中第 1 句 TTS 抛 `TTSError.synthesisFailed`；(b) 纯指令回答 `<user:happy><cmd:photo>` 无可播文字 | (a) 第 1 句跳过、第 2 句正常播放并完整发出 `assistantSpeechEnded`，`skippedSentenceCount == 1`；(b) 立即发 `.assistantCommand(.photo)` 并在 `responseDone` 后依次发 `.assistantSpeechStarted` → `.assistantSpeechEnded` |
| `RealtimeTextEngineTests.swift` | 异常反例 (重连 + E-5) | 会话断线后 3 次重连全失败（含带敏感 secret 的底层错误）；以及第 2 次重连成功 | 精确观测 `reconnecting(attempt: 1/2/3)` 与手动时钟休眠 `0.5 s / 1 s / 2 s`；第 3 次失败后发 `.connectionStateChanged(.lost)`；`sessionFactory` 被调用 4 次（初建 + 3 重连）；第 2 次成功场景发 `.connected` 并可继续新一轮对话；`lastErrorMessage` 绝不含原始 secret |
| `RealtimeTextEngineTests.swift` | 反例 (取消与迟到丢弃) | 播放中调用 `interrupt()`，旧 session/TTS 仍有迟到事件 | 调用 `audioIO.flush()`、`tts.cancelAll()`、`session.cancelResponse()`；发 `.assistantSpeechEnded` 后旧 `turnID` 迟到的 `textDelta`/`AudioChunk` 被彻底丢弃，不再产生任何旧轮事件或音频入队 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标新增测试集（沙盒内）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter "MMCoreTests|MMAudioTests|MMConversationTests"

# 2. 全量纯逻辑单测（确认 227 原有用例 + 新增用例全部通过）
cd Packages/MiniMateKit && \
  CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
  SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. iOS 目标单模块条件编译验证（覆盖 #if os(iOS) 的 AudioSessionController / AVAudioEngineIO / SpeechDetectorGate）
cd Packages/MiniMateKit && \
  xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && \
  xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. iOS App 模拟器无签名完整构建（验证 AppComposition / AvatarScreen / ConversationDebugPanel）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 隐私与硬编码密钥静态扫描（覆盖未跟踪文件）
grep -rnE "sk-[A-Za-z0-9_-]{8,}|Bearer [A-Za-z0-9._-]{10,}" App/ Packages/MiniMateKit/Sources/ Packages/MiniMateKit/Tests/ || true

# 6. 仓库状态检查（确认仅触碰 §4.1 所列文件）
git status
```

#### 7.3 真机验收步骤（T038，代码复审通过后上真机执行）

1. 在 iPhone 16 Pro Max 运行 `./scripts/deploy-ios.sh` 安装并启动 App；
2. 确认 `设置` 中已选定 Active `realtimeBrain`（阿里百炼）与 `emotionalTTS`（火山豆包）配置；
3. 进入 `形象` 页，同意麦克风权限，确认顶部胶囊显示「待机监听」；
4. **SC-008（静默零上传）**：安静环境静置 1 分钟不说话 → 进入 `调试面板 → 对话调试面板`，确认 `已上传音频字节数 == 0 B`；
5. **SC-003 & SC-004（外放 10 轮与回声消除 V8）**：手机立支架正常外放音量，连续对话 10 轮（验证上下文记忆如“我养了一只猫”→几轮后问“我养的是什么？”）；
   - 记录自问自答次数与误打断次数（目标：均 0 次）；若发生自问自答，现场在 `ConversationDebugPanel` 调低 `playbackGain` 或提高 `playbackBoostDB`（如 +9 / +12 dB）复测并记录最终值；
   - 检查 `M_feedback p50 < 100 ms`（SC-004），导出 CSV 记录常态 `M_answer` 及各分段耗时；
6. **可选 V3 实测**：在 `ConversationDebugPanel` 切换闸门为 `SpeechDetector`，分别在安静/环境噪声下观察 1 分钟误开次数与触发延迟，对比 `EnergyVoiceGate`。

---

### 8. 项目附加产出要求（待用户验收确认进入收口时再更新）

> 注意：以下文档在用户明确确认验收前**不得提前修改**；进入收口时与 `tasks.md` 勾选一并更新：
- `docs/CODEBASE_MAP.md`：
  - 第 1 节 `MMAudio` 补充 `PreRollBuffer`、`VoiceActivityGate`/`EnergyVoiceGate`、`SpeechDetectorGate`、`AudioSessionController`、`AudioIO`/`AVAudioEngineIO`/`FakeAudioIO`；
  - 第 1 节 `MMConversation` 补充 `ConversationEngine`、`TurnCoordinator`、`TurnMetrics`、`RealtimeTextConversationEngine`；
  - 第 1 节 `App/MiniMate/Screens/` 补充 `Debug/ConversationDebugPanel`；
  - 第 3 节公共复用设施补充 `FakeAudioIO` 与 `VoiceGateStateMachine`。
- `docs/HANDOFF_LEDGER.md`：在「近期关键契约变更」顶部记录 `[003-m2-phase4]` 交付摘要、最新全量单测基线，并按需记录 T038 真机 V8/V3 实测观察与剩余非阻断待办。
- `specs/003-m2-voice-conversation/tasks.md`：勾选 `T026`–`T038`（其中 `T038` 须待真机验收通过后勾选）。
- `specs/003-m2-voice-conversation/research.md`：T038 真机验收后填入 M2b 常态指标与 V8 / SC-003 / SC-004 / SC-008 实测结果。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、SwiftUI 调试面板排版细节、注释与格式调整（不改变对外契约、事件顺序与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状或 iOS 27 SDK 冲突；
  2. 需要修改 §4.1 文件改动表之外的文件（尤其 `BailianRealtimeSession.swift`、`DoubaoTTSProvider.swift`、`RuleBasedEmotionStateMachine.swift`、`Package.swift`、`project.pbxproj`）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽隐私（PV-1）、脱敏（E-5）或只读隔离红线；
  5. 实测发现新的系统框架（`SpeechDetector` / `AVAudioEngine`）编译或运行时阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **实施/复审通道**：Devin 隔离子代理 `subagent_general`（implementer 与 reviewer 均为隔离上下文；Devin 未暴露更精确的子代理模型名，继承当前会话模型能力；reviewer 按只读红线执行）。实现期间主会话未并行改仓。
- **复审结束原因**：第 3 轮一致通过，阻断项清零；复审快照 `T_CUR=e1dccb99a14cd8b40be423041efa0429e4b285ef`（该快照为复审通过时代码树；本复审记录追加发生在快照之后）。

### Round 1
- **结论**：需修改。
- **阻断 B-1**：`AVAudioEngineIO` 的 `outputLevel` 节流误把 mach host time 当纳秒，实际约 1 Hz，违反 T031 ≥ 30 Hz 契约。
- **处置**：implementer 将换算抽为 `MachHostTimeMath` / `MachHostTimeThrottle`，按 `mach_timebase_info` 正确换算 25 ms host ticks，并新增确定性回归测试；同时采纳低风险非阻断项：修复诊断 reset 后重复合入、PV-1 测试恒真等待、移除 `userSpeechStartedAtByTurn` 死状态。

### Round 2
- **结论**：需修改；B-1 根治确认，但增量引入新阻断。
- **阻断 B-2**：`cancelRuntimeAndPlayback` 等待播放协程退出后，`cleanupTurnAfterConnectionLoss` 与 `stop()` 中 `flush()` / `cancelAll()` 被排在等待之后，播放需自然排干才截断，系统中断或 stop 场景可能多秒级挂起。
- **处置**：implementer 将所有清理路径统一为 `flush() → cancelAll() → cancelRuntimeAndPlayback()`，新增 cancellation-aware playback wait 与按 turn 清理迟到 pending，并补“断线时播放中”和“stop 时播放中”两个确定性反例测试。

### Round 3
- **结论**：通过，阻断项 = 0。
- **独立复核要点**：四条 `cancelRuntimeAndPlayback` 调用路径均为先截断后等待；`waitForTurnPlaybackEndCancellable` 无误伤新 turn、无死锁、无双重唤醒、无泄漏；新增反例测试通过手动时钟数学上排除自然排干，非假阳性。

### 最终验收实测证据（reviewer Round 3 独立复跑）
- `cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`：退出码 0，`248/248 tests`、`36/36 suites` 全过。
- `swift test --disable-sandbox --filter "reconnectDuringPlaybackDoesNotWaitForNaturalDrain|stopDuringPlaybackReturnsWithoutWaitingForNaturalDrain|interruptFlushesAndDropsLateEvents"`：退出码 0，`3/3` 通过。
- `MMConversationTests` 额外连跑 2 次，均 `75/75` 通过（加全量共 3 次零失败）。
- `xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `grep -rnE "sk-[A-Za-z0-9_-]{8,}|Bearer [A-Za-z0-9._-]{10,}" App/ Packages/MiniMateKit/Sources/ Packages/MiniMateKit/Tests/ || true`：未发现真实 secret/API key；唯一命中为既有测试注释 `RealtimeDecodingTests.swift:663` 的 “Bearer authorization header”。

### 未清零非阻断待办（收口时写入台账候选）
1. `outputLevel` 25 ms 节流在真实渲染量子下可能混叠到约 23.5–25 Hz；Phase 4 暂无消费者，建议 T038 或 US6 实测后决定取消节流或降低阈值。
2. `mergedConversationMetricTurnIDs` 随会话无界增长（每轮 16 B，实际可忽略）；可在 `stopConversation()` 清空。
3. `AudioIO.swift` 与 `SpeechDetectorGate.swift` 的 `import os` 未实际使用，可顺手清理。
4. `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` 被 `.gitignore:22` 的 `debug/` 规则忽略；收口提交时需 `git add -f` 或经用户确认调整忽略规则。
5. T038 真机验收尚未执行，仍需在 iPhone 16 Pro Max 上验证 SC-003 / SC-004 / SC-008，并现场记录 V8 / V3 调参结果。

---

## 真机问题跟进实施与复审记录（partial transcript / `.gitignore` / DEBUG TTS 网络探针）

- **背景**：T038 真机初测发现两个现象：① partial transcript 只保留首个字，final 到达后才显示完整文本；②回答长时间停留在 thinking，指标显示主要等待 TTS 首包。用户批准本轮只做确定性 transcript 修复、修正 `.gitignore` 对 `Screens/Debug` 的误伤，并新增一个 DEBUG-only、根因修复后应移除的临时 TTS 网络探针；探针不弹确认、不提示或展示 API Key。
- **实施/复审通道**：Devin 隔离子代理 `subagent_general`（implementer 与 reviewer 均为隔离上下文；Devin 未暴露更精确的子代理模型名，继承当前会话模型能力；reviewer 按只读红线执行）。本轮未修改 `DoubaoTTSProvider.swift`、`TTSProvider.swift`、`BailianRealtimeSession.swift`、`Package.swift`、`project.pbxproj`、`RuleBasedEmotionStateMachine.swift`、`SettingsView.swift`。
- **复审结束原因**：第 2 轮一致通过，阻断项清零；复审快照 `T_CUR=e57dd6cf06d313b331bbac4fafe113835693f549`（该快照为复审通过时代码树；本复审记录追加发生在快照之后）。

### Follow-up Round 1
- **结论**：需修改。
- **阻断 F-1**：初版 `TTSNetworkProbe` 只用“任意 alignment 事件”作为 batch 完成屏障，且 alignment timeout 后仍复用同一连接；这会把上一 batch 迟到 alignment 错归到下一 batch，并可能虚报 batch/connection 成功，违背生产 `DoubaoTTSProvider` 的「完整 alignment coverage + 至少两个 flushed final」barrier 语义。
- **处置**：implementer 按生产语义根修：按 batch 累积 `alignment.segmentText` 并用 `DoubaoTTSProtocol.alignmentCoverageKey` 判断完整覆盖；成功必须同时满足完整 coverage 与至少两个 flushed final；alignment 缺失/不完整时 batch 失败、保留部分证据、停止复用该连接；summary 增加 planned/attempted/completed 口径；补 split alignment、partial alignment timeout、no alignment 三个确定性反例测试。

### Follow-up Round 2
- **结论**：通过，阻断项 = 0。
- **独立复核要点**：探针与生产 `DoubaoTTSProvider` 的 alignment barrier 语义一致；partial alignment 超时和完全无 alignment 时不会在同一连接发送下一批 text；新增测试精确断言 outbound 帧序列、endReason 与 summary planned/attempted/completed 口径，非假阳性。
- **剩余非阻断建议**：若临时探针继续使用，可在 `endReason` 中进一步区分真实传输/服务端错误与单纯 alignment grace timeout；当前 `error` 字段已保留脱敏后的真实原因，不影响本轮正确性。

### Follow-up 最终验收实测证据（reviewer Round 2 独立复跑）
- `cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`：退出码 0，`259/259 tests`、`37/37 suites` 全过。
- `cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'TTSNetworkProbe'`：退出码 0，`10/10 tests` 通过。
- `xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`：退出码 0，`BUILD SUCCEEDED`。
- `git diff --check`：退出码 0。
- secret regex 扫描仍未发现真实 secret/API key；唯一命中为既有测试注释 `RealtimeDecodingTests.swift:663` 的 “Bearer authorization header”。

### Follow-up 未清零非阻断待办（收口时写入台账候选）
1. T038 真机验收仍未完成；需要用新版 DEBUG 面板运行「TTS 网络探针（临时诊断）」并导出 JSONL，再结合对话指标判断 9.4 s 首包等待根因。
2. TTS 网络探针是临时诊断功能；找到根因并修复后应移除 package runner、App 接线和面板入口。
3. 探针暂未拆分 DNS/TCP/TLS/upgrade 分项，只保留 connect total、ready、first audio、flush final、alignment、错误与汇总指标。

---

## 独立评审与根修闭环记录（Round 1–3，覆盖主执行单 + Manual Turn 修复 + Doubao TTS 半死连接安全重试）

- **审查通道**：隔离单节点只读高思考 `@reviewer`（`gemini-4-neon-high` / Gemini 4 Neon High）
- **实现/修复通道**：隔离单节点 `@implementer`（`gemini-4-neon-medium` / Gemini 4 Neon Medium，因主会话讨论较重且涉及跨模块阻断返工触发隔离实现）
- **闭环结果**：**第 3 轮一致通过，阻断项 = 0**；终审通过快照 `T_CUR=21031410772fe8444612e87035405824da7956ca`（本段复审记录追加于快照之后），`@reviewer` 与 `@implementer` 均已回收。

### Round 1（结论：需修改，6 项阻断 + 6 项非阻断）
- **B-1**：本机实测 `SpeechAnalyzer(modules: [SpeechDetector]).prepareToAnalyze(in:)` 必现不可捕获 `SIGTRAP`（`Cannot create SpeechDetector-only worker; use with a transcriber module`），且 `bestAvailableAudioFormat` 返回 `0 ch, 0 Hz`。→ 阻断纯 `SpeechDetector`-only worker 调用、安全降级 `EnergyVoiceGate` 并透传 `unavailableReason` 至 UI，补齐格式校验与 `makePCMBuffer` 兼容，新增单测。
- **B-2**：`AVAudioEngineIO` 非运行态 `player.play()` ObjC 异常风险、无代际 FIFO 错扣新 turn、`lifecycleLock` 未用及 `start()` 失败漏回滚。→ 抽出跨平台 `PlaybackLaneTracker`（双 lane 代际号）、`player.play()` 前校验 `engine.isRunning`、`cancel(turnID:)` 先停 player、`lifecycleLock -> playbackState` 单向锁序与 `rollbackStartLocked`，新增单测。
- **B-3**：`RealtimeTextConversationEngine` Actor 重入致 `TurnRuntime` 值副本跨 `await` 写回覆盖。→ 改为 `await` 前就地更新 `runtimes[turnID]?.*` 并在恢复后复核 turn 仍活跃，新增单测。
- **B-4**：新轮抢占旧轮 `cleanupSupersededTurn` 未 `await` 且无 turn 隔离，可误杀新轮。→ 同步 `await` 完成旧轮资源清理并补回归测试。
- **B-5**：`muted`/`paused` 违反 PV-2 且 `gateState` 被多处覆写为 `.closed`；静音/暂停/中断/手动停止致形象卡 `.thinking`/`.speaking`。→ 统一 `resolvedClosedGateState()`、`start`/`resume` 严守 PV-2、丢弃路径不调 `endUserSpeechLocally()`、`AvatarScene.stopConversation()` 先停引擎再重置状态，补反例测试。
- **B-6**：补齐 `CODEBASE_MAP.md` `GazeGateDecision`、同步执行单元信息、回写 V3 `SpeechDetector` 实测约束与单测总数（`tasks.md` `T026–T038` 保持未勾选）。
- **非阻断 #1–#5 + #6 缓存清理**：强化 E-3 `< 50 ms` 断言、预取子任务复核 active/cancel、`startConversation()` 继承调试参数、`AppComposition` 复用预校验 `TTSProvider`、`VoiceGateStateMachine.params` 仅在 `preRollDuration` 变化时清预缓冲、清理 `mergedConversationMetricTurnIDs`。

### Round 2（结论：需修改，2 项增量回归）
- **R2-1**：抢占旧轮将 E-2 事件顺序写反且抢占 `.thinking` 误发幽灵 `.assistantSpeechStarted`。→ 拆出 `cleanupSupersededTurnResources(_:)`，先发新轮 `.userSpeechStarted`，仅当 `supersededHadStartedSpeech == true` 时发旧轮 `.assistantSpeechEnded`，修正并补齐 E-2 与 `.thinking` 抢占测试。
- **R2-2**：`.open` 上传期间 `setGazeDecision(.normal ↔ .raised)` 误覆写为 `.closed`。→ 保留 `.open(threshold: currentThreshold())` 并新增零抖动/零丢帧单测。

### Round 3（结论：通过，阻断项 = 0）
- **终轮全量门禁实测**（主会话与 `@reviewer` 均独立复跑）：
  - `cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox` → 退出码 `0`，**288/288 tests（37 suites）全过**（6+32+76+14+24+112+24），无失败、无跳过。
  - `git diff --check` 退出码 `0`；全仓密钥扫描零真实密钥命中；`HEAD` 保持 `19e1f9e`，`tasks.md` `T026–T038` 均保持 `[ ]`。
- **遗留非阻断提示**：沙盒外验收前需运行 `xcodebuild` 复核 `#if os(iOS)` 分支与 App Simulator 编译；`beginUserSpeechLocally` 在 Manual 模式下不可达的 `isNewListeningTurn == false` 极窄竞态备忘待未来接入服务端 VAD 驱动时补齐。
