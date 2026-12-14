import Foundation
import MMCore
import MMConversation
import Testing
@testable import MMMemory

actor ScriptedTextLLMProvider: TextLLMProvider {
    enum Response: Sendable { case data(Data), fail(TextLLMError) }
    private var responses: [Response]
    private(set) var calls: [(system: String, user: String)] = []
    init(_ responses: [Response]) { self.responses = responses }
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try Task.checkCancellation()
        calls.append((system,user))
        guard !responses.isEmpty else { throw TextLLMError.unavailable }
        switch responses.removeFirst() { case .data(let data): return data; case .fail(let error): throw error }
    }
}
let goodExtraction = MemoryExtraction(summary:"测试摘要", facts:[ExtractedFact(category:"relationship",key:"pet",content:"猫叫团子")], obsolete:[])
@MainActor
struct MemoryMaintenanceTests {
    func store(ended: Bool = true) throws -> (MemoryStore, UUID) {
        let s = try MemoryStore(inMemory:true), id = UUID()
        try s.start(id,at:fixtureDate,vendor:"fixture",mode:"online")
        try s.append(fixtureTurn(1),to:id)
        if ended { try s.end(id,at:fixtureDate) }
        return (s,id)
    }
    @Test func atomicCommitRollbackReplayAndStaleRange() throws {
        let (s,id) = try store()
        s.beforeSave = { throw TurnRecorderTests.Injected.failed }
        #expect(throws: TurnRecorderTests.Injected.self) { try s.commitMemory(sessionID:id,kind:"final",coveredTurns:1,extraction:goodExtraction,at:fixtureDate) }
        #expect(try s.memoryFacts().isEmpty)
        #expect(try s.memorySummaries().isEmpty)
        #expect(try s.memorySession(id:id)?.isSummarized == false)
        s.beforeSave = nil
        #expect(try s.commitMemory(sessionID:id,kind:"final",coveredTurns:1,extraction:goodExtraction,at:fixtureDate).committed)
        let facts = try s.memoryFacts()
        #expect(try !s.commitMemory(sessionID:id,kind:"final",coveredTurns:1,extraction:goodExtraction,at:fixtureDate).committed)
        #expect(try s.memoryFacts() == facts)
        #expect(try s.pendingMemorySessionIDs().isEmpty)
        #expect(throws: MemoryMaintenanceError.staleSnapshot) { try s.commitMemory(sessionID:id,kind:"final",coveredTurns:2,extraction:goodExtraction,at:fixtureDate) }
    }
    @Test func rollingNeverAppliesFactsAndFinalNeedsEndedSession() throws {
        let (s,id) = try store(ended:false)
        #expect(throws: MemoryMaintenanceError.staleSnapshot) { try s.commitMemory(sessionID:id,kind:"final",coveredTurns:1,extraction:goodExtraction,at:fixtureDate) }
        #expect(try s.commitMemory(sessionID:id,kind:"rolling",coveredTurns:1,extraction:goodExtraction,at:fixtureDate).committed)
        #expect(try s.memoryFacts().isEmpty)
        #expect(try s.memorySession(id:id)?.isSummarized == false)
        #expect(try s.memorySummaries().first?.lastTurn == 1)
    }
    @Test func invalidJSONRetriesOnceAndOnlyTargetTranscriptIsSent() async throws {
        let (s,id) = try store()
        let other = UUID()
        try s.start(other,at:fixtureDate,vendor:"fixture",mode:"online")
        try s.append(fixtureTurn(2,text:"OTHER SESSION PRIVATE"),to:other)
        let provider = ScriptedTextLLMProvider([.data(Data("bad".utf8)),.data(try JSONEncoder().encode(goodExtraction))])
        let service = MemoryMaintenance(store:s,provider:provider)
        #expect(try await service.maintain(sessionID:id,kind:"final",recorder:nil).committed)
        let calls = await provider.calls
        #expect(calls.count == 2)
        #expect(calls.last?.system.contains("上次输出不是合法 JSON") == true)
        #expect(calls.first?.user == "【已知事实】\n\n\n【对话记录】\n#1 用户（语气：calm）：问1\n#1 助手：答1")
        #expect(!calls[0].user.contains("OTHER"))
        #expect(try s.memoryFacts().count == 1)
    }
    @Test func networkFailureDoesNotRetryAndPendingRemains() async throws {
        let (s,id) = try store(), provider = ScriptedTextLLMProvider([.fail(.unavailable)])
        let service = MemoryMaintenance(store:s,provider:provider)
        await #expect(throws: TextLLMError.unavailable) { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        #expect(await provider.calls.count == 1)
        #expect(try s.pendingMemorySessionIDs() == [id])
        #expect(try s.memorySummaries().isEmpty)
    }
    @Test func flushFailurePreventsProviderCall() async throws {
        let s = try MemoryStore(inMemory:true), id = UUID(), recorder = TurnRecorder(store:s,vendor:"fixture")
        s.beforeSave = { throw TurnRecorderTests.Injected.failed }
        recorder.enqueue(.sessionStarted(id,fixtureDate))
        let provider = ScriptedTextLLMProvider([]), service = MemoryMaintenance(store:s,provider:provider)
        await #expect(throws: TurnRecorderTests.Injected.self) { try await service.maintain(sessionID:id,kind:"final",recorder:recorder) }
        #expect(await provider.calls.isEmpty)
    }
}

