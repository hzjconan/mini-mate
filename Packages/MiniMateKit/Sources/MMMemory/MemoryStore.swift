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

    func deleteFact(_ id: UUID) throws {
        try write {
            for fact in try context.fetch(FetchDescriptor<MemoryFact>(predicate: #Predicate { $0.id == id })) {
                context.delete(fact)
            }
        }
    }

    func clear() throws {
        try write {
            for session in try context.fetch(FetchDescriptor<ConversationSession>()) { context.delete(session) }
            for fact in try context.fetch(FetchDescriptor<MemoryFact>()) { context.delete(fact) }
        }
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
