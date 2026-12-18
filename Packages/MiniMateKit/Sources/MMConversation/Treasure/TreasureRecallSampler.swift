import Foundation
import MMCore

#if DEBUG
import os

/// 仅在当前引擎内用轮次区分迟到事件。页面只接收阶段、类别和计数。
public final class TreasureRecallReport: Sendable {
    public let mode: TreasureRecallTrial
    /// 只复制上次非空会话的脱敏字符串，不持有旧引擎或转写。
    public let previousLines: [String]

    public init(mode: TreasureRecallTrial, previous: TreasureRecallReport? = nil) {
        self.mode = mode
        let latest = previous?.signalLines ?? []
        previousLines = latest.isEmpty ? (previous?.previousLines ?? []) : latest
    }

    enum Stage: String {
        case reference = "已找到作品，等待下一轮选择"
        case quiz = "库存挑战"
        case lookingUp = "收到点名找回标记"
        case lookupReply = "点名查询已答复，未复述"
        case lookupFailed = "点名查询不可用或条件无效"
        case late = "点播信号迟到"
        case evaluating = "进入抽样，未取得结果"
        case timedOut = "抽样超时"
        case unavailable = "库存读取失败"
        case forced = "强制换新"
        case previous = "上次同类已复述，强制换新"
        case missing = "没有同类候选"
        case restricted = "权限或来源不符"
        case outdated = "策略版本不符"
        case recent = "近期已播"
        case cooling = "未满冷却时间"
        case fresh = "抽中新作"
        case rejected = "候选未通过复核"
        case selected = "选中库存，未登记首音"
        case started = "复述已开始"
        case completed = "复述完成"
        case other = "重听或控制指令"
    }

    struct Row {
        let turn: UUID
        var final = false
        var parsedTag = false
        var tool = false
        var stage: Stage?
        var kind: TreasureKind?
        var allowed: Int?

        var description: String {
            let signal = parsedTag || tool
            let input = final ? (signal ? "信号未进入抽样" : "未收到点播信号")
                              : (signal ? "缺有效终稿" : "无有效终稿或信号")
            return [kind?.displayName, allowed.map { "可用 \($0)" }, stage?.rawValue ?? input]
                .compactMap { $0 }.joined(separator: " · ")
        }

        var signalDescription: String {
            let tag = parsedTag ? "标记已收到" : "未收到标记"
            let source = tool ? tag + " · 工具已收到" : tag
            return source + " · " + description
        }
    }

    private let rows = OSAllocatedUnfairLock(initialState: [Row]())
    public var lines: [String] { rows.withLock { $0.map(\.description) } }
    public var signalLines: [String] { rows.withLock { $0.map(\.signalDescription) } }
    public func result(for turn: UUID) -> String? {
        rows.withLock { $0.first { $0.turn == turn }?.signalDescription }
    }

    func begin(_ turn: UUID) {
        rows.withLock {
            $0.insert(Row(turn: turn), at: 0)
            if $0.count > 3 { $0.removeLast() }
        }
    }

    func update(_ turn: UUID, _ change: @Sendable (inout Row) -> Void) {
        rows.withLock { rows in
            guard let index = rows.firstIndex(where: { $0.turn == turn }) else { return }
            change(&rows[index])
        }
    }

    func decision(_ result: TreasureHostRecallResult?, request: TreasureRecallRequest,
                  snapshot: TreasureSnapshot, strategyVersion: String, readFailed: Bool, turn: UUID) {
        guard case .ordinary(let kind, let forceFresh) = request else { return }
        update(turn) { row in
            row.kind = kind
            guard let result else { row.stage = .timedOut; return }
            if readFailed { row.stage = .unavailable; return }
            if !forceFresh { row.allowed = result.allowedKeys.count }
            switch result.decision {
            case .replay: row.stage = .selected
            case .fresh where !result.rejectedUnauthorizedProposal:
                if !forceFresh && result.allowedKeys.isEmpty {
                    row.stage = Self.emptyPoolReason(kind: kind, snapshot: snapshot, version: strategyVersion)
                } else if TreasureRecentHistory.wasLastDeliveryStoredSource(in: snapshot.deliveries, kind: kind) {
                    row.stage = .previous
                } else {
                    row.stage = forceFresh ? .forced : .fresh
                }
            default: row.stage = .rejected
            }
        }
    }

