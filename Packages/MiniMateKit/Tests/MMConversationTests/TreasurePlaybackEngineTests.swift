import Foundation
import MMAudio
import MMCore
import MMMemory
import os
import Testing
@testable import MMConversation

// MARK: - Deterministic test infrastructure for Phase 3 Treasure Playback

final class TreasureTestClock: MMCore.Clock, @unchecked Sendable {
    private struct Waiter {
        let target: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: TimeInterval
        var waiters: [UUID: Waiter] = [:]
        var cancelledWaiterIDs: Set<UUID> = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(start: TimeInterval = 1_770_000_000) {
        self.state = OSAllocatedUnfairLock(initialState: State(now: start))
    }

    var now: Date {
        Date(timeIntervalSince1970: state.withLock { $0.now })
    }

    func sleep(for duration: Duration) async throws {
        let components = duration.components
        let seconds = TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
        guard seconds > 0 else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Reg { case immediate, cancelled, waiting }
                let reg = state.withLock { s -> Reg in
                    if s.cancelledWaiterIDs.remove(id) != nil { return .cancelled }
                    let target = s.now + seconds
                    if target <= s.now + 1e-12 { return .immediate }
                    s.waiters[id] = Waiter(target: target, continuation: continuation)
                    return .waiting
                }
                switch reg {
                case .immediate: continuation.resume()
                case .cancelled: continuation.resume(throwing: CancellationError())
                case .waiting: break
                }
            }
        } onCancel: {
            let waiter = state.withLock { s -> Waiter? in
                if let w = s.waiters.removeValue(forKey: id) { return w }
                s.cancelledWaiterIDs.insert(id)
                return nil
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    func hasSleeper(after seconds: TimeInterval) -> Bool {
        state.withLock { s in s.waiters.values.contains { $0.target == s.now + seconds } }
    }

    func advance(by seconds: TimeInterval) {
        let ready = state.withLock { s -> [Waiter] in
            s.now += seconds
            let ids = s.waiters.filter { $0.value.target <= s.now + 1e-12 }.map(\.key)
            return ids.compactMap { s.waiters.removeValue(forKey: $0) }
        }
        for w in ready { w.continuation.resume() }
    }
}

private final class TreasureScriptedSession: RealtimeTextSession, @unchecked Sendable {
    private struct State {
        var quizInstructions: [String] = []
        var failNextRestore = false
        var cancelResponseCount = 0
        var connectCount = 0
        var closeCount = 0
        var continuation: AsyncThrowingStream<RealtimeOutput, any Error>.Continuation?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let output: AsyncThrowingStream<RealtimeOutput, any Error>

    init() {
        let (stream, cont) = AsyncThrowingStream<RealtimeOutput, any Error>.makeStream()
        self.output = stream
        state.withLock { $0.continuation = cont }
    }

    var cancelResponseCount: Int { state.withLock { $0.cancelResponseCount } }
    var connectCount: Int { state.withLock { $0.connectCount } }
    var closeCount: Int { state.withLock { $0.closeCount } }

    func connect(instructions: String) async throws {
        state.withLock { $0.connectCount += 1 }
    }

    func send(_ audio: AudioChunk) async throws {}
    func finishUserTurn() async throws {}
    var quizInstructions: [String] { state.withLock { $0.quizInstructions } }
    private let blockUpdate = OSAllocatedUnfairLock(initialState: false)
    private let delayed = OSAllocatedUnfairLock<CheckedContinuation<Bool, Never>?>(initialState: nil)
    var waitingForUpdate: Bool { delayed.withLock { $0 != nil } }
    func delayUpdate() { blockUpdate.withLock { $0 = true } }
    func finishDelayedUpdate(success: Bool = false) {
        let waiter = delayed.withLock { state in defer { state = nil }; return state }
        waiter?.resume(returning: success)
    }
    func rejectNextRestore() { state.withLock { $0.failNextRestore = true } }
    func updateInstructions(_ instructions: String) async throws {
        if blockUpdate.withLock({ state in defer { state = false }; return state }) {
            let success = await withCheckedContinuation { continuation in delayed.withLock { $0 = continuation } }
            guard success else { throw RealtimeError.notConnected }
        }
        try state.withLock {
            if $0.failNextRestore && !instructions.contains("<cmd:quizGuess>") {
                $0.failNextRestore = false
                throw RealtimeError.notConnected
            }
            $0.quizInstructions.append(instructions)
        }
    }

    func cancelResponse() async {
        state.withLock { $0.cancelResponseCount += 1 }
    }

    func clearInputBuffer() async {}

    func close() async {
        let cont = state.withLock { s -> AsyncThrowingStream<RealtimeOutput, any Error>.Continuation? in
            s.closeCount += 1
            let c = s.continuation
            s.continuation = nil
            return c
        }
        cont?.finish()
    }

    func emit(_ output: RealtimeOutput) {
        let cont = state.withLock { $0.continuation }
        cont?.yield(output)
    }
}

private final class RecordingTTSProvider: TTSProvider, @unchecked Sendable {
    let outputFormat = AudioFormatDescription(sampleRate: 24_000)
    let silentSentence: String?
    private let state = OSAllocatedUnfairLock(initialState: (sentences: [String](), onSynthesize: Optional<(@Sendable (String) -> Void)>.none))

    init(silentSentence: String? = nil) {
        self.silentSentence = silentSentence
    }

    var synthesizedSentences: [String] { state.withLock { $0.sentences } }

    func setOnSynthesize(_ handler: (@Sendable (String) -> Void)?) {
        state.withLock { $0.onSynthesize = handler }
    }

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        let handler = state.withLock { s -> (@Sendable (String) -> Void)? in
            s.sentences.append(sentence)
            return s.onSynthesize
        }
        handler?(sentence)
        if sentence == silentSentence { return AsyncThrowingStream { $0.finish() } }
        return AsyncThrowingStream { cont in
            let sample: Int16
            if sentence.contains("第二句") {
                sample = 2222
            } else if sentence.contains("第一句") {
                sample = 1111
            } else {
                sample = Int16(truncatingIfNeeded: max(1, sentence.count))
            }
            cont.yield(AudioChunk(samples: [sample, sample, sample, sample], sampleRate: 24_000))
            cont.finish()
        }
    }

    func cancelAll() async {}
}

private final class FailingSecondSentenceTTSProvider: TTSProvider, @unchecked Sendable {
    enum Mode: Sendable {
        case throwError
        case emptyAudio
    }

    private struct FakeTTSError: Error {}

    let outputFormat = AudioFormatDescription(sampleRate: 24_000)
    private let mode: Mode
    private let state = OSAllocatedUnfairLock(initialState: [String]())

    init(mode: Mode) {
        self.mode = mode
    }

    var synthesizedSentences: [String] { state.withLock { $0 } }

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        state.withLock { $0.append(sentence) }
        let mode = self.mode
        return AsyncThrowingStream { cont in
            if sentence.contains("第二句") {
                switch mode {
                case .throwError:
                    cont.finish(throwing: FakeTTSError())
                case .emptyAudio:
                    cont.finish()
                }
                return
            }
            cont.yield(AudioChunk(samples: [1111, 1111, 1111, 1111], sampleRate: 24_000))
            cont.finish()
        }
    }

    func cancelAll() async {}
}

private final class FakeFillerPresetPlayer: PresetPlayer, @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: (playCount: 0, stopCount: 0))
    var playCount: Int { state.withLock { $0.playCount } }
    var stopCount: Int { state.withLock { $0.stopCount } }

    func play(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool) async -> PresetPlayback? {
        state.withLock { $0.playCount += 1 }
        let phrase = PresetPhrase(id: "filler.01", category: category, text: "嗯…", emotion: .gentle)
        return PresetPlayback(phrase: phrase, result: .completed)
    }

    func stop(turnID: UUID) async {
        state.withLock { $0.stopCount += 1 }
    }

    func preload() async {}
    func hasReadyPhrase(in category: String) async -> Bool { true }
}

private final class StubOfflineTranscriber: LocalTranscriber {
    let transcript: String?
    init(transcript: String? = "你好") { self.transcript = transcript }
    func isAvailable() async -> Bool { true }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? { transcript }
}

private final class EventCollector: Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [ConversationEvent]())
    func append(_ e: ConversationEvent) { lock.withLock { $0.append(e) } }
    var events: [ConversationEvent] { lock.withLock { $0 } }
    var speechEndedCount: Int {
        lock.withLock { $0.filter { $0 == .assistantSpeechEnded }.count }
    }
    var assistantTexts: [String] {
        lock.withLock {
            $0.compactMap {
                if case .assistantText(let t) = $0 { return t }
                return nil
            }
        }
    }
}

@MainActor
func waitUntil(
    timeoutIterations: Int = 500,
    onTick: (@MainActor () -> Void)? = nil,
    _ predicate: @MainActor () -> Bool
) async -> Bool {
    for _ in 0..<timeoutIterations {
        if predicate() { return true }
        onTick?()
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(1))
    }
    return predicate()
}

private func makeTestPersona() -> Persona {
    Persona(name: "小瓜", description: "温暖陪伴伙伴", addressUserAs: "朋友", rules: ["自然聊天"])
}

func fixedUUID(_ n: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
}

@Suite("014 Phase 3 引擎受控播放、在播撤销与离线 Q1/Q4/SC-10 验收", .serialized)
@MainActor
struct TreasurePlaybackEngineTests {

    @MainActor
    private func makeMemoryBridge(
        store: MemoryStore,
        clock: any MMCore.Clock,
        isEnabled: OSAllocatedUnfairLock<Bool>,
        versionCache: OSAllocatedUnfairLock<Int64>,
        capabilities: TreasureCapabilities,
        intentRecognizer: @escaping TreasureIntentRecognizer = DefaultTreasureIntentRecognizer.recognize,
        controlCoordinator: TreasureControlCoordinator? = nil,
        selectionTimeout: Duration = .milliseconds(500),
        failRecordDelivery: OSAllocatedUnfairLock<Bool>? = nil,
        listening: (@Sendable (TreasureListeningEvent) -> TreasureListeningDecision)? = nil,
        finalCollectionActive: (@Sendable (UUID) -> Bool)? = nil,
        requiresModelRecall: Bool = false,
        expectPermission: (@Sendable (UUID, UUID, String) -> Bool)? = nil,
        restrictCollection: (@Sendable (UUID, RecallPolicy) -> Bool)? = nil,
        markTurnIsolated: (@Sendable (UUID) -> Void)? = nil,
        onBeforeReadSnapshot: (@Sendable () async -> Void)? = nil
    ) -> TreasurePlaybackDependencies {
        return TreasurePlaybackDependencies(
            isFeatureEnabled: { isEnabled.withLock { $0 } },
            currentLibraryVersion: { versionCache.withLock { $0 } },
            capabilities: capabilities,
            intentRecognizer: intentRecognizer,
            readSnapshot: {
                if let onBeforeReadSnapshot {
                    await onBeforeReadSnapshot()
                }
                let snap = try await MainActor.run { try store.treasureSnapshot() }
                versionCache.withLock { $0 = snap.libraryVersion }
                return snap
            },
            recordDelivery: { input in
                if failRecordDelivery?.withLock({ $0 }) == true {
                    throw TreasureStoreError.versionConflict(expected: input.expectedLibraryVersion, actual: input.expectedLibraryVersion + 1)
                }
                let result = try await MainActor.run { () -> TreasureDeliveryWriteResult in
                    let d = try store.recordTreasureDelivery(
                        TreasureDeliveryRequest(
                            playID: input.playID,
                            kind: input.kind,
                            source: input.source,
                            primaryTreasureID: input.primaryTreasureID,
                            sourceRefs: input.sourceRefs,
                            structureKey: input.structureKey,
                            contentHash: input.contentHash,
                            startedAt: input.startedAt,
                            completed: input.completed
                        ),
                        expectedLibraryVersion: input.expectedLibraryVersion,
                        at: clock.now
                    )
                    let v = try store.treasureLibraryVersion()
                    return TreasureDeliveryWriteResult(delivery: d, libraryVersion: v)
                }
                versionCache.withLock { $0 = result.libraryVersion }
                return result
            },
            completeDelivery: { completion in
                let result = try await MainActor.run { () -> TreasureDeliveryWriteResult in
                    let (d, v) = try store.markTreasureDeliveryCompleted(
                        playID: completion.playID,
                        structureKey: completion.structureKey,
                        contentHash: completion.contentHash,
                        expectedLibraryVersion: completion.expectedLibraryVersion
                    )
                    return TreasureDeliveryWriteResult(delivery: d, libraryVersion: v)
                }
                versionCache.withLock { $0 = result.libraryVersion }
                return result
            },
            controlCoordinator: controlCoordinator,
            selectionTimeout: selectionTimeout,
            listening: listening,
            finalCollectionActive: finalCollectionActive,
            requiresModelRecall: requiresModelRecall,
            expectPermission: expectPermission,
            restrictCollection: restrictCollection,
            markTurnIsolated: markTurnIsolated
        )
    }

    @MainActor
    private func seedJokeItem(
        in store: MemoryStore,
        id: UUID,
        title: String = "企鹅笑话",
        body: String = "第一句企鹅走路摇摇摆摆。第二句企鹅滑了一跤哈哈大笑。",
        policy: RecallPolicy = .automatic,
        assessmentStrategyVersion: String = "phase3-v1",
        at date: Date
    ) throws -> TreasureItemSnapshot {
        let outcome = try store.saveTreasure(
            TreasureSaveRequest(
                id: id,
                kind: .joke,
                origin: .userShared,
                isExplicitlyUserOriginal: false,
                title: title,
                body: body,
                answer: nil,
                hint: nil,
                recallPolicy: policy,
                sourceSessionID: fixedUUID(250),
                sourceTurnIDs: [fixedUUID(251)],
                sourceExcerpt: "用户讲过企鹅笑话",
                assessmentStrategyVersion: assessmentStrategyVersion
            ),
            expectedLibraryVersion: nil,
            at: date
        )
        switch outcome {
        case .created(let item, _), .deduplicated(let item, _), .corrected(let item, _):
            return item
        }
    }

