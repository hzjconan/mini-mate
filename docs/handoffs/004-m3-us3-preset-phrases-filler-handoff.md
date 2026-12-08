# `004-m3-us3` 预置短句与垫场（T033–T040）执行单

- **状态**：已验收收口（2026-12-07）
- **Git 基线**：`main` @ `4671f09`（工作区干净）
- **关键基线**：Swift 6.2 tools-version（Swift 6 严格并发，Swift Testing）；iOS 26+ / macOS 26+；全量单测基线 **654/654（68 suites）**；音频播放原生格式固定为 `24 kHz / 1ch / 16-bit PCM`（`AudioFormatDescription.pcm24kMono`）；`003` 真机常态 `turn_first_text` p50 `355–368 ms` / p90 `411–420 ms`（`turn_endpoint ≈ 800 ms`）。
- **拍板决议摘要**：用户于 2026-12-07 全按推荐项拍板 **1A + 2A + 3A + 4A**（1A 单活 `active/` + `.staging-<UUID>/` 原子替换与三元组 `.stale` 判定；2A 垫场起点取 `userStoppedAt`、默认 `1200 ms`/间隔 3 轮 + `#if DEBUG` `200–2000 ms` 滑杆；3A 同步将共享 `PresetCacheStore` 接入 `OfflineConversationEngine` 覆盖断网/恢复/离线动作同音色复用；4A `ConversationDebugPanel` 增加 US3 诊断与空闲态试播测 `preset_play < 50 ms`、`PresetPhrasesView` 独立 `AVAudioPlayer` 试听）。

> **红线声明**
> - **开发 / Debug 隐私红线**：严禁擅自读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；不得触碰 Keychain、环境变量密钥或 `Assets/voice-samples/*.wav`；任何代码、日志、测试夹具中不得写入真实 API Key 或硬编码真实厂商凭证。
> - **架构与依赖红线**：Swift 6 严格并发、纯逻辑测试先行（Swift Testing）、零新增第三方依赖；遵循单向模块依赖（`MMConversation -> MMCore, MMAudio, MMSecurity`；`App -> 各模块`）。
> - **流程红线**：设计阶段仅创建本执行单，严禁修改任何业务代码、测试、配置、spec 或历史执行单；实施完成验收前须经 `task-review-loop` 闭环；未经用户明确确认验收，不得 `git commit`、不得 `git push`、不得勾选 `specs/004-m3-memory-offline/tasks.md` / `quickstart.md`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/004-m3-memory-offline` **Phase 5 · User Story 3（T033–T040）**——补全初版约 43 条预置短句清单、实现同音色批量预合成与原子缓存/失效检测、实现低延迟内存预加载播放（兼容 `005` 不可打断与定向停止契约）、在线引擎接入 `FillerPolicy` 垫场与 `< 150 ms` 实质回答衔接、离线引擎优先复用同音色预合成音频、新增设置页「预合成短句」管理/试听与首页 `.stale` 提示，并补齐调试指标支持 T040 真机 SC-006 / SC-007 验收。
- **选择理由**：US3 是 `004` 唯一未完成的 P2 必选用户故事（Phase 1–4、US4 已收口；US5 为 P3 可选延后，Phase 8 Polish 须待前置故事收口）；同时为 US2 离线模式提供同音色预合成音频（替代 `SystemTTSProvider` 兜底）。**前置依赖已全部核验满足**：`MMCore/PlaybackResult`、`MMAudio/WAVCodec`、`MMAudio/AudioIO` 双 lane 与 `cancel(turnID:)`、`OfflineConversationDependencies.cachedAudio`、`MMConversation` 资源打包与 `SettingsView` 分区均已就位，无阻断冲突。
- **摸底关键发现**：
  1. **垫场计时起点陷阱**：`EnergyVoiceGate` 默认有 `800 ms` 静音拖尾（`turn_endpoint ≈ 800 ms`），实测 `turn_first_text`（自端点确认/commit 计）p50 `355–368 ms` / p90 `411–420 ms`。若 `FillerPolicy` 误以 `estimatedSpeechEndAt` 为起点且保持 `1200 ms` 阈值，实际留给云端仅 `400 ms`，会导致约 40% 正常快速轮次误触发垫场；必须以端点确认时刻 `userStoppedAt`（与 `TurnMetrics.firstTextLatency` 一致）为起点。
  2. **F-3（`< 150 ms` 衔接）的 TTS TTFB 约束**：云端 TTS 首包耗时 p50 `~230 ms` / p90 `~340 ms`。若等到垫场播完再发起实质回答首句的 TTS 合成，句间停顿必超 `150 ms`；必须利用 `runPlaybackLoop` 现有的并发预取机制，在垫场播放期间同步预取实质首句 TTS 音频，实现垫场结束 `< 10 ms` 无缝入队。
  3. **既有测试与单活缓存约束**：`OfflineEngineTests` 强断言了 `"offlineNotice.01"`（`"网好像断了，不过我还在这儿陪你。"`）与 `"action.spin.01"`（`"看我转一圈！"`）为对应类别首条；扩充 `preset-phrases.json` 必须保留原 11 条 `.01` ID 与文本在各类别首位。另外，进入 `SettingsView` 时 `AvatarScreen` 会通过 `ConversationLifecycleCoordinator` 停掉 VPIO `AVAudioEngineIO`，因此设置页逐条「试听」必须采用独立轻量播放路径，避免抢占麦克风或无活跃 `AudioIO`。

### 2. 待用户拍板的决策清单

1. **预合成缓存目录布局与 `.stale` 失效判定策略**
   - **1A（推荐）**：在 `Application Support/PresetPhrases/` 下维护单一正式目录 `active/`（含 `manifest.json` + 24 kHz mono PCM16 `<id>.wav`），合成时写入同级临时目录 `.staging-<UUID>/`，全部成功后原子替换 `active/`（存在则 `replaceItemAt`，首次则 `moveItem`）。切厂商/改音色/升 `catalogVersion` 后比对 `active/manifest.json` 三元组即可稳定返回精确 `.stale(reason)`，不残留旧音色孤儿目录且规避 `voiceID` 特殊字符路径问题。
   - **1B**：严格按 `plan.md:17` 使用 `Application Support/PresetPhrases/<vendor>-<voice>-<catalogVersion>/` 分目录存放，通过扫描父目录兄弟目录是否存在推断 `.stale`。*差量：若选 1B，需对下篇 §5.2、§6 Step 2 调整 `PresetCacheStore` 路径拼接、目录名安全转义、多目录扫描判 `.stale` 及旧目录清理逻辑。*

2. **垫场计时起点与 T040 阈值调参入口**
   - **2A（推荐）**：`FillerPolicy` 的 `userSpeechEndedAt` 取本地端点确认时刻 `userStoppedAt`（与 `plan.md:129-130` 及 `TurnMetrics.firstTextLatency` / SC-007 严格同口径），生产默认保持 `threshold = 1200 ms`、`minTurnsBetween = 3`；同时在 `#if DEBUG` 对话调试面板增加内存态垫场阈值滑杆（`200–2000 ms`，步长 `100 ms`，重启复位 `1200 ms`），使真机在 Wi-Fi 首字较快时既能验证默认不误触，也能稳定实测垫场触发与 `< 150 ms` 衔接。
   - **2B**：`userSpeechEndedAt` 改取 `estimatedSpeechEndAt`（含 `800 ms` 拖尾），并将生产默认阈值上调至 `2000 ms`。*差量：若选 2B，需对下篇 §5.4、§5.5、§6 Step 4–5 及 §7.1 调整默认阈值常量、计时起点字段与单测断言。*

3. **离线引擎同步接入预合成短句（打通 US2 + US3）**
   - **3A（推荐）**：`AppComposition` 将共享 `PresetCacheStore` 同时接入在线垫场与 `OfflineConversationEngine`：离线意图回应、`offlineNotice`、`reconnected` 优先随机选同类别预合成 24 kHz WAV（避免同类别连播重复）零转换播放，缓存缺失或 `.stale` 时自动回退 `SystemTTSProvider`；未注入 `PresetCacheStore` 时保持原确定性首项选择，保证既有 `OfflineEngineTests` 零改动通过。
   - **3B**：本次仅接入在线引擎垫场，离线引擎暂保持 `SystemTTSProvider` 与固定首句。*差量：若选 3B，需对下篇 §4.1、§5.5、§6 Step 5–6 移除 `OfflineConversationEngine` / `AppComposition` 的离线短句缓存与随机选句接线，及 §7.1 对应离线预置复用测试。*

4. **调试面板 SC-006 短句延迟实测入口**
   - **4A（推荐）**：在 `ConversationDebugPanel` 增加「预置短句与垫场（US3）」区（展示缓存状态、预加载条数、每轮垫场标记与衔接耗时、`preset_play` / `turn_filler_handoff` p50/p90，以及引擎空闲态可点击的「试播预置短句」按钮经活跃 `AudioIO` + `PresetPlayer` 实测 `< 50 ms`）；`PresetPhrasesView` 的逐条试听使用独立只播 `AVAudioPlayer`（不启 VPIO 麦克风）。
   - **4B**：仅在 `PresetPhrasesView` 试听，不在 `ConversationDebugPanel` 提供试播按钮（仅靠真实垫场/离线交互采集 `preset_play`）。*差量：若选 4B，需对下篇 §4.1、§5.5、§5.6、§6 Step 5/7 移除 `playDebugPreset` 诊断方法与调试面板试播按钮。*

