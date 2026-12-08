import Foundation

public struct BrightnessSessionParams: Sendable, Equatable {
    public var dimRatio: Double
    public var dimFloor: Double
    public var overrideTolerance: Double

    public init(
        dimRatio: Double = 0.4,
        dimFloor: Double = 0.08,
        overrideTolerance: Double = 0.02
    ) {
        self.dimRatio = dimRatio.isFinite ? min(max(dimRatio, 0), 1) : 0.4
        self.dimFloor = dimFloor.isFinite ? min(max(dimFloor, 0), 1) : 0.08
        self.overrideTolerance = overrideTolerance.isFinite ? max(0, overrideTolerance) : 0.02
    }
}

public struct BrightnessSession: Sendable, Equatable {
    private static let eps: Double = 1e-9

    public let params: BrightnessSessionParams
    public private(set) var userBrightness: Double
    public private(set) var lastAppliedBrightness: Double?
    public private(set) var isSuspendedByUser: Bool = false

    /// userBrightness 非有限 → 0.5；有限值夹到 0...1。
    public init(
        userBrightness: Double,
        params: BrightnessSessionParams = BrightnessSessionParams()
    ) {
        self.params = params
        self.userBrightness = userBrightness.isFinite ? Self.clamp01(userBrightness) : 0.5
    }

    public func target(dimmed: Bool) -> Double? {
        guard !isSuspendedByUser else { return nil }
        if dimmed {
            return min(max(userBrightness * params.dimRatio, params.dimFloor), userBrightness)
        }
        return lastAppliedBrightness != nil ? userBrightness : nil
    }

    public mutating func didApply(_ value: Double) {
        guard value.isFinite else { return }
        lastAppliedBrightness = Self.clamp01(value)
    }

    public mutating func observeSystemBrightness(_ value: Double) {
        guard value.isFinite else { return }
        let clamped = Self.clamp01(value)
        guard let lastApplied = lastAppliedBrightness else {
            userBrightness = clamped
            return
        }
        if abs(clamped - lastApplied) > params.overrideTolerance + Self.eps {
            userBrightness = clamped
            isSuspendedByUser = true
            lastAppliedBrightness = nil
        }
    }

    public mutating func beginDimCycle() {
        isSuspendedByUser = false
    }

    public func restoreValue() -> Double? {
        lastAppliedBrightness != nil ? userBrightness : nil
    }

    private static func clamp01(_ value: Double) -> Double {
        min(max(value, 0), 1)
    }
}