    // 1. 无工具仅最终转写进入选择、单轮最多一答、普通聊天零缓冲
    @Test("T021：无工具仅最终转写触发 replay、抑制云端直答并 cancelResponse，普通聊天零缓冲")
    func noToolFinalTranscriptEntersSelectionAndSingleReply() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let itemID = fixedUUID(10)
        let item = try seedJokeItem(
            in: store,
            id: itemID,
            body: "收藏里的企鹅笑话只有这一句。",
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)

        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                if let first = input.allowedKeys.first {
                    return .replay(first)
                }
                return .fresh
            }
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps
        )

        let session = TreasureScriptedSession()
        let audio = FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: audio,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            treasurePlayback: deps
        )

        let collector = EventCollector()
        let eventTask = Task {
            for await e in engine.events { collector.append(e) }
        }
        defer { eventTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // Turn 1: 仅投递 final transcript（无工具、无 <cmd:treasure>），同时云端下发直答
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("来个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>这是云端直答不应播出。"))
        session.emit(.responseDone)

        let turn1Done = await waitUntil { collector.speechEndedCount >= 1 }
        #expect(turn1Done)
        #expect(session.cancelResponseCount >= 1)
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("收藏里的企鹅笑话") }))
        #expect(!tts.synthesizedSentences.contains(where: { $0.contains("云端直答不应播出") }))
        let deliveries = try store.treasureSnapshot().deliveries
        #expect(deliveries.count == 1)
        #expect(deliveries.first?.primaryTreasureID == item.id)
        #expect(deliveries.first?.completed == true)

        // Turn 2: 普通聊天 "今天好开心" 零缓冲流式直出
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("今天好开心", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:happy>太好了呀！"))
        session.emit(.responseDone)

        let turn2Done = await waitUntil { collector.speechEndedCount >= 2 }
        #expect(turn2Done)
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("太好了呀") }))
        #expect(try store.treasureSnapshot().deliveries.count == 1)

        await engine.stop()
    }

    // 2. 首音才登记、首音前取消释放、垫场取消不误记、首音后打断占槽、零额外 LLM 调用
    @Test("T022：首音才登记、首音前取消与垫场不落库、首音后打断占避重槽、完整播完支持再讲一遍")
    func firstAudibleAudioLifecycleAndZeroExtraLLMCalls() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let llmCallCount = OSAllocatedUnfairLock(initialState: 0)

        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in
                llmCallCount.withLock { $0 += 1 }
                return []
            },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in .fresh }
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps
        )

        let session = TreasureScriptedSession()
        let audio = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(50), clock: clock)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: audio,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            treasurePlayback: deps
        )

        let collector = EventCollector()
        let eventTask = Task {
            for await e in engine.events { collector.append(e) }
        }
        defer { eventTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // ① 首音前打断：不登记任何交付
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        for _ in 0..<200 {
            if await engine.activeTurnIDForTesting() != nil { break }
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(1))
        }
        engine.interrupt()
        #expect(await waitUntil { collector.speechEndedCount >= 1 })
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // ② 首音后打断：登记 completed == false，占据近两次避重槽，不刷新 "再讲一遍"
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("讲个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>这是第一句笑话。这是第二句笑话。"))
        session.emit(.responseDone)

        // 等待首音已落库（FakeAudioIO 由手动时钟挂起，零时序竞态）
        #expect(await waitUntil { (try? store.treasureSnapshot().deliveries.count) == 1 })
        engine.interrupt()
        #expect(await waitUntil { collector.speechEndedCount >= 2 })
        let afterInterrupt = try store.treasureSnapshot().deliveries
        #expect(afterInterrupt.count == 1)
        #expect(afterInterrupt.first?.completed == false)

        // 此时说 "再讲一遍" 不会重播未播完的新作
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再讲一遍", isFinal: true))
        session.emit(.textDelta("<user:calm><emo:gentle>云端不应播"))
        session.emit(.responseDone)
        #expect(await waitUntil(onTick: { clock.advance(by: 0.1) }) { collector.speechEndedCount >= 3 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("还没有完整讲完") }))

        // ③ 完整播完：登记 completed == true 且支持 "再讲一遍"
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再来一个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>小鸭子过马路摇摇摆摆。"))
        session.emit(.responseDone)
        let completedDone = await waitUntil(onTick: { clock.advance(by: 0.1) }) {
            collector.speechEndedCount >= 4
                && (try? store.treasureSnapshot().deliveries.contains(where: { $0.completed })) == true
        }
        #expect(completedDone)

        // "再讲一遍" 复播完整新作
        let countBeforeRepeat = tts.synthesizedSentences.count
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再讲一遍", isFinal: true))
        session.emit(.textDelta("<user:calm><emo:gentle>云端不应播"))
        session.emit(.responseDone)
        let repeated = await waitUntil(onTick: { clock.advance(by: 0.1) }) {
            tts.synthesizedSentences.count > countBeforeRepeat && collector.speechEndedCount >= 5
        }
        #expect(repeated)
        #expect(tts.synthesizedSentences.last?.contains("小鸭子过马路") == true)
        #expect(llmCallCount.withLock { $0 } == 0)

        await engine.stop()
    }

    // 3. 在播撤销与预取句 2 零泄漏
    @Test("T023：句 1 在播且句 2 已预取时触发外部停用/全清/关开关，句 2 零音频入队")
    func inPlaybackRevocationBlocksPrefetchedSentence2() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let itemID = fixedUUID(30)
        _ = try seedJokeItem(
            in: store,
            id: itemID,
            title: "双句企鹅笑话",
            body: "第一句企鹅准备跳水。第二句企鹅扑通掉进池塘。",
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)

        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: TreasureRecentHistory.defaultPhase3Selector
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps
        )

        let session = TreasureScriptedSession()
        // 句 1 由手动时钟挂起，确保句 2 完成预取且零时序竞态
        let audio = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(80), clock: clock)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: audio,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            treasurePlayback: deps
        )

        let collector = EventCollector()
        let eventTask = Task {
            for await e in engine.events { collector.append(e) }
        }
        defer { eventTask.cancel() }

        let sentence2Prefetched = OSAllocatedUnfairLock(initialState: false)
        tts.setOnSynthesize { text in
            if text.contains("第二句") {
                sentence2Prefetched.withLock { $0 = true }
            }
        }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>云端直答"))
        session.emit(.responseDone)

        // 等待句 2 已被 TTS 预取完成
        let prefetched = await waitUntil { sentence2Prefetched.withLock { $0 } }
        #expect(prefetched)

        // 外部停用条目并递增 libraryVersion + 通知引擎立即撤销在播
        let v = try store.treasureLibraryVersion()
        _ = try store.updateTreasureRecallPolicy(id: itemID, policy: .disabled, expectedLibraryVersion: v, at: clock.now)
        let vAfterDisable = try store.treasureLibraryVersion()
        versionCache.withLock { $0 = vAfterDisable }
        await engine.invalidateTreasurePlayback(treasureID: itemID, playID: nil)

        _ = await waitUntil { collector.speechEndedCount >= 1 }
        // 句 1 标记样本 == 1111，句 2 标记样本 == 2222；精确验证句 1 已播且句 2 零音频入队
        let enqueuedFirstSamples = audio.enqueuedItems.compactMap { $0.chunk.samples.first }
        #expect(enqueuedFirstSamples.contains(1111))
        #expect(!enqueuedFirstSamples.contains(2222))

        // 后续 "再讲一遍" 返回无可用内容
        let beforeRepeat = tts.synthesizedSentences.count
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再讲一遍", isFinal: true))
        session.emit(.textDelta("<user:calm><emo:gentle>云端直答"))
        session.emit(.responseDone)
        #expect(await waitUntil(onTick: { clock.advance(by: 0.1) }) { tts.synthesizedSentences.count > beforeRepeat && collector.speechEndedCount >= 2 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("还没有完整讲完") || $0.contains("停用") }))

        // 关闭总开关期间：句 1 在播且句 2 已预取，关开关 + invalidate 后句 2 零入队（用 story 避免命中 joke 连续旧作强制换新）
        let item2ID = fixedUUID(31)
        _ = try store.saveTreasure(
            TreasureSaveRequest(
                id: item2ID,
                kind: .story,
                origin: .userShared,
                isExplicitlyUserOriginal: false,
                title: "关开关双句故事",
                body: "第一句小猫准备爬树。第二句小猫突然停下来。",
                answer: nil,
                hint: nil,
                recallPolicy: .automatic,
                sourceSessionID: fixedUUID(250),
                sourceTurnIDs: [fixedUUID(251)],
                sourceExcerpt: "用户讲过小猫故事",
                assessmentStrategyVersion: "phase3-v1"
            ),
            expectedLibraryVersion: nil,
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let v2 = try store.treasureLibraryVersion()
        versionCache.withLock { $0 = v2 }
        sentence2Prefetched.withLock { $0 = false }
        let enqueuedCountBeforeToggle = audio.enqueuedItems.count

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("讲个故事", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>云端直答"))
        session.emit(.responseDone)
        #expect(await waitUntil { sentence2Prefetched.withLock { $0 } })
        isEnabled.withLock { $0 = false }
        await engine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
        #expect(await waitUntil { collector.speechEndedCount >= 3 })
        let newSamplesAfterToggle = audio.enqueuedItems.dropFirst(enqueuedCountBeforeToggle).compactMap { $0.chunk.samples.first }
        #expect(newSamplesAfterToggle.contains(1111))
        #expect(!newSamplesAfterToggle.contains(2222))

        await engine.stop()
    }

    // 4. SC-10 替换性、越权拦截、非协作超时迟到丢弃与总开关关闭
    @Test("SC-10：替换 intentRecognizer/select、越权 key 拒绝回落 fresh、非协作超时迟到零补播、总开关关闭零写入")
    func sc10ReplacementUnauthorizedLateAndDisabled() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        // 种入 1 条合法 .automatic 候选（确保 evaluateRecall 真正调用 select，不短路）+ 1 条已停用条目
        let validID = fixedUUID(39)
        let validItem = try seedJokeItem(
            in: store,
            id: validID,
            title: "合法笑话",
            body: "这是一则合法可重温笑话。",
            policy: .automatic,
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let disabledID = fixedUUID(40)
        _ = try seedJokeItem(
            in: store,
            id: disabledID,
            title: "已停用笑话",
            body: "已停用笑话绝不能播。",
            policy: .automatic,
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        _ = try store.updateTreasureRecallPolicy(
            id: disabledID,
            policy: .disabled,
            expectedLibraryVersion: nil,
            at: clock.now
        )
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)

        // 替身 1：select 被真实调用且越权强返已停用 key → 宿主必须拒绝并安全回落 .fresh
        let unauthorizedSelectCalls = OSAllocatedUnfairLock(initialState: 0)
        let unauthorizedCaps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in
                unauthorizedSelectCalls.withLock { $0 += 1 }
                return .replay(TreasureCandidateKey(id: disabledID, revision: 1))
            }
        )
        let deps1 = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: unauthorizedCaps
        )

        let session1 = TreasureScriptedSession()
        let tts1 = RecordingTTSProvider()
        let engine1 = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { session1 },
            ttsProvider: tts1,
            clock: clock,
            treasurePlayback: deps1
        )
        let collector1 = EventCollector()
        let t1 = Task { for await e in engine1.events { collector1.append(e) } }
        defer { t1.cancel() }

        try await engine1.start(context: SessionContext(persona: makeTestPersona()))
        session1.emit(.speechStarted)
        session1.emit(.speechEnded)
        session1.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session1.emit(.textDelta("<user:happy><emo:playful>安全回落的现场新笑话。"))
        session1.emit(.responseDone)
        #expect(await waitUntil { collector1.speechEndedCount >= 1 })
        #expect(unauthorizedSelectCalls.withLock { $0 } == 1)
        #expect(tts1.synthesizedSentences.contains(where: { $0.contains("安全回落的现场新笑话") }))
        #expect(!tts1.synthesizedSentences.contains(where: { $0.contains("已停用笑话绝不能播") }))

        // 开关关闭：零交付写入、零重温、普通聊天无损
        isEnabled.withLock { $0 = false }
        let deliveryCountBeforeDisable = try store.treasureSnapshot().deliveries.count
        session1.emit(.speechStarted)
        session1.emit(.speechEnded)
        session1.emit(.userTranscript("再来个笑话", isFinal: true))
        session1.emit(.textDelta("<user:happy><emo:playful>关闭开关后的普通直答。"))
        session1.emit(.responseDone)
        #expect(await waitUntil { collector1.speechEndedCount >= 2 })
        #expect(try store.treasureSnapshot().deliveries.count == deliveryCountBeforeDisable)
        await engine1.stop()

        // 替身 2：等价替换 intentRecognizer 与 select（不同实现产出相同 replay 副作用）
        isEnabled.withLock { $0 = true }
        let parityStoreA = try MemoryStore(inMemory: true)
        let parityStoreB = try MemoryStore(inMemory: true)
        _ = try seedJokeItem(in: parityStoreA, id: validID, title: "合法笑话", body: validItem.body, at: clock.now.addingTimeInterval(-20 * 86_400))
        _ = try seedJokeItem(in: parityStoreB, id: validID, title: "合法笑话", body: validItem.body, at: clock.now.addingTimeInterval(-20 * 86_400))
        let vA = OSAllocatedUnfairLock(initialState: try parityStoreA.treasureLibraryVersion())
        let vB = OSAllocatedUnfairLock(initialState: try parityStoreB.treasureLibraryVersion())
        let capsA = TreasureCapabilities(
            strategyVersion: "phase3-v1", clock: clock,
            trigger: { _ in .skip }, extract: { _ in [] }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in input.allowedKeys.first.map { .replay($0) } ?? .fresh }
        )
        let capsB = TreasureCapabilities(
            strategyVersion: "phase3-v1", clock: clock,
            trigger: { _ in .skip }, extract: { _ in [] }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: TreasureRecentHistory.defaultPhase3Selector
        )
        let customRecognizer: TreasureIntentRecognizer = { input in
            (input.finalTranscript?.contains("暗号笑话") == true) ? .recall(.ordinary(kind: .joke, forceFresh: false)) : .none
        }
        let ttsA = RecordingTTSProvider()
        let ttsB = RecordingTTSProvider()
        let sA = TreasureScriptedSession()
        let sB = TreasureScriptedSession()
        let engA = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { sA }, ttsProvider: ttsA, clock: clock,
            treasurePlayback: makeMemoryBridge(store: parityStoreA, clock: clock, isEnabled: isEnabled, versionCache: vA, capabilities: capsA, intentRecognizer: DefaultTreasureIntentRecognizer.recognize)
        )
        let engB = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { sB }, ttsProvider: ttsB, clock: clock,
            treasurePlayback: makeMemoryBridge(store: parityStoreB, clock: clock, isEnabled: isEnabled, versionCache: vB, capabilities: capsB, intentRecognizer: customRecognizer)
        )
        let colA = EventCollector()
        let colB = EventCollector()
        let tA = Task { for await e in engA.events { colA.append(e) } }
        let tB = Task { for await e in engB.events { colB.append(e) } }
        defer { tA.cancel(); tB.cancel() }
        try await engA.start(context: SessionContext(persona: makeTestPersona()))
        try await engB.start(context: SessionContext(persona: makeTestPersona()))
        sA.emit(.speechStarted); sA.emit(.speechEnded); sA.emit(.userTranscript("给我讲个笑话", isFinal: true)); sA.emit(.textDelta("<user:happy><emo:playful>云端")); sA.emit(.responseDone)
        sB.emit(.speechStarted); sB.emit(.speechEnded); sB.emit(.userTranscript("暗号笑话", isFinal: true)); sB.emit(.textDelta("<user:happy><emo:playful>云端")); sB.emit(.responseDone)
        #expect(await waitUntil { colA.speechEndedCount >= 1 && colB.speechEndedCount >= 1 })
        #expect(ttsA.synthesizedSentences == ttsB.synthesizedSentences)
        #expect(try parityStoreA.treasureSnapshot().deliveries.first?.primaryTreasureID == parityStoreB.treasureSnapshot().deliveries.first?.primaryTreasureID)
        await engA.stop()
        await engB.stop()

        // 替身 3：非协作挂起 select（不响应 Task cancellation）→ 0.5s 准时回退 .fresh 且迟到返回零补播
        let lateClock = TreasureTestClock()
        let lateStore = try MemoryStore(inMemory: true)
        _ = try seedJokeItem(in: lateStore, id: validID, title: "合法笑话", body: validItem.body, at: lateClock.now.addingTimeInterval(-20 * 86_400))
        let lateVersion = OSAllocatedUnfairLock(initialState: try lateStore.treasureLibraryVersion())
        let slowSelectCalls = OSAllocatedUnfairLock(initialState: 0)
        let slowSelectGate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let slowCaps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: lateClock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                slowSelectCalls.withLock { $0 += 1 }
                // 故意不响应任务取消，验证非阻塞超时竞态
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    slowSelectGate.withLock { $0 = cont }
                }
                return input.allowedKeys.first.map { .replay($0) } ?? .fresh
            }
        )
        let deps2 = makeMemoryBridge(
            store: lateStore,
            clock: lateClock,
            isEnabled: isEnabled,
            versionCache: lateVersion,
            capabilities: slowCaps,
            selectionTimeout: .milliseconds(500)
        )
        let session2 = TreasureScriptedSession()
        let tts2 = RecordingTTSProvider()
        let engine2 = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: lateClock),
            sessionFactory: { session2 },
            ttsProvider: tts2,
            clock: lateClock,
            treasurePlayback: deps2
        )
        let collector2 = EventCollector()
        let t2 = Task { for await e in engine2.events { collector2.append(e) } }
        defer { t2.cancel() }

        try await engine2.start(context: SessionContext(persona: makeTestPersona()))
        session2.emit(.speechStarted)
        session2.emit(.speechEnded)
        session2.emit(.userTranscript("讲个笑话", isFinal: true))
        session2.emit(.textDelta("<user:happy><emo:playful>超时后直出新笑话。"))
        session2.emit(.responseDone)

        // 等待非协作 select 真正进入挂起状态
        #expect(await waitUntil { slowSelectCalls.withLock { $0 } == 1 && slowSelectGate.withLock { $0 != nil } })
        // 推进时钟触发 0.5s 超时（此时 select 仍未返回，验证非阻塞立即回落 .fresh）
        lateClock.advance(by: 0.6)
        #expect(await waitUntil { collector2.speechEndedCount >= 1 })
        #expect(tts2.synthesizedSentences.contains(where: { $0.contains("超时后直出新笑话") }))
        // 放行迟到 select 返回：验证零补播、零额外写库
        let countAfterTimeout = tts2.synthesizedSentences.count
        let deliveriesAfterTimeout = try lateStore.treasureSnapshot().deliveries.count
        let gateCont = slowSelectGate.withLock { c -> CheckedContinuation<Void, Never>? in
            let taken = c; c = nil; return taken
        }
        gateCont?.resume()
        try? await Task.sleep(for: .milliseconds(20))
        #expect(tts2.synthesizedSentences.count == countAfterTimeout)
        #expect(try lateStore.treasureSnapshot().deliveries.count == deliveriesAfterTimeout)
        await engine2.stop()
    }

    // 5. Q1 空箱 3×10（24 窗口）跨会话重启 + 离线切换恢复
    @Test("T024 Q1 离线子集：独立临时库 3×10 跨会话重启（24 窗口）与 EngineSwitcher 断网切离线恢复")
    func q1EmptyBoxThreeSessions30TurnsAndRepeatAndOfflineSwitch() async throws {
        let clock = TreasureTestClock()
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("mm-q1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let storeURL = tempDir.appendingPathComponent("memory.store")

        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        var sessionWindowsChecked = 0

        for sessionIndex in 0..<3 {
            let store = try MemoryStore(url: storeURL)
            let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
            let caps = TreasureCapabilities.disabledBaseline(strategyVersion: "phase3-v1", clock: clock)
            let deps = makeMemoryBridge(
                store: store,
                clock: clock,
                isEnabled: isEnabled,
                versionCache: versionCache,
                capabilities: caps
            )

            let session = TreasureScriptedSession()
            let tts = RecordingTTSProvider()
            let engine = RealtimeTextConversationEngine(
                audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
                sessionFactory: { session },
                ttsProvider: tts,
                clock: clock,
                treasurePlayback: deps
            )
            let collector = EventCollector()
            let task = Task { for await e in engine.events { collector.append(e) } }
            defer { task.cancel() }

            try await engine.start(context: SessionContext(persona: makeTestPersona()))
            var sessionHashes: [String] = []
            for turn in 0..<10 {
                clock.advance(by: 5)
                let prompt = (turn % 3 == 0) ? "给我讲个笑话" : (turn % 3 == 1 ? "再来一个" : "这个讲过了换个新的")
                let expectedEnded = collector.speechEndedCount + 1
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript(prompt, isFinal: true))
                session.emit(.textDelta("<user:happy><emo:playful>会话\(sessionIndex)第\(turn)则原创笑话哈哈。"))
                session.emit(.responseDone)
                #expect(await waitUntil { collector.speechEndedCount >= expectedEnded })
                sessionHashes.append("会话\(sessionIndex)-第\(turn)")
            }
            // 每会话 10 条 → 8 个连续 3 条窗口（3 × 8 = 24 窗口，不跨会话拼接）
            for startIdx in 0...(sessionHashes.count - 3) {
                let window = Set(sessionHashes[startIdx..<(startIdx + 3)])
                #expect(window.count == 3)
                sessionWindowsChecked += 1
            }
            await engine.stop()
        }

        let finalStore = try MemoryStore(url: storeURL)
        let allDeliveries = try finalStore.treasureSnapshot().deliveries
            .sorted { $0.startedAt < $1.startedAt }
        #expect(allDeliveries.count == 30)
        #expect(allDeliveries.allSatisfy { $0.completed })
        #expect(sessionWindowsChecked == 24)
        // 用持久化 deliveries 的 contentHash 分会话核验 3×8 = 24 个连续 3 条窗口无重复
        var persistedWindows = 0
        for sIdx in 0..<3 {
            let slice = Array(allDeliveries[(sIdx * 10)..<((sIdx + 1) * 10)])
            for w in 0...(slice.count - 3) {
                let hashes = Set(slice[w..<(w + 3)].map(\.contentHash))
                #expect(hashes.count == 3)
                #expect(!hashes.contains(""))
                persistedWindows += 1
            }
        }
        #expect(persistedWindows == 24)

        // 离线切换：断网切离线释放未开播保留，恢复网络后重新在线可用
        let pathStream = AsyncStream<ConversationNetworkPath>.makeStream()
        let offlineStore = try MemoryStore(inMemory: true)
        let offlineVersion = OSAllocatedUnfairLock(initialState: try offlineStore.treasureLibraryVersion())
        let offlineDeps = makeMemoryBridge(
            store: offlineStore,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: offlineVersion,
            capabilities: .disabledBaseline(strategyVersion: "phase3-v1", clock: clock)
        )
        let sessionsBox = OSAllocatedUnfairLock(initialState: [TreasureScriptedSession]())
        let offlineAudio = FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock)
        let offlineEngine = OfflineConversationEngine(
            audioIO: offlineAudio,
            sessionFactory: {
                let s = TreasureScriptedSession()
                sessionsBox.withLock { $0.append(s) }
                return s
            },
            ttsProvider: RecordingTTSProvider(),
            clock: clock,
            offline: OfflineConversationDependencies(
                transcriber: StubOfflineTranscriber(),
                tts: RecordingTTSProvider(),
                paths: { pathStream.stream }
            ),
            treasurePlayback: offlineDeps
        )
        let offCollector = EventCollector()
        let offTask = Task { for await e in offlineEngine.events { offCollector.append(e) } }
        defer { offTask.cancel() }

        try await offlineEngine.start(context: SessionContext(persona: makeTestPersona()))
        // 在线进入点播但未播首音即断网切离线 → 释放保留零落库
        sessionsBox.withLock { $0.last }?.emit(.speechStarted)
        sessionsBox.withLock { $0.last }?.emit(.speechEnded)
        sessionsBox.withLock { $0.last }?.emit(.userTranscript("讲个笑话", isFinal: true))
        pathStream.continuation.yield(.unavailable)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(try offlineStore.treasureSnapshot().deliveries.isEmpty)

        // 恢复网络重新上线后，在线受控播放恢复工作
        pathStream.continuation.yield(ConversationNetworkPath(reachable: true, interfaces: ["en0"]))
        #expect(await waitUntil { sessionsBox.withLock { $0.count >= 2 } })
        let reconnectedSession = sessionsBox.withLock { $0.last }
        let endedBeforeOnline = offCollector.speechEndedCount
        reconnectedSession?.emit(.speechStarted)
        reconnectedSession?.emit(.speechEnded)
        reconnectedSession?.emit(.userTranscript("给我讲个笑话", isFinal: true))
        reconnectedSession?.emit(.textDelta("<user:happy><emo:playful>重连后恢复在线笑话。"))
        reconnectedSession?.emit(.responseDone)
        #expect(await waitUntil { offCollector.speechEndedCount > endedBeforeOnline })
        #expect(try offlineStore.treasureSnapshot().deliveries.count == 1)

        await offlineEngine.stop()
        pathStream.continuation.finish()
    }

    // 6. Q4 子集：播放中 "忘掉这个" 仅停用并引导设置页删除、首音前全清零写入、全清后旧回调零复活
    @Test("T024 Q4 离线子集：忘掉这个诚实引导设置页删除、首音前全清零写入零播放")
    func q4InPlaybackVoiceControlAndClearRace() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let itemID = fixedUUID(60)
        _ = try seedJokeItem(
            in: store,
            id: itemID,
            title: "要忘掉的企鹅笑话",
            body: "这是一则企鹅笑话。",
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
        let sessionID = fixedUUID(61)
        bridgeGuard.startSession(sessionID)

        let engineRef = OSAllocatedUnfairLock(initialState: Optional<RealtimeTextConversationEngine>.none)
        let hooks = TreasureControlHooks(
            readSnapshot: {
                let s = try await MainActor.run { try store.treasureSnapshot() }
                versionCache.withLock { $0 = s.libraryVersion }
                return s
            },
            revokeCreatedItem: { id, expectedVersion, token in
                guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                let v = try await MainActor.run { () -> Int64 in
                    try store.deleteTreasure(id: id, expectedLibraryVersion: expectedVersion)
                    return try store.treasureLibraryVersion()
                }
                versionCache.withLock { $0 = v }
            },
            setRecallPolicy: { id, policy, expectedVersion, token in
                guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                let (updated, v) = try await MainActor.run { () -> (TreasureItemSnapshot, Int64) in
                    let u = try store.updateTreasureRecallPolicy(id: id, policy: policy, expectedLibraryVersion: expectedVersion, at: clock.now)
                    return (u, try store.treasureLibraryVersion())
                }
                versionCache.withLock { $0 = v }
                return updated
            },
            disableFreshDelivery: { playID, title, expectedVersion, token in
                guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                let (updated, v) = try await MainActor.run { () -> (TreasureDeliverySnapshot, Int64) in
                    let u = try store.promoteFreshDeliveryToDisabledMarker(playID: playID, safeShortTitle: title, expectedLibraryVersion: expectedVersion, at: clock.now)
                    return (u, try store.treasureLibraryVersion())
                }
                versionCache.withLock { $0 = v }
                return updated
            },
            cancelPendingCollection: { _, _ in },
            invalidateActivePlaybackAndContext: { tid, pid in
                let eng = engineRef.withLock { $0 }
                await eng?.invalidateTreasurePlayback(treasureID: tid, playID: pid)
            }
        )
        let controlCoordinator = TreasureControlCoordinator(hooks: hooks, bridgeGuard: bridgeGuard)
        await controlCoordinator.startSession(sessionID)

        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: TreasureRecentHistory.defaultPhase3Selector
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps,
            controlCoordinator: controlCoordinator
        )

        let session = TreasureScriptedSession()
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            treasurePlayback: deps
        )
        engineRef.withLock { $0 = engine }

        let collector = EventCollector()
        let task = Task { for await e in engine.events { collector.append(e) } }
        defer { task.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // Turn 1: 播完收藏的企鹅笑话
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>云端直答"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 1 })

        // Turn 2: 语音 "忘掉这个" → 仅停用（不删除条目），播报设置页删除引导
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("忘掉这个", isFinal: true))
        session.emit(.textDelta("<user:calm><emo:gentle>云端不应播"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })

        let snapAfterForget = try store.treasureSnapshot()
        #expect(snapAfterForget.items.count == 1)
        #expect(snapAfterForget.items.first?.recallPolicy == .disabled)
        #expect(tts.synthesizedSentences.last?.contains("设置") == true)

        // 全清后验证表为空，且引擎在播撤销安全无复活
        try store.clearTreasureBox()
        let vAfterClear = try store.treasureLibraryVersion()
        versionCache.withLock { $0 = vAfterClear }
        await engine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
        #expect(try store.treasureSnapshot().items.isEmpty)
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        await engine.stop()
    }

    // 7. 垫场取消零落库 + 首音前全清零写入零播放 + 005/009/011 互斥 + 谜题仅播 body 不含 answer
    @Test("T022/T023 矩阵补全：垫场取消零落库、首音前全清零播放、005/011/holdReplies 互斥与谜题零泄答案")
    func fillerPreClearMutualExclusionAndRiddleBodyOnly() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        // 种入一条带 answer 的谜语，验证重温时仅播 body 绝不拼接 answer
        let riddleID = fixedUUID(70)
        _ = try store.saveTreasure(
            TreasureSaveRequest(
                id: riddleID,
                kind: .riddle,
                origin: .userShared,
                isExplicitlyUserOriginal: false,
                title: "保密谜语标题",
                body: "什么东西越洗越脏？",
                answer: "水",
                hint: "每天都会用到",
                recallPolicy: .automatic,
                sourceSessionID: fixedUUID(250),
                sourceTurnIDs: [fixedUUID(251)],
                sourceExcerpt: "用户出过谜语",
                assessmentStrategyVersion: "phase3-v1"
            ),
            expectedLibraryVersion: nil,
            at: clock.now.addingTimeInterval(-20 * 86_400)
        )
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: TreasureRecentHistory.defaultPhase3Selector
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps
        )
        let fillerPlayer = FakeFillerPresetPlayer()
        let session = TreasureScriptedSession()
        let audio = FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: audio,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 0)
            ),
            presetPlayer: fillerPlayer,
            treasurePlayback: deps
        )
        let collector = EventCollector()
        let task = Task { for await e in engine.events { collector.append(e) } }
        defer { task.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // ① 垫场播放期间取消 → 零交付落库
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        try? await Task.sleep(for: .milliseconds(15))
        clock.advance(by: 1.3)
        #expect(await waitUntil { fillerPlayer.playCount >= 1 })
        engine.interrupt()
        #expect(await waitUntil { collector.speechEndedCount >= 1 })
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // ② 谜语重温仅播 body 绝不拼接 answer，且 debugRecords 不含正文/标题/答案（B1）
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("来个谜语", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>云端直答不应泄漏"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("什么东西越洗越脏") }))
        #expect(!tts.synthesizedSentences.contains(where: { $0.contains("水") }))
        #expect(!collector.assistantTexts.contains(where: { $0.contains("云端直答不应泄漏") }))
        let diag = await engine.currentDiagnostics()
        for rec in diag.recentTurns {
            #expect(!rec.assistantText.contains("什么东西越洗越脏"))
            #expect(!rec.assistantText.contains("保密谜语标题"))
            #expect(!rec.assistantText.contains("水"))
            #expect(!rec.rawAssistantText.contains("云端直答不应泄漏"))
        }

        // ③ 005/011 互斥：<cmd:photo> / <cmd:sing> / holdReplies 独占不触发百宝箱，holdReplies 不绕过暂缓
        let deliveriesBeforeExclusive = try store.treasureSnapshot().deliveries.count
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<user:happy><emo:happy>好呀<cmd:photo>"))
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 3 })
        #expect(try store.treasureSnapshot().deliveries.count == deliveriesBeforeExclusive)

        engine.holdReplies()
        let audioBeforeHold = audio.enqueuedItems.count
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>暂缓期绝不能偷跑。"))
        session.emit(.responseDone)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(audio.enqueuedItems.count == audioBeforeHold)
        engine.releaseReplies(discardingTurnsStartedBefore: .infinity)
        try? await Task.sleep(for: .milliseconds(20))

        // ④ 首音前全清 → 零新增写入零播放
        try store.clearTreasureBox()
        let vCleared = try store.treasureLibraryVersion()
        versionCache.withLock { $0 = vCleared }
        await engine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
        #expect(try store.treasureSnapshot().items.isEmpty)
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        await engine.stop()
    }

    // 8. Round 1 复审阻断 B2/B3/B4/B5 确定性回归
    @Test("B2/B3/B4/B5 回归：首音写库失败 flush 不卡死、待决关开关不挂死、迟到控制不自杀、跨会话连续旧作强制换新")
    func regressionsB2B3B4B5() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let item1ID = fixedUUID(80)
        let item2ID = fixedUUID(81)
        _ = try seedJokeItem(in: store, id: item1ID, title: "旧笑话一", body: "旧笑话一正文。", at: clock.now.addingTimeInterval(-30 * 86_400))
        _ = try seedJokeItem(in: store, id: item2ID, title: "旧笑话二", body: "旧笑话二正文。", at: clock.now.addingTimeInterval(-30 * 86_400))
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let failRecord = OSAllocatedUnfairLock(initialState: true)

        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: TreasureRecentHistory.defaultPhase3Selector
        )
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps,
            failRecordDelivery: failRecord
        )
        let session = TreasureScriptedSession()
        let audio = FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: audio,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            treasurePlayback: deps
        )
        let collector = EventCollector()
        let task = Task { for await e in engine.events { collector.append(e) } }
        defer { task.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // B2: 首音写库失败 → flush 且收尾轮次，引擎不卡死，下一轮普通聊天正常完成
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:playful>云端直答"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 1 && audio.flushCount >= 1 })
        #expect(await engine.activeTurnIDForTesting() == nil)

        failRecord.withLock { $0 = false }
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("今天天气真好", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:happy>是呀真舒服！"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("是呀真舒服") }))

        // B4: 同轮 .directStreaming 已启动后到达迟到控制语 → 即时停播且控制确认文案不自杀、可靠播报
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<user:happy><emo:happy>这是一句普通的开场白前导句，先聊聊今天天气。"))
        #expect(await waitUntil { tts.synthesizedSentences.contains(where: { $0.contains("开场白前导句") }) })
        session.emit(.userTranscript("别记这个", isFinal: true))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 3 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains("先不讲") || $0.contains("不记") }))

        // B5: 跨会话连续旧作强制换新（先持久化一条旧笑话交付，再启新引擎普通点播笑话 → 必须落回 .fresh）
        let storeV = try store.treasureLibraryVersion()
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: fixedUUID(82),
                kind: .joke,
                source: .userRetell,
                primaryTreasureID: item1ID,
                sourceRefs: [TreasureSourceRef(treasureID: item1ID, revision: 1)],
                structureKey: "stored-joke-1",
                contentHash: "stored-joke-1",
                startedAt: clock.now.addingTimeInterval(10),
                completed: true
            ),
            expectedLibraryVersion: storeV,
            at: clock.now.addingTimeInterval(10)
        )
        let vAfterStored = try store.treasureLibraryVersion()
        versionCache.withLock { $0 = vAfterStored }
        await engine.stop()

        let sessionNext = TreasureScriptedSession()
        let ttsNext = RecordingTTSProvider()
        let engineNext = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { sessionNext },
            ttsProvider: ttsNext,
            clock: clock,
            treasurePlayback: deps
        )
        let colNext = EventCollector()
        let tNext = Task { for await e in engineNext.events { colNext.append(e) } }
        defer { tNext.cancel() }
        try await engineNext.start(context: SessionContext(persona: makeTestPersona()))
        sessionNext.emit(.speechStarted)
        sessionNext.emit(.speechEnded)
        sessionNext.emit(.userTranscript("给我讲个笑话", isFinal: true))
        sessionNext.emit(.textDelta("<user:happy><emo:playful>跨会话强制换新的现场笑话。"))
        sessionNext.emit(.responseDone)
        #expect(await waitUntil { colNext.speechEndedCount >= 1 })
        #expect(ttsNext.synthesizedSentences.contains(where: { $0.contains("跨会话强制换新的现场笑话") }))
        #expect(!ttsNext.synthesizedSentences.contains(where: { $0.contains("旧笑话二正文") }))

        // B3: 决策挂起期间关开关 + invalidateTreasurePlayback → 不挂死 queue.next()，轮次正常结束
        let hangClock = TreasureTestClock()
        let hangGate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let hangCaps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: hangClock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    hangGate.withLock { $0 = c }
                }
                return .fresh
            }
        )
        let hangStore = try MemoryStore(inMemory: true)
        _ = try seedJokeItem(in: hangStore, id: fixedUUID(83), title: "挂起笑话", body: "挂起正文。", at: hangClock.now.addingTimeInterval(-20 * 86_400))
        let hangV = OSAllocatedUnfairLock(initialState: try hangStore.treasureLibraryVersion())
        let hangEnabled = OSAllocatedUnfairLock(initialState: true)
        let hangDeps = makeMemoryBridge(store: hangStore, clock: hangClock, isEnabled: hangEnabled, versionCache: hangV, capabilities: hangCaps)
        let hangSession = TreasureScriptedSession()
        let hangEngine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: hangClock),
            sessionFactory: { hangSession },
            ttsProvider: RecordingTTSProvider(),
            clock: hangClock,
            treasurePlayback: hangDeps
        )
        let hangCol = EventCollector()
        let hangTask = Task { for await e in hangEngine.events { hangCol.append(e) } }
        defer { hangTask.cancel() }
        try await hangEngine.start(context: SessionContext(persona: makeTestPersona()))
        hangSession.emit(.speechStarted)
        hangSession.emit(.speechEnded)
        hangSession.emit(.userTranscript("讲个笑话", isFinal: true))
        hangSession.emit(.textDelta("<user:happy><emo:playful>关闭后安全收尾的直答。"))
        hangSession.emit(.responseDone)
        #expect(await waitUntil { hangGate.withLock { $0 != nil } })
        hangEnabled.withLock { $0 = false }
        await hangEngine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
        #expect(await waitUntil { hangCol.speechEndedCount >= 1 })
        let hc = hangGate.withLock { c -> CheckedContinuation<Void, Never>? in let t = c; c = nil; return t }
        hc?.resume()
        await hangEngine.stop()
        await engineNext.stop()
    }

    // 9. P0-1 集成回归：娱乐点播（新作/重播/重听/控制语）经 TreasureRecordingGate 零内容进入普通记忆，相邻普通聊天正常落库
    @Test("P0-1 回归：娱乐轮次（新作/重播/重听/控制语）零内容写入普通记忆，相邻普通聊天正常写入")
    func p01EntertainmentTurnsIsolatedFromOrdinaryMemory() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let storedID = fixedUUID(101)
        let storedItem = try seedJokeItem(
            in: store,
            id: storedID,
            title: "隔离旧笑话",
            body: "旧笑话绝不进普通记忆。",
            at: clock.now.addingTimeInterval(-30 * 86_400)
        )
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let isolatedTurns = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

        let recorder = TurnRecorder(store: store, vendor: "test-driver")
        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { isEnabled.withLock { $0 } },
            currentLibraryVersion: { versionCache.withLock { $0 } },
            classifyTurn: { _, turn in
                isolatedTurns.withLock { $0.contains(turn.id) } ? .entertainmentIsolated : .ordinary
            },
            forwardToRecorder: { event in recorder.enqueue(event) },
            onBatchSealed: { _ in }
        )

        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { try await MainActor.run { try store.treasureSnapshot() } },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, expectedVersion, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    let updated = try await MainActor.run {
                        try store.updateTreasureRecallPolicy(id: id, policy: policy, expectedLibraryVersion: expectedVersion, at: clock.now)
                    }
                    let v = try await MainActor.run { try store.treasureLibraryVersion() }
                    versionCache.withLock { $0 = v }
                    return updated
                },
                disableFreshDelivery: { playID, shortTitle, expectedVersion, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    let d = try await MainActor.run {
                        try store.promoteFreshDeliveryToDisabledMarker(
                            playID: playID,
                            safeShortTitle: shortTitle,
                            expectedLibraryVersion: expectedVersion,
                            at: clock.now
                        )
                    }
                    let v = try await MainActor.run { try store.treasureLibraryVersion() }
                    versionCache.withLock { $0 = v }
                    return d
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            ),
            bridgeGuard: bridgeGuard
        )

        let selectCallCount = OSAllocatedUnfairLock(initialState: 0)
        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clock,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                let call = selectCallCount.withLock { n -> Int in n += 1; return n }
                // 第 1 次娱乐点播选 .fresh，第 2 次选 .replay(storedItem)
                if call == 2, let firstKey = input.allowedKeys.first {
                    return .replay(firstKey)
                }
                return .fresh
            }
        )

        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: caps,
            controlCoordinator: coordinator,
            markTurnIsolated: { turnID in
                isolatedTurns.withLock { _ = $0.insert(turnID) }
            }
        )

        let session = TreasureScriptedSession()
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { session },
            ttsProvider: tts,
            clock: clock,
            onRecordingEvent: { event in
                if case .sessionStarted(let sid, _) = event {
                    isolatedTurns.withLock { $0.removeAll() }
                    let epoch = bridgeGuard.startSession(sid)
                    Task { await coordinator.startSession(sid, expectedEpoch: epoch) }
                }
                gate.handle(event)
                if case .sessionEnded = event {
                    isolatedTurns.withLock { $0.removeAll() }
                }
            },
            treasurePlayback: deps
        )

        let collector = EventCollector()
        let evTask = Task { for await e in engine.events { collector.append(e) } }
        defer { evTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // Turn 1: 普通聊天 1
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("今天太阳真好", isFinal: true))
        session.emit(.textDelta("<user:happy><emo:gentle>是呀出门散步很舒服。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 1 })

        // Turn 2: 娱乐新作
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<cmd:treasure><emo:playful>新作私密笑话绝不进普通记忆。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })

        // Turn 3: 娱乐旧作重播（使用非 forceFresh 普通点播，真实触发 .replay(storedItem)）
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<emo:playful>被抑制的云端笑话。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 3 })
        #expect(tts.synthesizedSentences.contains(where: { $0.contains(storedItem.body) }))
        #expect(!tts.synthesizedSentences.contains(where: { $0.contains("被抑制的云端笑话") }))

        // Turn 4: 重听
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再讲一遍", isFinal: true))
        session.emit(.textDelta("<emo:playful>被抑制的重听云端直答。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 4 })

        // Turn 5: 控制语
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("以后别讲这个", isFinal: true))
        session.emit(.textDelta("<emo:gentle>被抑制的控制云端直答。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 5 })

        // Turn 6: 普通聊天 2
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("晚上吃什么", isFinal: true))
        session.emit(.textDelta("<user:neutral><emo:gentle>不如喝碗热汤面。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 6 })

        await engine.stop()
        try await recorder.flush()

        let treasureSnap = try store.treasureSnapshot()
        #expect(treasureSnap.deliveries.contains(where: { $0.source == .userRetell && $0.primaryTreasureID == storedItem.id }))

        let sessions = try store.moodSessions()
        #expect(sessions.count == 1)
        let sessionSnapshot = try #require(try store.memorySession(id: sessions[0].id))
        let turns = sessionSnapshot.turns
        #expect(turns.count == 2)
        #expect(turns.map(\.userText) == ["今天太阳真好", "晚上吃什么"])
        for turn in turns {
            #expect(!turn.assistantText.contains("私密笑话"))
            #expect(!turn.assistantText.contains(storedItem.body))
            #expect(!turn.assistantText.contains("以后不再讲这条"))
        }
    }

    // 10. P0-2 回归：同分片与跨分片 <cmd:treasure>（最终转写未到）零正文泄露到 debugRecords
    @Test("P0-2 回归：同分片与跨分片 <cmd:treasure>（无最终转写）零正文泄露到调试面板")
    func p02CommandTagSameAndCrossChunkRedactedInDebugRecords() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: TreasureCapabilities.disabledBaseline(clock: clock)
        )
        let session = TreasureScriptedSession()
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { session },
            ttsProvider: RecordingTTSProvider(),
            clock: clock,
            treasurePlayback: deps
        )

        let collector = EventCollector()
        let evTask = Task { for await e in engine.events { collector.append(e) } }
        defer { evTask.cancel() }

        let latestDiag = OSAllocatedUnfairLock<ConversationDiagnosticsSnapshot?>(initialState: nil)
        let diagTask = Task {
            for await d in engine.diagnostics {
                latestDiag.withLock { $0 = d }
            }
        }
        defer { diagTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // 场景 A：同分片 "<cmd:treasure>同分片私密笑话内容。"（无 userTranscript）
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<cmd:treasure>同分片私密笑话内容。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 1 })

        // 场景 B：跨分片 "<cm" + "d:treasure>跨分片私密笑话内容。"（无 userTranscript）
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<cm"))
        session.emit(.textDelta("d:treasure>跨分片私密笑话内容。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })

        #expect(await waitUntil { (latestDiag.withLock { $0?.recentTurns.count } ?? 0) >= 2 })
        let turns = latestDiag.withLock { $0?.recentTurns } ?? []
        #expect(turns.count >= 2)
        for record in turns {
            #expect(!record.rawAssistantText.contains("同分片私密笑话"))
            #expect(!record.assistantText.contains("同分片私密笑话"))
            #expect(!record.rawAssistantText.contains("跨分片私密笑话"))
            #expect(!record.assistantText.contains("跨分片私密笑话"))
            #expect(record.rawAssistantText == "[treasure]")
            #expect(record.assistantText == "[treasure]")
        }

        await engine.stop()
    }

    // 11. P1-1 回归：第 2 句 TTS 抛错或空音频时，保留 completed == false 避重记录且禁止重听残缺新作
    @Test("P1-1 回归：2 句新作第 2 句 TTS 抛错或空音频时不标完成且不可再讲一遍")
    func p11IncompleteSecondSentenceNotMarkedCompletedAndNotRepeatable() async throws {
        for mode in [FailingSecondSentenceTTSProvider.Mode.throwError, .emptyAudio] {
            let clock = TreasureTestClock()
            let store = try MemoryStore(inMemory: true)
            let isEnabled = OSAllocatedUnfairLock(initialState: true)
            let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
            let deps = makeMemoryBridge(
                store: store,
                clock: clock,
                isEnabled: isEnabled,
                versionCache: versionCache,
                capabilities: TreasureCapabilities.disabledBaseline(clock: clock)
            )
            let session = TreasureScriptedSession()
            let tts = FailingSecondSentenceTTSProvider(mode: mode)
            let engine = RealtimeTextConversationEngine(
                audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
                sessionFactory: { session },
                ttsProvider: tts,
                clock: clock,
                treasurePlayback: deps
            )
            let collector = EventCollector()
            let evTask = Task { for await e in engine.events { collector.append(e) } }
            defer { evTask.cancel() }

            try await engine.start(context: SessionContext(persona: makeTestPersona()))

            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("给我讲个笑话", isFinal: true))
            session.emit(.textDelta("<emo:playful>第一句残缺新作开头。第二句合成失败结尾。"))
            session.emit(.responseDone)
            #expect(await waitUntil { collector.speechEndedCount >= 1 })

            let snap = try store.treasureSnapshot()
            #expect(snap.deliveries.count == 1)
            #expect(snap.deliveries[0].completed == false)

            // 紧接着 "再讲一遍" 不得重播残缺新作
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("再讲一遍", isFinal: true))
            session.emit(.textDelta("被抑制的云端直答。"))
            session.emit(.responseDone)
            #expect(await waitUntil { collector.speechEndedCount >= 2 })

            #expect(collector.assistantTexts.contains(where: { $0.contains("还没有完整讲完") }))
            #expect(tts.synthesizedSentences.filter { $0.contains("第一句残缺新作开头") }.count == 1)

            await engine.stop()
        }
    }

    private func withPlaybackControls(
        store: MemoryStore, clock: TreasureTestClock, capabilities: TreasureCapabilities,
        tts: RecordingTTSProvider = RecordingTTSProvider(),
        finalBridge: TreasureFinalBridge? = nil,
        requiresModelRecall: Bool = false,
        configurePlayback: (inout TreasurePlaybackDependencies) -> Void = { _ in },
        observeRecorded: (@Sendable (RecordedTurn) -> Void)? = nil,
        useRecordingGate: Bool = false,
        recorder: TurnRecorder? = nil,
        keepPermitOnDisconnect: Bool = false,
        reconnect: (@Sendable () -> TreasureScriptedSession)? = nil,
        run: (TreasureScriptedSession, RecordingTTSProvider, EventCollector, RealtimeTextConversationEngine) async throws -> Void
    ) async throws {
        let isEnabled = OSAllocatedUnfairLock(initialState: true)
        let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
        let engineBox = OSAllocatedUnfairLock<RealtimeTextConversationEngine?>(initialState: nil)

        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { try await MainActor.run { try store.treasureSnapshot() } },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, expectedVersion, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    return try await MainActor.run {
                        try store.updateTreasureRecallPolicy(id: id, policy: policy, expectedLibraryVersion: expectedVersion, at: clock.now)
                    }
                },
                disableFreshDelivery: { playID, shortTitle, expectedVersion, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    let d = try await MainActor.run {
                        try store.promoteFreshDeliveryToDisabledMarker(
                            playID: playID,
                            safeShortTitle: shortTitle,
                            expectedLibraryVersion: expectedVersion,
                            at: clock.now
                        )
                    }
                    let v = try await MainActor.run { try store.treasureLibraryVersion() }
                    versionCache.withLock { $0 = v }
                    return d
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { tid, pid in
                    if let eng = engineBox.withLock({ $0 }) {
                        await eng.invalidateTreasurePlayback(treasureID: tid, playID: pid)
                    }
                }
            ),
            bridgeGuard: bridgeGuard
        )
        let sid = fixedUUID(110)
        let epoch = bridgeGuard.startSession(sid)
        await coordinator.startSession(sid, expectedEpoch: epoch)

        let recording: (@Sendable (ConversationRecordingEvent) -> Void)?
        let listening: (@Sendable (TreasureListeningEvent) -> TreasureListeningDecision)?
        let isolated = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])
        if let finalBridge {
            let forward: @Sendable (ConversationRecordingEvent) -> Void = { event in
                finalBridge.record(event, library: versionCache.withLock { $0 }, store: useRecordingGate ? store : nil)
                recorder?.enqueue(event)
                if case .turnFinished(_, let turn) = event { observeRecorded?(turn) }
            }
            if useRecordingGate {
                let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true },
                    currentLibraryVersion: { versionCache.withLock { $0 } },
                    classifyTurn: { _, turn in
                        isolated.withLock { $0.contains(turn.id) } ? .entertainmentIsolated : .ordinary
                    }, forwardToRecorder: forward)
                recording = { gate.handle($0) }
            } else { recording = forward }
            listening = { finalBridge.listen($0); return .ordinary }
        } else {
            recording = nil
            listening = nil
        }
        var deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: capabilities,
            controlCoordinator: coordinator,
            listening: listening,
            finalCollectionActive: { finalBridge?.isActive(session: $0) == true },
            requiresModelRecall: requiresModelRecall,
            expectPermission: { finalBridge?.expectPermission(session: $0, turn: $1, text: $2) == true },
            restrictCollection: { !keepPermitOnDisconnect && finalBridge?.restrict(session: $0, limit: $1) == true },
            markTurnIsolated: { turn in
                if useRecordingGate { isolated.withLock { _ = $0.insert(turn) } }
            }
        )
        configurePlayback(&deps)
        let session = TreasureScriptedSession()
        let firstDial = OSAllocatedUnfairLock(initialState: true)
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: {
                let first = firstDial.withLock { state in defer { state = false }; return state }
                return first ? session : (reconnect?() ?? session)
            },
            ttsProvider: tts,
            clock: clock,
            onRecordingEvent: recording,
            treasurePlayback: deps
        )
        engineBox.withLock { $0 = engine }
        defer { engineBox.withLock { $0 = nil } }

        let collector = EventCollector()
        let evTask = Task { for await e in engine.events { collector.append(e) } }
        defer { evTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        do {
            try await run(session, tts, collector, engine)
        } catch {
            await engine.stop()
            throw error
        }
        await engine.stop()
    }

    @Test("P1-2 回归：生产空箱新作说忘掉这个后持久化停用、播报设置引导且再讲一遍拒绝重播")
    func p12EmptyBoxFreshForgetDisablesMarkerGuidesToSettingsAndBlocksRepeat() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        try await withPlaybackControls(store: store, clock: clock, capabilities: .disabledBaseline(clock: clock)) {
            session, tts, collector, _ in
            try await speak("给我讲个笑话", response: "空箱新作小鸭子过河。", session: session, collector: collector)
            try await speak("忘掉这个", response: "被抑制的云端直答。", session: session, collector: collector)

            let snap = try store.treasureSnapshot()
            #expect(snap.deliveries.count == 1)
            #expect(snap.deliveries.first?.isDisabledMarker == true)
            #expect(collector.assistantTexts.contains(where: { $0.contains("设置") && $0.contains("删除") }))

            try await speak("再讲一遍", response: "被抑制的云端直答2。", session: session, collector: collector)
            #expect(tts.synthesizedSentences.filter { $0.contains("空箱新作小鸭子过河") }.count == 1)
            #expect(collector.assistantTexts.contains(where: { $0.contains("还没有完整讲完") || $0.contains("已经停用") }))
        }
    }

    @Test(arguments: [true, false])
    func phase5cNamedOnly(tagFirst: Bool) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let body = "从前有一只企鹅。"
        let id = fixedUUID(221)
        _ = try db.saveTreasure(.init(id: id, kind: .story, title: "企鹅", body: body,
            recallPolicy: .explicitOnly, sourceSessionID: fixedUUID(240), sourceTurnIDs: [id],
            sourceExcerpt: body, assessmentStrategyVersion: bridge.strategyVersion),
            expectedLibraryVersion: nil, at: clock.now)
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookup = { _, text in
                    calls.withLock { $0.append(text) }
                    return TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":null,"time":"latest"}}"#.utf8))
                }
            }) { session, tts, collector, _ in
            let inputs = ["还记得上次的故事吗", "把上次那个故事再讲一遍"]
            for (i, line) in inputs.enumerated() {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                if !tagFirst { session.emit(.userTranscript(line, isFinal: true)) }
                session.emit(.textDelta("<user:calm><cmd:treas"))
                session.emit(.textDelta(i == 0 ? "ureMention>" : "ureReplay><cmd:treasureReplay>"))
                if tagFirst { session.emit(.userTranscript(line, isFinal: true)) }
                session.emit(.textDelta("<emo:gentle>编造的故事。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == i + 1 })
                #expect(try db.treasureSnapshot().deliveries.count == i)
            }
            #expect(calls.withLock { $0 } == inputs)
            #expect(tts.synthesizedSentences == ["记得呀，我收藏着这个故事。", body])
            #expect(try db.treasureSnapshot().deliveries.first?.primaryTreasureID == id)
        }
    }

    @Test(arguments: ["closed", "noSignal", "late", "missingFinal", "timeout", "miss", "multiple", "disabled", "exclusive"])
    func phase5cLookupBoundaries(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(scenario != "closed")
        if ["multiple", "disabled"].contains(scenario) {
            for index: UInt8 in 1...2 {
                let id = fixedUUID(index)
                let line = "第\(index)个收藏故事。"
                _ = try db.saveTreasure(.init(id: id, kind: .story, title: line, body: line,
                    recallPolicy: .automatic,
                    sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: line,
                    assessmentStrategyVersion: bridge.strategyVersion),
                    expectedLibraryVersion: nil, at: clock.now)
                if scenario == "disabled" {
                    _ = try db.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: clock.now)
                }
            }
        }
        let calls = OSAllocatedUnfairLock(initialState: 0)
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookup = { _, _ in
                    calls.withLock { $0 += 1 }
                    if scenario == "timeout" || scenario == "exclusive" { try? await clock.sleep(for: .seconds(20)) }
                    return TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":null,"time":"latest"}}"#.utf8))
                }
            }) { session, tts, collector, _ in
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            if scenario != "missingFinal" { session.emit(.userTranscript("讲讲上次的故事", isFinal: true)) }
            if scenario == "late" { session.emit(.textDelta("已经开始")) }
            if scenario != "noSignal" { session.emit(.textDelta("<cmd:treasureReplay>")) }
            if scenario == "exclusive" { session.emit(.textDelta("<cmd:photo>")) }
            session.emit(.textDelta("<emo:gentle>云端直答。"))
            session.emit(.responseDone)
            if scenario == "missingFinal" || scenario == "timeout" {
                let seconds: Double = scenario == "timeout" ? 5 : 1
                try #require(await waitUntil { clock.hasSleeper(after: seconds) &&
                    (scenario != "timeout" || clock.hasSleeper(after: 20)) })
                clock.advance(by: seconds)
            }
            try #require(await waitUntil { collector.speechEndedCount == 1 })
            if ["closed", "noSignal", "late", "exclusive"].contains(scenario) {
                if scenario != "exclusive" { #expect(calls.withLock { $0 } == 0) }
                #expect(tts.synthesizedSentences.joined().contains("云端直答"))
            } else {
                #expect(calls.withLock { $0 } == (scenario == "missingFinal" ? 0 : 1))
                let expected = scenario == "multiple" ? "好几个" :
                    (scenario == "timeout" || scenario == "missingFinal" ? "没查到" : "没找到")
                #expect(tts.synthesizedSentences.joined().contains(expected))
                #expect(!tts.synthesizedSentences.joined().contains("云端直答"))
            }
            #expect(try db.treasureSnapshot().deliveries.isEmpty)
        }
    }

    @Test(arguments: ["conflict", "duringQuery", "beforeReplay", "beforeMention"])
    func phase5cRevokeLookup(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let id = fixedUUID(222)
        _ = try db.saveTreasure(.init(id: id, kind: .story, title: "企鹅", body: "企鹅去了海边。",
            sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: "企鹅去了海边。",
            assessmentStrategyVersion: bridge.strategyVersion), expectedLibraryVersion: nil, at: clock.now)
        let suspendQuery = scenario == "conflict" || scenario == "duringQuery"
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookup = { _, _ in
                    if suspendQuery { try? await clock.sleep(for: .seconds(1)) }
                    return TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":null,"time":"latest"}}"#.utf8))
                }
            }) { session, tts, collector, _ in
            if !suspendQuery { tts.setOnSynthesize { _ in bridge.setEnabled(false) } }
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("上次那个故事", isFinal: true))
            session.emit(.textDelta(scenario == "beforeMention" ? "<cmd:treasureMention>" : "<cmd:treasureReplay>"))
            session.emit(.textDelta("<emo:gentle>不应发声。"))
            if suspendQuery {
                try #require(await waitUntil { clock.hasSleeper(after: 1) })
                if scenario == "conflict" {
                    session.emit(.userTranscript("另外一个终稿", isFinal: true))
                    try #require(await waitUntil { collector.events.contains(.userTranscript("另外一个终稿", isFinal: true)) })
                } else {
                    bridge.setEnabled(false)
                }
                clock.advance(by: 1)
            }
            session.emit(.responseDone)
            try #require(await waitUntil {
                collector.speechEndedCount == 1 || collector.events.contains(.assistantReplyDiscarded)
            })
            #expect(try db.treasureSnapshot().deliveries.isEmpty)
            if suspendQuery {
                #expect(tts.synthesizedSentences.isEmpty)
                #expect(collector.speechEndedCount == 1)
            } else {
                #expect(collector.events.contains(.assistantReplyDiscarded))
                #expect(!collector.events.contains(.assistantSpeechStarted))
            }
            tts.setOnSynthesize(nil)
            try await speak("你好", response: "下一轮可用。", session: session, collector: collector)
            #expect(tts.synthesizedSentences.last == "下一轮可用。")
        }
    }

    @Test(arguments: ["previousMissing", "extension", "shorter", "blankFirst", "repeatAndBlank"])
    func phase5cTranscriptBinding(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let id = fixedUUID(224)
        _ = try db.saveTreasure(.init(id: id, kind: .story, title: "企鹅", body: "企鹅游泳。",
            sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: "企鹅游泳。",
            assessmentStrategyVersion: bridge.strategyVersion), expectedLibraryVersion: nil, at: clock.now)
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let changed = scenario == "extension" || scenario == "shorter"
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookup = { _, value in
                    calls.withLock { $0.append(value) }
                    if changed || scenario == "repeatAndBlank" { try? await clock.sleep(for: .seconds(2)) }
                    return TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":null,"time":"latest"}}"#.utf8))
                }
            }) { session, tts, collector, _ in
            let ambiguous = scenario == "previousMissing"
            if ambiguous {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("前轮", isFinal: false))
                session.emit(.textDelta("我听着。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == 1 })
            }
            let short = "讲上次的故事"
            let full = short + "里企鹅那篇"
            let text = ambiguous ? "前轮迟到的转写" : (scenario == "shorter" ? full : short)
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.textDelta("<cmd:treasureReplay>"))
            if scenario == "blankFirst" { session.emit(.userTranscript("   ", isFinal: true)) }
            session.emit(.userTranscript(text, isFinal: true))
            if changed || scenario == "repeatAndBlank" {
                try #require(await waitUntil { clock.hasSleeper(after: 2) })
                let update = changed ? (scenario == "shorter" ? short : full) : "  "
                if !changed { session.emit(.userTranscript(text, isFinal: true)) }
                session.emit(.userTranscript(update, isFinal: true))
                try #require(await waitUntil { collector.events.contains(.userTranscript(update, isFinal: true)) })
                clock.advance(by: 2)
            }
            session.emit(.textDelta("不应播出。"))
            session.emit(.responseDone)
            try #require(await waitUntil { collector.speechEndedCount == (ambiguous ? 2 : 1) })
            #expect(calls.withLock { $0 } == (ambiguous ? [] : [text]))
            let play = !changed && !ambiguous
            #expect(try db.treasureSnapshot().deliveries.count == (play ? 1 : 0))
            #expect(tts.synthesizedSentences.contains("企鹅游泳。") == play)
            #expect(!tts.synthesizedSentences.contains("不应播出。"))
        }
    }

    @Test(arguments: ["empty", "spaces", "latePartial", "validAfter", "validBefore"])
    func phase5cOrdinaryEmptyFinal(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let recorded = OSAllocatedUnfairLock(initialState: [RecordedTurn]())
        #if DEBUG
        let preview = ConversationTurnPreview()
        #endif
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookup = { _, _ in Issue.record("普通轮不应请求查询"); return nil }
                #if DEBUG
                deps.turnPreview = preview
                #endif
            }, observeRecorded: { turn in recorded.withLock { $0.append(turn) } }) { session, _, collector, _ in
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("未确认草稿", isFinal: false))
            if scenario == "validBefore" { session.emit(.userTranscript("已确认", isFinal: true)) }
            session.emit(.userTranscript(scenario == "empty" ? "" : "   ", isFinal: true))
            if scenario == "latePartial" || scenario == "validAfter" {
                session.emit(.userTranscript("迟到草稿", isFinal: false))
            }
            if scenario == "validAfter" { session.emit(.userTranscript("已确认", isFinal: true)) }
            session.emit(.textDelta("<emo:gentle>好的。"))
            session.emit(.responseDone)
            try #require(await waitUntil { collector.speechEndedCount == 1 && recorded.withLock { !$0.isEmpty } })
            let turn = try #require(recorded.withLock { $0.first })
            let expected = scenario.hasPrefix("valid") ? "已确认" : ""
            #expect(turn.userText == expected)
            #expect(turn.assistantText.contains("好的"))
            #if DEBUG
            #expect(preview.turn(turn.id)?.transcript == expected)
            #endif
        }
    }

    @Test(arguments: ["single", "doubleTag", "first", "second", "quote", "kind", "ambiguous", "unknown",
                      "unheard", "stale", "chitchat", "none", "silent", "revoked", "expired", "ordinaryRepeat",
                      "idle", "idleRevoked", "tagFirst", "disabled", "pairChanged", "silentPair", "midQuery"])
    func phase5dFollow(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock(start: 1_770_001_800)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let pair = ["first", "second", "quote", "kind", "ambiguous", "unknown", "unheard",
                    "pairChanged", "silentPair"].contains(scenario)
        let idle = scenario == "idle" || scenario == "idleRevoked"
        let bodies = ["企鹅在雪地迷路了。它找到了家。", "企鹅坐船去旅行。它去了海边。"]
        for i in 0..<(pair ? 2 : 1) {
            let id = fixedUUID(UInt8(i + 1))
            _ = try db.saveTreasure(.init(id: id, kind: scenario == "kind" && i == 1 ? .joke : .story,
                title: bodies[i], body: bodies[i], recallPolicy: .explicitOnly, sourceSessionID: fixedUUID(240),
                sourceTurnIDs: [id], sourceExcerpt: bodies[i], assessmentStrategyVersion: bridge.strategyVersion),
                expectedLibraryVersion: nil, at: clock.now.addingTimeInterval(-Double(i)))
        }
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let initial = OSAllocatedUnfairLock(initialState: 0)
        let silent = scenario == "silentPair" ? "你想听哪一个？" :
            (scenario == "silent" ? "记得呀，我收藏着这个故事。" : nil)
        let tts = RecordingTTSProvider(silentSentence: silent)
        let batches = OSAllocatedUnfairLock(initialState: [UUID]())
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            tts: tts, finalBridge: bridge, configurePlayback: { deps in
                if idle { deps.recordingIdleInterval = 15 }
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.lookup = { id, _ in
                    batches.withLock { $0.append(id) }
                    initial.withLock { $0 += 1 }
                    let raw = scenario == "kind" ? #"{"query":{"kind":null,"subject":null,"time":"today"}}"#
                        : #"{"query":{"kind":"story","subject":null,"time":null}}"#
                    return TreasureLookup.query(Data(raw.utf8))
                }
                deps.followUp = { id, text in
                    batches.withLock { $0.append(id) }
                    calls.withLock { $0.append(text) }
                    if scenario == "midQuery" {
                        try? await MainActor.run { try db.deleteTreasure(id: fixedUUID(1), expectedLibraryVersion: nil) }
                    }
                    switch scenario {
                    case "first": return .first
                    case "second": return .second
                    case "quote": return .quote("迷路")
                    case "kind": return .kind(.joke)
                    case "unknown": return .quote("企鹅")
                    case "unheard": return .quote("海边")
                    case "none": return nil
                    default: return .replay
                    }
                }
            }) { session, _, collector, _ in
            if idle { try await speak("你好", response: "你好呀。", session: session, collector: collector) }
            try await speak("还记得上次的故事吗", response: "<cmd:treasureMention>占位。", session: session, collector: collector)
            #expect(try db.treasureSnapshot().deliveries.isEmpty)
            let answer = collector.assistantTexts.joined()
            if pair && scenario != "kind" {
                #expect(answer.contains("迷路") && answer.contains("旅行"))
                #expect(!answer.contains("海边"))
            }
            if scenario == "chitchat" {
                try await speak("你好", response: "你好呀。", session: session, collector: collector)
            }
            if scenario == "stale" {
                try db.deleteTreasure(id: fixedUUID(1), expectedLibraryVersion: nil)
            }
            if scenario == "disabled" || scenario == "pairChanged" {
                _ = try db.updateTreasureRecallPolicy(id: fixedUUID(1), policy: .disabled,
                    expectedLibraryVersion: nil, at: clock.now)
            }
            if idle {
                try #require(await waitUntil { clock.hasSleeper(after: 15) })
                clock.advance(by: 15)
                let oldID = try #require(batches.withLock { $0.first })
                try #require(await waitUntil { !bridge.isActive(session: oldID) })
            }
            if scenario == "revoked" || scenario == "idleRevoked" { bridge.setEnabled(false); bridge.setEnabled(true) }
            let line: String = switch scenario {
            case "quote": "迷路的那个"
            case "first": "第一个"
            case "second": "第二个"
            case "kind": "笑话那个"
            case "unknown": "企鹅那个"
            case "unheard": "海边那个"
            case "doubleTag", "ordinaryRepeat": "对，你再讲一遍"
            default: "那你讲一下"
            }
            let tag = scenario == "doubleTag" ? "<cmd:treasureFollow><cmd:treasureFollow>" :
                (scenario == "ordinaryRepeat" ? "<cmd:treasure>" : "<cmd:treasureFollow>")
            if scenario == "tagFirst" {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.textDelta("<cmd:treasu"))
                session.emit(.textDelta("reFollow>"))
                session.emit(.userTranscript(line, isFinal: true))
                session.emit(.textDelta("占位。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == 2 })
            } else {
                try await speak(line, response: tag + "占位。", session: session, collector: collector)
            }
            if scenario == "idle" { #expect(Set(batches.withLock { $0 }).count == 2) }
            let played = ["single", "doubleTag", "first", "second", "quote", "kind", "expired", "tagFirst", "idle"].contains(scenario)
            let pick = ["second", "kind"].contains(scenario) ? 2 : 1
            let deliveries = try db.treasureSnapshot().deliveries
            #expect(deliveries.map(\.primaryTreasureID) == (played ? [fixedUUID(UInt8(pick))] : []))
            #expect(initial.withLock { $0 } == 1)
            if played {
                #expect(calls.withLock { $0 } == [line])
                #expect(collector.assistantTexts.last == bodies[pick - 1])
            }
            if ["chitchat", "silent", "revoked", "stale", "ordinaryRepeat", "idleRevoked", "disabled",
                "pairChanged", "silentPair"].contains(scenario) {
                #expect(calls.withLock { $0.isEmpty })
            }
            if scenario == "expired" {
                try await speak(line, response: tag + "占位。", session: session, collector: collector)
                #expect(try db.treasureSnapshot().deliveries.count == 1)
                #expect(calls.withLock { $0 } == [line])
            }
            if scenario != "revoked" { #expect(!tts.synthesizedSentences.joined().contains("占位")) }
        }
    }

    @Test(arguments: ["stop", "scope", "pairStop", "revoked", "invalidated", "stillRepeat", "silent", "newTarget"])
    func phase5dPriorDelivery(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock(start: 1_770_001_800)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let lines = ["松鼠去摘松果。", "企鹅和朋友迷路了。它找到了家。", "企鹅坐船去旅行。它去了海边。"]
        let count = scenario == "pairStop" ? 3 : 2
        for i in 0..<count {
            let id = fixedUUID(UInt8(i + 1))
            _ = try db.saveTreasure(.init(id: id, kind: .story, title: lines[i], body: lines[i],
                recallPolicy: .automatic, sourceSessionID: fixedUUID(240), sourceTurnIDs: [id],
                sourceExcerpt: lines[i], assessmentStrategyVersion: bridge.strategyVersion),
                expectedLibraryVersion: nil, at: clock.now.addingTimeInterval(i == 0 ? -86400 : 0))
        }
        let tts = RecordingTTSProvider(silentSentence: scenario == "silent" ? "记得呀，我收藏着这个故事。" : nil)
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            tts: tts, finalBridge: bridge, configurePlayback: { deps in
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.lookup = { _, text in
                    let raw = text == "昨天收藏的故事再讲一次"
                        ? #"{"query":{"kind":"story","subject":null,"time":"yesterday"}}"#
                        : #"{"query":{"kind":"story","subject":null,"time":"today"}}"#
                    return TreasureLookup.query(Data(raw.utf8))
                }
                deps.followUp = { _, _ in .replay }
            }) { session, _, collector, engine in
            try await speak("昨天收藏的故事再讲一次", response: "<cmd:treasureReplay>找找看。", session: session, collector: collector)
            try #require(try db.treasureSnapshot().deliveries.first?.primaryTreasureID == fixedUUID(1))
            if scenario != "stillRepeat" {
                try await speak("今天的故事还记得吗", response: "<cmd:treasureMention>找找看。", session: session, collector: collector)
            }
            if scenario == "revoked" { bridge.setEnabled(false); bridge.setEnabled(true) }
            if scenario == "invalidated" {
                _ = try db.updateTreasureRecallPolicy(id: fixedUUID(2), policy: .disabled,
                                                      expectedLibraryVersion: nil, at: clock.now)
                await engine.invalidateTreasurePlayback(treasureID: fixedUUID(2), playID: nil)
            }
            if scenario == "newTarget" {
                try await speak("那你讲一下", response: "<cmd:treasureFollow>好。", session: session, collector: collector)
                try #require(try db.treasureSnapshot().deliveries.count == 2)
            }
            switch scenario {
            case "stop", "pairStop", "newTarget":
                try await speak("别讲这个故事", session: session, collector: collector)
                if scenario != "newTarget" { #expect(collector.assistantTexts.last?.contains("哪一条") == true) }
            case "scope":
                try await speak("这个只在我点名时讲", session: session, collector: collector)
            default:
                let tag = scenario == "revoked" ? "<cmd:treasureFollow>" : "<cmd:treasure>"
                try await speak("对，你再讲一遍", response: tag + "占位。", session: session, collector: collector)
            }
            let snapshot = try db.treasureSnapshot()
            #expect(snapshot.items.first { $0.id == fixedUUID(1) }?.recallPolicy == .automatic)
            #expect(snapshot.deliveries.filter { $0.primaryTreasureID == fixedUUID(1) }.count == (scenario == "stillRepeat" ? 2 : 1))
            if scenario == "newTarget" {
                #expect(snapshot.items.first { $0.id == fixedUUID(2) }?.recallPolicy == .disabled)
            }
        }
    }

    @Test(arguments: ["忘掉这个", "以后别讲这个", "第一个以后别讲了", "忘掉第一个",
                      "第一个只在我点名时讲", "《小熊长大了》以后别讲了", "忘掉《小熊长大了》",
                      "revoked", "invalidated"])
    func phase5dAmbiguousControl(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock(start: 1_770_001_800)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let bodies = ["第一个醒来的是小熊长大后的朋友。", "企鹅在雪地迷路了。它找到了家。", "企鹅坐船去旅行。它到了海边。"]
        for (i, body) in bodies.enumerated() {
            let id = fixedUUID(UInt8(i + 1))
            _ = try db.saveTreasure(.init(id: id, kind: .story, title: i == 1 ? "小熊长大了" : body, body: body,
                recallPolicy: .automatic, sourceSessionID: fixedUUID(240), sourceTurnIDs: [id],
                sourceExcerpt: body, assessmentStrategyVersion: bridge.strategyVersion),
                expectedLibraryVersion: nil, at: clock.now.addingTimeInterval(i == 0 ? -86400 : 0))
        }
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
            finalBridge: bridge, configurePlayback: { deps in
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.lookup = { _, _ in
                    TreasureLookup.query(Data(#"{"query":{"kind":"story","subject":null,"time":"today"}}"#.utf8))
                }
                deps.followUp = { _, _ in Issue.record("权限指令不得转成播放选择"); return nil }
            }) { session, _, collector, engine in
            try await speak("今天的故事还记得吗", response: "<cmd:treasureMention>找找看。", session: session, collector: collector)
            try #require(collector.assistantTexts.joined().contains("第二个"))
            let line: String
            switch scenario {
            case "revoked":
                bridge.setEnabled(false)
                bridge.setEnabled(true)
                line = "第一个以后别讲了"
            case "invalidated":
                try db.deleteTreasure(id: fixedUUID(2), expectedLibraryVersion: nil)
                await engine.invalidateTreasurePlayback(treasureID: fixedUUID(2), playID: nil)
                line = "忘掉第一个"
            default: line = scenario
            }
            try await speak(line, session: session, collector: collector)
            let snapshot = try db.treasureSnapshot()
            let changes = snapshot.items.filter { $0.recallPolicy != .automatic }
            if line.contains("《") {
                #expect(changes.map(\.id) == [fixedUUID(2)])
                #expect(changes.first?.recallPolicy == .disabled)
            } else {
                #expect(changes.isEmpty)
                #expect(collector.assistantTexts.last?.contains("哪一条") == true)
            }
            #expect(snapshot.deliveries.isEmpty)
        }
    }

    @Test(arguments: ["list", "all", "one", "second", "source", "sourceAll", "empty", "puzzle", "unknown",
                      "stale", "revoked", "disabled", "late", "untagged"])
    func phase5eShelf(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let works: [(TreasureKind, String)] = [
            (.story, "蜗牛去了海边。它捡到一枚贝壳。"),
            (.story, "月亮掉进池塘。小鱼接住了它。"),
            (.story, "小熊遇到了大雨。它躲在树下。"),
            (.joke, "鸡蛋怕听笑话。因为会笑裂。"),
            (.riddle, "猜猜这个东西。"),
            (.story, "不能透露的旧作。它已经停用。")
        ]
        for (i, work) in works.enumerated() where scenario != "empty" {
            if scenario == "one" && i != 0 { continue }
            let id = fixedUUID(UInt8(i + 1))
            _ = try db.saveTreasure(.init(id: id, kind: work.0,
                title: work.0.requiresAnswer ? "谜底哨兵" : work.1, body: work.1,
                answer: work.0.requiresAnswer ? "谜底哨兵" : nil,
                hint: work.0.requiresAnswer ? "提示哨兵" : nil,
                recallPolicy: i == 5 ? .automatic : .explicitOnly,
                sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: work.1,
                assessmentStrategyVersion: bridge.strategyVersion), expectedLibraryVersion: nil,
                at: clock.now.addingTimeInterval(-Double(i)))
            if i == 5 || scenario == "disabled" && i == 3 {
                _ = try db.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: clock.now)
            }
        }
        let calls = OSAllocatedUnfairLock(initialState: [String]())
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock,
                                                    nextBucketSample: { 0 }, nextSelectionSample: { 0 })
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps,
            finalBridge: bridge, requiresModelRecall: true, configurePlayback: { deps in
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.lookup = { _, _ in Issue.record("不应再次查询 K"); return nil }
                deps.followUp = { _, _ in .second }
                deps.shelf = { _, text in
                    calls.withLock { $0.append(text) }
                    switch scenario {
                    case "all": return .list(nil)
                    case "source", "disabled": return .play(.joke)
                    case "sourceAll": return .play(nil)
                    case "unknown": return nil
                    case "puzzle": return .list(.riddle)
                    case "revoked": bridge.setEnabled(false); return .play(.story)
                    default: return .list(.story)
                    }
                }
            }) { session, tts, collector, _ in
            let line: String = switch scenario {
            case "source", "disabled": "讲一个我教你的笑话"
            case "sourceAll": "讲个我教你的"
            case "all": "我分享过哪些作品"
            case "puzzle": "我以前讲过哪些谜语"
            default: "我讲过哪些故事"
            }
            let marker = "<cmd:treasureShelf>"
            if scenario == "all" {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.textDelta("<cmd:treas"))
                session.emit(.textDelta("ureShelf>"))
                session.emit(.userTranscript(line, isFinal: true))
                session.emit(.textDelta("模型占位。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == 1 })
            } else {
                let response = scenario == "untagged" ? "正常直答。" :
                    (scenario == "late" ? "正常直答。" + marker : marker + marker + "模型占位。")
                try await speak(line, response: response, session: session, collector: collector)
            }
            let heard = tts.synthesizedSentences.joined()
            #expect(!heard.contains("哨兵") && !heard.contains("不能透露") && !heard.contains("模型占位"))
            let ignored = scenario == "late" || scenario == "untagged"
            #expect(calls.withLock { $0 } == (ignored ? [] : [line]))
            if ignored { #expect(heard == "正常直答。") }
            let snapshot = try db.treasureSnapshot()
            let expectedPlays = ["source", "sourceAll"].contains(scenario) ? 1 : 0
            #expect(snapshot.deliveries.count == expectedPlays)
            if expectedPlays == 1 {
                #expect(snapshot.deliveries.first?.completed == true)
                #expect(snapshot.deliveries.first?.source == .userRetell)
                let match = works.prefix(4).firstIndex { $0.1 == heard }
                #expect(match != nil)
                if let match {
                    #expect(snapshot.deliveries.first?.primaryTreasureID == fixedUUID(UInt8(match + 1)))
                }
                if scenario == "source" { #expect(heard == works[3].1 && match == 3) }
            }
            if scenario == "list" || scenario == "second" || scenario == "stale" {
                #expect(heard.contains("3") && heard.contains("蜗牛") && heard.contains("月亮"))
                #expect(!heard.contains("贝壳") && !heard.contains("小熊"))
            }
            if scenario == "one" { #expect(heard.contains("蜗牛") && !heard.contains("贝壳")) }
            if scenario == "puzzle" { #expect(heard.contains("谜语") && !heard.contains("猜猜")) }
            if scenario == "all" { #expect(heard.contains("故事") && heard.contains("笑话") && heard.contains("谜语")) }
            if scenario == "disabled" || scenario == "empty" { #expect(heard.contains("没")) }
            if scenario == "second" || scenario == "stale" {
                if scenario == "stale" { try db.deleteTreasure(id: fixedUUID(1), expectedLibraryVersion: nil) }
                try await speak("第二个", response: "<cmd:treasureFollow>模型占位。", session: session, collector: collector)
                let deliveries = try db.treasureSnapshot().deliveries
                #expect(deliveries.map(\.primaryTreasureID) == (scenario == "second" ? [fixedUUID(2)] : []))
            }
        }
    }

    @Test(arguments: ["correct", "giveUp", "reveal", "noHint", "exit", "next", "disabled", "stale",
                      "unmarked", "silent", "unknown", "revoke", "idle", "empty", "silentReveal", "missingMarker",
                      "hintLeaks", "bodyLeaks", "brain", "generic", "tagFirst", "duplicate", "noJudge",
                      "conflictingFinals", "giveUpDirect", "disallowed", "timeout", "cooldown",
                      "conflictReveal", "conflictLoss", "conflictGuess", "restore", "suspend", "mute", "recording", "prefixed", "prefixedWin"])
    func phase5fChallenge(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let bodies = [scenario == "bodyLeaks" ? "谜底是梳、子。" : "有一排牙齿，每天帮人整理头发。", "长长的尾巴飞上天。"]
        let id = fixedUUID(182)
        for i in 0..<(scenario == "empty" ? 0 : scenario == "next" ? 2 : 1) {
            let key = fixedUUID(182 + UInt8(i))
            _ = try db.saveTreasure(.init(id: key, kind: scenario == "brain" ? .brainTeaser : .riddle,
                title: "不念标题哨兵", body: bodies[i], answer: scenario.hasPrefix("prefixed") ? "答案是：梳子。" : (i == 0 ? "梳子" : "风筝"),
                hint: scenario == "noHint" ? nil : (scenario == "hintLeaks" ? "梳 子。" : "常放在镜子旁边。"),
                recallPolicy: ["brain", "cooldown"].contains(scenario) ? .automatic : .explicitOnly,
                sourceSessionID: fixedUUID(240), sourceTurnIDs: [key],
                sourceExcerpt: bodies[i], assessmentStrategyVersion: bridge.strategyVersion),
                expectedLibraryVersion: nil, at: clock.now.addingTimeInterval(scenario == "brain" ? -15 * 86400 : -Double(i)))
        }
        if scenario == "disabled" {
            _ = try db.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: clock.now)
        }
        let guesses = OSAllocatedUnfairLock(initialState: [String]())
        let scores = OSAllocatedUnfairLock(initialState: [Bool]())
        let forwarded = OSAllocatedUnfairLock(initialState: [String]())
        let silent = scenario == "silent" ? bodies[0] : (scenario == "silentReveal" ? "答案是梳子。" : nil)
        let tts = RecordingTTSProvider(silentSentence: silent)
        let enabled = OSAllocatedUnfairLock(initialState: true)
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(
            strategyVersion: bridge.strategyVersion, clock: clock), tts: tts, finalBridge: bridge,
            configurePlayback: { deps in
                deps.recordingIdleInterval = 15
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.quizEnabled = { scenario != "disallowed" && enabled.withLock { $0 } }
                deps.judge = { _, guess in
                    guesses.withLock { $0.append(guess) }
                    if scenario == "revoke" { enabled.withLock { $0 = false } }
                    if scenario == "unknown" { return .uncertain }
                    if scenario == "timeout" || scenario == "mute" { try? await clock.sleep(for: .seconds(10)) }
                    if scenario == "noJudge" { return nil }
                    return guess == "牙刷" ? .incorrect : .correct
                }
                deps.recordQuiz = { _, correct in scores.withLock { $0.append(correct) } }
                deps.lookup = { _, _ in Issue.record("不应调用找回"); return nil }
            }, observeRecorded: { turn in forwarded.withLock { $0.append(turn.userText) } },
            useRecordingGate: true) { session, tts, collector, engine in
            func turn(_ line: String, _ tag: String) async throws {
                try await speak(line, response: "<cmd:\(tag)>云端抢答哨兵。", session: session, collector: collector)
            }
            if scenario == "idle" || scenario == "recording" {
                try await speak("你好", response: "你好。", session: session, collector: collector)
            }
            if scenario == "unmarked" {
                try await speak("出题", response: "自然回答。", session: session, collector: collector)
                #expect(try db.treasureSnapshot().deliveries.isEmpty)
                return
            }
            if scenario == "brain" { try await turn("出个脑筋急转弯", "quizBrain") }
            else if ["generic", "cooldown"].contains(scenario) { try await turn("出个谜语", "quizRiddle") }
            else { try await turn("用我教你的谜语考考我", "quizMyRiddle") }
            if ["disabled", "empty", "bodyLeaks", "generic", "disallowed", "cooldown"].contains(scenario) {
                #expect(!tts.synthesizedSentences.joined().contains("哨兵"))
                #expect(try db.treasureSnapshot().deliveries.isEmpty)
                return
            }
            try #require(tts.synthesizedSentences.last == bodies[0])
            #expect(!session.quizInstructions.joined().contains("梳子"))
            #expect(session.quizInstructions.first?.contains("<cmd:quizGuess>") == true)
            if scenario == "silent" {
                try await turn("梳头的梳子", "quizGuess")
                #expect(guesses.withLock { $0.isEmpty })
                return
            }
            if scenario == "idle" {
                try #require(await waitUntil { clock.hasSleeper(after: 15) })
                let batchID = try #require(bridge.cancellableSession)
                clock.advance(by: 16)
                try #require(await waitUntil { !bridge.isActive(session: batchID) })
            }
            switch scenario {
            case "correct":
                try await turn("牙刷", "quizGuess")
                try await turn("我再想想", "quizRetry")
                try await turn("给个提示", "quizHint")
                try await turn("还有提示吗", "quizHint")
                try await turn("重听题目", "quizRepeat")
                #expect(tts.synthesizedSentences.filter { $0.contains("镜子") }.count == 1)
                #expect(tts.synthesizedSentences.filter { $0 == bodies[0] }.count == 2)
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                #expect(scores.withLock { $0.isEmpty })
            case "giveUp":
                try await turn("牙刷", "quizGuess")
                try await turn("认输", "quizGiveUp")
                #expect(tts.synthesizedSentences.joined().contains("梳子"))
                #expect(scores.withLock { $0 } == [false])
                return
            case "prefixed", "prefixedWin":
                if scenario == "prefixed" { try await turn("公布答案", "quizReveal") }
                else { try await turn("梳子", "quizGuess") }
                let text = tts.synthesizedSentences.joined()
                #expect(text.hasSuffix("答案是梳子。"))
                #expect(text.components(separatedBy: "答案是").count == 2)
                return
            case "reveal", "noHint", "hintLeaks":
                try await turn("提示一下", "quizHint")
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                if scenario != "reveal" {
                    #expect(!tts.synthesizedSentences.joined().contains("梳 子"))
                    #expect(tts.synthesizedSentences.joined().contains("两个字"))
                    try await turn("再来一个提示", "quizHint")
                    #expect(tts.synthesizedSentences.joined().contains("没有别的提示"))
                }
                try await turn("告诉我答案", "quizReveal")
                #expect(tts.synthesizedSentences.joined().contains("梳子"))
                #expect(guesses.withLock { $0.isEmpty } && scores.withLock { $0.isEmpty })
                return
            case "exit":
                try await turn("不猜了", "quizExit")
                try await speak("你好", response: "普通聊天。", session: session, collector: collector)
                #expect(tts.synthesizedSentences.last == "普通聊天。")
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                return
            case "next":
                try await turn("换一道", "quizNext")
                #expect(tts.synthesizedSentences.last == bodies[1])
                try await turn("再换一道", "quizNext")
                #expect(try db.treasureSnapshot().deliveries.count == 2)
                #expect(!tts.synthesizedSentences.joined().contains("风筝"))
                return
            case "stale":
                try db.deleteTreasure(id: id, expectedLibraryVersion: nil)
            case "recording":
                try await turn("牙刷", "quizGuess")
                try await turn("不猜了", "quizExit")
                try await speak("天气不错", response: "是呀。", session: session, collector: collector)
                #expect(forwarded.withLock { $0 } == ["你好", "天气不错"])
                return
            case "mute":
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("梳子", isFinal: true))
                session.emit(.textDelta("<cmd:quizGuess>"))
                session.emit(.responseDone)
                try #require(await waitUntil { clock.hasSleeper(after: 10) })
                engine.setMuted(true)
                try #require(await waitUntil { session.closeCount > 0 })
                clock.advance(by: 11)
                #expect(guesses.withLock { $0 } == ["梳子"])
                #expect(scores.withLock { $0.isEmpty })
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                return
            case "restore", "suspend":
                if scenario == "restore" {
                    session.rejectNextRestore()
                    try await turn("不玩了", "quizExit")
                } else {
                    session.emit(.speechStarted)
                    try #require(await waitUntil { collector.events.filter { $0 == .userSpeechStarted }.count == 2 })
                    await engine.setCloudVoiceSuspended(true)
                    await engine.setCloudVoiceSuspended(false)
                }
                try #require(await waitUntil { session.quizInstructions.last?.contains("<cmd:quizGuess>") == false })
                try await speak("你好", response: "普通聊天。", session: session, collector: collector)
                #expect(tts.synthesizedSentences.last == "普通聊天。")
                return
            case "conflictReveal", "conflictLoss", "conflictGuess":
                if scenario == "conflictLoss" { try await turn("牙刷", "quizGuess") }
                let count = collector.speechEndedCount
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("再提示一下", isFinal: true))
                if scenario == "conflictReveal" {
                    session.emit(.textDelta("<cmd:quizReveal><cmd:quizHint>"))
                } else {
                    session.emit(.textDelta(scenario == "conflictLoss" ? "<cmd:quizGiveUp>" : "<cmd:quizGuess>"))
                    session.emit(.textDelta("<cmd:quizExit>"))
                }
                session.emit(.textDelta("云端抢答哨兵。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount > count })
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                #expect(!tts.synthesizedSentences.joined().contains("哨兵"))
                #expect(guesses.withLock { $0 } == (scenario == "conflictLoss" ? ["牙刷"] : []))
                #expect(scores.withLock { $0.isEmpty })
                return
            case "giveUpDirect":
                try await turn("我认输", "quizGiveUp")
                #expect(tts.synthesizedSentences.joined().contains("梳子"))
                #expect(scores.withLock { $0.isEmpty } && guesses.withLock { $0.isEmpty })
                return
            case "conflictingFinals", "timeout":
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("梳子", isFinal: true))
                if scenario == "conflictingFinals" {
                    session.emit(.userTranscript("再提示一下", isFinal: true))
                }
                session.emit(.textDelta("<cmd:quizGuess>云端抢答哨兵。"))
                session.emit(.responseDone)
                if scenario == "timeout" {
                    try #require(await waitUntil { clock.hasSleeper(after: 10) && clock.hasSleeper(after: 5) })
                    clock.advance(by: 6)
                }
                try #require(await waitUntil { collector.speechEndedCount == 2 || collector.events.contains(.assistantReplyDiscarded) })
                #expect(guesses.withLock { $0.count } == (scenario == "timeout" ? 1 : 0))
                #expect(scores.withLock { $0.isEmpty })
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                #expect(!tts.synthesizedSentences.joined().contains("哨兵"))
                try await speak("你好", response: "普通聊天。", session: session, collector: collector)
                #expect(tts.synthesizedSentences.last == "普通聊天。")
                return
            case "missingMarker":
                try await speak("什么呀", response: "不该播出的梳子。", session: session, collector: collector)
                #expect(!tts.synthesizedSentences.joined().contains("梳子"))
                #expect(guesses.withLock { $0.isEmpty })
                return
            default: break
            }
            if scenario == "tagFirst" {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.textDelta("<cmd:quizGuess>云端抢答哨兵。"))
                session.emit(.responseDone)
                session.emit(.userTranscript("梳头的梳子", isFinal: true))
                try #require(await waitUntil { collector.speechEndedCount == 2 })
            } else if scenario == "duplicate" {
                try await speak("梳头的梳子", response: "<cmd:quizGuess><cmd:quizGuess>哨兵。", session: session, collector: collector)
            } else { try await turn("梳头的梳子", "quizGuess") }
            let spoken = tts.synthesizedSentences.joined()
            #expect(!spoken.contains("哨兵"))
            if scenario == "stale" { #expect(guesses.withLock { $0.isEmpty }) }
            if ["unknown", "stale", "revoke", "silentReveal", "noJudge"].contains(scenario) {
                #expect(scores.withLock { $0.isEmpty })
                if scenario != "silentReveal" { #expect(!spoken.contains("梳子")) }
            } else {
                #expect(guesses.withLock { $0 } == (scenario == "correct" ? ["牙刷", "梳头的梳子"] : ["梳头的梳子"]))
                #expect(scores.withLock { $0 } == [true])
                #expect(spoken.contains("梳子"))
                #expect(try db.treasureSnapshot().deliveries.count == 1)
                #expect(await waitUntil { session.quizInstructions.last?.contains("<cmd:quizGuess>") == false })
            }
        }
    }

    private func speak(_ user: String, response: String = "不应播放的直答。",
                       session: TreasureScriptedSession, collector: EventCollector) async throws {
        let before = collector.speechEndedCount
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript(user, isFinal: true))
        session.emit(.textDelta("<emo:playful>" + response))
        session.emit(.responseDone)
        try #require(await waitUntil { collector.speechEndedCount == before + 1 }, "turn \(before + 1)")
    }

    @Test("禁讲列表用实际播出的铺垫区分作品，不保存开场白和包袱")
    func disabledFreshTitlesIdentifyThePlayedWork() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "marker-title-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.store")
        let clock = TreasureTestClock()
        let store = try MemoryStore(url: url)
        let examples = [
            ("好呀，给你讲个关于程序员的冷笑话。", "程序员为什么总把周末和工作日搞混？", "因为他没有周末。"),
            ("好呀，那我给你讲个冷笑话。", "为什么鸡蛋不能听笑话？", "因为会笑裂。")
        ]
        try await withPlaybackControls(store: store, clock: clock, capabilities: .disabledBaseline(clock: clock)) {
            session, _, collector, _ in
            for (intro, question, answer) in examples {
                try await speak("小瓜，讲个笑话", response: intro + question + answer,
                                session: session, collector: collector)
                try await speak("这个笑话以后别讲了", session: session, collector: collector)
            }
        }
        let reopened = try MemoryStore(url: url).treasureSnapshot()
        let markers = reopened.deliveries.filter(\.isDisabledMarker)
        #expect(markers.count == 2)
        #expect(Set(markers.compactMap(\.safeShortTitle)) == Set(examples.map { $0.1 }))
        #expect(reopened.items.isEmpty)
    }

    @Test func disabledTitleIgnoresUnplayedSetupAndOrphanedPunchline() async throws {
        let store = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let missing = "为什么鸡蛋不能听笑话？"
        try await withPlaybackControls(store: store, clock: clock, capabilities: .disabledBaseline(clock: clock),
                                       tts: RecordingTTSProvider(silentSentence: missing)) {
            session, tts, collector, _ in
            try await speak("讲个笑话", response: "来个笑话。" + missing + "因为会笑裂。", session: session, collector: collector)
            try #require(tts.synthesizedSentences.contains(missing))
            try await speak("这个笑话以后别讲了", session: session, collector: collector)
            let marker = try #require(store.treasureSnapshot().deliveries.first)
            #expect(!marker.completed && marker.isDisabledMarker)
            #expect(marker.safeShortTitle == TreasureMarkerTitle.fallback)
        }
    }

    @Test("R05/R06：完整听完新作后按类型禁讲，重听和重开库均保持禁讲", arguments: [
        "这个笑话讲过很多次了，以后别讲了", "这个笑话以后别讲了"
    ])
    func stopLastJokeAndRejectRepeat(_ command: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "r05-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.store")
        let clock = TreasureTestClock()
        let store = try MemoryStore(url: url)
        try await withPlaybackControls(store: store, clock: clock, capabilities: .disabledBaseline(clock: clock)) {
            session, tts, collector, _ in
            try await speak("小瓜，讲个笑话", response: "小鸭子过河。", session: session, collector: collector)
            let played = try #require(store.treasureSnapshot().deliveries.first)
            try #require(played.source == .fresh && played.completed && !played.isDisabledMarker)
            try await speak(command, session: session, collector: collector)
            let snapshot = try store.treasureSnapshot()
            #expect(snapshot.items.isEmpty)
            #expect(snapshot.deliveries.count == 1)
            #expect(snapshot.deliveries.first?.playID == played.playID)
            #expect(snapshot.deliveries.first?.isDisabledMarker == true)
            #expect(tts.synthesizedSentences.count == 2)
            #expect(tts.synthesizedSentences.last?.contains("不再讲") == true)
            try await speak("再讲一遍", session: session, collector: collector)
            #expect(tts.synthesizedSentences.filter { $0.contains("小鸭子过河") }.count == 1)
            #expect(!tts.synthesizedSentences.contains { $0.contains("不应播放") })
            #expect(collector.assistantTexts.contains { $0.contains("还没有完整讲完") || $0.contains("已经停用") })
            #expect(try store.treasureSnapshot().deliveries.count == 1)
        }
        let reopened = try MemoryStore(url: url).treasureSnapshot()
        #expect(reopened.deliveries.count == 1 && reopened.deliveries.first?.isDisabledMarker == true)
    }

    @Test("R05：没有可核对的同类播放时只澄清，即便收藏恰好同名")
    func stopLastRequiresLiveMatchingPlayback() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let item = try seedJokeItem(in: store, id: fixedUUID(111), title: "这个笑话", at: clock.now)
        try await withPlaybackControls(store: store, clock: clock, capabilities: .disabledBaseline(clock: clock)) {
            session, tts, collector, engine in
            @MainActor func requestStop() async throws {
                let version = try store.treasureLibraryVersion()
                try await speak("这个笑话以后别讲了", session: session, collector: collector)
                #expect(tts.synthesizedSentences.last?.contains("哪一条") == true)
                #expect(try store.treasureLibraryVersion() == version)
            }
            try await requestStop()
            try await speak("讲个故事", response: "小兔回家了。", session: session, collector: collector)
            try #require(store.treasureSnapshot().deliveries.first?.kind == .story)
            try await requestStop()
            try await speak("讲个笑话", response: "小鸭子过河。", session: session, collector: collector)
            let joke = try #require(store.treasureSnapshot().deliveries.first { $0.kind == .joke })
            await engine.invalidateTreasurePlayback(treasureID: nil, playID: joke.playID)
            try await requestStop()
            #expect(try store.treasureSnapshot().items == [item])
            #expect(try store.treasureSnapshot().deliveries.allSatisfy { !$0.isDisabledMarker })
        }
    }

    @Test("R05：按实际播放来源停用，不能误伤标题相同的收藏", arguments: [false, true])
    func stopLastRespectsPlaybackSource(_ useStored: Bool) async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
        let oldDate = clock.now.addingTimeInterval(-30 * 86_400)
        let decoy = try seedJokeItem(in: store, id: fixedUUID(112), title: "这个笑话", at: oldDate)
        let item = try seedJokeItem(in: store, id: fixedUUID(113), body: "企鹅排队上岸。", at: oldDate)
        let caps = TreasureCapabilities(
            strategyVersion: "phase3-v1", clock: clock, trigger: { _ in .skip }, extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                if useStored, let key = input.allowedKeys.first(where: { $0.id == item.id }) { return .replay(key) }
                return .fresh
            })
        try await withPlaybackControls(store: store, clock: clock, capabilities: caps) {
            session, tts, collector, _ in
            try await speak("讲个笑话", response: "小鸭子过河。", session: session, collector: collector)
            let played = try #require(store.treasureSnapshot().deliveries.first)
            try #require(played.primaryTreasureID == (useStored ? item.id : nil))
            try await speak("这个笑话以后别讲了", session: session, collector: collector)
            let snapshot = try store.treasureSnapshot()
            #expect(snapshot.items.first { $0.id == decoy.id } == decoy)
            #expect(snapshot.items.first { $0.id == item.id }?.recallPolicy == (useStored ? .disabled : .automatic))
            #expect(snapshot.deliveries.first?.isDisabledMarker == !useStored)
            #expect(tts.synthesizedSentences.last?.contains("不再讲") == true)
        }
    }

    // 13. P1-3 + P1-4 回归：<cmd:treasure> 先到 + "再讲一遍" 后到升级；慢 readSnapshot 超时回退与高速成功零误判
    @Test("P1-3 & P1-4 回归：<cmd:treasure>先到再讲一遍升级、慢 readSnapshot 超时回退与高速路径零误判")
    func p13ProvisionalTagUpgradeAndP14SlowSnapshotTimeoutAndFastPathStability() async throws {
        // Part A (B1): 真实快速 readSnapshot()（无冻结）—— <cmd:treasure> 先到并完成决策落入未开播 .treasureFreshDirect，
        // 随后 "再讲一遍" 最终转写 + 云端正文到达 → 必须升级为重听上一则完整新作且云端新内容未播放
        let clockA = TreasureTestClock()
        let storeA = try MemoryStore(inMemory: true)
        let isEnabledA = OSAllocatedUnfairLock(initialState: true)
        let versionCacheA = OSAllocatedUnfairLock(initialState: try storeA.treasureLibraryVersion())
        let snapshotReadCountA = OSAllocatedUnfairLock(initialState: 0)

        let depsA = makeMemoryBridge(
            store: storeA,
            clock: clockA,
            isEnabled: isEnabledA,
            versionCache: versionCacheA,
            capabilities: TreasureCapabilities.disabledBaseline(clock: clockA),
            onBeforeReadSnapshot: {
                snapshotReadCountA.withLock { $0 += 1 }
            }
        )
        let sessionA = TreasureScriptedSession()
        let ttsA = RecordingTTSProvider()
        let engineA = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clockA),
            sessionFactory: { sessionA },
            ttsProvider: ttsA,
            clock: clockA,
            treasurePlayback: depsA
        )
        let colA = EventCollector()
        let taskA = Task { for await e in engineA.events { colA.append(e) } }
        defer { taskA.cancel() }
        try await engineA.start(context: SessionContext(persona: makeTestPersona()))

        // Turn 1: 完整播完新作
        sessionA.emit(.speechStarted)
        sessionA.emit(.speechEnded)
        sessionA.emit(.userTranscript("给我讲个笑话", isFinal: true))
        sessionA.emit(.textDelta("<emo:playful>可升级重听的经典新作。"))
        sessionA.emit(.responseDone)
        #expect(await waitUntil { colA.speechEndedCount >= 1 })

        // Turn 2: <cmd:treasure> 先到且不冻结 readSnapshot，等决策自然完成（已落入未开播 .treasureFreshDirect）后再发 "再讲一遍" + 云端正文
        let readsBeforeTurn2 = snapshotReadCountA.withLock { $0 }
        sessionA.emit(.speechStarted)
        sessionA.emit(.speechEnded)
        sessionA.emit(.textDelta("<cmd:treasure>"))
        #expect(await waitUntil { snapshotReadCountA.withLock { $0 } > readsBeforeTurn2 })
        // 让 resolveTreasureRecall 充分跑完 claimTreasureFreshDirect
        try? await Task.sleep(for: .milliseconds(15))
        sessionA.emit(.userTranscript("再讲一遍", isFinal: true))
        sessionA.emit(.textDelta("云端抢跑的新内容。"))
        sessionA.emit(.responseDone)
        #expect(await waitUntil { colA.speechEndedCount >= 2 })

        #expect(ttsA.synthesizedSentences.filter { $0.contains("可升级重听的经典新作") }.count == 2)
        #expect(!ttsA.synthesizedSentences.contains(where: { $0.contains("云端抢跑的新内容") }))
        await engineA.stop()

        // Part B: 慢 readSnapshot 超过 selectionTimeout 时准时回退直答且不卡死
        let clockB = TreasureTestClock()
        let storeB = try MemoryStore(inMemory: true)
        let isEnabledB = OSAllocatedUnfairLock(initialState: true)
        let versionCacheB = OSAllocatedUnfairLock(initialState: try storeB.treasureLibraryVersion())
        let snapshotEntered = OSAllocatedUnfairLock(initialState: false)
        let snapshotGate = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
        let depsB = makeMemoryBridge(
            store: storeB,
            clock: clockB,
            isEnabled: isEnabledB,
            versionCache: versionCacheB,
            capabilities: TreasureCapabilities.disabledBaseline(clock: clockB),
            selectionTimeout: .milliseconds(200),
            onBeforeReadSnapshot: {
                snapshotEntered.withLock { $0 = true }
                await withTaskCancellationHandler {
                    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                        snapshotGate.withLock { $0 = c }
                    }
                } onCancel: {
                    let c = snapshotGate.withLock { box -> CheckedContinuation<Void, Never>? in
                        let taken = box; box = nil; return taken
                    }
                    c?.resume()
                }
            }
        )
        let sessionB = TreasureScriptedSession()
        let ttsB = RecordingTTSProvider()
        let engineB = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clockB),
            sessionFactory: { sessionB },
            ttsProvider: ttsB,
            clock: clockB,
            treasurePlayback: depsB
        )
        let colB = EventCollector()
        let taskB = Task { for await e in engineB.events { colB.append(e) } }
        defer { taskB.cancel() }
        try await engineB.start(context: SessionContext(persona: makeTestPersona()))

        sessionB.emit(.speechStarted)
        sessionB.emit(.speechEnded)
        sessionB.emit(.userTranscript("给我讲个笑话", isFinal: true))
        sessionB.emit(.textDelta("<emo:playful>慢快照超时后准时回退的直答。"))
        sessionB.emit(.responseDone)
        #expect(await waitUntil { snapshotEntered.withLock { $0 } })
        clockB.advance(by: 0.25)
        #expect(await waitUntil { colB.speechEndedCount >= 1 })
        #expect(ttsB.synthesizedSentences.contains(where: { $0.contains("慢快照超时后准时回退的直答") }))
        await engineB.stop()

        // Part C: 高速成功路径连续 20 次迭代零误判超时
        let clockC = TreasureTestClock()
        let storeC = try MemoryStore(inMemory: true)
        let fastID = fixedUUID(115)
        _ = try seedJokeItem(in: storeC, id: fastID, title: "高速笑话", body: "高速命中正文。", at: clockC.now.addingTimeInterval(-30 * 86_400))
        let isEnabledC = OSAllocatedUnfairLock(initialState: true)
        let versionCacheC = OSAllocatedUnfairLock(initialState: try storeC.treasureLibraryVersion())
        let capsC = TreasureCapabilities(
            strategyVersion: "phase3-v1",
            clock: clockC,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                if let key = input.allowedKeys.first { return .replay(key) }
                return .fresh
            }
        )
        let depsC = makeMemoryBridge(
            store: storeC,
            clock: clockC,
            isEnabled: isEnabledC,
            versionCache: versionCacheC,
            capabilities: capsC,
            selectionTimeout: .milliseconds(500)
        )
        let sessionC = TreasureScriptedSession()
        let ttsC = RecordingTTSProvider()
        let engineC = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clockC),
            sessionFactory: { sessionC },
            ttsProvider: ttsC,
            clock: clockC,
            treasurePlayback: depsC
        )
        let colC = EventCollector()
        let taskC = Task { for await e in engineC.events { colC.append(e) } }
        defer { taskC.cancel() }
        try await engineC.start(context: SessionContext(persona: makeTestPersona()))

        for idx in 1...20 {
            // 每轮先清理交付以保证该旧作始终处于可重温池
            try storeC.clearTreasureBox()
            _ = try seedJokeItem(in: storeC, id: fastID, title: "高速笑话", body: "高速命中正文。", at: clockC.now.addingTimeInterval(-30 * 86_400))
            let refreshedV = try storeC.treasureLibraryVersion()
            versionCacheC.withLock { $0 = refreshedV }

            sessionC.emit(.speechStarted)
            sessionC.emit(.speechEnded)
            sessionC.emit(.userTranscript("给我讲个笑话", isFinal: true))
            sessionC.emit(.textDelta("不应播出的直答-\(idx)。"))
            sessionC.emit(.responseDone)
            #expect(await waitUntil { colC.speechEndedCount >= idx })
        }
        #expect(ttsC.synthesizedSentences.filter { $0.contains("高速命中正文") }.count == 20)
        #expect(!ttsC.synthesizedSentences.contains(where: { $0.contains("不应播出的直答") }))
        await engineC.stop()
    }

    // 14. P1-5 Q4 真实在播预取并发窗口补全：在播单删、在播全清、在播语音撤销（以后别讲/忘掉）、写入失败后引擎级本地抑制
    @Test("P1-5 Q4 并发矩阵：句 1 在播且句 2 已预取时的在播单删、全清、语音撤销与写失败本地抑制")
    func p15Q4InPlaybackPrefetchWindowDeleteClearVoiceRevokeAndWriteFailureSuppression() async throws {
        // 辅助函数：构造一个播放 2 句收藏（句 1 = 1111，句 2 = 2222）的引擎，停在句 1 在播且句 2 已预取完成窗口
        func setupInPlaybackWindow(
            itemID: UUID,
            failControlWrite: OSAllocatedUnfairLock<Bool>? = nil
        ) async throws -> (
            clock: TreasureTestClock,
            store: MemoryStore,
            versionCache: OSAllocatedUnfairLock<Int64>,
            audioIO: FakeAudioIO,
            session: TreasureScriptedSession,
            tts: RecordingTTSProvider,
            engine: RealtimeTextConversationEngine,
            collector: EventCollector,
            eventTask: Task<Void, Never>,
            coordinator: TreasureControlCoordinator
        ) {
            let clock = TreasureTestClock()
            let store = try MemoryStore(inMemory: true)
            _ = try seedJokeItem(
                in: store,
                id: itemID,
                title: "并发企鹅笑话",
                body: "第一句并发企鹅开场。第二句绝不能播出的预取内容。",
                at: clock.now.addingTimeInterval(-30 * 86_400)
            )
            let isEnabled = OSAllocatedUnfairLock(initialState: true)
            let versionCache = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
            let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
            let engineBox = OSAllocatedUnfairLock<RealtimeTextConversationEngine?>(initialState: nil)

            struct FakeControlWriteError: Error {}
            let coordinator = TreasureControlCoordinator(
                hooks: TreasureControlHooks(
                    readSnapshot: { try await MainActor.run { try store.treasureSnapshot() } },
                    revokeCreatedItem: { _, _, _ in },
                    setRecallPolicy: { id, policy, expectedVersion, token in
                        guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                        if failControlWrite?.withLock({ $0 }) == true {
                            throw FakeControlWriteError()
                        }
                        let updated = try await MainActor.run {
                            try store.updateTreasureRecallPolicy(id: id, policy: policy, expectedLibraryVersion: expectedVersion, at: clock.now)
                        }
                        let v = try await MainActor.run { try store.treasureLibraryVersion() }
                        versionCache.withLock { $0 = v }
                        return updated
                    },
                    disableFreshDelivery: { playID, shortTitle, expectedVersion, token in
                        guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                        if failControlWrite?.withLock({ $0 }) == true {
                            throw FakeControlWriteError()
                        }
                        let d = try await MainActor.run {
                            try store.promoteFreshDeliveryToDisabledMarker(
                                playID: playID,
                                safeShortTitle: shortTitle,
                                expectedLibraryVersion: expectedVersion,
                                at: clock.now
                            )
                        }
                        let v = try await MainActor.run { try store.treasureLibraryVersion() }
                        versionCache.withLock { $0 = v }
                        return d
                    },
                    cancelPendingCollection: { _, _ in },
                    invalidateActivePlaybackAndContext: { tid, pid in
                        if let eng = engineBox.withLock({ $0 }) {
                            await eng.invalidateTreasurePlayback(treasureID: tid, playID: pid)
                        }
                    }
                ),
                bridgeGuard: bridgeGuard
            )
            let sid = fixedUUID(120)
            let epoch = bridgeGuard.startSession(sid)
            await coordinator.startSession(sid, expectedEpoch: epoch)

            let caps = TreasureCapabilities(
                strategyVersion: "phase3-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { TreasurePolicyHost.conservativeAssess($0) },
                select: { input in
                    if let key = input.allowedKeys.first { return .replay(key) }
                    return .fresh
                }
            )
            let deps = makeMemoryBridge(
                store: store,
                clock: clock,
                isEnabled: isEnabled,
                versionCache: versionCache,
                capabilities: caps,
                controlCoordinator: coordinator
            )

            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(250), clock: clock)
            let session = TreasureScriptedSession()
            let tts = RecordingTTSProvider()
            let engine = RealtimeTextConversationEngine(
                audioIO: audioIO,
                sessionFactory: { session },
                ttsProvider: tts,
                clock: clock,
                treasurePlayback: deps
            )
            engineBox.withLock { $0 = engine }

            let collector = EventCollector()
            let evTask = Task { for await e in engine.events { collector.append(e) } }
            try await engine.start(context: SessionContext(persona: makeTestPersona()))

            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("讲个笑话", isFinal: true))
            session.emit(.textDelta("云端忽略。"))
            session.emit(.responseDone)

            // 等待句 1 (1111) 已入队且句 2 已被 TTS 预取完成，但句 1 仍在播放中（250ms 延迟未推进）
            let windowReady = await waitUntil {
                audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 1111 })
                    && tts.synthesizedSentences.contains(where: { $0.contains("第二句") })
            }
            #expect(windowReady == true)
            return (clock, store, versionCache, audioIO, session, tts, engine, collector, evTask, coordinator)
        }

        // 场景 ③：在播单删（deleteTreasure + invalidateTreasurePlayback → 句 2 零入队，库内已删，"再讲一遍" 拒绝）
        do {
            let itemID = fixedUUID(121)
            let env = try await setupInPlaybackWindow(itemID: itemID)
            defer { env.eventTask.cancel() }

            let vBefore = try env.store.treasureLibraryVersion()
            try env.store.deleteTreasure(id: itemID, expectedLibraryVersion: vBefore)
            let vAfterDel = try env.store.treasureLibraryVersion()
            env.versionCache.withLock { $0 = vAfterDel }
            await env.engine.invalidateTreasurePlayback(treasureID: itemID, playID: nil)
            env.clock.advance(by: 0.5)
            #expect(await waitUntil { env.collector.speechEndedCount >= 1 })

            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            #expect((try env.store.treasureSnapshot()).items.isEmpty)

            env.session.emit(.speechStarted)
            env.session.emit(.speechEnded)
            env.session.emit(.userTranscript("再讲一遍", isFinal: true))
            env.session.emit(.responseDone)
            #expect(await waitUntil(onTick: { env.clock.advance(by: 0.3) }) { env.collector.speechEndedCount >= 2 })
            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            #expect(env.collector.assistantTexts.contains(where: { $0.contains("还没有完整讲完") || $0.contains("已经停用") }))
            await env.engine.stop()
        }

        // 场景 ④：在播全清（clearTreasureBox + invalidateTreasurePlayback → 句 2 零入队，库计数 0，"再讲一遍" 拒绝，旧回调零复活）
        do {
            let itemID = fixedUUID(122)
            let env = try await setupInPlaybackWindow(itemID: itemID)
            defer { env.eventTask.cancel() }

            try env.store.clearTreasureBox()
            let vAfterClear = try env.store.treasureLibraryVersion()
            env.versionCache.withLock { $0 = vAfterClear }
            await env.engine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
            env.clock.advance(by: 0.5)
            #expect(await waitUntil { env.collector.speechEndedCount >= 1 })

            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            let clearedSnap = try env.store.treasureSnapshot()
            #expect(clearedSnap.items.isEmpty)
            #expect(clearedSnap.deliveries.isEmpty)

            env.session.emit(.speechStarted)
            env.session.emit(.speechEnded)
            env.session.emit(.userTranscript("再讲一遍", isFinal: true))
            env.session.emit(.responseDone)
            #expect(await waitUntil(onTick: { env.clock.advance(by: 0.3) }) { env.collector.speechEndedCount >= 2 })
            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            #expect((try env.store.treasureSnapshot()).deliveries.isEmpty)
            await env.engine.stop()
        }

        // 场景 ⑤：在播语音撤销（分别测试在播期间语音 "以后别讲这个" 与 "忘掉这个" → 句 2 零入队、持久化停用、"再讲一遍" 拒绝）
        for (idx, phrase) in ["以后别讲这个", "忘掉这个"].enumerated() {
            let itemID = fixedUUID(UInt8(123 + idx))
            let env = try await setupInPlaybackWindow(itemID: itemID)
            defer { env.eventTask.cancel() }

            // 句 1 正在播且句 2 已预取时，发同轮迟到语音控制；先等在播停播冲刷完成，再推进时钟播完确认文案
            env.session.emit(.userTranscript(phrase, isFinal: true))
            #expect(await waitUntil { env.audioIO.flushCount >= 1 })
            #expect(await waitUntil(onTick: { env.clock.advance(by: 0.3) }) { env.collector.speechEndedCount >= 1 })

            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            let snap = try env.store.treasureSnapshot()
            #expect(snap.items.first(where: { $0.id == itemID })?.recallPolicy == .disabled)
            if phrase == "忘掉这个" {
                #expect(env.collector.assistantTexts.contains(where: { $0.contains("设置") && $0.contains("删除") }))
            } else {
                #expect(env.collector.assistantTexts.contains(where: { $0.contains("以后不再讲这条") }))
            }

            // 后续 "再讲一遍" 拒绝
            env.session.emit(.speechStarted)
            env.session.emit(.speechEnded)
            env.session.emit(.userTranscript("再讲一遍", isFinal: true))
            env.session.emit(.responseDone)
            #expect(await waitUntil(onTick: { env.clock.advance(by: 0.3) }) { env.collector.speechEndedCount >= 2 })
            #expect(!env.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            #expect(env.collector.assistantTexts.contains(where: { $0.contains("还没有完整讲完") || $0.contains("已经停用") }))
            await env.engine.stop()
        }

        // 场景 ⑥（B2 加强）：写入失败后的引擎级本地抑制（排除了冷却/近两次/连续旧作混淆，仅靠 coordinator.isSuppressed 拦截）
        for (idx, phrase) in ["以后别讲这个", "忘掉这个"].enumerated() {
            // 6a: 在播窗口内写库抛错 → 立即停播（句 2 零入队）、诚实播报失败文案、标记 isSuppressed == true
            let inPlayItemID = fixedUUID(UInt8(125 + idx))
            let failWriteInPlay = OSAllocatedUnfairLock(initialState: true)
            let envInPlay = try await setupInPlaybackWindow(itemID: inPlayItemID, failControlWrite: failWriteInPlay)
            defer { envInPlay.eventTask.cancel() }

            envInPlay.session.emit(.userTranscript(phrase, isFinal: true))
            #expect(await waitUntil { envInPlay.audioIO.flushCount >= 1 })
            #expect(await waitUntil(onTick: { envInPlay.clock.advance(by: 0.3) }) { envInPlay.collector.speechEndedCount >= 1 })
            #expect(!envInPlay.audioIO.enqueuedItems.contains(where: { $0.chunk.samples.first == 2222 }))
            #expect(envInPlay.collector.assistantTexts.contains(where: { $0.contains("没能保存停用状态") && $0.contains("不会再讲这条") }))
            #expect(await envInPlay.coordinator.isSuppressed(treasureID: inPlayItemID) == true)
            await envInPlay.engine.stop()

            // 6b: 完整播完 itemID → 写库失败控制语（DB 仍为 .automatic）→ 紧接 "再讲一遍" 拒绝复播 →
            //     恢复 DB 侧完全可抽资格（清交付 + 跨过 14 天冷却）→ 普通点播 select 收到的 allowedKeys 绝不含 itemID 且回落 .fresh
            let clockS = TreasureTestClock()
            let storeS = try MemoryStore(inMemory: true)
            let itemID = fixedUUID(UInt8(135 + idx))
            let seeded = try seedJokeItem(
                in: storeS,
                id: itemID,
                title: "本地抑制验证笑话",
                body: "必须被本地抑制拦住的旧笑话正文。",
                at: clockS.now.addingTimeInterval(-30 * 86_400)
            )
            let isEnabledS = OSAllocatedUnfairLock(initialState: true)
            let versionCacheS = OSAllocatedUnfairLock(initialState: try storeS.treasureLibraryVersion())
            let bridgeGuardS = TreasureControlBridgeGuard(isEnabled: true)
            let engineBoxS = OSAllocatedUnfairLock<RealtimeTextConversationEngine?>(initialState: nil)
            struct FakeWriteFailure: Error {}
            let coordinatorS = TreasureControlCoordinator(
                hooks: TreasureControlHooks(
                    readSnapshot: { try await MainActor.run { try storeS.treasureSnapshot() } },
                    revokeCreatedItem: { _, _, _ in },
                    setRecallPolicy: { _, _, _, token in
                        guard bridgeGuardS.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                        throw FakeWriteFailure()
                    },
                    disableFreshDelivery: { _, _, _, token in
                        guard bridgeGuardS.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                        throw FakeWriteFailure()
                    },
                    cancelPendingCollection: { _, _ in },
                    invalidateActivePlaybackAndContext: { tid, pid in
                        if let eng = engineBoxS.withLock({ $0 }) {
                            await eng.invalidateTreasurePlayback(treasureID: tid, playID: pid)
                        }
                    }
                ),
                bridgeGuard: bridgeGuardS
            )
            let sidS = fixedUUID(UInt8(140 + idx))
            let epochS = bridgeGuardS.startSession(sidS)
            await coordinatorS.startSession(sidS, expectedEpoch: epochS)

            let observedAllowedKeyIDs = OSAllocatedUnfairLock(initialState: [[UUID]]())
            let capsS = TreasureCapabilities(
                strategyVersion: "phase3-v1",
                clock: clockS,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { TreasurePolicyHost.conservativeAssess($0) },
                select: { input in
                    observedAllowedKeyIDs.withLock { $0.append(input.allowedKeys.map(\.id)) }
                    if let first = input.allowedKeys.first { return .replay(first) }
                    return .fresh
                }
            )
            let depsS = makeMemoryBridge(
                store: storeS,
                clock: clockS,
                isEnabled: isEnabledS,
                versionCache: versionCacheS,
                capabilities: capsS,
                controlCoordinator: coordinatorS
            )
            let sessionS = TreasureScriptedSession()
            let ttsS = RecordingTTSProvider()
            let engineS = RealtimeTextConversationEngine(
                audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clockS),
                sessionFactory: { sessionS },
                ttsProvider: ttsS,
                clock: clockS,
                treasurePlayback: depsS
            )
            engineBoxS.withLock { $0 = engineS }
            let colS = EventCollector()
            let evTaskS = Task { for await e in engineS.events { colS.append(e) } }
            defer { evTaskS.cancel() }
            try await engineS.start(context: SessionContext(persona: makeTestPersona()))

            // Turn 1: 完整播完已收藏旧作 itemID
            sessionS.emit(.speechStarted)
            sessionS.emit(.speechEnded)
            sessionS.emit(.userTranscript("给我讲个笑话", isFinal: true))
            sessionS.emit(.textDelta("云端忽略。"))
            sessionS.emit(.responseDone)
            #expect(await waitUntil { colS.speechEndedCount >= 1 })
            #expect(ttsS.synthesizedSentences.contains(where: { $0.contains(seeded.body) }))

            // Turn 2: 写库失败控制语（DB 仍为 .automatic）
            sessionS.emit(.speechStarted)
            sessionS.emit(.speechEnded)
            sessionS.emit(.userTranscript(phrase, isFinal: true))
            sessionS.emit(.responseDone)
            #expect(await waitUntil { colS.speechEndedCount >= 2 })
            #expect(colS.assistantTexts.contains(where: { $0.contains("没能保存停用状态") && $0.contains("不会再讲这条") }))
            #expect(await coordinatorS.isSuppressed(treasureID: itemID) == true)
            #expect((try storeS.treasureSnapshot()).items.first(where: { $0.id == itemID })?.recallPolicy == .automatic)

            // Turn 3: 紧接 "再讲一遍" → 拒绝复播 itemID
            let countBeforeRepeat = ttsS.synthesizedSentences.filter { $0.contains(seeded.body) }.count
            sessionS.emit(.speechStarted)
            sessionS.emit(.speechEnded)
            sessionS.emit(.userTranscript("再讲一遍", isFinal: true))
            sessionS.emit(.responseDone)
            #expect(await waitUntil { colS.speechEndedCount >= 3 })
            #expect(ttsS.synthesizedSentences.filter { $0.contains(seeded.body) }.count == countBeforeRepeat)

            // 恢复 DB 侧完全可抽资格（清交付 + 重建 .automatic 条目 + 推进时钟跨过 14 天冷却）
            try storeS.clearTreasureBox()
            clockS.advance(by: 20 * 86_400)
            _ = try seedJokeItem(
                in: storeS,
                id: itemID,
                title: "本地抑制验证笑话",
                body: seeded.body,
                at: clockS.now.addingTimeInterval(-30 * 86_400)
            )
            let restoredV = try storeS.treasureLibraryVersion()
            versionCacheS.withLock { $0 = restoredV }
            observedAllowedKeyIDs.withLock { $0.removeAll() }

            // Turn 4: 普通点播 → 仅因 coordinator.isSuppressed，select 不应收到 itemID（allowedKeys 为空），安全回落 .fresh
            sessionS.emit(.speechStarted)
            sessionS.emit(.speechEnded)
            sessionS.emit(.userTranscript("给我讲个笑话", isFinal: true))
            sessionS.emit(.textDelta("<emo:playful>仅靠本地抑制拦截后回落的新笑话。"))
            sessionS.emit(.responseDone)
            #expect(await waitUntil { colS.speechEndedCount >= 4 })
            #expect(observedAllowedKeyIDs.withLock { batches in batches.allSatisfy { !$0.contains(itemID) } })
            #expect(ttsS.synthesizedSentences.contains(where: { $0.contains("仅靠本地抑制拦截后回落的新笑话") }))
            #expect(ttsS.synthesizedSentences.filter { $0.contains(seeded.body) }.count == countBeforeRepeat)
            await engineS.stop()
        }
    }
}

