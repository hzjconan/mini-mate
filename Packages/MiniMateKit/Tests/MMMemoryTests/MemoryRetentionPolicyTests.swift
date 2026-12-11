import Foundation
import Testing
@testable import MMMemory

struct MemoryRetentionPolicyTests {
    private let policy = MemoryRetentionPolicy()
    private let base = Date(timeIntervalSince1970: 1_765_000_000)

    private func uuid(_ suffix: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", suffix))!
    }

    private func session(
        id: UUID,
        startedOffset: TimeInterval,
        endedOffset: TimeInterval?,
        mode: String = "online",
        isSummarized: Bool = true,
        turnCount: Int = 2,
        summaries: [RetentionSummarySnapshot] = []
    ) -> RetentionSessionSnapshot {
        RetentionSessionSnapshot(
            id: id,
            startedAt: base.addingTimeInterval(startedOffset),
            endedAt: endedOffset.map { base.addingTimeInterval($0) },
            mode: mode,
            isSummarized: isSummarized,
            turnCount: turnCount,
            summaries: summaries
        )
    }

    private func summary(
        id: UUID,
        kind: String,
        offset: TimeInterval
    ) -> RetentionSummarySnapshot {
        RetentionSummarySnapshot(
            id: id,
            kind: kind,
            createdAt: base.addingTimeInterval(offset)
        )
    }

    @Test func rt1AndRt5KeepActiveAndOldPendingSessions() {
        let activeID = uuid(1)
        let pendingID = uuid(2)
        let recent1 = uuid(3)
        let recent2 = uuid(4)
        let recent3 = uuid(5)

        let activeRolling = summary(id: uuid(101), kind: "rolling", offset: 10)
        let pendingRolling = summary(id: uuid(102), kind: "rolling", offset: 20)

        let sessions = [
            session(id: activeID, startedOffset: 1, endedOffset: nil, isSummarized: false, turnCount: 1, summaries: [activeRolling]),
            session(id: pendingID, startedOffset: 2, endedOffset: 3, isSummarized: false, turnCount: 1, summaries: [pendingRolling]),
            session(id: recent1, startedOffset: 100, endedOffset: 110, isSummarized: true, turnCount: 2),
            session(id: recent2, startedOffset: 200, endedOffset: 210, isSummarized: true, turnCount: 2),
            session(id: recent3, startedOffset: 300, endedOffset: 310, isSummarized: true, turnCount: 2),
        ]

        let plan = policy.plan(sessions: sessions)
        #expect(plan.deletedSessionIDs.isEmpty)
        #expect(plan.deletedSummaryIDs.isEmpty)
        #expect(plan.isEmpty)
    }

    @Test func rt2DeletesRollingOnlyForSummarizedSessions() {
        let summarizedID = uuid(1)
        let pendingID = uuid(2)
        let activeID = uuid(3)

        let sumRolling = summary(id: uuid(10), kind: "rolling", offset: 10)
        let sumFinal = summary(id: uuid(11), kind: "final", offset: 20)
        let pendingRolling = summary(id: uuid(12), kind: "rolling", offset: 30)
        let activeRolling = summary(id: uuid(13), kind: "rolling", offset: 40)

        let sessions = [
            session(id: summarizedID, startedOffset: 10, endedOffset: 20, isSummarized: true, summaries: [sumRolling, sumFinal]),
            session(id: pendingID, startedOffset: 30, endedOffset: 40, isSummarized: false, turnCount: 1, summaries: [pendingRolling]),
            session(id: activeID, startedOffset: 50, endedOffset: nil, isSummarized: false, turnCount: 1, summaries: [activeRolling]),
        ]

        let plan = policy.plan(sessions: sessions)
        #expect(plan.deletedSessionIDs.isEmpty)
        #expect(plan.deletedSummaryIDs == [sumRolling.id])
    }

