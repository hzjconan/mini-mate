# 011 Phase 1–2 / 歌声路线探针（R1）执行单

- **状态**：已完成并验收收口（2026-12-11）
- **Git 基线**：`main` @ `5471fc9`（起草原基线 `e00b6d4`，复审前基线 `21c494c`）
- **关键基线**：2026-12-08 起草时实跑 `swift test` 共 730 个用例（当前 `21c494c` 已含后续 005/012 新增用例，实施门禁以当前全量实测为准）；仅 `TTSNetworkProbeTests`「部分对齐超时后批次失败且不会在同一连接发送下一批 text」在全量并发首轮偶发失败，单独重跑 3/3 通过，属台账 `[003-m2-tts-halfdead-retry]` 已登记的 50 ms 真实睡眠低概率假阳性，不是本单引入；无特殊外部依赖基线
- **拍板决议摘要**：`1A`（本单仅做 Phase 1 口径项 + Phase 2 探针） / `2A`（必做 a1 / a2 / c，保留路线 b 可选探针实现，但 `seed-tts-2.0` 的真机尝试延后至 a / c 均不达标时再测） / `3A`（确认 spec 四条默认口径不变） / `4A`（采用 §5.2 的 5 首原创短歌）

> **红线声明**
> - 继承项目红线：API Key 只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具、探针输出文件或报告；开发 / Debug 期间严禁擅自读取用户配置的其他模型厂商任何信息（连厂商名称都不行）——探针需要的端点、音色 ID、资源 ID、Key **一律由用户在本机终端通过命令行参数 / 环境变量显式提供**，实施方不得去 App 配置、Keychain 或 `Assets/` 里找。
> - 严禁读取 `Assets/voice-samples/`；不引入第三方依赖；`docs/handoffs/` 历史执行单只读。
> - 本单只做探针：**不得**修改 App target、`MMConversation` 生产代码、`MMCore`，不得新增 `SongRenderer` 等生产类型（R1 未选定前禁止，见 spec / plan 硬门禁）。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/011-singing/tasks.md` 任务项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：`specs/011-singing` Phase 1 中不依赖代码的口径项（T001、T003）+ Phase 2 R1 歌声路线探针（T005–T012）。交付 `mm-probe sing`（路线 a1 / a2 / c，可选 b）与 `mm-probe sing-blind`（打乱样本 + 评分表），产出 `Assets/song-probes/` 盲听样本，由用户盲听打分后把 R1 结论写回 `research.md`。
- **选择理由**：R1 是整个唱歌功能的硬门禁与最大不确定项；探针只落在 `MMProbeCore`（macOS 命令行），不碰 App 与生产模块，风险最小、最先能让你听到“小瓜唱歌”的样子。Phase 3（选题 / 创作 / 歌本存储）与探针相互独立，建议在你盲听期间另起第二份执行单（见决策 1）。前置依赖已核验：003 Doubao TTS 驱动（含 `instructions` 与字级时间戳）、`mm-probe tts --mapping` 覆盖机制、`mock-tts` 离线驱动均在基线中。
- **摸底关键发现**：
  1. **路线 a 不需要改驱动**：`DoubaoTTSProvider` 在长连接 init 时把**neutral 映射**里的 `instructions` 写入 `voice_settings.instructions`（`DoubaoTTSProvider.swift:330-356`、`:1541-1555`），探针用 `DriverBuildContext.emotionMappingOverride` 注入“唱歌指令”的 neutral 映射、以 `.neutral` 合成整首歌词即可，和 `mm-probe tts --mapping` 是同一机制。
  2. **路线 c 可只用系统框架**：Doubao 驱动透传字级 `AudioTimeMark`（只有起点 `offsetSeconds`，无终点，`AudioChunk.swift:21-31`），逐句合成后按下一个 mark 的起点切分每个字，再用 `AVAudioEngine` 离线手动渲染 + `AVAudioUnitTimePitch` 逐字变调变速；`mock-tts` 每字一个 mark（`FakeTTSProvider.swift:95-103`），可在 macOS 单测里离线跑通并做**精确样本数断言**。
  3. **路线 b 证据不足**：豆包 2.0 `emotion: sing` 唱歌模式只有第三方实测博客，官方文档未查到；本单把它做成“用户提供凭证才运行”的最小 HTTP 探针，响应解析允许实施方首跑后在 b 路线内部按真实响应微调（见 §9）。
  4. **为 Phase 3 预警（本单不处理）**：`BailianTextLLMProvider` 把记忆抽取的 JSON Schema 写死在请求体里（`BailianTextLLMProvider.swift:190-244`），歌曲创作无法直接复用 `completeJSON`；Phase 3 执行单需要先给 `TextLLMProvider` 增加“可指定 response format”的 additive 能力，且保持记忆抽取请求字节不变（`MemoryTextProbeTests.swift:957-963` 有冻结断言）。

### 2. 待用户拍板的决策清单

1. **本单范围**
   - **1A（推荐）**：本单只做 Phase 1 口径项 + Phase 2 探针；你盲听期间我起草 Phase 3（选题 / 创作 / 歌本存储，含上面第 4 点的 `TextLLMProvider` 扩展）第二份执行单。探针是纯命令行改动、可快速验收；Phase 3 改动面大（约 10 个新类型 + 1 处公共协议扩展），分开审更清楚。
   - **1B**：本单合并 Phase 3。*差量：§4 / §5 / §6 / §7 需增加 T013–T026 全部内容（含 `TextLLMProvider` 协议扩展与冻结字节回归），本单体量约翻三倍，需重新起草下篇。*
2. **探针覆盖哪些路线**
   - **2A（推荐）**：必做 a1（童谣唱法指令）、a2（轻声哼唱指令）、c（本地逐字变调）——三者都用小瓜当前音色、零新增厂商；b（豆包 2.0 唱歌模式）实现为“提供 `--endpoint` / `--speaker` / Key 才运行”的可选路线；e（外部音乐生成，如 Fun-Music）不实现（邀测、需新厂商账号、音色必然不是小瓜，只能当对照组）。
   - **2B**：在 2A 基础上再实现 e 作为“专业歌声”对照组。*差量：§4.1 新增 e 路线文件与 Complexity 说明，§5 新增 e 的请求 / 解析契约，§7 新增 e 的 fake transport 用例；需要你先开通邀测并提供凭证。*
   - **2C**：只做 a1 / a2 / c，连 b 也不写。*差量：删除 §5.5 与 §7 中 b 相关用例、§4.1 中 `DoubaoSingModeProbe.swift`。*
3. **spec 默认口径（tasks T001）**
   - **3A（推荐）**：确认 spec 顶部四条高风险默认口径不变：`<cmd:sing>` 由对话大脑语义触发不做端侧拦截；创作复用记忆模型配置、未配置即关闭唱歌；被打断的歌也进歌本；演唱用普通打断规则。（你已审阅并让我提交 spec，若无异议选此项。）
   - **3B**：修改其中某条。*差量：不影响本单代码；需在 Phase 3 执行单前先修订 spec / plan / contracts / tasks。*
4. **盲听用的固定歌词集**
   - **4A（推荐）**：用 §5.2 我写的 5 首原创短歌（加油 / 哄睡 / 安慰 / 生日 / 日常，每首 4 句、每句 ≤ 10 字）。
   - **4B**：你提供或修改歌词。*差量：只替换 §5.2 的 `SingProbeLyrics.default` 常量与对应测试中的句数 / 字数期望。*

> tasks T004（`SongNotice` 文案、唱歌说明、温和主题池）属于 Phase 3 代码内容，按 1A 放到第二份执行单里一并拍板。

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ProbeCommand` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift:144-152` | 新增 `.sing(SingProbeOptions)`、`.singBlind(SingBlindOptions)` 两个 case |
| `ProbeArguments.usageText` | 同文件 `:154-171` | 追加两条用法与 `MM_SING_KEY` 默认环境变量说明 |
| `ProbeArguments.parse` | 同文件 `:173-201` | `switch first` 增加 `"sing"` / `"sing-blind"` 分派 |
| `parseTTS`（参考范式） | 同文件 `:360-450` 附近 | 逐 token while 循环、`nextValue(for:in:index:)`、`missingRequiredOption` / `conflictingOptions` / `invalidValue` / `unknownOption` 报错范式，新解析器照抄 |
| `ProbeArgumentError` | 同文件 `:5-32` | 只复用既有 case，不新增 |
| `ProbeRunner` init | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift:35-52` | internal init `init(registry:clock:memoryTextTransport:)`；新增尾参 `singHTTPTransport: (any HTTPDataTransport)? = nil`；既有调用 `ProbeRunner(memoryTextTransport:)`（`MemoryTextProbeTests.swift:2138`）与 `ProbeRunner(registry:)`（`ProviderInfrastructureTests.swift:461`）必须原样编译 |
| `ProbeRunner.run` switch | 同文件 `:65-82` | 唯一 `switch command`，新增两个 case 分派 |
| `runTTS`（参考范式） | 同文件 `:243-355` | descriptor 角色校验、`resolveCredentials`、`ProviderProfile(...).validatedAndNormalized()`、`DriverBuildContext(clock:emotionMappingOverride:)`、`registry.makeTTSProvider`、`WAVCodec.writeWAV`、`SecretRedactor.sanitizedErrorMessage` 全部照此复用 |
| `resolveCredentials` | 同文件 `:477-503` | 返回 `(ProviderCredentials?, secrets)`；secrets 用于脱敏 |
| `ProbeReport.renderTTSReport` / `nearestRankPercentile` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift:145-171` | 新增 `renderSingReport` 照此格式；p50 复用 `nearestRankPercentile` |
| `TTSEmotionMapping` / `EmotionParameterSet` / `JSONScalar` | `Packages/MiniMateKit/Sources/MMConversation/TTS/EmotionMapping.swift:5-140` | `TTSEmotionMapping(driverID:map:)`（`:99`）构造路线 a 的覆盖映射；`EmotionParameterSet(["instructions": .string(...)])` |
| Doubao neutral instructions 生效点 | `Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift:330-356`（init 帧 `voice_settings.instructions`）、`:1541-1555`（逐句只用 inline 控制，init 级控制取 neutral） | 路线 a 必须用 `.neutral` 合成，否则指令不生效 |
| Doubao 映射覆盖读取 | 同文件 `:726` | `context.emotionMappingOverride ?? bundled` |
| Doubao 字级时间戳 | 同文件 `:579-612`、`:1215-1285` | marks 只有起点；跨块按 `offsetSeconds < chunkEndSeconds` 挂载；探针按“每次合成一句”取 marks，offset 视为该句内相对时间 |
| `AudioTimeMark` / `AudioChunk` | `Packages/MiniMateKit/Sources/MMAudio/AudioChunk.swift:21-95` | `AudioChunk(samples:sampleRate:)`、`.duration` |
| `WAVCodec.writeWAV` / `encodeWAV` / `decodePCM16MonoWAV` | `Packages/MiniMateKit/Sources/MMAudio/WAVCodec.swift:42, 80, 109` | 输出与测试解码复用 |
| `MockTTSDriver` / `FakeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/Registry/BuiltInMockDrivers.swift:46-75`；`TTS/FakeTTSProvider.swift:80-103` | `mock-tts`：100 ms/字、每字一个 mark（含标点字符），无需 Key；离线测试用 |
| `HTTPDataTransport` / `HTTPDataResponse` / `URLSessionHTTPDataTransport` | `Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPDataTransport.swift:3-60` | 路线 b 请求发送；测试注入 fake |
| `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift` | 所有错误输出必须经 `sanitizedErrorMessage(_:secrets:)` |
| 探针测试先例 | `Packages/MiniMateKit/Tests/MMConversationTests/ProviderInfrastructureTests.swift:438-500` | `ProbeArguments.parse` 断言与 `ProbeRunner(registry: .makeDefault())` 离线端到端范式（临时目录 + `defer` 清理） |
| 测试 target 依赖 | `Packages/MiniMateKit/Package.swift:53-56` | `MMConversationTests` 已依赖 `MMProbeCore`；新测试文件放这里，无需改 Package.swift |
| `.gitignore` | 仓库根 `.gitignore`（末尾为 `Assets/voice-samples/`） | 追加 `Assets/song-probes/` |

#### 3.2 环境与第三方依赖实测陷阱
- **全量并发假阳性**：`TTSNetworkProbeTests` 一条 50 ms 真实睡眠用例在全量首轮可能偶发失败（起草时复现 1 次，单独重跑 3/3 通过）→ 门禁若只该用例失败，**必须单独重跑该 suite 3 次全过**后视为通过，并在汇报中如实记录；其他任何失败都不得以此为由放行。
- **Swift 6.4 `Clock` 命名冲突**：引用时钟协议必须写 `any MMCore.Clock`（台账已登记）。
- **沙盒内 `swift test`**：沙盒环境需 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（台账已登记）；常规本机终端直接 `swift test`。
- **`AVAudioEngine` 离线手动渲染**：在 `swift test`（macOS，无音频设备依赖）中应可用，但起草时**未实测**。若单测环境下 `enableManualRenderingMode(.offline, ...)` 或 `renderOffline` 报错，按 §9 第 5 条停工上报，不得改成实时播放或跳过测试。
- **`AVAudioUnitTimePitch` 量程**：`pitch` 单位 cents，范围 −2400…2400；`rate` 范围 1/32…32。本单在调用前自行夹紧（§5.4），不依赖系统静默截断。
- **整体探针不进 App**：`MMProbeCore` 只被 `MMProbeCLI` 与测试依赖（`Package.swift:39-46`），新增代码天然不进 App target；严禁把任何探针类型移到 `MMConversation`。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `.gitignore` | 修改 | 末尾追加 `# 011 R1 singing probe samples (never commit)` 与 `Assets/song-probes/` 两行 |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | 修改 | 新增 `SingProbeRoute`、`SingProbeOptions`、`SingBlindOptions`、两个 `ProbeCommand` case、`parseSing` / `parseSingBlind`、用法文本 |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeRunner.swift` | 修改 | internal init 尾参 `singHTTPTransport`；`run` 分派；`runSing` / `runSingBlind` 编排（凭证、provider 构造、逐首生成、写文件、报告、退出码） |
| `Packages/MiniMateKit/Sources/MMProbeCore/ProbeReport.swift` | 修改 | 新增 `SingSampleResult` 与 `renderSingReport(results:failures:)` |
| `Packages/MiniMateKit/Sources/MMProbeCore/SingProbe.swift` | 新增 | `SingProbeLyrics.default`、`SplitMix64`、`CJKText`、路线 a 指令与映射 / 文本拼接、`MelodySketcher`、`LocalPitchSinger`（切分 + 离线渲染）、`SingBlindShuffler` |
| `Packages/MiniMateKit/Sources/MMProbeCore/DoubaoSingModeProbe.swift` | 新增 | 路线 b 的请求构造与分块响应解析（纯函数）+ 发送（真机尝试延后，仅在 a / c 均不达标时再测） |
| `Packages/MiniMateKit/Tests/MMConversationTests/SingProbeTests.swift` | 新增 | §7 全部用例 |
| `specs/011-singing/research.md` | 修改（仅 T012 收尾时） | 只填写 R1 行状态与“实测结果”表；不改其他章节 |