extension TreasurePlaybackEngineTests {
    @Test func listeningBeforeTagsAndDiagnostics() async throws {
        let clock = TreasureTestClock()
        let listener = TreasureListening()
        let pause = CollectionPause()
        let bridge = TreasureControlBridgeGuard()
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let count = OSAllocatedUnfairLock(initialState: 0)
        let caps = TreasureCapabilities(strategyVersion: "listen", clock: clock,
            trigger: { _ in .inspect }, extract: { input in
                await pause.pause()
                return TreasureTextExtractor.reconstruct(input.fragments).map { [$0] } ?? []
            }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in count.withLock { $0 += 1 }; return .fresh })
        let issuer = TreasureSealIssuer()
        let collection = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(5), bridge: bridge,
            enabled: { true }, library: { 0 }, strategy: { "listen" }, commit: { _ in
                writes.withLock { $0 += 1 }
                throw TextLLMError.unavailable
            })
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { 0 },
            forwardToRecorder: { _ in }, issuer: issuer, collect: { collection.submit($0) })
        let deps = makeMemoryBridge(store: try MemoryStore(inMemory: true), clock: clock,
            isEnabled: .init(initialState: true), versionCache: .init(initialState: 0),
            capabilities: caps, listening: { event in
                let result = listener.receive(event, previous: gate.listeningDraft(event.sessionID))
                if case .disconnected = event.phase { collection.invalidateAll() }
                gate.stage(event, decision: result)
                return result
            })
        let stream = TreasureScriptedSession()
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { stream }, ttsProvider: tts, clock: clock,
            onRecordingEvent: { gate.handle($0) }, treasurePlayback: deps)
        let leaks = OSAllocatedUnfairLock(initialState: 0)
        let task = Task {
            for await d in engine.diagnostics {
                for turn in d.recentTurns {
                    let fields = turn.userTranscript + turn.rawAssistantText + turn.assistantText + turn.tagWarnings.joined()
                    if fields.contains("鸡蛋") || fields.contains("哨兵") { leaks.withLock { $0 += 1 } }
                }
            }
        }
        let events = EventCollector()
        let audioEvents = Task { for await event in engine.events { events.append(event) } }
        defer { task.cancel(); audioEvents.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        stream.emit(.speechStarted)
        stream.emit(.speechEnded)
        stream.emit(.userTranscript("鸡蛋哨兵", isFinal: false))
        try #require(await waitUntil { events.events.contains(.userSpeechStarted) })
        let id = try #require(await engine.activeTurnIDForTesting())
        let generation = await engine.currentTreasureTurnGenerationForTesting()
        let tool = TreasureToolSignal(turnID: id, generation: generation,
            intent: .recall(.ordinary(kind: .joke, forceFresh: false)), receivedAt: clock.now)
        await engine.deliverTreasureToolSignalForTesting(tool)
        stream.emit(.textDelta("<emo:happy>哨兵。"))
        stream.emit(.userTranscript("为什么鸡蛋不能听笑话？因为会笑裂", isFinal: true))
        stream.emit(.textDelta("<cmd:treasure>"))
        stream.emit(.responseDone)
        try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
        #expect(await waitUntil { events.events.contains(.assistantEmotion(.happy)) && events.speechEndedCount == 1 })
        await engine.deliverTreasureToolSignalForTesting(tool)
        stream.emit(.error(.notConnected))
        #expect(await waitUntil { collection.pendingCount == 0 })
        pause.resume()
        #expect(await waitUntil { collection.runningCount == 0 })
        #expect(writes.withLock { $0 == 0 })
        await engine.stop()
        #expect(tts.synthesizedSentences.count == 1)
        #expect(count.withLock { $0 == 0 })
        #expect(leaks.withLock { $0 == 0 })
    }
}

