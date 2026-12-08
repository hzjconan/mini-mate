# 003-m2-voice-conversation Phase 3b 云端驱动接入与实测执行单

> **状态**：已验收收口（003 M2 已完成）
> **Git 基线**：`main` @ `40e0d62`（Phase 3a 底座与本执行单初版已提交）
> **适用范围**：`003-m2-voice-conversation` Phase 3b（US1 / M2a 云端实时大脑与情感 TTS 接入、离线测试、联网实测与选型回写）
> **本版修订原因**：用户在 Stage A 调研完成后调整了范围与配置策略：只做主力 A 组合；不要求隐藏厂商名；所有云端连接参数均由用户配置提供。

---

## 0. 本轮用户拍板变更（最高优先级，覆盖旧版冲突表述）

1. **主力优先、单家验证路径**：Stage B 只先实现并实测主力组合：
   - 实时大脑：阿里百炼 Qwen realtime，driverID `bailian-realtime`；
   - 情感 TTS：火山豆包语音合成 3.0，driverID `doubao-tts`。
   若两者均通过 V4–V7 门禁，则 Phase 3b 完成，**不再实现智谱 / MiniMax 备选驱动**。若任一主力方案在核心门槛失败，立即停步整理证据报回，由用户决定是否启用备选或调整方案。
2. **规格范围正式收窄**：原 `FR-003` / `SC-001` 中“至少两家国内厂商实测”的要求与本次单家验证决策冲突。实施时必须在 Step B0 先把 `specs/003-m2-voice-conversation/spec.md` 修订为“至少完成主力国内厂商实测；备选厂商仅在用户后续拍板后接入”，并同步调整后续验收口径。
3. **云端连接参数用户化**：云端驱动不得内置真实厂商默认 endpoint、模型名或音色 ID 作为静默兜底。运行时必须使用：
   - `ProviderProfile.customEndpoint`；
   - `ProviderProfile.modelName`；
   - TTS 的 `ProviderProfile.voiceID`。
   缺失时必须在发起网络连接前抛出清晰的 `unsupportedConfiguration` / `invalidConfiguration` 类错误。`customEndpoint` 的语义是**用户提供的服务基址**（scheme + host，可包含 WorkspaceId 这类用户级 host 信息），驱动负责拼接自身协议固定路径与 query；model/voice 不从 endpoint 中解析或复制。`mm-probe` 必须通过 `--endpoint`、`--model`、`--voice`（按角色适用）显式传入。
4. **厂商信息无需隐藏**：`driverID`、类型名、变量名、日志、调试文案与仓库文档可以出现真实厂商/模型名，不做伪脱敏。此豁免**不适用于密钥、鉴权头值和个人音频载荷**；这些仍必须严格脱敏/不入库。
5. **本地测试槽位**：用户本机终端环境变量沿用中性槽位 `MM_REALTIME_A_KEY` 与 `MM_TTS_A_KEY`；它们只供 `mm-probe --key-env` 使用，不进入 App，也不需要写入仓库。`MM_REALTIME_B_KEY` / `MM_TTS_B_KEY` 当前不需要配置。
6. **情绪映射 Schema 修正**：`TTSEmotionMapping` 彻底移除 `voice` 字段；运行时音色唯一事实源是 `ProviderProfile.voiceID`。当前映射只是驱动级默认情绪参数表；未来多套调音方案应通过独立的 `VoiceTuningPreset` 模型演进。
7. **endpoint 语义**：`customEndpoint` 是用户提供的**服务基址**，驱动负责拼接协议固定路径/query；model/voice 不从 endpoint 中解析或复制。用户已有目标 doubao `voiceID`，本阶段不做候选音色海选。

> “所有与厂商交互的参数”在本执行单中特指连接级配置：endpoint、model、voice 与凭证。协议常量、音频格式、控制事件名和情绪参数属于驱动实现或校准产物，不要求用户在设置页逐项填写。

> 注：桌面调研文档仅保存会话 context，**不是实现依据**。实现只能依据仓库规范、本执行单、契约、官方文档与 App/CLI 的真实用户配置。

---

## 1. 红线声明（全程适用，绝对不可突破）

