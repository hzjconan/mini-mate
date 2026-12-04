# 003-m2-voice-conversation Phase 8（US6：口型、表情、动作联动）执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `a584d18`
- **关键基线**：Apple Swift 6.4（`swift-tools-version: 6.2`，严格并发）、Xcode 27.0（`27A266a`）、macOS 27.2.0 / iOS 26+（参考真机 iPhone 16 Pro Max）、全量纯逻辑单测基线 **352/352（40 suites）**、3D 资产 Route 1 USDZ（30 骨 / 9 动作 388 帧 + 006 2D 卡通嘴部 `omega_ribbon` / `open_mouth_disc`）
- **拍板决议摘要**：`1A + 2A + 3A`（用户确认全部按推荐项施工：1A `OutputLevelEnvelope` + `OutputLevelSmoother` + 40 Hz 硬件进度采样；2A `ActionTimingResolver` + `SentenceActionSchedule` 流式动态校准；3A `AvatarScene` 队尾合并/残余清理 + 诊断/调试可观测性增强）

> **红线声明**
> - **开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；若确实需要读取，必须每次先向用户说明原因并获得明确同意。
> - **密钥与样本红线**：API Key 仅存 iOS Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志或测试夹具；严禁读取、修改或提交 `Assets/voice-samples/`。
> - **架构红线**：严格遵守宪章 I（陪伴而非镜像：对话只发事件给 `EmotionStateMachine`，不得绕过状态机直接驱动渲染）、宪章 IV（业务层只依赖协议）、宪章 V（纯逻辑先写测试确认失败再实现）、宪章 VI（零第三方依赖）、Swift 6 严格并发与 Swift Testing。
> - **流程红线**：设计阶段仅创建/更新本执行单，不改动任何业务代码、测试、配置或历史产物；未经用户明确确认验收，不得勾选 `tasks.md`/`quickstart.md`、不得更新台账、不得 `git commit` 或 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/003-m2-voice-conversation` 的 **Phase 8: User Story 6 - 口型、表情、动作联动（T053–T055）**，实现说话时 `AudioIO.outputLevel`（≥ 30 Hz）端到端驱动状态机口型层、每句 `<emo>` 贴近该句首块音频开播同步切换（E-3 `< 50 ms`）、`<act>` 按字级时间戳或字符比例在对应音频位置精准触发，并支持真机完成 quickstart 第六节与 SC-009 验收。
- **选择理由**：主会话已定题 Phase 8（US6）。前置依赖已逐项核验满足：`specs/003-m2-voice-conversation/tasks.md` 中 Phase 1–7（T001–T052）已全部完成并勾选；`MMEmotion` 状态机 Step 4 口型层（`RuleBasedEmotionStateMachine.swift:378-389, 862-867`）与 `MMAvatar` 9 动作时间线（`App/MiniMate/Resources/Avatar/minimate.actions.json`）及 006 2D 嘴部体系均已就绪；全量 352/352 单测基线全绿，无未满足前置依赖或阻断冲突。
- **摸底关键发现**：
  1. **T054 口型链路当前完全断路且存在双层 iOS 音频陷阱**：`RealtimeTextConversationEngine` 从未消费 `audioIO.outputLevel`、从未发出任何 `.assistantAudioLevel` 事件；同时 `AVAudioEngineIO.installOutputLevelTap()`（`AudioIO.swift:833-866`）存在三大真机缺陷——iOS `AVAudioNode.installTap` 会被系统静默钳制至 ~100 ms（仅 10 Hz，且即便为 21.3 ms 也会与现有 25 ms 节流形成 42.6 ms / 23.4 Hz 拍频，违背 FR-016 的 ≥ 30 Hz 约束）；tap 位于 `playbackMixerNode` 增益之后，V8 调低 `playbackGain` 会等比压扁口型；线性 `rms * 2.0` 对 `gentle`（Doubao `whispering` 轻声，约 `-30..-24 dBFS`）仅产出 `jawOpen ≈ 0.05..0.10`，低于 006 2D 卡通嘴部 `open_mouth_disc` 显形门槛（`jawOpen >= 0.14`），导致轻声说话几乎不张嘴。
  2. **T053 `<act>` 尚无时序调度且 Doubao 尾块 `marks` 存在空样本分流漏洞**：`RealtimeTextConversationEngine.emitSentencePlaybackEventsIfNeeded()`（`line 2582-2584`）目前在每句首块入队前瞬间把句内全部 `sentence.actions` 一次性倾倒发出，完全忽略 `charOffset` 与 `AudioChunk.marks`（同句多个 `<act>` 还会互相覆盖状态机 `pendingAction`）；且 `DoubaoTTSProvider` 在双 flush alignment barrier 后会产出仅含时间戳的空样本尾块（`samples: []`, `DoubaoTTSProvider.swift:1404-1410`），播放循环需显式区分空样本元数据块与真实音频块，并支持首句流式播放期间在晚到 `alignment` 到达后动态重排尚未触发的动作。
  3. **主界面事件队列防积压与防泄漏细节**：`AvatarScene.startConversationStreamTasks`（`AvatarScreen.swift:807-812`）直接透传 `engine.events` 到串行队列，未像调试注入路径一样在 `.assistantSpeechEnded` / `.userSpeechStarted` 时清理队内残余 `.assistantAudioLevel`，也未合并排队中的相邻口型电平帧；若不处理，高帧率口型流在主线程偶发卡顿时可能产生嘴型滞后，或因滞后电平把已退场状态的嘴重新张开。

### 2. 待用户拍板的决策清单

1. **`AudioIO.outputLevel` ≥ 30 Hz 采样与口型电平映射方案（T054）**
   - **1A（推荐）**：在 `MMAudio` 新增纯逻辑 `OutputLevelEnvelope`（20 ms 窗长、预增益 PCM、`-42 dBFS` 底噪门限至 `-10 dBFS` 满幅的对数映射）+ `OutputLevelSmoother`（快起 `0.65` / 柔落 `0.45` / `< 0.02` 归零），由 `PlaybackLaneTracker` 按硬件 `.dataPlayedBack` 回调锚点推进双 lane 播放进度，在 `AVAudioEngineIO` 中以独立 40 Hz（25 ms）定时器采样发射（移除受 iOS 100 ms 钳制影响的 `playbackMixerNode.installTap`，保留既有 `MachHostTimeMath` / `MachHostTimeThrottle` 兼容既有单测），空闲停发、停止/打断/中断瞬间归 `0`。
     - 理由：真机稳定达到 40 Hz（严守 FR-016 ≥ 30 Hz）；不受 `playbackGain` 缩放影响；轻声 `whispering` 也能清晰跨过 006 2D 嘴部 `jawOpen >= 0.14` 门槛且静音段干脆闭嘴回 `ω`；100% 纯逻辑可在 macOS 确定性单测；无 CoreAudio 实时渲染线程锁/分配风险。
   - **1B**：保留 `playbackMixerNode.installTap`，仅补做 `1 / playbackGain` 增益反补偿、dBFS 映射、下调 `MachHostTimeThrottle` 间隔并在路由恢复时重装 tap。
     - 权衡：代码改动略少，但无法突破 iOS `installTap` 系统级 ~100 ms 缓冲钳制，真机可能仍只有 ~10 Hz 而违背 FR-016，存在真机返工风险。
     - *差量：若选 1B，需对下篇 §4/§5/§6 移除 `OutputLevelEnvelope` 与 `PlaybackLaneTracker` 进度采样扩展，保留 `OutputLevelSmoother`（或简化 dBFS 换算函数），改在 `AudioIO.swift` 的 `installOutputLevelTap()` 中做增益反补偿与降低节流间隔，并在 `recoverEngineAfterRouteOrInterruption()` 补重装 `installOutputLevelTap()`，同时将 §7 中 `PlaybackLaneTracker.rawOutputLevel` 测试替换为 tap 换算函数单测。*

2. **首句流式播放期间 `<act>` 的时间点估算与 Doubao 晚到时间戳校准策略（T053）**
   - **2A（推荐）**：引入纯逻辑 `ActionTimingResolver` + `SentenceActionSchedule`，在 `RealtimeTextConversationEngine` 对每句统一驱动：
     - 预取句（第 2+ 句）：开播前已收齐全部 `AudioChunk` 与 `AudioTimeMark`，直接按时间戳（字/词起止匹配 + 词内单调线性插值 + 标点归后一词起音）确定精准触发时刻；无时间戳时回退 `charOffset / text.count × totalAudioDuration`。
     - 首句流式（第 1 句）：首块音频到达立刻开播（严守 TTS-3，不增加 `M_answer`），先用 `ratio × max(enqueuedDuration, speakableChars × estimatedSecondsPerCharacter)` 启动定时；随着后续 chunk 与 Doubao 尾块 `alignment` 时间戳到达以及流结束锁定精确总时长，对尚未触发的动作实时重算并重排定时器（已触发不重复、句播完兜底补发句尾动作、打断/取消立即作废）。
     - 理由：用户说“转个圈”“挥挥手”等短句几乎都在首句（Sentence 0），动态校准既不牺牲首包延迟，又能充分利用 Doubao 约 0.7 s 内送达的精确字级时间戳，让句中/句后段动作精准落到对应字音上。
   - **2B**：首句流式仅按开播初估静态排程，不随晚到 `marks` 或精确总时长重排（仅预取句使用 `marks`）。
     - 权衡：状态转换略少，但首句中后段 `<act>` 会受固定 0.22 s/字估速误差影响而漂移数百毫秒。
     - *差量：若选 2B，需对下篇 §5.3/§6 Step 3–4 简化 `SentenceActionSchedule`，去掉流式 `update(marks:enqueuedDuration:isComplete:)` 的重算重排逻辑与对应动态校准用例，首句仅按开播估算排程。*

3. **App 事件队列收敛与 US6 调试可观测性范围（助力 T055 / SC-009 真机验收）**
   - **3A（推荐）**：主界面默认不新增任何常驻 UI，仅做两处低成本增强：
     1. `AvatarScene.enqueueConversationItem` 对队列末尾相邻的 `.assistantAudioLevel` 就地合并（消除主线程偶发抖动导致的口型延迟积压），并在 `.userSpeechStarted` / `.assistantSpeechEnded` / `.assistantCueEnded` 入队时清理队内残余 `.assistantAudioLevel`；
     2. `ConversationDiagnosticsSnapshot` 新增带默认值的 `latestOutputLevel: Float = 0`（随既有诊断刷新携带，严禁在 40 Hz 口型回调中触发诊断快照广播），在 `ConversationDebugPanel` 增加只读“实时输出电平”行，并在默认隐藏的 `ConversationDebugOverlay`（底部调试条）顶部状态栏显示当前播放动作与实时口型电平，便于真机录屏同步核对 `<emo>` / `<act>` / 口型。
   - **3B**：仅做 `AvatarScene.enqueueConversationItem` 的队列合并与残余清理，不改动 `ConversationDiagnosticsSnapshot`、`ConversationDebugPanel` 与 `ConversationDebugOverlay`。
     - 权衡：UI/诊断零改动，但真机验收 SC-009 时无法在底部调试条同屏对照当前 `speaking(<emo>)` + `act` + 实时口型电平。
     - *差量：若选 3B，需对下篇 §4.1/§5/§6 Step 5 移除 `ConversationEngine.swift` 的 `latestOutputLevel` 字段、`ConversationDebugPanel.swift` 改动及 `AvatarScreen.swift` 中 `liveAudioLevel` 与 `ConversationDebugOverlay` 文本改动，仅保留 `AvatarScene.enqueueConversationItem` 的队列合并与残余清理。*

---

## 下篇：面向实施方的零歧义施工图

> 下篇严格按推荐组合 **1A + 2A + 3A** 写成无条件分支终态，实施方照图施工即可。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `AudioTimeMark` / `AudioChunk` | `Packages/MiniMateKit/Sources/MMAudio/AudioChunk.swift:21-94` | `AudioTimeMark(text:offsetSeconds:charOffset:)` 与 `AudioChunk(samples:sampleRate:hostTime:marks:)` 及 `.duration`；原样复用不改签名 |
| `MachHostTimeMath` / `MachHostTimeThrottle` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:6-53` | 既有单测 `EnergyVoiceGateTests.outputLevelThrottleUsesMachTimebaseCorrectly` 直接覆盖，**必须保留不可删除或改行为** |
| `PlaybackLaneTracker` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:62-201` | 追踪可打断/不可打断双 lane 队列、代际号与 `remainingInterruptibleDuration(at:)`；既有测试位于 `EnergyVoiceGateTests.swift:329` 与 `BargeInDetectorTests.swift:271`，`enqueue` 新参数必须提供默认值保持 100% 兼容 |
| `AudioIO` 协议与 `FakeAudioIO` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:204-529` | 已有 `var outputLevel: AsyncStream<Float>` 与 `FakeAudioIO.emitOutputLevel(_:)`；测试 mock `OrderRecordingAudioIO`（`RealtimeTextEngineTests.swift:1852`）实现本协议，**本次不改 `AudioIO` 协议签名** |
| `AVAudioEngineIO` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:535-964` | `#if os(iOS)` 单引擎采集/播放实现；锁序铁律 `lifecycleLock -> playbackState`；`installOutputLevelTap`（`lines 833-866`）将被 40 Hz `DispatchSourceTimer` 采样替代 |
| `SentenceAction` / `Sentence` / `SentenceSplitter` | `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:5-36, 118-124, 212-227` | 产出 `Sentence(turnID:index:text:emotion:actions:)`，其中 `SentenceAction.charOffset` 为 `0...text.count` 的 0-based `Character` 偏移，句末孤立 `<act>` 记入 `trailingActions`；原样复用不改 |
| `DoubaoTTSProvider` alignment 产出 | `Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift:1213-1291, 1404-1413` | 音频块按时间窗口携带已到 `marks`，晚到的 `alignment` 经长度保持映射后在流尾通过**空样本元数据块**（`samples: []`, `marks: pendingMarks`）发出；引擎播放循环必须消费该元数据块的 `marks` 且不将其送入 `audioIO.enqueue` |
| `FakeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/TTS/FakeTTSProvider.swift:39-162` | 已支持 `includeWordMarks: Bool` 按字生成 `AudioTimeMark(text:offsetSeconds:charOffset:)`；直接复用 |
| `ConversationDiagnosticsSnapshot` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:111-204` | 新增 `latestOutputLevel: Float = 0`（默认参数保兼容），仅在 `makeDiagnosticsSnapshot()` 读取 |
| `RealtimeTextConversationEngine` / `EngineActor` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:236-302, 403-506, 1788-1946, 2069-2085, 2456-2671, 2900-2921, 3099-3143` | 播放流水线 `playSentence`、事件发送 `emitSentencePlaybackEventsIfNeeded`、全部退场/打断/取消入口与诊断组装；**当前缺失 `outputLevel` 消费循环与 `<act>` 时间调度** |
| `RuleBasedEmotionStateMachine` 口型层与动作 | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:9-10, 319-332, 375-390, 862-867` | 已实现 `.assistantEmotion` 平滑切换、`.assistantAction` 高优先级播放、`.assistantAudioLevel` 严格覆盖 `jawOpen = level * 0.80` / `mouthFunnel = level * 0.35` 并移除 `mouthClose`；既有单测锁死精确系数，**本次不改 `MMEmotion`** |
| `RealityKitAvatarRenderer` & `minimate.actions.json` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:153-164, 445-518, 559` & `App/MiniMate/Resources/Avatar/minimate.actions.json:1-44` | 9 个 `ActionTag` 剪辑齐全；动作播放期间 `applyExpressionWeights` 持续每帧执行，表情与口型可与动作并行；**严禁触碰 `guard playback == nil else { return }`（防骨架飞出铁律）** |
| `AvatarScene` & `ConversationDebugOverlay` | `App/MiniMate/Screens/AvatarScreen.swift:78, 801-821, 1018-1100, 1853-1950` | 消费 `engine.events` 并经串行队列交 `stateMachine`；`ConversationDebugOverlay` 默认关闭（`showConversationOverlay == false`） |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:22-35` | 调试面板“状态与隐私（SC-008）”区展示实时输入电平与上传字节 |

#### 3.2 环境与第三方依赖实测陷阱
- **零第三方依赖**：本任务仅使用系统 `Foundation`、`Dispatch`、`os`、`AVFoundation` 与仓库内 Swift Package 模块；已实测确认 Swift 6.4（`swift-tools-version: 6.2`）严格并发启用。
- **Swift 6.4 `any MMCore.Clock` 命名约束**：严禁裸写 `any Clock`（会与 `Swift.Clock` 歧义报错），所有时钟参数/字段必须显式写 `any MMCore.Clock`。
- **沙盒内 `swift test` 缓存路径**：沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（常规本机终端直接 `swift test`）。
- **iOS `AVAudioEngine` 锁序与 `DispatchSourceTimer` 清理**：`AVAudioEngineIO` 锁序恒为 `lifecycleLock -> playbackState`；`sampleAndEmitOutputLevel()` 只能获取 `playbackState`，严禁获取 `lifecycleLock`，且 `outputLevelContinuation.yield(_:)` 必须在锁外调用；停止定时器时必须先 `setEventHandler {}` 再 `cancel()` 防止释放后回调。
- **006 2D 卡通嘴部门槛**：`build_glb_route1.py:440-443, 797-808` 实测 `open_mouth_disc` 在 `jawOpen = 0.14` 穿出皮肤、`jawOpen >= 0.18..0.20` 清晰显形，`omega_ribbon` 在 `jawOpen >= 0.15` 藏入皮下。因为状态机固定 `jawOpen = level * 0.80`，有效说话音频必须映射至 `level >= 0.25..0.95`（对应 `-42..-10 dBFS` 对数区间），而数字静音与 `< -42 dBFS` 底噪映射为 `0.0` 确保静音段干脆闭嘴回 `ω`。
- **`DoubaoTTSProvider` 尾块元数据与 `FakeTTSProvider` 逐块 `marks` 双形态**：生产 Doubao 常常先吐全部音频块再于末尾吐 1 个 `samples: []` 的元数据块，而 `FakeTTSProvider(includeWordMarks: true)` 会在每个音频块附带该块范围内的 `marks`。`playSentence` 必须同时正确处理两种形态且禁止重复追加首块 `marks`、禁止对 `samples.isEmpty` 块触发 `audioIO.enqueue` 或 `assistantSpeechStarted`。
- **Actor 重入与防泄漏铁律**：`EngineActor` 中绝不跨 `await` 持有 `TurnRuntime` 值副本写回；打断/取消/静音/暂停/断线/停止路径必须在首个 `await` 之前同步执行 `cancelActionSchedule(for:)` 与 `deactivatePlayback(...)`，防止异步清理窗口内定时动作或旧电平泄漏到 `assistantSpeechEnded` 之后；严禁在 40 Hz `processOutputLevel` 中调用 `emitCurrentDiagnostics()`。
- **SwiftUI `@Observable` 防 40 Hz 无效重绘**：`AvatarScene.liveAudioLevel` 仅在 `showConversationOverlay` 为 `true` 时写入实时值（关闭时保持 `0`），确保正常模式下 `AvatarScreen` 零额外视图重绘开销。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift` | 新增 | 纯逻辑 `OutputLevelEnvelope`（20 ms 预增益 PCM 对数包络）与 `OutputLevelSmoother`（非对称快起柔落 + 归零吸附） |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 修改 | 扩展 `PlaybackLaneTracker` 追踪双 lane 包络/暂停偏移与 `rawOutputLevel(at:)`；`AVAudioEngineIO` 改用 40 Hz `DispatchSourceTimer` 采样发射并移除 `playbackMixerNode` tap，停止/打断/中断瞬间归 `0` |
| `Packages/MiniMateKit/Sources/MMConversation/ActionTimingResolver.swift` | 新增 | 纯逻辑 `ActionTimingResolver`（时间戳精确匹配/词内单调插值/标点归下一词/字数比例回退）与 `SentenceActionSchedule`（单句动态排程、到期弹出、尾动作补发） |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | `ConversationDiagnosticsSnapshot` 新增带默认值的 `latestOutputLevel: Float = 0` |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 接入 `outputLevelTask` 转发 `.assistantAudioLevel`（仅活跃播报期、退场安全归 `0`、防泄漏）；重构 `playSentence` 与 `emitSentencePlaybackEventsIfNeeded` 接入 `SentenceActionSchedule`（区分空样本元数据块、支持预取精确定时与首句流式动态校准、全部退场/打断路径同步作废） |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | `AvatarScene.enqueueConversationItem` 合并队尾相邻 `.assistantAudioLevel` 并在结束/开讲新轮时清除残余电平；`ConversationDebugOverlay` 顶部状态行补充显示当前播放动作与口型电平 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | “状态与隐私”区新增只读“实时输出电平”展示行 |
| `Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift` | 新增 | 纯逻辑确定性测试：`OutputLevelEnvelope`、`OutputLevelSmoother`、`PlaybackLaneTracker` 双 lane 电平/暂停恢复/越界与尾缓冲归零 |
| `Packages/MiniMateKit/Tests/MMConversationTests/ActionTimingResolverTests.swift` | 新增 | 纯逻辑确定性测试：`ActionTimingResolver`（时间戳/词内插值/标点/无时间戳比例/单调性/极端反例）与 `SentenceActionSchedule`（动态校准/去重/drain） |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | 新增 US6 集成测试组（T053 时间戳/比例/流式晚到校准/同句多动作/打断取消/E-3 多句情绪切换 + T054 40 Hz 口型透传/静音归零/非播放屏蔽/越界与 NaN 防御/打断与静音零泄漏） |

