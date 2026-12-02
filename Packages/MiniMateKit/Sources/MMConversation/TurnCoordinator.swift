import Foundation

/// 单轮对话生命周期阶段。
public enum TurnPhase: Sendable, Equatable {
    case idle
    case listening
    case thinking
    case speaking
}

/// 纯逻辑单轮协调器：E-1 去重、打断/抢占与迟到事件按 turnID 丢弃。
public struct TurnCoordinator: Sendable {
    public private(set) var activeTurnID: UUID?
    public private(set) var phase: TurnPhase = .idle
    public private(set) var hasEmittedUserSpeechEnded: Bool = false
    public private(set) var hasEmittedAssistantSpeechStarted: Bool = false

    public init() {}

    /// 开启或沿用当前 listening 轮次；若此前处于 thinking/speaking 则作废旧 turn。
    public mutating func beginUserSpeech(
        turnID: UUID = UUID()
    ) -> (turnID: UUID, supersededTurnID: UUID?, shouldEmitOldAssistantSpeechEnded: Bool, isNewListeningTurn: Bool) {
        if phase == .listening, let activeTurnID {
            return (activeTurnID, nil, false, false)
        }

        let superseded = activeTurnID
        let shouldEmitOldAssistantSpeechEnded = superseded != nil && hasEmittedAssistantSpeechStarted
        activeTurnID = turnID
        phase = .listening
        hasEmittedUserSpeechEnded = false
        hasEmittedAssistantSpeechStarted = false
        return (turnID, superseded, shouldEmitOldAssistantSpeechEnded, true)
    }

    /// E-1：本地闸门关闭或服务端 speechEnded 取先到者；仅首次返回 `true`。
    public mutating func markUserSpeechEnded(for turnID: UUID) -> Bool {
        guard activeTurnID == turnID, !hasEmittedUserSpeechEnded else { return false }
        hasEmittedUserSpeechEnded = true
        if phase == .listening {
            phase = .thinking
        }
        return true
    }

    /// 校验事件是否属于当前活跃轮次。
    public func isActive(_ turnID: UUID) -> Bool {
        activeTurnID == turnID
    }

    /// 首次进入播报时返回 `true`。
    public mutating func markAssistantSpeechStarted(for turnID: UUID) -> Bool {
        guard activeTurnID == turnID, !hasEmittedAssistantSpeechStarted else { return false }
        hasEmittedAssistantSpeechStarted = true
        phase = .speaking
        return true
    }

    /// 正常播报结束；仅当 `turnID` 仍活跃且曾发出 `assistantSpeechStarted` 时返回 `true` 并回到 `.idle`。
    public mutating func finishTurn(_ turnID: UUID) -> Bool {
        guard activeTurnID == turnID, hasEmittedAssistantSpeechStarted else { return false }
        activeTurnID = nil
        phase = .idle
        hasEmittedUserSpeechEnded = false
        hasEmittedAssistantSpeechStarted = false
        return true
    }

    /// 主动取消/打断当前轮次。
    public mutating func cancelActiveTurn() -> (cancelledTurnID: UUID?, shouldEmitAssistantSpeechEnded: Bool) {
        let cancelled = activeTurnID
        let shouldEmit = cancelled != nil && hasEmittedAssistantSpeechStarted
        activeTurnID = nil
        phase = .idle
        hasEmittedUserSpeechEnded = false
        hasEmittedAssistantSpeechStarted = false
        return (cancelled, shouldEmit)
    }

    public mutating func reset() {
        activeTurnID = nil
        phase = .idle
        hasEmittedUserSpeechEnded = false
        hasEmittedAssistantSpeechStarted = false
    }
}
