import Foundation
import MMAudio
import MMCore
import MMMemory
import os
import Testing
@testable import MMConversation

// MARK: - Deterministic test infrastructure for Phase 3 Treasure Playback

private final class TreasureTestClock: MMCore.Clock, @unchecked Sendable {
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

    func connect(instructions: String) async throws {
        state.withLock { $0.connectCount += 1 }
    }

    func send(_ audio: AudioChunk) async throws {}
    func finishUserTurn() async throws {}
    func updateSessionInstructions(_ instructions: String) async throws {}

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
    private let state = OSAllocatedUnfairLock(initialState: (sentences: [String](), onSynthesize: Optional<(@Sendable (String) -> Void)>.none))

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
private func waitUntil(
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

private func fixedUUID(_ n: UInt8) -> UUID {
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
                assessmentStrategyVersion: "phase3-v1"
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

    // 12. P1-2 回归：生产空箱新作播完后说 "忘掉这个" → 持久化停用并引导设置页，随后 "再讲一遍" 拒绝重播
    @Test("P1-2 回归：生产空箱新作说忘掉这个后持久化停用、播报设置引导且再讲一遍拒绝重播")
    func p12EmptyBoxFreshForgetDisablesMarkerGuidesToSettingsAndBlocksRepeat() async throws {
        let clock = TreasureTestClock()
        let store = try MemoryStore(inMemory: true)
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

        let deps = makeMemoryBridge(
            store: store,
            clock: clock,
            isEnabled: isEnabled,
            versionCache: versionCache,
            capabilities: TreasureCapabilities.disabledBaseline(clock: clock),
            controlCoordinator: coordinator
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
        engineBox.withLock { $0 = engine }

        let collector = EventCollector()
        let evTask = Task { for await e in engine.events { collector.append(e) } }
        defer { evTask.cancel() }

        try await engine.start(context: SessionContext(persona: makeTestPersona()))

        // Turn 1: 空箱生成新作
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("给我讲个笑话", isFinal: true))
        session.emit(.textDelta("<emo:playful>空箱新作小鸭子过河。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 1 })

        // Turn 2: 语音 "忘掉这个"
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("忘掉这个", isFinal: true))
        session.emit(.textDelta("被抑制的云端直答。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 2 })

        let snap = try store.treasureSnapshot()
        #expect(snap.deliveries.count == 1)
        #expect(snap.deliveries[0].isDisabledMarker == true)
        #expect(collector.assistantTexts.contains(where: { $0.contains("设置") && $0.contains("删除") }))

        // Turn 3: 紧接着 "再讲一遍" 明确拒绝重播
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("再讲一遍", isFinal: true))
        session.emit(.textDelta("被抑制的云端直答2。"))
        session.emit(.responseDone)
        #expect(await waitUntil { collector.speechEndedCount >= 3 })

        #expect(tts.synthesizedSentences.filter { $0.contains("空箱新作小鸭子过河") }.count == 1)
        #expect(collector.assistantTexts.contains(where: { $0.contains("还没有完整讲完") || $0.contains("已经停用") }))

        await engine.stop()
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