#### 4.2 明确不做清单（Non-Goals）
- 严禁修改：`App/` 任何文件；`MMConversation` / `MMCore` / `MMAudio` / `MMMemory` 生产代码（含 `DoubaoTTSProvider`、`TTSEmotionMapping`、`BailianTextLLMProvider`）；`AssistantCommand`；`Package.swift`。
- 不实现 `SongRenderer`、`SongDraft`、`SongBookStore` 等任何生产类型；不做 Phase 3 的 `TextLLMProvider` response format 扩展（只在 §1 预警）。
- 不实现路线 d（豆包实时 O2.0）与 e（决策 2B 除外）。
- tasks T002（把 011 指令 / 引擎契约合并进 003 contracts）推迟到 Phase 3 执行单，与 `AssistantCommand` 代码同批落地，避免契约先于代码。
- 不修改 `spec.md` / `plan.md` / `contracts/` / `tasks.md`；不勾选任务项。
- 不提交 `Assets/song-probes/` 下任何文件。

### 5. 精确接口与行为契约

#### 5.1 CLI 用法（追加到 `usageText`）

```text
  mm-probe sing --route <a|b|c> --out <dir> [--songs <1,2,3,4,5>]
                [--driver <tts-id>] [--voice <id>] [--endpoint <url>] [--model <id>]
                [--key-env <VAR>] [--secondary-env <VAR>]
                [--variant <a1|a2|all>]            # route a only, default all
                [--bpm <40-200>] [--seed <uint64>] # route c (bpm/seed) and route b (bpm only)
                [--speaker <id>] [--resource-id <id>] [--sing-mode <auto>]   # route b only
  mm-probe sing-blind --in <dir> --out <dir> [--seed <uint64>]
```

