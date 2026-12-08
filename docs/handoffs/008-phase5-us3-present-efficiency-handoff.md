# 008 Phase 5 US3（T028–T033：有人时体验不变，但更省电）执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `53be0ad`
- **关键基线**：macOS 26 / iOS 26+ SDK、Swift 6.2（严格并发，Swift Testing）；全量单测基线 **720/720（78 suites）**；`Accelerate` 为 Apple 系统框架（零第三方依赖）；前置 T001–T027（除按 R2 门禁跳过的 T024）均已验收收口，`MMPerception.AdaptiveGestureRate` 与 `MMCore.EmissionThrottle` 已在 Phase 2 落地并具备完整纯逻辑单测。
- **拍板决议摘要**：2026-12-08 用户全选推荐项 1A 2A 3A——T029 感知运行中 `tick()` 兜底阈值 `0.025 s`（无摄像头权限保持 60 Hz 单飞行）；T031 `EmissionThrottle(0.1)` + 4 项关键状态变更自动 `force: true`；T032 `vDSP_vfixr16` 原生偶舍入 + `NaN → 0`。

> **红线声明**
> - **开发 / Debug 隐私红线（继承 `AGENTS.md`）**：严禁读取、搜索或引用用户配置的其他模型厂商信息（连厂商名称都不行）；严禁打开、搜索或修改 `MMConversation/Realtime`、`MMConversation/TTS`、`MMConversation/Registry` 目录；T031 仅允许触及厂商无关核心编排引擎 `RealtimeTextConversationEngine.swift` 及其纯逻辑单测 `RealtimeTextEngineTests.swift`。
> - **音频硬件安全红线**：严禁破坏 `AVAudioEngineIO` 已验证的 6 步 VPIO 构图顺序（`AudioEngineStartOrchestrator`）、`ObjCExceptionBridge` 异常隔离、`hardwareLock -> lifecycleLock -> playbackState` 锁序以及 `outputLevelQueue.async` 序列化归零收尾铁律（防句间张嘴卡死）；`playbackBufferDidComplete`（CoreAudio 回调线程）严禁同步获取 `lifecycleLock`。
> - **架构与依赖红线**：严禁引入第三方依赖；严禁改变感知本地性与收音闸门隐私边界；严禁提前修改 Phase 6（T034）的 `ThermalGesturePolicy` `.fair` 阈值。
> - **流程红线**：设计阶段仅创建本执行单；未经用户明确确认验收，不得 `git commit`、不得 `git push`、不得勾选 `specs/008-always-on-power/tasks.md`，不得提前伪造或回写 `research.md` 真机实测数据。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/008-always-on-power/tasks.md` Phase 5 US3（**T028–T033**），在不退化视线跟随、手势识别、口型同步与对话延迟（SC-005）的前提下，消除在场常亮期间的 5 类重复/无效计算：
  1. `T028`：`ARKitPerceptionSource` 接入 `AdaptiveGestureRate`（P-4，覆写 `setGestureRates(ceilingHz:scoutHz:)`）与人脸框有手门控 + Vision 请求对象复用（P-7）；
  2. `T029`：`AvatarScene` 姿态求值合并（D7），记录 `lastPoseEvaluatedAt` 并让 `tick()` 仅在超过兜底间隔未求值时发起；
  3. `T030`：`AvatarScene` `@Observable` 写入去重（`handleIncomingFeatures`、`applyEvaluatedPose`、`tick`、`syncARKitStabilityState`、`processConversationEvent`）与仅调试诊断面板打开门控；
  4. `T031`：`MMConversationTests` 诊断节流单测（假时钟，先写）+ `RealtimeTextConversationEngine` 接入 `MMCore.EmissionThrottle`（D8，连续音频块 ≤ 10 Hz，闸门/连接/轮次变化立即发布）；
  5. `T032`：`MMAudioTests` Float→Int16 批量转换与按需定时器状态单测（先写）+ `AudioIO.swift` 输入 tap 改用 Accelerate/vDSP 批量转换、输出电平定时器按播放启停并严格保持 `outputLevelQueue.async` 0 电平收尾；
  6. `T033`：代码独立复审通过后，由用户在真机（Release）执行 `quickstart.md` 第四节（R4 手势回归、`M_track`/`M_feedback`/`M_answer`、Time Profiler 检查）并回写 `research.md`。
- **选择理由**：主会话已按 008 阶段顺序定题 Phase 5 US3（T028–T033）；前置依赖已逐项核验就绪——`main @ 53be0ad` 工作区干净，T010 `EmissionThrottle`、T012 `AdaptiveGestureRate`、T013 `PerceptionSource.setGestureRates` 协议扩展与 T023 `AvatarScene` 档位下发通道均已落地，不存在前置缺口或阻断冲突。
- **摸底关键发现**：
  1. **Accelerate/vDSP 实测 API 与舍入差异（已在本机 Apple Silicon 实测验证）**：`plan.md` 提到的 `vDSP.convertElements(of:to:rounding:)` 在 Swift Accelerate 中是 `inout [Int16]` 原地 void 重载，直接传 `Int16.self` 会编译失败；改用底层 `vDSP_vclip` + `vDSP_vsmul` + `vDSP_vfixr16` + `withUnsafeTemporaryAllocation` 既零中间 `[Float]` 堆分配，又能从 macOS `MMAudioTests` 跨平台直接单测。实测 `vDSP_vfixr16` 采用 IEEE 754 **偶舍入**（`FRINTN`，`.toNearestOrEven`），与旧 Swift `.rounded()`（远零舍入）仅在精确半整数 `±(k+0.5)/32767` 差 1 LSB（-90.3 dBFS），且对 `NaN` 输出 `0`（避免旧实现误变 `+32767` 满幅爆音）。
  2. **`AVAudioEngineIO` 输出电平定时器按需启停的双重并发陷阱**：① `sampleAndEmitOutputLevel()` 停止定时器时若与并发 `enqueue()` 交错，可能误杀新播放所需的定时器 → 必须在 `lifecycleLock -> playbackState` 下二次核验空闲后再 cancel；② `playbackBufferDidComplete` 在 CoreAudio 回调线程执行（`flush`/`cancel`/`stop` 持 `lifecycleLock` 调 `player.stop()` 时可能同步重入），绝不能同步拿 `lifecycleLock` → 必须统一经 `outputLevelQueue.async` 序列化完成“归零 `yield(0)` + 空闲停表”。
  3. **`AvatarScreen.swift` 的 60 Hz 隐藏耦合点**：`handleIncomingFeatures` 第 983 行将 `@Observable` 的 `latestHeadRotation` 传给 `trackLatencyTracker.observeFacePosition`；T030 将 `latestHeadRotation` 收敛为仅调试面板打开时写入后，第 983 行必须改为直接读取 `@ObservationIgnored` 的 `latestPose.headRotation`，否则关闭调试面板后 `M_track` 采集会失效。此外，`HandGestureClassifier` 中 `faceBox` 仅用于 `matchShush`，P-7 有手门控不影响 `wave`/`heart`/`thumbsUp`，但 R4 真机验收需重点验证抬手即做“嘘”手势的命中率。

### 2. 待用户拍板的决策清单

1. **T029 `AvatarScene` 姿态求值合并（D7）：`tick()` 兜底间隔阈值口径**
   - **1A（推荐）**：当感知运行中（`perceptionTask != nil`）时，`tick()` 仅在距上次求值超过 **`0.025 s`（1.5 帧）**（或首次/时间倒退）且 `poseTask == nil` 时发起兜底求值；当无摄像头权限或感知未运行（`perceptionTask == nil`）时，`tick()` 保持每帧单飞行求值以维持 60 Hz 待机呼吸。理由：`ARSession` 与 `RealityView` 60 Hz 回调无相位锁定且有 ±1–3 ms 抖动，严格 `1/60 s`（16.67 ms）会在相位接近时被抖动击穿、持续产生冗余 `Task`，`0.025 s` 才能在 Time Profiler 下达成真正的 0 冗余 `poseTask`，同时在 ARKit 中断时 1.5 帧内无缝兜底。
   - **1B**：严格按 `research.md` D7 字面值使用 `1.0 / 60.0` 秒阈值且不区分 `perceptionTask == nil`。权衡：存在 60 Hz 相位抖动击穿残留冗余 `poseTask` 与无摄像头时偶发跳帧的风险。*差量：若选 1B，需将下篇 §5.2 与 Step 6 中的 `poseFallbackInterval` 改为 `1.0 / 60.0` 并移除 `perceptionTask == nil` 分支。*

2. **T031 `RealtimeTextConversationEngine` 诊断节流（D8）：关键状态变化防漏机制**
   - **2A（推荐）**：`emitCurrentDiagnostics(force: Bool = false)` 内部以 `EmissionThrottle(minimumInterval: 0.1)` 节流，并自动比对 4 项关键状态 `DiagnosticsKeyState(connectionState, gateState, turnPhase, offlineStatus)`——任一变化即自动视作 `force: true` 立即发布；同时所有非音频块路径（启停、重连、离线切换、静音/视线控制、打断、轮次起止、调参、错误、问候、预置短句）显式传 `force: true`，仅 `processInputChunk` / `processPlaybackInputChunk` 高频每块路径走默认 `force: false`。理由：`processInputChunk` 单一出口同时涵盖 `.stayClosed`/`.forward`（需节流 ≤ 10 Hz）与 `.open`/`.close`（闸门与轮次切变必须 0 延迟发布），自动比对从结构上杜绝漏传 `force: true`。
   - **2B**：仅在各调用点手工传 `force: true`，不在 `emitCurrentDiagnostics` 内做关键状态比对。权衡：约 55 处调用点与 `processInputChunk` 多分支早退更易在后续演进中漏发状态切变。*差量：若选 2B，需移除下篇 §5.4 与 Step 4 中的 `DiagnosticsKeyState` 字段与比对逻辑，改为在 `processInputChunk` 各分支显式追踪状态变化布尔位并传 `force:`。*

3. **T032 `AudioIO.swift` 输入 tap vDSP 批量转换：半整数舍入与 `NaN` 口径**
   - **3A（推荐）**：跨平台抽离 `AudioSampleConverter.floatToInt16`（`vDSP_vclip` + `vDSP_vsmul` + `vDSP_vfixr16` + `withUnsafeTemporaryAllocation` 零中间堆分配），测试矩阵写死与 `Float.rounded(.toNearestOrEven)` 逐样本**比特一致**（与旧 `.rounded()` 远零舍入仅精确半整数 `±(k+0.5)/32767` 差 1 LSB / -90.3 dBFS），越界夹紧至 `[-32767, +32767]`，`NaN` 安全归 `0`。理由：贴合 Apple Silicon `FRINTN` 原生硬件指令、无 DC 偏置、实时音频线程零额外堆分配且消除 `NaN` 满幅爆音风险。
   - **3B**：附加向量指令模拟旧 `.rounded()` 远零舍入并保留 `NaN → +32767`。权衡：增加实时音频回调开销并保留 `NaN` 爆音行为。*差量：若选 3B，需调整下篇 §5.5 实现与 §7.1 测试断言，在 vDSP 流程中补符号半步偏置与 `NaN` 特判。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `AdaptiveGestureRate` | `Packages/MiniMateKit/Sources/MMPerception/AdaptiveGestureRate.swift:23-79` | Phase 2 已落地纯逻辑（默认 `ceiling=12, scout=12, boostHoldDuration=2.0`）；提供 `setRates(ceilingHz:scoutHz:)`、`observeHands(count:at:)`、`effectiveRate(at:)`、`reset()`，T028 直接复用禁止重写 |
| `PerceptionSource.setGestureRates` | `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift:17-27` | 协议已声明 `setGestureRates(ceilingHz:scoutHz:)` 与默认转发实现；`ScriptedPerceptionSource` 沿用默认实现，不改 |
| `ARKitPerceptionSource` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:16-604` | `#if os(iOS)`；当前 `MutableState.gestureRateHz: Double = 12.0`（`:33`）、未覆写 `setGestureRates`；`handleFrame`（`:370-382`）按固定 `gestureRateHz` 调度 Vision；`gestureQueue.async`（`:444-461`）每次新建 `VNDetectHumanHandPoseRequest` 与 `VNDetectFaceRectanglesRequest` 并无条件同时 `perform` |
| `ThermalGesturePolicy` | `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift:4-33` | `.nominal/.fair → 15, .serious → 5, .critical → 0`；**本单不改 `.fair`（留待 Phase 6 T034）** |
| `AvatarScene` 感知姿态求值 | `App/MiniMate/Screens/AvatarScreen.swift:416-438` | `perceptionTask` 每次收到 `PerceptionFeatures` 后立即求值 `stateMachine.pose(at:)` 与 `stateMachine.state` 并无条件写 6 项 `@Observable` |
| `AvatarScene.setDebugPanelPresented` / `refreshPowerDiagnostics` | `App/MiniMate/Screens/AvatarScreen.swift:580-631` | 控制 `isDebugPanelPresented` 与 1 Hz `powerDiagnostics` 轮询；`:625` 使用 `effectiveGestureRateHz` |
| `AvatarScene.applyPowerProfileIfNeeded` | `App/MiniMate/Screens/AvatarScreen.swift:719-759` | US2 已接线调用 `perceptionSource?.setGestureRates(ceilingHz:scoutHz:)`（`:727-730`）并在 `#if os(iOS)` 同步 `effectiveGestureRateHz`（`:732-738`） |
| `AvatarScene.syncARKitStabilityState` | `App/MiniMate/Screens/AvatarScreen.swift:807-845` | 同步 `thermalState`、`effectiveGestureRateHz`、`isSessionInterrupted` 与中断计数增量 |
| `AvatarScene.handleIncomingFeatures` | `App/MiniMate/Screens/AvatarScreen.swift:915-997` | 每 60 Hz 感知帧无条件写 `isFaceTracked`/`isLookingAtScreen`/`latestFacePosition`/`latestFaceSignals`/`detectedHandCount`/`lastGestureDiagnostics`；**`:983` 将 `latestHeadRotation` 传给 `trackLatencyTracker`，必须改读 `latestPose.headRotation`** |
| `AvatarScene.processConversationEvent` / `processConversationReset` | `App/MiniMate/Screens/AvatarScreen.swift:1690-1759` | 对话事件与重置后求值 `pose(at:)` 与 `state` 并无条件写 `@Observable`；`:1705` 在 `showConversationOverlay` 开启时写 `liveAudioLevel` |
| `AvatarScene.tick` | `App/MiniMate/Screens/AvatarScreen.swift:2114-2248` | 60 Hz `SceneEvents.Update` 回调；`:2126-2146` 每帧只要 `poseTask == nil` 就创建新 `Task` 求值姿态；`:2197` 无条件写 `playingAction = renderer.playingAction` |
| `AvatarDebugPanel` 读取面 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:22-39,248-255,281-289,428,811,1009-1012` | 唯一读取 `latestFacePosition`、`latestFaceSignals`、`latestHeadRotation`、`latestEyeTarget`、`detectedHandCount`、`lastGestureDiagnostics`、`powerDiagnostics` 的视图（`effectiveGestureRateHz` 另在 `isRunningStabilityTest` 时传给 `stabilityRecorder`） |
| `EmissionThrottle` | `Packages/MiniMateKit/Sources/MMCore/EmissionThrottle.swift:4-34` | Phase 2 已落地纯逻辑：`init(minimumInterval:)`、`mutating func shouldEmit(at:force:) -> Bool`、`mutating func reset()`（含 `eps = 1e-9`、时间倒退与非有限值保护）；T031 直接复用 |
| `RealtimeTextConversationEngine` (`EngineActor`) | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:4744-4746` | `emitCurrentDiagnostics()` 当前无节流直接调用 `emitDiagnostics(makeDiagnosticsSnapshot())`；`processInputChunk`（`:1336-1633`）与 `processPlaybackInputChunk`（`:1635-1767`）在每块输入音频均调用（~47 Hz）；`markAssistantSpeechStarted`（`:3541`, `:3788`）切换 `.speaking` 时当前未补发诊断 |
| `RealtimeTextEngineTests` 夹具 | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:10-220` | 已有 `EngineManualClock`、`ControlledRealtimeSession`、`SessionFactoryBox`、`FakeAudioIO`、`FakeTTSProvider`、`makeSpeechChunk`/`makeSilenceChunk`、`spinUntil`/`spinUntilAsync` 与 `engine.processedInputChunkCount()`；既有测试无订阅 `engine.diagnostics` 流，全部通过 `currentDiagnostics()` 拉取 |
| `AVAudioEngineIO`（iOS）与 `PlaybackLaneTracker` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:63-273,802-1605` | 锁序 `:815` `hardwareLock -> lifecycleLock -> (playbackState \| leaseCoordinator)`；`start()` `:1013` 常驻启动 40 Hz `outputLevelTimer`；`installInputTap` `:1349-1359` 逐样本转换 Float→Int16 并 `append`；`sampleAndEmitOutputLevel` `:1390-1409`、`scheduleZeroOutputLevelEmission` `:1411-1421`、`playbackBufferDidComplete` `:1423-1438`、`recoverEngineAfterRouteOrInterruption` `:1520-1570` |