/// The same actor provides a manual deadline and controlled model response: no wall-clock sleeps.
private actor MaintenanceControl {
    var responseWaiter: CheckedContinuation<Data, any Error>?
    var deadlineWaiter: CheckedContinuation<Void, any Error>?
    var callObservers: [CheckedContinuation<Void, Never>] = []
    var deadlineObservers: [CheckedContinuation<Void, Never>] = []
    var calls = 0
    var cancelledResponses = 0
    var responseCancelled = false
    var deadlineCancelled = false
    func response() async throws -> Data {
        calls += 1
        let observers = callObservers; callObservers.removeAll(); observers.forEach { $0.resume() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                if responseCancelled || Task.isCancelled { $0.resume(throwing: CancellationError()) }
                else { responseWaiter = $0 }
            }
        } onCancel: { Task { await self.cancelResponse() } }
    }
    func deadline() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if deadlineCancelled || Task.isCancelled { continuation.resume(throwing: CancellationError()) }
                else {
                    deadlineWaiter = continuation
                    let observers = deadlineObservers; deadlineObservers.removeAll(); observers.forEach { $0.resume() }
                }
            }
        } onCancel: { Task { await self.cancelDeadline() } }
    }
    func waitForCall() async { if calls == 0 { await withCheckedContinuation { callObservers.append($0) } } }
    func waitForDeadline() async { if deadlineWaiter == nil { await withCheckedContinuation { deadlineObservers.append($0) } } }
    func expire() { deadlineWaiter?.resume(); deadlineWaiter = nil }
    func release(_ data: Data) { responseWaiter?.resume(returning:data); responseWaiter = nil }
    func cancelResponse() { cancelledResponses += 1; responseCancelled = true; responseWaiter?.resume(throwing:CancellationError()); responseWaiter = nil }
    func cancelDeadline() { deadlineCancelled = true; deadlineWaiter?.resume(throwing:CancellationError()); deadlineWaiter = nil }
}
private struct ControlledMemoryProvider: TextLLMProvider {
    let control: MaintenanceControl
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data { try await control.response() }
}
private struct MaintenanceManualClock: MMCore.Clock {
    let control: MaintenanceControl
    var now: Date { fixtureDate }
    func sleep(for duration: Duration) async throws { try await control.deadline() }
}
extension MemoryMaintenanceTests {
    @Test func deadlineCancelsProviderWithoutRetryOrCommit() async throws {
        let (s,id) = try store(), control = MaintenanceControl()
        let service = MemoryMaintenance(store:s,provider:ControlledMemoryProvider(control:control),clock:MaintenanceManualClock(control:control))
        let task = Task { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        await control.waitForCall(); await control.waitForDeadline(); await control.expire()
        await #expect(throws: TextLLMError.timedOut) { try await task.value }
        #expect(await control.calls == 1)
        #expect(await control.cancelledResponses == 1)
        #expect(try s.memorySummaries().isEmpty)
        #expect(try s.pendingMemorySessionIDs() == [id])
    }
    @Test func serviceCancelWakesAllWaitersAndDiscardsOldResult() async throws {
        let (s,id) = try store(), control = MaintenanceControl()
        let service = MemoryMaintenance(store:s,provider:ControlledMemoryProvider(control:control),clock:MaintenanceManualClock(control:control))
        let one = Task { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        await control.waitForCall()
        let two = Task { try await service.maintain(sessionID:id,kind:"rolling",recorder:nil) }
        service.cancel()
        two.cancel()
        await #expect(throws: CancellationError.self) { try await one.value }
        await #expect(throws: CancellationError.self) { try await two.value }
        await control.release(try JSONEncoder().encode(goodExtraction))
        #expect(try s.memoryFacts().isEmpty)
    }
    @Test func concurrentSameRequestSharesOneExtraction() async throws {
        let (s,id) = try store(), control = MaintenanceControl()
        let service = MemoryMaintenance(store:s,provider:ControlledMemoryProvider(control:control),clock:MaintenanceManualClock(control:control))
        async let first = service.maintain(sessionID:id,kind:"final",recorder:nil)
        await control.waitForCall()
        async let second = service.maintain(sessionID:id,kind:"final",recorder:nil)
        await control.release(try JSONEncoder().encode(goodExtraction))
        let (a,b) = try await (first,second)
        #expect(a.coveredTurns == 1 && b.coveredTurns == 1)
        #expect(await control.calls == 1)
        #expect(try s.memoryFacts().count == 1)
    }
    @Test func invalidStructureTwiceDoesNotWriteAndRollingIgnoresFacts() async throws {
        let (s,id) = try store()
        let invalids = [Data("{}".utf8),try JSONEncoder().encode(MemoryExtraction(summary:String(repeating:"长",count:201),facts:[],obsolete:[]))]
        let provider = ScriptedTextLLMProvider(invalids.map { .data($0) })
        let service = MemoryMaintenance(store:s,provider:provider)
        await #expect(throws: MemoryMaintenanceError.invalidExtraction) { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        #expect(await provider.calls.count == 2)
        #expect(try s.memorySummaries().isEmpty)
        let rolling = MemoryMaintenance(store:s,provider:ScriptedTextLLMProvider([.data(try JSONEncoder().encode(goodExtraction))]))
        #expect(try await rolling.maintain(sessionID:id,kind:"rolling",recorder:nil).committed)
        #expect(try s.memoryFacts().isEmpty)
        #expect(try s.memorySession(id:id)?.isSummarized == false)
    }
    @Test func recorderCommittedNotificationSurvivesRetryAndDeduplicates() async throws {
        let s = try MemoryStore(inMemory:true), id = UUID()
        var events: [ConversationRecordingEvent] = []
        let recorder = TurnRecorder(store:s,vendor:"fixture",onCommittedEvent:{ events.append($0) })
        s.beforeSave = { throw TurnRecorderTests.Injected.failed }
        recorder.enqueue(.sessionStarted(id,fixtureDate))
        await #expect(throws: TurnRecorderTests.Injected.self) { try await recorder.flush() }
        #expect(events.isEmpty)
        s.beforeSave = nil
        try await recorder.flush()
        recorder.enqueue(.sessionStarted(id,fixtureDate))
        recorder.enqueue(.sessionEnded(id,fixtureDate))
        recorder.enqueue(.sessionEnded(id,fixtureDate))
        try await recorder.flush()
        #expect(events == [.sessionStarted(id,fixtureDate),.sessionEnded(id,fixtureDate)])
    }
}

private actor QueueMemoryProvider: TextLLMProvider {
    let control: MaintenanceControl
    var requests: [(String, String)] = []
    init(control: MaintenanceControl) { self.control = control }
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        requests.append((system,user))
        if requests.count == 1 { return try await control.response() }
        return try JSONEncoder().encode(goodExtraction)
    }
}
extension MemoryMaintenanceTests {
    func waitUntil(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<10000 { if condition() { return true }; await Task.yield() }
        return condition()
    }
    @Test func queuedFinalReplacesRollingAndRunsFIFO() async throws {
        let (s,firstID) = try store(), secondID = UUID(), control = MaintenanceControl()
        try s.start(secondID,at:fixtureDate.addingTimeInterval(1),vendor:"fixture",mode:"online")
        try s.append(fixtureTurn(2),to:secondID); try s.end(secondID,at:fixtureDate)
        let provider = QueueMemoryProvider(control:control), service = MemoryMaintenance(store:s,provider:provider)
        let first = Task { try await service.maintain(sessionID:firstID,kind:"final",recorder:nil) }
        await control.waitForCall()
        let rolling = Task { try await service.maintain(sessionID:secondID,kind:"rolling",recorder:nil) }
        #expect(await waitUntil { service.queuedRequestCount == 1 })
        let final = Task { try await service.maintain(sessionID:secondID,kind:"final",recorder:nil) }
        #expect(await waitUntil { service.queuedRequestKinds == ["final"] })
        await control.release(try JSONEncoder().encode(goodExtraction))
        let results = try await [first.value,rolling.value,final.value]
        #expect(results.allSatisfy { $0.kind == "final" })
        #expect(await provider.requests.count == 2)
        #expect(await provider.requests.last?.0.contains("仅生成summary") == false)
        #expect(await provider.requests.last?.0.contains("本轮只需要 summary") == false)
        #expect(try s.memorySession(id:secondID)?.isSummarized == true)
    }
    @Test func cancelledCallerDoesNotCancelSharedWork() async throws {
        let (s,id) = try store(), control = MaintenanceControl()
        let service = MemoryMaintenance(store:s,provider:ControlledMemoryProvider(control:control))
        let first = Task { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        await control.waitForCall()
        let second = Task { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        first.cancel()
        await #expect(throws:CancellationError.self) { try await first.value }
        await control.release(try JSONEncoder().encode(goodExtraction))
        #expect(try await second.value.coveredTurns == 1)
        #expect(await control.calls == 1)
        #expect(try s.memorySession(id:id)?.isSummarized == true)
    }
    @Test func pendingRecoveryIsOrderedAndPersistenceReopens() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appending(path:"mock-fixture.store"), first = UUID(), second = UUID(), empty = UUID()
        do {
            let s = try MemoryStore(url:url)
            for (id,n) in [(second,2),(empty,3),(first,1)] {
                try s.start(id,at:fixtureDate.addingTimeInterval(Double(n)),vendor:"fixture",mode:"online")
                if id != empty { try s.append(fixtureTurn(n),to:id) }
            }
            try s.recoverOpenSessions()
            #expect(try s.pendingMemorySessionIDs() == [first,second])
            let provider = ScriptedTextLLMProvider([.data(try JSONEncoder().encode(goodExtraction)),.data(try JSONEncoder().encode(goodExtraction))])
            await MemoryMaintenance(store:s,provider:provider).recoverPending()
            let requests = await provider.calls
            #expect(requests.count == 2)
            #expect(requests[0].user.contains("问1") && requests[1].user.contains("问2"))
        }
        let reopened = try MemoryStore(url:url)
        #expect(try reopened.pendingMemorySessionIDs().isEmpty)
        #expect(try reopened.memoryFacts().count == 1)
        #expect(try reopened.memorySummaries().count == 2)
    }
}

extension MemoryMaintenanceTests {
    @Test func failedFinalRollsBackObsoleteAndConfirmationChangesTogether() throws {
        let (s,id) = try store()
        let existing = StoredFact(id:UUID(),category:"relationship",key:"pet",content:"猫叫旧名",sourceSessionID:UUID(),createdAt:fixtureDate,lastConfirmedAt:fixtureDate,isObsolete:false)
        try s.insert(existing)
        s.beforeSave = { throw TurnRecorderTests.Injected.failed }
        #expect(throws:TurnRecorderTests.Injected.self) {
            try s.commitMemory(sessionID:id,kind:"final",coveredTurns:1,extraction:goodExtraction,at:fixtureDate.addingTimeInterval(10))
        }
        #expect(try s.facts() == [existing])
        #expect(try s.memorySummaries().isEmpty)
        #expect(try s.memorySession(id:id)?.isSummarized == false)
    }
    @Test func requestContainsOnlyActiveFactsAndNormalizesExtractedFields() async throws {
        let (s,id) = try store()
        let active = StoredFact(id:UUID(),category:"event",key:"active",content:"活动事实",sourceSessionID:UUID(),createdAt:fixtureDate,lastConfirmedAt:fixtureDate,isObsolete:false)
        let obsolete = StoredFact(id:UUID(),category:"event",key:"old",content:"OBSOLETE PRIVATE",sourceSessionID:UUID(),createdAt:fixtureDate,lastConfirmedAt:fixtureDate,isObsolete:true)
        try s.insert(active); try s.insert(obsolete)
        let extraction = MemoryExtraction(summary:"有效",facts:[ExtractedFact(category:"alien",key:" NEW.KEY ",content:" 内容 "),ExtractedFact(category:"event",key:" ",content:"忽略"),ExtractedFact(category:"event",key:"empty",content:" ")],obsolete:[])
        let provider = ScriptedTextLLMProvider([.data(try JSONEncoder().encode(extraction))])
        _ = try await MemoryMaintenance(store:s,provider:provider).maintain(sessionID:id,kind:"final",recorder:nil)
        let request = try #require(await provider.calls.first)
        #expect(request.user.hasPrefix("【已知事实】\n- [active] 活动事实\n\n【对话记录】\n#1 用户（语气：calm）：问1\n#1 助手：答1\n\n【已知事实 key 检查】\n- active（当前已知：活动事实）："))
        #expect(!request.user.contains("OBSOLETE PRIVATE"))
        let facts = try s.memoryFacts()
        #expect(facts.count == 3)
        #expect(facts.first{$0.key == "new.key"}?.category == "other")
        #expect(facts.first{$0.key == "new.key"}?.content == "内容")
    }
    @Test func deletedSessionDuringRequestCannotCommit() async throws {
        let (s,id) = try store(), control = MaintenanceControl()
        let service = MemoryMaintenance(store:s,provider:ControlledMemoryProvider(control:control))
        let task = Task { try await service.maintain(sessionID:id,kind:"final",recorder:nil) }
        await control.waitForCall()
        try s.deleteSession(id)
        await control.release(try JSONEncoder().encode(goodExtraction))
        await #expect(throws:MemoryMaintenanceError.missingSession) { try await task.value }
        #expect(try s.memoryFacts().isEmpty)
    }

