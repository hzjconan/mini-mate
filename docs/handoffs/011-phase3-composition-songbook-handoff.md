# 011 Phase 3 / 歌曲选题、创作与歌本存储执行单

- **状态**：已完成并验收（2026-12-11；全量 `swift test`、iOS Simulator `xcodebuild` 与 R4 `mm-probe song-compose` 20/20 均通过）
- **Git 基线**：`main` @ `b6284b8`（011 Phase 1–2 已收口提交，R1 选定火山豆包音乐大模型 `v5.0`）
- **拍板决议摘要**：`1A`（`TextLLMProvider` additive `responseSchema` 扩展，记忆抽取请求字节不变） / `2A`（沿用 `SongNotice` 三句与 `SongInstructions.text`，创作 prompt 去“清唱”改“原创短歌”，内置 10 条温和主题池） / `3A`（包含 T002 003 contracts 同步与 T026 `mm-probe song-compose`，spec/plan 延迟与 Complexity Tracking 修订留待 Phase 4 前）
- **关键基线**：Phase 1–2 收口时全量 `swift test` 与 iOS Simulator `xcodebuild` 均已通过；`TTSNetworkProbeTests` 的 50 ms 真实睡眠用例属台账 `[003-m2-tts-halfdead-retry]` 已知低概率假阳性
- **前置依赖核验**：
  - `AssistantCommand`（`MMCore/AssistantCommand.swift`）当前含 `photo` / `photoReady` / `photoCancel`；`TagParser.swift:100` 动态按 `AssistantCommand(rawValue:)` 解析；`MMPhoto/PhotoFlowController.swift` 在 `PhotoFlowInput` 外层 switch 中匹配 `.command(.photoCancel)`，新增枚举值无穷尽 switch 破坏。
  - `TextLLMProvider`（`MMCore/TextLLMProvider.swift`）当前仅含 `completeJSON(system:user:timeout:)`；`BailianTextLLMProvider` 把 `memoryExtractionResponseFormat()` 写死在 `makeRequest` 中，且 `MemoryTextProbeTests.swift:957-963` 对记忆抽取请求 schema 与 prompt hash 有冻结断言。

