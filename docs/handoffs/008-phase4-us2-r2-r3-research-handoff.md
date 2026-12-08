# 008-always-on-power Phase 4 US2 前置调研（T018 R2 + T019 R3）执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `2221412`
- **关键基线**：008 Phase 1–3（T001–T017）已验收收口，全量单测基线 **710/710（76 suites）**；本机工具链 Apple Swift 6.4 / `iPhoneOS27.0.sdk` / `iPhoneSimulator27.0.sdk`；参考真机 iPhone 16 Pro Max（iOS 26+/27.2.1）
- **拍板决议摘要**：2026-12-07 用户全选推荐项 1A 2A 3A——`AvatarDebugPanel` 推入独立 `PowerResearchProbeView`（Debug/Release 均可用）；R2 隔离在 `FaceTrackingR2Probe.swift` 与 `ARKitPerceptionSource` 临时探测方法（不覆写生产 `setFaceTrackingRate`）；R3-4 仅点击写入测试暗度时落临时 `UserDefaults` 检查点并支持一键清除。

> **红线声明**
> - 完整继承 `AGENTS.md` 红线：不引入第三方依赖；Swift 6 严格并发；纯逻辑先写测试（Swift Testing）；**隐私红线**：开发/调试期间严禁读取用户配置的其他模型厂商任何信息，严禁打开 `MMConversation/Realtime`、`TTS`、`Registry` 目录；严禁将密钥写入仓库/日志/测试夹具；`Assets/voice-samples/`、`docs/handoffs/` 历史文件只读保护。
> - 设计阶段仅创建本执行单；实施完成且经 `task-review-loop` 闭环后、**未经用户真机实测与明确确认验收，不得勾选 `tasks.md`、不得提前向 `research.md` 写入编造数据、不得 `git commit`、不得 `git push`**。
> - 探测能力默认完全静默，未手动点击按钮时零运行行为变化、零通知订阅、零持久化写入。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：交付 `specs/008-always-on-power/tasks.md` Phase 4 前置调研 **T018（R2：ARKit `supportedVideoFormats` 枚举、30 fps ↔ 默认格式 20 次切换追踪中断统计与 30 fps 下 `M_track` 采集辅助）** 与 **T019（R3：iOS 26+ `windowScene.screen.brightness` 读写、`brightnessDidChangeNotification` 自触发与 30 Hz 过渡滞后核验、切后台/锁屏/强杀系统恢复行为与自动亮度交互监测）** 的轻量探测工具与纯逻辑单测，为真机实测回写 `specs/008-always-on-power/research.md` 提供可导出的定量证据。
- **选择理由**：沿用主会话已定题范围——R2 决定是否实施 T024（门禁：存在 30 fps 格式且切换中断 ≤ 500 ms），R3 决定 T020 `ScreenBrightnessController` 的通知过滤与生命周期恢复策略；前置依赖已核验满足（`main @ 2221412` 干净，T001–T017 已合入，`MMCore.BrightnessSession`、`MMCore.LatencyRecorder`、`ARKitPerceptionSource.currentFaceTrackingFramesPerSecond` 与 `AvatarDebugPanel`「能耗与在场（008）」分区均已就位）。
- **摸底关键发现**：
  1. **`session.run(config, options: [])` 的“旧帧滑过”测量陷阱**：在 `sessionQueue` 调用 `session.run` 切换格式后，底层相机管线异步重配前仍可能有 1–2 帧旧流 `ARFrame` 滑过；若只测“调用后首帧到达时间”会误报 ~10 ms 假短中断并漏掉随后的真实硬件停顿。因此 R2 必须改为在每次切换后的 1.5 s 稳态观测窗口内统计**连续 `isFaceTracked == true` 帧的最大时间间隔（含尾段无帧超时兜底）**，并在窗口后半段计算实测 FPS 验证硬件是否真正降到 ~30 fps。
  2. **R2 `M_track` 采集与 Release 构建约束**：`AvatarScreen.swift:207-209` 的 `canMeasureTrackLatency` 要求 `!isDebugPanelPresented`（且推入调试面板时 `RealityView.tick()` 暂停），因此 R2 需要“30 fps 手动保持开关”，允许用户在面板切到 30 fps 后**退回 `AvatarScreen`** 采集 `M_track`；同时 `AvatarDebugPanel.swift` 全文件无 `#if DEBUG` 隔离，008 基线与 `M_track` 均按 **Release** 构建实测，探测入口须与 R6 预览一致在 Release 可用。
  3. **R3 30 Hz 过渡通知滞后风险（直接影响 T020）**：`UIScreen.main` 在 `iPhoneOS27.0.sdk` 已正式标 `API_DEPRECATED(ios(2.0, 26.0))`；若 App 以 30 Hz 写入 0.3 s 唤醒亮度过渡时，`UIScreen.brightnessDidChangeNotification` 存在 1–2 帧异步滞后，携带旧亮度回调给 `BrightnessSession.observeSystemBrightness` 时偏差可能超过 `overrideTolerance = 0.02` 而**误判为用户手动覆盖**。R3-1 自动脚本直接用真实 `MMCore.BrightnessSession` 跑一次 9 步 @ 30 Hz 模拟过渡，可在 T020 开工前实测验证是否存在该陷阱。

### 2. 待用户拍板的决策清单

1. **R2/R3 探测入口的构建可见性与挂载位置**
   - **1A（推荐）**：在 `AvatarDebugPanel` 的「能耗与在场（008）」分区加 1 条 `NavigationLink("US2 前置调研（R2 / R3）")` 推入独立子页 `PowerResearchProbeView`；**Debug 与 Release 均可用**（与同分区 R6 背景预览、SC-006 压测一致），未打开/未点按钮时零开销。
   - **1B**：用 `#if DEBUG` 仅在 Debug 构建开放该入口。*差量：若选 1B，需对下篇 §4.1、§5.4、§6 Step 5 的 `PowerResearchProbeView`、`BrightnessR3Probe`、`AvatarScene` 桥接属性及 `AvatarDebugPanel` 入口统一包裹 `#if DEBUG`，并在 §7.2 增加 Release 构建不含探测 UI 的校验。*

