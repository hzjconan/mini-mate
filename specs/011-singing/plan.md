# Implementation Plan: 小瓜唱歌

**Branch**: `011-singing` | **Date**: 2026-12-08 | **Spec**: [spec.md](./spec.md)

**Input**: `/specs/011-singing/spec.md` 的功能规格

**Note**: 本计划按 spec→plan 模板编写；尚不代表已经开工。实施前仍须按项目工作流走 task-handoff / implement / review-loop。**R1 歌声路线探针是演唱实现的硬门禁**：R1 未选定路线前，只允许实施 Phase 1–3（探针、纯逻辑、创作链路），不得进入 Phase 4 之后。

## Summary

为小瓜增加“即兴写一首原创清唱短歌并唱给你听”的能力：用户明确要求唱歌时，实时对话大脑先短答并输出 `<cmd:sing>`；`SongCoordinator` 收集本轮转写、情绪、近期会话、经敏感过滤的记忆、情绪趋势、环境信号与歌本近期主题，由纯逻辑 `SongBriefBuilder` 按“明确要求 > 心情（对症）> 记忆推测 > 环境 > 偏好兜底”编排简报；`TextLLMSongComposer` 复用 004 文本大模型一次产出结构化 `SongDraft`（标题、4–8 句歌词、情绪、唱前一句、第一人称缘由、选题来源、引用记忆），本地校验后交给 R1 选定的唯一 `SongRenderer` 生成清唱歌声；引擎新增 `performSong`，泛化 009 脚本化伪轮，先用当前 TTS 说唱前一句、再经 `AudioIO` 播放歌声，口型 / 表情 / 动作 / 打断全部复用既有管线，并经 `updateInstructions` 同步“刚刚唱过的歌”上下文；歌声首块开播即写入本机“小瓜的歌本”，设置页可回听 / 删除，`<cmd:singAgain>` 原样重放最近一首。

主要技术路径：**`<cmd:sing>` 语义触发 + 纯逻辑选题简报 + 文本大模型结构化创作 + 单一歌声路线（R1 选定）+ 统一伪轮播放 + 本机文件歌本**。不新增第三方 SDK，不新增音频上传路径，不做伴奏、翻唱与主动提议。

## Technical Context

**Language/Version**: Swift 6（strict concurrency），SwiftPM tools-version 6.2

**Primary Dependencies**: Apple 平台框架（AVFoundation / CryptoKit / SwiftUI）；既有 `MMCore`、`MMAudio`、`MMConversation`、`MMSecurity`、`MMMemory`（仅 App 组合根读取）；`TextLLMProvider`（004）；歌声路线依赖由 R1 决定（a / c 无新增；b / e 为新云服务驱动，见 Complexity Tracking）；无第三方 SDK

**Storage**: `Application Support/SongBook/`（`index.json` + `audio/<id>.wav`）；不使用 SwiftData；API Key 仍只在 Keychain

**Testing**: `swift test`（macOS，Swift Testing）覆盖纯逻辑、创作器（fake TextLLM）、协调器（fake engine / composer / renderer / store）、引擎演唱（Loopback / Fake）与文件歌本（临时目录）；真机 iPhone 16 Pro Max 按 quickstart 验收音色、延迟、打断与上下文

**Target Platform**: iOS 26 真机为主；macOS 26 跑 Package 测试与 `mm-probe`

**Project Type**: iOS App + 本地 Swift Package 模块化单体

**Performance Goals**: `<cmd:sing>` → 思考姿态 ≤ 300 ms；`<cmd:sing>` → 歌声首块 p50 ≤ 75 s、p90 ≤ 150 s（2026-12-11 按 R1 `volc-music v5.0` 实测修订）；演唱中 M_bargein p50 < 300 ms；`<cmd:singAgain>` → 首块 < 1 s（不含模型应答）

**Constraints**: 无第三方 SDK；只唱原创（按 R1 拍板允许 `volc-music v5.0` 极简原声钢琴轻伴奏）；开发 / Debug 不得擅自读取用户配置的其他厂商信息；日志 / 诊断 / 歌本不含 API Key；遵守 003 静音、注视暂停、打断与后台规则；离线不提供创作