    @Test func rt3KeepsExactlyTwoFinalSummariesWithDeterministicTieBreak() {
        let s1 = uuid(1)
        let s2 = uuid(2)
        let s3 = uuid(3)

        // Two finals at exact boundary (2) -> nothing deleted
        let f1 = summary(id: uuid(20), kind: "final", offset: 100)
        let f2 = summary(id: uuid(10), kind: "final", offset: 100)
        let twoPlan = policy.plan(sessions: [
            session(id: s1, startedOffset: 10, endedOffset: 20, summaries: [f1]),
            session(id: s2, startedOffset: 30, endedOffset: 40, summaries: [f2]),
        ])
        #expect(twoPlan.isEmpty)

        // Three finals with identical createdAt -> tie-break by id.uuidString ascending keeps uuid(10) and uuid(20), deletes uuid(30)
        let f3 = summary(id: uuid(30), kind: "final", offset: 100)
        let threePlan = policy.plan(sessions: [
            session(id: s1, startedOffset: 10, endedOffset: 20, summaries: [f3]),
            session(id: s2, startedOffset: 30, endedOffset: 40, summaries: [f1]),
            session(id: s3, startedOffset: 50, endedOffset: 60, summaries: [f2]),
        ])
        #expect(threePlan.deletedSessionIDs.isEmpty)
        #expect(threePlan.deletedSummaryIDs == [f3.id])
    }

    @Test func rt4AndRt5KeepRecentThreeLocalSessionsIncludingEmptyAndCascadeOlderOnes() {
        let oldest = uuid(1)
        let s2 = uuid(2)
        let s3Empty = uuid(3)
        let s4 = uuid(4)

        let oldestRolling = summary(id: uuid(100), kind: "rolling", offset: 10)
        let oldestFinal = summary(id: uuid(101), kind: "final", offset: 15)
        let f2 = summary(id: uuid(102), kind: "final", offset: 25)
        let f4 = summary(id: uuid(104), kind: "final", offset: 45)

        // Exactly 3 ended local sessions -> none deleted
        let threePlan = policy.plan(sessions: [
            session(id: s2, startedOffset: 20, endedOffset: 25, summaries: [f2]),
            session(id: s3Empty, startedOffset: 30, endedOffset: 35, isSummarized: false, turnCount: 0),
            session(id: s4, startedOffset: 40, endedOffset: 45, summaries: [f4]),
        ])
        #expect(threePlan.isEmpty)

        // 4 ended local sessions: empty session s3 occupies a recent slot -> oldest is deleted (and its summaries cascade, NOT listed in deletedSummaryIDs)
        let fourPlan = policy.plan(sessions: [
            session(id: oldest, startedOffset: 10, endedOffset: 15, isSummarized: true, turnCount: 3, summaries: [oldestRolling, oldestFinal]),
            session(id: s2, startedOffset: 20, endedOffset: 25, isSummarized: true, turnCount: 2, summaries: [f2]),
            session(id: s3Empty, startedOffset: 30, endedOffset: 35, isSummarized: false, turnCount: 0),
            session(id: s4, startedOffset: 40, endedOffset: 45, isSummarized: true, turnCount: 2, summaries: [f4]),
        ])
        #expect(fourPlan.deletedSessionIDs == [oldest])
        #expect(fourPlan.deletedSummaryIDs.isEmpty)
    }

    @Test func rt4AndRt5ImportedSessionDoesNotTakeRecentSlotAndDiesWithoutRetainedFinal() {
        let local1 = uuid(1)
        let local2 = uuid(2)
        let local3 = uuid(3)
        let importedRecent = uuid(4)
        let importedOld = uuid(5)

        let fLocal2 = summary(id: uuid(20), kind: "final", offset: 200)
        let fImportedRecent = summary(id: uuid(30), kind: "final", offset: 300)
        let fImportedOld = summary(id: uuid(10), kind: "final", offset: 50)

        let sessions = [
            session(id: local1, startedOffset: 10, endedOffset: 100, isSummarized: true, turnCount: 1),
            session(id: local2, startedOffset: 20, endedOffset: 200, isSummarized: true, turnCount: 1, summaries: [fLocal2]),
            session(id: local3, startedOffset: 30, endedOffset: 250, isSummarized: true, turnCount: 1),
            session(id: importedRecent, startedOffset: 300, endedOffset: 300, mode: "imported", isSummarized: true, turnCount: 0, summaries: [fImportedRecent]),
            session(id: importedOld, startedOffset: 50, endedOffset: 50, mode: "imported", isSummarized: true, turnCount: 0, summaries: [fImportedOld]),
        ]

        let plan = policy.plan(sessions: sessions)
        // local1, local2, local3 are the 3 recent local sessions (importedRecent does NOT steal a slot).
        // importedRecent holds a retained final (offset 300) -> kept.
        // importedOld's final (offset 50) is evicted -> importedOld deleted (cascading fImportedOld).
        #expect(plan.deletedSessionIDs == [importedOld])
        #expect(plan.deletedSummaryIDs.isEmpty)
    }

