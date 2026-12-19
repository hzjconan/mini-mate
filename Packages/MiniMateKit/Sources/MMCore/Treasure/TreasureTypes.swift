import CryptoKit
import Foundation

public enum TreasureKind: String, CaseIterable, Codable, Sendable, Equatable, Hashable {
    case joke
    case story
    case brainTeaser
    case riddle

    public var requiresAnswer: Bool {
        self == .brainTeaser || self == .riddle
    }

    public var displayName: String {
        switch self {
        case .joke: "笑话"
        case .story: "短故事"
        case .brainTeaser: "脑筋急转弯"
        case .riddle: "谜语"
        }
    }
}

public enum TreasureOrigin: String, Codable, Sendable, Equatable, Hashable {
    case userShared
}

public enum TreasureDeliverySource: String, Codable, Sendable, Equatable, Hashable {
    case fresh
    case userRetell
    case adaptation
}

public enum RecallPolicy: String, CaseIterable, Codable, Sendable, Equatable, Hashable {
    case automatic
    case explicitOnly
    case disabled

    private var restrictionRank: Int {
        switch self {
        case .automatic: 0
        case .explicitOnly: 1
        case .disabled: 2
        }
    }

    /// K3: 模型与宿主组合只可收紧权限，绝不可放宽。
    public static func strictest(_ policies: RecallPolicy...) -> RecallPolicy {
        strictest(policies)
    }

    public static func strictest(_ policies: [RecallPolicy]) -> RecallPolicy {
        policies.max(by: { $0.restrictionRank < $1.restrictionRank }) ?? .automatic
    }
}

public enum TreasureTier: String, Codable, Sendable, Equatable, Comparable {
    case ordinary
    case liked
    case sharedMeme
    case cherished

    private var rank: Int {
        switch self {
        case .ordinary: 0
        case .liked: 1
        case .sharedMeme: 2
        case .cherished: 3
        }
    }

    public static func < (lhs: TreasureTier, rhs: TreasureTier) -> Bool {
        lhs.rank < rhs.rank
    }
}

public struct TreasureSourceRef: Codable, Sendable, Equatable, Hashable {
    public let treasureID: UUID
    public let revision: Int

    public init(treasureID: UUID, revision: Int) {
        self.treasureID = treasureID
        self.revision = revision
    }
}

public struct TreasureVersionStamp: Sendable, Equatable, Hashable {
    public let sessionOrBatchID: UUID
    public let operationGeneration: UInt64
    public let libraryVersion: Int64
    public let strategyVersion: String

    public init(
        sessionOrBatchID: UUID,
        operationGeneration: UInt64,
        libraryVersion: Int64,
        strategyVersion: String
    ) {
        self.sessionOrBatchID = sessionOrBatchID
        self.operationGeneration = operationGeneration
        self.libraryVersion = libraryVersion
        self.strategyVersion = strategyVersion
    }
}

public enum TreasureChallenger: String, Codable, Sendable, Equatable {
    case assistant
    case user
}

public struct TreasureChallengeResult: Codable, Sendable, Equatable {
    public let challenger: TreasureChallenger
    public let guessedCorrectly: Bool
    public let recordedAt: Date

    public init(challenger: TreasureChallenger, guessedCorrectly: Bool, recordedAt: Date) {
        self.challenger = challenger
        self.guessedCorrectly = guessedCorrectly
        self.recordedAt = recordedAt
    }
}

public struct TreasureItemSnapshot: Identifiable, Sendable, Equatable {
    public let gag: String?
    public let lastGagUsedAt: Date?
    public let lookupSubject: String?
    public let id: UUID
    public let revision: Int
    public let kind: TreasureKind
    public let origin: TreasureOrigin
    public let isExplicitlyUserOriginal: Bool
    public let title: String
    public let body: String
    public let answer: String?
    public let hint: String?
    public let structureKey: String
    public let createdAt: Date
    public let updatedAt: Date
    public let lastUsedAt: Date?
    public let recallPolicy: RecallPolicy
    public let policyBeforeDisable: RecallPolicy?
    public let sourceSessionID: UUID?
    public let sourceTurnIDs: [UUID]
    public let sourceExcerpt: String
    public let sourceVersion: Int
    public let assessmentStrategyVersion: String
    public let isUserLiked: Bool
    public let isCherished: Bool
    public let sharedReferenceCount: Int
    public let sharedReferenceSessionIDs: [UUID]
    public let lastSharedReferenceSessionID: UUID?
    public let mutualJoyfulInteractionCount: Int
    public let lastInteractionAt: Date?
    public let lastChallengeResult: TreasureChallengeResult?

