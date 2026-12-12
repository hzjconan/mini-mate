# Handoff: 011-singing Phase 6 — SongCoordinator 编排、App 接入与唱歌视觉动效

**Status**: 已完成并获真机验收（Phase 6 `T040`–`T044` 及真机观感调优全部收口）  
**Feature**: `011-singing` | **Phase**: Phase 6（US1: `T040`–`T044`；`T045`–`T046` 正式数据回填 `research.md` 待后续统一采样）  
**Baseline**: `main` @ `0f6d18d`（Phase 5 已验收提交）

---

## 上篇：已定产品口径与设计方案

### 1. 本阶段交付目标

打通 **US1（明确要求唱歌）** 的端到端闭环：
- 用户对小瓜说“给我唱首歌” → 对话大脑输出 `<cmd:sing>` → `SongCoordinator` 触发思考姿态、收集本轮转写与记忆上下文 → 调用 `TextLLMSongComposer` 写词 → 调用 `VolcMusicSongRenderer`（豆包音乐 v5.0）生成完整歌声 → 待形象页可见且对话引擎空闲后经 Phase 5 的 `ConversationEngine.performSong` 唱出来 → 首个音频块入队后立即持久化到 `FileSongBookStore`；
- 同步补齐主界面 **等待创作阶段胶囊动画（2A）** 与 **演唱双侧音符飘动动效（3A）**，以及 `ConversationDebugPanel` 的唱歌调试分组。

---

### 2. 核心设计原则（已拍板）

#### 原则 1：能不取消就不取消（保护创作时间与费用成本）
豆包音乐 v5.0 创作耗时长（40–145s）且有调用成本，因此把 `SongCoordinator` 的生命周期上移至 **`AppComposition`（App 级持久化实例）**，与单次 `ConversationEngine` 生命周期解耦：

- **以下情况一律不取消，后台继续保活**：
  1. **准备期正常聊天 / 哼歌 / 环境声**：`userSpeechStarted` 不取消，小瓜照常听、想、答；
  2. **离开形象页**（如进入「设置」或调试页再返回）：HTTP 写词/轮询不中断；若期间歌已写好则暂存内存于 `readyToPerform`，回到形象页且对话引擎重连就绪后自动开唱；
  3. **短暂切后台**（如切出去回消息）：不主动取消；iOS 侧参考记忆整理模式向系统申请 `UIApplication.beginBackgroundTask` 尽量延续 20–25s 后台窗口，切回前台后轮询自动恢复；
  4. **实时语音 WebSocket 短暂重连或抖动**：不因实时连接波动抢杀正在进行的 HTTP 写词/生成任务，交由 HTTP 请求自身超时/错误处理决定生死；
  5. **短暂移开视线触发“注视暂停（`.paused`）”**：不取消，停在 `readyToPerform` 等用户看回屏幕后开唱。

- **仅以下情况才主动取消并丢弃结果（不写歌本、不播失败说明）**：
  1. **用户明确喊停**：本轮转写命中明确取消词（如“别唱了 / 不唱了 / 取消唱歌 / 算了不唱 / 别写了”等，由 `SongCancelIntentMatcher` 匹配），或轻点顶部等待胶囊右侧的 `×` 按钮；
  2. **用户明确静音**：语音静音词 / 嘘手势 / 调试静音开关；
  3. **切换离线模式**：`offlineStatus != .inactive`（端侧离线态无法继续云端生成/演唱）。

> 实施时同步修订 `specs/011-singing/contracts/song-performance.md` 的 `CO-5` 口径，确保契约、代码与测试三者一致。

#### 原则 2：准备期对话协作与“歌曲好了”的开唱时机调度（`readyToPerform`）
1. **准备期正常对话**：
   - 收到 `<cmd:sing>` 后先调用 `setSongComposing(true)` 进入 `.thinking` 姿态并显示顶部阶段胶囊（**「正在构思歌词…」→「正在谱曲录音…」**）；
   - 若用户开口聊天，引擎按 Phase 5 `SP-9` 自动把 3D 姿态让位给正常对话，**顶部胶囊保持常驻**；聊完后不硬切回 `.thinking`，保持自然待机，避免画面突兀；
   - 准备期重复收到 `<cmd:sing>` 由 `CO-4` 直接忽略。
