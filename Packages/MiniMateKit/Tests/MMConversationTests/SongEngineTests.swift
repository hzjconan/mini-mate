import Foundation
import os
import Testing
@testable import MMConversation
import MMAudio
import MMCore

private struct SongTestFailure: Error, Sendable {}

// MARK: - Deterministic test infrastructure (file-private)

private final class SongManualClock: MMCore.Clock, @unchecked Sendable {
    private struct Waiter {
        let target: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: TimeInterval = 2_000.0
        var waiters: [UUID: Waiter] = [:]
        var sleepRequests: [TimeInterval] = []
        var cancelledWaiterIDs: Set<UUID> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Date { Date(timeIntervalSince1970: state.withLock { $0.now }) }
    var nowSeconds: TimeInterval { state.withLock { $0.now } }
    var sleepRequests: [TimeInterval] { state.withLock { $0.sleepRequests } }
    var activeWaiterCount: Int { state.withLock { $0.waiters.count } }

    func sleep(for duration: Duration) async throws {
        let seconds = Self.seconds(from: duration)
        guard seconds > 0 else { return }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum RegistrationResult {
                    case resumeImmediately
                    case resumeCancellation
                    case waiting
                }
                let registration = state.withLock { s -> RegistrationResult in
                    s.sleepRequests.append(seconds)
                    if s.cancelledWaiterIDs.remove(id) != nil {
                        return .resumeCancellation
                    }
                    let target = s.now + seconds
                    if target <= s.now + 1e-12 {
                        return .resumeImmediately
                    }
                    s.waiters[id] = Waiter(target: target, continuation: continuation)
                    return .waiting
                }
                switch registration {
                case .resumeImmediately:
                    continuation.resume()
                case .resumeCancellation:
                    continuation.resume(throwing: CancellationError())
                case .waiting:
                    break
                }
            }
        } onCancel: {
            let waiter = state.withLock { s -> Waiter? in
                if let waiter = s.waiters.removeValue(forKey: id) {
                    return waiter
                }
                s.cancelledWaiterIDs.insert(id)
                return nil
            }
            waiter?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by seconds: TimeInterval) {
        let ready = state.withLock { s -> [Waiter] in
            s.now += seconds
            let readyIDs = s.waiters.filter { $0.value.target <= s.now + 1e-12 }.map(\.key)
            return readyIDs.compactMap { s.waiters.removeValue(forKey: $0) }
        }
        for waiter in ready {
            waiter.continuation.resume()
        }
    }

    private static func seconds(from duration: Duration) -> TimeInterval {
        let components = duration.components
        return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}

private final class SongControlledSession: RealtimeTextSession, @unchecked Sendable {
    private struct State {
        var connected = false
        var instructions: [String] = []
        var connectCount = 0
        var finishUserTurnCount = 0
        var cancelCount = 0
        var clearCount = 0
        var closeCount = 0
        var suspendedCloseCount = 0
        var closeReleased = false
        var closeContinuations: [CheckedContinuation<Void, Never>] = []
        var instructionsUpdates: [String] = []
        var updateInstructionsAttemptCount = 0
        var updateInstructionsSuspended = false
        var updateInstructionsReleased = false
        var updateInstructionsContinuations: [CheckedContinuation<Void, Never>] = []
        var continuation: AsyncThrowingStream<RealtimeOutput, any Error>.Continuation
    }

    private let updateInstructionsError: (any Error)?
    private let suspendsClose: Bool
    private let suspendsUpdateInstructions: Bool
    private let state: OSAllocatedUnfairLock<State>
    let output: AsyncThrowingStream<RealtimeOutput, any Error>

    init(
        updateInstructionsError: (any Error)? = nil,
        suspendsClose: Bool = false,
        suspendsUpdateInstructions: Bool = false
    ) {
        self.updateInstructionsError = updateInstructionsError
        self.suspendsClose = suspendsClose
        self.suspendsUpdateInstructions = suspendsUpdateInstructions
        let pair = AsyncThrowingStream<RealtimeOutput, any Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.output = pair.0
        self.state = OSAllocatedUnfairLock(initialState: State(continuation: pair.1))
    }

    deinit {
        releaseClose()
        releaseUpdateInstructions()
    }

