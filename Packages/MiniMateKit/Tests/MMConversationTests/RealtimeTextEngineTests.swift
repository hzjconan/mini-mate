import Foundation
import os
import Testing
@testable import MMConversation
import MMAudio
import MMCore

// MARK: - Deterministic test infrastructure

private final class EngineManualClock: MMCore.Clock, @unchecked Sendable {
    private struct Waiter {
        let target: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private struct State {
        var now: TimeInterval = 1_000.0
        var waiters: [UUID: Waiter] = [:]
        var sleepRequests: [TimeInterval] = []
        var cancelledWaiterIDs: Set<UUID> = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var now: Date {
        Date(timeIntervalSince1970: state.withLock { $0.now })
    }

    var nowSeconds: TimeInterval {
        state.withLock { $0.now }
    }

    var sleepRequests: [TimeInterval] {
        state.withLock { $0.sleepRequests }
    }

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

private final class ControlledRealtimeSession: RealtimeTextSession, @unchecked Sendable {
    private struct State {
        var connected = false
        var connectCount = 0
        var sentChunkCount = 0
        var sentByteCount = 0
        var sendAttemptCount = 0
        var finishUserTurnAttemptCount = 0
        var cancelCount = 0
        var clearCount = 0
        var sentChunkCountAtLastClear = -1
        var closeCount = 0
        var finishUserTurnCount = 0
        var suspendedCloseCount = 0
        var closeReleased = false
        var closeContinuations: [CheckedContinuation<Void, Never>] = []
        var continuation: AsyncThrowingStream<RealtimeOutput, any Error>.Continuation
    }

    private let connectError: (any Error)?
    private let finishUserTurnError: (any Error)?
    private let suspendsClose: Bool
    private let state: OSAllocatedUnfairLock<State>
    let output: AsyncThrowingStream<RealtimeOutput, any Error>

    init(
        connectError: (any Error)? = nil,
        finishUserTurnError: (any Error)? = nil,
        suspendsClose: Bool = false
    ) {
        self.connectError = connectError
        self.finishUserTurnError = finishUserTurnError
        self.suspendsClose = suspendsClose
        let pair = AsyncThrowingStream<RealtimeOutput, any Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.output = pair.0
        self.state = OSAllocatedUnfairLock(initialState: State(continuation: pair.1))
    }

    var connectCount: Int { state.withLock { $0.connectCount } }
    var sentChunkCount: Int { state.withLock { $0.sentChunkCount } }
    var sentByteCount: Int { state.withLock { $0.sentByteCount } }
    var sendAttemptCount: Int { state.withLock { $0.sendAttemptCount } }
    var finishUserTurnAttemptCount: Int { state.withLock { $0.finishUserTurnAttemptCount } }
    var cancelCount: Int { state.withLock { $0.cancelCount } }
    var clearCount: Int { state.withLock { $0.clearCount } }
    var sentChunkCountAtLastClear: Int { state.withLock { $0.sentChunkCountAtLastClear } }
    var closeCount: Int { state.withLock { $0.closeCount } }
    var finishUserTurnCount: Int { state.withLock { $0.finishUserTurnCount } }
    var suspendedCloseCount: Int { state.withLock { $0.suspendedCloseCount } }

    func connect(instructions: String) async throws {
        state.withLock { s in
            s.connectCount += 1
        }
        if let connectError {
            throw connectError
        }
        state.withLock { s in
            s.connected = true
        }
    }

    func send(_ audio: AudioChunk) async throws {
        let connected = state.withLock { s -> Bool in
            s.sendAttemptCount += 1
            return s.connected
        }
        guard connected else { throw RealtimeError.notConnected }
        state.withLock { s in
            s.sentChunkCount += 1
            s.sentByteCount += audio.byteCount
        }
    }

    func finishUserTurn() async throws {
        let connected = state.withLock { s -> Bool in
            s.finishUserTurnAttemptCount += 1
            guard s.connected else { return false }
            s.finishUserTurnCount += 1
            return true
        }
        guard connected else { throw RealtimeError.notConnected }
        if let finishUserTurnError {
            throw finishUserTurnError
        }
    }

    func cancelResponse() async {
        state.withLock { $0.cancelCount += 1 }
    }

    func clearInputBuffer() async {
        state.withLock { s in
            s.clearCount += 1
            s.sentChunkCountAtLastClear = s.sentChunkCount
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
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    func releaseClose() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.closeReleased = true
            let continuations = s.closeContinuations
            s.closeContinuations.removeAll()
            return continuations
        }
        for continuation in continuations {
            continuation.resume()
        }
    }

    func emit(_ output: RealtimeOutput) {
        _ = state.withLock { s in
            s.continuation.yield(output)
        }
    }

    func finishOutput() {
        state.withLock { s in
            s.continuation.finish()
        }
    }

    func finishOutput(throwing error: any Error) {
        state.withLock { s in
            s.continuation.finish(throwing: error)
        }
    }
}

private final class SessionFactoryBox: @unchecked Sendable {
    private struct State {
        var sessions: [ControlledRealtimeSession]
        var created: [ControlledRealtimeSession] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(sessions: [ControlledRealtimeSession]) {
        self.state = OSAllocatedUnfairLock(initialState: State(sessions: sessions))
    }

    var createdSessions: [ControlledRealtimeSession] {
        state.withLock { $0.created }
    }

    var factoryCallCount: Int {
        state.withLock { $0.created.count }
    }

    func makeSession() throws -> any RealtimeTextSession {
        state.withLock { s in
            let session: ControlledRealtimeSession
            if !s.sessions.isEmpty {
                session = s.sessions.removeFirst()
            } else {
                session = ControlledRealtimeSession(connectError: RealtimeError.network(underlying: "factory exhausted"))
            }
            s.created.append(session)
            return session
        }
    }
}

private final class EventRecorder: @unchecked Sendable {
    private struct State {
        var events: [ConversationEvent] = []
        var timestamps: [TimeInterval] = []
    }

    private let clock: (any MMCore.Clock)?
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(clock: (any MMCore.Clock)? = nil) {
        self.clock = clock
    }

    var events: [ConversationEvent] {
        state.withLock { $0.events }
    }

    func append(_ event: ConversationEvent) {
        let now = clock?.now.timeIntervalSince1970 ?? 0
        state.withLock { s in
            s.events.append(event)
            s.timestamps.append(now)
        }
    }

    func timestamp(ofFirst target: ConversationEvent) -> TimeInterval? {
        state.withLock { s in
            guard let index = s.events.firstIndex(of: target) else { return nil }
            return s.timestamps[index]
        }
    }

    func count(of target: ConversationEvent) -> Int {
        events.filter { $0 == target }.count
    }
}

private final class CompletionFlag: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: false)

    var isComplete: Bool {
        state.withLock { $0 }
    }

    func markComplete() {
        state.withLock { $0 = true }
    }
}

private func startEventRecorder(engine: RealtimeTextConversationEngine, recorder: EventRecorder) -> Task<Void, Never> {
    Task {
        for await event in engine.events {
            recorder.append(event)
        }
    }
}

private func spinUntil(
    maxIterations: Int = 20_000,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    for _ in 0..<maxIterations {
        if condition() { return true }
        await Task.yield()
    }
    return condition()
}

private func spinUntilAsync(
    maxIterations: Int = 20_000,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    for _ in 0..<maxIterations {
        if await condition() { return true }
        await Task.yield()
    }
    return await condition()
}

private func makePersona() -> Persona {
    Persona(name: "测试伙伴", description: "温柔简洁", addressUserAs: "朋友", rules: ["只输出测试文字"])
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

private func makeEngine(
    audioIO: FakeAudioIO,
    sessionFactory: SessionFactoryBox,
    tts: FakeTTSProvider,
    clock: EngineManualClock,
    reconnectDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)]
) -> RealtimeTextConversationEngine {
    RealtimeTextConversationEngine(
        audioIO: audioIO,
        sessionFactory: { try sessionFactory.makeSession() },
        ttsProvider: tts,
        voiceGateFactory: { kind, params in
            switch kind {
            case .energy:
                return EnergyVoiceGate(params: params)
            case .speechDetector:
                return SpeechDetectorGate(params: params, enableSystemAnalyzer: false)
            }
        },
        clock: clock,
        config: RealtimeTextConversationEngineConfig(
            driverID: "controlled-realtime",
            reconnectDelays: reconnectDelays,
            connectTimeout: .seconds(10),
            voiceGateKind: .energy
        )
    )
}

private func startStandardEngine(
    engine: RealtimeTextConversationEngine
) async throws {
    try await engine.start(context: SessionContext(persona: makePersona()))
}

private func driveUserSpeech(
    audioIO: FakeAudioIO,
    recorder: EventRecorder,
    silenceChunksAfterSpeech: Int = 40
) async {
    for index in 0..<6 {
        audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
    }
    for _ in 0..<silenceChunksAfterSpeech {
        audioIO.emitInput(makeSilenceChunk())
    }
    _ = await spinUntil { recorder.count(of: .userSpeechEnded) >= 1 }
}

// MARK: - Tests

@Suite("RealtimeTextConversationEngine 全链路确定性测试")
struct RealtimeTextEngineTests {