2. **R2 在 `ARKitPerceptionSource` 中的隔离方式（严守 T024 门禁）**
   - **2A（推荐）**：在 `MMPerception` 新增纯逻辑 `FaceTrackingR2Probe.swift`（格式信息、30 fps 确定性选择器、切换中断窗口状态机、复用 `LatencyRecorder` 的 20 次报告与门禁评估，单测先行），在 `ARKitPerceptionSource.swift` 仅增加明确标注的 `R2 临时探测` 方法，**本单不覆写生产 `PerceptionSource.setFaceTrackingRate(_:)`**（留给 T024 在 R2 门禁通过后正式晋升，不通过时可干净删除临时探测）。
   - **2B**：本单直接在 `ARKitPerceptionSource` 覆写生产 `setFaceTrackingRate(_:)` 并在探测页调用。*差量：若选 2B，需将下篇 §5.2 的 `applyProbeVideoFormat` 合并为 `setFaceTrackingRate(_:)` 覆写，并同步调整 §6 Step 2 与 §7.1 回归测试。*

3. **R3-4（强杀 App 系统亮度恢复检测）是否使用临时 `UserDefaults` 检查点**
   - **3A（推荐）**：仅在用户显式点击 R3「写入测试暗度并开始监测」时，写入 1 条临时 `UserDefaults` 键（`minimate.debug.r3_brightness_probe_checkpoint`，记录写入前原亮度、测试暗度、时间戳），强杀重开进入 R3 页后自动对比重启后亮度并提示系统是否恢复；点击「恢复原亮度 / 清空检查点」立即删除。
   - **3B**：完全不写 `UserDefaults`，强杀重开后由用户人工对照页面实时亮度读数记录。*差量：若选 3B，需移除下篇 §5.3 中 `BrightnessR3Checkpoint` 与 `UserDefaults` 读写代码、§6 Step 3 对应项及 §5.4 的检查点提示卡片。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点
| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ARKitPerceptionSource.MutableState` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:22-48` | 锁保护内部状态；已有 `faceTrackingFramesPerSecond: Int`（:47）、`isFaceCurrentlyTracked`（:44）、`isInterrupted`（:31）、`isRunning`（:32） |
| `ARKitPerceptionSource.sessionQueue` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:52` | `ARSession.delegateQueue` 串行队列；所有 `ARSession.run` 格式切换必须派发到此队列与 `handleFrame` 串行化 |
| `ARKitPerceptionSource.handleFrame` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:297-363` | 第 299 行已取单调时钟 `uptime = ProcessInfo.processInfo.systemUptime`；第 359 行在 `state.withLock` 内已判定 `extractedFace != nil`，可直接零额外开销喂给 R2 追踪器 |
| `ARKitPerceptionSource.handleSessionWasInterrupted` / `Ended` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:547-604` | 中断时通知 R2 追踪器；中断恢复时（:577）调用 `makeConfiguration` 须尊重当前活跃的 `probeVideoFormatIndex` |
| `ARKitPerceptionSource.makeConfiguration` | `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift:671-676` | 构建 `ARFaceTrackingConfiguration`（`isLightEstimationEnabled = false`、`maximumNumberOfTrackedFaces = 1`），可扩展可选 `videoFormatIndex: Int? = nil` |
| `PerceptionSource.setFaceTrackingRate` | `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift:21,29` | 已有默认空实现，且有 `PerceptionSourcePowerDefaultsTests.swift` 回归验证；**本单不覆写** |
| `LatencyRecorder` | `Packages/MiniMateKit/Sources/MMCore/Metrics/LatencyRecorder.swift:4-80` | 唯一百分位统计设施（`p50(for:)` / `p90(for:)` nearest-rank）；R2 报告必须复用，禁止手写百分位算法 |
| `BrightnessSession` | `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessSession.swift:19-74` | 已有完整纯逻辑与 BS-1–BS-7 测试；R3-1/R3-5 影子验证直接复用 |
| `AvatarScene.canMeasureTrackLatency` | `App/MiniMate/Screens/AvatarScreen.swift:207-209` | `currentStateKind == .attending && playingAction == nil && !isDebugPanelPresented`；决定 R2 的 30 fps `M_track` 须退回主界面采集 |
| `AvatarScene.stopPerception` / `handleBackground` / `handleForeground` / `handleScreenDisappear` | `App/MiniMate/Screens/AvatarScreen.swift:413-521,701-710` | 生命周期钩子：`handleBackground` 须取消 R2 压测，**严禁在 `handleBackground` 中恢复 R3 测试亮度**（否则遮蔽 R3-2/R3-3 系统行为）；`handleScreenDisappear`（`!isDebugPanelPresented`）与 `stopPerception` 须安全收尾 |
| `AvatarScene.refreshPowerDiagnostics` | `App/MiniMate/Screens/AvatarScreen.swift:540-573` | 第 544–546 行读取 `UIApplication.shared.connectedScenes`，可统一复用 `WindowSceneScreenResolver.activeScreen()` |
| `AvatarDebugPanel` 能耗与在场分区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:280-298` | 在分区末尾新增 1 条 `NavigationLink` 进入 `PowerResearchProbeView`，保持面板整洁 |
| `AvatarScreen` 推入调试面板 | `App/MiniMate/Screens/AvatarScreen.swift:2157-2173` | `navigationDestination(isPresented: $isShowingDebugPanel)` 推入 `AvatarDebugPanel`；再推入 `PowerResearchProbeView` 时 `isDebugPanelPresented` 维持 `true`、`perceptionSource` 不断流 |

#### 3.2 环境与第三方依赖实测陷阱
- **iOS 26/27 `UIScreen.main` 已弃用**：实测 `iPhoneOS27.0.sdk` `UIScreen.h:57` 标注 `API_DEPRECATED(..., ios(2.0, 26.0))` → **严禁使用 `UIScreen.main`**，必须通过 `WindowSceneScreenResolver.activeScreen()`（按 `.foregroundActive` → `.foregroundInactive` → `.first` 从 `UIApplication.shared.connectedScenes` 解析 `UIWindowScene.screen`）读写亮度。
- **`UIScreen.brightnessDidChangeNotification` 并发注解**：实测 `UIScreen.h:25` 标注 `NS_SWIFT_NONISOLATED`；通知回调在 `queue: .main` 注册时，Swift 6 仍要求闭包内以 `MainActor.assumeIsolated` 或显式 `Task { @MainActor in ... }` 访问 `@MainActor` 状态。注意：**为了准确区分同步自触发 vs 异步触发**，R3-1 的同步判定必须在 `queue: nil`（或同步标旗 + `MainActor.assumeIsolated` 当 `Thread.isMainThread`）下记录，避免 `Task { @MainActor in }` 把同步触发错误延迟成异步！
- **Swift 6 `@MainActor deinit` 禁区**：`BrightnessR3Probe` 为 `@MainActor`，其 `deinit` 不得访问 `@MainActor` 隔离存储属性 → 通知观察者 token 必须封装在独立非隔离 `final class NotificationObserverBag: @unchecked Sendable`（内部用 `OSAllocatedUnfairLock`）并在其 `deinit` 自动 `NotificationCenter.default.removeObserver`。
- **`ARFaceTrackingConfiguration.VideoFormat` 非 `Sendable`**：实测 `ARVideoFormat.h` 无 `Sendable` 声明且 `iPhoneSimulator27.0.sdk` 头文件同样包含全部属性（`framesPerSecond`、`imageResolution`、`captureDeviceType`、`isVideoHDRSupported`、`isRecommendedForHighResolutionFrameCapturing`）→ 严禁跨队列传递 `ARConfiguration.VideoFormat` 或 `ARFaceTrackingConfiguration`，必须在 `sessionQueue` 当场按索引取出并构建配置。
- **沙盒内 `swift test` 缓存路径**：沿用 `HANDOFF_LEDGER.md` 已知陷阱，沙盒内执行 `swift test` 须指定 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；普通终端直接 `swift test`。
- **Swift 6.4 `MMCore.Clock` 命名冲突**：引用时钟协议时须显式写 `any MMCore.Clock`。

