# 009-greeting US3 角色呈现与真机验收执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `24bb21e`（`main` 与 `origin/main` 同步，工作树干净；HEAD 为 `24bb21e feat(009): implement self-intro voice interception`）
- **关键基线**：US1/US2 已真机验收并收口；ledger 记载 US2 后全量单测基线 **644/644（68 suites）**；生产路径为阿里 realtime + 当前 Active 情感 TTS，经 `OfflineConversationEngine` 包装；无第三方依赖
- **拍板决议摘要**：1A 最小 additive 诊断增强；2A 预授权证据触发型窄范围 T049 修复。用户全按推荐项拍板，下篇原本即按推荐项写成无条件终态，无差量折叠

> **红线声明**
> - API Key 只存 Keychain/环境变量；严禁写入仓库、日志、测试夹具、诊断导出或本执行单。
> - 开发 / Debug 期间严禁擅自读取用户配置的其他模型厂商任何信息；验收只使用用户已配置好的当前服务。
> - 感知数据不上传 LLM；语音样本目录禁读禁提交。所有新增诊断只允许固定枚举、布尔、questionID、计数与脱敏错误类别，严禁新增用户语音转写采集。
> - `docs/handoffs/` 历史执行单只读留档；本设计阶段仅创建本执行单，未改任何代码 / 测试 / 配置 / tasks / ledger / map。
> - 未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/009-greeting/tasks.md`。
> - Swift 6 strict concurrency；纯逻辑测试先行；不引入第三方依赖；真机数据不得伪造。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：完成 009-greeting US3「听起来、看起来都像小瓜自己在说话」（T045–T049）：SC-007 随机问题冒烟、SC-006 短答上下文与重连窗口、SC-008 打断矩阵与角色呈现、SC-009/010 上传字节 / 指标 / 记忆 / 脱敏验收，并把真实结果回填 `research.md`。
- **选择理由**：US3 是 spec 剩余唯一 user story（P2）；US1/US2 已完成且真机验收，前置依赖已核验，无阻断。
- **摸底关键发现**：
  1. 现有 DEBUG 已能看 `lastGreetingQuestionID`、`greetingContextSyncStatus`、`greetingInterceptionStatus`、`uploadedAudioBytes`、M_answer/M_feedback 样本计数、记忆四表计数与 greeting trigger；但**不能观测 greeting note 是否仍处于“重连应携带”窗口**，因为 `lastGreetingQuestionID` 在 note 清除后仍保留，`synced` 也不会转回 inactive。
  2. 当前 greeting 为排除云端指标故意不创建 `metricsByTurn`（`RealtimeTextConversationEngine.swift:2974-2985`），这正确保证 M_answer/M_feedback 为 0；但也导致 `.userRequest/.debugPreview` 被打断时 `bargeInDetectedAt/playbackStoppedAt` 全部无处可写，**SC-008 要求的 M_bargein 目前无法产生样本**。这是必须先补的实现缺口，不是单纯真机记录问题。
  3. SC-006 要定向覆盖“笑话 / 今天过得怎么样”两类问题；现有 DEBUG 预览只能随机抽题，且生产规则避免相邻重复，无法确定性做到每类 3 轮。反复盲抽既不高效也不适合作为验收门禁。需要一个**仅诊断用途、固定走 `.debugPreview` 语义的定向题入口**，不得改变首次 / 用户主动生产触发路径。
  4. DEBUG `.debugPreview` 不消费首次状态，但按契约会在首句出声后写入 `lastQuestionID`（`RealtimeTextConversationEngine.swift:902-905`）；因此连续 10 次普通预览本身就在测试生产去重链路。采样只能统计真正 `.started` 且播完的 10 次，不能把 busy/rejected 的点击算作样本。

### 2. 决策清单与拍板结果

1. **US3 验收观测缺口如何补齐——已拍板：1A**
   - **1A（推荐）**：做最小 additive 诊断增强后再真机验收：① greeting note active 布尔诊断；② DEBUG-only 定向题入口（只限 `question.joke` / `question.today` 用于 SC-006，普通预览仍随机）；③ `.userRequest/.debugPreview` 被打断时只向 `M_bargein` 记录样本，仍绝不记录 M_answer/M_feedback。理由：没有这三项，SC-006/008 只能凭印象，无法满足强断言验收。
   - **1B**：完全不碰实现，只做现有 DEBUG 真机观察。*差量：删除下篇 Step 1–5 的代码/测试改动，仅保留验证；但必须承认 SC-008 M_bargein 无样本、重连 note 窗口不可直接观测、SC-006 定向题靠反复盲抽，US3 不能按本单强断言收口。*
2. **T049 文案 / matcher 返工授权边界——已拍板：2A**
   - **2A（推荐）**：预授权同单内进行**证据触发型、窄范围** T049 修复：只有 US3 真机验收重新暴露固定脚本文案错误、情绪/动作明显错配，或 contractual matcher 正/负例可复现缺陷时，才可改 `Greeting.swift` / `SelfIntroCommandMatcher.swift` 与对应测试；负例误命中底线仍为 0；严禁预防性改 matcher、严禁云端生成、严禁扩大模糊命中。
   - **2B**：不做同单预授权；一旦 R3/R5 或主动触发路径暴露文案/matcher 问题，立即停工并另起执行单。*差量：删除下篇 T049 窄范围返工权限，仅保留停工上报规则。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `GreetingQuestion.defaultBank` / `GreetingPlanner.makeScript` | `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift:14-20`, `:62-94` | 5 个候选问题；固定前两句、`happy/gentle/playful`、开头 `wave`、catalogVersion 1；生产随机选择排除上次实际播放 ID |
| `GreetingContextTracker` | `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift:134-160` | 本地 note 生命周期；`activeNote` 是否存在就是重连 instructions 是否携带 note 的唯一逻辑事实源 |
| `GreetingStateStore` | `Packages/MiniMateKit/Sources/MMConversation/GreetingStateStore.swift:14-19` | 只持久化首次消费布尔与上次问题 ID；DEBUG reset 会同时清掉二者 |
| `ConversationDiagnosticsSnapshot` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:143-249` | 已含上传字节、latencyRecorder、recentTurns、turnPhase、greeting trigger/question/sync/interception；新增字段必须放末尾并给默认值以保初始化兼容 |
| `ConversationEngineDiagnostics` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:269-285` | 现有诊断/调试操作协议；全仓仅 `RealtimeTextConversationEngine` 与 `OfflineConversationEngine` 两个 conformer |
| `performGreeting` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:828-912` | 先 update instructions 并等待 ack/3s timeout，再重校验状态，创建 greeting 伪轮；首块出声后写 lastQuestionID，非 DEBUG 同时消费首次状态 |
| `.firstSetup` 输入保护 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:1239-1250` | 保护播放期直接 reset gate、停识别窗并丢弃输入，不 send、不 finish、不创建云端轮次 |
| `.userRequest/.debugPreview` 1a/1b | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2325-2494` | 注视声学插话与未注视停口令复用 003 管线；当前只写 `metricsByTurn`，greeting 没有该对象 |
| greeting 伪轮指标/记忆排除 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2968-3017` | scripted greeting 不创建 `recordingTurns` 与 `metricsByTurn`，但创建 DEBUG `TurnDebugRecord` |
| greeting 播放事件/问题出声标记 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3283-3311` | 首个非空音频块前发 `assistantSpeechStarted/Emotion`；第三句 index 2 首次出声时置 `greetingQuestionAudible` |
| note 完成/清除 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3563-3625` | 非 greeting 后续轮 finalize/interruption 后 `completeFirstFollowupTurn` 并 best-effort clear；greeting 自身完成不清 note |
| reconnect instructions | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3998-4025` | `makeCurrentInstructions()` 统一拼 persona + extra + active greeting note；重连用同一 helper |
| DEBUG greeting 区块 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:91-118` | 已显示轮次阶段、trigger、questionID、sync、interception、首块延迟，并有普通预览/重置按钮 |
| 上传字节/指标/记忆计数 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:54`, `:314-335`, `:425-474` | `已上传音频`、M_* 样本计数和四表计数已可人工采样；“清空指标与字节计数”调用 `resetDiagnostics` |
| 首次触发协调与 DEBUG 调用 | `App/MiniMate/Screens/AvatarScreen.swift:934-1014` | `.firstSetup` 自动评估；`playGreetingDebugPreview()` 目前固定 `.debugPreview` 且丢弃 result；reset 后立即重新评估 |
| shush 非语音静音 | `App/MiniMate/Screens/AvatarScreen.swift:666-671` | “嘘”手势走 `conversationEngine?.setMuted(true)`，与语音静音指令是完全不同路径 |
| `LatencyRecorder` | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:10-25`, `:40-67` | `record/count/samples/p50/csv` 已存在，禁止重造百分位统计 |
| `TurnMetrics.mBargeIn` | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:65-94` | M_bargein 定义为 `bargeInDetectedAt → playbackStoppedAt`；普通轮由 metrics archive 记录 |

