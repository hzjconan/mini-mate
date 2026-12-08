# Data Model: 常亮陪伴下的能耗优化

**Feature**: `008-always-on-power`

除标注 App 的类型外，均为纯逻辑、`Sendable` 值类型，可在 macOS 上测试（宪章 V）。

## MMCore

### PresenceTier

```swift
public enum PresenceTier: String, Sendable, Equatable {
    case present   // 在场
    case away      // 无人
}
```

### PresenceInputs（持续型信号，每次求值时给出当前值）

```swift
public struct PresenceInputs: Sendable, Equatable {
    public var isFaceTracked: Bool
    public var isAssistantSpeaking: Bool      // assistantSpeechStarted … Ended / Interrupted
    public var isUserTurnActive: Bool         // userSpeechStarted … 本轮结束
    public var isDebugPanelPresented: Bool
    public var isPhotoFlowActive: Bool        // 005 落地前恒为 false
}
```

### PresenceEvent（瞬时信号）

```swift
public enum PresenceEvent: Sendable, Equatable {
    case touch
    case gesture
    case userSpeechStarted
}
```

### PresenceTierPolicyParams

| 字段 | 默认 | 范围 | 说明 |
|---|---|---|---|
| `awayAfter` | 120 s | 10–600 s（夹紧，非有限值回退默认） | 无人判定时长，调试滑块写入 |
| `faceConfirmDuration` | 0.10 s | ≥ 0 | `away` 下人脸需持续追踪多久才回到 `present` |

### PresenceTierPolicy

```swift
public struct PresenceTierPolicy: Sendable, Equatable {
    public var params: PresenceTierPolicyParams
    public private(set) var tier: PresenceTier          // 初始 .present
    public private(set) var lastPresentAt: TimeInterval?

    public mutating func record(_ event: PresenceEvent, at time: TimeInterval) -> PresenceTier
    public mutating func update(_ inputs: PresenceInputs, at time: TimeInterval) -> PresenceTier
    /// 距离进入 away 的剩余秒数；处于 away 或被持续型信号冻结时返回 nil。
    public func remainingUntilAway(at time: TimeInterval) -> TimeInterval?
    public mutating func reset(at time: TimeInterval)    // 回到 present 并以 time 为最近在场时间
}
```

行为约定见 contracts/presence-power.md PT-1–PT-8。

### PowerConditions / PowerProfile

```swift
public enum FaceTrackingRate: String, Sendable, Equatable {
    case full      // 设备默认格式（参考设备 60 fps）
    case reduced   // 30 fps 格式（R2 通过后才可能被选用）
}

public enum RenderRate: String, Sendable, Equatable {
    case full
    case reduced   // R5 通过后才可能被选用
}

public struct PowerConditions: Sendable, Equatable {
    public var tier: PresenceTier
    public var thermalState: ProcessInfo.ThermalState
    public var isLowPowerModeEnabled: Bool
    public var isPhotoFlowLocked: Bool
    public var configuredGestureHz: Double          // 默认 12
    public var supportsReducedFaceTrackingRate: Bool // R2 结论 + 设备能力
    public var supportsReducedRenderRate: Bool       // R5 结论
}

public struct PowerProfile: Sendable, Equatable {
    public var gestureCeilingHz: Double   // 0...15
    public var gestureScoutHz: Double     // 0...gestureCeilingHz
    public var faceTrackingRate: FaceTrackingRate
    public var renderRate: RenderRate
    public var isDisplayDimmed: Bool
    public var usesAwayBackground: Bool
}

public enum PowerProfileResolver {
    public static func resolve(_ conditions: PowerConditions) -> PowerProfile
}
```

解析表见 contracts/presence-power.md PP-1–PP-6。

### BrightnessSession

记录"用户原亮度"并判断用户是否手动改过亮度。App 层的亮度控制器只按它的输出读写系统亮度。

