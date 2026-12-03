# Contract: 音频会话、收音闸门与打断

**Module**: `MMAudio` | **Feature**: `003-m2-voice-conversation`

## AudioIO（iOS）

```swift
public protocol AudioIO: Sendable {
    /// 采集流（已开启系统语音处理 / 回声消除），硬件采样率。
    var input: AsyncStream<AudioChunk> { get }
    /// 播放一段音频，排在当前队列之后。interruptible == false 的缓冲不会被 flush() 清除（005）。
    func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async
    /// 立即停止并清除全部可打断的缓冲（对话打断使用）。
    func flush() async
    /// 立即停止并移除指定 turn 的全部缓冲，不论是否可打断（005）。
    func cancel(turnID: UUID) async
    /// 播放电平，≥ 30 Hz。
    var outputLevel: AsyncStream<Float> { get }
    /// 当前是否正在播放。
    var isPlaying: Bool { get async }
    /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒，默认扩展返回 0）。
    var remainingInterruptiblePlaybackDuration: TimeInterval { get async }
    func start() async throws
    func stop() async
}
```

| 编号 | 约定 |
|---|---|
| IO-1 | `AVAudioSession`：category `.playAndRecord`，mode `.voiceChat`，options `.defaultToSpeaker`、蓝牙 |
| IO-2 | `inputNode.setVoiceProcessingEnabled(true)`；播放 MUST 经同一引擎的 `AVAudioPlayerNode` |
| IO-3 | 处理 `interruptionNotification`：开始时暂停并发出事件，结束后自动恢复 |
| IO-4 | 处理 `routeChangeNotification`：耳机插拔后保持外放 / 耳机的系统默认行为，引擎重启不丢失状态 |
| IO-5 | `flush()` 后 50 ms 内可打断的播放停止；`cancel(turnID:)` 后 50 ms 内该 turn 的播放停止 |
| AF-1 | 005：`enqueue(_:turnID:interruptible:)` 的 `interruptible` 默认 true（协议扩展提供默认值） |
| AF-2 | 005：`flush()` 只清除可打断的缓冲；不可打断的缓冲（拍照倒数短句、快门音效）继续播放 |
| AF-3 | 005：`cancel(turnID:)` 立即停止并移除该 turn 的全部缓冲，不论是否可打断 |
| AF-4 | 005：拍照短句与快门音效播放期间，人声闸门同样使用"播放期间"的提高阈值（G-3） |

## VoiceActivityGate（纯逻辑）

```swift
public protocol VoiceActivityGate: Sendable {
    mutating func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision
    mutating func reset()
    /// 供 1a 声学打断后无缝进入开启态续传用户新话（默认扩展为空操作）。
    mutating func forceOpen()
}

public enum GateDecision: Sendable {
    case stayClosed
    case open(preRoll: [AudioChunk])   // 打开，附带预缓冲
    case forward                        // 保持打开，转发当前块
    case close                          // 拖尾结束，关闭
}
```

| 编号 | 约定 |
|---|---|
| G-1 | 连续人声 ≥ 120 ms 才打开；打开时返回最近 400 ms 预缓冲 |
| G-2 | 打开后静音持续 800 ms 才关闭（拖尾）；该本地 close 边是 Manual 模式下触发 `finishUserTurn()` 的轮次边界 |
| G-3 | `threshold` 为 `raised` / `playback` 时，判定阈值提高 6 dB |
| G-4 | 实现：`EnergyVoiceGate`（能量 + 过零率，可在 macOS 测试）；`SpeechDetectorGate`（若 V3 通过） |

## GazeGatePolicy（纯逻辑）

| 输入 | 输出 |
|---|---|
| 在看屏幕 | `normal` |
| 有人脸但不看屏幕 ≥ 3 s | `raised` |
| 无人脸 ≥ 30 s | `paused`（引擎断开会话） |
| `paused` 后人脸出现且看屏幕 ≥ 200 ms | `normal`（引擎重建会话） |

## BargeInDetector、BargeInGazeTracker 与 StopPhraseRecognizer（US4）

```swift
public struct BargeInParams: Sendable, Equatable {
    public var minRemainingPlaybackDuration: TimeInterval       // 默认 2.0 s（<= 0 关闭保护）
    public var consecutiveSpeechDuration: TimeInterval          // 默认 0.25 s
    public var gazeGraceDuration: TimeInterval                  // 默认 1.0 s
    public var postStopPhraseSuppressionDuration: TimeInterval  // 默认 0.8 s
    public var estimatedSecondsPerCharacter: TimeInterval       // 默认 0.22 s/字
    public var stopPhrases: [String]                            // 默认 18 条中文停口令（含简短/近音口语）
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
```

| 编号 | 约定 |
|---|---|
| B-1 | `BargeInDetector` 仅在 `isPlaying == true` 时工作；`isPlaying == false` 时清空累计与锁存并返回 `.none` |
| B-2 | 使用 `playback` 阈值与 ZCR 区间（复用 `EnergyVoiceGate.measureSignal`），连续人声 ≥ 250 ms 判定 1a 打断 |
| B-3 | 若厂商仍提供服务端 `speechStarted` 事件，播放期间到达同样判定打断；本地检测与服务端事件取先到者，同一次插话只触发一次。当前 Manual 配置不得依赖服务端事件才能打断 |
| B-4 | 判定后引擎依次执行：`AudioIO.flush()`（只清可打断缓冲，AF-2，并立即记录 `playbackStoppedAt`）→ `TTSProvider.cancelAll()` → `RealtimeTextSession.cancelResponse()` → `RealtimeTextSession.clearInputBuffer()`（丢弃未 commit 残音）→ 取消旧 turn；1a 经 `voiceGate.forceOpen()` 续传预缓冲并开启新轮，1b 静默停播不开启新轮并启用 `0.8 s` 尾音抑制 |
| B-5 | 最小剩余播放时长保护（默认 `2.0 s`）：`responseDone` 未到达时默认允许打断；到达后综合 `AudioIO.remainingInterruptiblePlaybackDuration` 与待播文本/预取音频估算，`< 阈值` 时一律忽略 1a/1b/服务端打断 |
| B-6 | `BargeInGazeTracker` 提供 `1.0 s` 注视离开宽限（无摄像头/感知 `nil` 时默认回退允许 1a）；未注视超宽限且满足剩余时长窗口时才启动 `OnDeviceStopPhraseRecognizer`（iOS `SFSpeechRecognizer(locale: "zh-CN")`，强制 `requiresOnDeviceRecognition = true`，`taskHint = .dictation`，仅对端侧识别副本施加轻量远场软限幅增益 `StopPhraseAudioGain` 并在启动/重启时只读补喂 `bargeInPreRoll`，共享 `AudioIO.input` PCM，绝不另开引擎，无权限或离线模型缺失静默降级为仅 1a）；1a 打断后的 Listening 轮同步复用该端侧识别器，若整句经 `StopPhraseMatcher.isStopPhraseOnly` 判定仅为纯停口令，则在 `finishUserTurn()` 前拦截、调用 `clearInputBuffer()` 并平滑退出 Listening，不向云端提交 |

## 隐私不变式

| 编号 | 不变式 |
|---|---|
| PV-1 | `GateState` 不为 `open` 时，`RealtimeTextSession.send` 调用次数为 0 |
| PV-2 | `muted` 与 `paused` 状态下不建立实时会话 |
