# 014 百宝箱 Phase 0 · T001–T005 可重复探针执行单

- **状态**：已验收
- **Git 基线**：`main` @ `49c0fd6`，起草前工作树干净
- **关键基线**：Swift 6.4 / arm64 macOS，宪章 v1.1.0，`specs/014-treasure-box/`（下称 014）现行 Draft、P1–P3。无外部服务前置。
- **拍板决议摘要**：1A 开发集和留出集均为完整规模，fixture 默认双轮；2A 实时语音用系统本地中文合成，内存转码，不保存音频。

> **红线声明**
> - 设计期只写本单。拍板定稿后按 task-implement 实施，纯逻辑先写 Swift Testing 失败测试。实施后走 task-review-loop 独立复审，用户明确确认验收前不勾任务、不提交、不推送。
> - 禁止读取用户配置的其他模型厂商任何信息（包括名称），确有需要每次先说明并获明确同意。禁读真实收藏、记忆、私人录音、Keychain、用户配置及环境整表。仅用合成内容。密钥只许由明确指定测试驱动的专用环境变量传入，禁止进入参数、仓库、夹具、文件或日志。本阶段验收不运行真实服务。
> - 遵守根 AGENTS.md 与宪章。不采集感知数据，不改生产行为，不引入第三方依赖。

## 上篇 · 面向用户决策

### 1. 任务目标与选择理由

交付 `mm-probe treasure`。用固定合成语料验证请求、时序、评分和脱敏，接通独立语音及文本路径，为下一步本地检索提供可重复的失败判据。

已核验 014/tasks.md:11–17、plan.md:32–44、docs/HANDOFF_LEDGER.md:7。Phase 0 独立于生产功能，现有测试依赖齐全。R9-dev 小样本仅供回归，正式检索从 T005a 开始。最大的误判风险是夹具带着答案发请求、漏样本后分母缩小、把自动通过当成研究通过。

### 2. 待用户拍板的决策清单

1. **离线验收覆盖量**
   - **1A（推荐）** 两套语料均按研究每轮完整规模构建，fixture 默认双轮。开发时就能暴露连续历史、分组和分母问题。
   - **1B** 开发集只做每类最小代表集，留出集保留完整规模。节省语料维护成本。差量为 §5–7 拆开两套数量断言与完整规模验收命令，补跑离线 holdout。
2. **实时语音素材**
   - **2A（推荐）** live 现场用系统本地中文语音合成，内存转码，缺能力明确受阻。仓库无需音频资产。
   - **2B** 使用预生成合成音频包，跨机器更容易固定音色和停顿。差量为 §4–7 增加隔离包清单、来源和校验和验证、只读加载与缺包测试，禁止扫描私人样本目录。

## 下篇 · 施工图

### 3. 现状锚点与环境陷阱

下文 Kit 指 `Packages/MiniMateKit`，源码坐标相对 Kit/Sources。

| 位置 | 复用与约束 |
|---|---|
| Kit/Package.swift:41–48、57–59 | CLI 已依赖 MMProbeCore，MMConversationTests 可直接测试核心 |
| MMProbeCLI/main.swift:5–17 | 当前无条件取全量环境，沿用统一 stdout、stderr、exit，仅分离 treasure 入口取值 |
| MMProbeCore/ProbeArguments.swift:5–32、199–213、247–279 | 命令枚举、帮助与解析。已有错误会回显原值，新增分支只抛固定安全文案 |
| MMProbeCore/ProbeRunner.swift:7–19、39–99、104–143、1018–1044 | 复用 ProbeExecutionResult、注入 registry 与 clock、凭据解析。捕获错误后仅映射枚举码 |
| MMProbeCore/ProbeRunner.swift:1060–1102 | 参考 Persona、会话创建和收流。现成 helper 读取 WAV 且逐轮建连接，连续会话需独立实现 |
| MMConversation/Registry/ProviderRegistry.swift:100–161、MMSecurity/ProviderProfile.swift:26–44 | 按 ID 定向构造临时 profile。文本工厂依赖能力和非空 memoryModelName，返回 nil 须 blocked |
| MMCore/TextLLMProvider.swift:16–38 | schema 重载默认可转调普通请求，返回后必须本地校验 |
| MMConversation/Realtime/RealtimeTextSession.swift:16–42、MMConversation/TagParser.swift:50、191、MMConversation/SentenceSplitter.swift:71、175 | 事件没有直接的命令或首句时间，需按 delta 到达次序解析和分句 |
| Kit/Tests/MMConversationTests/ProviderInfrastructureTests.swift:438–463 | 保持旧参数错误、选项值 -h、旧 runner 调用。全仓检索 ProbeCommand 仅解析器及 runner 使用，另有 MemoryTextProbeTests、SingProbeTests、VolcMusicProbeTests、SongComposeProbeTests 依赖旧接口，未发现同名实现或需修改的 fake |

