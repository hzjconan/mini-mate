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
    ) {
        self.dimDuration = dimDuration.isFinite ? max(0, dimDuration) : Self.defaultDimDuration
        self.restoreDuration = restoreDuration.isFinite ? max(0, restoreDuration) : Self.defaultRestoreDuration
        self.stepHz = stepHz.isFinite ? min(max(stepHz, 1.0), 30.0) : Self.defaultStepHz
        self.notificationGraceDuration = notificationGraceDuration.isFinite
            ? max(0, notificationGraceDuration)
            : Self.defaultNotificationGraceDuration
    }
}

public struct BrightnessRampStep: Sendable, Equatable {
    public var brightness: Double
    public var isFinished: Bool
    public var isFirstRestoreWrite: Bool

    public init(brightness: Double, isFinished: Bool, isFirstRestoreWrite: Bool) {
        self.brightness = brightness
        self.isFinished = isFinished
        self.isFirstRestoreWrite = isFirstRestoreWrite
    }
}

public struct BrightnessTransitionCoordinator: Sendable, Equatable {
    private static let zeroDiffTolerance: Double = 1e-4
    private static let eps: Double = 1e-9

    private struct ActiveRamp: Sendable, Equatable {
        var from: Double
        var to: Double
        var startedAt: TimeInterval
        var duration: TimeInterval
        var isRestore: Bool
        var hasEmittedRestoreWrite: Bool
    }

    private struct GuardWindow: Sendable, Equatable {
        var low: Double
        var high: Double
        var expiresAt: TimeInterval
    }

    public private(set) var session: BrightnessSession
    public let transitionParams: BrightnessTransitionParams
    public private(set) var isDimmedRequested: Bool = false
    public private(set) var hasUnrestoredDim: Bool = false

    private var activeRamp: ActiveRamp?
    private var guardWindow: GuardWindow?

    public var isRampActive: Bool { activeRamp != nil }

    public init(
        userBrightness: Double,
        sessionParams: BrightnessSessionParams = BrightnessSessionParams(),
        transitionParams: BrightnessTransitionParams = BrightnessTransitionParams()
    ) {
        self.session = BrightnessSession(userBrightness: userBrightness, params: sessionParams)
        self.transitionParams = transitionParams
    }

    /// 切换目标暗/亮状态；需要立即写入首步时返回 BrightnessRampStep，否则返回 nil。
    public mutating func setDimmed(
        _ dimmed: Bool,
        currentScreenBrightness: Double,
        at now: TimeInterval
    ) -> BrightnessRampStep? {
        guard currentScreenBrightness.isFinite, now.isFinite else { return nil }
        let clampedCurrent = Self.clamp01(currentScreenBrightness)
        let wasDimmedRequested = isDimmedRequested
        isDimmedRequested = dimmed

        if dimmed {
            if !wasDimmedRequested {
                session.beginDimCycle()
            }
            guard let target = session.target(dimmed: true) else {
                return nil
            }
            if let ramp = activeRamp, !ramp.isRestore, abs(ramp.to - target) <= Self.zeroDiffTolerance {
                return nil
            }
            return startRamp(
                to: target,
                isRestore: false,
                duration: transitionParams.dimDuration,
                currentScreenBrightness: clampedCurrent,
                at: now
            )
        } else {
            guard hasUnrestoredDim || activeRamp != nil else {
                return nil
            }
            guard let target = session.target(dimmed: false) else {
                activeRamp = nil
                hasUnrestoredDim = false
                return nil
            }
            if let ramp = activeRamp, ramp.isRestore, abs(ramp.to - target) <= Self.zeroDiffTolerance {
                return nil
            }
            return startRamp(
                to: target,
                isRestore: true,
                duration: transitionParams.restoreDuration,
                currentScreenBrightness: clampedCurrent,
                at: now
            )
        }
    }

    /// 过渡定时步进；无活跃过渡或非有限时间戳返回 nil。
    public mutating func advanceRamp(at now: TimeInterval) -> BrightnessRampStep? {
        guard now.isFinite, var ramp = activeRamp else { return nil }

        let progress: Double
        if ramp.duration <= 0 {
            progress = 1.0
        } else {
            let elapsed = max(0, now - ramp.startedAt)
            progress = min(1.0, (elapsed + transitionParams.stepInterval) / ramp.duration)
        }

        let isFinished = progress >= 1.0 - 1e-12
        let value = isFinished ? ramp.to : (ramp.from + (ramp.to - ramp.from) * progress)
        let clampedValue = Self.clamp01(value)

        let isFirstRestoreWrite = ramp.isRestore && !ramp.hasEmittedRestoreWrite
        if isFirstRestoreWrite {
            ramp.hasEmittedRestoreWrite = true
        }

        session.didApply(clampedValue)

        if isFinished {
            activeRamp = nil
            if ramp.isRestore {
                hasUnrestoredDim = false
            }
            if var window = guardWindow {
                window.expiresAt = now + transitionParams.notificationGraceDuration
                guardWindow = window
            }
        } else {
            activeRamp = ramp
        }

        return BrightnessRampStep(
            brightness: clampedValue,
            isFinished: isFinished,
            isFirstRestoreWrite: isFirstRestoreWrite
        )
    }

