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

    var activeWaiterCount: Int {
        state.withLock { $0.waiters.count }
    }

    func hasWaiter(near target: TimeInterval, tolerance: TimeInterval = 1e-3) -> Bool {
        state.withLock { s in
            s.waiters.values.contains { abs($0.target - target) <= tolerance }
        }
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
        var instructions: [String] = []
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
        var sentHostTimes: [UInt64] = []
        var connectSuspended = false
        var connectReleased = false
        var connectContinuations: [CheckedContinuation<Void, Never>] = []
        var suspendedCloseCount = 0
        var closeReleased = false
        var closeContinuations: [CheckedContinuation<Void, Never>] = []
        var finishUserTurnSuspended = false
        var finishUserTurnReleased = false
        var finishUserTurnContinuations: [CheckedContinuation<Void, Never>] = []
        var instructionsUpdates: [String] = []
        var updateInstructionsAttemptCount = 0
        var updateInstructionsSuspended = false
        var updateInstructionsReleased = false
        var updateInstructionsContinuations: [CheckedContinuation<Void, Never>] = []
        var continuation: AsyncThrowingStream<RealtimeOutput, any Error>.Continuation
    }

    private let connectError: (any Error)?
    private let finishUserTurnError: (any Error)?
    private let updateInstructionsError: (any Error)?
    private let suspendsConnect: Bool
    private let suspendsClose: Bool
    private let suspendsFinishUserTurn: Bool
    private let suspendsUpdateInstructions: Bool
    private let onAction: (@Sendable (String) -> Void)?
    private let state: OSAllocatedUnfairLock<State>
    let output: AsyncThrowingStream<RealtimeOutput, any Error>

    init(
        connectError: (any Error)? = nil,
        finishUserTurnError: (any Error)? = nil,
        updateInstructionsError: (any Error)? = nil,
        suspendsConnect: Bool = false,
        suspendsClose: Bool = false,
        suspendsFinishUserTurn: Bool = false,
        suspendsUpdateInstructions: Bool = false,
        onAction: (@Sendable (String) -> Void)? = nil
    ) {
        self.connectError = connectError
        self.finishUserTurnError = finishUserTurnError
        self.updateInstructionsError = updateInstructionsError
        self.suspendsConnect = suspendsConnect
        self.suspendsClose = suspendsClose
        self.suspendsFinishUserTurn = suspendsFinishUserTurn
        self.suspendsUpdateInstructions = suspendsUpdateInstructions
        self.onAction = onAction
        let pair = AsyncThrowingStream<RealtimeOutput, any Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.output = pair.0
        self.state = OSAllocatedUnfairLock(initialState: State(continuation: pair.1))
    }

    deinit {
        releaseConnect()
        releaseClose()
        releaseFinishUserTurn()
        releaseUpdateInstructions()
    }

    var instructions: [String] { state.withLock { $0.instructions } }
    var connectCount: Int { state.withLock { $0.connectCount } }
    var sentChunkCount: Int { state.withLock { $0.sentChunkCount } }
    var sentByteCount: Int { state.withLock { $0.sentByteCount } }
    var sentHostTimes: [UInt64] { state.withLock { $0.sentHostTimes } }
    var sendAttemptCount: Int { state.withLock { $0.sendAttemptCount } }
    var finishUserTurnAttemptCount: Int { state.withLock { $0.finishUserTurnAttemptCount } }
    var cancelCount: Int { state.withLock { $0.cancelCount } }
    var clearCount: Int { state.withLock { $0.clearCount } }
    var sentChunkCountAtLastClear: Int { state.withLock { $0.sentChunkCountAtLastClear } }
    var closeCount: Int { state.withLock { $0.closeCount } }
    var finishUserTurnCount: Int { state.withLock { $0.finishUserTurnCount } }
    var instructionsUpdates: [String] { state.withLock { $0.instructionsUpdates } }
    var updateInstructionsAttemptCount: Int { state.withLock { $0.updateInstructionsAttemptCount } }
    var isUpdateInstructionsSuspended: Bool { state.withLock { $0.updateInstructionsSuspended } }
    var suspendedCloseCount: Int { state.withLock { $0.suspendedCloseCount } }
    var isConnectSuspended: Bool { state.withLock { $0.connectSuspended } }
    var isFinishUserTurnSuspended: Bool { state.withLock { $0.finishUserTurnSuspended } }

    func releaseFinishUserTurn() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.finishUserTurnReleased = true
            s.finishUserTurnSuspended = false
            let list = s.finishUserTurnContinuations
            s.finishUserTurnContinuations.removeAll()
            return list
        }
        for c in continuations {
            c.resume()
        }
    }

    func releaseUpdateInstructions() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.updateInstructionsReleased = true
            s.updateInstructionsSuspended = false
            let list = s.updateInstructionsContinuations
            s.updateInstructionsContinuations.removeAll()
            return list
        }
        for continuation in continuations {
            continuation.resume()
        }
    }

    func releaseConnect() {
        let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.connectReleased = true
            s.connectSuspended = false
            let list = s.connectContinuations
            s.connectContinuations.removeAll()
            return list
        }
        for c in continuations {
            c.resume()
        }
    }

    func connect(instructions: String) async throws {
        state.withLock { s in
            s.connectCount += 1
            s.instructions.append(instructions)
        }
        if suspendsConnect {
            await withCheckedContinuation { continuation in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if s.connectReleased { return true }
                    s.connectSuspended = true
                    s.connectContinuations.append(continuation)
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                }
            }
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
            s.sentHostTimes.append(audio.hostTime)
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
        if suspendsFinishUserTurn {
            await withCheckedContinuation { continuation in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if s.finishUserTurnReleased { return true }
                    s.finishUserTurnSuspended = true
                    s.finishUserTurnContinuations.append(continuation)
                    return false
                }
                if shouldResumeNow {
                    continuation.resume()
                }
            }
        }
        if let finishUserTurnError {
            throw finishUserTurnError
        }
    }

    func cancelResponse() async {
        onAction?("session.cancelResponse")
        state.withLock { $0.cancelCount += 1 }
    }

    func clearInputBuffer() async {
        onAction?("session.clearInputBuffer")
        state.withLock { s in
            s.clearCount += 1
            s.sentChunkCountAtLastClear = s.sentChunkCount
        }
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
                if shouldResumeNow {
                    continuation.resume()
                }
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

private final class RecordedEvents: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [ConversationRecordingEvent]())
    func append(_ event: ConversationRecordingEvent) { storage.withLock { $0.append(event) } }
    var events: [ConversationRecordingEvent] { storage.withLock { $0 } }
    var turns: [RecordedTurn] {
        events.compactMap { if case .turnFinished(_, let turn) = $0 { turn } else { nil } }
    }
}