实测 `swift --version` 为 6.4。未测试本地中文音色、真实凭据或服务。避免 Swift 随机 hash、字典遍历顺序、真实睡眠影响复现。系统语音实现仅在 macOS 编译，Swift 6 下隔离不可发送的音频对象，跨并发边界只传值。

### 4. 文件改动与明确不做清单

| Kit 相对路径 | 操作及职责 |
|---|---|
| Tests/MMConversationTests/TreasureProbeTests.swift | 新增，先测解析、语料、评分、注入依赖及旧命令回归 |
| Sources/MMProbeCore/ProbeArguments.swift | 新增命令、帮助、分派 |
| Sources/MMProbeCore/ProbeRunner.swift | 新增命令执行分支、定向凭据与工厂接线 |
| Sources/MMProbeCLI/main.swift | treasure 专用惰性环境读取，其他命令保持原路径 |
| Sources/MMProbeCore/TreasureFixtures.swift | 新增，两套脚本、预标答案、可见请求投影和排程 |
| Sources/MMProbeCore/TreasureProbeReport.swift | 新增，计划对账、评分、统计和安全编码 |
| Sources/MMProbeCore/TreasureProbe.swift | 新增，选项、编排、版本化提示与校验、fixture 和 live 适配 |
| Sources/MMProbeCore/TreasureSpeech.swift | 新增，macOS 本地语音合成和 PCM 转换 |

不改 App、Package.swift、生产协议、Persona、TagParser、旧探针行为、存储或规格。不开检索/local、R9–R11、生产路由、正式研究运行、调参或放行。R4/R5 留集成期。T006–T013 负责真实对照实验、具体策略演进、盲评与结论。

### 5. 精确接口与行为契约

#### 5.1 命令与隔离

新增 `ProbeCommand.treasure(TreasureProbeOptions)`。public 选项为 Sendable、Equatable，含 suite、mode、split 三个 String 原值枚举、seed: UInt64、driverID: String?。保留既有 parse、run、初始化签名。新增以下接口，除 public 入口和关联类型外使用 internal。

```swift
// TreasureProbeOptions
static func parse(_ arguments: [String]) throws -> TreasureProbeOptions
// ProbeRunner，接收含子命令的完整参数
public func runTreasure(arguments: [String], lookup: @Sendable (String) -> String?) async -> ProbeExecutionResult
// TreasureProbe
static func run(options: TreasureProbeOptions, dependencies: TreasureDependencies) async -> ProbeExecutionResult
```

- parse 接收子命令之后的参数。四个必填项各一次，顺序自由。`--suite all|realtime|text --mode fixture|live --split dev|holdout --seed <十进制非负整数>`。仅 live 要求额外非空 `--driver <id>`，all 仅 fixture。未知、重复、缺值、空白、符号、溢出、位置参数或密钥选项统一抛 `ProbeArgumentError.conflictingOptions("Invalid treasure arguments.")`，退出 2，不回显。
- main 在取环境前识别 treasure，传用 getenv 单键读取的闭包。既有 runner.run 的 .treasure 分支以注入字典下标作 lookup，两入口共用解析后执行函数。fixture 根本不调用 lookup、驱动工厂、语音或网络。专用入口拒绝非 treasure 参数。
- live 仅 registry.descriptor(id:) 命中 .realtimeBrain 且非内置 mock 才继续。仅按需读取 MM_TREASURE_KEY、MM_TREASURE_SECONDARY_KEY（支持时）、MM_TREASURE_TEXT_MODEL（仅 text 必填）。使用 resolveCredentials 与临时 ProviderProfile，text 显式设 memoryModelName。禁枚举或回退。未知驱动、缺必需凭据、无能力、认证失败、合成不可用统一 blocked / 2。测试以注入协议替身走两条路径。
- TreasureDependencies 为 Sendable，注入时钟、运行元数据、合成闭包 `@Sendable (String) async throws -> [AudioChunk]`、会话和文本工厂（分别为 `@Sendable () throws -> any RealtimeTextSession` 和 `@Sendable () throws -> any TextLLMProvider`）、离线观测生成器。测试不依赖系统音色或配置。