```swift
public struct BrightnessSessionParams: Sendable, Equatable {
    public var dimRatio: Double = 0.4
    public var dimFloor: Double = 0.08
    public var overrideTolerance: Double = 0.02
}

public struct BrightnessSession: Sendable, Equatable {
    public private(set) var userBrightness: Double     // 进入形象页时记录；用户手动修改后更新
    public private(set) var lastAppliedBrightness: Double?
    public private(set) var isSuspendedByUser: Bool     // 用户手动改过，直到下一次 away 前不再覆盖

    public init(userBrightness: Double, params: BrightnessSessionParams = .init())
    /// 目标亮度；nil 表示不要写系统亮度。
    public func target(dimmed: Bool) -> Double?
    /// App 每次写入系统亮度后调用。
    public mutating func didApply(_ value: Double)
    /// 收到系统亮度变化通知时调用；与 lastApplied 偏差超过容差即视为用户手动修改。
    public mutating func observeSystemBrightness(_ value: Double)
    /// 回到 present 后再次进入 away 时调用，解除用户挂起。
    public mutating func beginDimCycle()
    /// 离开页面 / 后台时应写回的值；从未写过亮度时为 nil。
    public func restoreValue() -> Double?
}
```

### EmissionThrottle

```swift
public struct EmissionThrottle: Sendable, Equatable {
    public init(minimumInterval: TimeInterval)
    public mutating func shouldEmit(at time: TimeInterval, force: Bool = false) -> Bool
}
```

- `force == true` 总是放行并重置计时；时间倒退时放行（与 `MachHostTimeThrottle` 一致）。

## MMPerception

### AdaptiveGestureRate

```swift
public struct AdaptiveGestureRateParams: Sendable, Equatable {
    public var boostHoldDuration: TimeInterval = 2.0   // 最后一次见到手之后保持高频的时长
}

public struct AdaptiveGestureRate: Sendable, Equatable {
    public private(set) var ceilingHz: Double     // 来自 PowerProfile，再与热状态取 min
    public private(set) var scoutHz: Double
    public mutating func setRates(ceilingHz: Double, scoutHz: Double)
    public mutating func observeHands(count: Int, at time: TimeInterval)
    public func effectiveRate(at time: TimeInterval) -> Double
    public mutating func reset()
}
```

- 有手（或手消失后不足 `boostHoldDuration`）→ `ceilingHz`；否则 `scoutHz`。
- `ceilingHz == 0` 时恒为 0（关闭），且 `reset()` 清理分类器状态（沿用现有热降频清理逻辑）。

### ThermalGesturePolicy（修改）

（US4 执行单落地）

| 热状态 | 现值 | 新值 |
|---|---|---|
| `.nominal` | 15 | 15 |
| `.fair` | 15 | 8 |
| `.serious` | 5 | 5 |
| `.critical` | 0 | 0 |

`ARKitPerceptionSource` 内部仍按热状态取 min 作为兜底（与 App 层 `PowerProfileResolver` 重复取 min 无副作用）。

## App（iOS only，真机验收）

| 类型 | 职责 |
|---|---|
| `ScreenBrightnessController`（`@MainActor`） | 持有 `BrightnessSession`；用 `windowScene.screen` 读写亮度（R3）；按 D3 参数做过渡动画（仅过渡期间运行定时步进）；订阅亮度变化通知；在离开页面 / 后台时写回 `restoreValue()` |
| `AvatarScene` 新增状态 | `presenceTier`、`awayTimeoutSeconds`（默认 120，滑块写入）、`remainingUntilAway`、`powerProfile`、`isLowPowerModeEnabled`、`faceTrackingRate`；以及持有 `PresenceTierPolicy` 与 `ScreenBrightnessController` |
| 形象页背景 | 按 `powerProfile.usesAwayBackground` 与配色方案在正常背景与 D3 无人背景之间插值过渡 |

## 新指标

| 名称 | 定义 | 记录位置 |
|---|---|---|
| `M_wake` | `away` 下人脸首次被追踪的帧时间戳 → 亮度恢复动画第一次写入系统亮度的时间差 | `LatencyRecorder`，调试面板指标页显示 p50 / p90，可导出 |
