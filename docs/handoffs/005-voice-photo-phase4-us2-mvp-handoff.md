# 005-voice-photo Phase 4（US2：语音拍自拍主流程 MVP）执行交接文档

- **Feature / Phase**：`005-voice-photo` · Phase 4 / User Story 2（T023–T038）🎯 MVP
- **起草日期**：2026-12-09
- **代码基线**：`main` @ `58841c9`（`feat(photo): validate voice photo capture probes on device`，包层基线 783/783 测试全绿）
- **状态**：已完成并获用户真机验收收口（2026-12-09；T023–T038 全量验收通过）

---

## 上篇：面向用户决策（决策摘要）

### 1. 本阶段目标与用户可感价值

完成 **US2 语音拍自拍主流程 MVP** 的端到端闭环：用户对小瓜说出拍照请求（如「帮我拍张照」「来张自拍」）→ 小瓜语音回应 → 首次拍照时申请「仅添加」相册权限 → 弹出镜像取景小窗并问「准备好了吗」（形象做出等待动作与表情）→ 用户说「好了 / 可以了 / 拍吧」→ 小瓜按「3、2、1、茄子」节拍倒数并配合表情动作 → 快门声 + 闪白 + 取帧 → 真实原图静默写入系统相册 → 小窗收起、小瓜开心反应、右下角弹出 4 秒缩略图（点击可看大图且不被 4 秒自动关闭）。

本阶段同时交付：
- **003 契约补完**：`RealtimeTextConversationEngine` 的 `holdReplies()` / `releaseReplies(discardingTurnsStartedBefore:)` 完整实现（RH-1–RH-5），确保倒数期间小瓜不会对「茄子」等声音插话，也不会在拍完后补一句旧回复。
- **004 预合成短句联动**：新增 `photo-phrases.json` 并合并进 004 `PresetCatalog`，复用 004 预合成与 `PresetPlayer` 播放「准备好了吗 / 3 / 2 / 1 / 茄子」；未就绪或静音态自动回退 `SilentCountdownVoice`，不阻断拍照。
- **调试与验收能力**：在 `PhotoDebugPanel` 增加模拟 `<cmd:photo>` / `<cmd:photoReady>` / `<cmd:photoCancel>` 触发按钮与 `PhotoAttempt` 指标展示（`M_photoStart` / `M_shutter` / `M_trackGap`），支持无网/免等待复现与真机验收（`quickstart.md` 第三、四、八节）。

### 2. 现状摸底（已就绪 vs 真正增量）

经逐文件核查当前 `main`（`58841c9`），Phase 4 任务清单中部分基础设施已在 003 / 004 / Phase 2 提前落地，无需重复造轮子：

| 任务编号 | 现状 | 本阶段实际增量 |
|---|---|---|
| **T023 / T028**（`<cmd>` 标签与 `Persona`） | `TagParser.swift`、`TagParserTests.swift`（T-8–T-10 + 随机分块）、`Persona.swift` 第 6 条规则、`RealtimeTextConversationEngine` 发出 `.assistantCommand` 与 C-3 空播均已实现 | 仅需在 `RealtimeTextEngineTests.swift` 补齐 **C-1**（命令事件顺序）与 **C-2**（被打断轮次不再发后续命令）单测 |
| **T025 / T030**（`MMAudio` 双轨道与取消） | `AudioIO.swift` 已实现 `enqueue(_:turnID:interruptible:)`、`PlaybackLane` 双轨道、`flush()` 仅清可打断轨道、`cancel(turnID:)` | 在 `MMAudioTests` 补齐 **AF-1–AF-3**（特别是 `cancel(turnID:)` 清理 `nonInterruptible` 轨道）专属单测 |
| **T024 / T029**（`holdReplies` / `releaseReplies`） | **仅空桩**（`RealtimeTextConversationEngine.swift:886-894` 仅置布尔值，尚未拦截 TTS 与事件） | 完整实现 **RH-1–RH-5** 逻辑并补齐单测 |
| **T026 / T027 / T031 / T032 / T033**（`MMPhoto` 核心） | `PhotoFlowTypes.swift`、`Protocols.swift`、`SilentCountdownVoice.swift`、`PhotoFakes.swift` 已就绪 | 新增 `PhotoFlowController`、`PhotoFlowRunner`、`PhotoAttemptMetrics`、`PhotosLibraryWriter`（`#if os(iOS)`）及全套单测 |
| **T034**（`photo-phrases.json` & `PresetCountdownVoice`） | 004 `PresetPlayer` 与 `PresetCatalog.merging(_:)` 已就绪 | 新增 `App/MiniMate/Resources/photo-phrases.json`、`PresetCountdownVoice` 并在 `AppComposition` 合并目录 |
| **T035 / T036 / T037**（App 接线、UI、调试注入） | `shutter.caf`、`NSPhotoLibraryAddUsageDescription`、`setPhotoProbeGestureSuspended`、`injectConversationEvent(.assistantCue)` 已就绪 | 共享 `AudioIO`、`AudioFeedbackAdapter`、`PhotoFlowCoordinator`、8 类事件合流、008 能耗防休眠接线、3 个拍照 UI 浮层、调试面板注入与指标 |
| **T038**（真机验收） | 未执行 | 代码验收门禁通过后由用户在真机按 `quickstart.md` 第三、四、八节验收 |

