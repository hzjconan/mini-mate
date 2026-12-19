import Foundation

public struct TreasureInvitation: Sendable, Equatable {
    public enum Activity: String, Sendable, CaseIterable {
        case joke = "share_joke", story = "share_story", challenge, listen, beChallenged = "be_challenged"
    }

    public struct Turn: Sendable, Equatable {
        public let user, emotion, assistant: String
        public let tags: [String]

        package init(user: String, emotion: String, assistant: String, tags: [String]) {
            self.user = user
            self.emotion = emotion
            self.assistant = assistant
            self.tags = tags
        }
    }

    public let activity: Activity
    public let message: String

    package static func request(_ turns: [Turn], activities: [Activity], quizKinds: [TreasureKind] = []) -> String {
        let conversation = turns.suffix(3).map {
            "用户（\($0.emotion)）：\($0.user)\n小瓜（\($0.tags.joined(separator: "、"))）：\($0.assistant)"
        }.joined(separator: "\n")
        var choices = activities.map(\.rawValue).joined(separator: "、")
        if activities.contains(.challenge) {
            choices += "\nchallenge 只可邀请这些题种：" + quizKinds.map(\.displayName).joined(separator: "、")
        }
        return "可邀请的活动：" + choices + "\n最近对话：\n" + conversation
    }

    #if DEBUG
    package static func isNone(_ data: Data) -> Bool {
        TreasureLookup.object(data, keys: 2) as? [String: String] == ["type": "none", "message": ""]
    }
    #endif

    package static func parse(_ data: Data, activities: [Activity]) -> Self? {
        guard let fields = TreasureLookup.object(data, keys: 2) as? [String: String],
              fields.count == 2, let type = fields["type"], let activity = Activity(rawValue: type),
              activities.contains(activity), let message = fields["message"], (1...32).contains(message.count),
              !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              message.rangeOfCharacter(from: CharacterSet(charactersIn: "<>＜＞").union(.controlCharacters).union(.newlines)) == nil
        else { return nil }
        return Self(activity: activity, message: message)
    }
}

public struct TreasureInvitationFrequency: Sendable {
    public let last: Date?
    public let day: String?
    public let count: Int

    package init(last: Date?, day: String?, count: Int) {
        self.last = last
        self.day = day
        self.count = count
    }

    package static func localDay(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    public func allows(_ date: Date, draw: Int) -> Bool {
        guard (0..<24).contains(draw), day != Self.localDay(date) || count < 4 else { return false }
        guard let last else { return true }
        return date.timeIntervalSince(last) >= Double(draw + 1) * 600
    }
}
