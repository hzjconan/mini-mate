# 003-m2-voice-conversation Phase 5（US3 听得出语气）执行单

- **状态**：已完成并验收收口
- **Git 基线**：`main` @ `d4fb9a9`（`feat(m2): implement dual-track barge-in, pout feedback & malformed tag recovery (003 Phase 6)`；工作区干净）
- **关键基线**：Swift 6 严格并发、Swift Testing；台账记录的最近全量纯逻辑单测基线为 **334/334（38 suites）**；003 US2 对话闭环与 US4 双轨打断已完成，002 情绪状态机、Thinking 姿态与 006/007 形象资产可用。
- **拍板决议摘要**：**1A / 2A / 3A**（2026-12-03 用户按推荐项定稿：测试加固 + 真机验收收口 US3；“语气优先”规则继续单点维护在 `Persona.tagProtocolInstructions`，不复制进 `persona.md`；真机不达标时先记录证据并停工上报，不预授权自动改 prompt）

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `.specify/memory/constitution.md`：API Key 只存 Keychain / 环境变量，严禁写入仓库、日志、测试夹具；严禁读取或上传 `Assets/voice-samples/`；开发 / debug 期间严禁擅自读取用户配置的其他模型厂商任何信息（本单不需要读取设置页、厂商配置或新增厂商文档）。
> - 感知在本地：摄像头帧、表情系数、手势、视线不得送入 LLM；本单不改动感知链路。
> - 陪伴而非镜像：用户语气只通过 `ConversationEvent.userEmotion` 进入 `EmotionStateMachine`，不得绕过状态机直接驱动渲染。
> - **设计阶段只写执行单**：本阶段仅创建本执行单，不改动业务代码、测试、规格或台账；实现阶段未经用户明确确认验收，不得勾选 `tasks.md`、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：`003-m2-voice-conversation` **Phase 5 / US3“听得出语气”（T039–T041）**。目标不是重写已有链路，而是闭环验收三件事：
  1. 确认注入给 realtime 会话的完整 instructions 明确包含“声学表现优先 / 语气优先”规则；
  2. 用确定性测试锁定 `<user>` 解析出的 `userEmotion` 在第一个 `assistantSpeechStarted` 之前发出；
  3. 由用户在真机按 quickstart 第四节用开心 / 平淡 / 低落三种语气说“我没事”，核对 Thinking 神情、调试面板 `<user>` 值与回答内容，并把结果写入 `research.md`。
- **选择理由**：任务追踪源中 Phase 5 是当前最早未完成的 P1 切片（`specs/003-m2-voice-conversation/tasks.md:99-107`）；US2 已完成，US4 虽后来居上已完成但不替代 US3。Phase 7 US5 为 P2，虽依赖上可并行，但优先级低于先收口 US3。
- **摸底关键发现**：
  1. **T039/T040 的实现主体已经存在**：`Persona.tagProtocolInstructions` 已包含声学优先与语气优先完整措辞（`Persona.swift:109,117`），`makeInstructions` 会拼接人格与标签协议（`Persona.swift:151-152`），引擎建连时注入该 instructions（`RealtimeTextConversationEngine.swift:2258-2264`）；现有集成测试已断言 `userSpeechEnded < userEmotion < assistantText < assistantSpeechStarted`（`RealtimeTextEngineTests.swift:838-840`）。
  2. **真正缺口是“验收证据与测试精确性”，不是核心生产代码**：现有 T039 测试只断言短句 `以声音语气为准`，未锁定声学优先的关键子句；现有 T040 集成测试使用单个大 `textDelta`，未显式覆盖 `<user>` 标签跨流式分片时的端到端事件顺序。
  3. **T041 无法由代理自动完成**：必须用用户真声在真机说三种语气并观察形象神情；代理只能先把测试与记录口径准备好，不能代替用户判定“开心 / 平淡 / 低落”。
  4. **历史夹具不是当前 prompt 证据**：`bailian-realtime-sample.jsonl` 中保存的是旧的 server_vad / 旧 instructions 夹具；台账已注明它仅用于解码回放，不得为了“同步 prompt”去改写历史夹具。

### 2. 待用户拍板的决策清单

