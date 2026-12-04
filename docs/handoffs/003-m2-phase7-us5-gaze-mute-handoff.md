# 003-m2 Phase 7（US5：视线软闸门、手势/语音静音、猫耳耷拉与 `shyCover` 修复）执行单

- **状态**：已验收收口（2026-12-04 真机 12/12 通过）
- **Git 基线**：`main` @ `5e20507`（工作区干净）
- **关键基线**：Swift 6.2（严格并发） / iOS 26+ / macOS 26 / Xcode 26 / Swift Testing / Blender 5.3.0（Route 1 主力 3D 资产管线）/ 当前全量单测 **335/335（38 suites）**
- **拍板决议摘要**：用户已全按推荐项拍板定稿（`1A / 2A / 3A` + 前置 6 项需求补充与 `shyCover` 修复：1B 取消主界面常驻静音按钮并新增“嘘”手势、2A+3A 仅注视+说“小瓜”解除静音且连说不丢话/单说“小瓜”照常发云端、4A 注视期静音语义词进持续静音并与 US4 纯停播词分流、5A 按契约实现 `GazeGatePolicy` 且 `raised` 阈值调试可调、静音姿态采用「嘟嘴 + 猫耳耷拉」、`shyCover` 害羞捂嘴姿势修复；§2 细粒度边界：`1A` 未注视 1b 命中静音词仅停播不进持续静音、`2A` 静音期暂抑感知反应与 `lookAround` 保猫耳稳定、`3A` 无摄像头/`isLooking == nil` 回退允许“小瓜”语音唤醒）

> **红线声明**
> - **隐私与开发红线（`AGENTS.md` & 宪章 VII）**：严禁读取用户配置的其他模型厂商的任何信息（连厂商名称都不行）；API Key 仅存 iOS Keychain（App）或环境变量（`mm-probe`），严禁写入仓库、日志或测试夹具；严禁触碰、读取或提交 `Assets/voice-samples/`。
> - **音频隐私不变式（PV-1 / PV-2）**：`GateState` 不为 `.open` 时 `RealtimeTextSession.send` 调用次数必须为 0；`.muted` 与 `.paused` 状态下严禁建立云端实时会话、上传 0 字节音频；静音期端侧唤醒监听强制 `requiresOnDeviceRecognition = true`，本地音频缓冲仅驻留纯内存且在离屏/重静音/停机/补发完成后立即清空。
> - **架构红线（宪章 I / II / IV）**：感知结果（含“嘘”手势、人脸框、视线）仅在端侧处理，绝不送入 LLM；渲染姿态必须经 `EmotionStateMachine` 输出 `AvatarPose` 驱动，禁止绕过状态机直写渲染器。
> - **只读基线保护**：严禁修改 `Assets/avatar/VRoid_V110_Female_v1.1.3.vrm`、`Assets/avatar/reference/`、`Assets/avatar/auto-build/out/minimate_phase1.*`、`minimate_glb_route2.*` 及 `docs/handoffs/` 内任何历史执行单。
> - **流程红线**：设计阶段仅创建本执行单，严禁修改业务代码、测试、脚本、USDZ 或 spec；实施完成向用户汇报验收前须走 `task-review-loop`；未经用户明确确认验收，不得勾选 `specs/003-m2-voice-conversation/tasks.md`，不得 `git commit`，不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：交付 `003-m2-voice-conversation` Phase 7 — **User Story 5（不看屏幕、电视声、静音，T047–T052）** 及用户已确认的 6 项需求补充与 `shyCover` 修复：
  1. `MMAudio` 实现纯逻辑 `GazeGatePolicy`（四规则时间边界），并完善 4A 词表分流（纯停播词 / 静音指令词 / “小瓜”唤醒词与同音容错）；
  2. `MMPerception` 新增 **“嘘”手势（`.shush`）**（食指竖直 + 其余指弯曲 + 嘴部/下脸人脸框位置约束 + 遮挡短缓存 + 热降级/无脸边界）；
  3. `MMConversation` 升级 `RealtimeTextConversationEngine`：接入 `.muted`/`.paused` PV-2 强保障、注视期静音语音指令拦截（播放期与空闲/聆听期均生效、不提交云端）、以及静音+注视期端侧“小瓜”唤醒 + 纯内存音频缓冲并发建连与**连说不丢话**补发；
  4. `MMEmotion` + `MMAvatar` + Blender Route 1 管线：新增 2 根猫耳骨骼 `J_Opt_L_CatEar` / `J_Opt_R_CatEar` 与头顶发箍椭球隔离蒙皮，修复 `shyCover` 害羞捂嘴动作，导出同步 `minimate.usdz` 并实现静音期持续「嘟嘴 + 猫耳耷拉」（不与眨眼/呼吸/注视冲突）与 `paused → Idle`；
  5. `App/MiniMate` 接线 `GazeGatePolicy` 与 `.shush`（主界面不放常驻静音按钮；调试面板补充视线决策状态、`raisedBoostDB` 滑杆、唤醒/指令诊断、调试静音开关与静音姿态预览）。
- **选择理由**：主会话已定题。已核验前置依赖全部满足：Phase 1–6（US1–US4，T001–T046）在 `specs/003-m2-voice-conversation/tasks.md` 中均已勾选 `[x]`，工作区位于干净基线 `main @ 5e20507`，335/335 既有单测与 Route 1 3D 资产链均完好，无阻断冲突。
- **摸底关键发现（实测验证）**：
  1. **猫耳骨骼 USDZ 四元数精确对齐（已通过 Blender 5.3 + `pxr` 实测到 5 位小数）**：由于 `J_Opt_L_CatEar`/`J_Opt_R_CatEar` 在 Blender 中向外上倾斜，其局部骨轴并非单位阵；但父骨骼 `J_Bip_C_Head` 严格竖直（`roll=0`）。实测 Blender 世界欧拉 `(0.15, ±0.72, 0.0)` 导出 USDZ 后满足 `pose * rest⁻¹ = q_z(∓0.72) * q_x(0.15) = (0.93327, 0.07013, ∓0.02640, ∓0.35128)`，因此在 `RealityKitAvatarRenderer` 中**左乘 Head 局部增量** `deltaInHead * skeletonRestPoses[earIdx].rotation` 即可 100% 复现 Blender 静态验证效果，且自动跟随头部转动/呼吸而不冲突。同时实测单纯 `ellip > 1.0` 会误选部分前刘海与后发（`y ∈ [-0.16, +0.17]`），必须叠加 `y` 轴带限（`|y - 0.010| < 0.048..0.068`）才能将蒙皮严格锁在耳廓三角区。
  2. **`shyCover` 局部滚转乘法顺序与多帧间隙实测**：`glb_ab_common.py` 中 `local_y_roll` 必须**右乘**（`q = world_q @ Quaternion((0,1,0), roll)`），在 `25% / 50% / 75%` 关键帧与脸部最小间隙分别为 **`16.86 mm / 3.69 mm / 45.55 mm`**，全部通过 `validate_glb_ab.py` 的 `≥ 2.0 mm` 硬门禁（左乘会压到 `1.30 mm` 触发穿模失败）。
  3. **既有 `RealtimeTextConversationEngine` 重连竞态与测试演化锚点**：
     - 既有 `resumeSessionIfNeeded()` 复用了断线退避 `reconnectDelays[0] = 500 ms`，会给“小瓜”唤醒连说平白增加 500 ms 建连延迟，且 `performReconnectLoop` 入口会调用 `cleanupTurnAfterConnectionLoss()` 杀掉唤醒期刚建立的本地缓冲轮次；须新增 `immediateFirstAttempt` + `preservePendingWakeTurn` + `reconnectGeneration` 防竞态，并在 `PendingWakeTurn` 补发时用排空循环线性化防 `await send` 期间新块乱序。
     - 按用户已拍板 4A（词表分流 + 注视常态聆听同步检测静音词）与 T051（`gateStateChanged(.muted/.paused)` 驱动状态机），共有 3 组既有单测须按新契约显式演进（详见 §7.1）：`BargeInDetectorTests`（原 18 词拆分为 14 纯停播 + 13 静音词）、`ConversationTransitionTests`（原 Phase 2 占位用例更新为验证 T051）、`RealtimeTextEngineTests`（原 US4 用例中按绝对 `startListeningCount == 1` 及 `"安静，安静。"` 做纯停播的断言，更新为基线差值与纯停播词 `"停一下，别说了。"`，防 `SuspendingStopPhraseRecognizer` 死锁）。
  4. **主界面语音状态胶囊（调试开启时）隐含显示缺陷**：`AvatarScreen.swift:1748` 目前仅按 `connectionState == .lost` 判为红点 `"网络不太好"`；在 `.muted`/`.paused` 按 PV-2 主动断开会话后会误报断网，本次顺手优先按 `gateState` 显示 `"已静音"` / `"已暂停"`。

### 2. 待用户拍板的决策清单

<!-- 仅列 3 项尚未拍板的细粒度边界权衡；用户已拍板的 1–6 项已作为既定事实写入下篇。下篇正文一律按全部推荐项（1A 2A 3A）写成无条件分支终态。若您全部认同推荐项，回复 "1A 2A 3A" 即可直接定稿开工。 -->

1. **未注视播放期（US4 1b）命中“安静 / 闭嘴”等静音语义词时的行为**
   - **1A（推荐）**：1b（未注视播放期）识别词表覆盖“纯停播词 ∪ 静音词”，命中后**仅停播当前回答、不进入持续静音**（保持 US4 原语义，防止电视或旁人喊“安静/闭嘴”把小瓜静默锁死；只有用户注视时说静音词才进入持续静音）。
   - **1B**：未注视播放期命中静音词也直接进入持续静音。*差量：若选 1B，需在 §5.4 `executeBargeIn1b` 中区分命中词属于 `MuteCommandMatcher` 时转入 `.muted`，并在 §7.1 调整 1b 命中 `"安静"` 用例及既有回归用例 `RealtimeTextEngineTests.swift:2844`。*

2. **静音期间的感知表情/手势反应与 Idle 张望动作**
   - **2A（推荐）**：静音期间保持视线跟随、呼吸与眨眼，但**暂抑感知表情反应、社交手势反应（挥手/比心/点赞）及 Idle 定时 `lookAround` 动作**，确保「嘟嘴 + 猫耳耷拉」全程稳定、不被 `SampledAnimation` 骨骼动作覆盖复位（退出静音后立即恢复）。
   - **2B**：静音期间仍允许笑/挥手等感知反应触发 `.reacting` 与骨骼动作，动作播完后恢复猫耳耷拉。*差量：若选 2B，需移除 §5.5 `RuleBasedEmotionStateMachine` 中的 `isMutedPostureActive` 感知反应/张望抑制守卫，并调整 §7.1 静音姿态稳定性断言。*

3. **无摄像头权限 / 感知不可用（`isLooking == nil`）时的静音解除兜底**
   - **3A（推荐）**：沿用 US4 `BargeInGazeTracker(fallbackWhenUnavailable: true)` 语义，当无摄像头权限或感知不可用（`isLooking == nil`）时，静音态仍启用端侧“小瓜”语音唤醒（同时保留调试面板静音开关），避免用户无摄像头时被困在静音态。
   - **3B**：`isLooking == nil` 时严格关闭静音唤醒，仅可通过调试面板静音开关解除。*差量：若选 3B，需在 §5.4 静音唤醒守卫中将 `isEffectivelyLooking` 收紧为 `gazeTracker.rawIsLooking == true`，并在 §7.1 更新无摄像头兜底用例。*

---

## 下篇：面向实施方的零歧义施工图

