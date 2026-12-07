import Foundation
import os
import Testing
@testable import MMConversation
import MMAudio
import MMCore

private struct GreetingTestFailure: Error, Sendable {}

private final class GreetingControlledSession: RealtimeTextSession, @unchecked Sendable {
    private struct State {
        var connected = false
        var outputContinuation: AsyncThrowingStream<RealtimeOutput, Error>.Continuation?
        var connectWaiters: [CheckedContinuation<Void, Never>] = []
        var sentCount = 0
        var finishCount = 0
        var instructionsUpdates: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let output: AsyncThrowingStream<RealtimeOutput, Error>

    init() {
        let pair = AsyncThrowingStream<RealtimeOutput, Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        output = pair.0
        state.withLock { $0.outputContinuation = pair.1 }
    }

    func connect(instructions: String) async throws {
        let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
            s.connected = true
            let waiters = s.connectWaiters
            s.connectWaiters.removeAll()
            return waiters
        }
        for waiter in waiters { waiter.resume() }
    }

    func waitUntilConnected() async {
        await withCheckedContinuation { continuation in
            let resumeNow = state.withLock { s -> Bool in
                if s.connected { return true }
                s.connectWaiters.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
    }

    func send(_ audio: AudioChunk) async throws {
        state.withLock { $0.sentCount += 1 }
    }

    func finishUserTurn() async throws {
        state.withLock { $0.finishCount += 1 }
    }

    func cancelResponse() async {}
    func clearInputBuffer() async {}

    func updateInstructions(_ instructions: String) async throws {
        state.withLock { $0.instructionsUpdates.append(instructions) }
    }

    var sentCount: Int { state.withLock { $0.sentCount } }
    var finishCount: Int { state.withLock { $0.finishCount } }
    var instructionsUpdates: [String] { state.withLock { $0.instructionsUpdates } }

    func close() async {
        state.withLock { s in
            s.connected = false
            s.outputContinuation?.finish()
        }
    }
}


// MARK: - 009 自备确定性测试夹具（与既有 harness 等效复制，保持文件级私有边界）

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
    maxIterations: Int = 2_000,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    // Swift Testing 并行执行时，纯 yield 自旋可能饿死刚派生的引擎任务；
    // 1ms 协作睡眠换来确定性调度，上限仍只有约 2 秒。
    for _ in 0..<maxIterations {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

private func spinUntilAsync(
    maxIterations: Int = 2_000,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    for _ in 0..<maxIterations {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 1_000_000)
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

/// 停口令识别器测试夹具：在 stopListening 内挂起，确定性暴露 actor reentrant teardown 窗口。
private final class GreetingStopSuspendingPhraseRecognizer: StopPhraseRecognizer, @unchecked Sendable {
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
        matches = pair.0
        continuation = pair.1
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

    func emitMatch(matchedPhrase: String = "停一下", transcript: String = "停一下", detectedAt: TimeInterval) {
        continuation.yield(StopPhraseMatch(
            matchedPhrase: matchedPhrase,
            transcript: transcript,
            isFinal: false,
            detectedAt: detectedAt
        ))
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

private func makeGreetingHarnessEngine(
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

@Suite("009 Greeting Engine")
struct GreetingEngineTests {
    private func makePersona() -> Persona {
        Persona(name: "测试伙伴", description: "温柔简洁", addressUserAs: "朋友", rules: ["只输出测试文字"])
    }

    private func makeEngine(
        store: InMemoryGreetingStateStore,
        tts: FakeTTSProvider,
        playbackDelay: Duration = .zero
    ) -> (RealtimeTextConversationEngine, GreetingControlledSession, FakeAudioIO) {
        let session = GreetingControlledSession()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: playbackDelay)
        let engine = RealtimeTextConversationEngine(
            audioIO: audioIO,
            sessionFactory: { session },
            ttsProvider: tts,
            clock: SystemClock(),
            config: RealtimeTextConversationEngineConfig(),
            greetingStateStore: store
        )
        return (engine, session, audioIO)
    }

    private func waitForArchivedTurn(engine: RealtimeTextConversationEngine) async -> ConversationDiagnosticsSnapshot {
        for _ in 0..<400 {
            let snapshot = await engine.currentDiagnostics()
            if !snapshot.recentTurns.isEmpty, snapshot.turnPhase == .idle { return snapshot }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return await engine.currentDiagnostics()
    }

    @Test func firstSetupPlaysExactThreeSentencesProtectedAndPersistsConsumption() async throws {
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 20)
        let (engine, session, audioIO) = makeEngine(store: store, tts: tts)
        try await engine.start(context: SessionContext(persona: makePersona()))

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(GreetingQuestion.defaultBank.map(\.id).contains(questionID))

        let snapshot = await waitForArchivedTurn(engine: engine)
        #expect(store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == questionID)
        #expect(tts.recordedRequests.count == 3)
        #expect(tts.recordedRequests.map(\.sentence) == [
            "你好呀，我是小瓜。",
            "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。",
            tts.recordedRequests[2].sentence,
        ])
        #expect(tts.recordedRequests.map(\.emotion) == [.happy, .gentle, .playful])
        #expect(tts.recordedRequests[0].sentence == "你好呀，我是小瓜。")
        #expect(tts.recordedRequests[1].sentence == "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。")
        #expect(GreetingQuestion.defaultBank.map(\.text).contains(tts.recordedRequests[2].sentence))

        let enqueued = audioIO.enqueuedItems
        #expect(!enqueued.isEmpty)
        #expect(enqueued.allSatisfy { $0.interruptible })
        #expect(Set(enqueued.map(\.turnID)).count == 1)

        let record = try #require(snapshot.recentTurns.first)
        #expect(record.greetingTrigger == .firstSetup)
        #expect(record.userTranscript.isEmpty)
        #expect(record.assistantText.contains("你好呀，我是小瓜。"))
        #expect(record.metrics.playbackStoppedAt == nil)
        #expect(record.metrics.firstAudioChunkAt == nil)
        #expect(snapshot.lastGreetingTrigger == .firstSetup)
        #expect(snapshot.lastGreetingQuestionID == questionID)
        #expect(snapshot.greetingContextSyncStatus == .synced)
        #expect(snapshot.turnPhase == .idle)
        #expect(session.finishCount == 0)
        #expect(session.instructionsUpdates.count == 1)
        #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
        #expect(session.instructionsUpdates[0].contains(questionID))
        await engine.stop()
    }

    @Test func firstSetupSuppressesUserAudioDuringProtectedPlayback() async throws {
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 80, chunkDurationMilliseconds: 100)
        let (engine, session, audioIO) = makeEngine(store: store, tts: tts, playbackDelay: .milliseconds(250))
        let recorder = EventRecorder()
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await engine.start(context: SessionContext(persona: makePersona()))
        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }

        let beforeInputCount = await engine.processedInputChunkCount()
        let loud = AudioChunk(samples: [Int16](repeating: 8_000, count: 480), sampleRate: 16_000)
        for _ in 0..<12 { audioIO.emitInput(loud) }
        for _ in 0..<200 {
            if await engine.processedInputChunkCount() >= beforeInputCount + 12 { break }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        #expect(await engine.processedInputChunkCount() >= beforeInputCount + 12)
        #expect(session.sentCount == 0)
        #expect(session.finishCount == 0)
        _ = await waitForArchivedTurn(engine: engine)
        let snapshot = await engine.currentDiagnostics()
        #expect(snapshot.recentTurns.count == 1)
        #expect(snapshot.recentTurns.first?.greetingTrigger == .firstSetup)
        #expect(snapshot.uploadedAudioBytes == 0)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.bargeInMetricKey) == 0)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.answerMetricKey) == 0)
        #expect(snapshot.latencyRecorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(recorder.count(of: .assistantEmotion(.happy)) == 1)
        #expect(recorder.count(of: .assistantEmotion(.gentle)) == 1)
        #expect(recorder.count(of: .assistantEmotion(.playful)) == 1)
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)
        await engine.stop()
    }

    @Test func firstSentenceSynthesisFailureRejectsWithoutConsumingOrPlayingLaterLines() async throws {
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(failureRule: { sentence, _ in
            sentence.hasPrefix("你好呀") ? GreetingTestFailure() : nil
        })
        let (engine, session, audioIO) = makeEngine(store: store, tts: tts)
        try await engine.start(context: SessionContext(persona: makePersona()))

        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.synthesisUnavailable))
        _ = await waitForArchivedTurn(engine: engine)
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        // 预取是现有 D4 播放管线行为：第二句的 TTS 请求可与第一句并发启动，但第一句失败后
        // 预取结果严禁入队或发声；契约底线是第二/三句零播放入队，而不是零合成请求。
        #expect(tts.recordedRequests.count <= 2)
        #expect(audioIO.enqueuedItems.isEmpty)
        #expect(await spinUntil { session.instructionsUpdates.count >= 2 })
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
        #expect(!session.instructionsUpdates[1].contains("【固定问候上下文】"))
        let snapshot = await engine.currentDiagnostics()
        #expect(snapshot.isGreetingContextNoteActive == false)
        #expect(snapshot.lastErrorMessage != nil)
        await engine.stop()
    }