#### 3.2 环境与第三方依赖实测陷阱

- **无新增第三方依赖**：已核对本任务只需 Swift 标准库/Apple 框架与既有模块。
- **Swift 6.4 `Swift.Clock` 冲突**：若触碰时钟相关签名，继续显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **沙盒单测 cache**：若沙盒报 Clang Module Cache 权限错误，按 ledger 使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；普通本机终端仍用项目标准 `swift test`。
- **R1 已由用户确认真机通过但不是 SC-006 全量统计**：mid-session update 后 3+ 轮普通对话正常；本单仍必须只统计 `greetingContextSyncStatus == synced` 的 6 轮短答样本。
- **`resetDiagnostics` 会清空 latencyRecorder 与 uploadedAudioBytes**（`RealtimeTextConversationEngine.swift:1084-1090`）：真机采样顺序必须先完成/导出 SC-008 指标，再用清零做 SC-009 基线，否则会误删待记录数据。
- **DEBUG reset 首次问候会同时清掉 lastQuestionID**（`GreetingStateStore.swift:57-61`）：SC-007 连续 10 次随机预览期间严禁点“重置首次问候”，否则样本链被破坏并可能触发 `.firstSetup`。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift` | 微调 | 抽出单源脚本构造 helper，并新增 **internal** `makeScript(forcingQuestionID:)`；默认脚本文本、问题池、catalogVersion、随机排除语义保持逐字不变。T049 若被 2A 证据触发，也只在本文件改固定文案/问题表并递增 catalogVersion |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | `ConversationDiagnosticsSnapshot` 末尾新增 `isGreetingContextNoteActive: Bool`（默认 `false`）；`ConversationEngineDiagnostics` 新增诊断定向 preview 要求与默认 unsupported 实现 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 填充 note active 诊断；实现诊断定向 preview；仅在 `.standard` greeting 被 1a/1b 打断时直接记录一个 M_bargein 样本，仍不创建 greeting 的 M_answer/M_feedback 输入 |
| `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 微调 | 转发新增诊断定向 preview 到内部 realtime engine |
| `App/MiniMate/Screens/AvatarScreen.swift` | 微调 | `playGreetingDebugPreview` 增加可选 questionID 路由；普通 nil 仍走原 `.debugPreview`，定向非 nil 才走新增诊断 API |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 微调 | DEBUG 区显示 note active；增加“定向：笑话题 / 定向：今天题”两个 `#if DEBUG` 按钮；不显示转写、密钥或厂商私密信息 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingPlannerTests.swift` | 修改 | 先写 forced question helper 正/负例与固定脚本不回归测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingEngineTests.swift` | 修改 | 先写 note active 诊断、定向 preview、M_bargein 只记录 greeting 打断且不污染 M_answer/M_feedback 的测试 |
| `Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift` | 条件微调（仅 T049 触发） | 只有 2A 定义的可复现 matcher 缺陷出现时才可改；无证据严禁动 |
| `Packages/MiniMateKit/Tests/MMAudioTests/SelfIntroCommandMatcherTests.swift` | 条件微调（仅 T049 触发） | 与 matcher 缺陷修复同步补回归；SI-N1–N10 仍必须全 false |
| `specs/003-m2-voice-conversation/contracts/conversation-engine.md` | 微调 | additive 更新 G-2/G-5：greeting 打断可只记录 M_bargein；诊断新增 note active 与定向 preview 验收入口 |
| `specs/009-greeting/data-model.md` | 微调 | additive 记录 `isGreetingContextNoteActive` 与诊断定向 preview 事实口径 |
| `specs/009-greeting/contracts/greeting-playback.md` | 微调 | additive 澄清 MT-1：M_answer/M_feedback/长期记忆仍排除；`.standard` greeting 的 1a/1b 可只记录 M_bargein；补充定向 preview 仅诊断用途 |
| `specs/009-greeting/quickstart.md` | 微调 | 同步 5.2/5.3/6.1 的可执行采样口径：定向题按钮、note active 行、M_bargein 清零顺序 |
| `specs/009-greeting/research.md` | 修改 | 只按用户真机回报或实施者被授权实测的原始数据回填 T045–T048 结果；严禁预填或伪造 |