1. **开发 / Debug 隐私红线（来自 `AGENTS.md`）**：严禁擅自读取用户本机或环境变量中已配置的其他模型厂商信息（连厂商名称都不行）；确需读取时必须每次先向用户说明原因并获得明确同意。本轮已获用户确认的仅限上述两个主力方案及 `MM_REALTIME_A_KEY` / `MM_TTS_A_KEY` 两个槽位名。
2. **密钥安全红线（宪章 VII / RS-1）**：API Key 与副凭证只允许通过当前终端环境变量传给 `mm-probe`（如 `--key-env MM_REALTIME_A_KEY`），严禁写入仓库、代码、日志、错误消息、命令行明文参数或测试夹具。所有错误文本必须经过 `SecretRedactor.sanitizedErrorMessage` / `SecretRedactor.redact` 清洗。
3. **个人声音隐私红线**：`Assets/voice-samples/*.wav` 含用户个人声音，严禁 `git add` 提交、严禁写入 JSONL 测试夹具、严禁上传至非用户拍板的目标测试接口。
4. **零第三方依赖与架构红线（宪章 IV / VI）**：仅使用 Apple 系统框架（`URLSession` WebSocket/HTTP、`AVFoundation`、系统 `zlib`）与仓内现有模块；云端 URL、鉴权与协议帧细节必须完全收敛在对应驱动实现内部；Swift 6 严格并发；引用 `MMCore` 时钟必须显式写 `any MMCore.Clock`。
5. **流程红线**：实施完成后向用户汇报验收前，必须先按 `task-review-loop` skill 完成独立只读复审闭环；未经用户明确确认验收，不得勾选 `tasks.md`、不得 `git commit`、不得 `git push`。

---

## 2. 任务目标与已完成 Stage A 结论

### 2.1 本次任务

完成 Phase 3b 的主力云端驱动闭环：

- 实现并注册 `bailian-realtime` 与 `doubao-tts`；
- 编写离线确定性测试与脱敏协议夹具；
- 使用用户本机环境变量完成联网冒烟、9 样本语气测试、TTS 8 情绪试听与 V4–V7 指标记录；
- 将实测结论回写到 `research.md` 与契约附录；
- 若主力组合通过，则不实现备选驱动。

### 2.2 Stage A 已完成调研结论（已由用户拍板）

| 角色 | 主力实现 | driverID | 本地 Key 槽位 | 关键风险 |
|---|---|---|---|---|
| 实时大脑 | 阿里百炼 Qwen realtime | `bailian-realtime` | `MM_REALTIME_A_KEY` | endpoint 含用户 WorkspaceId，必须由用户配置；需实测 text-only、VAD、取消、输入转写与情绪字段 |
| 情感 TTS | 火山豆包语音合成 3.0 | `doubao-tts` | `MM_TTS_A_KEY` | 情绪标签闭集与音色能力需实测；需实测首包延迟、字级 alignment、取消语义 |

调研期曾比较智谱 realtime、MiniMax TTS、阶跃星辰、百度、讯飞等候选；本阶段不再实现备选，除非主力实测失败后用户再次拍板。

### 2.3 Stage B 启动硬门禁

只有满足以下门禁，才允许进入对应步骤：

1. 开始 Step B0 前：用户已明确确认本修订版执行单，并已明确回复 `MM_REALTIME_A_KEY` 与 `MM_TTS_A_KEY` 已在当前终端导出（不要求、也绝不允许贴出 Key 值）；
2. 开始 Step B3 联网冒烟前：用户已准备好四项非敏感连接配置：realtime 服务基址（含 WorkspaceId host）、realtime model、doubao 服务基址/模型 ID、doubao voiceID。

---

## 3. 现状锚点（实施前必须阅读源码核实）