**Scale/Scope**: 单用户；每首 4–8 句、15–45 s、约 1–2 MB；歌本不设上限；2 个新指令值、1 个引擎入口族、1 个协调器、1 个设置页

## Constitution Check

*GATE: 在 Phase 0 research 前必须通过；Phase 1 design 后复查。*

| 原则 | 结果 | 说明 |
|---|---|---|
| I. 陪伴而非镜像 | PASS | 歌曲情绪按“对症”映射选择小瓜自己的表情，不镜像用户；形象只经情绪状态机事件驱动。 |
| II. 感知在本地，永不经过 LLM | PASS | 创作简报只含转写文本、`<user>` 情绪标签、记忆文本与日期；不含摄像头帧、表情系数、手势、视线。 |
| III. 度量先于假设 | PASS（有条件） | 歌声路线、触发准确率、转写时序、创作合规率、延迟、AEC、上下文效果列为 R1–R8；R1 为演唱实现硬门禁；验收报告给出 p50 / p90 与样本数。 |
| IV. 可替换边界 | PASS | 新能力挂在 `ConversationEngine` / `TextLLMProvider` / `SongRenderer` / `SongBookStore` 抽象上；厂商协议细节收敛在 Renderer / Driver 内部。`SongRenderer` 只有一个生产实现 + 测试 fake（与既有 `TTSProvider` / `FakeTTSProvider` 同理），不为未选中路线建实现。 |
| V. 纯逻辑可测（Test-First） | PASS | 简报编排、对症映射、敏感过滤、明确主题判定、草稿校验、旋律草图（如需）、协调器状态机、文件歌本全部先写测试。 |
| VI. 简单优先 | PASS（有条件） | 不引入第三方 SDK、不自建后端、不做多厂商路由；只实现一条歌声路线。若 R1 选中 b / e 需要新的云服务驱动，在 Complexity Tracking 补充理由后方可实施。 |
| VII. 隐私与密钥 | PASS | Key 不出 Keychain / 环境变量；歌本只存本机；溯源不含密钥；演唱不上传用户音频；创作请求不记录完整 prompt 到日志。 |

**Post-design 复查（Phase 1 后）**：设计满足以上各点。主要受控风险：R1（可能没有同音色路线达标）与 R5（延迟超出 12 s / 20 s）；两者不通过时按 research D7 / D8 回到用户决策，不得硬撑验收。

## Project Structure

### Documentation (this feature)

```text
specs/011-singing/
├── plan.md                       # 本文件
├── research.md                   # 现状锚点、外部事实、决策、R1–R8
├── data-model.md                 # 类型与公共 API
├── quickstart.md                 # 纯逻辑 + 探针 + 真机验收
├── spec.md                       # 需求规格
├── tasks.md                      # 任务列表
└── contracts/
    ├── song-composition.md       # 选题优先级、对症映射、敏感过滤、创作与校验
    ├── song-rendering.md         # R1 探针与 SongRenderer
    ├── song-performance.md       # 指令、协调器、performSong、上下文、说明脚本
    └── song-book.md              # 歌本存储与设置页
```

### Source Code (repository root)