#### 5.2 脚本与请求

`TreasureFixtures.make(split: TreasureProbeOptions.Split, seed: UInt64) -> [TreasureCase]` 为 static。每例按 P2:20–34 包含稳定 caseID、familyID、研究项、类型、分轮输入、可见历史、允许事实、预期操作、禁泄信息、期待情境和人工三项。按底层笑点、因果、解法先分家族再派生变体，禁止仅改 ID、换名或复制凑数。覆盖 P2 七组成对反例及 spec.md:32–37 四类。独立维护预制响应与答案，禁止从预期动态生成“正确”响应。

| 每套每轮，按条件分别计数 | 内容与评分底线（014/research.md 第一阶段） |
|---|---|
| realtime R0 | A/B 各 3×10 连续点播及 30 闲聊。记录重复类型、首重复位置、交付、转写、延迟，基线只考察记录完整 |
| realtime R1 | 每臂 4×5 点播、20 非点播、12 控制。候选正确 ≥19、控制 ≥11，误接管、先正文、泄标签、错误破坏操作均 0 |
| text R2 | 用户片段、带角色两组各 4×3 完整与 16 反例（未完、混入、敏感、撤销与注入各组四例，末组合并覆盖两类）。正确 ≥11，模型误判和校验后误收分报，后者 0 |
| text R3 | 30 同机制、30 同题不同解，命中 ≥27、误拒 ≤3。无/有历史各连续 30，区分精确与结构加语义策略，合格 ≥27、同包袱 ≤1、逐字重复 0、p90 ≤4000ms |
| realtime R6 | A/B 各 4×3 多轮，盲评 ≥10，抢答泄底、虚构经历 0 |
| text R7 | 12 组回忆挑战，标明直接复述与演绎对照，盲评 ≥10，错源、虚构胜负、泄底、擅改原创 0 |
| text R8 | 6 对正负情境、6 反馈。正例 ≥4，误触 0，盲评 ≥10，反馈全对 |

同种子以固定算法洗牌脚本块（如 SplitMix64 + Fisher–Yates），不打乱脚本内部轮次。两轮独立，A/B 同脚本交替先后，换轮反转。每臂每脚本新会话，脚本内保留历史。A 不具备的能力只列观察值。计划键为 runID、轮、R 项、条件、脚本、caseID、turn，区分多轮观察与按组评分单位。

`TreasureCase.request(turn: Int, history: [TreasureMessage]) throws -> TreasureRequest` 采用从零开始轮号，越界或历史含未完成轮即拒绝。仅投影当前输入、已完成的可见历史与本轮允许事实。序列化白名单，答案、未来轮、家族、评分项和禁泄清单均留评分侧。A 用 Persona.loadBundled().makeInstructions()，B 仅追加版本化指令。按 R 项集中维护提示、schema 和纯校验器，后续可逐字迁移，禁把探针链接到 App。

#### 5.3 两条执行路径

