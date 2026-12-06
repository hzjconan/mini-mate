# 004 M3 US1（“它记得我”）第二阶段生产适配与真机验收 执行单

- **状态**：已拍板定稿（待实施）
- **Git 基线**：`main` @ `2ba969e`
- **关键基线**：Swift 6.2 工具链（Swift 6 严格并发）、iOS 26+ / macOS 26+、Swift Testing 全量基线 **495** 项测试通过（8 个 test target，删除旧 `MockTextLLMProviderTests` 2 项后将新增真实适配器与边界测试）；`qwen3.8-flash` OpenAI-compatible `/chat/completions` + 顶层 `enable_thinking: false` + `response_format` JSON Schema 实测通过；`compact-contract-v12` 冻结为 probe 候选（最终 scorer 证据：16/18 strict、18/18 production-merge、18/18 关键目标命中、0 harmful violation；累计 probe 真实调用约 335 次 / 粗估 ¥0.334）
- **拍板决议摘要**：用户已全部按推荐项拍板定稿——`1A`（复用 `.realtimeBrain` 配置新增唯一字段 `memoryModelName`，HTTPS 接口由 `BailianRealtimeDriver` 按 `customEndpoint` 同域推导）、彻底删除第一阶段遗留 Mock 记忆实现、`3A`（保持 `TokenEstimator` 保守系数 + 真实遥测校准闭环）、`4A`（晋升 `compact-contract-v12` 为生产单源 + iOS 退后台 `beginBackgroundTask` 保活）

> **红线声明**
> - 完整继承 `AGENTS.md` 与 `.specify/memory/constitution.md`（最高优先级）：API Key 仅存 iOS Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志、测试夹具或 UI 明文回显。
> - **开发 / Debug 隐私红线**：开发与 debug 期间，模型与工具严禁擅自读取用户本机/环境配置的其他模型厂商的任何信息（连厂商名称都不行）；严禁读取或提交 `Assets/voice-samples/`；实施阶段仅运行离线单元测试与无签名构建，**严禁未经用户明确授权自动发起任何真实云端 API 调用**。
> - **模块依赖与目标边界**：`MMMemory` 生产依赖严格保持仅 `MMCore`；`MMConversation` 仅依赖 `MMCore`、`MMAudio`、`MMSecurity`；`MMProbeCore` / `MMProbeCLI` **严禁**链入 iOS App target。
> - **只读基线保护**：`docs/handoffs/` 历史执行单只读留档，严禁修改、重命名或删除；旧第一阶段 `Application Support/MemoryMock-v1/memory.store` 不迁移至生产库。
> - 设计阶段仅维护本执行单；未经用户明确确认验收，不得 `git commit`、不得 `git push`、不得勾选 `specs/004-m3-memory-offline/tasks.md` 追踪项。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `004-m3-memory-offline` US1（“它记得我”）第二阶段生产适配与真机验收闭环——交付同厂商真实 `TextLLMProvider` 生产适配器并在现有「实时语音理解」配置中新增可选记忆整理文本模型字段、彻底删除第一阶段遗留 Mock 记忆实现并统一 Debug/Release 至生产记忆库、将 `MemoryMaintenance` 生产 prompt 单源升级至冻结候选 `compact-contract-v12`、加固 `MemoryMaintenance` / `FactMerger` 失败安全边界、提供 Debug 脱敏遥测与 token 校准闭环，最终完成真机 SC-001 / SC-002 / SC-003 验收（收口 `specs/004-m3-memory-offline/tasks.md:61-68` 中 T017 真实部分与 T021）。
- **选择理由**：主会话已定题——`commit 2ba969e` 刚冻结 `compact-contract-v12` 为 probe 候选并明确下一步需另起 handoff 完成生产适配、失败安全、token 校准与真机验收，且 US2/US3/US4 均排在 US1 闭环之后（US4 依赖 US1 真实数据）。**前置依赖已核验**：Phase 1–2（T001–T009）、US1 第一阶段工程链路（T010–T020 除 T017 真实实现）及 `2ba969e` probe 候选均已合入 `main`，无前置代码阻断。
- **摸底关键发现与用户建议评估结论**：
  1. **建议 1 评估（复用 `.realtimeBrain` 配置新增记忆模型 ID）——可行且更契合宪章 IV / VI 与原 spec**：
     - 核查 `specs/003-m2-voice-conversation/contracts/realtime-session.md:75` 与 `BailianRealtimeSession.swift:33-69`：现有 `bailian-realtime` 配置存储裸 `wss://{host}` 基址（无路径）与 Keychain 主密钥，而百炼 OpenAI 兼容文本接口恰为同域 `https://{host}/compatible-mode/v1/chat/completions`；且 `specs/004-m3-memory-offline/spec.md:168` 原假设即“使用与对话相同厂商的文本模型”。
     - `ProviderProfile` 新增可选 `memoryModelName: String? = nil` 后，Swift 合成 `Codable` 自动兼容旧 `provider-profiles.json`（缺失字段解码为 `nil`，零迁移风险）；用户在设置页对现有配置点“编辑”补填模型 ID 并保存时，`ProviderProfileEditorSheet.swift:196-218` 原样保留既有 Keychain 凭证，无需重填 API Key。
     - 通过在 `MMConversation/Registry` 定义能力协议 `RealtimeTextLLMCapableDriver` 并由 `BailianRealtimeDriver` 遵守，URL 推导与鉴权细节完全收敛在百炼驱动内部，零厂商代码泄漏至 `AppComposition` / `MMMemory` / `MMSecurity`，且免改动 `ProviderRole` 与 `ProbeArguments`。唯一边界：未来若要拆独立厂商或独立 API Key，再演进第三角色即可，当前不做超前抽象。
  2. **建议 2 评估（删除旧 Mock 记忆实现）——安全可彻底清理，同时保护单测桩**：
     - 全仓扫描确认可彻底删除：`MockTextLLMProvider.swift`、`MockTextLLMProviderTests.swift`、`AppComposition` 中的 `isMemoryMock` / `MemoryMock-v1` 分支 / `importMemoryDemo()` / `MemoryDemoProvider`、`AvatarScreen` 的 `isMemoryMock` / `importMemoryDemo()`、以及 `ConversationDebugPanel` 的 `importingMemoryDemo` 状态与 Mock 提示/演示按钮。
     - 必须保留（非 Mock 记忆实现）：`MMMemoryTests/MemoryMaintenanceTests.swift` 内的纯逻辑单测替身（`ScriptedTextLLMProvider`、`ControlledMemoryProvider`、`QueueMemoryProvider`），以及 M2 语音/TTS 离线驱动 `MockRealtimeDriver`、`MockTTSDriver`（`ProviderInfrastructureTests` 与 `mm-probe` 离线测试依赖）。
  3. **`MMProbeCore` 耦合崩溃与双 checklist 陷阱**：`MemoryTextProbe.swift:886-895` 历史变体对 `MemoryMaintenance.request` 做 `replacingExactlyOnce` + `precondition(occurrences == 1)`，直接升级生产 prompt 会触发崩溃与双份 checklist；下篇已设计单源复用方案，确保 `.production == .compactContractV12` 且 15 个历史变体冻结 SHA256 零破坏。
  4. **App 组合根生产加固**：统一 Debug/Release 使用生产 `MemoryStore()`；`reloadMemoryProvider()` 在设置页编辑/切换/删除 `.realtimeBrain` 配置后热生效并触发 pending 补整理；`flush` / `buildMemoryContext` 失败降级不阻塞对话；`#if os(iOS)` 退后台叠加 `beginBackgroundTask` 保活 + 20 s 限时取消；`#if DEBUG` 通过 `TextLLMCallTelemetry` + 注入估算闭包展示 `L / T / L-T / C / ms` 实现 SC-002 / SC-003 真机闭环。

### 2. 待用户确认的细粒度项

> 已锁定结论：复用 `.realtimeBrain` 配置新增 `memoryModelName`、彻底删除旧 Mock 记忆实现、`3A`（保持 `TokenEstimator` 保守系数 + 实测遥测校准）、`4A`（晋升 `compact-contract-v12` 为生产单源 + iOS 退后台 `beginBackgroundTask` 保活）。仅剩以下 1 项端点细节请确认：

1. **百炼记忆文本模型的 HTTPS 接口地址来源**
   - **1A（推荐，最简 1 字段）**：仅在「实时语音理解」配置中新增 **1 个字段** `记忆整理文本模型`（`memoryModelName`，如 `qwen3.8-flash`）；`BailianRealtimeDriver` 直接将现有 `customEndpoint`（`wss://<host>`）同域推导为 `https://<host>/compatible-mode/v1/chat/completions` 并复用同一 Keychain 主密钥（前提：当前 App 中实时配置填写的百炼业务空间 `wss://<host>` 与 API Key 已具备调用 `qwen3.8-flash` 的权限）。
   - **1B（备选：附带可选高级 Endpoint 覆盖）**：除 `memoryModelName` 外，再提供一个可选高级字段 `memoryEndpoint`（留空则同 1A 自动同域推导；仅当实时语音与文本模型位于不同百炼 host/业务空间但共用 API Key 时可手动填入 `https://...` 基址）。
     - *差量：若选 1B，需对下篇 §4.1、§5.1、§5.3、§5.6、§6 Step 1–2 & Step 5 调整：`ProviderProfile` 新增 `memoryEndpoint: String? = nil`（经同款 URL 校验与归一化）；`ProviderProfileEditorSheet` 在 `.realtimeBrain` 区块增加“记忆整理 Endpoint（可选，留空同实时基址推导）”；`BailianRealtimeDriver.makeTextLLMProvider` 优先对非空 `memoryEndpoint` 走 `makeChatCompletionsURL(baseURL:)`，留空再回退 `makeChatCompletionsURL(fromRealtimeServiceBase:)`。*

---

## 下篇：面向实施方的零歧义施工图

