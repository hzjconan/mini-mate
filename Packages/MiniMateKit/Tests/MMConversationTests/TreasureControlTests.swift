import Foundation
import MMCore
import os
import Testing
@testable import MMConversation

private final class ControlTestClock: MMCore.Clock, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Date())

    init(_ initial: Date) {
        lock.withLock { $0 = initial }
    }

    var now: Date {
        lock.withLock { $0 }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

struct TreasureControlTests {
    private enum FakeStoreError: Error { case diskWriteFailed }

    private let baseDate = Date(timeIntervalSince1970: 1_772_000_000)

    private func fixedUUID(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0002-%012d", n))!
    }

    private func makeItem(
        id: UUID,
        revision: Int = 1,
        kind: TreasureKind = .joke,
        title: String,
        body: String = "正文",
        answer: String? = nil,
        recallPolicy: RecallPolicy = .automatic,
        createdAt: Date? = nil,
        lastUsedAt: Date? = nil,
        strategyVersion: String = "phase2-baseline-v1"
    ) -> TreasureItemSnapshot {
        let created = createdAt ?? baseDate
        return TreasureItemSnapshot(
            id: id,
            revision: revision,
            kind: kind,
            origin: .userShared,
            isExplicitlyUserOriginal: false,
            title: title,
            body: body,
            answer: answer,
            hint: nil,
            structureKey: TreasureStructureKey.makeKey(kind: kind, title: title, body: body, answer: answer),
            createdAt: created,
            updatedAt: created,
            lastUsedAt: lastUsedAt,
            recallPolicy: recallPolicy,
            policyBeforeDisable: nil,
            sourceSessionID: fixedUUID(1),
            sourceTurnIDs: [fixedUUID(10)],
            sourceExcerpt: body,
            sourceVersion: 1,
            assessmentStrategyVersion: strategyVersion,
            isUserLiked: false,
            isCherished: false,
            sharedReferenceCount: 0,
            sharedReferenceSessionIDs: [],
            lastSharedReferenceSessionID: nil,
            mutualJoyfulInteractionCount: 0,
            lastInteractionAt: nil,
            lastChallengeResult: nil
        )
    }

    // 1. 「别记」「只在点名时讲」「别再讲」「忘掉」
    @Test func handlesDoNotRememberExplicitOnlyStopTellingAndForgetSafely() async {
        let sessionID = fixedUUID(1)
        let newID = fixedUUID(101)
        let oldID = fixedUUID(102)
        let freshPlayID = fixedUUID(103)

        let revokedIDs = OSAllocatedUnfairLock(initialState: [UUID]())
        let cancelledSessions = OSAllocatedUnfairLock(initialState: [UUID]())
        let policyUpdates = OSAllocatedUnfairLock(initialState: [(UUID, RecallPolicy)]())
        let disabledPlays = OSAllocatedUnfairLock(initialState: [(UUID, String)]())
        let invalidatedCalls = OSAllocatedUnfairLock(initialState: [(UUID?, UUID?)]())

        let items = [
            makeItem(id: newID, title: "企鹅笑话"),
            makeItem(id: oldID, kind: .story, title: "小熊故事"),
        ]
        let snapshot = TreasureSnapshot(
            libraryVersion: 5,
            items: items,
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        let hooks = TreasureControlHooks(
            readSnapshot: { snapshot },
            revokeCreatedItem: { id, _, _ in revokedIDs.withLock { $0.append(id) } },
            setRecallPolicy: { id, policy, _, _ in
                policyUpdates.withLock { $0.append((id, policy)) }
                return self.makeItem(id: id, title: "updated", recallPolicy: policy)
            },
            disableFreshDelivery: { playID, shortTitle, _, _ in
                disabledPlays.withLock { $0.append((playID, shortTitle)) }
                return TreasureDeliverySnapshot(
                    id: UUID(),
                    playID: playID,
                    kind: .joke,
                    source: .fresh,
                    primaryTreasureID: nil,
                    sourceRefs: [],
                    structureKey: "k",
                    contentHash: "h",
                    startedAt: self.baseDate,
                    completed: true,
                    isDisabledMarker: true,
                    safeShortTitle: shortTitle
                )
            },
            cancelPendingCollection: { sid, _ in cancelledSessions.withLock { $0.append(sid) } },
            invalidateActivePlaybackAndContext: { tid, pid in invalidatedCalls.withLock { $0.append((tid, pid)) } }
        )

        let coordinator = TreasureControlCoordinator(hooks: hooks)
        await coordinator.startSession(sessionID)

        // (a) 刚新建的条目 -> 「别记」取消待写并撤销新建条目
        await coordinator.recordRecentSave(treasureID: newID, wasNewlyCreated: true, sessionID: sessionID)
        let outcome1 = await coordinator.handle(.doNotRemember())
        #expect(outcome1 == .cancelledPendingCollection(revokedCreatedID: newID))
        #expect(revokedIDs.withLock { $0 } == [newID])
        #expect(cancelledSessions.withLock { $0 } == [sessionID])

        // (b) 重讲旧条 -> 「别记」只取消待写，绝不误删原有旧条目
        await coordinator.recordRecentSave(treasureID: oldID, wasNewlyCreated: false, sessionID: sessionID)
        let outcome2 = await coordinator.handle(.doNotRemember())
        #expect(outcome2 == .cancelledPendingCollection(revokedCreatedID: nil))
        #expect(revokedIDs.withLock { $0 } == [newID])

        // (c) 「只在点名时讲」并触发取消排队/上下文失效
        let invalidationsBeforeExplicit = invalidatedCalls.withLock { $0.count }
        let outcome3 = await coordinator.handle(.explicitOnly(cue: "小熊", explicitTargetID: nil))
        #expect(outcome3 == .updatedRecallPolicy(targetID: oldID, policy: .explicitOnly))
        #expect(invalidatedCalls.withLock { $0.count } == invalidationsBeforeExplicit + 1)
        #expect(invalidatedCalls.withLock { $0.last?.0 } == oldID)

        // (d) 「别再讲」针对已收藏条目
        let outcome4 = await coordinator.handle(.stopTelling(cue: nil, explicitTargetID: oldID, freshPlayID: nil, safeShortTitle: nil))
        #expect(outcome4 == .disabledItem(targetID: oldID))
        #expect(await coordinator.isSuppressed(treasureID: oldID) == true)

        // (e) 「别再讲」针对刚讲过的新作
        let outcome5 = await coordinator.handle(.stopTelling(cue: nil, explicitTargetID: nil, freshPlayID: freshPlayID, safeShortTitle: "不想听的新笑话"))
        #expect(outcome5 == .disabledFreshDelivery(playID: freshPlayID))
        #expect(disabledPlays.withLock { $0.count == 1 && $0[0].0 == freshPlayID })
        #expect(await coordinator.isSuppressed(playID: freshPlayID) == true)

        // (f) 「忘掉」永不直接永久删除，只停用并引导到设置页，文案不含「已删除」
        let revokedCountBeforeForget = revokedIDs.withLock { $0.count }
        let outcome6 = await coordinator.handle(.forget(cue: "企鹅", explicitTargetID: nil))
        if case .disabledAndGuideToSettings(let targetID, let guidance) = outcome6 {
            #expect(targetID == newID)
            #expect(guidance.contains("设置"))
            #expect(!guidance.contains("已删除"))
        } else {
            Issue.record("Expected disabledAndGuideToSettings, got \(outcome6)")
        }
        #expect(revokedIDs.withLock { $0.count } == revokedCountBeforeForget)
        #expect(invalidatedCalls.withLock { $0.count } >= 2)
    }

    // 2. 对象歧义（3 条匹配最多 2 线索，0 次写库）、迟到回调、假存储写失败保护
    @Test func handlesAmbiguityLateCallbacksAndStorageFailureWithLocalSuppression() async {
        let sessionID = fixedUUID(2)
        let id1 = fixedUUID(201)
        let id2 = fixedUUID(202)
        let id3 = fixedUUID(203)
        let writeCount = OSAllocatedUnfairLock(initialState: 0)

        let ambiguousSnapshot = TreasureSnapshot(
            libraryVersion: 10,
            items: [
                makeItem(id: id1, title: "小猫钓鱼笑话"),
                makeItem(id: id2, title: "小猫爬树笑话"),
                makeItem(id: id3, title: "小猫喝奶笑话"),
            ],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        // (a) 歧义只给最多 2 线索且 0 次写库
        let ambigCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { ambiguousSnapshot },
                revokeCreatedItem: { _, _, _ in writeCount.withLock { $0 += 1 } },
                setRecallPolicy: { id, policy, _, _ in
                    writeCount.withLock { $0 += 1 }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, _ in
                    writeCount.withLock { $0 += 1 }
                    throw FakeStoreError.diskWriteFailed
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await ambigCoord.startSession(sessionID)
        let clarifyOutcome = await ambigCoord.handle(.stopTelling(cue: "小猫", explicitTargetID: nil, freshPlayID: nil, safeShortTitle: nil))
        if case .clarify(let options) = clarifyOutcome {
            #expect(options.count == 2)
        } else {
            Issue.record("Expected clarify with 2 options, got \(clarifyOutcome)")
        }
        #expect(writeCount.withLock { $0 } == 0)

        // (b) 迟到回调：挂起中切换会话/失效，原操作返回 staleDiscarded 且 shouldAcceptLateCallback == false
        struct ReadSuspensionState {
            var hasEntered = false
            var resumeGate: CheckedContinuation<Void, Never>?
            var enteredWaiter: CheckedContinuation<Void, Never>?
        }
        let readSuspension = OSAllocatedUnfairLock(initialState: ReadSuspensionState())

        let lateCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: {
                    await withCheckedContinuation { cont in
                        let waiter = readSuspension.withLock { state -> CheckedContinuation<Void, Never>? in
                            state.hasEntered = true
                            state.resumeGate = cont
                            let existing = state.enteredWaiter
                            state.enteredWaiter = nil
                            return existing
                        }
                        waiter?.resume()
                    }
                    return ambiguousSnapshot
                },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await lateCoord.startSession(sessionID)
        let genBefore = await lateCoord.currentGeneration

        let inFlight = Task {
            await lateCoord.handle(.explicitOnly(cue: nil, explicitTargetID: id1))
        }
        await withCheckedContinuation { cont in
            let alreadyEntered = readSuspension.withLock { state -> Bool in
                if state.hasEntered { return true }
                state.enteredWaiter = cont
                return false
            }
            if alreadyEntered {
                cont.resume()
            }
        }
        // 在挂起期间失效（模拟关停/清库）
        await lateCoord.invalidateAll()
        let gateToResume = readSuspension.withLock { state -> CheckedContinuation<Void, Never>? in
            let gate = state.resumeGate
            state.resumeGate = nil
            return gate
        }
        gateToResume?.resume()
        let lateOutcome = await inFlight.value
        #expect(lateOutcome == .staleDiscarded)
        #expect(await lateCoord.shouldAcceptLateCallback(
            sessionID: sessionID,
            generation: genBefore,
            libraryVersion: 10,
            currentLibraryVersion: 10,
            treasureID: id1,
            playID: nil
        ) == false)

        // (c) 假存储写失败：不谎称成功，且本会话保持本地抑制
        let failCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { ambiguousSnapshot },
                revokeCreatedItem: { _, _, _ in throw FakeStoreError.diskWriteFailed },
                setRecallPolicy: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await failCoord.startSession(sessionID)
        let failOutcome = await failCoord.handle(.stopTelling(cue: nil, explicitTargetID: id1, freshPlayID: nil, safeShortTitle: nil))
        if case .failed(_, let localSuppressionActive) = failOutcome {
            #expect(localSuppressionActive == true)
        } else {
            Issue.record("Expected .failed with localSuppressionActive == true, got \(failOutcome)")
        }
        #expect(await failCoord.isSuppressed(treasureID: id1) == true)

        // (d) 跨会话迟到异常：Session 1 挂起写失败发生在 startSession(session2) 之后 -> staleDiscarded 且零污染 Session 2
        struct LateErrorGate {
            var entered = false
            var waiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
        }
        let lateErrorGate = OSAllocatedUnfairLock(initialState: LateErrorGate())
        let session2Invalidations = OSAllocatedUnfairLock(initialState: 0)
        let session2ID = fixedUUID(299)
        let crossSessionCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { ambiguousSnapshot },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { _, _, _, _ in
                    await withCheckedContinuation { cont in
                        let w = lateErrorGate.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.release = cont
                            let existing = s.waiter
                            s.waiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                    throw FakeStoreError.diskWriteFailed
                },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in session2Invalidations.withLock { $0 += 1 } }
            )
        )
        await crossSessionCoord.startSession(sessionID)
        let crossTask = Task {
            await crossSessionCoord.handle(.stopTelling(cue: nil, explicitTargetID: id1, freshPlayID: nil, safeShortTitle: nil))
        }
        await withCheckedContinuation { cont in
            let already = lateErrorGate.withLock { s -> Bool in
                if s.entered { return true }
                s.waiter = cont
                return false
            }
            if already { cont.resume() }
        }
        await crossSessionCoord.startSession(session2ID)
        let releaseCont = lateErrorGate.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.release
            s.release = nil
            return r
        }
        releaseCont?.resume()
        let crossOutcome = await crossTask.value
        #expect(crossOutcome == .staleDiscarded)
        #expect(await crossSessionCoord.isSuppressed(treasureID: id1) == false)
        #expect(session2Invalidations.withLock { $0 } == 0)
    }

    // 3. SC-10 / K1-K5: 四点独立替换等价性、越权拒绝、挂起撤回、禁用降级
    @Test func policyHostEnforcesEquivalenceUnauthorizedRejectionLateDiscardAndDisabledDegradation() async {
        let clock = ControlTestClock(baseDate)
        let sessionID = fixedUUID(30)
        let batchID = fixedUUID(31)
        let turnID = fixedUUID(32)
        let stamp = TreasureVersionStamp(
            sessionOrBatchID: batchID,
            operationGeneration: 1,
            libraryVersion: 3,
            strategyVersion: "strat-v1"
        )
        let fragment = TreasureTurnFragment(
            sessionID: sessionID,
            turnID: turnID,
            turnNumber: 1,
            userFinalText: "我考你一个谜语：什么东西越洗越脏？答案是水。",
            recordedAt: baseDate
        )
        let batch = TreasureCollectionBatch(
            batchID: batchID,
            sessionID: sessionID,
            versionStamp: stamp,
            fragments: [fragment]
        )
        let validCandidate = TreasureCandidate(
            kind: .riddle,
            title: "越洗越脏",
            body: "什么东西越洗越脏？",
            answer: "水",
            hint: nil,
            sourceTurnIDs: [turnID],
            sourceExcerpt: "什么东西越洗越脏？答案是水。",
            isExplicitlyUserOriginal: false
        )
        let okGuard = TreasureCollectionGuardState(
            isFeatureEnabled: true,
            userLimit: .explicitOnly,
            versionStamp: stamp
        )

        // (a) inspect 计 1 次提取 vs inline 计 0 次提取，等价建议产出一致结果，且模型企图放宽到 automatic 被宿主收紧为 explicitOnly
        let inspectCaps = TreasureCapabilities(
            strategyVersion: "strat-v1",
            clock: clock,
            trigger: { _ in .inspect },
            extract: { _ in [validCandidate] },
            assess: { input in
                TreasureAssessment(
                    allowSave: true,
                    suggestedPolicy: .automatic, // 企图放宽用户 explicitOnly 限制
                    riskReasons: [],
                    evidenceTurnIDs: input.candidate.sourceTurnIDs,
                    strategyVersion: input.strategyVersion,
                    score: 0.72
                )
            },
            select: { _ in .fresh }
        )
        let inlineCaps = TreasureCapabilities(
            strategyVersion: "strat-v1",
            clock: clock,
            trigger: { _ in .inline([validCandidate]) },
            extract: { _ in Issue.record("inline path must not call extract"); return [] },
            assess: inspectCaps.assess,
            select: { _ in .fresh }
        )

        let inspectResult = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: { okGuard },
            capabilities: inspectCaps
        )
        let inlineResult = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: { okGuard },
            capabilities: inlineCaps
        )
        #expect(inspectResult.extractCallCount == 1)
        #expect(inlineResult.extractCallCount == 0)
        #expect(inspectResult.drafts == inlineResult.drafts)
        #expect(inspectResult.draft?.effectivePolicy == .explicitOnly)

        // (b) 越权/伪造原文被宿主拒绝
        let forgedCandidate = TreasureCandidate(
            kind: .riddle,
            title: "伪造",
            body: "伪造谜面",
            answer: "水",
            hint: nil,
            sourceTurnIDs: [turnID],
            sourceExcerpt: "这段话用户根本没说过",
            isExplicitlyUserOriginal: false
        )
        let forgedResult = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: { okGuard },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .inline([forgedCandidate]) },
                extract: { _ in [] },
                assess: inspectCaps.assess,
                select: { _ in .fresh }
            )
        )
        #expect(forgedResult.draft == nil)
        #expect(forgedResult.rejectionReason == .invalidCandidate)

        // (c) 非法分数 NaN / 1.5 被宿主拒绝
        for badScore in [Double.nan, 1.5, -0.1] {
            let badAssessResult = await TreasurePolicyHost.evaluateCollection(
                batch: batch,
                guardReader: { okGuard },
                capabilities: TreasureCapabilities(
                    strategyVersion: "strat-v1",
                    clock: clock,
                    trigger: { _ in .inline([validCandidate]) },
                    extract: { _ in [] },
                    assess: { input in
                        TreasureAssessment(
                            allowSave: true,
                            suggestedPolicy: .automatic,
                            riskReasons: [],
                            evidenceTurnIDs: input.candidate.sourceTurnIDs,
                            strategyVersion: input.strategyVersion,
                            score: badScore
                        )
                    },
                    select: { _ in .fresh }
                )
            )
            #expect(badAssessResult.draft == nil)
            #expect(badAssessResult.rejectionReason == .assessmentRejected)
        }

        // (d) 挂起期间撤回 -> 无提交
        let withdrawnFlag = OSAllocatedUnfairLock(initialState: false)
        let lateWithdrawResult = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: {
                TreasureCollectionGuardState(
                    isFeatureEnabled: true,
                    isWithdrawn: withdrawnFlag.withLock { $0 },
                    userLimit: .automatic,
                    versionStamp: stamp
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .inline([validCandidate]) },
                extract: { _ in [] },
                assess: { input in
                    withdrawnFlag.withLock { $0 = true }
                    return TreasurePolicyHost.conservativeAssess(input)
                },
                select: { _ in .fresh }
            )
        )
        #expect(lateWithdrawResult.draft == nil)
        #expect(lateWithdrawResult.rejectionReason == .withdrawn)

        // (e) select 越权返回未在允许集合中的 ID -> 宿主拒绝并回退 (.ordinary -> .fresh)
        //     同时覆盖 C2 14 天 createdAt 冷却、isDisabledMarker 占近两次窗口、beforeExpression/beforePlay 失效与重复 turnID 不崩溃
        let fourteenDays = TreasurePolicyHost.automaticRecallCooldownSeconds
        let allowedID = fixedUUID(40)
        let tooFreshID = fixedUUID(42)
        let disabledID = fixedUUID(41)
        let allowedItem = makeItem(
            id: allowedID,
            kind: .joke,
            title: "允许笑话",
            recallPolicy: .automatic,
            createdAt: baseDate.addingTimeInterval(-fourteenDays),
            strategyVersion: "strat-v1"
        )
        let tooFreshItem = makeItem(
            id: tooFreshID,
            kind: .joke,
            title: "刚收藏未满14天",
            recallPolicy: .automatic,
            createdAt: baseDate.addingTimeInterval(-fourteenDays + 1),
            strategyVersion: "strat-v1"
        )
        let disabledItem = makeItem(
            id: disabledID,
            kind: .joke,
            title: "停用笑话",
            recallPolicy: .disabled,
            createdAt: baseDate.addingTimeInterval(-fourteenDays),
            strategyVersion: "strat-v1"
        )
        let recallSnapshot = TreasureSnapshot(
            libraryVersion: 9,
            items: [allowedItem, tooFreshItem, disabledItem],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let filteredAtBoundary = TreasurePolicyHost.filterAllowedCandidates(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshot: recallSnapshot,
            strategyVersion: "strat-v1",
            now: baseDate
        )
        #expect(filteredAtBoundary.map(\.id) == [allowedID])

        // isDisabledMarker == true 的近期新作仍占近两次窗口一格（两格：disabledMarker + oldRetell -> allowedItem 不在最近 2 次内）
        let olderItemID = fixedUUID(43)
        let olderItem = makeItem(
            id: olderItemID,
            kind: .joke,
            title: "更早笑话",
            recallPolicy: .automatic,
            createdAt: baseDate.addingTimeInterval(-fourteenDays * 3),
            lastUsedAt: baseDate.addingTimeInterval(-fourteenDays * 2),
            strategyVersion: "strat-v1"
        )
        let windowDeliveries = [
            TreasureDeliverySnapshot(
                id: fixedUUID(44),
                playID: fixedUUID(45),
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: "fresh-disabled",
                contentHash: "h1",
                startedAt: baseDate.addingTimeInterval(-100),
                completed: true,
                isDisabledMarker: true,
                safeShortTitle: "禁讲新作"
            ),
            TreasureDeliverySnapshot(
                id: fixedUUID(46),
                playID: fixedUUID(47),
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: "fresh-normal",
                contentHash: "h2",
                startedAt: baseDate.addingTimeInterval(-200),
                completed: true,
                isDisabledMarker: false,
                safeShortTitle: nil
            ),
            TreasureDeliverySnapshot(
                id: fixedUUID(48),
                playID: fixedUUID(49),
                kind: .joke,
                source: .userRetell,
                primaryTreasureID: olderItemID,
                sourceRefs: [TreasureSourceRef(treasureID: olderItemID, revision: 1)],
                structureKey: "older-retell",
                contentHash: "h3",
                startedAt: baseDate.addingTimeInterval(-fourteenDays * 2),
                completed: true,
                isDisabledMarker: false,
                safeShortTitle: nil
            ),
        ]
        let windowSnapshot = TreasureSnapshot(
            libraryVersion: 10,
            items: [olderItem],
            deliveries: windowDeliveries,
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let filteredWithDisabledMarkerSlot = TreasurePolicyHost.filterAllowedCandidates(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshot: windowSnapshot,
            strategyVersion: "strat-v1",
            now: baseDate
        )
        #expect(filteredWithDisabledMarkerSlot.map(\.id) == [olderItemID])

        // validateCandidate 遇重复 turnID 不崩溃
        #expect(TreasurePolicyHost.validateCandidate(validCandidate, against: [fragment, fragment]) == true)

        let unauthorizedSelectResult = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: recallSnapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in .replay(TreasureCandidateKey(id: disabledID, revision: 1)) }
            )
        )
        #expect(unauthorizedSelectResult.rejectedUnauthorizedProposal == true)
        #expect(unauthorizedSelectResult.decision == .fresh)

        // beforeExpression / beforePlay 挂起期间条目被停用或改版 -> 返回 .discarded
        let mutatedSnapshot = TreasureSnapshot(
            libraryVersion: 9,
            items: [makeItem(id: allowedID, revision: 2, kind: .joke, title: "允许笑话", recallPolicy: .disabled, createdAt: baseDate.addingTimeInterval(-fourteenDays), strategyVersion: "strat-v1")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let discardedAtPlay = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshotReader: { checkpoint in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: checkpoint == .beforePlay ? mutatedSnapshot : recallSnapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in .replay(TreasureCandidateKey(id: allowedID, revision: 1)) }
            )
        )
        #expect(discardedAtPlay.decision == .discarded)

        // (f) 禁用降级：功能关闭时不调用 trigger/select，直接拒绝写入与回退 fresh
        let triggerCalledWhenDisabled = OSAllocatedUnfairLock(initialState: false)
        let selectCalledWhenDisabled = OSAllocatedUnfairLock(initialState: false)
        let disabledCaps = TreasureCapabilities(
            strategyVersion: "strat-v1",
            clock: clock,
            trigger: { _ in triggerCalledWhenDisabled.withLock { $0 = true }; return .inspect },
            extract: { _ in [] },
            assess: { _ in nil },
            select: { _ in selectCalledWhenDisabled.withLock { $0 = true }; return .replay(TreasureCandidateKey(id: allowedID, revision: 1)) }
        )
        let disabledCollection = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: {
                TreasureCollectionGuardState(isFeatureEnabled: false, versionStamp: stamp)
            },
            capabilities: disabledCaps
        )
        #expect(disabledCollection.rejectionReason == .disabled)
        #expect(triggerCalledWhenDisabled.withLock { $0 } == false)

        let disabledRecall = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: false,
                    snapshot: recallSnapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: disabledCaps
        )
        #expect(disabledRecall.decision == .fresh)
        #expect(selectCalledWhenDisabled.withLock { $0 } == false)
    }

    // 4. P0-2 / P1-5 回归：停用项禁对话解禁、别记失败可重试、挂起切会话返回 staleDiscarded
    @Test func p0AndP1ControlCoordinatorDisabledRestoreGuardRetryAndStaleInvalidation() async {
        let session1 = fixedUUID(401)
        let session2 = fixedUUID(402)
        let disabledID = fixedUUID(410)
        let recentID = fixedUUID(411)
        let freshPlayID = fixedUUID(412)

        // ① 对已停用条目执行 .explicitOnly 返回 .disabledRequiresSettingsRestore 且 0 次写库
        let writeCount = OSAllocatedUnfairLock(initialState: 0)
        let disabledSnapshot = TreasureSnapshot(
            libraryVersion: 3,
            items: [makeItem(id: disabledID, title: "已停用笑话", recallPolicy: .disabled)],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let disabledCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { disabledSnapshot },
                revokeCreatedItem: { _, _, _ in writeCount.withLock { $0 += 1 } },
                setRecallPolicy: { id, policy, _, _ in
                    writeCount.withLock { $0 += 1 }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await disabledCoord.startSession(session1)
        let disabledOutcome = await disabledCoord.handle(.explicitOnly(cue: "已停用", explicitTargetID: nil))
        #expect(
            disabledOutcome == .disabledRequiresSettingsRestore(
                targetID: disabledID,
                guidance: TreasureControlCoordinator.disabledRestoreGuidanceText
            )
        )
        #expect(writeCount.withLock { $0 } == 0)

        // ② handleDoNotRemember 首次 revokeCreatedItem 失败后，重试第二次成功调用并真正撤销
        let revokeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let retrySnapshot = TreasureSnapshot(
            libraryVersion: 4,
            items: [makeItem(id: recentID, title: "刚存笑话")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let retryCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { retrySnapshot },
                revokeCreatedItem: { _, _, _ in
                    let attempt = revokeAttempts.withLock { count -> Int in
                        count += 1
                        return count
                    }
                    if attempt == 1 {
                        throw FakeStoreError.diskWriteFailed
                    }
                },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await retryCoord.startSession(session1)
        await retryCoord.recordRecentSave(treasureID: recentID, wasNewlyCreated: true, sessionID: session1)

        let firstTry = await retryCoord.handle(.doNotRemember())
        if case .failed(_, let localSuppressionActive) = firstTry {
            #expect(localSuppressionActive == true)
        } else {
            Issue.record("Expected .failed on first revoke attempt, got \(firstTry)")
        }
        #expect(await retryCoord.isSuppressed(treasureID: recentID) == true)

        let secondTry = await retryCoord.handle(.doNotRemember())
        #expect(secondTry == .cancelledPendingCollection(revokedCreatedID: recentID))
        #expect(revokeAttempts.withLock { $0 } == 2)

        // ③ handleDoNotRemember 与 handleStopTelling(freshPlayID:) 在 invalidateActivePlaybackAndContext 挂起期间切换会话后返回 .staleDiscarded
        struct SuspendGate {
            var entered = false
            var waiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
        }
        let doNotRememberGate = OSAllocatedUnfairLock(initialState: SuspendGate())
        let staleDoNotRememberCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { retrySnapshot },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in
                    await withCheckedContinuation { cont in
                        let w = doNotRememberGate.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.release = cont
                            let existing = s.waiter
                            s.waiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                }
            )
        )
        await staleDoNotRememberCoord.startSession(session1)
        await staleDoNotRememberCoord.recordRecentSave(treasureID: recentID, wasNewlyCreated: true, sessionID: session1)
        let dnrTask = Task { await staleDoNotRememberCoord.handle(.doNotRemember()) }
        await withCheckedContinuation { cont in
            let already = doNotRememberGate.withLock { s -> Bool in
                if s.entered { return true }
                s.waiter = cont
                return false
            }
            if already { cont.resume() }
        }
        await staleDoNotRememberCoord.startSession(session2)
        doNotRememberGate.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.release
            s.release = nil
            return r
        }?.resume()
        #expect(await dnrTask.value == .staleDiscarded)

        let freshStopGate = OSAllocatedUnfairLock(initialState: SuspendGate())
        let staleFreshStopCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { retrySnapshot },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { playID, shortTitle, _, _ in
                    TreasureDeliverySnapshot(
                        id: UUID(),
                        playID: playID,
                        kind: .joke,
                        source: .fresh,
                        primaryTreasureID: nil,
                        sourceRefs: [],
                        structureKey: "k",
                        contentHash: "h",
                        startedAt: self.baseDate,
                        completed: true,
                        isDisabledMarker: true,
                        safeShortTitle: shortTitle
                    )
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in
                    await withCheckedContinuation { cont in
                        let w = freshStopGate.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.release = cont
                            let existing = s.waiter
                            s.waiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                }
            )
        )
        await staleFreshStopCoord.startSession(session1)
        let stopTask = Task {
            await staleFreshStopCoord.handle(
                .stopTelling(cue: nil, explicitTargetID: nil, freshPlayID: freshPlayID, safeShortTitle: "新笑话")
            )
        }
        await withCheckedContinuation { cont in
            let already = freshStopGate.withLock { s -> Bool in
                if s.entered { return true }
                s.waiter = cont
                return false
            }
            if already { cont.resume() }
        }
        await staleFreshStopCoord.startSession(session2)
        freshStopGate.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.release
            s.release = nil
            return r
        }?.resume()
        #expect(await stopTask.value == .staleDiscarded)
    }

    // 5. P0-3 / P0-4 回归：最小投影输入、改编权限拦截与 beforePlay 撤回、来源跨会话与虚构正文/谜底拦截
    @Test func p0CapabilitiesMinimalProjectionAdaptationAuthorizationAndStrictSourceEvidence() async {
        let clock = ControlTestClock(baseDate)
        let fourteenDays = TreasurePolicyHost.automaticRecallCooldownSeconds
        let explicitID = fixedUUID(501)
        let originalStoryID = fixedUUID(502)
        let autoJokeID = fixedUUID(503)

        let explicitItem = makeItem(
            id: explicitID,
            kind: .joke,
            title: "仅点名笑话",
            body: "绝密正文不进SelectInput",
            recallPolicy: .explicitOnly,
            createdAt: baseDate.addingTimeInterval(-fourteenDays),
            strategyVersion: "strat-v1"
        )
        let originalStory = TreasureItemSnapshot(
            id: originalStoryID,
            revision: 1,
            kind: .story,
            origin: .userShared,
            isExplicitlyUserOriginal: true,
            title: "用户原创故事",
            body: "用户的原创故事正文",
            answer: nil,
            hint: nil,
            structureKey: TreasureStructureKey.makeKey(kind: .story, title: "用户原创故事", body: "用户的原创故事正文", answer: nil),
            createdAt: baseDate.addingTimeInterval(-fourteenDays),
            updatedAt: baseDate.addingTimeInterval(-fourteenDays),
            lastUsedAt: nil,
            recallPolicy: .automatic,
            policyBeforeDisable: nil,
            sourceSessionID: fixedUUID(1),
            sourceTurnIDs: [fixedUUID(10)],
            sourceExcerpt: "用户的原创故事正文",
            sourceVersion: 1,
            assessmentStrategyVersion: "strat-v1",
            isUserLiked: false,
            isCherished: false,
            sharedReferenceCount: 0,
            sharedReferenceSessionIDs: [],
            lastSharedReferenceSessionID: nil,
            mutualJoyfulInteractionCount: 0,
            lastInteractionAt: nil,
            lastChallengeResult: nil
        )
        let autoJoke = makeItem(
            id: autoJokeID,
            kind: .joke,
            title: "普通可改编笑话",
            body: "普通笑话正文",
            recallPolicy: .automatic,
            createdAt: baseDate.addingTimeInterval(-fourteenDays),
            strategyVersion: "strat-v1"
        )
        let snapshot = TreasureSnapshot(
            libraryVersion: 20,
            items: [explicitItem, originalStory, autoJoke],
            deliveries: [
                TreasureDeliverySnapshot(
                    id: fixedUUID(510),
                    playID: fixedUUID(511),
                    kind: .joke,
                    source: .fresh,
                    primaryTreasureID: nil,
                    sourceRefs: [],
                    structureKey: "secret-struct-key",
                    contentHash: "secret-hash",
                    startedAt: baseDate.addingTimeInterval(-3600),
                    completed: true,
                    isDisabledMarker: false,
                    safeShortTitle: "绝密短标题"
                ),
                TreasureDeliverySnapshot(
                    id: fixedUUID(512),
                    playID: fixedUUID(513),
                    kind: .riddle,
                    source: .fresh,
                    primaryTreasureID: nil,
                    sourceRefs: [],
                    structureKey: "other-kind-key",
                    contentHash: "other-kind-hash",
                    startedAt: baseDate.addingTimeInterval(-1800),
                    completed: true,
                    isDisabledMarker: false,
                    safeShortTitle: nil
                ),
            ],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        // ④ 最小投影字段：explicitOnly 被要求 adaptation 拒绝并回退 .noMatch；未授权原创故事被要求 adaptation 拒绝并回退 .fresh
        let capturedSelectInput = OSAllocatedUnfairLock<TreasureSelectInput?>(initialState: nil)
        let explicitAdaptResult = await TreasurePolicyHost.evaluateRecall(
            request: .named(treasureID: explicitID),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1",
                    isAdaptationAllowed: true,
                    authorizedAdaptationIDs: [explicitID]
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { input in
                    capturedSelectInput.withLock { $0 = input }
                    return .adaptation(TreasureCandidateKey(id: explicitID, revision: 1))
                }
            )
        )
        #expect(explicitAdaptResult.rejectedUnauthorizedProposal == true)
        #expect(explicitAdaptResult.decision == .noMatch)
        let inspectedInput = capturedSelectInput.withLock { $0 }
        #expect(inspectedInput?.allowedCandidates.count == 1)
        #expect(inspectedInput?.allowedCandidates.first?.allowAdaptation == false)
        #expect(inspectedInput?.recentDeliveries.isEmpty == true)

        let unauthOriginalResult = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .story, forceFresh: false),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1",
                    isAdaptationAllowed: true,
                    authorizedAdaptationIDs: []
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in .adaptation(TreasureCandidateKey(id: originalStoryID, revision: 1)) }
            )
        )
        #expect(unauthOriginalResult.rejectedUnauthorizedProposal == true)
        #expect(unauthOriginalResult.decision == .fresh)

        // .ordinary 拒绝 .clarify，且 .userShared 拒绝重复 key 的 .clarify
        let ordinaryClarifyResult = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { input in
                    // 验证仅传当前相关 kind (.joke) 的交付摘要
                    #expect(input.recentDeliveries.map(\.kind) == [.joke])
                    return .clarify([TreasureCandidateKey(id: autoJokeID, revision: 1)])
                }
            )
        )
        #expect(ordinaryClarifyResult.rejectedUnauthorizedProposal == true)
        #expect(ordinaryClarifyResult.decision == .fresh)

        let duplicateClarifyResult = await TreasurePolicyHost.evaluateRecall(
            request: .userShared(kind: .joke),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in
                    let dupKey = TreasureCandidateKey(id: autoJokeID, revision: 1)
                    return .clarify([dupKey, dupKey])
                }
            )
        )
        #expect(duplicateClarifyResult.rejectedUnauthorizedProposal == true)
        #expect(duplicateClarifyResult.decision == .noMatch)

        // ⑤ beforePlay 撤回改编授权时返回 .discarded
        let revokedAtPlay = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .story, forceFresh: false),
            snapshotReader: { checkpoint in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1",
                    isAdaptationAllowed: true,
                    authorizedAdaptationIDs: checkpoint == .beforePlay ? [] : [originalStoryID]
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in .adaptation(TreasureCandidateKey(id: originalStoryID, revision: 1)) }
            )
        )
        #expect(revokedAtPlay.decision == .discarded)

        // ⑥ validateCandidate 拒绝跨会话片段、拒绝真实摘录配虚构正文或虚构谜底
        let sessionA = fixedUUID(520)
        let sessionB = fixedUUID(521)
        let turnA = fixedUUID(522)
        let turnB = fixedUUID(523)
        let fragA = TreasureTurnFragment(
            sessionID: sessionA,
            turnID: turnA,
            turnNumber: 1,
            userFinalText: "什么东西越洗越脏？",
            recordedAt: baseDate
        )
        let fragB = TreasureTurnFragment(
            sessionID: sessionB,
            turnID: turnB,
            turnNumber: 2,
            userFinalText: "答案是水。",
            recordedAt: baseDate.addingTimeInterval(5)
        )
        let crossSessionCandidate = TreasureCandidate(
            kind: .riddle,
            title: "越洗越脏",
            body: "什么东西越洗越脏？",
            answer: "水",
            hint: nil,
            sourceTurnIDs: [turnA, turnB],
            sourceExcerpt: "什么东西越洗越脏？ 答案是水。",
            isExplicitlyUserOriginal: false
        )
        #expect(TreasurePolicyHost.validateCandidate(crossSessionCandidate, against: [fragA, fragB], expectedSessionID: sessionA) == false)

        let sameSessionFrag = TreasureTurnFragment(
            sessionID: sessionA,
            turnID: turnA,
            turnNumber: 1,
            userFinalText: "我考你一个谜语：什么东西越洗越脏？答案是水。",
            recordedAt: baseDate
        )
        let fabricatedBodyCandidate = TreasureCandidate(
            kind: .riddle,
            title: "越洗越脏",
            body: "这是模型虚构的谜面？",
            answer: "水",
            hint: nil,
            sourceTurnIDs: [turnA],
            sourceExcerpt: "什么东西越洗越脏？答案是水。",
            isExplicitlyUserOriginal: false
        )
        #expect(TreasurePolicyHost.validateCandidate(fabricatedBodyCandidate, against: [sameSessionFrag], expectedSessionID: sessionA) == false)

        let fabricatedAnswerCandidate = TreasureCandidate(
            kind: .riddle,
            title: "越洗越脏",
            body: "什么东西越洗越脏？",
            answer: "墨水",
            hint: nil,
            sourceTurnIDs: [turnA],
            sourceExcerpt: "什么东西越洗越脏？答案是水。",
            isExplicitlyUserOriginal: false
        )
        #expect(TreasurePolicyHost.validateCandidate(fabricatedAnswerCandidate, against: [sameSessionFrag], expectedSessionID: sessionA) == false)
    }

    // 6. Round 2 P0-1 回归：跨会话批次 0 次触发/提取 + select 仅收最近 2 条相关交付
    @Test func round2P01PreCallBatchValidationAndRecentTwoDeliveriesLimit() async {
        let clock = ControlTestClock(baseDate)
        let sessionA = fixedUUID(601)
        let sessionB = fixedUUID(602)
        let batchID = fixedUUID(603)
        let stamp = TreasureVersionStamp(
            sessionOrBatchID: batchID,
            operationGeneration: 1,
            libraryVersion: 1,
            strategyVersion: "strat-v1"
        )
        let crossSessionBatch = TreasureCollectionBatch(
            batchID: batchID,
            sessionID: sessionA,
            versionStamp: stamp,
            fragments: [
                TreasureTurnFragment(sessionID: sessionA, turnID: fixedUUID(604), turnNumber: 1, userFinalText: "第一句", recordedAt: baseDate),
                TreasureTurnFragment(sessionID: sessionB, turnID: fixedUUID(605), turnNumber: 2, userFinalText: "跨会话第二句", recordedAt: baseDate.addingTimeInterval(5)),
            ]
        )

        let triggerCalls = OSAllocatedUnfairLock(initialState: 0)
        let extractCalls = OSAllocatedUnfairLock(initialState: 0)
        let batchResult = await TreasurePolicyHost.evaluateCollection(
            batch: crossSessionBatch,
            guardReader: { TreasureCollectionGuardState(isFeatureEnabled: true, versionStamp: stamp) },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in
                    triggerCalls.withLock { $0 += 1 }
                    return .inspect
                },
                extract: { _ in
                    extractCalls.withLock { $0 += 1 }
                    return []
                },
                assess: { _ in nil },
                select: { _ in .fresh }
            )
        )
        #expect(triggerCalls.withLock { $0 } == 0)
        #expect(extractCalls.withLock { $0 } == 0)
        #expect(batchResult.extractCallCount == 0)
        #expect(batchResult.drafts.isEmpty)
        #expect(batchResult.rejectionReason == .invalidBatchInput)

        // 构造 5 条同类型历史交付，验证 select 仅收到最新 2 条
        let fourteenDays = TreasurePolicyHost.automaticRecallCooldownSeconds
        let itemID = fixedUUID(610)
        let allowedItem = makeItem(
            id: itemID,
            kind: .joke,
            title: "老笑话",
            recallPolicy: .automatic,
            createdAt: baseDate.addingTimeInterval(-fourteenDays * 3),
            strategyVersion: "strat-v1"
        )
        let deliveries: [TreasureDeliverySnapshot] = (1...5).map { idx in
            TreasureDeliverySnapshot(
                id: fixedUUID(620 + idx),
                playID: fixedUUID(630 + idx),
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: "joke-\(idx)",
                contentHash: "hash-\(idx)",
                startedAt: baseDate.addingTimeInterval(TimeInterval(-1000 + idx * 100)),
                completed: true,
                isDisabledMarker: false,
                safeShortTitle: nil
            )
        }
        let snapshot = TreasureSnapshot(
            libraryVersion: 12,
            items: [allowedItem],
            deliveries: deliveries,
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let receivedPlayIDs = OSAllocatedUnfairLock(initialState: [UUID]())
        _ = await TreasurePolicyHost.evaluateRecall(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshotReader: { _ in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: snapshot,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { input in
                    receivedPlayIDs.withLock { $0 = input.recentDeliveries.map(\.playID) }
                    return .fresh
                }
            )
        )
        #expect(receivedPlayIDs.withLock { $0 } == [fixedUUID(635), fixedUUID(634)])
    }

    // 7. Round 2 P0-2 回归：批次级「别记」不误删上一条已存收藏 A，显式撤销 A 才删 A
    @Test func round2P02BatchScopedDoNotRememberProtectsPreviousSavedItem() async {
        let sessionID = fixedUUID(701)
        let batchA = fixedUUID(702)
        let batchB = fixedUUID(703)
        let treasureA = fixedUUID(704)

        let revokedIDs = OSAllocatedUnfairLock(initialState: [UUID]())
        let cancelledBatches = OSAllocatedUnfairLock(initialState: [(UUID, UUID?)]())
        let snapshot = TreasureSnapshot(
            libraryVersion: 6,
            items: [makeItem(id: treasureA, title: "笑话A")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { snapshot },
                revokeCreatedItem: { id, _, _ in revokedIDs.withLock { $0.append(id) } },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { sid, bid in cancelledBatches.withLock { $0.append((sid, bid)) } },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )

        await coordinator.startSession(sessionID)
        await coordinator.beginShareBatch(batchA, in: sessionID)
        await coordinator.recordRecentSave(treasureID: treasureA, wasNewlyCreated: true, sessionID: sessionID, batchID: batchA)

        // 开启新批次 B 后执行 .doNotRemember()：只取消 B，0 次 revokeCreatedItem，绝不误删 A
        await coordinator.beginShareBatch(batchB, in: sessionID)
        let cancelBDefault = await coordinator.handle(.doNotRemember())
        #expect(cancelBDefault == .cancelledPendingCollection(revokedCreatedID: nil))
        #expect(revokedIDs.withLock { $0 }.isEmpty)
        #expect(cancelledBatches.withLock { $0.last?.0 == sessionID && $0.last?.1 == batchB })

        // 显式指定取消 B 同样绝不误删 A
        let cancelBExplicit = await coordinator.handle(.doNotRemember(batchID: batchB))
        #expect(cancelBExplicit == .cancelledPendingCollection(revokedCreatedID: nil))
        #expect(revokedIDs.withLock { $0 }.isEmpty)

        // 显式指定撤销匹配批次 A 时才真正删除 A
        let revokeA = await coordinator.handle(.doNotRemember(batchID: batchA))
        #expect(revokeA == .cancelledPendingCollection(revokedCreatedID: treasureA))
        #expect(revokedIDs.withLock { $0 } == [treasureA])
    }

    // 8. Round 2 P0-3 回归：多候选评估 B 撤回且返回 nil 时清零全部 drafts + .clarify beforePlay 失效返回 .discarded
    @Test func round2P03MultiCandidateWithdrawClearsDraftsAndClarifyBeforePlayDiscards() async {
        let clock = ControlTestClock(baseDate)
        let sessionID = fixedUUID(801)
        let batchID = fixedUUID(802)
        let turnID = fixedUUID(803)
        let stamp = TreasureVersionStamp(
            sessionOrBatchID: batchID,
            operationGeneration: 1,
            libraryVersion: 8,
            strategyVersion: "strat-v1"
        )
        let fragment = TreasureTurnFragment(
            sessionID: sessionID,
            turnID: turnID,
            turnNumber: 1,
            userFinalText: "我讲两个笑话：第一只企鹅摔跤了。第二只小熊睡着了。",
            recordedAt: baseDate
        )
        let batch = TreasureCollectionBatch(
            batchID: batchID,
            sessionID: sessionID,
            versionStamp: stamp,
            fragments: [fragment]
        )
        let candA = TreasureCandidate(
            kind: .joke,
            title: "企鹅摔跤",
            body: "第一只企鹅摔跤了。",
            answer: nil,
            hint: nil,
            sourceTurnIDs: [turnID],
            sourceExcerpt: "第一只企鹅摔跤了。",
            isExplicitlyUserOriginal: false
        )
        let candB = TreasureCandidate(
            kind: .joke,
            title: "小熊睡着",
            body: "第二只小熊睡着了。",
            answer: nil,
            hint: nil,
            sourceTurnIDs: [turnID],
            sourceExcerpt: "第二只小熊睡着了。",
            isExplicitlyUserOriginal: false
        )

        let withdrawn = OSAllocatedUnfairLock(initialState: false)
        let assessCount = OSAllocatedUnfairLock(initialState: 0)
        let multiResult = await TreasurePolicyHost.evaluateCollection(
            batch: batch,
            guardReader: {
                TreasureCollectionGuardState(
                    isFeatureEnabled: true,
                    isWithdrawn: withdrawn.withLock { $0 },
                    userLimit: .automatic,
                    versionStamp: stamp
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .inline([candA, candB]) },
                extract: { _ in [] },
                assess: { input in
                    let idx = assessCount.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if idx == 1 {
                        return TreasurePolicyHost.conservativeAssess(input)
                    } else {
                        withdrawn.withLock { $0 = true }
                        return nil
                    }
                },
                select: { _ in .fresh }
            )
        )
        #expect(multiResult.drafts.isEmpty)
        #expect(multiResult.rejectionReason == .withdrawn)

        // .clarify 在 beforePlay 期间候选被停用或删除 -> 返回 .discarded
        let item1 = makeItem(id: fixedUUID(811), kind: .joke, title: "小猫笑话1", recallPolicy: .automatic, strategyVersion: "strat-v1")
        let item2 = makeItem(id: fixedUUID(812), kind: .joke, title: "小猫笑话2", recallPolicy: .automatic, strategyVersion: "strat-v1")
        let initialSnap = TreasureSnapshot(
            libraryVersion: 15,
            items: [item1, item2],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let disabledAtPlaySnap = TreasureSnapshot(
            libraryVersion: 15,
            items: [
                item1,
                makeItem(id: fixedUUID(812), kind: .joke, title: "小猫笑话2", recallPolicy: .disabled, strategyVersion: "strat-v1"),
            ],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let clarifyKeys = [
            TreasureCandidateKey(id: item1.id, revision: item1.revision),
            TreasureCandidateKey(id: item2.id, revision: item2.revision),
        ]
        let clarifyDiscarded = await TreasurePolicyHost.evaluateRecall(
            request: .userShared(kind: .joke),
            snapshotReader: { checkpoint in
                TreasureRecallSnapshotState(
                    isFeatureEnabled: true,
                    snapshot: checkpoint == .beforePlay ? disabledAtPlaySnap : initialSnap,
                    operationGeneration: 1,
                    strategyVersion: "strat-v1"
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v1",
                clock: clock,
                trigger: { _ in .skip },
                extract: { _ in [] },
                assess: { _ in nil },
                select: { _ in .clarify(clarifyKeys) }
            )
        )
        #expect(clarifyDiscarded.decision == .discarded)
    }

    // 9. Round 2 P1-5 回归：同步原子门禁守卫消除 AppComposition 桥接竞态（0 次落盘且返回 .staleDiscarded）
    @Test func round2P15SyncBridgeGuardBlocksStaleControlWritesOnDisableOrSessionSwitch() async {
        let session1 = fixedUUID(901)
        let session2 = fixedUUID(902)
        let targetID = fixedUUID(903)
        let snapshot = TreasureSnapshot(
            libraryVersion: 22,
            items: [makeItem(id: targetID, title: "竞态笑话")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        struct GateState {
            var entered = false
            var waiter: CheckedContinuation<Void, Never>?
            var release: CheckedContinuation<Void, Never>?
        }

        // 子场景 A：readSnapshot 挂起期间外部同步调用 bridgeGuard.setEnabled(false)
        let disableGuard = TreasureControlBridgeGuard(isEnabled: true)
        let disableGate = OSAllocatedUnfairLock(initialState: GateState())
        let disableWrites = OSAllocatedUnfairLock(initialState: 0)
        let disableCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: {
                    await withCheckedContinuation { cont in
                        let w = disableGate.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.release = cont
                            let existing = s.waiter
                            s.waiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                    return snapshot
                },
                revokeCreatedItem: { _, _, token in
                    guard disableGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    disableWrites.withLock { $0 += 1 }
                },
                setRecallPolicy: { id, policy, _, token in
                    guard disableGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    disableWrites.withLock { $0 += 1 }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, token in
                    guard disableGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    disableWrites.withLock { $0 += 1 }
                    throw FakeStoreError.diskWriteFailed
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            ),
            bridgeGuard: disableGuard
        )
        await disableCoord.startSession(session1)
        let disableTask = Task {
            await disableCoord.handle(.explicitOnly(cue: nil, explicitTargetID: targetID))
        }
        await withCheckedContinuation { cont in
            let already = disableGate.withLock { s -> Bool in
                if s.entered { return true }
                s.waiter = cont
                return false
            }
            if already { cont.resume() }
        }
        // 同步关闭功能（不等待 Task 调度 coordinator.invalidateAll）
        disableGuard.setEnabled(false)
        disableGate.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.release
            s.release = nil
            return r
        }?.resume()
        #expect(await disableTask.value == .staleDiscarded)
        #expect(disableWrites.withLock { $0 } == 0)

        // 子场景 B：readSnapshot 挂起期间外部同步调用 bridgeGuard.startSession(session2)
        let switchGuard = TreasureControlBridgeGuard(isEnabled: true)
        let switchGate = OSAllocatedUnfairLock(initialState: GateState())
        let switchWrites = OSAllocatedUnfairLock(initialState: 0)
        let switchCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: {
                    await withCheckedContinuation { cont in
                        let w = switchGate.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.release = cont
                            let existing = s.waiter
                            s.waiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                    return snapshot
                },
                revokeCreatedItem: { _, _, token in
                    guard switchGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    switchWrites.withLock { $0 += 1 }
                },
                setRecallPolicy: { id, policy, _, token in
                    guard switchGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    switchWrites.withLock { $0 += 1 }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, token in
                    guard switchGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    switchWrites.withLock { $0 += 1 }
                    throw FakeStoreError.diskWriteFailed
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            ),
            bridgeGuard: switchGuard
        )
        await switchCoord.startSession(session1)
        let switchTask = Task {
            await switchCoord.handle(.stopTelling(cue: nil, explicitTargetID: targetID, freshPlayID: nil, safeShortTitle: nil))
        }
        await withCheckedContinuation { cont in
            let already = switchGate.withLock { s -> Bool in
                if s.entered { return true }
                s.waiter = cont
                return false
            }
            if already { cont.resume() }
        }
        // 同步切换会话（不等待 Task 调度 coordinator.startSession）
        switchGuard.startSession(session2)
        switchGate.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.release
            s.release = nil
            return r
        }?.resume()
        #expect(await switchTask.value == .staleDiscarded)
        #expect(switchWrites.withLock { $0 } == 0)
    }

    // 10. Round 2 复审边界回归：乱序 startSession/invalidateAll 不覆写 bridgeGuard + 带 batchID 的别记失败后无参重试成功
    @Test func round2EdgeOutOfOrderSessionStartAndBatchRetryDoNotRemember() async {
        let session1 = fixedUUID(950)
        let session2 = fixedUUID(951)
        let targetID = fixedUUID(952)
        let batchA = fixedUUID(953)
        let snapshot = TreasureSnapshot(
            libraryVersion: 30,
            items: [makeItem(id: targetID, title: "边界笑话")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )

        // (a) 乱序 startSession(session1, expectedEpoch: e1) 与过期 invalidateAll(expectedEpoch: e1) 在 session2 启动后到达不覆写 bridgeGuard
        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { snapshot },
                revokeCreatedItem: { _, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                },
                setRecallPolicy: { id, policy, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    throw FakeStoreError.diskWriteFailed
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            ),
            bridgeGuard: bridgeGuard
        )

        let e1 = bridgeGuard.startSession(session1)
        let e2 = bridgeGuard.startSession(session2)
        await coordinator.startSession(session2, expectedEpoch: e2)
        // 模拟 S1 迟到 Task 与旧 invalidateAll 迟到 Task
        await coordinator.startSession(session1, expectedEpoch: e1)
        await coordinator.invalidateAll(expectedEpoch: e1)

        #expect(bridgeGuard.currentSessionID == session2)
        #expect(bridgeGuard.currentEpoch == e2)
        let session2Outcome = await coordinator.handle(.explicitOnly(cue: nil, explicitTargetID: targetID))
        #expect(session2Outcome == .updatedRecallPolicy(targetID: targetID, policy: .explicitOnly))

        // (b) beginShareBatch(batchA) + recordRecentSave(..., batchID: batchA) 首次写库失败后，无参 .doNotRemember() 重试成功撤销
        let revokeAttempts = OSAllocatedUnfairLock(initialState: 0)
        let retryCoord = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { snapshot },
                revokeCreatedItem: { _, _, _ in
                    let attempt = revokeAttempts.withLock { c -> Int in
                        c += 1
                        return c
                    }
                    if attempt == 1 {
                        throw FakeStoreError.diskWriteFailed
                    }
                },
                setRecallPolicy: { id, policy, _, _ in self.makeItem(id: id, title: "x", recallPolicy: policy) },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            )
        )
        await retryCoord.startSession(session1)
        await retryCoord.beginShareBatch(batchA, in: session1)
        await retryCoord.recordRecentSave(treasureID: targetID, wasNewlyCreated: true, sessionID: session1, batchID: batchA)

        let firstAttempt = await retryCoord.handle(.doNotRemember())
        if case .failed(_, let localSuppressionActive) = firstAttempt {
            #expect(localSuppressionActive == true)
        } else {
            Issue.record("Expected .failed on first revoke attempt, got \(firstAttempt)")
        }
        #expect(revokeAttempts.withLock { $0 } == 1)

        let secondAttempt = await retryCoord.handle(.doNotRemember())
        #expect(secondAttempt == .cancelledPendingCollection(revokedCreatedID: targetID))
        #expect(revokeAttempts.withLock { $0 } == 2)
    }

    // 11. Round 3 回归：最终权限收紧回写全部草稿 + guardReader 挂起取消 + batchID/versionStamp 归属校验 + 5 步乱序快速关开同步
    @Test func round3PolicyTighteningGuardCancelBatchStampAndQuickToggleSessionSync() async throws {
        let clock = ControlTestClock(baseDate)

        // ① 候选 A 先以 .automatic 通过，评估候选 B 期间用户收紧为 .explicitOnly -> 最终返回的草稿 A 必须为 .explicitOnly
        let tightenSession = fixedUUID(960)
        let tightenBatchID = fixedUUID(961)
        let turnA = fixedUUID(962)
        let turnB = fixedUUID(963)
        let tightenStamp = TreasureVersionStamp(
            sessionOrBatchID: tightenBatchID,
            operationGeneration: 1,
            libraryVersion: 7,
            strategyVersion: "strat-v3"
        )
        let fragA = TreasureTurnFragment(
            sessionID: tightenSession,
            turnID: turnA,
            turnNumber: 1,
            userFinalText: "第一条笑话：企鹅为什么不穿裤子？因为太凉快。",
            recordedAt: baseDate
        )
        let fragB = TreasureTurnFragment(
            sessionID: tightenSession,
            turnID: turnB,
            turnNumber: 2,
            userFinalText: "第二条笑话：小熊为什么爱吃蜂蜜？因为甜甜的。",
            recordedAt: baseDate.addingTimeInterval(5)
        )
        let candA = TreasureCandidate(
            kind: .joke,
            title: "企鹅笑话",
            body: "企鹅为什么不穿裤子？因为太凉快。",
            answer: nil,
            hint: nil,
            sourceTurnIDs: [turnA],
            sourceExcerpt: "企鹅为什么不穿裤子？因为太凉快。",
            isExplicitlyUserOriginal: false
        )
        let candB = TreasureCandidate(
            kind: .joke,
            title: "小熊笑话",
            body: "小熊为什么爱吃蜂蜜？因为甜甜的。",
            answer: nil,
            hint: nil,
            sourceTurnIDs: [turnB],
            sourceExcerpt: "小熊为什么爱吃蜂蜜？因为甜甜的。",
            isExplicitlyUserOriginal: false
        )
        let tightenBatch = TreasureCollectionBatch(
            batchID: tightenBatchID,
            sessionID: tightenSession,
            versionStamp: tightenStamp,
            fragments: [fragA, fragB]
        )
        let currentLimit = OSAllocatedUnfairLock(initialState: RecallPolicy.automatic)
        let tightenResult = await TreasurePolicyHost.evaluateCollection(
            batch: tightenBatch,
            guardReader: {
                TreasureCollectionGuardState(
                    isFeatureEnabled: true,
                    userLimit: currentLimit.withLock { $0 },
                    versionStamp: tightenStamp
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v3",
                clock: clock,
                trigger: { _ in .inline([candA, candB]) },
                extract: { _ in [] },
                assess: { input in
                    if input.candidate.title == "小熊笑话" {
                        currentLimit.withLock { $0 = .explicitOnly }
                    }
                    return TreasureAssessment(
                        allowSave: true,
                        suggestedPolicy: .automatic,
                        riskReasons: [],
                        evidenceTurnIDs: input.candidate.sourceTurnIDs,
                        strategyVersion: input.strategyVersion,
                        score: nil
                    )
                },
                select: { _ in .fresh }
            )
        )
        #expect(tightenResult.rejectionReason == nil)
        #expect(tightenResult.drafts.count == 2)
        #expect(tightenResult.drafts[0].candidate.title == "企鹅笑话")
        #expect(tightenResult.drafts[0].effectivePolicy == .explicitOnly)
        #expect(tightenResult.drafts[1].candidate.title == "小熊笑话")
        #expect(tightenResult.drafts[1].effectivePolicy == .explicitOnly)

        // ② guardReader() 挂起期间 Task 被取消 -> 立即返回 .cancelled，0 次调用 trigger 且不返回可提交草稿
        struct GuardSuspension {
            var entered = false
            var enteredWaiter: CheckedContinuation<Void, Never>?
            var releaseGate: CheckedContinuation<Void, Never>?
        }
        let guardSusp = OSAllocatedUnfairLock(initialState: GuardSuspension())
        let triggerCallsOnCancel = OSAllocatedUnfairLock(initialState: 0)
        let cancelTask = Task {
            await TreasurePolicyHost.evaluateCollection(
                batch: tightenBatch,
                guardReader: {
                    await withCheckedContinuation { cont in
                        let w = guardSusp.withLock { s -> CheckedContinuation<Void, Never>? in
                            s.entered = true
                            s.releaseGate = cont
                            let existing = s.enteredWaiter
                            s.enteredWaiter = nil
                            return existing
                        }
                        w?.resume()
                    }
                    return TreasureCollectionGuardState(
                        isFeatureEnabled: true,
                        userLimit: .automatic,
                        versionStamp: tightenStamp
                    )
                },
                capabilities: TreasureCapabilities(
                    strategyVersion: "strat-v3",
                    clock: clock,
                    trigger: { _ in
                        triggerCallsOnCancel.withLock { $0 += 1 }
                        return .inline([candA])
                    },
                    extract: { _ in [] },
                    assess: { input in TreasurePolicyHost.conservativeAssess(input) },
                    select: { _ in .fresh }
                )
            )
        }
        await withCheckedContinuation { cont in
            let already = guardSusp.withLock { s -> Bool in
                if s.entered { return true }
                s.enteredWaiter = cont
                return false
            }
            if already { cont.resume() }
        }
        cancelTask.cancel()
        guardSusp.withLock { s -> CheckedContinuation<Void, Never>? in
            let r = s.releaseGate
            s.releaseGate = nil
            return r
        }?.resume()
        let cancelledResult = await cancelTask.value
        #expect(cancelledResult.rejectionReason == .cancelled)
        #expect(cancelledResult.drafts.isEmpty)
        #expect(triggerCallsOnCancel.withLock { $0 } == 0)

        // ③ batch.batchID != batch.versionStamp.sessionOrBatchID -> 在 .trigger 前返回 .invalidBatchInput，trigger/extract 均 0 次调用
        let mismatchedStamp = TreasureVersionStamp(
            sessionOrBatchID: fixedUUID(969),
            operationGeneration: 1,
            libraryVersion: 7,
            strategyVersion: "strat-v3"
        )
        let mismatchedBatch = TreasureCollectionBatch(
            batchID: tightenBatchID,
            sessionID: tightenSession,
            versionStamp: mismatchedStamp,
            fragments: [fragA]
        )
        let mismatchTriggerCalls = OSAllocatedUnfairLock(initialState: 0)
        let mismatchExtractCalls = OSAllocatedUnfairLock(initialState: 0)
        let mismatchResult = await TreasurePolicyHost.evaluateCollection(
            batch: mismatchedBatch,
            guardReader: {
                TreasureCollectionGuardState(
                    isFeatureEnabled: true,
                    userLimit: .automatic,
                    versionStamp: mismatchedStamp
                )
            },
            capabilities: TreasureCapabilities(
                strategyVersion: "strat-v3",
                clock: clock,
                trigger: { _ in
                    mismatchTriggerCalls.withLock { $0 += 1 }
                    return .inspect
                },
                extract: { _ in
                    mismatchExtractCalls.withLock { $0 += 1 }
                    return [candA]
                },
                assess: { input in TreasurePolicyHost.conservativeAssess(input) },
                select: { _ in .fresh }
            )
        )
        #expect(mismatchResult.rejectionReason == .invalidBatchInput)
        #expect(mismatchResult.drafts.isEmpty)
        #expect(mismatchResult.stages == [.initialGuard])
        #expect(mismatchTriggerCalls.withLock { $0 } == 0)
        #expect(mismatchExtractCalls.withLock { $0 } == 0)

        // ④ 5 步乱序快速关开场景：Session A 活跃 -> bridgeGuard.startSession(B) 得 e1 -> bridgeGuard.setEnabled(false) 得 e2
        //    -> 先执行 coordinator.invalidateAll(expectedEpoch: e2) -> 再执行 coordinator.startSession(B, expectedEpoch: e1)
        //    -> bridgeGuard.setEnabled(true) -> 在 Session B 上执行控制指令必须正常执行并成功（绝不卡死在 .staleDiscarded）
        let sessionA = fixedUUID(970)
        let sessionB = fixedUUID(971)
        let targetID = fixedUUID(972)
        let controlSnapshot = TreasureSnapshot(
            libraryVersion: 40,
            items: [makeItem(id: targetID, title: "快速关开测试笑话")],
            deliveries: [],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)
        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: { controlSnapshot },
                revokeCreatedItem: { _, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                },
                setRecallPolicy: { id, policy, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    return self.makeItem(id: id, title: "x", recallPolicy: policy)
                },
                disableFreshDelivery: { _, _, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    throw FakeStoreError.diskWriteFailed
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, _ in }
            ),
            bridgeGuard: bridgeGuard
        )

        // Step 0: Session A 活跃
        let e0 = bridgeGuard.startSession(sessionA)
        await coordinator.startSession(sessionA, expectedEpoch: e0)
        // Step 1: bridgeGuard.startSession(B) 得 e1
        let e1 = bridgeGuard.startSession(sessionB)
        // Step 2: bridgeGuard.setEnabled(false) 得 e2
        let e2 = bridgeGuard.setEnabled(false)
        // Step 3: 先执行 coordinator.invalidateAll(expectedEpoch: e2)
        await coordinator.invalidateAll(expectedEpoch: e2)
        // Step 4: 再执行 coordinator.startSession(B, expectedEpoch: e1)
        await coordinator.startSession(sessionB, expectedEpoch: e1)
        // Step 5: bridgeGuard.setEnabled(true) 并在 Session B 上执行控制指令
        bridgeGuard.setEnabled(true)
        let outcomeOnB = await coordinator.handle(.explicitOnly(cue: nil, explicitTargetID: targetID))
        #expect(outcomeOnB == .updatedRecallPolicy(targetID: targetID, policy: .explicitOnly))
    }

    // 12. P1-2 回归：空箱新作执行 .forget(freshPlayID:) 持久化停用并引导设置页删除；写库失败仍保持本地抑制
    @Test func p12ForgetFreshDeliveryPersistsDisableAndLocallySuppressesOnWriteFailure() async {
        let sessionID = fixedUUID(970)
        let freshPlayOK = fixedUUID(971)
        let freshPlayFail = fixedUUID(972)
        let disabledPlayIDs = OSAllocatedUnfairLock(initialState: [UUID]())
        let invalidatedPlayIDs = OSAllocatedUnfairLock(initialState: [UUID]())
        let shouldFailWrite = OSAllocatedUnfairLock(initialState: false)
        let bridgeGuard = TreasureControlBridgeGuard(isEnabled: true)

        let coordinator = TreasureControlCoordinator(
            hooks: TreasureControlHooks(
                readSnapshot: {
                    TreasureSnapshot(
                        libraryVersion: 3,
                        items: [],
                        deliveries: [],
                        preferences: [],
                        invitationState: TreasureInvitationStateSnapshot()
                    )
                },
                revokeCreatedItem: { _, _, _ in },
                setRecallPolicy: { id, policy, _, _ in
                    self.makeItem(id: id, title: "unused", recallPolicy: policy)
                },
                disableFreshDelivery: { playID, shortTitle, _, token in
                    guard bridgeGuard.isValid(token) else { throw TreasureControlBridgeError.staleOrDisabled }
                    if shouldFailWrite.withLock({ $0 }) {
                        throw FakeStoreError.diskWriteFailed
                    }
                    disabledPlayIDs.withLock { $0.append(playID) }
                    return TreasureDeliverySnapshot(
                        id: playID,
                        playID: playID,
                        kind: .joke,
                        source: .fresh,
                        primaryTreasureID: nil,
                        sourceRefs: [],
                        structureKey: "fresh-sk",
                        contentHash: "fresh-ch",
                        startedAt: self.baseDate,
                        completed: true,
                        isDisabledMarker: true,
                        safeShortTitle: shortTitle
                    )
                },
                cancelPendingCollection: { _, _ in },
                invalidateActivePlaybackAndContext: { _, playID in
                    if let playID {
                        invalidatedPlayIDs.withLock { $0.append(playID) }
                    }
                }
            ),
            bridgeGuard: bridgeGuard
        )
        let epoch = bridgeGuard.startSession(sessionID)
        await coordinator.startSession(sessionID, expectedEpoch: epoch)

        let okOutcome = await coordinator.handle(
            .forget(cue: nil, explicitTargetID: nil, freshPlayID: freshPlayOK, safeShortTitle: "空箱新笑话")
        )
        #expect(okOutcome == .disabledAndGuideToSettings(targetID: freshPlayOK, guidance: TreasureControlCoordinator.forgetGuidanceText))
        #expect(disabledPlayIDs.withLock { $0 } == [freshPlayOK])
        #expect(invalidatedPlayIDs.withLock { $0 } == [freshPlayOK])
        #expect(await coordinator.isSuppressed(playID: freshPlayOK) == true)

        shouldFailWrite.withLock { $0 = true }
        let failOutcome = await coordinator.handle(
            .forget(cue: nil, explicitTargetID: nil, freshPlayID: freshPlayFail, safeShortTitle: "写失败新作")
        )
        if case .failed(let message, let localSuppressionActive) = failOutcome {
            #expect(localSuppressionActive == true)
            #expect(message.contains("设置"))
        } else {
            Issue.record("Expected .failed with localSuppressionActive, got \(failOutcome)")
        }
        #expect(await coordinator.isSuppressed(playID: freshPlayFail) == true)
        #expect(invalidatedPlayIDs.withLock { $0.contains(freshPlayFail) })
    }
}