> 本下篇按 **用户已拍板 6 项 + `shyCover` 修复 + `1A / 2A / 3A`** 写成唯一终态，实施方严禁自行添加未约定的分支或顺手重构。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `GateState` / `GateThreshold` / `GazeGateDecision` | `Packages/MiniMateKit/Sources/MMCore/GateState.swift:2-35` | 已有全部枚举 case（`.muted`/`.paused`/`.closed`/`.open`；`.normal`/`.raised`/`.paused`），**无需修改** |
| `ConversationEvent` / `BargeInReason` | `Packages/MiniMateKit/Sources/MMCore/ConversationEvent.swift:2-34` | 已有 `.gateStateChanged(GateState)` 与 `.assistantSpeechInterrupted(BargeInReason)`，**无需修改** |
| `PreRollBuffer` | `Packages/MiniMateKit/Sources/MMAudio/PreRollBuffer.swift:4-54` | 已有 `append` / `snapshot()` / `drain()` / `clear()`，直接复用为静音期 3.0 s 纯内存唤醒预缓冲 |
| `VoiceActivityGate` / `VoiceGateParams` / `EnergyVoiceGate` | `Packages/MiniMateKit/Sources/MMAudio/VoiceActivityGate.swift:11-213` | 已有 `raisedBoostDB: 6.0`、`forceOpen()` 与 `EnergyVoiceGate.measureSignal(_:)`，直接复用 |
| `BargeInParams` / `BargeInGazeTracker` / `BargeInDetector` | `Packages/MiniMateKit/Sources/MMAudio/BargeInDetector.swift:17-165` | `BargeInParams.stopPhrases` 默认值引用 `StopPhraseMatcher.defaultStopPhrases`；`BargeInGazeTracker` 提供 1.0 s 宽限与 `nil` 回退 |
| `StopPhraseMatcher` / `StopPhraseRecognizer` / `FakeStopPhraseRecognizer` / `OnDeviceStopPhraseRecognizer` | `Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift:6-653` | 共享 `AudioIO.input` PCM + `StopPhraseAudioGain` + `SpeechDetectorGate.resolveValidAudioFormat`/`makePCMBuffer`；须向后兼容扩展 `startListening(phrases:contextualStrings:)`，不得破坏既有 mock `SuspendingStopPhraseRecognizer` |
| `GestureKind` / `GestureEvent` / `PerceptionFeatures` | `Packages/MiniMateKit/Sources/MMPerception/PerceptionFeatures.swift:4-78` | `GestureKind` 仅 3 case（`wave`/`heart`/`thumbsUp`），新增 `.shush` |
| `HandGestureClassifier` | `Packages/MiniMateKit/Sources/MMPerception/HandGestureClassifier.swift:36-951` | 纯逻辑手势分类器，`update(hands:at:)` 需加默认参数 `faceBox: NormalizedFaceBox? = nil` 保持全部旧单测零改动 |
| `ARKitPerceptionSource` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:22-586` | `gestureQueue` 使用 `VNImageRequestHandler(cvPixelBuffer:orientation:.leftMirrored)` 单飞行 12 Hz；在此并行增加 `VNDetectFaceRectanglesRequest` 与 `ARFaceAnchor` 遮挡缓存 |
| `ThermalGesturePolicy` | `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift:4-33` | `.serious` 限 `5 Hz`、`.critical` 限 `0 Hz`；**无需修改**，`shush` 需适配 5 Hz 下 `0.25 s` 丢帧容忍 |
| `AvatarPose` | `Packages/MiniMateKit/Sources/MMEmotion/AvatarPose.swift:10-30` | 新增 `public let earDroop: Float`（默认 `0`），保持旧构造器源码兼容 |
| `InternalExpressionPreset` | `Packages/MiniMateKit/Sources/MMEmotion/InternalExpressionPreset.swift:4-45` | 已有 `.pout` 内部预设（`mouthPucker: 0.85, cheekPuff: 0.35, browDown: 0.30, browInnerUp: 0.35, eyeSquint: 0.20`），直接复用为静音嘟嘴底材 |
| `RuleBasedEmotionStateMachine` | `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift:7-1549` | 第 519 行 `.gateStateChanged` 目前为 `break`；第 1513 行 `gestureMapping(for:)` 穷举 `GestureKind`；第 769 行 Step 3.5 实现 `poutOverlay` 冲突嘴键衰减 |
| `RealityKitAvatarRenderer` | `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift:66-606` | 第 492–569 行 `findHeadJoint` + `applyHeadRotation` 在 `playback == nil` 时直接写 `modelEntity.jointTransforms`；同处扩展猫耳关节索引与 Head-frame 四元数合成 |
| `ConversationEngine` / `ConversationDiagnosticsSnapshot` | `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift:17-198` | 已有 `setGazeDecision(_:)`、`setUserLookingAtScreen(_:)`、`setMuted(_:)`；仅需向 `ConversationDiagnosticsSnapshot` 追加带默认值的诊断字段 |
| `RealtimeTextConversationEngine` | `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift:6-2444` | 核心改造文件：统一 5 态 `OnDeviceVoiceWindowMode`、`PendingWakeTurn`、`closeSessionForPausedOrMuted` 与 `performReconnectLoop` |
| `AppComposition` | `App/MiniMate/AppComposition.swift:63-140` | 组装 `RealtimeTextConversationEngine` 与 `OnDeviceStopPhraseRecognizer`；确认默认 `VoiceCommandParams` 生效 |
| `AvatarScreen` / `AvatarScene` | `App/MiniMate/Screens/AvatarScreen.swift:597-648, 738-750, 1419-1500, 1716-1763` | 感知帧接入 `GazeGatePolicy` 与 `.shush`；`tick()` 必须透传 `earDroop`；修复胶囊 `.muted`/`.paused` 文案 |
| `ConversationDebugPanel` | `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift:22-226, 344-426` | 增加视线软闸门决策状态、`raisedBoostDB` 滑杆、端侧模式/静音词/唤醒词展示、调试静音开关 |
| `AvatarDebugPanel` | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:247-278, 693-706` | 手势计数补充 `嘘`；嘟嘴微调区补充 `预览静音姿态` |
| `glb_ab_common.py` / `validate_glb_ab.py` | `Assets/avatar/auto-build/scripts/glb_ab_common.py:256-326, 558-638, 683-780`；`validate_glb_ab.py:120-290, 433-462, 528-546` | 新增 2 根猫耳骨（共 30 骨）+ Step 5.6 耳廓蒙皮 + `key(local_y_roll=)` 与 `write_shy()`；补充猫耳骨骼与发箍零泄漏校验 |

#### 3.2 环境与第三方依赖实测陷阱

1. **沙盒内 `swift test` Clang Module Cache 权限**：沙盒内运行单测须使用：
   `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`（常规本机终端直接 `swift test`）。
2. **Swift 6.4 `Swift.Clock` 命名冲突**：所有源码与测试中引用时钟协议必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
3. **`SFSpeechRecognizer` 离线流式锁外调用铁律**：在 `OnDeviceStopPhraseRecognizer` 中严禁在持有 `OSAllocatedUnfairLock` 期间调用 `request.append(_:)`、`request.endAudio()` 或 `task.cancel()`（可能同步重入回调导致死锁）；须继续使用 `SpeechDetectorGate.resolveValidAudioFormat(request.nativeAudioFormat)` 转非交错格式后再喂 `makePCMBuffer`。
4. **猫耳骨骼局部轴 vs Head 局部系（Blender 5.3 + `pxr` 实测）**：`J_Opt_L_CatEar` / `J_Opt_R_CatEar` 因骨段斜向外上（`tail - head = (±0.050, 0, +0.090)`），骨骼自身 rest 朝向不是单位阵；实测 Blender 世界欧拉 `(0.15, ±0.72, 0.0)` 在 USDZ 中等价于 **Head 局部系左乘**：`deltaInHead = simd_quatf(angle: -sign * 0.72 * droop, axis: [0, 0, 1]) * simd_quatf(angle: 0.15 * droop, axis: [1, 0, 0])`，即 `transforms[idx].rotation = deltaInHead * skeletonRestPoses[idx].rotation`（严禁右乘或直接用 `rotationQuat(from:)` 当作骨局部欧拉！）。
5. **猫耳蒙皮防刘海/后发泄漏（Blender 5.3 实测）**：在 `Body` 网格中，`ellip > 1.0` 且 `z > 0.92, |x| > 0.08` 的顶点仍包含 `y ∈ [-0.16, -0.06]` 前刘海与 `y ∈ [+0.08, +0.17]` 后发，必须叠加 `t_y = 1.0 - _smoothstep((abs(y - 0.010) - 0.048) / 0.020)` 与 `t_side = _smoothstep((abs(x) - 0.100) / 0.020)` 将蒙皮严格限定在发箍外侧凸出的两只猫耳三角区（`y ∈ [-0.048, +0.058]`）。
6. **`shyCover` 局部滚转乘法顺序（Blender 5.3 实测）**：`J_Bip_R_LowerArm`（`+0.55`）与 `J_Bip_R_Hand`（`+0.90`）的 local-Y roll 必须**右乘**在 `ac._local_basis_for_world_euler` 之后（`q = q @ Quaternion((0, 1, 0), roll)`），否则间隙会从 `3.69 mm` 坍缩到 `1.30 mm` 触发 `validate_glb_ab.py` 穿模失败。
7. **RealityKit 骨架防飞出铁律**：`RealityKitAvatarRenderer.applyJointTransforms` 必须保留 `guard playback == nil else { return }`；在 `updatePlayback()` / `stopAction()` 复位 `skeletonRestPoses` 时须将 `lastWrittenEarDroop = -1` 迫使下一帧立刻恢复 `earDroop`。
8. **`AvatarScene.tick()` 构造新 `AvatarPose` 易漏字段**：`AvatarScreen.swift:1493` 手动重建 `AvatarPose` 传给 `renderer.apply(pose)`，必须显式传入 `earDroop`，否则渲染器永远收到默认值 `0`。
9. **`EngineActor` 并发重入与唤醒补发乱序陷阱**：
   - `executeWakeWordUnmute` 必须在首个 `await stopStopPhraseWindow()` **之前**同步完成 `isMuted = false` + `voiceGate.forceOpen()` + 建 turn + 创建 `pendingWakeTurn`，防止 `await` 挂起期间到来的音频块丢失或走入旧 `.muted` 分支；
   - `flushPendingWakeTurnIfNeeded` 每次 `await sendIfAllowed(chunk)` 都可能让新的 `processInputChunk` 抢入 actor，必须通过 `isFlushingWakeTurn` + `pendingWakeTurnTail` 排空循环保证严格 FIFO；
   - `closeSessionForPausedOrMuted()` 必须递增 `reconnectGeneration` 并同步清 `isReconnecting = false` 且在 `connectionState != .lost` 时复位为 `.lost`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Sources/MMAudio/GazeGatePolicy.swift` | 新增 | `GazeGatePolicyParams` 与纯逻辑 `GazeGatePolicy`（四条视线软闸门规则与单调时间边界） |
| `Packages/MiniMateKit/Sources/MMAudio/VoiceCommandMatchers.swift` | 新增 | 4A 静音指令匹配器 `MuteCommandMatcher`、2A+3A 唤醒词匹配器 `WakeWordMatcher` 及配置模型 `VoiceCommandParams` |
| `Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift` | 修改 | 4A 分流 `StopPhraseMatcher.defaultStopPhrases`（保留 14 条纯停播词）；为 `StopPhraseRecognizer` 增加向后兼容 `startListening(phrases:contextualStrings:)` 扩展，并在 `OnDeviceStopPhraseRecognizer` / `FakeStopPhraseRecognizer` 中支持自定义 `contextualStrings` |
| `Packages/MiniMateKit/Sources/MMPerception/PerceptionFeatures.swift` | 修改 | `GestureKind` 新增 `.shush` |
| `Packages/MiniMateKit/Sources/MMPerception/HandGestureClassifier.swift` | 修改 | 新增 `NormalizedFaceBox`、`Config` 的 `shush` 参数、`matchShush`（食指竖直+余指弯曲+嘴部/下脸 ROI）、`shush` 保持/锁存与优先级裁决（`shush > heart > thumbsUp > wave`），`update` 新增默认 `faceBox: NormalizedFaceBox? = nil` |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | 在同一 `VNImageRequestHandler` 中并行跑 `VNDetectFaceRectanglesRequest`，结合 `ARFaceAnchor.isTracked` 维护 1.5 s 遮挡容忍 `lastFaceBox` 缓存并传入 `gestureClassifier.update(hands:faceBox:at:)`；无脸/热降级/中断时清空缓存 |
| `Packages/MiniMateKit/Sources/MMEmotion/AvatarPose.swift` | 修改 | 新增 `public let earDroop: Float`（默认 `0`） |
| `Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift` | 修改 | 处理 `.gateStateChanged(.muted)`（持续「嘟嘴 + 猫耳耷拉」平滑进出、静音期暂抑感知反应与张望、暴露 `isMuted`）与 `.gateStateChanged(.paused)`（回 `.idle`）；`handleGestureTrigger` 对 `.shush` 安全忽略 |
| `Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift` | 修改 | 查找 `J_Opt_L_CatEar` / `J_Opt_R_CatEar` 关节；`applyJointTransforms` 合并头颈追踪与猫耳 Head-frame 耷拉四元数；提供可单测静态函数 `catEarDeltaRotation(isLeft:droop:)` |
| `Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift` | 修改 | 新增 `OnDeviceListeningMode`；在 `ConversationDiagnosticsSnapshot` 追加带默认值的 `gazeDecision` / `onDeviceListeningMode` / `lastMatchedMutePhrase` / `lastMatchedWakeWord` / `isWakeTurnReplaying` |
| `Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift` | 修改 | 统一 5 态 `OnDeviceVoiceWindowMode`；实现 4A 注视期静音语音指令拦截（1a 与常态 Listening 均生效、不 commit）、1b 停播不静音、2A+3A 静音+注视端侧“小瓜”唤醒 + `PendingWakeTurn` 并发建连零丢话补发、修复 `closeSessionForPausedOrMuted` 与 `performReconnectLoop` 重连竞态 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | 接入 `GazeGatePolicy` → `engine.setGazeDecision`；`.shush` 仅单向调用 `engine.setMuted(true)`；`tick()` 透传 `earDroop` 与静音姿态调试预览；修复底部语音胶囊 `.muted`/`.paused` 文案；新增 `setConversationMuted(_:)` 供调试面板调用 |
| `App/MiniMate/Screens/Debug/ConversationDebugPanel.swift` | 修改 | 新增「视线软闸门与静音（US5 / SC-007）」区块（决策状态、端侧监听模式、最近命中指令/唤醒词、调试静音开关）；闸门调参区新增 `raisedBoostDB` 滑杆 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | 手势累计计数补充 `嘘`；表情微调区新增 `预览静音姿态` 按钮 |
| `Assets/avatar/auto-build/scripts/glb_ab_common.py` | 修改 | `BONE_SPECS` 新增 `J_Opt_L_CatEar` / `J_Opt_R_CatEar`（共 30 骨）；`assign_glb_skin_weights` 新增 Step 5.6 耳廓椭球隔离蒙皮；`key()` 支持 `local_y_roll` 右乘；更新 `write_shy()` 参数 |
| `Assets/avatar/auto-build/scripts/validate_glb_ab.py` | 修改 | 新增猫耳骨骼存在性（Blend + USDZ 父骨 `J_Bip_C_Head`）、耳廓顶点数下限与发箍椭球内零泄漏硬门禁校验 |
| `Assets/avatar/auto-build/out/minimate_glb_route1.{usdz,actions.json}` & `App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}` | 重新生成并字节同步 | 通过 `build_glb_route1.py` → `export_glb_ab.py --route route1` → `validate_glb_ab.py --route route1` 产出并同步至 App 资源目录 |
| `Assets/avatar/auto-build/reports/validation-glb-ab.md` | 自动更新 | `validate_glb_ab.py --route route1` 自动刷新 Route 1 校验结果（保留 Route 2 历史行） |
| `Packages/MiniMateKit/Tests/MMAudioTests/GazeGatePolicyTests.swift` | 新增 | T047：`GazeGatePolicy` 四条规则、时间边界、无脸 3 s→raised / 30 s→paused、paused 200 ms 恢复、非法/倒退时间戳 |
| `Packages/MiniMateKit/Tests/MMAudioTests/VoiceCommandMatchersTests.swift` | 新增 | `MuteCommandMatcher`（4A 静音词含前缀/语气词/混合句反例/与纯停播词互斥）、`WakeWordMatcher`（“小瓜”及同音/连说/反例） |
| `Packages/MiniMateKit/Tests/MMAudioTests/BargeInDetectorTests.swift` | 修改 | 按 4A 词表分流更新原 18 词及 `"安静，安静"` 断言 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift` | 修改 | 新增 `.shush` 全套单测（嘴前正例、持续 0.45 s + 0.25 s 丢帧容忍、边沿锁存释放、无 `faceBox` 拒识、远离嘴部拒识、食指非竖直/多指伸直拒识、5 Hz 热降级正例、不破坏旧手势） |
| `Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift` | 修改 | 更新原 565 行占位用例并补充 T051 全套单测（`.muted` 持续嘟嘴 + `earDroop` 平滑进出、眨眼/呼吸/注视不冲突、静音暂抑感知反应与 `lookAround`、`.paused` → `.idle`、`.shush` 手势无 `.reacting`、猫耳四元数单元测试） |
| `Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift` | 修改 | 演进既有 US4 绝对计数与 `"安静，安静。"` 用例；补充 T048 + 4A + 2A/3A 全套集成测试（PV-2 静音/暂停断会话与 0 字节、恢复即连、4A 播放期与空闲聆听期说静音词进 `.muted` 且 0 commit、2A 连说“小瓜，给我讲个笑话”快连/慢连 FIFO 零丢话补发、3A 只说“小瓜”发云端、唤醒建连中重静音/paused/断网安全清理且 0 上传） |

