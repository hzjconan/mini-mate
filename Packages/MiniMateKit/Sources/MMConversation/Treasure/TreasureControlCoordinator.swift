import Foundation
import MMCore
import os

public enum TreasureControlBridgeError: Error, Sendable, Equatable {
    case staleOrDisabled
}

/// 同步原子门禁守卫：用于跨 `@MainActor` / `actor` 桥接场景，确保关闭功能、切会话或清库后，
/// 已排队的控制写库操作在真正写库前即被同步拦截并返回 `.staleDiscarded`。
public final class TreasureControlBridgeGuard: Sendable {
    public struct Token: Sendable, Equatable {
        public let sessionID: UUID?
        public let epoch: UInt64

        public init(sessionID: UUID?, epoch: UInt64) {
            self.sessionID = sessionID
            self.epoch = epoch
        }
    }

    public struct Snapshot: Sendable, Equatable {
        public let isEnabled: Bool
        public let activeSessionID: UUID?
        public let sessionSequence: UInt64
        public let epoch: UInt64

        public init(
            isEnabled: Bool,
            activeSessionID: UUID?,
            sessionSequence: UInt64,
            epoch: UInt64
        ) {
            self.isEnabled = isEnabled
            self.activeSessionID = activeSessionID
            self.sessionSequence = sessionSequence
            self.epoch = epoch
        }
    }

    final class Scope: Sendable {
        private let policy = OSAllocatedUnfairLock(initialState: RecallPolicy.automatic)

        func tighten(_ next: RecallPolicy) {
            policy.withLock { $0 = .strictest($0, next) }
        }

        func limit(_ fallback: RecallPolicy) -> RecallPolicy? {
            let value = policy.withLock { RecallPolicy.strictest($0, fallback) }
            return value == .disabled ? nil : value
        }
    }

    private struct State {
        var isEnabled: Bool
        var activeSessionID: UUID?
        var sessionSequence: UInt64 = 0
        var epoch: UInt64 = 0
        var batch: UUID?
        var kind: TreasureKind?
        var receipt: TreasureSaveReceipt?
        var scope = Scope()
        var adjacentQuestion: UUID?
        var correctionOf: UUID?
        var ambiguousQuestions = false
    }

    private let state: OSAllocatedUnfairLock<State>

    public init(isEnabled: Bool = true) {
        self.state = OSAllocatedUnfairLock(initialState: State(isEnabled: isEnabled, activeSessionID: nil, sessionSequence: 0, epoch: 0))
    }

    public func snapshot() -> Snapshot {
        state.withLock { s in
            Snapshot(
                isEnabled: s.isEnabled,
                activeSessionID: s.activeSessionID,
                sessionSequence: s.sessionSequence,
                epoch: s.epoch
            )
        }
    }

    public var currentEpoch: UInt64 {
        state.withLock { $0.epoch }
    }

    public var currentSessionID: UUID? {
        state.withLock { $0.activeSessionID }
    }

    @discardableResult
    public func setEnabled(_ enabled: Bool) -> UInt64 {
        state.withLock { s in
            s.isEnabled = enabled
            if !enabled {
                s.adjacentQuestion = nil
                s.correctionOf = nil
                s.ambiguousQuestions = false
                s.batch = nil
                s.receipt = nil
                s.epoch &+= 1
            }
            return s.epoch
        }
    }

    @discardableResult
    public func startSession(_ sessionID: UUID) -> UInt64 {
        state.withLock { s in
            s.adjacentQuestion = nil
            s.correctionOf = nil
            s.ambiguousQuestions = false
            s.batch = nil
            s.receipt = nil
            s.activeSessionID = sessionID
            s.sessionSequence &+= 1
            s.epoch &+= 1
            return s.epoch
        }
    }

    @discardableResult
    public func invalidateAll() -> UInt64 {
        state.withLock { s in
            s.adjacentQuestion = nil
            s.correctionOf = nil
            s.ambiguousQuestions = false
            s.batch = nil
            s.receipt = nil
            s.epoch &+= 1
            return s.epoch
        }
    }

