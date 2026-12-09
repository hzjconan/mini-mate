import Foundation
import os
import Testing
@testable import MMConversation
import MMAudio
import MMCore

private struct GreetingInterceptionTestFailure: Error, Sendable {}

// MARK: - 文件级私有确定性 harness（照抄 009 GreetingEngineTests 范式）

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

    var sleepRequests: [TimeInterval] {
        state.withLock { $0.sleepRequests }
    }

    var activeWaiterCount: Int {
        state.withLock { $0.waiters.count }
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
        var sentChunkCount = 0
        var finishUserTurnCount = 0
        var cancelCount = 0
        var clearCount = 0
        var sentChunkCountAtLastClear = -1
        var closeCount = 0
        var instructionsUpdates: [String] = []
        var updateInstructionsAttemptCount = 0
        var updateInstructionsSuspended = false
        var updateInstructionsReleased = false
        var updateInstructionsContinuations: [CheckedContinuation<Void, Never>] = []
        var continuation: AsyncThrowingStream<RealtimeOutput, any Error>.Continuation
    }

    private let suspendsUpdateInstructions: Bool
    private let state: OSAllocatedUnfairLock<State>
    let output: AsyncThrowingStream<RealtimeOutput, any Error>

    init(suspendsUpdateInstructions: Bool = false) {
        self.suspendsUpdateInstructions = suspendsUpdateInstructions
        let pair = AsyncThrowingStream<RealtimeOutput, any Error>.makeStream(bufferingPolicy: .bufferingNewest(64))
        output = pair.0
        state = OSAllocatedUnfairLock(initialState: State(continuation: pair.1))
    }

    deinit {
        releaseUpdateInstructions()
    }

    var sentChunkCount: Int { state.withLock { $0.sentChunkCount } }
    var finishUserTurnCount: Int { state.withLock { $0.finishUserTurnCount } }
    var cancelCount: Int { state.withLock { $0.cancelCount } }
    var clearCount: Int { state.withLock { $0.clearCount } }
    var sentChunkCountAtLastClear: Int { state.withLock { $0.sentChunkCountAtLastClear } }
    var closeCount: Int { state.withLock { $0.closeCount } }
    var instructionsUpdates: [String] { state.withLock { $0.instructionsUpdates } }
    var updateInstructionsAttemptCount: Int { state.withLock { $0.updateInstructionsAttemptCount } }
    var isUpdateInstructionsSuspended: Bool { state.withLock { $0.updateInstructionsSuspended } }

    func connect(instructions: String) async throws {
        state.withLock { $0.connected = true }
    }

    func send(_ audio: AudioChunk) async throws {
        let connected = state.withLock { s -> Bool in
            guard s.connected else { return false }
            s.sentChunkCount += 1
            return true
        }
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
        guard suspendsUpdateInstructions else { return }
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

    func close() async {
        state.withLock { s in
            s.connected = false
            s.closeCount += 1
            s.continuation.finish()
        }
    }

    func emit(_ output: RealtimeOutput) {
        _ = state.withLock { s in
            s.continuation.yield(output)
        }
    }
}

private final class SessionFactoryBox: @unchecked Sendable {
    private struct State {
        var sessions: [ControlledRealtimeSession]
    }

    private let state: OSAllocatedUnfairLock<State>

    init(sessions: [ControlledRealtimeSession]) {
        state = OSAllocatedUnfairLock(initialState: State(sessions: sessions))
    }

    func makeSession() throws -> any RealtimeTextSession {
        state.withLock { s in
            if !s.sessions.isEmpty {
                s.sessions.removeFirst()
            } else {
                ControlledRealtimeSession()
            }
        }
    }
}

private final class EventRecorder: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [ConversationEvent]())

    var events: [ConversationEvent] {
        state.withLock { $0 }
    }

    func append(_ event: ConversationEvent) {
        state.withLock { $0.append(event) }
    }

    func count(of target: ConversationEvent) -> Int {
        events.filter { $0 == target }.count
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
    maxIterations: Int = 1_000,
    _ condition: @Sendable () -> Bool
) async -> Bool {
    // 与 GreetingEngineTests 相同：纯 yield 自旋会在并行测试中饿死新派生任务。
    for _ in 0..<maxIterations {
        if condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
    }
    return condition()
}