#### 4.2 明确不做清单（Non-Goals）
- 严禁修改：`MMEmotion`（`RuleBasedEmotionStateMachine.swift`、`expression-presets.json` 及既有 `lipSyncJawOpenScale = 0.80` / `lipSyncMouthFunnelScale = 0.35`）、`MMAvatar`（`RealityKitAvatarRenderer.swift` 尤其防骨架飞出铁律）、`MMPerception`、`MMSecurity`、`MMCore`、`MMProbeCore`、`MMProbeCLI`。
- 严禁修改：`AudioIO` 协议签名、`FakeAudioIO` 公共构造器签名、`MachHostTimeMath`/`MachHostTimeThrottle`、`DoubaoTTSProvider.swift`、`BailianRealtimeSession.swift`、`Persona.swift` / `persona.md`、`SentenceSplitter.swift`、`TagParser.swift`、`Package.swift`、`App/MiniMate.xcodeproj/project.pbxproj`。
- 严禁在主界面新增任何常驻 UI 控件或静音/口型按钮；严禁修改 3D 资产脚本或 `App/MiniMate/Resources/Avatar/`；严禁改动历史执行单或提前勾选任务清单（等用户真机验收 T055 并明确确认收口后再处理）。

### 5. 精确接口与行为契约

#### 5.1 `OutputLevelEnvelope` 与 `OutputLevelSmoother`
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift`
  ```swift
  import Foundation

  /// 预增益 PCM 音频块的离散时间包络（纯逻辑，跨平台可测）。
  public struct OutputLevelEnvelope: Sendable, Equatable {
      public let hopDuration: TimeInterval
      public let levels: [Float]

      public static let defaultHopDuration: TimeInterval = 0.020
      public static let defaultNoiseFloorDB: Float = -42.0
      public static let defaultCeilingDB: Float = -10.0
      public static let empty = OutputLevelEnvelope(hopDuration: defaultHopDuration, levels: [])

      public init(hopDuration: TimeInterval = defaultHopDuration, levels: [Float])

      public var isEmpty: Bool { levels.isEmpty }
      public var trailingLevel: Float { levels.last ?? 0 }

      /// 从 16-bit 单声道 PCM 样本构建预增益对数口型电平包络（每窗映射到 [0, 1]）。
      public static func build(
          samples: [Int16],
          sampleRate: Int,
          hopDuration: TimeInterval = defaultHopDuration,
          noiseFloorDB: Float = defaultNoiseFloorDB,
          ceilingDB: Float = defaultCeilingDB
      ) -> OutputLevelEnvelope

      public static func build(
          from chunk: AudioChunk,
          hopDuration: TimeInterval = defaultHopDuration,
          noiseFloorDB: Float = defaultNoiseFloorDB,
          ceilingDB: Float = defaultCeilingDB
      ) -> OutputLevelEnvelope

      /// 返回偏移时刻 `offset`（秒）对应的包络电平；越界夹紧至首/尾窗，空包络或非有限值返回 0。
      public func level(atOffset offset: TimeInterval) -> Float
  }

  /// 非对称快起柔落口型电平滤波器（40 Hz 采样下约 1–2 帧张口、3 帧柔落回 0）。
  public struct OutputLevelSmoother: Sendable, Equatable {
      public let attackAlpha: Float
      public let releaseAlpha: Float
      public let zeroSnapThreshold: Float
      public private(set) var current: Float

      public init(
          attackAlpha: Float = 0.65,
          releaseAlpha: Float = 0.45,
          zeroSnapThreshold: Float = 0.02
      )

      public mutating func process(_ target: Float) -> Float
      public mutating func reset()
  }
  ```
- **精确计算口径**：
  - `build(samples:sampleRate:hopDuration:noiseFloorDB:ceilingDB:)`：
    - 若 `samples.isEmpty || sampleRate <= 0 || !hopDuration.isFinite || hopDuration <= 0`，返回 `.empty`；
    - `safeNoiseFloor = noiseFloorDB.isFinite ? noiseFloorDB : defaultNoiseFloorDB`，`safeCeiling = (ceilingDB.isFinite && ceilingDB > safeNoiseFloor) ? ceilingDB : (safeNoiseFloor + 32.0)`；
    - `hopSamples = max(1, Int((Double(sampleRate) * hopDuration).rounded()))`；
    - 对每个切片 `[start ..< min(start + hopSamples, samples.count)]`：计算 `norm = Float(sample) / 32768.0` 的 `rms = sqrt(sumSquares / Float(count))`；若 `rms <= 1e-6` 输出 `0`；否则 `db = 20.0 * log10(rms)`，`level = min(1, max(0, (db - safeNoiseFloor) / (safeCeiling - safeNoiseFloor)))`。
  - `OutputLevelSmoother.init`：`attackAlpha` 与 `releaseAlpha` 夹紧至 `[0, 1]`（非有限回退默认），`zeroSnapThreshold` 夹紧至 `[0, 1]`；`process(_ target:)`：非有限目标视作 `0`，目标夹紧至 `[0, 1]`，`alpha = (clamped >= current) ? attackAlpha : releaseAlpha`，`current += (clamped - current) * alpha`，当 `clamped == 0 && current < zeroSnapThreshold` 时吸附 `current = 0`。

#### 5.2 `PlaybackLaneTracker` 与 `AVAudioEngineIO` 扩展
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
  - `PlaybackLaneTracker`（`internal struct`）：
    - `QueuedBuffer` 增加 `let envelope: OutputLevelEnvelope`；`nonInterruptibleOrder` 升级为 `[QueuedBuffer]` 并新增 `nonInterruptibleHeadStartedAt: TimeInterval?` 与 `pausedAt: TimeInterval?`。
    - `enqueue` 保持全部旧调用兼容：
      ```swift
      mutating func enqueue(
          turnID: UUID,
          lane: PlaybackLane,
          duration: TimeInterval = 0,
          envelope: OutputLevelEnvelope = .empty,
          at now: TimeInterval = 0
      ) -> UInt64
      ```
    - 新增方法：
      ```swift
      mutating func pause(at now: TimeInterval)
      mutating func resume(at now: TimeInterval)
      func rawOutputLevel(at now: TimeInterval, tailGraceDuration: TimeInterval = 0.040) -> Float
      ```
    - **行为口径**：
      - `pause(at:)`：若 `pausedAt == nil` 记录 `pausedAt = safeNow`。
      - `resume(at:)`：若存在 `paused`，计算 `delta = max(0, safeNow - paused)`，分别前移非空的 `interruptibleHeadStartedAt` 与 `nonInterruptibleHeadStartedAt`，置 `pausedAt = nil`。
      - `remainingInterruptibleDuration(at:)`：若 `pausedAt != nil`，以 `pausedAt!` 作为有效求值时刻（防中断暂停期剩余时长误衰减）。
      - `rawOutputLevel(at:tailGraceDuration:)`：若 `pausedAt != nil` 返回 `0`；否则分别求两条 lane 在 `now` 的电平取 `max`——对某条非空 lane，`elapsed = max(0, safeNow - (headStartedAt ?? safeNow))`，顺序累加跨过已播完的 `buffer.duration`（保证即便 `.dataPlayedBack` 晚到几毫秒也不卡死在上一块尾窗），落在当前 `buffer` 内返回 `buffer.envelope.level(atOffset: remaining)`；若超出全队列总长且超出量 `<= max(0, tailGraceDuration)` 返回末块 `trailingLevel`，超出宽限则返回 `0`。
      - `clearLanes` / `flushInterruptible` / `resetAll`：同步清理对应 lane 的 `headStartedAt`；`resetAll()` 额外置 `pausedAt = nil`。
  - `AVAudioEngineIO`（`#if os(iOS)`）：
    - `start()`：不再安装 `playbackMixerNode` tap，改为调用 `startOutputLevelTimerLocked()` 启动 25 ms（40 Hz，leeway 2 ms）`DispatchSourceTimer`。
    - `enqueue(_:turnID:interruptible:)`：在进入 `lifecycleLock` 前执行 `let envelope = OutputLevelEnvelope.build(from: chunk)`，入锁后传入 `s.tracker.enqueue(..., envelope: envelope, at: now)`。
    - `sampleAndEmitOutputLevel()`（运行于 `outputLevelQueue`，仅锁 `playbackState`）：
      - 活跃播放且未中断暂停 → `smoothed = s.outputLevelSmoother.process(s.tracker.rawOutputLevel(at: now))`，标记 `didEmitActiveOutputLevel = true`，锁外 `yield(smoothed)`；
      - 非播放或中断暂停且 `didEmitActiveOutputLevel == true` → `outputLevelSmoother.reset()`、`didEmitActiveOutputLevel = false`，锁外 `yield(0)`；
      - 否则静默不发。
    - `flush()` / `cancel(turnID:)` / `stop()` / `playbackBufferDidComplete` / `.interruptionBegan`：在状态翻为非播放或暂停瞬间，若 `didEmitActiveOutputLevel == true`，同步复位 smoother 并清标志，**锁外立即 `yield(0)`**；`.interruptionBegan` 调用 `tracker.pause(at: now)`，`recoverEngineAfterRouteOrInterruption()` 恢复 `engine.isRunning` 后置 `isInterruptedPaused = false` 并调用 `tracker.resume(at: now)`。
    - **兼容性约束**：`AudioIO` 协议、`FakeAudioIO`、`MachHostTimeMath`、`MachHostTimeThrottle` 零破坏改动。