---

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表
| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 新增（测试先行） | R2 纯逻辑完整确定性测试：30 fps 格式选择器、切换中断窗口状态机（含旧帧滑过、untracked 帧、尾段超时、时间倒退、系统中断）、20 次汇总与门禁判定、Markdown 导出 |
| `Packages/MiniMateKit/Sources/MMPerception/FaceTrackingR2Probe.swift` | 新增 | 跨平台纯逻辑 `FaceTrackingVideoFormatInfo`、`FaceTrackingVideoFormatSelector`、`FaceTrackingSwitchSample`、`FaceTrackingSwitchWindowTracker`、`FaceTrackingSwitchBenchmarkReport`（复用 `MMCore.LatencyRecorder`） |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改（增量） | 新增 `R2 临时探测` 钩子：`supportedFaceTrackingVideoFormats()`、`setR2SwitchTrackingEnabled(_:)`、`applyProbeVideoFormat(index:beginSwitchIndex:fromFPS:)`、`finishR2SwitchWindow(sawStateMachineLeave:)`，以及 `makeConfiguration(videoFormatIndex:)` 支持；未启用时零行为变化 |
| `App/MiniMate/Screens/Debug/BrightnessR3Probe.swift` | 新增 | `WindowSceneScreenResolver`（无 `UIScreen.main`）、`BrightnessR3Event`、`BrightnessR3AutomatedResult`、`BrightnessR3Checkpoint`、`BrightnessR3Probe`（R3-1 自动读写/自触发/30 Hz 过渡影子校验、R3-2–R3-5 生命周期与自动亮度事件日志、强杀检查点、Markdown 报告） |
| `App/MiniMate/Screens/Debug/PowerResearchProbeView.swift` | 新增 | 独立调试子页：R2 格式列表/20 次切换压测/30 fps `M_track` 采样控制/Markdown 导出 + R3-1 自动测试/R3-2–R3-5 生命周期监测/检查点展示/事件流/Markdown 导出 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改（轻量桥接） | 暴露 R2 探测状态与控制方法（`refreshR2VideoFormats`、`startR2SwitchBenchmark`、`cancelR2SwitchBenchmark`、`setR2ManualFormatMode`），持有 `brightnessR3Probe`，`refreshPowerDiagnostics` 复用 `WindowSceneScreenResolver`，在 `handleBackground` 取消 R2 压测（**不恢复 R3 亮度**），在 `stopPerception` / 离页时安全收尾 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 微调（+6 行） | 在 `Section("能耗与在场（008）")` 末尾增加 `NavigationLink("US2 前置调研（R2 / R3）")` 推入 `PowerResearchProbeView` |

#### 4.2 明确不做清单（Non-Goals）
- 严禁覆写 `ARKitPerceptionSource` 对协议 `PerceptionSource.setFaceTrackingRate(_:)` 的实现（留待 R2 通过后的 T024）。
- 严禁在本单实施 T020–T027 生产功能（不建 `ScreenBrightnessController`、不接 `PresenceTierPolicy`、不改 `PowerProfileResolver` 下发、不加“无人判定时长”滑块、不加 `M_wake` 指标、不改 `AvatarScreen` 背景过渡）。
- 严禁顺手改动 `AvatarScene.handleForeground()` 的 `isSceneActive` 守卫（留待 US2 正式接线）或其他非本单文件。
- 严禁修改 `specs/008-always-on-power/research.md`、`tasks.md`、`docs/CODEBASE_MAP.md`、`docs/HANDOFF_LEDGER.md`（均在用户真机实测验收并确认收口后统一回写）。
- 严禁触碰 `MMConversation/Realtime`、`TTS`、`Registry` 及任何厂商配置文件。

---

### 5. 精确接口与行为契约

#### 5.1 `FaceTrackingR2Probe`（`Packages/MiniMateKit/Sources/MMPerception/FaceTrackingR2Probe.swift`）