    @Test func debugPreviewDoesNotConsumeFirstGreetingState() async throws {
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, chunkDurationMilliseconds: 20)
        let (engine, _, _) = makeEngine(store: store, tts: tts)
        try await engine.start(context: SessionContext(persona: makePersona()))

        let result = await engine.performGreeting(trigger: .debugPreview)
        guard case .started = result else {
            Issue.record("Expected preview to start, got \(result)")
            await engine.stop()
            return
        }
        let snapshot = await waitForArchivedTurn(engine: engine)
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(snapshot.recentTurns.first?.greetingTrigger == .debugPreview)
        #expect(snapshot.lastGreetingTrigger == .debugPreview)
        await engine.stop()
    }

    @Test func performGreetingRejectsWhenNotStartedOrUnsupported() async throws {
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider()
        let (engine, _, _) = makeEngine(store: store, tts: tts)
        let notStartedResult = await engine.performGreeting(trigger: .firstSetup)
        #expect(notStartedResult == .rejected(.notConnected))

        let unsupportedSession = GreetingControlledSession()
        let unsupported = RealtimeTextConversationEngine(
            audioIO: FakeAudioIO(),
            sessionFactory: { unsupportedSession },
            ttsProvider: tts,
            clock: SystemClock(),
            config: RealtimeTextConversationEngineConfig()
        )
        try await unsupported.start(context: SessionContext(persona: makePersona()))
        let unsupportedResult = await unsupported.performGreeting(trigger: .debugPreview)
        #expect(unsupportedResult == .rejected(.unsupported))
        await unsupported.stop()
    }
}



private final class GreetingResultBox: @unchecked Sendable {
    private struct State {
        var result: GreetingPlaybackResult?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var result: GreetingPlaybackResult? { state.withLock { $0.result } }

    func set(_ result: GreetingPlaybackResult) {
        state.withLock { $0.result = result }
    }
}


private final class GreetingRecordingTTS: TTSProvider, @unchecked Sendable {
    private struct State {
        var sentences: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let outputFormat = AudioFormatDescription(sampleRate: 24_000)

    var recordedSentences: [String] { state.withLock { $0.sentences } }

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        state.withLock { $0.sentences.append(sentence) }
        return AsyncThrowingStream { continuation in
            continuation.yield(AudioChunk(samples: [1, 2], sampleRate: 24_000))
            continuation.finish()
        }
    }

    func cancelAll() async {}
}

private final class GreetingEmptyFirstTTS: TTSProvider, @unchecked Sendable {
    private struct State {
        var sentences: [String] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    let outputFormat = AudioFormatDescription(sampleRate: 24_000)

    var recordedSentences: [String] { state.withLock { $0.sentences } }

    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        state.withLock { $0.sentences.append(sentence) }
        if sentence.hasPrefix("你好呀") {
            return AsyncThrowingStream { continuation in
                continuation.finish()
            }
        }
        return AsyncThrowingStream { continuation in
            continuation.yield(AudioChunk(samples: [1, 2], sampleRate: 24_000))
            continuation.finish()
        }
    }

