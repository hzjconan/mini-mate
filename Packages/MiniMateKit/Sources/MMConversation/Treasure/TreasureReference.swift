import Foundation
import MMCore

/// Temporary identifiers and cue fingerprints. Playback always requires fresh authorization.
struct TreasureReference: Sendable {
    let keys: [TreasureCandidateKey]
    let library: Int64
    let epoch: UInt64
    private let cueHashes: [String]?

    init(items: [TreasureItemSnapshot], library: Int64, epoch: UInt64) {
        keys = items.map { .init(id: $0.id, revision: $0.revision) }
        self.library = library
        self.epoch = epoch
        cueHashes = Self.cues(items)?.map(TreasureStructureKey.contentHash)
    }

    func resolve(in permitted: [TreasureItemSnapshot]) -> [TreasureItemSnapshot]? {
        let items = keys.compactMap { key in
            permitted.first { $0.id == key.id && $0.revision == key.revision }
        }
        guard (1...2).contains(keys.count), items.count == keys.count else { return nil }
        // Indexing can finish after the question without changing the work revision.
        if items.count == 2 {
            guard let cueHashes, Self.cues(items)?.map(TreasureStructureKey.contentHash) == cueHashes else { return nil }
        }
        return items
    }

    static func confirmation(_ item: TreasureItemSnapshot) -> String {
        let kind = item.kind == .story ? "故事" : "笑话"
        if let subject = item.lookupSubject {
            return "记得呀，是那个关于\(subject)的\(kind)，对吧？"
        }
        return "记得呀，我收藏着这个\(kind)。"
    }

    /// Recompute exactly the two spoken cues from the same immutable revisions.
    /// Never select from unspoken body text, or from only the surviving member of a pair.
    static func cues(_ pair: [TreasureItemSnapshot]) -> [String]? {
        guard pair.count == 2 else { return nil }
        if pair[0].kind != pair[1].kind {
            return pair.map { $0.kind == .story ? "故事" : "笑话" }
        }
        let subjects = pair.compactMap(\.lookupSubject)
        if subjects.count == 2, subjects[0] != subjects[1] { return subjects }
        let openings = pair.compactMap { item -> String? in
            // Format only the authorized title. No local topic classification or
            // stripping of supposed introductions. Never read a whole short work.
            let trim = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
            let title = item.title.trimmingCharacters(in: trim)
            let body = item.body.trimmingCharacters(in: trim)
            let opening = title.prefix(while: { !"。！？!?；;：:\n".contains($0) })
            let limit = min(24, opening.count)
            let length = limit >= body.count && title.hasPrefix(body) ? body.count * 2 / 3 : limit
            let cue = String(opening.prefix(length)).trimmingCharacters(in: trim)
            guard cue.count >= 2, !cue.contains(where: { "<>@".contains($0) }) else { return nil }
            return cue
        }
        guard openings.count == 2, openings[0] != openings[1] else { return nil }
        return openings
    }

    static func selected(_ choice: TreasureLookup.FollowUp, from items: [TreasureItemSnapshot],
                         text: String) -> TreasureItemSnapshot? {
        if items.count == 1 { return choice == .replay ? items.first : nil }
        guard let cues = cues(items) else { return nil }
        switch choice {
        case .first: return items[0]
        case .second: return items[1]
        case .replay: return nil
        case .kind(let kind):
            guard items[0].kind != items[1].kind else { return nil }
            return items.first { $0.kind == kind }
        case .quote(let quote):
            guard (2...24).contains(quote.count), text.contains(quote) else { return nil }
            let matches = cues.indices.filter { cues[$0].contains(quote) }
            guard matches.count == 1, let index = matches.first else { return nil }
            return items[index]
        }
    }
}