    @Test func v12PromptsAndPerKeyChecklistMatchContract() {
        let turns = [fixtureTurn(1)]
        let cityFact = MemoryFactSnapshot(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            category: "profile",
            key: "profile.city",
            content: "用户住在\n上海",
            sourceSessionID: UUID(),
            createdAt: fixtureDate,
            lastConfirmedAt: fixtureDate,
            isObsolete: false
        )
        let studyFact = MemoryFactSnapshot(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            category: "event",
            key: "study.exam",
            content: "11月考日语",
            sourceSessionID: UUID(),
            createdAt: fixtureDate,
            lastConfirmedAt: fixtureDate,
            isObsolete: false
        )
        let obsoleteFact = MemoryFactSnapshot(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            category: "other",
            key: "old.secret",
            content: "不应出现",
            sourceSessionID: UUID(),
            createdAt: fixtureDate,
            lastConfirmedAt: fixtureDate,
            isObsolete: true
        )

        let nonRolling = MemoryMaintenance.request(turns: turns, facts: [studyFact, obsoleteFact, cityFact], rolling: false)
        #expect(nonRolling.system == MemoryMaintenance.extractionSystemPrompt)
        #expect(nonRolling.system.contains("对象/人物核心原子事实优先"))
        #expect(nonRolling.user.contains("【已知事实 key 检查】"))
        #expect(nonRolling.user.contains("- profile.city（当前已知：用户住在 上海）："))
        #expect(nonRolling.user.contains("搬到、住进或定居某个城市/地点"))
        #expect(nonRolling.user.contains("- study.exam（当前已知：11月考日语）："))
        #expect(nonRolling.user.contains("考试、课程或学习计划改到、推迟到、提前到某个时间"))
        #expect(!nonRolling.user.contains("old.secret"))
        #expect(!nonRolling.user.contains("不应出现"))

        let rolling = MemoryMaintenance.request(turns: turns, facts: [cityFact, studyFact], rolling: true)
        #expect(rolling.system == MemoryMaintenance.rollingSystemPrompt)
        #expect(rolling.system.contains("本轮只需要 summary"))
        #expect(rolling.system.contains("facts 必须是空数组"))
        #expect(!rolling.user.contains("【已知事实 key 检查】"))

        let noActiveFacts = MemoryMaintenance.request(turns: turns, facts: [obsoleteFact], rolling: false)
        #expect(!noActiveFacts.user.contains("【已知事实 key 检查】"))
    }

