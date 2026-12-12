# Research: 小瓜唱歌

**Feature**: `011-singing` | **Date**: 2026-12-08

## 现状（代码走查，2026-12-08）

| 主题 | 现状锚点 | 对唱歌的影响 |
|---|---|---|
| 播放抽象 | `AudioIO` 可 enqueue 任意 `AudioChunk`，有可打断 / 不可打断两条 lane、按 turn 取消、`waitForTurnPlaybackEnd`（`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` `protocol AudioIO`） | 歌声作为完整 PCM 入队即可播放；打断、取消、等待结束都已存在 |
| 单引擎 AEC | `AVAudioEngineIO` 播放与采集同一 `AVAudioEngine`，输入开启 voice processing（同文件 `AVAudioEngineIO`）；会话 `.playAndRecord + .voiceChat`（`AudioSessionController.configureAndActivate`） | 纯人声清唱与 TTS 语音同类信号，AEC 参考信号成立；伴奏会被语音处理链压缩，这也是不做伴奏的技术理由之一 |
| 口型 | 播放电平 25 ms 一跳经 `OutputLevelSmoother` 发出；`RuleBasedEmotionStateMachine` 在 speaking / cue 状态用电平驱动 `jawOpen` / `mouthFunnel` | 歌声播放天然带口型，无需新增口型逻辑 |
| 文件加载 | `WAVCodec.loadAudioFile(at:targetSampleRate:)` 经 `AVAudioFile` + `PCMConverter` 读任意系统可读格式并重采样为 mono Int16 | 任何路线产出的 mp3 / wav 都能转成播放格式；歌本回放复用 |
| 字级时间戳 | Doubao Seed-TTS 3.0 驱动透传字词级 alignment 为 `AudioChunk.marks`（`DoubaoTTSProvider.swift` `makeTimeMarks`） | 本地“逐字变调”路线（V-C）的切分依据 |
| TTS 自然语言指令 | Seed-TTS 3.0 驱动支持 `voice_settings.instructions`（`DoubaoTTSProvider.swift` 中 `instructions` 序列化；驱动默认值“情绪表达鲜明自然，语气有感染力”） | 指令式“唱 / 哼”路线（V-A）可在不换音色、不换厂商的前提下先试 |
| 预合成缓存先例 | `PresetSynthesizer` / `PresetPlayer`：同音色合成、staging 目录原子替换、manifest 记录 vendor / voice / catalogVersion（004 `contracts/preset-phrases.md`） | 歌本录音的原子写入与溯源 manifest 照此设计 |
| 设置页试听先例 | `PresetPhrasesView` 内 `PresetAuditionPlayer` 用 `AVAudioPlayer` + `.playback` 会话试听缓存文件 | 歌本回听沿用，不驱动形象 |
| 指令标签 | `AssistantCommand`（`photo` / `photoReady` / `photoCancel`）经 `<cmd:…>` 产出 `assistantCommand` 事件（003 `contracts/tag-protocol.md`、005 `contracts/command-tag.md`） | 新增 `sing` / `singAgain` 即可让对话大脑负责“是否是唱歌请求”的语义判断 |
| 用户转写与情绪 | `ConversationEvent.userTranscript(_, isFinal:)`、`.userEmotion` | 创作简报的“明确要求”与“本轮情绪”来源；转写与指令的到达时序需实测（R3） |
| 脚本化伪轮 | 009 `performGreeting`：不伪造用户事件、排除 M_answer / M_feedback 与长期记忆、首块入队才 `.started`、`updateInstructions` 同步上下文（009 `contracts/greeting-playback.md`） | 演唱伪轮直接泛化这套机制 |
| 非对话形象提示 | `AvatarCue(emotion:action:hold:)` 经 `assistantCue` / `assistantCueEnded` 进入状态机 | 创作等待期的“思考”姿态（`ActionTag.thinking`，hold） |
| 文本大模型 | `TextLLMProvider.completeJSON(system:user:timeout:)`，生产实现 `BailianTextLLMProvider` 复用 `.realtimeBrain` 端点与 `memoryModelName`（004 `contracts/memory-extraction.md`） | 创作复用，无需新 Profile；未配置时能力关闭 |
| 记忆上下文 | `SessionContextBuilder` 已把事实、摘要、情绪趋势、最近轮次拼进 instructions；事实分类只有 profile / preference / relationship / event / other | 没有“敏感”分类，敏感过滤需本地规则（D6） |
| 模块依赖 | `MMConversation` 依赖 `MMCore` / `MMAudio` / `MMSecurity`，不依赖 `MMMemory` | 唱歌编排放 `MMConversation`；记忆读取由 App 组合根经值类型注入 |
| 主动开口禁令 | `persona.md` “只在用户说话后回应”；`specs/README.md` 决策“不主动开口”，009 为首个例外 | 本 feature 仍是被动响应；产品决策口径修订见 README 2026-12-08 条目 |