> **红线声明**
> - 继承项目红线：API Key 只存 Keychain（App）或环境变量（`mm-probe`）；不得写入仓库、日志、测试夹具或报告；创作请求与歌本溯源不含密钥、端点查询参数或用户原始语音。
> - 严禁读取 `Assets/voice-samples/`；不引入第三方依赖；`docs/handoffs/` 历史执行单只读。
> - 本单**不修改** `App/` 任何文件、不修改 `RealtimeTextConversationEngine` / `OfflineConversationEngine` / `MMMemory`、不实现 `SongRenderer` 或 `SongCoordinator`（留待 Phase 4–6）。
> - 设计阶段仅新增本执行单；未经用户明确拍板不开始改代码；未经用户验收不 `git commit`、不 `git push`、不勾选 `tasks.md`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/011-singing/tasks.md` 中遗留的 Phase 1 项（`T002` 003 契约同步、`T004` 文案与主题池确认）以及整个 **Phase 3**（`T013`–`T026`）：
  1. `MMCore`：`AssistantCommand` 新增 `sing` / `singAgain`；`TextLLMProvider` 增补可指定 JSON Schema 的 additive 能力（保持记忆抽取字节 100% 不变）。
  2. `MMConversation/Song/`：纯逻辑选题简报（`SongBriefBuilder` + `SongMoodDirection` + `SensitiveTopicFilter`）、草稿校验（`SongDraftValidator`）、结构化创作器（`TextLLMSongComposer`）、本机文件歌本（`FileSongBookStore` + `InMemorySongBookStore`）与单源文案（`SongInstructions`）。
  3. `MMProbeCore`：`mm-probe song-compose`（用固定简报夹具跑 20 次真机/联网创作统计 R4 合规率、细节织入率与来源正确率）。
- **选择理由**：Phase 3 全部落在 `MMCore` / `MMConversation` / `MMProbeCore`（零 App UI 改动），可全部在 macOS 下 `swift test` 确定性测试先行，并与 Phase 4（豆包音乐 `v5.0` 异步 `SongRenderer` + 延迟/凭证方案修订）清晰解耦。

### 2. 待用户拍板的决策清单

1. **`TextLLMProvider` 支持自定义 JSON Schema 的方式**
   - **1A（推荐）**：在 `MMCore/TextLLMProvider.swift` 新增 `TextLLMJSONSchema`（`name` / `strict` / `schemaJSONData`）和 additive 方法 `completeJSON(system:user:responseSchema:timeout:)`（协议扩展默认转发到既有 `completeJSON`，零破坏既有 mock）；`BailianTextLLMProtocol.makeRequest` 增加可选参数 `responseFormat: [String: Any]? = nil`，为 `nil` 时原样走 `memoryExtractionResponseFormat()`，保证 `MemoryTextProbeTests` 冻结断言零回归。
   - **1B**：不扩展 `TextLLMProvider`，在 `MMConversation/Song/` 单独实现一套 HTTP 请求。*差量：重复鉴权、超时竞速与脱敏遥测逻辑，与 004 记忆链路分叉。*

2. **T004 文案与默认温和主题池确认（适配 R1 轻伴奏口径）**
   - **2A（推荐）**：
     - `SongNotice` 沿用契约三句：
       - `compositionFailed`：「哎呀，这首歌我还没写好，下次一定唱给你听。」（`playful`）
       - `unavailable`：「我现在还唱不了歌呢，我们先聊聊天好不好？」（`gentle`）
       - `songBookEmpty`：「我还没给你唱过歌呢，要不要我现在写一首？」（`playful`）
     - `SongInstructions.text` 与 `SongContextNote` 沿用 `contracts/song-performance.md` 单源模板；`TextLLMSongComposer.systemPrompt` 中将“原创清唱短歌”同步微调为“原创短歌”（与 R1 拍板的 `volc-music v5.0` 极简钢琴轻伴奏一致）。
     - 内置 `defaultPreferencePool` 采用 10 条温和主题：「窗边的阳光」「一起发呆」「晚安的小星星」「午后的一杯热茶」「慢慢散步的风」「下雨天的小屋」「桌边的小盆栽」「周五傍晚的晚霞」「软乎乎的云朵」「陪伴你的小瓜」。
   - **2B**：由你调整上述任一句文案或主题池。*差量：替换 `SongInstructions.swift` / `SongBriefBuilder.swift` 常量与对应快照断言。*

3. **T026 `mm-probe song-compose` 与 `spec.md` / `plan.md` 修订时机**
   - **3A（推荐）**：本单包含 `T002`（同步 003 contracts）与 `T026`（`mm-probe song-compose`，供你实跑 20 次验证 R4）；因 R1 选定 `volc-music v5.0`（`gen p50 = 53.8 s` + AK/SK 凭证）引发的 `spec.md` / `plan.md`（SC-006 异步交互与 Complexity Tracking）修订放到 Phase 4 执行单前统一拍板。
   - **3B**：本单先不做 `T026` 探针，仅完成 `MMCore` + `MMConversation/Song` 纯逻辑与单测。*差量：删去 §4.1 中 `MMProbeCore` 改动与 `SongComposeProbeTests.swift`，R4 延后至 Phase 4。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `AssistantCommand` | `Packages/MiniMateKit/Sources/MMCore/AssistantCommand.swift:2-6` | 新增 `case sing`、`case singAgain` |
| `TextLLMProvider` | `Packages/MiniMateKit/Sources/MMCore/TextLLMProvider.swift:3-8` | 新增 `TextLLMJSONSchema` 与 additive `completeJSON(system:user:responseSchema:timeout:)` |
| `BailianTextLLMProtocol.makeRequest` | `Packages/MiniMateKit/Sources/MMConversation/Text/BailianTextLLMProvider.swift:208-236` | 新增尾参 `responseFormat: [String: Any]? = nil`（默认 `nil` 走 `memoryExtractionResponseFormat()`）；`BailianTextLLMProvider` 实现新重载 |
| `TagParser` | `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift:100` | 已动态解析 `AssistantCommand(rawValue:)`，无需改源码，仅补 `TagParserTests` |
| `WAVCodec` | `Packages/MiniMateKit/Sources/MMAudio/WAVCodec.swift` | `encodeWAV` / `writeWAV` / `decodePCM16MonoWAV` 供 `FileSongBookStore` 与测试复用 |
| `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift` | 探针与错误日志脱敏复用 |
| `ProbeArguments.usageText` | `Packages/MiniMateKit/Sources/MMProbeCore/ProbeArguments.swift` | **红线陷阱**：`MemoryTextProbeTests` 强制 `!usageText.contains("--key ")`，新增 CLI 参数一律使用 `--key-env` |
| 003 契约 | `specs/003-m2-voice-conversation/contracts/{tag-protocol,conversation-engine}.md` | T002 增补 `sing` / `singAgain`、`performSong` 族与诊断字段说明，注明来源 `011-singing` |

- **环境陷阱**：引用时钟协议必须写 `any MMCore.Clock`（避开 Swift 6.4 `Swift.Clock`）；沙盒无法运行 `swift test` / `xcodebuild`，代码完成后由用户在本机终端执行全量门禁。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `specs/003-m2-voice-conversation/contracts/tag-protocol.md` | 修改 | T002：additive 增补 `<cmd:sing>` / `<cmd:singAgain>`，注明来源 011 |
| `specs/003-m2-voice-conversation/contracts/conversation-engine.md` | 修改 | T002：additive 增补 `performSong` 族与 `SongDiagnostics` 入口说明，注明来源 011 |
| `Packages/MiniMateKit/Sources/MMCore/AssistantCommand.swift` | 修改 | T014：新增 `sing`、`singAgain` |
| `Packages/MiniMateKit/Sources/MMCore/TextLLMProvider.swift` | 修改 | 新增 `TextLLMJSONSchema` 与 additive `completeJSON(system:user:responseSchema:timeout:)` |
| `Packages/MiniMateKit/Sources/MMConversation/Text/BailianTextLLMProvider.swift` | 修改 | 支持传入自定义 `responseSchema`，未传时 100% 沿用记忆抽取 schema |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongTypes.swift` | 新增 | T018：`SongCapability`、`SongRequest`、`SongThemeSource`、`SongTempo`、`SongMemoryItem`、`SongRecentTurn`、`SongAmbientSignal`、`SongRecentTheme`、`SongCompositionContext`、`SongBrief`、`SongDraft`、`SongDraftViolation`、`SongComposer`、`SongCompositionError`、`SongAudio`、`SongPerformanceOrigin`、`SongContextNote`、`SongNotice`、`SongRecord`、`SongProvenance`、`SongMemoryReference`、`SongDiagnostics` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongMoodDirection.swift` | 新增 | T018：SC-M 6 行对症映射单源表 |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SensitiveTopicFilter.swift` | 新增 | T016：SF-1–SF-5 关键词与主题键前缀本地敏感过滤 |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongBriefBuilder.swift` | 新增 | T018：BR-1–BR-11 选题优先级、`ExplicitThemeDetector`、固定公历节日与小瓜生日（9/27）、时段信号、`defaultPreferencePool`、可注入随机源 |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongDraftValidator.swift` | 新增 | T020：14 类 `SongDraftViolation` 全量纯逻辑校验（含 SF-5 非 explicit 敏感复核） |
| `Packages/MiniMateKit/Sources/MMConversation/Song/TextLLMSongComposer.swift` | 新增 | T022：`song-compose-v1` system prompt、strict JSON Schema、CM-1–CM-4（1 次违规重试、共享 20 s deadline、协作取消）+ `FakeSongComposer` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongBookStore.swift` | 新增 | T024：`SongBookStore` 协议、`FileSongBookStore`（CryptoKit SHA-256 校验、staging + 原子 rename、启动孤儿清理与损坏备份、串行线程安全）、`InMemorySongBookStore` |
| `Packages/MiniMateKit/Sources/MMConversation/Song/SongInstructions.swift` | 新增 | T025：`SongInstructions.text`、`SongNotice` 文案与情绪映射、`SongContextNote.instructionsSuffix()` 单源维护 |
| `Packages/MiniMateKit/Sources/MMProbeCore/SongComposeProbe.swift` | 新增 | T026（按 3A）：20 组固定简报夹具、`mm-probe song-compose` 统计合规率 / 细节织入率 / 来源正确率（脱敏） |
| `Packages/MiniMateKit/Sources/MMProbeCore/{ProbeArguments,ProbeRunner,ProbeReport}.swift` | 修改 | T026（按 3A）：接入 `song-compose` 子命令与报告渲染（严禁引入 `--key `） |
| `Packages/MiniMateKit/Tests/MMCoreTests/AssistantCommandTests.swift` | 新增 | T013：`AssistantCommand` rawValue 与 `CaseIterable` 回归 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TagParserTests.swift` | 修改 | T013：增补 `<cmd:sing>` / `<cmd:singAgain>` 的 T-8–T-10 与随机切分用例 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SensitiveTopicFilterTests.swift` | 新增 | T015：SF 正 / 负例、前缀与文本检查 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongBriefBuilderTests.swift` | 新增 | T017：BR-1–BR-11、优先级冲突矩阵、`ExplicitThemeDetector` 正/负例、SC-M 6 行、节日/生日/深夜、排除主题与随机源注入 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongDraftValidatorTests.swift` | 新增 | T019：14 类违规全覆盖 + 合规 0 违规 |
| `Packages/MiniMateKit/Tests/MMConversationTests/TextLLMSongComposerTests.swift` | 新增 | T021：CM-1–CM-4（fake `TextLLMProvider`、重试成功、两次违规失败、超时、取消、共享 deadline、请求不含禁止数据、Bailian schema 透传与记忆抽取字节不变回归） |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongBookStoreTests.swift` | 新增 | T023：SB-1–SB-6、SB-9、跨实例持久化、`FileSongBookStore` 与 `InMemorySongBookStore` 参数化共享用例 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongInstructionsTests.swift` | 新增 | T025：文案与模板快照测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/SongComposeProbeTests.swift` | 新增 | T026（按 3A）：CLI 解析、脱敏与离线端到端测试 |

