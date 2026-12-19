import Foundation
import MMCore
import os

/// One per composition. Engine callbacks and the recorder's commit callback can run on
/// different executors. Pair finished events with forwarded ordinary turns synchronously.
public final class TreasureFinalBridge: Sendable {
    package static let strategy = "final-inline-v1"

    private struct Session: Sendable {
        let stamp: TreasureVersionStamp
        let conversationID: UUID
        var sealedForLimit = false
        let extraction = TreasureExtractionSignal()
        var limit: RecallPolicy = .automatic
        var pending: [UUID: TreasureListeningEvent] = [:]
        var approved: [TreasureListeningEvent] = []
        var expectedPermission: (id: UUID, text: String)?
        var permissions: [TreasureFinalCollection.Permission] = []
        var lastAccepted: TreasureListeningEvent?
        var hasOrdinaryTurn = false
        var endedAt: Date?
        var characters = 0
        var claimed = false
    }

    private struct State: Sendable {
        // UUIDs only, for this launch. A delayed start cannot reauthorize a closed session.
        var started: Set<UUID> = []
        var enabled = false
        var lookupEpoch: UInt64 = 0
        var generation: UInt64 = 0
        var sessions: [UUID: Session] = [:]
        // 本批即使没有有效普通轮而被清理，也要能让断线信号撤销同一连接的在途批次。
        var latestRecordingID: UUID?

        mutating func cancelSealedPredecessors(of id: UUID) {
            guard latestRecordingID == id else { return }
            for key in Array(sessions.keys) where key != id && sessions[key]?.sealedForLimit == true {
                end(key, status: "已取消上一批收藏")
            }
        }
        // 独立于当前语音会话。新连接不能顶掉冷启动任务，硬撤权必须同时取消两者。
        var coldStartIDs: Set<UUID>?
        var recovering: [UUID: TreasureExtractionSignal] = [:]
        // 普通 Final 的离页期限独立于收藏开关和临时提取许可。
        var deferredFinals: [UUID: Date] = [:]
        var transferredFinals: [UUID: Date] = [:]
        var status = "未开启"

        mutating func cancelRecovery() {
            coldStartIDs?.removeAll()
            for signal in recovering.values { signal.cancel() }
            recovering.removeAll()
        }

        mutating func report(_ message: String, for id: UUID) {
            if sessions[id]?.stamp.operationGeneration == generation { status = message }
        }

        mutating func end(_ id: UUID, status: String) {
            report(status, for: id)
            sessions.removeValue(forKey: id)?.extraction.cancel()
        }

        mutating func clearSessions(continuing group: UUID? = nil) {
            latestRecordingID = nil
            // 字数切批后用户可能马上接话。只保留同一语音会话内已明确按上限封口的批次。
            sessions = sessions.filter { _, session in
                if let group, session.conversationID == group, session.sealedForLimit, session.endedAt != nil {
                    return true
                }
                session.extraction.cancel()
                return false
            }
        }
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    public enum Strategy: Sendable {
        case inline
        case independent(threshold: Int)

        func acceptsInterruption(of event: TreasureListeningEvent) -> Bool {
            if !event.interrupted { return !event.interruptedByUserSpeech }
            guard case .independent = self else { return false }
            return event.interruptedByUserSpeech
        }
    }
    private let strategy: Strategy
    public init(strategy: Strategy = .inline) { self.strategy = strategy }
    public var strategyVersion: String {
        switch strategy {
        case .inline: Self.strategy
        case .independent(let threshold): "final-c2-x-v1-\(threshold)"
        }
    }
    public var status: String { state.withLock { $0.status } }

    public func deferFinal(_ id: UUID, until deadline: Date) {
        state.withLock { $0.deferredFinals[id] = deadline }
    }

    /// 在取消旧服务前交出等待中的期限，不移交收藏许可。
    public func transferDeferredFinals() {
        state.withLock { s in
            s.transferredFinals.merge(s.deferredFinals) { max($0, $1) }
            s.deferredFinals.removeAll()
        }
    }

    public func clearFinalDeadlines() {
        state.withLock {
            $0.deferredFinals.removeAll()
            $0.transferredFinals.removeAll()
        }
    }

    @MainActor
    public func resumeTransferredFinals(in store: MemoryStore, startRecovery: () -> Void) {
        // 由重载成功的组合根接手。未提交结束事件的轮次仍由记录器回调处理。
        let ids = state.withLock { Array($0.transferredFinals.keys) }
        var pending = false
        for id in ids {
            guard let session = try? store.session(id) else { continue }
            if session.isSummarized {
                state.withLock { $0.transferredFinals[id] = nil }
            } else if session.endedAt != nil {
                pending = true
            }
        }
        if pending { startRecovery() }
    }