#### 5.3 `ActionTimingResolver` 与 `SentenceActionSchedule`
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMConversation/ActionTimingResolver.swift`
  ```swift
  import Foundation
  import MMAudio
  import MMCore

  /// 句内 `<act>` 字符偏移 → 音频播放偏移（秒）的纯逻辑解析器（T053 / FR-017）。
  public enum ActionTimingResolver {
      /// 优先按 `AudioTimeMark` 字级时间戳解析；无可用时间戳时按 `charOffset / text.count * totalDuration` 回退。
      public static func resolveOffsetSeconds(
          forCharOffset charOffset: Int,
          sentenceText: String,
          marks: [AudioTimeMark],
          totalDuration: TimeInterval?
      ) -> TimeInterval
  }

  /// 单句动作动态排程器：支持预取精确排程与首句流式晚到 `marks` / 精确总时长重算。
  public struct SentenceActionSchedule: Sendable, Equatable {
      public let sentenceText: String
      public let actions: [SentenceAction]
      public let playbackStartedAt: TimeInterval

      public init(
          sentenceText: String,
          actions: [SentenceAction],
          playbackStartedAt: TimeInterval,
          estimatedDuration: TimeInterval,
          marks: [AudioTimeMark] = [],
          enqueuedDuration: TimeInterval = 0,
          isComplete: Bool = false
      )

      public var hasPendingActions: Bool { get }
      public var effectiveDuration: TimeInterval { get }

      /// 增量注入新到达的 `marks` 与累计已入队时长；流结束时置 `isComplete = true` 锁定精确句长。
      public mutating func update(
          marks: [AudioTimeMark],
          enqueuedDuration: TimeInterval,
          isComplete: Bool
      )

      /// 弹出在 `now` 时刻已到点（`targetOffset <= elapsed + tolerance`）的全部未发动作（按原序）。
      public mutating func popDueActions(
          at now: TimeInterval,
          tolerance: TimeInterval = 1e-6
      ) -> [ActionTag]

      /// 返回距离下一个未发动作的等待秒数；全部已发时返回 `nil`。
      public func nextWakeDelay(at now: TimeInterval) -> TimeInterval?

      /// 句子自然播完时兜底排空所有剩余未发动作（按原序）。
      public mutating func drainRemainingActions() -> [ActionTag]
  }
  ```
- **精确边界与单调性口径（`resolveOffsetSeconds`）**：
  1. 空句 `sentenceText.isEmpty` 直接返回 `0`；`textCount = sentenceText.count`；`k = max(0, min(charOffset, textCount))`。
  2. `safeTotal: TimeInterval? = totalDuration.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }`。
  3. 筛选有效时间戳：保留 `mark.charOffset != nil` 且 `mark.offsetSeconds.isFinite && mark.offsetSeconds >= 0` 的项，保持原序做稳定排序（按 `charOffset!` 升序；同 `charOffset` 保留先到者）。
  4. 若存在有效时间戳 `validMarks`：
     - 若 `k >= textCount`：返回 `safeTotal ?? validMarks.last!.offsetSeconds`。
     - 若 `k < validMarks[0].charOffset!`：返回 `validMarks[0].offsetSeconds`（对齐 `<act>` 后第一个发声词，符合 `tag-protocol.md:20`）。
     - 顺序扫描 `i in 0..<validMarks.count`，记 `start = validMarks[i].charOffset!`，`wordLen = max(1, validMarks[i].text.count)`，`end = start + wordLen`，`t0 = validMarks[i].offsetSeconds`：
       - 若 `k == start`：命中该词首，结果为 `t0`；
       - 若 `i < validMarks.count - 1`：记 `next = validMarks[i + 1]`，`nextStart = next.charOffset!`，`nextT = max(t0, next.offsetSeconds)`：
         - 若 `k > start && k < min(end, nextStart)`：词内线性插值 `t0 + (Double(k - start) / Double(max(1, min(end, nextStart) - start))) * (nextT - t0)`；
         - 若 `k >= min(end, nextStart) && k < nextStart`：落在词间标点/空白，结果为 `nextT`（下一发声词起点）；
       - 若 `i == validMarks.count - 1`（末词，涵盖词内与末词之后、句末之前全部位置）：
         - `span = max(wordLen, textCount - start)`，`endTime = max(t0, safeTotal ?? t0)`；
         - 结果为 `t0 + (Double(k - start) / Double(span)) * (endTime - t0)`（严格保证单调不回退）。
  5. 若无有效时间戳：有 `safeTotal` 时返回 `(Double(k) / Double(textCount)) * safeTotal`，否则返回 `0`。
  6. 最终钳位：有 `safeTotal` 时 `min(safeTotal, max(0, result))`，否则 `max(0, result)`。
- **`SentenceActionSchedule` 边界**：
  - `estimatedDuration` 在无精确总时长时回退 `max(safeEstimated, safeEnqueued)`（避免 0 时长导致句中动作在 `t = 0` 误提前触发）；
  - `popDueActions` 只标记已弹出索引，绝不重复发射已触发动作；
  - `update` 后由调用方先执行一次 `popDueActions(at: now)`（若校准后发现目标时刻已过则立即补发），再按 `nextWakeDelay(at: now)` 重建单次 `clock.sleep` 定时任务。

#### 5.4 `RealtimeTextConversationEngine`（`outputLevel` 透传 + `<act>` 时序调度）
- **位置**：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` & `ConversationEngine.swift`
- **`outputLevel` 透传契约（T054 / FR-016）**：
  - 在 `EngineActor.start(context:)` 所有调用 `startInputLoop()` 的 3 处分支同步调用 `startOutputLevelLoop()`；在 `stop()` 中 `outputLevelTask?.cancel(); outputLevelTask = nil`。
  - `processOutputLevel(_ rawLevel: Float)`：
    - 仅当 `isStarted && !isStopping && rawLevel.isFinite` 时处理；`clamped = min(max(rawLevel, 0), 1)`；
    - 仅当 `playbackActive && !repliesHeld && !isMuted && gazeDecision != .paused && !isInterruptedBySystem && turnCoordinator.hasEmittedAssistantSpeechStarted` 时更新 `latestOutputLevel = clamped` 并发出 `.assistantAudioLevel(clamped)`；
    - 非上述条件时置 `latestOutputLevel = 0` 并静默丢弃（严禁向空闲/聆听/思考/静音/暂停态泄漏，严禁在 `assistantSpeechEnded` 后发出）；
    - 严禁在 `processOutputLevel` 内调用 `emitCurrentDiagnostics()`。
  - 统一经私有辅助 `deactivatePlayback(emitZeroIfNeeded: Bool)` 退出播放态：设 `playbackActive = false`，若 `emitZeroIfNeeded && latestOutputLevel > 0` 则置 `latestOutputLevel = 0` 并在发出 `.assistantSpeechEnded` 之前发出一次 `.assistantAudioLevel(0)`；否则仅清 `latestOutputLevel = 0`。覆盖全部退出路径：`finishTurnPlayback`、`executeBargeIn1a`、`executeBargeIn1b`、`interruptActiveTurn`、`cleanupTurnAfterConnectionLoss`、`cleanupSupersededTurnResources`、`stop`。
