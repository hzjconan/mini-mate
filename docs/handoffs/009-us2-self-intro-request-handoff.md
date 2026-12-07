# 009 US2 / 用户主动要求小瓜介绍自己 执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `3c3a59c`（本地 ahead origin/main 2，工作树干净；HEAD 链含 `ed5914e` 闭合标签双轨修复）
- **关键基线**：全量单测基线 **621/621（66 suites）**（ledger 记载，`ed5914e` 后）；US1 已真机验收收口（T019/T039 已勾选）；生产组合为阿里 realtime + 豆包 TTS 经 `OfflineConversationEngine` 自适应包装
- **拍板决议摘要**：1A 适度变体集（用户已拍板）；下篇原本即按 1A 推荐项写成无条件施工终态，无差量折叠

> **红线声明**
> - API Key 只存 Keychain/环境变量，不得写入仓库、日志、测试夹具；开发/debug 期间严禁擅自读取用户配置的其他模型厂商任何信息。
> - 感知数据不上传 LLM；自我介绍匹配与识别全部在本地；**新增诊断字段不得保存用户转写原文**；`Assets/voice-samples/` 禁读禁提交。
> - `docs/handoffs/` 历史执行单只读留档；设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/009-greeting/tasks.md` 任务项。
> - Swift 6 strict concurrency；纯逻辑测试先行；不引入第三方依赖；时钟引用必须显式写 `any MMCore.Clock`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：`specs/009-greeting/tasks.md` 的 T006/T007（`SelfIntroCommandMatcher` 纯逻辑 + 测试）与 T040–T044（云端 commit 前端侧拦截 + contextualStrings 识别偏置 + 确定性测试 + 真机验收设计）。目标：用户注视小瓜说“介绍一下你自己 / 你是谁 / 你能做什么”等说法时，在云端 `finishUserTurn()` 前拦截，播放同一份固定三句脚本，云端重复回答 0 次；未命中或识别不可用时退回普通在线对话。
- **选择理由**：主会话已定题（US1 已完成并真机验收，US2 是 tasks.md 依赖序中的下一个 P1 user story）。前置依赖已核验：T006/T007 无上游阻塞；T040–T043 依赖的 greeting 播放能力（T020–T029/T057/T058）、`.userRequest` 消费首次状态语义、`performGreeting` PB-7 重校验均已随 US1 落地并经 4+2 轮独立复审。
- **摸底关键发现**（实施前必读）：
  1. **输入循环串行阻塞陷阱（本任务最高风险点）**：`startInputLoop` 逐块 `await self.processInputChunk(chunk)` 串行处理（`RealtimeTextConversationEngine.swift:1093-1102`）。拦截发生在 input loop 内部，而 `performGreeting` 会先等 `session.update` ack（最长 3 s）再播。**若在拦截路径内联 `await performGreeting`，ack 等待期间用户新语音全部滞留在 stream 缓冲，PB-7 重校验根本“看不见”用户已开始说话，greeting 会违规抢插**。必须按 §5.4 用分离 `Task` 调用，input loop 立即返回。
  2. **纯停播分支的 `guard ... else { return false }` 结构会直接挡死后续判断**：现有 `interceptVoiceCommandOnGateCloseIfNeeded`（`:2164-2169`）在纯停播词不命中时**直接 return false 退出整个函数**。自我介绍判断接在后面必须先把该结构改为 `if` 块，否则永远不可达。这是机械但致命的改造点，见 §5.3。
  3. **情绪状态机不需要任何额外事件**：`.assistantSpeechStarted` 已允许从 `.listening` 直接进 speaking（`RuleBasedEmotionStateMachine.swift:291-301`）；合成失败时空轮 C-3 规则会补发 started/ended 对（`RealtimeTextConversationEngine.swift:3502-3508`）。与 mute/stop 拦截一致，拦截拆除时**不发** `.userSpeechEnded`。
  4. 既存事实（不属本任务改动范围）：003 起 `lastStopPhraseTranscript` 诊断本来就保存最近转写用于停口令调参，用户已验收；本任务**不新增**任何转写存储，新诊断字段为无文本枚举。

### 2. 决策清单与拍板结果

1. **匹配器正向覆盖广度（kernel/包裹词表）——已拍板：1A**
   - **1A（推荐）**：按 §5.1 的“适度变体集”——kernel 含 `介绍自己` 裸式、`你是干嘛的`、`你可以做什么/干什么/干嘛` 家族，包裹词含 `能不能/可不可以/先/快`，normalize 剥离开头称呼时使用 `WakeWordMatcher.defaultWakePhrases` 全部近音容错（晓瓜/小乖等）。理由：端侧转写本身有误差，近音剥离只影响正例方向，负例零误命中由“整句必须全部被 kernel/包裹词消耗完”结构性保证；真机 R2 命中率是 SC-004（≥8/10）的硬约束，宜先宽后收——所有变体都被负例矩阵锁死，不会牺牲保守性。
   - **1B**：严格最小集——只覆盖契约 SI-P1–P10 逐字说法加“小瓜/请/给我/你”前缀，去掉 `介绍自己` 裸式、`你是干嘛的`、`你可以*` 家族、`能不能/可不可以/先/快` 包裹词与近音称呼剥离。理由：最保守，进一步降低理论误判面；代价是“你到底是做什么的”“可不可以介绍一下你自己”等自然说法落入普通在线对话（仍能回答，只是云端自由作答且可能不固定）。*差量：若选 1B，需对下篇 §5.1 的 kernel/包裹词表与 §7.1 测试矩阵 M 组变体行做对应删减，契约正负例与门禁不变。*

> 除以上 1 项外，其余全部按已定产品口径写成无条件终态：命中后云端 commit 前拦截并播放同一固定脚本；未命中/识别不可用退回普通在线对话；`.userRequest` 不享受 firstSetup 保护；只承诺注视期端侧命令检查窗；负例误命中必须为 0；匹配与识别全本地、不存转写、不上传额外音频。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `interceptVoiceCommandOnGateCloseIfNeeded` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:2089` | gate close 时唯一命令拦截入口；本任务在其内部追加第 3 分支。入口守卫 `:2090-2102`（无窗口时早退）与转写读取 `:2107`（`stopPhraseRecognizer?.lastTranscript` 单一副本，随后 `:2108` 停窗）**不得改动语义** |
| mute 拦截分支 | 同文件 `:2114-2162` | 最高优先级；`isMuteCommandOnly` 整句判定 → cancelActiveTurn + clearInputBuffer + 进 `.muted`。本任务不动 |
| 纯停播分支 | 同文件 `:2164-2205` | 仅 `commandCheckAllowsPureStop`（postBargeIn1a）允许；当前以 `guard ... else { return false }` 提前退出，**必须重构为 if 块**才能追加 selfIntro 分支 |
| `startPostBargeIn1aStopPhraseWindow` | 同文件 `:1742-1814` | 1a 打断后 Listening 的命令检查窗；词表合成在 `:1755-1761`（phrases=停播+静音，contextual=wakeContextualStrings+phrases） |
| `startListeningMuteCheckWindow` | 同文件 `:1817-1887` | 注视常态 Listening 的命令检查窗；词表合成在 `:1830-1834`（phrases=静音词，contextual=wakeContextualStrings+phrases） |
| `updateBargeInParams` 窗口重启 | 同文件 `:1034-1052` | bargeInParams 热更新时按窗口模式重启识别；`.postBargeIn1a` 分支 `:1043-1046` 的 contextual 合成必须与窗口启动处保持一致 |
| `performGreeting`（EngineActor） | 同文件 `:824-908` | 已落地：rejection 预检 → note begin → updateInstructions（3 s ack 超时）→ generation/状态重校验 → 伪轮 → 首块 waiter → 写 store → `.started`。`:883` 已将 `.userRequest` 映射 `.standard` 打断策略 |
| `greetingRejectionReason` | 同文件 `:811-822` | 拒绝判定单源；本任务新增 `ignoringActiveTurn` 参数供拦截预检复用，**现有两个调用点（`:825`、`:872`）行为必须逐字节不变** |
| `inputDiscardDepth` / `finishInputDiscard` | 同文件 `:408`、`:3650-3656` | 输入丢弃深度计数；mute/stop 路径用 `defer` 平衡。selfIntro 路径**不能用 defer**（原因见 §5.4），必须显式平衡且 inc/dec 之间无早退 |
| `processInputChunk` close 分支 | 同文件 `:1390-1399` | `interceptVoiceCommandOnGateCloseIfNeeded()` 返回 true 则跳过 `endUserSpeechLocally` + `finishUserTurnIfConnected` |
| `.firstSetup` 保护播放输入阻断 | 同文件 `:1223-1235` | protectedFirstSetup 播放期间输入直接测量态返回——保护播放期间根本不会产生命令检查窗，自然满足 FR-021，无需改动 |
| `canAcceptTurnInput` / `canSendToCloud` | 同文件 `:4247-4253` / `:4238-4240` | 在线/离线自适应判定；离线 transport 时 `canAcceptTurnInput` 走 `offlineStatus == .voice` |
| `finishTurnPlayback` 空轮事件 | 同文件 `:3495-3508` | 整轮无音频时仍发 started→ended（C-3），是合成失败路径情绪不卡死的保证 |
| `StopPhraseRecognizer` 协议 | `Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift:185-200` | `startListening(phrases:contextualStrings:)` 已存在；`lastTranscript` 为最新可用转写（partial 持续刷新，`:583-585`），startListening 时清零（`:490`）防跨窗残留 |
| `FakeStopPhraseRecognizer` | 同文件 `:203-351` | 测试假实现：`activeStopPhrases`/`activeContextualStrings`（`:249-250`）可断言词表合成；`emitTranscript`（`:300`）只在 `.listening` 生效；`preparedStatus` 可注入 `.unavailable`/`.permissionDenied` |
| `MuteCommandMatcher.isMuteCommandOnly` / `WakeWordMatcher` | `Packages/MiniMateKit/Sources/MMAudio/VoiceCommandMatchers.swift:58-104` / `:4-24` | selfIntro matcher 的整句 token-strip 设计范式与称呼词表来源；**禁止改动这两个文件** |
| `StopPhraseMatcher.normalize` | `Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift:43-53` | 去空白/标点/符号并小写的公共实现，selfIntro normalize 第一步直接复用 |
| `GreetingContextTracker` / store 消费 | `Packages/MiniMateKit/Sources/MMConversation/Greeting.swift:134-160`；引擎 `:898-901` | `.userRequest` 第一行出声后同样写 `saveFirstGreetingConsumed`（D8/MT-3 已落地），本任务直接受益无需改动 |
| `ConversationDiagnosticsSnapshot` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:133-253` | additive 字段均带默认值（`:198-201` 模式）；新增字段照此模式可零破坏兼容 |
| DEBUG 面板 greeting 区块 | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:94-109` | 已有“最近触发/问题 ID/上下文同步/首块延迟”行与两个按钮；本任务只加一行拦截状态 |
| 引擎测试 harness | `Packages/MiniMateKit/Tests/MMConversationTests/GreetingEngineTests.swift:82-600` 区段 | 文件级私有复制范式：`EngineManualClock`、`ControlledRealtimeSession`（含 `suspendsUpdateInstructions` `:204-208`、`instructionsUpdates`、`finishUserTurnCount`、`clearCount`、`sentChunkCountAtLastClear`）、`spinUntil/spinUntilAsync`、`EventRecorder`；新测试文件照抄该范式 |
| 既有拦截测试范式 | `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift:3475-3674`（4A mute）、`:2999-3068`（1a 纯停播） | 注视设置 `setUserLookingAtScreenForTesting(true)`、10 块 sine 进 Listening、`emitTranscript` 后 45 块静音闭麦的标准驱动序列；`makeEngine` 已支持 `greetingStateStore` 参数（`:548`） |
| `InMemoryGreetingStateStore` | `Packages/MiniMateKit/Sources/MMConversation/GreetingStateStore.swift` | 测试注入用内存 store |
| `FakeTTSProvider(failureRule:)` | `Packages/MiniMateKit/Sources/MMConversation/TTS/FakeTTSProvider.swift:33-50` | 按句注入合成失败，复刻 `GreetingEngineTests.swift:1792` 的 `sentence.hasPrefix("你好呀")` 用法 |