#### 4.2 明确不做清单（Non-Goals）
- 不修改 `App/` 任何文件；不修改 `MMMemory`、`MMAudio`、`MMPerception`、`MMEmotion`、`MMAvatar`、`MMPhoto`、`Package.swift`。
- 不实现 `SongRenderer`（Phase 4）、不修改 `ConversationEngine` / `RealtimeTextConversationEngine` / `OfflineConversationEngine` / `GreetingContextTracker`（Phase 5）、不实现 `SongCoordinator`（Phase 6）。
- 不修改 `specs/011-singing/spec.md` / `plan.md`（留待 Phase 4 前统一按 `volc-music v5.0` 结论修订）。

### 5. 精确接口与行为契约（关键增量点）

1. **`TextLLMProvider` 扩展（`MMCore/TextLLMProvider.swift`）**：
   ```swift
   public struct TextLLMJSONSchema: Sendable, Equatable {
       public let name: String
       public let strict: Bool
       public let schemaJSONData: Data
       public init(name: String, strict: Bool = true, schemaJSONData: Data)
   }

   public protocol TextLLMProvider: Sendable {
       func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
       func completeJSON(
           system: String,
           user: String,
           responseSchema: TextLLMJSONSchema?,
           timeout: Duration
       ) async throws -> Data
   }

   public extension TextLLMProvider {
       func completeJSON(
           system: String,
           user: String,
           responseSchema: TextLLMJSONSchema?,
           timeout: Duration
       ) async throws -> Data {
           try await completeJSON(system: system, user: user, timeout: timeout)
       }
   }
   ```
   - `BailianTextLLMProvider` 实现四参重载：当 `responseSchema != nil` 时将 `schemaJSONData` 反序列化为 JSON 对象并组装 `["type": "json_schema", "json_schema": ["name": ..., "strict": ..., "schema": ...]]` 传给 `BailianTextLLMProtocol.makeRequest`；为 `nil` 时与三参方法完全等价。