#### 3.2 环境与第三方依赖实测陷阱
- **Accelerate `vDSP` API 签名与舍入实测（macOS 26 / Apple Silicon 实测确认）**：
  - `vDSP.convertElements(of:to:rounding:)` 仅有原地 `to: inout [Int16]` 重载，不存在传 `Int16.self` 的返回值重载。
  - `vDSP_vclip` + `vDSP_vsmul` + `vDSP_vfixr16` 可直接作用于 `UnsafeBufferPointer<Float>` 与 `withUnsafeTemporaryAllocation(of: Float.self, capacity: count)`，零中间 `[Float]` 堆分配且无需改 `Package.swift` 链接设置。
  - `vDSP_vfixr16` 为 IEEE 754 偶舍入（`FRINTN`：`0.5 → 0, 1.5 → 2, 2.5 → 2, -0.5 → 0, -1.5 → -2`），且 `NaN` 经 `vDSP_vclip` 后由 `vDSP_vfixr16` 转为 `0`（不触发 trap、不产生 `+32767` 爆音）。
- **沙盒内 `swift test` Clang Module Cache 权限（继承 `HANDOFF_LEDGER.md` §2）**：
  - 沙盒终端运行单测必须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；常规本机终端直接 `swift test`。
- **Swift 6.4 `Swift.Clock` 命名冲突**：引用时钟协议一律显式写 `any MMCore.Clock`。
- **Vision 请求复用防脏结果陷阱**：复用 `VNDetectHumanHandPoseRequest` / `VNDetectFaceRectanglesRequest` 仅限串行 `gestureQueue` 访问；当本帧 `hands.isEmpty` 或 `handler.perform([faceRequest])` 抛错时，**严禁读取 `faceRequest.results`**（否则会读到上一有手帧的陈旧人脸框）。
- **CoreAudio 回调重入锁序与 `outputLevelQueue.async` 序列化归零铁律**：
  - `flush()` / `cancel()` / `stop()` 均在持有 `lifecycleLock` 期间调用 `playerNode.stop()`，CoreAudio 可能同步触发 `playbackBufferDidComplete`；因此 `playbackBufferDidComplete` 仅允许加 `playbackState` 锁，严禁同步加 `lifecycleLock`，归零 `yield(0)` 与空闲停表必须统一派发至 `outputLevelQueue.async` 序列化执行。
  - 所有 `stopOutputLevelTimerIfIdle()` 在 `lifecycleLock -> playbackState` 下必须二次核验仍空闲才 `cancel`，防止与并发 `enqueue()` 竞态误杀新播放定时器。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMAudioTests/AudioSampleConverterTests.swift` | 新增 | T032 先行纯逻辑测试：覆盖 `AudioSampleConverter.floatToInt16`（常规波形、越界夹紧、`±inf`、`NaN`、精确半整数偶舍入、空数组、1024 帧批量）与 `OutputLevelTimerPolicy`（按需启停、0 电平收尾不重复、短缓冲未 tick 结束、双 lane 仅 flush 可打断、中断暂停/恢复、并发再入队防误停） |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 修改 | T032：`import Accelerate`；新增跨平台 `AudioSampleConverter` 与 `OutputLevelTimerPolicy`；`AVAudioEngineIO.installInputTap` 改用 `AudioSampleConverter.floatToInt16`（及 `int16ChannelData` 批量拷贝）；`outputLevelTimer` 改为按播放启停并在 `outputLevelQueue` 上保持严格序列化 0 电平收尾 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | T031 先行纯逻辑测试：新增 `@Suite("008 US3 诊断节流（D8）")`（使用现有 `EngineManualClock` 与 `diagnostics` 流订阅录制器），验证连续音频块 ≤ 10 Hz、闸门/连接/轮次变化立即发布、时间倒退/重启复位与 `currentDiagnostics()` 无节流直读 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | T031：`EngineActor` 接入 `MMCore.EmissionThrottle(minimumInterval: 0.1)` 与 `DiagnosticsKeyState`，改造 `emitCurrentDiagnostics(force: Bool = false)`，高频音频块路径走节流、全部状态/生命周期/配置/轮次路径传 `force: true`，并补齐 `.speaking` 切换立即发布 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | T028：`MutableState` 接入 `AdaptiveGestureRate`，覆写 `setGestureRates(ceilingHz:scoutHz:)`，保留 `setGestureRate(_:)` 等价语义，动态计算 `effectiveGestureRateHz`；Vision 闭包裹入 `gestureQueue` 专属复用请求对象，先执行手部请求、仅 `!hands.isEmpty` 时执行同 handler 人脸框请求 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | T029 + T030：新增 `lastPoseEvaluatedAt` 与 `applyEvaluatedPose(_:state:at:)` 合并姿态求值，`tick()` 在感知运行中仅超 `0.025 s`（1.5 帧）未求值时兜底发起；`handleIncomingFeatures`、`applyEvaluatedPose`、`tick`、`syncARKitStabilityState`、`processConversationEvent` 改为不相等才写；仅调试面板字段门控至 `isDebugPanelPresented`（`trackLatencyTracker` 改读 `latestPose.headRotation`），并在面板打开时即时同步 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁修改** `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift` 或 `HandGestureClassifierTests.swift` 中的 `.fair` 阈值（属 Phase 6 T034）。
- **严禁打开、搜索或修改** `Packages/MiniMateKit/Sources/MMConversation/Realtime/`、`TTS/`、`Registry/` 目录及任何模型厂商配置。
- **严禁修改** `AudioEngineStartOrchestrator` 6 步构图顺序、`ObjCExceptionBridge`、`AVAudioEngineIO.makePlaybackBuffer`、VPIO 配置、`OutputLevelEnvelope` / `OutputLevelSmoother` 既有算法与默认值。
- **严禁修改** `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` 或 `ConversationDebugPanel.swift` 的 UI 结构与文案（现有 UI 已完整承接 `effectiveGestureRateHz`、`powerDiagnostics` 与调试诊断）。
- **严禁修改** `Packages/MiniMateKit/Sources/MMCore/EmissionThrottle.swift`、`Packages/MiniMateKit/Sources/MMPerception/AdaptiveGestureRate.swift`、`Packages/MiniMateKit/Package.swift`（均已满足需求，无需改动）。
- **本施工阶段严禁修改** `specs/008-always-on-power/research.md`、`specs/008-always-on-power/tasks.md`、`docs/CODEBASE_MAP.md`、`docs/HANDOFF_LEDGER.md`（留待用户完成 T033 真机验收确认后统一收口落盘）。

---

### 5. 精确接口与行为契约

#### 5.1 T028：`ARKitPerceptionSource`（`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`）
- **状态替换与公共接口兼容性**：
  - `MutableState` 用 `var adaptiveGestureRate = AdaptiveGestureRate()` 替换 `var gestureRateHz: Double = 12.0`（默认值仍为 `ceilingHz = 12, scoutHz = 12`，未调用 `setGestureRates` 前与历史固定 12 Hz 行为完全一致）。
  - 保留既有只读属性 `public var gestureRateHz: Double`：返回 `state.withLock { $0.adaptiveGestureRate.ceilingHz }`。
  - 新增静态内部辅助 `private static func effectiveGestureRateLocked(_ s: MutableState, at timestamp: TimeInterval) -> Double`：
    ```swift
    let adaptiveHz = s.adaptiveGestureRate.effectiveRate(at: timestamp)
    return ThermalGesturePolicy.effectiveRate(configuredHz: adaptiveHz, thermalState: s.thermalState)
    ```
  - 更新既有只读属性 `public var effectiveGestureRateHz: Double`：
    ```swift
    let now = clock.now.timeIntervalSinceReferenceDate
    return state.withLock { s in
        let evalTime = max(s.lastTimestamp ?? now, now)
        return Self.effectiveGestureRateLocked(s, at: evalTime)
    }
    ```
    （`max(s.lastTimestamp ?? now, now)` 保证正常运行与暂停/空帧期间 2 s 提频保持过期后都能准确回落到巡检频率）。
  - **覆写 `public func setGestureRates(ceilingHz: Double, scoutHz: Double)`**：
    - 锁内调用 `s.adaptiveGestureRate.setRates(ceilingHz: ceilingHz, scoutHz: scoutHz)`；
    - 若 `ThermalGesturePolicy.effectiveRate(configuredHz: s.adaptiveGestureRate.ceilingHz, thermalState: s.thermalState) == 0`，调用 `Self.resetGesturePipelineLocked(&s)`（递增 `gestureResetGeneration`、重置 `adaptiveGestureRate`、`gestureClassifier`、清空 `lastDetectedHandCount`/`lastVisionFaceBox`/`lastVisionFaceBoxAt`/`isFaceCurrentlyTracked`/`pendingGesture` 与全部订阅者的 `recoveredGesture`）。
  - **保留 `public func setGestureRate(_ hz: Double)`**：直接委托 `setGestureRates(ceilingHz: hz, scoutHz: hz)`（完全遵守 `contracts/perception-power.md`：关闭自适应且保留 `005` `setGestureRate(0)` 语义）。
  - **生命周期复位**：`start()`、`stop()`、`handleSessionWasInterrupted(_:)`、`handleSessionInterruptionEnded(_:)` 及热状态回调（当 `effectiveRate(configuredHz: s.adaptiveGestureRate.ceilingHz, thermalState: newState) == 0` 时）均须重置 `s.adaptiveGestureRate.reset()`。
- **调度与回写（P-4）**：
  - `handleFrame` 锁内调度间隔改用 `let effectiveRate = Self.effectiveGestureRateLocked(s, at: timestamp)`；仅当 `effectiveRate > 0 && !s.isVisionInFlight` 且满足 `s.lastVisionDispatchedAt == nil || timestamp - s.lastVisionDispatchedAt! + 1e-9 >= 1.0 / effectiveRate` 时派发。
  - Vision 完成回写锁内守卫条件改为 `ThermalGesturePolicy.effectiveRate(configuredHz: s.adaptiveGestureRate.ceilingHz, thermalState: s.thermalState) > 0`（drop-gesture 恢复锁内同口径）；随后执行：
    ```swift
    s.lastDetectedHandCount = visionResult.hands.count
    s.adaptiveGestureRate.observeHands(count: visionResult.hands.count, at: dispatch.timestamp)
    ```
- **人脸框有手门控与 Vision 请求对象复用（P-7）**：
  - 在 `ARKitPerceptionSource` 实例上增加仅限串行 `gestureQueue` 访问的可选缓存属性：
    ```swift
    // 仅在串行 gestureQueue 上读写，禁止跨队列访问
    private var reusableHandPoseRequest: VNDetectHumanHandPoseRequest?
    private var reusableFaceRectanglesRequest: VNDetectFaceRectanglesRequest?
    ```
  - 在 `gestureQueue.async` 的 `autoreleasepool` 中：
    1. 惰性初始化 `handRequest`（`maximumHandCount = 2`）并复用；
    2. 构造 `VNImageRequestHandler(cvPixelBuffer: boxedPixelBuffer.value, orientation: orientation, options: [:])`；
    3. 仅执行 `try handler.perform([handRequest])`（若抛错返回 `nil`）；
    4. 提取 `let hands = Self.extractHandFrames(from: handRequest.results ?? [])`；
    5. **仅当 `!hands.isEmpty` 时**，惰性获取复用的 `faceRequest` 并在同一个 `handler` 上执行 `if (try? handler.perform([faceRequest])) != nil { faceBox = Self.extractPrimaryFaceBox(from: faceRequest.results ?? []) }`；否则 `faceBox = nil`（**严禁在未执行或失败时读取 `faceRequest.results`**）。
  - 保留既有 1.5 s 遮挡 `lastVisionFaceBox` 缓存与 `!s.isFaceCurrentlyTracked` 清空逻辑不变。

#### 5.2 T029：`AvatarScene` 姿态求值合并（D7，`App/MiniMate/Screens/AvatarScreen.swift`）
- **新增私有状态与常量**：
  - `private static let poseFallbackInterval: TimeInterval = 0.025`（1.5 帧 @ 60 Hz，吸收 ARKit 与 DisplayLink ±1–3 ms 相位抖动）。
  - `@ObservationIgnored private var lastPoseEvaluatedAt: TimeInterval?`（在 `stopPerception()` 与 `handleBackground()` 中复位为 `nil`）。
- **新增共享提交方法 `private func applyEvaluatedPose(_ pose: AvatarPose, state: AvatarState, at evalTime: TimeInterval)`**：
  - 更新 `lastPoseEvaluatedAt = evalTime`、`latestPose = pose`；
  - 去重更新 `currentStateKind`、`currentBaseEmotion`、`currentHeldCue`；
  - 仅在 `isDebugPanelPresented` 为 `true` 时去重更新 `latestHeadRotation`、`latestEyeTarget`；
  - 若 `let cmd = pose.action`，写入 `pendingStateMachineAction = cmd`（`processConversationReset` 后按既有逻辑清空 `pendingStateMachineAction = nil`）。
  - 统一由 4 处求值路径调用：`startPerception()` `perceptionTask`、`processConversationEvent`、`processConversationReset`、`tick()` `poseTask`。
- **`tick()` 兜底求值条件**：
  ```swift
  let needsFallbackPoseEval: Bool = {
      if perceptionTask == nil { return true }
      guard let last = lastPoseEvaluatedAt, now >= last else { return true }
      return (now - last) > Self.poseFallbackInterval
  }()
  if !freezeIdle, poseTask == nil, needsFallbackPoseEval {
      poseTask = Task { [weak self] in
          guard let self else { return }
          let pose = await self.stateMachine.pose(at: now)
          let state = await self.stateMachine.state
          guard !Task.isCancelled else {
              self.poseTask = nil
              return
          }
          self.applyEvaluatedPose(pose, state: state, at: now)
          self.poseTask = nil
      }
  }
  ```
- **边界口径**：
  - 正常 60 Hz 感知运行期间，`perceptionTask` 每 ~16.7 ms 求值并刷新 `lastPoseEvaluatedAt`，`now - last <= 0.025` → `tick()` 发起 0 次冗余 `poseTask`；
  - 无摄像头权限（`perceptionTask == nil`）时，`tick()` 保持每帧单飞行求值，待机呼吸/眨眼保持 60 Hz；
  - 感知运行中遇到 ARSession 短暂中断/丢帧（> 25 ms 无帧）时，`tick()` 自动兜底接管待机动作。

#### 5.3 T030：`AvatarScene` Observable 去重与调试诊断门控（`App/MiniMate/Screens/AvatarScreen.swift`）
- **写前判等去重（不相等才写）**：
  - `handleIncomingFeatures(_ features:)`：
    - `if isFaceTracked != features.isFaceTracked { isFaceTracked = features.isFaceTracked }`
    - `if isLookingAtScreen != features.isLookingAtScreen { isLookingAtScreen = features.isLookingAtScreen }`
    - `latestFacePosition` 与 `latestFaceSignals`：**仅当 `isDebugPanelPresented`** 时执行不相等才写；面板关闭时不写入。
    - `#if os(iOS)` `ARKitPerceptionSource` 分支：
      - `detectedHandCount` 与 `lastGestureDiagnostics`：**仅当 `isDebugPanelPresented`** 时读取 `arkitSource.lastDetectedHandCount` / `arkitSource.lastGestureDiagnostics` 并不相等才写；
      - `syncARKitStabilityState(at: features.timestamp)` 按下方规则精简读取。
    - 非 ARKit / 非 iOS 分支：`thermalState` 不相等才写；仅当 `isDebugPanelPresented || isRunningStabilityTest` 时计算并去重更新 `effectiveGestureRateHz`；仅当 `isDebugPanelPresented` 时将 `detectedHandCount` 归 `0`（不相等才写）。
    - **`M_track` 关键修复**：`:983` `trackLatencyTracker.observeFacePosition(features.facePosition, currentHeadRotation: latestPose.headRotation, at: features.timestamp)`（改读 `@ObservationIgnored latestPose.headRotation`，禁止读 `latestHeadRotation`）。
  - `syncARKitStabilityState(at timestamp:)`：
    - 始终读取 `arkitSource.currentThermalState` 并在 `thermalState != latestThermal` 时更新（供 `currentPowerConditions()` 使用）；
    - **仅当 `isDebugPanelPresented || isRunningStabilityTest`** 时读取 `arkitSource.effectiveGestureRateHz` 并在不相等时更新 `effectiveGestureRateHz`（若此时 `isDebugPanelPresented && powerDiagnostics != nil && powerDiagnostics?.gestureRateHz != latestGestureHz`，同步刷新 `powerDiagnostics?.gestureRateHz = latestGestureHz`，确保 quickstart §四 抬手 `3 Hz ↔ 12 Hz` 瞬时可见）；
    - **仅当 `isRunningStabilityTest`** 时读取 `arkitSource.sessionInterruptionCount` / `thermalSessionInterruptionCount` 并记录中断增量（`startStabilityTest()` 启动时已初始化基线计数，关闭压测时不重复取锁）；
    - `if isFaceTracked, arkitSource.isSessionInterrupted { isFaceTracked = false }`（短路避免无脸时多余取锁）。
  - `tick()`：
    - `let currentPlayingAction = renderer.playingAction; if playingAction != currentPlayingAction { playingAction = currentPlayingAction }`
  - `processConversationEvent(_:generation:)`：
    - `if showConversationOverlay` 内对 `liveAudioLevel` 先 clamp 再 `if liveAudioLevel != clamped { liveAudioLevel = clamped }`。
  - `applyPowerProfileIfNeeded()`：
    - 仅当 `isDebugPanelPresented || isRunningStabilityTest` 时读取 `arkitSource.effectiveGestureRateHz` 并去重更新。
  - `setDebugPanelPresented(_ presented: Bool)` 与 `refreshPowerDiagnostics()`：
    - 当 `presented == true` 时，立即调用私有辅助 `syncDebugOnlyDiagnosticsSnapshot()` 同步 `latestHeadRotation`、`latestEyeTarget` 以及（`#if os(iOS)` `ARKitPerceptionSource` 下）`detectedHandCount`、`lastGestureDiagnostics`、`effectiveGestureRateHz`、`thermalState`（均不相等才写），确保面板打开首帧即显示最新值；
    - `refreshPowerDiagnostics()` 在构建 `PowerDiagnostics` 前，先在 `#if os(iOS)` 下读取 `arkitSource.effectiveGestureRateHz` 并去重同步到 `effectiveGestureRateHz`，确保 1 Hz 轮询在无手回落 2 s 后也能实时反映 `3 Hz`。