#### 4.2 明确不做清单（Non-Goals）

- **主界面不放置常驻静音按钮**（遵守已拍板 1B；仅在调试面板提供调试开关）。
- **严禁改动 `EmotionTag`（8 枚举）、`ActionTag`（9 枚举）、`tts-emotion-doubao-tts.json` 或 `persona.md` / `TagParser` / `SentenceSplitter`**。
- **严禁修改 `Assets/avatar/auto-build/scripts/build_glb_route2.py`、`build_phase1.py` 及 `minimate_phase1.*` / `minimate_glb_route2.*`**。
- **严禁实施 US6（T053–T055 口型电平高频接入、`<act>` 字符偏移定时）或 US7**。
- **严禁触碰 `Assets/voice-samples/`、Keychain 真机密钥或任何厂商私有配置**。
- **未经用户真机确认验收前，严禁勾选 `specs/003-m2-voice-conversation/tasks.md`、严禁修改 `research.md` 的实测记录、严禁 `git commit` / `git push`**。

---

### 5. 精确接口与行为契约

#### 5.1 `MMAudio/GazeGatePolicy.swift`（T049 / 5A）

- **位置与精确签名**：`Packages/MiniMateKit/Sources/MMAudio/GazeGatePolicy.swift`
  ```swift
  import Foundation
  import MMCore

  public struct GazeGatePolicyParams: Sendable, Equatable {
      /// 有人脸（或丢脸前阶段）不看屏幕多久切入 `.raised`（默认 3.0 s）。
      public var notLookingToRaisedDuration: TimeInterval
      /// 无人脸持续多久切入 `.paused`（默认 30.0 s）。
      public var noFaceToPausedDuration: TimeInterval
      /// `.paused` 后重新出现人脸且注视屏幕持续多久恢复 `.normal`（默认 0.20 s）。
      public var pausedRecoveryLookingDuration: TimeInterval

      public init(
          notLookingToRaisedDuration: TimeInterval = 3.0,
          noFaceToPausedDuration: TimeInterval = 30.0,
          pausedRecoveryLookingDuration: TimeInterval = 0.20
      )
  }

  public struct GazeGatePolicy: Sendable, Equatable {
      public var params: GazeGatePolicyParams
      public private(set) var decision: GazeGateDecision = .normal

      public init(params: GazeGatePolicyParams = GazeGatePolicyParams())

      @discardableResult
      public mutating func update(
          isFaceTracked: Bool,
          isLookingAtScreen: Bool,
          at timestamp: TimeInterval
      ) -> GazeGateDecision

      public mutating func reset()
  }
  ```
- **精确状态转移表**（令 `looking = isFaceTracked && isLookingAtScreen`，浮点边界统一加 `+ 1e-9`）：
  - 参数消毒：构造时非有限值回退默认，负值夹紧为 `0`。
  - 时间守卫：`!timestamp.isFinite` 或 `lastTimestamp != nil && timestamp < lastTimestamp!` 时直接返回当前 `decision`，不修改计时器。
  - **当前 `.normal`**：
    - `looking == true`：清 `notLookingStartedAt = nil`、`noFaceStartedAt = nil`，保持 `.normal`。
    - `isFaceTracked && !looking`：清 `noFaceStartedAt = nil`；若 `notLookingStartedAt == nil` 则置 `timestamp`；若 `timestamp - notLookingStartedAt! + 1e-9 >= params.notLookingToRaisedDuration` → 切 `.raised`。
    - `!isFaceTracked`：若 `noFaceStartedAt == nil` 则置 `timestamp`；若 `notLookingStartedAt == nil` 则置 `timestamp`；先判 `timestamp - noFaceStartedAt! + 1e-9 >= params.noFaceToPausedDuration` → 切 `.paused`（清 `recoveryLookingStartedAt = nil`）；否则若 `timestamp - notLookingStartedAt! + 1e-9 >= params.notLookingToRaisedDuration` → 切 `.raised`（防侧头丢脸后 30 s 内仍按低门槛误收电视声）。
  - **当前 `.raised`**：
    - `looking == true`：清全部计时器，立即切 `.normal`。
    - `isFaceTracked && !looking`：清 `noFaceStartedAt = nil`，保持 `.raised`。
    - `!isFaceTracked`：若 `noFaceStartedAt == nil` 则置 `timestamp`；若 `timestamp - noFaceStartedAt! + 1e-9 >= params.noFaceToPausedDuration` → 切 `.paused`（清 `recoveryLookingStartedAt = nil`）。
  - **当前 `.paused`**：
    - `looking == true`：若 `recoveryLookingStartedAt == nil` 则置 `timestamp`；若 `timestamp - recoveryLookingStartedAt! + 1e-9 >= params.pausedRecoveryLookingDuration` → 清全部计时器并切 `.normal`。
    - `looking == false`（含有人脸但不看屏幕）：清 `recoveryLookingStartedAt = nil`，保持 `.paused`。
  - **`reset()`**：恢复 `decision = .normal`，清全部计时器与 `lastTimestamp = nil`。

#### 5.2 4A 词表分流与 2A/3A 唤醒词匹配（`MMAudio/VoiceCommandMatchers.swift` & `StopPhraseRecognizer.swift`）

- **4A 纯停播词表更新**（`Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift:7-12`）：
  ```swift
  public static let defaultStopPhrases: [String] = [
      "别说了", "别讲了", "不要说了", "先别说",
      "停下", "停一下", "暂停",
      "好了好了", "行了行了",
      "别说", "不要说", "停一停", "停吧", "先停下",
  ] // 共 14 条：移除归入静音指令词表的 "安静" / "安静点" / "闭嘴" / "住嘴"
  ```
- **新增文件 `Packages/MiniMateKit/Sources/MMAudio/VoiceCommandMatchers.swift`**：
  ```swift
  import Foundation

  /// 2A/3A 静音期端侧唤醒词（“小瓜”及高频近音容错）匹配器。
  public struct WakeWordMatcher: Sendable, Equatable {
      public static let primaryWakeWord: String = "小瓜"
      public static let defaultWakePhrases: [String] = [
          "小瓜", "晓瓜", "筱瓜", "肖瓜",
          "小呱", "小刮", "小挂", "小寡",
          "消瓜", "笑瓜", "小乖", "小花",
      ]

      public let phrases: [String]
      public init(phrases: [String] = Self.defaultWakePhrases)
      /// 规范化子串匹配：命中“小瓜”本身或连说句（如“小瓜，给我讲个笑话”）均立即返回命中词条。
      public func match(in transcript: String) -> String?
  }

  /// 4A 注视期语音静音指令匹配器（与 US4 纯停播词严格分流）。
  public struct MuteCommandMatcher: Sendable, Equatable {
      public static let defaultMutePhrases: [String] = [
          "静音", "开启静音", "进入静音", "先静音",
          "安静", "安静点", "安静一下",
          "别说话", "不要说话",
          "闭嘴", "住嘴",
          "别出声", "不要出声",
      ]

      public let phrases: [String]
      public init(phrases: [String] = Self.defaultMutePhrases)
      public func match(in transcript: String) -> String?

      /// 判定整句是否仅为静音指令：
      /// 1. 先经 `StopPhraseMatcher.normalize` 去空白/标点/符号；
      /// 2. 允许开头/结尾出现呼唤前缀（`wakePrefixes` 如“小瓜”及同音词）、礼貌词（“请你/请/你/帮我/给我/先/快”）及常见语气助词（`吧呀啊啦嘛哦呢嗯哈呐哇哎诶噢喔了`）；
      /// 3. 中间至少命中 1 条静音词（按长度降序贪心剥离，允许重复如“安静，安静”）；
      /// 4. 含任何其他实质内容（如“安静一下，我问你个事”“静音模式怎么开”）必须返回 `false`；仅说“小瓜”必须返回 `false`。
      public static func isMuteCommandOnly(
          _ transcript: String,
          phrases: [String] = Self.defaultMutePhrases,
          wakePrefixes: [String] = WakeWordMatcher.defaultWakePhrases
      ) -> Bool
  }

  /// 端侧语音指令与唤醒参数（挂入 RealtimeTextConversationEngineConfig）。
  public struct VoiceCommandParams: Sendable, Equatable {
      public var mutePhrases: [String]
      public var wakePhrases: [String]
      /// 传给 SFSpeechAudioBufferRecognitionRequest.contextualStrings 的偏置词（默认仅 `["小瓜"]`，防同音词反向拉偏识别）。
      public var wakeContextualStrings: [String]
      /// 静音+注视期纯内存本地环形预缓冲上限（默认 3.0 s）。
      public var wakePreBufferDuration: TimeInterval
      /// 唤醒后等待建连期间允许缓存的连说最大时长（默认 15.0 s，防极端弱网内存无界增长）。
      public var maxWakeReplayDuration: TimeInterval

      public init(
          mutePhrases: [String] = MuteCommandMatcher.defaultMutePhrases,
          wakePhrases: [String] = WakeWordMatcher.defaultWakePhrases,
          wakeContextualStrings: [String] = [WakeWordMatcher.primaryWakeWord],
          wakePreBufferDuration: TimeInterval = 3.0,
          maxWakeReplayDuration: TimeInterval = 15.0
      )
  }
  ```
