import Foundation
import MMCore
import SwiftData
import Testing
@testable import MMMemory

@MainActor
struct TreasureSharedLibraryTests {
    @Test func phase5aCollectionChoicePersistsIndependentlyOfMasterSwitch() throws {
        let suite = "tests.treasure.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UserDefaultsTreasureSettingsStore(suiteName: suite)
        #expect(!first.load().isEnabled)
        #expect(first.load().allowsOnlineCollection)
        first.setEnabled(true)
        #expect(first.load().allowsOnlineCollection)
        first.setOnlineCollectionAllowed(false)
        let restarted = UserDefaultsTreasureSettingsStore(suiteName: suite)
        #expect(restarted.load().isEnabled)
        #expect(!restarted.load().allowsOnlineCollection)
        restarted.setEnabled(false)
        restarted.setEnabled(true)
        #expect(!restarted.load().allowsOnlineCollection)
        restarted.setOnlineCollectionAllowed(true)
        #expect(UserDefaultsTreasureSettingsStore(suiteName: suite).load().allowsOnlineCollection)
    }

    @Test func phase5aCollectionReadinessAndRevocation() {
        let store = InMemoryTreasureSettingsStore()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        #expect(bridge.strategyVersion == "final-c2-x-v1-40")
        func apply(available: Bool = true, ready: Bool = true) -> Bool {
            bridge.applySettings(store.load(), storeAvailable: available, providerReady: ready)
        }
        #expect(!apply())
        store.setEnabled(true)
        #expect(!apply(available: false))
        #expect(!apply(ready: false))
        #expect(apply())
        let session = UUID()
        bridge.record(.sessionStarted(session, fixtureDate), library: 0)
        #expect(bridge.isActive(session: session))
        #expect(!apply(ready: false))
        #expect(!bridge.isActive(session: session))
        #expect(apply())
        bridge.record(.sessionStarted(session, fixtureDate), library: 0)
        #expect(!bridge.isActive(session: session))
        let next = UUID()
        bridge.record(.sessionStarted(next, fixtureDate), library: 0)
        #expect(bridge.isActive(session: next))
        store.setOnlineCollectionAllowed(false)
        #expect(!apply())
        #expect(!bridge.isActive(session: next))
        store.setEnabled(false)
        #expect(!apply())
        store.setEnabled(true)
        #expect(!apply())
        #expect(!store.load().allowsOnlineCollection)
        store.setOnlineCollectionAllowed(true)
        #expect(apply())
        #expect(!bridge.isActive(session: next))
    }

    private enum Failure: Error { case injected }
    private struct Clock: MMCore.Clock {
        let now: Date
        func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
    }

