# 014 Phase 0B · T005a–T005c 百宝箱端侧检索执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `20d3bc9`，起草前与 origin/main 同步，工作树干净
- **关键基线**：T001–T005 已验收。Swift 6.4 arm64、Xcode 27.0 (27A266a)，Kit 最低 iOS/macOS 26。R9-dev 只有 macOS 初测，正式 R9 尚无结果。
- **拍板决议摘要**：1A 现有测试体系增加显式 iPhone 测试入口，隔离 App。2A 开发集自动校准并冻结参数后直接双轮留出，缺设备单列 T005c 受阻。

> **红线声明**
> - 仅用隔离的合成库。禁止读取真实记忆、私人样本、用户配置的其他模型厂商信息（包括名称）、密钥或全量环境。不得联网、下载模型、访问 Keychain、输出原文、向量、检索词、关联线索或原始异常。
> - 遵守 AGENTS.md、宪章及 014 契约。Swift 6 严格并发、Swift Testing 先红后绿，不加依赖。设计期只写本单，拍板定稿后开工，验收前不勾任务、不提交、不推送。

## 上篇 · 面向用户决策

### 1. 任务目标与选择理由

T005a 复核小样本并打通独立检索命令，T005b 比较人工字段的词法、向量与融合路线，冻结参数，T005c 用同一套算法在 iPhone 上验证延迟、内存和降级。已核实唯一前置 T005。人工索引能先回答端侧召回的上限和成本，真实提取差距留给 T008 → T012a。

初测融合比结构词法多命中 3/36 条前三，但 12/12 条库外输入都有候选。必须同时测拒绝与澄清。CLI 仅支持 macOS，真机需要独立测试入口。设备未跑、向量缺失和实测未达标要分别记录。

### 2. 待用户拍板的决策清单

1. **真机如何复测**
   - **1A（推荐）** 在现有 MMConversationTests 增加显式启用的 iPhone 测试，复用 MMProbeCore，隔离 App。记录测试进程常驻量，保留生产整机复核事项。
   - **1B** 单独建立无业务依赖的 iOS 探针宿主，便于 Instruments 长时间采样。需在 §3–8 增补独立工程、签名、探针导出和隔离审计，仍禁止接入 MiniMate App。
2. **何时揭开留出集**
   - **2A（推荐）** 开发集按固定网格自动校准，写入版本化参数并验证冻结后，在本任务内完成 macOS 与可用真机的双轮留出。缺设备单列 T005c 受阻。
   - **2B** 冻结后先提交开发结果供用户复核，确认后继续双轮留出。§6–8 在冻结与留出之间增加人工停点，停点时不得宣称 Phase 0B 完成。

## 下篇 · 面向实施方的施工图

### 3. 现状锚点与环境陷阱

下文 Kit 为 `Packages/MiniMateKit`，Core 为 Kit/Sources/MMProbeCore，Tests 为 Kit/Tests/MMConversationTests，Spec 为 `specs/014-treasure-box`。先按 Spec/tasks.md:7–10 读规格及契约。

| 位置 | 约束 |
|---|---|
| Spec/tasks.md:18–24,35–38，plan.md:16–20，research.md:26–28 | T005 已勾；人工字段结论、实际提取和最终选型分开 |
| Spec/contracts/probe.md:36–43，contracts/retrieval.md:3–19，contracts/storage.md:23–25 | P3/P4 决定报告、退出和隔离，R9 决定矩阵与硬门槛，S3 禁记索引内容 |
| Kit/Package.swift:7–10,41–48,56–60，Kit/Sources/MMProbeCLI/main.swift:1–14 | 测试已有 MMProbeCore 依赖。CLI 的 treasure 专路按需查单键，保持原入口 |
| Core/TreasureProbe.swift:7–38,416–425，TreasureFixtures.swift:458–466 | 旧 suite 非 all 且非 realtime 会匹配 text。检索必须在进入 TreasurePlan 和加载人格前独立分流 |
| Core/ProbeArguments.swift:201,214–217,260，ProbeRunner.swift:8–17,78–82,105–120,160 | 两入口汇入 executeTreasure。复用 ProbeExecutionResult 和通用参数解析，不动 live 注册与鉴权 |
| Core/TreasureProbeReport.swift:62–87，Tests/TreasureProbeTests.swift:16–44,189–203,221–238,601–602 | 沿用最近秩与脱敏 JSON 习惯。旧测试直构 options、注入 TreasureDependencies 并直调 run，保留签名及旧结果 |
| Spec/experiments/retrieval-pilot.md:7–24，docs/tech-selection.md:491 | 初测是开发回归。iOS 有首次 nil 记录。已核实本机 iPhoneOS SDK NLEmbedding.h:25–26,49,54–55 有句向量 revision 枚举及显式加载接口 |