默认环境变量说明追加一行：`Sing route b:                           MM_SING_KEY`

#### 5.2 类型与常量（`SingProbe.swift` / `ProbeArguments.swift`）

```swift
public enum SingProbeRoute: String, Sendable, Equatable, CaseIterable { case a, b, c }
public enum SingProbeVariant: String, Sendable, Equatable, CaseIterable { case a1, a2 }

public struct SingProbeOptions: Sendable, Equatable {
    public let route: SingProbeRoute
    public let outputDir: String
    public let songIndices: [Int]          // 1-based，升序去重；默认 [1,2,3,4,5]
    public let driverID: String?           // route a / c 必填
    public let voice: String?
    public let endpoint: String?           // route a / c：TTS 服务基址（可选，交给驱动校验）；route b：必填 https URL
    public let model: String?
    public let keyEnv: String              // route a / c 默认 "MM_TTS_KEY"；route b 默认 "MM_SING_KEY"
    public let secondaryEnv: String?       // route a / c 默认 "MM_TTS_SECONDARY_SECRET"；route b 默认 nil
    public let variants: [SingProbeVariant] // route a：默认 [.a1, .a2]；其他路线为 []
    public let bpm: Int                    // 默认 96
    public let seed: UInt64                // 默认 11
    public let speaker: String?            // route b 必填
    public let resourceID: String          // 默认 "seed-tts-2.0"
    public let singMode: String            // 默认 "auto"；本单只接受 "auto"
}

public struct SingBlindOptions: Sendable, Equatable {
    public let inputDir: String
    public let outputDir: String
    public let seed: UInt64                // 默认 2026
}

public enum SingProbeLyrics {
    /// 原创歌词，单源维护；每首 4 句、每句 ≤ 10 个汉字、不含标点。
    public static let `default`: [[String]] = [
        ["明天的球场亮晶晶", "你的发球练了好久", "深呼吸再用力一挥", "小瓜在这里为你加油"],
        ["月亮挂在窗户边", "星星眨着小眼睛", "今天辛苦啦闭上眼", "我陪你慢慢睡着"],
        ["不开心也没关系", "先把难过放一放", "我会一直在这里", "陪你等太阳出来"],
        ["今天是特别的日子", "蛋糕上点满小蜡烛", "许一个大大的愿望", "祝你天天都快乐"],
        ["窗边的阳光暖洋洋", "我们一起发发呆", "你说一句我笑一下", "这样的午后真好"],
    ]
}
```

