import Foundation
import MMCore
import os
import Testing
@testable import MMMemory

private final class MutableTestClock: MMCore.Clock, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: Date())

    init(_ initial: Date) {
        lock.withLock { $0 = initial }
    }

    var now: Date {
        lock.withLock { $0 }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@MainActor
struct TreasureIsolationTests {
    private let baseDate = Date(timeIntervalSince1970: 1_771_000_000)

    private func fixedUUID(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0001-%012d", n))!
    }

    private func makeTurn(
        _ n: Int,
        userText: String,
        assistantText: String = "好的",
        at date: Date? = nil
    ) -> RecordedTurn {
        let start = date ?? baseDate.addingTimeInterval(TimeInterval(n * 10))
        return RecordedTurn(
            id: fixedUUID(n),
            startedAt: start,
            endedAt: start.addingTimeInterval(2),
            userText: userText,
            userEmotion: "happy",
            assistantText: assistantText,
            assistantEmotions: ["happy"],
            wasInterrupted: false,
            answerLatencyMs: 120
        )
    }

    // 1. onRecordingEvent -> TreasureRecordingGate -> TurnRecorder.enqueue 跨 rolling、final 与上下文重建零泄漏
    @Test func isolatesEntertainmentAndShareTurnsAcrossRollingFinalAndSessionContext() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let sealedBatches = OSAllocatedUnfairLock(initialState: [SealedShareBatch]())

        let secretRiddle = "什么东西越洗越脏？秘密谜底是水。"
        let secretJoke = "一只猫走进咖啡馆讲了个绝密冷笑话。"
        let withdrawnText = "刚才那个别记，秘密撤回内容。"

        let sessionID = fixedUUID(10)
        let ordinary1 = makeTurn(1, userText: "我今天养了一只小狗叫布丁", assistantText: "布丁好可爱！")
        let shareTurn = makeTurn(2, userText: secretRiddle, assistantText: "哈哈我记下了")
        let entertainmentTurn = makeTurn(3, userText: secretJoke, assistantText: "太好笑了")
        let withdrawnTurn = makeTurn(4, userText: withdrawnText, assistantText: "好的不记")
        let ordinary2 = makeTurn(5, userText: "周末打算带布丁去海边", assistantText: "听起来真棒")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { true },
            currentLibraryVersion: { 0 },
            classifyTurn: { _, turn in
                switch turn.id {
                case shareTurn.id: .pendingShare(userExcerpt: turn.userText)
                case entertainmentTurn.id: .entertainmentIsolated
                case withdrawnTurn.id: .refusedOrWithdrawn
                default: .ordinary
                }
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { batch in sealedBatches.withLock { $0.append(batch) } }
        )

        gate.handle(.sessionStarted(sessionID, baseDate))
        gate.handle(.turnFinished(sessionID, ordinary1))
        gate.handle(.turnFinished(sessionID, shareTurn))
        gate.handle(.turnFinished(sessionID, entertainmentTurn))
        gate.handle(.turnFinished(sessionID, withdrawnTurn))
        gate.handle(.turnFinished(sessionID, ordinary2))
        try await recorder.flush()

        // 仅前后两条普通轮入库，顺序保持
        let savedTurns = try store.turns(in: sessionID).map(\.turn)
        #expect(savedTurns == [ordinary1, ordinary2])

        // rolling 维护请求与结果零包含娱乐正文与谜底
        let rollingExtraction = MemoryExtraction(
            summary: "用户养了一只叫布丁的小狗，计划周末去海边。",
            facts: [ExtractedFact(category: "relationship", key: "pet_dog", content: "养了一只小狗叫布丁")],
            obsolete: []
        )
        let finalExtraction = MemoryExtraction(
            summary: "用户分享了小狗布丁和周末去海边的计划。",
            facts: [ExtractedFact(category: "relationship", key: "pet_dog", content: "养了一只小狗叫布丁")],
            obsolete: []
        )
        let provider = ScriptedTextLLMProvider([
            .data(try JSONEncoder().encode(rollingExtraction)),
            .data(try JSONEncoder().encode(finalExtraction)),
        ])
        let maintenance = MemoryMaintenance(store: store, provider: provider)
        #expect(try await maintenance.maintain(sessionID: sessionID, kind: "rolling", recorder: recorder).committed)

        gate.handle(.sessionEnded(sessionID, baseDate.addingTimeInterval(100)))
        try await recorder.flush()
        #expect(try await maintenance.maintain(sessionID: sessionID, kind: "final", recorder: recorder).committed)

        let calls = await provider.calls
        #expect(calls.count == 2)
        for call in calls {
            #expect(!call.user.contains("越洗越脏"))
            #expect(!call.user.contains("绝密冷笑话"))
            #expect(!call.user.contains("秘密撤回内容"))
            #expect(call.user.contains("布丁"))
        }

        // SessionContextBuilder 输出零泄漏
        let context = try SessionContextBuilder().build(
            personaInstructions: "你是小瓜",
            facts: try store.memoryFacts(),
            summaries: try store.memorySummaries(),
            currentSessionID: sessionID,
            moodTrend: MoodTrend.calculate(sessions: try store.moodSessions()),
            recentTurns: savedTurns
        )
        let instructions = context.extraInstructions ?? ""
        #expect(instructions.contains("布丁"))
        #expect(!instructions.contains("越洗越脏"))
        #expect(!instructions.contains("绝密冷笑话"))
        #expect(!instructions.contains("秘密撤回内容"))
        #expect(sealedBatches.withLock { $0.isEmpty })
    }

    // 2. 混合轮可分 vs 不可分；超 12 轮 / 3000 字；5 分钟空闲超时；崩溃恢复；正常封口
    @Test func mixedTurnSeparationDraftLimitsTimeoutSealingAndCrashRecovery() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mm-gate-crash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "crash.store")

        let clock = MutableTestClock(baseDate)
        let sessionID = fixedUUID(20)
        let sealed = OSAllocatedUnfairLock(initialState: [SealedShareBatch]())

        do {
            let store = try MemoryStore(url: url)
            let recorder = TurnRecorder(store: store, vendor: "fixture")

            let separableTurn = makeTurn(21, userText: "我明天出差，顺便给你讲个笑话：企鹅不穿裤子")
            let strippedOrdinary = makeTurn(21, userText: "我明天出差", assistantText: "一路顺风")
            let inseparableTurn = makeTurn(22, userText: "一边说心事一边混着讲不可拆分的谜语")
            let draftTurnBeforeCrash = makeTurn(23, userText: "我再讲一个未封口草稿谜语")

            let gate = TreasureRecordingGate(
                clock: clock,
                isFeatureEnabled: { true },
                currentLibraryVersion: { 0 },
                classifyTurn: { _, turn in
                    switch turn.id {
                    case separableTurn.id:
                        .mixed(ordinaryTurn: strippedOrdinary, shareUserExcerpt: "企鹅不穿裤子")
                    case inseparableTurn.id:
                        .mixed(ordinaryTurn: nil, shareUserExcerpt: nil)
                    case draftTurnBeforeCrash.id:
                        .pendingShare(userExcerpt: turn.userText)
                    default:
                        .ordinary
                    }
                },
                forwardToRecorder: { recorder.enqueue($0) },
                onBatchSealed: { batch in sealed.withLock { $0.append(batch) } }
            )

            gate.handle(.sessionStarted(sessionID, baseDate))
            gate.handle(.turnFinished(sessionID, separableTurn))
            gate.handle(.turnFinished(sessionID, inseparableTurn))
            gate.handle(.turnFinished(sessionID, draftTurnBeforeCrash))
            try await recorder.flush()

            // 仅剥离后的普通部分入库；不可分混合轮与未封口草稿不入库
            let turns = try store.turns(in: sessionID).map(\.turn)
            #expect(turns == [strippedOrdinary])
            #expect(gate.currentDraft(for: sessionID)?.userTurnIDs == [separableTurn.id, draftTurnBeforeCrash.id])
        }

        // 模拟崩溃重启：仅已提交普通轮恢复，内存草稿零泄漏
        let reopened = try MemoryStore(url: url)
        #expect(try reopened.recoverOpenSessions() == 1)
        let recoveredTurns = try reopened.turns(in: sessionID).map(\.turn)
        #expect(recoveredTurns.count == 1)
        #expect(recoveredTurns[0].userText == "我明天出差")
        #expect(!recoveredTurns[0].userText.contains("企鹅不穿裤子"))
        #expect(!recoveredTurns[0].userText.contains("未封口草稿谜语"))

        // 测试超 12 轮与超 3000 字废弃草稿（不截断、不漏入普通记忆）
        let memStore = try MemoryStore(inMemory: true)
        let memRecorder = TurnRecorder(store: memStore, vendor: "fixture")
        sealed.withLock { $0.removeAll() }
        let limitSession = fixedUUID(30)
        let limitGate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { true },
            currentLibraryVersion: { 7 },
            classifyTurn: { _, turn in .pendingShare(userExcerpt: turn.userText) },
            forwardToRecorder: { memRecorder.enqueue($0) },
            onBatchSealed: { batch in sealed.withLock { $0.append(batch) } }
        )
        limitGate.handle(.sessionStarted(limitSession, clock.now))
        for i in 1...13 {
            limitGate.handle(.turnFinished(limitSession, makeTurn(100 + i, userText: "分段\(i)")))
        }
        limitGate.handle(.sessionEnded(limitSession, clock.now.addingTimeInterval(60)))
        try await memRecorder.flush()
        #expect(sealed.withLock { $0.isEmpty })
        #expect(try memStore.turns(in: limitSession).isEmpty)

        // 超 3000 字
        let charSession = fixedUUID(31)
        limitGate.handle(.sessionStarted(charSession, clock.now))
        limitGate.handle(.turnFinished(charSession, makeTurn(201, userText: String(repeating: "字", count: 3001))))
        limitGate.handle(.sessionEnded(charSession, clock.now.addingTimeInterval(60)))
        try await memRecorder.flush()
        #expect(sealed.withLock { $0.isEmpty })
        #expect(try memStore.turns(in: charSession).isEmpty)

        // 5 分钟空闲超时清除未封口草稿
        let timeoutSession = fixedUUID(32)
        limitGate.handle(.sessionStarted(timeoutSession, clock.now))
        limitGate.handle(.turnFinished(timeoutSession, makeTurn(301, userText: "半截笑话")))
        #expect(limitGate.currentDraft(for: timeoutSession) != nil)
        clock.advance(by: 301)
        limitGate.handle(.sessionEnded(timeoutSession, clock.now))
        try await memRecorder.flush()
        #expect(sealed.withLock { $0.isEmpty })
        #expect(limitGate.currentDraft(for: timeoutSession) == nil)
        #expect(try memStore.turns(in: timeoutSession).isEmpty)

        // 合规完整草稿正常封口为 SealedShareBatch
        let validSession = fixedUUID(33)
        let validTurn = makeTurn(302, userText: "什么东西越洗越脏？答案是水。")
        limitGate.handle(.sessionStarted(validSession, clock.now))
        limitGate.handle(.turnFinished(validSession, validTurn))
        limitGate.markDraftComplete(for: validSession, recallLimit: .explicitOnly)
        limitGate.handle(.sessionEnded(validSession, clock.now.addingTimeInterval(10)))
        try await memRecorder.flush()
        let sealedList = sealed.withLock { $0 }
        #expect(sealedList.count == 1)
        #expect(sealedList[0].sessionID == validSession)
        #expect(sealedList[0].libraryVersion == 7)
        #expect(sealedList[0].userTurnIDs == [validTurn.id])
        #expect(sealedList[0].recallLimit == .explicitOnly)
    }

    // 3. 功能关闭不回流已隔离/撤回轮；0 普通轮不建空摘要；012 导出导入隔离
    @Test func disabledFeatureNeverLeaksIsolatedTurnsZeroOrdinarySessionNotPendingAndArchiveIsolated() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let featureEnabled = OSAllocatedUnfairLock(initialState: true)

        let sessionID = fixedUUID(40)
        let isolatedTurn = makeTurn(41, userText: "纯娱乐笑话不进普通记忆")
        let withdrawnTurn = makeTurn(42, userText: "撤回的谜语")
        let postDisableIsolated = makeTurn(43, userText: "关闭后仍被标记隔离的娱乐轮")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { featureEnabled.withLock { $0 } },
            currentLibraryVersion: { 0 },
            classifyTurn: { _, turn in
                switch turn.id {
                case isolatedTurn.id, postDisableIsolated.id: .entertainmentIsolated
                case withdrawnTurn.id: .refusedOrWithdrawn
                default: .ordinary
                }
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { _ in }
        )

        gate.handle(.sessionStarted(sessionID, baseDate))
        gate.handle(.turnFinished(sessionID, isolatedTurn))
        gate.handle(.turnFinished(sessionID, withdrawnTurn))

        // 关闭功能并失效门控
        featureEnabled.withLock { $0 = false }
        gate.invalidateAll(reason: "feature_disabled")
        gate.handle(.turnFinished(sessionID, postDisableIsolated))
        gate.handle(.sessionEnded(sessionID, baseDate.addingTimeInterval(30)))
        try await recorder.flush()

        // 0 普通轮：turns 为空，且 pendingMemorySessionIDs 为空（不强建空 004 摘要请求）
        #expect(try store.turns(in: sessionID).isEmpty)
        #expect(try store.pendingMemorySessionIDs().isEmpty)

        // 写入一条百宝箱 + 一条普通事实，验证 012 导出 JSON 不含百宝箱且导入不建百宝箱
        _ = try store.saveTreasure(
            TreasureSaveRequest(
                id: fixedUUID(44),
                kind: .riddle,
                title: "绝密百宝箱标题",
                body: "绝密百宝箱正文",
                answer: "绝密百宝箱谜底",
                sourceSessionID: sessionID,
                sourceTurnIDs: [isolatedTurn.id],
                sourceExcerpt: "绝密百宝箱正文",
                assessmentStrategyVersion: "phase2-baseline-v1"
            ),
            expectedLibraryVersion: 0,
            at: baseDate
        )
        try store.insert(StoredFact(
            id: fixedUUID(45),
            category: "preference",
            key: "tea",
            content: "喜欢喝乌龙茶",
            sourceSessionID: sessionID,
            createdAt: baseDate,
            lastConfirmedAt: baseDate,
            isObsolete: false
        ))

        let archive = try store.exportArchive(now: baseDate)
        let encoded = try MemoryArchiveCodec.encode(archive)
        let jsonText = String(decoding: encoded, as: UTF8.self)
        #expect(jsonText.contains("乌龙茶"))
        #expect(!jsonText.contains("绝密百宝箱标题"))
        #expect(!jsonText.contains("绝密百宝箱正文"))
        #expect(!jsonText.contains("绝密百宝箱谜底"))

        let targetStore = try MemoryStore(inMemory: true)
        let decoded = try MemoryArchiveCodec.decode(encoded, now: baseDate)
        let importResult = try targetStore.importArchive(decoded, at: baseDate)
        #expect(importResult.factsInserted == 1)
        #expect(try targetStore.treasureTableCounts().isEmpty == true)
    }

    // 4. resolvePendingAsOrdinary 误判按原序释放 vs 已被隔离/越序拒绝回流
    @Test func resolvePendingAsOrdinaryReleasesInOrderOnlyWhenNotBypassedOrIsolated() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let sessionID = fixedUUID(50)
        let pendingTurn = makeTurn(51, userText: "误判成分享的普通话")
        let nextOrdinary = makeTurn(52, userText: "下一句普通话")
        let session2 = fixedUUID(53)
        let pending2 = makeTurn(54, userText: "将被撤回的草稿")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { true },
            currentLibraryVersion: { 0 },
            classifyTurn: { _, turn in
                (turn.id == pendingTurn.id || turn.id == pending2.id)
                    ? .pendingShare(userExcerpt: turn.userText)
                    : .ordinary
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { _ in }
        )

        gate.handle(.sessionStarted(sessionID, baseDate))
        gate.handle(.turnFinished(sessionID, pendingTurn))
        try await recorder.flush()
        #expect(try store.turns(in: sessionID).isEmpty)

        // 尚未被后续普通轮越过时释放成功
        let released = gate.resolvePendingAsOrdinary(sessionID: sessionID)
        #expect(released == true)
        gate.handle(.turnFinished(sessionID, nextOrdinary))
        try await recorder.flush()
        #expect(try store.turns(in: sessionID).map(\.turn) == [pendingTurn, nextOrdinary])

        // 撤回/失效后禁止回流
        gate.handle(.sessionStarted(session2, baseDate))
        gate.handle(.turnFinished(session2, pending2))
        gate.invalidateAll(reason: "withdrawn")
        #expect(gate.resolvePendingAsOrdinary(sessionID: session2) == false)
        try await recorder.flush()
        #expect(try store.turns(in: session2).isEmpty)
    }

    // 5. Round 1 复审回归：mixed 越过未决 heldTurns 禁倒序回流 + 未调 invalidateAll 关闭功能清理旧草稿
    @Test func mixedBypassAndFeatureDisableWithoutInvalidatePreventOutOfOrderOrStaleRelease() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let enabled = OSAllocatedUnfairLock(initialState: true)

        // (a) heldTurn 先进入 pendingShare，随后 mixed(ordinaryTurn: nonNil) 提前转发普通部分 -> 旧 heldTurn 严禁倒序释放
        let s1 = fixedUUID(60)
        let heldTurn = makeTurn(61, userText: "暂留疑似分享")
        let mixedTurn = makeTurn(62, userText: "我明天开会，顺便讲个笑话")
        let strippedOrdinary = makeTurn(62, userText: "我明天开会")

        let s2 = fixedUUID(63)
        let preDisablePending = makeTurn(64, userText: "关闭前未决草稿")
        let postDisableOrdinary = makeTurn(65, userText: "关闭后的普通对话")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { enabled.withLock { $0 } },
            currentLibraryVersion: { 0 },
            classifyTurn: { _, turn in
                switch turn.id {
                case heldTurn.id, preDisablePending.id:
                    .pendingShare(userExcerpt: turn.userText)
                case mixedTurn.id:
                    .mixed(ordinaryTurn: strippedOrdinary, shareUserExcerpt: "顺便讲个笑话")
                default:
                    .ordinary
                }
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { _ in }
        )

        gate.handle(.sessionStarted(s1, baseDate))
        gate.handle(.turnFinished(s1, heldTurn))
        gate.handle(.turnFinished(s1, mixedTurn))
        #expect(gate.resolvePendingAsOrdinary(sessionID: s1) == false)
        try await recorder.flush()
        #expect(try store.turns(in: s1).map(\.turn) == [strippedOrdinary])

        // (b) isFeatureEnabled 翻 false（未调用 invalidateAll）后收到普通轮 -> 立即清理旧草稿且不允许之后回流
        gate.handle(.sessionStarted(s2, baseDate))
        gate.handle(.turnFinished(s2, preDisablePending))
        #expect(gate.currentDraft(for: s2) != nil)
        enabled.withLock { $0 = false }
        gate.handle(.turnFinished(s2, postDisableOrdinary))
        #expect(gate.currentDraft(for: s2) == nil)
        #expect(gate.resolvePendingAsOrdinary(sessionID: s2) == false)
        try await recorder.flush()
        #expect(try store.turns(in: s2).map(\.turn) == [postDisableOrdinary])
    }

    // 6. P0-1 回归：超时/关闭态禁释放、已隔离轮重分类拦截、sourceVersion 递增、敏感阻断与 cancelPendingCollection
    @Test func p0GateSecurityTimeoutDisableReclassificationSourceVersionSensitiveBlockAndCancel() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let enabled = OSAllocatedUnfairLock(initialState: true)
        let sealed = OSAllocatedUnfairLock(initialState: [SealedShareBatch]())
        let reclassifyAsOrdinary = OSAllocatedUnfairLock(initialState: false)
        let reclassifyAsMixed = OSAllocatedUnfairLock(initialState: false)

        let timeoutSession = fixedUUID(70)
        let timeoutTurn = makeTurn(71, userText: "超时疑似分享")

        let disableSession = fixedUUID(72)
        let disableTurn = makeTurn(73, userText: "关闭前疑似分享")

        let reclassSession = fixedUUID(74)
        let isolatedTurn = makeTurn(75, userText: "曾被隔离的娱乐笑话")
        let isolatedMixedTurn = makeTurn(76, userText: "曾被隔离的混合轮")

        let versionSession = fixedUUID(77)
        let frag1 = makeTurn(78, userText: "第一段分享")
        let frag2 = makeTurn(79, userText: "第二段分享")
        let frag3 = makeTurn(80, userText: "第三段分享")

        let sensitiveSession = fixedUUID(81)
        let sensitiveTurn = makeTurn(82, userText: "包含敏感内容的草稿")

        let cancelSession = fixedUUID(83)
        let cancelTurn1 = makeTurn(84, userText: "准备取消的草稿1")
        let cancelTurn2 = makeTurn(85, userText: "取消后的新分享")
        let withdrawTurn = makeTurn(86, userText: "刚才那个别记")
        let cancelTurn3 = makeTurn(87, userText: "撤回后的下一条新分享")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { enabled.withLock { $0 } },
            currentLibraryVersion: { 11 },
            classifyTurn: { _, turn in
                switch turn.id {
                case timeoutTurn.id, disableTurn.id, frag1.id, frag2.id, frag3.id, sensitiveTurn.id, cancelTurn1.id, cancelTurn2.id, cancelTurn3.id:
                    .pendingShare(userExcerpt: turn.userText)
                case withdrawTurn.id:
                    .refusedOrWithdrawn
                case isolatedTurn.id:
                    reclassifyAsOrdinary.withLock { $0 } ? .ordinary : .entertainmentIsolated
                case isolatedMixedTurn.id:
                    reclassifyAsMixed.withLock { $0 }
                        ? .mixed(ordinaryTurn: isolatedMixedTurn, shareUserExcerpt: nil)
                        : .entertainmentIsolated
                default:
                    .ordinary
                }
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { batch in sealed.withLock { $0.append(batch) } }
        )

        // ① 超时草稿调用 resolvePendingAsOrdinary 返回 false 且不入普通记忆
        gate.handle(.sessionStarted(timeoutSession, clock.now))
        gate.handle(.turnFinished(timeoutSession, timeoutTurn))
        clock.advance(by: TreasureRecordingGate.draftIdleTimeout + 1)
        #expect(gate.resolvePendingAsOrdinary(sessionID: timeoutSession) == false)
        #expect(gate.currentDraft(for: timeoutSession) == nil)
        try await recorder.flush()
        #expect(try store.turns(in: timeoutSession).isEmpty)

        // ② 功能关闭后调用 resolvePendingAsOrdinary 返回 false 且不入普通记忆
        gate.handle(.sessionStarted(disableSession, clock.now))
        gate.handle(.turnFinished(disableSession, disableTurn))
        enabled.withLock { $0 = false }
        #expect(gate.resolvePendingAsOrdinary(sessionID: disableSession) == false)
        #expect(gate.currentDraft(for: disableSession) == nil)
        try await recorder.flush()
        #expect(try store.turns(in: disableSession).isEmpty)
        enabled.withLock { $0 = true }

        // ③ 已隔离轮次重新分类为 .ordinary / .mixed 仍被阻断不入普通记忆
        gate.handle(.sessionStarted(reclassSession, clock.now))
        gate.handle(.turnFinished(reclassSession, isolatedTurn))
        gate.handle(.turnFinished(reclassSession, isolatedMixedTurn))
        reclassifyAsOrdinary.withLock { $0 = true }
        reclassifyAsMixed.withLock { $0 = true }
        gate.handle(.turnFinished(reclassSession, isolatedTurn))
        gate.handle(.turnFinished(reclassSession, isolatedMixedTurn))
        try await recorder.flush()
        #expect(try store.turns(in: reclassSession).isEmpty)

        // ④ 多次追加片段递增 sourceVersion（1 -> 2 -> 3）
        gate.handle(.sessionStarted(versionSession, clock.now))
        gate.handle(.turnFinished(versionSession, frag1))
        #expect(gate.currentDraft(for: versionSession)?.sourceVersion == 1)
        gate.handle(.turnFinished(versionSession, frag2))
        #expect(gate.currentDraft(for: versionSession)?.sourceVersion == 2)
        gate.handle(.turnFinished(versionSession, frag3))
        #expect(gate.currentDraft(for: versionSession)?.sourceVersion == 3)
        gate.markDraftComplete(for: versionSession)
        let sealedVersionBatch = gate.sealCurrentDraftIfComplete(sessionID: versionSession)
        #expect(sealedVersionBatch?.sourceVersion == 3)

        // ⑤ markDraftSensitiveBlocked 立即隔离且阻止封口与回流（批次级撤销，不递增全局 generation）
        gate.handle(.sessionStarted(sensitiveSession, clock.now))
        gate.handle(.turnFinished(sensitiveSession, sensitiveTurn))
        let sensitiveDraft = try #require(gate.currentDraft(for: sensitiveSession))
        let genBeforeSensitive = gate.currentGeneration
        gate.markDraftSensitiveBlocked(for: sensitiveSession)
        #expect(gate.isBatchWithdrawn(sensitiveDraft.batchID) == true)
        #expect(gate.currentGeneration == genBeforeSensitive)
        #expect(gate.currentDraft(for: sensitiveSession) == nil)
        #expect(gate.sealCurrentDraftIfComplete(sessionID: sensitiveSession) == nil)
        #expect(gate.resolvePendingAsOrdinary(sessionID: sensitiveSession) == false)
        try await recorder.flush()
        #expect(try store.turns(in: sensitiveSession).isEmpty)

        // ⑥ 批次级「别记/取消」：笑话 A 取消隔离不入普通记忆且不递增全局 generation，同会话随后的笑话 B 正常收集并封口为新 batchID
        gate.handle(.sessionStarted(cancelSession, clock.now))
        gate.handle(.turnFinished(cancelSession, cancelTurn1))
        let draftA = try #require(gate.currentDraft(for: cancelSession))
        gate.markDraftComplete(for: cancelSession)
        let genBeforeCancel = gate.currentGeneration
        gate.cancelPendingCollection(for: cancelSession)
        #expect(gate.isBatchWithdrawn(draftA.batchID) == true)
        #expect(gate.currentGeneration == genBeforeCancel)
        #expect(gate.currentDraft(for: cancelSession) == nil)
        #expect(gate.sealCurrentDraftIfComplete(sessionID: cancelSession) == nil)
        #expect(gate.resolvePendingAsOrdinary(sessionID: cancelSession) == false)

        // 同会话继续讲笑话 B：正常创建新 batchID 草稿并封口产出 SealedShareBatch
        gate.handle(.turnFinished(cancelSession, cancelTurn2))
        let draftB = try #require(gate.currentDraft(for: cancelSession))
        #expect(draftB.batchID != draftA.batchID)
        #expect(draftB.userTurnIDs == [cancelTurn2.id])
        gate.markDraftComplete(for: cancelSession)
        let sealedB = try #require(gate.sealCurrentDraftIfComplete(sessionID: cancelSession))
        #expect(sealedB.batchID == draftB.batchID)
        #expect(sealedB.userTurnIDs == [cancelTurn2.id])
        #expect(sealedB.userFragments == [cancelTurn2.userText])

        // 同会话经 .refusedOrWithdrawn 撤回后，后续新分享仍可正常建新 batchID 草稿并封口
        gate.handle(.turnFinished(cancelSession, withdrawTurn))
        #expect(gate.currentDraft(for: cancelSession) == nil)
        gate.handle(.turnFinished(cancelSession, cancelTurn3))
        let draftC = try #require(gate.currentDraft(for: cancelSession))
        #expect(draftC.batchID != draftA.batchID && draftC.batchID != draftB.batchID)
        gate.markDraftComplete(for: cancelSession)
        let sealedC = try #require(gate.sealCurrentDraftIfComplete(sessionID: cancelSession))
        #expect(sealedC.batchID == draftC.batchID)
        #expect(sealedC.userTurnIDs == [cancelTurn3.id])
        try await recorder.flush()
        #expect(try store.turns(in: cancelSession).isEmpty)
    }

    // 7. Round 3 回归：已隔离轮次禁重新进入收藏草稿 + 批次级撤销与全局 generation 严格解耦
    @Test func round3IsolatedTurnNeverReentersCollectionAndBatchWithdrawalLeavesGlobalGenerationIntact() async throws {
        let store = try MemoryStore(inMemory: true)
        let recorder = TurnRecorder(store: store, vendor: "fixture")
        let clock = MutableTestClock(baseDate)
        let sealed = OSAllocatedUnfairLock(initialState: [SealedShareBatch]())

        enum ReclassMode {
            case initial
            case asPendingShare
            case asMixed
        }
        let mode = OSAllocatedUnfairLock(initialState: ReclassMode.initial)

        let sessionA = fixedUUID(90)
        let sessionB = fixedUUID(91)
        let withdrawnTurn = makeTurn(92, userText: "已撤回的绝密谜语")
        let isolatedMixedTurn = makeTurn(93, userText: "曾被隔离的混合分享")
        let strippedOrdinary = makeTurn(93, userText: "试图绕过的普通部分")
        let batchATurn = makeTurn(94, userText: "会话A要取消的笑话")
        let batchBTurn = makeTurn(95, userText: "会话B正常保留的笑话")

        let gate = TreasureRecordingGate(
            clock: clock,
            isFeatureEnabled: { true },
            currentLibraryVersion: { 15 },
            classifyTurn: { _, turn in
                let currentMode = mode.withLock { $0 }
                switch turn.id {
                case withdrawnTurn.id:
                    return switch currentMode {
                    case .initial: .refusedOrWithdrawn
                    case .asPendingShare: .pendingShare(userExcerpt: turn.userText)
                    case .asMixed: .mixed(ordinaryTurn: strippedOrdinary, shareUserExcerpt: turn.userText)
                    }
                case isolatedMixedTurn.id:
                    return switch currentMode {
                    case .initial: .entertainmentIsolated
                    case .asPendingShare: .pendingShare(userExcerpt: turn.userText)
                    case .asMixed: .mixed(ordinaryTurn: strippedOrdinary, shareUserExcerpt: turn.userText)
                    }
                case batchATurn.id, batchBTurn.id:
                    return .pendingShare(userExcerpt: turn.userText)
                default:
                    return .ordinary
                }
            },
            forwardToRecorder: { recorder.enqueue($0) },
            onBatchSealed: { batch in sealed.withLock { $0.append(batch) } }
        )

        // ① 曾被撤回/隔离的轮次以 .pendingShare 与 .mixed 重投递时，既不入普通记忆也不建收藏草稿
        gate.handle(.sessionStarted(sessionA, clock.now))
        gate.handle(.turnFinished(sessionA, withdrawnTurn))
        gate.handle(.turnFinished(sessionA, isolatedMixedTurn))

        mode.withLock { $0 = .asPendingShare }
        gate.handle(.turnFinished(sessionA, withdrawnTurn))
        gate.handle(.turnFinished(sessionA, isolatedMixedTurn))
        #expect(gate.currentDraft(for: sessionA) == nil)

        mode.withLock { $0 = .asMixed }
        gate.handle(.turnFinished(sessionA, withdrawnTurn))
        gate.handle(.turnFinished(sessionA, isolatedMixedTurn))
        #expect(gate.currentDraft(for: sessionA) == nil)
        try await recorder.flush()
        #expect(try store.turns(in: sessionA).isEmpty)

        // ② 取消会话 A 的指定批次 batchA：isBatchWithdrawn(batchA) == true、全局 currentGeneration 不变，
        //    会话 B 的正常批次 batchB 不受牵连且正常封口；仅 invalidateAll 递增全局 currentGeneration
        gate.handle(.sessionStarted(sessionB, clock.now))
        gate.handle(.turnFinished(sessionA, batchATurn))
        gate.handle(.turnFinished(sessionB, batchBTurn))
        let draftA = try #require(gate.currentDraft(for: sessionA))
        let draftB = try #require(gate.currentDraft(for: sessionB))
        let genBeforeBatchCancel = gate.currentGeneration

        gate.cancelPendingCollection(for: sessionA, batchID: draftA.batchID)
        #expect(gate.isBatchWithdrawn(draftA.batchID) == true)
        #expect(gate.isBatchWithdrawn(draftB.batchID) == false)
        #expect(gate.currentGeneration == genBeforeBatchCancel)
        #expect(gate.currentDraft(for: sessionA) == nil)
        #expect(gate.currentDraft(for: sessionB)?.batchID == draftB.batchID)

        gate.markDraftComplete(for: sessionB)
        let sealedB = try #require(gate.sealCurrentDraftIfComplete(sessionID: sessionB))
        #expect(sealedB.batchID == draftB.batchID)
        #expect(sealedB.generation == genBeforeBatchCancel)
        #expect(sealedB.userTurnIDs == [batchBTurn.id])

        // 仅 invalidateAll 递增全局 currentGeneration
        gate.invalidateAll(reason: "global_clear")
        #expect(gate.currentGeneration == genBeforeBatchCancel + 1)
    }
}