| 锚点 | 位置 | 用途 |
|---|---|---|
| `RealtimeTextSession` / `RealtimeOutput` / `RealtimeError` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/RealtimeTextSession.swift` | 实时大脑统一协议 |
| `RealtimeSessionDriver` / `RealtimeSessionAuditable` | `Packages/MiniMateKit/Sources/MMConversation/Registry/RealtimeSessionDriver.swift` | 实时驱动注册与审计接口 |
| `DriverBuildContext` | `Packages/MiniMateKit/Sources/MMConversation/Registry/DriverBuildContext.swift` | 注入 clock、WebSocket/HTTP transport、emotion mapping override |
| `ProviderProfile` / `ProviderCredentials` | `Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift` | 用户配置与凭证输入模型 |
| `ProviderRegistry` | `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift` | 按 `driverID` 注册/枚举/解析驱动 |
| `BuiltInMockDrivers` | `Packages/MiniMateKit/Sources/MMConversation/Registry/BuiltInMockDrivers.swift` | 新驱动单点注册位置 |
| `FakeRealtimeTextSession` / `MockRealtimeProtocol` | `Packages/MiniMateKit/Sources/MMConversation/Realtime/FakeRealtimeTextSession.swift` | 状态机、纯协议解码器、取消与 deinit 清理范本 |
| `TTSProvider` / `TTSError` | `Packages/MiniMateKit/Sources/MMConversation/TTS/TTSProvider.swift` | 情感 TTS 统一协议 |
| `FakeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/TTS/FakeTTSProvider.swift` | TTS 取消线性化与持锁 yield 范本 |
| `TTSEmotionMapping` / `EmotionParameterSet` | `Packages/MiniMateKit/Sources/MMConversation/TTS/EmotionMapping.swift` | 情绪参数映射；缺失情绪回退 `.neutral` |
| `WebSocketTransport` / `HTTPStreamingTransport` | `Packages/MiniMateKit/Sources/MMConversation/Transport/` | 所有网络 I/O 必须经此注入 |
| `RecordingWebSocketTransport` / `FixtureFrameRecord` | `Packages/MiniMateKit/Sources/MMConversation/Transport/FixtureRecordingTransport.swift` | 脱敏夹具录制与回放 |
| `SecretRedactor` | `Packages/MiniMateKit/Sources/MMConversation/Transport/SecretRedactor.swift` | 密钥/鉴权值清洗 |
| `PCMConverter` / `PCMByteAligner` | `Packages/MiniMateKit/Sources/MMAudio/` | 采样率转换与奇数字节对齐 |
| `ProbeRunner` / `ProbeArguments` | `Packages/MiniMateKit/Sources/MMProbeCore/` | `mm-probe` 如何读取 `--endpoint`、`--model`、`--voice`、`--key-env` |

### 3.1 环境与协议接入陷阱（实施时不得忽略）

1. **Swift Clock 命名冲突**：引用时钟必须显式写 `any MMCore.Clock`，不要裸写 `any Clock`。
2. **沙盒测试缓存**：受限沙盒中 `swift test` 若因 ModuleCache 不可写失败，使用 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
3. **SwiftPM 资源布局**：`MMConversation` 的 `.process("Resources")` 会扁平化资源，`tts-emotion-<driverID>.json` 必须经 `TTSEmotionMapping.loadBundled(for:)` 加载；测试 `Fixtures` 是 `.copy`，加载时保留 `subdirectory: "Fixtures"`。
4. **`ProbeRunner` 输入约定**：实时链路统一将 WAV 转为 16 kHz Int16 mono 并分块 `send(_:)`，随后追加 `--silence-ms` 静音触发服务端 VAD；若厂商协议要求其他采样率，驱动内部必须用 `PCMConverter` 流式转换，不得修改 `ProbeRunner`。
5. **首字耗时与 V4 统计依赖**：`ProbeRunner` 只有收到 `.speechEnded` 与 `.textDelta` 才计算首字耗时，只有会话遵守 `RealtimeSessionAuditable` 才统计 `unexpectedAudioCount`。
6. **夹具录制盲区**：`RecordingWebSocketTransport` 默认过滤 `.binary` 上行帧，但 `.text` 帧只按已知音频关键词过滤。录制后必须人工+脚本检查 JSONL；若厂商上行音频字段未被过滤，立即停工上报，严禁把个人音频 base64 留在仓库。
7. **HTTP 流限制**：`HTTPStreamingTransport` 只适合 UTF-8 行流（SSE/NDJSON），不能读取原始二进制 PCM/MP3 流。若协议必须原始二进制 HTTP 流，按 §8 停工上报。
8. **PCM 对齐**：流式 16-bit PCM 的奇数字节跨帧必须经 `PCMByteAligner`，否则会采样错位。
9. **情绪映射 Schema（本版修订）**：Step B0 会将 `TTSEmotionMapping` 修为仅含 `driverID` 与 `map`，彻底移除 `voice` 字段；`map` 至少含 `neutral`，键只允许 8 种 `EmotionTag`：`happy`、`gentle`、`sad`、`surprised`、`shy`、`playful`、`concerned`、`neutral`。运行音色以 `profile.voiceID` 为唯一网络请求来源。
10. **注册表测试兼容**：新增默认驱动后，`ProviderInfrastructureTests` 对默认驱动列表的精确相等断言应改为包含断言；不得削弱重复 ID、错 role、缺凭证、未知驱动等安全断言。

---

## 4. Goals / Non-Goals

### 4.1 Goals

- 落地 `bailian-realtime` 实时驱动、`doubao-tts` 情感 TTS 驱动与注册表条目。
- 云端 endpoint/model/voice 全部来自用户配置或 CLI 参数，不做内置静默兜底；endpoint 是服务基址，协议路径/query 由驱动拼接。
- 修正 Phase 3a 的 `TTSEmotionMapping` Schema：移除 `voice` 字段，避免与 `profile.voiceID` 形成双事实源。
- 通过离线 fixture 回放与 mock transport 测试验证协议解析、错误映射、取消、防挂起、V4 审计和 TTS-1–TTS-6。
- 完成真实联网实测并回写规格/研究/契约文档。

### 4.2 Non-Goals

- 不实现 US2 对话引擎、收音链路、播放链路或方案 C。
- 不实现智谱 / MiniMax 备选驱动，除非主力失败后用户另行拍板。
- 不修改 `MMSecurity`、设置页或 `MMProbeCore` 的既有参数模型；现有 `customEndpoint` / `modelName` / `voiceID` 已足够。
- 不引入第三方依赖。
- 不在本阶段动态加载驱动；驱动仍是编译期注册进 `ProviderRegistry` 的实现。
- 不实现完整的商业化多调音方案系统。当前 `TTSEmotionMapping` 只是驱动级默认情绪参数表；未来若需多套“音色 + 情绪参数”方案，应引入独立的 `VoiceTuningPreset` 概念，而不是恢复 `mapping.voice` 作为运行时音色来源。

---

## 5. 实施契约

### 5.1 用户配置参数化契约（本版新增，优先级高于旧文案）

通用 endpoint 规则：

1. `customEndpoint` 是**服务基址**：必须是 `wss` URL，path 为空或仅为 `/`，不得带 query/fragment；允许 host 中包含用户级信息（如阿里 WorkspaceId）。云端驱动不得接受 `ws` 明文连接；
2. 驱动负责把该基址拼接成协议要求的完整连接 URL；固定协议路径/query 属于驱动实现细节，不视为厂商默认 endpoint 兜底；
3. 若用户误填包含协议路径、model query、voice 路径段或 fragment 的 URL，驱动必须前置报配置错误，不得猜测、覆盖或静默兼容；
4. mock 驱动不受上述云端参数要求限制。

云端实时驱动：

1. `profile.customEndpoint` 必须存在且符合上述服务基址规则；缺失或非法时在 `makeSession` / `connect` 前抛 `RealtimeError.unsupportedConfiguration`；
2. `profile.modelName` 必须非空；缺失时抛 `RealtimeError.unsupportedConfiguration`；
3. 对 `bailian-realtime`，用户填写的基址形如 `wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com`（或用户选择的其他地域业务空间基址）；驱动拼接固定路径 `/api-ws/v1/realtime`，并用 `profile.modelName` 百分号编码后生成 `model` query；
4. endpoint 中不得预先包含 `model` query；model 的唯一事实源是 `profile.modelName`。

云端 TTS 驱动：

1. `profile.customEndpoint` 必须存在且符合上述服务基址规则；缺失或非法时在 `makeProvider` / 首次合成前抛 `TTSError.invalidConfiguration`；
2. `profile.modelName` 必须非空，因为 doubao 双向流式协议存在 `model_id` 字段；驱动不得使用协议默认模型作为静默兜底；
3. `profile.voiceID` 必须非空，且网络请求中的音色必须始终等于该值；
4. 对 `doubao-tts`，用户填写的基址形如 `wss://voice.cn-beijing.volces.com`；驱动将 `profile.voiceID` 作为**单个路径段**百分号编码后拼接 `/api/v3/text-to-speech/{voice_id}/streaming-input`；
5. Step B0 后的 `TTSEmotionMapping` 不含 `voice` 字段；音色唯一事实源是 `profile.voiceID`。

