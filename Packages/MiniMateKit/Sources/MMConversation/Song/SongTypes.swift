import Foundation
import MMAudio
import MMCore

// MARK: - Capability

public enum SongCapabilityUnavailableReason: String, Sendable, Equatable {
    case offline
    case textLLMUnavailable
    case rendererUnavailable
}

public enum SongCapability: Sendable, Equatable {
    case available
    case unavailable(SongCapabilityUnavailableReason)
}

// MARK: - Trigger / Request

public enum SongRequestKind: String, Sendable, Equatable {
    case newSong
    case replay
}

public struct SongRequest: Sendable, Equatable {
    public var kind: SongRequestKind
    public var sourceTurnID: UUID
    public var requestTranscript: String?
    public var userEmotion: UserEmotion?
    public var receivedAt: Date

    public init(
        kind: SongRequestKind,
        sourceTurnID: UUID,
        requestTranscript: String? = nil,
        userEmotion: UserEmotion? = nil,
        receivedAt: Date
    ) {
        self.kind = kind
        self.sourceTurnID = sourceTurnID
        self.requestTranscript = requestTranscript
        self.userEmotion = userEmotion
        self.receivedAt = receivedAt
    }
}

// MARK: - Composition Inputs

public enum SongThemeSource: String, Codable, Sendable, Equatable, CaseIterable {
    case explicit
    case mood
    case memory
    case ambient
    case preference
}

public enum SongTempo: String, Codable, Sendable, Equatable, CaseIterable {
    case slow
    case medium
    case lively
}

/// App 从 004 记忆转换而来；不含原始会话音频。
public struct SongMemoryItem: Sendable, Equatable, Identifiable {
    public var id: UUID
    public var category: String
    public var key: String
    public var content: String
    public var lastConfirmedAt: Date

    public init(
        id: UUID,
        category: String,
        key: String,
        content: String,
        lastConfirmedAt: Date
    ) {
        self.id = id
        self.category = category
        self.key = key
        self.content = content
        self.lastConfirmedAt = lastConfirmedAt
    }
}

public struct SongRecentTurn: Sendable, Equatable {
    public var userText: String
    public var assistantText: String

    public init(userText: String, assistantText: String) {
        self.userText = userText
        self.assistantText = assistantText
    }
}

public struct SongAmbientSignal: Sendable, Equatable {
    public var key: String
    public var description: String

    public init(key: String, description: String) {
        self.key = key
        self.description = description
    }
}

public struct SongRecentTheme: Sendable, Equatable {
    public var themeKey: String
    public var performedAt: Date
    public var title: String?
    public var usedMemoryIDs: [UUID]

    public init(
        themeKey: String,
        performedAt: Date,
        title: String? = nil,
        usedMemoryIDs: [UUID] = []
    ) {
        self.themeKey = themeKey
        self.performedAt = performedAt
        self.title = title
        self.usedMemoryIDs = usedMemoryIDs
    }
}

public struct SongCompositionContext: Sendable, Equatable {
    public var request: SongRequest
    public var recentTurns: [SongRecentTurn]
    public var memoryItems: [SongMemoryItem]
    public var memorySummaries: [String]
    public var dominantMood: UserEmotion?
    public var recentThemes: [SongRecentTheme]
    public var now: Date
    public var timeZone: TimeZone

    public init(
        request: SongRequest,
        recentTurns: [SongRecentTurn] = [],
        memoryItems: [SongMemoryItem] = [],
        memorySummaries: [String] = [],
        dominantMood: UserEmotion? = nil,
        recentThemes: [SongRecentTheme] = [],
        now: Date,
        timeZone: TimeZone = .current
    ) {
        self.request = request
        self.recentTurns = recentTurns
        self.memoryItems = memoryItems
        self.memorySummaries = memorySummaries
        self.dominantMood = dominantMood
        self.recentThemes = recentThemes
        self.now = now
        self.timeZone = timeZone
    }
}

public struct SongThemeCandidate: Sendable, Equatable {
    public var source: SongThemeSource
    public var summary: String
    public var memoryItemIDs: [UUID]
    public var themeKey: String?

