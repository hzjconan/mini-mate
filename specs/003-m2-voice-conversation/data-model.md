# Data Model: M2 语音对话

**Feature**: `003-m2-voice-conversation`

复用 002 中 `MMCore` 的 `EmotionTag`、`ActionTag`、`UserEmotion`、`ConversationEvent`。本 feature 为 `ConversationEvent` 增加两个 case：

| case | 说明 |
|---|---|
| `connectionStateChanged(ConnectionState)` | `connecting` / `connected` / `reconnecting(attempt)` / `lost` |
| `gateStateChanged(GateState)` | 收音闸门状态变化（驱动静音姿态与调试显示） |

## MMAudio

### AudioChunk

| 字段 | 类型 | 说明 |
|---|---|---|
| `samples` | `[Int16]` 或 `Data` | PCM 16-bit 单声道 |
| `sampleRate` | `Int` | 采集为硬件采样率；送云端前转换为厂商要求 |
| `hostTime` | `UInt64` | 采集时刻，用于指标 |

### GateState

| case | 含义 | 是否上传音频 |
|---|---|---|
| `muted` | 用户静音 | 否 |
| `paused` | 无人脸 > 30 s，会话已断开 | 否 |
| `closed` | 正常监听，未检测到人声 | 否 |
| `open` | 检测到人声，正在推送 | 是 |

附加属性 `threshold: GateThreshold`（`normal` / `raised` / `playback`）。

### GazeGateDecision（`GazeGatePolicy` 输出）

`normal` · `raised`（不看屏幕 > 3 s）· `paused`（无人脸 > 30 s）

### VoiceGateParams（初值）

| 参数 | 初值 |
|---|---|
| 预缓冲 | 400 ms |
| 打开：连续人声 | 120 ms |
| 关闭拖尾 | 800 ms |
| `raised` 阈值增量 | +6 dB |
| 打断：播放期阈值增量 | +6 dB |
| 打断：连续人声 | 250 ms |

## MMConversation

### Persona

| 字段 | 类型 | 说明 |
|---|---|---|
| `name` | `String` | "小瓜" |
| `description` | `String` | 性格与说话风格 |
| `addressUserAs` | `String` | 对用户的称呼 |
| `rules` | `[String]` | 如"日常闲聊每次回答 1–3 句，故事/笑话完整讲完""不使用表情符号" |

源文件 `Resources/persona.md`；与标签协议说明一起组成会话 instructions。

### RealtimeOutput（`RealtimeTextSession` 输出）

| case | 说明 |
|---|---|
| `speechStarted` / `speechEnded` | 厂商可能提供的服务端语音边界事件；当前 Manual 配置不依赖它们触发回答 |
| `userTranscript(String, isFinal: Bool)` | 用户输入转写（若厂商提供） |
| `textDelta(String)` | 回答文字增量（含标签） |
| `responseDone` | 本次回答结束 |
| `error(RealtimeError)` | |

### TaggedSegment（`TagParser` 输出）

| case | 说明 |
|---|---|
| `userEmotion(UserEmotion)` | |
| `emotion(EmotionTag)` | |
| `action(ActionTag)` | |
| `text(String)` | 已去除标签的文字 |

### Sentence（`SentenceSplitter` 输出）

| 字段 | 类型 | 说明 |
|---|---|---|
| `turnID` | `UUID` | |
| `index` | `Int` | 本轮内序号 |
| `text` | `String` | 送入 TTS 的纯文字 |
| `emotion` | `EmotionTag` | 该句情绪（沿用上一个值） |
| `actions` | `[(ActionTag, charOffset: Int)]` | 句内动作及其字符位置 |

### TTSEmotionMapping

| 字段 | 类型 | 说明 |
|---|---|---|
| `driverID` | `String` | TTS 驱动 ID，如 `doubao-tts` |
| `map` | `[EmotionTag: EmotionParameterSet]` | 厂商/驱动级情绪参数；厂商不支持的情绪就近映射或回退 `neutral` |

以 JSON 资源保存：`Resources/tts-emotion-<driverID>.json`。音色 ID 不属于该资源，运行时唯一事实源是 `ProviderProfile.voiceID`。

### TurnMetrics

| 字段 / 指标 | 说明 |
|---|---|
| `turnID` | 单轮唯一标识 |
| `estimatedSpeechEndAt` | 估算用户实际停止发声时刻；仅 `Energy` 闸门本地 close 路径写 `close edge - closeSilenceDuration`（存在约一个输入缓冲 ~20–25 ms 量化误差）；唤醒上限截断、`SpeechDetector` 路径、服务端兼容边界等无法可靠推断场景保持 `nil` |
| `userStoppedAt` | 本地端点确认并发出 E-1 `userSpeechEnded` 的时刻（普通路径在 gate close 后端侧指令核查完成之后；`M_feedback` 起点） |
| `thinkingShownAt` | 状态机首次实际进入 Thinking → `M_feedback`（`userStoppedAt → thinkingShownAt`，SC-004 本地端点确认口径） |
| `manualCommitStartedAt` / `manualCommitFinishedAt` | 客户端调用 `finishUserTurn()` 前后时刻 → `turn_manual_commit`（抛错时不写完成时间） |
| `serverSpeechEndAt` | 服务端语音边界事件（若厂商提供；Manual 模式下通常缺省，不再用于 `turn_endpoint`，仅作 `turn_first_text` 中间回退） |
| `firstTextAt` | 首个文字增量 → `turn_first_text`（`manualCommitStartedAt ?? serverSpeechEndAt ?? userStoppedAt → firstTextAt`，包含 `turn_manual_commit`） |
| `firstSentenceAt` | 首句完成分句 → `turn_first_sentence` |
| `firstAudioChunkAt` | TTS 首包到达 → `turn_tts_first_chunk` |
| `firstAudioPlayedAt` | 首包开始播放 → `M_answer`（`estimatedSpeechEndAt ?? userStoppedAt → firstAudioPlayedAt`；Energy 测量轮包含本地静音拖尾与提交前核查） |
| `endpointLatency`（`turn_endpoint`） | `estimatedSpeechEndAt → userStoppedAt`（Manual Energy 主路径 ≈ 本地静音拖尾 + close 后指令核查，非服务端端点；`estimatedSpeechEndAt == nil` 时为 `nil`，不写入 0） |
| `bargeInDetectedAt` / `playbackStoppedAt` | → `M_bargein` |
| `driverID` / `isPeakHour` | 对比用（晚间高峰本地时间 20:00–22:00，含 20:00 不含 22:00） |