### 5.2 `bailian-realtime` 最小接入契约

- 新文件：`Packages/MiniMateKit/Sources/MMConversation/Realtime/BailianRealtimeSession.swift`。
- 对外注册类型建议命名 `BailianRealtimeDriver`，`driverID == "bailian-realtime"`；实现协议 `RealtimeSessionDriver`。
- 会话类型实现 `RealtimeTextSession` 与 `RealtimeSessionAuditable`。
- 网络必须经 `context.webSocketTransport`；严禁裸建 `URLSession`。
- 建连配置显式请求只输出文字；若服务端仍下发音频事件/音频载荷，递增 `unexpectedAudioEventCount`，不得误发 `.textDelta`。
- 服务端语音开始/结束、流式文字增量、回答完成、用户转写分别映射为 `.speechStarted`、`.speechEnded`、`.textDelta`、`.responseDone`、`.userTranscript`。
- 上行音频按官方要求编码与分帧；若采样率不匹配，必须复用 `MMAudio.PCMConverter` 流式重采样，`clearInputBuffer()` / `close()` 时 reset。
- `cancelResponse()` 与 `clearInputBuffer()` 必须发送厂商协议要求的精确控制帧。
- 必须拆出纯函数/纯类型解码器，可将 `[FixtureFrameRecord]` 离线回放为 `[RealtimeOutput]`、`unexpectedAudioCount` 与 `ignoredTypes`。
- HTTP 401/403 映射 `.authFailed`，429 映射 `.rateLimited`，配置拒绝映射 `.unsupportedConfiguration`；错误文本必须清洗密钥。
- 未识别消息类型忽略并只低级别记录类型名，不记录内容与音频。
- 未 `connect` 或已 `close` 后调用 `send(_:)` 必须抛 `RealtimeError.notConnected`。
- 非正常断线必须以 `RealtimeError.network(...)` 终止 output；`close()` / `deinit` 必须取消接收 Task 并 finish 输出流，严禁悬空。

### 5.3 `doubao-tts` 最小接入契约

