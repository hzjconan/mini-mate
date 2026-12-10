import CoreGraphics
import Foundation
import MMAudio
import MMConversation
import MMCore
import MMPerception
import MMPhoto
import Observation

private final class GestureSuspendBridge: GestureSuspending, @unchecked Sendable {
    private let onSuspend: @Sendable (Bool) -> Void

    init(onSuspend: @escaping @Sendable (Bool) -> Void) {
        self.onSuspend = onSuspend
    }

    func suspend() {
        onSuspend(true)
    }

    func resume() {
        onSuspend(false)
    }
}

private final class ReplyHoldBridge: ReplyHolding, @unchecked Sendable {
    private let onHold: @Sendable () -> Void
    private let onRelease: @Sendable (TimeInterval) -> Void

    init(
        onHold: @escaping @Sendable () -> Void,
        onRelease: @escaping @Sendable (TimeInterval) -> Void
    ) {
        self.onHold = onHold
        self.onRelease = onRelease
    }

    func hold() {
        onHold()
    }

    func release(discardingTurnsStartedBefore t: TimeInterval) {
        onRelease(t)
    }
}

private struct UnavailablePhotoCaptureSource: PhotoCaptureSource {
    let captureMethod: CaptureMethod = .currentFrame

    func previewFrames(maxFPS: Double) -> AsyncStream<PreviewFrame> {
        AsyncStream { $0.finish() }
    }

    func capture() async throws -> CapturedPhoto {
        throw PhotoCaptureError.sessionNotRunning
    }
}

private struct UnavailableMouthActivitySource: MouthActivitySource {
    func mouthActivity() -> AsyncStream<MouthActivityFrame> {
        AsyncStream { $0.finish() }
    }
}

/// App 层语音拍照流程协调器（005 Phase 6 / US2 + US3 + US4）。
/// 开启 `enableMouthListening: true`（倒数期口型 + 人声双门槛喊停），
/// 接入真实离屏快照器时开启 `enableComposite: true`（合影版同事务保存与大图切换）。
@MainActor
@Observable
final class PhotoFlowCoordinator {
    private(set) var isPreviewVisible = false
    private(set) var latestPreviewImage: CGImage?
    private(set) var promptText: String?
    private(set) var thumbnailResult: PhotoSaveResult?
    var fullScreenResult: PhotoSaveResult?
    private(set) var showSettingsButton = false
    private(set) var isPhotoFlowActive = false
    private(set) var isMouthListeningEnabled = false
    private(set) var isCompositeEnabled = false
    private(set) var recentAttempts: [PhotoAttempt] = []

    private static let settingsBannerAutoDismissDuration: Duration = .seconds(15)

    @ObservationIgnored private let clock: any MMCore.Clock
    @ObservationIgnored private var runner: PhotoFlowRunner?
    @ObservationIgnored private var captureSource: (any PhotoCaptureSource)?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var uiTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var settingsBannerDismissTask: Task<Void, Never>?

    @ObservationIgnored private var conversationCont: AsyncStream<ConversationEvent>.Continuation?
    @ObservationIgnored private var perceptionCont: AsyncStream<PerceptionFeatures>.Continuation?
    @ObservationIgnored private var controlCont: AsyncStream<PhotoControlEvent>.Continuation?

    @ObservationIgnored private var activeAudioIO: (any AudioIO)?
    @ObservationIgnored private var activePresetPlayer: (any PresetPlayer)?
    @ObservationIgnored private var onCueEvent: ((ConversationEvent) -> Void)?
    @ObservationIgnored private var onGestureSuspendChanged: ((Bool) -> Void)?
    @ObservationIgnored private var onHoldReplies: (() -> Void)?
    @ObservationIgnored private var onReleaseReplies: ((TimeInterval) -> Void)?
    @ObservationIgnored private var onFlowActiveChanged: ((Bool) -> Void)?

    init(clock: any MMCore.Clock = SystemClock()) {
        self.clock = clock
    }

