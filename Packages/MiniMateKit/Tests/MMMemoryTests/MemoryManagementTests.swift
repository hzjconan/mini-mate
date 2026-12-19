import Foundation
import MMCore
import Testing
@testable import MMMemory

private func makeFact(
    id: UUID = UUID(),
    category: String,
    key: String,
    content: String,
    sourceSessionID: UUID = UUID(),
    createdAt: Date,
    lastConfirmedAt: Date,
    isObsolete: Bool = false
) -> MemoryFactSnapshot {
    MemoryFactSnapshot(
        id: id,
        category: category,
        key: key,
        content: content,
        sourceSessionID: sourceSessionID,
        createdAt: createdAt,
        lastConfirmedAt: lastConfirmedAt,
        isObsolete: isObsolete
    )
}

private func makeTurn(
    id: UUID = UUID(),
    startedAt: Date,
    userText: String = "你好",
    userEmotion: String? = "happy",
    assistantText: String = "你好呀"
) -> RecordedTurn {
    RecordedTurn(
        id: id,
        startedAt: startedAt,
        endedAt: startedAt.addingTimeInterval(2),
        userText: userText,
        userEmotion: userEmotion,
        assistantText: assistantText,
        assistantEmotions: ["happy"],
        wasInterrupted: false,
        answerLatencyMs: 120
    )
}

struct MemoryFactGroupingTests {
    @Test func categoryOrderTitlesAndDeterministicIntraGroupSorting() {
        #expect(MemoryFactCategory.allCases == [.profile, .relationship, .preference, .event, .other])
        #expect(MemoryFactCategory.profile.displayTitle == "基本信息")
        #expect(MemoryFactCategory.relationship.displayTitle == "人与宠物")
        #expect(MemoryFactCategory.preference.displayTitle == "喜好")
        #expect(MemoryFactCategory.event.displayTitle == "近期事件")
        #expect(MemoryFactCategory.other.displayTitle == "其他")

        let t1 = Date(timeIntervalSince1970: 1_000)
        let t2 = Date(timeIntervalSince1970: 2_000)
        let t3 = Date(timeIntervalSince1970: 3_000)

        let idA = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let idB = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

        // 同类别内：有效在前、过时在后；组内按 lastConfirmedAt 降序 -> createdAt 降序 -> id.uuidString 升序
        let activeNewestConfirmed = makeFact(category: "profile", key: "k1", content: "有效-最新确认", createdAt: t1, lastConfirmedAt: t3, isObsolete: false)
        let activeSameConfirmedNewerCreated = makeFact(category: "profile", key: "k2", content: "有效-同确认较新创建", createdAt: t2, lastConfirmedAt: t2, isObsolete: false)
        let activeTieIdA = makeFact(id: idA, category: "profile", key: "k3", content: "有效-ID小", createdAt: t1, lastConfirmedAt: t2, isObsolete: false)
        let activeTieIdB = makeFact(id: idB, category: "profile", key: "k4", content: "有效-ID大", createdAt: t1, lastConfirmedAt: t2, isObsolete: false)
        let obsoleteHighTime = makeFact(category: "profile", key: "k5", content: "过时-时间虽新但排后", createdAt: t3, lastConfirmedAt: t3, isObsolete: true)
        let obsoleteLowTime = makeFact(category: "profile", key: "k6", content: "过时-较旧", createdAt: t1, lastConfirmedAt: t1, isObsolete: true)

        let relFact = makeFact(category: "relationship", key: "pet", content: "猫叫团子", createdAt: t1, lastConfirmedAt: t1)
        let prefFact = makeFact(category: "preference", key: "coffee", content: "喜欢拿铁", createdAt: t1, lastConfirmedAt: t1)
        let eventFact = makeFact(category: "event", key: "trip", content: "下周去杭州", createdAt: t1, lastConfirmedAt: t1)
        let otherFact = makeFact(category: "other", key: "misc", content: "其他信息", createdAt: t1, lastConfirmedAt: t1)

        let input = [
            otherFact,
            obsoleteLowTime,
            activeTieIdB,
            eventFact,
            obsoleteHighTime,
            activeSameConfirmedNewerCreated,
            prefFact,
            activeTieIdA,
            relFact,
            activeNewestConfirmed,
        ]

        let groups = MemoryFactGrouping.group(input)
        #expect(groups.map(\.category) == [.profile, .relationship, .preference, .event, .other])
        #expect(groups[0].facts.map(\.id) == [
            activeNewestConfirmed.id,
            activeSameConfirmedNewerCreated.id,
            activeTieIdA.id,
            activeTieIdB.id,
            obsoleteHighTime.id,
            obsoleteLowTime.id,
        ])

        // sortSummaries：按 createdAt 降序 -> id.uuidString 升序
        let s1 = SummarySnapshot(id: idB, sessionID: UUID(), kind: "final", text: "旧B", firstTurn: 1, lastTurn: 2, createdAt: t1)
        let s2 = SummarySnapshot(id: idA, sessionID: UUID(), kind: "rolling", text: "旧A", firstTurn: 1, lastTurn: 2, createdAt: t1)
        let s3 = SummarySnapshot(id: UUID(), sessionID: UUID(), kind: "final", text: "新", firstTurn: 1, lastTurn: 3, createdAt: t2)
        let sortedSummaries = MemoryFactGrouping.sortSummaries([s1, s2, s3])
        #expect(sortedSummaries.map(\.id) == [s3.id, s2.id, s1.id])
    }

    @Test func emptyPartialAndCategoryNormalization() {
        #expect(MemoryFactGrouping.group([]).isEmpty)

        let now = Date(timeIntervalSince1970: 5_000)
        let rel = makeFact(category: " Relationship ", key: "pet", content: "猫叫团子", createdAt: now, lastConfirmedAt: now)
        let emptyCat = makeFact(category: "", key: "k1", content: "空类别", createdAt: now, lastConfirmedAt: now)
        let unknownCat = makeFact(category: "unknown", key: "k2", content: "未知类别", createdAt: now, lastConfirmedAt: now)

        #expect(MemoryFactCategory(rawCategory: " Relationship ") == .relationship)
        #expect(MemoryFactCategory(rawCategory: "") == .other)
        #expect(MemoryFactCategory(rawCategory: "unknown") == .other)

        let groups = MemoryFactGrouping.group([unknownCat, rel, emptyCat])
        #expect(groups.map(\.category) == [.relationship, .other])
        #expect(groups[0].facts.map(\.id) == [rel.id])
        #expect(Set(groups[1].facts.map(\.id)) == Set([emptyCat.id, unknownCat.id]))
    }
}