- 新文件：`Packages/MiniMateKit/Sources/MMConversation/TTS/DoubaoTTSProvider.swift`。
- 对外注册类型建议命名 `DoubaoTTSDriver`，`driverID == "doubao-tts"`；实现 `TTSProviderDriver`。
- Provider 实现 `TTSProvider`；网络必须经 `context.webSocketTransport` 或 `context.httpTransport`。
- 情绪映射优先级：`context.emotionMappingOverride` > `TTSEmotionMapping.loadBundled(for: "doubao-tts")` > 驱动内置通用兜底映射；但音色始终以 `profile.voiceID` 为准。
- 新资源：`Packages/MiniMateKit/Sources/MMConversation/Resources/tts-emotion-doubao-tts.json`，顶层键遵守 Step B0 后的新 Schema（`driverID` / `map`），覆盖 8 种 `EmotionTag` 或至少含 `neutral`；不支持的情绪就近映射并自动回退 neutral。该资源只是驱动级默认情绪参数表，不是未来多调音方案 preset。
- 若情绪通过 inline tag 控制，驱动必须在不改变用户可见句子的前提下组装协议文本，确保标签不被朗读成正文；具体标签集合按官方文档与试听校准。
- 流式 PCM 字节必须经 `PCMByteAligner` 对齐；首块有效音频立即 yield，不等整句完成。
- 字词级 alignment/timestamp 若可用，透传为 `AudioChunk.marks`；无则为空数组。
- 空句 trim 后为空时直接产出 0 块，不发起网络请求。
- 取消线性化强约束：参照 `FakeTTSProvider.swift` 在锁内确认未取消再 yield；`cancelAll()` 与 `deinit` 原子移除活动流、取消网络任务/关闭连接并 finish，确保 `cancelAll()` 返回后已取消流绝不再产出音频块。
- 上游失败以 `TTSError.synthesisFailed` 或 `.invalidConfiguration` 结束，错误文本不得含密钥。

### 5.4 注册与保留规则

- 在 `ProviderRegistry.makeDefault()` 注册 `BailianRealtimeDriver` 与 `DoubaoTTSDriver`。
- `ProviderInfrastructureTests.swift` 中默认驱动数量/列表断言可改为“包含”语义，但不得削弱重复 ID、错 role、缺凭证、未知驱动等既有守卫测试。
- 若任一主力实测失败，不删除代码前必须先把证据写入 `research.md` 并向用户报回；是否保留失败实验代码由用户拍板。
- 若主力通过，不额外实现备选驱动；`research.md` 明确说明本阶段仅保留主力组合是个人单用户范围内的有意收窄。

---

## 6. 原子化施工步骤

### Step B0：修订规格验收口径与情绪映射 Schema（不写云端驱动）

改动文件：`specs/003-m2-voice-conversation/spec.md`、`specs/003-m2-voice-conversation/contracts/tts-provider.md`、`Packages/MiniMateKit/Sources/MMConversation/TTS/EmotionMapping.swift`、`Packages/MiniMateKit/Tests/MMConversationTests/FoundationalTests.swift`

1. 规格收窄：
   - 将 `FR-003` 从“至少评估两家国内厂商”修订为“至少完成一家主力国内厂商的接入与实测；若主力未达标，停步并由用户拍板是否启用备选”；
   - 将 `SC-001` 从“包含至少两家国内厂商的 V4–V7 实测数据”修订为“包含主力国内厂商的 V4–V7 实测数据；备选厂商仅在用户后续拍板接入后补测”；
   - 修订理由写明：当前产品仅用户本人使用，为降低开发与账号成本，本阶段采用主力优先单家验证路径。
2. 情绪映射 Schema 修正（用户已明确拍板）：
   - 从 `TTSEmotionMapping` 中移除 `voice` 字段与 `emptyVoice` 校验/错误分支；
   - JSON 顶层仅保留 `driverID` 与 `map`；
   - 更新 `FoundationalTests` 中 mapping round-trip、空 voice 校验等相关断言，保留 driverID、未知情绪键、缺 neutral、缺失资源等校验；
   - 将 `contracts/tts-provider.md` 的 TTS-1 改为“同一 Profile 下音色始终来自 `profile.voiceID`，不得按情绪切换音色”；映射表格式删除 `voice`；
   - 在契约中明确：当前 `TTSEmotionMapping` 是驱动级默认情绪参数表，不是未来多音色/多调音方案模型；未来应引入独立 `VoiceTuningPreset`。
3. 本步骤不得实现任何云端驱动。

验证：

```bash
cd Packages/MiniMateKit && swift test --filter FoundationalTests
```

### Step B1：实现并注册 `bailian-realtime`

改动文件：`BailianRealtimeSession.swift`、`BuiltInMockDrivers.swift`、`ProviderInfrastructureTests.swift`（仅注册表兼容断言）

- 按 §5.2 实现协议解码器、会话、驱动与注册。
- 最小验证：

```bash
cd Packages/MiniMateKit && swift test --filter ProviderInfrastructureTests && swift run mm-probe list-drivers --role realtime
```

### Step B2：实现并注册 `doubao-tts` 与初版情绪映射