---

## 下篇：面向实施方的零歧义施工图

> 本篇按推荐项（**1A + 2A + 3A + 4A**）写成无条件分支终态，实施方按步直出即可。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `PlaybackResult` | `Packages/MiniMateKit/Sources/MMCore/PlaybackResult.swift:2-5` | 已存在（`.completed` / `.stopped`），直接复用，严禁重复定义 |
| `ActionTag` / `EmotionTag` | `Packages/MiniMateKit/Sources/MMCore/ActionTag.swift:2-12`, `EmotionTag.swift:2-11` | `ActionTag` 共 9 个 case（含 `thinking`）；`EmotionTag` 共 8 个 case |
| `ConversationEvent` | `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift:10-34` | 已含 `.assistantEmotion`、`.assistantAudioLevel`、`.assistantSpeechStarted`、`.assistantSpeechEnded`，无需改枚举 |
| `AudioChunk` / `AudioFormatDescription` | `Packages/MiniMateKit/Sources/MMAudio/AudioChunk.swift:4-18,34-94` | `.pcm24kMono` 为 24 kHz 1ch 16-bit PCM |
| `WAVCodec` / `PCMConverter` | `Packages/MiniMateKit/Sources/MMAudio/WAVCodec.swift:41-173` | 已有 `writeWAV(chunks:sampleRate:to:)`（内部自动用 `PCMConverter` 重采样）与 `decodePCM16MonoWAV(_:)`，必须直接复用 |
| `AudioIO` / `FakeAudioIO` / `AVAudioEngineIO` | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift:276-314,317-613,754-1268` | `AVAudioEngineIO` 固定 24 kHz 播放格式（`:801`），`chunk.sampleRate == 24_000` 零重采样（`:1250-1267`）；现有 `waitForTurnPlaybackEnd(_:)` 返回 `Void`，需通过 protocol extension 兼容新增 `waitForTurnPlaybackResult(_:) async -> PlaybackResult` |
| `preset-phrases.json` | `Packages/MiniMateKit/Sources/MMConversation/Resources/preset-phrases.json:1-71` | 现有 11 条占位短句（`catalogVersion: 1`）；`Package.swift:35` 已配置 `.process("Resources")` |
| `offline-intents.json` | `Packages/MiniMateKit/Sources/MMConversation/Resources/offline-intents.json:1-136` | 9 个意图，对应 `replyCategory`：`greet` / `bye` / `praise` / `action.smile` / `action.spin` / `action.nod` / `action.wave` / `action.heart` / `offlineFallback` |
| `TTSProvider` / `TTSError` | `Packages/MiniMateKit/Sources/MMConversation/TTS/TTSProvider.swift:6-19` | 合成流 `synthesize(_:emotion:)` + `outputFormat` + `cancelAll()`；`SystemTTSProvider.outputFormat` 固定 24 kHz（`SystemTTSProvider.swift:8`） |
| `ProviderRegistry.makeTTSProvider` | `Packages/MiniMateKit/Sources/MMConversation/Registry/ProviderRegistry.swift:137-159` | 按 `ProviderProfile` + `ProviderCredentials` 构造 `any TTSProvider` |
| `ProviderProfile` | `Packages/MiniMateKit/Sources/MMSecurity/ProviderProfile.swift:14-48` | `driverID`（即 `vendor`）与 `voiceID`（即 `voice`）为缓存失效三元组来源 |
| `TurnMetrics` | `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift:5-114` | `firstTextLatency` 自 `manualCommitStartedAt ?? serverSpeechEndAt ?? userStoppedAt` 计算（`:53-55`）；`ttsFirstChunkLatency` 自 `firstSentenceAt` 到 `firstAudioChunkAt`（`:61-63`），垫场不得污染 `firstAudioChunkAt`/`firstAudioPlayedAt` |
| `TurnDebugRecord` / `ConversationDiagnosticsSnapshot` / `ConversationEngineDiagnostics` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:62-110,143-293` | 增补字段均须带默认值，保持既有调用方与测试零破坏 |
| `OfflineConversationDependencies` / `OfflineConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift:6-90,93-170` | 已预留 `cachedAudio: (@Sendable (String) async -> [AudioChunk]?)?`（`:39`）；现有 `OfflineEngineTests.swift:148,182` 依赖 `"offlineNotice.01"` 与 `"action.spin.01"` 文本与 ID |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:8-45,52-88,112-168,300-330,2618-2652,2754-2768,2825-2856,3101-3406,3658-3811,4937-4949` | 在线/离线共享运行体；`runPlaybackLoop`（`:3101-3183`）自带并发预取 1 句框架；`synthesisStream`（`:4937-4949`）已消费 `offline?.cachedAudio` |
| `AppComposition` | `App/MiniMate/AppComposition.swift:37-73,161-285,300-442` | 组合根，持有应用级状态；每次 `makeConversationEngine` 构造新 `AVAudioEngineIO` 并组装 `OfflineConversationEngine` |
| `SettingsView` | `App/MiniMate/Screens/SettingsView.swift:21-76,129-163` | 已有 `Section("记忆")` 模式及 `.realtimeBrain` 变更回调；需增 `Section("预合成短句")` 与 `.emotionalTTS` 变更回调 |
| `AvatarScreen` / `HomeView` | `App/MiniMate/Screens/HomeView.swift:3-9`, `AvatarScreen.swift:1936-1988,2048-2060` | `HomeView` 仅为 `NavigationStack { AvatarScreen() }`；首页 `.stale` 提示挂在 `AvatarScreen` 顶部 overlay（`:1936-1988`） |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:19-60,334-425,670-691` | 延迟指标列表 `Self.metricKeys`、轮次明细与 Subtitle |

