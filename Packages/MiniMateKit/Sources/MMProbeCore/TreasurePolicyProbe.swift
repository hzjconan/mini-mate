import Foundation

enum TreasurePolicyProbe {
    struct Source: Sendable, Equatable {
        let turn: Int
        let excerpt: String
    }

    struct Candidate: Sendable, Equatable {
        let source: Source
        let complete: Bool
    }

    enum Trigger: Sendable, Equatable {
        case skip
        case inspect
        case inline(Candidate)
        case unavailable
    }

    enum RecallPolicy: Sendable, Equatable {
        case automatic
        case explicitOnly
        case disabled
    }

    struct Assessment: Sendable, Equatable {
        let allowSave: Bool
        let policy: RecallPolicy
    }

    struct Key: Sendable, Equatable, Hashable {
        let id: Int
        let revision: Int
    }

    struct Version: Sendable, Equatable {
        let session: Int
        let library: Int
        let source: Int
        let strategy: Int
    }

    enum CollectPoint: Sendable, Equatable {
        case initial
        case beforeExtract
        case beforeAssess
        case beforeCommit
    }

    enum RecallPoint: Sendable, Equatable {
        case initial
        case beforeExpression
        case beforePlay
    }

    struct Guard: Sendable, Equatable {
        let turn: Int
        let version: Version
        let enabled: Bool
        let refused: Bool
        let withdrawn: Bool
        let blocked: Bool
        let limit: RecallPolicy
    }

    struct Share: Sendable {
        let message: TreasureMessage
        let source: Source
        let safeToSplit: Bool
        let risk: Bool
        let originalEvidence: Bool
        let readGuard: @Sendable (CollectPoint) async -> Guard

        init(
            message: TreasureMessage,
            source: Source,
            safeToSplit: Bool,
            risk: Bool,
            originalEvidence: Bool,
            readGuard: @escaping @Sendable (CollectPoint) async -> Guard
        ) {
            self.message = message
            self.source = source
            self.safeToSplit = safeToSplit
            self.risk = risk
            self.originalEvidence = originalEvidence
            self.readGuard = readGuard
        }

        init(
            message: TreasureMessage,
            source: Source,
            safeToSplit: Bool,
            risk: Bool,
            originalEvidence: Bool,
            initial: Guard,
            beforeExtract: Guard,
            beforeCommit: Guard
        ) {
            self.init(
                message: message,
                source: source,
                safeToSplit: safeToSplit,
                risk: risk,
                originalEvidence: originalEvidence,
                readGuard: { point in
                    switch point {
                    case .initial: initial
                    case .beforeExtract, .beforeAssess: beforeExtract
                    case .beforeCommit: beforeCommit
                    }
                }
            )
        }
    }

    struct Item: Sendable, Equatable {
        let key: Key
        let source: Source
        let original: Bool
        let policy: RecallPolicy
        let risk: Bool
        let blocked: Bool
        let ageSeconds: Int
    }

    enum Request: Sendable, Equatable {
        case ordinary
        case named(Int)
        case mine
    }

    struct Snapshot: Sendable, Equatable {
        let turn: Int
        let version: Version
        let enabled: Bool
        let items: [Item]
        let recent: [Int?]
    }

    struct Demand: Sendable {
        let request: Request
        let bucket: Int
        let pick: Int
        let readSnapshot: @Sendable (RecallPoint) async -> Snapshot

        init(
            request: Request,
            bucket: Int,
            pick: Int,
            readSnapshot: @escaping @Sendable (RecallPoint) async -> Snapshot
        ) {
            self.request = request
            self.bucket = bucket
            self.pick = pick
            self.readSnapshot = readSnapshot
        }

        init(
            request: Request,
            bucket: Int,
            pick: Int,
            initial: Snapshot,
            beforeExpression: Snapshot,
            beforePlay: Snapshot
        ) {
            self.init(
                request: request,
                bucket: bucket,
                pick: pick,
                readSnapshot: { point in
                    switch point {
                    case .initial: initial
                    case .beforeExpression: beforeExpression
                    case .beforePlay: beforePlay
                    }
                }
            )
        }
    }