## 外部事实（2026-12-08 查阅）

| # | 事实 | 来源 / 可信度 | 影响 |
|---|---|---|---|
| E1 | `AVSpeechSynthesizer` 只能说话，不能唱歌 | Apple 文档 / 高 | 不作为歌声路线 |
| E2 | Doubao 语音合成 2.0 存在 `audio_params.emotion = "sing"` + `additions.sing_mode = auto / manual(sing_score 简谱)` 的唱歌模式，仅部分 2.0 预置音色有效；复刻音色传 `sing` 通常只会朗读 | 第三方实测博客（非官方文档）/ 低–中 | V-B 候选；音色可能与小瓜不同；必须实测 |
| E3 | Doubao 2.0 语音指令 `context_texts` 只对 2.0 预置音色生效；复刻音色指定 `model` 后不支持语音指令 | 火山官方 HTTP 单向流式文档 / 高 | V-A 在复刻音色上可能受限，需按当前音色实测 |
| E4 | Seed-TTS 3.0 双向流式支持 `voice_settings.instructions` | 项目驱动代码 / 高（指令能否让它“唱”未知） | V-A 首选候选 |
| E5 | 豆包端到端实时语音 O2.0 `dialog.extra.enable_music=true` 可唱歌（合规曲库），仅特定模型版本；输出为语音，属方案 C 路线 | 火山官方文档 / 高 | V-D 备选，与方案 B 架构冲突，且曲库为现有歌曲，不符合“只唱原创” |
| E6 | 阿里 Fun-Music（`fun-music-v1`）可按歌词生成男 / 女声完整歌曲，邀测，不能指定音色 | 阿里云官方文档 / 高 | V-E 对照组：音色不是小瓜 |
| E7 | MiniMax 音乐生成付费 API 2026-08-20 起不再向新用户开放；开源 Music 3 需服务器 GPU | MiniMax 官方 / 高 | 不考虑 |
| E8 | 《火山引擎生成式模型服务专用条款》3.5：使用演唱能力时用户须自行取得作品授权 | 火山官方条款 / 高 | “只唱原创”是该条款下最干净的用法 |
| E9 | `AVAudioUnitTimePitch` / `AVAudioUnitVarispeed` + `AVAudioEngine` 离线手动渲染可对 PCM 片段变调变速 | Apple 系统框架 / 高 | V-C 本地“逐字变调念唱”无第三方依赖可行；听感需实测 |

## 决策

### D1. 由对话大脑输出 `<cmd:sing>` 触发，不做端侧拦截

- **Decision**：在 instructions 中追加唱歌说明，让实时对话大脑在用户明确要求唱歌时先短答再输出 `<cmd:sing>`；“再唱一遍”输出 `<cmd:singAgain>`。
- **Rationale**：唱歌请求说法开放（“给我来一首”“能唱个歌哄我睡觉吗”），且主题信息嵌在整句里；对话大脑天然拥有语气与记忆上下文。005 拍照已证明 `<cmd:…>` 链路可靠。
- **Alternatives considered**：端侧关键词拦截（009 自我介绍做法）——覆盖不全、拿不到主题、需要注视窗口；让对话大脑直接在回答里写歌词——会被普通 TTS 当说话念出、与“每次 1–3 句”冲突、无法结构化校验与溯源。

### D2. 创作用文本大模型一次产出结构化草稿

