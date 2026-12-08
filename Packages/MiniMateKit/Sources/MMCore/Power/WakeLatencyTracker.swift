import Foundation

/// 测量 M_wake：无人档下首次追踪到人脸至亮度恢复首次写入的时间差（秒）。
public struct WakeLatencyTracker: Sendable, Equatable {
    public let timeout: TimeInterval
    public private(set) var pendingStartedAt: TimeInterval?

    public init(timeout: TimeInterval = 3.0) {
        self.timeout = timeout.isFinite ? max(timeout, 0.1) : 3.0
    }

    /// 在 PresenceTierPolicy.update 之前调用：
    /// - 仅 tier == .away && isFaceTracked == true 且未武装时记录首次帧时间戳；连续有脸保持首帧。
    /// - tier == .away && isFaceTracked == false 时清零（与 PT-5 一致）。
    /// - tier == .present 时不做任何修改。
    public mutating func observeFaceFrame(
        isFaceTracked: Bool,
        tier: PresenceTier,
        at timestamp: TimeInterval
    ) {
        guard timestamp.isFinite else { return }
        guard tier == .away else { return }

        if isFaceTracked {
            if pendingStartedAt == nil {
                pendingStartedAt = timestamp
            }
        } else {
            pendingStartedAt = nil
        }
    }

    /// 亮度恢复首次写入时调用；0 <= latency < timeout 返回样本（秒）并清零，否则清零返回 nil。
    public mutating func observeFirstRestoreWrite(at timestamp: TimeInterval) -> TimeInterval? {
        guard timestamp.isFinite, let startedAt = pendingStartedAt else {
            return nil
        }

        pendingStartedAt = nil
        let latency = timestamp - startedAt
        guard latency >= 0, latency < timeout else {
            return nil
        }
        return latency
    }

    public mutating func reset() {
        pendingStartedAt = nil
    }
}
