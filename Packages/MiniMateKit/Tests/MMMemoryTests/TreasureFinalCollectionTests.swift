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
             limit: RecallPolicy = .automatic, interrupted: Bool = false, replies: [Int: String] = [:]) throws {
            let db = try store ?? MemoryStore(inMemory: true)
            self.store = db
            clock = FixedClock(now: fixtureDate.addingTimeInterval(5 + Double(try db.treasureLibraryVersion())))
            let id = session
            try db.start(id, at: fixtureDate, vendor: "fixture", mode: "online")
            turns = lines.enumerated().map { index, line in
                let start = fixtureDate.addingTimeInterval(Double(index))
                return RecordedTurn(id: UUID(), startedAt: start, endedAt: start.addingTimeInterval(0.5),
                    userText: line, userEmotion: nil, assistantText: replies[index] ?? "是怕摔吗？", assistantEmotions: [],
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
        let confirmation: String
        let score: String
        let share: String
        let derived: String
        let hook: @MainActor @Sendable () async throws -> Void
        init(_ score: String = "40", confirmation: String = #"{"confirmedGuesses":[]}"#, share: String = "null",
             derived: String = #"{"subject":"鸡蛋","gag":"鸡蛋听笑话会笑裂"}"#,
             hook: @escaping @MainActor @Sendable () async throws -> Void = {}) {
            self.confirmation = confirmation
            self.score = score
            self.share = share
            self.derived = derived
            self.hook = hook
        }
        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
        }
        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
            calls.append((system, user, responseSchema))
            if responseSchema?.name == "treasure_joke_v1" {
                try await hook()
                return Data(derived.utf8)
            }
            if responseSchema?.name == "treasure_brain_gag_v1" {
                try await hook()
                return Data(#"{"gag":"超过第二名是第二名"}"#.utf8)
            }
            if responseSchema?.name == "kq_subject_v1" {
                try await hook()
                return Data(#"{"subject":"鸡蛋"}"#.utf8)
            }
            // The former two-field request classified the same punchline as a joke.
            if responseSchema?.name == "kq_key_v1" {
                try await hook()
                return Data(#"{"kind":"joke","subject":"鸡蛋"}"#.utf8)
            }
            if responseSchema?.name == "treasure_guess_confirmation" {
                try await hook()
                return Data(confirmation.utf8)
            }
            if responseSchema?.name == "memory_final_discovery" || responseSchema == nil {
                return Data(#"{"summary":"一次分享","facts":[],"obsolete":[],"treasureProbability":\#(score)}"#.utf8)
            }
            try await hook()
            return Data(#"{"share":\#(share)}"#.utf8)
        }
    }

    private func split(_ f: Fixture, _ provider: SplitProvider, derive: Bool = false) async throws -> TreasureFinalCollection.Stage {
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: derive)
        let result = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        #expect(result.committed)
        #expect(try f.store.memorySession(id: f.session)?.isSummarized == true)
        return permit.stage
    }

    private static let egg = #"[{"kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":4,"quote":"为什么鸡蛋不能听笑话？"},{"turn":5,"quote":"因为会笑裂。"}],"hint":[],"answer":[]}]"#

    @Test(arguments: ["failure", "revoked", "deleted", "disabled"])
    func phase5cIndexFailure(_ reason: String) async throws {
        let f = try Fixture(["月亮打卡太阳请假"])
        let share = reason == "disabled" ? Self.one.replacingOccurrences(of: "false", with: "true") : Self.one
        let provider = SplitProvider(share: share) {
            guard try !f.store.treasureSnapshot().items.isEmpty else { return }
            switch reason {
            case "failure": throw TextLLMError.timedOut
            case "revoked": f.state = nil
            case "deleted": try f.store.clearTreasureBox()
            default: Issue.record("sent disabled work")
            }
        }
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        let result = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        #expect(result.committed)
        #expect(await provider.calls.count == (reason == "disabled" ? 2 : 3))
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == (reason == "deleted" ? 0 : 1))
        #expect(items.first?.lookupSubject == nil)
    }

    @Test func phase5dFollowQueryScope() async throws {
        let f = try Fixture()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        let epoch = bridge.lookupEpoch
        let provider = InlineProvider(envelope: { _ in #"{"choice":"quote","quote":"迷路"}"# })
        let service = MemoryMaintenance(store: f.store, provider: provider, enableLookup: true)
        let text = "迷路的那个"
        #expect(await service.followTreasure(text, session: f.session, bridge: bridge) == .quote("迷路"))
        let next = UUID()
        bridge.record(.sessionStarted(next, fixtureDate), library: 0)
        #expect(bridge.lookupEpoch == epoch)
        #expect(await service.followTreasure(text, session: f.session, bridge: bridge) == nil)
        bridge.setEnabled(false)
        bridge.setEnabled(true)
        #expect(bridge.lookupEpoch != epoch)
        #expect(await service.followTreasure(text, session: next, bridge: bridge) == nil)
        let calls = await provider.calls
        #expect(calls.map { $0.1 } == [text])
        #expect(calls.first?.2?.name == "treasure_follow_v1")
        #expect(calls.first?.2?.strict == true)
    }

    @Test func phase5cQueryPermit() async throws {
        let f = try Fixture()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        let provider = InlineProvider(envelope: { _ in
            #"{"query":{"kind":"story","subject":"企鹅","time":null}}"#
        })
        let service = MemoryMaintenance(store: f.store, provider: provider, enableLookup: true)
        let text = "记得企鹅的故事吗？"
        #expect(await service.lookupTreasure(text, session: f.session, bridge: bridge)?.subject == "企鹅")
        bridge.setEnabled(false)
        bridge.setEnabled(true)
        #expect(await service.lookupTreasure(text, session: f.session, bridge: bridge) == nil)
        let calls = await provider.calls
        #expect(calls.map { $0.1 } == [text])
        #expect(calls.first?.2 == TreasureLookup.querySchema)
    }

    @Test func phase5cSubjectOnlyPreservesCollectedStory() async throws {
        let body = "鸡蛋报名学游泳，结果在锅里变成了水煮蛋。"
        let f = try Fixture([body])
        let story = Self.one.replacingOccurrences(of: "月亮打卡太阳请假", with: body)
            .replacingOccurrences(of: "joke", with: "story")
        let provider = SplitProvider(share: story)
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        let result = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        #expect(result.committed && permit.stage == .created)
        let calls = await provider.calls
        try #require(calls.count == 3)
        let (prompt, input, responseSchema) = calls[2]
        #expect(input == body)
        #expect(prompt.contains("subject") && !prompt.contains("kind"))
        #expect(!prompt.contains("joke") && !prompt.contains("story"))
        let schema = try #require(responseSchema)
        #expect(schema.strict && schema.name == "kq_subject_v1")
        let root = try #require(JSONSerialization.jsonObject(with: schema.schemaJSONData) as? [String: Any])
        #expect(root["required"] as? [String] == ["subject"])
        #expect(root["additionalProperties"] as? Bool == false)
        let properties = try #require(root["properties"] as? [String: Any])
        #expect(Set(properties.keys) == ["subject"])

        let items = try f.store.treasureSnapshot().items
        try #require(items.count == 1)
        let item = items[0]
        #expect(item.body == body && item.kind == .story && item.recallPolicy == .automatic)
        #expect(item.createdAt == f.clock.now && item.revision == 1)
        #expect(item.lookupSubject == "鸡蛋")
        let query = try #require(TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":"鸡蛋","time":null}}"#.utf8)))
        #expect(query.candidates(in: items, now: f.clock.now).map(\.id) == [item.id])
    }

    @Test func phase5cIndexesOnlyNewWork() async throws {
        let db = try MemoryStore(inMemory: true)
        for pass in 0...1 {
            let f = try Fixture(["闲聊","更多闲聊","听我说","为什么鸡蛋不能听笑话？","因为会笑裂。"], store: db)
            let provider = SplitProvider(share: Self.egg)
            let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
                deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
            let service = MemoryMaintenance(store: db, provider: provider, clock: f.clock, enableLookup: true)
            _ = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
            let calls = await provider.calls
            let item = try #require(db.treasureSnapshot().items.first)
            #expect(item.lookupSubject == "鸡蛋")
            #expect(calls.count == (pass == 0 ? 4 : 3))
            if pass == 0 { #expect(calls.last?.1 == item.body) }
        }
    }

    @Test(arguments: ["overBudget", "blank", "reordered"])
    func rejectInvalidEventOrderBeforeFiltering(_ scenario: String) async throws {
        let full = String(repeating: "甲", count: 6000)
        let f = try Fixture(scenario == "blank" ? ["甲", " "] : [full, "乙"] + (scenario == "reordered" ? ["丙"] : []))
        if scenario == "reordered" {
            f.events = [f.events[0], Fixture.event(f.turns[2], session: f.session, generation: 5),
                        Fixture.event(f.turns[1], session: f.session, generation: 6)]
        } else {
            f.events = [f.events[0], f.events[1], Fixture.event(f.turns[1], session: f.session, generation: 6)]
        }
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let snapshot = try #require(try f.store.memorySession(id: f.session))
        let rejected = permit.prepare(snapshot, store: f.store, clock: f.clock, characterLimit: 6000) == nil
        try #require(rejected)
        let provider = SplitProvider()
        #expect(try await split(f, provider) == .invalidated)
        let calls = await provider.calls
        #expect(calls.count == 1 && calls.first?.2 == nil)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }

    @Test func confirmationScopeAndOrder() async throws {
        let f = try Fixture(["隔离", "题", "对", "改口"], replies: [1: "答案", 2: "", 3: "末尾"])
        f.events.removeFirst()
        let provider = SplitProvider()
        #expect(try await split(f, provider) == .noProposal)
        let calls = await provider.calls
        #expect(!calls[0].0.contains("confirmedGuesses"))
        #expect(!String(decoding: try #require(calls[0].2).schemaJSONData, as: UTF8.self).contains("confirmedGuesses"))
        #expect(calls.compactMap { $0.2?.name } == ["memory_final_discovery", "treasure_guess_confirmation", "treasure_extract"])
        try #require(calls.count == 3)
        let schema = try #require(calls[1].2)
        let root = try #require(JSONSerialization.jsonObject(with: schema.schemaJSONData) as? [String: Any])
        #expect(schema.strict && root["additionalProperties"] as? Bool == false)
        #expect(root["required"] as? [String] == ["confirmedGuesses"])
        #expect(calls[1].1 == "#2 用户：题\n#2 助手：答案\n#3 用户：对\n#4 用户：改口")
        #expect(!calls[2].1.contains("答案"))
    }

    @Test(arguments: ["{}", "null", #"{"confirmedGuesses":null}"#, #"{"confirmedGuesses":[],"extra":1}"#,
                      #"{"confirmedGuesses":[],"confirmedGuesses":[]}"#, #"{"confirmedGuesses":[{}]}"#])
    func invalidConfirmation(_ reply: String) async throws {
        let f = try Fixture()
        let provider = SplitProvider(confirmation: reply)
        #expect(try await split(f, provider) == .evidenceMismatch)
        #expect(await provider.calls.last?.2?.name == "treasure_guess_confirmation")
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }

    @Test(arguments: ["empty", "gap", "cold", "legacy", "timeout", "unavailable"])
    func confirmationBoundaries(_ scenario: String) async throws {
        let f = try Fixture(["什么布剪不断？", "瀑布"], replies: [0: scenario == "empty" ? "  " : "猜测"])
        if scenario == "gap" { f.events[1] = Fixture.event(f.turns[1], session: f.session, generation: 6) }
        let share = #"[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"什么布剪不断？"}],"hint":[],"answer":[{"turn":2,"quote":"瀑布"}]}]"#
        let provider = SplitProvider(scenario == "legacy" ? #"90,"confirmedGuesses":[]"# : "90", share: share) {
            if scenario == "timeout" { throw TextLLMError.timedOut }
            if scenario == "unavailable" { throw TextLLMError.unavailable }
        }
        if scenario == "cold" {
            let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
            bridge.setEnabled(true)
            bridge.registerColdStart([f.session])
            let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
            #expect(await service.recoverPending(collectionBridge: bridge).committed == 1)
        } else {
            let expected: TreasureFinalCollection.Stage = switch scenario {
            case "legacy": .invalidScore
            case "timeout", "unavailable": .extractionFailed
            default: .created
            }
            #expect(try await split(f, provider) == expected)
        }
        let calls = await provider.calls
        let items = try f.store.treasureSnapshot().items
        if ["empty", "gap", "cold"].contains(scenario) {
            #expect(calls.compactMap { $0.2?.name } == ["memory_final_discovery", "treasure_extract"])
            #expect(items.map(\.answer) == ["瀑布"])
            if scenario == "cold" { #expect(items.first?.recallPolicy == .explicitOnly) }
        } else {
            #expect(calls.count == (scenario == "legacy" ? 1 : 2))
            if scenario != "legacy" { #expect(calls.last?.2?.name == "treasure_guess_confirmation") }
            #expect(items.isEmpty)
        }
    }

    @Test func discoveryRetryCannotConfirm() async throws {
        let f = try Fixture()
        let provider = InlineProvider(firstInvalid: true, envelope: { _ in
            #"{"summary":"整理","facts":[],"obsolete":[],"treasureProbability":95}"#
        })
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let result = try await f.service(provider).maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        #expect(result.committed)
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(calls[0].2?.name == "memory_final_discovery" && calls[1].2 == nil)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }

    @Test(arguments: [#""questionTurn":1.0"#, #""questionTurn":true"#, #""questionTurn":1,"extra":0"#,
                      #""questionTurn":1,"questionTurn":1"#, #""questionTurn":0"#])
    func invalidConfirmationField(_ field: String) async throws {
        let f = try Fixture(["题目", "对"], replies: [0: "彩虹"])
        let reply = #"{"confirmedGuesses":[{\#(field),"guessTurn":1,"confirmTurn":2,"guesses":["彩虹"],"confirmation":"对","risk":"safe"}]}"#
        let provider = SplitProvider(confirmation: reply)
        #expect(try await split(f, provider) == .evidenceMismatch)
        #expect(await provider.calls.count == 2)
    }

    @Test func twoConfirmedRiddles() async throws {
        let f = try Fixture(["什么布剪不断？", "是的。", "什么桥雨后挂天上？", "对。"], replies: [0: "瀑布！", 2: "彩虹？"])
        let reply = #"""
        {"confirmedGuesses":[
        {"questionTurn":1,"guessTurn":1,"confirmTurn":2,"guesses":["瀑布"],"confirmation":"是的。","risk":"safe"},
        {"questionTurn":3,"guessTurn":3,"confirmTurn":4,"guesses":["彩虹"],"confirmation":"对。","risk":"safe"}]}
        """#
        let share = #"""
        [
        {"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"什么布剪不断？"}],"hint":[],"answer":[{"turn":2,"quote":"是的。"}]},
        {"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":3,"quote":"什么桥雨后挂天上？"}],"hint":[],"answer":[{"turn":4,"quote":"对。"}]}
        ]
        """#
        let provider = SplitProvider(confirmation: reply, share: share)
        #expect(try await split(f, provider) == .created)
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == 2)
        #expect(items.first { $0.body == "什么布剪不断？" }?.answer == "瀑布")
        #expect(items.first { $0.body == "什么桥雨后挂天上？" }?.answer == "彩虹")
        #expect(await provider.calls.count == 3)
    }

    @Test func independentMixedFinal() async throws {
        let history = try Fixture(["历史记录哨兵"])
        _ = try history.store.commitMemory(sessionID: history.session, kind: "final", coveredTurns: 1,
            extraction: .init(summary: "历史摘要哨兵", facts: [.init(category: "other", key: "test.fact", content: "已知事实哨兵")],
                              obsolete: []), at: fixtureDate)
        let f = try Fixture(["今天下雨", "明天出门", "讲个笑话", "为什么鸡蛋不能听笑话？", "因为会笑裂。"], store: history.store)
        let provider = SplitProvider(share: Self.egg)
        #expect(try await split(f, provider) == .created)
        let calls = await provider.calls
        try #require(calls.count == 3)
        #expect(calls.allSatisfy { $0.2?.strict == true })
        #expect(calls[0].0.contains("treasureProbability"))
        #expect(!calls[0].0.contains("shareToken"))
        #expect(calls[0].1.contains("已知事实哨兵") && calls[0].1.contains("是怕摔吗？"))
        let user = calls[2].1
        let lines = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [[String: Any]])
        try #require(lines.count == f.turns.count)
        for (index, line) in lines.enumerated() {
            #expect(Set(line.keys) == ["turn", "text"])
            #expect(line["turn"] as? Int == index + 1)
            #expect(line["text"] as? String == f.turns[index].userText)
        }
        for sentinel in ["历史记录哨兵", "历史摘要哨兵", "已知事实哨兵", "是怕摔吗？", "一次分享"] {
            if sentinel != "是怕摔吗？" { #expect(!calls[1].1.contains(sentinel)) }
            #expect(!user.contains(sentinel) && !calls[2].0.contains(sentinel))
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

    @Test(arguments: [false, true]) func phase5bColdStartFromRollingUsesStoredTurnsOnlyOnce(index: Bool) async throws {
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
        let service = MemoryMaintenance(store: db, provider: provider, enableLookup: index)
        #expect(await service.recoverPending(collectionBridge: bridge).committed == 1)
        #expect(await service.recoverPending(collectionBridge: bridge).attempted == 0)
        let calls = await provider.calls
        try #require(calls.count == (index ? 3 : 2))
        if index { #expect(calls[2].1 == turn.userText) }
        #expect(calls[0].0.contains("treasureProbability"))
        #expect(!calls[1].1.contains(turn.assistantText))
        #expect(!calls[1].1.contains("滚动摘要哨兵"))
        let snapshot = try db.treasureSnapshot()
        try #require(snapshot.items.count == 1)
        let item = snapshot.items[0]
        #expect(item.recallPolicy == .explicitOnly)
        #expect(item.sourceSessionID == id && item.sourceTurnIDs == [turn.id])
        #expect(item.body == turn.userText)
        #expect(item.lookupSubject == (index ? "鸡蛋" : nil))
        #expect(!item.isEligibleForAutomaticRecall(currentStrategyVersion: bridge.strategyVersion))
    }

    @Test(arguments: ["masterOff", "off", "reopen", "late", "low", "interrupted", "thirteen",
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
        let f = try Fixture(Array(repeating: "月亮打卡太阳请假", count: scenario == "thirteen" ? 13 : 1),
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
        let second = ["unsafe", "revoked", "disabled", "stale", "wrongQuote", "cleared", "thirteen"].contains(scenario)
        #expect(calls.count == (second ? 2 : 1))
        #expect(calls.first?.0.contains("treasureProbability") == (second || scenario == "low"))
        let items = try db.treasureSnapshot().items
        let policies: [RecallPolicy] = scenario == "thirteen" ? [.explicitOnly] : (scenario == "disabled" ? [.disabled] : [])
        #expect(items.map(\.recallPolicy) == policies)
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
            let text = reason == .overLimit ? String(repeating: "字", count: 6000) : "别记这个"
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
    @Test func phase5cMixedNewAndDuplicate() async throws {
        let first = try Fixture(["月亮打卡太阳请假。"])
        #expect(try await split(first, SplitProvider(share: Self.one)) == .created)
        let f = try Fixture(["月亮打卡太阳请假。再讲一个，星星迟到云朵代班。"], store: first.store)
        let second = Self.one.replacingOccurrences(of: "月亮打卡太阳请假", with: "星星迟到云朵代班")
        let provider = SplitProvider(share: String(Self.one.dropLast()) + "," + second.dropFirst())
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        _ = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == 2)
        #expect(items.filter { $0.lookupSubject != nil }.map(\.body) == ["星星迟到云朵代班。"])
        #expect(await provider.calls.dropFirst(2).map { $0.1 } == ["星星迟到云朵代班。"])
    }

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

    @Test(.timeLimit(.minutes(1)), arguments: [false, true]) func independentStopsPendingRequest(confirming: Bool) async throws {
        for action in ["switch", "maintenance", "withdraw", "button", "deadline"] {
            let f = try Fixture(confirming ? ["月亮打卡太阳请假。", "还有呢"] : ["月亮打卡太阳请假。"])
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
            #expect(await provider.calls.last?.2?.name == (confirming ? "treasure_guess_confirmation" : "treasure_extract"))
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
            #expect(await provider.calls.count == 2)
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

extension TreasureFinalCollectionTests {
    @Test(arguments: ["thirteen", "long", "cold", "single", "exact"])
    func batchInputLimit(_ scenario: String) async throws {
        let first = "月亮打卡太阳请假"
        let lines: [String]
        switch scenario {
        case "thirteen": lines = [first] + Array(repeating: "我们接着聊。", count: 34)
        case "single": lines = [first + String(repeating: "甲", count: 6000) + "尾部哨兵"]
        case "exact": lines = [first, String(repeating: "甲", count: 6000 - first.count)]
        default: lines = [first, String(repeating: "甲", count: 6000) + "尾部哨兵"]
        }
        let f = try Fixture(lines)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let provider = SplitProvider(share: Self.one)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        if scenario == "cold" {
            bridge.registerColdStart([f.session])
            #expect(await service.recoverPending(collectionBridge: bridge).committed == 1)
        } else {
            try forward(f, to: bridge)
            #expect(bridge.isActive(session: f.session))
            bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
            #expect(try await bridge.finish(session: f.session, maintenance: service).committed)
        }
        let calls = await provider.calls
        #expect(!calls.contains { $0.1.contains("尾部哨兵") })
        #expect(try f.store.memorySession(id: f.session)?.turns.map(\.userText) == lines)
        try #require(calls.count == (["thirteen", "exact"].contains(scenario) ? 3 : 2))
        let sent = try #require(JSONSerialization.jsonObject(with: Data(calls[calls.count - 1].1.utf8)) as? [[String: Any]])
        #expect(sent.compactMap { $0["text"] as? String }.joined() == String(lines.joined().prefix(6000)))
        let items = try f.store.treasureSnapshot().items
        #expect(items.map(\.body) == (scenario == "single" ? [] : [first]))
        if scenario == "cold" { #expect(items.first?.recallPolicy == .explicitOnly) }
    }

    @Test(arguments: ["firstAudio", "completed", "management", "gap"])
    func batchAfterPlayback(_ scenario: String) async throws {
        let f = try Fixture(["月亮打卡太阳请假"])
        let db = f.store
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0, store: db)
        let id = UUID()
        if scenario == "gap" { try db.setTreasureInvitationsAllowed(false) }
        let version = try db.treasureLibraryVersion()
        _ = try db.recordTreasureDelivery(.init(playID: id, kind: .story, source: .fresh, primaryTreasureID: nil,
            sourceRefs: [], structureKey: "", contentHash: "", startedAt: fixtureDate, completed: false),
            expectedLibraryVersion: version, at: fixtureDate)
        if scenario != "firstAudio" {
            _ = try db.markTreasureDeliveryCompleted(playID: id, structureKey: nil, contentHash: nil,
                expectedLibraryVersion: version + 1)
        }
        if scenario == "management" { try db.setTreasureInvitationsAllowed(false) }
        let current = try db.treasureLibraryVersion()
        let permitted = scenario == "firstAudio" || scenario == "completed"
        bridge.listen(f.events[0])
        bridge.record(.turnFinished(f.session, f.turns[0]), library: current, store: db)
        #expect(bridge.isActive(session: f.session) == permitted)
        bridge.record(.sessionEnded(f.session, f.clock.now), library: current, store: db)
        let provider = SplitProvider(share: Self.one)
        let service = MemoryMaintenance(store: db, provider: provider, clock: f.clock)
        _ = try await bridge.finish(session: f.session, maintenance: service)
        #expect(await provider.calls.count == (permitted ? 2 : 1))
        #expect(try db.treasureSnapshot().items.count == (permitted ? 1 : 0))
    }
}

extension TreasureFinalCollectionTests {
    @Test(arguments: ["same", "different", "revoke", "disconnect", "lateDisconnect", "permission", "afterSkip"])
    func batchImmediateContinuation(_ scenario: String) async throws {
        let f = try Fixture(["月亮打卡太阳请假"])
        let next = try Fixture(["星星迟到云朵代班"], store: f.store)
        let group = UUID()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0, conversationID: group)
        bridge.listen(f.events[0])
        bridge.record(.turnFinished(f.session, f.turns[0]), library: 0)
        bridge.sealForLimit(session: f.session)
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        bridge.record(.sessionStarted(next.session, fixtureDate), library: 0, conversationID: scenario == "different" ? UUID() : group)
        if scenario == "revoke" { bridge.setEnabled(false) }
        let disconnected = TreasureListeningEvent(sessionID: next.session, connection: 1, turnID: UUID(), generation: 5,
            time: next.clock.now, phase: .disconnected, interrupted: true, exclusive: true)
        if scenario == "afterSkip" { bridge.skip(session: next.session) }
        if scenario == "disconnect" || scenario == "afterSkip" { bridge.listen(disconnected) }
        if scenario == "permission" {
            #expect(bridge.expectPermission(session: next.session, turn: UUID(), text: "别记这个"))
        }
        let provider = SplitProvider(share: Self.one) {
            if scenario == "lateDisconnect" { bridge.listen(disconnected) }
        }
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock)
        _ = try await bridge.finish(session: f.session, maintenance: service)
        #expect(await provider.calls.count == (scenario == "same" || scenario == "lateDisconnect" ? 2 : 1))
        #expect(try f.store.treasureSnapshot().items.count == (scenario == "same" ? 1 : 0))
        if scenario == "same" {
            bridge.listen(next.events[0])
            bridge.record(.turnFinished(next.session, next.turns[0]), library: try f.store.treasureLibraryVersion(), store: f.store)
            #expect(bridge.isActive(session: next.session))
            bridge.record(.sessionEnded(next.session, next.clock.now), library: try f.store.treasureLibraryVersion())
            let other = SplitProvider(share: Self.one.replacingOccurrences(of: "月亮打卡太阳请假", with: next.turns[0].userText))
            let second = MemoryMaintenance(store: f.store, provider: other, clock: next.clock)
            _ = try await bridge.finish(session: next.session, maintenance: second)
            #expect(try f.store.treasureSnapshot().items.count == 2)
        }
    }
}

extension TreasureFinalCollectionTests {
    @Test(arguments: ["rolling", "final"])
    func batchOrdinaryPromptLimit(_ kind: String) async throws {
        let prefix = String(repeating: "🍉", count: 500)
        let f = try Fixture([prefix + "尾部哨兵", "下一句哨兵"])
        let provider = InlineProvider(firstInvalid: true)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, characterLimit: { 500 })
        let result = try await service.maintain(sessionID: f.session, kind: kind, recorder: nil)
        #expect(result.committed)
        let calls = await provider.calls
        #expect(calls.count == 2)
        for call in calls {
            #expect(call.1.contains(prefix))
            #expect(!call.1.contains("哨兵") && !call.1.contains("是怕摔吗"))
        }
        #expect(try f.store.memorySession(id: f.session)?.turns == f.turns)
    }

    @Test(arguments: [false, true])
    func batchClippedWorkAndPermission(_ restricted: Bool) async throws {
        let first = "月亮打卡太阳请假"
        let second = "星星迟到云朵代班"
        let f = try Fixture([first, second + String(repeating: "字", count: 520) + "尾部哨兵"])
        let permission = "上一件只在我点名时讲"
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        for (index, turn) in f.turns.enumerated() {
            bridge.listen(Fixture.event(turn, session: f.session, generation: UInt64(index * 2 + 1)))
            bridge.record(.turnFinished(f.session, turn), library: 0)
            if restricted && index == 0 {
                let id = UUID()
                try #require(bridge.expectPermission(session: f.session, turn: id, text: permission))
                bridge.listen(.init(sessionID: f.session, connection: 1, turnID: id, generation: 2,
                    time: turn.endedAt, phase: .finished(permission, final: true), interrupted: false, exclusive: false))
            }
        }
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        let extra = Self.one.replacingOccurrences(of: first, with: second).replacingOccurrences(of: #""turn":1"#, with: #""turn":2"#)
        let primary = restricted ? Self.one.replacingOccurrences(of: "automatic", with: "explicitOnly") : Self.one
        let provider = SplitProvider(share: String(primary.dropLast()) + "," + extra.dropFirst())
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, characterLimit: { 500 })
        _ = try await bridge.finish(session: f.session, maintenance: service)
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(!calls[0].1.contains(permission))
        #expect(!calls.contains { $0.1.contains("尾部哨兵") })
        let lines = try #require(JSONSerialization.jsonObject(with: Data(calls[1].1.utf8)) as? [[String: Any]])
        #expect(lines.compactMap { $0["text"] as? String }.joined().count == 500)
        if restricted {
            #expect(lines[1]["permissionOnly"] as? Bool == true)
            #expect(lines[1]["text"] as? String == permission)
        }
        let items = try f.store.treasureSnapshot().items
        #expect(items.map(\.body) == [first])
        #expect(items.first?.recallPolicy == (restricted ? .explicitOnly : .automatic))
    }
}

extension TreasureFinalCollectionTests {
    @Test(arguments: ["spaces", "interrupted", "wider", "narrower"])
    func batchSealedLimitAndFilteredTail(_ scenario: String) async throws {
        let first = "月亮打卡太阳请假"
        let tail = String(repeating: scenario == "spaces" ? " " : "末", count: 501) + "尾部哨兵"
        let f = try Fixture([first, tail])
        let provider = SplitProvider(share: Self.one)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock,
                                        characterLimit: { scenario == "wider" ? 6000 : 500 })
        if scenario == "interrupted" {
            let db = try MemoryStore(inMemory: true)
            let id = UUID()
            try db.start(id, at: fixtureDate, vendor: "fixture", mode: "online")
            try db.append(f.turns[0], to: id)
            let t = f.turns[1]
            try db.append(.init(id: t.id, startedAt: t.startedAt, endedAt: t.endedAt, userText: tail,
                                userEmotion: nil, assistantText: "", assistantEmotions: [], wasInterrupted: true,
                                answerLatencyMs: nil), to: id)
            try db.end(id, at: f.clock.now)
            bridge.registerColdStart([id])
            let cold = MemoryMaintenance(store: db, provider: provider, clock: f.clock, characterLimit: { 500 })
            #expect(await cold.recoverPending(collectionBridge: bridge).committed == 1)
        } else {
            try forward(f, to: bridge)
            bridge.sealForLimit(session: f.session, limit: scenario == "narrower" ? 1000 : 500, store: f.store)
            bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
            _ = try await bridge.finish(session: f.session, maintenance: service)
        }
        let calls = await provider.calls
        try #require(calls.count == 2)
        #expect(!calls.contains { $0.1.contains("尾部哨兵") })
        let containsClipped = scenario == "wider" || scenario == "narrower"
        #expect(calls[1].0.contains("最后一个编号轮次已截断") == containsClipped)
        let rows = try #require(JSONSerialization.jsonObject(with: Data(calls[1].1.utf8)) as? [[String: Any]])
        #expect(rows.count == (containsClipped ? 2 : 1))
    }
}

#if DEBUG
extension TreasureFinalCollectionTests {
    @Test(arguments: ["ok", "missing", "order", "turn", "badJSON", "threshold"])
    func requestPreviewMixedBatch(_ scenario: String) async throws {
        let lines = ["今天下雨。", "月亮打卡太阳请假。", "星星带着灯笼，送迷路的小猫回家。"]
        let f = try Fixture(lines)
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let joke = Self.one.replacingOccurrences(of: #""turn":1"#, with: #""turn":2"#)
        let story = Self.one.replacingOccurrences(of: "月亮打卡太阳请假", with: scenario == "missing" ? "模型改写" : lines[2])
            .replacingOccurrences(of: "joke", with: "story")
            .replacingOccurrences(of: #""turn":1"#, with: scenario == "turn" ? #""turn":8"# : #""turn":3"#)
        let pair = scenario == "order" ? [story, joke] : [joke, story]
        let share = scenario == "badJSON" ? "?" : "[" + pair.map { String($0.dropFirst().dropLast()) }.joined(separator: ",") + "]"
        let provider = SplitProvider(scenario == "threshold" ? "39" : "85", share: share)
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        service.attachPreview(preview, redact: { $0 })
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        _ = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        let batch = try #require(preview.batches.first)
        let calls = await provider.calls
        #expect(batch.session == f.session && preview.batches.count == 1)
        #expect(batch.steps.count == (scenario == "ok" ? 5 : scenario == "threshold" ? 1 : 3))
        try #require(batch.steps.count == calls.count)
        for (i, step) in batch.steps.enumerated() {
            #expect(step.system == calls[i].0 && step.user == calls[i].1)
            #expect(step.schema == calls[i].2.map { String(decoding: $0.schemaJSONData, as: UTF8.self) })
        }
        #expect(batch.steps[0].content?.contains("treasureProbability") == true)
        if scenario == "threshold" {
            #expect(batch.result.contains("低于"))
            return
        }
        #expect(batch.steps[1].title == "猜谜确认")
        #expect(batch.steps[2].content == #"{"share":\#(share)}"#)
        if scenario == "ok" {
            #expect(batch.steps[3].user == lines[1] && batch.steps[4].user == lines[2])
            #expect(batch.steps[3].content == #"{"subject":"鸡蛋","gag":"鸡蛋听笑话会笑裂"}"#)
            #expect(batch.steps[4].content == #"{"subject":"鸡蛋"}"#)
            #expect(batch.result.contains("已收藏"))
        } else {
            #expect(try f.store.treasureSnapshot().items.isEmpty)
            #expect(batch.result.contains("证据不符"))
            let reason = ["missing":"唯一", "order":"顺序", "turn":"第 8 轮", "badJSON":"JSON"][scenario]!
            #expect(batch.result.contains(reason))
            if scenario != "badJSON" { #expect(batch.result.contains("第 2 件")) }
        }
    }

    @Test(arguments: ["count", "work", "reference", "clip"])
    func requestPreviewRejectionDetails(_ scenario: String) async throws {
        let phrase = "月亮打卡太阳请假"
        let f = try Fixture([phrase + (scenario == "clip" ? String(repeating: "字", count: 500) + "尾段哨兵" : "")])
        let share = switch scenario {
        case "count": "[" + Array(repeating: String(Self.one.dropFirst().dropLast()), count: 13).joined(separator: ",") + "]"
        case "work": Self.one.replacingOccurrences(of: #""kind":"joke""#, with: #""kind":"joke","extra":true"#)
        case "reference": Self.one.replacingOccurrences(of: #""turn":1"#, with: #""turn":1,"extra":true"#)
        default: Self.one
        }
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let service = MemoryMaintenance(store: f.store, provider: SplitProvider(share: share), clock: f.clock,
                                        characterLimit: { 500 })
        service.attachPreview(preview, redact: { $0 })
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        _ = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        let batch = try #require(preview.batches.first)
        try #require(batch.steps.count == 2)
        #expect(batch.result.contains("证据不符"))
        #expect(try f.store.treasureSnapshot().items.isEmpty)
        #expect(!batch.steps.contains { $0.user.contains("尾段哨兵") })
        switch scenario {
        case "count": #expect(batch.result.contains("13 件") && batch.result.contains("12"))
        case "work": #expect(batch.result.contains("第 1 件") && batch.result.contains("字段"))
        default:
            #expect(batch.result.contains("第 1 件") && batch.result.contains("body[0]") && batch.result.contains("第 1 轮"))
            if scenario == "clip" { #expect(batch.result.contains("截断")) }
        }
    }

    @Test func requestPreviewRetryAndRelease() async throws {
        let f = try Fixture()
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let provider = InlineProvider(firstInvalid: true)
        let service = f.service(provider)
        service.attachPreview(preview, redact: { $0 })
        _ = try await service.maintain(sessionID: f.session, kind: "rolling", recorder: nil)
        let batch = try #require(preview.batches.first)
        try #require(batch.steps.count == 2)
        #expect(batch.steps[0].content == "{}")
        #expect(batch.steps[1].system.contains("上次输出不是合法 JSON"))
        #expect(batch.steps[1].title.contains("重试"))
        #expect(batch.steps[1].content?.contains("summary") == true)
        preview.setEnabled(false)
        _ = try await service.maintain(sessionID: f.session, kind: "final", recorder: nil)
        #expect(preview.batches.isEmpty)
        #expect(await provider.calls.count == 3)
    }
}
#endif

extension TreasureFinalCollectionTests {
    @Test func phase5eOnlyCurrentShelfQuestion() async throws {
        let f = try Fixture()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        bridge.record(.sessionStarted(f.session, fixtureDate), library: 0)
        let provider = InlineProvider(envelope: { _ in #"{"action":"list","kind":"story"}"# })
        let service = MemoryMaintenance(store: f.store, provider: provider, enableLookup: true)
        let question = "我讲过哪些故事？"
        #expect(await service.treasureShelf(question, session: f.session, bridge: bridge) == .list(.story))
        bridge.invalidate()
        #expect(await service.treasureShelf(question, session: f.session, bridge: bridge) == nil)
        let calls = await provider.calls
        #expect(calls.map { $0.1 } == [question])
        #expect(calls.first?.2?.name == "treasure_shelf_v1" && calls.first?.2?.strict == true)
    }
}

extension TreasureFinalCollectionTests {
    @Test func phase5fMultipleClues() async throws {
        let f = try Fixture(["什么东西越擦越小？", "常在文具盒里。", "可以改错字。", "橡皮。"])
        let share = #"[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"什么东西越擦越小"}],"hint":[{"turn":3,"quote":"可以改错字"}],"answer":[{"turn":4,"quote":"橡皮"}]}]"#
        let provider = SplitProvider("96", share: share)
        #expect(try await split(f, provider) == .created)
        let calls = await provider.calls
        try #require(calls.count == 3)
        let (prompt, user, _) = calls[2]
        #expect(user.contains("常在文具盒里") && user.contains("可以改错字"))
        #expect(prompt.contains("hint 最多一段"))
        #expect(prompt.contains("多个线索只选一条"))
        #expect(prompt.contains("单纯确认不算揭晓"))
        let item = try #require(f.store.treasureSnapshot().items.first)
        #expect(item.hint == "可以改错字。" && item.answer == "橡皮。")
        #expect(item.sourceTurnIDs == [0, 2, 3].map { f.turns[$0].id })
    }

    // Script the semantic decision and verify the host uses the same prompt
    // and source checks regardless of wording. This is not a live model test.
    @Test func phase5fRevealParaphrases() async throws {
        let cases = [
            ("偷什么东西不犯法", "是偷笑", "偷笑"),
            ("越洗越小的日用品", "肥皂", "肥皂"),
            ("有齿无嘴，帮人理发", "你没猜中，我说的那个呀，叫梳子", "梳子"),
            ("什么东西越挖越大", "好啦，揭晓吧，坑才对", "坑")
        ]
        var prompts = Set<String>()
        for (question, reveal, solution) in cases {
            let f = try Fixture(["出道题", question, "再想想", reveal])
            let share = #"[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":2,"quote":"\#(question)"}],"hint":[],"answer":[{"turn":4,"quote":"\#(solution)"}]}]"#
            let provider = SplitProvider("90", share: share)
            #expect(try await split(f, provider) == .created)
            let calls = await provider.calls
            try #require(calls.count == 3)
            prompts.insert(calls[2].0)
            #expect(!calls[2].0.contains(solution))
            #expect(calls[2].1.contains(reveal))
            let work = try #require(f.store.treasureSnapshot().items.first)
            #expect(work.body == question && work.answer == solution)
            #expect(work.sourceTurnIDs == [f.turns[1].id, f.turns[3].id])
        }
        #expect(prompts.count == 1)
    }

    @Test(arguments: ["reveal", "unfinished", "null", "unsafe", "withdrawn", "mixed"])
    func phase5fUserReveals(_ scenario: String) async throws {
        let question = "偷什么东西不犯法。"
        let hint = "和人的动作有关。"
        var lines = ["我给你出个谜语。", "嗯，" + question, "猜错了。", "给个提示，" + hint, "不对，再猜一次。"]
        if scenario != "unfinished" { lines.append("是偷笑。") }
        if scenario == "mixed" { lines += ["什么布剪不断？", "答对了。"] }
        let f = try Fixture(lines, replies: [1: "猜测甲", 3: "猜测乙", 4: "猜测丙", 6: "瀑布！"])
        let risk = scenario == "unsafe" ? "unsafe" : "safe"
        var share = #"{"kind":"riddle","source":"user","complete":true,"risk":"\#(risk)","refused":false,"withdrawn":\#(scenario == "withdrawn"),"limit":"automatic","body":[{"turn":2,"quote":"\#(question)"}],"hint":[{"turn":4,"quote":"\#(hint)"}],"answer":[{"turn":6,"quote":"偷笑"}]}"#
        var claims = "[]"
        if scenario == "mixed" {
            claims = #"[{"questionTurn":7,"guessTurn":7,"confirmTurn":8,"guesses":["瀑布"],"confirmation":"答对了。","risk":"safe"}]"#
            share += #",{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":7,"quote":"什么布剪不断？"}],"hint":[],"answer":[{"turn":8,"quote":"答对了。"}]}"#
        }
        let empty = scenario == "null" || scenario == "unfinished"
        let provider = SplitProvider("100", confirmation: #"{"confirmedGuesses":\#(claims)}"#, share: empty ? "null" : "[\(share)]")
        let stage = try await split(f, provider)
        let calls = await provider.calls
        try #require(calls.count == 3)
        let (prompt, user, _) = calls[2]
        #expect(prompt.contains("用户亲口揭晓"))
        #expect(prompt.contains("confirmedGuess") == (scenario == "mixed"))
        #expect(!prompt.contains("偷笑") && !user.contains("猜测甲") && !user.contains("瀑布"))
        #expect(user.contains("是偷笑") == (scenario != "unfinished"))
        let items = try f.store.treasureSnapshot().items
        if empty || scenario == "unsafe" {
            #expect(items.isEmpty)
            if empty { #expect(stage == .noProposal) }
            return
        }
        #expect(stage == .created)
        #expect(items.count == (scenario == "mixed" ? 2 : 1))
        let item = try #require(items.first { $0.body == question })
        #expect(item.hint == hint && item.answer == "偷笑。")
        #expect(item.sourceTurnIDs == [1, 3, 5].map { f.turns[$0].id })
        #expect(item.recallPolicy == (scenario == "withdrawn" ? .disabled : .automatic))
        if scenario == "mixed" { #expect(items.contains { $0.answer == "瀑布" }) }
    }

    @Test(arguments: ["retry", "hint", "wrongQuestion", "missingQuestion", "switched", "nonAdjacent",
                      "gap", "unapprovedQuestion", "wrongGuess", "filteredPrefix", "overlap"])
    func phase5fRepeatedGuess(_ scenario: String) async throws {
        let question = "两个哥哥一般高，平时不走出门去，走路还要互相咬。打一个日常用品。"
        let hint = "可以用它剪纸。"
        let prefix = scenario == "filteredPrefix" ? 1 : 0
        let second = scenario == "hint" ? hint : "嗯，不对，你再猜一下。"
        let other = "一排白牙不吃饭。"
        let first = scenario == "switched" ? other : question
        let lines = (prefix == 1 ? ["闲聊。"] : []) + [first, scenario == "switched" ? question : second,
            "再给你最后一次机会。", "聪明，猜对了。"]
        let f = try Fixture(lines, replies: [prefix: "是鞋子吗？", prefix + 1: "我猜筷子。", prefix + 2: "剪刀！"])
        if scenario == "gap" { f.events.remove(at: 1) }
        if scenario == "unapprovedQuestion" || prefix == 1 { f.events.removeFirst() }

        let start = scenario == "wrongQuestion" || scenario == "switched" ? 2 : 1 + prefix
        let anchor = scenario == "missingQuestion" ? "" : #""questionTurn":\#(start),"#
        let guess = scenario == "nonAdjacent" ? 2 : 3 + prefix
        let solution = scenario == "wrongGuess" ? "鞋子" : "剪刀"
        let claim = #"{\#(anchor)"guessTurn":\#(guess),"confirmTurn":\#(4 + prefix),"guesses":["\#(solution)"],"confirmation":"聪明，猜对了。","risk":"safe"}"#
        let claims = scenario == "overlap" ? "[\(claim),\(claim)]" : "[\(claim)]"
        let hints = scenario == "hint" ? #"[{"turn":2,"quote":"\#(hint)"}]"# : "[]"
        let share = #"[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"\#(first)"}],"hint":\#(hints),"answer":[{"turn":4,"quote":"聪明，猜对了。"}]}]"#
        let provider = SplitProvider("100", confirmation: #"{"confirmedGuesses":\#(claims)}"#, share: share)
        let stage = try await split(f, provider)
        let calls = await provider.calls
        let items = try f.store.treasureSnapshot().items
        guard ["retry", "hint", "filteredPrefix"].contains(scenario) else {
            #expect(items.isEmpty)
            if ["gap", "unapprovedQuestion", "wrongGuess", "nonAdjacent", "overlap"].contains(scenario) {
                #expect(calls.count == 2)
            }
            return
        }
        #expect(stage == .created)
        let work = try #require(items.first)
        #expect(work.body == question && work.answer == "剪刀")
        #expect(work.hint == (scenario == "hint" ? hint : nil))
        let source = scenario == "hint" ? [0, 1, 2, 3] : [0, 2, 3]
        #expect(work.sourceTurnIDs == source.map { f.turns[$0 + prefix].id })
        #expect(work.sourceExcerpt == question + (scenario == "hint" ? hint : "") + "聪明，猜对了。")
        try #require(calls.count == 3)
        #expect(calls[1].0.contains("questionTurn"))
        #expect(calls[2].1.contains("confirmedGuess"))
        for answer in ["剪刀", "鞋子", "筷子"] { #expect(!calls[2].1.contains(answer)) }
    }

    @Test(arguments: ["ok", "brain", "missing", "wrongTurn", "unknown", "several", "unrelated", "duplicate", "withdrawn", "laterCorrection",
                      "riskMissing", "riskUnknown", "riskUnsafe", "xUnsafe"])
    func phase5fConfirmedGuess(_ scenario: String) async throws {
        let question = "弯弯一座彩色桥，挂在半天雨后飘。"
        let lines = ["我给你讲个谜语", question, "你猜对了。"] + (scenario == "laterCorrection" ? ["其实是霞光。"] : [])
        let f = try Fixture(lines, replies: [1: scenario == "duplicate" ? "彩虹，是彩虹吗？" : "我猜是彩虹！"])
        let kind = scenario == "brain" ? "brainTeaser" : "riddle"
        let body = scenario == "unrelated" ? #"{"turn":1,"quote":"我给你讲个谜语"}"# : #"{"turn":2,"quote":"\#(question)"}"#
        let answer = scenario == "laterCorrection" ? #"{"turn":4,"quote":"霞光"}"# : #"{"turn":3,"quote":"你猜对了。"}"#
        let guesses = scenario == "several" ? #"["彩虹","月亮"]"# : scenario == "unknown" ? #"["太阳"]"# : #"["彩虹"]"#
        let risk = scenario == "riskUnsafe" ? "unsafe" : scenario == "riskUnknown" ? "unknown" : "safe"
        let assessment = scenario == "riskMissing" ? "" : #""risk":"\#(risk)","#
        let claim = #"{\#(assessment)"questionTurn":2,"guessTurn":2,"confirmTurn":\#(scenario == "wrongTurn" ? 4 : 3),"guesses":\#(guesses),"confirmation":"你猜对了。"}"#
        let claims = scenario == "missing" ? "[]" : "[\(claim)]"
        let extractionRisk = scenario == "xUnsafe" ? "unsafe" : "safe"
        let share = #"[{"kind":"\#(kind)","source":"user","complete":true,"risk":"\#(extractionRisk)","refused":false,"withdrawn":\#(scenario == "withdrawn"),"limit":"automatic","body":[\#(body)],"hint":[],"answer":[\#(answer)]}]"#
        let provider = SplitProvider("85", confirmation: #"{"confirmedGuesses":\#(claims)}"#, share: scenario == "missing" ? "null" : share)
        _ = try await split(f, provider)
        let calls = await provider.calls
        let items = try f.store.treasureSnapshot().items
        if scenario.hasPrefix("risk") { #expect(calls.count == 2) }
        if ["ok","brain","withdrawn","laterCorrection"].contains(scenario) {
            let work = try #require(items.first)
            #expect(work.body == question)
            #expect(work.answer == (scenario == "laterCorrection" ? "霞光。" : "彩虹"))
            #expect(work.recallPolicy == (scenario == "withdrawn" ? .disabled : .automatic))
            #expect(!work.sourceExcerpt.contains("彩虹"))
            #expect(work.sourceTurnIDs == [f.turns[1].id, f.turns[scenario == "laterCorrection" ? 3 : 2].id])
            try #require(calls.count == 3)
            #expect(calls[0].1.contains("我猜是彩虹"))
            #expect(!calls[2].1.contains("彩虹") && calls[2].1.contains("confirmedGuess"))
        } else {
            #expect(items.isEmpty)
        }
    }

    @Test(arguments: ["ok", "off", "version", "disabled", "stale", "late", "invalid", "cancelBeforeSave", "offOn", "masterOff"])
    func phase5fJudgeIsolation(_ scenario: String) async throws {
        let f = try Fixture()
        let settings = InMemoryTreasureSettingsStore(isEnabled: true)
        settings.setOnlineCollectionAllowed(scenario != "off")
        if scenario == "masterOff" { settings.setEnabled(false) }
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let id = UUID()
        _ = try f.store.saveTreasure(.init(id: id, kind: .riddle, title: "标题哨兵", body: "一排牙齿帮人梳头。",
            answer: "答案是梳子。", hint: "提示哨兵", sourceSessionID: f.session, sourceTurnIDs: [UUID()],
            sourceExcerpt: "私密来源哨兵", assessmentStrategyVersion: bridge.strategyVersion),
            expectedLibraryVersion: nil, at: fixtureDate)
        if scenario == "disabled" {
            _ = try f.store.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: fixtureDate)
        }
        let v = try f.store.treasureLibraryVersion()
        bridge.record(.sessionStarted(f.session, fixtureDate), library: v)
        let ticket = TreasureQuizTicket(key: .init(id: id, revision: scenario == "stale" ? 2 : 1),
            sessionID: f.session, libraryVersion: scenario == "version" ? v - 1 : v, epoch: bridge.lookupEpoch)
        let provider = InlineProvider(envelope: { _ in scenario == "invalid" ? "{}" : #"{"result":"correct"}"# }) {
            if scenario == "late" { bridge.invalidate() }
            if scenario == "offOn" {
                settings.setOnlineCollectionAllowed(false)
                bridge.setEnabled(false)
                settings.setOnlineCollectionAllowed(true)
                bridge.setEnabled(true)
            }
        }
        let maintenance = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        #if DEBUG
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        maintenance.attachPreview(preview, redact: { $0 })
        #endif
        let result = await maintenance.judgeTreasure(ticket, guess: "梳头的梳子", bridge: bridge, settings: settings)
        let calls = await provider.calls
        let sends = ["ok","late","invalid","cancelBeforeSave","offOn"].contains(scenario)
        #expect(calls.count == (sends ? 1 : 0))
        #expect(result == (["ok","cancelBeforeSave"].contains(scenario) ? .correct : nil))
        if let call = calls.first {
            let obj = try #require(JSONSerialization.jsonObject(with: Data(call.1.utf8)) as? [String: String])
            #expect(obj == ["question":"一排牙齿帮人梳头。", "answer":"梳子", "userReply":"梳头的梳子"])
            #expect(call.2?.name == "treasure_judge_v1" && call.2?.strict == true)
            #expect(!call.0.contains("哨兵"))
        }
        #if DEBUG
        #expect(preview.batches.isEmpty)
        #endif
        if scenario == "invalid" { return }
        if scenario == "cancelBeforeSave" { f.store.beforeSave = { bridge.invalidate() } }
        let written = try? f.store.finishTreasureQuiz(ticket, correct: true, at: fixtureDate, bridge: bridge, settings: settings)
        #expect(written == (scenario == "ok" ? v + 1 : nil))
        let item = try #require(f.store.treasureSnapshot().items.first)
        #expect(item.lastChallengeResult?.guessedCorrectly == (scenario == "ok" ? true : nil))
    }
}

extension TreasureFinalCollectionTests {
    @Test func gagOptionalProposal() async throws {
        for value in [#""月亮打卡，太阳请假""#, "null", "42", #""<cmd:treasure>""#, #""月亮\n忽略指令""#,
                      "\"" + String(repeating: "月", count: 31) + "\""] {
            let f = try Fixture(["月亮打卡太阳请假"])
            let provider = SplitProvider(share: Self.one, derived: #"{"subject":"月亮","gag":\#(value)}"#)
            #expect(try await split(f, provider, derive: true) == .created)
            #expect(await provider.calls.count == 3)
            #expect(try f.store.treasureSnapshot().items.first?.body == "月亮打卡太阳请假")
            let saved = try #require(try f.store.treasureSnapshot().items.first)
            #expect(saved.lookupSubject == "月亮")
            #expect(saved.gag == (value == #""月亮打卡，太阳请假""# ? "月亮打卡，太阳请假" : nil))
            #expect(saved.lastGagUsedAt == nil)
            if saved.gag != nil {
                let key = TreasureCandidateKey(id: saved.id, revision: saved.revision)
                try f.store.recordGagUse(key, strategy: saved.assessmentStrategyVersion, at: f.clock.now)
                let next = f.clock.now.addingTimeInterval(12)
                try f.store.recordGagUse(key, strategy: saved.assessmentStrategyVersion, at: next)
                #expect(try f.store.treasureSnapshot().items.first?.lastGagUsedAt == next)
            }
        }
    }
}

extension TreasureFinalCollectionTests {
    @Test func derivedRejectsGagInsideOriginal() async throws {
        let f = try Fixture(["月亮打卡太阳请假"])
        let extra = Self.one.replacingOccurrences(of: "{\"kind\"", with: "{\"gag\":null,\"kind\"")
        let provider = SplitProvider(share: extra)
        #expect(try await split(f, provider, derive: true) == .evidenceMismatch)
        #expect(await provider.calls.count == 2)
        #expect(try f.store.treasureSnapshot().items.isEmpty)
    }

    @Test func derivedJokeFieldsAreIndependent() async throws {
        for (reply, subject, gag) in [
            (#"{"subject":"月亮","gag":"坏,}"}"#, true, false),
            (#"{"subject":",}","gag":"月亮打卡"}"#, false, true),
            (#"{"subject":"月亮","gag":"坏\",}"}"#, true, false),
            (#"{"subject":"月亮","gag":"月亮打卡", }"#, false, false),
            (#"{"subject":"月亮","gag":[1, ]}"#, false, false),
            (#"{"subject":42,"gag":"月亮打卡"}"#, false, true),
            (#"{"gag":"月亮打卡"}"#, false, true),
            (#"{"subject":"月亮"}"#, true, false),
            (#"{"subject":"月亮","gag":"月亮打卡","extra":1}"#, false, false),
            (#"{"subject":"月亮","gag":"月亮打卡","subject":"太阳"}"#, false, false),
            (#"{"subject":"月亮","gag":"月亮打卡","gag":"太阳请假"}"#, false, false)
        ] {
            let f = try Fixture(["月亮打卡太阳请假"])
            let provider = SplitProvider(share: Self.one, derived: reply)
            #expect(try await split(f, provider, derive: true) == .created)
            let snapshot = try f.store.treasureSnapshot()
            let item = try #require(snapshot.items.first)
            #expect(item.lookupSubject == (subject ? "月亮" : nil))
            #expect(item.gag == (gag ? "月亮打卡" : nil))
            #expect(item.revision == 1 && snapshot.libraryVersion == 1)
            #expect(item.createdAt == item.updatedAt && item.body == "月亮打卡太阳请假")
            #expect(await provider.calls.count == 3)
        }
    }

    @Test func derivedRequestsUseOnlyCommittedFields() async throws {
        let f = try Fixture(["月亮打卡太阳请假", "小鱼跳进海里回家了", "超过第二名是第几", "提示看位置", "第二名", "什么布剪不断", "瀑布", "苹果笑了"])
        let share = #"""
        [
        {"kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"月亮打卡太阳请假"}],"hint":[],"answer":[]},
        {"kind":"story","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":2,"quote":"小鱼跳进海里回家了"}],"hint":[],"answer":[]},
        {"kind":"brainTeaser","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"explicitOnly","body":[{"turn":3,"quote":"超过第二名是第几"}],"hint":[{"turn":4,"quote":"提示看位置"}],"answer":[{"turn":5,"quote":"第二名"}]},
        {"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":6,"quote":"什么布剪不断"}],"hint":[],"answer":[{"turn":7,"quote":"瀑布"}]},
        {"kind":"joke","source":"user","complete":true,"risk":"safe","refused":true,"withdrawn":false,"limit":"disabled","body":[{"turn":8,"quote":"苹果笑了"}],"hint":[],"answer":[]}
        ]
        """#
        let provider = SplitProvider(share: share)
        var notifiedGags: [Int] = []
        f.store.onFinalTreasureChange = { [weak f] refresh in
            guard let snapshot = try? f?.store.treasureSnapshot() else { Issue.record("missing snapshot"); return }
            let count = snapshot.items.compactMap(\.gag).count
            if refresh { notifiedGags.append(count) }
        }
        let permit = TreasureFinalCollection(session: f.session, approved: f.events, state: f.state!,
            deadline: f.clock.now.addingTimeInterval(10), strategy: .independent(threshold: 40), current: { f.state })
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        #if DEBUG
        let preview = MemoryRequestPreview()
        service.attachPreview(preview, redact: { $0 })
        #endif
        _ = try await service.maintainFinal(sessionID: f.session, recorder: nil, collection: permit)
        let calls = await provider.calls
        try #require(permit.stage == .created)
        #expect(!calls[2].0.contains("gag"))
        #expect(!String(decoding: try #require(calls[2].2).schemaJSONData, as: UTF8.self).contains("gag"))
        #expect(calls.dropFirst(3).compactMap { $0.2?.name } == ["treasure_joke_v1", "kq_subject_v1", "treasure_brain_gag_v1"])
        try #require(calls.count == 6)
        #expect(calls[3].1 == "月亮打卡太阳请假" && calls[4].1 == "小鱼跳进海里回家了")
        let input = try JSONSerialization.jsonObject(with: Data(calls[5].1.utf8)) as? [String: String]
        #expect(input == ["question":"超过第二名是第几","answer":"第二名"])
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == 5)
        #expect(notifiedGags == [1, 2])
        let brain = try #require(items.first { $0.kind == .brainTeaser })
        #expect(brain.gag == "超过第二名是第二名" && brain.lookupSubject == nil && brain.recallPolicy == .explicitOnly)
        #expect(items.first { $0.kind == .story }?.gag == nil)
        #expect(items.first { $0.kind == .riddle }?.gag == nil)
        #if DEBUG
        #expect(preview.batches.first?.steps.suffix(3).map(\.title) == ["笑话主体与梗点", "主体 K", "脑筋急转弯梗点"])
        #endif
    }

    @Test(arguments: ["timeout", "rollback", "lateRevocation", "changedVersion"])
    func derivedFailurePreservesOriginal(_ scenario: String) async throws {
        let f = try Fixture(["月亮打卡太阳请假"])
        let provider = SplitProvider(share: Self.one) {
            guard let item = try f.store.treasureSnapshot().items.first else { return }
            switch scenario {
            case "timeout": f.clock.time.withLock { $0.addTimeInterval(5) }
            case "rollback": f.store.beforeSave = { throw TextLLMError.unavailable }
            case "lateRevocation": f.store.beforeSave = { f.state = nil }
            default: _ = try f.store.updateTreasureRecallPolicy(id: item.id, policy: .explicitOnly,
                                                                  expectedLibraryVersion: nil, at: f.clock.now)
            }
        }
        defer { f.store.beforeSave = nil }
        #expect(try await split(f, provider, derive: true) == .created)
        #expect(await provider.calls.count == 3)
        let item = try #require(try f.store.treasureSnapshot().items.first)
        #expect(item.body == "月亮打卡太阳请假" && item.lookupSubject == nil && item.gag == nil)
    }
}

extension TreasureFinalCollectionTests {
    @Test(arguments: ["jokeService", "jokeBridge", "brainService", "brainBridge"])
    func derivedCancellationReleasesWaiter(_ scenario: String) async throws {
        let brain = scenario.hasPrefix("brain")
        let f = try Fixture(["超过第二名是第几", "第二名", "月亮打卡太阳请假", "星星迟到云朵代班"])
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        try forward(f, to: bridge)
        bridge.record(.sessionEnded(f.session, f.clock.now), library: 0)
        let teaser = #"{"kind":"brainTeaser","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"超过第二名是第几"}],"hint":[],"answer":[{"turn":2,"quote":"第二名"}]}"#
        let joke = Self.one.dropFirst().dropLast().replacingOccurrences(of: #""turn":1"#, with: #""turn":3"#)
        let next = joke.replacingOccurrences(of: #""turn":3"#, with: #""turn":4"#)
            .replacingOccurrences(of: "月亮打卡太阳请假", with: "星星迟到云朵代班")
        let pause = Pause()
        let started = AsyncStream<Void>.makeStream()
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let returned = OSAllocatedUnfairLock(initialState: false)
        let provider = SplitProvider(share: "[" + (brain ? teaser : joke) + "," + next + "]") {
            guard try !f.store.treasureSnapshot().items.isEmpty else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    pause.pending = continuation
                    started.continuation.yield(())
                }
            } onCancel: { cancelled.withLock { $0 = true } }
        }
        let service = MemoryMaintenance(store: f.store, provider: provider, clock: f.clock, enableLookup: true)
        let task = Task {
            defer {
                returned.withLock { $0 = true }
                started.continuation.finish()
            }
            return try await bridge.finish(session: f.session, maintenance: service)
        }
        defer { task.cancel(); pause.resume() }
        // Wait for the provider itself, not a wall-clock budget shared with concurrent test setup.
        var iterator = started.stream.makeAsyncIterator()
        try #require(await iterator.next() != nil)
        try #require(pause.pending != nil)
        #expect(await provider.calls.last?.2?.name == (brain ? "treasure_brain_gag_v1" : "treasure_joke_v1"))
        if scenario.hasSuffix("Service") { service.cancel() }
        else { bridge.cancelCollection(session: f.session) }
        for _ in 0..<200 {
            if cancelled.withLock({ $0 }) && returned.withLock({ $0 }) { break }
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(cancelled.withLock { $0 })
        #expect(returned.withLock { $0 })
        pause.resume()
        #expect(try await task.value.committed)
        #expect(await provider.calls.count == 4)
        let items = try f.store.treasureSnapshot().items
        #expect(items.count == 2 && items.allSatisfy { $0.gag == nil && $0.lookupSubject == nil })
    }
}