#### 5.4 T031：`RealtimeTextConversationEngine` 诊断节流（D8，`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`）
- **新增成员（`EngineActor`）**：
  ```swift
  private struct DiagnosticsKeyState: Equatable {
      let connectionState: ConnectionState
      let gateState: GateState
      let turnPhase: TurnPhase
      let offlineStatus: OfflineConversationStatus
  }

  private var diagnosticsThrottle = EmissionThrottle(minimumInterval: 0.1)
  private var lastEmittedDiagnosticsKeyState: DiagnosticsKeyState?
  ```
- **改造 `emitCurrentDiagnostics(force: Bool = false)`**：
  ```swift
  private func emitCurrentDiagnostics(force: Bool = false) {
      let keyState = DiagnosticsKeyState(
          connectionState: connectionState,
          gateState: gateState,
          turnPhase: turnCoordinator.phase,
          offlineStatus: offlineStatus
      )
      let stateChanged = (lastEmittedDiagnosticsKeyState != keyState)
      let now = clock.now.timeIntervalSince1970
      guard diagnosticsThrottle.shouldEmit(at: now, force: force || stateChanged) else {
          return
      }
      lastEmittedDiagnosticsKeyState = keyState
      emitDiagnostics(makeDiagnosticsSnapshot())
  }
  ```