    @Test func extractionSanitizesSummaryCategoryControlKeysNewlineContentAndObsolete() async throws {
        let (s, id) = try store()
        let existingObsoleteTarget = StoredFact(
            id: UUID(),
            category: "preference",
            key: "food.spicy",
            content: "喜欢吃辣",
            sourceSessionID: UUID(),
            createdAt: fixtureDate,
            lastConfirmedAt: fixtureDate,
            isObsolete: false
        )
        try s.insert(existingObsoleteTarget)

        let rawExtraction = MemoryExtraction(
            summary: "  用户今天调整了饮食偏好  \n",
            facts: [
                ExtractedFact(category: " Preference ", key: " FOOD.COFFEE ", content: "喜欢\n拿铁\r\n少糖"),
                ExtractedFact(category: "profile", key: "bad\nkey", content: "应丢弃"),
                ExtractedFact(category: "profile", key: "bad\u{0007}key", content: "应丢弃"),
                ExtractedFact(category: "event", key: "empty.content", content: " \n "),
            ],
            obsolete: [" FOOD.SPICY ", "food.spicy", " ", "bad\nobsolete"]
        )
        let provider = ScriptedTextLLMProvider([.data(try JSONEncoder().encode(rawExtraction))])
        let service = MemoryMaintenance(store: s, provider: provider)
        let result = try await service.maintain(sessionID: id, kind: "final", recorder: nil)
        #expect(result.committed)

        let summaries = try s.memorySummaries()
        #expect(summaries.count == 1)
        #expect(summaries[0].text == "用户今天调整了饮食偏好")

        let facts = try s.memoryFacts()
        let coffee = try #require(facts.first { $0.key == "food.coffee" })
        #expect(coffee.category == "preference")
        #expect(coffee.content == "喜欢 拿铁 少糖")
        #expect(facts.first { $0.key.contains("bad") } == nil)
        #expect(facts.first { $0.key == "food.spicy" }?.isObsolete == true)
    }