    @MainActor
    func waitForTransferredFinal(_ id: UUID, maintenance: MemoryMaintenance) async throws {
        guard let deadline = state.withLock({ $0.transferredFinals[id] }) else { return }
        try await maintenance.waitForFinal(until: deadline)
        state.withLock { $0.transferredFinals[id] = nil }
    }

    func hasDeferredFinal(_ id: UUID) -> Bool {
        state.withLock { $0.deferredFinals[id] != nil }
    }

    /// 只在修复本机未结束记录后登记一次。前台恢复、重试和新会话不得增加 ID。
    public func registerColdStart(_ ids: [UUID]) {
        guard case .independent = strategy else { return }
        state.withLock { s in
            guard s.coldStartIDs == nil else { return }
            s.coldStartIDs = s.enabled ? Set(ids).subtracting(s.started) : []
        }
    }

    @MainActor
    func recover(_ id: UUID, maintenance: MemoryMaintenance, store: MemoryStore,
                 clock: any MMCore.Clock) async throws -> MaintenanceResult {
        let signal = state.withLock { s -> TreasureExtractionSignal? in
            guard s.enabled, s.coldStartIDs?.remove(id) != nil else { return nil }
            let signal = TreasureExtractionSignal()
            s.recovering[id] = signal
            return signal
        }
        guard let signal else {
            return try await maintenance.maintain(sessionID: id, kind: "final", recorder: nil)
        }
        defer { _ = state.withLock { $0.recovering.removeValue(forKey: id) } }
        guard let version = try? store.treasureLibraryVersion() else {
            return try await maintenance.maintain(sessionID: id, kind: "final", recorder: nil)
        }
        let stamp = TreasureVersionStamp(sessionOrBatchID: UUID(), operationGeneration: 1,
                                         libraryVersion: version, strategyVersion: strategyVersion)
        let guardState = TreasureCollectionGuardState(isFeatureEnabled: true, userLimit: .explicitOnly,
                                                      versionStamp: stamp)
        let permit = TreasureFinalCollection(session: id, approved: [], state: guardState,
            deadline: clock.now.addingTimeInterval(30), strategy: strategy, extraction: signal,
            coldStart: true) { [state] in
                state.withLock { $0.enabled && $0.recovering[id] === signal ? guardState : nil }
            }
        return try await maintenance.maintainFinal(sessionID: id, recorder: nil, collection: permit)
    }

    public func applySettings(_ settings: TreasureSettingsSnapshot, storeAvailable: Bool, providerReady: Bool) -> Bool {
        let enabled = settings.isEnabled && settings.allowsOnlineCollection && storeAvailable && providerReady
        setEnabled(enabled)
        return enabled
    }

    public var cancellableSession: UUID? {
        state.withLock { s in
            s.sessions.first { $0.value.stamp.operationGeneration == s.generation }?.key
        }
    }

    public func cancelCollection(session: UUID) {
        restrict(session: session, limit: .disabled)
    }

    /// The logical recording batch can rotate during a single conversation.
    /// Explicit revocation and service replacement must invalidate prior references.
    public var allowsGags: Bool { state.withLock { $0.enabled } }
    public var lookupEpoch: UInt64 { state.withLock { $0.lookupEpoch } }

    public func isActive(session: UUID) -> Bool {
        state.withLock { $0.sessions[session].map { $0.endedAt == nil } ?? false }
    }

    public func setEnabled(_ enabled: Bool) {
        state.withLock {
            $0.lookupEpoch &+= 1
            $0.enabled = enabled
            $0.cancelRecovery()
            $0.clearSessions()
            $0.status = enabled ? "等待新会话" : "未开启"
        }
    }

    public func invalidate() {
        state.withLock {
            $0.lookupEpoch &+= 1
            $0.cancelRecovery()
            $0.clearSessions()
            if $0.enabled { $0.status = "已取消，等待新会话" }
        }
    }

    var retainedSessionCount: Int { state.withLock { $0.sessions.count } }

    public func skip(session: UUID) {
        state.withLock {
            $0.deferredFinals[session] = nil
            $0.end(session, status: "未进行会话整理")
        }
    }