- **`StopPhraseRecognizer` 协议兼容扩展**（`Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift`）：
  - 保留原有 `func startListening(stopPhrases: [String]) async` 签名不变。
  - 新增协议方法及默认扩展：
    ```swift
    public protocol StopPhraseRecognizer: Sendable {
        ...
        func startListening(phrases: [String], contextualStrings: [String]) async
    }
    public extension StopPhraseRecognizer {
        func startListening(phrases: [String], contextualStrings: [String]) async {
            await startListening(stopPhrases: phrases)
        }
    }
    ```
  - `OnDeviceStopPhraseRecognizer` 实现 `startListening(phrases:contextualStrings:)`：`s.activePhrases = phrases`，`request.contextualStrings = contextualStrings.isEmpty ? phrases : contextualStrings`；原有 `startListening(stopPhrases:)` 委托给 `startListening(phrases: stopPhrases, contextualStrings: stopPhrases)`。
  - `FakeStopPhraseRecognizer` 记录 `activeContextualStrings: [String]`（只读测试可观测），实现 `startListening(phrases:contextualStrings:)` 并复用既有状态逻辑。

#### 5.3 “嘘”手势检测（`MMPerception` — 1B）

- **`GestureKind` 扩展**（`Packages/MiniMateKit/Sources/MMPerception/PerceptionFeatures.swift:62-66`）：
  ```swift
  public enum GestureKind: String, Codable, Sendable, CaseIterable {
      case wave
      case heart
      case thumbsUp
      case shush
  }
  ```
- **`NormalizedFaceBox` 与 `HandGestureClassifier` 扩展**（`Packages/MiniMateKit/Sources/MMPerception/HandGestureClassifier.swift`）：
  ```swift
  /// Vision 归一化坐标系中的人脸包围盒：x ∈ [0, 1]（左→右），y ∈ [0, 1]（下→上）。
  public struct NormalizedFaceBox: Codable, Sendable, Equatable {
      public let minX: Float
      public let minY: Float
      public let width: Float
      public let height: Float

      public var maxX: Float { minX + width }
      public var maxY: Float { minY + height }
      public var midX: Float { minX + width * 0.5 }
      public var isValid: Bool {
          minX.isFinite && minY.isFinite && width.isFinite && height.isFinite
              && width >= 0.05 && height >= 0.05
      }

      public init(minX: Float, minY: Float, width: Float, height: Float)
  }
  ```
  - `HandGestureClassifier.Config` 新增带默认值的字段（不破坏既有 `Config(...)` 调用）：
    - `public var shushHoldDuration: TimeInterval = 0.45`（兼顾 12 Hz 正常与 5 Hz `.serious` 热降级）
    - `public var shushMinUpwardCosine: Float = 0.80`（食指与竖直向上夹角 `≤ 36.8°`）
    - `public var shushMouthHalfWidthRatio: Float = 0.45`（嘴部水平允许半宽占人脸宽比例）
    - `public var shushMouthMaxDistanceRatio: Float = 0.40`（食指上段 `indexPIP→indexTip` 到嘴部中心 `(midX, minY + 0.28 * height)` 的最大允许距离占 `max(width, height)` 比例）
    - 注：`holdDropoutTolerance` 默认值调整为 `0.25`（从 `0.22` 微调至 `0.25`，使 5 Hz 热降级 0.20 s 帧间隔容忍单帧抖动；验证旧 `HandGestureClassifierTests` 中丢帧测试边界确保无冲突，若旧测试显式测试 `> 0.22` 丢帧断开，则保持 `holdDropoutTolerance = 0.22` 不变而为 `shush` 单独设 `shushDropoutTolerance: TimeInterval = 0.26` — **强制采用独立 `shushDropoutTolerance = 0.26`，确保零改动旧手势测试！**）。
  - `HandGestureClassifier.update` 精确签名（100% 向后兼容）：
    ```swift
    public mutating func update(
        hands: [HandPoseFrame],
        faceBox: NormalizedFaceBox? = nil,
        at timestamp: TimeInterval
    ) -> GestureEvent?
    ```
  - **`matchShush(_ hands: [ValidHand], faceBox: NormalizedFaceBox?) -> Float?` 精确几何规则**：
    1. **强制人脸约束**：`guard let faceBox, faceBox.isValid else { return nil }`（无脸框绝不误触）。
    2. 对每只 `hand`：
       - 必需关节点：`indexMCP`、`indexPIP`、`indexTip`。
       - **食指伸直且竖直向上**：
         - `dist(indexTip, wrist) >= dist(indexPIP, wrist) * 1.06`
         - `dist(indexTip, indexMCP) >= scale * 0.42`
         - `cosAngle(indexPIP - indexMCP, indexTip - indexPIP) >= 0.35`
         - `indexTip.y > indexPIP.y && indexPIP.y > indexMCP.y`
         - 向量 `v = indexTip - indexMCP`：`v.y > 0` 且 `v.y / hypot(v.x, v.y) >= config.shushMinUpwardCosine`（默认 `0.80`）。
       - **其余三指（中/无名/小指）弯曲**：
         - 使用与 `fingerStates` 一致的伸直/弯曲判定统计 `middle`/`ring`/`little`：至少 `2` 根可见、`extended == 0`、`curled >= 2`（容忍侧手小指单指遮挡）。
         - `indexTip.y >= maxOtherTipY + scale * 0.25`（食指尖显著高出其余三指）。
       - **拇指约束**：若 `thumbTip` 可见，须满足 `thumbTip.y < indexTip.y - scale * 0.20`（排除比耶、L 字、张手与点赞）。
       - **嘴部 / 下脸区域位置约束**：
         - `indexTip.y >= faceBox.minY - 0.05 * faceBox.height` 且 `indexTip.y <= faceBox.minY + 0.72 * faceBox.height`（排除额头/头顶上方与胸前）；
         - `indexMCP.y <= faceBox.minY + 0.45 * faceBox.height`（指根在下脸/下巴下方）；
         - 食指上段中点 `midXRef = (indexPIP.x + indexTip.x) * 0.5` 满足 `abs(midXRef - faceBox.midX) <= faceBox.width * config.shushMouthHalfWidthRatio`；
         - 线段 `(indexPIP, indexTip)` 到嘴部中心 `mouthCenter = HandJointPoint(x: faceBox.midX, y: faceBox.minY + 0.28 * faceBox.height)` 的最短点到线段距离 `<= max(faceBox.width, faceBox.height) * config.shushMouthMaxDistanceRatio`（复用 `HandGestureClassifier` 已有二维几何辅助逻辑）。
       - 置信度取手腕 + 食指 3 关节 + 可见余指关节平均置信度，夹紧 `[0, 1]`。
  - **优先级与锁存**：
    - 单帧优先级：**`shush > heart > thumbsUp > wave`**（先算 `shushConfidence`，命中时不进 `heart`/`thumbsUp`；`shush` 与 `heart`/`thumbsUp` 独立保持计时器与锁存释放 `holdReleaseDuration = 0.25 s`）。
    - `reset()` 清空 `shushStartedAt = nil`、`shushLastMatchedAt = nil`。
    - `DebugSnapshot` 追加默认参数 `hasFaceBox: Bool = false`、`shushMatched: Bool = false`。
- **`ARKitPerceptionSource` 集成人脸框**（`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`）：
  - `MutableState` 增加：
    - `var lastVisionFaceBox: NormalizedFaceBox? = nil`
    - `var lastVisionFaceBoxAt: TimeInterval? = nil`
    - `var isFaceCurrentlyTracked: Bool = false`（在 `handleFrame` 锁内同步 `extractedFace != nil`；若 `!isFaceCurrentlyTracked` 则清空 `lastVisionFaceBox = nil`、`lastVisionFaceBoxAt = nil`！）
  - `gestureQueue.async` 内同一个 `VNImageRequestHandler(cvPixelBuffer: boxedPixelBuffer.value, orientation: orientation, options: [:])` 中：
    - 构造 `handRequest = VNDetectHumanHandPoseRequest()`（`maximumHandCount = 2`）与 `faceRequest = VNDetectFaceRectanglesRequest()`；
    - 一次调用 `try handler.perform([handRequest, faceRequest])`（保证手部与人脸框处于 100% 相同的 `.leftMirrored` 归一化坐标系）；
    - 从 `faceRequest.results ?? []` 取面积最大（或置信度最高）的 `VNFaceObservation` 转为 `NormalizedFaceBox(minX: Float(bb.minX), minY: Float(bb.minY), width: Float(bb.width), height: Float(bb.height))`。
    - 回到锁内：
      - 若 `!s.isFaceCurrentlyTracked`：传 `faceBox = nil` 并清空 `s.lastVisionFaceBox`（无脸边界铁律）。
      - 否则若本帧检测到有效 `detectedFaceBox`：更新 `s.lastVisionFaceBox = detectedFaceBox`、`s.lastVisionFaceBoxAt = dispatch.timestamp`，传入 `detectedFaceBox`。
      - 否则若 `s.lastVisionFaceBox != nil` 且 `dispatch.timestamp - (s.lastVisionFaceBoxAt ?? -1e9) <= 1.5`：使用遮挡缓存 `s.lastVisionFaceBox`（防食指遮嘴导致单帧 RGB 漏检）。
      - 否则：传 `nil`。
  - 在 `start()` / `stop()` / `setGestureRate(0)` / 热状态 `.critical` / `handleSessionWasInterrupted` / `handleSessionInterruptionEnded` 均清空 `lastVisionFaceBox = nil`、`lastVisionFaceBoxAt = nil`、`isFaceCurrentlyTracked = false`。

#### 5.4 `MMConversation` 引擎升级（T048 / 2A + 3A / 4A / 1A / 3A）

- **`ConversationEngine.swift` 诊断扩展**：
  - 新增 `public enum OnDeviceListeningMode: String, Sendable, Equatable`：`inactive`、`playbackStopPhrase`、`lookingCommandCheck`、`mutedWakeWord`。
  - `ConversationDiagnosticsSnapshot` 追加 5 个带默认值字段：
    - `public var gazeDecision: GazeGateDecision = .normal`
    - `public var onDeviceListeningMode: OnDeviceListeningMode = .inactive`
    - `public var lastMatchedMutePhrase: String? = nil`
    - `public var lastMatchedWakeWord: String? = nil`
    - `public var isWakeTurnReplaying: Bool = false`
- **`RealtimeTextConversationEngineConfig` 扩展**：
  - 新增带默认值的 `public var voiceCommandParams: VoiceCommandParams = VoiceCommandParams()`。
