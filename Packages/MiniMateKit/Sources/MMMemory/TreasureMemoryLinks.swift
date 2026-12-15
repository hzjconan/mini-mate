import Foundation
import MMCore

/// One host-owned, disposable collection of confirmed events. No recovery or archive path.
/// The host must invalidate on revocation, strategy replacement and feature shutdown.
@MainActor
package final class TreasureMemoryLinks {
    /// From the trusted host, never decoded from a model. Anchors identify the ordinary
    /// event. Source IDs independently identify its approved, isolated user finals.
    package struct Confirmation: Hashable, Sendable {
        package let summary: UUID
        package let anchors: [UUID]
        package let source: [UUID]
        package let reference: TreasureSourceRef

        package init(summary: UUID, anchors: [UUID], source: [UUID], reference: TreasureSourceRef) {
            self.summary = summary
            self.anchors = anchors
            self.source = source
            self.reference = reference
        }
    }

    package enum Purpose: Sendable { case mention, play(TreasureRecallRequest) }
    package enum Match: Sendable, Equatable {
        case none, ambiguous, mention(TreasureSourceRef), playCandidate(TreasureSourceRef)
    }

    private struct Evidence {
        let session: UUID
        let covered: Int
        var limit: RecallPolicy
        let stamp: TreasureVersionStamp
    }

    private let store: MemoryStore
    private let current: () -> TreasureCollectionGuardState?
    private var links: [Confirmation: Evidence] = [:]
    private var verifiedLibrary: Int64?
    private var invalidated = false
    package var count: Int { links.count }

    package init(store: MemoryStore, current: @escaping () -> TreasureCollectionGuardState?) {
        self.store = store
        self.current = current
    }

    package func invalidate() {
        invalidated = true
        links.removeAll()
    }

    private func activeState() -> TreasureCollectionGuardState? {
        guard !invalidated, !Task.isCancelled else { return nil }
        guard let state = current(), state.isFeatureEnabled, !state.isRefused,
              !state.isWithdrawn, state.userLimit != .disabled else {
            invalidate()
            return nil
        }
        links = links.filter {
            $0.value.stamp.strategyVersion == state.versionStamp.strategyVersion
        }
        return state
    }

    private func hasEvent(_ event: Confirmation, evidence: Evidence) throws -> Bool {
        guard !event.anchors.isEmpty, Set(event.anchors).isDisjoint(with: event.source),
              let session = try store.session(evidence.session), session.mode != "imported",
              session.endedAt != nil, session.isSummarized,
              try store.summaries(in: session.id).contains(where: {
                  $0.id == event.summary && $0.kind == "final" && $0.firstTurn == 1 && $0.lastTurn == evidence.covered
              }) else { return false }
        let turns = try store.turns(in: session.id)
        let anchors = Set(event.anchors)
        return turns.count == evidence.covered &&
            turns.filter { anchors.contains($0.turn.id) }.map { $0.turn.id } == event.anchors &&
            turns.allSatisfy { !event.source.contains($0.turn.id) }
    }

    private func matches(_ item: TreasureItemSnapshot, event: Confirmation, evidence: Evidence) -> Bool {
        item.id == event.reference.treasureID && item.revision == event.reference.revision &&
            item.assessmentStrategyVersion == evidence.stamp.strategyVersion &&
            item.recallPolicy != .disabled && item.sourceSessionID == evidence.session &&
            item.sourceTurnIDs == event.source && item.sourceVersion == event.source.count
    }

    package func confirm(_ event: Confirmation, final: MaintenanceResult,
                         selection: TreasureDiscovery.Selection,
                         created: TreasureSaveReceipt? = nil) throws -> Bool {
        let batch = selection.batch
        // AppComposition publishes the post-save library version before returning its receipt.
        // All other fields must still match the discovery operation.
        let expected = TreasureVersionStamp(sessionOrBatchID: batch.batchID,
            operationGeneration: batch.versionStamp.operationGeneration,
            libraryVersion: created?.library ?? batch.versionStamp.libraryVersion,
            strategyVersion: batch.versionStamp.strategyVersion)
        guard final.committed, final.kind == "final", final.coveredTurns > 0, final.sessionID == batch.sessionID,
              selection.isTimely, let state = activeState(), state.versionStamp == expected,
              state.userLimit == selection.guardState.userLimit,
              event.source == batch.fragments.map(\.turnID) else { return false }
        var evidence = Evidence(session: final.sessionID, covered: final.coveredTurns,
                                limit: selection.guardState.userLimit, stamp: batch.versionStamp)
        guard try hasEvent(event, evidence: evidence) else { return false }
        let snapshot = try store.treasureSnapshot()
        let previous = evidence.stamp.libraryVersion
        if let receipt = created {
            guard previous < Int64.max, receipt.created, !receipt.corrected, receipt.revision == 1,
                  receipt.library == previous + 1, receipt.library == snapshot.libraryVersion,
                  receipt.id == event.reference.treasureID, receipt.revision == event.reference.revision
            else { return false }
        } else if snapshot.libraryVersion != previous {
            return false
        }
        let candidates = snapshot.items.filter { $0.sourceSessionID == evidence.session && $0.sourceTurnIDs == event.source }
        guard candidates.count == 1, let item = candidates.first,
              created == nil || created?.storedKind == item.kind,
              matches(item, event: event, evidence: evidence) else { return false }

        // Only support full, exact source mapping here. A partial excerpt needs its own proof.
        let lines = batch.fragments.map(\.userFinalText)
        guard [lines.joined(), lines.joined(separator: "\n")].contains(item.sourceExcerpt),
              item.sourceExcerpt.contains(item.body),
              item.answer.map({ item.sourceExcerpt.contains($0) }) ?? true,
              item.hint.map({ !$0.isEmpty && item.sourceExcerpt.contains($0) }) ?? true,
              selection.isTimely else { return false }
        // Only a proved single insertion can carry other links forward. An unknown
        // version gap can hide a disable/restore even when revision and time match.
        if verifiedLibrary != previous && verifiedLibrary != snapshot.libraryVersion {
            links.removeAll()
        }
        verifiedLibrary = snapshot.libraryVersion
        if let prior = links[event] {
            evidence.limit = .strictest(prior.limit, evidence.limit)
        }
        links[event] = evidence
        return true
    }

    /// A candidate is scoped to this lookup. The caller still needs fresh playback ownership.
    package func lookup(summary: UUID, anchors: [[UUID]], purpose: Purpose, reference: TreasureSourceRef?,
                        stamp: TreasureVersionStamp?, now: Date) throws -> Match {
        guard let state = activeState(), let stamp, stamp == state.versionStamp, !anchors.isEmpty else { return .none }
        let snapshot = try store.treasureSnapshot()
        guard snapshot.libraryVersion == stamp.libraryVersion, verifiedLibrary == stamp.libraryVersion else { return .none }
        let request: TreasureRecallRequest
        switch purpose {
        case .mention: request = .userShared(kind: nil)
        case .play(let requested): request = requested
        }
        let allowed = TreasurePolicyHost.filterAllowedCandidates(request: request, snapshot: snapshot,
                                                                  strategyVersion: stamp.strategyVersion, now: now)
        var found = Set<TreasureSourceRef>()
        for (event, evidence) in links where event.summary == summary && anchors.contains(event.anchors) {
            guard reference == nil || reference == event.reference,
                  allowed.contains(where: { matches($0, event: event, evidence: evidence) }),
                  try hasEvent(event, evidence: evidence) else { continue }
            if case .ordinary = request, RecallPolicy.strictest(evidence.limit, state.userLimit) != .automatic {
                continue
            }
            found.insert(event.reference)
        }
        guard found.count <= 1 else { return .ambiguous }
        guard let match = found.first else { return .none }
        switch purpose {
        case .mention: return .mention(match)
        case .play: return .playCandidate(match)
        }
    }
}