#### 5.3 参数解析规则（`parseSing` / `parseSingBlind`）

- `--route` 必填，非 `a|b|c` → `invalidValue(option: "--route", value:, reason: "expected one of a, b, c")`；缺失 → `missingRequiredOption("--route")`。
- `--out` 必填 → `missingRequiredOption("--out")`。
- `--songs`：逗号分隔整数，每个 ∈ 1...`SingProbeLyrics.default.count`，否则 `invalidValue(option: "--songs", ..., reason: "expected comma-separated song numbers in 1...5")`；结果升序去重。
- route a / c：`--driver` 必填 → `missingRequiredOption("--driver")`。
- route b：`--endpoint` 必填且 scheme 为 `https` → 缺失 `missingRequiredOption("--endpoint")`，非 https `invalidValue(option: "--endpoint", ..., reason: "route b requires an https URL")`；`--speaker` 必填 → `missingRequiredOption("--speaker")`。
- 路线不适用的参数 → `conflictingOptions`，文案固定：
  - `--variant` 非 route a：`"--variant is only valid with --route a."`
  - `--seed` 非 route c：`"--seed is only valid with --route c."`
  - `--bpm` 为 route a：`"--bpm is only valid with --route b or c."`
  - `--speaker` / `--resource-id` / `--sing-mode` 非 route b：`"<option> is only valid with --route b."`
  - `--driver` / `--voice` / `--model` / `--secondary-env` 为 route b：`"<option> is not valid with --route b."`
- `--variant`：`a1` / `a2` / `all`，其他 → `invalidValue(option: "--variant", ..., reason: "expected a1, a2 or all")`。
- `--bpm`：整数 40...200，否则 `invalidValue(option: "--bpm", ..., reason: "expected an integer in 40...200")`。
- `--seed`：`UInt64(raw)` 失败 → `invalidValue(option: "--seed", ..., reason: "expected an unsigned 64-bit integer")`。
- `--sing-mode`：只接受 `auto`，否则 `invalidValue(option: "--sing-mode", ..., reason: "only auto is supported by this probe")`。
- `--help` / `-h` 作为 token 出现在选项位置时返回 `.help`（与 `parseTTS` 一致；作为选项值时不视为 help）。
- 未知 token → `unknownOption(token)`。
- `sing-blind`：`--in`、`--out` 必填（`missingRequiredOption`），`--seed` 同上解析；其他 token → `unknownOption`。

#### 5.4 路线实现契约（`SingProbe.swift`）

**共通**

```swift
enum CJKText {
    /// U+4E00...U+9FFF 或 U+3400...U+4DBF 视为汉字。
    static func isCJK(_ character: Character) -> Bool
    static func cjkCharacters(_ text: String) -> [Character]
}

struct SplitMix64: RandomNumberGenerator {
    init(seed: UInt64)
    mutating func next() -> UInt64   // 标准 SplitMix64：state &+= 0x9E3779B97F4A7C15; z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9; z = (z ^ (z >> 27)) &* 0x94D049BB133111EB; return z ^ (z >> 31)
}
```

**路线 a（`SingRouteA`）**

```swift
enum SingRouteA {
    static func instruction(for variant: SingProbeVariant) -> String
    static func mapping(driverID: String, variant: SingProbeVariant) -> TTSEmotionMapping
    static func text(for lyrics: [String]) -> String   // lyrics.joined(separator: "，") + "。"
}
```

- `instruction(.a1)` = `请把这段歌词当成一首轻快的儿歌唱出来：有清楚的旋律起伏、拖长的尾音和稳定的节奏，像在唱歌而不是朗读。`
- `instruction(.a2)` = `请用轻声哼唱的方式把这段歌词唱出来：温柔、慢一点，每句结尾自然拖长，带一点旋律感，不要像说话。`
- `mapping` = `TTSEmotionMapping(driverID: driverID, map: [.neutral: EmotionParameterSet(["instructions": .string(instruction(for: variant))])])`。
- 每个 variant **新建一个 provider**（`DriverBuildContext(clock: clock, emotionMappingOverride: mapping)`），对每首歌调用 `provider.synthesize(text(for:), emotion: .neutral)` 收集全部块；耗时 = 首次调用前到流结束的 `clock` 差值（ms）。
- 收集到的样本为空 → 该首失败（错误文案 `"route a produced empty audio"`）。

**旋律草图（`MelodySketcher`）**

```swift
struct MelodyNote: Sendable, Equatable { let syllable: Character; let midiPitch: Int; let beats: Double }
struct MelodySketch: Sendable, Equatable { let bpm: Int; let lines: [[MelodyNote]] }

enum MelodySketcher {
    static let scale: [Int] = [60, 62, 64, 67, 69, 72, 74, 76]   // C 大调五声音阶，两个八度片段
    static func sketch(lyrics: [String], bpm: Int, seed: UInt64) -> MelodySketch
}
```

算法（确定性，全部用同一个 `SplitMix64(seed:)` 顺序取数）：
1. 对每句取 `CJKText.cjkCharacters(line)`；为空则该句 notes 为空数组。
2. 每句开始：`index = 2 + Int(rng.next() % 4)`（2...5）。
3. 逐字：若为本句最后一个字 → `index = index >= 3 ? 5 : 0`，`beats = 2.0`；否则 `beats = 1.0`，输出 `scale[index]` 后取 `step = [-2, -1, -1, 0, 1, 1, 2][Int(rng.next() % 7)]`，`index = min(7, max(0, index + step))`。最后一个字输出 `scale[index]`（即 60 或 72）。
4. 单字句：该字即最后一个字。

