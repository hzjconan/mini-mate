import Foundation
import MMCore
import Testing
@testable import MMMemory

struct MoodTrendTests {
    @Test func recentEndedSessionsAndTies() {
        func s(_ t: Double, _ emotions: [String?], ended: Bool = true) -> MoodSessionSnapshot {
            MoodSessionSnapshot(id: UUID(), startedAt: Date(timeIntervalSince1970: t), endedAt: ended ? Date(timeIntervalSince1970:t) : nil, userEmotions: emotions)
        }
        let sessions = [s(5,[],ended:false),s(4,[]),s(3,["happy",nil,"bad"]),s(2,["sad"]),s(1,["angry","angry"])]
        let result = MoodTrend.calculate(sessions:sessions)
        #expect(result.sessions == 3)
        #expect(result.distribution == [.happy:1,.sad:1])
        #expect(result.dominant == nil)
        let majority = MoodTrend.calculate(sessions: [s(1,["calm","calm","sad","tired"])])
        #expect(majority.dominant == .calm)
        #expect(MoodTrend.calculate(sessions: []).distribution.isEmpty)
    }
}
