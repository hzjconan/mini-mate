import Foundation

/// SF-1 / SF-2 本地敏感话题规则表（宁可误杀，纯逻辑、无网络）。
public struct SensitiveTopicRules: Sendable, Equatable {
    public var keywords: [String]
    public var keyPrefixes: [String]

    public init(keywords: [String], keyPrefixes: [String]) {
        self.keywords = keywords
        self.keyPrefixes = keyPrefixes
    }

    public static let `default` = SensitiveTopicRules(
        keywords: [
            // 疾病与就医
            "病", "癌", "确诊", "住院", "手术", "抑郁", "焦虑症", "吃药", "医院",
            // 离世
            "去世", "走了", "葬礼", "过世", "离开人世",
            // 感情破裂
            "分手", "离婚", "出轨", "前任", "失恋",
            // 债务与经济困境
            "欠债", "负债", "借钱", "被裁", "失业",
            // 家庭冲突
            "吵架", "冷战", "家暴",
            // 自伤
            "自杀", "自残", "不想活",
            // 法律纠纷
            "官司", "坐牢", "起诉",
        ],
        keyPrefixes: [
            "health.",
            "medical.",
            "death.",
            "breakup.",
            "divorce.",
            "debt.",
            "conflict.",
        ]
    )
}

public struct SensitiveTopicFilter: Sendable, Equatable {
    public let rules: SensitiveTopicRules

    public init(rules: SensitiveTopicRules = .default) {
        self.rules = rules
    }

    public func isSensitive(_ item: SongMemoryItem) -> Bool {
        let normalizedKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if rules.keyPrefixes.contains(where: { normalizedKey.hasPrefix($0) }) {
            return true
        }
        return isSensitive(text: item.content) || isSensitive(text: item.key)
    }

    public func isSensitive(text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let normalized = text.lowercased()
        return rules.keywords.contains { keyword in
            !keyword.isEmpty && normalized.contains(keyword.lowercased())
        }
    }
}