- **句内 `<emo>` 与 `<act>` 播放契约（T053 / FR-017 / E-3）**：
  - `emitSentencePlaybackEventsIfNeeded(turnID:sentence:)` 仅在每句首个**非空音频块**（`!chunk.samples.isEmpty && chunk.sampleRate > 0`）即将入队前执行一次：置 `playbackActive = true` → 首句发 `.assistantSpeechStarted` → 发 `.assistantEmotion(sentence.emotion)`；**不再同步遍历发出 `sentence.actions`**。
  - 预取句（`prefetched != nil`）：分离 `audioChunks`（非空样本且 `sampleRate > 0`）与 `allMarks = prefetched.chunks.flatMap(\.marks)`；若 `audioChunks.isEmpty` 直接返回 `.completed`；以 `totalDuration = sum(audioChunks.duration)`、`isComplete = true` 在首块入队前初始化 `SentenceActionSchedule`，播完后若轮次仍活跃执行 `completeSentenceActionSchedule` 排空句尾未发动作。
  - 流式句（`prefetched == nil`）：
    - 遇到空样本元数据块（`chunk.samples.isEmpty || chunk.sampleRate <= 0`）：不触发 `assistantSpeechStarted` / `assistantEmotion` / `audioIO.enqueue`；若 `!chunk.marks.isEmpty`，已开播则调用 `updateSentenceActionSchedule` 动态重排，未开播则暂存 `pendingEarlyMarks` 待首音频块合并。
    - 首个非空音频块：`secondsPerChar = config.bargeInParams.estimatedSecondsPerCharacter > 0 ? config.bargeInParams.estimatedSecondsPerCharacter : 0.22`，`estimatedTotal = max(chunkDuration, Double(Self.speakableCharacterCount(sentence.text)) * secondsPerChar)`，入队前初始化 `SentenceActionSchedule`（合并 `pendingEarlyMarks + chunk.marks`，不重复注入首块 `marks`）。
    - 后续非空音频块：入队后累加 `enqueuedSoFar`，当 `!chunk.marks.isEmpty` 或 `enqueuedSoFar` 超出旧估算时调用 `updateSentenceActionSchedule`。
    - TTS 流正常结束且已开播：调用 `updateSentenceActionSchedule(marks: [], enqueuedDuration: enqueuedSoFar, isComplete: true)` 锁定精确总时长，再等待 `waitForTurnPlaybackEndCancellable`；结束后若轮次仍活跃调用 `completeSentenceActionSchedule`。
  - **取消/打断硬保证**：`cancelActionSchedule(for: turnID)` 递增 `actionScheduleGeneration`、取消 `actionScheduleTask`、清空 `actionSchedule`，在 `executeBargeIn1a`、`executeBargeIn1b`、`interruptActiveTurn`、`cleanupTurnAfterConnectionLoss`、`cleanupSupersededTurnResources`、`stop` 的**首个 `await` 之前**及 `cancelRuntimeAndPlayback` 内同步执行；定时器回调 `fireScheduledActionsIfDue(turnID:generation:)` 入口校验 `isStarted && !isStopping && playbackActive && turnCoordinator.isActive(turnID) && runtime.actionScheduleGeneration == generation`。
  - **兼容性约束**：`charOffset == 0` 且无 `marks` 的动作在 `startSentenceActionSchedule` 中经 `popDueActions(at: start)` 立即同步发出；`FakeAudioIO(simulatedPlaybackDelay: .zero)` 下 `waitForTurnPlaybackEnd` 立即返回并经 `completeSentenceActionSchedule` 排空动作；所有 352 个既有单测保持 100% 通过且无需改写既有断言。

