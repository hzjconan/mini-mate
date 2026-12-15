import Foundation
import MMCore
import SwiftData
import os
import Testing
@testable import MMMemory

@MainActor
struct TreasureStoreTests {
    private enum InjectedFailure: Error { case saveFailed }

    private let baseDate = Date(timeIntervalSince1970: 1_770_000_000)

    private func fixedUUID(_ n: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", n))!
    }

    private func makeRiddleRequest(
        id: UUID? = nil,
        title: String = "小白兔吃胡萝卜",
        body: String = "什么东西越洗越脏？",
        answer: String? = "水",
        hint: String? = "洗衣服用的",
        recallPolicy: RecallPolicy = .automatic,
        sessionID: UUID? = nil,
        turnIDs: [UUID]? = nil,
        excerpt: String = "我考你一个，什么东西越洗越脏？谜底是水。",
        strategyVersion: String = "phase2-baseline-v1",
        correctionTargetID: UUID? = nil
    ) -> TreasureSaveRequest {
        TreasureSaveRequest(
            id: id ?? fixedUUID(100),
            kind: .riddle,
            origin: .userShared,
            isExplicitlyUserOriginal: false,
            title: title,
            body: body,
            answer: answer,
            hint: hint,
            recallPolicy: recallPolicy,
            sourceSessionID: sessionID ?? fixedUUID(1),
            sourceTurnIDs: turnIDs ?? [fixedUUID(10)],
            sourceExcerpt: excerpt,
            sourceVersion: 1,
            assessmentStrategyVersion: strategyVersion,
            correctionTargetID: correctionTargetID
        )
    }

