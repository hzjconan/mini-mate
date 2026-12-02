import Foundation
import MMAudio
import MMCore

/// 对话引擎启动上下文；004 起 `extraInstructions` 可携带长期事实与摘要。
public struct SessionContext: Sendable, Equatable {
    public var persona: Persona
    public var extraInstructions: String?

    public init(persona: Persona, extraInstructions: String? = nil) {
        self.persona = persona
        self.extraInstructions = extraInstructions
    }
}

/// 免唤醒对话引擎抽象；业务层仅依赖本协议，不感知任何厂商实现。
public protocol ConversationEngine: Sendable {
    var events: AsyncStream<ConversationEvent> { get }

    /// 建立会话：注入人格、标签协议说明；004 起还包含长期事实与摘要。
    func start(context: SessionContext) async throws

    /// 视线软闸门的决策，由 App 根据感知结果调用。
    func setGazeDecision(_ decision: GazeGateDecision)

    /// 用户静音开关。
    func setMuted(_ muted: Bool)

    /// 主动打断当前回答（如 UI 操作）。插话打断检测由后续 US4 实现。
    func interrupt()

    /// 005：暂缓回应的播放（Phase 4 保留安全空操作桩，由 005 补齐 RH-1–RH-5）。
    func holdReplies()
    /// 005：释放暂缓的回应（Phase 4 保留安全空操作桩，由 005 补齐 RH-1–RH-5）。
    func releaseReplies(discardingTurnsStartedBefore t: TimeInterval)

    func stop() async
}

/// 调试面板使用的单轮明细。
public struct TurnDebugRecord: Sendable, Equatable, Identifiable {
    public var id: UUID { turnID }
    public let turnID: UUID
    public let startedAt: TimeInterval
    public var userTranscript: String
    public var userEmotion: UserEmotion?
    public var assistantText: String
    public var rawAssistantText: String
    public var tagWarnings: [String]
    public var emotionTags: [EmotionTag]
    public var actionTags: [ActionTag]
    public var commandTags: [AssistantCommand]
    public var skippedSentenceCount: Int
    public var metrics: TurnMetrics

    public init(
        turnID: UUID,
        startedAt: TimeInterval,
        userTranscript: String = "",
        userEmotion: UserEmotion? = nil,
        assistantText: String = "",
        rawAssistantText: String = "",
        tagWarnings: [String] = [],
        emotionTags: [EmotionTag] = [],
        actionTags: [ActionTag] = [],
        commandTags: [AssistantCommand] = [],
        skippedSentenceCount: Int = 0,
        metrics: TurnMetrics
    ) {
        self.turnID = turnID
        self.startedAt = startedAt
        self.userTranscript = userTranscript
        self.userEmotion = userEmotion
        self.assistantText = assistantText
        self.rawAssistantText = rawAssistantText
        self.tagWarnings = tagWarnings
        self.emotionTags = emotionTags
        self.actionTags = actionTags
        self.commandTags = commandTags
        self.skippedSentenceCount = skippedSentenceCount
        self.metrics = metrics
    }
}

/// 对话引擎实时诊断快照；故意不要求 Equatable（LatencyRecorder 非 Equatable，遵循最小改动）。
public struct ConversationDiagnosticsSnapshot: Sendable {
    public var connectionState: ConnectionState
    public var gateState: GateState
    public var gateKind: VoiceGateKind
    public var isSpeechDetectorActive: Bool
    public var speechDetectorUnavailableReason: String?
    public var voiceGateParams: VoiceGateParams
    public var playbackGain: Float
    public var latestInputLevelDB: Double
    public var uploadedAudioBytes: Int64
    public var lastErrorMessage: String?
    public var recentTurns: [TurnDebugRecord]
    public var latencyRecorder: LatencyRecorder

    public init(
        connectionState: ConnectionState,
        gateState: GateState,
        gateKind: VoiceGateKind,
        isSpeechDetectorActive: Bool,
        speechDetectorUnavailableReason: String? = nil,
        voiceGateParams: VoiceGateParams,
        playbackGain: Float,
        latestInputLevelDB: Double,
        uploadedAudioBytes: Int64,
        lastErrorMessage: String?,
        recentTurns: [TurnDebugRecord],
        latencyRecorder: LatencyRecorder
    ) {
        self.connectionState = connectionState
        self.gateState = gateState
        self.gateKind = gateKind
        self.isSpeechDetectorActive = isSpeechDetectorActive
        self.speechDetectorUnavailableReason = speechDetectorUnavailableReason
        self.voiceGateParams = voiceGateParams
        self.playbackGain = playbackGain
        self.latestInputLevelDB = latestInputLevelDB
        self.uploadedAudioBytes = uploadedAudioBytes
        self.lastErrorMessage = lastErrorMessage
        self.recentTurns = recentTurns
        self.latencyRecorder = latencyRecorder
    }

    public static var initial: ConversationDiagnosticsSnapshot {
        ConversationDiagnosticsSnapshot(
            connectionState: .lost,
            gateState: .closed(threshold: .normal),
            gateKind: .energy,
            isSpeechDetectorActive: false,
            voiceGateParams: VoiceGateParams(),
            playbackGain: 0.85,
            latestInputLevelDB: -120.0,
            uploadedAudioBytes: 0,
            lastErrorMessage: nil,
            recentTurns: [],
            latencyRecorder: LatencyRecorder()
        )
    }
}

/// 调试与真机验收专用诊断契约。
public protocol ConversationEngineDiagnostics: Sendable {
    var diagnostics: AsyncStream<ConversationDiagnosticsSnapshot> { get }
    func currentDiagnostics() async -> ConversationDiagnosticsSnapshot
    func recordThinkingShown(at timestamp: TimeInterval) async
    func updateVoiceGateKind(_ kind: VoiceGateKind) async
    func updateVoiceGateParams(_ params: VoiceGateParams) async
    func updatePlaybackGain(_ gain: Float) async
    func resetDiagnostics() async
    func reconnectNow() async
}