### 3. 待拍板决策清单

请就以下 **3 项** 拍板（括号内为推荐默认项，回复「按默认」即可直接按推荐项启动实施）：

1. **决策 1（推进节奏）：Phase 4 一次性交付 vs 分两批推进**
   - **选项 A（推荐）**：一次性完成 T023–T037 全部代码、单测与真机编译验证，然后统一交付进入 T038 真机验收。减少中间态与重复接线。
   - **选项 B**：拆分为两批——4A 先完成包层纯逻辑与单测（T023–T033：RH-1–RH-5 + `MMPhoto` Controller/Runner/Metrics + `PhotosLibraryWriter`），经你确认后再做 4B（T034–T037：短句 JSON + App 接线 + UI + 调试面板）。

2. **决策 2（预合成短句缓存版本）：合并 `photo-phrases.json` 后 `catalogVersion` 的处理**
   - 背景：`AppComposition` 目前使用 `PresetCatalog.bundled`（`catalogVersion == 1`）。合并 `photo-phrases.json` 后，旧设备上已缓存的 v1 音频清单不含新增的 `photo.*` 短句。
   - **选项 A（推荐）**：将合并后的联合目录 `catalogVersion` 升为 `2`（复用 004 既有的过期检测与自动补合成流程）；在补合成完成前，`PresetCountdownVoice` 按契约自动回退到 `SilentCountdownVoice`，不阻断拍照。
   - **选项 B**：维持 `catalogVersion == 1`，仅依赖文件缺失检测进入 `.partial` 状态补合成（但已 `ready` 的旧设备不会显示「已过期」横幅，需手动点重合成或等待下次校验）。

3. **决策 3（状态机边界）：`PhotoFlowController` 是否一次写全状态机纯逻辑骨架**
   - 背景：`PhotoFlowTypes.swift` 已定义 `ConfirmState`、`speakingDetected`、重问上限等完整类型。
   - **选项 A（推荐）**：`PhotoFlowController`（T031）一次性写全核心状态机转换规则（US2 主路径 + 取消/重试/超时纯逻辑），避免 Phase 5 大改状态机骨架；但在 App 接线层（T035），Phase 4 严格按 US2 边界**不开启倒数期口型检测**、**不生成合影版（`composite = nil`）**，把口型喊停调参留给 Phase 5（US3）、合影合成留给 Phase 6（US4）。
   - **选项 B**：`PhotoFlowController` 严格只写 US2 最小分支，Phase 5 再往状态机里补充确认重问与喊停分支。

---

## 下篇：面向实施方的零歧义施工图

### 4. 现状代码锚点表