    func cancelAll() async {}
}

// MARK: - 009 §7.1 engine contract gap coverage

private struct GreetingStubLocalTranscriber: LocalTranscriber {
    func isAvailable() async -> Bool { true }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? {
        #expect(!chunks.isEmpty)
        return "你好"
    }
}

extension GreetingEngineTests {
    @Test func ackPendingRevalidationRejectsBusyTurnAndConcurrentTriggerRejectsEngineBusy() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(suspendsUpdateInstructions: true)
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(audioIO: audioIO, sessionFactory: factory, tts: tts, clock: clock, greetingStateStore: store)
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let firstTask = Task { await engine.performGreeting(trigger: .firstSetup) }
        #expect(await spinUntil { session.isUpdateInstructionsSuspended })
        #expect(session.instructionsUpdates.count == 1)

        // 同连接 ack 未完成前 greetingInFlight 已置位；第二次触发必须立即拒绝且不得再下发 update。
        let concurrent = await engine.performGreeting(trigger: .debugPreview)
        #expect(concurrent == .rejected(.engineBusy))
        #expect(session.updateInstructionsAttemptCount == 1)

        // ack  pending 期间用户普通轮已经开始；ack 返回后必须重校验并放弃伪轮/播放。
        for index in 0..<8 {
            audioIO.emitInput(makeSineChunk(hostTime: UInt64(index)))
        }
        #expect(await spinUntil { recorder.count(of: .userSpeechStarted) == 1 })
        session.releaseUpdateInstructions()
        let result = await firstTask.value

        #expect(result == .rejected(.engineBusy))
        #expect(tts.recordedRequests.isEmpty)
        #expect(audioIO.enqueuedItems.isEmpty)
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        // CX-7：ack 已成功但 PB-7 重校验失败时必须 exactly-once 清除远端 note；
        // 这不是第二次触发带来的 update（并发触发在 ack 前已被拒绝）。
        #expect(await spinUntil { session.updateInstructionsAttemptCount == 2 })
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
        #expect(!session.instructionsUpdates[1].contains("【固定问候上下文】"))
        await engine.stop()
    }

    @Test func mutedAndPausedDuringSessionCloseRejectAsMutedOrPaused() async throws {
        // muted：session.close 挂起使 actor 在“isMuted 已置位、session/connection 尚未清空”的确定性窗口内可重入。
        do {
            let clock = EngineManualClock()
            let session = ControlledRealtimeSession(suspendsClose: true)
            let store = InMemoryGreetingStateStore()
            let engine = makeGreetingHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock,
                greetingStateStore: store
            )
            try await startStandardEngine(engine: engine)
            engine.setMuted(true)
            #expect(await spinUntil { session.suspendedCloseCount == 1 })
            let result = await engine.performGreeting(trigger: .firstSetup)
            #expect(result == .rejected(.mutedOrPaused))
            #expect(session.instructionsUpdates.isEmpty)
            session.releaseClose()
            await engine.stop()
        }