#### 3.2 环境与第三方依赖实测陷阱
- **Swift 6.4 `Swift.Clock` 命名冲突**：所有新增代码与测试必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **SwiftPM `.process("Resources")` 扁平化路径**：`preset-phrases.json` 位于 `Bundle.module` 根目录 → 必须调用 `Bundle.module.url(forResource: "preset-phrases", withExtension: "json")`，严禁传 `subdirectory: "Resources"`。
- **沙盒 `swift test` 模块缓存权限**：沙盒内运行单测必须带环境变量：
  `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **`FileManager.replaceItemAt` 首次不存在失败**：若目标 `active/` 尚不存在，`replaceItemAt` 会抛错 → 必须先检查 `fileExists(atPath: activeURL.path)`，存在用 `replaceItemAt`，不存在用 `moveItem`。
- **`DoubaoTTSProvider` 长会话单连接与锁反转**：批量合成必须**串行逐条**调用 `ttsProvider.synthesize(_:emotion:)`（避免并发触发 QPS 限流或连接争用）；`PresetSynthesizer` 内部任何 `OSAllocatedUnfairLock` 持有期间严禁调用 `AsyncThrowingStream.Continuation.yield` 或 `finish`。
- **iOS `AVAudioEngineIO` VPIO 与设置页试听隔离**：进入 `SettingsView` 时 `AvatarScreen.onDisappear` 已触发 `ConversationLifecycleCoordinator` 停止对话与 VPIO → `PresetPhrasesView` 逐条试听必须用独立只播 `AVAudioPlayer`（不启麦克风/VPIO），退出页面时立即停止并释放。
- **Xcode `objectVersion 77` 文件系统同步组**：`App/MiniMate/Screens/Settings/PresetPhrasesView.swift` 新建后自动纳入 `MiniMate` target，无需手改 `project.pbxproj`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 微调 | 为 `AudioIO` 协议扩展新增 `waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult`（默认回退 `.completed`）；在 `FakeAudioIO` 与 `AVAudioEngineIO` 中精确区分 `.completed` 与 `.stopped`（flush / cancel / stop） |
| `Packages/MiniMateKit/Sources/MMConversation/Resources/preset-phrases.json` | 修改 | 扩充为完整初版 43 条短句清单（覆盖全部 8 类通用短句 + `ActionTag.allCases` 9 动作 + `action.smile`），严格保留既有 11 条 `.01` ID 与文本在各类别首位 |
| `Packages/MiniMateKit/Sources/MMConversation/Presets/PresetCatalog.swift` | 新增 | 定义 `PresetPhrase`、`PresetCatalog`（从 `Bundle.module` 解码并校验 `catalogVersion > 0`、ID 唯一、文本非空，支持合并外部目录扩展以预留 `005` `photo.*`）、`PresetCacheIdentity`、`PresetCacheStaleReason`、`PresetCacheStatus`、`PresetCacheManifest`、`PresetCacheStore`（磁盘原子替换、失效判定、防路径穿越、内存预加载与随机不连重选句） |
| `Packages/MiniMateKit/Sources/MMConversation/Presets/PresetSynthesizer.swift` | 新增 | 定义 `PresetSynthesisProgress`、`PresetSynthesisError`、`PresetSynthesizer` 协议与 `DefaultPresetSynthesizer`（串行批量合成、重采样至 24 kHz mono WAV 写 `.staging-<UUID>/`、全成功原子替换 `active/`、取消/失败清理临时目录并保旧缓存完好） |
| `Packages/MiniMateKit/Sources/MMConversation/Presets/PresetPlayer.swift` | 新增 | 定义 `PresetPlayback`、`PresetPlayer` 协议（含 `interruptible` / `emitsEmotion` 默认值扩展、`stop(turnID:)`、`preload()`、`hasReadyPhrase(in:)`）与 `DefaultPresetPlayer`（内存零转换入队 `AudioIO`、PP-1–PP-5、记录 `preset_play` 耗时） |
| `Packages/MiniMateKit/Sources/MMConversation/Filler/FillerPolicy.swift` | 新增 | 纯逻辑 `FillerPolicy`（`threshold = .milliseconds(1200)`、`minTurnsBetween = 3`、`shouldPlay(...)`，严守 F-1 / F-2 与 NaN/负值边界防御） |
| `Packages/MiniMateKit/Sources/MMConversation/TurnMetrics.swift` | 微调 | 新增 `presetPlayMetricKey = "preset_play"`、`fillerHandoffMetricKey = "turn_filler_handoff"`、时间点字段 `fillerTriggeredAt` / `fillerEndedAt` / `substantialAnswerStartedAt` 与只读计算属性 `fillerHandoffLatency`，纳入 `record(into:)` |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 微调 | `TurnDebugRecord` 新增默认 `nil` 字段 `fillerPhraseID: String?`；`ConversationDiagnosticsSnapshot` 新增默认字段 `fillerPolicy: FillerPolicy`、`presetCacheStatus: PresetCacheStatus?`、`preloadedPresetCount: Int`；`ConversationEngineDiagnostics` 新增带默认空实现的 `updateFillerPolicy(_:)` 与 `playDebugPreset(category:) async -> PresetPlayback?` |
| `Packages/MiniMateKit/Sources/MMConversation/OfflineConversationEngine.swift` | 修改 | `OfflineConversationDependencies` 复用 `PresetCatalog` 静态清单，新增可选 `phraseSelector` 与 `onPresetPlayLatency`；`OfflineConversationEngine` 公开构造新增默认 `nil` 参数 `presetCacheStore: PresetCacheStore?` / `presetPlayer: (any PresetPlayer)?`，转发新诊断方法 |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | `RealtimeTextConversationEngineConfig` 新增 `fillerPolicy: FillerPolicy = FillerPolicy()`；接入 `presetCacheStore` / `presetPlayer`；在线用户轮次端点确认后按 `FillerPolicy` 调度垫场，`runPlaybackLoop` 支持 `.filler` 项并在垫场播放期并发预取实质首句 TTS（满足 F-3 `< 150 ms`）；所有打断/停止/静音/暂停/断线路径线性取消垫场任务并 `stop(turnID:)`；实现 `updateFillerPolicy` 与 `playDebugPreset` |
| `App/MiniMate/AppComposition.swift` | 修改 | 持有应用级 `PresetCacheStore`、可观察状态 `presetCacheStatus` / `presetSynthesisProgress` / `presetCacheRevision` / `presetSynthesisError` / `isSynthesizingPresets`；提供 `refreshPresetCacheStatus()`、`startPresetSynthesis()`、`cancelPresetSynthesis()`、`presetAudioFileURL(for:)`；冷启动预加载；`makeConversationEngine` 注入共享 `presetCacheStore` |
| `App/MiniMate/Screens/Settings/PresetPhrasesView.swift` | 新增 | 设置 > 预合成短句页：缓存状态、当前激活声音配置摘要（非敏感）、生成/重新生成/取消进度条、按类别分组展示全部短句与逐条本地试听（轻量 `AVAudioPlayer`，离页自动停播） |
| `App/MiniMate/Screens/SettingsView.swift` | 修改 | 新增 `Section("预合成短句")` 导航入口（显示状态摘要）；编辑/切换/删除 `.emotionalTTS` 配置后调用 `composition.refreshPresetCacheStatus()` |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 顶部 overlay 新增 `.stale` 轻提示条（含「去更新」直达 `PresetPhrasesView` 与关闭按钮）；`AvatarScene` 透传 `updateFillerPolicy` / `playDebugPreset` 与缓存状态给调试面板 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | `metricKeys` 加入 `preset_play` 与 `turn_filler_handoff`；轮次列表与明细展示垫场短句 ID 与衔接耗时；新增「预置短句与垫场（US3）」区（缓存状态、预加载数、空闲态「试播预置短句」测 `< 50 ms`、`#if DEBUG` 垫场阈值滑杆 `200–2000 ms`） |
| `Packages/MiniMateKit/Tests/MMConversationTests/FillerPolicyTests.swift` | 新增 | T033：`FillerPolicy` 全量确定性单测（F-1、F-2、边界/极值） |
| `Packages/MiniMateKit/Tests/MMConversationTests/PresetCacheTests.swift` | 新增 | T034：`PresetCatalog`、manifest 失效判定（P-3）、原子替换与失败/取消回滚（P-2）、防路径穿越、`PresetPlayer` PP-1–PP-5 与 `FakeAudioIO` `.stopped`/`.completed` 单测 |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | T035：新增垫场触发、快返不触发、间隔 3 轮防连播、垫场期间并发预取 + 实质回答 `< 150 ms` 衔接（F-3）、垫场期打断（1a/`interrupt`/`stop`）、缓存 `.stale`/缺失跳过垫场、`M_answer`/`turn_tts_first_chunk` 不被垫场污染等确定性集成测试 |
| `Packages/MiniMateKit/Tests/MMConversationTests/OfflineEngineTests.swift` | 修改 | 追加 1–2 条离线引擎接入 `PresetCacheStore`（就绪命中预合成音频 + 失效回退 `SystemTTSProvider`）回归用例，不修改既有任何用例 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁涉及 `005` 拍照流程与 `photo-phrases.json`**：只保证 `PresetCatalog` / `PresetPlayer` 协议与 `category: String` / `interruptible` / `emitsEmotion` / `stop(turnID:)` 契约向 `005` 开放，不新增 `MMPhoto` 或 `photo.*` 文案。
- **严禁涉及 US5（T043–T045 本地快速指令）与 Phase 8 Polish（T046–T048）**。
- **严禁修改 `MemoryStore`、`SessionContextBuilder`、`MemoryMaintenance`、`MMEmotion`、`MMAvatar`、`MMPerception`、`MMSecurity`、`MMProbeCore`**。
- **严禁修改既有历史执行单（`docs/handoffs/`）、`Assets/voice-samples/` 或 `App/MiniMate.xcodeproj/project.pbxproj`**。
- **严禁在设置页试听路径中启动 `AVAudioEngineIO` 或请求麦克风权限**。

---

### 5. 精确接口与行为契约

#### 5.1 `AudioIO.waitForTurnPlaybackResult`（`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`）
- **签名**：
  ```swift
  public protocol AudioIO: Sendable {
      // ...既有成员保持不变...
      /// 挂起直至指定 turn 播放自然结束（`.completed`）或被 flush / cancel / stop 截断（`.stopped`）。
      func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult
  }

  public extension AudioIO {
      func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult {
          await waitForTurnPlaybackEnd(turnID)
          return .completed
      }
  }
  ```
- **行为口径**：
  - `FakeAudioIO` 与 `AVAudioEngineIO` 内部为 `turnID` 维护 `resultWaiters: [UUID: [CheckedContinuation<PlaybackResult, Never>]]`（与现有 `waiters` 同步唤醒，不破坏任何 `waitForTurnPlaybackEnd` 调用方）。
  - 正常播放完最后一个 buffer 时，向该 `turnID` 的 `resultWaiters` 返回 `.completed`；若该 `turnID` 无任何在途 buffer（立即返回），返回 `.completed`。
  - `flush()` 导致某可打断 `turnID` 在途数归零、`cancel(turnID:)` 清掉该 `turnID`、`stop()` 停止引擎时，向对应 `resultWaiters` 返回 `.stopped`。
  - **兼容约束**：任何其他只实现 `waitForTurnPlaybackEnd` 的 `AudioIO` 测试桩通过 protocol extension 自动编译通过。

