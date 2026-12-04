import Foundation

/// 2A/3A 静音期端侧唤醒词（“小瓜”及高频近音容错）匹配器。
public struct WakeWordMatcher: Sendable, Equatable {
    public static let primaryWakeWord: String = "小瓜"
    public static let defaultWakePhrases: [String] = [
        "小瓜", "晓瓜", "筱瓜", "肖瓜",
        "小呱", "小刮", "小挂", "小寡",
        "消瓜", "笑瓜", "小乖", "小花",
    ]

    public let phrases: [String]
    private let matcher: StopPhraseMatcher

    public init(phrases: [String] = Self.defaultWakePhrases) {
        self.phrases = phrases
        self.matcher = StopPhraseMatcher(phrases: phrases)
    }

    /// 规范化子串匹配：命中“小瓜”本身或连说句（如“小瓜，给我讲个笑话”）均立即返回命中词条。
    public func match(in transcript: String) -> String? {
        matcher.match(in: transcript)
    }
}

/// 4A 注视期语音静音指令匹配器（与 US4 纯停播词严格分流）。
public struct MuteCommandMatcher: Sendable, Equatable {
    public static let defaultMutePhrases: [String] = [
        "静音", "开启静音", "进入静音", "先静音",
        "安静", "安静点", "安静一下",
        "别说话", "不要说话",
        "闭嘴", "住嘴",
        "别出声", "不要出声",
    ]

    private static let politeTokens: [String] = [
        "请你", "帮我", "给我", "请", "你", "先", "快",
    ]
    private static let modalParticles: Set<Character> = Set("吧呀啊啦嘛哦呢嗯哈呐哇哎诶噢喔了")

    public let phrases: [String]
    private let matcher: StopPhraseMatcher

    public init(phrases: [String] = Self.defaultMutePhrases) {
        self.phrases = phrases
        self.matcher = StopPhraseMatcher(phrases: phrases)
    }

    public func match(in transcript: String) -> String? {
        matcher.match(in: transcript)
    }

    /// 判定整句是否仅为静音指令：
    /// 1. 先经 `StopPhraseMatcher.normalize` 去空白/标点/符号；
    /// 2. 允许开头/结尾出现呼唤前缀（`wakePrefixes` 如“小瓜”及同音词）、礼貌词（“请你/请/你/帮我/给我/先/快”）及常见语气助词；
    /// 3. 中间至少命中 1 条静音词（按长度降序贪心剥离，允许重复如“安静，安静”）；
    /// 4. 含任何其他实质内容（如“安静一下，我问你个事”“静音模式怎么开”）必须返回 `false`；仅说“小瓜”必须返回 `false`。
    public static func isMuteCommandOnly(
        _ transcript: String,
        phrases: [String] = Self.defaultMutePhrases,
        wakePrefixes: [String] = WakeWordMatcher.defaultWakePhrases
    ) -> Bool {
        let normalized = StopPhraseMatcher.normalize(transcript)
        guard !normalized.isEmpty else { return false }

        let sortedMutePhrases = normalizedDescendingUnique(phrases)
        guard !sortedMutePhrases.isEmpty else { return false }
        let sortedWrappers = normalizedDescendingUnique(wakePrefixes + politeTokens)

        var remaining = Substring(normalized)
        var matchedAnyMutePhrase = false

        while !remaining.isEmpty {
            var matchedThisStep = false
            for phrase in sortedMutePhrases {
                if remaining.hasPrefix(phrase) {
                    remaining = remaining.dropFirst(phrase.count)
                    matchedAnyMutePhrase = true
                    matchedThisStep = true
                    break
                }
            }
            if matchedThisStep {
                continue
            }
            for wrapper in sortedWrappers {
                if remaining.hasPrefix(wrapper) {
                    remaining = remaining.dropFirst(wrapper.count)
                    matchedThisStep = true
                    break
                }
            }
            if matchedThisStep {
                continue
            }
            if let first = remaining.first, modalParticles.contains(first) {
                remaining = remaining.dropFirst()
                continue
            }
            break
        }

        return matchedAnyMutePhrase && remaining.isEmpty
    }

    private static func normalizedDescendingUnique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(items.count)
        for item in items {
            let norm = StopPhraseMatcher.normalize(item)
            guard !norm.isEmpty, seen.insert(norm).inserted else { continue }
            result.append(norm)
        }
        result.sort { $0.count > $1.count }
        return result
    }
}

/// 端侧语音指令与唤醒参数（挂入 RealtimeTextConversationEngineConfig）。
public struct VoiceCommandParams: Sendable, Equatable {
    public var mutePhrases: [String]
    public var wakePhrases: [String]
    /// 传给 SFSpeechAudioBufferRecognitionRequest.contextualStrings 的偏置词（默认仅 `["小瓜"]`，防同音词反向拉偏识别）。
    public var wakeContextualStrings: [String]
    /// 静音+注视期纯内存本地环形预缓冲上限（默认 3.0 s）。
    public var wakePreBufferDuration: TimeInterval
    /// 唤醒后等待建连期间允许缓存的连说最大时长（默认 15.0 s，防极端弱网内存无界增长）。
    public var maxWakeReplayDuration: TimeInterval

    public init(
        mutePhrases: [String] = MuteCommandMatcher.defaultMutePhrases,
        wakePhrases: [String] = WakeWordMatcher.defaultWakePhrases,
        wakeContextualStrings: [String] = [WakeWordMatcher.primaryWakeWord],
        wakePreBufferDuration: TimeInterval = 3.0,
        maxWakeReplayDuration: TimeInterval = 15.0
    ) {
        self.mutePhrases = mutePhrases
        self.wakePhrases = wakePhrases
        self.wakeContextualStrings = wakeContextualStrings
        self.wakePreBufferDuration = wakePreBufferDuration.isFinite ? max(0, wakePreBufferDuration) : 3.0
        self.maxWakeReplayDuration = maxWakeReplayDuration.isFinite ? max(0, maxWakeReplayDuration) : 15.0
    }
}