    @Test func recoverPendingStopsEarlyOnProviderFailureAndContinuesOnSingleSessionInvalidExtraction() async throws {
        // Case 1: 3 pending sessions, 1st fails with .unavailable -> stops early after 1 call.
        do {
            let s = try MemoryStore(inMemory: true)
            for idx in 1...3 {
                let id = UUID()
                try s.start(id, at: fixtureDate.addingTimeInterval(Double(idx)), vendor: "fixture", mode: "online")
                try s.append(fixtureTurn(idx), to: id)
                try s.end(id, at: fixtureDate.addingTimeInterval(Double(idx) + 0.5))
            }
            let provider = ScriptedTextLLMProvider([.fail(.unavailable), .data(try JSONEncoder().encode(goodExtraction)), .data(try JSONEncoder().encode(goodExtraction))])
            let summary = await MemoryMaintenance(store: s, provider: provider).recoverPending()
            #expect(summary.attempted == 1)
            #expect(summary.committed == 0)
            #expect(summary.failed == 1)
            #expect(summary.stoppedEarlyDueToProviderFailure == true)
            #expect(await provider.calls.count == 1)
            #expect(try s.pendingMemorySessionIDs().count == 3)
        }

        // Case 2: 3 pending sessions, 1st fails with .timedOut -> stops early after 1 call.
        do {
            let s = try MemoryStore(inMemory: true)
            for idx in 1...3 {
                let id = UUID()
                try s.start(id, at: fixtureDate.addingTimeInterval(Double(idx)), vendor: "fixture", mode: "online")
                try s.append(fixtureTurn(idx), to: id)
                try s.end(id, at: fixtureDate.addingTimeInterval(Double(idx) + 0.5))
            }
            let provider = ScriptedTextLLMProvider([.fail(.timedOut), .data(try JSONEncoder().encode(goodExtraction))])
            let summary = await MemoryMaintenance(store: s, provider: provider).recoverPending()
            #expect(summary.attempted == 1)
            #expect(summary.failed == 1)
            #expect(summary.stoppedEarlyDueToProviderFailure == true)
            #expect(await provider.calls.count == 1)
        }

        // Case 3: 3 pending sessions, 1st fails twice with invalid JSON -> continues and commits remaining 2 (total 2+1+1 = 4 calls).
        do {
            let s = try MemoryStore(inMemory: true)
            for idx in 1...3 {
                let id = UUID()
                try s.start(id, at: fixtureDate.addingTimeInterval(Double(idx)), vendor: "fixture", mode: "online")
                try s.append(fixtureTurn(idx), to: id)
                try s.end(id, at: fixtureDate.addingTimeInterval(Double(idx) + 0.5))
            }
            let validData = try JSONEncoder().encode(goodExtraction)
            let provider = ScriptedTextLLMProvider([
                .data(Data("not-json".utf8)),
                .data(Data("still-not-json".utf8)),
                .data(validData),
                .data(validData),
            ])
            let summary = await MemoryMaintenance(store: s, provider: provider).recoverPending()
            #expect(summary.attempted == 3)
            #expect(summary.committed == 2)
            #expect(summary.failed == 1)
            #expect(summary.stoppedEarlyDueToProviderFailure == false)
            #expect(await provider.calls.count == 4)
            #expect(try s.pendingMemorySessionIDs().count == 1)
        }
    }

