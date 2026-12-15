import Foundation
import MMCore

public typealias TreasureIntentRecognizer = @Sendable (TreasureIntentSignalInput) -> TreasureTurnIntent

public struct TreasureRouteContext: Sendable, Equatable {
    public let lastDeliveredKind: TreasureKind?
    public let lastDeliveryUsedStoredSource: Bool
    public let hasRepeatableTreasure: Bool
    public let hasPlayedAudio: Bool

    public init(
        lastDeliveredKind: TreasureKind? = nil,
        lastDeliveryUsedStoredSource: Bool = false,
        hasRepeatableTreasure: Bool = false,
        hasPlayedAudio: Bool = false
    ) {
        self.lastDeliveredKind = lastDeliveredKind
        self.lastDeliveryUsedStoredSource = lastDeliveryUsedStoredSource
        self.hasRepeatableTreasure = hasRepeatableTreasure
        self.hasPlayedAudio = hasPlayedAudio
    }
}

public enum TreasureRouteAction: Sendable, Equatable {
    case ignore
    case releaseProvisionalRecall
    case executeControl(TreasureControlIntent, source: TreasureIntentEvidenceSource)
    case executeLateControl(TreasureControlIntent, source: TreasureIntentEvidenceSource)
    case executeRepeatLast(source: TreasureIntentEvidenceSource)
    case evaluateRecall(TreasureRecallRequest, source: TreasureIntentEvidenceSource)
    case discardLateEntertainment(source: TreasureIntentEvidenceSource)
}

/// 纯本地同步意图信号分类器（C1/K2）：零网络、零额外 LLM、零存储或 UI 引用。
public enum DefaultTreasureIntentRecognizer {
    private static let doNotRememberTriggers = [
        "别记这个", "不要记这个", "别记刚才", "不要记刚才",
        "别记下来", "不要记下来", "别记住", "不要记住",
        "别收藏", "不要收藏",
    ]
    private static let exactDoNotRememberUtterances: Set<String> = [
        "别记", "不要记", "别记了", "不要记了",
    ]
    private static let explicitOnlyTriggers = [
        "只在我点名时", "只有我点名时", "点名时再讲", "我点名再讲", "点名的时候再讲",
    ]
    private static let stopTellingTriggers = [
        "以后别讲", "以后不要讲", "别再讲", "不要再讲", "别讲这个", "不要讲这个",
    ]
    private static let forgetTriggers = [
        "忘掉", "忘记",
    ]
    private static let forgetDirectedPhrases = [
        "忘掉这个", "忘掉那个", "忘掉这条", "忘掉那条", "忘掉刚才", "忘掉刚刚", "忘掉它",
        "忘记这个", "忘记那个", "忘记这条", "忘记那条", "忘记刚才", "忘记刚刚", "忘记它",
        "帮我忘", "请你忘", "请忘", "给我忘", "把刚才", "把这个", "把那个", "把这条", "把那条", "把它",
    ]
    private static let explicitRepeatLastTriggers = [
        "再讲一遍", "重讲一遍", "再讲一次", "重讲一次",
    ]
    private static let genericRepeatTriggers = [
        "再说一遍", "再说一次",
    ]
    private static let ordinaryRepeatExclusions = [
        "那句话", "这句话", "刚才那句", "刚刚那句", "没听清", "听不清", "没听见", "听不见",
    ]
    private static let userSharingPrefixes = [
        "我给你讲", "换我给你讲", "我来给你讲", "我教你",
        "我给你说个", "我给你出个", "给你讲个", "听我讲", "我讲给你听",
    ]
    private static let refusalTriggers = [
        "别讲笑话", "不要讲笑话", "别讲故事", "不要讲故事",
        "不想听", "不要听", "别讲了",
    ]
    private static let explicitForceFreshTriggers = [
        "今天讲点新的", "讲点新的", "讲个新的", "来个新的",
        "讲个没听过的", "来个没听过的", "换个新的",
    ]
    private static let contextualForceFreshTriggers = [
        "再来一个", "再来个", "换一个", "换个",
        "这个讲过了", "讲过了", "听过了", "没听过的",
    ]
    private static let nonEntertainmentSwitchObjects = [
        "话题", "地方", "方式", "办法", "时间", "衣服", "位置", "频道",
        "姿势", "口味", "颜色", "方向", "饭馆", "餐厅", "路线", "座位",
        "工作", "手机", "电脑",
    ]