    /// 同步立即恢复原亮度（willResignActive / handleBackground / handleScreenDisappear）；
    /// 仅当存在未恢复调暗或活跃过渡且 session.restoreValue() 非 nil 时返回目标值并更新自写宽限窗。
    public mutating func restoreImmediately(
        currentScreenBrightness: Double?,
        at now: TimeInterval
    ) -> Double? {
        guard now.isFinite else {
            activeRamp = nil
            return nil
        }

        let hadActiveRamp = activeRamp != nil
        let currentStart: Double?
        if hadActiveRamp {
            currentStart = session.lastAppliedBrightness
                ?? currentScreenBrightness.flatMap { $0.isFinite ? Self.clamp01($0) : nil }
        } else if let current = currentScreenBrightness, current.isFinite {
            currentStart = Self.clamp01(current)
        } else {
            currentStart = session.lastAppliedBrightness
        }

        activeRamp = nil

        guard hasUnrestoredDim || hadActiveRamp, let target = session.restoreValue() else {
            hasUnrestoredDim = false
            return nil
        }

        hasUnrestoredDim = false
        session.didApply(target)

        let low = min(currentStart ?? target, target)
        let high = max(currentStart ?? target, target)
        let expiresAt = now + transitionParams.notificationGraceDuration
        if let existing = guardWindow, existing.expiresAt >= now {
            guardWindow = GuardWindow(
                low: min(existing.low, low),
                high: max(existing.high, high),
                expiresAt: expiresAt
            )
        } else {
            guardWindow = GuardWindow(low: low, high: high, expiresAt: expiresAt)
        }

        return target
    }

    /// didBecomeActive 后若仍处于 isDimmedRequested、未被用户覆盖且当前未调暗，则启动平滑重新调暗（严禁调用 beginDimCycle）。
    public mutating func resumeAfterResignActive(
        currentScreenBrightness: Double,
        at now: TimeInterval
    ) -> BrightnessRampStep? {
        guard currentScreenBrightness.isFinite, now.isFinite else { return nil }
        guard isDimmedRequested, !hasUnrestoredDim, activeRamp == nil, !session.isSuspendedByUser else {
            return nil
        }
        guard let target = session.target(dimmed: true) else {
            return nil
        }
        return startRamp(
            to: target,
            isRestore: false,
            duration: transitionParams.dimDuration,
            currentScreenBrightness: Self.clamp01(currentScreenBrightness),
            at: now
        )
    }

    /// 处理系统亮度变化通知：
    /// - 命中活跃过渡或未过期收尾宽限窗的包络区间 [min - overrideTolerance, max + overrideTolerance] 时返回 false（判定为自触发滞后通知并屏蔽）；
    /// - 否则取消活跃过渡、清除宽限窗、转发至 session.observeSystemBrightness(_:) 并返回 true（若触发 isSuspendedByUser 则清零 hasUnrestoredDim）。
    @discardableResult
    public mutating func observeSystemBrightness(
        _ value: Double,
        at now: TimeInterval
    ) -> Bool {
        guard value.isFinite, now.isFinite else { return false }
        let clamped = Self.clamp01(value)

        if let window = guardWindow {
            if now <= window.expiresAt {
                let tol = session.params.overrideTolerance + Self.eps
                if clamped >= window.low - tol && clamped <= window.high + tol {
                    return false
                }
            } else {
                guardWindow = nil
            }
        }

        activeRamp = nil
        guardWindow = nil
        session.observeSystemBrightness(clamped)
        if session.isSuspendedByUser {
            hasUnrestoredDim = false
        }
        return true
    }

    private mutating func startRamp(
        to target: Double,
        isRestore: Bool,
        duration: TimeInterval,
        currentScreenBrightness clampedCurrent: Double,
        at now: TimeInterval
    ) -> BrightnessRampStep? {
        let startBrightness = activeRamp != nil
            ? (session.lastAppliedBrightness ?? clampedCurrent)
            : clampedCurrent

        if abs(target - startBrightness) <= Self.zeroDiffTolerance {
            if activeRamp != nil, var window = guardWindow {
                window.expiresAt = now + transitionParams.notificationGraceDuration
                guardWindow = window
            }
            activeRamp = nil
            if isRestore {
                hasUnrestoredDim = false
            }
            return nil
        }

        activeRamp = ActiveRamp(
            from: startBrightness,
            to: target,
            startedAt: now,
            duration: duration,
            isRestore: isRestore,
            hasEmittedRestoreWrite: false
        )

        let newLow = min(startBrightness, target)
        let newHigh = max(startBrightness, target)
        if let existing = guardWindow, existing.expiresAt >= now {
            guardWindow = GuardWindow(
                low: min(existing.low, newLow),
                high: max(existing.high, newHigh),
                expiresAt: .infinity
            )
        } else {
            guardWindow = GuardWindow(low: newLow, high: newHigh, expiresAt: .infinity)
        }

        if !isRestore {
            hasUnrestoredDim = true
        }

        return advanceRamp(at: now)
    }

    private static func clamp01(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
