import Foundation

/// 按最小时间间隔节流的纯逻辑门控，支持强制放行与时间倒退保护。
public struct EmissionThrottle: Sendable, Equatable {
    private static let eps: TimeInterval = 1e-9

    public let minimumInterval: TimeInterval
    private var lastEmittedAt: TimeInterval?

    public init(minimumInterval: TimeInterval) {
        if minimumInterval.isFinite, minimumInterval > 0 {
            self.minimumInterval = minimumInterval
        } else {
            self.minimumInterval = 0
        }
    }

    public mutating func shouldEmit(at time: TimeInterval, force: Bool = false) -> Bool {
        guard time.isFinite else { return force }
        if force
            || lastEmittedAt == nil
            || time < lastEmittedAt!
            || time - lastEmittedAt! + Self.eps >= minimumInterval
        {
            lastEmittedAt = time
            return true
        }
        return false
    }

    public mutating func reset() {
        lastEmittedAt = nil
    }
}
