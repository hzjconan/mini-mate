import Foundation
import Observation
import RealityKit
import SwiftUI
#if os(iOS)
import UIKit
#endif
import MMCore
import MMAudio
import MMAvatar
import MMConversation
import MMEmotion
import MMMemory
import MMPerception
import MMPhoto
import MMSecurity

enum DebugBackgroundPreview: String, CaseIterable, Identifiable {
    case normal, dark, nearBlack
    var id: String { rawValue }
}

struct PowerDiagnostics: Equatable {
    var presenceTier: PresenceTier
    var remainingUntilAway: TimeInterval?   // nil = away 或被持续型信号冻结
    var awayTimeoutSeconds: TimeInterval
    var userBrightness: Double?             // nil = 未附着
    var screenBrightness: Double?           // nil = 读不到
    var isBrightnessSuspendedByUser: Bool
    var isLowPowerModeEnabled: Bool
    var thermalState: ProcessInfo.ThermalState
    var gestureCeilingHz: Double
    var gestureScoutHz: Double
    var gestureRateHz: Double               // 当前生效有效频率
    var faceTrackingFPS: Int?               // nil = 非 ARKit 源或未运行
}

/// 形象场景：持有渲染器、正面相机、感知源与情绪状态机，按帧把姿态合成后交给渲染器。
@MainActor
@Observable
final class AvatarScene {
    private static let maxRecordedFrames = 10_800
    private static let poseFallbackInterval: TimeInterval = 0.025

    /// 调试面板写入；非零项覆盖状态机对应权重。
    var debugWeights: [String: Float] = [:]
    /// 调试面板“表情预设”当前选中的情绪；持久化在 scene 中，往返页面不丢失。
    private(set) var selectedPresetEmotion: EmotionTag?
    /// 真机调参滑杆：皱眉（concerned）眯眼与轻闭眼、惊讶（surprised）睁大眼与挑眉，实时同步至状态机预设。
    private(set) var concernedEyeSquint: Float = ExpressionPreset.bundledDefaults[.concerned]?.weights["eyeSquintLeft"] ?? 0.25
    private(set) var concernedEyeBlink: Float = ExpressionPreset.bundledDefaults[.concerned]?.weights["eyeBlinkLeft"] ?? 0.0
    private(set) var surprisedEyeWide: Float = ExpressionPreset.bundledDefaults[.surprised]?.weights["eyeWideLeft"] ?? 0.80
    private(set) var surprisedBrowOuterUp: Float = ExpressionPreset.bundledDefaults[.surprised]?.weights["browOuterUpLeft"] ?? 0.70
    /// US4 被打断内部嘟嘴（pout）持续时长与实时微调权重。
    private(set) var poutDurationSeconds: Double = 2.0
    private(set) var poutMouthPucker: Float = InternalExpressionPreset.defaultPout.weights["mouthPucker"] ?? 0.85
    private(set) var poutCheekPuff: Float = InternalExpressionPreset.defaultPout.weights["cheekPuff"] ?? 0.35
    private(set) var poutBrowDown: Float = InternalExpressionPreset.defaultPout.weights["browDownLeft"] ?? 0.30
    private(set) var poutBrowInnerUp: Float = InternalExpressionPreset.defaultPout.weights["browInnerUp"] ?? 0.35
    private(set) var isPreviewingPout: Bool = false
    private(set) var isPreviewingMutePosture: Bool = false
    private(set) var currentGazeDecision: GazeGateDecision = .normal
    private(set) var playingAction: ActionTag?
    private(set) var loadError: String?
    private(set) var capabilities: AvatarCapabilities?
    /// 调试面板最近点播的动作；返回形象页后仍会循环，方便观察。
    private(set) var previewAction: ActionTag?
    /// 调试面板的循环开关；默认开。
    var loopsPreviewAction = true
    /// 调试预览速度，1 为正常速度。
    var previewSpeed: Float = 1.0

    // MARK: - 感知、状态机与指标可观察状态

    private(set) var currentStateKind: AvatarStateKind = .idle
    private(set) var currentBaseEmotion: EmotionTag = .neutral
    private(set) var currentHeldCue: AvatarCue?
    private(set) var debugAudioLevel: Float = 0
    private(set) var liveAudioLevel: Float = 0
    private(set) var isSimulatingSpeechMouth: Bool = false
    /// 调试选项（2A）：主界面底部悬浮对话调试条，默认关闭。
    var showConversationOverlay: Bool = false {
        didSet {
            if !showConversationOverlay, liveAudioLevel != 0 {
                liveAudioLevel = 0
            }
        }
    }
    /// 调试选项：主界面底部语音状态胶囊，默认关闭。
    var showConversationStatusCapsule: Bool = false
    private(set) var isFaceTracked: Bool = false {
        didSet { if oldValue != isFaceTracked { syncInvitationPresence() } }
    }

    private func syncInvitationPresence() {
        composition?.updateInvitationPresence(visible: isAvatarScreenVisible && isSceneActive, face: isFaceTracked)
    }
    private(set) var isLookingAtScreen: Bool = false
    private(set) var latestFacePosition: SIMD3<Float>?
    private(set) var latestFaceSignals: FaceSignals = FaceSignals()
    private(set) var latestHeadRotation: SIMD3<Float> = .zero
    private(set) var latestEyeTarget: SIMD2<Float> = .zero
    private(set) var perceptionErrorMessage: String?

    private(set) var isRecordingPerception: Bool = false
    private(set) var recordedFrameCount: Int = 0
    private(set) var lastRecordedJSONLines: String?
    private(set) var latencyRecorder = LatencyRecorder()

    // MARK: - M2 语音对话只读状态

    private(set) var isConversationRunning: Bool = false
    private(set) var conversationStatusMessage: String?
    private(set) var conversationDiagnostics: ConversationDiagnosticsSnapshot = .initial
    /// DEBUG preview 点播结果；引擎按契约拒绝时直接展示原因，避免“按钮无反应”误判。
    private(set) var greetingDebugPreviewStatusMessage: String?
    private var greetingDebugPreviewRequestSequence = 0

    // MARK: - 011 唱歌编排只读状态
    private(set) var songDiagnostics: SongDiagnostics = SongDiagnostics()
    #if DEBUG
    var debugSongOverlayPhaseOverride: SongCoordinatorPhase? = nil {
        didSet {
            if debugSongOverlayPhaseOverride == .performing {
                debugSongOverlayPreviewStartedAt = Date()
            }
            syncSingingActiveToStateMachine()
        }
    }
    @ObservationIgnored private var debugSongOverlayPreviewStartedAt: Date = Date()
    private(set) var debugSimulateSongComposeFailure: Bool = false
    private(set) var debugSongPreviewStatusMessage: String? = nil
    private(set) var debugSongLastPreviewDraft: SongDraft? = nil
    #endif
    var effectiveSongOverlayPhase: SongCoordinatorPhase {
        #if DEBUG
        return debugSongOverlayPhaseOverride ?? songDiagnostics.phase
        #else
        return songDiagnostics.phase
        #endif
    }
    var effectiveSongOverlayTitle: String? {
        #if DEBUG
        if debugSongOverlayPhaseOverride == .performing, songDiagnostics.activeSongLyrics.isEmpty {
            return "窗边的微风"
        }
        #endif
        return songDiagnostics.lastDraftTitle
    }
    var effectiveSongOverlayLyrics: [String] {
        #if DEBUG
        if debugSongOverlayPhaseOverride == .performing, songDiagnostics.activeSongLyrics.isEmpty {
            return [
                "微风轻轻吹过窗台",
                "暖暖阳光照在肩头",
                "小瓜陪你慢慢往前",
                "今天也要开开心心",
            ]
        }
        #endif
        return songDiagnostics.activeSongLyrics
    }
    var effectiveSongOverlayDuration: TimeInterval? {
        #if DEBUG
        if debugSongOverlayPhaseOverride == .performing, songDiagnostics.activeSongLyrics.isEmpty {
            return 16.0
        }
        #endif
        return songDiagnostics.activeSongDuration
    }
    var effectiveSongOverlayStartedAt: Date? {
        #if DEBUG
        if debugSongOverlayPhaseOverride == .performing, songDiagnostics.activeSongLyrics.isEmpty {
            return debugSongOverlayPreviewStartedAt
        }
        #endif
        return songDiagnostics.activeSongStartedAt
    }
    var isSongActive: Bool {
        songDiagnostics.phase != .idle
    }
    @ObservationIgnored private var songDiagnosticsTask: Task<Void, Never>?
    @ObservationIgnored private var songEventContinuation: AsyncStream<ConversationEvent>.Continuation?
    @ObservationIgnored private var songEventForwardingTask: Task<Void, Never>?
    @ObservationIgnored private var lastSyncedSongReadiness: SongEngineReadiness?
    @ObservationIgnored private var lastSyncedSongContextSyncStatus: GreetingContextSyncStatus?
    @ObservationIgnored private var lastSyncedSingingActive: Bool?

    #if DEBUG
    // DEBUG 临时 TTS 网络探针状态；根因确认并修复后应移除。
    private(set) var isRunningTTSNetworkProbe: Bool = false
    private(set) var ttsNetworkProbeStatusMessage: String?
    private(set) var ttsNetworkProbeSummaryText: String?
    private(set) var ttsNetworkProbeJSONL: String?
    private(set) var ttsNetworkProbeExportFileURL: URL?
    #endif

    private(set) var isRunningMirrorCheck: Bool = false
    private(set) var mirrorCheckElapsed: TimeInterval = 0
    let mirrorCheckTargetDuration: TimeInterval = 30.0
    private(set) var mirrorCheckSampleCount: Int = 0
    private(set) var lastMirrorReport: MirrorCorrelationReport?

    // SC-006 稳定性压测只读观测
    private(set) var isRunningStabilityTest: Bool = false
    private(set) var stabilityElapsed: TimeInterval = 0
    private(set) var stabilityTargetDuration: TimeInterval = 600.0
    private(set) var stabilitySampleCount: Int = 0
    private(set) var currentFps: Double = 0
    private(set) var currentMemoryMB: Double = 0
    private(set) var lastStabilityReport: StabilityReport?

    // 008 能耗与在场观测（仅调试面板打开时采集）
    var debugBackgroundPreview: DebugBackgroundPreview = .normal
    private(set) var powerDiagnostics: PowerDiagnostics?
    private(set) var usesAwayBackground: Bool = false
    private(set) var awayTimeoutSeconds: TimeInterval = PresenceTierPolicyParams.defaultAwayAfter
    @ObservationIgnored private var powerDiagnosticsTask: Task<Void, Never>?
    @ObservationIgnored private var presenceTierPolicy = PresenceTierPolicy()
    @ObservationIgnored private let brightnessController: ScreenBrightnessController
    @ObservationIgnored private var wakeLatencyTracker = WakeLatencyTracker()
    @ObservationIgnored private var lastAppliedPowerProfile: PowerProfile?
    @ObservationIgnored private var lastPresenceEvaluatedAt: TimeInterval?
    @ObservationIgnored private var isEventAssistantSpeaking = false
    @ObservationIgnored private var isEventUserTurnActive = false
    @ObservationIgnored private var lastObservedTurnPhase: TurnPhase = .idle

    // US4 手势与热状态/低电量只读观测（3A）
    private(set) var lastGestureEvent: GestureEvent?
    private(set) var gestureEventCounts: [GestureKind: Int] = [:]
    private(set) var isLowPowerModeEnabled: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    @ObservationIgnored private let systemPowerObserverBag = NotificationObserverBag()
    private(set) var effectiveGestureRateHz: Double = ThermalGesturePolicy.effectiveRate(
        configuredHz: 12.0,
        thermalState: ProcessInfo.processInfo.thermalState
    )
    private(set) var detectedHandCount: Int = 0
    private(set) var lastGestureDiagnostics: HandGestureClassifier.DebugSnapshot = .empty
    /// 同类感知反应冷却时间（3...8 s，默认 5 s），在调试面板实时可调并同步至状态机。
    private(set) var reactionCooldownSeconds: Double = 5.0

    let root: Entity
    /// `RealityView` 的非 AR 虚拟相机：加入场景时采用这台 `PerspectiveCamera` 的变换。
    let camera = PerspectiveCamera()
    /// 最近一次按模型包围盒计算出的共享取景参数；屏幕相机与离屏快照必须使用同一份。
    private(set) var avatarFraming: AvatarFraming?
    #if os(iOS)
    var debugARKitPerceptionSource: ARKitPerceptionSource? { perceptionSource as? ARKitPerceptionSource }
    #endif

    @ObservationIgnored private let renderer: RealityKitAvatarRenderer
    @ObservationIgnored private var photoSnapshotter: AvatarOffscreenSnapshotter?
    let photoFlowCoordinator = PhotoFlowCoordinator()
    @ObservationIgnored private var isPhotoProbeGestureSuspended = false
    @ObservationIgnored private var isPhotoFlowGestureSuspended = false
    @ObservationIgnored private var clock: any MMCore.Clock
    @ObservationIgnored private var perceptionSource: (any PerceptionSource)?
    @ObservationIgnored private var stateMachine: any EmotionStateMachine
    @ObservationIgnored private var composition: AppComposition?
    @ObservationIgnored private var isConfiguredFromComposition = false
    @ObservationIgnored private let conversationOwnerID = UUID()
    @ObservationIgnored private var isStartingConversation = false
    @ObservationIgnored private var turnRecorder: TurnRecorder?
    @ObservationIgnored private var conversationEngine: (any ConversationEngine & ConversationEngineDiagnostics)?
    @ObservationIgnored private var conversationStreamTask: Task<Void, Never>?
    @ObservationIgnored private var conversationDiagnosticsTask: Task<Void, Never>?
    @ObservationIgnored private var conversationLifecycleGeneration: UInt64 = 0
    @ObservationIgnored private var isAvatarScreenVisible = false
    @ObservationIgnored private var firstGreetingTask: Task<Void, Never>?
    @ObservationIgnored private var firstGreetingFailureCount = 0
    @ObservationIgnored private var lastFirstGreetingFailureAt: TimeInterval?
    @ObservationIgnored private var lastGreetingConnectionState: ConnectionState = .lost
    #if DEBUG
    @ObservationIgnored private var ttsNetworkProbeTask: Task<Void, Never>?
    #endif
    @ObservationIgnored private var mergedConversationMetricTurnIDs: Set<UUID> = []
    @ObservationIgnored private var lastForwardedLookingAtScreen: Bool?
    @ObservationIgnored private var arkitMouthMotionTracker = ARKitMouthMotionTracker()
    @ObservationIgnored private var lastForwardedMouthSpeaking: Bool?
    @ObservationIgnored private var gazeGatePolicy = GazeGatePolicy()
    @ObservationIgnored private var lastForwardedGazeDecision: GazeGateDecision?
    @ObservationIgnored private var poutSyncTask: Task<Void, Never>?

    @ObservationIgnored private var subscription: EventSubscription?
    /// 常设渲染帧率仪表用的滚动 tick 时间戳（最近约 1 秒），与 SC-006 稳定性压测 `currentFps` 无关。
    @ObservationIgnored private var renderTickTimes: [TimeInterval] = []
    @ObservationIgnored private var perceptionTask: Task<Void, Never>?
    @ObservationIgnored private var isStartingPerception = false
    @ObservationIgnored private var perceptionGeneration: UInt64 = 0
    @ObservationIgnored private var poseTask: Task<Void, Never>?
    @ObservationIgnored private var lastPoseEvaluatedAt: TimeInterval?
    @ObservationIgnored private var cooldownSyncTask: Task<Void, Never>?
    @ObservationIgnored private var latestPose = AvatarPose()
    @ObservationIgnored private var pendingStateMachineAction: ActionCommand?
    private enum ConversationQueueItem {
        case event(ConversationEvent)
        case reset
    }