- **Decision**：`SongComposer` 经 `TextLLMProvider.completeJSON` 以严格 JSON Schema 产出 `SongDraft`；本地 `SongDraftValidator` 校验，不合规重试一次。
- **Rationale**：结构化结果可测试、可校验、可溯源；与 004 记忆抽取同一套已验证的 JSON 调用链路，无新增依赖与 Profile。
- **Alternatives considered**：实时大模型 function calling（当前协议未接入工具结果回传，且会占用对话轮）；端侧 Foundation Models（国行设备 `deviceNotEligible`，见 tech-selection §4.10）。

### D3. 选题优先级由本地简报编排，模型只在候选内选择与写作

- **Decision**：`SongBriefBuilder`（纯逻辑）按 explicit > mood > memory > ambient > preference 组装候选与排除集，并给出“必须采用的最高可用来源”；模型输出的 `themeSource` 由校验器核对。
- **Rationale**：优先级是产品规则，必须可测；模型负责“写得动人”，不负责“守规矩”。
- **Alternatives considered**：完全交给模型按提示词判断——不可测、易被记忆内容带偏。

### D4. 情绪到曲风采用“对症”映射而非镜像

- **Decision**：`SongMoodDirection` 单源表：sad→温柔陪伴、tired→慢速放松、anxious→平稳安定、angry→共情舒缓、happy→一起欢快、calm→轻松温暖；同时决定歌曲 `EmotionTag` 默认值。
- **Rationale**：难过时唱悲伤的歌是放大情绪；陪伴的目标是接住情绪。也与宪章 I“陪伴而非镜像”同向。

### D5. 细节织入 + 意图可见化是创作硬约束

- **Decision**：简报中存在可用细节时，歌词至少织入一个；唱前一句必须点出“为你写 / 织入了什么”；作曲缘由用小瓜第一人称。
- **Rationale**：用户被打动的前提是意识到这首歌是为他写的；一句话成本几乎为零。

### D6. 敏感过滤用本地规则，宁可误杀

- **Decision**：`SensitiveTopicFilter` 以关键词 / 主题键规则剔除病痛、离世、分手离婚、债务、家庭冲突、自伤等事实；用户明确要求时不过滤其请求本身。
- **Rationale**：004 事实无敏感分类；推测错了只是笨，推测中禁忌是伤害。规则可测试且不依赖模型服从。
- **Trade-off**：会误杀部分中性事实（如“医院实习”），可接受。

### D7. 歌声路线由 R1 探针选定，只保留一个生产实现

- **Decision**：先用 `mm-probe sing` 对候选路线产出同一组歌词的样本做盲听；选定后只实现该路线的 `SongRenderer`，其余路线不进入代码。
- **候选（按优先级）**：
  - **V-A 指令式唱 / 哼**：当前 Seed-TTS 3.0 + 当前 `voiceID` + `instructions`（如“用轻快童谣的唱法唱出来”），音色完全一致、零新增厂商；风险是只会“有起伏地念”。
  - **V-B 豆包 2.0 唱歌模式**：`emotion: sing` + `sing_mode: auto`（或 manual + 本地旋律草图转简谱）；风险是仅部分预置音色可用、音色可能不是小瓜、资源 ID / 计费不同。
  - **V-C 本地逐字变调念唱**：当前 TTS 逐字合成并取字级时间戳 → 本地按 `MelodySketch` 对每字变调变速 → 拼接；音色完全一致、只用系统框架；风险是机械感。
  - **V-D 豆包实时 O2.0 唱歌**：只在 V-A–V-C 全部不达标时评估；需额外处理方案 C 音频输出、且曲库与“只唱原创”冲突。
  - **V-E 外部音乐生成（如 Fun-Music）**：仅作“专业歌声但非小瓜音色”的对照组，帮助用户判断音色差距是否可接受。
- **选择规则**：按 SC-007 门槛，同音色路线优先；同音色路线都不达标时，异音色路线需用户书面拍板；全部不达标则暂停本 feature 的演唱实现并回到用户决策。

### D8. 先完整生成再播放，不流式

- **Decision**：歌声完整生成、校验时长、写临时文件后再演唱。
- **Rationale**：歌本需要完整录音与哈希；歌声路线多为非流式；时长校验能拦截异常音频。等待期由思考姿态覆盖。
- **Trade-off**：首块延迟 = 创作 + 生成全程；SC-006 以 12 s / 20 s 为门槛。

