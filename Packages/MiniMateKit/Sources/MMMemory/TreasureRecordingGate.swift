import Foundation
import MMCore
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
        var drafts: [UUID: DraftState] = [:]
        var heldTurns: [UUID: [RecordedTurn]] = [:]
        var permanentlyIsolatedTurnIDs: Set<UUID> = []
        var withdrawnBatchIDs: Set<UUID> = []
        var sealedBatches: [SealedShareBatch] = []
    }

    private let clock: any MMCore.Clock
    private let isFeatureEnabled: @Sendable () -> Bool
    private let currentLibraryVersion: @Sendable () -> Int64
    private let classifyTurn: @Sendable (UUID, RecordedTurn) -> RecordingTurnDisposition
    private let forwardToRecorder: @Sendable (ConversationRecordingEvent) -> Void
    private let onBatchSealed: @Sendable (SealedShareBatch) -> Void
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(
        clock: any MMCore.Clock,
        isFeatureEnabled: @escaping @Sendable () -> Bool,
        currentLibraryVersion: @escaping @Sendable () -> Int64,
        classifyTurn: @escaping @Sendable (UUID, RecordedTurn) -> RecordingTurnDisposition = { _, _ in .ordinary },
        forwardToRecorder: @escaping @Sendable (ConversationRecordingEvent) -> Void,
        onBatchSealed: @escaping @Sendable (SealedShareBatch) -> Void = { _ in }
    ) {
        self.clock = clock
        self.isFeatureEnabled = isFeatureEnabled
        self.currentLibraryVersion = currentLibraryVersion
        self.classifyTurn = classifyTurn
        self.forwardToRecorder = forwardToRecorder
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
            if now.timeIntervalSince(draft.updatedAt) > Self.draftIdleTimeout {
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
            forwardToRecorder(.sessionStarted(sessionID, date))

        case .turnFinished(let sessionID, let turn):
            handleTurnFinished(sessionID: sessionID, turn: turn)

        case .sessionEnded(let sessionID, let date):
            let sealed = sealCurrentDraftIfComplete(sessionID: sessionID)
            _ = sealed
            state.withLock { s in
                if let held = s.heldTurns.removeValue(forKey: sessionID) {
                    for turn in held {
                        s.permanentlyIsolatedTurnIDs.insert(turn.id)
                    }
                }
                s.drafts.removeValue(forKey: sessionID)
                s.activeSessions.remove(sessionID)
            }
            forwardToRecorder(.sessionEnded(sessionID, date))
        }
    }

    public func markDraftSensitiveBlocked(for sessionID: UUID) {
        state.withLock { s in
            if var draft = s.drafts[sessionID] {
                draft.isSensitiveBlocked = true
                s.withdrawnBatchIDs.insert(draft.batchID)
                s.drafts[sessionID] = draft
            }
            discardDraftLocked(&s, sessionID: sessionID)
        }
    }

    public func cancelPendingCollection(for sessionID: UUID, batchID: UUID? = nil) {
        state.withLock { s in
            if let draft = s.drafts[sessionID] {
                if batchID == nil || draft.batchID == batchID {
                    s.withdrawnBatchIDs.insert(draft.batchID)
                    discardDraftLocked(&s, sessionID: sessionID)
                }
            } else if batchID == nil {
                discardDraftLocked(&s, sessionID: sessionID)
            }
            if let batchID {
                s.withdrawnBatchIDs.insert(batchID)
                s.sealedBatches.removeAll { $0.sessionID == sessionID && $0.batchID == batchID }
            } else {
                for sealed in s.sealedBatches where sealed.sessionID == sessionID {
                    s.withdrawnBatchIDs.insert(sealed.batchID)
                }
                s.sealedBatches.removeAll { $0.sessionID == sessionID }
            }
        }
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
                || now.timeIntervalSince(draft.updatedAt) > Self.draftIdleTimeout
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
            let isExpired = now.timeIntervalSince(draft.updatedAt) > Self.draftIdleTimeout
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
            s.sealedBatches.append(batch)
            return batch
        }

        if let sealed {
            onBatchSealed(sealed)
        }
        return sealed
    }

    public func invalidateAll(reason: String) {
        _ = reason
        state.withLock { s in
            s.generation &+= 1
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
            s.drafts.removeAll(keepingCapacity: false)
            s.heldTurns.removeAll(keepingCapacity: false)
            s.sealedBatches.removeAll(keepingCapacity: false)
        }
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
               now.timeIntervalSince(existing.updatedAt) > Self.draftIdleTimeout {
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
                        s.sealedBatches.append(batch)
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
                            s.sealedBatches.append(batch)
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
        if let draft = s.drafts.removeValue(forKey: sessionID) {
            for id in draft.userTurnIDs {
                s.permanentlyIsolatedTurnIDs.insert(id)
            }
        }
    }

    private func hasNonEmptyContent(_ turn: RecordedTurn) -> Bool {
        !turn.userText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !turn.assistantText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