    @ObservationIgnored private var trackLatencyTracker = TrackLatencyTracker()
    @ObservationIgnored private var reflexLatencyTracker = ReflexLatencyTracker()
    @ObservationIgnored private var feedbackLatencyTracker = FeedbackLatencyTracker()
    @ObservationIgnored private var pendingConversationItems: [ConversationQueueItem] = []
    @ObservationIgnored private var conversationEventTask: Task<Void, Never>?
    @ObservationIgnored private var conversationQueueGeneration: UInt64 = 0
    @ObservationIgnored private var mouthSimulationTask: Task<Void, Never>?
    @ObservationIgnored private var mirrorCheckStartedAt: TimeInterval?
    @ObservationIgnored private var mirrorCheckPairs: [(user: [String: Float], avatar: [String: Float])] = []
    @ObservationIgnored private var recordedFrames: [PerceptionFeatures] = []
    @ObservationIgnored private var isDebugPanelPresented = false
    @ObservationIgnored private var sceneLifecycle = SceneLifecycle()
    private var isSceneActive: Bool { sceneLifecycle.isActive }
    @ObservationIgnored private var stabilityRecorder = StabilitySessionRecorder()
    @ObservationIgnored private var lastObservedSessionInterruptions: Int = 0
    @ObservationIgnored private var lastObservedThermalSessionInterruptions: Int = 0

    private var canMeasureTrackLatency: Bool {
        currentStateKind == .attending && playingAction == nil && !isDebugPanelPresented
    }

    @ObservationIgnored private var pendingAction: ActionTag?
    @ObservationIgnored private var pendingStopAction = false
    /// 害羞遮嘴时眼睛的闭合/眯眼混合量，随动作平滑进入和退出。
    @ObservationIgnored private var shyEyeBlend: Float = 0
    #if DEBUG
    /// 真机调试：`-playAction nod` 循环播放单个动作，便于录屏核对。
    @ObservationIgnored private var debugActionTag: ActionTag?
    @ObservationIgnored private var debugActionTask: Task<Void, Never>?
    @ObservationIgnored private var debugDisableHeadPose = false
    @ObservationIgnored private var debugFullTimeline = false
    @ObservationIgnored private var debugPoseTag: ActionTag?
    @ObservationIgnored private var debugPoseFraction: Double = 0.5
    @ObservationIgnored private var debugPreviewTag: ActionTag?
    /// 真机逐个验证形态键时冻结呼吸/眨眼与自动感知驱动，避免截图差异混入待机动作。
    @ObservationIgnored private var debugFreezeIdle = false
    #endif

    init(
        clock: any MMCore.Clock = SystemClock(),
        perceptionSource: (any PerceptionSource)? = nil,
        stateMachine: (any EmotionStateMachine)? = nil
    ) {
        let renderer = RealityKitAvatarRenderer()
        self.renderer = renderer
        self.root = renderer.root
        self.clock = clock
        self.brightnessController = ScreenBrightnessController(clock: clock)
        self.perceptionSource = perceptionSource
        self.stateMachine = stateMachine ?? RuleBasedEmotionStateMachine(clock: clock)
        self.brightnessController.onFirstRestoreWrite = { [weak self] writeTime in
            guard let self else { return }
            if let sample = self.wakeLatencyTracker.observeFirstRestoreWrite(at: writeTime) {
                self.latencyRecorder.record(sample, metric: "M_wake")
            }
        }
        syncReactionCooldownToStateMachine()
        syncPoutSettingsToStateMachine()

        var intensity: Float = 2300
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-light"),
           index + 1 < arguments.count,
           let value = Float(arguments[index + 1]) {
            intensity = value
        }
        if let index = arguments.firstIndex(of: "-playAction"),
           index + 1 < arguments.count {
            debugActionTag = ActionTag(rawValue: arguments[index + 1])
        }
        debugDisableHeadPose = arguments.contains("-disableHeadPose")
        debugFullTimeline = arguments.contains("-fullTimeline")
        if let index = arguments.firstIndex(of: "-actionPose"),
           index + 2 < arguments.count {
            debugPoseTag = ActionTag(rawValue: arguments[index + 1])
            debugPoseFraction = Double(arguments[index + 2]) ?? 0.5
        }
        if let index = arguments.firstIndex(of: "-previewAction"),
           index + 1 < arguments.count {
            debugPreviewTag = ActionTag(rawValue: arguments[index + 1])
        }
        // 真机逐项验收 52 个形态键：一个进程只置一个系数为 1。
        debugFreezeIdle = arguments.contains("-freezeIdle")
        if let index = arguments.firstIndex(of: "-blendName"),
           index + 1 < arguments.count {
            debugWeights[arguments[index + 1]] = 1
        }
        renderer.debugDisableHeadPose = debugDisableHeadPose
        #endif

        let light = DirectionalLight()
        light.light.intensity = intensity
        light.transform.rotation = simd_quatf(angle: -.pi / 4, axis: [1, 0, 0])
        // 不投实时阴影：短裤下摆会把整条腿罩进主光的阴影里，关掉投影让腿部与脸部亮度更均衡。
        light.shadow = nil
        root.addChild(light)

        camera.camera.fieldOfViewInDegrees = AvatarFraming.defaultFieldOfViewInDegrees
        camera.camera.near = AvatarFraming.defaultNear
        camera.camera.far = AvatarFraming.defaultFar
        registerSystemPowerObservers()
    }

    static func applyLightweightRenderingEffects(to content: inout RealityViewCameraContent) {
        content.renderingEffects.antialiasing = .none
        content.renderingEffects.motionBlur = .disabled
        content.renderingEffects.depthOfField = .disabled
        content.renderingEffects.cameraGrain = .disabled
        content.renderingEffects.dynamicRange = .standard
    }

    func configure(from composition: AppComposition) {
        guard !isConfiguredFromComposition else { return }
        isConfiguredFromComposition = true
        self.composition = composition
        self.clock = composition.clock
        self.brightnessController.updateClock(composition.clock)
        if self.perceptionSource == nil {
            self.perceptionSource = composition.makePerceptionSource()
        }
        self.stateMachine = composition.makeEmotionStateMachine()
        syncReactionCooldownToStateMachine()
        syncPoutSettingsToStateMachine()
        startSongDiagnosticsObserver(coordinator: composition.songCoordinator)
        syncSongReadiness()
        syncSingingActiveToStateMachine()
    }

    func load() async {
        do {
            photoSnapshotter = nil
            capabilities = nil
            avatarFraming = nil
            capabilities = try await renderer.load(named: "minimate")
            frameCamera()
            photoSnapshotter = nil
            #if DEBUG
            if let tag = debugPoseTag {
                renderer.debugPoseAction(tag, at: debugPoseFraction)
            } else if debugFullTimeline {
                renderer.debugPlayFullTimeline()
            } else {
                startDebugActionLoopIfNeeded()
            }
            if let tag = debugPreviewTag {
                preview(tag, loop: true)
            }
            #endif
        } catch {
            loadError = "形象加载失败：\(error)"
        }
    }

    // MARK: - 感知生命周期

