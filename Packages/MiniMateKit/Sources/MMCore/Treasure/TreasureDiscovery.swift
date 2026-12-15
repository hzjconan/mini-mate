import Foundation

/// Host-owned input. The adapter only reads metadata and a previously returned signal.
package struct TreasureDiscovery: Sendable {
    package enum Timing: Sendable { case finalCommitted, turnEnd }
    package enum Event: Sendable { case finalCommitted, turnEnd, rolling, recovery, imported, failed, cancelled }

    package struct Scope: Sendable, Equatable {
        package let session: UUID
        package let stamp: TreasureVersionStamp
        package let approved: [UUID]

        package init(session: UUID, stamp: TreasureVersionStamp, approved: [UUID]) {
            self.session = session
            self.stamp = stamp
            self.approved = approved
        }
    }

    package enum Signal: Sendable {
        case negative, missing, incomplete, conflict
        case complete(Scope, [UUID])
    }

    /// Ephemeral input to K1/K2, never a save, transmission or playback permit.
    package struct Selection: Sendable {
        package let batch: TreasureCollectionBatch
        package let guardState: TreasureCollectionGuardState
        private let deadline: Date
        private let now: @MainActor @Sendable () -> Date

        @MainActor package var isTimely: Bool { now() < deadline }

        fileprivate init(batch: TreasureCollectionBatch, guardState: TreasureCollectionGuardState,
                         deadline: Date, now: @escaping @MainActor @Sendable () -> Date) {
            self.batch = batch
            self.guardState = guardState
            self.deadline = deadline
            self.now = now
        }
    }

    private let timing: Timing
    private let read: @MainActor @Sendable (Scope) -> Signal

    package init(timing: Timing = .finalCommitted, read: @escaping @MainActor @Sendable (Scope) -> Signal) {
        self.timing = timing
        self.read = read
    }

    @MainActor
    package func select(_ event: Event, scope: Scope, finals: TreasureCollectionBatch, deadline: Date,
                        now: @escaping @MainActor @Sendable () -> Date = { Date() },
                        current: () -> TreasureCollectionGuardState?) -> Selection? {
        switch (timing, event) {
        case (.finalCommitted, .finalCommitted), (.turnEnd, .turnEnd): break
        default: return nil
        }
        guard !Task.isCancelled, now() < deadline,
              let state = current(), state.isFeatureEnabled, !state.isRefused, !state.isWithdrawn,
              state.userLimit != .disabled, state.versionStamp == scope.stamp,
              finals.sessionID == scope.session, finals.versionStamp == scope.stamp,
              finals.fragments.map(\.turnID) == scope.approved,
              TreasurePolicyHost.validateBatchInput(finals) else { return nil }

        guard case let .complete(origin, ids) = read(scope), origin == scope, !ids.isEmpty,
              ids.count <= scope.approved.count else { return nil }
        let wanted = Set(ids)
        let selected = finals.fragments.filter { wanted.contains($0.turnID) }
        guard selected.map(\.turnID) == ids, current() == state, !Task.isCancelled, now() < deadline
        else { return nil }

        let batch = TreasureCollectionBatch(batchID: finals.batchID, sessionID: scope.session,
            versionStamp: scope.stamp, fragments: selected.enumerated().map { index, fragment in
                TreasureTurnFragment(sessionID: scope.session, turnID: fragment.turnID, turnNumber: index + 1,
                                     userFinalText: fragment.userFinalText, recordedAt: fragment.recordedAt)
            })
        return Selection(batch: batch, guardState: state, deadline: deadline, now: now)
    }
}
