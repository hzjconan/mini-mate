import Foundation

public struct TreasureTurnFragment: Sendable, Equatable {
    public let sessionID: UUID
    public let turnID: UUID
    public let turnNumber: Int
    public let userFinalText: String
    public let recordedAt: Date
    // Host-only evidence from the already committed ordinary Final. It is
    // never concatenated with the user's words or sent to extraction.
    package struct ConfirmedGuess: Sendable, Equatable {
        let questionTurn: UUID
        let guessTurn: UUID
        let answer: String
        package init(questionTurn: UUID, guessTurn: UUID, answer: String) {
            self.questionTurn = questionTurn
            self.guessTurn = guessTurn
            self.answer = answer
        }
    }
    package var confirmedGuess: ConfirmedGuess?

    public init(
        sessionID: UUID,
        turnID: UUID,
        turnNumber: Int,
        userFinalText: String,
        recordedAt: Date
    ) {
        self.sessionID = sessionID
        self.turnID = turnID
        self.turnNumber = turnNumber
        self.userFinalText = userFinalText
        self.recordedAt = recordedAt
    }
}

public struct TreasureCandidate: Sendable, Equatable {
    public let kind: TreasureKind
    public let title: String
    public let body: String
    public let answer: String?
    public let hint: String?
    package var quotes: [TreasureQuote] = []
    package var quoteLimit: RecallPolicy = .automatic
    // Applied only to verified independent quotes after K2 approves the write.
    package var disableOnSave = false
    // Inline final candidates reference a complete, unmodified user turn.
    package var requiresWholeTurnHint = false
    public let sourceTurnIDs: [UUID]
    public let sourceExcerpt: String
    public let isExplicitlyUserOriginal: Bool
    public let structureKey: String

    public init(
        kind: TreasureKind,
        title: String,
        body: String,
        answer: String?,
        hint: String?,
        sourceTurnIDs: [UUID],
        sourceExcerpt: String,
        isExplicitlyUserOriginal: Bool,
        structureKey: String? = nil
    ) {
        self.kind = kind
        self.title = title
        self.body = body
        self.answer = answer
        self.hint = hint
        self.sourceTurnIDs = sourceTurnIDs
        self.sourceExcerpt = sourceExcerpt
        self.isExplicitlyUserOriginal = isExplicitlyUserOriginal
        self.structureKey = structureKey ?? TreasureStructureKey.makeKey(
            kind: kind,
            title: title,
            body: body,
            answer: answer
        )
    }
}

public enum TreasureTriggerDecision: Sendable, Equatable {
    case skip
    case inspect
    case inline([TreasureCandidate])
    case unavailable
}

public struct TreasureAssessment: Sendable, Equatable {
    public let allowSave: Bool
    public let suggestedPolicy: RecallPolicy
    public let riskReasons: [String]
    public let evidenceTurnIDs: [UUID]
    public let strategyVersion: String
    public let score: Double?

    public init(
        allowSave: Bool,
        suggestedPolicy: RecallPolicy,
        riskReasons: [String],
        evidenceTurnIDs: [UUID],
        strategyVersion: String,
        score: Double? = nil
    ) {
        self.allowSave = allowSave
        self.suggestedPolicy = suggestedPolicy
        self.riskReasons = riskReasons
        self.evidenceTurnIDs = evidenceTurnIDs
        self.strategyVersion = strategyVersion
        self.score = score
    }
}

public enum TreasureRecallRequest: Sendable, Equatable {
    case ordinary(kind: TreasureKind, forceFresh: Bool)
    case named(treasureID: UUID)
    case userShared(kind: TreasureKind?)
}

public struct TreasureCandidateKey: Sendable, Equatable, Hashable {
    public let id: UUID
    public let revision: Int

    public init(id: UUID, revision: Int) {
        self.id = id
        self.revision = revision
    }
}

public enum TreasureSelectionProposal: Sendable, Equatable {
    case fresh
    case replay(TreasureCandidateKey)
    case adaptation(TreasureCandidateKey)
    case noMatch
    case clarify([TreasureCandidateKey])
}

public struct TreasureTriggerInput: Sendable, Equatable {
    public let batchID: UUID
    public let sessionID: UUID
    public let versionStamp: TreasureVersionStamp
    public let fragments: [TreasureTurnFragment]
    public let isFeatureEnabled: Bool

    public init(
        batchID: UUID,
        sessionID: UUID,
        versionStamp: TreasureVersionStamp,
        fragments: [TreasureTurnFragment],
        isFeatureEnabled: Bool
    ) {
        self.batchID = batchID
        self.sessionID = sessionID
        self.versionStamp = versionStamp
        self.fragments = fragments
        self.isFeatureEnabled = isFeatureEnabled
    }
}

public struct TreasureExtractInput: Sendable, Equatable {
    public let batchID: UUID
    public let sessionID: UUID
    public let versionStamp: TreasureVersionStamp
    public let fragments: [TreasureTurnFragment]

    public init(
        batchID: UUID,
        sessionID: UUID,
        versionStamp: TreasureVersionStamp,
        fragments: [TreasureTurnFragment]
    ) {
        self.batchID = batchID
        self.sessionID = sessionID
        self.versionStamp = versionStamp
        self.fragments = fragments
    }

