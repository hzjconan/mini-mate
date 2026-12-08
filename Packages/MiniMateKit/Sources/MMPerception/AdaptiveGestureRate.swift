import Foundation

public struct AdaptiveGestureRateParams: Sendable, Equatable {
    private static let defaultBoostHoldDuration: TimeInterval = 2.0

    private var _boostHoldDuration: TimeInterval

    public var boostHoldDuration: TimeInterval {
        get { _boostHoldDuration }
        set { _boostHoldDuration = Self.clampBoostHoldDuration(newValue) }
    }

    public init(boostHoldDuration: TimeInterval = 2.0) {
        self._boostHoldDuration = Self.clampBoostHoldDuration(boostHoldDuration)
    }

    private static func clampBoostHoldDuration(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return defaultBoostHoldDuration }
        return max(0, value)
    }
}

public struct AdaptiveGestureRate: Sendable, Equatable {
    private static let eps: TimeInterval = 1e-9

    public var params: AdaptiveGestureRateParams
    public private(set) var ceilingHz: Double
    public private(set) var scoutHz: Double

    private var lastHandsSeenAt: TimeInterval?

    /// 默认 ceiling = scout = 12，等价于现有固定 12 Hz 行为。
    public init(
        ceilingHz: Double = 12,
        scoutHz: Double = 12,
        params: AdaptiveGestureRateParams = AdaptiveGestureRateParams()
    ) {
        self.params = params
        let clampedCeiling = Self.clampCeiling(ceilingHz)
        self.ceilingHz = clampedCeiling
        self.scoutHz = Self.clampScout(scoutHz, ceiling: clampedCeiling)
    }

    public mutating func setRates(ceilingHz: Double, scoutHz: Double) {
        let clampedCeiling = Self.clampCeiling(ceilingHz)
        self.ceilingHz = clampedCeiling
        self.scoutHz = Self.clampScout(scoutHz, ceiling: clampedCeiling)
    }

    public mutating func observeHands(count: Int, at time: TimeInterval) {
        guard time.isFinite, count > 0 else { return }
        lastHandsSeenAt = max(lastHandsSeenAt ?? time, time)
    }

    public func effectiveRate(at time: TimeInterval) -> Double {
        guard ceilingHz > 0 else { return 0 }
        if let lastHandsSeenAt,
           time.isFinite,
           time - lastHandsSeenAt <= params.boostHoldDuration + Self.eps
        {
            return ceilingHz
        }
        return scoutHz
    }

    public mutating func reset() {
        lastHandsSeenAt = nil
    }

    private static func clampCeiling(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 15)
    }

    private static func clampScout(_ value: Double, ceiling: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), ceiling)
    }
}
