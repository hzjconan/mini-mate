import Foundation
import MMCore

/// 流式标签解析产出的片段。
public enum TaggedSegment: Sendable, Equatable {
    case userEmotion(UserEmotion)
    case emotion(EmotionTag)
    case action(ActionTag)
    case command(AssistantCommand)
    case text(String)
}

/// 标签解析警告（T-3 / T-7 / T-9）。
public struct TagParseWarning: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        case incompleteTag
        case unknownTagType(String)
        case unknownUserEmotion(String)
        case unknownEmotion(String)
        case unknownAction(String)
        case unknownCommand(String)
    }

    public let rawTag: String
    public let reason: Reason

    public init(rawTag: String, reason: Reason) {
        self.rawTag = rawTag
        self.reason = reason
    }
}

/// 流式标签解析器（contracts/tag-protocol.md T-1–T-10）。
public struct TagParser: Sendable {
    public static let maxTagLength = 24
    private static let knownTagKinds: Set<String> = ["user", "emo", "act", "cmd", "gag", "gagFeedback"]

    public private(set) var warnings: [TagParseWarning] = []

    #if DEBUG
    public enum GagRejection: Sendable, Equatable {
        case invalidFormat
        case conflict
    }
    private(set) var gagRejection: GagRejection?
    #endif
    private(set) var gagNumber: Int?
    private(set) var gagFeedback: RecallPolicy?
    private(set) var sawGag = false
    private var tagBuffer: String = ""
    private var pendingMalformedRawTag: String? = nil
    private var pendingMalformedKind: String? = nil
    private var malformedValueBuffer: String = ""
    private var hasEmittedUserEmotion: Bool = false
    private var hasSeenNonWhitespaceText: Bool = false
    private var hasSeenBodyTag: Bool = false

    public init() {}

    /// 当前是否正缓冲未闭合标签片段（如跨分片 `<cm` + `d:treasure>`）。
    public var isBufferingTag: Bool {
        !tagBuffer.isEmpty || pendingMalformedKind != nil
    }

    /// 喂入一段流式文字增量，返回可确定的已解析片段（相邻纯文本段在同次返回中自动合并，不产出空 `.text("")`）。
    public mutating func feed(_ delta: String) -> [TaggedSegment] {
        guard !delta.isEmpty else { return [] }

        var output: [TaggedSegment] = []
        var textAccumulator = ""

        func flushTextAccumulator() {
            guard !textAccumulator.isEmpty else { return }
            appendSegment(.text(textAccumulator), to: &output)
            textAccumulator.removeAll(keepingCapacity: true)
        }

        func appendPlainText(_ string: String) {
            guard !string.isEmpty else { return }
            if !hasSeenNonWhitespaceText && string.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                hasSeenNonWhitespaceText = true
            }
            textAccumulator.append(string)
        }

