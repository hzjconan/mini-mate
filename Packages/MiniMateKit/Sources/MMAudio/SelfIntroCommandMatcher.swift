import Foundation

/// 009 US2 注视期“让小瓜介绍自己”端侧整句请求匹配器。
///
/// 纯值语义、无状态、不访问网络、不记录转写。识别偏置只使用 `contextualStrings`；
/// 最终命中判定始终以本类型的保守整句 token-strip 规则为准。
public struct SelfIntroCommandMatcher: Sendable, Equatable {
    private static let modalParticles: Set<Character> = Set("呀啊吧呢嘛哈")

    private static let kernels: [String] = [
        "介绍一下你自己",
        "介绍下你自己",
        "介绍你自己",
        "介绍自己",
        "自我介绍一下",
        "自我介绍下",
        "自我介绍",
        "你到底是谁",
        "你是谁",
        "你是做什么的",
        "你是干什么的",
        "你是干嘛的",
        "你能做什么",
        "你能干什么",
        "你能干嘛",
        "你可以做什么",
        "你可以干什么",
        "你可以干嘛",
    ]

    private static let wrappers: [String] = [
        "请你",
        "请",
        "给我",
        "帮我",
        "你",
        "能不能",
        "可不可以",
        "先",
        "快",
    ]

    /// 供识别偏置使用的自然形态说法表（不规范化、不带标点）；匹配本身不以该表为准。
    public static let contextualStrings: [String] = [
        "介绍一下你自己",
        "自我介绍一下",
        "你是谁",
        "你到底是谁",
        "你是做什么的",
        "你是干什么的",
        "你能做什么",
        "你能干什么",
        "你可以做什么",
        "你自我介绍一下",
        "小瓜介绍一下你自己",
    ]

    public init() {}

    /// 输入端侧识别在 gate close 时的最新可用转写；返回是否为“让小瓜介绍自己”的独立请求。
    public func matches(_ transcript: String) -> Bool {
        let normalized = Self.normalize(transcript)
        guard !normalized.isEmpty else { return false }

        let sortedKernels = Self.normalizedDescendingUnique(Self.kernels)
        let sortedWrappers = Self.normalizedDescendingUnique(Self.wrappers)
        var remaining = Substring(normalized)
        var matchedKernel = false

        while !remaining.isEmpty {
            var matchedThisStep = false

            // kernel 必须先于 wrapper：否则“你是谁”会被“你”剥碎成“是谁”而漏命中。
            for kernel in sortedKernels where remaining.hasPrefix(kernel) {
                remaining = remaining.dropFirst(kernel.count)
                matchedKernel = true
                matchedThisStep = true
                break
            }
            if matchedThisStep { continue }

            for wrapper in sortedWrappers where remaining.hasPrefix(wrapper) {
                remaining = remaining.dropFirst(wrapper.count)
                matchedThisStep = true
                break
            }
            if matchedThisStep { continue }

            break
        }

        return matchedKernel && remaining.isEmpty
    }

    /// 去空白/标点/符号并小写 → 反复剥离句末语气词 → 反复剥离开头小瓜称呼（含近音容错）。
    public static func normalize(_ transcript: String) -> String {
        var normalized = StopPhraseMatcher.normalize(transcript)

        while let last = normalized.last, modalParticles.contains(last) {
            // “嘛”在“干嘛”中是构词成分而不是句末语气词；保留该最小词法边界，
            // 其余位置（如“介绍一下你自己嘛”）仍按尾语气词反复剥离。
            if last == "嘛", normalized.hasSuffix("干嘛") {
                break
            }
            normalized.removeLast()
        }

        let wakePrefixes = normalizedDescendingUnique(WakeWordMatcher.defaultWakePhrases)
        var strippedPrefix = true
        while strippedPrefix, !normalized.isEmpty {
            strippedPrefix = false
            for prefix in wakePrefixes where normalized.hasPrefix(prefix) {
                normalized.removeFirst(prefix.count)
                strippedPrefix = true
                break
            }
        }

        return normalized
    }

    private static func normalizedDescendingUnique(_ items: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        result.reserveCapacity(items.count)
        for item in items {
            let normalized = StopPhraseMatcher.normalize(item)
            guard !normalized.isEmpty, seen.insert(normalized).inserted else { continue }
            result.append(normalized)
        }
        result.sort { lhs, rhs in
            if lhs.count != rhs.count { return lhs.count > rhs.count }
            return lhs < rhs
        }
        return result
    }
}