```text
Packages/MiniMateKit/Sources/
├── MMCore/
│   └── AssistantCommand.swift                     # 增补 sing / singAgain
├── MMConversation/
│   ├── Song/
│   │   ├── SongTypes.swift                        # 新增：Request / Draft / Audio / Record / Capability / Notice 等
│   │   ├── SongBriefBuilder.swift                 # 新增：选题优先级、ExplicitThemeDetector、环境信号、节日表
│   │   ├── SongMoodDirection.swift                # 新增：对症映射表
│   │   ├── SensitiveTopicFilter.swift             # 新增
│   │   ├── SongDraftValidator.swift               # 新增
│   │   ├── TextLLMSongComposer.swift              # 新增：system prompt、schema、重试
│   │   ├── SongRenderer.swift                     # 新增：协议、FakeSongRenderer
│   │   ├── <SelectedRoute>SongRenderer.swift      # 新增：R1 选定路线唯一生产实现
│   │   ├── MelodySketcher.swift                   # 条件新增：仅 R1 选 b-manual / c
│   │   ├── SongBookStore.swift                    # 新增：协议、FileSongBookStore、InMemorySongBookStore
│   │   ├── SongCoordinator.swift                  # 新增
│   │   └── SongInstructions.swift                 # 新增：写给模型的唱歌说明、SongNotice 文案、context note 模板
│   ├── ConversationEngine.swift                   # 增补 performSong / waitForSongEnd / setSongComposing / performSongNotice、诊断字段
│   ├── RealtimeTextConversationEngine.swift       # 演唱伪轮、歌声分块入队、cue、上下文 tracker 泛化
│   ├── OfflineConversationEngine.swift            # 转发 / 离线拒绝
│   ├── Greeting.swift / GreetingContextTracker    # 泛化为 ScriptedContextTracker（greeting / song 互斥）
│   └── TagParser.swift                            # 无需改语法；新增值经 AssistantCommand 自动覆盖（补测试）
└── MMProbeCore/ + MMProbeCLI/
    └── SongProbe.swift                            # 新增：mm-probe sing / song-compose

Packages/MiniMateKit/Tests/
├── MMConversationTests/
│   ├── SongBriefBuilderTests.swift
│   ├── SensitiveTopicFilterTests.swift
│   ├── SongDraftValidatorTests.swift
│   ├── TextLLMSongComposerTests.swift
│   ├── SongBookStoreTests.swift
│   ├── SongCoordinatorTests.swift
│   ├── SongEngineTests.swift
│   ├── MelodySketcherTests.swift                  # 条件
│   └── TagParserTests.swift                       # 增补 sing / singAgain
└── MMCoreTests/                                   # AssistantCommand 枚举回归

App/MiniMate/
├── AppComposition.swift                           # 组装 composer / renderer / store / coordinator、capability、唱歌说明注入、contextSource（读 MemoryStore）
├── Screens/AvatarScreen.swift                     # 事件转发给 SongCoordinator、离页取消
├── Screens/Settings/SongBookView.swift            # 新增：歌本列表 / 详情 / 回听 / 删除
├── Screens/SettingsView.swift                     # 增加入口
└── Screens/Debug/ConversationDebugPanel.swift     # 唱歌诊断与预览入口

.gitignore                                         # 增加 Assets/song-probes/
```

**Structure Decision**: 唱歌的纯逻辑、创作、渲染、歌本与协调器全部放 `MMConversation/Song`，保持 `MMConversation` 不依赖 `MMMemory`；记忆读取在 App 组合根把 `MemoryFactSnapshot` / `SummarySnapshot` / `MoodTrend` 转为 `SongMemoryItem` 等值类型后经 `contextSource` 注入。播放只经引擎 `performSong`；App 只负责生命周期、事件转发与 UI。

## Phase 0: Research

研究结论已写入 [research.md](./research.md)。核心结论：

1. 播放、口型、打断、文件加载、伪轮与上下文同步均已有可复用实现，唱歌的新增工作集中在“选题 / 创作 / 歌声生成 / 歌本”。
2. 触发交给对话大脑的 `<cmd:sing>`（D1）；创作交给文本大模型的结构化 JSON（D2）；选题规则由本地纯逻辑守住（D3–D6）。
3. 歌声路线未定：Seed-TTS 3.0 指令唱（a）、豆包 2.0 唱歌模式（b，非官方证据）、本地逐字变调（c）、外部音乐生成对照组（e）；由 R1 盲听选定，同音色优先（D7）。
4. 先完整生成再播放（D8）；演唱泛化 009 伪轮、普通打断（D9）；歌本为独立本机文件库（D10）；再唱一遍重放录音（D11）。

Remaining research gates：