- **跨平台约束**：不加 `#if os(iOS)`，仅 `import Foundation` 与 `import MMCore`，可在 macOS `swift test` 全量测试。
- **核心类型与精确签名**：
  ```swift
  public struct FaceTrackingVideoFormatInfo: Sendable, Equatable, Identifiable {
      public let id: Int
      public let framesPerSecond: Int
      public let width: Int
      public let height: Int
      public let captureDeviceType: String
      public let isVideoHDRSupported: Bool
      public let isRecommendedForHighResolutionFrameCapturing: Bool
      public let isDefault: Bool

      public init(
          id: Int,
          framesPerSecond: Int,
          width: Int,
          height: Int,
          captureDeviceType: String,
          isVideoHDRSupported: Bool,
          isRecommendedForHighResolutionFrameCapturing: Bool,
          isDefault: Bool
      )

      public var pixelArea: Int { max(0, width) * max(0, height) }
      public var summaryLine: String { ... }
  }

  public enum FaceTrackingVideoFormatSelector {
      /// 返回首个 `isDefault == true` 的格式；若均非默认则返回 `formats.first`。
      public static func selectDefaultFormat(
          from formats: [FaceTrackingVideoFormatInfo]
      ) -> FaceTrackingVideoFormatInfo?

      /// 确定性挑选目标帧率（默认 30 fps）格式：
      /// 1. 仅保留 `framesPerSecond == targetFPS` 的候选；无则返回 `nil`。
      /// 2. 依次按：与默认格式 `captureDeviceType` 一致 > 与默认格式 `isVideoHDRSupported` 一致 >
      ///    `abs(pixelArea - defaultArea)` 更小 > `pixelArea` 更小 > `id` 更小 排序取首项。
      public static func selectReducedFormat(
          from formats: [FaceTrackingVideoFormatInfo],
          targetFPS: Int = 30
      ) -> FaceTrackingVideoFormatInfo?
  }

  public struct FaceTrackingSwitchSample: Sendable, Equatable, Identifiable {
      public let id: Int                          // 1-based 切换序号
      public let fromFPS: Int
      public let toFPS: Int
      public let maxTrackedGapSeconds: TimeInterval
      public let untrackedFrameCount: Int
      public let postSwitchFrameCount: Int
      public let measuredPostSwitchFPS: Double?
      public let timedOut: Bool
      public let sawSessionInterruption: Bool
      public let sawStateMachineLeave: Bool
  }

  public struct FaceTrackingSwitchWindowTracker: Sendable, Equatable {
      public private(set) var lastTrackedUptime: TimeInterval?
      public private(set) var isWindowActive: Bool

      public init()
      /// 喂入单调时间帧事件；忽略非有限时间或时间倒退（uptime < lastObservedUptime）。
      public mutating func observeFrame(at uptime: TimeInterval, isFaceTracked: Bool)
      /// 在活跃窗口内收到 ARSession 系统中断时打标。
      public mutating func observeSessionInterruption()
      /// 开启一次切换观测窗口，保留切前 `lastTrackedUptime` 以便桥接跨切换间隔。
      public mutating func beginSwitch(index: Int, fromFPS: Int, toFPS: Int, at uptime: TimeInterval)
      /// 结束当前切换观测窗口并产出样本；无活跃窗口时返回 nil。
      public mutating func finishSwitch(
          at endUptime: TimeInterval,
          sawStateMachineLeave: Bool = false
      ) -> FaceTrackingSwitchSample?
  }
  ```
- **`FaceTrackingSwitchWindowTracker` 精确计算口径**：
  1. **防旧帧遮蔽**：窗口内每收到一帧 `isFaceTracked == true`，计算 `gap = lastTrackedUptime.map { max(0, uptime - $0) } ?? max(0, uptime - switchStartedAt)`，取 `maxTrackedGapSeconds = max(maxTrackedGapSeconds, gap)`，随后刷新 `lastTrackedUptime = uptime` 与 `postSwitchTrackedCount += 1`。
  2. **防尾段静默假通过**：`finishSwitch(at: endUptime)` 中令 `safeEnd = max(endUptime, switchStartedAt)`、`settleDuration = safeEnd - switchStartedAt`、`halfPoint = switchStartedAt + settleDuration * 0.5`、`trailingGap = max(0, safeEnd - (lastTrackedUptime ?? switchStartedAt))`；当 `postSwitchTrackedCount == 0` 或（`lastTrackedUptime < halfPoint && trailingGap > 0.5`）时，判 `timedOut = true` 且 `finalMaxGap = max(maxTrackedGapSeconds, trailingGap)`。
  3. **实测后半段帧率**：过滤 `tailTimes = postSwitchFrameTimes.filter { $0 >= halfPoint }`；若 `tailTimes.count >= 2` 且 `span = tailTimes.last! - tailTimes.first! > 1e-6`，则 `measuredPostSwitchFPS = Double(tailTimes.count - 1) / span`，否则 `nil`。
- **`FaceTrackingSwitchBenchmarkReport` 精确契约**：
  ```swift
  public struct FaceTrackingSwitchBenchmarkReport: Sendable, Equatable {
      public let supportedFormats: [FaceTrackingVideoFormatInfo]
      public let defaultFormat: FaceTrackingVideoFormatInfo?
      public let reducedFormat: FaceTrackingVideoFormatInfo?
      public let samples: [FaceTrackingSwitchSample]
      public let maxAllowedInterruptionSeconds: TimeInterval
      public let requiredSwitchCount: Int
      public let p50InterruptionSeconds: TimeInterval?
      public let p90InterruptionSeconds: TimeInterval?
      public let maxInterruptionSeconds: TimeInterval?
      public let timedOutCount: Int
      public let totalUntrackedFrameCount: Int
      public let sessionInterruptionCount: Int
      public let stateMachineLeaveCount: Int
      public let avgMeasuredFPSReduced: Double?
      public let avgMeasuredFPSDefault: Double?
      public let gatePassed: Bool
      public let gateFailureReasons: [String]

      public static func evaluate(
          supportedFormats: [FaceTrackingVideoFormatInfo],
          samples: [FaceTrackingSwitchSample],
          maxAllowedInterruptionSeconds: TimeInterval = 0.5,
          requiredSwitchCount: Int = 20
      ) -> FaceTrackingSwitchBenchmarkReport

      public func summaryMarkdown(
          trackLatencyCount: Int = 0,
          trackP50Seconds: TimeInterval? = nil,
          trackP90Seconds: TimeInterval? = nil
      ) -> String
  }
  ```
  - **复用约束**：`p50InterruptionSeconds` / `p90InterruptionSeconds` **必须**通过新建局部 `var recorder = LatencyRecorder()` 逐条 `recorder.record(sample.maxTrackedGapSeconds, metric: "R2_switch_gap")` 后调用 `recorder.p50(for:)` / `recorder.p90(for:)` 计算，禁止重复实现百分位逻辑。
  - **门禁判定口径（对齐 `research.md:86`）**：`gatePassed == true` 当且仅当 `gateFailureReasons.isEmpty`，逐项检查：
    1. `reducedFormat != nil`（否则追加原因 `"未发现 30 fps 支持格式"`）；
    2. `samples.count >= requiredSwitchCount`（否则追加原因 `"有效切换样本不足（\(samples.count)/\(requiredSwitchCount)）"`）；
    3. `timedOutCount == 0`（否则追加原因 `"存在 \(timedOutCount) 次切换追踪超时未恢复"`）；
    4. `sessionInterruptionCount == 0`（否则追加原因 `"切换触发了 \(sessionInterruptionCount) 次 ARSession 中断"`）；
    5. `maxInterruptionSeconds` 存在且 `<= maxAllowedInterruptionSeconds + 1e-9`（否则追加原因 `"最大追踪中断 %.1f ms 超过 %.0f ms 门禁"`）。

#### 5.2 `ARKitPerceptionSource` R2 临时探测钩子（`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`）

