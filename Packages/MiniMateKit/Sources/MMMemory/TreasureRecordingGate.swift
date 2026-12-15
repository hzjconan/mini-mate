import Foundation
@_spi(RecordingGate) import MMCore
import os

public enum RecordingTurnDisposition: Sendable, Equatable {
    case ordinary
    case pendingShare(userExcerpt: String)
    case entertainmentIsolated
    case mixed(ordinaryTurn: RecordedTurn?, shareUserExcerpt: String?)
    case refusedOrWithdrawn
}

public struct ShareDraftSnapshot: Sendable, Equatable {
    public let batchID: UUID
    public let sessionID: UUID
    public let generation: UInt64
    public let sourceVersion: Int
    public let userTurnIDs: [UUID]
    public let userFragments: [String]
    public let totalCharacterCount: Int
    public let isComplete: Bool
    public let isSensitiveBlocked: Bool
    public let recallLimit: RecallPolicy
    public let updatedAt: Date

    public init(
        batchID: UUID = UUID(),
        sessionID: UUID,
        generation: UInt64,
        sourceVersion: Int,
        userTurnIDs: [UUID],
        userFragments: [String],
        totalCharacterCount: Int,
        isComplete: Bool,
        isSensitiveBlocked: Bool,
        recallLimit: RecallPolicy,
        updatedAt: Date
    ) {
        self.batchID = batchID
        self.sessionID = sessionID
        self.generation = generation
        self.sourceVersion = sourceVersion
        self.userTurnIDs = userTurnIDs
        self.userFragments = userFragments
        self.totalCharacterCount = totalCharacterCount
        self.isComplete = isComplete
        self.isSensitiveBlocked = isSensitiveBlocked
        self.recallLimit = recallLimit
        self.updatedAt = updatedAt
    }
}

public struct SealedShareBatch: Sendable, Equatable {
    public let batchID: UUID
    public let sessionID: UUID
    public let generation: UInt64
    public let sourceVersion: Int
    public let libraryVersion: Int64
    public let userTurnIDs: [UUID]
    public let userFragments: [String]
    public let recallLimit: RecallPolicy
    public let sealedAt: Date

    public init(
        batchID: UUID = UUID(),
        sessionID: UUID,
        generation: UInt64,
        sourceVersion: Int,
        libraryVersion: Int64,
        userTurnIDs: [UUID],
        userFragments: [String],
        recallLimit: RecallPolicy,
        sealedAt: Date
    ) {
        self.batchID = batchID
        self.sessionID = sessionID
        self.generation = generation
        self.sourceVersion = sourceVersion
        self.libraryVersion = libraryVersion
        self.userTurnIDs = userTurnIDs
        self.userFragments = userFragments
        self.recallLimit = recallLimit
        self.sealedAt = sealedAt
    }
}

/// S1.1 写入前分流隔离网关：置于 `onRecordingEvent` 与 `TurnRecorder.enqueue` 之间。
/// 所有草稿与暂留轮均仅存内存，永不写入 SwiftData，防止娱乐/疑似分享/撤回内容污染 004 普通记忆。
public final class TreasureRecordingGate: Sendable {
    public static let maxDraftTurns = 12
    public static let maxDraftCharacters = 3000
    public static let draftIdleTimeout: TimeInterval = 300

    private struct DraftState {
        var batchID: UUID
        var generation: UInt64
        var sourceVersion: Int
        var userTurnIDs: [UUID]
        var userFragments: [String]
        var totalCharacterCount: Int
        var isComplete: Bool
        var isSensitiveBlocked: Bool
        var recallLimit: RecallPolicy
        var updatedAt: Date

        func snapshot(sessionID: UUID) -> ShareDraftSnapshot {
            ShareDraftSnapshot(
                batchID: batchID,
                sessionID: sessionID,
                generation: generation,
                sourceVersion: sourceVersion,
                userTurnIDs: userTurnIDs,
                userFragments: userFragments,
                totalCharacterCount: totalCharacterCount,
                isComplete: isComplete,
                isSensitiveBlocked: isSensitiveBlocked,
                recallLimit: recallLimit,
                updatedAt: updatedAt
            )
        }
    }

