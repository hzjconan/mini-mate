# 008 Phase 1–3（T001–T017）：文档契约同步 + 纯逻辑底座 + 能耗观测与基线 执行单

- **状态**：已验收收口
- **Git 基线**：`main` @ `83570bb`（`specs/008-always-on-power/` 已在仓库中，本单视其为输入）
- **关键基线**：Swift 6 / Swift Testing；iOS 26+；参考设备 iPhone 16 Pro Max；全量单测基线以 `docs/HANDOFF_LEDGER.md` 最近记录为准（672/672，70 suites）
- **拍板决议摘要**：2026-12-06 用户全选推荐项 1A 2A 3A——`.fair` 15 → 8 推迟到 US4 执行单（tasks.md 同步调整）；基线在本单完成并复审后的 Release 构建上一次测完 A–D 与 R6；本单加入 60 分钟压测选项。2026-12-07 同步最新基线 `83570bb`：`tech-selection.md` 改为升至 `v3.12` 并同步 §1 第 3 条；补齐观测 Task 前台恢复与幂等保护、ARKit 锁内记录帧率防竞态、`tasks.md` T015 口径对齐。

> **红线声明**
> - 继承 `AGENTS.md`：Swift 6 严格并发；纯逻辑先写测试；不引入第三方依赖；API Key 只存 Keychain / 环境变量；开发与调试期间不得读取用户配置的其他模型厂商信息（本单不涉及任何厂商代码与配置，严禁顺带打开 `MMConversation/Realtime`、`TTS`、`Registry` 目录）。
> - 本单**不得改变 App 在调试面板关闭时的任何运行行为**（基线测量的前提）：所有 App 侧改动只能是"调试面板打开时才运行"的观测代码或默认关闭的调试开关。
> - 设计阶段仅修改本执行单；未经用户明确确认验收，不 `git commit`、不 `git push`、不勾选 `specs/008-always-on-power/tasks.md`。

---

## 上篇：面向用户决策

### 1. 任务目标与选择理由

- **本次任务**：008 的第 1 份执行单，覆盖 `tasks.md` T001–T017：
  1. 同步文档与既有契约（T001–T002）；
  2. 先写测试，再实现 5 个纯逻辑类型和 1 处协议增补（T003–T013）；
  3. 调试面板新增"能耗与在场"观测分区与"背景预览"开关，稳定性压测增加 60 分钟选项（T015–T016）；
  4. 用户在真机上用 Power Profiler 采集基线与背景色对比（T014、T017），实施方把数据写入 `research.md`。
- **选择理由**：拆分方案已获用户同意（2026-12-06）。基线必须早于任何行为改动，所以本单只放"不改变运行行为"的内容。前置依赖：002、003 已完成（`specs/README.md`），无阻断。
- **摸底关键发现**：
  1. `ThermalGesturePolicy` 是唯一会改变运行行为的计划项（`.fair` 15 → 8），放在本单会污染基线，见决策 1。
  2. 005 `contracts/photo-capture.md` PC-1 写明"换视频格式只在 `start()` 时生效"，与 008 P-8 的运行时切换冲突，需在 T002 中一并改写。
  3. 调试面板在 Release 构建中同样可用（`AvatarDebugPanel` 未整体包 `#if DEBUG`），所以 Release 基线测量时可以用本单新增的观测与背景预览。

### 2. 待用户拍板的决策清单

1. **`ThermalGesturePolicy` `.fair` 15 → 8 放在哪一份执行单**
   - **1A（推荐）**：推迟到 US4 执行单（第 5 份）。本单 `PowerProfileResolver` 的热状态上限直接调用 `ThermalGesturePolicy.maxRate(for:)`，测试对 `.fair` 不写死 15 或 8；同时把 `tasks.md` 中 T011 / T012 关于 `.fair` 的部分移到 T034。基线不受影响。
   - **1B**：本单直接改。*差量：§4.1 增加 `ThermalGesturePolicy.swift` 与 `HandGestureClassifierTests.swift:753` 两处修改；§7 测试矩阵把 `.fair` 期望改为 8；基线测量期间若进入 `.fair` 会与旧版本行为不同，需在 research 中注明。*
2. **基线在哪个构建上测**
   - **2A（推荐）**：在本单代码完成并通过复审后的 Release 构建上，一次测完场景 A–D（R1）和背景色对比（R6）。本单改动在调试面板关闭时不运行，行为与 `e9b7ce1` 一致。
   - **2B**：先在 `e9b7ce1` 上测 A–D，本单完成后再单独测 R6。*差量：§6 Step 9 拆成两次测量；用户需要多部署一次。*
3. **稳定性压测 60 分钟选项**
   - **3A（推荐）**：本单加（改动小，SC-006 需要 60 分钟）。
   - **3B**：推迟到 Polish。*差量：删除 §4.1 中压测相关两行与 §6 Step 8 的压测部分。*

---

## 下篇：面向实施方的零歧义施工图

### 3. 现状锚点与环境陷阱预警

#### 3.1 现有代码锚点

