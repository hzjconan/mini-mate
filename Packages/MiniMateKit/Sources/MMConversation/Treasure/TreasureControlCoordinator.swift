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

    private struct State {
        var isEnabled: Bool
        var activeSessionID: UUID?
        var sessionSequence: UInt64 = 0
        var epoch: UInt64 = 0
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
                s.epoch &+= 1
            }
            return s.epoch
        }
    }

    @discardableResult
    public func startSession(_ sessionID: UUID) -> UInt64 {
        state.withLock { s in
            s.activeSessionID = sessionID
            s.sessionSequence &+= 1
            s.epoch &+= 1
            return s.epoch
        }
    }

    @discardableResult
    public func invalidateAll() -> UInt64 {
        state.withLock { s in
            s.epoch &+= 1
            return s.epoch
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
        syncSessionFromBridgeGuardIfNeeded()
        let sessionID = currentSessionID
        guard let bridgeToken = bridgeGuard.captureToken(for: sessionID) else {
            return .staleDiscarded
        }
        currentGeneration &+= 1
        let opGeneration = currentGeneration

        switch command {
        case .doNotRemember(let batchID):
            return await handleDoNotRemember(
                batchID: batchID,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .explicitOnly(let cue, let explicitTargetID):
            return await handleExplicitOnly(
                cue: cue,
                explicitTargetID: explicitTargetID,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .stopTelling(let cue, let explicitTargetID, let freshPlayID, let safeShortTitle):
            return await handleStopTelling(
                cue: cue,
                explicitTargetID: explicitTargetID,
                freshPlayID: freshPlayID,
                safeShortTitle: safeShortTitle,
                sessionID: sessionID,
                opGeneration: opGeneration,
                bridgeToken: bridgeToken
            )

        case .forget(let cue, let explicitTargetID, let freshPlayID, let safeShortTitle):
            return await handleForget(
                cue: cue,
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
        bridgeToken: TreasureControlBridgeGuard.Token
    ) async -> TreasureControlOutcome {
        let targetBatchID = batchID ?? activeShareBatchID
        if let sessionID {
            await hooks.cancelPendingCollection(sessionID, targetBatchID)
        }
        guard isStillCurrent(sessionID: sessionID, opGeneration: opGeneration, bridgeToken: bridgeToken) else {
            return .staleDiscarded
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

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID) {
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
                return .failed(message: "更新使用范围失败，请稍后再试。", localSuppressionActive: false)
            }
        }
    }

    private func handleStopTelling(
        cue: String?,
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

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID) {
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

        switch resolveTarget(in: snapshot.items, cue: cue, explicitTargetID: explicitTargetID) {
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
        explicitTargetID: UUID?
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
        let matches = items.filter { item in
            TreasureStructureKey.normalize(item.title).contains(normalizedCue)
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