    private func run(_ db: MemoryStore, _ lines: [String] = ["为什么鸡蛋不能听笑话？", "因为会笑裂。"],
                     provider: InlineProvider = InlineProvider(), enabled: Bool = true,
                     bridge: TreasureFinalBridge = TreasureFinalBridge(),
                     during: (TreasureFinalBridge, UUID) -> Void = { _, _ in }) async throws -> UUID {
        bridge.setEnabled(enabled)
        let id = UUID()
        let clock = Clock(now: fixtureDate.addingTimeInterval(30 + Double(try db.treasureLibraryVersion())))
        let maintenance = MemoryMaintenance(store: db, provider: provider, clock: clock)
        var completed: Task<MaintenanceResult, any Error>?
        let recorder = TurnRecorder(store: db, vendor: "fixture", onCommittedEvent: { event in
            if case .sessionEnded(let session, _) = event {
                completed = Task { try await bridge.finish(session: session, maintenance: maintenance) }
            }
        })
        let version = try db.treasureLibraryVersion()
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { version },
            classifyTurn: { _, _ in .ordinary }, forwardToRecorder: { event in
                bridge.record(event, library: version)
                recorder.enqueue(event)
            })
        gate.handle(.sessionStarted(id, fixtureDate))
        for (index, line) in lines.enumerated() {
            let turn = fixtureTurn(index, text: line)
            let event = TreasureListeningEvent(sessionID: id, connection: 1, turnID: turn.id,
                generation: UInt64(index + 1), time: turn.endedAt, phase: .finished(line, final: true),
                interrupted: false, exclusive: line == "排他")
            bridge.listen(event)
            gate.handle(.turnFinished(id, turn))
        }
        during(bridge, id)
        gate.handle(.sessionEnded(id, clock.now))
        try await recorder.flush()
        let task = try #require(completed)
        #expect(try await task.value.committed)
        #expect(await provider.calls.count == 1)
        return try #require(db.memorySession(id: id)?.summaries.first?.id)
    }

    @Test func multipleEventsAndWorks() async throws {
        let db = try MemoryStore(inMemory: true)
        let provider = InlineProvider(change: { $0 + "," + $0.replacingOccurrences(of: "[1,2]", with: "[3,4]") })
        let first = try await run(db, ["为什么鸡蛋不能听笑话？", "因为会笑裂。", "月亮打卡", "太阳请假"], provider: provider)
        #expect(try db.eventReferences(summary: first).count == 2)
        let second = try await run(db, during: { $0.restrict(session: $1, limit: .explicitOnly) })
        let secondRefs = try db.eventReferences(summary: second)
        #expect(secondRefs.count == 1)
        #expect(try Set(secondRefs).isSubset(of: Set(db.eventReferences(summary: first))))
        #expect(try db.eventReferences(summary: first, automatic: true).count == 1)
        #expect(try db.treasureSnapshot().items.count == 2)

        db.beforeSave = { throw Failure.injected }
        #expect(throws: Failure.self) { try db.deleteSummary(first) }
        db.beforeSave = nil
        #expect(try db.eventReferences(summary: first).count == 2)
        try db.deleteSummary(first)
        #expect(try db.treasureEventCount() == 1)
        #expect(try db.treasureSnapshot().items.count == 2)
        let id = try #require(secondRefs.first).treasureID
        db.beforeSave = { throw Failure.injected }
        #expect(throws: Failure.self) { try db.deleteTreasure(id: id, expectedLibraryVersion: nil) }
        db.beforeSave = nil
        #expect(try db.treasureEventCount() == 1)
        try db.deleteTreasure(id: id, expectedLibraryVersion: nil)
        #expect(try db.treasureEventCount() == 0)
        #expect(try db.memorySummaries().contains { $0.id == second })
    }

    @Test func noRetroactiveAuthority() async throws {
        for mode in 0...5 {
            let db = try MemoryStore(inMemory: true)
            let provider = InlineProvider()
            _ = try await run(db, provider: provider, enabled: mode != 0) { bridge, id in
                switch mode {
                case 0: bridge.setEnabled(true)
                case 1: bridge.setEnabled(false); bridge.setEnabled(true)
                case 2: bridge.restrict(session: id, limit: .disabled)
                case 3: bridge.invalidate()
                case 4: bridge.listen(.init(sessionID: id, connection: 1, turnID: UUID(), generation: 3,
                    time: fixtureDate, phase: .disconnected, interrupted: true, exclusive: true))
                default: bridge.setEnabled(false)
                }
            }
            #expect(await provider.calls.first?.2 == nil)
            #expect(try db.treasureSnapshot().items.isEmpty)
        }
    }

    @Test func onlySelectedOrdinaryTurnsAndConfirmedEvents() async throws {
        let db = try MemoryStore(inMemory: true)
        let provider = InlineProvider(change: { $0.replacingOccurrences(of: "[1,2]", with: "[1,3]") })
        let first = try await run(db, ["月亮打卡", "排他", "太阳请假"], provider: provider)
        #expect(try db.eventReferences(summary: first).count == 1)
        #expect(try db.treasureSnapshot().items.first?.body == "月亮打卡太阳请假")
        let noEvent = InlineProvider(change: { $0.replacingOccurrences(of: "mentioned\":true", with: "mentioned\":false") })
        let second = try await run(db, provider: noEvent)
        #expect(try db.eventReferences(summary: second).isEmpty)
        #expect(try db.treasureSnapshot().items.count == 2)
        _ = try await run(db, ["甲", "乙"])
        #expect(try db.eventReferences(summary: first).isEmpty)
        #expect(try db.treasureEventCount() == 1)
        #expect(try db.treasureSnapshot().items.count == 3)
        try db.clearTreasureBox()
        #expect(try db.treasureEventCount() == 0)
        #expect(try !db.memorySummaries().isEmpty)
    }

    @Test func migratesTenModelsAndReopens() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "fixture.store")
        let old = UUID(), factID = UUID()
        do {
            let schema = Schema([ConversationSession.self, Turn.self, SessionSummary.self, MemoryFact.self,
                TreasureLibraryState.self, TreasureRecord.self, TreasureDeliveryRecord.self,
                TreasureDeliverySourceLink.self, TreasurePreferenceRecord.self, TreasureInvitationRecord.self])
            let container = try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
            let context = ModelContext(container)
            let session = ConversationSession(.init(id: old, startedAt: fixtureDate, endedAt: fixtureDate,
                vendor: "fixture", mode: "online", isSummarized: true))
            context.insert(session)
            context.insert(Turn(fixtureTurn(1), index: 1, session: session))
            context.insert(SessionSummary(.init(id: UUID(), kind: "final", text: "摘要", firstTurn: 1,
                                                lastTurn: 1, createdAt: fixtureDate), session: session))
            context.insert(MemoryFact(.init(id: factID, category: "event", key: "a.b", content: "x",
                sourceSessionID: old, createdAt: fixtureDate, lastConfirmedAt: fixtureDate, isObsolete: false)))
            context.insert(TreasureRecord(id: UUID(), revision: 1, kindRaw: "joke", originRaw: "userShared",
                isExplicitlyUserOriginal: false, title: "甲", body: "甲", answer: nil, hint: nil, structureKey: "fixture",
                createdAt: fixtureDate, updatedAt: fixtureDate, lastUsedAt: nil, recallPolicyRaw: "automatic",
                policyBeforeDisableRaw: nil, sourceSessionID: old, sourceTurnIDs: [UUID()], sourceExcerpt: "甲",
                sourceVersion: 1, assessmentStrategyVersion: "fixture"))
            try context.save()
        }
        let summary: UUID
        do {
            let db = try MemoryStore(url: url)
            #expect(try db.treasureEventCount() == 0)
            #expect(try db.memoryFacts().first?.id == factID)
            #expect(try db.memorySummaries().count == 1)
            #expect(try db.treasureSnapshot().items.count == 1)
            summary = try await run(db)
        }
        let db = try MemoryStore(url: url)
        let item = try #require(db.eventReferences(summary: summary).first)
        try db.deleteFact(factID)
        #expect(try db.treasureEventCount() == 1)
        _ = try db.updateTreasureRecallPolicy(id: item.treasureID, policy: .disabled, expectedLibraryVersion: nil, at: fixtureDate)
        #expect(try db.eventReferences(summary: summary).isEmpty)
        #expect(try db.treasureEventCount() == 0)
        try db.clear()
        #expect(try db.treasureSnapshot().items.isEmpty)
    }

    @Test func noArchiveLinksOrStaleRevisions() async throws {
        let db = try MemoryStore(inMemory: true)
        let summary = try await run(db)
        let ref = try #require(db.eventReferences(summary: summary).first)
        #expect(try db.eventReferences(summary: summary, strategy: "changed").isEmpty)
        let archive = try db.exportArchive(now: fixtureDate)
        let payload = try JSONEncoder().encode(archive)
        #expect(!String(decoding: payload, as: UTF8.self).contains(ref.treasureID.uuidString))
        let other = try MemoryStore(inMemory: true)
        _ = try other.importArchive(archive, at: fixtureDate)
        #expect(try other.memorySummaries().count == 1)
        #expect(try other.treasureEventCount() == 0)
        let correction = TreasureSaveRequest(kind: .joke, title: "更正", body: "新句",
            sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: "新句",
            assessmentStrategyVersion: TreasureFinalBridge.strategy, correctionTargetID: ref.treasureID)
        _ = try db.saveTreasure(correction, expectedLibraryVersion: nil, at: fixtureDate)
        #expect(try db.context.fetchCount(FetchDescriptor<TreasureEventLink>()) == 0)
        #expect(try db.memorySummaries().contains { $0.id == summary })
        let next = try await run(db, ["甲", "乙"])
        let session = try #require(db.memorySummaries().first { $0.id == next }?.sessionID)
        try db.deleteSession(session)
        #expect(try db.context.fetchCount(FetchDescriptor<TreasureEventLink>()) == 0)
        #expect(try db.treasureSnapshot().items.count == 2)
        _ = try await run(db, ["丙", "丁"])
        #expect(try db.treasureEventCount() == 1)
        try db.clear()
        #expect(try db.context.fetchCount(FetchDescriptor<TreasureEventLink>()) == 0)
        #expect(try db.memorySummaries().isEmpty)
        #expect(try db.treasureSnapshot().items.isEmpty)
    }

    @Test func batchIsAtomic() async throws {
        for mode in 0...3 {
            let db = try MemoryStore(inMemory: true)
            let provider = InlineProvider(change: { first in
                var second = first.replacingOccurrences(of: "[1,2]", with: mode == 0 ? "[2,3]" : "[3,4]")
                if mode == 1 { second = second.replacingOccurrences(of: "withdrawn\":false", with: "withdrawn\":true") }
                return first + "," + second
            })
            _ = try await run(db, ["甲","乙","丙","丁"], provider: provider) { bridge, _ in
                if mode >= 2 {
                    db.beforeSave = {
                        if try db.context.fetchCount(FetchDescriptor<TreasureEventLink>()) > 0 {
                            if mode == 2 { bridge.invalidate() } else { throw Failure.injected }
                        }
                    }
                }
            }
            db.beforeSave = nil
            #expect(try db.memorySummaries().count == 1)
            #expect(try db.context.fetchCount(FetchDescriptor<TreasureEventLink>()) == 0)
            #expect(try db.treasureSnapshot().items.isEmpty)
            #expect(try db.treasureLibraryVersion() == 0)
        }
    }

    @Test func bridgeDropsEmptyAndIgnoresLateStatus() async throws {
        let bridge = TreasureFinalBridge()
        bridge.setEnabled(true)
        let first = UUID(), second = UUID()
        bridge.record(.sessionStarted(first, fixtureDate), library: 0)
        bridge.record(.sessionEnded(first, fixtureDate), library: 0)
        #expect(bridge.status == "无普通对话，未整理")
        #expect(bridge.retainedSessionCount == 0)
        bridge.record(.sessionStarted(first, fixtureDate), library: 0)
        bridge.record(.sessionStarted(second, fixtureDate), library: 0)
        bridge.restrict(session: first, limit: .disabled)
        #expect(bridge.status == "等待会话结束")
    }

    @Test func bridgeCleanupForSkippedAndSupersededFinal() async throws {
        let bridge = TreasureFinalBridge(), newer = UUID(), db = try MemoryStore(inMemory: true)
        let provider = InlineProvider(hook: { bridge.record(.sessionStarted(newer, fixtureDate), library: 0) })
        _ = try await run(db, provider: provider, bridge: bridge)
        #expect(bridge.status == "等待会话结束")
        #expect(bridge.retainedSessionCount == 1)
        let turn = fixtureTurn(1)
        bridge.listen(.init(sessionID: newer, connection: 1, turnID: turn.id, generation: 1, time: turn.endedAt,
                            phase: .finished(turn.userText, final: true), interrupted: false, exclusive: false))
        bridge.record(.turnFinished(newer, turn), library: 0)
        bridge.record(.sessionEnded(newer, fixtureDate), library: 0)
        bridge.skip(session: newer)
        #expect(bridge.status == "未进行会话整理")
        #expect(bridge.retainedSessionCount == 0)
        let item = try #require(db.treasureSnapshot().items.first)
        _ = try db.updateTreasureRecallPolicy(id: item.id, policy: .disabled, expectedLibraryVersion: nil, at: fixtureDate)
        _ = try await run(db, bridge: bridge)
        #expect(bridge.status.contains("未恢复"))
        #expect(try db.treasureSnapshot().items.first?.recallPolicy == .disabled)
    }
}