**路线 c（`LocalPitchSinger`）**

```swift
struct CharSegment: Sendable, Equatable { let start: TimeInterval; let end: TimeInterval }

enum LocalPitchSinger {
    static let sampleRate = 24_000
    static let fadeSeconds = 0.008

    /// marks：该句一次合成的全部 mark（按 offset 升序、只保留 text 含汉字的 mark）。
    /// 每个 mark 覆盖 [offset_i, offset_{i+1})，最后一个到 totalDuration；含 k 个汉字的 mark 等分为 k 段。
    /// 若最终段数 != charCount，回退为把 [0, totalDuration) 等分为 charCount 段。
    static func segments(marks: [AudioTimeMark], totalDuration: TimeInterval, charCount: Int) -> [CharSegment]

    /// 每个音符输出帧数 = Int((beats * 60 / bpm * 24000).rounded())；每句末尾追加 Int((60 / bpm * 24000).rounded()) 帧静音。
    static func expectedFrameCount(sketch: MelodySketch) -> Int

    /// 逐句：source[i] 为第 i 句一次合成的 24 kHz 音频与 marks；输出整首 24 kHz mono Int16。
    static func render(lines: [(audio: AudioChunk, marks: [AudioTimeMark])], sketch: MelodySketch) throws -> AudioChunk
}
```

`render` 精确规则：
- `referenceMidi` = 整首所有音符 `midiPitch` 排序后取下中位数（`sorted[(n - 1) / 2]`）。
- 每个字：源片段 = `audio.samples[Int(start*24000) ..< Int(end*24000)]`（夹紧到有效范围；为空则该字输出全静音帧）；`cents = Float(min(1200, max(-1200, (midiPitch - referenceMidi) * 100)))`；`rate = Float(min(8, max(0.125, segmentDuration / targetDuration)))`。
- 渲染：每个片段用一套 `AVAudioEngine` + `AVAudioPlayerNode` + `AVAudioUnitTimePitch`（player → timePitch → mainMixer），格式 `AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)`；`enableManualRenderingMode(.offline, format:, maximumFrameCount: 4096)`；`start()`；`scheduleBuffer` 后 `play()`；循环 `renderOffline` 直到收集帧数 ≥ 目标帧数或连续 64 次无新帧；结束 `stop()`。
- 输出严格截断 / 零填充到目标帧数；首尾各 `fadeSeconds` 线性淡入淡出；Float → Int16 按 `max(-1, min(1, x)) * 32767` 四舍五入。
- 句尾追加 1 拍静音；整首帧数 MUST 等于 `expectedFrameCount(sketch:)`。
- 任一句 `audio.sampleRate != 24000` → 抛 `SingProbeError.unsupportedSampleRate(Int)`；`renderOffline` 返回 `.error` 或抛错 → 抛 `SingProbeError.renderFailed(String)`。

`runSing` 中路线 c 的取音：使用**不带覆盖映射**的 provider（`DriverBuildContext(clock: clock)`），逐句 `synthesize(line, emotion: .neutral)`（line 为 `SingProbeLyrics` 原句，不含标点），合并该句全部块的样本与 marks（marks 已是句内相对 offset，直接拼接，不再平移）。

```swift
enum SingProbeError: Error, Sendable, Equatable {
    case emptyAudio(String)            // 关联值：路线描述，如 "route a"
    case unsupportedSampleRate(Int)
    case renderFailed(String)
    case httpStatus(Int)
    case serviceError(code: Int, message: String)
    case invalidResponse
}
```

**盲听打乱（`SingBlindShuffler`）**

```swift
enum SingBlindShuffler {
    /// 输入为文件名（不含目录）；先按字典序排序，再用 SplitMix64(seed:) 做 Fisher–Yates：
    /// for i in stride(from: n - 1, to: 0, by: -1) { j = Int(rng.next() % UInt64(i + 1)); swapAt(i, j) }
    static func shuffled(_ names: [String], seed: UInt64) -> [String]
    static func sampleName(_ index: Int) -> String   // 1-based，两位补零："sample-01.wav"
}
```

#### 5.5 路线 b（`DoubaoSingModeProbe.swift`）

```swift
enum DoubaoSingModeProbe {
    static func makeRequest(endpoint: URL, apiKey: String, resourceID: String, speaker: String,
                            text: String, bpm: Int, singMode: String, requestID: UUID) throws -> URLRequest
    static func parseChunkedBody(_ body: Data) throws -> [Int16]
}
```

- `makeRequest`：`POST`；headers `X-Api-Key: <apiKey>`、`X-Api-Resource-Id: <resourceID>`、`X-Api-Request-Id: <requestID.uuidString>`、`Content-Type: application/json`；`timeoutInterval = 60`。body（`JSONSerialization` + `.sortedKeys`）：

```json
{
  "user": { "uid": "minimate-probe" },
  "req_params": {
    "text": "<歌词，同路线 a 的 text(for:)>",
    "speaker": "<speaker>",
    "audio_params": { "format": "pcm", "sample_rate": 24000, "emotion": "sing", "enable_emotion": true },
    "additions": "{\"bpm\":96,\"sing_mode\":\"auto\"}"
  }
}
```

  `additions` 为 `JSONSerialization` + `.sortedKeys` 序列化后的字符串；`apiKey` trim 后为空 → 抛 `SingProbeError.invalidResponse` 之前先由 runner 的凭证检查拦截（见下）。
- `parseChunkedBody`：按 `\n` 分行，trim 后跳过空行；行首若为 `data:` 去掉前缀再 trim；每行必须是 JSON 对象，否则 `invalidResponse`；`code` 取整数（缺省 0）：`0` → 若 `data` 为非空字符串则 base64 解码追加（解码失败 → `invalidResponse`）；`20000000` → 停止解析；其他 → `serviceError(code:, message: <message 字段或 "">)`。全部结束后字节为空 → `emptyAudio("route b")`；奇数字节丢弃最后 1 字节；按小端转 `[Int16]`。
- 发送：runner 用 `singHTTPTransport ?? URLSessionHTTPDataTransport()`；`statusCode != 200` → `httpStatus(code)`（不回显 body）。
- 凭证：`environment[keyEnv]` trim 后为空 → stderr `Missing required credential environment variable '<VAR>' for route b.`，退出码 2。
- 路线 b 输出采样率固定按 24000 写 WAV。

