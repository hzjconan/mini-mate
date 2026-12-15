import Foundation
import Testing
import MMCore
@testable import MMMemory

@MainActor
struct TreasureMemoryLinksTests {
    typealias Links = TreasureMemoryLinks

    @MainActor
    private final class Fixture {
        let store: MemoryStore
        let session = UUID()
        let now = Date(timeIntervalSince1970: 1000)
        let anchors = [UUID(), UUID()]
        let sources = [[UUID(), UUID()], [UUID()]]
        let lines = [["鸡蛋去赶考", "考了鸭蛋"], ["西瓜回家了"]]
        var keys: [TreasureSourceRef] = []
        var state: TreasureCollectionGuardState?
        let result: MaintenanceResult
        let summary: UUID
        lazy var links = Links(store: store, current: { [unowned self] in state })

        init(prepopulate: Int = 2, hint: String? = nil) throws {
            store = try MemoryStore(inMemory: true)
            try store.start(session, at: now, vendor: "fixture", mode: "test")
            for id in anchors {
                try store.append(.init(id: id, startedAt: now, endedAt: now, userText: "今天开心",
                    userEmotion: nil, assistantText: "", assistantEmotions: [], wasInterrupted: false,
                    answerLatencyMs: nil), to: session)
            }
            try store.end(session, at: now)
            result = try store.commitMemory(sessionID: session, kind: "final", coveredTurns: 2,
                extraction: .init(summary: "一起度过愉快的一天", facts: [], obsolete: []), at: now)
            summary = try #require(store.summaries(in: session).first?.id)
            for i in lines.indices.prefix(prepopulate) {
                let text = lines[i].joined()
                let request = TreasureSaveRequest(kind: .joke, title: "合成", body: text, hint: hint,
                    recallPolicy: i == 0 ? .automatic : .explicitOnly, sourceSessionID: session,
                    sourceTurnIDs: sources[i], sourceExcerpt: text, sourceVersion: sources[i].count,
                    assessmentStrategyVersion: "v")
                guard case let .created(item, _) = try store.saveTreasure(request, expectedLibraryVersion: nil, at: now)
                else { throw TreasureStoreError.missingSourceAssociation }
                keys.append(.init(treasureID: item.id, revision: item.revision))
            }
            try nextTurn()
        }

        func nextTurn(strategy: String = "v") throws {
            state = .init(isFeatureEnabled: true, versionStamp: .init(sessionOrBatchID: UUID(),
                operationGeneration: 1, libraryVersion: try store.treasureLibraryVersion(), strategyVersion: strategy))
        }