- **`EngineActor` 核心状态设计**（`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`）：
  1. **统一 5 态端侧识别窗口**：
     ```swift
     private enum OnDeviceVoiceWindowMode: Equatable {
         case inactive
         case playback1b(turnID: UUID)          // 1A 推荐态：未注视播放期，词表 = stopPhrases ∪ mutePhrases，仅停播不静音
         case postBargeIn1a(turnID: UUID)       // 注视 1a 打断后 Listening：close 优先判 mute → 再判 pureStop → 否则 commit
         case listeningMuteCheck(turnID: UUID)  // 4A：注视常态 Listening：close 判 mute → 否则 commit
         case mutedWake                         // 2A+3A：静音+注视，词表 = wakePhrases，contextualStrings = ["小瓜"]
     }
     ```
     - 将原有 `bargeIn1aListeningTurnID` 泛化为 `commandCheckListeningTurnID: UUID?`（区分模式靠 `voiceWindowMode` 为 `.postBargeIn1a` 还是 `.listeningMuteCheck`），**完整保留 US4 阻断回归 #2a/#2b 的过期转写隔离与中途掉 `.idle` 仍继续说话失效守卫**！
  2. **4A 注视期静音语音指令拦截流程**：
     - **常态 Listening（空闲/Attending 开口且注视）**：
       - `voiceGate.process` 返回 `.open(preRoll:)` → 先 `beginUserSpeechLocally(...)` 并 `sendIfAllowed(preRoll)`（不阻塞云端流式发送）→ 若 `gazeTracker.isEffectivelyLooking(at: now, graceDuration: config.bargeInParams.gazeGraceDuration)` 为 `true` 且 `stopPhraseRecognizer != nil`，启动 `.listeningMuteCheck(turnID:)` 窗口（phrases = `config.voiceCommandParams.mutePhrases`，contextualStrings = `config.voiceCommandParams.wakeContextualStrings + config.voiceCommandParams.mutePhrases`）并补喂 `preRoll`。
       - `.forward` 期间同步 `append(chunk)` 至端侧识别器；若识别器中途退回 `.idle` 且当前帧 `isSpeechMeasurement == true`，置 `commandCheckListeningTurnID = nil` 放弃拦截资格。
       - `.close` 时调用 `interceptVoiceCommandOnGateCloseIfNeeded() async -> Bool`：
         1. 若 `mode == .postBargeIn1a` 或 `mode == .listeningMuteCheck` 且 `commandCheckListeningTurnID == activeTurnID`：读取 `transcript = await stopPhraseRecognizer?.lastTranscript` 并 `await stopStopPhraseWindow()`。
         2. **优先判静音指令（4A）**：若 `MuteCommandMatcher.isMuteCommandOnly(transcript, phrases: config.voiceCommandParams.mutePhrases, wakePrefixes: config.voiceCommandParams.wakePhrases)` 为 `true`：
            - 记录 `lastMatchedMutePhrase` 与 `lastStopPhraseTranscript`；
            - 置 `suppressVoiceGateUntil = nil`；
            - **严禁调用 `finishUserTurn()`**！先调用 `await session?.clearInputBuffer()`（递增/递减 `inputDiscardDepth` 包裹），再执行进入 `.muted` 全流程（`isMuted = true`、`voiceGate.reset()`、`updateGateState(.muted)`、`await closeSessionForPausedOrMuted()`）。
            - 返回 `true`（跳过 `endUserSpeechLocally()` 与 `finishUserTurnIfConnected()`）。
         3. **次判 US4 纯停播词（仅 `mode == .postBargeIn1a`）**：若 `StopPhraseMatcher.isStopPhraseOnly(transcript, phrases: config.bargeInParams.stopPhrases)` 为 `true`：保持 US4 原拦截逻辑（`clearInputBuffer()`、不静音、发 `.assistantSpeechInterrupted(.stopPhrase)`），返回 `true`。
         4. 否则返回 `false`，正常执行 `endUserSpeechLocally()` + `await finishUserTurnIfConnected()`。
     - **播放期注视说静音词（4A）**：注视期间说话先由 1a 声学打断在 `< 300 ms` 停播并进入 `.postBargeIn1a` Listening，随后 `voiceGate.close` 命中上述步骤 2 直接进入 `.muted` 且不提交云端。
     - **未注视播放期（1A 推荐态 1b）**：`startStopPhraseWindow(forTurnID:)` 传入合并词表 `combined1bPhrases = deduplicated(config.bargeInParams.stopPhrases + config.voiceCommandParams.mutePhrases)`；`recognizer.matches` 在 `.playback1b` 模式下触发 `executeBargeIn1b(match:)`，仅停播旧轮并启用 `0.8 s` 尾音抑制，**绝不进入 `.muted`**。
  3. **2A + 3A 静音期“小瓜”唤醒 + 连说不丢话（`PendingWakeTurn`）**：
     - **纯内存预缓冲**：`private var mutedWakeBuffer: PreRollBuffer`（容量 `config.voiceCommandParams.wakePreBufferDuration`，默认 `3.0 s`）。
     - **`processInputChunk` 静音分支**（位于原第 663 行 `guard !isMuted, gazeDecision != .paused` 处拆分）：
       - 若 `isMuted`：
         - 严格 PV-1/PV-2：`session` 必为 `nil`，绝不调用 `send`。
         - 判定唤醒监听许可：`let wakeAllowed = !isInterruptedBySystem && gazeDecision != .paused && gazeTracker.isEffectivelyLooking(at: now, graceDuration: config.bargeInParams.gazeGraceDuration)`（3A 推荐态：`rawIsLooking == nil` 时 `isEffectivelyLooking == true` 兜底）。
         - 若 `wakeAllowed` 且 `stopPhraseRecognizer != nil`：
           - `mutedWakeBuffer.append(chunk)`；
           - 若 `!isStopPhraseListening && !isStopPhraseWindowStarting` 且 `cachedStopPhraseStatus != .permissionDenied` 且 `!isUnavailable(cachedStopPhraseStatus)`：调用 `didStart = await startMutedWakeWindow()`；
           - 重新核验 `isStarted && !isStopping && isMuted && gazeDecision != .paused && !isInterruptedBySystem && isStopPhraseListening && voiceWindowMode == .mutedWake`；
           - 若 `didStart`：只读补喂 `mutedWakeBuffer` 末尾 `config.voiceGateParams.preRollDuration`（默认 `0.40 s`）防冷启动吞首字；否则 `await recognizer.append(chunk)`；同步刷新 `lastStopPhraseTranscript` / `cachedStopPhraseStatus`。
         - 否则（未注视 / `.paused` / 系统中断）：`mutedWakeBuffer.clear()`，若窗口开着则 `await stopStopPhraseWindow()`。
         - 始终 `emitCurrentDiagnostics()` 并 `return`。
       - 若 `gazeDecision == .paused`（非 muted）：`mutedWakeBuffer.clear()`，若窗口开着则 `await stopStopPhraseWindow()`，`emitCurrentDiagnostics()` 并 `return`。
     - **离开注视即时停止静音唤醒**：在 `setUserLookingAtScreen(_:)` 中，若 `isMuted && (isStopPhraseListening || isStopPhraseWindowStarting)` 且 `!gazeTracker.isEffectivelyLooking(...)`，立即清空 `mutedWakeBuffer` 并 `await stopStopPhraseWindow()`。
     - **命中“小瓜”立即解除静音并并发建连（`executeWakeWordUnmute(match:)`）**：
       - 由 `stopPhraseMatchTask` 收到 `recognizer.matches` 后，按当前 `voiceWindowMode` 分流：`.playback1b` → `executeBargeIn1b(match:)`；`.mutedWake` → `executeWakeWordUnmute(match:)`；其余模式忽略。
       - **同步临界段（任何 `await` 之前完成，杜绝挂起丢帧）**：
         1. Guard：`isStarted && !isStopping && isMuted && gazeDecision != .paused && !isInterruptedBySystem && isStopPhraseListening && voiceWindowMode == .mutedWake` 且 `gazeTracker.isEffectivelyLooking(...)`。
         2. 提取前缀：`let prefix = Self.extractWakeUtterancePrefix(from: mutedWakeBuffer.snapshot(), voiceGateParams: config.voiceGateParams)`：
            - 从早到晚查找首个 `dbfs >= max(voiceGateParams.baseThresholdDB - 6.0, -56.0)` 且满足 ZCR 的块索引 `onsetIdx`，向左回溯保留 `voiceGateParams.preRollDuration`（`0.40 s`）起至队尾；若全缓冲均偏轻未达阈值，保底取队尾 `1.5 s`（保证“小瓜”永不为空）。
         3. `mutedWakeBuffer.clear()`；`lastMatchedWakeWord = match.matchedPhrase`；`lastStopPhraseTranscript = match.transcript`。
         4. `isMuted = false`；`voiceGate.forceOpen()`。
         5. `let result = turnCoordinator.beginUserSpeech()`；`createTurnArtifacts(turnID: result.turnID, startedAt: now)`。
         6. 创建 `pendingWakeTurn = PendingWakeTurn(turnID: result.turnID, bufferedChunks: prefix, bufferedDuration: sumDuration(prefix), hasUserSpeechEnded: false, userStoppedAt: nil)`。
         7. `updateGateState(resolvedClosedGateState())`（从 `.muted` 退出为 `.closed`，满足 PV-1：尚未连上云端不置 `.open`）。
         8. `emit(.userSpeechStarted)`（状态机立刻退出静音姿态并进入 Listening）。
         9. `scheduleReconnectLoop(reasonError: nil, closeExistingSession: false, immediateFirstAttempt: true, preservePendingWakeTurn: true)`（同步派生并发建连任务，0 ms 首试）。
       - **异步收尾**：`await stopStopPhraseWindow()`、`emitCurrentDiagnostics()`。
     - **建连完成前继续录制连说（`processInputChunk` 的 `pendingWakeTurn != nil` 分支）**：
       - 置于 `guard !isReconnecting, connectionState == .connected, session != nil` 之前：
       - 若 `var wake = pendingWakeTurn`（且 `turnCoordinator.activeTurnID == wake.turnID`）：
         - 若 `!wake.hasUserSpeechEnded`：
           - 执行 `let decision = voiceGate.process(chunk, threshold: currentThreshold())`；
           - `.forward`：将 `chunk` 追加至 `wake.bufferedChunks` 并累加 `wake.bufferedDuration`；若 `wake.bufferedDuration >= config.voiceCommandParams.maxWakeReplayDuration` 则强制按 `.close` 收尾；写回 `pendingWakeTurn = wake`；
           - `.close`：`wake.hasUserSpeechEnded = true`、`wake.userStoppedAt = now`、`pendingWakeTurn = wake`；立即调用 `endUserSpeechLocally()`（用户说完立即切入 Thinking，不拖慢 `M_feedback`）。
         - `emitCurrentDiagnostics()` 并 `return`（PV-1：未连上绝不 `send`）。
       - 若 `isFlushingWakeTurn == true`（正在向刚连上的 session 异步补发 `bufferedChunks`）：
         - 同样按 `voiceGate.process`：`.forward` 追加到 `pendingWakeTurnTail`；`.close` 置 `pendingWakeTurnClosedDuringFlush = true` 并调用 `endUserSpeechLocally()`；严禁绕过排空循环直接 `send`！
     - **建连成功后严格 FIFO 补发与提交（`flushPendingWakeTurnIfNeeded(expectedGeneration:)`）**：
       - 在 `performReconnectLoop` 成功建立 `newSession`、置 `connectionState = .connected`、启动 `outputLoop` 后立即调用：
       - 取出 `wake = pendingWakeTurn`，清 `pendingWakeTurn = nil`，置 `isFlushingWakeTurn = true`，`updateGateState(.open(threshold: currentThreshold()))`（满足 PV-1：全部 `send` 均在 `.open` 下执行！）。
       - 循环排空 `queue`（初始为 `wake.bufferedChunks`）及循环期间新进来的 `pendingWakeTurnTail`；每次 `await sendIfAllowed(chunk)` 前校验 `isStarted && !isStopping && !isMuted && gazeDecision != .paused && !isInterruptedBySystem && connectionState == .connected && sessionGeneration == expectedGeneration && turnCoordinator.activeTurnID == wake.turnID`，任一失败立刻中止并清空尾队列。
       - 排空完毕置 `isFlushingWakeTurn = false`：
         - 若 `closed == true`（用户在建连或补发期间已说完，覆盖 **3A 只说“小瓜”** 与 **2A 慢连**）：`updateGateState(resolvedClosedGateState())` → `endUserSpeechLocally()`（幂等）→ `await finishUserTurnIfConnected()`！
         - 若 `closed == false`（用户仍在继续说长句，覆盖 **2A 快连**）：保持 `.open(threshold: currentThreshold())` 与 `voiceGate` 打开态，后续帧无缝走常规 `.forward` → `.close` → `finishUserTurnIfConnected()`！
     - **重连失败 / 中途重静音 / 暂停 / 停机清理**：
       - 新增 helper `clearPendingWakeTurnState()`：清空 `pendingWakeTurn = nil`、`isFlushingWakeTurn = false`、`pendingWakeTurnTail.removeAll()`、`pendingWakeTurnClosedDuringFlush = false`、`mutedWakeBuffer.clear()`。
       - 在 `closeSessionForPausedOrMuted()`、`stop()`、`handleAudioSessionEvent(.interruptionBegan)`、`performReconnectLoop` 失败终态调用 `clearPendingWakeTurnState()`，并在失败终态调用 `voiceGate.reset()` + `await cleanupTurnAfterConnectionLoss()`，确保零泄漏、零卡死 Listening/Thinking、零违规上传。
  4. **`closeSessionForPausedOrMuted` 与 `performReconnectLoop` 竞态根修**：
     - 新增 `private var reconnectGeneration: UInt64 = 0`。
     - `closeSessionForPausedOrMuted()`：递增 `reconnectGeneration &+= 1`，`reconnectTask?.cancel()`，`reconnectTask = nil`，`isReconnecting = false`，`clearPendingWakeTurnState()`，取消 `outputTask`，递增 `sessionGeneration &+= 1`，`await cleanupTurnAfterConnectionLoss()`，若 `session != nil` 则 `await session?.close(); session = nil`，**且只要 `connectionState != .lost` 就置 `connectionState = .lost` 并 `emit(.connectionStateChanged(.lost))`**。
     - `resumeSessionIfNeeded(immediateFirstAttempt: Bool = true)`：从 `.paused`/`.muted` 主动恢复时默认 `immediateFirstAttempt = true`（立即发 `.connecting` 并 0 ms 建连，失败后才走 `reconnectDelays` 退避重试）；意外断线 `handleOutputStreamFailure` 保持 `immediateFirstAttempt = false`（完全不改动既有断线重连测试）。
     - `performReconnectLoop` 携带 `myReconnectGen`：入口与每个 `await` 后检查 `guard reconnectGeneration == myReconnectGen`，`defer` 仅当 `reconnectGeneration == myReconnectGen` 时清 `isReconnecting = false`。

