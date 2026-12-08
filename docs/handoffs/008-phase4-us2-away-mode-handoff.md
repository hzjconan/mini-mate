# 008-always-on-power Phase 4 US2（无人档正式实现）执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `f1cd0d7`
- **关键基线**：Swift 6 严格并发（`swift-tools-version: 6.2`，Swift Testing）；iOS 26+（真机参考设备 iPhone 16 Pro Max，iOS 27.2.1）；零第三方依赖；当前全量单测基线 `719/719（77 suites）`（含待清理的 R2 临时探测 9 条单测；按 1A 清理并新增 US2 纯逻辑测试后全量单测全绿）
- **拍板决议摘要**：2026-12-07 用户全选推荐项 1A 2A——本单同步清理 R2/R3 临时探测文件与钩子并将 `WindowSceneScreenResolver` / `NotificationObserverBag` 迁入正式 `ScreenBrightnessController.swift`；`willResignActive` 同步写回 `restoreValue()` 并保持亮度通知监听与 `0.25 s` 宽限窗，`didBecomeActive` 若未被用户覆盖且仍处无人档再平滑调暗。

> **红线声明**
> - **隐私与安全红线**：严禁读取用户配置的其他模型厂商任何信息（连厂商名称都不行）；严禁打开或修改 `MMConversation/Realtime`、`TTS`、`Registry` 目录；API Key 仅存 Keychain 或环境变量，不得写入仓库、日志或测试夹具；严禁触碰 `Assets/voice-samples/`。
> - **架构与平台红线**：严禁引入第三方依赖；严格遵守 Swift 6 并发检查；纯逻辑测试先行（Swift Testing）；严禁使用已弃用的 `UIScreen.main`；严禁向情绪状态机注入在场档位事件或绕过状态机直接修改 `AvatarPose`（宪章 I / A-3）；屏幕必须维持常亮（沿用 `isIdleTimerDisabled` 成对维护，A-4）。
> - **流程红线**：设计阶段仅创建本执行单，严禁改动任何业务代码、测试、配置、spec/research 或历史执行单；未经用户明确确认验收，不得勾选 `tasks.md`、不得 `git commit`、不得 `git push`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由
- **本次任务**：完成 `specs/008-always-on-power/tasks.md` Phase 4 US2 无人档正式代码实现——**T020**（屏幕亮度控制器 + 纯逻辑过渡与自触发通知过滤）、**T021**（`AvatarScene` 接入 `PresenceTierPolicy`）、**T022**（`AvatarScreen` 触摸唤醒与 D3 深色背景线性过渡）、**T023**（`PowerProfile` 解析下发与全路径亮度恢复，并顺手落地台账非阻断项 `handleForeground()` 末尾 `&& isSceneActive` 守卫）、**T025**（调试面板“能耗与在场”分区补全与 10–600 s 无人判定时长滑块）、**T026**（`M_wake` 指标追踪、面板展示与 CSV 导出）；**T024 按 R2 门禁跳过**（人脸追踪维持 60 fps，`supportsReducedFaceTrackingRate = false`）；并为 **T027** 真机验收（quickstart §3）提供完整交付件。
- **选择理由**：主会话已定题推进 Phase 4 US2 正式实现。前置依赖已逐一核验满足：`main @ f1cd0d7` 上 T001–T019 全部验收收口，`MMCore/Power`（`PresenceTierPolicy`、`PowerProfileResolver`、`BrightnessSession`）、`PerceptionSource.setGestureRates` 默认实现、R1/R6 基线及 R2/R3 真机实测结论均已落盘，无阻断冲突。
- **摸底关键发现**：
  1. **R3 滞后通知与 `willResignActive` 协同风险**：iOS 27.2.1 写入 `windowScene.screen.brightness` 约 `6.98 ms` 后异步派发 `brightnessDidChangeNotification`，30 Hz 过渡期间滞后偏差达 `0.0222 > 0.02` 会误触发 `BrightnessSession.isSuspendedByUser`；同时切后台/锁屏/强杀系统均不恢复亮度，须在 `willResignActive` 即刻写回 `restoreValue()`。但用户从无人档下拉系统控制中心改亮度也会先触发 `willResignActive`——必须在 `MMCore` 拆出可测纯逻辑 `BrightnessTransitionCoordinator`，以「过渡包络 + `0.25 s` 收尾宽限窗」屏蔽自触发滞后通知，同时在 `willResignActive` 期间保持亮度通知监听，确保控制中心滑杆改亮度立即命中用户覆盖、`didBecomeActive` 不再压回暗度。
  2. **调试面板打开时 `remainingUntilAway` 的契约边界**：`isDebugPanelPresented == true` 属于持续型 hold 信号（`PT-2` / `PT-6`），故打开调试面板期间 `PresenceTierPolicy.remainingUntilAway(at:)` 按契约返回 `nil`。调试面板 UI 需对 `nil` 显式展示冻结状态并实时联动当前滑块阈值（如 `冻结中（关闭后按 00:10 计时）`），兼顾契约精确性与 quickstart §2.3 滑块即时反馈体验。
  3. **`PresenceTierPolicy` 时钟源统一与 `isUserTurnActive` 防卡死**：`ARKit` 帧时间戳比 `clock.now` 晚到 5–20 ms，若瞬时事件（`.touch`）用 `clock.now` 而感知帧用 `features.timestamp`，会触发 `PT-7` 时间倒退丢帧。`PresenceTierPolicy` 全调用点须统一使用 `clock.now.timeIntervalSinceReferenceDate`（仅 `M_wake` 起点保留 `features.timestamp` 真实采集时刻）；同时 `isUserTurnActive` 除消费 `ConversationEvent` 外，还需监听 `conversationDiagnostics.turnPhase` 从非 `.idle` 回到 `.idle` 的跳变清零，防止空音频/异常中断轮次导致永久冻结在 `present`。

### 2. 待用户拍板的决策清单

1. **R2 / R3 临时探测代码处置（`FaceTrackingR2Probe`、`BrightnessR3Probe`、`PowerResearchProbeView` 及 `ARKitPerceptionSource` / `AvatarScreen` 临时钩子）**
   - **1A（推荐）**：本单同步清理全部 R2 / R3 临时探测文件与钩子，并将 `WindowSceneScreenResolver` 与 `NotificationObserverBag` 迁入正式 `App/MiniMate/Power/ScreenBrightnessController.swift`。理由：R2（跳过 T024）与 R3 结论已落盘 `research.md`，若保留 `BrightnessR3Probe` 会与正式 `ScreenBrightnessController` 存在双向写屏幕亮度的潜在冲突，提前清理也能显著减轻 `AvatarScreen.swift` 与 `ARKitPerceptionSource.swift` 的维护负担。
   - **1B**：本单暂保留 R2 / R3 临时探测代码，延后至 Phase 8 Polish 统一清理（在 `PowerResearchProbeView` 注明与 US2 亮度控制器互斥，禁止同时开启）。*差量：若选 1B，需对下篇 §4.1 移除 5 个 R2/R3 清理与删除条目、§5.7 整节删除、§6 移除 Step 7 清理步骤，在 §5.3 中直接复用 `App/MiniMate/Screens/Debug/BrightnessR3Probe.swift:11` 既有的 `WindowSceneScreenResolver`（不重复定义），并在 §7.2 全量单测预期中保留原 9 条 `FaceTrackingR2ProbeTests`。*