#### 3.2 环境与第三方依赖实测陷阱

- **沙盒内 `swift test` 缓存权限**：沙盒运行须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；本机终端直接 `swift test`。
- **`Swift.Clock` 命名冲突**：所有时钟引用显式写 `any MMCore.Clock`。
- **测试确定性纪律**：严禁真实 sleep 猜异步进度；一律 `spinUntil`/`spinUntilAsync` 轮询可观测状态（`processedInputChunkCount`、recognizer status、session 计数器、diagnostics）。手动时钟场景的注视写入必须 `await engine.setUserLookingAtScreenForTesting(...)`。
- **gate close 驱动**：Energy gate 关闭需要约 800 ms 静音，既有测试统一喂 45 块 × 20 ms 静音块；进 Listening 需 ≥ 10 块 -18dB sine。照抄既有范式，不要发明新驱动序列。
- **存量调度敏感观察**：ledger 记载 `RealtimeTextEngineTests` 的 `B-4/R2-1` 与一条 gaze 用例在高负载全量首轮偶发 1 次假阳性、重跑即过；新增测试不得引入新的真实睡眠依赖。
- 已实测核对相关依赖版本，无新增第三方坑点（本任务零新依赖）。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMAudioTests/SelfIntroCommandMatcherTests.swift` | 新增 | T006：SI-P1–P10 全 true、SI-N1–N10 全 false、空串/纯标点/只叫小瓜/长句附加任务、normalize 与变体矩阵（先写失败测试） |
| `Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift` | 新增 | T007：`SelfIntroCommandMatcher` normalize + 保守整句匹配 + `contextualStrings`（§5.1） |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 微调 | 新增 `GreetingInterceptionStatus` 枚举与 `ConversationDiagnosticsSnapshot.greetingInterceptionStatus` additive 字段（§5.2） |
| `Packages/MiniMateKit/Tests/MMConversationTests/GreetingInterceptionTests.swift` | 新增 | T040/T041：fake recognizer + 伪 greeting 全链路确定性测试（harness 照抄 GreetingEngineTests 文件私有范式） |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | T042：拦截第 3 分支 + 硬阻塞预检 + 显式 inputDiscard 平衡 + 分离 Task 调 `.userRequest` greeting + 状态记录；`greetingRejectionReason` 增参；T043：3 处 contextualStrings 合并 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 微调 | greeting 区块新增一行“主动拦截”状态展示（纯枚举文本，无转写） |

#### 4.2 明确不做清单（Non-Goals）

- 严禁修改：`VoiceCommandMatchers.swift`、`StopPhraseRecognizer.swift`（含 fake/real 识别器）、`Greeting*.swift` 纯逻辑、`performGreeting` 主体流程、mutedWake/playback1b 窗口逻辑、`Offline*` 系列、`mm-probe`、`persona.md`、`TagParser`、AvatarScreen 自动触发协调。
- 不做静音唤醒连说窗口的自我介绍拦截（已定口径：MVP 只承诺注视期命令检查窗）。
- 不做离线模式自我介绍路径；离线 transport 命中时按 IN-3 硬阻塞回退普通 commit。
- 不改写任何既有测试的预期断言；既有 mute/stop/1b 行为必须逐字节回归。
- 不新增 `.userRequest` 的任何保护播放例外（保持 `.standard`）。
- 不在日志/诊断/测试夹具中保存用户转写原文、不上传额外音频、不读取任何模型厂商配置信息。
- 本执行单不含 tasks.md 勾选、research.md 回填的落盘动作（T044 真机验收由用户执行后再按工作流处理）。

### 5. 精确接口与行为契约

#### 5.1 `SelfIntroCommandMatcher`（MMAudio 新增，决策 1A 终态）

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift` →

