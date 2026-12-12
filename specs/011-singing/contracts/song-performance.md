# Contract: 指令、编排、演唱与上下文

**Feature**: `011-singing` | **Modules**: `MMCore`（`AssistantCommand`）、`MMConversation`（`TagParser`、`SongCoordinator`、`RealtimeTextConversationEngine`）

本契约对 003 `contracts/tag-protocol.md`、`contracts/conversation-engine.md` 做 additive 扩展；实施时同步合并进 003 文档并注明 011 为来源。

## 指令标签（CMD）

| ID | 规则 |
|---|---|
| CMD-1 | `AssistantCommand` 新增 `sing`、`singAgain`；解析沿用 T-8–T-10，未知值丢弃并警告。 |
| CMD-2 | 指令事件顺序沿用 C-1–C-4；只有 `<cmd:sing>` 而无可播文字时按 C-3 发出 `assistantSpeechStarted` / `assistantSpeechEnded`。 |
| CMD-3 | 能力不可用时 instructions 不含唱歌说明（FR-001）；若仍收到 `sing` / `singAgain`，协调器播放 `SongNotice.unavailable`，不得崩溃。 |
| CMD-4 | 离线引擎不发出这两个指令（C-4）。 |

### 写给模型的说明（能力可用时追加到 instructions，单源 `SongInstructions.text`）

```
7. 只有当用户明确要求你“现在”唱歌时（例如“给我唱首歌”“唱个歌哄我睡觉”“能给我唱一首加油的歌吗”），
   先用一句很短的话答应（如“好呀，我给你写一首！”），然后在回答末尾插入 <cmd:sing>。不要自己把歌词说出来，
   歌由 App 帮你写好再唱。用户只是聊到歌曲或唱歌（例如“我昨天听了首好听的歌”“你喜欢唱歌吗”）时，绝对不要插入。
   用户点名要你唱某首现有的歌时，不要插入 <cmd:sing>；告诉他你只会唱自己写的歌，问他要不要按这个感觉给他写一首新的，
   他同意后再插入 <cmd:sing>。
   用户要你把刚才那首歌再唱一遍时，答应一句后插入 <cmd:singAgain>。
```

## 编排（SongCoordinator，CO）

```
<cmd:sing> ──► capability? ──否──► performSongNotice(.unavailable)
                 │是
                 ▼
          setSongComposing(true)      （思考姿态，≤ 300 ms）
          等待本轮最终转写（≤ R3 结论，初值 1.5 s）
          contextSource → SongBriefBuilder → SongComposer（≤ 20 s）
          SongRenderer（≤ 30 s）
          setSongComposing(false)
          performSong(.newSong) ──.started──► store.insert（首块入队后）
                 │rejected / 失败
                 ▼
          performSongNotice(.compositionFailed)（引擎忙 / 离线时静默）
```

| ID | 规则 |
|---|---|
| CO-1 | 协调器只消费 App 转发的引擎事件，不直接订阅引擎事件流（`AsyncStream` 单消费者）。 |
| CO-2 | 维护本轮 `sourceTurnID` 的最新最终 `userTranscript` 与 `userEmotion`；收到 `sing` 时若最终转写未到，最多等待 `transcriptWait`（初值 1.5 s，R3 实测后回写），超时以 `requestTranscript = nil` 继续并标记 `transcriptMissing`。 |
| CO-3 | 维护当前会话最近 ≤ 4 轮 `(userText, assistantText)` 的环形缓冲，供 `contextSource` 使用；会话停止时清空。 |
| CO-4 | 同一时刻只允许一个流程（`phase != .idle` 时新 `sing` / `singAgain` 忽略并记诊断）。 |
| CO-5 | 准备期（`composing` / `rendering` / `readyToPerform`）遵循“能不取消就不取消”原则：`userSpeechStarted`、普通聊天、离页、短暂切后台、实时连接波动与注视暂停均不取消（`SongCoordinator` 归属 App 级并在引擎重连后动态重绑）；歌曲生成完成时若引擎忙或不可立即开唱，进入 `readyToPerform`，等回到形象页且对话轮自然空闲后留 500 ms 换气停顿再开唱（仅前台已连接时累计 60 s 上限，超时静默丢弃）。仅用户明确喊停（转写命中明确取消词或轻点等待胶囊 `×`）、明确静音或切换离线模式时触发 `cancel(reason:)`：取消 composer / renderer、`setSongComposing(false)`、丢弃临时结果、不写歌本、不播说明。 |
| CO-6 | 创作或生成失败（含校验失败、超时、异常音频）→ `setSongComposing(false)` 后播放 `SongNotice.compositionFailed`；引擎忙 / 离线 / 未连接时不播放说明，只记诊断。 |
| CO-7 | `performSong` 返回 `.started` 后立即 `store.insert`（录音 + 条目），`firstPerformedAt = lastPerformedAt = now`、`completedOnce = false`；随后 `waitForSongEnd`，`.completed` 时 `markPerformed(completed: true)`。存储失败只记诊断，不影响演唱。 |
| CO-8 | `singAgain`：`store.mostRecent()` 为空 → `SongNotice.songBookEmpty`；否则加载录音经 `performSong(origin: .replay, introLine: nil)` 播放；`.started` 后 `markPerformed(at: now, completed: false)`，完成时 `completed: true`；不新增条目。 |
| CO-9 | 开头 / 结尾动作：`songEmotion` 为 happy / playful → `wave` / `heart`；gentle / concerned → `nod` / `heart`；其余 → `nod` / `nod`。只用既有 `ActionTag`。 |
| CO-10 | 指令到达到思考姿态事件发出 ≤ 300 ms；诊断记录 compose / render / 指令到首块耗时。 |