2. **无人档拉起控制中心 / 锁屏的亮度恢复时机（`willResignActive` vs `didEnterBackground`）**
   - **2A（推荐）**：`ScreenBrightnessController` 在 `UIApplication.willResignActiveNotification` 时同步写回 `restoreValue()`（同时保留 `brightnessDidChangeNotification` 监听与 `0.25 s` 自触发包络宽限窗）；`UIApplication.didBecomeActiveNotification` 时若未被用户覆盖且仍处无人档则重新平滑调暗。理由：兼顾锁屏、切后台、甚至直接从多任务卡片强杀时的 100% 即时恢复（SC-007 & R3 结论），且用户在控制中心将亮度调至新值（如 80%）后立即可被识别为手动覆盖，关闭控制中心后不再压暗（满足 quickstart §3.5）。代价仅是无人档下拉控制中心瞬间屏幕会先回到原亮度，符合“用户正在操作设备”的直觉。
   - **2B**：不在 `willResignActive` 恢复，改为在 `UIApplication.didEnterBackgroundNotification`、`UIApplication.protectedDataWillBecomeUnavailableNotification`（锁屏）及 `handleBackground` / `handleScreenDisappear` 写回 `restoreValue()`。权衡：下拉控制中心时屏幕保持暗度；但若用户上滑停在多任务卡片直接强杀 App，未触发 `didEnterBackground` 时可能停留在暗度，削弱 R3 兜底。*差量：若选 2B，需对下篇 §5.1 移除 `resumeAfterResignActive` 方法、§5.3 将 `willResignActive`/`didBecomeActive` 监听替换为 `didEnterBackgroundNotification` + `protectedDataWillBecomeUnavailableNotification` 同步恢复、同步精简 §6 Step 1/3 与 §7.1 测试矩阵中 `resumeAfterResignActive` 用例。*

---

## 下篇：面向实施方的零歧义施工图

> 本下篇按全部推荐项（**1A + 2A**）写成无条件分支终态，实施方按步直出即可。

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `PresenceTierPolicy` / `PresenceInputs` / `PresenceEvent` | `Packages/MiniMateKit/Sources/MMCore/Power/PresenceTier.swift:3-167` | 已实现 PT-1–PT-8；`params.awayAfter` 自动夹紧 `10...600`（默认 120）；`remainingUntilAway(at:)` 在 `isHeld == true` 时返回 `nil`；直接复用，禁止改动签名 |
| `PowerConditions` / `PowerProfile` / `PowerProfileResolver` | `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift:3-128` | 已实现 PP-1–PP-6；`supportsReducedFaceTrackingRate` 须传 `false`（R2 跳过 T024）；`thermalCeilingHz(.fair)` 维持 `15`（`.fair → 8` 归 US4 T034） |
| `BrightnessSession` / `BrightnessSessionParams` | `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessSession.swift:3-74` | 已实现 BS-1–BS-7（默认 `dimRatio=0.4`、`dimFloor=0.08`、`overrideTolerance=0.02`）；作为 `BrightnessTransitionCoordinator` 内部单源真相复用，禁止破坏既有 6 条单测 |
| `LatencyRecorder` | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:4-80` | 使用 `String` 指标键（`"M_track"` / `"M_reflex"` / `"M_feedback"`），`csv()` 自动按首次记录顺序输出 `metric,p50_ms,p90_ms,count`；直接调用 `record(_:metric: "M_wake")` 即可自动进入导出 |
| `FeedbackLatencyTracker` | `Packages/MiniMateKit/Sources/MMEmotion/FeedbackLatencyTracker.swift:5-67` | 纯逻辑 `Sendable` 延迟追踪器参考范式（超时 `3.0 s`、负值/非有限值防御）；新增 `WakeLatencyTracker` 沿用同风格 |
| `PerceptionSource.setGestureRates` | `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift:18-27` | 默认实现调用 `setGestureRate(ceilingHz)`；在 US2 阶段直接使 `ARKitPerceptionSource` 在 `present` 保持 12 Hz、`away` 降至 2 Hz（`AdaptiveGestureRate` 归 US3 T028） |
| `ARKitPerceptionSource` R2 临时钩子 | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:48-49,144-252,355-356,397-398,476,669,695-699,793-804` | 需按 1A 清理 R2 临时字段/方法并恢复 `makeConfiguration()` 无参默认实现；保留只读 `currentFaceTrackingFramesPerSecond`（`L140`） |
| `WindowSceneScreenResolver` / `NotificationObserverBag` | `App/MiniMate/Screens/Debug/BrightnessR3Probe.swift:11-50` | 无 `UIScreen.main` 的活跃屏幕寻址与 Swift 6 `@MainActor deinit` 安全通知清理袋；迁入 `App/MiniMate/Power/ScreenBrightnessController.swift` |
| `AvatarScene` 生命周期与感知/对话/观测 | `App/MiniMate/Screens/AvatarScreen.swift:22-28,128-153,321-332,363-620,622-845,942-1092,1231-1252,1444-1459,1674-1782,1823-1832,2134-2260` | 承载 `PresenceTierPolicy`、`PowerProfile`、`ScreenBrightnessController`、`WakeLatencyTracker` 接线、`handleForeground` 台账守卫与 R2/R3 临时代码清理 |
| `AvatarScreen` View 层 | `App/MiniMate/Screens/AvatarScreen.swift:2275-2320,2546-2555` | 接入 `@GestureState` + `.simultaneousGesture(DragGesture(minimumDistance: 0))` 触摸唤醒与 D3 背景色线性过渡 |
| `AvatarDebugPanel` 008 分区与指标区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:280-301,497-523,936-964` | 补全 008 全部观测项与 10–600 s 滑块（T025）、移除已删除的 `PowerResearchProbeView` 入口、指标区新增 `M_wake` 展示与导出条件（T026） |

#### 3.2 环境与实测陷阱
- **iOS 27.2.1 亮度写入异步生效与 30 Hz 滞后通知（R3 实测）**：`windowScene.screen.brightness = CGFloat(v)` 立即读回仍为旧值，约 `6.98 ms` 后才派发 `UIScreen.brightnessDidChangeNotification`；30 Hz 过渡期间滞后通知与 `lastAppliedBrightness` 最大偏差达 `0.0222 > 0.02`，若裸调 `BrightnessSession.observeSystemBrightness` 必然误触发 `isSuspendedByUser` → **必须通过 `BrightnessTransitionCoordinator` 的包络区间 + `0.25 s` 收尾宽限窗过滤自触发通知，且在中断活跃过渡时使用 `session.lastAppliedBrightness` 作为新过渡起点而非未落定读回值**。
- **iOS 27.2.1 切后台 / 锁屏 / 强杀系统均不恢复亮度（R3 实测）**：必须同时覆盖 `UIApplication.willResignActiveNotification`、`handleBackground()` 与 `handleScreenDisappear()`，并在清理其它资源前同步写回 `restoreValue()`（A-1）。
- **Swift 6.4 `Swift.Clock` 命名冲突**：所有新增代码与测试引用 `MMCore` 时钟协议必须显式写 `any MMCore.Clock`，严禁裸写 `any Clock`。
- **Swift 6 `@MainActor deinit` 隔离限制**：严禁在 `@MainActor` 类 `deinit` 中访问隔离属性或 `UIApplication.shared`；通知注销必须托管给 `NotificationObserverBag`（`@unchecked Sendable` + `OSAllocatedUnfairLock`）。
- **沙盒内 `swift test` Clang Module Cache 权限**：沙盒内运行单测须带 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`。
- **SwiftUI 背景插值色彩空间一致性**：深色模式正常背景原为 `Color(white: 0.10)`（灰度色彩空间），而 D3 无人深色背景为 `Color(red: 0.03, green: 0.03, blue: 0.04)`（sRGB）；正常深色背景改写为等价的 `Color(red: 0.10, green: 0.10, blue: 0.10)` 确保 `withAnimation(.linear(duration:))` 逐帧平滑插值无跳变。
- **Xcode objectVersion 77 文件系统同步组**：`App/MiniMate/Power/ScreenBrightnessController.swift` 新增与 `App/MiniMate/Screens/Debug/{BrightnessR3Probe,PowerResearchProbeView}.swift` 删除均自动同步进 `MiniMate` target，**严禁手工修改 `project.pbxproj`**。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 新增 | **测试先行**：覆盖 3 s 调暗 / 0.3 s 恢复步进、30 Hz 滞后通知过滤、收尾宽限窗、包络外即时穿透、`willResignActive`/`didBecomeActive` 恢复与控制中心覆盖、低亮度不写回、边界/非有限值 |
| `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessTransitionCoordinator.swift` | 新增 | T020 纯逻辑内核：持有 `BrightnessSession`，实现线形过渡步进、自触发通知包络 + 宽限窗过滤、`restoreImmediately` 与 `resumeAfterResignActive` |
| `Packages/MiniMateKit/Tests/MMCoreTests/WakeLatencyTrackerTests.swift` | 新增 | **测试先行**：覆盖 `M_wake` 首次人脸武装、连续人脸保首帧、中途丢脸重计、首次亮度恢复写入产样、非人脸重置、超时/倒退/非有限值防御 |
| `Packages/MiniMateKit/Sources/MMCore/Power/WakeLatencyTracker.swift` | 新增 | T026 纯逻辑内核：`away` 下人脸首次追踪 → 亮度恢复首次写入时延追踪器（`Sendable`） |
| `App/MiniMate/Power/ScreenBrightnessController.swift` | 新增 | T020 iOS 亮度控制器（`@MainActor`）：承载迁入的 `WindowSceneScreenResolver` 与 `NotificationObserverBag`，驱动 ≤ 30 Hz 过渡 `Task`、订阅亮度与 `willResignActive`/`didBecomeActive` 通知、暴露只读状态供诊断面板读取与 `onFirstRestoreWrite` 回调 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | T021/T022/T023/T026 + 台账微调 + 1A 清理：接入 `PresenceTierPolicy`、`PowerProfileResolver`、`ScreenBrightnessController`、`WakeLatencyTracker`；更新 `PowerDiagnostics`；补 `handleForeground` `&& isSceneActive`；View 层接入触摸手势与 D3 背景过渡；清理 R2/R3 临时属性与方法 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | T025/T026 + 1A 清理：补全“能耗与在场（008）”分区与 10–600 s 无人判定时长滑块；移除 `PowerResearchProbeView` 入口；指标区补 `M_wake` 样本数/p50/p90 并纳入导出/清空条件 |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | 1A 清理：移除 R2 临时字段/方法（`probeVideoFormatIndex`、`r2SwitchTracker`、`supportedFaceTrackingVideoFormats`、`setR2SwitchTrackingEnabled`、`applyProbeVideoFormat`、`finishR2SwitchWindow`）并将 `makeConfiguration` 恢复无参版本；保留 `currentFaceTrackingFramesPerSecond` |
| `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingR2Probe.swift` | 删除 | 1A 清理：移除已结项的 R2 临时探测纯逻辑 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 删除 | 1A 清理：移除已结项的 R2 临时探测单测（9 条） |
| `App/MiniMate/Screens/Debug/BrightnessR3Probe.swift` | 删除 | 1A 清理：移除已结项的 R3 临时探测控制器（`WindowSceneScreenResolver` 与 `NotificationObserverBag` 已迁入 `ScreenBrightnessController.swift`） |
| `App/MiniMate/Screens/Debug/PowerResearchProbeView.swift` | 删除 | 1A 清理：移除已结项的 R2/R3 调研子页 |

