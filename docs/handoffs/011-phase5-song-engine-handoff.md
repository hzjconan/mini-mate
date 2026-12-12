# 011 Phase 5 / 引擎演唱入口族与 ScriptedContextTracker 泛化执行单

- **状态**：已验收完成（1A/2A/3A/4A，全量 `swift test` 与 iOS Simulator `xcodebuild` 均已通过）
- **Git 基线**：`main` @ `a975ce1`（011 Phase 1–4 均已完成、验收并收口提交）
- **前置依赖核验**：
  - `specs/003-m2-voice-conversation/contracts/conversation-engine.md`：已冻结 011 增补接口签名 `performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult`、`waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome?`、`setSongComposing(_ composing: Bool)`、`performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult`（S-1、S-2）。
  - `specs/011-singing/contracts/song-performance.md`：已冻结 SP-1–SP-10、CX-S1–CX-S5 与固定说明脚本 SN。
  - `Packages/MiniMateKit/Sources/MMConversation/Song/SongTypes.swift` & `SongInstructions.swift`：已具备 `SongAudio`、`SongPerformanceOrigin`、`SongContextNote`（含 `instructionsSuffix()` 精确匹配 CX-S2）、`SongNotice`（含 `spokenText` / `emotion` 精确匹配 SN）、`SongDiagnostics`。
  - `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`：已实现 009 固定问候脚本化伪轮（`waitForInputDiscard` 线性化、`updateInstructions` 3 s 上限 best-effort 同步、`markBargeInPlaybackStopped` 仅记 `M_bargein`、003 1a/1b 双轨打断与输出口型电平事件）。
  - `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift`：采用内部委托给 `RealtimeTextConversationEngine` 模式，离线传输态由 `isOfflineTransport` 判定。

> **红线声明**
> - 继承项目红线：严禁读取 `Assets/voice-samples/` 或用户其他模型厂商配置；不引入第三方依赖；`docs/handoffs/` 历史执行单只读；错误信息经 `SecretRedactor` 脱敏，不泄露密钥或原始语音。
> - 本单**不实现** `SongCoordinator`（Phase 6）、**不修改** `App/`（`AppComposition` / `AvatarScreen` / `ConversationDebugPanel` / `SongBookView`），不修改 `MMMemory` / `MMAudio` / `MMPerception` / `MMEmotion` / `MMAvatar` / `MMPhoto`。
> - 既有 009 `GreetingContextTrackerTests`、003 打断测试、005 指令测试必须**零修改、零回归通过**。
> - 设计阶段仅新增本执行单；未经用户明确拍板不开始改代码；未经用户验收不 `git commit`、不 `git push`、不勾选 `tasks.md`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：按 `specs/011-singing/tasks.md` 实施 **Phase 5（`T030`–`T039`）**，将 009 的固定问候伪轮与上下文跟踪器泛化为统一的脚本化演出通道，为上层 `SongCoordinator` 提供稳定、可测试、严格遵守 003 打断与 004 记忆隔离契约的唯一演唱入口：
  1. **协议与契约类型（T035）**：在 `ConversationEngine.swift` 补齐 4 个演唱入口方法 + 默认扩展、请求/结果/结局枚举，以及 `TurnDebugRecord` / `ConversationDiagnosticsSnapshot` 的 additive 诊断字段。
  2. **引擎脚本化演出泛化（T036）**：在 `RealtimeTextConversationEngine.swift` 将 009 问候伪轮泛化为支持 `.greeting` / `.song` / `.songNotice` 的统一伪轮；支持 `introLine` → 歌声（≤ 200 ms 切块）顺序播放、首块歌声入队才 `.started`、`openingAction`/`closingAction` 调度、`waitForSongEnd` 结局回传、1a/1b 打断与零上传字节隔离、以及 `setSongComposing` 思考姿态。
  3. **上下文跟踪器泛化（T037）**：新增 `ScriptedContextTracker` 统一管理 greeting note 与 song note 互斥覆盖、唱后保留一轮、未出声撤销与重连清除，同时保持 `GreetingContextTracker` 源码级兼容。
  4. **离线引擎适配（T038）**：`OfflineConversationEngine` 完整转发 4 个新方法，离线态明确拒绝为 `.offlineTransport`。
  5. **测试先行与全量回归（T030–T034, T039）**：先落地 `SongEngineTests.swift` 与 `ScriptedContextTrackerTests.swift`，覆盖 SP-2–SP-10 与 CX-S1–CX-S5 全部规则，再做实现与全量 `swift test` 回归。