改动文件：`DoubaoTTSProvider.swift`、`Resources/tts-emotion-doubao-tts.json`、`BuiltInMockDrivers.swift`

- 按 §5.3 实现 TTS 驱动、注册与初版映射。
- 最小验证：

```bash
cd Packages/MiniMateKit && swift test --filter "FoundationalTests|ProviderInfrastructureTests" && swift run mm-probe list-drivers
```

### Step B3：准备语音样本、单条冒烟并录制脱敏夹具

改动文件：`Tests/MMConversationTests/Fixtures/bailian-realtime-sample.jsonl`（`Assets/voice-samples/*.wav` 绝不入库）

1. 检查 `Assets/voice-samples/` 是否已有 9 条样本：`fine-{happy,flat,sad}.wav`、`ok-{happy,flat,sad}.wav`、`done-{happy,tired,angry}.wav`（16/24 kHz、16-bit、mono）。缺失时给用户 `afconvert` 指引并等待。
2. 使用环境变量运行冒烟与夹具录制，所有云端参数显式传入：

```bash
cd Packages/MiniMateKit
swift run mm-probe realtime --driver bailian-realtime \
  --endpoint <realtime 服务基址，例如 wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com> \
  --model <用户配置模型名> \
  --input ../../Assets/voice-samples/ok-sad.wav \
  --key-env MM_REALTIME_A_KEY

swift run mm-probe record-fixture --driver bailian-realtime \
  --endpoint <realtime 服务基址，例如 wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com> \
  --model <用户配置模型名> \
  --input ../../Assets/voice-samples/ok-sad.wav \
  --out Tests/MMConversationTests/Fixtures/bailian-realtime-sample.jsonl \
  --key-env MM_REALTIME_A_KEY
```

3. 人工并脚本检查夹具：0 条密钥/鉴权明文、0 条上行个人音频载荷、可被 `RecordingWebSocketTransport.decodeJSONLines` 完整解析。

### Step B4：编写离线确定性测试

改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeDecodingTests.swift`

覆盖底线：

- `bailian-realtime` fixture 回放：非空输出，含 `.speechStarted`、`.speechEnded`、至少 1 条 `.textDelta`、`.responseDone`；拼合文字可被 `TagParser` 解析；达标时 `unexpectedAudioCount == 0`。
- 注入音频事件与未知事件：意外音频精确 +1 且不产出 `.textDelta`；未知事件进入 `ignoredTypes` 且不中断。
- 采样率转换、`cancelResponse()`、`clearInputBuffer()` 发出精确控制帧。
- endpoint 组合：合法服务基址拼接出精确目标 URL；带协议路径/query/fragment 或使用 `ws` 明文 scheme 的 endpoint 被前置拒绝；`bailian-realtime` 的 model query 与 `doubao-tts` 的 voice 路径段均来自 Profile 字段且正确百分号编码。
- 未连接/已关闭 send 抛 `.notConnected`；401/403 映射 `.authFailed`；429 映射 `.rateLimited`；错误文本不含密钥；`deinit` 不挂起。
- 扫描全部 fixture：不含 Bearer/sk- 明文、不含未脱敏鉴权头、不含超长上行音频 base64。
- `doubao-tts`：`loadBundled` 合法且 JSON 不含 `voice`；不同 emotion 的网络请求音色始终等于注入的 `profile.voiceID`；缺失 endpoint/model/voice 前置报错；奇数字节 PCM 跨帧对齐；空句 0 请求 0 块。
- TTS 上游失败不泄露密钥；`cancelAll()` 返回后已取消流不再产出块，新合成仍可完成。

最小验证：

```bash
cd Packages/MiniMateKit && swift test --filter RealtimeDecodingTests
```

### Step B5：联网实测与 TTS 校准

1. 对 `bailian-realtime` 运行完整 9 样本 `tone-suite`：

```bash
cd Packages/MiniMateKit
swift run mm-probe tone-suite --driver bailian-realtime \
  --endpoint <realtime 服务基址，例如 wss://{WorkspaceId}.cn-beijing.maas.aliyuncs.com> \
  --model <用户配置模型名> \
  --key-env MM_REALTIME_A_KEY
```

2. 用户已有目标 `voiceID`，本阶段不做候选音色海选；直接对该音色运行 8 情绪合成并保存到 `/tmp/tts-doubao-tts`，邀请用户试听“同一音色 + 至少 4 种情绪可辨”，按需精修 `tts-emotion-doubao-tts.json` 并复测：

```bash
cd Packages/MiniMateKit
swift run mm-probe tts --driver doubao-tts \
  --endpoint <tts 服务基址，例如 wss://voice.cn-beijing.volces.com> \
  --model <模型 ID，例如 doubao-seed-tts-3.0> \
  --voice <用户配置音色 ID> \
  --text "今天累坏了吧？先歇会儿，我陪着你。" \
  --all-emotions --out /tmp/tts-doubao-tts \
  --key-env MM_TTS_A_KEY