private func makeEngine(
    audioIO: any AudioIO,
    sessionFactory: SessionFactoryBox,
    tts: any TTSProvider,
    clock: EngineManualClock,
    reconnectDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)],
    stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil,
    bargeInParams: BargeInParams = BargeInParams(),
    recorded: RecordedEvents? = nil,
    refresh: (@Sendable (MemoryContextRefresh) async throws -> String?)? = nil,
    greetingStateStore: (any GreetingStateStore)? = nil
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
        stopPhraseRecognizer: stopPhraseRecognizer,
        clock: clock,
        config: RealtimeTextConversationEngineConfig(
            driverID: "controlled-realtime",
            reconnectDelays: reconnectDelays,
            connectTimeout: .seconds(10),
            maxRecentTurns: recorded == nil ? 20 : 1,
            voiceGateKind: .energy,
            bargeInParams: bargeInParams
        ),
        onRecordingEvent: recorded.map { recorder in
            { @Sendable event in recorder.append(event) }
        },
        refreshMemoryContext: refresh,
        greetingStateStore: greetingStateStore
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

    @Test("记录会话只在启动成功后开启，取消启动不会留下会话")
    func recordingStartsOnlyAfterSuccessfulStartup() async throws {
        let clock = EngineManualClock()
        let stalled = ControlledRealtimeSession(suspendsConnect: true)
        let rejected = ControlledRealtimeSession(connectError: RealtimeError.authFailed)
        let ready = ControlledRealtimeSession()
        let recorded = RecordedEvents()
        let engine = makeEngine(
            audioIO: FakeAudioIO(clock: clock),
            sessionFactory: SessionFactoryBox(sessions: [stalled, rejected, ready]),
            tts: FakeTTSProvider(clock: clock),
            clock: clock,
            recorded: recorded
        )

        let startup = Task { try await startStandardEngine(engine: engine) }
        #expect(await spinUntil { stalled.isConnectSuspended })
        #expect(recorded.events.isEmpty)
        await engine.stop()
        stalled.releaseConnect()
        try await startup.value
        #expect(recorded.events.isEmpty)

        await #expect(throws: RealtimeError.self) { try await startStandardEngine(engine: engine) }
        #expect(recorded.events.isEmpty)

        try await startStandardEngine(engine: engine)
        await engine.stop()
        await engine.stop()
        let events = recorded.events
        try #require(events.count == 2)
        guard case .sessionStarted(let startID, _) = events[0],
              case .sessionEnded(let endID, _) = events[1]
        else {
            Issue.record("Expected one session start followed by its end")
            return
        }
        #expect(startID == endID)
    }

    @Test("首连挂起期间解除静音不启动第二条连接，先记录会话再处理预排队的轮次")
    func recordingStartupOwnsFirstConnection() async throws {
        let clock = EngineManualClock()
        let first = ControlledRealtimeSession(suspendsConnect: true)
        let second = ControlledRealtimeSession()
        let sessions = SessionFactoryBox(sessions: [first, second])
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: FakeAudioIO(clock: clock), sessionFactory: sessions,
                                tts: FakeTTSProvider(clock: clock), clock: clock, recorded: recorded)
        let startup = Task { try await startStandardEngine(engine: engine) }
        #expect(await spinUntil { first.isConnectSuspended })
        engine.setMuted(true)
        #expect(await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted })
        engine.setMuted(false)
        #expect(await spinUntilAsync { await engine.currentDiagnostics().gateState != .muted })
        await engine.reconnectNow()
        #expect(sessions.factoryCallCount == 1)
        #expect(recorded.events.isEmpty)

        first.emit(.speechStarted)
        first.emit(.speechEnded)
        first.emit(.userTranscript("预排队的转写", isFinal: true))
        first.emit(.responseDone)
        first.releaseConnect()
        try await startup.value
        #expect(await spinUntil { recorded.turns.count == 1 })
        await engine.stop()

        #expect(sessions.factoryCallCount == 1)
        #expect(recorded.turns.first?.userText == "预排队的转写")
        let events = recorded.events
        try #require(events.count == 3)
        guard case .sessionStarted(let started, _) = events[0],
              case .turnFinished(let finished, _) = events[1],
              case .sessionEnded(let ended, _) = events[2]
        else {
            Issue.record("Expected session start before turn and session end")
            return
        }
        #expect(started == finished && finished == ended)
    }

    @Test("首连挂起期间暂停，成功建立本地会话，恢复后仍可重连")
    func pausedStartupReleasesConnectionOwnershipAfterRecordingStarts() async throws {
        let clock = EngineManualClock()
        let pending = ControlledRealtimeSession(suspendsConnect: true)
        let resumed = ControlledRealtimeSession()
        let sessions = SessionFactoryBox(sessions: [pending, resumed])
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: FakeAudioIO(clock: clock), sessionFactory: sessions,
                                tts: FakeTTSProvider(clock: clock), clock: clock, recorded: recorded)
        let startup = Task { try await startStandardEngine(engine: engine) }
        #expect(await spinUntil { pending.isConnectSuspended })
        engine.setGazeDecision(.paused)
        #expect(await spinUntilAsync { await engine.currentDiagnostics().gateState == .paused })
        #expect(recorded.events.isEmpty)
        pending.releaseConnect()
        try await startup.value
        #expect(pending.closeCount == 1)
        #expect(sessions.factoryCallCount == 1)
        #expect(recorded.events.count == 1)

        engine.setGazeDecision(.normal)
        #expect(await spinUntilAsync { await engine.currentDiagnostics().connectionState == .connected })
        #expect(resumed.connectCount == 1)
        #expect(recorded.events.count == 1)
        await engine.stop()
        #expect(recorded.events.count == 2)
    }

    @Test("并行 stop 等待同一次暂停中的会话关闭与最终记录")
    func duplicateStopJoinsShutdown() async throws {
        let clock = EngineManualClock()
        let session = ControlledRealtimeSession(suspendsClose: true)
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: FakeAudioIO(clock: clock), sessionFactory: SessionFactoryBox(sessions: [session]),
                                tts: FakeTTSProvider(clock: clock), clock: clock, recorded: recorded)
        try await startStandardEngine(engine: engine)
        let firstStop = Task { await engine.stop() }
        #expect(await spinUntil { session.suspendedCloseCount == 1 })
        let secondStop = Task { await engine.stop() }
        #expect(await spinUntilAsync { await engine.joinedStopCountForTesting() == 1 })
        #expect(recorded.events.count == 1)
        session.releaseClose()
        await firstStop.value
        await secondStop.value
        #expect(session.closeCount == 1)
        #expect(recorded.events.count == 2)
    }

    private actor SentenceEnqueueGate {
        private var waiter: CheckedContinuation<Void, Never>?
        private var released = false

        var isSuspended: Bool { waiter != nil }

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func release() {
            released = true
            waiter?.resume()
            waiter = nil
        }
    }

    @Test("首句入队期间中断会保留同一片段的全部已解析净文本")
    func recordingKeepsCompleteParsedFragmentWhenEnqueueSuspends() async throws {
        let clock = EngineManualClock()
        let session = ControlledRealtimeSession()
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: FakeAudioIO(clock: clock), sessionFactory: SessionFactoryBox(sessions: [session]),
                                tts: FakeTTSProvider(clock: clock), clock: clock, recorded: recorded)
        let gate = SentenceEnqueueGate()
        await engine.setSentenceEnqueueHookForTesting { await gate.wait() }
        let events = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<emo:gentle>第一句。<emo:happy>第二句。"))
        #expect(await spinUntilAsync { await gate.isSuspended })
        engine.interrupt()
        let captured = await spinUntil { recorded.turns.count == 1 }
        #expect(captured)
        await gate.release()
        await engine.stop()

        let saved = try #require(recorded.turns.first)
        #expect(saved.wasInterrupted)
        #expect(saved.assistantText == "第一句。第二句。")
        #expect(saved.assistantEmotions == ["gentle", "happy"])
        #expect(!events.events.contains(.assistantText("第二句。")))
        #expect(recorded.turns.count == 1)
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
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock, recorded: recorded)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.sentChunkCount > 0)
        #expect(await engine.currentDiagnostics().uploadedAudioBytes > 0)

        clock.advance(by: 0.125)
        session.emit(.speechEnded) // 服务端晚到，E-1 必须去重
        session.emit(.userTranscript("今天", isFinal: false))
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
        let turn = try #require(recorded.turns.first)
        #expect(recorded.events.count == 3)
        #expect(turn.id == diagnostics.recentTurns.first?.turnID)
        #expect(turn.userText == "今天好累")
        #expect(turn.userEmotion == "tired")
        #expect(turn.assistantText == "今天累坏了吧？先歇会儿。")
        #expect(turn.assistantEmotions == ["gentle", "happy"])
        #expect(turn.answerLatencyMs == 925)
        #expect(!turn.wasInterrupted)

    }

    @Test("T040：<user> 跨 textDelta 分片时 userEmotion 严格先于首个 assistantSpeechStarted")
    func fragmentedUserEmotionPrecedesFirstAssistantSpeechStarted() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(200), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 200, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        // <user:sad> 标签跨两个流式分片到达；无论分片边界如何，事件顺序契约都必须成立。
        session.emit(.textDelta("<us"))
        session.emit(.textDelta("er:sad><emo:gentle>我在呢，先陪陪你。"))
        session.emit(.responseDone)

        let speechStarted = await spinUntil {
            recorder.events.contains(.assistantSpeechStarted)
        }
        #expect(speechStarted)

        let events = recorder.events
        #expect(recorder.count(of: .userEmotion(.sad)) == 1)
        guard let userEmotionIndex = events.firstIndex(of: .userEmotion(.sad)),
              let speechStartIndex = events.firstIndex(of: .assistantSpeechStarted)
        else {
            Issue.record("缺少必要事件：\(events)")
            return
        }
        #expect(userEmotionIndex < speechStartIndex)

        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.first?.userEmotion == .sad)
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
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock, recorded: recorded)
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
        #expect(recorded.turns.map(\.wasInterrupted) == [true])
        #expect(recorded.events.count == 3)
    }

    @Test("stop 时播放未完成：立即 flush/stop 返回，不等待自然排干")
    func stopDuringPlaybackReturnsWithoutWaitingForNaturalDrain() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, chunkDurationMilliseconds: 20, clock: clock)
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock, recorded: recorded)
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
        #expect(recorded.turns.map(\.wasInterrupted) == [true])
        #expect(recorded.events.count == 3)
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
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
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

        // 播放期间用户以足够大声（> playbackBoostDB）连续开口 >= 250 ms（13 × 20 ms = 260 ms）抢占开启 Turn 2
        for index in 0..<13 {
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
        #expect(await spinUntil {
            recorder.events.dropFirst(eventCountBeforeGazeSwitch).contains(.gateStateChanged(.open(threshold: .raised)))
        })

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

    @Test("截断的情绪标签只保留在原文和警告中，净文本、录音记录和 TTS 均无残片")
    func truncatedControlTagsNeverReachSpeechOrRecording() async throws {
        let clock = EngineManualClock()
        let audio = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let tts = FakeTTSProvider(clock: clock)
        let recorded = RecordedEvents()
        let engine = makeEngine(audioIO: audio, sessionFactory: SessionFactoryBox(sessions: [session]),
                                tts: tts, clock: clock, recorded: recorded)
        let events = EventRecorder()
        let task = startEventRecorder(engine: engine, recorder: events)
        defer { task.cancel() }
        try await startStandardEngine(engine: engine)

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("嗯。", isFinal: true))
        session.emit(.textDelta("<user:calm><emo:"))
        session.emit(.textDelta("g"))
        session.emit(.responseDone)
        try #require(await spinUntil { events.count(of: .assistantSpeechEnded) == 1 })
        let diagnostics = await engine.currentDiagnostics()
        let turn = try #require(diagnostics.recentTurns.first)
        #expect(turn.rawAssistantText == "<user:calm><emo:g")
        #expect(turn.tagWarnings == ["<emo:g"])
        #expect(turn.assistantText.isEmpty && turn.emotionTags.isEmpty)
        #expect(events.count(of: .userEmotion(.calm)) == 1)
        #expect(events.count(of: .assistantSpeechStarted) == 1)
        #expect(tts.recordedRequests.isEmpty)
        #expect(audio.enqueuedItems.isEmpty)
        #expect(recorded.turns.map(\.assistantText) == [""])

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.userTranscript("在吗？", isFinal: true))
        session.emit(.textDelta("<emo:g"))
        session.emit(.textDelta("entle>我在。<cmd:photo"))
        session.emit(.responseDone)
        try #require(await spinUntil { events.count(of: .assistantSpeechEnded) == 2 })
        #expect(tts.recordedRequests == [.init(sentence: "我在。", emotion: .gentle)])
        #expect(recorded.turns.map(\.assistantText) == ["", "我在。"])
        #expect(events.count(of: .assistantCommand(.photo)) == 0)
        let spoken = events.events.compactMap { event -> String? in
            guard case .assistantText(let text) = event else { return nil }
            return text
        }
        #expect(spoken == ["我在。"])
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

    // MARK: - 003 Phase 6（US4 打断：T043 确定性测试矩阵）

    private final class CallOrderSpy: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock(initialState: [String]())

        func record(_ label: String) {
            state.withLock { $0.append(label) }
        }

        var entries: [String] {
            state.withLock { $0 }
        }
    }

    private final class OrderRecordingAudioIO: AudioIO, @unchecked Sendable {
        let base: FakeAudioIO
        let spy: CallOrderSpy

        init(base: FakeAudioIO, spy: CallOrderSpy) {
            self.base = base
            self.spy = spy
        }

        var input: AsyncStream<AudioChunk> { base.input }
        var outputLevel: AsyncStream<Float> { base.outputLevel }
        var sessionEvents: AsyncStream<AudioSessionEvent> { base.sessionEvents }
        var isPlaying: Bool { get async { await base.isPlaying } }
        var remainingInterruptiblePlaybackDuration: TimeInterval {
            get async { await base.remainingInterruptiblePlaybackDuration }
        }

        func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async {
            await base.enqueue(chunk, turnID: turnID, interruptible: interruptible)
        }

        func flush() async {
            spy.record("audioIO.flush")
            await base.flush()
        }

        func cancel(turnID: UUID) async {
            await base.cancel(turnID: turnID)
        }

        func start() async throws { try await base.start() }
        func stop() async { await base.stop() }
        func waitForTurnPlaybackEnd(_ turnID: UUID) async { await base.waitForTurnPlaybackEnd(turnID) }
        func setPlaybackGain(_ gain: Float) async { await base.setPlaybackGain(gain) }
    }

    private final class OrderRecordingTTSProvider: TTSProvider, @unchecked Sendable {
        let base: FakeTTSProvider
        let spy: CallOrderSpy

        init(base: FakeTTSProvider, spy: CallOrderSpy) {
            self.base = base
            self.spy = spy
        }

        var outputFormat: AudioFormatDescription { base.outputFormat }

        func synthesize(_ text: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
            base.synthesize(text, emotion: emotion)
        }

        func cancelAll() async {
            spy.record("tts.cancelAll")
            await base.cancelAll()
        }
    }

    @Test("T043 1a + B-4 + E-2：注视中插话严格遵守调用序、事件序、preRoll 续传与 M_bargein 记录")
    func bargeIn1aStrictB4OrderE2EventsPreRollAndMBargeIn() async throws {
        let clock = EngineManualClock()
        let spy = CallOrderSpy()
        let rawAudioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let audioIO = OrderRecordingAudioIO(base: rawAudioIO, spy: spy)
        let session = ControlledRealtimeSession(onAction: { spy.record($0) })
        let factory = SessionFactoryBox(sessions: [session])
        let rawTTS = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let tts = OrderRecordingTTSProvider(base: rawTTS, spy: spy)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: rawAudioIO, recorder: recorder)

        session.emit(.textDelta("<emo:happy>这是一段很长很长很长的测试回复内容用于验证打断。"))
        session.emit(.responseDone)

        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !rawAudioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 注视中喂 13 × 20 ms = 260 ms >= 250 ms 强人声触发 1a
        for index in 0..<13 {
            rawAudioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(5000 + index)))
        }

        let interrupted = await spinUntil {
            recorder.count(of: .userSpeechStarted) == 2
                && recorder.count(of: .assistantSpeechEnded) == 1
                && recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
        }
        #expect(interrupted)

        // 1) B-4 严格调用序：audioIO.flush < tts.cancelAll < session.cancelResponse < session.clearInputBuffer
        let entries = spy.entries
        let flushIdx = try #require(entries.firstIndex(of: "audioIO.flush"))
        let ttsCancelIdx = try #require(entries.firstIndex(of: "tts.cancelAll"))
        let respCancelIdx = try #require(entries.firstIndex(of: "session.cancelResponse"))
        let clearIdx = try #require(entries.firstIndex(of: "session.clearInputBuffer"))
        #expect(flushIdx < ttsCancelIdx)
        #expect(ttsCancelIdx < respCancelIdx)
        #expect(respCancelIdx < clearIdx)

        // 2) E-2 严格事件序：新轮 .userSpeechStarted < 旧轮 .assistantSpeechEnded < .assistantSpeechInterrupted(.userBargeIn)
        let events = recorder.events
        let secondUserStart = try #require(
            events.enumerated().filter { $0.element == .userSpeechStarted }.map(\.offset).dropFirst().first
        )
        let firstEnded = try #require(events.firstIndex(of: .assistantSpeechEnded))
        let interruptedIdx = try #require(events.firstIndex(of: .assistantSpeechInterrupted(.userBargeIn)))
        #expect(secondUserStart < firstEnded)
        #expect(firstEnded < interruptedIdx)

        // 3) preRoll 在 clearInputBuffer 之后上传
        let preRollUploaded = await spinUntil {
            session.sentChunkCount > session.sentChunkCountAtLastClear
        }
        #expect(preRollUploaded)
        #expect(session.clearCount >= 1)

        // 4) M_bargein 已写入旧轮 TurnMetrics 与 LatencyRecorder
        let diag = await engine.currentDiagnostics()
        let oldTurn = try #require(diag.recentTurns.first { $0.bargeInTrigger == .userAcoustic })
        let mBargeIn = try #require(oldTurn.metrics.mBargeIn)
        #expect(mBargeIn >= 0)
        #expect(diag.latencyRecorder.samples(for: TurnMetrics.bargeInMetricKey).count == 1)

        await engine.stop()
    }

    @Test("T043 TTS-5：被打断后旧 turn 预取/迟到 TTS 块严禁再入队")
    func bargeInTTS5OldTurnLateChunksNeverEnqueueAfterCancel() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 250,
            chunkDurationMilliseconds: 20,
            chunkDelay: .milliseconds(50),
            clock: clock
        )
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        session.emit(.textDelta("<emo:gentle>第一句很长很长很长的话。第二句也很长很长。"))

        let turn1Speaking = await spinUntil {
            if recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty {
                return true
            }
            clock.advance(by: 0.05)
            return false
        }
        #expect(turn1Speaking)
        let oldTurnID = try #require(audioIO.enqueuedItems.first?.turnID)

        for index in 0..<13 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(6000 + index)))
        }
        let interrupted = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
        }
        #expect(interrupted)

        let oldTurnCountAtInterrupt = audioIO.enqueuedItems.filter { $0.turnID == oldTurnID }.count
        // 模拟旧轮迟到 textDelta 与时钟推进让旧预取完成
        session.emit(.textDelta("第三句迟到残余文本。"))
        session.emit(.responseDone)
        clock.advance(by: 1.0)
        for _ in 0..<200 { await Task.yield() }

        let oldTurnCountAfterLateEvents = audioIO.enqueuedItems.filter { $0.turnID == oldTurnID }.count
        #expect(oldTurnCountAfterLateEvents == oldTurnCountAtInterrupt)
        await engine.stop()
    }

    @Test("T043 剩余时长保护：responseDone 后剩余 < 2.0 s 忽略 1a/服务端/1b；responseDone 未到达始终允许打断")
    func minRemainingPlaybackProtectionAndStreamingAllowance() async throws {
        // 1) responseDone 已到达且剩余仅 1.5 s (< 2.0 s)：1a / 服务端 / 1b 均不触发
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 100, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)

            // 10 字 × 0.1 s = 1.0 s，并覆盖 AudioIO 剩余时长为 1.5 s (< 2.0 s)
            audioIO.setRemainingInterruptibleDurationOverride(1.5)
            session.emit(.textDelta("<emo:neutral>短回答一二三四五六七。"))
            session.emit(.responseDone)

            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)
            // 等待 playSentence 把当前句所有 chunk 入队并进入 waitForTurnPlaybackEnd（确保 activeSentenceRemaining 已清零）
            let allEnqueued = await spinUntil { audioIO.enqueuedItems.count >= 50 }
            #expect(allEnqueued)

            // 1a：喂 400 ms (20 × 20 ms) 强人声，不触发打断
            let beforeCount = await engine.processedInputChunkCount()
            for index in 0..<20 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(7000 + index)))
            }
            _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeCount + 20 }
            #expect(audioIO.flushCount == 0)
            #expect(recorder.count(of: .userSpeechStarted) == 1)

            // 服务端 speechStarted：同样被剩余时长保护忽略
            session.emit(.speechStarted)
            for _ in 0..<200 { await Task.yield() }
            #expect(audioIO.flushCount == 0)
            #expect(recorder.count(of: .userSpeechStarted) == 1)

            // 1b：未注视超过宽限也不启动端侧停口令识别
            let startsBefore1b = stopRecognizer.startListeningCount
            await engine.setUserLookingAtScreenForTesting(false)
            clock.advance(by: 1.2)
            let before1bCount = await engine.processedInputChunkCount()
            for index in 0..<10 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(7100 + index)))
            }
            _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before1bCount + 10 }
            #expect(stopRecognizer.startListeningCount == startsBefore1b)
            #expect(audioIO.flushCount == 0)
            await engine.stop()
        }

        // 2) responseDone 未到达时，即使已入队音频仅 0.5 s，依然允许 1a 打断
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)

            audioIO.setRemainingInterruptibleDurationOverride(0.5)
            // 不发 responseDone，模拟模型仍在流式输出（后续字触发首句切出，第二句仍在缓冲区）
            session.emit(.textDelta("<emo:neutral>第一句短文本。还在继续输出"))
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            for index in 0..<13 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(7200 + index)))
            }
            let interrupted = await spinUntil {
                recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
            }
            #expect(interrupted)
            #expect(audioIO.flushCount >= 1)
            await engine.stop()
        }
    }

    @Test("T043 1b 停口令：未注视超宽限激活 1b、PV-1 零上传、命中停播不续轮与 0.8 s 尾音抑制")
    func bargeIn1bStopPhrasePV1SilentStopAndPostSuppressionWindow() async throws {
        let clock = EngineManualClock()
        let spy = CallOrderSpy()
        let rawAudioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let audioIO = OrderRecordingAudioIO(base: rawAudioIO, spy: spy)
        let session = ControlledRealtimeSession(onAction: { spy.record($0) })
        let factory = SessionFactoryBox(sessions: [session])
        let rawTTS = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let tts = OrderRecordingTTSProvider(base: rawTTS, spy: spy)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        let prepared = await spinUntil { stopRecognizer.prepareCount == 1 }
        #expect(prepared)

        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: rawAudioIO, recorder: recorder)

        session.emit(.textDelta("<emo:gentle>这是一段很长很长很长用于验证端侧停口令的回答内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !rawAudioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 移开视线并等待宽限期（1.0 s）过期
        await engine.setUserLookingAtScreenForTesting(false)
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: 1.1)
        let gazeExpired = await spinUntilAsync {
            await engine.currentDiagnostics().isUserEffectivelyLooking == false
        }
        #expect(gazeExpired)

        // 1) 未注视超宽限后喂 400 ms 强人声：不触发 1a、不上传云端（PV-1）、1b 启动并收到音频块
        let sentBefore1b = session.sentChunkCount
        let finishTurnsBefore1b = session.finishUserTurnCount
        let startsBefore1b = stopRecognizer.startListeningCount
        let appendedBefore1b = stopRecognizer.appendedChunkCount
        let processedBefore = await engine.processedInputChunkCount()
        for index in 0..<20 {
            rawAudioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(8000 + index)))
        }
        let processed1b = await spinUntilAsync {
            await engine.processedInputChunkCount() >= processedBefore + 20
        }
        #expect(processed1b)
        #expect(session.sentChunkCount == sentBefore1b)
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        #expect(stopRecognizer.startListeningCount == startsBefore1b + 1)
        #expect(stopRecognizer.appendedChunkCount - appendedBefore1b >= 20)

        // 2) 端侧 partial 命中 "别说了"：严格 B-4、不发 .userSpeechStarted、不开启新轮、发 .assistantSpeechInterrupted(.stopPhrase)
        stopRecognizer.emitTranscript("好了别说了", isFinal: false)
        let stoppedByPhrase = await spinUntil {
            recorder.count(of: .assistantSpeechEnded) == 1
                && recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        }
        #expect(stoppedByPhrase)
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        #expect(session.finishUserTurnCount == finishTurnsBefore1b)
        #expect(stopRecognizer.stopListeningCount >= 1)

        let entries = spy.entries
        let flushIdx = try #require(entries.firstIndex(of: "audioIO.flush"))
        let ttsCancelIdx = try #require(entries.firstIndex(of: "tts.cancelAll"))
        let respCancelIdx = try #require(entries.firstIndex(of: "session.cancelResponse"))
        let clearIdx = try #require(entries.firstIndex(of: "session.clearInputBuffer"))
        #expect(flushIdx < ttsCancelIdx)
        #expect(ttsCancelIdx < respCancelIdx)
        #expect(respCancelIdx < clearIdx)

        let diag = await engine.currentDiagnostics()
        #expect(diag.lastMatchedStopPhrase == "别说了")
        let stoppedTurn = try #require(diag.recentTurns.first { $0.bargeInTrigger == .stopPhrase("别说了") })
        #expect(stoppedTurn.metrics.mBargeIn != nil)
        #expect(diag.latencyRecorder.samples(for: TurnMetrics.bargeInMetricKey).count == 1)

        // 3) 尾音抑制窗口（0.8 s）：0.3 s 内继续喂强人声被抑制，不开启新轮
        clock.advance(by: 0.3)
        let processedBeforeTail = await engine.processedInputChunkCount()
        for index in 0..<10 {
            rawAudioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(8100 + index)))
        }
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= processedBeforeTail + 10 }
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        #expect(session.sentChunkCount == sentBefore1b)

        // 超过 0.8 s 后正常开口可开启下一轮
        clock.advance(by: 0.6)
        for index in 0..<6 {
            rawAudioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(8200 + index)))
        }
        let nextTurnOpened = await spinUntil { recorder.count(of: .userSpeechStarted) == 2 }
        #expect(nextTurnOpened)
        await engine.stop()
    }

    @Test("T043 异常降级：1b 无权限或离线模型不可用时静默降级，仅 1a 正常生效")
    func stopPhraseRecognizerSilentDegradationPreserves1a() async throws {
        let degradedStatuses: [StopPhraseRecognizerStatus] = [
            .permissionDenied,
            .unavailable(reason: "离线模型未安装"),
        ]

        for degradedStatus in degradedStatuses {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: degradedStatus, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            let statusReflected = await spinUntilAsync {
                await engine.currentDiagnostics().stopPhraseStatus == degradedStatus
            }
            #expect(statusReflected)

            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            session.emit(.textDelta("<emo:gentle>这是一段很长很长的回答用于验证降级。"))
            session.emit(.responseDone)
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            // 未注视超宽限期间喂强人声：不崩、不误触 1a
            await engine.setUserLookingAtScreenForTesting(false)
            for _ in 0..<50 { await Task.yield() }
            clock.advance(by: 1.2)
            let gazeExpired = await spinUntilAsync {
                await engine.currentDiagnostics().isUserEffectivelyLooking == false
            }
            #expect(gazeExpired)
            let beforeUnseen = await engine.processedInputChunkCount()
            for index in 0..<15 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(9000 + index)))
            }
            _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeUnseen + 15 }
            #expect(recorder.count(of: .userSpeechStarted) == 1)
            #expect(stopRecognizer.startListeningCount == 0)

            // 恢复注视后 1a 正常触发
            await engine.setUserLookingAtScreenForTesting(true)
            for index in 0..<13 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(9100 + index)))
            }
            let bargeIn1aWorked = await spinUntil {
                recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
            }
            #expect(bargeIn1aWorked)
            await engine.stop()
        }
    }

    @Test("T043 回归：正常播完、stop、网络断线、手动 interrupt 与抢占 thinking 均不发 assistantSpeechInterrupted")
    func nonBargeInExitsNeverEmitAssistantSpeechInterrupted() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)

        // 1) 手动 interrupt() 不发 assistantSpeechInterrupted
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session1.emit(.textDelta("<emo:gentle>手动打断测试长文本内容一二三四。"))
        session1.emit(.responseDone)
        let speaking1 = await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 }
        #expect(speaking1)
        engine.interrupt()
        let ended1 = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(ended1)

        // 2) 抢占 .thinking 不发 assistantSpeechInterrupted
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let thinking2 = await spinUntil { recorder.count(of: .userSpeechEnded) == 2 }
        #expect(thinking2)
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(9500 + index)))
        }
        let preempted = await spinUntil { recorder.count(of: .userSpeechStarted) == 3 }
        #expect(preempted)

        // 3) 网络断线不发 assistantSpeechInterrupted
        session1.finishOutput(throwing: RealtimeError.network(underlying: "drop"))
        let reconnecting = await spinUntilAsync {
            await engine.currentDiagnostics().connectionState == .reconnecting(attempt: 1)
        }
        #expect(reconnecting)
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: 0.6)
        let reconnected = await spinUntil { session2.connectCount == 1 }
        #expect(reconnected)

        // 4) 正常播完 + stop() 不发 assistantSpeechInterrupted
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session2.emit(.textDelta("<emo:neutral>正常播完。"))
        session2.emit(.responseDone)
        let speaking2 = await spinUntil { recorder.count(of: .assistantSpeechStarted) >= 2 }
        #expect(speaking2)
        for _ in 0..<5 {
            clock.advance(by: 5.0)
            await Task.yield()
        }
        await engine.stop()

        let hasInterrupted = recorder.events.contains { event in
            if case .assistantSpeechInterrupted = event { return true }
            return false
        }
        #expect(hasInterrupted == false)
    }

    private final class SuspendingStopPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable {
        private struct State {
            var status: StopPhraseRecognizerStatus = .idle
            var lastTranscript: String?
            var startListeningCount = 0
            var stopListeningCount = 0
            var appendedChunkCount = 0
            var suspendNextStart = false
            var startSuspended = false
            var startContinuation: CheckedContinuation<Void, Never>?
            var continuation: AsyncStream<StopPhraseMatch>.Continuation?
        }

        private let state: OSAllocatedUnfairLock<State>
        let matches: AsyncStream<StopPhraseMatch>

        init(suspendNextStart: Bool = false) {
            let pair = AsyncStream<StopPhraseMatch>.makeStream(bufferingPolicy: .bufferingNewest(8))
            self.matches = pair.0
            self.state = OSAllocatedUnfairLock(initialState: State(
                suspendNextStart: suspendNextStart,
                continuation: pair.1
            ))
        }

        func setSuspendNextStart(_ value: Bool) {
            state.withLock { $0.suspendNextStart = value }
        }

        var status: StopPhraseRecognizerStatus {
            get async { state.withLock { $0.status } }
        }

        var lastTranscript: String? {
            get async { state.withLock { $0.lastTranscript } }
        }

        var isStartSuspended: Bool { state.withLock { $0.startSuspended } }
        var startListeningCount: Int { state.withLock { $0.startListeningCount } }
        var stopListeningCount: Int { state.withLock { $0.stopListeningCount } }
        var appendedChunkCount: Int { state.withLock { $0.appendedChunkCount } }

        func prepare() async {}

        func startListening(stopPhrases: [String]) async {
            let shouldSuspend = state.withLock { s -> Bool in
                s.startListeningCount += 1
                if s.suspendNextStart {
                    s.suspendNextStart = false
                    return true
                }
                s.status = .listening
                return false
            }
            guard shouldSuspend else { return }
            await withCheckedContinuation { continuation in
                state.withLock { s in
                    s.startSuspended = true
                    s.startContinuation = continuation
                }
            }
            state.withLock { s in
                s.startSuspended = false
                s.status = .listening
            }
        }

        func releaseStart() {
            let continuation = state.withLock { s -> CheckedContinuation<Void, Never>? in
                let c = s.startContinuation
                s.startContinuation = nil
                return c
            }
            continuation?.resume()
        }

        func append(_ chunk: AudioChunk) async {
            state.withLock { s in
                s.appendedChunkCount += 1
            }
        }

        func stopListening() async {
            state.withLock { s in
                s.stopListeningCount += 1
                s.status = .idle
            }
        }

        deinit {
            let conts = state.withLock { s -> (CheckedContinuation<Void, Never>?, AsyncStream<StopPhraseMatch>.Continuation?) in
                let sc = s.startContinuation
                let mc = s.continuation
                s.startContinuation = nil
                s.continuation = nil
                return (sc, mc)
            }
            conts.0?.resume()
            conts.1?.finish()
        }
    }

    @Test("回归 #2：1b 识别器中途因瞬态错误/isFinal 退回 .idle 后自动重启监听并命中停口令")
    func bargeIn1bRecoversAfterTransientDropToIdle() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:gentle>这是一段很长很长用于验证端侧停口令自愈的长回复内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        await engine.setUserLookingAtScreenForTesting(false)
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: 1.1)
        let gazeExpired = await spinUntilAsync {
            await engine.currentDiagnostics().isUserEffectivelyLooking == false
        }
        #expect(gazeExpired)

        // 首帧启动 1b
        let baseStartCount = stopRecognizer.startListeningCount
        let before1 = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 9600))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before1 + 1 }
        #expect(stopRecognizer.startListeningCount == baseStartCount + 1)

        // 模拟底层瞬态错误（如 1110）/ isFinal 退回 .idle
        stopRecognizer.simulateTransientDropToIdle()

        // 后续音频块应先观测到 .idle 并自动重启监听（startListeningCount == baseStartCount + 2）
        let before2 = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 9601))
        audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 9602))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before2 + 2 }
        #expect(stopRecognizer.startListeningCount == baseStartCount + 2)
        #expect(await stopRecognizer.status == .listening)

        // 重启后命中停口令正常静默停播
        stopRecognizer.emitTranscript("停一下", isFinal: false)
        let stopped = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        }
        #expect(stopped)
        #expect(recorder.count(of: .userSpeechStarted) == 1)
        await engine.stop()
    }

    @Test("回归 #3：startListening 挂起期间触发 setMuted(true) 或 stop()，底层识别器回到 .idle 且零泄漏 append")
    func bargeIn1bSuspendedStartListeningCancelledByMuteAndStopWithoutLeak() async throws {
        // 1) 挂起期间 setMuted(true)
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = SuspendingStopPhraseRecognizer()
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            session.emit(.textDelta("<emo:gentle>这是一段很长很长用于测试挂起静音竞态的回答。"))
            session.emit(.responseDone)
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            await engine.setUserLookingAtScreenForTesting(false)
            for _ in 0..<50 { await Task.yield() }
            clock.advance(by: 1.1)
            let gazeExpired = await spinUntilAsync {
                await engine.currentDiagnostics().isUserEffectivelyLooking == false
            }
            #expect(gazeExpired)

            let appendedBeforeSuspend = stopRecognizer.appendedChunkCount
            stopRecognizer.setSuspendNextStart(true)
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 9700))
            let suspended = await spinUntil { stopRecognizer.isStartSuspended }
            #expect(suspended)

            // 在 startListening 挂起期间触发静音
            let stopsBeforeMute = stopRecognizer.stopListeningCount
            engine.setMuted(true)
            let muted = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }
            #expect(muted)

            // 释放挂起的 startListening，确认自动立即 stopListening 回到 .idle 且零增量 append
            stopRecognizer.releaseStart()
            let settledIdle = await spinUntilAsync {
                await stopRecognizer.status == .idle && stopRecognizer.stopListeningCount >= stopsBeforeMute + 2
            }
            #expect(settledIdle)
            #expect(stopRecognizer.appendedChunkCount == appendedBeforeSuspend)
            await engine.stop()
        }

        // 2) 挂起期间 stop()
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = SuspendingStopPhraseRecognizer()
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            session.emit(.textDelta("<emo:gentle>这是一段很长很长用于测试挂起停机竞态的回答。"))
            session.emit(.responseDone)
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            await engine.setUserLookingAtScreenForTesting(false)
            for _ in 0..<50 { await Task.yield() }
            clock.advance(by: 1.1)
            let gazeExpired = await spinUntilAsync {
                await engine.currentDiagnostics().isUserEffectivelyLooking == false
            }
            #expect(gazeExpired)

            let appendedBeforeSuspend2 = stopRecognizer.appendedChunkCount
            let stopsBeforeStop = stopRecognizer.stopListeningCount
            stopRecognizer.setSuspendNextStart(true)
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 9800))
            let suspended = await spinUntil { stopRecognizer.isStartSuspended }
            #expect(suspended)

            let stopTask = Task { await engine.stop() }
            let stoppedOnce = await spinUntil { stopRecognizer.stopListeningCount >= stopsBeforeStop + 1 }
            #expect(stoppedOnce)

            stopRecognizer.releaseStart()
            await stopTask.value

            let settledIdle = await spinUntilAsync {
                await stopRecognizer.status == .idle
            }
            #expect(settledIdle)
            #expect(stopRecognizer.appendedChunkCount == appendedBeforeSuspend2)
        }
    }

    @Test("修复 1a：注视 1a 打断后整句为纯停播词（停一下，别说了。）→ 立即停播嘟嘴、拦截 finishUserTurn、clearInputBuffer 且不静音不触发云端回复")
    func bargeIn1aPureStopPhraseInterceptsFinishUserTurnAndClearsBuffer() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let recorded = RecordedEvents()
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer, recorded: recorded
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        // 第一轮正常对话并进入长回复播报
        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.finishUserTurnCount == 1)
        let initialUserSpeechEndedCount = recorder.count(of: .userSpeechEnded)
        #expect(initialUserSpeechEndedCount == 1)

        session.emit(.textDelta("<emo:gentle>这是一段足够长用于测试注视打断纯停口令拦截的助手回复内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 注视期间连续人声 >= 250 ms 触发 1a 极速停播与嘟嘴
        let startsBefore1a = stopRecognizer.startListeningCount
        for idx in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(10_000 + idx)))
        }
        let bargedIn = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                && stopRecognizer.startListeningCount == startsBefore1a + 1
        }
        #expect(bargedIn)
        let clearCountAfter1a = session.clearCount

        // 1a 后的 Listening 期间用户说“停一下，别说了。”（即使 recognizer.matches 发射，也不能触发 1b 二次打断）
        let beforeForward = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 10_100))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeForward + 1 }
        stopRecognizer.emitTranscript("停一下，别说了。", isFinal: false)
        for _ in 0..<20 { await Task.yield() }
        // 尚未关闭 voiceGate 时不触发 .stopPhrase
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 0)

        // 喂入静音使 voiceGate 关闭（800 ms = 40 × 20 ms + 余量）
        let beforeSilence = await engine.processedInputChunkCount()
        for _ in 0..<45 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let intercepted = await spinUntilAsync {
            await engine.processedInputChunkCount() >= beforeSilence + 45
                && recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        }
        #expect(intercepted)

        // 关键断言：未调用新一轮 finishUserTurn，已调用 clearInputBuffer，未发新一轮 userSpeechEnded，不静音，不触发云端回复，且 playbackTask 已彻底清理零泄漏
        #expect(session.finishUserTurnCount == 1)
        #expect(session.clearCount == clearCountAfter1a + 1)
        #expect(recorder.count(of: .userSpeechEnded) == initialUserSpeechEndedCount)
        #expect(await stopRecognizer.status == .idle)
        #expect(await engine.activePlaybackTaskCount() == 0)
        let diag = await engine.currentDiagnostics()
        #expect(diag.gateState != .muted)
        #expect(diag.lastMatchedStopPhrase == "停一下" || diag.lastMatchedStopPhrase == "别说了")

        #expect(recorded.turns.map(\.wasInterrupted) == [true])

        // 拦截后继续新一轮正常对话与停机均无挂起残留
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let resumedSubmitted = await spinUntil {
            session.finishUserTurnCount == 2 && recorder.count(of: .userSpeechEnded) == 2
        }
        #expect(resumedSubmitted)
        session.emit(.textDelta("<emo:happy>好哒，我回来啦！"))
        session.emit(.responseDone)
        let resumedReply = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 2
        }
        #expect(resumedReply)
        await engine.stop()
        #expect(await engine.activePlaybackTaskCount() == 0)
        #expect(recorded.turns.count == 2)
    }

    @Test("修复 1b：注视 1a 打断后说新话题（换个笑话吧）→ 正常 finishUserTurn 并触发云端回复")
    func bargeIn1aNormalUtteranceSubmitsFinishUserTurnAndGetsCloudReply() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.finishUserTurnCount == 1)

        session.emit(.textDelta("<emo:gentle>这是一段足够长用于测试注视打断正常续聊的助手回复内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 1a 声学打断
        let startsBefore1a = stopRecognizer.startListeningCount
        for idx in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(11_000 + idx)))
        }
        let bargedIn = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                && stopRecognizer.startListeningCount == startsBefore1a + 1
        }
        #expect(bargedIn)

        // 1a 后说新话题“换个笑话吧”
        let beforeForward = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 11_100))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeForward + 1 }
        stopRecognizer.emitTranscript("换个笑话吧", isFinal: true)

        // 喂入静音关闭 voiceGate
        let beforeSilence = await engine.processedInputChunkCount()
        for _ in 0..<45 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let submitted = await spinUntilAsync {
            await engine.processedInputChunkCount() >= beforeSilence + 45
                && session.finishUserTurnCount == 2
                && recorder.count(of: .userSpeechEnded) == 2
        }
        #expect(submitted)
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 0)
        #expect(await stopRecognizer.status == .idle)

        // 云端正常返回新回复并播放
        session.emit(.textDelta("<emo:playful>好呀，给你换个冷笑话！"))
        session.emit(.responseDone)
        let replied = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 2
        }
        #expect(replied)
        await engine.stop()
    }

    @Test("修复 2：1b 启动与瞬态重启时只读补喂 bargeInPreRoll 防吞首字")
    func bargeIn1bBackfeedsPreRollOnStartAndRestart() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:gentle>这是一段很长很长用于验证 1b 启动补喂 preRoll 的回复内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 先在注视期内注入 3 块弱人声积累到 bargeInPreRoll（低于 playback 阈值，不触发 1a）
        let startsBeforePreRoll = stopRecognizer.startListeningCount
        let appendedBeforePreRoll = stopRecognizer.appendedChunkCount
        let beforePreRoll = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_001))
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_002))
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_003))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforePreRoll + 3 }
        #expect(stopRecognizer.startListeningCount == startsBeforePreRoll)
        #expect(stopRecognizer.appendedChunkCount == appendedBeforePreRoll)

        // 移开视线超 1.0 s 宽限，下一帧（12_004）启动 1b 并把先前 preRoll + 当前帧按 FIFO 全部补喂
        await engine.setUserLookingAtScreenForTesting(false)
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: 1.1)
        let gazeExpired = await spinUntilAsync {
            await engine.currentDiagnostics().isUserEffectivelyLooking == false
        }
        #expect(gazeExpired)

        let beforeStart1b = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_004))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeStart1b + 1 }
        #expect(stopRecognizer.startListeningCount == startsBeforePreRoll + 1)
        #expect(Array(stopRecognizer.appendedHostTimes.suffix(4)) == [12_001, 12_002, 12_003, 12_004])

        // 模拟瞬态退回 .idle 后再发一帧（12_005），重启时再次只读补喂 preRoll（防冷启动吞首字）
        stopRecognizer.simulateTransientDropToIdle()
        let beforeRestart = await engine.processedInputChunkCount()
        let appendedBeforeRestart = stopRecognizer.appendedChunkCount
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_005))
        audioIO.emitInput(makeSineChunk(dbfs: -40, hostTime: 12_006))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeRestart + 2 }
        #expect(stopRecognizer.startListeningCount == startsBeforePreRoll + 2)
        // 第二次启动（于 12_006）应补喂包含 12_005 与 12_006 的预缓冲快照
        #expect(stopRecognizer.appendedHostTimes.suffix(2) == [12_005, 12_006])
        #expect(stopRecognizer.appendedChunkCount - appendedBeforeRestart > 2)

        await engine.stop()
    }

    @Test("回归（阻断 #2a）：上一轮 1b 命中“安静”后，下一轮 1a 识别器不可用/降级时用户正常提问不被过期转写误杀")
    func bargeIn1aDegradedWindowDoesNotReadStaleStopPhraseTranscript() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        // 第 1 轮：未注视触发 1b 命中“安静”，令 recognizer.lastTranscript 残留为“安静”
        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.finishUserTurnCount == 1)
        session.emit(.textDelta("<emo:gentle>这是一段很长很长用于触发第一轮 1b 停口令的回复内容。"))
        session.emit(.responseDone)
        let speaking1 = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking1)

        await engine.setUserLookingAtScreenForTesting(false)
        for _ in 0..<50 { await Task.yield() }
        clock.advance(by: 1.1)
        _ = await spinUntilAsync { await engine.currentDiagnostics().isUserEffectivelyLooking == false }
        let before1b = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -20, hostTime: 13_001))
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before1b + 1 }
        stopRecognizer.emitTranscript("安静", isFinal: false)
        let stopped1b = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        }
        #expect(stopped1b)
        #expect(await stopRecognizer.lastTranscript == "安静")

        // 跳过 0.8 s 尾音抑制窗口，模拟识别器进入 .unavailable（保留旧 lastTranscript == "安静"）
        clock.advance(by: 1.0)
        stopRecognizer.simulateUnavailable(reason: "模拟退避不可用")

        // 第 2 轮：注视期间正常对话进入长回复，随后触发 1a 声学打断（此时 postBargeIn1a 启动降级失败）
        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        let turn2Submitted = await spinUntil {
            session.finishUserTurnCount == 2 && recorder.count(of: .userSpeechEnded) == 2
        }
        #expect(turn2Submitted)
        session.emit(.textDelta("<emo:gentle>这是一段足够长用于测试第二轮 1a 识别器降级后正常提问不误杀的回复。"))
        session.emit(.responseDone)
        let speaking2 = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 2 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking2)

        for idx in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(13_100 + idx)))
        }
        let bargedIn = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
        }
        #expect(bargedIn)

        // 用户继续说正常提问并闭麦：不得被上一轮残留的 "安静" 误杀，finishUserTurnCount 必须推进至 3
        let beforeClose = await engine.processedInputChunkCount()
        audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 13_200))
        for _ in 0..<45 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let submitted = await spinUntilAsync {
            await engine.processedInputChunkCount() >= beforeClose + 46
                && session.finishUserTurnCount == 3
        }
        #expect(submitted)
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1)
        await engine.stop()
    }

    @Test("回归（阻断 #2b）：1a 监听期间识别器中途退回 .idle 后用户继续说话，不基于残缺前半句“安静”误杀整句提问")
    func bargeIn1aMidUtteranceDropToIdleWithContinuedSpeechDoesNotFalselyIntercept() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }

        await engine.setUserLookingAtScreenForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session.finishUserTurnCount == 1)
        session.emit(.textDelta("<emo:gentle>这是一段足够长用于测试 1a 中途退回 idle 后继续说话不误杀的回复内容。"))
        session.emit(.responseDone)
        let speaking = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        }
        #expect(speaking)

        // 1a 触发，postBargeIn1a 成功启动
        let startsBefore1a = stopRecognizer.startListeningCount
        for idx in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(14_000 + idx)))
        }
        let bargedIn = await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                && stopRecognizer.startListeningCount == startsBefore1a + 1
        }
        #expect(bargedIn)

        // 前半句产出 "安静" 后底层识别器中途退回 .idle（模拟短顿挫触发 isFinal）
        stopRecognizer.emitTranscript("安静", isFinal: true)
        stopRecognizer.simulateTransientDropToIdle()

        // 用户在 800 ms 内继续说出后续人声（“……我问你个事”），随后静音闭麦
        let beforeContinued = await engine.processedInputChunkCount()
        for idx in 0..<5 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(14_100 + idx)))
        }
        for _ in 0..<45 {
            audioIO.emitInput(makeSilenceChunk())
        }
        let submitted = await spinUntilAsync {
            await engine.processedInputChunkCount() >= beforeContinued + 50
                && session.finishUserTurnCount == 2
                && recorder.count(of: .userSpeechEnded) == 2
        }
        #expect(submitted)
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 0)
        await engine.stop()
    }

    // MARK: - 003 Phase 7 / US5（T048 + 4A + 2A/3A）集成测试

    @Test("T048 PV-2：setGazeDecision(.paused) 与 setMuted(true) 立即断会话零上传，恢复即 0 ms 重建新会话")
    func us5PausedAndMutedDisconnectSessionZeroUploadAndImmediateReconnect() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession()
        let session3 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2, session3])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            reconnectDelays: [.seconds(10), .seconds(20)] // 故意拉长退避，证明主动恢复走 0 ms immediateFirstAttempt
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        #expect(factory.createdSessions.count == 1)
        #expect(session1.connectCount == 1)

        // 1) .paused 立即断开 session1，强人声 0 上传且不建新会话
        engine.setGazeDecision(.paused)
        let pausedDone = await spinUntilAsync {
            let d = await engine.currentDiagnostics()
            return d.gateState == .paused && d.connectionState == .lost && session1.closeCount == 1
        }
        #expect(pausedDone)

        let beforePausedInput = await engine.processedInputChunkCount()
        for idx in 0..<20 {
            audioIO.emitInput(makeSineChunk(dbfs: -12, hostTime: UInt64(20_000 + idx)))
        }
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforePausedInput + 20 }
        #expect(session1.sendAttemptCount == 0)
        #expect(factory.createdSessions.count == 1)

        // 恢复 .normal：0 ms 首试立刻建连 session2（无需推进 10 s 时钟）
        engine.setGazeDecision(.normal)
        let resumedFromPause = await spinUntilAsync {
            let d = await engine.currentDiagnostics()
            return d.connectionState == .connected && session2.connectCount == 1
        }
        #expect(resumedFromPause)
        #expect(factory.createdSessions.count == 2)

        // 2) setMuted(true) 立即断开 session2，强人声 0 上传且不建新会话
        engine.setMuted(true)
        let mutedDone = await spinUntilAsync {
            let d = await engine.currentDiagnostics()
            return d.gateState == .muted && d.connectionState == .lost && session2.closeCount == 1
        }
        #expect(mutedDone)

        let beforeMutedInput = await engine.processedInputChunkCount()
        for idx in 0..<20 {
            audioIO.emitInput(makeSineChunk(dbfs: -12, hostTime: UInt64(20_100 + idx)))
        }
        _ = await spinUntilAsync { await engine.processedInputChunkCount() >= beforeMutedInput + 20 }
        #expect(session2.sendAttemptCount == 0)
        #expect(factory.createdSessions.count == 2)

        // 取消静音：0 ms 首试立刻建连 session3 并能正常完成下一轮对话
        engine.setMuted(false)
        let resumedFromMute = await spinUntilAsync {
            let d = await engine.currentDiagnostics()
            return d.connectionState == .connected && session3.connectCount == 1
        }
        #expect(resumedFromMute)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(session3.finishUserTurnCount == 1)
        await engine.stop()
    }

    @Test("4A：注视空闲与播放期说静音词进 .muted 且 0 commit；混合句正常提交；1b 未注视说安静仅停播不静音（1A）")
    func us5VoiceMuteCommandInterceptAndSplitWithStopPhrase() async throws {
        // 1) 注视空闲 Listening 说 "小瓜，静音吧" → 拦截进 .muted、0 commit、clearInputBuffer、断开会话
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)

            // 开口进入 Listening（≥ 120 ms 人声）
            for idx in 0..<10 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(21_000 + idx)))
            }
            let listening = await spinUntilAsync {
                await stopRecognizer.status == .listening && recorder.count(of: .userSpeechStarted) == 1
            }
            #expect(listening)
            stopRecognizer.emitTranscript("小瓜，静音吧", isFinal: true)

            // 喂静音闭麦
            let beforeSilence = await engine.processedInputChunkCount()
            for _ in 0..<45 {
                audioIO.emitInput(makeSilenceChunk())
            }
            let muted = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return await engine.processedInputChunkCount() >= beforeSilence + 45
                    && d.gateState == .muted
                    && session.closeCount == 1
            }
            #expect(muted)
            #expect(session.finishUserTurnCount == 0)
            #expect(session.clearCount >= 1)
            let diag = await engine.currentDiagnostics()
            #expect(diag.lastMatchedMutePhrase == "静音")
            await engine.stop()
        }

        // 2) 注视播放期 1a 打断后说 "安静，安静。" → 进 .muted 且不增 finishUserTurn
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)
            #expect(session.finishUserTurnCount == 1)

            session.emit(.textDelta("<emo:gentle>这是一段很长很长用于测试注视播放期说安静进静音的助手回复内容。"))
            session.emit(.responseDone)
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            let startsBefore1a = stopRecognizer.startListeningCount
            for idx in 0..<15 {
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(22_000 + idx)))
            }
            let bargedIn = await spinUntil {
                recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                    && stopRecognizer.startListeningCount == startsBefore1a + 1
            }
            #expect(bargedIn)

            stopRecognizer.emitTranscript("安静，安静。", isFinal: true)
            for _ in 0..<45 {
                audioIO.emitInput(makeSilenceChunk())
            }
            let muted = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.gateState == .muted && session.closeCount == 1
            }
            #expect(muted)
            #expect(session.finishUserTurnCount == 1)
            await engine.stop()
        }

        // 3) 注视空闲说混合句 "安静一下，我问你个事" → 正常 finishUserTurn 不静音
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)

            for idx in 0..<10 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(23_000 + idx)))
            }
            let listening = await spinUntilAsync { await stopRecognizer.status == .listening }
            #expect(listening)
            stopRecognizer.emitTranscript("安静一下，我问你个事", isFinal: true)

            for _ in 0..<45 {
                audioIO.emitInput(makeSilenceChunk())
            }
            let submitted = await spinUntil { session.finishUserTurnCount == 1 }
            #expect(submitted)
            #expect(await engine.currentDiagnostics().gateState != .muted)
            await engine.stop()
        }

        // 4) 1A 推荐态：未注视播放期 1b 命中 "安静" → 仅停播不进持续静音
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            await driveUserSpeech(audioIO: audioIO, recorder: recorder)

            session.emit(.textDelta("<emo:gentle>这是一段很长很长用于测试未注视 1b 说安静仅停播不静音的助手回复。"))
            session.emit(.responseDone)
            let speaking = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
            }
            #expect(speaking)

            await engine.setUserLookingAtScreenForTesting(false)
            for _ in 0..<30 { await Task.yield() }
            clock.advance(by: 1.2)
            _ = await spinUntilAsync { await engine.currentDiagnostics().isUserEffectivelyLooking == false }

            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 24_001))
            let listening1b = await spinUntilAsync { await stopRecognizer.status == .listening }
            #expect(listening1b)
            #expect(await spinUntilAsync {
                await engine.currentDiagnostics().onDeviceListeningMode == .playbackStopPhrase
            })
            stopRecognizer.emitTranscript("安静", isFinal: false)

            let stopped = await spinUntil { recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1 }
            #expect(stopped)
            let diag = await engine.currentDiagnostics()
            #expect(diag.gateState != .muted)
            #expect(session.closeCount == 0)
            await engine.stop()
        }
    }

    @Test("2A+3A：静音未注视不监听；静音+注视说小瓜连说（快连/慢连）严守 PV-1 且 FIFO 零丢话补发；单说小瓜照常发云端")
    func us5MutedWakeWordFastSlowConnectAndStandaloneWakeWord() async throws {
        // 1) 静音+未注视：不启动端侧唤醒、0 append、不建连
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session1])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(false)
            clock.advance(by: 1.2)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            let before = await engine.processedInputChunkCount()
            for idx in 0..<15 {
                audioIO.emitInput(makeSineChunk(dbfs: -14, hostTime: UInt64(25_000 + idx)))
            }
            _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before + 15 }
            #expect(await stopRecognizer.status == .idle)
            #expect(stopRecognizer.appendedChunkCount == 0)
            #expect(factory.createdSessions.count == 1)
            await engine.stop()
        }

        // 2) 2A 慢连：静音+注视命中“小瓜”，建连挂起期间说完“给我讲个笑话”并闭麦，释放建连后按 FIFO 补发并精确 commit 1 次
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.gateState == .muted && session1.closeCount == 1
            }

            // 静音+注视期间喂前导音频（“小瓜”）
            let beforeWake = await engine.processedInputChunkCount()
            for idx in 0..<5 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(26_001 + idx)))
            }
            _ = await spinUntilAsync {
                let processed = await engine.processedInputChunkCount()
                let status = await stopRecognizer.status
                return processed >= beforeWake + 5 && status == .listening
            }
            #expect(stopRecognizer.activeContextualStrings == ["小瓜"])

            // 命中“小瓜”：立刻解除静音、发 .userSpeechStarted、开始并发建连 session2
            stopRecognizer.emitTranscript("小瓜", isFinal: false)
            let connecting = await spinUntil {
                recorder.count(of: .userSpeechStarted) == 1 && session2.isConnectSuspended
            }
            #expect(connecting)
            #expect(session2.sendAttemptCount == 0) // PV-1：建连前 0 send

            // 建连挂起期间用户继续连说（26_010...26_014），随后静音闭麦
            let beforeCont = await engine.processedInputChunkCount()
            for idx in 0..<5 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(26_010 + idx)))
            }
            for _ in 0..<45 {
                audioIO.emitInput(AudioChunk(samples: [Int16](repeating: 0, count: 320), sampleRate: 16_000, hostTime: 26_099))
            }
            let endedLocally = await spinUntilAsync {
                await engine.processedInputChunkCount() >= beforeCont + 50
                    && recorder.count(of: .userSpeechEnded) == 1
            }
            #expect(endedLocally)
            #expect(session2.sendAttemptCount == 0) // 仍未连上，PV-1 严格 0 send

            // 释放 session2 建连并在补发期间注入云端 .speechStarted（阻断 #1 回归）：
            // 验证不会误杀当前唤醒轮、不会 clearInputBuffer、不会重复发 .userSpeechStarted，且严格 FIFO 补发并精确 commit 1 次
            session2.releaseConnect()
            let startedSending = await spinUntil { session2.sentChunkCount >= 1 }
            #expect(startedSending)
            session2.emit(.speechStarted)

            let replayed = await spinUntil { session2.finishUserTurnCount == 1 }
            #expect(replayed)
            #expect(session2.clearCount == 0)
            #expect(recorder.count(of: .userSpeechStarted) == 1)
            let diagAfterReplay = await engine.currentDiagnostics()
            #expect(!diagAfterReplay.gateState.isUploading)
            #expect(diagAfterReplay.isWakeTurnReplaying == false)
            let hostTimes = session2.sentHostTimes
            #expect(hostTimes.contains(26_001))
            #expect(hostTimes.contains(26_005))
            #expect(hostTimes.contains(26_010))
            #expect(hostTimes.contains(26_014))
            // 校验严格非递减 FIFO
            for i in 1..<hostTimes.count {
                #expect(hostTimes[i] >= hostTimes[i - 1])
            }
            await engine.stop()
        }

        // 3) 2A 快连：建连在说完前完成，补发前缀后无缝继续流式发送后续音频并精确 commit 1 次
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(27_001 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: false)
            _ = await spinUntil { session2.isConnectSuspended }

            // 先说一半就建连成功
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 27_010))
            session2.releaseConnect()
            let connectedAndOpen = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.connectionState == .connected && d.gateState.isUploading && !d.isWakeTurnReplaying
            }
            #expect(connectedAndOpen)
            #expect(session2.finishUserTurnCount == 0)

            // 建连后再继续说后半句，最后静音闭麦
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 27_020))
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: 27_021))
            for _ in 0..<45 {
                audioIO.emitInput(AudioChunk(samples: [Int16](repeating: 0, count: 320), sampleRate: 16_000, hostTime: 27_099))
            }
            let finished = await spinUntil {
                session2.finishUserTurnCount == 1 && recorder.count(of: .userSpeechEnded) == 1
            }
            #expect(finished)
            let hostTimes = session2.sentHostTimes
            #expect(hostTimes.contains(27_001))
            #expect(hostTimes.contains(27_010))
            #expect(hostTimes.contains(27_020))
            #expect(hostTimes.contains(27_021))
            for i in 1..<hostTimes.count {
                #expect(hostTimes[i] >= hostTimes[i - 1])
            }
            await engine.stop()
        }

        // 4) 3A 单说“小瓜”：静音+注视只说“小瓜”后静音闭麦 → 解静音、补发“小瓜”并 commit 收到云端回复
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = startEventRecorder(engine: engine, recorder: recorder)
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<5 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(28_001 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: true)

            _ = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.connectionState == .connected && !d.isWakeTurnReplaying
            }
            for _ in 0..<45 {
                audioIO.emitInput(makeSilenceChunk())
            }
            let committed = await spinUntil { session2.finishUserTurnCount == 1 }
            #expect(committed)
            session2.emit(.textDelta("<emo:happy>我在呢，怎么啦？"))
            session2.emit(.responseDone)
            let replied = await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 }
            #expect(replied)
            await engine.stop()
        }
    }

    @Test("异常反例（2A）：唤醒建连挂起期间触发重静音 / paused / 全部建连失败 → 0 上传清理且无残留")
    func us5WakeWordReconnectCancelledByMutePauseOrFailureCleansUpSafely() async throws {
        // 1) 建连挂起期间重新 setMuted(true)
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(29_001 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: false)
            _ = await spinUntil { session2.isConnectSuspended }

            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }
            session2.releaseConnect()
            for _ in 0..<30 { await Task.yield() }

            #expect(session2.sendAttemptCount == 0)
            #expect(session2.finishUserTurnCount == 0)
            #expect(await engine.activePlaybackTaskCount() == 0)
            let d = await engine.currentDiagnostics()
            #expect(d.isWakeTurnReplaying == false)
            #expect(d.gateState == .muted)
            await engine.stop()
        }

        // 2) 建连挂起期间触发 setGazeDecision(.paused)（阻断 #4）
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(29_051 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: false)
            _ = await spinUntil { session2.isConnectSuspended }

            engine.setGazeDecision(.paused)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .paused }
            session2.releaseConnect()
            for _ in 0..<30 { await Task.yield() }

            #expect(session2.sendAttemptCount == 0)
            #expect(session2.finishUserTurnCount == 0)
            #expect(await engine.activePlaybackTaskCount() == 0)
            let d = await engine.currentDiagnostics()
            #expect(d.isWakeTurnReplaying == false)
            #expect(d.gateState == .paused)
            await engine.stop()
        }

        // 3) 建连全部失败（authFailed 非可重试错误）
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let failingSession = ControlledRealtimeSession(connectError: RealtimeError.authFailed)
            let factory = SessionFactoryBox(sessions: [session1, failingSession])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(29_101 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: false)

            let settledLost = await spinUntilAsync {
                let d = await engine.currentDiagnostics()
                return d.connectionState == .lost && d.isWakeTurnReplaying == false && d.gateState != .muted
            }
            #expect(settledLost)
            #expect(failingSession.sendAttemptCount == 0)
            #expect(failingSession.finishUserTurnCount == 0)
            #expect(await engine.activePlaybackTaskCount() == 0)
            await engine.stop()
        }
    }

    @Test("复审回归（#2a/#2d/#3）：setMuted(false) 停唤醒窗口清缓冲；routeChanged 清 pendingWakeTurn；updateBargeInParams 不覆盖静音唤醒词")
    func us5ReviewRegressionsUnmuteStopsWakeRouteChangedClearsPendingAndUpdateParamsPreservesWake() async throws {
        // 1) 阻断 #2a + #3：静音+注视期 updateBargeInParams 不覆盖唤醒词，且 setMuted(false) 立刻停掉 .mutedWake
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(30_001 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            let originalWakePhrases = stopRecognizer.activeStopPhrases
            let originalWakeContextual = stopRecognizer.activeContextualStrings

            // 阻断 #3：静音唤醒期修改 stopPhrases 不得覆盖 activeStopPhrases / activeContextualStrings
            var modified = BargeInParams()
            modified.stopPhrases = ["停下"]
            await engine.updateBargeInParams(modified)
            #expect(stopRecognizer.activeStopPhrases == originalWakePhrases)
            #expect(stopRecognizer.activeContextualStrings == originalWakeContextual)

            // 阻断 #2a：调试开关 setMuted(false) 即使重连尚未完成也必须立刻停止 .mutedWake 窗口
            engine.setMuted(false)
            let stoppedWake = await spinUntilAsync {
                let status = await stopRecognizer.status
                let d = await engine.currentDiagnostics()
                return status == .idle && d.onDeviceListeningMode == .inactive && d.gateState != .muted
            }
            #expect(stoppedWake)
            session2.releaseConnect()
            await engine.stop()
        }

        // 2) 阻断 #2d：唤醒建连挂起期间触发 .routeChanged 清理 pendingWakeTurn，释连后 0 上传无卡死
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
            let session1 = ControlledRealtimeSession()
            let session2 = ControlledRealtimeSession(suspendsConnect: true)
            let factory = SessionFactoryBox(sessions: [session1, session2])
            let tts = FakeTTSProvider(millisecondsPerCharacter: 50, chunkDurationMilliseconds: 20, clock: clock)
            let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer
            )
            try await startStandardEngine(engine: engine)
            _ = await spinUntil { stopRecognizer.prepareCount == 1 }
            await engine.setUserLookingAtScreenForTesting(true)
            engine.setMuted(true)
            _ = await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted }

            for idx in 0..<4 {
                audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(30_101 + idx)))
            }
            _ = await spinUntilAsync { await stopRecognizer.status == .listening }
            stopRecognizer.emitTranscript("小瓜", isFinal: false)
            _ = await spinUntil { session2.isConnectSuspended }

            audioIO.emitSessionEvent(.routeChanged(reason: "headphones"))
            let cleared = await spinUntilAsync {
                await engine.currentDiagnostics().isWakeTurnReplaying == false
            }
            #expect(cleared)

            session2.releaseConnect()
            let connected = await spinUntilAsync {
                await engine.currentDiagnostics().connectionState == .connected
            }
            #expect(connected)
            for _ in 0..<20 { await Task.yield() }
            #expect(session2.sendAttemptCount == 0)
            #expect(session2.finishUserTurnCount == 0)
            await engine.stop()
        }
    }

    // MARK: - 003 Phase 8（US6：口型、表情、动作联动 T053 / T054）

    private final class ScriptedTTSProvider: TTSProvider, @unchecked Sendable {
        struct Step: Sendable {
            let delay: TimeInterval
            let chunk: AudioChunk
        }

        private struct State {
            var scripts: [[Step]]
            var requestedTexts: [String] = []
        }

        private let clock: any MMCore.Clock
        private let state: OSAllocatedUnfairLock<State>
        let outputFormat: AudioFormatDescription = .pcm24kMono

        init(scripts: [[Step]], clock: any MMCore.Clock) {
            self.clock = clock
            self.state = OSAllocatedUnfairLock(initialState: State(scripts: scripts))
        }

        var requestedTexts: [String] {
            state.withLock { $0.requestedTexts }
        }

        func synthesize(_ text: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
            let steps: [Step] = state.withLock { s in
                s.requestedTexts.append(text)
                return s.scripts.isEmpty ? [] : s.scripts.removeFirst()
            }
            let clock = self.clock
            return AsyncThrowingStream { continuation in
                let task = Task {
                    for step in steps {
                        if Task.isCancelled { break }
                        if step.delay > 0 {
                            do {
                                try await clock.sleep(for: .seconds(step.delay))
                            } catch {
                                break
                            }
                        }
                        if Task.isCancelled { break }
                        continuation.yield(step.chunk)
                    }
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    task.cancel()
                }
            }
        }

        func cancelAll() async {}
    }

    private func makeAudioChunk24k(duration: TimeInterval, marks: [AudioTimeMark] = []) -> AudioChunk {
        let count = Int((24_000.0 * duration).rounded())
        let samples = [Int16](repeating: 4000, count: max(1, count))
        return AudioChunk(samples: samples, sampleRate: 24_000, marks: marks)
    }

    @Test("T053 预取句按时间戳精确定时、同句双动作有序分时、无时间戳按比例回退与多句 E-3 情绪切换")
    func us6PrefetchedMarksAndRatioActionTimingAndMultiSentenceEmotion() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(1.2), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])

        // 句 0（流式，无动作）播放 1.2 s；期间句 1（预取，含字级 marks 与双动作）与句 2（预取，无 marks 比例回退）完成预取
        let sentence0Chunk = makeAudioChunk24k(duration: 1.2)
        // 句 1 文本: "我给你转个圈再挥手！" (10 字), marks: charOffset 3 -> 0.40s, charOffset 7 -> 0.90s, 总长 1.2s
        let sentence1Chunk = makeAudioChunk24k(
            duration: 1.2,
            marks: [
                AudioTimeMark(text: "我给你", offsetSeconds: 0.05, charOffset: 0),
                AudioTimeMark(text: "转个圈", offsetSeconds: 0.40, charOffset: 3),
                AudioTimeMark(text: "再", offsetSeconds: 0.75, charOffset: 6),
                AudioTimeMark(text: "挥手", offsetSeconds: 0.90, charOffset: 7),
            ]
        )
        // 句 2 文本: "好的开心。" (5 字), 无 marks, charOffset 2 -> 2/5 * 1.2 = 0.48s
        let sentence2Chunk = makeAudioChunk24k(duration: 1.2)

        let tts = ScriptedTTSProvider(
            scripts: [
                [.init(delay: 0, chunk: sentence0Chunk)],
                [.init(delay: 0, chunk: sentence1Chunk)],
                [.init(delay: 0, chunk: sentence2Chunk)],
            ],
            clock: clock
        )
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = Task {
            for await event in engine.events {
                recorder.append(event)
            }
        }
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<user:calm><emo:happy>先打个招呼。<emo:playful>我给你<act:spin>转个圈再<act:wave>挥手！<emo:gentle>好的<act:nod>开心。"))
        session.emit(.responseDone)

        // 等待句 0 开播且音频入队与 1.2 s 播放 waiter 注册完成
        let s0Base = clock.nowSeconds
        let started0 = await spinUntil {
            recorder.count(of: .assistantEmotion(.happy)) == 1
                && audioIO.enqueuedItems.count == 1
                && clock.hasWaiter(near: s0Base + 1.2)
        }
        #expect(started0)
        #expect(recorder.count(of: .assistantAction(.spin)) == 0)
        #expect(recorder.count(of: .assistantAction(.wave)) == 0)
        #expect(recorder.count(of: .assistantEmotion(.playful)) == 0)

        // 推进 1.2 s 结束句 0，进入句 1（预取句，应立刻切 .playful），等齐入队 + 播放 waiter + .spin(0.40s) 动作 waiter
        clock.advance(by: 1.2)
        let s1Base = clock.nowSeconds
        let started1 = await spinUntil {
            recorder.count(of: .assistantEmotion(.playful)) == 1
                && audioIO.enqueuedItems.count == 2
                && clock.hasWaiter(near: s1Base + 0.40)
                && clock.hasWaiter(near: s1Base + 1.2)
        }
        #expect(started1)
        let s1Start = try #require(recorder.timestamp(ofFirst: .assistantEmotion(.playful)))

        // 推进至 0.39 s（目标 0.40 s 前 10 ms）：.spin 尚未触发
        clock.advance(by: 0.39)
        for _ in 0..<15 { await Task.yield() }
        #expect(recorder.count(of: .assistantAction(.spin)) == 0)

        // 再推进 0.0100001 s 越过 0.40 s（避开 Date.timeIntervalSince1970 2.4e-8 舍入）：.spin 精确触发 1 次，并等 .wave(0.90s) waiter 注册
        clock.advance(by: 0.0100001)
        let spinFired = await spinUntil {
            recorder.count(of: .assistantAction(.spin)) == 1
                && clock.hasWaiter(near: s1Base + 0.90)
        }
        #expect(spinFired)
        let spinTime = try #require(recorder.timestamp(ofFirst: .assistantAction(.spin)))
        #expect(abs((spinTime - s1Start) - 0.40) < 1e-6)
        #expect(recorder.count(of: .assistantAction(.wave)) == 0)

        // 推进至 0.89 s（目标 0.90 s 前 10 ms）：.wave 尚未触发
        clock.advance(by: 0.4899999)
        for _ in 0..<15 { await Task.yield() }
        #expect(recorder.count(of: .assistantAction(.wave)) == 0)

        // 再推进 0.0100001 s 越过 0.90 s：.wave 精确触发 1 次
        clock.advance(by: 0.0100001)
        let waveFired = await spinUntil { recorder.count(of: .assistantAction(.wave)) == 1 }
        #expect(waveFired)
        let waveTime = try #require(recorder.timestamp(ofFirst: .assistantAction(.wave)))
        #expect(abs((waveTime - s1Start) - 0.90) < 1e-6)

        // 推进剩余 0.30 s 结束句 1，进入句 2（无 marks，比例回退: "好的开心。" 5 字, charOffset 2 -> 2/5 * 1.2 = 0.48 s）
        clock.advance(by: 0.30)
        let s2Base = clock.nowSeconds
        let started2 = await spinUntil {
            recorder.count(of: .assistantEmotion(.gentle)) == 1
                && audioIO.enqueuedItems.count == 3
                && clock.hasWaiter(near: s2Base + 0.48)
                && clock.hasWaiter(near: s2Base + 1.2)
        }
        #expect(started2)
        let s2Start = try #require(recorder.timestamp(ofFirst: .assistantEmotion(.gentle)))

        clock.advance(by: 0.47)
        for _ in 0..<15 { await Task.yield() }
        #expect(recorder.count(of: .assistantAction(.nod)) == 0)

        clock.advance(by: 0.0100001)
        let nodFired = await spinUntil { recorder.count(of: .assistantAction(.nod)) == 1 }
        #expect(nodFired)
        let nodTime = try #require(recorder.timestamp(ofFirst: .assistantAction(.nod)))
        #expect(abs((nodTime - s2Start) - 0.48) < 1e-6)

        clock.advance(by: 0.75)
        let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(ended)
        #expect(recorder.count(of: .assistantAction(.spin)) == 1)
        #expect(recorder.count(of: .assistantAction(.wave)) == 1)
        #expect(recorder.count(of: .assistantAction(.nod)) == 1)
        await engine.stop()
    }

    @Test("T053 首句流式 + Doubao 尾块空样本 marks 动态校准且不阻塞首块播放")
    func us6StreamingLateEmptySampleMarksCalibration() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(1.5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])

        // 句 0: "我来转个圈啦！" (7 字), 初估 7 * 0.22 = 1.54 s -> charOffset 2 初估 ~0.44 s
        // 首块 t=0 立刻入队（0.8 s），t=0.20 s 收到第二个音频块（0.7 s），t=0.25 s 收到空样本尾块把 charOffset 2 校准到 0.90 s
        let chunk1 = makeAudioChunk24k(duration: 0.8)
        let chunk2 = makeAudioChunk24k(duration: 0.7)
        let emptyMetaChunk = AudioChunk(
            samples: [],
            sampleRate: 24_000,
            marks: [
                AudioTimeMark(text: "我来", offsetSeconds: 0.05, charOffset: 0),
                AudioTimeMark(text: "转个圈", offsetSeconds: 0.90, charOffset: 2),
                AudioTimeMark(text: "啦", offsetSeconds: 1.30, charOffset: 5),
            ]
        )

        let tts = ScriptedTTSProvider(
            scripts: [[
                .init(delay: 0, chunk: chunk1),
                .init(delay: 0.20, chunk: chunk2),
                .init(delay: 0.05, chunk: emptyMetaChunk),
            ]],
            clock: clock
        )
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = Task {
            for await event in engine.events {
                recorder.append(event)
            }
        }
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("<user:calm><emo:happy>我来<act:spin>转个圈啦！"))
        session.emit(.responseDone)

        // 首块立即开播，等齐首块入队、第 2 块 0.20 s 延时 waiter 与 1.5 s 播放 waiter
        let baseNow = clock.nowSeconds
        let started = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1
                && recorder.count(of: .assistantEmotion(.happy)) == 1
                && audioIO.enqueuedItems.count == 1
                && clock.hasWaiter(near: baseNow + 0.20)
                && clock.hasWaiter(near: baseNow + 1.5)
        }
        #expect(started)
        let startTime = try #require(recorder.timestamp(ofFirst: .assistantSpeechStarted))

        // 推进 0.20 s：第二音频块入队，并等待空样本尾块的 0.05 s 延时 waiter 注册
        clock.advance(by: 0.20)
        let afterChunk2Now = clock.nowSeconds
        let secondEnqueued = await spinUntil {
            audioIO.enqueuedItems.count == 2 && clock.hasWaiter(near: afterChunk2Now + 0.05)
        }
        #expect(secondEnqueued)

        // 推进 0.05 s：空样本元数据块到达并把 .spin 重排到 baseNow + 0.90，且不增加 audioIO.enqueuedItems
        clock.advance(by: 0.05)
        let rescheduled = await spinUntil {
            clock.hasWaiter(near: baseNow + 0.90)
        }
        #expect(rescheduled)
        #expect(audioIO.enqueuedItems.count == 2)

        // 推进越过旧初估 0.44 s（到 0.60 s）：已被校准至 0.90 s，此时仍未触发
        clock.advance(by: 0.35)
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantAction(.spin)) == 0)

        // 推进到 0.89 s：仍未触发
        clock.advance(by: 0.29)
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantAction(.spin)) == 0)

        // 推进到 0.90 s：精确触发 1 次
        clock.advance(by: 0.0100001)
        let spinFired = await spinUntil { recorder.count(of: .assistantAction(.spin)) == 1 }
        #expect(spinFired)
        let spinTime = try #require(recorder.timestamp(ofFirst: .assistantAction(.spin)))
        #expect(abs((spinTime - startTime) - 0.90) < 1e-6)

        // 播完后不重复触发
        clock.advance(by: 1.0)
        let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(ended)
        #expect(recorder.count(of: .assistantAction(.spin)) == 1)
        await engine.stop()
    }

    @Test("T054 outputLevel 40 Hz 透传、静音 0 闭嘴、越界夹紧/NaN 丢弃、收尾补 0 与非播放屏蔽")
    func us6OutputLevel40HzPassthroughClampingAndNonPlayingSuppression() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(1.2), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = ScriptedTTSProvider(
            scripts: [[.init(delay: 0, chunk: makeAudioChunk24k(duration: 1.2))]],
            clock: clock
        )
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = Task {
            for await event in engine.events {
                recorder.append(event)
            }
        }
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)

        // 非播放态（Idle / Listening / Thinking）注入 outputLevel 必须全部屏蔽
        audioIO.emitOutputLevel(0.8)
        session.emit(.speechStarted)
        audioIO.emitOutputLevel(0.7)
        session.emit(.speechEnded)
        audioIO.emitOutputLevel(0.6)
        for _ in 0..<20 { await Task.yield() }
        let levelsBeforeStart = recorder.events.compactMap { event -> Float? in
            if case .assistantAudioLevel(let value) = event { return value }
            return nil
        }
        #expect(levelsBeforeStart.isEmpty)

        // 开播并等齐入队与 1.2 s 播放 waiter
        session.emit(.textDelta("<user:calm><emo:happy>测试口型同步。"))
        session.emit(.responseDone)
        let startBase = clock.nowSeconds
        let started = await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1
                && audioIO.enqueuedItems.count == 1
                && clock.hasWaiter(near: startBase + 1.2)
        }
        #expect(started)

        // 1 s 内按 25 ms 步长逐帧注入 40 帧（含静音 0.0、越界 1.8 / -0.3、NaN / inf），逐有效帧确认消费避免 bufferingNewest(8) 溢出
        var expectedValidCount = 0
        for idx in 0..<40 {
            let level: Float
            let isValid: Bool
            switch idx {
            case 10: (level, isValid) = (0.0, true)
            case 15: (level, isValid) = (1.8, true)
            case 20: (level, isValid) = (-0.3, true)
            case 25: (level, isValid) = (.nan, false)
            case 26: (level, isValid) = (.infinity, false)
            default: (level, isValid) = (0.55, true)
            }
            audioIO.emitOutputLevel(level)
            if isValid {
                expectedValidCount += 1
                let targetCount = expectedValidCount
                let consumed = await spinUntil {
                    recorder.events.filter {
                        if case .assistantAudioLevel = $0 { return true }
                        return false
                    }.count >= targetCount
                }
                #expect(consumed)
            }
            clock.advance(by: 0.025)
        }

        // 自然播完：末帧为 0.55 > 0，故在 assistantSpeechEnded 之前必须自动补 1 次 .assistantAudioLevel(0)
        clock.advance(by: 0.5)
        let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
        #expect(ended)

        // 播完后继续注入非零电平，严禁在 assistantSpeechEnded 之后泄漏
        audioIO.emitOutputLevel(0.9)
        for _ in 0..<20 { await Task.yield() }

        let events = recorder.events
        let startIdx = try #require(events.firstIndex(of: .assistantSpeechStarted))
        let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))

        let levelsInsideSpeech = events[(startIdx + 1)..<endIdx].compactMap { event -> Float? in
            if case .assistantAudioLevel(let value) = event { return value }
            return nil
        }
        #expect(levelsInsideSpeech.count == 39) // 38 有效帧 + 1 收尾补 0
        #expect(levelsInsideSpeech.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(levelsInsideSpeech.contains(1.0)) // 1.8 夹紧为 1.0
        #expect(levelsInsideSpeech.contains(0.0)) // 0.0 与 -0.3 夹紧为 0.0
        #expect(levelsInsideSpeech.last == 0.0)   // 收尾前必见归零

        let levelsAfterEnd = events[(endIdx + 1)...].compactMap { event -> Float? in
            if case .assistantAudioLevel(let value) = event { return value }
            return nil
        }
        #expect(levelsAfterEnd.isEmpty)
        await engine.stop()
    }

    @Test("T053/T054 中途打断与静音：未到点动作永久作废且退场后口型零泄漏")
    func us6InterruptAndMuteCancelPendingActionsAndPreventLevelLeak() async throws {
        // 场景 A：interrupt() 打断
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(2.0), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = ScriptedTTSProvider(
                scripts: [[.init(
                    delay: 0,
                    chunk: makeAudioChunk24k(
                        duration: 2.0,
                        marks: [
                            AudioTimeMark(text: "慢慢", offsetSeconds: 0.05, charOffset: 0),
                            AudioTimeMark(text: "转圈", offsetSeconds: 1.00, charOffset: 2),
                        ]
                    )
                )]],
                clock: clock
            )
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder(clock: clock)
            let eventTask = Task {
                for await event in engine.events { recorder.append(event) }
            }
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.textDelta("<user:calm><emo:happy>慢慢<act:spin>转圈。"))
            session.emit(.responseDone)

            let started = await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 }
            #expect(started)
            audioIO.emitOutputLevel(0.75)
            let gotLevel = await spinUntil {
                recorder.events.contains(.assistantAudioLevel(0.75))
            }
            #expect(gotLevel)

            // 在 t=0.20 s（远早于 1.00 s 动作点）主动打断
            clock.advance(by: 0.20)
            engine.interrupt()
            let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(ended)

            // 推进时钟跨过原动作点 1.00 s 并继续注入非零口型电平
            clock.advance(by: 1.50)
            audioIO.emitOutputLevel(0.9)
            for _ in 0..<25 { await Task.yield() }

            #expect(recorder.count(of: .assistantAction(.spin)) == 0)
            let events = recorder.events
            let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))
            let leakedLevels = events[(endIdx + 1)...].filter {
                if case .assistantAudioLevel = $0 { return true }
                return false
            }
            #expect(leakedLevels.isEmpty)
            await engine.stop()
        }

        // 场景 B：setMuted(true) 中断
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(2.0), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = ScriptedTTSProvider(
                scripts: [[.init(
                    delay: 0,
                    chunk: makeAudioChunk24k(
                        duration: 2.0,
                        marks: [
                            AudioTimeMark(text: "慢慢", offsetSeconds: 0.05, charOffset: 0),
                            AudioTimeMark(text: "挥手", offsetSeconds: 1.00, charOffset: 2),
                        ]
                    )
                )]],
                clock: clock
            )
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder(clock: clock)
            let eventTask = Task {
                for await event in engine.events { recorder.append(event) }
            }
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.textDelta("<user:calm><emo:happy>慢慢<act:wave>挥手。"))
            session.emit(.responseDone)

            let started = await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 }
            #expect(started)
            audioIO.emitOutputLevel(0.65)
            _ = await spinUntil { recorder.events.contains(.assistantAudioLevel(0.65)) }

            engine.setMuted(true)
            let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(ended)

            clock.advance(by: 1.50)
            audioIO.emitOutputLevel(0.85)
            for _ in 0..<25 { await Task.yield() }

            #expect(recorder.count(of: .assistantAction(.wave)) == 0)
            let events = recorder.events
            let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))
            let leakedLevels = events[(endIdx + 1)...].filter {
                if case .assistantAudioLevel = $0 { return true }
                return false
            }
            #expect(leakedLevels.isEmpty)
            await engine.stop()
        }

        // 场景 C：1a 声学打断（注视中插话）
        do {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5.0), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = ScriptedTTSProvider(
                scripts: [[.init(
                    delay: 0,
                    chunk: makeAudioChunk24k(
                        duration: 5.0,
                        marks: [
                            AudioTimeMark(text: "慢慢", offsetSeconds: 0.05, charOffset: 0),
                            AudioTimeMark(text: "转圈", offsetSeconds: 1.20, charOffset: 2),
                        ]
                    )
                )]],
                clock: clock
            )
            let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
            let recorder = EventRecorder(clock: clock)
            let eventTask = Task {
                for await event in engine.events { recorder.append(event) }
            }
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            await engine.setUserLookingAtScreenForTesting(true)
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.textDelta("<user:calm><emo:happy>慢慢<act:spin>转圈。"))
            session.emit(.responseDone)

            let startBase = clock.nowSeconds
            let started = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1
                    && audioIO.enqueuedItems.count == 1
                    && clock.hasWaiter(near: startBase + 1.20)
            }
            #expect(started)
            audioIO.emitOutputLevel(0.80)
            let gotLevel = await spinUntil { recorder.events.contains(.assistantAudioLevel(0.80)) }
            #expect(gotLevel)

            // 连续注入 260 ms 高能量人声触发 1a 声学打断（远早于 1.20 s 动作点）
            for idx in 0..<15 {
                audioIO.emitInput(makeSineChunk(dbfs: -12, hostTime: UInt64(50_001 + idx)))
            }
            let interrupted = await spinUntil {
                recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
            }
            #expect(interrupted)

            clock.advance(by: 2.0)
            audioIO.emitOutputLevel(0.95)
            for _ in 0..<25 { await Task.yield() }

            #expect(recorder.count(of: .assistantAction(.spin)) == 0)
            let events = recorder.events
            let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))
            let leakedLevels = events[(endIdx + 1)...].filter {
                if case .assistantAudioLevel = $0 { return true }
                return false
            }
            #expect(leakedLevels.isEmpty)
            await engine.stop()
        }
    }

    private final class StopSuspendingPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable {
        private struct State {
            var status: StopPhraseRecognizerStatus = .idle
            var stopSuspended = false
            var stopReleased = false
            var stopContinuations: [CheckedContinuation<Void, Never>] = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        let matches: AsyncStream<StopPhraseMatch>
        private let continuation: AsyncStream<StopPhraseMatch>.Continuation

        init() {
            let pair = AsyncStream<StopPhraseMatch>.makeStream(bufferingPolicy: .bufferingNewest(8))
            self.matches = pair.0
            self.continuation = pair.1
        }

        var status: StopPhraseRecognizerStatus {
            get async { state.withLock { $0.status } }
        }

        var lastTranscript: String? {
            get async { nil }
        }

        var isStopSuspended: Bool {
            state.withLock { $0.stopSuspended }
        }

        func prepare() async {}

        func startListening(stopPhrases: [String]) async {
            state.withLock { $0.status = .listening }
        }

        func append(_ chunk: AudioChunk) async {}

        func stopListening() async {
            await withCheckedContinuation { continuation in
                let resumeImmediately = state.withLock { s -> Bool in
                    if s.stopReleased { return true }
                    s.stopSuspended = true
                    s.stopContinuations.append(continuation)
                    return false
                }
                if resumeImmediately {
                    continuation.resume()
                }
            }
            state.withLock { $0.status = .idle }
        }

        func releaseStop() {
            let continuations = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.stopReleased = true
                s.stopSuspended = false
                let pending = s.stopContinuations
                s.stopContinuations.removeAll()
                return pending
            }
            for continuation in continuations {
                continuation.resume()
            }
        }

        deinit {
            releaseStop()
            continuation.finish()
        }
    }

    @Test("自然结束在停口令清理挂起时，stop 先取得轮次终结权")
    func stopWinsAgainstSuspendedNaturalFinish() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let phraseRecognizer = StopSuspendingPhraseRecognizer()
        defer { phraseRecognizer.releaseStop() }
        let recorded = RecordedEvents()
        let tts = ScriptedTTSProvider(
            scripts: [[.init(delay: 0, chunk: makeAudioChunk24k(duration: 5, marks: []))]],
            clock: clock
        )
        let engine = makeEngine(audioIO: audioIO, sessionFactory: SessionFactoryBox(sessions: [session]),
                                tts: tts, clock: clock,
                                stopPhraseRecognizer: phraseRecognizer, recorded: recorded)
        let events = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)
        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("这一句会播完。"))
        session.emit(.responseDone)
        try #require(await spinUntil { !audioIO.enqueuedItems.isEmpty && clock.sleepRequests.contains(5) })
        await engine.setUserLookingAtScreenForTesting(false)
        clock.advance(by: 1.2)
        audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 73_001))
        try #require(await spinUntilAsync {
            await engine.currentDiagnostics().onDeviceListeningMode == .playbackStopPhrase
        })
        clock.advance(by: 10)
        try #require(await spinUntil { phraseRecognizer.isStopSuspended })
        #expect(recorded.turns.isEmpty)

        let stopping = Task { await engine.stop() }
        #expect(await spinUntil { recorded.turns.count == 1 })
        #expect(recorded.turns.first?.wasInterrupted == true)
        phraseRecognizer.releaseStop()
        await stopping.value
        #expect(recorded.turns.map(\.wasInterrupted) == [true])
    }

    @Test("暂停或静音挂起期间可以撤销；自然收尾按当时的控制状态记录")
    func recordingArbitratesReversiblePauseAndMute() async throws {
        enum Control: CaseIterable {
            case mute, pause

            func set(_ enabled: Bool, on engine: RealtimeTextConversationEngine) {
                switch self {
                case .mute: engine.setMuted(enabled)
                case .pause: engine.setGazeDecision(enabled ? .paused : .normal)
                }
            }

            var blockedGate: GateState { self == .mute ? .muted : .paused }
        }

        for control in Control.allCases {
            for reverse in [true, false] {
                let clock = EngineManualClock()
                let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
                let session = ControlledRealtimeSession()
                let phraseRecognizer = StopSuspendingPhraseRecognizer()
                defer { phraseRecognizer.releaseStop() }
                let recorded = RecordedEvents()
                let tts = ScriptedTTSProvider(
                    scripts: [
                        [.init(delay: 0, chunk: makeAudioChunk24k(duration: 5, marks: []))],
                        [.init(delay: 0, chunk: makeAudioChunk24k(duration: 0.1, marks: []))]
                    ],
                    clock: clock
                )
                let engine = makeEngine(audioIO: audioIO, sessionFactory: SessionFactoryBox(sessions: [session]),
                                        tts: tts, clock: clock, stopPhraseRecognizer: phraseRecognizer,
                                        recorded: recorded)
                try await startStandardEngine(engine: engine)
                await engine.setUserLookingAtScreenForTesting(true)
                session.emit(.speechStarted)
                session.emit(.speechEnded)
                session.emit(.userTranscript("测试撤销控制", isFinal: true))
                session.emit(.textDelta("前半句。<emo:happy>"))
                try #require(await spinUntil { !audioIO.enqueuedItems.isEmpty })
                await engine.setUserLookingAtScreenForTesting(false)
                clock.advance(by: 1.2)
                audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 73_500))
                try #require(await spinUntilAsync {
                    await engine.currentDiagnostics().onDeviceListeningMode == .playbackStopPhrase
                })

                control.set(true, on: engine)
                try #require(await spinUntil { phraseRecognizer.isStopSuspended })
                #expect(await engine.currentDiagnostics().gateState == control.blockedGate)
                #expect(recorded.turns.isEmpty)
                if reverse {
                    control.set(false, on: engine)
                    try #require(await spinUntilAsync {
                        await engine.currentDiagnostics().gateState == .closed(threshold: .normal)
                    })
                    #expect(phraseRecognizer.isStopSuspended)
                    phraseRecognizer.releaseStop()
                    session.emit(.textDelta("后半句。<emo:gentle>"))
                    try #require(await spinUntilAsync {
                        await engine.currentDiagnostics().recentTurns.first?.assistantText == "前半句。后半句。"
                    })
                }
                session.emit(.responseDone)
                for _ in 0..<5 {
                    clock.advance(by: 10)
                    if await spinUntil(maxIterations: 2_000, { recorded.turns.count == 1 }) { break }
                }
                let turn = try #require(recorded.turns.first)
                #expect(turn.userText == "测试撤销控制")
                #expect(turn.assistantText == (reverse ? "前半句。后半句。" : "前半句。"))
                #expect(turn.wasInterrupted == !reverse)
                #expect(session.closeCount == 0)
                phraseRecognizer.releaseStop()
                await engine.stop()
                #expect(recorded.turns.count == 1)
            }
        }
    }

    @Test("T053/T054 回归（阻断 #2）：setMuted(true) 与 setGazeDecision(.paused) 在 stopStopPhraseWindow 挂起期间同步作废动作与归零电平")
    func us6MuteAndPauseCancelPendingActionAndZeroLevelDuringSuspendedStopPhraseWindow() async throws {
        enum Trigger { case mute, pause, disconnect }

        for trigger in [Trigger.mute, Trigger.pause, Trigger.disconnect] {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5.0), clock: clock)
            let session = ControlledRealtimeSession()
            let factory = SessionFactoryBox(sessions: [session])
            let tts = ScriptedTTSProvider(
                scripts: [[.init(
                    delay: 0,
                    chunk: makeAudioChunk24k(
                        duration: 5.0,
                        marks: [
                            AudioTimeMark(text: "慢慢", offsetSeconds: 0.05, charOffset: 0),
                            AudioTimeMark(text: "转圈", offsetSeconds: 1.80, charOffset: 2),
                        ]
                    )
                )]],
                clock: clock
            )
            let stopRecognizer = StopSuspendingPhraseRecognizer()
            let recorded = RecordedEvents()
            let engine = makeEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: tts,
                clock: clock,
                stopPhraseRecognizer: stopRecognizer,
                recorded: recorded
            )
            let recorder = EventRecorder(clock: clock)
            let eventTask = Task {
                for await event in engine.events { recorder.append(event) }
            }
            defer { eventTask.cancel() }

            try await startStandardEngine(engine: engine)
            session.emit(.speechStarted)
            session.emit(.speechEnded)
            session.emit(.textDelta("<user:calm><emo:happy>慢慢<act:spin>转圈。"))
            session.emit(.responseDone)

            let startBase = clock.nowSeconds
            let started = await spinUntil {
                recorder.count(of: .assistantSpeechStarted) == 1
                    && audioIO.enqueuedItems.count == 1
                    && clock.hasWaiter(near: startBase + 1.80)
            }
            #expect(started)

            // 启动 1b 监听窗口，确保后续 setMuted(true) / setGazeDecision(.paused) 真实进入 stopStopPhraseWindow() 的异步挂起点
            await engine.setUserLookingAtScreenForTesting(false)
            for _ in 0..<20 { await Task.yield() }
            clock.advance(by: 1.20)
            let notLooking = await spinUntilAsync {
                await engine.currentDiagnostics().isUserEffectivelyLooking == false
            }
            #expect(notLooking)
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 60_001))
            let listening1b = await spinUntilAsync {
                await engine.currentDiagnostics().onDeviceListeningMode == .playbackStopPhrase
            }
            #expect(listening1b)

            audioIO.emitOutputLevel(0.70)
            let gotLevel = await spinUntil { recorder.events.contains(.assistantAudioLevel(0.70)) }
            #expect(gotLevel)

            // 触发静音/暂停（当前 elapsed = 1.20 s，早于 1.80 s 动作点），在 stopStopPhraseWindow -> stopListening 处挂起
            switch trigger {
            case .mute:
                engine.setMuted(true)
            case .pause:
                engine.setGazeDecision(.paused)
            case .disconnect:
                session.finishOutput(throwing: RealtimeError.authFailed)
            }

            let suspended = await spinUntil { stopRecognizer.isStopSuspended }
            #expect(suspended)
            let expectedWhileSuspended = trigger == .disconnect ? [true] : []
            #expect(recorded.turns.map(\.wasInterrupted) == expectedWhileSuspended)

            // 挂起窗口内：必须已经同步归零（.assistantAudioLevel(0)），且推进时钟越过 1.80 s 动作点与注入非零电平均零泄漏
            let zeroEmittedWhileSuspended = await spinUntil {
                recorder.events.contains(.assistantAudioLevel(0))
            }
            #expect(zeroEmittedWhileSuspended)
            #expect(stopRecognizer.isStopSuspended)
            audioIO.emitOutputLevel(0.85)
            clock.advance(by: 1.00)
            for _ in 0..<25 { await Task.yield() }
            #expect(recorder.count(of: .assistantAction(.spin)) == 0)

            // 释放 stopListening 完成退场
            stopRecognizer.releaseStop()
            let ended = await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 }
            #expect(ended)

            #expect(recorder.count(of: .assistantAction(.spin)) == 0)
            let events = recorder.events
            let endIdx = try #require(events.firstIndex(of: .assistantSpeechEnded))
            let levelsBeforeEnd = events[..<endIdx].compactMap { event -> Float? in
                if case .assistantAudioLevel(let value) = event { return value }
                return nil
            }
            #expect(levelsBeforeEnd.last == 0.0)
            let leakedAfterEnd = events[(endIdx + 1)...].filter {
                if case .assistantAudioLevel = $0 { return true }
                return false
            }
            #expect(leakedAfterEnd.isEmpty)
            await engine.stop()
            #expect(recorded.turns.map(\.wasInterrupted) == [true])
        }
    }

    @Test("setOutputLevelHoldDuration 实时透传至 FakeAudioIO 并反映在 ConversationDiagnosticsSnapshot")
    func setOutputLevelHoldDurationForwardsToAudioIOAndDiagnostics() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let config = RealtimeTextConversationEngineConfig(
            driverID: "controlled-realtime",
            voiceGateKind: .energy,
            voiceGateParams: VoiceGateParams(),
            outputLevelHoldDuration: 0.425
        )
        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            config: config
        )

        #expect(ConversationDiagnosticsSnapshot.initial.outputLevelHoldDuration == OutputLevelSmoother.defaultHoldDuration)

        // 启动时自动把 config.outputLevelHoldDuration 同步至 AudioIO
        try await startStandardEngine(engine: engine)
        #expect(audioIO.outputLevelHoldDuration == 0.425)
        #expect(await engine.currentDiagnostics().outputLevelHoldDuration == 0.425)

        // 运行时调节实时透传至 AudioIO 并刷新诊断快照
        await engine.setOutputLevelHoldDuration(0.600)
        #expect(audioIO.outputLevelHoldDuration == 0.600)
        #expect(await engine.currentDiagnostics().outputLevelHoldDuration == 0.600)

        // 越界与非有限值夹紧/回退
        await engine.setOutputLevelHoldDuration(-0.2)
        #expect(audioIO.outputLevelHoldDuration == 0.0)
        #expect(await engine.currentDiagnostics().outputLevelHoldDuration == 0.0)

        await engine.setOutputLevelHoldDuration(1.5)
        #expect(audioIO.outputLevelHoldDuration == 1.0)
        #expect(await engine.currentDiagnostics().outputLevelHoldDuration == 1.0)

        await engine.setOutputLevelHoldDuration(.nan)
        #expect(audioIO.outputLevelHoldDuration == OutputLevelSmoother.defaultHoldDuration)
        #expect(await engine.currentDiagnostics().outputLevelHoldDuration == OutputLevelSmoother.defaultHoldDuration)

        await engine.stop()
    }

    @Test("Energy gate close 捕获 closeEdge（不受指令核查挂起漂移）并精确测量 manualCommitLatency")
    func energyGateCloseEdgeAndManualCommitLatency() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(suspendsFinishUserTurn: true)
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let stopRecognizer = StopSuspendingPhraseRecognizer()
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )

        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)

        for idx in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(50_000 + idx)))
        }
        for _ in 0..<39 {
            audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        }
        let readyBeforeClose = await spinUntilAsync {
            let count = await engine.processedInputChunkCount()
            let status = await stopRecognizer.status
            return count >= 45 && status == .listening
        }
        #expect(readyBeforeClose)

        let closeEdge = clock.nowSeconds
        audioIO.emitInput(makeSilenceChunk(duration: 0.02))

        let stopSuspended = await spinUntil { stopRecognizer.isStopSuspended }
        #expect(stopSuspended)
        clock.advance(by: 0.05)
        stopRecognizer.releaseStop()

        let commitSuspended = await spinUntil { session.isFinishUserTurnSuspended }
        #expect(commitSuspended)
        clock.advance(by: 0.12)
        session.releaseFinishUserTurn()

        let commitRecorded = await spinUntilAsync {
            guard session.finishUserTurnCount == 1 else { return false }
            return await engine.currentDiagnostics().recentTurns.first?.metrics.manualCommitFinishedAt != nil
        }
        #expect(commitRecorded)

        session.emit(.responseDone)
        let archived = await spinUntilAsync {
            let diag = await engine.currentDiagnostics()
            return diag.latencyRecorder.count(for: TurnMetrics.endpointMetricKey) == 1
                && diag.latencyRecorder.count(for: TurnMetrics.manualCommitMetricKey) == 1
        }
        #expect(archived)

        let diag = await engine.currentDiagnostics()
        let metrics = try #require(diag.recentTurns.first?.metrics)
        #expect(session.finishUserTurnCount == 1)
        let estimated = try #require(metrics.estimatedSpeechEndAt)
        let stopped = try #require(metrics.userStoppedAt)
        #expect(abs(estimated - (closeEdge - 0.8)) < 1e-9)
        // Date.timeIntervalSince1970 在 978_307_200 秒偏移下的 IEEE-754 ULP 约为 1.19e-7，同文件其余时间戳差值测试均用 1e-6 容差
        #expect(abs(stopped - (closeEdge + 0.05)) < 1e-6)
        let stopDelta = stopped - estimated
        #expect(abs(stopDelta - 0.85) < 1e-6)
        #expect(abs((metrics.endpointLatency ?? -1) - 0.85) < 1e-6)
        let commitStarted = try #require(metrics.manualCommitStartedAt)
        let commitFinished = try #require(metrics.manualCommitFinishedAt)
        #expect(commitStarted <= commitFinished)
        #expect(abs((metrics.manualCommitLatency ?? -1) - 0.12) < 1e-6)

        await engine.stop()
    }

    @Test("finishUserTurn 抛错时写入 manualCommitStartedAt 且不写 manualCommitFinishedAt")
    func finishUserTurnErrorOmitsManualCommitFinishedAt() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(
            finishUserTurnError: RealtimeError.server(code: "commit_failed", message: "failed")
        )
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)

        try await startStandardEngine(engine: engine)
        for idx in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(51_000 + idx)))
        }
        for _ in 0..<40 {
            audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        }

        let failed = await spinUntilAsync {
            guard session.finishUserTurnAttemptCount == 1 else { return false }
            return await engine.currentDiagnostics().lastErrorMessage != nil
        }
        #expect(failed)

        let diag = await engine.currentDiagnostics()
        let metrics = try #require(diag.recentTurns.first?.metrics)
        #expect(metrics.manualCommitStartedAt != nil)
        #expect(metrics.manualCommitFinishedAt == nil)
        #expect(metrics.manualCommitLatency == nil)

        await engine.stop()
    }

    @Test("SpeechDetector 路径 close 不得写入 estimatedSpeechEndAt，turn_endpoint 计数为 0")
    func speechDetectorCloseKeepsEstimatedSpeechEndNil() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)

        try await startStandardEngine(engine: engine)
        await engine.updateVoiceGateKind(.speechDetector)
        #expect(await engine.currentDiagnostics().gateKind == .speechDetector)

        for idx in 0..<6 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(52_000 + idx)))
        }
        for _ in 0..<40 {
            audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        }

        let committed = await spinUntil { session.finishUserTurnCount == 1 }
        #expect(committed)
        session.emit(.responseDone)
        let archived = await spinUntilAsync {
            await engine.currentDiagnostics().latencyRecorder.count(for: TurnMetrics.manualCommitMetricKey) == 1
        }
        #expect(archived)

        let diag = await engine.currentDiagnostics()
        let metrics = try #require(diag.recentTurns.first?.metrics)
        #expect(metrics.estimatedSpeechEndAt == nil)
        #expect(metrics.endpointLatency == nil)
        #expect(diag.latencyRecorder.count(for: TurnMetrics.endpointMetricKey) == 0)

        await engine.stop()
    }

    @Test("唤醒连说触达 maxWakeReplayDuration 上限时 estimatedSpeechEndAt 保持 nil 且 turn_endpoint 计数为 0")
    func wakeReplayDurationCapKeepsEstimatedSpeechEndNil() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession(suspendsConnect: true)
        let factory = SessionFactoryBox(sessions: [session1, session2])
        let tts = FakeTTSProvider(clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let config = RealtimeTextConversationEngineConfig(
            driverID: "controlled-realtime",
            voiceGateKind: .energy,
            voiceCommandParams: VoiceCommandParams(maxWakeReplayDuration: 0.20)
        )
        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            stopPhraseRecognizer: stopRecognizer,
            clock: clock,
            config: config
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        _ = await spinUntil { stopRecognizer.prepareCount == 1 }
        await engine.setUserLookingAtScreenForTesting(true)
        engine.setMuted(true)
        let muted = await spinUntilAsync {
            let d = await engine.currentDiagnostics()
            return d.gateState == .muted && session1.closeCount == 1
        }
        #expect(muted)

        let beforeWake = await engine.processedInputChunkCount()
        for idx in 0..<5 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(53_000 + idx)))
        }
        let wakeListening = await spinUntilAsync {
            let processed = await engine.processedInputChunkCount()
            let status = await stopRecognizer.status
            return processed >= beforeWake + 5 && status == .listening
        }
        #expect(wakeListening)

        stopRecognizer.emitTranscript("小瓜", isFinal: false)
        let connecting = await spinUntil {
            recorder.count(of: .userSpeechStarted) == 1 && session2.isConnectSuspended
        }
        #expect(connecting)

        // 持续送人声直到超过 maxWakeReplayDuration (0.20s)，触发上限截断而非静音 close
        for idx in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(53_100 + idx)))
        }
        let capped = await spinUntil { recorder.count(of: .userSpeechEnded) == 1 }
        #expect(capped)

        session2.releaseConnect()
        let committed = await spinUntil { session2.finishUserTurnCount == 1 }
        #expect(committed)
        session2.emit(.responseDone)
        let archived = await spinUntilAsync {
            await engine.currentDiagnostics().latencyRecorder.count(for: TurnMetrics.manualCommitMetricKey) == 1
        }
        #expect(archived)

        let diag = await engine.currentDiagnostics()
        let metrics = try #require(diag.recentTurns.first?.metrics)
        #expect(metrics.estimatedSpeechEndAt == nil)
        #expect(metrics.endpointLatency == nil)
        #expect(diag.latencyRecorder.count(for: TurnMetrics.endpointMetricKey) == 0)

        await engine.stop()
    }
}