    @Test func finalCommitAppliesRetentionAndRollsBackAllDeletionsOnFailure() throws {
        let s = try MemoryStore(inMemory: true)
        var sessionIDs: [UUID] = []

        // Create 3 ended sessions chronologically first
        for idx in 1...3 {
            let sid = UUID()
            sessionIDs.append(sid)
            let start = fixtureDate.addingTimeInterval(Double(idx * 100))
            let end = start.addingTimeInterval(50)
            try s.start(sid, at: start, vendor: "fixture", mode: "online")
            try s.append(fixtureTurn(idx), to: sid)
            try s.end(sid, at: end)
        }

        // Rolling commit on session 1 does NOT trigger retention cleanup
        #expect(try s.commitMemory(
            sessionID: sessionIDs[0],
            kind: "rolling",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "阶段1", facts: [], obsolete: []),
            at: fixtureDate.addingTimeInterval(120)
        ).committed)
        #expect(try s.memorySummaries().map(\.kind) == ["rolling"])

        // Final commit on session 1 removes its own rolling summary in the same transaction
        #expect(try s.commitMemory(
            sessionID: sessionIDs[0],
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "总结1", facts: [ExtractedFact(category: "profile", key: "k1", content: "v1")], obsolete: []),
            at: fixtureDate.addingTimeInterval(150)
        ).committed)
        #expect(try s.memorySummaries().map(\.text) == ["总结1"])

        // Commit final on session 2 -> 2 finals total
        #expect(try s.commitMemory(
            sessionID: sessionIDs[1],
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "总结2", facts: [], obsolete: []),
            at: fixtureDate.addingTimeInterval(250)
        ).committed)
        #expect(try s.memorySummaries().count == 2)

        // Commit final on session 3 -> evicts oldest final ("总结1"), keeping 2 finals; session 1 still kept (3 total sessions)
        #expect(try s.commitMemory(
            sessionID: sessionIDs[2],
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "总结3", facts: [], obsolete: []),
            at: fixtureDate.addingTimeInterval(350)
        ).committed)
        #expect(try s.memorySummaries().map(\.text).sorted() == ["总结2", "总结3"])
        #expect(try s.memorySession(id: sessionIDs[0]) != nil)

        // Now create session 4 chronologically and commit a rolling summary
        let s4 = UUID()
        sessionIDs.append(s4)
        try s.start(s4, at: fixtureDate.addingTimeInterval(400), vendor: "fixture", mode: "online")
        try s.append(fixtureTurn(4), to: s4)
        try s.end(s4, at: fixtureDate.addingTimeInterval(450))
        #expect(try s.commitMemory(
            sessionID: s4,
            kind: "rolling",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "阶段4", facts: [], obsolete: []),
            at: fixtureDate.addingTimeInterval(420)
        ).committed)
        #expect(try s.memorySession(id: sessionIDs[0]) != nil)

        // Inject beforeSave failure on 4th final -> summary, facts, isSummarized, rolling deletion, and session 1 cascade deletion ALL roll back
        let countsBeforeFail = try s.tableCounts()
        let summariesBeforeFail = try s.memorySummaries()
        let factsBeforeFail = try s.memoryFacts()
        s.beforeSave = { throw TurnRecorderTests.Injected.failed }
        #expect(throws: TurnRecorderTests.Injected.self) {
            _ = try s.commitMemory(
                sessionID: s4,
                kind: "final",
                coveredTurns: 1,
                extraction: MemoryExtraction(summary: "总结4", facts: [ExtractedFact(category: "profile", key: "k4", content: "v4")], obsolete: []),
                at: fixtureDate.addingTimeInterval(450)
            )
        }
        #expect(try s.tableCounts() == countsBeforeFail)
        #expect(try s.memorySummaries() == summariesBeforeFail)
        #expect(try s.memoryFacts() == factsBeforeFail)
        #expect(try s.memorySession(id: sessionIDs[0]) != nil)
        #expect(try s.memorySession(id: s4)?.isSummarized == false)
        s.beforeSave = nil

        // Real 4th final commit -> session 1 (4th oldest summarized) is cascade-deleted; session 4's rolling is deleted; only finals 3 & 4 remain; facts preserved
        #expect(try s.commitMemory(
            sessionID: s4,
            kind: "final",
            coveredTurns: 1,
            extraction: MemoryExtraction(summary: "总结4", facts: [ExtractedFact(category: "profile", key: "k4", content: "v4")], obsolete: []),
            at: fixtureDate.addingTimeInterval(450)
        ).committed)
        #expect(try s.memorySession(id: sessionIDs[0]) == nil)
        #expect(try s.memorySession(id: sessionIDs[1]) != nil)
        #expect(try s.memorySession(id: sessionIDs[2]) != nil)
        #expect(try s.memorySession(id: s4) != nil)
        #expect(try s.memorySummaries().map(\.text).sorted() == ["总结3", "总结4"])
        #expect(try s.memoryFacts().map(\.key).sorted() == ["k1", "k4"])
    }
}