        // paused：同一路径覆盖 gaze pause，不需要真实视线输入。
        do {
            let clock = EngineManualClock()
            let session = ControlledRealtimeSession(suspendsClose: true)
            let store = InMemoryGreetingStateStore()
            let engine = makeGreetingHarnessEngine(
                audioIO: FakeAudioIO(clock: clock),
                sessionFactory: SessionFactoryBox(sessions: [session]),
                tts: FakeTTSProvider(clock: clock),
                clock: clock,
                greetingStateStore: store
            )
            try await startStandardEngine(engine: engine)
            engine.setGazeDecision(.paused)
            #expect(await spinUntil { session.suspendedCloseCount == 1 })
            let result = await engine.performGreeting(trigger: .firstSetup)
            #expect(result == .rejected(.mutedOrPaused))
            #expect(session.instructionsUpdates.isEmpty)
            session.releaseClose()
            await engine.stop()
        }
    }

    @Test func offlineTransportRejectsGreetingBeforeInstructionsOrPlayback() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let store = InMemoryGreetingStateStore()
        let path = AsyncStream<ConversationNetworkPath>.makeStream()
        let deps = OfflineConversationDependencies(
            transcriber: GreetingStubLocalTranscriber(),
            tts: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
            paths: { [path] in path.stream },
            stopPhrasePreparation: .init(canPrepareWithoutPrompt: { true }, beforePrepare: nil)
        )
        let engine = OfflineConversationEngine(
            audioIO: audioIO,
            sessionFactory: { session },
            ttsProvider: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
            clock: clock,
            config: RealtimeTextConversationEngineConfig(driverID: "offline-greeting-test"),
            offline: deps,
            greetingStateStore: store
        )
        try await engine.start(context: SessionContext(persona: makePersona()))
        path.continuation.yield(.unavailable)
        let offlineReady = await spinUntilAsync {
            let diagnostics = await engine.currentDiagnostics()
            return diagnostics.offlineStatus == .voice && diagnostics.turnPhase == .idle
        }
        #expect(offlineReady)

        let enqueuedBeforeGreeting = audioIO.enqueuedItems.count
        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.offlineTransport))
        #expect(session.instructionsUpdates.isEmpty)
        #expect(audioIO.enqueuedItems.count == enqueuedBeforeGreeting)
        #expect(!store.load().hasConsumedFirstGreeting)
        await engine.stop()
    }

    @Test func greetingEventSequenceIsStrictAndMemoryMetricsAreExcluded() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let recorded = RecordedEvents()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            recorded: recorded,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })

        let events = recorder.events
        let assistantTexts = events.compactMap { event -> String? in
            if case .assistantText(let text) = event { return text }
            return nil
        }
        #expect(assistantTexts.count == 3)
        #expect(assistantTexts.first == "你好呀，我是小瓜。")
        #expect(assistantTexts.count > 1 && assistantTexts[1] == "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。")
        let expectedQuestion = try #require(GreetingQuestion.defaultBank.first { $0.id == questionID })
        #expect(assistantTexts.count > 2 && assistantTexts[2] == expectedQuestion.text)

        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(recorder.count(of: .userSpeechEnded) == 0)
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)
        #expect(!events.contains { if case .assistantCue = $0 { return true }; return false })
        #expect(!events.contains { if case .assistantCueEnded = $0 { return true }; return false })
        #expect(!events.contains { if case .assistantSpeechInterrupted = $0 { return true }; return false })
        let speechStart = try #require(events.firstIndex(of: .assistantSpeechStarted))
        let speechEnd = try #require(events.firstIndex(of: .assistantSpeechEnded))
        #expect(speechStart < speechEnd)
        let emotionSequence = events.compactMap { event -> EmotionTag? in
            if case .assistantEmotion(let emotion) = event { return emotion }
            return nil
        }
        #expect(emotionSequence == [.happy, .gentle, .playful])
        #expect(recorder.count(of: .assistantAction(.wave)) == 1)

        // 5.10：greeting 伪轮只写 DEBUG record；记忆 turn 与真实 TurnMetrics/LatencyRecorder 必须完全排除。
        #expect(recorded.turns.isEmpty)
        let diagnostics = await engine.currentDiagnostics()
        let record = try #require(diagnostics.recentTurns.first { $0.greetingTrigger == .firstSetup })
        #expect(record.metrics.userStoppedAt == nil)
        #expect(record.metrics.firstAudioChunkAt == nil)
        #expect(record.metrics.firstAudioPlayedAt == nil)
        #expect(record.metrics.playbackStoppedAt == nil)
        #expect(diagnostics.latencyRecorder.csv() == "metric,p50_ms,p90_ms,count\n")
        #expect(await engine.activePlaybackTaskCount() == 0)
        #expect(audioIO.playbackWaiterCount == 0)
        await engine.stop()
    }


    @Test func followupTurnClearsGreetingContextAndSendsBestEffortClearUpdate() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let reconnected = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session, reconnected])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive)
        #expect(session.instructionsUpdates.count == 1)
        let greetingInstructions = try #require(session.instructionsUpdates.first)
        #expect(greetingInstructions.contains("【固定问候上下文】"))
        #expect(greetingInstructions.contains(questionID))

        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        // finishUserTurn 在 userSpeechEnded 之后异步收尾；必须等计数本身，不能把事件顺序当同步屏障。
        #expect(await spinUntil { session.finishUserTurnCount == 1 })
        // 用户轮 end/commit 还不是助手后续回应 finalize；clear update 不得提前发生。
        for _ in 0..<50 { await Task.yield() }
        #expect(session.instructionsUpdates.count == 1)

        session.emit(.userTranscript("我想聊天", isFinal: true))
        session.emit(.textDelta("好呀，我们继续聊。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 2 })
        #expect(await spinUntil { session.instructionsUpdates.count >= 2 })
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive == false)

        let clearInstructions = try #require(session.instructionsUpdates.last)
        #expect(clearInstructions.contains("测试伙伴"))
        #expect(!clearInstructions.contains("【固定问候上下文】"))
        #expect(!clearInstructions.contains(questionID))

        // note complete 后的普通重连同样不得复活 suffix。
        session.finishOutput(throwing: RealtimeError.network(underlying: "temporary after followup"))
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 } })
        clock.advance(by: 0.5)
        #expect(await spinUntil { reconnected.connectCount == 1 })
        let reconnectInstructions = try #require(reconnected.instructions.first)
        #expect(!reconnectInstructions.contains("【固定问候上下文】"))
        #expect(!reconnectInstructions.contains(questionID))
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive == false)
        await engine.stop()
    }


    @Test func reconnectBeforeFirstFollowupKeepsGreetingContextInConnectInstructions() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let first = ControlledRealtimeSession()
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive)

        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary greeting reconnect"))
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 } })
        clock.advance(by: 0.5)
        #expect(await spinUntil { second.connectCount == 1 })

        let reconnectedInstructions = try #require(second.instructions.first)
        #expect(reconnectedInstructions.contains("测试伙伴"))
        #expect(reconnectedInstructions.contains("【固定问候上下文】"))
        #expect(reconnectedInstructions.contains(questionID))
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive)
        await engine.stop()
    }


    @Test func userRequestGreetingUsesStandardInterruptiblePlaybackAndAllows1aBargeIn() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(true)

        let result = await engine.performGreeting(trigger: .userRequest)
        guard case .started = result else {
            Issue.record("Expected userRequest greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty })
        #expect(audioIO.enqueuedItems.allSatisfy { $0.interruptible })

        // 与 003 普通助手轮相同的 1a 控制组：注视中连续强人声必须打断 userRequest greeting。
        for index in 0..<13 {
            audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(5000 + index)))
        }
        #expect(await spinUntil {
            recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                && recorder.count(of: .userSpeechStarted) == 1
        })
        #expect(session.cancelCount >= 1)
        #expect(session.clearCount >= 1)
        #expect(audioIO.flushCount >= 1)
        #expect(store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID != nil)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.bargeInMetricKey) == 1)
        let bargeInSamples = diagnostics.latencyRecorder.samples(for: TurnMetrics.bargeInMetricKey)
        #expect(bargeInSamples.count == 1)
        #expect(bargeInSamples.allSatisfy { $0.isFinite && $0 >= 0 })
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.answerMetricKey) == 0)
        #expect(diagnostics.latencyRecorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        await engine.stop()
    }

    @Test(arguments: [GreetingTrigger.debugPreview, .userRequest])
    func validCurrentWindow1bStopPhraseCancelsInterruptibleGreeting(trigger: GreetingTrigger) async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(false)

        let result = await engine.performGreeting(trigger: trigger)
        guard case .started = result else {
            Issue.record("Expected \(trigger) greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty })

        audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: 61_000))
        #expect(await spinUntilAsync {
            await engine.currentDiagnostics().onDeviceListeningMode == .playbackStopPhrase
        })

        stopRecognizer.emitTranscript("好了别说了", isFinal: false)
        #expect(await spinUntil {
            recorder.count(of: .assistantSpeechEnded) == 1
                && recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        })
        #expect(recorder.count(of: .userSpeechStarted) == 0)
        #expect(audioIO.flushCount >= 1)
        #expect(stopRecognizer.stopListeningCount >= 1)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.lastMatchedStopPhrase == "别说了")
        #expect(diagnostics.recentTurns.contains { $0.bargeInTrigger == .stopPhrase("别说了") })
        await engine.stop()
    }

    @Test func stalePlayback1bMatchCannotCancelNextGreetingBeforeValidCurrentWindowMatch() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(false)

        let first = await engine.performGreetingDebugPreview(questionID: "question.joke")
        guard case .started = first else {
            Issue.record("Expected first directed preview to start, got \(first)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })
        #expect(await engine.openPlaybackStopPhraseWindowForTesting())
        stopRecognizer.emitTranscript("好了别说了", isFinal: false)
        let firstDetectedAt = clock.nowSeconds
        #expect(await spinUntil { recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1 })
        #expect(await spinUntilAsync {
            let diagnostics = await engine.currentDiagnostics()
            let playbackTaskCount = await engine.activePlaybackTaskCount()
            return diagnostics.turnPhase == .idle && playbackTaskCount == 0
        })

        // 明确推进时钟，构造“检测时间属于上一播放窗口、消费时已落入下一窗口”的过期命中。
        clock.advance(by: 2.0)
        let second = await engine.performGreetingDebugPreview(questionID: "question.today")
        guard case .started = second else {
            Issue.record("Expected second directed preview to start, got \(second)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 2 })
        #expect(await engine.openPlaybackStopPhraseWindowForTesting())

        // 两条命中同步入队且流消费串行：当合法当前窗口命中被处理时，前面的过期命中必然已被消费。
        stopRecognizer.emitMatch(StopPhraseMatch(
            matchedPhrase: "别说了",
            transcript: "旧窗口过期命中",
            isFinal: false,
            detectedAt: firstDetectedAt
        ))
        stopRecognizer.emitTranscript("停一下", isFinal: false)

        #expect(await spinUntil { recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 2 })
        #expect(recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 2)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.recentTurns.filter { $0.bargeInTrigger == .stopPhrase("别说了") }.count == 1)
        #expect(diagnostics.recentTurns.filter { $0.bargeInTrigger == .stopPhrase("停一下") }.count == 1)
        await engine.stop()
    }

    @Test func repeatedPreviewValid1bStopCycleStartsNextPreviewAndReturnsIdle() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = FakeStopPhraseRecognizer(preparedStatus: .idle, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(false)

        func startPreview(_ questionID: String) async -> GreetingPlaybackResult {
            await engine.performGreetingDebugPreview(questionID: questionID)
        }

        func openCurrentPlayback1bWindow() async -> Bool {
            await engine.openPlaybackStopPhraseWindowForTesting()
        }

        func stopCurrentPreviewWithValidMatch(expectedInterruptionCount: Int) async -> Bool {
            stopRecognizer.emitTranscript("停一下", isFinal: false)
            guard await spinUntil({
                recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == expectedInterruptionCount
            }) else { return false }
            return await spinUntilAsync {
                let diagnostics = await engine.currentDiagnostics()
                let playbackTaskCount = await engine.activePlaybackTaskCount()
                return diagnostics.turnPhase == .idle && playbackTaskCount == 0
            }
        }

        var result = await startPreview("question.joke")
        #expect(result == .started(questionID: "question.joke"))
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })

        // 三个完整“当前预览 → 当前窗口合法 1b → 下一次预览 started”循环。
        for cycle in 1...3 {
            #expect(await openCurrentPlayback1bWindow())
            #expect(await stopCurrentPreviewWithValidMatch(expectedInterruptionCount: cycle))
            clock.advance(by: 1.0)
            let nextQuestionID = cycle.isMultiple(of: 2) ? "question.joke" : "question.today"
            result = await startPreview(nextQuestionID)
            #expect(result == .started(questionID: nextQuestionID))
            #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == cycle + 1 })
        }

        // 第四段预览已证明“下一次能 started”；再用合法当前窗口命中收尾，验证最终无播放/轮次残留。
        #expect(await openCurrentPlayback1bWindow())
        #expect(await stopCurrentPreviewWithValidMatch(expectedInterruptionCount: 4))
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.turnPhase == .idle)
        #expect(diagnostics.recentTurns.filter { $0.bargeInTrigger == .stopPhrase("停一下") }.count == 4)
        #expect(await engine.activePlaybackTaskCount() == 0)
        #expect(audioIO.playbackWaiterCount == 0)
        await engine.stop()
    }

    @Test func nextGreetingWaitsForSuspended1bTeardownInsteadOfEnteringFlushWindow() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let stopRecognizer = GreetingStopSuspendingPhraseRecognizer()
        defer { stopRecognizer.releaseStop() }
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            stopPhraseRecognizer: stopRecognizer,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)
        await engine.setUserLookingAtScreenForTesting(false)

        let first = await engine.performGreetingDebugPreview(questionID: "question.joke")
        guard case .started = first else {
            Issue.record("Expected first directed preview to start, got \(first)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })
        #expect(await engine.openPlaybackStopPhraseWindowForTesting())

        stopRecognizer.emitMatch(detectedAt: clock.nowSeconds)
        #expect(await spinUntil { stopRecognizer.isStopSuspended })

        // 旧实现此时已取消旧 turn 且 playbackActive=false，但 teardown 仍挂起；
        // 新 preview 必须真实登记为 input-discard waiter，而不是靠固定 yield 次数碰巧未调度。
        let nextTask = Task { await engine.performGreetingDebugPreview(questionID: "question.today") }
        #expect(await spinUntilAsync {
            await engine.inputDiscardWaiterCountForTesting() == 1
        })
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)

        stopRecognizer.releaseStop()
        let second = await nextTask.value
        #expect(second == .started(questionID: "question.today"))
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 2 })
        for _ in 0..<50 { await Task.yield() }
        #expect(recorder.count(of: .assistantSpeechEnded) == 1)
        #expect(await engine.activePlaybackTaskCount() == 1)
        let diagnostics = await engine.currentDiagnostics()
        #expect(diagnostics.turnPhase != .idle)
        await engine.stop()
    }


    @Test func interruptBeforeFirstAudioFailsWaiterAndLeavesNoPlaybackOrClockLeaks() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 120,
            chunkDurationMilliseconds: 20,
            chunkDelay: .seconds(5),
            clock: clock
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        let greetingTask = Task { await engine.performGreeting(trigger: .firstSetup) }
        #expect(await spinUntil { tts.recordedRequests.count >= 1 })
        engine.interrupt()
        let result = await greetingTask.value

        #expect(result == .rejected(.synthesisUnavailable))
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        #expect(audioIO.enqueuedItems.isEmpty)
        #expect(await spinUntil { session.instructionsUpdates.count >= 2 })
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
        #expect(!session.instructionsUpdates[1].contains("【固定问候上下文】"))
        #expect(await spinUntilAsync { await engine.activePlaybackTaskCount() == 0 })
        #expect(audioIO.playbackWaiterCount == 0)
        #expect(await spinUntil { clock.activeWaiterCount == 0 })
        await engine.stop()
    }

    @Test func stopDuringFirstSentenceSynthesisFailsWaiterAndLeavesNoPlaybackOrClockLeaks() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 120,
            chunkDurationMilliseconds: 20,
            chunkDelay: .seconds(5),
            clock: clock
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        let greetingTask = Task { await engine.performGreeting(trigger: .firstSetup) }
        #expect(await spinUntil { tts.recordedRequests.count >= 1 })
        let stopTask = Task { await engine.stop() }
        let result = await greetingTask.value
        await stopTask.value

        #expect(result == .rejected(.synthesisUnavailable))
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        #expect(audioIO.enqueuedItems.isEmpty)
        #expect(await engine.activePlaybackTaskCount() == 0)
        #expect(audioIO.playbackWaiterCount == 0)
        #expect(await spinUntil { clock.activeWaiterCount == 0 })
    }


    @Test func secondSentenceFailureStopsBeforeThirdAndKeepsConsumedFirstGreeting() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 10,
            chunkDurationMilliseconds: 20,
            clock: clock,
            failureRule: { sentence, _ in
                sentence.hasPrefix("我住在这台手机里") ? GreetingTestFailure() : nil
            }
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected first line to start before second-line failure, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })

        // D4 只预取下一句：第二句失败必须终止本回合，第三句连 TTS 请求都不得启动。
        #expect(tts.recordedRequests.count == 2)
        #expect(tts.recordedRequests.map(\.emotion) == [.happy, .gentle])
        #expect(!audioIO.enqueuedItems.isEmpty)
        #expect(recorder.count(of: .assistantEmotion(.happy)) == 1)
        #expect(recorder.count(of: .assistantEmotion(.gentle)) == 0)
        #expect(recorder.count(of: .assistantEmotion(.playful)) == 0)
        #expect(store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == questionID)
        let diagnostics = await engine.currentDiagnostics()
        let record = try #require(diagnostics.recentTurns.first { $0.greetingTrigger == .firstSetup })
        #expect(record.skippedSentenceCount == 1)
        #expect(diagnostics.lastErrorMessage != nil)
        #expect(await engine.activePlaybackTaskCount() == 0)
        await engine.stop()
    }


    @Test func instructionUpdateFailureDoesNotBlockPlaybackAndMarksFailedStatus() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(
            updateInstructionsError: RealtimeError.server(code: "session_update_failed", message: "Bearer unit-test-secret")
        )
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started = result else {
            Issue.record("Expected playback despite session.update failure, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(store.load().hasConsumedFirstGreeting)
        let diagnostics = await engine.currentDiagnostics()
        guard case .failed(let message) = diagnostics.greetingContextSyncStatus else {
            Issue.record("Expected failed greeting sync status, got \(diagnostics.greetingContextSyncStatus)")
            await engine.stop()
            return
        }
        #expect(!message.contains("unit-test-secret"))
        await engine.stop()
    }

    @Test func instructionUpdateTimeoutDoesNotBlockPlaybackAndMarksFailedStatus() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession(suspendsUpdateInstructions: true)
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let greetingTask = Task { await engine.performGreeting(trigger: .firstSetup) }
        #expect(await spinUntil { session.isUpdateInstructionsSuspended })
        // 3 秒 ack deadline 是独立 sleep waiter；必须先确定它已注册，再推进手动时钟。
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 3.0) < 1e-9 } })
        clock.advance(by: 3.0)
        // ManualClock 同步唤醒 deadline waiter，但 continuation 仍需协作调度才赢得 task-group race。
        for _ in 0..<20 { await Task.yield() }
        session.releaseUpdateInstructions()
        let result = await greetingTask.value

        guard case .started = result else {
            Issue.record("Expected playback despite session.update timeout, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(store.load().hasConsumedFirstGreeting)
        let diagnostics = await engine.currentDiagnostics()
        guard case .failed = diagnostics.greetingContextSyncStatus else {
            Issue.record("Expected timeout to mark failed sync status, got \(diagnostics.greetingContextSyncStatus)")
            await engine.stop()
            return
        }
        await engine.stop()
    }


    @Test func ordinaryAssistantPlaybackRejectsGreetingAsEngineBusyWithoutSideEffects() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        session.emit(.speechStarted)
        session.emit(.speechEnded)
        session.emit(.textDelta("这是一段正在播放的普通回复。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty })

        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.engineBusy))
        #expect(session.instructionsUpdates.isEmpty)
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        await engine.stop()
    }

    @Test func interruptBeforeQuestionAudibleDiscardsContextSoReconnectOmitsGreetingSuffix() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let first = ControlledRealtimeSession()
        let second = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [first, second])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })
        engine.interrupt()
        #expect(await spinUntil { recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 0 && recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(store.load().hasConsumedFirstGreeting)
        #expect(await engine.currentDiagnostics().isGreetingContextNoteActive == false)

        first.finishOutput(throwing: RealtimeError.network(underlying: "temporary after early interrupt"))
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 0.5) < 1e-9 } })
        clock.advance(by: 0.5)
        #expect(await spinUntil { second.connectCount == 1 })
        let reconnectedInstructions = try #require(second.instructions.first)
        #expect(!reconnectedInstructions.contains("【固定问候上下文】"))
        #expect(!reconnectedInstructions.contains(questionID))
        await engine.stop()
    }


    @Test func firstSentenceEmptyStreamRejectsWithoutConsumingOrPlayingLaterLines() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = GreetingEmptyFirstTTS()
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.synthesisUnavailable))
        #expect(!store.load().hasConsumedFirstGreeting)
        #expect(store.load().lastQuestionID == nil)
        #expect(audioIO.enqueuedItems.isEmpty)
        // D4 可并发预取第二句，但第一句空流收场后任何后续句都不得进入播放队列。
        #expect(tts.recordedSentences.count <= 2)
        #expect(await spinUntilAsync { await engine.activePlaybackTaskCount() == 0 })
        #expect(audioIO.playbackWaiterCount == 0)
        await engine.stop()
    }


    @Test func startedReturnsOnlyAfterFirstNonemptyAudioEnqueueAndStoreIsAlreadyWritten() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 80,
            chunkDurationMilliseconds: 20,
            chunkDelay: .seconds(2),
            clock: clock
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        let box = GreetingResultBox()
        let greetingTask = Task {
            box.set(await engine.performGreeting(trigger: .firstSetup))
        }
        #expect(await spinUntil { tts.recordedRequests.count >= 1 })
        #expect(await spinUntil { clock.sleepRequests.contains { abs($0 - 2.0) < 1e-9 } })
        clock.advance(by: 1.0)
        for _ in 0..<50 { await Task.yield() }
        #expect(box.result == nil)
        #expect(audioIO.enqueuedItems.isEmpty)

        clock.advance(by: 1.1)
        #expect(await spinUntil { box.result != nil })
        let result = try #require(box.result)
        guard case .started(let questionID) = result else {
            Issue.record("Expected greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(!audioIO.enqueuedItems.isEmpty)
        #expect(audioIO.enqueuedItems.first?.chunk.samples.isEmpty == false)
        #expect(store.load().lastQuestionID == questionID)
        #expect(store.load().hasConsumedFirstGreeting)
        await greetingTask.value
        await engine.stop()
    }


    @Test func secondTriggerDuringActiveGreetingPlaybackRejectsBusyWithoutStacking() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let first = await engine.performGreeting(trigger: .firstSetup)
        guard case .started = first else {
            Issue.record("Expected first greeting to start, got \(first)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 })
        let requestCountBefore = tts.recordedRequests.count
        let updateCountBefore = session.instructionsUpdates.count

        let second = await engine.performGreeting(trigger: .debugPreview)
        #expect(second == .rejected(.engineBusy))
        #expect(tts.recordedRequests.count == requestCountBefore)
        #expect(session.instructionsUpdates.count == updateCountBefore)
        #expect(recorder.count(of: .assistantSpeechStarted) == 1)
        await engine.stop()
    }


    @Test func onlineGreetingSynthesisUsesOnlineTTSNotOfflineTTS() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let store = InMemoryGreetingStateStore()
        let onlineTTS = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let offlineTTS = GreetingRecordingTTS()
        let path = AsyncStream<ConversationNetworkPath>.makeStream()
        let deps = OfflineConversationDependencies(
            transcriber: GreetingStubLocalTranscriber(),
            tts: offlineTTS,
            paths: { [path] in path.stream },
            stopPhrasePreparation: .init(canPrepareWithoutPrompt: { true }, beforePrepare: nil)
        )
        let engine = OfflineConversationEngine(
            audioIO: audioIO,
            sessionFactory: { session },
            ttsProvider: onlineTTS,
            clock: clock,
            config: RealtimeTextConversationEngineConfig(driverID: "online-greeting-tts-test"),
            offline: deps,
            greetingStateStore: store
        )
        try await engine.start(context: SessionContext(persona: makePersona()))

        let result = await engine.performGreeting(trigger: .debugPreview)
        guard case .started = result else {
            Issue.record("Expected online greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntilAsync {
            await engine.currentDiagnostics().turnPhase == .idle
        })
        #expect(onlineTTS.recordedRequests.count == 3)
        #expect(offlineTTS.recordedSentences.isEmpty)
        await engine.stop()
    }

    @Test func forcedDiagnosticPreviewRepeatsJokeWithoutConsumingFirstGreeting() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)
        let joke = try #require(GreetingQuestion.defaultBank.first { $0.id == "question.joke" })

        for iteration in 0..<2 {
            let result = await engine.performGreetingDebugPreview(questionID: "question.joke")
            #expect(result == .started(questionID: "question.joke"))
            #expect(await spinUntilAsync {
                await engine.currentDiagnostics().turnPhase == .idle
            })
            let snapshot = await engine.currentDiagnostics()
            #expect(snapshot.recentTurns.first?.greetingTrigger == .debugPreview)
            #expect(snapshot.lastGreetingTrigger == .debugPreview)
            #expect(snapshot.lastGreetingQuestionID == "question.joke")
            #expect(store.load().lastQuestionID == "question.joke")
            #expect(store.load().hasConsumedFirstGreeting == false)
            #expect(tts.recordedRequests.count == (iteration + 1) * 3)
            #expect(tts.recordedRequests[iteration * 3 + 2].sentence == joke.text)
        }
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates.allSatisfy { $0.contains(joke.text) })
        await engine.stop()
    }

    @Test func forcedDiagnosticPreviewRejectsInvalidIDsBeforeAnySideEffects() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        try await startStandardEngine(engine: engine)

        for invalidID in ["question.unknown", ""] {
            let result = await engine.performGreetingDebugPreview(questionID: invalidID)
            #expect(result == .rejected(.unsupported))
        }
        #expect(session.instructionsUpdates.isEmpty)
        #expect(tts.recordedRequests.isEmpty)
        #expect(audioIO.enqueuedItems.isEmpty)
        #expect(await engine.currentDiagnostics().recentTurns.isEmpty)
        #expect(store.load().lastQuestionID == nil)
        #expect(store.load().hasConsumedFirstGreeting == false)
        await engine.stop()
    }

}