    private struct State {
        var generation: UInt64 = 0
        var activeSessions: Set<UUID> = []
        var reportedTurns: [UUID: UInt64] = [:]
        var drafts: [UUID: DraftState] = [:]
        var heldTurns: [UUID: [RecordedTurn]] = [:]
        var permanentlyIsolatedTurnIDs: Set<UUID> = []
        var withdrawnBatchIDs: Set<UUID> = []
        var sealedBatches: [UUID: UUID] = [:]
        var observedGeneration: [UUID: UInt64] = [:]
        var staged: [UUID: (TreasureListeningEvent, TreasureListeningDecision, UInt64)] = [:]
        var timers: [UUID: Task<Void, Never>] = [:]
    }

    private let clock: any MMCore.Clock
    private let isFeatureEnabled: @Sendable () -> Bool
    private let currentLibraryVersion: @Sendable () -> Int64
    private let classifyTurn: @Sendable (UUID, RecordedTurn) -> RecordingTurnDisposition
    private let forwardToRecorder: @Sendable (ConversationRecordingEvent) -> Void
    private let issuer: TreasureSealIssuer
    private let collect: (@Sendable (TreasureSealedEvidence) -> Void)?
    private let onListeningProgress: @Sendable (UUID, TreasureListeningProgress) -> Void
    private let onListeningDiscarded: @Sendable (UUID) -> Void
    private let onBatchSealed: @Sendable (SealedShareBatch) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        clock: any MMCore.Clock,
        isFeatureEnabled: @escaping @Sendable () -> Bool,
        currentLibraryVersion: @escaping @Sendable () -> Int64,
        classifyTurn: @escaping @Sendable (UUID, RecordedTurn) -> RecordingTurnDisposition = { _, _ in .ordinary },
        forwardToRecorder: @escaping @Sendable (ConversationRecordingEvent) -> Void,
        issuer: TreasureSealIssuer = .init(),
        collect: (@Sendable (TreasureSealedEvidence) -> Void)? = nil,
        onListeningProgress: @escaping @Sendable (UUID, TreasureListeningProgress) -> Void = { _, _ in },
        onListeningDiscarded: @escaping @Sendable (UUID) -> Void = { _ in },
        onBatchSealed: @escaping @Sendable (SealedShareBatch) -> Void = { _ in }
    ) {
        self.clock = clock
        self.isFeatureEnabled = isFeatureEnabled
        self.currentLibraryVersion = currentLibraryVersion
        self.classifyTurn = classifyTurn
        self.forwardToRecorder = forwardToRecorder
        self.issuer = issuer
        self.collect = collect
        self.onListeningProgress = onListeningProgress
        self.onListeningDiscarded = onListeningDiscarded
        self.onBatchSealed = onBatchSealed
    }

    public var currentGeneration: UInt64 {
        state.withLock { $0.generation }
    }

    public func isBatchWithdrawn(_ batchID: UUID) -> Bool {
        state.withLock { $0.withdrawnBatchIDs.contains(batchID) }
    }

    public func currentDraft(for sessionID: UUID) -> ShareDraftSnapshot? {
        let now = clock.now
        return state.withLock { s in
            guard let draft = s.drafts[sessionID] else { return nil }
            if now.timeIntervalSince(draft.updatedAt) >= Self.draftIdleTimeout {
                return nil
            }
            return draft.snapshot(sessionID: sessionID)
        }
    }

    public func markDraftComplete(for sessionID: UUID, recallLimit: RecallPolicy = .automatic) {
        state.withLock { s in
            guard var draft = s.drafts[sessionID] else { return }
            draft.isComplete = true
            draft.recallLimit = RecallPolicy.strictest(draft.recallLimit, recallLimit)
            s.drafts[sessionID] = draft
        }
    }

    public func handle(_ event: ConversationRecordingEvent) {
        switch event {
        case .sessionStarted(let sessionID, let date):
            state.withLock { s in
                _ = s.activeSessions.insert(sessionID)
            }
            onListeningProgress(sessionID, .sessionStarted)
            forwardToRecorder(.sessionStarted(sessionID, date))

        case .turnFinished(let sessionID, let turn):
            if let staged = state.withLock({ $0.staged.removeValue(forKey: turn.id) }) {
                apply(staged, session: sessionID, turn: turn)
            } else {
                handleTurnFinished(sessionID: sessionID, turn: turn)
            }

        case .sessionEnded(let sessionID, let date):
            _ = sealCurrentDraftIfComplete(sessionID: sessionID)
            state.withLock { s in
                discardDraftLocked(&s, sessionID: sessionID)
                s.staged = s.staged.filter { $0.value.0.sessionID != sessionID }
                s.activeSessions.remove(sessionID)
                s.reportedTurns.removeValue(forKey: sessionID)
            }
            onListeningProgress(sessionID, .sessionEnded)
            forwardToRecorder(.sessionEnded(sessionID, date))
        }
    }

    public func markDraftSensitiveBlocked(for sessionID: UUID) {
        let ended = state.withLock { s in
            let batch = s.drafts[sessionID]?.batchID
            if var draft = s.drafts[sessionID] {
                draft.isSensitiveBlocked = true
                s.withdrawnBatchIDs.insert(draft.batchID)
                s.drafts[sessionID] = draft
            }
            discardDraftLocked(&s, sessionID: sessionID)
            return batch
        }
        if let ended { onListeningProgress(sessionID, .ended(batch: ended)) }
    }

    public func cancelPendingCollection(for sessionID: UUID, batchID: UUID? = nil) {
        let ended = state.withLock { s in
            var removed: UUID?
            if let draft = s.drafts[sessionID] {
                if batchID == nil || draft.batchID == batchID {
                    removed = draft.batchID
                    s.withdrawnBatchIDs.insert(draft.batchID)
                    discardDraftLocked(&s, sessionID: sessionID)
                }
            } else if batchID == nil {
                discardDraftLocked(&s, sessionID: sessionID)
            }
            if let batchID {
                s.withdrawnBatchIDs.insert(batchID)
                s.sealedBatches.removeValue(forKey: batchID)
            } else {
                for (id, session) in s.sealedBatches where session == sessionID {
                    s.withdrawnBatchIDs.insert(id)
                }
                s.sealedBatches = s.sealedBatches.filter { $0.value != sessionID }
            }
            return removed
        }
        if let ended { onListeningProgress(sessionID, .ended(batch: ended)) }
    }

    @discardableResult
    public func resolvePendingAsOrdinary(sessionID: UUID) -> Bool {
        let now = clock.now
        let enabled = isFeatureEnabled()
        let turnsToRelease: [RecordedTurn]? = state.withLock { s in
            if !enabled {
                discardDraftLocked(&s, sessionID: sessionID)
                return nil
            }
            if let draft = s.drafts[sessionID],
               s.withdrawnBatchIDs.contains(draft.batchID)
                || now.timeIntervalSince(draft.updatedAt) >= Self.draftIdleTimeout
                || draft.isSensitiveBlocked
                || draft.recallLimit == .disabled
            {
                discardDraftLocked(&s, sessionID: sessionID)
                return nil
            }
            guard let held = s.heldTurns[sessionID], !held.isEmpty else { return nil }
            guard held.allSatisfy({ !s.permanentlyIsolatedTurnIDs.contains($0.id) }) else {
                discardDraftLocked(&s, sessionID: sessionID)
                return nil
            }
            s.heldTurns.removeValue(forKey: sessionID)
            s.drafts.removeValue(forKey: sessionID)
            return held
        }
        guard let turnsToRelease else { return false }
        for turn in turnsToRelease {
            forwardToRecorder(.turnFinished(sessionID, turn))
        }
        return true
    }

    @discardableResult
    public func sealCurrentDraftIfComplete(sessionID: UUID) -> SealedShareBatch? {
        let now = clock.now
        let enabled = isFeatureEnabled()
        let libraryVersion = currentLibraryVersion()

        let sealed: SealedShareBatch? = state.withLock { s in
            guard let draft = s.drafts[sessionID] else { return nil }
            let isExpired = now.timeIntervalSince(draft.updatedAt) >= Self.draftIdleTimeout
            if isExpired || !enabled || s.withdrawnBatchIDs.contains(draft.batchID) || draft.isSensitiveBlocked || draft.recallLimit == .disabled {
                discardDraftLocked(&s, sessionID: sessionID)
                return nil
            }
            guard draft.isComplete, !draft.userTurnIDs.isEmpty else {
                return nil
            }
            let batch = SealedShareBatch(
                batchID: draft.batchID,
                sessionID: sessionID,
                generation: draft.generation,
                sourceVersion: draft.sourceVersion,
                libraryVersion: libraryVersion,
                userTurnIDs: draft.userTurnIDs,
                userFragments: draft.userFragments,
                recallLimit: draft.recallLimit,
                sealedAt: now
            )
            discardDraftLocked(&s, sessionID: sessionID)
            s.sealedBatches[batch.batchID] = sessionID
            return batch
        }

        if let sealed {
            onBatchSealed(sealed)
        }
        return sealed
    }

    public func invalidateAll(reason: String) {
        _ = reason
        let (discarded, drafts) = state.withLock { s in
            let drafts = s.drafts.mapValues(\.batchID)
            let ids = s.staged.values.compactMap { $0.1.targetBatch } + drafts.values
            s.generation &+= 1
            s.permanentlyIsolatedTurnIDs.formUnion(s.staged.keys)
            s.staged.removeAll()
            for (_, held) in s.heldTurns {
                for turn in held {
                    s.permanentlyIsolatedTurnIDs.insert(turn.id)
                }
            }
            for (_, draft) in s.drafts {
                for id in draft.userTurnIDs {
                    s.permanentlyIsolatedTurnIDs.insert(id)
                }
            }
            for task in s.timers.values { task.cancel() }
            s.timers.removeAll()
            s.drafts.removeAll(keepingCapacity: false)
            s.heldTurns.removeAll(keepingCapacity: false)
            s.sealedBatches.removeAll(keepingCapacity: false)
            return (ids, drafts)
        }
        for (session, batch) in drafts { onListeningProgress(session, .ended(batch: batch)) }
        for batch in discarded { onListeningDiscarded(batch) }
    }

    private func handleTurnFinished(sessionID: UUID, turn: RecordedTurn) {
        let now = clock.now
        let enabled = isFeatureEnabled()
        let disposition = classifyTurn(sessionID, turn)
        let libraryVersion = currentLibraryVersion()

        let (eventsToForward, sealedBatch): ([ConversationRecordingEvent], SealedShareBatch?) = state.withLock { s in
            var events: [ConversationRecordingEvent] = []
            var sealed: SealedShareBatch?

            // 1. 先检查现有草稿 5 分钟空闲超时
            if let existing = s.drafts[sessionID],
               now.timeIntervalSince(existing.updatedAt) >= Self.draftIdleTimeout {
                discardDraftLocked(&s, sessionID: sessionID)
            }

            // 2. 功能关闭时：立即清理并永久隔离任何关停前遗留草稿/暂留轮，严禁回流普通记忆
            if !enabled {
                discardDraftLocked(&s, sessionID: sessionID)
                switch disposition {
                case .ordinary:
                    if !s.permanentlyIsolatedTurnIDs.contains(turn.id) {
                        events.append(.turnFinished(sessionID, turn))
                    }
                case .mixed(let ordinaryTurn, _):
                    if !s.permanentlyIsolatedTurnIDs.contains(turn.id),
                       let ordinaryTurn, hasNonEmptyContent(ordinaryTurn),
                       !s.permanentlyIsolatedTurnIDs.contains(ordinaryTurn.id) {
                        events.append(.turnFinished(sessionID, ordinaryTurn))
                    } else {
                        s.permanentlyIsolatedTurnIDs.insert(turn.id)
                    }
                case .pendingShare, .entertainmentIsolated, .refusedOrWithdrawn:
                    s.permanentlyIsolatedTurnIDs.insert(turn.id)
                }
                return (events, sealed)
            }

            // 3. 功能开启时按分类处置
            switch disposition {
            case .ordinary:
                if let existing = s.drafts[sessionID] {
                    if existing.isComplete && !existing.isSensitiveBlocked && !s.withdrawnBatchIDs.contains(existing.batchID) && existing.recallLimit != .disabled {
                        let batch = SealedShareBatch(
                            batchID: existing.batchID,
                            sessionID: sessionID,
                            generation: existing.generation,
                            sourceVersion: existing.sourceVersion,
                            libraryVersion: libraryVersion,
                            userTurnIDs: existing.userTurnIDs,
                            userFragments: existing.userFragments,
                            recallLimit: existing.recallLimit,
                            sealedAt: now
                        )
                        s.sealedBatches[batch.batchID] = sessionID
                        sealed = batch
                    }
                    discardDraftLocked(&s, sessionID: sessionID)
                }
                if !s.permanentlyIsolatedTurnIDs.contains(turn.id) {
                    events.append(.turnFinished(sessionID, turn))
                }

            case .pendingShare(let userExcerpt):
                guard !s.permanentlyIsolatedTurnIDs.contains(turn.id) else { break }
                s.heldTurns[sessionID, default: []].append(turn)
                appendDraftFragmentLocked(&s, sessionID: sessionID, turnID: turn.id, excerpt: userExcerpt, now: now)

            case .entertainmentIsolated:
                s.permanentlyIsolatedTurnIDs.insert(turn.id)

            case .mixed(let ordinaryTurn, let shareUserExcerpt):
                let wasAlreadyIsolated = s.permanentlyIsolatedTurnIDs.contains(turn.id)
                guard !wasAlreadyIsolated else { break }
                if let ordinaryTurn, hasNonEmptyContent(ordinaryTurn),
                   !s.permanentlyIsolatedTurnIDs.contains(ordinaryTurn.id) {
                    // 转发任何后续普通内容前，若存在未决暂留轮，必须先收口/隔离，杜绝后续倒序回流
                    if let held = s.heldTurns[sessionID], !held.isEmpty {
                        if let existing = s.drafts[sessionID],
                           existing.isComplete && !existing.isSensitiveBlocked && !s.withdrawnBatchIDs.contains(existing.batchID) && existing.recallLimit != .disabled {
                            let batch = SealedShareBatch(
                                batchID: existing.batchID,
                                sessionID: sessionID,
                                generation: existing.generation,
                                sourceVersion: existing.sourceVersion,
                                libraryVersion: libraryVersion,
                                userTurnIDs: existing.userTurnIDs,
                                userFragments: existing.userFragments,
                                recallLimit: existing.recallLimit,
                                sealedAt: now
                            )
                            s.sealedBatches[batch.batchID] = sessionID
                            sealed = batch
                        }
                        discardDraftLocked(&s, sessionID: sessionID)
                    }
                    events.append(.turnFinished(sessionID, ordinaryTurn))
                } else {
                    s.permanentlyIsolatedTurnIDs.insert(turn.id)
                }
                if let shareUserExcerpt {
                    let trimmed = shareUserExcerpt.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        appendDraftFragmentLocked(&s, sessionID: sessionID, turnID: turn.id, excerpt: trimmed, now: now)
                    }
                }

            case .refusedOrWithdrawn:
                s.permanentlyIsolatedTurnIDs.insert(turn.id)
                if let draft = s.drafts[sessionID] {
                    s.withdrawnBatchIDs.insert(draft.batchID)
                }
                discardDraftLocked(&s, sessionID: sessionID)
            }

            return (events, sealed)
        }

        if let sealedBatch {
            onBatchSealed(sealedBatch)
        }
        for event in eventsToForward {
            forwardToRecorder(event)
        }
    }

    private func appendDraftFragmentLocked(
        _ s: inout State,
        sessionID: UUID,
        turnID: UUID,
        excerpt: String,
        now: Date
    ) {
        var draft: DraftState
        if var existing = s.drafts[sessionID] {
            existing.sourceVersion += 1
            draft = existing
        } else {
            draft = DraftState(
                batchID: UUID(),
                generation: s.generation,
                sourceVersion: 1,
                userTurnIDs: [],
                userFragments: [],
                totalCharacterCount: 0,
                isComplete: false,
                isSensitiveBlocked: false,
                recallLimit: .automatic,
                updatedAt: now
            )
        }
        draft.userTurnIDs.append(turnID)
        draft.userFragments.append(excerpt)
        draft.totalCharacterCount += excerpt.count
        draft.updatedAt = now

        if draft.userTurnIDs.count > Self.maxDraftTurns || draft.totalCharacterCount > Self.maxDraftCharacters {
            // 超限直接废弃本次收藏草稿，不截断收藏，不泄漏到普通记忆
            s.drafts[sessionID] = draft
            discardDraftLocked(&s, sessionID: sessionID)
            return
        }
        s.drafts[sessionID] = draft
    }

    private func discardDraftLocked(_ s: inout State, sessionID: UUID) {
        if let held = s.heldTurns.removeValue(forKey: sessionID) {
            for turn in held {
                s.permanentlyIsolatedTurnIDs.insert(turn.id)
            }
        }
        s.timers.removeValue(forKey: sessionID)?.cancel()
        if let draft = s.drafts.removeValue(forKey: sessionID) {
            for id in draft.userTurnIDs {
                s.permanentlyIsolatedTurnIDs.insert(id)
            }
        }
    }

    public var pendingDraftCount: Int { state.withLock { $0.drafts.count } }

    public func listeningDraft(_ session: UUID) -> TreasureDraftEvidence? {
        guard let draft = currentDraft(for: session) else { return nil }
        return .init(batchID: draft.batchID, version: draft.sourceVersion, fragments: draft.userFragments)
    }

    public func stage(_ event: TreasureListeningEvent, decision: TreasureListeningDecision) {
        switch event.phase {
        case .finished:
            state.withLock { s in
                let generation = s.observedGeneration.removeValue(forKey: event.turnID) ?? s.generation
                s.staged[event.turnID] = (event, decision, generation)
            }
        case .disconnected:
            invalidateAll(reason: "offline")
        case .transcript:
            state.withLock { s in
                if s.observedGeneration[event.turnID] == nil { s.observedGeneration[event.turnID] = s.generation }
            }
        }
    }

    private func apply(_ staged: (TreasureListeningEvent, TreasureListeningDecision, UInt64),
                       session: UUID, turn: RecordedTurn) {
        let (event, decision, generation) = staged
        // Count only the Gate's accepted fragments. Never infer a turn
        // from partial/final callback counts, or report a stale generation.
        let report = isFeatureEnabled() && state.withLock { s in
            guard event.sessionID == session, generation == s.generation, s.activeSessions.contains(session),
                  s.reportedTurns[session].map({ event.generation > $0 }) ?? true else { return false }
            s.reportedTurns[session] = event.generation
            return true
        }
        var accepted = false
        defer {
            if !accepted, case .share(let batch, _, _, _, _, _) = decision {
                if report { onListeningProgress(session, .blocked) }
                onListeningDiscarded(batch)
            }
        }
        guard case .finished(let text, let final) = event.phase, event.sessionID == session,
              text == turn.userText else { return }
        switch decision {
        case .ordinary:
            handleTurnFinished(sessionID: session, turn: turn)
            if report { onListeningProgress(session, .ordinary) }
        case .isolate, .discard, .rejected:
            let prior = state.withLock { s in
                let prior = s.drafts[session]?.batchID
                s.permanentlyIsolatedTurnIDs.insert(turn.id)
                if decision != .isolate { discardDraftLocked(&s, sessionID: session) }
                return prior
            }
            guard report else { return }
            if event.interrupted || turn.wasInterrupted { onListeningProgress(session, .interrupted) }
            else if !final || text.isEmpty { onListeningProgress(session, .missingFinal) }
            else if decision == .isolate {
                if let prior { onListeningProgress(session, .isolated(batch: prior)) }
            } else if case .rejected = decision {
                onListeningProgress(session, .blocked)
            } else if let prior {
                onListeningProgress(session, .ended(batch: prior))
            }
        case let .share(batch, preceding, excerpt, prefix, complete, limit):
            let now = clock.now
            let enabled = isFeatureEnabled()
            let version = currentLibraryVersion()
            let disposition = classifyTurn(session, turn)
            let (sealed, ordinary, count) = state.withLock { s -> (SealedShareBatch?, RecordedTurn?, Int) in
                var sealed: SealedShareBatch?
                var ordinary: RecordedTurn?
                guard s.permanentlyIsolatedTurnIDs.insert(turn.id).inserted else { return (nil, nil, 0) }
                if preceding == 0, s.drafts[session]?.batchID != batch {
                    discardDraftLocked(&s, sessionID: session)
                }
                let old = s.drafts[session]
                guard enabled, event.canCollect, final, !event.exclusive, !event.interrupted, !turn.wasInterrupted,
                      s.activeSessions.contains(session), generation == s.generation,
                      !s.withdrawnBatchIDs.contains(batch), s.sealedBatches[batch] == nil,
                      (old?.sourceVersion ?? 0) == preceding, old == nil || old?.batchID == batch,
                      now.timeIntervalSince(old?.updatedAt ?? now) < Self.draftIdleTimeout,
                      !excerpt.isEmpty, (prefix ?? "") + excerpt == text,
                      limit != .disabled, disposition != .refusedOrWithdrawn else {
                    discardDraftLocked(&s, sessionID: session)
                    return (nil, nil, 0)
                }
                appendDraftFragmentLocked(&s, sessionID: session, turnID: turn.id, excerpt: excerpt, now: now)
                guard var draft = s.drafts[session] else { return (nil, nil, 0) }
                draft.batchID = batch
                draft.recallLimit = .strictest(draft.recallLimit, limit)
                draft.isComplete = complete
                s.drafts[session] = draft
                if let prefix, preceding == 0 {
                    ordinary = RecordedTurn(id: turn.id, startedAt: turn.startedAt, endedAt: turn.endedAt,
                        userText: prefix, userEmotion: nil, assistantText: "", assistantEmotions: [],
                        wasInterrupted: false, answerLatencyMs: turn.answerLatencyMs)
                }
                if complete {
                    sealed = SealedShareBatch(batchID: batch, sessionID: session, generation: generation,
                        sourceVersion: draft.sourceVersion, libraryVersion: version, userTurnIDs: draft.userTurnIDs,
                        userFragments: draft.userFragments, recallLimit: draft.recallLimit, sealedAt: now)
                    if collect != nil { s.sealedBatches[batch] = session }
                    discardDraftLocked(&s, sessionID: session)
                } else {
                    s.timers.removeValue(forKey: session)?.cancel()
                    let source = draft.sourceVersion
                    let deadline = now.addingTimeInterval(Self.draftIdleTimeout)
                    s.timers[session] = Task { [weak self, clock] in
                        while !Task.isCancelled {
                            let remaining = deadline.timeIntervalSince(clock.now)
                            if remaining <= 0 { break }
                            do { try await clock.sleep(for: .seconds(remaining)) } catch { return }
                        }
                        guard !Task.isCancelled, let self else { return }
                        let expired = self.state.withLock { state in
                            guard state.drafts[session]?.batchID == batch,
                                  state.drafts[session]?.sourceVersion == source else { return false }
                            self.discardDraftLocked(&state, sessionID: session)
                            return true
                        }
                        if expired {
                            self.onListeningProgress(session, .ended(batch: batch))
                            self.onListeningDiscarded(batch)
                        }
                    }
                }
                return (sealed, ordinary, draft.userTurnIDs.count)
            }
            accepted = count > 0
            if accepted && report {
                onListeningProgress(session, .accepted(batch: batch, turns: count, sealed: sealed != nil))
            }
            if let ordinary { forwardToRecorder(.turnFinished(session, ordinary)) }
            if let sealed {
                let fragments = zip(sealed.userTurnIDs, sealed.userFragments).enumerated().map { index, pair in
                    TreasureTurnFragment(sessionID: session, turnID: pair.0, turnNumber: index + 1,
                                         userFinalText: pair.1, recordedAt: now)
                }
                let evidence = TreasureSealedEvidence(session: session, batch: batch, generation: generation,
                    version: sealed.sourceVersion, library: version, fragments: fragments, limit: sealed.recallLimit)
                collect?(evidence.registered(by: issuer, isCurrent: { [state] in
                    state.withLock {
                        $0.generation == generation && $0.sealedBatches[batch] == session &&
                            !$0.withdrawnBatchIDs.contains(batch)
                    }
                }, release: { [state] in
                    state.withLock { s in
                        if s.generation == generation { s.sealedBatches.removeValue(forKey: batch) }
                    }
                }))
                onBatchSealed(sealed)
            }
        }
    }

    private func hasNonEmptyContent(_ turn: RecordedTurn) -> Bool {
        !turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