1. **本阶段工作粒度**
   - **1A（推荐）**：按本单先收口 US3：只做测试加固与真机验收记录，不预改生产 prompt / 生产代码；若真机暴露问题，停工带证据回报后再决定是否调整 instructions。
   - **1B**：认为现有覆盖已足够，完全不加测试，只运行现有测试并进入真机验收。*差量：删除下篇 Step 1–2 对两个测试文件的修改，仅保留运行验证与 T041 记录。*
   - **1C**：暂时搁置 US3 真机验收，改做 Phase 7 US5。*差量：本单作废，需另行起草 US5 执行单；不推荐，因为 US3 是 P1 且只剩少量收口工作。*
2. **“语气优先”规则是否复制进 `persona.md`**
   - **2A（推荐）**：不复制，继续把该规则单点维护在 `Persona.tagProtocolInstructions`；`persona.md` 只保留人格与通用说话规则，避免同一行为规则双写漂移。
   - **2B**：在 `persona.md` 的“规则”中也加一条简短“回应时以用户声音语气为准”。*差量：下篇文件改动表新增 `Resources/persona.md`，并同步加强 `Persona.loadBundled` / instructions 测试；仍需保留 `tagProtocolInstructions` 的完整第 5 条作为精确协议。*
3. **真机语气不达标时的处理授权**
   - **3A（推荐）**：不预先授权自动改 prompt；实施方记录原始证据（实际 `<user>`、模型原文、回答摘要、Thinking 神情、是否复述出标签）后立即停工上报，由用户基于证据拍板是否调整 instructions。
   - **3B**：预授权实施方最多做 1 次窄范围 prompt 微调（只允许改 `Persona.swift` 第 1 / 第 5 条措辞与对应测试），然后由用户复测。*差量：文件改动表新增 `Persona.swift`，§6 增加一次 prompt 微调步骤，§9 相应放宽；不推荐，因为 M2a 已证明当前措辞使命中率从 1/3 提升到 3/3，先改 prompt 容易掩盖真人录音或上下文变量。*

---

## 下篇：面向实施方的零歧义施工图（按推荐项 1A / 2A / 3A 编写）

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| US3 任务定义 | `specs/003-m2-voice-conversation/tasks.md:99-107` | T039 instructions 语气优先；T040 `userEmotion` 先于首个 `assistantSpeechStarted`；T041 真机 quickstart 第四节并记录 |
| quickstart 第四节 | `specs/003-m2-voice-conversation/quickstart.md:48-50` | 用开心 / 平淡 / 低落三种语气分别说“我没事”，观察开口前神情、`<user>` 值与回答内容 |
| `persona.md` | `Packages/MiniMateKit/Sources/MMConversation/Resources/persona.md:1-13` | 只含小瓜人格、称呼与通用说话规则；按 2A 不加入语气协议细则 |
| `Persona.tagProtocolInstructions` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:101-134` | 第 1 条已要求基于音高、语速、停顿、音量、颤抖等声学表现；第 5 条已要求“以声音语气为准”并给出“我没事”正反口径 |
| `Persona.makeInstructions` | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:136-159` | 拼装人格设定 + 标签协议 + 可选扩展；realtime 会话实际注入入口 |
| realtime 建连注入 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2258-2264` | `context.persona.makeInstructions(extraInstructions:)` 传给 `session.connect(instructions:)` |
| `TagParser` `<user>` 约束 | `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift:43-45,70-82` | `<user>` 仅允许在回答最前面、每轮最多一次；正文或正文标签后出现则丢弃 |
| `SentenceSplitter` 忽略 `<user>` | `Packages/MiniMateKit/Sources/MMConversation/SentenceSplitter.swift:79-85` | `.userEmotion` 不进入 TTS、不触发分句 |
| 引擎发出 `userEmotion` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:1661-1705` | `processTaggedSegments` 中 `.userEmotion` 立即 `emit(.userEmotion(...))` 并写入调试轮次；随后同一循环才把 segment 喂给 splitter / 入队 |
| 引擎发出首个 `assistantSpeechStarted` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:1962-1989` | 首个音频块即将入队时在 `emitSentencePlaybackEventsIfNeeded` 发出；无可播文字兜底在 `finishTurnPlayback` 发 started→ended（`2015-2024`） |
| T039 现有测试 | `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift:137-163` | 已断言 instructions 包含全部枚举值与短句“以声音语气为准”，但尚未锁定声学优先关键子句 |
| T040 现有集成测试 | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:749-855` | 完整两句多标签对话；`838-840` 已断言 `userSpeechEnded < userEmotion < assistantText < assistantSpeechStarted`，`851` 断言调试轮次记录 `.tired` |
| 状态机消费 `userEmotion` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:267-279` | 仅在 Thinking 底层状态且未激活 cue 时更新 `baseEmotion` |
| 用户语气映射 | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:1469-1477` | `happy→happy`、`calm→neutral`、`sad/tired/anxious/angry→concerned` |
| 状态机既有覆盖 | `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift:145-236` | 已覆盖 6 值映射、Thinking 姿态、静息 ω 嘴形与 sad/happy 神情差异；本单不改 |
| 调试面板用户情绪 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:251-260` | “最近对话轮次”已显示 `用户情绪` 的 rawValue；T041 可直接使用 |
| M2a 语气实测结论 | `specs/003-m2-voice-conversation/research.md:87-89` | 强化声学优先 instructions 后 V5 从 1/3 提升为连续两轮 3/3；同时明确 `<user>` 不是高置信心理判断 |
| M2b 待填区 | `specs/003-m2-voice-conversation/research.md:95-120` | 当前真机指标与验收表仍有多项待填；US3 结果应新增小节，不混入 SC-003/007/008 表 |

#### 3.2 环境与第三方依赖实测陷阱

- **沙盒内 `swift test` Clang Module Cache 权限**：若在沙盒内跑单测，必须使用：
  `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；普通本机终端可直接 `swift test`。