```swift
public struct SelfIntroCommandMatcher: Sendable, Equatable {
    public init()
    /// 输入端侧识别在 gate close 时的最新可用转写；返回是否为“让小瓜介绍自己”的独立请求。
    public func matches(_ transcript: String) -> Bool
    /// 去空白/标点/符号并小写 → 反复剥离句末语气词 → 反复剥离开头小瓜称呼（含近音容错）。
    public static func normalize(_ transcript: String) -> String
    /// 供识别偏置使用的自然形态说法表（不规范化、不带标点）；匹配本身不以该表为准。
    public static let contextualStrings: [String]
}
```

- **normalize 精确算法**（顺序固定）：
  1. `StopPhraseMatcher.normalize(transcript)`（复用 `StopPhraseRecognizer.swift:43`，去空白/换行/标点/符号并小写）；
  2. 反复剥离句末语气词，字符集严格为 `呀啊吧呢嘛哈`（契约口径，**不含** `吗`、`啦`、`哦`）；
  3. 反复剥离开头称呼：将 `WakeWordMatcher.defaultWakePhrases` 先过 `StopPhraseMatcher.normalize`、去空去重、按长度降序，循环 `hasPrefix` 剥离直至不再匹配（“小瓜小瓜你是谁”也可剥净；整句只剩称呼时结果为空串）。