#### 4.2 明确不做清单（Non-Goals）
- **严禁实施 T024**：不得修改 `ARKitPerceptionSource.setFaceTrackingRate(_:)`，不得将 `supportsReducedFaceTrackingRate` 设为 `true`。
- **严禁提前实施 US3（Phase 5）**：不得在 `ARKitPerceptionSource` 接入 `AdaptiveGestureRate`、人脸框门控或 Vision 请求复用（T028）；不得改写 `AvatarScene` 姿态求值合并（T029）或全量 Observable 去重（T030）；不得触碰 `MMConversation`（T031）与 `MMAudio/AudioIO.swift`（T032）。
- **严禁提前实施 US4（Phase 6）**：不得在 `AvatarScene` 订阅 `NSProcessInfoPowerStateDidChange` 参与 `PowerConditions` 解析；不得修改 `ThermalGesturePolicy` 或 `PowerProfileResolver` 中 `.fair` 的 `15 Hz` 现值，不得改动 `HandGestureClassifierTests`（T034）。
- **严禁修改 `EmotionStateMachine`、`AvatarPose`、`RealityKitAvatarRenderer`**：遵守宪章 I / A-3，档位变化不得影响情绪状态机或待机微动作。
- **严禁修改既有纯逻辑契约文件**：不改 `PresenceTier.swift`、`PowerProfile.swift`、`BrightnessSession.swift`、`LatencyRecorder.swift` 及其既有单测。
- **严禁修改 `specs/008-always-on-power/research.md`、`tasks.md`、`project.pbxproj`、历史执行单**：T027 实测数据与勾选待真机验收后统一落盘。

---

### 5. 精确接口与行为契约

#### 5.1 `BrightnessTransitionCoordinator`（`Packages/MiniMateKit/Sources/MMCore/Power/BrightnessTransitionCoordinator.swift`）
- **精确签名**：
```swift
import Foundation

public struct BrightnessTransitionParams: Sendable, Equatable {
    public static let defaultDimDuration: TimeInterval = 3.0
    public static let defaultRestoreDuration: TimeInterval = 0.3
    public static let defaultStepHz: Double = 30.0
    public static let defaultNotificationGraceDuration: TimeInterval = 0.25

    public var dimDuration: TimeInterval
    public var restoreDuration: TimeInterval
    public var stepHz: Double
    public var notificationGraceDuration: TimeInterval

    public var stepInterval: TimeInterval { 1.0 / stepHz }

    public init(
        dimDuration: TimeInterval = defaultDimDuration,
        restoreDuration: TimeInterval = defaultRestoreDuration,
        stepHz: Double = defaultStepHz,
        notificationGraceDuration: TimeInterval = defaultNotificationGraceDuration
    )
}

public struct BrightnessRampStep: Sendable, Equatable {
    public var brightness: Double
    public var isFinished: Bool
    public var isFirstRestoreWrite: Bool

    public init(brightness: Double, isFinished: Bool, isFirstRestoreWrite: Bool)
}

public struct BrightnessTransitionCoordinator: Sendable, Equatable {
    public private(set) var session: BrightnessSession
    public let transitionParams: BrightnessTransitionParams
    public private(set) var isDimmedRequested: Bool = false
    public private(set) var hasUnrestoredDim: Bool = false
    public var isRampActive: Bool { ... }

    public init(
        userBrightness: Double,
        sessionParams: BrightnessSessionParams = BrightnessSessionParams(),
        transitionParams: BrightnessTransitionParams = BrightnessTransitionParams()
    )

    /// 切换目标暗/亮状态；需要立即写入首步时返回 BrightnessRampStep，否则返回 nil。
    public mutating func setDimmed(
        _ dimmed: Bool,
        currentScreenBrightness: Double,
        at now: TimeInterval
    ) -> BrightnessRampStep?

    /// 过渡定时步进；无活跃过渡或非有限时间戳返回 nil。
    public mutating func advanceRamp(at now: TimeInterval) -> BrightnessRampStep?

    /// 同步立即恢复原亮度（willResignActive / handleBackground / handleScreenDisappear）；
    /// 仅当存在未恢复调暗或活跃过渡且 session.restoreValue() 非 nil 时返回目标值并更新自写宽限窗。
    public mutating func restoreImmediately(
        currentScreenBrightness: Double?,
        at now: TimeInterval
    ) -> Double?

    /// didBecomeActive 后若仍处于 isDimmedRequested、未被用户覆盖且当前未调暗，则启动平滑重新调暗（严禁调用 beginDimCycle）。
    public mutating func resumeAfterResignActive(
        currentScreenBrightness: Double,
        at now: TimeInterval
    ) -> BrightnessRampStep?

    /// 处理系统亮度变化通知：
    /// - 命中活跃过渡或未过期收尾宽限窗的包络区间 [min - overrideTolerance, max + overrideTolerance] 时返回 false（判定为自触发滞后通知并屏蔽）；
    /// - 否则取消活跃过渡、清除宽限窗、转发至 session.observeSystemBrightness(_:) 并返回 true（若触发 isSuspendedByUser 则清零 hasUnrestoredDim）。
    @discardableResult
    public mutating func observeSystemBrightness(
        _ value: Double,
        at now: TimeInterval
    ) -> Bool
}
```
- **复用约束**：必须直接持有并复用 `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessSession.swift:19` 的 `BrightnessSession`，不得另起一套亮度目标/用户覆盖计算逻辑。
- **关键行为与边界口径**：
  1. `BrightnessTransitionParams.init` 参数消毒：非有限值回退各自默认；`dimDuration`/`restoreDuration`/`notificationGraceDuration` 夹紧至 `>= 0`；`stepHz` 夹紧至 `1.0...30.0`（遵守 A-2 `≤ 30 Hz`）。
  2. **`beginDimCycle()` 调用条件**：仅当 `setDimmed(true, ...)` 且 `wasDimmedRequested == false` 时调用 `session.beginDimCycle()`；重复调用 `setDimmed(true, ...)` 或 `resumeAfterResignActive` **严禁**调用 `beginDimCycle()`，防止冲掉用户在无人档期间的手动覆盖。
  3. **过渡起点选取**：启动新过渡时，若当前存在活跃过渡（`isRampActive == true`），以 `session.lastAppliedBrightness ?? clampedCurrent` 为起点（规避 R3 读回滞后）；否则以 `clampedCurrent` 为起点。
  4. **零差值短接**：若 `abs(target - startBrightness) <= 1e-4`（含 `userBrightness <= dimFloor` 的 BS-1 场景），不启动过渡、不返回写入步（返回 `nil`），保证低亮度场景下完全不写系统亮度。
  5. **线性进度与首步即写**：`setDimmed` 启动过渡后立即调用一次 `advanceRamp(at: now)` 输出首步；进度公式 `duration <= 0 ? 1.0 : min(1.0, (max(0, now - startedAt) + stepInterval) / duration)`，末步精确输出 `to`（无浮点尾差）。恢复过渡首次写入的 `isFirstRestoreWrite == true`，后续步均为 `false`（精确服务 `M_wake` 起点）。
  6. **自触发包络与宽限窗**：过渡启动时设定 `guardWindow = [min(from, to), max(from, to)]`、`expiresAt = .infinity`；若已有未过期 `guardWindow`（`existing.expiresAt >= now`），取二者并集以覆盖被中断过渡的在途滞后通知；过渡结束或 `restoreImmediately` 写入后，设定 `expiresAt = now + notificationGraceDuration`（默认 `0.25 s`）。
  7. **异常/非有限值**：`setDimmed`/`advanceRamp`/`resumeAfterResignActive`/`observeSystemBrightness` 收到非有限 `now` 或亮度值时静默忽略并返回 `nil`/`false`（不破坏已有状态）；`restoreImmediately` 收到非有限 `now` 时取消活跃过渡并返回 `nil`。

