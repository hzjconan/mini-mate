# Contract: TTSProvider

**Module**: `MMConversation/TTS` | **Feature**: `003-m2-voice-conversation`

## 接口

```swift
public protocol TTSProvider: Sendable {
    /// 流式合成一句话。返回的音频格式由 `outputFormat` 给出。
    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error>

    var outputFormat: AudioFormatDescription { get }

    /// 取消所有进行中的合成（打断）。
    func cancelAll() async
}
```

## 行为约定

| 编号 | 约定 |
|---|---|
| TTS-1 | 同一 Profile 下音色始终来自 `profile.voiceID`，不得按情绪切换音色 |
| TTS-2 | `emotion` 经 `TTSEmotionMapping` 转为厂商参数；映射缺失时使用 `neutral` 的参数 |
| TTS-3 | 首个音频块到达即可交给播放器，不等整句合成完成 |
| TTS-4 | 合成失败抛错，由引擎跳过该句（spec Edge Cases） |
| TTS-5 | `cancelAll` 返回后，已取消请求的后续音频块 MUST NOT 再被产出；与取消并发、已经在 stream 内完成交付的尾部音频属于取消线性化点之前的 in-flight 结果 |
| TTS-6 | 若厂商返回字级 / 音素时间戳，通过 `AudioChunk.marks` 透传（用于将来精确口型与动作对齐）；没有则为空 |
| TTS-7 | 长连接实现可在同一 FIFO job 内做至多一次“一次性安全重试”，但只允许在尚未向用户可见 stream 产出任何音频样本前发生；已产出音频后 MUST NOT 整句重试，避免重复播报 |

## 情感映射表格式（`Resources/tts-emotion-<driverID>.json`）

```json
{
  "driverID": "doubao-tts",
  "map": {
    "happy":     { "待填": "厂商情感参数" },
    "gentle":    {},
    "sad":       {},
    "surprised": {},
    "shy":       {},
    "playful":   {},
    "concerned": {},
    "neutral":   {}
  }
}
```

M2a 用 `mm-probe tts --all-emotions` 逐一试听后填写；厂商不支持的情绪就近映射（如 `shy` → 温柔、`concerned` → 温柔偏低沉）。`TTSEmotionMapping` 只是驱动级默认情绪参数表，不包含音色；运行时音色唯一事实源是 `ProviderProfile.voiceID`。未来如需多套“音色 + 情绪参数”调音方案，应引入独立的 `VoiceTuningPreset` 模型。



### doubao-tts 协议摘要（M2a 实测）

| 项 | 值 |
|---|---|
| Endpoint | 用户配置服务基址 `wss://voice.cn-beijing.volces.com`；适配器拼接 `/api/v3/text-to-speech/{voice_id}/streaming-input`，其中 `voice_id` 是单个百分号编码路径段，运行时只来自 `ProviderProfile.voiceID` |
| 鉴权 | WebSocket 握手请求头 `X-Api-Key: <API Key>`；Key 只来自环境变量 / Keychain，不进入日志、错误或夹具 |
| model | `init.model_id`，实测 `doubao-seed-tts-3.0`；不由驱动静默使用服务端默认值 |
| 初始化 | 连接建立后发送一次 `init`，等待 `ready`；`output_format.format = "pcm"`、`sample_rate = 24000`、`enable_subtitle = true` |
| 批次输入 | `text.content` 发送一段文本，`flush` 提交当前批；同一长连接上 FIFO 串行复用多批 |
| 控制事件 | `interrupt` 用于厂商协议打断，但当前实现取消时保守关闭/重建连接；`close` 只用于最终关闭，不用于每句结束 |
| 输出音频 | `audio` 事件的 base64 PCM 片段，24 kHz、s16le、mono；逐事件拼接前用 `PCMByteAligner` 处理奇数字节跨帧 |
| alignment | `alignment.text` + `words[]` 返回字词级时间戳；可能晚于 `TTS_STREAM_FINAL_REASON_FLUSHED` |
| final | `TTS_STREAM_FINAL_REASON_FLUSHED` 表示一个 flush 批次的音频结束；`TTS_STREAM_FINAL_REASON_CLOSED` 表示会话关闭 |
| 错误 | `error` 事件映射为 `TTSError.synthesisFailed`，错误文本经 `SecretRedactor` 脱敏 |

