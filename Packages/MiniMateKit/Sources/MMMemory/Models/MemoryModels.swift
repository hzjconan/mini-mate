import Foundation
import MMCore
import SwiftData

struct StoredSession: Sendable, Equatable {
    let id: UUID
    let startedAt: Date
    let endedAt: Date?
    let vendor: String
    let mode: String
    let isSummarized: Bool
}

@Model
final class ConversationSession {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var endedAt: Date?
    var vendor: String
    var mode: String
    var isSummarized: Bool
    @Relationship(deleteRule: .cascade, inverse: \Turn.session) var turns: [Turn] = []
    @Relationship(deleteRule: .cascade, inverse: \SessionSummary.session) var summaries: [SessionSummary] = []

    init(_ record: StoredSession) {
        id = record.id
        startedAt = record.startedAt
        endedAt = record.endedAt
        vendor = record.vendor
        mode = record.mode
        isSummarized = record.isSummarized
    }

    var record: StoredSession {
        StoredSession(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            vendor: vendor,
            mode: mode,
            isSummarized: isSummarized
        )
    }
}

@Model
final class Turn {
    @Attribute(.unique) var id: UUID
    var startedAt: Date
    var endedAt: Date
    var userText: String
    var userEmotion: String?
    var assistantText: String
    var assistantEmotions: [String]
    var wasInterrupted: Bool
    var answerLatencyMs: Int?
    private(set) var sortKey: String
    var index: Int
    var session: ConversationSession?

    init(_ record: RecordedTurn, index: Int, session: ConversationSession) {
        id = record.id
        startedAt = record.startedAt
        endedAt = record.endedAt
        userText = record.userText
        userEmotion = record.userEmotion
        assistantText = record.assistantText
        assistantEmotions = record.assistantEmotions
        wasInterrupted = record.wasInterrupted
        answerLatencyMs = record.answerLatencyMs
        sortKey = record.id.uuidString
        self.index = index
        self.session = session
    }

    var record: RecordedTurn {
        RecordedTurn(
            id: id,
            startedAt: startedAt,
            endedAt: endedAt,
            userText: userText,
            userEmotion: userEmotion,
            assistantText: assistantText,
            assistantEmotions: assistantEmotions,
            wasInterrupted: wasInterrupted,
            answerLatencyMs: answerLatencyMs
        )
    }
}

struct StoredSummary: Sendable, Equatable {
    let id: UUID
    let kind: String
    let text: String
    let firstTurn: Int
    let lastTurn: Int
    let createdAt: Date
}

@Model
final class SessionSummary {
    @Attribute(.unique) var id: UUID
    var kind: String
    var text: String
    var firstTurn: Int
    var lastTurn: Int
    var createdAt: Date
    var session: ConversationSession?

    init(_ record: StoredSummary, session: ConversationSession) {
        id = record.id
        kind = record.kind
        text = record.text
        firstTurn = record.firstTurn
        lastTurn = record.lastTurn
        createdAt = record.createdAt
        self.session = session
    }

    var record: StoredSummary {
        StoredSummary(
            id: id,
            kind: kind,
            text: text,
            firstTurn: firstTurn,
            lastTurn: lastTurn,
            createdAt: createdAt
        )
    }
}

struct StoredFact: Sendable, Equatable {
    let id: UUID
    let category: String
    let key: String
    let content: String
    let sourceSessionID: UUID
    let createdAt: Date
    let lastConfirmedAt: Date
    let isObsolete: Bool
}

@Model
final class MemoryFact {
    @Attribute(.unique) var id: UUID
    var category: String
    var key: String
    var content: String
    var sourceSessionID: UUID
    var createdAt: Date
    var lastConfirmedAt: Date
    var isObsolete: Bool

    init(_ record: StoredFact) {
        id = record.id
        category = record.category
        key = record.key
        content = record.content
        sourceSessionID = record.sourceSessionID
        createdAt = record.createdAt
        lastConfirmedAt = record.lastConfirmedAt
        isObsolete = record.isObsolete
    }

    var record: StoredFact {
        StoredFact(
            id: id,
            category: category,
            key: key,
            content: content,
            sourceSessionID: sourceSessionID,
            createdAt: createdAt,
            lastConfirmedAt: lastConfirmedAt,
            isObsolete: isObsolete
        )
    }
}