2. **其余所有数据结构与规则**严格遵循 `specs/011-singing/data-model.md`、`contracts/song-composition.md`、`contracts/song-book.md`、`contracts/song-performance.md`（不另造字段或放宽校验）。
3. **原子化施工顺序（测试先行）**：
   - Step 1：T002（003 contracts 同步）+ `AssistantCommand` & `TextLLMProvider` 扩展 + `AssistantCommandTests` / `TagParserTests` / `BailianTextLLMProvider` 回归测试。
   - Step 2：`SongTypes` + `SongMoodDirection` + `SensitiveTopicFilter` + `SongBriefBuilder`（先写 `SensitiveTopicFilterTests`、`SongBriefBuilderTests`）。
   - Step 3：`SongDraftValidator` + `TextLLMSongComposer` + `SongInstructions`（先写 `SongDraftValidatorTests`、`TextLLMSongComposerTests`、`SongInstructionsTests`）。
   - Step 4：`SongBookStore`（`FileSongBookStore` + `InMemorySongBookStore`，先写 `SongBookStoreTests`）。
   - Step 5（按 3A）：`mm-probe song-compose`（`SongComposeProbe` + CLI 接线 + `SongComposeProbeTests`）。
   - Step 6：全量门禁与独立复审（`task-review-loop`）。

### 6. 验收门禁命令清单

```bash
cd /Users/hzjconan/workspace/mini-mate/Packages/MiniMateKit
swift test --filter AssistantCommand
swift test --filter TagParser
swift test --filter SensitiveTopicFilter
swift test --filter SongBriefBuilder
swift test --filter SongDraftValidator
swift test --filter TextLLMSongComposer
swift test --filter SongBookStore
swift test --filter SongInstructions
swift test --filter SongComposeProbe
swift test --filter MemoryTextProbe
swift test

cd /Users/hzjconan/workspace/mini-mate
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
git diff --check
```
