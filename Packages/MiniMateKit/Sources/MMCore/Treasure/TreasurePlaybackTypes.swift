import Foundation

public enum TreasureControlIntent: Sendable, Equatable {
    case doNotRemember
    case explicitOnly(cue: String?)
    case stopTelling(cue: String?)
    /// “这个笑话”指向刚播出的同类作品，不作为收藏搜索词。
    case stopTellingLast(kind: TreasureKind)
    case forget(cue: String?)
}

public enum TreasureTurnIntent: Sendable, Equatable {
    case none
    case control(TreasureControlIntent)
    case repeatLast
    case recall(TreasureRecallRequest)
}

public enum TreasureIntentEvidenceSource: String, Sendable, Equatable {
    case finalTranscript
    case commandTag
    case toolEvent
    case composite
}

public struct TreasureToolSignal: Sendable, Equatable {
    public let turnID: UUID
    public let generation: UInt64
    public let intent: TreasureTurnIntent
    public let receivedAt: Date
    public let requiresTranscriptMatch: Bool

    public init(
        turnID: UUID,
        generation: UInt64,
        intent: TreasureTurnIntent,
        receivedAt: Date,
        requiresTranscriptMatch: Bool = true
    ) {
        self.turnID = turnID
        self.generation = generation
        self.intent = intent
        self.receivedAt = receivedAt
        self.requiresTranscriptMatch = requiresTranscriptMatch
    }
}

public struct TreasureIntentSignalInput: Sendable, Equatable {
    public let finalTranscript: String?
    public let hasCommandTag: Bool
    public let invitedKind: TreasureKind?
    public let lastDeliveredKind: TreasureKind?
    public let lastDeliveryUsedStoredSource: Bool
    public let hasRepeatableTreasure: Bool

    public init(
        finalTranscript: String?,
        hasCommandTag: Bool = false,
        invitedKind: TreasureKind? = nil,
        lastDeliveredKind: TreasureKind? = nil,
        lastDeliveryUsedStoredSource: Bool = false,
        hasRepeatableTreasure: Bool = false
    ) {
        self.finalTranscript = finalTranscript
        self.hasCommandTag = hasCommandTag
        self.invitedKind = invitedKind
        self.lastDeliveredKind = lastDeliveredKind
        self.lastDeliveryUsedStoredSource = lastDeliveryUsedStoredSource
        self.hasRepeatableTreasure = hasRepeatableTreasure
    }
}

public enum TreasurePlaybackOwnership: Sendable, Equatable {
    case unclaimed
    case directStreaming
    case treasureFreshDirect(playID: UUID)
    case treasureOwned(playID: UUID)
    case yieldedToExclusiveFlow
    case cancelled
}

public struct TreasureDeliveryWriteResult: Sendable, Equatable {
    public let delivery: TreasureDeliverySnapshot
    public let libraryVersion: Int64

    public init(delivery: TreasureDeliverySnapshot, libraryVersion: Int64) {
        self.delivery = delivery
        self.libraryVersion = libraryVersion
    }
}

public struct TreasureDeliveryCompletion: Sendable, Equatable {
    public let playID: UUID
    public let structureKey: String
    public let contentHash: String
    public let expectedLibraryVersion: Int64

    public init(
        playID: UUID,
        structureKey: String,
        contentHash: String,
        expectedLibraryVersion: Int64
    ) {
        self.playID = playID
        self.structureKey = structureKey
        self.contentHash = contentHash
        self.expectedLibraryVersion = expectedLibraryVersion
    }
}

public struct TreasurePlayReservation: Sendable, Equatable {
    public let playID: UUID
    public let turnID: UUID
    public let generation: UInt64
    public let kind: TreasureKind
    public let source: TreasureDeliverySource
    public let primaryTreasureID: UUID?
    public let sourceRefs: [TreasureSourceRef]
    public var expectedLibraryVersion: Int64
    public var hasRegisteredAudibleDelivery: Bool
    public let safeShortTitle: String?
    public var isRevoked: Bool

    public init(
        playID: UUID,
        turnID: UUID,
        generation: UInt64,
        kind: TreasureKind,
        source: TreasureDeliverySource,
        primaryTreasureID: UUID?,
        sourceRefs: [TreasureSourceRef],
        expectedLibraryVersion: Int64,
        hasRegisteredAudibleDelivery: Bool = false,
        safeShortTitle: String? = nil,
        isRevoked: Bool = false
    ) {
        self.playID = playID
        self.turnID = turnID
        self.generation = generation
        self.kind = kind
        self.source = source
        self.primaryTreasureID = primaryTreasureID
        self.sourceRefs = sourceRefs
        self.expectedLibraryVersion = expectedLibraryVersion
        self.hasRegisteredAudibleDelivery = hasRegisteredAudibleDelivery
        self.safeShortTitle = safeShortTitle
        self.isRevoked = isRevoked
    }
}