    var instructions: [String] { state.withLock { $0.instructions } }
    var connectCount: Int { state.withLock { $0.connectCount } }
    var finishUserTurnCount: Int { state.withLock { $0.finishUserTurnCount } }
    var cancelCount: Int { state.withLock { $0.cancelCount } }
    var clearCount: Int { state.withLock { $0.clearCount } }
    var instructionsUpdates: [String] { state.withLock { $0.instructionsUpdates } }
    var updateInstructionsAttemptCount: Int { state.withLock { $0.updateInstructionsAttemptCount } }
    var isUpdateInstructionsSuspended: Bool { state.withLock { $0.updateInstructionsSuspended } }
    var suspendedCloseCount: Int { state.withLock { $0.suspendedCloseCount } }

    func releaseUpdateInstructions() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.updateInstructionsReleased = true
            s.updateInstructionsSuspended = false
            let list = s.updateInstructionsContinuations
            s.updateInstructionsContinuations.removeAll()
            return list
        }
        for continuation in continuations { continuation.resume() }
    }

    func releaseClose() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.closeReleased = true
            let list = s.closeContinuations
            s.closeContinuations.removeAll()
            return list
        }
        for continuation in continuations { continuation.resume() }
    }

    func connect(instructions: String) async throws {
        state.withLock { s in
            s.connectCount += 1
            s.instructions.append(instructions)
            s.connected = true
        }
    }

    func send(_ audio: AudioChunk) async throws {
        let connected = state.withLock { $0.connected }
        guard connected else { throw RealtimeError.notConnected }
    }

    func finishUserTurn() async throws {
        let connected = state.withLock { s -> Bool in
            guard s.connected else { return false }
            s.finishUserTurnCount += 1
            return true
        }
        guard connected else { throw RealtimeError.notConnected }
    }

    func cancelResponse() async {
        state.withLock { $0.cancelCount += 1 }
    }

    func clearInputBuffer() async {
        state.withLock { $0.clearCount += 1 }
    }

    func updateInstructions(_ instructions: String) async throws {
        let connected = state.withLock { s -> Bool in
            s.updateInstructionsAttemptCount += 1
            guard s.connected else { return false }
            s.instructionsUpdates.append(instructions)
            return true
        }
        guard connected else { throw RealtimeError.notConnected }
        if let updateInstructionsError {
            throw updateInstructionsError
        }
        if suspendsUpdateInstructions {
            await withCheckedContinuation { continuation in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if s.updateInstructionsReleased { return true }
                    s.updateInstructionsSuspended = true
                    s.updateInstructionsContinuations.append(continuation)
                    return false
                }
                if shouldResumeNow { continuation.resume() }
            }
        }
    }

    func close() async {
        state.withLock { s in
            s.connected = false
            s.closeCount += 1
        }
        guard suspendsClose else { return }
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { s -> Bool in
                if s.closeReleased { return true }
                s.suspendedCloseCount += 1
                s.closeContinuations.append(continuation)
                return false
            }
            if resumeImmediately { continuation.resume() }
        }
    }

    func emit(_ output: RealtimeOutput) {
        _ = state.withLock { $0.continuation.yield(output) }
    }

    func finishOutput(throwing error: any Error) {
        state.withLock { $0.continuation.finish(throwing: error) }
    }
}

private final class SongSessionFactoryBox: @unchecked Sendable {
    private let state: OSAllocatedUnfairLock<[SongControlledSession]>

    init(sessions: [SongControlledSession]) {
        self.state = OSAllocatedUnfairLock(initialState: sessions)
    }

    func makeSession() throws -> any RealtimeTextSession {
        state.withLock { list in
            if !list.isEmpty { return list.removeFirst() }
            return SongControlledSession()
        }
    }
}

private final class SongEventRecorder: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [ConversationEvent]())
    var events: [ConversationEvent] { state.withLock { $0 } }
    func append(_ event: ConversationEvent) { state.withLock { $0.append(event) } }
    func count(of target: ConversationEvent) -> Int { events.filter { $0 == target }.count }
}

private final class SongRecordedEvents: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
    func append(_ event: ConversationRecordingEvent) { storage.withLock { $0.append(event) } }
    var turns: [RecordedTurn] {
        storage.withLock { events in
            events.compactMap { if case .turnFinished(_, let turn) = $0 { turn } else { nil } }
        }
    }
}

private struct SongStubLocalTranscriber: LocalTranscriber {
    func isAvailable() async -> Bool { true }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? { "你好" }
}