- **选择理由**：Phase 5 把所有音频闸门、打断、伪轮隔离、上下文同步的复杂度收口在 `MMConversation` 引擎层并由单测锁死；Phase 6 接入 `SongCoordinator` 和 UI 时即可直接消费稳定的引擎契约，避免上层直接碰 `AudioIO` 或 TTS。

### 2. 待用户拍板的决策清单

1. **`setSongComposing(true/false)` 思考姿态的状态归属与让位策略（SP-9）**
   - Phase 6 协调器在创作/生成期间调用 `setSongComposing(true)`，完成后调用 `setSongComposing(false)` 再进入 `performSong`。
   - **1A（推荐）**：在 `EngineActor` 中维护独立标志 `isSongComposingCueActive: Bool`（**不占用** `turnCoordinator.activeTurnID`，不把引擎标为 `engineBusy`）：
     - `setSongComposing(true)` 仅在未激活且处于已连接、非静音/非暂停、无活跃发言轮次时发出 `assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))`；重复 `true` 幂等。
     - `setSongComposing(false)` 仅在激活时发出 `assistantCueEnded`；重复 `false` 幂等。
     - 当用户开始说话（`beginUserSpeechLocally` / `handleServerSpeechStarted`）、静音、注视暂停、`stop()`，或新脚本化演出（`performSong` / `performGreeting` / `performSongNotice`）启动时，自动补发 `assistantCueEnded` 并清位，避免异常路径卡死形象姿态或阻塞演唱。
   - **1B**：将 `setSongComposing(true)` 视作占位伪轮；未显式调用 `setSongComposing(false)` 前 `performSong` 直接返回 `.rejected(.engineBusy)`。*差量：强制调用方严格配对，但若出现竞态更易触发误拒。*

2. **`performSong` 在「唱前一句（`introLine`）播报中」被打断或停止时的返回语义（SP-5）**
   - SP-5 明确“`.started(songID:)` 仅在歌声首个非空块成功入队后返回；唱前一句已出声但歌声入队失败时返回 `.rejected(.emptyAudio)`”。若唱前一句播放期间被用户 1a/1b 插话、手动 `interrupt()`、静音或 `stop()`，歌声首块尚未入队，需要确定 `performSong` 与 `waitForSongEnd` 的返回语义。
   - **2A（推荐）**：
     - 在 `SongRejectionReason` 中补齐 `.interrupted`（同时含 `.synthesisUnavailable` 供 `performSongNotice` 使用）：唱前一句播放中途被任何打断/静音/停止中止时，`performSong` 返回 `.rejected(.interrupted)` 并撤销未出声的 song context note（CX-S3）；`waitForSongEnd(songID)` 对从未 `.started` 的 `songID` 返回 `nil`。
     - 若 `audio` 为空或首个歌声块入队失败，严格按 SP-5 返回 `.rejected(.emptyAudio)` 并结束伪轮、撤销 note。
   - **2B**：不新增 `.interrupted`，将唱前一句中途被打断归入 `.rejected(.engineBusy)` / `.rejected(.mutedOrPaused)` / `.rejected(.notConnected)`。*差量：枚举略少，但上层无法区分“前置被拒未开播”与“唱前一句中途被打断”。*

3. **`GreetingContextTracker` 泛化为 `ScriptedContextTracker` 的兼容方式（T037 / CX-S4）**
   - T034 明确要求“既有 009 `GreetingContextTrackerTests` 零修改通过”，同时 CX-S4 要求 greeting note 与 song note 互斥覆盖。
   - **3A（推荐）**：新增 `ScriptedContextTracker.swift`（定义 `ScriptedContextNote` 枚举 `.greeting(GreetingContextNote)` / `.song(SongContextNote)` 与 `ScriptedContextTracker` 值类型），并将 `Greeting.swift` 中既有 `GreetingContextTracker` 保留为源码级兼容的轻量包装（转调 `ScriptedContextTracker`），保证 009 测试与旧诊断字段零改动通过。
   - **3B**：直接替换 `GreetingContextTracker` 并同步改写 009 测试。*差量：会修改 009 既有测试，与 T034 约束冲突，不推荐。*