#### 5.5 `AvatarScene` 队列收敛与调试显示
- **位置**：`App/MiniMate/Screens/AvatarScreen.swift` & `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
- `AvatarScene.enqueueConversationItem(_ item:)`：
  - 若 `item` 为 `.event(.userSpeechStarted)` / `.event(.assistantSpeechEnded)` / `.event(.assistantCueEnded)`：先移除 `pendingConversationItems` 中全部 `.event(.assistantAudioLevel)`，再追加 `item`；
  - 若 `item` 为 `.event(.assistantAudioLevel)` 且 `pendingConversationItems.last` 为 `.event(.assistantAudioLevel)`：就地覆盖队尾元素（严格不跨越非电平控制事件，保持与 `assistantEmotion` / `assistantAction` / `assistantSpeechEnded` 的相对顺序）。
- `AvatarScene` 新增 `private(set) var liveAudioLevel: Float = 0`：仅在 `showConversationOverlay` 为 `true` 时于 `processConversationEvent` 更新（`.assistantAudioLevel` 写夹紧值，`.userSpeechStarted` / `.assistantSpeechEnded` / `.assistantCueEnded` 与 `resetConversationState` 归 `0`）；在 `ConversationDebugOverlay` 头部状态行显示 `动作:\(action.rawValue)`（`playingAction != nil`）与 `口型:\(String(format: "%.2f", scene.liveAudioLevel))`（`.speaking` 或 `liveAudioLevel > 0`）。
- `ConversationDebugPanel` 在“状态与隐私（SC-008）”区紧跟“实时输入电平”新增 `LabeledContent("实时输出电平", value: String(format: "%.2f", scene.conversationDiagnostics.latestOutputLevel))`。

### 6. 原子化施工步骤（自底向上，严格遵守宪章 V：测试先行）

- **Step 1：`MMAudio` 口型包络与平滑器（测试先行 → 实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/OutputLevelMeterTests.swift`（新增）、`Packages/MiniMateKit/Sources/MMAudio/OutputLevelMeter.swift`（新增）
  - 改动要点：
    1. 先写 `OutputLevelMeterTests.swift` 覆盖 `OutputLevelEnvelope`（静音/底噪/轻声 `-30 dBFS`/正常 `-20 dBFS`/满幅/多窗偏移/越界与非法参数）、`OutputLevelSmoother`（快起/柔落/零点吸附/NaN 防御/reset）与 `PlaybackLaneTracker.rawOutputLevel(at:)`（先用占位或编译失败确认测试先行）；
    2. 实现 `OutputLevelMeter.swift`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter OutputLevelMeterTests
    ```

- **Step 2：`MMAudio` `PlaybackLaneTracker` 与 iOS `AVAudioEngineIO` 40 Hz 采样器**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`
  - 改动要点：
    1. 扩展 `PlaybackLaneTracker` 双 lane 包络存储、`pause(at:)`、`resume(at:)` 与 `rawOutputLevel(at:tailGraceDuration:)`（保持既有 `enqueue` 默认参数 100% 兼容）；
    2. 在 `AVAudioEngineIO`（`#if os(iOS)`）中用 40 Hz `DispatchSourceTimer` 替代 `installOutputLevelTap()`，按 §5.2 在 `enqueue` 锁外构建包络、在 `flush`/`cancel`/`stop`/`playbackBufferDidComplete`/`.interruptionBegan` 锁外立即归 `0`，在 `recoverEngineAfterRouteOrInterruption` 恢复 tracker 时间基；保留 `MachHostTimeMath` / `MachHostTimeThrottle` 不变。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter MMAudioTests
    cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 3：`MMConversation` `ActionTimingResolver` 与 `SentenceActionSchedule`（测试先行 → 实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/ActionTimingResolverTests.swift`（新增）、`Packages/MiniMateKit/Sources/MMConversation/ActionTimingResolver.swift`（新增）
  - 改动要点：
    1. 先写 `ActionTimingResolverTests.swift` 覆盖精确词首、词内单调插值、词间标点归后词、末词之后单调插值（含多标点尾）、句首/句末 `charOffset`、无时间戳字数比例回退、缺失 `charOffset` 的脏 mark 过滤、以及 `SentenceActionSchedule` 动态校准/去重/drain；
    2. 实现 `ActionTimingResolver.swift`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter ActionTimingResolverTests
    ```

