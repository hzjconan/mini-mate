import Foundation
import MMCore
import SwiftData

@Model
final class TreasureLibraryState {
    @Attribute(.unique) var key: String
    var libraryVersion: Int64
    var invitationsAllowed: Bool

    init(key: String = "singleton", libraryVersion: Int64 = 0, invitationsAllowed: Bool = true) {
        self.key = key
        self.libraryVersion = libraryVersion
        self.invitationsAllowed = invitationsAllowed
    }
}

@Model
final class TreasureRecord {
    var gag: String?
    var lastGagUsedAt: Date?
    var lookupSubject: String?
    @Attribute(.unique) var id: UUID
    var revision: Int
    var kindRaw: String
    var originRaw: String
    var isExplicitlyUserOriginal: Bool
    var title: String
    var body: String
    var answer: String?
    var hint: String?
    var structureKey: String
    var createdAt: Date
    var updatedAt: Date
    var lastUsedAt: Date?
    var recallPolicyRaw: String
    var policyBeforeDisableRaw: String?
    var sourceSessionID: UUID?
    var sourceTurnIDs: [UUID]
    var sourceExcerpt: String
    var sourceVersion: Int
    var assessmentStrategyVersion: String
    var isUserLiked: Bool
    var isCherished: Bool
    var sharedReferenceCount: Int
    var sharedReferenceSessionIDs: [UUID]
    var lastSharedReferenceSessionID: UUID?
    var mutualJoyfulInteractionCount: Int
    var lastInteractionAt: Date?
    var lastChallengeChallengerRaw: String?
    var lastChallengeGuessedCorrectly: Bool?
    var lastChallengeRecordedAt: Date?

    init(
        id: UUID,
        revision: Int,
        kindRaw: String,
        originRaw: String,
        isExplicitlyUserOriginal: Bool,
        title: String,
        body: String,
        answer: String?,
        hint: String?,
        structureKey: String,
        createdAt: Date,
        updatedAt: Date,
        lastUsedAt: Date?,
        recallPolicyRaw: String,
        policyBeforeDisableRaw: String?,
        sourceSessionID: UUID?,
        sourceTurnIDs: [UUID],
        sourceExcerpt: String,
        sourceVersion: Int,
        assessmentStrategyVersion: String,
        isUserLiked: Bool = false,
        isCherished: Bool = false,
        sharedReferenceCount: Int = 0,
        sharedReferenceSessionIDs: [UUID] = [],
        lastSharedReferenceSessionID: UUID? = nil,
        mutualJoyfulInteractionCount: Int = 0,
        lastInteractionAt: Date? = nil,
        lastChallengeChallengerRaw: String? = nil,
        lastChallengeGuessedCorrectly: Bool? = nil,
        lastChallengeRecordedAt: Date? = nil
    ) {
        self.id = id
        self.revision = revision
        self.kindRaw = kindRaw
        self.originRaw = originRaw
        self.isExplicitlyUserOriginal = isExplicitlyUserOriginal
        self.title = title
        self.body = body
        self.answer = answer
        self.hint = hint
        self.structureKey = structureKey
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.recallPolicyRaw = recallPolicyRaw
        self.policyBeforeDisableRaw = policyBeforeDisableRaw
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
        self.lastChallengeChallengerRaw = lastChallengeChallengerRaw
        self.lastChallengeGuessedCorrectly = lastChallengeGuessedCorrectly
        self.lastChallengeRecordedAt = lastChallengeRecordedAt
    }

    var snapshot: TreasureItemSnapshot {
        let kind = TreasureKind(rawValue: kindRaw) ?? .joke
        let origin = TreasureOrigin(rawValue: originRaw) ?? .userShared
        let policy = RecallPolicy(rawValue: recallPolicyRaw) ?? .explicitOnly
        let beforeDisable: RecallPolicy?
        if let raw = policyBeforeDisableRaw,
           let parsed = RecallPolicy(rawValue: raw),
           parsed != .disabled {
            beforeDisable = parsed
        } else {
            beforeDisable = nil
        }
        let challengeResult: TreasureChallengeResult?
        if let challengerRaw = lastChallengeChallengerRaw,
           let challenger = TreasureChallenger(rawValue: challengerRaw),
           let guessed = lastChallengeGuessedCorrectly,
           let recordedAt = lastChallengeRecordedAt {
            challengeResult = TreasureChallengeResult(
                challenger: challenger,
                guessedCorrectly: guessed,
                recordedAt: recordedAt
            )
        } else {
            challengeResult = nil
        }

        return TreasureItemSnapshot(
            id: id,
            revision: revision,
            kind: kind,
            origin: origin,
            isExplicitlyUserOriginal: isExplicitlyUserOriginal,
            title: title,
            body: body,
            answer: answer,
            hint: hint,
            structureKey: structureKey,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastUsedAt: lastUsedAt,
            recallPolicy: policy,
            policyBeforeDisable: beforeDisable,
            sourceSessionID: sourceSessionID,
            sourceTurnIDs: sourceTurnIDs,
            sourceExcerpt: sourceExcerpt,
            sourceVersion: sourceVersion,
            assessmentStrategyVersion: assessmentStrategyVersion,
            isUserLiked: isUserLiked,
            isCherished: isCherished,
            sharedReferenceCount: sharedReferenceCount,
            sharedReferenceSessionIDs: sharedReferenceSessionIDs,
            lastSharedReferenceSessionID: lastSharedReferenceSessionID,
            mutualJoyfulInteractionCount: mutualJoyfulInteractionCount,
            lastInteractionAt: lastInteractionAt,
            lastChallengeResult: challengeResult,
            lookupSubject: lookupSubject,
            gag: kindRaw == kind.rawValue && originRaw == origin.rawValue ? gag : nil,
            lastGagUsedAt: lastGagUsedAt
        )
    }
}