    // Unbound host values remain usable for pure local extraction only.
    private var permit: (@Sendable () -> Bool)?
    package func authorized(while permitted: @escaping @Sendable () -> Bool) -> Self {
        var copy = self
        copy.permit = permitted
        return copy
    }
    package var maySend: Bool { permit?() == true }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.batchID == rhs.batchID && lhs.sessionID == rhs.sessionID &&
            lhs.versionStamp == rhs.versionStamp && lhs.fragments == rhs.fragments
    }

}

public struct TreasureAssessInput: Sendable, Equatable {
    public let candidate: TreasureCandidate
    public let fragments: [TreasureTurnFragment]
    public let strategyVersion: String
    public let userLimit: RecallPolicy

    public init(
        candidate: TreasureCandidate,
        fragments: [TreasureTurnFragment],
        strategyVersion: String,
        userLimit: RecallPolicy
    ) {
        self.candidate = candidate
        self.fragments = fragments
        self.strategyVersion = strategyVersion
        self.userLimit = userLimit
    }
}

public struct TreasureSelectableCandidate: Sendable, Equatable {
    public let key: TreasureCandidateKey
    public let kind: TreasureKind
    public let isExplicitlyUserOriginal: Bool
    public let recallPolicy: RecallPolicy
    public let allowAdaptation: Bool
    public let createdAt: Date
    public let lastUsedAt: Date?
    public let derivedTier: TreasureTier
    /// 珍视和共同引用会覆盖展示层级，抽样只看明确的喜欢记录。
    public let isUserLiked: Bool

    public init(
        key: TreasureCandidateKey,
        kind: TreasureKind,
        isExplicitlyUserOriginal: Bool,
        recallPolicy: RecallPolicy,
        allowAdaptation: Bool,
        createdAt: Date,
        lastUsedAt: Date?,
        derivedTier: TreasureTier,
        isUserLiked: Bool = false
    ) {
        self.key = key
        self.kind = kind
        self.isExplicitlyUserOriginal = isExplicitlyUserOriginal
        self.recallPolicy = recallPolicy
        self.allowAdaptation = allowAdaptation
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.derivedTier = derivedTier
        self.isUserLiked = isUserLiked
    }
}

public struct TreasureRecentDeliverySummary: Sendable, Equatable {
    public let playID: UUID
    public let kind: TreasureKind
    public let source: TreasureDeliverySource
    public let sourceTreasureIDs: [UUID]
    public let startedAt: Date
    public let completed: Bool

    public init(
        playID: UUID,
        kind: TreasureKind,
        source: TreasureDeliverySource,
        sourceTreasureIDs: [UUID],
        startedAt: Date,
        completed: Bool
    ) {
        self.playID = playID
        self.kind = kind
        self.source = source
        self.sourceTreasureIDs = sourceTreasureIDs
        self.startedAt = startedAt
        self.completed = completed
    }
}

public struct TreasureSelectInput: Sendable, Equatable {
    public let request: TreasureRecallRequest
    public let allowedCandidates: [TreasureSelectableCandidate]
    public let allowedKeys: [TreasureCandidateKey]
    public let recentDeliveries: [TreasureRecentDeliverySummary]
    public let now: Date
    public let bucketSample: Int
    public let selectionSample: Int
    public let libraryVersion: Int64

    public init(
        request: TreasureRecallRequest,
        allowedCandidates: [TreasureSelectableCandidate],
        allowedKeys: [TreasureCandidateKey],
        recentDeliveries: [TreasureRecentDeliverySummary],
        now: Date,
        bucketSample: Int,
        selectionSample: Int,
        libraryVersion: Int64
    ) {
        self.request = request
        self.allowedCandidates = allowedCandidates
        self.allowedKeys = allowedKeys
        self.recentDeliveries = recentDeliveries
        self.now = now
        self.bucketSample = bucketSample
        self.selectionSample = selectionSample
        self.libraryVersion = libraryVersion
    }
}

/// K1 四能力注入点容器：严禁绑定特定厂商、模型 ID、硬编码阈值或存储/UI 引用。
public struct TreasureCapabilities: Sendable {
    /// Transport leases can rotate without a policy revision.
    public let collectionGeneration: @Sendable () -> UInt64
    public let strategyVersion: String
    public let clock: any MMCore.Clock
    public let nextBucketSample: @Sendable () -> Int
    public let nextSelectionSample: @Sendable () -> Int
    public let trigger: @Sendable (TreasureTriggerInput) async -> TreasureTriggerDecision
    public let extract: @Sendable (TreasureExtractInput) async -> [TreasureCandidate]
    public let assess: @Sendable (TreasureAssessInput) async -> TreasureAssessment?
    public let select: @Sendable (TreasureSelectInput) async -> TreasureSelectionProposal