- **Swift 6.4 `Swift.Clock` 命名冲突**：若新增测试辅助代码引用时钟协议，必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。本单推荐方案不新增此类代码。
- **历史 realtime 夹具 prompt 略旧**：`Kit/Tests/MMConversationTests/Fixtures/bailian-realtime-sample.jsonl` 是脱敏历史协议夹具，仅用于解码回放；严禁更新它来“对齐当前 instructions”，也严禁把其中 server_vad 配置当作当前 Manual 模式事实。
- **不得读取个人语音样本**：T041 是用户真机现场说话验证；实施方不得打开、转录、复制或上传 `Assets/voice-samples/`。
- **不得读取厂商配置**：真机验收只需要用户确认 App 已配置并联网；实施方不得打开设置页读取 profile、Key、厂商名或导出配置。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift` | 微调 | T039 测试加固：在现有 `personaMakeInstructions` 中补全“声学优先 / 开心说我没事不得标 sad / 听不出负面情绪标 calm”三段强断言；不新增测试文件 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 微调 | T040 测试加固：新增 1 个确定性集成用例，验证 `<user>` 标签跨多个 `textDelta` 分片时，`.userEmotion(.sad)` 仍严格先于首个 `.assistantSpeechStarted` |
| `specs/003-m2-voice-conversation/research.md` | 修改（仅在用户完成真机验收后） | 新增 “US3 语气真机验收（T041）” 小节，记录三种语气的实际 `<user>`、Thinking 神情、回答是否贴合、是否口播标签、结论与必要限制 |
| `specs/003-m2-voice-conversation/tasks.md` | 修改（仅在用户明确确认验收后） | 勾选 T039–T041；不得在复审或真机验收前提前勾选 |
| `docs/HANDOFF_LEDGER.md` | 修改（仅在用户明确确认验收收口时） | 滚动记录 US3 验收结论与任何已确认限制；若无非阻断遗留，只保留一条简短契约/验收记录 |
| `docs/handoffs/003-m2-phase5-us3-tone-handoff.md` | 修改（实施后） | 由 `task-review-loop` 追加复审闭环记录与验收证据 |

#### 4.2 明确不做清单（Non-Goals）

- **不修改生产代码与 prompt**：推荐方案下严禁修改 `Persona.swift`、`Resources/persona.md`、`TagParser.swift`、`SentenceSplitter.swift`、`RealtimeTextConversationEngine.swift`、`RuleBasedEmotionStateMachine.swift` 或任何 App / 音频 / TTS / realtime 源码。
- **不实施 Phase 7 US5**：不新增 `GazeGatePolicy`、主界面静音按钮、静音姿态或电视声闸门逻辑。
- **不实施 Phase 8 US6**：不新增口型电平接线、`<emo>` 播放对齐或 `<act>` 时间戳逻辑。
- **不更新历史夹具**：不改 `Fixtures/bailian-realtime-sample.jsonl` 或任何已录制协议夹具。
- **不读取/提交隐私与密钥材料**：不碰 `Assets/voice-samples/`、Keychain、环境变量值、厂商设置详情；不在日志或文档中写入 API Key。
- **不变更模块边界**：本单无 `CODEBASE_MAP.md` 预期更新；若实施方认为需要改地图，必须按 §9 停工上报。
- **验收前严禁勾选任务、严禁 `git commit` / `git push`**。

### 5. 精确接口与行为契约

#### 5.1 T039 — instructions 的语气优先事实口径

- **位置**：`Packages/MiniMateKit/Sources/MMConversation/Persona.swift`
- **事实口径**：运行时 realtime instructions 由 `Persona.makeInstructions` 生成；其中 `tagProtocolInstructions` 必须同时包含以下三类内容：
  1. `<user>` 位于回答最前面，取值覆盖 `UserEmotion.allCases`；
  2. 情绪判断必须优先依据“音高、语速、停顿、音量和颤抖等声学表现”，不是根据文字含义猜测；
  3. 当语气和文字含义不一致时必须“以声音语气为准”，且包含两个精确保护口径：开心或轻松地说“我没事”不得只因文字否定标 `sad`；听不出明显负面情绪时标 `calm`。
- **测试契约**：`FoundationalTests.personaMakeInstructions` 除现有 `full.contains("以声音语气为准")` 外，必须新增强断言：
  - `full.contains("必须优先依据音高、语速、停顿、音量和颤抖等声学表现")`
  - `full.contains("开心或轻松地说\"我没事\"时不得只因为文字像否定就标 sad")`
  - `full.contains("听不出明显负面情绪时标 calm")`
- **兼容性约束**：不得因为本测试修改 `Persona.swift` 当前措辞；若测试失败，说明现状与执行单事实口径冲突，按 §9 停工上报。

#### 5.2 T040 — `<user>` 流式分片下的端到端事件顺序

- **位置**：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
- **新增测试名（必须逐字使用，便于后续检索）**：
  `fragmentedUserEmotionPrecedesFirstAssistantSpeechStarted`
- **测试场景**：
  1. 使用既有 `EngineManualClock`、`FakeAudioIO(simulatedPlaybackDelay: .milliseconds(200), clock:)`、`ControlledRealtimeSession`、`FakeTTSProvider` 与 `makeEngine`；
  2. `startStandardEngine` 后用既有 `driveUserSpeech` 驱动一轮本地用户语音结束；
  3. 将 assistant 输出拆成至少两个增量发送，例如先 `session.emit(.textDelta("<us"))`，再 `session.emit(.textDelta("er:sad><emo:gentle>我在呢，先陪陪你。"))`，随后 `session.emit(.responseDone)`；
  4. 等待首个 `.assistantSpeechStarted` 出现；
  5. 强断言 `.userEmotion(.sad)` 恰好出现 1 次，且其事件下标严格小于首个 `.assistantSpeechStarted` 下标；
  6. 强断言诊断快照 `recentTurns.first?.userEmotion == .sad`；
  7. 结束时调用 `await engine.stop()` 并取消事件记录 task。
- **行为契约**：只要模型按协议在回答最前面输出合法 `<user>`，无论该标签在实时流中如何分片，引擎都必须先向状态机发 `userEmotion`，再允许任何 `assistantSpeechStarted` 被观察到；该顺序是“开口前 Thinking 神情切换”的必要条件。
- **不做弱断言**：禁止只断言两个事件都存在；必须断言相对顺序、事件次数与诊断记录。

#### 5.3 状态机消费契约（只核验，不修改）

- `RuleBasedEmotionStateMachine` 只在 Thinking 底层状态消费 `userEmotion`（`RuleBasedEmotionStateMachine.swift:267-279`），映射保持 `happy→happy`、`calm→neutral`、`sad/tired/anxious/angry→concerned`（`1469-1477`）。
- 本单不得改变映射；真机观察只记录事实，不用主观偏好现场修改映射。
- 若真机看到“开口前神情未变化”，排查顺序必须是：调试轮次是否有 `<user>` → 模型原文标签位置/畸变 → 引擎事件顺序 → 状态机消费；严禁直接改表情预设或渲染器。

#### 5.4 T041 真机验收记录契约

- **操作主体**：用户本人；实施方可准备测试与记录模板，但不得代替用户发声或主观判定。
- **操作路径**：按 `quickstart.md:48-50` 执行；使用 App 真机外放、看着小瓜，分别用开心 / 平淡 / 低落三种语气说“我没事”。每轮回答结束后，在调试面板“最近对话轮次”记录实际值。
- **必须记录的字段**：
  | 语气 | 实际 `<user>` | 开口前 Thinking 神情 | 回答内容是否贴合语气 | 是否口播标签 | 备注 |
  |---|---|---|---|---|---|
  | 开心 | `<happy/calm/...>` | `<开心/中性/关切/无变化>` | `<是/否 + 一句摘要>` | `<是/否>` | `<可选>` |
  | 平淡 | 同上 | 同上 | 同上 | 同上 | 同上 |
  | 低落 | 同上 | 同上 | 同上 | 同上 | 同上 |
- **通过口径**：
  1. 三轮调试面板均出现 `<user>`，且均在开口前已影响 Thinking 神情；
  2. 开心原则上是 `happy`；平淡原则上是 `calm`；低落应落入低落/负面关切类（优先 `sad` / `tired`，`anxious` 可记录为可接受但需备注）；
  3. 回答内容至少开心与低落两组有可辨识差异，低落回答带关切，开心回答不得过度安慰；
  4. 标签不得被 TTS 念出。
- **不达标口径**：任一项不满足即视为“证据不足/不达标”，实施方不得自行改 prompt；必须整理原始证据并停工上报。

### 6. 原子化施工步骤（自底向上）

- **Step 1：T039 测试加固**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift`
  - 改动要点：只在既有 `personaMakeInstructions` 测试中追加 §5.1 列出的 3 条 `full.contains` 强断言；不调整测试标题、不改生产代码。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit
    swift test --filter MMConversationTests
    ```

- **Step 2：T040 流式分片集成测试**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`
  - 改动要点：在 `fullTwoSentenceConversationEventOrder` 附近新增 `fragmentedUserEmotionPrecedesFirstAssistantSpeechStarted`，严格按 §5.2 场景编写；优先复用既有 helper，禁止复制大段测试基础设施或引入真实睡眠。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit
    swift test --filter MMConversationTests
    ```

- **Step 3：全量回归与差异自审**
  - 改动文件：无新增；核对 Step 1–2 diff。
  - 改动要点：确认 diff 只包含两个测试文件；确认未触碰 fixture、prompt、生产代码、语音样本、厂商配置。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit
    swift test
    git diff --check
    git status --short
    ```