        func selection(_ i: Int, override: [String]? = nil, deadline: Date = .distantFuture,
                       clock: @escaping @MainActor @Sendable () -> Date = { Date() }) throws -> TreasureDiscovery.Selection {
            let stamp = try #require(state?.versionStamp)
            let batch = TreasureCollectionBatch(batchID: stamp.sessionOrBatchID, sessionID: session,
                versionStamp: stamp, fragments: sources[i].enumerated().map { offset, id in
                    .init(sessionID: session, turnID: id, turnNumber: offset + 1,
                          userFinalText: (override ?? lines[i])[offset], recordedAt: now)
                })
            let discovery = TreasureDiscovery { .complete($0, $0.approved) }
            return try #require(discovery.select(.finalCommitted,
                scope: .init(session: result.sessionID, stamp: stamp, approved: sources[i]), finals: batch,
                deadline: deadline, now: clock, current: { self.state }))
        }

        func event(_ anchor: Int, _ work: Int) -> Links.Confirmation {
            .init(summary: summary, anchors: [anchors[anchor]], source: sources[work], reference: keys[work])
        }

        func lookup(_ events: [Int], _ purpose: Links.Purpose = .mention,
                    reference: TreasureSourceRef? = nil) throws -> Links.Match {
            try links.lookup(summary: summary, anchors: events.map { [anchors[$0]] }, purpose: purpose,
                             reference: reference, stamp: state?.versionStamp, now: now)
        }
    }

    @Test func selectThenCreateAndBindUsingOnlyThatReceipt() throws {
        let f = try Fixture(prepopulate: 1)
        #expect(try f.links.confirm(f.event(0, 0), final: f.result, selection: f.selection(0)))
        try f.nextTurn()
        let unrelated = try f.selection(0)
        let selected = try f.selection(1)
        let batch = selected.batch
        let text = batch.fragments.map(\.userFinalText).joined()
        let request = TreasureSaveRequest(kind: .joke, title: "合成", body: text, sourceSessionID: batch.sessionID,
            sourceTurnIDs: batch.fragments.map(\.turnID), sourceExcerpt: text, sourceVersion: batch.fragments.count,
            assessmentStrategyVersion: batch.versionStamp.strategyVersion)
        let outcome = try f.store.saveTreasure(request, expectedLibraryVersion: batch.versionStamp.libraryVersion, at: f.now)
        guard case let .created(item, library) = outcome else { throw TreasureStoreError.missingSourceAssociation }
        f.keys.append(.init(treasureID: item.id, revision: item.revision))
        let receipt = TreasureSaveReceipt(id: item.id, revision: item.revision, library: library,
                                          created: true, corrected: false, storedKind: item.kind)
        f.state = .init(isFeatureEnabled: true, versionStamp: .init(sessionOrBatchID: batch.batchID,
            operationGeneration: batch.versionStamp.operationGeneration, libraryVersion: library,
            strategyVersion: batch.versionStamp.strategyVersion))
        #expect(try !f.links.confirm(f.event(0, 0), final: f.result, selection: unrelated, created: receipt))
        #expect(try !f.links.confirm(f.event(1, 1), final: f.result, selection: selected))
        #expect(try f.links.confirm(f.event(1, 1), final: f.result, selection: selected, created: receipt))
        try f.nextTurn()
        #expect(try f.lookup([0]) == .mention(f.keys[0]))
        #expect(try f.lookup([1]) == .mention(f.keys[1]))
        #expect(try f.lookup([1], .play(.named(treasureID: item.id)), reference: f.keys[1]) == .playCandidate(f.keys[1]))
        #expect(try !f.links.confirm(f.event(1, 1), final: f.result, selection: selected, created: receipt))
    }

    @Test func verifiedManyToManyAndFollowUp() throws {
        let f = try Fixture()
        let archive = try f.store.exportArchive(now: f.now)
        #expect(try f.lookup([0]) == .none)
        for (anchor, work) in [(0,0), (0,0), (1,0), (1,1)] {
            #expect(try f.links.confirm(f.event(anchor, work), final: f.result, selection: f.selection(work)))
        }
        #expect(f.links.count == 3)
        let initial = f.state?.versionStamp
        try f.nextTurn()
        #expect(try f.lookup([0]) == .mention(f.keys[0]))
        #expect(try f.lookup([1]) == .ambiguous)
        #expect(try f.lookup([0], reference: f.keys[1]) == .none)
        #expect(try f.lookup([1], .play(.named(treasureID: f.keys[1].treasureID)),
                             reference: f.keys[1]) == .playCandidate(f.keys[1]))
        #expect(try f.lookup([1], .play(.ordinary(kind: .joke, forceFresh: false))) == .none)
        #expect(try f.lookup([0], .play(.named(treasureID: f.keys[1].treasureID))) == .none)
        #expect(try f.links.lookup(summary: f.summary, anchors: [[f.anchors[0]]], purpose: .mention,
                                  reference: nil, stamp: initial, now: f.now) == .none)
        #expect(try f.store.exportArchive(now: f.now) == archive)
        #expect(archive.schemaVersion == 1)
        #expect(archive.summaries.map(\.text) == ["一起度过愉快的一天"])
    }

    @Test func cannotInferFromSessionOrUntrustedID() throws {
        let f = try Fixture()
        let selection = try f.selection(0)
        for anchors in [[], [UUID()], [f.anchors[0], f.anchors[0]], Array(f.anchors.reversed()), f.sources[0]] {
            let event = Links.Confirmation(summary: f.summary, anchors: anchors, source: f.sources[0], reference: f.keys[0])
            #expect(try !f.links.confirm(event, final: f.result, selection: selection))
        }
        for source in [[], [UUID()], Array(f.sources[0].reversed()), f.sources[1]] {
            let event = Links.Confirmation(summary: f.summary, anchors: f.anchors, source: source, reference: f.keys[0])
            #expect(try !f.links.confirm(event, final: f.result, selection: selection))
        }
        for result in [MaintenanceResult(sessionID: f.session, kind: "rolling", coveredTurns: 2, committed: true),
                       .init(sessionID: f.session, kind: "final", coveredTurns: 2, committed: false),
                       .init(sessionID: UUID(), kind: "final", coveredTurns: 2, committed: true)] {
            #expect(try !f.links.confirm(f.event(0, 0), final: result, selection: selection))
        }
        #expect(try !f.links.confirm(f.event(0, 1), final: f.result, selection: selection))
        #expect(try !f.links.confirm(f.event(0, 0), final: f.result,
                                    selection: f.selection(0, override: ["其他", "内容"])))
        try f.nextTurn()
        #expect(try !f.links.confirm(f.event(0, 0), final: f.result, selection: selection))
        #expect(f.links.count == 0)
    }

    enum Change: CaseIterable { case disable, delete, clear, removeSummary, expire, strategy, withdraw, revise }

    @Test(arguments: Change.allCases)
    func staleLinksCannotRevive(_ change: Change) throws {
        let f = try Fixture()
        #expect(try f.links.confirm(f.event(0, 0), final: f.result, selection: f.selection(0)))
        let id = f.keys[0].treasureID
        switch change {
        case .disable:
            _ = try f.store.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: f.now)
            _ = try f.store.restoreTreasure(id: id, expectedLibraryVersion: nil, at: f.now)
        case .delete:
            try f.store.deleteTreasure(id: id, expectedLibraryVersion: nil)
        case .clear: try f.store.clear()
        case .removeSummary:
            let archive = try f.store.exportArchive(now: f.now)
            try f.store.deleteSummary(f.summary)
            _ = try f.store.importArchive(archive, at: f.now)
        case .expire:
            let summaries = (1...2).map { ArchivedSummary(text: "新摘要\($0)", createdAt: f.now.addingTimeInterval(Double($0))) }
            _ = try f.store.importArchive(.init(exportedAt: f.now, facts: [], summaries: summaries), at: f.now)
            #expect(try f.store.summaries(in: f.session).isEmpty)
        case .strategy:
            try f.nextTurn(strategy: "next")
            #expect(try f.lookup([0]) == .none)
        case .withdraw:
            f.links.invalidate()
        case .revise:
            let request = TreasureSaveRequest(kind: .joke, title: "修正", body: "修正", sourceSessionID: f.session,
                sourceTurnIDs: [UUID()], sourceExcerpt: "修正", assessmentStrategyVersion: "v", correctionTargetID: id)
            _ = try f.store.saveTreasure(request, expectedLibraryVersion: nil, at: f.now)
        }
        try f.nextTurn()
        #expect(try f.lookup([0]) == .none)
    }

    @Test func ordinaryRecallRespectsCooldownAndRestrictedScope() throws {
        let f = try Fixture()
        for i in 0...1 {
            #expect(try f.links.confirm(f.event(i, i), final: f.result, selection: f.selection(i)))
        }
        try f.nextTurn()
        let request = Links.Purpose.play(.ordinary(kind: .joke, forceFresh: false))
        #expect(try f.lookup([0,1], request) == .none)
        func afterCooldown() throws -> Links.Match {
            try f.links.lookup(summary: f.summary, anchors: f.anchors.map { [$0] }, purpose: request,
                               reference: nil, stamp: f.state?.versionStamp, now: .distantFuture)
        }
        #expect(try afterCooldown() == .playCandidate(f.keys[0]))
        let stamp = try #require(f.state?.versionStamp)
        f.state = .init(isFeatureEnabled: true, userLimit: .explicitOnly, versionStamp: stamp)
        #expect(try afterCooldown() == .none)
        f.state = .init(isFeatureEnabled: true, isWithdrawn: true, versionStamp: stamp)
        #expect(try f.lookup([1]) == .none)
        try f.nextTurn()
        #expect(try f.lookup([1]) == .none)
    }

    @Test(arguments: [[RecallPolicy.automatic, .explicitOnly], [.explicitOnly, .automatic],
                      [.automatic, .explicitOnly, .automatic]])
    func reconfirmationRetainsTightestLimit(_ limits: [RecallPolicy]) throws {
        let f = try Fixture(prepopulate: 1)
        for limit in limits {
            let stamp = try #require(f.state?.versionStamp)
            f.state = .init(isFeatureEnabled: true, userLimit: limit, versionStamp: stamp)
            #expect(try f.links.confirm(f.event(0, 0), final: f.result, selection: f.selection(0)))
            #expect(f.links.count == 1)
        }
        try f.nextTurn()
        let ordinary = Links.Purpose.play(.ordinary(kind: .joke, forceFresh: false))
        #expect(try f.links.lookup(summary: f.summary, anchors: [[f.anchors[0]]], purpose: ordinary,
                                   reference: nil, stamp: f.state?.versionStamp, now: .distantFuture) == .none)
        #expect(try f.lookup([0], .play(.named(treasureID: f.keys[0].treasureID))) == .playCandidate(f.keys[0]))
    }

    @Test func confirmationUsesDiscoveryClock() throws {
        @MainActor final class Time { var value = Date(timeIntervalSince1970: 1000) }
        let time = Time()
        let f = try Fixture(prepopulate: 1)
        let valid = try f.selection(0, deadline: time.value.addingTimeInterval(1), clock: { time.value })
        #expect(try f.links.confirm(f.event(0, 0), final: f.result, selection: valid))
        let deadline = Date.distantFuture.addingTimeInterval(-10)
        let late = try f.selection(0, deadline: deadline, clock: { time.value })
        for offset in [0.0, 1.0] {
            time.value = deadline.addingTimeInterval(offset)
            #expect(try !f.links.confirm(f.event(1, 0), final: f.result, selection: late))
            #expect(try f.lookup([1]) == .none)
        }
    }

    @Test func hintMustBeInApprovedExcerpt() throws {
        for hint in ["鸡蛋", "无关提示"] {
            let f = try Fixture(prepopulate: 1, hint: hint)
            let accepted = try f.links.confirm(f.event(0, 0), final: f.result, selection: f.selection(0))
            #expect(accepted == (hint == "鸡蛋"))
        }
    }
}