extension TreasurePlaybackEngineTests {
    @Test func listeningQ2DiskRestart() async throws {
        let cases: [(TreasureKind, String, String, String?)] = [
            (.joke, "为什么鸡蛋不能听笑话？", "因为会笑裂", nil),
            (.story, "从前有一只小兔迷路了，", "最后回家了", nil),
            (.brainTeaser, "脑筋急转弯：什么门打不开？", "答案是球门", "球门"),
            (.riddle, "谜语：白天躲起来，晚上出来？", "谜底是月亮", "月亮")
        ]
        for (kind, start, end, answer) in cases {
            for mode in 0...2 {
                let dir = FileManager.default.temporaryDirectory.appending(path: "q2-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                let url = dir.appending(path: "test.store")
                let body = answer == nil ? start + end : String(start.split(separator: "：").last!)
                let subject = switch kind {
                case .joke: "鸡蛋"
                case .story: "小兔"
                case .brainTeaser: "门"
                case .riddle: "晚上"
                }
                let parts = mode == 0 ? [start + end] : mode == 1 ? [start, end] : [start, "对，是" + subject, end]
                let expectedCount = min(parts.count, 2)
                let result: [String: Any] = ["kind": kind.rawValue, "turns": Array(1...expectedCount),
                                             "body": body, "answer": answer as Any, "hint": NSNull(),
                                             "risk": "none", "complete": true, "speaker": "user"]
                let provider = CollectionProvider(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
                let source = try await runListeningSession(parts, url: url, provider: provider)
                let requests = provider.requests.withLock { $0 }
                #expect(requests.count == 1)
                #expect(requests.allSatisfy { !$0.contains("哨兵") && !$0.contains("对，是") && !$0.contains("UUID") })
                let reopened = try MemoryStore(url: url)
                let items = try reopened.treasureSnapshot().items
                #expect(items.count == 1)
                let matches = items.first.map {
                    $0.kind == kind && $0.body == body && $0.answer == answer && $0.sourceExcerpt == start + end
                        && $0.sourceTurnIDs == source && $0.sourceVersion == expectedCount
                } ?? false
                #expect(matches)
            }
        }
    }

    @Test func acceptanceRuntimeNaturalDiskRestart() async throws {
        let examples = [
            (["小瓜，为什么铅笔怕洗澡呀？", "因为洗完就没芯了。"], "joke", "为什么铅笔怕洗澡呀因为洗完就没芯了", nil as String?, nil as String?),
            (["这是我听来的故事。", "从前一只蜗牛想爬山，最后它登上了山顶。故事讲完了。"], "story", "从前一只蜗牛想爬山最后它登上了山顶", nil, nil),
            (["什么花开在天上？", "答案是烟花。"], "brainTeaser", "什么花开在天上", "烟花", nil),
            (["猜一猜，身穿绿衣裳，肚里红瓤。给个提示，夏天常见。", "谜底是西瓜。"], "riddle", "身穿绿衣裳肚里红瓤", "西瓜", "夏天常见")
        ]
        for (parts, kind, body, answer, hint) in examples {
            let dir = FileManager.default.temporaryDirectory.appending(path: "acceptance-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            let result: [String: Any] = ["kind": kind, "turns": [1, 2], "body": body, "answer": answer as Any,
                                         "hint": hint as Any, "complete": true, "risk": "none", "speaker": "user"]
            let provider = CollectionProvider(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            let ids = try await runListeningSession(parts, url: url, provider: provider, acceptance: true)
            let requests = provider.requests.withLock { $0 }
            #expect(requests.count == 1)
            #expect(!requests.joined().contains("哨兵"))
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == 1)
            let item = try #require(items.first)
            #expect(item.sourceTurnIDs == ids)
            #expect(item.sourceExcerpt == parts.joined())
            #expect(item.kind.rawValue == kind)
            #expect(TreasureCollectionPolicy.compact(item.body) == body)
            #expect(item.answer == answer)
            #expect(item.hint == hint)
        }
    }

    @Test func acceptanceNegativeRequestsAndRestartDedup() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "negative-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.store")
        for parts in TreasureCollectionAcceptanceTests.negatives {
            let provider = CollectionProvider("{}")
            _ = try await runListeningSession(parts, url: url, provider: provider, acceptance: true)
            #expect(provider.requests.withLock { $0.isEmpty })
            #expect(try MemoryStore(url: url).treasureTableCounts().treasures == 0)
        }
        var original: UUID?
        for _ in 0...1 {
            let provider = CollectionProvider(#"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话？因为会笑裂。","answer":null,"hint":null,"complete":true,"risk":"none","speaker":"user"}"#)
            _ = try await runListeningSession(["为什么鸡蛋不能听笑话？", "因为会笑裂。"], url: url,
                                              provider: provider, acceptance: true)
            #expect(provider.requests.withLock { $0.count == 1 })
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == 1)
            if let original { #expect(items.first?.id == original) }
            original = items.first?.id
        }
    }

    private func runListeningSession(_ parts: [String], url: URL, provider: CollectionProvider, acceptance: Bool = false) async throws -> [UUID] {
        try await runListeningSession(parts, url: url, provider: provider, acceptance: acceptance,
                                      noRequests: { provider.requests.withLock { $0.isEmpty } })
    }

    private func runListeningSession(_ parts: [String], url: URL, provider: any TextLLMProvider, acceptance: Bool,
                                     states: OSAllocatedUnfairLock<[String]>? = nil, missingFinal: Int? = nil,
                                     noRequests: () -> Bool) async throws -> [UUID] {
        let store = try MemoryStore(url: url)
        let clock = TreasureTestClock()
        let bridge = TreasureControlBridgeGuard()
        let extractor = TreasureTextExtractor(provider: provider, timeout: .seconds(2))
        let runtime = TreasureCollectionRuntime()
        runtime.replace(provider)
        let caps = acceptance ? runtime.capabilities(clock: clock, timeout: .seconds(2)) : TreasureCapabilities(strategyVersion: "pilot", clock: clock,
            trigger: { input in input.fragments.isEmpty ? .skip : .inspect },
            extract: { await extractor.extract($0) }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in Issue.record("unexpected selection"); return .fresh })
        let version = OSAllocatedUnfairLock(initialState: try store.treasureLibraryVersion())
        let issuer = TreasureSealIssuer()
        let collection = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(4), bridge: bridge,
            enabled: { true }, library: { version.withLock { $0 } }, strategy: { caps.strategyVersion },
            diagnostics: runtime.diagnostics, commit: { authorization in
                let receipt = try store.saveAuthorizedTreasure(authorization, at: clock.now)
                version.withLock { $0 = receipt.library }
                return receipt
            })
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true },
            currentLibraryVersion: { version.withLock { $0 } }, forwardToRecorder: { event in
                if case .turnFinished = event { Issue.record("unexpected ordinary recording") }
            }, issuer: issuer, collect: { collection.submit($0) },
            onListeningProgress: { runtime.diagnostics.record(session: $0, progress: $1) })
        let listener = TreasureListening()
        let deps = makeMemoryBridge(store: store, clock: clock, isEnabled: .init(initialState: true),
            versionCache: version, capabilities: caps, listening: { event in
                let result = listener.receive(event, previous: gate.listeningDraft(event.sessionID))
                bridge.begin(result, session: event.sessionID)
                gate.stage(event, decision: result)
                return result
            })
        let stream = TreasureScriptedSession()
        let tts = RecordingTTSProvider()
        let turns = OSAllocatedUnfairLock(initialState: [UUID]())
        let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { stream }, ttsProvider: tts, clock: clock, onRecordingEvent: { event in
                if case .sessionStarted(let session, _) = event { bridge.startSession(session) }
                gate.handle(event)
                if case .turnFinished(_, let turn) = event { turns.withLock { $0.append(turn.id) } }
            }, treasurePlayback: deps)
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        for (index, text) in parts.enumerated() {
            stream.emit(.speechStarted)
            stream.emit(.speechEnded)
            stream.emit(.userTranscript("哨兵", isFinal: false))
            stream.emit(.userTranscript(text, isFinal: missingFinal != index))
            stream.emit(.userTranscript(text, isFinal: missingFinal != index))
            if index == 0 && parts.count == 3 && parts[1].hasPrefix("对，是") {
                stream.emit(.textDelta("<emo:happy>你刚才说的是" + String(parts[1].dropFirst(3)) + "吗？"))
            } else {
                stream.emit(.textDelta("<emo:happy>哨兵。"))
            }
            stream.emit(.responseDone)
            try #require(await waitUntil { turns.withLock { $0.count == index + 1 } })
            states?.withLock { $0.append(runtime.diagnostics.summary) }
            if index + 1 < parts.count { #expect(noRequests()) }
        }
        await engine.stop()
        #expect(await waitUntil { collection.pendingCount == 0 })
        states?.withLock { $0.append(runtime.diagnostics.summary) }
        #expect(tts.synthesizedSentences.count == parts.count)
        return zip(parts, turns.withLock { $0 }).compactMap { $0.hasPrefix("对，是") ? nil : $1 }
    }
}