    public func begin(_ batch: UUID, session: UUID) {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, s.batch != batch else { return }
            s.batch = batch
            s.kind = nil
            s.scope = Scope()
            s.receipt = nil
        }
    }

    public func begin(_ decision: TreasureListeningDecision, session: UUID) {
        guard let batch = decision.targetBatch else {
            if decision == .ordinary || decision == .discard {
                state.withLock { s in
                    if s.activeSessionID == session {
                        s.adjacentQuestion = nil
                        s.correctionOf = nil
                        s.ambiguousQuestions = false
                    }
                }
            }
            return
        }
        let kind: TreasureKind?
        let continuation: Bool
        if case .share(_, let preceding, let excerpt, _, _, _) = decision {
            kind = ShareDraft.kind(excerpt)
            continuation = preceding > 0
        } else {
            kind = nil
            continuation = false
        }
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session else { return }
            if s.batch != batch {
                let correction: Bool
                if case .share(_, _, let line, _, _, _) = decision {
                    correction = TreasureCollectionPolicy.newAnswer(line) != nil
                } else { correction = false }
                s.correctionOf = correction && !s.ambiguousQuestions ? s.adjacentQuestion : nil
                s.ambiguousQuestions = !correction && s.adjacentQuestion != nil
                s.adjacentQuestion = nil
                s.batch = batch
                // A local amendment continues the original permission. A
                // withdrawal must close both permits even before async hooks.
                if s.correctionOf == nil {
                    s.scope = Scope()
                    s.kind = nil
                    s.receipt = nil
                }
            }
            if s.correctionOf == nil && (!continuation || s.kind == nil) { s.kind = kind }
        }
    }

    func confirmKind(_ kind: TreasureKind, batch: UUID, session: UUID) {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, s.batch == batch else { return }
            s.kind = kind
            s.adjacentQuestion = kind.requiresAnswer ? batch : nil
        }
    }

    func correctionTarget(for batch: UUID, session: UUID) -> UUID? {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, s.batch == batch else { return nil }
            return s.correctionOf
        }
    }

    /// The current batch identifies a draft even before its genre is known.
    /// A genre named by the user adds a constraint and must be verified.
    func withdrawIfMatching(batch: UUID, session: UUID?, requestedKind: TreasureKind?) -> Bool {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, s.batch == batch,
                  requestedKind == nil || requestedKind == s.kind,
                  s.receipt?.created != false else { return false }
            s.scope.tighten(.disabled)
            return true
        }
    }

    func record(_ receipt: TreasureSaveReceipt, batch: UUID, session: UUID) {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, s.batch == batch else { return }
            // A bare puzzle has only a provisional category until commit.
            // Publish the validated category and its receipt atomically.
            if let kind = receipt.storedKind { s.kind = kind }
            s.receipt = receipt
        }
    }

    // Only the current target and still-running jobs retain their scope.
    func scope(for batch: UUID) -> Scope {
        state.withLock { $0.batch == batch ? $0.scope : Scope() }
    }

    func limit(for batch: UUID, fallback: RecallPolicy) -> RecallPolicy? {
        guard snapshot().isEnabled else { return nil }
        return scope(for: batch).limit(fallback)
    }

    /// The management hook only needs an opaque batch key to report the
    /// result of deleting a verified creation. Do not expose the receipt.
    public func createdBatch(for id: UUID, token: Token) -> UUID? {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == token.sessionID, s.epoch == token.epoch,
                  s.receipt?.id == id, s.receipt?.created == true else { return nil }
            return s.batch
        }
    }

    func target(session: UUID?, tightening: RecallPolicy = .automatic) -> (UUID, TreasureSaveReceipt?)? {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == session, let batch = s.batch else { return nil }
            s.scope.tighten(tightening)
            return (batch, s.receipt)
        }
    }

    public func captureToken(for sessionID: UUID?) -> Token? {
        state.withLock { s in
            guard s.isEnabled, s.activeSessionID == sessionID else { return nil }
            return Token(sessionID: sessionID, epoch: s.epoch)
        }
    }

    public func isValid(_ token: Token) -> Bool {
        state.withLock { s in
            s.isEnabled && s.activeSessionID == token.sessionID && s.epoch == token.epoch
        }
    }
}

