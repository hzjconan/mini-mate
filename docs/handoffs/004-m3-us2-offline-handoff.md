# 004 M3 Phase 4 · US2 断网不傻执行单

- **状态**　用户按当前真机结果确认收口
- **Git 基线**　`main` @ `1628e1a`，起草前工作区干净
- **关键基线**　Xcode 27.0（27A266a）、Swift 6.4、iOS 26+；沿用 003 语音链路及 004 Phase 2 / US1 已验收基线
- **拍板决议摘要**　用户确认 1A。语音对话首次启动时异步预热，不阻塞显示、收音或词表；每进程一次，失败沿用词表；词表和示例随 App 更新，冷启动后按整份目录重算。

设计阶段仅修改本执行单。开发与 Debug 禁止读取其他模型厂商的配置或名称，验收使用当前已授权的在线对话配置或测试假实现。密钥沿用 Keychain，诊断与研究记录只保存脱敏指标和固定测试样本。用户明确验收后才勾选任务、更新收口台账、提交与推送。

## 1. 任务目标与选择理由

用户指定 Phase 4（T022–T032）。在已配置在线对话的形象页实现断网自动降级、本地中文闭集指令与固定兜底回应，恢复网络后自动回到在线。Phase 2 和 003 依赖已收口，US3 缓存尚未完成，按 `tasks.md` 先用系统语音。验收以 FR-009–FR-012、O-1–O-4、I-1–I-3、SW-1–SW-4 及 SC-004/005 为准。

001 参考设备实测已安装简体中文转写资源。简体句向量可加载，但冒烟测试三组中一组把无关句排在近义句前面。另一个落差是现有引擎的 `.lost` 也用于静音、暂停和系统中断。切换必须区分这些原因，且同一音频引擎只启动一次。

## 2. 待用户拍板的决策

1. **中文句向量放行**
   - **1A（推荐）**　实现第二层及真机校准入口。生产默认先走闭集词表，真机样本同时达到 §7 的正例和负例门槛后，才固化并启用句向量阈值。未达到门槛就记录距离与结果，保留词表和固定兜底。
   - **1B**　当前版本只交付关键词层，句向量作为后续增强。差量涉及 §4–§7 和 T026/T031 的范围，需在定稿时明确修订任务契约及验收证据。

## 3. 现状锚点与实测依据

下表包内路径均相对于 `Packages/MiniMateKit/`。

| 位置 | 当前行为与约束 |
|---|---|
| `Sources/MMConversation/ConversationEngine.swift:17,213` | 对话与诊断协议。AvatarScene 持有交集类型，现有协议方法、诊断热更新和两个流都要贯穿切换。 |
| `Sources/MMConversation/RealtimeTextConversationEngine.swift:109,432,528` | 公共构造器被 003 测试及 App 使用。当前 start 将音频建立与在线拨号放在同一错误分支，拨号失败会停音频。 |
| 同文件 `:847,1124,1615,1930,2093,2110,2160` | 收音、预缓冲、双轨打断、唤醒、云端 send/commit。沿用同一运行体并核对每处 connected/session 守卫的含义。 |
| 同文件 `:2258,2463,2523,2563,2695,2804,2831,3025,3074` | 轮次代际、带类型的 Sentence、推送播放队列、合成及播放同步事件。播放供应方需要按轮固定。 |
| 同文件 `:3150,3180,3380,3403,3447,3484,3572,3631` | 真正终止、滚动整理期间暂报 lost、暂停断开、系统中断、会话代际、记忆与诊断分别处理。 |
| `Sources/MMAudio/AudioIO.swift:276,304,817,1037` | 现有物理单路 AEC、模拟 AudioIO 计数、带 turnID 的播放、取消与排空。切换时不取消并重订物理输入、输出电平或会话流。 |
| `Sources/MMAudio/StopPhraseRecognizer.swift:406–452` | 已有端侧停口令、中文权限与端侧能力检查。 |
| `Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:291–435` | `assistantSpeechStarted` 从听/思考进入说话；非对话提示用 `assistantCue`，现有 cue 同时支持动作、音频电平和结束。 |
| `App/MiniMate/AppComposition.swift:288–421,613` | 组合根复用同一在线配置、录制器与内存上下文，返回协议交集。AvatarScene 在 `App/MiniMate/Screens/AvatarScreen.swift:734–935` 负责一次订阅、页面退出及 finishRecording 屏障。 |
| `App/MiniMate.xcodeproj/project.pbxproj:293–294,325–326` | 两个构建配置已经声明麦克风与语音识别用途。 |
| `Sources/MMConversation/Resources/{offline-intents,preset-phrases}.json` | 分别是空数组和空目录，Package 已打包资源，现阶段没有预合成缓存服务。 |
| `Sources/MMDiagnostics/Probes/NLEmbeddingProbe.swift:27`、`specs/001-m0-foundation/research.md:59–94` | 进程内首次句向量调用可能返回 nil。两次默认加载再按系统 revision 加载，实测只支持辅助匹配。 |
| `Tests/MMConversationTests/RealtimeTextEngineTests.swift:10,422,484,524,1320` | 手动时钟、事件 recorder、FakeAudioIO 和在线重连 fixture。保留原断言，复用夹具写法。 |