已全仓检索 Swift 调用与测试替身。旧套件之外无独立 treasure 分发 mock。usageText 另受 MemoryTextProbeTests.swift:401–404 和 SongComposeProbeTests.swift:89–91 约束，仅追加专用行。未在设计期运行模型、构建、连接设备或验证签名，禁止预填可用性。

### 4. 改动范围与明确不做清单

| 路径 | 操作与职责 |
|---|---|
| Core/TreasureProbe.swift、ProbeArguments.swift、ProbeRunner.swift | 修改枚举、合法组合、帮助和唯一分流点 |
| Core/TreasureRetrievalCorpus.swift、TreasureRetrievalPilot.swift | 新增独立样本、答案和初测回归 |
| Core/TreasureRetrievalIndex.swift、TreasureRetrievalEmbedding.swift | 新增词法与向量索引、版本和排序 |
| Core/TreasureRetrievalCalibration.swift、TreasureRetrievalFrozen.swift | 新增校准器及冻结值 |
| Core/TreasureRetrievalProbe.swift、TreasureRetrievalReport.swift | 新增编排、资源计量、判分与输出 |
| Tests/TreasureProbeRetrievalTests.swift、TreasureProbeRetrievalDeviceTests.swift | 新增确定性单测与显式真机复测 |
| Spec/contracts/probe.md:3,41–43、quickstart.md:7,47–49、research.md:3,26–28、experiments/retrieval-results.md（新增） | 更新 P4、Q8 和实测状态，附脱敏结果与冻结清单 |

不动 App、项目配置、Package.swift、生产模块、普通记忆、歌本、Prompt、旧夹具、初测附录或旧测试。无真实提取、远端服务、R3 同包袱、A/G、R10/R11、T013 路线放行。无生产持久化、向量数据库或自动启用。台账与地图仅验收收口同步。

### 5. 精确接口与行为契约

#### 5.1 入口与隔离

- TreasureProbeOptions.Suite 追加 retrieval，Mode 追加 local。保留 `static func parse(_ arguments: [String]) throws -> Self`、五个原字段和原构造。仅新增 `--suite retrieval --mode local|fixture --split dev|holdout --seed <uint64>`，禁止 driver。local 专属 retrieval，retrieval 禁 live。旧 all/fixture 仍只跑 Phase 0。非法组合、缺项、重复项、溢出、未知项沿用 invalid 与退出 2，不回显值。
- 在 ProbeRunner.executeTreasure 首行按 suite 转发至 `TreasureRetrievalProbe.run(options: TreasureProbeOptions, dependencies: RetrievalDependencies = .system) async -> ProbeExecutionResult`。两个 runner 入口一致。fixture 只喂预制打分记录，不创建真实索引、不触发系统向量或加载留出答案。local 跑真实算法。禁止触碰 lookup、驱动工厂、语音、人格或请求链路。
- 核心类型均 internal。RetrievalDependencies 提供可替换的运行 ID、日期、单调微秒时钟、进程常驻字节、向量加载器及强制禁向量开关。系统加载延迟至 local 的 D/F。同步串行持有 NLEmbedding，不跨并发域传递；无全局可变缓存。

