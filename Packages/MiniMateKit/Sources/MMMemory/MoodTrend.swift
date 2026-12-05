import Foundation
import MMCore

public struct MoodTrend: Sendable, Equatable {
    public let sessions: Int
    public let distribution: [UserEmotion: Int]
    public let dominant: UserEmotion?
    public init(sessions: Int, distribution: [UserEmotion: Int], dominant: UserEmotion?) {
        self.sessions = sessions
        self.distribution = distribution
        self.dominant = dominant
    }
    public static func calculate(sessions: [MoodSessionSnapshot]) -> MoodTrend {
        let recent = sessions.filter { $0.endedAt != nil }.sorted {
            if $0.endedAt != $1.endedAt { return $0.endedAt! > $1.endedAt! }
            if $0.startedAt != $1.startedAt { return $0.startedAt > $1.startedAt }
            return $0.id.uuidString < $1.id.uuidString
        }.prefix(3)
        var counts: [UserEmotion: Int] = [:]
        for session in recent {
            for label in session.userEmotions {
                if let label, let emotion = UserEmotion(rawValue: label) { counts[emotion, default: 0] += 1 }
            }
        }
        let total = counts.values.reduce(0, +), maximum = counts.values.max() ?? 0
        let leaders = counts.filter { $0.value == maximum }
        return MoodTrend(sessions: recent.count, distribution: counts,
                         dominant: leaders.count == 1 && maximum * 2 >= total ? leaders.first?.key : nil)
    }
}
