import Darwin
import Foundation
import MMAudio
import MMCore
import os
import Testing
@testable import MMConversation

private struct StubLocalTranscriber: LocalTranscriber {
    let available: Bool
    let transcript: String?

    func isAvailable() async -> Bool { available }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? {
        #expect(!chunks.isEmpty)
        return transcript
    }
}

private final class OfflineTestTTS: TTSProvider {
    let outputFormat = AudioFormatDescription(sampleRate: 24_000)
    let requests = OSAllocatedUnfairLock(initialState: [String]())
    private let failingText: String?

    init(failingText: String? = nil) { self.failingText = failingText }

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        requests.withLock { $0.append(sentence) }
        return AsyncThrowingStream { yield in
            if sentence == failingText {
                yield.finish(throwing: TTSError.synthesisFailed("test"))
                return
            }
            yield.yield(AudioChunk(samples: [23, 45], sampleRate: 24_000))
            yield.finish()
        }
    }

    func cancelAll() async {}
}

private final class OfflineEventRecorder: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [ConversationEvent]())
    func append(_ event: ConversationEvent) { storage.withLock { $0.append(event) } }
    var events: [ConversationEvent] { storage.withLock { $0 } }
}

private final class OfflineTestFixture: Sendable {
    let audio: FakeAudioIO
    let tts: OfflineTestTTS
    let cloud = OSAllocatedUnfairLock(initialState: [FakeRealtimeTextSession]())
    let records = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
    let recorder = OfflineEventRecorder()
    let path = AsyncStream<ConversationNetworkPath>.makeStream()
    let engine: OfflineConversationEngine

    init(
        available: Bool = true,
        transcript: String? = "转个圈",
        cachedAudio: (@Sendable (String) async -> [AudioChunk]?)? = nil,
        holdingPlayback: Bool = false,
        failingText: String? = nil,
        stopPhraseRecognizer: FakeStopPhraseRecognizer? = nil,
        audioWrapper: HeldFlushAudio? = nil,
        sessionFactory: (@Sendable () throws -> any RealtimeTextSession)? = nil,
        stopPhrasePreparation: OfflineConversationDependencies.StopPhrasePreparation = .system
    ) {
        audio = audioWrapper?.base ?? FakeAudioIO(simulatedPlaybackDelay: holdingPlayback ? .seconds(60) : .zero)
        tts = OfflineTestTTS(failingText: failingText)
        let deps = OfflineConversationDependencies(
            transcriber: StubLocalTranscriber(available: available, transcript: transcript),
            tts: tts, cachedAudio: cachedAudio, paths: { [path] in path.stream },
            stopPhrasePreparation: stopPhrasePreparation
        )
        engine = OfflineConversationEngine(
            audioIO: audioWrapper.map { $0 as any AudioIO } ?? audio,
            sessionFactory: sessionFactory ?? { [cloud] in
                let session = FakeRealtimeTextSession(scriptedOutputs: [])
                cloud.withLock { $0.append(session) }
                return session
            },
            ttsProvider: OfflineTestTTS(),
            stopPhraseRecognizer: stopPhraseRecognizer,
            onRecordingEvent: { [records] event in records.withLock { $0.append(event) } },
            offline: deps
        )
    }

    func start() async throws -> Task<Void, Never> {
        let task = Task { [engine, recorder] in
            for await event in engine.events { recorder.append(event) }
        }
        do {
            try await engine.start(context: SessionContext(persona: Persona(
                name: "测试", description: "温柔", addressUserAs: "朋友", rules: []
            )))
            return task
        } catch {
            task.cancel()
            throw error
        }
    }

    func speech(hostTime: UInt64 = 0) {
        voicedFrames(hostTime: hostTime)
        silenceFrames(hostTime: hostTime)
    }

    func voicedFrames(hostTime: UInt64 = 0) {
        let sound = (0..<320).map { Int16(sin(2 * Double.pi * 440 * Double($0) / 16_000) * 8_000) }
        for _ in 0..<8 { audio.emitInput(AudioChunk(samples: sound, sampleRate: 16_000, hostTime: hostTime)) }
    }