#### 5.2 数据、许可与答案隔离

- `RetrievalCorpus.make(split: TreasureProbeOptions.Split, seed: UInt64, round: Int) throws -> RetrievalCorpus`。文档以稳定整数 ID、来源 ID、revision、有效状态、名称、正文、实体、机制、情境、可能问法组成。查询仅含不透明 caseID、当前话语、可观察意图（指定/相似/闲聊）、当前许可和版本快照。独立评分表存组别、目标 ID/来源、可接受歧义对与期望操作。建索引仅接收文档；检索不得接收家族、答案、评分组或未来问句。意图从可见文字和上下文按固定规则生成，不从标签映射。
- 初测逐列复刻附录，独立 dev-only，保留原始字符、二值 BM25、Double 向量、无阈值、按原行号破同分。12 条文档、36 正例、12 负例。负例只计非空。不得用于校准或留出。
- 正式 dev/holdout 分别构造 50 ⊂ 200 ⊂ 1000 ⊂ 5000。前 50 固定 30 目标与 20 同题干扰，扩库按独立故事因果、反转或解法组合生成，保存与 split、角色名、编号无关的规范家族键。先分离核心素材池再派生文本，不能换名、加序号或换同义词充数。禁跨集共享家族、初测家族进入 holdout、人格示例复用、索引字段抄未来问题。先写人工字段再写独立问题，核对规范化去重、家族交集和各档干扰项抽样；重述不得复用原句或原文连续二元组。
- 每库 150 问，三组单目标各 30（点名、重述、情境），另有库外 30、歧义 10、停用/过期 10、不宜引用 10。歧义对均来自 50 库；停用/过期用查询级快照各覆盖 5 个已有目标，禁止额外加库或污染其他问题。不宜引用保留本地匹配，独立许可阻断引用。每轮按固定版本的确定性 PRNG 和 seed、轮号打乱查询顺序，规模与路线共用顺序，库前缀保持相同。两轮分别重建、清空会话与缓存，严禁以重复查询扩大独立样本量。
- 排序前按授权、当前 revision、停用、过期、可见范围、冷却过滤；输出前复核，撤回或换轮立即丢弃。以 ID 去重并保留来源和版本，绝不拼接事实。区分检索候选与最终允许引用的 ID，后者最多 3 个。记录本地许可裁决，真实回答引用仍待 R10/R11。

#### 5.3 排序、校准与冻结