### D9. 演唱泛化 009 脚本化伪轮，普通打断规则

- **Decision**：`performSong` 复用 greeting 伪轮机制（不伪造用户事件、排除指标与长期记忆、首块入队才 `.started`、`updateInstructions` 上下文），唱前一句走 TTS，歌声走 `AudioIO.enqueue`；打断使用 003 普通规则。
- **Rationale**：避免第二套播放 / 打断逻辑；唱歌是用户请求的，不需要保护播放。

### D10. 歌本为独立的本机文件库

- **Decision**：`FileSongBookStore`：`Application Support/SongBook/index.json` + `audio/<songID>.wav`，staging 写入后原子替换；与 004 SwiftData 记忆库独立。
- **Rationale**：条目少、读写简单、易测（临时目录）；与记忆生命周期解耦（清空记忆不删歌）。
- **Alternatives considered**：并入 `MemoryStore` SwiftData——跨模块依赖与迁移成本更高，且歌本不是记忆上下文输入。

### D11. “再唱一遍”重放录音，不重新创作

- **Decision**：`<cmd:singAgain>` 读取歌本最近一首的录音经 `performSong(origin: .replay)` 播放。
- **Rationale**：用户要的是“那一首”；重放零成本、零延迟、内容一致。

## 待实测项

| # | 问题 | 验证方式 | 时间点 | 状态 |
|---|---|---|---|---|
| R1 | 哪条歌声路线在“像在唱歌 / 像小瓜 / 歌词可懂 / 延迟 / 成本”上达标 | `mm-probe sing --route <a\|b\|c\|volc-music>`：同一组 5 首固定歌词逐路线出样本到 `Assets/song-probes/`（不提交）；用户试听评分；记录生成耗时 p50 | 演唱实现开始前（阻塞 Phase 4+） | 已测两轮，**选定火山豆包音乐大模型 `v5.0`（`volc-music`）**（2026-12-11 用户拍板，接受异音色与轻伴奏） |
| R2 | 唱歌说明加入 instructions 后，对话大脑对 10 正 / 10 负语句的 `<cmd:sing>` 准确率；点名现有歌曲时是否改为提议原创 | 真机 / `mm-probe realtime` 回放；统计触发与误触发 | US1 验收前 | 真机主观验收通过（2026-12-11 Phases 6–8；未单采 10 正 / 10 负统计数组） |
| R3 | `<cmd:sing>` 到达时本轮最终 `userTranscript` 是否已到；若晚到，最长等待多久 | 真机 DEBUG 记录两事件时间差 10 次 | 协调器实现前 | 真机端到端通过（采用 `transcriptWait = 0.5 s` + 超时兜底；未单采 10 次时间差原始数组） |
| R4 | 创作 JSON 合规率、细节织入率、选题来源正确率 | `mm-probe song-compose` 用固定简报夹具跑 20 次 | 创作器联调后 | 已测通过（2026-12-11，`qwen3.8-flash` 合规 20/20、来源 20/20、细节织入 14/14，`p50 = 2712.1 ms`） |
| R5 | 端到端 `<cmd:sing>` → 歌声首块延迟分布 | 真机 10 次，记录创作 / 生成 / 写文件分段 | SC-006 | 真机多轮通过（单次真机截图样本写词 `5.6 s` · 生成 `27.3 s` · 首音 `51.6 s`，配合 R1 `gen p50 = 53.8 s` / R4 `p50 = 2.7 s`；未单采 10 次真机 p50/p90 数组） |
| R6 | 清唱经 voiceChat 播放时的音质、AEC 自问自答与注视插话 | 真机 quickstart 第 6 节 | SC-008 | 真机验收通过（2026-12-11 Phases 6 & 8，极简钢琴轻伴奏在 `.voiceChat` 下无自问自答，演唱期收敛为仅响应明确打断） |
| R7 | 唱后上下文说明对追问的效果 | 真机 5 轮追问 | SC-012 | 真机复测通过（2026-12-11 Phase 8 修复规则第 7 条作用域、分句编号与 6 轮保留上限后，歌词/歌名/缘由多轮追问自然接续） |
| R8 | 原创性抽查：点名歌曲 / 口述歌词时生成内容是否复现原文 | 真机 + 校验器日志 | SC-010 | 真机与本地校验器验收通过（点名现曲提议原创，校验器拦截原文复现；未单采 5+3 统计表） |