| 关注点 | 文件路径 | 精确锚点 / 现状说明 |
|---|---|---|
| 命令标签解析 | `Packages/MiniMateKit/Sources/MMConversation/TagParser.swift` | 已支持 `<cmd:photo>` / `<cmd:photoReady>` / `<cmd:photoCancel>`；`TagParserTests.swift:76-222` 已覆盖 T-8/T-9/T-10 与随机分块 |
| 人格拍照指令规则 | `Packages/MiniMateKit/Sources/MMConversation/Persona.swift:124-129` | 规则 6 已包含 `<cmd:photo>` / `<cmd:photoReady>` / `<cmd:photoCancel>` 触发与抑制规范 |
| `holdReplies` 空桩 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:886-894` | 仅切换 `repliesHeld`，需补齐 RH-1–RH-5；`OfflineConversationEngine.swift:180-183` 已透传 |
| 命令事件与 C-3 空播 | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:3243` | 已实时发出 `.assistantCommand(command)`；`RealtimeTextEngineTests.swift:1297-1355` 已覆盖 C-3 |
| 问候拦截与 `repliesHeld` | `Packages/MiniMateKit/Tests/MMConversationTests/GreetingInterceptionTests.swift:661-679` | GI-10 已测 `holdReplies()` 硬拦问候，改 RH-1–RH-5 时不得破坏 |
| 音频双轨道 | `Packages/MiniMateKit/Sources/MMAudio/AudioIO.swift` | 已实现 `PlaybackLane`（`interruptible` / `nonInterruptible`）、`flush()`、`cancel(turnID:)`；`EnergyVoiceGateTests.swift:334-375` 仅测了 `interruptible` 取消，需补 `nonInterruptible` 取消单测 |
| 预合成短句播放 | `Packages/MiniMateKit/Sources/MMConversation/Presets/PresetPlayer.swift` | `DefaultPresetPlayer` 已实现 `play(category:turnID:interruptible:emitsEmotion:)` 与 `stop(turnID:)` |
| 预合成目录合并 | `Packages/MiniMateKit/Sources/MMConversation/Presets/PresetCatalog.swift` | 已提供 `PresetCatalog.merging(_:)` |
| `MMPhoto` 契约与类型 | `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowTypes.swift`、`Protocols.swift`、`SilentCountdownVoice.swift`、`Fakes/PhotoFakes.swift` | 类型、协议、`CountdownScript`、Fakes 均已就位 |
| 组合根对话组装 | `App/MiniMate/AppComposition.swift:489-646` | `makeConversationEngine` 目前在方法内创建 `audioIO` 且未暴露给外部；`BuiltConversation` 需补充 `audioIO`（或统一构造 `PresetPlayer` 与 `AudioFeedbackAdapter`）以保证 AEC 共享同一 `AudioIO` |
| 主界面场景与事件循环 | `App/MiniMate/Screens/AvatarScreen.swift` | `setPhotoProbeGestureSuspended` (`:763`)、`currentPresenceInputs` (`:791` `isPhotoFlowActive: false`)、`currentPowerConditions` (`:857` `isPhotoFlowLocked: false`)、`startConversation` (`:1314`)、`startConversationStreamTasks` (`:1600`)、`injectConversationEvent` (`:1855`)、`scenePhase` (`:2546`) |
| 拍照调试面板 | `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift` | 已有 US1 技术探针 UI，可直接在顶部/底部新增「US2 主流程模拟与指标」Section |
| 快门音效与相册权限 | `App/MiniMate/Resources/shutter.caf`、`App/MiniMate.xcodeproj/project.pbxproj:297,330` | 音效文件（9856 B）与 `NSPhotoLibraryAddUsageDescription` 均已就位 |

### 5. 环境与实现陷阱预警

1. **严格并发（Swift 6.2）**：`MiniMateKit` 与 App 目标均启用 Swift 6 strict concurrency。跨 actor 传递的类型必须 `Sendable`；UI 更新严格隔离在 `@MainActor`。
2. **共享 `AudioIO` 保 AEC（CV-1 / AF-4）**：`PresetCountdownVoice`（通过 `DefaultPresetPlayer`）与 `AudioFeedbackAdapter`（播放 `shutter.caf`）**必须**与 `OfflineConversationEngine` 共享**同一个 `AudioIO` 实例**，严禁新开 `AVAudioPlayer` 或第二个 `AVAudioEngine`，否则会破坏回声消除导致倒数声音被麦克风拾取误触发打断。
3. **RH-1–RH-5 与 C-3 空播的交互**：在 `repliesHeld == true` 期间，如果模型输出纯 `<cmd:photoReady>`（无可播正文），引擎**仍须**发射 `.assistantCommand(.photoReady)`，但**不得**发射 C-3 的 `.assistantSpeechStarted` / `.assistantSpeechEnded`，否则会把形象状态机从拍照 `assistantCue` 拉回 `speaking/idle`！
4. **008 能耗策略联动**：`AvatarScreen.swift` 的 `currentPresenceInputs`（`isPhotoFlowActive`）和 `currentPowerConditions`（`isPhotoFlowLocked`）目前硬编码为 `false`。Phase 4 必须接入拍照流程活跃态（`state != .idle`），避免等待用户摆姿势期间屏幕变暗或进入离开态。
5. **取景镜像 vs 落盘非镜像（R5）**：取景小窗（`PhotoPreviewOverlay`）显示前置摄像头画面时需镜像（与照镜子一致，Phase 3 已确认 `previewFrames` 方向为 `.right`，需核对水平翻转展示）；而 `ARKitPerceptionSource.capture()` 产出的 `CapturedPhoto` 为 `.leftMirrored` 语义（文字正向无镜像），`PhotosLibraryWriter` 写入相册的 JPEG **绝不可**再做镜像翻转。
6. **隐私与零落盘红线**：
   - 严禁把任何相机帧、照片 `Data`/`CGImage` 写入 App 沙盒目录（含 `tmp`/`Caches`/`Documents`），仅在内存中编码 JPEG 后直接通过 `PHAssetCreationRequest.addResource(with: .photo, data: jpegData, options: nil)` 交给系统相册；
   - 严禁把图像数据或原始像素写入任何日志、调试导出或网络请求；
   - 仅使用 `.addOnly` 权限（`PHPhotoLibrary.authorizationStatus(for: .addOnly)` / `requestAuthorization(for: .addOnly)`），绝不申请完整相册读取权限。