| Gate | 需要回答 | 不通过时处理 |
|---|---|---|
| R1 | 哪条路线达标（SC-007） | 同音色路线均不达标 → 用户决定是否接受异音色路线；全部不达标 → 暂停 Phase 4+，回到用户决策 |
| R2 | `<cmd:sing>` 触发准确率与点名歌曲改提议原创 | 调整唱歌说明文案；仍不达标则缩小承诺说法范围并更新 spec |
| R3 | 最终转写与指令时序 | 调整 `transcriptWait`；转写普遍缺失时改为从 `recentTurns` 取最近用户文本 |
| R4 | 创作合规率 / 细节织入 / 来源正确 | 调整 prompt（版本号递增）与 schema；不得放宽校验来凑通过率 |
| R5 | 端到端延迟 | 优先压缩创作 prompt 与歌词长度；仍不达标时与用户确认是否放宽门槛或改为“先说话后补唱” |
| R6 | voiceChat 下清唱音质与 AEC | 只调播放增益 / 闸门参数；不改为伴奏或独立播放器 |
| R7 | 唱后追问上下文 | 调整 note 文案；同步失败样本不计入 |
| R8 | 原创性 | 强化 forbiddenFragments 与 prompt；不得移除校验 |

## Phase 1: Design & Contracts

设计产物：

- [data-model.md](./data-model.md)
- [contracts/song-composition.md](./contracts/song-composition.md)
- [contracts/song-rendering.md](./contracts/song-rendering.md)
- [contracts/song-performance.md](./contracts/song-performance.md)
- [contracts/song-book.md](./contracts/song-book.md)

关键实现设计如下。

### 1. 能力与唱歌说明注入

- `AppComposition` 计算 `SongCapability`：在线对话可构造、`providerRegistry.makeTextLLMProvider` 返回非 nil、R1 路线 Renderer 可构造（凭证 / voiceID 有效）。
- 能力可用时把 `SongInstructions.text` 追加进 `SessionContext.extraInstructions`（位于记忆上下文之后）；因 009 已把初始连接 / 重连 / rolling reconnect 统一到 `makeCurrentInstructions()`，说明自然随重连保留。
- 运行中能力变坏（如 Renderer 失败）不热更新 instructions，由 CMD-3 的 `SongNotice.unavailable` 兜底；下次会话重建时重新计算。

### 2. 选题与创作（纯逻辑 + TextLLM）

- `SongBriefBuilder.build(_:)` 实现 BR-1–BR-11，随机源与 `now` / `timeZone` 可注入；节日表 `SongHolidayCalendar.default` 只含固定公历节日与小瓜生日（农历节日不做，避免引入换算表；记账）。
- `TextLLMSongComposer` 持有 `TextLLMProvider`，system prompt 与 JSON Schema 单源；两次尝试共享 20 s deadline（CM-3），取消协作。
- `SongDraftValidator` 与 `SensitiveTopicFilter` 均为纯逻辑。
- 文本模型实例：复用 `providerRegistry.makeTextLLMProvider` 新建一个独立实例（与 `MemoryMaintenance` 互不阻塞），遥测沿用 `textLLMTelemetryHandler` 并标记调用方 `song`。

### 3. 歌声路线（R1 后实施）

- Phase 1 先实现 `mm-probe sing`（路线 a / c 只依赖现有 Seed-TTS 驱动与系统框架；b / e 仅在用户提供凭证时运行），产出盲听样本。
- R1 结论回写 research 后，只实现选定路线的 `SongRenderer`：
  - 选 a：在 Doubao 驱动内增加“整段一次合成 + 指定 instructions”的独立请求路径（独立连接或 TTS FIFO 串行，RD-8），返回完整 PCM。
  - 选 b：新增同厂商唱歌模式请求（HTTP 单向流式），按需接入 `MelodySketcher` → 简谱。
  - 选 c：逐句复用 `TTSProvider.synthesize` 取 `marks`，`MelodySketcher` + 系统 `AVAudioEngine` 离线手动渲染（`AVAudioUnitTimePitch`）逐字变调 / 变速，拼接与句间停顿。
  - 选 e：新增外部服务 Driver 与 Profile 角色，需用户先在 Complexity Tracking 补充豁免理由。