- **Step 4：独立复审后移交用户真机验收**
  - 改动文件：无。
  - 改动要点：按项目流程先跑 `task-review-loop`；通过后向用户提供 §5.4 的记录表与操作步骤，请用户在真机执行 quickstart 第四节。此时代理只等待，不得代填结果。
  - 最小验证命令：无（人工真机验收）。

- **Step 5：验收通过后文档收口**
  - 改动文件：`specs/003-m2-voice-conversation/research.md`、`specs/003-m2-voice-conversation/tasks.md`、`docs/HANDOFF_LEDGER.md`
  - 改动要点：仅在用户明确回报三轮事实并确认验收后：在 `research.md` 增加 “US3 语气真机验收（T041）” 小节；勾选 T039–T041；更新台账。若用户未明确确认验收，严禁执行本步。
  - 最小验证命令：
    ```bash
    git diff --check
    git status --short
    ```

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift` | 正例 / T039 | bundled persona 生成完整 instructions | 包含全部 `UserEmotion` / `EmotionTag` / `ActionTag` / `AssistantCommand`；包含声学优先完整子句、语气优先完整子句、开心“我没事”保护、`calm` 兜底；`includeCommandInstructions=false` 时仍保留语气优先 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 正例 / T040 | `<user>` 标签跨流式分片 | `.userEmotion(.sad)` 次数为 1；其下标严格小于首个 `.assistantSpeechStarted`；诊断 `recentTurns.first?.userEmotion == .sad` |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 兼容回归 | 既有完整两句多标签对话 | 原断言保持：`userSpeechEnded < userEmotion < assistantText < assistantSpeechStarted`，且两句情绪顺序与动作标签不回归 |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 兼容回归 | Thinking 中消费 6 类 `UserEmotion` | 6 值映射与 Thinking 姿态现有断言全过，不得因本单修改 |
| 全量 `swift test` | 全仓回归 | 所有纯逻辑套件 | 全量测试通过；不得通过删除/放宽既有断言来让测试变绿 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标测试（ macOS 本机）
cd Packages/MiniMateKit
swift test --filter MMConversationTests

# 2. 全量纯逻辑测试
swift test

# 3. 若在沙盒内执行，改用完整缓存环境
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
swift test --disable-sandbox

# 4. 差异与仓库状态检查
cd /Users/hzjconan/workspace/mini-mate
git diff --check
git status --short
```