private actor RefreshRecorder {
    var requests: [MemoryContextRefresh] = []
    func refresh(_ request: MemoryContextRefresh) -> String? {
        requests.append(request)
        return "REFRESHED MEMORY"
    }
}
extension RealtimeTextEngineTests {
    @Test func memoryReconnectRefreshRunsOnceBeforeRetryAttempts() async throws {
        let clock = EngineManualClock(), first = ControlledRealtimeSession()
        let failed = ControlledRealtimeSession(connectError: RealtimeError.network(underlying: "fixture")), ready = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, failed, ready]), records = RecordedEvents(), refresh = RefreshRecorder()
        let engine = makeEngine(audioIO: FakeAudioIO(clock:clock), sessionFactory:factory,tts:FakeTTSProvider(clock:clock),clock:clock,
                                reconnectDelays:[.milliseconds(1),.milliseconds(2)],recorded:records,refresh:{ await refresh.refresh($0) })
        try await startStandardEngine(engine:engine)
        first.finishOutput(throwing: RealtimeError.network(underlying: "lost"))
        #expect(await spinUntilAsync { await refresh.requests.count == 1 })
        #expect(await spinUntil { clock.sleepRequests.contains(0.001) })
        clock.advance(by:1)
        #expect(await spinUntil { failed.connectCount == 1 })
        #expect(await spinUntil { clock.sleepRequests.contains(0.002) })
        clock.advance(by:1)
        #expect(await spinUntil { ready.connectCount == 1 })
        #expect(await refresh.requests.count == 1)
        #expect(await refresh.requests.first?.reason == .reconnect)
        #expect(records.events.filter { if case .sessionStarted = $0 { true } else { false } }.count == 1)
        await engine.stop()
    }
}