7. **无第三方依赖 & 禁读厂商配置**：遵守 `AGENTS.md`，不引入外部包，开发调试期间绝不读取任何用户配置的第三方模型厂商信息或凭证。

### 6. 改动范围表与 Non-Goals

#### 新增文件
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowController.swift`（纯值状态机，无系统框架/异步依赖）
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoFlowRunner.swift`（`actor`，消费输入流、驱动副作用、记录指标、输出 `AvatarCue` 事件流）
- `Packages/MiniMateKit/Sources/MMPhoto/PhotoAttemptMetrics.swift`（单次尝试耗时/结果聚合与 `M_photoStart` / `M_shutter` / `M_trackGap` 计算）
- `Packages/MiniMateKit/Sources/MMPhoto/PhotosLibraryWriter.swift`（`#if os(iOS)`，`PhotoLibraryWriter` 的 Photos 框架实现）
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowControllerTests.swift`（覆盖 PF-1–PF-14 中 US2 主流程与核心边界）
- `Packages/MiniMateKit/Tests/MMPhotoTests/PhotoFlowRunnerTests.swift`（覆盖异步副作用编排、取消安全性、静音/无预合成回退与指标记录）
- `App/MiniMate/Resources/photo-phrases.json`（拍照预合成短句目录）
- `App/MiniMate/Photo/PresetCountdownVoice.swift`（包装 004 `PresetPlayer`，回退 `SilentCountdownVoice`）
- `App/MiniMate/Photo/AudioFeedbackAdapter.swift`（解码 `shutter.caf` 为 PCM `AudioChunk` 并经共享 `AudioIO` 非可打断轨道播放）
- `App/MiniMate/Photo/PhotoFlowCoordinator.swift`（`@MainActor @Observable`，桥接 `PhotoFlowRunner`、`AvatarScene`、UI 展示状态与调试注入）
- `App/MiniMate/Photo/PhotoOverlays.swift`（`PhotoPreviewOverlay`、`ShutterFlashOverlay`、`PhotoThumbnailOverlay` 及大图查看 Sheet）

#### 修改文件
- `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`（实现 RH-1–RH-5 `holdReplies` / `releaseReplies`）
- `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`（补齐 C-1 / C-2 与 RH-1–RH-5 单测）
- `Packages/MiniMateKit/Tests/MMAudioTests/AudioEngineLifecycleTests.swift`（或新增 `PlaybackLaneTests.swift`，补齐 AF-1–AF-3 非可打断轨道与 `cancel(turnID:)` 单测）
- `App/MiniMate/AppComposition.swift`（合并 `photo-phrases.json` 到 `PresetCatalog`、`BuiltConversation` 暴露共享 `audioIO` 与 `presetPlayer`）
- `App/MiniMate/Screens/AvatarScreen.swift`（集成 `PhotoFlowCoordinator`、8 类事件合流、008 `isPhotoFlowActive`/`isPhotoFlowLocked`、后台取消、静音态同步、叠加 3 个拍照浮层）
- `App/MiniMate/Screens/Debug/PhotoDebugPanel.swift`（新增模拟 `<cmd:photo>`/`<cmd:photoReady>`/`<cmd:photoCancel>` 注入按钮与 `PhotoAttempt` 指标展示）

#### Non-Goals（本阶段明确不做）
- **不做 US3 倒数期口型喊停与阈值精调**（留给 Phase 5 T039–T044；Phase 4 App 层不开启倒数期 `mouthActivity` 订阅）。
- **不做 US4 合影版合成与离屏快照合入**（留给 Phase 6 T045–T050；Phase 4 `PhotoFlowRunner` 仅保存真实原图 `composite = nil`，大图查看仅显示真实版）。
- **不做 US5 全量异常路径 UI（如「去设置」跳转按钮与 10 s 离开画面专项验收）**（留给 Phase 7 T051–T055；Phase 4 仅保证权限拒绝时正确中止且不进入确认环节）。
- **不做 US6 多人检测与多人合影避让**（留给 Phase 8 T056–T060）。

### 7. 精确接口与行为契约

#### 7.1 `RealtimeTextConversationEngine`（RH-1–RH-5，T024 / T029）
- **状态结构**：
  - `repliesHeld: Bool`（非嵌套：连续调用 `holdReplies()` 幂等；未 hold 时调用 `releaseReplies` 为空操作）。
  - `heldTurns: [HeldTurn]`：记录在 `repliesHeld == true` 期间生成的待播放回复（包含 `turnID`、`userSpeechStartedAt: TimeInterval`、已切分的待播句子或文本段及对应的 `EmotionTag` / `ActionTag`）。
- **RH-1 / RH-2（Hold 期间行为）**：
  - 用户语音继续上传、模型照常生成文本、`TagParser` 照常解析并**立即发射** `.assistantCommand(command)` 与 `.assistantText`（对话历史与记忆录制照常进行）；
  - **禁止**发起该轮 TTS 合成与音频入队；
  - **禁止**发射 `.assistantSpeechStarted`、`.assistantSpeechEnded`、`.assistantEmotion`、`.assistantAction`、`.assistantAudioLevel`（包括 C-3 纯指令空播也不发射 started/ended）。
- **RH-3（Release 行为）**：
  - `releaseReplies(discardingTurnsStartedBefore cutoff: TimeInterval)`：
    1. 将 `repliesHeld = false`；
    2. 丢弃所有 `userSpeechStartedAt < cutoff` 的暂存回复（不合成、不播放、不发任何播放事件）；
    3. 对剩余 `userSpeechStartedAt >= cutoff` 的暂存回复，按原序补触发 TTS 合成与正常播放事件序列（若某条回复无正文且曾含有效命令，按需收尾或直接完成，避免卡死状态机）。
- **RH-4（Hold 期间用户打断）**：
  - 正常响应打断检测，但仅调用 `audioIO.flush()`（只清可打断轨道，绝不清理 `nonInterruptible` 轨道上的倒数声与快门声）。
- **RH-5（幂等性）**：
  - `holdReplies()` 重复调用不叠加计数；未 hold 时 `releaseReplies(...)` 静默无操作。

#### 7.2 `PhotoFlowController`（纯值状态机，T026 / T031）
- 签名：`public struct PhotoFlowController: Sendable`，持有 `public private(set) var state: PhotoFlowState = .idle` 与 `public private(set) var context = ControllerContext()`。
- 核心方法：`public mutating func reduce(_ input: PhotoFlowInput, at now: TimeInterval) -> [PhotoFlowEffect]`。
- US2 主流程状态迁移：
  1. `.idle` + `.command(.photo)`：记录 `photoRequestedAt = now` → 进入 `.waitingReply`（等待当前对话回复播完）并记录 `M_photoStart` 起点（或按 `photo-flow.md`：若收到 `.assistantSpeechEnded` 时仍在 `.waitingReply`，立即进入 `.checkingPermission`，并下发 `[.suspendGestures, .checkPermission]`）。
  2. `.checkingPermission` + `.permission(.authorized)`：进入 `.confirming(ConfirmState(askCount: 1, isPrompting: true))` → 下发 `[.showPreview, .emitCue(AvatarCue(emotion: .playful, action: .lookAround, hold: true)), .speakPhrase(.askReady)]`（若此时人脸不在画面，可先走 `.waitingFace`，US2 场景人脸在画面则直接进入 `.confirming`）。
  3. `.checkingPermission` + `.permission(.notDetermined)`：下发 `[.requestPermission]`，等待 `.permission(...)` 回传；若 `.denied` → 下发 `[.speakPhrase(.permissionDenied), .showPermissionDenied, .resumeGestures, .endCue]` 并回 `.idle`（绝不进入 `.confirming`）。
  4. `.confirming` + `.command(.photoReady)`：进入 `.countingDown(beat: .three)` → 下发 `[.holdReplies, .startCountdown(CountdownScript.default)]`（并下发对应节拍 `AvatarCue`：`three` → `.playful/.wave`、`two` → `.playful/.nod`、`one` → `.happy/.wave`、`cheese` → `.happy/.heart(hold: true)`）。
  5. `.countingDown` + `.beatReached(beat)`：更新 `beat` 并发出对应 `AvatarCue`；到达 `.cheese` 时记录 `cheeseReachedAt = now`，当 `.countdownFinished`（或 `.cheese` 节拍触发快门点）到来 → 进入 `.capturing` → 下发 `[.playShutter, .flashScreen, .capturePhoto]`。
  6. `.capturing` + `.photoCaptured(photo)`：记录 `shutterCapturedAt = now`（计算 `M_shutter = shutterCapturedAt - cheeseReachedAt`），进入 `.saving` → 下发 `[.hidePreview, .savePhoto(original: photo, composite: nil)]`（Phase 4 `composite` 为 `nil`）。
  7. `.saving` + `.saveCompleted(result)`：进入 `.showingThumbnail(result)` → 下发 `[.releaseReplies(discardingTurnsStartedBefore: now), .resumeGestures, .emitCue(AvatarCue(emotion: .happy, action: .cheer, hold: false)), .showThumbnail(result), .startThumbnailTimer(4.0)]`（然后 4s 到期或用户关闭后回 `.idle` + `.endCue`；若用户点开大图 `.thumbnailOpened`，取消 4s 定时器，待 `.thumbnailClosed` 后回 `.idle`）。
  8. 任意活跃态 + `.command(.photoCancel)` 或 `.backgrounded`：取消倒数/定时器、`.hidePreview`、`.releaseReplies(discardingTurnsStartedBefore: now)`、`.resumeGestures`、`.endCue`、回到 `.idle`（`.command(.photoCancel)` 时按需播 `.cancelled`，`.backgrounded` 时静默取消）。

#### 7.3 `PhotoFlowRunner`（actor 编排器，T027 / T032）
- 注入协议：`PhotoCaptureSource`、`PhotoLibraryWriter`、`CountdownVoice`、`PhotoAudioFeedback`、`GestureSuspending`、`ReplyHolding`、`MMCore.Clock`（以及可选的 `onStateChange` / `events: AsyncStream<ConversationEvent>` 用于向 `AvatarScreen` 发送 `assistantCue` / `assistantCueEnded`）。
- 串行执行 `PhotoFlowController.reduce`，为异步副作用（`requestPermission`、`speakPhrase`、`startCountdown`、`capturePhoto`、`savePhoto`、定时器）维护可取消的 `Task` 句柄，任何状态退出或 `cancel()` 时确保旧 `Task` 取消且不会回写过期输入（通过 generation token 防乱序回灌）。
- 在 `capturePhoto` 前后采集帧追踪状态与耗时，汇总成 `PhotoAttempt`（`M_photoStart`、`|M_shutter|`、`M_trackGap`、结果枚举）供 `PhotoAttemptMetrics` 记录。

#### 7.4 `PhotosLibraryWriter`（`#if os(iOS)`，T033）
- 仅使用 `PHPhotoLibrary.authorizationStatus(for: .addOnly)` 与 `await PHPhotoLibrary.requestAuthorization(for: .addOnly)`（`.authorized` / `.limited` 均映射为 `.authorized`；`.notDetermined` → `.notDetermined`；`.denied` / `.restricted` → `.denied`）。
- `save(original:composite:creationDate:)`：在单个 `PHPhotoLibrary.shared().performChanges` 中为 `original` 创建 `PHAssetCreationRequest.forAsset()`，通过 `addResource(with: .photo, data: original.data, options: nil)` 写入内存 JPEG（零临时文件）并设置 `request.creationDate = creationDate`；若 `composite != nil`（Phase 6 使用）在同一事务中写入第二张资产并共享 `creationDate`。

