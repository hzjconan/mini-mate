import Foundation
import MMAudio
import MMCore

/// 方案 B 实时文字对话引擎配置。
public struct RealtimeTextConversationEngineConfig: Sendable, Equatable {
    public var driverID: String
    public var reconnectDelays: [Duration]
    public var connectTimeout: Duration
    public var maxRecentTurns: Int
    public var voiceGateKind: VoiceGateKind
    public var voiceGateParams: VoiceGateParams
    public var playbackGain: Float
    public var bargeInParams: BargeInParams

    public init(
        driverID: String = "",
        reconnectDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2)],
        connectTimeout: Duration = .seconds(10),
        maxRecentTurns: Int = 20,
        voiceGateKind: VoiceGateKind = .energy,
        voiceGateParams: VoiceGateParams = VoiceGateParams(),
        playbackGain: Float = 0.85,
        bargeInParams: BargeInParams = BargeInParams()
    ) {
        self.driverID = driverID
        self.reconnectDelays = reconnectDelays
        self.connectTimeout = connectTimeout
        self.maxRecentTurns = max(1, maxRecentTurns)
        self.voiceGateKind = voiceGateKind
        self.voiceGateParams = voiceGateParams
        self.playbackGain = min(1.0, max(0.0, playbackGain))
        self.bargeInParams = bargeInParams
    }
}

private enum ConversationEngineInternalError: Error, Sendable {
    case connectTimeout
}