#### 5.2 `PresetCatalog` & `PresetCacheStore`（`Packages/MiniMateKit/Sources/MMConversation/Presets/PresetCatalog.swift`）
- **数据结构**：
  ```swift
  public struct PresetPhrase: Identifiable, Codable, Sendable, Equatable, Hashable {
      public let id: String
      public let category: String
      public let text: String
      public let emotion: EmotionTag
      public init(id: String, category: String, text: String, emotion: EmotionTag)
  }

  public struct PresetCatalog: Codable, Sendable, Equatable {
      public let catalogVersion: Int
      public let phrases: [PresetPhrase]
      public init(catalogVersion: Int, phrases: [PresetPhrase])
      public static let bundled: PresetCatalog
      public static func loadBundled() throws -> PresetCatalog
      public static func load(from data: Data) throws -> PresetCatalog
      public func phrases(in category: String) -> [PresetPhrase]
      public func phrase(id: String) -> PresetPhrase?
      public var orderedCategories: [String] { get }
  }

  public struct PresetCacheIdentity: Sendable, Equatable, Codable {
      public let vendor: String      // ProviderProfile.driverID（trimmed）
      public let voice: String       // ProviderProfile.voiceID（trimmed，无则为 ""）
      public let catalogVersion: Int
      public init(vendor: String, voice: String, catalogVersion: Int)
  }

  public enum PresetCacheStaleReason: String, Sendable, Equatable, Codable {
      case vendorChanged
      case voiceChanged
      case catalogVersionChanged
      case profileUnavailable
      case corrupted
  }

  public enum PresetCacheStatus: Sendable, Equatable {
      case ready
      case stale(PresetCacheStaleReason)
      case missing
      case partial(done: Int, total: Int)
  }

  public struct PresetCacheManifest: Codable, Sendable, Equatable {
      public struct Entry: Codable, Sendable, Equatable {
          public let fileName: String
          public let durationSeconds: TimeInterval
      }
      public let vendor: String
      public let voice: String
      public let catalogVersion: Int
      public let sampleRate: Int
      public let generatedAt: Date
      public let entries: [String: Entry]
  }
  ```
- **清单校验规则（`PresetCatalog.load(from:)`）**：
  - `catalogVersion > 0`、`!phrases.isEmpty`、所有 `id` 非空且不含 `/` 或 `..` 且全表唯一、所有 `category` 与 `text` 裁剪后非空；任一违反抛 `PresetCatalogError.invalidCatalog(String)`。
  - `PresetCatalog.bundled` 惰性加载 `Bundle.module.url(forResource: "preset-phrases", withExtension: "json")`，失败时记录脱敏日志并返回包含 3 条基础兜底短句的空/最小目录（不 crash）。
- **初版 `preset-phrases.json` 清单要求（43 条，`catalogVersion: 1`）**：
  - 严禁改动既有 11 条 `.01` 条目的 `id` / `text` / 首位顺序：
    - `greet`（4 条，`happy`）：`greet.01` `"你来啦！"` + 3 条自然口语问候（如 `"嗨，又见面啦～"`、`"哈喽，好久不见呀！"`、`"早呀，今天过得怎么样？"`）
    - `bye`（3 条，`gentle`）：`bye.01` `"拜拜，下次见！"` + 2 条道别（如 `"拜拜，早点休息哦。"`、`"那待会儿见啦，照顾好自己。"`）
    - `backchannel`（5 条，`gentle`）：`"嗯嗯。"`、`"对呀！"`、`"原来是这样。"`、`"我在听呢。"`、`"嗯，我明白啦。"`
    - `filler`（5 条，`neutral`）：`"嗯…我想想。"`、`"让我想一下哦。"`、`"等我理一理思路。"`、`"嗯，让我想想怎么说。"`、`"这个嘛，我想一下。"`
    - `praise`（3 条，`shy`）：`praise.01` `"哎呀，你这么说我会害羞的。"` + 2 条害羞回应
    - `offlineNotice`（2 条，`concerned`）：`offlineNotice.01` `"网好像断了，不过我还在这儿陪你。"` + 1 条断网提示
    - `offlineFallback`（4 条，`gentle`）：`offlineFallback.01` `"这个等网好了我们再聊吧。"` + 3 条离线兜底
    - `reconnected`（2 条，`happy`）：`reconnected.01` `"网回来啦！"` + 1 条恢复联网提示
    - `action.smile`（2 条，`happy`）：`action.smile.01` `"嘿嘿！"` + 1 条
    - `action.spin`（2 条，`playful`）：`action.spin.01` `"看我转一圈！"` + 1 条
    - `action.nod`（2 条，`gentle`）：`action.nod.01` `"嗯嗯！"` + 1 条
    - `action.wave`（2 条，`playful`）：`action.wave.01` `"嗨，挥挥手！"` + 1 条
    - `action.heart`（2 条，`playful`）：`action.heart.01` `"给你比个心！"` + 1 条
    - `action.shyCover`（1 条，`shy`）、`action.leanBack`（1 条，`surprised`）、`action.lookAround`（1 条，`concerned`）、`action.notice`（1 条，`happy`）、`action.thinking`（1 条，`neutral`）
  - 全部 43 条须为自然中文短句（1–2 秒播报长度，无任何 XML/控制标签）。
- **`PresetCacheStore`（`public actor PresetCacheStore`）**：
  - 根目录默认 `FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!.appendingPathComponent("PresetPhrases", isDirectory: true)`；测试通过 `init(rootDirectory: URL, catalog: PresetCatalog = .bundled)` 注入临时目录。
  - 正式目录：`activeURL = rootDirectory.appendingPathComponent("active", isDirectory: true)`；清单文件：`activeURL.appendingPathComponent("manifest.json")`；临时目录：`rootDirectory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)`。
  - 核心方法：
    - `public func status(for expected: PresetCacheIdentity?, inProgress: (done: Int, total: Int)? = nil) -> PresetCacheStatus`：
      1. 若 `let inProgress` 非空 → 返回 `.partial(done: inProgress.done, total: inProgress.total)`；
      2. 若 `activeURL` 不存在 → 返回 `.missing`；
      3. 读取并解码 `manifest.json`；若缺失/解码失败或 `manifest.sampleRate != 24_000` → 返回 `.stale(.corrupted)`；
      4. 若 `expected == nil` → 返回 `.stale(.profileUnavailable)`；
      5. 按 `vendor` → `voice` → `catalogVersion` 顺序比对，任一不符返回对应 `.stale(...)`；
      6. 遍历 `catalog.phrases`，校验 `manifest.entries[phrase.id]` 存在、`fileName` 无路径穿越（`!fileName.contains("/") && !fileName.contains("..")`）且对应文件存在且字节数 `>= 44`：
         - 全齐 → `.ready`；
         - `presentCount == 0` → `.stale(.corrupted)`；
         - `0 < presentCount < catalog.phrases.count` → `.partial(done: presentCount, total: catalog.phrases.count)`。
    - `public func commitStagingDirectory(_ stagingURL: URL, manifest: PresetCacheManifest) throws`：
      1. 将 `manifest` 以 `.atomic` 写入 `stagingURL/manifest.json`；
      2. 确保 `rootDirectory` 存在；
      3. 若 `activeURL` 已存在则 `_ = try FileManager.default.replaceItemAt(activeURL, withItemAt: stagingURL)`，否则 `try FileManager.default.moveItem(at: stagingURL, to: activeURL)`；
      4. 清除内存已加载缓存并置 `loadedIdentity = nil`（调用方随即 `preload`）。
    - `public func preload(expected: PresetCacheIdentity?) -> Int`：
      - 先校验 `status(for: expected) == .ready`；若非 `.ready`，清空 `preloadedChunks`、`loadedIdentity`、`loadedManifest` 并返回 `0`（严禁保留过期音色音频！）。
      - 若 `loadedIdentity == expected && preloadedChunks.count == catalog.phrases.count`，直接返回 `preloadedChunks.count`（O(1) 幂等）。
      - 否则逐条用 `WAVCodec.decodePCM16MonoWAV` 解码至 `AudioChunk`（校验 `sampleRate == 24_000 && !samples.isEmpty`）；任一条解码失败则清空内存并返回 `0`。
    - `public func invalidateMemoryCache()`：清空 `preloadedChunks` 与 `loadedIdentity`。
    - `public func preloadedAudio(forPhraseID id: String) -> AudioChunk?`
    - `public func audioFileURL(forPhraseID id: String, expected: PresetCacheIdentity?) -> URL?`（仅 `status(for: expected) == .ready` 时返回 `activeURL/<fileName>`）
    - `public func duration(forPhraseID id: String) -> TimeInterval?`
    - `public func selectPhrase(in category: String, requirePreloadedAudio: Bool, randomIndex: (@Sendable (Int) -> Int)? = nil) -> (phrase: PresetPhrase, audio: AudioChunk?)?`：
      - 筛选候选：`requirePreloadedAudio == true` 时仅保留 `preloadedChunks[p.id] != nil` 的条目。
      - 若候选数 `>= 2`，先排除 `lastSelectedIDByCategory[category]`；随机选 1 条并更新 `lastSelectedIDByCategory[category]`。
      - 若候选为空返回 `nil`。

#### 5.3 `PresetSynthesizer` & `PresetPlayer`（`Packages/MiniMateKit/Sources/MMConversation/Presets/`）
- **`PresetSynthesizer.swift`**：
  ```swift
  public struct PresetSynthesisProgress: Sendable, Equatable {
      public let completed: Int
      public let total: Int
      public let currentPhraseID: String?
      public let currentPhraseText: String?
      public init(completed: Int, total: Int, currentPhraseID: String? = nil, currentPhraseText: String? = nil)
  }

  public enum PresetSynthesisError: Error, Sendable, Equatable {
      case alreadySynthesizing
      case missingTTSConfiguration(String)
      case emptyAudio(phraseID: String)
      case synthesisFailed(phraseID: String, reason: String)
      case storageFailed(String)
      case cancelled
  }

  public protocol PresetSynthesizer: Sendable {
      func status() async -> PresetCacheStatus
      func synthesizeAll() -> AsyncThrowingStream<PresetSynthesisProgress, Error>
  }
  ```