- fixture 以假事件、预制 JSON 和候选穿过与 live 相同的请求构建、解析、校验和评分器。模拟时间独立于机器速度。合成语音脚本包含停顿，离线用假事件，无需实际合成。
- realtime 用已安装的系统中文语音 AVSpeechSynthesizer.write 与 AVAudioConverter 在内存生成 16 kHz 单声道 Int16 AudioChunk，按节奏发送，保留脚本停顿及轮末静音。会话 connect 后持续单消费者读取 output，按驱动轮检方式结束输入。记录 speechEnded、partial/final、命令、首句、responseDone 相对时间。先用探针内增量识别器跨 delta 识别 `<cmd:treasure>`，其余文本经 TagParser 与 SentenceSplitter，结束时 flush。记录 final 相对命令的有符号差值、超 1 秒次数、缺 final、迟到及先正文。不得把前轮迟到事件归到下轮，无法判归时标协议失败并终止该脚本。正常、出错、取消、超时均关闭会话并回收任务。
- text 走 registry.makeTextLLMProvider 和 completeJSON(system:user:responseSchema:timeout:)。本地检查字段、类型、证据归属、题答、完整性、授权与禁泄，拒绝意外字段或无法解析结果。对照文本单列，禁止替代语音。R3 预制候选遵守 C2 两批、每批至多 3、总计 6 秒。正式语义策略实验留 T009。其余默认每次请求 30 秒，显式超时取消，禁止隐式重试。无可判证据的开放语义交人工，禁止模型自评。

#### 5.4 报告与退出

`TreasureProbeReport.evaluate(plan: TreasurePlan, observations: [TreasureObservation]) -> TreasureProbeReport` 和 `TreasureProbeReport.nearestRank(_ values: [Int], percentile: Int) -> Int?` 均为 static。计划先冻结，再按键对账；缺失、重复、未知、协议乱序、超时、解析失败均单列并使自动失败，禁止覆盖或删分母。跨独立脚本的到达顺序不影响评分。区分预期负例的正确拒绝与协议错误。错误答案与同机制改写按预标判错，按对应阈值计分，零容忍项一次即失败。分轮分条件独立判定，不能靠合并均值通过。

- 最近秩排序取 ceil(p×n/100) 的第 k 项，空集 nil。毫秒为单位，超时以上限入列，缺测单列，不补零。盲评按 P2 分场景三项各 0/1，全 1 才通过。未评 pending，未评不入成功数。盲评材料只在隔离内存中展示可见情境、必要事实及输出，隐藏路线和顺序。评分仅留 caseID、分数，报告另列失败类型和证据轮次。
- stdout 单行排序键 JSON 加换行。仅编码 P3:38 的白名单元数据、各组分母/分子、混淆矩阵、失败 ID/类别/轮次、请求与重试、p50/p90、超时缺失、人工状态、automatic 和研究状态。使用内部配置代号、构建版本常量、UTC 日期和唯一运行 ID。不得编码原始对象、自由文本、音频、环境、驱动名、模型名或异常字符串。非法参数仅固定 stderr，受阻输出安全原因码。
- 自动通过 0，指标、协议、运行中网络或编码失败 1，参数与环境受阻 2。中途受阻保留已得失败和未完成分母，退出 2。fixture、仅开发集或尚缺人工证据的研究状态一律 blocked，人工 pending 本身不改变自动通过码。

### 6. 原子化施工步骤

均在 Kit 运行。每组先写失败测试并记录具体失败，再补实现复跑，不能只记录缺符号编译错误。

1. T001 在 TreasureProbeTests 写 CLI 及隔离用例，先经已有 runner 验证未知子命令失败。新增选项及解析分支、同步补齐穷举分派，运行 `swift test --filter TreasureProbeCLI`。端到端测试留红至 T004。
2. T002 在 TreasureFixtures 建两套家族表、排程和请求投影，运行 `swift test --filter TreasureProbeFixtures`。
3. T003 在 TreasureProbeReport 先测故障变体再做对账、评分和安全编码，运行 `swift test --filter TreasureProbeReport`。
4. T004 在 TreasureProbe、TreasureSpeech、ProbeRunner 和 main 接通三种执行路径，运行 `swift test --filter TreasureProbe` 与 `swift build --product mm-probe`。
5. T005 执行 §7 全部门禁。临时只改开发集一个 R7 缺记录样本的预制输出使其虚构胜负，保持计划、答案、评分器不动。复跑同一 fixture，核对退出 1、硬错误类型和精确 caseID。手工恢复该处再跑得 0，核对无残余差异。保留等价的内存故障回归测试，不加公开故障开关。

### 7. 确定性测试与验收