- **复位边界**：
  - 在 `start(context:)`（含 `startAdaptive`）初始化阶段及 `stop()` 收尾阶段调用 `diagnosticsThrottle.reset(); lastEmittedDiagnosticsKeyState = nil`，确保重连/重启后首次诊断立即发布。
- **调用点精确分流**：
  - **高频音频块路径（保持 `emitCurrentDiagnostics()` 默认 `force: false`，未变更关键状态时严格节流 ≤ 10 Hz，发生闸门/轮次切换时由 `stateChanged` 自动立即放行）**：
    - `processInputChunk`：`:1396`（`isMuted`）、`:1405`（`gazeDecision == .paused`）、`:1434`（`pendingWakeTurn`）、`:1451`（`isFlushingWakeTurn`）、`:1465`（`protectedFirstSetup`）、`:1478`（`!canAcceptTurnInput`）、`:1485`（`inputDiscardDepth > 0`）、`:1499`（`suppressVoiceGateUntil`）、`:1632`（常规 `.stayClosed`/`.open`/`.forward`/`.close` 收尾）；
    - `processPlaybackInputChunk`：`:1643`、`:1657`、`:1670`、`:1693`、`:1734`、`:1766`。
  - **全部非高频状态/控制/轮次/错误/调参路径（显式传 `emitCurrentDiagnostics(force: true)`）**：
    - 生命周期 `start`/`stop`/自适应启停与模式切换（`:612`, `:634`, `:652`, `:669`, `:680`, `:756`, `:4853`, `:4931`, `:4942`, `:4978`, `:5003`, `:5012`, `:5095`, `:5112`, `:5147`）；
    - 外部控制 `setGazeDecision`/`setUserLookingAtScreen`/`setMuted`（`:793`, `:805`, `:826`, `:852`, `:860`, `:866`）；
    - 问候与拦截（`:946`, `:963`, `:967`, `:975`, `:995`, `:1007`, `:1018`, `:1625`, `:4121`）；
    - 指标、调参、调试试播、重置（`:1115`, `:1130`, `:1151`, `:1173`, `:1179`, `:1187`, `:1192`, `:1228`, `:1236`, `:1251`, `:1297`, `:1305`, `:1939`）；
    - 唤醒解除静音、1a/1b 打断、错误、轮次结束、重连、系统中断、离线空转写（`:2228`, `:2254`, `:2625`, `:2654`, `:2748`, `:2787`, `:2820`, `:3126`, `:4052`, `:4102`, `:4198`, `:4215`, `:4254`, `:4390`, `:4423`, `:4428`, `:4451`, `:4655`, `:5297`, `:5309`）；
    - **补齐轮次阶段 `.speaking` 与服务端轮次切换即时发布**：在 `:3541`（filler `markAssistantSpeechStarted` 返回 `true`）、`:3788`（首句音频 `markAssistantSpeechStarted` 返回 `true`）、`:3189`（服务端 `speechStarted` 进入 `.listening`）、`:3208`（服务端 `speechEnded` 进入 `.thinking`）后补 `emitCurrentDiagnostics(force: true)`，确保无音频块输入期间轮次阶段变化仍即时发布。