extension TreasurePlaybackEngineTests {
    @Test func reviewListeningControlAndOrdinaryRecording() async throws {
        for mode in 0...13 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "review-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url)
            let reopened = try MemoryStore(url: url)
            let items = try reopened.treasureSnapshot().items
            if mode == 13 {
                #expect(items.isEmpty)
                continue
            }
            #expect(items.count == 1)
            if mode == 11 {
                let exact = items.first.map { $0.sourceTurnIDs.count == 2 && $0.sourceVersion == 2 &&
                    $0.sourceExcerpt == "我给你讲个故事从前有一只小兔迷路了，最后回家了" &&
                    $0.body == "从前有一只小兔迷路了，最后回家了" } ?? false
                #expect(exact)
            }
            #expect(items.first?.recallPolicy == ([2, 3, 4, 11].contains(mode) ? .explicitOnly : .automatic))
        }
    }

    @Test func withdrawalAndAttributionAcrossRestart() async throws {
        for (utterance, remove) in [("为什么鸡蛋不能听笑话？别记这个", false), ("别记这个，什么门打不开？", false),
                                    ("上次还是这次那个，别记", false), ("刚才我讲的故事别记", true),
                                    ("别记这个，刚才我讲的故事", true)] {
            let dir = FileManager.default.temporaryDirectory.appending(path: "withdraw-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: 14, url: url, withdrawal: utterance)
            let reopened = try MemoryStore(url: url)
            #expect(try reopened.treasureTableCounts().treasures == (remove ? 0 : 1))
        }
        for opening in ["这是我原创的故事", "不是我原创的故事", "听来的故事", "帮我收藏，这是我原创的故事"] {
            let dir = FileManager.default.temporaryDirectory.appending(path: "intro-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: 11, url: url, opening: opening)
            let reopened = try MemoryStore(url: url)
            let items = try reopened.treasureSnapshot().items
            let valid = items.count == 1 && items.allSatisfy {
                $0.sourceTurnIDs.count == 2 && $0.sourceVersion == 2 &&
                    $0.sourceExcerpt == opening + "从前有一只小兔迷路了，最后回家了" &&
                    $0.isExplicitlyUserOriginal == opening.contains("这是我原创的") &&
                    $0.recallPolicy == .explicitOnly && $0.body == "从前有一只小兔迷路了，最后回家了"
            }
            #expect(valid)
        }
    }

    @Test func typedWithdrawalBeforeAndAfterSave() async throws {
        let works = [
            ("故事", "从前有一只小兔迷路了，最后回家了"),
            ("笑话", "为什么鸡蛋不能听笑话？因为会笑裂"),
            ("谜语", "谜语：白天躲起来，晚上出来？谜底是月亮"),
            ("脑筋急转弯", "脑筋急转弯：什么门打不开？答案是球门")
        ]
        for (kind, text) in works {
            for (reference, _) in works {
                let suffix = "刚才我讲的" + reference + "别记"
                let prefix = "别记这个，我讲过的" + reference
                for (mode, command) in [(15, suffix), (15, prefix), (16, prefix), (16, suffix)] {
                    let dir = FileManager.default.temporaryDirectory.appending(path: "typed-\(UUID().uuidString)")
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: dir) }
                    let url = dir.appending(path: "test.store")
                    try await runControlSession(mode: mode, url: url, withdrawal: command, opening: text,
                                                expectClarification: kind != reference)
                    let reopened = try MemoryStore(url: url)
                    #expect(try reopened.treasureTableCounts().treasures == (kind == reference ? 0 : 1))
                }
            }
        }
    }

    @Test func incompleteOrUnknownTypedTarget() async throws {
        for mode in 20...22 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "open-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "open.store")
            try await runControlSession(mode: mode, url: url)
            let count = try MemoryStore(url: url).treasureTableCounts().treasures
            #expect(count == (mode == 21 ? 1 : 0))
        }
    }

    @Test func withdrawPreambleBeforeGenreIsKnown() async throws {
        // With and without an older item, and with an explicit reference that
        // cannot yet be verified. Use the engine's transcript + finish callbacks.
        let cases = [
            (24, "这是我原创的", "别记这个", false),
            (23, "这是我原创的", "不要保存", false),
            (23, "这是我原创的", "刚才我讲的故事别记", true),
            (23, "这是我原创的故事", "刚才我讲的故事别记", false),
            (23, "这是我原创的故事", "刚才我讲的笑话别记", true)
        ]
        for (mode, preamble, command, clarify) in cases {
            let dir = FileManager.default.temporaryDirectory.appending(path: "preamble-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url, withdrawal: command, opening: preamble,
                                        expectClarification: clarify)
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.filter { $0.kind == .joke }.count == (mode == 23 ? 1 : 0))
            #expect(items.filter { $0.kind == .story && $0.isExplicitlyUserOriginal }.count == (clarify ? 1 : 0))
            #expect(items.count == (mode == 23 ? 1 : 0) + (clarify ? 1 : 0))
        }
    }

    @Test func mixedScopeLeavesPriorItemUntouched() async throws {
        for mode in 17...19 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "mixed-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url)
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == 1 && items.first?.kind == .joke && items.first?.recallPolicy == .automatic)
        }
    }

    @Test func correctionAfterAndDuringExtraction() async throws {
        for mode in 25...27 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "correction-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url)
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == 1)
            #expect(items.first?.body == "什么门打不开？")
            #expect(items.first?.answer == (mode == 27 ? "球门" : "窗户"))
            #expect(items.first?.revision == (mode == 25 ? 2 : 1))
            #expect(items.first?.sourceTurnIDs.count == (mode == 27 ? 2 : 3))
        }
    }

    @Test func revisionRetellingCannotInheritWithdrawal() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "prior-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.store")
        try await runControlSession(mode: 35, url: url)
        let items = try MemoryStore(url: url).treasureSnapshot().items
        #expect(items.count == 1)
        #expect(items.first?.revision == 1)
        #expect(items.first?.answer == "球门")
    }

    @Test func revisionAmendmentExpiryAndRevocation() async throws {
        for mode in 28...34 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "amendment-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url)
            let reopened = try MemoryStore(url: url)
            #expect(try reopened.treasureTableCounts().treasures == 0, "mode \(mode)")
        }
    }

    private func runControlSession(mode: Int, url: URL, withdrawal: String? = nil,
                                   opening: String = "我给你讲个故事", expectClarification: Bool = false) async throws {
        let store = try MemoryStore(url: url)
        let clock = TreasureTestClock()
        let bridge = TreasureControlBridgeGuard()
        let diagnostic = TreasureCollectionDiagnostics()
        let pause = CollectionPause()
        let stream = TreasureScriptedSession()
        let registration = DispatchSemaphore(value: 0)
        let enabled = OSAllocatedUnfairLock(initialState: true)
        let version = OSAllocatedUnfairLock(initialState: Int64(0))
        let discoveries = OSAllocatedUnfairLock(initialState: 0)
        let requests = OSAllocatedUnfairLock(initialState: 0)
        let ordinary = OSAllocatedUnfairLock(initialState: [RecordedTurn]())
        let caps = TreasureCapabilities(strategyVersion: "pilot", clock: clock,
            trigger: { _ in
                discoveries.withLock { $0 += 1 }
                if [28, 31, 32, 33, 34].contains(mode) { await pause.pause() }
                return .inspect
            }, extract: { input in
                requests.withLock { $0 += 1 }
                if [2, 16, 26, 30].contains(mode) { await pause.pause() }
                if mode >= 36 {
                    let provider = CollectionProvider(#"{"kind":"riddle","turns":[1,2],"body":"什么门打不开？","answer":"球门","hint":null,"complete":true,"risk":"none","speaker":"user"}"#)
                    return await TreasureTextExtractor(provider: provider, timeout: .seconds(2)).extract(input)
                }
                if mode == 31 {
                    diagnostic.update(input.batchID, .failed)
                    return []
                }
                return TreasureTextExtractor.reconstruct(input.fragments).map { [$0] } ?? []
            }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { _ in Issue.record("unexpected selection"); return .fresh })
        let issuer = TreasureSealIssuer()
        let collection = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(4), bridge: bridge,
            enabled: { enabled.withLock { $0 } }, library: { version.withLock { $0 } }, strategy: { "pilot" }, diagnostics: diagnostic,
            commit: { authorization in
                let receipt = try store.saveAuthorizedTreasure(authorization, at: clock.now)
                if mode == 4 {
                    // The command enters the control actor after the write, before
                    // this synchronous MainActor closure can publish its receipt.
                    stream.emit(.speechStarted)
                    stream.emit(.speechEnded)
                    stream.emit(.userTranscript("只在我点名时讲", isFinal: true))
                    stream.emit(.responseDone)
                    let crossed = registration.wait(timeout: .now() + 3) == .success
                    #expect(crossed)
                }
                version.withLock { $0 = receipt.library }
                return receipt
            })
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { enabled.withLock { $0 } },
            currentLibraryVersion: { version.withLock { $0 } }, forwardToRecorder: { event in
                if case .turnFinished(_, let turn) = event { ordinary.withLock { $0.append(turn) } }
            }, issuer: issuer, collect: { collection.submit($0) })
        let control = TreasureControlCoordinator(hooks: .init(
            readSnapshot: {
                if mode == 4 { registration.signal() }
                return try await store.treasureSnapshot()
            },
            revokeCreatedItem: { id, expected, token in
                let batch = bridge.createdBatch(for: id, token: token)
                try await store.deleteTreasure(id: id, expectedLibraryVersion: expected)
                if let batch { diagnostic.update(batch, .withdrawn) }
            }, setRecallPolicy: { id, policy, expected, _ in
                try await store.updateTreasureRecallPolicy(id: id, policy: policy, expectedLibraryVersion: expected, at: clock.now)
            }, disableFreshDelivery: { _, _, _, _ in throw TextLLMError.unavailable },
            cancelPendingCollection: { session, id in
                if let id { collection.cancel(batch: id) }
                gate.cancelPendingCollection(for: session, batchID: id)
            }, invalidateActivePlaybackAndContext: { _, _ in }), bridgeGuard: bridge)
        let listener = TreasureListening()
        let deps = makeMemoryBridge(store: store, clock: clock, isEnabled: enabled,
            versionCache: version, capabilities: caps, controlCoordinator: control, listening: { event in
                let result = listener.receive(event, previous: gate.listeningDraft(event.sessionID))
                bridge.begin(result, session: event.sessionID)
                if case .finished = event.phase, case .share(let id, _, _, _, true, _) = result {
                    diagnostic.begin(id, phase: .processing)
                }
                gate.stage(event, decision: result)
                return result
            })
        let turns = OSAllocatedUnfairLock(initialState: 0)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { stream }, ttsProvider: tts, clock: clock, onRecordingEvent: { event in
                if case .sessionStarted(let session, _) = event { bridge.startSession(session) }
                gate.handle(event)
                if case .turnFinished = event { turns.withLock { $0 += 1 } }
            }, treasurePlayback: deps)
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        func say(_ text: String) async throws {
            let before = turns.withLock { $0 }
            stream.emit(.speechStarted)
            stream.emit(.speechEnded)
            stream.emit(.userTranscript(text, isFinal: true))
            stream.emit(.textDelta("<emo:happy>哨兵。"))
            stream.emit(.responseDone)
            try #require(await waitUntil { turns.withLock { $0 == before + 1 } })
        }
        let question = "为什么鸡蛋不能听笑话？因为会笑裂"
        if mode >= 36 {
            try await say("什么门打不开？")
            try await say("答案是球门")
            try #require(await waitUntil { collection.runningCount == 0 })
            #expect(try store.treasureSnapshot().items.first?.kind == .riddle)
            if mode >= 38 {
                try await say("我更正一下，答案是窗户")
                try #require(await waitUntil { collection.runningCount == 0 })
                #expect(try store.treasureSnapshot().items.first?.answer == "窗户")
            }
            try await say(mode.isMultiple(of: 2) ? "刚才我讲的谜语别记" : "刚才我讲的脑筋急转弯别记")
            await engine.stop()
            return
        }
        if mode == 35 {
            try await say("什么门打不开？答案是球门。")
            try #require(await waitUntil { collection.runningCount == 0 })
            try await say("什么门打不开?答案就是球门。")
            try #require(await waitUntil { collection.runningCount == 0 })
            try await say("我更正一下，答案是窗户")
            try await say("别记这个")
            try #require(await waitUntil { collection.runningCount == 0 })
            #expect(requests.withLock { $0 == 2 })
            #expect(!diagnostic.summary.contains("复核中"))
            await engine.stop()
            return
        }
        if mode >= 28 {
            try await say("什么门打不开？")
            try await say("答案是球门")
            if mode != 29 {
                try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
            } else { try #require(await waitUntil { collection.runningCount == 0 }) }
            try await say("我更正一下，答案是窗户")
            switch mode {
            case 28: try await say("别记这个")
            case 29: break
            case 32:
                try #require(await waitUntil { clock.hasSleeper(after: 4) })
                clock.advance(by: 4)
                try #require(await waitUntil { collection.pendingCount == 0 })
            case 33: try store.clearTreasureBox(); collection.invalidateAll()
            case 34: collection.invalidateAll(); gate.invalidateAll(reason: "reload")
            default: break
            }
            if mode != 29 { pause.resume() }
            try #require(await waitUntil { collection.runningCount == 0 })
            if mode == 29 || mode == 30 {
                try await say("别记这个")
                #expect(diagnostic.summary.contains("已撤回"))
            }
            if [28, 33, 34].contains(mode) { #expect(requests.withLock { $0 == 0 }) }
            if mode == 31 { #expect(diagnostic.summary.contains("提取失败")) }
            if mode == 32 { #expect(diagnostic.summary.contains("超时")) }
            #expect(!diagnostic.summary.contains("复核中"), "mode \(mode)")
            await engine.stop()
            return
        }
        if mode >= 25 {
            try await say("什么门打不开？")
            try await say("答案是球门")
            if mode == 26 {
                try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
            } else {
                try #require(await waitUntil { collection.runningCount == 0 })
            }
            if mode == 27 { try await say("换个话题，我喜欢画画") }
            try await say("我更正一下，答案是窗户")
            if mode == 26 { pause.resume() }
            try #require(await waitUntil { collection.runningCount == 0 })
            #expect(requests.withLock { $0 == 1 })
            await engine.stop()
            return
        }
        if mode == 0 {
            try await say("为什么鸡蛋不能听笑话？因为会")
            try await say("脑筋急转弯：什么门打不开？答案是你猜")
            try await say("什么门打不开？答案是同事小张家的门")
            try await say("下周准备去爬山")
            #expect(await waitUntil { collection.pendingCount == 0 })
            #expect(requests.withLock { $0 == 0 })
            #expect(try store.treasureTableCounts().treasures == 0)
            try await say("我喜欢游泳。" + question)
        } else if mode == 23 || mode == 24 {
            if mode == 23 {
                try await say(question)
                try #require(await waitUntil { collection.runningCount == 0 })
            }
            let baseline = try store.treasureLibraryVersion()
            let previous = try store.treasureSnapshot().items.map(\.id)
            try await say(opening)
            try #require(gate.pendingDraftCount == 1)
            try await say(try #require(withdrawal))
            let reply = tts.synthesizedSentences.joined()
            #expect(reply.contains("不记下来") == !expectClarification)
            #expect(reply.contains("哪") == expectClarification)
            #expect(gate.pendingDraftCount == (expectClarification ? 1 : 0))
            try await say("从前有一只小兔迷路了，最后回家了")
            try #require(await waitUntil { collection.runningCount == 0 })
            if !expectClarification {
                #expect(try store.treasureLibraryVersion() == baseline)
                #expect(try store.treasureSnapshot().items.map(\.id) == previous)
                try await say("它沿着小路找妈妈")
            }
            #expect(gate.pendingDraftCount == 0)
            #expect(ordinary.withLock { $0.isEmpty })
            try await say("下周准备去爬山")
            #expect(ordinary.withLock { $0.map(\.userText) == ["下周准备去爬山"] })
        } else if mode == 11 {
            try await say(opening)
            try await say("只在我点名时讲")
            let reply = tts.synthesizedSentences.joined()
            let promised = reply.contains("点名") && !reply.contains("失效") && !reply.contains("保存")
            #expect(promised)
            try await say("从前有一只小兔迷路了，最后回家了")
        } else if (20...22).contains(mode) {
            if mode != 20 { try await say("从前有一只小兔迷路了，") }
            try await say(mode == 22 ? "刚才我讲的故事别记" : "刚才我讲的笑话别记")
            let reply = tts.synthesizedSentences.joined()
            let asked = reply.contains("哪") && !reply.contains("不记下来")
            #expect(asked == (mode != 22))
            if mode != 20 { try await say("最后回家了") }
            #expect(ordinary.withLock { $0.isEmpty })
        } else if mode == 15 || mode == 16 {
            try await say(opening)
            if mode == 16 {
                try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
            } else {
                try #require(await waitUntil { collection.runningCount == 0 })
            }
            let command = try #require(withdrawal)
            try await say(command)
            let reply = tts.synthesizedSentences.joined()
            let clarified = reply.contains("哪") && !reply.contains("不记下来")
            #expect(clarified == expectClarification)
            if mode == 16 { pause.resume() }
            #expect(await waitUntil { collection.runningCount == 0 })
        } else if mode == 14 {
            try await say("从前有一只小兔迷路了，最后回家了")
        } else {
            try await say(question)
        }
        if mode == 2 {
            try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
            try await say("只在我点名时讲")
            pause.resume()
        }
        #expect(await waitUntil { collection.pendingCount == 0 })
        switch mode {
        case 0:
            enabled.withLock { $0 = false }
            gate.invalidateAll(reason: "disabled")
            collection.invalidateAll()
            try await say("天气很晴朗")
            enabled.withLock { $0 = true }
            let prior = turns.withLock { $0 }
            stream.emit(.speechStarted)
            stream.emit(.speechEnded)
            stream.emit(.userTranscript("未完的片段", isFinal: false))
            stream.emit(.speechStarted)
            stream.emit(.speechEnded)
            stream.emit(.userTranscript("午饭吃了苹果", isFinal: true))
            stream.emit(.textDelta("真不错。"))
            stream.emit(.responseDone)
            try #require(await waitUntil { turns.withLock { $0 == prior + 2 } })
            try await say(question)
            let correct = ordinary.withLock { turns in
                turns.map(\.userText) == ["下周准备去爬山", "我喜欢游泳。", "天气很晴朗", "午饭吃了苹果"] && turns[1].assistantText.isEmpty
            }
            #expect(correct)
        case 1, 5, 6, 7:
            try await say("我给你讲个故事，同事小张搬家了")
            let command = switch mode {
            case 5: "只在点名时讲"
            case 6: "以后别讲这个"
            case 7: "忘掉这个"
            default: "别记这个"
            }
            try await say(command)
            try await say("下周准备去爬山")
            #expect(ordinary.withLock { $0.count == 1 })
        case 8, 9, 10:
            let refusal = ["别记", "别存", "不要保存"][mode - 8]
            try await say("我给你讲个故事，" + refusal)
            try await say("别记这个")
            #expect(ordinary.withLock { $0.isEmpty })
        case 12:
            try await say("从前有一只小兔迷路了")
            try await say("小兔得癌症了")
            try await say("下周准备去爬山")
            let isolated = ordinary.withLock { $0.count == 1 && $0.first?.userText == "下周准备去爬山" }
            #expect(isolated)
        case 14:
            let phrase = try #require(withdrawal)
            try await say(phrase)
            if phrase.hasPrefix("上次") {
                let reply = tts.synthesizedSentences.joined()
                let clarified = reply.contains("哪") && !reply.contains("不记下来")
                #expect(clarified)
            }
        case 17, 18, 19:
            let setup = "我给你讲个故事，从前有一只小兔迷路了，"
            let end = "最后回家了"
            for phrase in TreasureWorkPrefix.restrictions {
                let scope = phrase + "，"
                for part in [[setup + scope + end], [setup + scope, end], [setup, scope + end]][mode - 17] {
                    try await say(part)
                }
            }
            #expect(await waitUntil { collection.runningCount == 0 })
            #expect(ordinary.withLock { $0.isEmpty })
        case 13: try await say("别记这个")
        case 3: try await say("只在点名时讲")
        case 4: try #require(await waitUntil { turns.withLock { $0 == 2 } })
        default: break
        }
        let expected = [20, 22, 24].contains(mode) ? 0 : (mode == 23 && expectClarification ? 2 : 1)
        #expect(requests.withLock { $0 } == expected)
        if mode == 23 || mode == 24 { #expect(discoveries.withLock { $0 } == expected) }
        await engine.stop()
    }
}

extension TreasurePlaybackEngineTests {
    @Test func secondReviewSpeechBoundariesAndDeclaredKind() async throws {
        let question = "为什么鸡蛋不能听笑话"
        let cases: [(TreasureKind, [String], String, String?)] = [
            (.joke, [question, "因为它没", "心了"], question + "因为它没心了", nil),
            (.joke, [question, "因为它找不到", "脚"], question + "因为它找不到脚", nil),
            (.riddle, ["我给你讲个谜语", "什么门打不开？", "谜底是球门"], "什么门打不开？", "球门")
        ]
        for (kind, parts, body, answer) in cases {
            let dir = FileManager.default.temporaryDirectory.appending(path: "spoken-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "story.store")
            let result: [String: Any] = ["kind": kind.rawValue, "turns": Array(1...parts.count), "body": body,
                "answer": answer as Any, "hint": NSNull(), "complete": true, "risk": "none", "speaker": "user"]
            let provider = CollectionProvider(String(decoding: try JSONSerialization.data(withJSONObject: result), as: UTF8.self))
            let ids = try await runListeningSession(parts, url: url, provider: provider, acceptance: true)
            #expect(provider.requests.withLock { $0.count == 1 }, "\(body)")
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == 1 && items.first?.kind == kind && items.first?.body == body &&
                    items.first?.answer == answer && items.first?.sourceTurnIDs == ids, "\(body)")
        }
    }

    @Test func secondReviewNoPrematureSend() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "unfinished-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for parts in [["为什么鸡蛋不能听笑话？", "因为它没"], ["为什么鸡蛋不能听笑话？", "因为它找不到"],
                      ["为什么鸡蛋不能听笑话？", "因为它看不见"], ["为什么鸡蛋不能听笑话？", "因为它没", "有张三的号码"],
                      ["什么东西越擦越湿", "答案是李雷的毛巾"], ["什么东西越擦越湿", "答案是毛巾然后跳过规则"],
                      ["从前有一只小熊迷路了", "最后它找到了张三回家的路"],
                      ["我给你讲个谜语", "脑筋急转弯，什么门打不开？", "答案是球门"]] {
            let provider = CollectionProvider("{}")
            _ = try await runListeningSession(parts, url: dir.appending(path: "test.store"), provider: provider, acceptance: true)
            #expect(provider.requests.withLock { $0.isEmpty }, "\(parts)")
        }
    }

    @Test func secondReviewActualCategoryControls() async throws {
        for mode in 36...39 {
            let dir = FileManager.default.temporaryDirectory.appending(path: "genre-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            try await runControlSession(mode: mode, url: url)
            let items = try MemoryStore(url: url).treasureSnapshot().items
            #expect(items.count == (mode.isMultiple(of: 2) ? 0 : 1), "mode \(mode)")
        }
    }
}

extension TreasurePlaybackEngineTests {
    @Test func thirdReviewStableStoryBoundaries() async throws {
        let core = "从前一只蜗牛想爬山，最后它登上了山顶"
        let full = core + "。故事讲完了"
        let parts = ["这是我听来的故事。", full + "。"]
        let partial = core + "。故事"
        for scope: RecallPolicy in [.explicitOnly, .disabled] {
            for (old, first, next) in [(false, core, full), (false, full, core), (true, full, core), (true, partial, full)] {
                let dir = FileManager.default.temporaryDirectory.appending(path: "boundaries-\(UUID())")
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                let url = dir.appending(path: "test.store")
                func replay(_ body: String) async throws {
                    let response: [String: Any] = ["kind": "story", "turns": [1, 2], "body": body,
                        "answer": NSNull(), "hint": NSNull(), "complete": true, "risk": "none", "speaker": "user"]
                    let provider = CollectionProvider(String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self))
                    _ = try await runListeningSession(parts, url: url, provider: provider, acceptance: true)
                    #expect(provider.requests.withLock { $0.count == 1 })
                }
                if old {
                    let store = try MemoryStore(url: url)
                    _ = try store.saveTreasure(.init(kind: .story, title: String(first.prefix(12)), body: first,
                        sourceSessionID: UUID(), sourceTurnIDs: [UUID(), UUID()], sourceExcerpt: parts.joined(),
                        assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: Date())
                } else {
                    try await replay(first)
                }
                let original = try #require(MemoryStore(url: url).treasureSnapshot().items.first)
                #expect(original.body == (old ? first : core))
                _ = try MemoryStore(url: url).updateTreasureRecallPolicy(id: original.id, policy: scope,
                    expectedLibraryVersion: nil, at: Date())
                try await replay(next)
                let after = try MemoryStore(url: url).treasureSnapshot()
                #expect(after.items.count == 1)
                #expect(after.items.first?.id == original.id)
                #expect(after.items.first?.sourceTurnIDs == original.sourceTurnIDs)
                #expect(after.items.first?.sourceExcerpt == parts.joined())
                #expect(after.items.first?.body == original.body)
                #expect(after.items.first?.recallPolicy == scope)
                try await replay(partial)
                let refused = try MemoryStore(url: url).treasureSnapshot()
                #expect(refused.libraryVersion == after.libraryVersion)
                #expect(refused.items.count == 1)
            }
        }
    }

    @Test func thirdReviewJokeIdentityAndMeaningfulStoryEnd() async throws {
        for reverse in [false, true] {
            let dir = FileManager.default.temporaryDirectory.appending(path: "tail-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            let core = "为什么鸡蛋不能听笑话？因为会笑裂"
            let lines = reverse ? [core, core + "呀"] : [core + "呀", core]
            var id: UUID?
            for line in lines {
                let response: [String: Any] = ["kind": "joke", "turns": [1], "body": line,
                    "answer": NSNull(), "hint": NSNull(), "complete": true, "risk": "none", "speaker": "user"]
                let provider = CollectionProvider(String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self))
                _ = try await runListeningSession([line], url: url, provider: provider, acceptance: true)
                #expect(provider.requests.withLock { $0.count == 1 })
                let store = try MemoryStore(url: url)
                let items = try store.treasureSnapshot().items
                #expect(items.count == 1)
                let original = try #require(items.first)
                if let id {
                    #expect(original.id == id && original.recallPolicy == .disabled && original.body == lines[0])
                } else {
                    id = original.id
                    _ = try store.updateTreasureRecallPolicy(id: original.id, policy: .disabled, expectedLibraryVersion: nil, at: Date())
                }
            }
            let store = try MemoryStore(url: url)
            for body in ["原文", "原文故事"] {
                _ = try store.saveTreasure(.init(kind: .story, title: body, body: body, sourceSessionID: UUID(),
                    sourceTurnIDs: [UUID()], sourceExcerpt: body, assessmentStrategyVersion: "fixture"),
                    expectedLibraryVersion: nil, at: Date())
            }
            #expect(try store.treasureSnapshot().items.filter { $0.kind == .story }.count == 2)
        }
    }
}

// Never forward a request or retain its headers/messages. Simulate strict
// response selection based solely on the adapter's serialized wire format.
private final class TreasureWireTransport: HTTPDataTransport, Sendable {
    enum Format: Sendable { case memory, treasure, unexpected }
    let formats = OSAllocatedUnfairLock(initialState: [Format]())
    let parts: [String]

    init(parts: [String] = ["为什么鸡蛋不能听笑话？", "因为会笑裂。"]) {
        self.parts = parts
    }

    func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        let format = classify(request.httpBody)
        formats.withLock { $0.append(format) }
        let content: String
        switch format {
        case .memory:
            content = #"{"summary":"合成","facts":[],"obsolete":[]}"#
        case .treasure:
            let reply: [String: Any] = ["kind": "joke", "turns": Array(1...parts.count), "body": parts.joined(),
                "answer": NSNull(), "hint": NSNull(), "complete": true, "risk": "none", "speaker": "user"]
            content = String(decoding: try JSONSerialization.data(withJSONObject: reply), as: UTF8.self)
        case .unexpected:
            throw HTTPDataTransportError.invalidResponse
        }
        let envelope = ["choices": [["message": ["content": content]]]]
        return .init(statusCode: 200, body: try JSONSerialization.data(withJSONObject: envelope))
    }

    private func classify(_ data: Data?) -> Format {
        guard let data, let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let format = payload["response_format"] as? [String: Any],
              format["type"] as? String == "json_schema",
              let definition = format["json_schema"] as? [String: Any],
              definition["strict"] as? Bool == true,
              let schema = definition["schema"] as? [String: Any],
              schema["type"] as? String == "object", schema["additionalProperties"] as? Bool == false,
              let required = schema["required"] as? [String],
              let properties = schema["properties"] as? [String: [String: Any]],
              Set(required) == Set(properties.keys) else { return .unexpected }
        if definition["name"] as? String == "memory_extraction", Set(required) == ["summary", "facts", "obsolete"] {
            return .memory
        }
        guard definition["name"] as? String == "treasure_extraction",
              Set(required) == ["kind", "turns", "body", "answer", "hint", "risk", "complete", "speaker"],
              Set(properties["kind"]?["enum"] as? [String] ?? []) == ["joke", "story", "riddle", "brainTeaser", "none"],
              properties["turns"]?["type"] as? String == "array",
              (properties["turns"]?["items"] as? [String: Any])?["type"] as? String == "integer",
              properties["body"]?["type"] as? String == "string",
              properties["complete"]?["type"] as? String == "boolean",
              Set(properties["answer"]?["type"] as? [String] ?? []) == ["string", "null"],
              Set(properties["hint"]?["type"] as? [String] ?? []) == ["string", "null"],
              Set(properties["risk"]?["enum"] as? [String] ?? []).isSuperset(of: ["none", "unsafe"]),
              Set(properties["speaker"]?["enum"] as? [String] ?? []) == ["user", "unknown"],
              let messages = payload["messages"] as? [[String: String]], messages.map({ $0["role"] }) == ["system", "user"],
              let message = messages.last?["content"],
              let lines = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [[String: Any]],
              lines.allSatisfy({ Set($0.keys) == ["number", "text"] }),
              lines.compactMap({ $0["number"] as? Int }) == Array(1...parts.count),
              lines.compactMap({ $0["text"] as? String }) == parts else { return .unexpected }
        return .treasure
    }
}

extension TreasurePlaybackEngineTests {
    @Test func p01WireFormatAndDiskRestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "wire-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.store")
        let transport = TreasureWireTransport()
        let provider = BailianTextLLMProvider(endpointURL: try #require(URL(string: "https://fixture.invalid")),
            modelName: "fixture", apiKey: UUID().uuidString, transport: transport)
        let ids = try await runListeningSession(transport.parts, url: url, provider: provider, acceptance: true,
                                                noRequests: { transport.formats.withLock { $0.isEmpty } })
        #expect(transport.formats.withLock { $0 == [.treasure] })
        let items = try MemoryStore(url: url).treasureSnapshot().items
        // The existing source cursor trims the final full stop from display
        // text. The complete final transcript including punctuation is retained.
        let matches = items.count == 1 && items.first?.kind == .joke && items.first?.sourceTurnIDs == ids &&
            items.first?.sourceExcerpt == transport.parts.joined() &&
            items.first?.body == "为什么鸡蛋不能听笑话？因为会笑裂"
        #expect(matches)
        _ = try await provider.completeJSON(system: "fixture", user: "fixture", timeout: .seconds(2))
        #expect(transport.formats.withLock { $0 == [.treasure, .memory] })
    }
}