```

3. 核对门禁：
   - V4：意外音频事件 0，且无音频输出计费；
   - V5 / SC-002：9 样本、3 组 × 3 语气中 ≥ 2 组可辨；记录首个文字耗时 p50；
   - V6：同一音色至少 4 种情绪可辨，TTS 首包 p50 < 500 ms，记录是否支持字级时间戳；
   - V7：明确记录用户转写“有/无”及命中率 `X/9`。
4. 若主力实时或 TTS 未达核心门槛，立即停步整理证据报回用户；不得擅自改做备选或方案 C。

### Step B6：文档回写与全量门禁

改动文件：`research.md`、`contracts/realtime-session.md`，必要时 `docs/tech-selection.md`

- 写入完整实测表、主力组合结论、未实现备选的原因与后续触发条件。
- 在 realtime 契约附录记录 `bailian-realtime` 的真实协议摘要、鉴权方式、endpoint/model 的用户配置方式、输入音频格式、VAD、取消与转写事件。
- 记录 `doubao-tts` 的协议摘要、emotion/alignment 实测结论，以及本次情绪映射校准时使用的 `voiceID`（仅作为 `research.md` 实测记录，不进入运行时映射 Schema）。
- 若实测推翻 `docs/tech-selection.md` 既有结论，同步修订并记录修订日志。
- 运行 §7 全部门禁；随后按 `task-review-loop` 完成独立只读复审闭环。

---

## 7. 验收门禁

### 7.1 静态与单元测试

```bash
cd Packages/MiniMateKit && swift test --filter "RealtimeDecodingTests|ProviderInfrastructureTests|FoundationalTests"

# 全量纯逻辑测试（沙盒受限时使用缓存环境变量与 --disable-sandbox）
cd Packages/MiniMateKit && swift test

cd Packages/MiniMateKit && swift run mm-probe list-drivers

xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
```

### 7.2 安全与隐私扫描

```bash
grep -rnE "sk-[A-Za-z0-9_\-]{8,}|Bearer [A-Za-z0-9._\-]{8,}" \
  Packages/MiniMateKit/Sources Packages/MiniMateKit/Tests specs/003-m2-voice-conversation/ || true

grep -rn "URLSession(" Packages/MiniMateKit/Sources/MMConversation/Realtime Packages/MiniMateKit/Sources/MMConversation/TTS || true

