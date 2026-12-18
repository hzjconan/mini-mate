import Foundation
import MMAudio
import MMCore
import MMSecurity

// MARK: - Explicit Cancel Intent Matcher (CO-5 High-Tolerance Policy)

public enum SongCancelIntentMatcher {
    public static let cancelPhrases: [String] = [
        "别唱了",
        "不要唱了",
        "不唱了",
        "不用唱了",
        "取消唱歌",
        "取消写歌",
        "算了别唱",
        "算了不唱",
        "停止唱歌",
        "停止写歌",
        "别写了",
        "不要写了",
        "不用写了",
        "停下别唱",
        "别再唱了",
    ]

    /// 仅匹配明确取消唱歌/写歌的语音意图，避免普通聊天、催问或环境声误触取消。
    public static func matches(_ transcript: String) -> Bool {
        let stripped = transcript.unicodeScalars.filter { scalar in
            !CharacterSet.whitespacesAndNewlines.contains(scalar)
                && !CharacterSet.punctuationCharacters.contains(scalar)
                && !CharacterSet.symbols.contains(scalar)
        }
        let normalized = String(String.UnicodeScalarView(stripped))
        guard !normalized.isEmpty else { return false }
        return cancelPhrases.contains { normalized.contains($0) }
    }
}

// MARK: - SongCoordinator (CO-1–CO-7, CO-9, CO-10)