#### 7.5 `photo-phrases.json` & `PresetCountdownVoice`（T034）
- `App/MiniMate/Resources/photo-phrases.json`：按 004 `PresetCatalog` JSON schema 定义拍照短句：
  - `photo.askReady`（"准备好了吗？" / "好啦，摆好姿势告诉我呀"）
  - `photo.countdown.3`（"三"）、`photo.countdown.2`（"二"）、`photo.countdown.1`（"一"）、`photo.countdown.cheese`（"茄子！"）
  - `photo.stillNotReady`（"不急，准备好告诉我"）
  - `photo.giveUp`（"那下次再拍吧"）
  - `photo.cancelled`（"好，那先不拍啦"）
  - `photo.noFace`（"你在哪呀，来镜头里吧"）
  - `photo.noFaceGiveUp`（"没找到你，下次再拍吧"）
  - `photo.permissionDenied`（"还没有相册权限，打开权限后再拍吧"）
- `AppComposition` 初始化 `PresetCacheStore` 时加载 `photo-phrases.json` 并通过 `PresetCatalog.bundled.merging(photoCatalog)` 合并（按决策 2 处理 `catalogVersion`）。
- `PresetCountdownVoice`：
  - 静音态（`isMuted() == true`）或预合成短句未就绪时，自动委派给 `SilentCountdownVoice`（仅按节拍延时推进、不发声、不阻断）；
  - 正常态调用 `presetPlayer.play(category:turnID:interruptible: false, emitsEmotion: false)`，并记录每次 `turnID` 以便 `stop()` 调用 `presetPlayer.stop(turnID:)` 立刻中断非可打断轨道上的倒数声。