- **拉取接口不变**：`public func currentDiagnostics() async -> ConversationDiagnosticsSnapshot` 继续直接返回 `makeDiagnosticsSnapshot()`，不经过节流器，保证既有全部测试零破坏。

#### 5.5 T032：`AudioIO.swift` vDSP 批量转换与输出电平定时器按需启停（`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`）
- **新增 `import Accelerate`**（文件顶部，macOS & iOS 均可用）。
- **跨平台 `AudioSampleConverter`（`internal enum`，置于 `#if os(iOS)` 之前）**：
  ```swift
  enum AudioSampleConverter {
      static func floatToInt16(_ source: UnsafeBufferPointer<Float>) -> [Int16] {
          let count = source.count
          guard count > 0, let base = source.baseAddress else { return [] }
          return [Int16](unsafeUninitializedCapacity: count) { dest, initializedCount in
              withUnsafeTemporaryAllocation(of: Float.self, capacity: count) { scratch in
                  guard let scratchBase = scratch.baseAddress,
                        let destBase = dest.baseAddress
                  else {
                      initializedCount = 0
                      return
                  }
                  var low: Float = -1.0
                  var high: Float = 1.0
                  var scale: Float = 32767.0
                  let n = vDSP_Length(count)
                  vDSP_vclip(base, 1, &low, &high, scratchBase, 1, n)
                  vDSP_vsmul(scratchBase, 1, &scale, scratchBase, 1, n)
                  vDSP_vfixr16(scratchBase, 1, destBase, 1, n)
                  initializedCount = count
              }
          }
      }

      static func floatToInt16(_ samples: [Float]) -> [Int16] {
          samples.withUnsafeBufferPointer(floatToInt16)
      }
  }
  ```