// Freeze the stored properties from 5B, before the optional index existed.
private enum BeforeLookup {
    @Model final class TreasureRecord {
        @Attribute(.unique) var id: UUID
        var revision = 1
        var kindRaw = "story"
        var originRaw = "userShared"
        var isExplicitlyUserOriginal = false
        var title = "旧故事"
        var body = "企鹅去了海边。"
        var answer: String?
        var hint: String?
        var structureKey = "legacy"
        var createdAt: Date
        var updatedAt: Date
        var lastUsedAt: Date?
        var recallPolicyRaw = "explicitOnly"
        var policyBeforeDisableRaw: String?
        var sourceSessionID: UUID?
        var sourceTurnIDs: [UUID]
        var sourceExcerpt = "企鹅去了海边。"
        var sourceVersion = 1
        var assessmentStrategyVersion = "fixture"
        var isUserLiked = false
        var isCherished = false
        var sharedReferenceCount = 0
        var sharedReferenceSessionIDs: [UUID] = []
        var lastSharedReferenceSessionID: UUID?
        var mutualJoyfulInteractionCount = 0
        var lastInteractionAt: Date?
        var lastChallengeChallengerRaw: String?
        var lastChallengeGuessedCorrectly: Bool?
        var lastChallengeRecordedAt: Date?