#### 7.6 `AudioFeedbackAdapter`（T035）
- 读取 `Bundle.main.url(forResource: "shutter", withExtension: "caf")`，用 `AVAudioFile` 一次性解码为 24 kHz 单声道 `Int16` PCM `AudioChunk` 缓存于内存；
- `playShutter()`：静音态直接返回；否则经共享 `AudioIO.enqueue(chunk, turnID: UUID(), interruptible: false)` 播放并等待完成或即发即返（不阻塞 `capturePhoto`）。

#### 7.7 `AppComposition` / `AvatarScreen` / UI 浮层 / 调试注入（T035 / T036 / T037）
- `AppComposition.BuiltConversation` 暴露本次对话实例共享的 `audioIO` 与 `presetPlayer`（`DefaultPresetPlayer`），供 `PhotoFlowCoordinator` 组装 `PresetCountdownVoice` 与 `AudioFeedbackAdapter`。
- `AvatarScreen`：
  - `AvatarScene` 持有 `PhotoFlowCoordinator`，把 `engine.events` 中的 `.assistantCommand`、`.assistantSpeechEnded`、`.userSpeechStarted` 与 `perceptionSource.features` 中的 `isFaceTracked` 转发给 `PhotoFlowCoordinator`；
  - `PhotoFlowCoordinator` 发出的 `.assistantCue` / `.assistantCueEnded` 注入 `AvatarScene.enqueueConversationItem`（与对话事件同一串行队列合流进入 `EmotionStateMachine`）；
  - `currentPresenceInputs` 与 `currentPowerConditions` 接入 `isPhotoFlowActive` / `isPhotoFlowLocked`；
  - `handleBackground()` 调用 `photoCoordinator.handleBackground()`；
  - 静音态变化同步给 `photoCoordinator.setMuted(_:)`。