    @discardableResult
    public func restrict(session: UUID, limit: RecallPolicy) -> Bool {
        state.withLock { s in
            if limit == .disabled { s.cancelSealedPredecessors(of: session) }
            guard let old = s.sessions[session]?.limit else { return false }
            if limit == .disabled {
                s.lookupEpoch &+= 1
                s.end(session, status: "本次收藏已取消")
            } else {
                let next = RecallPolicy.strictest(old, limit)
                if next != old, s.sessions[session]?.claimed == true {
                    s.sessions[session]?.extraction.cancel()
                }
                s.sessions[session]?.limit = next
            }
            return true
        }
    }

    /// Reserve before isolating the turn. A lost or conflicting final invalidates X.
    public func expectPermission(session id: UUID, turn: UUID, text: String) -> Bool {
        guard case .independent = strategy else { return false }
        return state.withLock { s in
            guard let session = s.sessions[id], session.endedAt == nil else { return false }
            // 刚切批就听到权限指令时，不能让还在路上的旧批次绕过这条限制。
            if !session.hasOrdinaryTurn { s.cancelSealedPredecessors(of: id) }
            guard session.expectedPermission == nil, !text.isEmpty, text.count <= MemoryBatchLimit.range.upperBound else {
                s.end(id, status: "权限指令冲突或超限")
                return true
            }
            s.sessions[id]?.expectedPermission = (turn, text)
            return true
        }
    }

    public func listen(_ event: TreasureListeningEvent) {
        if case .disconnected = event.phase {
            restrict(session: event.sessionID, limit: .disabled)
            return
        }
        guard case .finished(let text, let final) = event.phase else { return }
        let valid = final && strategy.acceptsInterruption(of: event) && !event.exclusive &&
            event.canCollect && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        state.withLock { s in
            guard let session = s.sessions[event.sessionID], session.endedAt == nil else { return }
            if let expected = session.expectedPermission {
                guard valid, expected.id == event.turnID, expected.text.utf8.elementsEqual(text.utf8),
                      session.permissions.reduce(0, { $0 + $1.text.count }) + text.count < MemoryBatchLimit.range.upperBound,
                      session.lastAccepted.map({ $0.generation < event.generation && $0.connection == event.connection }) ?? true
                else {
                    s.end(event.sessionID, status: "权限指令失效")
                    return
                }
                s.sessions[event.sessionID]?.expectedPermission = nil
                s.sessions[event.sessionID]?.permissions.append(.init(after: session.approved.count, text: text))
                s.sessions[event.sessionID]?.characters += text.count
                s.sessions[event.sessionID]?.lastAccepted = event
                return
            }
            guard valid else { return }
            guard session.pending[event.turnID] == nil else {
                s.end(event.sessionID, status: "终稿冲突或超限")
                return
            }
            s.sessions[event.sessionID]?.pending[event.turnID] = event
        }
    }

    public func sealForLimit(session id: UUID, limit: Int = MemoryBatchLimit.standard, store: MemoryStore? = nil) {
        store?.sealInputLimit(limit, for: id)
        state.withLock { $0.sessions[id]?.sealedForLimit = true }
    }

    /// Invoked only for events the recording gate is forwarding to the ordinary recorder.
    public func record(_ event: ConversationRecordingEvent, library: Int64,
                       store: MemoryStore? = nil, conversationID: UUID? = nil) {
        state.withLock { s in
            if case .independent = strategy, case .sessionStarted(let id, _) = event {
                guard s.started.insert(id).inserted else { return }
                s.clearSessions(continuing: conversationID)
            }
            guard s.enabled else { return }
            switch event {
            case .sessionStarted(let id, _):
                s.generation &+= 1
                s.latestRecordingID = id
                s.sessions[id] = Session(stamp: .init(sessionOrBatchID: UUID(), operationGeneration: s.generation,
                    libraryVersion: library, strategyVersion: strategyVersion), conversationID: conversationID ?? id)
                if case .independent = strategy { s.status = "等待对话" }
                else { s.status = "等待会话结束" }
            case .turnFinished(let id, let turn):
                s.sessions[id]?.hasOrdinaryTurn = true
                guard let event = s.sessions[id]?.pending.removeValue(forKey: turn.id),
                      let session = s.sessions[id], session.endedAt == nil, turn.wasInterrupted == event.interrupted,
                      case .finished(let text, true) = event.phase, text.utf8.elementsEqual(turn.userText.utf8),
                      turn.startedAt <= event.time, event.time <= turn.endedAt else { return }
                if case .inline = strategy, session.approved.count >= 12 || session.characters + text.count > 3000 {
                    s.end(id, status: "旧版草稿超限")
                    return
                }
                guard session.stamp.libraryVersion == library ||
                        store?.permitsCollectionAdvance(from: session.stamp.libraryVersion, to: library) == true else {
                    s.end(id, status: "收藏库变更，已取消本批收藏")
                    return
                }
                guard session.lastAccepted.map({ $0.generation < event.generation && $0.connection == event.connection }) ?? true
                else {
                    s.end(id, status: "轮次或连接不一致，已取消本批收藏")
                    return
                }
                s.sessions[id]?.characters += text.count
                s.sessions[id]?.lastAccepted = event
                s.sessions[id]?.approved.append(event)
                let status: String = switch strategy {
                case .independent: "等待空闲整理"
                case .inline: "等待会话结束"
                }
                s.report("\(status) · \(session.approved.count + 1) 轮", for: id)
            case .sessionEnded(let id, let end):
                if s.sessions[id]?.expectedPermission != nil {
                    s.end(id, status: "缺少权限终稿")
                    return
                }
                guard s.sessions[id]?.hasOrdinaryTurn == true else {
                    s.end(id, status: "无普通对话，未整理")
                    return
                }
                s.sessions[id]?.pending.removeAll()
                s.sessions[id]?.endedAt = end
            }
        }
    }