// MARK: - Round 1 review regressions

private final class GreetingSentenceEnqueueGate: @unchecked Sendable {
    private struct State {
        var invocationCount = 0
        var released = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    var invocationCount: Int { state.withLock { $0.invocationCount } }
    var isSuspended: Bool { state.withLock { $0.waiter != nil } }

    func nextInvocation() -> Int {
        state.withLock { s in
            s.invocationCount += 1
            return s.invocationCount
        }
    }

    func wait() async {
        let shouldWait = state.withLock { s -> Bool in
            if s.released { return false }
            s.waiter = nil
            return true
        }
        guard shouldWait else { return }
        await withCheckedContinuation { continuation in
            let resumedImmediately = state.withLock { s -> Bool in
                if s.released { return true }
                s.waiter = continuation
                return false
            }
            if resumedImmediately { continuation.resume() }
        }
    }

    func release() {
        let waiter = state.withLock { s -> CheckedContinuation<Void, Never>? in
            s.released = true
            let waiter = s.waiter
            s.waiter = nil
            return waiter
        }
        waiter?.resume()
    }
}

extension GreetingEngineTests {
    @Test func firstLineFailureClearsRemoteNoteExactlyOnceAndFollowupUsesCleanSession() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 10,
            clock: clock,
            failureRule: { sentence, _ in sentence.hasPrefix("你好呀") ? GreetingTestFailure() : nil }
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.synthesisUnavailable))
        #expect(await spinUntil { session.instructionsUpdates.count >= 2 })
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
        #expect(!session.instructionsUpdates[1].contains("【固定问候上下文】"))
        let speechEndedBeforeFollowup = recorder.count(of: .assistantSpeechEnded)

        // 不重连继续普通对话：输入/commit 正常，且不得触发第二次清除或重新写入 note。
        await driveUserSpeech(audioIO: audioIO, recorder: recorder)
        #expect(await spinUntil { session.finishUserTurnCount == 1 })
        session.emit(.userTranscript("我们继续聊", isFinal: true))
        session.emit(.textDelta("当然好呀。"))
        session.emit(.responseDone)
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == speechEndedBeforeFollowup + 1 })
        for _ in 0..<80 { await Task.yield() }
        #expect(session.instructionsUpdates.count == 2)
        #expect(session.instructionsUpdates.allSatisfy { $0.contains("测试伙伴") })
        #expect(!session.instructionsUpdates[1].contains("【固定问候上下文】"))
        await engine.stop()
    }

    @Test func firstSetupUIInterruptDuringPlaybackFlushesInterruptibleLaneImmediately() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let recorder = EventRecorder(clock: clock)
        let eventTask = startEventRecorder(engine: engine, recorder: recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        guard case .started = result else {
            Issue.record("Expected firstSetup greeting to start, got \(result)")
            await engine.stop()
            return
        }
        #expect(await spinUntil { recorder.count(of: .assistantSpeechStarted) == 1 && !audioIO.enqueuedItems.isEmpty })
        #expect(audioIO.enqueuedItems.allSatisfy { $0.interruptible })
        #expect(audioIO.flushCount == 0)

        engine.interrupt()
        #expect(await spinUntil { audioIO.flushCount == 1 })
        #expect(await spinUntil { recorder.count(of: .assistantSpeechEnded) == 1 })
        #expect(await spinUntilAsync { await engine.activePlaybackTaskCount() == 0 })
        #expect(audioIO.playbackWaiterCount == 0)
        await engine.stop()
    }

    @Test func ackPendingMuteOrPauseRevalidatesAndDoesNotSendClearToTornDownSession() async throws {
        for useMute in [true, false] {
            let clock = EngineManualClock()
            let audioIO = FakeAudioIO(clock: clock)
            let session = ControlledRealtimeSession(suspendsUpdateInstructions: true)
            let factory = SessionFactoryBox(sessions: [session])
            let store = InMemoryGreetingStateStore()
            let engine = makeGreetingHarnessEngine(
                audioIO: audioIO,
                sessionFactory: factory,
                tts: FakeTTSProvider(millisecondsPerCharacter: 10, clock: clock),
                clock: clock,
                greetingStateStore: store
            )
            try await startStandardEngine(engine: engine)

            let greetingTask = Task { await engine.performGreeting(trigger: .firstSetup) }
            #expect(await spinUntil { session.isUpdateInstructionsSuspended })
            if useMute {
                engine.setMuted(true)
            } else {
                engine.setGazeDecision(.paused)
            }
            #expect(await spinUntilAsync { await engine.currentDiagnostics().connectionState == .lost })
            session.releaseUpdateInstructions()
            let result = await greetingTask.value

            // 静音/暂停会拆除当前会话并递增 sessionGeneration；重校验首先阻断播放，
            // 且绝不把 CX-7 清除 update 误发到已拆除的旧 session。
            #expect(result == .rejected(.notConnected))
            #expect(session.instructionsUpdates.count == 1)
            #expect(session.instructionsUpdates[0].contains("【固定问候上下文】"))
            await engine.stop()
        }
    }

    @Test func strictFailureNarrowWindowFinishesSentenceQueueAndLeavesNoPlaybackOrClockLeaks() async throws {
        let clock = EngineManualClock()
        let audioIO = FakeAudioIO(clock: clock)
        let session = ControlledRealtimeSession()
        let factory = SessionFactoryBox(sessions: [session])
        let store = InMemoryGreetingStateStore()
        let tts = FakeTTSProvider(
            millisecondsPerCharacter: 10,
            clock: clock,
            failureRule: { sentence, _ in sentence.hasPrefix("你好呀") ? GreetingTestFailure() : nil }
        )
        let engine = makeGreetingHarnessEngine(
            audioIO: audioIO,
            sessionFactory: factory,
            tts: tts,
            clock: clock,
            greetingStateStore: store
        )
        let gate = GreetingSentenceEnqueueGate()
        await engine.setSentenceEnqueueHookForTesting {
            if gate.nextInvocation() == 2 {
                await gate.wait()
            }
        }
        try await startStandardEngine(engine: engine)

        let result = await engine.performGreeting(trigger: .firstSetup)
        #expect(result == .rejected(.synthesisUnavailable))
        #expect(await spinUntil { gate.isSuspended })
        gate.release()
        #expect(await spinUntilAsync { await engine.activePlaybackTaskCount() == 0 })
        #expect(audioIO.playbackWaiterCount == 0)
        #expect(await spinUntil { clock.activeWaiterCount == 0 })
        #expect(tts.recordedRequests.count <= 2)
        #expect(audioIO.enqueuedItems.isEmpty)
        await engine.stop()
    }
}