- **matches 精确算法**（整句 token-strip，kernel 优先于包裹词，均按长度降序）：

```text
normalized = normalize(transcript)；空串 → false
remaining = normalized；matchedKernel = false
循环直到 remaining 为空或无法剥离：
  1. 若 remaining 以某 kernel 开头（最长优先）→ 剥掉，matchedKernel = true，继续
  2. 否则若 remaining 以某 wrapper 开头（最长优先）→ 剥掉，继续
  3. 否则 break
返回 matchedKernel && remaining.isEmpty
```

- **kernel 表（1A 终态，去重后按长度降序；表本身无序敏感）**：
  - 介绍请求：`介绍一下你自己`、`介绍下你自己`、`介绍你自己`、`介绍自己`、`自我介绍一下`、`自我介绍下`、`自我介绍`
  - 身份：`你到底是谁`、`你是谁`
  - 作用：`你是做什么的`、`你是干什么的`、`你是干嘛的`
  - 能力：`你能做什么`、`你能干什么`、`你能干嘛`、`你可以做什么`、`你可以干什么`、`你可以干嘛`
- **wrapper 表（1A 终态）**：`请你`、`请`、`给我`、`帮我`、`你`、`能不能`、`可不可以`、`先`、`快`
- **contextualStrings（1A 终态，精确 11 条）**：`["介绍一下你自己", "自我介绍一下", "你是谁", "你到底是谁", "你是做什么的", "你是干什么的", "你能做什么", "你能干什么", "你可以做什么", "你自我介绍一下", "小瓜介绍一下你自己"]`
- **边界与异常口径**：
  - 空串、纯标点/空白、只叫“小瓜”（及近音、带语气词）一律 false（SI-4）；
  - 长句夹带其他任务（kernel 命中后仍有不可剥离残余）一律 false（SI-1）；
  - 不确定一律 false（SI-5）；不访问网络、不依赖配置、不记录转写（SI-6）；matcher 纯值语义无状态。
- **关键正确性论证（施工时不得破坏）**：
  - SI-P6“你到底是谁呀”：normalize 剥句末“呀”→ kernel `你到底是谁` 整句命中（这就是为什么 `到底` 变体必须是 kernel 而不是 wrapper——`你` wrapper 先剥会把“到底是谁”切碎）；
  - kernel 必须先于 wrapper 尝试，否则“你是谁”会被 `你` wrapper 剥碎成“是谁”而漏命中；
  - SI-N7“你介绍了你自己吗”：`吗` 不在语气词集、且“了”隔断 kernel 连续性，必然 false；
  - SI-N8“我介绍一下我自己”、SI-N3/N4 否定式：首字符 `我`/`别`/`不` 均非 wrapper，第一步即 break，必然 false；
  - 该结构保证：任何含实质残余内容的句子都不可能 true——负例零误命中是结构性的，不靠词表运气。

#### 5.2 `GreetingInterceptionStatus` 与诊断字段（ConversationEngine.swift 微调）

- **位置**：`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`（仿 `GreetingContextSyncStatus` `:113` 的 additive 模式）→

```swift
/// 009 US2：最近一次注视期命令检查窗在 gate close 时的自我介绍拦截结果；纯枚举，绝不含转写原文。
public enum GreetingInterceptionStatus: String, Sendable, Equatable {
    case notYetEvaluated    // 启动后尚无命令检查窗评估
    case noTranscript       // 识别器不可用/权限拒绝/最新转写为空：按普通在线路径
    case noMatch            // 有转写但未命中（含负例）：按普通 commit
    case hardBlocked        // 命中但存在硬阻塞（holdReplies/另一 greeting/离线/未连接/静音暂停等）：按普通 commit
    case intercepted        // 命中且 `.userRequest` greeting 最终 `.started`
    case rejectedAfterClear // 命中且输入已清除，但 greeting 极端被拒（IN-3 竞态）；未重新提交云端
}
```

- `ConversationDiagnosticsSnapshot` 新增 `public var greetingInterceptionStatus: GreetingInterceptionStatus`，init 增加带默认值 `.notYetEvaluated` 的同名参数（追加在参数列表末尾，既有全部调用点零改动）；`RealtimeTextConversationEngine` 的 `makeDiagnosticsSnapshot`（`:4226` 附近）透传，actor 新增 `private var lastGreetingInterceptionStatus: GreetingInterceptionStatus = .notYetEvaluated`。
- **隐私硬约束**：该字段及其整条链路禁止携带/拼接任何转写文本；编译期即不可能（枚举无关联值）。
- **覆写语义**：latest-write-wins，“最近一次评估结果”；被后续普通轮覆盖是设计意图（调参时说完即看）。

#### 5.3 拦截第 3 分支（T042，高风险点①：纯停播 guard 重构）