#### 4.2 明确不做清单（Non-Goals）

- 不修改 `specs/009-greeting/tasks.md` 勾选状态；不更新 `docs/HANDOFF_LEDGER.md` / `docs/CODEBASE_MAP.md`；不 commit/push，直至用户明确验收收口。
- 不执行 T052/T053 的 broad Polish；只有本节列出的 additive 契约/quickstart 同步属于 US3 验收必需。若实测推翻选型结论，立即停工上报，不擅自改 `docs/tech-selection.md`。
- 不新增第三方依赖、mm-probe 子命令、云端 fallback、离线 greeting、生产 UI 入口或新的音频上传路径。
- 不改变 `.firstSetup/.userRequest` 生产触发语义；定向题入口只允许 `.debugPreview`。
- 不采集/展示用户语音转写作为新增诊断；现有 `lastStopPhraseTranscript` 是既有 003 调试字段，本任务不扩展其用途。
- 不为了通过率预防性改 matcher、人格 prompt、固定文案或降低负例要求。

### 5. 精确接口与行为契约

#### 5.1 `GreetingPlanner` 单源定向构造（internal，不扩公共 planner API）

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMConversation/Greeting.swift`
  ```swift
  func makeScript(forcingQuestionID questionID: String) -> GreetingScript?
  ```
- **实现约束**：把现有三行 `GreetingScript` 构造提取为私有 `makeScript(selected:)`，现有 public `makeScript(lastQuestionID:selectionIndex:)` 与该 internal helper共用同一构造路径。禁止在 engine/App 复制前两句话或情绪/动作表。
- **行为口径**：
  - `questionID` 精确匹配 `questionBank` 中某个 `id` 时返回脚本；第三句文本、questionID 与所选问题一致。
  - 不匹配返回 `nil`，无 precondition、无部分脚本。
  - 定向构造**显式允许与 lastQuestionID 重复**；这是 SC-006 定向采样语义，不影响普通随机 `makeScript` 的排除规则。
- **兼容性**：internal 方法不出包；App 只传 questionID 字符串给诊断 API，不感知 planner helper。

#### 5.2 `ConversationEngineDiagnostics.performGreetingDebugPreview(questionID:)`

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`
  ```swift
  public protocol ConversationEngineDiagnostics: Sendable {
      // 既有成员不变 …
      func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult
  }

  public extension ConversationEngineDiagnostics {
      func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult {
          .rejected(.unsupported)
      }
  }
  ```
