import Foundation
import MMCore

/// 首音落库输入（跨模块无 `MMMemory` 依赖，由 `AppComposition` 桥接至 `MemoryStore.recordTreasureDelivery`）。
public struct TreasureDeliveryRecordInput: Sendable, Equatable {
    public let playID: UUID
    public let kind: TreasureKind
    public let source: TreasureDeliverySource
    public let primaryTreasureID: UUID?
    public let sourceRefs: [TreasureSourceRef]
    public let structureKey: String
    public let contentHash: String
    public let startedAt: Date
    public let completed: Bool
    public let expectedLibraryVersion: Int64

    public init(
        playID: UUID,
        kind: TreasureKind,
        source: TreasureDeliverySource,
        primaryTreasureID: UUID?,
        sourceRefs: [TreasureSourceRef],
        structureKey: String,
        contentHash: String,
        startedAt: Date,
        completed: Bool,
        expectedLibraryVersion: Int64
    ) {
        self.playID = playID
        self.kind = kind
        self.source = source
        self.primaryTreasureID = primaryTreasureID
        self.sourceRefs = sourceRefs
        self.structureKey = structureKey
        self.contentHash = contentHash
        self.startedAt = startedAt
        self.completed = completed
        self.expectedLibraryVersion = expectedLibraryVersion
    }
}

/// 注入给 `RealtimeTextConversationEngine` / `OfflineConversationEngine` 的百宝箱受控播放依赖包。
public struct TreasurePlaybackDependencies: Sendable {
    public var recordingIdleInterval: TimeInterval?
    public var deferRecordingFinal: (@Sendable (UUID, Date) -> Void)?
    public var beginControlSession: (@Sendable (UUID) -> Void)?
    public let isFeatureEnabled: @Sendable () -> Bool
    public let currentLibraryVersion: @Sendable () -> Int64
    public let capabilities: TreasureCapabilities
    public let intentRecognizer: TreasureIntentRecognizer
    public let readSnapshot: @Sendable () async throws -> TreasureSnapshot
    public let recordDelivery: @Sendable (TreasureDeliveryRecordInput) async throws -> TreasureDeliveryWriteResult
    public let completeDelivery: @Sendable (TreasureDeliveryCompletion) async throws -> TreasureDeliveryWriteResult
    public let controlCoordinator: TreasureControlCoordinator?
    public let selectionTimeout: Duration
    public let toolTranscriptTimeout: TimeInterval
    public let listening: (@Sendable (TreasureListeningEvent) -> TreasureListeningDecision)?
    public let finalCollectionActive: (@Sendable (UUID) -> Bool)?
    public let requiresModelRecall: Bool
    #if DEBUG
    public var recallReport: TreasureRecallReport?
    public var turnPreview: ConversationTurnPreview?
    #endif
    public let expectPermission: (@Sendable (UUID, UUID, String) -> Bool)?
    public let restrictCollection: (@Sendable (UUID, RecallPolicy) -> Bool)?
    public let markTurnIsolated: (@Sendable (UUID) -> Void)?

    public init(
        isFeatureEnabled: @escaping @Sendable () -> Bool,
        currentLibraryVersion: @escaping @Sendable () -> Int64,
        capabilities: TreasureCapabilities,
        intentRecognizer: @escaping TreasureIntentRecognizer = DefaultTreasureIntentRecognizer.recognize,
        readSnapshot: @escaping @Sendable () async throws -> TreasureSnapshot,
        recordDelivery: @escaping @Sendable (TreasureDeliveryRecordInput) async throws -> TreasureDeliveryWriteResult,
        completeDelivery: @escaping @Sendable (TreasureDeliveryCompletion) async throws -> TreasureDeliveryWriteResult,
        controlCoordinator: TreasureControlCoordinator? = nil,
        selectionTimeout: Duration = .milliseconds(500),
        toolTranscriptTimeout: TimeInterval = 1.0,
        listening: (@Sendable (TreasureListeningEvent) -> TreasureListeningDecision)? = nil,
        finalCollectionActive: (@Sendable (UUID) -> Bool)? = nil,
        requiresModelRecall: Bool = false,
        expectPermission: (@Sendable (UUID, UUID, String) -> Bool)? = nil,
        restrictCollection: (@Sendable (UUID, RecallPolicy) -> Bool)? = nil,
        markTurnIsolated: (@Sendable (UUID) -> Void)? = nil
    ) {
        self.isFeatureEnabled = isFeatureEnabled
        self.currentLibraryVersion = currentLibraryVersion
        self.capabilities = capabilities
        self.intentRecognizer = intentRecognizer
        self.readSnapshot = readSnapshot
        self.recordDelivery = recordDelivery
        self.completeDelivery = completeDelivery
        self.controlCoordinator = controlCoordinator
        self.selectionTimeout = selectionTimeout
        self.toolTranscriptTimeout = toolTranscriptTimeout
        self.listening = listening
        self.finalCollectionActive = finalCollectionActive
        self.requiresModelRecall = requiresModelRecall
        self.expectPermission = expectPermission
        self.restrictCollection = restrictCollection
        self.markTurnIsolated = markTurnIsolated
    }
}