    public static func recognize(_ input: TreasureIntentSignalInput) -> TreasureTurnIntent {
        let raw = input.finalTranscript?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let normalized = normalize(raw)
        let hasEntertainmentContext = input.lastDeliveredKind != nil
            || input.hasRepeatableTreasure
            || input.hasCommandTag

        if !normalized.isEmpty {
            // 1. FR-10 控制语优先级最高
            if let control = matchControlIntent(raw: raw, normalized: normalized) {
                return .control(control)
            }

            // 2. FR-03 重听上一条（区分明确重讲与泛指重说，排除复述普通话语）
            if explicitRepeatLastTriggers.contains(where: { normalized.contains($0) }) {
                return .repeatLast
            }
            if genericRepeatTriggers.contains(where: { normalized.contains($0) }) {
                if ordinaryRepeatExclusions.contains(where: { normalized.contains($0) }) {
                    return .none
                }
                if detectExplicitKind(in: normalized) != nil
                    || normalized.contains("段子")
                    || input.hasRepeatableTreasure
                    || input.lastDeliveredKind != nil
                {
                    return .repeatLast
                }
                return .none
            }

            // 3. 显式排除用户分享起手与拒绝点播
            if userSharingPrefixes.contains(where: { normalized.contains($0) }) {
                return .none
            }
            if refusalTriggers.contains(where: { normalized.contains($0) }) {
                return .none
            }

            // 4. FR-02 明确换新 / "再来一个" / "讲过了"
            if explicitForceFreshTriggers.contains(where: { normalized.contains($0) }) {
                let kind = detectExplicitKind(in: normalized) ?? input.lastDeliveredKind ?? .joke
                return .recall(.ordinary(kind: kind, forceFresh: true))
            }
            if contextualForceFreshTriggers.contains(where: { normalized.contains($0) }) {
                if nonEntertainmentSwitchObjects.contains(where: { normalized.contains($0) }) {
                    return .none
                }
                if let explicitKind = detectExplicitKind(in: normalized) {
                    return .recall(.ordinary(kind: explicitKind, forceFresh: true))
                }
                if normalized.contains("段子") {
                    return .recall(.ordinary(kind: .joke, forceFresh: true))
                }
                if hasEntertainmentContext {
                    let kind = input.lastDeliveredKind ?? .joke
                    return .recall(.ordinary(kind: kind, forceFresh: true))
                }
                return .none
            }

            // 5. FR-01 普通点播
            if let kind = matchOrdinaryRecallKind(in: normalized) {
                return .recall(.ordinary(kind: kind, forceFresh: input.lastDeliveryUsedStoredSource))
            }
        }

        // 6. 仅有 <cmd:treasure> 标签时的兜底（未命中用户分享/拒绝/非娱乐排除）
        if input.hasCommandTag {
            let kind = detectExplicitKind(in: normalized) ?? input.lastDeliveredKind ?? .joke
            return .recall(.ordinary(kind: kind, forceFresh: input.lastDeliveryUsedStoredSource))
        }

        return .none
    }

    private static func matchControlIntent(raw: String, normalized: String) -> TreasureControlIntent? {
        if exactDoNotRememberUtterances.contains(normalized)
            || doNotRememberTriggers.contains(where: { normalized.contains($0) })
        {
            return .doNotRemember
        }
        if let trigger = explicitOnlyTriggers.first(where: { normalized.contains($0) }) {
            return .explicitOnly(cue: extractCue(from: raw, removing: trigger))
        }
        if let trigger = stopTellingTriggers.first(where: { normalized.contains($0) }) {
            return .stopTelling(cue: extractCue(from: raw, removing: trigger))
        }
        if let trigger = forgetTriggers.first(where: { normalized.contains($0) }) {
            guard isDirectedForgetCommand(normalized: normalized) else {
                return nil
            }
            return .forget(cue: extractCue(from: raw, removing: trigger))
        }
        return nil
    }