- **`DefaultPresetSynthesizer: PresetSynthesizer`**：
  - 构造参数：
    - `cacheStore: PresetCacheStore`
    - `identityProvider: @escaping @Sendable () async -> PresetCacheIdentity?`
    - `ttsProviderFactory: @escaping @Sendable () async throws -> any TTSProvider`
    - `clock: any MMCore.Clock = SystemClock()`
  - 行为契约：
    - 并发防重：内部以 `OSAllocatedUnfairLock` 守卫 `inFlight` 状态与 `(done, total)` 进度快照（严禁在锁内调用 `continuation.yield`/`finish`）。并发调用 `synthesizeAll()` 直接 `finish(throwing: PresetSynthesisError.alreadySynthesizing)`。
    - 执行流程：
      1. 解析 `identity`（缺失抛 `.missingTTSConfiguration`），构造独立 `ttsProvider` 实例（不复用对话引擎连接）；
      2. 在 `cacheStore.rootDirectory` 下创建 `.staging-<UUID>/`；
      3. 初始 `yield(PresetSynthesisProgress(completed: 0, total: total))`；
      4. **串行**遍历 `catalog.phrases`：
         - 检查 `Task.isCancelled`；
         - 收集 `ttsProvider.synthesize(phrase.text, emotion: phrase.emotion)` 全部非空 chunk；若总样本为 0 抛 `.emptyAudio(phraseID: phrase.id)`；
         - 调用 `WAVCodec.writeWAV(chunks: chunks, sampleRate: 24_000, to: stagingURL.appendingPathComponent("\(phrase.id).wav"))`（确保 P-4 原生 24 kHz 落盘）；
         - 计算精确时长 `durationSeconds`（基于 24 kHz 实际写入样本数），记录 `entries[phrase.id]`；
         - 更新内存进度并 `yield(PresetSynthesisProgress(completed: index + 1, total: total, currentPhraseID: phrase.id, currentPhraseText: phrase.text))`；
      5. 全部成功后组装 `PresetCacheManifest` 并调用 `try await cacheStore.commitStagingDirectory(stagingURL, manifest: manifest)`，再调用 `await cacheStore.preload(expected: identity)`，最后 `finish()`。
      6. 任一步失败或流被取消：调用 `await ttsProvider.cancelAll()`、删除 `stagingURL`（`try? FileManager.default.removeItem(at: stagingURL)`）、清除 `inFlight` 状态，**绝不触碰既有 `active/` 目录**；错误消息经 `SecretRedactor.sanitizedErrorMessage` 脱敏。
- **`PresetPlayer.swift`**：
  ```swift
  public struct PresetPlayback: Sendable, Equatable {
      public let phrase: PresetPhrase
      public let result: PlaybackResult
      public init(phrase: PresetPhrase, result: PlaybackResult)
  }

  public protocol PresetPlayer: Sendable {
      func play(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool) async -> PresetPlayback?
      func stop(turnID: UUID) async
      func preload() async
      func hasReadyPhrase(in category: String) async -> Bool
  }

  public extension PresetPlayer {
      func play(
          category: String,
          turnID: UUID = UUID(),
          interruptible: Bool = true,
          emitsEmotion: Bool = true
      ) async -> PresetPlayback? {
          await play(category: category, turnID: turnID, interruptible: interruptible, emitsEmotion: emitsEmotion)
      }

      func hasReadyPhrase(in category: String) async -> Bool { true }
  }
  ```
- **`DefaultPresetPlayer: PresetPlayer`**：
  - 构造参数：`cacheStore: PresetCacheStore`、`audioIO: any AudioIO`、`identityProvider: @escaping @Sendable () async -> PresetCacheIdentity?`、`clock: any MMCore.Clock = SystemClock()`、`onEvent: (@Sendable (ConversationEvent) -> Void)? = nil`、`onPlayLatency: (@Sendable (TimeInterval) -> Void)? = nil`、`randomIndex: (@Sendable (Int) -> Int)? = nil`。
  - `preload()`：获取当前 `identity`，调用 `await cacheStore.preload(expected: identity)`。
  - `hasReadyPhrase(in category:)`：检查当前 `identity` 下缓存就绪且该类别存在已加载音频。
  - `play(category:turnID:interruptible:emitsEmotion:)`：
    1. 记录 `triggerAt = clock.now.timeIntervalSince1970`（同时用 `ContinuousClock.now` 测亚毫秒真实入队延迟供 `onPlayLatency` 精确记录 SC-006 `< 50 ms`）；
    2. 向 `cacheStore.selectPhrase(in: category, requirePreloadedAudio: true, randomIndex: randomIndex)` 取 `(phrase, chunk)`；无可用音频则返回 `nil`；
    3. 清除该 `turnID` 历史停止标记；
    4. 若 `emitsEmotion == true`，调用 `onEvent?(.assistantEmotion(phrase.emotion))`（PP-3 / PP-4）；
    5. 调用 `await audioIO.enqueue(chunk, turnID: turnID, interruptible: interruptible)`（PP-2 / PP-4），随即上报 `onPlayLatency?(elapsedSeconds)`；
    6. 用 `withTaskCancellationHandler` 包裹 `await audioIO.waitForTurnPlaybackResult(turnID)`（`onCancel` 触发 `stop(turnID: turnID)`）；
    7. 若 `audioResult == .stopped || wasStopped(turnID) || Task.isCancelled`，返回 `PresetPlayback(phrase: phrase, result: .stopped)`，否则 `.completed`（PP-5）。
  - `stop(turnID:)`：在锁内记录 `stoppedTurnIDs.insert(turnID)`，随后调用 `await audioIO.cancel(turnID: turnID)`。

#### 5.4 `FillerPolicy`（`Packages/MiniMateKit/Sources/MMConversation/Filler/FillerPolicy.swift`）
- **签名**：
  ```swift
  public struct FillerPolicy: Sendable, Equatable {
      public var threshold: Duration
      public var minTurnsBetween: Int

      public init(
          threshold: Duration = .milliseconds(1200),
          minTurnsBetween: Int = 3
      )

      public func shouldPlay(
          userSpeechEndedAt: TimeInterval,
          now: TimeInterval,
          firstTextArrived: Bool,
          currentTurn: Int,
          lastFillerTurn: Int?
      ) -> Bool
  }
  ```
- **精确边界口径**：
  - `firstTextArrived == true` → `false`（F-1）。
  - `!userSpeechEndedAt.isFinite || !now.isFinite` → `false`。
  - `elapsed = now - userSpeechEndedAt`；`thresholdSeconds = max(0, Double(threshold.components.seconds) + Double(threshold.components.attoseconds) / 1e18)`；若 `elapsed + 1e-9 < thresholdSeconds` → `false`（F-1，1 ns 容差防 IEEE-754 减法舍入假阴性）。
  - 若 `let lastFillerTurn`：
    - 若 `lastFillerTurn == currentTurn` → `false`（F-2，每轮最多一次）；
    - `effectiveMinGap = max(1, minTurnsBetween)`；若 `currentTurn - lastFillerTurn < effectiveMinGap` → `false`（F-1，如 `minTurnsBetween = 3`，第 1 轮垫场后第 2、3 轮禁止，第 4 轮起允许）。
  - 否则返回 `true`。

#### 5.5 引擎集成与诊断契约（`TurnMetrics` / `ConversationEngine` / `RealtimeTextConversationEngine` / `OfflineConversationEngine`）
- **`TurnMetrics.swift`**：
  - 新增静态键：
    - `public static let presetPlayMetricKey = "preset_play"`
    - `public static let fillerHandoffMetricKey = "turn_filler_handoff"`
  - 新增可选字段（默认 `nil`）：`fillerTriggeredAt: TimeInterval?`、`fillerEndedAt: TimeInterval?`、`substantialAnswerStartedAt: TimeInterval?`。
  - 计算属性 `public var fillerHandoffLatency: TimeInterval?`：仅当 `fillerEndedAt != nil`、`substantialAnswerStartedAt != nil` 且 `firstSentenceAt.map { $0 <= fillerEndedAt! } ?? false` 时返回 `duration(from: fillerEndedAt, to: substantialAnswerStartedAt)`（精确对应 FR-016「垫场播完前实质回答已到达」的衔接间隔）。
  - `record(into:includeFeedback:)` 追加写入 `fillerHandoffLatency`（键 `Self.fillerHandoffMetricKey`）。