#### 5.5 `MMEmotion` 与 `MMAvatar` 持续静音姿态「嘟嘴 + 猫耳耷拉」（T051 / 需求 5 / 2A）

- **`AvatarPose` 扩展**（`Packages/MiniMateKit/Sources/MMEmotion/AvatarPose.swift`）：
  ```swift
  public struct AvatarPose: Sendable, Equatable {
      public let expressionWeights: [String: Float]
      public let headRotation: SIMD3<Float>
      public let eyeTarget: SIMD2<Float>
      public let action: ActionCommand?
      /// 猫耳耷拉权重（0 = 正常竖起，1 = 静音持续耷拉）。
      public let earDroop: Float

      public init(
          expressionWeights: [String: Float] = [:],
          headRotation: SIMD3<Float> = .zero,
          eyeTarget: SIMD2<Float> = .zero,
          action: ActionCommand? = nil,
          earDroop: Float = 0
      )
  }
  ```
- **`RuleBasedEmotionStateMachine` 契约**（`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`）：
  - 新增只读属性 `public var isMuted: Bool { isMutedPostureActive }`。
  - 新增私有状态：
    - `private var isMutedPostureActive: Bool = false`
    - `private var muteTransitionStart: TimeInterval?`
    - `private var muteTransitionFromFactor: Float = 0`
    - `private static let muteBlendInDuration: TimeInterval = 0.25`
    - `private static let muteBlendOutDuration: TimeInterval = 0.30`
  - **平滑包络 `muteFactor(at evalTime: TimeInterval) -> Float`**：
    - `isMutedPostureActive == true`：从 `muteTransitionFromFactor` 在 `0.25 s` 内平滑插值到 `1.0` 并持续保持 `1.0`。
    - `isMutedPostureActive == false`：从 `muteTransitionFromFactor` 在 `0.30 s` 内平滑插值到 `0.0` 并保持 `0.0`。
    - 每次切换 `setMutedPosture(_ active: Bool, at now: TimeInterval)` 先记录当前值作为新起点 `muteTransitionFromFactor = muteFactor(at: now)`，确保中途反复切静音零跳变。
  - **`handle(_ event: ConversationEvent)` 的 `.gateStateChanged(let gateState)` 分支**：
    - `case .muted`:
      - 调用 `setMutedPosture(true, at: now)`；
      - 清空 `scheduled`、`cooldownBoost`、`speakingOverlay`、`poutOverlay`、`activeAudioLevel`、`activeReactionKey`；
      - 若当前不在 `isCueActive` 且 `currentState.kind` 为 `.listening`/`.thinking`/`.speaking` 或非 cue `.reacting`：平滑退回 `hasFacePresent(at: now) ? .attending : .idle`，并将 `pendingAction = .stop`（中断正在播放的骨骼动画如 `thinking`/`wave` 让猫耳立刻耷拉）。
    - `case .paused`:
      - 调用 `setMutedPosture(false, at: now)`；
      - 若 `!isCueActive`：清空 `cooldownBoost`、`speakingOverlay`、`poutOverlay`、`activeAudioLevel`、`activeReactionKey`、`fadingLayers`，若 `currentState.kind != .idle` 则调用 `enterIdleQuietly(at: now)`（符合 T051：`paused → Idle`）。
    - `case .closed, .open`:
      - 调用 `setMutedPosture(false, at: now)`（退出静音时平滑恢复嘟嘴与猫耳；不改变 `currentState.kind`）。
  - **静音期行为隔离（2A 推荐态）**：
    - 在 `handleExpressionTrigger`、`handleGestureTrigger`、`evaluateRapidApproach`、Idle `lookAround` 调度、`enterAttending` 的 `pendingNoticeOnAttend` 动作处：若 `isMutedPostureActive == true`，直接跳过不触发新反应与骨骼动作（保持视线跟随、呼吸与眨眼自然运转）。
    - 在 `handleGestureTrigger` 顶部：若 `gesture.kind == .shush` 直接 `return`（`.shush` 仅经 `ConversationEngine.setMuted(true)` → `.gateStateChanged(.muted)` 驱动持续静音姿态，不进 1.5 s `.reacting`）。
    - `resetToIdle(at:)` 重置 `isMutedPostureActive = false`、`muteTransitionStart = nil`、`muteTransitionFromFactor = 0`。
  - **`pose(at time:)` 合成**：
    - Step 3.5：计算 `transientPout = ...`（US4 打断嘟嘴）与 `muted = muteFactor(at: evalTime)`，取 `combinedPout = max(transientPout, muted)`；用 `combinedPout` 衰减 `poutConflictingMouthKeys` 并叠加 `internalPresets[.pout].weights`。
    - Step 5（眨眼/呼吸）与 Step 6（注视头转/`eyeLook*`）顺序不变，确保静音期自然眨眼、呼吸、看向用户。
    - 返回 `AvatarPose(expressionWeights: weights, headRotation: headRotation, eyeTarget: eyeTarget, action: cmd, earDroop: Self.clamp(muted, 0, 1))`（注意：US4 打断临时嘟嘴不触发猫耳耷拉，`earDroop` 仅由 `muted` 驱动）。
- **`RealityKitAvatarRenderer` 契约**（`Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`）：
  - 新增纯逻辑静态方法（macOS 单测可直接校验）：
    ```swift
    public static let catEarDroopPitchRadians: Float = 0.15
    public static let catEarDroopSideRadians: Float = 0.72

    public static func isLeftCatEarJointName(_ name: String) -> Bool {
        name == "J_Opt_L_CatEar" || name.hasSuffix("_L_CatEar") || name.hasSuffix(".L_CatEar")
    }

    public static func isRightCatEarJointName(_ name: String) -> Bool {
        name == "J_Opt_R_CatEar" || name.hasSuffix("_R_CatEar") || name.hasSuffix(".R_CatEar")
    }

    /// 计算 Head 局部坐标系下的猫耳耷拉旋转四元数（经 Blender 5.3 + USDZ 实测校验）。
    public static func catEarDeltaRotation(isLeft: Bool, droop: Float) -> simd_quatf {
        let clamped = droop.isFinite ? min(max(droop, 0), 1) : 0
        guard clamped > 0 else { return simd_quatf(ix: 0, iy: 0, iz: 0, r: 1) }
        let pitch = catEarDroopPitchRadians * clamped
        let side = (isLeft ? -catEarDroopSideRadians : catEarDroopSideRadians) * clamped
        return simd_quatf(angle: side, axis: [0, 0, 1])
            * simd_quatf(angle: pitch, axis: [1, 0, 0])
    }
    ```
  - `findHeadJoint(in:)` 同步查找并缓存 `leftCatEarJointIndex` / `rightCatEarJointIndex`。
  - `apply(_ pose: AvatarPose)` 改为调用 `applyJointTransforms(headRotation: pose.headRotation, earDroop: pose.earDroop)`：
    - 严守 `guard playback == nil else { return }`；
    - 分别指数平滑 `smoothedHeadRotation` 与 `smoothedEarDroop`（系数 `0.35`，阈值 `1e-4`）；
    - 当 `headChanged || earChanged` 时，从 `var transforms = skeletonRestPoses` 出发：
      - 若 `!debugDisableHeadPose` 且 `smoothedHeadRotation != .zero`：写入 Neck (`0.35`) 与 Head (`0.65`)（与现有一致）；
      - 若 `smoothedEarDroop > 1e-4`：对 `leftCatEarJointIndex` / `rightCatEarJointIndex` 左乘 `Self.catEarDeltaRotation(isLeft:droop:) * skeletonRestPoses[idx].rotation`；
      - 一次性写入 `modelEntity.jointTransforms = transforms`。
  - `updatePlayback()` / `stopAction()` 复位骨架时置 `lastWrittenEarDroop = -1`，使下一帧无缝恢复当前 `earDroop`；`reset()` 清空猫耳关节索引与平滑状态。

#### 5.6 Blender Route 1 3D 资产升级与 `shyCover` 修复（需求 5 & 6）

- **`Assets/avatar/auto-build/scripts/glb_ab_common.py`**：
  1. 顶部导入 `from mathutils import Quaternion, Vector`；文档注释更新为 `30-bone chibi armature`。
  2. `BONE_SPECS` 在 `J_Adj_R_FaceEye` 之后新增两根猫耳骨骼：
     ```python
     # Cat ear bones (deform; child of Head for sustained mute ear-droop)
     ("J_Opt_L_CatEar", "J_Bip_C_Head", (0.145, -0.012, 0.945), (0.195, -0.012, 1.035), True),
     ("J_Opt_R_CatEar", "J_Bip_C_Head", (-0.145, -0.012, 0.945), (-0.195, -0.012, 1.035), True),
     ```
  3. `assign_glb_skin_weights` 在 Step 5.5（右手手指分区）之后、Step 6（Top-4 截断）之前新增 **Step 5.6 猫耳耳廓权重分区**：
     ```python
     # 5.6 Cat-ear weight partition strictly outside headband ellipsoid (zero headband distortion)
     if all(b in bone_idx for b in ("J_Bip_C_Head", "J_Opt_L_CatEar", "J_Opt_R_CatEar")):
         head_i = bone_idx["J_Bip_C_Head"]
         l_ear_i = bone_idx["J_Opt_L_CatEar"]
         r_ear_i = bone_idx["J_Opt_R_CatEar"]
         ellip = np.sqrt(
             ((x - 0.0) / 0.198) ** 2
             + ((y - 0.005) / 0.195) ** 2
             + ((z - 0.815) / 0.205) ** 2
         )
         t_ellip = _smoothstep((ellip - 1.00) / 0.10)
         t_side = _smoothstep((np.abs(x) - 0.100) / 0.020)
         t_z = _smoothstep((z - 0.915) / 0.025)
         t_y = 1.0 - _smoothstep((np.abs(y - 0.010) - 0.048) / 0.020)
         w_ear = t_ellip * t_side * t_z * t_y

         for ear_bi, side_mask in ((l_ear_i, x > 0.0), (r_ear_i, x < 0.0)):
             em = side_mask & (W[:, head_i] > 1e-6) & (w_ear > 1e-4)
             if np.any(em):
                 base_h = W[em, head_i].copy()
                 we = w_ear[em]
                 W[em, head_i] = base_h * (1.0 - we)
                 W[em, ear_bi] = base_h * we
     ```
  4. `make_glb_actions` 中 `key()` 增加 `local_y_roll: float = 0.0`（右乘 `Quaternion((0.0, 1.0, 0.0), local_y_roll)`），并替换 `write_shy()`（帧数保持 `42` 帧，`minimate.actions.json` 总帧数仍为 `388`）：
     ```python
     def write_shy() -> None:
         for f, k in ((1, 0.0), (13, 1.0), (29, 1.0), (42, 0.0)):
             key(r_sh, f, (-0.15 * k, 0.28 * k, 0.40 * k))
             key(r_ua, f, (-1.15 * k, 0.35 * k, 0.15 * k))
             key(r_la, f, (-0.82 * k, 0.15 * k, 0.72 * k), local_y_roll=0.55 * k)
             key(r_ha, f, (-0.10 * k, 0.12 * k, 0.10 * k), local_y_roll=0.90 * k)
             key(neck, f, (0.04 * k, 0.0, 0.0))
             key(head, f, (0.08 * k, -0.05 * k, 0.03 * k))
     ```
- **`Assets/avatar/auto-build/scripts/validate_glb_ab.py`**：
  - Blend 校验新增项：**猫耳骨骼与发箍零泄漏**——确认 `J_Opt_L_CatEar`、`J_Opt_R_CatEar` 存在于 `Armature` 且父骨为 `J_Bip_C_Head`；`Body` 左右猫耳顶点组各有 `>= 100` 个非零权重顶点；所有发箍内椭球顶点（`ellip <= 0.99`）猫耳权重最大值为 `0.0000`；
  - USDZ 校验新增项：**USDZ 猫耳骨骼层次完整**——确认 `Skeleton.joints` 含 `.../J_Bip_C_Head/J_Opt_L_CatEar` 与 `.../J_Bip_C_Head/J_Opt_R_CatEar`。