- **语义契约**：
  - 该 API 永远以 `.debugPreview` trigger 播放；不得消费首次状态；不得被 `.firstSetup` 自动触发或 `.userRequest` 拦截路径调用。
  - `questionID == nil` 必须等价于 `performGreeting(trigger: .debugPreview)` 的随机路径。
  - `questionID != nil` 仅接受 `GreetingQuestion.defaultBank` 的精确 ID；非法 ID 必须在任何 instructions update、TTS、turn、持久化写入前返回 `.rejected(.unsupported)`。
  - 有效定向 ID 显式允许连续重复，仅用于 SC-006；首句出声后仍按既有规则写 `saveLastQuestionID`。
- **实现接线**：`RealtimeTextConversationEngine` 增加 public wrapper 调 actor 私有重载；`OfflineConversationEngine` 纯转发。App 的普通“播放自我介绍”继续走旧 `performGreeting(trigger: .debugPreview)`，只有两个定向按钮调用新 API。

#### 5.3 `isGreetingContextNoteActive` 诊断字段

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`
  ```swift
  public var isGreetingContextNoteActive: Bool
  ```
  在 `ConversationDiagnosticsSnapshot` 存储属性与 init 参数列表末尾添加，init 默认值 `false`。
- **事实口径**：`RealtimeTextConversationEngine.makeDiagnosticsSnapshot` 必须以 `greetingContextTracker.activeNote != nil` 填充。它表示“若现在重建会话，initial instructions 会携带 greeting note”；不是 sync ack 状态，也不是 last question 展示状态。
- **DEBUG 展示**：`ConversationDebugPanel.swift` 在“上下文同步”下一行展示：`活跃（重连会携带）` 或 `不携带`。不得展示 note 全文之外的新隐私内容；note 本身也只含固定脚本与 questionID。
- **验收语义**：greeting 第三句已出声且第一轮后续回应未完成时必须为 true；第一轮后续回应完成后必须为 false；第一行未出声或问题未出声即结束时也必须为 false。

#### 5.4 standard greeting 的 M_bargein 采样

- **位置**：`RealtimeTextConversationEngine.executeBargeIn1a`（当前 `:2325-2419`）与 `executeBargeIn1b`（当前 `:2421-2494`）。
- **精确行为**：在两处现有 `audioIO.flush()` 后写 `playbackStoppedAt` 的位置抽出/调用私有 helper：
  ```swift
  private func markBargeInPlaybackStopped(turnID: UUID, detectedAt: TimeInterval)
  ```
  helper 必须：
  1. 以一次 `clock.now.timeIntervalSince1970` 作为 stoppedAt，照旧写入 `metricsByTurn`（普通轮行为不变）；
  2. 仅当 `runtimes[turnID]?.greetingTrigger != nil && runtimes[turnID]?.greetingInterruptionPolicy == .standard && metricsByTurn[turnID] == nil` 时，计算 `stoppedAt - detectedAt`；
  3. 仅当差值 finite 且 `>= 0` 时 `latencyRecorder.record(delta, metric: TurnMetrics.bargeInMetricKey)`；
  4. 不得创建 `metricsByTurn`、recordingTurn、`firstAudio*`、`userStoppedAt` 或任何 M_answer/M_feedback 输入。
- **边界**：`.firstSetup` 保护播放不启动 1a/1b 路径，因此不得产生该样本；UI interrupt、静音、后台、系统中断不属于 M_bargein 语音打断样本。
- **兼容性**：普通云端轮仍由既有 `archiveTurnIfNeeded → TurnMetrics.record` 记录 M_bargein，不得双重记录。

#### 5.5 真机验收事实口径契约（严禁伪造）

- **普通 DEBUG 预览采样**：只统计点击后实际开始播放并完整结束/被成功打断的样本。`.rejected`、busy 无播放、误触不计数。每次样本记录当时的 `lastGreetingQuestionID`。
- **定向题采样**：定向入口只消除随机性，不替代真实 session.update、TTS 播放、用户语音回应或模型接续判断；任何 `synced` 以外的样本都标记 invalid，不计入 6 轮分母。
- **主观项**：音色、情绪、动作、口型必须由用户真机判断；实施者不得用“事件单测通过”替代用户主观验收。
- **诊断脱敏**：所有新增 UI/日志/导出只能出现固定枚举、布尔、questionID、计数、毫秒与脱敏错误类别；禁止出现 API Key、Authorization header、厂商鉴权信息或新增用户转写。

### 6. 原子化施工步骤（自底向上）

- **Step 1：forced-question 纯逻辑与失败测试**
  - 改动文件：`GreetingPlannerTests.swift`, `Greeting.swift`
  - 改动要点：先写测试：合法 ID 精确出题、可与 lastQuestionID 重复、非法 ID nil、固定三句/情绪/动作/catalogVersion 不变；再抽单源构造 helper 并实现 internal 方法。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter GreetingPlannerTests`