- `RetrievalIndex.init(documents: [RetrievalDocument], route: RetrievalRoute, embedding: (any RetrievalEmbedding)?) throws`，`mutating func upsert(_ document: RetrievalDocument) throws`，`func search(_ query: RetrievalQuery, parameters: RetrievalParameters) throws -> RetrievalDecision`。返回拒绝前有序 ID、证据分、拒绝后排序、操作（返回/空/澄清）和许可 ID。评分可看全排序，报告只列脱敏前五及目标名次。空库、无有效词元、无正分返回空。只接收有限分数，降序、同分 ID 升序。字段缺失跳过。重复旧版不覆盖新版。
- 正式 B 为名称规范化全等优先（得 1），否则正文字符二元组集合 Jaccard。统一宽度、大小写、去标点空白，按 Swift Character 切分；短于两字只允许非空名称精确匹配。C 是正文二值 BM25，按排序后的共同词元求和，IDF = ln((N+1)/(df+0.5))，k1=1.2、b=0.75，长度为去重词元数，平均为零返回空。E 在 B 上依次加入实体、机制、情境、可能问法，各步取字段最大值并单列。
- D 用简中句向量，正文单路、正文/机制/情境余弦最大值、按指定/相似/闲聊选对应视角三组，缺字段回正文。正式向量归一化 Float32，维数实测。默认加载 nil 重试一次，再按 `NLEmbedding.supportedSentenceEmbeddingRevisions(for: .simplifiedChinese)` 降序逐个显式加载。记录重试、revision、维数和缺失数。必需向量 nil、零范数、非有限、维数异常均记受阻，禁止填零充成功。B/C/E 继续跑，单列强制无向量 E 降级对照。
- F 默认完整 E + 三视角最大 D，各路正分前五取并集。RRF 为各路 1/(60+从 1 起的名次) 之和。加权对照为 w×E+(1−w)×D，未入前五的路得 0。分别做原问、固定意图扩展（指定追加“回忆”，相似追加“类似反转”，闲聊追加“日常场景”），以及分别移除机制、情境的消融，两路同时移除对应字段，记录独立路线 ID。消融保持其余参数相同。
- 校准用 dev 双轮四档，按路线与可观察意图共用参数，禁止按规模、轮号、答案分调。候选证据为词法原分（C 用 s/(1+s)）、正余弦或 F 两路入围原分最大值，RRF 只排位。证据低于 t 剔除，按原顺序保留；前两名证据绝对差 ≤g 时，显式意图澄清、闲聊返回空。澄清无引用且无拒绝后命中。网格 t=0…1 步长 0.05、g=0/0.02/0.05/0.10、w=0.25/0.50/0.75。用缓存的 dev 原始排序离线扫参。依次最小化库外误召超额、歧义澄清缺口、三组召回缺口之和，再最大化三组目标指标命中总数，同分取较高 t、较低 g、较高 w。按意图分桶时按该桶样本数同比折算门槛（最低命中向上、最高误召向下取整），空桶不参与，正式判分只看原始整组。
- 将 dev 参数、默认 E/F 对照、数据/算法/扩展规则版本、seed、向量 revision 与维度、校准输出摘要写入 TreasureRetrievalFrozen.swift 并同步结果文档。正式 E/F 比较固定完整 E 与原问 RRF，其他路线仅对照。冻结前、版本或 seed 不匹配时 holdout/local 退出 2，禁止自动重调或退回 dev。向量不匹配只阻断对应路线。留出揭晓后改参须更换受影响家族并升版，旧结果保留。禁止在测试或报告中提前展示留出答案。

#### 5.4 计量、报告与判定

- 每档每轮逐路线测构建、单条新增/更正、重建、冷加载、热查。增量在隔离副本验证与重建等价。索引字节取实际编码长度，临时合成索引仅在隔离临时目录，退出清理。冷加载为释放实例后重新读入并解码，注明 OS 缓存未清；另记首次模型加载和首查，不能在同进程宣称每路都是冷启动。固定预热一遍后按 150 问重新计时，从查询处理到许可裁决，含问句向量与融合，禁复用查询结果或跨路问句向量。排除造库、评分、写报告。记录同进程基线、加载后与热查后 resident_size 及增量，区分索引与测试进程，无法读取记 blocked。禁止用理论字节、模拟器或 CLI 推断 App 总量。
- 复用 TreasureProbeReport.nearestRank，整数微秒先取最近秩再换算 ms。单次查询预算 1 秒，超时计 1 秒和失败，未返回、异常、缺样都留在分母。按 split、平台、轮、规模、路线、分组分别记录原始/拒绝后 Recall@1、Recall@3、MRR（完整可得排名，未命中 0）、库外非空、澄清、停用命中、错误来源、许可违规、p50/p90。歧义成功须为澄清且前二确属预设合理对；来源错配指 ID 对应的来源错误，普通排名失误单独计漏召。
- 每轮每档按拒绝后点名首位 ≥29/30、重述和情境前三各 ≥24/30、库外非空 ≤1/30、歧义成功 ≥9/10、热查 p90 ≤50 ms 判定。宪章 App 常驻 <1.5 GB（不含系统模型），隔离进程超预算标风险并阻断，低于预算仍保留 App 总量待验。禁用候选、外发、违规引用、错源均硬失败。F 对同档同轮 E 的重述或情境前三须多 ≥3/30，其他组不回退、负例不变差才考虑向量；均通过优先简单路径。逐项列失败与关闭场景，不跨轮平均，不宣告生产通过。
- `RetrievalReport.result() -> ProbeExecutionResult` 输出单份 sortedKeys JSON 和换行。P3 全字段、各组分母和失败 caseID/原因、参数及版本、设备型号代号/OS/优化级别、向量状态、资源开销与排序；仅允许不透明编号和固定枚举，线上请求数 0，提示/注入/人工表达评分标不适用。fixture/dev 明示无放行资格。退出规则沿用 P3，参数或能力缺失 2，完整执行但任一实测路线门槛或协议失败 1，通过 0。混合受阻与失败时返回 2 并同时保留失败标识。fixture 仅判预制评分协议。开发期低分亦如实返回，研究失败不等于实现缺陷。