    @Test("PV-1：连续 60 s 静音零上传、零 userSpeechStarted")
    func privacySilentMinuteUploadsNothing() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let firstSession = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [firstSession])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        for _ in 0..<60 {
            audioIO.emitInput(makeSilenceChunk(duration: 1.0))
        }

        // 等待 input loop 明确完整处理完 60 块；不得用恒真条件或真实 sleep 猜测异步进度。
        let settled = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 60
        }
        #expect(settled)

        #expect(firstSession.sentChunkCount == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.uploadedAudioBytes == 0)
        await engine.stop()
    }

    @Test("本地 gate close 恰好触发一次 finishUserTurn，并完成 E-1 本地端点")
    func localGateCloseFinishesUserTurnExactlyOnce() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        let finishObserved = await spinUntil { session.finishUserTurnCount == 1 }
        #expect(finishObserved)
        #expect(recorder.count(of: .userSpeechEnded) == 1)
        let diagnostics = await engine.currentDiagnostics()
        // userStoppedAt 由 endUserSpeechLocally 写入；该本地端点同时是 listening → thinking 的分界线。
        #expect(diagnostics.recentTurns.first?.metrics.userStoppedAt != nil)

        await engine.stop()
        #expect(session.finishUserTurnCount == 1)
    }

    @Test("finishUserTurn 失败写入脱敏诊断错误且不静默吞掉")
    func finishUserTurnFailureIsSurfacedInDiagnostics() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(
            finishUserTurnError: RealtimeError.server(code: "commit_failed", message: "manual commit failed")
        )
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        let finishObserved = await spinUntil { session.finishUserTurnCount == 1 }
        #expect(finishObserved)
        let errorObserved = await spinUntilAsync {
            await engine.currentDiagnostics().lastErrorMessage != nil
        }
        #expect(errorObserved)
        await engine.stop()
    }

    @Test("无 connected session 或 paused/muted 主动关闭时不触发 finishUserTurn")
    func finishUserTurnIsNotTriggeredForDisconnectedPausedOrMutedClose() async throws {
        // disconnected：authFailed 是不可重试错误，连接状态确定性进入 lost；之后本地 close 不得 commit。
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            session.finishOutput(throwing: RealtimeError.authFailed)
            let lost = await spinUntil { recorder.events.contains(.connectionStateChanged(.lost)) }
            #expect(lost)

            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            #expect(session.finishUserTurnCount == 0)
            await engine.stop()
        }

        // paused：先让 gate 打开，再主动暂停；暂停路径是丢弃/隐私保护，不是正常完成用户轮次。
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            for index in 0..<6 {
                audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
            }
            let speechStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
            #expect(speechStarted)

            engine.setGazeDecision(.paused)
            let pausedAndClosed = await spinUntilAsync {
                let diagnostics = await engine.currentDiagnostics()
                return diagnostics.gateState == .paused && session.closeCount == 1
            }
            #expect(pausedAndClosed)
            #expect(session.finishUserTurnCount == 0)
            await engine.stop()
        }

        // muted：同样先打开 gate 再主动静音；关闭会话不得发送 commit。
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            for index in 0..<6 {
                audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
            }
            let speechStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
            #expect(speechStarted)

            engine.setMuted(true)
            let mutedAndClosed = await spinUntilAsync {
                let diagnostics = await engine.currentDiagnostics()
                return diagnostics.gateState == .muted && session.closeCount == 1
            }
            #expect(mutedAndClosed)
            #expect(session.finishUserTurnCount == 0)
            await engine.stop()
        }
    }

    @Test("gate open 未 commit 时 interrupt 清输入，下一轮不被残音污染")
    func interruptWhileGateOpenClearsInputBeforeNextTurn() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        let consumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 6
        }
        #expect(consumed)
        let speechStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
        #expect(speechStarted)
        #expect(session.sentChunkCount > 0)
        let sentBeforeInterrupt = session.sentChunkCount

        engine.interrupt()
        let discarded = await spinUntilAsync {
            let diagnostics = await engine.currentDiagnostics()
            return session.clearCount == 1
                && diagnostics.gateState == .closed(threshold: .normal)
                && diagnostics.recentTurns.first?.metrics.playbackStoppedAt != nil
        }
        #expect(discarded)
        #expect(session.sentChunkCountAtLastClear == sentBeforeInterrupt)
        #expect(session.finishUserTurnCount == 0)

        // 下一轮从干净 input buffer 开始：close 只产生本轮恰好一次 finish，且不会再触发额外 clear。
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let finishObserved = await spinUntil { session.finishUserTurnCount == 1 }
        #expect(finishObserved)
        #expect(session.sentChunkCount > sentBeforeInterrupt)
        #expect(session.clearCount == 1)
        await engine.stop()
    }

    @Test("route change 发生在 gate open/uploading 时按主动丢弃处理")
    func routeChangeWhileUploadingClearsInputCancelsTurnAndResetsGate() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        let consumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 6
        }
        #expect(consumed)
        let speechStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
        #expect(speechStarted)
        #expect(session.sentChunkCount > 0)
        let sentBeforeRouteChange = session.sentChunkCount

        audioIO.emitSessionEvent(.routeChanged(reason: "test-route"))
        let discarded = await spinUntilAsync {
            let diagnostics = await engine.currentDiagnostics()
            return session.clearCount == 1
                && diagnostics.gateState == .closed(threshold: .normal)
                && diagnostics.recentTurns.first?.metrics.playbackStoppedAt != nil
        }
        #expect(discarded)
        #expect(session.sentChunkCountAtLastClear == sentBeforeRouteChange)
        #expect(session.finishUserTurnCount == 0)
        #expect(session.cancelCount == 1)

        // 旧轮已被取消；后续 trailing silence 不得把它变成一个永久 thinking 轮次，
        // 新一轮正常工作且仍恰好只 finish 一次。
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let finishObserved = await spinUntil { session.finishUserTurnCount == 1 }
        #expect(finishObserved)
        #expect(session.sentChunkCount > sentBeforeRouteChange)
        #expect(session.clearCount == 1)
        await engine.stop()
    }

    @Test("partial transcript 累积快照逐次覆盖，final 精确覆盖")
    func partialTranscriptSnapshotsReplaceOlderPartials() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        for partial in ["你", "你叫", "你叫什么", "你叫什么名字"] {
            session.emit(.userTranscript(partial, isFinal: false))
        }
        let latestPartialObserved = await spinUntil {
            recorder.events.contains(.userTranscript("你叫什么名字", isFinal: false))
        }
        #expect(latestPartialObserved)

        func latestTranscriptEvent() -> (String, Bool)? {
            recorder.events.compactMap { event -> (String, Bool)? in
                if case .userTranscript(let text, let isFinal) = event { return (text, isFinal) }
                return nil
            }.last
        }

        var diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.first?.userTranscript == "你叫什么名字")
        #expect(latestTranscriptEvent()?.0 == "你叫什么名字")
        #expect(latestTranscriptEvent()?.1 == false)

        session.emit(.userTranscript("你叫什么名字呀", isFinal: true))
        let finalObserved = await spinUntil {
            recorder.events.contains(.userTranscript("你叫什么名字呀", isFinal: true))
        }
        #expect(finalObserved)
        diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.first?.userTranscript == "你叫什么名字呀")
        #expect(latestTranscriptEvent()?.0 == "你叫什么名字呀")
        #expect(latestTranscriptEvent()?.1 == true)
        await engine.stop()
    }

    @Test("完整 2 句多标签对话：事件顺序、E-1 去重、E-3 情绪贴近入队")
    func fullTwoSentenceConversationEventOrder() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(200), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 200, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.sentChunkCount > 0)
        #expect(await engine.currentDiagnostics().uploadedAudioBytes > 0)

        session.emit(.speechEnded) // 服务端晚到，E-1 必须去重
        session.emit(.userTranscript("今天好累", isFinal: true))
        session.emit(.textDelta("<user:tired><emo:gentle>今天累坏了吧？<emo:happy><act:nod>先歇会儿。"))
        session.emit(.responseDone)

        // E-3：第 1 句播放尚未完成时，第 1 句已入队且已发 .gentle，但绝不能提前发第 2 句 .happy。
        let firstSentenceStarted = await spinUntil {
            recorder.count(of: .assistantEmotion(.gentle)) == 1
                && audioIO.enqueuedItems.isEmpty == false
                && clock.sleepRequests.contains { abs($0 - 0.2) < 1e-9 }
        }
        #expect(firstSentenceStarted)
        let firstSentenceChunkCount = audioIO.enqueuedItems.count
        #expect(recorder.count(of: .assistantEmotion(.happy)) == 0)

        // 推进时钟完成第 1 句播放，验证第 2 句 .happy 在第 1 句播完后、第 2 句首块入队前 < 50 ms 发出。
        let firstSentenceCompletedAt = clock.nowSeconds + 0.2
        clock.advance(by: 0.2)
        let secondSentenceStarted = await spinUntil {
            recorder.count(of: .assistantEmotion(.happy)) == 1
                && audioIO.enqueuedItems.count > firstSentenceChunkCount
        }
        #expect(secondSentenceStarted)
        if let happyAt = recorder.timestamp(ofFirst: .assistantEmotion(.happy)) {
            let secondSentenceFirstChunkAt = audioIO.enqueuedItems[firstSentenceChunkCount].enqueuedAt
            #expect(happyAt >= firstSentenceCompletedAt - 1e-9)
            #expect(secondSentenceFirstChunkAt >= happyAt - 1e-9)
            #expect(secondSentenceFirstChunkAt - happyAt < 0.05)
        } else {
            Issue.record("未记录到第 2 句 assistantEmotion(.happy) 时间戳")
        }

        // 推进时钟完成第 2 句播放。
        var finished = false
        for _ in 0..<20 {
            clock.advance(by: 0.2)
            if await spinUntil(maxIterations: 2_000, { recorder.count(of: .assistantSpeechEnded) == 1 }) {
                finished = true
                break
            }
        }
        #expect(finished)
        let events = recorder.events

        #expect(recorder.count(of: .userSpeechEnded) == 1)
        func firstIndex(_ event: ConversationEvent) -> Int? {
            events.firstIndex(of: event)
        }
        let assistantTextIndex = events.firstIndex { event in
            if case .assistantText = event { return true }
            return false
        }
        guard let connectingIndex = firstIndex(.connectionStateChanged(.connecting)),
              let connectedIndex = firstIndex(.connectionStateChanged(.connected)),
              let gateOpenIndex = firstIndex(.gateStateChanged(.open(threshold: .normal))),
              let userStartIndex = firstIndex(.userSpeechStarted),
              let userEndIndex = firstIndex(.userSpeechEnded),
              let userEmotionIndex = firstIndex(.userEmotion(.tired)),
              let assistantTextIndex,
              let speechStartIndex = firstIndex(.assistantSpeechStarted),
              let gentleIndex = firstIndex(.assistantEmotion(.gentle)),
              let happyIndex = firstIndex(.assistantEmotion(.happy)),
              let speechEndIndex = firstIndex(.assistantSpeechEnded)
        else {
            Issue.record("缺少必要事件：\(events)")
            return
        }

        #expect(connectingIndex < connectedIndex)
        #expect(connectedIndex < gateOpenIndex)
        #expect(gateOpenIndex < userStartIndex)
        #expect(userStartIndex < userEndIndex)
        #expect(userEndIndex < userEmotionIndex)
        #expect(userEmotionIndex < assistantTextIndex)
        #expect(assistantTextIndex < speechStartIndex)
        #expect(speechStartIndex < gentleIndex)
        #expect(gentleIndex < happyIndex)
        #expect(happyIndex < speechEndIndex)
        #expect(recorder.count(of: .assistantEmotion(.gentle)) == 1)
        #expect(recorder.count(of: .assistantEmotion(.happy)) == 1)
        #expect(events.contains(.userTranscript("今天好累", isFinal: true)))
        #expect(events.contains(.assistantAction(.nod)))
        #expect(events.filter { if case .assistantText = $0 { return true }; return false }.isEmpty == false)

        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.first?.userEmotion == .tired)
        #expect(diagnostics.recentTurns.first?.emotionTags == [.gentle, .happy])
        #expect(diagnostics.recentTurns.first?.actionTags == [.nod])
        #expect(diagnostics.recentTurns.first?.skippedSentenceCount == 0)
        await engine.stop()
    }

    @Test("D4：第 1 句播放未完成时仅当前句 + 预取 1 句，完成后才请求第 3 句")
    func prefetchAtMostOneSentenceAhead() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        let sleepRequestBaseline = clock.sleepRequests.count
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.speechEnded)
        session.emit(.textDelta("<emo:neutral>第一句。第二句。第三句。"))
        session.emit(.responseDone)

        let twoRequested = await spinUntil { tts.recordedRequests.count == 2 }
        #expect(twoRequested)
        // 第 1 句仍在播放（5 s 手动播放时长未推进），严禁启动第 3 句合成。
        for _ in 0..<100 { await Task.yield() }
        #expect(tts.recordedRequests.count == 2)

        // “第一句。”在本假 TTS 参数下确定性产生 4 个 20 ms 块。必须等 4 个模拟播放 sleeper
        // 全部注册后再推进手动时钟；否则预取请求可能先就绪、部分播放 sleeper 在 advance 后才注册，
        // 造成偶发需要再次推进 5 s 的测试竞态。
        let firstPlaybackSleepersReady = await spinUntil {
            audioIO.enqueuedItems.count >= 4 &&
                clock.sleepRequests.count >= sleepRequestBaseline + 4
        }
        #expect(firstPlaybackSleepersReady)

        clock.advance(by: 5.0)
        let thirdRequested = await spinUntil { tts.recordedRequests.count == 3 }
        #expect(thirdRequested)
        #expect(tts.recordedRequests.count == 3)
        #expect(tts.recordedRequests.prefix(2).map(\.sentence).contains("第一句。"))
        #expect(tts.recordedRequests.prefix(2).map(\.sentence).contains("第二句。"))
        #expect(tts.recordedRequests.last?.sentence == "第三句。")
        engine.interrupt()
        _ = await spinUntil { audioIO.flushCount >= 1 }
        await engine.stop()
    }

    @Test("TTS-4 单句失败跳句；C-3 纯指令回答仍发出空播 started/ended")
    func ttsFailureSkipAndEmptyPlaybackSafety() async throws {
        // (a) 第一句失败，第二句正常播放
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(
                millisecondsPerCharacter: 10,
                chunkDurationMilliseconds: 20,
                clock: clock,
                failureRule: { sentence, _ in
                    sentence == "第一句。" ? TTSError.synthesisFailed("synthetic failure") : nil
                }
            )
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            session.emit(.textDelta("<emo:neutral>第一句。第二句。"))
            session.emit(.responseDone)

            let finished = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(finished)
            let diagnostics = await engine.currentDiagnostics()
            #expect(diagnostics.recentTurns.first?.skippedSentenceCount == 1)
            #expect(diagnostics.lastErrorMessage?.contains("synthetic failure") == true)
            #expect(audioIO.enqueuedItems.isEmpty == false)
            await engine.stop()
        }

        // (b) 纯 user/command，无可播文字仍按 C-3 空播收尾
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            session.emit(.textDelta("<user:happy><cmd:photo>"))
            session.emit(.responseDone)

            let finished = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(finished)
            #expect(recorder.count(of: .assistantCommand(.photo)) == 1)
            #expect(recorder.count(of: .assistantSpeechStarted) == 1)
            #expect(tts.recordedRequests.isEmpty)
            let events = recorder.events
            if let commandIndex = events.firstIndex(of: .assistantCommand(.photo)),
               let startIndex = events.firstIndex(of: .assistantSpeechStarted),
               let endIndex = events.firstIndex(of: .assistantSpeechEnded)
            {
                #expect(commandIndex < startIndex)
                #expect(startIndex < endIndex)
            } else {
                Issue.record("缺少 command/empty playback 事件")
            }
            await engine.stop()
        }
    }

    @Test("断线按 0.5/1/2 s 重连三次后 lost，敏感 secret 脱敏；第二次成功可恢复上传")
    func reconnectBackoffAndRedaction() async throws {
        // 三次全失败
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            // 拼接构造合成假密钥，避免仓库静态扫描把测试夹具误判为真实硬编码密钥。
            let fakeAPIKey = "sk-" + "testsecret123"
            let fakeBearer = "abcdef" + "123456"
            let secretful = "connect failed with \(fakeAPIKey) and Bearer \(fakeBearer)"
            let sessions = [
                ControlledRealtimeSession(),
                ControlledRealtimeSession(connectError: RealtimeError.network(underlying: secretful)),
                ControlledRealtimeSession(connectError: RealtimeError.network(underlying: secretful)),
                ControlledRealtimeSession(connectError: RealtimeError.network(underlying: secretful)),
            ]
            let factory = SessionFactoryBox(sessions: sessions)
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            sessions[0].finishOutput(throwing: RealtimeError.network(underlying: secretful))

            let firstSleep = await spinUntil {
                clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 }
                    && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 1)))
            }
            #expect(firstSleep)
            clock.advance(by: 0.5)

            let secondSleep = await spinUntil {
                clock.sleepRequests.contains { abs($0 - 1.0) < 1e-9 }
                    && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 2)))
            }
            #expect(secondSleep)
            clock.advance(by: 1.0)

            let thirdSleep = await spinUntil {
                clock.sleepRequests.contains { abs($0 - 2.0) < 1e-9 }
                    && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 3)))
            }
            #expect(thirdSleep)
            clock.advance(by: 2.0)

            let lost = await spinUntil { recorder.events.contains(.connectionStateChanged(.lost)) }
            #expect(lost)
            #expect(factory.factoryCallCount == 4)
            let diagnostics = await engine.currentDiagnostics()
            #expect(diagnostics.lastErrorMessage != nil)
            #expect(diagnostics.lastErrorMessage?.contains(fakeAPIKey) == false)
            #expect(diagnostics.lastErrorMessage?.contains(fakeBearer) == false)
            await engine.stop()
        }

        // 第二次重连成功并可继续新一轮上传
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let first = ControlledRealtimeSession()
            let second = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [first, second])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder()
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            first.finishOutput(throwing: RealtimeError.network(underlying: "temporary"))
            _ = await spinUntil { clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 } }
            clock.advance(by: 0.5)
            let reconnected = await spinUntil {
                recorder.count(of: .connectionStateChanged(.connected)) >= 2
                    && factory.factoryCallCount == 2
            }
            #expect(reconnected)

            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            let uploaded = await spinUntil { second.sentChunkCount > 0 }
            #expect(uploaded)
            await engine.stop()
        }
    }

    @Test("reconnect backoff 期间人声只测量并丢弃，重连后新语音可正常开轮")
    func speechDuringReconnectBackoffDoesNotOpenGateOrCreateTurn() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let first = ControlledRealtimeSession()
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary"))
        let reconnectScheduled = await spinUntil {
            clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 }
                && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 1)))
        }
        #expect(reconnectScheduled)

        let baselineProcessed = await engine.processedInputChunkCount()
        // 注入足够触发 energy gate 的人声。修复前这些块会在 backoff 期间打开本地 gate 并
        // 创建无 upload 的 listening turn；修复后只更新电平/诊断并被确定性丢弃。
        for index in 0..<12 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        let backoffSpeechConsumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= baselineProcessed + 12
        }
        #expect(backoffSpeechConsumed)

        let backoffDiagnostics = await engine.currentDiagnostics()
        #expect(backoffDiagnostics.connectionState == .reconnecting(attempt: 1))
        #expect(backoffDiagnostics.gateState == .closed(threshold: .normal))
        #expect(backoffDiagnostics.recentTurns.isEmpty)
        #expect(backoffDiagnostics.latestInputLevelDB > -60)
        #expect(first.finishUserTurnCount == 0)
        #expect(second.finishUserTurnCount == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)

        clock.advance(by: 0.5)
        let reconnected = await spinUntil {
            factory.factoryCallCount == 2
                && recorder.count(of: .connectionStateChanged(.connected)) >= 2
        }
        #expect(reconnected)

        // 重连成功后，新的语音必须从干净的 closed gate 正常开轮并 finish；backoff 输入不得
        // 作为 backlog 拼接到 replacement session。
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let finishObserved = await spinUntil { second.finishUserTurnCount == 1 }
        #expect(finishObserved)
        #expect(second.sentChunkCount > 0)
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        #expect(first.finishUserTurnCount == 0)
        await engine.stop()
    }

    @Test("reconnect cleanup/close 悬挂过渡期人声不开 gate、不建 turn、不触旧 session")
    func speechDuringReconnectCloseSuspensionIsDiscarded() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let first = ControlledRealtimeSession(suspendsClose: true)
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary"))
        let closeSuspended = await spinUntil { first.suspendedCloseCount == 1 }
        #expect(closeSuspended)

        // 这是 Round 3 的精确反例窗口：reconnect 已进入旧 session close 悬挂点，
        // 但 connectionState 尚未离开 .connected 且 engine.session 仍指向旧 session。
        let transitionDiagnostics = await engine.currentDiagnostics()
        #expect(transitionDiagnostics.connectionState == .connected)

        let baselineProcessed = await engine.processedInputChunkCount()
        // 6 块人声足以在旧实现中打开 energy gate，随后 40 块静音足以产生 close edge；
        // 因而该输入序列可同时探测错误开 gate/建 turn/append/commit 四类泄漏。
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        for _ in 0..<40 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let transitionInputConsumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= baselineProcessed + 46
        }
        #expect(transitionInputConsumed)

        let discardedDiagnostics = await engine.currentDiagnostics()
        #expect(discardedDiagnostics.connectionState == .connected)
        #expect(discardedDiagnostics.gateState == .closed(threshold: .normal))
        #expect(discardedDiagnostics.recentTurns.isEmpty)
        #expect(first.sendAttemptCount == 0)
        #expect(first.finishUserTurnAttemptCount == 0)
        #expect(second.sendAttemptCount == 0)
        #expect(second.finishUserTurnAttemptCount == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(recorder.count(of: .userSpeechEnded) == 0)

        first.releaseClose()
        let reconnectScheduled = await spinUntil {
            clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 }
                && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 1)))
        }
        #expect(reconnectScheduled)
        clock.advance(by: 0.5)
        let reconnected = await spinUntil {
            factory.factoryCallCount == 2
                && recorder.count(of: .connectionStateChanged(.connected)) >= 2
        }
        #expect(reconnected)
        await engine.stop()
    }

    @Test("gate open 中断线重连会 reset 闸门，不产生 orphan commit")
    func reconnectWhileGateOpenResetsGateAndPreventsOrphanCommit() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let first = ControlledRealtimeSession()
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        let initialConsumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 6
        }
        #expect(initialConsumed)
        let speechStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
        #expect(speechStarted)
        #expect(first.sentChunkCount > 0)

        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary"))
        let reconnectScheduled = await spinUntil {
            clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 }
                && recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 1)))
        }
        #expect(reconnectScheduled)
        let reconnectingDiagnostics = await engine.currentDiagnostics()
        #expect(reconnectingDiagnostics.gateState == .closed(threshold: .normal))

        // 在重连退避期间累计 0.6 s 静音。若旧 open gate 没有 reset，这些 silence 会被
        // 错误地继续计入旧轮 trailing silence；reset 后它们在 closed 状态只能是普通静音。
        for _ in 0..<30 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let preReconnectSilenceConsumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 36
        }
        #expect(preReconnectSilenceConsumed)

        clock.advance(by: 0.5)
        let reconnected = await spinUntil {
            factory.factoryCallCount == 2
                && recorder.count(of: .connectionStateChanged(.connected)) >= 2
        }
        #expect(reconnected)

        // 再补 0.4 s silence。未修复时总计达到 0.8–1.0 s close 阈值，会在无 active turn 的
        // replacement session 上发送残音并 orphan commit；修复后 closed gate 不产生 close edge。
        for _ in 0..<20 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let allConsumed = await spinUntilAsync {
            await engine.processedInputChunkCount() >= 56
        }
        #expect(allConsumed)
        #expect(second.sentChunkCount == 0)
        #expect(second.finishUserTurnCount == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        await engine.stop()
    }

    @Test("断线时播放未完成：先 flush/cancelAll 截断，重连退避不等待自然排干")
    func reconnectDuringPlaybackDoesNotWaitForNaturalDrain() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let first = ControlledRealtimeSession()
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        // 单字符在本假 TTS 参数下恰好产生一个 20 ms 块；等待播放协程确实阻塞在 playback waiter 上。
        first.emit(.textDelta("<emo:happy>喂"))
        first.emit(.responseDone)
        let playbackWaiting = await spinUntil { audioIO.playbackWaiterCount >= 1 }
        #expect(playbackWaiting)

        let timeBeforeDisconnect = clock.nowSeconds
        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary"))

        // 关键反例：播放需要 5 s 才自然排干，但断线清理必须先 flush/cancelAll；
        // 因此 0.5 s 重连退避应在手动时钟仍未推进排干时长前被调度。
        let reconnectScheduled = await spinUntil {
            recorder.events.contains(.connectionStateChanged(.reconnecting(attempt: 1)))
                && clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 }
        }
        #expect(reconnectScheduled)
        #expect(audioIO.flushCount >= 1)
        #expect(tts.cancelCount >= 1)
        #expect(clock.nowSeconds == timeBeforeDisconnect)

        clock.advance(by: 0.5)
        let reconnected = await spinUntil {
            factory.factoryCallCount == 2
                && recorder.count(of: .connectionStateChanged(.connected)) >= 2
        }
        #expect(reconnected)
        await engine.stop()
    }

    @Test("stop 时播放未完成：立即 flush/stop 返回，不等待自然排干")
    func stopDuringPlaybackReturnsWithoutWaitingForNaturalDrain() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:happy>喂"))
        session.emit(.responseDone)
        let playbackWaiting = await spinUntil { audioIO.playbackWaiterCount >= 1 }
        #expect(playbackWaiting)

        let timeBeforeStop = clock.nowSeconds
        let completion = CompletionFlag()
        let stopTask = Task {
            await engine.stop()
            completion.markComplete()
        }

        let completedBeforeNaturalDrain = await spinUntil { completion.isComplete }
        if !completedBeforeNaturalDrain {
            // 测试兜底，避免回归失败时遗留挂起任务；断言仍使用推进前的是否完成结果。
            clock.advance(by: 5.0)
        }
        await stopTask.value

        #expect(completedBeforeNaturalDrain)
        #expect(clock.nowSeconds == timeBeforeStop)
        #expect(audioIO.flushCount >= 1)
        #expect(tts.cancelCount >= 1)
        #expect(audioIO.stopCount >= 1)
    }

    @Test("interrupt 取消播放并彻底丢弃旧 turn 迟到事件")
    func interruptFlushesAndDropsLateEvents() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:happy>这是一段正在播放的回答。"))
        session.emit(.responseDone)

        let playbackStarted = await spinUntil { audioIO.enqueuedItems.isEmpty == false }
        #expect(playbackStarted)

        engine.interrupt()
        let interrupted = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(interrupted)
        #expect(audioIO.flushCount >= 1)
        #expect(tts.cancelCount >= 1)
        #expect(session.cancelCount >= 1)

        // 以 interrupt 完成（assistantSpeechEnded 已发）为线性化点；此后旧轮迟到事件不得再产生任何文字或音频入队。
        let textEventCountAfterInterrupt = recorder.events.filter { if case .assistantText = $0 { return true }; return false }.count
        let enqueueCountAfterInterrupt = audioIO.enqueuedItems.count

        session.emit(.textDelta("<emo:happy>迟到的旧轮文字。"))
        session.emit(.responseDone)
        for _ in 0..<200 { await Task.yield() }

        let textEventCountAfterLateOutput = recorder.events.filter { if case .assistantText = $0 { return true }; return false }.count
        #expect(textEventCountAfterLateOutput == textEventCountAfterInterrupt)
        #expect(audioIO.enqueuedItems.count == enqueueCountAfterInterrupt)
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)
        await engine.stop()
    }

    @Test("B-3：流式多句与首句播放并发重入时不丢 TurnRuntime 状态（无重复 assistantEmotion）")
    func concurrentStreamingAndPlaybackPreservesTurnRuntimeState() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        // 每句产出多个 chunk，若 lastEmittedSentenceIndex 被重入写回 nil 则会重复发出 assistantEmotion
        let tts = FakeTTSProvider(millisecondsPerCharacter: 40, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        session.emit(.textDelta("<emo:gentle>第一句比较长用来产出多块音频。<emo:happy>"))
        let firstSentencePlaying = await spinUntil {
            recorder.count(of: .assistantEmotion(.gentle)) == 1
        }
        #expect(firstSentencePlaying)

        // 首句已开始播报后继续送入后续文本与 responseDone
        session.emit(.textDelta("第二句也产出多块音频。<act:wave>"))
        session.emit(.responseDone)

        let finished = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(finished)
        #expect(recorder.count(of: .assistantEmotion(.gentle)) == 1)
        #expect(recorder.count(of: .assistantEmotion(.happy)) == 1)
        #expect(recorder.count(of: .assistantAction(.wave)) == 1)
        await engine.stop()
    }

    @Test("B-4 / R2-1：新轮抢占旧轮同步清理，严守 E-2（先新 userSpeechStarted 再旧 assistantSpeechEnded）且抢占 thinking 不发幽灵事件")
    func supersedingTurnFollowsE2OrderAndDoesNotKillNewTurn() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:gentle>这是旧轮正在播放的长回答。"))
        session.emit(.responseDone)

        let turn1Speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1
                && audioIO.enqueuedItems.isEmpty == false
        }
        #expect(turn1Speaking)

        // 播放期间用户以足够大声（> playbackBoostDB）开口抢占开启 Turn 2
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(1000 + index)))
        }
        let turn2StartedAndOldEnded = await spinUntil {
            recorder.count(of: .userSpeechStarted) == 2
                && recorder.count(of: .assistantSpeechEnded) == 1
        }
        #expect(turn2StartedAndOldEnded)

        // 严格 E-2：先发新轮 .userSpeechStarted，再发旧轮 .assistantSpeechEnded
        let events = recorder.events
        let firstEndedIndex = events.firstIndex(of: .assistantSpeechEnded)
        let secondUserStartIndex = events.enumerated()
            .filter { $0.element == .userSpeechStarted }
            .map(\.offset)
            .dropFirst()
            .first
        #expect(firstEndedIndex != nil)
        #expect(secondUserStartIndex != nil)
        if let firstEndedIndex, let secondUserStartIndex {
            #expect(secondUserStartIndex < firstEndedIndex)
        }

        // 结束 Turn 2 语音并让 Turn 2 正常回复播完，验证旧轮清理不会误杀 Turn 2
        for _ in 0..<40 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let turn2UserEnded = await spinUntil { recorder.count(of: .userSpeechEnded) == 2 }
        #expect(turn2UserEnded)

        let turn2ChunksBefore = audioIO.enqueuedItems.count
        session.emit(.textDelta("<emo:happy>新轮回答正常播完。"))
        session.emit(.responseDone)

        let turn2AudioEnqueued = await spinUntil {
            audioIO.enqueuedItems.count > turn2ChunksBefore
                && recorder.count(of: .assistantEmotion(.happy)) == 1
        }
        #expect(turn2AudioEnqueued)
        var turn2Finished = false
        for _ in 0..<20 {
            clock.advance(by: 5.0)
            if await spinUntil(maxIterations: 2_000, { recorder.count(of: .assistantSpeechEnded) == 2 }) {
                turn2Finished = true
                break
            }
        }
        #expect(turn2Finished)

        // 抢占 .thinking 旧轮（尚未发出 .assistantSpeechStarted）：绝不发幽灵 .assistantSpeechStarted / 多余 .assistantSpeechEnded
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let turn3Thinking = await spinUntil { recorder.count(of: .userSpeechEnded) == 3 }
        #expect(turn3Thinking)
        let speechStartedBeforeThinkingInterrupt = recorder.count(of: .assistantSpeechStarted)
        let speechEndedBeforeThinkingInterrupt = recorder.count(of: .assistantSpeechEnded)

        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(2000 + index)))
        }
        let turn4Started = await spinUntil { recorder.count(of: .userSpeechStarted) == 4 }
        #expect(turn4Started)
        for _ in 0..<200 { await Task.yield() }
        #expect(recorder.count(of: .assistantSpeechStarted) == speechStartedBeforeThinkingInterrupt)
        #expect(recorder.count(of: .assistantSpeechEnded) == speechEndedBeforeThinkingInterrupt)
        await engine.stop()
    }

    @Test("B-5：muted/paused 遵守 PV-2、互不覆盖 gateState，且不推入死 thinking")
    func mutedAndPausedPreservePrivacyGateStateAndSafeTurnExit() async throws {
        // 1) 启动前已 muted：start(context:) 严禁建立云端会话（PV-2）
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)

            engine.setMuted(true)
            let mutedReady = await spinUntilAsync {
                await engine.currentDiagnostics().gateState == .muted
            }
            #expect(mutedReady)

            try await startStandardEngine(engine: engine)
            let diag = await engine.currentDiagnostics()
            #expect(diag.gateState == .muted)
            #expect(diag.connectionState == .lost)
            #expect(factory.factoryCallCount == 0)

            // muted 下切 paused / normal / routeChanged / 切闸门均不得覆盖 .muted 或触发重连
            engine.setGazeDecision(.paused)
            engine.setGazeDecision(.normal)
            audioIO.emitSessionEvent(.routeChanged(reason: "bt"))
            await engine.updateVoiceGateKind(.speechDetector)
            let diagAfterEvents = await engine.currentDiagnostics()
            #expect(diagAfterEvents.gateState == .muted)
            #expect(factory.factoryCallCount == 0)
            await engine.stop()
        }

        // 2) paused 下 setMuted(true) -> setMuted(false) 必须保持 .paused 且不重连
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)

            try await startStandardEngine(engine: engine)
            engine.setGazeDecision(.paused)
            let pausedClosed = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.gateState == .paused && d.connectionState == .lost
            }
            #expect(pausedClosed)

            engine.setMuted(true)
            let mutedShown = await spinUntilAsync {
                await engine.currentDiagnostics().gateState == .muted
            }
            #expect(mutedShown)

            engine.setMuted(false)
            let backToPaused = await spinUntilAsync {
                await engine.currentDiagnostics().gateState == .paused
            }
            #expect(backToPaused)
            for _ in 0..<200 { await Task.yield() }
            let diag = await engine.currentDiagnostics()
            #expect(diag.gateState == .paused)
            #expect(diag.connectionState == .lost)
            #expect(factory.factoryCallCount == 1)
            await engine.stop()
        }

        // 3) 正在说话（listening）时 muted / interruptionBegan 不发 userSpeechEnded 推入死 thinking，并发出安全退出事件
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            for index in 0..<6 {
                audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
            }
            let listening = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
            #expect(listening)

            engine.setMuted(true)
            let exitedSafely = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(exitedSafely)
            #expect(recorder.count(of: .userSpeechEnded) == 0)
            #expect(recorder.count(of: .assistantSpeechStarted) == 1)
            await engine.stop()
        }
    }

    @Test("R2-2：gate 处于 open 上传期间切换 gaze normal → raised 保持 open(raised) 且不丢帧")
    func gazeNormalToRaisedWhileGateOpenPreservesUploadingWithoutDroppingFrames() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)

        // 先打开 gate 进入 .open(threshold: .normal)
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -20, hostTime: UInt64(index)))
        }
        let opened = await spinUntil {
            recorder.events.contains(.gateStateChanged(.open(threshold: .normal)))
        }
        #expect(opened)

        let eventCountBeforeGazeSwitch = recorder.events.count
        let sentCountBeforeGazeSwitch = session.sentChunkCount

        // 上传中途切换视线决策 .normal -> .raised，应直接切换为 .open(threshold: .raised) 而非 .closed
        engine.setGazeDecision(.raised)
        let switchedToOpenRaised = await spinUntilAsync {
            await engine.currentDiagnostics().gateState == .open(threshold: .raised)
        }
        #expect(switchedToOpenRaised)

        let gateEventsAfterSwitch = recorder.events.dropFirst(eventCountBeforeGazeSwitch).compactMap { event -> GateState? in
            if case .gateStateChanged(let state) = event { return state }
            return nil
        }
        #expect(gateEventsAfterSwitch.contains(.open(threshold: .raised)))
        #expect(!gateEventsAfterSwitch.contains(.closed(threshold: .raised)))
        #expect(!gateEventsAfterSwitch.contains(.closed(threshold: .normal)))

        // 继续输入 3 帧人声，必须全部送达 session（零丢帧）
        let baselineProcessed = await engine.processedInputChunkCount()
        for index in 0..<3 {
            audioIO.emitInput(makeSineChunk(dbfs: -20, hostTime: UInt64(100 + index)))
        }
        let forwarded = await spinUntilAsync {
            await engine.processedInputChunkCount() >= baselineProcessed + 3
        }
        #expect(forwarded)
        #expect(session.sentChunkCount == sentCountBeforeGazeSwitch + 3)
        await engine.stop()
    }

    @Test("调试快照记录解析前原文 rawAssistantText 与 tagWarnings")
    func diagnosticsRecordPreservesRawAssistantTextAndTagWarnings() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        let deltas = [
            "<user : calm>",
            "<emo: happy>你好",
            "<audio_tag:laugh>",
            "呀</emo>",
        ]
        for delta in deltas {
            session.emit(.textDelta(delta))
        }
        session.emit(.responseDone)

        let finished = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(finished)

        let diag = await engine.currentDiagnostics()
        let turn = try #require(diag.recentTurns.first)
        #expect(turn.rawAssistantText == deltas.joined())
        #expect(turn.assistantText == "你好呀")
        #expect(turn.userEmotion == .calm)
        #expect(turn.emotionTags == [.happy])
        #expect(turn.tagWarnings == ["<audio_tag:laugh>", "</emo>"])
        await engine.stop()
    }

    @Test("listening 阶段收到的迟到 textDelta/responseDone 被静默忽略且不污染 firstTextAt，随后新轮正常完成")
    func lateTextDeltaAndResponseDoneWhileListeningAreIgnoredWithoutPollutingMetrics() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)

        // 打开本地闸门进入 .listening（尚未 finishUserTurn）。
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        let listeningStarted = await spinUntil { recorder.count(of: .userSpeechStarted) == 1 }
        #expect(listeningStarted)
        #expect(session.finishUserTurnCount == 0)

        // 模拟上一轮取消后在途迟到的 .textDelta / .responseDone 落入 .listening 阶段，
        // 紧跟一条 .userTranscript 作为 FIFO 栅栏确保输出循环已处理完前两条事件。
        session.emit(.textDelta("user:calm><emo:playful>旧轮残余"))
        session.emit(.responseDone)
        session.emit(.userTranscript("我在说话", isFinal: false))
        let barrierObserved = await spinUntil {
            recorder.events.contains(.userTranscript("我在说话", isFinal: false))
        }
        #expect(barrierObserved)

        let diagWhileListening = await engine.currentDiagnostics()
        let listeningTurn = try #require(diagWhileListening.recentTurns.first)
        #expect(listeningTurn.rawAssistantText.isEmpty)
        #expect(listeningTurn.assistantText.isEmpty)
        #expect(listeningTurn.metrics.firstTextAt == nil)
        #expect(recorder.count(of: .assistantSpeechStarted) == 0)
        #expect(recorder.count(of: .assistantSpeechEnded) == 0)

        // 用户说完，本地闸门关闭进入 .thinking 并触发 finishUserTurn。
        clock.advance(by: 0.5)
        for _ in 0..<40 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let finishedUserTurn = await spinUntil {
            session.finishUserTurnCount == 1 && recorder.count(of: .userSpeechEnded) == 1
        }
        #expect(finishedUserTurn)

        // 推进时钟后收到本轮完整回复，验证 rawAssistantText / assistantText 与 firstTextAt 均正常。
        clock.advance(by: 0.2)
        session.emit(.textDelta("<user:calm><emo:neutral>正常回复"))
        session.emit(.responseDone)
        let assistantFinished = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(assistantFinished)

        let diagAfterReply = await engine.currentDiagnostics()
        let completedTurn = try #require(diagAfterReply.recentTurns.first)
        #expect(completedTurn.rawAssistantText == "<user:calm><emo:neutral>正常回复")
        #expect(completedTurn.assistantText == "正常回复")
        #expect(completedTurn.userEmotion == .calm)
        #expect(completedTurn.emotionTags == [.neutral])
        let userStoppedAt = try #require(completedTurn.metrics.userStoppedAt)
        let firstTextAt = try #require(completedTurn.metrics.firstTextAt)
        #expect(firstTextAt >= userStoppedAt)
        await engine.stop()
    }
}