2. **歌曲生成完成时的开唱时机**：
   - **当前可唱**（形象页可见 + App 在前台 + 引擎已连接且 `turnPhase == .idle` + 未静音/未注视暂停/未拍照锁定）：直接调用 `performSong` 开唱；
   - **当前不可立即开唱**（正在和用户对话 / 拍照中 / 在设置页 / 后台 / 重连中 / 短暂注视暂停）：
     - 切入 **`readyToPerform`**，内存保留成品 `SongAudio` 与 `SongDraft`，顶部胶囊切换为 **「歌曲写好了，马上开唱…」**；
     - 一旦回到“形象页可见 + 已连接 + 对话轮自然回到 `.idle` + 非静音/非拍照/非注视暂停”，再留 **`500 ms` 自然换气停顿**后自动调用 `performSong`（由 `SongDraft.introLine` 自然把话题接进歌声）；
     - 若 `500 ms` 内用户又开口连说，则继续顺延至下一轮结束；
     - **兜底计时规则**：仅在“形象页可见且引擎已连接”时累计 `readyMaxWait`（默认 **`60 秒`**；离页或切后台期间暂停计时不消耗额度）；若在前台连续忙满 60 秒仍无法开唱，则静默退出并丢弃内存音频，不播 `compositionFailed` 打扰用户。

#### 原则 3（已拍板）：视觉动效方案（先按推荐落地，真机实测后再微调）
- **等待动画（2A）**：主屏顶部安全区下方 `.thinMaterial` 阶段胶囊，左侧轻柔摆动的 `music.note` 图标，中间随阶段切换 **「正在构思歌词…」→「正在谱曲录音…」→「歌曲写好了，马上开唱…」** 配三点波浪跳动，右侧带轻巧 `×` 取消按钮；准备期与演唱期阻止屏幕自动变暗/进入 away 状态。
- **演唱音符动效（3A）**：仅在 `phase == .performing` 期间激活；纯 SwiftUI `TimelineView` + SF Symbols（`music.note` / `music.note.list` / `music.quarternote.3`），从屏幕中下部小瓜左右两侧错落飘出 5–7 枚音符，沿轻微 S 型轨迹上浮摇摆渐隐（避开面部中央不挡口型），色调随 `songEmotion` 微调；演唱结束或被打断时立即停止生成并快速淡出（≤ 0.35s）；热态 `.serious/.critical` 或低电量自动降频减量；系统开启「减弱动态效果」时退化为边角静态呼吸音符。

#### 原则 4（已拍板）：Phase 6 范围边界
- 交付 Phase 6（US1 `T040`–`T044` + 2A/3A 动效 + 准备期防变暗/防息屏）；不含 Phase 7 DEBUG 记忆注入与 Phase 9 歌本设置页（`SongBookView`）。

---

## 下篇：面向实施方的零歧义施工图

> 严格遵循测试先行（`T040` → `T041` → `T042`–`T044`）。

### 1. 模块与文件变更清单

