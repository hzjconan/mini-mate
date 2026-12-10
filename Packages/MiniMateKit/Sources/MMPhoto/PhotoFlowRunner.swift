import CoreGraphics
import Foundation
import MMCore
import MMPerception

/// 语音拍照流程执行器（contracts/photo-flow.md RN-1–RN-7）。
/// 订阅对话/感知/控制输入流，驱动 `PhotoFlowController` 并按序执行副作用。
public actor PhotoFlowRunner {
    private var controller: PhotoFlowController
    private let clock: any MMCore.Clock
    private let capture: any PhotoCaptureSource
    private let mouth: any MouthActivitySource
    private let snapshotter: any AvatarSnapshotter
    private let library: any PhotoLibraryWriter
    private let voice: any CountdownVoice
    private let feedback: any PhotoAudioFeedback
    private let gestures: any GestureSuspending
    private let replies: any ReplyHolding
    private let countdownKeywords: any CountdownKeywordListening
    private let compositor: PhotoCompositor
    private let enableComposite: Bool
    private let enableMouthListening: Bool
    private let arkitMouthParams: SpeakingMotionParams
    private let visionMouthParams: SpeakingMotionParams
    private let tickInterval: Duration
    private let snapshotTimeout: Duration
    private let snapshotPixelHeight: Int

    public nonisolated let cueEvents: AsyncStream<ConversationEvent>
    private let cueContinuation: AsyncStream<ConversationEvent>.Continuation

    public nonisolated let uiEffects: AsyncStream<PhotoFlowEffect>
    private let uiContinuation: AsyncStream<PhotoFlowEffect>.Continuation

    private var activePhraseTurnID: UUID?
    private var activePhraseTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var mouthTask: Task<Void, Never>?
    private var countdownKeywordTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var permissionTask: Task<Void, Never>?
    private var pendingSnapshot: AvatarSnapshot?
    private var pendingSnapshotFailure: String?
    private var arkitFaceTracked: Bool = false
    private var visionFaceCount: Int = 0
    private var mouthGeneration: UInt64 = 0
    private var observedMaxFaceCount: Int = 0
    private var lastFacePresence: Bool?
    private var pendingInputs: [PhotoFlowInput] = []
    private var isProcessingInputs = false
    private var runnerStopLatencies: [Duration] = []

    public init(
        script: CountdownScript = .default,
        clock: any MMCore.Clock = SystemClock(),
        capture: any PhotoCaptureSource,
        mouth: any MouthActivitySource,
        snapshotter: any AvatarSnapshotter,
        library: any PhotoLibraryWriter,
        voice: any CountdownVoice,
        feedback: any PhotoAudioFeedback,
        gestures: any GestureSuspending,
        replies: any ReplyHolding,
        countdownKeywords: any CountdownKeywordListening = NoopCountdownKeywordListener(),
        compositor: PhotoCompositor = PhotoCompositor(),
        enableComposite: Bool = true,
        enableMouthListening: Bool = true,
        arkitMouthParams: SpeakingMotionParams = .arkitDefault,
        visionMouthParams: SpeakingMotionParams = .visionDefault,
        tickInterval: Duration = .milliseconds(50),
        snapshotTimeout: Duration = .milliseconds(500),
        snapshotPixelHeight: Int = 768
    ) {
        self.controller = PhotoFlowController(script: script)
        self.clock = clock
        self.capture = capture
        self.mouth = mouth
        self.snapshotter = snapshotter
        self.library = library
        self.voice = voice
        self.feedback = feedback
        self.gestures = gestures
        self.replies = replies
        self.countdownKeywords = countdownKeywords
        self.compositor = compositor
        self.enableComposite = enableComposite
        self.enableMouthListening = enableMouthListening
        self.arkitMouthParams = arkitMouthParams
        self.visionMouthParams = visionMouthParams
        self.tickInterval = tickInterval
        self.snapshotTimeout = snapshotTimeout
        self.snapshotPixelHeight = snapshotPixelHeight

        let (cueStream, cueCont) = AsyncStream<ConversationEvent>.makeStream()
        self.cueEvents = cueStream
        self.cueContinuation = cueCont

        let (uiStream, uiCont) = AsyncStream<PhotoFlowEffect>.makeStream()
        self.uiEffects = uiStream
        self.uiContinuation = uiCont
    }

    public var currentState: PhotoFlowState {
        controller.state
    }

    /// 持续消费对话、感知与控制三路事件流，直至三路均结束或当前任务被取消。
    public func run(
        conversation: AsyncStream<ConversationEvent>,
        perception: AsyncStream<PerceptionFeatures>,
        controls: AsyncStream<PhotoControlEvent>
    ) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                for await event in conversation {
                    guard !Task.isCancelled, let self else { break }
                    await self.handleConversationEvent(event)
                }
            }
            group.addTask { [weak self] in
                for await features in perception {
                    guard !Task.isCancelled, let self else { break }
                    await self.handlePerceptionFeatures(features)
                }
            }
            group.addTask { [weak self] in
                for await control in controls {
                    guard !Task.isCancelled, let self else { break }
                    await self.handleControlEvent(control)
                }
            }
            await group.waitForAll()
        }
        await cleanupAllTasks()
        cueContinuation.finish()
        uiContinuation.finish()
    }

    // MARK: - Stream Adapters

    private func handleConversationEvent(_ event: ConversationEvent) async {
        switch event {
        case .assistantCommand(let command):
            await processInput(.command(command))
        case .userSpeechStarted:
            await processInput(.userSpeechStarted)
        case .userSpeechEnded:
            await processInput(.userSpeechEnded)
        case .assistantSpeechStarted:
            await processInput(.assistantSpeechStarted)
        case .assistantSpeechEnded:
            await processInput(.assistantSpeechEnded)
        default:
            break
        }
    }

    private func handlePerceptionFeatures(_ features: PerceptionFeatures) async {
        arkitFaceTracked = features.isFaceTracked
        if features.isFaceTracked, controller.state != .idle {
            observedMaxFaceCount = max(observedMaxFaceCount, 1)
        }
        await syncFacePresence()
    }

    private func syncFacePresence() async {
        let present = arkitFaceTracked || (mouthTask != nil && visionFaceCount > 0)
        if lastFacePresence != present {
            lastFacePresence = present
            await processInput(.facePresence(present))
        }
    }

    private func handleControlEvent(_ control: PhotoControlEvent) async {
        switch control {
        case .muted:
            await processInput(.muted)
        case .interrupted:
            await processInput(.interrupted)
        }
    }

    // MARK: - Core Dispatch

    private func processInput(_ input: PhotoFlowInput) async {
        pendingInputs.append(input)
        guard !isProcessingInputs else { return }
        isProcessingInputs = true
        defer { isProcessingInputs = false }

        while !pendingInputs.isEmpty {
            let nextInput = pendingInputs.removeFirst()
            let wasIdle = (controller.state == .idle)
            let wasCountingDown: Bool
            if case .countingDown = controller.state {
                wasCountingDown = true
            } else {
                wasCountingDown = false
            }
            let now = clock.now.timeIntervalSince1970
            let effects = controller.handle(nextInput, now: now)
            if wasIdle, controller.state != .idle {
                runnerStopLatencies.removeAll()
                observedMaxFaceCount = arkitFaceTracked ? 1 : 0
            }
            var stopTriggeredAt: TimeInterval?
            if wasCountingDown, case .awaitingReady = controller.state {
                stopTriggeredAt = now
            }
            updateTickLoopIfNeeded()

            for effect in effects {
                await execute(effect, stopTriggeredAt: &stopTriggeredAt)
            }
        }
    }

    private func updateTickLoopIfNeeded() {
        if controller.state == .idle {
            tickTask?.cancel()
            tickTask = nil
        } else if tickTask == nil {
            let interval = tickInterval
            let clock = clock
            tickTask = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await clock.sleep(for: interval)
                    } catch {
                        break
                    }
                    guard !Task.isCancelled, let self else { break }
                    await self.processInput(.tick)
                }
            }
        }
    }

    private func execute(_ effect: PhotoFlowEffect, stopTriggeredAt: inout TimeInterval?) async {
        switch effect {
        case .requestPermission:
            permissionTask?.cancel()
            let library = library
            permissionTask = Task { [weak self] in
                var status = library.authorizationStatus()
                if status == .notDetermined {
                    status = await library.requestAuthorization()
                }
                guard !Task.isCancelled, let self else { return }
                await self.processInput(.permission(status))
            }

        case .showPreview, .showPrompt, .showThumbnail, .hideThumbnail, .showSettingsButton:
            uiContinuation.yield(effect)

        case .record(var attempt):
            if !runnerStopLatencies.isEmpty, runnerStopLatencies.count == attempt.stopLatency.count {
                attempt.stopLatency = runnerStopLatencies
            }
            attempt.maxFaceCount = max(attempt.maxFaceCount, observedMaxFaceCount)
            runnerStopLatencies.removeAll()
            observedMaxFaceCount = 0
            uiContinuation.yield(.record(attempt))

        case .playPhrase(let phrase, let interruptible):
            await stopActivePhrase()
            let turnID = UUID()
            activePhraseTurnID = turnID
            let voice = voice
            activePhraseTask = Task { [weak self] in
                let result = await voice.play(phrase, turnID: turnID, interruptible: interruptible)
                guard !Task.isCancelled, let self else { return }
                await self.handlePhraseCompleted(phrase: phrase, turnID: turnID, result: result)
            }

        case .stopPhrase:
            let triggeredAt = stopTriggeredAt
            stopTriggeredAt = nil
            await stopActivePhrase()
            if let triggeredAt {
                let elapsed = max(0, clock.now.timeIntervalSince1970 - triggeredAt)
                runnerStopLatencies.append(.seconds(elapsed))
            }

        case .avatarCue(let cue):
            cueContinuation.yield(.assistantCue(cue))

        case .endAvatarCue:
            cueContinuation.yield(.assistantCueEnded)

        case .holdReplies:
            replies.hold()

        case .releaseReplies(let cutoff):
            // 补偿 AsyncStream 事件跨 actor 投递延迟，避免触发喊停/取消的当前轮次因时间戳早几毫秒被误丢弃
            let adjustedCutoff = cutoff.isFinite ? max(0, cutoff - 0.25) : cutoff
            replies.release(discardingTurnsStartedBefore: adjustedCutoff)

        case .suspendGestures:
            gestures.suspend()

        case .resumeGestures:
            gestures.resume()

        case .mouthDetection(let enabled):
            if enabled {
                startMouthListeningIfEnabled()
            } else {
                await stopMouthListening(syncPresence: true)
            }

        case .countdownKeywordListening(let enabled):
            if enabled {
                startCountdownKeywordListening()
            } else {
                stopCountdownKeywordListening()
            }

        case .capture:
            startCaptureAndSnapshot()

        case .shutterFeedback:
            let feedback = feedback
            Task {
                await feedback.playShutter()
            }

        case .composeAndSave(let captured):
            startComposeAndSave(captured)
        }
    }

    // MARK: - Effect Helpers

    private func stopActivePhrase() async {
        let turnID = activePhraseTurnID
        activePhraseTurnID = nil
        activePhraseTask?.cancel()
        activePhraseTask = nil
        if let turnID {
            await voice.stop(turnID: turnID)
        }
    }

    private func handlePhraseCompleted(phrase: PhotoPhrase, turnID: UUID, result: PlaybackResult) async {
        guard activePhraseTurnID == turnID else { return }
        activePhraseTurnID = nil
        activePhraseTask = nil
        // RN-2：仅完整播完（.completed）送入 phraseFinished，.stopped 不送入
        guard result == .completed else { return }
        await processInput(.phraseFinished(phrase))
    }

    private func startMouthListeningIfEnabled() {
        guard enableMouthListening, mouthTask == nil else { return }
        mouthGeneration &+= 1
        let generation = mouthGeneration
        visionFaceCount = 0
        let stream = mouth.mouthActivity()
        let arkitParams = arkitMouthParams
        let visionParams = visionMouthParams
        mouthTask = Task { [weak self] in
            var detector = SpeakingMotionDetector(arkit: arkitParams, vision: visionParams)
            var lastSpeaking: Bool?
            for await frame in stream {
                guard !Task.isCancelled, let self else { break }
                let speaking = detector.ingest(frame)
                let speakingChanged = (lastSpeaking != speaking)
                if speakingChanged {
                    lastSpeaking = speaking
                }
                guard frame.channel == .vision || speakingChanged else { continue }
                await self.handleMouthFrame(
                    channel: frame.channel,
                    faceCount: frame.faces.count,
                    speakingUpdate: speakingChanged ? speaking : nil,
                    generation: generation
                )
            }
            guard !Task.isCancelled, let self else { return }
            await self.handleMouthStreamEnded(generation: generation)
        }
    }

    private func handleMouthFrame(
        channel: MouthChannel,
        faceCount: Int,
        speakingUpdate: Bool?,
        generation: UInt64
    ) async {
        guard mouthTask != nil, mouthGeneration == generation else { return }
        if channel == .vision {
            visionFaceCount = faceCount
            if controller.state != .idle {
                observedMaxFaceCount = max(observedMaxFaceCount, faceCount)
            }
            await syncFacePresence()
            guard mouthTask != nil, mouthGeneration == generation else { return }
        }
        if let speaking = speakingUpdate {
            await processInput(.mouthActivity(isAnyoneSpeaking: speaking))
        }
    }

    private func handleMouthStreamEnded(generation: UInt64) async {
        guard mouthTask != nil, mouthGeneration == generation else { return }
        mouthTask = nil
        visionFaceCount = 0
        await syncFacePresence()
    }

    private func stopMouthListening(syncPresence: Bool = false) async {
        mouthGeneration &+= 1
        mouthTask?.cancel()
        mouthTask = nil
        visionFaceCount = 0
        if syncPresence {
            await syncFacePresence()
        }
    }

    private func startCountdownKeywordListening() {
        guard countdownKeywordTask == nil else { return }
        let stream = countdownKeywords.startListening()
        countdownKeywordTask = Task { [weak self] in
            for await intent in stream {
                guard !Task.isCancelled, let self else { break }
                await self.processInput(.countdownVoiceIntent(intent))
            }
        }
    }

    private func stopCountdownKeywordListening() {
        countdownKeywordTask?.cancel()
        countdownKeywordTask = nil
        countdownKeywords.stopListening()
    }

    private func startCaptureAndSnapshot() {
        captureTask?.cancel()
        pendingSnapshot = nil
        pendingSnapshotFailure = nil

        let capture = capture
        let snapshotter = snapshotter
        let enableComposite = enableComposite
        let snapshotTimeout = snapshotTimeout
        let snapshotPixelHeight = snapshotPixelHeight
        let clock = clock

        captureTask = Task { [weak self] in
            // RN-3 / AS-1：取帧与形象快照同一时刻并行启动
            async let photoResult: Result<CapturedPhoto, any Error> = {
                do {
                    return .success(try await capture.capture())
                } catch {
                    return .failure(error)
                }
            }()

            async let snapshotOutcome: (AvatarSnapshot?, String?) = {
                guard enableComposite else { return (nil, nil) }
                return await Self.captureSnapshotWithTimeout(
                    snapshotter: snapshotter,
                    pixelHeight: snapshotPixelHeight,
                    timeout: snapshotTimeout,
                    clock: clock
                )
            }()

            let resolvedPhoto = await photoResult
            let resolvedSnapshot = await snapshotOutcome
            guard !Task.isCancelled, let self else { return }

            await self.finishCapture(photoResult: resolvedPhoto, snapshotOutcome: resolvedSnapshot)
        }
    }

    private func finishCapture(
        photoResult: Result<CapturedPhoto, any Error>,
        snapshotOutcome: (AvatarSnapshot?, String?)
    ) async {
        pendingSnapshot = snapshotOutcome.0
        pendingSnapshotFailure = snapshotOutcome.1
        switch photoResult {
        case .success(let photo):
            // CapturedPhoto.timestamp 使用 referenceDate（2001）基准，
            // PhotoFlowController 与 PhotosLibraryWriter 内部统一使用 1970 Unix 基准。
            let unixTimestamp = photo.timestamp > 0
                ? Date(timeIntervalSinceReferenceDate: photo.timestamp).timeIntervalSince1970
                : clock.now.timeIntervalSince1970
            let normalizedPhoto = CapturedPhoto(
                image: photo.image,
                timestamp: unixTimestamp,
                method: photo.method,
                faceRects: photo.faceRects
            )
            await processInput(.captured(normalizedPhoto))
        case .failure:
            pendingSnapshot = nil
            pendingSnapshotFailure = nil
            await processInput(.captureFailed)
        }
    }

    private func startComposeAndSave(_ captured: CapturedPhoto) {
        saveTask?.cancel()
        let snapshot = pendingSnapshot
        let snapshotFailure = pendingSnapshotFailure
        pendingSnapshot = nil
        pendingSnapshotFailure = nil

        let compositor = compositor
        let library = library
        let enableComposite = enableComposite

        saveTask = Task { [weak self] in
            do {
                let encodedOriginal = try compositor.encode(captured.image)
                var compositeImage: CGImage?
                var encodedComposite: EncodedImage?
                var compositeFailure: String? = snapshotFailure

                if enableComposite, let snapshot {
                    do {
                        let photoSize = CGSize(width: captured.image.width, height: captured.image.height)
                        let avatarAspect = Double(snapshot.image.width) / max(1.0, Double(snapshot.image.height))
                        let layout = CornerPlacement.layout(
                            faceRects: captured.faceRects,
                            photoSize: photoSize,
                            avatarAspect: avatarAspect
                        )
                        let composed = try compositor.composite(
                            photo: captured.image,
                            avatar: snapshot.image,
                            layout: layout
                        )
                        encodedComposite = try compositor.encode(composed)
                        compositeImage = composed
                        compositeFailure = nil
                    } catch {
                        compositeImage = nil
                        encodedComposite = nil
                        compositeFailure = String(describing: error)
                    }
                }

                let creationDate = Date(timeIntervalSince1970: captured.timestamp)
                try await library.save(
                    original: encodedOriginal,
                    composite: encodedComposite,
                    creationDate: creationDate
                )

                guard !Task.isCancelled, let self else { return }
                let result = PhotoSaveResult(
                    original: captured.image,
                    composite: compositeImage,
                    compositeFailure: compositeFailure
                )
                await self.processInput(.saved(result))
            } catch {
                guard !Task.isCancelled, let self else { return }
                await self.processInput(.saveFailed)
            }
        }
    }

    private static func captureSnapshotWithTimeout(
        snapshotter: any AvatarSnapshotter,
        pixelHeight: Int,
        timeout: Duration,
        clock: any MMCore.Clock
    ) async -> (AvatarSnapshot?, String?) {
        await withTaskGroup(of: (AvatarSnapshot?, String?)?.self) { group in
            group.addTask {
                do {
                    return (try await snapshotter.snapshot(pixelHeight: pixelHeight), nil)
                } catch {
                    return (nil, String(describing: error))
                }
            }
            group.addTask {
                do {
                    try await clock.sleep(for: timeout)
                    return (nil, "snapshot_timeout")
                } catch {
                    return nil
                }
            }

            while let result = await group.next() {
                if let result {
                    group.cancelAll()
                    return result
                }
            }
            return (nil, "snapshot_cancelled")
        }
    }

    private func cleanupAllTasks() async {
        pendingInputs.removeAll()
        runnerStopLatencies.removeAll()
        tickTask?.cancel()
        tickTask = nil
        await stopMouthListening(syncPresence: false)
        stopCountdownKeywordListening()
        await stopActivePhrase()
        permissionTask?.cancel()
        permissionTask = nil
        captureTask?.cancel()
        captureTask = nil
        saveTask?.cancel()
        saveTask = nil
        pendingSnapshot = nil
        pendingSnapshotFailure = nil
        arkitFaceTracked = false
        observedMaxFaceCount = 0
        lastFacePresence = nil
    }
}