    private func setIdleTimerDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }

    func startPerception() async {
        #if DEBUG
        if debugFreezeIdle { return }
        #endif
        guard perceptionTask == nil, !isStartingPerception else { return }
        guard let source = perceptionSource else { return }

        isStartingPerception = true
        perceptionGeneration &+= 1
        let generation = perceptionGeneration
        defer {
            if perceptionGeneration == generation {
                isStartingPerception = false
            }
        }

        perceptionErrorMessage = nil
        let stream = source.features
        do {
            try await source.start()
        } catch let error as PerceptionError {
            guard perceptionGeneration == generation else { return }
            switch error {
            case .cameraPermissionDenied:
                perceptionErrorMessage = "未获得摄像头权限，请在系统设置中开启以启用视线跟随（形象仍可正常待机）。"
            case .faceTrackingUnsupported:
                perceptionErrorMessage = "当前设备不支持前置人脸追踪（形象仍可正常待机）。"
            case .sessionInterrupted:
                perceptionErrorMessage = "摄像头会话暂时中断，恢复后将自动继续。"
            }
            return
        } catch {
            guard perceptionGeneration == generation else { return }
            perceptionErrorMessage = "感知启动失败：\(error.localizedDescription)"
            return
        }

        // 启动挂起期间若已离页或被 stopPerception()，立刻关闭摄像头防泄漏
        guard !Task.isCancelled, perceptionGeneration == generation else {
            source.stop()
            return
        }

        if isSceneActive {
            setIdleTimerDisabled(true)
            lastAppliedPowerProfile = nil
            brightnessController.attachIfNeeded()
            refreshSystemPowerState(reapplyProfile: false, refreshDiagnosticsIfPresented: false)
            applyPowerProfileIfNeeded()
        }
        let snapshotterAdapter = AvatarSnapshotAdapter { [weak self] in
            guard let self else { throw AvatarOffscreenSnapshotError.rendererUnavailable }
            return try self.makeOrReusePhotoSnapshotter()
        }
        photoFlowCoordinator.configure(
            captureSource: source as? PhotoCaptureSource,
            mouthSource: source as? MouthActivitySource,
            snapshotter: snapshotterAdapter,
            onCueEvent: { [weak self] event in
                self?.injectConversationEvent(event)
            },
            onGestureSuspendChanged: { [weak self] suspended in
                self?.setPhotoFlowGestureSuspended(suspended)
            },
            onHoldReplies: { [weak self] in
                self?.conversationEngine?.holdReplies()
            },
            onReleaseReplies: { [weak self] cutoff in
                self?.conversationEngine?.releaseReplies(discardingTurnsStartedBefore: cutoff)
            },
            onCloudVoiceSuspendedChanged: { [weak self] suspended in
                let engine = await MainActor.run { self?.conversationEngine }
                await engine?.setCloudVoiceSuspended(suspended)
            },
            onFlowActiveChanged: { [weak self] _ in
                guard let self else { return }
                self.evaluatePresenceTier(at: self.clock.now.timeIntervalSinceReferenceDate)
                self.applyPowerProfileIfNeeded()
                self.syncSongReadiness()
            }
        )
        perceptionTask = Task { [weak self] in
            for await features in stream {
                guard let self, !Task.isCancelled, self.perceptionGeneration == generation else { break }
                self.photoFlowCoordinator.feedPerceptionFeatures(features)
                self.handleIncomingFeatures(features)
                await self.stateMachine.handle(features)
                // 收到感知帧后立即同步求值最新姿态，消除额外 1~2 帧 actor hop 延迟并保持调试面板实时刷新
                guard !Task.isCancelled, self.perceptionGeneration == generation else { break }
                let evalTime = self.clock.now.timeIntervalSinceReferenceDate
                let pose = await self.stateMachine.pose(at: evalTime)
                let state = await self.stateMachine.state
                guard !Task.isCancelled, self.perceptionGeneration == generation else { break }
                self.applyEvaluatedPose(pose, state: state, at: evalTime)
                self.observePostPerception(features: features, state: state, pose: pose)
            }
        }
    }

    func stopPerception() {
        photoFlowCoordinator.stop()
        brightnessController.restoreImmediately()
        lastAppliedPowerProfile = nil
        stopPowerDiagnosticsPolling()
        setIdleTimerDisabled(false)
        if isRunningStabilityTest {
            stopStabilityTest()
        }
        perceptionGeneration &+= 1
        isStartingPerception = false
        perceptionTask?.cancel()
        perceptionTask = nil
        perceptionSource?.stop()
        poseTask?.cancel()
        poseTask = nil
        lastPoseEvaluatedAt = nil
        mouthSimulationTask?.cancel()
        mouthSimulationTask = nil
        isSimulatingSpeechMouth = false
        debugAudioLevel = 0
        conversationQueueGeneration &+= 1
        conversationEventTask?.cancel()
        conversationEventTask = nil
        pendingConversationItems.removeAll()
        isFaceTracked = false
        isLookingAtScreen = false
        lastForwardedLookingAtScreen = nil
        conversationEngine?.setUserLookingAtScreen(nil)
        arkitMouthMotionTracker.reset()
        lastForwardedMouthSpeaking = nil
        conversationEngine?.setUserMouthSpeaking(nil)
        gazeGatePolicy.reset()
        currentGazeDecision = .normal
        lastForwardedGazeDecision = nil
        conversationEngine?.setGazeDecision(.normal)
        latestFacePosition = nil
        latestFaceSignals = FaceSignals()
        detectedHandCount = 0
        trackLatencyTracker.reset()
        reflexLatencyTracker.reset()
        feedbackLatencyTracker.reset()
        if isRunningMirrorCheck {
            stopMirrorCheck()
        }
    }

    func handleBackground() async {
        let backgroundNow = clock.now.timeIntervalSinceReferenceDate
        brightnessController.restoreAndDetach()
        wakeLatencyTracker.reset()
        presenceTierPolicy.reset(at: backgroundNow)
        lastPresenceEvaluatedAt = backgroundNow
        isEventAssistantSpeaking = false
        isEventUserTurnActive = false
        lastObservedTurnPhase = .idle
        usesAwayBackground = false
        lastAppliedPowerProfile = nil
        stopPowerDiagnosticsPolling()
        let backgroundGeneration = sceneLifecycle.enterBackground()
        composition?.clearInvitationPreview()
        syncInvitationPresence()
        photoFlowCoordinator.sendControl(.interrupted)
        setIdleTimerDisabled(false)
        #if DEBUG
        cancelTTSNetworkProbe()
        #endif
        composition?.beginBackgroundSongGraceIfNeeded()
        syncSongReadiness()
        await stopConversation()
        guard sceneLifecycle.allowsBackgroundWork(generation: backgroundGeneration) else { return }
        composition?.limitBackgroundMemoryWork()
        if isRunningStabilityTest {
            stopStabilityTest()
        }
        poseTask?.cancel()
        poseTask = nil
        lastPoseEvaluatedAt = nil
        mouthSimulationTask?.cancel()
        mouthSimulationTask = nil
        isSimulatingSpeechMouth = false
        debugAudioLevel = 0
        conversationQueueGeneration &+= 1
        conversationEventTask?.cancel()
        conversationEventTask = nil
        pendingConversationItems.removeAll()
        let now = clock.now.timeIntervalSinceReferenceDate
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            await ruleBased.resetToIdle(at: now)
        }
        guard sceneLifecycle.allowsBackgroundWork(generation: backgroundGeneration) else { return }
        currentStateKind = .idle
        currentBaseEmotion = .neutral
        currentHeldCue = nil
        isFaceTracked = false
        isLookingAtScreen = false
        lastForwardedLookingAtScreen = nil
        conversationEngine?.setUserLookingAtScreen(nil)
        arkitMouthMotionTracker.reset()
        lastForwardedMouthSpeaking = nil
        conversationEngine?.setUserMouthSpeaking(nil)
        gazeGatePolicy.reset()
        currentGazeDecision = .normal
        lastForwardedGazeDecision = nil
        latestFacePosition = nil
        latestFaceSignals = FaceSignals()
        detectedHandCount = 0
        latestHeadRotation = .zero
        latestEyeTarget = .zero
        latestPose = AvatarPose()
        pendingStateMachineAction = nil
        trackLatencyTracker.reset()
        reflexLatencyTracker.reset()
        feedbackLatencyTracker.reset()
        if isRunningMirrorCheck {
            stopMirrorCheck()
        }
    }

    func handleForeground() async {
        let wasBackgrounded = !sceneLifecycle.isActive
        sceneLifecycle.enterForeground()
        syncInvitationPresence()
        if wasBackgrounded {
            let foregroundNow = clock.now.timeIntervalSinceReferenceDate
            presenceTierPolicy.reset(at: foregroundNow)
            lastPresenceEvaluatedAt = foregroundNow
            wakeLatencyTracker.reset()
            lastAppliedPowerProfile = nil
        }
        refreshSystemPowerState(reapplyProfile: !wasBackgrounded, refreshDiagnosticsIfPresented: false)
        if isAvatarScreenVisible && isSceneActive {
            brightnessController.attachIfNeeded()
            if wasBackgrounded {
                applyPowerProfileIfNeeded()
            }
        }
        firstGreetingFailureCount = 0
        lastFirstGreetingFailureAt = nil
        composition?.endBackgroundSongGraceIfNeeded()
        composition?.recoverMemory()
        syncSongReadiness()
        if perceptionTask != nil {
            setIdleTimerDisabled(true)
        } else {
            await startPerception()
        }
        await startConversation()
        evaluateFirstGreetingTrigger()
        if isDebugPanelPresented && isSceneActive {
            startPowerDiagnosticsPolling()
        }
        if wasBackgrounded && isAvatarScreenVisible && isSceneActive {
            applyPowerProfileIfNeeded()
        }
    }

    func setDebugPanelPresented(_ presented: Bool) {
        isDebugPanelPresented = presented
        if presented {
            refreshSystemPowerState(reapplyProfile: false, refreshDiagnosticsIfPresented: false)
        }
        evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
        if isRunningStabilityTest {
            let now = clock.now.timeIntervalSinceReferenceDate
            if presented {
                stabilityRecorder.pause(at: now)
            } else {
                stabilityRecorder.resume(at: now)
            }
        }
        if presented {
            syncDebugOnlyDiagnosticsSnapshot()
            startPowerDiagnosticsPolling()
        } else {
            stopPowerDiagnosticsPolling()
        }
    }

    private func syncDebugOnlyDiagnosticsSnapshot() {
        if latestHeadRotation != latestPose.headRotation {
            latestHeadRotation = latestPose.headRotation
        }
        if latestEyeTarget != latestPose.eyeTarget {
            latestEyeTarget = latestPose.eyeTarget
        }
        #if os(iOS)
        if let arkitSource = perceptionSource as? ARKitPerceptionSource {
            let handCount = arkitSource.lastDetectedHandCount
            if detectedHandCount != handCount {
                detectedHandCount = handCount
            }
            let gestureDiag = arkitSource.lastGestureDiagnostics
            if lastGestureDiagnostics != gestureDiag {
                lastGestureDiagnostics = gestureDiag
            }
            let latestThermal = arkitSource.currentThermalState
            if thermalState != latestThermal {
                thermalState = latestThermal
                applyPowerProfileIfNeeded()
            }
            let latestGestureHz = arkitSource.effectiveGestureRateHz
            if effectiveGestureRateHz != latestGestureHz {
                effectiveGestureRateHz = latestGestureHz
            }
        } else {
            let currentThermal = ProcessInfo.processInfo.thermalState
            if thermalState != currentThermal {
                thermalState = currentThermal
            }
            let configuredHz = lastAppliedPowerProfile?.gestureCeilingHz ?? 12.0
            let latestGestureHz = ThermalGesturePolicy.effectiveRate(configuredHz: configuredHz, thermalState: currentThermal)
            if effectiveGestureRateHz != latestGestureHz {
                effectiveGestureRateHz = latestGestureHz
            }
            if detectedHandCount != 0 {
                detectedHandCount = 0
            }
        }
        #else
        let currentThermal = ProcessInfo.processInfo.thermalState
        if thermalState != currentThermal {
            thermalState = currentThermal
        }
        let configuredHz = lastAppliedPowerProfile?.gestureCeilingHz ?? 12.0
        let latestGestureHz = ThermalGesturePolicy.effectiveRate(configuredHz: configuredHz, thermalState: currentThermal)
        if effectiveGestureRateHz != latestGestureHz {
            effectiveGestureRateHz = latestGestureHz
        }
        if detectedHandCount != 0 {
            detectedHandCount = 0
        }
        #endif
    }

    private func applyEvaluatedPose(_ pose: AvatarPose, state: AvatarState, at evalTime: TimeInterval) {
        lastPoseEvaluatedAt = evalTime
        latestPose = pose
        if currentStateKind != state.kind {
            currentStateKind = state.kind
        }
        if currentBaseEmotion != state.baseEmotion {
            currentBaseEmotion = state.baseEmotion
        }
        if currentHeldCue != state.heldCue {
            currentHeldCue = state.heldCue
        }
        if isDebugPanelPresented {
            if latestHeadRotation != pose.headRotation {
                latestHeadRotation = pose.headRotation
            }
            if latestEyeTarget != pose.eyeTarget {
                latestEyeTarget = pose.eyeTarget
            }
        }
        if let cmd = pose.action {
            pendingStateMachineAction = cmd
        }
    }

    private func refreshPowerDiagnostics() {
        refreshSystemPowerState(reapplyProfile: true, refreshDiagnosticsIfPresented: false)
        let now = clock.now.timeIntervalSinceReferenceDate
        let screenBrightness = brightnessController.currentScreenBrightness()
        let faceTrackingFPS: Int?
        #if os(iOS)
        if let arkitSource = perceptionSource as? ARKitPerceptionSource {
            let latestGestureHz = arkitSource.effectiveGestureRateHz
            if effectiveGestureRateHz != latestGestureHz {
                effectiveGestureRateHz = latestGestureHz
            }
            let fps = arkitSource.currentFaceTrackingFramesPerSecond
            faceTrackingFPS = fps > 0 ? fps : nil
        } else {
            faceTrackingFPS = nil
        }
        #else
        faceTrackingFPS = nil
        #endif

        let profile = lastAppliedPowerProfile ?? PowerProfileResolver.resolve(currentPowerConditions())
        let snapshot = PowerDiagnostics(
            presenceTier: presenceTierPolicy.tier,
            remainingUntilAway: presenceTierPolicy.remainingUntilAway(at: now),
            awayTimeoutSeconds: awayTimeoutSeconds,
            userBrightness: brightnessController.userBrightness,
            screenBrightness: screenBrightness,
            isBrightnessSuspendedByUser: brightnessController.isSuspendedByUser,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            thermalState: thermalState,
            gestureCeilingHz: profile.gestureCeilingHz,
            gestureScoutHz: profile.gestureScoutHz,
            gestureRateHz: effectiveGestureRateHz,
            faceTrackingFPS: faceTrackingFPS
        )
        if powerDiagnostics != snapshot {
            powerDiagnostics = snapshot
        }
    }

    private func startPowerDiagnosticsPolling() {
        if powerDiagnosticsTask != nil {
            refreshPowerDiagnostics()
            return
        }
        refreshPowerDiagnostics()
        powerDiagnosticsTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { break }
                self.refreshPowerDiagnostics()
            }
        }
    }

    private func stopPowerDiagnosticsPolling() {
        powerDiagnosticsTask?.cancel()
        powerDiagnosticsTask = nil
    }

    // MARK: - 005 离屏快照复用与拍照探针 seam

    func makeOrReusePhotoSnapshotter() throws -> AvatarOffscreenSnapshotter {
        if let photoSnapshotter {
            return photoSnapshotter
        }
        guard capabilities != nil, let avatarFraming else {
            throw AvatarOffscreenSnapshotError.rendererUnavailable
        }
        let snapshotter = try AvatarOffscreenSnapshotter(avatarRenderer: renderer, framing: avatarFraming)
        photoSnapshotter = snapshotter
        return snapshotter
    }

    func makePhotoSnapshotterForDebug() throws -> AvatarOffscreenSnapshotter {
        try makeOrReusePhotoSnapshotter()
    }

    /// 口型探针开启期间按正式拍照口径让出手势 Vision；关闭时必须立即恢复当前能耗档案。
    func setPhotoProbeGestureSuspended(_ suspended: Bool) {
        guard isPhotoProbeGestureSuspended != suspended else { return }
        isPhotoProbeGestureSuspended = suspended
        if !suspended {
            // 恢复路径强制重算并写回，不依赖“数值是否与上次相同”的差分判断。
            lastAppliedPowerProfile = nil
        }
        applyPowerProfileIfNeeded()
    }

    private func setPhotoFlowGestureSuspended(_ suspended: Bool) {
        guard isPhotoFlowGestureSuspended != suspended else { return }
        isPhotoFlowGestureSuspended = suspended
        if !suspended {
            lastAppliedPowerProfile = nil
        }
        applyPowerProfileIfNeeded()
    }

    // MARK: - 008 在场档位与能耗档案控制

    func setAwayTimeoutSeconds(_ seconds: TimeInterval) {
        presenceTierPolicy.params.awayAfter = seconds
        awayTimeoutSeconds = presenceTierPolicy.params.awayAfter
        evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
        if isDebugPanelPresented {
            refreshPowerDiagnostics()
        }
    }

    func recordTouchPresence() {
        recordPresenceEvent(.touch)
    }

    private func recordPresenceEvent(_ event: PresenceEvent) {
        let now = clock.now.timeIntervalSinceReferenceDate
        wakeLatencyTracker.reset()
        _ = presenceTierPolicy.record(event, at: now)
        lastPresenceEvaluatedAt = now
        applyPowerProfileIfNeeded()
    }

    private func currentPresenceInputs(isFaceTracked: Bool) -> PresenceInputs {
        let engineSpeaking = isConversationRunning && conversationDiagnostics.turnPhase == .speaking
        let engineTurnActive = isConversationRunning
            && (conversationDiagnostics.turnPhase == .listening || conversationDiagnostics.turnPhase == .thinking)
        return PresenceInputs(
            isFaceTracked: isFaceTracked,
            isAssistantSpeaking: isEventAssistantSpeaking || engineSpeaking,
            isUserTurnActive: isEventUserTurnActive || engineTurnActive || isSongActive,
            isDebugPanelPresented: isDebugPanelPresented,
            isPhotoFlowActive: photoFlowCoordinator.isPhotoFlowActive
        )
    }

    private func registerSystemPowerObservers() {
        let center = NotificationCenter.default
        let lowPowerToken = center.addObserver(
            forName: Notification.Name.NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.refreshSystemPowerState(reapplyProfile: true)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.refreshSystemPowerState(reapplyProfile: true)
                }
            }
        }
        systemPowerObserverBag.add(lowPowerToken)

        let thermalToken = center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.refreshSystemPowerState(reapplyProfile: true)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.refreshSystemPowerState(reapplyProfile: true)
                }
            }
        }
        systemPowerObserverBag.add(thermalToken)
    }

    private func refreshSystemPowerState(
        reapplyProfile: Bool,
        refreshDiagnosticsIfPresented: Bool = true
    ) {
        let latestLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let latestThermal = ProcessInfo.processInfo.thermalState
        var didChange = false
        if isLowPowerModeEnabled != latestLowPower {
            isLowPowerModeEnabled = latestLowPower
            didChange = true
        }
        if thermalState != latestThermal {
            thermalState = latestThermal
            didChange = true
        }
        guard didChange else { return }
        if reapplyProfile {
            applyPowerProfileIfNeeded()
        }
        if refreshDiagnosticsIfPresented && isDebugPanelPresented {
            refreshPowerDiagnostics()
        }
    }

    private func currentPowerConditions() -> PowerConditions {
        PowerConditions(
            tier: presenceTierPolicy.tier,
            thermalState: thermalState,
            isLowPowerModeEnabled: isLowPowerModeEnabled,
            isPhotoFlowLocked: photoFlowCoordinator.isPhotoFlowActive,
            configuredGestureHz: 12.0,
            supportsReducedFaceTrackingRate: false,
            supportsReducedRenderRate: false
        )
    }

    private func evaluatePresenceTier(isFaceTracked: Bool? = nil, at now: TimeInterval) {
        let tracked = isFaceTracked ?? self.isFaceTracked
        let previousTier = presenceTierPolicy.tier
        let inputs = currentPresenceInputs(isFaceTracked: tracked)
        let newTier = presenceTierPolicy.update(inputs, at: now)
        lastPresenceEvaluatedAt = now

        if previousTier == .away && newTier == .present && (inputs.hasHoldSignal || !tracked) {
            wakeLatencyTracker.reset()
        }

        applyPowerProfileIfNeeded()

        if previousTier == .away && newTier == .present {
            wakeLatencyTracker.reset()
        }
    }

    private func applyPowerProfileIfNeeded() {
        let profile = PowerProfileResolver.resolve(currentPowerConditions())
        let effectiveDimmed = profile.isDisplayDimmed && isAvatarScreenVisible && isSceneActive
        let effectiveAwayBackground = profile.usesAwayBackground && isAvatarScreenVisible && isSceneActive
        let gestureSuspended = isPhotoProbeGestureSuspended || isPhotoFlowGestureSuspended
        let effectiveGestureCeilingHz = gestureSuspended ? 0 : profile.gestureCeilingHz
        let effectiveGestureScoutHz = gestureSuspended ? 0 : profile.gestureScoutHz

        if lastAppliedPowerProfile?.gestureCeilingHz != effectiveGestureCeilingHz
            || lastAppliedPowerProfile?.gestureScoutHz != effectiveGestureScoutHz
        {
            perceptionSource?.setGestureRates(
                ceilingHz: effectiveGestureCeilingHz,
                scoutHz: effectiveGestureScoutHz
            )
            #if os(iOS)
            if isDebugPanelPresented || isRunningStabilityTest,
               let arkitSource = perceptionSource as? ARKitPerceptionSource
            {
                let latestGestureHz = arkitSource.effectiveGestureRateHz
                if effectiveGestureRateHz != latestGestureHz {
                    effectiveGestureRateHz = latestGestureHz
                }
            }
            #endif
        }

        if lastAppliedPowerProfile?.isDisplayDimmed != effectiveDimmed
            || brightnessController.isDimmedRequested != effectiveDimmed
        {
            _ = brightnessController.setDimmed(effectiveDimmed)
        }

        if usesAwayBackground != effectiveAwayBackground {
            usesAwayBackground = effectiveAwayBackground
        }

        lastAppliedPowerProfile = PowerProfile(
            gestureCeilingHz: effectiveGestureCeilingHz,
            gestureScoutHz: effectiveGestureScoutHz,
            faceTrackingRate: profile.faceTrackingRate,
            renderRate: profile.renderRate,
            isDisplayDimmed: effectiveDimmed,
            usesAwayBackground: effectiveAwayBackground
        )
    }

    // MARK: - SC-006 稳定性压测（10 / 60 分钟）

    func setStabilityTargetDuration(_ seconds: TimeInterval) {
        guard !isRunningStabilityTest else { return }
        guard seconds == 600 || seconds == 3600 else { return }
        stabilityTargetDuration = seconds
    }

    func startStabilityTest() {
        let now = clock.now.timeIntervalSinceReferenceDate
        stabilityRecorder = StabilitySessionRecorder(targetDuration: stabilityTargetDuration)
        stabilityRecorder.start(at: now, initialThermalLevel: StabilityThermalLevel(thermalState))
        #if os(iOS)
        if let arkitSource = perceptionSource as? ARKitPerceptionSource {
            lastObservedSessionInterruptions = arkitSource.sessionInterruptionCount
            lastObservedThermalSessionInterruptions = arkitSource.thermalSessionInterruptionCount
        } else {
            lastObservedSessionInterruptions = 0
            lastObservedThermalSessionInterruptions = 0
        }
        #else
        lastObservedSessionInterruptions = 0
        lastObservedThermalSessionInterruptions = 0
        #endif
        if isDebugPanelPresented {
            stabilityRecorder.pause(at: now)
        }
        lastStabilityReport = nil
        stabilityElapsed = 0
        stabilitySampleCount = 0
        currentFps = 0
        currentMemoryMB = 0
        isRunningStabilityTest = true
    }

    func stopStabilityTest() {
        guard isRunningStabilityTest else { return }
        syncARKitStabilityState(at: clock.now.timeIntervalSinceReferenceDate)
        let report = stabilityRecorder.finish()
        lastStabilityReport = report
        stabilityElapsed = report.duration
        stabilitySampleCount = report.sampleCount
        isRunningStabilityTest = false
    }

    /// 统一同步 ARKit 热状态、中断态与中断计数增量（避免中断期间无新帧时漏记或恢复降温后误判热态中断）。
    private func syncARKitStabilityState(at timestamp: TimeInterval) {
        #if os(iOS)
        if let arkitSource = perceptionSource as? ARKitPerceptionSource {
            let latestThermal = arkitSource.currentThermalState
            if thermalState != latestThermal {
                thermalState = latestThermal
                applyPowerProfileIfNeeded()
            }
            if isDebugPanelPresented || isRunningStabilityTest {
                let latestGestureHz = arkitSource.effectiveGestureRateHz
                if effectiveGestureRateHz != latestGestureHz {
                    effectiveGestureRateHz = latestGestureHz
                }
                if isDebugPanelPresented,
                   powerDiagnostics != nil,
                   powerDiagnostics?.gestureRateHz != latestGestureHz
                {
                    powerDiagnostics?.gestureRateHz = latestGestureHz
                }
            }
            if isFaceTracked, arkitSource.isSessionInterrupted {
                isFaceTracked = false
            }
            if isRunningStabilityTest {
                let totalCount = arkitSource.sessionInterruptionCount
                let thermalCount = arkitSource.thermalSessionInterruptionCount
                if totalCount > lastObservedSessionInterruptions {
                    let totalDelta = totalCount - lastObservedSessionInterruptions
                    let thermalDelta = max(0, min(totalDelta, thermalCount - lastObservedThermalSessionInterruptions))
                    let nonThermalDelta = totalDelta - thermalDelta
                    let currentThermal = StabilityThermalLevel(thermalState)
                    let thermalLevelForInterrupt = max(currentThermal, .serious)
                    for _ in 0..<thermalDelta {
                        stabilityRecorder.recordSessionInterruption(at: timestamp, thermalLevel: thermalLevelForInterrupt)
                    }
                    for _ in 0..<nonThermalDelta {
                        stabilityRecorder.recordSessionInterruption(at: timestamp, thermalLevel: .nominal)
                    }
                    lastObservedSessionInterruptions = totalCount
                    lastObservedThermalSessionInterruptions = thermalCount
                } else if totalCount < lastObservedSessionInterruptions {
                    lastObservedSessionInterruptions = totalCount
                    lastObservedThermalSessionInterruptions = thermalCount
                }
            }
        }
        #endif
    }

    func clearStabilityTest() {
        stabilityRecorder.reset()
        lastStabilityReport = nil
        stabilityElapsed = 0
        stabilitySampleCount = 0
        currentFps = 0
        currentMemoryMB = 0
        isRunningStabilityTest = false
    }

    func handleScreenAppear() {
        let wasVisible = isAvatarScreenVisible
        isAvatarScreenVisible = true
        syncInvitationPresence()
        let now = clock.now.timeIntervalSinceReferenceDate
        if !wasVisible {
            firstGreetingFailureCount = 0
            lastFirstGreetingFailureAt = nil
            presenceTierPolicy.reset(at: now)
            lastPresenceEvaluatedAt = now
            lastAppliedPowerProfile = nil
        }
        if isSceneActive {
            brightnessController.attachIfNeeded()
        }
        refreshSystemPowerState(reapplyProfile: false, refreshDiagnosticsIfPresented: false)
        applyPowerProfileIfNeeded()
        evaluateFirstGreetingTrigger()
        syncSongReadiness()
    }

    func handleScreenDisappear() {
        isAvatarScreenVisible = false
        syncInvitationPresence()
        wakeLatencyTracker.reset()
        if !isDebugPanelPresented {
            brightnessController.restoreAndDetach()
        } else {
            brightnessController.restoreImmediately()
        }
        usesAwayBackground = false
        lastAppliedPowerProfile = nil
        syncSongReadiness()
        if !isDebugPanelPresented {
            #if DEBUG
            cancelTTSNetworkProbe()
            #endif
            stopPerception()
            _ = detachAndBeginConversationStop(resetAvatarState: false)
        }
    }

    func resetGestureCounters() {
        lastGestureEvent = nil
        gestureEventCounts.removeAll()
    }

    func setReactionCooldown(_ seconds: Double) {
        guard seconds.isFinite else { return }
        reactionCooldownSeconds = min(max(seconds, 3.0), 8.0)
        syncReactionCooldownToStateMachine()
    }

    private func syncReactionCooldownToStateMachine() {
        cooldownSyncTask?.cancel()
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            cooldownSyncTask = Task { [weak self] in
                guard let self, !Task.isCancelled else { return }
                await ruleBased.updateCooldown(self.reactionCooldownSeconds)
            }
        }
    }

    private func handleIncomingFeatures(_ features: PerceptionFeatures) {
        if isFaceTracked != features.isFaceTracked {
            isFaceTracked = features.isFaceTracked
        }
        if isLookingAtScreen != features.isLookingAtScreen {
            isLookingAtScreen = features.isLookingAtScreen
        }
        if isDebugPanelPresented {
            if latestFacePosition != features.facePosition {
                latestFacePosition = features.facePosition
            }
            if latestFaceSignals != features.signals {
                latestFaceSignals = features.signals
            }
        }

        let looking = features.isFaceTracked && features.isLookingAtScreen
        if looking != lastForwardedLookingAtScreen {
            lastForwardedLookingAtScreen = looking
            conversationEngine?.setUserLookingAtScreen(looking)
        }

        let mouthSpeaking = arkitMouthMotionTracker.ingest(features)
        if mouthSpeaking != lastForwardedMouthSpeaking {
            lastForwardedMouthSpeaking = mouthSpeaking
            conversationEngine?.setUserMouthSpeaking(mouthSpeaking)
        }

        let decision = gazeGatePolicy.update(
            isFaceTracked: features.isFaceTracked,
            isLookingAtScreen: features.isLookingAtScreen,
            at: features.timestamp
        )
        if decision != currentGazeDecision {
            currentGazeDecision = decision
        }
        if decision != lastForwardedGazeDecision {
            lastForwardedGazeDecision = decision
            conversationEngine?.setGazeDecision(decision)
        }

        if let gesture = features.gesture {
            lastGestureEvent = gesture
            gestureEventCounts[gesture.kind, default: 0] += 1
            if gesture.kind == .shush {
                conversationEngine?.setMuted(true)
            }
        }
        #if os(iOS)
        if let arkitSource = perceptionSource as? ARKitPerceptionSource {
            if isDebugPanelPresented {
                let handCount = arkitSource.lastDetectedHandCount
                if detectedHandCount != handCount {
                    detectedHandCount = handCount
                }
                let gestureDiag = arkitSource.lastGestureDiagnostics
                if lastGestureDiagnostics != gestureDiag {
                    lastGestureDiagnostics = gestureDiag
                }
            }
            syncARKitStabilityState(at: features.timestamp)
        } else {
            let currentThermal = ProcessInfo.processInfo.thermalState
            if thermalState != currentThermal {
                thermalState = currentThermal
            }
            if isDebugPanelPresented || isRunningStabilityTest {
                let configuredHz = lastAppliedPowerProfile?.gestureCeilingHz ?? 12.0
                let latestGestureHz = ThermalGesturePolicy.effectiveRate(configuredHz: configuredHz, thermalState: currentThermal)
                if effectiveGestureRateHz != latestGestureHz {
                    effectiveGestureRateHz = latestGestureHz
                }
            }
            if isDebugPanelPresented, detectedHandCount != 0 {
                detectedHandCount = 0
            }
        }
        #else
        let currentThermal = ProcessInfo.processInfo.thermalState
        if thermalState != currentThermal {
            thermalState = currentThermal
        }
        if isDebugPanelPresented || isRunningStabilityTest {
            let configuredHz = lastAppliedPowerProfile?.gestureCeilingHz ?? 12.0
            let latestGestureHz = ThermalGesturePolicy.effectiveRate(configuredHz: configuredHz, thermalState: currentThermal)
            if effectiveGestureRateHz != latestGestureHz {
                effectiveGestureRateHz = latestGestureHz
            }
        }
        if isDebugPanelPresented, detectedHandCount != 0 {
            detectedHandCount = 0
        }
        #endif

        if features.gesture != nil {
            recordPresenceEvent(.gesture)
        }
        wakeLatencyTracker.observeFaceFrame(
            isFaceTracked: features.isFaceTracked,
            tier: presenceTierPolicy.tier,
            at: features.timestamp
        )
        evaluatePresenceTier(
            isFaceTracked: features.isFaceTracked,
            at: clock.now.timeIntervalSinceReferenceDate
        )

        if canMeasureTrackLatency {
            trackLatencyTracker.observeFacePosition(
                features.facePosition,
                currentHeadRotation: latestPose.headRotation,
                at: features.timestamp
            )
        } else {
            trackLatencyTracker.reset()
        }

        if isRecordingPerception {
            recordedFrames.append(features)
            recordedFrameCount = recordedFrames.count
            if recordedFrames.count >= Self.maxRecordedFrames {
                stopPerceptionRecording()
            }
        }
    }

    // MARK: - 感知录制与指标导出

    func startPerceptionRecording() {
        recordedFrames.removeAll(keepingCapacity: true)
        recordedFrameCount = 0
        lastRecordedJSONLines = nil
        isRecordingPerception = true
    }

    func stopPerceptionRecording() {
        guard isRecordingPerception else { return }
        isRecordingPerception = false
        guard !recordedFrames.isEmpty else {
            lastRecordedJSONLines = nil
            return
        }
        if let data = try? ScriptedPerceptionSource.encodeJSONLines(recordedFrames),
           let text = String(data: data, encoding: .utf8) {
            lastRecordedJSONLines = text
        }
    }

    func clearPerceptionRecording() {
        isRecordingPerception = false
        recordedFrames.removeAll()
        recordedFrameCount = 0
        lastRecordedJSONLines = nil
    }

    func metricsCSV() -> String {
        latencyRecorder.csv()
    }

    func clearMetrics() {
        latencyRecorder = LatencyRecorder()
        mergedConversationMetricTurnIDs.removeAll()
        trackLatencyTracker.reset()
        reflexLatencyTracker.reset()
        feedbackLatencyTracker.reset()
        wakeLatencyTracker.reset()
    }

    // MARK: - M2 语音对话生命周期与调参

    func startConversation() async {
        #if DEBUG
        if debugFreezeIdle { return }
        #endif
        guard !isConversationRunning, !isStartingConversation, conversationEngine == nil else { return }
        guard let composition else {
            conversationStatusMessage = "未配置语音模型，请前往设置添加"
            return
        }

        conversationLifecycleGeneration &+= 1
        let generation = conversationLifecycleGeneration
        isStartingConversation = true
        defer {
            if conversationLifecycleGeneration == generation {
                isStartingConversation = false
            }
        }

        guard let lease = await composition.conversationLifecycle.acquireLease(for: conversationOwnerID) else {
            return
        }
        guard !Task.isCancelled,
              generation == conversationLifecycleGeneration,
              composition.conversationLifecycle.isCurrent(lease)
        else {
            _ = composition.conversationLifecycle.release(lease: lease)
            return
        }

        let built: AppComposition.BuiltConversation
        do {
            #if DEBUG
            let fillerPolicy = FillerPolicy(
                threshold: .milliseconds(fillerThresholdMs),
                minTurnsBetween: conversationDiagnostics.fillerPolicy.minTurnsBetween
            )
            #else
            let fillerPolicy = FillerPolicy()
            #endif
            built = try await composition.makeConversationEngine(
                voiceGateKind: conversationDiagnostics.gateKind,
                voiceGateParams: conversationDiagnostics.voiceGateParams,
                playbackGain: conversationDiagnostics.playbackGain,
                outputLevelHoldDuration: conversationDiagnostics.outputLevelHoldDuration,
                bargeInParams: conversationDiagnostics.bargeInParams,
                fillerPolicy: fillerPolicy,
                mouthVoiceGateEnabled: conversationDiagnostics.isMouthVoiceGateEnabled
            )
        } catch {
            _ = composition.conversationLifecycle.release(lease: lease)
            guard generation == conversationLifecycleGeneration else { return }
            conversationStatusMessage = conversationStatusMessage(for: error)
            return
        }

        let engine = built.engine
        let recorder = built.recorder
        let teardown: @MainActor () async -> Void = { [engine, recorder, composition] in
            await engine.stop()
            await composition.finishRecording(recorder)
        }

        let attached: Bool
        if !Task.isCancelled, generation == conversationLifecycleGeneration {
            attached = composition.conversationLifecycle.attachTeardown(for: lease, teardown: teardown)
        } else {
            _ = composition.conversationLifecycle.release(lease: lease)
            attached = false
        }
        guard attached else {
            await engine.stop()
            await composition.finishRecording(recorder)
            return
        }

        conversationEngine = engine
        syncInvitationPresence()
        turnRecorder = recorder
        photoFlowCoordinator.attachConversationAudio(
            audioIO: built.audioIO,
            presetPlayer: built.presetPlayer
        )
        do {
            try await engine.start(context: built.context)
        } catch {
            guard composition.conversationLifecycle.isCurrent(lease) else {
                return
            }
            conversationEngine = nil
            turnRecorder = nil
            isConversationRunning = false
            let rollback = composition.conversationLifecycle.release(lease: lease, teardown: teardown)
            await rollback?.value
            guard generation == conversationLifecycleGeneration else { return }
            conversationStatusMessage = conversationStatusMessage(for: error)
            return
        }

        guard !Task.isCancelled,
              generation == conversationLifecycleGeneration,
              composition.conversationLifecycle.isCurrent(lease),
              conversationEngine != nil
        else {
            if composition.conversationLifecycle.isCurrent(lease) {
                _ = detachAndBeginConversationStop(resetAvatarState: false)
            }
            return
        }
        isConversationRunning = true
        conversationStatusMessage = nil
        if perceptionTask != nil {
            let currentLooking = lastForwardedLookingAtScreen ?? (isFaceTracked && isLookingAtScreen)
            lastForwardedLookingAtScreen = currentLooking
            engine.setUserLookingAtScreen(currentLooking)
            engine.setUserMouthSpeaking(lastForwardedMouthSpeaking)
            lastForwardedGazeDecision = currentGazeDecision
            engine.setGazeDecision(currentGazeDecision)
        } else {
            lastForwardedLookingAtScreen = nil
            engine.setUserLookingAtScreen(nil)
            arkitMouthMotionTracker.reset()
            lastForwardedMouthSpeaking = nil
            engine.setUserMouthSpeaking(nil)
            gazeGatePolicy.reset()
            currentGazeDecision = .normal
            lastForwardedGazeDecision = .normal
            engine.setGazeDecision(.normal)
        }
        let diagnostics = await engine.currentDiagnostics()
        guard !Task.isCancelled,
              generation == conversationLifecycleGeneration,
              composition.conversationLifecycle.isCurrent(lease)
        else {
            if composition.conversationLifecycle.isCurrent(lease) {
                _ = detachAndBeginConversationStop(resetAvatarState: false)
            }
            return
        }
        conversationDiagnostics = diagnostics
        lastGreetingConnectionState = diagnostics.connectionState
        let songCoordinator = composition.songCoordinator!
        Task { await songCoordinator.attachEngine(engine) }
        syncSongReadiness()
        startConversationStreamTasks(engine: engine)
        evaluateFirstGreetingTrigger()
    }

    @discardableResult
    private func detachAndBeginConversationStop(resetAvatarState: Bool) -> Task<Void, Never>? {
        conversationLifecycleGeneration &+= 1
        isStartingConversation = false
        conversationStreamTask?.cancel()
        conversationDiagnosticsTask?.cancel()
        songEventContinuation?.finish()
        songEventContinuation = nil
        songEventForwardingTask?.cancel()
        songEventForwardingTask = nil
        firstGreetingTask?.cancel()
        firstGreetingTask = nil
        conversationStreamTask = nil
        conversationDiagnosticsTask = nil
        conversationEngine = nil
        turnRecorder = nil
        photoFlowCoordinator.attachConversationAudio(audioIO: nil, presetPlayer: nil)
        isConversationRunning = false
        lastSyncedSongReadiness = nil
        lastSyncedSongContextSyncStatus = nil
        if let songCoordinator = composition?.songCoordinator {
            Task { await songCoordinator.detachEngine() }
        }
        syncSongReadiness()
        conversationStatusMessage = nil
        isEventAssistantSpeaking = false
        isEventUserTurnActive = false
        lastObservedTurnPhase = .idle
        mergedConversationMetricTurnIDs.removeAll()
        if resetAvatarState {
            resetConversationState()
        } else if liveAudioLevel != 0 {
            liveAudioLevel = 0
        }
        return composition?.conversationLifecycle.beginStop(for: conversationOwnerID)
    }

    func stopConversation() async {
        let stopTask = detachAndBeginConversationStop(resetAvatarState: true)
        if let stopTask {
            await stopTask.value
        } else {
            await composition?.finishRecording(nil)
        }
    }

    #if DEBUG
    var memoryProviderSummary: String { composition?.memoryProviderSummary ?? "未配置" }
    var memoryMaintenanceStatus: String { composition?.memoryMaintenanceStatus ?? "未配置记忆模型（仅记录对话）" }
    var memoryPersonaDiagnostic: String { composition?.memoryPersonaDiagnostic ?? "" }
    var memoryContextDiagnostic: String { composition?.memoryContextDiagnostic ?? "" }
    var memoryLastCallDiagnostic: String { composition?.memoryLastCallDiagnostic ?? "" }
    var memoryMoodBudget: Int { composition?.memoryMoodBudget ?? 150 }
    func setMemoryMoodBudget(_ value: Double) { composition?.setMemoryMoodBudget(value) }
    func memoryDebugSnapshot() throws -> (facts: [MemoryFactSnapshot], summaries: [SummarySnapshot]) {
        try composition?.memoryDebugSnapshot() ?? ([], [])
    }
    var savedMemoryRevision: UInt64 { composition?.memoryRevision ?? 0 }
    var hasMemoryWriteFailure: Bool { composition?.hasMemoryWriteFailure ?? false }
    private(set) var fillerThresholdMs: Int = 1200

    func updateFillerThresholdMs(_ milliseconds: Int) {
        let clamped = min(2000, max(200, milliseconds))
        fillerThresholdMs = clamped
        var updated = conversationDiagnostics.fillerPolicy
        updated.threshold = .milliseconds(clamped)
        conversationDiagnostics.fillerPolicy = updated
        guard let engine = conversationEngine else { return }
        Task { await engine.updateFillerPolicy(updated) }
    }

    func savedMemoryPreview() throws -> MemoryPreview? {
        try composition?.savedMemoryPreview()
    }

    func memoryTableCounts() throws -> MemoryTableCounts? {
        try composition?.memoryTableCounts()
    }
    #endif

    var presetCacheStatus: PresetCacheStatus { composition?.presetCacheStatus ?? .missing }
    var preloadedPresetCount: Int { composition?.preloadedPresetCount ?? 0 }
    var totalPresetPhraseCount: Int {
        composition?.presetCacheStore.catalog.phrases.count ?? PresetCatalog.bundled.phrases.count
    }
    private(set) var lastDebugPresetResultMessage: String?

    func playDebugPreset(category: String = "filler") {
        guard let engine = conversationEngine, isConversationRunning else {
            lastDebugPresetResultMessage = "未试播：请先启动对话且保持空闲态"
            return
        }
        lastDebugPresetResultMessage = "正在试播…"
        Task { @MainActor [weak self] in
            let playback = await engine.playDebugPreset(category: category)
            guard let self else { return }
            if let playback {
                self.lastDebugPresetResultMessage = "已试播：\(playback.phrase.id)（\(playback.result.rawValue)）"
            } else {
                self.lastDebugPresetResultMessage = "未试播：请确认对话处于空闲态且预合成短句已就绪"
            }
        }
    }

    private func evaluateFirstGreetingTrigger() {
        guard let composition, let engine = conversationEngine else {
            lastGreetingConnectionState = .lost
            return
        }
        let snapshot = conversationDiagnostics
        if snapshot.connectionState != lastGreetingConnectionState {
            if case .connected = snapshot.connectionState {
                if case .connected = lastGreetingConnectionState {
                } else {
                    firstGreetingFailureCount = 0
                    lastFirstGreetingFailureAt = nil
                }
            }
            lastGreetingConnectionState = snapshot.connectionState
        }
        guard firstGreetingTask == nil else { return }

        let store = composition.greetingStateStore
        let isMuted: Bool
        let isCapturePaused: Bool
        if case .muted = snapshot.gateState {
            isMuted = true
        } else {
            isMuted = false
        }
        if case .paused = snapshot.gateState {
            isCapturePaused = true
        } else {
            isCapturePaused = false
        }
        let input = GreetingAutoTriggerInput(
            hasConsumedFirstGreeting: store.load().hasConsumedFirstGreeting,
            connectionState: snapshot.connectionState,
            isEngineIdle: snapshot.turnPhase == .idle,
            isAvatarScreenVisible: isAvatarScreenVisible,
            isAppActive: isSceneActive,
            isMuted: isMuted,
            isCapturePaused: isCapturePaused,
            isOfflineTransport: snapshot.offlineStatus != .inactive
        )
        let evaluation = GreetingAutoTriggerPolicy.evaluate(input)
        guard evaluation.shouldFire else { return }

        let now = clock.now.timeIntervalSince1970
        if firstGreetingFailureCount >= 3 { return }
        if let lastFailure = lastFirstGreetingFailureAt, now - lastFailure < 10 { return }

        firstGreetingTask = Task { [weak self, engine, store] in
            let result = await engine.performGreeting(trigger: .firstSetup)
            guard let self, !Task.isCancelled else { return }
            switch result {
            case .started:
                // performGreeting 必须先写 store 再返回；这里读取一次以确认持久状态已经落地。
                _ = store.load().hasConsumedFirstGreeting
                self.firstGreetingFailureCount = 0
                self.lastFirstGreetingFailureAt = nil
            case .rejected(.synthesisUnavailable):
                self.firstGreetingFailureCount += 1
                self.lastFirstGreetingFailureAt = self.clock.now.timeIntervalSince1970
            case .rejected(_):
                break
            }
            self.firstGreetingTask = nil
            self.evaluateFirstGreetingTrigger()
        }
    }

    func playGreetingDebugPreview(questionID: String? = nil) {
        guard let engine = conversationEngine else { return }
        greetingDebugPreviewRequestSequence += 1
        let requestSequence = greetingDebugPreviewRequestSequence
        greetingDebugPreviewStatusMessage = "请求中…"
        Task { [weak self] in
            let result: GreetingPlaybackResult
            if let questionID {
                result = await engine.performGreetingDebugPreview(questionID: questionID)
            } else {
                result = await engine.performGreeting(trigger: .debugPreview)
            }
            guard let self, self.greetingDebugPreviewRequestSequence == requestSequence else { return }
            self.greetingDebugPreviewStatusMessage = Self.describeGreetingDebugPreviewResult(result)
        }
    }

    private static func describeGreetingDebugPreviewResult(_ result: GreetingPlaybackResult) -> String {
        switch result {
        case .started(let questionID):
            return "已开始：\(questionID)"
        case .rejected(let reason):
            switch reason {
            case .notConnected:
                return "拒绝：未连接或连接尚未恢复"
            case .engineBusy:
                return "拒绝：引擎忙或已有播放"
            case .mutedOrPaused:
                return "拒绝：静音/视线暂停/收音暂停"
            case .offlineTransport:
                return "拒绝：当前为离线传输"
            case .unsupported:
                return "拒绝：当前驱动不支持"
            case .synthesisUnavailable:
                return "拒绝：TTS 合成不可用"
            }
        }
    }

    func resetFirstGreetingForDebug() {
        composition?.greetingStateStore.reset()
        firstGreetingFailureCount = 0
        lastFirstGreetingFailureAt = nil
        evaluateFirstGreetingTrigger()
    }

    private static func isSongCoordinatorRelevant(_ event: ConversationEvent) -> Bool {
        switch event {
        case .userSpeechStarted,
             .userTranscript,
             .userEmotion,
             .assistantText,
             .assistantSpeechEnded,
             .assistantSpeechInterrupted,
             .gateStateChanged,
             .assistantCommand:
            return true
        case .userSpeechEnded,
             .assistantSpeechStarted,
             .assistantEmotion,
             .assistantAction,
             .assistantAudioLevel,
             .assistantCue,
             .assistantCueEnded,
             .assistantReplyDiscarded,
             .connectionStateChanged:
            return false
        }
    }

    private func startConversationStreamTasks(
        engine: any ConversationEngine & ConversationEngineDiagnostics
    ) {
        conversationStreamTask?.cancel()
        conversationDiagnosticsTask?.cancel()
        songEventContinuation?.finish()
        songEventContinuation = nil
        songEventForwardingTask?.cancel()
        songEventForwardingTask = nil
        lastSyncedSongReadiness = nil
        lastSyncedSongContextSyncStatus = nil

        if let songCoordinator = composition?.songCoordinator {
            let (songStream, songCont) = AsyncStream<ConversationEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
            songEventContinuation = songCont
            songEventForwardingTask = Task {
                for await event in songStream {
                    if Task.isCancelled { break }
                    await songCoordinator.feed(event)
                }
            }
        }

        let events = engine.events
        let diagnostics = engine.diagnostics

        conversationStreamTask = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { break }
                self.photoFlowCoordinator.feedConversationEvent(event)
                if Self.isSongCoordinatorRelevant(event) {
                    self.songEventContinuation?.yield(event)
                }
                self.enqueueConversationItem(.event(event))
            }
        }

        conversationDiagnosticsTask = Task { [weak self] in
            for await snapshot in diagnostics {
                guard let self, !Task.isCancelled else { break }
                self.conversationDiagnostics = snapshot
                if self.lastObservedTurnPhase != .idle && snapshot.turnPhase == .idle {
                    self.isEventAssistantSpeaking = false
                    self.isEventUserTurnActive = false
                }
                if snapshot.turnPhase != self.lastObservedTurnPhase {
                    self.lastObservedTurnPhase = snapshot.turnPhase
                    self.evaluatePresenceTier(at: self.clock.now.timeIntervalSinceReferenceDate)
                }
                self.syncSongReadiness()
                if let songCoordinator = self.composition?.songCoordinator,
                   self.lastSyncedSongContextSyncStatus != snapshot.songContextSyncStatus
                {
                    self.lastSyncedSongContextSyncStatus = snapshot.songContextSyncStatus
                    let status = snapshot.songContextSyncStatus
                    Task { await songCoordinator.updateContextSyncStatus(status) }
                }
                self.mergeCompletedConversationMetrics(from: snapshot)
                self.evaluateFirstGreetingTrigger()
            }
        }
    }

    private func mergeCompletedConversationMetrics(from snapshot: ConversationDiagnosticsSnapshot) {
        for turn in snapshot.recentTurns where turn.metrics.playbackStoppedAt != nil {
            guard !mergedConversationMetricTurnIDs.contains(turn.turnID) else { continue }
            turn.metrics.record(into: &latencyRecorder, includeFeedback: false)
            mergedConversationMetricTurnIDs.insert(turn.turnID)
        }
    }

    private func conversationStatusMessage(for error: Error) -> String {
        if let setupError = error as? ConversationSetupError {
            switch setupError {
            case .missingActiveProfile, .missingCredentials:
                return "未配置语音模型，请前往设置添加"
            case .invalidConfiguration(let message):
                return "语音模型配置无效：\(message)"
            case .personaLoadFailed(let message):
                return "人格配置加载失败：\(message)"
            }
        }
        if let audioError = error as? AudioIOError, audioError == .microphonePermissionDenied {
            return "未获得麦克风权限，请在系统设置中开启后进行语音对话"
        }
        return "语音对话启动失败：\(SecretRedactor.sanitizedErrorMessage(error))"
    }

    func setVoiceGateKind(_ kind: VoiceGateKind) {
        conversationDiagnostics.gateKind = kind
        guard let engine = conversationEngine else { return }
        Task { await engine.updateVoiceGateKind(kind) }
    }

    func setMouthVoiceGateEnabled(_ enabled: Bool) {
        conversationDiagnostics.isMouthVoiceGateEnabled = enabled
        guard let engine = conversationEngine else { return }
        Task { await engine.setMouthVoiceGateEnabled(enabled) }
    }

    func updateVoiceGateParams(_ params: VoiceGateParams) {
        conversationDiagnostics.voiceGateParams = params
        guard let engine = conversationEngine else { return }
        Task { await engine.updateVoiceGateParams(params) }
    }

    func updateBargeInParams(_ params: BargeInParams) {
        conversationDiagnostics.bargeInParams = params
        guard let engine = conversationEngine else { return }
        Task { await engine.updateBargeInParams(params) }
    }

    func setPoutDuration(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let clamped = min(max(seconds, 0.0), 5.0)
        poutDurationSeconds = clamped
        syncPoutSettingsToStateMachine()
    }

    private func syncPoutSettingsToStateMachine() {
        poutSyncTask?.cancel()
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            let duration = poutDurationSeconds
            let preset = effectivePoutPreset()
            poutSyncTask = Task { [weak self] in
                guard self != nil, !Task.isCancelled else { return }
                await ruleBased.updatePoutDuration(duration)
                await ruleBased.updateInternalPreset(preset)
            }
        }
    }

    func setPlaybackGain(_ gain: Float) {
        let clamped = min(max(gain, 0), 1)
        conversationDiagnostics.playbackGain = clamped
        guard let engine = conversationEngine else { return }
        Task { await engine.updatePlaybackGain(clamped) }
    }

    func setOutputLevelHoldDuration(_ seconds: TimeInterval) {
        guard seconds.isFinite else { return }
        let clamped = min(max(seconds, 0.0), 1.0)
        conversationDiagnostics.outputLevelHoldDuration = clamped
        guard let engine = conversationEngine else { return }
        Task { await engine.setOutputLevelHoldDuration(clamped) }
    }

    func reconnectConversation() {
        guard let engine = conversationEngine else { return }
        Task { await engine.reconnectNow() }
    }

    func resetConversationDiagnostics() {
        // 引擎 reset 只清空聚合指标/字节数，不清空 recentTurns；保留已合入 turnID 集合，
        // 否则下一份诊断快照会把历史轮次重复合入 latencyRecorder。
        guard let engine = conversationEngine else {
            conversationDiagnostics = .initial
            return
        }
        Task { await engine.resetDiagnostics() }
    }

    func restartConversation() async {
        await stopConversation()
        await startConversation()
    }

    #if DEBUG
    // MARK: - DEBUG 临时 TTS 网络探针（根因确认并修复后应移除）

    /// 启动独立 TTS 网络诊断连接；不会停止、复用或干扰当前对话引擎。
    func runTTSNetworkProbe() {
        guard !isRunningTTSNetworkProbe else { return }
        guard composition != nil else {
            ttsNetworkProbeStatusMessage = "未配置 TTS 模型，请前往设置添加"
            return
        }

        isRunningTTSNetworkProbe = true
        ttsNetworkProbeStatusMessage = "正在运行 TTS 网络探针…"
        ttsNetworkProbeSummaryText = nil
        ttsNetworkProbeJSONL = nil
        if let oldURL = ttsNetworkProbeExportFileURL {
            try? FileManager.default.removeItem(at: oldURL)
        }
        ttsNetworkProbeExportFileURL = nil
        ttsNetworkProbeTask?.cancel()
        ttsNetworkProbeTask = Task { [weak self] in
            guard let self else { return }
            await self.performTTSNetworkProbe()
        }
    }

    private func performTTSNetworkProbe() async {
        guard let composition else {
            isRunningTTSNetworkProbe = false
            ttsNetworkProbeStatusMessage = "未配置 TTS 模型，请前往设置添加"
            ttsNetworkProbeTask = nil
            return
        }

        do {
            let result = try await composition.runTTSNetworkProbe()
            guard !Task.isCancelled else { return }
            ttsNetworkProbeJSONL = result.jsonl
            ttsNetworkProbeSummaryText = result.summary.compactText
            ttsNetworkProbeExportFileURL = replaceTTSNetworkProbeExportFile(jsonl: result.jsonl)
            if let errorMessage = result.errorMessage {
                ttsNetworkProbeStatusMessage = "探针失败：\(errorMessage)"
            } else {
                ttsNetworkProbeStatusMessage = "探针完成"
            }
        } catch {
            guard !Task.isCancelled else { return }
            ttsNetworkProbeStatusMessage = makeTTSNetworkProbeStatusMessage(for: error)
        }
        isRunningTTSNetworkProbe = false
        ttsNetworkProbeTask = nil
    }

    private func replaceTTSNetworkProbeExportFile(jsonl: String) -> URL? {
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("minimate-tts-network-probe-\(UUID().uuidString).jsonl")
        do {
            try Data(jsonl.utf8).write(to: fileURL, options: .atomic)
            if let oldURL = ttsNetworkProbeExportFileURL, oldURL != fileURL {
                try? FileManager.default.removeItem(at: oldURL)
            }
            return fileURL
        } catch {
            // 文件不可写不是探针失败；面板仍提供纯文本 ShareLink 兜底。
            return nil
        }
    }

    /// 清空探针日志与临时导出文件；运行中禁止清空以避免状态竞争。
    func clearTTSNetworkProbeLogs() {
        guard !isRunningTTSNetworkProbe else { return }
        ttsNetworkProbeStatusMessage = nil
        ttsNetworkProbeSummaryText = nil
        ttsNetworkProbeJSONL = nil
        if let fileURL = ttsNetworkProbeExportFileURL {
            try? FileManager.default.removeItem(at: fileURL)
        }
        ttsNetworkProbeExportFileURL = nil
    }

    private func cancelTTSNetworkProbe() {
        ttsNetworkProbeTask?.cancel()
        ttsNetworkProbeTask = nil
        guard isRunningTTSNetworkProbe else { return }
        isRunningTTSNetworkProbe = false
        ttsNetworkProbeStatusMessage = "TTS 网络探针已取消"
    }

    private func makeTTSNetworkProbeStatusMessage(for error: Error) -> String {
        if let setupError = error as? ConversationSetupError {
            switch setupError {
            case .missingActiveProfile, .missingCredentials:
                return "未配置 TTS 模型或密钥，请前往设置添加"
            case .invalidConfiguration(let message):
                return "TTS 网络探针配置无效：\(message)"
            case .personaLoadFailed(let message):
                return "TTS 网络探针启动失败：\(message)"
            }
        }
        return "TTS 网络探针启动失败：\(SecretRedactor.sanitizedErrorMessage(error))"
    }
    #endif

    // MARK: - US5 对话事件注入、口型模拟与 M_feedback

    func injectConversationEvent(_ event: ConversationEvent) {
        switch event {
        case .userSpeechStarted, .assistantSpeechEnded, .assistantCueEnded:
            stopMouthSimulationWithoutInjecting()
        default:
            break
        }
        enqueueConversationItem(.event(event))
    }

    private func enqueueConversationItem(_ item: ConversationQueueItem) {
        switch item {
        case .event(.userSpeechStarted):
            isEventUserTurnActive = true
            recordPresenceEvent(.userSpeechStarted)
        case .event(.assistantSpeechStarted):
            isEventAssistantSpeaking = true
            evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
        case .event(.assistantSpeechEnded), .event(.assistantSpeechInterrupted(_)):
            isEventAssistantSpeaking = false
            isEventUserTurnActive = false
            evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
        case .event(.assistantReplyDiscarded):
            isEventUserTurnActive = false
            if !isEventAssistantSpeaking {
                evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
            }
        case .reset:
            isEventAssistantSpeaking = false
            isEventUserTurnActive = false
            evaluatePresenceTier(at: clock.now.timeIntervalSinceReferenceDate)
        default:
            break
        }

        switch item {
        case .event(.userSpeechStarted), .event(.assistantSpeechEnded), .event(.assistantCueEnded):
            pendingConversationItems.removeAll { existing in
                if case .event(.assistantAudioLevel) = existing { return true }
                return false
            }
            pendingConversationItems.append(item)
        case .event(.assistantAudioLevel):
            if let last = pendingConversationItems.last, case .event(.assistantAudioLevel) = last {
                pendingConversationItems[pendingConversationItems.count - 1] = item
            } else {
                pendingConversationItems.append(item)
            }
        default:
            pendingConversationItems.append(item)
        }
        guard conversationEventTask == nil else { return }
        let generation = conversationQueueGeneration
        conversationEventTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled,
                  self.conversationQueueGeneration == generation,
                  !self.pendingConversationItems.isEmpty
            {
                let nextItem = self.pendingConversationItems.removeFirst()
                switch nextItem {
                case .event(let event):
                    await self.processConversationEvent(event, generation: generation)
                case .reset:
                    await self.processConversationReset(generation: generation)
                }
            }
            if self.conversationQueueGeneration == generation {
                self.conversationEventTask = nil
            }
        }
    }

    private func processConversationEvent(_ event: ConversationEvent, generation: UInt64) async {
        switch event {
        case .userSpeechEnded:
            let injectedAt = clock.now.timeIntervalSinceReferenceDate
            feedbackLatencyTracker.observeUserSpeechEnded(
                previousState: currentStateKind,
                at: injectedAt
            )
        case .userSpeechStarted:
            feedbackLatencyTracker.reset()
            if liveAudioLevel != 0 { liveAudioLevel = 0 }
        case .assistantSpeechEnded, .assistantCueEnded:
            if liveAudioLevel != 0 { liveAudioLevel = 0 }
        case .assistantReplyDiscarded:
            if !isEventAssistantSpeaking, liveAudioLevel != 0 { liveAudioLevel = 0 }
        case .assistantAudioLevel(let level):
            if showConversationOverlay {
                let clamped: Float = level.isFinite ? min(max(level, 0), 1) : 0
                if liveAudioLevel != clamped {
                    liveAudioLevel = clamped
                }
            }
        default:
            break
        }

        await stateMachine.handle(event)
        guard !Task.isCancelled, conversationQueueGeneration == generation else { return }

        let evalTime = clock.now.timeIntervalSinceReferenceDate
        let pose = await stateMachine.pose(at: evalTime)
        let state = await stateMachine.state
        guard !Task.isCancelled, conversationQueueGeneration == generation else { return }

        applyEvaluatedPose(pose, state: state, at: evalTime)

        if isDebugPanelPresented,
           let sample = feedbackLatencyTracker.observeAppliedState(
               state.kind,
               at: clock.now.timeIntervalSinceReferenceDate
           )
        {
            latencyRecorder.record(sample, metric: "M_feedback")
            if let engine = conversationEngine {
                let shownAt = clock.now.timeIntervalSince1970
                Task { await engine.recordThinkingShown(at: shownAt) }
            }
        }
    }

    private func processConversationReset(generation: UInt64) async {
        let now = clock.now.timeIntervalSinceReferenceDate
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            await ruleBased.resetToIdle(at: now)
        }
        guard !Task.isCancelled, conversationQueueGeneration == generation else { return }
        let pose = await stateMachine.pose(at: now)
        let state = await stateMachine.state
        guard !Task.isCancelled, conversationQueueGeneration == generation else { return }
        applyEvaluatedPose(pose, state: state, at: now)
        pendingStateMachineAction = nil
    }

    func injectSpeakingStart(emotion: EmotionTag) {
        injectConversationEvent(.assistantSpeechStarted)
        injectConversationEvent(.assistantEmotion(emotion))
    }

    func setDebugAudioLevel(_ level: Float) {
        stopMouthSimulationWithoutInjecting()
        let clamped = level.isFinite ? min(max(level, 0), 1) : 0
        debugAudioLevel = clamped
        injectConversationEvent(.assistantAudioLevel(clamped))
    }

    func setSimulatingSpeechMouth(_ enabled: Bool) {
        if enabled {
            guard !isSimulatingSpeechMouth else { return }
            isSimulatingSpeechMouth = true
            let startedAt = clock.now.timeIntervalSinceReferenceDate
            mouthSimulationTask?.cancel()
            mouthSimulationTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, self.isSimulatingSpeechMouth else { break }
                    let t = self.clock.now.timeIntervalSinceReferenceDate - startedAt
                    // 复合正弦波形输出 0.05...0.85，模拟自然说话音节起伏
                    let wave = 0.5
                        + 0.30 * sin(t * 2.0 * .pi * 3.2)
                        + 0.18 * sin(t * 2.0 * .pi * 7.1 + 0.8)
                        + 0.12 * cos(t * 2.0 * .pi * 1.4)
                    let level = Float(min(max(wave, 0.05), 0.85))
                    self.debugAudioLevel = level
                    self.injectConversationEvent(.assistantAudioLevel(level))
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
        } else {
            stopMouthSimulationWithoutInjecting()
            injectConversationEvent(.assistantAudioLevel(0))
        }
    }

    func resetConversationState() {
        stopMouthSimulationWithoutInjecting()
        if liveAudioLevel != 0 { liveAudioLevel = 0 }
        conversationQueueGeneration &+= 1
        conversationEventTask?.cancel()
        conversationEventTask = nil
        pendingConversationItems.removeAll()
        isEventAssistantSpeaking = false
        isEventUserTurnActive = false
        lastObservedTurnPhase = .idle
        feedbackLatencyTracker.reset()
        enqueueConversationItem(.reset)
    }

    private func stopMouthSimulationWithoutInjecting() {
        mouthSimulationTask?.cancel()
        mouthSimulationTask = nil
        isSimulatingSpeechMouth = false
        debugAudioLevel = 0
    }

    // MARK: - SC-004 镜像检测（30 s）与表情预设调参

    func startMirrorCheck() {
        mirrorCheckPairs.removeAll(keepingCapacity: true)
        mirrorCheckStartedAt = nil
        mirrorCheckElapsed = 0
        mirrorCheckSampleCount = 0
        lastMirrorReport = nil
        isRunningMirrorCheck = true
    }

    func stopMirrorCheck() {
        guard isRunningMirrorCheck else { return }
        isRunningMirrorCheck = false
        if mirrorCheckPairs.count >= 2 {
            lastMirrorReport = MirrorCorrelationEvaluator.evaluate(
                pairs: mirrorCheckPairs,
                duration: mirrorCheckElapsed
            )
        } else {
            lastMirrorReport = nil
        }
        mirrorCheckPairs.removeAll()
        mirrorCheckStartedAt = nil
    }

    func clearMirrorCheck() {
        isRunningMirrorCheck = false
        mirrorCheckPairs.removeAll()
        mirrorCheckStartedAt = nil
        mirrorCheckElapsed = 0
        mirrorCheckSampleCount = 0
        lastMirrorReport = nil
    }

    func applyPresetToDebugWeights(_ emotion: EmotionTag) {
        isPreviewingPout = false
        isPreviewingMutePosture = false
        selectedPresetEmotion = emotion
        debugWeights.removeAll()
        guard let preset = effectivePreset(for: emotion) else { return }
        for (name, value) in preset.weights {
            debugWeights[name] = value
        }
    }

    func applyPoutPresetToDebugWeights() {
        selectedPresetEmotion = nil
        isPreviewingPout = true
        isPreviewingMutePosture = false
        debugWeights.removeAll()
        for (name, value) in effectivePoutPreset().weights {
            debugWeights[name] = value
        }
    }

    func setConversationMuted(_ muted: Bool) {
        conversationEngine?.setMuted(muted)
        if muted {
            photoFlowCoordinator.sendControl(.muted)
            if let songCoordinator = composition?.songCoordinator {
                Task { await songCoordinator.cancel(reason: .muted) }
            }
        }
    }

    // MARK: - 011 唱歌编排接入与调试动作

    private func startSongDiagnosticsObserver(coordinator: SongCoordinator) {
        songDiagnosticsTask?.cancel()
        songDiagnosticsTask = Task { [weak self] in
            let stream = await coordinator.makeDiagnosticsStream()
            for await snapshot in stream {
                guard let self, !Task.isCancelled else { break }
                let wasActive = self.songDiagnostics.phase != .idle
                self.songDiagnostics = snapshot
                self.syncSingingActiveToStateMachine()
                let isActiveNow = snapshot.phase != .idle
                if wasActive != isActiveNow {
                    self.evaluatePresenceTier(at: self.clock.now.timeIntervalSinceReferenceDate)
                }
            }
        }
    }

    private func syncSingingActiveToStateMachine() {
        let isSinging = effectiveSongOverlayPhase == .performing
        guard lastSyncedSingingActive != isSinging else { return }
        lastSyncedSingingActive = isSinging
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            Task { await ruleBased.setSingingActive(isSinging) }
        }
    }

    private func syncSongReadiness() {
        guard let coordinator = composition?.songCoordinator else { return }
        let isMuted: Bool
        let isGazePaused: Bool
        switch conversationDiagnostics.gateState {
        case .muted:
            isMuted = true
            isGazePaused = false
        case .paused:
            isMuted = false
            isGazePaused = true
        case .closed, .open:
            isMuted = false
            isGazePaused = false
        }
        let isConnected: Bool
        if case .connected = conversationDiagnostics.connectionState {
            isConnected = true
        } else {
            isConnected = false
        }
        let readiness = SongEngineReadiness(
            isEngineAttached: conversationEngine != nil && isConversationRunning,
            isAvatarScreenVisible: isAvatarScreenVisible,
            isAppActive: isSceneActive,
            isTurnIdle: conversationDiagnostics.turnPhase == .idle,
            isMuted: isMuted,
            isGazePaused: isGazePaused,
            isConnected: isConnected,
            isOffline: conversationDiagnostics.offlineStatus != .inactive,
            isPhotoFlowActive: photoFlowCoordinator.isPhotoFlowActive
        )
        guard readiness != lastSyncedSongReadiness else { return }
        lastSyncedSongReadiness = readiness
        Task { await coordinator.updateEngineReadiness(readiness) }
    }

    func cancelSongPreparation() {
        guard let coordinator = composition?.songCoordinator else { return }
        Task { await coordinator.cancel(reason: .userCancelled) }
    }

    #if DEBUG
    var debugSongInjectedEmotion: UserEmotion? {
        composition?.debugSongInjectedEmotion
    }

    var debugSongFixtureMemoriesEnabled: Bool {
        composition?.debugSongFixtureMemoriesEnabled ?? false
    }

    func setDebugSongInjectedEmotion(_ emotion: UserEmotion?) {
        composition?.setDebugSongInjectedEmotion(emotion)
    }

    func setDebugSongFixtureMemoriesEnabled(_ enabled: Bool) {
        composition?.setDebugSongFixtureMemoriesEnabled(enabled)
    }

    func setDebugSimulateSongComposeFailure(_ enabled: Bool) {
        debugSimulateSongComposeFailure = enabled
        guard let coordinator = composition?.songCoordinator else { return }
        Task { await coordinator.setSimulateCompositionFailure(enabled) }
    }

    func triggerDebugSongPreview() {
        guard let coordinator = composition?.songCoordinator else {
            debugSongPreviewStatusMessage = "协调器未就绪"
            return
        }
        debugSongPreviewStatusMessage = "已触发唱歌预览…"
        Task { await coordinator.triggerDebugPreview(origin: .debugPreview) }
    }

    func triggerDebugSongComposeOnly() {
        guard let coordinator = composition?.songCoordinator else {
            debugSongPreviewStatusMessage = "协调器未就绪"
            return
        }
        debugSongPreviewStatusMessage = "正在无主题创作预览…"
        debugSongLastPreviewDraft = nil
        Task { @MainActor [weak self] in
            let result = await coordinator.previewComposeOnly(transcript: nil)
            guard let self else { return }
            switch result {
            case .success(let draft):
                self.debugSongLastPreviewDraft = draft
                self.debugSongPreviewStatusMessage = "创作成功：《\(draft.title)》· \(draft.themeSource.rawValue) · \(draft.themeKey)"
            case .failure(let error):
                self.debugSongLastPreviewDraft = nil
                self.debugSongPreviewStatusMessage = "写词失败：\(error)"
            }
        }
    }
    #endif

    func setPreviewingMutePosture(_ enabled: Bool) {
        if enabled {
            applyPoutPresetToDebugWeights()
            isPreviewingMutePosture = true
        } else {
            resetWeights()
            isPreviewingMutePosture = false
        }
    }

    func triggerDebugPout() {
        injectConversationEvent(.assistantSpeechInterrupted(.stopPhrase))
    }

    func setPoutPresetTuning(
        mouthPucker: Float,
        cheekPuff: Float,
        browDown: Float,
        browInnerUp: Float
    ) {
        poutMouthPucker = min(max(mouthPucker, 0), 1)
        poutCheekPuff = min(max(cheekPuff, 0), 1)
        poutBrowDown = min(max(browDown, 0), 1)
        poutBrowInnerUp = min(max(browInnerUp, 0), 1)
        if isPreviewingPout {
            applyPoutPresetToDebugWeights()
        }
        syncPoutSettingsToStateMachine()
    }

    private func effectivePoutPreset() -> InternalExpressionPreset {
        var weights = InternalExpressionPreset.defaultPout.weights
        weights["mouthPucker"] = poutMouthPucker
        weights["cheekPuff"] = poutCheekPuff
        weights["browDownLeft"] = poutBrowDown
        weights["browDownRight"] = poutBrowDown
        weights["browInnerUp"] = poutBrowInnerUp
        return InternalExpressionPreset(
            kind: .pout,
            weights: weights,
            blendIn: InternalExpressionPreset.defaultPout.blendIn,
            blendOut: InternalExpressionPreset.defaultPout.blendOut
        )
    }

    func setConcernedEyeTuning(squint: Float, blink: Float) {
        concernedEyeSquint = min(max(squint, 0), 1)
        concernedEyeBlink = min(max(blink, 0), 0.6)
        syncTunedPreset(for: .concerned)
    }

    func setSurprisedEyeTuning(eyeWide: Float, browOuterUp: Float) {
        surprisedEyeWide = min(max(eyeWide, 0), 1)
        surprisedBrowOuterUp = min(max(browOuterUp, 0), 1)
        syncTunedPreset(for: .surprised)
    }

    func resetEyeTuning() {
        concernedEyeSquint = ExpressionPreset.bundledDefaults[.concerned]?.weights["eyeSquintLeft"] ?? 0.25
        concernedEyeBlink = ExpressionPreset.bundledDefaults[.concerned]?.weights["eyeBlinkLeft"] ?? 0.0
        surprisedEyeWide = ExpressionPreset.bundledDefaults[.surprised]?.weights["eyeWideLeft"] ?? 0.80
        surprisedBrowOuterUp = ExpressionPreset.bundledDefaults[.surprised]?.weights["browOuterUpLeft"] ?? 0.70
        poutMouthPucker = InternalExpressionPreset.defaultPout.weights["mouthPucker"] ?? 0.85
        poutCheekPuff = InternalExpressionPreset.defaultPout.weights["cheekPuff"] ?? 0.35
        poutBrowDown = InternalExpressionPreset.defaultPout.weights["browDownLeft"] ?? 0.30
        poutBrowInnerUp = InternalExpressionPreset.defaultPout.weights["browInnerUp"] ?? 0.35
        syncTunedPreset(for: .concerned)
        syncTunedPreset(for: .surprised)
        if isPreviewingPout {
            applyPoutPresetToDebugWeights()
        }
        syncPoutSettingsToStateMachine()
    }

    private func effectivePreset(for emotion: EmotionTag) -> ExpressionPreset? {
        guard let base = ExpressionPreset.bundledDefaults[emotion] else { return nil }
        var weights = base.weights
        switch emotion {
        case .concerned:
            weights["eyeSquintLeft"] = concernedEyeSquint
            weights["eyeSquintRight"] = concernedEyeSquint
            if concernedEyeBlink > 0.001 {
                weights["eyeBlinkLeft"] = concernedEyeBlink
                weights["eyeBlinkRight"] = concernedEyeBlink
            } else {
                weights.removeValue(forKey: "eyeBlinkLeft")
                weights.removeValue(forKey: "eyeBlinkRight")
            }
        case .surprised:
            weights["eyeWideLeft"] = surprisedEyeWide
            weights["eyeWideRight"] = surprisedEyeWide
            weights["browOuterUpLeft"] = surprisedBrowOuterUp
            weights["browOuterUpRight"] = surprisedBrowOuterUp
        default:
            break
        }
        return ExpressionPreset(
            emotion: base.emotion,
            weights: weights,
            blendIn: base.blendIn,
            blendOut: base.blendOut
        )
    }

    private func syncTunedPreset(for emotion: EmotionTag) {
        guard let preset = effectivePreset(for: emotion) else { return }
        if selectedPresetEmotion == emotion {
            debugWeights.removeAll()
            for (name, value) in preset.weights {
                debugWeights[name] = value
            }
        }
        if let ruleBased = stateMachine as? RuleBasedEmotionStateMachine {
            Task {
                await ruleBased.updatePreset(preset)
            }
        }
    }

    func exportDebugWeightsAsPresetJSON(emotion: EmotionTag) -> String? {
        var activeWeights: [String: Float] = [:]
        for (name, value) in debugWeights where value > 0.001 {
            activeWeights[name] = value
        }
        let defaultPreset = ExpressionPreset.bundledDefaults[emotion]
        let preset = ExpressionPreset(
            emotion: emotion,
            weights: activeWeights,
            blendIn: defaultPreset?.blendIn ?? .milliseconds(200),
            blendOut: defaultPreset?.blendOut ?? .milliseconds(300)
        )
        guard let data = try? ExpressionPreset.encodeSingleJSON(preset) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func observePostPerception(
        features: PerceptionFeatures,
        state: AvatarState,
        pose: AvatarPose
    ) {
        #if DEBUG
        let freezeIdle = debugFreezeIdle
        #else
        let freezeIdle = false
        #endif

        if !freezeIdle, !isDebugPanelPresented {
            reflexLatencyTracker.observePerception(
                activeExpression: features.isFaceTracked ? features.signals.activeExpression : nil,
                state: state,
                at: features.timestamp
            )
        } else {
            reflexLatencyTracker.reset()
        }

        if isRunningMirrorCheck, features.isFaceTracked {
            if mirrorCheckStartedAt == nil {
                mirrorCheckStartedAt = features.timestamp
            }
            mirrorCheckPairs.append((user: features.rawBlendShapes, avatar: pose.expressionWeights))
            mirrorCheckSampleCount = mirrorCheckPairs.count
            if let started = mirrorCheckStartedAt {
                mirrorCheckElapsed = max(0, features.timestamp - started)
                if mirrorCheckElapsed >= mirrorCheckTargetDuration {
                    stopMirrorCheck()
                }
            }
        }
    }

    #if DEBUG
    private func startDebugActionLoopIfNeeded() {
        guard let tag = debugActionTag, debugActionTask == nil else { return }
        debugActionTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.play(tag)
                try? await Task.sleep(for: .seconds(2.2))
            }
        }
    }
    #endif

    func play(_ action: ActionTag) {
        // 正常点播是一次性动作；结束调试预览循环，避免两者互相打断。
        previewAction = nil
        loopsPreviewAction = false
        renderer.actionLooping = false
        pendingStopAction = false
        pendingAction = action
    }

    /// 调试面板点播：可选循环，返回形象页后继续播放，方便逐个动作观察。
    func preview(_ action: ActionTag, loop: Bool) {
        previewAction = action
        loopsPreviewAction = loop
        renderer.actionLooping = loop
        pendingStopAction = false
        pendingAction = action
    }

    func setPreviewSpeed(_ speed: Float) {
        previewSpeed = speed
        renderer.playbackSpeed = speed
        renderer.setPlaybackSpeed(speed)
    }

    func stopPreview() {
        loopsPreviewAction = false
        previewAction = nil
        renderer.actionLooping = false
        pendingAction = nil
        pendingStopAction = true
    }

    func resetWeights() {
        isPreviewingPout = false
        isPreviewingMutePosture = false
        selectedPresetEmotion = nil
        debugWeights.removeAll()
    }

    /// 订阅 RealityKit 的逐帧更新，持有订阅直到视图销毁。
    func subscribeToUpdates(in content: inout RealityViewCameraContent) {
        subscription = content.subscribe(to: SceneEvents.Update.self) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
    }

    /// 常设渲染帧率：最近 1 秒 SceneEvents.Update tick 数；没有新帧时随 pruning 自然衰减到 0。
    func measuredRenderFPS() -> Double {
        let now = clock.now.timeIntervalSinceReferenceDate
        renderTickTimes.removeAll { now - $0 > 1.0 }
        return Double(renderTickTimes.count)
    }

    private func tick() {
        // 加载完成前 `renderer` 还没有形态键映射，提前驱动会误报全部 blendShape 缺失。
        guard capabilities != nil else { return }

        let now = clock.now.timeIntervalSinceReferenceDate
        renderTickTimes.append(now)
        renderTickTimes.removeAll { now - $0 > 1.0 }
        #if DEBUG
        let freezeIdle = debugFreezeIdle
        #else
        let freezeIdle = false
        #endif

        // 感知运行期间由 perceptionTask 实时求值并刷新 lastPoseEvaluatedAt；
        // tick() 仅在无感知或超过 1.5 帧（0.025 s）未求值时发起单飞行兜底求值（D7）。
        let needsFallbackPoseEval: Bool = {
            if perceptionTask == nil { return true }
            guard let last = lastPoseEvaluatedAt, now >= last else { return true }
            return (now - last) > Self.poseFallbackInterval
        }()
        if !freezeIdle, poseTask == nil, needsFallbackPoseEval {
            poseTask = Task { [weak self] in
                guard let self else { return }
                let pose = await self.stateMachine.pose(at: now)
                let state = await self.stateMachine.state
                guard !Task.isCancelled else {
                    self.poseTask = nil
                    return
                }
                self.applyEvaluatedPose(pose, state: state, at: now)
                self.poseTask = nil
            }
        }

        var weights: [String: Float] = freezeIdle ? [:] : latestPose.expressionWeights
        // 调试滑杆非零项覆盖状态机权重，保留 T019 52 滑杆逐项测试与 -blendName 能力
        for (name, value) in debugWeights where value > 0 {
            weights[name] = value
        }

        // shyCover：手遮嘴时眼睛微微闭上（眯眼 + 轻闭），动作结束后平滑恢复。
        let shyTarget: Float = (playingAction == .shyCover) ? 1 : 0
        shyEyeBlend += (shyTarget - shyEyeBlend) * 0.18
        if shyEyeBlend > 0.01 {
            let blink = 0.32 * shyEyeBlend
            let squint = 0.22 * shyEyeBlend
            weights["eyeBlinkLeft"] = max(weights["eyeBlinkLeft"] ?? 0, blink)
            weights["eyeBlinkRight"] = max(weights["eyeBlinkRight"] ?? 0, blink)
            weights["eyeSquintLeft"] = max(weights["eyeSquintLeft"] ?? 0, squint)
            weights["eyeSquintRight"] = max(weights["eyeSquintRight"] ?? 0, squint)
        }

        // 调试动作指令优先于状态机自动动作
        let action: ActionCommand?
        if pendingStopAction {
            action = .stop
            pendingStopAction = false
            pendingStateMachineAction = nil
        } else if let debugCmd = pendingAction {
            action = .play(debugCmd)
            pendingAction = nil
            pendingStateMachineAction = nil
        } else if previewAction != nil {
            action = nil
            pendingStateMachineAction = nil
        } else if !freezeIdle {
            action = pendingStateMachineAction
            pendingStateMachineAction = nil
        } else {
            action = nil
        }

        let headRotation = freezeIdle ? .zero : latestPose.headRotation
        let bodyRotation = freezeIdle ? .zero : latestPose.bodyRotation
        let eyeTarget = freezeIdle ? .zero : latestPose.eyeTarget
        let earDroop: Float = freezeIdle ? 0 : max(latestPose.earDroop, isPreviewingMutePosture ? 1.0 : 0.0)
        let pose = AvatarPose(
            expressionWeights: weights,
            headRotation: headRotation,
            eyeTarget: eyeTarget,
            action: action,
            earDroop: earDroop,
            bodyRotation: bodyRotation
        )
        renderer.apply(pose)
        let currentPlayingAction = renderer.playingAction
        if playingAction != currentPlayingAction {
            playingAction = currentPlayingAction
        }

        if isRunningStabilityTest, !isDebugPanelPresented {
            syncARKitStabilityState(at: now)
            if let sample = stabilityRecorder.recordFrame(
                at: now,
                thermalLevel: StabilityThermalLevel(thermalState),
                effectiveGestureRateHz: effectiveGestureRateHz,
                isFaceTracked: isFaceTracked,
                memoryMBProvider: { ProcessMemory.physicalFootprintMB() }
            ) {
                currentFps = sample.fps
                currentMemoryMB = sample.memoryMB
                stabilityElapsed = sample.elapsed
                stabilitySampleCount = stabilityRecorder.samples.count
                if stabilityRecorder.elapsed + 1e-9 >= stabilityTargetDuration {
                    stopStabilityTest()
                }
            }
        }

        if !freezeIdle, canMeasureTrackLatency {
            if let sample = trackLatencyTracker.observeAppliedHeadRotation(headRotation, at: now) {
                latencyRecorder.record(sample, metric: "M_track")
            }
        } else {
            trackLatencyTracker.reset()
        }

        if !freezeIdle, !isDebugPanelPresented {
            if let reflexSample = reflexLatencyTracker.observeAppliedState(currentStateKind, at: now) {
                latencyRecorder.record(reflexSample, metric: "M_reflex")
            }
            if let feedbackSample = feedbackLatencyTracker.observeAppliedState(currentStateKind, at: now) {
                latencyRecorder.record(feedbackSample, metric: "M_feedback")
                if let engine = conversationEngine {
                    let shownAt = clock.now.timeIntervalSince1970
                    Task { await engine.recordThinkingShown(at: shownAt) }
                }
            }
        } else {
            reflexLatencyTracker.reset()
        }

        if !freezeIdle,
           isAvatarScreenVisible,
           isSceneActive,
           lastPresenceEvaluatedAt == nil || now - (lastPresenceEvaluatedAt ?? 0) >= 1.0
        {
            evaluatePresenceTier(isFaceTracked: perceptionTask != nil ? isFaceTracked : false, at: now)
        }
    }

    /// 按模型包围盒放一台正面相机，留 20% 边距；公式唯一事实源在 `AvatarFraming`。
    private func frameCamera() {
        let bounds = root.visualBounds(recursive: true, relativeTo: nil)
        guard let framing = AvatarFraming.frame(boundsMin: bounds.min, boundsMax: bounds.max) else { return }
        avatarFraming = framing
        framing.apply(to: camera)
    }
}