    func silenceFrames(hostTime: UInt64 = 0) {
        let silence = [Int16](repeating: 0, count: 320)
        for _ in 0..<42 { audio.emitInput(AudioChunk(samples: silence, sampleRate: 16_000, hostTime: hostTime)) }
    }

    func until(_ predicate: @Sendable () -> Bool) async -> Bool {
        for _ in 0..<25_000 {
            if predicate() { return true }
            await Task.yield()
        }
        return predicate()
    }
}

struct OfflineEngineTests {
    @Test func offlineTurnEventsAndOnePhysicalAudioLifetime() async throws {
        let fixture = OfflineTestFixture()
        let task = try await fixture.start()
        defer { task.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.speech()
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantSpeechEnded) })
        let events = fixture.recorder.events
        let relevant = events.filter {
            switch $0 {
            case .userSpeechStarted, .userSpeechEnded, .userTranscript, .userEmotion,
                 .assistantSpeechStarted, .assistantEmotion, .assistantAction, .assistantSpeechEnded: true
            default: false
            }
        }
        #expect(relevant == [.userSpeechStarted, .userSpeechEnded, .userTranscript("转个圈", isFinal: true),
                             .assistantSpeechStarted, .assistantEmotion(.playful), .assistantAction(.spin),
                             .assistantSpeechEnded])
        #expect(fixture.tts.requests.withLock { $0 } == ["网好像断了，不过我还在这儿陪你。", "看我转一圈！"])
        #expect(fixture.cloud.withLock { $0.allSatisfy { $0.sentChunkCount == 0 && $0.finishUserTurnCount == 0 } })
        #expect(fixture.records.withLock { $0.count } == 1)
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await fixture.until {
            fixture.recorder.events.contains(.assistantCue(AvatarCue(emotion: .happy, action: .notice, hold: true)))
        })
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.audio.stopCount == 0)
        await fixture.engine.stop()
        #expect(fixture.audio.stopCount == 1)
        #expect(fixture.records.withLock { $0.count } == 2)
    }

    @Test func missingTranscriberOnlyNotifiesAndNeverStartsASpeechTurn() async throws {
        let fixture = OfflineTestFixture(available: false, cachedAudio: { id in
            guard id == "offlineNotice.01" else { return nil }
            return [AudioChunk(samples: [7, 8], sampleRate: 24_000)]
        })
        let task = try await fixture.start()
        defer { task.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        #expect(await fixture.engine.currentDiagnostics().offlineStatus == .perceptionOnly)
        fixture.speech()
        await fixture.engine.stop()
        #expect(fixture.tts.requests.withLock { $0 } == ["网好像断了。现在听不了语音，我还可以回应你的表情和手势。"])
        #expect(!fixture.recorder.events.contains(.userSpeechStarted))
        #expect(!fixture.recorder.events.contains(.assistantSpeechStarted))
        #expect(!fixture.recorder.events.contains(.assistantSpeechEnded))
    }

    @Test func cachedIntentAudioTakesPrecedenceOverSystemSpeech() async throws {
        let payload = AudioChunk(samples: [7, 8], sampleRate: 24_000)
        let fixture = OfflineTestFixture(cachedAudio: { $0 == "action.spin.01" ? [payload] : nil })
        let task = try await fixture.start()
        defer { task.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.speech()
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantSpeechEnded) })
        #expect(fixture.audio.enqueuedItems.last?.chunk == payload)
        #expect(fixture.tts.requests.withLock { $0 }.count == 1)
        await fixture.engine.stop()
    }
}