private actor BlockingMemoryRefresh {
    var requests: [MemoryContextRefresh] = []
    var waiter: CheckedContinuation<String?, Never>?
    var finished = false
    func call(_ request: MemoryContextRefresh) async -> String? {
        requests.append(request)
        return await withCheckedContinuation { waiter = $0 }
    }
    func release() { waiter?.resume(returning: "OBSOLETE REFRESH"); waiter = nil; finished = true }
}
extension RealtimeTextEngineTests {
    @Test func memoryRollingWaitsForTwentyCompletedTurnsAndPreservesLogicalSession() async throws {
        let clock = EngineManualClock(), first = ControlledRealtimeSession(), second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions:[first,second]), records = RecordedEvents(), refresh = RefreshRecorder()
        let engine = makeEngine(audioIO:FakeAudioIO(clock:clock),sessionFactory:factory,tts:FakeTTSProvider(clock:clock),clock:clock,
                                recorded:records,refresh:{ await refresh.refresh($0) })
        let events = EventRecorder(), eventTask = startEventRecorder(engine:engine,recorder:events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine:engine)
        for n in 1...20 {
            first.emit(.speechStarted)
            first.emit(.speechEnded)
            first.emit(.userTranscript("轮次\(n)",isFinal:true))
            first.emit(.responseDone)
            #expect(await spinUntil { events.count(of:.assistantSpeechEnded) == n })
            if n == 19 {
                #expect(factory.factoryCallCount == 1)
                #expect(await refresh.requests.isEmpty)
            }
        }
        #expect(await spinUntil { second.connectCount == 1 })
        #expect(await refresh.requests.count == 1)
        #expect(await refresh.requests.first?.completedTurns == 20)
        #expect(await refresh.requests.first?.reason == .rolling)
        #expect(second.instructions.first?.contains("REFRESHED MEMORY") == true)
        #expect(first.closeCount == 1)
        await engine.stop()
        #expect(records.turns.count == 20)
        let sessionIDs = records.events.compactMap { event -> UUID? in
            switch event { case .sessionStarted(let id,_), .sessionEnded(let id,_), .turnFinished(let id,_): id }
        }
        #expect(Set(sessionIDs).count == 1)
    }
    @Test func oldMemoryRefreshCannotConnectAfterStopMuteOrPause() async throws {
        for boundary in 0..<3 {
            let clock = EngineManualClock(), first = ControlledRealtimeSession(), second = ControlledRealtimeSession()
            let audio = FakeAudioIO(clock:clock), factory = SessionFactoryBox(sessions:[first,second]), blocker = BlockingMemoryRefresh()
            let engine = makeEngine(audioIO:audio,sessionFactory:factory,tts:FakeTTSProvider(clock:clock),clock:clock,
                                    recorded:RecordedEvents(),refresh:{ await blocker.call($0) })
            try await startStandardEngine(engine:engine)
            first.finishOutput(throwing:RealtimeError.network(underlying:"fixture"))
            #expect(await spinUntilAsync { await blocker.requests.count == 1 })
            let before = first.sentChunkCount
            audio.emitInput(makeSineChunk())
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= 1 })
            #expect(first.sentChunkCount == before)
            if boundary == 0 { await engine.stop() }
            else if boundary == 1 {
                engine.setMuted(true)
                #expect(await spinUntilAsync { await engine.currentDiagnostics().gateState == .muted })
            } else {
                engine.setGazeDecision(.paused)
                #expect(await spinUntilAsync { await engine.currentDiagnostics().gazeDecision == .paused })
            }
            await blocker.release()
            clock.advance(by:10)
            // A MainActor-free yield barrier lets the resumed engine validate its stale generation.
            for _ in 0..<100 { await Task.yield() }
            #expect(factory.factoryCallCount == 1)
            #expect(second.connectCount == 0)
            await engine.stop()
        }
    }
}