### 4. 引擎演唱入口

- `ConversationEngine` 增补 `performSong` / `waitForSongEnd` / `setSongComposing` / `performSongNotice`（协议扩展默认 unsupported / nil / 空操作）。
- `RealtimeTextConversationEngine`：把 009 的 scripted-greeting 伪轮模式泛化为 scripted-performance（greeting / song / notice 三种内容），共享：前置校验、不伪造用户事件、主动发言入口、排除 metrics / recording、DEBUG 记录、首块回执 waiter、cleanup。
- 歌声播放：在伪轮的句子队列之后追加一个“预渲染音频段”条目，播放时发出 `assistantEmotion(songEmotion)`、把 `AudioChunk` 按 ≤ 200 ms 切块入队（复用 `AudioIO.enqueue` 的电平包络，从而口型、`remainingInterruptiblePlaybackDuration` 与打断窗口自然生效）；第一块入队后完成 waiter；`closingAction` 按剩余时长调度。
- `waitForSongEnd` 基于 turn 结束 / 打断事件完成；记录 outcome 供协调器标记 `completedOnce`。
- `setSongComposing` 发出 / 结束 `assistantCue`（`thinking` hold），幂等；不改变 `turnPhase`，因此用户开口时普通 listening 路径照常工作。

### 5. 上下文 tracker 泛化

- 把 `GreetingContextTracker` 泛化为 `ScriptedContextTracker`，持有 `enum ScriptedContextNote { case greeting(GreetingContextNote), song(SongContextNote) }`；`instructionsSuffix()` 按类型输出各自模板；`begin` 覆盖旧 note（CX-S4）。009 既有测试必须原样通过（行为不变）。
- `songContextSyncStatus` 与 greeting 共用 `GreetingContextSyncStatus` 枚举，诊断分字段展示。

### 6. 协调器与 App 接线

- `SongCoordinator`（actor）实现 CO-1–CO-10；`contextSource` 由 App 提供：在 MainActor 读取 `MemoryStore.memoryFacts()` / `memorySummaries()` / `moodSessions()` → `MoodTrend`，转换为值类型；`recentTurns` 由协调器自身缓冲；`recentThemes` 由协调器读歌本。
- `AvatarScene` 在既有事件循环中把 `userSpeechStarted`、`userTranscript`、`userEmotion`、`assistantText`、`assistantSpeechEnded`、`assistantCommand`、`connectionStateChanged` 转发给协调器；离开形象页 / 后台 / 停止会话时调用 `cancel`。
- 静音状态变化由 `AvatarScene` 在调用 `engine.setMuted` 的同一位置通知协调器。

### 7. 歌本与设置页

- `FileSongBookStore` 实现 SB-1–SB-10（`CryptoKit.SHA256`、`FileManager` 原子 rename）。
- `SongBookView` 实现 UI-1–UI-7；回听播放器复用 `PresetAuditionPlayer` 的实现模式（可抽成小型共享 `AudioFileAuditionPlayer`，若抽取则 `PresetPhrasesView` 同步改用，行为不变）。

### 8. DEBUG 面板

- 显示 `SongDiagnostics`；“唱歌预览”按钮：以固定夹具上下文走完整 compose → render → `performSong(.debugPreview)`（不写歌本）；“创作预览”按钮：只跑 compose 并展示草稿与违规；“注入情绪”选择器用于 SC-003。

### 9. 测试先行清单

- `SongBriefBuilderTests`：BR-1–BR-10、优先级冲突矩阵、ExplicitThemeDetector 正负例、节日 / 生日 / 深夜、排除主题、随机源注入。
- `SensitiveTopicFilterTests`：SF 正 / 负例、主题键前缀、文本检查。
- `SongDraftValidatorTests`：每种违规 + 合规样例。
- `TextLLMSongComposerTests`：重试、违规失败、超时、取消、共享 deadline、prompt 不含禁止数据。
- `SongBookStoreTests`：SB-1–SB-6、SB-9 与跨实例持久化。
- `SongCoordinatorTests`：CO-2–CO-10。
- `SongEngineTests`：SP-2–SP-10、CX-S1–S4、009 greeting 回归。
- `TagParserTests`：`sing` / `singAgain` 解析与随机切分。

