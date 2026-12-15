import Foundation
import MMCore
import os

/// Volatile, one visible operation at a time. No content, model or transport errors.
public final class TreasureCollectionDiagnostics: Sendable {
    public enum Phase: String, Sendable {
        case idle = "未发现分享", waiting = "尚未讲完，等待续句", blocked = "发送前拦截", sent = "已请求"
        case incomplete = "收到续句，未确认完整", isolated = "续句已隔离", stopped = "未等到续句"
        case missingFinal = "未收到终稿", interrupted = "发言被打断"
        case unavailable = "提取未就绪", failed = "提取失败", invalid = "宿主复核未通过", empty = "未提取到作品"
        case malformed = "回包结构不符", turnMismatch = "行号不符", sourceMismatch = "类型或原文不符"
        case unverified = "完整性、风险或归属未通过"
        case saved = "已收藏", duplicate = "已存在", corrected = "已纠正", withdrawn = "已撤回"
        case storeError = "写库失败", timeout = "提取超时", cancelled = "已失效", processing = "封口复核中"
    }

    private struct State {
        var session: UUID?
        var batch: UUID?
        var source: UUID?
        var phase = Phase.idle
        var requests = 0
        var turns = 0
        var ended = false
        var start: ContinuousClock.Instant?
        var elapsed: Int?

        var openDraft: Bool { !ended && [.waiting, .incomplete, .isolated].contains(phase) }

        mutating func begin(_ id: UUID?, _ next: Phase, turns: Int = 0) {
            batch = id
            source = nil
            start = nil
            elapsed = nil
            phase = next
            self.turns = turns
            ended = false
        }

        mutating func closeDraft() {
            guard openDraft else { return }
            if phase == .waiting { phase = .stopped }
            ended = true
        }
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    public init() {}
    public var summary: String {
        state.withLock { s in
            var parts = [s.phase.rawValue]
            if s.turns > 0 { parts.append("已接收 \(s.turns) 轮") }
            if s.ended { parts.append("草稿已结束") }
            parts.append("累计请求 \(s.requests) 次")
            if let elapsed = s.elapsed { parts.append("\(elapsed) ms") }
            return parts.joined(separator: " · ")
        }
    }

    public func begin(_ id: UUID?, phase: Phase) {
        state.withLock { $0.begin(id, phase) }
    }

    /// Session closure may only end an unsealed draft. The asynchronous
    /// operation retains its batch identity until the real outcome arrives.
    public func record(session: UUID, progress: TreasureListeningProgress) {
        state.withLock { s in
            if case .sessionStarted = progress {
                if s.session != session { s.closeDraft() }
                s.session = session
                return
            }
            guard s.session == session else { return }
            switch progress {
            case .sessionStarted: break
            case .sessionEnded:
                s.closeDraft()
                s.session = nil
            case .accepted(let batch, let turns, let sealed):
                s.begin(batch, sealed ? .processing : turns == 1 ? .waiting : .incomplete, turns: turns)
            case .ended(let batch):
                if s.batch == batch { s.closeDraft() }
            case .isolated(let batch):
                if s.openDraft && s.batch == batch { s.phase = .isolated }
            case .ordinary:
                if s.openDraft { s.closeDraft() }
                else if s.phase != .processing && s.phase != .sent { s.begin(nil, .idle) }
            case .interrupted, .missingFinal, .blocked:
                guard s.phase != .processing && s.phase != .sent else { return }
                let phase: Phase
                switch progress {
                case .interrupted: phase = .interrupted
                case .missingFinal: phase = .missingFinal
                default: phase = .blocked
                }
                let hadDraft = s.openDraft
                s.begin(nil, phase, turns: hadDraft ? s.turns : 0)
                s.ended = hadDraft
            }
        }
    }

    // A correction has its own Gate ID, but the original request may
    // still be running. Only that specific operation may report on its behalf.
    func link(_ id: UUID, to source: UUID) {
        state.withLock {
            if $0.batch == id { $0.source = source }
        }
    }

    public func update(_ id: UUID, _ phase: Phase) {
        state.withLock {
            if phase == .sent { $0.requests += 1 }
            guard !$0.ended, $0.batch == id || $0.source == id else { return }
            switch $0.phase {
            case .sent, .processing, .waiting, .incomplete, .isolated: break
            case .saved, .corrected:
                guard phase == .withdrawn || phase == .storeError else { return }
            default: return
            }
            $0.phase = phase
            if phase == .sent { $0.start = .now; return }
            guard let start = $0.start else { return }
            let time = start.duration(to: .now).components
            $0.elapsed = Int(time.seconds * 1000 + time.attoseconds / 1_000_000_000_000_000)
        }
    }
}

/// The composition rotates the provider only after invalidating all paired
/// seals. A suspended operation must recheck its permit after taking a lease.
public final class TreasureCollectionRuntime: Sendable {
    public let diagnostics = TreasureCollectionDiagnostics()
    private struct Lease {
        var generation: UInt64 = 0
        var provider: (any TextLLMProvider)?
    }
    private let lease = OSAllocatedUnfairLock(initialState: Lease())
    public init() {}
    public func replace(_ next: (any TextLLMProvider)?) {
        lease.withLock {
            $0.generation &+= 1
            $0.provider = next
        }
        diagnostics.begin(nil, phase: next == nil ? .unavailable : .idle)
    }

    /// A failed secondary factory cannot tear down ordinary maintenance.
    public func configure(_ make: () throws -> (any TextLLMProvider)?) {
        do { replace(try make()) }
        catch { replace(nil) }
    }
    public var ready: Bool { lease.withLock { $0.provider != nil } }

    public func capabilities(clock: any MMCore.Clock, timeout: Duration) -> TreasureCapabilities {
        .init(strategyVersion: "listening-v2", clock: clock, collectionGeneration: { [lease] in
            lease.withLock { $0.generation }
        }, trigger: { [self] signal in
            guard ready else {
                diagnostics.update(signal.batchID, .unavailable)
                return .unavailable
            }
            return signal.isFeatureEnabled && !signal.fragments.isEmpty ? .inspect : .skip
        }, extract: { [self] input in
            guard let current = lease.withLock({ $0.provider }), input.maySend else { return [] }
            return await TreasureTextExtractor(provider: current, timeout: timeout, diagnostics: diagnostics).extract(input)
        }, assess: { TreasurePolicyHost.conservativeAssess($0) }, select: { _ in .fresh })
    }
}