- 3 个拍照 UI 浮层（`App/MiniMate/Photo/PhotoOverlays.swift`）：
  - `PhotoPreviewOverlay`：右上角镜像取景小窗（圆角卡片、不遮挡小瓜主脸部），订阅 `ARKitPerceptionSource.previewFrames(maxFPS: 15)` 并在隐藏时立即取消订阅释放资源；
  - `ShutterFlashOverlay`：全屏短促白光闪动（约 180 ms 淡出），`allowsHitTesting(false)`；
  - `PhotoThumbnailOverlay`：左下/右下角缩略图卡片（4 s 自动收起），点击弹出全屏 `sheet` 大图查看器（打开后取消 4 s 自动关闭，手动关闭后回 `.idle`）。
- `PhotoDebugPanel`（T037）：
  - 新增「US2 语音拍照模拟」Section：提供「模拟 `<cmd:photo>`」「模拟 `<cmd:photoReady>`」「模拟 `<cmd:photoCancel>`」「模拟回复播完」按钮，实时显示当前 `PhotoFlowState` 与最近 `PhotoAttempt` 指标（`M_photoStart`、`|M_shutter|`、`M_trackGap`、触发/成功统计）。

### 8. 原子化施工步骤

1. **T023 / T025 测试补齐**：在 `RealtimeTextEngineTests.swift` 补 C-1 / C-2；在 `MMAudioTests` 补 AF-1–AF-3（含 `cancel(turnID:)` 清非可打断轨道）。
2. **T024 / T029**：先写 RH-1–RH-5 失败单测，再在 `RealtimeTextConversationEngine.swift` 实现 `holdReplies` / `releaseReplies(discardingTurnsStartedBefore:)`，跑通全部 `MMConversationTests`（确认 GI-10 等 004/003 测试无回归）。
3. **T026 / T031**：先写 `PhotoFlowControllerTests.swift`，再实现 `PhotoFlowController.swift` 与 `PhotoAttemptMetrics.swift`，跑通纯逻辑状态机测试。
4. **T027 / T032 / T033**：先写 `PhotoFlowRunnerTests.swift`（基于 `PhotoFakes` + `VirtualClock`），再实现 `PhotoFlowRunner.swift` 与 `PhotosLibraryWriter.swift`（`#if os(iOS)`），跑通全部 `MMPhotoTests`。
5. **T034**：新增 `App/MiniMate/Resources/photo-phrases.json`、`PresetCountdownVoice.swift`，在 `AppComposition.swift` 合并目录并验证 `PresetCatalog` 解析与合成进度。
6. **T035 / T036 / T037**：实现 `AudioFeedbackAdapter.swift`、`PhotoFlowCoordinator.swift`、`PhotoOverlays.swift`，接入 `AppComposition.swift`、`AvatarScreen.swift` 与 `PhotoDebugPanel.swift`。
7. **自动化验收门禁**：运行 `MiniMateKit` 全量 `swift test` 与 iOS 真机架构 `xcodebuild build`，无 warning/error 后交付进入 **T038 真机验收**。

