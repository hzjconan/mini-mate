import Foundation
import MMCore

/// Only receives the host's already permitted inventory. Listing is not a delivery.
struct TreasureShelf {
    let items: [TreasureItemSnapshot]
    let library: Int64
    let epoch: UInt64

    private func name(_ kind: TreasureKind) -> String {
        kind == .story ? "故事" : kind.displayName
    }

    func list(kind: TreasureKind?) -> TreasurePlaybackDependencies.LookupAnswer {
        let hits = items.filter { kind == nil || $0.kind == kind }
        guard !hits.isEmpty else { return .reply("我还没找到你分享过的这类作品。") }
        let counts = TreasureKind.allCases.compactMap { type -> String? in
            let n = hits.count { $0.kind == type }
            return n == 0 ? nil : "\(n)个\(name(type))"
        }.joined(separator: "、")
        let summary = "我这里收着你分享的\(counts)。"
        // Puzzles contribute counts only. Even a stored title or hint may reveal the answer.
        let candidates = hits.filter { !$0.kind.requiresAnswer }.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
        guard let first = candidates.first else { return .reply(summary) }
        if candidates.count == 1 {
            let cue = TreasureReference.subjectCue(first) ?? TreasureReference.opening(first)
            let detail = cue.map { "有个\(name(first.kind))是「\($0)」。" } ?? ""
            return .reference(summary + detail + "想听的话，就说讲一下。",
                              .init(items: [first], library: library, epoch: epoch))
        }

        let pair = Array(candidates.prefix(2))
        guard let cues = TreasureReference.cues(pair) else {
            return .reply(summary + "可以告诉我主体或收藏时间吗？")
        }
        let intro = candidates.count > 2 ? "最近两个，" : ""
        let question = "\(intro)第一个是「\(cues[0])」，第二个是「\(cues[1])」。你想听哪一个？"
        return .reference(summary + question, .init(items: pair, library: library, epoch: epoch))
    }

    /// A request explicitly scoped to user shares may include explicitOnly works.
    /// Prefer a rested work, then the least recently used one. Never enter the fresh bucket.
    func pick(kind: TreasureKind?, now: Date, history: [TreasureDeliverySnapshot]) -> TreasureItemSnapshot? {
        let candidates = items.filter { !$0.kind.requiresAnswer && (kind == nil || $0.kind == kind) }
        let recent = Set([TreasureKind.story, .joke].flatMap {
            TreasureRecentHistory.excludedSourceIDs(in: history, kind: $0)
        })
        let rested = candidates.filter {
            !recent.contains($0.id) && now.timeIntervalSince(max($0.createdAt, $0.lastUsedAt ?? .distantPast))
                >= TreasurePolicyHost.automaticRecallCooldownSeconds
        }
        return (rested.isEmpty ? candidates : rested).min {
            let a = $0.lastUsedAt ?? .distantPast, b = $1.lastUsedAt ?? .distantPast
            if a != b { return a < b }
            if $0.createdAt != $1.createdAt { return $0.createdAt > $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
}