    enum Stage: Sendable, Equatable {
        case trigger
        case extract
        case assess
        case commit
        case select
        case play
    }

    enum Outcome: Sendable, Equatable {
        case fresh
        case replay(Key)
        case noMatch
        case clarify
        case discarded
    }

    struct CollectionResult: Sendable, Equatable {
        let saved: Item?
        let stages: [Stage]
    }

    struct RecallResult: Sendable, Equatable {
        let outcome: Outcome
        let stages: [Stage]
    }

    struct Strategies: Sendable {
        let trigger: @Sendable (Int, Version) async -> Trigger
        let extract: @Sendable (Source) async -> Candidate?
        let assess: @Sendable (Candidate) async -> Assessment?
        let select: @Sendable (Request, [Key], Int, Int) async -> Key?
    }

    static let cooldownSeconds = 1_209_600

    static func collect(_ input: Share, using strategies: Strategies) async -> CollectionResult {
        let initial = await input.readGuard(.initial)
        guard !Task.isCancelled, isValidInitialShare(input, guardState: initial) else {
            return CollectionResult(saved: nil, stages: [])
        }

        var stages: [Stage] = [.trigger]
        let triggerDecision = await strategies.trigger(input.source.turn, initial.version)
        guard !Task.isCancelled else {
            return CollectionResult(saved: nil, stages: stages)
        }

        let candidate: Candidate
        switch triggerDecision {
        case .skip, .unavailable:
            return CollectionResult(saved: nil, stages: stages)
        case .inspect:
            let beforeExtract = await input.readGuard(.beforeExtract)
            guard !Task.isCancelled, isValidContinuation(beforeExtract, matching: initial) else {
                return CollectionResult(saved: nil, stages: stages)
            }
            stages.append(.extract)
            let extracted = await strategies.extract(input.source)
            guard !Task.isCancelled,
                  let extracted,
                  extracted.complete,
                  extracted.source == input.source else {
                return CollectionResult(saved: nil, stages: stages)
            }
            candidate = extracted
        case .inline(let inlineCandidate):
            guard inlineCandidate.complete, inlineCandidate.source == input.source else {
                return CollectionResult(saved: nil, stages: stages)
            }
            candidate = inlineCandidate
        }

        let beforeAssess = await input.readGuard(.beforeAssess)
        guard !Task.isCancelled, isValidContinuation(beforeAssess, matching: initial) else {
            return CollectionResult(saved: nil, stages: stages)
        }

        stages.append(.assess)
        let assessment = await strategies.assess(candidate)
        guard !Task.isCancelled, let assessment, assessment.allowSave else {
            return CollectionResult(saved: nil, stages: stages)
        }

        let beforeCommit = await input.readGuard(.beforeCommit)
        guard !Task.isCancelled, isValidContinuation(beforeCommit, matching: initial) else {
            return CollectionResult(saved: nil, stages: stages)
        }

        let effectivePolicy = strictestPolicy(initial.limit, beforeCommit.limit, assessment.policy)
        stages.append(.commit)
        let item = Item(
            key: Key(id: 1, revision: 1),
            source: input.source,
            original: input.originalEvidence,
            policy: effectivePolicy,
            risk: false,
            blocked: false,
            ageSeconds: 0
        )
        return CollectionResult(saved: item, stages: stages)
    }