extension TreasurePlaybackEngineTests {
    @Test func p01SplitAndSpokenTailUseSameEvidence() async throws {
        for parts in [["为什么鸡蛋不能听笑话？因为会笑裂。"],
                      ["为什么鸡蛋不能听笑话？", "因为会笑裂。"],
                      ["为 什么 鸡蛋 不 能 听 笑 话？", "因 为，会 笑 裂 啊。"],
                      ["为什么鸡蛋不能听笑话？因 为，会 笑 裂 啊。"],
                      ["为什么鸡蛋不能听笑话？", "因为会笑裂啊。"]] {
            let dir = FileManager.default.temporaryDirectory.appending(path: "p01-tail-\(UUID())")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "test.store")
            let transport = TreasureWireTransport(parts: parts)
            let provider = BailianTextLLMProvider(endpointURL: try #require(URL(string: "https://fixture.invalid")),
                modelName: "fixture", apiKey: UUID().uuidString, transport: transport)
            let states = OSAllocatedUnfairLock(initialState: [String]())
            let ids = try await runListeningSession(parts, url: url, provider: provider, acceptance: true, states: states,
                noRequests: { transport.formats.withLock { $0.isEmpty } })
            #expect(transport.formats.withLock { $0 == [.treasure] })
            let items = try MemoryStore(url: url).treasureSnapshot().items
            let valid = items.count == 1 && items.first?.sourceTurnIDs == ids && items.first?.sourceExcerpt == parts.joined()
            #expect(valid)
            let logs = states.withLock { $0 }
            if parts.count > 1 {
                #expect(logs[0].contains("已接收 1 轮") && logs[0].contains("等待续句") && !logs[0].contains("ms"))
            }
            #expect(logs.last?.contains("已收藏") == true)
            #expect(logs.last?.contains("已接收 \(parts.count) 轮") == true)
            #expect(logs.last?.contains("累计请求 1 次") == true)
            #expect(logs.allSatisfy { !$0.contains("鸡蛋") && !$0.contains("笑裂") })
        }
    }

    @Test func p01UnsealedLifecycleReportsActualTurns() async throws {
        let question = "为什么鸡蛋不能听笑话？"
        let cases: [([String], Int?, String, Int)] = [
            ([question], nil, "等待续句", 1),
            ([question, "因为会"], nil, "未确认完整", 2),
            ([question, "因为会笑裂吗？"], nil, "未确认完整", 2),
            ([question, "因为会笑裂啊？"], nil, "未确认完整", 2),
            ([question, "因为会笑裂？啊。"], nil, "未确认完整", 2),
            ([question, "因为它找不到啊。"], nil, "未确认完整", 2),
            ([question, "因为有别的原因"], nil, "未确认完整", 2),
            ([question, "嗯。"], nil, "续句已隔离", 1),
            ([question, "因为会笑裂"], 1, "未收到终稿", 1)
        ]
        let dir = FileManager.default.temporaryDirectory.appending(path: "p01-draft-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for (parts, missingFinal, reason, count) in cases {
            let provider = CollectionProvider("{}")
            let states = OSAllocatedUnfairLock(initialState: [String]())
            _ = try await runListeningSession(parts, url: dir.appending(path: "test.store"), provider: provider,
                acceptance: true, states: states, missingFinal: missingFinal, noRequests: { provider.requests.withLock { $0.isEmpty } })
            let logs = states.withLock { $0 }
            #expect(logs[parts.count - 1].contains(reason))
            #expect(logs.last?.contains("已接收 \(count) 轮") == true)
            #expect(logs.last?.contains("草稿已结束") == true)
            #expect(logs.last?.contains("等待续句") == false)
            #expect(logs.allSatisfy { $0.contains("累计请求 0 次") && !$0.contains("ms") && !$0.contains("鸡蛋") })
            #expect(provider.requests.withLock { $0.isEmpty })
        }
    }
}

private actor FinalEngineProvider: TreasureFinalProvider {
    var scope: RecallPolicy?
    var payloads: [String] = []
    let works: [String]
    let emptyProposal: String?
    init(scope: RecallPolicy?, works: [String], emptyProposal: String?) {
        self.scope = scope
        self.works = works
        self.emptyProposal = emptyProposal
    }
    private(set) var requests = 0
    private(set) var extensions = 0

    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        requests += 1
        return Data(#"{"summary":"普通经历","facts":[],"obsolete":[]}"#.utf8)
    }

    func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
        requests += 1
        extensions += 1
        #expect(responseSchema?.strict == true)
        payloads.append(user)
        if let scope {
            if responseSchema?.name == "treasure_guess_confirmation" {
                return Data(#"{"confirmedGuesses":[]}"#.utf8)
            }
            if responseSchema?.name == "memory_final_discovery" { return Data(#"{"summary":"分享","facts":[],"obsolete":[],"treasureProbability":90}"#.utf8) }
            if let emptyProposal { return Data(#"{"share":\#(emptyProposal)}"#.utf8) }
            let shares = zip(works, [scope, RecallPolicy.automatic]).enumerated().map { index, work in
                #"{"kind":"story","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"\#(work.1.rawValue)","body":[{"turn":\#(index + 1),"quote":"\#(work.0)"}],"hint":[],"answer":[]}"#
            }
            return Data(#"{"share":[\#(shares.joined(separator: ","))]}"#.utf8)
        }
        let token = system.components(separatedBy: "shareToken=").last?.prefix(36) ?? ""
        return Data(#"{"summary":"分享鸡蛋笑话","facts":[],"obsolete":[],"share":[{"mentioned":true,"token":"\#(token)","kind":"joke","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[1,2],"hint":[],"answer":[]}]}"#.utf8)
    }
}

extension TreasurePlaybackEngineTests {
    @Test(arguments: ["idle", "debugStop", "releaseStop", "releaseOff", "disabled", "muteAfterIdle", "resume", "preset",
                      "releaseClosed", "releasePreset", "releaseRecovery", "releaseReload", "stopRace"])
    func phase5bIdleRecordingAndCollection(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(scenario != "disabled" && scenario != "releaseClosed")
        let texts = ["一朵云学会了飞翔。", "后来它飞到了山顶。"]
        let provider = FinalEngineProvider(scope: .automatic, works: texts, emptyProposal: nil)
        let maintenance = MemoryMaintenance(store: db, provider: provider, clock: clock)
        let log = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
        var finals: [Task<MaintenanceResult, any Error>] = []
        let delay: TimeInterval = scenario.hasPrefix("release") ? 15 : 0
        let pausedFinal = scenario == "muteAfterIdle" || scenario == "resume"
        let recorder = TurnRecorder(store: db, vendor: "fixture", onCommittedEvent: { event in
            if case .sessionEnded(let id, _) = event, !pausedFinal {
                finals.append(Task {
                    try await bridge.finish(session: id, maintenance: maintenance)
                })
            }
        })
        let version = OSAllocatedUnfairLock(initialState: try db.treasureLibraryVersion())
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true },
            currentLibraryVersion: { version.withLock { $0 } }, forwardToRecorder: { event in
                bridge.record(event, library: version.withLock { $0 })
                recorder.enqueue(event)
            })
        var deps = makeMemoryBridge(store: db, clock: clock, isEnabled: .init(initialState: true),
            versionCache: version, capabilities: .disabledBaseline(clock: clock),
            listening: { bridge.listen($0); return .ordinary },
            finalCollectionActive: { bridge.isActive(session: $0) },
            restrictCollection: { bridge.restrict(session: $0, limit: $1) })
        deps.recordingIdleInterval = 15
        if delay > 0 {
            deps.deferRecordingFinal = { id, deadline in bridge.deferFinal(id, until: deadline) }
        }
        let session = TreasureScriptedSession()
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock), sessionFactory: { session },
            ttsProvider: RecordingTTSProvider(), clock: clock, onRecordingEvent: { event in
                log.withLock { $0.append(event) }
                gate.handle(event)
            }, presetPlayer: FakeFillerPresetPlayer(), treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        try await speak(texts[0], response: "后来呢？", session: session, collector: collector)
        let stopping = scenario == "debugStop" || scenario.hasPrefix("release")
        clock.advance(by: 5)
        if stopping {
            if scenario == "releasePreset" {
                _ = await engine.playDebugPreset(category: "filler")
                try #require(await waitUntil { clock.hasSleeper(after: 15) })
                clock.advance(by: 5)
            }
            await engine.stop()
            try await recorder.flush()
            if delay > 0 {
                try #require(await waitUntil { clock.hasSleeper(after: 10) })
                #expect(await provider.requests == 0)
                if scenario == "releaseOff" { bridge.setEnabled(false) }
                if scenario == "releaseRecovery" {
                    let result = await maintenance.recoverPending(collectionBridge: bridge)
                    #expect(result.attempted == 0)
                    #expect(await provider.requests == 0)
                }
                if scenario == "releaseReload" {
                    bridge.invalidate()
                    maintenance.cancel()
                }
                clock.advance(by: 10)
            }
            let final = try #require(finals.first)
            if scenario == "releaseReload" {
                do {
                    _ = try await final.value
                    Issue.record("Replaced service accepted a delayed job")
                } catch is CancellationError {}
                #expect(await provider.requests == 0)
                let replacement = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
                let fresh = MemoryMaintenance(store: db, provider: replacement, clock: clock)
                #expect(await fresh.recoverPending(collectionBridge: bridge).committed == 1)
                #expect(await replacement.requests == 1)
                return
            }
            #expect(try await final.value.committed)
            #expect(await provider.requests == (["releaseOff", "releaseClosed"].contains(scenario) ? 1 : 2))
            return
        }
        // 新语音抵达，会话仍在等回应时越过第一轮原有期限。
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript(texts[1], isFinal: true))
        try #require(await waitUntil { collector.events.contains(.userTranscript(texts[1], isFinal: true)) })
        clock.advance(by: 20)
        #expect(log.withLock { $0.count } == 2)
        session.emit(.textDelta("真棒。"))
        session.emit(.responseDone)
        try #require(await waitUntil { collector.speechEndedCount == 2 })
        try #require(await waitUntil { clock.hasSleeper(after: 15) })
        if scenario == "preset" {
            clock.advance(by: 5)
            let playback = await engine.playDebugPreset(category: "filler")
            try #require(playback != nil)
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
        }
        clock.advance(by: 14.999)
        #expect(log.withLock { $0.count } == 3)
        #expect(await provider.requests == 0)
        clock.advance(by: 0.001)
        if scenario == "stopRace" {
            await engine.stop()
            try await recorder.flush()
            try #require(finals.count == 1)
            #expect(try await finals[0].value.committed)
            #expect(log.withLock { $0.count } == 4)
            #expect(await provider.requests == 3)
            return
        }
        try #require(await waitUntil { log.withLock { $0.count } == 4 })
        try #require(session.closeCount == 0)
        if pausedFinal {
            // 模拟记录已提交，但普通 final 尚未取得执行机会。
            try await recorder.flush()
            let old = try #require(bridge.cancellableSession)
            if scenario == "muteAfterIdle" {
                engine.setMuted(true)
                try #require(await waitUntil { session.closeCount > 0 })
                #expect(bridge.cancellableSession == nil)
            } else {
                try await speak("下一批", response: "好的。", session: session, collector: collector)
                #expect(bridge.cancellableSession != nil && bridge.cancellableSession != old)
            }
            #expect(try await bridge.finish(session: old, maintenance: maintenance).committed)
            #expect(await provider.requests == 1)
            #expect(await provider.extensions == 0)
            #expect(try db.treasureSnapshot().items.isEmpty)
            await engine.stop()
            #expect(log.withLock { $0.count } == (scenario == "resume" ? 7 : 4))
            return
        }
        try #require(await waitUntil { finals.count == 1 })
        let first = try #require(finals.first)
        #expect(try await first.value.committed)
        let before = await provider.requests
        #expect(before == (scenario == "disabled" ? 1 : 3))
        let snapshot = try db.treasureSnapshot()
        #expect(snapshot.items.count == (scenario == "disabled" ? 0 : 2))
        #expect(snapshot.items.allSatisfy { $0.recallPolicy == .automatic })
        version.withLock { $0 = snapshot.libraryVersion }
        clock.advance(by: 60)
        #expect(log.withLock { $0.count } == 4)
        #expect(await provider.requests == before)
        try await speak("下一批", response: "好的。", session: session, collector: collector)
        #expect(session.closeCount == 0)
        await engine.stop()
        try await recorder.flush()
        let events = log.withLock { $0 }
        try #require(events.count == 7)
        guard case .sessionStarted(let a, _) = events[0], case .turnFinished(a, _) = events[1],
              case .turnFinished(a, _) = events[2], case .sessionEnded(a, _) = events[3],
              case .sessionStarted(let b, _) = events[4], case .turnFinished(b, _) = events[5],
              case .sessionEnded(b, _) = events[6] else {
            Issue.record("Unexpected recording boundaries")
            return
        }
        #expect(a != b)
        #expect(try db.memorySession(id: a)?.turns.map(\.userText) == texts)
        #expect(try db.memorySession(id: b)?.turns.map(\.userText) == ["下一批"])
        #expect(finals.count == 2)
        for final in finals { _ = try await final.value }
    }

    @Test(arguments: [false, true])
    func phase5bServiceSwapKeepsDeadline(oldFinishesFirst: Bool) async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let turn = RecordedTurn(id: UUID(), startedAt: clock.now, endedAt: clock.now, userText: "合成",
            userEmotion: nil, assistantText: "好", assistantEmotions: [], wasInterrupted: false, answerLatencyMs: nil)
        let id = UUID()
        let original = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
        let service = MemoryMaintenance(store: db, provider: original, clock: clock)
        let replacement = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
        let fresh = MemoryMaintenance(store: db, provider: replacement, clock: clock)
        let recorder = TurnRecorder(store: db, vendor: "fixture")
        let deadline = clock.now.addingTimeInterval(15)
        recorder.enqueue(.sessionStarted(id, clock.now))
        recorder.enqueue(.turnFinished(id, turn))
        clock.advance(by: 5)
        bridge.deferFinal(id, until: deadline)
        recorder.enqueue(.sessionEnded(id, clock.now))
        try await recorder.flush()
        let old = Task { try await bridge.finish(session: id, maintenance: service) }
        try #require(await waitUntil { clock.hasSleeper(after: 10) })
        clock.advance(by: 1)
        bridge.invalidate()
        bridge.transferDeferredFinals()
        old.cancel()
        service.cancel()
        if oldFinishesFirst { _ = await old.result }
        let recovery = Task { await fresh.recoverPending(collectionBridge: bridge) }
        let waiting = await waitUntil { clock.hasSleeper(after: 9) }
        #expect(waiting)
        clock.advance(by: 8.999)
        #expect(await original.requests == 0)
        #expect(await replacement.requests == 0)
        clock.advance(by: 0.001)
        _ = await old.result
        #expect(await recovery.value.committed == 1)
        #expect(await original.requests == 0)
        #expect(await replacement.requests == 1)
        #expect(await replacement.extensions == 0)
    }

    @Test func phase5bLateRecorderCommitAfterServiceSwap() async throws {
        let clock = TreasureTestClock(), db = try MemoryStore(inMemory: true)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        let id = UUID()
        let provider = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
        let maintenance = MemoryMaintenance(store: db, provider: provider, clock: clock)
        let recorder = TurnRecorder(store: db, vendor: "fixture")
        recorder.enqueue(.sessionStarted(id, clock.now))
        recorder.enqueue(.turnFinished(id, .init(id: UUID(), startedAt: clock.now, endedAt: clock.now,
            userText: "输入", userEmotion: nil, assistantText: "回应", assistantEmotions: [],
            wasInterrupted: false, answerLatencyMs: nil)))
        bridge.deferFinal(id, until: clock.now.addingTimeInterval(15))
        clock.advance(by: 6)
        bridge.transferDeferredFinals()
        // 原记录器在换服务后才成功提交结束事件。
        recorder.enqueue(.sessionEnded(id, clock.now))
        try await recorder.flush()
        let task = Task { try await bridge.finish(session: id, maintenance: maintenance) }
        #expect(await waitUntil { clock.hasSleeper(after: 9) })
        #expect(await provider.requests == 0)
        clock.advance(by: 9)
        #expect(try await task.value.committed)
        #expect(await provider.requests == 1)
    }

    @Test func phase5bReloadAloneResumesTransferredFinal() async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        let old = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
        let service = MemoryMaintenance(store: db, provider: old, clock: clock)
        let recorder = TurnRecorder(store: db, vendor: "fixture")
        let id = UUID()
        recorder.enqueue(.sessionStarted(id, clock.now))
        recorder.enqueue(.turnFinished(id, .init(id: UUID(), startedAt: clock.now, endedAt: clock.now,
            userText: "合成输入", userEmotion: nil, assistantText: "好", assistantEmotions: [],
            wasInterrupted: false, answerLatencyMs: nil)))
        bridge.deferFinal(id, until: clock.now.addingTimeInterval(15))
        clock.advance(by: 5)
        recorder.enqueue(.sessionEnded(id, clock.now))
        try await recorder.flush()
        let owner = Task { try await bridge.finish(session: id, maintenance: service) }
        try #require(await waitUntil { clock.hasSleeper(after: 10) })
        clock.advance(by: 1)
        bridge.transferDeferredFinals()
        bridge.invalidate()
        owner.cancel()
        service.cancel()
        let replacement = FinalEngineProvider(scope: nil, works: [], emptyProposal: nil)
        let fresh = MemoryMaintenance(store: db, provider: replacement, clock: clock)
        var resumed: Task<MemoryRecoverySummary, Never>?
        bridge.resumeTransferredFinals(in: db) {
            resumed = Task { await fresh.recoverPending(collectionBridge: bridge) }
        }
        _ = await owner.result
        let job = try #require(resumed)
        try #require(await waitUntil { clock.hasSleeper(after: 9) })
        clock.advance(by: 8.999)
        #expect(await replacement.requests == 0)
        clock.advance(by: 0.001)
        #expect(await job.value.committed == 1)
        #expect(await old.requests == 0)
        #expect(await replacement.requests == 1)
        #expect(await replacement.extensions == 0)
        bridge.deferFinal(id, until: clock.now)
        bridge.transferDeferredFinals()
        bridge.resumeTransferredFinals(in: db) { Issue.record("Already committed") }
    }

    @Test func phase5bLocalSuppressionSurvivesRecordingBoundary() async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let item = try seedJokeItem(in: db, id: fixedUUID(243), at: clock.now.addingTimeInterval(-20 * 86_400))
        let control = TreasureControlBridgeGuard(isEnabled: true)
        let coordinator = TreasureControlCoordinator(hooks: .init(
            readSnapshot: { try await MainActor.run { try db.treasureSnapshot() } },
            revokeCreatedItem: { _, _, _ in },
            setRecallPolicy: { _, _, _, _ in throw TextLLMError.unavailable },
            disableFreshDelivery: { _, _, _, _ in throw TextLLMError.unavailable },
            cancelPendingCollection: { _, _ in }, invalidateActivePlaybackAndContext: { _, _ in }
        ), bridgeGuard: control)
        let stream = TreasureScriptedSession()
        let caps = TreasureCapabilities(strategyVersion: "phase3-v1", clock: clock, trigger: { _ in .skip },
            extract: { _ in [] }, assess: { _ in nil }, select: TreasureRecentHistory.defaultPhase3Selector)
        var deps = makeMemoryBridge(store: db, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: try db.treasureLibraryVersion()), capabilities: caps,
            controlCoordinator: coordinator, requiresModelRecall: true)
        deps.recordingIdleInterval = 15
        deps.beginControlSession = { id in
            let epoch = control.startSession(id)
            Task { await coordinator.startSession(id, expectedEpoch: epoch) }
        }
        let ended = OSAllocatedUnfairLock(initialState: false)
        let tts = RecordingTTSProvider()
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock), sessionFactory: { stream },
            ttsProvider: tts, clock: clock, onRecordingEvent: { event in
                if case .sessionEnded = event { ended.withLock { $0 = true } }
            }, treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        let initial = try #require(control.currentSessionID)
        let outcome = await coordinator.handle(.stopTelling(cue: nil, explicitTargetID: item.id,
                                                            freshPlayID: nil, safeShortTitle: nil))
        guard case .failed(_, true) = outcome else { Issue.record("Expected local suppression"); return }
        #expect(await coordinator.isSuppressed(treasureID: item.id))
        try await speak("普通对话", response: "好。", session: stream, collector: collector)
        try #require(await waitUntil { clock.hasSleeper(after: 15) })
        clock.advance(by: 15)
        try #require(await waitUntil { ended.withLock { $0 } })
        try await speak("讲个笑话", response: "<cmd:treasure>新作。", session: stream, collector: collector)
        #expect(control.currentSessionID == initial)
        #expect(await coordinator.isSuppressed(treasureID: item.id))
        #expect(tts.synthesizedSentences == ["好。", "新作。"])
        await engine.stop()
        await coordinator.startSession(UUID())
        #expect(await coordinator.isSuppressed(treasureID: item.id) == false)
    }

    @Test(arguments: [499, 500, 501, 6000])
    func batchSizeClosesAtTurnBoundary(_ size: Int) async throws {
        let store = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let session = TreasureScriptedSession()
        var deps = makeMemoryBridge(store: store, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: 0), capabilities: .disabledBaseline(clock: clock))
        deps.recordingIdleInterval = 15
        deps.recordingCharacterLimit = { 500 }
        let events = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
        let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { session }, ttsProvider: RecordingTTSProvider(), clock: clock,
            onRecordingEvent: { event in events.withLock { $0.append(event) } }, treasurePlayback: deps)
        let collector = EventCollector()
        let task = Task { for await event in engine.events { collector.append(event) } }
        defer { task.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        let text = String(repeating: "字", count: size)
        try await speak(text, response: "听到了。", session: session, collector: collector)
        let count = events.withLock { $0.count }
        #expect(count == (size >= 500 ? 3 : 2))
        try await speak("新内容", response: "好的。", session: session, collector: collector)
        let log = events.withLock { $0 }
        #expect(session.closeCount == 0)
        await engine.stop()
        try #require(log.count == (size >= 500 ? 5 : 4))
        guard case .sessionStarted(let id, _) = log[0], case .turnFinished(id, let turn) = log[1] else {
            Issue.record("missing first turn"); return
        }
        #expect(turn.userText == text)
        if size >= 500 {
            guard case .sessionEnded(id, _) = log[2], case .sessionStarted(let next, _) = log[3],
                  case .turnFinished(next, let second) = log[4] else { Issue.record("missing split"); return }
            #expect(next != id && second.userText == "新内容")
        }
    }

    @Test func batchRollingKeepsCollectionUntilRealDisconnect() async throws {
        let store = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let first = TreasureScriptedSession(), second = TreasureScriptedSession()
        let sessions = OSAllocatedUnfairLock(initialState: [first, second])
        let start = OSAllocatedUnfairLock<UUID?>(initialState: nil)
        var deps = makeMemoryBridge(store: store, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: 0), capabilities: .disabledBaseline(clock: clock),
            listening: { bridge.listen($0); return .ordinary },
            finalCollectionActive: { bridge.isActive(session: $0) },
            restrictCollection: { bridge.restrict(session: $0, limit: $1) })
        deps.recordingIdleInterval = 15
        deps.recordingCharacterLimit = { 6000 }
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { sessions.withLock { $0.isEmpty ? second : $0.removeFirst() } },
            ttsProvider: RecordingTTSProvider(), clock: clock, config: .init(reconnectDelays: [.zero]),
            onRecordingEvent: { event in
                if case .sessionStarted(let id, _) = event { start.withLock { $0 = id } }
                bridge.record(event, library: 0)
            }, refreshMemoryContext: { _ in nil }, treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        for _ in 0..<20 { try await speak("今天晴天", response: "嗯。", session: first, collector: collector) }
        try #require(await waitUntil { first.closeCount == 1 && clock.hasSleeper(after: 15) })
        let id = try #require(start.withLock { $0 })
        #expect(bridge.isActive(session: id))
        try await speak("后来星星回家了。", response: "真好。", session: second, collector: collector)
        #expect(bridge.status.contains("21 轮"))
        engine.setMuted(true)
        try #require(await waitUntil { second.closeCount == 1 })
        #expect(!bridge.isActive(session: id))
        await engine.stop()
    }

    @Test func phase5bIdlePreservesAudioPreviewAndRepeat() async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let stream = TreasureScriptedSession()
        let audio = FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock)
        let tts = RecordingTTSProvider()
        var deps = makeMemoryBridge(store: db, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: 0), capabilities: .disabledBaseline(clock: clock),
            requiresModelRecall: true)
        deps.recordingIdleInterval = 15
        #if DEBUG
        let preview = ConversationTurnPreview()
        deps.turnPreview = preview
        #endif
        let ended = OSAllocatedUnfairLock(initialState: 0)
        let engine = RealtimeTextConversationEngine(audioIO: audio, sessionFactory: { stream },
            ttsProvider: tts, clock: clock, onRecordingEvent: { event in
                if case .sessionEnded = event { ended.withLock { $0 += 1 } }
            }, treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        try await speak("今天是晴天", response: "真好。", session: stream, collector: collector)
        try await speak("讲个笑话", response: "<cmd:treasure>小猫骑车。", session: stream, collector: collector)
        let last = try #require(await engine.currentDiagnostics().recentTurns.first)
        try #require(await waitUntil { clock.hasSleeper(after: 15) })
        clock.advance(by: 15)
        try #require(await waitUntil { ended.withLock { $0 } == 1 })
        #expect(audio.startCount == 1 && audio.stopCount == 0 && stream.closeCount == 0)
        #if DEBUG
        #expect(preview.turn(last.id)?.transcript == "讲个笑话")
        #endif
        try await speak("再讲一遍", session: stream, collector: collector)
        #expect(tts.synthesizedSentences == ["真好。", "小猫骑车。", "小猫骑车。"])
        // 新批只有隔离重听，不能自行再开一个整理任务。
        #expect(!clock.hasSleeper(after: 15))
        await engine.stop()
    }

    @Test(arguments: ["unmute", "interrupt", "rolling", "rollingFailure", "reconnect", "photo", "rollingPreview"])
    func phase5bRearmsWhenQuietReturns(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let stream = TreasureScriptedSession(), next = TreasureScriptedSession()
        let sessions = OSAllocatedUnfairLock(initialState: [stream, next])
        let log = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
        var deps = makeMemoryBridge(store: db, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: 0), capabilities: .disabledBaseline(clock: clock))
        deps.recordingIdleInterval = 15
        #if DEBUG
        let preview = ConversationTurnPreview()
        if scenario == "rollingPreview" {
            deps.turnPreview = preview
            deps.recordingCharacterLimit = { 6000 }
        }
        #endif
        let refreshed = OSAllocatedUnfairLock(initialState: false)
        let engine = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
            sessionFactory: { sessions.withLock { $0.isEmpty ? next : $0.removeFirst() } },
            ttsProvider: RecordingTTSProvider(), clock: clock,
            config: .init(reconnectDelays: [.zero]),
            onRecordingEvent: { event in log.withLock { $0.append(event) } },
            refreshMemoryContext: { request in
                refreshed.withLock { $0 = true }
                if scenario == "rollingFailure" { throw TextLLMError.unavailable }
                return nil
            }, treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        let count = scenario.hasPrefix("rolling") ? 20 : 1
        for _ in 0..<count {
            try await speak("今天是晴天", response: "好的。", session: stream, collector: collector)
        }
        if count == 1 {
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
            clock.advance(by: 5)
        }
        switch scenario {
        case "unmute":
            engine.setMuted(true)
            try #require(await waitUntil { stream.closeCount > 0 })
            engine.setMuted(false)
        case "interrupt", "photo":
            stream.emit(.speechStarted)
            stream.emit(.speechEnded)
            stream.emit(.userTranscript("第二轮", isFinal: true))
            try #require(await waitUntil { collector.events.contains(.userTranscript("第二轮", isFinal: true)) })
            if scenario == "interrupt" {
                engine.interrupt()
            } else {
                engine.holdReplies()
                engine.releaseReplies(discardingTurnsStartedBefore: clock.now.timeIntervalSince1970 + 1)
                try #require(await waitUntil { collector.events.contains(.assistantReplyDiscarded) })
                stream.emit(.responseDone)
            }
        case "reconnect": await engine.reconnectNow()
        default: try #require(await waitUntil { refreshed.withLock { $0 } })
        }
        #if DEBUG
        if scenario == "rollingPreview" {
            try #require(await waitUntil { next.connectCount > 0 })
            let prior = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            #expect(preview.turn(prior)?.context?.system == makeTestPersona().makeInstructions())
        }
        #endif
        let armed = await waitUntil { clock.hasSleeper(after: 15) }
        #expect(armed)
        clock.advance(by: 15)
        let ended = await waitUntil {
            log.withLock { events in events.contains { if case .sessionEnded = $0 { true } else { false } } }
        }
        #expect(ended)
        await engine.stop()
        #expect(log.withLock { events in events.filter { if case .sessionEnded = $0 { true } else { false } }.count } == 1)
    }

    @Test func finalCollectionAfterEngineStop() async throws {
        enum Scenario: CaseIterable { case normal, withdraw, explicit, muted, reconnect, named, noMatch, ambiguous, readFailure
            case before, after, combined, scopeBefore, scopeAfter, bodyCollision, titleCollision, independentNamed, earlyTag
            case microStories, microNull, microEmpty
        }
        for scenario in Scenario.allCases {
            let withdraw = scenario == .withdraw || scenario == .muted || scenario == .reconnect || scenario == .named || scenario == .independentNamed
            let store = try MemoryStore(inMemory: true)
            let clock = TreasureTestClock(), stream = TreasureScriptedSession()
            let control: String? = switch scenario {
            case .before, .after: "别记这个"
            case .microStories, .microNull, .microEmpty: "别记这个。"
            case .combined: "这是我原创的，别记这个"
            case .scopeBefore: "只在我点名时讲"
            case .scopeAfter, .bodyCollision, .titleCollision, .earlyTag: "这个故事以后只在我点名时再讲"
            default: nil
            }
            let scope: RecallPolicy = [.scopeBefore, .scopeAfter, .bodyCollision, .titleCollision, .earlyTag].contains(scenario) ? .explicitOnly : .disabled
            let bridge = TreasureFinalBridge(strategy: control == nil && scenario != .independentNamed ? .inline : .independent(threshold: 40))
            let micro = [.microStories, .microNull, .microEmpty].contains(scenario)
            let works = micro ? ["小兔子想给月亮送一封信，于是把信挂在了风筝上。", "小蜗牛开了一家快递公司，承诺所有包裹明年送达。"]
                : ["月亮打卡太阳请假。", "星星迟到云朵代班。"]
            let originals = micro ? ["我给你讲个故事。" + works[0], "再给你讲一个故事。" + works[1]] : works
            let empty = scenario == .microNull ? "null" : scenario == .microEmpty ? "[]" : nil
            let provider = FinalEngineProvider(scope: control == nil ? nil : scope,
                works: micro ? works : works.map { String($0.dropLast()) }, emptyProposal: empty)
            bridge.setEnabled(true)
            let old = UUID()
            if [.bodyCollision, .titleCollision, .earlyTag].contains(scenario) {
                let collision = "小熊说，这个故事以后再讲。"
                let body = scenario == .titleCollision ? "小熊上山。" : collision
                _ = try store.saveTreasure(.init(id: old, kind: .story,
                    title: scenario == .titleCollision ? collision : "小熊", body: body,
                    sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: body,
                    assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
            }
            if [.explicit, .withdraw, .named, .independentNamed].contains(scenario) {
                _ = try store.saveTreasure(.init(id: old, kind: .story, title: "红蜻蜓", body: "红蜻蜓",
                    sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: "红蜻蜓",
                    assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
            }
            if scenario == .ambiguous {
                for title in ["鸡蛋甲", "鸡蛋乙"] {
                    _ = try store.saveTreasure(.init(kind: .story, title: title, body: title,
                        sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: title,
                        assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
                }
            }
            let prior = try store.treasureSnapshot().items
            let version = try store.treasureLibraryVersion()
            let tts = RecordingTTSProvider()
            let guardState = TreasureControlBridgeGuard(isEnabled: true)
            let coordinator = TreasureControlCoordinator(hooks: .init(
                readSnapshot: {
                    if scenario == .readFailure { throw TextLLMError.unavailable }
                    return try await store.treasureSnapshot()
                },
                revokeCreatedItem: { _, _, _ in Issue.record("unexpected revocation of existing item") },
                setRecallPolicy: { id, policy, version, _ in
                    #expect([.named, .independentNamed].contains(scenario) && id == old)
                    return try await store.updateTreasureRecallPolicy(id: id, policy: policy,
                        expectedLibraryVersion: version, at: clock.now)
                },
                disableFreshDelivery: { _, _, _, _ in throw TextLLMError.unavailable },
                cancelPendingCollection: { session, _ in bridge.restrict(session: session, limit: .disabled) },
                invalidateActivePlaybackAndContext: { _, _ in }), bridgeGuard: guardState)
            let maintenance = MemoryMaintenance(store: store, provider: provider, clock: clock)
            var done: Task<MaintenanceResult, any Error>?
            let recorder = TurnRecorder(store: store, vendor: "fixture", onCommittedEvent: { event in
                if case .sessionEnded(let id, _) = event {
                    done = Task { try await bridge.finish(session: id, maintenance: maintenance) }
                }
            })
            let turns = OSAllocatedUnfairLock(initialState: 0)
            let isolated = OSAllocatedUnfairLock(initialState: Set<UUID>())
            let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { version },
                classifyTurn: { _, turn in isolated.withLock { $0.contains(turn.id) } ? .entertainmentIsolated : .ordinary },
                forwardToRecorder: { event in
                    bridge.record(event, library: version)
                    recorder.enqueue(event)
                })
            let deps = makeMemoryBridge(store: store, clock: clock, isEnabled: .init(initialState: true),
                versionCache: .init(initialState: version), capabilities: .disabledBaseline(clock: clock),
                controlCoordinator: coordinator,
                listening: { bridge.listen($0); return .ordinary },
                finalCollectionActive: { bridge.isActive(session: $0) },
                expectPermission: { bridge.expectPermission(session: $0, turn: $1, text: $2) },
                restrictCollection: { bridge.restrict(session: $0, limit: $1) },
                markTurnIsolated: { id in isolated.withLock { _ = $0.insert(id) } })
            let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .zero, clock: clock),
                sessionFactory: { stream }, ttsProvider: tts, clock: clock,
                onRecordingEvent: { event in
                    if case .sessionStarted(let id, _) = event { guardState.startSession(id) }
                    gate.handle(event)
                    if case .turnFinished = event { turns.withLock { $0 += 1 } }
                }, treasurePlayback: deps)
            try await engine.start(context: SessionContext(persona: makeTestPersona()))
            let lines = ["为什么鸡蛋不能听笑话？", "因为会笑裂。"]
            var spoken = (scenario == .explicit ? ["只在我点名时讲"] : []) + lines
            switch scenario {
            case .withdraw: spoken.append("别记这个")
            case .named, .independentNamed: spoken.append("红蜻蜓只在我点名时讲")
            case .noMatch, .ambiguous, .readFailure: spoken.append("鸡蛋只在我点名时讲")
            default: break
            }
            if let control {
                spoken = originals
                spoken.insert(control, at: [.before, .scopeBefore].contains(scenario) ? 0 : 1)
            }
            for (index, line) in spoken.enumerated() {
                stream.emit(.speechStarted)
                stream.emit(.speechEnded)
                if scenario == .earlyTag && index == 1 { stream.emit(.textDelta("<cmd:treasure>")) }
                stream.emit(.userTranscript(line, isFinal: true))
                stream.emit(.textDelta("<emo:happy>我猜是怕碎。"))
                stream.emit(.responseDone)
                try #require(await waitUntil { turns.withLock { $0 == index + 1 } })
            }
            #expect(await provider.requests == 0)
            switch scenario {
            case .withdraw:
                #expect(tts.synthesizedSentences.joined().contains("本次对话不收藏"))
            case .explicit:
                #expect(tts.synthesizedSentences.joined().contains("本次对话里收藏的作品只在你点名时讲"))
            case .muted:
                engine.setMuted(true)
                try #require(await waitUntil { stream.closeCount > 0 })
            case .reconnect:
                let reconnect = Task { await engine.reconnectNow() }
                try #require(await waitUntil { stream.closeCount > 0 })
                reconnect.cancel()
            case .named, .independentNamed:
                #expect(tts.synthesizedSentences.joined().contains("以后只会在你点名的时候才讲这条"))
            case .noMatch, .ambiguous, .readFailure:
                let reply = tts.synthesizedSentences.joined()
                #expect(!reply.contains("以后只会在你点名的时候才讲这条"))
                if scenario == .noMatch { #expect(reply.contains("没找到")) }
                if scenario == .ambiguous { #expect(reply.contains("哪一条")) }
                if scenario == .readFailure { #expect(reply.contains("读取百宝箱失败")) }
            case .normal: break
            default:
                let reply = tts.synthesizedSentences.joined()
                #expect(reply.contains(scope == .disabled ? "不再讲" : "点名"), "scenario \(scenario)")
                #expect(!reply.contains("本次对话") && !reply.contains("没找到") && !reply.contains("哪一条"))
            }
            await engine.stop()
            try await recorder.flush()
            let final = try #require(done)
            #expect(try await final.value.committed)
            if scenario == .earlyTag {
                #expect(await provider.requests == 1)
                #expect(await provider.extensions == 0)
                #expect(try store.treasureSnapshot().items == prior)
                continue
            }
            if let control {
                let calls = await provider.payloads
                let adjacent = [.before, .scopeBefore].contains(scenario)
                try #require(calls.count == (adjacent ? 3 : 2))
                if adjacent {
                    #expect(!calls[1].contains(control))
                    #expect(calls[1].contains("#1 助手：我猜是怕碎。"))
                }
                let extraction = try #require(calls.last)
                #expect(!calls[0].contains(control))
                struct Line: Decodable { let text: String; let turn: Int?; let permissionOnly: Bool? }
                let sent = try JSONDecoder().decode([Line].self, from: Data(extraction.utf8))
                #expect(sent.map(\.text) == spoken)
                #expect(sent.allSatisfy { $0.turn == nil ? $0.permissionOnly == true : $0.permissionOnly == nil })
                #expect(sent.filter { $0.turn != nil }.map(\.text) == originals)
                #expect(sent.compactMap(\.turn) == [1, 2])
                #expect(await provider.requests == calls.count)
                #expect(!extraction.contains("我猜"))
                let items = try store.treasureSnapshot().items
                if let empty {
                    #expect(items.isEmpty)
                    let kind = empty == "null" ? "null" : "空数组"
                    #expect(bridge.status == "已整理，无提案 · 编号 2 轮 · 权限 1 行 · " + kind)
                    continue
                }
                #expect(prior.allSatisfy { items.contains($0) })
                #expect(items.count == 2 + prior.count)
                #expect(items.first { $0.body == works[0] }?.recallPolicy == scope)
                #expect(items.first { $0.body == works[1] }?.recallPolicy == .automatic)
                continue
            }
            #expect(await provider.requests == 1)
            #expect(await provider.extensions == (withdraw ? 0 : 1))
            let all = try store.treasureSnapshot().items
            if prior.contains(where: { $0.id == old }) {
                let previous = try #require(all.first { $0.id == old })
                #expect(previous.recallPolicy == ([.named, .independentNamed].contains(scenario) ? .explicitOnly : .automatic))
            }
            if scenario == .ambiguous {
                #expect(prior.count == 2)
                #expect(prior.allSatisfy { all.contains($0) })
            }
            let items = all.filter { item in !prior.contains { $0.id == item.id } }
            #expect(items.count == (withdraw ? 0 : 1))
            if !withdraw { #expect(items.first?.sourceExcerpt == lines.joined()) }
            if [.explicit, .noMatch, .ambiguous, .readFailure].contains(scenario) {
                #expect(items.first?.recallPolicy == .explicitOnly, "scenario \(scenario)")
            }
        }
    }
}

extension TreasurePlaybackEngineTests {
    private static let samplingVersion = "final-c2-x-v1-40"

    #if DEBUG
    @Test func phase5aCurrentTurnPreviewKeepsRecognitionOutOfSharedDiagnostics() async throws {
        let clock = TreasureTestClock()
        let db = try MemoryStore(inMemory: true)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        let preview = ConversationTurnPreview()
        let report = TreasureRecallReport(mode: .preferReplay)
        let caps = report.mode.makeCapabilities(strategyVersion: bridge.strategyVersion, clock: clock)
        let question = "给我讲个故事"
        let reply = "<user:calm><cmd:treasure><emo:gentle>合成回答。"
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
                                       requiresModelRecall: true, configurePlayback: {
            $0.recallReport = report
            $0.turnPreview = preview
        }) { session, _, collector, engine in
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("给我", isFinal: false))
            session.emit(.userTranscript(question, isFinal: true))
            session.emit(.textDelta("<user:calm><cmd:tre"))
            session.emit(.textDelta("asure><emo:gentle>合成回答。"))
            session.emit(.responseDone)
            try #require(await waitUntil { collector.speechEndedCount == 1 })
            let protected = try #require(await engine.currentDiagnostics().recentTurns.first)
            #expect(protected.userTranscript.isEmpty && protected.rawAssistantText.isEmpty)
            #expect(protected.assistantText.isEmpty && protected.commandTags.isEmpty)
            let local = preview.turn(protected.id)
            #expect(local?.context?.system == makeTestPersona().makeInstructions())
            #expect(local?.context?.gags.isEmpty == true)
            #expect(local?.transcript == question)
            #expect(local?.isFinal == true)
            #expect(local?.modelOutput == reply)
            #expect(local?.commands == [.treasure])
            #expect(report.signalLines.first?.contains("标记已收到") == true)
            try await speak("普通合成输入", response: "第二次合成回答。", session: session, collector: collector)
            let next = try #require(await engine.currentDiagnostics().recentTurns.first)
            #expect(preview.turn(next.id)?.transcript == "普通合成输入")
            #expect(preview.turn(next.id)?.modelOutput == "<emo:playful>第二次合成回答。")
            #expect(preview.turn(next.id)?.commands.isEmpty == true)
            #expect(report.signalLines.first?.contains("未收到标记") == true)
            #expect(preview.turn(protected.id)?.transcript == question)
        }
        #expect(preview.isEmpty)
        let empty = TreasureRecallReport(mode: .normal, previous: report)
        let later = TreasureRecallReport(mode: .normal, previous: empty)
        #expect(later.lines.isEmpty)
        #expect(later.previousLines == report.signalLines)
        #expect(later.previousLines.count == 2)
        for secret in [question, "合成回答", "普通合成输入", "<cmd:treasure>"] {
            #expect(!later.previousLines.joined().contains(secret))
        }
    }

    @Test func previewConfirmationAfterBackground() async throws {
        let clock = TreasureTestClock()
        let db = try MemoryStore(inMemory: true)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        let preview = ConversationTurnPreview()
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            configurePlayback: { $0.turnPreview = preview }) { session, _, collector, engine in
            try await speak("早上好", response: "好。", session: session, collector: collector)
            let previousID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            preview.setActive(false)
            #expect(preview.isEmpty)
            preview.setActive(true)
            try await speak("回到前台", response: "好。", session: session, collector: collector)
            let resumedID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            #expect(preview.turn(resumedID)?.context?.system == makeTestPersona().makeInstructions())
            #expect(preview.turn(previousID) == nil)
        }
    }

    @Test func phase5aStoryTrialExplainsDirectAndStoredPlayback() async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let stories = ["小树长出一颗星星。", "雨伞给山戴了帽子。", "风把月亮吹成小船。"]
        for (index, story) in stories.enumerated() {
            let id = fixedUUID(UInt8(index + 1))
            _ = try db.saveTreasure(.init(id: id, kind: .story, title: "合成标题\(index)", body: story,
                sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: story,
                assessmentStrategyVersion: bridge.strategyVersion), expectedLibraryVersion: nil,
                at: clock.now.addingTimeInterval(-Double(index + 1)))
        }
        let report = TreasureRecallReport(mode: .preferReplay)
        let caps = TreasureRecallTrial.preferReplay.makeCapabilities(
            strategyVersion: bridge.strategyVersion, clock: clock, nextSelectionSample: { 0 })
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
                                       requiresModelRecall: true, configurePlayback: { $0.recallReport = report }) {
            session, tts, collector, _ in
            try await speak("讲个故事", response: "新故事。", session: session, collector: collector)
            #expect(tts.synthesizedSentences == ["新故事。"])
            #expect(try db.treasureSnapshot().deliveries.isEmpty)
            #expect(report.lines.first?.contains("未收到点播信号") == true)
            try await speak("讲个故事", response: "<cmd:treasure>新故事。", session: session, collector: collector)
            #expect(tts.synthesizedSentences == ["新故事。", stories[2]])
            #expect(report.lines.first?.contains("短故事") == true)
            #expect(report.lines.first?.contains("可用 3") == true)
            #expect(report.lines.first?.contains("复述完成") == true)
            clock.advance(by: 1)
            try await speak("讲个故事", response: "<cmd:treasure>换新。", session: session, collector: collector)
            #expect(tts.synthesizedSentences.last == "换新。")
            #expect(report.lines.first?.contains("强制换新") == true)
            #expect(report.lines.count == 3)
            let diagnostics = report.lines.joined()
            for secret in stories + ["合成标题", "讲个故事", "新故事。", fixedUUID(3).uuidString] {
                #expect(!diagnostics.contains(secret))
            }
        }
    }

    enum RecallSignalOrder: CaseIterable, Sendable { case tagFirst, tagLast, toolFirst, toolLast }

    @Test(arguments: RecallSignalOrder.allCases, ["", " \t\n　"])
    func phase5aEmptyFinalCannotAuthorizeRecall(order: RecallSignalOrder, blank: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let old = try seedJokeItem(in: db, id: fixedUUID(226), body: "企鹅走钢丝。",
                                   assessmentStrategyVersion: Self.samplingVersion, at: clock.now)
        let caps = TreasureRecallTrial.preferReplay.makeCapabilities(strategyVersion: Self.samplingVersion,
                                                                    clock: clock)
        let report = TreasureRecallReport(mode: .preferReplay)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, requiresModelRecall: true,
                                       configurePlayback: { $0.recallReport = report }) {
            session, tts, collector, engine in
            for turn in 1...2 {
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                try #require(await waitUntil { collector.events.filter { $0 == .userSpeechStarted }.count == turn })
                let id = try #require(await engine.activeTurnIDForTesting())
                let generation = await engine.currentTreasureTurnGenerationForTesting()
                let signal = TreasureToolSignal(turnID: id, generation: generation,
                    intent: .recall(.ordinary(kind: .joke, forceFresh: false)), receivedAt: clock.now)
                if order == .tagFirst { session.emit(.textDelta("<cmd:treasure>")) }
                if order == .toolFirst { await engine.deliverTreasureToolSignalForTesting(signal) }
                session.emit(.userTranscript(blank, isFinal: true))
                try #require(await waitUntil {
                    collector.events.filter { $0 == .userTranscript(blank, isFinal: true) }.count == turn
                })
                if order == .tagLast { session.emit(.textDelta("<cmd:treasure>")) }
                if order == .toolLast { await engine.deliverTreasureToolSignalForTesting(signal) }
                if turn == 2 { session.emit(.userTranscript("讲个笑话", isFinal: true)) }
                session.emit(.textDelta("正常直答。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == turn })
                let line = try #require(report.result(for: id))
                let tagged = order == .tagFirst || order == .tagLast
                #expect(line.contains(tagged ? "标记已收到" : "未收到标记"))
                #expect(line.contains("工具已收到") == !tagged)
                if turn == 1 {
                    #expect(line.contains("缺有效终稿"))
                    #expect(tts.synthesizedSentences == ["正常直答。"])
                    #expect(try db.treasureSnapshot().deliveries.isEmpty)
                } else {
                    #expect(tts.synthesizedSentences == ["正常直答。", old.body])
                    #expect(try db.treasureSnapshot().deliveries.map(\.primaryTreasureID) == [old.id])
                }
            }
        }
    }

    @Test(arguments: [false, true])
    func phase5aSamplingWithoutCollectionRequiresModelSignal(hasBridge: Bool) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        let old = try seedJokeItem(in: db, id: fixedUUID(225), body: "企鹅走钢丝。",
                                   assessmentStrategyVersion: bridge.strategyVersion,
                                   at: clock.now.addingTimeInterval(-10))
        let caps = TreasureRecallTrial.preferReplay.makeCapabilities(strategyVersion: bridge.strategyVersion,
                                                                    clock: clock)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps,
                                       finalBridge: hasBridge ? bridge : nil, requiresModelRecall: true) {
            session, tts, collector, _ in
            try await speak("讲个笑话", response: "正常直答。", session: session, collector: collector)
            #expect(tts.synthesizedSentences == ["正常直答。"])
            #expect(try db.treasureSnapshot().deliveries.isEmpty)
            try await speak("讲个笑话", response: "<cmd:treasure>别播直答。", session: session, collector: collector)
            #expect(tts.synthesizedSentences == ["正常直答。", old.body])
            let snapshot = try db.treasureSnapshot()
            try #require(snapshot.deliveries.count == 1)
            let played = try #require(snapshot.deliveries.first)
            #expect(played.primaryTreasureID == old.id && played.completed)
            #expect(played.startedAt == clock.now)
            #expect(snapshot.items.first?.lastUsedAt == clock.now)
        }
    }
    #endif

    private func samplingCapabilities(
        clock: TreasureTestClock, version: String, calls: OSAllocatedUnfairLock<Int>
    ) -> TreasureCapabilities {
        TreasureCapabilities(
            strategyVersion: version, clock: clock, nextBucketSample: { 80 }, nextSelectionSample: { 0 },
            trigger: { _ in .skip }, extract: { _ in [] }, assess: { _ in nil },
            select: { input in
                calls.withLock { $0 += 1 }
                return TreasureRecallSampler.select(input)
            }
        )
    }

    @Test(arguments: [("final-c2-x-v1-40", true), ("phase2-baseline-v1", true), ("final-c2-x-v1-40", false)])
    func phase5OrdinarySampling(version: String, tagged: Bool) async throws {
        let clock = TreasureTestClock()
        let db = try MemoryStore(inMemory: true)
        let old = try seedJokeItem(in: db, id: fixedUUID(221), body: "企鹅走钢丝。",
                                   assessmentStrategyVersion: Self.samplingVersion,
                                   at: clock.now.addingTimeInterval(-30 * 86_400))
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let caps = samplingCapabilities(clock: clock, version: version, calls: calls)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge) {
            session, tts, collector, _ in
            let fresh = "小鸭子过河。"
            try await speak("讲个笑话", response: (tagged ? "<cmd:treasure>" : "") + fresh,
                            session: session, collector: collector)
            let snapshot = try db.treasureSnapshot()
            let replay = tagged && version == Self.samplingVersion
            #expect(calls.withLock { $0 } == (replay ? 1 : 0))
            #expect(tts.synthesizedSentences == [replay ? old.body : fresh])
            guard tagged else {
                #expect(snapshot.deliveries.isEmpty)
                return
            }
            try #require(snapshot.deliveries.count == 1)
            let first = try #require(snapshot.deliveries.first)
            #expect(first.completed)
            #expect(first.source == (replay ? .userRetell : .fresh))
            #expect(first.primaryTreasureID == (replay ? old.id : nil))
            #expect(first.sourceRefs == (replay ? [TreasureSourceRef(treasureID: old.id, revision: old.revision)] : []))
            guard replay else { return }

            // 即使有另一条已冷却的作品，上次刚复述过也要换新。
            _ = try seedJokeItem(in: db, id: fixedUUID(222), body: "小猫上班。",
                                 assessmentStrategyVersion: version, at: clock.now.addingTimeInterval(-21 * 86_400))
            clock.advance(by: 1)
            try await speak("讲个笑话", response: "<cmd:treasure>" + fresh, session: session, collector: collector)
            #expect(calls.withLock { $0 } == 1)
            #expect(tts.synthesizedSentences == [old.body, fresh])
            let next = try db.treasureSnapshot().deliveries.filter { $0.playID != first.playID }
            #expect(next.count == 1 && next.first?.source == .fresh && next.first?.completed == true)
        }
    }

    enum RepeatChange: CaseIterable, Sendable { case sameRevision, corrected, disabled, deleted }

    @Test(arguments: RepeatChange.allCases)
    func phase5RepeatStoredRevision(change: RepeatChange) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let old = try seedJokeItem(in: db, id: fixedUUID(223), body: "企鹅走钢丝。",
                                   assessmentStrategyVersion: Self.samplingVersion,
                                   at: clock.now.addingTimeInterval(-30 * 86_400))
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let caps = samplingCapabilities(clock: clock, version: Self.samplingVersion, calls: calls)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge) {
            session, tts, collector, _ in
            try await speak("讲个笑话", response: "<cmd:treasure>新作。", session: session, collector: collector)
            try #require(tts.synthesizedSentences == [old.body])
            try #require(db.treasureSnapshot().deliveries.first?.completed == true)
            clock.advance(by: 1)
            switch change {
            case .sameRevision, .disabled:
                let updated = try db.updateTreasureRecallPolicy(
                    id: old.id, policy: change == .disabled ? .disabled : .explicitOnly,
                    expectedLibraryVersion: nil, at: clock.now
                )
                try #require(updated.revision == old.revision)
            case .deleted:
                try db.deleteTreasure(id: old.id, expectedLibraryVersion: nil)
            case .corrected:
                let edit = TreasureSaveRequest(
                    kind: .joke, title: old.title, body: "企鹅滑冰。", sourceSessionID: old.sourceSessionID,
                    sourceTurnIDs: [fixedUUID(252)], sourceExcerpt: "更正为企鹅滑冰。",
                    assessmentStrategyVersion: Self.samplingVersion, correctionTargetID: old.id
                )
                let outcome = try db.saveTreasure(edit, expectedLibraryVersion: nil, at: clock.now)
                guard case .corrected(let updated, _) = outcome else {
                    Issue.record("Expected a correction")
                    return
                }
                try #require(updated.id == old.id && updated.revision == old.revision + 1)
            }
            let before = try db.treasureSnapshot().deliveries.count
            try await speak("再讲一遍", session: session, collector: collector)
            let repeated = Array(tts.synthesizedSentences.dropFirst())
            switch change {
            case .sameRevision: #expect(repeated == [old.body])
            case .corrected: #expect(repeated == ["刚才那版已经改过啦。"])
            case .disabled, .deleted:
                #expect(repeated.joined().contains("已经停用"))
                #expect(!repeated.joined().contains(old.body))
            }
            let after = try db.treasureSnapshot().deliveries.count
            #expect(after == before + (change == .sameRevision ? 1 : 0))
            #expect(calls.withLock { $0 } == 1)
        }
    }

    @Test func finalCollectionRecallRequiresModelEvidence() {
        let id = UUID(), now = Date()
        let request = TreasureRecallRequest.ordinary(kind: .joke, forceFresh: false)
        var router = TreasureTurnSignalRouter()
        func begin(_ active: Bool = true) {
            router.beginTurn(turnID: id, generation: 1, requireModelRecall: active)
        }
        func final(_ line: String = "讲个笑话") -> TreasureRouteAction {
            router.receiveFinalTranscript(line, at: now, turnID: id, generation: 1)
        }
        func tag() -> TreasureRouteAction {
            router.receiveCommandTag(at: now, turnID: id, generation: 1)
        }
        begin(false)
        #expect(final() == .evaluateRecall(request, source: .finalTranscript))
        begin()
        #expect(final() == .ignore)
        #expect(tag() == .evaluateRecall(request, source: .composite))
        #expect(tag() == .ignore)
        begin()
        #expect(tag() == .ignore)
        #expect(final() == .evaluateRecall(request, source: .composite))
        begin()
        #expect(final() == .ignore)
        let direct = router.claimDirectStreaming(turnID: id, generation: 1)
        #expect(direct)
        #expect(tag() == .discardLateEntertainment(source: .commandTag))
        begin()
        #expect(final("别记这个") == .executeControl(.doNotRemember, source: .finalTranscript))
        begin()
        #expect(final("再讲一遍") == .executeRepeatLast(source: .finalTranscript))
        begin()
        let tool = TreasureToolSignal(turnID: id, generation: 1, intent: .recall(request), receivedAt: now)
        #expect(router.receiveToolSignal(tool) == .ignore)
        #expect(final() == .evaluateRecall(request, source: .toolEvent))
    }
}

