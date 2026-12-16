import Foundation
import MMCore
import Testing
import os
@testable import MMConversation

private let version = "final-c2-x-v1-40"
private let now = Date(timeIntervalSince1970: 1_770_000_000)
private let ordinary = TreasureRecallRequest.ordinary(kind: .joke, forceFresh: false)

private func key(_ id: UInt8, revision: Int = 1) -> TreasureCandidateKey {
    TreasureCandidateKey(id: fixedUUID(id), revision: revision)
}

private func item(
    _ id: UInt8, revision: Int = 1, kind: TreasureKind = .joke, policy: RecallPolicy = .automatic,
    strategy: String = version, evidence: Bool = true, age: TimeInterval = 2_000_000,
    used: TimeInterval? = nil, original: Bool = false, liked: Bool = false,
    cherished: Bool = false, shared: Bool = false
) -> TreasureItemSnapshot {
    let created = now.addingTimeInterval(-age)
    let sessions = shared ? [fixedUUID(201), fixedUUID(202)] : []
    return TreasureItemSnapshot(
        id: fixedUUID(id), revision: revision, kind: kind, origin: .userShared,
        isExplicitlyUserOriginal: original, title: "合成作品", body: "合成正文", answer: nil,
        hint: nil, structureKey: "fixture", createdAt: created, updatedAt: created,
        lastUsedAt: used.map { now.addingTimeInterval(-$0) }, recallPolicy: policy,
        policyBeforeDisable: nil, sourceSessionID: fixedUUID(200),
        sourceTurnIDs: evidence ? [fixedUUID(id)] : [], sourceExcerpt: "合成原文",
        sourceVersion: 1, assessmentStrategyVersion: strategy, isUserLiked: liked,
        isCherished: cherished, sharedReferenceCount: sessions.count,
        sharedReferenceSessionIDs: sessions, lastSharedReferenceSessionID: sessions.last,
        mutualJoyfulInteractionCount: 0, lastInteractionAt: nil, lastChallengeResult: nil
    )
}

private func delivery(
    _ order: UInt8, kind: TreasureKind = .joke, primary: UInt8? = nil,
    refs: [UInt8] = [], completed: Bool = true
) -> TreasureDeliverySnapshot {
    TreasureDeliverySnapshot(
        id: fixedUUID(order), playID: fixedUUID(order), kind: kind,
        source: primary == nil ? .fresh : (refs.isEmpty ? .userRetell : .adaptation),
        primaryTreasureID: primary.map(fixedUUID),
        sourceRefs: refs.map { TreasureSourceRef(treasureID: fixedUUID($0), revision: 1) },
        structureKey: "fixture", contentHash: "hash", startedAt: now.addingTimeInterval(-Double(order)),
        completed: completed, isDisabledMarker: false, safeShortTitle: nil
    )
}

private func state(
    _ items: [TreasureItemSnapshot], history: [TreasureDeliverySnapshot] = [],
    enabled: Bool = true, generation: UInt64 = 1, library: Int64 = 1,
    adaptation: Bool = false, authorized: Set<UUID> = []
) -> TreasureRecallSnapshotState {
    TreasureRecallSnapshotState(
        isFeatureEnabled: enabled,
        snapshot: TreasureSnapshot(libraryVersion: library, items: items, deliveries: history,
                                   preferences: [], invitationState: TreasureInvitationStateSnapshot()),
        operationGeneration: generation, strategyVersion: version,
        isAdaptationAllowed: adaptation, authorizedAdaptationIDs: authorized
    )
}

private struct Trace: Sendable {
    var buckets = 0
    var tickets = 0
    var inputs: [TreasureSelectInput] = []
    var checkpoints: [TreasureRecallCheckpoint] = []
}

private func evaluate(
    _ initial: TreasureRecallSnapshotState, request: TreasureRecallRequest = ordinary,
    bucket: Int = 80, ticket: Int = 0, bias: Int = 0,
    replace: (@Sendable (TreasureSelectInput) -> TreasureSelectionProposal)? = nil,
    change: (TreasureRecallCheckpoint, TreasureRecallSnapshotState)? = nil
) async -> (TreasureHostRecallResult, Trace) {
    let trace = OSAllocatedUnfairLock(initialState: Trace())
    let caps = TreasureCapabilities(
        strategyVersion: version, clock: TreasureTestClock(start: now.timeIntervalSince1970),
        nextBucketSample: { trace.withLock { $0.buckets += 1 }; return bucket },
        nextSelectionSample: { trace.withLock { $0.tickets += 1 }; return ticket },
        trigger: { _ in .skip }, extract: { _ in [] }, assess: { _ in nil },
        select: { input in
            trace.withLock { $0.inputs.append(input) }
            return replace?(input) ?? TreasureRecallSampler.select(input, recallBias: bias)
        }
    )
    let result = await TreasurePolicyHost.evaluateRecall(request: request, snapshotReader: { checkpoint in
        trace.withLock { $0.checkpoints.append(checkpoint) }
        if let (at, changed) = change, checkpoint == at { return changed }
        return initial
    }, capabilities: caps)
    return (result, trace.withLock { $0 })
}

