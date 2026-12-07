# Contract: Greeting 播放与实时会话上下文

**Feature**: `009-greeting` | **Modules**: `MMConversation` / `RealtimeTextConversationEngine`

## ConversationEngine.performGreeting

```swift
func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult
```

US3 additive：`ConversationEngineDiagnostics.performGreetingDebugPreview(questionID:)` 是仅 DEBUG 验收使用的定向 preview 入口，不开放生产 UI / 自动触发路径。它永远按 `.debugPreview` 语义进入同一 greeting 播放管线；`questionID == nil` 等价于普通随机 `.debugPreview`，非 nil 只接受默认问题池精确 ID，非法 ID 必须在 instructions update、TTS、turn 或持久化写入前返回 `.rejected(.unsupported)`。有效定向 ID 允许连续重复，仅用于消除 SC-006 抽样随机性。

### 语义

| ID | 规则 |
|---|---|
| PB-1 | 该 API 是 greeting 的唯一播放入口；App / DEBUG 不直接操作 TTS 或 AudioIO。 |
| PB-2 | `.started(questionID:)` 只可在本次 greeting **第一行脚本的首个非空音频块成功入队**后返回；此前 TTS / session / audio 失败都不得返回 started。 |
| PB-3 | `.rejected` 表示没有任何可听输出开始；`.firstSetup` 触发收到 rejected 时不得消费首次状态。 |
| PB-4 | `.started` 后即使被用户打断、音频中断或进程崩溃，`.firstSetup` 首次状态仍已消费。 |
| PB-5 | 同一时刻只允许一个 greeting。正在播放时再调用返回 `.rejected(.engineBusy)`，不叠放、不排队第二个。 |
| PB-6 | `trigger` 不改变脚本文本、音色或播放管线；它影响诊断来源、首次状态消费语义，以及是否启用 `.firstSetup` 保护播放。 |
| PB-7 | 若实现等待 `session.update` ack / timeout，返回后、创建伪轮前必须在引擎 actor 内重新校验 connected / idle / mutedOrPaused / offline；等待期间用户已开始说话或状态变坏时，撤销 note 并返回相应 rejected，不得抢插。 |

### 拒绝原因映射

| Reason | 触发条件 |
|---|---|
| `.notConnected` | Realtime session 未处于 `.connected` |
| `.engineBusy` | 用户输入中、普通回答中、tool flow / holdReplies / 另一 greeting 播放中 |
| `.mutedOrPaused` | 用户静音、注视暂停或收音 `.paused` |
| `.offlineTransport` | 当前 transport 为 offline |
| `.unsupported` | 引擎实现不提供 greeting 能力（默认协议实现） |
| `.synthesisUnavailable` | TTS 没有产出第一行脚本的首个非空音频块；诊断记脱敏错误 |

`.engineBusy` / `.notConnected` / `.offlineTransport` 的请求不进入播放队列；调用方负责稍后重试。

## 上下文同步

| ID | 规则 |
|---|---|
| CX-1 | 播放前先构造完整 instructions：人格基线 + 现有记忆 / 会话说明（若有）+ 当前 `GreetingContextNote`，再调用 `updateInstructions`。必须完整替换，不能只发送 note 片段导致人格丢失。 |
| CX-2 | note 文本只允许包含固定脚本、问题 ID 与“用户接下来的短答按上文理解”的说明；不得包含任何用户语音转写或隐私推断。 |
| CX-3 | `updateInstructions` 失败不得取消播放；失败在 DEBUG `greetingContextSyncStatus` 标记。生产验收 SC-006 只统计同步成功样本。实现是否短暂等待 ack 由 CX-6 约束。 |
| CX-4 | greeting 后第一轮用户回应完成前发生重连，重建 instructions 仍携带该 note；第一轮完成后清掉，后续重连不再携带。 |
| CX-5 | `updateInstructions` 不得上传用户音频，也不得在日志中打印 API Key；DEBUG 可记录不含密钥的错误类别。 |
| CX-6 | mid-session update 的 ack 等待超时默认 3 s；超时按失败标记但不阻断播放。初版实现可先等待 ack / timeout 再播放以降低时序复杂度；若 R4 实测导致 SC-001 不达标，再按 plan 的风险项改为并行预取并回写契约。 |
| CX-7 | 若 greeting 在第一行出声前被拒绝 / 取消，必须撤销本次 note；后续普通对话或重连不得携带用户从未听到的脚本上下文。若播放、静音或失败发生在第三句问题首次出声前，也必须撤销 note；只有第三句问题已经开始出声后，note 才保留到第一轮后续回应完成。 |