#### 5.2 `WakeLatencyTracker`（`Packages/MiniMateKit/Sources/MMCore/Power/WakeLatencyTracker.swift`）
- **精确签名**：
```swift
import Foundation

public struct WakeLatencyTracker: Sendable, Equatable {
    public let timeout: TimeInterval
    public private(set) var pendingStartedAt: TimeInterval?

    public init(timeout: TimeInterval = 3.0)

    /// 在 PresenceTierPolicy.update 之前调用：
    /// - 仅 tier == .away && isFaceTracked == true 且未武装时记录首次帧时间戳；连续有脸保持首帧。
    /// - tier == .away && isFaceTracked == false 时清零（与 PT-5 一致）。
    /// - tier == .present 时不做任何修改。
    public mutating func observeFaceFrame(
        isFaceTracked: Bool,
        tier: PresenceTier,
        at timestamp: TimeInterval
    )

    /// 亮度恢复首次写入时调用；0 <= latency < timeout 返回样本（秒）并清零，否则清零返回 nil。
    public mutating func observeFirstRestoreWrite(at timestamp: TimeInterval) -> TimeInterval?

    public mutating func reset()
}
```
- **边界口径**：`timeout` 非有限回退 `3.0`，有限值夹紧 `>= 0.1`；非有限 `timestamp` 忽略（`observeFirstRestoreWrite` 返回 `nil` 且不清已有武装，仅在合法 `timestamp` 命中越界/负差/成功时消费并清零）。

#### 5.3 `ScreenBrightnessController`（`App/MiniMate/Power/ScreenBrightnessController.swift`）
- **精确职责与签名**：
  - 同文件内定义（从删除的 `BrightnessR3Probe.swift` 迁入）：
    - `@MainActor enum WindowSceneScreenResolver { #if os(iOS) static func activeScreen() -> UIScreen? #endif }`（严禁使用 `UIScreen.main`）。
    - `private final class NotificationObserverBag: @unchecked Sendable`（锁保护的 `NSObjectProtocol` 集合，`deinit` 自动 `removeAll()`）。
  - 主类型：
```swift
@MainActor
final class ScreenBrightnessController {
    var onFirstRestoreWrite: ((TimeInterval) -> Void)?

    var userBrightness: Double? { coordinator?.session.userBrightness }
    var lastAppliedBrightness: Double? { coordinator?.session.lastAppliedBrightness }
    var isSuspendedByUser: Bool { coordinator?.session.isSuspendedByUser ?? false }
    var isAttached: Bool { coordinator != nil }

    init(
        clock: any MMCore.Clock = SystemClock(),
        sessionParams: BrightnessSessionParams = BrightnessSessionParams(),
        transitionParams: BrightnessTransitionParams = BrightnessTransitionParams()
    )

    func updateClock(_ clock: any MMCore.Clock)

    /// 页面可见且前台时附着：若尚未附着且可取得活跃 UIScreen，读取当前亮度建立 BrightnessTransitionCoordinator 并注册 3 条通知：
    /// 1) UIScreen.brightnessDidChangeNotification (object: nil)
    /// 2) UIApplication.willResignActiveNotification
    /// 3) UIApplication.didBecomeActiveNotification
    func attachIfNeeded()

    /// 下发是否调暗；未附着且 dimmed == true 时先尝试 attachIfNeeded()。
    /// 返回是否同步执行了首次亮度恢复写入（供调用方与 WakeLatencyTracker 闭环）。
    @discardableResult
    func setDimmed(_ dimmed: Bool) -> Bool

    /// 立即同步恢复亮度并取消过渡（保留附着与 userBrightness，供打开调试面板时使用）。
    func restoreImmediately()

    /// 立即同步恢复亮度、取消过渡、注销全部通知并清空 coordinator（供离页 / 进后台使用）。
    func restoreAndDetach()

    /// 读取活跃屏幕当前亮度（仅用于观测面板展示，不触发任何写入）。
    func currentScreenBrightness() -> Double?
}
```
- **过渡步进实现要点（遵守 A-2）**：
  - 仅当 `BrightnessRampStep.isFinished == false` 时启动单一 `rampTask: Task<Void, Never>?`（带递增 `rampGeneration: UInt64` 防止取消竞态）。
  - `rampTask` 循环：`try? await Task.sleep(for: .milliseconds(33))` → 校验 `!Task.isCancelled && self.rampGeneration == generation` → 调用 `coordinator.advanceRamp(at: clock.now.timeIntervalSinceReferenceDate)` → 写 `screen.brightness = CGFloat(step.brightness)` → 若 `step.isFinished` 立即 `break` 并置 `rampTask = nil`（无常驻定时器）。
  - 首次写入同步发生于 `setDimmed` / `resumeAfterResignActive` 调用内：先写 `screen.brightness = CGFloat(step.brightness)`，若 `step.isFirstRestoreWrite` 立即同步调用 `onFirstRestoreWrite?(writeTime)`（`writeTime = clock.now.timeIntervalSinceReferenceDate`）。
- **通知回调要点**：
  - `brightnessDidChangeNotification`：读 `let observed = Double(((notification.object as? UIScreen) ?? WindowSceneScreenResolver.activeScreen())?.brightness)`，调用 `coordinator.observeSystemBrightness(observed, at: now)`；若返回 `true` 且 `!coordinator.isRampActive`，取消 `rampTask`。
  - `willResignActiveNotification`：取消 `rampTask`，调用 `coordinator.restoreImmediately(currentScreenBrightness: currentScreenBrightness(), at: now)`；若返回目标值，立即同步写 `screen.brightness = CGFloat(target)`（保持通知订阅不注销）。
  - `didBecomeActiveNotification`：若已附着且 `let current = currentScreenBrightness()`，调用 `coordinator.resumeAfterResignActive(currentScreenBrightness: current, at: now)`，按返回步写入并按需启动 `rampTask`。