### 9. 确定性测试矩阵与验收门禁命令

#### 自动化测试矩阵
| 套件 | 覆盖契约 | 关键断言 |
|---|---|---|
| `TagParserTests` | T-8 / T-9 / T-10 + 随机分块 | 已覆盖，回归全绿 |
| `RealtimeTextEngineTests` | C-1 / C-2 / C-3、RH-1–RH-5、GI-10 | hold 期间发命令但不发 TTS/播放事件（含 C-3）；release 按时间截断丢弃旧轮、按序补播新轮；打断仅清可打断轨道；幂等 |
| `MMAudioTests` | AF-1–AF-3 | `flush()` 保留 `nonInterruptible`；`cancel(turnID:)` 精确清理 `nonInterruptible` 且不影响无关 turn |
| `PhotoFlowControllerTests` | PF-1–PF-14（US2 主链路 + 取消 + 权限 + 缩略图 4s/打开大图） | 状态迁移、副作用顺序、权限拒绝不进确认、后台静默取消、计时边界 |
| `PhotoFlowRunnerTests` | 编排器 + `PhotoAttemptMetrics` | 完整自拍写入 `InMemoryLibraryWriter`（`composite == nil`）、`M_photoStart` / `M_shutter` / `M_trackGap` 统计、静音与无预合成回退 `SilentCountdownVoice` |

#### 验收门禁命令
```bash
# 1. MiniMateKit 全量测试（Swift 6 严格并发）
cd Packages/MiniMateKit && swift test

# 2. App 真机目标编译验证（不签名，确保 iOS #if os(iOS) 代码零编译错误）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

#### T038 真机验收清单（`quickstart.md` 第三、四、八节）
- 第三节（基本拍照）：10 种说法请求拍照触发 ≥ 9/10（SC-002）；「准备好了」≥ 9/10 开始倒数；倒数期间微笑/比心不打断；缩略图点开超过 4 s 不自动关闭；相册每次新增 1 张真实原图；`|M_shutter|` p50 < 150 ms / p90 < 250 ms（SC-004）；追踪中断 ≤ 500 ms（SC-005）；`M_photoStart` p50 < 300 ms（SC-010）；首次重置权限先弹「仅添加」授权。
- 第四节（误触发）：20 轮提及照片的非请求对话，误触发 0/20（SC-003）。
- 第八节（隐私）：完整拍照流程上传图像字节数为 0（SC-009）。