extension MemoryMaintenanceTests {
    @Test func phase1IsolationBeforeEnqueueAcrossRollingAndFinal() async throws {
        let id = UUID()
        let first = fixtureTurn(1, text: "我家的猫叫团子")
        let middle = fixtureTurn(2, text: "synthetic-pending-user")
        let last = fixtureTurn(3, text: "我刚给它喂了饭")
        let response = try JSONEncoder().encode(goodExtraction)

        enum Path { case ordinary, direct, held }
        func observe(_ path: Path) async throws -> [String] {
            let store = try MemoryStore(inMemory: true)
            let recorder = TurnRecorder(store: store, vendor: "fixture")
            let forward: @Sendable (ConversationRecordingEvent) -> Void = { recorder.enqueue($0) }
            let provider = ScriptedTextLLMProvider([.data(response), .data(response)])
            let service = MemoryMaintenance(store: store, provider: provider)
            let expected = path == .direct ? [first, middle, last] : [first, last]

            func checkStore(_ expectedTurns: [RecordedTurn]) throws {
                let turns = try store.turns(in: id).map(\.turn)
                let matches = turns == expectedTurns
                #expect(matches)
            }

            forward(.sessionStarted(id, fixtureDate))
            forward(.turnFinished(id, first))
            // 只改变中间轮的转发时机，不读取其内容或推断意图。
            var pending: ConversationRecordingEvent?
            switch path {
            case .ordinary: break
            case .direct: forward(.turnFinished(id, middle))
            case .held: pending = .turnFinished(id, middle)
            }
            try await recorder.flush()
            try checkStore(Array(expected.dropLast()))
            forward(.turnFinished(id, last))
            let rolling = try await service.maintain(sessionID: id, kind: "rolling", recorder: recorder)
            #expect(rolling.committed)
            try checkStore(expected)
            #expect(await provider.calls.count == 1)
            #expect(try store.memoryFacts().isEmpty)

            forward(.sessionEnded(id, fixtureDate))
            try await recorder.flush()
            let ended = try store.session(id)?.endedAt != nil
            try #require(ended)
            let final = try await service.maintain(sessionID: id, kind: "final", recorder: nil)
            #expect(final.committed)
            try checkStore(expected)
            #expect((pending != nil) == (path == .held))

            let facts = try store.memoryFacts()
            let preserved = facts.count == 1 && facts.first?.key == "pet"
                && facts.first?.content == "猫叫团子" && facts.first?.isObsolete == false
            #expect(preserved)
            let calls = await provider.calls
            #expect(calls.count == 2)
            let rollingFirst = calls.first?.system == MemoryMaintenance.rollingSystemPrompt
            let finalLast = calls.last?.system == MemoryMaintenance.extractionSystemPrompt
            #expect(rollingFirst)
            #expect(finalLast)
            let transcript = expected.enumerated().map { index, turn in
                "#\(index + 1) 用户（语气：calm）：\(turn.userText)\n#\(index + 1) 助手：\(turn.assistantText)"
            }.joined(separator: "\n")
            for call in calls {
                let request = call.system + call.user
                let userSeen = request.contains(middle.userText)
                let assistantSeen = request.contains(middle.assistantText)
                #expect(userSeen == (path == .direct))
                #expect(assistantSeen == (path == .direct))
                let ordered = call.user.hasSuffix(transcript)
                #expect(ordered)
            }
            return calls.map(\.user)
        }

        let ordinary = try await observe(.ordinary)
        _ = try await observe(.direct)
        let held = try await observe(.held)
        let identical = held == ordinary
        #expect(identical)
    }
}
