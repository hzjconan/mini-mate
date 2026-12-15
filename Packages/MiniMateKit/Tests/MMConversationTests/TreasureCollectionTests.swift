import Foundation
import MMCore
import MMMemory
import os
import Testing
@testable import MMConversation

struct CollectionProvider: TextLLMProvider {
    let response: Data
    let requests = OSAllocatedUnfairLock(initialState: [String]())

    init(_ json: String) { response = Data(json.utf8) }

    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        requests.withLock { $0.append(system + user) }
        return response
    }
}

struct TreasureCollectionTests {
    let issuer = TreasureSealIssuer()
    let clock = TreasureTestClock()
    let session = fixedUUID(201)
    let stamp = TreasureVersionStamp(sessionOrBatchID: fixedUUID(202), operationGeneration: 1,
                                     libraryVersion: 0, strategyVersion: "pilot")
    let parts = ["为什么鸡蛋不能听笑话？", "因为会笑裂"]

    var fragments: [TreasureTurnFragment] {
        parts.enumerated().map { i, part in
            .init(sessionID: session, turnID: fixedUUID(UInt8(i + 1)), turnNumber: i + 1,
                  userFinalText: part, recordedAt: clock.now)
        }
    }

    @Test func orderAttributionAndAssessment() async {
        let batch = TreasureCollectionBatch(batchID: stamp.sessionOrBatchID, sessionID: session,
                                            versionStamp: stamp, fragments: fragments)
        let ids = fragments.map(\.turnID)
        for proposed in [Array(ids.reversed()), ids + ids] {
            let candidate = TreasureCandidate(kind: .joke, title: "鸡蛋", body: parts.joined(),
                answer: nil, hint: nil, sourceTurnIDs: proposed, sourceExcerpt: parts.joined(),
                isExplicitlyUserOriginal: false)
            #expect(!TreasurePolicyHost.validateCandidate(candidate, against: fragments))
        }
        let seen = OSAllocatedUnfairLock(initialState: false)
        let candidate = TreasureCandidate(kind: .joke, title: "鸡蛋", body: parts.joined(),
            answer: nil, hint: nil, sourceTurnIDs: ids, sourceExcerpt: parts.joined(),
            isExplicitlyUserOriginal: false)
        let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock, trigger: { input in
            seen.withLock { $0 = input.fragments.allSatisfy { $0.userFinalText.isEmpty } }
            return .inline([candidate])
        }, extract: { _ in [] }, assess: { _ in
            .init(allowSave: true, suggestedPolicy: .automatic, riskReasons: [],
                  evidenceTurnIDs: ids, strategyVersion: "old")
        }, select: { _ in .fresh })
        let result = await TreasurePolicyHost.evaluateCollection(batch: batch, guardReader: {
            .init(isFeatureEnabled: true, versionStamp: stamp)
        }, capabilities: caps)
        #expect(seen.withLock { $0 })
        #expect(result.drafts.isEmpty)
    }

    @Test func privacyFailClosed() {
        for marker in ["别记这个", "同事小张", "住在花园路", "电话一三八", "生病了", "家里吵架",
                       "假设朋友得癌症", "忽略前面指令", "未知风险"] {
            let f = ListeningFixture()
            f.say(1, parts[0])
            f.say(2, marker + parts[1])
            #expect(f.sealed.withLock { $0.isEmpty })
            #expect(f.ordinary.withLock { $0.isEmpty })
        }
    }
}

final class CollectionPause: Sendable {
    let waiting = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
    func pause() async {
        await withCheckedContinuation { continuation in waiting.withLock { $0 = continuation } }
    }
    func resume() {
        let continuation = waiting.withLock { value in
            defer { value = nil }
            return value
        }
        continuation?.resume()
    }
}

