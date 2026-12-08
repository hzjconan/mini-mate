import Foundation

/// 在线首字慢时决定是否插入预置垫场短句的纯逻辑策略（contracts/preset-phrases.md F-1 / F-2）。
public struct FillerPolicy: Sendable, Equatable {
    public var threshold: Duration
    public var minTurnsBetween: Int

    public init(
        threshold: Duration = .milliseconds(1200),
        minTurnsBetween: Int = 3
    ) {
        self.threshold = threshold
        self.minTurnsBetween = minTurnsBetween
    }

    public func shouldPlay(
        userSpeechEndedAt: TimeInterval,
        now: TimeInterval,
        firstTextArrived: Bool,
        currentTurn: Int,
        lastFillerTurn: Int?
    ) -> Bool {
        guard !firstTextArrived else { return false }
        guard userSpeechEndedAt.isFinite, now.isFinite else { return false }

        let elapsed = now - userSpeechEndedAt
        let thresholdSeconds = max(
            0,
            Double(threshold.components.seconds) + Double(threshold.components.attoseconds) / 1e18
        )
        guard elapsed + 1e-9 >= thresholdSeconds else { return false }

        if let lastFillerTurn {
            guard lastFillerTurn != currentTurn else { return false }
            let effectiveMinGap = max(1, minTurnsBetween)
            guard currentTurn - lastFillerTurn >= effectiveMinGap else { return false }
        }

        return true
    }
}