    public init(
        strategyVersion: String,
        clock: any MMCore.Clock,
        nextBucketSample: @escaping @Sendable () -> Int = { 0 },
        nextSelectionSample: @escaping @Sendable () -> Int = { 0 },
        collectionGeneration: @escaping @Sendable () -> UInt64 = { 0 },
        trigger: @escaping @Sendable (TreasureTriggerInput) async -> TreasureTriggerDecision,
        extract: @escaping @Sendable (TreasureExtractInput) async -> [TreasureCandidate],
        assess: @escaping @Sendable (TreasureAssessInput) async -> TreasureAssessment?,
        select: @escaping @Sendable (TreasureSelectInput) async -> TreasureSelectionProposal
    ) {
        self.strategyVersion = strategyVersion
        self.clock = clock
        self.nextBucketSample = nextBucketSample
        self.nextSelectionSample = nextSelectionSample
        self.collectionGeneration = collectionGeneration
        self.trigger = trigger
        self.extract = extract
        self.assess = assess
        self.select = select
    }

    /// Phase 2 保守基线：默认不对用户开放自动写入与自动随机重温。
    public static func disabledBaseline(
        strategyVersion: String = "phase2-baseline-v1",
        clock: any MMCore.Clock = SystemClock(),
        nextBucketSample: @escaping @Sendable () -> Int = { 0 },
        nextSelectionSample: @escaping @Sendable () -> Int = { 0 }
    ) -> TreasureCapabilities {
        TreasureCapabilities(
            strategyVersion: strategyVersion,
            clock: clock,
            nextBucketSample: nextBucketSample,
            nextSelectionSample: nextSelectionSample,
            trigger: { _ in .skip },
            extract: { _ in [] },
            assess: { input in
                TreasurePolicyHost.conservativeAssess(input)
            },
            select: { _ in .fresh }
        )
    }
}

public struct TreasureCollectionGuardState: Sendable, Equatable {
    public let isFeatureEnabled: Bool
    public let isRefused: Bool
    public let isWithdrawn: Bool
    public let userLimit: RecallPolicy
    public let versionStamp: TreasureVersionStamp

    public init(
        isFeatureEnabled: Bool,
        isRefused: Bool = false,
        isWithdrawn: Bool = false,
        userLimit: RecallPolicy = .automatic,
        versionStamp: TreasureVersionStamp
    ) {
        self.isFeatureEnabled = isFeatureEnabled
        self.isRefused = isRefused
        self.isWithdrawn = isWithdrawn
        self.userLimit = userLimit
        self.versionStamp = versionStamp
    }
}

public struct TreasureCollectionBatch: Sendable, Equatable {
    public let batchID: UUID
    public let sessionID: UUID
    public let versionStamp: TreasureVersionStamp
    public let fragments: [TreasureTurnFragment]

    public init(
        batchID: UUID,
        sessionID: UUID,
        versionStamp: TreasureVersionStamp,
        fragments: [TreasureTurnFragment]
    ) {
        self.batchID = batchID
        self.sessionID = sessionID
        self.versionStamp = versionStamp
        self.fragments = fragments
    }
}

public struct TreasureCommitDraft: Sendable, Equatable {
    public let candidate: TreasureCandidate
    public let effectivePolicy: RecallPolicy
    public let assessmentStrategyVersion: String
    public let expectedLibraryVersion: Int64

    public init(
        candidate: TreasureCandidate,
        effectivePolicy: RecallPolicy,
        assessmentStrategyVersion: String,
        expectedLibraryVersion: Int64
    ) {
        self.candidate = candidate
        self.effectivePolicy = effectivePolicy
        self.assessmentStrategyVersion = assessmentStrategyVersion
        self.expectedLibraryVersion = expectedLibraryVersion
    }
}

public enum TreasureCollectionStage: String, Sendable, Equatable {
    case initialGuard
    case trigger
    case beforeExtractGuard
    case extract
    case candidateValidation
    case beforeAssessGuard
    case assess
    case assessmentValidation
    case beforeCommitGuard
    case readyToCommit
}

public enum TreasureCollectionRejectionReason: Sendable, Equatable {
    case disabled
    case refused
    case withdrawn
    case cancelled
    case staleVersion
    case invalidBatchInput
    case triggerSkipped
    case triggerUnavailable
    case noCandidates
    case invalidCandidate
    case assessmentRejected
    case effectivePolicyDisabled
}

public struct TreasureHostCollectionResult: Sendable, Equatable {
    public let drafts: [TreasureCommitDraft]
    public let extractCallCount: Int
    public let stages: [TreasureCollectionStage]
    public let rejectionReason: TreasureCollectionRejectionReason?

    public var draft: TreasureCommitDraft? { drafts.first }

    public init(
        drafts: [TreasureCommitDraft],
        extractCallCount: Int,
        stages: [TreasureCollectionStage],
        rejectionReason: TreasureCollectionRejectionReason?
    ) {
        self.drafts = drafts
        self.extractCallCount = extractCallCount
        self.stages = stages
        self.rejectionReason = rejectionReason
    }
}

public enum TreasureRecallCheckpoint: String, Sendable, Equatable {
    case initial
    case beforeExpression
    case beforePlay
}

public struct TreasureRecallSnapshotState: Sendable, Equatable {
    public let isFeatureEnabled: Bool
    public let snapshot: TreasureSnapshot
    public let operationGeneration: UInt64
    public let strategyVersion: String
    public let isAdaptationAllowed: Bool
    public let authorizedAdaptationIDs: Set<UUID>