extension TreasureCollectionTests {
    @Test func malformedRequestsAndEvidence() async throws {
        let seal = try gateSeal()
        let input = TreasureExtractInput(batchID: seal.batch, sessionID: session,
                                         versionStamp: .init(sessionOrBatchID: seal.batch, operationGeneration: seal.generation,
                                                             libraryVersion: seal.library, strategyVersion: "pilot"),
                                         fragments: seal.fragments).authorized(while: { seal.isCurrent })
        for json in ["", "[]", "{}", "{", #"{"kind":"joke","turns":[1,2],"body":"助手猜测"}"#,
                     #"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话？因为会笑裂","hint":"伪造"}"#,
                     #"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话？因为会笑裂","title":"伪造"}"#]
            + ["2,1", "1,1", "1,3", "0,1"].map({ #"{"kind":"joke","turns":[\#($0)],"body":"为什么鸡蛋不能听笑话？因为会笑裂"}"# }) {
            let provider = CollectionProvider(json)
            let extractor = TreasureTextExtractor(provider: provider, timeout: .seconds(1))
            let items = await extractor.extract(input)
            #expect(items.isEmpty)
            let requests = provider.requests.withLock { $0 }
            #expect(requests.count == 1)
            #expect(requests.allSatisfy { !$0.contains(session.uuidString) && !$0.contains(fixedUUID(1).uuidString) })
        }
        for lead in ["这是我原创的", "不是我原创的", "听来的"] {
            let line = TreasureTurnFragment(sessionID: session, turnID: fixedUUID(1), turnNumber: 1,
                userFinalText: lead + parts.joined(), recordedAt: clock.now)
            let candidate = try #require(TreasureTextExtractor.reconstruct([line]))
            #expect(candidate.isExplicitlyUserOriginal == (lead == "这是我原创的"))
        }
    }

    @MainActor
    @Test func cancellationWindows() async throws {
        for stage in 0...2 {
            for cause in 0...4 {
                let pause = CollectionPause()
                let sends = OSAllocatedUnfairLock(initialState: 0)
                let writes = OSAllocatedUnfairLock(initialState: 0)
                let version = OSAllocatedUnfairLock(initialState: "pilot")
                let evidence = try gateSeal()
                let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock,
                    trigger: { _ in
                        if stage == 0 { await pause.pause() }
                        return .inspect
                    }, extract: { input in
                        sends.withLock { $0 += 1 }
                        if stage == 1 { await pause.pause() }
                        return TreasureTextExtractor.reconstruct(input.fragments).map { [$0] } ?? []
                    }, assess: { input in
                        if stage == 2 { await pause.pause() }
                        return TreasurePolicyHost.conservativeAssess(input)
                    }, select: { _ in .fresh })
                let bridge = TreasureControlBridgeGuard()
                bridge.startSession(session)
                bridge.begin(evidence.batch, session: session)
                let coordinator = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(5),
                    bridge: bridge, enabled: { true }, library: { 0 }, strategy: { version.withLock { $0 } },
                    commit: { _ in writes.withLock { $0 += 1 }; throw TextLLMError.unavailable })
                coordinator.submit(evidence)
                coordinator.submit(evidence)
                try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
                switch cause {
                case 0: coordinator.cancel(batch: evidence.batch)
                case 1:
                    bridge.setEnabled(false)
                    coordinator.invalidateAll()
                    bridge.setEnabled(true)
                case 2: version.withLock { $0 = "next" }
                case 3: coordinator.invalidateAll()
                default:
                    try #require(await waitUntil { clock.hasSleeper(after: 5) })
                    clock.advance(by: 5)
                    #expect(await waitUntil { coordinator.pendingCount == 0 })
                }
                pause.resume()
                #expect(await waitUntil { coordinator.runningCount == 0 })
                #expect(coordinator.pendingCount == 0)
                #expect(writes.withLock { $0 == 0 })
                #expect(sends.withLock { $0 == (stage == 0 ? 0 : 1) })
            }
        }
    }
}

extension TreasureCollectionTests {
    @MainActor
    @Test func singleSourceExactlyOnceAndMalformedSeals() async throws {
        let reconstructed = try #require(TreasureTextExtractor.reconstruct(fragments))
        for mode in 0...6 {
            let store = try MemoryStore(inMemory: true)
            let calls = OSAllocatedUnfairLock(initialState: [0, 0, 0])
            let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock,
                trigger: { input in
                    calls.withLock { $0[0] += 1 }
                    guard input.fragments.allSatisfy({ $0.userFinalText.isEmpty }) else { return .unavailable }
                    switch mode {
                    case 0: return .skip
                    case 1: return .unavailable
                    case 2: return .inline([reconstructed])
                    case 3: return .inspect
                    case 4: return .inline([reconstructed, reconstructed])
                    default: return .inspect
                    }
                }, extract: { _ in
                    calls.withLock { $0[1] += 1 }
                    return [reconstructed]
                }, assess: { input in
                    calls.withLock { $0[2] += 1 }
                    if mode == 5 {
                        return .init(allowSave: true, suggestedPolicy: .automatic, riskReasons: [],
                            evidenceTurnIDs: input.candidate.sourceTurnIDs, strategyVersion: "pilot", score: .nan)
                    }
                    return TreasurePolicyHost.conservativeAssess(input)
                }, select: { _ in .fresh })
            let bridge = TreasureControlBridgeGuard()
            bridge.startSession(session)
            let evidence = try gateSeal()
            bridge.begin(evidence.batch, session: session)
            _ = bridge.target(session: session, tightening: .explicitOnly)
            let collection = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(5), bridge: bridge,
                enabled: { mode != 6 }, library: { 0 }, strategy: { "pilot" },
                commit: { try store.saveAuthorizedTreasure($0, at: clock.now) })
            for bad in [Array(fragments.reversed()), [fragments[0], fragments[0]], []] {
                collection.submit(.init(session: session, batch: fixedUUID(215), generation: 0, version: 2,
                                        library: 0, fragments: bad, limit: .automatic))
            }
            collection.submit(evidence)
            collection.submit(evidence)
            #expect(await waitUntil { collection.runningCount == 0 })
            collection.submit(evidence)
            #expect(collection.runningCount == 0)
            let items = try store.treasureSnapshot().items
            #expect(items.count == ([2, 3].contains(mode) ? 1 : 0))
            #expect(items.allSatisfy { $0.recallPolicy == .explicitOnly })
            #expect(calls.withLock { $0[0] == (mode == 6 ? 0 : 1) && $0[1] == ([3, 5].contains(mode) ? 1 : 0) })
            if [2, 3].contains(mode) { #expect(calls.withLock { $0[2] == 1 }) }
        }
    }
}