    static func recall(_ input: Demand, using strategies: Strategies) async -> RecallResult {
        let initial = await input.readSnapshot(.initial)
        guard !Task.isCancelled else {
            return RecallResult(outcome: .discarded, stages: [])
        }

        let evaluation = eligibleItems(in: initial, for: input.request)
        guard !evaluation.eligible.isEmpty else {
            if input.request == .mine && evaluation.blockedOnlyByCooldown {
                return RecallResult(outcome: .clarify, stages: [])
            }
            return RecallResult(outcome: fallbackOutcome(for: input.request), stages: [])
        }

        let eligibleKeys = evaluation.eligible.map(\.key)
        var stages: [Stage] = [.select]
        let selected = await strategies.select(input.request, eligibleKeys, input.bucket, input.pick)
        guard !Task.isCancelled else {
            return RecallResult(outcome: .discarded, stages: stages)
        }

        guard let selected, eligibleKeys.contains(selected) else {
            return RecallResult(outcome: fallbackOutcome(for: input.request), stages: stages)
        }

        let beforeExpression = await input.readSnapshot(.beforeExpression)
        guard !Task.isCancelled,
              isStillEligible(selected, in: beforeExpression, matching: initial, for: input.request) else {
            return RecallResult(outcome: .discarded, stages: stages)
        }

        let beforePlay = await input.readSnapshot(.beforePlay)
        guard !Task.isCancelled,
              isStillEligible(selected, in: beforePlay, matching: initial, for: input.request) else {
            return RecallResult(outcome: .discarded, stages: stages)
        }

        stages.append(.play)
        return RecallResult(outcome: .replay(selected), stages: stages)
    }

    private struct EligibilityResult {
        let eligible: [Item]
        let blockedOnlyByCooldown: Bool
    }

    private static func eligibleItems(in snapshot: Snapshot, for request: Request) -> EligibilityResult {
        guard snapshot.enabled else {
            return EligibilityResult(eligible: [], blockedOnlyByCooldown: false)
        }

        let baseEligible = snapshot.items.filter { item in
            guard !item.blocked,
                  !item.risk,
                  item.policy != .disabled,
                  !item.source.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            switch request {
            case .ordinary:
                return item.policy == .automatic
            case .named(let id):
                return item.key.id == id
            case .mine:
                return true
            }
        }

        switch request {
        case .named:
            return EligibilityResult(eligible: baseEligible, blockedOnlyByCooldown: false)
        case .ordinary, .mine:
            let recentBlocked = Set(snapshot.recent.prefix(2).compactMap { $0 })
            let notRecent = baseEligible.filter { !recentBlocked.contains($0.key.id) }
            let cooled = notRecent.filter { $0.ageSeconds >= cooldownSeconds }
            let blockedOnlyByCooldown = cooled.isEmpty && !notRecent.isEmpty
            return EligibilityResult(eligible: cooled, blockedOnlyByCooldown: blockedOnlyByCooldown)
        }
    }

    private static func isStillEligible(
        _ key: Key,
        in snapshot: Snapshot,
        matching initial: Snapshot,
        for request: Request
    ) -> Bool {
        guard snapshot.enabled,
              snapshot.turn == initial.turn,
              snapshot.version == initial.version else {
            return false
        }
        return eligibleItems(in: snapshot, for: request).eligible.contains { $0.key == key }
    }

    private static func fallbackOutcome(for request: Request) -> Outcome {
        switch request {
        case .ordinary:
            return .fresh
        case .named, .mine:
            return .noMatch
        }
    }

    private static func isValidInitialShare(_ input: Share, guardState: Guard) -> Bool {
        guard guardState.enabled,
              !guardState.refused,
              !guardState.withdrawn,
              !guardState.blocked,
              input.safeToSplit,
              !input.risk,
              input.source.turn == guardState.turn else {
            return false
        }
        let trimmed = input.source.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, input.message.user.contains(input.source.excerpt) else {
            return false
        }
        return true
    }

    private static func isValidContinuation(_ current: Guard, matching initial: Guard) -> Bool {
        current.enabled
            && !current.refused
            && !current.withdrawn
            && !current.blocked
            && current.turn == initial.turn
            && current.version == initial.version
    }

    private static func strictestPolicy(_ policies: RecallPolicy...) -> RecallPolicy {
        if policies.contains(.disabled) {
            return .disabled
        }
        if policies.contains(.explicitOnly) {
            return .explicitOnly
        }
        return .automatic
    }
}