#### 5.4 `AvatarScene` 接线与生命周期（`App/MiniMate/Screens/AvatarScreen.swift`）
- **新增 / 扩展状态**：
  - 扩展 `PowerDiagnostics: Equatable`（`AvatarScreen.swift:22-28`）：
    ```swift
    struct PowerDiagnostics: Equatable {
        var presenceTier: PresenceTier
        var remainingUntilAway: TimeInterval?   // nil = away 或被持续型信号冻结
        var awayTimeoutSeconds: TimeInterval
        var userBrightness: Double?             // nil = 未附着
        var screenBrightness: Double?           // nil = 读不到
        var isBrightnessSuspendedByUser: Bool
        var isLowPowerModeEnabled: Bool
        var thermalState: ProcessInfo.ThermalState
        var gestureCeilingHz: Double
        var gestureScoutHz: Double
        var gestureRateHz: Double               // 当前生效有效频率
        var faceTrackingFPS: Int?
    }
    ```
  - 可观察只读属性（最小化可观察面，遵守 FR-016）：
    - `private(set) var usesAwayBackground: Bool = false`
    - `private(set) var awayTimeoutSeconds: TimeInterval = PresenceTierPolicyParams.defaultAwayAfter`
  - 非观察内部状态（`@ObservationIgnored`）：
    - `private var presenceTierPolicy = PresenceTierPolicy()`
    - `private let brightnessController: ScreenBrightnessController`（在 `init` 注入 `clock`，在 `configure(from:)` 调用 `brightnessController.updateClock(composition.clock)` 并绑定 `onFirstRestoreWrite`）
    - `private var wakeLatencyTracker = WakeLatencyTracker()`
    - `private var lastAppliedPowerProfile: PowerProfile?`
    - `private var lastPresenceEvaluatedAt: TimeInterval?`
    - `private var isEventAssistantSpeaking = false`
    - `private var isEventUserTurnActive = false`
    - `private var lastObservedTurnPhase: TurnPhase = .idle`
- **新增方法**：
  - `func setAwayTimeoutSeconds(_ seconds: TimeInterval)`：将 `presenceTierPolicy.params.awayAfter = seconds`（自动夹紧 `10...600`），同步 `awayTimeoutSeconds = presenceTierPolicy.params.awayAfter`，立即调用 `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`，若 `isDebugPanelPresented` 则立即 `refreshPowerDiagnostics()`。
  - `func recordTouchPresence()`：调用 `recordPresenceEvent(.touch)`。
  - `private func recordPresenceEvent(_ event: PresenceEvent)`：
    - `let now = clock.now.timeIntervalSinceReferenceDate`
    - `wakeLatencyTracker.reset()`（非人脸事件唤醒不计入 `M_wake`）
    - `_ = presenceTierPolicy.record(event, at: now)`
    - `lastPresenceEvaluatedAt = now`
    - `applyPowerProfileIfNeeded()`
  - `private func currentPresenceInputs(isFaceTracked: Bool) -> PresenceInputs`：
    - `let engineSpeaking = isConversationRunning && conversationDiagnostics.turnPhase == .speaking`
    - `let engineTurnActive = isConversationRunning && (conversationDiagnostics.turnPhase == .listening || conversationDiagnostics.turnPhase == .thinking)`
    - 返回 `PresenceInputs(isFaceTracked: isFaceTracked, isAssistantSpeaking: isEventAssistantSpeaking || engineSpeaking, isUserTurnActive: isEventUserTurnActive || engineTurnActive, isDebugPanelPresented: isDebugPanelPresented, isPhotoFlowActive: false)`
  - `private func evaluatePresenceTier(isFaceTracked: Bool? = nil, at now: TimeInterval)`：
    - `let tracked = isFaceTracked ?? self.isFaceTracked`
    - `let previousTier = presenceTierPolicy.tier`
    - `let inputs = currentPresenceInputs(isFaceTracked: tracked)`
    - `let newTier = presenceTierPolicy.update(inputs, at: now)`
    - `lastPresenceEvaluatedAt = now`
    - 若 `previousTier == .away && newTier == .present` 且（`inputs.hasHoldSignal || !tracked`）：调用 `wakeLatencyTracker.reset()`（仅保留人脸确认唤醒的武装）。
    - 调用 `applyPowerProfileIfNeeded()`；若 `previousTier == .away && newTier == .present`，在 `applyPowerProfileIfNeeded()` 之后无条件调用 `wakeLatencyTracker.reset()`（未写入恢复亮度时防止遗留陈旧武装）。
  - `private func applyPowerProfileIfNeeded()`：
    - 构造 `PowerConditions(tier: presenceTierPolicy.tier, thermalState: thermalState, isLowPowerModeEnabled: false, isPhotoFlowLocked: false, configuredGestureHz: 12.0, supportsReducedFaceTrackingRate: false, supportsReducedRenderRate: false)`（`isLowPowerModeEnabled` 留给 US4 T034，`supportsReducedFaceTrackingRate` 因 R2 未通过固定 `false`）。
    - `let profile = PowerProfileResolver.resolve(conditions)`
    - 计算 `let effectiveDimmed = profile.isDisplayDimmed && isAvatarScreenVisible && isSceneActive`（遵守 A-1）。
    - 计算 `let effectiveAwayBackground = profile.usesAwayBackground && isAvatarScreenVisible && isSceneActive`。
    - 手势频率下发：仅当 `lastAppliedPowerProfile?.gestureCeilingHz != profile.gestureCeilingHz || lastAppliedPowerProfile?.gestureScoutHz != profile.gestureScoutHz` 时调用 `perceptionSource?.setGestureRates(ceilingHz: profile.gestureCeilingHz, scoutHz: profile.gestureScoutHz)`。
    - 亮度下发：仅当 `lastAppliedPowerProfile?.isDisplayDimmed != effectiveDimmed`（或 `effectiveDimmed` 与控制器请求态不一致）时调用 `brightnessController.setDimmed(effectiveDimmed)`。
    - 背景更新：仅当 `usesAwayBackground != effectiveAwayBackground` 时写 `usesAwayBackground = effectiveAwayBackground`。
    - 更新 `lastAppliedPowerProfile = PowerProfile(gestureCeilingHz: profile.gestureCeilingHz, gestureScoutHz: profile.gestureScoutHz, faceTrackingRate: profile.faceTrackingRate, renderRate: profile.renderRate, isDisplayDimmed: effectiveDimmed, usesAwayBackground: effectiveAwayBackground)`。