- **Step 2：note active 诊断字段与 DEBUG 展示**
  - 改动文件：`ConversationEngine.swift`, `RealtimeTextConversationEngine.swift`, `ConversationDebugPanel.swift`, `GreetingEngineTests.swift`
  - 改动要点：新增默认字段并填充 `activeNote != nil`；DEBUG 增加一行；扩展现有 followup/reconnect 测试断言 true/false 窗口。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter 'GreetingEngineTests.followupTurnClearsGreetingContextAndSendsBestEffortClearUpdate|GreetingEngineTests.reconnectBeforeFirstFollowupKeepsGreetingContextInConnectInstructions'`

- **Step 3：诊断定向 preview API 与 App 接线**
  - 改动文件：`ConversationEngine.swift`, `RealtimeTextConversationEngine.swift`, `OfflineConversationEngine.swift`, `AvatarScreen.swift`, `ConversationDebugPanel.swift`, `GreetingEngineTests.swift`
  - 改动要点：按 §5.1/§5.2 实现；DEBUG 添加“定向：笑话题”（`question.joke`）与“定向：今天题”（`question.today`）按钮；普通预览按钮保持原随机路径。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter 'GreetingEngineTests.*Diagnostic.*|GreetingEngineTests.*forced.*'`

- **Step 4：standard greeting M_bargein 采样**
  - 改动文件：`RealtimeTextConversationEngine.swift`, `GreetingEngineTests.swift`
  - 改动要点：按 §5.4 在 1a/1b 停播时间写入点记录 greeting-only M_bargein；扩展 `userRequestGreetingUsesStandardInterruptiblePlaybackAndAllows1aBargeIn` 或新增测试，断言 M_bargein count 为 1 且 M_answer/M_feedback count 为 0；补 `.firstSetup` 保护输入下三者均为 0 的断言。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter 'GreetingEngineTests.userRequestGreetingUsesStandardInterruptiblePlaybackAndAllows1aBargeIn|GreetingEngineTests.firstSetupSuppressesUserAudioDuringProtectedPlayback'`

- **Step 5：契约与 quickstart additive 同步**
  - 改动文件：`specs/003-m2-voice-conversation/contracts/conversation-engine.md`, `specs/009-greeting/data-model.md`, `specs/009-greeting/contracts/greeting-playback.md`, `specs/009-greeting/quickstart.md`
  - 改动要点：只同步本单新增的观测字段、定向验收入口和 M_bargein 口径；不改产品需求、不改触发/隐私边界。
  - 最小验证命令：`git diff --check`

- **Step 6：自动化门禁与构建门禁**
  - 改动文件：无（只运行）
  - 最小验证命令：见 §7.4 全量门禁；必须先跑目标测试再全量。

- **Step 7：真机验收 T045–T048（用户执行，实施者记录）**
  - 改动文件：验收后 `specs/009-greeting/research.md`
  - 改动要点：用户在 iPhone 真机按 §7.2 操作并回报原始记录；实施者只把用户确认的数据如实写入 `research.md`。不得用模拟器或单测冒充真机结果。
  - 最小验证命令：无命令可替代；以用户确认文本/测量记录为验收证据。

- **Step 8：T049 证据触发窄返工（默认不执行）**
  - 改动文件：仅当 2A 的触发证据存在时为 `Greeting.swift` 和/或 `SelfIntroCommandMatcher.swift` 及对应测试
  - 改动要点：先补失败回归测试，再做最小文案/matcher 修复；修复后重跑受影响真机子矩阵。若需要扩大正向语义、降低负例、改云端 prompt/生成或触及 persona，立即停工上报。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter 'SelfIntroCommandMatcherTests|GreetingPlannerTests'`

- **Step 9：复审闭环前最终核对**
  - 改动文件：`specs/009-greeting/research.md`（仅真实结果）
  - 改动要点：核对验收记录完整、诊断无密钥、无意外文件；准备进入 task-review-loop。
  - 最小验证命令：`git status --short` + §7.4 全量门禁最终一遍

### 7. 确定性测试矩阵与验收门禁

