import Foundation

public struct FactMerger: Sendable {
    public init() {}
    public func merge(existing: [MemoryFactSnapshot], extracted: [ExtractedFact], obsolete: [String],
                      sourceSessionID: UUID, now: Date, makeID: @Sendable () -> UUID = { UUID() }) -> FactMergePlan {
        func normalize(_ key: String) -> String { key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        let obsoleteKeys = Set(obsolete.map(normalize))
        var latest: [String: ExtractedFact] = [:]
        for fact in extracted {
            let key = normalize(fact.key), content = fact.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !content.isEmpty else { continue }
            let category = ["profile", "relationship", "preference", "event", "other"].contains(fact.category) ? fact.category : "other"
            latest[key] = ExtractedFact(category: category, key: key, content: content)
        }
        var result = existing
        func obsoleteVersion(_ fact: MemoryFactSnapshot) -> MemoryFactSnapshot {
            MemoryFactSnapshot(id: fact.id, category: fact.category, key: fact.key, content: fact.content,
                sourceSessionID: fact.sourceSessionID, createdAt: fact.createdAt,
                lastConfirmedAt: fact.lastConfirmedAt, isObsolete: true)
        }
        for index in result.indices where !result[index].isObsolete && obsoleteKeys.contains(normalize(result[index].key)) {
            result[index] = obsoleteVersion(result[index])
        }
        for key in latest.keys.sorted() where !obsoleteKeys.contains(key) {
            let fact = latest[key]!
            let active = result.indices.filter { !result[$0].isObsolete && normalize(result[$0].key) == key }
            if let match = active.first(where: { result[$0].content == fact.content }) {
                let old = result[match]
                result[match] = MemoryFactSnapshot(id: old.id, category: old.category, key: old.key, content: old.content,
                    sourceSessionID: old.sourceSessionID, createdAt: old.createdAt, lastConfirmedAt: now, isObsolete: false)
            } else {
                for index in active { result[index] = obsoleteVersion(result[index]) }
                result.append(MemoryFactSnapshot(id: makeID(), category: fact.category, key: key, content: fact.content,
                    sourceSessionID: sourceSessionID, createdAt: now, lastConfirmedAt: now, isObsolete: false))
            }
        }
        return FactMergePlan(facts: result.sorted { $0.id.uuidString < $1.id.uuidString })
    }
}