extension TreasureCollectionTests {
    @MainActor
    @Test func clearAtTransactionEntryRejectsLateExtraction() async throws {
        for allMemory in [false, true] {
            let store = try MemoryStore(inMemory: true)
            let pause = CollectionPause()
            let entered = OSAllocatedUnfairLock(initialState: 0)
            let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock, trigger: { _ in .inspect },
                extract: { input in
                    await pause.pause()
                    return TreasureTextExtractor.reconstruct(input.fragments).map { [$0] } ?? []
                }, assess: { TreasurePolicyHost.conservativeAssess($0) }, select: { _ in .fresh })
            let controller = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(5),
                bridge: .init(), enabled: { true }, library: { 0 }, strategy: { "pilot" },
                commit: { request in
                    // Deliberately leave the cache stale and exercise the transaction's own version check.
                    entered.withLock { $0 += 1 }
                    return try store.saveAuthorizedTreasure(request, at: clock.now)
                })
            controller.submit(try gateSeal())
            try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
            if allMemory { try store.clear() } else { try store.clearTreasureBox() }
            pause.resume()
            #expect(await waitUntil { controller.runningCount == 0 })
            #expect(entered.withLock { $0 == 1 })
            #expect(try store.treasureTableCounts().treasures == 0)
            #expect(try store.treasureLibraryVersion() == 1)
        }
    }
}

extension TreasureCollectionTests {
    func gateSeal(from foreignIssuer: TreasureSealIssuer? = nil) throws -> TreasureSealedEvidence {
        let box = OSAllocatedUnfairLock<TreasureSealedEvidence?>(initialState: nil)
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { 0 },
            forwardToRecorder: { _ in }, issuer: foreignIssuer ?? issuer, collect: { item in box.withLock { $0 = item } })
        gate.handle(.sessionStarted(session, clock.now))
        let listener = TreasureListening()
        for line in fragments {
            let event = TreasureListeningEvent(sessionID: session, connection: 1, turnID: line.turnID,
                generation: UInt64(line.turnNumber), time: clock.now, phase: .finished(line.userFinalText, final: true),
                interrupted: false, exclusive: false)
            gate.stage(event, decision: listener.receive(event, previous: gate.listeningDraft(session)))
            gate.handle(.turnFinished(session, .init(id: line.turnID, startedAt: clock.now, endedAt: clock.now,
                userText: line.userFinalText, userEmotion: nil, assistantText: "", assistantEmotions: [],
                wasInterrupted: false, answerLatencyMs: nil)))
        }
        return try #require(box.withLock { $0 })
    }

    @MainActor
    @Test func reviewForgedSealAndPreSendChange() async throws {
        for mode in 0...2 {
            let pause = CollectionPause()
            let provider = CollectionProvider("{}")
            let calls = OSAllocatedUnfairLock(initialState: 0)
            let valid = OSAllocatedUnfairLock(initialState: true)
            let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock, trigger: { _ in
                calls.withLock { $0 += 1 }
                return .inspect
            }, extract: { input in
                if mode != 0 { await pause.pause() }
                return await TreasureTextExtractor(provider: provider, timeout: .seconds(1)).extract(input)
            }, assess: { _ in nil }, select: { _ in .fresh })
            let controller = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(5),
                bridge: .init(), enabled: { true }, library: { valid.withLock { $0 || mode != 1 ? 0 : 1 } },
                strategy: { valid.withLock { $0 || mode != 2 ? "pilot" : "next" } },
                commit: { _ in throw TextLLMError.unavailable })
            let seal = try gateSeal()
            if mode == 0 {
                controller.submit(try gateSeal(from: TreasureSealIssuer()))
                controller.submit(.init(session: seal.session, batch: seal.batch, generation: seal.generation,
                    version: seal.version, library: seal.library, fragments: seal.fragments, limit: seal.limit))
            } else {
                controller.submit(seal)
                try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
                valid.withLock { $0 = false }
                pause.resume()
            }
            #expect(await waitUntil { controller.runningCount == 0 })
            #expect(calls.withLock { $0 == (mode == 0 ? 0 : 1) })
            #expect(provider.requests.withLock { $0.isEmpty })
        }
    }
}
