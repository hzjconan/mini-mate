# M3 T002–T009 · 本地记录每轮对话，在 App 中核对已保存内容

- **状态**　已实施，独立复审及用户真机验收通过
- **Git 基线**　`main` @ `59a9245`，T001 已验收。
- **范围**　004 Phase 1 剩余两项及 Phase 2 全部六项，外加现有 Debug 对话面板的已保存轮次预览。
- **拍板决议摘要**　用户确认开工。合做 T002–T009，保留 Debug 面板的已保存轮次计数和首轮、最近两轮的持久化文本预览，重叠去重。T002 在两套构建中追加离线转写用途说明。

依据 `AGENTS.md`、宪章及 `specs/004-m3-memory-offline/plan.md:31` 已通过的 Constitution Check。设计阶段只写本单。开发与复审使用合成文本、替身和独立临时库。开发工具不得读取用户配置的模型厂商信息（含名称）、密钥、个人语音或真实会话库。真实内容由用户在自己设备上查看。用户确认验收后才勾选任务、提交或推送。

## 上篇 · 审阅与决策

### 1. 交付目标

完成一轮正常对话后，打开现有「对话调试面板」，可以看到「已保存轮次」加一，下面列出数据库中第一轮及最近两轮的用户原话和小瓜答复。退出并重新打开 App，无需再开始对话就能看到同样的记录。此项验收代表轮次持久化。跨会话回忆、摘要、长期事实抽取与离线语音识别分别有后续任务。

| 任务 | 一次交付中的职责 |
|---|---|
| T002、T003 | 两种构建均补充权限用途，App 链接 MMMemory 并持有唯一生产磁盘容器。 |
| T004、T007 | 先写估算用例，再交付带 10% 余量的 token 估算器。 |
| T005、T006、T008 | 先写存储测试，建立四个 SwiftData 模型及读写、删除、清空能力。 |
| T009 与调试验收 | 打通真实引擎收尾、轮次写入、会话关闭及冷启动修复，用持久化查询驱动预览。 |

### 2. 推荐拍板口径

1. **预览按全库对话发生时间排序。** 「第一轮」取最早开始的已保存轮次，「最近两轮」取最新两轮，新的排在前面。首轮优先展示，相同 ID 只展示一次。只在 Debug 构建的对话调试面板显示完整的两方文本。
2. **T002 只追加一句。** 003 M2 已交付停口令并已有用途和隐私说明。Debug 与 Release 的完整新值均为「用于在你未注视小瓜时离线识别「别说了」「停下」等停口令以立即停播，全程端侧处理不上传。离线对话时，小瓜也会在设备上把你的话转成文字。」离线转写器仍由 T027 交付。

## 下篇 · 实施与验收

### 3. 实际入口与约束

| 基线锚点 | 对本单的影响 |
|---|---|
| `Packages/MiniMateKit/Package.swift:26`、`App/MiniMate.xcodeproj/project.pbxproj:86` | 包已有 MMMemory 产品、空模块和导入测试。App 的 Frameworks 与产品依赖列表尚缺 MMMemory，须补齐本地产品引用。 |
| `App/MiniMate.xcodeproj/project.pbxproj:288`、`:320` | 生成式 Info.plist。改两组已有用途字符串，不创建独立 plist。 |
| `App/MiniMate/MiniMateApp.swift:5`、`App/MiniMate/AppComposition.swift:20`、`:63` | App 复用一个组合根。现有工厂已选定本次实时驱动并构造引擎，直接传递这一次使用的标识。 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:118`、`:3402`、`:3457` | 两条既有 UI 流均只保留最近的缓冲项。引擎内部持有原始 turnID 和收尾记录。持久化需要独立、有序、完整的交付。 |
| 同文件 `:2204`、`:2348`、`:2431`、`:2930` | 输入转写每次覆盖为最新快照；助手净文本在标签解析后追加。诊断记录可能按 maxRecentTurns 淘汰，须在终结时取得不可变快照。 |
| `App/MiniMate/Screens/AvatarScreen.swift:727`、`:793`、`:816`、`:1034` | 已有启动代次保护、停止逻辑、事件消费者及人工事件注入。注入或打开面板均不得产生记忆轮次。 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:67`、`ConversationDebugPanel.swift:290`（同目录） | 新区块位于现有对话调试面板，并显式放在 `#if DEBUG`。原有「最近对话轮次」显示运行期诊断。 |
| `specs/004-m3-memory-offline/data-model.md:5`、`research.md:24`（同目录） | 四模型和估算比例的规格来源。T020 的转写补全及 US1 摘要在后续交付。 |

