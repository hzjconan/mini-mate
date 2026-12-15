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

    /// 同步感知层的瞬时注视状态（`nil` 表示无摄像头/感知不可用），供 US4 双轨打断宽限判定。
    func setUserLookingAtScreen(_ isLooking: Bool?)

    /// 同步感知层 ARKit 口型运动状态（`nil` 表示未注视、无追踪或无 ARKit 系数，回退纯声学闸门）。
    func setUserMouthSpeaking(_ isSpeaking: Bool?)

    /// 暂挂/恢复云端语音拾取与主引擎端侧指令识别（不关闭音频硬件与云端会话），用于拍照倒数等独立端侧拾音场景。
    func setCloudVoiceSuspended(_ suspended: Bool) async

    /// 用户静音开关。
    func setMuted(_ muted: Bool)

    /// 主动打断当前回答（如 UI 操作）。插话打断检测由后续 US4 实现。
    func interrupt()

    /// 005：暂缓回应的播放（Phase 4 保留安全空操作桩，由 005 补齐 RH-1–RH-5）。
    func holdReplies()
    /// 005：释放暂缓的回应（Phase 4 保留安全空操作桩，由 005 补齐 RH-1–RH-5）。
    func releaseReplies(discardingTurnsStartedBefore t: TimeInterval)

    /// 009：播放固定自我介绍问候。实现方可按连接/忙碌/闸门状态拒绝。
    func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult

    /// 011：播放完整歌曲演出（可选开场白 + 预渲染整首 PCM 音频）。
    func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult
    /// 011：等待指定歌曲演出结束并返回结果；若 `songID` 从未开始演出则返回 `nil`。
    func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome?
    /// 011：切换写歌/渲染等待期的非阻塞 `assistantCue(.thinking)` 指示。
    func setSongComposing(_ composing: Bool)
    /// 011：播放固定唱歌说明脚本（写歌失败 / 能力不可用 / 歌单为空）。
    func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult

    /// 014：外部停用/删除/全清/关闭开关时立即中止匹配的百宝箱在播内容并清除重听缓存。
    func invalidateTreasurePlayback(treasureID: UUID?, playID: UUID?) async

    func stop() async
}

public extension ConversationEngine {
    func setUserLookingAtScreen(_ isLooking: Bool?) {}
    func setUserMouthSpeaking(_ isSpeaking: Bool?) {}
    func setCloudVoiceSuspended(_ suspended: Bool) async {}

    func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult {
        .rejected(.unsupported)
    }

    func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult {
        .rejected(.unsupported)
    }

    func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome? {
        nil
    }

    func setSongComposing(_ composing: Bool) {}

    func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult {
        .rejected(.unsupported)
    }

    func invalidateTreasurePlayback(treasureID: UUID?, playID: UUID?) async {}
}

/// 011：一次完整歌曲演出的引擎输入请求。
public struct SongPerformanceRequest: Sendable, Equatable {
    public var songID: UUID
    public var audio: SongAudio
    public var songEmotion: EmotionTag
    public var introLine: String?
    public var introEmotion: EmotionTag
    public var openingAction: ActionTag?
    public var closingAction: ActionTag?
    public var origin: SongPerformanceOrigin
    public var contextNote: SongContextNote

    public init(
        songID: UUID,
        audio: SongAudio,
        songEmotion: EmotionTag,
        introLine: String? = nil,
        introEmotion: EmotionTag = .happy,
        openingAction: ActionTag? = nil,
        closingAction: ActionTag? = nil,
        origin: SongPerformanceOrigin = .newSong,
        contextNote: SongContextNote
    ) {
        self.songID = songID
        self.audio = audio
        self.songEmotion = songEmotion
        self.introLine = introLine
        self.introEmotion = introEmotion
        self.openingAction = openingAction
        self.closingAction = closingAction
        self.origin = origin
        self.contextNote = contextNote
    }
}

/// 011：歌曲或说明脚本被引擎拒绝播放的原因。
public enum SongRejectionReason: String, Sendable, Equatable {
    case notConnected
    case engineBusy
    case mutedOrPaused
    case offlineTransport
    case emptyAudio
    case synthesisUnavailable
    case interrupted
    case unsupported
}

/// 011：`performSong` / `performSongNotice` 的启动结果。
public enum SongPlaybackResult: Sendable, Equatable {
    case started(songID: UUID)
    case rejected(SongRejectionReason)
}

/// 011：已开始歌曲演出的终态。
public enum SongPerformanceOutcome: Sendable, Equatable {
    case completed
    case interrupted(BargeInReason)
    case cancelled
}