private func spinUntilAsync(
    maxIterations: Int = 1_000,
    _ condition: @Sendable () async -> Bool
) async -> Bool {
    for _ in 0..<maxIterations {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 5_000_000)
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

private struct InterceptionHarness {
    let clock: EngineManualClock
    let audioIO: FakeAudioIO
    let session: ControlledRealtimeSession
    let recognizer: FakeStopPhraseRecognizer
    let store: InMemoryGreetingStateStore
    let tts: FakeTTSProvider
    let engine: RealtimeTextConversationEngine
    let recorder: EventRecorder
}

private func makeHarness(
    preparedStatus: StopPhraseRecognizerStatus = .idle,
    suspendsUpdateInstructions: Bool = false,
    tts overrideTTS: FakeTTSProvider? = nil
) -> InterceptionHarness {
    let clock = EngineManualClock()
    let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
    let session = ControlledRealtimeSession(suspendsUpdateInstructions: suspendsUpdateInstructions)
    let recognizer = FakeStopPhraseRecognizer(preparedStatus: preparedStatus, clock: clock)
    let store = InMemoryGreetingStateStore()
    let tts = overrideTTS ?? FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, clock: clock)
    let recorder = EventRecorder()
    let engine = RealtimeTextConversationEngine(
        audioIO: audioIO,
        sessionFactory: { session },
        ttsProvider: tts,
        voiceGateFactory: { kind, params in
            switch kind {
            case .energy:
                return EnergyVoiceGate(params: params)
            case .speechDetector:
                return SpeechDetectorGate(params: params, enableSystemAnalyzer: false)
            }
        },
        stopPhraseRecognizer: recognizer,
        clock: clock,
        config: RealtimeTextConversationEngineConfig(
            driverID: "controlled-realtime",
            reconnectDelays: [.milliseconds(500), .seconds(1), .seconds(2)],
            connectTimeout: .seconds(10),
            maxRecentTurns: 20,
            voiceGateKind: .energy
        ),
        greetingStateStore: store
    )
    return InterceptionHarness(
        clock: clock,
        audioIO: audioIO,
        session: session,
        recognizer: recognizer,
        store: store,
        tts: tts,
        engine: engine,
        recorder: recorder
    )
}

private func startStandardEngine(_ engine: RealtimeTextConversationEngine) async throws {
    try await engine.start(context: SessionContext(persona: makePersona()))
}

private func enterLookingListening(_ harness: InterceptionHarness, hostBase: UInt64 = 30_000) async -> Bool {
    guard await spinUntil({ harness.recognizer.prepareCount >= 1 }) else { return false }
    await harness.engine.setUserLookingAtScreenForTesting(true)
    let before = await harness.engine.processedInputChunkCount()
    for index in 0..<10 {
        harness.audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: hostBase + UInt64(index)))
    }
    // 只依赖 input loop/direct recognizer 状态作为 setup 屏障；事件 recorder 是独立消费者，
    // 需要事件语义的用例应在使用点显式等待，避免把无关 setup 失败放大成全量并行假失败。
    return await spinUntilAsync {
        let processedCount = await harness.engine.processedInputChunkCount()
        let recognizerStatus = await harness.recognizer.status
        return processedCount >= before + 10 && recognizerStatus == .listening
    }
}

private func closeCurrentSpeech(_ harness: InterceptionHarness, silenceChunks: Int = 45) async -> Bool {
    let before = await harness.engine.processedInputChunkCount()
    for _ in 0..<silenceChunks {
        harness.audioIO.emitInput(makeSilenceChunk())
    }
    return await spinUntilAsync {
        await harness.engine.processedInputChunkCount() >= before + silenceChunks
    }
}

private func driveOrdinaryUserSpeech(_ harness: InterceptionHarness, hostBase: UInt64 = 10_000) async {
    for index in 0..<8 {
        harness.audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: hostBase + UInt64(index)))
    }
    _ = await closeCurrentSpeech(harness)
}

private func startPlaybackThenBargeIn(_ harness: InterceptionHarness) async -> Bool {
    await harness.engine.setUserLookingAtScreenForTesting(true)
    await driveOrdinaryUserSpeech(harness)
    guard await spinUntil({ harness.session.finishUserTurnCount == 1 }) else { return false }

    harness.session.emit(.textDelta("<emo:gentle>这是一段足够长用于测试打断后自我介绍拦截的助手回复内容。"))
    harness.session.emit(.responseDone)
    guard await spinUntil({
        harness.recorder.count(of: .assistantSpeechStarted) == 1 && !harness.audioIO.enqueuedItems.isEmpty
    }) else { return false }

    let startsBefore1a = harness.recognizer.startListeningCount
    for index in 0..<15 {
        harness.audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(20_000 + index)))
    }
    return await spinUntil {
        harness.recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
            && harness.recognizer.startListeningCount == startsBefore1a + 1
    }
}