    public init(
        source: SongThemeSource,
        summary: String,
        memoryItemIDs: [UUID] = [],
        themeKey: String? = nil
    ) {
        self.source = source
        self.summary = summary
        self.memoryItemIDs = memoryItemIDs
        self.themeKey = themeKey
    }
}

public struct SongBrief: Sendable, Equatable {
    public var requiredSource: SongThemeSource
    public var candidates: [SongThemeCandidate]
    public var moodDirection: SongMoodDirection?
    public var detailPool: [String]
    public var allowedMemoryIDs: Set<UUID>
    public var excludedThemeKeys: Set<String>
    public var recentSongTitles: [String]
    public var forbiddenFragments: [String]
    public var ambient: [SongAmbientSignal]
    public var promptVersion: String

    public init(
        requiredSource: SongThemeSource,
        candidates: [SongThemeCandidate],
        moodDirection: SongMoodDirection? = nil,
        detailPool: [String] = [],
        allowedMemoryIDs: Set<UUID> = [],
        excludedThemeKeys: Set<String> = [],
        recentSongTitles: [String] = [],
        forbiddenFragments: [String] = [],
        ambient: [SongAmbientSignal] = [],
        promptVersion: String = TextLLMSongComposer.promptVersion
    ) {
        self.requiredSource = requiredSource
        self.candidates = candidates
        self.moodDirection = moodDirection
        self.detailPool = detailPool
        self.allowedMemoryIDs = allowedMemoryIDs
        self.excludedThemeKeys = excludedThemeKeys
        self.recentSongTitles = recentSongTitles
        self.forbiddenFragments = forbiddenFragments
        self.ambient = ambient
        self.promptVersion = promptVersion
    }
}

// MARK: - Composition Outputs

public struct SongDraft: Codable, Sendable, Equatable {
    public var title: String
    public var lyrics: [String]
    public var songEmotion: EmotionTag
    public var tempo: SongTempo
    public var styleHint: String
    public var introLine: String
    public var reasonLine: String
    public var themeSource: SongThemeSource
    public var themeKey: String
    public var usedMemoryIDs: [UUID]

    public init(
        title: String,
        lyrics: [String],
        songEmotion: EmotionTag,
        tempo: SongTempo,
        styleHint: String,
        introLine: String,
        reasonLine: String,
        themeSource: SongThemeSource,
        themeKey: String,
        usedMemoryIDs: [UUID] = []
    ) {
        self.title = title
        self.lyrics = lyrics
        self.songEmotion = songEmotion
        self.tempo = tempo
        self.styleHint = styleHint
        self.introLine = introLine
        self.reasonLine = reasonLine
        self.themeSource = themeSource
        self.themeKey = themeKey
        self.usedMemoryIDs = usedMemoryIDs
    }
}

public enum SongDraftViolation: String, Sendable, Equatable, CaseIterable {
    case lineCount
    case lineLength
    case titleLength
    case introLength
    case reasonLength
    case nonChinese
    case emojiOrKaomoji
    case tagLike
    case stageDirection
    case unknownMemoryID
    case wrongThemeSource
    case excludedTheme
    case forbiddenFragment
    case sensitiveContent
    case emptyField
}

public protocol SongComposer: Sendable {
    func compose(_ brief: SongBrief, context: SongCompositionContext, timeout: Duration) async throws -> SongDraft
}

public enum SongCompositionError: Error, Sendable, Equatable {
    case unavailable
    case timedOut
    case invalidResponse
    case validationFailed([SongDraftViolation])
    case cancelled
}

// MARK: - Audio & Performance

public struct SongAudio: Sendable, Equatable {
    public var chunk: AudioChunk
    public var duration: TimeInterval
    public var routeID: String
    public var voiceID: String
    public var sha256: String

    public init(
        chunk: AudioChunk,
        duration: TimeInterval,
        routeID: String,
        voiceID: String,
        sha256: String
    ) {
        self.chunk = chunk
        self.duration = duration
        self.routeID = routeID
        self.voiceID = voiceID
        self.sha256 = sha256
    }
}