#### 5.6 Runner 编排与输出契约（`runSing` / `runSingBlind`）

- route a / c：`registry.descriptor(id:)` 必须存在且 `role == .emotionalTTS`，否则 stderr `Unknown TTS driver '<id>'. Run \`mm-probe list-drivers --role tts\`.`，退出码 2；凭证经 `resolveCredentials`；profile 照 `runTTS` 构造（`name: "probe-sing-\(driverID)"`）；配置错误 → stderr `Invalid probe configuration: <error>`，退出码 2；provider 构造失败 → 退出码 1，脱敏 stderr。
- 输出目录 `createDirectory(withIntermediateDirectories: true)`；文件名：route a `route-<a1|a2>-song<n>.wav`，route c `route-c-song<n>.wav`，route b `route-b-song<n>.wav`。
- 逐首（route a 先按 variant 外层、歌曲内层）顺序执行；单首失败记录 `(sampleName, sanitizedMessage)` 并继续；全部结束后：无失败 → 退出码 0；有失败 → 退出码 1，stderr 每行 `<sample>: <sanitized message>`；stdout 始终输出报告（成功部分）。
- `renderSingReport(results:failures:)`：

```text
### Sing Probe

| Sample | Song | Duration (s) | Gen (ms) | Output |
| :--- | ---: | ---: | ---: | :--- |
| `route-a1` | 1 | 6.42 | 1830.5 | `<path>` |
...

- **route-a1 gen p50**: 1830.5 ms
- **Failures**: 0
```

  每个 sample 前缀（`route-a1` / `route-a2` / `route-b` / `route-c`）各输出一行 p50（`nearestRankPercentile(..., percentile: 0.50)`，无样本写 `N/A`）。
- 报告、stderr、文件名、文件内容中 MUST NOT 出现 Key 或 secondary secret（全部错误文本经 `SecretRedactor.sanitizedErrorMessage(error, secrets:)`）。
- `runSingBlind`：输入目录中匹配 `^route-[a-z0-9]+-song[0-9]+\.wav$` 的文件；为空 → stderr `No route-*.wav samples found in <dir>.`，退出码 2；输出目录已存在且非空 → stderr `Output directory must be empty: <dir>.`，退出码 2；按 `SingBlindShuffler` 复制为 `sample-01.wav`…；在**输入目录**写 `blind-key.csv`（表头 `sample,source`，每行 `sample-01.wav,route-c-song3.wav`）；在**输出目录**写 `score-sheet.csv`（表头 `sample,singing_1to5,sounds_like_xiaogua_1to5,intelligible_1to5`，每行只填 sample 名）；stdout 输出 `Copied <n> samples to <out>. Key written to <in>/blind-key.csv (do not open before scoring).`，退出码 0。

### 6. 原子化施工步骤（自底向上）

- **Step 0：`.gitignore`**
  - 改动文件：`.gitignore`
  - 改动要点：追加 §4.1 两行。
  - 最小验证命令：`git check-ignore -v Assets/song-probes/x.wav`（应输出命中规则）
- **Step 1：纯逻辑测试先行（失败）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/SingProbeTests.swift`
  - 改动要点：先写 §7 中“纯逻辑 / 解析”类用例（CJKText、SplitMix64、MelodySketcher、segments、expectedFrameCount、SingBlindShuffler、SingRouteA、DoubaoSingModeProbe、ProbeArguments），确认编译失败或断言失败。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SingProbe`（预期失败）
- **Step 2：`SingProbe.swift` 纯逻辑实现**
  - 改动文件：`Sources/MMProbeCore/SingProbe.swift`
  - 改动要点：§5.2 / §5.4 中除 `LocalPitchSinger.render` 外的全部类型与函数。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SingProbe`（纯逻辑用例通过）
- **Step 3：路线 b 纯函数**
  - 改动文件：`Sources/MMProbeCore/DoubaoSingModeProbe.swift`
  - 改动要点：§5.5 `makeRequest` / `parseChunkedBody`。
  - 最小验证命令：同上
- **Step 4：参数解析**
  - 改动文件：`Sources/MMProbeCore/ProbeArguments.swift`
  - 改动要点：§5.1 / §5.3。
  - 最小验证命令：同上（解析用例通过）
- **Step 5：`LocalPitchSinger.render` 离线渲染**
  - 改动文件：`Sources/MMProbeCore/SingProbe.swift`
  - 改动要点：§5.4 渲染规则；先写“帧数精确等于 expectedFrameCount”与“空片段输出静音”用例再实现。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SingProbe`
