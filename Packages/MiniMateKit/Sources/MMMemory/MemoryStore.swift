import Foundation
import MMCore
import SwiftData

public struct SavedTurnPreview: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let userText: String
    public let assistantText: String

    fileprivate init(_ turn: Turn) {
        id = turn.id
        userText = turn.userText
        assistantText = turn.assistantText
    }
}

public struct MemoryPreview: Equatable, Sendable {
    public let count: Int
    public let first: SavedTurnPreview?
    public let recent: [SavedTurnPreview]
}

@MainActor
public final class MemoryStore {
    enum Failure: Error { case missingSession, wrongSession, closedSession, duplicateID }

    private let container: ModelContainer
    private let context: ModelContext
    // Deterministic failure injection for transaction and read-path tests.
    var beforeSave: (() throws -> Void)?
    var beforePreview: (() throws -> Void)?

    public init(inMemory: Bool = false, url: URL? = nil) throws {
        let schema = Schema([ConversationSession.self, Turn.self, SessionSummary.self, MemoryFact.self])
        let configuration: ModelConfiguration
        if let url {
            configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)
        }
        container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    private func write(_ change: () throws -> Void) throws {
        do {
            try change()
            if context.hasChanges {
                try beforeSave?()
                try context.save()
            }
        } catch {
            context.rollback()
            throw error
        }
    }