| 模块/符号 | 精确位置 | 职责与复用/约束说明 |
| :--- | :--- | :--- |
| `ThermalGesturePolicy.maxRate(for:)` | `Packages/MiniMateKit/Sources/MMPerception/ThermalGesturePolicy.swift:9-20` | 热状态 → 手势上限；本单只读复用，不修改（决策 1A） |
| `ThermalGesturePolicy` 现有测试 | `Packages/MiniMateKit/Tests/MMPerceptionTests/HandGestureClassifierTests.swift:749-761` | 不得修改 |
| `PerceptionSource` 协议 | `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift:1-20` | 当前无 `import`；仅两个实现：`ARKitPerceptionSource.swift:16`、`ScriptedPerceptionSource.swift:11`；测试中无其他 conformer |
| `ScriptedPerceptionSource.setGestureRate` | `Packages/MiniMateKit/Sources/MMPerception/ScriptedPerceptionSource.swift:136-139` | 默认实现会转调它 |
| `ARKitPerceptionSource.start()` 配置运行 | `ARKitPerceptionSource.swift:245-246`；中断恢复重跑 `:589-591`；`makeConfiguration()` `:659-664` | 本单只在这两处记录帧率，不改配置 |
| `ARKitPerceptionSource.MutableState` | `ARKitPerceptionSource.swift:22-47` | 新增一个只读字段 |
| `SceneLifecycle`（MMCore 纯逻辑风格参考） | `Packages/MiniMateKit/Sources/MMCore/SceneLifecycle.swift` | 值类型 + `mutating`，`Sendable` |
| `StabilitySessionRecorder(targetDuration:)` | `Packages/MiniMateKit/Sources/MMCore/Metrics/StabilitySessionRecorder.swift:264-269` | 已支持任意时长（≥ 1 s），无需修改 |
| `AvatarScene.stabilityTargetDuration` | `App/MiniMate/Screens/AvatarScreen.swift:109`（`let 600.0`）；使用处 `:516`、`:1892`、`:2209-2213` | 改为可选 10 / 60 分钟 |
| `AvatarScene.setDebugPanelPresented` / 前后台 | `AvatarScreen.swift:500-510`；`stopPerception` `:395`；`handleBackground` `:434`；`handleForeground` `:486-498` | 观测采集的启停与前台恢复挂点 |
| 形象页背景 | `AvatarScreen.swift:1953-1955` | 加调试预览覆盖 |
| 调试面板"手势与热状态"分区 | `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift:247-278` | 新分区插在其后 |
| 调试面板"稳定性压测"分区 | `AvatarDebugPanel.swift:348-430` | 文案与按钮中的"10 分钟"要随时长变化 |
| `formatClockDuration` / `formatThermalRate` | `AvatarDebugPanel.swift:908`、`:918` | 复用 |
| 002 契约 | `specs/002-m1-presence/contracts/perception-source.md:7-38`；`specs/002-m1-presence/plan.md:125` | T002 修改 |
| 005 契约 | `specs/005-voice-photo/contracts/photo-capture.md:24`（PC-1） | T002 修改 |
| 技术选型 | `docs/tech-selection.md:1`、`:5`、`:21`、`:37`、`:45`、附录 B `:571` 之后 | T001 修改 |

#### 3.2 环境与第三方依赖实测陷阱

- **`Swift.Clock` 命名冲突**：本单新类型都以 `TimeInterval` 传时间，不引用时钟协议；如需引用，必须写 `any MMCore.Clock`。
- **沙盒内 `swift test`**：沙盒中运行需 `CLANG_MODULE_CACHE_PATH=/tmp/minimate-clang-cache SWIFT_DRIVER_SWIFT_SCAN_LIB_CACHE=/tmp/minimate-swift-cache swift test --disable-sandbox`；本机终端直接 `swift test`。
- **`ProcessInfo.ThermalState` 没有 `Comparable`**：判断"≥ `.serious`"一律用 `switch`，`@unknown default` 按 `.serious` 处理（与 `ThermalGesturePolicy` 的未知态口径一致）。
- **`@MainActor` 类 `deinit`**：`AvatarScene` 的 `deinit` 中不得访问 `UIApplication` / `UIScreen`；本单新增的 1 Hz 观测 Task 必须在 `setDebugPanelPresented(false)`、`stopPerception()`、`handleBackground()` 中取消，并用 `[weak self]`。
- **`UIScreen.main` 已弃用**：读亮度用 `UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.screen.brightness`，拿不到时显示"—"。
- **全屏调试面板会暂停 `tick()`**（ledger）：观测不能依赖 `tick()`，必须用独立的 1 Hz Task。

### 4. 改动范围表与明确不做清单（Non-Goals）

#### 4.1 文件改动表

| 文件路径 | 操作 | 精确职责 |
| :--- | :--- | :--- |
| `docs/tech-selection.md` | 修改 | T001：版本升至 v3.12，改写 §1 第 3 条、§2.1 第 37 行、§2.2"热"行、文档状态行，附录 B 增 v3.12 行（§5.7） |
| `specs/002-m1-presence/contracts/perception-source.md` | 修改 | T002：接口增补、P-4 改写、新增 P-7–P-9（§5.8） |
| `specs/002-m1-presence/plan.md` | 修改 | T002：第 125 行热降频描述（§5.8） |
| `specs/005-voice-photo/contracts/photo-capture.md` | 修改 | T002：PC-1 改写（§5.8） |
| `specs/008-always-on-power/tasks.md` | 修改 | 决策 1A：T011 / T012 去掉 `.fair` 相关描述，T034 增加 `.fair` 15 → 8 及测试更新；T015 标清本单与 US2 展示字段口径（§5.8） |
| `specs/008-always-on-power/data-model.md` | 修改 | 把 `AdaptiveGestureRate` 的 `ceilingHz` / `scoutHz` 改为 `public private(set)` + `setRates`，与 §5.5 一致 |
| `Packages/MiniMateKit/Sources/MMCore/Power/PresenceTier.swift` | 新增 | §5.1 |
| `Packages/MiniMateKit/Sources/MMCore/Power/PowerProfile.swift` | 新增 | §5.2 |
| `Packages/MiniMateKit/Sources/MMCore/Power/BrightnessSession.swift` | 新增 | §5.3 |
| `Packages/MiniMateKit/Sources/MMCore/EmissionThrottle.swift` | 新增 | §5.4 |
| `Packages/MiniMateKit/Sources/MMPerception/AdaptiveGestureRate.swift` | 新增 | §5.5 |
| `Packages/MiniMateKit/Sources/MMPerception/PerceptionSource.swift` | 修改 | §5.6：增补两个协议要求与默认实现，`import MMCore` |
| `Packages/MiniMateKit/Sources/MMPerception/ARKitPerceptionSource.swift` | 修改 | §5.9：只读 `currentFaceTrackingFramesPerSecond` |
| `Packages/MiniMateKit/Tests/MMCoreTests/PresenceTierPolicyTests.swift` | 新增 | §7 |
| `Packages/MiniMateKit/Tests/MMCoreTests/PowerProfileResolverTests.swift` | 新增 | §7 |
| `Packages/MiniMateKit/Tests/MMCoreTests/BrightnessSessionTests.swift` | 新增 | §7 |
| `Packages/MiniMateKit/Tests/MMCoreTests/EmissionThrottleTests.swift` | 新增 | §7 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/AdaptiveGestureRateTests.swift` | 新增 | §7 |
| `Packages/MiniMateKit/Tests/MMPerceptionTests/PerceptionSourcePowerDefaultsTests.swift` | 新增 | §7：默认实现兼容回归 |
| `App/MiniMate/Screens/AvatarScreen.swift` | 修改 | §5.10：观测状态与 1 Hz 采集、背景预览覆盖、压测时长可选 |
| `App/MiniMate/Screens/Debug/AvatarDebugPanel.swift` | 修改 | §5.11：新分区、压测时长选择 |
| `specs/008-always-on-power/research.md` | 修改 | 用户测量后填写"实测结果"表（§6 Step 9） |

#### 4.2 明确不做清单（Non-Goals）

- 不修改 `ThermalGesturePolicy.swift` 及其测试（决策 1A）。
- 不在 App 中接入 `PresenceTierPolicy`、`PowerProfileResolver`、`BrightnessSession`、`AdaptiveGestureRate`、`EmissionThrottle`（第 3、4 份执行单做）；本单只把它们做成带测试的库代码。
- 不调用 `UIScreen` 的亮度 setter，不改变 `ARKitPerceptionSource` 的配置、调度与 Vision 逻辑，不实现 `setGestureRates` / `setFaceTrackingRate` 的具体覆盖（ARKit 源走默认实现）。
- 不改 `handleIncomingFeatures`、`tick()` 中现有的每帧写入（Observable 去重属于第 4 份执行单）。
- 调试面板不显示"档位 / 剩余秒数"（第 3 份执行单接入策略后再加）。
- 不触碰 `MMConversation`、`MMAudio`、`MMEmotion`、`MMAvatar`、`AppComposition.swift`。
- 不修改 `docs/CODEBASE_MAP.md`、`docs/HANDOFF_LEDGER.md`（验收收口时再更新）。

### 5. 精确接口与行为契约

所有新类型：`public`、`Sendable`、`Equatable`，只依赖 `Foundation`。所有 `TimeInterval` 比较使用 `eps = 1e-9`。

#### 5.1 `PresenceTier.swift`（MMCore/Power）

```swift
public enum PresenceTier: String, Sendable, Equatable {
    case present
    case away
}

