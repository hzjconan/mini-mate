import CoreGraphics
import Foundation
import MMCore
import MMPerception
import UniformTypeIdentifiers

public enum PhotoFlowState: Sendable, Equatable {
    case idle
    case awaitingReplyEnd(deadline: TimeInterval)
    case checkingPermission
    case waitingForFace(deadline: TimeInterval, confirmed: Bool)
    case awaitingReady(ConfirmState)
    case countingDown(beat: CountdownBeat, beatStartedAt: TimeInterval, audioDone: Bool)
    case cheese
    case capturing
    case saving
    case presenting(until: TimeInterval)
}

public struct ControllerContext: Sendable, Equatable {
    public var isUserSpeaking = false
    public var userSpeechStartedAt: TimeInterval?
    public var userSpeechEndedAt: TimeInterval?
    public var isAssistantSpeaking = false
    public var lastMouthSpeakingAt: TimeInterval?
    public var faceAbsentSince: TimeInterval?
    public var repliesHeld = false

    public init() {}
}

public struct ConfirmState: Sendable, Equatable {
    public var asks: Int
    public var nextAskAt: TimeInterval?
    public var replyDeadline: TimeInterval?
    public var readyPending: Bool
    public var currentTurnHadUserSpeech: Bool
    public var currentTurnHadMouthActivity: Bool
    public var currentTurnHadFaceDuringSpeech: Bool
    public var enteredAt: TimeInterval

    public init(
        asks: Int = 0,
        nextAskAt: TimeInterval? = nil,
        replyDeadline: TimeInterval? = nil,
        readyPending: Bool = false,
        currentTurnHadUserSpeech: Bool = false,
        currentTurnHadMouthActivity: Bool = false,
        currentTurnHadFaceDuringSpeech: Bool = false,
        enteredAt: TimeInterval
    ) {
        self.asks = asks
        self.nextAskAt = nextAskAt
        self.replyDeadline = replyDeadline
        self.readyPending = readyPending
        self.currentTurnHadUserSpeech = currentTurnHadUserSpeech
        self.currentTurnHadMouthActivity = currentTurnHadMouthActivity
        self.currentTurnHadFaceDuringSpeech = currentTurnHadFaceDuringSpeech
        self.enteredAt = enteredAt
    }
}

public enum CountdownVoiceIntent: String, Sendable, Equatable {
    case pause
    case cancel
}

public enum CountdownKeywordCatalog {
    public static let pausePhrases: [String] = [
        "等一下", "等下", "等等", "先等等",
        "停一下", "停下", "先停下", "暂停", "停一停", "停吧",
        "还没好", "没准备好", "先别拍", "别拍先", "慢点",
    ]

    public static let cancelPhrases: [String] = [
        "不拍了", "不要拍了", "别拍了", "不想拍了",
        "取消", "取消拍照", "算了", "不用拍了",
    ]

    public static var allPhrases: [String] {
        cancelPhrases + pausePhrases
    }

    public static func intent(forMatchedPhrase phrase: String) -> CountdownVoiceIntent? {
        if cancelPhrases.contains(phrase) { return .cancel }
        if pausePhrases.contains(phrase) { return .pause }
        return nil
    }
}

public enum PhotoFlowInput: Sendable {
    case command(AssistantCommand)
    case userSpeechStarted
    case userSpeechEnded
    case assistantSpeechStarted
    case assistantSpeechEnded
    case facePresence(Bool)
    case mouthActivity(isAnyoneSpeaking: Bool)
    case countdownVoiceIntent(CountdownVoiceIntent)
    case permission(PhotoPermission)
    case phraseFinished(PhotoPhrase)
    case tick
    case captured(CapturedPhoto)
    case captureFailed
    case saved(PhotoSaveResult)
    case saveFailed
    case muted
    case interrupted
}

public enum PhotoFlowEffect: Sendable {
    case requestPermission
    case showPreview(Bool)
    case showPrompt(String?)
    case playPhrase(PhotoPhrase, interruptible: Bool)
    case stopPhrase
    case avatarCue(AvatarCue)
    case endAvatarCue
    case holdReplies
    case releaseReplies(discardingTurnsStartedBefore: TimeInterval)
    case suspendGestures
    case resumeGestures
    case mouthDetection(Bool)
    case countdownKeywordListening(Bool)
    case capture
    case shutterFeedback
    case composeAndSave(CapturedPhoto)
    case showThumbnail(PhotoSaveResult)
    case hideThumbnail
    case showSettingsButton
    case record(PhotoAttempt)
}

public enum PhotoControlEvent: Sendable, Equatable {
    case muted
    case interrupted
}

public enum CountdownBeat: String, CaseIterable, Sendable {
    case three
    case two
    case one
    case cheese
}

public enum PhotoPhrase: String, CaseIterable, Sendable {
    case askReady
    case beat3
    case beat2
    case beat1
    case cheese
    case whereAreYou
    case giveUp
    case noPermission
    case saveFailed

    public var nominalDuration: Duration {
        switch self {
        case .askReady, .whereAreYou: .milliseconds(1500)
        case .beat3, .beat2, .beat1: .milliseconds(500)
        case .cheese: .milliseconds(800)
        case .giveUp, .saveFailed: .milliseconds(1200)
        case .noPermission: .milliseconds(2500)
        }
    }
}