> 本下篇严格按终态方案（**1A + 彻底删除旧 Mock 记忆实现 + 3A + 4A**）编写为无条件分支施工图。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `TextLLMProvider` / `TextLLMError` | `Packages/MiniMateKit/Sources/MMCore/TextLLMProvider.swift:3-8` | 无厂商字段协议 `completeJSON(system:user:timeout:) async throws -> Data` 与 `{unavailable, timedOut, invalidResponse}`；**保持签名与枚举不变**，兼容全部既有单测与替身 |
| `MemoryContextRefresh` | `Packages/MiniMateKit/Sources/MMCore/MemoryContextRefresh.swift:3-13` | 20 轮 rolling 与断线重连刷新请求结构；**保持不变** |
| `ProviderRole` | `Packages/MiniMateKit/Sources/MMSecurity/ProviderRole.swift:4-27` | 维持现有 `.realtimeBrain`、`.emotionalTTS` 双角色；**无需修改** |
| `ProviderProfile` | `Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift:14-94` | 新增可选 `memoryModelName: String? = nil`，`validatedAndNormalized()` 经 `normalizeOptional` 规范化；旧 `provider-profiles.json` 自动解码为 `nil` |
| `ProviderProfileStore` / `CredentialStore` | `Packages/MiniMateKit/Sources/MMSecurity/ProviderProfileStore.swift:5-232`、`CredentialStore.swift:7-235` | 原子 JSON 持久化与按 `profileID: UUID` 键控 Keychain；**直接复用，无需修改** |
| `ProviderDriverDescriptor` / `DriverBuildContext` | `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderDriverDescriptor.swift:6-74` | 新增 `RealtimeTextLLMCapableDriver: RealtimeSessionDriver` 能力协议；在 `DriverBuildContext` 尾部追加带默认值的 `httpDataTransport`、`textLLMTelemetryHandler`、`textLLMLocalTokenEstimator`（零破坏既有调用方） |
| `ProviderRegistry` | `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift:5-127` | 新增 `makeTextLLMProvider(profile:credentials:context:) throws -> (any TextLLMProvider)?`：校验 `.realtimeBrain`、查找已注册实时驱动，若不支持 `RealtimeTextLLMCapableDriver` 或 `memoryModelName` 为空则返回 `nil`，否则校验密钥并委托驱动构造 |
| `BuiltInMockDrivers` | `Packages/MiniMateKit/Sources/MMConversation/Registry/BuiltInMockDrivers.swift:6-88` | 保留 M2 语音/TTS 离线驱动 `mock-realtime`/`mock-tts` 与 `makeDefault()`；**无需修改** |
| `MockTextLLMProvider` / `MockTextLLMProviderTests` | `Packages/MiniMateKit/Sources/MMConversation/Text/MockTextLLMProvider.swift`、`Tests/MMConversationTests/MockTextLLMProviderTests.swift` | 第一阶段遗留 Mock 记忆实现与测试；**整文件删除** |
| `HTTPStreamingTransport` / `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPStreamingTransport.swift:24-110`、`SecretRedactor.swift:5-65` | 参考 `URLSessionHTTPStreamingTransport` 的 `ephemeral` + `deinit` + `SecretRedactor` 范式，同目录新增非流式 `HTTPDataTransport.swift` |
| `BailianRealtimeProtocol` / `BailianRealtimeDriver` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift:33-69,334-371` | 裸 `wss://{host}` 基址严格校验范式；在 `BailianTextLLMProvider.swift` 中通过 `extension BailianRealtimeDriver: RealtimeTextLLMCapableDriver` 接入，无需修改 `BailianRealtimeSession.swift` |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3061-3067,3253-3269` | 20 轮 rolling 触发与重连 `refreshMemoryContext` 钩子；**无需修改** |
| `MemoryMaintenance` | `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift:10-189` | FIFO worker；`request(...)` 位于 `:171-188`；`perform(...)` 位于 `:111-153`；`recoverPending()` 位于 `:90-97` |
| `FactMerger` | `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift:3-40` | 归一化合并纯逻辑；保留 `obsolete` 优先、同 key 后胜、历史不复活，加固 category/key/content/多活跃同 key 边界 |
| `MemoryStore` | `Packages/MiniMateKit/Sources/MMMemory/MemoryStore.swift:33-44,195-241` | 生产默认构造 `MemoryStore()` 与 `commitMemory` 单事务落盘/回滚；**持久化 Schema 不变** |
| `SessionContextBuilder` / `TokenEstimator` / `ContextTypes` | `Packages/MiniMateKit/Sources/MMMemory/SessionContextBuilder.swift:4-64`、`TokenEstimator.swift:1-11`、`ContextTypes.swift:83-142` | 本地预算与估算纯逻辑；`TokenEstimator` 公式保持不变，`ContextBudget.mood` 默认 150 保持不变 |
| `MemoryTextProbe` | `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift:577-586,660-912,923-1001,1444-1576` | 复用 `MMMemory` v12 生产 prompt 单源与 `MMConversation` JSON Schema 单源；保留 P1–P25 矩阵与 15 个历史变体完整兼容性 |
| `AppComposition` | `App/MiniMate/AppComposition.swift:22-109,188-352,405-426` | 组合根；统一生产 `MemoryStore()`、彻底移除 `isMemoryMock`/`MemoryMock-v1`/`importMemoryDemo()`/`MemoryDemoProvider`；从 active `.realtimeBrain` 动态构建/重载 `MemoryMaintenance`、优雅降级、`beginBackgroundTask` 保活与 DEBUG 脱敏遥测/分段估算 |
| `SettingsView` / `ProviderProfileEditorSheet` | `App/MiniMate/Screens/SettingsView.swift:42-153,156-200`、`ProviderProfileEditorSheet.swift:107-236` | 编辑页为 `.realtimeBrain` 增加 `memoryModelName` 输入项（编辑已有配置不覆盖 Keychain）；设置页展示记忆模型提示并在 `.realtimeBrain` 增删切改后热重载并补齐 pending |
| `AvatarScreen` / `ConversationDebugPanel` | `App/MiniMate/Screens/AvatarScreen.swift:425-486,590-600,735-867`、`ConversationDebugPanel.swift:16,371-446` | 移除 `isMemoryMock` / `importMemoryDemo` / `importingMemoryDemo`；保留情绪预算滑块与只读事实/摘要观察区，新增记忆模型状态、上下文分段估算与最近一次脱敏调用遥测 |