private func spinUntil(maxIterations: Int = 2_000, _ condition: @Sendable () -> Bool) async -> Bool {
    for _ in 0..<maxIterations {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

private func spinUntilAsync(maxIterations: Int = 2_000, _ condition: @Sendable () async -> Bool) async -> Bool {
    for _ in 0..<maxIterations {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return await condition()
}

private func makeSongPersona() -> Persona {
    Persona(name: "小瓜", description: "温柔爱唱歌", addressUserAs: "朋友", rules: ["只输出测试文字"])
}

private func makeSineChunk(
    dbfs: Double = -20,
    duration: TimeInterval = 0.02,
    sampleRate: Int = 16_000,
    hostTime: UInt64 = 0
) -> AudioChunk {
    let amplitude = 32768.0 * pow(10.0, dbfs / 20.0) * sqrt(2.0)
    let count = Int((Double(sampleRate) * duration).rounded())
    let samples = (0..<count).map { index -> Int16 in
        let value = sin(2.0 * .pi * 440.0 * Double(index) / Double(sampleRate)) * amplitude
        return Int16(max(Double(Int16.min), min(Double(Int16.max), value.rounded())))
    }
    return AudioChunk(samples: samples, sampleRate: sampleRate, hostTime: hostTime)
}

private func makeSilenceChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000) -> AudioChunk {
    AudioChunk(samples: [Int16](repeating: 0, count: Int((Double(sampleRate) * duration).rounded())), sampleRate: sampleRate)
}

private func makeSongAudio(duration: TimeInterval = 3.0, sampleRate: Int = 24_000) -> SongAudio {
    let sampleCount = Int((Double(sampleRate) * duration).rounded())
    let samples = (0..<sampleCount).map { index -> Int16 in
        Int16(sin(2.0 * .pi * 440.0 * Double(index) / Double(sampleRate)) * 8_000.0)
    }
    return SongAudio(
        chunk: AudioChunk(samples: samples, sampleRate: sampleRate),
        duration: duration,
        routeID: "fake-renderer",
        voiceID: "xiaogua-sing",
        sha256: "abc123"
    )
}

private func makeSongRequest(
    songID: UUID = UUID(),
    duration: TimeInterval = 3.0,
    introLine: String? = "这首歌送给你听。",
    introEmotion: EmotionTag = .happy,
    songEmotion: EmotionTag = .gentle,
    openingAction: ActionTag? = .wave,
    closingAction: ActionTag? = .nod,
    origin: SongPerformanceOrigin = .newSong,
    title: String = "晚风里的橘子糖"
) -> SongPerformanceRequest {
    let audio = makeSongAudio(duration: duration)
    let note = SongContextNote(
        songID: songID,
        title: title,
        lyricsPlainText: "晚风轻轻吹过窗台，橘子糖在口袋里发亮",
        reasonLine: "听你说今天有点累，想给你唱首轻快的歌",
        origin: origin
    )
    return SongPerformanceRequest(
        songID: songID,
        audio: audio,
        songEmotion: songEmotion,
        introLine: introLine,
        introEmotion: introEmotion,
        openingAction: openingAction,
        closingAction: closingAction,
        origin: origin,
        contextNote: note
    )
}

private func makeSongHarnessEngine(
    audioIO: any AudioIO,
    sessionFactory: SongSessionFactoryBox,
    tts: any TTSProvider,
    clock: SongManualClock,
    stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil,
    recorded: SongRecordedEvents? = nil
) -> RealtimeTextConversationEngine {
    RealtimeTextConversationEngine(
        audioIO: audioIO,
        sessionFactory: { try sessionFactory.makeSession() },
        ttsProvider: tts,
        voiceGateFactory: { kind, params in
            switch kind {
            case .energy: return EnergyVoiceGate(params: params)
            case .speechDetector: return SpeechDetectorGate(params: params, enableSystemAnalyzer: false)
            }
        },
        stopPhraseRecognizer: stopPhraseRecognizer,
        clock: clock,
        config: RealtimeTextConversationEngineConfig(
            driverID: "song-controlled-realtime",
            reconnectDelays: [.milliseconds(500), .seconds(1)],
            connectTimeout: .seconds(10),
            maxRecentTurns: 20,
            voiceGateKind: .energy
        ),
        onRecordingEvent: recorded.map { recorder in
            { @Sendable event in recorder.append(event) }
        }
    )
}

@Suite("011 Song Engine")
struct SongEngineTests {
    // MARK: - T030: performSong lifecycle, chunking, events, preconditions

    @Test("T030: performSong 播放开场白与 ≤200ms 切片歌曲音频，触发开闭幕动作并排除记忆与指标")
    func performSongPlaysIntroAndChunkedSongWithEventsAndClosingAction() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 20, clock: clock)
        let recorded = SongRecordedEvents()
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            recorded: recorded
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let request = makeSongRequest(
            songID: songID,
            duration: 3.0,
            introLine: "这首歌送给你听。",
            introEmotion: .happy,
            songEmotion: .gentle,
            openingAction: .wave,
            closingAction: .nod,
            origin: .newSong
        )

        let result = await engine.performSong(request)
        #expect(result == .started(songID: songID))

        let outcome = await engine.waitForSongEnd(songID)
        #expect(outcome == .completed)
        // 歌曲已结束后再查询 waitForSongEnd 仍应返回最终结果；未知 songID 返回 nil。
        #expect(await engine.waitForSongEnd(songID) == .completed)
        #expect(await engine.waitForSongEnd(UUID()) == nil)

        // 校验全部入队切片均 interruptible 且歌曲切片 ≤ 200ms（24kHz 下 4800 样本）。
        let enqueued = audioIO.enqueuedItems
        #expect(!enqueued.isEmpty)
        #expect(enqueued.allSatisfy { $0.interruptible })
        #expect(Set(enqueued.map(\.turnID)).count == 1)
        let maxAllowedSamples = 4_800
        #expect(enqueued.allSatisfy { $0.chunk.samples.count <= maxAllowedSamples })
        // 3.0s @ 24kHz = 72000 样本 → 歌曲本体至少 15 个切片（另加开场白切片）。
        let totalSongSamples = enqueued.reduce(0) { $0 + $1.chunk.samples.count }
        #expect(totalSongSamples >= 72_000)

        // 事件顺序：speechStarted -> happy/wave -> gentle -> nod -> speechEnded
        let events = recorder.events
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)
        #expect(recorder.count(of: .assistantAction(.wave)) == 1)
        #expect(recorder.count(of: .assistantAction(.nod)) == 1)
        let startIdx = try #require(events.firstIndex(of: .assistantSpeechStarted))
        let waveIdx = try #require(events.firstIndex(of: .assistantAction(.wave)))
        let gentleIdx = try #require(events.firstIndex(of: .assistantEmotion(.gentle)))
        let nodIdx = try #require(events.firstIndex(of: .assistantAction(.nod)))
        let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))
        #expect(startIdx < gentleIdx)
        #expect(waveIdx < nodIdx)
        #expect(gentleIdx < nodIdx)
        #expect(nodIdx < endIdx)

        // 排除记忆与真实对话延迟指标（SP-3, SP-8）
        #expect(recorded.turns.isEmpty)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.answerMetricKey) == 0)
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.bargeInMetricKey) == 0)
        #expect(diagnostics.songContextSyncStatus == .synced)
        #expect(diagnostics.isSongContextNoteActive == true)
        #expect(diagnostics.lastSongOrigin == .newSong)

        let record = try #require(diagnostics.recentTurns.first { $0.songID == songID })
        #expect(record.songOrigin == .newSong)
        #expect(record.songNotice == nil)
        #expect(record.metrics.firstAudioChunkAt == nil)
        await engine.stop()
    }

    @Test("T030: 无开场白时直接播放歌曲，零 TTS 请求，开幕动作在起唱时触发")
    func performSongWithoutIntroEmitsOpeningActionAtSongStart() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeSongHarnessEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let request = makeSongRequest(
            songID: songID,
            duration: 0.6,
            introLine: nil,
            songEmotion: .playful,
            openingAction: .wave,
            closingAction: .nod,
            origin: .replay
        )
        let result = await engine.performSong(request)
        #expect(result == .started(songID: songID))
        #expect(await engine.waitForSongEnd(songID) == .completed)
        #expect(tts.recordedRequests.isEmpty)
        #expect(recorder.count(of: .assistantEmotion(.playful)) == 1)
        #expect(recorder.count(of: .assistantAction(.wave)) == 1)
        #expect(recorder.count(of: .assistantAction(.nod)) == 1)
        #expect(await engine.currentDiagnostics().lastSongOrigin == .replay)
        await engine.stop()
    }

    @Test("T030/SP-4: 开场白 TTS 失败时跳过开场白继续播放歌曲")
    func introLineTTSFailureStillPlaysSongAudio() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 10,
            clock: clock,
            failureRule: { _, _ in SongTestFailure() }
        )
        let engine = makeSongHarnessEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let request = makeSongRequest(songID: songID, duration: 0.5, introLine: "开场白失败测试")
        let result = await engine.performSong(request)
        #expect(result == .started(songID: songID))
        #expect(await engine.waitForSongEnd(songID) == .completed)
        #expect(!audioIO.enqueuedItems.isEmpty)
        #expect(await engine.currentDiagnostics().isSongContextNoteActive == true)
        await engine.stop()
    }

    @Test("T030/SP-2: 未连接、空音频、忙碌、静音/暂停与离线拒绝返回准确原因且零副作用")
    func performSongPreconditionRejections() async throws {
        // 1. 未启动 -> .notConnected
        do {
            let clock = SongManualClock()
            let session = SongControlledSession()
            let engine = makeSongHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SongSessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock
            )
            let result = await engine.performSong(makeSongRequest())
            #expect(result == .rejected(.notConnected))
            #expect(session.instructionsUpdates.isEmpty)
        }

        // 2. 空音频 -> .emptyAudio
        do {
            let clock = SongManualClock()
            let session = SongControlledSession()
            let engine = makeSongHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SongSessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock
            )
            try await engine.start(context: SessionContext(persona: makeSongPersona()))
            var req = makeSongRequest(duration: 0)
            req.audio = SongAudio(
                chunk: AudioChunk(samples: [], sampleRate: 24_000),
                duration: 0,
                routeID: "fake",
                voiceID: "v",
                sha256: "empty"
            )
            let result = await engine.performSong(req)
            #expect(result == .rejected(.emptyAudio))
            #expect(session.instructionsUpdates.isEmpty)
            await engine.stop()
        }

        // 3. 并发 / 忙碌 -> .engineBusy
        do {
            let clock = SongManualClock()
            let session = SongControlledSession(suspendsUpdateInstructions: true)
            let engine = makeSongHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SongSessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock
            )
            try await engine.start(context: SessionContext(persona: makeSongPersona()))
            let firstTask = Task { await engine.performSong(makeSongRequest(duration: 0.4, introLine: nil)) }
            #expect(await spinUntil { session.isUpdateInstructionsSuspended })
            let concurrent = await engine.performSong(makeSongRequest(duration: 0.4, introLine: nil))
            #expect(concurrent == .rejected(.engineBusy))
            session.releaseUpdateInstructions()
            _ = await firstTask.value
            await engine.stop()
        }

        // 4. 静音 / 暂停 -> .mutedOrPaused
        do {
            let clock = SongManualClock()
            let session = SongControlledSession(suspendsClose: true)
            let engine = makeSongHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SongSessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock
            )
            try await engine.start(context: SessionContext(persona: makeSongPersona()))
            engine.setMuted(true)
            #expect(await spinUntil { session.suspendedCloseCount == 1 })
            let result = await engine.performSong(makeSongRequest(duration: 0.4, introLine: nil))
            #expect(result == .rejected(.mutedOrPaused))
            session.releaseClose()
            await engine.stop()
        }

        // 5. 离线传输 -> .offlineTransport（通过 OfflineConversationEngine 转发验证）
        do {
            let clock = SongManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = SongControlledSession()
            let path = AsyncStream<ConversationNetworkPath>.makeStream()
            let deps = OfflineConversationDependencies(
                transcriber: SongStubLocalTranscriber(),
                tts: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
                paths: { [path] in path.stream },
                stopPhrasePreparation: .init(canPrepareWithoutPrompt: { true }, beforePrepare: nil)
            )
            let engine = OfflineConversationEngine(
                audioIO: audioIO,
                sessionFactory: { session },
                ttsProvider: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
                clock: clock,
                config: RealtimeTextConversationEngineConfig(driverID: "offline-song-test"),
                offline: deps
            )
            try await engine.start(context: SessionContext(persona: makeSongPersona()))
            path.continuation.yield(.unavailable)
            #expect(await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.offlineStatus == .voice && d.turnPhase == .idle
            })
            let result = await engine.performSong(makeSongRequest(duration: 0.4, introLine: nil))
            #expect(result == .rejected(.offlineTransport))
            await engine.stop()
        }
    }

    @Test("T030/2A/CX-S3: 开场白期间被打断（歌曲未起唱）返回 interrupted 并丢弃上下文 note")
    func interruptDuringIntroBeforeSongAudioRejectsInterruptedAndDiscardsContextNote() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 80,
            chunkDurationMilliseconds: 20,
            chunkDelay: .seconds(5),
            clock: clock
        )
        let engine = makeSongHarnessEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let request = makeSongRequest(songID: songID, duration: 2.0, introLine: "先听我说一句开场白。")
        let task = Task { await engine.performSong(request) }
        #expect(await spinUntil { tts.recordedRequests.count >= 1 })

        engine.interrupt()
        let result = await task.value
        #expect(result == .rejected(.interrupted))
        #expect(await engine.waitForSongEnd(songID) == nil)
        #expect(await spinUntil { session.instructionsUpdates.count >= 2 })
        #expect(session.instructionsUpdates[0].contains("【刚刚唱过的歌】"))
        #expect(!session.instructionsUpdates[1].contains("【刚刚唱过的歌】"))
        #expect(await engine.currentDiagnostics().isSongContextNoteActive == false)
        await engine.stop()
    }

    // MARK: - T031: 1a/1b/UI interruption & M_bargein

    @Test("T031/SP-6: 歌曲播放中注视期普通说话不打断，仅明确停口令/取消词断播并记 M_bargein")
    func songIgnoresOrdinarySpeechWhenLookingAndStopsOnlyOnExplicitPhrase() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let recorded = SongRecordedEvents()
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer,
            recorded: recorded
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))
        await engine.setUserLookingAtScreenForTesting(true)

        let songID = UUID()
        let request = makeSongRequest(
            songID: songID,
            duration: 5.0,
            introLine: nil,
            openingAction: .wave,
            closingAction: .nod
        )
        let result = await engine.performSong(request)
        #expect(result == .started(songID: songID))
        let waitTask = Task { await engine.waitForSongEnd(songID) }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty })

        // 注视期间持续普通人声（>= 250ms）与普通夸赞转写：绝不走 1a 断播
        for index in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(9000 + index)))
        }
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= 15 })
        stopRecognizer.emitTranscript("好好听呀", isFinal: false)
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 0)
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(audioIO.flushCount == 0)

        // 明确说取消/停播词（如“别唱了”）→ 立即断播并记 M_bargein
        stopRecognizer.emitTranscript("别唱了", isFinal: false)
        let outcome = await waitTask.value
        #expect(outcome == .interrupted(.stopPhrase))
        #expect(audioIO.flushCount >= 1)
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1)
        #expect(recorder.count(of: .assistantAction(.nod)) == 0)
        #expect(recorded.turns.isEmpty)

        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.bargeInMetricKey) == 1)
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.answerMetricKey) == 0)
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        await engine.stop()
    }

    @Test("T031/SP-6: 歌曲播放中支持 1b 停口令打断，waitForSongEnd 返回 .interrupted(.stopPhrase)")
    func songAllows1bStopPhraseAndResolvesInterruptedStopPhrase() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))
        await engine.setUserLookingAtScreenForTesting(false)

        let songID = UUID()
        let request = makeSongRequest(songID: songID, duration: 5.0, introLine: nil, closingAction: .nod)
        #expect(await engine.performSong(request) == .started(songID: songID))
        let waitTask = Task { await engine.waitForSongEnd(songID) }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })
        #expect(await engine.openPlaybackStopPhraseWindowForTesting())

        stopRecognizer.emitTranscript("停一下", isFinal: false)
        let outcome = await waitTask.value
        #expect(outcome == .interrupted(.stopPhrase))
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(recorder.count(of: .assistantAction(.nod)) == 0)
        await engine.stop()
    }

    @Test("T031: UI interrupt() 中止歌曲播放，waitForSongEnd 返回 .cancelled 且不触发谢幕动作")
    func uiInterruptDuringSongResolvesCancelledAndDiscardsClosingAction() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: FakeTTSProvider(clock: clock),
            clock: clock
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        #expect(await engine.performSong(makeSongRequest(songID: songID, duration: 5.0, introLine: nil, closingAction: .nod)) == .started(songID: songID))
        let waitTask = Task { await engine.waitForSongEnd(songID) }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })

        engine.interrupt()
        #expect(await waitTask.value == .cancelled)
        #expect(audioIO.flushCount >= 1)
        #expect(recorder.count(of: .assistantAction(.nod)) == 0)
        await engine.stop()
    }

    // MARK: - T032: setSongComposing & performSongNotice

    @Test("T032/SP-9/1A: setSongComposing 幂等、不阻塞对话与演出，并在开始演出或静音时自动清除")
    func setSongComposingIsIdempotentNonBlockingAndAutoClears() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
            clock: clock
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        engine.setSongComposing(true)
        engine.setSongComposing(true)
        #expect(await spinUntil { recorder.count(of: .assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))) == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))) == 1)
        let diagActive = await engine.currentDiagnostics()
        #expect(diagActive.isSongComposingCueActive == true)
        #expect(diagActive.turnPhase == .idle)

        // 显式关闭幂等
        engine.setSongComposing(false)
        engine.setSongComposing(false)
        #expect(await spinUntil { recorder.count(of: .assistantCueEnded) == 1 })
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantCueEnded) == 1)
        #expect(await engine.currentDiagnostics().isSongComposingCueActive == false)

        // 再次开启后直接 performSong：不被阻塞且自动发 assistantCueEnded
        engine.setSongComposing(true)
        #expect(await spinUntil { recorder.count(of: .assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))) == 2 })
        let songID = UUID()
        let result = await engine.performSong(makeSongRequest(songID: songID, duration: 0.4, introLine: nil))
        #expect(result == .started(songID: songID))
        #expect(await engine.waitForSongEnd(songID) == .completed)
        #expect(recorder.count(of: .assistantCueEnded) == 2)
        #expect(await engine.currentDiagnostics().isSongComposingCueActive == false)

        // 再次开启后静音：自动发 assistantCueEnded
        engine.setSongComposing(true)
        #expect(await spinUntil { recorder.count(of: .assistantCue(AvatarCue(emotion: .neutral, action: .thinking, hold: true))) == 3 })
        engine.setMuted(true)
        #expect(await spinUntil { recorder.count(of: .assistantCueEnded) == 3 })
        #expect(await engine.currentDiagnostics().isSongComposingCueActive == false)
        await engine.stop()
    }

    @Test("T032/SP-10: performSongNotice 播报三种固定说明且不写记忆，TTS 失败拒绝 synthesisUnavailable")
    func performSongNoticePlaysAllThreeNoticesAndRejectsOnTTSFailure() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let recorded = SongRecordedEvents()
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            recorded: recorded
        )
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        for (index, notice) in SongNotice.allCases.enumerated() {
            let result = await engine.performSongNotice(notice)
            guard case .started = result else {
                Issue.record("Expected notice \(notice) to start, got \(result)")
                await engine.stop()
                return
            }
            #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == index + 1 })
            #expect(await spinUntilAsync { await engine.currentDiagnostics().turnPhase == .idle })
        }

        #expect(tts.recordedRequests.map(\.sentence) == SongNotice.allCases.map(\.spokenText))
        #expect(tts.recordedRequests.map(\.emotion) == SongNotice.allCases.map(\.emotion))
        #expect(session.instructionsUpdates.isEmpty)
        #expect(recorded.turns.isEmpty)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.compactMap(\.songNotice) == Array(SongNotice.allCases.reversed()))
        await engine.stop()

        // TTS 失败时返回 .rejected(.synthesisUnavailable)
        let failingTTS = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock, failureRule: { _, _ in SongTestFailure() })
        let failingEngine = makeSongHarnessEngine(
            audioIO: FakeAudioIO(clock: clock),
            sessionFactory: SongSessionFactoryBox(sessions: [SongControlledSession()]),
            tts: failingTTS,
            clock: clock
        )
        try await failingEngine.start(context: SessionContext(persona: makeSongPersona()))
        let failResult = await failingEngine.performSongNotice(.compositionFailed)
        #expect(failResult == .rejected(.synthesisUnavailable))
        await failingEngine.stop()
    }

    // MARK: - T033: Context Sync (CX-S1..CX-S5)

    @Test("T033/CX-S1..S5: 唱后上下文跨重连保留并在首次后续真实轮次后自动清空")
    func songContextSyncPersistsAcrossReconnectAndClearsAfterFirstFollowupTurn() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let firstSession = SongControlledSession()
        let secondSession = SongControlledSession()
        let thirdSession = SongControlledSession()
        let factory = SongSessionFactoryBox(sessions: [firstSession, secondSession, thirdSession])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeSongHarnessEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = SongEventRecorder()
        let eventTask = Task {
            for await event in engine.events { recorder.append(event) }
        }
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let request = makeSongRequest(songID: songID, duration: 0.4, introLine: nil, title: "星光晚安曲")
        #expect(await engine.performSong(request) == .started(songID: songID))
        #expect(await engine.waitForSongEnd(songID) == .completed)
        #expect(firstSession.instructionsUpdates.count == 1)
        #expect(firstSession.instructionsUpdates[0].contains("【刚刚唱过的歌】"))
        #expect(firstSession.instructionsUpdates[0].contains("《星光晚安曲》"))
        #expect(await engine.currentDiagnostics().isSongContextNoteActive == true)

        // 首次后续轮次前发生重连：新 session connect 必须保留歌曲上下文（CX-S5）
        firstSession.finishOutput(throwing: RealtimeError.network(underlying: "reconnect before followup"))
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 } })
        clock.advance(by: 0.5)
        #expect(await spinUntil { secondSession.connectCount == 1 })
        #expect(await spinUntilAsync { await engine.currentDiagnostics().connectionState == .connected })
        #expect(secondSession.instructions.first?.contains("【刚刚唱过的歌】") == true)
        #expect(secondSession.instructions.first?.contains("《星光晚安曲》") == true)

        // 连续多轮唱后追问期间（前 5 轮）均保持歌曲上下文活跃，第 6 轮完成后自动清除
        for turn in 1...ScriptedContextTracker.defaultSongFollowupTurnLimit {
            for index in 0..<6 {
                audioIO.emitInput(makeSineChunk(hostTime: UInt64(turn * 100 + index)))
            }
            for _ in 0..<40 {
                audioIO.emitInput(makeSilenceChunk())
            }
            #expect(await spinUntil { secondSession.finishUserTurnCount == turn })
            secondSession.emit(.userTranscript("追问第\(turn)句", isFinal: true))
            secondSession.emit(.textDelta("这是第\(turn)轮回复。"))
            secondSession.emit(.responseDone)
            #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 + turn })

            if turn < ScriptedContextTracker.defaultSongFollowupTurnLimit {
                #expect(await engine.currentDiagnostics().isSongContextNoteActive == true)
                #expect(secondSession.instructionsUpdates.isEmpty)
            }
        }
        #expect(await spinUntil { secondSession.instructionsUpdates.count >= 1 })
        #expect(secondSession.instructionsUpdates.last?.contains("【刚刚唱过的歌】") == false)
        #expect(await engine.currentDiagnostics().isSongContextNoteActive == false)

        // 清空后再重连：不再携带歌曲上下文
        secondSession.finishOutput(throwing: RealtimeError.network(underlying: "reconnect after clear"))
        #expect(await spinUntil { clock.sleepRequests.filter { abs($0 - 0.5) < 1e-9 }.count >= 2 })
        clock.advance(by: 0.5)
        #expect(await spinUntil { thirdSession.connectCount == 1 })
        #expect(thirdSession.instructions.first?.contains("【刚刚唱过的歌】") == false)
        await engine.stop()
    }

    @Test("T033/CX-S1: instructions 更新失败不阻塞歌曲播放且错误信息脱敏")
    func songContextSyncFailureDoesNotBlockPlaybackAndRedactsSecret() async throws {
        let clock = SongManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = SongControlledSession(
            updateInstructionsError: RealtimeError.server(code: "update_failed", message: "Bearer secret-song-token")
        )
        let factory = SongSessionFactoryBox(sessions: [session])
        let engine = makeSongHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: FakeTTSProvider(clock: clock),
            clock: clock
        )
        try await engine.start(context: SessionContext(persona: makeSongPersona()))

        let songID = UUID()
        let result = await engine.performSong(makeSongRequest(songID: songID, duration: 0.4, introLine: nil))
        #expect(result == .started(songID: songID))
        #expect(await engine.waitForSongEnd(songID) == .completed)

        let diagnostics = await engine.currentDiagnostics()
        guard case .failed(let message) = diagnostics.songContextSyncStatus else {
            Issue.record("Expected failed songContextSyncStatus, got \(diagnostics.songContextSyncStatus)")
            await engine.stop()
            return
        }
        #expect(!message.contains("secret-song-token"))
        await engine.stop()
    }
}