public enum TreasureControlCommand: Sendable, Equatable {
    case doNotRemember(batchID: UUID? = nil)
    case withdrawPrevious(batchID: UUID?, kind: TreasureKind?)
    case explicitOnly(cue: String?, explicitTargetID: UUID?)
    case stopTelling(cue: String?, explicitTargetID: UUID?, freshPlayID: UUID?, safeShortTitle: String?)
    case forget(cue: String?, explicitTargetID: UUID?, freshPlayID: UUID? = nil, safeShortTitle: String? = nil)
}

public struct TreasureClarificationOption: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let kind: TreasureKind
    public let title: String

    public init(id: UUID, kind: TreasureKind, title: String) {
        self.id = id
        self.kind = kind
        self.title = title
    }
}

public enum TreasureControlOutcome: Sendable, Equatable {
    case cancelledPendingCollection(revokedCreatedID: UUID?)
    case pendingExplicitOnly
    case updatedRecallPolicy(targetID: UUID, policy: RecallPolicy)
    case disabledItem(targetID: UUID)
    case disabledFreshDelivery(playID: UUID)
    case disabledAndGuideToSettings(targetID: UUID, guidance: String)
    case disabledRequiresSettingsRestore(targetID: UUID, guidance: String)
    case clarify([TreasureClarificationOption])
    case noMatch(message: String)
    case staleDiscarded
    case failed(message: String, localSuppressionActive: Bool)
}

public struct TreasureControlHooks: Sendable {
    public let readSnapshot: @Sendable () async throws -> TreasureSnapshot
    public let revokeCreatedItem: @Sendable (UUID, Int64, TreasureControlBridgeGuard.Token) async throws -> Void
    public let setRecallPolicy: @Sendable (UUID, RecallPolicy, Int64, TreasureControlBridgeGuard.Token) async throws -> TreasureItemSnapshot
    public let disableFreshDelivery: @Sendable (UUID, String, Int64, TreasureControlBridgeGuard.Token) async throws -> TreasureDeliverySnapshot
    public let cancelPendingCollection: @Sendable (UUID, UUID?) async -> Void
    public let invalidateActivePlaybackAndContext: @Sendable (UUID?, UUID?) async -> Void

    public init(
        readSnapshot: @escaping @Sendable () async throws -> TreasureSnapshot,
        revokeCreatedItem: @escaping @Sendable (UUID, Int64, TreasureControlBridgeGuard.Token) async throws -> Void,
        setRecallPolicy: @escaping @Sendable (UUID, RecallPolicy, Int64, TreasureControlBridgeGuard.Token) async throws -> TreasureItemSnapshot,
        disableFreshDelivery: @escaping @Sendable (UUID, String, Int64, TreasureControlBridgeGuard.Token) async throws -> TreasureDeliverySnapshot,
        cancelPendingCollection: @escaping @Sendable (UUID, UUID?) async -> Void,
        invalidateActivePlaybackAndContext: @escaping @Sendable (UUID?, UUID?) async -> Void
    ) {
        self.readSnapshot = readSnapshot
        self.revokeCreatedItem = revokeCreatedItem
        self.setRecallPolicy = setRecallPolicy
        self.disableFreshDelivery = disableFreshDelivery
        self.cancelPendingCollection = cancelPendingCollection
        self.invalidateActivePlaybackAndContext = invalidateActivePlaybackAndContext
    }
}

