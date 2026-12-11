import Foundation

public struct FactMerger: Sendable {
    static let allowedCategories: Set<String> = ["profile", "relationship", "preference", "event", "other"]

    static func normalizeExistingKey(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizeValidKey(_ raw: String) -> String? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let hasInvalidScalar = key.unicodeScalars.contains {
            CharacterSet.newlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
        return hasInvalidScalar ? nil : key
    }

    static func normalizeContent(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func normalizeCategory(_ raw: String) -> String {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allowedCategories.contains(normalized) ? normalized : "other"
    }

    public init() {}

    public func merge(existing: [MemoryFactSnapshot], extracted: [ExtractedFact], obsolete: [String],
                      sourceSessionID: UUID, now: Date, makeID: @Sendable () -> UUID = { UUID() }) -> FactMergePlan {
        let obsoleteKeys = Set(obsolete.compactMap(Self.normalizeValidKey))
        var latest: [String: ExtractedFact] = [:]
        for fact in extracted {
            guard let key = Self.normalizeValidKey(fact.key) else { continue }
            let content = Self.normalizeContent(fact.content)
            guard !content.isEmpty else { continue }
            let category = Self.normalizeCategory(fact.category)
            latest[key] = ExtractedFact(category: category, key: key, content: content)
        }
        var result = existing
        func obsoleteVersion(_ fact: MemoryFactSnapshot) -> MemoryFactSnapshot {
            MemoryFactSnapshot(id: fact.id, category: fact.category, key: fact.key, content: fact.content,
                sourceSessionID: fact.sourceSessionID, createdAt: fact.createdAt,
                lastConfirmedAt: fact.lastConfirmedAt, isObsolete: true)
        }
        for index in result.indices where !result[index].isObsolete && obsoleteKeys.contains(Self.normalizeExistingKey(result[index].key)) {
            result[index] = obsoleteVersion(result[index])
        }
        for key in latest.keys.sorted() where !obsoleteKeys.contains(key) {
            let fact = latest[key]!
            let active = result.indices.filter { !result[$0].isObsolete && Self.normalizeExistingKey(result[$0].key) == key }
            if let match = active.first(where: { result[$0].content == fact.content }) {
                let old = result[match]
                result[match] = MemoryFactSnapshot(id: old.id, category: old.category, key: old.key, content: old.content,
                    sourceSessionID: old.sourceSessionID, createdAt: old.createdAt, lastConfirmedAt: now, isObsolete: false)
                for index in active where index != match {
                    result[index] = obsoleteVersion(result[index])
                }
            } else {
                for index in active { result[index] = obsoleteVersion(result[index]) }
                result.append(MemoryFactSnapshot(id: makeID(), category: fact.category, key: key, content: fact.content,
                    sourceSessionID: sourceSessionID, createdAt: now, lastConfirmedAt: now, isObsolete: false))
            }
        }
        return FactMergePlan(facts: result.sorted { $0.id.uuidString < $1.id.uuidString })
    }
}