- **Step 4：`MMConversation` `RealtimeTextConversationEngine` 接入 `outputLevel` 透传与 `<act>` 时序调度（测试先行 → 实现）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`、`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`、`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：
    1. 先在 `RealtimeTextEngineTests.swift` 追加 US6 确定性集成测试（使用 `EngineManualClock`、`FakeAudioIO`、`FakeTTSProvider` 与自定义流式元数据测试替身，验证按时间戳/比例/流式晚到校准/同句多动作/打断取消、多句 `<emo>` E-3 切换、`outputLevel` ≥ 30 Hz 透传、静音归零、非播放屏蔽与打断零泄漏）；
    2. 在 `ConversationEngine.swift` 为 `ConversationDiagnosticsSnapshot` 新增 `latestOutputLevel: Float = 0`；
    3. 按 §5.4 改造 `RealtimeTextConversationEngine.swift`，补全 `outputLevelTask`、`deactivatePlayback`、`cancelActionSchedule`、`startSentenceActionSchedule`/`updateSentenceActionSchedule`/`completeSentenceActionSchedule`/`fireScheduledActionsIfDue` 与 `playSentence` 双路径空块过滤。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter "ActionTimingResolverTests|RealtimeTextEngineTests"
    ```

- **Step 5：App 层队列防积压、残余清理与调试可观测性**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：
    1. 按 §5.5 更新 `AvatarScene.enqueueConversationItem` 实现队尾 `.assistantAudioLevel` 合并与结束/新轮残余清理；
    2. 更新 `AvatarScene.liveAudioLevel`、`ConversationDebugOverlay` 与 `ConversationDebugPanel`。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言与真实 `Task.sleep` 竞态）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Tests/MMAudioTests/OutputLevelMeterTests.swift` | 正例 | 24 kHz 合成 PCM：静音、`-30 dBFS` 轻声（`whispering` 量级）、`-20 dBFS` 正常语音、`-10 dBFS` 强音、前后半段语音+静音切换 | 静音 `== 0.0`；`-30 dBFS` 落于 `0.35...0.40`（`jawOpen >= 0.28 > 0.14`）；`-20 dBFS` 落于 `0.66...0.72`；`-10 dBFS == 1.0`；两段拼接包络前段 `> 0.5`、后段精确 `== 0.0` |
