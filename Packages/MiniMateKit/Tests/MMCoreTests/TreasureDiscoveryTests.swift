import Foundation
import Testing
import MMCore

@MainActor
struct TreasureDiscoveryTests {
    let session = UUID()
    let stamp = TreasureVersionStamp(sessionOrBatchID: UUID(), operationGeneration: 3,
                                     libraryVersion: 7, strategyVersion: "v")
    let ids = [UUID(), UUID(), UUID()]

    func input(_ words: [String]) -> TreasureCollectionBatch {
        .init(batchID: stamp.sessionOrBatchID, sessionID: session, versionStamp: stamp,
              fragments: words.enumerated().map {
            .init(sessionID: session, turnID: ids[$0.offset], turnNumber: $0.offset + 1,
                  userFinalText: $0.element, recordedAt: .distantPast)
        })
    }

    var scope: TreasureDiscovery.Scope {
        .init(session: session, stamp: stamp, approved: ids)
    }

    var enabled: TreasureCollectionGuardState {
        .init(isFeatureEnabled: true, versionStamp: stamp)
    }

    @Test func replaceTimingAndSignalWithoutInspectingWords() throws {
        var calls = 0
        let selected = [ids[0], ids[2]]
        let discovery = TreasureDiscovery { metadata in
            calls += 1
            #expect(metadata == scope)
            return .complete(metadata, selected)
        }
        let egg = input(["鸡蛋去赶考", "旁白", "考了鸭蛋"])
        for event: TreasureDiscovery.Event in [.turnEnd, .rolling, .recovery, .imported, .failed, .cancelled] {
            #expect(discovery.select(event, scope: scope, finals: egg, deadline: .distantFuture,
                                     current: { enabled }) == nil)
        }
        #expect(calls == 0)
        let a = try #require(discovery.select(.finalCommitted, scope: scope, finals: egg,
                                              deadline: .distantFuture, current: { enabled }))
        #expect(calls == 1)
        let other = TreasureDiscovery(timing: .turnEnd) { .complete($0, selected) }
        let b = try #require(other.select(.turnEnd, scope: scope, finals: input(["甲", "乙", "丙"]),
                                          deadline: .distantFuture, current: { enabled }))
        #expect(a.batch.fragments.map(\.turnID) == selected)
        #expect(b.batch.fragments.map(\.turnID) == selected)
        #expect(b.batch.fragments.map(\.turnNumber) == [1, 2])
        #expect(b.batch.fragments.map(\.userFinalText) == ["甲", "丙"])
    }

    @Test func rejectInvalidEvidenceAndGuardChanges() {
        let wrong = TreasureDiscovery.Scope(session: UUID(), stamp: stamp, approved: ids)
        let batch = input(["甲", "乙", "丙"])
        for signal: TreasureDiscovery.Signal in [
            .negative, .missing, .incomplete, .conflict, .complete(scope, []), .complete(wrong, ids),
            .complete(scope, [ids[0], ids[0]]), .complete(scope, ids.reversed()), .complete(scope, [UUID()])
        ] {
            let discovery = TreasureDiscovery { _ in signal }
            #expect(discovery.select(.finalCommitted, scope: scope, finals: batch,
                                     deadline: .distantFuture, current: { enabled }) == nil)
        }
        var calls = 0
        let discovery = TreasureDiscovery { calls += 1; return .complete($0, ids) }
        for guardState: TreasureCollectionGuardState? in [
            nil, .init(isFeatureEnabled: false, versionStamp: stamp),
            .init(isFeatureEnabled: true, isWithdrawn: true, versionStamp: stamp),
            .init(isFeatureEnabled: true, isRefused: true, versionStamp: stamp),
            .init(isFeatureEnabled: true, userLimit: .disabled, versionStamp: stamp),
            .init(isFeatureEnabled: true, versionStamp: .init(sessionOrBatchID: stamp.sessionOrBatchID,
                  operationGeneration: 4, libraryVersion: 7, strategyVersion: "v"))
        ] {
            #expect(discovery.select(.finalCommitted, scope: scope, finals: batch,
                                     deadline: .distantFuture, current: { guardState }) == nil)
        }
        #expect(discovery.select(.finalCommitted, scope: wrong, finals: batch,
                                 deadline: .distantFuture, current: { enabled }) == nil)
        #expect(discovery.select(.finalCommitted, scope: scope, finals: batch,
                                 deadline: .distantPast, current: { enabled }) == nil)
        #expect(calls == 0)
        #expect(discovery.select(.finalCommitted, scope: scope, finals: batch,
                                 deadline: .distantFuture, current: { calls == 0 ? enabled : nil }) == nil)
        #expect(calls == 1)
    }

    @Test func rejectWrongOriginAndExpiredCallback() {
        let valid = input(["甲", "乙", "丙"])
        var calls = 0
        let discovery = TreasureDiscovery { calls += 1; return .complete($0, ids) }
        let foreign = TreasureTurnFragment(sessionID: UUID(), turnID: ids[1], turnNumber: 2,
                                           userFinalText: "乙", recordedAt: .distantPast)
        for fragments in [[valid.fragments[0], foreign, valid.fragments[2]],
                          Array(valid.fragments.reversed()), [], Array(valid.fragments.prefix(2))] {
            let malformed = TreasureCollectionBatch(batchID: valid.batchID, sessionID: session,
                                                    versionStamp: stamp, fragments: fragments)
            #expect(discovery.select(.finalCommitted, scope: scope, finals: malformed,
                                     deadline: .distantFuture, current: { enabled }) == nil)
        }
        #expect(calls == 0)
        #expect(discovery.select(.finalCommitted, scope: scope, finals: valid, deadline: Date(),
                                 now: { calls == 0 ? .distantPast : .distantFuture }, current: { enabled }) == nil)
        #expect(calls == 1)
    }
}