- **位置**：`interceptVoiceCommandOnGateCloseIfNeeded`（`RealtimeTextConversationEngine.swift:2089`）内，mute 分支（`:2114-2162`）之后、函数末尾 `return false` 之前。
- **改造步骤（顺序严格）**：
  1. 把 `:2164-2169` 的 `guard allowPureStop, StopPhraseMatcher.isStopPhraseOnly(...) else { return false }` 重构为 `if allowPureStop, StopPhraseMatcher.isStopPhraseOnly(...) { ...现有 2170-2205 全部逻辑原样搬入... return true }`——**分支内部逻辑一字不改**，只是不再以 `return false` 提前退出函数；
  2. 早退守卫（`:2090-2102`）的 else 分支内追加：若 `turnCoordinator.phase == .listening && turnCoordinator.activeTurnID != nil` 且 `cachedStopPhraseStatus` 为 `.permissionDenied` 或 `.unavailable`，置 `lastGreetingInterceptionStatus = .noTranscript`（其余情况不动，避免无窗常态轮噪声）；
  3. `guard let transcript else { return false }`（`:2110`）改为：置 `.noTranscript` 后 `return false`；
  4. 纯停播 if 块之后追加第 3 分支，完整形态：

```swift
// 3) 自我介绍请求（IN-1：与 mute/stop 同一转写副本，不重启识别器）
if SelfIntroCommandMatcher().matches(transcript) {
    guard isStarted,
          !isStopping,
          turnCoordinator.phase == .listening,
          turnCoordinator.activeTurnID == turnID
    else {
        return true   // 状态已退化：与 mute/stop 一致吞噬，绝不再 commit
    }
    // IN-3：清除输入前在 actor 内线性化确认无硬阻塞；ignoringActiveTurn 是因为本轮即将被取消
    guard greetingRejectionReason(ignoringActiveTurn: true) == nil else {
        lastGreetingInterceptionStatus = .hardBlocked
        return false    // 硬阻塞：不拦截，继续普通 commit
    }

    _ = turnCoordinator.cancelActiveTurn()
    recordingTurns.removeValue(forKey: turnID)
    voiceGate.reset()
    updateGateState(resolvedClosedGateState())
    let interceptedSession = session
    inputDiscardDepth += 1
    await interceptedSession?.clearInputBuffer()
    await cancelRuntimeAndPlayback(turnID: turnID)
    archiveTurnIfNeeded(turnID)
    finishInputDiscard()

    // 分离调用：performGreeting 的 ack 等待不得阻塞 input loop（详见 5.4）
    Task { [weak self] in
        guard let self else { return }
        let result = await self.performGreeting(trigger: .userRequest)
        await self.recordUserRequestGreetingInterceptionOutcome(result)
    }
    return true
}
lastGreetingInterceptionStatus = .noMatch
return false
```

  5. actor 新增私有方法：

```swift
private func recordUserRequestGreetingInterceptionOutcome(_ result: GreetingPlaybackResult) {
    switch result {
    case .started:
        lastGreetingInterceptionStatus = .intercepted
    case .rejected:
        lastGreetingInterceptionStatus = .rejectedAfterClear
    }
    emitCurrentDiagnostics()
}
```

- **边界与异常口径**：
  - `inputDiscardDepth += 1` 与 `finishInputDiscard()` 之间**禁止任何早退/throwing 调用**（涉及的三行 await 均非 throwing）；这是与 mute/stop `defer` 模式的有意偏离，理由见 §5.4；
  - 不发 `.userSpeechEnded`、不发 `.assistantSpeechInterrupted`——与 mute/stop 拦截一致；情绪链路由 greeting 播放的 `.assistantSpeechStarted`（listening→speaking 已支持）或合成失败空轮 started/ended 对（C-3）自然收口；
  - 硬阻塞判定复用单源：`greetingRejectionReason` 增加 `ignoringActiveTurn: Bool = false` 参数，engineBusy 守卫改为 `guard (ignoringActiveTurn || turnCoordinator.activeTurnID == nil), !playbackActive, !repliesHeld else { return .engineBusy }`；`:825` 与 `:872` 两个既有调用点不传该参数，行为零变化。
- **兼容性约束**：`turnCoordinator.cancelActiveTurn()` 后不得再访问该 turn 的 metrics/recording；mute/stop 分支与早退路径的全部既有行为（含 `lastMatchedMutePhrase`/`lastMatchedStopPhrase`/`lastStopPhraseTranscript` 写入时机）逐字节保留。

#### 5.4 分离 Task 调用 `performGreeting`（高风险点②：input loop 串行与 PB-7）

- **问题**：`startInputLoop`（`:1093-1102`）逐块串行 `await processInputChunk`；拦截发生在 close 块的处理内部。`performGreeting` 在创建伪轮前要等 updateInstructions ack（最长 3 s，`:860`）。若内联 await，等待期间 input loop 整体挂起，新语音块滞留缓冲——PB-7 重校验（`:872`）将看不见“用户已开始说话”，greeting 违规抢插；且用户语音被延迟爆发后还会错位打断。
- **终态设计**：拦截拆除完成后（gate 已 reset、输入丢弃已平衡、轮次资源已清理），用 `Task { [weak self] ... }` 分离调用并立即 `return true`。
- **由此保证的线性化性质**：
  - 拆除与新输入处理之间无丢弃窗口缺口：丢弃深度只在 teardown 的三行 await 内生效，随后新语音可正常开轮；
  - `performGreeting` 入口 rejection 预检在 actor 内同步执行，与拆除之间无交错（actor 串行）；ack 等待期间用户开新轮 → 重校验 `.engineBusy` → 撤销 note 并按 CX-7 best-effort clear，用户按普通在线对话继续，greeting 不抢插（PB-7）；
  - 极端竞态（如自动首次触发抢先进入 greeting）：`greetingInFlight` 在 actor 内同步置位，后到者 `.rejected(.engineBusy)` → `rejectedAfterClear`；同一时刻最多一个 greeting 的 FR-006 不变式不被破坏；已清输入**绝不重新提交云端**（IN-3 硬红线）；
  - 分离 Task 无需显式存句柄：`stop()`/断连后 `performGreeting` 预检必然 `.rejected(.notConnected)` 快速自尽，无泄漏路径；continuation 零泄漏已由 US1 的 start waiter 全覆盖路径保证。

