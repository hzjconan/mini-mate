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
    cherished: Bool = false, shared: Bool = false, subject: String? = nil, title: String = "合成作品",
    body: String = "合成正文"
) -> TreasureItemSnapshot {
    let created = now.addingTimeInterval(-age)
    let sessions = shared ? [fixedUUID(201), fixedUUID(202)] : []
    return TreasureItemSnapshot(
        id: fixedUUID(id), revision: revision, kind: kind, origin: .userShared,
        isExplicitlyUserOriginal: original, title: title, body: body, answer: nil,
        hint: nil, structureKey: "fixture", createdAt: created, updatedAt: created,
        lastUsedAt: used.map { now.addingTimeInterval(-$0) }, recallPolicy: policy,
        policyBeforeDisable: nil, sourceSessionID: fixedUUID(200),
        sourceTurnIDs: evidence ? [fixedUUID(id)] : [], sourceExcerpt: "合成原文",
        sourceVersion: 1, assessmentStrategyVersion: strategy, isUserLiked: liked,
        isCherished: cherished, sharedReferenceCount: sessions.count,
        sharedReferenceSessionIDs: sessions, lastSharedReferenceSessionID: sessions.last,
        mutualJoyfulInteractionCount: 0, lastInteractionAt: nil, lastChallengeResult: nil, lookupSubject: subject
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
    @Test func phase5eNeverListTheWholeWork() throws {
        let egg = item(1, policy: .explicitOnly, subject: "鸡蛋笑裂了", title: "鸡蛋笑裂了。", body: "鸡蛋，笑裂了。")
        let duck = item(2, subject: "鸭子", title: "鸭子去散步。", body: "鸭子去散步。")
        let prefixed = item(3, title: "题目是鸡蛋笑裂了。", body: "鸡蛋笑裂了。")
        for items in [[egg], [egg, duck], [prefixed]] {
            let shelf = TreasureShelf(items: items, library: 9, epoch: 1)
            guard case .reference(let text, let reference) = shelf.list(kind: .joke) else {
                Issue.record("可区分的收藏应保留指代")
                return
            }
            #expect(!text.contains("鸡蛋笑裂了"))
            let resolved = try #require(reference.resolve(in: Array(items.reversed())))
            if items.count == 2 {
                #expect(TreasureReference.selected(.first, from: resolved, text: "第一个")?.id == egg.id)
                #expect(TreasureReference.selected(.quote("笑裂了"), from: resolved, text: "笑裂了那个") == nil)
            }
        }
        #expect(!TreasureReference.confirmation(egg).contains("鸡蛋笑裂了"))
    }

    @Test func phase5eExplicitSourcePrefersRestedAndUnused() {
        let lookup = TreasureShelf(items: [
            item(1, policy: .explicitOnly, age: 60),
            item(2, age: 5_000_000, used: 1_400_000),
            item(3, policy: .explicitOnly, age: 2_000_000),
            item(4, kind: .riddle, age: 5_000_000)
        ], library: 1, epoch: 0)
        #expect(lookup.pick(kind: .joke, now: now, history: [])?.id == fixedUUID(3))
        #expect(lookup.pick(kind: nil, now: now, history: [delivery(5, primary: 3)])?.id == fixedUUID(2))
        #expect(lookup.pick(kind: .story, now: now, history: []) == nil)
        #expect(lookup.pick(kind: .riddle, now: now, history: []) == nil)
    }

    @Test func phase5eProductionRecallAndPrompt() async {
        let clock = TreasureTestClock(start: now.timeIntervalSince1970)
        let initial = state([item(1, age: 14 * 86400), item(2, policy: .explicitOnly), item(3, age: 1)])
        for bucket in [79, 80, 94, 95] {
            let caps = TreasureCapabilities.dailyRecall(strategyVersion: version, clock: clock,
                nextBucketSample: { bucket }, nextSelectionSample: { 0 })
            let result = await TreasurePolicyHost.evaluateRecall(request: ordinary, snapshotReader: { _ in initial },
                                                                 capabilities: caps)
            #expect(result.decision == ((80...94).contains(bucket) ? .replay(key(1)) : .fresh))
        }
        let prompt = TreasureInstructions.appending(to: nil, enabled: true, daily: true, isolated: false,
                                                     lookupEnabled: true) ?? ""
        #expect(prompt.contains("<cmd:treasureShelf>"))
        #expect(prompt.contains("我讲过哪些故事") && prompt.contains("讲一个我教你的笑话"))
        #expect(prompt.contains("<user:calm><cmd:treasure><emo:gentle>"))
        #expect(!prompt.contains(TreasureInstructions.text))
        for args in [(false, true, false, true), (true, false, false, true),
                     (true, true, true, true), (true, true, false, false)] {
            let off = TreasureInstructions.appending(to: nil, enabled: args.0, daily: args.1,
                isolated: args.2, lookupEnabled: args.3) ?? ""
            #expect(!off.contains("treasureShelf"))
        }
    }

    @Test func phase5dSpokenOrderAndEvidence() throws {
        let egg = item(1, subject: "鸡蛋")
        let duck = item(2, subject: "鸭子")
        let reference = TreasureReference(items: [egg, duck], library: 4, epoch: 1)
        let ordered = try #require(reference.resolve(in: [duck, egg]))
        #expect(TreasureReference.confirmation(egg).contains("鸡蛋"))
        #expect(!TreasureReference.confirmation(egg).contains(egg.body))
        #expect(TreasureReference.selected(.first, from: ordered, text: "前者")?.id == egg.id)
        #expect(TreasureReference.selected(.quote("鸭子"), from: ordered, text: "鸭子那条")?.id == duck.id)
        #expect(TreasureReference.selected(.quote("鸭子"), from: ordered, text: "鸡蛋那条") == nil)
        #expect(reference.resolve(in: [duck]) == nil)
        #expect(reference.resolve(in: [duck, item(1, revision: 2)]) == nil)
        #expect(TreasureReference.cues([egg, duck, item(3)]) == nil)
        #expect(TreasureReference.cues([item(3), item(4)]) == nil)
        // A delayed index can change subjects without changing the library version.
        let openings = [item(1, title: "小鸡迷路了。它找到了家。"),
                        item(2, subject: "鸭子", title: "小鸭去旅行。它去了海边。")]
        #expect(TreasureReference.cues(openings) != nil)
        let previous = TreasureReference(items: openings, library: 4, epoch: 1)
        #expect(previous.resolve(in: [item(1, subject: "鸡蛋", title: openings[0].title), openings[1]]) == nil)
    }

    @Test func phase5dCueFormatting() {
        let pair = [item(1, kind: .story, subject: "企鹅", title: "企鹅和朋友迷路了。它找到了家。"),
                    item(2, kind: .story, subject: "企鹅", title: "企鹅坐船去旅行。它去了海边。")]
        #expect(TreasureReference.cues(pair) == ["企鹅和朋友迷路了", "企鹅坐船去旅行"])
        #expect(TreasureReference.selected(.quote("迷路"), from: pair, text: "迷路的那个")?.id == pair[0].id)
        #expect(TreasureReference.selected(.quote("找到了家"), from: pair, text: "找到了家的那个") == nil)
    }

    @Test func phase5cPromptScope() {
        for (daily, isolated, enabled) in [(true, false, true), (true, true, true), (false, false, true), (true, false, false)] {
            let text = TreasureInstructions.appending(to: nil, enabled: true, daily: daily,
                isolated: isolated, lookupEnabled: enabled) ?? ""
            #expect(text.contains("<cmd:treasureMention>") == (daily && !isolated && enabled))
            #expect(text.contains("<cmd:treasureReplay>") == (daily && !isolated && enabled))
            #expect(text.contains("<cmd:treasureFollow>") == (daily && !isolated && enabled))
        }
    }

    #if DEBUG
    @Test func phase5aStoppedTurnDoesNotMasqueradeAsMissingTranscript() {
        let preview = ConversationTurnPreview()
        let id = UUID()
        func display(active: Bool = true) -> ConversationTurnPreview.Presentation {
            ConversationTurnPreview.presentation(for: id, preview: preview, active: active)
        }
        preview.begin(id, limit: 1)
        #expect(display().title == "尚未收到转写")
        preview.transcribe(id, text: "  ", final: true)
        #expect(display().title == "转写终稿为空")
        preview.transcribe(id, text: "给我讲个故事", final: true)
        #expect(display().local?.transcript == "给我讲个故事")
        #expect(display().title == "已转写 · 展开查看")
        // 面板已停止，异步清理尚未到达引擎。
        #expect(display(active: false).local == nil)
        #expect(display(active: false).title == "本轮原文不可查看")
        preview.clear()
        #expect(display().title == "本轮原文不可查看")
        #expect(display().local == nil)
        let cleared = ConversationTurnPreview.presentation(for: id, preview: nil, active: true)
        #expect(cleared.title == "本轮原文不可查看")
    }

    @Test func phase5aDebugStoryPromptHasOneExplicitRule() throws {
        func assemble(_ base: String?, daily: Bool = true, enabled: Bool = true) -> String? {
            TreasureInstructions.appending(to: base, enabled: enabled, daily: daily, isolated: false)
        }
        #expect(assemble("原内容", enabled: false) == "原内容")
        #expect(assemble(nil, daily: false) == TreasureInstructions.text)
        let prompt = try #require(assemble("原内容"))
        #expect(assemble(prompt) == prompt)
        #expect(prompt.components(separatedBy: "8. ").count == 2)
        #expect(prompt.contains("笑话、故事、脑筋急转弯或谜语"))
        #expect(prompt.contains("给我讲个故事"))
        #expect(prompt.contains("我给你讲个故事"))
        #expect(prompt.contains("必须") && prompt.contains("不要"))
        #expect(prompt.contains("<user:calm><cmd:treasure><emo:gentle>"))
        #expect(prompt.contains(TreasureInstructions.listening))
        #expect(!prompt.contains(TreasureInstructions.text))
    }

    @Test func phase5aLocalTurnEvictionAndSignalHistory() {
        let preview = ConversationTurnPreview()
        let a = UUID(), b = UUID()
        preview.begin(a, limit: 1)
        preview.transcribe(a, text: "累积", final: false)
        preview.transcribe(a, text: "累积终稿", final: true)
        preview.transcribe(a, text: "迟到", final: false)
        #expect(preview.turn(a)?.transcript == "累积终稿")
        preview.begin(b, limit: 1)
        #expect(preview.turn(a) == nil)
        preview.clear()
        preview.transcribe(b, text: "迟到", final: true)
        #expect(preview.isEmpty)
        let report = TreasureRecallReport(mode: .normal)
        report.begin(a)
        report.update(a) { $0.final = true; $0.tool = true }
        #expect(report.signalLines.first?.contains("未收到标记") == true)
        #expect(report.signalLines.first?.contains("工具已收到") == true)
        report.begin(b)
        report.update(b) { $0.parsedTag = true; $0.stage = .late }
        let next = TreasureRecallReport(mode: .normal, previous: report)
        #expect(next.previousLines.first?.contains("点播信号迟到") == true)
        #expect(next.previousLines.first?.contains("标记已收到") == true)
        report.update(b) { $0.stage = .completed }
        #expect(next.previousLines.first?.contains("点播信号迟到") == true)
    }

    @Test func phase5aStoryTrialShowsWhyAnEmptyPoolWasRejected() {
        let report = TreasureRecallReport(mode: .preferReplay)
        let turn = UUID()
        report.begin(turn)
        let request = TreasureRecallRequest.ordinary(kind: .story, forceFresh: false)
        let empty = TreasureHostRecallResult(decision: .fresh, allowedKeys: [])
        let story = item(1, kind: .story)
        let recent = [delivery(1, kind: .story), delivery(2, kind: .story, primary: 1)]
        for (snapshot, reason) in [
            (state([item(1)]), "没有同类候选"),
            (state([item(1, kind: .story, strategy: "old")]), "策略版本不符"),
            (state([item(1, kind: .story, policy: .explicitOnly)]), "权限或来源不符"),
            (state([story], history: recent), "近期已播")
        ] {
            report.decision(empty, request: request, snapshot: snapshot.snapshot,
                            strategyVersion: version, readFailed: false, turn: turn)
            #expect(report.lines.first?.contains(reason) == true)
        }
    }

    @Test func phase5aTrialModesUseRealHostAndOnlyAdvanceCooldown() async {
        let clock = TreasureTestClock(start: now.timeIntervalSince1970)
        let pool = state([item(1, age: 1), item(2, age: 2)])
        func sample(_ mode: TreasureRecallTrial, bucket: Int, ticket: Int = 0,
                    snapshot: TreasureRecallSnapshotState) async -> TreasureHostRecallResult {
            let caps = mode.makeCapabilities(strategyVersion: version, clock: clock,
                                             nextBucketSample: { bucket }, nextSelectionSample: { ticket })
            return await TreasurePolicyHost.evaluateRecall(request: ordinary, snapshotReader: { _ in snapshot },
                                                            capabilities: caps)
        }
        let normal = await sample(.normal, bucket: 80, snapshot: pool)
        #expect(normal.allowedKeys.isEmpty && normal.decision == .fresh)
        for bucket in [79, 80, 94, 95] {
            let random = await sample(.skipCooldown, bucket: bucket, ticket: 1, snapshot: pool)
            #expect(random.allowedKeys == [key(1), key(2)])
            #expect(random.decision == ((80...94).contains(bucket) ? .replay(key(1)) : .fresh))
            let forced = await sample(.preferReplay, bucket: bucket, snapshot: pool)
            #expect(forced.decision == .replay(key(2)))
            let aged = await sample(.normal, bucket: bucket, snapshot: state([item(1)]))
            #expect(aged.decision == ((80...94).contains(bucket) ? .replay(key(1)) : .fresh))
        }
        let restricted = state([item(1, policy: .disabled), item(2, policy: .explicitOnly),
                                item(3, strategy: "outdated"), item(4), item(5, evidence: false)],
                               history: [delivery(1), delivery(2, primary: 4)])
        for mode in [TreasureRecallTrial.skipCooldown, .preferReplay] {
            let rejected = await sample(mode, bucket: 80, snapshot: restricted)
            #expect(rejected.decision == .fresh && rejected.allowedKeys.isEmpty)
            let lastStored = state([item(1, age: 1)], history: [delivery(1, primary: 2)])
            let result = await sample(mode, bucket: 80, snapshot: lastStored)
            #expect(result.allowedKeys == [key(1)] && result.decision == .fresh)
            // 预读没有触发 forceFresh，正式快照才看到上一次复述。
            let report = TreasureRecallReport(mode: mode)
            let turn = UUID()
            report.begin(turn)
            report.decision(result, request: ordinary, snapshot: lastStored.snapshot,
                            strategyVersion: version, readFailed: false, turn: turn)
            #expect(report.lines == ["笑话 · 可用 1 · 上次同类已复述，强制换新"])
        }
        #expect(clock.now == now)
    }
    #endif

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
