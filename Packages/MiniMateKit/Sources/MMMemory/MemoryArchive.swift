import Foundation

public struct MemoryArchive: Sendable, Equatable, Codable {
    public static let format = "minimate.memory"
    public static let currentSchemaVersion = 1

    public let format: String
    public let schemaVersion: Int
    public let exportedAt: Date
    public let facts: [ArchivedFact]
    public let summaries: [ArchivedSummary]

    public init(
        format: String = MemoryArchive.format,
        schemaVersion: Int = MemoryArchive.currentSchemaVersion,
        exportedAt: Date,
        facts: [ArchivedFact],
        summaries: [ArchivedSummary]
    ) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.facts = facts
        self.summaries = summaries
    }
}

public struct ArchivedFact: Sendable, Equatable, Codable {
    public let category: String
    public let key: String
    public let content: String
    public let createdAt: Date
    public let lastConfirmedAt: Date

    public init(
        category: String,
        key: String,
        content: String,
        createdAt: Date,
        lastConfirmedAt: Date
    ) {
        self.category = category
        self.key = key
        self.content = content
        self.createdAt = createdAt
        self.lastConfirmedAt = lastConfirmedAt
    }
}

public struct ArchivedSummary: Sendable, Equatable, Codable {
    public let text: String
    public let createdAt: Date

    public init(text: String, createdAt: Date) {
        self.text = text
        self.createdAt = createdAt
    }
}

public enum MemoryArchiveError: Error, Sendable, Equatable {
    case tooLarge
    case malformed
    case unsupportedFormat
    case unsupportedVersion(Int)
    case tooManyItems
    case invalidFact(index: Int)
    case duplicateFactKey(String)
    case invalidSummary(index: Int)
}

public struct MemoryImportResult: Sendable, Equatable {
    public var factsInserted: Int
    public var factsUpdated: Int
    public var factsSkipped: Int
    public var summariesInserted: Int
    public var summariesSkipped: Int
    public var summariesNotRetained: Int

    public init(
        factsInserted: Int = 0,
        factsUpdated: Int = 0,
        factsSkipped: Int = 0,
        summariesInserted: Int = 0,
        summariesSkipped: Int = 0,
        summariesNotRetained: Int = 0
    ) {
        self.factsInserted = factsInserted
        self.factsUpdated = factsUpdated
        self.factsSkipped = factsSkipped
        self.summariesInserted = summariesInserted
        self.summariesSkipped = summariesSkipped
        self.summariesNotRetained = summariesNotRetained
    }
}

public enum MemoryArchiveCodec {
    public static let maxBytes = 1_048_576
    public static let maxFacts = 2_000
    public static let maxSummaries = 20
    public static let maxFactContentLength = 500
    public static let maxSummaryTextLength = 200
    public static let earliestAllowedDate = Date(timeIntervalSince1970: 1_577_836_800) // 2020-01-01T00:00:00Z

    private struct ArchiveHeader: Decodable {
        let format: String
        let schemaVersion: Int
    }

    public static func encode(_ archive: MemoryArchive) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(archive)
    }

    /// 解析 + 完整校验 + 规范化（key 小写去空白、content 换行转空格、非法类别 → other）。
    public static func decode(_ data: Data, now: Date) throws(MemoryArchiveError) -> MemoryArchive {
        // AV-1
        guard data.count <= maxBytes else {
            throw .tooLarge
        }

        // AV-2: 两阶段解码，先检 format 与 schemaVersion，防止未来版本因 body 变更误报 malformed
        let headerDecoder = JSONDecoder()
        let header: ArchiveHeader
        do {
            header = try headerDecoder.decode(ArchiveHeader.self, from: data)
        } catch {
            throw .malformed
        }

        guard header.format == MemoryArchive.format else {
            throw .unsupportedFormat
        }
        guard (1...MemoryArchive.currentSchemaVersion).contains(header.schemaVersion) else {
            throw .unsupportedVersion(header.schemaVersion)
        }

        let bodyDecoder = JSONDecoder()
        bodyDecoder.dateDecodingStrategy = .iso8601
        let raw: MemoryArchive
        do {
            raw = try bodyDecoder.decode(MemoryArchive.self, from: data)
        } catch {
            throw .malformed
        }

        // AV-6
        guard raw.facts.count <= maxFacts && raw.summaries.count <= maxSummaries else {
            throw .tooManyItems
        }

        let maxAllowedDate = now.addingTimeInterval(86_400)
        func isValidDate(_ date: Date) -> Bool {
            date >= earliestAllowedDate && date <= maxAllowedDate
        }

        // AV-3 & AV-4
        var seenKeys = Set<String>()
        var normalizedFacts: [ArchivedFact] = []
        normalizedFacts.reserveCapacity(raw.facts.count)
        for (index, fact) in raw.facts.enumerated() {
            guard let key = FactMerger.normalizeValidKey(fact.key) else {
                throw .invalidFact(index: index)
            }
            let content = FactMerger.normalizeContent(fact.content)
            guard !content.isEmpty, content.count <= maxFactContentLength else {
                throw .invalidFact(index: index)
            }
            guard isValidDate(fact.createdAt),
                  isValidDate(fact.lastConfirmedAt),
                  fact.createdAt <= fact.lastConfirmedAt
            else {
                throw .invalidFact(index: index)
            }
            guard seenKeys.insert(key).inserted else {
                throw .duplicateFactKey(key)
            }
            let category = FactMerger.normalizeCategory(fact.category)
            normalizedFacts.append(ArchivedFact(
                category: category,
                key: key,
                content: content,
                createdAt: fact.createdAt,
                lastConfirmedAt: fact.lastConfirmedAt
            ))
        }

        // AV-5
        var normalizedSummaries: [ArchivedSummary] = []
        normalizedSummaries.reserveCapacity(raw.summaries.count)
        for (index, summary) in raw.summaries.enumerated() {
            let text = summary.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty,
                  text.count <= maxSummaryTextLength,
                  isValidDate(summary.createdAt)
            else {
                throw .invalidSummary(index: index)
            }
            normalizedSummaries.append(ArchivedSummary(text: text, createdAt: summary.createdAt))
        }

        return MemoryArchive(
            format: raw.format,
            schemaVersion: raw.schemaVersion,
            exportedAt: raw.exportedAt,
            facts: normalizedFacts,
            summaries: normalizedSummaries
        )
    }
}