@MainActor
struct MemoryManagementStoreTests {
    enum InjectedError: Error, Equatable { case saveFailed }

    #if DEBUG
    @Test func restoreObsoleteFactsPreservesMetadataAndResolvesVersions() throws {
        let store = try MemoryStore(inMemory: true)
        let session = UUID()
        let early = Date(timeIntervalSince1970: 100)
        let late = early.addingTimeInterval(60)
        try store.start(session, at: early, vendor: "fixture", mode: "online")
        try store.append(makeTurn(startedAt: early), to: session)
        try store.insert(StoredSummary(id: UUID(), kind: "final", text: "摘要", firstTurn: 1,
                                       lastTurn: 1, createdAt: late), into: session)
        let summaries = try store.memorySummaries()
        let turns = try store.turns(in: session).map(\.turn)
        var expected: [MemoryFactSnapshot] = []
        func seed(_ key: String, _ content: String, created: Date = early, confirmed: Date = late,
                  id: UUID = UUID(), active: Bool = false, skipped: Bool = false) throws {
            try store.insert(StoredFact(id: id, category: "profile", key: key, content: content,
                sourceSessionID: session, createdAt: created, lastConfirmedAt: confirmed, isObsolete: !active))
            expected.append(makeFact(id: id, category: "profile", key: key, content: content,
                sourceSessionID: session, createdAt: created, lastConfirmedAt: confirmed, isObsolete: skipped))
        }
        try seed("city", "有效", confirmed: early, active: true)
        try seed(" CITY\n", "已有有效值", skipped: true)
        try seed("drink", "独立")
        try seed("food", "最近确认")
        try seed(" Food ", "较早确认", confirmed: early, skipped: true)
        try seed("pet", "较早创建", skipped: true)
        try seed("pet", "最近创建", created: late)
        try seed("sport", "大 ID", id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, skipped: true)
        try seed("sport", "小 ID", id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!)

        let result = try store.restoreObsoleteFacts()
        #expect(result.restored == 4 && result.skipped == 4)
        #expect(try store.memoryFacts() == expected.sorted { $0.id.uuidString < $1.id.uuidString })
        #expect(try store.memorySummaries() == summaries)
        #expect(try store.turns(in: session).map(\.turn) == turns)
        let archive = try store.exportArchive(now: late)
        #expect(archive.facts.map(\.key).sorted() == ["city", "drink", "food", "pet", "sport"])

        store.beforeSave = { throw InjectedError.saveFailed }
        let repeated = try store.restoreObsoleteFacts()
        #expect(repeated.restored == 0 && repeated.skipped == 4)
    }