- **跨平台 `OutputLevelTimerPolicy`（`internal enum`，置于 `#if os(iOS)` 之前，纯逻辑可测）**：
  ```swift
  enum OutputLevelTimerPolicy {
      struct TickDecision: Sendable, Equatable {
          let levelToEmit: Float?
          let shouldStopTimer: Bool
      }

      /// 是否需要运行 40 Hz 输出电平采样定时器。
      static func shouldRunTimer(isStarted: Bool, isPlaying: Bool, isInterruptedPaused: Bool) -> Bool {
          isStarted && isPlaying && !isInterruptedPaused
      }

      /// 定时器周期回调或空闲停表复核：仍需保持运行时返回 `true`（含尚未发完最后一次 0 电平收尾的窗口）。
      static func shouldKeepTimerAlive(
          isStarted: Bool,
          isPlaying: Bool,
          isInterruptedPaused: Bool,
          didEmitActiveOutputLevel: Bool
      ) -> Bool {
          guard isStarted else { return false }
          return (isPlaying && !isInterruptedPaused) || didEmitActiveOutputLevel
      }

      /// 单次 40 Hz 定时器采样决策（同步更新 smoother 与 active 标志）。
      static func evaluateTick(
          isStarted: Bool,
          isPlaying: Bool,
          isInterruptedPaused: Bool,
          rawLevel: () -> Float,
          smoother: inout OutputLevelSmoother,
          didEmitActiveOutputLevel: inout Bool
      ) -> TickDecision {
          if shouldRunTimer(isStarted: isStarted, isPlaying: isPlaying, isInterruptedPaused: isInterruptedPaused) {
              let smoothed = smoother.process(rawLevel())
              didEmitActiveOutputLevel = true
              return TickDecision(levelToEmit: smoothed, shouldStopTimer: false)
          }
          if didEmitActiveOutputLevel {
              smoother.reset()
              didEmitActiveOutputLevel = false
              return TickDecision(levelToEmit: 0, shouldStopTimer: true)
          }
          return TickDecision(levelToEmit: nil, shouldStopTimer: true)
      }
  }
  ```
- **`AVAudioEngineIO`（`#if os(iOS)`）接线规范**：
  1. **`installInputTap(on:)`（`:1345-1363`）**：
     - `floatChannelData` 分支改用 `samples = AudioSampleConverter.floatToInt16(UnsafeBufferPointer(start: floatChannels[0], count: count))`；
     - `int16ChannelData` 分支改用 `samples = Array(UnsafeBufferPointer(start: intChannels[0], count: count))`。
  2. **定时器启停方法（严格维持 `hardwareLock -> lifecycleLock -> playbackState` 锁序）**：
     - **`start()`（`:1013`）**：移除 `self.startOutputLevelTimerLocked()`！启动时引擎空闲不创建定时器。
     - **新增 `ensureOutputLevelTimerRunningLocked()`**（仅在已持 `lifecycleLock` 时调用）：
       ```swift
       guard outputLevelTimer == nil else { return }
       let shouldRun = playbackState.withLock {
           OutputLevelTimerPolicy.shouldRunTimer(
               isStarted: $0.isStarted,
               isPlaying: $0.tracker.isPlaying,
               isInterruptedPaused: $0.isInterruptedPaused
           )
       }
       guard shouldRun else { return }
       startOutputLevelTimerLocked()
       ```
     - **新增 `stopOutputLevelTimerIfIdle()`**（仅从 `outputLevelQueue` 调用，绝不从 CoreAudio 回调同步调用）：
       ```swift
       lifecycleLock.withLock {
           let keepAlive = playbackState.withLock {
               OutputLevelTimerPolicy.shouldKeepTimerAlive(
                   isStarted: $0.isStarted,
                   isPlaying: $0.tracker.isPlaying,
                   isInterruptedPaused: $0.isInterruptedPaused,
                   didEmitActiveOutputLevel: $0.didEmitActiveOutputLevel
               )
           }
           if !keepAlive {
               stopOutputLevelTimerLocked()
           }
       }
       ```
     - **`enqueue(_:turnID:interruptible:)`（`:1113-1118`）**：成功 `scheduleBuffer` 并启动 `player.play()` 后，在 `lifecycleLock` 内调用 `ensureOutputLevelTimerRunningLocked()`。
     - **`flush()`（`:1123-1150`）、`cancel(turnID:)`（`:1155-1186`）、`interruptionBegan`（`:1466-1487`）**：在 `lifecycleLock` 内完成状态更新后，若 `!OutputLevelTimerPolicy.shouldKeepTimerAlive(...)` 立即调用 `stopOutputLevelTimerLocked()`；释放 `lifecycleLock` 后，若 `shouldEmitZero` 仍调用 `scheduleZeroOutputLevelEmission()`（`outputLevelQueue.async` 序列化 `yield(0)`，铁律不变！）。
     - **`recoverEngineAfterRouteOrInterruption()`（`:1551-1565`）**：恢复播放节点后在 `lifecycleLock` 内调用 `ensureOutputLevelTimerRunningLocked()`（若双 lane 均有待播项则恢复 40 Hz 采样）。
     - **`sampleAndEmitOutputLevel()`（`:1390-1409`）**：委托 `OutputLevelTimerPolicy.evaluateTick(...)`，若有 `levelToEmit` 则先 `outputLevelContinuation.yield(levelToEmit)`，随后若 `decision.shouldStopTimer` 则调用 `stopOutputLevelTimerIfIdle()`（在 `outputLevelQueue` 上先 `yield(0)` 再安全复核停表）。
     - **`playbackBufferDidComplete(in:generation:)`（`:1423-1438`）**：**只加 `playbackState` 锁**，算出 `(shouldEmitZero: Bool, shouldStopTimer: Bool)`（`shouldStopTimer = !s.tracker.isPlaying`）；锁外若 `shouldEmitZero || shouldStopTimer`，派发 `scheduleZeroAndStopTimerIfIdle(emitZero: shouldEmitZero)` 至 `outputLevelQueue.async`：先在仍空闲且 `emitZero` 时 `yield(0)`，再调用 `stopOutputLevelTimerIfIdle()`。
     - **`stop()`（`:1037`）与 `deinit`（`:1573`）**：保持现有 `stopOutputLevelTimerLocked()` 与 `scheduleZeroOutputLevelEmission()` 不变。