private actor FailingFirstMemoryRefresh {
    var requests: [MemoryContextRefresh] = []
    func call(_ request: MemoryContextRefresh) throws -> String? {
        requests.append(request)
        if requests.count == 1 { throw TextLLMError.unavailable }
        return "SECOND ROLLING CONTEXT"
    }
}
extension RealtimeTextEngineTests {
    @Test func failedMemoryRollingKeepsConnectionUntilAnotherTwentyTurns() async throws {
        let clock = EngineManualClock(), first = ControlledRealtimeSession(), second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions:[first,second]), refresh = FailingFirstMemoryRefresh()
        let engine = makeEngine(audioIO:FakeAudioIO(clock:clock),sessionFactory:factory,tts:FakeTTSProvider(clock:clock),clock:clock,
                                recorded:RecordedEvents(),refresh:{ try await refresh.call($0) })
        let events = EventRecorder(), eventTask = startEventRecorder(engine:engine,recorder:events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine:engine)
        for n in 1...40 {
            first.emit(.speechStarted); first.emit(.speechEnded)
            first.emit(.userTranscript("轮次\(n)",isFinal:true)); first.emit(.responseDone)
            #expect(await spinUntil { events.count(of:.assistantSpeechEnded) == n })
            if n == 20 { #expect(await spinUntilAsync { await refresh.requests.count == 1 }) }
            if n == 39 {
                #expect(await refresh.requests.count == 1)
                #expect(first.closeCount == 0)
                #expect(factory.factoryCallCount == 1)
            }
        }
        #expect(await spinUntil { second.connectCount == 1 })
        #expect(await refresh.requests.map(\.completedTurns) == [20,40])
        #expect(second.instructions.first?.contains("SECOND ROLLING CONTEXT") == true)
        await engine.stop()
    }
}