    // 1. 012 旧 4 表磁盘 SQLite 库升级为 014 同库，重启再打开 + 会话删除/retention 隔离
    @Test func migratesLegacy012DiskStoreWithoutLossAndIsolatesSessionCascade() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mm-012-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "legacy012.store")

        let sessionID = fixedUUID(1)
        let turnID = fixedUUID(2)
        let summaryID = fixedUUID(3)
        let factID = fixedUUID(4)
        let turn = RecordedTurn(
            id: turnID,
            startedAt: baseDate,
            endedAt: baseDate.addingTimeInterval(5),
            userText: "今天去公园散步了",
            userEmotion: "happy",
            assistantText: "听起来真舒服！",
            assistantEmotions: ["happy"],
            wasInterrupted: false,
            answerLatencyMs: 210
        )

        // 先用纯 012 四表 Schema 建库并落盘
        do {
            let legacySchema = Schema([ConversationSession.self, Turn.self, SessionSummary.self, MemoryFact.self])
            let legacyConfig = ModelConfiguration(schema: legacySchema, url: url, cloudKitDatabase: .none)
            let legacyContainer = try ModelContainer(for: legacySchema, configurations: [legacyConfig])
            let legacyContext = ModelContext(legacyContainer)
            legacyContext.autosaveEnabled = false

            let session = ConversationSession(StoredSession(
                id: sessionID,
                startedAt: baseDate,
                endedAt: baseDate.addingTimeInterval(60),
                vendor: "legacy-vendor",
                mode: "online",
                isSummarized: true
            ))
            legacyContext.insert(session)
            legacyContext.insert(Turn(turn, index: 1, session: session))
            legacyContext.insert(SessionSummary(StoredSummary(
                id: summaryID,
                kind: "final",
                text: "用户今天在公园散步，心情很好。",
                firstTurn: 1,
                lastTurn: 1,
                createdAt: baseDate.addingTimeInterval(61)
            ), session: session))
            legacyContext.insert(MemoryFact(StoredFact(
                id: factID,
                category: "preference",
                key: "park_walk",
                content: "喜欢去公园散步",
                sourceSessionID: sessionID,
                createdAt: baseDate,
                lastConfirmedAt: baseDate.addingTimeInterval(61),
                isObsolete: false
            )))
            try legacyContext.save()
        }

        // 用 014 MemoryStore 打开同库
        let treasureID = fixedUUID(200)
        do {
            let store = try MemoryStore(url: url)
            #expect(try store.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 1, facts: 1))
            let loadedSession = try #require(try store.memorySession(id: sessionID))
            #expect(loadedSession.endedAt == baseDate.addingTimeInterval(60))
            #expect(loadedSession.isSummarized == true)
            #expect(loadedSession.turns == [turn])
            #expect(loadedSession.summaries.count == 1)
            #expect(loadedSession.summaries.first?.id == summaryID)
            #expect(loadedSession.summaries.first?.text == "用户今天在公园散步，心情很好。")

            let facts = try store.memoryFacts()
            #expect(facts.count == 1)
            #expect(facts[0].id == factID)
            #expect(facts[0].content == "喜欢去公园散步")

            // 写入百宝箱
            let outcome = try store.saveTreasure(
                makeRiddleRequest(id: treasureID, sessionID: sessionID, turnIDs: [turnID]),
                expectedLibraryVersion: 0,
                at: baseDate.addingTimeInterval(100)
            )
            if case .created(let item, let version) = outcome {
                #expect(item.id == treasureID)
                #expect(version == 1)
            } else {
                Issue.record("Expected .created outcome")
            }
        }

        // 重启再打开同库，确认 012 与 014 全部完整保留
        let reopened = try MemoryStore(url: url)
        #expect(try reopened.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 1, facts: 1))
        #expect(try reopened.treasureTableCounts() == TreasureTableCounts(treasures: 1))
        let snapshotBeforeDelete = try reopened.treasureSnapshot()
        #expect(snapshotBeforeDelete.libraryVersion == 1)
        #expect(snapshotBeforeDelete.items.count == 1)
        #expect(snapshotBeforeDelete.items[0].id == treasureID)

        // 删除旧会话 + applyRetention() 不得级联删除百宝箱
        try reopened.deleteSession(sessionID)
        _ = try reopened.applyRetention()
        #expect(try reopened.tableCounts().sessions == 0)
        #expect(try reopened.treasureTableCounts() == TreasureTableCounts(treasures: 1))
        #expect(try reopened.treasureSnapshot().items == snapshotBeforeDelete.items)
    }

    // 2. 损坏数据库文件触发打开失败且绝不删库重建
    @Test func corruptedDatabaseThrowsWithoutDeletingOrRebuildingFile() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "mm-corrupt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "corrupted.store")
        let garbage = Data("not-a-valid-sqlite-database-header-014".utf8)
        try garbage.write(to: url)

        #expect(throws: (any Error).self) {
            _ = try MemoryStore(url: url)
        }

        let afterBytes = try Data(contentsOf: url)
        #expect(afterBytes == garbage)
        #expect(afterBytes.count == garbage.count)
    }

    // 3. 版本冲突写入/改策略/删除
    @Test func rejectsStaleLibraryVersionAcrossWritePolicyAndDelete() throws {
        let store = try MemoryStore(inMemory: true)
        let id = fixedUUID(301)
        let saveOutcome = try store.saveTreasure(makeRiddleRequest(id: id), expectedLibraryVersion: 0, at: baseDate)
        guard case .created(_, let v1) = saveOutcome else {
            Issue.record("Expected created")
            return
        }
        #expect(v1 == 1)

        // 传旧版本 0 写入冲突
        #expect(throws: TreasureStoreError.versionConflict(expected: 0, actual: 1)) {
            _ = try store.saveTreasure(makeRiddleRequest(id: fixedUUID(302), title: "另一个", body: "另一个谜面", answer: "答案"), expectedLibraryVersion: 0, at: baseDate)
        }
        // 传旧版本 0 改策略冲突
        #expect(throws: TreasureStoreError.versionConflict(expected: 0, actual: 1)) {
            _ = try store.updateTreasureRecallPolicy(id: id, policy: .explicitOnly, expectedLibraryVersion: 0, at: baseDate)
        }
        // 传旧版本 0 删除冲突
        #expect(throws: TreasureStoreError.versionConflict(expected: 0, actual: 1)) {
            try store.deleteTreasure(id: id, expectedLibraryVersion: 0)
        }

        // 状态与版本号零变更
        #expect(try store.treasureLibraryVersion() == 1)
        let snap = try store.treasureSnapshot()
        #expect(snap.items.count == 1)
        #expect(snap.items[0].recallPolicy == .automatic)
    }

    // 4. 重复分享同 structureKey（含已停用、仅点名）与显式纠正谜底
    @Test func deduplicatesSameStructureKeyWithoutRelaxingPolicyAndIncrementsRevisionOnCorrection() throws {
        let store = try MemoryStore(inMemory: true)
        let id = fixedUUID(401)
        let req = makeRiddleRequest(id: id, recallPolicy: .explicitOnly)
        _ = try store.saveTreasure(req, expectedLibraryVersion: 0, at: baseDate)

        // 停用该条目
        let disabled = try store.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: 1, at: baseDate.addingTimeInterval(10))
        #expect(disabled.recallPolicy == .disabled)
        #expect(disabled.policyBeforeDisable == .explicitOnly)

        // 重复分享相同内容（即使新请求带 automatic，也绝不新建、不自动恢复）
        let dupReq = makeRiddleRequest(id: fixedUUID(402), recallPolicy: .automatic)
        let dupOutcome = try store.saveTreasure(dupReq, expectedLibraryVersion: 2, at: baseDate.addingTimeInterval(20))
        guard case .deduplicated(let existing, let v3) = dupOutcome else {
            Issue.record("Expected deduplicated")
            return
        }
        #expect(v3 == 3)
        #expect(existing.id == id)
        #expect(existing.recallPolicy == .disabled)
        #expect(existing.policyBeforeDisable == .explicitOnly)
        #expect(try store.treasureTableCounts().treasures == 1)

        // 写入一次猜谜结果后再纠正谜底，验证 revision += 1 且清空 lastChallengeResult
        try store.recordTreasureChallengeResult(
            id: id,
            result: TreasureChallengeResult(challenger: .assistant, guessedCorrectly: true, recordedAt: baseDate.addingTimeInterval(25)),
            expectedLibraryVersion: 3
        )
        let beforeCorrection = try #require(try store.treasureSnapshot().items.first)
        #expect(beforeCorrection.lastChallengeResult != nil)

        let correctionReq = makeRiddleRequest(
            id: fixedUUID(499),
            title: "小白兔吃胡萝卜",
            body: "什么东西越洗越脏？",
            answer: "清水",
            hint: "越洗越浑",
            recallPolicy: .automatic,
            correctionTargetID: id
        )
        let correctedOutcome = try store.saveTreasure(correctionReq, expectedLibraryVersion: 4, at: baseDate.addingTimeInterval(30))
        guard case .corrected(let updated, let v5) = correctedOutcome else {
            Issue.record("Expected corrected")
            return
        }
        #expect(v5 == 5)
        #expect(updated.id == id)
        #expect(updated.revision == 2)
        #expect(updated.answer == "清水")
        #expect(updated.recallPolicy == .disabled) // 不放宽已有策略
        #expect(updated.lastChallengeResult == nil) // 答案变更清除旧猜谜结论
    }

    // 5. 停用幂等、恢复回原范围、无可靠原范围恢复、旧 blocked == true 记录升级
    @Test func disableRestoreIdempotencyAndLegacyRecordUpgrade() throws {
        let store = try MemoryStore(inMemory: true)

        // automatic -> disabled -> disabled -> restore -> automatic
        let autoID = fixedUUID(501)
        _ = try store.saveTreasure(makeRiddleRequest(id: autoID, title: "A", body: "B1", answer: "C1", recallPolicy: .automatic), expectedLibraryVersion: 0, at: baseDate)
        let d1 = try store.updateTreasureRecallPolicy(id: autoID, policy: .disabled, expectedLibraryVersion: 1, at: baseDate.addingTimeInterval(1))
        #expect(d1.policyBeforeDisable == .automatic)
        let d2 = try store.updateTreasureRecallPolicy(id: autoID, policy: .disabled, expectedLibraryVersion: 2, at: baseDate.addingTimeInterval(2))
        #expect(d2.policyBeforeDisable == .automatic)
        let r1 = try store.restoreTreasure(id: autoID, expectedLibraryVersion: 3, at: baseDate.addingTimeInterval(3))
        #expect(r1.recallPolicy == .automatic)
        #expect(r1.policyBeforeDisable == nil)

        // explicitOnly -> disabled -> restore -> explicitOnly
        let expID = fixedUUID(502)
        _ = try store.saveTreasure(makeRiddleRequest(id: expID, title: "E", body: "B2", answer: "C2", recallPolicy: .explicitOnly), expectedLibraryVersion: 4, at: baseDate)
        _ = try store.updateTreasureRecallPolicy(id: expID, policy: .disabled, expectedLibraryVersion: 5, at: baseDate.addingTimeInterval(1))
        let r2 = try store.restoreTreasure(id: expID, expectedLibraryVersion: 6, at: baseDate.addingTimeInterval(2))
        #expect(r2.recallPolicy == .explicitOnly)
        #expect(r2.policyBeforeDisable == nil)

        // 旧 blocked == true 记录升级后：recallPolicy == .disabled, policyBeforeDisable == nil, 恢复落 .explicitOnly
        let legacyBlockedID = fixedUUID(503)
        let upgradedBlocked = try store.upgradeLegacyTreasure(
            TreasureLegacyRecord(
                id: legacyBlockedID,
                kind: .joke,
                title: "旧笑话",
                body: "旧笑话正文",
                answer: nil,
                hint: nil,
                legacyBlocked: true,
                recallPolicy: .automatic,
                sourceTurnIDs: [fixedUUID(51)],
                sourceExcerpt: "旧笑话正文",
                assessmentStrategyVersion: "legacy-v0",
                createdAt: baseDate
            ),
            currentStrategyVersion: "phase2-baseline-v1",
            at: baseDate
        )
        #expect(upgradedBlocked.recallPolicy == .disabled)
        #expect(upgradedBlocked.policyBeforeDisable == nil)
        let restoredBlocked = try store.restoreTreasure(id: legacyBlockedID, expectedLibraryVersion: nil, at: baseDate.addingTimeInterval(5))
        #expect(restoredBlocked.recallPolicy == .explicitOnly)

        // 缺有效来源或策略版本的旧项退出自动随机池
        let legacyNoEvidenceID = fixedUUID(504)
        let upgradedNoEvidence = try store.upgradeLegacyTreasure(
            TreasureLegacyRecord(
                id: legacyNoEvidenceID,
                kind: .story,
                title: "旧故事",
                body: "旧故事正文",
                answer: nil,
                hint: nil,
                legacyBlocked: false,
                recallPolicy: .automatic,
                sourceTurnIDs: [],
                sourceExcerpt: "",
                assessmentStrategyVersion: nil,
                createdAt: baseDate
            ),
            currentStrategyVersion: "phase2-baseline-v1",
            at: baseDate
        )
        #expect(upgradedNoEvidence.isEligibleForAutomaticRecall(currentStrategyVersion: "phase2-baseline-v1") == false)
    }

    // 6. 90 天冷启动/新增清理 + 新作提升为长期禁讲标记
    @Test func prunesExpiredDeliveriesAndExemptsDisabledFreshMarkers() throws {
        let store = try MemoryStore(inMemory: true)
        let ninetyDays: TimeInterval = 90 * 86_400
        let now = baseDate.addingTimeInterval(100 * 86_400)

        let expiredPlay = fixedUUID(601)
        let boundaryKeptPlay = fixedUUID(602)
        let disabledMarkerPlay = fixedUUID(603)

        // 先在较早时间写入三条 fresh 播放记录
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: expiredPlay,
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: TreasureStructureKey.makeKey(kind: .joke, title: "过期笑话", body: "过期正文", answer: nil),
                contentHash: TreasureStructureKey.contentHash("过期正文"),
                startedAt: now.addingTimeInterval(-ninetyDays - 1),
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate
        )
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: boundaryKeptPlay,
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: TreasureStructureKey.makeKey(kind: .joke, title: "边界笑话", body: "边界正文", answer: nil),
                contentHash: TreasureStructureKey.contentHash("边界正文"),
                startedAt: now.addingTimeInterval(-ninetyDays + 1),
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate
        )
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: disabledMarkerPlay,
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: TreasureStructureKey.makeKey(kind: .joke, title: "禁讲新作", body: "禁讲全文绝不展示", answer: nil),
                contentHash: TreasureStructureKey.contentHash("禁讲全文绝不展示"),
                startedAt: now.addingTimeInterval(-ninetyDays - 10),
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate
        )

        // 在未过期时刻提升为长期禁讲标记
        let promoted = try store.promoteFreshDeliveryToDisabledMarker(
            playID: disabledMarkerPlay,
            safeShortTitle: "不想再听的笑话",
            expectedLibraryVersion: nil,
            at: now.addingTimeInterval(-ninetyDays - 5)
        )
        #expect(promoted.isDisabledMarker == true)
        #expect(promoted.safeShortTitle == "不想再听的笑话")

        // 对已过期的 fresh 提升抛 cannotDisableExpiredDelivery
        #expect(throws: TreasureStoreError.cannotDisableExpiredDelivery(expiredPlay)) {
            _ = try store.promoteFreshDeliveryToDisabledMarker(
                playID: expiredPlay,
                safeShortTitle: "已过期",
                expectedLibraryVersion: nil,
                at: now
            )
        }

        // 冷启动 90 天清理：expiredPlay 被删，boundaryKeptPlay 与 disabledMarkerPlay 留存
        let pruned = try store.pruneExpiredTreasureDeliveries(now: now)
        #expect(pruned == 1)
        let remainingPlayIDs = Set(try store.treasureSnapshot().deliveries.map(\.playID))
        #expect(remainingPlayIDs == Set([boundaryKeptPlay, disabledMarkerPlay]))

        // 非 .fresh 记录提升抛 cannotDisableNonFreshDelivery
        let itemID = fixedUUID(610)
        _ = try store.saveTreasure(makeRiddleRequest(id: itemID), expectedLibraryVersion: nil, at: now)
        let retellPlay = fixedUUID(611)
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: retellPlay,
                kind: .riddle,
                source: .userRetell,
                primaryTreasureID: itemID,
                sourceRefs: [TreasureSourceRef(treasureID: itemID, revision: 1)],
                structureKey: "k",
                contentHash: "h",
                startedAt: now,
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: now
        )
        #expect(throws: TreasureStoreError.cannotDisableNonFreshDelivery(retellPlay)) {
            _ = try store.promoteFreshDeliveryToDisabledMarker(playID: retellPlay, safeShortTitle: "复述", expectedLibraryVersion: nil, at: now)
        }
    }

    // 7. 多源播放记录与删除单一来源 A（保护独立原作 B）
    @Test func multiSourceDeliveryRequiresSourcesAndDeletingOneSourcePreservesOther() throws {
        let store = try MemoryStore(inMemory: true)
        let idA = fixedUUID(701)
        let idB = fixedUUID(702)
        _ = try store.saveTreasure(makeRiddleRequest(id: idA, title: "A", body: "谜面A", answer: "答案A"), expectedLibraryVersion: nil, at: baseDate)
        _ = try store.saveTreasure(makeRiddleRequest(id: idB, title: "B", body: "谜面B", answer: "答案B"), expectedLibraryVersion: nil, at: baseDate)

        // 缺 sourceRefs 的改编抛 missingSourceAssociation
        #expect(throws: TreasureStoreError.missingSourceAssociation) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    playID: fixedUUID(710),
                    kind: .riddle,
                    source: .adaptation,
                    primaryTreasureID: idA,
                    sourceRefs: [],
                    structureKey: "adapt",
                    contentHash: "hash",
                    startedAt: baseDate,
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate
            )
        }

        // 记录关联 A + B 的多源改编播放，以及指向 A 的待兑现邀请和单条偏好
        let multiPlay = fixedUUID(711)
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: multiPlay,
                kind: .riddle,
                source: .adaptation,
                primaryTreasureID: idA,
                sourceRefs: [
                    TreasureSourceRef(treasureID: idA, revision: 1),
                    TreasureSourceRef(treasureID: idB, revision: 1),
                ],
                structureKey: "adapt-ab",
                contentHash: "hash-ab",
                startedAt: baseDate,
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate
        )
        try store.upsertTreasurePreference(
            TreasurePreferenceSnapshot(id: fixedUUID(720), scopeKey: "item:\(idA.uuidString)", explicitScore: 2, recallBias: 3, lastFeedbackEventID: nil, updatedAt: baseDate),
            expectedLibraryVersion: nil
        )
        try store.saveTreasureInvitationState(
            TreasureInvitationStateSnapshot(isAllowed: true, lastSpokenAt: baseDate, lastSpokenLocalDay: "2026-02-01", pendingTreasureID: idA, pendingExpiresAt: baseDate.addingTimeInterval(300), isConsumed: false),
            expectedLibraryVersion: nil
        )

        // 删除 A
        try store.deleteTreasure(id: idA, expectedLibraryVersion: nil)

        let snap = try store.treasureSnapshot()
        #expect(snap.items.map(\.id) == [idB])
        #expect(snap.deliveries.isEmpty)
        #expect(snap.preferences.isEmpty)
        #expect(snap.invitationState.pendingTreasureID == nil)
    }

    // 8. 交错删除与更新
    @Test func interleavedDeleteAndPolicyUpdateRejectsStaleWriterDeterministically() throws {
        let store = try MemoryStore(inMemory: true)
        let id = fixedUUID(801)
        _ = try store.saveTreasure(makeRiddleRequest(id: id), expectedLibraryVersion: 0, at: baseDate)
        let sharedVersion = try store.treasureLibraryVersion()
        #expect(sharedVersion == 1)

        // 先提交删除
        try store.deleteTreasure(id: id, expectedLibraryVersion: sharedVersion)
        #expect(try store.treasureLibraryVersion() == 2)

        // 后提交者持旧版本更新 → versionConflict
        #expect(throws: TreasureStoreError.versionConflict(expected: 1, actual: 2)) {
            _ = try store.updateTreasureRecallPolicy(id: id, policy: .explicitOnly, expectedLibraryVersion: sharedVersion, at: baseDate)
        }
        // 即使持最新版本号更新已删条目 → itemNotFound
        #expect(throws: TreasureStoreError.itemNotFound(id)) {
            _ = try store.updateTreasureRecallPolicy(id: id, policy: .explicitOnly, expectedLibraryVersion: 2, at: baseDate)
        }
        #expect(try store.treasureSnapshot().items.isEmpty)
    }

    // 9. clearTreasureBox / MemoryStore.clear 保留 invitationsAllowed == false + beforeSave 回滚
    @Test func clearPreservesDisabledInvitationPreferenceAndRollsBackAtomicallyOnSaveFailure() throws {
        let store = try MemoryStore(inMemory: true)
        let sessionID = fixedUUID(901)
        let itemID = fixedUUID(902)
        try store.start(sessionID, at: baseDate, vendor: "fixture", mode: "online")
        try store.append(
            RecordedTurn(id: fixedUUID(903), startedAt: baseDate, endedAt: baseDate.addingTimeInterval(1), userText: "hi", userEmotion: nil, assistantText: "hello", assistantEmotions: [], wasInterrupted: false, answerLatencyMs: 50),
            to: sessionID
        )
        _ = try store.saveTreasure(makeRiddleRequest(id: itemID, sessionID: sessionID), expectedLibraryVersion: nil, at: baseDate)
        try store.setTreasureInvitationsAllowed(false)

        let versionBeforeFail = try store.treasureLibraryVersion()

        // 注入 beforeSave 失败，验证 MemoryStore.clear() 完整回滚普通 4 表 + 百宝箱 + 版本号
        store.beforeSave = { throw InjectedFailure.saveFailed }
        #expect(throws: InjectedFailure.self) {
            try store.clear()
        }
        store.beforeSave = nil

        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 0, facts: 0))
        #expect(try store.treasureTableCounts() == TreasureTableCounts(treasures: 1))
        #expect(try store.treasureLibraryVersion() == versionBeforeFail)

        // 先测 clearTreasureBox()：清空百宝箱，保留普通表与 invitationsAllowed == false
        try store.clearTreasureBox()
        #expect(try store.tableCounts() == MemoryTableCounts(sessions: 1, turns: 1, summaries: 0, facts: 0))
        #expect(try store.treasureTableCounts().isEmpty == true)
        #expect(try store.treasureSnapshot().invitationState.isAllowed == false)
        let versionAfterTreasureClear = try store.treasureLibraryVersion()
        #expect(versionAfterTreasureClear == versionBeforeFail + 1)

        // 再加一条百宝箱后调用 MemoryStore.clear()：同事务全清普通 4 表 + 百宝箱，仍保留 invitationsAllowed == false
        _ = try store.saveTreasure(makeRiddleRequest(id: fixedUUID(904)), expectedLibraryVersion: versionAfterTreasureClear, at: baseDate)
        let versionBeforeAllClear = try store.treasureLibraryVersion()
        try store.clear()
        #expect(try store.tableCounts().isEmpty == true)
        #expect(try store.treasureTableCounts().isEmpty == true)
        #expect(try store.treasureSnapshot().invitationState.isAllowed == false)
        #expect(try store.treasureLibraryVersion() == versionBeforeAllClear + 1)
    }

    // 10. TreasureSettingsStore 持久化与内存替身
    @Test func settingsStoreDefaultsToDisabledAndPersistsAcrossInstances() {
        let suite = "minimate.treasure.test.\(UUID().uuidString)"
        let store1 = UserDefaultsTreasureSettingsStore(suiteName: suite)
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }

        #expect(store1.load().isEnabled == false)
        store1.setEnabled(true)
        #expect(store1.load().isEnabled == true)

        let store2 = UserDefaultsTreasureSettingsStore(suiteName: suite)
        #expect(store2.load().isEnabled == true)
        store2.setEnabled(false)
        #expect(store1.load().isEnabled == false)

        let inMemory = InMemoryTreasureSettingsStore()
        #expect(inMemory.load().isEnabled == false)
        inMemory.setEnabled(true)
        #expect(inMemory.load().isEnabled == true)
    }

    // 11. Round 1 复审回归：重复 ID 拒写不复活已停用条目、upgradeLegacy 不放宽策略、多源更新双源 lastUsedAt、删不存在 ID 不虚增版本
    @Test func round1RegressionsDuplicateIDLegacyUpgradeMultiSourceLastUsedAtAndNoopDelete() throws {
        let store = try MemoryStore(inMemory: true)
        let idA = fixedUUID(951)
        let idB = fixedUUID(952)
        _ = try store.saveTreasure(makeRiddleRequest(id: idA, title: "原A", body: "谜面A", answer: "答案A"), expectedLibraryVersion: 0, at: baseDate)
        _ = try store.updateTreasureRecallPolicy(id: idA, policy: .disabled, expectedLibraryVersion: 1, at: baseDate.addingTimeInterval(5))

        // (a) 重复 request.id + 新 structureKey 必须拒写，严禁 SwiftData 静默 upsert 复活已停用条目
        #expect(throws: TreasureStoreError.invalidContent("Duplicate treasure ID.")) {
            _ = try store.saveTreasure(
                makeRiddleRequest(id: idA, title: "新标题", body: "全新谜面", answer: "全新答案", recallPolicy: .automatic),
                expectedLibraryVersion: 2,
                at: baseDate.addingTimeInterval(10)
            )
        }
        let afterDupID = try #require(try store.treasureSnapshot().items.first(where: { $0.id == idA }))
        #expect(afterDupID.recallPolicy == .disabled)
        #expect(afterDupID.title == "原A")

        // (b) upgradeLegacyTreasure 绝不放宽已有 .disabled
        let upgradedExisting = try store.upgradeLegacyTreasure(
            TreasureLegacyRecord(
                id: idA,
                kind: .riddle,
                title: "原A",
                body: "谜面A",
                answer: "答案A",
                hint: nil,
                legacyBlocked: false,
                recallPolicy: .automatic,
                sourceTurnIDs: [fixedUUID(953)],
                sourceExcerpt: "谜面A",
                assessmentStrategyVersion: "phase2-baseline-v1",
                createdAt: baseDate
            ),
            currentStrategyVersion: "phase2-baseline-v1",
            at: baseDate.addingTimeInterval(15)
        )
        #expect(upgradedExisting.recallPolicy == .disabled)

        // (c) 多源播放同时更新主来源 A 与副来源 B 的 lastUsedAt（先恢复 A 使其处于合法 .automatic 状态）
        _ = try store.restoreTreasure(id: idA, expectedLibraryVersion: nil, at: baseDate.addingTimeInterval(20))
        _ = try store.saveTreasure(makeRiddleRequest(id: idB, title: "原B", body: "谜面B", answer: "答案B"), expectedLibraryVersion: nil, at: baseDate)
        let playTime = baseDate.addingTimeInterval(120)
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: fixedUUID(954),
                kind: .riddle,
                source: .adaptation,
                primaryTreasureID: idA,
                sourceRefs: [
                    TreasureSourceRef(treasureID: idA, revision: 1),
                    TreasureSourceRef(treasureID: idB, revision: 1),
                ],
                structureKey: "adapt-ab-last-used",
                contentHash: "hash-ab-last-used",
                startedAt: playTime,
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: playTime
        )
        let itemsByID = Dictionary(uniqueKeysWithValues: try store.treasureSnapshot().items.map { ($0.id, $0) })
        #expect(itemsByID[idA]?.lastUsedAt == playTime)
        #expect(itemsByID[idB]?.lastUsedAt == playTime)

        // (d) 删除不存在的 ID 保持幂等且不虚增 libraryVersion
        let versionBeforeNoop = try store.treasureLibraryVersion()
        try store.deleteTreasure(id: fixedUUID(999), expectedLibraryVersion: versionBeforeNoop)
        #expect(try store.treasureLibraryVersion() == versionBeforeNoop)
    }

    // 12. P0-2 & P1-6 回归：已停用条目禁止直接改策略、来源引用/版本校验、重复 delivery ID 与重复 preference ID 拦截
    @Test func p0AndP1StoreIntegrityGuardsDisabledPolicySourceReferencesAndUniqueIDs() throws {
        let store = try MemoryStore(inMemory: true)
        let itemID = fixedUUID(960)
        _ = try store.saveTreasure(
            makeRiddleRequest(id: itemID, title: "原题", body: "原谜面", answer: "原答案", recallPolicy: .automatic),
            expectedLibraryVersion: 0,
            at: baseDate
        )
        _ = try store.updateTreasureRecallPolicy(
            id: itemID,
            policy: .disabled,
            expectedLibraryVersion: 1,
            at: baseDate.addingTimeInterval(5)
        )

        // ① .disabled 条目调用 updateTreasureRecallPolicy(..., policy: .explicitOnly / .automatic) 抛 cannotModifyDisabledItemWithoutRestore
        #expect(throws: TreasureStoreError.cannotModifyDisabledItemWithoutRestore(itemID)) {
            _ = try store.updateTreasureRecallPolicy(
                id: itemID,
                policy: .explicitOnly,
                expectedLibraryVersion: 2,
                at: baseDate.addingTimeInterval(10)
            )
        }
        #expect(throws: TreasureStoreError.cannotModifyDisabledItemWithoutRestore(itemID)) {
            _ = try store.updateTreasureRecallPolicy(
                id: itemID,
                policy: .automatic,
                expectedLibraryVersion: 2,
                at: baseDate.addingTimeInterval(10)
            )
        }
        #expect(try store.treasureSnapshot().items.first?.recallPolicy == .disabled)

        // 仅 restoreTreasure 可恢复
        let restored = try store.restoreTreasure(id: itemID, expectedLibraryVersion: 2, at: baseDate.addingTimeInterval(15))
        #expect(restored.recallPolicy == .automatic)

        // 纠正谜底将 revision 升级到 2
        _ = try store.saveTreasure(
            makeRiddleRequest(
                id: fixedUUID(961),
                title: "原题",
                body: "原谜面",
                answer: "新答案",
                correctionTargetID: itemID
            ),
            expectedLibraryVersion: 3,
            at: baseDate.addingTimeInterval(20)
        )

        // ② recordTreasureDelivery 引用旧 revision 抛 invalidSourceReference 且不入库
        #expect(throws: TreasureStoreError.invalidSourceReference(treasureID: itemID, expectedRevision: 1, actualRevision: 2)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    id: fixedUUID(970),
                    playID: fixedUUID(971),
                    kind: .riddle,
                    source: .userRetell,
                    primaryTreasureID: itemID,
                    sourceRefs: [TreasureSourceRef(treasureID: itemID, revision: 1)],
                    structureKey: "old-rev",
                    contentHash: "old-rev-hash",
                    startedAt: baseDate.addingTimeInterval(25),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(25)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // 引用已删除/不存在来源抛 invalidSourceReference 且不入库
        let missingID = fixedUUID(998)
        #expect(throws: TreasureStoreError.invalidSourceReference(treasureID: missingID, expectedRevision: 1, actualRevision: nil)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    id: fixedUUID(972),
                    playID: fixedUUID(973),
                    kind: .riddle,
                    source: .userRetell,
                    primaryTreasureID: missingID,
                    sourceRefs: [TreasureSourceRef(treasureID: missingID, revision: 1)],
                    structureKey: "missing-src",
                    contentHash: "missing-src-hash",
                    startedAt: baseDate.addingTimeInterval(26),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(26)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // ③ recordTreasureDelivery 重复 id 抛 duplicateDeliveryID 且不覆写旧记录
        let sharedDeliveryID = fixedUUID(974)
        let firstPlayID = fixedUUID(975)
        let secondPlayID = fixedUUID(976)
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                id: sharedDeliveryID,
                playID: firstPlayID,
                kind: .joke,
                source: .fresh,
                structureKey: "first-fresh",
                contentHash: "first-hash",
                startedAt: baseDate.addingTimeInterval(30),
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate.addingTimeInterval(30)
        )
        #expect(throws: TreasureStoreError.duplicateDeliveryID(sharedDeliveryID)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    id: sharedDeliveryID,
                    playID: secondPlayID,
                    kind: .joke,
                    source: .fresh,
                    structureKey: "second-fresh",
                    contentHash: "second-hash",
                    startedAt: baseDate.addingTimeInterval(35),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(35)
            )
        }
        let deliveries = try store.treasureSnapshot().deliveries
        #expect(deliveries.count == 1)
        #expect(deliveries[0].playID == firstPlayID)
        #expect(deliveries[0].structureKey == "first-fresh")

        // ④ upsertTreasurePreference 不同 scopeKey 复用已有 id 抛 duplicatePreferenceID 且不覆写旧偏好
        let sharedPrefID = fixedUUID(980)
        try store.upsertTreasurePreference(
            TreasurePreferenceSnapshot(
                id: sharedPrefID,
                scopeKey: "kind:joke",
                explicitScore: 2,
                recallBias: 4,
                lastFeedbackEventID: nil,
                updatedAt: baseDate.addingTimeInterval(40)
            ),
            expectedLibraryVersion: nil
        )
        #expect(throws: TreasureStoreError.duplicatePreferenceID(sharedPrefID)) {
            try store.upsertTreasurePreference(
                TreasurePreferenceSnapshot(
                    id: sharedPrefID,
                    scopeKey: "kind:story",
                    explicitScore: -1,
                    recallBias: -2,
                    lastFeedbackEventID: nil,
                    updatedAt: baseDate.addingTimeInterval(45)
                ),
                expectedLibraryVersion: nil
            )
        }
        let prefs = try store.treasureSnapshot().preferences
        #expect(prefs.count == 1)
        #expect(prefs[0].scopeKey == "kind:joke")
        #expect(prefs[0].explicitScore == 2)
    }

    // 13. Round 2 P1-4 回归：recordTreasureDelivery 事务内二次权限核验
    @Test func round2RegressionRecordDeliveryEnforcesTransactionalSourcePolicyAuthorization() throws {
        let store = try MemoryStore(inMemory: true)
        let disabledID = fixedUUID(990)
        let explicitID = fixedUUID(991)

        _ = try store.saveTreasure(
            makeRiddleRequest(id: disabledID, title: "将停用谜语", body: "停用谜面", answer: "停用答案", recallPolicy: .automatic),
            expectedLibraryVersion: 0,
            at: baseDate
        )
        _ = try store.updateTreasureRecallPolicy(
            id: disabledID,
            policy: .disabled,
            expectedLibraryVersion: 1,
            at: baseDate.addingTimeInterval(1)
        )
        _ = try store.saveTreasure(
            makeRiddleRequest(id: explicitID, title: "仅点名谜语", body: "仅点名谜面", answer: "仅点名答案", recallPolicy: .explicitOnly),
            expectedLibraryVersion: 2,
            at: baseDate.addingTimeInterval(2)
        )

        // ① .disabled 条目登记 .userRetell 抛 unauthorizedSourceUsage 且 0 入库
        #expect(throws: TreasureStoreError.unauthorizedSourceUsage(treasureID: disabledID, policy: .disabled, source: .userRetell)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    playID: fixedUUID(992),
                    kind: .riddle,
                    source: .userRetell,
                    primaryTreasureID: disabledID,
                    sourceRefs: [TreasureSourceRef(treasureID: disabledID, revision: 1)],
                    structureKey: "disabled-retell",
                    contentHash: "disabled-retell-hash",
                    startedAt: baseDate.addingTimeInterval(10),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(10)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // ② .disabled 条目登记 .adaptation 抛 unauthorizedSourceUsage 且 0 入库
        #expect(throws: TreasureStoreError.unauthorizedSourceUsage(treasureID: disabledID, policy: .disabled, source: .adaptation)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    playID: fixedUUID(993),
                    kind: .riddle,
                    source: .adaptation,
                    primaryTreasureID: disabledID,
                    sourceRefs: [TreasureSourceRef(treasureID: disabledID, revision: 1)],
                    structureKey: "disabled-adapt",
                    contentHash: "disabled-adapt-hash",
                    startedAt: baseDate.addingTimeInterval(11),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(11)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.isEmpty)

        // ③ .explicitOnly 条目登记 .userRetell 成功
        let retellPlayID = fixedUUID(994)
        let allowedDelivery = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: retellPlayID,
                kind: .riddle,
                source: .userRetell,
                primaryTreasureID: explicitID,
                sourceRefs: [TreasureSourceRef(treasureID: explicitID, revision: 1)],
                structureKey: "explicit-retell",
                contentHash: "explicit-retell-hash",
                startedAt: baseDate.addingTimeInterval(12),
                completed: true
            ),
            expectedLibraryVersion: nil,
            at: baseDate.addingTimeInterval(12)
        )
        #expect(allowedDelivery.playID == retellPlayID)
        #expect(try store.treasureSnapshot().deliveries.count == 1)

        // ④ .explicitOnly 条目登记 .adaptation 抛 unauthorizedSourceUsage 且不入库
        #expect(throws: TreasureStoreError.unauthorizedSourceUsage(treasureID: explicitID, policy: .explicitOnly, source: .adaptation)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    playID: fixedUUID(995),
                    kind: .riddle,
                    source: .adaptation,
                    primaryTreasureID: explicitID,
                    sourceRefs: [TreasureSourceRef(treasureID: explicitID, revision: 1)],
                    structureKey: "explicit-adapt",
                    contentHash: "explicit-adapt-hash",
                    startedAt: baseDate.addingTimeInterval(13),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(13)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.count == 1)

        // ⑤ .explicitOnly 条目作为 .fresh sourceRefs 灵感引用抛 unauthorizedSourceUsage 且不入库
        #expect(throws: TreasureStoreError.unauthorizedSourceUsage(treasureID: explicitID, policy: .explicitOnly, source: .fresh)) {
            _ = try store.recordTreasureDelivery(
                TreasureDeliveryRequest(
                    playID: fixedUUID(996),
                    kind: .riddle,
                    source: .fresh,
                    primaryTreasureID: nil,
                    sourceRefs: [TreasureSourceRef(treasureID: explicitID, revision: 1)],
                    structureKey: "explicit-fresh-ref",
                    contentHash: "explicit-fresh-ref-hash",
                    startedAt: baseDate.addingTimeInterval(14),
                    completed: true
                ),
                expectedLibraryVersion: nil,
                at: baseDate.addingTimeInterval(14)
            )
        }
        #expect(try store.treasureSnapshot().deliveries.count == 1)
    }

    // 12. Phase 3: markTreasureDeliveryCompleted 正例、版本冲突拒绝与已删不复活
    @Test func markDeliveryCompletedAndRejectDeletedOrStale() throws {
        let store = try MemoryStore(inMemory: true)
        let playID = fixedUUID(1201)
        let recorded = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: playID,
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: "",
                contentHash: "",
                startedAt: baseDate,
                completed: false
            ),
            expectedLibraryVersion: 0,
            at: baseDate
        )
        #expect(recorded.completed == false)
        let versionAfterRecord = try store.treasureLibraryVersion()
        #expect(versionAfterRecord == 1)

        // 旧版本号拒绝
        #expect(throws: TreasureStoreError.versionConflict(expected: 0, actual: 1)) {
            _ = try store.markTreasureDeliveryCompleted(
                playID: playID,
                structureKey: "stale-key",
                contentHash: "stale-hash",
                expectedLibraryVersion: 0
            )
        }
        #expect(try store.treasureSnapshot().deliveries.first?.completed == false)

        // 正例：completed == true，更新 structureKey/contentHash，版本 +1
        let updated = try store.markTreasureDeliveryCompleted(
            playID: playID,
            structureKey: "joke-key-final",
            contentHash: "joke-hash-final",
            expectedLibraryVersion: versionAfterRecord
        )
        #expect(updated.delivery.completed == true)
        #expect(updated.delivery.structureKey == "joke-key-final")
        #expect(updated.delivery.contentHash == "joke-hash-final")
        #expect(updated.libraryVersion == versionAfterRecord + 1)
        #expect(try store.treasureLibraryVersion() == versionAfterRecord + 1)

        // 删除后再标记完成：抛 deliveryNotFound 且库内记录数仍为 0（零复活）
        try store.deleteTreasureDelivery(playID: playID, expectedLibraryVersion: updated.libraryVersion)
        let versionAfterDelete = try store.treasureLibraryVersion()
        #expect(try store.treasureSnapshot().deliveries.isEmpty)
        #expect(throws: TreasureStoreError.deliveryNotFound(playID)) {
            _ = try store.markTreasureDeliveryCompleted(
                playID: playID,
                structureKey: "resurrect-key",
                contentHash: "resurrect-hash",
                expectedLibraryVersion: versionAfterDelete
            )
        }
        #expect(try store.treasureSnapshot().deliveries.isEmpty)
        #expect(try store.treasureLibraryVersion() == versionAfterDelete)

        // 已停用新作标记不允许被 markTreasureDeliveryCompleted 标为完成
        let disabledPlayID = fixedUUID(1202)
        _ = try store.recordTreasureDelivery(
            TreasureDeliveryRequest(
                playID: disabledPlayID,
                kind: .joke,
                source: .fresh,
                primaryTreasureID: nil,
                sourceRefs: [],
                structureKey: "",
                contentHash: "",
                startedAt: baseDate,
                completed: false
            ),
            expectedLibraryVersion: nil,
            at: baseDate
        )
        _ = try store.promoteFreshDeliveryToDisabledMarker(
            playID: disabledPlayID,
            safeShortTitle: "停用笑话",
            expectedLibraryVersion: nil,
            at: baseDate
        )
        #expect(throws: TreasureStoreError.self) {
            _ = try store.markTreasureDeliveryCompleted(
                playID: disabledPlayID,
                structureKey: "should-fail",
                contentHash: "should-fail",
                expectedLibraryVersion: nil
            )
        }
        #expect(try store.treasureSnapshot().deliveries.first(where: { $0.playID == disabledPlayID })?.completed == false)
    }
}