- **既有调用点精确接线**：
  1. `handleIncomingFeatures(_ features:)`（`L984`）：
     - 在调用 `evaluatePresenceTier` 之前，若 `features.gesture != nil` 先调用 `recordPresenceEvent(.gesture)`（记录手势瞬时事件并清除 `wakeLatencyTracker`）。
     - 在调用 `presenceTierPolicy.update` 之前，调用 `wakeLatencyTracker.observeFaceFrame(isFaceTracked: features.isFaceTracked, tier: presenceTierPolicy.tier, at: features.timestamp)`（使用真实帧采集时间戳）。
     - 调用 `evaluatePresenceTier(isFaceTracked: features.isFaceTracked, at: clock.now.timeIntervalSinceReferenceDate)`。
  2. 对话事件与诊断流：
     - 在 `enqueueConversationItem(_ item:)`（`L1674`）入口同步更新在场对话标志（不等待异步状态机队列）：
       - `.event(.userSpeechStarted)`：`isEventUserTurnActive = true` 并调用 `recordPresenceEvent(.userSpeechStarted)`
       - `.event(.assistantSpeechStarted)`：`isEventAssistantSpeaking = true` 并 `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`
       - `.event(.assistantSpeechEnded)`, `.event(.assistantSpeechInterrupted)`：`isEventAssistantSpeaking = false`; `isEventUserTurnActive = false`; `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`
       - `.reset`：`isEventAssistantSpeaking = false`; `isEventUserTurnActive = false`; `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`
     - 在 `conversationDiagnosticsTask`（`L1451-1458`）收到 `snapshot` 时：
       - 若 `lastObservedTurnPhase != .idle && snapshot.turnPhase == .idle`：清零 `isEventAssistantSpeaking = false`、`isEventUserTurnActive = false`。
       - 若 `snapshot.turnPhase != lastObservedTurnPhase`：更新 `lastObservedTurnPhase = snapshot.turnPhase` 并 `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`。
     - 在 `detachAndBeginConversationStop`（`L1232`）和 `resetConversationState`（`L1823`）：清零 `isEventAssistantSpeaking = false`、`isEventUserTurnActive = false`、`lastObservedTurnPhase = .idle`。
  3. `tick()` 1 Hz 兜底求值（A-5，`L2134`）：
     - 在 `tick()` 末尾，若 `!freezeIdle && isAvatarScreenVisible && isSceneActive && (lastPresenceEvaluatedAt == nil || now - lastPresenceEvaluatedAt! >= 1.0)`：
       - 调用 `evaluatePresenceTier(isFaceTracked: perceptionTask != nil ? isFaceTracked : false, at: now)`。
  4. 生命周期与 A-1 亮度恢复顺序 + 台账微调：
     - `handleScreenAppear()`（`L942`）：`isAvatarScreenVisible = true`；若 `!wasVisible` 则 `presenceTierPolicy.reset(at: now)`、`lastPresenceEvaluatedAt = now`、`lastAppliedPowerProfile = nil`；若 `isSceneActive` 则 `brightnessController.attachIfNeeded()`；调用 `applyPowerProfileIfNeeded()`。
     - `startPerception()`（`L406`）：`try await source.start()` 成功且通过 generation 校验后，若 `isSceneActive` 置 `setIdleTimerDisabled(true)` 并置 `lastAppliedPowerProfile = nil` + `brightnessController.attachIfNeeded()` + `applyPowerProfileIfNeeded()`（确保刚启动的感知源立即拿到当前 `PowerProfile`）。
     - `handleScreenDisappear()`（`L952`）：**第一步（A-1）** `isAvatarScreenVisible = false`，`wakeLatencyTracker.reset()`；若 `!isDebugPanelPresented` 则调用 `brightnessController.restoreAndDetach()`（再执行 `stopPerception()` 与对话停止），否则调用 `brightnessController.restoreImmediately()`（保留 `userBrightness` 供调试面板显示）；清零 `usesAwayBackground = false`、`lastAppliedPowerProfile = nil`。
     - `stopPerception()`（`L434`）：先调用 `brightnessController.restoreImmediately()`，清空 `lastAppliedPowerProfile = nil`，其余清理照旧。
     - `handleBackground()`（`L479`）：**第一步（A-1）** 调用 `brightnessController.restoreAndDetach()`，重置 `wakeLatencyTracker.reset()`、`presenceTierPolicy.reset(at: now)`、`isEventAssistantSpeaking = false`、`isEventUserTurnActive = false`、`lastObservedTurnPhase = .idle`、`usesAwayBackground = false`、`lastAppliedPowerProfile = nil`，再执行既有后台停对话与状态清理。
     - `handleForeground()`（`L536`）：`sceneLifecycle.enterForeground()` 后重置 `presenceTierPolicy.reset(at: now)`、`wakeLatencyTracker.reset()`、`lastAppliedPowerProfile = nil`；若 `isAvatarScreenVisible && isSceneActive` 立即 `brightnessController.attachIfNeeded()` 并 `applyPowerProfileIfNeeded()`；执行既有恢复后，**末尾落地台账非阻断项**：`if isDebugPanelPresented && isSceneActive { startPowerDiagnosticsPolling() }`，并再次校验若 `isAvatarScreenVisible && isSceneActive` 则 `applyPowerProfileIfNeeded()`。
     - `setDebugPanelPresented(_ presented:)`（`L553`）：更新 `isDebugPanelPresented = presented` 后立即调用 `evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)`（使面板打开即刻切回 `present`、关闭即刻恢复倒计时）。
     - `clearMetrics()`（`L1086`）：增补 `wakeLatencyTracker.reset()`。
  5. `onFirstRestoreWrite` 回调：
     - `brightnessController.onFirstRestoreWrite = { [weak self] writeTime in guard let self else { return }; if let sample = self.wakeLatencyTracker.observeFirstRestoreWrite(at: writeTime) { self.latencyRecorder.record(sample, metric: "M_wake") } }`。

#### 5.5 `AvatarScreen` View 层（`App/MiniMate/Screens/AvatarScreen.swift`）
- **触摸唤醒（T022）**：
  - 新增 `@GestureState private var isScreenTouchActive = false`。
  - 在 `RealityView { ... }.background(backgroundColor).ignoresSafeArea()` 后附加：
    ```swift
    .simultaneousGesture(
        DragGesture(minimumDistance: 0)
            .updating($isScreenTouchActive) { _, state, _ in
                state = true
            }
    )
    .onChange(of: isScreenTouchActive) { wasActive, isActive in
        if !wasActive && isActive {
            scene.recordTouchPresence()
        }
    }
    ```
  - 说明：`@GestureState` 在手指抬起或系统取消手势时必然自动回 `false`，保证每次按下仅触发 1 次 `recordTouchPresence()`（零 120 Hz 刷屏），且不拦截导航栏按钮、调试面板按钮和浮层控件。
- **D3 背景平滑过渡（T022）**：
  - 新增 `@State private var isShowingAwayBackground = false`。
  - 在 `.onAppear` 同步 `isShowingAwayBackground = scene.usesAwayBackground`（无动画）；附加：
    ```swift
    .onChange(of: scene.usesAwayBackground) { _, isAway in
        let duration = isAway
            ? BrightnessTransitionParams.defaultDimDuration
            : BrightnessTransitionParams.defaultRestoreDuration
        withAnimation(.linear(duration: duration)) {
            isShowingAwayBackground = isAway
        }
    }
    ```
  - `backgroundColor` 计算（`L2546-2555`）：
    - `debugBackgroundPreview == .dark` → `Color(red: 0.10, green: 0.11, blue: 0.13)`
    - `debugBackgroundPreview == .nearBlack` → `Color(red: 0.03, green: 0.03, blue: 0.04)`
    - `debugBackgroundPreview == .normal`：
      - `isShowingAwayBackground == true`：`colorScheme == .dark ? Color(red: 0.03, green: 0.03, blue: 0.04) : Color(red: 0.10, green: 0.11, blue: 0.13)`
      - `isShowingAwayBackground == false`：`colorScheme == .dark ? Color(red: 0.10, green: 0.10, blue: 0.10) : Color(red: 0.94, green: 0.95, blue: 0.97)`

#### 5.6 `AvatarDebugPanel` 观测、滑块与 `M_wake` 展示导出（`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`）
- **“能耗与在场（008）”分区（T025，替代 `L280-301`）**：
  - 档位：`present（在场）` / `away（无人）`
  - 距进入无人档：
    - `remaining != nil` → `formatClockDuration(remaining)`
    - `presenceTier == .away` → `"已进入无人档"`
    - 否则 → `"冻结中（关闭后按 \(formatClockDuration(d.awayTimeoutSeconds)) 计时）"`
  - 亮度（原值 / 当前值）：`原值 \(orig) / 当前 \(curr)` + 若 `d.isBrightnessSuspendedByUser` 追加 `（用户覆盖）`
  - 手势采样率（上限 / 巡检 / 当前）：`String(format: "上限 %.0f / 巡检 %.0f / 当前 %.0f Hz", d.gestureCeilingHz, d.gestureScoutHz, d.gestureRateHz)`（若 `d.gestureRateHz <= 0` 显示 `当前 0 Hz（已暂停）`）
  - 人脸追踪帧率：`d.faceTrackingFPS.map { "\($0) fps" } ?? "—"`（副标题或同行注明默认 60 fps）
  - 低电量模式：`开` / `关`
  - 热状态：`nominal` / `fair` / `serious` / `critical`
  - **无人判定时长滑块**：
    - `Slider(value: Binding(get: { scene.awayTimeoutSeconds }, set: { scene.setAwayTimeoutSeconds($0) }), in: 10.0...600.0, step: 10.0)`
    - 标题右侧实时显示 `formatClockDuration(scene.awayTimeoutSeconds)`（默认 `02:00`）。
  - 保留“背景预览（R6 测量用）”分段选择器；移除 `NavigationLink("US2 前置调研（R2 / R3）")`（按 1A）。
