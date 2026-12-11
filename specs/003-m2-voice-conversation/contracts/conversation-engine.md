# Contract: ConversationEngine

**Module**: `MMConversation` | **Feature**: `003-m2-voice-conversation`

## 接口

```swift
public protocol ConversationEngine: Sendable {
    var events: AsyncStream<ConversationEvent> { get }

    /// 建立会话：注入人格、标签协议说明；004 起还包含长期事实与摘要。
    func start(context: SessionContext) async throws

    /// 视线软闸门的决策，由 App 根据感知结果调用。
    func setGazeDecision(_ decision: GazeGateDecision)

    /// 003 US4：同步感知层的瞬时注视状态（`nil` 表示无摄像头/感知不可用），供双轨打断宽限判定（默认扩展为空操作）。
    func setUserLookingAtScreen(_ isLooking: Bool?)

    /// 用户静音开关。
    func setMuted(_ muted: Bool)

    /// 主动打断当前回答（如 UI 操作）。插话打断由引擎内部检测。
    func interrupt()

    /// 005：暂缓回应的播放（RH-1）。
    func holdReplies()
    /// 005：释放暂缓的回应；用户语音开始时刻早于 t 的回应被丢弃（RH-2）。
    func releaseReplies(discardingTurnsStartedBefore t: TimeInterval)

    /// 009 增补：播放固定自我介绍问候；默认扩展返回 `.rejected(.unsupported)`。
    /// `.firstSetup` 在播放期间仅豁免语音类打断，UI interrupt、静音/暂停、系统中断与 stop 仍生效。
    func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult

    /// 011 增补：演唱入口族（来源：`specs/011-singing/contracts/song-performance.md`）；默认扩展返回 `.rejected(.unsupported)` / `nil` / 空操作。
    func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult
    func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome?
    func setSongComposing(_ composing: Bool)
    func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult

    func stop() async
}

public struct SessionContext: Sendable {
    public var persona: Persona
    public var extraInstructions: String?   // 004：长期事实 + 摘要
}
```

## 实现

| 实现 | 说明 |
|---|---|
| `RealtimeTextConversationEngine` | 方案 B（默认） |
| `RealtimeVoiceConversationEngine` | 方案 C（条件实施，US7） |
| `ScriptedConversationEngine` | 测试与调试：按脚本发出事件 |
| `OfflineConversationEngine` | 004 |

## 事件顺序保证（同一轮内）

```
userSpeechStarted
  userTranscript(…, isFinal: false)*        # 若厂商提供
userSpeechEnded
  userTranscript(…, isFinal: true)?
  userEmotion(…)?                           # 必在第一个 assistantSpeechStarted 之前
  assistantCommand(…)*                      # 005：解析到即发出（C-1）
  assistantText(…)*                         # 文字到达即发出，用于调试显示
  assistantSpeechStarted
    ( assistantEmotion(…)                   # 在该句音频开始播放时发出
      assistantAction(…)*                   # 在对应字符位置的音频播放时发出
      assistantAudioLevel(…)* )+            # ≥ 30 Hz
  assistantSpeechEnded
```

| 编号 | 约定 |
|---|---|
| E-1 | `userSpeechEnded` 以本地人声闸门关闭为准发出；同一轮只发一次。服务端 `speechEnded` 若存在只作兼容/诊断事件，当前 Manual 配置不得依赖它触发回答 |
| E-2 | 1a 注视插话打断时：先发 `userSpeechStarted`（新一轮），再发旧一轮的 `assistantSpeechEnded`，若旧轮曾开播紧接着发 `assistantSpeechInterrupted(.userBargeIn)`；旧一轮之后不再有任何事件。1b 未注视停口令命中时：不开启新轮、不发 `userSpeechStarted`，仅发 `assistantSpeechEnded` → `assistantSpeechInterrupted(.stopPhrase)`；非用户打断退场（自然播完、`stop()`、断线、手动 `interrupt()`、抢占 `.thinking`）均不得发 `assistantSpeechInterrupted` |
| E-3 | `assistantEmotion` 与对应句子的第一个音频缓冲开始播放的时间差 < 50 ms |
| E-4 | `gateStateChanged`、`connectionStateChanged` 可在任意时刻出现，不属于轮次 |
| E-5 | 事件中不包含 API Key 或厂商原始错误中的鉴权信息 |
| E-6 | Manual 模式下，本地闸门关闭且存在 active turn / connected session 时，引擎 MUST 调用 `RealtimeTextSession.finishUserTurn()`；paused/muted/reconnecting/disconnected 或无 active turn 时 MUST NOT 产生 commit |

