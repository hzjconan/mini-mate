# Codebase Map

> 仅作冷启动导航与种子线索；与真实代码冲突时以代码为准，并在变更模块边界/入口/公共设施时同步更新。

## 1. 模块 / 子包职责表

| 路径 | 职责边界 |
| :--- | :--- |
| `App/MiniMate/` | iOS 26+ SwiftUI App 与组合根（`MiniMateApp`、`AppComposition`、`Power/ScreenBrightnessController`）；objectVersion 77 文件系统同步组，新增文件自动纳入 target |
| `App/MiniMate/Screens/` | 主页面与调试面板：`HomeView`（avatar-first 导航壳，仅 `NavigationStack { AvatarScreen() }`）、`AvatarScreen`（首屏即形象页，导航栏右上齿轮 push 设置页；顶部 `.stale` 预置短句轻提示横幅；含 `AvatarScene` 60 Hz 渲染、感知/`GazeGatePolicy`/`.shush` 单向静音/对话/首次自我介绍自动触发协调/011 `SongCoordinator` 订阅与动态绑定/DEBUG 点播拒绝原因状态/注视状态接线、008 US2 `PresenceTierPolicy`/`PowerProfileResolver`/`ScreenBrightnessController`/`WakeLatencyTracker` 与 D3 背景过渡、008 US4/US5 低电量与热状态实时降档订阅/单方向光 `2300`/永久轻量化 `renderingEffects`、队尾相邻 `.assistantAudioLevel` 合并与退场残余清理、底部语音状态胶囊开关与 `.muted`/`.paused`/动作/口型电平展示，主界面无常驻静音按钮）、`DiagnosticsView`、`SettingsView`（三用途动态多配置与 Active 切换、设置 > 记忆 / 预合成短句 / 小瓜的歌本入口、激活 `.emotionalTTS` 变更联动自动合成）、`Settings/MemoryView`（Debug/Release 均可用，按类列出长期事实含过时标记与来源时间、左滑删事实/近期会话摘要、四表统计、明文导出 `.fileExporter`（纯内存 `MemoryArchiveDocument`）、合并导入 `.fileImporter` 与二次确认全清）、`Settings/AudioFileAuditionPlayer`（共享独立只播 `AVAudioPlayer` 试听播放器，不碰 VPIO/麦克风）、`Settings/PresetPhrasesView`（预合成短句状态/生成/取消/分组列表 + 共享试听）、`Settings/SongBookView`（011 小瓜的歌本：最近演唱倒序列表、没唱完标记、离线回听、详情含歌词/缘由/来源人话/引用记忆删除联动、左滑删除、二次确认清空、存储占用页脚与 `#if DEBUG` 哈希溯源校验）、`ProviderProfileEditorSheet`、`Debug/AvatarDebugPanel`（含嘟嘴预设权重微调、嘘手势计数与静音姿态预览、「能耗与在场（008）」全字段/10–600 s 无人判定滑块/背景预览、10/60 分钟压测与 `M_wake` 指标展示导出）、`Debug/ConversationDebugPanel`（连接/闸门/实时输出电平/轮次指标含 `preset_play` 与 `turn_filler_handoff`/打断与停口令调参/`playbackGain` 与口型短停顿保持 `0–800 ms` 滑杆/`raisedBoostDB` 滑杆/视线软闸门与静音调试开关/M_bargein/DEBUG TTS 网络探针/US3 预置短句试播与 `200–2000 ms` 垫场阈值滑杆/自我介绍问候普通/定向预览、重置、点播结果与拒绝原因、note active、上下文同步与主动拦截状态/011「小瓜唱歌」分组含阶段、分段耗时、来源、同步状态、模拟失败、仅内存注入情绪与 3 敏感+2 普通夹具记忆、创作与唱歌预览/对话保存四表记录数）、`Debug/PhotoDebugPanel`（005 US1 拍照技术探针：取帧方式/视频格式/测试拍照/取景预览/离屏快照/口型数值样本/人脸丢失统计导出） |
| `App/MiniMate/Resources/Avatar/` | 真机打包 3D 资产：`minimate.usdz` 与 `minimate.actions.json`（由 `Assets/avatar/auto-build` 产出并字节同步） |
| `App/MiniMate/Resources/shutter.caf`、`photo-phrases.json` | 005 自制快门音效（24 kHz 单声道 16-bit PCM，120 ms）与拍照预合成短句目录（`catalogVersion: 2`，随 `AppComposition` 合并进 `PresetCatalog`）。 |
| `App/MiniMate/Photo/` | 005 App 层拍照适配与浮层：`PhotoFlowCoordinator`（桥接 `PhotoFlowRunner`、`AvatarScene`、静音/后台/能耗防休眠与调试注入）、`PresetCountdownVoice`（复用 004 `PresetPlayer` 与 `SilentCountdownVoice` 降级）、`AudioFeedbackAdapter`（经共享 `AudioIO` 非可打断轨道播快门音）、`PhotoOverlays`（提示/倒数、右上镜像预览、右下缩略图、全屏大图与权限引导）。 |
| `App/MiniMate/Song/` | 011 App 层唱歌浮层与动效：`SongOverlays`（2A 等待阶段胶囊含 `.rendering` 迷你均衡器、等待谱曲双侧氛围动效 `SongComposingAmbienceOverlay`、3A 演唱双侧音符飘动动效，遵守 Reduce Motion 与热态/低电量降级）。 |
| `Packages/MiniMateKit/Sources/MMCore/` | 零外部依赖核心领域模型与基础设施：`Clock`/`SystemClock`、`EmotionTag`、`ActionTag`、`UserEmotion`、`AssistantCommand`（含 `sing`/`singAgain`）、`AvatarCue`、`PlaybackResult`、`ConnectionState`、`GateState`/`GateThreshold`/`GazeGateDecision`、`BargeInReason`/`ConversationEvent`、`Metrics/LatencyRecorder`、`Metrics/StabilitySessionRecorder`、`TextLLMProvider`/`TextLLMJSONSchema`/`TextLLMError`、`MemoryContextRefresh`/`MemoryRefreshReason`、`SceneLifecycle`场景状态/代际守卫、`ConversationLifecycleCoordinator` 跨页面全局单一对话槽位与 FIFO 清理仲裁器、`EmissionThrottle`、008 `Power/`（`PresenceTierPolicy`、`PowerProfileResolver`、`BrightnessSession`、`BrightnessTransitionCoordinator`、`WakeLatencyTracker`） |
| `Packages/MiniMateKit/Sources/MMDiagnostics/` | 端侧能力探测（V1–V3：`ARKitProbe`、`FoundationModelsProbe`、`NLEmbeddingProbe`、`SpeechProbes`、`EmbeddingSmokeTest`）与 `DiagnosticsRunner` |
| `Packages/MiniMateKit/Sources/MMSecurity/` | 厂商无关多供应商配置与安全存储：`ProviderRole`（含 `.songRenderer`）、`ProviderProfile`（含可选 `memoryModelName`）、`ProviderProfileStore`（`JSONFileProviderProfileStore` / `InMemoryProviderProfileStore`）、按 `profileID: UUID` 键控的 `CredentialStore`/`KeychainCredentialStore` v2（主+副凭证） |
| `Packages/MiniMateKit/Sources/MMPerception/` | 本地感知层：`PerceptionSource` 协议（含 008 `setGestureRates`/`setFaceTrackingRate` 默认实现）、`PerceptionFeatures`（含 `GestureKind.shush`）、`ARKitPerceptionSource`（`#if os(iOS)`，TrueDepth + `AdaptiveGestureRate` 按需提频 + 有手门控人脸框与 Vision 请求复用 + 1.5 s 遮挡缓存 + 热降频 + 只读 `currentFaceTrackingFramesPerSecond`）、`ScriptedPerceptionSource`、`FaceSignalDeriver`、`HandGestureClassifier`（`wave`/`heart`/`thumbsUp`/`shush`）、`LookingAtScreenDetector`、`OneEuroFilter`、`ThermalGesturePolicy`、`AdaptiveGestureRate` |
| `Packages/MiniMateKit/Sources/MMEmotion/` | 情绪与注意力状态机：`EmotionStateMachine`、`RuleBasedEmotionStateMachine`（含 `.muted` 持续「嘟嘴 + 猫耳耷拉」、`.paused → .idle`、011 等待谱曲动态构思循环与 `setSingingActive(_:)` 演唱期身动眼稳律动）、`AvatarState`/`AvatarPose`（含 `earDroop: Float`、`bodyRotation: SIMD3<Float>`）、`ReactionRules`、`ExpressionPreset`（+ `Resources/expression-presets.json`）、`InternalExpressionPreset`（内部 `pout` 嘟嘴预设）、`MirrorCorrelationEvaluator`、`TrackLatencyTracker`、`ReflexLatencyTracker`、`FeedbackLatencyTracker` |
| `Packages/MiniMateKit/Sources/MMAvatar/` | 形象渲染层：`AvatarRenderer` 协议、`RealityKitAvatarRenderer`（`#if os(iOS)` 骨骼/形态键/动作驱动、`J_Opt_L/R_CatEar` Head-frame 猫耳耷拉合成与 `Spine`/`Chest`/`UpperChest` 躯干律动及上臂惯性跟随）、`RecordingAvatarRenderer`、`ActionClipManifest`、`AnimationNameMatcher`、`BlendShapeIndex`、`HeartEffect`、`IdleMotionLayer`、005 `AvatarFraming`/`AvatarOffscreenSnapshotter`/`TransparentImageCropper`（共享构图、离屏影子快照、透明裁剪） |
| `Packages/MiniMateKit/Sources/MMAudioObjC/` | 零第三方依赖内部 ObjC 目标（仅 `Foundation`）：`MMObjCExceptionCatcher`（`NS_NOESCAPE` `+perform:error:` 将 ObjC `NSException` 转为 Swift `NSError`） |
| `Packages/MiniMateKit/Sources/MMAudio/` | 音频数据、设备音频与收音闸门：`AudioFormatDescription`、`AudioTimeMark`、`AudioChunk`、`OutputLevelMeter`（`OutputLevelEnvelope` 预增益 20 ms 对数包络 + `buildForSinging` 唱歌专用包络映射 + `OutputLevelSmoother` 短停顿小口托底与柔落，默认 350 ms 可热更新）、`PCMConverter`（`AVAudioConverter` 流式/一次性 16-bit 单声道重采样）、`WAVCodec`/`PCMByteAligner`、`PreRollBuffer`（含 `snapshot()`）、`GazeGatePolicy`（四规则视线软闸门）、`VoiceGateStateMachine`、`VoiceActivityGate`/`EnergyVoiceGate`、`SpeechDetectorGate`、`BargeInDetector`/`BargeInGazeTracker`/`BargeInParams`、`StopPhraseRecognizer`/`StopPhraseMatcher`/`StopPhraseAudioGain`/`OnDeviceStopPhraseRecognizer`、`VoiceCommandMatchers`（`MuteCommandMatcher`/`WakeWordMatcher`/`VoiceCommandParams`）、`SelfIntroCommandMatcher`（注视期自我介绍保守整句匹配与识别偏置词表）、`AudioSessionLeaseCoordinator`（进程级租约锁）与 iOS `AudioSessionController`、`ObjCExceptionBridge`/`AudioEngineFormatValidation`/`AudioEngineStartOrchestrator`（6 步严格构图 + 120 ms 瞬态重试 1 次 + 独立隔离销毁）与 iOS `AudioIO`（vDSP 零堆分配输入采样转换 `AudioSampleConverter` + 按播放启停 40 Hz 输出电平定时器 `OutputLevelTimerPolicy` 与序列化归零收尾）/测试用 `FakeAudioIO` |
| `Packages/MiniMateKit/Sources/MMConversation/` | 语音对话核心纯逻辑、通用传输、驱动注册表与 M2/M3 云端适配器：`TagParser`、`SentenceSplitter`、`ActionTimingResolver`、`Persona`（+ `Resources/persona.md`）、`Greeting*`（固定三句脚本、随机互动问题、状态持久化、首次自动触发策略与 DEBUG 定向 preview）、`ScriptedContextTracker`（泛化自 `GreetingContextTracker`，统一管理 greeting 1 轮 / song 6 轮互斥上下文 note 生命周期，保留 `GreetingContextTracker` 源码兼容包装）、`Song/`（011 歌曲选题/过滤/校验/创作/歌本/渲染/编排：`SongTypes`、`SongMoodDirection`、`SensitiveTopicFilter`、`SongBriefBuilder`、`SongDraftValidator`、`TextLLMSongComposer`、`SongInstructions`、`FileSongBookStore`/`InMemorySongBookStore`（含 `loadAudio(for:)`）、`SongRenderer`/`FakeSongRenderer`、`VolcMusicProtocol`（含歌词字数动态时长估算）、`VolcMusicSongRenderer`/`VolcMusicSongRendererDriver`、`SongCoordinator`（App 级跨离页/短暂后台保活、`readyToPerform` 顺延开唱、`SongCancelIntentMatcher`、CO-8 `singAgain` 重放与空歌本提示））、`Presets/`（`PresetCatalog`/`PresetCacheStore` 单活 `active/` 原子替换与 O(1) 内存快路径、`PresetSynthesizer`、`PresetPlayer` + `Resources/preset-phrases.json` 43 条短句）、`Filler/FillerPolicy`（默认 `1200 ms`/间隔 3 轮垫场策略）、`ConversationEngine`/`RealtimeTextConversationEngine`（共享收音与播放运行体、在线垫场与并发首句 TTS 预取、greeting/song 伪轮含 `performSong`/`waitForSongEnd`/`setSongComposing`/`performSongNotice`、演唱期仅明确停口令打断与 `M_bargein`、首次保护播放/普通打断分流、1b/greeting teardown 线性化、注视期自我介绍云端 commit 前拦截与无文本拦截状态诊断、在线/离线切换及旧帧上传边界）、`EngineSwitcher`/`OfflineConversationEngine`/`Offline/IntentMatcher`/`LocalTranscriber`（端侧中文转写、闭集指令、共享预合成同音色复用与固定兜底）、`TurnCoordinator`/`TurnMetrics`、`RealtimeTextSession`/`FakeRealtimeTextSession`/`Realtime/BailianRealtimeSession.swift`（Manual commit/create + mid-session `updateInstructions`）、`Text/BailianTextLLMProvider.swift`（同域 `wss→https` 推导、`enable_thinking: false`、可传自定义 `TextLLMJSONSchema` 且默认记忆抽取 schema 与脱敏遥测）、`TTSProvider`/`TTSEmotionMapping`/`FakeTTSProvider`/`TTS/DoubaoTTSProvider.swift`/`TTS/SystemTTSProvider.swift`、`TTSNetworkProbe`、`Transport/`（`SecretRedactor`/`WebSocketTransport`/`HTTPStreamingTransport`/`HTTPDataTransport`/`FixtureRecordingTransport`/`GzipCodec`）、`Registry/`（`ProviderDriverDescriptor`/`RealtimeTextLLMCapableDriver`/`SongRendererDriver`/`ProviderRegistry`/`BuiltInMockDrivers`） |
| `scripts/treasure_replay/` | 014 [阶段总结与后续计划](../specs/014-treasure-box/experiment-progress.md#阶段总结与后续计划)。rt0–rt5 覆盖实时文本协议、选材与复述，sampling_cross、regression、cue 对应采样、回归与摘要去重的离线归档。百宝箱的[实验进度、最新对照与复现入口](../specs/014-treasure-box/experiment-progress.md)。[统一路由与原创](../specs/014-treasure-box/conversation-routing.md)对应 US6、C5、P6、Q9。route_bg_report.py 回放原 R-B 新题，旧调用分数不衡量原创质量。014 B+C v3 合成实验离线回放。用 `python3 -B scripts/treasure_replay/replay.py` 校验归档、重算候选与评分。`--prepare 14` 只生成修订开发题和置换计划。见[回放与归档规程](../specs/014-treasure-box/llm-combined-v3-replay.md) |
| `Packages/MiniMateKit/Sources/MMProbeCore/` | 014 `TreasureProbe`、`TreasureFixtures`、`TreasureProbeReport`、`TreasureSpeech` 负责百宝箱语料、编排、评分与本地语音合成。`ProbeRunner` 将 `treasure --suite retrieval` 分派到 `TreasureRetrievalProbe`，由 `TreasureRetrievalIndex`、`Calibration`、`Frozen` 与 `RetrievalReport` 负责排序、校准、冻结校验和判分。`--suite llm-retrieval` 由 `TreasureLLMRetrieval` 验证 50 条全量候选。插件化评测核心库（内部 target，供 CLI 与单测复用，不进 App target）：`ProbeArguments`、`ProbeReport`、`ProbeRunner`（按 `--driver <id>` 选择驱动）；`MemoryTextProbe` 支持 memory-text 文本记忆 probe、`--thinking default|off`、prompt variants（生产对照至冻结候选 `compact-contract-v12`）、strict/merge 双口径与脱敏语义诊断；`SingProbe`、`DoubaoSingModeProbe`、`VolcMusicProbe` 支持 011 R1 `sing`（路线 a/b/c/`volc-music`）与 `sing-blind` 盲听探针；`SongComposeProbe` 支持 011 R4 `song-compose` 20 样例词曲编创探针 |
| `Packages/MiniMateKit/Sources/MMProbeCLI/` | macOS 命令行工具 `mm-probe` 入口（`treasure` / `list-drivers` / `realtime` / `tone-suite` / `tts` / `record-fixture` / `memory-text` / `sing` / `sing-blind` / `song-compose`） |
| `Packages/MiniMateKit/Sources/MMMemory/` | 本地记忆存储，含四个 SwiftData 模型、`MemoryStore`（冷启动修复与 `applyRetention()`、公开 `deleteFact`/`deleteSummary`/`clear`/`tableCounts`/`preview`/`exportArchive`/`importArchive`，`moodSessions()` 排除 `"imported"` 占位会话）、`MemoryRetentionPolicy`（纯函数 RT-1–RT-8）、`MemoryArchive`/`MemoryArchiveCodec`（`minimate.memory` v1 两阶段校验编解码）、`TurnRecorder`（顺序写入、停止屏障与 `invalidate()` 失效保护）、`TokenEstimator`。`ContextTypes` 公开 `Identifiable` 值快照与 `MemoryTableCounts`、`MemoryFactGrouping` 纯逻辑 5 类中文分组与确定性排序、`SessionContextBuilder` 本地分段预算（人格仅诊断）、`MoodTrend` 最近三会话、`FactMerger` 边界加固纯合并（复用静态规范化工具）；`MemoryMaintenance` 单 flight FIFO、`compact-contract-v12` 单源 prompt、30 秒 deadline/结构重试、原子 commit 与 `recoverPending` 早停。生产依赖仍仅 `MMCore`。 |
| `Packages/MiniMateKit/Sources/MMPerception/PhotoCapture.swift` 及同目录拍照工具 | `PhotoCaptureSource`、`MouthActivitySource`、取帧与口型值类型，`ScriptedPhotoCaptureSource`、`ScriptedMouthActivitySource`、`FaceTrackAssociator`、`InnerLipOpenness`；005 真机扩展为 `ARKitPerceptionSource+PhotoCapture`（`currentFrame` 取帧、方向转换、预览流）、`ARKitPerceptionSource+MouthActivity`（ARKit/Vision 双路口型）、`PhotoImageConversion` 与 `MouthVisionRatePolicy`。 |
| `Packages/MiniMateKit/Sources/MMPhoto/` | 005 拍照模块，App 已链接，依赖 `MMCore` 和 `MMPerception`。包含 `PhotoFlowController`（纯值状态机）、`PhotoFlowRunner`（actor 编排器）、`PhotoAttemptMetrics`、`PhotosLibraryWriter`（`#if os(iOS)` `.addOnly` 事务写入）、流程数据与注入协议、`CornerPlacement`、`PhotoCompositor`（HEIC 优先、JPEG 回退）、`SpeakingMotionDetector`、`SilentCountdownVoice` 和 `Fakes/`。 |
| `Packages/MiniMateKit/Tests/` | Swift Testing 套件（`MMCoreTests`、`MMDiagnosticsTests`、`MMSecurityTests`、`MMPerceptionTests`、`MMEmotionTests`、`MMAudioTests`、`MMConversationTests`、`MMMemoryTests`、`MMPhotoTests`、`MMAvatarTests`），macOS 下 `swift test` 直接运行 |
| `Assets/avatar/auto-build/scripts/` | Blender 5.3 + Python 自动化 3D 形象构建、动作时间线、USDZ 导出、渲染与确定性校验管线（Phase 0 / Phase 1 及 GLB A/B 对比管线 `glb_ab_common.py`、`build_glb_route{1,2}.py`、`export_glb_ab.py`、`validate_glb_ab.py`、`render_glb_ab.py`） |
| `scripts/` | 本机运维脚本：`deploy-ios.sh`（零依赖一键编译、安装并启动到真机）、`release.py`（GitHub tag/release 发布与 dry-run，不上传安装包）、`tests/test_release.py`（release 纯逻辑 unittest） |
| `specs/` | Spec Kit 规格/计划/任务与跨 feature 契约（索引见 `specs/README.md`）。百宝箱[单次回答实验计划](../specs/014-treasure-box/answer-single-plan.md)，检索设计草案见 `specs/014-treasure-box/retrieval-design.md` |
| `docs/` | 选型依据（`tech-selection.md`）、执行单（`handoffs/`）、偶发问题追踪（`docs/issues/`）、发布流程（`release-process.md`）、架构与排查文档（`avatar-action-binding-issue.md`、`CODEBASE_MAP.md`、`HANDOFF_LEDGER.md`） |
| `issues/` | 根目录开放问题追踪：当前含模型输出带取值闭合标签 `</kind:value>` 导致标签文本被朗读的待治理问题 |

## 2. 外部入口清单

- **iOS App 入口**：`App/MiniMate/MiniMateApp.swift`（`@main MiniMateApp` → `HomeView`，注入 `AppComposition`）
- **组合根**：`App/MiniMate/AppComposition.swift`（构造 `SystemClock`、`KeychainCredentialStore`、`ARKitPerceptionSource`、`RuleBasedEmotionStateMachine`，持有应用级 `ConversationLifecycleCoordinator`、共享 `PresetCacheStore`（冷启动预加载 + 默认自动静默生成与手动合成/取消状态管理）以及 011 应用级 `SongCoordinator` 与 `FileSongBookStore`（含 `reloadSongProvider()`、后台写歌续命窗口与 `existingMemoryFactIDs()`），初始化磁盘存储并在冷启动恢复会话与执行 `applyRetention()`，提供记忆导出/合并导入入口，为实时对话引擎接入 `TurnRecorder`）
- **在线/离线组合**：`AppComposition.makeConversationEngine` 通过共享 `OfflineConversationEngine` 与 `PresetCacheStore` 接入 `NWPathMonitor`、本机转写、同音色预合成短句（失效回退 `SystemTTSProvider`）。离线识别只用闭集词表，句向量阈值因真机盲验未增加命中而保持关闭。
- **对话落盘**：`RealtimeTextConversationEngine` 在轮次终结时通过 `MMCore/ConversationRecordingEvent.swift` 的契约交付原始轮次 ID 和净文本。`AvatarScene` 停止对话时等待写入完成。`Debug/ConversationDebugPanel.swift` 的记忆明细与已保存轮次（计数、最早一轮、最近两轮）默认折叠在「对话保存」的「记忆明细」DisclosureGroup 内。
- **核心交互页**：`App/MiniMate/Screens/AvatarScreen.swift`（支持 `-freezeIdle` / `-blendName` / `-previewAction` / `-playAction` 启动调试参数；形象页活跃期防自动锁屏；语音状态胶囊默认隐藏，仅在调试开关打开时底部居中显示）。调试面板入口：Debug 编译右下角浮动按钮直达，Release 不渲染该按钮，统一隐藏入口为「设置 → 关于 → 版本」行三击开全屏调试面板（桥接感知/对话启停）；`Debug/AvatarDebugPanel` 与 `Debug/ConversationDebugPanel` 均按功能分折叠分组（`DebugCollapsibleSection`，展开状态持久化），能力探测入口在主调试面板「系统能力」组内。
- **真机部署脚本**：`scripts/deploy-ios.sh`（`./scripts/deploy-ios.sh [--device <UDID>] [--configuration Debug|Release] [--no-launch] [--dry-run]`）
- **GitHub release 入口**：`python3 scripts/release.py <alpha|beta|stable> [--notes-file PATH] [--dry-run]`；只创建公开 tag/release 与 notes，不上传 IPA，规则见 `docs/release-process.md`；通用 agent 发布流程 skill 在 `.agents/skills/minimate-release/SKILL.md`
- **3D 资产构建管线**：
  - Phase 1（VRoid 底座）：`Assets/avatar/auto-build/scripts/build_phase1.py` → `export_phase1.py` → `validate_phase1.py` → `render_phase1.py` / `render_usd_preview_phase1.py`
  - GLB Route 1 主力管线（`mini-mate-avatar-lite.glb`，30 骨含右手 3 指骨与双猫耳骨 / 9 动作 388 帧）：`glb_ab_common.py` → `build_glb_route{1,2}.py` → `export_glb_ab.py` → `validate_glb_ab.py`（报告 `reports/validation-glb-ab.md`）→ `render_glb_ab.py`（对比页 `renders/glb-ab/review.html`）
- **常用校验命令**：
  - release 工具单测：`python3 -m unittest discover -s scripts/tests -v`
  - macOS 纯逻辑单测：`cd Packages/MiniMateKit && swift test`
  - iOS 单模块条件编译：`cd Packages/MiniMateKit && xcodebuild -scheme <Module> -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`
  - App 模拟器无签名编译：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`

## 3. 公共复用设施与测试夹具

| 能力 | 位置 | 复用说明 |
| :--- | :--- | :--- |
| 时钟抽象 | `Packages/MiniMateKit/Sources/MMCore/MMCore.swift` | 统一注入 `any MMCore.Clock`（严禁裸写 `any Clock` 冲突 `Swift.Clock`）；测试用可控手动时钟 |
| 延迟指标采集与 CSV 导出 | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift` | 统一记录 `M_track`/`M_reflex`/`M_feedback` 及 p50/p90/命中率/CSV，禁止重复造百分位统计 |
| 稳定性压测采样聚合与物理内存工具 | `Packages/MiniMateKit/Sources/MMCore/Metrics/StabilitySessionRecorder.swift` | `StabilitySessionRecorder`（1 Hz FPS/内存/热状态/中断聚合 + Markdown/CSV）与 `ProcessMemory`（`task_vm_info.phys_footprint`） |
| 1€ 低通滤波器 | `Packages/MiniMateKit/Sources/MMPerception/OneEuroFilter.swift` | 含非法参数夹紧与非有限值防御，`ARKitPerceptionSource` 与 `FaceSignalDeriver` 共用 |
| 回放型感知源 | `Packages/MiniMateKit/Sources/MMPerception/ScriptedPerceptionSource.swift` | JSONL 编解码与可编程帧流回放，供离线测试与录制复现复用 |
| 记录型渲染器 | `Packages/MiniMateKit/Sources/MMAvatar/RecordingAvatarRenderer.swift` | 实现 `AvatarRenderer` 协议，用于纯逻辑测试捕获 `AvatarPose` 输出（如非镜像校验） |
| 规范 52 形态键索引 | `Packages/MiniMateKit/Sources/MMAvatar/BlendShapeIndex.swift` | `BlendShapeIndex.arkitNames` 为 52 ARKit camelCase 键唯一事实源 |
| 表情预设默认表 | `Packages/MiniMateKit/Sources/MMEmotion/ExpressionPreset.swift` + `Resources/expression-presets.json` | 进程级惰性缓存 `ExpressionPreset.bundledDefaults`，通过 `Bundle.module` 根目录加载 |
| 延迟追踪器族 | `Packages/MiniMateKit/Sources/MMEmotion/{Track,Reflex,Feedback}LatencyTracker.swift` | 统一纯逻辑 `Sendable` 状态追踪范式（含超时与非法时间防御） |
| 动作时间线唯一事实源 | `Assets/avatar/auto-build/scripts/{avatar_common,glb_ab_common}.py` | `avatar_common.py` 保留 Phase 1 8 动作与可选 `action_names` 时间线拼接；`glb_ab_common.py` 定义 Route 1 28 骨（含右手 3 指骨）与 9 动作（含 `thinking`） |
| 流式标签解析与分句 | `Packages/MiniMateKit/Sources/MMConversation/{TagParser,SentenceSplitter}.swift` | 统一流式解析 `<user>`/`<emo>`/`<act>`/`<cmd>`（T-1–T-10）与分句（S-1–S-7） |
| 人格设定与指令拼装 | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift` + `Resources/persona.md` | 从 `Bundle.module` 根目录加载小瓜人格并拼装标签协议 instructions（1–6 条） |
| 固定问候脚本与状态 | `Packages/MiniMateKit/Sources/MMConversation/{Greeting,GreetingAutoTriggerPolicy,GreetingStateStore}.swift` | 固定三句脚本与 5 个互动问题单源维护；`UserDefaultsGreetingStateStore` 持久化首次消费与上次问题 ID，供引擎与 App 协调层共享 |
| 注视期自我介绍匹配 | `Packages/MiniMateKit/Sources/MMAudio/SelfIntroCommandMatcher.swift` | 本地保守整句 token-strip；`contextualStrings` 仅作识别偏置；不保存或上传用户转写 |
| TTS 情绪映射与测试假实现 | `Packages/MiniMateKit/Sources/MMConversation/TTS/{EmotionMapping,FakeTTSProvider,DoubaoTTSProvider}.swift` + `Resources/tts-emotion-doubao-tts.json` | 统一按 `driverID` 加载 JSON 情绪映射（缺失回退 `.neutral`）；`voiceID` 只来自 `ProviderProfile.voiceID`；doubao 长会话使用 inline 控制、`hesitantEllipses`、alignment barrier，以及无音频产出前的一次性半死连接安全重试 |
| PCM 重采样与 WAV 编解码 | `Packages/MiniMateKit/Sources/MMAudio/{PCMConverter,WAVCodec}.swift` | 统一流式/一次性 16-bit 单声道重采样、WAV 编解码与跨帧奇数字节对齐器 `PCMByteAligner` |
| 驱动注册表与通用传输/脱敏层 | `Packages/MiniMateKit/Sources/MMConversation/{Registry,Transport}/` | `ProviderRegistry`（单点注册 `mock-realtime`/`bailian-realtime`/`mock-tts`/`doubao-tts`/`volc-music-v5`）、`SecretRedactor`、`WebSocketTransport`/`HTTPStreamingTransport`/`HTTPDataTransport`、`RecordingWebSocketTransport`（自动脱敏与过滤上行音频）、`GzipCodec`（系统 `zlib`） |
| realtime Manual 轮次提交 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` + `Realtime/BailianRealtimeSession.swift` | 本地 VoiceGate close 后调用 `finishUserTurn()`；Bailian 适配器 flush PCM 尾音并发送 `input_audio_buffer.commit` → `response.create`；interrupt/route/reconnect 边界 clear/reset，防残音、空 commit 与跨断线孤儿 commit |
| 多供应商配置与 Keychain 凭证 | `Packages/MiniMateKit/Sources/MMSecurity/{ProviderRole,ProviderProfile,ProviderProfileStore,CredentialStore}.swift` | 双用途非敏感元数据原子持久化与按 `profileID: UUID` 键控的 Keychain 主/副凭证存储 |
| 预置短句缓存、播放与垫场策略 | `Packages/MiniMateKit/Sources/MMConversation/{Presets,Filler}/` + `Resources/preset-phrases.json` | 43 条同音色 24 kHz WAV 单活 `active/` 原子缓存与 O(1) 预加载快路径；`PresetPlayer` 支持 `interruptible`/`emitsEmotion`/`stop(turnID:)` 预留 `005` 复用；`FillerPolicy` 控制 `1200 ms`/间隔 3 轮垫场 |

## 4. 依赖方向与禁改边界

- **依赖方向（严格单向，禁止循环依赖）**：
  - `App/MiniMate` → `MMCore`, `MMDiagnostics`, `MMSecurity`, `MMPerception`, `MMEmotion`, `MMAvatar`, `MMAudio`, `MMConversation`, `MMMemory`
  - `MMDiagnostics` → `MMCore`
  - `MMPerception` → `MMCore`（禁止反向依赖 `MMEmotion`）
  - `MMEmotion` → `MMCore`, `MMPerception`（禁止反向依赖 `MMAvatar`）
  - `MMAvatar` → `MMCore`, `MMEmotion`
  - `MMAudio` → `MMCore`, `MMAudioObjC`
  - `MMConversation` → `MMCore`, `MMAudio`, `MMSecurity`（链接系统 `libz`）
  - `MMMemory` → `MMCore`
  - `MMPhoto` → `MMCore`, `MMPerception`
  - `MMProbeCore` → `MMCore`, `MMAudio`, `MMConversation`, `MMSecurity`, `MMMemory`（仅 probe 逐字复用生产 prompt seam，App 不链接 `MMProbeCore`）
  - `MMProbeCLI` → `MMProbeCore`
  - `MMSecurity` → 无包内依赖
- **架构红线（见 `.specify/memory/constitution.md`）**：
  - **陪伴而非镜像**：用户感知信号（除视线追踪外）严禁绕过 `EmotionStateMachine` 直接驱动渲染。
  - **感知在本地**：摄像头帧、blendShapes、手势、视线严禁送入 LLM。
  - **可替换边界**：感知（`PerceptionSource`）、对话（`ConversationEngine`）、渲染（`AvatarRenderer`）以协议隔离；云端鉴权与厂商细节收敛在 Provider 内部。
- **只读 / 禁改 / 隐私边界**：
  - `Assets/voice-samples/` 全目录及子目录：含个人声音样本与合成诊断样本，**严禁提交或读取上传**。
  - `Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/`：只读原始参考素材，禁止覆盖修改。
  - API Key 仅存 iOS Keychain（App）或环境变量（CLI），**严禁写入仓库、日志或测试夹具**。
  - `debug/`：真机导出的临时录制与指标原始数据，仅作分析参考，不作为代码依赖。
  - `docs/handoffs/`：历史执行单只读留档，**严禁移动、重命名或删除**。

## 5. US1 生产记忆链路入口

`MMCore/TextLLMProvider.swift` 定义无厂商字段的 JSON 边界；`MMConversation/Text/BailianTextLLMProvider.swift` 实现真实百炼文本整理适配器（经 `RealtimeTextLLMCapableDriver` 与 `ProviderRegistry.makeTextLLMProvider` 复用 `.realtimeBrain` 配置的 `customEndpoint` 同域推导与 Keychain 主密钥，使用可选 `ProviderProfile.memoryModelName` 指定模型，未填时优雅降级不阻断对话）。`RealtimeTextConversationEngine.refreshMemoryContext` 在 20 轮安全重建与重连时每批刷新一次，复用逻辑录制 `sessionID`。

`AppComposition` 在 Debug 与 Release 统一使用生产 `MemoryStore()`（已彻底移除第一阶段 Mock 记忆实现与 `MemoryMock-v1`），设置页编辑/切换/删除 `.realtimeBrain` 后经 `reloadMemoryProvider()` 热重载维护器并自动补齐 pending；退后台在 `#if os(iOS)` 叠加 `beginBackgroundTask` 保活与 20 s 限时取消（带 `memoryRecoveryToken` / `memoryBackgroundGeneration` 世代守卫）。情绪段默认本地预算 150；`#if DEBUG` 对话调试面板展示记忆模型、维护状态、分段估算、脱敏调用遥测（`L / T / L-T / C / ms / reasoning`）、只读事实/摘要与情绪预算滑块（100–500/步长 10，内存态重启复位 150），Release 隐藏上述记忆调试区。
