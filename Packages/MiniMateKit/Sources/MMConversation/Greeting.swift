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

/// 009：问候上下文 note 的生命周期状态（源码兼容包装，内部委托给 `ScriptedContextTracker`）。
public struct GreetingContextTracker: Sendable, Equatable {
    private var storage = ScriptedContextTracker()

    public var activeNote: GreetingContextNote? {
        if case .greeting(let note) = storage.activeNote {
            return note
        }
        return nil
    }

    public init() {
        self.storage = ScriptedContextTracker()
    }

    public mutating func begin(script: GreetingScript) {
        storage.begin(script: script)
    }

    public mutating func discardActiveNote() {
        storage.discardActiveNote()
    }

    public mutating func completeFirstFollowupTurn() {
        storage.completeFirstFollowupTurn()
    }

    public func instructionsSuffix() -> String? {
        storage.instructionsSuffix()
    }
}
