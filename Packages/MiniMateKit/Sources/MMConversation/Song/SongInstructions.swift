import Foundation
import MMCore

/// 011 唱歌相关文案与模板的单源维护（contracts/song-performance.md）。
public enum SongInstructions {
    /// 能力可用时追加到会话 instructions 的唱歌说明。
    public static let text: String = """
    7. 只有当用户明确要求你“现在”唱歌时（例如“给我唱首歌”“唱个歌哄我睡觉”“能给我唱一首加油的歌吗”），
       先用一句很短的话答应（如“好呀，我给你写一首！”），然后在回答末尾插入 <cmd:sing>。不要自己把歌词说出来，
       歌由 App 帮你写好再唱。用户只是聊到歌曲或唱歌（例如“我昨天听了首好听的歌”“你喜欢唱歌吗”）时，绝对不要插入。
       用户点名要你唱某首现有的歌时，不要插入 <cmd:sing>；告诉他你只会唱自己写的歌，问他要不要按这个感觉给他写一首新的，
       他同意后再插入 <cmd:sing>。
       用户要你把刚才那首歌再唱一遍时，答应一句后插入 <cmd:singAgain>。
    """
}

public extension SongNotice {
    /// 固定说明脚本的口播文案（SN）。
    var spokenText: String {
        switch self {
        case .compositionFailed:
            return "哎呀，这首歌我还没写好，下次一定唱给你听。"
        case .unavailable:
            return "我现在还唱不了歌呢，我们先聊聊天好不好？"
        case .songBookEmpty:
            return "我还没给你唱过歌呢，要不要我现在写一首？"
        }
    }

    /// 固定说明脚本的默认情绪（SN）。
    var emotion: EmotionTag {
        switch self {
        case .compositionFailed:
            return .playful
        case .unavailable:
            return .gentle
        case .songBookEmpty:
            return .playful
        }
    }
}

public extension SongContextNote {
    /// 唱后上下文同步说明模板（CX-S2）。
    func instructionsSuffix() -> String {
        "【刚刚唱过的歌】小瓜刚刚给用户唱了一首自己写的原创歌《\(title)》，歌词是：“\(lyricsPlainText)”。写这首歌的原因：\(reasonLine)。如果用户接着夸奖、追问歌名、歌词或为什么写这首歌，请结合这首歌自然回应；用户要求再唱一遍时输出 <cmd:singAgain>。"
    }
}