### 4. 改动范围

| 文件或目录 | 职责 |
|---|---|
| `Packages/MiniMateKit/Package.swift`、`Sources/MMCore/`（相对包根） | 新增值类型记录契约，MMMemory 直接依赖 MMCore；维持 MMConversation 与 MMMemory 的独立产品边界。 |
| 包内 `Sources/MMMemory/Models/`、`MemoryStore.swift`、`TurnRecorder.swift`、`TokenEstimator.swift`（后三者同属 MMMemory） | Schema、隔离的存储访问、顺序消费和估算。 |
| 包内 `Sources/MMConversation/RealtimeTextConversationEngine.swift`、`Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 增加可选轮次交付出口，沿用现有替身和时钟验证所有收尾路径。 |
| 包内 `Tests/MMMemoryTests/` | 估算、存储、预览、记录器、故障和磁盘重开测试。 |
| `App/MiniMate.xcodeproj/project.pbxproj`、`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 本地产品链接、T002 用途、唯一容器及记录器接线、Debug 查询刷新与展示。 |

本单无新外部依赖。长期事实管理页面、摘要与抽取、会话上下文注入、音频保存、转写引擎、改动停口令以及 T046 的整套手动灾难恢复测试均属其他范围。

### 5. 数据与行为契约

#### 5.1 SwiftData 与 token

- `TokenEstimator: Sendable` 提供 `public init()`、`public func estimate(_ text: String) -> Int`。按 Swift Character 计数，单个 ASCII 标量的字符占 1/4，其余每个扩展字形占 1。ASCII 空格、换行计入。全串汇总，一次乘 1.10 后向上取整，空串为 0。可用整数计算 `ceil((ASCII数 + 4 × 其余数) × 11 / 40)`，中途不取整。
- 按 data-model.md 建立四个 `@Model`，各以原始 UUID 唯一标识。ConversationSession 保存 startedAt、可空 endedAt、vendor、mode、isSummarized（初始 false）及两组子关系。Turn 保存会话内从 1 开始的 index、起止时间、userText、userEmotion、assistantText、assistantEmotions、wasInterrupted、answerLatencyMs。SessionSummary 的轮次闭区间用两个 Int；MemoryFact 存规格中全部字段，以 sourceSessionID 保留来源。Session 到 Turn、Summary 均使用明确的逆向关系和 cascade。删除单会话保留独立事实，清空则删除四类数据。
- `AppComposition` 负责一个磁盘 `ModelContainer`，启动时先恢复未关闭会话，再接受新会话。使用同一 Schema 的内存配置和临时文件 URL 配置供测试。生产容器或恢复失败时将记忆功能标为不可用，原有语音流程仍能工作。禁止失败后以空内存库、删旧库或静默覆盖模拟成功。
- `MemoryStore` 使用单一隔离域串行写入，建议 `@MainActor` 配合一个专用 ModelContext，禁用这一个上下文的自动保存。每个写操作显式 save，失败 rollback，可重试。模型和 ModelContext 留在隔离域内，跨隔离域传 Sendable 值。读取计数和预览使用同一容器的已提交数据。提供按 ID 取会话、按 index 取子轮次、插入/读取摘要和事实、删除会话或单事实、清空、恢复、查询预览等小型具体接口；本单只验收存储层删除与清空。
- 新会话成功启动后建立会话行。全程以生成于本次启动的 sessionID 关联，重连沿用该 ID，完整停止后重新启动使用新 ID。在线 mode 为 `online`，vendor 复用工厂已有的实时驱动标识（当前模型配置无独立 vendor 字段），仅持久化该值，不另读配置、凭据或端点。正常停止写 endedAt，启动失败不产生会话。冷启动仅修复 endedAt 为 nil 的历史会话，有轮取本会话最后一个轮次的结束时间（按时间取最大值），空会话用 startedAt。再次恢复应零改动。
- 同一 sessionID＋turnID 重放为幂等，无新行、无 index 跳号。同一 turnID 指向另一会话视作归属错误，拒绝覆盖。记录轮次及建立关系在一次保存内完成。为失败后的重试保留原 ID 和快照，成功后丢弃。已关闭会话拒绝迟到的新轮；已保存轮次的同 ID 重放仍为幂等。