extension TreasureIsolationTests {
    @Test func stagedMixedTurnForwardsOnlyVerifiedPrefix() {
        let clock = MutableTestClock(baseDate)
        let ordinary = OSAllocatedUnfairLock(initialState: [RecordedTurn]())
        let batches = OSAllocatedUnfairLock(initialState: 0)
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { 0 },
            forwardToRecorder: { event in
                if case .turnFinished(_, let turn) = event { ordinary.withLock { $0.append(turn) } }
            }, collect: { _ in batches.withLock { $0 += 1 } })
        let session = fixedUUID(95)
        gate.handle(.sessionStarted(session, baseDate))
        let prefix = "我喜欢喝茶。"
        let content = "为什么鸡蛋不能听笑话？因为会笑裂"
        let turn = makeTurn(96, userText: prefix + content, assistantText: "猜测")
        let event = TreasureListeningEvent(sessionID: session, connection: 1, turnID: turn.id,
            generation: 1, time: clock.now, phase: .finished(turn.userText, final: true),
            interrupted: false, exclusive: false)
        gate.stage(event, decision: .share(batch: fixedUUID(97), precedingVersion: 0, excerpt: content,
                                           ordinaryPrefix: prefix, complete: true, limit: .automatic))
        gate.handle(.turnFinished(session, turn))
        gate.handle(.turnFinished(session, turn))
        #expect(ordinary.withLock { $0.count == 1 && $0[0].userText == prefix && $0[0].assistantText.isEmpty })
        #expect(batches.withLock { $0 == 1 })
        #expect(gate.pendingDraftCount == 0)
        #expect(!gate.resolvePendingAsOrdinary(sessionID: session))
    }
}