    public init(
        id: UUID,
        revision: Int,
        kind: TreasureKind,
        origin: TreasureOrigin,
        isExplicitlyUserOriginal: Bool,
        title: String,
        body: String,
        answer: String?,
        hint: String?,
        structureKey: String,
        createdAt: Date,
        updatedAt: Date,
        lastUsedAt: Date?,
        recallPolicy: RecallPolicy,
        policyBeforeDisable: RecallPolicy?,
        sourceSessionID: UUID?,
        sourceTurnIDs: [UUID],
        sourceExcerpt: String,
        sourceVersion: Int,
        assessmentStrategyVersion: String,
        isUserLiked: Bool,
        isCherished: Bool,
        sharedReferenceCount: Int,
        sharedReferenceSessionIDs: [UUID],
        lastSharedReferenceSessionID: UUID?,
        mutualJoyfulInteractionCount: Int,
        lastInteractionAt: Date?,
        lastChallengeResult: TreasureChallengeResult?,
        lookupSubject: String? = nil, gag: String? = nil, lastGagUsedAt: Date? = nil
    ) {
        self.gag = gag
        self.lastGagUsedAt = lastGagUsedAt
        self.lookupSubject = lookupSubject
        self.id = id
        self.revision = revision
        self.kind = kind
        self.origin = origin
        self.isExplicitlyUserOriginal = isExplicitlyUserOriginal
        self.title = title
        self.body = body
        self.answer = answer
        self.hint = hint
        self.structureKey = structureKey
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.recallPolicy = recallPolicy
        self.policyBeforeDisable = policyBeforeDisable == .disabled ? nil : policyBeforeDisable
        self.sourceSessionID = sourceSessionID
        self.sourceTurnIDs = sourceTurnIDs
        self.sourceExcerpt = sourceExcerpt
        self.sourceVersion = sourceVersion
        self.assessmentStrategyVersion = assessmentStrategyVersion
        self.isUserLiked = isUserLiked
        self.isCherished = isCherished
        self.sharedReferenceCount = sharedReferenceCount
        self.sharedReferenceSessionIDs = sharedReferenceSessionIDs
        self.lastSharedReferenceSessionID = lastSharedReferenceSessionID
        self.mutualJoyfulInteractionCount = mutualJoyfulInteractionCount
        self.lastInteractionAt = lastInteractionAt
        self.lastChallengeResult = lastChallengeResult
    }

    public var derivedTier: TreasureTier {
        if isCherished { return .cherished }
        if Set(sharedReferenceSessionIDs).count >= 2 { return .sharedMeme }
        if isUserLiked { return .liked }
        return .ordinary
    }

    public var hasValidSourceEvidence: Bool {
        !sourceTurnIDs.isEmpty && !sourceExcerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func isEligibleForAutomaticRecall(currentStrategyVersion: String) -> Bool {
        recallPolicy == .automatic
            && hasValidSourceEvidence
            && !assessmentStrategyVersion.isEmpty
            && assessmentStrategyVersion == currentStrategyVersion
    }
}

public struct TreasureDeliverySnapshot: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let playID: UUID
    public let kind: TreasureKind
    public let source: TreasureDeliverySource
    public let primaryTreasureID: UUID?
    public let sourceRefs: [TreasureSourceRef]
    public let structureKey: String
    public let contentHash: String
    public let startedAt: Date
    public let completed: Bool
    public let isDisabledMarker: Bool
    public let safeShortTitle: String?

    public init(
        id: UUID,
        playID: UUID,
        kind: TreasureKind,
        source: TreasureDeliverySource,
        primaryTreasureID: UUID?,
        sourceRefs: [TreasureSourceRef],
        structureKey: String,
        contentHash: String,
        startedAt: Date,
        completed: Bool,
        isDisabledMarker: Bool,
        safeShortTitle: String?
    ) {
        self.id = id
        self.playID = playID
        self.kind = kind
        self.source = source
        self.primaryTreasureID = primaryTreasureID
        self.sourceRefs = sourceRefs
        self.structureKey = structureKey
        self.contentHash = contentHash
        self.startedAt = startedAt
        self.completed = completed
        self.isDisabledMarker = isDisabledMarker
        self.safeShortTitle = safeShortTitle
    }
}

public struct TreasurePreferenceSnapshot: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let scopeKey: String
    public let explicitScore: Int
    public let recallBias: Int
    public let lastFeedbackEventID: UUID?
    public let updatedAt: Date

    public init(
        id: UUID,
        scopeKey: String,
        explicitScore: Int,
        recallBias: Int,
        lastFeedbackEventID: UUID?,
        updatedAt: Date
    ) {
        self.id = id
        self.scopeKey = scopeKey
        self.explicitScore = min(2, max(-2, explicitScore))
        self.recallBias = min(10, max(-10, recallBias))
        self.lastFeedbackEventID = lastFeedbackEventID
        self.updatedAt = updatedAt
    }
}

public struct TreasureInvitationStateSnapshot: Sendable, Equatable {
    public let isAllowed: Bool
    public let lastSpokenAt: Date?
    public let lastSpokenLocalDay: String?
    public let pendingTreasureID: UUID?
    public let pendingExpiresAt: Date?
    public let isConsumed: Bool