    // 仅在宿主返回空集合后解释过滤结果，不改变候选或播出权。
    private static func emptyPoolReason(kind: TreasureKind, snapshot: TreasureSnapshot, version: String) -> Stage {
        let sameKind = snapshot.items.filter { $0.kind == kind }
        guard !sameKind.isEmpty else { return .missing }
        let permitted = sameKind.filter { $0.recallPolicy == .automatic && $0.hasValidSourceEvidence }
        guard !permitted.isEmpty else { return .restricted }
        let current = permitted.filter { $0.isEligibleForAutomaticRecall(currentStrategyVersion: version) }
        guard !current.isEmpty else { return .outdated }
        let recent = TreasureRecentHistory.excludedSourceIDs(in: snapshot.deliveries, kind: kind)
        return current.allSatisfy { recent.contains($0.id) } ? .recent : .cooling
    }
}

/// 只装配到个人版的播放依赖。提取、写库和播放计时始终使用原时钟。
public enum TreasureRecallTrial: Sendable, Hashable {
    case normal, skipCooldown, preferReplay

    public func makeCapabilities(
        strategyVersion: String, clock: any MMCore.Clock,
        nextBucketSample: @escaping @Sendable () -> Int = { Int.random(in: 0...99) },
        nextSelectionSample: @escaping @Sendable () -> Int = { Int.random(in: 0..<2520) }
    ) -> TreasureCapabilities {
        let selectionClock: any MMCore.Clock = self == .normal ? clock : CooldownClock(base: clock)
        return .dailyRecall(strategyVersion: strategyVersion, clock: selectionClock,
                            nextBucketSample: { self == .preferReplay ? 80 : nextBucketSample() },
                            nextSelectionSample: nextSelectionSample)
    }

    private struct CooldownClock: MMCore.Clock {
        let base: any MMCore.Clock
        var now: Date { base.now.addingTimeInterval(TreasurePolicyHost.automaticRecallCooldownSeconds) }
        func sleep(for duration: Duration) async throws {
            try await base.sleep(for: duration)
        }
    }
}
#endif

/// C2 普通点播。宿主提供已过滤的快照，并在表达和播出前重新核验提议。
enum TreasureRecallSampler {
    static func select(_ input: TreasureSelectInput, recallBias: Int = 0) -> TreasureSelectionProposal {
        guard case .ordinary(let kind, let forceFresh) = input.request else { return .noMatch }
        guard !forceFresh, (0...99).contains(input.bucketSample), input.selectionSample >= 0 else {
            return .fresh
        }
        // 宿主按首音时间倒序投影最近两次交付，打断也占一格。
        if let latest = input.recentDeliveries.first(where: { $0.kind == kind }), latest.source != .fresh {
            return .fresh
        }
        let bias = min(10, max(-10, recallBias))
        guard input.bucketSample >= 80 - bias else { return .fresh }
        let adapting = input.bucketSample >= 95
        let allowed = Set(input.allowedKeys)
        let pool = input.allowedCandidates.filter {
            $0.kind == kind && $0.recallPolicy == .automatic && allowed.contains($0.key)
                && (!adapting || $0.allowAdaptation)
        }.sorted { lhs, rhs in
            let left = max(lhs.createdAt, lhs.lastUsedAt ?? lhs.createdAt)
            let right = max(rhs.createdAt, rhs.lastUsedAt ?? rhs.createdAt)
            if left != right { return left < right }
            return lhs.key.id.uuidString < rhs.key.id.uuidString
        }.prefix(5)
        guard !pool.isEmpty else { return .fresh }

        // 总票数为 1…10，独立样本可均匀取自 0..<2520，避免取余偏差。
        let tickets = pool.flatMap { candidate in
            candidate.isUserLiked ? [candidate.key, candidate.key] : [candidate.key]
        }
        let key = tickets[input.selectionSample % tickets.count]
        return adapting ? .adaptation(key) : .replay(key)
    }
}

extension TreasureCapabilities {
    public static func dailyRecall(
        strategyVersion: String, clock: any MMCore.Clock,
        nextBucketSample: @escaping @Sendable () -> Int = { Int.random(in: 0...99) },
        nextSelectionSample: @escaping @Sendable () -> Int = { Int.random(in: 0..<2520) }
    ) -> TreasureCapabilities {
        TreasureCapabilities(strategyVersion: strategyVersion, clock: clock,
            nextBucketSample: nextBucketSample, nextSelectionSample: nextSelectionSample,
            trigger: { _ in .skip }, extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { TreasureRecallSampler.select($0) })
    }
}