struct TreasureRecallSamplingTests {
    @Test(arguments: [-11, -10, -5, 0, 5, 10, 11])
    func allBuckets(bias: Int) async {
        let initial = state([item(1)], adaptation: true)
        let freshCount = [-11: 90, -10: 90, -5: 85, 0: 80, 5: 75, 10: 70, 11: 70][bias]!
        var counts = [0, 0, 0]
        for bucket in 0..<100 {
            let (result, trace) = await evaluate(initial, bucket: bucket, bias: bias)
            let expected: TreasureRecallDecision = bucket < freshCount ? .fresh :
                (bucket < 95 ? .replay(key(1)) : .adaptation(key(1)))
            #expect(result.decision == expected, "bucket \(bucket)")
            #expect(trace.inputs.count == 1 && trace.buckets == 1 && trace.tickets == 1)
            switch result.decision {
            case .fresh: counts[0] += 1
            case .replay: counts[1] += 1
            case .adaptation: counts[2] += 1
            default: Issue.record("Unexpected ordinary decision")
            }
        }
        #expect(counts == [freshCount, 95 - freshCount, 5])
    }

    @Test func missingAdaptationReturnsItsShareToFresh() async {
        let story = TreasureRecallRequest.ordinary(kind: .story, forceFresh: false)
        for initial in [state([item(1, kind: .story)]),
                        state([item(1, kind: .story, original: true)], adaptation: true)] {
            for bucket in 0..<100 {
                let (result, trace) = await evaluate(initial, request: story, bucket: bucket)
                #expect(result.decision == ((80...94).contains(bucket) ? .replay(key(1)) : .fresh))
                #expect(trace.inputs.first?.allowedCandidates.first?.allowAdaptation == false)
            }
        }
        for sample in [-1, 100, Int.min, Int.max] {
            let (result, _) = await evaluate(state([item(1)], adaptation: true), bucket: sample)
            #expect(result.decision == .fresh)
        }
    }

    @Test func emptyOrForcedSkipsSelection() async {
        for (initial, request) in [
            (state([]), ordinary), (state([item(1, policy: .disabled)]), ordinary),
            (state([item(1)], enabled: false), ordinary),
            (state([item(1)]), .ordinary(kind: .joke, forceFresh: true))
        ] {
            let (result, trace) = await evaluate(initial, request: request)
            #expect(result.decision == .fresh && result.allowedKeys.isEmpty)
            #expect(trace.buckets == 0 && trace.tickets == 0 && trace.inputs.isEmpty)
            #expect(trace.checkpoints == [.initial])
        }
    }

    @Test func independentWeightedTicketsAfterPoolFiltering() async {
        let stories = [
            item(1, kind: .story, age: 1_400_000),
            item(4, kind: .story, original: true, shared: true),
            item(2, kind: .story, original: true, liked: true, cherished: true),
            item(3, kind: .story, used: 1_500_000, original: true),
            item(5, kind: .story, original: true, cherished: true),
            item(6, kind: .story, age: 3_000_000, original: true)
        ]
        let pool = state(stories, adaptation: true)
        let request = TreasureRecallRequest.ordinary(kind: .story, forceFresh: false)
        // 6 最早收藏，2/4/5 同时收藏，3 后来用过，1 最新且是唯一可改编项。
        let ids: [UInt8] = [6, 2, 2, 4, 5, 3, 6]
        for (ticket, id) in ids.enumerated() {
            let (result, _) = await evaluate(pool, request: request, bucket: 94, ticket: ticket)
            #expect(result.decision == .replay(key(id)), "ticket \(ticket)")
        }
        let (adapt, _) = await evaluate(pool, request: request, bucket: 95, ticket: Int.max)
        #expect(adapt.decision == .adaptation(key(1)))
        let (invalid, _) = await evaluate(pool, request: request, ticket: Int.min)
        #expect(invalid.decision == .fresh)
    }