public struct PresenceInputs: Sendable, Equatable {
    public var isFaceTracked: Bool
    public var isAssistantSpeaking: Bool
    public var isUserTurnActive: Bool
    public var isDebugPanelPresented: Bool
    public var isPhotoFlowActive: Bool

    public init(
        isFaceTracked: Bool = false,
        isAssistantSpeaking: Bool = false,
        isUserTurnActive: Bool = false,
        isDebugPanelPresented: Bool = false,
        isPhotoFlowActive: Bool = false
    )

    /// 除人脸外的持续型信号任一为 true。
    public var hasHoldSignal: Bool { isAssistantSpeaking || isUserTurnActive || isDebugPanelPresented || isPhotoFlowActive }
}

public enum PresenceEvent: Sendable, Equatable {
    case touch
    case gesture
    case userSpeechStarted
}

public struct PresenceTierPolicyParams: Sendable, Equatable {
    public static let defaultAwayAfter: TimeInterval = 120
    public static let awayAfterRange: ClosedRange<TimeInterval> = 10...600
    public static let defaultFaceConfirmDuration: TimeInterval = 0.10

    /// 读写都经过夹紧：非有限值 → defaultAwayAfter；有限值夹到 awayAfterRange。
    public var awayAfter: TimeInterval { get set }
    /// 非有限值 → default；负值 → 0。
    public var faceConfirmDuration: TimeInterval { get set }

    public init(awayAfter: TimeInterval = defaultAwayAfter, faceConfirmDuration: TimeInterval = defaultFaceConfirmDuration)
}

public struct PresenceTierPolicy: Sendable, Equatable {
    public var params: PresenceTierPolicyParams
    public private(set) var tier: PresenceTier = .present
    public private(set) var lastPresentAt: TimeInterval?

    public init(params: PresenceTierPolicyParams = PresenceTierPolicyParams())

    @discardableResult
    public mutating func update(_ inputs: PresenceInputs, at time: TimeInterval) -> PresenceTier
    @discardableResult
    public mutating func record(_ event: PresenceEvent, at time: TimeInterval) -> PresenceTier
    public func remainingUntilAway(at time: TimeInterval) -> TimeInterval?
    public mutating func reset(at time: TimeInterval)
}
```

私有状态：`faceSeenSince: TimeInterval?`、`lastTimestamp: TimeInterval?`、`isHeld: Bool`（最近一次 `update` 的 `hasHoldSignal`）。`awayAfter` / `faceConfirmDuration` 用私有存储属性 + 计算属性实现夹紧。

**时间戳守卫**（`update` 与 `record` 共用）：`time` 非有限，或 `lastTimestamp != nil && time < lastTimestamp!` → 不改任何状态，直接返回 `tier`；否则 `lastTimestamp = time`。

**`update` 算法**：
1. 守卫通过后 `isHeld = inputs.hasHoldSignal`。
2. `tier == .present`：
   - 若 `inputs.isFaceTracked || isHeld` 或 `lastPresentAt == nil` → `lastPresentAt = time`。
   - 否则若 `time - lastPresentAt! + eps >= params.awayAfter` → `tier = .away`，`faceSeenSince = nil`。
3. `tier == .away`：
   - 若 `isHeld` → `enterPresent(time)`。
   - 否则若 `inputs.isFaceTracked`：`faceSeenSince = faceSeenSince ?? time`；若 `time - faceSeenSince! + eps >= params.faceConfirmDuration` → `enterPresent(time)`。
   - 否则 `faceSeenSince = nil`。
4. 返回 `tier`。

**`record` 算法**：守卫通过后，`tier == .away` → `enterPresent(time)`；否则 `lastPresentAt = time`。返回 `tier`。

**`enterPresent(t)`**（私有）：`tier = .present`、`lastPresentAt = t`、`faceSeenSince = nil`。

**`remainingUntilAway(at:)`**：`tier == .present && !isHeld && lastPresentAt != nil && time.isFinite` 时返回 `max(0, params.awayAfter - (time - lastPresentAt!))`；否则 `nil`。

**`reset(at:)`**：`time` 非有限时什么都不做；否则 `tier = .present`、`lastPresentAt = time`、`faceSeenSince = nil`、`isHeld = false`、`lastTimestamp = time`。

#### 5.2 `PowerProfile.swift`（MMCore/Power）

```swift
public enum FaceTrackingRate: String, Sendable, Equatable { case full, reduced }
public enum RenderRate: String, Sendable, Equatable { case full, reduced }

public struct PowerConditions: Sendable, Equatable {
    public var tier: PresenceTier
    public var thermalState: ProcessInfo.ThermalState
    public var isLowPowerModeEnabled: Bool
    public var isPhotoFlowLocked: Bool
    public var configuredGestureHz: Double
    public var supportsReducedFaceTrackingRate: Bool
    public var supportsReducedRenderRate: Bool

    public init(
        tier: PresenceTier = .present,
        thermalState: ProcessInfo.ThermalState = .nominal,
        isLowPowerModeEnabled: Bool = false,
        isPhotoFlowLocked: Bool = false,
        configuredGestureHz: Double = 12,
        supportsReducedFaceTrackingRate: Bool = false,
        supportsReducedRenderRate: Bool = false
    )
}