public actor SongCoordinator {
    private static let maxRecentTurns = 4

    // Dependencies
    private var capability: SongCapability
    private var composer: (any SongComposer)?
    private var renderer: (any SongRenderer)?
    private var store: (any SongBookStore)?
    private let briefBuilder: SongBriefBuilder
    private let contextSource: @Sendable (SongRequest, [SongRecentTurn]) async -> SongCompositionContext
    private let voiceIDProvider: @Sendable () async -> String
    private let composerModelProvider: @Sendable () async -> String
    private let clock: any MMCore.Clock

    // Timing configuration
    private let transcriptWait: Duration
    private let composeTimeout: Duration
    private let renderTimeout: Duration
    private let readyBreathDelay: Duration
    private let readyMaxWait: Duration
    private let readyPollInterval: Duration

    // Engine binding & readiness
    private var engine: (any ConversationEngine)?
    private var readiness = SongEngineReadiness()

    // Turn tracking (CO-2, CO-3)
    private var recentTurns: [SongRecentTurn] = []
    private var currentTurnID = UUID()
    private var currentTurnFinalTranscript: String?
    private var currentTurnUserEmotion: UserEmotion?
    private var currentTurnAssistantText = ""
    private var currentTurnFlushed = false

    // Active workflow state
    private var activeTask: Task<Void, Never>?
    private var activeRunID: UUID?
    private var hadConversationDuringPreparation = false
    private var transcriptWaiter: (turnID: UUID, continuation: CheckedContinuation<String?, Never>)?
    private var simulateCompositionFailure = false

    // Diagnostics & observers
    private var diagnosticsState: SongDiagnostics
    private var diagnosticsContinuations: [UUID: AsyncStream<SongDiagnostics>.Continuation] = [:]

    public init(
        capability: SongCapability,
        composer: (any SongComposer)?,
        renderer: (any SongRenderer)?,
        store: (any SongBookStore)?,
        briefBuilder: SongBriefBuilder = .init(),
        contextSource: @escaping @Sendable (SongRequest, [SongRecentTurn]) async -> SongCompositionContext,
        voiceIDProvider: @escaping @Sendable () async -> String = { "default" },
        composerModelProvider: @escaping @Sendable () async -> String = { "unknown" },
        clock: any MMCore.Clock = SystemClock(),
        transcriptWait: Duration = .milliseconds(1500),
        composeTimeout: Duration = .seconds(20),
        renderTimeout: Duration = .seconds(180),
        readyBreathDelay: Duration = .milliseconds(500),
        readyMaxWait: Duration = .seconds(60),
        readyPollInterval: Duration = .milliseconds(100)
    ) {
        self.capability = capability
        self.composer = composer
        self.renderer = renderer
        self.store = store
        self.briefBuilder = briefBuilder
        self.contextSource = contextSource
        self.voiceIDProvider = voiceIDProvider
        self.composerModelProvider = composerModelProvider
        self.clock = clock
        self.transcriptWait = transcriptWait
        self.composeTimeout = composeTimeout
        self.renderTimeout = renderTimeout
        self.readyBreathDelay = readyBreathDelay
        self.readyMaxWait = readyMaxWait
        self.readyPollInterval = readyPollInterval
        self.diagnosticsState = SongDiagnostics(capability: capability)
    }

    // MARK: - Action Mapping (CO-9)

    public static func actions(for songEmotion: EmotionTag) -> (opening: ActionTag, closing: ActionTag) {
        switch songEmotion {
        case .happy, .playful:
            return (.wave, .heart)
        case .gentle, .concerned:
            return (.nod, .heart)
        case .neutral, .surprised, .shy, .sad:
            return (.nod, .nod)
        }
    }

    // MARK: - Diagnostics Stream

    public func currentDiagnostics() -> SongDiagnostics {
        diagnosticsState
    }

    public func makeDiagnosticsStream() -> AsyncStream<SongDiagnostics> {
        let id = UUID()
        let initial = diagnosticsState
        return AsyncStream { continuation in
            continuation.yield(initial)
            self.diagnosticsContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeDiagnosticsSubscriber(id) }
            }
        }
    }

    private func removeDiagnosticsSubscriber(_ id: UUID) {
        diagnosticsContinuations.removeValue(forKey: id)
    }

    private func publishDiagnostics() {
        let snapshot = diagnosticsState
        for continuation in diagnosticsContinuations.values {
            continuation.yield(snapshot)
        }
    }

    // MARK: - Dynamic Configuration & Engine Binding

    public func updateDependencies(
        capability: SongCapability,
        composer: (any SongComposer)?,
        renderer: (any SongRenderer)?,
        store: (any SongBookStore)?
    ) {
        self.capability = capability
        self.composer = composer
        self.renderer = renderer
        self.store = store
        diagnosticsState.capability = capability
        publishDiagnostics()
    }

    public func attachEngine(_ engine: any ConversationEngine) {
        self.engine = engine
        readiness.isEngineAttached = true
        if diagnosticsState.phase == .composing || diagnosticsState.phase == .rendering {
            engine.setSongComposing(true)
        }
    }

    /// 离页/切后台/停会话时仅解绑引擎与清空短期轮次缓冲，不主动取消正在进行的写歌/渲染/待唱任务。
    public func detachEngine() {
        self.engine = nil
        readiness.isEngineAttached = false
        recentTurns.removeAll()
        currentTurnID = UUID()
        currentTurnFinalTranscript = nil
        currentTurnUserEmotion = nil
        currentTurnAssistantText = ""
        currentTurnFlushed = false
    }

    public func updateEngineReadiness(_ newReadiness: SongEngineReadiness) {
        readiness = newReadiness
        guard isPreparingPhase(diagnosticsState.phase) else { return }
        if newReadiness.isMuted {
            cancel(reason: .muted)
        } else if newReadiness.isOffline {
            cancel(reason: .offline)
        } else if !newReadiness.isTurnIdle {
            hadConversationDuringPreparation = true
        } else if (diagnosticsState.phase == .composing || diagnosticsState.phase == .rendering),
                  newReadiness.isEngineAttached {
            // 准备期闲聊结束后自动恢复思考姿态，直到谱曲/渲染完成
            engine?.setSongComposing(true)
        }
    }

    public func updateContextSyncStatus(_ status: GreetingContextSyncStatus) {
        if diagnosticsState.songContextSyncStatus != status {
            diagnosticsState.songContextSyncStatus = status
            publishDiagnostics()
        }
    }

    // MARK: - Debug Controls (T044)

    public func setSimulateCompositionFailure(_ enabled: Bool) {
        simulateCompositionFailure = enabled
    }

    public func isSimulatingCompositionFailure() -> Bool {
        simulateCompositionFailure
    }

    public func triggerDebugPreview(origin: SongPerformanceOrigin = .debugPreview) {
        guard diagnosticsState.phase == .idle else { return }
        startNewSongFlow(origin: origin, waitForTranscript: false)
    }

    public func previewComposeOnly(transcript: String? = nil) async -> Result<SongDraft, SongCompositionError> {
        guard capability == .available, let composer else {
            return .failure(.unavailable)
        }
        if simulateCompositionFailure {
            return .failure(.unavailable)
        }
        let request = SongRequest(
            kind: .newSong,
            sourceTurnID: UUID(),
            requestTranscript: transcript,
            userEmotion: currentTurnUserEmotion,
            receivedAt: clock.now
        )
        let rawContext = await contextSource(request, recentTurns)
        let context = enrichContextWithStoreRecentThemes(rawContext)
        let brief = briefBuilder.build(context)
        diagnosticsState.lastRequiredSource = brief.requiredSource
        diagnosticsState.lastViolations = []
        publishDiagnostics()

        let startedAt = clock.now
        do {
            let rawDraft = try await composer.compose(brief, context: context, timeout: composeTimeout)
            let draft = Self.canonicalizeDraft(rawDraft, brief: brief)
            diagnosticsState.lastComposeMs = max(0, clock.now.timeIntervalSince(startedAt) * 1000.0)
            diagnosticsState.lastDraftTitle = draft.title
            diagnosticsState.lastDraftThemeKey = draft.themeKey
            publishDiagnostics()
            return .success(draft)
        } catch let error as SongCompositionError {
            if case .validationFailed(let violations) = error {
                diagnosticsState.lastViolations = violations
                publishDiagnostics()
            }
            return .failure(error)
        } catch {
            return .failure(.unavailable)
        }
    }

    // MARK: - Event Consumption (CO-1)

    public func feed(_ event: ConversationEvent) {
        switch event {
        case .userSpeechStarted:
            flushCurrentTurnIfNeeded()
            currentTurnID = UUID()
            currentTurnFinalTranscript = nil
            currentTurnUserEmotion = nil
            currentTurnAssistantText = ""
            currentTurnFlushed = false
            if isPreparingPhase(diagnosticsState.phase) {
                hadConversationDuringPreparation = true
            }

        case .userTranscript(let text, let isFinal):
            guard isFinal else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                currentTurnFinalTranscript = trimmed
                if let waiter = transcriptWaiter, waiter.turnID == currentTurnID {
                    transcriptWaiter = nil
                    waiter.continuation.resume(returning: trimmed)
                }
                if isPreparingPhase(diagnosticsState.phase), SongCancelIntentMatcher.matches(trimmed) {
                    cancel(reason: .userCancelled)
                }
            }

        case .userEmotion(let emotion):
            currentTurnUserEmotion = emotion

        case .assistantText(let text):
            currentTurnAssistantText += text

        case .assistantSpeechEnded, .assistantSpeechInterrupted:
            flushCurrentTurnIfNeeded()

        case .gateStateChanged(let gateState):
            if case .muted = gateState {
                readiness.isMuted = true
                if isPreparingPhase(diagnosticsState.phase) {
                    cancel(reason: .muted)
                }
            } else {
                readiness.isMuted = false
            }

        case .assistantCommand(let command):
            switch command {
            case .sing:
                handleSingCommand()
            case .singAgain:
                handleSingAgainCommand()
            case .photo, .photoReady, .photoCancel, .treasure, .treasureMention, .treasureReplay, .treasureFollow, .treasureShelf,
                     .quizRiddle, .quizBrain, .quizMyRiddle, .quizMyBrain, .quizGuess, .quizHint, .quizReveal, .quizGiveUp, .quizNext, .quizRepeat, .quizRetry, .quizExit:
                break
            }

        default:
            break
        }
    }

    // MARK: - Explicit Cancel (CO-5)

    public func cancel(reason: SongCancelReason) {
        guard diagnosticsState.phase != .idle || activeTask != nil else { return }
        activeRunID = nil
        let task = activeTask
        activeTask = nil
        task?.cancel()

        if let waiter = transcriptWaiter {
            transcriptWaiter = nil
            waiter.continuation.resume(returning: nil)
        }

        let currentRenderer = renderer
        Task { await currentRenderer?.cancelAll() }
        engine?.setSongComposing(false)

        diagnosticsState.phase = .idle
        diagnosticsState.activeSongEmotion = nil
        diagnosticsState.activeSongLyrics = []
        diagnosticsState.activeSongDuration = nil
        diagnosticsState.activeSongStartedAt = nil
        diagnosticsState.lastCancelReason = reason
        publishDiagnostics()
    }

    // MARK: - Private Flow

    private func isPreparingPhase(_ phase: SongCoordinatorPhase) -> Bool {
        phase == .composing || phase == .rendering || phase == .readyToPerform
    }

    private func flushCurrentTurnIfNeeded() {
        guard !currentTurnFlushed else { return }
        let userText = currentTurnFinalTranscript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let assistantText = currentTurnAssistantText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !userText.isEmpty || !assistantText.isEmpty else { return }
        currentTurnFlushed = true
        recentTurns.append(SongRecentTurn(userText: userText, assistantText: assistantText))
        if recentTurns.count > Self.maxRecentTurns {
            recentTurns.removeFirst(recentTurns.count - Self.maxRecentTurns)
        }
    }

    private func handleSingCommand() {
        // CO-4: 单飞行
        guard diagnosticsState.phase == .idle else { return }

        // CMD-3: 能力不可用
        guard capability == .available, composer != nil, renderer != nil else {
            diagnosticsState.lastRequestKind = .newSong
            publishDiagnostics()
            playNoticeIfAttached(.unavailable)
            return
        }

        startNewSongFlow(origin: .newSong, waitForTranscript: true)
    }

    private func handleSingAgainCommand() {
        // CO-4: 单飞行
        guard diagnosticsState.phase == .idle else { return }

        diagnosticsState.lastRequestKind = .replay
        diagnosticsState.lastCancelReason = nil
        diagnosticsState.lastSaveError = nil
        publishDiagnostics()

        // CMD-3: 能力不可用
        guard capability == .available else {
            playNoticeIfAttached(.unavailable)
            return
        }

        // CO-8: 空歌本 → 播 songBookEmpty 说明
        guard let store, let record = try? store.mostRecent() else {
            if readiness.canPerformNow {
                playNoticeIfAttached(.songBookEmpty)
            } else {
                let runID = UUID()
                activeRunID = runID
                diagnosticsState.phase = .readyToPerform
                publishDiagnostics()
                activeTask = Task { [weak self] in
                    await self?.runEmptySongBookNotice(runID: runID)
                }
            }
            return
        }

        let runID = UUID()
        activeRunID = runID
        hadConversationDuringPreparation = false
        let commandReceivedAt = clock.now

        diagnosticsState.phase = .readyToPerform
        diagnosticsState.activeSongEmotion = record.songEmotion
        diagnosticsState.activeSongLyrics = []
        diagnosticsState.activeSongDuration = nil
        diagnosticsState.activeSongStartedAt = nil
        diagnosticsState.lastDraftTitle = record.title
        diagnosticsState.lastDraftThemeKey = record.themeKey
        diagnosticsState.lastRequiredSource = record.themeSource
        diagnosticsState.lastViolations = []
        publishDiagnostics()

        activeTask = Task { [weak self] in
            await self?.runReplayPipeline(
                runID: runID,
                record: record,
                commandReceivedAt: commandReceivedAt
            )
        }
    }

    private func runEmptySongBookNotice(runID: UUID) async {
        var foregroundWaited: Duration = .zero
        let readyOK = await waitUntilCanPerform(
            runID: runID,
            requireBreathDelay: false,
            accumulatedForegroundWait: &foregroundWaited
        )
        guard isCurrentRun(runID), !Task.isCancelled else { return }
        finishRunNormally(runID: runID)
        if readyOK {
            playNoticeIfAttached(.songBookEmpty)
        }
    }

    private func runReplayPipeline(
        runID: UUID,
        record: SongRecord,
        commandReceivedAt: Date
    ) async {
        guard let store else {
            finishRunNormally(runID: runID)
            playNoticeIfAttached(.songBookEmpty)
            return
        }

        let chunk: AudioChunk
        do {
            chunk = try store.loadAudio(for: record.id)
        } catch {
            diagnosticsState.lastSaveError = SecretRedactor.sanitizedErrorMessage(error)
            finishRunNormally(runID: runID)
            if readiness.canPerformNow {
                playNoticeIfAttached(.songBookEmpty)
            }
            return
        }

        guard isCurrentRun(runID), !Task.isCancelled else { return }

        let duration = chunk.sampleRate > 0
            ? Double(chunk.samples.count) / Double(chunk.sampleRate)
            : record.duration
        let audio = SongAudio(
            chunk: chunk,
            duration: duration,
            routeID: record.provenance.rendererRouteID,
            voiceID: record.provenance.voiceID,
            sha256: record.provenance.audioSHA256
        )
        let actions = Self.actions(for: record.songEmotion)
        let contextNote = SongContextNote(
            songID: record.id,
            title: record.title,
            lyricsPlainText: record.lyrics.joined(separator: "\n"),
            reasonLine: record.reasonLine,
            origin: .replay
        )
        let perfRequest = SongPerformanceRequest(
            songID: record.id,
            audio: audio,
            songEmotion: record.songEmotion,
            introLine: nil,
            introEmotion: record.songEmotion,
            openingAction: actions.opening,
            closingAction: actions.closing,
            origin: .replay,
            contextNote: contextNote
        )

        var needsBreathDelay = false
        var foregroundWaited: Duration = .zero

        while isCurrentRun(runID), !Task.isCancelled {
            let readyOK = await waitUntilCanPerform(
                runID: runID,
                requireBreathDelay: needsBreathDelay,
                accumulatedForegroundWait: &foregroundWaited
            )
            guard readyOK, isCurrentRun(runID), !Task.isCancelled else {
                if isCurrentRun(runID) && !Task.isCancelled {
                    cancel(reason: .readyTimeout)
                }
                return
            }

            guard let activeEngine = engine else {
                needsBreathDelay = true
                continue
            }

            let playbackResult = await activeEngine.performSong(perfRequest)
            guard isCurrentRun(runID), !Task.isCancelled else { return }

            switch playbackResult {
            case .started(let startedID):
                diagnosticsState.lastCommandToFirstAudioMs = max(
                    0,
                    clock.now.timeIntervalSince(commandReceivedAt) * 1000.0
                )
                diagnosticsState.phase = .performing
                diagnosticsState.activeSongEmotion = record.songEmotion
                diagnosticsState.activeSongLyrics = record.lyrics
                diagnosticsState.activeSongDuration = audio.duration
                diagnosticsState.activeSongStartedAt = clock.now
                publishDiagnostics()

                // CO-8: .started 后立即更新 lastPerformedAt，不新增条目
                do {
                    try store.markPerformed(startedID, at: clock.now, completed: false)
                } catch {
                    diagnosticsState.lastSaveError = SecretRedactor.sanitizedErrorMessage(error)
                    publishDiagnostics()
                }

                let outcome = await activeEngine.waitForSongEnd(startedID)
                guard isCurrentRun(runID) else { return }
                if outcome == .completed {
                    do {
                        try store.markPerformed(startedID, at: clock.now, completed: true)
                    } catch {
                        diagnosticsState.lastSaveError = SecretRedactor.sanitizedErrorMessage(error)
                    }
                }
                finishRunNormally(runID: runID)
                return

            case .rejected(.engineBusy):
                needsBreathDelay = true
                continue

            case .rejected(.mutedOrPaused):
                if readiness.isMuted {
                    cancel(reason: .muted)
                    return
                }
                needsBreathDelay = true
                continue

            case .rejected(.notConnected):
                needsBreathDelay = true
                continue

            case .rejected(.offlineTransport):
                cancel(reason: .offline)
                return

            case .rejected(.emptyAudio), .rejected(.synthesisUnavailable), .rejected(.interrupted), .rejected(.unsupported):
                finishRunNormally(runID: runID)
                return
            }
        }
    }

    private func startNewSongFlow(origin: SongPerformanceOrigin, waitForTranscript: Bool) {
        let runID = UUID()
        activeRunID = runID
        hadConversationDuringPreparation = false

        let commandReceivedAt = clock.now
        let sourceTurnID = currentTurnID
        let existingTranscript = currentTurnFinalTranscript
        let snapshotEmotion = currentTurnUserEmotion
        let snapshotRecentTurns = recentTurns

        // CO-10: 立即触发思考姿态（≤ 300 ms）
        engine?.setSongComposing(true)

        diagnosticsState.phase = .composing
        diagnosticsState.activeSongEmotion = nil
        diagnosticsState.activeSongLyrics = []
        diagnosticsState.activeSongDuration = nil
        diagnosticsState.activeSongStartedAt = nil
        diagnosticsState.lastRequestKind = .newSong
        diagnosticsState.transcriptMissing = false
        diagnosticsState.lastViolations = []
        diagnosticsState.lastCancelReason = nil
        diagnosticsState.lastSaveError = nil
        publishDiagnostics()

        activeTask = Task { [weak self] in
            await self?.runNewSongPipeline(
                runID: runID,
                origin: origin,
                commandReceivedAt: commandReceivedAt,
                sourceTurnID: sourceTurnID,
                initialTranscript: existingTranscript,
                waitForTranscript: waitForTranscript,
                userEmotion: snapshotEmotion,
                recentTurns: snapshotRecentTurns
            )
        }
    }

    private func runNewSongPipeline(
        runID: UUID,
        origin: SongPerformanceOrigin,
        commandReceivedAt: Date,
        sourceTurnID: UUID,
        initialTranscript: String?,
        waitForTranscript: Bool,
        userEmotion: UserEmotion?,
        recentTurns: [SongRecentTurn]
    ) async {
        // 1. CO-2: 等待本轮最终转写
        let resolvedTranscript: String?
        if let initialTranscript, !initialTranscript.isEmpty {
            resolvedTranscript = initialTranscript
        } else if waitForTranscript {
            resolvedTranscript = await awaitFinalTranscript(for: sourceTurnID)
        } else {
            resolvedTranscript = nil
        }

        guard isCurrentRun(runID), !Task.isCancelled else { return }
        if resolvedTranscript == nil && waitForTranscript {
            diagnosticsState.transcriptMissing = true
            publishDiagnostics()
        }

        // 2. 构造简报与上下文
        let request = SongRequest(
            kind: .newSong,
            sourceTurnID: sourceTurnID,
            requestTranscript: resolvedTranscript,
            userEmotion: userEmotion,
            receivedAt: commandReceivedAt
        )
        let rawContext = await contextSource(request, recentTurns)
        guard isCurrentRun(runID), !Task.isCancelled else { return }
        let context = enrichContextWithStoreRecentThemes(rawContext)

        let brief = briefBuilder.build(context)
        diagnosticsState.lastRequiredSource = brief.requiredSource
        publishDiagnostics()

        // 3. 创作歌词（SongComposer）
        guard let composer, let renderer else {
            handlePipelineFailure(runID: runID, violations: [])
            return
        }

        let composeStart = clock.now
        let draft: SongDraft
        do {
            if simulateCompositionFailure {
                throw SongCompositionError.unavailable
            }
            let rawDraft = try await composer.compose(brief, context: context, timeout: composeTimeout)
            draft = Self.canonicalizeDraft(rawDraft, brief: brief)
        } catch is CancellationError {
            return
        } catch SongCompositionError.cancelled {
            return
        } catch SongCompositionError.validationFailed(let violations) {
            handlePipelineFailure(runID: runID, violations: violations)
            return
        } catch {
            handlePipelineFailure(runID: runID, violations: [])
            return
        }

        guard isCurrentRun(runID), !Task.isCancelled else { return }
        diagnosticsState.lastComposeMs = max(0, clock.now.timeIntervalSince(composeStart) * 1000.0)
        diagnosticsState.lastDraftTitle = draft.title
        diagnosticsState.lastDraftThemeKey = draft.themeKey
        diagnosticsState.phase = .rendering
        engine?.setSongComposing(true)
        publishDiagnostics()

        // 4. 渲染歌声（SongRenderer）
        let voiceID = await voiceIDProvider()
        let composerModel = await composerModelProvider()
        guard isCurrentRun(runID), !Task.isCancelled else { return }

        let renderStart = clock.now
        let audio: SongAudio
        do {
            audio = try await renderer.render(draft, voiceID: voiceID, timeout: renderTimeout)
        } catch is CancellationError {
            return
        } catch SongRenderError.cancelled {
            return
        } catch {
            handlePipelineFailure(runID: runID, violations: [])
            return
        }

        guard isCurrentRun(runID), !Task.isCancelled else { return }
        diagnosticsState.lastRenderMs = max(0, clock.now.timeIntervalSince(renderStart) * 1000.0)
        engine?.setSongComposing(false)

        // 5. 进入 readyToPerform，等待自然开唱时机（高宽容度策略）
        diagnosticsState.phase = .readyToPerform
        diagnosticsState.activeSongEmotion = draft.songEmotion
        publishDiagnostics()

        let songID = UUID()
        let actions = Self.actions(for: draft.songEmotion)
        let contextNote = SongContextNote(
            songID: songID,
            title: draft.title,
            lyricsPlainText: draft.lyrics.joined(separator: "\n"),
            reasonLine: draft.reasonLine,
            origin: origin
        )
        let perfRequest = SongPerformanceRequest(
            songID: songID,
            audio: audio,
            songEmotion: draft.songEmotion,
            introLine: draft.introLine,
            introEmotion: draft.songEmotion,
            openingAction: actions.opening,
            closingAction: actions.closing,
            origin: origin,
            contextNote: contextNote
        )

        var needsBreathDelay = hadConversationDuringPreparation || !readiness.canPerformNow
        var foregroundWaited: Duration = .zero

        while isCurrentRun(runID), !Task.isCancelled {
            let readyOK = await waitUntilCanPerform(
                runID: runID,
                requireBreathDelay: needsBreathDelay,
                accumulatedForegroundWait: &foregroundWaited
            )
            guard readyOK, isCurrentRun(runID), !Task.isCancelled else {
                if isCurrentRun(runID) && !Task.isCancelled {
                    cancel(reason: .readyTimeout)
                }
                return
            }

            guard let activeEngine = engine else {
                needsBreathDelay = true
                continue
            }

            let playbackResult = await activeEngine.performSong(perfRequest)
            guard isCurrentRun(runID), !Task.isCancelled else { return }

            switch playbackResult {
            case .started(let startedID):
                diagnosticsState.lastCommandToFirstAudioMs = max(
                    0,
                    clock.now.timeIntervalSince(commandReceivedAt) * 1000.0
                )
                diagnosticsState.phase = .performing
                diagnosticsState.activeSongEmotion = draft.songEmotion
                diagnosticsState.activeSongLyrics = draft.lyrics
                diagnosticsState.activeSongDuration = audio.duration
                diagnosticsState.activeSongStartedAt = clock.now
                publishDiagnostics()

                // CO-7: 首块入队后立即持久化到歌本（失败仅记诊断，不影响演唱）
                persistSong(
                    id: startedID,
                    draft: draft,
                    audio: audio,
                    context: context,
                    composerModel: composerModel
                )

                let outcome = await activeEngine.waitForSongEnd(startedID)
                guard isCurrentRun(runID) else { return }
                if outcome == .completed, let store {
                    do {
                        try store.markPerformed(startedID, at: clock.now, completed: true)
                    } catch {
                        diagnosticsState.lastSaveError = SecretRedactor.sanitizedErrorMessage(error)
                    }
                }
                finishRunNormally(runID: runID)
                return

            case .rejected(.engineBusy):
                needsBreathDelay = true
                continue

            case .rejected(.mutedOrPaused):
                if readiness.isMuted {
                    cancel(reason: .muted)
                    return
                }
                needsBreathDelay = true
                continue

            case .rejected(.notConnected):
                needsBreathDelay = true
                continue

            case .rejected(.offlineTransport):
                cancel(reason: .offline)
                return

            case .rejected(.emptyAudio), .rejected(.synthesisUnavailable), .rejected(.interrupted), .rejected(.unsupported):
                finishRunNormally(runID: runID)
                return
            }
        }
    }

    private func awaitFinalTranscript(for turnID: UUID) async -> String? {
        if currentTurnID == turnID, let existing = currentTurnFinalTranscript, !existing.isEmpty {
            return existing
        }
        let waitDuration = transcriptWait
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                await self.registerTranscriptWaiter(for: turnID)
            }
            group.addTask {
                try? await Task.sleep(for: waitDuration)
                await self.expireTranscriptWaiter(for: turnID)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func registerTranscriptWaiter(for turnID: UUID) async -> String? {
        if currentTurnID == turnID, let existing = currentTurnFinalTranscript, !existing.isEmpty {
            return existing
        }
        return await withCheckedContinuation { continuation in
            if currentTurnID == turnID, let existing = currentTurnFinalTranscript, !existing.isEmpty {
                continuation.resume(returning: existing)
                return
            }
            if let previous = transcriptWaiter {
                previous.continuation.resume(returning: nil)
            }
            transcriptWaiter = (turnID, continuation)
        }
    }

    private func expireTranscriptWaiter(for turnID: UUID) {
        if let waiter = transcriptWaiter, waiter.turnID == turnID {
            transcriptWaiter = nil
            waiter.continuation.resume(returning: nil)
        }
    }

    private func waitUntilCanPerform(
        runID: UUID,
        requireBreathDelay: Bool,
        accumulatedForegroundWait: inout Duration
    ) async -> Bool {
        if !requireBreathDelay && readiness.canPerformNow {
            return true
        }

        var continuousReady: Duration = .zero
        let step = readyPollInterval > .zero ? readyPollInterval : .milliseconds(25)

        while isCurrentRun(runID), !Task.isCancelled {
            if readiness.canPerformNow {
                if !requireBreathDelay || continuousReady >= readyBreathDelay {
                    return true
                }
                try? await Task.sleep(for: step)
                guard isCurrentRun(runID), !Task.isCancelled else { return false }
                if readiness.canPerformNow {
                    continuousReady += step
                } else {
                    continuousReady = .zero
                }
            } else {
                continuousReady = .zero
                if readiness.shouldTickReadyTimeout {
                    if accumulatedForegroundWait >= readyMaxWait {
                        return false
                    }
                    try? await Task.sleep(for: step)
                    guard isCurrentRun(runID), !Task.isCancelled else { return false }
                    if readiness.shouldTickReadyTimeout {
                        accumulatedForegroundWait += step
                    }
                } else {
                    // 离页 / 切后台 / 重连中：暂停 60s 倒计时，轻量轮询等待回归
                    try? await Task.sleep(for: step)
                }
            }
        }
        return false
    }

    private func persistSong(
        id: UUID,
        draft: SongDraft,
        audio: SongAudio,
        context: SongCompositionContext,
        composerModel: String
    ) {
        guard let store else { return }
        let now = clock.now
        let memoryLookup = Dictionary(uniqueKeysWithValues: context.memoryItems.map { ($0.id, $0.content) })
        let refs = draft.usedMemoryIDs.compactMap { memID -> SongMemoryReference? in
            guard let content = memoryLookup[memID] else { return nil }
            return SongMemoryReference(memoryID: memID, contentSnapshot: content)
        }
        let record = SongRecord(
            id: id,
            title: draft.title,
            lyrics: draft.lyrics,
            introLine: draft.introLine,
            reasonLine: draft.reasonLine,
            themeSource: draft.themeSource,
            themeKey: draft.themeKey,
            songEmotion: draft.songEmotion,
            memoryReferences: refs,
            createdAt: now,
            firstPerformedAt: now,
            lastPerformedAt: now,
            completedOnce: false,
            duration: audio.duration,
            audioFileName: "\(id.uuidString).wav",
            provenance: SongProvenance(
                promptVersion: TextLLMSongComposer.promptVersion,
                composerModel: composerModel,
                rendererRouteID: audio.routeID,
                voiceID: audio.voiceID,
                audioSHA256: audio.sha256,
                generatedAt: now
            )
        )
        do {
            try store.insert(record, audio: audio.chunk)
        } catch {
            diagnosticsState.lastSaveError = SecretRedactor.sanitizedErrorMessage(error)
            publishDiagnostics()
        }
    }

    private func handlePipelineFailure(runID: UUID, violations: [SongDraftViolation]) {
        guard isCurrentRun(runID) else { return }
        activeRunID = nil
        activeTask = nil
        engine?.setSongComposing(false)

        diagnosticsState.phase = .idle
        diagnosticsState.activeSongEmotion = nil
        diagnosticsState.activeSongLyrics = []
        diagnosticsState.activeSongDuration = nil
        diagnosticsState.activeSongStartedAt = nil
        diagnosticsState.lastViolations = violations
        publishDiagnostics()

        // CO-6: 仅当引擎空闲且可播时播放失败说明，忙/离线/未连接时静默
        if readiness.canPerformNow {
            playNoticeIfAttached(.compositionFailed)
        }
    }

    private func finishRunNormally(runID: UUID) {
        guard isCurrentRun(runID) else { return }
        activeRunID = nil
        activeTask = nil
        diagnosticsState.phase = .idle
        diagnosticsState.activeSongEmotion = nil
        diagnosticsState.activeSongLyrics = []
        diagnosticsState.activeSongDuration = nil
        diagnosticsState.activeSongStartedAt = nil
        publishDiagnostics()
    }

    private func playNoticeIfAttached(_ notice: SongNotice) {
        guard let activeEngine = engine else { return }
        Task {
            _ = await activeEngine.performSongNotice(notice)
        }
    }

    private func isCurrentRun(_ runID: UUID) -> Bool {
        activeRunID == runID
    }

    /// 当非 explicit 草稿的模型输出 themeKey 偏离简报候选标准键时，按已引用记忆或唯一候选归一到标准主题键，
    /// 确保下次选题时 SongBriefBuilder 能准确排除同一候选。
    private static func canonicalizeDraft(_ draft: SongDraft, brief: SongBrief) -> SongDraft {
        guard draft.themeSource != .explicit else { return draft }
        let matchingCandidates = brief.candidates.filter { $0.source == draft.themeSource }
        let normalizedDraftKey = draft.themeKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if matchingCandidates.contains(where: { $0.themeKey?.lowercased() == normalizedDraftKey }) {
            return draft
        }
        var resolvedKey: String?
        if !draft.usedMemoryIDs.isEmpty {
            let usedSet = Set(draft.usedMemoryIDs)
            resolvedKey = matchingCandidates.first { candidate in
                candidate.themeKey != nil && candidate.memoryItemIDs.contains(where: { usedSet.contains($0) })
            }?.themeKey
        }
        if resolvedKey == nil, matchingCandidates.count == 1 {
            resolvedKey = matchingCandidates[0].themeKey
        }
        guard let resolvedKey, !resolvedKey.isEmpty, !brief.excludedThemeKeys.contains(resolvedKey.lowercased()) else {
            return draft
        }
        var normalized = draft
        normalized.themeKey = resolvedKey
        return normalized
    }

    /// 确保歌本中的近期主题键、歌名与已引用记忆始终合并进选题上下文，即使调用方未在 contextSource 中手动填充。
    private func enrichContextWithStoreRecentThemes(_ context: SongCompositionContext) -> SongCompositionContext {
        guard let records = try? store?.list(), !records.isEmpty else { return context }
        var mergedByKey: [String: SongRecentTheme] = [:]
        for item in context.recentThemes {
            let key = item.themeKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            if let existing = mergedByKey[key], existing.performedAt >= item.performedAt {
                continue
            }
            mergedByKey[key] = item
        }
        for record in records {
            let key = record.themeKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            let memIDs = record.memoryReferences.map(\.memoryID)
            let candidate = SongRecentTheme(
                themeKey: record.themeKey,
                performedAt: record.lastPerformedAt,
                title: record.title,
                usedMemoryIDs: memIDs
            )
            if let existing = mergedByKey[key] {
                let newerDate = max(existing.performedAt, candidate.performedAt)
                let combinedMemIDs = Array(Set(existing.usedMemoryIDs + candidate.usedMemoryIDs))
                let chosenTitle = candidate.performedAt >= existing.performedAt
                    ? (candidate.title ?? existing.title)
                    : (existing.title ?? candidate.title)
                mergedByKey[key] = SongRecentTheme(
                    themeKey: candidate.performedAt >= existing.performedAt ? candidate.themeKey : existing.themeKey,
                    performedAt: newerDate,
                    title: chosenTitle,
                    usedMemoryIDs: combinedMemIDs
                )
            } else {
                mergedByKey[key] = candidate
            }
        }
        var enriched = context
        enriched.recentThemes = Array(mergedByKey.values).sorted { $0.performedAt > $1.performedAt }
        return enriched
    }
}
