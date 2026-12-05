import Foundation

public enum ConversationRecordingEvent: Sendable, Equatable {
    case sessionStarted(UUID, Date)
    case turnFinished(UUID, RecordedTurn)
    case sessionEnded(UUID, Date)
}

public struct RecordedTurn: Sendable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date
    public let userText: String
    public let userEmotion: String?
    public let assistantText: String
    public let assistantEmotions: [String]
    public let wasInterrupted: Bool
    public let answerLatencyMs: Int?

    public init(
        id: UUID,
        startedAt: Date,
        endedAt: Date,
        userText: String,
        userEmotion: String?,
        assistantText: String,
        assistantEmotions: [String],
        wasInterrupted: Bool,
        answerLatencyMs: Int?
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.userText = userText
        self.userEmotion = userEmotion
        self.assistantText = assistantText
        self.assistantEmotions = assistantEmotions
        self.wasInterrupted = wasInterrupted
        self.answerLatencyMs = answerLatencyMs
    }
}