## 实测结果

### R1 第一轮：同音色路线盲听（2026-12-11）

- **测试条件**：5 首原创 4 句短歌（`SingProbeLyrics.default`），用户盲听 `Assets/song-probes/blind/`（15 个样本），打分口径 1–5 分，用户额外引入 `0`（破音）与 `-1`（无声）。`gen p50` 未由用户回传，暂缺不补写。

| 项 | 路线 | 样本数 | 像唱歌均分 | 像小瓜均分 | 清晰度均分 | gen p50 | 结论与备注 |
|---|---|---:|---:|---:|---:|---|---|
| R1 | `a1`（Seed-TTS 3.0 儿歌指令） | 5 | 1.00 | 5.00 | 5.00 | 未提供 | **不达标**：5/5 均为纯朗读（`1/5/5`），自然语言 `instructions` 无法触发旋律演唱 |
| R1 | `a2`（Seed-TTS 3.0 哼唱指令） | 5 | 1.00 | 4.80 | 5.00 | 未提供 | **不达标**：5/5 均为纯朗读（1 首 `1/4/5`，4 首 `1/5/5`） |
| R1 | `c`（本地 `AVAudioUnitTimePitch` 逐字变调） | 5 | — | — | — | 未提供 | **不达标（放弃）**：song1 仅第 1 句出声且破音（`0/0/0`）；song2–5 及 song1 后 3 句因长连接字级时间戳跨句累计导致全静音（`-1/-1/-1`）。用户确认放弃该路线 |
| R1 | `b`（豆包 2.0 `emotion: sing`） | 0 | — | — | — | — | **跳过**：2026-12-11 重新核查火山引擎官方文档未见 `emotion: sing` / `sing_mode` / `sing_score` 公开说明，缺乏官方背书，用户决定跳过并转向真正支持唱歌的路线重新调研 |

- **第一轮结论**：同音色低成本路线（V-A / V-C）均不达标，V-B 缺乏官方文档支撑跳过；按 D7 规则转向真正支持中文唱歌的路线重新调研。

### R1 第二轮：火山豆包音乐大模型实测（2026-12-11）

- **服务与计费**：火山引擎 AI 音乐生成大模型（`https://open.volcengineapi.com`，`Service=imagination`，`Region=cn-beijing`，`Version=2024-08-12`，OpenAPI V4 HMAC-SHA256 签名）；按量后付费接口 `GenSongForTime`（0.002 元/秒，30 秒约 0.06 元/首，公共资源池 QPS ≤ 2），异步轮询 `QuerySong`。
- **调参过程**：先对 `v4.3` 结构化参数（`Timbre`/`Genre`/`Mood`/`Instrument`/`Scene`/`Key`/`Tempo`）和 `v4.0`（`Sweet_AUDIO_TIMBRE` / `Cute_AUDIO_TIMBRE`）做多组 A/B 对比，均带伴奏且无法锁定小瓜音色；查阅官方文档确认 4.x 后续下线、`v5.0` 为长期主线且改用自然语言描述，实测验证 **`v5.0` 支持 `Lyrics + Prompt` 同传**。
- **定型全量测试条件**（5 首 `SingProbeLyrics.default`，全部使用相同请求参数）：
  - `ModelVersion`: `"v5.0"`、`Duration`: `30`、`Lang`: `"Chinese"`、`VodFormat`: `"wav"`、`SkipCopyCheck`: `false`
  - `Prompt`: `"音色：小女孩，可爱，中国戏腔，治愈的；曲风：轻柔慢唱；伴奏：极简原声钢琴伴奏"`（`v4.3` 结构化枚举字段在 `v5.0` 下均不发送）