| `Tests/MMAudioTests/OutputLevelMeterTests.swift` | 正例 | `OutputLevelSmoother` 非对称快起柔落与归零吸附 | `0 → 1` 首帧精确 `== 0.65`；随后连续输入 `0` 按 `0.55` 衰减并在跌破 `0.02` 时精确吸附 `== 0.0`；`reset()` 立即归 `0` |
| `Tests/MMAudioTests/OutputLevelMeterTests.swift` | 正例 | `PlaybackLaneTracker.rawOutputLevel(at:)` 多块跨边界推进、双 lane 取 `max` 与中断 `pause`/`resume` | 块 0→块 1 无缝跨边界读到块 1 首窗；双 lane 同时在播取精确最大值；`pause(at:)` 期间 `rawOutputLevel == 0` 且 `remainingInterruptibleDuration` 冻结；`resume(at:)` 后时间基精确前移 |
| `Tests/MMAudioTests/OutputLevelMeterTests.swift` | 边界/异常反例 | 空样本、`sampleRate <= 0`、`NaN`/`±inf`、负偏移、超出总长 40 ms 宽限、`flush`/`cancel` 清零 | 非法输入返回 `.empty` / `0.0` 不崩溃；所有输出严格有限且 `∈ [0, 1]`；超尾宽限 `> 0.04 s` 返回 `0.0`；`flushInterruptible()` 后立刻 `== 0.0` |
| `Tests/MMConversationTests/ActionTimingResolverTests.swift` | 正例 | 词级 `AudioTimeMark` 精确匹配、词内插值、词间逗号归下一发声词、末词后多标点尾单调插值 | 词首精确等于 `mark.offsetSeconds`；词内精确等于线性插值；标点位精确等于下一词 `offsetSeconds`；遍历 `k = 0...text.count` 严格满足 `t(k) <= t(k + 1)` 且 `t(text.count) == totalDuration` |
| `Tests/MMConversationTests/ActionTimingResolverTests.swift` | 正例 | 无 `marks` 或全部 `mark.charOffset == nil` 回退字数比例 | `charOffset == 0` 得 `0`；`k / text.count * totalDuration` 误差 `< 1e-9` |
| `Tests/MMConversationTests/ActionTimingResolverTests.swift` | 边界/异常反例 | 空句、负/越界 `charOffset`、`totalDuration <= 0` 或 `NaN`、乱序/重叠 `marks`、`SentenceActionSchedule` 动态校准不重发与 `drain` | 全部返回有限值 `∈ [0, totalDuration]`；已弹出动作调用 `update` / `popDueActions` / `drainRemainingActions` 后绝不重复返回 |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 | T053 预取句（含 `marks`）与无 `marks` 句：句中 `<act>` 精确延迟至目标时刻触发；同句多 `<act>` 按各自位置分时触发 | 推进 `ManualClock` 至目标前 10 ms 时 `count(of: .assistantAction(.spin)) == 0`，推进跨过目标时刻后精确 `== 1` 且时间戳匹配目标误差 `< 1e-6`；同句双动作分别在各自时刻各发 1 次且有序 |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 | T053 首句流式 + Doubao 形态尾块空样本 `marks` 动态校准（TTS-3 不阻塞首块播放） | 首块入队立即发 `assistantSpeechStarted` + `assistantEmotion`；空样本元数据块不增加 `audioIO.enqueuedItems.count`；尾块 `marks` 到达后将未触发动作重排到精确 `mark.offsetSeconds` 并仅触发 1 次 |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 | T054 `AudioIO.outputLevel` 40 Hz 透传、静音段 `0` 闭嘴、自然播完自动补 `0`（若末值 `> 0`）且严守事件序 | 1 s 内注入 40 帧（25 ms 步长）全部转发且 `>= 30` 帧位于 `assistantSpeechStarted` 与 `assistantSpeechEnded` 之间；中间 `0.0` 原样透传；非零收尾时 `assistantSpeechEnded` 前必见 `.assistantAudioLevel(0)` |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 异常反例 | T053/T054 播放中途 1a 声学打断 / 1b 停口令 / `interrupt()` / `setMuted(true)` / `stop()` | 未到点的 `<act>` 推进时钟后永久 `== 0` 次发射；退场后继续向 `FakeAudioIO` 注入非零 `outputLevel`，`assistantSpeechEnded` 之后新增 `.assistantAudioLevel` 精确 `== 0`；越界 `1.8` / `-0.3` 夹紧 `[0, 1]`，`NaN` / `inf` 丢弃 |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 兼容回归 | 非播放态（Idle/Listening/Thinking/Paused/Muted）注入 `outputLevel`；既有 352 项全量单测回归 | 非播放态发射 `.assistantAudioLevel` 精确 `== 0`；既有全量单测无一改断言且全绿 |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（沙盒内须加缓存环境变量与 --disable-sandbox；本机终端可直接 swift test）
cd Packages/MiniMateKit && swift test --filter "OutputLevelMeterTests|ActionTimingResolverTests|RealtimeTextEngineTests"