public enum SongPerformanceOrigin: String, Sendable, Equatable {
    case newSong
    case replay
    case debugPreview
}

public struct SongContextNote: Sendable, Equatable {
    public var songID: UUID
    public var title: String
    public var lyricsPlainText: String
    public var reasonLine: String
    public var origin: SongPerformanceOrigin

    public init(
        songID: UUID,
        title: String,
        lyricsPlainText: String,
        reasonLine: String,
        origin: SongPerformanceOrigin
    ) {
        self.songID = songID
        self.title = title
        self.lyricsPlainText = lyricsPlainText
        self.reasonLine = reasonLine
        self.origin = origin
    }
}

public enum SongNotice: String, Sendable, Equatable, CaseIterable {
    case compositionFailed
    case unavailable
    case songBookEmpty
}

// MARK: - SongBook

public struct SongMemoryReference: Codable, Sendable, Equatable {
    public var memoryID: UUID
    public var contentSnapshot: String

    public init(memoryID: UUID, contentSnapshot: String) {
        self.memoryID = memoryID
        self.contentSnapshot = contentSnapshot
    }
}

public struct SongProvenance: Codable, Sendable, Equatable {
    public var promptVersion: String
    public var composerModel: String
    public var rendererRouteID: String
    public var voiceID: String
    public var audioSHA256: String
    public var generatedAt: Date

    public init(
        promptVersion: String,
        composerModel: String,
        rendererRouteID: String,
        voiceID: String,
        audioSHA256: String,
        generatedAt: Date
    ) {
        self.promptVersion = promptVersion
        self.composerModel = composerModel
        self.rendererRouteID = rendererRouteID
        self.voiceID = voiceID
        self.audioSHA256 = audioSHA256
        self.generatedAt = generatedAt
    }
}

public struct SongRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: UUID
    public var title: String
    public var lyrics: [String]
    public var introLine: String
    public var reasonLine: String
    public var themeSource: SongThemeSource
    public var themeKey: String
    public var songEmotion: EmotionTag
    public var memoryReferences: [SongMemoryReference]
    public var createdAt: Date
    public var firstPerformedAt: Date
    public var lastPerformedAt: Date
    public var completedOnce: Bool
    public var duration: TimeInterval
    public var audioFileName: String
    public var provenance: SongProvenance
    public var schemaVersion: Int

    public init(
        id: UUID,
        title: String,
        lyrics: [String],
        introLine: String,
        reasonLine: String,
        themeSource: SongThemeSource,
        themeKey: String,
        songEmotion: EmotionTag,
        memoryReferences: [SongMemoryReference] = [],
        createdAt: Date,
        firstPerformedAt: Date,
        lastPerformedAt: Date,
        completedOnce: Bool = false,
        duration: TimeInterval,
        audioFileName: String,
        provenance: SongProvenance,
        schemaVersion: Int = 1
    ) {
        self.id = id
        self.title = title
        self.lyrics = lyrics
        self.introLine = introLine
        self.reasonLine = reasonLine
        self.themeSource = themeSource
        self.themeKey = themeKey
        self.songEmotion = songEmotion
        self.memoryReferences = memoryReferences
        self.createdAt = createdAt
        self.firstPerformedAt = firstPerformedAt
        self.lastPerformedAt = lastPerformedAt
        self.completedOnce = completedOnce
        self.duration = duration
        self.audioFileName = audioFileName
        self.provenance = provenance
        self.schemaVersion = schemaVersion
    }
}

// MARK: - Diagnostics

public enum SongCoordinatorPhase: String, Sendable, Equatable {
    case idle
    case composing
    case rendering
    case readyToPerform
    case performing
}

public enum SongCancelReason: String, Sendable, Equatable {
    case userSpoke
    case userCancelled
    case muted
    case leftAvatarScreen
    case disconnected
    case offline
    case stopped
    case readyTimeout
}

public struct SongEngineReadiness: Sendable, Equatable {
    public var isEngineAttached: Bool
    public var isAvatarScreenVisible: Bool
    public var isAppActive: Bool
    public var isTurnIdle: Bool
    public var isMuted: Bool
    public var isGazePaused: Bool
    public var isConnected: Bool
    public var isOffline: Bool
    public var isPhotoFlowActive: Bool