- **在线引擎垫场与 F-3 并发预取（`RealtimeTextConversationEngine.swift`）**：
  1. `RealtimeTextConversationEngineConfig` 新增 `public var fillerPolicy: FillerPolicy = FillerPolicy()`（带默认值）。
  2. 公开构造新增带默认值的可选参数：`presetPlayer: (any PresetPlayer)? = nil`、`presetCacheStore: PresetCacheStore? = nil`、`presetIdentityProvider: (@Sendable () async -> PresetCacheIdentity?)? = nil`。
     - 优先使用显式注入的 `presetPlayer`；若未传 `presetPlayer` 但传了 `presetCacheStore`，由 `EngineActor` 内部构造 `DefaultPresetPlayer(cacheStore:, audioIO:, clock:, onEvent: emitEvent, onPlayLatency: { [weak self] latency in Task { await self?.recordPresetPlayLatency(latency) } })`。
     - 启动时（`start` / `startAdaptive`）若持有 `presetPlayer`，先 `await presetPlayer.preload()`（已预加载时幂等 O(1)）。
  3. 队列升级：`SentenceQueue` 泛化为 `PlaybackQueue` 承载 `enum PlaybackQueueItem: Sendable { case filler; case sentence(Sentence) }`，保持 FIFO 与 `finish()` 唤醒语义不变。
  4. **触发与计数**：
     - 维护会话级 `onlineTurnSequence: Int = 0`（每次 `start()` 重置为 `0`，重连不重置）与 `lastFillerTurnSequence: Int? = nil`。
     - 在线用户轮次（`!localTurn && cue == nil && greetingTrigger == nil`）在 `endUserSpeechLocally` 首次进入 `.thinking` 时：分配 `onlineTurnSequence += 1` 记入 `runtime.onlineTurnNumber`，若存在 `presetPlayer` 且 `firstTextAt == nil`，启动 `runtime.fillerTask`（`try await clock.sleep(for: config.fillerPolicy.threshold)`）。
     - 计时器到期时回到 `EngineActor`，同步核验：
       - `isStarted && !isStopping && !isOfflineTransport && !isMuted && gazeDecision != .paused && !repliesHeld && !isInterruptedBySystem`
       - `turnCoordinator.isActive(turnID) && turnCoordinator.phase == .thinking`
       - `runtime.hasPlayedFiller == false`、`metricsByTurn[turnID]?.firstTextAt == nil`
       - `config.fillerPolicy.shouldPlay(userSpeechEndedAt: userStoppedAt, now: clock.now.timeIntervalSince1970, firstTextArrived: false, currentTurn: turnNumber, lastFillerTurn: lastFillerTurnSequence)`
       - `await presetPlayer.hasReadyPhrase(in: "filler")` 为 `true`（在 `await` 后须再次核验上述 actor 状态与 `firstTextAt == nil` 防 Actor 重入竞态！）。
     - 全部满足后：标记 `runtimes[turnID]?.hasPlayedFiller = true`、`lastFillerTurnSequence = turnNumber`，将 `.filler` 入队 `queue`！
  5. **取消守卫**：
     - `handleRealtimeOutput(.textDelta)` 收到首字、`.responseDone`、以及 `cancelRuntimeAndPlayback` / `interruptActiveTurn` / `executeBargeIn1a` / `stop()` 均立即取消 `runtimes[turnID]?.fillerTask` 并置 `nil`；涉及中断播放的路径同步调用 `await presetPlayer?.stop(turnID: turnID)`。
  6. **`runPlaybackLoop` 垫场 + 并发预取实质首句**：
     - 当出队项为 `.filler` 时：
       - 并行启动 `followingTask = Task { await queue.next() }` 与 `prefetchTask`：
         - `prefetchTask` 等待 `followingTask.value`；若为 `.sentence(nextSentence)` 且 `await self.isFillerPlaying(turnID)` 仍为 `true`，立即调用 `ttsProvider.synthesize(nextSentence.text, emotion: nextSentence.emotion)` 预取全部音频块返回 `.prefetched(...)`；若垫场已结束才到达首句，直接返回 `.streaming(nextSentence)` 走低延迟流式首包！
       - 前台执行 `playFiller(turnID:)`:
         - 置 `runtimes[turnID]?.isPlayingFiller = true`、`playbackActive = true`、`metrics.fillerTriggeredAt = clock.now`；
         - 调用 `turnCoordinator.markAssistantSpeechStarted(for: turnID)` 发出 `.assistantSpeechStarted`；
         - 调用 `let playback = await presetPlayer.play(category: "filler", turnID: turnID, interruptible: true, emitsEmotion: true)`；
         - 置 `runtimes[turnID]?.isPlayingFiller = false`、`metrics.fillerEndedAt = clock.now`；
         - 若 `let playback`：记录 `debugRecords[turnID]?.fillerPhraseID = playback.phrase.id`、`markTurnHasPlayedAudio(turnID)`；
         - 若 `playback?.result == .stopped` 或 `!turnCoordinator.isActive(turnID)`：取消 `followingTask` 与 `prefetchTask`、`await queue.finish()` 并直接返回；
         - 否则进入主循环播放 `await prefetchTask.value`（若为 `.prefetched`，在 `< 5 ms` 内立即入队实质首句并在入队前记录 `metrics.substantialAnswerStartedAt = clock.now`）。
     - **指标纯净约束**：`playFiller` 绝不写入 `metrics.firstAudioChunkAt`、`metrics.firstAudioPlayedAt` 或 `recordingTurns[turnID].assistantText`；这些字段仅由实质回答的 `playSentence` 与 `recordTaggedSegments` 写入。
  7. **离线引擎复用预置短句（3A）**：
     - `OfflineConversationEngine` 公开构造新增 `presetCacheStore: PresetCacheStore? = nil`、`presetIdentityProvider: (@Sendable () async -> PresetCacheIdentity?)? = nil`、`presetPlayer: (any PresetPlayer)? = nil`（全带默认 `nil`）。
     - 当提供 `presetCacheStore` 时，自动为 `OfflineConversationDependencies` 装配：
       - `phraseSelector`: 仅在缓存就绪时调用 `cacheStore.selectPhrase(in: category, requirePreloadedAudio: true)`，否则回退静态首句；
       - `cachedAudio`: 读取 `cacheStore.preloadedAudio(forPhraseID: id)`（并记录 `preset_play` 耗时），返回 `nil` 时 `synthesisStream` 自动回退 `SystemTTSProvider`（`offline.tts`）。
  8. **调试与实时调参接口（4A）**：
     - `updateFillerPolicy(_ policy: FillerPolicy) async`：热更新 `config.fillerPolicy` 并刷新诊断快照（不重连、不中断当前轮）。
     - `playDebugPreset(category: String) async -> PresetPlayback?`：仅当 `isStarted && !isStopping && turnCoordinator.phase == .idle && !playbackActive && !isMuted && gazeDecision != .paused` 时，用临时 `turnID` 经 `presetPlayer.play(category: category, turnID: turnID, interruptible: true, emitsEmotion: true)` 播放一条预置短句（期间置 `playbackActive = true` 转发电平，结束后复位并 `emitCurrentDiagnostics()`）；非空闲或无就绪缓存时返回 `nil`。

#### 5.6 App 组合根与 UI 契约（`AppComposition` / `PresetPhrasesView` / `SettingsView` / `AvatarScreen` / `ConversationDebugPanel`）
- **`AppComposition.swift`**：
  - 持有 `@ObservationIgnored let presetCacheStore: PresetCacheStore`（init 注入默认 `PresetCacheStore()`，支持测试传入临时目录 store）。
  - 可观察状态：`private(set) var presetCacheStatus: PresetCacheStatus = .missing`、`private(set) var presetSynthesisProgress: PresetSynthesisProgress?`、`private(set) var isSynthesizingPresets: Bool = false`、`private(set) var presetSynthesisError: String?`、`private(set) var preloadedPresetCount: Int = 0`、`private(set) var presetCacheRevision: UInt64 = 0`。
  - `currentPresetCacheIdentity() -> PresetCacheIdentity?`：从 `profileStore.activeProfile(for: .emotionalTTS)` 提取 `(vendor: profile.driverID, voice: profile.voiceID ?? "", catalogVersion: presetCacheStore.catalog.catalogVersion)`；无 active profile 返回 `nil`。
  - `init`：异步启动 `refreshPresetCacheStatus(preloadIfReady: true)`（`-offlineIntentCalibration` 模式跳过）。
  - `refreshPresetCacheStatus(preloadIfReady: Bool = true)`：若非合成中，计算 `status(for: currentPresetCacheIdentity())`；若 `.ready` 且 `preloadIfReady`，预加载内存并更新 `preloadedPresetCount`；若非 `.ready`，清空内存缓存并将 `preloadedPresetCount = 0`；更新 `presetCacheStatus` 并 `presetCacheRevision &+= 1`。
  - `startPresetSynthesis()`：防重入；校验 active `.emotionalTTS` profile 与 Keychain 凭证；用 `DefaultPresetSynthesizer` 消费 `AsyncThrowingStream` 实时更新 `presetSynthesisProgress` 与 `presetCacheStatus = .partial(...)`；完成后调用 `refreshPresetCacheStatus(preloadIfReady: true)`；失败时写入脱敏错误并恢复真实磁盘状态（不覆盖旧缓存）。
  - `cancelPresetSynthesis()`：取消合成 `Task`，复位合成状态并刷新磁盘真实状态。
  - `makeConversationEngine(...)`：将 `presetCacheStore` 与 `presetIdentityProvider` 注入 `OfflineConversationEngine`。