extension TreasureIsolationTests {
    @Test func acceptanceFilesAndSwitchesStayIndependent() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "two-libraries-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appending(path: "first.store")
        let second = directory.appending(path: "second.store")
        let a = UUID().uuidString
        let b = UUID().uuidString
        defer {
            UserDefaults(suiteName: a)?.removePersistentDomain(forName: a)
            UserDefaults(suiteName: b)?.removePersistentDomain(forName: b)
        }
        let firstSettings = UserDefaultsTreasureSettingsStore(suiteName: a)
        let secondSettings = UserDefaultsTreasureSettingsStore(suiteName: b)
        #expect(!secondSettings.load().isEnabled)
        secondSettings.setEnabled(true)
        #expect(!firstSettings.load().isEnabled)
        #expect(UserDefaultsTreasureSettingsStore(suiteName: b).load().isEnabled)
        for (i, url) in [first, second].enumerated() {
            let store = try MemoryStore(url: url)
            let id = fixedUUID(900 + i)
            try store.start(id, at: baseDate, vendor: "fixture", mode: "online")
            try store.append(makeTurn(800 + i, userText: "合成事实\(i)"), to: id)
            _ = try store.saveTreasure(.init(kind: .story, title: "合成", body: "合成故事\(i)",
                sourceSessionID: id, sourceTurnIDs: [fixedUUID(700 + i)], sourceExcerpt: "合成故事\(i)",
                assessmentStrategyVersion: "fixture"), expectedLibraryVersion: 0, at: baseDate)
        }
        let isolated = try MemoryStore(url: second)
        #expect(try isolated.recoverOpenSessions() == 1)
        try isolated.clearTreasureBox()
        #expect(try isolated.preview().first?.userText == "合成事实1")
        try isolated.clear()
        #expect(try isolated.preview().count == 0)
        let original = try MemoryStore(url: first)
        #expect(try original.recoverOpenSessions() == 1)
        #expect(try original.preview().first?.userText == "合成事实0")
        #expect(try original.treasureSnapshot().items.map(\.body) == ["合成故事0"])
    }
}