private func expectContextualBias(_ recognizer: FakeStopPhraseRecognizer, includesStopPhrases: Bool) {
    let contextual = recognizer.activeContextualStrings
    #expect(contextual.contains("小瓜"))
    for item in SelfIntroCommandMatcher.contextualStrings {
        #expect(contextual.contains(item), "contextualStrings missing \(item)")
    }
    for item in MuteCommandMatcher.defaultMutePhrases {
        #expect(contextual.contains(item), "contextualStrings missing mute phrase \(item)")
    }
    if includesStopPhrases {
        for item in StopPhraseMatcher.defaultStopPhrases {
            #expect(contextual.contains(item), "contextualStrings missing stop phrase \(item)")
        }
    }
    #expect(contextual.count == Set(contextual).count)
    for item in SelfIntroCommandMatcher.contextualStrings {
        #expect(!recognizer.activeStopPhrases.contains(item), "self-intro bias must not enter match phrases: \(item)")
    }
}

@Suite("009 US2 Greeting Interception")
struct GreetingInterceptionTests {
    @Test("GI-1 常态命令检查窗命中：拦截 commit 并启动 userRequest 固定问候")
    func listeningWindowHitInterceptsAndStartsUserRequestGreeting() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await spinUntil { harness.recognizer.prepareCount == 1 })

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("介绍一下你自己", isFinal: true)
        #expect(await closeCurrentSpeech(harness))

        let intercepted = await spinUntilAsync {
            let diagnostics = await harness.engine.currentDiagnostics()
            return diagnostics.greetingInterceptionStatus == .intercepted
        }
        #expect(intercepted)
        #expect(harness.session.finishUserTurnCount == 0)
        #expect(harness.session.clearCount >= 1)
        #expect(harness.session.sentChunkCount == harness.session.sentChunkCountAtLastClear)

        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == .userRequest)
        #expect(diagnostics.lastGreetingQuestionID != nil)
        #expect(harness.recorder.count(of: .assistantSpeechStarted) >= 1)
        #expect(harness.session.instructionsUpdates.last?.contains("【固定问候上下文】") == true)
        #expect(harness.store.load().hasConsumedFirstGreeting)
        #expect(harness.recorder.count(of: .userSpeechStarted) == 1)
        #expect(harness.recorder.count(of: .userSpeechEnded) == 0)
        await harness.engine.stop()
    }

    @Test("GI-2 1a 后命令检查窗命中：首个普通轮已提交，第二段云端回答被拦截")
    func postBargeInWindowHitInterceptsSecondCloudAnswer() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await spinUntil { harness.recognizer.prepareCount == 1 })
        #expect(await startPlaybackThenBargeIn(harness))

        harness.recognizer.emitTranscript("你是谁", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        let intercepted = await spinUntilAsync {
            await harness.engine.currentDiagnostics().greetingInterceptionStatus == .intercepted
        }
        #expect(intercepted)
        #expect(harness.session.finishUserTurnCount == 1)
        #expect(harness.recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1)
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == .userRequest)
        #expect(harness.session.finishUserTurnCount == 1)
        await harness.engine.stop()
    }

    @Test("GI-3 优先级回归：静音词仍优先进入 muted")
    func muteCommandKeepsPriorityOverSelfIntro() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await spinUntil { harness.recognizer.prepareCount == 1 })

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("小瓜，静音吧", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        let muted = await spinUntilAsync {
            await harness.engine.currentDiagnostics().gateState == .muted
        }
        #expect(muted)
        #expect(harness.session.finishUserTurnCount == 0)
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(diagnostics.greetingInterceptionStatus != .intercepted)
        await harness.engine.stop()
    }

    @Test("GI-4 优先级回归：postBargeIn1a 纯停播词仍走纯停播拦截")
    func pureStopKeepsPriorityInPostBargeInWindow() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await spinUntil { harness.recognizer.prepareCount == 1 })
        #expect(await startPlaybackThenBargeIn(harness))

        harness.recognizer.emitTranscript("停一下", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        let stopped = await spinUntil {
            harness.recorder.count(of: .assistantSpeechInterrupted(.stopPhrase)) == 1
        }
        #expect(stopped)
        #expect(harness.session.finishUserTurnCount == 1)
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        await harness.engine.stop()
    }

    @Test("GI-5 未命中：普通问题照常 commit，状态为 noMatch")
    func nonMatchingQuestionFallsBackToNormalCommit() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await enterLookingListening(harness))

        harness.recognizer.emitTranscript("今天天气怎么样", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(diagnostics.greetingInterceptionStatus == .noMatch)
        await harness.engine.stop()
    }

    @Test("GI-6 契约负例：介绍一下这个功能照常 commit，状态为 noMatch")
    func contractNegativeFallsBackToNormalCommit() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await enterLookingListening(harness))

        harness.recognizer.emitTranscript("介绍一下这个功能", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(diagnostics.greetingInterceptionStatus == .noMatch)
        await harness.engine.stop()
    }

    @Test("GI-7 contextualStrings 偏置合并：两窗含自我介绍偏置但不进 match phrases")
    func contextualStringsMergeInBothCommandCheckWindows() async throws {
        do {
            let harness = makeHarness()
            let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
            defer { eventTask.cancel() }
            try await startStandardEngine(harness.engine)
            #expect(await enterLookingListening(harness))
            expectContextualBias(harness.recognizer, includesStopPhrases: false)
            await harness.engine.stop()
        }

        do {
            let harness = makeHarness()
            let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
            defer { eventTask.cancel() }
            try await startStandardEngine(harness.engine)
            #expect(await startPlaybackThenBargeIn(harness))
            expectContextualBias(harness.recognizer, includesStopPhrases: true)
            await harness.engine.stop()
        }
    }

    @Test("GI-8 识别器不可用或权限拒绝：普通 commit，状态为 noTranscript")
    func recognizerUnavailableOrPermissionDeniedFallsBack() async throws {
        for preparedStatus in [StopPhraseRecognizerStatus.unavailable(reason: "测试不可用"), .permissionDenied] {
            let harness = makeHarness(preparedStatus: preparedStatus)
            let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
            defer { eventTask.cancel() }
            try await startStandardEngine(harness.engine)
            await harness.engine.setUserLookingAtScreenForTesting(true)
            for index in 0..<10 {
                harness.audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(40_000 + index)))
            }
            #expect(await spinUntil { harness.recorder.count(of: .userSpeechStarted) == 1 })
            #expect(await closeCurrentSpeech(harness))
            #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
            let diagnostics = await harness.engine.currentDiagnostics()
            #expect(diagnostics.lastGreetingTrigger == nil)
            #expect(diagnostics.greetingInterceptionStatus == .noTranscript)
            await harness.engine.stop()
        }
    }

    @Test("GI-9 窗口武装但空转写：普通 commit，状态为 noTranscript")
    func emptyTranscriptFallsBackToNormalCommit() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await enterLookingListening(harness))
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(diagnostics.greetingInterceptionStatus == .noTranscript)
        await harness.engine.stop()
    }

    @Test("GI-9b 显式空字符串转写：普通 commit，状态为 noTranscript")
    func explicitEmptyStringTranscriptFallsBackToNormalCommit() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(diagnostics.greetingInterceptionStatus == .noTranscript)
        await harness.engine.stop()
    }

    @Test("GI-10 holdReplies 硬阻塞：不拦截、回退普通 commit，release 后后续正常")
    func holdRepliesHardBlocksInterception() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)
        harness.engine.holdReplies()
        await harness.engine.updatePlaybackGain(0.85)

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("介绍一下你自己", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        let blockedDiagnostics = await harness.engine.currentDiagnostics()
        #expect(blockedDiagnostics.greetingInterceptionStatus == .hardBlocked)
        #expect(blockedDiagnostics.lastGreetingTrigger == nil)
        #expect(harness.session.clearCount == 0)

        harness.engine.releaseReplies(discardingTurnsStartedBefore: 0)
        await harness.engine.updatePlaybackGain(0.85)
        harness.recognizer.emitTranscript("今天天气怎么样", isFinal: true)
        await driveOrdinaryUserSpeech(harness, hostBase: 50_000)
        #expect(await spinUntil { harness.session.finishUserTurnCount == 2 })
        await harness.engine.stop()
    }

    @Test("GI-11 PB-7 竞态：ack 挂起期间用户重新开口，greeting 拒绝且新轮正常提交")
    func ackPendingUserReopensSpeechRejectsGreetingAfterClear() async throws {
        let harness = makeHarness(suspendsUpdateInstructions: true)
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("介绍一下你自己", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.isUpdateInstructionsSuspended })
        #expect(harness.session.finishUserTurnCount == 0)

        for index in 0..<10 {
            harness.audioIO.emitInput(makeSineChunk(dbfs: -18, hostTime: UInt64(60_000 + index)))
        }
        #expect(await spinUntil { harness.recorder.count(of: .userSpeechStarted) == 2 })
        harness.session.releaseUpdateInstructions()

        let rejected = await spinUntilAsync {
            await harness.engine.currentDiagnostics().greetingInterceptionStatus == .rejectedAfterClear
        }
        #expect(rejected)
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })
        harness.session.emit(.responseDone)
        let diagnostics = await harness.engine.currentDiagnostics()
        #expect(diagnostics.lastGreetingTrigger == nil)
        #expect(!harness.store.load().hasConsumedFirstGreeting)
        #expect(await spinUntilAsync { await harness.engine.activePlaybackTaskCount() == 0 })
        await harness.engine.stop()
    }

    @Test("GI-12 首句合成失败：已清输入绝不重送，空轮事件对收口")
    func firstSentenceSynthesisFailureNeverResubmitsClearedInput() async throws {
        let failingTTS = FakeTTSProvider(millisecondsPerCharacter: 120, chunkDurationMilliseconds: 20, failureRule: { sentence, _ in
            sentence.hasPrefix("你好呀") ? GreetingInterceptionTestFailure() : nil
        })
        let harness = makeHarness(tts: failingTTS)
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("介绍一下你自己", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        let rejected = await spinUntilAsync {
            await harness.engine.currentDiagnostics().greetingInterceptionStatus == .rejectedAfterClear
        }
        #expect(rejected)
        #expect(harness.session.finishUserTurnCount == 0)
        #expect(harness.session.sentChunkCount == harness.session.sentChunkCountAtLastClear)
        #expect(!harness.store.load().hasConsumedFirstGreeting)
        #expect(await spinUntil {
            harness.recorder.count(of: .assistantSpeechStarted) >= 1
                && harness.recorder.count(of: .assistantSpeechEnded) >= 1
        })
        #expect(await spinUntilAsync { await harness.engine.activePlaybackTaskCount() == 0 })
        await harness.engine.stop()
    }

    @Test("GI-13 userRequest greeting 播放中注视插话：standard 打断且后续走普通轮")
    func userRequestGreetingPlaybackAllowsStandardBargeIn() async throws {
        let harness = makeHarness()
        let eventTask = startEventRecorder(engine: harness.engine, recorder: harness.recorder)
        defer { eventTask.cancel() }
        try await startStandardEngine(harness.engine)

        #expect(await enterLookingListening(harness))
        harness.recognizer.emitTranscript("介绍一下你自己", isFinal: true)
        #expect(await closeCurrentSpeech(harness))
        let intercepted = await spinUntilAsync {
            await harness.engine.currentDiagnostics().greetingInterceptionStatus == .intercepted
        }
        #expect(intercepted)
        #expect(await spinUntil {
            harness.recorder.count(of: .assistantSpeechStarted) == 1 && !harness.audioIO.enqueuedItems.isEmpty
        })

        for index in 0..<13 {
            harness.audioIO.emitInput(makeSineChunk(dbfs: -15, hostTime: UInt64(70_000 + index)))
        }
        #expect(await spinUntil {
            harness.recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1
                && harness.recorder.count(of: .userSpeechStarted) == 2
        })
        #expect(await closeCurrentSpeech(harness))
        #expect(await spinUntil { harness.session.finishUserTurnCount == 1 })

        harness.session.emit(.textDelta("这是后续普通轮回复。"))
        harness.session.emit(.responseDone)
        #expect(await spinUntil { harness.recorder.count(of: .assistantSpeechStarted) == 2 })
        #expect(harness.recorder.count(of: .assistantSpeechInterrupted(.userBargeIn)) == 1)
        await harness.engine.stop()
    }
}