        func dispatchParsedTag(kind: String, value: String, rawTag: String) {
            switch kind {
            case "user":
                if let emotion = UserEmotion(rawValue: value) {
                    // T-4 / T-5：仅允许出现在回答最前面（首个非空白文字与任何正文标签之前）且最多一次
                    if !hasEmittedUserEmotion && !hasSeenNonWhitespaceText && !hasSeenBodyTag {
                        flushTextAccumulator()
                        hasEmittedUserEmotion = true
                        appendSegment(.userEmotion(emotion), to: &output)
                    }
                } else {
                    warnings.append(TagParseWarning(rawTag: rawTag, reason: .unknownUserEmotion(value)))
                }
            case "emo":
                if let emotion = EmotionTag(rawValue: value) {
                    flushTextAccumulator()
                    hasSeenBodyTag = true
                    appendSegment(.emotion(emotion), to: &output)
                } else {
                    warnings.append(TagParseWarning(rawTag: rawTag, reason: .unknownEmotion(value)))
                }
            case "act":
                if let action = ActionTag(rawValue: value) {
                    flushTextAccumulator()
                    hasSeenBodyTag = true
                    appendSegment(.action(action), to: &output)
                } else {
                    warnings.append(TagParseWarning(rawTag: rawTag, reason: .unknownAction(value)))
                }
            case "gagFeedback":
                #if DEBUG
                if gagNumber != nil || gagRejection != nil { gagRejection = .conflict }
                #endif
                if !sawGag, !hasSeenNonWhitespaceText, hasEmittedUserEmotion {
                    gagFeedback = switch rawTag {
                    case "<gagFeedback:dislike>": .explicitOnly
                    case "<gagFeedback:disable>": .disabled
                    default: nil
                    }
                } else { gagFeedback = nil }
                sawGag = true
                gagNumber = nil
            case "gag":
                gagFeedback = nil
                defer { sawGag = true }
                guard value.first == "G", value.count == 3, let number = Int(value.dropFirst()),
                      (1...50).contains(number), rawTag == String(format: "<gag:G%02d>", number) else {
                    #if DEBUG
                    gagRejection = sawGag ? .conflict : .invalidFormat
                    #endif
                    gagNumber = nil
                    return
                }
                // A usage marker describes the whole reply, even when it follows spoken text.
                // Feedback retains its own stricter position check above.
                guard !sawGag else {
                    #if DEBUG
                    gagRejection = .conflict
                    #endif
                    gagNumber = nil
                    return
                }
                gagNumber = number
            case "cmd":
                if let command = AssistantCommand(rawValue: value) {
                    flushTextAccumulator()
                    hasSeenBodyTag = true
                    appendSegment(.command(command), to: &output)
                } else {
                    warnings.append(TagParseWarning(rawTag: rawTag, reason: .unknownCommand(value)))
                }
            default:
                warnings.append(TagParseWarning(rawTag: rawTag, reason: .unknownTagType(kind)))
            }
        }

        for ch in delta {
            if let malformedKind = pendingMalformedKind, let openingRawTag = pendingMalformedRawTag {
                if ch == ">", !malformedValueBuffer.isEmpty {
                    let value = malformedValueBuffer
                    let fullRawTag = "\(openingRawTag)\(value)>"
                    pendingMalformedKind = nil
                    pendingMalformedRawTag = nil
                    malformedValueBuffer.removeAll(keepingCapacity: true)
                    dispatchParsedTag(kind: malformedKind, value: value, rawTag: fullRawTag)
                    continue
                } else if Self.isTagValueChar(ch) {
                    malformedValueBuffer.append(ch)
                    if openingRawTag.count + malformedValueBuffer.count > Self.maxTagLength {
                        // 超过 maxTagLength 未闭合：静默剥离 <kind> 并记录 warning，保留已缓冲正文
                        warnings.append(TagParseWarning(rawTag: openingRawTag, reason: .unknownTagType(malformedKind)))
                        let buffered = malformedValueBuffer
                        pendingMalformedKind = nil
                        pendingMalformedRawTag = nil
                        malformedValueBuffer.removeAll(keepingCapacity: true)
                        appendPlainText(buffered)
                    }
                    continue
                } else {
                    // 遇到非 TagValueChar（如中文、标点、空白、`<` 或空值 `>`）：静默剥离 <kind> 并继续正常解析缓冲与当前字符
                    warnings.append(TagParseWarning(rawTag: openingRawTag, reason: .unknownTagType(malformedKind)))
                    let buffered = malformedValueBuffer
                    pendingMalformedKind = nil
                    pendingMalformedRawTag = nil
                    malformedValueBuffer.removeAll(keepingCapacity: true)
                    if !buffered.isEmpty {
                        appendPlainText(buffered)
                    }
                    // 落入下方正常解析当前字符 ch（例如 ch == "<" 开启新标签，或 ch == "你" 进入正文）
                }
            }

            if tagBuffer.isEmpty {
                if ch == "<" {
                    tagBuffer = "<"
                } else {
                    appendPlainText(String(ch))
                }
            } else {
                if ch == "<" {
                    // 新的起始符使上一段不可能再闭合，保留 "1<2<emo:happy>" 中的 "<2"。
                    if let text = takeUnclosedText() {
                        appendPlainText(text)
                    }
                    tagBuffer = "<"
                } else if ch == ">" {
                    tagBuffer.append(">")
                    let rawTag = tagBuffer
                    tagBuffer.removeAll(keepingCapacity: true)

                    if let parsed = parseTagShape(rawTag) {
                        dispatchParsedTag(kind: parsed.kind, value: parsed.value, rawTag: rawTag)
                    } else if let malformedKind = parseKnownKindWithoutColon(rawTag) {
                        // 已知标签名缺冒号畸形（如 `<act>nod>` / `<act>leanBack>`）：暂不输出，等待后续值或退化剥离
                        pendingMalformedRawTag = rawTag
                        pendingMalformedKind = malformedKind
                        malformedValueBuffer.removeAll(keepingCapacity: true)
                    } else {
                        // T-6：不构成标签外形（如 "<2 and 3>"、"<你好>"、"<>"），作为普通文字输出
                        appendPlainText(rawTag)
                    }
                } else {
                    tagBuffer.append(ch)
                    // T-2：超过 24 字符仍未闭合，立即作为普通文字刷出
                    if tagBuffer.count > Self.maxTagLength {
                        appendPlainText(tagBuffer)
                        tagBuffer.removeAll(keepingCapacity: true)
                    }
                }
            }
        }