#### 5.6 T033：真机回归与 `research.md` 回写口径（代码复审通过后由用户执行）
- 用户在真机（iPhone 16 Pro Max，iOS 26+，**Release** 构建）执行 `specs/008-always-on-power/quickstart.md` 第四节（及可选 Power Profiler 场景 A/B 对比）：
  1. 调试面板验证：场景 A 无手时手势当前采样率 = `3 Hz`；抬手立即升至 `12 Hz`；放下手约 2 s 后回落 `3 Hz`；
  2. R4 手势回归：挥手 / 比心 / 点赞 / 嘘各 10 次（每种 ≥ 8/10），1 分钟日常动作误触发 ≤ 1 次/分钟（重点确认 P-7 下快速抬手做“嘘”手势不漏检）；
  3. 指标回归：`M_track` p50/p90、`M_feedback`、`M_answer` 均不劣于 `research.md` 现有实测值的 110%（SC-005）；
  4. Time Profiler 录制 30 s：确认每帧最多 1 次 `stateMachine.pose(at:)` 调用、音频未播放时无 25 ms 周期定时器唤醒。
- 实测结果由用户反馈并在验收收口阶段回写 `specs/008-always-on-power/research.md`（R4 行与实测结果表）。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1（T032a · 先写测试）：新增 `AudioSampleConverterTests.swift`**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/AudioSampleConverterTests.swift`（新增）
  - 改动要点：按 §7.1 编写 `AudioSampleConverter.floatToInt16`（正例、越界、`±inf`、`NaN`、半整数偶舍入、空数组、1024 样本正弦波与逐样本参考对比）与 `OutputLevelTimerPolicy`（启停、0 电平收尾、短缓冲、双 lane、中断暂停/恢复、防竞态）测试。
  - 最小验证命令：确认编译期因尚未实现新类型而红（TDD 预期），进入 Step 2。

- **Step 2（T032b · 实现 `AudioIO.swift`）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
  - 改动要点：按 §5.5 引入 `Accelerate`，实现 `AudioSampleConverter` 与 `OutputLevelTimerPolicy`，接入 `AVAudioEngineIO.installInputTap` 与按播放启停的输出电平定时器（严格保护 `outputLevelQueue.async` 序列化归零与 `hardwareLock -> lifecycleLock -> playbackState` 锁序）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter MMAudioTests
    cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 3（T031a · 先写测试）：扩充 `RealtimeTextEngineTests.swift` 诊断节流测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - 改动要点：在文件末尾新增 `@Suite("008 US3 诊断节流（D8）")`（复用文件内 `EngineManualClock`、`ControlledRealtimeSession`、`SessionFactoryBox`、`FakeAudioIO`、`FakeTTSProvider`、`makeSilenceChunk`/`makeSpeechChunk`、`spinUntilAsync`），通过 `OSAllocatedUnfairLock<[ConversationDiagnosticsSnapshot]>` 录制 `engine.diagnostics` 流，按 §7.1 覆盖连续静音/语音音频块 ≤ 10 Hz、闸门/连接/轮次变化立即发布、以及 `currentDiagnostics()` 不受节流影响。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "008 US3 诊断节流"`（预期在 Step 4 前因未节流发射超过 10 条而失败，验证测试有效抓手）。

