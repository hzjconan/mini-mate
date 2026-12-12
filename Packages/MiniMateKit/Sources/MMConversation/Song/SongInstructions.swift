import Foundation
import MMCore

/// 011 唱歌相关文案与模板的单源维护（contracts/song-performance.md）。
public enum SongInstructions {
    /// 能力可用时追加到会话 instructions 的唱歌说明。
    public static let text: String = """
    7. 只有当用户明确要求你“现在”唱歌时（例如“给我唱首歌”“唱个歌哄我睡觉”“能给我唱一首加油的歌吗”），
       先用一句很短的话答应（如“好呀，我给你写一首！”），然后在回答末尾插入 <cmd:sing>。答应唱歌时不要自己把歌词说出来，
       歌由 App 帮你写好再唱（但唱完后若下文【刚刚唱过的歌】中有歌词，用户追问歌名、歌词或创作原因时要直接如实回答）。
       用户只是聊到歌曲或唱歌（例如“我昨天听了首好听的歌”“你喜欢唱歌吗”）时，绝对不要插入。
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
        let lines = lyricsPlainText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let formattedLyrics: String
        if lines.count > 1 {
            formattedLyrics = lines.enumerated()
                .map { "第\($0.offset + 1)句：\($0.element)" }
                .joined(separator: "；")
        } else {
            formattedLyrics = lyricsPlainText
        }
        return """
        【刚刚唱过的歌】
        小瓜刚刚由 App 帮自己唱完了一首原创歌，这首歌不会出现在上面的对话历史里，但小瓜确实刚刚唱完了它。
        - 歌名：《\(title)》
        - 歌词：\(formattedLyrics)
        - 写这首歌的原因：\(reasonLine)
        如果用户夸奖这首歌，或追问歌名、歌词（例如第一句或某一句）、为什么写这首歌、最喜欢哪一句，必须直接依据上面的歌名、歌词和原因自然回答，可以直接念出原歌词（此时不受第 7 条“不要自己把歌词说出来”限制），绝不要说“不知道”“记不清”或“还没唱”；用户要求再唱一遍时输出 <cmd:singAgain>。
        """
    }
}