public struct PowerProfile: Sendable, Equatable {
    public var gestureCeilingHz: Double
    public var gestureScoutHz: Double
    public var faceTrackingRate: FaceTrackingRate
    public var renderRate: RenderRate
    public var isDisplayDimmed: Bool
    public var usesAwayBackground: Bool
    public init(gestureCeilingHz: Double, gestureScoutHz: Double, faceTrackingRate: FaceTrackingRate, renderRate: RenderRate, isDisplayDimmed: Bool, usesAwayBackground: Bool)
}

public enum PowerProfileResolver {
    public static let presentCeilingHz: Double = 15
    public static let presentScoutHz: Double = 3
    public static let awayCeilingHz: Double = 2
    public static let awayScoutHz: Double = 2
    public static let lowPowerCeilingHz: Double = 5
    public static let lowPowerScoutHz: Double = 2

    public static func resolve(_ c: PowerConditions) -> PowerProfile
}
```

`MMCore` 不能依赖 `MMPerception`，因此**不能**直接调用 `ThermalGesturePolicy`。处理方式：`PowerProfileResolver` 内置私有 `thermalCeilingHz(for:)`，表值与 `ThermalGesturePolicy.maxRate(for:)` 当前值逐项一致（15 / 15 / 5 / 0，`@unknown default` 5），并加注释"必须与 MMPerception.ThermalGesturePolicy 保持一致"。一致性由 §7 中 `MMPerceptionTests` 的交叉测试守护（`MMPerceptionTests` 依赖 `MMCore`）。决策 1A 下，US4 执行单修改 `.fair` 时需要同时改两处，交叉测试会提醒。

**`resolve` 算法**：
1. `tier = c.isPhotoFlowLocked ? .present : c.tier`（防御：拍照锁定一律按在场处理）。
2. `configured = c.configuredGestureHz.isFinite ? min(max(c.configuredGestureHz, 0), 15) : 0`。
3. `(tierCeiling, tierScout) = tier == .present ? (presentCeilingHz, presentScoutHz) : (awayCeilingHz, awayScoutHz)`。
4. `(lpCeiling, lpScout) = c.isLowPowerModeEnabled ? (lowPowerCeilingHz, lowPowerScoutHz) : (15, 15)`。
5. `ceiling = min(configured, tierCeiling, thermalCeilingHz(c.thermalState), lpCeiling)`。
6. `scout = min(tierScout, lpScout, ceiling)`。
7. `thermalHot`：`.serious`、`.critical`、`@unknown default` 为 true，其余 false。
8. `faceTrackingRate = (c.supportsReducedFaceTrackingRate && !c.isPhotoFlowLocked && (tier == .away || thermalHot || c.isLowPowerModeEnabled)) ? .reduced : .full`。
9. `renderRate = (c.supportsReducedRenderRate && tier == .away) ? .reduced : .full`。
10. `isDisplayDimmed = usesAwayBackground = (tier == .away)`。

#### 5.3 `BrightnessSession.swift`（MMCore/Power）

```swift
public struct BrightnessSessionParams: Sendable, Equatable {
    public var dimRatio: Double        // 默认 0.4，夹到 0...1，非有限 → 0.4
    public var dimFloor: Double        // 默认 0.08，夹到 0...1，非有限 → 0.08
    public var overrideTolerance: Double // 默认 0.02，max(0, v)，非有限 → 0.02
    public init(dimRatio: Double = 0.4, dimFloor: Double = 0.08, overrideTolerance: Double = 0.02)
}

public struct BrightnessSession: Sendable, Equatable {
    public let params: BrightnessSessionParams
    public private(set) var userBrightness: Double
    public private(set) var lastAppliedBrightness: Double?
    public private(set) var isSuspendedByUser: Bool = false

    /// userBrightness 非有限 → 0.5；有限值夹到 0...1。
    public init(userBrightness: Double, params: BrightnessSessionParams = BrightnessSessionParams())
    public func target(dimmed: Bool) -> Double?
    public mutating func didApply(_ value: Double)
    public mutating func observeSystemBrightness(_ value: Double)
    public mutating func beginDimCycle()
    public func restoreValue() -> Double?
}
```

参数夹紧在 `init` 中完成（存储属性 + 夹紧初始化）。

- `target(dimmed:)`：`isSuspendedByUser` → `nil`。`dimmed == true` → `min(max(userBrightness * dimRatio, dimFloor), userBrightness)`。`dimmed == false` → `lastAppliedBrightness != nil ? userBrightness : nil`。
- `didApply(v)`：`v` 非有限忽略；否则 `lastAppliedBrightness = clamp01(v)`。
- `observeSystemBrightness(v)`：`v` 非有限忽略；`v = clamp01(v)`。`lastAppliedBrightness == nil` → `userBrightness = v`。否则 `abs(v - lastAppliedBrightness!) > overrideTolerance + eps` → `userBrightness = v`、`isSuspendedByUser = true`、`lastAppliedBrightness = nil`。容差内忽略。
- `beginDimCycle()`：`isSuspendedByUser = false`。
- `restoreValue()`：`lastAppliedBrightness != nil ? userBrightness : nil`。

#### 5.4 `EmissionThrottle.swift`（MMCore）

```swift
public struct EmissionThrottle: Sendable, Equatable {
    public let minimumInterval: TimeInterval   // 非有限或负值 → 0
    public init(minimumInterval: TimeInterval)
    public mutating func shouldEmit(at time: TimeInterval, force: Bool = false) -> Bool
    public mutating func reset()
}
```

- `time` 非有限：返回 `force`，不更新状态。
- 以下任一成立则放行并令 `lastEmittedAt = time`：`force`；`lastEmittedAt == nil`；`time < lastEmittedAt!`（时间倒退）；`time - lastEmittedAt! + eps >= minimumInterval`。否则返回 `false`。
- `reset()`：`lastEmittedAt = nil`。

#### 5.5 `AdaptiveGestureRate.swift`（MMPerception）

```swift
public struct AdaptiveGestureRateParams: Sendable, Equatable {
    public var boostHoldDuration: TimeInterval   // 默认 2.0；非有限 → 2.0；负值 → 0
    public init(boostHoldDuration: TimeInterval = 2.0)
}

public struct AdaptiveGestureRate: Sendable, Equatable {
    public var params: AdaptiveGestureRateParams
    public private(set) var ceilingHz: Double
    public private(set) var scoutHz: Double

