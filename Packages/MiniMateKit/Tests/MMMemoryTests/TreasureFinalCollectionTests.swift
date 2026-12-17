import Foundation
import os
import MMCore
import Testing
@testable import MMMemory

private struct FixedClock: MMCore.Clock {
    let time: OSAllocatedUnfairLock<Date>
    init(now: Date) { time = .init(initialState: now) }
    var now: Date { time.withLock { $0 } }
    func advance() { time.withLock { $0.addTimeInterval(10) } }
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: duration) }
}

actor InlineProvider: TreasureFinalProvider {
    var calls: [(String, String, TextLLMJSONSchema?)] = []
    let firstInvalid: Bool
    let envelope: @Sendable (String) -> String
    let change: @Sendable (String) -> String
    let hook: @MainActor @Sendable () async throws -> Void
    init(firstInvalid: Bool = false, change: @escaping @Sendable (String) -> String = { $0 },
         envelope: @escaping @Sendable (String) -> String = { $0 },
         hook: @escaping @MainActor @Sendable () async throws -> Void = {}) {
        self.firstInvalid = firstInvalid
        self.envelope = envelope
        self.change = change
        self.hook = hook
    }
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
    }
    func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
        calls.append((system, user, responseSchema))
        try await hook()
        if firstInvalid && calls.count == 1 { return Data("{}".utf8) }
        let token = system.components(separatedBy: "shareToken=").last?.prefix(36) ?? ""
        let share = change(#"{"mentioned":true,"token":"\#(token)","kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[1,2],"hint":[],"answer":[]}"#)
        let payload = share.first == "{" ? "[" + share + "]" : share
        let field = share.isEmpty ? "" : ",\"share\":" + payload
        return Data(envelope(#"{"summary":"一次分享","facts":[],"obsolete":[]\#(field)}"#).utf8)
    }
}

@MainActor
struct TreasureFinalCollectionTests {
    @MainActor private final class Fixture {
        let store: MemoryStore
        let session = UUID()
        let turns: [RecordedTurn]
        let clock: FixedClock
        var state: TreasureCollectionGuardState?
        var events: [TreasureListeningEvent]
        init(_ lines: [String] = ["为什么鸡蛋不能听笑话？", "因为会笑裂。"], store: MemoryStore? = nil,
             limit: RecallPolicy = .automatic, interrupted: Bool = false) throws {
            let db = try store ?? MemoryStore(inMemory: true)
            self.store = db
            clock = FixedClock(now: fixtureDate.addingTimeInterval(5 + Double(try db.treasureLibraryVersion())))
            let id = session
            try db.start(id, at: fixtureDate, vendor: "fixture", mode: "online")
            turns = lines.enumerated().map { index, line in
                let start = fixtureDate.addingTimeInterval(Double(index))
                return RecordedTurn(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(0.5),
                    userText: line, userEmotion: nil, assistantText: "是怕摔吗？", assistantEmotions: [],
                    wasInterrupted: interrupted, answerLatencyMs: nil)
            }
            for turn in turns { try db.append(turn, to: id) }
            try db.end(id, at: clock.now)
            state = .init(isFeatureEnabled: true, userLimit: limit, versionStamp: .init(sessionOrBatchID: UUID(),
                operationGeneration: 1, libraryVersion: try db.treasureLibraryVersion(), strategyVersion: "fixture"))
            events = turns.enumerated().map { Self.event($0.element, session: id, generation: UInt64($0.offset + 4)) }
        }
        static func event(_ turn: RecordedTurn, session: UUID, generation: UInt64 = 4, final: Bool = true, interrupted: Bool = false,
                          allowed: Bool = true) -> TreasureListeningEvent {
            .init(sessionID: session, connection: 1, turnID: turn.id, generation: generation, time: turn.endedAt.addingTimeInterval(-0.01),
                  phase: .finished(turn.userText, final: final), interrupted: interrupted, exclusive: false, canCollect: allowed)
        }
        func permit() -> TreasureFinalCollection {
            .init(session: session, approved: events, state: state!, deadline: clock.now.addingTimeInterval(10),
                  current: { self.state })
        }
        func service(_ provider: InlineProvider) -> MemoryMaintenance {
            .init(store: store, provider: provider, clock: clock)
        }
        func run(_ provider: InlineProvider = InlineProvider()) async throws -> TreasureFinalCollection.Stage {
            let permit = permit()
            let result = try await service(provider).maintainFinal(sessionID: session, recorder: nil, collection: permit)
            #expect(result.committed)
            #expect(try store.memorySession(id: session)?.isSummarized == true)
            #expect(await provider.calls.count == 1)
            return permit.stage
        }
    }

    @Test func inlineUserFinals() async throws {
        for lines in [["为什么鸡蛋不能听笑话？", "因为会笑裂。"], ["月亮今天打卡", "太阳替它请了假"]] {
            let f = try Fixture(lines, limit: .explicitOnly), provider = InlineProvider()
            #expect(try await f.run(provider) == .created)
            let call = try #require(await provider.calls.first)
            let schema = try #require(call.2)
            #expect(schema.strict)
            let root = try #require(JSONSerialization.jsonObject(with: schema.schemaJSONData) as? [String: Any])
            #expect(root["required"] as? [String] == ["summary","facts","obsolete","share"])
            #expect(call.1 == MemoryMaintenance.request(turns: f.turns, facts: [], rolling: false).user)
            let item = try #require(f.store.treasureSnapshot().items.first)
            #expect(item.body == lines.joined())
            #expect(item.sourceExcerpt == item.body)
            #expect(item.sourceTurnIDs == f.turns.map(\.id))
            #expect(item.recallPolicy == .explicitOnly)
            let retry = f.permit()
            _ = try await f.service(provider).maintainFinal(sessionID: f.session, recorder: nil, collection: retry)
            #expect(await provider.calls.count == 1)
        }
    }

    @Test func refusedOrMalformed() async throws {
        for (from, to) in [("user","assistant"), ("true","false"), ("safe","unknown"), ("false","true"),
                           (#""withdrawn":false"#,#""withdrawn":true"#),
                           (#""refused":false"#,#""refused":true"#),
                           ("[1,2]","[2,1]"), ("[1,2]","[1,1]"), ("[1,2]","[1,3]"), ("automatic","disabled"),
                           ("token","bad"), ("{","{\"extra\":1,"), ("joke","riddle"), ("joke","other"),
                           ("",""), ("","null"), ("","true"),
                           (#""withdrawn":false"#,#""withdrawn":false,"withdrawn":true"#),
                           (#""withdrawn":false"#,#""withdrawn":true,"withdrawn":false"#)] {
            let f = try Fixture()
            let provider = InlineProvider(change: { from.isEmpty ? to : $0.replacingOccurrences(of: from, with: to) })
            #expect(try await f.run(provider) == .rejected)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }
    @Test func nonAdjacentAndPuzzle() async throws {
        let f = try Fixture(["开场", "牙齿多却不吃饭", "猜猜", "在梳妆台", "梳子"])
        f.events = [f.events[1], f.events[3], f.events[4]]
        let provider = InlineProvider(change: {
            $0.replacingOccurrences(of: "joke", with: "riddle")
                .replacingOccurrences(of: "automatic", with: "explicitOnly")
                .replacingOccurrences(of: "[1,2]", with: "[2]")
                .replacingOccurrences(of: "\"hint\":[]", with: "\"hint\":[4]")
                .replacingOccurrences(of: "\"answer\":[]", with: "\"answer\":[5]")
        })
        #expect(try await f.run(provider) == .created)
        let item = try #require(f.store.treasureSnapshot().items.first)
        #expect(item.body == "牙齿多却不吃饭")
        #expect(item.hint == "在梳妆台")
        #expect(item.answer == "梳子")
        #expect(item.recallPolicy == .explicitOnly)
        #expect(item.sourceTurnIDs == f.events.map(\.turnID))
    }

    @Test func onlyApprovedFinals() async throws {
        for index in 0...7 {
            let f = try Fixture(), provider = InlineProvider()
            switch index {
            case 0: f.events[0] = Fixture.event(f.turns[0], session: UUID())
            case 1: f.events[0] = Fixture.event(f.turns[0], session: f.session, final: false)
            case 2: f.events[0] = Fixture.event(f.turns[0], session: f.session, interrupted: true)
            case 3: f.events[0] = Fixture.event(f.turns[0], session: f.session, allowed: false)
            case 4: f.events[0] = Fixture.event(f.turns[0], session: f.session, generation: 6)
            case 5: f.events.reverse()
            case 6: f.events[1] = f.events[0]
            default: f.events.removeLast()
            }
            let stage = try await f.run(provider)
            #expect(stage == (index == 7 ? .rejected : .invalidated))
            #expect(try f.store.treasureSnapshot().items.isEmpty)
            if index < 7 { #expect(await provider.calls.first?.2 == nil) }
        }
    }

    @Test func staleOrRevoked() async throws {
        for index in 0...4 {
            let f = try Fixture()
            let permit = f.permit()
            let provider = InlineProvider(hook: {
                switch index {
                case 0: try f.store.clearTreasureBox()
                case 1: f.state = nil
                case 2: permit.revoke()
                case 3: f.clock.advance()
                default: f.state = .init(isFeatureEnabled: false, versionStamp: f.state!.versionStamp)
                }
            })
            let result = try await f.service(provider).maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
            #expect(result.committed)
            #expect(permit.stage == .invalidated)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
            #expect(await provider.calls.count == 1)
        }
    }

    @Test func ordinaryPathsAndRetry() async throws {
        let f = try Fixture(), provider = InlineProvider(), service = f.service(provider)
        _ = try await service.maintain(sessionID: f.session, kind: "rolling", recorder: nil)
        #expect(await service.recoverPending().committed == 1)
        let calls = await provider.calls
        #expect(calls.count == 2)
        #expect(calls.allSatisfy { $0.2 == nil && !$0.0.contains("shareToken") })
        #expect(try f.store.treasureSnapshot().items.isEmpty)

        let other = try Fixture(), retry = InlineProvider(firstInvalid: true)
        _ = try await other.service(retry).maintainFinal(sessionID: other.session, recorder: nil, collection: other.permit())
        let attempts = await retry.calls
        #expect(attempts.count == 2)
        #expect(attempts.first?.2 != nil)
        #expect(attempts.last?.2 == nil)
        #expect(try other.store.treasureSnapshot().items.isEmpty)

        let old = try Fixture(), legacy = ScriptedTextLLMProvider([.data(try JSONEncoder().encode(goodExtraction))])
        _ = try await MemoryMaintenance(store: old.store, provider: legacy)
            .maintainFinal(sessionID: old.session, recorder: nil, collection: old.permit())
        #expect(await legacy.calls.first?.system == MemoryMaintenance.extractionSystemPrompt)
    }

    @Test func independentWriteFailure() async throws {
        let f = try Fixture()
        var calls = 0
        f.store.beforeSave = {
            calls += 1
            if calls == 2 { throw TurnRecorderTests.Injected.failed }
        }
        #expect(try await f.run() == .writeFailed)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
        #expect(try f.store.memorySummaries().count == 1)
    }

    @Test func exactIdentityAndControls() async throws {
        let lines = ["更正，别收藏。", "第二句。"]
        let f = try Fixture(lines, limit: .explicitOnly)
        #expect(try await f.run() == .created)
        let item = try #require(f.store.treasureSnapshot().items.first)
        let repeatWork = try Fixture(lines, store: f.store)
        #expect(try await repeatWork.run() == .duplicate)
        #expect(try f.store.treasureSnapshot().items.first?.recallPolicy == .explicitOnly)
        _ = try f.store.updateTreasureRecallPolicy(id: item.id, policy: .disabled, expectedLibraryVersion: nil, at: fixtureDate)
        let disabled = try Fixture(["更正 别收藏", "第二句"], store: f.store)
        #expect(try await disabled.run() == .duplicate)
        #expect(try f.store.treasureSnapshot().items.count == 1)
        let stored = try #require(f.store.treasureSnapshot().items.first)
        #expect(stored.id == item.id && stored.revision == item.revision && stored.recallPolicy == .disabled)
        #expect(stored.sourceSessionID == f.session)

        let prefix = String(repeating: "一", count: 32)
        let first = try Fixture([prefix, "啊"], store: f.store)
        #expect(try await first.run() == .created)
        let second = try Fixture([prefix, "哦"], store: f.store)
        #expect(try await second.run() == .created)
        #expect(try f.store.treasureSnapshot().items.count == 3)
    }

    @MainActor private final class Pause {
        var pending: CheckedContinuation<Void, Never>?
        func wait() async { await withCheckedContinuation { pending = $0 } }
        func resume() { pending?.resume(); pending = nil }
        func requirePending() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while pending == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(2))
            }
            try #require(pending != nil)
        }
    }

    @Test(.timeLimit(.minutes(1))) func cancelledOwnerDoesNotHandOffToMergedWaiter() async throws {
        let f = try Fixture(), pause = Pause()
        let provider = InlineProvider(hook: { await pause.wait() })
        let service = f.service(provider), owner = f.permit(), second = f.permit()
        let task = Task { try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: owner) }
        defer { task.cancel(); pause.resume() }
        try await pause.requirePending()
        let merged = Task { try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: second) }
        await Task.yield()
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        pause.resume()
        #expect(try await merged.value.committed)
        #expect(second.stage == .skipped)
        #expect(await provider.calls.count == 1)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }

    @Test func revokeImmediatelyBeforeSave() async throws {
        for duplicate in [false, true] {
            for expire in [false, true] {
                let db = try MemoryStore(inMemory: true)
                if duplicate {
                    let seed = try Fixture(store: db)
                    #expect(try await seed.run() == .created)
                }
                let f = try Fixture(store: db, limit: .explicitOnly)
                let before = try db.treasureSnapshot()
                let permit = f.permit(), provider = InlineProvider()
                let clock = f.clock
                var writes = 0
                db.beforeSave = {
                    writes += 1
                    if writes == 2 {
                        if expire { clock.advance() } else { permit.revoke() }
                    }
                }
                let result = try await f.service(provider).maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
                #expect(result.committed && writes == 2)
                #expect(try db.memorySession(id: f.session)?.isSummarized == true)
                #expect(await provider.calls.count == 1)
                #expect(permit.stage == .invalidated)
                let after = try db.treasureSnapshot()
                #expect(after.libraryVersion == before.libraryVersion)
                #expect(after.items.count == before.items.count)
                #expect(after.items.first?.recallPolicy == before.items.first?.recallPolicy)
            }
        }
    }

    @Test func strictEnvelopeOnlyForCollection() async throws {
        let valid = #"{"category":"event","key":"a.b","content":"x"}"#
        for (from, to) in [
            ("x", "x"),
            (#""x""#, #""x","extra":true"#),
            ("event", "Event"),
            ("a.b", ""),
            (#""x""#, #""""#),
            (#""obsolete":[]"#, #""obsolete":[""]"#),
            (#""obsolete":[]"#, #""obsolete":[],"extra":true"#),
            ("一次分享", String(repeating: " ", count: 200) + "一次分享")
        ] {
            let f = try Fixture()
            let provider = InlineProvider(envelope: { envelope in
                envelope.replacingOccurrences(of: #""facts":[]"#, with: #""facts":[\#(valid)]"#)
                    .replacingOccurrences(of: from, with: to)
            })
            let stage = try await f.run(provider)
            if from == to {
                #expect(stage == .created)
                #expect(try f.store.memoryFacts().count == 1)
            } else {
                #expect(stage == .rejected)
                #expect(try f.store.treasureSnapshot().items.isEmpty)
            }
        }
    }

    @Test func preserveExactUppercaseHint() async throws {
        let f = try Fixture(["谜面", "ABC 提示", "谜底"])
        let provider = InlineProvider(change: {
            $0.replacingOccurrences(of: "joke", with: "riddle")
                .replacingOccurrences(of: "[1,2]", with: "[1]")
                .replacingOccurrences(of: #""hint":[]"#, with: #""hint":[2]"#)
                .replacingOccurrences(of: #""answer":[]"#, with: #""answer":[3]"#)
        })
        #expect(try await f.run(provider) == .created)
        #expect(try f.store.treasureSnapshot().items.first?.hint == "ABC 提示")
    }
}

extension TreasureFinalCollectionTests {
    private actor SplitProvider: TreasureFinalProvider {
        var calls: [(String, String, TextLLMJSONSchema?)] = []
        let score: String
        let share: String
        let hook: @MainActor @Sendable () async throws -> Void
        init(_ score: String = "40", share: String = "null",
             hook: @escaping @MainActor @Sendable () async throws -> Void = {}) {
            self.score = score
            self.share = share
            self.hook = hook
        }
        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
        }
        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
            calls.append((system, user, responseSchema))
            if calls.count == 1 || responseSchema == nil {
                return Data(#"{"summary":"一次分享","facts":[],"obsolete":[],"treasureProbability":\#(score)}"#.utf8)
            }
            try await hook()
            return Data(#"{"share":\#(share)}"#.utf8)
        }
    }

    private func split(_ f: Fixture, _ provider: SplitProvider) async throws -> TreasureFinalCollection.Stage {
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        let result = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        #expect(result.committed)
        #expect(try f.store.memorySession(id: f.session)?.isSummarized == true)
        return permit.stage
    }

    private static let egg = #"[{"kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":4,"quote":"为什么鸡蛋不能听笑话？"},{"turn":5,"quote":"因为会笑裂。"}],"hint":[],"answer":[]}]"#

    @Test func independentMixedFinal() async throws {
        let history = try Fixture(["历史记录哨兵"])
        _ = try history.store.commitMemory(sessionID: history.session, kind: "final", coveredTurns: 1,
            extraction: .init(summary: "历史摘要哨兵", facts: [.init(category: "other", key: "test.fact", content: "已知事实哨兵")],
                              obsolete: []), at: fixtureDate)
        let f = try Fixture(["今天下雨", "明天出门", "讲个笑话", "为什么鸡蛋不能听笑话？", "因为会笑裂。"], store: history.store)
        let provider = SplitProvider(share: Self.egg)
        #expect(try await split(f, provider) == .created)
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(calls.allSatisfy { $0.2?.strict == true })
        #expect(calls[0].0.contains("treasureProbability"))
        #expect(!calls[0].0.contains("shareToken"))
        #expect(calls[0].1.contains("已知事实哨兵") && calls[0].1.contains("是怕摔吗？"))
        let user = calls[1].1
        let lines = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [[String: Any]])
        try #require(lines.count == f.turns.count)
        for (index, line) in lines.enumerated() {
            #expect(Set(line.keys) == ["turn", "text"])
            #expect(line["turn"] as? Int == index + 1)
            #expect(line["text"] as? String == f.turns[index].userText)
        }
        for sentinel in ["历史记录哨兵", "历史摘要哨兵", "已知事实哨兵", "是怕摔吗？", "一次分享"] {
            #expect(!user.contains(sentinel) && !calls[1].0.contains(sentinel))
        }
        #expect(f.turns.allSatisfy { user.contains($0.userText) && !user.contains($0.id.uuidString) })
        #expect(!user.contains("怕摔") && !user.contains("已知事实") && !user.contains("一次分享"))
        let item = try #require(f.store.treasureSnapshot().items.first)
        #expect(item.body == "为什么鸡蛋不能听笑话？因为会笑裂。")
        #expect(item.sourceExcerpt == item.body)
        #expect(item.sourceTurnIDs == f.turns.suffix(2).map(\.id))
        let summary = try #require(f.store.memorySession(id: f.session)?.summaries.first)
        #expect(try f.store.eventReferences(summary: summary.id, strategy: "fixture").isEmpty)
    }
}

extension TreasureFinalCollectionTests {
    private static let one = #"[{"kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"月亮打卡太阳请假"}],"hint":[],"answer":[]}]"#

    @Test func phase5bColdStartFromRollingUsesStoredTurnsOnlyOnce() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "cold.store")
        let id = UUID(), turn = fixtureTurn(0, text: "月亮打卡太阳请假")
        do {
            let db = try MemoryStore(url: url)
            try db.start(id, at: fixtureDate, vendor: "fixture", mode: "online")
            try db.append(turn, to: id)
            _ = try db.commitMemory(sessionID: id, kind: "rolling", coveredTurns: 1,
                extraction: .init(summary: "滚动摘要哨兵", facts: [], obsolete: []), at: fixtureDate)
        }
        let db = try MemoryStore(url: url)
        #expect(try db.recoverOpenSessions() == 1)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.registerColdStart(try db.pendingMemorySessionIDs())
        // 新实时会话可以先于恢复任务开始，不能顶掉独立的冷启动许可。
        bridge.record(.sessionStarted(UUID(), fixtureDate), library: try db.treasureLibraryVersion())
        let provider = SplitProvider(share: Self.one)
        let service = MemoryMaintenance(store: db, provider: provider)
        #expect(await service.recoverPending(collectionBridge: bridge).committed == 1)
        #expect(await service.recoverPending(collectionBridge: bridge).attempted == 0)
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(calls[0].0.contains("treasureProbability"))
        #expect(!calls[1].1.contains(turn.assistantText))
        #expect(!calls[1].1.contains("滚动摘要哨兵"))
        let snapshot = try db.treasureSnapshot()
        try #require(snapshot.items.count == 1)
        let item = snapshot.items[0]
        #expect(item.recallPolicy == .explicitOnly)
        #expect(item.sourceSessionID == id && item.sourceTurnIDs == [turn.id])
        #expect(item.body == turn.userText)
        #expect(!item.isEligibleForAutomaticRecall(currentStrategyVersion: bridge.strategyVersion))
    }

    @Test(arguments: ["masterOff", "off", "reopen", "late", "low", "interrupted", "tooMany",
                      "revoked", "unsafe", "disabled", "stale", "wrongQuote", "cleared"])
    func phase5bColdRecoveryBoundaries(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        if scenario == "disabled" {
            let initial = try Fixture(["月亮打卡太阳请假"], store: db)
            #expect(try await split(initial, SplitProvider(share: Self.one)) == .created)
            let old = try #require(db.treasureSnapshot().items.first)
            _ = try db.updateTreasureRecallPolicy(id: old.id, policy: .disabled,
                                                  expectedLibraryVersion: nil, at: fixtureDate)
        }
        let f = try Fixture(Array(repeating: "月亮打卡太阳请假", count: scenario == "tooMany" ? 13 : 1),
                            store: db, interrupted: scenario == "interrupted")
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        _ = bridge.applySettings(.init(isEnabled: scenario != "masterOff", allowsOnlineCollection: scenario != "off"),
                                 storeAvailable: true, providerReady: true)
        bridge.registerColdStart(scenario == "late" ? [] : [f.session])
        if scenario == "reopen" {
            bridge.setEnabled(false)
            bridge.setEnabled(true)
        }
        let proposal = switch scenario {
        case "unsafe": Self.one.replacingOccurrences(of: "safe", with: "unsafe")
        case "wrongQuote": Self.one.replacingOccurrences(of: "月亮", with: "月球")
        default: Self.one
        }
        let provider = SplitProvider(scenario == "low" ? "39" : "40", share: proposal) {
            if scenario == "revoked" {
                bridge.setEnabled(false)
                bridge.setEnabled(true)
            } else if scenario == "stale" {
                _ = try db.saveTreasureInvitationState(.init(isAllowed: false), expectedLibraryVersion: nil)
            } else if scenario == "cleared" {
                bridge.invalidate()
                try db.clearTreasureBox()
            }
        }
        let service = MemoryMaintenance(store: db, provider: provider)
        #expect(await service.recoverPending(collectionBridge: bridge).committed == 1)
        #expect(try db.memorySession(id: f.session)?.isSummarized == true)
        let calls = await provider.calls
        let second = ["unsafe", "revoked", "disabled", "stale", "wrongQuote", "cleared"].contains(scenario)
        #expect(calls.count == (second ? 2 : 1))
        #expect(calls.first?.0.contains("treasureProbability") == (second || scenario == "low"))
        let items = try db.treasureSnapshot().items
        #expect(items.map(\.recallPolicy) == (scenario == "disabled" ? [.disabled] : []))
    }

    @Test func phase5bRecoverySkipsImportedAndCompletedSessions() async throws {
        let db = try MemoryStore(inMemory: true)
        let old = try Fixture(["月亮打卡太阳请假"], store: db)
        _ = try db.commitMemory(sessionID: old.session, kind: "final", coveredTurns: 1,
                                extraction: .init(summary: "已完成", facts: [], obsolete: []), at: fixtureDate)
        let id = UUID()
        try db.start(id, at: fixtureDate, vendor: "fixture", mode: "imported")
        try db.append(fixtureTurn(1, text: "月亮打卡太阳请假"), to: id)
        try db.end(id, at: fixtureDate)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.registerColdStart([id, old.session])
        let provider = SplitProvider(share: Self.one)
        let result = await MemoryMaintenance(store: db, provider: provider).recoverPending(collectionBridge: bridge)
        #expect(result.attempted == 1)
        let calls = await provider.calls
        #expect(calls.count == 1 && calls.first?.2 == nil)
        #expect(try db.treasureSnapshot().items.isEmpty)
    }

    @Test func independentScoreAndRevocation() async throws {
        for score in ["39", "-1", "101", "true", "null", "40.5", #""40""#, #"40,"treasureProbability":100"#] {
            let f = try Fixture()
            let provider = SplitProvider(score)
            #expect(try await split(f, provider) == (score == "39" ? .lowScore : .invalidScore))
            #expect(await provider.calls.count == 1)
        }
        let missing = try Fixture()
        missing.events = []
        let denied = SplitProvider()
        #expect(try await split(missing, denied) == .invalidated)
        #expect(await denied.calls.count == 1)
        #expect(await denied.calls.first?.2 == nil)
        for action in 0...4 {
            let f = try Fixture(["月亮打卡，太阳请假。"])
            let provider = SplitProvider(share: action == 4 ? "null" : Self.one) {
                switch action {
                case 0: f.state = nil
                case 1: f.clock.advance()
                case 2: throw TextLLMError.timedOut
                case 3: throw TextLLMError.unavailable
                default: break
                }
            }
            let expected: TreasureFinalCollection.Stage = action == 4 ? .noProposal : action < 2 ? .invalidated : .extractionFailed
            #expect(try await split(f, provider) == expected)
            #expect(await provider.calls.count == 2)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }

    @Test func independentSliceAndCorrection() async throws {
        let f = try Fixture(["给你讲一个，月亮打卡，太阳请假。好笑吗"], limit: .explicitOnly)
        #expect(try await split(f, SplitProvider(share: Self.one)) == .created)
        let retry = try Fixture(["月亮打卡，太阳请假。"], store: f.store)
        #expect(try await split(retry, SplitProvider(share: Self.one)) == .duplicate)
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == 1)
        #expect(items.first?.body == "月亮打卡，太阳请假。")
        #expect(items.first?.recallPolicy == .explicitOnly)
        let puzzle = try Fixture(["猜猜，牙齿多却不吃饭，提示在桌上", "答案是锯子", "不对，应该是梳子"])
        let reply = #"[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"explicitOnly","body":[{"turn":1,"quote":"牙齿多却不吃饭"}],"hint":[{"turn":1,"quote":"在桌上"}],"answer":[{"turn":3,"quote":"梳子"}]}]"#
        #expect(try await split(puzzle, SplitProvider(share: reply)) == .created)
        let item = try #require(puzzle.store.treasureSnapshot().items.first)
        #expect(item.answer == "梳子")
        #expect(item.hint == "在桌上")
        #expect(item.sourceExcerpt == "牙齿多却不吃饭在桌上梳子")
        #expect(item.sourceTurnIDs == [puzzle.turns[0].id, puzzle.turns[2].id])
        #expect(item.recallPolicy == .explicitOnly)
    }

    @Test(arguments: ["limit", "refused", "withdrawn"])
    func independentWorkDisableAndRestore(field: String) async throws {
        let disabled = field == "limit" ? Self.one.replacingOccurrences(of: "automatic", with: "disabled") :
            Self.one.replacingOccurrences(of: "\"\(field)\":false", with: "\"\(field)\":true")
        let lines = ["月亮打卡太阳请假。"]
        for previous in [nil, RecallPolicy.automatic, .explicitOnly] {
            let store = try MemoryStore(inMemory: true)
            if let previous {
                let original = try Fixture(lines, store: store)
                #expect(try await split(original, SplitProvider(share: Self.one.replacingOccurrences(
                    of: "automatic", with: previous.rawValue))) == .created)
            }
            let initial = try store.treasureSnapshot().items.first
            if let initial {
                try store.saveTreasureInvitationState(.init(isAllowed: true, lastSpokenAt: fixtureDate,
                    lastSpokenLocalDay: nil, pendingTreasureID: initial.id,
                    pendingExpiresAt: fixtureDate.addingTimeInterval(300), isConsumed: false), expectedLibraryVersion: nil)
            }
            for (index, share) in [disabled, Self.one].enumerated() {
                let f = try Fixture(lines, store: store)
                let result = try await split(f, SplitProvider(share: share))
                #expect(result == (index == 0 && initial == nil ? .created : .duplicate))
                let items = try store.treasureSnapshot().items
                try #require(items.count == 1 && items.first?.recallPolicy == .disabled)
                #expect(try store.treasureSnapshot().invitationState.pendingTreasureID == nil)
                if let initial { #expect(items[0].id == initial.id && items[0].body == initial.body) }
            }
            let item = try #require(store.treasureSnapshot().items.first)
            let restored = try store.restoreTreasure(id: item.id, expectedLibraryVersion: nil, at: fixtureDate)
            #expect(restored.recallPolicy == (previous ?? .explicitOnly))
        }
    }

    @Test func independentPermissionRequiresOwnedFinal() async throws {
        enum Failure: CaseIterable { case missing, conflict, exclusive, disallowed, disconnected, switchedOff, stale, overLimit }
        for reason in Failure.allCases {
            let f = try Fixture(["月亮打卡太阳请假。"])
            let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
            let turn = UUID()
            let text = reason == .overLimit ? String(repeating: "字", count: 3000) : "别记这个"
            #expect(!bridge.expectPermission(session: f.session, turn: turn, text: text))
            bridge.setEnabled(true)
            try forward(f, to: bridge)
            try #require(bridge.expectPermission(session: f.session, turn: turn, text: text))
            if reason == .switchedOff { bridge.setEnabled(false) }
            if reason != .missing {
                bridge.listen(.init(sessionID: f.session, connection: 1, turnID: turn,
                    generation: reason == .stale ? 4 : 5, time: f.clock.now,
                    phase: reason == .disconnected ? .disconnected : .finished(reason == .conflict ? "别的内容" : text, final: true),
                    interrupted: false, exclusive: reason == .exclusive, canCollect: reason != .disallowed))
            }
            bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
            let provider = SplitProvider(share: Self.one)
            let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
            _ = try await bridge.finish(session: f.session, maintenance: service)
            let calls = await provider.calls
            #expect(calls.count == 1 && calls.first?.2 == nil)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }

    @Test func independentRejectsInvalidEvidence() async throws {
        for (from, to) in [("月亮打卡太阳请假","月亮打卡太阳上班"), ("user","assistant"), ("safe","unsafe"),
            ("true","false"), ("automatic","unknown"), ("turn\":1","turn\":2"),
            ("quote","extra"), ("月亮打卡太阳请假","月亮"), ("月亮打卡太阳请假","太阳请假\"},{\"turn\":1,\"quote\":\"打卡"),
            ("月亮打卡太阳请假","打卡太阳\"},{\"turn\":1,\"quote\":\"太阳请假")] {
            let f = try Fixture(["月亮说月亮打卡，太阳请假。"])
            let provider = SplitProvider(share: Self.one.replacingOccurrences(of: from, with: to))
            #expect(try await split(f, provider) == .evidenceMismatch)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }

    @Test func noProposalCountsOnlySentTurns() async throws {
        let f = try Fixture(["未获准的内容", "今天是晴天。"])
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        bridge.listen(f.events[1])
        for turn in f.turns { bridge.record(.turnFinished(f.session, turn), library: 0) }
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        let provider = SplitProvider()
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        _ = try await bridge.finish(session: f.session, maintenance: service)
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(!calls[1].1.contains("未获准"))
        #expect(bridge.status == "已整理，无提案 · 编号 1 轮 · 权限 0 行 · null")
    }

    @Test func independentBridgeAndRecovery() async throws {
        let f = try Fixture(["未获准的内容", "月亮打卡，太阳请假。"])
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        bridge.listen(f.events[1])
        for turn in f.turns { bridge.record(.turnFinished(f.session, turn), library: 0) }
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        let provider = SplitProvider(share: Self.one)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        _ = try await bridge.finish(session: f.session, maintenance: service)
        #expect(bridge.status == "已收藏")
        #expect(await provider.calls.count == 2)
        #expect(await provider.calls.last?.1.contains("未获准") == false)
        _ = try await bridge.finish(session: f.session, maintenance: service)
        #expect(await provider.calls.count == 2)
        let pending = try Fixture(store: f.store)
        _ = await service.recoverPending()
        #expect(try pending.store.memorySession(id: pending.session)?.isSummarized == true)
        #expect(await provider.calls.count == 3)
        #expect(await provider.calls.last?.2 == nil)
    }
}

extension TreasureFinalCollectionTests {
    @Test func independentTwoWorksInOneTurn() async throws {
        let f = try Fixture(["月亮打卡太阳请假。再讲一个，星星迟到云朵代班。"])
        let second = Self.one.replacingOccurrences(of: "月亮打卡太阳请假", with: "星星迟到云朵代班")
        let provider = SplitProvider(share: String(Self.one.dropLast()) + "," + second.dropFirst())
        #expect(try await split(f, provider) == .created)
        let items = try f.store.treasureSnapshot().items
        #expect(Set(items.map(\.body)) == ["月亮打卡太阳请假。", "星星迟到云朵代班。"])
        #expect(await provider.calls.count == 2)
    }
}

extension TreasureFinalCollectionTests {
    @Test(.timeLimit(.minutes(1))) func independentReleasesFIFOAndRechecksEpoch() async throws {
        let first = try Fixture(["月亮打卡太阳请假。"])
        let second = try Fixture(store: first.store)
        @MainActor final class Handle { weak var service: MemoryMaintenance? }
        let handle = Handle()
        let provider = SplitProvider(share: Self.one) {
            let maintenance = try #require(handle.service)
            let result = try await maintenance.maintain(sessionID: second.session, kind: "final", recorder: nil)
            #expect(result.committed)
            maintenance.cancel()
        }
        let maintenance = MemoryMaintenance(store: first.store, provider: provider, clock: first.clock)
        handle.service = maintenance
        let permit = TreasureFinalCollection(session: first.session, approved: first.events, state: first.state!,
            deadline: first.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { first.state })
        let result = try await maintenance.maintainFinal(sessionID: first.session, recorder: nil, collection: permit)
        #expect(result.committed && permit.stage == .invalidated)
        #expect(await provider.calls.count == 3)
        #expect(try first.store.treasureSnapshot().items.isEmpty)
    }
}

extension TreasureFinalCollectionTests {
    private func forward(_ f: Fixture, to bridge: TreasureFinalBridge) throws {
        let version = try f.store.treasureLibraryVersion()
        bridge.record(.sessionStarted(f.session, fixtureDate), library: version)
        for (event, turn) in zip(f.events, f.turns) {
            bridge.listen(event)
            bridge.record(.turnFinished(f.session, turn), library: version)
        }
    }

    private struct DeadlineClock: MMCore.Clock {
        let now: Date
        let signal = AsyncStream<Void>.makeStream()
        func sleep(for duration: Duration) async throws {
            if duration == .seconds(30) { try await Task.sleep(for: duration); return }
            for await _ in signal.stream { return }
            try Task.checkCancellation()
        }
    }

    @Test(.timeLimit(.minutes(1))) func independentStopsPendingRequest() async throws {
        for action in ["switch", "maintenance", "withdraw", "button", "deadline"] {
            let f = try Fixture(["月亮打卡太阳请假。"])
            let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
            bridge.setEnabled(true)
            try forward(f, to: bridge)
            bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
            let clock = DeadlineClock(now: f.clock.now.addingTimeInterval(1))
            let pause = Pause()
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            let provider = SplitProvider(share: Self.one) {
                await withTaskCancellationHandler {
                    await pause.wait() // Deliberately ignores cancellation until the test releases it.
                } onCancel: { cancelled.withLock { $0 = true } }
            }
            let service = MemoryMaintenance(store: f.store, provider: provider, clock: clock)
            let returned = OSAllocatedUnfairLock(initialState: false)
            let task = Task {
                defer { returned.withLock { $0 = true } }
                return try await bridge.finish(session: f.session, maintenance: service)
            }
            defer { task.cancel(); pause.resume() }
            try await pause.requirePending()
            switch action {
            case "switch": bridge.setEnabled(false)
            case "maintenance": service.cancel()
            case "button": bridge.cancelCollection(session: f.session)
            case "withdraw": bridge.restrict(session: f.session, limit: .disabled)
            default: clock.signal.continuation.yield(())
            }
            for _ in 0..<200 {
                if cancelled.withLock({ $0 }) && returned.withLock({ $0 }) { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(cancelled.withLock { $0 }, "cancel X for \(action)")
            #expect(returned.withLock { $0 }, "finish before provider release for \(action)")
            #expect(bridge.retainedSessionCount == 0)
            #expect(try f.store.memorySession(id: f.session)?.isSummarized == true)
            pause.resume()
            #expect(try await task.value.committed)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }

    @Test func independentProtectsInlineSource() async throws {
        let lines = ["小瓜，我给你讲个笑话。为什么鸡蛋不能听笑话？", "因为会笑裂。"]
        let reply = Self.egg.replacingOccurrences(of: "turn\":4", with: "turn\":1")
            .replacingOccurrences(of: "turn\":5", with: "turn\":2")
        for policy in [RecallPolicy.disabled, .explicitOnly] {
            let old = try Fixture(lines)
            #expect(try await old.run() == .created)
            let original = try #require(old.store.treasureSnapshot().items.first)
            _ = try old.store.updateTreasureRecallPolicy(id: original.id, policy: policy, expectedLibraryVersion: nil, at: fixtureDate)
            let fresh = try Fixture(lines, store: old.store)
            #expect(try await split(fresh, SplitProvider(share: reply)) == .duplicate)
            let items = try old.store.treasureSnapshot().items
            #expect(items.count == 1)
            #expect(items.first?.id == original.id && items.first?.recallPolicy == policy)
            #expect(items.first?.body == lines.joined())
        }
    }
}

extension TreasureFinalCollectionTests {
    @Test func independentButtonWithdrawal() async throws {
        let f = try Fixture(["为什么鸡蛋不能听笑话？", "因为会笑裂。", "我撤回本次收藏授权，禁止把这段对话再发给模型"])
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        try forward(f, to: bridge)
        let displayed = try #require(bridge.cancellableSession)
        #expect(displayed == f.session)
        bridge.cancelCollection(session: displayed)
        #expect(bridge.cancellableSession == nil)
        #expect(bridge.status == "本次收藏已取消")
        bridge.setEnabled(false)
        bridge.setEnabled(true)
        try forward(f, to: bridge)
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        let provider = SplitProvider("100")
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        #expect(try await bridge.finish(session: f.session, maintenance: service).committed)
        let calls = await provider.calls
        #expect(calls.count == 1 && calls.first?.2 == nil)
        #expect(try f.store.memorySession(id: f.session)?.isSummarized == true)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
        let next = try Fixture(store: f.store)
        try forward(next, to: bridge)
        bridge.cancelCollection(session: displayed)
        #expect(bridge.cancellableSession == next.session)
    }
}

extension TreasureFinalCollectionTests {
    @Test func independentProtectsNormalizedWholeSource() async throws {
        let original = ["小瓜，我给你讲个笑话。为什么鸡蛋不能听笑话？", "因为会笑裂。"]
        let changed = ["小瓜， 我给你讲个笑话，为什么鸡蛋不能听笑话？", "因为会笑裂。"]
        for policy in [RecallPolicy.disabled, .explicitOnly] {
            for lines in [changed, [original.joined()], [changed.joined()]] {
                let old = try Fixture(original)
                #expect(try await old.run() == .created)
                let item = try #require(old.store.treasureSnapshot().items.first)
                _ = try old.store.updateTreasureRecallPolicy(id: item.id, policy: policy,
                                                             expectedLibraryVersion: nil, at: fixtureDate)
                let fresh = try Fixture(lines, store: old.store)
                let reply = Self.egg.replacingOccurrences(of: "turn\":4", with: "turn\":1")
                    .replacingOccurrences(of: "turn\":5", with: "turn\":\(lines.count)")
                #expect(try await split(fresh, SplitProvider(share: reply)) == .duplicate)
                let items = try old.store.treasureSnapshot().items
                #expect(items.count == 1)
                #expect(items.first?.id == item.id && items.first?.recallPolicy == policy)
                #expect(items.first?.sourceExcerpt == original.joined())
            }
        }
    }

    @Test(.timeLimit(.minutes(1))) func independentOwnerCancelledAtSendGuard() async throws {
        @MainActor final class Owner {
            var task: Task<MaintenanceResult, any Error>?
            var identity: Int?
            var cancelledAtSend = false
        }
        let f = try Fixture(["月亮打卡太阳请假。"])
        let owner = Owner()
        let provider = SplitProvider(share: Self.one)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40)) {
                // After ordinary commit the first check outside the owner is X's send guard.
                if !owner.cancelledAtSend, (try? f.store.memorySession(id: f.session)?.isSummarized) == true,
                   withUnsafeCurrentTask(body: { $0?.hashValue }) != owner.identity {
                    owner.cancelledAtSend = true
                    owner.task?.cancel()
                }
                return f.state
            }
        let task = Task {
            owner.identity = withUnsafeCurrentTask { $0?.hashValue }
            return try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        }
        owner.task = task
        defer { owner.task = nil }
        #expect(try await task.value.committed)
        #expect(owner.cancelledAtSend && task.isCancelled)
        #expect(await provider.calls.count == 1)
        #expect(try f.store.memorySession(id: f.session)?.isSummarized == true)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }
}

extension TreasureFinalCollectionTests {
    @Test func interruptedFinalRequiresConsistentEvidence() async throws {
        enum Rejection: CaseIterable {
            case unspecified, missingFinal, mismatch, conflict, inline, disallowed, disconnected, withdrawn
        }
        for reason in Rejection.allCases {
            let f = try Fixture(["牙齿多却不吃饭"], interrupted: reason != .mismatch)
            let strategy: TreasureFinalBridge.Strategy = reason == .inline ? .inline : .independent(threshold: 40)
            var event = Fixture.event(f.turns[0], session: f.session, final: reason != .missingFinal,
                                      interrupted: true, allowed: reason != .disallowed)
            event.interruptedByUserSpeech = reason != .unspecified
            let bridge = TreasureFinalBridge(strategy: strategy)
            bridge.setEnabled(true)
            bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
            bridge.listen(event)
            if reason == .conflict { bridge.listen(event) }
            bridge.record(.turnFinished(f.session, f.turns[0]), library: 0)
            switch reason {
            case .disconnected:
                bridge.listen(.init(sessionID: f.session, connection: 1, turnID: event.turnID, generation: 4,
                                    time: f.clock.now, phase: .disconnected, interrupted: true, exclusive: true))
            case .withdrawn:
                bridge.cancelCollection(session: f.session)
            case .conflict: break
            default:
                let permit = TreasureFinalCollection(session: f.session, approved: [event], state: f.state!,
                    deadline: f.clock.now.addingTimeInterval(10), strategy: strategy, current: { f.state })
                let snapshot = try #require(try f.store.memorySession(id: f.session))
                #expect(permit.prepare(snapshot, store: f.store, clock: f.clock) == nil)
            }
            bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
            let provider = SplitProvider()
            let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
            _ = try await bridge.finish(session: f.session, maintenance: service)
            #expect(await provider.calls.count == 1)
            #expect(await provider.calls.first?.2 == nil)
            #expect(try f.store.treasureSnapshot().items.isEmpty)
        }
    }
}