extension TreasureControlTests {
    @Test func withdrawalBeforeGenreRequiresCurrentSessionAndBatch() {
        let session = fixedUUID(1), batch = fixedUUID(2), other = fixedUUID(3)
        let bridge = TreasureControlBridgeGuard()
        bridge.startSession(session)
        bridge.begin(batch, session: session)
        let scope = bridge.scope(for: batch)
        #expect(!bridge.withdrawIfMatching(batch: other, session: session, requestedKind: nil))
        #expect(!bridge.withdrawIfMatching(batch: batch, session: other, requestedKind: nil))
        #expect(!bridge.withdrawIfMatching(batch: batch, session: session, requestedKind: .story))
        #expect(scope.limit(.automatic) == .automatic)
        #expect(bridge.withdrawIfMatching(batch: batch, session: session, requestedKind: nil))
        bridge.confirmKind(.story, batch: batch, session: session)
        #expect(scope.limit(.automatic) == nil)
        bridge.begin(other, session: session)
        #expect(!bridge.withdrawIfMatching(batch: batch, session: session, requestedKind: nil))
        #expect(bridge.limit(for: other, fallback: .automatic) == .automatic)
    }

    @Test func lateOldSaveCannotDisplaceNewBatch() async {
        let old = fixedUUID(9), current = fixedUUID(10), session = fixedUUID(1)
        let snapshot = TreasureSnapshot(libraryVersion: 3, items: [makeItem(id: current, title: "当前")],
            deliveries: [], preferences: [], invitationState: .init())
        let control = TreasureControlCoordinator(hooks: .init(readSnapshot: { snapshot },
            revokeCreatedItem: { _, _, _ in }, setRecallPolicy: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
            disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
            cancelPendingCollection: { _, _ in }, invalidateActivePlaybackAndContext: { _, _ in }))
        await control.startSession(session)
        await control.beginShareBatch(current, in: session)
        await control.recordRecentSave(treasureID: current, wasNewlyCreated: true, sessionID: session, batchID: current)
        await control.recordRecentSave(treasureID: old, wasNewlyCreated: true, sessionID: session, batchID: old)
        #expect(await control.handle(.doNotRemember()) == .cancelledPendingCollection(revokedCreatedID: current))
    }
}