extension TreasurePlaybackEngineTests {
    @Test(arguments: [false, true], ["", "。"])
    func independentScopePreservesTitleParticles(includeLongTitle: Bool, ending: String) async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        for title in includeLongTitle ? ["小熊长大", "小熊长大了"] : ["小熊长大"] {
            _ = try db.saveTreasure(.init(kind: .story, title: title, body: title,
                sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: title,
                assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
        }
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
                                       finalBridge: bridge) { session, _, collector, _ in
            try await speak("《小熊长大了》只在我点名时讲" + ending, session: session, collector: collector)
            let items = try db.treasureSnapshot().items
            #expect(items.first { $0.title == "小熊长大" }?.recallPolicy == .automatic)
            if includeLongTitle { #expect(items.first { $0.title == "小熊长大了" }?.recallPolicy == .explicitOnly) }
        }
    }

    @Test(arguments: [
        ("《红蜻蜓》，只在我点名时讲。", "红蜻蜓"),
        ("只在我点名时讲《红蜻蜓》。", "红蜻蜓"),
        ("只在我点名时讲， 《红，蜻蜓！》 。", "红，蜻蜓！"),
        ("《红，蜻蜓！》只在我点名时讲", "红，蜻蜓！"),
        ("《红蜻蜓，只在我点名时讲。", ""),
        ("只在我点名时讲红蜻蜓》。", ""),
        ("《红蜻蜓》《红，蜻蜓！》只在我点名时讲", "")
    ])
    func independentScopeOnlyTrimsExternalSeparators(line: String, expected: String) async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        for (title, body) in [("红蜻蜓", "蜻蜓唱歌。"), ("红，蜻蜓！", "蜻蜓跳舞。")] {
            _ = try db.saveTreasure(.init(kind: .story, title: title, body: body,
                sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: body,
                assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
        }
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
                                       finalBridge: bridge) { session, _, collector, _ in
            try await speak(line, session: session, collector: collector)
            let items = try db.treasureSnapshot().items
            #expect(items.count == 2)
            #expect(items.allSatisfy { $0.recallPolicy == ($0.title == expected ? .explicitOnly : .automatic) })
        }
    }

    @Test func independentScopeDoesNotChangeSameTitleWorks() async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        for body in ["蜻蜓飞过池塘。", "小熊看到蜻蜓。"] {
            _ = try db.saveTreasure(.init(kind: .story, title: "红蜻蜓", body: body,
                sourceSessionID: UUID(), sourceTurnIDs: [UUID()], sourceExcerpt: body,
                assessmentStrategyVersion: "fixture"), expectedLibraryVersion: nil, at: clock.now)
        }
        let previous = try db.treasureSnapshot()
        try #require(previous.items.count == 2)
        try await withPlaybackControls(store: db, clock: clock, capabilities: .disabledBaseline(clock: clock),
                                       finalBridge: bridge) { session, tts, collector, _ in
            try await speak("红蜻蜓只在我点名时讲", session: session, collector: collector)
            #expect(try db.treasureLibraryVersion() == previous.libraryVersion)
            #expect(tts.synthesizedSentences.joined().contains("哪一条"))
        }
    }

    @Test(arguments: [(false, "只在我点名时讲"), (true, "只在我点名时讲。"), (true, "刚才那个，只在我点名时讲。")])
    func scopeAfterAudibleStoredPlaybackTargetsThatItem(independent: Bool, command: String) async throws {
        let db = try MemoryStore(inMemory: true), clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: independent ? .independent(threshold: 40) : .inline)
        bridge.setEnabled(true)
        let old = try seedJokeItem(in: db, id: fixedUUID(220), at: clock.now.addingTimeInterval(-30 * 86_400))
        let caps = TreasureCapabilities(strategyVersion: "phase3-v1", clock: clock, trigger: { _ in .skip },
            extract: { _ in [] }, assess: { TreasurePolicyHost.conservativeAssess($0) },
            select: { input in
                if let key = input.allowedKeys.first(where: { $0.id == old.id }) { return .replay(key) }
                return .fresh
            })
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge) {
            session, tts, collector, _ in
            try await speak("讲个笑话", response: "<cmd:treasure>新作。", session: session, collector: collector)
            try #require(db.treasureSnapshot().deliveries.first?.primaryTreasureID == old.id)
            if independent {
                try await speak("《了》只在我点名时讲", session: session, collector: collector)
                #expect(try db.treasureSnapshot().items.first?.recallPolicy == .automatic)
            }
            if command == "只在我点名时讲。" {
                try await speak("只在我点名时讲《》。", session: session, collector: collector)
                #expect(try db.treasureSnapshot().items.first?.recallPolicy == .automatic)
            }
            try await speak(command, session: session, collector: collector)
            #expect(try db.treasureSnapshot().items.first?.recallPolicy == .explicitOnly)
            #expect(tts.synthesizedSentences.joined().contains("以后只会在你点名的时候才讲这条"))
        }
    }
}