    @Test func restoreObsoleteFactsSkipsEmptyStoreAndRollsBackFailedBatch() throws {
        let store = try MemoryStore(inMemory: true)
        store.beforeSave = { throw InjectedError.saveFailed }
        let empty = try store.restoreObsoleteFacts()
        #expect(empty.restored == 0 && empty.skipped == 0)
        store.beforeSave = nil
        for key in ["city", "pet"] {
            try store.insert(StoredFact(id: UUID(), category: "profile", key: key, content: key,
                sourceSessionID: UUID(), createdAt: .now, lastConfirmedAt: .now, isObsolete: true))
        }
        let before = try store.memoryFacts()
        store.beforeSave = { throw InjectedError.saveFailed }
        #expect(throws: InjectedError.saveFailed) { _ = try store.restoreObsoleteFacts() }
        #expect(try store.memoryFacts() == before)
    }
    #endif

    @Test func deleteFactAndDeleteSummaryExactSemantics() throws {
        let store = try MemoryStore(inMemory: true)
        let sessionID = UUID()
        let t1 = Date(timeIntervalSince1970: 10_000)
        let t2 = Date(timeIntervalSince1970: 10_100)

        try store.start(sessionID, at: t1, vendor: "fixture", mode: "online")
        try store.append(makeTurn(startedAt: t1), to: sessionID)
        try store.end(sessionID, at: t2)

        _ = try store.commitMemory(
            sessionID: sessionID,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(
                summary: "聊到了宠物和咖啡",
                facts: [
                    ExtractedFact(category: "relationship", key: "pet", content: "猫叫团子"),
                ],
                obsolete: []
            ),
            at: t2
        )

        // 插入一条同 key 的过时事实，验证删除有效事实不会复活过时事实
        let obsoleteFactID = UUID()
        try store.insert(StoredFact(
            id: obsoleteFactID,
            category: "relationship",
            key: "pet",
            content: "猫叫豆豆",
            sourceSessionID: sessionID,
            createdAt: t1,
            lastConfirmedAt: t1,
            isObsolete: true
        ))

        let initialCounts = try store.tableCounts()
        #expect(initialCounts == MemoryTableCounts(sessions: 1, turns: 1, summaries: 1, facts: 2))

        let activeFact = try #require(try store.memoryFacts().first(where: { !$0.isObsolete }))
        let summary = try #require(try store.memorySummaries().first)

        // 公开 deleteFact
        try store.deleteFact(activeFact.id)
        let remainingFacts = try store.memoryFacts()
        #expect(!remainingFacts.contains(where: { $0.id == activeFact.id }))
        #expect(remainingFacts.count == 1)
        #expect(remainingFacts[0].id == obsoleteFactID)
        #expect(remainingFacts[0].isObsolete == true)
        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 1, facts: 1))

        // 公开 deleteSummary：不改 isSummarized，不删 session 和 turns，不重新纳入 pendingMemorySessionIDs
        try store.deleteSummary(summary.id)
        #expect(try store.memorySummaries().isEmpty)
        let sessionSnapshot = try #require(try store.memorySession(id: sessionID))
        #expect(sessionSnapshot.isSummarized == true)
        #expect(sessionSnapshot.turns.count == 1)
        #expect(sessionSnapshot.summaries.isEmpty)
        #expect(try store.pendingMemorySessionIDs().isEmpty)
        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 0, facts: 1))
    }

    @Test func clearAndTableCountsPersistAcrossDiskReopen() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "us4-clear.store")

        let s1 = UUID(), s2 = UUID()
        let date = Date(timeIntervalSince1970: 20_000)

        do {
            let store = try MemoryStore(url: url)
            try store.start(s1, at: date, vendor: "fixture", mode: "online")
            try store.append(makeTurn(startedAt: date), to: s1)
            try store.append(makeTurn(startedAt: date.addingTimeInterval(5)), to: s1)
            try store.end(s1, at: date.addingTimeInterval(10))

            try store.start(s2, at: date.addingTimeInterval(20), vendor: "fixture", mode: "online")
            try store.append(makeTurn(startedAt: date.addingTimeInterval(21)), to: s2)
            try store.end(s2, at: date.addingTimeInterval(25))

            try store.insert(StoredSummary(id: UUID(), kind: "rolling", text: "阶段摘要", firstTurn: 1, lastTurn: 1, createdAt: date), into: s1)
            try store.insert(StoredSummary(id: UUID(), kind: "final", text: "最终摘要", firstTurn: 1, lastTurn: 2, createdAt: date.addingTimeInterval(10)), into: s1)

            try store.insert(StoredFact(id: UUID(), category: "profile", key: "city", content: "住在上海", sourceSessionID: s1, createdAt: date, lastConfirmedAt: date, isObsolete: false))
            try store.insert(StoredFact(id: UUID(), category: "preference", key: "drink", content: "喜欢拿铁", sourceSessionID: s2, createdAt: date, lastConfirmedAt: date, isObsolete: false))

            let countsBefore = try store.tableCounts()
            #expect(countsBefore == MemoryTableCounts(sessions: 2, turns: 3, summaries: 2, facts: 2))
            #expect(countsBefore.isEmpty == false)

            try store.clear()

            let countsAfter = try store.tableCounts()
            #expect(countsAfter == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0))
            #expect(countsAfter.isEmpty == true)
            #expect(try store.preview().count == 0)
        }

        // 重开磁盘库仍全为 0
        let reopened = try MemoryStore(url: url)
        #expect(try reopened.tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0))
        #expect(try reopened.preview().count == 0)
        #expect(try reopened.memoryFacts().isEmpty)
        #expect(try reopened.memorySummaries().isEmpty)
    }

    @Test func idempotentDeletesEmptyClearAndRollbackOnSaveFailure() throws {
        let store = try MemoryStore(inMemory: true)

        // 空库幂等操作不抛错
        try store.deleteFact(UUID())
        try store.deleteSummary(UUID())
        try store.clear()
        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0))

        // 填充数据
        let sessionID = UUID()
        let factID = UUID()
        let summaryID = UUID()
        let date = Date(timeIntervalSince1970: 30_000)

        try store.start(sessionID, at: date, vendor: "fixture", mode: "online")
        try store.append(makeTurn(startedAt: date), to: sessionID)
        try store.insert(StoredSummary(id: summaryID, kind: "final", text: "摘要", firstTurn: 1, lastTurn: 1, createdAt: date), into: sessionID)
        try store.insert(StoredFact(id: factID, category: "profile", key: "city", content: "住在杭州", sourceSessionID: sessionID, createdAt: date, lastConfirmedAt: date, isObsolete: false))

        let expectedCounts = MemoryTableCounts(sessions: 1, turns: 1, summaries: 1, facts: 1)
        let expectedFacts = try store.memoryFacts()
        let expectedSummaries = try store.memorySummaries()

        // 注入保存失败：deleteFact / deleteSummary / clear 均抛错且全量回滚
        store.beforeSave = { throw InjectedError.saveFailed }

        #expect(throws: InjectedError.saveFailed) { try store.deleteFact(factID) }
        #expect(try store.tableCounts() == expectedCounts)
        #expect(try store.memoryFacts() == expectedFacts)
        #expect(try store.memorySummaries() == expectedSummaries)

        #expect(throws: InjectedError.saveFailed) { try store.deleteSummary(summaryID) }
        #expect(try store.tableCounts() == expectedCounts)
        #expect(try store.memoryFacts() == expectedFacts)
        #expect(try store.memorySummaries() == expectedSummaries)

        #expect(throws: InjectedError.saveFailed) { try store.clear() }
        #expect(try store.tableCounts() == expectedCounts)
        #expect(try store.memoryFacts() == expectedFacts)
        #expect(try store.memorySummaries() == expectedSummaries)
    }
}

