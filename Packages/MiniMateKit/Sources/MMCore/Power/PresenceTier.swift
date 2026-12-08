import Foundation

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
    ) {
        self.isFaceTracked = isFaceTracked
        self.isAssistantSpeaking = isAssistantSpeaking
        self.isUserTurnActive = isUserTurnActive
        self.isDebugPanelPresented = isDebugPanelPresented
        self.isPhotoFlowActive = isPhotoFlowActive
    }

    /// 除人脸外的持续型信号任一为 true。
    public var hasHoldSignal: Bool {
        isAssistantSpeaking || isUserTurnActive || isDebugPanelPresented || isPhotoFlowActive
    }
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

    private var _awayAfter: TimeInterval
    private var _faceConfirmDuration: TimeInterval

    /// 读写都经过夹紧：非有限值 → defaultAwayAfter；有限值夹到 awayAfterRange。
    public var awayAfter: TimeInterval {
        get { _awayAfter }
        set { _awayAfter = Self.clampAwayAfter(newValue) }
    }

    /// 非有限值 → default；负值 → 0。
    public var faceConfirmDuration: TimeInterval {
        get { _faceConfirmDuration }
        set { _faceConfirmDuration = Self.clampFaceConfirmDuration(newValue) }
    }

    public init(
        awayAfter: TimeInterval = defaultAwayAfter,
        faceConfirmDuration: TimeInterval = defaultFaceConfirmDuration
    ) {
        self._awayAfter = Self.clampAwayAfter(awayAfter)
        self._faceConfirmDuration = Self.clampFaceConfirmDuration(faceConfirmDuration)
    }

    private static func clampAwayAfter(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return defaultAwayAfter }
        return min(max(value, awayAfterRange.lowerBound), awayAfterRange.upperBound)
    }

    private static func clampFaceConfirmDuration(_ value: TimeInterval) -> TimeInterval {
        guard value.isFinite else { return defaultFaceConfirmDuration }
        return max(0, value)
    }
}

public struct PresenceTierPolicy: Sendable, Equatable {
    private static let eps: TimeInterval = 1e-9

    public var params: PresenceTierPolicyParams
    public private(set) var tier: PresenceTier = .present
    public private(set) var lastPresentAt: TimeInterval?

    private var faceSeenSince: TimeInterval?
    private var lastTimestamp: TimeInterval?
    private var isHeld: Bool = false

    public init(params: PresenceTierPolicyParams = PresenceTierPolicyParams()) {
        self.params = params
    }

    @discardableResult
    public mutating func update(_ inputs: PresenceInputs, at time: TimeInterval) -> PresenceTier {
        guard acceptTimestamp(time) else { return tier }
        isHeld = inputs.hasHoldSignal

        switch tier {
        case .present:
            if inputs.isFaceTracked || isHeld || lastPresentAt == nil {
                lastPresentAt = time
            } else if time - lastPresentAt! + Self.eps >= params.awayAfter {
                tier = .away
                faceSeenSince = nil
            }
        case .away:
            if isHeld {
                enterPresent(time)
            } else if inputs.isFaceTracked {
                if faceSeenSince == nil {
                    faceSeenSince = time
                }
                if time - faceSeenSince! + Self.eps >= params.faceConfirmDuration {
                    enterPresent(time)
                }
            } else {
                faceSeenSince = nil
            }
        }

        return tier
    }

    @discardableResult
    public mutating func record(_ event: PresenceEvent, at time: TimeInterval) -> PresenceTier {
        guard acceptTimestamp(time) else { return tier }
        if tier == .away {
            enterPresent(time)
        } else {
            lastPresentAt = time
        }
        return tier
    }

    public func remainingUntilAway(at time: TimeInterval) -> TimeInterval? {
        guard tier == .present, !isHeld, let lastPresentAt, time.isFinite else {
            return nil
        }
        return max(0, params.awayAfter - (time - lastPresentAt))
    }

    public mutating func reset(at time: TimeInterval) {
        guard time.isFinite else { return }
        tier = .present
        lastPresentAt = time
        faceSeenSince = nil
        isHeld = false
        lastTimestamp = time
    }

    private mutating func acceptTimestamp(_ time: TimeInterval) -> Bool {
        guard time.isFinite else { return false }
        if let lastTimestamp, time < lastTimestamp {
            return false
        }
        lastTimestamp = time
        return true
    }

    private mutating func enterPresent(_ time: TimeInterval) {
        tier = .present
        lastPresentAt = time
        faceSeenSince = nil
    }
}