    /// 默认 ceiling = scout = 12，等价于现有固定 12 Hz 行为。
    public init(ceilingHz: Double = 12, scoutHz: Double = 12, params: AdaptiveGestureRateParams = AdaptiveGestureRateParams())
    public mutating func setRates(ceilingHz: Double, scoutHz: Double)
    public mutating func observeHands(count: Int, at time: TimeInterval)
    public func effectiveRate(at time: TimeInterval) -> Double
    public mutating func reset()
}
```

- 夹紧（`init` 与 `setRates` 共用）：`ceilingHz` 非有限 → 0，否则夹到 `0...15`；`scoutHz` 非有限 → 0，否则夹到 `0...ceilingHz`。
- `boostHoldDuration` 用私有存储 + 计算属性夹紧（与 §5.1 同样写法）。
- `observeHands`：`time` 非有限或 `count <= 0` 忽略；否则 `lastHandsSeenAt = max(lastHandsSeenAt ?? time, time)`。
- `effectiveRate(at:)`：`ceilingHz <= 0` → 0。若 `lastHandsSeenAt != nil && time.isFinite && time - lastHandsSeenAt! <= params.boostHoldDuration + eps`（含 `time < lastHandsSeenAt` 的情况）→ `ceilingHz`；否则 `scoutHz`。
- `reset()`：`lastHandsSeenAt = nil`（不改频率）。

#### 5.6 `PerceptionSource.swift` 增补

```swift
import MMCore

public protocol PerceptionSource: Sendable {
    // 既有四个成员保持原样与原注释
    /// 008：设置手势检测上限频率与巡检频率（0...15，scout ≤ ceiling）。
    func setGestureRates(ceilingHz: Double, scoutHz: Double)
    /// 008：设置人脸追踪帧率偏好；实现不支持时忽略。
    func setFaceTrackingRate(_ rate: FaceTrackingRate)
}

public extension PerceptionSource {
    func setGestureRates(ceilingHz: Double, scoutHz: Double) { setGestureRate(ceilingHz) }
    func setFaceTrackingRate(_ rate: FaceTrackingRate) {}
}
```

- 本单 `ARKitPerceptionSource` 与 `ScriptedPerceptionSource` 都**不**提供自己的实现。
- 兼容性：现有调用方只调用 `setGestureRate`，不受影响。

#### 5.7 `docs/tech-selection.md`（T001）

- 第 1 行：`（v3.11）` → `（v3.12）`。
- 第 5 行文档状态：开头 `v3.11。` 改为 `v3.12。`，在"已确定对话架构……备选；"之后插入 `v3.12 使用场景改为常驻陪伴、屏幕常亮，新增 008 能耗优化（见 specs/008-always-on-power）；`，其余原文（含 `v3.11 回写 M3...`）保留。
- 第 21 行（§1 第 3 条）：把`每次短聊几分钟`改为`常驻陪伴、屏幕常亮`，其余原文保留。
- 第 37 行替换为：`- 典型使用：支架外放、常驻陪伴，屏幕常亮（2026-12-06 起；原为"单次几分钟"）。成本仍不做专门设计；发热与耗电由 008 处理：无人时调暗屏幕、变深背景、感知降档，有人时去掉重复计算，并按热状态与低电量模式分级降档。`
- 第 45 行"热"行第三列末尾追加：`；008 起长时间常驻运行，热状态与低电量模式共同参与能耗档案解析（\`PowerProfileResolver\`）`。
- 附录 B 末尾（`v3.11` 行之后）新增：`| v3.12 | 使用场景由"单次几分钟"改为"常驻陪伴、屏幕常亮"（2026-12-06 用户确认）；§1 / §2.1 / §2.2 补充 008 能耗优化的前提，实测数据待 008 完成后回写 |`。

#### 5.8 契约与任务文档同步（T002 + 决策 1A）

- `specs/002-m1-presence/contracts/perception-source.md`：
  - 接口代码块中 `setGestureRate` 之后加入 §5.6 的两个方法（含注释 `008：`），并在代码块后补一段默认实现说明："两者在协议扩展中有默认实现：`setGestureRates` 转调 `setGestureRate(ceilingHz)`，`setFaceTrackingRate` 为空操作。"
  - 第 36 行 P-4 改为：`| P-4 | 手势检测上限默认 12 Hz，范围 0（关闭）– 15 Hz；008 起未检测到手时以巡检频率运行，检测到手后升到上限并保持到最后一次见到手之后 2 s（\`AdaptiveGestureRate\`）；实际频率再与热状态上限取 min |`
  - P-6 之后新增三行（内容逐字取自 `specs/008-always-on-power/contracts/perception-power.md` 的 P-7、P-8、P-9），每行末尾加"（008）"。
- `specs/002-m1-presence/plan.md:125` 改为：`- **热降频**：监听 \`ProcessInfo.thermalState\`，\`.serious\` 时手势降到 5 fps，\`.critical\` 时暂停手势；008 US4 落地后 \`.fair\` 时上限 8 fps，并与在场档位、低电量模式共同解析（见 specs/008-always-on-power）。`
- `specs/005-voice-photo/contracts/photo-capture.md:24` PC-1 括号内容改为：`（008 能耗档案可在拍照流程之外的运行期间切换人脸追踪视频格式，见 008 contracts/perception-power.md P-8；拍照流程期间 App 锁定在场档、不切换，见 P-9）`。
- `specs/008-always-on-power/tasks.md`：
  - T011 改为：`…AdaptiveGestureRateTests.swift：巡检 / 提频 / 2 s 保持后回落 / ceiling 为 0（先写）`（删去 `.fair` 部分）。
  - T012 改为：`Kit/Sources/MMPerception/AdaptiveGestureRate.swift`（删去 `.fair` 部分）。
  - T015 补充说明：`（本单先展示亮度当前值、低电量模式、热状态 / 手势采样率、人脸追踪帧率与背景预览；档位、剩余秒数、亮度原值、手势上限/巡检待 US2 接入策略后补齐）`。
  - T034 末尾追加：`；\`ThermalGesturePolicy\` 与 \`PowerProfileResolver\` 内置热状态表同步把 \`.fair\` 改为 8，并更新 \`HandGestureClassifierTests\` 中 \`.fair\` 的期望`。
- `specs/008-always-on-power/data-model.md`：`AdaptiveGestureRate` 代码块中 `public var ceilingHz` / `public var scoutHz` 改为 `public private(set) var`，并加 `public mutating func setRates(ceilingHz: Double, scoutHz: Double)`；`ThermalGesturePolicy（修改）` 小节标题后加一句"（US4 执行单落地）"。

#### 5.9 `ARKitPerceptionSource` 只读帧率