#### 5.5 contextualStrings 合并（T043）

- **改动 3 处，统一形态**：`Self.deduplicated(既有序列 + SelfIntroCommandMatcher.contextualStrings)`：
  1. `startPostBargeIn1aStopPhraseWindow` `:1758-1760`：contextual 从 `wakeContextualStrings + phrases` 改为 `wakeContextualStrings + phrases + SelfIntroCommandMatcher.contextualStrings`；
  2. `startListeningMuteCheckWindow` `:1831-1833`：同样追加；
  3. `updateBargeInParams` 的 `.postBargeIn1a` 重启分支 `:1045`：同样追加。
- **硬约束**：
  - 只进 `contextualStrings`，**绝不进 `phrases`**——识别器的 match 事件词表不变，playback1b 停口令语义与 1a/静音命中语义零变化；
  - `.playback1b` 与 `.mutedWake` 窗口**不做任何改动**（未注视播放期与静音唤醒不在本 MVP 拦截范围）；
  - `SelfIntroCommandMatcher.contextualStrings` 只作识别偏置；命中判定永远以 §5.1 matcher 规则为准（T007 契约），即使识别器因偏置产出近似文本，最终仍由整句 strip 结构兜底。

#### 5.6 与既有状态的交互口径（施工时遵守，无需新增代码处明确验证）

- `.firstSetup` 保护播放期间：输入在 `:1223-1235` 提前返回，不会开启命令检查窗 → 保护播放期间不存在自我介绍拦截，符合 FR-021；
- `.userRequest` greeting 播放期间：`:883` 已映射 `.standard`，注视插话/停口令按 003 普通规则可打断；打断后 postBargeIn1a 窗口内再次说自我介绍可再次命中（FR-014 不限次数）；
- 用户抢先触发合并：`.userRequest` 第一行出声后由既有 `:898-901` 写 `saveFirstGreetingConsumed`（`trigger != .debugPreview`），首次自动触发随之 `alreadyConsumed`，不会紧接重播；
- 离线 transport / holdReplies / 另一 greeting 在途 / 未连接 / 静音暂停：一律 hardBlocked 回退普通 commit（离线句按 004 既有 fallback 处理）。

#### 5.7 DEBUG 面板微调

- `ConversationDebugPanel.swift` greeting 区块（`:94-99` 行组内）追加一行：`LabeledContent("主动拦截", value: scene.conversationDiagnostics.greetingInterceptionStatus.rawValue)`；不做任何本地化加工之外的逻辑，不展示转写。

### 6. 原子化施工步骤（自底向上）

- **Step 1：T006 失败测试先行**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/SelfIntroCommandMatcherTests.swift`（新增）
  - 改动要点：按 §7.1 M 组矩阵写全量 matcher 测试（此时编译失败/全红）
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SelfIntroCommandMatcherTests`（预期：编译失败，因类型不存在）
- **Step 2：T007 matcher 实现**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift`（新增）
  - 改动要点：按 §5.1 实现 normalize/kernel/wrapper/strip 循环/contextualStrings
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SelfIntroCommandMatcherTests`（预期：全绿）
- **Step 3：additive 诊断类型**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`
  - 改动要点：§5.2 枚举 + snapshot 字段（带默认值）；`RealtimeTextConversationEngine.swift` 仅做 actor 存储声明与 `makeDiagnosticsSnapshot` 透传，**此步不改变任何行为**
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter GreetingEngineTests`（预期：既有 53 项全绿，证明 additive 零破坏）
- **Step 4：T040/T041 引擎测试先行**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/GreetingInterceptionTests.swift`（新增）
  - 改动要点：照抄 GreetingEngineTests 文件私有 harness；按 §7.1 GI 组矩阵写测试（此步拦截未实现，行为断言应失败）
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter GreetingInterceptionTests`（预期：能编译、行为断言红）
- **Step 5：T042 拦截实现**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：§5.3 全部 + §5.4 分离调用 + `greetingRejectionReason(ignoringActiveTurn:)`
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter GreetingInterceptionTests`（预期：除 contextualStrings 断言行外全绿）
- **Step 6：T043 contextualStrings 合并**
  - 改动文件：`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：§5.5 三处合并
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter 'GreetingInterceptionTests|RealtimeTextEngineTests|VoiceCommandMatchersTests'`（预期：全绿，含 4A/纯停播既有回归）
- **Step 7：DEBUG 面板行 + 全量门禁**
  - 改动文件：`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：§5.7 一行展示
  - 最小验证命令：按 §7.2 全量门禁序列
- **Step 8：T044 真机验收（用户执行，实施方备好操作单）**
  - 无代码改动；按 §7.3 口径协助用户执行 quickstart 4.1–4.3 并准备 research.md R2 回填素材（回填落盘动作在验收确认后按工作流收口处理）

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

**M 组：`Packages/MiniMateKit/Tests/MMAudioTests/SelfIntroCommandMatcherTests.swift`**