#### 5.7 App 接线与调试面板（T050 / 1B / 5A）

- **`App/MiniMate/Screens/AvatarScreen.swift`**：
  - `AvatarScene` 新增属性：
    - `private(set) var currentGazeDecision: GazeGateDecision = .normal`
    - `private(set) var isPreviewingMutePosture: Bool = false`
    - `@ObservationIgnored private var gazeGatePolicy = GazeGatePolicy()`
    - `@ObservationIgnored private var lastForwardedGazeDecision: GazeGateDecision?`
  - `handleIncomingFeatures(_ features:)`：
    - 每帧更新 `gazeGatePolicy.update(isFaceTracked: features.isFaceTracked, isLookingAtScreen: features.isLookingAtScreen, at: features.timestamp)`，变化时同步 `currentGazeDecision` 并转发 `conversationEngine?.setGazeDecision(decision)`。
    - 若 `features.gesture?.kind == .shush`：调用 `conversationEngine?.setMuted(true)`（仅进入静音，永不解除静音）。
  - `startConversation()` 启动成功后：转发当前 `currentGazeDecision`（感知未运行时重置为 `.normal` 并转发）。
  - `stopPerception()` / `handleBackground()`：调用 `gazeGatePolicy.reset()`、`currentGazeDecision = .normal`、`lastForwardedGazeDecision = nil`；`stopPerception()` 时若 `conversationEngine != nil` 转发 `.normal` 防无感知卡死 `.paused`。
  - 新增方法：
    - `func setConversationMuted(_ muted: Bool)`：调用 `conversationEngine?.setMuted(muted)`。
    - `func setPreviewingMutePosture(_ enabled: Bool)`：预览静音态时 `applyPoutPresetToDebugWeights()` + `isPreviewingMutePosture = true`；关闭时 `resetWeights()` + `isPreviewingMutePosture = false`（并在 `applyPresetToDebugWeights` / `resetWeights` 中将 `isPreviewingMutePosture = false`）。
  - `tick()` 第 1493 行构造 `AvatarPose` 必须透传 `earDroop: freezeIdle ? 0 : max(latestPose.earDroop, isPreviewingMutePosture ? 1.0 : 0.0)`。
  - `conversationCapsuleText` / `conversationCapsuleColor`（第 1731–1763 行）：优先判断 `gateState == .muted`（`"已静音"` / `.purple`）与 `gateState == .paused`（`"已暂停"` / `.gray`），再判断 `connectionState`。
- **`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`**：
  - 在 `闸门与回声调参（V3 / V8）` 区块新增 `raisedBoostDB` 滑杆（`"不看屏幕提升 raisedBoostDB"`，范围 `3.0...18.0`，格式 `"+%.1f dB"`）。
  - 新增 `Section("视线软闸门与静音（US5 / SC-007）")`：
    - `LabeledContent("视线软闸门决策", value: gazeDecisionLabel(scene.currentGazeDecision))`
    - `LabeledContent("端侧监听模式", value: listeningModeLabel(scene.conversationDiagnostics.onDeviceListeningMode))`
    - `LabeledContent("最近命中静音词", value: scene.conversationDiagnostics.lastMatchedMutePhrase ?? "—")`
    - `LabeledContent("最近命中唤醒词", value: scene.conversationDiagnostics.lastMatchedWakeWord ?? "—")`
    - `LabeledContent("唤醒连说补发", value: scene.conversationDiagnostics.isWakeTurnReplaying ? "补发中" : "空闲")`
    - `Toggle("静音（调试开关）", isOn: Binding(get: { scene.conversationDiagnostics.gateState == .muted }, set: { scene.setConversationMuted($0) }))`（`.disabled(!scene.isConversationRunning)`）。
- **`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`**：
  - 第 251–252 行更新为 `"累计触发 (挥手/比心/点赞/嘘)"` 并展示 `scene.gestureEventCounts[.shush, default: 0]`。
  - 第 693–705 行在 `"预览嘟嘴"` 旁增加 `Button(scene.isPreviewingMutePosture ? "退出静音预览" : "预览静音姿态")` 调用 `scene.setPreviewingMutePosture(!scene.isPreviewingMutePosture)`。

---

### 6. 原子化施工步骤（自底向上，严格 Test-First）

- **Step 1：T047 + T049 `GazeGatePolicy` 与 4A / 2A+3A 语音指令匹配器（纯逻辑 Test-First）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMAudioTests/GazeGatePolicyTests.swift`（新增）、`Packages/MiniMateKit/Tests/MMAudioTests/VoiceCommandMatchersTests.swift`（新增）、`Packages/MiniMateKit/Tests/MMAudioTests/BargeInDetectorTests.swift`、`Packages/MiniMateKit/Sources/MMAudio/GazeGatePolicy.swift`（新增）、`Packages/MiniMateKit/Sources/MMAudio/VoiceCommandMatchers.swift`（新增）、`Packages/MiniMateKit/Sources/MMAudio/StopPhraseRecognizer.swift`
  - 改动要点：先写失败测试（GazeGatePolicy 四规则边界 + 4A 词表分流 + 静音指令与“小瓜”唤醒词匹配），再实现 `GazeGatePolicy`、`MuteCommandMatcher`、`WakeWordMatcher`、`VoiceCommandParams` 及 `StopPhraseRecognizer` 兼容扩展，使全部测试转绿。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MMAudioTests"
    ```

- **Step 2：“嘘”手势纯逻辑分类器与 ARKit 同帧人脸框接入（Test-First）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift`、`Packages/MiniMateKit/Sources/MMPerception/PerceptionFeatures.swift`、`Packages/MiniMateKit/Sources/MMPerception/HandGestureClassifier.swift`、`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`
  - 改动要点：先补充 `.shush` 全部正例/边界/反例/5 Hz 热降级测试，再实现 `GestureKind.shush`、`NormalizedFaceBox`、`matchShush`（食指竖直+余指弯曲+嘴部 ROI）以及 `ARKitPerceptionSource` 并行 `VNDetectFaceRectanglesRequest` + 1.5 s 遮挡缓存。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MMPerceptionTests"
    cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 3：T051 `MMEmotion` 持续静音姿态与 `MMAvatar` 猫耳耷拉骨骼驱动（Test-First）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMEmotionTests/ConversationTransitionTests.swift`、`Packages/MiniMateKit/Sources/MMEmotion/AvatarPose.swift`、`Packages/MiniMateKit/Sources/MMEmotion/RuleBasedEmotionStateMachine.swift`、`Packages/MiniMateKit/Sources/MMAvatar/RealityKitAvatarRenderer.swift`
  - 改动要点：先更新占位测试并新增 T051 静音持续嘟嘴+猫耳耷拉、`paused → Idle`、`.shush` 忽略及 `catEarDeltaRotation` 四元数精确单测；再实现 `AvatarPose.earDroop`、`RuleBasedEmotionStateMachine` 静音包络与抑制逻辑、`RealityKitAvatarRenderer` 猫耳关节 Head-frame 四元数合成。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MMEmotionTests"
    ```

- **Step 4：Blender Route 1 资产升级（猫耳骨骼 + `shyCover` 修复）与 USDZ 导出校验同步**
  - 改动文件：`Assets/avatar/auto-build/scripts/glb_ab_common.py`、`Assets/avatar/auto-build/scripts/validate_glb_ab.py`、`Assets/avatar/auto-build/out/minimate_glb_route1.{usdz,actions.json}`、`App/MiniMate/Resources/Avatar/minimate.{usdz,actions.json}`、`Assets/avatar/auto-build/reports/validation-glb-ab.md`
  - 改动要点：按 §5.6 修改 30 骨与 Step 5.6 猫耳耳廓蒙皮、`key(local_y_roll=)` 与 `write_shy()`；补充 `validate_glb_ab.py` 猫耳门禁；执行自测、构建、导出、校验并将产物原子拷贝同步至 `App/MiniMate/Resources/Avatar/`。
  - 最小验证命令：
    ```bash
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/glb_ab_common.py -- --self-test
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route1.py
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/export_glb_ab.py -- --route route1
    blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_glb_ab.py -- --route route1
    cp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
    cp Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json
    cmp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz && cmp Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json
    ```

- **Step 5：T048 + 4A + 2A/3A `RealtimeTextConversationEngine` 核心升级（Test-First）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMConversationTests/RealtimeTextEngineTests.swift`、`Packages/MiniMateKit/Sources/MMConversation/ConversationEngine.swift`、`Packages/MiniMateKit/Sources/MMConversation/RealtimeTextConversationEngine.swift`
  - 改动要点：先补充 T048（PV-2 静音/暂停断会话与恢复重建）、4A（注视播放期与空闲聆听期说静音词进 `.muted` 且 0 commit、1b 不静音）、2A/3A（静音+注视“小瓜”连说快连/慢连 FIFO 零丢话补发、只说“小瓜”发云端、未注视静音不监听、建连中重静音/paused/断网 0 上传清理）并按 §7.1 演进既有 US4 计数断言；再实现 `OnDeviceVoiceWindowMode`、`PendingWakeTurn` FIFO 排空与 `reconnectGeneration` 根修。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox --filter "MMConversationTests"
    ```

- **Step 6：T050 App 接线与调试面板（`AvatarScreen` / `ConversationDebugPanel` / `AvatarDebugPanel`）**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/ConversationDebugPanel.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：按 §5.7 接入 `GazeGatePolicy`、`.shush` 单向静音、`tick()` 透传 `earDroop`、胶囊 `.muted`/`.paused` 修复、调试面板视线软闸门/静音开关/`raisedBoostDB` 滑杆与静音姿态预览。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 7：全量门禁回归校验**
  - 跑通 §7.2 全部命令（全量 `swift test`、iOS 条件编译、App 模拟器编译、Blender 校验、静态密钥扫描），确认零失败后进入 `task-review-loop` 独立复审。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMAudioTests/GazeGatePolicyTests.swift` | 正例 | 四条规则完整状态流转 | 注视 → `.normal`；有人脸不看 `2.99 s` 仍 `.normal`、`3.00 s` 精确切 `.raised`；看回屏幕 1 帧立即回 `.normal`；无人脸 `29.99 s` 仍 `.raised`、`30.00 s` 精确切 `.paused`；`paused` 后出现人脸但不看屏幕 5 s 仍 `.paused`；看屏幕 `0.19 s` 仍 `.paused`、`0.20 s` 精确恢复 `.normal` |
