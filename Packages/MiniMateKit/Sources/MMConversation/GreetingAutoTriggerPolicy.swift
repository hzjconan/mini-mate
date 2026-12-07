import MMCore

/// 009：首次自动问候触发评估输入；调用方负责把 nil/未知状态解析为保守值。
public struct GreetingAutoTriggerInput: Sendable, Equatable {
    public var hasConsumedFirstGreeting: Bool
    public var connectionState: ConnectionState
    public var isEngineIdle: Bool
    public var isAvatarScreenVisible: Bool
    public var isAppActive: Bool
    public var isMuted: Bool
    public var isCapturePaused: Bool
    public var isOfflineTransport: Bool

    public init(
        hasConsumedFirstGreeting: Bool,
        connectionState: ConnectionState,
        isEngineIdle: Bool,
        isAvatarScreenVisible: Bool,
        isAppActive: Bool,
        isMuted: Bool,
        isCapturePaused: Bool,
        isOfflineTransport: Bool
    ) {
        self.hasConsumedFirstGreeting = hasConsumedFirstGreeting
        self.connectionState = connectionState
        self.isEngineIdle = isEngineIdle
        self.isAvatarScreenVisible = isAvatarScreenVisible
        self.isAppActive = isAppActive
        self.isMuted = isMuted
        self.isCapturePaused = isCapturePaused
        self.isOfflineTransport = isOfflineTransport
    }
}

public enum GreetingAutoTriggerReason: String, Sendable, Equatable {
    case ready
    case alreadyConsumed
    case notConnected
    case engineBusy
    case notForeground
    case mutedOrPaused
    case offline
}

public struct GreetingAutoTriggerEvaluation: Sendable, Equatable {
    public var shouldFire: Bool
    public var shouldRemainPending: Bool
    public var reason: GreetingAutoTriggerReason

    public init(shouldFire: Bool, shouldRemainPending: Bool, reason: GreetingAutoTriggerReason) {
        self.shouldFire = shouldFire
        self.shouldRemainPending = shouldRemainPending
        self.reason = reason
    }
}

public enum GreetingAutoTriggerPolicy {
    /// AT-1 → AT-7 严格短路；不得改序。
    public static func evaluate(_ input: GreetingAutoTriggerInput) -> GreetingAutoTriggerEvaluation {
        if input.hasConsumedFirstGreeting {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: false, reason: .alreadyConsumed)
        }
        if input.isOfflineTransport {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: true, reason: .offline)
        }
        if case .connected = input.connectionState {
        } else {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: true, reason: .notConnected)
        }
        if !input.isAvatarScreenVisible || !input.isAppActive {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: true, reason: .notForeground)
        }
        if input.isMuted || input.isCapturePaused {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: true, reason: .mutedOrPaused)
        }
        if !input.isEngineIdle {
            return GreetingAutoTriggerEvaluation(shouldFire: false, shouldRemainPending: true, reason: .engineBusy)
        }
        return GreetingAutoTriggerEvaluation(shouldFire: true, shouldRemainPending: false, reason: .ready)
    }
}