#### 3.2 环境与第三方依赖实测陷阱
- **Swift 6.4 `Swift.Clock` 命名冲突**：所有新增代码与测试中的时钟协议必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **沙盒内 `swift test` Clang Module Cache 权限**：沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（常规本机终端直接 `swift test`）。
- **Swift 6 `URLRequest` 跨并发任务传递**：`withTaskGroup` 内捕获 `URLRequest` 时，在 `BailianTextLLMProvider` 内部使用 `private struct SendableURLRequest: @unchecked Sendable { let value: URLRequest }` 包装（与 `MemoryTextProbe.swift:1006` 一致）。
- **`JSONSerialization` 布尔与整数桥接陷阱**：解析 OpenAI `usage` 字典时，`NSNumber` 会将 JSON `true`/`false` 桥接为 `Int`（`1`/`0`）→ 必须像 `MemoryTextProbe.swift:1538-1549` 一样检查 `objCType`（排除 `"c"` / `"B"`），仅接受非负整数。
- **`MemoryTextPromptVariantRules` 历史变体 `replacingExactlyOnce` 崩溃陷阱**：升级 `MemoryMaintenance.request` 至 v12 后，`rule3Source`/`rule4Source` 不再存在于生产 system prompt → 必须在 `MemoryTextPromptVariantRules` 内保留 `legacyPreV12System` 专供 `.mergeAware*` 历史变体做单点替换，并在 `MemoryTextPromptBuilder.make` 中对 `.production` / `.compactContractV12` 直接返回 `MemoryMaintenance.request(...)`，对历史变体使用 `MemoryMaintenance.baseUserPrompt(...)` 防止双份 checklist。
- **`UIApplication.shared` 平台隔离与 `@MainActor deinit` 禁令**：`beginBackgroundTask` / `endBackgroundTask` 必须包在 `#if os(iOS)` 内，且严禁在 `@MainActor` 类 `deinit` 中访问 `UIApplication.shared`；expiration handler 通过 `Task { @MainActor [weak self] in ... }` 安全回切主线程并幂等结束任务。
- **编辑已有 `ProviderProfile` 不丢密钥**：`ProviderProfileEditorSheet.save()` 在 `primarySecretDraft` 与 `secondarySecretDraft` 均为空且未点“清除凭证”时跳过 `credentialStore` 写操作，务必保持该逻辑，确保用户仅补填 `memoryModelName` 时原 Keychain 凭证完好无损。
- **App Release 模拟器构建日志核验**：`xcodebuild -quiet` 在 Release 偶发异常前缀输出 → Release 门禁使用完整日志命令并明确核验包含 `** BUILD SUCCEEDED **`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift` | 修改 | 新增可选字段 `public var memoryModelName: String?`（`init` 默认 `nil`，`validatedAndNormalized()` 经 `normalizeOptional` 规范化），100% 向后兼容既有 `provider-profiles.json` |
| `Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPDataTransport.swift` | 新增 | 非流式 HTTP 数据传输协议 `HTTPDataResponse`、`HTTPDataTransport`、`HTTPDataTransportError`、`URLSessionHTTPDataTransport`（集成 `SecretRedactor`、取消/超时映射、`ephemeral` 会话生命周期） |
| `Packages/MiniMateKit/Sources/MMConversation/Text/BailianTextLLMProvider.swift` | 新增 | 生产文本模型适配器：`TextLLMCallFailureCategory`、`TextLLMCallTelemetry`、`BailianTextLLMConfigurationError`、`BailianTextLLMProtocol`（`makeChatCompletionsURL(fromRealtimeServiceBase:)`、`makeChatCompletionsURL(baseURL:)`、`normalizedModelName(_:)`、wire JSON 构造、单源 `memoryExtractionResponseFormat()`、响应信封与 `usage`/reasoning 解析）、`BailianTextLLMProvider`（遵守 `MMCore.TextLLMProvider`，支持时钟超时竞态与协作取消）、`extension BailianRealtimeDriver: RealtimeTextLLMCapableDriver` |
| `Packages/MiniMateKit/Sources/MMConversation/Text/MockTextLLMProvider.swift` | 删除 | 彻底删除第一阶段遗留 Mock 文本模型实现 |
| `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderDriverDescriptor.swift` | 修改 | 新增 `RealtimeTextLLMCapableDriver: RealtimeSessionDriver` 协议；在 `DriverBuildContext` 尾部追加带默认值的 `httpDataTransport`、`textLLMTelemetryHandler`、`textLLMLocalTokenEstimator` |
| `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift` | 修改 | 新增 `makeTextLLMProvider(profile:credentials:context:) throws -> (any TextLLMProvider)?` |
| `Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift` | 修改 | 将 `compact-contract-v12` 非 rolling system、rolling summary-only system 与 per-key checklist 晋升为生产单源（开放 `package static let extractionSystemPrompt`/`rollingSystemPrompt`、`package static func baseUserPrompt(...)`、`package static func request(...)`）；加固 summary trim、category trim/lowercase、fact key 控制字符过滤、fact content 换行折叠、obsolete 清洗去重、rolling 空事实强清；新增 `MemoryRecoverySummary`，`recoverPending()` 遇 `.unavailable`/`.timedOut`/`CancellationError` 提前结束本批并返回 `@discardableResult MemoryRecoverySummary` |
| `Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift` | 修改 | 加固 category trim/lowercase、拒绝含换行/控制字符的 key、content 换行折叠、obsolete 空项过滤、以及同 key 命中匹配时将其余重复活跃条一并标过时；严格保留 `obsolete` 优先、重复 key 后胜、历史不复活契约 |
| `Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift` | 修改 | `MemoryTextProbeRequestFactory.responseFormat()` 直接复用 `BailianTextLLMProtocol.memoryExtractionResponseFormat()`；`MemoryTextPromptVariantRules` 复用 `MemoryMaintenance.extractionSystemPrompt` / `rollingSystemPrompt` 并为历史 `merge-aware*` 保留 `legacyPreV12System`；`MemoryTextPromptBuilder.make` 对 `.production`/`.compactContractV12` 直接调用 `MemoryMaintenance.request(...)`，对历史变体使用 `MemoryMaintenance.baseUserPrompt(...)` 避免双 checklist |
| `App/MiniMate/AppComposition.swift` | 修改 | Debug/Release 统一真实生产 `MemoryStore()`；彻底删除 `isMemoryMock`、`MemoryMock-v1` 分支、`importMemoryDemo()` 与 `MemoryDemoProvider`；从 active `.realtimeBrain` 动态构建/重载 `MemoryMaintenance`（`reloadMemoryProvider()`）并优雅降级（未配置模型/不支持驱动/配置无效/存储异常均不阻塞语音对话）；接入 `BailianTextLLMProvider` 脱敏遥测、端到端整理耗时与上下文分段估算诊断；`#if os(iOS)` `limitBackgroundMemoryWork()` 叠加 `beginBackgroundTask` 保活与成对释放；保留 `#if DEBUG` `memoryMoodBudget` 滑块与 `memoryDebugSnapshot()` |
| `App/MiniMate/Screens/ProviderProfileEditorSheet.swift` | 修改 | 在 `.realtimeBrain` 配置的“高级自定义”分区增加可选 `记忆整理文本模型（可选，如 qwen3.8-flash）` 输入框，编辑已有配置时正常回显/补填并保持既有 Keychain 凭证不变 |
| `App/MiniMate/Screens/SettingsView.swift` | 修改 | `ProfileRow` 在 `.realtimeBrain` 已填 `memoryModelName` 时附带显示记忆模型名；在 `.realtimeBrain` 配置保存、切换 Active、删除后调用 `composition.reloadMemoryProvider()`（保存与切换后同时调用 `composition.recoverMemory()`） |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 删除 `#if DEBUG` 的 `isMemoryMock` 与 `importMemoryDemo()` 转发；新增 `#if DEBUG` `memoryProviderSummary`、`memoryContextDiagnostic`、`memoryLastCallDiagnostic` 桥接属性；保留情绪预算滑块与只读快照转发 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 删除 `@State private var importingMemoryDemo`、Mock/独立测试库提示及虚构演示按钮；保留情绪预算滑块、只读事实/摘要与已保存轮次区块；新增记忆模型状态、维护状态与耗时、上下文分段本地估算及最近一次真实调用脱敏遥测（`L / T / L-T / C / ms / HTTP`） |
| `Packages/MiniMateKit/Tests/MMSecurityTests/CredentialStoreTests.swift` | 修改 | 补充 `memoryModelName` 归一化/持久化与无该字段旧 JSON 向后兼容解码测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/BailianTextLLMProviderTests.swift` | 新增 | 覆盖 `BailianTextLLMProtocol` 实时 `wss://` 同域推导与 `https://` 基址校验、wire JSON 契约、HTTP 200/非 200/broken envelope/noContent、手动时钟超时取消、调用方取消、脱敏遥测、密钥不泄漏、`ProviderRegistry.makeTextLLMProvider` 各路径（有模型/无模型/不支持驱动/缺密钥/错角色） |
| `Packages/MiniMateKit/Tests/MMConversationTests/MockTextLLMProviderTests.swift` | 删除 | 随 `MockTextLLMProvider.swift` 一并删除 |
| `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift` | 修改 | 同步 `.production` 与 `.compactContractV12` 单源一致断言（P5=`1cd1907998d83ed3`、P6=`886da123f2a388eb`、rolling P7 一致）；修复历史变体测试改用 `baseUserPrompt` / `legacyPreV12System` 并保持 15 个历史变体全部既有 hash 不变 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift` | 修改 | 同步 `requestContainsOnlyActiveFactsAndNormalizesExtractedFields` 的 v12 checklist 预期；新增 v12 非 rolling/rolling prompt、summary trim、category 大小写、含换行 key 丢弃、content 换行折叠、rolling 非空 facts 忽略、`recoverPending` 遇 `.unavailable`/`.timedOut` 早停 vs 遇 `.invalidExtraction` 继续、以及失败回滚边界测试（保留既有私有测试桩 `ScriptedTextLLMProvider` / `ControlledMemoryProvider` / `QueueMemoryProvider`） |
| `Packages/MiniMateKit/Tests/MMMemoryTests/FactMergerTests.swift` | 修改 | 新增 category 大小写/空格、含换行/控制字符 key 丢弃、content 换行折叠、obsolete 空项/重复项、多条同 key 历史异常数据去重保护测试 |
| `Packages/MiniMateKit/Tests/MMMemoryTests/SessionContextBuilderTests.swift` | 修改 | 新增完整真实内置 `Persona.loadBundled().makeInstructions()` + 满载 facts/summaries/recentTurns + 情绪预算 `100/150/500` 三档的确定性校准与上限断言 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁涉足后续故事**：不实现 US2 离线引擎/意图匹配、US3 预置短句与垫场、US4 设置页记忆管理与清空页面（`Settings/MemoryView.swift`）、US5 本地快速指令。
- **严禁修改既有角色、离线语音驱动与核心对话协议**：不修改 `MMSecurity/ProviderRole.swift`、`MMConversation/Registry/BuiltInMockDrivers.swift`（保留 M2 `mock-realtime`/`mock-tts`）、`MMProbeCore/ProbeArguments.swift`、`MMMemory/Models/*.swift`、`MMCore/TextLLMProvider.swift`、`MMCore/MemoryContextRefresh.swift`、`RealtimeTextConversationEngine.swift`、`TokenEstimator.swift` 公式。
- **严禁误删纯逻辑单测桩**：`MMMemoryTests/MemoryMaintenanceTests.swift` 内的 `ScriptedTextLLMProvider`、`ControlledMemoryProvider`、`QueueMemoryProvider` 必须保留。
- **严禁引入第三方依赖**：`Package.swift` 零新增外部依赖，也不改动 target 间依赖拓扑（`MMMemory` 仅依赖 `MMCore`；`MMProbeCore` 严禁进入 `App/MiniMate.xcodeproj`）。
- **严禁扩大 `mm-probe memory-text` 网络矩阵**：不增删 `MemoryTextProbeID`（保持 P1–P25 / 23 网络探针）及 CLI `--max-calls 1...25` 约束；实施阶段**严禁**执行任何真实付费 API 调用。
- **严禁硬编码个人配置或迁移旧 Mock 数据**：不在任何源码/测试中写入个人 Workspace host 或真实 Key；不迁移 `Application Support/MemoryMock-v1/memory.store` 数据到生产库。
- **严禁修改只读资产与历史执行单**：不动 `docs/handoffs/` 历史文件、不读/不动 `Assets/voice-samples/`。

---

### 5. 精确接口与行为契约

#### 5.1 `MMSecurity` — `ProviderProfile.memoryModelName`
- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift`
  ```swift
  public struct ProviderProfile: Identifiable, Codable, Sendable, Equatable {
      public let id: UUID
      public let role: ProviderRole
      public var name: String
      public var driverID: String
      public var customEndpoint: String?
      public var modelName: String?
      public var memoryModelName: String?
      public var voiceID: String?
      public var createdAt: Date
      public var updatedAt: Date

      public init(
          id: UUID = UUID(),
          role: ProviderRole,
          name: String,
          driverID: String,
          customEndpoint: String? = nil,
          modelName: String? = nil,
          memoryModelName: String? = nil,
          voiceID: String? = nil,
          createdAt: Date = Date(),
          updatedAt: Date = Date()
      )
  }
  ```
- **归一化与向后兼容口径**：
  - `validatedAndNormalized()` 对 `memoryModelName` 执行 `Self.normalizeOptional(memoryModelName)`（trim 后为空串归 `nil`）。
  - 现有未包含 `"memoryModelName"` 键的 `provider-profiles.json` 自动经 Swift 合成 `Codable` 解码为 `memoryModelName == nil`，无需数据迁移或提升 `schemaVersion`；所有既有 `ProviderProfile(...)` 构造调用保持零改动编译。

#### 5.2 `MMConversation/Transport` & `Registry` — 非流式 HTTP 传输与同厂商文本模型能力协议
- **`HTTPDataTransport.swift`**（`Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPDataTransport.swift`）：
  ```swift
  public struct HTTPDataResponse: Sendable, Equatable {
      public let statusCode: Int
      public let headers: [String: String]
      public let body: Data
      public init(statusCode: Int, headers: [String: String] = [:], body: Data)
  }

  public enum HTTPDataTransportError: Error, Sendable, Equatable {
      case invalidResponse
      case timedOut
      case transportFailure(String)
  }

  public protocol HTTPDataTransport: Sendable {
      func send(_ request: URLRequest) async throws -> HTTPDataResponse
  }

  public final class URLSessionHTTPDataTransport: HTTPDataTransport, Sendable {
      public init(configuration: URLSessionConfiguration = .ephemeral)
      public func send(_ request: URLRequest) async throws -> HTTPDataResponse
  }
  ```
  - **边界口径**：`deinit` 调用 `session.invalidateAndCancel()`；`send(_:)` 提取 `request.allHTTPHeaderFields` 全部值传入 `SecretRedactor.sanitizedErrorMessage(error, secrets: secrets)` 脱敏；`CancellationError` / `URLError(.cancelled)` 重抛 `CancellationError()`；`URLError(.timedOut)` 抛 `HTTPDataTransportError.timedOut`；其他网络错抛 `HTTPDataTransportError.transportFailure(sanitized)`；非 `HTTPURLResponse` 抛 `HTTPDataTransportError.invalidResponse`。
- **`ProviderDriverDescriptor.swift`**：
  - 新增能力协议（收口同厂商非实时文本能力，不新增 `ProviderRole`）：
    ```swift
    /// Optional capability for a `.realtimeBrain` driver that also provides a same-vendor
    /// non-realtime `TextLLMProvider` (e.g. for memory summarization & fact extraction).
    public protocol RealtimeTextLLMCapableDriver: RealtimeSessionDriver {
        func makeTextLLMProvider(
            profile: ProviderProfile,
            credentials: ProviderCredentials?,
            context: DriverBuildContext
        ) throws -> (any TextLLMProvider)?
    }
    ```
  - 扩展 `DriverBuildContext`（新增成员均置于参数列表末尾并设默认值，零破坏既有调用方）：
    ```swift
    public struct DriverBuildContext: Sendable {
        public let clock: any MMCore.Clock
        public let webSocketTransport: any WebSocketTransport
        public let httpTransport: any HTTPStreamingTransport
        public let httpDataTransport: any HTTPDataTransport
        public let emotionMappingOverride: TTSEmotionMapping?
        public let textLLMTelemetryHandler: (@Sendable (TextLLMCallTelemetry) -> Void)?
        public let textLLMLocalTokenEstimator: (@Sendable (String) -> Int)?

        public init(
            clock: any MMCore.Clock = SystemClock(),
            webSocketTransport: any WebSocketTransport = URLSessionWebSocketTransport(),
            httpTransport: any HTTPStreamingTransport = URLSessionHTTPStreamingTransport(),
            httpDataTransport: any HTTPDataTransport = URLSessionHTTPDataTransport(),
            emotionMappingOverride: TTSEmotionMapping? = nil,
            textLLMTelemetryHandler: (@Sendable (TextLLMCallTelemetry) -> Void)? = nil,
            textLLMLocalTokenEstimator: (@Sendable (String) -> Int)? = nil
        )
    }
    ```
- **`ProviderRegistry.swift`**：
  - 新增方法：
    ```swift
    public func makeTextLLMProvider(
        profile: ProviderProfile,
        credentials: ProviderCredentials?,
        context: DriverBuildContext = DriverBuildContext()
    ) throws -> (any TextLLMProvider)?
    ```
  - **精确行为口径**：
    1. `guard profile.role == .realtimeBrain` 否则抛 `ProviderRegistryError.roleMismatch(expected: .realtimeBrain, actual: profile.role)`。
    2. 在 `realtimeDrivers` 中查找 `profile.driverID`，不存在则抛 `ProviderRegistryError.driverNotFound(profile.driverID)`。
    3. 若驱动不遵守 `RealtimeTextLLMCapableDriver`（如 `MockRealtimeDriver`），直接返回 `nil`（优雅降级，不报错）。
    4. 若 `profile.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines)` 为 `nil` 或空串，直接返回 `nil`（用户尚未配置记忆文本模型，不报错）。
    5. 若 `driver.descriptor.requiresPrimarySecret`，校验 `credentials?.primarySecret` trim 后非空，否则抛 `ProviderRegistryError.missingPrimarySecret(driverID: profile.driverID)`。
    6. 返回 `try capableDriver.makeTextLLMProvider(profile: profile, credentials: credentials, context: context)`。

#### 5.3 `MMConversation/Text` — 真实 `BailianTextLLMProvider`、同域推导与脱敏遥测
- **位置**：`Packages/MiniMateKit/Sources/MMConversation/Text/BailianTextLLMProvider.swift`
- **精确签名**：
  ```swift
  public enum TextLLMCallFailureCategory: String, Sendable, Equatable {
      case badRequest, authentication, permission, endpointOrModelNotFound,
           rateLimited, serverError, unexpectedHTTPStatus,
           transport, timeout, cancelled, invalidEnvelope, noContent
  }

  public struct TextLLMCallTelemetry: Sendable, Equatable {
      public let httpStatus: Int?
      public let elapsedMs: Double
      public let promptTokens: Int?
      public let completionTokens: Int?
      public let totalTokens: Int?
      public let reasoningTokens: Int?
      public let hasReasoningContent: Bool
      public let localEstimatedTokens: Int?
      public let failureCategory: TextLLMCallFailureCategory?
      public init(...)
  }

  public enum BailianTextLLMConfigurationError: Error, Sendable, Equatable, LocalizedError {
      case invalidEndpoint(String)
      case invalidModelName
      case missingPrimarySecret
  }

  public enum BailianTextLLMProtocol {
      public static let compatibleChatCompletionsPath = "/compatible-mode/v1/chat/completions"
      public static let chatCompletionsPathSuffix = "/chat/completions"

      /// Derives `https://<host[:port]>/compatible-mode/v1/chat/completions` from a bare `wss://` Bailian realtime service base.
      public static func makeChatCompletionsURL(fromRealtimeServiceBase serviceBase: String) throws -> URL
      /// Appends `/chat/completions` to an explicit `https://` OpenAI-compatible base URL.
      public static func makeChatCompletionsURL(baseURL: String) throws -> URL
      public static func normalizedModelName(_ raw: String) throws -> String
      public static func memoryExtractionResponseFormat() -> [String: Any]
      public static func makeRequest(
          endpointURL: URL,
          modelName: String,
          apiKey: String,
          system: String,
          user: String,
          timeout: Duration
      ) throws -> URLRequest
      public static func parseEnvelope(_ body: Data) -> Result<ParsedEnvelope, TextLLMCallFailureCategory>
  }

  public struct BailianTextLLMProvider: TextLLMProvider, Sendable {
      public init(
          endpointURL: URL,
          modelName: String,
          apiKey: String,
          transport: any HTTPDataTransport = URLSessionHTTPDataTransport(),
          clock: any MMCore.Clock = SystemClock(),
          onTelemetry: (@Sendable (TextLLMCallTelemetry) -> Void)? = nil,
          estimateLocalTokens: (@Sendable (String) -> Int)? = nil
      )
      public func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data
  }

  extension BailianRealtimeDriver: RealtimeTextLLMCapableDriver {
      public func makeTextLLMProvider(
          profile: ProviderProfile,
          credentials: ProviderCredentials?,
          context: DriverBuildContext
      ) throws -> (any TextLLMProvider)?
  }
  ```
- **核心契约与边界口径**：
  1. **端点推导与模型校验**：
     - `makeChatCompletionsURL(fromRealtimeServiceBase:)`：与 `BailianRealtimeProtocol.makeWebSocketURL` 同源校验——trim 后非空、无内部空白或控制字符、不含 `?` 或 `#`；要求 `components.scheme?.lowercased() == "wss"`、非空 `host`、`user == nil`、`password == nil`、`query == nil`、`fragment == nil`、`path.isEmpty || path == "/"`；将 `components.scheme = "https"`、`components.path = Self.compatibleChatCompletionsPath`（保留可选 `port`），返回 `URL`（不满足任一条抛 `BailianTextLLMConfigurationError.invalidEndpoint(...)`）。
     - `makeChatCompletionsURL(baseURL:)`：trim 后非空无空白/控制字符、不含 `?`/`#`，`https` scheme、非空 `host`、无 `user`/`password`/`query`/`fragment`，去末尾 `/` 后拒绝已以 `/chat/completions`（忽略大小写）结尾，追加 `/chat/completions`。
     - `normalizedModelName(_:)`：trim 后非空且不含空白/控制字符，否则抛 `BailianTextLLMConfigurationError.invalidModelName`。
     - `BailianRealtimeDriver.makeTextLLMProvider`：若 `profile.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines)` 为 `nil` 或空串则返回 `nil`；否则依次校验 `normalizedModelName`、`makeChatCompletionsURL(fromRealtimeServiceBase: profile.customEndpoint ?? "")` 与非空 `primarySecret`，构造返回 `BailianTextLLMProvider`（错误描述绝不含任何密钥）。
  2. **Wire 请求体（严格对齐 `research.md` 实测基线）**：
     - HTTP `POST`，头：`Authorization: Bearer <apiKey>`、`Content-Type: application/json`、`Accept: application/json`，`timeoutInterval = max(1.0, seconds)`。
     - 顶层键严格限定为 4 个：`model`、`messages`（`system` + `user`）、`response_format`（复用 `memoryExtractionResponseFormat()`，与 `MemoryTextProbe.swift:925-953` 逐键一致）、`enable_thinking: false`。**严禁**发送 `extra_body`、`reasoning_effort`、`thinking_budget`、`stream`、`temperature`、`max_tokens` 等未验证参数。
  3. **超时、取消与错误映射**：
     - 入口 `try Task.checkCancellation()`；若 `timeout <= .zero` 或非有限值，立即上报 `.timeout` 遥测并抛 `TextLLMError.timedOut`。
     - 在 `withTaskGroup` 中并发执行 `transport.send(request)` 与 `clock.sleep(for: timeout)`：
       - `clock.sleep` 先到 → `group.cancelAll()`，上报 `.timeout`，抛 `TextLLMError.timedOut`。
       - 调用方取消（`Task.isCancelled` 且 transport 返回取消）→ 上报 `.cancelled`，抛 `CancellationError()`（**严禁**误映为 `.unavailable`）。
       - `HTTPDataTransportError.timedOut` → 上报 `.timeout`，抛 `TextLLMError.timedOut`。
       - `HTTPDataTransportError.invalidResponse` → 上报 `.invalidEnvelope`，抛 `TextLLMError.invalidResponse`。
       - 其他传输错误 → 上报 `.transport`，抛 `TextLLMError.unavailable`。
       - 非 200 HTTP 状态码 → 映射 `400→.badRequest`、`401→.authentication`、`403→.permission`、`404→.endpointOrModelNotFound`、`429→.rateLimited`、`500...599→.serverError`、其余 `→.unexpectedHTTPStatus`，上报遥测并抛 `TextLLMError.unavailable`（**绝不**把服务端错误原文透出至错误消息或 UI）。
       - HTTP 200 → `parseEnvelope(_:)` 要求顶层为 JSON Object 且 `choices[0].message` 为字典（否则上报 `.invalidEnvelope` 抛 `TextLLMError.invalidResponse`）；要求 `message["content"]` 为 `String`（否则上报 `.noContent` 抛 `TextLLMError.invalidResponse`）；解析 `usage`（用 `NSNumber.objCType` 排除 Bool，仅采纳非负整数）与 `hasReasoningContent`（非空/非纯空白 `message["reasoning_content"]`），计算 `localEstimatedTokens = estimateLocalTokens?(system + "\n" + user)`，上报遥测后直接返回 `Data(content.utf8)`（即使 `content` 内部 JSON 非法也原样返回给 `MemoryMaintenance` 触发 M-1 的 1 次结构重试）。

#### 5.4 `MMMemory` — `MemoryMaintenance`（v12 单源晋升 + 失败安全）与 `FactMerger`
- **`MemoryMaintenance.swift`**：
  - 新增单源常量与拆分解耦函数（保持 `MMMemory` 仅依赖 `MMCore`）：
    - `package static let extractionSystemPrompt: String` —— 逐字与 `commit 2ba969e` / `MemoryTextProbe.swift:769-780` 的 `compactContractV12System` 完全一致。
    - `package static let rollingSystemPrompt: String` —— 逐字与 `MemoryTextProbe.swift:793-797` 的 `compactContractV2RollingSystem` 完全一致。
    - `package static func baseUserPrompt(turns: [RecordedTurn], facts: [MemoryFactSnapshot]) -> String` —— 仅取 `!$0.isObsolete` 并按 `$0.id.uuidString < $1.id.uuidString` 排序拼装 `"【已知事实】\n" + known + "\n\n【对话记录】\n" + transcript`（保证已过时事实绝不泄漏进 prompt）。
    - `package static func request(turns: [RecordedTurn], facts: [MemoryFactSnapshot], rolling: Bool) -> (system: String, user: String)`：
      - `rolling == true`：返回 `(rollingSystemPrompt, baseUserPrompt(turns: turns, facts: facts))`（**不附** checklist）。
      - `rolling == false`：在 `baseUserPrompt` 后，对上述有序活跃事实逐条归一化 `key` 去重，若非空则追加 `"\n\n【已知事实 key 检查】\n" + checklist`（逐字复用 `MemoryTextProbe.swift:843-880` 的 v12 模板：含 `（当前已知：<content 折叠换行>）` 与 `city`/`location`/`address`、`study`/`exam`/`course` 两类 key 提示）。
  - **解码与规范化加固（`perform(_:generation:)`）**：
    - `let summary = decoded.summary.trimmingCharacters(in: .whitespacesAndNewlines)`；校验 `!summary.isEmpty && summary.count <= 200`（否则触发 M-1 重试 1 次，仍失败抛 `MemoryMaintenanceError.invalidExtraction` 且零落盘）。
    - 重试提示仍为 `request.system + "\n上次输出不是合法 JSON"`（保持 M-1 契约与单测兼容）。
    - `facts` 清洗：`key` trim + lowercase 且丢弃空串或含换行/控制字符项；`content` 将换行折叠为单个空格后 trim，空则丢弃；`category` trim + lowercase 后查白名单 `["profile", "preference", "relationship", "event", "other"]`，不在白名单统一归 `"other"`（M-2）。
    - `obsolete` 清洗：逐项 trim + lowercase，过滤空串及含换行/控制字符项，按出现顺序去重。
    - `rolling` 纵深防御：当 `job.key.kind == "rolling"` 时强制构造 `MemoryExtraction(summary: summary, facts: [], obsolete: [])`（双重保证 M-4）。
  - **`recoverPending()` 失败安全早停与结果摘要**：
    ```swift
    public struct MemoryRecoverySummary: Sendable, Equatable {
        public let attempted: Int
        public let committed: Int
        public let skippedOrIdempotent: Int
        public let failed: Int
        public let stoppedEarlyDueToProviderFailure: Bool
    }

    @discardableResult
    public func recoverPending() async -> MemoryRecoverySummary
    ```
    - 遍历 `store.pendingMemorySessionIDs()`：
      - 成功且 `result.committed == true` → `committed += 1`；`committed == false` → `skippedOrIdempotent += 1`。
      - 抛 `CancellationError` → 立即退出返回当前统计（`stoppedEarlyDueToProviderFailure: false`）。
      - 抛 `TextLLMError.unavailable` 或 `TextLLMError.timedOut` → `failed += 1`，**立即终止本批剩余 pending**（`stoppedEarlyDueToProviderFailure = true`），防止离线或鉴权失败时连续请求 N 次，剩余会话保持 `isSummarized = false` 待下次前台恢复。
      - 抛单会话错误（`MemoryMaintenanceError.invalidExtraction` / `.missingSession` / `.staleSnapshot` / `TextLLMError.invalidResponse`）→ `failed += 1`，**继续处理后续 pending 会话**，避免一条坏会话阻塞全局记忆队列。
- **`FactMerger.swift`**：
  - 与 `MemoryMaintenance` 对齐清洗规则：`key` trim + lowercase 且丢弃含换行/控制字符的 key；`content` 换行折叠为空格并 trim；`category` trim + lowercase 后映射白名单或 `"other"`；`obsolete` 过滤空串与非法控制字符。
  - 若某 key 存在多条历史遗留活跃条目且 `match` 命中其中一条，除更新 `match.lastConfirmedAt = now` 外，将其余 `index in active where index != match` 标为 `isObsolete = true`。
  - **严格保留既有不变量**：`obsolete` 优先于同 key `extracted`、重复 key 后条胜、内容变更旧条过时并新插、历史过时条永不复活、返回数组按 `id.uuidString` 升序。

#### 5.5 `MMProbeCore` — 单源去重与历史变体保活
- `MemoryTextProbe.swift`：
  - `MemoryTextProbeRequestFactory.responseFormat()` 直接 `return BailianTextLLMProtocol.memoryExtractionResponseFormat()`（消除重复 JSON Schema）。
  - `MemoryTextPromptVariantRules`：
    - 保留 `legacyPreV12System`（原 4 规则系统 prompt），供 `.mergeAware` / `.mergeAwareStrict` / `.mergeAwareStrictV2` / `.mergeAwareStrictExample` 经 `replacingExactlyOnce` 转换（`rolling == true` 时附 `"\n" + rollingSuffix`）。
    - `static var compactContractV12System: String { MemoryMaintenance.extractionSystemPrompt }`。
    - `static var compactContractV2RollingSystem: String { MemoryMaintenance.rollingSystemPrompt }`。
  - `MemoryTextPromptBuilder.make(turns:facts:rolling:variant:)`：
    - `case .production, .compactContractV12`: 直接 `return MemoryMaintenance.request(turns: turns, facts: facts, rolling: rolling)`。
    - 其他历史变体：取 `let baseUser = MemoryMaintenance.baseUserPrompt(turns: turns, facts: facts)` 与 `let legacyBase = rolling ? legacyPreV12System + "\n" + rollingSuffix : legacyPreV12System`，分别调用 `apply(variant:system:rolling:)` 与 `applyUser(variant:user:facts:rolling:)`。

#### 5.6 `App/MiniMate` — 生产库统一、热重载、优雅降级与后台保活
- **`AppComposition.swift`**：
  - **存储统一（Debug & Release 一致）**：彻底删除 `isMemoryMock`、`#if DEBUG MemoryMock-v1` 分支、`importMemoryDemo()` 与 `MemoryDemoProvider`；统一 `let store = try MemoryStore()` + `try store.recoverOpenSessions()`。若初始化磁盘库失败，`memoryStore = nil`、`memoryMaintenance = nil`、`memoryMaintenanceStatus = "记忆存储不可用"`，不阻塞 App 启动与语音对话。
  - **从 Active `.realtimeBrain` 动态构建/重载 `MemoryMaintenance`**：
    - `private(set) var memoryProviderSummary: String = "未配置"`（仅展示配置名/记忆模型名/状态，绝不含密钥）。
    - `private(set) var memoryMaintenanceStatus: String = "未配置记忆模型（仅记录对话）"`。
    - `#if DEBUG` 保留 `memoryMoodBudget: Int = 150` / `setMemoryMoodBudget(_:)` 与 `memoryDebugSnapshot()`（移除原 `isMemoryMock` 门控，直接读生产库）；新增 `private(set) var memoryContextDiagnostic: String = ""`（如 `事实 120/500 · 摘要 95/500 · 情绪 51/150 · 近轮 0/300 · 丢弃 0`）与 `private(set) var memoryLastCallDiagnostic: String = ""`（最近一次真实调用脱敏遥测：`HTTP 200 · 1842 ms · L=1120 T=780 (L-T=+340) · C=142 · reasoning=no` 或失败分类）。
    - `private var memoryMaintenance: MemoryMaintenance?` 与 `func reloadMemoryProvider()`：
      - 在 `init()` 加载 `profileStore` 后调用一次，随后调用 `recoverMemory()`。
      - 若 `memoryStore == nil` → 置 `nil` 返回。
      - 读取 `profileStore.activeProfile(for: .realtimeBrain)`：
        - 为 `nil` → 取消旧 `memoryMaintenance` 并置 `nil`，`memoryProviderSummary = "未配置"`，`memoryMaintenanceStatus = "未配置记忆模型（仅记录对话）"`。
        - 存在但 `profile.memoryModelName` 为 `nil`/空白 → 取消旧 `memoryMaintenance` 并置 `nil`，`memoryProviderSummary = "\(profile.name)（未填记忆模型）"`，`memoryMaintenanceStatus = "未配置记忆模型（仅记录对话）"`。
        - 存在且 `memoryModelName` 非空：加载 `credentialStore.load(for: profile.id)` → 构造 `DriverBuildContext`（`#if DEBUG` 下注入 `textLLMTelemetryHandler` 与 `textLLMLocalTokenEstimator: { TokenEstimator().estimate($0) }`，Release 下均为 `nil`）→ 调用 `try providerRegistry.makeTextLLMProvider(profile: profile, credentials: credentials, context: driverContext)`：
          - 返回 `nil`（如当前 active 为 `mock-realtime` 等不支持记忆整理的驱动）→ 取消旧 `memoryMaintenance` 并置 `nil`，`memoryProviderSummary = "\(profile.name)（不支持记忆整理）"`，`memoryMaintenanceStatus = "未启用记忆整理（仅记录对话）"`。
          - 抛错（如缺主密钥、非法 `wss://` 基址或非法模型名）→ 取消旧 `memoryMaintenance` 并置 `nil`，`memoryProviderSummary = "\(profile.name)（配置无效）"`，`memoryMaintenanceStatus = "记忆模型配置无效：\(SecretRedactor.sanitizedErrorMessage(error, secrets: secretsToRedact))"`，**绝不阻塞语音对话**。
          - 返回 `provider` → 取消旧 `memoryMaintenance`，创建 `MemoryMaintenance(store: store, provider: provider, clock: clock)`，`memoryProviderSummary = "\(profile.name) / \(memoryModel)"`，`memoryMaintenanceStatus = "待机（\(memoryModel)）"`，并 `memoryRevision &+= 1`。
  - **优雅降级（`makeConversationEngine` & `buildMemoryContext`）**：
    - `makeConversationEngine` 仍只要求 `.realtimeBrain`（语音实时部分）与 `.emotionalTTS` 配置就绪，**不要求**填 `memoryModelName`。
    - `recorder?.flush()` 与 `buildMemoryContext(persona: persona, currentSessionID: nil)` 包在 `do/catch` 中：异常时仅更新 `hasMemoryWriteFailure` / 诊断状态并将 `extra` 降级为 `nil`，**绝不阻断语音对话启动**。
    - `buildMemoryContext` 只要 `memoryStore != nil` 即在 Debug 与 Release 同时生效（Debug 读 `ContextBudget(mood: memoryMoodBudget)`，Release 读 `ContextBudget()`）。
    - `refresh` 闭包（只要 `memoryStore != nil` 即安装）：
      - flush recorder → `try Task.checkCancellation()`；
      - 主线程读取当前 `self.memoryMaintenance`：
        - 若 `request.completedTurns > 0` 且存在 `maintenance`：调用 `maintenance.maintain(sessionID: request.sessionID, kind: "rolling", recorder: recorder)`；`CancellationError` 直接重抛；其他错误对 `.rolling` 重抛（保留现有健康连接），对 `.reconnect` 吞错并继续用已有摘要 + 近 4 轮重建。
        - 若 `request.completedTurns > 0` 且 `maintenance == nil`：对 `.rolling` 抛 `TextLLMError.unavailable`（不拆掉活连接），对 `.reconnect` 跳过 rolling 直接重建上下文（注入已有事实/摘要 + 近 4 轮原文）。
      - 调用 `self.buildMemoryContext(persona: persona, currentSessionID: request.sessionID)`。
  - **端到端耗时统计与 iOS 后台保活**：
    - `scheduleFinalMemory(_ sessionID: UUID)`：读取当前 `memoryMaintenance`（`nil` 时直接返回不覆盖未配置/无效状态）；记录 `startedAt = clock.now`；成功后统计耗时秒数并更新状态 `"已整理（X.X s）"`；失败更新 `"待下次前台重试"`（若已被后台过期取消则保持 `"待前台恢复"`）；`defer` 清理 `memoryTasks[taskID]`，当 `memoryTasks.isEmpty && memoryRecoveryTask == nil` 时立即调用 `endBackgroundMemoryTaskIfNeeded()` 并取消 `memoryBackgroundExpiry`。
    - `recoverMemory()`：取消 `memoryBackgroundExpiry` 并调用 `endBackgroundMemoryTaskIfNeeded()`；调用 `let summary = await maintenance.recoverPending()`；根据 `summary` 更新 `memoryMaintenanceStatus`（`committed > 0` → `"已补齐 \(summary.committed) 次会话记忆"`；`stoppedEarlyDueToProviderFailure` → `"待下次前台重试（服务不可用）"`；`failed > 0` → `"部分待下次前台重试（\(summary.failed)）"`）并递增 `memoryRevision`。
    - `limitBackgroundMemoryWork()`：若 `memoryMaintenance == nil` 或无进行中维护任务（`memoryTasks.isEmpty && memoryRecoveryTask == nil`）直接返回；`#if os(iOS)` 先结束旧后台任务再申请 `UIApplication.shared.beginBackgroundTask(withName: "MiniMate.MemoryMaintenance")`（expiration handler 派发 `@MainActor` 取消 `memoryMaintenance`、置状态 `"待前台恢复"` 并结束任务）；同时启动既有 20 s `memoryBackgroundExpiry` 计时器到期取消 `memoryMaintenance` 并结束后台任务。**严禁**在 `deinit` 中访问 `UIApplication.shared`。
- **`ProviderProfileEditorSheet.swift` & `SettingsView.swift`**：
  - `ProviderProfileEditorSheet`：新增 `@State private var memoryModelName: String = ""`，在 `role == .realtimeBrain || !memoryModelName.isEmpty` 时于“高级自定义”分区显示 `TextField("记忆整理文本模型（可选，如 qwen3.8-flash）", text: $memoryModelName)`；`populateInitialState()` 回显 `existing.memoryModelName ?? ""`；`save()` 传入 `memoryModelName: memoryModelName`（不修改既有 Keychain 合并/保留逻辑）。
  - `SettingsView`：`ProfileRow` 在 `profile.role == .realtimeBrain` 且 `profile.memoryModelName != nil` 时展示副标题 `记忆模型：\(memoryModel)`；`setActive`、`onSaved`（涉及 `.realtimeBrain`）调用 `composition.reloadMemoryProvider()` + `composition.recoverMemory()`；`deleteProfiles`（涉及 `.realtimeBrain`）调用 `composition.reloadMemoryProvider()`。
- **`AvatarScreen.swift` & `ConversationDebugPanel.swift`**：
  - `AvatarScreen` 删除 `isMemoryMock` 与 `importMemoryDemo()`；新增 `#if DEBUG` 转发 `memoryProviderSummary`、`memoryContextDiagnostic`、`memoryLastCallDiagnostic`。
  - `ConversationDebugPanel` 删除 `importingMemoryDemo` 及 Mock 警告/演示按钮；保留情绪预算滑块、只读 `memoryFacts`（含 `[过时]` 标记）、只读 `memorySummaries`、`memoryPersonaDiagnostic` 与已保存轮次预览；新增 `LabeledContent("记忆模型", value: scene.memoryProviderSummary)`、`memoryMaintenanceStatus`、`memoryContextDiagnostic` 与 `memoryLastCallDiagnostic`。

---

### 6. 原子化施工步骤（自底向上）

> 纯逻辑模块严格遵循宪章 V（Test-First）：每步先补测试确认红灯，再写实现至绿灯。

- **Step 1：`MMSecurity` 为 `ProviderProfile` 新增可选 `memoryModelName`**
  - 改动文件：`Packages/MiniMateKit/Tests/MMSecurityTests/CredentialStoreTests.swift`、`Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift`
  - 改动要点：先在 `CredentialStoreTests.swift` 补 `memoryModelName` 归一化/持久化与无该字段旧 JSON 向后兼容解码测试确认红灯；再更新 `ProviderProfile.swift` 新增 `memoryModelName: String? = nil` 并在 `validatedAndNormalized()` 中归一化。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'CredentialStore|ProviderProfileStore'
    ```

- **Step 2：`MMConversation` 非流式 HTTP 传输、`BailianTextLLMProvider`、能力协议接线与删除旧 `MockTextLLMProvider`**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/BailianTextLLMProviderTests.swift`（新增）、`Packages/MiniMateKit/Sources/MMConversation/Transport/HTTPDataTransport.swift`（新增）、`Packages/MiniMateKit/Sources/MMConversation/Text/BailianTextLLMProvider.swift`（新增）、`Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderDriverDescriptor.swift`、`Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift`；删除 `Packages/MiniMateKit/Sources/MMConversation/Text/MockTextLLMProvider.swift` 与 `Packages/MiniMateKit/Tests/MMConversationTests/MockTextLLMProviderTests.swift`
  - 改动要点：先写 `BailianTextLLMProviderTests`（实时 `wss://` 同域推导与 `https://` 基址校验、非法端点/模型/密钥、wire JSON 4 键与 `enable_thinking: false`、HTTP 200/非 200/broken envelope/noContent、手动时钟超时取消、任务取消、脱敏遥测、密钥不泄漏、`ProviderRegistry.makeTextLLMProvider` 全部路径）；再实现 `HTTPDataTransport`、`BailianTextLLMProvider` + `extension BailianRealtimeDriver: RealtimeTextLLMCapableDriver`、`DriverBuildContext`、`ProviderRegistry`，并删除旧 `MockTextLLMProvider.swift` 及 `MockTextLLMProviderTests.swift`（注意：在删除 `MockTextLLMProvider.swift` 前确保测试包先绿，App 层引用将在 Step 5 一并移除）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'BailianTextLLMProviderTests|ProviderInfrastructureTests'
    ```

- **Step 3：`MMMemory` 升级 `compact-contract-v12` 单源 prompt、加固 `MemoryMaintenance` / `FactMerger` 与完整人格校准回归**
  - 改动文件：`Packages/MiniMateKit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift`、`Packages/MiniMateKit/Tests/MMMemoryTests/FactMergerTests.swift`、`Packages/MiniMateKit/Tests/MMMemoryTests/SessionContextBuilderTests.swift`、`Packages/MiniMateKit/Sources/MMMemory/MemoryMaintenance.swift`、`Packages/MiniMateKit/Sources/MMMemory/FactMerger.swift`
  - 改动要点：先补测试（v12 非 rolling/rolling system、per-key checklist 含旧值与 city/study 提示、summary trim、category 大小写/空格、含换行 key 丢弃、content 换行折叠、rolling 非空 facts 强清、`recoverPending` 遇 `.unavailable`/`.timedOut` 早停 vs 遇 `.invalidExtraction` 继续、`FactMerger` 多活跃同 key 兜底、完整内置 `Persona` + 满载上下文 + 情绪 100/150/500 三档确定性校准）；再实现 `MemoryMaintenance.swift` 与 `FactMerger.swift`（`MMMemory` 仅依赖 `MMCore`）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'MemoryMaintenanceTests|FactMergerTests|SessionContextBuilderTests|MemoryFoundationTests|MoodTrendTests'
    ```

- **Step 4：`MMProbeCore` 单源复用 v12 与 JSON Schema + 历史变体兼容**
  - 改动文件：`Packages/MiniMateKit/Sources/MMProbeCore/MemoryTextProbe.swift`、`Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift`
  - 改动要点：接入 `BailianTextLLMProtocol.memoryExtractionResponseFormat()` 与 `MemoryMaintenance.{extractionSystemPrompt, rollingSystemPrompt, baseUserPrompt, request}`；为 `.mergeAware*` 保留 `legacyPreV12System` 防止 `precondition` 崩溃；为历史变体使用 `baseUserPrompt` 防止双份 checklist；同步 §7.1 预批准清单中的 3 处 `.production` 断言，并新增 `.production == .compactContractV12` 单源一致性断言（P5/P6/P7）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'MemoryTextProbeTests'
    ```

- **Step 5：App 层生产记忆接线与彻底清理 Mock 遗留（`AppComposition`、`ProviderProfileEditorSheet`、`SettingsView`、`AvatarScreen`、`ConversationDebugPanel`）**
  - 改动文件：`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/ProviderProfileEditorSheet.swift`、`App/MiniMate/Screens/SettingsView.swift`、`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：统一生产 `MemoryStore()`，彻底删除 `isMemoryMock` / `MemoryMock-v1` / `importMemoryDemo()` / `MemoryDemoProvider` / `importingMemoryDemo`；在 `.realtimeBrain` 编辑页新增 `memoryModelName` 输入项并在设置页增删切改后触发 `reloadMemoryProvider()` + `recoverMemory()`；对 `recorder?.flush()` / `buildMemoryContext` 做不阻塞对话降级；`#if os(iOS)` 实现 `beginBackgroundTask` 保活与成对释放；更新 Debug 面板展示记忆模型状态、维护状态/耗时、上下文分段估算与最近一次脱敏调用遥测，保留情绪滑块与只读事实/摘要。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-s2-debug build CODE_SIGNING_ALLOWED=NO
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-s2-release build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 6：全量离线门禁与静态红线审计**
  - 改动文件：无（只读校验）
  - 改动要点：执行 §7.2 全部门禁命令，确认全量单测、iOS 模块构建、Debug/Release 模拟器构建、`mm-probe` 构建、旧 Mock 零残留及静态密钥/依赖拓扑检查全部通过，随后进入 `task-review-loop` 独立复审闭环，待复审零阻断后向用户汇报并移交 §7.3 真机验收。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 单元测试矩阵（严禁非确定性断言与真实网络调用）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMSecurityTests/CredentialStoreTests.swift` | 正例 + 兼容回归 | `memoryModelName` 归一化/磁盘重开 + 无 `memoryModelName` 键的旧版 `provider-profiles.json` 解码 | `"  qwen3.8-flash  "` 归一化为 `"qwen3.8-flash"` 并持久化重开一致；空白串归一化为 `nil`；不含 `"memoryModelName"` 字段的旧 JSON 解码成功且 `memoryModelName == nil`，无任何明文密钥落盘 |
| `MMConversationTests/BailianTextLLMProviderTests.swift` | 正例 | 实时 `wss://` 同域推导、`https://` 基址拼接、`makeRequest`、HTTP 200 解析与遥测 | `wss://example.invalid/` → `https://example.invalid/compatible-mode/v1/chat/completions`；含端口 `wss://example.invalid:8443` 保留端口；body 顶层键集合精确为 `{"model","messages","response_format","enable_thinking"}` 且 `enable_thinking == false`；返回 `Data` 与 `choices[0].message.content` 逐字节相等；遥测精确记录 `httpStatus == 200`、`promptTokens`、`completionTokens`、`totalTokens`、`hasReasoningContent == false`、`localEstimatedTokens` |
| `MMConversationTests/BailianTextLLMProviderTests.swift` | 边界 | 非法 `wss` 基址（空串、`http://`、`https://`、含路径 `/api-ws/v1/realtime`、含 `?`/`#`、含 userinfo、含空白/控制字符）、空/含空格 `memoryModelName`、空密钥、`usage` 中 Bool/负数/缺失 | 精确抛出对应 `BailianTextLLMConfigurationError`；`errorDescription` 不含任何测试密钥；`usage` 含 Bool `true` 时解析为 `nil` 而非 `1` |
| `MMConversationTests/BailianTextLLMProviderTests.swift` | 异常反例 | 非 200 HTTP（400/401/403/404/429/500/418）、损坏 JSON envelope、空 `choices`、非字符串 `content`、传输失败、手动时钟超时、外部 `Task.cancel()` | 非 200 与传输失败精确抛 `TextLLMError.unavailable` 且遥测含精确 `failureCategory`（不含服务器 error body 哨兵串与 API Key）；损坏信封/缺 `content` 精确抛 `TextLLMError.invalidResponse`；手动时钟推进至 `timeout` 取消底层传输并精确抛 `TextLLMError.timedOut`；外部取消精确抛 `CancellationError` 且遥测为 `.cancelled` |
| `MMConversationTests/BailianTextLLMProviderTests.swift` | 正例 + 隔离 | `ProviderRegistry.makeTextLLMProvider` 全分支 | `bailian-realtime` + 有效 `memoryModelName` + 密钥 → 返回 `BailianTextLLMProvider`；`memoryModelName == nil` 或空白 → 返回 `nil` 且不抛错；`mock-realtime`（即使填了 `memoryModelName`）→ 返回 `nil` 且不抛错；`bailian-realtime` + 非空 `memoryModelName` 缺主密钥 → 抛 `ProviderRegistryError.missingPrimarySecret(driverID: "bailian-realtime")`；`.emotionalTTS` role → 抛 `roleMismatch`；未知驱动 → 抛 `driverNotFound` |
| `MMMemoryTests/MemoryMaintenanceTests.swift` | 正例 + 边界 | v12 非 rolling/rolling system 与动态 per-key checklist | 非 rolling 含 `compact-contract-v12` 规则、已过滤过时事实、对活跃事实生成带 `（当前已知：...）` 及 city/study key 提示的 checklist；rolling 使用 `本轮只需要 summary` 且不含 checklist；无活跃事实时非 rolling 亦不附 checklist |
| `MMMemoryTests/MemoryMaintenanceTests.swift` | 异常反例 + 失败安全 | summary 前后空白 trim、category 大小写、含换行 key 丢弃、content 换行折叠、rolling 非空 facts 忽略、双次非法 JSON/超长 summary 零写入、`recoverPending` 遇 `.unavailable`/`.timedOut` 早停 vs 遇 `.invalidExtraction` 继续 | `summary` 落盘已 trim；`" Preference "` 归一为 `"preference"`；含 `\n` 的 key 被丢弃；rolling 响应带 facts 时 `store.memoryFacts()` 仍为空且 `isSummarized == false`；3 条 pending 中第 1 条 `.unavailable` 时总调用数精确为 `1` 且 `stoppedEarlyDueToProviderFailure == true`；3 条 pending 中第 1 条双次 `.invalidExtraction` 时总调用数精确为 `4`（2+1+1）且后 2 条均提交成功 |
| `MMMemoryTests/FactMergerTests.swift` | 边界 + 兼容回归 | category 大小写/空白、非法控制字符 key 丢弃、content 换行折叠、多条同 key 活跃旧记录同时过时、既有 `obsolete` 优先/同 key 后胜/历史不复活 | 全部边界输出与精确条数/字段逐项断言，既有两条测试零回退 |
| `MMMemoryTests/SessionContextBuilderTests.swift` | 校准回归 | 真实 `Persona.loadBundled().makeInstructions()` + 满载 facts/summaries/recentTurns + 情绪预算 `100` / `150` / `500` 三档 | 每档均精确满足 `facts <= 500`、`summaries <= 500`、`mood <= budget.mood`（且 `mood > 0` 完整保留）、`recentTurns <= 300`、`persona == TokenEstimator().estimate(persona)`、同输入两次调用结果逐字相等 |
| `MMConversationTests/MemoryTextProbeTests.swift` | 单源一致 + 兼容回归 | `.production` 与 `.compactContractV12` 单源一致 + 15 个历史变体 hash 回归 | `.production` 对 P5/P6/P7 生成的 `system`、`user`、`promptSHA256Prefix` 与 `.compactContractV12` 完全相等（P5=`1cd1907998d83ed3`、P6=`886da123f2a388eb`）；`.mergeAware` 至 `.compactContractV11` 全部 15 个历史变体 P5/P6 SHA256 与既有冻结值逐一相等；`responseFormat()` 与 `BailianTextLLMProtocol.memoryExtractionResponseFormat()` JSON 字节相等 |

> **因 v12 正式晋升与旧 Mock 删除而预批准同步调整的既有测试清单（仅限以下 4 处，其余既有测试严禁放宽或改写）**：
> 1. 删除 `Packages/MiniMateKit/Tests/MMConversationTests/MockTextLLMProviderTests.swift`（随 `MockTextLLMProvider.swift` 删除）。
> 2. `Packages/MiniMateKit/Tests/MMMemoryTests/MemoryMaintenanceTests.swift:294`：原断言期望活跃事实 `active` 下 user 不含 checklist → 更新为断言包含 v12 `【已知事实 key 检查】` 及 `- active（当前已知：活动事实）：...`；`:230` 同步补充 `!contains("本轮只需要 summary")`。
> 3. `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift:466-467`：原断言 rolling 含旧后缀 `"仅生成summary，facts与obsolete为空"` → 更新为断言含 `"本轮只需要 summary"` 与 `"facts 必须是空数组"`。
> 4. `Packages/MiniMateKit/Tests/MMConversationTests/MemoryTextProbeTests.swift:928-1185, 1341-1403`：原断言 `.production` 为旧 4 规则 hash（`f06c3e61037a0dad` / `2744775bf8ebf35a`）且拿 `.production` 作为历史变体比较基准 → 更新 `.production` 预期 hash 为 v12（`1cd1907998d83ed3` / `886da123f2a388eb`），并让历史变体测试改以 `MemoryMaintenance.baseUserPrompt(...)` 与 `MemoryTextPromptVariantRules.legacyPreV12System` 为基准（15 个历史变体自身冻结 hash 100% 保持原值不变）。

#### 7.2 离线完整门禁命令清单
```bash
# 1. 目标单测
cd Packages/MiniMateKit
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox --filter 'CredentialStore|ProviderProfileStore|BailianTextLLMProviderTests|ProviderInfrastructureTests|MemoryMaintenanceTests|FactMergerTests|SessionContextBuilderTests|MemoryFoundationTests|MoodTrendTests|MemoryTextProbeTests'

# 2. 全量 Swift Package 测试（8 个 target）
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift test --disable-sandbox

# 3. mm-probe CLI 构建验证
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
  swift build --disable-sandbox --product mm-probe

# 4. iOS 单模块条件编译（验证 #if os(iOS) 分支与包内无越界依赖）
xcodebuild -scheme MMMemory -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 5. App Debug & Release 无签名模拟器串行构建（回到仓库根目录）
cd /Users/hzjconan/workspace/mini-mate
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-s2-debug \
  build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-m3-s2-release \
  build CODE_SIGNING_ALLOWED=NO

# 6. 静态架构红线、旧 Mock 零残留与工作区卫生校验
grep -rn "MMProbe" App/ && exit 1 || true
grep -rnE "MockTextLLMProvider|MemoryMock-v1|isMemoryMock|importMemoryDemo|MemoryDemoProvider" App/ Packages/ && exit 1 || true
grep -rn "maas\.aliyuncs\.com" App/ Packages/MiniMateKit/Sources/MMConversation/ Packages/MiniMateKit/Sources/MMMemory/ && exit 1 || true
grep -rn "compatible-mode/v1" App/ Packages/MiniMateKit/Sources/MMMemory/ && exit 1 || true
grep -rnE "sk-[A-Za-z0-9_-]{12,}" App/ Packages/MiniMateKit/Sources/ && exit 1 || true
git diff --check
git status --short
```

#### 7.3 真机验收矩阵（用户真机执行，用于收口 T017 真实部分、T021 与 SC-001/SC-002/SC-003）

> 以下步骤由用户在真机（参考设备 iPhone 16 Pro Max）自行部署并操作；agent 严禁擅自读取设备/环境配置。

1. **旧配置兼容与无记忆模型优雅降级（Debug 构建部署：`./scripts/deploy-ios.sh`）**：
   - 使用设备上既有的「实时语音理解」配置（尚未填写 `记忆整理文本模型`），直接进入形象页发起 1 轮真实语音对话并正常停止。
   - **验收标准**：旧配置正常加载无报错弹窗，对话与 TTS 正常工作；打开对话调试面板确认：记忆模型显示 `<配置名>（未填记忆模型）`，状态为 `未配置记忆模型（仅记录对话）`，`已保存轮次` 计数 +1 且显示正确转写与答复，旧 Mock 标识与演示按钮已彻底消失。
2. **编辑已有配置补填记忆模型并热生效（免重填 API Key）**：
   - 进入「设置 > 实时语音理解（对话大脑）」，对现有百炼配置点击 **编辑**，确认既有配置名称、Endpoint、实时模型名与 Keychain 状态均完整回显；在“记忆整理文本模型”栏填入 `qwen3.8-flash`（**不修改 API Key 栏**）并点击 **保存**（不重启 App）。
   - 确认设置页该配置行显示 `记忆模型：qwen3.8-flash`；返回形象页并打开对话调试面板。
   - **验收标准**：无需重启、无需重填密钥即自动补齐刚才第 1 步的 pending 会话；`memoryLastCallDiagnostic` 显示 `HTTP 200`、真实 `ms`、`L / T / L-T / C` 且 `reasoning=no`，无密钥或原文泄漏。
3. **SC-001 跨会话记住事实 + 事实更新不复述旧事实 + 过时失效**：
   - 准备 **10 条**互不重叠的个人信息（包含至少 1 条后续会被正向更新的事实如城市/考试时间/宠物名、1 条后续会被明确否定停止的习惯事实如不吃辣/不晨跑、及若干基础偏好/宠物/事件），分散在 **3 次独立自然会话**（每次结束后离开形象页或等待调试面板显示 `已整理`）中说出；其中在第 2/3 次会话中更新其中 1 条并否定其中 1 条。
   - 强杀 App 重新启动（验证磁盘持久化），开启 **第 4 次新会话** 逐项提问这 10 条信息。
   - **验收标准**：
     - 正确回忆 **≥ 8 / 10**；
     - 被正向更新的事实按新值回答、不再把旧值当作现状（调试面板只读事实列表可见旧条带 `[过时]`、新条活跃）；
     - 被明确否定的事实不再被当作当前习惯提起（调试面板旧条带 `[过时]`）。
4. **SC-002 摘要与事实抽取时效（≤ 60 s）与退后台/前台恢复**：
   - 记录上述 3 次会话及额外 2 次会话（至少 5 次真实 `final` 整理）从会话结束到调试面板显示 `已整理（X.X s）` 的端到端耗时，计算 **p50 / p90 / max**。
   - 执行 1 次“说完直接切后台”测试，等待约 10 s 切回前台；再执行 1 次“断网结束会话 → 切回在线前台”测试。
   - **验收标准**：在线整理耗时全部 **≤ 60 s**（目标常态 1–6 s）并记录 p50/p90；退后台 `beginBackgroundTask` 期间可正常完成或被挂起时保留 pending 并在切回前台自动补齐、无崩溃无重复事实；断网会话不阻塞对话且联网回前台后自动补齐。
5. **SC-003 上下文预算、情绪滑块与 Token 校准闭环**：
   - 在 Debug 面板观察 `memoryPersonaDiagnostic` 与 `memoryContextDiagnostic`（满载事实/摘要/情绪下各段均不超预算），分别将「情绪段本地预算」滑块拖至 `100`、`150`、`500`：确认拖动期间**零重连、零模型调用**，手动重连/新会话后采用新预算，强杀重启后复位 `150`。
   - 汇总全部真实整理调用中 Debug 面板记录的 `L`（本地估算）、`T`（实测 `prompt_tokens`）、`L - T` 与 `C`（`completion_tokens`），核验是否存在任何低估（预期 `L >= T` 恒成立，且 `completion_tokens` 远低于窗口余量）。
   - 若条件允许，验证一次连续 20 轮或手动触发断线重连，确认仅重建会话连接、逻辑会话 ID 不变、rolling 摘要不污染 facts。
6. **Release 构建回归核验（`./scripts/deploy-ios.sh --configuration Release`）**：
   - 切换 Release 构建启动 App，确认：无 Debug 面板与情绪滑块，但先前在生产库积累的真实记忆在 Release 新会话中同样可被小瓜记住，且 Release 结束后继续正常完成真实整理。

---

### 8. 项目附加产出要求

> **注意**：仅在用户完成 §7.3 真机验收并明确确认验收进入收口时，一并落盘以下文档同步（验收前严禁勾选 `tasks.md`）：
- `specs/004-m3-memory-offline/tasks.md`：更新 T017 备注并勾选 T021，更新 Phase 3 Checkpoint 为 US1 真机验收通过。
- `specs/004-m3-memory-offline/research.md`：回填实测结果表（SC-001 正确数/10、SC-002 p50/p90/max、SC-003 真实 `L vs T` token 校准与 output tokens 观察、Release 回归结论）。
- `specs/004-m3-memory-offline/quickstart.md`：更新第二节为真实生产记忆验收步骤，移除旧 Mock 库与“第二阶段本轮不执行”表述，勾选 SC-001 / SC-002 / SC-003。
- `specs/004-m3-memory-offline/contracts/memory-extraction.md`：同步生产 `system`/`user` prompt 为 `compact-contract-v12` 与滚动 summary-only 契约，移除“Mock 与隔离”小节并更新为现行生产状态。
- `specs/004-m3-memory-offline/contracts/session-context.md`：更新情绪滑块段落，移除 `isMemoryMock` 与 Mock 隔离库旧表述。
- `specs/004-m3-memory-offline/plan.md`：更新项目结构表（`MockTextLLMProvider.swift` → `BailianTextLLMProvider.swift`）与 Constitution Check 段落。
- `docs/CODEBASE_MAP.md`：同步第 1、3、5 节（`ProviderProfile.memoryModelName`、`HTTPDataTransport`、`BailianTextLLMProvider`/`RealtimeTextLLMCapableDriver`、删除 `MockTextLLMProvider`、替换第 5 节为 US1 生产记忆链路）。
- `docs/HANDOFF_LEDGER.md`：清理 `[004 US1 第二阶段/probe]` 与 `[004 US1 第一阶段]` 旧待办，登记本次 US1 第二阶段生产收口契约变更。
- `docs/tech-selection.md`：仅若真机实测推翻既有选型/预算假设时同步修订（否则不动）。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件；
  3. 需要改写 §7.1 预批准清单之外的任何既有测试预期断言；
  4. 需要放宽安全、只读、模块依赖或隐私红线（包括擅自发起真实云端调用或读取用户本地厂商配置）；
  5. 实测发现新的编译器、SwiftData 或系统框架阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

---

## 独立复审闭环摘要

- **复审轮次与结论**：2 轮一致通过（阻断项清零；遗留 1 项低优先级非阻断备忘）
- **实现 / 复审通道**：实现为隔离单节点 `implementer`（`Gemini 4 Neon (Medium)`，改动 > 8 文件）；复审为标准档独立只读 `reviewer`（`Gemini 4 Neon (High)`）
- **Round 1（3 阻断 + 2 非阻断）**：① `AppComposition` `memoryRecoveryTask` 缺少令牌导致热重载后旧任务 `defer` 清空新句柄与保活；② `scheduleFinalMemory` 与退后台 20 s / expiration handler 缺少实例/世代校验；③ `BailianTextLLMProviderTests` 缺少空密钥、`timeout <= 0`、传输错误反例与 `cancelledCount == 1` 真实断言；采纳 `elapsedMs.isFinite` 防御。
- **Round 2（0 阻断，通过）**：上述 3 项阻断与 1 项非阻断全部根因修复并验证通过；保留 1 项备忘（内外层均 30 s 超时导致真实 30 s 超时时 Debug 遥测可能记为 `失败(cancelled)`，对外仍正确抛 `TextLLMError.timedOut`）。
- **最终门禁实测（@implementer 与 @reviewer 双重验证）**：`swift test` **505 项 / 52 suites** 全绿、`mm-probe` 构建通过、`MMMemory`/`MMConversation` iOS 构建通过、App Debug & Release 模拟器构建通过、静态架构红线与旧 Mock 零残留扫描全过。