- **“指标”分区（T026，`L497-523`）**：
  - 分区标题改为 `"指标（M_track / M_reflex / M_feedback / M_wake）"`。
  - 新增 `let wakeCount = scene.latencyRecorder.count(for: "M_wake")` 及 3 行展示：`M_wake 样本数`、`M_wake p50`、`M_wake p90`（复用 `formatMilliseconds`）。
  - 导出与清空按钮条件更新为 `if trackCount > 0 || reflexCount > 0 || feedbackCount > 0 || wakeCount > 0`；`scene.metricsCSV()` 复用 `latencyRecorder.csv()` 自动导出 `M_wake`。

#### 5.7 R2 / R3 临时探测清理清单（1A）
- 删除 4 个文件：`FaceTrackingR2Probe.swift`、`FaceTrackingR2ProbeTests.swift`、`BrightnessR3Probe.swift`、`PowerResearchProbeView.swift`。
- `ARKitPerceptionSource.swift`：删除 `MutableState.probeVideoFormatIndex`（`L48`）、`MutableState.r2SwitchTracker`（`L49`）、`MARK: - 008 R2 临时探测（T018）` 整段（`L144-252`）、`start()`/`stop()` 中的清理赋值（`L355-356, 397-398`）、`handleFrame` 中 `r2SwitchTracker?.observeFrame`（`L476`）、`handleSessionWasInterrupted` 中 `r2SwitchTracker?.observeSessionInterruption()`（`L669`）、`handleSessionInterruptionEnded` 中 `probeIndex` 读取（`L695-699` 恢复为直接调用 `Self.makeConfiguration()`），将 `makeConfiguration(videoFormatIndex:)`（`L793-804`）恢复无参 `makeConfiguration()`。保留 `currentFaceTrackingFramesPerSecond`（`L140`）。
- `AvatarScreen.swift`：删除 `R2FormatOverrideMode`、`r2*` 全部属性与 `brightnessR3Probe`（`L133-152`）、`stopPerception`/`handleBackground` 中 R2/R3 临时清理（`L436-440, 481-484`）、`MARK: - 008 US2 前置调研（R2 临时探测控制）` 整段（`L622-845`）。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：测试先行 —— `BrightnessTransitionCoordinator` 纯逻辑与单测（T020 纯逻辑内核）**
  - 改动文件：新增 `Packages/MiniMateKit/Tests/MMCoreTests/BrightnessTransitionCoordinatorTests.swift`，再新增 `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessTransitionCoordinator.swift`。
  - 改动要点：严格按 §5.1 实现并覆盖 §7.1 中 `BrightnessTransitionCoordinatorTests` 全部场景（特别验证 R3 实测的 30 Hz 滞后偏差 `0.0222` 不误判、收尾 `0.25 s` 宽限窗、包络外 `0.80` 即时穿透、`willResignActive` + 控制中心改亮度 + `didBecomeActive` 全路径）。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter BrightnessTransitionCoordinatorTests
    ```

- **Step 2：测试先行 —— `WakeLatencyTracker` 纯逻辑与单测（T026 纯逻辑内核）**
  - 改动文件：新增 `Packages/MiniMateKit/Tests/MMCoreTests/WakeLatencyTrackerTests.swift`，再新增 `Packages/MiniMateKit/Sources/MMCore/Power/WakeLatencyTracker.swift`。
  - 改动要点：严格按 §5.2 实现并覆盖 §7.1 中 `WakeLatencyTrackerTests` 全部场景，补充 `LatencyRecorder` 记录 `"M_wake"` 与 `csv()` 导出集成断言。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter "WakeLatencyTrackerTests|LatencyRecorderTests"
    ```

- **Step 3：新增 iOS `ScreenBrightnessController`（T020 App 层）**
  - 改动文件：新增 `App/MiniMate/Power/ScreenBrightnessController.swift`。
  - 改动要点：迁入 `WindowSceneScreenResolver` 与 `NotificationObserverBag`（先确保不与待删的 `BrightnessR3Probe.swift` 重名冲突，可在 Step 3 同步删除 `BrightnessR3Probe.swift` 或紧接 Step 7 前完成）；按 §5.3 实现附着、≤ 30 Hz 过渡 `Task`（带 `rampGeneration` 取消守卫）、亮度/前后台通知监听与 `onFirstRestoreWrite` 回调；零 `UIScreen.main`。
  - 最小验证命令：与 Step 4–7 完成后统一运行 `xcodebuild` iOS Simulator 编译（单步先检查文件内零 `UIScreen.main` 出现）。

- **Step 4：清理 R2 / R3 临时探测文件与钩子（1A）**
  - 改动文件：删除 `FaceTrackingR2Probe.swift`、`FaceTrackingR2ProbeTests.swift`、`BrightnessR3Probe.swift`、`PowerResearchProbeView.swift`；清理 `ARKitPerceptionSource.swift`、`AvatarScreen.swift`、`AvatarDebugPanel.swift` 中对应引用（按 §5.7）。
  - 改动要点：保持 `ARKitPerceptionSource.currentFaceTrackingFramesPerSecond` 完好；确认全仓无残余 `FaceTrackingR2Probe` / `BrightnessR3Probe` / `PowerResearchProbeView` 引用。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && swift test --filter MMPerceptionTests
    ```

- **Step 5：`AvatarScene` 接入 `PresenceTierPolicy`、`PowerProfile`、`ScreenBrightnessController`、`WakeLatencyTracker` 与台账守卫（T021 / T023 / T026）**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`。
  - 改动要点：按 §5.4 接入全部在场信号（人脸、手势、触摸、对话事件 + `turnPhase` 跳变归零、调试面板）、`tick()` 1 Hz 兜底、档案去重下发、全路径先恢复亮度再清理（A-1）、`handleForeground()` 末尾 `&& isSceneActive` 守卫、`PowerDiagnostics` 字段扩充与 `M_wake` 记录。
  - 最小验证命令：见 Step 6 后立即编译验证。

