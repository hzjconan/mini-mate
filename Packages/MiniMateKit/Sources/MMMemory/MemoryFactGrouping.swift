import Foundation

public enum MemoryFactCategory: String, CaseIterable, Sendable, Identifiable {
    case profile
    case relationship
    case preference
    case event
    case other

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .profile:
            "基本信息"
        case .relationship:
            "人与宠物"
        case .preference:
            "喜好"
        case .event:
            "近期事件"
        case .other:
            "其他"
        }
    }

    public init(rawCategory: String) {
        let normalized = rawCategory.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self = Self(rawValue: normalized) ?? .other
    }
}

public struct MemoryFactGroup: Equatable, Sendable, Identifiable {
    public let category: MemoryFactCategory
    public let facts: [MemoryFactSnapshot]
    public var id: MemoryFactCategory { category }

    public init(category: MemoryFactCategory, facts: [MemoryFactSnapshot]) {
        self.category = category
        self.facts = facts
    }
}

public enum MemoryFactGrouping {
    public static func group(_ facts: [MemoryFactSnapshot]) -> [MemoryFactGroup] {
        guard !facts.isEmpty else { return [] }
        var buckets: [MemoryFactCategory: [MemoryFactSnapshot]] = [:]
        for fact in facts {
            let category = MemoryFactCategory(rawCategory: fact.category)
            buckets[category, default: []].append(fact)
        }
        return MemoryFactCategory.allCases.compactMap { category in
            guard let items = buckets[category], !items.isEmpty else { return nil }
            let sorted = items.sorted { lhs, rhs in
                if lhs.isObsolete != rhs.isObsolete {
                    return !lhs.isObsolete
                }
                if lhs.lastConfirmedAt != rhs.lastConfirmedAt {
                    return lhs.lastConfirmedAt > rhs.lastConfirmedAt
                }
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
            return MemoryFactGroup(category: category, facts: sorted)
        }
    }

    public static func sortSummaries(_ summaries: [SummarySnapshot]) -> [SummarySnapshot] {
        summaries.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}