/// US4 单轮被打断的触发来源（调试明细展示）。
public enum BargeInTriggerKind: Sendable, Equatable {
    case userAcoustic
    case serverEvent
    case stopPhrase(String)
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
    public var bargeInTrigger: BargeInTriggerKind?
    public var metrics: TurnMetrics
    public var greetingTrigger: GreetingTrigger?
    public var fillerPhraseID: String?
    public var songID: UUID?
    public var songOrigin: SongPerformanceOrigin?
    public var songNotice: SongNotice?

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
        bargeInTrigger: BargeInTriggerKind? = nil,
        metrics: TurnMetrics,
        greetingTrigger: GreetingTrigger? = nil,
        fillerPhraseID: String? = nil,
        songID: UUID? = nil,
        songOrigin: SongPerformanceOrigin? = nil,
        songNotice: SongNotice? = nil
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
        self.bargeInTrigger = bargeInTrigger
        self.metrics = metrics
        self.greetingTrigger = greetingTrigger
        self.fillerPhraseID = fillerPhraseID
        self.songID = songID
        self.songOrigin = songOrigin
        self.songNotice = songNotice
    }
}

/// 009：固定问候上下文同步状态；错误说明必须脱敏。
public enum GreetingContextSyncStatus: Sendable, Equatable {
    case notNeeded
    case pending
    case synced
    case failed(String)
}

/// 009 US2：最近一次注视期命令检查窗在 gate close 时的自我介绍拦截结果；纯枚举，绝不含转写原文。
public enum GreetingInterceptionStatus: String, Sendable, Equatable {
    case notYetEvaluated
    case noTranscript
    case noMatch
    case hardBlocked
    case intercepted
    case rejectedAfterClear
}

/// US5 端侧语音识别窗口当前运行模式（调试诊断展示）。
public enum OnDeviceListeningMode: String, Sendable, Equatable {
    case inactive
    case playbackStopPhrase
    case lookingCommandCheck
    case mutedWakeWord
}