    @Test func crossSessionCooldownAndRecentSources() async {
        let items = [item(1, age: 1_209_599), item(2, age: 1_209_600),
                     item(3, used: 1_209_599), item(4, used: 1_209_600), item(5), item(6)]
        let old = delivery(4, primary: 2, refs: [4, 5], completed: false)
        let recent = [old, delivery(1, kind: .story, primary: 6), delivery(3)]
        let (filtered, trace) = await evaluate(state(items, history: recent))
        #expect(filtered.allowedKeys == [key(6)])
        #expect(filtered.decision == .replay(key(6)))
        #expect(trace.inputs.first?.recentDeliveries.map(\.playID) == [fixedUUID(3), fixedUUID(4)])
        let (restored, _) = await evaluate(state(items, history: recent + [delivery(2)]))
        #expect(restored.allowedKeys == [key(2), key(4), key(5), key(6)])
        for last in [old, delivery(5, primary: 2)] {
            let (result, _) = await evaluate(state(items, history: [last]))
            #expect(result.allowedKeys.contains(key(6)))
            #expect(result.decision == .fresh)
        }
    }

    @Test func maliciousSelectorCannotReintroduceFilteredKeys() async {
        let initial = state([
            item(1), item(2, policy: .explicitOnly), item(3, policy: .disabled),
            item(4, kind: .story), item(5, strategy: "phase2-baseline-v1"),
            item(6, evidence: false), item(7, age: 1), item(8)
        ], history: [delivery(1), delivery(2, primary: 8)])
        let forbidden = (2...9).map { key(UInt8($0)) } + [key(1, revision: 2)]
        let proposals = forbidden.map(TreasureSelectionProposal.replay) + [.adaptation(key(1))]
        for proposal in proposals {
            let (result, trace) = await evaluate(initial, replace: { _ in proposal })
            #expect(result.allowedKeys == [key(1)])
            #expect(trace.inputs.map(\.allowedKeys) == [[key(1)]])
            #expect(trace.inputs.first?.allowedCandidates.map(\.key) == [key(1)])
            #expect(result.rejectedUnauthorizedProposal && result.decision == .fresh)
            #expect(trace.checkpoints == [.initial])
        }
    }

    @Test func namedBypassesWindowsButNotRevocation() async {
        let request = TreasureRecallRequest.named(treasureID: fixedUUID(1))
        let history = [delivery(1, primary: 1)]
        let explicit = item(1, policy: .explicitOnly, age: 1)
        let (result, _) = await evaluate(state([explicit], history: history), request: request,
                                         replace: { _ in .replay(key(1)) })
        #expect(result.decision == .replay(key(1)))
        for items in [[], [item(1, policy: .disabled)], [item(1, evidence: false)]] {
            let (blocked, trace) = await evaluate(state(items), request: request)
            #expect(blocked.decision == .noMatch && trace.inputs.isEmpty)
        }
        for other in [request, .userShared(kind: .joke)] {
            let (unsupported, _) = await evaluate(state([explicit]), request: other)
            #expect(unsupported.decision == .noMatch)
        }
    }

    @Test(arguments: [TreasureRecallCheckpoint.beforeExpression, .beforePlay])
    func invalidationAfterSelection(at checkpoint: TreasureRecallCheckpoint) async {
        let story = item(1, kind: .story, original: true)
        let request = TreasureRecallRequest.ordinary(kind: .story, forceFresh: false)
        let initial = state([story], adaptation: true, authorized: [story.id])
        let changes = [
            state([item(1, kind: .story, policy: .disabled)]),
            state([item(1, revision: 2, kind: .story)]), state([story], library: 2),
            state([story], generation: 2), state([story], enabled: false), state([])
        ]
        let expected: [TreasureRecallCheckpoint] = checkpoint == .beforePlay
            ? [.initial, .beforeExpression, .beforePlay] : [.initial, .beforeExpression]
        for changed in changes + [state([story], adaptation: true)] {
            let bucket = changed.isAdaptationAllowed ? 95 : 80
            let (result, trace) = await evaluate(initial, request: request, bucket: bucket,
                                                 change: (checkpoint, changed))
            #expect(result.decision == .discarded && !result.rejectedUnauthorizedProposal)
            #expect(trace.checkpoints == expected && trace.inputs.count == 1)
        }
    }

    @Test func cancellationDuringSelectionDiscardsLateProposal() async {
        let (result, trace) = await Task {
            await evaluate(state([item(1)]), replace: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return .replay(key(1))
            })
        }.value
        #expect(result.decision == .discarded)
        #expect(trace.checkpoints == [.initial] && trace.inputs.count == 1)
    }
}