- `MutableState` 新增 `var faceTrackingFramesPerSecond: Int = 0`。
- `start()`：把 `let configuration = Self.makeConfiguration()` 提前到 `state.withLock` 之前，在同一个 `state.withLock` 内写入 `s.faceTrackingFramesPerSecond = configuration.videoFormat.framesPerSecond`（避免出锁后再写与并发 `stop()` 竞态）；`handleSessionInterruptionEnded` 同理，在 `shouldResume == true` 的同一个 `state.withLock` 中准备 `configuration`（或直接写入 `configuration.videoFormat.framesPerSecond`）并在出锁后 `session.run(configuration, ...)`；`stop()` 中置 0。
- 公开：`public var currentFaceTrackingFramesPerSecond: Int { state.withLock { $0.faceTrackingFramesPerSecond } }`（附中文注释"当前运行配置的人脸追踪帧率（未运行为 0）"）。
- 不改 `makeConfiguration()`。

#### 5.10 `AvatarScene` / `AvatarScreen` 观测改动（`AvatarScreen.swift`）

新增类型（文件内，`AvatarScene` 上方）：

```swift
enum DebugBackgroundPreview: String, CaseIterable, Identifiable {
    case normal, dark, nearBlack
    var id: String { rawValue }
}

struct PowerDiagnostics: Equatable {
    var screenBrightness: Double?        // nil = 读不到
    var isLowPowerModeEnabled: Bool
    var thermalState: ProcessInfo.ThermalState
    var gestureRateHz: Double            // 沿用 effectiveGestureRateHz
    var faceTrackingFPS: Int?            // nil = 非 ARKit 源或未运行
}
```

`AvatarScene` 新增：

- `var debugBackgroundPreview: DebugBackgroundPreview = .normal`（Observable）。
- `private(set) var powerDiagnostics: PowerDiagnostics?`（Observable，初始 `nil`）。
- `@ObservationIgnored private var powerDiagnosticsTask: Task<Void, Never>?`。
- `private(set) var stabilityTargetDuration: TimeInterval = 600.0`（由 `let` 改为可写的 `private(set) var`），以及 `func setStabilityTargetDuration(_ seconds: TimeInterval)`：`isRunningStabilityTest` 时忽略；只接受 `600` 或 `3600`，其他值忽略。
- `private func refreshPowerDiagnostics()`：在 MainActor 上读取亮度（§3.2 写法）、`ProcessInfo.processInfo.isLowPowerModeEnabled`、`ProcessInfo.processInfo.thermalState`、`effectiveGestureRateHz`、`(perceptionSource as? ARKitPerceptionSource)?.currentFaceTrackingFramesPerSecond`（0 视为 `nil`；非 iOS 编译分支直接 `nil`），组装后**仅在不相等时**赋给 `powerDiagnostics`。
- `private func startPowerDiagnosticsPolling()`：若 `powerDiagnosticsTask != nil`，仅调用一次 `refreshPowerDiagnostics()` 即返回（幂等，避免按钮点击与 `.onChange(of: isShowingDebugPanel)` 连续调用重复建 Task）；否则立即 `refreshPowerDiagnostics()`，再启动 `powerDiagnosticsTask = Task { [weak self] in while !Task.isCancelled { try? await Task.sleep(for: .seconds(1)); guard let self, !Task.isCancelled else { break }; self.refreshPowerDiagnostics() } }`。
- `private func stopPowerDiagnosticsPolling()`：取消 `powerDiagnosticsTask` 并置 `nil`。
- `setDebugPanelPresented(_:)` 末尾追加：`presented == true` → `startPowerDiagnosticsPolling()`；`presented == false` → `stopPowerDiagnosticsPolling()`。
- `stopPerception()` 与 `handleBackground()` 开头各追加：`stopPowerDiagnosticsPolling()`。
- `handleForeground()` 末尾（恢复前台后）追加：`if isDebugPanelPresented { startPowerDiagnosticsPolling() }`（防止调试面板开着时切后台再回前台后观测静止）。
- 压测文案与判定：`startStabilityTest()` 继续用 `stabilityTargetDuration`（已是），无需其他改动。

`AvatarScreen.body` 背景（第 1953–1955 行）改为调用私有计算属性 `backgroundColor`：

```swift
private var backgroundColor: Color {
    switch scene.debugBackgroundPreview {
    case .normal:
        return colorScheme == .dark ? Color(white: 0.10) : Color(red: 0.94, green: 0.95, blue: 0.97)
    case .dark:
        return Color(red: 0.10, green: 0.11, blue: 0.13)
    case .nearBlack:
        return Color(red: 0.03, green: 0.03, blue: 0.04)
    }
}
```

`.normal` 分支的两种颜色与现状逐字一致（保持基线行为）。

#### 5.11 `AvatarDebugPanel` 改动

在"手势与热状态"分区（第 278 行 `}` 之后）插入：

```swift
Section("能耗与在场（008）") {
    if let d = scene.powerDiagnostics {
        LabeledContent("屏幕亮度", value: d.screenBrightness.map { String(format: "%.2f", $0) } ?? "—")
        LabeledContent("低电量模式", value: d.isLowPowerModeEnabled ? "开" : "关")
        LabeledContent("热状态 / 手势采样率", value: formatThermalRate(state: d.thermalState, rateHz: d.gestureRateHz))
        LabeledContent("人脸追踪帧率", value: d.faceTrackingFPS.map { "\($0) fps" } ?? "—")
    } else {
        Text("采集中…").font(.caption).foregroundStyle(.secondary)
    }
    Picker("背景预览（R6 测量用）", selection: Binding(
        get: { scene.debugBackgroundPreview },
        set: { scene.debugBackgroundPreview = $0 }
    )) {
        Text("正常").tag(DebugBackgroundPreview.normal)
        Text("深色").tag(DebugBackgroundPreview.dark)
        Text("近黑").tag(DebugBackgroundPreview.nearBlack)
    }
    .pickerStyle(.segmented)
}
```

"稳定性压测"分区：

- 标题改为 `Section("稳定性压测（SC-006）")`。
- 在按钮 `HStack` 之前插入时长选择：`Picker("压测时长", selection: Binding(get: { scene.stabilityTargetDuration }, set: { scene.setStabilityTargetDuration($0) })) { Text("10 分钟").tag(600.0); Text("60 分钟").tag(3600.0) }.pickerStyle(.segmented).disabled(scene.isRunningStabilityTest)`。
- 按钮文案：`"开始 \(Int(scene.stabilityTargetDuration / 60)) 分钟压测"`。
- 运行中提示：`"返回主界面正常交互 \(Int(scene.stabilityTargetDuration / 60)) 分钟（屏幕自动保持常亮），满时长后自动停止并生成报告。"`。