| 任务 | 文件路径 | 变更类型 | 核心职责 |
|---|---|---|---|
| `T040` | `Packages/MiniMateKit/Tests/MMConversationTests/SongCoordinatorTests.swift` | 新增 | 覆盖 CO-2/CO-4/CO-5（高宽容度取消 + `SongCancelIntentMatcher`）/CO-6/CO-7/CO-9/CO-10；引擎解绑/重绑不断任务（模拟离页/切后台恢复）；`readyToPerform` 忙时顺延+500ms换气开唱、连聊顺延、离页暂停超时计时、前台60s超时静默退场 |
| `T041` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongTypes.swift` | 微调 | `SongCoordinatorPhase` 新增 `.readyToPerform`；`SongCancelReason` 新增 `.userCancelled`、`.readyTimeout` |
| `T041` | `Packages/MiniMateKit/Sources/MMConversation/Song/SongCoordinator.swift` | 新增 | `actor SongCoordinator` + `SongCancelIntentMatcher` + `SongEngineReadiness`：支持 `attachEngine(_:)` / `detachEngine()` 动态绑定；事件消费、4 轮环形缓冲、转写等待、compose→render→(readyToPerform)→performSong→store.insert→waitForSongEnd、诊断流发布 |
| `T042` | `App/MiniMate/AppComposition.swift` | 修改 | 持有 App 级 `songCoordinator`（及懒加载 `FileSongBookStore`）；计算 `SongCapability`；可用时向 `extraInstructions`（首连/刷新/重连恢复）追加 `SongInstructions.text`；装配独立 `TextLLMProvider`、`VolcMusicSongRenderer`、MainActor `contextSource`；切后台时若 `songCoordinator` 处于 `composing`/`rendering` 申请 `beginBackgroundTask` 尽量保活 |
| `T043` | `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | `AvatarScene` 从 `AppComposition` 订阅 `songCoordinator` 状态流更新 `songDiagnostics` / `activeSongEmotion`；启动对话时 `attachEngine`，停会话/离页/后台时仅 `detachEngine` + 更新可见性而不取消准备任务；静音时调用 `cancel(reason: .muted)`；在场防变暗逻辑纳入 `isSongActive`；挂载 `SongOverlaysView` |
| `T043` | `App/MiniMate/Song/SongOverlays.swift` | 新增 | 实现等待阶段胶囊（2A）与双侧上浮渐隐音符动效（3A），遵守 Reduce Motion 与热态/低电量降级 |
| `T044` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 新增「小瓜唱歌（011）」调试段：capability、phase、分段耗时、来源、违规、sync 状态、取消原因、保存错误；模拟创作失败开关、创作预览/唱歌预览/动效预览按钮 |
| 契约同步 | `specs/011-singing/contracts/song-performance.md` | 微调 | 同步更新 CO-5（高宽容度取消 + App 级跨页/短暂后台保活）与 `readyToPerform` 顺延开唱规则 |

---

### 2. 关键技术设计细节

#### 2.1 `SongCoordinator` 引擎解绑/重绑与 `readyToPerform`（`T041`）
- **引擎动态绑定（跨离页/后台保活的核心）**：
  - `SongCoordinator` 持有弱引用或可替换的 `private var engine: (any ConversationEngine)?`；
  - `attachEngine(_ engine: any ConversationEngine)`：新对话引擎启动时绑定，并唤醒可能正在 `readyToPerform` 等待的开唱流程；
  - `detachEngine()`：离开形象页/切后台/停会话时仅解绑引擎并将 `readiness.isEngineAttached = false`、清空 4 轮对话环形缓冲，**绝不取消**正在进行的 `composing` / `rendering` / `readyToPerform` 任务（仅当处于 `performing` 时，底层引擎停止已自然终止播放，`waitForSongEnd` 返回 `.cancelled` 并正常收尾回 `.idle`）。
- **引擎与界面就绪态 `SongEngineReadiness`**：
  - 字段：`isEngineAttached: Bool`、`isAvatarScreenVisible: Bool`、`isAppActive: Bool`、`isTurnIdle: Bool`、`isMuted: Bool`、`isGazePaused: Bool`、`isConnected: Bool`、`isOffline: Bool`、`isPhotoFlowActive: Bool`；
  - 主动取消触发（仅 `composing` / `rendering` / `readyToPerform`）：
    - `isMuted == true` → `cancel(reason: .muted)`；
    - `isOffline == true` → `cancel(reason: .offline)`；
    - 其余（`!isAvatarScreenVisible`、`!isAppActive`、`!isEngineAttached`、`!isConnected`、`isGazePaused`、`isPhotoFlowActive`）均**不取消**，仅用于门控 `readyToPerform` 何时可以开唱。
  - `canPerformNow`：`isEngineAttached && isAvatarScreenVisible && isAppActive && isConnected && !isOffline && !isMuted && !isGazePaused && !isPhotoFlowActive && isTurnIdle`；
  - `shouldTickReadyTimeout`：`isEngineAttached && isAvatarScreenVisible && isAppActive && isConnected && !isOffline`（离页或切后台期间不扣减 `readyMaxWait = 60s`）。