extension TreasureStoreTests {
    @Test func retellingWithNewTitlePreservesOriginal() throws {
        let store = try MemoryStore(inMemory: true)
        _ = try store.saveTreasure(makeRiddleRequest(), expectedLibraryVersion: 0, at: baseDate)
        let retelling = makeRiddleRequest(id: fixedUUID(202), title: "另一标题", recallPolicy: .explicitOnly,
                                          sessionID: fixedUUID(203))
        _ = try store.saveTreasure(retelling, expectedLibraryVersion: 1, at: baseDate)
        let items = try store.treasureSnapshot().items
        #expect(items.count == 1)
        #expect(items.first?.sourceSessionID == fixedUUID(1))
        #expect(items.first?.recallPolicy == .explicitOnly)
    }
}

extension TreasureStoreTests {
    private func authorization(session: Int, turn: Int, answer: String, version: Int64,
                               correcting: Bool = false, permit: Bool = true) throws -> TreasureAuthorizedSave {
        let question = "白天躲起来，晚上出来？"
        let raw = (correcting ? "更正" : "这是我原创的") + "谜语：" + question + "谜底是" + answer
        let fragment = TreasureTurnFragment(sessionID: fixedUUID(session), turnID: fixedUUID(turn),
            turnNumber: 1, userFinalText: raw, recordedAt: baseDate)
        let output = OSAllocatedUnfairLock<TreasureSealedEvidence?>(initialState: nil)
        let gate = TreasureRecordingGate(clock: SystemClock(), isFeatureEnabled: { true },
            currentLibraryVersion: { version }, forwardToRecorder: { _ in },
            collect: { seal in output.withLock { $0 = seal } })
        gate.handle(.sessionStarted(fragment.sessionID, baseDate))
        gate.stage(.init(sessionID: fragment.sessionID, connection: 1, turnID: fragment.turnID, generation: 1,
                         time: baseDate, phase: .finished(raw, final: true), interrupted: false, exclusive: false),
                   decision: .share(batch: fixedUUID(turn + 50), precedingVersion: 0, excerpt: raw,
                                    ordinaryPrefix: nil, complete: true, limit: .automatic))
        gate.handle(.turnFinished(fragment.sessionID, .init(id: fragment.turnID, startedAt: baseDate, endedAt: baseDate,
            userText: raw, userEmotion: nil, assistantText: "", assistantEmotions: [],
            wasInterrupted: false, answerLatencyMs: nil)))
        let evidence = try #require(output.withLock { $0 })
        let candidate = TreasureCandidate(kind: .riddle, title: question, body: question, answer: answer, hint: nil,
            sourceTurnIDs: [fragment.turnID], sourceExcerpt: raw, isExplicitlyUserOriginal: !correcting)
        let draft = TreasureCommitDraft(candidate: candidate, effectivePolicy: .automatic,
            assessmentStrategyVersion: "pilot", expectedLibraryVersion: version)
        return .init(evidence: evidence, draft: draft, currentLimit: { permit ? .explicitOnly : nil })
    }

