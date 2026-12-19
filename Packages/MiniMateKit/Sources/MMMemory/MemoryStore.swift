import Foundation
import MMCore
import SwiftData
import os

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

    // 一段连续、可证明的提交回执足够；不把播放历史版本和授权版本混为一谈。
    // 未登记的写入（包括停用后恢复）会留下缺口，下一次正常播放不能跨过它。
    private nonisolated let collectionReceipts = OSAllocatedUnfairLock<ClosedRange<Int64>?>(initialState: nil)

    func confirmCollectionSafeWrite(from old: Int64, to new: Int64) {
        guard old < new else { return }
        collectionReceipts.withLock { chain in
            let lower = chain.flatMap { $0.upperBound == old ? $0.lowerBound : nil } ?? old
            chain = lower...new
        }
    }

    nonisolated func permitsCollectionAdvance(from old: Int64, to new: Int64) -> Bool {
        guard new >= old else { return false }
        return old == new || collectionReceipts.withLock { chain in
            chain?.contains(old) == true && chain?.contains(new) == true
        }
    }

    // 排队期间滑块可以调小发送范围，但调大不能让已经截掉的尾段重新进入请求。
    private nonisolated let sealedLimits = OSAllocatedUnfairLock(initialState: [UUID: Int]())

    nonisolated func sealInputLimit(_ limit: Int, for session: UUID) {
        sealedLimits.withLock { limits in
            limits[session] = min(limits[session] ?? Int.max, MemoryBatchLimit.normalized(limit))
        }
    }

    func inputLimit(for session: UUID, requested: Int) -> Int {
        min(MemoryBatchLimit.normalized(requested), sealedLimits.withLock { $0[session] ?? Int.max })
    }

    private let container: ModelContainer
    let context: ModelContext
    /// Notify after each commit. Recheck live gags on possible tightening or newly available cues.
    public var onFinalTreasureChange: (@MainActor (_ refreshGags: Bool) -> Void)?
    // Deterministic failure injection for transaction and read-path tests.
    var beforeSave: (() throws -> Void)?
    var beforePreview: (() throws -> Void)?

    public init(inMemory: Bool = false, url: URL? = nil) throws {
        let schema = Schema([
            ConversationSession.self,
            Turn.self,
            SessionSummary.self,
            MemoryFact.self,
            TreasureLibraryState.self,
            TreasureRecord.self,
            TreasureDeliveryRecord.self,
            TreasureDeliverySourceLink.self,
            TreasurePreferenceRecord.self,
            TreasureInvitationRecord.self,
            TreasureEventLink.self,
        ])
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

    func write(validateBeforeSave: (() throws -> Void)? = nil, _ change: () throws -> Void) throws {
        do {
            try change()
            if context.hasChanges {
                try beforeSave?()
                try validateBeforeSave?()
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
        try write {
            try removeTreasureEvents { $0.sessionID == id }
            if let session = try findSession(id) { context.delete(session) }
        }
        sealedLimits.withLock { $0[id] = nil }
    }

    #if DEBUG
    public func restoreObsoleteFacts() throws -> (restored: Int, skipped: Int) {
        let facts = try context.fetch(FetchDescriptor<MemoryFact>())
        var activeKeys = Set(facts.lazy.filter { !$0.isObsolete }.map { FactMerger.normalizeExistingKey($0.key) })
        let obsolete = facts.filter(\.isObsolete).sorted { lhs, rhs in
            if lhs.lastConfirmedAt != rhs.lastConfirmedAt { return lhs.lastConfirmedAt > rhs.lastConfirmedAt }
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        let selected = obsolete.filter { activeKeys.insert(FactMerger.normalizeExistingKey($0.key)).inserted }
        if !selected.isEmpty {
            try write {
                for fact in selected { fact.isObsolete = false }
            }
        }
        return (selected.count, obsolete.count - selected.count)
    }
    #endif

    public func deleteFact(_ id: UUID) throws {
        try write {
            for fact in try context.fetch(FetchDescriptor<MemoryFact>(predicate: #Predicate { $0.id == id })) {
                context.delete(fact)
            }
        }
    }

    public func deleteSummary(_ id: UUID) throws {
        try write {
            try removeTreasureEvents { $0.summaryID == id }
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
            try clearTreasureBoxInTransaction()
        }
        sealedLimits.withLock { $0.removeAll() }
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
        try context.fetch(FetchDescriptor<ConversationSession>())
            .filter { $0.mode != "imported" }
            .map {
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
                try removeTreasureEvents { $0.summaryID == previous.id }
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
                _ = try applyRetentionInTransaction()
            }
            committed = true
        }
        if kind == "final" { sealedLimits.withLock { $0[sessionID] = nil } }
        return MaintenanceResult(sessionID: sessionID, kind: kind, coveredTurns: coveredTurns, committed: committed)
    }

    private func retentionSnapshots() throws -> [RetentionSessionSnapshot] {
        let sessions = try context.fetch(FetchDescriptor<ConversationSession>())
        let summaries = try context.fetch(FetchDescriptor<SessionSummary>())
        var summariesBySessionID: [UUID: [RetentionSummarySnapshot]] = [:]
        for summary in summaries {
            guard let sessionID = summary.session?.id else { continue }
            summariesBySessionID[sessionID, default: []].append(
                RetentionSummarySnapshot(id: summary.id, kind: summary.kind, createdAt: summary.createdAt)
            )
        }
        return sessions.map { session in
            RetentionSessionSnapshot(
                id: session.id,
                startedAt: session.startedAt,
                endedAt: session.endedAt,
                mode: session.mode,
                isSummarized: session.isSummarized,
                turnCount: session.turns.count,
                summaries: summariesBySessionID[session.id] ?? []
            )
        }
    }

    @discardableResult
    func applyRetentionInTransaction() throws -> RetentionPlan {
        let plan = MemoryRetentionPolicy().plan(sessions: try retentionSnapshots())
        guard !plan.isEmpty else { return plan }

        if !plan.deletedSummaryIDs.isEmpty {
            let deletedSummarySet = Set(plan.deletedSummaryIDs)
            try removeTreasureEvents { deletedSummarySet.contains($0.summaryID) }
            for summary in try context.fetch(FetchDescriptor<SessionSummary>())
                where deletedSummarySet.contains(summary.id)
            {
                context.delete(summary)
            }
        }

        if !plan.deletedSessionIDs.isEmpty {
            let deletedSessionSet = Set(plan.deletedSessionIDs)
            try removeTreasureEvents { deletedSessionSet.contains($0.sessionID) }
            for session in try context.fetch(FetchDescriptor<ConversationSession>())
                where deletedSessionSet.contains(session.id)
            {
                context.delete(session)
            }
        }

        return plan
    }

    @discardableResult
    public func applyRetention() throws -> RetentionPlan {
        var plan = RetentionPlan(deletedSessionIDs: [], deletedSummaryIDs: [])
        try write {
            plan = try applyRetentionInTransaction()
        }
        return plan
    }

    public func exportArchive(now: Date) throws -> MemoryArchive {
        let categoryRank = Dictionary(
            uniqueKeysWithValues: MemoryFactCategory.allCases.enumerated().map { ($0.element.rawValue, $0.offset) }
        )
        let exportedFacts = try memoryFacts()
            .filter { !$0.isObsolete && !$0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { fact in
                ArchivedFact(
                    category: MemoryFactCategory(rawCategory: fact.category).rawValue,
                    key: fact.key,
                    content: fact.content,
                    createdAt: fact.createdAt,
                    lastConfirmedAt: fact.lastConfirmedAt
                )
            }
            .sorted { lhs, rhs in
                let rankA = categoryRank[lhs.category] ?? categoryRank.count
                let rankB = categoryRank[rhs.category] ?? categoryRank.count
                if rankA != rankB { return rankA < rankB }
                let keyA = FactMerger.normalizeExistingKey(lhs.key)
                let keyB = FactMerger.normalizeExistingKey(rhs.key)
                if keyA != keyB { return keyA < keyB }
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.content < rhs.content
            }

        let exportedSummaries = try memorySummaries()
            .filter { $0.kind == "final" }
            .map { ArchivedSummary(text: $0.text, createdAt: $0.createdAt) }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
                return lhs.text < rhs.text
            }

        return MemoryArchive(
            exportedAt: now,
            facts: exportedFacts,
            summaries: exportedSummaries
        )
    }

    public func importArchive(_ archive: MemoryArchive, at now: Date) throws -> MemoryImportResult {
        _ = now
        var result = MemoryImportResult()
        try write {
            let batchID = UUID()

            // IM-1..IM-4: 长期事实合并
            let existingFacts = try context.fetch(FetchDescriptor<MemoryFact>())
            var activeByKey: [String: [MemoryFact]] = [:]
            for fact in existingFacts where !fact.isObsolete {
                activeByKey[FactMerger.normalizeExistingKey(fact.key), default: []].append(fact)
            }

            for archived in archive.facts {
                let normalizedKey = FactMerger.normalizeExistingKey(archived.key)
                let normalizedCategory = FactMerger.normalizeCategory(archived.category)
                let normalizedContent = FactMerger.normalizeContent(archived.content)
                let locals = activeByKey[normalizedKey] ?? []

                if locals.isEmpty {
                    // IM-1
                    let inserted = MemoryFact(StoredFact(
                        id: UUID(),
                        category: normalizedCategory,
                        key: normalizedKey,
                        content: normalizedContent,
                        sourceSessionID: batchID,
                        createdAt: archived.createdAt,
                        lastConfirmedAt: archived.lastConfirmedAt,
                        isObsolete: false
                    ))
                    context.insert(inserted)
                    activeByKey[normalizedKey] = [inserted]
                    result.factsInserted += 1
                } else if let sameContent = locals.first(where: { $0.content == normalizedContent }) {
                    // IM-2
                    if archived.lastConfirmedAt > sameContent.lastConfirmedAt {
                        sameContent.lastConfirmedAt = archived.lastConfirmedAt
                        result.factsUpdated += 1
                    } else {
                        result.factsSkipped += 1
                    }
                } else {
                    // IM-3 vs IM-4
                    let localMaxConfirmed = locals.map(\.lastConfirmedAt).max() ?? .distantPast
                    if archived.lastConfirmedAt > localMaxConfirmed {
                        for old in locals {
                            old.isObsolete = true
                        }
                        let inserted = MemoryFact(StoredFact(
                            id: UUID(),
                            category: normalizedCategory,
                            key: normalizedKey,
                            content: normalizedContent,
                            sourceSessionID: batchID,
                            createdAt: archived.createdAt,
                            lastConfirmedAt: archived.lastConfirmedAt,
                            isObsolete: false
                        ))
                        context.insert(inserted)
                        activeByKey[normalizedKey] = [inserted]
                        result.factsUpdated += 1
                    } else {
                        result.factsSkipped += 1
                    }
                }
            }

            // IM-5 & IM-6: 会话摘要合并（整秒对齐去重，符合 1A 决议）
            struct SummaryDedupKey: Hashable {
                let text: String
                let epochSecond: Int64
            }
            func dedupKey(text: String, createdAt: Date) -> SummaryDedupKey {
                SummaryDedupKey(
                    text: text,
                    epochSecond: Int64(createdAt.timeIntervalSince1970.rounded(.towardZero))
                )
            }

            var existingFinalKeys = Set(
                try context.fetch(FetchDescriptor<SessionSummary>())
                    .filter { $0.kind == "final" }
                    .map { dedupKey(text: $0.text, createdAt: $0.createdAt) }
            )

            var insertedSummaries: [(summaryID: UUID, sessionID: UUID)] = []
            for archived in archive.summaries {
                let text = archived.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let key = dedupKey(text: text, createdAt: archived.createdAt)
                if existingFinalKeys.contains(key) {
                    result.summariesSkipped += 1
                    continue
                }
                let placeholderSessionID = UUID()
                let placeholderSession = ConversationSession(StoredSession(
                    id: placeholderSessionID,
                    startedAt: archived.createdAt,
                    endedAt: archived.createdAt,
                    vendor: "import",
                    mode: "imported",
                    isSummarized: true
                ))
                context.insert(placeholderSession)

                let summaryID = UUID()
                let summaryModel = SessionSummary(StoredSummary(
                    id: summaryID,
                    kind: "final",
                    text: text,
                    firstTurn: 0,
                    lastTurn: 0,
                    createdAt: archived.createdAt
                ), session: placeholderSession)
                context.insert(summaryModel)

                existingFinalKeys.insert(key)
                insertedSummaries.append((summaryID: summaryID, sessionID: placeholderSessionID))
                result.summariesInserted += 1
            }

            // IM-7: 同一事务内执行保留策略；被删除摘要含随占位会话级联删除者
            let plan = try applyRetentionInTransaction()
            let deletedSummarySet = Set(plan.deletedSummaryIDs)
            let deletedSessionSet = Set(plan.deletedSessionIDs)
            let notRetained = insertedSummaries.filter {
                deletedSummarySet.contains($0.summaryID) || deletedSessionSet.contains($0.sessionID)
            }.count
            result.summariesInserted -= notRetained
            result.summariesNotRetained = notRetained
        }
        return result
    }
}