- **开唱调度与 `500 ms` 自然换气停顿**：
  - `render` 完成后先清除 `setSongComposing(false)`（若引擎仍连接），进入 `readyToPerform`；
  - 若 `canPerformNow` 立即为真且此前本就空闲无对话插入，可直接 `performSong`；若刚才有对话轮在进行，则等 `canPerformNow` 持续满足 `readyBreathDelay`（500 ms）后再调用 `engine.performSong(request)`；
  - 若调用瞬间又撞上用户开口导致返回 `.rejected(.engineBusy)` 或 `.rejected(.mutedOrPaused)`（且非明确 `.muted`），不报错，自动留在 `readyToPerform` 等待下一次空闲；
  - 达到前台累计 `60s` 上限 → `cancel(reason: .readyTimeout)`（静默放弃，不播 `compositionFailed`）。
- **防误触取消匹配（`SongCancelIntentMatcher`）**：
  - 仅在 `composing` / `rendering` / `readyToPerform` 阶段检查 `.userTranscript(text)`；
  - 归一化去标点空白后，命中明确取消词（如“别唱了 / 不要唱了 / 不唱了 / 取消唱歌 / 不用唱了 / 算了别唱 / 算了不唱 / 停止唱歌 / 停止写歌 / 别写了 / 不用写了”）→ `cancel(reason: .userCancelled)`。
- **失败处理（CO-6）**：
  - `compose` 或 `render` 真实失败（含网络彻底不可用导致 HTTP 失败/超时/校验失败）→ `setSongComposing(false)` → 回 `.idle`；仅当 `canPerformNow` 时调用 `engine.performSongNotice(.compositionFailed)`，否则静默记诊断。
- **落盘与完成标记（CO-7）**：
  - `performSong` 返回 `.started(songID)` 后立即 `store.insert(record, audio:)`（`firstPerformedAt = lastPerformedAt = now`，`completedOnce = false`，存储失败只记 `lastSaveError` 不影响演唱），随后 `await engine.waitForSongEnd(songID)`，`.completed` 时 `store.markPerformed(id: songID, at: clock.now, completed: true)`，最后回到 `.idle`。

#### 2.2 `AppComposition` 接线（`T042`）
- 持有 App 级 `songBookStore: FileSongBookStore` 与 `songCoordinator: SongCoordinator`（配置变更时刷新 `capability` / composer / renderer 工厂，但不强杀正在跑的歌）；
- `currentSongCapability()` 检查 `.realtimeBrain`（含 `memoryModelName` 与有效凭证，独立 `TextLLMProvider`）+ `.songRenderer`（豆包音乐 v5.0 Profile 与凭证，经 `providerRegistry.makeSongRenderer` 构造）；
- 仅在 `.available` 时将 `SongInstructions.text` 追加进 `extraInstructions`（首连 + `refresh` + `refreshRecoveryContext` 三处一致）；
- `limitBackgroundSongWork()`：在 `AvatarScene.handleBackground()` 时，若 `songCoordinator` 处于 `composing` / `rendering`，向 iOS 申请独立的 `UIApplication.beginBackgroundTask(withName: "MiniMate.SongPreparation")` 延续后台网络窗口，并在任务结束或系统到期回调时妥善 `endBackgroundTask`（到期回调仅结束后台任务标记，不主动 cancel 任务，允许回前台继续）。

