# Data Model: 小瓜自我介绍问候

**Feature**: `009-greeting`

除特别标注 App 的类型外，均为 `Sendable` 值类型或纯逻辑组件，可在 macOS 上用 Swift Testing 测试（宪章 V）。

## 固定脚本与问题（MMConversation）

### GreetingQuestion

```swift
public struct GreetingQuestion: Sendable, Equatable, Identifiable {
    public let id: String
    public let text: String
}
```

`GreetingQuestion.defaultBank` 初版固定为：

| id | text |
|---|---|
| `question.joke` | 我讲个笑话给你听，好不好呀？ |
| `question.chat` | 我们要不要先随便聊一会儿呀？ |
| `question.today` | 你愿意跟我说说，今天过得怎么样吗？ |
| `question.riddle` | 我出个脑筋急转弯给你猜，要不要呀？ |
| `question.mood` | 要不要猜猜，我现在是什么心情呀？ |

### GreetingLine / GreetingScript

```swift
public struct GreetingLine: Sendable, Equatable {
    public var text: String
    public var emotion: EmotionTag
    public var actions: [SentenceAction]
}

public struct GreetingScript: Sendable, Equatable {
    public var catalogVersion: Int
    public var lines: [GreetingLine]        // 固定 3 行：开头、陪伴说明、问题
    public var questionID: String
    public var plainText: String            // 三句按空格连接，供上下文同步与诊断
}
```

固定前两句：

1. `你好呀，我是小瓜。` —— `happy`，`actions = [SentenceAction(action: .wave, charOffset: 0)]`
2. `我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。` —— `gentle`，无动作
3. 选中的 `GreetingQuestion.text` —— `playful`，无动作

### GreetingPlanner

```swift
public struct GreetingPlanner: Sendable, Equatable {
    public var questionBank: [GreetingQuestion]

    public init(questionBank: [GreetingQuestion] = GreetingQuestion.defaultBank)
    /// 生产实现使用系统随机源；测试通过注入 selectionIndex 得到确定性结果。
    /// `lastQuestionID` 是“上一次实际播放”的问题；选择本身不修改持久化状态。
    public func makeScript(lastQuestionID: String? = nil,
                           selectionIndex: Int? = nil) -> GreetingScript

    /// internal，仅诊断定向验收复用；精确命中问题池时返回同一固定脚本，非法 ID 返回 nil。
    /// 定向构造显式允许与 lastQuestionID 重复，不改变普通随机排除语义。
    func makeScript(forcingQuestionID questionID: String) -> GreetingScript?
}
```

初版 `catalogVersion = 1`。行为契约见 contracts/greeting-script.md GP-1–GP-7。

## 主动触发匹配（MMAudio）

### SelfIntroCommandMatcher

```swift
public struct SelfIntroCommandMatcher: Sendable, Equatable {
    public init()
    /// 输入端侧识别在 gate close 时的最新可用转写；返回是否为“让小瓜介绍自己”的独立请求。
    public func matches(_ transcript: String) -> Bool
    /// 去空白、中文/英文标点、常见句末语气词，并剥离开头“小瓜”称呼。
    public static func normalize(_ transcript: String) -> String
}
```

- 纯关键词 / 规则匹配，不引入 ML 模型；不确定时返回 false。
- 只用于在线 cloud commit 前的本地拦截；不改变离线意图体系。
- 正 / 负例集合是契约的一部分，见 contracts/greeting-script.md SI-2 / SI-3。

## 首次自动触发（MMConversation）

### GreetingAutoTriggerInput / Evaluation

```swift
public struct GreetingAutoTriggerInput: Sendable, Equatable {
    public var hasConsumedFirstGreeting: Bool
    public var connectionState: ConnectionState
    public var isEngineIdle: Bool
    public var isAvatarScreenVisible: Bool
    public var isAppActive: Bool
    public var isMuted: Bool
    public var isCapturePaused: Bool
    public var isOfflineTransport: Bool
}

public enum GreetingAutoTriggerReason: String, Sendable, Equatable {
    case ready
    case alreadyConsumed
    case notConnected
    case engineBusy
    case notForeground
    case mutedOrPaused
    case offline
}

public struct GreetingAutoTriggerEvaluation: Sendable, Equatable {
    public var shouldFire: Bool
    public var shouldRemainPending: Bool
    public var reason: GreetingAutoTriggerReason
}

public enum GreetingAutoTriggerPolicy {
    public static func evaluate(_ input: GreetingAutoTriggerInput) -> GreetingAutoTriggerEvaluation
}
```

行为契约见 contracts/greeting-script.md AT-1–AT-7。

### GreetingStateSnapshot / GreetingStateStore

```swift
public struct GreetingStateSnapshot: Sendable, Equatable {
    public var hasConsumedFirstGreeting: Bool
    public var lastQuestionID: String?
}

public protocol GreetingStateStore: Sendable {
    func load() -> GreetingStateSnapshot
    func saveFirstGreetingConsumed()
    func saveLastQuestionID(_ id: String)
    func reset()   // DEBUG 验收用；Release 不暴露 UI
}
```

实现：`UserDefaultsGreetingStateStore`（`Foundation.UserDefaults`，suite 可注入）与测试用 `InMemoryGreetingStateStore` 均放 `MMConversation`，保证跨启动行为可测；只保存布尔与问题 ID，不含密钥、语音、厂商信息。组合根把同一个 store 注入对话引擎与 `AvatarScene`：引擎维护 `lastQuestionID`，并在 `.firstSetup` 或 `.userRequest` 第一行真正出声后、返回 `.started` 前写入首次消费，尽量缩小崩溃导致的重复窗口；`.userRequest` 抢先成功同样消费以防紧接重复。App 协调层只读取首次状态并控制触发 / 重试；DEBUG 预览不消费首次状态。