#### 5.2 从引擎交付终结轮次

使用 MMCore 中的轻量 `Sendable` 值契约。引擎构造器末尾增加默认 nil 的同步回调 `onRecordingEvent: (@Sendable (ConversationRecordingEvent) -> Void)? = nil`，既有引擎协议、状态机事件、Probe 调用及测试替身继续兼容。值类型的字段如下。

| 事件 | 有效载荷 |
|---|---|
| sessionStarted | sessionID、startedAt。每次新的成功 start 恰好一次，含以 muted/paused 状态成功启动的路径，在该会话首次启动输入输出循环前交付。开始失败或启动中已被停止的代次不交付。 |
| turnFinished | sessionID 及不可变轮次快照，字段与 §5.1 的 Turn 对齐，index 由串行存储分配。原始 turnID 来自引擎。 |
| sessionEnded | 同一 sessionID、endedAt。先交付所有应保存的终结轮次，再关闭本次会话。重连、暂停、面板消失不会另开会话。 |

1. 采用引擎 actor 已有的 `archiveTurnIfNeeded` 各调用点区分自然完结和截断，并使用原有一次性归档保护。逐个核对 stop、打断、停口令、用户抢占、连接丢失与正常结束。纯静音/停口令消费分支（基线 1722、1769）只控制设备，跳过新轮记录；其打断的上一个对话轮仍归档为中断。自然完成的对话即便没有可播音频也应归档；只有开始侦听、尚无对话内容即取消的尝试不计数。截断时已有任一方文本、已开始回答或已播出的对话均保存已有内容，wasInterrupted 为 true。终结判定和防重在首次跨 await 前锁定，旧轮完成不可污染新轮。特别覆盖正常播放收尾挂起时又被 stop/interrupt 抢占，以真实终结原因胜出。
2. startedAt 沿用引擎创建轮次时的 wall-clock，endedAt 取引擎时钟，最低为 startedAt。userText 为截至终结时收到的最后一个累积转写，final 到达后覆盖 partial，缺失用空串。assistantText 使用解析过的净文本，userEmotion 与 assistantEmotions 沿用本轮解析结果、rawValue 及出现顺序。answerLatencyMs 取既有 `TurnMetrics.mAnswer`，有限非负秒数乘 1000 后四舍五入，其余 nil。快照中排除原始标签串、音频、诊断警告和驱动配置。记录当前终结轮不能依赖历史诊断列表的长度；小容量淘汰测试也须保住每个有效轮次。
3. 组合根为每个引擎绑定独立的记录输入，回调只同步入队。一个消费者按 FIFO 串行写入启动、轮次、关闭，禁止每事件各起一个无序 Task 或使用有丢弃策略的 UI 流。TurnRecorder 提供等待已入队写入完成的屏障（如 `flush() async throws`）。App 的 stop 等引擎产生最后的事件再等屏障，之后释放该引擎的记录器。启动失败、代次取消及并发重新启动也必须释放各自的消费者。待写事件由原会话拥有，UI 面板开关、诊断重置及引擎替换均不影响已排队数据。写失败保留未提交队首及后继次序，下一次写入或 flush 再尝试；持续失败要在 App 标记记忆失败并让 flush 返回错误，禁止无限等待或伪报保存。关闭期仍失败的数据在本进程内保留至重试或显式退出，不能当作已持久化。
4. 现有 `ConversationEvent` 没有 turnID，且 `AvatarScreen` 已消费该流。T009 的「订阅 ConversationEvent」在此落实为订阅引擎同一轮次生命周期形成的专用记录事件，保留现有 UI 的顺序及缓冲语义。切勿从按钮、UI 测试注入或最近若干条 diagnostics 反推新轮次。