public struct CountdownScript: Sendable, Equatable {
    public let beatInterval: TimeInterval
    public let beatOneInterval: TimeInterval
    public let askCue: AvatarCue
    public let beatCues: [CountdownBeat: AvatarCue]
    public let doneCue: AvatarCue
    public let faceWaitTimeout: TimeInterval
    public let faceLostTolerance: TimeInterval
    public let reaskInterval: TimeInterval
    public let maxAsks: Int
    public let replyWaitTimeout: TimeInterval
    public let replyEndTimeout: TimeInterval
    public let preSpeechMouthWindow: TimeInterval
    public let keywordMouthWindow: TimeInterval
    public let requireMouthForReadyConfirm: Bool
    public let thumbnailDuration: TimeInterval

    public static let `default` = CountdownScript()

    public init(
        beatInterval: TimeInterval = 1,
        beatOneInterval: TimeInterval = 1.5,
        askCue: AvatarCue = AvatarCue(emotion: .playful, action: .lookAround, hold: true),
        beatCues: [CountdownBeat: AvatarCue] = [
            .three: AvatarCue(emotion: .happy, action: .notice, hold: true),
            .two: AvatarCue(emotion: .happy, action: .nod, hold: true),
            .one: AvatarCue(emotion: .happy, action: .nod, hold: true),
            .cheese: AvatarCue(emotion: .happy, action: .heart, hold: true),
        ],
        doneCue: AvatarCue = AvatarCue(emotion: .happy, action: .spin, hold: false),
        faceWaitTimeout: TimeInterval = 10,
        faceLostTolerance: TimeInterval = 0.5,
        reaskInterval: TimeInterval = 5,
        maxAsks: Int = 5,
        replyWaitTimeout: TimeInterval = 8,
        replyEndTimeout: TimeInterval = 8,
        preSpeechMouthWindow: TimeInterval = 0.3,
        keywordMouthWindow: TimeInterval = 1.2,
        requireMouthForReadyConfirm: Bool = true,
        thumbnailDuration: TimeInterval = 4
    ) {
        self.beatInterval = beatInterval
        self.beatOneInterval = max(beatInterval, beatOneInterval)
        self.askCue = askCue
        self.beatCues = beatCues
        self.doneCue = doneCue
        self.faceWaitTimeout = faceWaitTimeout
        self.faceLostTolerance = faceLostTolerance
        self.reaskInterval = reaskInterval
        self.maxAsks = maxAsks
        self.replyWaitTimeout = replyWaitTimeout
        self.replyEndTimeout = replyEndTimeout
        self.preSpeechMouthWindow = preSpeechMouthWindow
        self.keywordMouthWindow = max(preSpeechMouthWindow, keywordMouthWindow)
        self.requireMouthForReadyConfirm = requireMouthForReadyConfirm
        self.thumbnailDuration = thumbnailDuration
    }
}

public enum PhotoPermission: Sendable, Equatable {
    case authorized
    case notDetermined
    case denied
}

public struct AvatarSnapshot: Sendable {
    public let image: CGImage
    public let isLivePose: Bool

    public init(image: CGImage, isLivePose: Bool) {
        self.image = image
        self.isLivePose = isLivePose
    }
}

public enum Corner: Sendable, Equatable {
    case bottomRight
    case bottomLeft
    case topRight
    case topLeft
}

public struct CompositeLayout: Sendable, Equatable {
    public let corner: Corner
    /// Image pixels in top-left coordinates.
    public let rect: CGRect
    public let widthRatio: Double
    public let overlapsFace: Bool

    public init(corner: Corner, rect: CGRect, widthRatio: Double, overlapsFace: Bool) {
        self.corner = corner
        self.rect = rect
        self.widthRatio = widthRatio
        self.overlapsFace = overlapsFace
    }
}

public struct EncodedImage: Sendable, Equatable {
    public let data: Data
    public let uti: UTType

    public init(data: Data, uti: UTType) {
        self.data = data
        self.uti = uti
    }
}

public struct PhotoSaveResult: Sendable {
    public let original: CGImage
    public let composite: CGImage?
    public let compositeFailure: String?

    public init(original: CGImage, composite: CGImage?, compositeFailure: String?) {
        self.original = original
        self.composite = composite
        self.compositeFailure = compositeFailure
    }
}

public struct PhotoAttempt: Sendable, Equatable {
    public let id: UUID
    public let startedAt: TimeInterval
    public var photoStart: Duration?
    public var permissionWait: Duration?
    public var faceWait: Duration?
    public var confirmDuration: Duration?
    public var asks = 0
    public var shutterSigned: Duration?
    public var shutterAbs: Duration?
    public var trackingGap: Duration?
    public var method: CaptureMethod?
    public var resolution: CGSize?
    public var compositeOK: Bool?
    public var livePose: Bool?
    public var countdownStops = 0
    public var ambientVoiceIgnored = 0
    public var stopLatency: [Duration] = []
    public var maxFaceCount = 0
    public var outcome: PhotoAttemptOutcome

    public init(id: UUID = UUID(), startedAt: TimeInterval, outcome: PhotoAttemptOutcome) {
        self.id = id
        self.startedAt = startedAt
        self.outcome = outcome
    }
}

public enum PhotoAttemptOutcome: Sendable, Equatable {
    case saved
    case cancelled(CancelReason)
    case failed(FailureReason)
}

public enum CancelReason: Sendable, Equatable {
    case userCancelled
    case readyTimeout
    case faceTimeout
    case replyTimeout
    case permissionDenied
    case muted
    case interrupted
}

public enum FailureReason: Sendable, Equatable {
    case captureFailed
    case saveFailed
}