        init(id: UUID, date: Date) {
            self.id = id
            createdAt = date
            updatedAt = date
            sourceSessionID = UUID()
            sourceTurnIDs = [UUID()]
        }
    }
}

extension TreasureSharedLibraryTests {
    @Test func phase5cUpgradeWithoutLookupField() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "previous.store")
        let id = UUID()
        do {
            let schema = Schema([ConversationSession.self, Turn.self, SessionSummary.self, MemoryFact.self,
                TreasureLibraryState.self, BeforeLookup.TreasureRecord.self, TreasureDeliveryRecord.self,
                TreasureDeliverySourceLink.self, TreasurePreferenceRecord.self, TreasureInvitationRecord.self,
                TreasureEventLink.self])
            let container = try ModelContainer(for: schema, configurations: [
                ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
            let context = ModelContext(container)
            context.insert(BeforeLookup.TreasureRecord(id: id, date: fixtureDate))
            try context.save()
        }
        for _ in 0..<2 {
            let store = try MemoryStore(url: url)
            let item = try #require(store.treasureSnapshot().items.first)
            #expect(item.id == id && item.revision == 1 && item.createdAt == fixtureDate)
            #expect(item.body == "企鹅去了海边。" && item.recallPolicy == .explicitOnly)
            #expect(item.lookupSubject == nil)
        }
    }
}
