import Foundation

/// 009 / 011：写入实时会话 instructions 的固定脚本上下文说明；同时只保留最新一条。
public enum ScriptedContextNote: Sendable, Equatable {
    case greeting(GreetingContextNote)
    case song(SongContextNote)

    public func instructionsSuffix() -> String {
        switch self {
        case .greeting(let note):
            return """
            【固定问候上下文】
            小瓜刚刚由 App 的固定自我介绍功能对用户说过：“\(note.scriptPlainText)”。这不是模型生成的上一轮回答，也不改变小瓜通常不主动开口的规则；用户还没有回答这段口播末尾的问题。如果用户紧接着用“好呀”“好的”“嗯”“可以”“要”等短句表示肯定，必须把它理解为接受末尾的问题或提议，并直接顺着该问题继续互动，不要只泛泛确认（例如只说“知道啦”），也不要反问“什么”；如果末尾问题是在提议讲笑话、讲故事或编内容，用户肯定接受就视同用户明确要求该内容，必须一次性完整讲完，不受日常闲聊 1–3 句限制；如果用户用“不要”“不想”“算了”等短句表示否定，应理解为拒绝并自然转换话题；如果用户问“为什么”，应结合刚才的口播回答。（问题 ID：\(note.questionID)）
            """
        case .song(let note):
            return note.instructionsSuffix()
        }
    }
}

/// 009 / 011：固定脚本上下文 note 的统一生命周期追踪器。
/// 任意时刻最多存在一条有效 note（新问候或新歌曲都会覆盖旧 note）；
/// 问候 note 在首次后续真实用户轮次结束后自动清空，唱歌 note 保留多轮（默认 6 轮）以覆盖唱后连续追问。
public struct ScriptedContextTracker: Sendable, Equatable {
    public static let defaultGreetingFollowupTurnLimit = 1
    public static let defaultSongFollowupTurnLimit = 6

    public private(set) var activeNote: ScriptedContextNote?
    public private(set) var remainingFollowupTurns: Int = 0

    public init() {
        self.activeNote = nil
        self.remainingFollowupTurns = 0
    }

    public var isGreetingActive: Bool {
        if case .greeting = activeNote { return true }
        return false
    }

    public var isSongActive: Bool {
        if case .song = activeNote { return true }
        return false
    }

    public mutating func begin(_ note: ScriptedContextNote) {
        activeNote = note
        switch note {
        case .greeting:
            remainingFollowupTurns = Self.defaultGreetingFollowupTurnLimit
        case .song:
            remainingFollowupTurns = Self.defaultSongFollowupTurnLimit
        }
    }

    public mutating func begin(script: GreetingScript) {
        begin(.greeting(GreetingContextNote(questionID: script.questionID, scriptPlainText: script.plainText)))
    }

    public mutating func begin(songNote: SongContextNote) {
        begin(.song(songNote))
    }

    public mutating func discardActiveNote() {
        activeNote = nil
        remainingFollowupTurns = 0
    }

    public mutating func completeFirstFollowupTurn() {
        guard activeNote != nil else { return }
        remainingFollowupTurns -= 1
        if remainingFollowupTurns <= 0 {
            activeNote = nil
            remainingFollowupTurns = 0
        }
    }

    public func instructionsSuffix() -> String? {
        activeNote?.instructionsSuffix()
    }
}
