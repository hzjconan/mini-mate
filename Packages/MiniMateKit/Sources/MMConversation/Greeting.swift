import Foundation
import MMCore

/// 009：固定自我介绍中的一个候选互动问题。
public struct GreetingQuestion: Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }

    public static let defaultBank: [GreetingQuestion] = [
        GreetingQuestion(id: "question.joke", text: "我讲个笑话给你听，好不好呀？"),
        GreetingQuestion(id: "question.chat", text: "我们要不要先随便聊一会儿呀？"),
        GreetingQuestion(id: "question.today", text: "你愿意跟我说说，今天过得怎么样吗？"),
        GreetingQuestion(id: "question.riddle", text: "我出个脑筋急转弯给你猜，要不要呀？"),
        GreetingQuestion(id: "question.mood", text: "要不要猜猜，我现在是什么心情呀？")
    ]
}

/// 009：固定自我介绍中的一句台词。
public struct GreetingLine: Sendable, Equatable {
    public var text: String
    public var emotion: EmotionTag
    public var actions: [SentenceAction]

    public init(text: String, emotion: EmotionTag, actions: [SentenceAction] = []) {
        self.text = text
        self.emotion = emotion
        self.actions = actions
    }
}

/// 009：一次固定自我介绍的完整可播脚本。
public struct GreetingScript: Sendable, Equatable {
    public var catalogVersion: Int
    public var lines: [GreetingLine]
    public var questionID: String
    public var plainText: String

    public init(catalogVersion: Int, lines: [GreetingLine], questionID: String, plainText: String) {
        self.catalogVersion = catalogVersion
        self.lines = lines
        self.questionID = questionID
        self.plainText = plainText
    }
}

/// 009：固定脚本规划器。选择本身不修改持久化状态。
public struct GreetingPlanner: Sendable, Equatable {
    public var questionBank: [GreetingQuestion]

    public init(questionBank: [GreetingQuestion] = GreetingQuestion.defaultBank) {
        precondition(!questionBank.isEmpty, "GreetingPlanner question bank must not be empty")
        precondition(questionBank.allSatisfy { !$0.id.isEmpty && !$0.text.isEmpty }, "GreetingPlanner questions must have non-empty id and text")
        precondition(Set(questionBank.map(\.id)).count == questionBank.count, "GreetingPlanner question ids must be unique")
        self.questionBank = questionBank
    }

    public func makeScript(lastQuestionID: String? = nil, selectionIndex: Int? = nil) -> GreetingScript {
        var candidates = questionBank
        if questionBank.count >= 2, let lastQuestionID, candidates.contains(where: { $0.id == lastQuestionID }) {
            candidates.removeAll { $0.id == lastQuestionID }
        }
        precondition(!candidates.isEmpty, "GreetingPlanner candidates must not be empty")

        let selected: GreetingQuestion
        if let selectionIndex {
            let index = ((selectionIndex % candidates.count) + candidates.count) % candidates.count
            selected = candidates[index]
        } else {
            selected = candidates[Int.random(in: 0..<candidates.count)]
        }
        return makeScript(selected: selected)
    }

    /// US3 诊断定向采样：精确命中问题池时构造同一固定脚本；显式允许与上次问题重复。
    func makeScript(forcingQuestionID questionID: String) -> GreetingScript? {
        guard let selected = questionBank.first(where: { $0.id == questionID }) else { return nil }
        return makeScript(selected: selected)
    }

    private func makeScript(selected: GreetingQuestion) -> GreetingScript {
        let first = GreetingLine(
            text: "你好呀，我是小瓜。",
            emotion: .happy,
            actions: [SentenceAction(action: .wave, charOffset: 0)]
        )
        let second = GreetingLine(
            text: "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。",
            emotion: .gentle
        )
        let third = GreetingLine(text: selected.text, emotion: .playful)
        let lines = [first, second, third]
        return GreetingScript(
            catalogVersion: 1,
            lines: lines,
            questionID: selected.id,
            plainText: lines.map(\.text).joined(separator: " ")
        )
    }
}

public enum GreetingTrigger: String, Sendable, Equatable {
    case firstSetup
    case userRequest
    case debugPreview
}

public enum GreetingRejectionReason: Sendable, Equatable {
    case notConnected
    case engineBusy
    case mutedOrPaused
    case offlineTransport
    case unsupported
    case synthesisUnavailable
}

public enum GreetingPlaybackResult: Sendable, Equatable {
    case started(questionID: String)
    case rejected(GreetingRejectionReason)
}

public enum GreetingInterruptionPolicy: String, Sendable, Equatable {
    case protectedFirstSetup
    case standard
}

/// 009：写入实时会话 instructions 的固定脚本上下文说明；不得包含用户语音或隐私推断。
public struct GreetingContextNote: Sendable, Equatable {
    public var questionID: String
    public var scriptPlainText: String

    public init(questionID: String, scriptPlainText: String) {
        self.questionID = questionID
        self.scriptPlainText = scriptPlainText
    }
}

/// 009：问候上下文 note 的生命周期状态。
public struct GreetingContextTracker: Sendable, Equatable {
    public private(set) var activeNote: GreetingContextNote?

    public init() {
        self.activeNote = nil
    }

    public mutating func begin(script: GreetingScript) {
        activeNote = GreetingContextNote(questionID: script.questionID, scriptPlainText: script.plainText)
    }

    public mutating func discardActiveNote() {
        activeNote = nil
    }

    public mutating func completeFirstFollowupTurn() {
        activeNote = nil
    }

    public func instructionsSuffix() -> String? {
        guard let activeNote else { return nil }
        return """
        【固定问候上下文】
        小瓜刚刚由 App 的固定自我介绍功能对用户说过：“\(activeNote.scriptPlainText)”。这不是模型生成的上一轮回答，也不改变小瓜通常不主动开口的规则；用户还没有回答这段口播末尾的问题。如果用户紧接着用“好呀”“好的”“嗯”“可以”“要”等短句表示肯定，必须把它理解为接受末尾的问题或提议，并直接顺着该问题继续互动，不要只泛泛确认（例如只说“知道啦”），也不要反问“什么”；如果末尾问题是在提议讲笑话、讲故事或编内容，用户肯定接受就视同用户明确要求该内容，必须一次性完整讲完，不受日常闲聊 1–3 句限制；如果用户用“不要”“不想”“算了”等短句表示否定，应理解为拒绝并自然转换话题；如果用户问“为什么”，应结合刚才的口播回答。（问题 ID：\(activeNote.questionID)）
        """
    }
}