@MainActor
struct TurnRecorderInvalidationTests {
    enum InjectedError: Error { case diskBusy }

    @Test func invalidateDropsPendingAndFutureEventsWithoutHangingOrCallbacks() async throws {
        let store = try MemoryStore(inMemory: true)
        var writeStatusCallbacks = 0
        var committedEventCallbacks = 0

        let recorder = TurnRecorder(
            store: store,
            vendor: "fixture",
            onWriteStatus: { _ in writeStatusCallbacks += 1 },
            onCommittedEvent: { _ in committedEventCallbacks += 1 }
        )

        let sessionID = UUID()
        let date = Date(timeIntervalSince1970: 40_000)

        // 先通过 beforeSave 让 recorder 积压未提交事件
        store.beforeSave = { throw InjectedError.diskBusy }
        recorder.enqueue(.sessionStarted(sessionID, date))
        recorder.enqueue(.turnFinished(sessionID, makeTurn(startedAt: date)))
        recorder.enqueue(.sessionEnded(sessionID, date.addingTimeInterval(5)))
        await #expect(throws: InjectedError.self) { try await recorder.flush() }

        let statusCountBeforeInvalidate = writeStatusCallbacks
        let committedCountBeforeInvalidate = committedEventCallbacks

        // 恢复磁盘写入，失效 recorder 并清空 store
        store.beforeSave = nil
        recorder.invalidate()
        recorder.invalidate() // 重复调用幂等
        try store.clear()

        // 失效后继续 enqueue 并 flush
        let lateSessionID = UUID()
        recorder.enqueue(.sessionStarted(lateSessionID, date.addingTimeInterval(10)))
        recorder.enqueue(.turnFinished(lateSessionID, makeTurn(startedAt: date.addingTimeInterval(11))))
        recorder.enqueue(.sessionEnded(lateSessionID, date.addingTimeInterval(12)))
        try await recorder.flush()
        try await recorder.flush()

        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 0, turns: 0, summaries: 0, facts: 0))
        #expect(writeStatusCallbacks == statusCountBeforeInvalidate)
        #expect(committedEventCallbacks == committedCountBeforeInvalidate)
    }
}