    private static func isDirectedForgetCommand(normalized: String) -> Bool {
        if normalized.hasPrefix("忘掉") {
            return true
        }
        if forgetDirectedPhrases.contains(where: { normalized.contains($0) }) {
            return true
        }
        if detectExplicitKind(in: normalized) != nil || normalized.contains("段子") {
            return true
        }
        return false
    }

    private static func matchOrdinaryRecallKind(in normalized: String) -> TreasureKind? {
        if normalized.contains("脑筋急转弯") {
            return .brainTeaser
        }
        if normalized.contains("猜谜") || normalized.contains("猜个谜") || normalized.contains("谜语") {
            return .riddle
        }
        let jokePhrases = ["讲个笑话", "来个笑话", "说个笑话", "逗我笑", "讲笑话", "听笑话"]
        if jokePhrases.contains(where: { normalized.contains($0) }) {
            return .joke
        }
        let storyPhrases = ["讲个故事", "来个故事", "说个故事", "编个故事", "讲故事", "听故事"]
        if storyPhrases.contains(where: { normalized.contains($0) }) {
            return .story
        }
        return nil
    }

    private static func detectExplicitKind(in normalized: String) -> TreasureKind? {
        if normalized.contains("脑筋急转弯") { return .brainTeaser }
        if normalized.contains("谜语") || normalized.contains("猜谜") { return .riddle }
        if normalized.contains("故事") { return .story }
        if normalized.contains("笑话") { return .joke }
        return nil
    }

    private static func extractCue(from raw: String, removing trigger: String) -> String? {
        let stripped = normalize(raw)
            .replacingOccurrences(of: trigger, with: "")
            .replacingOccurrences(of: "帮我", with: "")
            .replacingOccurrences(of: "请你", with: "")
            .replacingOccurrences(of: "给我", with: "")
            .replacingOccurrences(of: "把", with: "")
            .replacingOccurrences(of: "吧", with: "")
            .replacingOccurrences(of: "了", with: "")
            .replacingOccurrences(of: "哦", with: "")
            .replacingOccurrences(of: "呀", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let demonstratives: Set<String> = [
            "", "这个", "那个", "这条", "那条", "刚才那个", "刚刚那个", "刚刚这个", "刚才这个", "它", "这一个", "那一个",
        ]
        if demonstratives.contains(stripped) {
            return nil
        }
        return stripped
    }

    private static func normalize(_ text: String) -> String {
        let punctuation = CharacterSet.punctuationCharacters
            .union(.symbols)
            .union(.whitespacesAndNewlines)
        let scalars = text.unicodeScalars.filter { !punctuation.contains($0) }
        return String(String.UnicodeScalarView(scalars)).lowercased()
    }
}

/// C1 轮次意图路由与原子播出权状态机。
public struct TreasureTurnSignalRouter: Sendable {
    public let toolTranscriptTimeout: TimeInterval
    private let recognizer: TreasureIntentRecognizer

    private var activeTurnID: UUID?
    private var activeGeneration: UInt64 = 0
    private var ownership: TreasurePlaybackOwnership = .unclaimed
    private var finalTranscript: String?
    private var finalTranscriptAt: Date?
    private var hasCommandTag: Bool = false
    private var pendingToolSignal: TreasureToolSignal?
    private var dispatchedEntertainment: Bool = false
    private var dispatchedByCommandTagOnly: Bool = false
    private var dispatchedControl: TreasureControlIntent?

    public init(
        toolTranscriptTimeout: TimeInterval = 1.0,
        recognizer: @escaping TreasureIntentRecognizer = DefaultTreasureIntentRecognizer.recognize
    ) {
        self.toolTranscriptTimeout = max(0, toolTranscriptTimeout)
        self.recognizer = recognizer
    }

    public var currentOwnership: TreasurePlaybackOwnership {
        ownership
    }

    public var currentTurnID: UUID? {
        activeTurnID
    }

    public var currentGeneration: UInt64 {
        activeGeneration
    }