@Model
final class TreasureDeliveryRecord {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var playID: UUID
    var kindRaw: String
    var sourceKindRaw: String
    var primaryTreasureID: UUID?
    var structureKey: String
    var contentHash: String
    var startedAt: Date
    var completed: Bool
    var isDisabledMarker: Bool
    var safeShortTitle: String?
    @Relationship(deleteRule: .cascade, inverse: \TreasureDeliverySourceLink.delivery)
    var sourceLinks: [TreasureDeliverySourceLink] = []

    init(
        id: UUID,
        playID: UUID,
        kindRaw: String,
        sourceKindRaw: String,
        primaryTreasureID: UUID?,
        structureKey: String,
        contentHash: String,
        startedAt: Date,
        completed: Bool,
        isDisabledMarker: Bool = false,
        safeShortTitle: String? = nil
    ) {
        self.id = id
        self.playID = playID
        self.kindRaw = kindRaw
        self.sourceKindRaw = sourceKindRaw
        self.primaryTreasureID = primaryTreasureID
        self.structureKey = structureKey
        self.contentHash = contentHash
        self.startedAt = startedAt
        self.completed = completed
        self.isDisabledMarker = isDisabledMarker
        self.safeShortTitle = safeShortTitle
    }
}

@Model
final class TreasureDeliverySourceLink {
    @Attribute(.unique) var id: UUID
    var deliveryID: UUID
    var treasureID: UUID
    var treasureRevision: Int
    var delivery: TreasureDeliveryRecord?

    init(
        id: UUID = UUID(),
        deliveryID: UUID,
        treasureID: UUID,
        treasureRevision: Int,
        delivery: TreasureDeliveryRecord?
    ) {
        self.id = id
        self.deliveryID = deliveryID
        self.treasureID = treasureID
        self.treasureRevision = treasureRevision
        self.delivery = delivery
    }
}

@Model
final class TreasurePreferenceRecord {
    @Attribute(.unique) var id: UUID
    @Attribute(.unique) var scopeKey: String
    var explicitScore: Int
    var recallBias: Int
    var lastFeedbackEventID: UUID?
    var updatedAt: Date

    init(
        id: UUID,
        scopeKey: String,
        explicitScore: Int,
        recallBias: Int,
        lastFeedbackEventID: UUID?,
        updatedAt: Date
    ) {
        self.id = id
        self.scopeKey = scopeKey
        self.explicitScore = explicitScore
        self.recallBias = recallBias
        self.lastFeedbackEventID = lastFeedbackEventID
        self.updatedAt = updatedAt
    }

    var snapshot: TreasurePreferenceSnapshot {
        TreasurePreferenceSnapshot(
            id: id,
            scopeKey: scopeKey,
            explicitScore: explicitScore,
            recallBias: recallBias,
            lastFeedbackEventID: lastFeedbackEventID,
            updatedAt: updatedAt
        )
    }
}

@Model
final class TreasureInvitationRecord {
    @Attribute(.unique) var key: String
    var lastSpokenAt: Date?
    var lastSpokenLocalDay: String?
    var spokenCount: Int?
    var pendingTreasureID: UUID?
    var pendingExpiresAt: Date?
    var isConsumed: Bool

    init(
        key: String = "active",
        lastSpokenAt: Date? = nil,
        lastSpokenLocalDay: String? = nil,
        pendingTreasureID: UUID? = nil,
        pendingExpiresAt: Date? = nil,
        isConsumed: Bool = false
    ) {
        self.key = key
        self.lastSpokenAt = lastSpokenAt
        self.lastSpokenLocalDay = lastSpokenLocalDay
        self.pendingTreasureID = pendingTreasureID
        self.pendingExpiresAt = pendingExpiresAt
        self.isConsumed = isConsumed
    }
}

/// Disposable references only. Neither endpoint owns or extends the other's lifetime.
@Model
final class TreasureEventLink {
    var summaryID: UUID
    var treasureID: UUID
    var revision: Int
    var sessionID: UUID
    var turnIDs: [UUID]
    var strategy: String
    var limit: String

    init(summaryID: UUID, item: TreasureItemSnapshot, batch: TreasureCollectionBatch) {
        self.summaryID = summaryID
        treasureID = item.id
        revision = item.revision
        sessionID = batch.sessionID
        turnIDs = batch.fragments.map(\.turnID)
        strategy = batch.versionStamp.strategyVersion
        limit = item.recallPolicy.rawValue
    }
}
