import Foundation
import Testing
@testable import MMMemory

struct MemoryArchiveCodecTests {
    private let now = Date(timeIntervalSince1970: 1_765_355_400) // 2025-12-10T08:30:00Z

    private func validArchive() -> MemoryArchive {
        MemoryArchive(
            exportedAt: now,
            facts: [
                ArchivedFact(
                    category: "relationship",
                    key: "pet.cat.name",
                    content: "用户养了一只叫团子的猫",
                    createdAt: now.addingTimeInterval(-86_400 * 10),
                    lastConfirmedAt: now.addingTimeInterval(-86_400)
                ),
            ],
            summaries: [
                ArchivedSummary(
                    text: "用户聊到最近在准备考试",
                    createdAt: now.addingTimeInterval(-3_600)
                ),
            ]
        )
    }

    @Test func encodeIsDeterministicSortedISO8601AndExcludesPrivateFields() throws {
        let archive = validArchive()
        let data1 = try MemoryArchiveCodec.encode(archive)
        let data2 = try MemoryArchiveCodec.encode(archive)
        #expect(data1 == data2)

        let json = try #require(String(data: data1, encoding: .utf8))
        #expect(json.contains("\"format\" : \"minimate.memory\""))
        #expect(json.contains("\"schemaVersion\" : 1"))
        #expect(json.contains("2025-12-10T08:30:00Z"))

        // Privacy fields must never appear as JSON keys
        for forbidden in ["\"vendor\"", "\"sourceSessionID\"", "\"id\"", "\"userText\"", "\"assistantText\"", "\"isObsolete\"", "\"firstTurn\"", "\"lastTurn\""] {
            #expect(!json.contains(forbidden))
        }
    }

