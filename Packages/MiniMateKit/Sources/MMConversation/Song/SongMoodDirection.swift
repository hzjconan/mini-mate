import Foundation
import MMCore

/// SC-M：情绪到歌曲方向的单源“对症”映射表（不镜像负面情绪，遵循宪章 I）。
public struct SongMoodDirection: Sendable, Equatable {
    public var userEmotion: UserEmotion
    public var direction: String
    public var tempoHint: SongTempo
    public var songEmotion: EmotionTag

    public init(
        userEmotion: UserEmotion,
        direction: String,
        tempoHint: SongTempo,
        songEmotion: EmotionTag
    ) {
        self.userEmotion = userEmotion
        self.direction = direction
        self.tempoHint = tempoHint
        self.songEmotion = songEmotion
    }

    public static let table: [UserEmotion: SongMoodDirection] = [
        .happy: SongMoodDirection(
            userEmotion: .happy,
            direction: "和用户一起开心，轻快俏皮，可以有点闹",
            tempoHint: .lively,
            songEmotion: .happy
        ),
        .calm: SongMoodDirection(
            userEmotion: .calm,
            direction: "轻松温暖，像午后聊天",
            tempoHint: .medium,
            songEmotion: .gentle
        ),
        .sad: SongMoodDirection(
            userEmotion: .sad,
            direction: "温柔陪伴，先接住情绪，不强行变快乐，不讲道理",
            tempoHint: .slow,
            songEmotion: .gentle
        ),
        .tired: SongMoodDirection(
            userEmotion: .tired,
            direction: "慢慢的、放松的，像哄人休息，句子短",
            tempoHint: .slow,
            songEmotion: .gentle
        ),
        .angry: SongMoodDirection(
            userEmotion: .angry,
            direction: "先站在用户这边共情，再慢慢舒缓，不说教不评判",
            tempoHint: .medium,
            songEmotion: .concerned
        ),
        .anxious: SongMoodDirection(
            userEmotion: .anxious,
            direction: "平稳安定、有力量感，给人“没事的，我在”的感觉",
            tempoHint: .medium,
            songEmotion: .gentle
        ),
    ]

    /// 无情绪时按节奏给默认歌曲表情（SC-M）。
    public static func defaultSongEmotion(for tempo: SongTempo) -> EmotionTag {
        switch tempo {
        case .lively, .medium:
            return .happy
        case .slow:
            return .gentle
        }
    }
}