- **Step 4（T031b · 实现 `RealtimeTextConversationEngine.swift` 节流）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：按 §5.4 接入 `EmissionThrottle(minimumInterval: 0.1)` 与 `DiagnosticsKeyState`，完成约 55 处 `emitCurrentDiagnostics` 调用点精确分流，补齐 `.speaking`/服务端轮次切换 `force: true` 与 `start`/`stop` 复位。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter MMConversationTests
    cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 5（T028 · 实现 `ARKitPerceptionSource.swift` 自适应手势与 P-7）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`
  - 改动要点：按 §5.1 将 `MutableState.gestureRateHz` 替换为 `AdaptiveGestureRate`，覆写 `setGestureRates(ceilingHz:scoutHz:)`，保留 `setGestureRate(_:)` 等价委托与 `gestureRateHz` 只读属性，动态计算 `effectiveGestureRateHz`，在 Vision 回调回写 `observeHands(count:at:)`；将 `VNDetectHumanHandPoseRequest` 与 `VNDetectFaceRectanglesRequest` 改为 `gestureQueue` 专属复用实例，先执行手部请求、仅 `!hands.isEmpty` 时在同 handler 执行人脸框请求且失败/无手时不读陈旧 `faceRequest.results`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter MMPerceptionTests
    cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 6（T029 + T030 · 实现 `AvatarScreen.swift` 姿态合并、Observable 去重与调试门控）**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`
  - 改动要点：按 §5.2–§5.3 引入 `lastPoseEvaluatedAt`、`poseFallbackInterval = 0.025` 与 `applyEvaluatedPose(_:state:at:)` 统一 4 处姿态提交，`tick()` 仅在无感知或超过 1.5 帧未求值时兜底发起；`handleIncomingFeatures`、`applyEvaluatedPose`、`tick`、`syncARKitStabilityState`、`processConversationEvent` 改为不相等才写；将 `latestFacePosition`、`latestFaceSignals`、`latestHeadRotation`、`latestEyeTarget`、`detectedHandCount`、`lastGestureDiagnostics` 门控至 `isDebugPanelPresented`（将 `:983` `trackLatencyTracker` 改读 `latestPose.headRotation`），并在 `setDebugPanelPresented(true)` 与 `refreshPowerDiagnostics()` 补齐即时同步。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' -configuration Release build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 7（全量门禁与独立复审闭环，随后交用户执行 T033）**
  - 运行 §7.2 全部门禁命令，确认全量单测全绿、3 个 iOS 模块构建全绿、App Simulator Debug/Release 构建全绿、无禁读目录/隐私越界；
  - 进入 `task-review-loop` 独立只读复审闭环直至零阻断，再向用户交付真机 T033 验收清单（`quickstart.md` 第四节）。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMAudioTests/AudioSampleConverterTests.swift` | 正例 | 1024 样本复合正弦波 Float→Int16 批量转换 | 输出长度 `== 1024`；每个样本与标量 `(max(-1, min(1, x)) * 32767.0).rounded(.toNearestOrEven)` **逐位精确相等**（`diff == 0`） |
| `AudioSampleConverterTests.swift` | 边界 | 精确半整数偶舍入（`±0.5/32767`、`±1.5/32767`、`±2.5/32767`）、`-0.0`、`0.0`、`±1.0`、空数组 | 精确断言 `[-2, -2, 0, 0, 0, 0, 2, 2]`、`±1.0 → ±32767`、空数组返回 `[]` |
| `AudioSampleConverterTests.swift` | 异常反例 | 越界夹紧（`-2.5`、`+3.0`）、`+inf`、`-inf`、`NaN` | `-2.5 / -inf → -32767`；`+3.0 / +inf → +32767`；`NaN → 0`（无崩溃、无 `+32767` 爆音） |
| `AudioSampleConverterTests.swift` | 正例/边界 | `OutputLevelTimerPolicy` 按需启停全生命周期 | 未播放 `shouldRunTimer == false`；入队播放 `shouldRunTimer == true` 且 `evaluateTick` 返回平滑正值、`didEmitActiveOutputLevel == true`、`shouldStopTimer == false`；播完后首次空闲 `evaluateTick` 返回 `levelToEmit == 0`、`shouldStopTimer == true`、`didEmitActiveOutputLevel == false`；二次空闲返回 `levelToEmit == nil`、`shouldStopTimer == true`（零重复 0 电平） |
| `AudioSampleConverterTests.swift` | 边界/兼容回归 | 短缓冲未 tick 即完成；双 lane 仅 flush 可打断；中断暂停与恢复；并发再入队防误停 | 未曾发射过活跃电平时空闲 tick 返回 `levelToEmit == nil` + `shouldStopTimer == true`；`isPlaying == true` 时 `shouldKeepTimerAlive == true`；`isInterruptedPaused == true` 时停表并归零一次，恢复后 `shouldRunTimer == true` |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 | 连续 50 块静音音频（20 ms/块，总计 1.0 s，假时钟逐块推进且 `processedInputChunkCount` 同步） | 启动后 1.0 s 窗口内 `diagnostics` 流总新增发布数 **`<= 10`**（严格满足 ≤ 10 Hz）且 **`>= 9`**（非完全静默） |
| `RealtimeTextEngineTests.swift` | 正例 | 连续语音 `.forward` 上传音频块（20 ms/块 × 30 块 = 0.6 s） | 闸门打开瞬间（`t = 0.02 s` 距上次发射 `< 0.1 s`）**立即**收到 `gateState.isUploading == true && turnPhase == .listening` 快照；随后 0.6 s 内持续 `.forward` 快照增量 **`<= 7`**（≤ 10 Hz） |
| `RealtimeTextEngineTests.swift` | 正例/边界 | 100 ms 节流窗内发生闸门关闭（`.open → .closed`）、轮次进入 `.thinking` / `.speaking` / `.idle`、静音（`.muted`）、暂停（`.paused`）与断连（`.lost`/`.reconnecting`） | 每次关键状态变化均在假时钟仅前进 `0.02 s`（远小于 `0.1 s` 最小间隔）时**立即**在 `diagnostics` 流中出现对应快照，零延迟吞没 |
| `RealtimeTextEngineTests.swift` | 兼容回归 | 节流抑制窗口内调用 `await engine.currentDiagnostics()` 与 `stop()` 后重启 | `currentDiagnostics()` 始终立即返回最新 `latestInputLevelDB` / `uploadedAudioBytes`；`stop()` 后重新 `start()` 立即发布初始连接快照，不受旧节流时间戳阻塞 |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（本机终端；沙盒内追加 CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache 与 --disable-sandbox）
cd Packages/MiniMateKit && swift test --filter "MMAudioTests|MMConversationTests|MMPerceptionTests|MMCoreTests"

# 2. 全量纯逻辑测试（预期 >= 720 tests 全绿，0 失败）
cd Packages/MiniMateKit && swift test

# 3. 三个涉及 #if os(iOS) 改动模块的 iOS 真机架构条件编译验证
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug & Release 无签名构建验证
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' -configuration Debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' -configuration Release build CODE_SIGNING_ALLOWED=NO

# 5. 仓库改动边界与只读基线核查（确认仅命中 §4.1 改动表文件，未改 spec/research/tasks/vendor 目录）
git status
git diff --stat
```

---

### 8. 项目附加产出要求
- **待用户完成 T033 真机验收并确认收口时（本代码实现阶段暂不落盘）**：
  1. 回写 `specs/008-always-on-power/research.md`：更新 R4 状态及实测结果表（场景 A/B 功耗对比、R4 手势回归、`M_track`/`M_feedback`/`M_answer` 回归与 Time Profiler 结论）；
  2. 勾选 `specs/008-always-on-power/tasks.md` 中的 T028–T033；
  3. 同步更新 `docs/CODEBASE_MAP.md`（补充 `ARKitPerceptionSource` 接入 `AdaptiveGestureRate` 与 P-7、`AvatarScene` 姿态求值合并与 Observable 去重、`RealtimeTextConversationEngine` 10 Hz 诊断节流、`AVAudioEngineIO` vDSP 批量转换与按需输出电平定时器）；
  4. 同步更新 `docs/HANDOFF_LEDGER.md`（新增 `[008-phase5-us3]` 关键契约变更与最新单测基线，保持严格 ≤ 100 行）。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表（§4.1）之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽隐私红线、VPIO 构图/锁序、`outputLevelQueue.async` 序列化归零铁律、或只读/隔离红线；
  5. 实测发现新的系统框架或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 2 标准档复审一致通过（阻断项 = 0，非阻断建议 = 0），零修改指纹核验一致。
- **执行通道**：
  - 实施：隔离单节点 `implementer-us3`（Gemini 4 Neon Medium）— 已回收。
  - 复审：隔离单节点只读 `reviewer-us3`（Gemini 4 Neon High，标准档）— 已回收。
- **每轮问题与处置**：
  - Round 1：5 个生产代码文件与 `AudioSampleConverterTests` 零阻断缺陷；仅在 `RealtimeTextEngineTests.swift` 抓出 2 个测试阻断（假时钟 sleeper 注册竞态导致 2/4 偶发失败且步进超过 0.1 s；历史快照扫描导致的假阳性断连断言）与 1 条小建议（`forwardDelta >= 5`），全部由 `@implementer-us3` 根因修复。
  - Round 2：上述 2 项阻断与 1 条建议复核根治，`RealtimeTextEngineDiagnosticsThrottleTests` 独立 5/5 轮 100% 确定性通过，阻断项 = 0，通过。
- **最终门禁实测（基于最终代码）**：
  - 目标单测：`AudioSampleConverterTests` 5/5 + `RealtimeTextEngineDiagnosticsThrottleTests` 4/4（连续 5/5 轮通过）。
  - 全量单测：`729/729`（`80 suites`，基线 720/78 新增 +9 tests / +2 suites；实施员与审查员双验证）。
  - 编译：`MMAudio` / `MMPerception` / `MMConversation` iOS 与 `MiniMate` App Debug/Release（`generic/platform=iOS Simulator`）均 `BUILD SUCCEEDED`。
- **待办**：待用户在真机（iOS 27.2.1，Release）执行 T033（quickstart 第四节：R4 手势回归、按需提频、M_track、M_feedback/M_answer 及场景 A 功耗对比）后回写 `specs/008-always-on-power/research.md` 并验收收口。