    @Test func av1RejectsPayloadsOverMaxBytesBeforeParsing() {
        let oversized = Data(repeating: 0x20, count: MemoryArchiveCodec.maxBytes + 1)
        #expect(throws: MemoryArchiveError.tooLarge) {
            _ = try MemoryArchiveCodec.decode(oversized, now: now)
        }
    }

    @Test func av2RejectsMalformedUnsupportedFormatAndUnsupportedVersionIncludingChangedBody() {
        #expect(throws: MemoryArchiveError.malformed) {
            _ = try MemoryArchiveCodec.decode(Data(), now: now)
        }
        #expect(throws: MemoryArchiveError.malformed) {
            _ = try MemoryArchiveCodec.decode(Data("not json".utf8), now: now)
        }
        #expect(throws: MemoryArchiveError.malformed) {
            _ = try MemoryArchiveCodec.decode(Data("{\"hello\":\"world\"}".utf8), now: now)
        }

        let badFormat = Data("""
        {"format":"other.app","schemaVersion":1,"exportedAt":"2025-12-10T08:30:00Z","facts":[],"summaries":[]}
        """.utf8)
        #expect(throws: MemoryArchiveError.unsupportedFormat) {
            _ = try MemoryArchiveCodec.decode(badFormat, now: now)
        }

        let versionZero = Data("""
        {"format":"minimate.memory","schemaVersion":0,"exportedAt":"2025-12-10T08:30:00Z","facts":[],"summaries":[]}
        """.utf8)
        #expect(throws: MemoryArchiveError.unsupportedVersion(0)) {
            _ = try MemoryArchiveCodec.decode(versionZero, now: now)
        }

        // Future v2 with incompatible body shape must still report unsupportedVersion(2), not malformed
        let futureV2 = Data("""
        {"format":"minimate.memory","schemaVersion":2,"futureField":{"nested":true}}
        """.utf8)
        #expect(throws: MemoryArchiveError.unsupportedVersion(2)) {
            _ = try MemoryArchiveCodec.decode(futureV2, now: now)
        }
    }

    @Test func av3AndAv4ValidateFactsAndDuplicateKeys() throws {
        func makeData(facts: [ArchivedFact]) throws -> Data {
            try MemoryArchiveCodec.encode(MemoryArchive(exportedAt: now, facts: facts, summaries: []))
        }

        let t0 = now.addingTimeInterval(-3_600)
        // Empty key
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "   ", content: "ok", createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
        // Newline / control char in key
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "bad\nkey", content: "ok", createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "bad\u{0007}key", content: "ok", createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
        // Empty content or > 500 chars
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "k", content: " \n ", createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "k", content: String(repeating: "a", count: 501), createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
        // createdAt > lastConfirmedAt
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "k", content: "ok", createdAt: now, lastConfirmedAt: t0),
            ]), now: now)
        }
        // Date before 2020-01-01
        let pre2020 = MemoryArchiveCodec.earliestAllowedDate.addingTimeInterval(-1)
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "k", content: "ok", createdAt: pre2020, lastConfirmedAt: t0),
            ]), now: now)
        }
        // Date > now + 1 day
        let tooFuture = now.addingTimeInterval(86_401)
        #expect(throws: MemoryArchiveError.invalidFact(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "profile", key: "k", content: "ok", createdAt: t0, lastConfirmedAt: tooFuture),
            ]), now: now)
        }
        // AV-4 duplicate key after normalization
        #expect(throws: MemoryArchiveError.duplicateFactKey("pet.cat")) {
            _ = try MemoryArchiveCodec.decode(try makeData(facts: [
                ArchivedFact(category: "relationship", key: " PET.CAT ", content: "A", createdAt: t0, lastConfirmedAt: t0),
                ArchivedFact(category: "relationship", key: "pet.cat", content: "B", createdAt: t0, lastConfirmedAt: t0),
            ]), now: now)
        }
    }

    @Test func av5ValidatesSummaries() throws {
        func makeData(summaries: [ArchivedSummary]) throws -> Data {
            try MemoryArchiveCodec.encode(MemoryArchive(exportedAt: now, facts: [], summaries: summaries))
        }

        // Empty summary
        #expect(throws: MemoryArchiveError.invalidSummary(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(summaries: [
                ArchivedSummary(text: "  \n ", createdAt: now),
            ]), now: now)
        }
        // > 200 chars
        #expect(throws: MemoryArchiveError.invalidSummary(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(summaries: [
                ArchivedSummary(text: String(repeating: "字", count: 201), createdAt: now),
            ]), now: now)
        }
        // Date out of bounds
        #expect(throws: MemoryArchiveError.invalidSummary(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(summaries: [
                ArchivedSummary(text: "合法摘要", createdAt: now.addingTimeInterval(86_401)),
            ]), now: now)
        }
        #expect(throws: MemoryArchiveError.invalidSummary(index: 0)) {
            _ = try MemoryArchiveCodec.decode(try makeData(summaries: [
                ArchivedSummary(text: "合法摘要", createdAt: MemoryArchiveCodec.earliestAllowedDate.addingTimeInterval(-1)),
            ]), now: now)
        }
    }

    @Test func av6RejectsTooManyFactsOrSummaries() throws {
        let tooManySummaries = (0..<21).map {
            ArchivedSummary(text: "摘要\($0)", createdAt: now.addingTimeInterval(Double(-$0 * 60)))
        }
        let summaryData = try MemoryArchiveCodec.encode(MemoryArchive(exportedAt: now, facts: [], summaries: tooManySummaries))
        #expect(throws: MemoryArchiveError.tooManyItems) {
            _ = try MemoryArchiveCodec.decode(summaryData, now: now)
        }

        let tooManyFacts = (0..<2001).map {
            ArchivedFact(category: "other", key: "k\($0)", content: "v", createdAt: now, lastConfirmedAt: now)
        }
        let factData = try MemoryArchiveCodec.encode(MemoryArchive(exportedAt: now, facts: tooManyFacts, summaries: []))
        #expect(throws: MemoryArchiveError.tooManyItems) {
            _ = try MemoryArchiveCodec.decode(factData, now: now)
        }
    }

    @Test func av7IgnoresUnknownFieldsAndNormalizesValues() throws {
        let json = Data("""
        {
          "format": "minimate.memory",
          "schemaVersion": 1,
          "exportedAt": "2025-12-10T08:30:00Z",
          "extraTopLevel": "ignored",
          "facts": [
            {
              "category": " Alien ",
              "key": "  FOOD.COFFEE  ",
              "content": "  喜欢\\n拿铁\\r\\n少糖  ",
              "createdAt": "2025-12-01T08:00:00Z",
              "lastConfirmedAt": "2025-12-09T08:00:00Z",
              "extraFactField": 42
            }
          ],
          "summaries": [
            {
              "text": "  最近在准备考试  ",
              "createdAt": "2025-12-09T20:00:00Z",
              "extraSummaryField": true
            }
          ]
        }
        """.utf8)

        let decoded = try MemoryArchiveCodec.decode(json, now: now)
        #expect(decoded.facts.count == 1)
        #expect(decoded.facts[0].category == "other")
        #expect(decoded.facts[0].key == "food.coffee")
        #expect(decoded.facts[0].content == "喜欢 拿铁 少糖")
        #expect(decoded.summaries.count == 1)
        #expect(decoded.summaries[0].text == "最近在准备考试")
    }
}