## 播放与上下文（MMConversation）

### GreetingTrigger / Result

```swift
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

/// 首次自动问候的用户拍板例外：所有语音类打断 / 语音指令都忽略；
/// 用户主动要求与 DEBUG 预览仍使用 003 普通打断规则。
public enum GreetingInterruptionPolicy: String, Sendable, Equatable {
    case protectedFirstSetup
    case standard
}
```

### ConversationEngine 增补

```swift
public protocol ConversationEngine: Sendable {
    // 既有成员不变 …

    /// 009：播放固定自我介绍。`.started` 只在第一行脚本的首个非空音频块成功入队后返回。
    func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult
}

public extension ConversationEngine {
    func performGreeting(trigger: GreetingTrigger) async -> GreetingPlaybackResult {
        .rejected(.unsupported)
    }
}
```

`OfflineConversationEngine` 转发底层引擎能力；离线 transport 时按契约返回 `.rejected(.offlineTransport)`。

US3 additive 诊断入口：

```swift
public protocol ConversationEngineDiagnostics: Sendable {
    // 既有成员不变 …
    /// 仅 DEBUG 验收；永远按 `.debugPreview` 语义播放，不消费首次状态。
    /// nil 等价于普通随机 preview；非 nil 只接受默认问题池精确 ID，非法 ID 在任何副作用前返回 `.rejected(.unsupported)`。
    func performGreetingDebugPreview(questionID: String?) async -> GreetingPlaybackResult
}
```

`.firstSetup` 映射到 `.protectedFirstSetup`，`.userRequest` / `.debugPreview` 映射到 `.standard`。保护播放期间不启动语音命令识别窗口：普通语音、普通停口令与语音静音指令都不创建云端轮次、不上传音频、不打断播放；非语音 `setMuted`、后台、系统音频中断与收音暂停仍按既有全局路径处理。

### RealtimeTextSession 增补

```swift
public protocol RealtimeTextSession: Sendable {
    // 既有成员不变 …

    /// 009：在不重建连接的前提下完整替换会话 instructions。
    func updateInstructions(_ instructions: String) async throws
}

// 实现可提供 protocol extension 默认抛 `.unsupportedConfiguration`，避免所有测试 fake 被迫立即支持。
```

阿里百炼适配器使用 `session.update`；Fake/Mock 记录帧用于测试。未来驱动不支持时可抛 `RealtimeError.unsupportedConfiguration`，由引擎降级标记。

### GreetingContextNote / Tracker

```swift
public struct GreetingContextNote: Sendable, Equatable {
    public var questionID: String
    public var scriptPlainText: String
}

public struct GreetingContextTracker: Sendable, Equatable {
    public private(set) var activeNote: GreetingContextNote?

    public mutating func begin(script: GreetingScript)
    /// 本次脚本未能播到第三句问题出声时撤销 note，避免污染后续普通对话。
    public mutating func discardActiveNote()
    public mutating func completeFirstFollowupTurn()
    public func instructionsSuffix() -> String?
}
```

`instructionsSuffix()` 生成固定中文说明，模板语义为：

```text
【固定问候上下文】
小瓜刚刚由 App 的固定自我介绍功能对用户说过：“{scriptPlainText}”。这不是模型生成的上一轮回答，也不改变小瓜通常不主动开口的规则；用户还没有回答这段口播末尾的问题。如果用户紧接着用“好呀”“好的”“嗯”“可以”“要”等短句表示肯定，必须把它理解为接受末尾的问题或提议，并直接顺着该问题继续互动，不要只泛泛确认（例如只说“知道啦”），也不要反问“什么”；如果末尾问题是在提议讲笑话、讲故事或编内容，用户肯定接受就视同用户明确要求该内容，必须一次性完整讲完，不受日常闲聊 1–3 句限制；如果用户用“不要”“不想”“算了”等短句表示否定，应理解为拒绝并自然转换话题；如果用户问“为什么”，应结合刚才的口播回答。（问题 ID：{questionID}）
```

该说明在 greeting 后第一轮用户回应完成后不再用于后续重连。

## DEBUG 诊断字段

`ConversationDiagnosticsSnapshot` 可新增（或等价 DEBUG 展示）：

| 字段 | 说明 |
|---|---|
| `lastGreetingTrigger` | 最近一次 `.firstSetup` / `.userRequest` / `.debugPreview` |
| `lastGreetingQuestionID` | 最近一次实际问题 ID |
| `greetingContextSyncStatus` | `notNeeded / pending / synced / failed(脱敏原因)` |
| `isGreetingContextNoteActive` | `GreetingContextTracker.activeNote != nil` 的事实口径：若现在重建会话，initial instructions 会携带 greeting note；不代表 sync ack 或 last question 展示状态 |
| `greetingInterceptionStatus` | 主动触发端侧拦截是否可用及最近命中情况 |
| `turnPhase` | 复用 `TurnPhase` 暴露 idle / listening / thinking / speaking，供首次触发协调层判断引擎空闲 |

这些字段只用于调试，不作为长期记忆或云端延迟指标输入；定向 preview 只传固定 questionID，不采集或展示新增用户语音转写。