- 仅在现有 `#if os(iOS)` 内增量添加，**不覆写 `setFaceTrackingRate(_:)`**：
  ```swift
  // MARK: - 008 R2 临时探测（T018）

  public static func supportedFaceTrackingVideoFormats() -> [FaceTrackingVideoFormatInfo]

  /// 开启或关闭切换中断追踪器；关闭时立即清空追踪器，正常路径零额外开销。
  public func setR2SwitchTrackingEnabled(_ enabled: Bool)

  /// 在运行中的 ARSession 上应用指定视频格式（`index == nil` 表示恢复默认格式），使用 `options: []`（不带 `.resetTracking`）。
  /// 在 `sessionQueue` 串行执行；若同时传入 `beginSwitchIndex` 与 `fromFPS`，在调用 `session.run` 前记录窗口起点。
  /// 返回实际配置的目标 fps；若会话未运行、处于系统中断或索引越界，返回 nil（不抛异常、不静默伪造成功）。
  public func applyProbeVideoFormat(
      index: Int?,
      beginSwitchIndex: Int? = nil,
      fromFPS: Int? = nil
  ) async -> Int?

  /// 结束当前 R2 切换窗口并返回样本；追踪器未启用或无活跃窗口时返回 nil。
  public func finishR2SwitchWindow(sawStateMachineLeave: Bool) -> FaceTrackingSwitchSample?
  ```
- **边界与并发约束**：
  - `supportedFaceTrackingVideoFormats()`：若 `ARFaceTrackingConfiguration.supportedVideoFormats` 为空（如 Simulator 或无 TrueDepth 设备），返回 `[]`。判定 `isDefault` 先用 `format == defaultFormat`；若无元素匹配，再回退首个 `framesPerSecond`/`imageResolution`/`captureDeviceType`/`isVideoHDRSupported` 全等项。
  - `makeConfiguration(videoFormatIndex: Int? = nil)`：仅当 `index` 合法且在 `supportedVideoFormats.indices` 内时设置 `config.videoFormat = formats[index]`；否则保持默认格式。
  - `applyProbeVideoFormat` 校验：若传入非空 `index` 越界，直接返回 `nil`；派发至 `sessionQueue.async` 后再校验 `s.isRunning && !s.isInterrupted && s.session != nil`（并在持有 `UncheckedBox<ARSession>` 出锁后执行 `session.run(configuration, options: [])`），严禁在持有 `OSAllocatedUnfairLock` 期间调用 `session.run`！
  - `start()` 与 `stop()` 均须清零 `s.probeVideoFormatIndex = nil` 与 `s.r2SwitchTracker = nil`。
  - `handleSessionInterruptionEnded` 读取 `s.probeVideoFormatIndex` 后再调 `Self.makeConfiguration(videoFormatIndex: probeIndex)`，保证 30 fps `M_track` 采样期间若发生系统中断恢复后格式一致。

#### 5.3 `BrightnessR3Probe` 与 `WindowSceneScreenResolver`（`App/MiniMate/Screens/Debug/BrightnessR3Probe.swift`）

- **`WindowSceneScreenResolver`（`@MainActor`，可被 T020 直接复用）**：
  ```swift
  @MainActor
  enum WindowSceneScreenResolver {
      static func activeScreen() -> UIScreen? {
          #if os(iOS)
          let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          let active = scenes.first(where: { $0.activationState == .foregroundActive })
              ?? scenes.first(where: { $0.activationState == .foregroundInactive })
              ?? scenes.first
          return active?.screen
          #else
          return nil
          #endif
      }
  }
  ```
- **`NotificationObserverBag`（非隔离安全清理器，解决 Swift 6 `@MainActor deinit` 限制）**：
  - `private final class NotificationObserverBag: @unchecked Sendable`，内部以 `OSAllocatedUnfairLock<[UncheckedObserverToken]>` 管理观察者，`removeAll()` 与 `deinit` 均调用 `NotificationCenter.default.removeObserver`。
- **`BrightnessR3Probe`（`@MainActor @Observable final class`）核心行为契约**：
  1. **零默认副作用**：初始化时**只**读取 `UserDefaults.standard` 是否存在遗留强杀检查点（`pendingForceKillCheckpoint`）与一次当前亮度读数（不写 `UserDefaults`、不注册通知、不写亮度）。
  2. **R3-1 自动测试 `runAutomatedReadWriteAndRampTest() async`**：
     - 若正在监测或正在跑测试，直接忽略防重入；若 `WindowSceneScreenResolver.activeScreen()` 为 `nil`，写明 `statusMessage = "未找到活跃 UIWindowScene.screen"` 并退出。
     - 读 `b0 = Double(screen.brightness)`；计算安全目标 `b1 = b0 >= 0.45 ? max(0.15, b0 - 0.25) : min(0.85, b0 + 0.25)`。
     - 注册 `UIScreen.brightnessDidChangeNotification`（`queue: nil`；回调内若 `Thread.isMainThread` 则 `MainActor.assumeIsolated` 立即同步记录 `firedSynchronously` 标志，否则派发 `Task { @MainActor in ... }` 记录异步回调，确保精确分辨同步自触发与异步回调！）。
     - `defer` 块无条件恢复 `screen.brightness = CGFloat(b0)` 并注销本次临时通知观察者，确保取消或异常时屏幕不残留暗度。
     - **阶段 A（单步写入）**：置 `isInSingleStepWrite = true` → `screen.brightness = CGFloat(b1)` → `isInSingleStepWrite = false` → 立即读 `immediateRead = Double(screen.brightness)` → `try? await Task.sleep(for: .milliseconds(300))` → 读 `after300msRead` → 统计单步期间通知数、是否同步触发、首条通知延迟（ms）与读回误差 `max(|immediate - b1|, |after300ms - b1|)`。
     - **阶段 B（30 Hz 9 步模拟唤醒过渡 `b1 → b0`）**：构造影子 `var shadow = BrightnessSession(userBrightness: b0)`，调 `shadow.didApply(b1)`；每 33 ms 步进 `step = 1...9`，每次先 `shadow.didApply(v)` 再写 `screen.brightness = CGFloat(v)`，统计最大立即读回误差；通知到达时同步喂入 `shadow.observeSystemBrightness(observed)` 并记录 `|observed - latestWritten|`；步进完成后等待 300 ms，记录 `rampTriggeredFalseUserOverrideInBrightnessSession = shadow.isSuspendedByUser`。
     - 恢复 `screen.brightness = CGFloat(b0)` 并落盘 `lastAutomatedResult` + 事件日志。
  3. **R3-2 / R3-3 / R3-4 / R3-5 生命周期与自动亮度监测**：
     - `startLifecycleAndAutoBrightnessTest()`：
       - 读取 `original = Double(screen.brightness)`；计算 `testDim = original >= 0.25 ? min(max(original * 0.4, 0.08), original) : min(0.80, original + 0.35)`（确保测试值与原值有足够辨识度，≥ 0.15 差值）。
       - 注册 7 条通知：`UIScreen.brightnessDidChangeNotification`、`UIApplication.willResignActiveNotification`、`didEnterBackgroundNotification`、`willEnterForegroundNotification`、`didBecomeActiveNotification`、`protectedDataWillBecomeUnavailableNotification`、`protectedDataDidBecomeAvailableNotification`。
       - 初始化影子 `BrightnessSession(userBrightness: original)` 并调 `didApply(testDim)`，实时暴露 `shadowSessionSuspendedByUser`（便于在 R3-5 拉控制中心调亮度时立刻验证 `BrightnessSession` 是否正确判为用户手动覆盖！）。
       - 写入 `screen.brightness = CGFloat(testDim)`，**不**在退后台时恢复。
       - 写入 `UserDefaults` 检查点 `minimate.debug.r3_brightness_probe_checkpoint`（JSON 编码 `BrightnessR3Checkpoint`）。
     - `restoreOriginalBrightnessAndStop()`：
       - 若存在 `monitoringOriginalBrightness` 且 `activeScreen()` 可用，写回 `screen.brightness = CGFloat(orig)`；
       - 注销所有观察者，清除 `UserDefaults` 检查点与 `pendingForceKillCheckpoint`，置 `isMonitoringLifecycle = false`。
     - `summaryMarkdown() -> String`：输出 R3-1 自动结论（含同步/异步自触发、读回误差、30 Hz 过渡是否误触发 `BrightnessSession`）、强杀检查点前后对比（若有）以及完整时间戳事件日志表。

