import Foundation
import MMCore
import SwiftData

extension MemoryStore {
    func removeTreasureEvents(where matches: (TreasureEventLink) -> Bool) throws {
        for edge in try context.fetch(FetchDescriptor<TreasureEventLink>()) where matches(edge) {
            context.delete(edge)
        }
    }

    func tightenTreasureEvents(_ id: UUID, limit: RecallPolicy) throws {
        for edge in try context.fetch(FetchDescriptor<TreasureEventLink>()) where edge.treasureID == id {
            if limit == .disabled { context.delete(edge) }
            else { edge.limit = RecallPolicy.strictest(RecallPolicy(rawValue: edge.limit) ?? .disabled, limit).rawValue }
        }
    }

    // Only called inside the final collection transaction, never on import or recovery.
    func linkEvent(_ write: TreasureFinalCollection.Write, item: TreasureItemSnapshot) throws {
        let batch = write.batch
        guard write.mentioned, item.recallPolicy != .disabled,
              item.kind == write.draft.candidate.kind,
              item.body == write.draft.candidate.body, item.answer == write.draft.candidate.answer,
              item.hint == write.draft.candidate.hint,
              item.assessmentStrategyVersion == batch.versionStamp.strategyVersion else { return }
        guard let session = try memorySession(id: batch.sessionID), session.isSummarized,
              let summary = session.summaries.first(where: {
                  $0.kind == "final" && $0.firstTurn == 1 && $0.lastTurn == session.turns.count
              }) else { throw TreasureStoreError.missingSourceAssociation }
        let exists = try context.fetch(FetchDescriptor<TreasureEventLink>()).contains {
            $0.summaryID == summary.id && $0.treasureID == item.id && $0.revision == item.revision
        }
        if !exists { context.insert(TreasureEventLink(summaryID: summary.id, item: item, batch: batch)) }
    }

    /// Lookup only. Playback still requires a fresh K3/K4 authorization.
    package func eventReferences(summary: UUID, automatic: Bool = false,
                                 strategy: String = TreasureFinalBridge.strategy) throws -> [TreasureSourceRef] {
        let edges = try context.fetch(FetchDescriptor<TreasureEventLink>(
            predicate: #Predicate { $0.summaryID == summary }))
        guard let first = edges.first, let session = try memorySession(id: first.sessionID),
              session.endedAt != nil, session.isSummarized,
              session.summaries.contains(where: {
                  $0.id == summary && $0.kind == "final" && $0.firstTurn == 1 && $0.lastTurn == session.turns.count
              }) else { return [] }
        let items = try context.fetch(FetchDescriptor<TreasureRecord>())
        return edges.compactMap { edge in
            guard edge.strategy == strategy, edge.sessionID == session.id, !edge.turnIDs.isEmpty,
                  session.turns.filter({ edge.turnIDs.contains($0.id) }).map(\.id) == edge.turnIDs,
                  let item = items.first(where: { $0.id == edge.treasureID }),
                  item.revision == edge.revision, item.assessmentStrategyVersion == strategy,
                  let stored = RecallPolicy(rawValue: item.recallPolicyRaw),
                  let original = RecallPolicy(rawValue: edge.limit) else { return nil }
            let limit = RecallPolicy.strictest(stored, original)
            guard limit != .disabled, !automatic || limit == .automatic else { return nil }
            return TreasureSourceRef(treasureID: item.id, revision: item.revision)
        }
    }

    public func treasureEventCount() throws -> Int {
        let summaries = Set(try context.fetch(FetchDescriptor<TreasureEventLink>()).map(\.summaryID))
        return try summaries.reduce(0) { try $0 + eventReferences(summary: $1).count }
    }
}
