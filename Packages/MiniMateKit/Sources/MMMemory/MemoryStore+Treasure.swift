import Foundation
import MMCore
import SwiftData

public enum TreasureStoreError: Error, Sendable, Equatable {
    case versionConflict(expected: Int64, actual: Int64)
    case itemNotFound(UUID)
    case deliveryNotFound(UUID)
    case invalidContent(String)
    case missingSourceAssociation
    case invalidSourceReference(treasureID: UUID, expectedRevision: Int, actualRevision: Int?)
    case duplicatePlayID(UUID)
    case duplicateDeliveryID(UUID)
    case duplicatePreferenceID(UUID)
    case cannotModifyDisabledItemWithoutRestore(UUID)
    case cannotDisableNonFreshDelivery(UUID)
    case cannotDisableExpiredDelivery(UUID)
    case unauthorizedSourceUsage(treasureID: UUID, policy: RecallPolicy, source: TreasureDeliverySource)
}

public struct TreasureSaveRequest: Sendable, Equatable {
    public let id: UUID
    public let kind: TreasureKind
    public let origin: TreasureOrigin
    public let isExplicitlyUserOriginal: Bool
    public let title: String
    public let body: String
    public let answer: String?
    public let hint: String?
    public let recallPolicy: RecallPolicy
    public let sourceSessionID: UUID?
    public let sourceTurnIDs: [UUID]
    public let sourceExcerpt: String
    public let sourceVersion: Int
    public let assessmentStrategyVersion: String
    public let correctionTargetID: UUID?

    public init(
        id: UUID = UUID(),
        kind: TreasureKind,
        origin: TreasureOrigin = .userShared,
        isExplicitlyUserOriginal: Bool = false,
        title: String,
        body: String,
        answer: String? = nil,
        hint: String? = nil,
        recallPolicy: RecallPolicy = .automatic,
        sourceSessionID: UUID? = nil,
        sourceTurnIDs: [UUID],
        sourceExcerpt: String,
        sourceVersion: Int = 1,
        assessmentStrategyVersion: String,
        correctionTargetID: UUID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.origin = origin
        self.isExplicitlyUserOriginal = isExplicitlyUserOriginal
        self.title = title
        self.body = body
        self.answer = answer
        self.hint = hint
        self.recallPolicy = recallPolicy
        self.sourceSessionID = sourceSessionID
        self.sourceTurnIDs = sourceTurnIDs
        self.sourceExcerpt = sourceExcerpt
        self.sourceVersion = sourceVersion
        self.assessmentStrategyVersion = assessmentStrategyVersion
        self.correctionTargetID = correctionTargetID
    }
}

public enum TreasureSaveOutcome: Sendable, Equatable {
    case created(TreasureItemSnapshot, libraryVersion: Int64)
    case deduplicated(TreasureItemSnapshot, libraryVersion: Int64)
    case corrected(TreasureItemSnapshot, libraryVersion: Int64)
}

public struct TreasureDeliveryRequest: Sendable, Equatable {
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

    public init(
        id: UUID = UUID(),
        playID: UUID,
        kind: TreasureKind,
        source: TreasureDeliverySource,
        primaryTreasureID: UUID? = nil,
        sourceRefs: [TreasureSourceRef] = [],
        structureKey: String,
        contentHash: String,
        startedAt: Date,
        completed: Bool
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
    }
}

extension MemoryStore {
    private static let deliveryRetentionSeconds: TimeInterval = 90 * 86_400
    private static let maxSafeShortTitleLength = 40
    private static let libraryStateSingletonKey = "singleton"
    private static let activeInvitationKey = "active"