# 2. 全量纯逻辑单测（验证 352 既有 + 新增全部通过）
cd Packages/MiniMateKit && swift test

# 3. iOS 单模块条件编译（覆盖 #if os(iOS) 分支，含 AVAudioEngineIO 40 Hz 定时器）
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. iOS App 模拟器无签名全量编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 隐私与仓库状态核查（确认无密钥泄露、无越界改动）
git status
```

#### 7.3 T055 真机验收步骤（代码与单测门禁全绿、复审通过后由用户真机执行）
1. 使用 `./scripts/deploy-ios.sh` 编译安装到 iPhone 16 Pro Max；可选在调试面板开启“主界面底部对话调试条”（默认关闭）辅助同屏观察 `speaking(<emo>)` + 当前动作 + 实时口型电平。
2. 按 `specs/003-m2-voice-conversation/quickstart.md` 第六节执行：
   - **口型同步（FR-016）**：正常音量与调低 `playbackGain`（如 `0.45`）下分别听取开心与轻声温柔（`gentle`）回复，确认说话时嘴部随音节平滑开合、句间静音段干脆闭嘴回 `ω`，打断/结束无张嘴残留。
   - **动作定位（FR-017）**：分别说“笑一个”“转个圈”“挥挥手”，确认“笑一个”切开心表情、“转个圈”“挥挥手”在对应说话位置执行 `.spin` / `.wave` 且动作期间口型与表情持续同步不中断。
   - **SC-009（10 轮连续对话）**：连续聊 10 轮涵盖多种语气/情绪话题，逐句核对表情与 TTS 语气一致性，确认不一致句数 `≤ 1` 句，并将结果反馈以供收口写入 `specs/003-m2-voice-conversation/research.md`。

### 8. 项目附加产出要求（仅在用户明确确认验收进入收口时一并落盘）
- 勾选 `specs/003-m2-voice-conversation/tasks.md` 中 `T053`、`T054`、`T055`，以及 `specs/003-m2-voice-conversation/quickstart.md` 中的 `SC-009`。
- 将 T055 真机实测结果与 SC-009 记录写入 `specs/003-m2-voice-conversation/research.md`。
- 同步更新 `docs/CODEBASE_MAP.md`：
  - §1 模块职责表：`MMAudio` 补充 `OutputLevelEnvelope` / `OutputLevelSmoother`（40 Hz 预增益包络输出电平）；`MMConversation` 补充 `ActionTimingResolver` / `SentenceActionSchedule` 与 `outputLevel → assistantAudioLevel` 转发；`App/MiniMate/Screens/` 补充 `AvatarScene` 口型队列合并与调试条动作/口型展示。
- 同步更新 `docs/HANDOFF_LEDGER.md`：记录 `[003-m2-phase8-us6]` 契约变更、真机验收结果、最新单测总数基线及实测新陷阱（iOS `installTap` 100 ms 钳制与预增益对数包络方案）。

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、只读或隔离红线；
  5. 实测发现新的第三方库或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->


---

## 复审闭环记录（Task Review Loop）

- **实施通道**：隔离单节点 `implementer`（模型：`gemini-4-neon-medium` / Gemini 4 Neon (Medium)）
- **复审通道**：隔离只读高思考单节点 `reviewer`（模型：`gemini-4-neon-high` / Gemini 4 Neon (High)）
- **闭环结果**：**2 轮一致通过**（阻断项 = 0，非阻断建议 = 0，无未决分歧，已回收全部节点）

### Round 1（需修改：3 阻断 + 3 非阻断）
1. **阻断 #1（US6 集成测试并发竞态）**：`RealtimeTextEngineTests` 推进 `EngineManualClock` 前未等齐入队与 `clock.sleep` waiter 注册，且 40 Hz 推送在 `bufferingNewest(8)` 下丢帧，独立 5 连跑失败。
   - **修复**：`EngineManualClock` 增加 `activeWaiterCount`/`hasWaiter(near:tolerance:)` 确定性观测，全部 `clock.advance` 前 `spinUntil` 等齐入队与 waiter；40 Hz 用例逐有效帧确认消费；`TurnRuntime` 增加 `actionScheduleTargetTime` 避免同目标时刻无谓取消重建定时器。
2. **阻断 #2（静音/暂停首个 `await` 前未同步作废调度 + 缺守卫）**：`setGazeDecision(.paused)` / `setMuted(true)` 在 `await stopStopPhraseWindow()` 之后才清理调度，且 `fireScheduledActionsIfDue` 缺完整状态守卫。
   - **修复**：在首个 `await` 前同步执行 `cancelActionSchedule` 与 `deactivatePlayback`；新增 `canEmitPlaybackSyncEvents` 守卫全部 4 处排程/触发入口；新增 `StopSuspendingPhraseRecognizer` 回归测试覆盖挂起窗口零动作泄漏与同步归零。
3. **阻断 #3（`AVAudioEngineIO` 锁外多线程 `outputLevelContinuation.yield` 乱序竞态）**：`sampleAndEmitOutputLevel` 与其他线程归零并发 `yield` 可能导致句间静音期嘴部卡在张开态。
   - **修复**：新增 `scheduleZeroOutputLevelEmission()` 将全部归零序列化至 `outputLevelQueue.async`，锁内复查非播报/暂停态后再锁外 `yield(0)`，严格保持 `lifecycleLock -> playbackState` 锁序。
4. **3 项非阻断建议全采纳**：清理 `AvatarScreen.injectConversationEvent` 冗余队列清理；修正 `RealtimeTextEngineTests` 句 2 注释；补齐晚到 `marks` 重排至已过时刻立即补发测试及 1a 声学打断测试。

### Round 2（通过：0 阻断 + 0 非阻断）
- 零修改指纹校验一致，Round 1 全部 3 项阻断与 3 项非阻断逐条复核根治、无新引入回归。
- **最终全量门禁实测**：
  - `swift test --disable-sandbox --filter "us6"` 连续 10 次复跑：**10/10 全绿**（每次 5/5 passed）；
  - `swift test --disable-sandbox` 全量纯逻辑单测：**368/368 tests in 42 suites passed**（零跳过、零失败）；
  - `xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`；
  - `xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`；
  - `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`：`** BUILD SUCCEEDED **`。