/// FR-10 对话控制与撤销协调器：无 `MMMemory` 直接依赖，通过 `TreasureControlHooks` 与存储/网关桥接。
public actor TreasureControlCoordinator {
    private struct RecentSaveRecord {
        let treasureID: UUID
        let wasNewlyCreated: Bool
        let sessionID: UUID
        let batchID: UUID?
    }

    public static let forgetGuidanceText =
        "我已经先不讲这条了。如果想彻底删除，可以到「设置 > 记忆 > 小瓜的百宝箱」里手动删除。"
    public static let disabledRestoreGuidanceText =
        "这条已经停用了，小瓜不会再讲它。如果想恢复，请到「设置 > 记忆 > 小瓜的百宝箱」里手动恢复。"

    private let hooks: TreasureControlHooks
    private let bridgeGuard: TreasureControlBridgeGuard
    private var syncedSessionSequence: UInt64 = 0
    private var currentSessionID: UUID?
    private var activeShareBatchID: UUID?
    public private(set) var currentGeneration: UInt64 = 0
    private var recentSave: RecentSaveRecord?
    private var suppressedTreasureIDs: Set<UUID> = []
    private var suppressedPlayIDs: Set<UUID> = []

    public init(
        hooks: TreasureControlHooks,
        bridgeGuard: TreasureControlBridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
    ) {
        self.hooks = hooks
        self.bridgeGuard = bridgeGuard
    }

    private func syncSessionFromBridgeGuardIfNeeded() {
        let snap = bridgeGuard.snapshot()
        if snap.sessionSequence > syncedSessionSequence {
            syncedSessionSequence = snap.sessionSequence
            currentSessionID = snap.activeSessionID
            activeShareBatchID = nil
            recentSave = nil
            suppressedTreasureIDs.removeAll(keepingCapacity: false)
            suppressedPlayIDs.removeAll(keepingCapacity: false)
            currentGeneration &+= 1
        }
    }

    public func startSession(_ sessionID: UUID, expectedEpoch: UInt64? = nil) {
        if expectedEpoch == nil {
            bridgeGuard.startSession(sessionID)
        }
        syncSessionFromBridgeGuardIfNeeded()
    }

    public func invalidateAll(expectedEpoch: UInt64? = nil) {
        syncSessionFromBridgeGuardIfNeeded()
        if let expectedEpoch {
            guard bridgeGuard.currentEpoch == expectedEpoch else {
                return
            }
        } else {
            bridgeGuard.invalidateAll()
        }
        currentGeneration &+= 1
        activeShareBatchID = nil
        recentSave = nil
    }

    public func beginShareBatch(_ batchID: UUID, in sessionID: UUID) {
        syncSessionFromBridgeGuardIfNeeded()
        guard sessionID == currentSessionID else { return }
        activeShareBatchID = batchID
    }

    public func recordRecentSave(
        treasureID: UUID,
        wasNewlyCreated: Bool,
        sessionID: UUID,
        batchID: UUID? = nil
    ) {
        syncSessionFromBridgeGuardIfNeeded()
        guard sessionID == currentSessionID else { return }
        if let activeShareBatchID, let batchID, batchID != activeShareBatchID { return }
        recentSave = RecentSaveRecord(
            treasureID: treasureID,
            wasNewlyCreated: wasNewlyCreated,
            sessionID: sessionID,
            batchID: batchID
        )
    }

    public func isSuppressed(treasureID: UUID) -> Bool {
        suppressedTreasureIDs.contains(treasureID)
    }

    public func isSuppressed(playID: UUID) -> Bool {
        suppressedPlayIDs.contains(playID)
    }

    public func shouldAcceptLateCallback(
        sessionID: UUID,
        generation: UInt64,
        libraryVersion: Int64,
        currentLibraryVersion: Int64,
        treasureID: UUID?,
        playID: UUID?
    ) -> Bool {
        syncSessionFromBridgeGuardIfNeeded()
        guard currentSessionID == sessionID,
              currentGeneration == generation,
              libraryVersion == currentLibraryVersion
        else {
            return false
        }
        if let treasureID, suppressedTreasureIDs.contains(treasureID) {
            return false
        }
        if let playID, suppressedPlayIDs.contains(playID) {
            return false
        }
        return true
    }

    public func handle(_ command: TreasureControlCommand) async -> TreasureControlOutcome {
        await handle(command, requireExactTitle: false)
    }

    func handle(_ command: TreasureControlCommand, requireExactTitle: Bool) async -> TreasureControlOutcome {
        syncSessionFromBridgeGuardIfNeeded()
        let sessionID = currentSessionID
        guard let bridgeToken = bridgeGuard.captureToken(for: sessionID) else {
            return .staleDiscarded
        }
        currentGeneration &+= 1
        let opGeneration = currentGeneration

        if let target = bridgeGuard.target(session: sessionID) {
            activeShareBatchID = target.0
            if recentSave?.batchID != target.0 { recentSave = nil }
        }
        switch command {
        case .withdrawPrevious(let batchID, let kind):
            guard let batchID, bridgeGuard.withdrawIfMatching(batch: batchID, session: sessionID, requestedKind: kind)
            else { return .clarify([]) }
            return await handleDoNotRemember(batchID: batchID, sessionID: sessionID, opGeneration: opGeneration,
                                             bridgeToken: bridgeToken, requestedKind: kind)
        case .doNotRemember(let batchID):
            return await handleDoNotRemember(
                batchID: batchID,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .explicitOnly(let cue, let explicitTargetID):
            var explicitTargetID = explicitTargetID
            if cue == nil, explicitTargetID == nil,
               let batch = bridgeGuard.target(session: sessionID, tightening: .explicitOnly)?.0 {
                // Cross the MainActor commit barrier before consulting the receipt.
                do { _ = try await hooks.readSnapshot() }
                catch { return .failed(message: "暂时无法确认范围。", localSuppressionActive: true) }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken),
                      let target = bridgeGuard.target(session: sessionID), target.0 == batch
                else { return .staleDiscarded }
                guard let receipt = target.1 else { return .pendingExplicitOnly }
                explicitTargetID = receipt.id
            }
            return await handleExplicitOnly(
                cue: cue,
                requireExactTitle: requireExactTitle,
                explicitTargetID: explicitTargetID,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .stopTelling(let cue, let explicitTargetID, let freshPlayID, let safeShortTitle):
            var explicitTargetID = explicitTargetID
            if cue == nil, explicitTargetID == nil, freshPlayID == nil,
               let target = bridgeGuard.target(session: sessionID, tightening: .disabled), let sessionID {
                await hooks.cancelPendingCollection(sessionID, target.0)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken),
                      let current = bridgeGuard.target(session: sessionID), current.0 == target.0,
                      let receipt = current.1 else { return .staleDiscarded }
                explicitTargetID = receipt.id
            }
            return await handleStopTelling(
                cue: cue,
                requireExactTitle: requireExactTitle,
                explicitTargetID: explicitTargetID,
                freshPlayID: freshPlayID,
                safeShortTitle: safeShortTitle,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .forget(let cue, let explicitTargetID, let freshPlayID, let safeShortTitle):
            var explicitTargetID = explicitTargetID
            if cue == nil, explicitTargetID == nil, freshPlayID == nil,
               let target = bridgeGuard.target(session: sessionID, tightening: .disabled), let sessionID {
                await hooks.cancelPendingCollection(sessionID, target.0)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken),
                      let current = bridgeGuard.target(session: sessionID), current.0 == target.0,
                      let receipt = current.1 else { return .staleDiscarded }
                explicitTargetID = receipt.id
            }
            return await handleForget(
                cue: cue,
                requireExactTitle: requireExactTitle,
                explicitTargetID: explicitTargetID,
                freshPlayID: freshPlayID,
                safeShortTitle: safeShortTitle,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )
        }
    }

    private func isStillCurrent(
        sessionID: UUID?,
        opGeneration: UInt64,
        bridgeToken: TreasureControlBridgeGuard.Token
    ) -> Bool {
        !Task.isCancelled
            && currentSessionID == sessionID
            && currentGeneration == opGeneration
            && bridgeGuard.isValid(bridgeToken)
    }

    private func handleDoNotRemember(
        batchID: UUID?,
        sessionID: UUID?,
        opGeneration: UInt64,
        bridgeToken: TreasureControlBridgeGuard.Token,
        requestedKind: TreasureKind? = nil
    ) async -> TreasureControlOutcome {
        let targetBatchID = batchID ?? activeShareBatchID
        if bridgeGuard.target(session: sessionID)?.0 == targetBatchID {
            _ = bridgeGuard.target(session: sessionID, tightening: .disabled)
        }
        if let sessionID {
            await hooks.cancelPendingCollection(sessionID, targetBatchID)
        }
        guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
            return .staleDiscarded
        }

        let target = bridgeGuard.target(session: sessionID)
        let receipt = target?.0 == targetBatchID ? target?.1 : nil
        if requestedKind != nil, receipt?.created == false { return .clarify([]) }
        if let receipt, let sessionID {
            recentSave = .init(treasureID: receipt.id, wasNewlyCreated: receipt.created,
                               sessionID: sessionID, batchID: targetBatchID)
        }
        let matchesRecentBatch: Bool
        if let recent = recentSave {
            if let targetBatchID {
                matchesRecentBatch = recent.batchID == targetBatchID
            } else {
                matchesRecentBatch = recent.batchID == nil
            }
        } else {
            matchesRecentBatch = false
        }

        guard let recent = recentSave,
              recent.sessionID == sessionID,
              recent.wasNewlyCreated,
              matchesRecentBatch
        else {
            if targetBatchID == nil || targetBatchID == activeShareBatchID {
                activeShareBatchID = nil
            }
            if matchesRecentBatch {
                recentSave = nil
            }
            return .cancelledPendingCollection(revokedCreatedID: nil)
        }

        do {
            let snapshot = try await hooks.readSnapshot()
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            if let requestedKind,
               snapshot.items.first(where: { $0.id == recent.treasureID })?.kind != requestedKind {
                return .clarify([])
            }
            if let receipt, snapshot.libraryVersion != receipt.library ||
                snapshot.items.first(where: { $0.id == receipt.id })?.revision != receipt.revision {
                return .staleDiscarded
            }
            try await hooks.revokeCreatedItem(recent.treasureID, snapshot.libraryVersion, bridgeToken)
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            if targetBatchID == nil || targetBatchID == activeShareBatchID {
                activeShareBatchID = nil
            }
            if recentSave?.treasureID == recent.treasureID && recentSave?.sessionID == recent.sessionID {
                recentSave = nil
            }
            suppressedTreasureIDs.insert(recent.treasureID)
            await hooks.invalidateActivePlaybackAndContext(recent.treasureID, nil)
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            return .cancelledPendingCollection(revokedCreatedID: recent.treasureID)
        } catch {
            if error is TreasureControlBridgeError {
                return .staleDiscarded
            }
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            suppressedTreasureIDs.insert(recent.treasureID)
            await hooks.invalidateActivePlaybackAndContext(recent.treasureID, nil)
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            return .failed(
                message: "没能撤销刚才保存的内容，不过这次对话里我不会再提到它了。",
                localSuppressionActive: true
            )
        }
    }

    private func handleExplicitOnly(
        cue: String?,
        requireExactTitle: Bool,
        explicitTargetID: UUID?,
        sessionID: UUID?,
        opGeneration: UInt64,
        bridgeToken: TreasureControlBridgeGuard.Token
    ) async -> TreasureControlOutcome {
        let snapshot: TreasureSnapshot
        do {
            snapshot = try await hooks.readSnapshot()
        } catch {
            if error is TreasureControlBridgeError {
                return .staleDiscarded
            }
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            return .failed(message: "读取百宝箱失败，请稍后再试。", localSuppressionActive: false)
        }
        guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
            return .staleDiscarded
        }

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID,
                             requireExactTitle: requireExactTitle) {
        case .none:
            return .noMatch(message: "我没找到你说的那条收藏。")
        case .ambiguous(let options):
            return .clarify(options)
        case .matched(let target):
            if target.recallPolicy == .disabled {
                return .disabledRequiresSettingsRestore(
                    targetID: target.id,
                    guidance: Self.disabledRestoreGuidanceText
                )
            }
            do {
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                _ = try await hooks.setRecallPolicy(target.id, .explicitOnly, snapshot.libraryVersion, bridgeToken)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .updatedRecallPolicy(targetID: target.id, policy: .explicitOnly)
            } catch {
                if error is TreasureControlBridgeError {
                    return .staleDiscarded
                }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                suppressedTreasureIDs.insert(target.id)
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(message: "更新使用范围失败，本次对话里我不会再讲这条了。", localSuppressionActive: true)
            }
        }
    }

    private func handleStopTelling(
        cue: String?,
        requireExactTitle: Bool,
        explicitTargetID: UUID?,
        freshPlayID: UUID?,
        safeShortTitle: String?,
        sessionID: UUID?,
        opGeneration: UInt64,
        bridgeToken: TreasureControlBridgeGuard.Token
    ) async -> TreasureControlOutcome {
        if let freshPlayID {
            do {
                let snapshot = try await hooks.readSnapshot()
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                suppressedPlayIDs.insert(freshPlayID)
                let shortTitle = (safeShortTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? "这条内容"
                _ = try await hooks.disableFreshDelivery(freshPlayID, shortTitle, snapshot.libraryVersion, bridgeToken)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(nil, freshPlayID)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .disabledFreshDelivery(playID: freshPlayID)
            } catch {
                if error is TreasureControlBridgeError {
                    return .staleDiscarded
                }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                suppressedPlayIDs.insert(freshPlayID)
                await hooks.invalidateActivePlaybackAndContext(nil, freshPlayID)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用记录，不过这次对话里我不会再讲这条了。",
                    localSuppressionActive: true
                )
            }
        }

        let snapshot: TreasureSnapshot
        do {
            snapshot = try await hooks.readSnapshot()
        } catch {
            if error is TreasureControlBridgeError {
                return .staleDiscarded
            }
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            if let explicitTargetID {
                suppressedTreasureIDs.insert(explicitTargetID)
                await hooks.invalidateActivePlaybackAndContext(explicitTargetID, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用状态，不过这次对话里我不会再讲这条了。",
                    localSuppressionActive: true
                )
            }
            return .failed(message: "读取百宝箱失败，请稍后再试。", localSuppressionActive: false)
        }
        guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
            return .staleDiscarded
        }

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID,
                             requireExactTitle: requireExactTitle) {
        case .none:
            return .noMatch(message: "我没找到你说的那条收藏。")
        case .ambiguous(let options):
            return .clarify(options)
        case .matched(let target):
            suppressedTreasureIDs.insert(target.id)
            do {
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                _ = try await hooks.setRecallPolicy(target.id, .disabled, snapshot.libraryVersion, bridgeToken)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .disabledItem(targetID: target.id)
            } catch {
                if error is TreasureControlBridgeError {
                    return .staleDiscarded
                }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用状态，不过这次对话里我不会再讲这条了。",
                    localSuppressionActive: true
                )
            }
        }
    }

    private func handleForget(
        cue: String?,
        requireExactTitle: Bool,
        explicitTargetID: UUID?,
        freshPlayID: UUID?,
        safeShortTitle: String?,
        sessionID: UUID?,
        opGeneration: UInt64,
        bridgeToken: TreasureControlBridgeGuard.Token
    ) async -> TreasureControlOutcome {
        if let freshPlayID {
            do {
                let snapshot = try await hooks.readSnapshot()
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                suppressedPlayIDs.insert(freshPlayID)
                let shortTitle = (safeShortTitle?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
                    $0.isEmpty ? nil : $0
                } ?? "这条内容"
                // FR-10：「忘掉」对新作同样持久化停用标记并引导用户到设置页手动删除。
                _ = try await hooks.disableFreshDelivery(freshPlayID, shortTitle, snapshot.libraryVersion, bridgeToken)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(nil, freshPlayID)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .disabledAndGuideToSettings(
                    targetID: freshPlayID,
                    guidance: Self.forgetGuidanceText
                )
            } catch {
                if error is TreasureControlBridgeError {
                    return .staleDiscarded
                }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                suppressedPlayIDs.insert(freshPlayID)
                await hooks.invalidateActivePlaybackAndContext(nil, freshPlayID)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用状态，不过这次对话里我不会再讲这条了。你也可以稍后到「设置 > 记忆 > 小瓜的百宝箱」里手动删除。",
                    localSuppressionActive: true
                )
            }
        }

        let snapshot: TreasureSnapshot
        do {
            snapshot = try await hooks.readSnapshot()
        } catch {
            if error is TreasureControlBridgeError {
                return .staleDiscarded
            }
            guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                return .staleDiscarded
            }
            if let explicitTargetID {
                suppressedTreasureIDs.insert(explicitTargetID)
                await hooks.invalidateActivePlaybackAndContext(explicitTargetID, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用状态，不过这次对话里我不会再讲这条了。你也可以稍后到「设置 > 记忆 > 小瓜的百宝箱」里手动删除。",
                    localSuppressionActive: true
                )
            }
            return .failed(message: "读取百宝箱失败，请稍后再试。", localSuppressionActive: false)
        }
        guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
            return .staleDiscarded
        }

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID,
                             requireExactTitle: requireExactTitle) {
        case .none:
            return .noMatch(message: "我没找到你说的那条收藏。")
        case .ambiguous(let options):
            return .clarify(options)
        case .matched(let target):
            suppressedTreasureIDs.insert(target.id)
            do {
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                // FR-10：「忘掉」永不直接永久删除，而是持久化停用并引导用户到设置页手动删除。
                _ = try await hooks.setRecallPolicy(target.id, .disabled, snapshot.libraryVersion, bridgeToken)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .disabledAndGuideToSettings(
                    targetID: target.id,
                    guidance: Self.forgetGuidanceText
                )
            } catch {
                if error is TreasureControlBridgeError {
                    return .staleDiscarded
                }
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                await hooks.invalidateActivePlaybackAndContext(target.id, nil)
                guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
                    return .staleDiscarded
                }
                return .failed(
                    message: "没能保存停用状态，不过这次对话里我不会再讲这条了。你也可以稍后到「设置 > 记忆 > 小瓜的百宝箱」里手动删除。",
                    localSuppressionActive: true
                )
            }
        }
    }

    private enum TargetResolution {
        case none
        case matched(TreasureItemSnapshot)
        case ambiguous([TreasureClarificationOption])
    }

    private func resolveTarget(
        in items: [TreasureItemSnapshot],
        cue: String?,
        explicitTargetID: UUID?,
        requireExactTitle: Bool = false
    ) -> TargetResolution {
        if let explicitTargetID {
            if let found = items.first(where: { $0.id == explicitTargetID }) {
                return .matched(found)
            }
            return .none
        }

        guard let rawCue = cue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCue.isEmpty
        else {
            return .none
        }

        let normalizedCue = TreasureStructureKey.normalize(rawCue)
        if requireExactTitle && normalizedCue.isEmpty { return .none }
        let matches = items.filter { item in
            // A scope modifier for an incoming work can resemble prose in an unrelated story.
            if requireExactTitle { return item.title == cue }
            return TreasureStructureKey.normalize(item.title).contains(normalizedCue)
                || TreasureStructureKey.normalize(item.body).contains(normalizedCue)
        }

        if matches.isEmpty {
            return .none
        }
        if matches.count == 1 {
            return .matched(matches[0])
        }
        let options = matches.prefix(2).map {
            TreasureClarificationOption(id: $0.id, kind: $0.kind, title: $0.title)
        }
        return .ambiguous(Array(options))
    }
}