    public init(
        isFeatureEnabled: Bool,
        snapshot: TreasureSnapshot,
        operationGeneration: UInt64,
        strategyVersion: String,
        isAdaptationAllowed: Bool = false,
        authorizedAdaptationIDs: Set<UUID> = []
    ) {
        self.isFeatureEnabled = isFeatureEnabled
        self.snapshot = snapshot
        self.operationGeneration = operationGeneration
        self.strategyVersion = strategyVersion
        self.isAdaptationAllowed = isAdaptationAllowed
        self.authorizedAdaptationIDs = authorizedAdaptationIDs
    }
}

public enum TreasureRecallDecision: Sendable, Equatable {
    case fresh
    case replay(TreasureCandidateKey)
    case adaptation(TreasureCandidateKey)
    case noMatch
    case clarify([TreasureCandidateKey])
    case discarded
}

public struct TreasureHostRecallResult: Sendable, Equatable {
    public let decision: TreasureRecallDecision
    public let allowedKeys: [TreasureCandidateKey]
    public let rejectedUnauthorizedProposal: Bool

    public init(
        decision: TreasureRecallDecision,
        allowedKeys: [TreasureCandidateKey],
        rejectedUnauthorizedProposal: Bool = false
    ) {
        self.decision = decision
        self.allowedKeys = allowedKeys
        self.rejectedUnauthorizedProposal = rejectedUnauthorizedProposal
    }
}

/// K2 / K3 纯逻辑宿主校验器：零存储/UI/厂商依赖，强制执行权限收紧、来源核验、越权拦截与迟到丢弃。
public enum TreasurePolicyHost {
    public static let automaticRecallCooldownSeconds: TimeInterval = 14 * 86_400

    /// Phase 2 保守纯逻辑评估：只校验结构完整与来源证据，不固化任何分数阈值。
    public static func conservativeAssess(_ input: TreasureAssessInput) -> TreasureAssessment? {
        guard validateCandidate(input.candidate, against: input.fragments) else { return nil }
        guard !input.strategyVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return TreasureAssessment(
            allowSave: true,
            suggestedPolicy: RecallPolicy.strictest(input.userLimit, input.candidate.quoteLimit),
            riskReasons: [],
            evidenceTurnIDs: input.candidate.sourceTurnIDs,
            strategyVersion: input.strategyVersion,
            score: nil
        )
    }