    public init(
        isEngineAttached: Bool = false,
        isAvatarScreenVisible: Bool = true,
        isAppActive: Bool = true,
        isTurnIdle: Bool = true,
        isMuted: Bool = false,
        isGazePaused: Bool = false,
        isConnected: Bool = true,
        isOffline: Bool = false,
        isPhotoFlowActive: Bool = false
    ) {
        self.isEngineAttached = isEngineAttached
        self.isAvatarScreenVisible = isAvatarScreenVisible
        self.isAppActive = isAppActive
        self.isTurnIdle = isTurnIdle
        self.isMuted = isMuted
        self.isGazePaused = isGazePaused
        self.isConnected = isConnected
        self.isOffline = isOffline
        self.isPhotoFlowActive = isPhotoFlowActive
    }

    public var canPerformNow: Bool {
        isEngineAttached
            && isAvatarScreenVisible
            && isAppActive
            && isConnected
            && !isOffline
            && !isMuted
            && !isGazePaused
            && !isPhotoFlowActive
            && isTurnIdle
    }

    public var shouldTickReadyTimeout: Bool {
        isEngineAttached
            && isAvatarScreenVisible
            && isAppActive
            && isConnected
            && !isOffline
    }
}

public struct SongDiagnostics: Sendable, Equatable {
    public var capability: SongCapability
    public var phase: SongCoordinatorPhase
    public var activeSongEmotion: EmotionTag?
    public var activeSongLyrics: [String]
    public var activeSongDuration: TimeInterval?
    public var activeSongStartedAt: Date?
    public var lastRequestKind: SongRequestKind?
    public var transcriptMissing: Bool
    public var lastRequiredSource: SongThemeSource?
    public var lastDraftTitle: String?
    public var lastDraftThemeKey: String?
    public var lastViolations: [SongDraftViolation]
    public var lastComposeMs: Double?
    public var lastRenderMs: Double?
    public var lastCommandToFirstAudioMs: Double?
    public var lastCancelReason: SongCancelReason?
    public var lastSaveError: String?
    public var songContextSyncStatus: GreetingContextSyncStatus

    public init(
        capability: SongCapability = .unavailable(.textLLMUnavailable),
        phase: SongCoordinatorPhase = .idle,
        activeSongEmotion: EmotionTag? = nil,
        activeSongLyrics: [String] = [],
        activeSongDuration: TimeInterval? = nil,
        activeSongStartedAt: Date? = nil,
        lastRequestKind: SongRequestKind? = nil,
        transcriptMissing: Bool = false,
        lastRequiredSource: SongThemeSource? = nil,
        lastDraftTitle: String? = nil,
        lastDraftThemeKey: String? = nil,
        lastViolations: [SongDraftViolation] = [],
        lastComposeMs: Double? = nil,
        lastRenderMs: Double? = nil,
        lastCommandToFirstAudioMs: Double? = nil,
        lastCancelReason: SongCancelReason? = nil,
        lastSaveError: String? = nil,
        songContextSyncStatus: GreetingContextSyncStatus = .notNeeded
    ) {
        self.capability = capability
        self.phase = phase
        self.activeSongEmotion = activeSongEmotion
        self.activeSongLyrics = activeSongLyrics
        self.activeSongDuration = activeSongDuration
        self.activeSongStartedAt = activeSongStartedAt
        self.lastRequestKind = lastRequestKind
        self.transcriptMissing = transcriptMissing
        self.lastRequiredSource = lastRequiredSource
        self.lastDraftTitle = lastDraftTitle
        self.lastDraftThemeKey = lastDraftThemeKey
        self.lastViolations = lastViolations
        self.lastComposeMs = lastComposeMs
        self.lastRenderMs = lastRenderMs
        self.lastCommandToFirstAudioMs = lastCommandToFirstAudioMs
        self.lastCancelReason = lastCancelReason
        self.lastSaveError = lastSaveError
        self.songContextSyncStatus = songContextSyncStatus
    }
}