    @Test func rt5KeepsOldSessionIfItHoldsRetainedFinal() {
        let oldWithFinal = uuid(1)
        let recent1 = uuid(2)
        let recent2 = uuid(3)
        let recent3 = uuid(4)

        let retainedFinal = summary(id: uuid(50), kind: "final", offset: 500)
        let oldRolling = summary(id: uuid(51), kind: "rolling", offset: 10)

        let sessions = [
            session(id: oldWithFinal, startedOffset: 1, endedOffset: 10, isSummarized: true, turnCount: 2, summaries: [retainedFinal, oldRolling]),
            session(id: recent1, startedOffset: 100, endedOffset: 110, isSummarized: true, turnCount: 1),
            session(id: recent2, startedOffset: 200, endedOffset: 210, isSummarized: true, turnCount: 1),
            session(id: recent3, startedOffset: 300, endedOffset: 310, isSummarized: true, turnCount: 1),
        ]

        let plan = policy.plan(sessions: sessions)
        #expect(plan.deletedSessionIDs.isEmpty)
        #expect(plan.deletedSummaryIDs == [oldRolling.id])
    }

    @Test func rt6UnknownSummaryKindFollowsOwningSession() {
        let keptID = uuid(1)
        let deletedID = uuid(2)
        let r1 = uuid(3), r2 = uuid(4)

        let keptUnknown = summary(id: uuid(60), kind: "experimental", offset: 10)
        let deletedUnknown = summary(id: uuid(61), kind: "experimental", offset: 5)

        let threeRecentSessions = [
            session(id: deletedID, startedOffset: 1, endedOffset: 5, isSummarized: true, turnCount: 1, summaries: [deletedUnknown]),
            session(id: keptID, startedOffset: 10, endedOffset: 100, isSummarized: true, turnCount: 1, summaries: [keptUnknown]),
            session(id: r1, startedOffset: 20, endedOffset: 200, isSummarized: true, turnCount: 1),
            session(id: r2, startedOffset: 30, endedOffset: 300, isSummarized: true, turnCount: 1),
        ]

        let plan = policy.plan(sessions: threeRecentSessions)
        #expect(plan.deletedSessionIDs == [deletedID])
        #expect(plan.deletedSummaryIDs.isEmpty)
    }

    @Test func rt8DeterministicOrderingAndIdempotence() {
        let s1 = uuid(10), s2 = uuid(2), s3 = uuid(30), s4 = uuid(40), s5 = uuid(50)
        let rA = summary(id: uuid(90), kind: "rolling", offset: 10)
        let rB = summary(id: uuid(80), kind: "rolling", offset: 20)
        let fOld = summary(id: uuid(70), kind: "final", offset: 50)
        let fMid = summary(id: uuid(71), kind: "final", offset: 150)
        let fNew = summary(id: uuid(72), kind: "final", offset: 250)

        let input = [
            session(id: s1, startedOffset: 1, endedOffset: 5, isSummarized: true, turnCount: 1),
            session(id: s2, startedOffset: 2, endedOffset: 6, isSummarized: true, turnCount: 1),
            session(id: s3, startedOffset: 30, endedOffset: 100, isSummarized: true, turnCount: 1, summaries: [rA, fOld]),
            session(id: s4, startedOffset: 40, endedOffset: 200, isSummarized: true, turnCount: 1, summaries: [rB, fMid]),
            session(id: s5, startedOffset: 50, endedOffset: 300, isSummarized: true, turnCount: 1, summaries: [fNew]),
        ]

        let plan1 = policy.plan(sessions: input)
        let plan2 = policy.plan(sessions: input.reversed())
        #expect(plan1 == plan2)
        #expect(plan1.deletedSessionIDs == [s2, s1]) // uuid(2) < uuid(10)
        #expect(plan1.deletedSummaryIDs == [fOld.id, rB.id, rA.id]) // 70 < 80 < 90

        // Apply plan in-memory and re-run -> empty plan (idempotent)
        let delSessions = Set(plan1.deletedSessionIDs)
        let delSummaries = Set(plan1.deletedSummaryIDs)
        let after = input.filter { !delSessions.contains($0.id) }.map { item in
            RetentionSessionSnapshot(
                id: item.id,
                startedAt: item.startedAt,
                endedAt: item.endedAt,
                mode: item.mode,
                isSummarized: item.isSummarized,
                turnCount: item.turnCount,
                summaries: item.summaries.filter { !delSummaries.contains($0.id) }
            )
        }
        #expect(policy.plan(sessions: after).isEmpty)
    }
}