- **Step 6：Runner 与报告**
  - 改动文件：`Sources/MMProbeCore/ProbeRunner.swift`、`Sources/MMProbeCore/ProbeReport.swift`
  - 改动要点：§5.6；init 尾参；`run` 分派。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter SingProbe && swift test --filter ProviderInfrastructure && swift test --filter MemoryTextProbe`
- **Step 7：全量门禁**
  - 最小验证命令：见 §7.2。
- **Step 8：真机样本生成与盲听（用户参与，T007 / T010 / T011 / T012）**
  - 用户在本机终端自行设置环境变量后运行（实施方只给命令模板，不代填任何值）：

```bash
cd Packages/MiniMateKit
swift run mm-probe sing --route a --driver <小瓜当前 TTS 驱动 ID> --voice <小瓜当前音色 ID> --endpoint <TTS 服务基址> --out ../../Assets/song-probes/raw
swift run mm-probe sing --route c --driver <同上> --voice <同上> --endpoint <同上> --out ../../Assets/song-probes/raw
# 可选（决策 2A，用户提供凭证时）：
swift run mm-probe sing --route b --endpoint <https 唱歌接口> --speaker <支持唱歌的 2.0 音色> --out ../../Assets/song-probes/raw
swift run mm-probe sing-blind --in ../../Assets/song-probes/raw --out ../../Assets/song-probes/blind
```

  - 用户只打开 `blind/` 试听并填写 `score-sheet.csv`，填完后再由实施方对照 `raw/blind-key.csv` 汇总。
  - 汇总写入 `specs/011-singing/research.md`：R1 行状态改为“已测（选定路线 x）”或“已测（无路线达标）”；“实测结果”表新增 R1 行：每路线三项均分、样本数、gen p50、选择结论；异音色路线若被采用，写明用户拍板原话与日期；用户未提供的原始分数不补写。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（`Tests/MMConversationTests/SingProbeTests.swift`，`@Suite("011 R1 歌声路线探针")`）

| 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- |
| 正例 | `SingProbeLyrics.default` 规格 | 5 首；每首 4 句；每句 `CJKText.cjkCharacters` 数 1...10 且等于句子字符数（不含标点） |
| 正例 | `CJKText` | `isCJK("小")` true；`isCJK("a")`、`isCJK("，")`、`isCJK("1")` false；`cjkCharacters("小瓜，hi!")` == `["小","瓜"]` |
| 正例 | `SplitMix64` 确定性 | `SplitMix64(seed: 0)` 前 3 个输出等于 `0xE220A8397B1DCDAF, 0x6E789E6AA1B965F4, 0x06C45D188009454F`（标准参考值） |
| 正例 | `MelodySketcher` 确定性 | 同 seed 两次 `sketch` 完全相等；seed 11 与 seed 12 对默认第 1 首结果不相等 |
| 正例 | `MelodySketcher` 结构 | 每句音符数 == 该句汉字数；`syllable` 逐字对应；全部 `midiPitch ∈ scale`；每句最后一个音 `∈ {60, 72}` 且 `beats == 2`；其余 `beats == 1`；`bpm` 原样透传 |
| 边界 | `MelodySketcher` 空句 / 单字句 / 纯标点句 | 空句与纯标点句 → 空数组；单字句 → 1 个音、`∈ {60,72}`、`beats == 2` |
| 正例 | `LocalPitchSinger.segments` 每字一 mark | marks offset `[0, 0.1, 0.2]`、total 0.3、charCount 3 → `[(0,0.1),(0.1,0.2),(0.2,0.3)]`（容差 1e-9） |
| 边界 | `segments` 多字 mark 等分 | 单 mark `"小瓜"` offset 0、total 0.4、charCount 2 → `[(0,0.2),(0.2,0.4)]` |
| 边界 | `segments` 段数不符回退 | 2 个 mark 但 charCount 3、total 0.9 → 等分 `[(0,0.3),(0.3,0.6),(0.6,0.9)]`；marks 为空同样回退 |
| 边界 | `segments` 过滤无汉字 mark | marks `["小","，","瓜"]` → 只按 2 个汉字 mark 切分 |
| 正例 | `expectedFrameCount` | bpm 96、两句各 2 字 → `(15000 + 30000 + 15000) × 2 == 120000` |
| 正例 | `LocalPitchSinger.render` 帧数精确 | 用合成 24 kHz 正弦源（每句 2 字、每字 0.2 s）+ bpm 96 → 输出 `samples.count == expectedFrameCount`、`sampleRate == 24000`；句尾 15000 帧全为 0 |
| 边界 | `render` 空片段 | 某字源片段为空（start == end）→ 该字目标帧全为 0，总帧数仍精确 |
| 异常反例 | `render` 非 24 kHz | 16 kHz 源 → 抛 `SingProbeError.unsupportedSampleRate(16000)` |
| 正例 | `SingRouteA` | `instruction(.a1)` / `(.a2)` 逐字等于 §5.4；`mapping(...).params(for: .neutral).string("instructions") == instruction(...)`；`text(for: ["一","二"]) == "一，二。"` |
| 正例 | `SingBlindShuffler` | 同 seed 结果相同；结果是输入的排列（集合相等、长度相等）；输入顺序打乱不影响结果（先排序）；`sampleName(1) == "sample-01.wav"`、`sampleName(12) == "sample-12.wav"` |
| 正例 | `DoubaoSingModeProbe.makeRequest` | method POST；三个 `X-Api-*` header 精确；body 解析后 `req_params.audio_params.emotion == "sing"`、`enable_emotion == true`、`sample_rate == 24000`、`additions == "{\"bpm\":96,\"sing_mode\":\"auto\"}"`；`timeoutInterval == 60` |
| 正例 | `parseChunkedBody` | 两行 `{"code":0,"data":"<base64 of [1,2,3,4] bytes>"}` + `{"code":20000000}` → `[Int16]` 精确等于小端解码；`data:` 前缀行同样解析 |
| 异常反例 | `parseChunkedBody` | `code: 45000001` → `serviceError(code: 45000001, message: …)`；非 JSON 行 → `invalidResponse`；无音频 → `emptyAudio("route b")`；非法 base64 → `invalidResponse`；奇数字节丢弃末字节 |
| 正例 | 解析 `sing` 默认值 | `sing --route c --driver mock-tts --out /tmp/x` → `songIndices [1,2,3,4,5]`、`bpm 96`、`seed 11`、`keyEnv "MM_TTS_KEY"`、`variants []`；route a 默认 `variants [.a1,.a2]`；route b 默认 `keyEnv "MM_SING_KEY"`、`secondaryEnv nil`、`resourceID "seed-tts-2.0"` |
| 异常反例 | 解析报错 | 缺 `--route` / `--out` / route a 缺 `--driver` / route b 缺 `--endpoint` / route b `http://` / `--songs 0,6` / `--bpm 30` / `--seed -1` / `--variant a3` / `--sing-mode manual` / 未知选项：分别精确匹配 §5.3 的 `ProbeArgumentError`（含 reason / 文案） |
| 异常反例 | 路线不适用参数 | `--route c --variant a1`、`--route a --seed 1`、`--route a --bpm 90`、`--route c --speaker x`、`--route b --driver mock-tts`：精确匹配 §5.3 `conflictingOptions` 文案 |
| 正例 | `sing --songs 3,1,3` | `songIndices == [1, 3]` |
| 正例 | Runner 离线 route a | `mock-tts` + 临时目录 + `--songs 1,2` → 退出码 0；存在 `route-a1-song1.wav`、`route-a1-song2.wav`、`route-a2-song1.wav`、`route-a2-song2.wav` 且可解码非空；stdout 含 `### Sing Probe`、`route-a1 gen p50`、`route-a2 gen p50`、`**Failures**: 0` |
| 正例 | Runner 离线 route c | `mock-tts` + `--songs 1` → 退出码 0；`route-c-song1.wav` 解码后样本数 == `expectedFrameCount(sketch(SingProbeLyrics.default[0], 96, 11))` |
| 正例 | Runner route b（fake transport） | 返回 200 + 合法分块体 → 退出码 0，`route-b-song1.wav` 样本精确；fake 记录的请求 header `X-Api-Key` 等于环境变量值；stdout / stderr 不含该值 |
| 异常反例 | Runner route b 失败 | 环境变量缺失 → 退出码 2 + 精确 stderr；fake 返回 500 → 退出码 1、stderr 含 `route-b-song1:`、不含 Key；fake 返回 `serviceError` 同样退出码 1 |
| 异常反例 | Runner 未知驱动 | `--driver nope` → 退出码 2 + 精确 stderr |
| 正例 | `sing-blind` | 在临时 `raw/` 放 3 个 `route-*.wav` + 1 个无关文件 → 退出码 0；`blind/` 恰有 `sample-01..03.wav` 与 `score-sheet.csv`；`raw/blind-key.csv` 行数 = 1 + 3 且映射与 `SingBlindShuffler.shuffled(seed: 2026)` 一致；复制文件字节与源相同；`blind/` 中不存在 key 文件 |
| 异常反例 | `sing-blind` | 无样本 → 退出码 2；输出目录非空 → 退出码 2，且未复制任何文件 |
| 兼容回归 | 既有探针 | `ProviderInfrastructureTests`、`MemoryTextProbeTests` 全部通过（init 尾参与 switch 分派不破坏既有行为；记忆抽取请求字节冻结断言不变） |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测
cd Packages/MiniMateKit && swift test --filter SingProbe
# 2. 既有探针回归
cd Packages/MiniMateKit && swift test --filter ProviderInfrastructure && swift test --filter MemoryTextProbe
# 3. 全量测试（基线 730；新增用例后总数应增加，除 §3.2 已登记的假阳性外零失败）
cd Packages/MiniMateKit && swift test
# 4. App 编译 smoke（证明未触及 App）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
# 5. 仓库状态：只应出现 §4.1 列出的文件；Assets/song-probes/ 不出现
git status --short
git diff --check
```

### 8. 项目附加产出要求
- T012 完成后按 §6 Step 8 回填 `specs/011-singing/research.md` R1（只改 R1 行与实测结果表）。
- R1 若选定路线 c 或需要 b-manual：Phase 3/4 执行单需把 `MelodySketcher` 从 `MMProbeCore` 晋升到 `MMConversation/Song`（与 tasks T009 描述“或保留为探针私有代码”一致）；本单不移动。
- 收口时（用户明确验收后）同步：`docs/HANDOFF_LEDGER.md` 记一条 `[011-phase1-2]`；`docs/CODEBASE_MAP.md` 的 `MMProbeCore` 职责描述追加 `sing` / `sing-blind` 子命令。

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）；**路线 b 专属**：首次对真实接口运行时，若响应分块格式与 §5.5 不同（如字段名、结束码），可在 `DoubaoSingModeProbe.parseChunkedBody` 内按真实响应调整并同步改写 b 的解析用例，但必须在汇报中贴出脱敏后的响应结构说明，且不得影响其他路线。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件（尤其是 `MMConversation` / `App` / `Package.swift`）；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、只读或隔离红线（包括为获取音色 / 端点而读取 App 配置或 Keychain）；
  5. 实测发现新的第三方库或环境阻断问题（含 `AVAudioEngine` 离线手动渲染在 `swift test` 中不可用）。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **审查模式与通道**：`task-review-loop` Round 1（降级 2 · 按 `reviewer-protocol.md` + `checklists.md` 全量自查；独立云端只读子代理无法访问本机 `/Users/hzjconan/workspace/mini-mate`，当前环境无 `swarm`/思考等级切换工具）。
- **快照与门禁**：审查快照 `T_CUR=83e6a3a6d2b57240dccacfc89af82b1d54321d4d`（`HEAD=5471fc9`，工作区 `.claude/settings.local.json` 为既有无关文件）；用户本机完整 Xcode 实跑 4 项门禁（`SingProbe`、`ProviderInfrastructure` + `MemoryTextProbe`、全量 `swift test`、iOS Simulator `xcodebuild`）均通过；`git diff --check` 与 `git check-ignore -v Assets/song-probes/sample.wav` 通过。
- **结论**：**通过（阻断项 = 0）**。
- **6 类攻击面核查**：(1) 跨模块接线：`ProbeArguments.swift:241-244`、`ProbeRunner.swift:41-58,81-84` 完整接线且保持既有 init 兼容；`App/` 对 `MMProbeCore`/`mm-probe` 引用为 0。(2) 资源/并发/脱敏：`SingProbe.swift:292-295` 离线渲染 `defer` 停引擎；`ProbeRunner.swift:562-745` 全部错误经 `SecretRedactor` 脱敏。(3) 边界与异常：`SingProbe.swift:150-254`、`DoubaoSingModeProbe.swift:58-115`、`ProbeRunner.swift:775-798` 覆盖空输入、非 24kHz、非法 JSON/base64、非空输出目录拦截。(4) 测试强度：`SingProbeTests.swift` 完整覆盖 §7.1 全部正反例与精确帧数/CSV/脱敏断言。(5) 口径一致：仅实测门禁通过项计入，路线 b（`seed-tts-2.0`）实测按拍板延后。(6) 只读保护：仅改 §4.1 文件，未动生产模块、`tasks.md` 或 `HANDOFF_LEDGER.md`，未 commit/push。
- **非阻断建议**：`parseSing` 可选加强 `--key-env`/`--resource-id` 空字符串前置校验（当前由运行期凭证检查兜底）；顶部 Git 基线已同步至 `5471fc9`。
- **收口补充（Round 2 与终验）**：盲听第一轮（a1 / a2 / c）均未达标后，新增 `--route volc-music`（`VolcMusicProbe.swift` + `VolcMusicProbeTests.swift`，调式参数命名为 `--music-key` 以保持 `MemoryTextProbeTests` 无 `--key ` 守卫），实测 `v5.0`（`Lyrics + Prompt`）5 首全成功（`gen p50 = 53774.2 ms`），用户拍板选定豆包音乐大模型 `v5.0` 并确认全量 `swift test` 与 iOS Simulator `xcodebuild` 门禁通过、同意收口；结论已回填 `specs/011-singing/research.md`。