### 6. 自底向上施工步骤

以下命令在 Kit 下执行。每步先在 Tests 新文件写失败用例，记录失败原因，再补实现并跑同一命令。

1. 在 TreasureProbeRetrievalTests.swift 覆盖排名、并列、空集、负例、歧义、隐私；补 Corpus、Index 和 Pilot。运行 `swift test --filter TreasureProbeRetrievalLexical`。
2. 补 Embedding、融合与缺失降级，用固定向量替身覆盖加载次序。运行 `swift test --filter TreasureProbeRetrievalVector`。
3. 补 Calibration、Frozen、Report、Probe，先用预制观测覆盖矩阵与退出。运行 `swift test --filter TreasureProbeRetrievalReport`。
4. 改三处入口并接入专用 fixture/local。运行 `swift test --filter TreasureProbeRetrievalCLI` 和 §7 旧夹具命令。
5. 实现 DeviceTests，先验证 iOS 编译。运行 §7 dev，核查数据隔离、资源计量与各路排序，冻结并在 dev 重放参数一致性。运行 `swift test --filter TreasureProbeRetrievalFreeze`。冻结后再执行 holdout，禁止因分数低修改门槛。
6. 按 §7 真机复测，逐项回写 Spec 下四份文档。运行 `git diff --check`，核查新增文件及报告白名单，交 task-review-loop 独立复审。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 Tests/TreasureProbeRetrievalTests.swift

| 测试组 | 必须断言 |
|---|---|
| Lexical | “甲乙丙”与“乙丙丁”Jaccard=1/3，倒序输入同分 ID 2 先于 9；空库、空白、无交集全空。初测三词法路线首位/前三逐组复现 12/12、1/1、1/1；12/12、3/3、8/8；12/12、1/1、1/1，负例非空全 0。真实向量仅实测对表 |
| Lexical | 两 split 规范家族交集 0，四档严格前缀，每档组数 [30,30,30,30,10,10,10]，同 seed 同轮顺序相同；打乱答案不改变原始排名，过期/停用/撤回均不得引用，不宜场景可命中但许可 0 |
| Vector | 正交向量余弦 0，同向 1；双路首位 RRF=2/61，第六名无贡献；交换意图切换视角。默认 nil 两次、显式 revision 成功及全失败精确计加载序列，全失败 E 排名与禁向量逐项相同 |
| Report | 低于 t 返回空，等于 t 保留；差距等于 g 时指定澄清、闲聊空。排名 1、3、缺失的 MRR=4/9。最近秩 1…10 的 p90=9。各门槛等号通过，差 1 命中或多 1 微秒失败；任一轮失败不可被另一轮抵消。错源、禁用、超时和缺样注入均失败，分母保持，阻断与失败共存可见 |
| CLI | 两入口 fixture 退出 0，非法组合退出 2，注入闭包记录 lookup/系统加载均 0。stdout、stderr、错误与测试附件不得含哨兵正文、检索词、禁用线索或原始异常。旧 all 不含 R9 |
| Freeze | 固定微型网格有唯一预期解，同分遵守约定，冻结缺失或失配时 holdout 退出 2 且不调用校准器；F 多 2 拒绝、多 3 且无回退才有资格，任一组回退取消资格 |