#### 5.4 `AvatarScene` 桥接与 `PowerResearchProbeView`（`App/MiniMate/Screens/AvatarScreen.swift`、`PowerResearchProbeView.swift`、`AvatarDebugPanel.swift`）

- **`AvatarScene` 新增最小桥接接口**：
  - `enum R2FormatOverrideMode: String, CaseIterable, Identifiable { case defaultFormat, reduced30FPS }`
  - `private(set) var r2SupportedVideoFormats: [FaceTrackingVideoFormatInfo] = []`
  - `private(set) var r2SelectedReducedFormat: FaceTrackingVideoFormatInfo?`
  - `private(set) var r2ManualFormatMode: R2FormatOverrideMode = .defaultFormat`
  - `private(set) var isRunningR2SwitchBenchmark: Bool = false`
  - `private(set) var r2CompletedSwitches: Int = 0`
  - `let r2TargetSwitches: Int = 20`
  - `private(set) var r2BenchmarkStatusMessage: String?`
  - `private(set) var lastR2BenchmarkReport: FaceTrackingSwitchBenchmarkReport?`
  - `let brightnessR3Probe = BrightnessR3Probe()`
  - `func refreshR2VideoFormats()`：读取 `ARKitPerceptionSource.supportedFaceTrackingVideoFormats()` 并经 `FaceTrackingVideoFormatSelector.selectReducedFormat` 更新只读快照；若无 30 fps 格式，自动生成一份 0 样本的 `lastR2BenchmarkReport`（或让 `r2ExportMarkdown()` 始终可导出含格式表的“不通过”报告）。
  - `func setR2ManualFormatMode(_ mode: R2FormatOverrideMode)`：压测期间禁止调用；切换到 `.reduced30FPS` 时调用 `arkitSource.applyProbeVideoFormat(index: reduced.id)`，切回 `.defaultFormat` 时传 `index: nil`，并刷新 `refreshPowerDiagnostics()`。
  - `func startR2SwitchBenchmark()`：
    - 校验 `ARKitPerceptionSource` 存在、有 30 fps 候选格式、`isFaceTracked == true`（未追踪人脸时给出明确提示 `"请正对摄像头确认人脸已追踪后再开始"` 并拒绝启动）。
    - 先停用手动覆盖，调用 `arkitSource.setR2SwitchTrackingEnabled(true)`，预热等待 `500 ms` 确保切前 `lastTrackedUptime` 已就绪。
    - 循环 `i = 1...20`：奇数次切向 30 fps（`index: reduced.id`），偶数次切回默认格式（`index: defaultFormat.id` 或 `nil`）；每次先记 `fromFPS` 与 `startedAttending = (currentStateKind == .attending)`，调用 `await arkitSource.applyProbeVideoFormat(index: targetIndex, beginSwitchIndex: i, fromFPS: fromFPS)`，若返回 `nil` 立即中止并报原因；随后按 100 ms 步长等待 1500 ms（共 15 步，每步检查 `Task.isCancelled` 与 `if startedAttending && currentStateKind != .attending { leftAttending = true }`），调用 `arkitSource.finishR2SwitchWindow(sawStateMachineLeave: leftAttending)` 收集样本并更新 `r2CompletedSwitches = i`。
    - 无论完成或取消，在 `defer` 清理：`arkitSource.setR2SwitchTrackingEnabled(false)`、若最后非默认格式则调 `applyProbeVideoFormat(index: nil)` 恢复默认、刷新 `refreshPowerDiagnostics()`。
    - 完成后经 `FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats:samples:)` 落盘 `lastR2BenchmarkReport`。
  - `func cancelR2SwitchBenchmark()`：取消 `r2BenchmarkTask`，恢复默认格式并停用追踪器。
  - `func r2ReportMarkdown() -> String`：优先使用 `lastR2BenchmarkReport`（否则即时用当前 `r2SupportedVideoFormats` 与空样本 `evaluate`），附带当前 `latencyRecorder` 中 `"M_track"` 的 `count` / `p50` / `p90`。
  - **生命周期联动规则（务必严格核对）**：
    - `handleBackground()`：若 `isRunningR2SwitchBenchmark`，调用 `cancelR2SwitchBenchmark()`；**绝对不得调用 `brightnessR3Probe.restoreOriginalBrightnessAndStop()`**（R3-2/R3-3 需观测系统原生恢复行为）。
    - `stopPerception()` 与 `handleScreenDisappear()`（当 `!isDebugPanelPresented`）：调用 `cancelR2SwitchBenchmark()`、重置 `r2ManualFormatMode = .defaultFormat`、且若 `brightnessR3Probe.isMonitoringLifecycle` 则调用 `brightnessR3Probe.restoreOriginalBrightnessAndStop()` 防离页泄漏暗度。

---

### 6. 原子化施工步骤（自底向上）