#### 2.3 `AvatarScreen` 与 `SongOverlaysView`（`T043`）
- `AvatarScene.configure(from:)` 订阅 `composition.songCoordinator` 诊断流，同步维护 `songDiagnostics` 与 `activeSongEmotion`；
- `startConversation()` 成功后 `songCoordinator.attachEngine(engine)`；`detachAndBeginConversationStop()` 时 `songCoordinator.detachEngine()`；
- `handleScreenAppear()` / `handleScreenDisappear()` / `handleBackground()` / `handleForeground()` / `conversationDiagnostics` / `photoFlowCoordinator.isPhotoFlowActive` 变更时同步调用 `songCoordinator.updateEngineReadiness(...)`；
- `setConversationMuted(true)` 显式调用 `songCoordinator.cancel(reason: .muted)`；
- `currentPresenceInputs` 将 `songDiagnostics.phase != .idle` 纳入活跃保持信号，防等歌/唱歌期间屏幕变暗或进入 away；
- `AvatarScreen` 挂载 `SongOverlaysView`（2A 等待胶囊 + 3A 演唱音符动效，胶囊 `×` 回调 `scene.cancelSongPreparation()`）。

#### 2.4 `ConversationDebugPanel`（`T044`）
- 在 `#if DEBUG` 下新增「小瓜唱歌（011）」分组：展示 `capability`、`phase`、分段耗时、来源、`lastDraftTitle`、`lastViolations`、`songContextSyncStatus`、`lastCancelReason`、`lastSaveError`；
- 提供：模拟创作失败开关、创作预览按钮、触发唱歌预览按钮、以及「等待胶囊预览 / 音符动效预览」开关。

---

### 3. 验证计划

1. **SwiftPM 单元测试**（沙盒 + 用户本地）：
   - `swift test --filter "SongCoordinatorTests|SongEngineTests|ScriptedContextTrackerTests|SongBriefBuilderTests|SongDraftValidatorTests|SongBookStoreTests|VolcMusicSongRendererTests"`
   - 全量 `cd Packages/MiniMateKit && swift test`
2. **iOS Simulator 构建**（用户本地）：
   - `xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
3. **真机验收门禁（代码验收后）**：
   - `T045`：真机记录 `<cmd:sing>` 与最终转写时间差 10 次，回写 `transcriptWait` 与 `research.md` R3；
   - `T046`：真机执行 `quickstart.md` 3.1–3.4，重点验证：等待期聊天 + 写好后自动衔接开唱、进设置页/短暂切后台返回继续保活、明确喊停取消、2A 胶囊与 3A 音符动效观感。

---

### 4. 真机调优与最终收尾记录

在完成 `T040`–`T044` 闭环后，结合真机实测反馈完成以下专项打磨并通过用户真机验收：

1. **唱歌口型消除 W/O 残影**：`OutputLevelMeter.buildForSinging` 优化人声包络门限与映射曲线，避免 O 型嘴与 ω 嘴切换过渡区产生双边黑线残影并压制尾奏。
2. **演唱期仅明确打断**：`RealtimeTextConversationEngine` 演唱期间禁止普通环境说话误断播，仅响应用户明确停口令（1b）或显式取消。
3. **唱后闲聊口型粘滞修复**：修复唤起唱歌（作曲打断或唱完）后闲聊结束口型仍开/闭残留数秒的状态清理与口型包络重置问题。
4. **等待谱曲动态思考与氛围动效**：`RuleBasedEmotionStateMachine` 在初始 2.4 s `.thinking` 骨骼动作后切入动态构思循环（头眼轻缓游移与回望、上身 1°–2° 微晃、9.0 s / +9.5 s 周期轻动作、全程锁定闭合 ω 嘴形，不影响闲聊短时 `.thinking`）；`SongOverlays.swift` 新增 `SongComposingAmbienceOverlay`（双侧边缘闪耀/音符避开面部中央，遵守 Reduce Motion 与热态降级）及 `.rendering` 态三柱迷你均衡器。
5. **唱歌自然微动作（身动眼稳）**：`AvatarPose` 新增 `bodyRotation: SIMD3<Float>`，`RealityKitAvatarRenderer` 绑定 `Spine`（30%）/`Chest`（40%）/`UpperChest`（30%）及克制上臂惯性跟随（`±0.022 rad`）；`RuleBasedEmotionStateMachine.setSingingActive(_:)` 在演唱期驱动随情绪与 `activeAudioLevel` 调制的上身律动、头部视线反向补偿与二倍拍点头，以及高音段 `cheekSquint`/`browInnerUp` 微呼应。