extension OfflineEngineTests {
    @Test func switchingEndsOldSpeechBeforePublishingRecoveryCue() async throws {
        let fixture = OfflineTestFixture(holdingPlayback: true)
        let task = try await fixture.start()
        defer { task.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.audio.playbackWaiterCount == 1 })
        let offlineCueTurn = try #require(fixture.audio.enqueuedItems.first?.turnID)
        await fixture.audio.cancel(turnID: offlineCueTurn)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.speech()
        try #require(await fixture.until {
            fixture.recorder.events.contains(.assistantSpeechStarted) && fixture.audio.playbackWaiterCount == 1
        })
        let oldSpeech = try #require(fixture.audio.enqueuedItems.last?.turnID)
        let recovered = ConversationEvent.assistantCue(AvatarCue(emotion: .happy, action: .notice, hold: true))
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await fixture.until { fixture.recorder.events.contains(recovered) })
        let events = fixture.recorder.events
        let ended = try #require(events.firstIndex(of: .assistantSpeechEnded))
        let cue = try #require(events.firstIndex(of: recovered))
        #expect(ended < cue)
        #expect(events.count { $0 == .assistantSpeechEnded } == 1)
        #expect(fixture.audio.cancelledTurnIDs.contains(oldSpeech))
        #expect(fixture.cloud.withLock { $0.allSatisfy { $0.sentChunkCount == 0 && $0.finishUserTurnCount == 0 } })
        await fixture.engine.stop()
    }

    @Test func failedSynthesisKeepsActionAndEmptyTranscriptionLeavesGateReady() async throws {
        let broken = OfflineTestFixture(failingText: "看我转一圈！")
        let brokenEvents = try await broken.start()
        defer { brokenEvents.cancel() }
        broken.path.continuation.yield(.unavailable)
        try #require(await broken.until { broken.recorder.events.contains(.assistantCueEnded) })
        broken.speech()
        try #require(await broken.until { broken.recorder.events.contains(.assistantSpeechEnded) })
        #expect(broken.recorder.events.contains(.assistantAction(.spin)))
        #expect(broken.audio.enqueuedItems.count == 1)
        #expect(await broken.engine.currentDiagnostics().offlineStatus == .voice)
        await broken.engine.stop()

        let empty = OfflineTestFixture(transcript: nil)
        let emptyEvents = try await empty.start()
        defer { emptyEvents.cancel() }
        empty.path.continuation.yield(.unavailable)
        try #require(await empty.until { empty.recorder.events.contains(.assistantCueEnded) })
        empty.speech()
        try #require(await empty.until { empty.recorder.events.contains(.assistantSpeechEnded) })
        #expect(!empty.recorder.events.contains { if case .userTranscript = $0 { true } else { false } })
        #expect(empty.tts.requests.withLock { $0 }.count == 1)
        #expect(await empty.engine.currentDiagnostics().gateState == .closed())
        #expect(await empty.engine.currentDiagnostics().offlineStatus == .voice)
        await empty.engine.stop()
    }
}

extension OfflineEngineTests {
    @Test func capturedOfflineFramesCannotUploadAfterHandoff() async throws {
        let fixture = OfflineTestFixture()
        let task = try await fixture.start()
        defer { task.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        let offlineCaptureTime = mach_absolute_time()
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await fixture.until { fixture.recorder.events.count { $0 == .assistantCueEnded } == 2 })

        let recovery = try #require(fixture.cloud.withLock { $0.last })
        let initialCount = await fixture.engine.processedInputChunkCount()
        fixture.speech(hostTime: offlineCaptureTime)
        for _ in 0..<25_000 {
            if await fixture.engine.processedInputChunkCount() >= initialCount + 50 { break }
            await Task.yield()
        }
        #expect(await fixture.engine.processedInputChunkCount() == initialCount + 50)
        #expect(recovery.sentChunkCount == 0)
        #expect(recovery.finishUserTurnCount == 0)

        fixture.speech(hostTime: mach_absolute_time())
        try #require(await fixture.until { recovery.finishUserTurnCount == 1 })
        #expect(recovery.sentChunkCount > 0)
        await fixture.engine.stop()
    }
}