        flushTextAccumulator()
        return output
    }

    /// 回答结束时按 T-7 刷出未闭合缓存（幂等：重复调用返回 `[]`）。
    public mutating func finish() -> [TaggedSegment] {
        var output: [TaggedSegment] = []
        if let malformedKind = pendingMalformedKind, let openingRawTag = pendingMalformedRawTag {
            warnings.append(TagParseWarning(rawTag: openingRawTag, reason: .unknownTagType(malformedKind)))
            let buffered = malformedValueBuffer
            pendingMalformedKind = nil
            pendingMalformedRawTag = nil
            malformedValueBuffer.removeAll(keepingCapacity: false)
            if !buffered.isEmpty {
                if !hasSeenNonWhitespaceText && buffered.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                    hasSeenNonWhitespaceText = true
                }
                appendSegment(.text(buffered), to: &output)
            }
        }
        if let trailing = takeUnclosedText() {
            if !hasSeenNonWhitespaceText && trailing.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                hasSeenNonWhitespaceText = true
            }
            appendSegment(.text(trailing), to: &output)
        }
        return output
    }

    /// 仅在回答结束或遇到下一个 `<` 时调用。补上的 `>` 只用于判断外形，绝不执行残缺指令。
    private mutating func takeUnclosedText() -> String? {
        guard !tagBuffer.isEmpty else { return nil }
        let fragment = tagBuffer
        tagBuffer = ""
        let candidate = fragment + ">"
        guard let kind = parseTagShape(candidate)?.kind ?? parseKnownKindWithoutColon(candidate) else {
            return fragment
        }
        let name = kind.hasPrefix("/") ? String(kind.dropFirst()) : kind
        guard Self.knownTagKinds.contains(name) else { return fragment }
        warnings.append(TagParseWarning(rawTag: fragment, reason: .incompleteTag))
        return nil
    }

    /// 重置状态以复用解析器（清空缓存、标记位与 `warnings`）。
    public mutating func reset() {
        #if DEBUG
        gagRejection = nil
        #endif
        gagNumber = nil
        gagFeedback = nil
        sawGag = false
        warnings.removeAll(keepingCapacity: false)
        tagBuffer.removeAll(keepingCapacity: false)
        pendingMalformedRawTag = nil
        pendingMalformedKind = nil
        malformedValueBuffer.removeAll(keepingCapacity: false)
        hasEmittedUserEmotion = false
        hasSeenNonWhitespaceText = false
        hasSeenBodyTag = false
    }

    private func appendSegment(_ segment: TaggedSegment, to output: inout [TaggedSegment]) {
        if case .text(let rhs) = segment {
            guard !rhs.isEmpty else { return }
            if case .text(let lhs) = output.last {
                output[output.count - 1] = .text(lhs + rhs)
                return
            }
        }
        output.append(segment)
    }

    /// 校验标签外形：
    /// 1. `<kind:value>`：恰含 1 个 `:`，冒号两侧允许 ASCII 空白；trim 后 `kind` 非空、首字符为 ASCII 字母、
    ///    其余为 ASCII 字母/`_`/`-`，`value` 全为 ASCII 字母/数字/`_`/`-`（可为空）。
    /// 2. `</kind>` 与 `</kind:value>`：XML 风格闭合标签（含带取值闭合标签，如 `</emo:neutral>`、`</act:nod>`），
    ///    `/` 后非空且首字符为 ASCII 字母、其余为 ASCII 字母/`_`/`-`（带冒号时两侧允许 ASCII 空白且 `value`
    ///    全为 ASCII 字母/数字/`_`/`-`，可为空），返回 `kind = "/\(closingKind)"` 以便按
    ///    `.unknownTagType("/\(closingKind)")` 静默剥离，不触发任何情绪/动作/指令语义。
    private func parseTagShape(_ rawTag: String) -> (kind: String, value: String)? {
        guard rawTag.count >= 3, rawTag.first == "<", rawTag.last == ">" else { return nil }
        let inner = rawTag.dropFirst().dropLast()

        if let colonIndex = inner.firstIndex(of: ":") {
            let afterColon = inner.index(after: colonIndex)
            // 若存在第二个冒号则不构成标签外形
            if inner[afterColon...].contains(":") {
                return nil
            }

            let kindSub = Self.trimASCIIWhitespace(inner[..<colonIndex])
            let valueSub = Self.trimASCIIWhitespace(inner[afterColon...])
            guard valueSub.allSatisfy(Self.isTagValueChar) else { return nil }
            if kindSub.first == "/" {
                let closingKind = kindSub.dropFirst()
                guard Self.isValidTagKind(closingKind) else { return nil }
                return ("/\(closingKind)", String(valueSub))
            }
            guard Self.isValidTagKind(kindSub) else { return nil }
            return (String(kindSub), String(valueSub))
        }

        if inner.first == "/" {
            let closingKind = inner.dropFirst()
            guard Self.isValidTagKind(closingKind) else { return nil }
            return ("/\(closingKind)", "")
        }

        return nil
    }

    /// 校验是否为已知标签名的缺冒号尖括号外形（`<user>` / `<emo>` / `<act>` / `<cmd>`，允许两侧 ASCII 空白）。
    private func parseKnownKindWithoutColon(_ rawTag: String) -> String? {
        guard rawTag.count >= 3, rawTag.first == "<", rawTag.last == ">" else { return nil }
        let inner = Self.trimASCIIWhitespace(rawTag.dropFirst().dropLast())
        let kind = String(inner)
        guard Self.knownTagKinds.contains(kind) else { return nil }
        return kind
    }

    private static func trimASCIIWhitespace(_ substring: Substring) -> Substring {
        var start = substring.startIndex
        var end = substring.endIndex
        while start < end, isASCIIWhitespace(substring[start]) {
            start = substring.index(after: start)
        }
        while end > start {
            let prev = substring.index(before: end)
            if isASCIIWhitespace(substring[prev]) {
                end = prev
            } else {
                break
            }
        }
        return substring[start..<end]
    }

    private static func isValidTagKind(_ substring: Substring) -> Bool {
        guard let first = substring.first, isASCIILetter(first) else { return false }
        return substring.allSatisfy(isTagKindChar)
    }

    private static func isASCIIWhitespace(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return v == 32 || v == 9 || v == 10 || v == 13
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122)
    }

    private static func isTagKindChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 65 && v <= 90)
            || (v >= 97 && v <= 122)
            || v == 95 // "_"
            || v == 45 // "-"
    }

    private static func isTagValueChar(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 65 && v <= 90)
            || (v >= 97 && v <= 122)
            || (v >= 48 && v <= 57)
            || v == 95 // "_"
            || v == 45 // "-"
    }
}