private actor SuspendedRollingRefresh {
    var calls = 0
    var waiter: CheckedContinuation<String?, any Error>?
    func call(_ request: MemoryContextRefresh) async throws -> String? {
        calls += 1
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }
    func release(failing: Bool) {
        if failing { waiter?.resume(throwing:TextLLMError.unavailable) }
        else { waiter?.resume(returning:"COMPLETED ROLLING REFRESH") }
        waiter = nil
    }
}
extension RealtimeTextEngineTests {
    @Test(arguments:[false,true], [false,true])
    func outputEndingDuringRollingRefreshStillReconnects(refreshFails: Bool, networkFailure: Bool) async throws {
        let clock = EngineManualClock(), first = ControlledRealtimeSession(), second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions:[first,second]), refresh = SuspendedRollingRefresh(), recorded = RecordedEvents()
        let engine = makeEngine(audioIO:FakeAudioIO(clock:clock),sessionFactory:factory,tts:FakeTTSProvider(clock:clock),clock:clock,
                                recorded:recorded,refresh:{ try await refresh.call($0) })
        let events = EventRecorder(), eventTask = startEventRecorder(engine:engine,recorder:events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine:engine)
        for n in 1...20 {
            first.emit(.speechStarted); first.emit(.speechEnded)
            first.emit(.userTranscript("轮次\(n)",isFinal:true)); first.emit(.responseDone)
            #expect(await spinUntil { events.count(of:.assistantSpeechEnded) == n })
        }
        #expect(await spinUntilAsync { await refresh.waiter != nil })
        if networkFailure { first.finishOutput(throwing:RealtimeError.network(underlying:"rolling connection lost")) }
        else { first.finishOutput() }
        // This state is a processing barrier: stream completion must be consumed before releasing the refresh.
        #expect(await spinUntilAsync { await engine.currentDiagnostics().connectionState == .lost })
        await refresh.release(failing:refreshFails)
        #expect(await spinUntil { second.connectCount == 1 })
        #expect(await spinUntilAsync { await engine.currentDiagnostics().connectionState == .connected })
        #expect(await refresh.calls == 1)
        #expect(factory.factoryCallCount == 2)
        #expect(first.closeCount == 1)
        if !refreshFails { #expect(second.instructions.first?.contains("COMPLETED ROLLING REFRESH") == true) }
        await engine.stop()
        #expect(recorded.events.filter { if case .sessionStarted = $0 { true } else { false } }.count == 1)
    }
}

extension RealtimeTextEngineTests {
    @Test("009：engine 触发后 controlled session 记录完整 instructions（persona + greeting note）")
    func greetingUpdateInstructionsContainsPersonaAndContextNote() async throws {
        let clock = EngineManualClock()
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let engine = makeEngine(
            audioIO: FakeAudioIO(clock: clock),
            sessionFactory: factory,
            tts: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .debugPreview)
        guard case .started(let questionID) = result else {
            Issue.record("Expected debug greeting to start, got \(result)")
            await engine.stop()
            return
        }
        let update = try #require(session.instructionsUpdates.first)
        #expect(update.contains("测试伙伴"))
        #expect(update.contains("【固定问候上下文】"))
        #expect(update.contains(questionID))
        #expect(update != session.instructions.first)
        await engine.stop()
    }
}

// MARK: - 004 US3: Filler & PresetPlayer Engine Integration Tests (T035)

private final class SpyPresetPlayer: PresetPlayer, @unchecked Sendable {
    private struct State {
        var ready: Bool
        var playCalls: [(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool)] = []
        var stopCalls: [UUID] = []
        var preloadCount: Int = 0
        var activeWaiters: [UUID: CheckedContinuation<PlaybackResult, Never>] = [:]
    }

    private let state: OSAllocatedUnfairLock<State>
    private let phrase: PresetPhrase
    private let audioIO: FakeAudioIO?
    private let onEvent: (@Sendable (ConversationEvent) -> Void)?
    private let playbackDelay: Duration?
    private let clock: EngineManualClock?

    init(
        ready: Bool = true,
        phrase: PresetPhrase = PresetPhrase(id: "filler.01", category: "filler", text: "嗯…我想想。", emotion: .neutral),
        audioIO: FakeAudioIO? = nil,
        clock: EngineManualClock? = nil,
        playbackDelay: Duration? = nil,
        onEvent: (@Sendable (ConversationEvent) -> Void)? = nil
    ) {
        self.state = OSAllocatedUnfairLock(initialState: State(ready: ready))
        self.phrase = phrase
        self.audioIO = audioIO
        self.clock = clock
        self.playbackDelay = playbackDelay
        self.onEvent = onEvent
    }

    var playCount: Int { state.withLock { $0.playCalls.count } }
    var stopTurnIDs: [UUID] { state.withLock { $0.stopCalls } }
    var preloadCount: Int { state.withLock { $0.preloadCount } }

    func preload() async {
        state.withLock { $0.preloadCount += 1 }
    }

    func hasReadyPhrase(in category: String) async -> Bool {
        state.withLock { $0.ready }
    }

    func play(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool) async -> PresetPlayback? {
        let isReady = state.withLock { s -> Bool in
            guard s.ready else { return false }
            s.playCalls.append((category, turnID, interruptible, emitsEmotion))
            return true
        }
        guard isReady else { return nil }
        if emitsEmotion {
            onEvent?(.assistantEmotion(phrase.emotion))
        }
        if let audioIO {
            let chunk = AudioChunk(samples: [Int16](repeating: 100, count: 2400), sampleRate: 24_000)
            await audioIO.enqueue(chunk, turnID: turnID, interruptible: interruptible)
            let result = await audioIO.waitForTurnPlaybackResult(turnID)
            return PresetPlayback(phrase: phrase, result: result)
        }
        if let clock, let playbackDelay {
            do {
                try await clock.sleep(for: playbackDelay)
                return PresetPlayback(phrase: phrase, result: .completed)
            } catch {
                return PresetPlayback(phrase: phrase, result: .stopped)
            }
        }
        return PresetPlayback(phrase: phrase, result: .completed)
    }

    func stop(turnID: UUID) async {
        state.withLock { $0.stopCalls.append(turnID) }
        await audioIO?.cancel(turnID: turnID)
    }
}

private func makeReadyPresetCacheStoreForTest(
    vendor: String = "mock-tts",
    voice: String = "v1"
) async throws -> (root: URL, store: PresetCacheStore, identity: PresetCacheIdentity) {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("minimate-engine-filler-test-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let catalog = PresetCatalog(
        catalogVersion: 1,
        phrases: [
            PresetPhrase(id: "filler.01", category: "filler", text: "嗯…我想想。", emotion: .neutral),
            PresetPhrase(id: "filler.02", category: "filler", text: "让我想一下哦。", emotion: .neutral),
        ]
    )
    let store = PresetCacheStore(rootDirectory: root, catalog: catalog)
    let identity = PresetCacheIdentity(vendor: vendor, voice: voice, catalogVersion: 1)
    let synth = DefaultPresetSynthesizer(
        cacheStore: store,
        identityProvider: { identity },
        ttsProviderFactory: { FakeTTSProvider(millisecondsPerCharacter: 40) }
    )
    for try await _ in synth.synthesizeAll() {}
    return (root, store, identity)
}

private func triggerLocalUserTurnEnd(audioIO: FakeAudioIO, engine: RealtimeTextConversationEngine) async {
    let before = await engine.processedInputChunkCount()
    for _ in 0..<8 {
        audioIO.emitInput(makeSineChunk(dbfs: -20, duration: 0.02))
    }
    for _ in 0..<45 {
        audioIO.emitInput(makeSilenceChunk(duration: 0.02))
    }
    _ = await spinUntilAsync { await engine.processedInputChunkCount() >= before + 53 }
}

extension RealtimeTextEngineTests {

