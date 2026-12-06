import Foundation
import MMCore

public struct MemoryFactSnapshot: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let category: String
    public let key: String
    public let content: String
    public let sourceSessionID: UUID
    public let createdAt: Date
    public let lastConfirmedAt: Date
    public let isObsolete: Bool
    public init(id: UUID, category: String, key: String, content: String, sourceSessionID: UUID, createdAt: Date, lastConfirmedAt: Date, isObsolete: Bool) {
        self.id = id
        self.category = category
        self.key = key
        self.content = content
        self.sourceSessionID = sourceSessionID
        self.createdAt = createdAt
        self.lastConfirmedAt = lastConfirmedAt
        self.isObsolete = isObsolete
    }
}

public struct SummarySnapshot: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let sessionID: UUID
    public let kind: String
    public let text: String
    public let firstTurn: Int
    public let lastTurn: Int
    public let createdAt: Date
    public init(id: UUID, sessionID: UUID, kind: String, text: String, firstTurn: Int, lastTurn: Int, createdAt: Date) {
        self.id = id
        self.sessionID = sessionID
        self.kind = kind
        self.text = text
        self.firstTurn = firstTurn
        self.lastTurn = lastTurn
        self.createdAt = createdAt
    }
}

public struct MemoryTableCounts: Equatable, Sendable {
    public let sessions: Int
    public let turns: Int
    public let summaries: Int
    public let facts: Int

    public init(sessions: Int, turns: Int, summaries: Int, facts: Int) {
        self.sessions = sessions
        self.turns = turns
        self.summaries = summaries
        self.facts = facts
    }

    public var isEmpty: Bool {
        sessions == 0 && turns == 0 && summaries == 0 && facts == 0
    }
}

public struct MoodSessionSnapshot: Sendable, Equatable {
    public let id: UUID
    public let startedAt: Date
    public let endedAt: Date?
    public let userEmotions: [String?]
    public init(id: UUID, startedAt: Date, endedAt: Date?, userEmotions: [String?]) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.userEmotions = userEmotions
    }
}

public struct MemorySessionSnapshot: Sendable, Equatable {
    public let id: UUID
    public let endedAt: Date?
    public let isSummarized: Bool
    public let turns: [RecordedTurn]
    public let summaries: [SummarySnapshot]
    public init(id: UUID, endedAt: Date?, isSummarized: Bool, turns: [RecordedTurn], summaries: [SummarySnapshot]) {
        self.id = id
        self.endedAt = endedAt
        self.isSummarized = isSummarized
        self.turns = turns
        self.summaries = summaries
    }
}

public struct BuiltContext: Sendable, Equatable {
    public let extraInstructions: String?
    public let estimatedTokens: [ContextSection: Int]
    public let droppedFactIDs: [UUID]
    public init(extraInstructions: String?, estimatedTokens: [ContextSection: Int], droppedFactIDs: [UUID]) {
        self.extraInstructions = extraInstructions
        self.estimatedTokens = estimatedTokens
        self.droppedFactIDs = droppedFactIDs
    }
}

public struct ExtractedFact: Sendable, Equatable, Codable {
    public let category: String
    public let key: String
    public let content: String
    public init(category: String, key: String, content: String) {
        self.category = category
        self.key = key
        self.content = content
    }
}

public struct MemoryExtraction: Sendable, Equatable, Codable {
    public let summary: String
    public let facts: [ExtractedFact]
    public let obsolete: [String]
    public init(summary: String, facts: [ExtractedFact], obsolete: [String]) {
        self.summary = summary
        self.facts = facts
        self.obsolete = obsolete
    }
}

public struct FactMergePlan: Sendable, Equatable {
    public let facts: [MemoryFactSnapshot]
    public init(facts: [MemoryFactSnapshot]) {
        self.facts = facts
    }
}

public struct MaintenanceResult: Sendable, Equatable {
    public let sessionID: UUID
    public let kind: String
    public let coveredTurns: Int
    public let committed: Bool
    public init(sessionID: UUID, kind: String, coveredTurns: Int, committed: Bool) {
        self.sessionID = sessionID
        self.kind = kind
        self.coveredTurns = coveredTurns
        self.committed = committed
    }
}

public enum ContextSection: String, CaseIterable, Sendable { case persona, facts, summaries, mood, recentTurns }
public enum ContextBuildError: Error, Sendable, Equatable { case invalidBudget }
public struct ContextBudget: Sendable, Equatable {
    public let persona: Int, facts: Int, summaries: Int, mood: Int, recentTurns: Int
    /// DEBUG controls use a bounded local length estimate, never a provider token count.
    public static func normalizedMoodBudget(_ value: Double) -> Int {
        if value.isNaN { return 150 }
        let bounded = min(500.0, max(100.0, value))
        return Int((bounded / 10).rounded(.toNearestOrAwayFromZero)) * 10
    }
    public init(persona: Int = 800, facts: Int = 500, summaries: Int = 500, mood: Int = 150, recentTurns: Int = 300) {
        self.persona = persona
        self.facts = facts
        self.summaries = summaries
        self.mood = mood
        self.recentTurns = recentTurns
    }
}