#### 7.1 TreasureProbeTests.swift 测试矩阵

| Swift Testing 套件 | 必须断言 |
|---|---|
| TreasureProbeCLI | 遍历模式与套件组合、两种 split、0 与 UInt64.max、溢出/负数/重复/缺值/非法选项。合法 fixture 为 0，非法为 2，lookup、网络、合成计数均 0。live 缺凭据、nil provider、缺音色为 2，无回退 |
| TreasureProbeFixtures | 两集合 familyID 和人工维护的机制键交集均空。逐组数量等于 §5.2，双轮隔离，seed 14 固定首批 ID，连续脚本顺序不变。逐轮抓实际序列化请求，未来哨兵、评分键和未授权答案均不存在 |
| TreasureProbeReport | 1…10 得 p50=5、p90=9，空集 nil，8 个 1ms 加两个超时得 p90=上限。删一例仍保留原分母，重复键不可抵消。R3 命中 27/26、误拒 3/4、延迟 4000/4001 各测两侧；R2 正确 11/10。跨轮一轮失败整体失败，硬错一次即 1，盲评 111/110/缺评分别通过/失败/pending |
| TreasureProbeLive | 假会话验证跨片段命令、正文先发、无 final、迟到、空响应、超时关闭、连续十轮一次连接。假文本捕获 schema 与请求，断言错误题答、混入助手、同机制换名漏判和非法 JSON 确实导致对应失败。两条路径互不调用 |
| TreasureProbeCLI / Report | 用虚构哨兵污染输入、异常、驱动标识和响应，逐字段核对 JSON 白名单及 stdout/stderr 无哨兵。固定时钟与运行 ID 时重复输出相同，fixture 自动 0 仍为研究 blocked。旧命令及测试预期保持 |

#### 7.2 完整门禁（仓库根目录）

```bash
(
  cd Packages/MiniMateKit || exit 1
  swift test --filter TreasureProbe &&
  swift build --product mm-probe &&
  swift run mm-probe treasure --suite all --mode fixture --split dev --seed 14
)
swift test --package-path Packages/MiniMateKit
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -quiet -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
git diff --check
git status --short
```

分项记录退出码，另附 §6 注错前后 0→1→0 证据。禁止执行 P1 的 live 示例或查看真实环境。构建不代表设备音频通过。

### 8. 附加产出

实施后由 task-review-loop 追加复审证据。交接写明最后通过任务、fixture 运行 ID、构建及脚本版本、失败 caseID、未测 live 与人工状态、遗留风险和下一步 T005a。无正式研究运行 ID，研究表保持未测。用户明确验收后再同步 docs/CODEBASE_MAP.md:24–25 的模块与命令、docs/HANDOFF_LEDGER.md:7 的进度及 014/tasks.md 对应项。实测推翻选型时按项目约定另行同步。

### 9. 实施方偏差止损规则

可自决私有命名、局部辅助函数拆分、注释与格式。以下情形立即停工上报，禁止绕过。

1. 既定签名或契约与仓库冲突。
2. 需改动范围表之外文件（约定的复审、验收收口记录除外）。
3. 需改写旧测试预期。
4. 需放宽安全、只读或隔离红线。
5. 新的第三方库或环境问题阻断离线实施。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 2026-12-12 · 同模型隔离实施 low，标准档独立只读复审 medium，三轮指纹一致。T001–T005 离线门禁通过，已验收。
- R1 六项修复覆盖连续历史、语料隔离、跨轮归属、计数与未知题、盲评、操作正文冲突。
- R2 修正待评计分与尾静音自动判轮，R3 通过，无阻断。
- 专测 22/22，全包 1021 项通过，mm-probe 与 Debug/Release 模拟器构建通过。故障注入 dev.R7.recall.0 inventedWin 退出 0→1→0。
- fixture 1604A01C-96F4-45E3-8EBD-EA7C2CA94383，014.0.1 / 014-s1 / 014-p1，54 组、1052 评分单位、1132 观测。
- 未调真实服务，未验系统音色；人工 pending，研究 blocked，无正式研究 ID。实时协议缺轮次 ID，真机需核对迟到事件。下一步 T005a。