#### 5.3 「已保存轮次」Debug 展示

- 返回值包含总轮次数、可选首轮、最近最多两轮，每条只含 ID 及两方持久化文本。全库按 `startedAt` 升序，时间相同按 UUID 的规范字符串字典序升序；最近查询使用完整逆序。可给 Turn 加私有、随 id 一次写入的规范 UUID 排序键，确保磁盘查询也支持稳定次序。使用数据库 count 和两次有上限的取行（1、2），在同一串行读取中形成一致快照。先取最近两条，再从其中去除已显示的首轮，不能用第三近的记录回填。
- 面板打开时、每次成功保存影响结果时重新查询；冷启动首次打开直接查库。Debug 视图可观察组合根的提交版本或等效通知。容器初始化、读取、写入失败均以不含原始错误内容的状态提示，读取失败不可显示为 0。成功查询空库显示「已保存轮次 0」「暂无已保存轮次」。有记录时显示数量及有内容的分组「第一轮」「最近两轮」。每轮分别标注「你」「小瓜」，全文可换行；一方文本为空展示「未收到转写」或「无答复文本」，占位文案仅在视图使用。区块不展示厂商或底层错误，不把对话复制到日志、分析事件、偏好设置或截图产物。Release 仍记录轮次，排除该区块。

### 6. 推荐实施顺序

1. 补工程链接与用途配置，核对两处生成设置。T003 实际容器须使用 T006 的真实 Schema，与其余步骤一并交付。
2. 按 §7 先写目标测试并取得红灯，再实现独立估算器、四模型及 MemoryStore。在临时目录关闭并重开磁盘库，逐字段核对持久化及恢复。
3. 用合成引擎事件先验证 TurnRecorder 顺序、防重、失败与重试。用现有音频及会话替身新增归档测试后，再实现引擎回调与会话接线。用最小的 `maxRecentTurns` 场景覆盖原诊断淘汰路径。
4. 接入组合根和实际调试面板，完成 §7 两类构建、自动化和用户可执行的真机验收。保留每个阶段实际通过的证据供独立复审。

### 7. 确定性测试与门禁

| 用例 | 强断言 |
|---|---|
| TokenEstimatorTests | 空串 0；`abcd` 为 2；`你好` 为 3；`你abcd` 为 3；40 个 ASCII 为 11；单个家庭 emoji 为 2。纯 ASCII 空格与换行也计数。 |
| MemoryStoreTests | 内存容器增删查、两个会话之间的子对象隔离、级联删除只删目标会话的轮次和摘要、独立事实保留、单事实删除与全清。临时磁盘重开核对 ID、关系、字段、空字段、结束时间与原记录一致；再次恢复不变。 |
| TurnRecorderTests | 成功开始/失败开始、空会话、自然结束、重复归档、会话归属错误、未关闭恢复。模拟一次保存失败并重试，行数和 index 各只增加一次；永久失败显式报错。相邻会话立即启停、最后一轮随后 stop，保证最后提交可查询。 |
| RealtimeTextEngineTests | 注入 partial→final 和含标签的助手文本，保存原始 ID、最终用户文本、净答复、情绪与已知延迟；自然结束 false，插话、停止或断网截断 true；重复收尾只交付一次；纯本地控制不增轮次。UI 的事件顺序和已有测试预期继续通过。 |
| 预览查询 | 固定 UUID 和时间，跨两个会话插入 A–E。0 条空态；1 条 A；2 条首 A、近 B；3 条首 A、近 C/B；5 条首 A、近 E/D。打乱插入次序及设置同一时间验证 tie-break，核对每行两段不同的合成文本，冷启动重开结果一致。读取失败与缺失单侧文本分别断言。 |
| 打包 | Debug/Release 模拟器 App 均包含 §2 完整字符串。Release 编译通过，持久化接线在 Release 生效，新增文本预览由 DEBUG 条件隔离。 |

从仓库根目录执行。测试库、编译缓存和两种配置的派生数据使用临时目录。