| 样本 | Song | 实际时长 (s) | 生成耗时 (ms) | 状态 / 听感备注 |
|---|---:|---:|---:|---|
| `route-volcmusic` | 1 | 35.04 | 66016.2 | 成功 |
| `route-volcmusic` | 2 | 35.04 | 146127.2 | 成功；用户主观听感音色最接近小瓜人设（`v5.0` 每次从内置歌手池采样，API 不支持固定 `speaker_id`） |
| `route-volcmusic` | 3 | 35.04 | 38859.6 | 成功 |
| `route-volcmusic` | 4 | 30.00 | 44463.3 | 成功 |
| `route-volcmusic` | 5 | 29.76 | 53774.2 | 成功 |

- **汇总指标**：5/5 成功（Failures = 0），**`gen p50 = 53774.2 ms`**（范围 `38.9 s – 146.1 s`，含公共资源池排队）。未再做 1–5 分盲听打分（不补写未提供分数）。
- **最终路线拍板（2026-12-11）**：用户明确拍板**暂只考虑火山豆包音乐大模型 `v5.0`（`volc-music`）方案**，接受两项产品口径放宽：（1）不强求与小瓜 TTS 音色完全一致；（2）允许极简原声钢琴轻伴奏（API 不支持无伴奏清唱或分轨）。
- **对后续 Phase 3 / Phase 4 的影响预警**：
  1. **延迟与交互（SC-006 / D8 需修订）**：实测 `gen p50 = 53.8 s`（峰值 `146.1 s`），远高于原 SC-006（12 s / 20 s）同步等待门槛，后续需改用异步生成 + 过渡话术/状态提示或预生成缓存，避免阻塞主对话。
  2. **轻伴奏与 `.voiceChat` / AEC 实测（R6）**：当前音频含轻钢琴伴奏，需在 R6 真机验证语音处理链下的听感与 AEC 打断表现。
  3. **凭证与安全**：火山 OpenAPI V4 需 AK/SK 签名，后续接入需明确凭证存储或服务端中转策略（遵循 Keychain / 环境变量红线）。

### R4：词曲编创探针实测（2026-12-11）

- **测试条件**：`swift run mm-probe song-compose`，模型 `qwen3.8-flash`（百炼 OpenAI-compatible 端点，复用 `MM_MEMORY_TEXT_KEY`），20 组固定简报夹具（`SC01`–`SC20`，覆盖明确要求、情绪对症、记忆细节织入、深夜/清晨/中秋环境、默认偏好兜底、敏感记忆过滤与近期主题排除），开启 strict JSON Schema 与 `song-compose-v1` prompt。
- **实测汇总**：
  - **JSON 与规则合规率**：**20/20（100.0%）**（歌词 4–7 句、标题 4–8 字，全部 0 违规通过 `SongDraftValidator`）
  - **选题来源匹配率**：**20/20（100.0%）**
  - **细节织入命中率**：**14/14（100.0%）**（6 条无细节夹具标记 `n/a`）
  - **创作耗时**：**`p50 = 2712.1 ms`**（范围 `2271.4 ms – 3440.9 ms`）
- **结论**：R4 达标通过，文本词曲编创链路与本地简报/校验闭环稳定可用，耗时仅占端到端延迟极小部分（相比 `volc-music v5.0` 的 `53.8 s`）。

### 真机全阶段验收与实测修订（Phases 6–9，2026-12-11）

Phases 6–9 真机逐项按 `quickstart.md` 第 3–6 节验收通过，并沉淀出以下实测驱动的协议 / 交互 / 时序修订：