    func configure(
        captureSource: (any PhotoCaptureSource)?,
        mouthSource: (any MouthActivitySource)?,
        snapshotter: (any AvatarSnapshotter)? = nil,
        onCueEvent: @escaping (ConversationEvent) -> Void,
        onGestureSuspendChanged: @escaping (Bool) -> Void,
        onHoldReplies: @escaping () -> Void,
        onReleaseReplies: @escaping (TimeInterval) -> Void,
        onCloudVoiceSuspendedChanged: (@Sendable (Bool) async -> Void)? = nil,
        onFlowActiveChanged: @escaping (Bool) -> Void
    ) {
        stop()

        self.captureSource = captureSource
        self.onCueEvent = onCueEvent
        self.onGestureSuspendChanged = onGestureSuspendChanged
        self.onHoldReplies = onHoldReplies
        self.onReleaseReplies = onReleaseReplies
        self.onFlowActiveChanged = onFlowActiveChanged

        let resolvedCapture: any PhotoCaptureSource = captureSource ?? UnavailablePhotoCaptureSource()
        let resolvedMouth: any MouthActivitySource = mouthSource ?? UnavailableMouthActivitySource()
        let compositeEnabled = snapshotter != nil
        let resolvedSnapshotter: any AvatarSnapshotter = snapshotter ?? FakeAvatarSnapshotter()

        #if os(iOS)
        let library: any PhotoLibraryWriter = PhotosLibraryWriter()
        #else
        let library: any PhotoLibraryWriter = InMemoryLibraryWriter()
        #endif

        let voice = PresetCountdownVoice(clock: clock) { [weak self] in
            await MainActor.run { self?.activePresetPlayer }
        }
        let feedback = AudioFeedbackAdapter { [weak self] in
            await MainActor.run { self?.activeAudioIO }
        }
        let gestures = GestureSuspendBridge { [weak self] suspended in
            Task { @MainActor [weak self] in
                self?.onGestureSuspendChanged?(suspended)
            }
        }
        let replies = ReplyHoldBridge(
            onHold: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.onHoldReplies?()
                }
            },
            onRelease: { [weak self] cutoff in
                Task { @MainActor [weak self] in
                    self?.onReleaseReplies?(cutoff)
                }
            }
        )

        let countdownKeywords = OnDeviceCountdownKeywordListener(
            clock: clock,
            onCloudVoiceSuspendedChanged: onCloudVoiceSuspendedChanged
        ) { [weak self] in
            await MainActor.run { self?.activeAudioIO }
        }

        let runner = PhotoFlowRunner(
            script: .default,
            clock: clock,
            capture: resolvedCapture,
            mouth: resolvedMouth,
            snapshotter: resolvedSnapshotter,
            library: library,
            voice: voice,
            feedback: feedback,
            gestures: gestures,
            replies: replies,
            countdownKeywords: countdownKeywords,
            enableComposite: compositeEnabled,
            enableMouthListening: true
        )
        self.runner = runner
        self.isMouthListeningEnabled = true
        self.isCompositeEnabled = compositeEnabled

        let (convStream, convCont) = AsyncStream<ConversationEvent>.makeStream()
        let (percStream, percCont) = AsyncStream<PerceptionFeatures>.makeStream()
        let (ctrlStream, ctrlCont) = AsyncStream<PhotoControlEvent>.makeStream()
        self.conversationCont = convCont
        self.perceptionCont = percCont
        self.controlCont = ctrlCont

        cueTask = Task { [weak self] in
            for await event in runner.cueEvents {
                guard let self, !Task.isCancelled else { break }
                self.onCueEvent?(event)
            }
        }

        uiTask = Task { [weak self] in
            for await effect in runner.uiEffects {
                guard let self, !Task.isCancelled else { break }
                self.handleUIEffect(effect)
            }
        }

        runTask = Task {
            await runner.run(
                conversation: convStream,
                perception: percStream,
                controls: ctrlStream
            )
        }
    }

    func attachConversationAudio(audioIO: (any AudioIO)?, presetPlayer: (any PresetPlayer)?) {
        activeAudioIO = audioIO
        activePresetPlayer = presetPlayer
    }

    func feedConversationEvent(_ event: ConversationEvent) {
        if case .assistantCommand(.photo) = event, !isPhotoFlowActive {
            setPhotoFlowActive(true)
            dismissSettingsButton()
        }
        if case .gateStateChanged(.muted) = event {
            sendControl(.muted)
        }
        conversationCont?.yield(event)
    }

    func feedPerceptionFeatures(_ features: PerceptionFeatures) {
        perceptionCont?.yield(features)
    }

    func sendControl(_ control: PhotoControlEvent) {
        controlCont?.yield(control)
    }

    func simulateCommand(_ command: AssistantCommand) {
        feedConversationEvent(.assistantCommand(command))
        if command == .photo || command == .photoReady {
            feedConversationEvent(.assistantSpeechEnded)
        }
    }

    func openFullScreen() {
        guard let thumbnailResult else { return }
        fullScreenResult = thumbnailResult
    }

    func dismissFullScreen() {
        fullScreenResult = nil
    }

    func dismissSettingsButton() {
        settingsBannerDismissTask?.cancel()
        settingsBannerDismissTask = nil
        showSettingsButton = false
    }

    func stop() {
        controlCont?.yield(.interrupted)
        conversationCont?.finish()
        perceptionCont?.finish()
        controlCont?.finish()
        conversationCont = nil
        perceptionCont = nil
        controlCont = nil

        runTask?.cancel()
        runTask = nil
        cueTask?.cancel()
        cueTask = nil
        uiTask?.cancel()
        uiTask = nil
        stopPreviewStream()
        dismissSettingsButton()

        runner = nil
        isMouthListeningEnabled = false
        isCompositeEnabled = false
        isPreviewVisible = false
        promptText = nil
        thumbnailResult = nil
        setPhotoFlowActive(false)
    }

    private func handleUIEffect(_ effect: PhotoFlowEffect) {
        switch effect {
        case .showPreview(let visible):
            isPreviewVisible = visible
            if visible {
                setPhotoFlowActive(true)
                startPreviewStream()
            } else {
                stopPreviewStream()
            }

        case .showPrompt(let text):
            promptText = text
            if text != nil {
                setPhotoFlowActive(true)
            }

        case .showThumbnail(let result):
            thumbnailResult = result

        case .hideThumbnail:
            thumbnailResult = nil

        case .showSettingsButton:
            presentSettingsBanner()

        case .record(let attempt):
            recentAttempts.insert(attempt, at: 0)
            if recentAttempts.count > 20 {
                recentAttempts = Array(recentAttempts.prefix(20))
            }
            setPhotoFlowActive(false)

        default:
            break
        }
    }

    private func setPhotoFlowActive(_ active: Bool) {
        guard isPhotoFlowActive != active else { return }
        isPhotoFlowActive = active
        onFlowActiveChanged?(active)
    }

    private func startPreviewStream() {
        stopPreviewStream()
        guard let captureSource else { return }
        previewTask = Task { [weak self] in
            for await frame in captureSource.previewFrames(maxFPS: 15) {
                guard let self, !Task.isCancelled else { break }
                self.latestPreviewImage = frame.image
            }
        }
    }

    private func stopPreviewStream() {
        previewTask?.cancel()
        previewTask = nil
        latestPreviewImage = nil
    }

    private func presentSettingsBanner() {
        settingsBannerDismissTask?.cancel()
        showSettingsButton = true
        let clock = self.clock
        settingsBannerDismissTask = Task { [weak self] in
            do {
                try await clock.sleep(for: Self.settingsBannerAutoDismissDuration)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.showSettingsButton = false
            self.settingsBannerDismissTask = nil
        }
    }
}