### 6. 原子化施工步骤（自底向上）

- **Step 1：文档与契约同步（T001、T002、决策 1A 的 tasks / data-model 调整）**
  - 改动文件：§5.7、§5.8 所列 6 个文档。
  - 最小验证：`git diff --stat docs specs` 只出现上述 6 个文件；肉眼核对 Markdown 表格未断行。
- **Step 2：`EmissionThrottle`（先测后写）**
  - 先写 `EmissionThrottleTests.swift` → `swift test --filter EmissionThrottleTests` 编译失败或失败；再实现 §5.4。
  - 最小验证：`cd Packages/MiniMateKit && swift test --filter EmissionThrottleTests`
- **Step 3：`PresenceTier`（先测后写）**
  - 最小验证：`swift test --filter PresenceTierPolicyTests`
- **Step 4：`PowerProfile`（先测后写）**
  - 最小验证：`swift test --filter PowerProfileResolverTests`
- **Step 5：`BrightnessSession`（先测后写）**
  - 最小验证：`swift test --filter BrightnessSessionTests`
- **Step 6：`AdaptiveGestureRate` 与热状态表交叉测试（先测后写）**
  - 最小验证：`swift test --filter AdaptiveGestureRateTests`
- **Step 7：`PerceptionSource` 增补 + ARKit 只读帧率**
  - 先写 `PerceptionSourcePowerDefaultsTests.swift`，再改协议与 §5.9。
  - 最小验证：`swift test --filter PerceptionSourcePowerDefaultsTests`；`cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO`
- **Step 8：App 观测与调试面板（§5.10、§5.11）**
  - 最小验证：`xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO`
- **Step 9：真机测量（由用户执行，实施方整理数据）**
  - 本单完成并通过 task-review-loop 后，用户按 `specs/008-always-on-power/quickstart.md` 第一节，在 Release 构建上录制场景 A–D 各 10 分钟（R1），再在场景 A 下用"背景预览"分别测正常 / 深色 / 近黑各 5 分钟（R6）。测量期间调试面板必须关闭（背景预览切换后退出面板再计时）。
  - 实施方把用户提供的数字填入 `research.md`"实测结果"表的"基线"列与"背景颜色对比"行，并在 R1、R6 的状态栏改为"已测"。若 R6 显示深色背景的显示功耗下降不到 10%，在 research D3 下追加一行说明"背景收益有限，以亮度调暗为主"，D3 色值不改。

### 7. 确定性测试矩阵与验收门禁

#### 7.1 测试矩阵（严禁非确定性断言；全部使用固定时间戳，不使用真实时钟）

| 目标测试文件 | 覆盖类别 | 测试场景 | 必须写死的断言底线 |
| :--- | :--- | :--- | :--- |
| `PresenceTierPolicyTests` | 正例 PT-1/3 | 默认参数，t=0 无脸 `update`，之后每 1 s 无脸 `update` 到 t=120 | t=119 时 `tier == .present` 且 `remainingUntilAway(at:119) == 1`；t=120 时 `tier == .away` |
| 同上 | 正例 PT-2 | t=0…100 每秒有脸，之后无脸 | t=219 `.present`，t=220 `.away` |
| 同上 | 正例 PT-2 冻结 | t=0 起 `isAssistantSpeaking=true` 持续到 t=500，再无信号 | t=500 `.present` 且 `remainingUntilAway(at:500) == nil`；t=501 `remainingUntilAway == 119`；t=620 `.away` |
| 同上 | 正例 PT-4 | 进入 away 后 `record(.touch)`、`.gesture`、`.userSpeechStarted` 各一轮 | 每次返回 `.present`，`lastPresentAt == 事件时间` |
| 同上 | 正例 PT-5 | away 后 t=a 有脸、t=a+0.05 有脸、t=a+0.10 有脸 | 前两次 `.away`，第三次 `.present` |
| 同上 | 边界 PT-5 | away 后 t=a 有脸、t=a+0.05 无脸、t=a+0.12 有脸、t=a+0.20 有脸 | t=a+0.20 仍为 `.away`（重新计时，需到 a+0.22） |
| 同上 | 正例 PT-6 | away 后 `isDebugPanelPresented=true` | 立即 `.present` |
| 同上 | 边界 PT-7 | 先 t=10 `update`，再 t=5 `update(有脸)` 与 `record(.touch)` | 状态与 `lastPresentAt` 均不变；`.nan` / `.infinity` 时间同样不变 |
| 同上 | 边界 PT-8 | present 无脸 60 s 后把 `awayAfter` 改为 30，再 `update` | 下一次 `update` 即 `.away`；在 away 中把 `awayAfter` 改为 600 后 `update(无脸)` 仍为 `.away` |
| 同上 | 边界 参数夹紧 | `awayAfter` 设 5、1000、`.nan`；`faceConfirmDuration` 设 -1、`.infinity` | 分别为 10、600、120；0、0.10 |
| 同上 | 正例 reset | away 中 `reset(at: t)` | `tier == .present`、`lastPresentAt == t`、`remainingUntilAway(at:t) == 120` |
| `PowerProfileResolverTests` | 正例 PP-1 | 默认条件 present / away | present：ceiling 12、scout 3；away：ceiling 2、scout 2；away `isDisplayDimmed == usesAwayBackground == true` |
| 同上 | 正例 PP-2 | present + `.serious` / `.critical` | ceiling 5 / 0；scout 3 / 0 |
| 同上 | 正例 PP-3 | present + 低电量 | ceiling 5、scout 2 |
| 同上 | 正例 PP-4 | `configuredGestureHz` = 20 / -1 / `.nan` / 1 | ceiling 15 / 0 / 0 / 1；configured=1 时 scout 1 |
| 同上 | 正例 PP-5 | `supportsReducedFaceTrackingRate=true`：present nominal / away / present serious / present 低电量 / away + 拍照锁定 | `.full` / `.reduced` / `.reduced` / `.reduced` / `.full` |
| 同上 | 边界 PP-5 | `supportsReducedFaceTrackingRate=false` + away | `.full` |
| 同上 | 正例 PP-6 | away + 拍照锁定 | ceiling 12、scout 3、`isDisplayDimmed == false`（防御按在场） |
| 同上 | 正例 PP-6 | `supportsReducedRenderRate=true` present / away | `.full` / `.reduced` |
| `BrightnessSessionTests` | 正例 BS-1 | user 0.5 / 0.1 / 0.05 时 `target(dimmed:true)` | 0.2 / 0.08 / 0.05（容差 1e-9） |
| 同上 | 正例 BS-2 | 新建后 `target(dimmed:false)`；`didApply(0.2)` 后再取 | `nil`；0.5 |
| 同上 | 正例 BS-4 | user 0.5，`didApply(0.2)`，`observe(0.21)` | 忽略：`userBrightness == 0.5`、未挂起 |
| 同上 | 正例 BS-4/3 | user 0.5，`didApply(0.2)`，`observe(0.8)` | `userBrightness == 0.8`、`isSuspendedByUser`、两种 `target` 均 `nil`、`restoreValue() == nil` |
| 同上 | 正例 BS-5 | 上例后 `beginDimCycle()` | `target(dimmed:true) == 0.32` |
| 同上 | 正例 BS-4 | 从未 apply，`observe(0.7)` | `userBrightness == 0.7`，未挂起 |
| 同上 | 正例 BS-6 | 从未 apply / apply 后 | `nil` / `userBrightness` |
| 同上 | 边界 BS-7 | `init(userBrightness: .nan)`、`init(1.5)`、`didApply(.nan)`、`observe(-1)`，参数 `dimRatio: 2` | 0.5、1.0、不变、按 0 处理、`params.dimRatio == 1` |
| `EmissionThrottleTests` | 正例 | 间隔 0.1：t=0、0.05、0.1、0.15、0.2 | true、false、true、false、true |
| 同上 | 正例 force | t=0 后 t=0.01 `force: true`，再 t=0.05 | true、true、false（计时从 0.01 重置） |
| 同上 | 边界 | t=1 后 t=0.5；`.nan` 不带 force / 带 force | true；false / true（且之后 t=1.05 判定基于 0.5） |
| 同上 | 边界 | `minimumInterval: -1` / `.nan` | 每次都放行 |
| `AdaptiveGestureRateTests` | 正例 | `init()` 未见手 | `effectiveRate == 12` |
| 同上 | 正例 | `setRates(12, 3)`；t=0 `observeHands(1)`；查询 t=1、2、2.01 | 12、12、3 |
| 同上 | 边界 | `observeHands(0)`；`.nan` 时间 | 不改变状态 |
| 同上 | 边界 | `setRates(20, 30)`、`setRates(.nan, 3)`、`setRates(5, -1)` | (15, 15)、(0, 0)、(5, 0) |
| 同上 | 边界 | `setRates(0, 0)` 且刚见过手 | 0 |
| 同上 | 正例 reset | 见手后 `reset()` | 立即回到 scout |
| 同上 | 交叉一致 | 对 `.nominal`、`.fair`、`.serious`、`.critical`：`PowerProfileResolver.resolve(PowerConditions(thermalState: s, configuredGestureHz: 15)).gestureCeilingHz` | 等于 `min(15, ThermalGesturePolicy.maxRate(for: s))` |
| `PerceptionSourcePowerDefaultsTests` | 兼容回归 | `ScriptedPerceptionSource` 调 `setGestureRates(ceilingHz: 7, scoutHz: 2)` 后读其内部频率（`@testable`；若无可读接口，改为测试内定义一个记录调用的 `PerceptionSource` 桩） | 等价于 `setGestureRate(7)`；`setFaceTrackingRate(.reduced)` 不崩溃、不改变频率 |
| 既有全量 | 兼容回归 | 全部既有测试 | 全绿，数量 = 基线 + 本单新增 |