    public mutating func beginTurn(
        turnID: UUID,
        generation: UInt64,
        isExclusiveFlowActive: Bool = false
    ) {
        activeTurnID = turnID
        activeGeneration = generation
        ownership = isExclusiveFlowActive ? .yieldedToExclusiveFlow : .unclaimed
        finalTranscript = nil
        finalTranscriptAt = nil
        hasCommandTag = false
        pendingToolSignal = nil
        dispatchedEntertainment = false
        dispatchedByCommandTagOnly = false
        dispatchedControl = nil
    }

    public mutating func markExclusiveFlow(turnID: UUID, generation: UInt64) {
        guard matches(turnID: turnID, generation: generation) else { return }
        ownership = .yieldedToExclusiveFlow
        pendingToolSignal = nil
    }

    public mutating func cancelTurn(turnID: UUID, generation: UInt64) {
        guard matches(turnID: turnID, generation: generation) else { return }
        ownership = .cancelled
        pendingToolSignal = nil
    }

    public mutating func claimDirectStreaming(turnID: UUID, generation: UInt64) -> Bool {
        guard matches(turnID: turnID, generation: generation), ownership == .unclaimed else {
            return false
        }
        ownership = .directStreaming
        return true
    }

    public mutating func claimTreasureFreshDirect(playID: UUID, turnID: UUID, generation: UInt64) -> Bool {
        guard matches(turnID: turnID, generation: generation), ownership == .unclaimed else {
            return false
        }
        ownership = .treasureFreshDirect(playID: playID)
        return true
    }

    public mutating func claimTreasureOwned(playID: UUID, turnID: UUID, generation: UInt64) -> Bool {
        guard matches(turnID: turnID, generation: generation) else { return false }
        switch ownership {
        case .unclaimed, .directStreaming, .treasureFreshDirect:
            ownership = .treasureOwned(playID: playID)
            return true
        case .treasureOwned, .yieldedToExclusiveFlow, .cancelled:
            return false
        }
    }

    public mutating func receiveFinalTranscript(
        _ text: String,
        at timestamp: Date,
        turnID: UUID,
        generation: UInt64,
        context: TreasureRouteContext = TreasureRouteContext()
    ) -> TreasureRouteAction {
        guard matches(turnID: turnID, generation: generation), !isBlockedByTerminalState else {
            return .ignore
        }
        if finalTranscript == text, finalTranscriptAt != nil {
            return .ignore
        }
        finalTranscript = text
        finalTranscriptAt = timestamp

        let transcriptIntent = recognizer(
            TreasureIntentSignalInput(
                finalTranscript: text,
                hasCommandTag: hasCommandTag,
                lastDeliveredKind: context.lastDeliveredKind,
                lastDeliveryUsedStoredSource: context.lastDeliveryUsedStoredSource,
                hasRepeatableTreasure: context.hasRepeatableTreasure
            )
        )

        // 若此前仅因 <cmd:treasure> 临时触发了 recall 且尚未进入可听播放（含未开播的 .treasureFreshDirect），
        // 允许最终转写升级或取消临时分发
        let wasProvisionalTagOnly: Bool
        if dispatchedByCommandTagOnly, !context.hasPlayedAudio {
            switch ownership {
            case .unclaimed, .treasureFreshDirect:
                wasProvisionalTagOnly = true
            case .directStreaming, .treasureOwned, .yieldedToExclusiveFlow, .cancelled:
                wasProvisionalTagOnly = false
            }
        } else {
            wasProvisionalTagOnly = false
        }
        if wasProvisionalTagOnly {
            ownership = .unclaimed
            dispatchedEntertainment = false
            dispatchedByCommandTagOnly = false
        }

        // 若有待配对的工具信号，先检验 1 秒窗口
        if let pending = pendingToolSignal {
            pendingToolSignal = nil
            let delta = abs(timestamp.timeIntervalSince(pending.receivedAt))
            if delta <= toolTranscriptTimeout {
                if case .control = transcriptIntent {
                    return dispatch(intent: transcriptIntent, source: .finalTranscript)
                }
                if pending.intent != .none {
                    let source: TreasureIntentEvidenceSource = (transcriptIntent != .none) ? .composite : .toolEvent
                    return dispatch(intent: pending.intent, source: source)
                }
            }
            // 超时则丢弃工具信号，继续按纯转写裁决
        }

        if wasProvisionalTagOnly, transcriptIntent == .none {
            return .releaseProvisionalRecall
        }

        let source: TreasureIntentEvidenceSource = hasCommandTag ? .composite : .finalTranscript
        return dispatch(intent: transcriptIntent, source: source)
    }