## Phase 2: Implementation Sequencing

> 详细任务见 tasks.md。依赖顺序：

1. 契约同步与 `.gitignore`（Phase 1）。
2. R1 探针 + 用户盲听（Phase 2，与 3 并行）。
3. 纯逻辑选题 / 过滤 / 校验 + 创作器 + 歌本存储（Phase 3）。
4. **R1 门禁通过后**：选定 Renderer（Phase 4）。
5. 引擎演唱入口 + 上下文泛化（Phase 5）。
6. 协调器 + App 接线（US1 / US2，Phase 6–7）。
7. 呈现 / 打断 / 上下文验收（US3，Phase 8）。
8. 歌本 UI + 再唱一遍（US4，Phase 9）。
9. `swift test`、iOS build、R2–R8 实测回填、tech-selection 回写（Phase 10）。

## Risks / Mitigations

| 风险 | 等级 | 缓解 |
|---|---|---|
| 没有同音色路线“像在唱” | 高 | R1 前置盲听；c 路线保底音色一致；异音色需用户拍板；全部失败则暂停演唱实现 |
| 端到端延迟过长导致冷场 | 中高 | 先短答 + 思考姿态；限制歌词长度；分段耗时诊断；R5 不达标回用户决策 |
| 模型把歌词直接说出来而不是输出指令 | 中 | 说明中强调“不要自己说歌词”；R2 回放测试；若泄漏，普通 TTS 只会念出歌词，不致崩溃 |
| 敏感事实写进歌里 | 中 | 本地过滤（宁可误杀）+ 草稿二次检查；SC-004 夹具回归 |
| 生成内容撞车现有歌曲 | 中低 | prompt 禁止 + forbiddenFragments 校验 + 溯源记录；无法完全归零，已在调研中告知用户 |
| 路线 a 的 instructions 污染后续普通句子 | 中 | RD-8：独立连接或串行 + 回归测试 |
| 伪轮泛化破坏 009 greeting | 中 | 009 全部测试作为回归门槛；tracker 泛化行为不变 |
| 歌本写入中断留下孤儿文件 | 低 | SB-1 staging + 原子 rename + 启动清理 |

## Complexity Tracking

当前设计无宪法违规，无新增第三方 SDK。

| 条件项 | 触发条件 | 处理与决议（2026-12-11） |
|---|---|---|
| 新云服务驱动（火山豆包音乐大模型 `v5.0` / `volc-music-v5`） | R1 选定外部音乐生成服务 | **同音色路线不可用原因**：R1 首轮盲听证实 Seed-TTS 3.0 指令路线（a1/a2）5/5 为纯朗读（像唱歌均分 1.00），本地 `AVAudioUnitTimePitch` 逐字变调（c）存在破音与跨句静音，豆包 2.0 `emotion: sing`（b）缺乏官方文档支撑跳过。<br>**用户拍板记录**：2026-12-11 `research.md` R1 第二轮 5/5 成功（`gen p50 = 53.8 s`），用户书面拍板锁定火山豆包音乐大模型 `v5.0`，接受内置歌手池异音色与极简原声钢琴轻伴奏。<br>**凭证存储方式**：沿用 `MMSecurity` 既有体系，新增 `ProviderRole.songRenderer` 与 `SongRendererDriver`（`id = "volc-music-v5"`），AccessKey（`primarySecret`）与 SecretKey（`secondarySecret`）仅存 Keychain，零明文落盘与日志。<br>**对宪章 VI 的影响**：仅实现单一生产 `SongRenderer`（`VolcMusicSongRenderer`）+ `FakeSongRenderer`，使用原生 `CryptoKit` + `HTTPDataTransport` 实现 OpenAPI V4 HMAC-SHA256 签名，零第三方 SDK、零自建后端、零多厂商路由，复杂度受控。 |