/// Poll only this small status label. The RealityView and scene
/// do not observe the diagnostic clock or any transcript content.
private struct TreasureFinalProgress: View {
    let bridge: TreasureFinalBridge

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack(alignment: .leading, spacing: 3) {
                Text("自动收藏").font(.caption.bold())
                Text(bridge.status)
                    .font(.caption2.monospacedDigit())
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(8)
            .background(.thinMaterial, in: .rect(cornerRadius: 10))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AvatarScreen: View {
    @Environment(AppComposition.self) private var composition: AppComposition?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var scene = AvatarScene()
    @State private var isShowingDebugPanel = false
    #if DEBUG
    @State private var selectedMemoryBatch: UUID?
    #endif
    @State private var dismissedStaleRevision: UInt64?
    @GestureState private var isScreenTouchActive = false
    @State private var isShowingAwayBackground = false

    var body: some View {
        RealityView { (content: inout RealityViewCameraContent) in
            content.camera = .virtual
            AvatarScene.applyLightweightRenderingEffects(to: &content)
            content.add(scene.root)
            scene.subscribeToUpdates(in: &content)
            await scene.load()
            // 虚拟相机在实体加入场景的那一刻锁定变换；必须在 frameCamera 之后再加相机。
            content.add(scene.camera)
        }
        // 浅色背景贴近 review 图的观感；深色模式保持深底，避免导航栏/状态栏对比度问题。
        .background(backgroundColor)
        .ignoresSafeArea()
        .simultaneousGesture(
            DragGesture(minimumDistance: 0)
                .updating($isScreenTouchActive) { _, state, _ in
                    state = true
                }
        )
        .onChange(of: isScreenTouchActive) { wasActive, isActive in
            if !wasActive && isActive {
                scene.recordTouchPresence()
            }
        }
        .onChange(of: scene.usesAwayBackground) { _, isAway in
            let duration = isAway
                ? BrightnessTransitionParams.defaultDimDuration
                : BrightnessTransitionParams.defaultRestoreDuration
            withAnimation(.linear(duration: duration)) {
                isShowingAwayBackground = isAway
            }
        }
        .task {
            if let composition {
                scene.configure(from: composition)
            }
            await scene.startPerception()
            await scene.startConversation()
        }
        .onAppear {
            scene.handleScreenAppear()
            isShowingAwayBackground = scene.usesAwayBackground
        }
        .onDisappear {
            scene.handleScreenDisappear()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .background {
                Task {
                    await scene.handleBackground()
                }
            } else if newPhase == .active {
                Task {
                    await scene.handleForeground()
                }
            }
        }
        .overlay {
            PhotoFlowOverlaysView(coordinator: scene.photoFlowCoordinator)
        }
        .overlay {
            SongOverlaysView(
                phase: scene.effectiveSongOverlayPhase,
                songEmotion: scene.songDiagnostics.activeSongEmotion,
                songTitle: scene.effectiveSongOverlayTitle,
                songLyrics: scene.effectiveSongOverlayLyrics,
                songDuration: scene.effectiveSongOverlayDuration,
                songStartedAt: scene.effectiveSongOverlayStartedAt,
                thermalState: scene.thermalState,
                isLowPowerMode: scene.isLowPowerModeEnabled,
                onCancelPreparation: {
                    scene.cancelSongPreparation()
                }
            )
        }
        .overlay(alignment: .top) {
            VStack(spacing: 6) {
                if let composition, composition.finalCollectionEnabled, let bridge = composition.finalBridge {
                    #if DEBUG
                    Button {
                        guard let id = composition.memoryRequestPreview.latestID else { return }
                        scene.setDebugPanelPresented(true)
                        selectedMemoryBatch = id
                    } label: {
                        TreasureFinalProgress(bridge: bridge)
                    }
                    .buttonStyle(.plain)
                    #else
                    TreasureFinalProgress(bridge: bridge)
                    #endif
                }
                if let composition,
                   case .stale = composition.presetCacheStatus,
                   dismissedStaleRevision != composition.presetCacheRevision
                {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("预合成短句已过期")
                            .font(.footnote.weight(.medium))
                        NavigationLink("去更新") {
                            PresetPhrasesView()
                        }
                        .font(.footnote.weight(.semibold))
                        Button {
                            dismissedStaleRevision = composition.presetCacheRevision
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.thinMaterial, in: Capsule())
                }
                if let message = scene.perceptionErrorMessage {
                    Text(message)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: .rect(cornerRadius: 10))
                }
                if scene.isRunningMirrorCheck {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform.path.ecg")
                            .foregroundStyle(.orange)
                        Text(String(
                            format: "镜像检测 %.0fs / %.0fs（%d 帧）",
                            min(scene.mirrorCheckElapsed, scene.mirrorCheckTargetDuration),
                            scene.mirrorCheckTargetDuration,
                            scene.mirrorCheckSampleCount
                        ))
                        .monospacedDigit()
                        Button("结束") {
                            scene.stopMirrorCheck()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                }
                if scene.isRunningStabilityTest {
                    HStack(spacing: 8) {
                        Image(systemName: "gauge.with.dots.needle.67percent")
                            .foregroundStyle(.blue)
                        Text(stabilityCapsuleText)
                            .monospacedDigit()
                        Button("结束") {
                            scene.stopStabilityTest()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                    .font(.footnote)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.thinMaterial, in: Capsule())
                }
            }
            .padding(.horizontal)
            .padding(.top, 8)
        }
        .overlay {
            if let loadError = scene.loadError {
                Text(loadError)
                    .font(.footnote)
                    .padding(12)
                    .background(.thinMaterial, in: .rect(cornerRadius: 8))
            }
        }
        .overlay(alignment: .bottomTrailing) {
            #if DEBUG
            Button {
                scene.setDebugPanelPresented(true)
                isShowingDebugPanel = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
                    .padding(12)
                    .background(.thinMaterial, in: Circle())
            }
            .padding()
            #endif
        }
        #if DEBUG
        .navigationDestination(item: $selectedMemoryBatch) { id in
            if let composition {
                MemoryBatchPreview(preview: composition.memoryRequestPreview, id: id)
            }
        }
        .onChange(of: selectedMemoryBatch) { _, id in
            scene.setDebugPanelPresented(id != nil || isShowingDebugPanel)
        }
        #endif
        .navigationDestination(isPresented: $isShowingDebugPanel) {
            AvatarDebugPanel(scene: scene)
        }
        .onChange(of: isShowingDebugPanel) { _, presented in
            scene.setDebugPanelPresented(presented)
        }
        .overlay(alignment: .bottomLeading) {
            if let action = scene.previewAction, scene.loopsPreviewAction {
                HStack(spacing: 8) {
                    Image(systemName: "repeat")
                    Text("循环：\(action.rawValue)")
                    Button("停止") {
                        scene.stopPreview()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .font(.footnote)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.thinMaterial, in: Capsule())
                .padding()
            }
        }
        .overlay(alignment: .bottom) {
            if scene.showConversationStatusCapsule &&
                (scene.isConversationRunning || scene.conversationStatusMessage != nil)
            {
                conversationStatusCapsule
                    .padding(.bottom, 18)
            }
        }
        .overlay(alignment: .bottom) {
            if scene.showConversationOverlay {
                ConversationDebugOverlay(scene: scene)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 72)
            }
        }
        .navigationTitle("小瓜")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView(debugScene: scene)
                } label: {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("设置")
            }
        }
    }

    private var conversationStatusCapsule: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(conversationCapsuleColor)
                .frame(width: 7, height: 7)
            Text(conversationCapsuleText)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.thinMaterial, in: Capsule())
        .accessibilityLabel("语音对话状态：\(conversationCapsuleText)")
    }

    private var conversationCapsuleText: String {
        if !scene.isConversationRunning {
            if scene.conversationStatusMessage?.contains("未配置") == true {
                return "未配置语音"
            }
            if scene.conversationStatusMessage?.contains("麦克风") == true {
                return "麦克风未授权"
            }
            return "语音未启动"
        }
        switch scene.conversationDiagnostics.gateState {
        case .muted:
            return "已静音"
        case .paused:
            return "已暂停"
        case .closed, .open:
            break
        }
        switch scene.conversationDiagnostics.offlineStatus {
        case .voice:
            return scene.conversationDiagnostics.gateState.isUploading ? "离线收音" : "离线待机"
        case .perceptionOnly:
            return "离线 · 仅感知"
        case .inactive:
            break
        }
        switch scene.conversationDiagnostics.connectionState {
        case .connecting:
            return "连接中"
        case .connected:
            return scene.conversationDiagnostics.gateState.isUploading ? "正在收音" : "待机监听"
        case .reconnecting(let attempt):
            return "重连中(\(attempt)/3)"
        case .lost:
            return "网络不太好"
        }
    }

    private var conversationCapsuleColor: Color {
        if !scene.isConversationRunning { return .gray }
        switch scene.conversationDiagnostics.gateState {
        case .muted:
            return .purple
        case .paused:
            return .gray
        case .closed, .open:
            break
        }
        if scene.conversationDiagnostics.offlineStatus != .inactive { return .orange }
        switch scene.conversationDiagnostics.connectionState {
        case .connecting, .reconnecting:
            return .orange
        case .connected:
            return scene.conversationDiagnostics.gateState.isUploading ? .green : .blue
        case .lost:
            return .red
        }
    }

    private var backgroundColor: Color {
        switch scene.debugBackgroundPreview {
        case .normal:
            if isShowingAwayBackground {
                return colorScheme == .dark
                    ? Color(red: 0.03, green: 0.03, blue: 0.04)
                    : Color(red: 0.10, green: 0.11, blue: 0.13)
            }
            return colorScheme == .dark
                ? Color(red: 0.10, green: 0.10, blue: 0.10)
                : Color(red: 0.94, green: 0.95, blue: 0.97)
        case .dark:
            return Color(red: 0.10, green: 0.11, blue: 0.13)
        case .nearBlack:
            return Color(red: 0.03, green: 0.03, blue: 0.04)
        }
    }

    private var stabilityCapsuleText: String {
        let clamped = min(scene.stabilityElapsed, scene.stabilityTargetDuration)
        let elapsedMin = Int(clamped) / 60
        let elapsedSec = Int(clamped) % 60
        let targetMin = Int(scene.stabilityTargetDuration) / 60
        let targetSec = Int(scene.stabilityTargetDuration) % 60
        let thermalName = StabilityThermalLevel(scene.thermalState).rawValue
        return String(
            format: "稳定性 %02d:%02d / %02d:%02d · %.1f fps · %.0f MB · %@",
            elapsedMin,
            elapsedSec,
            targetMin,
            targetSec,
            scene.currentFps,
            scene.currentMemoryMB,
            thermalName
        )
    }
}