| 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- |
| 契约正例 | SI-P1–P10 逐字输入（`介绍一下你自己`/`自我介绍一下`/`小瓜，介绍一下你自己`/`介绍一下你自己吧`/`你是谁`/`你到底是谁呀`/`你是做什么的`/`你是干什么的`/`你能做什么`/`你能干什么呀`） | 10 条 `matches` 全部 `== true`（逐条带输入字符串的断言信息） |
| 契约负例 | SI-N1–N10 逐字输入（含`介绍一下这个功能`/`别介绍你自己`/`我不想听你介绍`/`你刚才介绍了什么`/`你介绍了你自己吗`/`我介绍一下我自己`/`你给我介绍个对象`/`你好小瓜` 等） | 10 条全部 `== false` |
| 边界 | 空串、`"  ，。！？ "` 纯标点空白、`"小瓜"`、`"小瓜呀"`、`"小瓜小瓜"` | 全部 `== false` |
| 长句附加任务 | `介绍一下你自己，顺便讲个笑话`、`你是谁呀我觉得你不是机器人`、`你能做什么然后呢` | 全部 `== false`（kernel 命中但残余不可剥离） |
| 变体正例（1A） | `介绍下你自己`、`给我介绍一下你自己`、`你自我介绍一下`、`请介绍一下你自己`、`小瓜你是谁`、`你能不能介绍一下你自己`、`你是干嘛的`、`你可以干什么`、`小瓜，你能做什么呀`、`晓瓜介绍一下你自己` | 全部 `== true` |
| 追加保守负例 | `我想听自我介绍`、`听你介绍自己`、`你要不要介绍一下你自己`、`讲个笑话`、`你是谁的女朋友吗` | 全部 `== false` |
| normalize 单测 | `normalize(" 小瓜，介绍一下你自己吧！")`、`normalize("你到底是谁呀")`、`normalize("小瓜小瓜你是谁")` | 分别精确 `== "介绍一下你自己"`、`== "你到底是谁"`、`== "你是谁"`；`吗` 不剥离（`normalize("你介绍了你自己吗")` 仍以 `吗` 结尾） |
| contextualStrings | 静态表内容 | 精确等于 §5.1 的 11 条数组（顺序敏感）；不含标点；与 kernel 无交集要求的断言不做（偏置表允许自然形态） |

**GI 组：`Packages/MiniMateKit/Tests/MMConversationTests/GreetingInterceptionTests.swift`**