### doubao-tts 当前映射键（M2a 实测后）

`doubao-tts` 采用长会话复用：同一 provider 最多持有一条双向流式 WebSocket，`init` 后按 FIFO 串行发送 `text + flush` 批次；`close` 仅用于最终关闭。由于 `voice_settings` 是连接/init 级配置，**非 neutral 情绪的 per-sentence `speed` / `volume` / `pitch` / `instructions` 当前不能安全随句变化，驱动会显式忽略这些键**。当前允许并实测使用的映射键为：

| 键 | 语义 |
|---|---|
| `inlineTag` | 单个官方 inline 情绪/控制标签，例如 `happy`、`sad`、`gasps`（兼容字段） |
| `inlinePrefix` | 一个或多个官方 inline 控制标签组成的严格前缀，例如 `[trembling] [stammering]`；未知或 malformed 标签会使整个 prefix 无效，不会部分发送 |
| `pauseStyle` | spoken-text 节奏变换；当前仅支持 `hesitantEllipses` |
| `instructions` | init 级全局风格说明；只适合放在 `neutral` 上作为整条连接的默认风格 |

`hesitantEllipses` 只用于 shy 这类迟疑口吻：仅把句中 `，` `,` `？` `?` `！` `!` 一对一替换为 `…`，不替换句尾标点（连续标点簇如 `？！` 整体保留），不插入或删除字符。因此 TTS 对齐文本与原始对话文本长度一致，字级 `charOffset` 仍可映射回原句；该变换只影响送入 TTS 的 spoken text，不改变 UI/对话文本。

当前 bundled 校准结果（voice 仍只来自 Profile，不写入 JSON）：

| EmotionTag | 映射 |
|---|---|
| happy | `inlineTag: happy` |
| gentle | `inlineTag: whispering` |
| sad | `inlineTag: sad` |
| surprised | `inlineTag: gasps` |
| shy | `inlinePrefix: [trembling] [stammering]` + `pauseStyle: hesitantEllipses` |
| playful | `inlineTag: excited` |
| concerned | `inlineTag: tired` |
| neutral | init 级 instructions：`情绪表达鲜明自然，语气有感染力` |

doubao 双向流式实测中，alignment 可能晚于第一批 `TTS_STREAM_FINAL_REASON_FLUSHED` 到达。因此驱动会在文本批次后补一个空 `flush` 作为 alignment barrier，等待双 final 且 alignment 文本覆盖完整后再结束当前 stream；保守 grace 超时会废弃当前连接，避免晚到 alignment 被归到下一句。

针对真机出现的半死长连接（如 `Socket is not connected`），当前驱动在同一 FIFO job 内允许一次保守重试：仅当当前尝试尚未产出任何音频样本，且错误为 transport failure / connection closed，或错误为“复用既有 ready connection”时的 response timeout，才废弃旧连接、重新 init 并重发完整 text + double flush。新连接首次 timeout、HTTP 拒绝、服务端明确错误、协议 malformed、cancel、alignment grace，以及任何已产出音频后的错误均不重试。

## 实现

| 实现 | 说明 |
|---|---|
| `DoubaoTTSProvider` | 火山引擎，M2a 主力实现 |
| `CosyVoiceTTSProvider` | 阿里百炼，后续备选；Phase 3b 未实现 |
| `SystemTTSProvider` | `AVSpeechSynthesizer`，004 断网兜底，后续实现 |
| `FakeTTSProvider` | 测试：按字数生成静音 PCM，可注入延迟与失败 |