| `MMAudioTests/GazeGatePolicyTests.swift` | 边界 | 直接丢脸防电视误触 & 计时复位 | `.normal` 直接 `!isFaceTracked` 满 `3.0 s` 切 `.raised`、满 `30.0 s` 切 `.paused`；无人脸 `20 s` 时闪现有人脸（不看屏幕）重置无人脸计时器，再丢脸须重新满 `30 s` 才 `.paused` |
| `MMAudioTests/GazeGatePolicyTests.swift` | 异常反例 | 非法时间、倒退时间与非法参数 | `timestamp = .nan / .infinity` 或倒退时间不改变 `decision`；负参数夹紧为 `0`；`isFaceTracked == false && isLookingAtScreen == true` 视为未注视 |
| `MMAudioTests/VoiceCommandMatchersTests.swift` | 正例/边界/反例 | 4A 静音词 vs 纯停播词分流与 2A/3A 唤醒词 | `MuteCommandMatcher.isMuteCommandOnly` 对 `"静音"`、`"小瓜，静音吧"`、`"安静，安静。"`、`"小瓜安静点啦"`、`"别说话了"`、`"你闭嘴"`、`"静音吧小瓜"` 全为 `true`；对 `"停一下"`、`"别说了"`、`"好了好了"`、`"小瓜"`、`"安静一下，我问你个事"`、`"静音模式怎么开"`、`"嗯嗯"`、`""` 全为 `false`；`WakeWordMatcher.match` 命中 `"小瓜"`、`"小瓜，给我讲个笑话"`、`"小乖帮我看看"`，对 `"西瓜"`/`"你好"`/`""` 返回 `nil` |
| `MMAudioTests/BargeInDetectorTests.swift` | 演进兼容 | 4A 词表分流更新 | 更新原 245/372 行：`StopPhraseMatcher.defaultStopPhrases.count == 14`（不含 `"安静"/"安静点"/"闭嘴"/"住嘴"`）；`isStopPhraseOnly` 对 `"停下停下"`/`"好了好了别说了"`/`"停一停"`/`"嗯，先停下吧"` 为 `true`，对 `"安静，安静"`/`"安静点啦"` 为 `false` |
| `MMPerceptionTests/HandGestureClassifierTests.swift` | 正例/边界/反例 | `.shush` 几何、嘴部 ROI、5 Hz 热降级与锁存 | 食指竖直 + 中/无名/小指弯曲 + 位于 `faceBox` 嘴部保持 `0.45 s` 边沿触发 1 次 `.shush`（5 Hz / 0.20 s 步进含 1 帧丢帧容忍同样触发）；持续保持不重复触发，移开 `0.25 s` 后释放锁存；`faceBox == nil` 永不触发；手在额头上方/脸侧/胸前永不触发；食指水平指/双指比耶/张手/点赞永不触发；不破坏既有 `wave`/`heart`/`thumbsUp` 全部用例 |
| `MMEmotionTests/ConversationTransitionTests.swift` | 正例/边界/兼容 | T051 静音持续「嘟嘴 + 猫耳耷拉」与 `paused → Idle` | 更新原 565 行占位用例：`.gateStateChanged(.muted)` 后 `sm.isMuted == true`，`pose(at: t+0.25)` 与 `pose(at: t+10.0)` 持续保持 `mouthPucker >= 0.80`、`earDroop == 1.0`，眨眼/呼吸与注视 `headRotation` 仍正常生效；静音期笑/挥手/长待机不触发 `.reacting` 或 `lookAround`；`.gateStateChanged(.closed())` 后 `0.30 s` 内 `earDroop` 平滑回 `0.0`；`.gateStateChanged(.paused)` 从 `.attending` 转 `.idle`；`.shush` 手势不触发 `.reacting`；`RealityKitAvatarRenderer.catEarDeltaRotation(isLeft: true/false, droop: 1.0)` 精确匹配 `(0.93327, 0.07013, ∓0.02640, ∓0.35128)`（误差 `< 1e-4`） |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例（T048） | PV-2 断会话与恢复重建 | `setGazeDecision(.paused)` / `setMuted(true)` 立即断开 session（`closeCount == 1`、`connectionState == .lost`），期间输入强人声 `session.send` 调用 `0` 次且不新建 session；恢复 `.normal` / `setMuted(false)` 立即（0 ms 首个连接）重建新 session 并可正常完成下一轮对话 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例/反例（4A） | 注视期静音语音指令分流 | ① 注视空闲 Listening 说 `"小瓜，静音吧"` → gate close 拦截：`finishUserTurnCount == 0`、`clearCount >= 1`、`gateState == .muted`、`session.closeCount == 1`；② 注视播放期 1a 打断后说 `"安静，安静。"` → 立即停播并在 close 时进 `.muted`、`finishUserTurnCount` 不增；③ 注视 1a 说 `"停一下，别说了。"` → 停播拦截但**不静音**（`gateState != .muted`）；④ 注视说 `"安静一下，我问你个事"` → 正常 `finishUserTurn`；⑤ 未注视 1b 说 `"安静"` → 仅停播不静音（1A） |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 正例（2A+3A） | 静音+注视“小瓜”唤醒连说不丢话 & 单说“小瓜” | ① 静音+未注视时喂强人声 → 端侧识别器保持 `.idle`、`appendedChunkCount == 0`、`factoryCallCount` 不变；② 静音+注视喂前导音频后命中 `"小瓜"`，用户继续说话期间 WebSocket 建连（分别测**快连：说完前连上**与**慢连：说完后才连上**）→ 严守 PV-1（建连前 0 次 `send`），建连后按严格 FIFO `hostTime` 递增补发完整音频（含唤醒前缀 + 连说后续）并精确调用 1 次 `finishUserTurn()`；③ 3A 只说 `"小瓜"` 后静音闭麦 → 解静音、补发 `"小瓜"` 音频并 `finishUserTurn()` 收到回复 |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 异常反例（2A） | 唤醒建连中重静音 / paused / 断网失败 | 唤醒后建连挂起期间触发 `setMuted(true)` 或 `setGazeDecision(.paused)` 或建连全部失败 → 立即清 `pendingWakeTurn`、`send` 次数严格 `0`、安全退出 Listening/Thinking 无残留 `activePlaybackTaskCount == 0` |
| `MMConversationTests/RealtimeTextEngineTests.swift` | 演进兼容 | US4 既有用例适配 | 更新 2063/2162/2473/2483/2652/2741/2812/2827/2836/2970 为相对基线差值断言；`SuspendingStopPhraseRecognizer`（2496/2554）加 `suspendNextStart` 开关避免在前置 `driveUserSpeech` 中挂起；2610 用例由 `"安静，安静。"` 改为 `"停一下，别说了。"` 保持其测纯停播意图 |

#### 7.2 完整门禁命令清单

```bash
# 1. Blender Route 1 构建、导出、硬门禁校验与字节同步核验
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/glb_ab_common.py -- --self-test
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/build_glb_route1.py
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/export_glb_ab.py -- --route route1
blender --background --factory-startup --python Assets/avatar/auto-build/scripts/validate_glb_ab.py -- --route route1
cmp Assets/avatar/auto-build/out/minimate_glb_route1.usdz App/MiniMate/Resources/Avatar/minimate.usdz
cmp Assets/avatar/auto-build/out/minimate_glb_route1.actions.json App/MiniMate/Resources/Avatar/minimate.actions.json

# 2. 全量 macOS 纯逻辑单元测试（沙盒外直接 swift test；沙盒内加缓存环境变量与 --disable-sandbox）
cd Packages/MiniMateKit && CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox

# 3. iOS 条件编译验证（覆盖 #if os(iOS) 分支）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMAudio -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
cd Packages/MiniMateKit && xcodebuild -scheme MMAvatar -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器无签名全量编译
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 静态安全与状态核验（无密钥残留、无语音样本误入）
git status
```

> **T052 真机验收清单（代码复审通过后交由用户真机实测）**：
> 1. 电视背景声 + 不看屏幕 5 分钟：观察调试面板 3 s 后切 `.raised`，误触发对话 **0 次**（SC-007）；
> 2. 离开画面 > 30 s：调试面板显示 `.paused` 且连接断开（上传字节不变）；回来看屏幕 ≥ 200 ms 自动重连恢复；
> 3. 对着嘴部做“嘘”手势（持续 ~0.5 s）：无主界面按钮直接静音、会话断开、形象保持「嘟嘴 + 猫耳耷拉」（自然眨眼/呼吸/跟视线）；离开嘴部竖食指不误触；静音期间再做“嘘”不解除静音；
> 4. 注视期（播报中 & 空闲中）说“小瓜，静音 / 安静点 / 闭嘴”：立即停播（若在播）并进持续静音、无云端回复；说“停一下 / 别说了”仅打断不静音；
> 5. 静音期间不看屏幕说“小瓜”不唤醒；看屏幕直接连说“小瓜，给我讲个笑话”立刻解除静音并完整回答不丢字；静音期间看屏幕只说“小瓜”停住，解除静音并自然应答；
> 6. 安静环境 1 分钟不说话：调试面板“已上传音频”为 `0 B`（SC-008）；
> 7. 调试面板预览 `shyCover`：手背朝外、掌心朝内轻贴嘴前无穿模。

---

### 8. 项目附加产出要求

> **注意**：以下文档与追踪项更新须在**用户真机确认验收进入收口阶段**时执行，验收前严禁提前勾选或落盘。

1. `docs/CODEBASE_MAP.md`：同步 `MMAudio`（新增 `GazeGatePolicy`、`VoiceCommandMatchers`）、`MMPerception`（`.shush` 手势 + `VNDetectFaceRectanglesRequest`）、`MMAvatar`/`MMEmotion`（`AvatarPose.earDroop` 与猫耳关节驱动）及 Route 1 骨架（30 骨含双猫耳）。
2. `docs/HANDOFF_LEDGER.md`：记录 Phase 7（US5）关键契约变更与最新全量单测基线，并滚动裁剪保持 `≤ 100` 行。
3. `specs/003-m2-voice-conversation/spec.md`、`contracts/audio-gating.md`、`quickstart.md`：回写已拍板的 1B（“嘘”手势替代常驻按钮）、2A+3A（“小瓜”唤醒连说不丢话）、4A（静音指令词分流）与猫耳耷拉静音姿态。
4. `specs/003-m2-voice-conversation/research.md` 与 `tasks.md`：填入用户真机验收的 SC-007 / V9 实测结果后再勾选 T047–T052。

---

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写本执行单 §7.1 明确列出之外的任何既有测试预期断言；
  4. 需要放宽安全、隐私（PV-1/PV-2）、只读或隔离红线；
  5. 实测发现新的第三方库、Blender 校验失败或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）
<!-- 留空，待实现完成后由 task-review-loop 写入每轮复审结果、验收证据与验收收口台账待办 -->


---

## 复审闭环记录（`task-review-loop`）

- **执行时间**：2026-12-04
- **实施通道**：隔离单节点 `implementer`（Gemini 4 Neon (Medium) / `gemini-4-neon-medium`）
- **审查通道**：独立只读高思考单节点 `reviewer`（Gemini 4 Neon (High) / `gemini-4-neon-high`）
- **闭环结果**：**2 轮一致通过**（阻断项 0，非阻断建议 0，未决异议 0；两轮审查均通过整树指纹 `T_CUR` 核验字节级零修改）

### Round 1（`T_CUR = ro:f1c14c8d468a:a8780013061d:e3b0c44298fc:69f50984814a`）
- **结论**：需修改（阻断项 4 项，非阻断建议 2 项）
- **发现与处置**：
  1. **[阻断 #1] 慢连唤醒补发期收到云端 `.speechStarted` 误杀当前唤醒轮并卡死闸门** → 新增 `wakeReplayTurnID` 跟踪活跃唤醒补发轮，`handleServerSpeechStarted()` 在 `isFlushingWakeTurn || (activeTurnID == wakeReplayTurnID && phase == .thinking)` 时直接忽略；`flushPendingWakeTurnIfNeeded` 任意 `aborted` 退出路径同步复位悬空 `.open` 闸门；补齐 2A 慢连补发期注入 `.speechStarted` 回归测试。
  2. **[阻断 #2] `setMuted(false)` / `setMuted(true)` / `setGazeDecision(.paused)` / 语音静音拦截 / `routeChanged` 生命周期与 Actor 重入竞态** → `setMuted(false)` 同步清空 `mutedWakeBuffer` 并停端侧窗口且恢复后重检；`setMuted(true)` 与 `setGazeDecision(.paused)` 在首个 `await` 前先同步递增值/取消重连/清缓冲/更闸门，恢复后重检再断会话；`interceptVoiceCommandOnGateCloseIfNeeded` 补 `await` 后停机守卫；`routeChanged` 同步清理 `pendingWakeTurn` 与 `isFlushingWakeTurn`；补齐回归测试。
  3. **[阻断 #3] `updateBargeInParams` 跨模式无条件覆盖词表** → 仅在 `.playback1b` / `.postBargeIn1a` 时按合并词表与对应 `contextualStrings` 刷新，不覆盖 `.mutedWake` / `.listeningMuteCheck`；补齐回归测试。
  4. **[阻断 #4] 缺失“唤醒建连挂起期间触发 `setGazeDecision(.paused)`”异常反例测试** → 在 `us5WakeWordReconnectCancelledByMutePauseOrFailureCleansUpSafely` 补齐 `.paused` 子用例。
  5. **[非阻断 #1 & #2]** → `AvatarScreen.applyPoutPresetToDebugWeights()` 重置 `isPreviewingMutePosture = false`；`RuleBasedEmotionStateMachine` 进入 `.muted` 且 `!isCueActive` 时统一置 `pendingAction = .stop` 并补单测。

### Round 2（`T_CUR = ro:f1c14c8d468a:78f4d6a07543:e3b0c44298fc:69f50984814a`）
- **结论**：**通过**（阻断项 0，非阻断建议 0）
- **最终门禁实测证据**：
  - `swift test --disable-sandbox`：**352/352 tests in 40 suites passed**（0 failed / 0 skipped；实施员与审查员独立双跑一致）
  - iOS 三模块构建（`MMAudio`、`MMAvatar`、`MMPerception`）：全部 `** BUILD SUCCEEDED **`
  - iOS Simulator `MiniMate` App 构建：`** BUILD SUCCEEDED **`
  - Blender Route 1 管线与 `validate_glb_ab.py`：23/23 项全 PASS（`bones=30`、`L_verts=664, R_verts=695, headband_max_w=0.0000`、`shyCover=3.7mm(>=2)`、`USDZ 猫耳骨骼层次完整 L=True, R=True`），`cmp` 校验 `minimate.usdz` / `minimate.actions.json` 字节一致。