@MainActor
struct MemoryDeletionContextRegressionTests {
    @Test func deletedFactAndClearedStoreDoNotLeakIntoSessionContext() throws {
        let store = try MemoryStore(inMemory: true)
        let sessionID = UUID()
        let t1 = Date(timeIntervalSince1970: 50_000)
        let t2 = Date(timeIntervalSince1970: 50_100)

        try store.start(sessionID, at: t1, vendor: "fixture", mode: "online")
        try store.append(makeTurn(startedAt: t1, userText: "我的猫叫团子，我喜欢喝拿铁", userEmotion: "happy"), to: sessionID)
        try store.end(sessionID, at: t2)

        _ = try store.commitMemory(
            sessionID: sessionID,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(
                summary: "用户今天聊了日常喜好，提到喜欢拿铁",
                facts: [
                    ExtractedFact(category: "relationship", key: "pet", content: "用户养了一只叫团子的猫"),
                    ExtractedFact(category: "preference", key: "coffee", content: "用户喜欢拿铁"),
                ],
                obsolete: []
            ),
            at: t2
        )

        let builder = SessionContextBuilder()

        // 删除前上下文包含“团子”和“拿铁”
        let beforeDelete = try builder.build(
            personaInstructions: "你是小瓜",
            facts: store.memoryFacts(),
            summaries: store.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: store.moodSessions())
        )
        #expect(beforeDelete.extraInstructions?.contains("团子") == true)
        #expect(beforeDelete.extraInstructions?.contains("拿铁") == true)

        // 删除“团子”事实后，上下文不再包含“团子”且保留“拿铁”
        let catFact = try #require(try store.memoryFacts().first(where: { $0.content.contains("团子") }))
        try store.deleteFact(catFact.id)

        let afterFactDelete = try builder.build(
            personaInstructions: "你是小瓜",
            facts: store.memoryFacts(),
            summaries: store.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: store.moodSessions())
        )
        #expect(afterFactDelete.extraInstructions?.contains("团子") == false)
        #expect(afterFactDelete.extraInstructions?.contains("拿铁") == true)

        // 若某摘要提及敏感词，单独删除该摘要后不再注入摘要区
        let summary = try #require(try store.memorySummaries().first)
        try store.deleteSummary(summary.id)
        let afterSummaryDelete = try builder.build(
            personaInstructions: "你是小瓜",
            facts: store.memoryFacts(),
            summaries: store.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: store.moodSessions())
        )
        #expect(afterSummaryDelete.estimatedTokens[.summaries] == 0)
        #expect(afterSummaryDelete.extraInstructions?.contains("拿铁") == true)

        // 清空全部后，SessionContextBuilder 输出 extraInstructions == nil 且各记忆段 token 为 0
        try store.clear()
        let afterClear = try builder.build(
            personaInstructions: "你是小瓜",
            facts: store.memoryFacts(),
            summaries: store.memorySummaries(),
            currentSessionID: nil,
            moodTrend: MoodTrend.calculate(sessions: store.moodSessions())
        )
        #expect(afterClear.extraInstructions == nil)
        #expect(afterClear.estimatedTokens[.facts] == 0)
        #expect(afterClear.estimatedTokens[.summaries] == 0)
        #expect(afterClear.estimatedTokens[.mood] == 0)
    }
}