已在本机查到 iOS SDK 的 `SpeechAnalyzer` 输入收尾、取消与选格式接口。真机资产存在性、Speech 回调取消、系统 TTS PCM 与网络恢复耗时仍按 §7 实测。[Apple SpeechAnalyzer](https://developer.apple.com/documentation/speech/speechanalyzer) · [Apple AVSpeechSynthesizer PCM 回调](https://developer.apple.com/documentation/avfaudio/avspeechsynthesizer/write(_:tobuffercallback:))

## 4. 改动范围

| 路径 | 职责 |
|---|---|
| `Packages/MiniMateKit/Sources/MMConversation/Offline/{IntentMatcher,LocalTranscriber}.swift` 和 `Resources/offline-intents.json` | 离线意图、端侧识别及可注入的测试边界。 |
| 同模块 `TTS/SystemTTSProvider.swift` 和 `Resources/preset-phrases.json` | 用系统语音产生 PCM；只填 US2 使用的短句类别。 |
| 同模块 `OfflineConversationEngine.swift`、`EngineSwitcher.swift`、`RealtimeTextConversationEngine.swift`、`ConversationEngine.swift` | 离线引擎入口、本地回答与恢复状态机，复用单一实时引擎运行体，添加诊断字段。 |
| `App/MiniMate/AppComposition.swift`、`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/{ConversationDebugPanel,AvatarDebugPanel}.swift` | 装配、生产收音状态与 Debug 诊断。保留原页面的启动、停止和录制屏障。 |
| `Packages/MiniMateKit/Tests/MMConversationTests/{IntentMatcherTests,EngineSwitcherTests,OfflineEngineTests}.swift` | T022–T024，覆盖 App 所用的适配路径及原运行体回归。 |
| `specs/004-m3-memory-offline/{quickstart,research}.md`、`docs/{CODEBASE_MAP,HANDOFF_LEDGER}.md` | 真机样本与结果、生产入口和验收台账，时点见 §8。 |

范围边界为 T022–T032。US3 批量合成、设置页、缓存 manifest、垫场，US5 在线抢答，未配置会话的独立离线入口，以及 SwiftData schema/录制事件改造均留给后续任务。不改在线驱动、音频引擎、资源下载流程和项目权限文案。现有配置校验继续报告设置问题。

## 5. 接口和行为契约

### 5.1 匹配与固定短句

- 实现契约的 `public protocol IntentMatcher: Sendable { func match(_ text: String) -> IntentMatch }` 和 `public struct IntentMatch: Sendable`，字段 `intentID: String`、`layer: Layer`（`.keyword/.embedding/.none`）、`score: Double?`。关键词和 fallback 的 score 为 nil，句向量 score 为最小余弦距离。生产 matcher 与元数据按资源 ID 查询，测试可注入距离函数 `(@Sendable (String, String) -> Double?)?`。
- JSON 数组按 `contracts/offline-intents.md` 的顺序存 `greet, bye, praise, smile, spin, nod, wave, heart, fallback`，字段按 data-model。用契约中的全部样例建立整句锚定的关键词匹配。先做 Unicode 宽度归一，再去空白、标点和连续句尾语气词（呀/吧/嘛/呢），禁用空串匹配。进入 embedding 前，含「不、别、没、勿、禁止、取消」或以「我说过、他说、她说、你说过、如果、假如」开头的未命中句直接 fallback。用同一份样例检查未命中句内的两个非重叠命令片段，检测到时同样 fallback。归一后为空、资源失效或计算无有限结果时 fallback，缺资源记录固定诊断原因而不中止对话。
- 句向量层只处理词表未命中的单句。对不同意图分别取最小有限距离，最佳距离严格小于已校准阈值且与次近意图距离差达到已校准间隔才接受；同分或缺次近意图保守回退。加载采用 001 的两次默认尝试，再按简体 revision 加载。已启用时在每个 App 进程首次启动语音对话时异步预热整份目录，预热期间照常显示形象、收音和匹配关键词。同一进程内的切页或前后台切换复用内存结果，失败沿用词表，下一次冷启动可重新预热。新增示例随 App 更新加载，按目录整份计算。阈值仅凭 §7 真机结果启用，校准入口在仅用词表的构建中仍可供固定样本测试。
- 短句目录 `catalogVersion: 1`，每个类别先一条稳定 ID（`<category>.01`）。使用 `greet`（happy／「你来啦！」）、`bye`（gentle／「拜拜，下次见！」）、`praise`（shy／「哎呀，你这么说我会害羞的。」）、`action.smile`（happy／「嘿嘿！」）、`action.spin`（playful／「看我转一圈！」）、`action.nod`（gentle／「嗯嗯！」）、`action.wave`（playful／「嗨，挥挥手！」）、`action.heart`（playful／「给你比个心！」）、`offlineNotice`（concerned／「网好像断了，不过我还在这儿陪你。」）、`offlineFallback`（gentle／「这个等网好了我们再聊吧。」）、`reconnected`（happy／「网回来啦！」）。意图动作依契约，`smile` 和 fallback 无动作。无转写的离线提示另用固定本机文本「网好像断了。现在听不了语音，我还可以回应你的表情和手势。」及同一困惑 cue。
- 回答解析持有短句 ID 并可注入 `@Sendable (String) async -> [AudioChunk]?` 的只读 PCM 查询。可用音频（含非空且格式有效的 PCM）优先；nil、空或无效立即走系统 TTS。App 在 US2 传 nil，无缓存扫描。fallback 只读固定话术，不复述输入。

### 5.2 系统端侧转写和输出

- 包内 `protocol LocalTranscriber: Sendable` 提供 `func isAvailable() async -> Bool`、`func transcribe(_ chunks: [AudioChunk]) async throws -> String?`。默认 `SpeechTranscriber` 先检查已安装的简体中文 locale 及最佳输入格式，使用 `SpeechAnalyzer` 处理内存 PCM，收集 final 片段按时间拼接。输入流结束后 finalize，取消时 `cancelAndFinishNow()` 并关闭输入/结果任务。启动能力检查与 3 秒转写截止用注入时钟，可在途取消。转写为空只结束本轮，资源/权限失效则进入仅感知并更新诊断，禁止反复播放离线提示。
- 首选引擎不可用时按 D5 检查 `SFSpeechRecognizer` 本机备选。已有权限、`isAvailable` 和 `supportsOnDeviceRecognition` 同时成立才允许建 request，每个 request 均设置 `requiresOnDeviceRecognition = true`。真机必须在飞行模式复核该适配，无法取得备选成功证据时生产关闭该备选并记录原因。复用现有 stop phrase 的权限策略，不在断网过程中弹权限申请。每轮锁定一个识别器，能力不可确认就保持仅感知。转写器不接触网络、磁盘、Keychain 或 Profile。macOS 自动测试注入假实现。
- `public final class SystemTTSProvider: TTSProvider` 提供 `public init()`、原协议的 `synthesize(_:emotion:)`、`outputFormat`、`cancelAll()`。选择系统简体中文 voice，`AVSpeechSynthesizer.write` 产生 PCM，按格式转换为 24 kHz / 16-bit / mono 的 `AudioChunk`，复用现有音频转换规范及 `AudioIO.enqueue(..., interruptible: true)`。每次合成独立有代际，正常完成、格式/语音资源错误、上游取消和系统迟到回调都须正确收尾。回调内复制当次数据，AV 对象在各自隔离域内使用；有声播报交由 AudioIO。缓存命中只播放缓存，其余失败可保留动作与确定性回合收尾。

### 5.3 单一运行体与离线轮次

- `public final class OfflineConversationEngine: ConversationEngine, ConversationEngineDiagnostics` 作为 App 的自适应入口，前置构造参数沿用当前 `RealtimeTextConversationEngine`（保持 audioIO、sessionFactory、ttsProvider、stopPhraseRecognizer、voiceGateFactory、clock、config、onRecordingEvent、refreshMemoryContext 的类型和默认值），追加默认 nil 的 `refreshRecoveryContext: (@Sendable () async throws -> String?)?`。对两种模式持有一个运行体并透传事件、诊断、控制。用包内构造参数注入转写、匹配、系统 TTS、PCM 查询、网络事件。原实时构造方式保持 online-only 行为和测试兼容。
- 运行体只有一个物理 AudioIO 生命周期、一个 gate 与一套打断逻辑。抽出区分「本轮可接收语音」与「可向云端发送」的判断。前者允许离线语音就绪及 probing 中的本地轮次，复用 gaze、gate、pre-roll、播放期双轨插话、静音和设备中断。后者仍要求在线、已握手、`.open`、有效 session 与 generation，离线路径严格 0 次云端 send/commit。离线唤醒后的缓冲走本地闸门回放，禁止等到在线再补发。仅感知降级关闭对话语音输入，保留现有静音姿态和感知反馈。
- 离线语音由闸门开启后积累当前 turn 的 PCM（含 pre-roll，最多 8 秒），到上限或 gate close 发一次 speechEnded 并提交当前轮；识别任务异步完成，受 turn ID 和 generation 守卫。新轮、静音、暂停、路由变化、停止、切换均取消旧任务并清空缓存。最终文本只发一次。由类型化 `Sentence` 安排相应情绪、动作和句子，复用队列、首帧播报同步、电平与取消，不把识别结果拼进标签协议。TTS 以 turn 固定为在线或本地，预取、主合成、清理用同一提供方。正常顺序为 started → ended → final transcript → assistantSpeechStarted → emotion → 可选动作 → 电平 → assistantSpeechEnded，`assistantText` 仍沿用 UI 可见事件。无音频输出或空转写时，结束该轮的思考状态且不留下旧音频/迟到动作。
- 断网和回网提示是非对话 cue（`concerned + lookAround`、`happy + notice`），各按实际转换播放一次。同一轮次音频调度支持提示和响应，提示内部可用独立 turn ID，外部发 `assistantCue` / `assistantCueEnded` 而不伪造用户事件或对话播报对。沿用播放电平与按 turn 取消，提示遇到静音/暂停/系统中断时只在当下允许的状态播报，离页清除。仅感知模式允许进入时的这次提示，之后不产生用户或回答语音事件。
- 维持原有在线逻辑记忆 session ID 和 recorder 屏障，离线 PCM、文本、回退及提示不入在线录制流，也不参与云端滚动整理与在线上下文。停止仍 flush 在线录制器。回网拨号前尽快从已提交的本地快照组装上下文，复用 App 的 `buildMemoryContext`，快照失败回退到上一次上下文；回网等待期间不跑文本整理。在线的滚动与普通重连策略保持原口径。

### 5.4 切换、重试和诊断

- `EngineSwitcher` 是运行体 actor 内的纯逻辑状态机，`enum State { case online, offline, probing }`。输入定义为启动路径、路径变化、终止性在线丢失、探测完成/失败、重试到期及暂停/恢复，输出为切换、启动/取消探测、调度重试或无操作。网络边界使用 `NWPathMonitor`，首个回调前 path 未知，后续有效路径变化（含可用接口变化）可触发一次立即重试；相同路径重复通知不叠加工作。状态只做决策，App/actor 负责副作用。每次 start 使用当前生命周期专属的 monitor，stop cancel 且销毁其订阅和 timer。
- 在线收到 `.unsatisfied` 或运行体真正耗尽现有三次重连时，先封旧输入、作废握手/输出代际，取消旧轮及音频，已开始的回答发出一次 speechEnded，然后发布 offline 并触发提示。同一生命周期内冷启动已知断网直接进离线，首次握手出现可重试连接失败且路径仍可用沿用“三次重连”预算。音频启动失败及首次明确的鉴权/配置错误维持现有启动失败口径；已经运行时的不可重试配置错误可降级，保留脱敏错误及手动重试，禁止 30 秒循环打鉴权失败。静音、视线暂停、音频系统中断、滚动刷新临时的 `.lost` 不当作终止事件。
- offline 在路径恢复到 satisfied 时立即 probing。在线耗尽重连而当前路径仍 satisfied 时，先等待 30 秒，再尝试一轮 probing。失败回 offline，路径可用时自失败起 30 秒后再试。实际路径变化可抢先，unsatisfied 时停拨号并取消 timer。手动重连走同一探测入口，仍遵守路径和音频状态。只有一个 probe 与一个 timer；probe 期间继续本地运行。每轮探测仅拨一个候选实时会话，握手预算最多 8 秒（含连接超时，给交接留 2 秒）；拨号期间候选 session 不接音频，成功后先清理离线轮次再安装并发出 online 与回网 cue。切换过程的输入丢弃，收到新在线语音必须另起一轮。候选失效时即关闭，迟到握手/连接回调无法接管新 generation。超时时要先使候选可取消并关闭，禁止等待一个尚未关闭的握手导致预算虚设。
- 静音、暂停、系统音频中断或离开页面时，现有音频与权限策略优先，取消探测/重试及活跃轮。暂停恢复重新读取已观察到的路径，按当前状态重建或保持离线；stop 作废所有 generation、等待旧任务退出，最后仅一次释放硬件。切换发生时不调用底层 start/stop。
- `ConversationDiagnosticsSnapshot` 尾部增加默认参数 `offlineStatus: OfflineConversationStatus = .inactive`，枚举含 `.inactive/.voice/.perceptionOnly`。Probing 期间保留离线能力状态，用既有连接诊断展示后台探测。对话胶囊静音/暂停优先，其次显示「离线收音」「离线待机」「离线 · 仅感知」，Debug 区分本地闸门和网络上传，离线时 `uploadedAudioBytes` 不增长。现有 `ConnectionState`、`GateState` 与在线 UI 口径保留。

## 6. 施工顺序

1. 写 IntentMatcherTests 并保留 RED，填 JSON 和实现 matcher，包括注入式距离。验证 `swift test --filter IntentMatcherTests`。
2. 写 EngineSwitcherTests 和 fake path/clock，先通过纯状态切换，再验证真实运行体不会重复拨号、跨代写入或反复开关音频。验证 `swift test --filter EngineSwitcherTests`。
3. 写 OfflineEngineTests 并保留 RED。实现端侧转写、系统 TTS 和目录，在共享运行体接入本地轮次、提示及生命周期。验证 `swift test --filter OfflineEngineTests` 与 `swift test --filter RealtimeText`。
4. 将 App 组合根切到自适应入口，接入本地状态显示。跑全量门禁和独立复审。真机校准只在固定样本上运行，回填阈值或记录保持词表的原因。执行 SC-004/005 及 003 在线回归。

## 7. 验收矩阵

| 场景 | 强断言 |
|---|---|
| T022 闭集 | 八个意图各至少两条契约说法逐条断言 ID、layer 和映射动作/情绪；空、标点、否定、转述、多指令、天气查询均 fallback；阈值相等、距离不可用、同分和间隔不足均 fallback。 |
| T023 系统断网/重连耗尽 | 路径断开立即降级，路径仍可用时恰好三次重连失败才降级，重复事件只提示一次。流中旧 assistantSpeechEnded 严格先于新 cue。含冷启动断网和显式失败启动。 |
| T023 探测及并发 | FakeClock 的 29.999 秒不拨、30 秒一次；路径变化前置单次探测、恢复失败不重播离线提示；探测强制超时关闭，旧成功晚到也被关闭。测试 mute/pause/interruption 的 lost 不切离线、stop 后无重试、重新进入页面的新 monitor 不受旧回调影响。 |
| T024 语音/输出 | 断言 §5.3 事件顺序和一次结束、不发 userEmotion，无转写时仅提示且无语音轮。缓存有音频时只入队缓存，缺失时只合成一次且走本机 TTS。TTS 错误、空识别和未就绪均能回到可用状态。 |
| T024 隔离与回归 | 假 AudioIO 在跨模式全周期 startCount=1 / stopCount=0，结束后 stopCount=1；Gaze 暂停和 mute 不开放对话闸门。插话/停口令沿用 003 行为，旧本地识别结果与 PCM 不进入新在线 session；在线 recorder 无离线文本、无重复会话启动/结束，继续保留原 rolling、重连、打断和路由用例。 |

```bash
cd Packages/MiniMateKit
swift test --filter 'IntentMatcherTests|EngineSwitcherTests|OfflineEngineTests'
swift test
xcodebuild -scheme MMConversation -destination 'generic/platform=iOS' -derivedDataPath /tmp/minimate-004-us2-package build CODE_SIGNING_ALLOWED=NO
cd ../..
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-004-us2-debug build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/minimate-004-us2-release build CODE_SIGNING_ALLOWED=NO
git diff --check
git status --short
```

- **T031 校准**　参考设备每个意图准备五条说法，另用至少 20 条覆盖否定、转述、多指令和无关问题的负样本。正例每意图至少两条留作盲验，负例至少十条留作盲验。记录匹配层、最佳与次近距离、命中与误命中。只用校准集选阈值和间隔，独立盲验须零负例误触发、零错动作、且比纯词表多找回至少一条正例。无可用阈值时记录失败证据并保持生产层关闭。
- **SC-004**　飞行模式且 Wi-Fi 关闭，确认提示一次，八类动作/问候覆盖在 10 组指令中，每组两种不同表述并分两批各 10 次，从实际语音输入到动作、情绪和短句均正确才记该次成功，每批至少 8/10。额外负样本包含天气、否定及转述，每次只能走固定兜底。单独复核缺资源、不可用或权限拒绝走仅感知，感知与静音仍可用。若设备无法构造缺资源态，报告自动测试证据与真机覆盖缺口。
- **SC-005**　对话中断网再恢复，至少五次有真实数据链路的 Wi-Fi/蜂窝切换，记录可用路径到实时握手成功与回网 cue 的单调时钟耗时，同时在真机用界面观察从网络可用到「回来了」的实感。逐次 ≤10 s，报告样本数、p50/p90 和最大值；确认下一轮可在线回应，网络抖动无重复提示/音频重启，停留、切页、后台恢复及音频路由切换无迟到动作。记录离线及在线回归的 M_feedback、M_answer 和打断样本的 M_bargein 分位数，与 003/004 现有口径一致。

## 8. 产出与收口

- 实施结果将 T031 距离、机型/系统、资源可用性、阈值和 T032 验收数据写入 004 `research.md`，实际复测步骤同步 `quickstart.md`。实测推翻技术选型时同步修订 `docs/tech-selection.md` 并记录理由。
- 实施完成后按 `task-review-loop` 完成独立复审，附可复查证据。本次用户明确按已记录的真机结果收口；缺少的逐次网络与分模式统计作为限制留档，不表述为已完成全量量化矩阵。
- 用户已按当前真机结果确认收口。本次将 T022–T032 标记完成，并在研究记录、quickstart、代码地图和台账中保留数据精度限制及遗留测量项。

## 9. 实施方偏差止损规则

私有命名、内部文件内的辅助函数拆分和注释可按实际编译需要微调。遇到公开契约冲突、需修改清单外文件（宪章要求的实测选型回写除外）、需调整既有回归断言、需改变权限或隐私边界、或真机能力与 SDK 验证出现阻断，先报告证据并更新执行单，再扩展范围。

## 复审闭环记录

- Round 1 独立只读标准复审发现 5 项阻断。修复语音静音后的探测卡死、离线唤醒词干扰意图、旧播报结束前发布回网提示、断网后启动待执行权限准备，以及离线收音被标成上传。前四项保留了确定性回归。
- Round 2 独立只读标准复审零阻断，前后工作树指纹一致。最终实施门禁通过 19 项目标测试、549 项全量测试（61 suites）、iOS 模块构建与 Debug/Release 模拟器构建。真机签名构建及安装通过。
- iPhone 16 Pro Max（iOS 27.2.1）句向量盲验 0/16，未增加命中，生产保留关键词和固定兜底。用户报告 SC-004 9/10、「笑一个/笑一下」命中偏低，SC-005 目测约 5 秒；另提供在线/离线混合延迟 n=7。用户确认按当前结果提交收口。样本与精度限制写入 004 `research.md`。