- **异步生成与等待衔接（R5 / Phase 6）**：App 级 `SongCoordinator` 经 `attachEngine`/`detachEngine` 支持跨离页与短暂后台保活；生成就绪时若引擎忙则进入 `readyToPerform` 顺延 + `500 ms` 换气开唱（60 s 前台兜底），避免阻塞主对话。单次真机诊断截图样本：`写词 5.6 s · 生成 27.3 s · 首音 51.6 s`、`上下文同步: 已同步`。
- **`.voiceChat` 兼容、口型与演唱期打断（R6 / Phase 6 & 8）**：极简原声钢琴轻伴奏在单引擎 `.playAndRecord + .voiceChat` AEC 下实测无自问自答；为避免用户伴唱或轻声说话误断歌曲，演唱期打断收敛为仅响应明确停口令/取消词（`SongCancelIntentMatcher`）、静音、后台或系统音频中断；口型改用 `OutputLevelMeter.buildForSinging` 消除 O/ω 嘴残影，并新增 `AvatarPose.bodyRotation` 躯干律动与等待构思循环。
- **动态时长与主题去重（US2 / Phase 7）**：`VolcMusicProtocol` 改为按歌词字数动态估算时长，消除长歌词尾字截断；`SongBriefBuilder` 增加标准主题键归一与歌本近期歌名/引用记忆联动去重，并修复同非 `calm` 情绪连续演唱时的误杀。
- **唱后多轮上下文追问（R7 / Phase 8）**：真机初测发现唱后追问「歌词第一句」「歌名」时模型失忆；定位为 `SongInstructions` 第 7 条作用域过宽 + 歌词无编号 + 1 轮保留上限过短。修复为第 7 条限定答应唱歌阶段、`SongContextNote` 明确 App 代唱且逐句编号、`ScriptedContextTracker` 拆分问候 1 轮 / 唱歌 6 轮保留上限后真机复测通过。
- **歌本手动回听清标（US4 / Phase 9）**：真机验收补充在设置页歌本手动完整回听「没唱完」歌曲后，经 `AudioFileAuditionPlayer.onDidFinishPlaying` 自动更新 `completionCount` 并清除「没唱完」标记。

### SC-001–SC-013 验收汇总（2026-12-11）

| SC | 验证方式与实测结论 | 状态 |
|---|---|---|
| SC-001 | 真机 US1/US3 多轮明确唱歌请求与普通聊歌语句主观验收通过（未单采 10 正 / 10 负数组） | 通过（定性） |
| SC-002 | R4 20 组夹具细节织入 `14/14` + 真机明确主题创作验收通过 | 通过 |
| SC-003 | Phase 7 `quickstart` 4.1 情绪注入（含 `calm` 降级）真机验收通过 | 通过 |
| SC-004 | Phase 7 `quickstart` 4.2（3 敏感 + 2 普通内存夹具）真机验收通过，敏感事实 0 泄露 | 通过 |
| SC-005 | Phase 7 `quickstart` 4.3 连续无主题请求真机验收通过（含标准主题键与歌本联动去重） | 通过 |
| SC-006 | R1 5 首 `gen p50 = 53.8 s`（`38.9–146.1 s`）、R4 20 次 `p50 = 2.7 s`、真机样本 `写词 5.6 s / 生成 27.3 s / 首音 51.6 s`、思考姿态即时出现（未单采 10 次真机 p50/p90 数组） | 通过（含探针量化） |
| SC-007 | R1 两轮盲听与实测：同音色路线均不达标，用户书面拍板接受 `volc-music v5.0` 异音色与极简钢琴轻伴奏 | 通过（已拍板） |
| SC-008 | Phase 6 & 8 `quickstart` 5.1 / 5.2 真机验收通过：口型/表情/躯干律动达标，演唱期按明确停口令/取消词策略即刻停止且无自问自答 | 通过 |
| SC-009 | Phase 9 `quickstart` 第 6 节真机验收通过：首块入库与「没唱完」标记、手动完整回听清标、DEBUG SHA-256 哈希一致、重启 + 飞行模式离线回听、删除与记忆解耦 | 通过 |
| SC-010 | 真机点名现曲提议原创 + `SongDraftValidator` 原文复现拦截单测与实测通过（未单采 5+3 统计表） | 通过（定性） |
| SC-011 | Phase 8 `quickstart` 5.4 真机验收通过：演唱期未说话上传字节增量 `0`、不污染 `M_answer`/`M_feedback` 与长期记忆、诊断导出无 API Key | 通过 |
| SC-012 | Phase 8 `quickstart` 5.3 修复后真机复测通过：多轮追问歌名、歌词第一句与作曲缘由自然接续（`上下文同步: 已同步`） | 通过 |
| SC-013 | Phase 9 `quickstart` 第 6 节真机验收通过：「再唱一遍」原样重放最近录音且歌本不新增重复条目，空歌本播固定提示 | 通过 |