| 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- |
| 正例 GI-1 常态窗命中 | 注视 + Listening 窗（listeningMuteCheck）说`介绍一下你自己`后闭麦 | `session.finishUserTurnCount == 0`；`session.clearCount >= 1`；`sentChunkCount == sentChunkCountAtLastClear`（清后零上行）；最终 `diag.lastGreetingTrigger == .userRequest`、`diag.greetingInterceptionStatus == .intercepted`、`diag.lastGreetingQuestionID != nil`；`recorder.count(of: .assistantSpeechStarted) >= 1`；`session.instructionsUpdates` 最后一条含`【固定问候上下文】`；store（InMemory 初始未消费）`load().hasConsumedFirstGreeting == true`；被拦截轮 `userSpeechStarted == 1` 且 `userSpeechEnded == 0` |
| 正例 GI-2 1a 后窗命中 | 复刻 mute 测试场景 2：播放中注视 1a 打断后说`你是谁` | 首个普通轮 `finishUserTurnCount == 1` 之后不再增加；greeting `.userRequest` 启动；`.assistantSpeechInterrupted(.userBargeIn)` 已发 1 次；无第二段云端回答事件 |
| 优先级回归 GI-3 | 同流程说`小瓜，静音吧` | 进 `.muted`（`gateState == .muted`）；`finishUserTurnCount == 0`；`lastGreetingTrigger == nil`；`greetingInterceptionStatus != .intercepted` |
| 优先级回归 GI-4 | postBargeIn1a 窗说`停一下` | 走纯停播拦截（`.assistantSpeechInterrupted(.stopPhrase)` 计数 +1）；`finishUserTurnCount` 不增；无 greeting 启动 |
| 未命中 GI-5 | 注视 Listening 说`今天天气怎么样` | `finishUserTurnCount == 1`（普通 commit）；无 greeting 事件；`greetingInterceptionStatus == .noMatch` |
| 负例 GI-6 | 注视 Listening 说`介绍一下这个功能` | `finishUserTurnCount == 1`；`lastGreetingTrigger == nil`；`greetingInterceptionStatus == .noMatch` |
| 偏置合并 GI-7（T043） | 分别启动 listeningMuteCheck 与 postBargeIn1a 窗 | 两窗 `fake.activeContextualStrings` 均：含`"小瓜"`、含全部 `SelfIntroCommandMatcher.contextualStrings`、含既有静音/停播词、无重复元素（`count == Set(count)`）；`fake.activeStopPhrases` **不含**`"介绍一下你自己"`等 selfIntro 词条 |
| 降级 GI-8 | `FakeStopPhraseRecognizer(preparedStatus: .unavailable(...))` 与 `.permissionDenied` 各一：注视说话闭麦 | 均 `finishUserTurnCount == 1`；无 greeting；`greetingInterceptionStatus == .noTranscript`；诊断字段编译期无转写（枚举）；不崩溃 |
| 降级 GI-9 | 窗口正常武装但从未 `emitTranscript`（空转写）闭麦 | `finishUserTurnCount == 1`；`greetingInterceptionStatus == .noTranscript`；无 greeting |
| 硬阻塞 GI-10 | `engine.holdReplies()` 后注视说`介绍一下你自己`闭麦 | `finishUserTurnCount == 1`（普通 commit 回退）；`greetingInterceptionStatus == .hardBlocked`；`session.clearCount == 0`；无 greeting；`releaseReplies` 后引擎后续轮次正常 |
| 竞态 GI-11（PB-7） | `suspendsUpdateInstructions` session：命中拦截→update 挂起期间用户重新开口说话进新 Listening→release update | greeting 不启动：`lastGreetingTrigger == nil`、store `hasConsumedFirstGreeting == false`；`greetingInterceptionStatus == .rejectedAfterClear`；用户新轮闭麦后 `finishUserTurnCount == 1` 正常提交；零崩溃零泄漏（`activePlaybackTaskCount() == 0` 收尾） |
| 极端 GI-12 | `FakeTTSProvider(failureRule:)` 首句失败：命中拦截→清除→greeting `.synthesisUnavailable` | 不崩溃；`finishUserTurnCount == 0` 且**不重送**（清除后无 commit）；`greetingInterceptionStatus == .rejectedAfterClear`；store 未消费；空轮事件对收尾后 `assistantSpeechStarted`/`assistantSpeechEnded` 各至少 1 次（情绪不卡死） |
| 打断交互 GI-13 | 命中拦截、greeting 播放中注视插话（`.standard` 语义） | `.assistantSpeechInterrupted(.userBargeIn)` 触发；greeting 不补播；后续新话题走普通轮（证明 `.userRequest` 未混入 firstSetup 保护） |
| 兼容回归 | `RealtimeTextEngineTests` 全量 + `GreetingEngineTests` 全量 | 既有全部断言零修改通过（4A mute、纯停播、1b、唤醒、greeting 53 项） |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测（matcher）
cd Packages/MiniMateKit && swift test --filter SelfIntroCommandMatcherTests
# 2. 目标单测（引擎拦截）
cd Packages/MiniMateKit && swift test --filter GreetingInterceptionTests
# 3. 全量测试（总数 ≥ 621 + 本任务新增数，零失败；沙盒内须加 CLANG_MODULE_CACHE_PATH/SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE 与 --disable-sandbox）
cd Packages/MiniMateKit && swift test
# 4. 包内模块 iOS 条件编译（#if os(iOS) 分支验证）
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
# 5. App 模拟器编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
# 6. 脱敏自查（新增 diff 中无密钥/厂商信息/转写持久化）
git diff --unified=0 | grep -iE 'api[-_]?key|authorization|bearer|sk-' || echo "sensitive scan clean"
# 7. 仓库状态
git status
```

#### 7.3 T044 真机验收口径（quickstart 4.1–4.3 / R2，用户执行）

- **4.1 正向命中**：注视小瓜逐条自然说 SI-P1–P10；至少 8/10 命中固定脚本；命中时无云端重复回答、无叠放；若首次状态未消费，本次出声合并消费且脚本结束后不自动重播；DEBUG 行“主动拦截”示 `intercepted`。
- **4.2 负向**：逐条说 SI-N1–N10；误命中 0/10；进入普通在线对话的只回答一次。正/负命中数回填 `research.md` R2；不达标先调 matcher/contextualStrings 并更新测试，**不得**靠扩大模糊匹配硬凑。
- **4.3 降级**：系统设置拒绝语音识别权限后说“介绍一下你自己”；App 不崩溃、不重复出声，按普通在线对话回答一次；DEBUG `stopPhraseStatus` 示权限拒绝且“主动拦截”示 `noTranscript`，诊断无任何转写原文新增存储；验收完恢复权限。

### 8. 项目附加产出要求

- 本任务不变更模块边界/生产入口/公共设施，`CODEBASE_MAP.md` 无需结构性更新；但 `MMConversation` 行的职责描述与 `MMAudio` 行的词表列举在收口时可顺带核对（由收口台账决定，非本任务强制）。
- 验收收口时须按工作流更新 `docs/HANDOFF_LEDGER.md`（US2 状态、R2 实测、量化矩阵遗留）。
- T044 实测结果回填 `specs/009-greeting/research.md` R2；若实测推翻 matcher/偏置设计，先更新契约与测试再迭代，不得静默放宽负例。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整；`recordUserRequestGreetingInterceptionOutcome` 的命名与 inline 形式（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突（含 `greetingRejectionReason` 增参影响既有调用点行为）；
  2. 需要修改文件改动表之外的文件（特别是 `VoiceCommandMatchers.swift`/`StopPhraseRecognizer.swift`/AvatarScreen）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、只读或隔离红线（含任何转写持久化/上传冲动）；
  5. 实测发现新的第三方库或环境阻断问题；
  6. 发现 input loop 串行假设不成立（如 input loop 已改为并发处理）——§5.4 全部推理需重估。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

### 2026-12-06 US2 复审闭环摘要

- Round 1 标准档独立只读复审（reviewer / SWE-2.1 High）：1 个阻断项——`嘛` 被当作尾语气词剥离导致 `你能干嘛` / `你可以干嘛` kernel 不可达；另有空字符串状态归类小修与 `你到底是做什么的` 口径歧义观察项。
- 实施方根因修复：`normalize` 保留 `干嘛` 中构词 `嘛`，继续剥离普通尾语气词；补充 compact kernel、尾语气词、不完整 kernel 正反回归；空字符串转写归入 `.noTranscript` 并补 GI-9b。
- Round 2 标准档复审：通过，阻断项 0；确认快照零修改、增量范围、matcher 边界、拦截顺序、input loop 并发、隐私与门禁输出。
- 最终门禁：`SelfIntroCommandMatcherTests` 9/9；`GreetingInterceptionTests` 14/14；全量 644 tests / 68 suites / 0 failures；MMAudio、MMConversation iOS build 与 MiniMate simulator build 均成功。
- 未提前收口：T044 真机验收未执行；未勾选 tasks；未 commit/push；未更新台账或地图。
- 2026-12-06 用户拍板口径歧义：`你到底是做什么的` 暂不纳入自我介绍拦截正例；保持 §5.1 精确 kernel 表不变。
- 2026-12-06 用户真机确认 quickstart 4.1–4.3 测试通过，US2 进入收口；用户未逐条回报原始命中计数，`research.md` 仅如实记录验收结论。