    private func findSession(_ id: UUID) throws -> ConversationSession? {
        try context.fetch(FetchDescriptor<ConversationSession>(predicate: #Predicate { $0.id == id })).first
    }

    func session(_ id: UUID) throws -> StoredSession? { try findSession(id)?.record }

    func turns(in id: UUID) throws -> [(index: Int, turn: RecordedTurn)] {
        try findSession(id)?.turns.sorted { $0.index < $1.index }.map { ($0.index, $0.record) } ?? []
    }

    func start(_ id: UUID, at date: Date, vendor: String, mode: String) throws {
        try write {
            guard try findSession(id) == nil else { return }
            context.insert(ConversationSession(StoredSession(id: id, startedAt: date, endedAt: nil,
                                                            vendor: vendor, mode: mode, isSummarized: false)))
        }
    }

    func append(_ turn: RecordedTurn, to id: UUID) throws {
        try write {
            let turnID = turn.id
            if let existing = try context.fetch(FetchDescriptor<Turn>(predicate: #Predicate { $0.id == turnID })).first {
                guard existing.session?.id == id else { throw Failure.wrongSession }
                return
            }
            guard let session = try findSession(id) else { throw Failure.missingSession }
            guard session.endedAt == nil else { throw Failure.closedSession }
            let index = try context.fetchCount(FetchDescriptor<Turn>(predicate: #Predicate { $0.session?.id == id })) + 1
            context.insert(Turn(turn, index: index, session: session))
        }
    }

    func end(_ id: UUID, at date: Date) throws {
        try write {
            guard let session = try findSession(id) else { throw Failure.missingSession }
            if session.endedAt == nil { session.endedAt = date }
        }
    }

    @discardableResult
    public func recoverOpenSessions() throws -> Int {
        var repaired = 0
        try write {
            let open = try context.fetch(FetchDescriptor<ConversationSession>(predicate: #Predicate { $0.endedAt == nil }))
            for session in open {
                session.endedAt = session.turns.map(\.endedAt).max() ?? session.startedAt
            }
            repaired = open.count
        }
        return repaired
    }

    func insert(_ summary: StoredSummary, into id: UUID) throws {
        try write {
            guard let session = try findSession(id) else { throw Failure.missingSession }
            let summaryID = summary.id
            guard try context.fetchCount(FetchDescriptor<SessionSummary>(predicate: #Predicate { $0.id == summaryID })) == 0
            else { throw Failure.duplicateID }
            context.insert(SessionSummary(summary, session: session))
        }
    }

    func summaries(in id: UUID) throws -> [StoredSummary] { try findSession(id)?.summaries.map(\.record) ?? [] }

    func insert(_ fact: StoredFact) throws {
        try write {
            let id = fact.id
            guard try context.fetchCount(FetchDescriptor<MemoryFact>(predicate: #Predicate { $0.id == id })) == 0
            else { throw Failure.duplicateID }
            context.insert(MemoryFact(fact))
        }
    }

    func facts() throws -> [StoredFact] { try context.fetch(FetchDescriptor<MemoryFact>()).map(\.record) }

    func deleteSession(_ id: UUID) throws {
        try write { if let session = try findSession(id) { context.delete(session) } }
    }

    public func deleteFact(_ id: UUID) throws {
        try write {
            for fact in try context.fetch(FetchDescriptor<MemoryFact>(predicate: #Predicate { $0.id == id })) {
                context.delete(fact)
            }
        }
    }

    public func deleteSummary(_ id: UUID) throws {
        try write {
            for summary in try context.fetch(FetchDescriptor<SessionSummary>(predicate: #Predicate { $0.id == id })) {
                context.delete(summary)
            }
        }
    }

    public func clear() throws {
        try write {
            for summary in try context.fetch(FetchDescriptor<SessionSummary>()) { context.delete(summary) }
            for turn in try context.fetch(FetchDescriptor<Turn>()) { context.delete(turn) }
            for session in try context.fetch(FetchDescriptor<ConversationSession>()) { context.delete(session) }
            for fact in try context.fetch(FetchDescriptor<MemoryFact>()) { context.delete(fact) }
        }
    }

    public func tableCounts() throws -> MemoryTableCounts {
        let sessions = try context.fetchCount(FetchDescriptor<ConversationSession>())
        let turns = try context.fetchCount(FetchDescriptor<Turn>())
        let summaries = try context.fetchCount(FetchDescriptor<SessionSummary>())
        let facts = try context.fetchCount(FetchDescriptor<MemoryFact>())
        return MemoryTableCounts(sessions: sessions, turns: turns, summaries: summaries, facts: facts)
    }

    public func preview() throws -> MemoryPreview {
        try beforePreview?()
        let count = try context.fetchCount(FetchDescriptor<Turn>())
        var first = FetchDescriptor<Turn>(sortBy: [SortDescriptor(\.startedAt), SortDescriptor(\.sortKey)])
        first.fetchLimit = 1
        var recent = FetchDescriptor<Turn>(sortBy: [SortDescriptor(\.startedAt, order: .reverse),
                                                    SortDescriptor(\.sortKey, order: .reverse)])
        recent.fetchLimit = 2
        let earliest = try context.fetch(first).first.map(SavedTurnPreview.init)
        let latest = try context.fetch(recent).filter { $0.id != earliest?.id }.map(SavedTurnPreview.init)
        return MemoryPreview(count: count, first: earliest, recent: latest)
    }
}

// Public memory APIs return value copies, never ModelContext or @Model objects.
extension MemoryStore {
    public func memoryFacts() throws -> [MemoryFactSnapshot] {
        try facts().map { MemoryFactSnapshot(id: $0.id, category: $0.category, key: $0.key, content: $0.content,
            sourceSessionID: $0.sourceSessionID, createdAt: $0.createdAt,
            lastConfirmedAt: $0.lastConfirmedAt, isObsolete: $0.isObsolete) }.sorted { $0.id.uuidString < $1.id.uuidString }
    }
    private func snapshot(_ summary: SessionSummary, sessionID: UUID) -> SummarySnapshot {
        SummarySnapshot(id: summary.id, sessionID: sessionID, kind: summary.kind, text: summary.text,
            firstTurn: summary.firstTurn, lastTurn: summary.lastTurn, createdAt: summary.createdAt)
    }
    public func memorySummaries() throws -> [SummarySnapshot] {
        try context.fetch(FetchDescriptor<ConversationSession>()).flatMap { session in
            session.summaries.map { snapshot($0, sessionID: session.id) }
        }.sorted { $0.id.uuidString < $1.id.uuidString }
    }
    public func moodSessions() throws -> [MoodSessionSnapshot] {
        try context.fetch(FetchDescriptor<ConversationSession>()).map {
            MoodSessionSnapshot(id: $0.id, startedAt: $0.startedAt, endedAt: $0.endedAt,
                                userEmotions: $0.turns.sorted { $0.index < $1.index }.map(\.userEmotion))
        }
    }
    public func memorySession(id: UUID) throws -> MemorySessionSnapshot? {
        guard let session = try findSession(id) else { return nil }
        return MemorySessionSnapshot(id: id, endedAt: session.endedAt, isSummarized: session.isSummarized,
            turns: session.turns.sorted { $0.index < $1.index }.map(\.record),
            summaries: session.summaries.map { snapshot($0, sessionID: id) })
    }
    public func pendingMemorySessionIDs() throws -> [UUID] {
        try context.fetch(FetchDescriptor<ConversationSession>()).filter {
            $0.endedAt != nil && !$0.isSummarized && !$0.turns.isEmpty
        }.sorted { $0.startedAt == $1.startedAt ? $0.id.uuidString < $1.id.uuidString : $0.startedAt < $1.startedAt }.map(\.id)
    }
    public func commitMemory(sessionID: UUID, kind: String, coveredTurns: Int,
                             extraction: MemoryExtraction, at: Date) throws -> MaintenanceResult {
        var committed = false
        try write {
            guard let session = try findSession(sessionID) else { throw MemoryMaintenanceError.missingSession }
            guard ["rolling", "final"].contains(kind), coveredTurns > 0, coveredTurns <= session.turns.count,
                  kind != "final" || (session.endedAt != nil && coveredTurns == session.turns.count)
            else { throw MemoryMaintenanceError.staleSnapshot }
            if session.summaries.contains(where: { $0.kind == kind && $0.lastTurn == coveredTurns }) { return }
            guard !extraction.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  extraction.summary.count <= 200 else { throw MemoryMaintenanceError.invalidExtraction }
            if let previous = session.summaries.first(where: { $0.kind == kind }) {
                guard previous.lastTurn <= coveredTurns else { throw MemoryMaintenanceError.staleSnapshot }
                previous.text = extraction.summary
                previous.firstTurn = 1
                previous.lastTurn = coveredTurns
                previous.createdAt = at
            } else {
                context.insert(SessionSummary(StoredSummary(id: UUID(), kind: kind, text: extraction.summary,
                    firstTurn: 1, lastTurn: coveredTurns, createdAt: at), session: session))
            }
            if kind == "final" {
                let merged = FactMerger().merge(existing: try memoryFacts(), extracted: extraction.facts,
                    obsolete: extraction.obsolete, sourceSessionID: sessionID, now: at)
                let models = try context.fetch(FetchDescriptor<MemoryFact>())
                let byID = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
                for fact in merged.facts {
                    if let model = byID[fact.id] {
                        model.lastConfirmedAt = fact.lastConfirmedAt
                        model.isObsolete = fact.isObsolete
                    } else {
                        context.insert(MemoryFact(StoredFact(id: fact.id, category: fact.category, key: fact.key,
                            content: fact.content, sourceSessionID: fact.sourceSessionID, createdAt: fact.createdAt,
                            lastConfirmedAt: fact.lastConfirmedAt, isObsolete: fact.isObsolete)))
                    }
                }
                session.isSummarized = true
            }
            committed = true
        }
        return MaintenanceResult(sessionID: sessionID, kind: kind, coveredTurns: coveredTurns, committed: committed)
    }
}