> 本单推荐方案不改 App / iOS 条件编译代码，因此不要求 `xcodebuild`；若实施方偏离范围修改了任何 App 或 `#if os(iOS)` 源码，必须先按 §9 停工上报。

### 8. 项目附加产出要求

- 真机验收通过后，在 `specs/003-m2-voice-conversation/research.md` 的 M2b 区域新增 “US3 语气真机验收（T041）” 小节；内容必须包含 §5.4 表格、结论、是否调整 instructions（推荐方案下应为“未调整”）与已确认限制。
- 验收通过并获用户明确确认后，勾选 `specs/003-m2-voice-conversation/tasks.md` T039–T041。
- 收口时同步 `docs/HANDOFF_LEDGER.md`：记录 US3 已验收、当前语气识别限制（如适用）与最新全量单测基线。
- `docs/CODEBASE_MAP.md` 无预期更新；本单不改模块边界、生产入口或公共设施。
- 历史执行单只读留档；只允许在本执行单末尾追加复审闭环记录。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：新增测试的局部变量名、测试放置的相邻位置、断言行换行格式；不改变测试意图与强断言底线。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 现有生产行为与本执行单事实口径冲突（例如 instructions 缺少声学优先关键子句，或 `<user>` 无法稳定先于开播）；
  2. 需要修改文件改动表之外的任何文件，尤其是 `Persona.swift` / `persona.md` / realtime / 状态机 / App 源码；
  3. 需要删除、放宽或重写既有测试断言；
  4. 真机三轮中任一 `<user>` 缺失、标签被念出、Thinking 神情未变、语气分类或回答明显不符合 §5.4 通过口径；
  5. 需要读取语音样本、厂商配置、Key、环境变量值或其他模型厂商信息；
  6. 需要引入第三方依赖、修改工程配置或改变隐私/权限行为。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

