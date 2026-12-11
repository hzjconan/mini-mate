import Foundation
import MMCore
import Testing
@testable import MMMemory

@MainActor
struct MemoryPortabilityTests {
    enum InjectedError: Error, Equatable { case saveFailed }

    private let base = Date(timeIntervalSince1970: 1_765_355_400) // 2025-12-10T08:30:00Z

    private func makeTurn(
        offset: TimeInterval,
        userText: String = "你好",
        userEmotion: String? = "happy",
        assistantText: String = "你好呀"
    ) -> RecordedTurn {
        RecordedTurn(
            id: UUID(),
            startedAt: base.addingTimeInterval(offset),
            endedAt: base.addingTimeInterval(offset + 2),
            userText: userText,
            userEmotion: userEmotion,
            assistantText: assistantText,
            assistantEmotions: ["happy"],
            wasInterrupted: false,
            answerLatencyMs: 100
        )
    }

    @Test func retentionPreservesContextBuilderMoodTrendFactsAndIsIdempotent() throws {
        // Construct 5 ended sessions with final summaries to simulate pre-upgrade uncleaned storage.
        let legacyStore = try MemoryStore(inMemory: true)
        for idx in 1...5 {
            let sid = UUID()
            let start = base.addingTimeInterval(Double(idx * 100))
            let end = start.addingTimeInterval(50)
            try legacyStore.start(sid, at: start, vendor: "fixture", mode: "online")
            if idx >= 3 {
                try legacyStore.append(makeTurn(offset: Double(idx * 100) + 1, userEmotion: "sad"), to: sid)
            }
            try legacyStore.end(sid, at: end)
            try legacyStore.insert(StoredSummary(id: UUID(), kind: "final", text: "最终摘要\(idx)", firstTurn: 1, lastTurn: 1, createdAt: end), into: sid)
        }
        try legacyStore.insert(StoredFact(
            id: UUID(),
            category: "relationship",
            key: "pet.cat",
            content: "猫叫团子",
            sourceSessionID: UUID(),
            createdAt: base,
            lastConfirmedAt: base,
            isObsolete: false
        ))

        let builder = SessionContextBuilder()
        let beforeContext = try builder.build(
            personaInstructions: "你是小瓜",
            facts: legacyStore.memoryFacts(),
            summaries: legacyStore.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: legacyStore.moodSessions())
        )
        let beforeMood = MoodTrend.calculate(sessions: try legacyStore.moodSessions())
        let beforeFacts = try legacyStore.memoryFacts()

        let firstPlan = try legacyStore.applyRetention()
        #expect(!firstPlan.isEmpty)