    @Test("004 US3 F-1 & F-3：慢首字在 1.2s 触发垫场并并发预取实质首句，衔接 < 150 ms 且不污染指标与落盘")
    func fillerTriggersAfterThresholdAndHandsOffSeamlessly() async throws {
        let (root, store, identity) = try await makeReadyPresetCacheStoreForTest()
        defer { try? FileManager.default.removeItem(at: root) }

        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(1), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 30, chunkDelay: .milliseconds(50), clock: clock)
        let recorded = RecordedEvents()

        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            onRecordingEvent: { recorded.append($0) },
            presetCacheStore: store,
            presetIdentityProvider: { identity }
        )

        let events = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        await triggerLocalUserTurnEnd(audioIO: audioIO, engine: engine)
        #expect(await spinUntil { events.events.contains(.userSpeechEnded) })

        // 等到 1.2s 触发垫场（此时尚未收到首字），并确保垫场的 1.0s 播放 sleeper 与 waiter 已在 1001.2s 登记完成
        #expect(await spinUntil { clock.activeWaiterCount >= 1 })
        clock.advance(by: 1.2)
        #expect(await spinUntil {
            events.events.contains(.assistantSpeechStarted)
                && events.events.contains(.assistantEmotion(.neutral))
                && audioIO.enqueuedItems.count == 1
                && audioIO.playbackWaiterCount == 1
                && clock.activeWaiterCount == 1
        })

        // 垫场播放期间（1.5s 时刻），云端实质首句到达并结束响应，触发并发预取
        clock.advance(by: 0.3)
        session.emit(.userTranscript("帮我想个周末计划", isFinal: true))
        session.emit(.textDelta("<emo:happy>周末我们去公园散步吧！"))
        session.emit(.responseDone)

        // 先等 EngineActor 消费文本并启动预取 TTS，再逐块确定性推进预取（11 字 × 30 ms = 330 ms → 4 块）
        #expect(await spinUntil { tts.recordedRequests.count == 1 })
        for _ in 0..<4 {
            #expect(await spinUntil { clock.activeWaiterCount >= 2 })
            clock.advance(by: 0.05)
        }
        // 等待预取流完全结束（仅剩垫场本身的 1 个播放 sleeper）
        #expect(await spinUntil { clock.activeWaiterCount == 1 })

        // 推进至垫场播完（自 1.2s 起满 1.0s）→ 实质首句 4 块立即无缝入队并挂起 waiter
        clock.advance(by: 0.55)
        #expect(await spinUntil {
            audioIO.enqueuedItems.count == 5
                && audioIO.playbackWaiterCount >= 1
                && clock.activeWaiterCount >= 4
        })

        // 推进让实质首句全部 4 块播完
        clock.advance(by: 1.05)
        #expect(await spinUntil { events.events.contains(.assistantSpeechEnded) })

        let filtered = events.events.filter { event in
            switch event {
            case .userSpeechStarted, .userSpeechEnded, .assistantSpeechStarted, .assistantSpeechEnded, .assistantEmotion:
                return true
            default:
                return false
            }
        }
        #expect(filtered == [
            .userSpeechStarted,
            .userSpeechEnded,
            .assistantSpeechStarted,
            .assistantEmotion(.neutral),
            .assistantEmotion(.happy),
            .assistantSpeechEnded,
        ])

        let snapshot = await engine.currentDiagnostics()
        let turn = try #require(snapshot.recentTurns.last)
        #expect(turn.fillerPhraseID != nil)
        let handoff = try #require(turn.metrics.fillerHandoffLatency)
        #expect(handoff >= 0 && handoff < 0.15)
        #expect((turn.metrics.ttsFirstChunkLatency ?? -1) >= 0)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.presetPlayMetricKey) >= 1)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.fillerHandoffMetricKey) == 1)

        // 落盘文本只含实质回答，不含垫场短句
        let savedTurn = try #require(recorded.turns.last)
        #expect(savedTurn.assistantText == "周末我们去公园散步吧！")
        #expect(!savedTurn.assistantText.contains("我想想"))
        #expect(!savedTurn.assistantText.contains("想一下"))

        await engine.stop()
    }

    @Test("004 US3 F-1：首字在 1.1 s（< 1.2 s）到达时不触发垫场")
    func fastFirstTextSkipsFiller() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, clock: clock)
        let spy = SpyPresetPlayer(ready: true, audioIO: audioIO)

        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            presetPlayer: spy
        )

        let events = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        await triggerLocalUserTurnEnd(audioIO: audioIO, engine: engine)
        #expect(await spinUntil { events.events.contains(.userSpeechEnded) })

        clock.advance(by: 1.1)
        session.emit(.textDelta("<emo:happy>很快就来啦！"))
        session.emit(.responseDone)
        #expect(await spinUntil { events.events.contains(.assistantSpeechEnded) })

        #expect(spy.playCount == 0)
        let turn = try #require(await engine.currentDiagnostics().recentTurns.last)
        #expect(turn.fillerPhraseID == nil)

        await engine.stop()
    }

    @Test("004 US3 F-1 & F-2：连续 4 轮慢响应仅第 1 轮与第 4 轮触发垫场（minTurnsBetween = 3）")
    func fillerRespectsMinTurnsBetweenAcrossFourSlowTurns() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, clock: clock)
        let spy = SpyPresetPlayer(ready: true, audioIO: audioIO)

        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            presetPlayer: spy
        )

        let events = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        for turnIndex in 1...4 {
            await triggerLocalUserTurnEnd(audioIO: audioIO, engine: engine)
            #expect(await spinUntil { events.count(of: .userSpeechEnded) == turnIndex })
            #expect(await spinUntil { clock.activeWaiterCount >= 1 })

            clock.advance(by: 1.3)
            if turnIndex == 1 || turnIndex == 4 {
                let expectedPlays = turnIndex == 1 ? 1 : 2
                #expect(await spinUntil { spy.playCount == expectedPlays })
            } else {
                // 等待若干轮让计时器到期评估完成
                for _ in 0..<20 { await Task.yield() }
            }

            session.emit(.textDelta("<emo:happy>第\(turnIndex)轮回答。"))
            session.emit(.responseDone)
            #expect(await spinUntil { events.count(of: .assistantSpeechEnded) == turnIndex })
        }

        // recentTurns 为最新在前，反转后按第 1..4 轮顺序断言
        let turns = Array((await engine.currentDiagnostics().recentTurns).reversed())
        #expect(turns.count == 4)
        #expect(turns[0].fillerPhraseID != nil)
        #expect(turns[1].fillerPhraseID == nil)
        #expect(turns[2].fillerPhraseID == nil)
        #expect(turns[3].fillerPhraseID != nil)
        #expect(spy.playCount == 2)

        await engine.stop()
    }

    @Test("004 US3 异常反例：垫场播放期打断调用 stop 且成对结束；未就绪缓存跳过垫场不发虚假 started")
    func fillerInterruptAndUnavailableCacheGuards() async throws {
        // 1. 垫场播放期 interrupt()
        let clock1 = EngineManualClock()
        let audioIO1 = FakeAudioIO(simulatedPlaybackDelay: .seconds(2), clock: clock1)
        let session1 = ControlledRealtimeSession()
        let factory1 = SessionFactoryBox(sessions: [session1])
        let spy1 = SpyPresetPlayer(ready: true, audioIO: audioIO1)

        let engine1 = RealtimeTextConversationEngine(
            audioIO: audioIO1,
            sessionFactory: { try factory1.makeSession() },
            ttsProvider: FakeTTSProvider(clock: clock1),
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock1,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            presetPlayer: spy1
        )
        let events1 = EventRecorder()
        let task1 = startEventRecorder(engine: engine1, recorder: events1)
        defer { task1.cancel() }
        try await startStandardEngine(engine: engine1)

        await triggerLocalUserTurnEnd(audioIO: audioIO1, engine: engine1)
        #expect(await spinUntil { events1.events.contains(.userSpeechEnded) })
        #expect(await spinUntil { clock1.activeWaiterCount >= 1 })
        clock1.advance(by: 1.25)
        #expect(await spinUntil { events1.events.contains(.assistantSpeechStarted) && audioIO1.playbackWaiterCount >= 1 })

        engine1.interrupt()
        #expect(await spinUntil { events1.events.contains(.assistantSpeechEnded) })
        #expect(!spy1.stopTurnIDs.isEmpty)
        #expect(audioIO1.playbackWaiterCount == 0)
        await engine1.stop()

        // 2. 缓存未就绪（ready == false）超 1.2s 跳过垫场，不调用云端 TTS 也不发虚假 started
        let clock2 = EngineManualClock()
        let audioIO2 = FakeAudioIO(clock: clock2)
        let session2 = ControlledRealtimeSession()
        let factory2 = SessionFactoryBox(sessions: [session2])
        let tts2 = FakeTTSProvider(clock: clock2)
        let spy2 = SpyPresetPlayer(ready: false, audioIO: audioIO2)

        let engine2 = RealtimeTextConversationEngine(
            audioIO: audioIO2,
            sessionFactory: { try factory2.makeSession() },
            ttsProvider: tts2,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock2,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            presetPlayer: spy2
        )
        let events2 = EventRecorder()
        let task2 = startEventRecorder(engine: engine2, recorder: events2)
        defer { task2.cancel() }
        try await startStandardEngine(engine: engine2)

        await triggerLocalUserTurnEnd(audioIO: audioIO2, engine: engine2)
        #expect(await spinUntil { events2.events.contains(.userSpeechEnded) })
        #expect(await spinUntil { clock2.activeWaiterCount >= 1 })
        clock2.advance(by: 1.5)
        for _ in 0..<20 { await Task.yield() }

        #expect(spy2.playCount == 0)
        #expect(tts2.recordedRequests.isEmpty)
        #expect(!events2.events.contains(.assistantSpeechStarted))
        await engine2.stop()
    }

    @Test("004 US3 回归（阻断 #3）：playDebugPreset 单飞行防重入，且静音/暂停时立即停止试播不留残态")
    func playDebugPresetGuardsReentrancyAndStopsOnMute() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(2), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let spy = SpyPresetPlayer(ready: true, audioIO: audioIO)

        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: FakeTTSProvider(clock: clock),
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            presetPlayer: spy
        )
        try await startStandardEngine(engine: engine)

        let firstPlayTask = Task {
            await engine.playDebugPreset(category: "filler")
        }
        #expect(await spinUntil { audioIO.playbackWaiterCount >= 1 && spy.playCount == 1 })

        // 并发二次调用必须被单飞行守卫拦截返回 nil
        let concurrentResult = await engine.playDebugPreset(category: "filler")
        #expect(concurrentResult == nil)
        #expect(spy.playCount == 1)

        // 试播期间静音 → 必须立刻停播并返回 .stopped，无残留 waiter
        engine.setMuted(true)
        let firstResult = await firstPlayTask.value
        #expect(firstResult?.result == .stopped)
        #expect(!spy.stopTurnIDs.isEmpty)
        #expect(audioIO.playbackWaiterCount == 0)

        await engine.stop()
    }

    @Test("004 US3 回归（阻断 #4）：playFiller 返回 nil 时不写入假 fillerHandoffLatency 且不残留 playbackActive")
    func playFillerNilDoesNotPolluteHandoffMetricsOrPlaybackState() async throws {
        struct NilAfterReadyPresetPlayer: PresetPlayer {
            func preload() async {}
            func hasReadyPhrase(in category: String) async -> Bool { true }
            func play(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool) async -> PresetPlayback? { nil }
            func stop(turnID: UUID) async {}
        }

        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 20, clock: clock)

        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            voiceGateFactory: { _, params in EnergyVoiceGate(params: params) },
            clock: clock,
            config: RealtimeTextConversationEngineConfig(
                fillerPolicy: FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)
            ),
            presetPlayer: NilAfterReadyPresetPlayer()
        )
        let events = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: events)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        await triggerLocalUserTurnEnd(audioIO: audioIO, engine: engine)
        #expect(await spinUntil { events.events.contains(.userSpeechEnded) })
        #expect(await spinUntil { clock.activeWaiterCount >= 1 })

        clock.advance(by: 1.25)
        // 等待 playFiller 执行完毕（返回 nil）
        #expect(await spinUntil { events.events.contains(.assistantSpeechStarted) })

        // 随后云端实质回答到达并播完
        clock.advance(by: 0.25)
        session.emit(.textDelta("<emo:happy>实质回答来啦！"))
        session.emit(.responseDone)
        #expect(await spinUntil { events.events.contains(.assistantSpeechEnded) })

        let snapshot = await engine.currentDiagnostics()
        let turn = try #require(snapshot.recentTurns.last)
        #expect(turn.fillerPhraseID == nil)
        #expect(turn.metrics.fillerTriggeredAt == nil)
        #expect(turn.metrics.fillerEndedAt == nil)
        #expect(turn.metrics.fillerHandoffLatency == nil)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.fillerHandoffMetricKey) == 0)

        await engine.stop()
    }
}

// MARK: - 008 US3 诊断节流（D8）

private final class DiagnosticsRecorder: @unchecked Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [ConversationDiagnosticsSnapshot]())

    func append(_ snapshot: ConversationDiagnosticsSnapshot) {
        storage.withLock { $0.append(snapshot) }
    }

    var snapshots: [ConversationDiagnosticsSnapshot] {
        storage.withLock { $0 }
    }

    var count: Int {
        storage.withLock { $0.count }
    }
}

private func startDiagnosticsRecorder(
    engine: RealtimeTextConversationEngine,
    recorder: DiagnosticsRecorder
) -> Task<Void, Never> {
    Task {
        for await snapshot in engine.diagnostics {
            recorder.append(snapshot)
        }
    }
}

@Suite("008 US3 诊断节流（D8）")
struct RealtimeTextEngineDiagnosticsThrottleTests {
    @Test("连续 50 块静音音频（1.0 s）诊断流发射次数严格 ≤ 10 且 ≥ 9")
    func continuousSilenceChunksThrottledToAtMost10Hz() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let diagRecorder = DiagnosticsRecorder()
        let diagTask = startDiagnosticsRecorder(engine: engine, recorder: diagRecorder)
        defer { diagTask.cancel() }

        try await startStandardEngine(engine: engine)
        #expect(await spinUntil { diagRecorder.snapshots.last?.connectionState == .connected })

        let baselineCount = diagRecorder.count
        var processed = await engine.processedInputChunkCount()