    private func fetchLibraryState() throws -> TreasureLibraryState? {
        let key = Self.libraryStateSingletonKey
        return try context.fetch(
            FetchDescriptor<TreasureLibraryState>(predicate: #Predicate { $0.key == key })
        ).first
    }

    private func ensureLibraryStateInTransaction() throws -> TreasureLibraryState {
        if let existing = try fetchLibraryState() {
            return existing
        }
        let created = TreasureLibraryState(key: Self.libraryStateSingletonKey, libraryVersion: 0, invitationsAllowed: true)
        context.insert(created)
        return created
    }

    private func clearPendingInvitation(for id: UUID) throws {
        guard let invitation = try fetchActiveInvitation(), invitation.pendingTreasureID == id else { return }
        invitation.pendingTreasureID = nil
        invitation.pendingExpiresAt = nil
        invitation.isConsumed = false
    }

    private func fetchActiveInvitation() throws -> TreasureInvitationRecord? {
        let key = Self.activeInvitationKey
        return try context.fetch(
            FetchDescriptor<TreasureInvitationRecord>(predicate: #Predicate { $0.key == key })
        ).first
    }

    private func checkExpectedVersion(_ expected: Int64?) throws -> Int64 {
        let actual = try fetchLibraryState()?.libraryVersion ?? 0
        if let expected, expected != actual {
            throw TreasureStoreError.versionConflict(expected: expected, actual: actual)
        }
        return actual
    }

    private func findTreasure(_ id: UUID) throws -> TreasureRecord? {
        try context.fetch(
            FetchDescriptor<TreasureRecord>(predicate: #Predicate { $0.id == id })
        ).first
    }

    private func findDelivery(playID: UUID) throws -> TreasureDeliveryRecord? {
        try context.fetch(
            FetchDescriptor<TreasureDeliveryRecord>(predicate: #Predicate { $0.playID == playID })
        ).first
    }

    private func findDelivery(id: UUID) throws -> TreasureDeliveryRecord? {
        try context.fetch(
            FetchDescriptor<TreasureDeliveryRecord>(predicate: #Predicate { $0.id == id })
        ).first
    }

    private func deliverySnapshot(
        _ record: TreasureDeliveryRecord,
        linksByDeliveryID: [UUID: [TreasureSourceRef]]
    ) -> TreasureDeliverySnapshot {
        TreasureDeliverySnapshot(
            id: record.id,
            playID: record.playID,
            kind: TreasureKind(rawValue: record.kindRaw) ?? .joke,
            source: TreasureDeliverySource(rawValue: record.sourceKindRaw) ?? .fresh,
            primaryTreasureID: record.primaryTreasureID,
            sourceRefs: linksByDeliveryID[record.id] ?? [],
            structureKey: record.structureKey,
            contentHash: record.contentHash,
            startedAt: record.startedAt,
            completed: record.completed,
            isDisabledMarker: record.isDisabledMarker,
            safeShortTitle: record.safeShortTitle
        )
    }

    public func treasureLibraryVersion() throws -> Int64 {
        try fetchLibraryState()?.libraryVersion ?? 0
    }

    public func treasureSnapshot() throws -> TreasureSnapshot {
        let state = try fetchLibraryState()
        let libraryVersion = state?.libraryVersion ?? 0
        let invitationsAllowed = state?.invitationsAllowed ?? true

        let items = try context.fetch(FetchDescriptor<TreasureRecord>())
            .map(\.snapshot)
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            }

        let allLinks = try context.fetch(FetchDescriptor<TreasureDeliverySourceLink>())
        var linksByDeliveryID: [UUID: [TreasureSourceRef]] = [:]
        for link in allLinks {
            linksByDeliveryID[link.deliveryID, default: []].append(
                TreasureSourceRef(treasureID: link.treasureID, revision: link.treasureRevision)
            )
        }
        for (deliveryID, refs) in linksByDeliveryID {
            linksByDeliveryID[deliveryID] = refs.sorted { lhs, rhs in
                if lhs.treasureID.uuidString != rhs.treasureID.uuidString {
                    return lhs.treasureID.uuidString < rhs.treasureID.uuidString
                }
                return lhs.revision < rhs.revision
            }
        }

        let deliveries = try context.fetch(FetchDescriptor<TreasureDeliveryRecord>())
            .map { deliverySnapshot($0, linksByDeliveryID: linksByDeliveryID) }
            .sorted { lhs, rhs in
                if lhs.startedAt != rhs.startedAt { return lhs.startedAt > rhs.startedAt }
                return lhs.playID.uuidString < rhs.playID.uuidString
            }

        let preferences = try context.fetch(FetchDescriptor<TreasurePreferenceRecord>())
            .map(\.snapshot)
            .sorted { $0.scopeKey < $1.scopeKey }

        let invitationRecord = try fetchActiveInvitation()
        let invitationState = TreasureInvitationStateSnapshot(
            isAllowed: invitationsAllowed,
            lastSpokenAt: invitationRecord?.lastSpokenAt,
            lastSpokenLocalDay: invitationRecord?.lastSpokenLocalDay,
            pendingTreasureID: invitationRecord?.pendingTreasureID,
            pendingExpiresAt: invitationRecord?.pendingExpiresAt,
            isConsumed: invitationRecord?.isConsumed ?? false
        )

        return TreasureSnapshot(
            libraryVersion: libraryVersion,
            items: items,
            deliveries: deliveries,
            preferences: preferences,
            invitationState: invitationState
        )
    }

    public func treasureTableCounts() throws -> TreasureTableCounts {
        let treasures = try context.fetchCount(FetchDescriptor<TreasureRecord>())
        let allDeliveries = try context.fetch(FetchDescriptor<TreasureDeliveryRecord>())
        let disabledMarkers = allDeliveries.filter(\.isDisabledMarker).count
        let regularDeliveries = allDeliveries.count - disabledMarkers
        let preferences = try context.fetchCount(FetchDescriptor<TreasurePreferenceRecord>())
        let invitation = try fetchActiveInvitation()
        let pendingInvitations = (invitation?.pendingTreasureID != nil && invitation?.isConsumed == false) ? 1 : 0
        return TreasureTableCounts(
            treasures: treasures,
            deliveries: regularDeliveries,
            disabledFreshMarkers: disabledMarkers,
            preferences: preferences,
            pendingInvitations: pendingInvitations
        )
    }

    public func saveTreasure(
        _ request: TreasureSaveRequest,
        expectedLibraryVersion: Int64?,
        at now: Date
    ) throws -> TreasureSaveOutcome {
        try saveTreasure(request, expectedLibraryVersion: expectedLibraryVersion, at: now, authorization: nil)
    }

    public func saveAuthorizedTreasure(_ authorization: TreasureAuthorizedSave, at now: Date) throws -> TreasureSaveReceipt {
        let evidence = authorization.evidence
        let draft = authorization.draft
        let candidate = draft.candidate
        guard evidence.library == draft.expectedLibraryVersion,
              evidence.version == evidence.fragments.count,
              candidate.sourceTurnIDs == evidence.fragments.map(\.turnID),
              TreasurePolicyHost.validateCandidate(candidate, against: evidence.fragments, expectedSessionID: evidence.session)
        else { throw TreasureStoreError.missingSourceAssociation }
        let edit = authorization.amendment
        let newLine = edit?.seal.fragments.first
        if let edit {
            guard edit.seal.isCurrent, edit.seal.session == evidence.session,
                  edit.seal.generation == evidence.generation, edit.seal.fragments.count == 1,
                  let newLine, !candidate.sourceTurnIDs.contains(newLine.turnID),
                  candidate.kind.requiresAnswer, edit.answer != candidate.answer, !edit.answer.isEmpty,
                  newLine.userFinalText.contains(edit.answer) else { throw TreasureStoreError.missingSourceAssociation }
        }
        let appendOnly = edit?.receipt != nil
        let ids = (appendOnly ? [] : candidate.sourceTurnIDs) + (newLine.map { [$0.turnID] } ?? [])
        let excerpt = (appendOnly ? "" : candidate.sourceExcerpt) +
            (newLine.map { (appendOnly ? "" : "\n") + $0.userFinalText } ?? "")
        let request = TreasureSaveRequest(kind: candidate.kind,
            isExplicitlyUserOriginal: candidate.isExplicitlyUserOriginal, title: candidate.title, body: candidate.body,
            answer: edit?.answer ?? candidate.answer, hint: candidate.hint, recallPolicy: draft.effectivePolicy,
            sourceSessionID: evidence.session, sourceTurnIDs: ids,
            sourceExcerpt: excerpt, sourceVersion: ids.count,
            assessmentStrategyVersion: draft.assessmentStrategyVersion)
        let result = try saveTreasure(request, expectedLibraryVersion: edit?.seal.library ?? evidence.library, at: now, authorization: authorization)
        switch result {
        case .created(let item, let library):
            return .init(id: item.id, revision: item.revision, library: library, created: true, corrected: false, storedKind: item.kind)
        case .corrected(let item, let library):
            // Only a verified amendment of this session's unique creation
            // inherits withdrawal authority. A retelling never does.
            return .init(id: item.id, revision: item.revision, library: library,
                         created: edit?.receipt?.created == true, corrected: true, storedKind: item.kind)
        case .deduplicated(let item, let library):
            return .init(id: item.id, revision: item.revision, library: library, created: false, corrected: false, storedKind: item.kind)
        }
    }

    func saveFinalTreasures(_ writes: [TreasureFinalCollection.Write], at now: Date) throws -> (created: [TreasureItemSnapshot], disabled: Bool, version: Int64) {
        guard let first = writes.first else { throw TreasureStoreError.missingSourceAssociation }
        let original = try treasureLibraryVersion()
        guard permitsCollectionAdvance(from: first.draft.expectedLibraryVersion, to: original) else {
            throw TreasureStoreError.missingSourceAssociation
        }
        var created: [TreasureItemSnapshot] = []
        var disabled = false
        try write(validateBeforeSave: {
            guard first.valid(original + Int64(writes.count)) else { throw TreasureStoreError.missingSourceAssociation }
        }) {
            // X has proved disjoint ordered ranges across the entire batch. Only its
            // own new siblings can share a source turn without a historical collision.
            var siblings = Set<UUID>()
            for (index, proposal) in writes.enumerated() {
                guard proposal.batch.versionStamp == first.batch.versionStamp,
                      proposal.batch.sessionID == first.batch.sessionID else { throw TreasureStoreError.missingSourceAssociation }
                let result = try applyFinalTreasure(proposal, expected: original + Int64(index), at: now, siblings: siblings)
                switch result {
                case .created(let item, _):
                    try linkEvent(proposal, item: item)
                    if !proposal.draft.candidate.quotes.isEmpty { siblings.insert(item.id) }
                    created.append(item)
                case .deduplicated(let item, _):
                    try linkEvent(proposal, item: item)
                    if item.recallPolicy == .disabled { disabled = true }
                case .corrected: throw TreasureStoreError.missingSourceAssociation
                }
            }
        }
        // 连续切批时上一批可能在新批开始后才提交。只认可纯新增，不跨过去重收紧或修改。
        if created.count == writes.count {
            confirmCollectionSafeWrite(from: original, to: original + Int64(writes.count))
        }
        onFinalTreasureChange?(created.count != writes.count)
        return (created, disabled, original + Int64(writes.count))
    }

    private func matchesSource(_ record: TreasureRecord, _ item: TreasureItemSnapshot) -> Bool {
        record.id == item.id && record.revision == item.revision && record.kindRaw == item.kind.rawValue &&
            record.originRaw == item.origin.rawValue && record.sourceVersion == item.sourceVersion &&
            record.sourceSessionID == item.sourceSessionID && record.sourceTurnIDs == item.sourceTurnIDs &&
            record.sourceExcerpt == item.sourceExcerpt && record.assessmentStrategyVersion == item.assessmentStrategyVersion &&
            record.recallPolicyRaw == item.recallPolicy.rawValue && record.body == item.body && record.answer == item.answer
    }

    func canDerive(_ item: TreasureItemSnapshot) -> Bool {
        guard item.kind != .riddle, item.recallPolicy != .disabled, item.hasValidSourceEvidence,
              let record = try? findTreasure(item.id) else { return false }
        return record.lookupSubject == nil && record.gag == nil && matchesSource(record, item)
    }

    func saveDerived(_ fields: TreasureDerivation.Fields, for item: TreasureItemSnapshot,
                     valid: @escaping @MainActor () -> Bool) throws -> Bool {
        guard valid(), canDerive(item), let record = try findTreasure(item.id) else { return false }
        try write(validateBeforeSave: {
            guard valid(), self.matchesSource(record, item) else { throw CancellationError() }
        }) {
            record.lookupSubject = fields.subject
            record.gag = fields.gag
        }
        onFinalTreasureChange?(fields.gag != nil)
        return true
    }

    private func applyFinalTreasure(_ write: TreasureFinalCollection.Write, expected: Int64,
                                    at now: Date, siblings: Set<UUID>) throws -> TreasureSaveOutcome {
        let draft = write.draft
        let batch = write.batch
        let candidate = draft.candidate
        guard draft.expectedLibraryVersion == batch.versionStamp.libraryVersion,
              draft.assessmentStrategyVersion == batch.versionStamp.strategyVersion,
              candidate.sourceTurnIDs == batch.fragments.map(\.turnID),
              !candidate.quotes.isEmpty || candidate.sourceExcerpt == batch.fragments.map(\.userFinalText).joined(),
              TreasurePolicyHost.validateCandidate(candidate, against: batch.fragments, expectedSessionID: batch.sessionID)
        else { throw TreasureStoreError.missingSourceAssociation }
        let request = TreasureSaveRequest(kind: candidate.kind, isExplicitlyUserOriginal: false,
            title: candidate.title, body: candidate.body, answer: candidate.answer, hint: candidate.hint,
            recallPolicy: candidate.disableOnSave ? .disabled : draft.effectivePolicy, sourceSessionID: batch.sessionID,
            sourceTurnIDs: candidate.sourceTurnIDs, sourceExcerpt: candidate.sourceExcerpt,
            sourceVersion: batch.fragments.count, assessmentStrategyVersion: draft.assessmentStrategyVersion)
        return try saveTreasure(request, expectedLibraryVersion: expected, at: now, authorization: nil, final: write, siblings: siblings)
    }

    private func saveTreasure(_ request: TreasureSaveRequest, expectedLibraryVersion: Int64?, at now: Date,
                              authorization: TreasureAuthorizedSave?,
                              final: TreasureFinalCollection.Write? = nil, siblings: Set<UUID> = []) throws -> TreasureSaveOutcome {
        let trimmedTitle = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = request.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = request.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHint = request.hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedExcerpt = request.sourceExcerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedStrategy = request.assessmentStrategyVersion.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmedTitle.isEmpty, !trimmedBody.isEmpty else {
            throw TreasureStoreError.invalidContent("Title and body must be non-empty.")
        }
        if request.kind.requiresAnswer {
            guard let trimmedAnswer, !trimmedAnswer.isEmpty else {
                throw TreasureStoreError.invalidContent("Riddle and brain teaser require an answer.")
            }
        }
        guard !request.sourceTurnIDs.isEmpty, !trimmedExcerpt.isEmpty else {
            throw TreasureStoreError.invalidContent("Valid source turn IDs and excerpt are required.")
        }
        guard !trimmedStrategy.isEmpty else {
            throw TreasureStoreError.invalidContent("Assessment strategy version must be non-empty.")
        }

        let structureKey = TreasureStructureKey.makeKey(
            kind: request.kind,
            title: trimmedTitle,
            body: trimmedBody,
            answer: trimmedAnswer
        )

        var outcome: TreasureSaveOutcome?
        func apply() throws {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            let state = try ensureLibraryStateInTransaction()

            var effectivePolicy = request.recallPolicy
            var correction = request.correctionTargetID
            let records = try context.fetch(FetchDescriptor<TreasureRecord>())
            func compact(_ text: String) -> String {
                TreasureStructureKey.normalize(text).filter { !$0.isWhitespace && !"，。？！、：；,.?!:;“”‘’".contains($0) }
            }
            func content(_ text: String) -> String {
                TreasureWorkPrefix.withoutSpeechTail(compact(text), control: false)
            }
            func bodyKey(_ text: String, excerpt: String) -> String {
                guard request.kind == .story else { return content(text) }
                return TreasureWorkPrefix.storyIdentity(body: compact(text), source: compact(excerpt))
            }
            if let final {
                guard let expectedLibraryVersion, final.valid(expectedLibraryVersion), correction == nil, authorization == nil else {
                    throw TreasureStoreError.missingSourceAssociation
                }
            }
            let incomingBody = final == nil ? bodyKey(trimmedBody, excerpt: trimmedExcerpt) : trimmedBody
            // A previous whole-turn final may include introductory words omitted by X.
            // Only the complete, ordered originals of the cited turns count as evidence.
            let originalTurns = final.flatMap { write in
                write.draft.candidate.quotes.isEmpty ? nil : compact(write.batch.fragments.map(\.userFinalText).joined())
            }
            func sameWholeSource(_ item: TreasureRecord) -> Bool {
                guard let originalTurns, !originalTurns.isEmpty else { return false }
                return compact(item.sourceExcerpt) == originalTurns
            }
            let sameQuestion = records.filter { item in
                if final != nil {
                    return sameWholeSource(item) || compact(item.body) == compact(incomingBody) ||
                        compact(item.sourceExcerpt) == compact(trimmedExcerpt) ||
                        (!siblings.contains(item.id) && item.sourceSessionID == request.sourceSessionID &&
                         !Set(item.sourceTurnIDs).isDisjoint(with: request.sourceTurnIDs))
                }
                guard let kind = TreasureKind(rawValue: item.kindRaw),
                      kind == request.kind || (kind.requiresAnswer && request.kind.requiresAnswer) else { return false }
                return bodyKey(item.body, excerpt: item.sourceExcerpt) == incomingBody
            }
            if let authorization {
                guard authorization.evidence.isCurrent, let limit = authorization.currentLimit(), limit != .disabled else {
                    throw TreasureStoreError.missingSourceAssociation
                }
                effectivePolicy = .strictest(effectivePolicy, .strictest(authorization.evidence.limit, limit))
                if let existing = records.first(where: {
                    $0.sourceSessionID == request.sourceSessionID && $0.sourceVersion == request.sourceVersion &&
                    $0.sourceTurnIDs == request.sourceTurnIDs
                }) {
                    outcome = .deduplicated(existing.snapshot, libraryVersion: state.libraryVersion)
                    return
                }
                if let edit = authorization.amendment {
                    guard edit.seal.isCurrent, edit.seal.limit != .disabled else {
                        throw TreasureStoreError.missingSourceAssociation
                    }
                    effectivePolicy = .strictest(effectivePolicy, edit.seal.limit)
                    if let target = edit.receipt {
                        let original = authorization.draft.candidate
                        guard target.created, target.library == state.libraryVersion, sameQuestion.count == 1,
                              let item = sameQuestion.first, item.id == target.id, item.revision == target.revision,
                              item.kindRaw == original.kind.rawValue,
                              item.sourceSessionID == request.sourceSessionID, item.sourceTurnIDs == original.sourceTurnIDs,
                              item.sourceExcerpt == original.sourceExcerpt, item.answer == original.answer,
                              item.body == original.body, item.recallPolicyRaw != RecallPolicy.disabled.rawValue else {
                            throw TreasureStoreError.missingSourceAssociation
                        }
                        correction = item.id
                    } else if !sameQuestion.isEmpty || edit.seal.library != authorization.evidence.library {
                        throw TreasureStoreError.missingSourceAssociation
                    }
                } else if trimmedExcerpt.hasPrefix("更正") {
                    guard request.kind.requiresAnswer, sameQuestion.count == 1, let item = sameQuestion.first,
                          item.sourceSessionID == request.sourceSessionID, item.answer != trimmedAnswer,
                          Set(item.sourceTurnIDs).isDisjoint(with: request.sourceTurnIDs)
                    else { throw TreasureStoreError.missingSourceAssociation }
                    correction = item.id
                }
            }

            if let targetID = correction {
                guard let existing = try findTreasure(targetID) else {
                    throw TreasureStoreError.itemNotFound(targetID)
                }
                let previousAnswer = existing.answer
                existing.kindRaw = request.kind.rawValue
                existing.title = trimmedTitle
                existing.body = trimmedBody
                existing.answer = trimmedAnswer
                existing.hint = trimmedHint
                existing.structureKey = structureKey
                try removeTreasureEvents { $0.treasureID == existing.id }
                existing.revision += 1
                existing.lookupSubject = nil
                existing.gag = nil
                existing.lastGagUsedAt = nil
                existing.updatedAt = now
                if authorization != nil {
                    existing.sourceTurnIDs += request.sourceTurnIDs
                    existing.sourceExcerpt += "\n" + trimmedExcerpt
                    existing.sourceVersion += request.sourceVersion
                } else {
                    existing.sourceSessionID = request.sourceSessionID
                    existing.sourceTurnIDs = request.sourceTurnIDs
                    existing.sourceExcerpt = trimmedExcerpt
                    existing.sourceVersion = request.sourceVersion
                }
                existing.assessmentStrategyVersion = trimmedStrategy

                // 绝不因纠正放宽已有策略
                let currentPolicy = RecallPolicy(rawValue: existing.recallPolicyRaw) ?? .explicitOnly
                let nextPolicy = RecallPolicy.strictest(currentPolicy, effectivePolicy)
                if currentPolicy == .disabled && effectivePolicy != .disabled {
                    let prior = existing.policyBeforeDisableRaw.flatMap(RecallPolicy.init(rawValue:)) ?? .explicitOnly
                    existing.policyBeforeDisableRaw = RecallPolicy.strictest(prior, effectivePolicy).rawValue
                } else if nextPolicy == .disabled && currentPolicy != .disabled {
                    existing.policyBeforeDisableRaw = currentPolicy.rawValue
                }
                existing.recallPolicyRaw = nextPolicy.rawValue
                if nextPolicy == .disabled,
                   let invitation = try fetchActiveInvitation(),
                   invitation.pendingTreasureID == targetID {
                    invitation.pendingTreasureID = nil
                    invitation.pendingExpiresAt = nil
                    invitation.isConsumed = false
                }

                if previousAnswer != trimmedAnswer {
                    existing.lastChallengeChallengerRaw = nil
                    existing.lastChallengeGuessedCorrectly = nil
                    existing.lastChallengeRecordedAt = nil
                }

                state.libraryVersion += 1
                outcome = .corrected(existing.snapshot, libraryVersion: state.libraryVersion)
                return
            }

            let disabledByWork = final.map {
                !$0.draft.candidate.quotes.isEmpty && $0.draft.candidate.disableOnSave &&
                    $0.draft.effectivePolicy != .disabled
            } ?? false
            guard effectivePolicy != .disabled || disabledByWork else {
                throw TreasureStoreError.invalidContent("Cannot create a new treasure with disabled recall policy.")
            }

            let duplicates = sameQuestion.filter { item in
                if final != nil {
                    let exactSource = sameWholeSource(item) && item.kindRaw == request.kind.rawValue &&
                        compact(item.body + (item.hint ?? "") + (item.answer ?? "")) == originalTurns &&
                        compact(item.hint ?? "") == compact(trimmedHint ?? "")
                    return (exactSource || compact(item.body) == compact(trimmedBody)) &&
                        compact(item.answer ?? "") == compact(trimmedAnswer ?? "")
                }
                return content(item.answer ?? "") == content(trimmedAnswer ?? "")
            }
            if final != nil, duplicates.count != sameQuestion.count {
                throw TreasureStoreError.missingSourceAssociation
            }
            guard duplicates.count <= 1 else { throw TreasureStoreError.missingSourceAssociation }
            if let duplicate = duplicates.first {
                let prior = RecallPolicy(rawValue: duplicate.recallPolicyRaw) ?? .disabled
                if effectivePolicy == .disabled {
                    if prior != .disabled { duplicate.policyBeforeDisableRaw = prior.rawValue }
                    duplicate.recallPolicyRaw = RecallPolicy.disabled.rawValue
                    try clearPendingInvitation(for: duplicate.id)
                } else if prior == .disabled {
                    let scope = duplicate.policyBeforeDisableRaw.flatMap(RecallPolicy.init(rawValue:)) ?? .explicitOnly
                    duplicate.policyBeforeDisableRaw = RecallPolicy.strictest(scope, effectivePolicy).rawValue
                } else {
                    duplicate.recallPolicyRaw = RecallPolicy.strictest(prior, effectivePolicy).rawValue
                }
                try tightenTreasureEvents(duplicate.id, limit: effectivePolicy)
                duplicate.updatedAt = now
                state.libraryVersion += 1
                outcome = .deduplicated(duplicate.snapshot, libraryVersion: state.libraryVersion)
                return
            }

            if try findTreasure(request.id) != nil {
                throw TreasureStoreError.invalidContent("Duplicate treasure ID.")
            }

            let created = TreasureRecord(
                id: request.id,
                revision: 1,
                kindRaw: request.kind.rawValue,
                originRaw: request.origin.rawValue,
                isExplicitlyUserOriginal: request.isExplicitlyUserOriginal,
                title: trimmedTitle,
                body: final == nil ? trimmedBody : request.body,
                answer: final == nil ? trimmedAnswer : request.answer,
                hint: final == nil ? trimmedHint : request.hint,
                structureKey: structureKey,
                createdAt: now,
                updatedAt: now,
                lastUsedAt: nil,
                recallPolicyRaw: effectivePolicy.rawValue,
                policyBeforeDisableRaw: disabledByWork ? RecallPolicy.explicitOnly.rawValue : nil,
                sourceSessionID: request.sourceSessionID,
                sourceTurnIDs: request.sourceTurnIDs,
                sourceExcerpt: final == nil ? trimmedExcerpt : request.sourceExcerpt,
                sourceVersion: request.sourceVersion,
                assessmentStrategyVersion: trimmedStrategy
            )
            context.insert(created)
            state.libraryVersion += 1
            outcome = .created(created.snapshot, libraryVersion: state.libraryVersion)
        }

        // The final batch owns one outer transaction for all proposals and references.
        if final != nil { try apply() } else { try write(apply) }
        return outcome!
    }

    public func recordGagUse(_ key: TreasureCandidateKey, strategy: String, at now: Date) throws {
        try write {
            guard let record = try findTreasure(key.id), record.revision == key.revision,
                  record.snapshot.eligibleGag(strategy: strategy) != nil,
                  record.lastGagUsedAt.map({ $0 < now }) ?? true else { return }
            // Soft metadata only. Do not invalidate playback, lookup, or collection tickets.
            record.lastGagUsedAt = now
        }
    }

    func quizItem(_ ticket: TreasureQuizTicket, bridge: TreasureFinalBridge,
                  settings: any TreasureSettingsStore) throws -> TreasureItemSnapshot? {
        guard ticket.isAuthorized(bridge, settings), try treasureLibraryVersion() == ticket.libraryVersion,
              let item = try findTreasure(ticket.key.id)?.snapshot, item.revision == ticket.key.revision,
              item.kind.requiresAnswer, item.hasValidSourceEvidence, item.recallPolicy != .disabled,
              item.assessmentStrategyVersion == bridge.strategyVersion,
              let answer = item.answer, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        return item
    }

    public func finishTreasureQuiz(_ ticket: TreasureQuizTicket, correct: Bool, at now: Date,
                                   bridge: TreasureFinalBridge, settings: any TreasureSettingsStore) throws -> Int64? {
        guard try quizItem(ticket, bridge: bridge, settings: settings) != nil else { return nil }
        try saveChallengeResult(id: ticket.key.id, result: .init(challenger: .assistant,
            guessedCorrectly: correct, recordedAt: now), expectedLibraryVersion: ticket.libraryVersion) {
            guard ticket.isAuthorized(bridge, settings) else { throw CancellationError() }
        }
        let committed = ticket.libraryVersion + 1
        confirmCollectionSafeWrite(from: ticket.libraryVersion, to: committed)
        return committed
    }

    public func recordTreasureChallengeResult(
        id: UUID,
        result: TreasureChallengeResult,
        expectedLibraryVersion: Int64?
    ) throws {
        try saveChallengeResult(id: id, result: result, expectedLibraryVersion: expectedLibraryVersion)
    }

    private func saveChallengeResult(id: UUID, result: TreasureChallengeResult, expectedLibraryVersion: Int64?,
                                     validate: (() throws -> Void)? = nil) throws {
        try write(validateBeforeSave: validate) {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let record = try findTreasure(id) else {
                throw TreasureStoreError.itemNotFound(id)
            }
            record.lastChallengeChallengerRaw = result.challenger.rawValue
            record.lastChallengeGuessedCorrectly = result.guessedCorrectly
            record.lastChallengeRecordedAt = result.recordedAt
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
        }
    }

    public func upgradeLegacyTreasure(
        _ legacy: TreasureLegacyRecord,
        currentStrategyVersion: String,
        at now: Date
    ) throws -> TreasureItemSnapshot {
        _ = currentStrategyVersion
        let trimmedTitle = legacy.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = legacy.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAnswer = legacy.answer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHint = legacy.hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty, !trimmedBody.isEmpty else {
            throw TreasureStoreError.invalidContent("Legacy treasure title and body must be non-empty.")
        }
        if legacy.kind.requiresAnswer {
            guard let trimmedAnswer, !trimmedAnswer.isEmpty else {
                throw TreasureStoreError.invalidContent("Legacy riddle or brain teaser requires an answer.")
            }
        }

        var upgraded: TreasureItemSnapshot?
        try write {
            let structureKey = TreasureStructureKey.makeKey(
                kind: legacy.kind,
                title: trimmedTitle,
                body: trimmedBody,
                answer: trimmedAnswer
            )

            let resolvedPolicy: RecallPolicy = legacy.legacyBlocked
                ? .disabled
                : (legacy.recallPolicy ?? .automatic)
            let strategy = legacy.assessmentStrategyVersion?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            if let existing = try findTreasure(legacy.id) {
                let existingPolicy = RecallPolicy(rawValue: existing.recallPolicyRaw) ?? .explicitOnly
                let nextPolicy = RecallPolicy.strictest(existingPolicy, resolvedPolicy)
                existing.recallPolicyRaw = nextPolicy.rawValue
                if nextPolicy == .disabled && existingPolicy != .disabled {
                    existing.policyBeforeDisableRaw = nil
                }
                if nextPolicy == .disabled,
                   let invitation = try fetchActiveInvitation(),
                   invitation.pendingTreasureID == legacy.id {
                    invitation.pendingTreasureID = nil
                    invitation.pendingExpiresAt = nil
                    invitation.isConsumed = false
                }
                existing.assessmentStrategyVersion = strategy
                existing.updatedAt = now
                let state = try ensureLibraryStateInTransaction()
                state.libraryVersion += 1
                upgraded = existing.snapshot
                return
            }

            let record = TreasureRecord(
                id: legacy.id,
                revision: 1,
                kindRaw: legacy.kind.rawValue,
                originRaw: TreasureOrigin.userShared.rawValue,
                isExplicitlyUserOriginal: false,
                title: trimmedTitle,
                body: trimmedBody,
                answer: trimmedAnswer,
                hint: trimmedHint,
                structureKey: structureKey,
                createdAt: legacy.createdAt,
                updatedAt: now,
                lastUsedAt: nil,
                recallPolicyRaw: resolvedPolicy.rawValue,
                policyBeforeDisableRaw: nil,
                sourceSessionID: nil,
                sourceTurnIDs: legacy.sourceTurnIDs,
                sourceExcerpt: legacy.sourceExcerpt,
                sourceVersion: 1,
                assessmentStrategyVersion: strategy
            )
            context.insert(record)
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
            upgraded = record.snapshot
        }
        return upgraded!
    }

    @discardableResult
    public func upgradeTreasureRecordsIfNeeded(currentStrategyVersion: String) throws -> Int {
        _ = currentStrategyVersion
        var repaired = 0
        try write {
            let records = try context.fetch(FetchDescriptor<TreasureRecord>())
            for record in records {
                if record.policyBeforeDisableRaw == RecallPolicy.disabled.rawValue {
                    record.policyBeforeDisableRaw = nil
                    repaired += 1
                }
                if RecallPolicy(rawValue: record.recallPolicyRaw) == nil {
                    record.recallPolicyRaw = RecallPolicy.explicitOnly.rawValue
                    repaired += 1
                }
            }
            if repaired > 0 {
                let state = try ensureLibraryStateInTransaction()
                state.libraryVersion += 1
            }
        }
        return repaired
    }

    public func updateTreasureRecallPolicy(
        id: UUID,
        policy: RecallPolicy,
        expectedLibraryVersion: Int64?,
        at now: Date
    ) throws -> TreasureItemSnapshot {
        var updated: TreasureItemSnapshot?
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let record = try findTreasure(id) else {
                throw TreasureStoreError.itemNotFound(id)
            }
            let current = RecallPolicy(rawValue: record.recallPolicyRaw) ?? .explicitOnly
            if current == .disabled && policy != .disabled {
                throw TreasureStoreError.cannotModifyDisabledItemWithoutRestore(id)
            }
            try tightenTreasureEvents(id, limit: policy)
            switch policy {
            case .disabled:
                if current != .disabled {
                    record.policyBeforeDisableRaw = current.rawValue
                }
                record.recallPolicyRaw = RecallPolicy.disabled.rawValue
                try clearPendingInvitation(for: id)
            case .automatic, .explicitOnly:
                record.recallPolicyRaw = policy.rawValue
                record.policyBeforeDisableRaw = nil
            }
            record.updatedAt = now
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
            updated = record.snapshot
        }
        return updated!
    }

    public func restoreTreasure(
        id: UUID,
        expectedLibraryVersion: Int64?,
        at now: Date
    ) throws -> TreasureItemSnapshot {
        var restored: TreasureItemSnapshot?
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let record = try findTreasure(id) else {
                throw TreasureStoreError.itemNotFound(id)
            }
            let current = RecallPolicy(rawValue: record.recallPolicyRaw) ?? .explicitOnly
            guard current == .disabled else {
                restored = record.snapshot
                return
            }
            let targetPolicy: RecallPolicy
            if let raw = record.policyBeforeDisableRaw,
               let parsed = RecallPolicy(rawValue: raw),
               parsed != .disabled {
                targetPolicy = parsed
            } else {
                targetPolicy = .explicitOnly
            }
            record.recallPolicyRaw = targetPolicy.rawValue
            record.policyBeforeDisableRaw = nil
            record.updatedAt = now
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
            restored = record.snapshot
        }
        return restored!
    }

    public func recordTreasureDelivery(
        _ request: TreasureDeliveryRequest,
        expectedLibraryVersion: Int64?,
        at now: Date
    ) throws -> TreasureDeliverySnapshot {
        if request.source == .userRetell || request.source == .adaptation {
            guard !request.sourceRefs.isEmpty else {
                throw TreasureStoreError.missingSourceAssociation
            }
            if let primary = request.primaryTreasureID {
                guard request.sourceRefs.contains(where: { $0.treasureID == primary }) else {
                    throw TreasureStoreError.missingSourceAssociation
                }
            }
        }

        var snapshot: TreasureDeliverySnapshot?
        var priorVersion: Int64 = 0
        try write {
            priorVersion = try checkExpectedVersion(expectedLibraryVersion)
            if try findDelivery(playID: request.playID) != nil {
                throw TreasureStoreError.duplicatePlayID(request.playID)
            }
            if try findDelivery(id: request.id) != nil {
                throw TreasureStoreError.duplicateDeliveryID(request.id)
            }

            var expectedRevisionsByID: [UUID: Int] = [:]
            var resolvedSourceRecords: [UUID: TreasureRecord] = [:]
            if !request.sourceRefs.isEmpty || request.primaryTreasureID != nil {
                for ref in request.sourceRefs {
                    if let previousRevision = expectedRevisionsByID[ref.treasureID], previousRevision != ref.revision {
                        throw TreasureStoreError.invalidSourceReference(
                            treasureID: ref.treasureID,
                            expectedRevision: ref.revision,
                            actualRevision: previousRevision
                        )
                    }
                    expectedRevisionsByID[ref.treasureID] = ref.revision
                    let sourceRecord: TreasureRecord
                    if let cached = resolvedSourceRecords[ref.treasureID] {
                        sourceRecord = cached
                    } else {
                        guard let fetched = try findTreasure(ref.treasureID) else {
                            throw TreasureStoreError.invalidSourceReference(
                                treasureID: ref.treasureID,
                                expectedRevision: ref.revision,
                                actualRevision: nil
                            )
                        }
                        resolvedSourceRecords[ref.treasureID] = fetched
                        sourceRecord = fetched
                    }
                    guard sourceRecord.revision == ref.revision else {
                        throw TreasureStoreError.invalidSourceReference(
                            treasureID: ref.treasureID,
                            expectedRevision: ref.revision,
                            actualRevision: sourceRecord.revision
                        )
                    }
                }
                if let primaryID = request.primaryTreasureID, resolvedSourceRecords[primaryID] == nil {
                    guard let fetched = try findTreasure(primaryID) else {
                        throw TreasureStoreError.invalidSourceReference(
                            treasureID: primaryID,
                            expectedRevision: 0,
                            actualRevision: nil
                        )
                    }
                    resolvedSourceRecords[primaryID] = fetched
                }
            }

            for sourceRecord in resolvedSourceRecords.values {
                let policy = RecallPolicy(rawValue: sourceRecord.recallPolicyRaw) ?? .explicitOnly
                if policy == .disabled {
                    throw TreasureStoreError.unauthorizedSourceUsage(
                        treasureID: sourceRecord.id,
                        policy: .disabled,
                        source: request.source
                    )
                }
                if request.source == .adaptation || (request.source == .fresh && (!request.sourceRefs.isEmpty || request.primaryTreasureID != nil)) {
                    guard policy == .automatic else {
                        throw TreasureStoreError.unauthorizedSourceUsage(
                            treasureID: sourceRecord.id,
                            policy: policy,
                            source: request.source
                        )
                    }
                }
            }

            let record = TreasureDeliveryRecord(
                id: request.id,
                playID: request.playID,
                kindRaw: request.kind.rawValue,
                sourceKindRaw: request.source.rawValue,
                primaryTreasureID: request.primaryTreasureID,
                structureKey: request.structureKey,
                contentHash: request.contentHash,
                startedAt: request.startedAt,
                completed: request.completed
            )
            context.insert(record)

            for ref in request.sourceRefs {
                let link = TreasureDeliverySourceLink(
                    deliveryID: record.id,
                    treasureID: ref.treasureID,
                    treasureRevision: ref.revision,
                    delivery: record
                )
                context.insert(link)
            }

            for sourceRecord in resolvedSourceRecords.values {
                if let existingUsedAt = sourceRecord.lastUsedAt {
                    sourceRecord.lastUsedAt = max(existingUsedAt, request.startedAt)
                } else {
                    sourceRecord.lastUsedAt = request.startedAt
                }
            }

            _ = try pruneExpiredTreasureDeliveriesInTransaction(now: now)
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1

            snapshot = TreasureDeliverySnapshot(
                id: record.id,
                playID: record.playID,
                kind: request.kind,
                source: request.source,
                primaryTreasureID: record.primaryTreasureID,
                sourceRefs: request.sourceRefs,
                structureKey: record.structureKey,
                contentHash: record.contentHash,
                startedAt: record.startedAt,
                completed: record.completed,
                isDisabledMarker: record.isDisabledMarker,
                safeShortTitle: record.safeShortTitle
            )
        }
        // 只有事务确实提交，才允许本次首音推进自动收藏的版本。
        confirmCollectionSafeWrite(from: priorVersion, to: priorVersion + 1)
        return snapshot!
    }

    @discardableResult
    public func markTreasureDeliveryCompleted(
        playID: UUID,
        structureKey: String?,
        contentHash: String?,
        expectedLibraryVersion: Int64?
    ) throws -> (delivery: TreasureDeliverySnapshot, libraryVersion: Int64) {
        var result: (delivery: TreasureDeliverySnapshot, libraryVersion: Int64)?
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let record = try findDelivery(playID: playID) else {
                throw TreasureStoreError.deliveryNotFound(playID)
            }
            guard !record.isDisabledMarker else {
                throw TreasureStoreError.invalidContent("Cannot mark a disabled fresh delivery as completed.")
            }
            if let structureKey, !structureKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                record.structureKey = structureKey
            }
            if let contentHash, !contentHash.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                record.contentHash = contentHash
            }
            record.completed = true

            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1

            let deliveryID = record.id
            let links = try context.fetch(
                FetchDescriptor<TreasureDeliverySourceLink>(predicate: #Predicate { $0.deliveryID == deliveryID })
            ).map { TreasureSourceRef(treasureID: $0.treasureID, revision: $0.treasureRevision) }
            let snapshot = deliverySnapshot(record, linksByDeliveryID: [deliveryID: links])
            result = (delivery: snapshot, libraryVersion: state.libraryVersion)
        }
        let receipt = result!
        confirmCollectionSafeWrite(from: receipt.libraryVersion - 1, to: receipt.libraryVersion)
        return receipt
    }