- **Step 1：先写 R2 纯逻辑测试（TDD 红灯）**
  - 改动文件：`Packages/MiniMateKit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift`
  - 改动要点：按 §7.1 测试矩阵完整编写 `FaceTrackingVideoFormatSelector`、`FaceTrackingSwitchWindowTracker` 与 `FaceTrackingSwitchBenchmarkReport` 测试用例（含旧帧滑过、untracked 帧、尾段超时、时间倒退、系统中断、门禁正反例、Markdown 导出）。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter FaceTrackingR2ProbeTests`（预期编译失败/红灯，确认测试已挂入 `MMPerceptionTests`）。

- **Step 2：实现 R2 纯逻辑并通过单测（TDD 转绿）**
  - 改动文件：`Packages/MiniMateKit/Sources/MMPerception/FaceTrackingR2Probe.swift`
  - 改动要点：按 §5.1 契约实现全部类型；百分位统计复用 `MMCore.LatencyRecorder`。
  - 最小验证命令：`cd Packages/MiniMateKit && swift test --filter "MMPerceptionTests"`。

- **Step 3：为 `ARKitPerceptionSource` 接入 R2 临时探测钩子并验证 iOS 编译**
  - 改动文件：`Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift`
  - 改动要点：按 §5.2 增加 `MutableState` 两个字段、`makeConfiguration(videoFormatIndex:)`、`handleFrame` / `handleSessionWasInterrupted` / `handleSessionInterruptionEnded` 轻量挂点，以及 `R2 临时探测` 公共方法；不覆写 `setFaceTrackingRate(_:)`。
  - 最小验证命令：
    ```bash
    cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 4：实现 R3 亮度探测控制器与 `WindowSceneScreenResolver`**
  - 改动文件：`App/MiniMate/Screens/Debug/BrightnessR3Probe.swift`
  - 改动要点：按 §5.3 实现 `WindowSceneScreenResolver`、`NotificationObserverBag`、`BrightnessR3Probe`（R3-1 自动读写+通知同步/异步分辨+30 Hz 影子 `BrightnessSession` 核验、R3-2–R3-5 生命周期与自动亮度事件日志、强杀 `UserDefaults` 检查点、Markdown 导出），严禁出现 `UIScreen.main`。
  - 最小验证命令：暂待 Step 5 一起触发 App Simulator 构建验证。

- **Step 5：接入 `AvatarScene` 桥接、新增 `PowerResearchProbeView` 并挂入 `AvatarDebugPanel`**
  - 改动文件：`App/MiniMate/Screens/AvatarScreen.swift`、`App/MiniMate/Screens/Debug/PowerResearchProbeView.swift`、`App/MiniMate/Screens/Debug/AvatarDebugPanel.swift`
  - 改动要点：
    - `AvatarScreen.swift`：新增 §5.4 的 R2/R3 桥接与生命周期清理（特别核对 `handleBackground()` 不恢复 R3 亮度），并将 `refreshPowerDiagnostics()` 改用 `WindowSceneScreenResolver.activeScreen()`；
    - `PowerResearchProbeView.swift`：实现 R2（格式清单、20 次压测、结果与门禁展示、30 fps 手动保持 + `M_track` 采样指引、Markdown `ShareLink`）与 R3（强杀检查点横幅、R3-1 自动脚本结果、R3-2–R3-5 监测开关与事件流、Markdown `ShareLink`）；
    - `AvatarDebugPanel.swift`：仅在 `Section("能耗与在场（008）")` 末尾增加 `NavigationLink("US2 前置调研（R2 / R3）") { PowerResearchProbeView(scene: scene) }`。
  - 最小验证命令：
    ```bash
    xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
    ```

- **Step 6：全量门禁与静态检查**
  - 改动文件：无（验证步）
  - 改动要点：执行 §7.2 全部命令（全量 `swift test`、iOS 单模块构建、App Debug + Release Simulator 构建、`UIScreen.main` 零残留检查、`git status` / `git diff --stat` 检查）。

---

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言）
| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线（禁止弱断言） |
| :--- | :--- | :--- | :--- |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 正例 | `selectReducedFormat` 多 30 fps 候选匹配默认设备/HDR/最近分辨率 | 在 4 个候选（不同设备类型/HDR/分辨率）中精确返回 `id` 匹配预期的一项，且 `selectDefaultFormat` 返回 `isDefault == true` 项 |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 边界 | `selectReducedFormat` 无 30 fps 格式（空数组或仅 60 fps） | 精确返回 `nil`；`evaluate` 产出 `gatePassed == false` 且 `gateFailureReasons` 包含 `"未发现 30 fps 支持格式"` |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 正例 | `FaceTrackingSwitchWindowTracker` 模拟“切换后 1 帧旧流 15 ms 滑过 + 280 ms 硬件停顿 + 2 帧 untracked + 30 fps 稳态帧” | `maxTrackedGapSeconds` 精确等于 `0.280 ± 1e-6`（未被 15 ms 旧帧遮蔽）；`untrackedFrameCount == 2`；`timedOut == false`；`measuredPostSwitchFPS` 落在 `29.5...30.5` |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 异常反例 | 切换后仅滑过 1 帧旧流随后全程无帧（尾段静默 1.5 s） | `timedOut == true`；`maxTrackedGapSeconds >= 1.48`（未漏报尾段挂死） |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 边界 | 时间倒退与非有限值（`NaN`/`infinity`）输入 `observeFrame` | 状态不变、不污染 `lastTrackedUptime` 与 `maxTrackedGapSeconds`；无活跃窗口调用 `finishSwitch` 返回 `nil` |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 正例 | `evaluate` 20 次全 ≤ 500 ms、0 超时、0 系统中断 | `gatePassed == true`、`gateFailureReasons.isEmpty`、`p50`/`p90`/`max` 精确匹配手算 nearest-rank 值、`avgMeasuredFPSReduced` / `avgMeasuredFPSDefault` 精确匹配 |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 异常反例 | 20 次中第 19 次中断 520 ms / 或触发 1 次 `ARSession` 中断 / 或仅 19 次样本 | 每种场景均断言 `gatePassed == false` 且 `gateFailureReasons` 精准包含对应失败原因 |
| `Kit/Tests/MMPerceptionTests/FaceTrackingR2ProbeTests.swift` | 正例 | `summaryMarkdown(trackLatencyCount:trackP50Seconds:trackP90Seconds:)` | 输出精确包含格式清单、`通过`/`未通过` 结论、p50/p90/max 毫秒数与 `M_track` 段落 |
| `Kit/Tests/MMPerceptionTests/PerceptionSourcePowerDefaultsTests.swift` | 兼容回归 | 既有默认协议实现测试 | 零改动原测试，全量通过，证明 `PerceptionSource.setFaceTrackingRate` 默认行为未被破坏 |