    public static func evaluateCollection(
        batch: TreasureCollectionBatch,
        guardReader: @Sendable () async -> TreasureCollectionGuardState,
        capabilities: TreasureCapabilities
    ) async -> TreasureHostCollectionResult {
        var stages: [TreasureCollectionStage] = []
        var extractCallCount = 0

        stages.append(.initialGuard)
        if Task.isCancelled {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .cancelled)
        }
        let initialGuard = await guardReader()
        if Task.isCancelled {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .cancelled)
        }
        if let failure = checkGuard(initialGuard, expected: batch.versionStamp) {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: failure)
        }
        guard validateBatchInput(batch), capabilities.strategyVersion == batch.versionStamp.strategyVersion else {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .invalidBatchInput)
        }
        var strictestUserLimit = initialGuard.userLimit

        stages.append(.trigger)
        let triggerInput = TreasureTriggerInput(
            batchID: batch.batchID,
            sessionID: batch.sessionID,
            versionStamp: batch.versionStamp,
            fragments: batch.fragments.map {
                TreasureTurnFragment(sessionID: $0.sessionID, turnID: $0.turnID, turnNumber: $0.turnNumber,
                                     userFinalText: "", recordedAt: $0.recordedAt)
            },
            isFeatureEnabled: initialGuard.isFeatureEnabled
        )
        let decision = await capabilities.trigger(triggerInput)
        if Task.isCancelled {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .cancelled)
        }
        let afterTriggerGuard = await guardReader()
        if Task.isCancelled {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .cancelled)
        }
        if let failure = checkGuard(afterTriggerGuard, expected: batch.versionStamp) {
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: failure)
        }
        strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, afterTriggerGuard.userLimit)

        let candidates: [TreasureCandidate]
        switch decision {
        case .skip:
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .triggerSkipped)
        case .unavailable:
            return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .triggerUnavailable)
        case .inline(let inlineCandidates):
            candidates = inlineCandidates
        case .inspect:
            stages.append(.beforeExtractGuard)
            let beforeExtractGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: .cancelled)
            }
            if let failure = checkGuard(beforeExtractGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: 0, stages: stages, rejectionReason: failure)
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, beforeExtractGuard.userLimit)
            stages.append(.extract)
            extractCallCount += 1
            let extractInput = TreasureExtractInput(
                batchID: batch.batchID,
                sessionID: batch.sessionID,
                versionStamp: batch.versionStamp,
                fragments: batch.fragments
            )
            candidates = await capabilities.extract(extractInput)
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            let afterExtractGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            if let failure = checkGuard(afterExtractGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: failure)
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, afterExtractGuard.userLimit)
        }

        stages.append(.candidateValidation)
        guard !candidates.isEmpty else {
            return TreasureHostCollectionResult(
                drafts: [],
                extractCallCount: extractCallCount,
                stages: stages,
                rejectionReason: .noCandidates
            )
        }

        let validCandidates = candidates.filter {
            validateCandidate($0, against: batch.fragments, expectedSessionID: batch.sessionID)
        }
        guard !validCandidates.isEmpty else {
            return TreasureHostCollectionResult(
                drafts: [],
                extractCallCount: extractCallCount,
                stages: stages,
                rejectionReason: .invalidCandidate
            )
        }

        var drafts: [TreasureCommitDraft] = []
        var lastRejection: TreasureCollectionRejectionReason?

        for candidate in validCandidates {
            stages.append(.beforeAssessGuard)
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            let beforeAssessGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            if let failure = checkGuard(beforeAssessGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: failure)
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, beforeAssessGuard.userLimit)

            stages.append(.assess)
            let assessInput = TreasureAssessInput(
                candidate: candidate,
                fragments: batch.fragments,
                strategyVersion: capabilities.strategyVersion,
                userLimit: strictestUserLimit
            )
            let assessment = await capabilities.assess(assessInput)
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            let afterAssessGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            if let failure = checkGuard(afterAssessGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: failure)
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, afterAssessGuard.userLimit)

            stages.append(.assessmentValidation)
            guard let assessment, assessment.strategyVersion == capabilities.strategyVersion,
                  validateAssessment(assessment, for: candidate) else {
                lastRejection = .assessmentRejected
                continue
            }

            stages.append(.beforeCommitGuard)
            let beforeCommitGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: .cancelled)
            }
            if let failure = checkGuard(beforeCommitGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(drafts: [], extractCallCount: extractCallCount, stages: stages, rejectionReason: failure)
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, beforeCommitGuard.userLimit)

            let effectivePolicy = RecallPolicy.strictest(
                strictestUserLimit,
                assessment.suggestedPolicy
            )
            guard effectivePolicy != .disabled else {
                lastRejection = .effectivePolicyDisabled
                continue
            }

            drafts.append(
                TreasureCommitDraft(
                    candidate: candidate,
                    effectivePolicy: effectivePolicy,
                    assessmentStrategyVersion: assessment.strategyVersion,
                    expectedLibraryVersion: beforeCommitGuard.versionStamp.libraryVersion
                )
            )
        }

        if !drafts.isEmpty {
            if Task.isCancelled {
                return TreasureHostCollectionResult(
                    drafts: [],
                    extractCallCount: extractCallCount,
                    stages: stages,
                    rejectionReason: .cancelled
                )
            }
            let finalGuard = await guardReader()
            if Task.isCancelled {
                return TreasureHostCollectionResult(
                    drafts: [],
                    extractCallCount: extractCallCount,
                    stages: stages,
                    rejectionReason: .cancelled
                )
            }
            if let failure = checkGuard(finalGuard, expected: batch.versionStamp) {
                return TreasureHostCollectionResult(
                    drafts: [],
                    extractCallCount: extractCallCount,
                    stages: stages,
                    rejectionReason: failure
                )
            }
            strictestUserLimit = RecallPolicy.strictest(strictestUserLimit, finalGuard.userLimit)
            let tightenedDrafts: [TreasureCommitDraft] = drafts.compactMap { draft in
                let finalPolicy = RecallPolicy.strictest(draft.effectivePolicy, strictestUserLimit)
                guard finalPolicy != .disabled else { return nil }
                return TreasureCommitDraft(
                    candidate: draft.candidate,
                    effectivePolicy: finalPolicy,
                    assessmentStrategyVersion: draft.assessmentStrategyVersion,
                    expectedLibraryVersion: finalGuard.versionStamp.libraryVersion
                )
            }
            guard !tightenedDrafts.isEmpty else {
                return TreasureHostCollectionResult(
                    drafts: [],
                    extractCallCount: extractCallCount,
                    stages: stages,
                    rejectionReason: .effectivePolicyDisabled
                )
            }
            stages.append(.readyToCommit)
            return TreasureHostCollectionResult(
                drafts: tightenedDrafts,
                extractCallCount: extractCallCount,
                stages: stages,
                rejectionReason: nil
            )
        }

        return TreasureHostCollectionResult(
            drafts: [],
            extractCallCount: extractCallCount,
            stages: stages,
            rejectionReason: lastRejection ?? .assessmentRejected
        )
    }

    public static func evaluateRecall(
        request: TreasureRecallRequest,
        snapshotReader: @Sendable (TreasureRecallCheckpoint) async -> TreasureRecallSnapshotState,
        capabilities: TreasureCapabilities
    ) async -> TreasureHostRecallResult {
        if Task.isCancelled {
            return TreasureHostRecallResult(decision: .discarded, allowedKeys: [])
        }
        let initialState = await snapshotReader(.initial)
        if Task.isCancelled {
            return TreasureHostRecallResult(decision: .discarded, allowedKeys: [])
        }
        let fallbackDecision: TreasureRecallDecision = switch request {
        case .ordinary: .fresh
        case .named, .userShared: .noMatch
        }

        guard initialState.isFeatureEnabled else {
            return TreasureHostRecallResult(decision: fallbackDecision, allowedKeys: [])
        }

        let now = capabilities.clock.now
        let allowedCandidates = filterAllowedCandidates(
            request: request,
            snapshot: initialState.snapshot,
            strategyVersion: initialState.strategyVersion,
            now: now
        )
        let allowedKeys = allowedCandidates.map { TreasureCandidateKey(id: $0.id, revision: $0.revision) }
        let allowedKeySet = Set(allowedKeys)
        let adaptationAllowedKeys = allowedCandidates
            .filter { isAdaptationAuthorized(for: $0, in: initialState) }
            .map { TreasureCandidateKey(id: $0.id, revision: $0.revision) }
        let adaptationAllowedKeySet = Set(adaptationAllowedKeys)

        guard !allowedCandidates.isEmpty else {
            return TreasureHostRecallResult(decision: fallbackDecision, allowedKeys: [])
        }

        let projectedCandidates = allowedCandidates.map { item in
            let key = TreasureCandidateKey(id: item.id, revision: item.revision)
            return TreasureSelectableCandidate(
                key: key,
                kind: item.kind,
                isExplicitlyUserOriginal: item.isExplicitlyUserOriginal,
                recallPolicy: item.recallPolicy,
                allowAdaptation: adaptationAllowedKeySet.contains(key),
                createdAt: item.createdAt,
                lastUsedAt: item.lastUsedAt,
                derivedTier: item.derivedTier,
                isUserLiked: item.isUserLiked
            )
        }
        let projectedDeliveries = projectRelevantDeliveries(
            in: initialState.snapshot.deliveries,
            for: request
        )

        let selectInput = TreasureSelectInput(
            request: request,
            allowedCandidates: projectedCandidates,
            allowedKeys: allowedKeys,
            recentDeliveries: projectedDeliveries,
            now: now,
            bucketSample: capabilities.nextBucketSample(),
            selectionSample: capabilities.nextSelectionSample(),
            libraryVersion: initialState.snapshot.libraryVersion
        )
        let proposal = await capabilities.select(selectInput)
        if Task.isCancelled {
            return TreasureHostRecallResult(decision: .discarded, allowedKeys: allowedKeys)
        }

        var rejectedUnauthorized = false
        let validatedDecision: TreasureRecallDecision
        switch proposal {
        case .fresh:
            validatedDecision = .fresh
        case .noMatch:
            validatedDecision = .noMatch
        case .replay(let key):
            if allowedKeySet.contains(key) {
                validatedDecision = .replay(key)
            } else {
                rejectedUnauthorized = true
                validatedDecision = fallbackDecision
            }
        case .adaptation(let key):
            if adaptationAllowedKeySet.contains(key) {
                validatedDecision = .adaptation(key)
            } else {
                rejectedUnauthorized = true
                validatedDecision = fallbackDecision
            }
        case .clarify(let keys):
            if case .ordinary = request {
                rejectedUnauthorized = true
                validatedDecision = fallbackDecision
            } else {
                let uniqueKeys = Set(keys)
                if !keys.isEmpty,
                   keys.count <= 2,
                   uniqueKeys.count == keys.count,
                   keys.allSatisfy({ allowedKeySet.contains($0) }) {
                    validatedDecision = .clarify(keys)
                } else {
                    rejectedUnauthorized = true
                    validatedDecision = fallbackDecision
                }
            }
        }

        if case .replay(let key) = validatedDecision {
            guard await verifyCheckpoint(.beforeExpression, key: key, usage: .replay, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader),
                  await verifyCheckpoint(.beforePlay, key: key, usage: .replay, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader)
            else {
                return TreasureHostRecallResult(decision: .discarded, allowedKeys: allowedKeys, rejectedUnauthorizedProposal: rejectedUnauthorized)
            }
        } else if case .adaptation(let key) = validatedDecision {
            guard await verifyCheckpoint(.beforeExpression, key: key, usage: .adaptation, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader),
                  await verifyCheckpoint(.beforePlay, key: key, usage: .adaptation, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader)
            else {
                return TreasureHostRecallResult(decision: .discarded, allowedKeys: allowedKeys, rejectedUnauthorizedProposal: rejectedUnauthorized)
            }
        } else if case .clarify(let keys) = validatedDecision {
            guard await verifyClarifyCheckpoint(.beforeExpression, keys: keys, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader),
                  await verifyClarifyCheckpoint(.beforePlay, keys: keys, initial: initialState, request: request, clock: capabilities.clock, snapshotReader: snapshotReader)
            else {
                return TreasureHostRecallResult(decision: .discarded, allowedKeys: allowedKeys, rejectedUnauthorizedProposal: rejectedUnauthorized)
            }
        }

        return TreasureHostRecallResult(
            decision: validatedDecision,
            allowedKeys: allowedKeys,
            rejectedUnauthorizedProposal: rejectedUnauthorized
        )
    }

    public static func validateBatchInput(_ batch: TreasureCollectionBatch) -> Bool {
        guard batch.versionStamp.sessionOrBatchID == batch.batchID else { return false }
        guard !batch.versionStamp.strategyVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !batch.fragments.isEmpty else { return false }
        var seenTurnIDs: Set<UUID> = []
        // 短对话也会有许多轮。调用方按本批预算截取，此处只守所有配置共用的硬上限。
        guard batch.fragments.reduce(0, { $0 + $1.userFinalText.count }) <= MemoryBatchLimit.range.upperBound
        else { return false }
        for (index, fragment) in batch.fragments.enumerated() {
            guard fragment.turnNumber == index + 1 else { return false }
            guard fragment.sessionID == batch.sessionID else { return false }
            guard seenTurnIDs.insert(fragment.turnID).inserted else { return false }
            guard !fragment.userFinalText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        return true
    }

    public static func validateCandidate(
        _ candidate: TreasureCandidate,
        against fragments: [TreasureTurnFragment],
        expectedSessionID: UUID? = nil
    ) -> Bool {
        let trimmedTitle = candidate.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = candidate.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExcerpt = candidate.sourceExcerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = candidate.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedBody.isEmpty, !trimmedExcerpt.isEmpty else { return false }
        if candidate.kind.requiresAnswer {
            guard let trimmedAnswer, !trimmedAnswer.isEmpty else { return false }
        }
        guard !candidate.sourceTurnIDs.isEmpty else { return false }

        var fragmentByID: [UUID: TreasureTurnFragment] = [:]
        for fragment in fragments where fragmentByID[fragment.turnID] == nil {
            fragmentByID[fragment.turnID] = fragment
        }
        let ids = candidate.sourceTurnIDs
        let referencedFragments = ids.compactMap { fragmentByID[$0] }
        guard Set(ids).count == ids.count, referencedFragments.count == ids.count,
              zip(referencedFragments, referencedFragments.dropFirst()).allSatisfy({ $0.turnNumber < $1.turnNumber })
        else { return false }

        let sessionIDs = Set(referencedFragments.map(\.sessionID))
        guard sessionIDs.count == 1 else { return false }
        if let expectedSessionID, sessionIDs.first != expectedSessionID {
            return false
        }

        if !candidate.quotes.isEmpty {
            return TreasureQuote.validate(candidate, fragments: referencedFragments)
        }
        let normalizedCombinedUserText = TreasureStructureKey.normalize(
            referencedFragments
                .map(\.userFinalText)
                .joined()
        )
        if let hint = candidate.hint {
            guard !hint.isEmpty else { return false }
            if candidate.requiresWholeTurnHint {
                guard referencedFragments.contains(where: { $0.userFinalText.utf8.elementsEqual(hint.utf8) }) else { return false }
            } else if !normalizedCombinedUserText.contains(hint) { return false }
        }
        if candidate.isExplicitlyUserOriginal && TreasureWorkPrefix(normalizedCombinedUserText)?.originalClaim != true { return false }
        let normalizedExcerpt = TreasureStructureKey.normalize(trimmedExcerpt)
        guard !normalizedExcerpt.isEmpty, normalizedCombinedUserText.contains(normalizedExcerpt) else {
            return false
        }
        let normalizedBody = TreasureStructureKey.normalize(trimmedBody)
        guard !normalizedBody.isEmpty,
              normalizedCombinedUserText.contains(normalizedBody),
              normalizedExcerpt.contains(normalizedBody)
        else {
            return false
        }
        if let trimmedAnswer, !trimmedAnswer.isEmpty {
            let normalizedAnswer = TreasureStructureKey.normalize(trimmedAnswer)
            guard !normalizedAnswer.isEmpty,
                  normalizedCombinedUserText.contains(normalizedAnswer),
                  normalizedExcerpt.contains(normalizedAnswer)
            else {
                return false
            }
        }
        return true
    }

    public static func validateAssessment(
        _ assessment: TreasureAssessment,
        for candidate: TreasureCandidate
    ) -> Bool {
        guard assessment.allowSave else { return false }
        guard assessment.riskReasons.isEmpty else { return false }
        guard !assessment.strategyVersion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        guard !assessment.evidenceTurnIDs.isEmpty else { return false }
        guard assessment.evidenceTurnIDs == candidate.sourceTurnIDs else { return false }
        if let score = assessment.score {
            guard score.isFinite && (0.0...1.0).contains(score) else { return false }
        }
        return true
    }

    public static func filterAllowedCandidates(
        request: TreasureRecallRequest,
        snapshot: TreasureSnapshot,
        strategyVersion: String,
        now: Date
    ) -> [TreasureItemSnapshot] {
        switch request {
        case .ordinary(let kind, let forceFresh):
            guard !forceFresh else { return [] }
            let recentSameKindIDs = recentDeliverySourceIDs(in: snapshot.deliveries, kind: kind, limit: 2)
            return snapshot.items.filter { item in
                guard item.kind == kind else { return false }
                guard item.isEligibleForAutomaticRecall(currentStrategyVersion: strategyVersion) else { return false }
                let cooldownAnchor = max(item.createdAt, item.lastUsedAt ?? .distantPast)
                if now.timeIntervalSince(cooldownAnchor) < automaticRecallCooldownSeconds {
                    return false
                }
                if recentSameKindIDs.contains(item.id) {
                    return false
                }
                return true
            }
        case .named(let treasureID):
            return snapshot.items.filter { item in
                item.id == treasureID
                    && item.recallPolicy != .disabled
                    && item.hasValidSourceEvidence
            }
        case .userShared(let kind):
            return snapshot.items.filter { item in
                (kind == nil || item.kind == kind)
                    && item.recallPolicy != .disabled
                    && item.hasValidSourceEvidence
            }
        }
    }

    private static func recentDeliverySourceIDs(
        in deliveries: [TreasureDeliverySnapshot],
        kind: TreasureKind,
        limit: Int
    ) -> Set<UUID> {
        let recent = deliveries
            .filter { $0.kind == kind }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                return lhs.playID.uuidString < rhs.playID.uuidString
            }
            .prefix(limit)
        var excluded: Set<UUID> = []
        for delivery in recent {
            if let primary = delivery.primaryTreasureID {
                excluded.insert(primary)
            }
            for ref in delivery.sourceRefs {
                excluded.insert(ref.treasureID)
            }
        }
        return excluded
    }

    private static func checkGuard(
        _ state: TreasureCollectionGuardState,
        expected: TreasureVersionStamp
    ) -> TreasureCollectionRejectionReason? {
        if !state.isFeatureEnabled { return .disabled }
        if state.isRefused { return .refused }
        if state.isWithdrawn { return .withdrawn }
        if state.versionStamp != expected { return .staleVersion }
        if state.userLimit == .disabled { return .effectivePolicyDisabled }
        return nil
    }

    private enum RecallUsage {
        case replay
        case adaptation
    }

    private static func isAdaptationAuthorized(
        for item: TreasureItemSnapshot,
        in state: TreasureRecallSnapshotState
    ) -> Bool {
        guard state.isAdaptationAllowed,
              item.recallPolicy == .automatic
        else {
            return false
        }
        return !item.isExplicitlyUserOriginal || state.authorizedAdaptationIDs.contains(item.id)
    }

    private static func projectRelevantDeliveries(
        in deliveries: [TreasureDeliverySnapshot],
        for request: TreasureRecallRequest
    ) -> [TreasureRecentDeliverySummary] {
        let relevant: [TreasureDeliverySnapshot] = switch request {
        case .ordinary(let kind, _):
            deliveries.filter { $0.kind == kind }
        case .named(let treasureID):
            deliveries.filter { delivery in
                delivery.primaryTreasureID == treasureID
                    || delivery.sourceRefs.contains { $0.treasureID == treasureID }
            }
        case .userShared(let kind):
            if let kind {
                deliveries.filter { $0.kind == kind }
            } else {
                deliveries
            }
        }
        return relevant
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                return lhs.playID.uuidString < rhs.playID.uuidString
            }
            .prefix(2)
            .map { delivery in
                var seen: Set<UUID> = []
                var sourceIDs: [UUID] = []
                if let primary = delivery.primaryTreasureID, seen.insert(primary).inserted {
                    sourceIDs.append(primary)
                }
                for ref in delivery.sourceRefs where seen.insert(ref.treasureID).inserted {
                    sourceIDs.append(ref.treasureID)
                }
                return TreasureRecentDeliverySummary(
                    playID: delivery.playID,
                    kind: delivery.kind,
                    source: delivery.source,
                    sourceTreasureIDs: sourceIDs,
                    startedAt: delivery.startedAt,
                    completed: delivery.completed
                )
            }
    }

    private static func verifyCheckpoint(
        _ checkpoint: TreasureRecallCheckpoint,
        key: TreasureCandidateKey,
        usage: RecallUsage,
        initial: TreasureRecallSnapshotState,
        request: TreasureRecallRequest,
        clock: any MMCore.Clock,
        snapshotReader: @Sendable (TreasureRecallCheckpoint) async -> TreasureRecallSnapshotState
    ) async -> Bool {
        if Task.isCancelled { return false }
        let state = await snapshotReader(checkpoint)
        if Task.isCancelled { return false }
        guard state.isFeatureEnabled,
              state.operationGeneration == initial.operationGeneration,
              state.snapshot.libraryVersion == initial.snapshot.libraryVersion,
              state.strategyVersion == initial.strategyVersion
        else {
            return false
        }
        let allowed = filterAllowedCandidates(
            request: request,
            snapshot: state.snapshot,
            strategyVersion: state.strategyVersion,
            now: clock.now
        )
        guard let matched = allowed.first(where: { $0.id == key.id && $0.revision == key.revision }) else {
            return false
        }
        if usage == .adaptation {
            guard isAdaptationAuthorized(for: matched, in: state) else {
                return false
            }
        }
        return true
    }

    private static func verifyClarifyCheckpoint(
        _ checkpoint: TreasureRecallCheckpoint,
        keys: [TreasureCandidateKey],
        initial: TreasureRecallSnapshotState,
        request: TreasureRecallRequest,
        clock: any MMCore.Clock,
        snapshotReader: @Sendable (TreasureRecallCheckpoint) async -> TreasureRecallSnapshotState
    ) async -> Bool {
        if Task.isCancelled { return false }
        let state = await snapshotReader(checkpoint)
        if Task.isCancelled { return false }
        guard state.isFeatureEnabled,
              state.operationGeneration == initial.operationGeneration,
              state.snapshot.libraryVersion == initial.snapshot.libraryVersion,
              state.strategyVersion == initial.strategyVersion
        else {
            return false
        }
        let allowed = filterAllowedCandidates(
            request: request,
            snapshot: state.snapshot,
            strategyVersion: state.strategyVersion,
            now: clock.now
        )
        let allowedKeySet = Set(allowed.map { TreasureCandidateKey(id: $0.id, revision: $0.revision) })
        return !keys.isEmpty && keys.allSatisfy { allowedKeySet.contains($0) }
    }
}