```bash
(
  set -eu
  build_dir=$(mktemp -d /tmp/minimate-m3-foundation.XXXXXX)
  export CLANG_MODULE_CACHE_PATH="$build_dir/clang"
  export SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE="$build_dir/swift-cache"
  (
    cd Packages/MiniMateKit
    swift test --disable-sandbox --scratch-path "$build_dir/package" --filter MMMemoryTests
    swift test --disable-sandbox --scratch-path "$build_dir/package" --filter RealtimeTextEngineTests
    swift test --disable-sandbox --scratch-path "$build_dir/package"
  )
  expected='用于在你未注视小瓜时离线识别「别说了」「停下」等停口令以立即停播，全程端侧处理不上传。离线对话时，小瓜也会在设备上把你的话转成文字。'
  for config in Debug Release; do
    xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate \
      -configuration "$config" -destination 'generic/platform=iOS Simulator' \
      -derivedDataPath "$build_dir/app" build CODE_SIGNING_ALLOWED=NO
    plist="$build_dir/app/Build/Products/$config-iphonesimulator/MiniMate.app/Info.plist"
    actual=$(/usr/bin/plutil -extract NSSpeechRecognitionUsageDescription raw -expect string -o - "$plist")
    test "$actual" = "$expected"
  done
  git diff --check
  git status --short
)
```

**用户真机验收**　打开 Debug 面板记下基线数量和已有首轮。使用可辨认的非敏感短句完成至少三轮正常对话。检查总数相对基线增加三轮，面板列出库中首轮和最新两轮的两方实际文本，最新轮在前且无重复。停止对话并彻底退出，重新启动后直接打开面板，再核对相同的数量和内容。已有历史时须保留历史首轮。用户只需反馈数量与是否符合；设备上的文本留在设备。该步骤与自动门禁分别记录状态。

### 8. 收口产出

实施方用 task-review-loop 做独立只读复审。记录目标用例、全量用例、两类构建的实际结果及用户真机观察。用户确认验收后仅勾选 004 的 T002–T009；同步 `docs/HANDOFF_LEDGER.md` 和 `docs/CODEBASE_MAP.md` 的 MMMemory、App 组合根、轮次归档入口与 Debug 查询位置。后续 US1 可沿用本单 schema、估算器及存储入口。

### 9. 偏差处理

可调整私有函数拆分、文件组织、SwiftData 查询实现与测试用临时路径，须满足上述强断言。发现隐含的终结路径、异步竞态或旧调用方破坏时，优先修复根因并补回归。涉及扩大公共协议、改变现有情绪/语音事件语义、降低持久化保证、放宽项目隐私红线或改动本单之外的功能，先报告具体冲突。Xcode 或设备环境问题如实区分已通过、未验证及失败项。

## 复审闭环记录

实施由隔离 `implementer`（`gpt-6.2-astra`，`medium`）起步。首节点遇到额度限制，由继承主会话配置的隔离节点接手并完成。独立只读审查由 `gpt-6.2-astra`（`high`）完成。三轮均用工作区只读指纹核实审查期间无改动。

| 轮次 | 发现与处置 | 门禁 |
|---|---|---|
| 1 | 找到首连期间重连、重叠停止、控制或断线与自然收尾竞争、同一答复分片保存不全、CRLF 估算五项阻断。修复均补回归，并将延迟断言固定为 925 ms。 | 记忆 4、引擎 53、全量 389 项通过。两种模拟器配置构建及产物权限文案核对通过。 |
| 2 | 四项阻断已关闭。发现暂停或静音在识别器挂起期间撤销会提前写入半段对话。调整为仅在轮次真正终结时提交，持续控制与明确断线仍归档为中断。 | 记忆 4、引擎 58、全量 394 项通过。两种模拟器配置重建及产物权限文案核对通过。 |
| 3 | 复核四种暂停与静音场景、原有阻断项和 925 ms 断言。阻断项清零，无未决分歧。 | 记忆 4、引擎 59、全量 395 项（45 套）通过。Debug、Release 模拟器构建成功，两份 App 包中的语音识别用途逐字匹配定稿。`git diff --check` 通过。 |

最终送审指纹 `79284e0dd0ce07478812be7b352eb3243052a5c8860bdf4dfbc8219f2562664e`。用户确认真机验收通过，Phase 1 和 Phase 2 收口。
