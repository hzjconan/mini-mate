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
        #expect(request.user == "【已知事实】\n- [active] 活动事实\n\n【对话记录】\n#1 用户（语气：calm）：问1\n#1 助手：答1")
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
}