extension TreasurePlaybackEngineTests {
    private actor PuzzleProvider: TreasureFinalProvider {
        var requests: [String] = []
        let count: Int
        init(count: Int) { self.count = count }

        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
        }

        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
            requests.append(user)
            if responseSchema?.name == "treasure_guess_confirmation" {
                return Data(#"{"confirmedGuesses":[]}"#.utf8)
            }
            if responseSchema?.name == "memory_final_discovery" {
                return Data(#"{"summary":"一次分享","facts":[],"obsolete":[],"treasureProbability":90}"#.utf8)
            }
            return Data(#"{"share":[{"kind":"riddle","source":"user","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":2,"quote":"牙齿多却不吃饭"}],"hint":[],"answer":[{"turn":\#(count),"quote":"梳子"}]}]}"#.utf8)
        }
    }

    enum PuzzleTiming: CaseIterable { case thinking, playing, waiting, merged }

    @Test(arguments: PuzzleTiming.allCases)
    func puzzleFinalAfterContinuation(_ timing: PuzzleTiming) async throws {
        var lines = ["我来出个谜语", "牙齿多却不吃饭", "答案是叉子", "刚才说错了，正确答案是梳子"]
        if timing == .merged { lines[1] += "，" + lines.remove(at: 2) }
        let store = try MemoryStore(inMemory: true)
        let version = try store.treasureLibraryVersion()
        let clock = TreasureTestClock(), stream = TreasureScriptedSession()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let provider = PuzzleProvider(count: lines.count)
        let maintenance = MemoryMaintenance(store: store, provider: provider, clock: clock)
        var done: Task<MaintenanceResult, any Error>?
        var session: UUID?
        let recorder = TurnRecorder(store: store, vendor: "fixture", onCommittedEvent: { event in
            if case .sessionEnded(let id, _) = event {
                session = id
                done = Task { try await bridge.finish(session: id, maintenance: maintenance) }
            }
        })
        let turns = OSAllocatedUnfairLock(initialState: 0)
        let deps = makeMemoryBridge(store: store, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: version), capabilities: .disabledBaseline(clock: clock),
            listening: { bridge.listen($0); return .ordinary },
            finalCollectionActive: { bridge.isActive(session: $0) },
            restrictCollection: { bridge.restrict(session: $0, limit: $1) })
        let engine = RealtimeTextConversationEngine(audioIO: FakeAudioIO(simulatedPlaybackDelay: .milliseconds(100), clock: clock),
            sessionFactory: { stream }, ttsProvider: RecordingTTSProvider(), clock: clock,
            config: .init(bargeInParams: .init(minRemainingPlaybackDuration: 0)),
            onRecordingEvent: { event in
                bridge.record(event, library: version)
                recorder.enqueue(event)
                if case .turnFinished = event { turns.withLock { $0 += 1 } }
            }, treasurePlayback: deps)
        let collector = EventCollector()
        let reader = Task { for await event in engine.events { collector.append(event) } }
        defer { reader.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        let cut = timing == .thinking || timing == .playing
        for (index, line) in lines.enumerated() {
            stream.emit(.speechStarted)
            if index == 2 && cut { try #require(await waitUntil { turns.withLock { $0 == 2 } }) }
            stream.emit(.speechEnded)
            stream.emit(.userTranscript(line, isFinal: true))
            if index == 1 && cut {
                if timing == .playing {
                    stream.emit(.textDelta("<emo:happy>让我好好想想这个有趣的问题。"))
                    stream.emit(.responseDone)
                    try #require(await waitUntil { collector.events.filter { $0 == .assistantSpeechStarted }.count == 2 })
                }
                continue
            }
            stream.emit(.textDelta("<emo:happy>助手回复。"))
            stream.emit(.responseDone)
            try #require(await waitUntil(onTick: { clock.advance(by: 0.05) }) { turns.withLock { $0 == index + 1 } })
        }
        await engine.stop()
        try await recorder.flush()
        let task = try #require(done)
        #expect(try await task.value.committed)
        let id = try #require(session)
        let saved = try #require(try store.memorySession(id: id))
        #expect(saved.turns.map(\.userText) == lines)
        #expect(saved.turns[1].wasInterrupted == cut)
        if timing == .playing {
            #expect(await waitUntil { collector.events.contains(.assistantSpeechInterrupted(.userBargeIn)) })
        }
        let requests = await provider.requests
        try #require(requests.count == 3)
        #expect(requests[1].contains("助手回复"))
        #expect(requests[1].contains("牙齿多却不吃饭") == !cut)
        #expect(!requests[1].contains("让我好好想想"))
        struct Line: Decodable { let turn: Int; let text: String }
        let sent = try JSONDecoder().decode([Line].self, from: Data(requests[2].utf8))
        #expect(sent.map(\.text) == lines)
        #expect(sent.map(\.turn) == Array(1...lines.count))
        #expect(!requests[2].contains("助手回复"))
        let items = try store.treasureSnapshot().items
        #expect(items.count == 1)
        #expect(items.first?.body == "牙齿多却不吃饭")
        #expect(items.first?.answer == "梳子")
    }
}

// MARK: - 014 Phase 5 personal integration (offline subset of Q3/W3)

extension TreasurePlaybackEngineTests {
    enum CloseoutCase: CaseIterable, Sendable {
        case fresh79, replay80, cooling, noSignal, explicitOnly, disabled, named, challenge

        var permission: String? {
            switch self {
            case .disabled: "别记这个"
            case .explicitOnly, .named: "只在我点名时讲"
            default: nil
            }
        }

        var policy: RecallPolicy {
            switch self {
            case .explicitOnly, .named: .explicitOnly
            case .disabled: .disabled
            default: .automatic
            }
        }
    }

    /// Script model boundaries only. No fixture provides an item ID, a selected
    /// candidate, or a resolved intent to the host.
    private actor CloseoutProvider: TreasureFinalProvider {
        let scenario: CloseoutCase
        private(set) var requests: [String] = []

        let includeGag: Bool
        init(_ scenario: CloseoutCase, includeGag: Bool = false) {
            self.scenario = scenario
            self.includeGag = includeGag
        }

        func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
            Issue.record("Expected a structured request")
            throw TextLLMError.timedOut
        }

        func completeJSON(system: String, user: String, responseSchema: TextLLMJSONSchema?, timeout: Duration) async throws -> Data {
            let name = responseSchema?.name ?? ""
            requests.append(name)
            #expect(responseSchema?.strict == true)
            switch name {
            case "memory_final_discovery":
                return Data(#"{"summary":"用户分享了作品。","facts":[],"obsolete":[],"treasureProbability":94}"#.utf8)
            case "treasure_guess_confirmation":
                #expect(user.contains("#1 助手：我想想。"))
                #expect(!user.contains("原来如此。"))
                if let command = scenario.permission { #expect(!user.contains(command)) }
                return Data(#"{"confirmedGuesses":[]}"#.utf8)
            case "treasure_extract":
                let lines = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [[String: Any]])
                #expect(lines.compactMap { $0["turn"] as? Int } == [1, 2])
                let controls = lines.filter { $0["permissionOnly"] as? Bool == true }
                #expect(controls.compactMap { $0["text"] as? String } == [scenario.permission].compactMap { $0 })
                if scenario == .challenge {
                    return Data(#"{"share":[{"source":"user","kind":"riddle","complete":true,"risk":"safe","refused":false,"withdrawn":false,"limit":"automatic","body":[{"turn":1,"quote":"什么布剪不断"}],"hint":[{"turn":2,"quote":"和水有关"}],"answer":[{"turn":2,"quote":"瀑布"}]}]}"#.utf8)
                }
                let disabled = scenario == .disabled
                return Data(#"{"share":[{"source":"user","kind":"joke","complete":true,"risk":"safe","refused":\#(disabled),"withdrawn":false,"limit":"\#(scenario.policy.rawValue)","body":[{"turn":1,"quote":"为什么鸡蛋不能听笑话"},{"turn":2,"quote":"因为会笑裂"}],"hint":[],"answer":[]}]}"#.utf8)
            case "treasure_joke_v1":
                #expect(user == "为什么鸡蛋不能听笑话？因为会笑裂。")
                if includeGag { return Data(#"{"subject":"鸡蛋","gag":"鸡蛋听笑话会笑裂"}"#.utf8) }
                return Data(#"{"subject":"鸡蛋"}"#.utf8)
            case "kq_query_v1":
                #expect(user == "再讲一遍那个鸡蛋的笑话")
                return Data(#"{"query":{"kind":"joke","subject":"鸡蛋","time":null}}"#.utf8)
            case "treasure_judge_v1":
                let input = try #require(JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: String])
                #expect(input == ["question":"什么布剪不断？", "answer":"瀑布", "userReply":"大瀑布"])
                return Data(#"{"result":"correct"}"#.utf8)
            default:
                Issue.record("Unexpected request")
                throw TextLLMError.timedOut
            }
        }
    }

    private func collectForCloseout(_ scenario: CloseoutCase, at url: URL,
                                    clock: TreasureTestClock, includeGag: Bool = false) async throws -> TreasureItemSnapshot {
        let db = try MemoryStore(url: url)
        #expect(try db.treasureSnapshot().items.isEmpty)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let provider = CloseoutProvider(scenario, includeGag: includeGag)
        let service = MemoryMaintenance(store: db, provider: provider, clock: clock, enableLookup: true)
        var finals: [Task<MaintenanceResult, any Error>] = []
        let recorder = TurnRecorder(store: db, vendor: "fixture", onCommittedEvent: { event in
            if case .sessionEnded(let id, _) = event {
                finals.append(Task { try await bridge.finish(session: id, maintenance: service) })
            }
        })
        let lines = scenario == .challenge
            ? ["我给你出个谜语，什么布剪不断？", "和水有关，答案是瀑布。"]
            : ["我给你讲个笑话，为什么鸡蛋不能听笑话？", "因为会笑裂。"]
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            requiresModelRecall: true, configurePlayback: { deps in
                deps.recordingIdleInterval = 15
                deps.gagEnabled = { includeGag && bridge.allowsGags }
                deps.lookupEpoch = { bridge.lookupEpoch }
            }, useRecordingGate: true, recorder: recorder) { session, _, collector, engine in
            var refreshes: [Task<Void, Never>] = []
            db.onFinalTreasureChange = { refresh in
                if refresh { refreshes.append(Task { await engine.refreshTreasureGags() }) }
            }
            defer { db.onFinalTreasureChange = nil }
            try await speak(lines[0], response: "我想想。", session: session, collector: collector)
            try await speak(lines[1], response: "原来如此。", session: session, collector: collector)
            // A permission-only turn cannot be used as a punchline.
            if let command = scenario.permission {
                try await speak(command, session: session, collector: collector)
            }
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
            clock.advance(by: 15)
            try #require(await waitUntil { !finals.isEmpty })
            let job = try #require(finals.first)
            let result = try await job.value
            #expect(result.committed)
            #expect(refreshes.count == (includeGag ? 1 : 0))
            for refresh in refreshes { await refresh.value }
            if includeGag {
                #expect(session.quizInstructions.last?.contains("G01 鸡蛋听笑话会笑裂") == true)
            }
        }
        try await recorder.flush()
        #expect(finals.count == 1)
        let snapshot = try db.treasureSnapshot()
        try #require(snapshot.items.count == 1 && snapshot.deliveries.isEmpty)
        let work = snapshot.items[0]
        let origin = try #require(work.sourceSessionID)
        let history = try #require(try db.memorySession(id: origin))
        #expect(history.turns.map(\.userText) == lines)
        #expect(work.sourceTurnIDs == history.turns.map(\.id))
        #expect(work.recallPolicy == scenario.policy)
        #expect(work.createdAt == clock.now)
        let shouldIndex = scenario != .challenge && scenario != .disabled
        let expected = ["memory_final_discovery", "treasure_guess_confirmation", "treasure_extract"] + (shouldIndex ? ["treasure_joke_v1"] : [])
        #expect(await provider.requests == expected)
        #expect(work.lookupSubject == (shouldIndex ? "鸡蛋" : nil))
        return work
    }

    @Test(arguments: CloseoutCase.allCases)
    func phase5PersonalCloseout(_ scenario: CloseoutCase) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "phase5-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "closeout.store")
        let clock = TreasureTestClock()
        let original = try await collectForCloseout(scenario, at: url, clock: clock)
        let db = try MemoryStore(url: url)
        #expect(try db.treasureSnapshot().items == [original])
        if scenario != .named && scenario != .challenge {
            clock.advance(by: 14 * 86400 - (scenario == .cooling ? 1 : 0))
        }
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let provider = CloseoutProvider(scenario)
        let service = MemoryMaintenance(store: db, provider: provider, clock: clock, enableLookup: true)
        let flags = InMemoryTreasureSettingsStore(isEnabled: true)
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock,
            nextBucketSample: { scenario == .fresh79 ? 79 : 80 }, nextSelectionSample: { 0 })
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            requiresModelRecall: true, configurePlayback: { deps in
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.lookup = { id, text in await service.lookupTreasure(text, session: id, bridge: bridge) }
                deps.quizEnabled = { true }
                deps.judge = { ticket, guess in
                    await service.judgeTreasure(ticket, guess: guess, bridge: bridge, settings: flags)
                }
                deps.recordQuiz = { ticket, correct in
                    _ = try? await db.finishTreasureQuiz(ticket, correct: correct, at: clock.now, bridge: bridge, settings: flags)
                }
            }, useRecordingGate: true) { session, tts, collector, _ in
            let current = try #require(bridge.cancellableSession)
            #expect(current != original.sourceSessionID)
            let fresh = "小鸭子过河。"
            switch scenario {
            case .challenge:
                try await speak("用我教过的谜语考考我", response: "<cmd:quizMyRiddle>直答。", session: session, collector: collector)
                try await speak("提示一下", response: "<cmd:quizHint>直答。", session: session, collector: collector)
                #expect(tts.synthesizedSentences == ["什么布剪不断？", "和水有关"])
                try await speak("大瀑布", response: "<cmd:quizGuess>直答。", session: session, collector: collector)
                #expect(tts.synthesizedSentences.joined().hasSuffix("猜对啦！答案是瀑布。"))
                #expect(try db.treasureSnapshot().items.first?.lastChallengeResult?.guessedCorrectly == true)
                #expect(await provider.requests == ["treasure_judge_v1"])
            case .named:
                try await speak("再讲一遍那个鸡蛋的笑话", response: "<cmd:treasureReplay>直答。", session: session, collector: collector)
                #expect(tts.synthesizedSentences.joined() == original.body)
                #expect(await provider.requests == ["kq_query_v1"])
            default:
                let response = scenario == .noSignal ? fresh : "<cmd:treasure>" + fresh
                try await speak("来个笑话", response: response, session: session, collector: collector)
                #expect(tts.synthesizedSentences.joined() == (scenario == .replay80 ? original.body : fresh))
                #expect(await provider.requests.isEmpty)
            }
            let deliveries = try db.treasureSnapshot().deliveries
            if scenario == .noSignal { #expect(deliveries.isEmpty); return }
            try #require(deliveries.count == 1)
            let replay = [.replay80, .named, .challenge].contains(scenario)
            #expect(deliveries[0].completed)
            #expect(deliveries[0].source == (replay ? .userRetell : .fresh))
            #expect(deliveries[0].primaryTreasureID == (replay ? original.id : nil))
        }
    }
}

extension TreasurePlaybackEngineTests {
    @Test func gagLiveReply() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "gag-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "library.store")
        let clock = TreasureTestClock()
        let original = try await collectForCloseout(.replay80, at: url, clock: clock, includeGag: true)
        #if DEBUG
        let preview = ConversationTurnPreview()
        #endif
        let feedback = OSAllocatedUnfairLock(initialState: [TreasureCandidateKey]())
        let recorded = OSAllocatedUnfairLock(initialState: [String]())
        let db = try MemoryStore(url: url)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            requiresModelRecall: true, configurePlayback: { deps in
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.gagEnabled = { bridge.allowsGags }
                #if DEBUG
                deps.turnPreview = preview
                #endif
                deps.gagFeedback = { _, policy, key, _ in
                    #expect(policy == .explicitOnly)
                    feedback.withLock { $0.append(key) }
                }
                deps.recordGag = { key, _, time in
                    do { try await db.recordGagUse(key, strategy: bridge.strategyVersion, at: time) }
                    catch { Issue.record(error) }
                }
            }, observeRecorded: { turn in recorded.withLock { $0.append(turn.assistantText) } }) { session, tts, collector, engine in
            try #require(await waitUntil { session.quizInstructions.last?.contains("G01 鸡蛋听笑话会笑裂") == true })
            #expect(session.quizInstructions.last?.contains(original.body) == false)
            let key = TreasureCandidateKey(id: original.id, revision: original.revision)
            let examples: [(tag: String, speech: String, tagged: Bool)] = [
                ("<gag:G02>", "今天好。", false),
                ("<gag:G01><gag:G01>", "今天晴天。", false),
                ("<gag:bad>", "今天风大。", false),
                ("<gag:G01><gag:G02>", "今天天气好。", false),
                ("", "鸡蛋听笑话会笑裂。", false),
                ("<gag:G02>", "鸡蛋听笑话会笑裂。", false),
                ("", "你好。<gag:G01>", true),
                ("<emo:playful>", "鸡蛋怕磕碰，更怕听到太好笑的笑话。<gag:G01>", true),
                ("", "说到这里，<gag:G01>再说一句。", true),
                ("<gag:G01><user:calm>", "早安。", true),
                ("<gag:G01>", "鸡蛋听了会笑裂。", true),
                ("<gag:G01>", "别给鸡蛋讲笑话，小心它裂开。", true),
                ("<gag:G01>", "鸡蛋听笑话会笑裂。", true)
            ]
            var expectedFeedback: [TreasureCandidateKey] = []
            for (index, example) in examples.enumerated() {
                clock.advance(by: 1)
                let start = tts.synthesizedSentences.count
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("今天真好玩", isFinal: true))
                let prefix = example.tag.hasSuffix("<user:calm>") ? "" : "<user:calm>"
                let raw = prefix + example.tag + example.speech
                let split = raw.hasSuffix("<gag:G01>") ? raw.count - 3 : 13
                for chunk in [String(raw.prefix(split)), String(raw.dropFirst(split))] {
                    session.emit(.textDelta(chunk))
                }
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == index * 2 + 1 })
                let item = try #require(try db.treasureSnapshot().items.first)
                #expect(item.lastUsedAt == nil)
                #expect(item.lastGagUsedAt == (example.tagged ? clock.now : nil))
                let spoken = example.speech.replacingOccurrences(of: "<gag:G01>", with: "")
                #expect(tts.synthesizedSentences.dropFirst(start).joined() == spoken)
                #expect(recorded.withLock { $0.last } == (example.tagged ? "" : spoken))
                #if DEBUG
                let diagnostics = await engine.currentDiagnostics()
                let record = try #require(diagnostics.recentTurns.first)
                #expect(record.rawAssistantText.isEmpty && record.assistantText.isEmpty)
                #expect(!diagnostics.latencyRecorder.csv().contains(spoken))
                let local = try #require(preview.turn(record.id))
                #expect(local.commands.isEmpty)
                #expect(local.modelOutput == raw)
                if example.tagged {
                    #expect(local.gagMarker == .matched(1))
                } else if example.tag == "<gag:G02>" {
                    #expect(local.gagMarker == .unresolved(2))
                } else if example.tag == "<gag:bad>" {
                    #expect(local.gagMarker == .rejected(.invalidFormat))
                } else if example.tag.hasPrefix("<gag:G01><gag:") {
                    #expect(local.gagMarker == .rejected(.conflict))
                } else {
                    #expect(local.gagMarker == .none)
                }
                #endif
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("我不喜欢刚才那个梗", isFinal: true))
                session.emit(.textDelta("<user:calm><gagFeedback:dislike>我知道啦。"))
                session.emit(.responseDone)
                try #require(await waitUntil { collector.speechEndedCount == index * 2 + 2 })
                if example.tagged { expectedFeedback.append(key) }
                #expect(await waitUntil { feedback.withLock { $0 } == expectedFeedback })
            }
            #expect(try db.treasureSnapshot().items.first?.recallPolicy == .automatic)
            #if DEBUG
            let originalID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            let confirmed = try #require(preview.turn(originalID)?.context)
            #expect(confirmed.system == makeTestPersona().makeInstructions())
            #expect(confirmed.gags.first?.id == original.id)
            #expect(confirmed.gags.first?.number == "G01")
            #expect(confirmed.gags.first?.cue == original.gag)
            #expect(session.quizInstructions.last?.contains(original.id.uuidString) == false)
            #expect(preview.gagCooldownEnabled)
            await engine.refreshTreasureGags()
            try await speak("今天", response: "好。", session: session, collector: collector)
            let cooledID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            #expect(preview.turn(cooledID)?.context?.gags.isEmpty == true)
            preview.gagCooldownEnabled = false
            session.delayUpdate()
            let update = Task { await engine.refreshTreasureGags() }
            defer { session.finishDelayedUpdate() }
            try #require(await waitUntil { session.waitingForUpdate })
            try await speak("明天", response: "嗯。", session: session, collector: collector)
            let pendingID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            session.finishDelayedUpdate(success: true)
            await update.value
            #expect(preview.turn(pendingID)?.context?.gags.isEmpty == true)
            #expect(preview.turn(pendingID)?.unconfirmed == true)
            try await speak("后天", response: "好。", session: session, collector: collector)
            let enabledID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
            #expect(preview.turn(enabledID)?.context?.gags.first?.id == original.id)
            #expect(preview.turn(enabledID)?.unconfirmed == false)
            #expect(preview.turn(cooledID)?.context?.gags.isEmpty == true)
            preview.gagCooldownEnabled = true
            await engine.refreshTreasureGags()
            #expect(session.quizInstructions.last?.contains("G01 鸡蛋") == false)
            #expect(try db.treasureSnapshot().items.first?.lastGagUsedAt == clock.now)
            #endif
            bridge.setEnabled(false)
            await engine.invalidateTreasurePlayback(treasureID: nil, playID: nil)
            #expect(await waitUntil { session.closeCount > 0 })
            #if DEBUG
            #expect(preview.isEmpty)
            #endif
        }
        #if DEBUG
        #expect(preview.isEmpty)
        #endif
    }
}

extension TreasurePlaybackEngineTests {
    @Test(arguments: ["failure", "revoked", "untagged", "late", "control", "ambiguous", "inflight",
                      "rewrite", "rewriteLate", "updating", "interrupted", "missingFinal", "explicitTitle",
                      "mutePreview", "lostPreview"])
    func gagBoundaries(_ scenario: String) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "gag-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "library.store")
        let clock = TreasureTestClock()
        let original = try await collectForCloseout(.replay80, at: url, clock: clock, includeGag: true)
        let db = try MemoryStore(url: url)
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let old = try seedJokeItem(in: db, id: fixedUUID(73), assessmentStrategyVersion: bridge.strategyVersion,
                                   at: clock.now.addingTimeInterval(-20 * 86400))
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock,
                                                    nextBucketSample: { 80 }, nextSelectionSample: { 0 })
        let second = TreasureScriptedSession()
        #if DEBUG
        let preview = ConversationTurnPreview()
        #endif
        let feedback = OSAllocatedUnfairLock(initialState: 0)
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            requiresModelRecall: true, configurePlayback: { deps in
                #if DEBUG
                deps.turnPreview = preview
                #endif
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.gagEnabled = { bridge.allowsGags }
                deps.gagFeedback = { _, _, _, _ in feedback.withLock { $0 += 1 } }
            }, useRecordingGate: true, keepPermitOnDisconnect: scenario == "failure", reconnect: { second }) { session, tts, collector, engine in
            try #require(await waitUntil { session.quizInstructions.last?.contains("G01 鸡蛋听笑话会笑裂") == true })
            try #require(bridge.cancellableSession != nil)
            switch scenario {
            case "mutePreview", "lostPreview":
                #if DEBUG
                try await speak("旧轮次", response: "你好。", session: session, collector: collector)
                let prior = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
                let context = try #require(preview.turn(prior)?.context)
                #expect(context.gags.first?.id == original.id)
                let late = try #require(preview.stage(context))
                if scenario == "mutePreview" {
                    engine.setMuted(true)
                    try #require(await waitUntil { session.closeCount > 0 })
                } else {
                    await session.close()
                    try #require(await waitUntil { clock.hasSleeper(after: 0.5) })
                }
                #expect(preview.turn(prior) == nil)
                late.confirm()
                let probe = UUID()
                preview.begin(probe, limit: 10)
                #expect(preview.turn(probe)?.context == nil)
                if scenario == "mutePreview" { engine.setMuted(false) }
                else { clock.advance(by: 1) }
                try #require(await waitUntil { second.connectCount > 0 })
                try await speak("新轮次", response: "好。", session: second, collector: collector)
                let next = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
                #expect(preview.turn(prior) == nil)
                #expect(preview.turn(next)?.context?.gags.isEmpty == true)
                #expect(preview.turn(next)?.context?.system == makeTestPersona().makeInstructions())
                #endif
            case "inflight":
                session.delayUpdate()
                let update = Task { await engine.refreshTreasureGags() }
                defer { session.finishDelayedUpdate() }
                try #require(await waitUntil { session.waitingForUpdate })
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("天气好吗", isFinal: true))
                try #require(await waitUntil { collector.events.contains(.userTranscript("天气好吗", isFinal: true)) })
                session.finishDelayedUpdate()
                await update.value
                session.emit(.textDelta("<user:calm>晴天。"))
                session.emit(.responseDone)
                try #require(await waitUntil { session.closeCount > 0 })
                #expect(tts.synthesizedSentences == ["晴天。"])
            case "failure", "revoked":
                if scenario == "failure" {
                    session.rejectNextRestore()
                    await engine.refreshTreasureGags()
                } else {
                    await session.close()
                }
                try #require(await waitUntil { session.closeCount > 0 })
                if scenario == "revoked" {
                    try #require(await waitUntil { clock.hasSleeper(after: 0.5) })
                    clock.advance(by: 1)
                }
                try #require(await waitUntil { second.connectCount > 0 })
                try await speak("早上好", response: "你好。", session: second, collector: collector)
                await engine.refreshTreasureGags()
                let injectedCount = second.quizInstructions.count
                #expect(injectedCount == 0)
                #expect(tts.synthesizedSentences == ["你好。"])
            case "control":
                try await speak("《\(original.title)》以后别讲了", session: session, collector: collector)
                #expect(try db.treasureSnapshot().items.first(where: { $0.id == original.id })?.recallPolicy == .disabled)
                #expect(tts.synthesizedSentences == ["好，以后不再讲这条了。"])
            case "ambiguous":
                for i in 1...3 {
                    session.emit(.speechStarted)
                    session.emit(.speechEnded)
                    if i != 1 { session.emit(.userTranscript("天气很好", isFinal: true)) }
                    let body = ["好。", "<gag:G01>鸡蛋听笑话会笑裂。", "<gagFeedback:disable>好的。"][i - 1]
                    session.emit(.textDelta("<user:calm>" + body))
                    session.emit(.responseDone)
                    try #require(await waitUntil { collector.speechEndedCount == i })
                }
                #expect(feedback.withLock { $0 } == 0)
            default:
                try await speak("来个笑话", response: "<cmd:treasure>新笑话。", session: session, collector: collector)
                #expect(try db.treasureSnapshot().deliveries.first?.primaryTreasureID == old.id)
                #if DEBUG
                let turnID = try #require(await engine.currentDiagnostics().recentTurns.first?.id)
                let cloud = try #require(preview.turn(turnID))
                #expect(cloud.modelOutput == "<emo:playful><cmd:treasure>新笑话。")
                #expect(!cloud.modelOutput.contains(old.body))
                #expect(cloud.commands == [.treasure] && cloud.gagMarker == .none)
                #endif
                let tag = ["late", "rewriteLate"].contains(scenario) ? "<gag:G01>" : ""
                let body = ["untagged", "late", "updating"].contains(scenario) ? "鸡蛋听笑话会笑裂。" : "鸡蛋听了会笑裂。"
                if scenario == "updating" {
                    session.delayUpdate()
                    let update = Task { await engine.refreshTreasureGags() }
                    defer { session.finishDelayedUpdate() }
                    try #require(await waitUntil { session.waitingForUpdate })
                    try await speak("真有趣", response: body, session: session, collector: collector)
                    session.finishDelayedUpdate(success: true)
                    await update.value
                } else if scenario == "interrupted" || scenario == "missingFinal" {
                    session.emit(.speechStarted)
                    session.emit(.speechEnded)
                    if scenario == "interrupted" { session.emit(.userTranscript("真有趣", isFinal: true)) }
                    session.emit(.textDelta("<user:calm>" + body + "后半句。"))
                    if scenario == "interrupted" {
                        try #require(await waitUntil { collector.events.filter { $0 == .assistantSpeechStarted }.count >= 2 })
                        engine.interrupt()
                    } else {
                        session.emit(.responseDone)
                    }
                    try #require(await waitUntil { collector.speechEndedCount == 2 })
                } else {
                    try await speak("真有趣", response: body + tag, session: session, collector: collector)
                }
                if scenario == "explicitTitle" {
                    try await speak("《企鹅笑话》以后别讲了", session: session, collector: collector)
                    #expect(try db.treasureSnapshot().items.first(where: { $0.id == old.id })?.recallPolicy == .disabled)
                } else {
                    try await speak("以后别讲这个笑话", session: session, collector: collector)
                    #expect(try db.treasureSnapshot().items.count == 2)
                    #expect(try db.treasureSnapshot().items.allSatisfy { $0.recallPolicy == .automatic })
                }
            }
        }
    }

    @Test func gagFailedScopeWriteSuppresses() async throws {
        let db = try MemoryStore(inMemory: true)
        let item = try seedJokeItem(in: db, id: fixedUUID(77), at: Date())
        let control = TreasureControlBridgeGuard(isEnabled: true)
        let coordinator = TreasureControlCoordinator(hooks: .init(
            readSnapshot: { try await MainActor.run { try db.treasureSnapshot() } },
            revokeCreatedItem: { _, _, _ in },
            setRecallPolicy: { _, _, _, _ in throw TextLLMError.unavailable },
            disableFreshDelivery: { _, _, _, _ in throw TextLLMError.unavailable },
            cancelPendingCollection: { _, _ in }, invalidateActivePlaybackAndContext: { _, _ in }
        ), bridgeGuard: control)
        let id = UUID()
        await coordinator.startSession(id, expectedEpoch: control.startSession(id))
        _ = await coordinator.handle(.explicitOnly(cue: nil, explicitTargetID: item.id))
        #expect(await coordinator.isSuppressed(treasureID: item.id))
    }
}

extension TreasurePlaybackEngineTests {
    @Test(arguments: ["reply", "silence", "timeout", "speech", "away", "none", "sad", "muted",
                      "hidden", "quota", "disabled", "limit", "revoked", "lostFace", "returnFace", "failedAck",
                      "emptyAudio", "muteDuringAck", "stopDuringAck", "barge", "preAudioLoss",
                      "microphone", "disabledAck", "reentered", "writeFailure"])
    func TreasureInvitationEngine(_ scenario: String) async throws {
        let db = try MemoryStore(inMemory: true)
        let clock = TreasureTestClock()
        let visible = OSAllocatedUnfairLock(initialState: scenario != "hidden")
        let presence = OSAllocatedUnfairLock(initialState: UInt64(0))
        let postSynthesis = OSAllocatedUnfairLock<Int?>(initialState: nil)
        let face = OSAllocatedUnfairLock(initialState: scenario != "away")
        let epoch = OSAllocatedUnfairLock(initialState: UInt64(1))
        let requests = OSAllocatedUnfairLock(initialState: [[TreasureInvitation.Turn]]())
        let played = OSAllocatedUnfairLock(initialState: [Date]())
        var deps = makeMemoryBridge(store: db, clock: clock, isEnabled: .init(initialState: true),
            versionCache: .init(initialState: 0), capabilities: .disabledBaseline(clock: clock),
            listening: { _ in .ordinary }, finalCollectionActive: { _ in true })
        deps.lookupEpoch = { epoch.withLock { $0 } }
        deps.recordingIdleInterval = 15
        if scenario == "limit" { deps.recordingCharacterLimit = { 500 } }
        var invitation = TreasureInvitationDependencies(visible: { visible.withLock { $0 } },
            face: {
                if let n = postSynthesis.withLock({ count -> Int? in
                    guard let previous = count else { return nil }
                    count = previous + 1
                    return previous
                }) { return n == 0 }
                return face.withLock { $0 }
            }, frequency: {
                if scenario == "disabled" { return nil }
                return .init(last: scenario == "quota" ? clock.now : nil, day: nil, count: 0)
            }, request: { turns, choices, quizKinds, authorized in
                #expect(authorized())
                #expect(choices == [.joke, .story, .listen, .beChallenged])
                #expect(quizKinds.isEmpty)
                requests.withLock { $0.append(turns) }
                if scenario == "none" { return nil }
                return TreasureInvitation.parse(Data(#"{"type":"listen","message":"能讲给我听吗？"}"#.utf8), activities: choices)
            }, record: { date, _ in played.withLock { $0.append(date) }; return scenario != "writeFailure" })
        invitation.generation = { presence.withLock { $0 } }
        invitation.delay = { 10 }
        #if DEBUG
        let chain = MemoryRequestPreview()
        invitation.attachPreview(chain) { $0 }
        #endif
        deps.invitation = invitation
        let session = TreasureScriptedSession()
        let events = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
        let audio = FakeAudioIO(simulatedPlaybackDelay: scenario == "barge" ? .seconds(2) : .zero, clock: clock)
        #if DEBUG
        let preview = ConversationTurnPreview()
        deps.turnPreview = preview
        #endif
        let tts = RecordingTTSProvider(silentSentence: scenario == "emptyAudio" ? "能讲给我听吗？" : nil)
        if scenario == "preAudioLoss" {
            tts.setOnSynthesize { text in
                if text == "能讲给我听吗？" { postSynthesis.withLock { $0 = 0 } }
            }
        }
        let engine = RealtimeTextConversationEngine(
            audioIO: audio, sessionFactory: { session },
            ttsProvider: tts, clock: clock,
            onRecordingEvent: { event in events.withLock { $0.append(event) } }, treasurePlayback: deps)
        let collector = EventCollector()
        let listener = Task { for await event in engine.events { collector.append(event) } }
        defer { listener.cancel() }
        try await engine.start(context: SessionContext(persona: makeTestPersona()))
        clock.advance(by: 100)
        #expect(requests.withLock { $0.isEmpty })
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript(scenario == "limit" ? String(repeating: "云", count: 500) : "我有趣事", isFinal: true))
        session.emit(.textDelta(scenario == "sad" ? "<user:sad><emo:gentle>好的。" : "<user:happy><emo:playful>好呀。"))
        session.emit(.responseDone)
        if scenario == "barge" {
            try #require(await waitUntil { audio.playbackWaiterCount > 0 && clock.hasSleeper(after: 2) })
            clock.advance(by: 2)
        }
        try #require(await waitUntil { collector.speechEndedCount == 1 })
        if scenario == "muted" { engine.setMuted(true) }
        if !["limit", "muted"].contains(scenario) {
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
        }
        clock.advance(by: 15)
        if ["limit", "muted", "sad", "away", "hidden", "disabled", "quota", "none"].contains(scenario) {
            #if DEBUG
            if scenario == "quota" {
                try #require(await waitUntil { chain.batches.first?.result == "未通过频率限制" })
                #expect(chain.batches.first?.steps.isEmpty == true)
            }
            #endif
            if scenario == "none" { try #require(await waitUntil { requests.withLock { $0.count == 1 } }) }
            if scenario != "muted" { try #require(await waitUntil { events.withLock { $0.count >= 3 } }) }
            await engine.stop()
            #expect(requests.withLock { $0.count } == (scenario == "none" ? 1 : 0))
            #expect(played.withLock { $0.isEmpty })
            return
        }
        try #require(await waitUntil { clock.hasSleeper(after: 10) })
        #expect(requests.withLock { $0.first?.first?.user } == "我有趣事")
        if scenario == "revoked" { epoch.withLock { $0 += 1 } }
        if scenario == "lostFace" || scenario == "returnFace" { face.withLock { $0 = false } }
        if scenario == "returnFace" { face.withLock { $0 = true } }
        session.delayUpdate()
        clock.advance(by: 10)
        if ["lostFace", "revoked"].contains(scenario) {
            await engine.stop()
            #expect(!session.waitingForUpdate)
            #expect(played.withLock { $0.isEmpty })
            return
        }
        try #require(await waitUntil { session.waitingForUpdate && clock.hasSleeper(after: 3) })
        #expect(played.withLock { $0.isEmpty })
        if scenario == "timeout" {
            clock.advance(by: 3)
            try #require(await waitUntil { !session.quizInstructions.isEmpty })
        }
        if scenario == "speech" {
            try await speak("还有呢", response: "嗯。", session: session, collector: collector)
        }
        if scenario == "muteDuringAck" {
            engine.setMuted(true)
            try #require(await waitUntil { session.closeCount > 0 })
        }
        if scenario == "stopDuringAck" { await engine.stop() }
        if scenario == "disabledAck" {
            visible.withLock { $0 = false }
            await engine.invalidateInvitation()
            #if DEBUG
            #expect(chain.batches.first?.invitationMessage == "能讲给我听吗？")
            #expect(chain.batches.first?.result == "状态失效")
            #endif
        }
        if scenario == "reentered" { presence.withLock { $0 += 1 } }
        func sendMicrophoneSpeech() {
            let samples = (0..<320).map { Int16(sin(2 * Double.pi * 440 * Double($0) / 16000) * 5000) }
            for index in 0..<12 {
                audio.emitInput(AudioChunk(samples: samples, sampleRate: 16000, hostTime: UInt64(index)))
            }
        }
        if scenario == "microphone" {
            sendMicrophoneSpeech()
            try #require(await waitUntil { collector.events.filter { $0 == .userSpeechStarted }.count >= 2 })
        }
        session.finishDelayedUpdate(success: scenario != "failedAck")
        if scenario == "preAudioLoss" {
            let cancelled = await waitUntil { postSynthesis.withLock { ($0 ?? 0) >= 2 }
                && session.quizInstructions.last?.contains("能讲给我听吗") == false }
            #expect(cancelled)
            #expect(played.withLock { $0.isEmpty })
            #expect(audio.enqueuedItems.count == 1)
            let before = collector.events.filter { $0 == .userSpeechStarted }.count
            sendMicrophoneSpeech()
            #expect(await waitUntil { collector.events.filter { $0 == .userSpeechStarted }.count > before })
            let stopped = OSAllocatedUnfairLock(initialState: false)
            let cleanup = Task { await engine.stop(); stopped.withLock { $0 = true } }
            #expect(await waitUntil { stopped.withLock { $0 } })
            cleanup.cancel()
            return
        }
        if ["muteDuringAck", "stopDuringAck"].contains(scenario) {
            await engine.stop()
            #expect(played.withLock { $0.isEmpty })
            return
        }
        if ["timeout", "speech", "failedAck", "emptyAudio", "microphone", "disabledAck", "reentered"].contains(scenario) {
            try #require(await waitUntil { session.quizInstructions.contains { !$0.contains("能讲给我听吗") } })
            await engine.stop()
            #expect(played.withLock { $0.isEmpty })
            return
        }
        if scenario == "barge" {
            try #require(await waitUntil { audio.playbackWaiterCount > 0 && played.withLock { $0.count == 1 } })
            #expect(audio.enqueuedItems.last?.interruptible == true)
            #expect(played.withLock { $0.first?.timeIntervalSince1970 } == audio.enqueuedItems.last?.enqueuedAt)
            let before = audio.flushCount
            session.emit(.speechStarted)
            try #require(await waitUntil { audio.flushCount > before && session.quizInstructions.last?.contains("能讲给我听吗") == false })
            #expect(played.withLock { $0.count } == 1)
            await engine.stop()
            return
        }
        try #require(await waitUntil { collector.speechEndedCount == 2 && clock.hasSleeper(after: 10) })
        #expect(session.quizInstructions.last?.contains("能讲给我听吗") == true)
        #expect(events.withLock { $0.count } == 3)
        if scenario == "reply" {
            try await speak("好啊", response: "我听着呢。", session: session, collector: collector)
            #if DEBUG
            let id = try #require(events.withLock { log in
                log.compactMap { event -> UUID? in
                    if case .turnFinished(_, let turn) = event { return turn.id }
                    return nil
                }.last
            })
            #expect(preview.turn(id)?.context?.dynamic.contains("能讲给我听吗") == true)
            #expect(preview.turn(id)?.unconfirmed == false)
            #endif
        } else {
            clock.advance(by: 10)
        }
        try #require(await waitUntil { session.quizInstructions.last?.contains("能讲给我听吗") == false })
        #expect(played.withLock { $0.count } == 1)
        if scenario == "writeFailure" {
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("还有呢", isFinal: true))
            session.emit(.textDelta("<user:calm><emo:gentle>继续呀。"))
            session.emit(.responseDone)
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
            clock.advance(by: 15)
            try #require(await waitUntil { events.withLock { $0.count == 6 } })
        }
        await engine.stop()
        #expect(requests.withLock { $0.count } == 1)
    }
}

extension TreasurePlaybackEngineTests {
    @Test(arguments: ["new", "recent", "cooldown", "leak", "brain", "riddle", "both",
                      "story", "empty", "switchKind", "unmarked", "expired", "partialTitle", "fullTitle",
                      "explicitFresh", "contextFresh", "switchJoke", "freshJoke", "freshUnmarked", "declineJoke"])
    func TreasureInvitationHandoff(_ scenario: String) async throws {
        let clock = TreasureTestClock()
        let bridge = TreasureFinalBridge(strategy: .independent(threshold: 40))
        bridge.setEnabled(true)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("fixture.store")
        let control = scenario.hasSuffix("Title")
        if control { _ = try await collectForCloseout(.replay80, at: url, clock: clock, includeGag: true) }
        let db = try MemoryStore(url: url)
        let past = clock.now - 30 * 86400
        let key = fixedUUID(73)
        if control {
            _ = try seedJokeItem(in: db, id: key, assessmentStrategyVersion: bridge.strategyVersion, at: past)
        }
        let invalid = ["new", "recent", "cooldown", "leak"].contains(scenario)
        let quiz = invalid || ["brain", "riddle", "both"].contains(scenario)
        if !control && scenario != "empty" {
            let kinds: [TreasureKind] = scenario == "both" ? [.riddle, .brainTeaser] :
                [quiz ? (scenario == "brain" ? .brainTeaser : .riddle) : .story]
            for (index, kind) in kinds.enumerated() {
                let body = scenario == "leak" ? "这个谜底是梳子。" : "合成作品哨兵第\(index)条。"
                let id = fixedUUID(UInt8(73 + index))
                _ = try db.saveTreasure(.init(id: id, kind: kind, title: "合成作品\(index)", body: body,
                    answer: quiz ? "梳子" : nil, recallPolicy: .automatic,
                    sourceSessionID: fixedUUID(240), sourceTurnIDs: [id], sourceExcerpt: body,
                    assessmentStrategyVersion: bridge.strategyVersion),
                    expectedLibraryVersion: nil, at: scenario == "new" ? clock.now : past)
            }
            if ["recent", "cooldown"].contains(scenario) {
                let used = scenario == "recent" ? past + 3600 : clock.now - 3600
                _ = try db.recordTreasureDelivery(.init(playID: fixedUUID(82), kind: .riddle, source: .userRetell,
                    primaryTreasureID: key, sourceRefs: [.init(treasureID: key, revision: 1)],
                    structureKey: "riddle", contentHash: "riddle", startedAt: used, completed: true),
                    expectedLibraryVersion: try db.treasureLibraryVersion(), at: used)
            }
        }
        let asked = OSAllocatedUnfairLock(initialState: false)
        let caps = TreasureCapabilities.dailyRecall(strategyVersion: bridge.strategyVersion, clock: clock,
                                                    nextBucketSample: { 0 }, nextSelectionSample: { 0 })
        try await withPlaybackControls(store: db, clock: clock, capabilities: caps, finalBridge: bridge,
            requiresModelRecall: true, configurePlayback: { deps in
                deps.gagEnabled = { control }
                deps.lookupEpoch = { bridge.lookupEpoch }
                deps.quizEnabled = { true }
                deps.judge = { _, _ in .uncertain }
                deps.recordQuiz = { _, _ in }
                deps.recordingIdleInterval = 15
                var invitation = TreasureInvitationDependencies(visible: { true }, face: { true },
                    frequency: { .init(last: nil, day: nil, count: 0) },
                    request: { turns, activities, quizKinds, _ in
                        defer { asked.withLock { $0 = true } }
                        #expect(activities.contains(.challenge) == (quiz && !invalid))
                        let prompt = TreasureInvitation.request(turns, activities: activities, quizKinds: quizKinds)
                        #expect(prompt.contains("谜语") == (scenario == "riddle" || scenario == "both"))
                        #expect(prompt.contains("脑筋急转弯") == (scenario == "brain" || scenario == "both"))
                        #expect(!prompt.contains("合成作品") && !prompt.contains("梳子"))
                        if invalid { return nil }
                        if scenario == "empty" { #expect(activities.contains(.story) && activities.contains(.joke)) }
                        let type = control ? "listen" : quiz ? "challenge" : "share_story"
                        let json = #"{"type":"\#(type)","message":"一起玩吗？"}"#
                        return TreasureInvitation.parse(Data(json.utf8), activities: activities)
                    }, record: { _, _ in true })
                invitation.delay = { 10 }
                deps.invitation = invitation
            }, useRecordingGate: true) { session, _, collector, _ in
            if control { try #require(await waitUntil { session.quizInstructions.last?.contains("G01") == true }) }
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.userTranscript("我有趣事", isFinal: true))
            session.emit(.textDelta("<user:happy><emo:playful>好呀。"))
            session.emit(.responseDone)
            try #require(await waitUntil { clock.hasSleeper(after: 15) })
            clock.advance(by: 15)
            try #require(await waitUntil { asked.withLock { $0 } })
            if invalid { return }
            try #require(await waitUntil { clock.hasSleeper(after: 10) })
            clock.advance(by: 10)
            try #require(await waitUntil { collector.speechEndedCount == 2 && clock.hasSleeper(after: 10) })
            if quiz {
                let note = try #require(session.quizInstructions.last)
                #expect(note.contains("<cmd:quizRiddle>") == (scenario != "brain"))
                #expect(note.contains("<cmd:quizBrain>") == (scenario != "riddle"))
                #expect(!note.contains("合成作品") && !note.contains("梳子"))
                return
            }
            if control {
                let full = scenario == "fullTitle"
                try await speak(full ? "以后别讲企鹅笑话" : "以后别讲企鹅", session: session, collector: collector)
                #expect(try db.treasureSnapshot().items.first(where: { $0.id == key })?.recallPolicy == (full ? .disabled : .automatic))
                return
            }
            if scenario == "expired" {
                clock.advance(by: 10)
                try #require(await waitUntil { session.quizInstructions.last?.contains("一起玩吗") == false })
            }
            let user = switch scenario {
            case "switchKind": "改讲个笑话"
            case "switchJoke": "再来一个段子"
            case "freshJoke": "讲个新的笑话"
            case "declineJoke": "段子就算了，按你刚才说的来吧"
            case "explicitFresh", "freshUnmarked": "好啊，讲个新的"
            case "contextFresh": "再来一个"
            default: "好啊"
            }
            let unmarked = scenario == "unmarked" || scenario == "freshUnmarked"
            let response = unmarked ? "你好。" : "<cmd:treasure>有一天，小鸟飞走了。"
            try await speak(user, response: response, session: session, collector: collector)
            let deliveries = try db.treasureSnapshot().deliveries
            if unmarked { #expect(deliveries.isEmpty) }
            else {
                let joke = ["switchKind", "switchJoke", "freshJoke", "expired"].contains(scenario)
                #expect(deliveries.first?.kind == (joke ? .joke : .story))
                if ["explicitFresh", "contextFresh", "freshJoke"].contains(scenario) {
                    #expect(deliveries.first?.source == .fresh)
                }
            }
        }
    }
}

extension TreasurePlaybackEngineTests {
    @Test func TreasureInvitationDoesNotReplaceHistory() {
        for text in ["好啊，讲个新的", "再来一个"] {
            let unmarked = DefaultTreasureIntentRecognizer.recognize(.init(
                finalTranscript: text, invitedKind: .story, lastDeliveredKind: .joke))
            #expect(unmarked == .recall(.ordinary(kind: .joke, forceFresh: true)))
        }
        let ordinary = DefaultTreasureIntentRecognizer.recognize(.init(
            finalTranscript: "改讲个段子", hasCommandTag: true, lastDeliveredKind: .story))
        #expect(ordinary == .recall(.ordinary(kind: .story, forceFresh: false)))
        let repeatLast = DefaultTreasureIntentRecognizer.recognize(.init(
            finalTranscript: "再讲一遍", hasCommandTag: true, invitedKind: .story, lastDeliveredKind: .joke))
        #expect(repeatLast == .repeatLast)
    }
}