extension TreasureControlTests {
    @Test func commitReceiptDuringCancellationBarrier() async {
        for (created, version) in [(true, 1), (false, 1), (true, 2)] {
            let session = fixedUUID(1), batch = fixedUUID(2), item = fixedUUID(3)
            let bridge = TreasureControlBridgeGuard()
            let snapshot = TreasureSnapshot(libraryVersion: Int64(version), items: [makeItem(id: item, title: "当前")],
                deliveries: [], preferences: [], invitationState: .init())
            let revoked = OSAllocatedUnfairLock(initialState: 0)
            let control = TreasureControlCoordinator(hooks: .init(readSnapshot: { snapshot },
                revokeCreatedItem: { _, _, _ in revoked.withLock { $0 += 1 } },
                setRecallPolicy: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                disableFreshDelivery: { _, _, _, _ in throw FakeStoreError.diskWriteFailed },
                cancelPendingCollection: { _, _ in
                    bridge.record(.init(id: item, revision: 1, library: 1, created: created, corrected: false),
                                  batch: batch, session: session)
                }, invalidateActivePlaybackAndContext: { _, _ in }), bridgeGuard: bridge)
            await control.startSession(session)
            bridge.begin(batch, session: session)
            _ = await control.handle(.doNotRemember())
            #expect(revoked.withLock { $0 == (created && version == 1 ? 1 : 0) })
            #expect(bridge.limit(for: batch, fallback: .automatic) == nil)
        }
    }
}