        // 连续 50 块 20 ms 静音（总计 1.0 s），每块同步推进假时钟 0.02 s
        for _ in 0..<50 {
            clock.advance(by: 0.02)
            audioIO.emitInput(makeSilenceChunk(duration: 0.02))
            processed += 1
            let target = processed
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= target })
            for _ in 0..<5 { await Task.yield() }
        }

        let emittedDuringSilence = diagRecorder.count - baselineCount
        #expect(emittedDuringSilence <= 10, "1.0 s 连续静音块诊断发布应 ≤ 10 次，实际 \(emittedDuringSilence)")
        #expect(emittedDuringSilence >= 9, "1.0 s 连续静音块诊断发布应 ≥ 9 次（非静默），实际 \(emittedDuringSilence)")

        await engine.stop()
    }

    @Test("连续语音上传：闸门打开瞬间零延迟发布，随后 0.6 s 持续 .forward 增量 ≤ 7")
    func continuousSpeechOpenImmediateAndForwardThrottled() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let diagRecorder = DiagnosticsRecorder()
        let diagTask = startDiagnosticsRecorder(engine: engine, recorder: diagRecorder)
        defer { diagTask.cancel() }

        try await startStandardEngine(engine: engine)
        #expect(await spinUntil { diagRecorder.snapshots.last?.connectionState == .connected })

        var processed = await engine.processedInputChunkCount()

        // 推进 0.12 s 喂 1 块静音刷新节流基线，确保随后闸门打开发生在 < 0.1 s 窗口内
        let countBeforeSilence = diagRecorder.count
        clock.advance(by: 0.12)
        audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        processed += 1
        let afterSilence = processed
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= afterSilence })
        #expect(await spinUntil { diagRecorder.count > countBeforeSilence })

        // EnergyVoiceGate 默认触发需连续 120 ms（6 块 20 ms 人声）；
        // 在总计仅 0.02 s 的窗口内喂完前 5 块（每块推进 0.002 s）+ 第 6 块推进 0.01 s → 总推进 0.02 s < 0.1 s
        for i in 0..<5 {
            clock.advance(by: 0.002)
            audioIO.emitInput(makeSineChunk(dbfs: -18, duration: 0.02, hostTime: UInt64(100 + i)))
            processed += 1
            let target = processed
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= target })
        }

        // 第 6 块打开闸门：此时距上次静音发布仅 0.02 s（远小于 0.1 s），必须立即收到 .open / .listening 快照
        clock.advance(by: 0.01)
        audioIO.emitInput(makeSineChunk(dbfs: -18, duration: 0.02, hostTime: 105))
        processed += 1
        let openTarget = processed
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= openTarget })

        let openedImmediate = await spinUntil {
            guard let last = diagRecorder.snapshots.last else { return false }
            return last.gateState.isUploading && last.turnPhase == .listening
        }
        #expect(openedImmediate)

        let countAfterOpen = diagRecorder.count

        // 随后连续 30 块 20 ms 语音（0.6 s）处于 .forward 上传期，增量必须 ≤ 7
        for i in 0..<30 {
            clock.advance(by: 0.02)
            audioIO.emitInput(makeSineChunk(dbfs: -18, duration: 0.02, hostTime: UInt64(200 + i)))
            processed += 1
            let target = processed
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= target })
            for _ in 0..<5 { await Task.yield() }
        }

        let forwardDelta = diagRecorder.count - countAfterOpen
        #expect(forwardDelta <= 7, "0.6 s 连续 .forward 上传诊断增量应 ≤ 7，实际 \(forwardDelta)")
        #expect(forwardDelta >= 5, "0.6 s 连续 .forward 上传诊断增量应 ≥ 5（非静默），实际 \(forwardDelta)")

        await engine.stop()
    }

    @Test("100 ms 节流窗内关键状态切变零延迟发布：闸门关闭、thinking/speaking/idle、断连、muted 与 paused")
    func criticalStateTransitionsBypassThrottleImmediately() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(20), clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession(suspendsConnect: true)
        let factory = SessionFactoryBox(sessions: [session1, session2])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let diagRecorder = DiagnosticsRecorder()
        let diagTask = startDiagnosticsRecorder(engine: engine, recorder: diagRecorder)
        defer { diagTask.cancel() }

        try await startStandardEngine(engine: engine)
        #expect(await spinUntil { diagRecorder.snapshots.last?.connectionState == .connected })

        var processed = await engine.processedInputChunkCount()

        // 1. 开口触发 .open / .listening（0.02 s 内）
        let beforeOpen = diagRecorder.count
        for i in 0..<6 {
            clock.advance(by: 0.003)
            audioIO.emitInput(makeSineChunk(dbfs: -18, duration: 0.02, hostTime: UInt64(300 + i)))
            processed += 1
            let target = processed
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= target })
        }
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeOpen).contains {
                $0.gateState.isUploading && $0.turnPhase == .listening
            }
        })

        // 2. 连续 40 块静音关闭闸门进入 .thinking（尾块距上次节流发布仅推进 0.02 s）
        for _ in 0..<39 {
            clock.advance(by: 0.001)
            audioIO.emitInput(makeSilenceChunk(duration: 0.02))
            processed += 1
            let target = processed
            #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= target })
        }
        let beforeClose = diagRecorder.count
        clock.advance(by: 0.02)
        audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        processed += 1
        let closeTarget = processed
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= closeTarget })

        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeClose).contains {
                if case .closed = $0.gateState, $0.turnPhase == .thinking { return true }
                return false
            }
        })

        // 3. 仅前进 0.02 s 后云端返回短文本触发 TTS → 立即发布 .speaking
        let beforeSpeaking = diagRecorder.count
        clock.advance(by: 0.02)
        session1.emit(.textDelta("<emo:happy>好！"))
        session1.emit(.responseDone)
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeSpeaking).contains { $0.turnPhase == .speaking }
        })

        // 4. 等待音频入队且 FakeAudioIO 已在假时钟注册 20 ms 睡眠 waiter，再推进 0.02 s（< 0.1 s）→ 立即发布 .idle
        let playbackTarget = clock.nowSeconds + 0.02
        #expect(await spinUntil {
            audioIO.enqueuedItems.count >= 1
                && clock.hasWaiter(near: playbackTarget, tolerance: 0.005)
        })
        let beforeIdle = diagRecorder.count
        clock.advance(by: 0.02)
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeIdle).contains { $0.turnPhase == .idle }
        })

        // 5. 仅前进 0.02 s 后在真实活跃已连接会话上触发断连 → 立即发布 .reconnecting（或 .lost）
        let beforeDrop = diagRecorder.count
        clock.advance(by: 0.02)
        session1.finishOutput(throwing: RealtimeError.network(underlying: "simulated drop"))
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeDrop).contains { snapshot in
                if case .reconnecting = snapshot.connectionState { return true }
                if case .lost = snapshot.connectionState { return true }
                return false
            }
        })

        // 6. 仅前进 0.02 s 后静音 → 立即发布 .muted
        let beforeMute = diagRecorder.count
        clock.advance(by: 0.02)
        engine.setMuted(true)
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeMute).contains { $0.gateState == .muted }
        })

        // 7. 仅前进 0.02 s 后解除静音并切换视线暂停 → 立即发布 .closed 与 .paused
        let beforeUnmute = diagRecorder.count
        clock.advance(by: 0.02)
        engine.setMuted(false)
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforeUnmute).contains {
                if case .closed = $0.gateState { return true }
                return false
            }
        })

        let beforePause = diagRecorder.count
        clock.advance(by: 0.02)
        engine.setGazeDecision(.paused)
        #expect(await spinUntil {
            diagRecorder.snapshots.dropFirst(beforePause).contains { $0.gateState == .paused }
        })

        await engine.stop()
    }

    @Test("兼容回归：节流抑制窗口内 currentDiagnostics() 直读最新值，stop() 后重启立即发布")
    func currentDiagnosticsUnthrottledAndRestartResetsThrottle() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let diagRecorder = DiagnosticsRecorder()
        let diagTask = startDiagnosticsRecorder(engine: engine, recorder: diagRecorder)
        defer { diagTask.cancel() }

        try await startStandardEngine(engine: engine)
        #expect(await spinUntil { diagRecorder.snapshots.last?.connectionState == .connected })

        var processed = await engine.processedInputChunkCount()

        // 推进 0.12 s 喂 1 块静音刷新节流时间戳
        let countBeforeSilence = diagRecorder.count
        clock.advance(by: 0.12)
        audioIO.emitInput(makeSilenceChunk(duration: 0.02))
        processed += 1
        let afterFirst = processed
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= afterFirst })
        #expect(await spinUntil { diagRecorder.count > countBeforeSilence })

        let silentLevel = await engine.currentDiagnostics().latestInputLevelDB
        let countBeforeSuppressed = diagRecorder.count

        // 仅推进 0.02 s（处于 0.1 s 抑制窗内）喂 1 块高能量语音（不足 6 块不开闸，关键状态不变）
        clock.advance(by: 0.02)
        audioIO.emitInput(makeSineChunk(dbfs: -15, duration: 0.02, hostTime: 500))
        processed += 1
        let afterSpeechChunk = processed
        #expect(await spinUntilAsync { await engine.processedInputChunkCount() >= afterSpeechChunk })
        for _ in 0..<10 { await Task.yield() }

        // 流发布被节流抑制，但 currentDiagnostics() 立即返回最新电平
        #expect(diagRecorder.count == countBeforeSuppressed)
        let liveSnapshot = await engine.currentDiagnostics()
        #expect(liveSnapshot.latestInputLevelDB > silentLevel + 20)

        // stop() 后不推进时钟立即重启：必须重置节流器并立即发布新连接快照
        await engine.stop()
        let countAfterStop = diagRecorder.count
        try await startStandardEngine(engine: engine)
        let restartedEmitted = await spinUntil {
            diagRecorder.count > countAfterStop && diagRecorder.snapshots.last?.connectionState == .connected
        }
        #expect(restartedEmitted)

        await engine.stop()
    }

    // MARK: - 005 C-1 / C-2 / RH-1–RH-5：命令通道与回复暂缓

    @Test("C-1/C-2: photo/photoReady/photoCancel 跨 chunk 拆分发出 assistantCommand 且不送 TTS")
    func photoCommandsEmitAcrossChunksWithoutSpeakingTag() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)

        session.emit(.textDelta("<cmd:ph"))
        session.emit(.textDelta("oto>好呀，<cmd:photo"))
        session.emit(.textDelta("Ready><cmd:photoCancel>"))
        session.emit(.responseDone)

        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(recorder.count(of: .assistantCommand(.photo)) == 1)
        #expect(recorder.count(of: .assistantCommand(.photoReady)) == 1)
        #expect(recorder.count(of: .assistantCommand(.photoCancel)) == 1)

        let spokenTexts = tts.recordedRequests.map(\.sentence)
        #expect(spokenTexts == ["好呀，"])
        #expect(!spokenTexts.joined().contains("cmd:"))

        await engine.stop()
    }

    @Test("RH-1/RH-2: holdReplies 期间阻止 TTS/AudioIO/speech 事件但保留命令与用户情绪事件")
    func holdRepliesSuppressesAudioAndSpeechEventsWhilePreservingCommands() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        engine.holdReplies()
        for _ in 0..<10 { await Task.yield() }

        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<user:happy><cmd:photoReady><emo:gentle>准备好了就拍吧。"))
        session.emit(.responseDone)

        #expect(await spinUntil { recorder.count(of: .assistantCommand(.photoReady)) == 1 })
        for _ in 0..<20 { await Task.yield() }

        // RH-1 / RH-2：音频、TTS 与 assistantSpeech* 事件全部被抑制，但命令与用户情绪照常到达
        #expect(recorder.count(of: .userEmotion(.happy)) == 1)
        #expect(recorder.count(of: .assistantSpeechStarted) == 0)
        #expect(recorder.count(of: .assistantSpeechEnded) == 0)
        #expect(tts.recordedRequests.isEmpty)
        #expect(audioIO.enqueuedItems.isEmpty)

        // releaseReplies(discardingTurnsStartedBefore: 未来时间) 全部丢弃
        engine.releaseReplies(discardingTurnsStartedBefore: clock.now.timeIntervalSince1970 + 10)
        for _ in 0..<20 { await Task.yield() }

        #expect(recorder.count(of: .assistantSpeechStarted) == 0)
        #expect(tts.recordedRequests.isEmpty)
        #expect(audioIO.enqueuedItems.isEmpty)

        await engine.stop()
    }

    @Test("RH-3/RH-4/RH-5: releaseReplies 按起始时间过滤重放且幂等，后续对话恢复正常")
    func releaseRepliesFiltersByTurnStartTimeAndIsIdempotent() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        // RH-5：未 hold 时调用 releaseReplies 安全空操作
        engine.releaseReplies(discardingTurnsStartedBefore: 0)
        for _ in 0..<10 { await Task.yield() }

        engine.holdReplies()
        for _ in 0..<10 { await Task.yield() }

        // 第一轮（t = 3000）：将被 cutoff 丢弃
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:gentle>旧轮被丢弃。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantText("旧轮被丢弃。")) == 1 })
        for _ in 0..<20 { await Task.yield() }

        // 推进时钟后第二轮（t = 3010）：应被保留重放
        clock.advance(by: 10)
        let cutoff = clock.now.timeIntervalSince1970 - 1 // 3009：早于第二轮、晚于第一轮
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 2 })
        session.emit(.textDelta("<emo:happy>新轮继续播报。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantText("新轮继续播报。")) == 1 })
        for _ in 0..<20 { await Task.yield() }

        #expect(tts.recordedRequests.isEmpty)

        // RH-3 / RH-4：释放并丢弃早于 cutoff 的旧轮，仅重放第二轮
        engine.releaseReplies(discardingTurnsStartedBefore: cutoff)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(tts.recordedRequests.map(\.sentence) == ["新轮继续播报。"])
        #expect(!audioIO.enqueuedItems.isEmpty)

        // RH-5：重复释放幂等，不重复播放
        engine.releaseReplies(discardingTurnsStartedBefore: 0)
        for _ in 0..<15 { await Task.yield() }
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)

        // 释放后正常对话恢复
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 3 })
        session.emit(.textDelta("<emo:neutral>恢复正常。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 2 })
        #expect(tts.recordedRequests.map(\.sentence) == ["新轮继续播报。", "恢复正常。"])

        await engine.stop()
    }

    @Test("RH 回归: 流式回复中途 releaseReplies 保留前半句且成对发出 assistantSpeechStarted/Ended")
    func releaseRepliesMidStreamPreservesPrefixAndCompletesSpeechLifecycle() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        engine.holdReplies()
        for _ in 0..<10 { await Task.yield() }

        let turnStartCutoff = clock.now.timeIntervalSince1970 - 1
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        session.emit(.textDelta("<emo:gentle>前半句先暂缓。"))
        #expect(await spinUntil { recorder.count(of: .assistantText("前半句先暂缓。")) == 1 })
        for _ in 0..<15 { await Task.yield() }
        #expect(tts.recordedRequests.isEmpty)

        // 流式回复尚未 responseDone 时释放暂缓，应将前半句回填进当前活跃轮并继续接后半句
        engine.releaseReplies(discardingTurnsStartedBefore: turnStartCutoff)
        for _ in 0..<15 { await Task.yield() }
        session.emit(.textDelta("后半句紧跟播出。"))
        session.emit(.responseDone)

        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)
        #expect(tts.recordedRequests.map(\.sentence) == ["前半句先暂缓。", "后半句紧跟播出。"])

        await engine.stop()
    }

    @Test("RH 回归: holdReplies 期间启动的在途轮次在 releaseReplies(.infinity) 后到达的回复静默抑制，且后续轮次正常")
    func releaseRepliesInfinitySuppressesInFlightTurnWhoseTextArrivesAfterRelease() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        engine.holdReplies()
        for _ in 0..<10 { await Task.yield() }

        // 模拟倒数/茄子期间用户喊「茄子」或背景电视人声开启在途轮次，此时云端尚未返回 textDelta
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })

        // 快门完成后调用 releaseReplies(.infinity) 解除暂缓，此时 heldTurns 为空但活跃轮次仍在途：
        // 即使云端 responseDone 尚未到达，也须立即发出一次 assistantReplyDiscarded 让情绪状态机退出 Thinking
        engine.releaseReplies(discardingTurnsStartedBefore: .infinity)
        #expect(await spinUntil { recorder.count(of: .assistantReplyDiscarded) == 1 })

        // 300ms 后该在途轮次的云端回复到达：必须静默抑制（零播报、零 TTS、零动作），且不重复发 assistantReplyDiscarded
        session.emit(.textDelta("<emo:playful>茄子，咔嚓！<act:wave>"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantText("茄子，咔嚓！")) == 1 })
        for _ in 0..<30 { await Task.yield() }

        #expect(recorder.count(of: .assistantSpeechStarted) == 0)
        #expect(recorder.count(of: .assistantSpeechEnded) == 0)
        #expect(recorder.count(of: .assistantReplyDiscarded) == 1)
        #expect(recorder.count(of: .assistantAction(.wave)) == 0)
        #expect(tts.recordedRequests.isEmpty)
        #expect(audioIO.enqueuedItems.isEmpty)

        // 拍完后用户发起的新一轮正常对话不受影响
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 2 })
        session.emit(.textDelta("<emo:happy>拍完啦，想看照片吗？"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)
        #expect(tts.recordedRequests.map(\.sentence) == ["拍完啦，想看照片吗？"])

        await engine.stop()
    }

    // MARK: - C9 倒数期云端拾音暂停与恢复

    @Test("C9: setCloudVoiceSuspended(true) 立即停掉停词识别、丢弃在途听写并阻止云端上传，恢复后零重连立即可用")
    func cloudVoiceSuspendedStopsRecognizerDiscardsListeningAndRestoresCleanly() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer
        )
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        engine.setUserLookingAtScreen(true)

        // 先发起一段未说完的用户语音，确保 voiceGate 已打开且 listeningMuteCheck 停词窗口已启动
        for index in 0..<6 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        #expect(await spinUntil {
            recorder.count(of: .userSpeechStarted) == 1 && stopRecognizer.startListeningCount >= 1
        })
        let sentBeforeSuspend = session.sentChunkCount
        let startsBeforeSuspend = stopRecognizer.startListeningCount

        // 模拟进入拍照倒数：暂停云端拾音与引擎侧停词识别
        await engine.setCloudVoiceSuspended(true)
        #expect(await spinUntil { recorder.count(of: .assistantReplyDiscarded) == 1 })
        #expect(stopRecognizer.stopListeningCount >= 1)
        #expect(await stopRecognizer.status == .idle)
        #expect(session.clearCount >= 1)
        #expect(session.closeCount == 0)
        #expect(session.connectCount == 1)
        let suspendedDiag = await engine.currentDiagnostics()
        #expect(suspendedDiag.isCloudVoiceSuspended == true)

        // 暂停期间持续灌入人声（模拟倒数期用户喊「等一下」或电视声）：不上传云端、不再启动引擎侧停词识别
        for index in 10..<20 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(session.sentChunkCount == sentBeforeSuspend)
        #expect(stopRecognizer.startListeningCount == startsBeforeSuspend)
        #expect(recorder.count(of: .userSpeechStarted) == 1)

        // 退出倒数恢复云端拾音：零重连直接恢复正常对话
        await engine.setCloudVoiceSuspended(false)
        let resumedDiag = await engine.currentDiagnostics()
        #expect(resumedDiag.isCloudVoiceSuspended == false)
        #expect(session.connectCount == 1)

        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })
        session.emit(.textDelta("<emo:happy>恢复啦！"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(tts.recordedRequests.map(\.sentence) == ["恢复啦！"])

        await engine.stop()
    }

    @Test("C9: setCloudVoiceSuspended(true) 期间晚到的云端 <cmd:photo_cancel> 不向外派发")
    func cloudVoiceSuspendedSuppressesLateCloudPhotoCommand() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })

        // 进入倒数挂起态后，上一轮迟到的云端 <cmd:photoCancel> 不得向外触发直接取消
        await engine.setCloudVoiceSuspended(true)
        session.emit(.textDelta("<cmd:photoCancel><emo:gentle>好的，不拍了。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(recorder.count(of: .assistantCommand(.photoCancel)) == 0)

        // 恢复后新轮次的云端命令正常派发
        await engine.setCloudVoiceSuspended(false)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 2 })
        session.emit(.textDelta("<cmd:photoReady><emo:happy>好，准备拍啦。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantCommand(.photoReady)) == 1 })

        await engine.stop()
    }

    // MARK: - 方案 1A 注视期 ARKit 口型门控

    @Test("方案 1A: 注视且口型静止时拦截声学开闸，张嘴后正常开闸并在 0.45s 宽限期内保持，超时后重新拦截")
    func mouthVoiceGateBlocksLookingSilentAudioAndAllowsSpeakingWithGrace() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        engine.setUserLookingAtScreen(true)
        await engine.setUserMouthSpeakingForTesting(false)

        // 电视人声持续输入，但用户注视屏幕且未张嘴：零上传、不开闸
        for index in 0..<10 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(session.sentChunkCount == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        let blockedDiag = await engine.currentDiagnostics()
        #expect(blockedDiag.isMouthVoiceGateEnabled == true)
        #expect(blockedDiag.isUserMouthSpeaking == false)

        // 用户张嘴持续说话 2.0s 后闭嘴（上游去重只上报一次 true 与一次 false），
        // 在 0.45s 宽限期内（+0.20s）仍应允许开闸并正常完成一轮上传
        await engine.setUserMouthSpeakingForTesting(true)
        clock.advance(by: 2.0)
        await engine.setUserMouthSpeakingForTesting(false)
        clock.advance(by: 0.20)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })
        #expect(session.sentChunkCount > 0)

        // 超过 0.45s 宽限期后且口型仍为 false：电视人声再次被拦截
        clock.advance(by: 0.60)
        let sentBeforeSecondBlock = session.sentChunkCount
        for index in 20..<30 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(session.sentChunkCount == sentBeforeSecondBlock)
        #expect(recorder.count(of: .userSpeechStarted) == 1)

        await engine.stop()
    }

    @Test("方案 1A: 播报期间注视且口型静止不触发 1a 声学打断，张嘴后正常触发 1a 打断")
    func mouthVoiceGateBlocksPlayback1aBargeInWhenLookingAndSilent() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 250, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)

        // 先正常发起一轮对话并进入播报态
        await engine.setUserMouthSpeakingForTesting(true)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })
        session.emit(.textDelta("<emo:happy>这是一段用来测试注视期防电视声误打断的长回复句子。"))
        session.emit(.responseDone)
        #expect(await spinUntil {
            recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty
        })

        // 超过 0.45s 宽限期且用户闭嘴看着屏幕：连续 15 × 20ms = 300ms 电视强人声不得触发 1a 打断
        await engine.setUserMouthSpeakingForTesting(false)
        clock.advance(by: 0.60)
        for index in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(1000 + index)))
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 0)

        // 用户张嘴插话（15 × 20ms = 300ms >= 250ms）：立即触发 1a 打断
        await engine.setUserMouthSpeakingForTesting(true)
        for index in 0..<15 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(2000 + index)))
        }
        #expect(await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
        })

        await engine.stop()
    }

    @Test("方案 1A: 口型状态为 nil（未注视/无 ARKit）回退纯声学，且 Debug 开关关闭时放行")
    func mouthVoiceGateFallsBackOnNilAndRespectsToggleOff() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock)
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await startStandardEngine(engine: engine)
        await engine.setUserMouthSpeakingForTesting(false)

        // 先确认口型门控生效
        for index in 0..<8 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        for _ in 0..<15 { await Task.yield() }
        #expect(session.sentChunkCount == 0)

        // 切为 nil（用户转头/遮挡/无 ARKit 系数）：自动回退纯声学闸门
        await engine.setUserMouthSpeakingForTesting(nil)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })

        // 重新置口型为 false，但通过 Debug 开关关闭口型门控：应放行声学开闸
        await engine.setUserMouthSpeakingForTesting(false)
        await engine.setMouthVoiceGateEnabled(false)
        let diag = await engine.currentDiagnostics()
        #expect(diag.isMouthVoiceGateEnabled == false)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 2 })

        await engine.stop()
    }

    @Test("OfflineConversationEngine 透传云端暂停与口型门控接口")
    func offlineEngineForwardsCloudSuspensionAndMouthGate() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let offlineEngine = OfflineConversationEngine(
            audioIO: audioIO,
            sessionFactory: { try factory.makeSession() },
            ttsProvider: tts,
            clock: clock,
            offline: OfflineConversationDependencies(
                paths: {
                    let (stream, continuation) = AsyncStream.makeStream(of: ConversationNetworkPath.self)
                    continuation.yield(ConversationNetworkPath(reachable: true, interfaces: ["en0"]))
                    return stream
                }
            )
        )
        try await offlineEngine.start(context: SessionContext(persona: makePersona()))

        await offlineEngine.setCloudVoiceSuspended(true)
        await offlineEngine.setMouthVoiceGateEnabled(false)
        offlineEngine.setUserMouthSpeaking(false)
        var forwarded = false
        for _ in 0..<40 {
            let diag = await offlineEngine.currentDiagnostics()
            if diag.isCloudVoiceSuspended == true
                && diag.isMouthVoiceGateEnabled == false
                && diag.isUserMouthSpeaking == false {
                forwarded = true
                break
            }
            await Task.yield()
        }
        #expect(forwarded)

        await offlineEngine.setCloudVoiceSuspended(false)
        let diag = await offlineEngine.currentDiagnostics()
        #expect(diag.isCloudVoiceSuspended == false)

        await offlineEngine.stop()
    }

    @Test("Issue-005: 单次 1007 丢弃被拦截轮次、保留记忆重连，并在下一轮正常回复后自愈诊断错误")
    func contentFilter1007DiscardsFlaggedTurnReconnectsAndSelfHealsDiagnostics() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let recorded = RecordedEvents()
        let refreshCount = OSAllocatedUnfairLock(initialState: 0)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            recorded: recorded,
            refresh: { _ in
                refreshCount.withLock { $0 += 1 }
                return "refreshed-memory-context"
            }
        )
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await engine.start(context: SessionContext(persona: makePersona(), extraInstructions: "initial-memory-context"))
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { session1.finishUserTurnCount == 1 })

        session1.emit(.userTranscript("flagged turn text", isFinal: true))
        session1.emit(.textDelta("partial reply before filter"))
        #expect(await spinUntil { recorder.count(of: .userSpeechEnded) == 1 })

        let sleepsBefore1 = clock.sleepRequests.count
        session1.finishOutput(throwing: RealtimeError.contentFiltered(reason: "Input data may contain inappropriate content."))
        #expect(await spinUntil { clock.sleepRequests.count > sleepsBefore1 })
        clock.advance(by: 0.5)
        #expect(await spinUntil { session2.connectCount == 1 && recorder.count(of: .connectionStateChanged(.connected)) >= 2 })

        // 第 1 道防线：被 1007 拦截的轮次不得写入记忆
        #expect(recorded.turns.isEmpty)
        // 单次 1007 尚未触发 1A 熔断，仍走正常记忆刷新
        #expect(refreshCount.withLock { $0 } == 1)
        #expect(session2.instructions.first?.contains("refreshed-memory-context") == true)
        // 重连刚完成时诊断错误仍可见，方便排障
        let diagAfterReconnect = await engine.currentDiagnostics()
        #expect(diagAfterReconnect.lastErrorMessage?.contains("contentFiltered") == true)

        // 下一轮正常云端回复完成后，2A 自动清空 lastErrorMessage
        let speechEndedBeforeCleanTurn = recorder.count(of: .assistantSpeechEnded)
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { session2.finishUserTurnCount == 1 })
        session2.emit(.userTranscript("clean followup", isFinal: true))
        session2.emit(.textDelta("你好呀。"))
        session2.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) > speechEndedBeforeCleanTurn })

        #expect(await spinUntil { recorded.turns.count == 1 })
        #expect(recorded.turns.first?.userText == "clean followup")
        let diagAfterCleanTurn = await engine.currentDiagnostics()
        #expect(diagAfterCleanTurn.lastErrorMessage == nil)

        await engine.stop()
    }

    @Test("Issue-005: 连续 2 次 1007 触发 1A 熔断降级纯人设，正常轮次后重置计数")
    func consecutiveContentFilter1007TripsCircuitBreakerToPurePersonaAndResetsAfterCleanTurn() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession()
        let session3 = ControlledRealtimeSession()
        let session4 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2, session3, session4])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let recorded = RecordedEvents()
        let refreshCount = OSAllocatedUnfairLock(initialState: 0)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            recorded: recorded,
            refresh: { _ in
                refreshCount.withLock { $0 += 1 }
                return "suspect-memory-block"
            }
        )
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await engine.start(context: SessionContext(persona: makePersona(), extraInstructions: "suspect-memory-block"))
        #expect(session1.instructions.first?.contains("suspect-memory-block") == true)

        // 第 1 次 1007：正常记忆重连
        let sleepsBefore1 = clock.sleepRequests.count
        session1.finishOutput(throwing: RealtimeError.contentFiltered(reason: "Output data may contain inappropriate content."))
        #expect(await spinUntil { clock.sleepRequests.count > sleepsBefore1 })
        clock.advance(by: 0.5)
        #expect(await spinUntil { session2.connectCount == 1 && recorder.count(of: .connectionStateChanged(.connected)) >= 2 })
        #expect(refreshCount.withLock { $0 } == 1)
        #expect(session2.instructions.first?.contains("suspect-memory-block") == true)

        // 第 2 次连续 1007：触发 1A 熔断，跳过记忆刷新，纯人设重连
        let sleepsBefore2 = clock.sleepRequests.count
        session2.finishOutput(throwing: RealtimeError.contentFiltered(reason: "Input data may contain inappropriate content."))
        #expect(await spinUntil { clock.sleepRequests.count > sleepsBefore2 })
        clock.advance(by: 0.5)
        #expect(await spinUntil { session3.connectCount == 1 && recorder.count(of: .connectionStateChanged(.connected)) >= 3 })
        #expect(refreshCount.withLock { $0 } == 1)
        #expect(session3.instructions.first?.contains("suspect-memory-block") == false)

        // 在纯人设连接上完成 1 轮正常云端回复：重置连续 1007 计数并清空诊断错误
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { session3.finishUserTurnCount == 1 })
        session3.emit(.userTranscript("你好", isFinal: true))
        session3.emit(.textDelta("我在呢。"))
        session3.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect((await engine.currentDiagnostics()).lastErrorMessage == nil)

        // 重置后再次遇到单次 1007：不应立即熔断，应重新允许记忆刷新
        let sleepsBefore3 = clock.sleepRequests.count
        session3.finishOutput(throwing: RealtimeError.contentFiltered(reason: "Input data may contain inappropriate content."))
        #expect(await spinUntil { clock.sleepRequests.count > sleepsBefore3 })
        clock.advance(by: 0.5)
        #expect(await spinUntil { session4.connectCount == 1 && recorder.count(of: .connectionStateChanged(.connected)) >= 4 })
        #expect(refreshCount.withLock { $0 } == 2)
        #expect(session4.instructions.first?.contains("suspect-memory-block") == true)

        await engine.stop()
    }

    @Test("Issue-005: 建连阶段返回 1007 时下一次重试立即剥离 extraInstructions 恢复连接")
    func connectTimeContentFilter1007StripsExtraInstructionsOnNextRetry() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session1 = ControlledRealtimeSession()
        let session2 = ControlledRealtimeSession(
            connectError: RealtimeError.contentFiltered(reason: "Input data may contain inappropriate content.")
        )
        let session3 = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session1, session2, session3])
        let tts = FakeTTSProvider(millisecondsPerCharacter: 5, clock: clock)
        let engine = makeEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            reconnectDelays: [.milliseconds(200), .milliseconds(400)]
        )
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }

        try await engine.start(context: SessionContext(persona: makePersona(), extraInstructions: "connect-suspect-memory"))
        #expect(session1.instructions.first?.contains("connect-suspect-memory") == true)

        // 普通断线触发重连；第 1 次重连建连返回 1007；第 2 次重试应自动降级为纯人设并建连成功
        session1.finishOutput(throwing: RealtimeError.network(underlying: "temporary drop"))
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.2) < 1e-9 } })
        clock.advance(by: 0.2)
        #expect(await spinUntil { session2.connectCount == 1 })
        #expect(session2.instructions.first?.contains("connect-suspect-memory") == true)

        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.4) < 1e-9 } })
        clock.advance(by: 0.4)
        #expect(await spinUntil { session3.connectCount == 1 && recorder.count(of: .connectionStateChanged(.connected)) >= 2 })
        #expect(session3.instructions.first?.contains("connect-suspect-memory") == false)
        #expect((await engine.currentDiagnostics()).connectionState == .connected)

        await engine.stop()
    }
}
