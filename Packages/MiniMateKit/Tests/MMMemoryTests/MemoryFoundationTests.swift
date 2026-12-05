import Foundation
import MMCore
import Testing
@testable import MMMemory

struct TokenEstimatorTests {
    @Test func countsWholeGraphemesBeforeRounding() {
        let estimator = TokenEstimator()
        for (text, expected) in [("", 0), ("abcd", 2), ("你好", 3), ("你abcd", 3),
                                 (String(repeating: " ", count: 40), 11), ("\n", 1), ("\r\n", 2), ("👩‍👩‍👦", 2)] {
            #expect(estimator.estimate(text) == expected)
        }
    }
}

@MainActor
struct MemoryStoreTests {
    @Test func stablePreviewAndRelationships() throws {
        let store = try MemoryStore(inMemory: true)
        let one = UUID(), two = UUID(), date = Date()
        for id in [one, two] {
            try store.start(id, at: date, vendor: "fixture", mode: "online")
        }
        #expect(try store.preview().count == 0)
        let turns = (1...5).map { n in
            RecordedTurn(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!,
                         startedAt: date, endedAt: date, userText: "U\(n)", userEmotion: nil,
                         assistantText: "A\(n)", assistantEmotions: [], wasInterrupted: false, answerLatencyMs: nil)
        }
        var inserted: [RecordedTurn] = []
        for n in [0, 2, 1, 4, 3] {
            let turn = turns[n]
            try store.append(turn, to: n.isMultiple(of: 2) ? one : two)
            inserted.append(turn)
            let preview = try store.preview()
            #expect(preview.count == inserted.count)
            #expect(preview.first?.id == turns[0].id)
            #expect(preview.first?.userText == "U1")
            let recent = inserted.sorted { $0.id.uuidString > $1.id.uuidString }.prefix(2).filter { $0.id != turns[0].id }
            #expect(preview.recent.map(\.id) == recent.map(\.id))
            #expect(preview.recent.map(\.assistantText) == recent.map(\.assistantText))
        }
        try store.append(turns[0], to: one)
        #expect(throws: MemoryStore.Failure.self) { try store.append(turns[0], to: two) }
        #expect(try store.turns(in: one).map(\.index) == [1, 2, 3])
        try store.end(one, at: date)
        try store.append(turns[0], to: one)
        #expect(throws: MemoryStore.Failure.self) { try store.append(sampleTurn(), to: one) }
    }
}

private func sampleTurn(id: UUID = UUID(), date: Date = Date()) -> RecordedTurn {
    RecordedTurn(id: id, startedAt: date, endedAt: date.addingTimeInterval(1), userText: "",
                 userEmotion: "happy", assistantText: "fixture", assistantEmotions: ["happy"],
                 wasInterrupted: true, answerLatencyMs: 123)
}

@MainActor
struct TurnRecorderTests {
    enum Injected: Error { case failed }

    @Test func orderedRetriesAndAdjacentSessions() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let one = UUID(), two = UUID(), date = Date(), turn = sampleTurn()
        recorder.enqueue(.sessionStarted(one, date))
        try await recorder.flush()
        store.beforeSave = { throw Injected.failed }
        recorder.enqueue(.turnFinished(one, turn))
        recorder.enqueue(.turnFinished(one, turn))
        recorder.enqueue(.sessionEnded(one, date))
        await #expect(throws: Injected.self) { try await recorder.flush() }
        #expect(try store.preview().count == 0)
        #expect(try store.session(one)?.endedAt == nil)
        var failures = 1
        store.beforeSave = {
            if failures > 0 { failures -= 1; throw Injected.failed }
        }
        recorder.enqueue(.sessionStarted(two, date))
        recorder.enqueue(.sessionEnded(two, date))
        try await recorder.flush()
        #expect(try store.turns(in: one).map(\.turn) == [turn])
        #expect(try store.turns(in: one).map(\.index) == [1])
        #expect(try store.session(one)?.endedAt == date)
        #expect(try store.session(two)?.endedAt == date)
        #expect(try store.turns(in: two).isEmpty)
    }
}

extension MemoryStoreTests {
    @Test func reopensSyntheticDatabaseRecoversAndDeletes() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "fixture.store")
        let a = UUID(), b = UUID(), closed = UUID(), date = Date(timeIntervalSince1970: 12345)
        let later = sampleTurn(date: date.addingTimeInterval(10)), earlier = sampleTurn(date: date)
        let summary = StoredSummary(id: UUID(), kind: "rolling", text: "summary", firstTurn: 1, lastTurn: 2, createdAt: date)
        let fact = StoredFact(id: UUID(), category: "event", key: "example", content: "fact", sourceSessionID: a,
                              createdAt: date, lastConfirmedAt: date, isObsolete: false)
        let before: MemoryPreview
        do {
            let store = try MemoryStore(url: url)
            for id in [a, b, closed] { try store.start(id, at: date, vendor: "fixture", mode: "online") }
            try store.append(later, to: a)
            try store.append(earlier, to: a)
            try store.insert(summary, into: a)
            try store.insert(fact)
            try store.end(closed, at: later.endedAt)
            before = try store.preview()
        }
        let store = try MemoryStore(url: url)
        #expect(try store.preview() == before)
        #expect(before.first?.userText == "")
        #expect(try store.recoverOpenSessions() == 2)
        #expect(try store.recoverOpenSessions() == 0)
        #expect(try store.session(a) == StoredSession(id: a, startedAt: date, endedAt: later.endedAt,
                                                       vendor: "fixture", mode: "online", isSummarized: false))
        #expect(try store.session(b)?.endedAt == date)
        #expect(try store.session(closed)?.endedAt == later.endedAt)
        #expect(try store.turns(in: a).map(\.turn) == [later, earlier])
        #expect(try store.summaries(in: a) == [summary])
        let other = StoredSummary(id: UUID(), kind: "final", text: "other", firstTurn: 1, lastTurn: 1, createdAt: date)
        try store.insert(other, into: b)
        try store.deleteSession(a)
        #expect(try store.preview().count == 0)
        #expect(try store.summaries(in: b) == [other])
        #expect(try store.facts() == [fact])
        try store.deleteFact(fact.id)
        #expect(try store.facts().isEmpty)
        try store.insert(fact)
        try store.clear()
        #expect(try store.session(b) == nil)
        #expect(try store.facts().isEmpty)
        store.beforePreview = { throw TurnRecorderTests.Injected.failed }
        #expect(throws: TurnRecorderTests.Injected.self) { try store.preview() }
    }
}