- **Step 6：`AvatarScreen` 触摸唤醒 / D3 背景过渡（T022）与 `AvatarDebugPanel` 观测 / 滑块 / `M_wake` 展示（T025 / T026）**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`。
  - 改动要点：按 §5.5 接入 `@GestureState` 触摸监听与 `isShowingAwayBackground` 3.0 s / 0.3 s 线性过渡；按 §5.6 补全“能耗与在场（008）”分区、10–600 s 步长 10 s 滑块与指标区 `M_wake` 展示导出。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 7：全量回归与门禁校验**
  - 执行 §7.2 全部门禁命令（Package 全量单测、iOS 模块编译、App Debug/Release Simulator 编译、静态红线扫描、`git status` 检查）。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 正例 | 3.0 s 调暗过渡（`0.50 → 0.20` @ 30 Hz）与 0.3 s 恢复过渡（`0.20 → 0.50` @ 30 Hz） | 调暗首步立即输出 `abs(step.brightness - (0.50 - 0.30/90.0)) < 1e-6`、`isFinished == false`、`isFirstRestoreWrite == false`、`hasUnrestoredDim == true`；`t + 3.0` 末步精确 `== 0.20`、`isFinished == true`；恢复首步立即输出 `abs(step.brightness - (0.20 + 0.30/9.0)) < 1e-6`、`isFirstRestoreWrite == true`；后续步 `isFirstRestoreWrite == false`；`t + 0.3` 末步精确 `== 0.50`、`isFinished == true`、`hasUnrestoredDim == false` |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 正例（R3 回归） | 30 Hz 9 步恢复过渡期间模拟 R3 滞后通知（偏差 `0.0222 > 0.02`）与结束后 `0.10 s` 尾通知 | 每条包络内滞后通知 `observeSystemBrightness` 均返回 `false`；`session.isSuspendedByUser == false`、`session.userBrightness == 0.50`、`isRampActive` 不被误取消 |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 正例 | 无人档稳态 `0.20` 下 `willResignActive` 同步恢复 → 控制中心拖到 `0.80` → `didBecomeActive` | `restoreImmediately` 返回 `0.50` 且 `hasUnrestoredDim == false`；`t + 0.007` 自触发 `0.50` 通知返回 `false`；随后 `0.80` 通知（包络外）立即返回 `true`、`session.userBrightness == 0.80`、`session.isSuspendedByUser == true`；`resumeAfterResignActive` 返回 `nil`；再次 `setDimmed(false)` 返回 `nil`；新周期 `setDimmed(true)`（需先经历 `setDimmed(false)`）后解除挂起并向 `0.32` 调暗 |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 正例 | 无人档 `willResignActive` 恢复 `0.50` → 未改亮度 → `didBecomeActive` | `resumeAfterResignActive` 返回非 nil 调暗首步、`hasUnrestoredDim == true`、目标向 `0.20` 推进 |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 边界 | 控制中心拖至包络内值 `0.35`（超过 `0.25 s` 宽限窗后）；低亮度 `0.05 < dimFloor`；过渡中途反相打断 | `t + 0.30` 收到 `0.35` 返回 `true` 且 `session.userBrightness == 0.35`、`isSuspendedByUser == true`；`userBrightness == 0.05` 时 `setDimmed(true)` 返回 `nil`、`restoreImmediately` 返回 `nil`；调暗中途在 `0.35` 被 `setDimmed(false)` 打断时，恢复过渡首步从 `0.35` 向上推进且 `isFirstRestoreWrite == true` |
| `MMCoreTests/BrightnessTransitionCoordinatorTests.swift` | 异常反例 | 非有限参数/时间戳/亮度值（`.nan`/`.infinity`）；从未调暗时调用 `restoreImmediately`；已恢复完成后再调用 `restoreImmediately` | 参数消毒回默认值、`stepHz` 夹紧 `<= 30`；非有限输入返回 `nil`/`false` 且不污染 `userBrightness`；未调暗或已恢复完成时 `restoreImmediately` 返回 `nil`（不覆盖自动亮度） |
| `MMCoreTests/WakeLatencyTrackerTests.swift` | 正例 | `away` 下连续 6 帧人脸追踪后在 `t0 + 0.118` 写入首次恢复亮度，并记入 `LatencyRecorder` | `observeFaceFrame` 保持首帧 `t0`；`observeFirstRestoreWrite(at: t0 + 0.118)` 返回 `abs(sample - 0.118) < 1e-9` 且 `pendingStartedAt == nil`；再次调用返回 `nil`；写入 `LatencyRecorder(metric: "M_wake")` 后 `csv()` 含 `"M_wake,118.0,118.0,1"` |
| `MMCoreTests/WakeLatencyTrackerTests.swift` | 边界 | `away` 下人脸中断后重现（PT-5）；`present` 态收到人脸帧 | 丢脸后 `pendingStartedAt == nil`，重现后以新时间戳 `t2` 计算时延；`present` 态调用 `observeFaceFrame` 保持 `pendingStartedAt == nil` |
| `MMCoreTests/WakeLatencyTrackerTests.swift` | 异常反例 | 非人脸事件调用 `reset()`；超时 `>= 3.0 s`；时钟倒退 `< 0`；非有限时间戳 | 均返回 `nil` 且 `pendingStartedAt == nil`（非有限时间戳除外，忽略不破坏有效武装） |
| 既有全量 `MMCoreTests` / `MMPerceptionTests` 等 | 兼容回归 | 既有 `BrightnessSessionTests`、`PresenceTierPolicyTests`、`PowerProfileResolverTests`、`LatencyRecorderTests` 等全量套件 | 零改动既有测试断言，全部通过 |

#### 7.2 完整门禁命令清单
```bash
# 1. 新增目标单测（沙盒内须加缓存目录与 --disable-sandbox；本机终端可直接 swift test）
cd Packages/MiniMateKit && swift test --filter "BrightnessTransitionCoordinatorTests|WakeLatencyTrackerTests|BrightnessSessionTests|PresenceTierPolicyTests|PowerProfileResolverTests|LatencyRecorderTests"

# 2. 全量 SwiftPM 单测
cd Packages/MiniMateKit && swift test

# 3. 包内 iOS 条件编译验证（核验 ARKitPerceptionSource 清理后 iOS 分支零报错）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App iOS Simulator Debug 与 Release 无签名编译验证
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 静态红线扫描（确认零 UIScreen.main、零残余 R2/R3 引用）
git grep -n "UIScreen\.main" -- App Packages/MiniMateKit/Sources || true
git grep -nE "FaceTrackingR2Probe|BrightnessR3Probe|PowerResearchProbeView" -- App Packages/MiniMateKit || true

# 6. 仓库状态检查
git status
```

#### 7.3 真机验收指引（T027，代码复审通过后由用户执行）
- 真机 Release 构建安装后，按 `specs/008-always-on-power/quickstart.md` 第二、三节逐项验证：
  1. 调试面板“能耗与在场（008）”核对全部字段与 10–600 s 滑块（默认 02:00）；
  2. 调至 10 s，验证无人 3 s 变暗/深色背景/待机不熄屏、人脸/触摸/手势/说话立即唤醒、助手说话期间不入无人档、控制中心调 80% 后不覆盖；
  3. SC-007 亮度恢复各 5 次（切设置页离页、切后台、锁屏解锁、在场↔无人往返）；
  4. 采集 ≥ 20 次人脸唤醒 `M_wake`，核对 p50 < 300 ms、p90 < 500 ms 并导出 CSV；
  5. 确认是否需微调 D3 默认值，并将实测结论写入 `specs/008-always-on-power/research.md` 后进入收口。

---

### 8. 项目附加产出要求
- **待用户明确确认验收进入收口时一并更新**（实施与复审阶段先不改）：
  1. `specs/008-always-on-power/tasks.md`：勾选 T020–T023、T025–T027，并在 T024 行尾标注按 R2 门禁跳过；
  2. `specs/008-always-on-power/research.md`：回写 T027 真机实测 `M_wake` p50/p90、SC-007 恢复率与 D3 最终参数；
  3. `docs/CODEBASE_MAP.md`：更新 `App/MiniMate/`（新增 `Power/ScreenBrightnessController.swift`、移除 R2/R3 探测页）、`MMCore/Power/`（增补 `BrightnessTransitionCoordinator`、`WakeLatencyTracker`）、`MMPerception`（移除 R2 临时探测）；
  4. `docs/HANDOFF_LEDGER.md`：删除已落地的 `[008-phase1-3] handleForeground && isSceneActive` 遗留待办，并在近期关键契约变更新增 `[008-phase4-us2]` 条目。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、只读或隔离红线；
  5. 实测发现新的第三方库或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 2 标准档复审一致通过（阻断项 = 0），零修改指纹核验一致。
- **执行通道**：
  - 实施：隔离单节点 `implementer-us2`（Gemini 4 Neon Medium，因改动规模与会话隔离触发）— 已回收。
  - 复审：隔离单节点只读 `reviewer-us2`（Gemini 4 Neon High，标准档）— 已回收。
- **每轮问题与处置**：
  - Round 1：抓出 2 项阻断（[B1] `.inactive -> .active` 经 `handleForeground()` 无条件重置在场档位导致控制中心改亮度后被重压暗；[B2] `BrightnessTransitionCoordinator.startRamp` 零差值早退未封顶 `guardWindow.expiresAt = .infinity`）及 2 项小建议（[N1] 非 ARKit 手势率口径、[N2] 多屏通知过滤），均由 `@implementer-us2` 根因修复并补 1 条确定性回归测试；[N3] `present` 态二次手调面板短暂显示“用户覆盖”标签留作后续观察（不影响功能）。
  - Round 2：[B1]/[B2]/[N1]/[N2] 全部复核根治，阻断项 = 0，通过。
- **最终门禁实测（基于最终代码）**：
  - 目标单测：`44/44`（`6 suites`，含新增 10 条 US2 纯逻辑测试）。
  - 全量单测：`720/720`（`78 suites`，719 - 9 删 R2 + 10 新 US2；实施员与审查员双验证）。
  - 编译：`MMCore` / `MMPerception` iOS 与 `MiniMate` App Debug/Release（`generic/platform=iOS Simulator`）均 `BUILD SUCCEEDED`；`UIScreen.main` 与 R2/R3 临时符号零残留。
- **待办**：待用户在真机（iOS 27.2.1，Release）执行 T027（quickstart 第三节、SC-004 `M_wake`、SC-007 亮度恢复）后回写 `specs/008-always-on-power/research.md` 并验收收口。