public enum OfflineConversationStatus: Sendable, Equatable {
    case inactive, voice, perceptionOnly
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
    public var bargeInParams: BargeInParams
    public var isUserEffectivelyLooking: Bool?
    public var estimatedRemainingPlaybackDuration: TimeInterval?
    public var isResponseTextStreaming: Bool
    public var stopPhraseStatus: StopPhraseRecognizerStatus
    public var lastStopPhraseTranscript: String?
    public var lastMatchedStopPhrase: String?
    public var gazeDecision: GazeGateDecision
    public var onDeviceListeningMode: OnDeviceListeningMode
    public var lastMatchedMutePhrase: String?
    public var lastMatchedWakeWord: String?
    public var isWakeTurnReplaying: Bool
    public var latestOutputLevel: Float
    public var outputLevelHoldDuration: TimeInterval
    public var offlineStatus: OfflineConversationStatus
    public var offlineRecoveryMilliseconds: Double?
    public var turnPhase: TurnPhase
    public var lastGreetingTrigger: GreetingTrigger?
    public var lastGreetingQuestionID: String?
    public var greetingContextSyncStatus: GreetingContextSyncStatus
    public var lastGreetingFirstAudioLatencyMs: Double?
    public var greetingInterceptionStatus: GreetingInterceptionStatus
    public var isGreetingContextNoteActive: Bool
    public var fillerPolicy: FillerPolicy
    public var presetCacheStatus: PresetCacheStatus?
    public var preloadedPresetCount: Int
    public var isMouthVoiceGateEnabled: Bool
    public var isUserMouthSpeaking: Bool?
    public var isCloudVoiceSuspended: Bool
    public var songContextSyncStatus: GreetingContextSyncStatus
    public var isSongContextNoteActive: Bool
    public var lastSongOrigin: SongPerformanceOrigin?
    public var isSongComposingCueActive: Bool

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
        latencyRecorder: LatencyRecorder,
        bargeInParams: BargeInParams = BargeInParams(),
        isUserEffectivelyLooking: Bool? = nil,
        estimatedRemainingPlaybackDuration: TimeInterval? = nil,
        isResponseTextStreaming: Bool = false,
        stopPhraseStatus: StopPhraseRecognizerStatus = .idle,
        lastStopPhraseTranscript: String? = nil,
        lastMatchedStopPhrase: String? = nil,
        gazeDecision: GazeGateDecision = .normal,
        onDeviceListeningMode: OnDeviceListeningMode = .inactive,
        lastMatchedMutePhrase: String? = nil,
        lastMatchedWakeWord: String? = nil,
        isWakeTurnReplaying: Bool = false,
        latestOutputLevel: Float = 0,
        outputLevelHoldDuration: TimeInterval = OutputLevelSmoother.defaultHoldDuration,
        offlineStatus: OfflineConversationStatus = .inactive,
        offlineRecoveryMilliseconds: Double? = nil,
        turnPhase: TurnPhase = .idle,
        lastGreetingTrigger: GreetingTrigger? = nil,
        lastGreetingQuestionID: String? = nil,
        greetingContextSyncStatus: GreetingContextSyncStatus = .notNeeded,
        lastGreetingFirstAudioLatencyMs: Double? = nil,
        greetingInterceptionStatus: GreetingInterceptionStatus = .notYetEvaluated,
        isGreetingContextNoteActive: Bool = false,
        fillerPolicy: FillerPolicy = FillerPolicy(),
        presetCacheStatus: PresetCacheStatus? = nil,
        preloadedPresetCount: Int = 0,
        isMouthVoiceGateEnabled: Bool = true,
        isUserMouthSpeaking: Bool? = nil,
        isCloudVoiceSuspended: Bool = false,
        songContextSyncStatus: GreetingContextSyncStatus = .notNeeded,
        isSongContextNoteActive: Bool = false,
        lastSongOrigin: SongPerformanceOrigin? = nil,
        isSongComposingCueActive: Bool = false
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
        self.bargeInParams = bargeInParams
        self.isUserEffectivelyLooking = isUserEffectivelyLooking
        self.estimatedRemainingPlaybackDuration = estimatedRemainingPlaybackDuration
        self.isResponseTextStreaming = isResponseTextStreaming
        self.stopPhraseStatus = stopPhraseStatus
        self.lastStopPhraseTranscript = lastStopPhraseTranscript
        self.lastMatchedStopPhrase = lastMatchedStopPhrase
        self.gazeDecision = gazeDecision
        self.onDeviceListeningMode = onDeviceListeningMode
        self.lastMatchedMutePhrase = lastMatchedMutePhrase
        self.lastMatchedWakeWord = lastMatchedWakeWord
        self.isWakeTurnReplaying = isWakeTurnReplaying
        self.latestOutputLevel = latestOutputLevel
        self.outputLevelHoldDuration = outputLevelHoldDuration
        self.offlineStatus = offlineStatus
        self.offlineRecoveryMilliseconds = offlineRecoveryMilliseconds
        self.turnPhase = turnPhase
        self.lastGreetingTrigger = lastGreetingTrigger
        self.lastGreetingQuestionID = lastGreetingQuestionID
        self.greetingContextSyncStatus = greetingContextSyncStatus
        self.lastGreetingFirstAudioLatencyMs = lastGreetingFirstAudioLatencyMs
        self.greetingInterceptionStatus = greetingInterceptionStatus
        self.isGreetingContextNoteActive = isGreetingContextNoteActive
        self.fillerPolicy = fillerPolicy
        self.presetCacheStatus = presetCacheStatus
        self.preloadedPresetCount = preloadedPresetCount
        self.isMouthVoiceGateEnabled = isMouthVoiceGateEnabled
        self.isUserMouthSpeaking = isUserMouthSpeaking
        self.isCloudVoiceSuspended = isCloudVoiceSuspended
        self.songContextSyncStatus = songContextSyncStatus
        self.isSongContextNoteActive = isSongContextNoteActive
        self.lastSongOrigin = lastSongOrigin
        self.isSongComposingCueActive = isSongComposingCueActive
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
    func updateBargeInParams(_ params: BargeInParams) async
    func updatePlaybackGain(_ gain: Float) async
    func setOutputLevelHoldDuration(_ seconds: TimeInterval) async
    func resetDiagnostics() async
    func reconnectNow() async
    /// 009 US3：仅诊断用途的固定问候预览；非 nil questionID 只允许精确命中默认问题池。
    func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult
    /// 004 US3：热更新垫场策略（不重连、不中断当前轮）。
    func updateFillerPolicy(_ policy: FillerPolicy) async
    /// 004 US3：空闲态经活跃 `AudioIO` + `PresetPlayer` 试播一条预置短句（供 SC-006 < 50 ms 实测）。
    func playDebugPreset(category: String) async -> PresetPlayback?
    /// 调试开关：注视期 ARKit 口型门控开关（防电视/旁人声误触发）。
    func setMouthVoiceGateEnabled(_ enabled: Bool) async
}

public extension ConversationEngineDiagnostics {
    func updateBargeInParams(_ params: BargeInParams) async {}
    func setOutputLevelHoldDuration(_ seconds: TimeInterval) async {}
    func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult {
        .rejected(.unsupported)
    }
    func updateFillerPolicy(_ policy: FillerPolicy) async {}
    func playDebugPreset(category: String) async -> PresetPlayback? { nil }
    func setMouthVoiceGateEnabled(_ enabled: Bool) async {}
}