git ls-files Assets/voice-samples/
git status
```

要求：不得发现密钥明文；除通用 Transport 实现外驱动不得裸建 `URLSession`；个人语音样本不得被 git 跟踪；无临时输出或越界改动。

### 7.3 实测记录位置

- `specs/003-m2-voice-conversation/research.md`：M2a 对比表、V4–V7 数据、主力结论、备选未接入说明、方案 B/C 判定。
- `specs/003-m2-voice-conversation/contracts/realtime-session.md`：`bailian-realtime` 协议附录。
- 如需，后续在 TTS 契约或附录中记录 `doubao-tts` 实测细节。

### 7.4 验收确认后的收口（不得提前执行）

用户明确确认验收后，才可：

- 更新 `docs/CODEBASE_MAP.md` 中 `MMConversation` 条目；
- 更新 `docs/HANDOFF_LEDGER.md` 的陷阱/契约变更记录；
- 更新 `specs/003-m2-voice-conversation/tasks.md` 对应任务状态；
- 按 Git 规范提交；未经用户要求不得 push。

---

## 8. 偏差止损规则

可自决微调：驱动内部私有辅助类型/变量命名、JSON 编解码内部结构拆分、注释与格式化（不得改变对外协议签名、密钥脱敏红线与测试预期）。

必须立即停工上报：

1. 用户尚未确认本修订执行单，或尚未确认 `MM_REALTIME_A_KEY` / `MM_TTS_A_KEY` 已导出；
2. 现有 `ProbeRunner` 参数无法表达实际协议所需的 endpoint/model/voice 组合，确需修改 `MMProbeCore`；
3. 现有 `WebSocketTransport` / `RecordingWebSocketTransport` 无法承载协议帧或过滤规则，确需修改通用传输层；
4. 需要修改本执行单未授权的文件或削弱既有测试断言；
5. 需要放宽密钥、个人声音或零第三方依赖红线；
6. 主力实时/TTS 未达到 V4/V5/V6 核心门槛，需要用户决定启用备选、调整 instructions/映射复测或转入方案 C。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

审查通道说明：当前环境没有执行单首选的 `swarm` 单节点审查工具，因此按 `task-review-loop` 降级规则使用隔离上下文的独立只读子代理；子代理无法执行 shell，所有命令级核验由实施方补做并用整树快照核验零修改。

### Round 1：阻断项 3 类，已修复

1. **Bailian realtime connect 竞态**：`close()` / `deinit` 若发生在 `transport.connect` suspend 期间，晚到 connection 可能被误注册为活会话；并发重复 `connect` 也缺少防护。
   - 修复：`BailianRealtimeSession` 引入 `connecting` / `connectEpoch`；connect 占 epoch，晚完成连接只在状态与 epoch 匹配时注册，否则立即关闭；`close` / `deinit` bump epoch。
   - 回归测试：`bailianConcurrentConnectAttemptsOnlyCreateOneSession`、`bailianCloseDuringSuspendedConnectClosesLateConnection`。
2. **Doubao 服务端完全无响应会无限挂起**：init/ready 或 text/flush 后无任何 inbound 帧时，当前 job 会头阻塞 FIFO。
   - 修复：引入 `responseTimeout`（生产默认 10s）与 watchdog；init/audio/final/alignment 等 inbound 帧刷新 watchdog；超时失败当前 job、废弃连接，后续 job 可重连。
   - 回归测试：`doubaoInitWithoutReadyTimesOutAndNextJobCanReconnect`、`doubaoTextFlushWithoutAnyFinalTimesOutAndNextJobCanReconnect`。
3. **文档口径不完整/漂移**：包括“同厂商”“至少两家”“6 情绪”、协议摘要、voiceID 事实源、最终 shy/gentle mapping 等。
   - 修复：`spec.md`、`research.md`、`contracts/realtime-session.md`、`contracts/tts-provider.md`、`docs/tech-selection.md` 已统一为跨厂商主力组合、8 情绪、`gentle=whispering`、shy 保守版 `hesitantEllipses`；voiceID 只在 research 作为实测记录，运行时唯一事实源仍为 `ProviderProfile.voiceID`。

### Round 2：阻断项 1 个，已修复

**B1：Doubao watchdog 共享槽位无所有权保护**。取消当前流且队列中有后续 job 时，旧 worker 的异步 catch/defer 收尾可能晚于新 worker arm watchdog，误取消新 job 的 response/alignment watchdog，重新造成无限挂起。

- 根因修复：watchdog slot 改为 `(jobID, task)`，stop/refresh/start 均带所有权防护；`batchBarrierSatisfied` / `alignmentGraceExpired` / `responseTimeoutExpired` 改为 per-job `DoubaoBatchRuntimeState`，避免跨 job 共享状态污染。
- 回归测试：`doubaoCancelledWorkerCleanupCannotDisarmNextJobResponseWatchdog` 用 deferred-close mock 确定性复现 URLSession「close 先返回、receive error 后投递」的生产时序，断言 replacement job 的 watchdog 仍会关闭 socket 并以 response timeout 完成。
- 顺带低风险修复：`hesitantEllipses` 只在末尾字符本身是标点时保留连续句尾标点簇；fallback mapping 移除不会生效的 speed/volume/pitch；补全 `<emo>` 8 值与文档实现状态。

### Round 3：通过（阻断项 0）

复审确认：

- Round 2 B1 已根因修复，取消/超时/alignment grace 交叉路径无共享状态污染、无新死锁或 watchdog 泄漏；
- 新回归测试坏交错确定、断言强、有防挂死逃生口；
- `hesitantEllipses` 边界逻辑、fallback/bundled/contract mapping、`voiceID` 事实源、安全与文档口径一致；
- Round 2 遗留的 Bailian 握手无超时、connect 失败后 output stream 已 finish、fixture prompt 略旧维持非阻断，转入后续候选。

保留非阻断建议：`doubaoCancelledWorkerCleanupCannotDisarmNextJobResponseWatchdog` 的 150ms 响应超时在极端 CI 调度下存在低概率假阳性窗口，后续可放宽到约 500ms 或额外断言取消先于自然超时。

### 最终门禁与快照核验

- Round 3 送审快照：`T_CUR=56811cf7ee0e91021f49b339c6480329e470c03b`；复审后、写入本节记录前重算 `T_NOW` 完全一致；`git diff T_PREV T_CUR` 仅含申报的 5 个文件；cached index hash 仍为空 index hash `e69de29bb2d1d6434b8b29ae775ad8c2e48c5391`。
- `cd Packages/MiniMateKit && swift test --disable-sandbox`：exit 0；`RealtimeDecodingTests` 过滤运行为 32/32 passed，全量测试命令 exit 0。
- `swift run mm-probe list-drivers`：exit 0，列出 `mock-realtime`、`bailian-realtime`、`mock-tts`、`doubao-tts`。
- `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`：exit 0，BUILD SUCCEEDED。
- 安全扫描：exact secret leaks 0；fixture 无 `Bearer` / `X-Api-Key` / `input_audio_buffer.append`；`Assets/voice-samples/` 被 ignore，`git ls-files Assets/voice-samples/` 为 0。
- 联网实测记录见 `specs/003-m2-voice-conversation/research.md`；未经用户明确验收，不勾选 tasks、不 commit、不 push、不更新台账/地图。