#### 7.1 自动化测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `GreetingPlannerTests.swift` | 正例 | forced `question.joke` / `question.today` | `questionID` 精确等于输入；第三句逐字等于 bank 文本；前两句话逐字不变；情绪/动作为 `happy+wave/gentle/playful`；catalogVersion 不意外变化（文案未改时仍为 1） |
| `GreetingPlannerTests.swift` | 边界 | forced ID 等于当前 lastQuestionID | 仍返回该目标题（定向语义）；普通 `makeScript(lastQuestionID:)` 在同输入下仍不得重复 last |
| `GreetingPlannerTests.swift` | 异常反例 | unknown / empty forced ID | 返回 nil；不 precondition；无脚本副作用 |
| `GreetingEngineTests.swift` | 正例 | 定向 `.debugPreview` 连续两次 `question.joke` | 两次均 `.started(questionID: "question.joke")`；`hasConsumedFirstGreeting == false`；store last 为 joke；DEBUG trigger 为 `.debugPreview`；第三句 TTS 请求为笑话题原文 |
| `GreetingEngineTests.swift` | 异常反例 | 非法定向 ID | `.rejected(.unsupported)`；`instructionsUpdates`、TTS 请求、turn、store 写入全部保持调用前状态 |
| `GreetingEngineTests.swift` | 兼容回归 | `performGreeting(.debugPreview)` 普通随机路径 | 仍不消费 first；成功出声后写 lastQuestionID；脚本来自默认 bank；不要求随机分布 |
| `GreetingEngineTests.swift` | 正例 | note active 生命周期 | greeting 第三句出声后 true；第一轮后续回应 finalize 后 false；首轮前重连 true 且 reconnect instructions 含 note；完成后重连 false 且 instructions 不含 note/questionID |
| `GreetingEngineTests.swift` | 边界 | 第一行未出声 / 问题未出声即结束 | note active false；best-effort clear 语义不被破坏 |
| `GreetingEngineTests.swift` | 正例 | `.userRequest` 或 `.debugPreview` 1a 打断 | M_bargein count 精确为 1；样本 finite 且 >= 0；M_answer/M_feedback count 精确为 0；`assistantSpeechInterrupted(.userBargeIn)` 仍出现 |
| `GreetingEngineTests.swift` | 兼容回归 | `.firstSetup` 保护播放期强人声输入 | uploadedAudioBytes == 0；`finishUserTurn` count == 0；M_bargein/M_answer/M_feedback count 全为 0；不启动语音命令识别窗口 |
| `GreetingEngineTests.swift` | 兼容回归 | greeting 自然播完 | 既有断言保持：无记忆 turn、无普通 recording、LatencyRecorder 不新增 M_answer/M_feedback；事件序列严格 3 句 |
| `SelfIntroCommandMatcherTests.swift` | 兼容回归 | T049 未触发或触发后 | SI-P1–P10 全 true；SI-N1–N10 全 false；空串/纯标点/只叫“小瓜” false；不得为通过率放宽负例 |

#### 7.2 真机验收矩阵（用户执行；全部为强判定）