## 播放管线

| ID | 规则 |
|---|---|
| PL-1 | 逐句走现有句子队列 / playback pipeline：TTS 流、音频电平驱动口型、`assistantEmotion` 与 `avatarAction`。 |
| PL-2 | 音频格式、sample rate 与当前 Active TTS 输出规格一致；不得为 greeting 另建系统 TTS 旁路。 |
| PL-3 | 第一 / 二 / 三句按序播放，不并行合成结果乱序入队；可在播放前预取后续句以降低句间停顿。 |
| PL-4 | `.userRequest` / `.debugPreview` 的正常插话、注视打断、停口令、静音、后台与音频中断复用 003 规则；greeting 不持有额外锁阻止用户接管。`.firstSetup` 的例外见 PL-8。 |
| PL-5 | greeting 播放期间上传音频字节数不因脚本本身增加；`.userRequest` / `.debugPreview` 中如果用户按普通规则打断说话，打断轮的上传统计照常；`.firstSetup` 保护播放期间被忽略的语音不得上传。 |
| PL-6 | greeting 采用严格顺序播放：任一句在产生音频前合成失败时，不得跳过该句继续播后续句；若第一行因此没有出声，`performGreeting` 返回 `.rejected(.synthesisUnavailable)`，若后续行失败则提前结束并记录部分失败。 |
| PL-7 | greeting 不发送伪造的 `.userSpeechStarted/.userSpeechEnded`；`MMEmotion` 需允许 `.assistantSpeechStarted` 从 idle 直接进入 speaking，以支持主动发言。 |
| PL-8 | `.firstSetup` 使用保护播放：播放期间所有语音类打断与语音指令都被忽略；普通用户插话不得触发 1a，普通停口令不得触发 1b，语音静音指令也不得打断；被忽略语音不得开启云端轮次或上传。`.userRequest` / `.debugPreview` 不得启用该保护。 |
| PL-9 | `.firstSetup` 保护播放期间不得启动语音命令识别窗口，也不需要本地-only 静音语音识别；非语音 `setMuted`、后台、系统音频中断、路由变化与收音暂停仍按 003 全局路径处理。 |

## 指标、记忆与 DEBUG

| ID | 规则 |
|---|---|
| MT-1 | greeting 伪轮不计入 M_answer / M_feedback，也不写入长期记忆；DEBUG 中可单独记录 trigger、questionID、首块延迟与中断结果。`.userRequest` / `.debugPreview` 的 `.standard` greeting 被 1a/1b 语音打断时，可只向 DEBUG `LatencyRecorder` 记录一个 M_bargein 样本；不得因此创建 `metricsByTurn`、recording turn 或任何 M_answer / M_feedback 输入。`.firstSetup` 保护播放不产生 M_bargein。 |
| MT-2 | greeting 不写入 004 普通长期记忆；greeting 后用户真实回答仍按普通在线轮次处理。 |
| MT-3 | `.firstSetup` 或 `.userRequest` 第一行出声后，引擎必须先写入 `saveFirstGreetingConsumed` 与 `saveLastQuestionID`，再向调用方返回 `.started`；`.debugPreview` 只写 `saveLastQuestionID`、不消费首次状态。 |
| MT-4 | `.firstSetup` 的 `.synthesisUnavailable` 需做轻量节流：本轮连接内最多自动重试 3 次，每次间隔 ≥ 10 s；超过后保持 pending 到下次连接 / 重新进入前台。DEBUG 手动预览不受该节流影响，但仍受 busy 限制。 |

## 端侧拦截与在线轮集成

| ID | 规则 |
|---|---|
| IN-1 | 在线 Listening 轮关闭输入闸门时，先运行现有静音 / 停口令拦截，再运行自我介绍匹配；三者在同一端侧最新可用转写副本上判断，不得重复启动识别器。 |
| IN-2 | 自我介绍命中后调用 `session.clearInputBuffer()` 清掉未 commit 的输入，取消本轮普通云端回答，再调用 `performGreeting(trigger: .userRequest)`。 |
| IN-3 | 清除输入前必须在引擎 actor 内线性化确认：取消本轮后不存在 holdReplies / 另一 greeting / 离线等硬阻塞。存在硬阻塞时不得拦截，继续普通 commit。确认后仍因极端竞态被拒时，不得把已清输入重新送去云端；必须记录诊断。该路径不得成为常规可观测行为。 |
| IN-4 | 识别器不可用、权限失败或最新可用转写为空：不命中，走 003 普通在线路径；诊断只记状态，不保存转写。 |