## 指令事件（005 增补）

| 编号 | 约定 |
|---|---|
| C-1 | `assistantCommand` 在解析到时立即发出，不等待音频播放；位于同一轮的 `userSpeechEnded` 之后、`assistantSpeechEnded` 之前 |
| C-2 | 被打断的一轮（E-2）中，打断之前已发出的 `assistantCommand` 不撤回；打断之后旧一轮不再发出任何指令；已收到的指令是否仍然有效由消费方决定 |
| C-3 | 回答中没有可播文字（如只有 `<user:happy><cmd:photo>`）时，MUST 在回答结束时依次发出 `assistantSpeechStarted`、`assistantSpeechEnded`；暂缓期间这两个事件推迟到释放后，被丢弃的回答不发出 |
| C-4 | `OfflineConversationEngine`（004）不发出 `assistantCommand` |

## 暂缓回应（005 增补）

| 编号 | 约定 |
|---|---|
| RH-1 | `holdReplies()` 之后，新到达的回答照常解析并发出 `assistantCommand` / `assistantText`，但不播放 TTS、不发出 `assistantSpeech*` / `assistantEmotion` / `assistantAction` / `assistantAudioLevel` |
| RH-2 | `releaseReplies(discardingTurnsStartedBefore: t)`：用户语音开始时刻早于 `t` 的暂缓回答全部丢弃（取消 TTS，不再发出任何事件）；其余按顺序正常播放；之后的回答恢复正常 |
| RH-3 | 被丢弃的回答仍保留在会话历史中 |
| RH-4 | `holdReplies` 不嵌套；未暂缓时调用 `releaseReplies` 无效果 |
| RH-5 | 暂缓期间插话判定照常运行，但只能清除可打断的播放（audio-gating.md AF-2） |

## 固定问候（009 增补，additive，不改变既有行为语义）

| 编号 | 约定 |
|---|---|
| G-1 | `performGreeting` 使用本地固定三句脚本与在线 Active TTS；首轮首个非空音频块入队后才返回 `.started`；合成失败返回 `.rejected(.synthesisUnavailable)` |
| G-2 | greeting 伪轮不写 M_answer / M_feedback 与长期记忆录音；DEBUG record 保留并携带 `greetingTrigger`；事件语义与普通助手发言一致，不伪造 `userSpeechStarted/userSpeechEnded`。`.userRequest` / `.debugPreview` greeting 被 1a/1b 语音打断时可只向 DEBUG `LatencyRecorder` 记录一个 M_bargein 样本，但不得因此创建 M_answer / M_feedback 输入 |
| G-3 | `.firstSetup` 播放期间语音层面不可打断（不上传、不开新轮、不启动识别窗口，也不记录 M_bargein）；`.userRequest` 与 `.debugPreview` 遵循既有打断规则 |
| G-4 | 播放前经 `RealtimeTextSession.updateInstructions` best-effort 同步固定问候上下文；同步失败不阻断播放。第三句问题出声后上下文保留到第一轮后续回应 finalize，随后 best-effort 清除 |
| G-5 | 诊断新增 `turnPhase`、`lastGreetingTrigger`、`lastGreetingQuestionID`、`greetingContextSyncStatus`、`lastGreetingFirstAudioLatencyMs`、`isGreetingContextNoteActive`，均为 additive 默认值字段；`ConversationEngineDiagnostics.performGreetingDebugPreview(questionID:)` 是仅 DEBUG 验收使用的定向 preview 入口，`nil` 保持普通随机 `.debugPreview`，非法 ID 在任何副作用前返回 `.rejected(.unsupported)` |

## 演唱入口族（011 增补，additive，来源 `specs/011-singing/contracts/song-performance.md`）

| 编号 | 约定 |
|---|---|
| S-1 | `performSong` / `waitForSongEnd` / `setSongComposing` / `performSongNotice` 泛化 009 脚本化伪轮（不伪造用户事件、不写 M_answer / M_feedback 与长期记忆、首块入队才 `.started`），并经 `ScriptedContextTracker` 互斥同步唱后上下文；详细规则见 011 `contracts/song-performance.md` SP-1–SP-10 与 CX-S1–CX-S5 |
| S-2 | 诊断新增 `SongDiagnostics` 相关 additive 默认值字段（仅用于 DEBUG，不含密钥与原始语音） |