| 验收项 | 操作步骤 | 通过判定底线 |
| :--- | :--- | :--- |
| SC-007 普通随机题 | 保持在线、未静音、未暂停、DEBUG 面板在形象页；连续点击普通“播放自我介绍”，每次等播完且 `轮次阶段=空闲` 再下一次；记录 10 个成功样本的 `最近问题 ID` | 恰好 10 个 `.debugPreview` 成功样本；`i=2...10` 相邻 ID 重复数为 0；`Set(ids).count >= 3`；期间不得点 reset/定向按钮 |
| SC-006 定向短答 | 用“定向：笑话题”做 3 个 valid 样本，播放结束确认 `上下文同步=已同步` 且 note active 后回答“好呀”；用“定向：今天题”做 3 个 valid 样本，回答“好啊，我跟你说” | valid 样本 exactly 6；每类 3；通过数 >= 5。笑话 pass：直接开始讲笑话或明确围绕笑话续接；今天 pass：自然邀请/追问今天经历。反问“什么好呀”、只泛泛确认、完全换题均 fail。sync 非 synced 的样本记 invalid 不记分母；连续 2 次 invalid 视为上下文同步验收失败并停止 |
| SC-006 重连窗口 | 定向笑话题播完不回答，确认 note active=是；点“立即重连”，连上后回答“好呀”；等第一轮后续回答完成，确认 note active=否；再点“立即重连”，确认仍为否，再说一次“好呀” | 第一次重连后能按笑话题续接；第一轮完成后 note active 在第二次重连前已变否；第二次重连后仍否。若第二次仍像精确知道刚才笑话题一样续接，记为疑似 note 泄漏并停工排查 |
| SC-008 1a 注视插话 | 先点“清空指标与字节计数”；做 10 次成功 greeting 打断：5 次普通 DEBUG preview + 5 次语音主动“介绍一下你自己”触发。每次等 `剩余待播估算 > 2.0 s`，注视小瓜说“先别说了，我问你个事”，说完等后续回答结束再下一轮 | 10/10 当前 greeting 停止且不补播；后续回答用户新话题；M_bargein count 精确为 10、p50 < 300 ms；最近 greeting 轮次可见打断来源；无叠放 |
| SC-008 1b 未注视停口令 | 每次先恢复注视并确认连接/闸门可用、DEBUG 点播结果显示已开始；随后未注视小瓜说“别说了/停一下”，重复 3 次；每次等播放剩余满足窗口，且必须在未触发视线暂停的窗口内完成 | 3/3 停止当前 greeting；不开启新用户云端轮次；上传音频字节数不因停口令本身增加；出现 `.stopPhrase` 打断来源；视线暂停导致的停止不计入 1b 样本 |
| SC-008 `.firstSetup` 保护 | 清零指标与字节计数后点“重置首次问候”；播放中依次大声说：①“我问你个事” ②“别说了” ③“停一下” ④“安静” ⑤“别说话”；观察闸门、轮次、识别模式、上传字节 | 5/5 不停止首次问候；无 `userSpeechStarted`/新云端轮次；`端侧监听模式`保持休眠或不进入命令窗；上传音频增量 0 B；M_bargein 不新增。随后再做一次重置并用“嘘”手势或 DEBUG 静音开关验证非语音全局控制仍能中止/静音；若出声后被中止，之后不得自动补播 |
| R3 角色呈现 | 同一真机先听一轮普通回答，再听至少 5 次 greeting（可混用普通/定向），观察音色、口型、情绪、动作 | 用户确认：音色与当前 Active TTS 普通回答一致；开头开心并有 wave；陪伴句温柔；问题句俏皮；嘴型随音频开合；无标签文本被念出；无错位/叠放/明显迟滞到不可接受 |
| SC-009 上传字节与脱敏 | 等会话 idle 后点“清空指标与字节计数”，安静不说话完整播放一次 greeting；记录 before/after 已上传音频；目视 DEBUG 错误/同步状态/导出 CSV | 未说话 greeting 的上传音频增量精确 0 B；可见 trigger/questionID/sync/note active；未见 API Key、Authorization header、完整鉴权信息或厂商密钥 |
| SC-010 指标与记忆 | 重新开始会话并等记忆计数稳定（间隔 3 秒两次读取四表计数一致）后记录 baseline；安静播放一次 greeting，结束 2 秒后复查 M_answer/M_feedback 样本数与四表计数 | M_answer/M_feedback 样本数增量均精确 0；`轮次/摘要/事实` 计数增量均 0（会话表也不因 greeting 本身新增）；DEBUG recentTurns 能识别 greeting trigger/questionID；不得用后台记忆维护期的变化冒充通过，若计数不稳定则重取稳定 baseline |

#### 7.3 验收记录模板（必须原样记录原始值）

```text
日期 / 设备 / iOS / 构建 commit：
SC-007 ids（10）：[...]
SC-007 相邻重复数：__；unique 数：__
SC-006 joke valid/pass：__/3；today valid/pass：__/3；总 pass：__/6
SC-006 invalid 样本数与原因：__
SC-006 重连窗口：第一次 note active=__、结果=__；完成后/第二次 note active=__、结果=__
SC-008 1a DEBUG 成功：__/5；userRequest 成功：__/5；M_bargein n=__、p50=__ ms
SC-008 1b 成功：__/3
SC-008 firstSetup 五句忽略：__/5；上传增量=__ B；新云端轮次=__；非语音控制=__
R3 音色/情绪/动作/口型：通过或不通过；具体观察：
SC-009 上传 before/after/delta：__ / __ / __ B；脱敏检查：__
SC-010 M_answer before/after：__/__；M_feedback before/after：__/__；记忆四表 before/after：__
T049 是否触发：否 / 是（证据、改动、回归结果）：
备注：
```

#### 7.4 完整门禁命令清单

```bash
# 1. 目标纯逻辑与 greeting 测试
cd Packages/MiniMateKit && swift test --filter 'GreetingPlannerTests|GreetingEngineTests'

# 2. matcher 兼容回归（T049 未触发也必须跑）
cd Packages/MiniMateKit && swift test --filter SelfIntroCommandMatcherTests

# 3. 全量测试
cd Packages/MiniMateKit && swift test

# 4. 包内 MMConversation 按 iOS 编译（覆盖条件编译/并发诊断）
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 5. App 模拟器无签名编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 6. 文档/补丁格式与仓库状态
git diff --check
git status --short
```

### 8. 项目附加产出要求

- 按用户真机回报如实更新 `specs/009-greeting/research.md` 的 SC-006/007/008/009/010 与 R3/R5；不得补写用户未提供的逐条计数。
- 本单已包含必要的 additive 契约/quickstart 同步；不额外执行 T052/T053 broad Polish。
- 本任务不新增模块边界/生产入口/公共设施，`CODEBASE_MAP.md` 预计无需结构性更新；验收收口时仍按项目规则复核并在 `docs/HANDOFF_LEDGER.md` 记录 US3 结果、全量测试基线与遗留项。
- 用户明确确认验收前，严禁勾选 T045–T049 或 T052/T053，严禁 commit/push。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：私有 helper 命名、局部重构位置、DEBUG 按钮排版、注释格式、测试夹具组织方式（不得改变 §5 对外契约与断言底线）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现现有实现与本执行单锚点/契约不一致，或新增字段会破坏既有初始化兼容；
  2. 需要修改文件改动表之外的文件（T049 授权文件除外且必须有 2A 证据）；
  3. 需要改写既有测试预期、放宽 SI 负例、降低 M_answer/M_feedback/上传字节/记忆排除断言；
  4. 需要读取用户其他模型厂商配置、密钥、语音样本或新增转写/隐私诊断；
  5. 生产 `session.update`、TTS、端侧识别、shush/静音、重连链路出现与既有验收结论冲突的新阻断；
  6. 想通过修改 persona、让云端生成自我介绍、扩大 matcher 模糊命中或伪造真机记录来“凑过”验收。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

