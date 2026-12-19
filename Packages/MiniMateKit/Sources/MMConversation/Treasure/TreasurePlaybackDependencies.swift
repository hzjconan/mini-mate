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
    public var invitation: TreasureInvitationDependencies?
    public var lookup: (@Sendable (UUID, String) async -> TreasureLookup?)?
    public var followUp: (@Sendable (UUID, String) async -> TreasureLookup.FollowUp?)?
    public var shelf: (@Sendable (UUID, String) async -> TreasureLookup.Shelf?)?
    public var gagEnabled: @Sendable () -> Bool = { false }
    public var recordGag: (@Sendable (TreasureCandidateKey, UInt64, Date) async -> Void)?
    public var gagFeedback: (@Sendable (UUID, RecallPolicy, TreasureCandidateKey, UInt64) async -> Void)?
    public var lookupEpoch: @Sendable () -> UInt64 = { 0 }
    public var quizEnabled: @Sendable () -> Bool = { false }
    public var judge: (@Sendable (TreasureQuizTicket, String) async -> TreasureQuizVerdict?)?
    public var recordQuiz: (@Sendable (TreasureQuizTicket, Bool) async -> Void)?
    public var recordingCharacterLimit: (@Sendable () -> Int)?
    public var reachedRecordingLimit: (@Sendable (UUID, Int) -> Void)?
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

extension TreasurePlaybackDependencies {
    enum LookupAnswer: Sendable {
        case reply(String)
        case reference(String, TreasureReference)
        case replay(TreasureItemSnapshot, Int64)
        case quiz(String, TreasureChallenge.Playback)
    }

    /// Exactly one question format per turn. No candidate text leaves the device.
    func lookupAnswer(session: UUID, text: String, command: AssistantCommand, previous: TreasureReference?,
                      generation: UInt64, clock: any MMCore.Clock) async -> LookupAnswer? {
        let epoch = lookupEpoch()
        func active() -> Bool {
            !Task.isCancelled && isFeatureEnabled() && finalCollectionActive?(session) == true && epoch == lookupEpoch()
        }
        let follow = command == .treasureFollow
        let clarify = LookupAnswer.reply("你想听的是哪一个呀？可以再说说名字吗？")
        guard active() else { return nil }
        let query: TreasureLookup?
        let request: TreasureLookup.Shelf?
        if command == .treasureShelf {
            guard let resolved = await shelf?(session, text) else { return clarify }
            request = resolved
            query = nil
        } else if follow {
            request = nil
            guard let previous, previous.epoch == epoch, previous.library == currentLibraryVersion(),
                  followUp != nil else { return clarify }
            query = nil
        } else {
            guard let q = await lookup?(session, text) else { return nil }
            request = nil
            query = q
        }
        guard active(), let snapshot = try? await readSnapshot(), active() else { return nil }
        let now = clock.now
        let allowed = TreasurePolicyHost.filterAllowedCandidates(request: .userShared(kind: nil),
            snapshot: snapshot, strategyVersion: capabilities.strategyVersion, now: now)
        var permitted: [TreasureItemSnapshot] = []
        for item in allowed where request != nil || !item.kind.requiresAnswer {
            if await controlCoordinator?.isSuppressed(treasureID: item.id) != true { permitted.append(item) }
        }
        guard active(), snapshot.libraryVersion == currentLibraryVersion() else { return nil }
        let item: TreasureItemSnapshot
        if let request {
            let shelf = TreasureShelf(items: permitted, library: snapshot.libraryVersion, epoch: epoch)
            switch request {
            case .list(let kind):
                return shelf.list(kind: kind)
            case .play(let kind):
                guard kind?.requiresAnswer != true else { return shelf.list(kind: kind) }
                guard let chosen = shelf.pick(kind: kind, now: now, history: snapshot.deliveries)
                else { return .reply("我还没找到你分享过的这类作品。") }
                item = chosen
            }
        } else if let query {
            let hits = query.candidates(in: permitted, now: now)
            guard let first = hits.first else { return .reply("我没找到这件收藏，可以再给我一点线索吗？") }
            if hits.count > 1 {
                guard followUp != nil, let cues = TreasureReference.cues(hits) else {
                    return .reply("我找到了好几个，你记得是什么时候收藏的吗？")
                }
                let question = "我找到了两个。第一个是「\(cues[0])」，第二个是「\(cues[1])」。你想听哪一个？"
                return .reference(question, .init(items: hits, library: snapshot.libraryVersion, epoch: epoch))
            }
            item = first
        } else {
            guard let previous, previous.library == snapshot.libraryVersion,
                  let items = previous.resolve(in: permitted),
                  let choice = await followUp?(session, text), active(),
                  currentLibraryVersion() == snapshot.libraryVersion,
                  let selected = TreasureReference.selected(choice, from: items, text: text)
            else { return clarify }
            item = selected
        }
        let key = TreasureCandidateKey(id: item.id, revision: item.revision)
        // Bind the result to this exact ID and revision, independent of random sampling.
        let policy = TreasureCapabilities(strategyVersion: capabilities.strategyVersion, clock: clock,
            trigger: { _ in .skip }, extract: { _ in [] }, assess: { _ in nil },
            select: { $0.allowedKeys == [key] ? .replay(key) : .noMatch })
        let result = await TreasurePolicyHost.evaluateRecall(request: .named(treasureID: item.id),
            snapshotReader: { _ in
                let latest = (try? await readSnapshot()) ?? .empty
                let suppressed = await controlCoordinator?.isSuppressed(treasureID: item.id) == true
                return TreasureRecallSnapshotState(
                    isFeatureEnabled: isFeatureEnabled() && finalCollectionActive?(session) == true &&
                        !suppressed && latest.libraryVersion == snapshot.libraryVersion &&
                        latest.items == snapshot.items,
                    snapshot: latest, operationGeneration: generation, strategyVersion: policy.strategyVersion)
            }, capabilities: policy)
        guard active(), result.decision == .replay(key), currentLibraryVersion() == snapshot.libraryVersion
        else { return nil }
        if command == .treasureMention {
            return .reference(TreasureReference.confirmation(item),
                              .init(items: [item], library: snapshot.libraryVersion, epoch: epoch))
        }
        return .replay(item, snapshot.libraryVersion)
    }
}