- **`App/MiniMate/Screens/Settings/PresetPhrasesView.swift`**：
  - 顶部状态区：展示 `.ready` / `.stale(reason)` / `.missing` / `.partial(done, total)` 及对应中文提示、进度条、当前非敏感声音配置摘要、「生成预合成短句 / 重新生成 / 取消生成」按钮与脱敏错误提示。
  - 短句列表区：按 `PresetCatalog.bundled.orderedCategories` 分组展示全部 43 条，每条显示文本、情绪胶囊、缓存时长与「试听 / 停止」按钮。
  - 轻量只播 `PresetAuditionPlayer`（`#if os(iOS)` 用 `AVAudioPlayer(contentsOf:)` + `AVAudioSession.sharedInstance().setCategory(.playback, mode: .default)`；macOS/Preview 安全空操作）：播放新条目自动停旧条目，`.onDisappear` 立即停播，绝不碰 `AVAudioEngineIO` / 麦克风。
- **`AvatarScreen.swift` 首页 `.stale` 提示**：
  - 仅在 `case .stale = composition?.presetCacheStatus` 且 `dismissedStaleRevision != composition?.presetCacheRevision` 时，在顶部 overlay（`AvatarScreen.swift:1936-1988`）显示紧凑胶囊横幅：橙色警告图标 + `"预合成短句已过期"` + `NavigationLink("去更新") { PresetPhrasesView() }` + 关闭按钮。
- **`ConversationDebugPanel.swift`**：
  - `Self.metricKeys` 追加 `TurnMetrics.presetPlayMetricKey` 与 `TurnMetrics.fillerHandoffMetricKey`。
  - 轮次明细增加「垫场短句」与「垫场衔接」；`turnSubtitle` 在 `turn.fillerPhraseID != nil` 时附加 `· 垫场`。
  - 新增「预置短句与垫场（US3）」区：缓存状态、预加载条数、「试播预置短句（测 < 50 ms）」按钮（调用 `scene.playDebugPreset(category: "filler")` 并展示最近结果/拒绝提示）、`#if DEBUG` 垫场阈值滑杆（`200...2000 ms`，步长 `100 ms`，默认 `1200 ms`，调用 `scene.updateFillerThresholdMs(_:)`）。

---

### 6. 原子化施工步骤（自底向上，纯逻辑测试先行）

- **Step 1：先写纯逻辑与缓存单测红灯（T033 / T034）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/FillerPolicyTests.swift`（新增）、`Packages/MiniMateKit/Tests/MMConversationTests/PresetCacheTests.swift`（新增）
  - 改动要点：按 §7.1 写入 `FillerPolicy`（F-1/F-2/边界）、`PresetCatalog` 校验、`PresetCacheStore` 失效判定（P-3）与原子替换/失败回滚（P-2）、`PresetPlayer`（PP-1–PP-5）全量确定性测试。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'FillerPolicyTests|PresetCacheTests'
    ```
    （预期编译/断言失败红灯）

- **Step 2：扩展 `AudioIO` 播放结果 + 补全 `preset-phrases.json` + 实现 `PresetCatalog` / `PresetSynthesizer` / `PresetPlayer` / `FillerPolicy`（T036 / T037 / T038 纯逻辑）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift`、`Packages/MiniMateKit/Sources/MMConversation/Resources/preset-phrases.json`、`Packages/MiniMateKit/Sources/MMConversation/Presets/{PresetCatalog,PresetSynthesizer,PresetPlayer}.swift`、`Packages/MiniMateKit/Sources/MMConversation/Filler/FillerPolicy.swift`
  - 改动要点：按 §5.1–§5.4 实现全部契约，复用 `WAVCodec` 与 `MMCore.PlaybackResult`；`preset-phrases.json` 补齐 43 条且保持原 11 条 `.01` 原文与首位不变。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'FillerPolicyTests|PresetCacheTests|OfflineEngineTests'
    ```
    （预期全绿，含既有 `OfflineEngineTests` 零回退）

- **Step 3：先写引擎集成测试红灯（T035），再接入 `TurnMetrics` / `ConversationEngine` / `RealtimeTextConversationEngine` / `OfflineConversationEngine`（T038）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`、`Packages/MiniMateKit/Tests/MMConversationTests/OfflineEngineTests.swift`、`Packages/MiniMateKit/Sources/MMConversation/{TurnMetrics,ConversationEngine,OfflineConversationEngine,RealtimeTextConversationEngine}.swift`
  - 改动要点：
    1. 先在 `RealtimeTextEngineTests` 与 `OfflineEngineTests` 添加 §7.1 引擎集成测试并确认红灯；
    2. 按 §5.5 扩展 `TurnMetrics`、`ConversationDiagnosticsSnapshot`、`TurnDebugRecord`、`ConversationEngineDiagnostics`；
    3. 在 `RealtimeTextConversationEngine` 接入 `PlaybackQueueItem`、`FillerPolicy` 定时调度、垫场并发预取实质首句（F-3 `< 150 ms`）、全中断路径清理、以及离线 `PresetCacheStore` 复用与 `playDebugPreset`/`updateFillerPolicy`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter 'FillerPolicyTests|PresetCacheTests|RealtimeTextEngineTests|OfflineEngineTests|TurnMetricsTests'
    ```

- **Step 4：App 组合根、设置页管理/试听、首页 `.stale` 提示与调试面板接线（T039 / T040 工程支撑）**
  - 改动文件：`App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/Settings/PresetPhrasesView.swift`、`App/MiniMate/Screens/SettingsView.swift`、`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`
  - 改动要点：按 §5.6 完成 `AppComposition` 共享 `PresetCacheStore` 与合成/取消/刷新链路、`PresetPhrasesView`（含独立 `AVAudioPlayer` 试听）、`SettingsView` 入口与 `.emotionalTTS` 变更联动、`AvatarScreen` 顶部 `.stale` 横幅、`ConversationDebugPanel` US3 诊断与调参区。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 5：全量单测 + iOS 条件编译 + 静态检查与隐私红线扫描**
  - 运行 §7.2 全部门禁命令，确认零失败、零新增警告、零密钥/厂商敏感泄漏。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言或 `Task.sleep` 竞态）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `FillerPolicyTests.swift` | 正例 | 首字未到达、已满 `1200 ms`、首次垫场（`lastFillerTurn == nil`） | `shouldPlay == true` |