    public init(
        isAllowed: Bool = true,
        lastSpokenAt: Date? = nil,
        lastSpokenLocalDay: String? = nil,
        pendingTreasureID: UUID? = nil,
        pendingExpiresAt: Date? = nil,
        isConsumed: Bool = false
    ) {
        self.isAllowed = isAllowed
        self.lastSpokenAt = lastSpokenAt
        self.lastSpokenLocalDay = lastSpokenLocalDay
        self.pendingTreasureID = pendingTreasureID
        self.pendingExpiresAt = pendingExpiresAt
        self.isConsumed = isConsumed
    }
}

public struct TreasureSnapshot: Sendable, Equatable {
    public let libraryVersion: Int64
    public let items: [TreasureItemSnapshot]
    public let deliveries: [TreasureDeliverySnapshot]
    public let preferences: [TreasurePreferenceSnapshot]
    public let invitationState: TreasureInvitationStateSnapshot

    public init(
        libraryVersion: Int64,
        items: [TreasureItemSnapshot],
        deliveries: [TreasureDeliverySnapshot],
        preferences: [TreasurePreferenceSnapshot],
        invitationState: TreasureInvitationStateSnapshot
    ) {
        self.libraryVersion = libraryVersion
        self.items = items
        self.deliveries = deliveries
        self.preferences = preferences
        self.invitationState = invitationState
    }

    public static let empty = TreasureSnapshot(
        libraryVersion: 0,
        items: [],
        deliveries: [],
        preferences: [],
        invitationState: TreasureInvitationStateSnapshot()
    )
}

public struct TreasureTableCounts: Sendable, Equatable {
    public let treasures: Int
    public let deliveries: Int
    public let disabledFreshMarkers: Int
    public let preferences: Int
    public let pendingInvitations: Int

    public init(
        treasures: Int = 0,
        deliveries: Int = 0,
        disabledFreshMarkers: Int = 0,
        preferences: Int = 0,
        pendingInvitations: Int = 0
    ) {
        self.treasures = treasures
        self.deliveries = deliveries
        self.disabledFreshMarkers = disabledFreshMarkers
        self.preferences = preferences
        self.pendingInvitations = pendingInvitations
    }

    public var isEmpty: Bool {
        treasures == 0
            && deliveries == 0
            && disabledFreshMarkers == 0
            && preferences == 0
            && pendingInvitations == 0
    }
}

public struct TreasureLegacyRecord: Sendable, Equatable {
    public let id: UUID
    public let kind: TreasureKind
    public let title: String
    public let body: String
    public let answer: String?
    public let hint: String?
    public let legacyBlocked: Bool
    public let recallPolicy: RecallPolicy?
    public let sourceTurnIDs: [UUID]
    public let sourceExcerpt: String
    public let assessmentStrategyVersion: String?
    public let createdAt: Date

    public init(
        id: UUID,
        kind: TreasureKind,
        title: String,
        body: String,
        answer: String?,
        hint: String?,
        legacyBlocked: Bool,
        recallPolicy: RecallPolicy?,
        sourceTurnIDs: [UUID],
        sourceExcerpt: String,
        assessmentStrategyVersion: String?,
        createdAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.body = body
        self.answer = answer
        self.hint = hint
        self.legacyBlocked = legacyBlocked
        self.recallPolicy = recallPolicy
        self.sourceTurnIDs = sourceTurnIDs
        self.sourceExcerpt = sourceExcerpt
        self.assessmentStrategyVersion = assessmentStrategyVersion
        self.createdAt = createdAt
    }
}

/// 确定性结构键与内容哈希工具；生成结果仅供本机精确去重/比对，绝不写入日志或调试输出。
public enum TreasureStructureKey {
    public static func normalize(_ raw: String) -> String {
        let replacedFullWidth = raw.replacingOccurrences(of: "\u{3000}", with: " ")
        let components = replacedFullWidth
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        return components.joined(separator: " ")
    }

    public static func makeKey(
        kind: TreasureKind,
        title: String,
        body: String,
        answer: String?
    ) -> String {
        let normalizedTitle = normalize(title)
        let normalizedBody = normalize(body)
        let normalizedAnswer = normalize(answer ?? "")
        let payload = "\(kind.rawValue)|\(normalizedTitle)|\(normalizedBody)|\(normalizedAnswer)"
        return sha256Hex(payload)
    }

    public static func contentHash(_ text: String) -> String {
        sha256Hex(normalize(text))
    }

    private static func sha256Hex(_ text: String) -> String {
        let digest = SHA256.hash(data: Data(text.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

public struct TreasureSettingsSnapshot: Sendable, Equatable {
    public var isEnabled: Bool
    public var allowsOnlineCollection: Bool

    public init(isEnabled: Bool = true, allowsOnlineCollection: Bool = true) {
        self.isEnabled = isEnabled
        self.allowsOnlineCollection = allowsOnlineCollection
    }
}

public protocol TreasureSettingsStore: Sendable {
    func load() -> TreasureSettingsSnapshot
}