## 复审闭环记录

### 2026-12-06 US3 观测增强复审摘要

- Round 1 标准档独立只读复审（reviewer / SWE-2.1 High）：通过，阻断项 0；确认快照零修改、范围未越界、note active 生命周期、定向 preview additive 兼容、greeting-only M_bargein 不污染 M_answer/M_feedback。
- 非阻断观察：1b 停口令路径暂无纯逻辑 M_bargein 单测但共用 helper 且有真机矩阵兜底；极端 flush/stop 重入可能漏记一次；非法定向 ID 优先于连接状态返回 unsupported，符合契约。
- 最终门禁：`GreetingPlannerTests|GreetingEngineTests` 40/40；`SelfIntroCommandMatcherTests` 9/9；全量 649 tests / 68 suites / 0 failures；MMConversation iOS build 与 MiniMate simulator build 均成功。
- 未提前收口：T045–T049 真机验收未执行；未勾选 tasks；未回填 research；未 commit/push；未更新台账或地图。

### 2026-12-07 quickstart 6.1 竞态返工复审摘要

- 起因：用户真机 6.1 循环「DEBUG 播放自我介绍 → 不注视 1b 停口令 → 再播放」发现偶发断播及后续 preview 不工作；6.1 未记为通过，进入返工。
- Round 1 标准档独立只读复审（reviewer / SWE-2.1 High）：2 个阻断项；指出 TTS 持锁 yield 与取消/termination 可形成死锁，以及 teardown sequencing 测试存在固定 yield 空转假阳性。
- 处置：Fake/Doubao TTS 均改为锁内只取状态或 continuation、出锁 yield；新增并发 cancel/yield watchdog 回归；新增 input-discard waiter 观测，证明新 greeting 真实等待 teardown。
- Round 2：1 个阻断项；撤销 `.serialized` 后全量并行套件仍有 input-loop/event-recorder 调度偶发假失败。
- 处置：GI setup 改用 processed-input/direct recognizer 屏障；竞态回归用 test-only 入口直接调用生产 `startStopPhraseWindow`；保留真实音频输入路径集成覆盖；明确 TTS-5 为 cancelAll 返回后不得再产出。
- Round 3 标准档独立只读复审（reviewer / SWE-2.1 High）：通过，阻断项 0；确认 direct 1b hook 不绕过生产前置条件，TTS 锁反转结构移除，原真机症状生产路径闭合。
- 最终门禁：全量 swift test 连续 3 次均 654 tests / 68 suites / 0 failures；定向 greeting/interception 47/47；MMConversation iOS build 与 MiniMate simulator build 均成功；`git diff --check` clean。
- 未提前收口：quickstart 6.1 需用户重新真机验收；T045–T049 未勾选；未回填 research；未 commit/push；未更新台账或地图。

### 2026-12-07 DEBUG 拒绝可见性与 1b 验收口径复审摘要

- 起因：真机复测表明失败主路径是 003 视线暂停使播放停止、连接断开，随后 DEBUG preview 按契约以 `.mutedOrPaused` / `.notConnected` 拒绝，但 UI 无拒绝反馈。
- Round 4 标准档独立只读复审（reviewer / SWE-2.1 High）：通过，阻断项 0；确认序号化 DEBUG 点播状态无并发回写错位、文案与 rejection 契约一致，quickstart/handoff 的 1b 口径符合 003 视线暂停语义。
- 非阻断观察：会话停止/重启的极端时序可后续主动失效旧点播状态；quickstart 可进一步镜像 handoff 的 `.stopPhrase` 来源与上传字节强判定。
- 最终门禁：全量 swift test 654 tests / 68 suites / 0 failures；MMConversation iOS build 与 MiniMate simulator build 均成功；`git diff --check` clean。
- 未提前收口：quickstart 6.1 待用户按更新口径重新真机验收；T045–T049 未勾选；未回填 research；未 commit/push；未更新台账或地图。

### 2026-12-07 用户真机验收收口

- quickstart 5.1–5.3、6.1–6.3 与第 7 节 SC-009/SC-010 均由用户确认真机通过；SC-007 的 10 次 questionID 原始序列已回填 `research.md`。
- 009 三条用户故事与 Phase 9 收口任务全部完成；T049/T053 为条件任务，经评估未触发返工或选型修订。