| `FillerPolicyTests.swift` | 边界 | `elapsed == 1199 ms` vs `1200 ms`；`lastFillerTurn = 1` 时 `currentTurn = 2, 3` 均 `false`，`currentTurn = 4`（间隔 `>= 3`）为 `true` | 逐点精确布尔断言（覆盖 F-1 精确边界） |
| `FillerPolicyTests.swift` | 边界 / F-2 | `firstTextArrived == true` 即使超 5 s；同轮 `currentTurn == lastFillerTurn`（即使 `minTurnsBetween == 0`） | 均严格返回 `false` |
| `FillerPolicyTests.swift` | 异常反例 | `userSpeechEndedAt` 或 `now` 为 `NaN` / `infinity` / `now < userSpeechEndedAt` | 严格返回 `false`（不崩溃） |
| `PresetCacheTests.swift` | 正例 | `PresetCatalog.loadBundled()` 完整性校验 | `catalogVersion >= 1`、`phrases.count >= 40`、ID 全唯一、包含全部 9 个 `ActionTag` 的 `action.<rawValue>` + `action.smile` + 8 核心类别、既有 11 条 `.01` ID 与文本居各类别首位 |
| `PresetCacheTests.swift` | 正例 / P-1 & P-2 | `DefaultPresetSynthesizer.synthesizeAll()` 用 `FakeTTSProvider`（分别测试 24 kHz 与 16 kHz 输入重采样）合成到临时目录 | 进度流严格递增 `0...N`；`active/manifest.json` 存在且 `sampleRate == 24_000`；无残留 `.staging-*` 目录；`status() == .ready` |
| `PresetCacheTests.swift` | 边界 / P-3 | 切换 `vendor`、切换 `voice`、升级 `catalogVersion`、无 active profile、损坏 JSON、缺失单个 WAV 文件 | 分别精确返回 `.stale(.vendorChanged)`、`.stale(.voiceChanged)`、`.stale(.catalogVersionChanged)`、`.stale(.profileUnavailable)`、`.stale(.corrupted)`、`.partial(done: N-1, total: N)` |
| `PresetCacheTests.swift` | 异常反例 / P-2 | 已有旧 `v1` 有效缓存；二次合成 `v2` 在第 3 条抛出 `TTSError.synthesisFailed` 或中途取消流 | 抛出预期错误、所有 `.staging-*` 已删除、旧 `active/` 目录与 `manifest.json` 内容字节级完好未受损 |
| `PresetCacheTests.swift` | 异常反例 | 并发重复调用 `synthesizeAll()`；空音频输出；manifest 含 `../evil.wav` 路径穿越 | 分别抛 `.alreadySynthesizing`、`.emptyAudio`、判定为 `.stale(.corrupted)` 且不读取目录外文件 |
| `PresetCacheTests.swift` | 正例 / PP-1–PP-5 | `DefaultPresetPlayer` 预加载、同类别连续播放不重复、`interruptible: false` 经 `AudioIO.flush()` 不中断、`emitsEmotion: false` 不发 `.assistantEmotion`、`stop(turnID:)` 返回 `.stopped` | 断言 `emittedEvents` 精确内容、`enqueuedItems.interruptible` 精确值、`playback.result == .completed / .stopped`、失效缓存后 `preload()` 清空内存且 `play()` 返回 `nil` |
| `RealtimeTextEngineTests.swift` | 正例 / F-1 & F-3 | 使用 `EngineManualClock`：首字在 `1.5 s`（> `1.2 s`）才到达，垫场于 `1.2 s` 触发且播放持续 `1.0 s`（`FakeAudioIO(simulatedPlaybackDelay: .seconds(1))`），实质首句在 `1.5 s` 到队并并发预取 | 精确断言事件序列 `[.userSpeechStarted, .userSpeechEnded, .assistantSpeechStarted, .assistantEmotion(.neutral), .assistantEmotion(<real>), .assistantSpeechEnded]`（无重复 `.assistantSpeechStarted`）；实质首句在垫场结束后入队且 `fillerHandoffLatency < 0.15`；`debugRecords.fillerPhraseID != nil`；`recordingTurns` 不含垫场文本；`ttsFirstChunkLatency >= 0` 未被污染 |
| `RealtimeTextEngineTests.swift` | 边界 / F-1 | 首字在 `1.1 s`（< `1.2 s`）到达 | `PresetPlayer` 0 次调用、`fillerPhraseID == nil` |
| `RealtimeTextEngineTests.swift` | 边界 / F-1 & F-2 | 连续 4 轮慢响应（每轮首字均 `1.5 s` 后到达） | 仅第 1 轮与第 4 轮触发垫场，第 2、3 轮不触发（间隔 `>= 3` 轮） |
| `RealtimeTextEngineTests.swift` | 异常反例 | 垫场播放期间触发 `interrupt()` 或 1a 声学打断；以及缓存 `.stale`/未就绪时超 `1.2 s` | 打断后 `PresetPlayer.stop(turnID:)` 被调用、`.assistantSpeechEnded` 成对发出、无残留 waiter/task；缓存未就绪时跳过垫场不调用云端 TTS 且不发虚假 `.assistantSpeechStarted` |
| `OfflineEngineTests.swift` | 兼容回归 | 离线引擎接入就绪 `PresetCacheStore` vs `.stale` `PresetCacheStore` | 就绪态直接播放预合成 24 kHz 音频（`SystemTTSProvider` 0 次请求）；`.stale` 态自动回退 `SystemTTSProvider`；既有全量 `OfflineEngineTests` 零改动全过 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测（沙盒兼容缓存路径）
cd Packages/MiniMateKit && \
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
swift test --disable-sandbox --filter 'FillerPolicyTests|PresetCacheTests|RealtimeTextEngineTests|OfflineEngineTests|TurnMetricsTests'

# 2. 全量纯逻辑单测
cd Packages/MiniMateKit && \
CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache \
SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache \
swift test --disable-sandbox

# 3. 包内模块 iOS 条件编译（验证 #if os(iOS) 分支）
cd Packages/MiniMateKit && \
xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO && \
xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug & Release 无签名构建
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release \
  -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 格式/空白与仓库状态核验
git diff --check
git status --short
```

#### 7.3 T040 真机验收清单（实现复审通过后由用户在真机执行）
1. **SC-006（quickstart 第一节）**：
   - 真机进入「设置 > 预合成短句 > 生成」，确认进度推进至 `43/43`、状态变为「已就绪」。
   - 逐类试听多条短句，确认与在线回答音色一致。
   - 回到形象页打开「对话调试面板 > 预置短句与垫场 > 试播预置短句」多次，查看「延迟指标」中 `preset_play` p50/p90，确认 `< 50 ms`。
   - 临时修改 TTS 音色（或切换配置），返回首页确认出现顶部 `.stale` 横幅；改回/重新生成后横幅消失。
   - 断网验证离线指令与断网/回网提示使用同音色预合成音频而非系统机械音。
2. **SC-007（quickstart 第五节 + 阈值校准）**：
   - 先用默认 `1200 ms` 进行 20 轮在线对话（含若干复杂开放问题如「帮我想个周末计划」），观察调试面板每轮 `turn_first_text` 与垫场标记，确认仅 `> 1200 ms` 轮次触发且无连续两轮触发。
   - 若 Wi-Fi 环境下云端首字全程 `< 1200 ms` 未自然触发，将 `#if DEBUG` 垫场阈值滑杆临时调低至 `200–300 ms` 实测 5 轮，核对垫场播放后实质回答自然衔接且 `turn_filler_handoff < 150 ms`、无连续触发、打断正常；测试后核对是否需按实测首字分布微调生产默认阈值。
   - 将实测数据回写 `specs/004-m3-memory-offline/research.md` 与 `quickstart.md`（仅在用户确认验收收口后勾选 `tasks.md`）。

---

### 8. 项目附加产出要求
- **验收收口时同步更新 `docs/CODEBASE_MAP.md`**（待用户确认验收后一并落盘）：
  - `MMConversation` 职责表补充 `Presets/`（`PresetCatalog`、`PresetCacheStore`、`PresetSynthesizer`、`PresetPlayer`、`Resources/preset-phrases.json` 43 条）与 `Filler/FillerPolicy` 及在线引擎垫场并发预取、离线引擎复用预合成短句。
  - `App/MiniMate/Screens/` 补充 `Settings/PresetPhrasesView`、首页 `.stale` 横幅与 `ConversationDebugPanel` US3 诊断/试播/DEBUG 阈值滑杆。
  - `AppComposition` 说明补充应用级 `PresetCacheStore` 与 `.emotionalTTS` 变更刷新联动。
- **验收收口时同步更新 `docs/HANDOFF_LEDGER.md`**：记录 `004 US3` 关键契约变更、全量单测新基线与 T040 实测结论（保持台账 `≤ 100` 行）。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、SwiftUI 间距/文案微调、注释与格式调整（不改变对外契约、资源 ID 与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改 §4.1 文件改动表之外的文件；
  3. 需要改写既有测试（尤其是 `OfflineEngineTests` / `RealtimeTextEngineTests` / `GreetingEngineTests`）的预期断言；
  4. 需要放宽隐私红线、Keychain 边界或引入第三方依赖；
  5. 实测发现新的系统框架或构建阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->

---

## 复审闭环摘要

- **闭环结果**：共 2 轮，一致通过（阻断项 = 0，非阻断建议 = 0）；实现与复审节点均已回收。
- **通道与模型**：隔离单节点 `implementer`（`gemini-4-neon-medium` / Gemini 4 Neon (Medium)，触发原因：改动表 19 文件 > 8 文件）；独立只读 `reviewer`（标准档，`gemini-4-neon-high` / Gemini 4 Neon (High)）。
- **Round 1（4 阻断 + 3 非阻断，全部采纳并根因修复）**：
  1. 修复 `RealtimeTextEngineTests.fillerTriggersAfterThresholdAndHandsOffSeamlessly` 与 `PresetCacheTests` 时钟/yield 竞态；
  2. 为 `AppComposition.startPresetSynthesis` / `cancelPresetSynthesis` 新增单调 `presetSynthesisGeneration` 代际守卫；
  3. 为 `EngineActor.playDebugPreset` 补齐 `isDebugPresetInFlight` / `activeDebugPresetTurnID` 重入守卫与全停播路径联动，并补回归单测；
  4. 修复 `EngineActor.playFiller` 返回 `nil` 时脏写 `fillerEndedAt` 与残留 `playbackActive` 问题，并补回归单测；
  5. 同步采纳 3 项非阻断优化：`PresetCacheStore` O(1) 预加载内存快路径、`PresetPhrasesView` 离页取消任务与 `ObjectIdentifier` 回调防护、`executeBargeIn1b` 同步取消 `fillerTask`。
- **Round 2（0 阻断 / 0 非阻断）**：全部 4 项阻断与 3 项优化核验关闭，快照字节级零漂移。
- **最终全量门禁实测**：全量纯逻辑单测 **672/672（70 suites）** 通过（目标 3 项竞态/回归测试连续 **5/5** 通过）；`MMAudio` / `MMConversation` iOS 构建、App Debug & Release iOS Simulator 构建与 `git diff --check` 均通过（退出码 `0`）。T040 真机验收待用户执行。
- **验收后补充（方案 A 自动静默生成，2 轮标准档复审一致通过，0 阻断）**：主会话直出完成（`AppComposition.swift`、`SettingsView.swift`，`gemini-4-neon-medium`），由独立只读 `reviewer-v2`（`gemini-4-neon-high`）复审 2 轮，Round 1 修复刷新意图合并（`pendingAutoPresetSynthesis`）、在途合成快照校验（`ActivePresetSynthesisSnapshot`）与 `SettingsView` 仅激活项重置守卫 3 项阻断 + 残余报错清理，Round 2 零阻断通过；全量单测 **672/672（70 suites）**、App Debug/Release iOS Simulator 构建与 `git diff --check` 均通过。