private actor OfflineTestLatch {
    private(set) var entered = false
    private var released = false
    private var waiter: CheckedContinuation<Void, Never>?

    func hold() async {
        entered = true
        guard !released else { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func release() {
        released = true
        waiter?.resume()
        waiter = nil
    }
}

private final class HeldFlushAudio: AudioIO {
    let base = FakeAudioIO(simulatedPlaybackDelay: .seconds(60))
    private let nextFlush = OSAllocatedUnfairLock(initialState: Optional<OfflineTestLatch>.none)

    func holdNextFlush(_ gate: OfflineTestLatch) { nextFlush.withLock { $0 = gate } }

    var input: AsyncStream<AudioChunk> { base.input }
    var outputLevel: AsyncStream<Float> { base.outputLevel }
    var isPlaying: Bool { get async { await base.isPlaying } }
    func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async {
        await base.enqueue(chunk, turnID: turnID, interruptible: interruptible)
    }
    func flush() async {
        let gate = nextFlush.withLock { value in
            defer { value = nil }
            return value
        }
        await gate?.hold()
        await base.flush()
    }
    func cancel(turnID: UUID) async { await base.cancel(turnID: turnID) }
    func start() async throws { try await base.start() }
    func stop() async { await base.stop() }
    func waitForTurnPlaybackEnd(_ turnID: UUID) async { await base.waitForTurnPlaybackEnd(turnID) }
}

private final class OfflineTestProbe: RealtimeTextSession {
    let output: AsyncThrowingStream<RealtimeOutput, Error>
    private let continuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation
    let connect = OfflineTestLatch()
    let closes = OSAllocatedUnfairLock(initialState: 0)
    let cancelResponses = OSAllocatedUnfairLock(initialState: 0)
    let clears = OSAllocatedUnfairLock(initialState: 0)

    init() { (output, continuation) = AsyncThrowingStream.makeStream() }
    func connect(instructions: String) async throws { await connect.hold() }
    func send(_ audio: AudioChunk) async throws {}
    func finishUserTurn() async throws {}
    func cancelResponse() async { cancelResponses.withLock { $0 += 1 } }
    func clearInputBuffer() async { clears.withLock { $0 += 1 } }
    func close() async {
        closes.withLock { $0 += 1 }
        await connect.release()
        continuation.finish()
    }
}

private func waitForOfflineTest(_ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<25_000 {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

extension OfflineEngineTests {
    @Test func spokenMuteCancelsPendingProbeAndUnmuteRestartsOnTheSamePath() async throws {
        let recognizer = FakeStopPhraseRecognizer()
        let stale = OfflineTestProbe()
        let next = OfflineTestProbe()
        await next.connect.release()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let fixture = OfflineTestFixture(stopPhraseRecognizer: recognizer, sessionFactory: {
            let index = calls.withLock { count in
                defer { count += 1 }
                return count
            }
            if index == 1 { return stale }
            if index == 2 { return next }
            return FakeRealtimeTextSession(scriptedOutputs: [])
        })
        let events = try await fixture.start()
        defer { events.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await waitForOfflineTest { await stale.connect.entered })

        fixture.voicedFrames()
        try #require(await fixture.until { recognizer.activeStopPhrases.contains("静音") })
        recognizer.emitTranscript("静音", isFinal: true)
        fixture.silenceFrames()
        try #require(await waitForOfflineTest { await fixture.engine.currentDiagnostics().gateState == .muted })
        await stale.connect.release()
        try #require(await fixture.until { stale.closes.withLock { $0 } == 1 })
        #expect(!fixture.recorder.events.contains(.assistantCue(AvatarCue(emotion: .happy, action: .notice, hold: true))))
        fixture.engine.setMuted(false)
        try #require(await waitForOfflineTest { await next.connect.entered })
        #expect(await waitForOfflineTest { await fixture.engine.currentDiagnostics().connectionState == .connected })
        #expect(calls.withLock { $0 } == 3)
        await fixture.engine.stop()
    }

    @Test(arguments: ["小瓜", "小瓜，转个圈"])
    func offlineWakeReplaysOnlyTheCommandSemantics(_ utterance: String) async throws {
        let recognizer = FakeStopPhraseRecognizer()
        let fixture = OfflineTestFixture(transcript: utterance, stopPhraseRecognizer: recognizer)
        let events = try await fixture.start()
        defer { events.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.engine.setMuted(true)
        try #require(await waitForOfflineTest { await fixture.engine.currentDiagnostics().gateState == .muted })
        fixture.voicedFrames()
        try #require(await fixture.until { recognizer.activeStopPhrases.contains("小瓜") })
        recognizer.emitTranscript("小瓜")
        try #require(await fixture.until { fixture.recorder.events.contains(.userSpeechStarted) })
        fixture.voicedFrames()
        fixture.silenceFrames()
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantSpeechEnded) })

        let shouldSpin = utterance != "小瓜"
        #expect(fixture.recorder.events.contains(.assistantAction(.spin)) == shouldSpin)
        #expect(fixture.tts.requests.withLock { $0 } == (shouldSpin
             ? ["网好像断了，不过我还在这儿陪你。", "看我转一圈！"]
             : ["网好像断了，不过我还在这儿陪你。"]))
        await fixture.engine.stop()
    }

    @Test func ordinaryOfflineTurnKeepsLeadingWakeWordForTheAnchoredMatcher() async throws {
        let fixture = OfflineTestFixture(transcript: "小瓜，转个圈")
        let events = try await fixture.start()
        defer { events.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.speech()
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantSpeechEnded) })
        #expect(!fixture.recorder.events.contains(.assistantAction(.spin)))
        #expect(fixture.tts.requests.withLock { $0.last } == "这个等网好了我们再聊吧。")
        await fixture.engine.stop()
    }

    @Test func recoveryHandoffWaitsForAnExplicitInterruptionAlreadyFlushing() async throws {
        let heldAudio = HeldFlushAudio()
        let probe = OfflineTestProbe()
        let calls = OSAllocatedUnfairLock(initialState: 0)
        let fixture = OfflineTestFixture(audioWrapper: heldAudio, sessionFactory: {
            let index = calls.withLock { count in
                defer { count += 1 }
                return count
            }
            if index == 1 { return probe }
            return FakeRealtimeTextSession(scriptedOutputs: [])
        })
        let events = try await fixture.start()
        defer { events.cancel() }
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.audio.playbackWaiterCount == 1 })
        await fixture.audio.cancel(turnID: try #require(fixture.audio.enqueuedItems.first?.turnID))
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        fixture.speech()
        try #require(await fixture.until {
            fixture.recorder.events.contains(.assistantSpeechStarted) && fixture.audio.playbackWaiterCount == 1
        })

        let flush = OfflineTestLatch()
        heldAudio.holdNextFlush(flush)
        fixture.engine.interrupt()
        try #require(await waitForOfflineTest { await flush.entered })
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await waitForOfflineTest { await probe.connect.entered })
        await probe.connect.release()
        let recovery = ConversationEvent.assistantCue(AvatarCue(emotion: .happy, action: .notice, hold: true))
        #expect(!(await fixture.until { fixture.recorder.events.contains(recovery) }))
        await flush.release()
        try #require(await fixture.until { fixture.recorder.events.contains(recovery) })
        let result = fixture.recorder.events
        #expect(result.count { $0 == .assistantSpeechEnded } == 1)
        #expect(try #require(result.firstIndex(of: .assistantSpeechEnded)) < #require(result.firstIndex(of: recovery)))
        #expect(probe.cancelResponses.withLock { $0 } == 0)
        #expect(probe.clears.withLock { $0 } == 0)
        await fixture.engine.stop()
    }

    @Test func pendingPermissionCapablePreparationCannotStartAfterPathLoss() async throws {
        let recognizer = FakeStopPhraseRecognizer()
        let preparation = OfflineTestLatch()
        let fixture = OfflineTestFixture(stopPhraseRecognizer: recognizer, stopPhrasePreparation: .init(
            canPrepareWithoutPrompt: { false },
            beforePrepare: { await preparation.hold() }
        ))
        let events = try await fixture.start()
        defer { events.cancel() }
        try #require(await waitForOfflineTest { await preparation.entered })
        fixture.path.continuation.yield(.unavailable)
        try #require(await fixture.until { fixture.recorder.events.contains(.assistantCueEnded) })
        await preparation.release()
        #expect(!(await fixture.until { recognizer.prepareCount > 0 }))
        fixture.path.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        try #require(await fixture.until { recognizer.prepareCount == 1 })
        await fixture.engine.stop()
    }

    @Test("004 US3 3A：离线引擎接入就绪 PresetCacheStore 零转换复用预合成音频，stale 自动回退系统 TTS")
    func offlineEngineReusesReadyPresetCacheAndFallsBackWhenStale() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("minimate-offline-preset-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = PresetCacheStore(rootDirectory: root, catalog: .bundled)
        let v1 = PresetCacheIdentity(vendor: "mock-tts", voice: "v1", catalogVersion: PresetCatalog.bundled.catalogVersion)
        let synth = DefaultPresetSynthesizer(
            cacheStore: store,
            identityProvider: { v1 },
            ttsProviderFactory: { FakeTTSProvider(millisecondsPerCharacter: 20) }
        )
        for try await _ in synth.synthesizeAll() {}

        // 场景 A：缓存就绪 → 断网提示与离线动作均直接命中预合成 WAV，SystemTTS 0 请求
        let audioReady = FakeAudioIO()
        let systemTTSReady = OfflineTestTTS()
        let pathReady = AsyncStream<ConversationNetworkPath>.makeStream()
        let recorderReady = OfflineEventRecorder()
        let depsReady = OfflineConversationDependencies(
            transcriber: StubLocalTranscriber(available: true, transcript: "转个圈"),
            tts: systemTTSReady,
            paths: { pathReady.stream }
        )
        let engineReady = OfflineConversationEngine(
            audioIO: audioReady,
            sessionFactory: { FakeRealtimeTextSession(scriptedOutputs: []) },
            ttsProvider: OfflineTestTTS(),
            offline: depsReady,
            presetCacheStore: store,
            presetIdentityProvider: { v1 }
        )
        let eventsTaskReady = Task {
            for await event in engineReady.events { recorderReady.append(event) }
        }
        defer { eventsTaskReady.cancel() }
        try await engineReady.start(context: SessionContext(persona: Persona(
            name: "测试", description: "温柔", addressUserAs: "朋友", rules: []
        )))
        pathReady.continuation.yield(.unavailable)
        try #require(await waitForOfflineTest { recorderReady.events.contains(.assistantCueEnded) })
        let sound = (0..<320).map { Int16(sin(2 * Double.pi * 440 * Double($0) / 16_000) * 8_000) }
        for _ in 0..<8 { audioReady.emitInput(AudioChunk(samples: sound, sampleRate: 16_000)) }
        for _ in 0..<42 { audioReady.emitInput(AudioChunk(samples: [Int16](repeating: 0, count: 320), sampleRate: 16_000)) }
        try #require(await waitForOfflineTest { recorderReady.events.contains(.assistantSpeechEnded) })
        #expect(systemTTSReady.requests.withLock { $0.isEmpty })
        #expect(audioReady.enqueuedItems.count >= 2)
        await engineReady.stop()

        // 场景 B：音色切换导致缓存 .stale → 自动回退 SystemTTS
        let v2 = PresetCacheIdentity(vendor: "mock-tts", voice: "v2", catalogVersion: PresetCatalog.bundled.catalogVersion)
        let audioStale = FakeAudioIO()
        let systemTTSStale = OfflineTestTTS()
        let pathStale = AsyncStream<ConversationNetworkPath>.makeStream()
        let recorderStale = OfflineEventRecorder()
        let depsStale = OfflineConversationDependencies(
            transcriber: StubLocalTranscriber(available: true, transcript: "转个圈"),
            tts: systemTTSStale,
            paths: { pathStale.stream }
        )
        let engineStale = OfflineConversationEngine(
            audioIO: audioStale,
            sessionFactory: { FakeRealtimeTextSession(scriptedOutputs: []) },
            ttsProvider: OfflineTestTTS(),
            offline: depsStale,
            presetCacheStore: store,
            presetIdentityProvider: { v2 }
        )
        let eventsTaskStale = Task {
            for await event in engineStale.events { recorderStale.append(event) }
        }
        defer { eventsTaskStale.cancel() }
        try await engineStale.start(context: SessionContext(persona: Persona(
            name: "测试", description: "温柔", addressUserAs: "朋友", rules: []
        )))
        pathStale.continuation.yield(.unavailable)
        try #require(await waitForOfflineTest { recorderStale.events.contains(.assistantCueEnded) })
        for _ in 0..<8 { audioStale.emitInput(AudioChunk(samples: sound, sampleRate: 16_000)) }
        for _ in 0..<42 { audioStale.emitInput(AudioChunk(samples: [Int16](repeating: 0, count: 320), sampleRate: 16_000)) }
        try #require(await waitForOfflineTest { recorderStale.events.contains(.assistantSpeechEnded) })
        #expect(systemTTSStale.requests.withLock { $0.count } == 2)
        await engineStale.stop()
    }
}