    /// Call from TurnRecorder.onCommittedEvent for sessionEnded, never from recovery.
    @MainActor
    public func finish(session id: UUID, maintenance: MemoryMaintenance,
                       background: Bool = false) async throws -> MaintenanceResult {
        // Release 提前离页不会缩短空闲期。等待结束才取许可，关停或新连接可使其失效。
        defer { state.withLock { $0.deferredFinals[id] = nil } }
        if background {
            state.withLock { $0.transferredFinals[id] = nil }
        } else if let deadline = state.withLock({ $0.deferredFinals[id] }) {
            try await maintenance.waitForFinal(until: deadline)
        } else {
            // 换服务先于记录器提交时，新的提交回调也必须沿用原期限。
            try await waitForTransferredFinal(id, maintenance: maintenance)
        }
        try Task.checkCancellation()
        let captured = state.withLock { s -> Session? in
            guard let session = s.sessions[id], session.endedAt != nil, !session.claimed else { return nil }
            s.sessions[id]?.claimed = true
            s.sessions[id]?.approved.removeAll()
            s.report("会话整理中", for: id)
            return session
        }
        guard let captured, let endedAt = captured.endedAt else {
            return try await maintenance.maintain(sessionID: id, kind: "final", recorder: nil)
        }
        var status = "整理失败"
        defer {
            state.withLock { [status] s in
                if s.sessions[id]?.stamp == captured.stamp {
                    s.end(id, status: status)
                }
            }
        }
        let guardState = TreasureCollectionGuardState(isFeatureEnabled: true, userLimit: captured.limit,
                                                      versionStamp: captured.stamp)
        let permit = TreasureFinalCollection(session: id, approved: captured.approved, state: guardState,
            deadline: endedAt.addingTimeInterval(30), strategy: strategy, extraction: captured.extraction) { [state, strategy] in
                state.withLock { s in
                    guard let live = s.sessions[id], live.stamp == guardState.versionStamp,
                          live.limit == guardState.userLimit else { return nil }
                    if case .independent = strategy, !live.sealedForLimit,
                       s.generation != guardState.versionStamp.operationGeneration { return nil }
                    return guardState
                }
            }
        permit.permissions = captured.permissions
        let result = try await maintenance.maintainFinal(sessionID: id, recorder: nil, collection: permit)
        switch permit.stage {
        case .lowScore: status = "已整理，低于收藏门槛"
        case .invalidScore: status = "已整理，发现分数无效"
        case .extractionFailed: status = "已整理，提取失败"
        case .noProposal:
            status = "已整理，无提案"
            if let empty = permit.emptyProposal {
                status += " · 编号 \(empty.turns) 轮 · 权限 \(empty.permissions) 行 · \(empty.isNull ? "null" : "空数组")"
            }
        case .evidenceMismatch: status = "已整理，证据不符"
        case .created: status = "已收藏"
        case .duplicate: status = "已有作品"
        case .rejected: status = "已整理，无有效提案"
        case .writeFailed: status = "已整理，收藏保存失败"
        case .invalidated: status = captured.approved.isEmpty ? "已整理，无可用终稿" : "收藏许可失效"
        case .skipped, .pending: status = "未参与收藏"
        }
        if permit.matchedDisabled { status += " · 停用作品未恢复" }
        return result
    }
}