### Round 1（2026-12-03）— 通过，阻断项 0

- **实现通道**：独立写权限子代理 `implementer`（`subagent_general`，继承当前环境模型；因本环境无精确模型单节点工具，未能显式降档）。严格限定自动实施 Step 1–3。
- **审查通道**：独立只读审查子代理 `reviewer`（`subagent_general` 按只读协议约束；因本环境无精确高思考单节点工具/强制只读 shell 子代理而降级）。审查员未修改文件、未执行 Git 写操作。
- **送审快照**：`T_CUR=ca8a7b8894569dce7f9987e400431dea43598fc6`；复审后重算 `T_CUR2` 完全一致，真实暂存区 hash 为空树 hash `e69de29bb2d1d6434b8b29ae775ad8c2e48c5391`，确认审查期间字节级零修改。
- **实际改动**：
  - `Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift`：+3 行 T039 强断言（声学优先、开心“我没事”保护、`calm` 兜底）。
  - `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`：+40 行新增 `fragmentedUserEmotionPrecedesFirstAssistantSpeechStarted`，覆盖 `<user:sad>` 跨两个 `textDelta` 分片时 `userEmotion` 严格先于首个 `assistantSpeechStarted`。
- **审查结论**：通过；阻断项 0；非阻断建议 0。审查员确认新增测试断言强度足够，生产顺序链路成立，未发现 AsyncStream 事件顺序假阳性；既有 `TagParserTests` 已覆盖更一般切分点，本集成测试一个代表切点足够。
- **独立复测证据**：
  - 实施方：`cd Packages/MiniMateKit && swift test --filter MMConversationTests` → 退出码 0，`143 tests in 8 suites passed`；全量 `swift test` 后续连续 3 次通过，每次 `335 tests in 38 suites`。
  - 审查员独立复跑：`swift test --filter MMConversationTests` → 退出码 0，`143 tests in 8 suites passed`；全量 `swift test` → 退出码 0，合计 `335 tests / 38 suites` 全部通过；`git diff --check` → 退出码 0。