private struct ConversationDebugOverlay: View {
    let scene: AvatarScene

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(shortStateLabel)
                    .font(.caption.monospaced().weight(.semibold))
                    .lineLimit(1)
                Text("底色:\(scene.currentBaseEmotion.rawValue)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if let action = scene.playingAction {
                    Text("动作:\(action.rawValue)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.blue)
                        .lineLimit(1)
                }
                if isSpeakingOrHasLiveLevel {
                    Text("口型:\(String(format: "%.2f", scene.liveAudioLevel))")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if let held = scene.currentHeldCue {
                    Text("Cue:\(held.emotion.rawValue)\(held.hold ? "(H)" : "")")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    scene.showConversationOverlay = false
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button("开始说") {
                        scene.injectConversationEvent(.userSpeechStarted)
                    }
                    Button("说完(M_fb)") {
                        scene.injectConversationEvent(.userSpeechEnded)
                    }
                    Button("<user:sad>") {
                        scene.injectConversationEvent(.userEmotion(.sad))
                    }
                    Button("开讲(gentle)") {
                        scene.injectSpeakingStart(emotion: .gentle)
                    }
                    Button("开讲(happy)") {
                        scene.injectSpeakingStart(emotion: .happy)
                    }
                    Button("讲完") {
                        scene.injectConversationEvent(.assistantSpeechEnded)
                    }
                    Button(scene.isSimulatingSpeechMouth ? "停口型" : "口型模拟") {
                        scene.setSimulatingSpeechMouth(!scene.isSimulatingSpeechMouth)
                    }
                    .tint(scene.isSimulatingSpeechMouth ? .orange : .accentColor)
                    Button("Cue:问好(hold)") {
                        scene.injectConversationEvent(.assistantCue(
                            AvatarCue(emotion: .playful, action: .lookAround, hold: true)
                        ))
                    }
                    Button("Cue:茄子(hold)") {
                        scene.injectConversationEvent(.assistantCue(
                            AvatarCue(emotion: .happy, action: .heart, hold: true)
                        ))
                    }
                    Button("结束Cue") {
                        scene.injectConversationEvent(.assistantCueEnded)
                    }
                    Button("重置") {
                        scene.resetConversationState()
                    }
                    .tint(.red)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: .rect(cornerRadius: 12))
    }

    private var isSpeakingOrHasLiveLevel: Bool {
        if case .speaking = scene.currentStateKind { return true }
        return scene.liveAudioLevel > 0
    }

    private var shortStateLabel: String {
        switch scene.currentStateKind {
        case .idle: return "idle"
        case .attending: return "attending"
        case .listening: return "listening"
        case .thinking: return "thinking"
        case .speaking(let emotion): return "speaking(\(emotion.rawValue))"
        case .reacting(let r):
            if r.isCue {
                let act = r.action.map { "/\($0.rawValue)" } ?? ""
                return "cue(\(r.expression.rawValue)\(act)\(r.holdsUntilEnded ? ",H" : ""))"
            }
            if let action = r.action {
                return "reacting(\(r.expression.rawValue)/\(action.rawValue))"
            }
            return "reacting(\(r.expression.rawValue))"
        }
    }
}

#Preview {
    NavigationStack {
        AvatarScreen()
            .environment(AppComposition())
    }
}
