import Foundation
import MMCore

/// 视线软闸门策略时间边界参数（T049 / 5A）。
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
    ) {
        self.notLookingToRaisedDuration = Self.sanitize(notLookingToRaisedDuration, fallback: 3.0)
        self.noFaceToPausedDuration = Self.sanitize(noFaceToPausedDuration, fallback: 30.0)
        self.pausedRecoveryLookingDuration = Self.sanitize(pausedRecoveryLookingDuration, fallback: 0.20)
    }

    private static func sanitize(_ value: TimeInterval, fallback: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return fallback }
        return max(0, value)
    }
}

/// 纯逻辑视线软闸门状态机（T049 / 5A）：将人脸追踪与注视状态映射为 `.normal` / `.raised` / `.paused`。
public struct GazeGatePolicy: Sendable, Equatable {
    private static let epsilon: TimeInterval = 1e-9

    public var params: GazeGatePolicyParams
    public private(set) var decision: GazeGateDecision = .normal

    private var notLookingStartedAt: TimeInterval?
    private var noFaceStartedAt: TimeInterval?
    private var recoveryLookingStartedAt: TimeInterval?
    private var lastTimestamp: TimeInterval?

    public init(params: GazeGatePolicyParams = GazeGatePolicyParams()) {
        self.params = params
    }

    @discardableResult
    public mutating func update(
        isFaceTracked: Bool,
        isLookingAtScreen: Bool,
        at timestamp: TimeInterval
    ) -> GazeGateDecision {
        guard timestamp.isFinite else { return decision }
        if let last = lastTimestamp, timestamp < last {
            return decision
        }
        lastTimestamp = timestamp

        let looking = isFaceTracked && isLookingAtScreen

        switch decision {
        case .normal:
            if looking {
                notLookingStartedAt = nil
                noFaceStartedAt = nil
            } else if isFaceTracked {
                noFaceStartedAt = nil
                if notLookingStartedAt == nil {
                    notLookingStartedAt = timestamp
                }
                if let started = notLookingStartedAt,
                   timestamp - started + Self.epsilon >= params.notLookingToRaisedDuration
                {
                    decision = .raised
                }
            } else {
                if noFaceStartedAt == nil {
                    noFaceStartedAt = timestamp
                }
                if notLookingStartedAt == nil {
                    notLookingStartedAt = timestamp
                }
                if let noFaceStarted = noFaceStartedAt,
                   timestamp - noFaceStarted + Self.epsilon >= params.noFaceToPausedDuration
                {
                    decision = .paused
                    recoveryLookingStartedAt = nil
                } else if let notLookingStarted = notLookingStartedAt,
                          timestamp - notLookingStarted + Self.epsilon >= params.notLookingToRaisedDuration
                {
                    decision = .raised
                }
            }

        case .raised:
            if looking {
                notLookingStartedAt = nil
                noFaceStartedAt = nil
                recoveryLookingStartedAt = nil
                decision = .normal
            } else if isFaceTracked {
                noFaceStartedAt = nil
            } else {
                if noFaceStartedAt == nil {
                    noFaceStartedAt = timestamp
                }
                if let noFaceStarted = noFaceStartedAt,
                   timestamp - noFaceStarted + Self.epsilon >= params.noFaceToPausedDuration
                {
                    decision = .paused
                    recoveryLookingStartedAt = nil
                }
            }

        case .paused:
            if looking {
                if recoveryLookingStartedAt == nil {
                    recoveryLookingStartedAt = timestamp
                }
                if let recoveryStarted = recoveryLookingStartedAt,
                   timestamp - recoveryStarted + Self.epsilon >= params.pausedRecoveryLookingDuration
                {
                    notLookingStartedAt = nil
                    noFaceStartedAt = nil
                    recoveryLookingStartedAt = nil
                    decision = .normal
                }
            } else {
                recoveryLookingStartedAt = nil
            }
        }

        return decision
    }

    public mutating func reset() {
        decision = .normal
        notLookingStartedAt = nil
        noFaceStartedAt = nil
        recoveryLookingStartedAt = nil
        lastTimestamp = nil
    }
}