4. **本单范围边界**
   - **4A（推荐）**：本单严格聚焦 **Phase 5（`T030`–`T039`）**（引擎入口族、`ScriptedContextTracker`、`OfflineConversationEngine` 转发与全量引擎测试），用户本地验收后再开 Phase 6（`SongCoordinator` + `App/` 接线）。
   - **4B**：将 Phase 5 与 Phase 6（`SongCoordinator` + `AppComposition` + `AvatarScreen` + 调试面板）合并为同一执行单。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ConversationEngine` / `TurnDebugRecord` / `ConversationDiagnosticsSnapshot` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:70-260` | 扩展 4 个 protocol 方法 + 默认实现；在 `TurnDebugRecord` 与 `ConversationDiagnosticsSnapshot` 添加带默认值的 additive 字段 |
| `GreetingContextTracker` / `GreetingContextNote` | `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift` | 保留公开 API 与 `GreetingContextTrackerTests` 零修改兼容；新 `ScriptedContextTracker` 接管引擎内互斥状态 |
| `SongAudio` / `SongPerformanceOrigin` / `SongContextNote` / `SongNotice` | `Packages/MiniMateKit/Sources/MMConversation/Song/{SongTypes,SongInstructions}.swift` | 已冻结；直接复用 `SongContextNote.instructionsSuffix()`、`SongNotice.spokenText`、`SongNotice.emotion` |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 重点改造：`EngineActor`（`scriptedPerformanceInFlight`、`scriptedContextTracker`、`songContextSyncStatus`、`songEndContinuations`、`isSongComposingCueActive`）、`TurnRuntime`、`PlaybackQueueItem`、`runPlaybackLoop`、`markBargeInPlaybackStopped`、`makeCurrentInstructions` |
| `OfflineConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 转发 4 个新方法至内部 `RealtimeTextConversationEngine`；离线传输态由 `isOfflineTransport` 拦截返回 `.rejected(.offlineTransport)` |
| `GreetingContextTrackerTests` | `Packages/MiniMateKit/Tests/MMConversationTests/GreetingContextTrackerTests.swift` | 保持零修改，作为回归门禁之一 |

- **关键架构陷阱预警**：
  1. **防旧 teardown 冲掉新歌声（`waitForInputDiscard()` 线性化）**：在开始 `performSong` / `performSongNotice` 前、以及 `updateInstructions` 3 s 上限等待返回后，都必须像 009 greeting 一样经过 `waitForInputDiscard()` 并重新在 actor 内校验 SP-2，防止旧轮 1a/1b 清理时的 `audioIO.flush()` 冲掉新入队的歌声缓冲。
  2. **前置校验顺序（SP-2）**：必须先检查 `!isOfflineTransport`（返回 `.offlineTransport`），再检查 `connectionState == .connected`（返回 `.notConnected`），再检查 `audio.chunk.samples.isEmpty`（返回 `.emptyAudio`，仅 `performSong`），再检查静音/注视暂停/收音暂停（返回 `.mutedOrPaused`），最后检查 `turnCoordinator.activeTurnID != nil` / `isHoldingReplies` / 已有脚本化演出或用户输入中（返回 `.engineBusy`）。
  3. **≤ 200 ms 切块与双轨打断剩余时长核算（SP-4 / SP-6）**：将 `request.audio.chunk.samples` 按 `maxSamples = max(1, Int(Double(sampleRate) * 0.2))`（24 kHz 下为 4,800 samples）切分入队，调用 `audioIO.enqueue(subChunk, turnID: turnID, interruptible: true)`。必须在入队与播放期间准确维护 `activeSentenceRemaining` / `unstartedSentenceEstimates`（或等价剩余时长），否则 30 s 歌声中途的 003 双轨打断宽限判定会提前误判为“已播完”。
  4. **`closingAction` 调度与取消（SP-4）**：首个歌声块入队成功后，通过注入时钟 `any MMCore.Clock` 调度在 `max(0, totalSongDuration - 1.0)` 秒时发出 `assistantAction(closingAction)`（若总时长 ≤ 1 s 则在结束前/结束时发出；若在触发前被打断或停止，必须立即取消该定时任务，严禁在歌声结束后延迟误发动作）。
  5. **`.started` 时机与 `waitForSongEnd` 竞态（SP-5 / SP-6）**：
     - `performSong` 的 `startContinuation` 只能在**歌声第一个非空块成功 `enqueue` 之后** resume `.started(songID:)`（`introLine` 入队不得提前触发 `.started`）。
     - 若上层在 `performSong` 返回 `.started(songID:)` 后才调用 `waitForSongEnd(songID)`，而歌声已极短结束（测试中常见 FakeAudioIO 瞬间播完），引擎必须缓存最近已结束 `songID` 的 `SongPerformanceOutcome`（例如有限容量 LRU / 最近若干条，或在下一次演出前保留），保证“先结束、后调用 `waitForSongEnd`”仍能拿到真实结局而不是永久挂起或误返 `nil`。
  6. **指标与记忆隔离（SP-3 / SP-6 / SP-8）**：演唱伪轮与说明伪轮**不得**发出 `userSpeechStarted`/`userSpeechEnded`，**不得**创建 `metricsByTurn` 或 `recordingTurns`（从而彻底不写 `M_answer` / `M_feedback` 与 004 长期记忆）；被 1a/1b 语音打断时仅允许像 009 `.userRequest` greeting 一样记录一个 `M_bargein` 样本；DEBUG `TurnDebugRecord` 照常创建并标记 `songID` / `songOrigin` / `songNotice`。
  7. **时钟类型名**：在 Swift 6.4 下引用引擎时钟必须写 `any MMCore.Clock`，避免与 `Swift.Clock` 冲突。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表（以推荐组合 1A / 2A / 3A / 4A 为准；若改选 B 项按对应差量调整）

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | T035：新增 `SongPerformanceRequest`、`SongRejectionReason`、`SongPlaybackResult`、`SongPerformanceOutcome`；扩展 `ConversationEngine` 4 个方法及默认扩展；向 `TurnDebugRecord`、`ConversationDiagnosticsSnapshot` 追加带默认值的 additive 唱歌诊断字段 |
| `Packages/MiniMateKit/Sources/MMConversation/ScriptedContextTracker.swift` | 新增 | T037：定义 `ScriptedContextNote`（`.greeting` / `.song`）与 `ScriptedContextTracker`（互斥覆盖、未出声撤销、首轮后续用户回应完成后清除、输出 `instructionsSuffix()` 与当前激活类型查询） |
| `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift` | 修改 | T037（按 3A）：将 `GreetingContextTracker` 保持为源码级兼容的轻量包装（转调 `ScriptedContextTracker`），确保 `GreetingContextTrackerTests` 零修改通过 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | T036 / T037：泛化脚本化伪轮支持 greeting / song / songNotice；实现 `performSong` / `waitForSongEnd` / `setSongComposing` / `performSongNotice`；实现 `introLine` → 歌声切块顺序、`openingAction` / `closingAction`、`assistantEmotion(songEmotion)`、首块 `.started`、1a/1b 打断结局回传、`ScriptedContextTracker` 与 `updateInstructions` 同步 |
| `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 修改 | T038：转发 4 个新增 `ConversationEngine` 方法至内部引擎；离线传输态拒绝为 `.offlineTransport` |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongEngineTests.swift` | 新增 | T030–T033（测试先行）：覆盖 SP-2 拒绝矩阵与并发/greeting 互斥、SP-4 `introLine` 顺序与失败跳过 / 动作 / 情绪 / 口型电平、SP-5 `.started` 时机与 `.emptyAudio`、SP-6 1a/1b 打断与 `waitForSongEnd` 结局、SP-7 0 上传字节、SP-8 零 `M_answer`/`M_feedback` 与零录音轮次 + DEBUG 标记、SP-9 `setSongComposing` 幂等与让位、SP-10 `performSongNotice` 三种说明与 `.started` 语义、离线引擎转发与 `.offlineTransport` |
| `Packages/MiniMateKit/Tests/MMConversationTests/ScriptedContextTrackerTests.swift` | 新增 | T034（测试先行）：覆盖 greeting / song note 互斥覆盖、CX-S2 模板一致、未出声撤销、首轮后续用户回应后清除、引擎内 `updateInstructions` 同步失败不阻断与重连不携带 |

#### 4.2 明确不做清单（Non-Goals）
- 不实现 `SongCoordinator`（Phase 6）、不修改 `App/` 任何文件（`AppComposition` / `AvatarScreen` / `ConversationDebugPanel` / `SongBookView`）。
- 不修改 `SongRenderer` / `VolcMusicSongRenderer` / `SongComposer` / `SongBookStore` / `TagParser`（Phase 2–4 已验收）。
- 不修改 `GreetingContextTrackerTests.swift` 与既有 003 / 005 / 009 测试文件。
- 不修改 `docs/HANDOFF_LEDGER.md`、`docs/CODEBASE_MAP.md`、`specs/011-singing/tasks.md` 勾选状态（待用户验收后再收口）。

### 5. 精确接口与行为契约

1. **新增公开类型（`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`）**：
   ```swift
   public struct SongPerformanceRequest: Sendable, Equatable {
       public var songID: UUID
       public var audio: SongAudio
       public var songEmotion: EmotionTag
       public var introLine: String?
       public var introEmotion: EmotionTag
       public var openingAction: ActionTag?
       public var closingAction: ActionTag?
       public var origin: SongPerformanceOrigin
       public var contextNote: SongContextNote
       // public init(...)
   }

   public enum SongRejectionReason: String, Sendable, Equatable {
       case notConnected
       case engineBusy
       case mutedOrPaused
       case offlineTransport
       case emptyAudio
       case synthesisUnavailable
       case interrupted          // 按 2A：introLine 播报中途在歌声首块入队前被打断/停止
       case unsupported
   }

   public enum SongPlaybackResult: Sendable, Equatable {
       case started(songID: UUID)
       case rejected(SongRejectionReason)
   }

   public enum SongPerformanceOutcome: Sendable, Equatable {
       case completed
       case interrupted(BargeInReason)
       case cancelled
   }
   ```
   - `performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult`：内部使用确定性临时 `UUID`（或固定衍生 ID），沿用固定三句脚本同样的 Active TTS 伪轮管线，首个非空块入队后返回 `.started(songID:)`，TTS 不可用或全空返回 `.rejected(.synthesisUnavailable)`，其他前置条件按 SP-2 返回对应 `SongRejectionReason`。
   - `ConversationEngine` 默认扩展：
     - `performSong(_:)` → `.rejected(.unsupported)`
     - `waitForSongEnd(_:)` → `nil`
     - `setSongComposing(_:)` → 空操作
     - `performSongNotice(_:)` → `.rejected(.unsupported)`

2. **`SongPerformanceOutcome` 映射规则（SP-6）**：
   - 自然播完最后一块音频 → `.completed`。
   - 被 1a 注视插话打断 → `.interrupted(.userBargeIn)`；被 1b 未注视停口令打断 → `.interrupted(.stopPhrase)`。
   - 被静音、注视暂停、手动 `interrupt()`、系统中断、路由变化、`stop()`、断线中止 → `.cancelled`。

3. **原子化施工顺序（测试先行）**：
   - Step 1：先在 `ConversationEngine.swift` 声明公开契约类型与协议默认实现（使测试文件可编译）。
   - Step 2：编写 `ScriptedContextTrackerTests.swift`（T034）与 `SongEngineTests.swift`（T030–T033）。
   - Step 3：实现 `ScriptedContextTracker.swift` 并保持 `Greeting.swift` 中 `GreetingContextTracker` 兼容（T037）。
   - Step 4：在 `RealtimeTextConversationEngine.swift` 落地泛化脚本化演出、切块播放、`closingAction` 调度、`waitForSongEnd` 缓存/唤醒、`setSongComposing` 与 `performSongNotice`（T036）。
   - Step 5：在 `OfflineConversationEngine.swift` 转发 4 个新方法并验证 `.offlineTransport`（T038）。
   - Step 6：执行全量 SwiftPM 测试门禁（T039）与独立复审（`task-review-loop`）。

### 6. 验收门禁命令清单

```bash
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit
swift test --filter ScriptedContextTrackerTests
swift test --filter SongEngineTests
swift test --filter GreetingContextTrackerTests
swift test --filter Greeting
swift test --filter BargeIn
swift test

cd /Users/hzjconan/workspace/mini-mate
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
git diff --check
```