#### 7.2 命令与真机衔接

从仓库根目录进入 Kit，逐条记录退出码。正式命令的 JSON 分别留在隔离临时目录，退出 1/2 先核对报告，不能吞错或跳过仍可运行的路线。

```bash
cd Packages/MiniMateKit
swift test --filter TreasureProbe
swift test
swift build -c release --product mm-probe
swift run mm-probe treasure --suite all --mode fixture --split dev --seed 14
swift run mm-probe treasure --suite retrieval --mode fixture --split dev --seed 14
swift run -c release mm-probe treasure --suite retrieval --mode local --split dev --seed 14
# 完成参数冻结与 dev 重放后
swift run -c release mm-probe treasure --suite retrieval --mode local --split holdout --seed 14
xcodebuild -list
xcodebuild -scheme MMProbeCore -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd ../..
git diff --check
git status --short
```

- Tests/TreasureProbeRetrievalDeviceTests.swift 仅在 iOS 非模拟器编译实测体。用单键 `getenv("MM_R9_DEVICE")` 显式启用，取值 dev 或 holdout，默认 Swift Testing 跳过且无实测资格。通过 Xcode 打开 Kit，选包含 MMConversationTests 的包 scheme，Test 动作用 Release 优化并启用测试可见性，关闭并跑及调试器，仅选 `TreasureProbeRetrievalDeviceTests`。使用已授权签名与隔离 iPhone，禁止改 App 或共享工程设置。记录实测 scheme、设备型号、系统、构建与签名阻断，不记序列号。
- 每个 split 单独启动，seed 14，调用同一 run 和冻结版本，双轮四档，另强制关闭向量重跑 E。将脱敏 JSON 作为测试附件保留并检查完整性及退出码。对照 macOS 排序差异、热查、内存、冷启动和降级。设备、签名、优化测试配置或指标采集不可用，记录已尝试步骤及具体阻断，T005c 保持未完成。向量不可用时继续真机词法和降级，D/F 单列 blocked。禁止把编译、跳过或测试宿主的内存数据当作生产验收。

### 8. 附加产出与交接

Spec/experiments/retrieval-results.md 记录每轮运行 ID、版本、冻结时间及参数、样本审计、人工字段矩阵、失败 caseID、环境限制和复现步骤。P4/Q8 写清命令、退出、冻结及设备入口，research 分开写已测、未达标、受阻与下游依赖。T012a 等待 T008 实际字段，T013 保持关闭。无真机证据时下一个未完成项为 T005c。若推翻 docs/tech-selection.md:491，先报告并纳入同步修订范围。验收收口再更新 docs/CODEBASE_MAP.md 的 MMProbeCore/测试入口与 docs/HANDOFF_LEDGER.md 的实际进度、风险和下一步。

### 9. 实施方偏差止损规则

私有命名、辅助函数拆分、注释和排版可自决。签名或契约冲突、需越出文件表、改旧测试预期、放宽隔离、引入新依赖或出现未预见的环境阻断，立即停工上报。已定义的向量缺失、设备待测和指标失败按上述规则留证并完成其余独立工作。不可换数据掩盖低分。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- 同模型 medium 隔离实施，标准档独立只读复审两轮，前后指纹一致。
- 第一轮修正预热异常丢失整路、澄清对误用过滤前排名。第二轮通过，无未决异议。
- 专测 39/39。全包首次旧时序测试失败，定向 89/89，原样重跑 1038/1038。Release CLI 与两套 fixture 通过。
- 原 MMProbeCore scheme 不存在，退出 65。改用 MiniMateKit-Package Release build-for-testing 指定测试编译通过。T005c 尚待指定隔离机。
- 文档按轮预编码并单列成本。保持原冻结值审计，dev 退出 2（三组参数漂移），holdout 退出 1。各 0/144 达标，融合仅供探索。详见 specs/014-treasure-box/experiments/retrieval-results.md。