    @Test func authorizedReplayCorrectionAndFailure() throws {
        let store = try MemoryStore(inMemory: true)
        let first = try store.saveAuthorizedTreasure(authorization(session: 1, turn: 2, answer: "月亮", version: 0), at: baseDate)
        let replay = try store.saveAuthorizedTreasure(authorization(session: 1, turn: 2, answer: "月亮", version: 1), at: baseDate)
        #expect(first.id == replay.id && first.created && !replay.created && replay.library == 1)
        for (session, permit) in [(1, false), (2, true)] {
            #expect(throws: TreasureStoreError.missingSourceAssociation) {
                _ = try store.saveAuthorizedTreasure(authorization(session: session, turn: 3, answer: "太阳",
                    version: 1, correcting: true, permit: permit), at: baseDate)
            }
        }
        try store.recordTreasureChallengeResult(id: first.id,
            result: .init(challenger: .assistant, guessedCorrectly: true, recordedAt: baseDate),
            expectedLibraryVersion: 1)
        let correction = try authorization(session: 1, turn: 3, answer: "太阳", version: 2, correcting: true)
        store.beforeSave = { throw InjectedFailure.saveFailed }
        #expect(throws: InjectedFailure.self) { _ = try store.saveAuthorizedTreasure(correction, at: baseDate) }
        store.beforeSave = nil
        #expect(try store.treasureLibraryVersion() == 2)
        let updated = try store.saveAuthorizedTreasure(correction, at: baseDate)
        #expect(updated.corrected && updated.id == first.id && updated.revision == 2)
        let item = try #require(try store.treasureSnapshot().items.first)
        #expect(item.sourceTurnIDs == [fixedUUID(2), fixedUUID(3)])
        #expect(item.isExplicitlyUserOriginal && item.lastChallengeResult == nil)
        #expect(item.recallPolicy == .explicitOnly)
        let correct = item.answer == "太阳"
        #expect(correct)
    }
}

extension TreasureStoreTests {
    @Test func reviewDisabledCorrectionRetainsScopeOnRestart() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "disabled-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "store")
        let id = fixedUUID(21)
        do {
            let store = try MemoryStore(url: url)
            _ = try store.saveTreasure(makeRiddleRequest(id: id), expectedLibraryVersion: 0, at: baseDate)
            _ = try store.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: 1, at: baseDate)
            _ = try store.saveTreasure(makeRiddleRequest(answer: "清水", recallPolicy: .explicitOnly,
                correctionTargetID: id), expectedLibraryVersion: 2, at: baseDate)
        }
        let store = try MemoryStore(url: url)
        let restored = try store.restoreTreasure(id: id, expectedLibraryVersion: 3, at: baseDate)
        #expect(restored.recallPolicy == .explicitOnly)
    }
}