        let afterContext = try builder.build(
            personaInstructions: "你是小瓜",
            facts: legacyStore.memoryFacts(),
            summaries: legacyStore.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: legacyStore.moodSessions())
        )
        let afterMood = MoodTrend.calculate(sessions: try legacyStore.moodSessions())
        let afterFacts = try legacyStore.memoryFacts()

        #expect(beforeContext == afterContext)
        #expect(beforeMood == afterMood)
        #expect(beforeFacts == afterFacts)
        #expect(try legacyStore.memorySummaries().filter { $0.kind == "final" }.count == 2)

        // Second applyRetention() is idempotent
        let secondPlan = try legacyStore.applyRetention()
        #expect(secondPlan.isEmpty)
    }

    @Test func exportEx1ToEx4FiltersSortsAndHandlesEmptyStore() throws {
        let emptyStore = try MemoryStore(inMemory: true)
        let emptyArchive = try emptyStore.exportArchive(now: base)
        #expect(emptyArchive.facts.isEmpty)
        #expect(emptyArchive.summaries.isEmpty)

        let store = try MemoryStore(inMemory: true)
        let s1 = UUID(), s2 = UUID()
        try store.start(s1, at: base.addingTimeInterval(-200), vendor: "secret-vendor", mode: "online")
        try store.append(makeTurn(offset: -199, userText: "私密对话原文"), to: s1)
        try store.end(s1, at: base.addingTimeInterval(-150))

        try store.start(s2, at: base.addingTimeInterval(-100), vendor: "secret-vendor", mode: "online")
        try store.end(s2, at: base.addingTimeInterval(-50))

        // Summaries: rolling, unknown, two finals
        try store.insert(StoredSummary(id: UUID(), kind: "rolling", text: "不该导出的阶段摘要", firstTurn: 1, lastTurn: 1, createdAt: base.addingTimeInterval(-160)), into: s1)
        try store.insert(StoredSummary(id: UUID(), kind: "experimental", text: "不该导出的未知摘要", firstTurn: 1, lastTurn: 1, createdAt: base.addingTimeInterval(-155)), into: s1)
        try store.insert(StoredSummary(id: UUID(), kind: "final", text: "较旧摘要", firstTurn: 1, lastTurn: 1, createdAt: base.addingTimeInterval(-150)), into: s1)
        try store.insert(StoredSummary(id: UUID(), kind: "final", text: "较新摘要", firstTurn: 1, lastTurn: 1, createdAt: base.addingTimeInterval(-50)), into: s2)

        // Facts: active in mixed categories, obsolete, empty content
        try store.insert(StoredFact(id: UUID(), category: "other", key: "z.note", content: "其他", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: false))
        try store.insert(StoredFact(id: UUID(), category: "profile", key: "b.city", content: "上海", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: false))
        try store.insert(StoredFact(id: UUID(), category: "profile", key: "a.name", content: "小明", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: false))
        try store.insert(StoredFact(id: UUID(), category: "relationship", key: "pet", content: "猫叫团子", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: false))
        try store.insert(StoredFact(id: UUID(), category: "profile", key: "old.city", content: "过时城市", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: true))
        try store.insert(StoredFact(id: UUID(), category: "event", key: "blank", content: "   \n ", sourceSessionID: s1, createdAt: base, lastConfirmedAt: base, isObsolete: false))

        let archive = try store.exportArchive(now: base)
        #expect(archive.facts.map(\.key) == ["a.name", "b.city", "pet", "z.note"])
        #expect(archive.facts.map(\.category) == ["profile", "profile", "relationship", "other"])
        #expect(archive.summaries.map(\.text) == ["较新摘要", "较旧摘要"])

        let encoded = try MemoryArchiveCodec.encode(archive)
        let json = try #require(String(data: encoded, encoding: .utf8))
        #expect(!json.contains("私密对话原文"))
        #expect(!json.contains("secret-vendor"))
        #expect(!json.contains("过时城市"))
        #expect(!json.contains("不该导出"))
    }

    @Test func importRoundTripAndDoubleImportIdempotenceIncludingSubsecondLocalSummary() throws {
        let source = try MemoryStore(inMemory: true)
        let sid = UUID()
        // Intentionally use sub-second timestamp to verify 1A whole-second alignment on re-import!
        let subsecondDate = Date(timeIntervalSince1970: 1_765_355_000.731)
        try source.start(sid, at: subsecondDate.addingTimeInterval(-10), vendor: "fixture", mode: "online")
        try source.append(makeTurn(offset: -500), to: sid)
        try source.end(sid, at: subsecondDate)
        _ = try source.commitMemory(
            sessionID: sid,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(
                summary: "今天聊了宠物和咖啡",
                facts: [
                    ExtractedFact(category: "relationship", key: "pet.cat", content: "猫叫团子"),
                    ExtractedFact(category: "preference", key: "drink.coffee", content: "喜欢拿铁"),
                ],
                obsolete: []
            ),
            at: subsecondDate
        )

        let exported = try source.exportArchive(now: base)
        let data = try MemoryArchiveCodec.encode(exported)
        let decoded = try MemoryArchiveCodec.decode(data, now: base)

        // 1A: Re-importing directly into the SAME source store with sub-second createdAt must be strictly idempotent!
        let countsBeforeReimport = try source.tableCounts()
        let sameStoreResult = try source.importArchive(decoded, at: base)
        #expect(sameStoreResult == MemoryImportResult(
            factsInserted: 0,
            factsUpdated: 0,
            factsSkipped: 2,
            summariesInserted: 0,
            summariesSkipped: 1,
            summariesNotRetained: 0
        ))
        #expect(try source.tableCounts() == countsBeforeReimport)

        // Round-trip into an empty store
        let target = try MemoryStore(inMemory: true)
        let firstImport = try target.importArchive(decoded, at: base)
        #expect(firstImport == MemoryImportResult(
            factsInserted: 2,
            factsUpdated: 0,
            factsSkipped: 0,
            summariesInserted: 1,
            summariesSkipped: 0,
            summariesNotRetained: 0
        ))
        let targetFacts = try target.memoryFacts()
        #expect(targetFacts.count == 2)
        // New UUIDs generated (distinct from source)
        #expect(Set(targetFacts.map(\.id)).isDisjoint(with: Set(try source.memoryFacts().map(\.id))))
        // Both imported facts share one batch sourceSessionID
        #expect(Set(targetFacts.map(\.sourceSessionID)).count == 1)

        let targetSummaries = try target.memorySummaries()
        #expect(targetSummaries.count == 1)
        #expect(targetSummaries[0].text == "今天聊了宠物和咖啡")
        #expect(targetSummaries[0].kind == "final")
        #expect(targetSummaries[0].firstTurn == 0)
        #expect(targetSummaries[0].lastTurn == 0)

        // Imported placeholder session is excluded from moodSessions and pendingMemorySessionIDs
        #expect(try target.moodSessions().isEmpty)
        #expect(try target.pendingMemorySessionIDs().isEmpty)

        // Second import of same file into target -> idempotent
        let countsAfterFirst = try target.tableCounts()
        let secondImport = try target.importArchive(decoded, at: base)
        #expect(secondImport == MemoryImportResult(
            factsInserted: 0,
            factsUpdated: 0,
            factsSkipped: 2,
            summariesInserted: 0,
            summariesSkipped: 1,
            summariesNotRetained: 0
        ))
        #expect(try target.tableCounts() == countsAfterFirst)
    }

    @Test func importMergeMatrixIm1ToIm7AndRollbackIm8() throws {
        let store = try MemoryStore(inMemory: true)
        let tOld = base.addingTimeInterval(-7_200)
        let tMid = base.addingTimeInterval(-3_600)
        let tNew = base.addingTimeInterval(-600)

        // Seed 2 recent local final summaries so an older imported summary gets evicted by IM-7
        let localS1 = UUID(), localS2 = UUID()
        try store.start(localS1, at: tMid.addingTimeInterval(-10), vendor: "fixture", mode: "online")
        try store.append(makeTurn(offset: -3_605, userEmotion: "calm"), to: localS1)
        try store.end(localS1, at: tMid)
        _ = try store.commitMemory(
            sessionID: localS1,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "本地摘要1", facts: [], obsolete: []),
            at: tMid
        )

        try store.start(localS2, at: tNew.addingTimeInterval(-10), vendor: "fixture", mode: "online")
        try store.append(makeTurn(offset: -605, userEmotion: "happy"), to: localS2)
        try store.end(localS2, at: tNew)
        _ = try store.commitMemory(
            sessionID: localS2,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "本地摘要2", facts: [], obsolete: []),
            at: tNew
        )

        // Seed existing facts for IM-2 (same content), IM-3 (diff content, import newer), IM-4 (diff content, import older/equal)
        let fSameNewer = StoredFact(id: UUID(), category: "profile", key: "city", content: "上海", sourceSessionID: localS1, createdAt: tOld, lastConfirmedAt: tOld, isObsolete: false)
        let fSameOlder = StoredFact(id: UUID(), category: "profile", key: "job", content: "工程师", sourceSessionID: localS1, createdAt: tOld, lastConfirmedAt: tNew, isObsolete: false)
        let fDiffImportWins = StoredFact(id: UUID(), category: "preference", key: "tea", content: "绿茶", sourceSessionID: localS1, createdAt: tOld, lastConfirmedAt: tOld, isObsolete: false)
        let fDiffLocalWins = StoredFact(id: UUID(), category: "preference", key: "fruit", content: "苹果", sourceSessionID: localS1, createdAt: tOld, lastConfirmedAt: tMid, isObsolete: false)
        for f in [fSameNewer, fSameOlder, fDiffImportWins, fDiffLocalWins] {
            try store.insert(f)
        }

        let archive = MemoryArchive(
            exportedAt: base,
            facts: [
                // IM-1: new key
                ArchivedFact(category: "relationship", key: "pet.cat", content: "团子", createdAt: tMid, lastConfirmedAt: tMid),
                // IM-2 updated: same content, newer lastConfirmedAt
                ArchivedFact(category: "profile", key: "city", content: "上海", createdAt: tOld, lastConfirmedAt: tNew),
                // IM-2 skipped: same content, older lastConfirmedAt
                ArchivedFact(category: "profile", key: "job", content: "工程师", createdAt: tOld, lastConfirmedAt: tMid),
                // IM-3 updated: diff content, strictly newer lastConfirmedAt
                ArchivedFact(category: "preference", key: "tea", content: "乌龙茶", createdAt: tMid, lastConfirmedAt: tNew),
                // IM-4 skipped: diff content, equal lastConfirmedAt (local wins)
                ArchivedFact(category: "preference", key: "fruit", content: "香蕉", createdAt: tOld, lastConfirmedAt: tMid),
            ],
            summaries: [
                // IM-5 skipped: matches localS2
                ArchivedSummary(text: "本地摘要2", createdAt: tNew),
                // IM-6 + IM-7 notRetained: older than both localS1 (tMid) and localS2 (tNew)
                ArchivedSummary(text: "更早的导入摘要", createdAt: tOld),
            ]
        )

        // IM-8: beforeSave failure rolls back all 4 tables & snapshots completely
        let countsBefore = try store.tableCounts()
        let factsBefore = try store.memoryFacts()
        let summariesBefore = try store.memorySummaries()
        store.beforeSave = { throw InjectedError.saveFailed }
        #expect(throws: InjectedError.saveFailed) {
            _ = try store.importArchive(archive, at: base)
        }
        #expect(try store.tableCounts() == countsBefore)
        #expect(try store.memoryFacts() == factsBefore)
        #expect(try store.memorySummaries() == summariesBefore)
        store.beforeSave = nil

        // Real import
        let result = try store.importArchive(archive, at: base)
        #expect(result == MemoryImportResult(
            factsInserted: 1,
            factsUpdated: 2,
            factsSkipped: 2,
            summariesInserted: 0,
            summariesSkipped: 1,
            summariesNotRetained: 1
        ))

        let facts = try store.memoryFacts()
        #expect(facts.first { $0.key == "pet.cat" && !$0.isObsolete }?.content == "团子")
        #expect(facts.first { $0.key == "city" && !$0.isObsolete }?.lastConfirmedAt == tNew)
        #expect(facts.first { $0.key == "job" && !$0.isObsolete }?.lastConfirmedAt == tNew)
        #expect(facts.first { $0.key == "tea" && $0.content == "绿茶" }?.isObsolete == true)
        #expect(facts.first { $0.key == "tea" && !$0.isObsolete }?.content == "乌龙茶")
        #expect(facts.first { $0.key == "fruit" && !$0.isObsolete }?.content == "苹果")

        // Evicted imported summary's placeholder session was also cascade-deleted -> still only 2 local sessions
        #expect(try store.tableCounts().sessions == 2)
        #expect(try store.memorySummaries().map(\.text).sorted() == ["本地摘要1", "本地摘要2"])
        #expect(Set(try store.moodSessions().map(\.id)) == Set([localS1, localS2]))
        #expect(try store.pendingMemorySessionIDs().isEmpty)
    }
}