#### 7.2 完整门禁命令清单
```bash
# 1. 目标单测（沙盒内请加 CLANG_MODULE_CACHE_PATH/SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE 与 --disable-sandbox）
cd Packages/MiniMateKit && swift test --filter "MMPerceptionTests"

# 2. 全量单测（须 >= 710 + 新增用例数，0 失败）
cd Packages/MiniMateKit && swift test

# 3. MMPerception iOS 条件编译（验证 #if os(iOS) ARKit 分支）
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception \
  -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO

# 4. App 模拟器 Debug 与 Release 双构建（验证 Release 下探测页无缺失符号与 Swift 6 零错误）
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -configuration Debug -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate \
  -configuration Release -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO

# 5. 静态检查：零 UIScreen.main 引入 & 仅改动授权文件
git grep -n "UIScreen\.main" App/MiniMate Packages/MiniMateKit/Sources || true
git status --short
```

#### 7.3 真机实测清单（代码复审通过后，由用户在真机 Release 构建执行以验收 T018 / T019）
- **部署**：`./scripts/deploy-ios.sh --configuration Release`（或 Xcode Release 安装至 iPhone 16 Pro Max）。
- **T018（R2）真机步骤**：
  1. 打开形象页 → 点击右下角调试按钮 →「能耗与在场（008）」→「US2 前置调研（R2 / R3）」。
  2. 记录页面列出的全部 `supportedVideoFormats`（确认是否存在 30 fps 格式）。
  3. 若存在 30 fps 格式：保持正对镜头（人脸已追踪）→ 点击「开始 20 次格式切换压测」（约 30 s）→ 等待完成查看 `p50 / p90 / max`、实测帧率、状态机是否离场与门禁结论。
  4. 若存在 30 fps 格式：在同页切到 `30 fps（R2 采样）` → 点击「清空指标」→ 返回主界面自然左右转头采集 ≥ 20 个 `M_track` 样本 → 回到 R2 页导出 Markdown 报告 → 切回 `默认格式`。
- **T019（R3）真机步骤**：
  1. 先关闭系统自动亮度，手动将亮度设至 ~50%。
  2. 点击「运行 R3-1 自动测试」→ 记录读写是否生效、最大读回误差、`brightnessDidChangeNotification` 是否自触发（同步/异步）、30 Hz 9 步过渡是否误触发 `BrightnessSession.isSuspendedByUser`。
  3. 点击「写入测试暗度并开始监测（不自动恢复）」，依次执行并观察记录：
     - **R3-2（切后台）**：切到主屏幕/其他 App 观察亮度是否自动恢复，再切回 MiniMate 看事件日志；
     - **R3-3（锁屏）**：按电源键锁屏再解锁回 MiniMate，看亮度与日志；
     - **R3-4（强杀）**：在测试暗度下从多任务上滑强杀 App，观察桌面亮度，重开 App 进 R3 页核对强杀检查点对比，再点「记录并清除检查点」。
  4. 开启系统「设置 > 辅助功能 > 显示与文字大小 > 自动亮度调节」，再次点「写入测试暗度并开始监测」：
     - **R3-5**：用手电筒照/遮挡传感器 5–10 s 观察自动亮度是否接管及触发通知；再下拉控制中心手动拖动亮度条，确认事件日志与 `shadowSessionSuspendedByUser == true`；最后点「恢复原亮度并结束监测」，再次照光/遮挡观察自动亮度是否恢复工作，导出 R3 Markdown 报告。

---

### 8. 项目附加产出要求

- **实施阶段（用户真机验收前）**：不修改 `research.md`、`tasks.md`、`CODEBASE_MAP.md`、`HANDOFF_LEDGER.md`。
- **用户真机实测并明确确认验收收口时**：
  1. 将 R2 与 R3 真机实测数据及 R2 门禁结论回写 `specs/008-always-on-power/research.md`（更新待实测项表 R2/R3 状态并补充实测记录）；
  2. 勾选 `specs/008-always-on-power/tasks.md` 的 `T018` 与 `T019`；
  3. 同步更新 `docs/HANDOFF_LEDGER.md`（记录 R2 门禁判定、R3 通知/恢复结论与“后续 US2 收口后清理临时探测页”提醒）；如新增常驻公共工具（如 `WindowSceneScreenResolver`），待 T020 晋升时同步更新 `docs/CODEBASE_MAP.md`。

---

### 9. 实施方偏差止损规则（固定条款）
- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与 UI 文案排版细节（不改变对外契约、安全收尾语义与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、隐私、只读或隔离红线；
  5. 实测发现新的第三方库、SDK 符号缺失或环境阻断问题。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 2 标准档复审一致通过（阻断项 = 0，非阻断建议 = 0），零修改指纹核验一致。
- **执行通道**：
  - 实施：隔离单节点 `implementer-r2r3`（Gemini 4 Neon Medium，因主会话已积累前序任务触发隔离）— 已回收。
  - 复审：隔离单节点只读 `reviewer-r2r3`（Gemini 4 Neon High，标准档）— 已回收。
- **每轮问题与处置**：
  - Round 1：发现 3 项阻断（中断态下 `applyProbeVideoFormat(index: nil)` 未清 `probeVideoFormatIndex` 导致恢复后卡 30 fps；R2 压测/取消/手动切换缺少统一代次守卫；压测中途失败提示被收尾分支覆写）与 2 项非阻断建议（`BrightnessR3Probe` 取消检查/亮度恢复顺序与通知 `object:` 收窄），全部由 `@implementer-r2r3` 根因修复。
  - Round 2：上述 3 项阻断与 2 项非阻断建议均复核根治，阻断项 = 0，通过。
- **最终门禁实测（基于最终代码）**：
  - 目标单测：`MMPerceptionTests` 53/53（8 suites，含新增 `FaceTrackingR2ProbeTests` 9 条）。
  - 全量单测：`719/719`（`77 suites`，基线 710 + 新增 9；实施员与审查员双验证）。
  - 编译：`MMPerception` iOS（`generic/platform=iOS`）与 `MiniMate` App Debug/Release（`generic/platform=iOS Simulator`）均 `BUILD SUCCEEDED`；`UIScreen.main` 零残留。
- **待办**：待用户在真机（iOS 27.2.1，Release）执行 T018（R2）与 T019（R3）实测并将结果回写 `specs/008-always-on-power/research.md`。