    public mutating func receiveCommandTag(
        at timestamp: Date,
        turnID: UUID,
        generation: UInt64,
        context: TreasureRouteContext = TreasureRouteContext()
    ) -> TreasureRouteAction {
        guard matches(turnID: turnID, generation: generation), !isBlockedByTerminalState else {
            return .ignore
        }
        guard !hasCommandTag else { return .ignore }
        hasCommandTag = true

        if dispatchedEntertainment {
            return .ignore
        }
        if ownership == .directStreaming {
            return .discardLateEntertainment(source: .commandTag)
        }

        let intent = recognizer(
            TreasureIntentSignalInput(
                finalTranscript: finalTranscript,
                hasCommandTag: true,
                lastDeliveredKind: context.lastDeliveredKind,
                lastDeliveryUsedStoredSource: context.lastDeliveryUsedStoredSource,
                hasRepeatableTreasure: context.hasRepeatableTreasure
            )
        )
        let source: TreasureIntentEvidenceSource = (finalTranscript != nil) ? .composite : .commandTag
        let action = dispatch(intent: intent, source: source)
        if finalTranscript == nil, case .evaluateRecall = action {
            dispatchedByCommandTagOnly = true
        }
        return action
    }

    public mutating func receiveToolSignal(
        _ signal: TreasureToolSignal,
        context: TreasureRouteContext = TreasureRouteContext()
    ) -> TreasureRouteAction {
        guard matches(turnID: signal.turnID, generation: signal.generation), !isBlockedByTerminalState else {
            return .ignore
        }
        guard signal.intent != .none else { return .ignore }

        // C1 硬约束：所有工具信号均强制受同轮最终转写与 1.0s 窗口校验约束，不可通过 requiresTranscriptMatch 绕过。
        if let transcriptAt = finalTranscriptAt {
            let delta = abs(signal.receivedAt.timeIntervalSince(transcriptAt))
            guard delta <= toolTranscriptTimeout else {
                return .ignore
            }
            return dispatch(intent: signal.intent, source: .toolEvent)
        } else {
            if pendingToolSignal == nil {
                pendingToolSignal = signal
            }
            return .ignore
        }
    }

    private var isBlockedByTerminalState: Bool {
        ownership == .yieldedToExclusiveFlow || ownership == .cancelled
    }

    private func matches(turnID: UUID, generation: UInt64) -> Bool {
        activeTurnID == turnID && activeGeneration == generation
    }

    private mutating func dispatch(
        intent: TreasureTurnIntent,
        source: TreasureIntentEvidenceSource
    ) -> TreasureRouteAction {
        switch intent {
        case .none:
            return .ignore

        case .control(let controlIntent):
            if dispatchedControl == controlIntent {
                return .ignore
            }
            dispatchedControl = controlIntent
            switch ownership {
            case .unclaimed:
                return .executeControl(controlIntent, source: source)
            case .directStreaming, .treasureFreshDirect, .treasureOwned:
                return .executeLateControl(controlIntent, source: source)
            case .yieldedToExclusiveFlow, .cancelled:
                return .ignore
            }

        case .repeatLast:
            if dispatchedEntertainment {
                return .ignore
            }
            if ownership != .unclaimed {
                return .discardLateEntertainment(source: source)
            }
            dispatchedEntertainment = true
            return .executeRepeatLast(source: source)

        case .recall(let request):
            if dispatchedEntertainment {
                return .ignore
            }
            if ownership != .unclaimed {
                return .discardLateEntertainment(source: source)
            }
            dispatchedEntertainment = true
            return .evaluateRecall(request, source: source)
        }
    }
}