    public func promoteFreshDeliveryToDisabledMarker(
        playID: UUID,
        safeShortTitle: String,
        expectedLibraryVersion: Int64?,
        at now: Date
    ) throws -> TreasureDeliverySnapshot {
        let cleaned = safeShortTitle
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw TreasureStoreError.invalidContent("Safe short title must be non-empty.")
        }
        let boundedTitle = String(cleaned.prefix(Self.maxSafeShortTitleLength))

        var updated: TreasureDeliverySnapshot?
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let record = try findDelivery(playID: playID) else {
                throw TreasureStoreError.deliveryNotFound(playID)
            }
            guard record.sourceKindRaw == TreasureDeliverySource.fresh.rawValue else {
                throw TreasureStoreError.cannotDisableNonFreshDelivery(playID)
            }
            let cutoff = now.addingTimeInterval(-Self.deliveryRetentionSeconds)
            guard record.startedAt >= cutoff else {
                throw TreasureStoreError.cannotDisableExpiredDelivery(playID)
            }

            record.isDisabledMarker = true
            record.safeShortTitle = boundedTitle
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1

            let deliveryID = record.id
            let links = try context.fetch(
                FetchDescriptor<TreasureDeliverySourceLink>(predicate: #Predicate { $0.deliveryID == deliveryID })
            ).map { TreasureSourceRef(treasureID: $0.treasureID, revision: $0.treasureRevision) }
            updated = deliverySnapshot(record, linksByDeliveryID: [deliveryID: links])
        }
        return updated!
    }

    @discardableResult
    public func pruneExpiredTreasureDeliveries(now: Date) throws -> Int {
        var deleted = 0
        try write {
            deleted = try pruneExpiredTreasureDeliveriesInTransaction(now: now)
            if deleted > 0 {
                let state = try ensureLibraryStateInTransaction()
                state.libraryVersion += 1
            }
        }
        return deleted
    }

    @discardableResult
    private func pruneExpiredTreasureDeliveriesInTransaction(now: Date) throws -> Int {
        let cutoff = now.addingTimeInterval(-Self.deliveryRetentionSeconds)
        let expired = try context.fetch(
            FetchDescriptor<TreasureDeliveryRecord>(
                predicate: #Predicate { !$0.isDisabledMarker && $0.startedAt < cutoff }
            )
        )
        guard !expired.isEmpty else { return 0 }
        let expiredIDs = Set(expired.map(\.id))
        let links = try context.fetch(FetchDescriptor<TreasureDeliverySourceLink>())
        for link in links where expiredIDs.contains(link.deliveryID) {
            context.delete(link)
        }
        for record in expired {
            context.delete(record)
        }
        return expired.count
    }

    public func deleteTreasure(id: UUID, expectedLibraryVersion: Int64?) throws {
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            var didMutate = false
            try removeTreasureEvents { $0.treasureID == id }

            if let record = try findTreasure(id) {
                context.delete(record)
                didMutate = true
            }

            let matchingLinks = try context.fetch(
                FetchDescriptor<TreasureDeliverySourceLink>(predicate: #Predicate { $0.treasureID == id })
            )
            var deliveryIDsToDelete = Set(matchingLinks.map(\.deliveryID))

            let primaryDeliveries = try context.fetch(
                FetchDescriptor<TreasureDeliveryRecord>(predicate: #Predicate { $0.primaryTreasureID == id })
            )
            for delivery in primaryDeliveries {
                deliveryIDsToDelete.insert(delivery.id)
            }

            if !deliveryIDsToDelete.isEmpty {
                let allLinks = try context.fetch(FetchDescriptor<TreasureDeliverySourceLink>())
                for link in allLinks where deliveryIDsToDelete.contains(link.deliveryID) {
                    context.delete(link)
                    didMutate = true
                }
                let allDeliveries = try context.fetch(FetchDescriptor<TreasureDeliveryRecord>())
                for delivery in allDeliveries where deliveryIDsToDelete.contains(delivery.id) {
                    context.delete(delivery)
                    didMutate = true
                }
            }

            let itemScope = "item:\(id.uuidString)"
            let prefs = try context.fetch(
                FetchDescriptor<TreasurePreferenceRecord>(predicate: #Predicate { $0.scopeKey == itemScope })
            )
            for pref in prefs {
                context.delete(pref)
                didMutate = true
            }

            if let invitation = try fetchActiveInvitation(), invitation.pendingTreasureID == id {
                invitation.pendingTreasureID = nil
                invitation.pendingExpiresAt = nil
                invitation.isConsumed = false
                didMutate = true
            }

            if didMutate {
                let state = try ensureLibraryStateInTransaction()
                state.libraryVersion += 1
            }
        }
    }

    public func deleteTreasureDelivery(playID: UUID, expectedLibraryVersion: Int64?) throws {
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            guard let delivery = try findDelivery(playID: playID) else {
                throw TreasureStoreError.deliveryNotFound(playID)
            }
            let deliveryID = delivery.id
            let links = try context.fetch(
                FetchDescriptor<TreasureDeliverySourceLink>(predicate: #Predicate { $0.deliveryID == deliveryID })
            )
            for link in links {
                context.delete(link)
            }
            context.delete(delivery)
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
        }
    }

    public func invitationFrequency() throws -> TreasureInvitationFrequency {
        guard try fetchLibraryState()?.invitationsAllowed != false else { throw CancellationError() }
        let record = try fetchActiveInvitation()
        return .init(last: record?.lastSpokenAt, day: record?.lastSpokenLocalDay,
                     count: record?.spokenCount ?? (record?.lastSpokenAt == nil ? 0 : 1))
    }

    // 独立计数不使同批普通 Final 或收藏的库版本失效。
    public func recordInvitation(at date: Date) throws {
        try write {
            let previous = try invitationFrequency()
            let day = TreasureInvitationFrequency.localDay(date)
            let existing = try fetchActiveInvitation()
            let record = existing ?? TreasureInvitationRecord()
            if existing == nil { context.insert(record) }
            record.spokenCount = previous.day == day ? previous.count + 1 : 1
            record.lastSpokenAt = date
            record.lastSpokenLocalDay = day
        }
    }

    public func setTreasureInvitationsAllowed(_ allowed: Bool) throws {
        try write {
            let state = try ensureLibraryStateInTransaction()
            state.invitationsAllowed = allowed
            if !allowed, let invitation = try fetchActiveInvitation() {
                invitation.pendingTreasureID = nil
                invitation.pendingExpiresAt = nil
                invitation.isConsumed = false
            }
            state.libraryVersion += 1
        }
    }

    public func saveTreasureInvitationState(
        _ snapshot: TreasureInvitationStateSnapshot,
        expectedLibraryVersion: Int64?
    ) throws {
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            let state = try ensureLibraryStateInTransaction()
            state.invitationsAllowed = snapshot.isAllowed
            let record: TreasureInvitationRecord
            if let existing = try fetchActiveInvitation() {
                record = existing
            } else {
                record = TreasureInvitationRecord(key: Self.activeInvitationKey)
                context.insert(record)
            }
            record.lastSpokenAt = snapshot.lastSpokenAt
            record.lastSpokenLocalDay = snapshot.lastSpokenLocalDay
            record.pendingTreasureID = snapshot.isAllowed ? snapshot.pendingTreasureID : nil
            record.pendingExpiresAt = snapshot.isAllowed ? snapshot.pendingExpiresAt : nil
            record.isConsumed = snapshot.isConsumed
            state.libraryVersion += 1
        }
    }

    public func upsertTreasurePreference(
        _ pref: TreasurePreferenceSnapshot,
        expectedLibraryVersion: Int64?
    ) throws {
        try write {
            _ = try checkExpectedVersion(expectedLibraryVersion)
            let scopeKey = pref.scopeKey
            if let existing = try context.fetch(
                FetchDescriptor<TreasurePreferenceRecord>(predicate: #Predicate { $0.scopeKey == scopeKey })
            ).first {
                existing.explicitScore = pref.explicitScore
                existing.recallBias = pref.recallBias
                existing.lastFeedbackEventID = pref.lastFeedbackEventID
                existing.updatedAt = pref.updatedAt
            } else {
                let prefID = pref.id
                if try context.fetch(
                    FetchDescriptor<TreasurePreferenceRecord>(predicate: #Predicate { $0.id == prefID })
                ).first != nil {
                    throw TreasureStoreError.duplicatePreferenceID(prefID)
                }
                context.insert(TreasurePreferenceRecord(
                    id: pref.id,
                    scopeKey: pref.scopeKey,
                    explicitScore: pref.explicitScore,
                    recallBias: pref.recallBias,
                    lastFeedbackEventID: pref.lastFeedbackEventID,
                    updatedAt: pref.updatedAt
                ))
            }
            let state = try ensureLibraryStateInTransaction()
            state.libraryVersion += 1
        }
    }

    public func clearTreasureBox() throws {
        try write {
            try clearTreasureBoxInTransaction()
        }
    }

    func clearTreasureBoxInTransaction() throws {
        try removeTreasureEvents { _ in true }
        for link in try context.fetch(FetchDescriptor<TreasureDeliverySourceLink>()) { context.delete(link) }
        for delivery in try context.fetch(FetchDescriptor<TreasureDeliveryRecord>()) { context.delete(delivery) }
        for item in try context.fetch(FetchDescriptor<TreasureRecord>()) { context.delete(item) }
        for pref in try context.fetch(FetchDescriptor<TreasurePreferenceRecord>()) { context.delete(pref) }
        for invitation in try context.fetch(FetchDescriptor<TreasureInvitationRecord>()) { context.delete(invitation) }

        let state = try ensureLibraryStateInTransaction()
        // 保留 invitationsAllowed（若用户已关闭邀请则保持 false），并递增 libraryVersion 使旧快照/迟到回调永久失效
        state.libraryVersion += 1
    }
}
