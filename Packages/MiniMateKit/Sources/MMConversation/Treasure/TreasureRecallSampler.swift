import Foundation
import MMCore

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