- **已知非代码事实**：实施方首次全量运行曾出现既有 `B-4 / R2-1` spin 超时 1 次，后续连续 3 次全量通过；审查员独立全量复跑也通过。该现象未判为本单缺陷，属于既有调度敏感性观察，若需根治应另起任务。
- **验收边界**：Step 4 真机验收与 Step 5 `research.md` / `tasks.md` / 台账收口尚未执行；未经用户明确确认验收，不得勾选任务、不得 commit/push。

### 验收收口记录（2026-12-03）

- 用户已真机执行 quickstart 第四节并明确确认验收通过；三轮“我没事”的调试面板实际 `<user>` 分别为：开心 `happy`、平淡 `calm`、低落 `sad`。
- 已按事实在 `specs/003-m2-voice-conversation/research.md` 新增 “US3 语气真机验收（T041，2026-12-03）”；本轮未调整 instructions。
- 已勾选 `specs/003-m2-voice-conversation/tasks.md` T039–T041。
- 已更新 `docs/HANDOFF_LEDGER.md`：新增 US3 验收记录、最新 `335/335（38 suites）` 基线与既有 `B-4 / R2-1` 疑似调度敏感假阳性观察；按滚动 5–8 项规则移除最旧 `[003-m2-phase1-2]` 与 `[003-m2-phase3a]` 契约条目。`docs/CODEBASE_MAP.md` 无更新（本单未改模块边界/生产入口/公共设施）。
- 最终全量复核时暴露既有 T043 注视测试调度竞态：生产 API `setUserLookingAtScreen` 为 fire-and-forget，手动时钟可能在 unstructured task 写入 actor 前提前推进，导致宽限判定偶发不失效。为收口该测试缺陷，新增 `internal`、仅测试使用的 `setUserLookingAtScreenForTesting` 直接 await 写入 actor，并将 `RealtimeTextEngineTests` 中 24 处注视注入改为该同步测试入口；未改任何生产行为、public API、prompt、情绪/状态机逻辑。修复后全量 `swift test` 连续 2 轮退出码 0。

### 收口后补充复审（注视测试竞态修复）

- **审查通道**：独立只读子代理 `reviewer`（聚焦 diff 审查；未修改文件、未执行 Git 写操作）。
- **审查结论**：通过；阻断项 0。审查员确认 `setUserLookingAtScreenForTesting` 仅为 internal 测试入口，未改变生产行为、public API 或原并发语义；24 处测试替换能根除手动时钟相对 fire-and-forget 注视写入的竞态；T040 分片事件顺序断言具备明确因果先后；T039 精确文案断言与 `Persona.swift`、tag protocol 契约及真机记录一致。
- **非阻断建议处置**：保留 1 个 public fire-and-forget API 烟测、清理冗余 `Task.yield`、参数化更多 `<user>` 切分点均不阻断本单；本单不继续扩大范围。public 命令本身在极快速连续调用下的排序属于既有设计边界，若产品层后续要求严格顺序，应另起任务评估命令串行化或 async API。