#### 7.2 完整门禁命令清单

```bash
# 1. 目标单测
cd Packages/MiniMateKit && swift test --filter "PresenceTierPolicyTests|PowerProfileResolverTests|BrightnessSessionTests|EmissionThrottleTests|AdaptiveGestureRateTests|PerceptionSourcePowerDefaultsTests"
# 2. 全量测试
cd Packages/MiniMateKit && swift test
# 3. iOS 编译
cd Packages/MiniMateKit && xcodebuild -scheme MMPerception -destination 'generic/platform=iOS' build CODE_SIGNING_ALLOWED=NO
xcodebuild -project App/MiniMate.xcodeproj -scheme MiniMate -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO
# 4. 仓库状态
git status
git diff --stat
```

### 8. 项目附加产出要求

- `research.md` 实测结果由 §6 Step 9 填写。
- 验收收口时（不在本单实施阶段）：`docs/CODEBASE_MAP.md` 的 MMCore / MMPerception 行补充 `Power/`（`PresenceTierPolicy`、`PowerProfileResolver`、`BrightnessSession`）、`EmissionThrottle`、`AdaptiveGestureRate`；`docs/HANDOFF_LEDGER.md` 第 3 节追加本单摘要与全量单测数。

### 9. 实施方偏差止损规则（固定条款）

- **可自决微调**：内部私有变量名、局部辅助函数拆分、注释与格式调整（不改变对外契约与测试预期）。
- **必须立即停工上报（严禁擅自绕过）**：
  1. 发现既定签名/契约与仓库现状冲突；
  2. 需要修改文件改动表之外的文件；
  3. 需要改写既有测试的预期断言；
  4. 需要放宽安全、只读或隔离红线；
  5. 实测发现新的第三方库或环境阻断问题；
  6. （本单特有）任何改动会让调试面板关闭时的运行行为与 `83570bb` 不同。

---

## 复审闭环记录（实施后由 task-review-loop 追加）

- **结论**：Round 1 标准档复审一致通过（阻断项 = 0），零修改指纹核验一致。
- **执行通道**：
  - 实施：隔离单节点 `implementer`（Gemini 4 Neon Medium，继承主会话）完成 Step 1–Step 8。
  - 复审：隔离单节点只读 `reviewer`（Gemini 4 Neon High，标准档）。
- **每轮问题与处置**：
  - Round 1：阻断项 0；非阻断建议 1 条（`AvatarScreen.swift` `handleForeground()` 末尾可补 `&& isSceneActive` 守卫极端退后台竞态），记录留待 US2 接线时顺手补齐。
- **最终门禁实测（基于最终代码，实施员与审查员双验证）**：
  - 目标单测：`38/38`（`6 suites`，`MMCoreTests` 29 + `MMPerceptionTests` 9）。
  - 全量单测：`710/710`（`76 suites`，基线 672 + 新增 38）。
  - 编译：`MMPerception` iOS（`generic/platform=iOS`）与 `MiniMate` App（`generic/platform=iOS Simulator`）均 `BUILD SUCCEEDED`。
- **待办**：Step 9 真机基线（R1 A–D）与背景色对比（R6）待用户在 Release 构建上实测后回写 `specs/008-always-on-power/research.md`。