## 演唱入口（ConversationEngine.performSong，SP）

| ID | 规则 |
|---|---|
| SP-1 | `performSong` 是唯一演唱入口；App、协调器、DEBUG 不得直接操作 `AudioIO` 或 TTS 播放歌声。 |
| SP-2 | 前置校验与 009 PB 相同：未连接 → `.notConnected`；用户输入中 / 普通回答中 / greeting / 拍照 holdReplies / 另一首歌 → `.engineBusy`；静音 / 注视暂停 / 收音暂停 → `.mutedOrPaused`；离线 → `.offlineTransport`；音频为空 → `.emptyAudio`。被拒请求不排队。 |
| SP-3 | 伪轮机制复用 009：不发送伪造的 `userSpeechStarted/Ended`；以主动发言入口进入 speaking；不创建 `metricsByTurn` / recording turn；创建 DEBUG `TurnDebugRecord` 并标记 `song` 与 origin。 |
| SP-4 | 顺序：若 `introLine` 非空，先经当前 Active TTS 以 `introEmotion` 合成播放（普通句子管线，含口型 / 情绪事件，`openingAction` 在唱前一句起始触发）；唱前一句合成失败则跳过，不阻塞歌声。随后发出 `assistantEmotion(songEmotion)`，把 `audio` 切成 ≤ 200 ms 的块经 `AudioIO.enqueue(_, turnID:, interruptible: true)` 入队；歌声最后一块播放结束前约 1 s 或结束时触发 `closingAction`。 |
| SP-5 | `.started(songID:)` 只在歌声第一个非空块成功入队后返回；唱前一句已出声但歌声入队失败时返回 `.rejected(.emptyAudio)` 并结束伪轮。 |
| SP-6 | 打断沿用 003：注视插话（1a）、未注视停口令（1b）、静音、后台、系统中断、路由变化均可停止演唱；`waitForSongEnd` 返回 `.interrupted(reason)`；被打断不补唱、不重放。可向 DEBUG `LatencyRecorder` 记录 M_bargein 样本，但不得产生 M_answer / M_feedback 输入。 |
| SP-7 | 演唱期间未说话时不上传任何用户音频；本地人声闸门使用“播放期间”提高阈值（G-3）。 |
| SP-8 | 演唱伪轮不写入 004 长期记忆；触发它的普通应答轮照常记录。 |
| SP-9 | `setSongComposing(true)` 发出 `assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))`；`false` 发出 `assistantCueEnded`；重复调用幂等；用户开始说话时引擎按既有规则让位给 listening。 |
| SP-10 | `performSongNotice` 以固定脚本走同一伪轮管线（无歌声），返回语义同 greeting：首块入队才 `.started`。 |

## 上下文同步（CX-S）

| ID | 规则 |
|---|---|
| CX-S1 | `performSong` 前置校验通过后、唱前一句入队前，构造完整 instructions（persona + 记忆上下文 + 唱歌说明 + 当前 song note）经 `updateInstructions` best-effort 同步；ack 等待沿用 009 CX-6 的 3 s 上限，失败不阻断演唱，DEBUG 标记 `songContextSyncStatus`。等待后在 actor 内重新校验 SP-2，状态变坏则撤销 note 并返回相应 rejected。 |
| CX-S2 | note 模板：`【刚刚唱过的歌】小瓜刚刚给用户唱了一首自己写的原创歌《{title}》，歌词是：“{lyricsPlainText}”。写这首歌的原因：{reasonLine}。如果用户接着夸奖、追问歌名、歌词或为什么写这首歌，请结合这首歌自然回应；用户要求再唱一遍时输出 <cmd:singAgain>。` replay 时同样适用。 |
| CX-S3 | 生命周期沿用 009 CX-4 / CX-7：歌声未出声即结束则撤销 note；出声后保留到第一轮后续用户回应完成，之后重连不再携带。 |
| CX-S4 | greeting note 与 song note 互斥：新 note 覆盖旧 note；两者不同时出现在 instructions 中。 |
| CX-S5 | note 只含标题、歌词、缘由与固定说明，不含用户语音转写、记忆原文以外的隐私推断或密钥。 |

## 固定说明脚本（SN）

| SongNotice | 文案 | 情绪 |
|---|---|---|
| `compositionFailed` | 哎呀，这首歌我还没写好，下次一定唱给你听。 | playful |
| `unavailable` | 我现在还唱不了歌呢，我们先聊聊天好不好？ | gentle |
| `songBookEmpty` | 我还没给你唱过歌呢，要不要我现在写一首？ | playful |

文案单源维护于 `MMConversation`，不使用模型生成；修改需同步测试期望。

## 测试要求

- TagParser：`<cmd:sing>` / `<cmd:singAgain>` 纳入 T-8–T-10 与随机切分参数化测试。
- 协调器（fake engine / composer / renderer / store / clock）：CO-2 转写等待与超时、CO-4 并发忽略、CO-5 各取消源不写歌本、CO-6 失败说明与忙时静默、CO-7 首块后入库与完成标记、CO-8 replay 与空歌本、CO-9 动作映射、CO-10 思考姿态时延。
- 引擎（Loopback / FakeAudioIO / FakeTTS / FakeSession）：SP-2 拒绝矩阵、SP-4 顺序与唱前一句失败跳过、SP-5 started 时机、SP-6 1a / 1b 打断与 outcome、SP-7 上传字节为 0、SP-8 指标与记忆排除、SP-9 cue 幂等、CX-S1–S4 note 拼接与生命周期、greeting / song note 互斥。