/// 每轮句子的有界异步队列；播放协程顺序拉取，文字协程流式追加。
private actor SentenceQueue {
    private var buffered: [Sentence] = []
    private var waiters: [CheckedContinuation<Sentence?, Never>] = []
    private var finished = false

    func enqueue(_ sentence: Sentence) {
        guard !finished else { return }
        if !waiters.isEmpty {
            let waiter = waiters.removeFirst()
            waiter.resume(returning: sentence)
        } else {
            buffered.append(sentence)
        }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        let currentWaiters = waiters
        waiters.removeAll()
        for waiter in currentWaiters {
            waiter.resume(returning: nil)
        }
    }

    func next() async -> Sentence? {
        if !buffered.isEmpty {
            return buffered.removeFirst()
        }
        if finished {
            return nil
        }
        return await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private struct PrefetchedSentence: Sendable {
    let sentence: Sentence
    let chunks: [AudioChunk]
    let errorMessage: String?
}

private enum SentencePlayOutcome: Sendable, Equatable {
    case completed
    case skipped
    case cancelled
}

/// 方案 B（Realtime 只出文字 + 情感 TTS）免唤醒对话引擎。
public final class RealtimeTextConversationEngine: ConversationEngine, ConversationEngineDiagnostics, @unchecked Sendable {
    public let events: AsyncStream<ConversationEvent>
    public let diagnostics: AsyncStream<ConversationDiagnosticsSnapshot>

    private let eventsContinuation: AsyncStream<ConversationEvent>.Continuation
    private let diagnosticsContinuation: AsyncStream<ConversationDiagnosticsSnapshot>.Continuation
    private let actor: EngineActor

    public init(
        audioIO: any AudioIO,
        sessionFactory: @escaping @Sendable () throws -> any RealtimeTextSession,
        ttsProvider: any TTSProvider,
        voiceGateFactory: (@Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate)? = nil,
        stopPhraseRecognizer: (any StopPhraseRecognizer)? = nil,
        clock: any MMCore.Clock = SystemClock(),
        config: RealtimeTextConversationEngineConfig = RealtimeTextConversationEngineConfig()
    ) {
        let eventPair = AsyncStream<ConversationEvent>.makeStream(bufferingPolicy: .bufferingNewest(256))
        let diagnosticsPair = AsyncStream<ConversationDiagnosticsSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(32))
        self.events = eventPair.0
        self.diagnostics = diagnosticsPair.0
        self.eventsContinuation = eventPair.1
        self.diagnosticsContinuation = diagnosticsPair.1
        self.actor = EngineActor(
            audioIO: audioIO,
            sessionFactory: sessionFactory,
            ttsProvider: ttsProvider,
            voiceGateFactory: voiceGateFactory,
            stopPhraseRecognizer: stopPhraseRecognizer,
            clock: clock,
            config: config,
            emitEvent: { event in
                eventPair.1.yield(event)
            },
            emitDiagnostics: { snapshot in
                diagnosticsPair.1.yield(snapshot)
            }
        )
    }

    public func start(context: SessionContext) async throws {
        try await actor.start(context: context)
    }

    public func setGazeDecision(_ decision: GazeGateDecision) {
        Task { await actor.setGazeDecision(decision) }
    }

    public func setUserLookingAtScreen(_ isLooking: Bool?) {
        Task { await actor.setUserLookingAtScreen(isLooking) }
    }

    public func setMuted(_ muted: Bool) {
        Task { await actor.setMuted(muted) }
    }

    public func interrupt() {
        Task { await actor.interrupt() }
    }

    public func holdReplies() {
        Task { await actor.holdReplies() }
    }

    public func releaseReplies(discardingTurnsStartedBefore t: TimeInterval) {
        Task { await actor.releaseReplies(discardingTurnsStartedBefore: t) }
    }

    public func stop() async {
        await actor.stop()
    }

    public func currentDiagnostics() async -> ConversationDiagnosticsSnapshot {
        await actor.currentDiagnostics()
    }

    /// internal 测试可观测性：返回 input loop 已完整处理完的音频块数，避免测试用真实 sleep 猜测异步进度。
    func processedInputChunkCount() async -> Int {
        await actor.inputChunkCount()
    }

    /// internal 测试可观测性：直接等待注视状态写入 actor，避免手动时钟测试与 fire-and-forget 命令产生调度竞态。
    func setUserLookingAtScreenForTesting(_ isLooking: Bool?) async {
        await actor.setUserLookingAtScreen(isLooking)
    }

    /// internal 测试可观测性：返回当前仍存活的 `TurnRuntime.playbackTask` 数量，用于验证轮次取消零任务泄漏。
    func activePlaybackTaskCount() async -> Int {
        await actor.activePlaybackTaskCount()
    }

    public func recordThinkingShown(at timestamp: TimeInterval) async {
        await actor.recordThinkingShown(at: timestamp)
    }

    public func updateVoiceGateKind(_ kind: VoiceGateKind) async {
        await actor.updateVoiceGateKind(kind)
    }

    public func updateVoiceGateParams(_ params: VoiceGateParams) async {
        await actor.updateVoiceGateParams(params)
    }

    public func updateBargeInParams(_ params: BargeInParams) async {
        await actor.updateBargeInParams(params)
    }

    public func updatePlaybackGain(_ gain: Float) async {
        await actor.updatePlaybackGain(gain)
    }

    public func resetDiagnostics() async {
        await actor.resetDiagnostics()
    }

    public func reconnectNow() async {
        await actor.reconnectNow()
    }
}

private actor EngineActor {
    enum UnstartedSentenceDuration: Sendable {
        case textChars(Int)
        case exactAudio(TimeInterval)
    }

    enum ActiveSentenceRemaining: Sendable {
        case exact(TimeInterval)
        case streaming(estimatedTotal: TimeInterval, enqueuedSoFar: TimeInterval)

        var remainingDuration: TimeInterval {
            switch self {
            case .exact(let remaining):
                return max(0, remaining)
            case .streaming(let estimatedTotal, let enqueuedSoFar):
                return max(0, estimatedTotal - enqueuedSoFar)
            }
        }
    }

    struct TurnRuntime {
        var parser = TagParser()
        var splitter: SentenceSplitter
        var queue: SentenceQueue
        var playbackTask: Task<Void, Never>?
        var hasPlayedAudio = false
        var isResponseDone = false
        var unstartedSentenceEstimates: [Int: UnstartedSentenceDuration] = [:]
        var activeSentenceRemaining: ActiveSentenceRemaining?
        var trailingActions: [ActionTag] = []
        var lastEmittedSentenceIndex: Int?
        var metricsRecorded = false

        init(turnID: UUID) {
            self.splitter = SentenceSplitter(turnID: turnID)
            self.queue = SentenceQueue()
        }
    }

    private let audioIO: any AudioIO
    private let sessionFactory: @Sendable () throws -> any RealtimeTextSession
    private let ttsProvider: any TTSProvider
    private let voiceGateFactory: @Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate
    private let stopPhraseRecognizer: (any StopPhraseRecognizer)?
    private let clock: any MMCore.Clock
    private var config: RealtimeTextConversationEngineConfig
    private let emitEvent: @Sendable (ConversationEvent) -> Void
    private let emitDiagnostics: @Sendable (ConversationDiagnosticsSnapshot) -> Void

    private var context: SessionContext?
    private var session: (any RealtimeTextSession)?
    private var voiceGate: any VoiceActivityGate

    private var inputTask: Task<Void, Never>?
    private var outputTask: Task<Void, Never>?
    private var sessionEventsTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var stopPhraseMatchTask: Task<Void, Never>?
    private var stopPhrasePrepareTask: Task<Void, Never>?

    private var isStarted = false
    private var isStopping = false
    private var isReconnecting = false
    private var isInterruptedBySystem = false
    private var sessionGeneration: UInt64 = 0

    private var connectionState: ConnectionState = .lost
    private var gateState: GateState = .closed(threshold: .normal)
    private var gazeDecision: GazeGateDecision = .normal
    private var isMuted = false
    private var repliesHeld = false

    private var turnCoordinator = TurnCoordinator()
    private var runtimes: [UUID: TurnRuntime] = [:]
    private var metricsByTurn: [UUID: TurnMetrics] = [:]
    private var debugRecords: [UUID: TurnDebugRecord] = [:]
    private var turnOrder: [UUID] = []

    private var playbackActive = false
    private var inputDiscardDepth = 0
    private var latestInputLevelDB = -120.0
    private var uploadedAudioBytes: Int64 = 0
    private var processedInputChunkCount = 0
    private var lastErrorMessage: String?
    private var latencyRecorder = LatencyRecorder()

    private enum StopPhraseWindowMode: Equatable {
        case inactive
        case playback1b(turnID: UUID)
        case postBargeIn1a(turnID: UUID)
    }

    // 003 US4 打断与端侧停口令状态
    private var gazeTracker = BargeInGazeTracker(fallbackWhenUnavailable: true)
    private var bargeInDetector: BargeInDetector
    private var bargeInPreRoll: PreRollBuffer
    private var isStopPhraseListening = false
    private var isStopPhraseWindowStarting = false
    private var stopPhraseWindowMode: StopPhraseWindowMode = .inactive
    private var bargeIn1aListeningTurnID: UUID?
    private var stopPhraseWindowGeneration: UInt64 = 0
    private var cachedStopPhraseStatus: StopPhraseRecognizerStatus = .idle
    private var lastStopPhraseTranscript: String?
    private var lastMatchedStopPhrase: String?
    private var latestEstimatedRemainingPlaybackDuration: TimeInterval?
    private var latestIsResponseTextStreaming = false
    private var suppressVoiceGateUntil: TimeInterval?

    init(
        audioIO: any AudioIO,
        sessionFactory: @escaping @Sendable () throws -> any RealtimeTextSession,
        ttsProvider: any TTSProvider,
        voiceGateFactory: (@Sendable (VoiceGateKind, VoiceGateParams) -> any VoiceActivityGate)?,
        stopPhraseRecognizer: (any StopPhraseRecognizer)?,
        clock: any MMCore.Clock,
        config: RealtimeTextConversationEngineConfig,
        emitEvent: @escaping @Sendable (ConversationEvent) -> Void,
        emitDiagnostics: @escaping @Sendable (ConversationDiagnosticsSnapshot) -> Void
    ) {
        self.audioIO = audioIO
        self.sessionFactory = sessionFactory
        self.ttsProvider = ttsProvider
        self.voiceGateFactory = voiceGateFactory ?? { kind, params in
            switch kind {
            case .energy:
                return EnergyVoiceGate(params: params)
            case .speechDetector:
                return SpeechDetectorGate(params: params)
            }
        }
        self.stopPhraseRecognizer = stopPhraseRecognizer
        self.clock = clock
        self.config = config
        self.emitEvent = emitEvent
        self.emitDiagnostics = emitDiagnostics
        self.voiceGate = self.voiceGateFactory(config.voiceGateKind, config.voiceGateParams)
        self.bargeInDetector = BargeInDetector(consecutiveSpeechDuration: config.bargeInParams.consecutiveSpeechDuration)
        self.bargeInPreRoll = PreRollBuffer(maxDuration: config.voiceGateParams.preRollDuration)
    }

    // MARK: - Lifecycle

    func start(context: SessionContext) async throws {
        guard !isStarted else { return }
        self.context = context
        isStarted = true
        isStopping = false
        isInterruptedBySystem = false
        updateGateState(resolvedClosedGateState())

        let shouldHoldOffline = isMuted || gazeDecision == .paused || isInterruptedBySystem
        if !shouldHoldOffline {
            connectionState = .connecting
            emit(.connectionStateChanged(.connecting))
        } else {
            connectionState = .lost
        }
        emitCurrentDiagnostics()

        do {
            try await audioIO.start()
            await audioIO.setPlaybackGain(config.playbackGain)
            if let detector = voiceGate as? SpeechDetectorGate {
                await detector.start()
            }

            if isMuted || gazeDecision == .paused || isInterruptedBySystem || !isStarted || isStopping {
                connectionState = .lost
                updateGateState(resolvedClosedGateState())
                if isStarted, !isStopping {
                    startInputLoop()
                    startSessionEventsLoop()
                    startStopPhraseSupport()
                }
                emitCurrentDiagnostics()
                return
            }

            let connectedSession = try await establishConnectedSession()
            guard isStarted, !isStopping, !isMuted, gazeDecision != .paused, !isInterruptedBySystem else {
                await connectedSession.close()
                if isStarted, !isStopping {
                    connectionState = .lost
                    emit(.connectionStateChanged(.lost))
                    updateGateState(resolvedClosedGateState())
                    startInputLoop()
                    startSessionEventsLoop()
                    startStopPhraseSupport()
                    emitCurrentDiagnostics()
                }
                return
            }

            session = connectedSession
            sessionGeneration &+= 1
            connectionState = .connected
            emit(.connectionStateChanged(.connected))
            startOutputLoop(session: connectedSession, generation: sessionGeneration)
            startInputLoop()
            startSessionEventsLoop()
            startStopPhraseSupport()
            emitCurrentDiagnostics()
        } catch {
            isStarted = false
            connectionState = .lost
            lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
            if let detector = voiceGate as? SpeechDetectorGate {
                await detector.stop()
            }
            await audioIO.stop()
            emit(.connectionStateChanged(.lost))
            emitCurrentDiagnostics()
            throw error
        }
    }

    func stop() async {
        guard isStarted || session != nil else { return }
        isStopping = true
        isStarted = false

        inputTask?.cancel()
        sessionEventsTask?.cancel()
        outputTask?.cancel()
        reconnectTask?.cancel()
        stopPhraseMatchTask?.cancel()
        stopPhraseMatchTask = nil
        stopPhrasePrepareTask?.cancel()
        stopPhrasePrepareTask = nil
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        suppressVoiceGateUntil = nil
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        await stopStopPhraseWindow()

        let active = turnCoordinator.cancelActiveTurn()
        // stop 必须与 interrupt 一样先截断播放/合成，再等待播放协程退出；
        // 否则 waitForTurnPlaybackEnd 对 cancellation 无感，会把 stop 挂到自然播完。
        await audioIO.flush()
        await ttsProvider.cancelAll()

        if let turnID = active.cancelledTurnID {
            await cancelRuntimeAndPlayback(turnID: turnID)
            emitSafeTurnExitEvents(hadStartedAssistantSpeech: active.shouldEmitAssistantSpeechEnded)
            archiveTurnIfNeeded(turnID)
        }
        for (turnID, _) in runtimes {
            await cancelRuntimeAndPlayback(turnID: turnID)
        }
        runtimes.removeAll()

        voiceGate.reset()
        if let detector = voiceGate as? SpeechDetectorGate {
            await detector.stop()
        }

        await session?.close()
        session = nil
        await audioIO.stop()

        playbackActive = false
        connectionState = .lost
        updateGateState(resolvedClosedGateState())
        emitCurrentDiagnostics()
        isStopping = false
    }

    // MARK: - Commands

    func setGazeDecision(_ decision: GazeGateDecision) async {
        guard gazeDecision != decision else { return }
        gazeDecision = decision
        if decision == .paused {
            voiceGate.reset()
            bargeInDetector.reset()
            bargeInPreRoll.clear()
            await stopStopPhraseWindow()
            updateGateState(resolvedClosedGateState())
            await closeSessionForPausedOrMuted()
        } else {
            if gateState.isUploading && !isMuted {
                updateGateState(.open(threshold: currentThreshold()))
            } else {
                updateGateState(resolvedClosedGateState())
            }
            await resumeSessionIfNeeded()
        }
        emitCurrentDiagnostics()
    }

    func setUserLookingAtScreen(_ isLooking: Bool?) async {
        let now = clock.now.timeIntervalSince1970
        gazeTracker.update(isLooking: isLooking, at: now)
        if playbackActive,
           (isStopPhraseListening || isStopPhraseWindowStarting),
           gazeTracker.isEffectivelyLooking(at: now, graceDuration: config.bargeInParams.gazeGraceDuration)
        {
            await stopStopPhraseWindow()
        }
        emitCurrentDiagnostics()
    }

    func setMuted(_ muted: Bool) async {
        guard isMuted != muted else { return }
        isMuted = muted
        if muted {
            voiceGate.reset()
            bargeInDetector.reset()
            bargeInPreRoll.clear()
            await stopStopPhraseWindow()
            updateGateState(resolvedClosedGateState())
            await closeSessionForPausedOrMuted()
        } else {
            updateGateState(resolvedClosedGateState())
            await resumeSessionIfNeeded()
        }
        emitCurrentDiagnostics()
    }

    func interrupt() async {
        await interruptActiveTurn(markPlaybackStopped: true)
    }

    func holdReplies() {
        // 005 RH-1–RH-5 的安全空操作桩；Phase 4 不改变播放行为。
        repliesHeld = true
    }

    func releaseReplies(discardingTurnsStartedBefore t: TimeInterval) {
        // 005 RH-1–RH-5 的安全空操作桩；Phase 4 不改变播放行为。
        repliesHeld = false
    }

    // MARK: - Diagnostics API

    func currentDiagnostics() -> ConversationDiagnosticsSnapshot {
        makeDiagnosticsSnapshot()
    }

    func inputChunkCount() -> Int {
        processedInputChunkCount
    }

    func activePlaybackTaskCount() -> Int {
        runtimes.values.reduce(into: 0) { count, runtime in
            if runtime.playbackTask != nil { count += 1 }
        }
    }

    func recordThinkingShown(at timestamp: TimeInterval) {
        let candidates = turnOrder.reversed().filter { turnID in
            guard let metrics = metricsByTurn[turnID] else { return false }
            return metrics.userStoppedAt != nil && metrics.thinkingShownAt == nil
        }
        guard let turnID = candidates.first else { return }
        mutateMetrics(turnID: turnID) { metrics in
            metrics.thinkingShownAt = timestamp
        }
        emitCurrentDiagnostics()
    }

    func updateVoiceGateKind(_ kind: VoiceGateKind) async {
        guard config.voiceGateKind != kind else { return }
        if let detector = voiceGate as? SpeechDetectorGate {
            await detector.stop()
        }
        config.voiceGateKind = kind
        voiceGate = voiceGateFactory(kind, config.voiceGateParams)
        voiceGate.reset()
        if isStarted, let detector = voiceGate as? SpeechDetectorGate {
            await detector.start()
        }
        updateGateState(resolvedClosedGateState())
        emitCurrentDiagnostics()
    }

    func updateVoiceGateParams(_ params: VoiceGateParams) async {
        let oldPreRoll = config.voiceGateParams.preRollDuration
        config.voiceGateParams = params
        if params.preRollDuration != oldPreRoll {
            bargeInPreRoll = PreRollBuffer(maxDuration: params.preRollDuration)
        }
        let kind = config.voiceGateKind
        if let detector = voiceGate as? SpeechDetectorGate {
            detector.params = params
        } else if var energyGate = voiceGate as? EnergyVoiceGate {
            energyGate.params = params
            voiceGate = energyGate
        } else {
            voiceGate = voiceGateFactory(kind, params)
            if gateState.isUploading {
                updateGateState(resolvedClosedGateState())
            }
        }
        emitCurrentDiagnostics()
    }

    func updateBargeInParams(_ params: BargeInParams) async {
        let oldPhrases = config.bargeInParams.stopPhrases
        config.bargeInParams = params
        bargeInDetector.consecutiveSpeechDuration = params.consecutiveSpeechDuration
        if isStopPhraseListening, oldPhrases != params.stopPhrases {
            await stopPhraseRecognizer?.startListening(stopPhrases: params.stopPhrases)
        }
        emitCurrentDiagnostics()
    }

    func updatePlaybackGain(_ gain: Float) async {
        config.playbackGain = min(1.0, max(0.0, gain))
        await audioIO.setPlaybackGain(config.playbackGain)
        emitCurrentDiagnostics()
    }

    func resetDiagnostics() {
        latencyRecorder = LatencyRecorder()
        uploadedAudioBytes = 0
        lastErrorMessage = nil
        latestInputLevelDB = -120.0
        emitCurrentDiagnostics()
    }

    func reconnectNow() async {
        guard isStarted, !isMuted, gazeDecision != .paused, !isInterruptedBySystem else { return }
        if reconnectTask != nil, isReconnecting {
            return
        }
        scheduleReconnectLoop(reasonError: nil, closeExistingSession: true)
        await reconnectTask?.value
    }

    // MARK: - Input / gate

    private func startInputLoop() {
        inputTask?.cancel()
        inputTask = Task { [weak self] in
            guard let self else { return }
            for await chunk in self.audioIO.input {
                if Task.isCancelled { break }
                await self.processInputChunk(chunk)
            }
        }
    }

    private func processInputChunk(_ chunk: AudioChunk) async {
        guard isStarted, !isStopping else { return }
        defer { processedInputChunkCount += 1 }
        let measurement = EnergyVoiceGate.measureSignal(chunk)
        latestInputLevelDB = measurement.dbfs

        guard !isMuted, gazeDecision != .paused else {
            emitCurrentDiagnostics()
            return
        }
        guard !isReconnecting, connectionState == .connected, session != nil else {
            // Reconnect scheduling/cleanup/backoff/connecting/lost input is measurement-only.
            // In particular it must not open the local gate or create a turn that a replacement
            // session would later commit as cross-disconnect residue. If an older lifecycle bug
            // left the gate open, close it defensively at this boundary.
            if gateState.isUploading {
                voiceGate.reset()
                updateGateState(resolvedClosedGateState())
            }
            emitCurrentDiagnostics()
            return
        }
        guard inputDiscardDepth == 0 else {
            // Input arriving inside an interrupt/route discard linearization window is neither
            // old-turn audio nor safe new-turn input yet: accepting it into the closed gate could
            // make it open before clearInputBuffer() has actually been issued.
            emitCurrentDiagnostics()
            return
        }

        // 1b 命中停口令后的尾音抑制窗口（默认 0.8 s），防半句命中后的尾音意外开启新轮云端对话
        let now = clock.now.timeIntervalSince1970
        if let until = suppressVoiceGateUntil {
            if now < until {
                voiceGate.reset()
                bargeInDetector.reset()
                bargeInPreRoll.clear()
                if isStopPhraseListening || isStopPhraseWindowStarting {
                    await stopStopPhraseWindow()
                }
                updateGateState(resolvedClosedGateState())
                emitCurrentDiagnostics()
                return
            } else {
                suppressVoiceGateUntil = nil
            }
        }

        if playbackActive {
            await processPlaybackInputChunk(chunk)
            return
        }

        if bargeInDetector.accumulatedSpeechDuration > 0 || bargeInDetector.hasTriggeredForCurrentPlayback {
            bargeInDetector.reset()
        }
        bargeInPreRoll.clear()
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false

        let active1aTurnID: UUID? = {
            guard let turnID = bargeIn1aListeningTurnID,
                  turnCoordinator.phase == .listening,
                  turnCoordinator.activeTurnID == turnID
            else { return nil }
            return turnID
        }()
        if active1aTurnID == nil {
            bargeIn1aListeningTurnID = nil
            if isStopPhraseListening || isStopPhraseWindowStarting {
                await stopStopPhraseWindow()
            }
        } else if case .playback1b = stopPhraseWindowMode {
            await stopStopPhraseWindow()
        }

        let threshold = currentThreshold()
        let decision = voiceGate.process(chunk, threshold: threshold)
        switch decision {
        case .stayClosed:
            let closedState = resolvedClosedGateState()
            if case .open = gateState {
                updateGateState(closedState)
            } else if gateState != closedState, !gateState.isUploading {
                updateGateState(closedState)
            }

        case .open(let preRoll):
            guard await beginUserSpeechLocally(openGateBeforeUserSpeechStarted: true) else {
                voiceGate.reset()
                updateGateState(resolvedClosedGateState())
                break
            }
            for buffered in preRoll {
                await sendIfAllowed(buffered)
            }
            if let turnID = bargeIn1aListeningTurnID,
               turnCoordinator.activeTurnID == turnID,
               isStopPhraseListening,
               stopPhraseWindowMode == .postBargeIn1a(turnID: turnID),
               let recognizer = stopPhraseRecognizer
            {
                for buffered in preRoll {
                    guard isStopPhraseListening, stopPhraseWindowMode == .postBargeIn1a(turnID: turnID) else { break }
                    await recognizer.append(buffered)
                }
                lastStopPhraseTranscript = await recognizer.lastTranscript
                let latestStatus = await recognizer.status
                cachedStopPhraseStatus = latestStatus
                isStopPhraseListening = (latestStatus == .listening)
                if !isStopPhraseListening {
                    stopPhraseWindowMode = .inactive
                }
            }

        case .forward:
            if gateState != .open(threshold: threshold) {
                updateGateState(.open(threshold: threshold))
            }
            await sendIfAllowed(chunk)
            if let turnID = bargeIn1aListeningTurnID,
               turnCoordinator.activeTurnID == turnID
            {
                if isStopPhraseListening,
                   stopPhraseWindowMode == .postBargeIn1a(turnID: turnID),
                   let recognizer = stopPhraseRecognizer
                {
                    await recognizer.append(chunk)
                    lastStopPhraseTranscript = await recognizer.lastTranscript
                    let latestStatus = await recognizer.status
                    cachedStopPhraseStatus = latestStatus
                    isStopPhraseListening = (latestStatus == .listening)
                    if !isStopPhraseListening {
                        stopPhraseWindowMode = .inactive
                        if isSpeechMeasurement(measurement, threshold: threshold) {
                            bargeIn1aListeningTurnID = nil
                        }
                    }
                } else if isSpeechMeasurement(measurement, threshold: threshold) {
                    // 识别器中途已退回 .idle 且用户仍在继续说话：端侧转写必然残缺，取消本轮纯停口令拦截资格
                    bargeIn1aListeningTurnID = nil
                }
            }

        case .close:
            updateGateState(resolvedClosedGateState())
            if await interceptPureStopPhraseAfterBargeIn1aIfNeeded() {
                emitCurrentDiagnostics()
                return
            }
            endUserSpeechLocally()
            await finishUserTurnIfConnected()
        }
        emitCurrentDiagnostics()
    }

    private func processPlaybackInputChunk(_ chunk: AudioChunk) async {
        bargeInPreRoll.append(chunk)
        guard let activeTurnID = turnCoordinator.activeTurnID else {
            bargeInDetector.reset()
            if isStopPhraseListening || isStopPhraseWindowStarting {
                await stopStopPhraseWindow()
            }
            updateGateState(resolvedClosedGateState())
            emitCurrentDiagnostics()
            return
        }

        let eligibility = await evaluateBargeInEligibility(turnID: activeTurnID)
        guard isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isReconnecting,
              connectionState == .connected,
              inputDiscardDepth == 0,
              playbackActive,
              turnCoordinator.activeTurnID == activeTurnID
        else {
            emitCurrentDiagnostics()
            return
        }

        latestEstimatedRemainingPlaybackDuration = eligibility.remaining
        latestIsResponseTextStreaming = eligibility.isStreaming

        guard eligibility.eligible else {
            bargeInDetector.reset()
            if isStopPhraseListening || isStopPhraseWindowStarting {
                await stopStopPhraseWindow()
            }
            updateGateState(resolvedClosedGateState())
            emitCurrentDiagnostics()
            return
        }

        let now = clock.now.timeIntervalSince1970
        let isLooking = gazeTracker.isEffectivelyLooking(
            at: now,
            graceDuration: config.bargeInParams.gazeGraceDuration
        )

        if isLooking {
            // 1a 轨：注视小瓜 + 播放期声学打断（≥ 250 ms）
            if isStopPhraseListening || isStopPhraseWindowStarting {
                await stopStopPhraseWindow()
                guard isStarted,
                      !isStopping,
                      !isMuted,
                      gazeDecision != .paused,
                      !isReconnecting,
                      connectionState == .connected,
                      inputDiscardDepth == 0,
                      playbackActive,
                      turnCoordinator.activeTurnID == activeTurnID
                else {
                    emitCurrentDiagnostics()
                    return
                }
            }
            updateGateState(resolvedClosedGateState())
            let decision = bargeInDetector.process(
                chunk,
                isPlaying: true,
                voiceGateParams: config.voiceGateParams
            )
            if case .triggered(let source) = decision {
                let preRoll = bargeInPreRoll.drain()
                await executeBargeIn1a(
                    source: source,
                    detectedAt: clock.now.timeIntervalSince1970,
                    preRoll: preRoll
                )
                return
            }
        } else {
            // 1b 轨：未注视小瓜 + 端侧中文停口令（PV-1 严禁上传云端）
            bargeInDetector.reset()
            updateGateState(resolvedClosedGateState())
            var didStartWindowNow = false
            if !isStopPhraseListening {
                didStartWindowNow = await startStopPhraseWindow(forTurnID: activeTurnID)
            }
            guard isStarted,
                  !isStopping,
                  !isMuted,
                  gazeDecision != .paused,
                  !isInterruptedBySystem,
                  !isReconnecting,
                  connectionState == .connected,
                  inputDiscardDepth == 0,
                  playbackActive,
                  turnCoordinator.activeTurnID == activeTurnID,
                  !gazeTracker.isEffectivelyLooking(
                      at: clock.now.timeIntervalSince1970,
                      graceDuration: config.bargeInParams.gazeGraceDuration
                  )
            else {
                emitCurrentDiagnostics()
                return
            }
            if isStopPhraseListening,
               stopPhraseWindowMode == .playback1b(turnID: activeTurnID),
               let recognizer = stopPhraseRecognizer
            {
                if didStartWindowNow {
                    // 启动/重启 1b 窗口时只读补喂 bargeInPreRoll（已包含本帧 chunk），防冷启动吞首字且不破坏 1a 预缓冲
                    let preRollChunks = bargeInPreRoll.snapshot()
                    if preRollChunks.isEmpty {
                        await recognizer.append(chunk)
                    } else {
                        for buffered in preRollChunks {
                            guard isStopPhraseListening,
                                  stopPhraseWindowMode == .playback1b(turnID: activeTurnID)
                            else { break }
                            await recognizer.append(buffered)
                        }
                    }
                } else {
                    await recognizer.append(chunk)
                }
                lastStopPhraseTranscript = await recognizer.lastTranscript
                let latestStatus = await recognizer.status
                cachedStopPhraseStatus = latestStatus
                isStopPhraseListening = (latestStatus == .listening)
                if !isStopPhraseListening {
                    stopPhraseWindowMode = .inactive
                }
            }
        }
        emitCurrentDiagnostics()
    }

    private func startStopPhraseSupport() {
        guard let recognizer = stopPhraseRecognizer else { return }
        stopPhraseMatchTask?.cancel()
        stopPhraseMatchTask = Task { [weak self] in
            guard let self else { return }
            for await match in recognizer.matches {
                if Task.isCancelled { break }
                await self.executeBargeIn1b(match: match)
            }
        }
        stopPhrasePrepareTask?.cancel()
        stopPhrasePrepareTask = Task { [weak self] in
            await recognizer.prepare()
            guard let self, !Task.isCancelled else { return }
            await self.refreshStopPhraseStatus()
        }
    }

    private func refreshStopPhraseStatus() async {
        guard let recognizer = stopPhraseRecognizer else { return }
        cachedStopPhraseStatus = await recognizer.status
        lastStopPhraseTranscript = await recognizer.lastTranscript
        emitCurrentDiagnostics()
    }

    @discardableResult
    private func startStopPhraseWindow(forTurnID expectedTurnID: UUID) async -> Bool {
        guard let recognizer = stopPhraseRecognizer else { return false }
        guard !isStopPhraseListening, !isStopPhraseWindowStarting else { return false }
        stopPhraseWindowGeneration &+= 1
        let generation = stopPhraseWindowGeneration
        isStopPhraseWindowStarting = true
        defer { isStopPhraseWindowStarting = false }

        await recognizer.startListening(stopPhrases: config.bargeInParams.stopPhrases)
        let currentStatus = await recognizer.status

        let stillAllowed = generation == stopPhraseWindowGeneration
            && isStarted
            && !isStopping
            && !isMuted
            && gazeDecision != .paused
            && !isInterruptedBySystem
            && !isReconnecting
            && connectionState == .connected
            && inputDiscardDepth == 0
            && playbackActive
            && turnCoordinator.activeTurnID == expectedTurnID
            && !gazeTracker.isEffectivelyLooking(
                at: clock.now.timeIntervalSince1970,
                graceDuration: config.bargeInParams.gazeGraceDuration
            )

        guard stillAllowed else {
            isStopPhraseListening = false
            stopPhraseWindowMode = .inactive
            if currentStatus == .listening {
                await recognizer.stopListening()
            }
            cachedStopPhraseStatus = await recognizer.status
            lastStopPhraseTranscript = await recognizer.lastTranscript
            return false
        }

        cachedStopPhraseStatus = currentStatus
        isStopPhraseListening = (currentStatus == .listening)
        stopPhraseWindowMode = isStopPhraseListening ? .playback1b(turnID: expectedTurnID) : .inactive
        return isStopPhraseListening
    }

    /// 1a 打断开启 Listening 后同步启动本地端侧停口令监听，供 voiceGate 关闭时拦截纯停口令（不触发 1b 二次打断）。
    /// 仅在端侧识别器真正进入 `.listening` 时才置位 `bargeIn1aListeningTurnID`，任何失败/降级出口均保持 `nil` 防读取过期转写。
    private func startPostBargeIn1aStopPhraseWindow(
        forTurnID expectedTurnID: UUID,
        preRoll: [AudioChunk]
    ) async {
        bargeIn1aListeningTurnID = nil
        guard let recognizer = stopPhraseRecognizer else { return }
        guard !isStopPhraseListening, !isStopPhraseWindowStarting else { return }
        stopPhraseWindowGeneration &+= 1
        let generation = stopPhraseWindowGeneration
        isStopPhraseWindowStarting = true
        defer { isStopPhraseWindowStarting = false }

        await recognizer.startListening(stopPhrases: config.bargeInParams.stopPhrases)
        let currentStatus = await recognizer.status

        let stillAllowed = generation == stopPhraseWindowGeneration
            && isStarted
            && !isStopping
            && !isMuted
            && gazeDecision != .paused
            && !isInterruptedBySystem
            && !isReconnecting
            && connectionState == .connected
            && !playbackActive
            && turnCoordinator.phase == .listening
            && turnCoordinator.activeTurnID == expectedTurnID

        guard stillAllowed else {
            isStopPhraseListening = false
            stopPhraseWindowMode = .inactive
            bargeIn1aListeningTurnID = nil
            if currentStatus == .listening {
                await recognizer.stopListening()
            }
            cachedStopPhraseStatus = await recognizer.status
            lastStopPhraseTranscript = await recognizer.lastTranscript
            return
        }

        cachedStopPhraseStatus = currentStatus
        isStopPhraseListening = (currentStatus == .listening)
        guard isStopPhraseListening else {
            stopPhraseWindowMode = .inactive
            bargeIn1aListeningTurnID = nil
            return
        }
        stopPhraseWindowMode = .postBargeIn1a(turnID: expectedTurnID)
        bargeIn1aListeningTurnID = expectedTurnID

        for buffered in preRoll {
            guard generation == stopPhraseWindowGeneration,
                  isStopPhraseListening,
                  stopPhraseWindowMode == .postBargeIn1a(turnID: expectedTurnID)
            else { break }
            await recognizer.append(buffered)
        }
        lastStopPhraseTranscript = await recognizer.lastTranscript
        let latestStatus = await recognizer.status
        cachedStopPhraseStatus = latestStatus
        isStopPhraseListening = (latestStatus == .listening)
        if !isStopPhraseListening {
            stopPhraseWindowMode = .inactive
        }
    }

    private func isSpeechMeasurement(
        _ measurement: (dbfs: Double, zcrFrequencyHz: Double),
        threshold: GateThreshold
    ) -> Bool {
        let thresholdDB = config.voiceGateParams.effectiveThresholdDB(for: threshold)
        return measurement.dbfs >= thresholdDB
            && measurement.zcrFrequencyHz >= config.voiceGateParams.minZCRFrequencyHz
            && measurement.zcrFrequencyHz <= config.voiceGateParams.maxZCRFrequencyHz
    }

    /// 1a 打断后的 Listening 轮在 voiceGate 关闭前核查端侧转写：若整句仅为纯停口令，拦截提交并平滑退出 Listening。
    private func interceptPureStopPhraseAfterBargeIn1aIfNeeded() async -> Bool {
        guard let turnID = bargeIn1aListeningTurnID,
              turnCoordinator.phase == .listening,
              turnCoordinator.activeTurnID == turnID
        else {
            bargeIn1aListeningTurnID = nil
            if case .postBargeIn1a = stopPhraseWindowMode {
                await stopStopPhraseWindow()
            }
            return false
        }

        bargeIn1aListeningTurnID = nil
        let transcript = await stopPhraseRecognizer?.lastTranscript
        await stopStopPhraseWindow()

        guard let transcript,
              StopPhraseMatcher.isStopPhraseOnly(transcript, phrases: config.bargeInParams.stopPhrases)
        else {
            return false
        }
        guard isStarted,
              !isStopping,
              turnCoordinator.phase == .listening,
              turnCoordinator.activeTurnID == turnID
        else {
            return true
        }

        let matcher = StopPhraseMatcher(phrases: config.bargeInParams.stopPhrases)
        let matched = matcher.match(in: transcript)
        lastStopPhraseTranscript = transcript
        if let matched {
            lastMatchedStopPhrase = matched
        }
        if var record = debugRecords[turnID], let matched {
            record.bargeInTrigger = .stopPhrase(matched)
            debugRecords[turnID] = record
        }

        _ = turnCoordinator.cancelActiveTurn()
        voiceGate.reset()
        updateGateState(resolvedClosedGateState())
        inputDiscardDepth += 1
        await session?.clearInputBuffer()
        await cancelRuntimeAndPlayback(turnID: turnID)
        inputDiscardDepth -= 1
        archiveTurnIfNeeded(turnID)

        guard isStarted, !isStopping else {
            return true
        }
        // 发出 .assistantSpeechInterrupted(.stopPhrase) 使情绪状态机从 Listening 平滑回到 Attending/Idle 且不破坏既有 pout
        emit(.assistantSpeechInterrupted(.stopPhrase))
        return true
    }

    private func stopStopPhraseWindow() async {
        stopPhraseWindowGeneration &+= 1
        stopPhraseWindowMode = .inactive
        bargeIn1aListeningTurnID = nil
        guard let recognizer = stopPhraseRecognizer else {
            isStopPhraseListening = false
            return
        }
        let shouldStop = isStopPhraseListening || isStopPhraseWindowStarting
        isStopPhraseListening = false
        if shouldStop {
            await recognizer.stopListening()
        }
        cachedStopPhraseStatus = await recognizer.status
        lastStopPhraseTranscript = await recognizer.lastTranscript
    }

    private func evaluateBargeInEligibility(
        turnID: UUID
    ) async -> (eligible: Bool, remaining: TimeInterval?, isStreaming: Bool) {
        guard let initialRuntime = runtimes[turnID] else {
            return (false, 0, false)
        }
        if !initialRuntime.isResponseDone {
            return (true, nil, true)
        }
        let audioRemaining = await audioIO.remainingInterruptiblePlaybackDuration
        guard let runtime = runtimes[turnID] else {
            return (false, 0, false)
        }
        let secondsPerChar = max(0, config.bargeInParams.estimatedSecondsPerCharacter)
        let activeRemaining = runtime.activeSentenceRemaining?.remainingDuration ?? 0
        let unstartedRemaining = runtime.unstartedSentenceEstimates.values.reduce(0.0) { acc, item in
            switch item {
            case .textChars(let count):
                return acc + Double(count) * secondsPerChar
            case .exactAudio(let duration):
                return acc + (duration.isFinite ? max(0, duration) : 0)
            }
        }
        let splitterRemaining = Double(runtime.splitter.pendingSpeakableCharacterCount) * secondsPerChar
        let safeAudio = audioRemaining.isFinite ? max(0, audioRemaining) : 0
        let total = max(0, safeAudio + activeRemaining + unstartedRemaining + splitterRemaining)
        let minThreshold = config.bargeInParams.minRemainingPlaybackDuration
        let eligible = minThreshold <= 0 ? true : (total + 1e-9 >= minThreshold)
        return (eligible, total, false)
    }

    /// 1a 轨打断（B-4 严格调用序 + E-2 严格事件序 + 本地声学 forceOpen 续传 preRoll）。
    private func executeBargeIn1a(
        source: BargeInSource,
        detectedAt: TimeInterval,
        preRoll: [AudioChunk]
    ) async {
        let superseded = turnCoordinator.cancelActiveTurn()
        let oldTurnID = superseded.cancelledTurnID
        let hadStartedSpeech = superseded.shouldEmitAssistantSpeechEnded

        playbackActive = false
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        voiceGate.reset()
        updateGateState(resolvedClosedGateState())
        inputDiscardDepth += 1
        defer { inputDiscardDepth -= 1 }

        if let oldTurnID {
            mutateMetrics(turnID: oldTurnID) { metrics in
                metrics.bargeInDetectedAt = detectedAt
            }
            if var record = debugRecords[oldTurnID] {
                record.bargeInTrigger = (source == .localVoice) ? .userAcoustic : .serverEvent
                debugRecords[oldTurnID] = record
            }
        }

        await stopStopPhraseWindow()
        await audioIO.flush()
        if let oldTurnID {
            mutateMetrics(turnID: oldTurnID) { metrics in
                metrics.playbackStoppedAt = clock.now.timeIntervalSince1970
            }
        }
        await ttsProvider.cancelAll()
        await session?.cancelResponse()
        await session?.clearInputBuffer()
        if let oldTurnID {
            await cancelRuntimeAndPlayback(turnID: oldTurnID)
            archiveTurnIfNeeded(oldTurnID)
        }

        guard isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isInterruptedBySystem,
              !isReconnecting,
              connectionState == .connected,
              session != nil
        else {
            if hadStartedSpeech {
                emit(.assistantSpeechEnded)
                emit(.assistantSpeechInterrupted(.userBargeIn))
            }
            emitCurrentDiagnostics()
            return
        }

        if source == .localVoice {
            voiceGate.forceOpen()
            updateGateState(.open(threshold: currentThreshold()))
        }

        let now = clock.now.timeIntervalSince1970
        let result = turnCoordinator.beginUserSpeech()
        if result.isNewListeningTurn {
            emit(.userSpeechStarted)
            createTurnArtifacts(turnID: result.turnID, startedAt: now)
        }
        if hadStartedSpeech {
            emit(.assistantSpeechEnded)
            emit(.assistantSpeechInterrupted(.userBargeIn))
        }

        if source == .localVoice {
            for buffered in preRoll {
                await sendIfAllowed(buffered)
            }
        }
        if turnCoordinator.phase == .listening, turnCoordinator.activeTurnID == result.turnID {
            await startPostBargeIn1aStopPhraseWindow(forTurnID: result.turnID, preRoll: preRoll)
        }
        emitCurrentDiagnostics()
    }

    /// 1b 轨端侧停口令打断（B-4 严格调用序 + 静默停播不开启新轮 + 尾音抑制窗口）。
    private func executeBargeIn1b(match: StopPhraseMatch) async {
        guard isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isInterruptedBySystem,
              isStopPhraseListening,
              case .playback1b = stopPhraseWindowMode,
              playbackActive,
              let oldTurnID = turnCoordinator.activeTurnID
        else { return }

        let eligibility = await evaluateBargeInEligibility(turnID: oldTurnID)
        guard eligibility.eligible,
              isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isInterruptedBySystem,
              isStopPhraseListening,
              case .playback1b = stopPhraseWindowMode,
              playbackActive,
              turnCoordinator.activeTurnID == oldTurnID
        else { return }

        let superseded = turnCoordinator.cancelActiveTurn()
        let hadStartedSpeech = superseded.shouldEmitAssistantSpeechEnded

        playbackActive = false
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        let suppression = config.bargeInParams.postStopPhraseSuppressionDuration
        if suppression.isFinite, suppression > 0 {
            suppressVoiceGateUntil = clock.now.timeIntervalSince1970 + suppression
        } else {
            suppressVoiceGateUntil = nil
        }
        lastMatchedStopPhrase = match.matchedPhrase
        lastStopPhraseTranscript = match.transcript
        mutateMetrics(turnID: oldTurnID) { metrics in
            metrics.bargeInDetectedAt = match.detectedAt
        }
        if var record = debugRecords[oldTurnID] {
            record.bargeInTrigger = .stopPhrase(match.matchedPhrase)
            debugRecords[oldTurnID] = record
        }
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        voiceGate.reset()
        updateGateState(resolvedClosedGateState())
        inputDiscardDepth += 1
        defer { inputDiscardDepth -= 1 }

        await stopStopPhraseWindow()
        await audioIO.flush()
        mutateMetrics(turnID: oldTurnID) { metrics in
            metrics.playbackStoppedAt = clock.now.timeIntervalSince1970
        }
        await ttsProvider.cancelAll()
        await session?.cancelResponse()
        await session?.clearInputBuffer()
        await cancelRuntimeAndPlayback(turnID: oldTurnID)
        archiveTurnIfNeeded(oldTurnID)

        if hadStartedSpeech {
            emit(.assistantSpeechEnded)
            emit(.assistantSpeechInterrupted(.stopPhrase))
        }
        emitCurrentDiagnostics()
    }

    private func currentThreshold() -> GateThreshold {
        if playbackActive {
            return .playback
        }
        return gazeDecision == .raised ? .raised : .normal
    }

    private func resolvedClosedGateState() -> GateState {
        if isMuted {
            return .muted
        }
        if gazeDecision == .paused {
            return .paused
        }
        return .closed(threshold: currentThreshold())
    }

    private func sendIfAllowed(_ chunk: AudioChunk) async {
        // PV-1 绝对隐私红线：仅 open + connected + session 非空且不在 reconnect 丢弃边界内允许发送。
        guard gateState.isUploading,
              !isReconnecting,
              connectionState == .connected,
              let session
        else { return }

        do {
            try await session.send(chunk)
            uploadedAudioBytes += Int64(chunk.byteCount)
        } catch {
            lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
            emitCurrentDiagnostics()
        }
    }

    private func finishUserTurnIfConnected() async {
        // Defensive boundary: a close edge left over from a discarded/reconnected gate must
        // never commit audio that no longer belongs to an active local turn.
        guard turnCoordinator.activeTurnID != nil,
              !isReconnecting,
              connectionState == .connected,
              let session
        else { return }

        do {
            try await session.finishUserTurn()
        } catch {
            lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
            emitCurrentDiagnostics()
            if isConnectionCompromised(error) {
                await handleOutputStreamFailure(error: error, generation: sessionGeneration)
            }
        }
    }

    private func isConnectionCompromised(_ error: any Error) -> Bool {
        if error is WebSocketTransportError {
            return true
        }
        guard let realtimeError = error as? RealtimeError else { return false }
        switch realtimeError {
        case .notConnected, .network:
            return true
        case .authFailed, .rateLimited, .unsupportedConfiguration, .server:
            return false
        }
    }

    /// 同步完成旧轮资源清理后再开启新轮，确保：
    /// 1) 旧轮已彻底截断且不会误杀新轮播放/回答；
    /// 2) 严格遵守 E-2：先发新轮 `.userSpeechStarted`，紧接着仅当旧轮曾进入播报时发旧轮 `.assistantSpeechEnded`（抢占 `.thinking` 不发幽灵 `.assistantSpeechStarted`）。
    @discardableResult
    private func beginUserSpeechLocally(openGateBeforeUserSpeechStarted: Bool = false) async -> Bool {
        if turnCoordinator.phase == .listening, turnCoordinator.activeTurnID != nil {
            if openGateBeforeUserSpeechStarted {
                updateGateState(.open(threshold: currentThreshold()))
            }
            return true
        }

        var supersededHadStartedSpeech: Bool?
        if turnCoordinator.activeTurnID != nil {
            let superseded = turnCoordinator.cancelActiveTurn()
            if let oldTurnID = superseded.cancelledTurnID {
                supersededHadStartedSpeech = superseded.shouldEmitAssistantSpeechEnded
                inputDiscardDepth += 1
                defer { inputDiscardDepth -= 1 }
                await cleanupSupersededTurnResources(oldTurnID)
            }
        }

        guard isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isInterruptedBySystem,
              !isReconnecting,
              connectionState == .connected,
              session != nil
        else {
            if let hadStarted = supersededHadStartedSpeech {
                emitSafeTurnExitEvents(hadStartedAssistantSpeech: hadStarted)
            }
            return false
        }

        if openGateBeforeUserSpeechStarted {
            updateGateState(.open(threshold: currentThreshold()))
        }

        let now = clock.now.timeIntervalSince1970
        let result = turnCoordinator.beginUserSpeech()
        guard result.isNewListeningTurn else { return true }

        emit(.userSpeechStarted)
        createTurnArtifacts(turnID: result.turnID, startedAt: now)
        if supersededHadStartedSpeech == true {
            emit(.assistantSpeechEnded)
        }
        return true
    }

    private func cleanupSupersededTurnResources(_ turnID: UUID) async {
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        await stopStopPhraseWindow()
        await audioIO.flush()
        mutateMetrics(turnID: turnID) { metrics in
            metrics.playbackStoppedAt = clock.now.timeIntervalSince1970
        }
        await ttsProvider.cancelAll()
        await session?.cancelResponse()
        await session?.clearInputBuffer()
        await cancelRuntimeAndPlayback(turnID: turnID)
        if turnCoordinator.phase != .speaking {
            playbackActive = false
        }
        archiveTurnIfNeeded(turnID)
    }

    private func endUserSpeechLocally() {
        guard let turnID = turnCoordinator.activeTurnID else { return }
        let now = clock.now.timeIntervalSince1970
        mutateMetrics(turnID: turnID) { metrics in
            if metrics.userStoppedAt == nil {
                metrics.userStoppedAt = now
            }
        }
        if turnCoordinator.markUserSpeechEnded(for: turnID) {
            emit(.userSpeechEnded)
        }
    }

    // MARK: - Realtime output

    private func startOutputLoop(session: any RealtimeTextSession, generation: UInt64) {
        outputTask?.cancel()
        let output = session.output
        outputTask = Task { [weak self] in
            guard let self else { return }
            do {
                for try await item in output {
                    if Task.isCancelled { break }
                    await self.handleRealtimeOutput(item, generation: generation)
                }
                if !Task.isCancelled {
                    await self.handleOutputStreamFailure(error: nil, generation: generation)
                }
            } catch {
                if !Task.isCancelled {
                    await self.handleOutputStreamFailure(error: error, generation: generation)
                }
            }
        }
    }

    private func handleRealtimeOutput(_ output: RealtimeOutput, generation: UInt64) async {
        guard generation == sessionGeneration, isStarted, !isStopping else { return }

        switch output {
        case .speechStarted:
            await handleServerSpeechStarted()

        case .speechEnded:
            handleServerSpeechEnded()

        case .userTranscript(let transcript, let isFinal):
            guard let turnID = turnCoordinator.activeTurnID else { return }
            emit(.userTranscript(transcript, isFinal: isFinal))
            if var record = debugRecords[turnID] {
                // partial transcript 是截至当前的累积快照（不是 delta）；每次都用最新快照覆盖，
                // final 也保持精确覆盖为最终文本。
                record.userTranscript = transcript
                debugRecords[turnID] = record
            }

        case .textDelta(let delta):
            guard turnCoordinator.phase == .thinking || turnCoordinator.phase == .speaking else { return }
            guard let turnID = turnCoordinator.activeTurnID, turnCoordinator.isActive(turnID) else { return }
            if metricsByTurn[turnID]?.firstTextAt == nil {
                mutateMetrics(turnID: turnID) { metrics in
                    metrics.firstTextAt = clock.now.timeIntervalSince1970
                }
            }
            guard var runtime = runtimes[turnID] else { return }
            if var record = debugRecords[turnID] {
                record.rawAssistantText += delta
                debugRecords[turnID] = record
            }
            let segments = runtime.parser.feed(delta)
            let warningTags = runtime.parser.warnings.map(\.rawTag)
            runtimes[turnID] = runtime
            if var record = debugRecords[turnID] {
                record.tagWarnings = warningTags
                debugRecords[turnID] = record
            }
            await processTaggedSegments(segments, turnID: turnID)

        case .responseDone:
            guard turnCoordinator.phase == .thinking || turnCoordinator.phase == .speaking else { return }
            guard let turnID = turnCoordinator.activeTurnID, turnCoordinator.isActive(turnID) else { return }
            await finishTextPipeline(turnID: turnID)

        case .error(let realtimeError):
            lastErrorMessage = SecretRedactor.sanitizedErrorMessage(realtimeError)
            emitCurrentDiagnostics()
            await handleOutputStreamFailure(error: realtimeError, generation: generation)
        }
    }

    private func handleServerSpeechStarted() async {
        if turnCoordinator.phase == .listening, turnCoordinator.activeTurnID != nil {
            return
        }
        if playbackActive {
            guard let activeTurnID = turnCoordinator.activeTurnID else { return }
            let eligibility = await evaluateBargeInEligibility(turnID: activeTurnID)
            guard eligibility.eligible,
                  isStarted,
                  !isStopping,
                  !isMuted,
                  gazeDecision != .paused,
                  !isInterruptedBySystem,
                  playbackActive,
                  turnCoordinator.activeTurnID == activeTurnID
            else { return }
            let now = clock.now.timeIntervalSince1970
            guard gazeTracker.isEffectivelyLooking(
                at: now,
                graceDuration: config.bargeInParams.gazeGraceDuration
            ) else { return }
            if case .triggered(let source) = bargeInDetector.processServerSpeechStarted(isPlaying: true) {
                await executeBargeIn1a(source: source, detectedAt: now, preRoll: [])
            }
            return
        }
        var supersededHadStartedSpeech: Bool?
        if turnCoordinator.activeTurnID != nil {
            let superseded = turnCoordinator.cancelActiveTurn()
            if let oldTurnID = superseded.cancelledTurnID {
                supersededHadStartedSpeech = superseded.shouldEmitAssistantSpeechEnded
                inputDiscardDepth += 1
                defer { inputDiscardDepth -= 1 }
                await cleanupSupersededTurnResources(oldTurnID)
            }
        }

        guard isStarted, !isStopping, !isMuted, gazeDecision != .paused, !isInterruptedBySystem else {
            if let hadStarted = supersededHadStartedSpeech {
                emitSafeTurnExitEvents(hadStartedAssistantSpeech: hadStarted)
            }
            return
        }
        if turnCoordinator.phase == .listening, turnCoordinator.activeTurnID != nil {
            if supersededHadStartedSpeech == true {
                emit(.assistantSpeechEnded)
            }
            return
        }
        let result = turnCoordinator.beginUserSpeech()
        guard result.isNewListeningTurn else { return }
        let now = clock.now.timeIntervalSince1970
        emit(.userSpeechStarted)
        createTurnArtifacts(turnID: result.turnID, startedAt: now)
        if supersededHadStartedSpeech == true {
            emit(.assistantSpeechEnded)
        }
    }

    private func handleServerSpeechEnded() {
        guard let turnID = turnCoordinator.activeTurnID else { return }
        let now = clock.now.timeIntervalSince1970
        mutateMetrics(turnID: turnID) { metrics in
            metrics.serverSpeechEndAt = now
            if metrics.userStoppedAt == nil {
                metrics.userStoppedAt = now
            }
        }
        if turnCoordinator.markUserSpeechEnded(for: turnID) {
            emit(.userSpeechEnded)
        }
    }

    private func processTaggedSegments(_ segments: [TaggedSegment], turnID: UUID) async {
        guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }

        for segment in segments {
            guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }
            switch segment {
            case .userEmotion(let emotion):
                emit(.userEmotion(emotion))
                if var record = debugRecords[turnID] {
                    record.userEmotion = emotion
                    debugRecords[turnID] = record
                }

            case .command(let command):
                emit(.assistantCommand(command))
                if var record = debugRecords[turnID], !record.commandTags.contains(command) {
                    record.commandTags.append(command)
                    debugRecords[turnID] = record
                }

            case .text(let text):
                emit(.assistantText(text))
                if var record = debugRecords[turnID] {
                    record.assistantText += text
                    debugRecords[turnID] = record
                }

            case .emotion(let emotion):
                if var record = debugRecords[turnID], !record.emotionTags.contains(emotion) {
                    record.emotionTags.append(emotion)
                    debugRecords[turnID] = record
                }

            case .action(let action):
                if var record = debugRecords[turnID], !record.actionTags.contains(action) {
                    record.actionTags.append(action)
                    debugRecords[turnID] = record
                }
            }

            // 就地更新 splitter 并立即落盘，严禁跨 await 持有 TurnRuntime 值副本写回（B-3）。
            let sentences = runtimes[turnID]?.splitter.feed(segment) ?? []
            for sentence in sentences {
                guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }
                await enqueueSentence(sentence, turnID: turnID)
            }
        }
    }

    private func enqueueSentence(_ sentence: Sentence, turnID: UUID) async {
        guard turnCoordinator.isActive(turnID), let queue = runtimes[turnID]?.queue else { return }
        runtimes[turnID]?.unstartedSentenceEstimates[sentence.index] = .textChars(
            Self.speakableCharacterCount(sentence.text)
        )
        mutateMetrics(turnID: turnID) { metrics in
            if metrics.firstSentenceAt == nil {
                metrics.firstSentenceAt = clock.now.timeIntervalSince1970
            }
        }
        await queue.enqueue(sentence)
    }

    private func finishTextPipeline(turnID: UUID) async {
        guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }
        let trailingSegments = runtimes[turnID]?.parser.finish() ?? []
        if let warningTags = runtimes[turnID]?.parser.warnings.map(\.rawTag),
           var record = debugRecords[turnID]
        {
            record.tagWarnings = warningTags
            debugRecords[turnID] = record
        }
        if !trailingSegments.isEmpty {
            await processTaggedSegments(trailingSegments, turnID: turnID)
        }

        guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }
        let finalSentences = runtimes[turnID]?.splitter.finish() ?? []
        if let actions = runtimes[turnID]?.splitter.trailingActions {
            runtimes[turnID]?.trailingActions = actions
        }
        let queue = runtimes[turnID]?.queue
        for sentence in finalSentences {
            guard turnCoordinator.isActive(turnID), runtimes[turnID] != nil else { return }
            await enqueueSentence(sentence, turnID: turnID)
        }
        await queue?.finish()
        runtimes[turnID]?.isResponseDone = true
    }

    private static func speakableCharacterCount(_ text: String) -> Int {
        text.reduce(into: 0) { count, ch in
            if ch.isLetter || ch.isNumber { count += 1 }
        }
    }

    private func markSentencePrefetched(turnID: UUID, sentenceIndex: Int, totalDuration: TimeInterval) {
        guard runtimes[turnID]?.unstartedSentenceEstimates[sentenceIndex] != nil else { return }
        let safeDuration = totalDuration.isFinite ? max(0, totalDuration) : 0
        runtimes[turnID]?.unstartedSentenceEstimates[sentenceIndex] = .exactAudio(safeDuration)
    }

    // MARK: - Playback pipeline（D4：串行播放 + 最多预取 1 句）

    private func createTurnArtifacts(turnID: UUID, startedAt: TimeInterval) {
        if metricsByTurn[turnID] == nil {
            metricsByTurn[turnID] = TurnMetrics(
                turnID: turnID,
                driverID: config.driverID,
                isPeakHour: TurnMetrics.isPeakHour(for: clock.now)
            )
        }
        if debugRecords[turnID] == nil {
            debugRecords[turnID] = TurnDebugRecord(
                turnID: turnID,
                startedAt: startedAt,
                metrics: metricsByTurn[turnID] ?? TurnMetrics(turnID: turnID, driverID: config.driverID)
            )
        }
        if !turnOrder.contains(turnID) {
            turnOrder.append(turnID)
            while turnOrder.count > config.maxRecentTurns {
                let removed = turnOrder.removeFirst()
                if removed != turnCoordinator.activeTurnID {
                    runtimes.removeValue(forKey: removed)
                    metricsByTurn.removeValue(forKey: removed)
                    debugRecords.removeValue(forKey: removed)
                }
            }
        }

        if runtimes[turnID] == nil {
            var runtime = TurnRuntime(turnID: turnID)
            let queue = runtime.queue
            runtime.playbackTask = Task { [weak self] in
                await self?.runPlaybackLoop(turnID: turnID, queue: queue)
            }
            runtimes[turnID] = runtime
        }
    }

    private func runPlaybackLoop(turnID: UUID, queue: SentenceQueue) async {
        guard var currentSentence = await queue.next() else {
            await finishTurnPlayback(turnID: turnID)
            return
        }

        var currentPrefetched: PrefetchedSentence? = nil
        while true {
            guard turnCoordinator.isActive(turnID), isStarted, !isStopping else { return }

            let followingSentenceTask = Task { await queue.next() }
            let prefetchTask = Task { [weak self, ttsProvider] () -> PrefetchedSentence? in
                guard !Task.isCancelled,
                      let nextSentence = await followingSentenceTask.value,
                      !Task.isCancelled
                else { return nil }
                guard let self, await self.isTurnActiveForPrefetch(turnID) else { return nil }
                do {
                    let chunks = try await Self.collectTTSChunks(
                        from: ttsProvider.synthesize(nextSentence.text, emotion: nextSentence.emotion)
                    )
                    let totalDuration = chunks.reduce(0.0) { acc, chunk in
                        acc + (chunk.duration.isFinite ? max(0, chunk.duration) : 0)
                    }
                    await self.markSentencePrefetched(
                        turnID: turnID,
                        sentenceIndex: nextSentence.index,
                        totalDuration: totalDuration
                    )
                    return PrefetchedSentence(sentence: nextSentence, chunks: chunks, errorMessage: nil)
                } catch {
                    return PrefetchedSentence(
                        sentence: nextSentence,
                        chunks: [],
                        errorMessage: SecretRedactor.sanitizedErrorMessage(error)
                    )
                }
            }

            let outcome = await playSentence(
                currentSentence,
                turnID: turnID,
                prefetched: currentPrefetched
            )
            if outcome == .cancelled {
                followingSentenceTask.cancel()
                prefetchTask.cancel()
                return
            }

            guard let next = await prefetchTask.value else {
                await finishTurnPlayback(turnID: turnID)
                return
            }
            guard turnCoordinator.isActive(turnID) else { return }
            currentSentence = next.sentence
            currentPrefetched = next
        }
    }

    private func playSentence(
        _ sentence: Sentence,
        turnID: UUID,
        prefetched: PrefetchedSentence?
    ) async -> SentencePlayOutcome {
        guard turnCoordinator.isActive(turnID) else { return .cancelled }
        runtimes[turnID]?.unstartedSentenceEstimates.removeValue(forKey: sentence.index)

        if let prefetched {
            if let errorMessage = prefetched.errorMessage {
                runtimes[turnID]?.activeSentenceRemaining = nil
                recordSkippedSentence(turnID: turnID, errorMessage: errorMessage)
                return .skipped
            }
            if prefetched.chunks.isEmpty {
                runtimes[turnID]?.activeSentenceRemaining = nil
                return .completed
            }
            var remaining = prefetched.chunks.reduce(0.0) { acc, chunk in
                acc + (chunk.duration.isFinite ? max(0, chunk.duration) : 0)
            }
            runtimes[turnID]?.activeSentenceRemaining = .exact(remaining)
            for chunk in prefetched.chunks {
                guard turnCoordinator.isActive(turnID) else {
                    runtimes[turnID]?.activeSentenceRemaining = nil
                    return .cancelled
                }
                markFirstAudioChunkIfNeeded(turnID: turnID)
                emitSentencePlaybackEventsIfNeeded(turnID: turnID, sentence: sentence)
                await audioIO.enqueue(chunk, turnID: turnID, interruptible: true)
                remaining = max(0, remaining - (chunk.duration.isFinite ? max(0, chunk.duration) : 0))
                runtimes[turnID]?.activeSentenceRemaining = .exact(remaining)
                markTurnHasPlayedAudio(turnID)
            }
            runtimes[turnID]?.activeSentenceRemaining = nil
            await waitForTurnPlaybackEndCancellable(turnID: turnID)
            return turnCoordinator.isActive(turnID) ? .completed : .cancelled
        }

        let estimatedTotal = Double(Self.speakableCharacterCount(sentence.text))
            * max(0, config.bargeInParams.estimatedSecondsPerCharacter)
        var enqueuedSoFar: TimeInterval = 0
        runtimes[turnID]?.activeSentenceRemaining = .streaming(
            estimatedTotal: estimatedTotal,
            enqueuedSoFar: 0
        )

        do {
            var firstChunk = true
            for try await chunk in ttsProvider.synthesize(sentence.text, emotion: sentence.emotion) {
                guard turnCoordinator.isActive(turnID), !Task.isCancelled else {
                    runtimes[turnID]?.activeSentenceRemaining = nil
                    return .cancelled
                }
                if firstChunk {
                    markFirstAudioChunkIfNeeded(turnID: turnID)
                    firstChunk = false
                }
                emitSentencePlaybackEventsIfNeeded(turnID: turnID, sentence: sentence)
                await audioIO.enqueue(chunk, turnID: turnID, interruptible: true)
                enqueuedSoFar += chunk.duration.isFinite ? max(0, chunk.duration) : 0
                runtimes[turnID]?.activeSentenceRemaining = .streaming(
                    estimatedTotal: estimatedTotal,
                    enqueuedSoFar: enqueuedSoFar
                )
                markTurnHasPlayedAudio(turnID)
            }
            runtimes[turnID]?.activeSentenceRemaining = nil
            await waitForTurnPlaybackEndCancellable(turnID: turnID)
            return turnCoordinator.isActive(turnID) ? .completed : .cancelled
        } catch {
            runtimes[turnID]?.activeSentenceRemaining = nil
            guard turnCoordinator.isActive(turnID) else { return .cancelled }
            recordSkippedSentence(
                turnID: turnID,
                errorMessage: SecretRedactor.sanitizedErrorMessage(error)
            )
            return .skipped
        }
    }

    /// `AudioIO.waitForTurnPlaybackEnd` 本身对 task cancellation 无感；取消播放协程时按 turn 唤醒并清掉迟到 pending。
    private func waitForTurnPlaybackEndCancellable(turnID: UUID) async {
        let audioIO = self.audioIO
        await withTaskCancellationHandler {
            await audioIO.waitForTurnPlaybackEnd(turnID)
        } onCancel: {
            Task { await audioIO.cancel(turnID: turnID) }
        }
    }

    private static func collectTTSChunks(
        from stream: AsyncThrowingStream<AudioChunk, Error>
    ) async throws -> [AudioChunk] {
        var chunks: [AudioChunk] = []
        for try await chunk in stream {
            chunks.append(chunk)
        }
        return chunks
    }

    private func emitSentencePlaybackEventsIfNeeded(turnID: UUID, sentence: Sentence) {
        guard turnCoordinator.isActive(turnID) else { return }
        playbackActive = true

        var runtime = runtimes[turnID]
        let isFirstChunkOfSentence = runtime?.lastEmittedSentenceIndex != sentence.index
        if isFirstChunkOfSentence {
            runtime?.lastEmittedSentenceIndex = sentence.index
            if let runtime {
                runtimes[turnID] = runtime
            }
        }

        if turnCoordinator.markAssistantSpeechStarted(for: turnID) {
            emit(.assistantSpeechStarted)
        }
        mutateMetrics(turnID: turnID) { metrics in
            if metrics.firstAudioPlayedAt == nil {
                metrics.firstAudioPlayedAt = clock.now.timeIntervalSince1970
            }
        }

        // E-3：每句仅在首个即将入队的音频块前发一次情绪与句内动作。
        guard isFirstChunkOfSentence else { return }
        emit(.assistantEmotion(sentence.emotion))
        for action in sentence.actions {
            emit(.assistantAction(action.action))
        }
    }

    private func markFirstAudioChunkIfNeeded(turnID: UUID) {
        mutateMetrics(turnID: turnID) { metrics in
            if metrics.firstAudioChunkAt == nil {
                metrics.firstAudioChunkAt = clock.now.timeIntervalSince1970
            }
        }
    }

    private func markTurnHasPlayedAudio(_ turnID: UUID) {
        guard var runtime = runtimes[turnID] else { return }
        runtime.hasPlayedAudio = true
        runtimes[turnID] = runtime
    }

    private func recordSkippedSentence(turnID: UUID, errorMessage: String) {
        lastErrorMessage = SecretRedactor.redact(errorMessage)
        if var record = debugRecords[turnID] {
            record.skippedSentenceCount += 1
            debugRecords[turnID] = record
        }
        emitCurrentDiagnostics()
    }

    private func finishTurnPlayback(turnID: UUID) async {
        guard turnCoordinator.isActive(turnID) else { return }
        let runtime = runtimes[turnID]

        // C-3：整轮没有任何可播音频时仍按序发 started → ended，避免情绪状态机卡死在 thinking。
        if runtime?.hasPlayedAudio != true {
            if turnCoordinator.markAssistantSpeechStarted(for: turnID) {
                emit(.assistantSpeechStarted)
            }
        }

        if let actions = runtime?.trailingActions {
            for action in actions {
                emit(.assistantAction(action))
            }
        }

        playbackActive = false
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        await stopStopPhraseWindow()
        if turnCoordinator.finishTurn(turnID) {
            emit(.assistantSpeechEnded)
        }
        mutateMetrics(turnID: turnID) { metrics in
            if metrics.playbackStoppedAt == nil {
                metrics.playbackStoppedAt = clock.now.timeIntervalSince1970
            }
        }
        archiveTurnIfNeeded(turnID)
        emitCurrentDiagnostics()
    }

    private func isTurnActiveForPrefetch(_ turnID: UUID) -> Bool {
        turnCoordinator.isActive(turnID) && isStarted && !isStopping
    }

    private func emitSafeTurnExitEvents(hadStartedAssistantSpeech: Bool) {
        if !hadStartedAssistantSpeech {
            emit(.assistantSpeechStarted)
        }
        emit(.assistantSpeechEnded)
    }

    private func cancelRuntimeAndPlayback(turnID: UUID) async {
        guard let queue = runtimes[turnID]?.queue else { return }
        let playbackTask = runtimes[turnID]?.playbackTask
        await queue.finish()
        if let playbackTask {
            playbackTask.cancel()
            // playback wait 对 task cancellation 无感；取消协程后按 turn 再清一次迟到 pending，
            // 既唤醒已经阻塞的 waiter，也覆盖 flush 之后、cancellation 生效前已在 enqueue 中的尾块。
            await audioIO.cancel(turnID: turnID)
            // 等待播放协程退出，保证 interrupt/新旧轮切换是严格线性化点：
            // 已经进入 enqueue 的块要么在 ended 事件前完成记录，要么因 turn 已取消而不再入队。
            await playbackTask.value
        }
        // 不跨 await 整块写回 TurnRuntime，避免覆盖并发写入或把已清理的 runtime 写回（B-3）。
        runtimes[turnID]?.playbackTask = nil
    }

    private func interruptActiveTurn(markPlaybackStopped: Bool) async {
        let active = turnCoordinator.cancelActiveTurn()
        // Close the local upload boundary before the first suspension point. Otherwise input
        // chunks interleaved with the async cleanup could keep entering the old open gate and
        // land after clearInputBuffer(), recreating the very uncommitted-residue bug this path
        // is meant to eliminate. Input that arrives before the clear has actually been issued is
        // dropped; speech after that point may legitimately accumulate as a new closed-gate turn.
        voiceGate.reset()
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        updateGateState(resolvedClosedGateState())
        inputDiscardDepth += 1

        // B-4 顺序：flush → cancelAll → cancelResponse → clearInputBuffer。
        await stopStopPhraseWindow()
        await audioIO.flush()
        await ttsProvider.cancelAll()
        await session?.cancelResponse()
        await session?.clearInputBuffer()
        inputDiscardDepth -= 1

        guard let turnID = active.cancelledTurnID else {
            playbackActive = false
            latestEstimatedRemainingPlaybackDuration = nil
            latestIsResponseTextStreaming = false
            emitCurrentDiagnostics()
            return
        }

        await cancelRuntimeAndPlayback(turnID: turnID)

        if markPlaybackStopped {
            mutateMetrics(turnID: turnID) { metrics in
                metrics.playbackStoppedAt = clock.now.timeIntervalSince1970
            }
        }
        playbackActive = false
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        emitSafeTurnExitEvents(hadStartedAssistantSpeech: active.shouldEmitAssistantSpeechEnded)
        archiveTurnIfNeeded(turnID)
        emitCurrentDiagnostics()
    }

    // MARK: - Reconnect / interruption

    private func handleOutputStreamFailure(error: (any Error)?, generation: UInt64) async {
        guard generation == sessionGeneration,
              isStarted,
              !isStopping,
              !isInterruptedBySystem,
              !isMuted,
              gazeDecision != .paused
        else { return }

        scheduleReconnectLoop(reasonError: error, closeExistingSession: true)
    }

    /// Establishes the reconnect input-discard boundary in the caller's synchronous actor
    /// fragment, before the reconnect child task can reach its first cleanup/close suspension.
    /// `performReconnectLoop` owns clearing the flag when the retry loop exits.
    private func scheduleReconnectLoop(reasonError: (any Error)?, closeExistingSession: Bool) {
        guard !isReconnecting else { return }
        isReconnecting = true
        voiceGate.reset()
        updateGateState(resolvedClosedGateState())
        reconnectTask = Task { [weak self] in
            await self?.performReconnectLoop(reasonError: reasonError, closeExistingSession: closeExistingSession)
        }
    }

    private func performReconnectLoop(reasonError: (any Error)?, closeExistingSession: Bool) async {
        guard isReconnecting else { return }
        defer { isReconnecting = false }

        // The scheduling path has already reset the gate before any suspension. Reapplying the
        // reset here is intentionally idempotent defense for future call-site changes.
        voiceGate.reset()
        updateGateState(resolvedClosedGateState())

        if let reasonError {
            lastErrorMessage = SecretRedactor.sanitizedErrorMessage(reasonError)
        }

        // Non-retryable and retryable connection loss are both discard boundaries for the
        // current local turn; do not let the non-retryable early return leave a permanent
        // listening/thinking turn behind.
        await cleanupTurnAfterConnectionLoss()

        if isNonRetryable(reasonError) {
            connectionState = .lost
            emit(.connectionStateChanged(.lost))
            emitCurrentDiagnostics()
            return
        }

        if closeExistingSession {
            await session?.close()
            session = nil
        }
        sessionGeneration &+= 1

        for (index, delay) in config.reconnectDelays.enumerated() {
            guard isStarted, !isStopping, !isMuted, gazeDecision != .paused, !isInterruptedBySystem else { return }
            connectionState = .reconnecting(attempt: index + 1)
            emit(.connectionStateChanged(connectionState))
            emitCurrentDiagnostics()

            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }

            do {
                let newSession = try await establishConnectedSession()
                guard isStarted, !isStopping, !isMuted, gazeDecision != .paused, !isInterruptedBySystem else {
                    await newSession.close()
                    return
                }
                session = newSession
                sessionGeneration &+= 1
                connectionState = .connected
                emit(.connectionStateChanged(.connected))
                startOutputLoop(session: newSession, generation: sessionGeneration)
                emitCurrentDiagnostics()
                return
            } catch {
                lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
                emitCurrentDiagnostics()
                if isNonRetryable(error) {
                    break
                }
            }
        }

        guard isStarted, !isStopping else { return }
        connectionState = .lost
        emit(.connectionStateChanged(.lost))
        emitCurrentDiagnostics()
    }

    private func isNonRetryable(_ error: (any Error)?) -> Bool {
        guard let realtimeError = error as? RealtimeError else { return false }
        switch realtimeError {
        case .authFailed, .unsupportedConfiguration:
            return true
        case .rateLimited, .notConnected, .network, .server:
            return false
        }
    }

    private func cleanupTurnAfterConnectionLoss() async {
        bargeInDetector.reset()
        bargeInPreRoll.clear()
        await stopStopPhraseWindow()
        let active = turnCoordinator.cancelActiveTurn()
        guard let turnID = active.cancelledTurnID else {
            playbackActive = false
            latestEstimatedRemainingPlaybackDuration = nil
            latestIsResponseTextStreaming = false
            return
        }
        // 断线/暂停语义是截断而不是自然播完：先唤醒 playback waiter 并结束 TTS/prefetch，
        // 再等待播放协程退出，避免重连或 stop 被多秒级播放排干阻塞。
        await audioIO.flush()
        await ttsProvider.cancelAll()
        await cancelRuntimeAndPlayback(turnID: turnID)
        playbackActive = false
        latestEstimatedRemainingPlaybackDuration = nil
        latestIsResponseTextStreaming = false
        emitSafeTurnExitEvents(hadStartedAssistantSpeech: active.shouldEmitAssistantSpeechEnded)
        archiveTurnIfNeeded(turnID)
    }

    private func establishConnectedSession() async throws -> any RealtimeTextSession {
        let newSession = try sessionFactory()
        guard let context else {
            throw RealtimeError.unsupportedConfiguration("缺少会话上下文")
        }
        let instructions = context.persona.makeInstructions(extraInstructions: context.extraInstructions)
        do {
            try await Self.connectWithTimeout(
                session: newSession,
                instructions: instructions,
                timeout: config.connectTimeout,
                clock: clock
            )
        } catch {
            await newSession.close()
            throw error
        }
        return newSession
    }

    private static func connectWithTimeout(
        session: any RealtimeTextSession,
        instructions: String,
        timeout: Duration,
        clock: any MMCore.Clock
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await session.connect(instructions: instructions)
            }
            group.addTask {
                try await clock.sleep(for: timeout)
                throw ConversationEngineInternalError.connectTimeout
            }

            do {
                _ = try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    private func closeSessionForPausedOrMuted() async {
        reconnectTask?.cancel()
        outputTask?.cancel()
        sessionGeneration &+= 1
        await cleanupTurnAfterConnectionLoss()
        guard session != nil else { return }
        await session?.close()
        session = nil
        connectionState = .lost
        emit(.connectionStateChanged(.lost))
    }

    private func resumeSessionIfNeeded() async {
        guard isStarted,
              !isStopping,
              !isMuted,
              gazeDecision != .paused,
              !isInterruptedBySystem,
              session == nil,
              !isReconnecting
        else { return }
        scheduleReconnectLoop(reasonError: nil, closeExistingSession: false)
    }

    private func startSessionEventsLoop() {
        sessionEventsTask?.cancel()
        sessionEventsTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.audioIO.sessionEvents {
                if Task.isCancelled { break }
                await self.handleAudioSessionEvent(event)
            }
        }
    }

    private func handleAudioSessionEvent(_ event: AudioSessionEvent) async {
        switch event {
        case .interruptionBegan:
            isInterruptedBySystem = true
            voiceGate.reset()
            updateGateState(resolvedClosedGateState())
            reconnectTask?.cancel()
            outputTask?.cancel()
            sessionGeneration &+= 1
            await cleanupTurnAfterConnectionLoss()
            if session != nil {
                await session?.close()
                session = nil
                connectionState = .lost
                emit(.connectionStateChanged(.lost))
            }

        case .interruptionEnded(let shouldResume):
            guard shouldResume else { return }
            isInterruptedBySystem = false
            updateGateState(resolvedClosedGateState())
            await resumeSessionIfNeeded()

        case .routeChanged:
            // AVAudioEngineIO 已重建采集 tap。若切换发生在 open/uploading 期间，本轮输入
            // 是不完整且不可信的，按主动丢弃处理：清未 commit 残音、取消 active turn、重置闸门；
            // 不得只本地 end turn 而留下永远没有 response 的 thinking 轮次。
            if gateState.isUploading {
                await interruptActiveTurn(markPlaybackStopped: true)
            } else {
                voiceGate.reset()
                updateGateState(resolvedClosedGateState())
            }
        }
        emitCurrentDiagnostics()
    }

    // MARK: - Metrics / records / snapshots

    private func mutateMetrics(turnID: UUID, mutate: (inout TurnMetrics) -> Void) {
        guard var metrics = metricsByTurn[turnID] else { return }
        mutate(&metrics)
        metricsByTurn[turnID] = metrics
        if var record = debugRecords[turnID] {
            record.metrics = metrics
            debugRecords[turnID] = record
        }
    }

    private func archiveTurnIfNeeded(_ turnID: UUID) {
        guard var runtime = runtimes[turnID], !runtime.metricsRecorded else { return }
        if let metrics = metricsByTurn[turnID] {
            metrics.record(into: &latencyRecorder, includeFeedback: true)
        }
        runtime.metricsRecorded = true
        runtimes[turnID] = runtime
    }

    private func updateGateState(_ newState: GateState) {
        guard gateState != newState else { return }
        gateState = newState
        emit(.gateStateChanged(newState))
    }

    private func emit(_ event: ConversationEvent) {
        emitEvent(event)
    }

    private func emitCurrentDiagnostics() {
        emitDiagnostics(makeDiagnosticsSnapshot())
    }

    private func makeDiagnosticsSnapshot() -> ConversationDiagnosticsSnapshot {
        let orderedTurns = turnOrder.reversed().compactMap { debugRecords[$0] }
        let speechDetector = voiceGate as? SpeechDetectorGate
        let effectiveLooking: Bool?
        if gazeTracker.rawIsLooking == nil {
            effectiveLooking = nil
        } else {
            effectiveLooking = gazeTracker.isEffectivelyLooking(
                at: clock.now.timeIntervalSince1970,
                graceDuration: config.bargeInParams.gazeGraceDuration
            )
        }
        return ConversationDiagnosticsSnapshot(
            connectionState: connectionState,
            gateState: gateState,
            gateKind: config.voiceGateKind,
            isSpeechDetectorActive: speechDetector?.isAnalyzerActive ?? false,
            speechDetectorUnavailableReason: speechDetector?.unavailableReason,
            voiceGateParams: config.voiceGateParams,
            playbackGain: config.playbackGain,
            latestInputLevelDB: latestInputLevelDB,
            uploadedAudioBytes: uploadedAudioBytes,
            lastErrorMessage: lastErrorMessage,
            recentTurns: Array(orderedTurns.prefix(config.maxRecentTurns)),
            latencyRecorder: latencyRecorder,
            bargeInParams: config.bargeInParams,
            isUserEffectivelyLooking: effectiveLooking,
            estimatedRemainingPlaybackDuration: latestEstimatedRemainingPlaybackDuration,
            isResponseTextStreaming: latestIsResponseTextStreaming,
            stopPhraseStatus: cachedStopPhraseStatus,
            lastStopPhraseTranscript: lastStopPhraseTranscript,
            lastMatchedStopPhrase: lastMatchedStopPhrase
        )
    }
}
