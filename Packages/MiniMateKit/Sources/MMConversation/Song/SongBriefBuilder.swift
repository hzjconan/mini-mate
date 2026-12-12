import Foundation
import MMCore

// MARK: - Fixed Holiday Calendar (Gregorian + XiaoGua Birthday)

public struct SongHoliday: Sendable, Equatable {
    public var month: Int
    public var day: Int
    public var key: String
    public var description: String

    public init(month: Int, day: Int, key: String, description: String) {
        self.month = month
        self.day = day
        self.key = key
        self.description = description
    }
}

public struct SongHolidayCalendar: Sendable, Equatable {
    public var holidays: [SongHoliday]

    public init(holidays: [SongHoliday]) {
        self.holidays = holidays
    }

    public static let `default` = SongHolidayCalendar(holidays: [
        SongHoliday(month: 1, day: 1, key: "holiday.new-year", description: "今天是元旦"),
        SongHoliday(month: 2, day: 14, key: "holiday.valentines", description: "今天是情人节"),
        SongHoliday(month: 5, day: 1, key: "holiday.labor-day", description: "今天是劳动节"),
        SongHoliday(month: 6, day: 1, key: "holiday.childrens-day", description: "今天是儿童节"),
        SongHoliday(month: 9, day: 27, key: "xiaogua.birthday", description: "今天是小瓜的生日"),
        SongHoliday(month: 10, day: 1, key: "holiday.national-day", description: "今天是国庆节"),
        SongHoliday(month: 12, day: 25, key: "holiday.christmas", description: "今天是圣诞节"),
    ])

    public func signals(on date: Date, timeZone: TimeZone) -> [SongAmbientSignal] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.month, .day], from: date)
        guard let month = comps.month, let day = comps.day else { return [] }
        return holidays
            .filter { $0.month == month && $0.day == day }
            .map { SongAmbientSignal(key: $0.key, description: $0.description) }
    }
}

// MARK: - Explicit Theme Detector (BR-6)

public enum ExplicitThemeDetector {
    private static let boilerplatePhrases: [String] = [
        "小瓜小瓜", "小瓜呀", "小瓜啊", "小瓜",
        "给我唱一首歌", "帮我唱一首歌", "给我唱首歌", "帮我唱首歌",
        "给我唱个歌", "帮我唱个歌", "唱一首歌", "唱首歌", "唱个歌",
        "来一首歌", "再来一首", "来一首", "唱一首", "唱首",
        "给我写一首歌", "帮我写一首歌", "给我写首歌", "帮我写首歌", "写一首歌", "写首歌", "写一首", "写首",
        "给我唱", "帮我唱", "替我唱", "陪我唱",
        "能不能", "可以不可以", "可不可以", "好不好", "行不行", "可以吗", "好吗", "行吗",
        "现在", "请你", "请问", "麻烦你", "麻烦", "快点", "赶紧", "立刻", "马上",
        "给我", "帮我", "替我", "为我", "唱歌", "一首", "首歌", "个歌", "的歌",
        "一下", "一点", "一个", "唱", "写", "歌",
        "能", "可以", "想听", "我要听", "我想听", "听",
        "吧", "呀", "呢", "嘛", "啊", "哦", "啦", "哈", "喔", "吗", "请", "快", "再", "的",
    ]

    /// 提取去掉称呼、语气词与套话后的主题文本；若剩余有效汉字 ≥ 2 返回清理后主题，否则返回 nil。
    public static func extractTheme(from transcript: String) -> String? {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var cleaned = trimmed
        for phrase in boilerplatePhrases {
            cleaned = cleaned.replacingOccurrences(of: phrase, with: "")
        }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))

        let cjkCount = cleaned.filter(isCJK).count
        guard cjkCount >= 2 else { return nil }
        return cleaned
    }

    public static func hasExplicitTheme(_ transcript: String) -> Bool {
        extractTheme(from: transcript) != nil
    }

    public static func isCJK(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first, character.unicodeScalars.count == 1 else {
            return false
        }
        return (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }
}

// MARK: - SongBriefBuilder (BR-1–BR-11)

public struct SongBriefBuilder: Sendable {
    public static let defaultPreferencePool: [String] = [
        "窗边的阳光",
        "一起发呆",
        "晚安的小星星",
        "午后的一杯热茶",
        "慢慢散步的风",
        "下雨天的小屋",
        "桌边的小盆栽",
        "周五傍晚的晚霞",
        "软乎乎的云朵",
        "陪伴你的小瓜",
    ]

    private static let categoryWeights: [String: Double] = [
        "event": 1.0,
        "relationship": 0.8,
        "preference": 0.6,
        "profile": 0.4,
        "other": 0.3,
    ]

    public let filter: SensitiveTopicFilter
    public let holidays: SongHolidayCalendar
    public let preferencePool: [String]
    private let randomIndex: @Sendable (Int) -> Int

    public init(
        filter: SensitiveTopicFilter = .init(),
        holidays: SongHolidayCalendar = .default,
        preferencePool: [String] = SongBriefBuilder.defaultPreferencePool,
        randomIndex: @escaping @Sendable (Int) -> Int = { count in Int.random(in: 0..<count) }
    ) {
        self.filter = filter
        self.holidays = holidays
        self.preferencePool = preferencePool.isEmpty ? Self.defaultPreferencePool : preferencePool
        self.randomIndex = randomIndex
    }

    public func build(_ context: SongCompositionContext) -> SongBrief {
        // BR-8: excludedThemeKeys / excludedMemoryIDs / recentSongTitles = 最近 5 首 ∪ 最近 7 天
        let recentExclusion = computeRecentExclusion(recentThemes: context.recentThemes, now: context.now)
        let excludedThemeKeys = recentExclusion.themeKeys
        let excludedMemoryIDs = recentExclusion.memoryIDs

        // SF-3: 过滤记忆（explicit 请求原文不过滤）
        let safeMemories = context.memoryItems.filter { !filter.isSensitive($0) }

        // BR-7: 情绪方向（可得时附带）
        let moodDirection = context.request.userEmotion.flatMap { SongMoodDirection.table[$0] }

        // BR-4: 环境信号
        let ambientSignals = buildAmbientSignals(now: context.now, timeZone: context.timeZone)

        // BR-10: 禁止复现片段
        let forbiddenFragments = extractForbiddenFragments(from: context.request.requestTranscript)

        var candidates: [SongThemeCandidate] = []
        var allowedMemoryIDs = Set<UUID>()

        // BR-1: explicit
        let explicitTheme = context.request.requestTranscript.flatMap { ExplicitThemeDetector.extractTheme(from: $0) }
        if let explicitTheme {
            candidates.append(SongThemeCandidate(source: .explicit, summary: explicitTheme))
        }

        // BR-2: mood (non-calm)
        // 情绪方向不是单一固定题材，用户连续多次保持同一情绪（如 happy）时不应固定标准主题键，
        // 否则会与 excludedThemeKeys 冲突导致二次点歌校验失败；由模型结合 recentSongTitles 自由构思新题材。
        if let emotion = context.request.userEmotion, emotion != .calm, let dir = SongMoodDirection.table[emotion] {
            candidates.append(SongThemeCandidate(
                source: .mood,
                summary: dir.direction
            ))
        }

        // BR-3: memory (score = recency × weight, top 3, excluding excludedThemeKeys and recently used memory IDs)
        let scoredMemories = safeMemories
            .filter {
                !excludedThemeKeys.contains($0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                    && !excludedMemoryIDs.contains($0.id)
            }
            .map { item -> (SongMemoryItem, Double) in
                let days = max(0.0, context.now.timeIntervalSince(item.lastConfirmedAt) / 86_400.0)
                let recency = max(0.0, 1.0 - days / 30.0)
                let weight = Self.categoryWeights[item.category.lowercased()] ?? 0.3
                return (item, recency * weight)
            }
            .sorted { lhs, rhs in
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                if lhs.0.lastConfirmedAt != rhs.0.lastConfirmedAt {
                    return lhs.0.lastConfirmedAt > rhs.0.lastConfirmedAt
                }
                return lhs.0.id.uuidString < rhs.0.id.uuidString
            }

        let topMemories = Array(scoredMemories.prefix(3))
        for (item, _) in topMemories {
            let canonicalKey = item.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            candidates.append(SongThemeCandidate(
                source: .memory,
                summary: item.content,
                memoryItemIDs: [item.id],
                themeKey: canonicalKey.isEmpty ? nil : canonicalKey
            ))
            allowedMemoryIDs.insert(item.id)
        }

        // BR-4: ambient
        for signal in ambientSignals {
            let canonicalKey = signal.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !excludedThemeKeys.contains(canonicalKey) else { continue }
            candidates.append(SongThemeCandidate(
                source: .ambient,
                summary: signal.description,
                themeKey: canonicalKey.isEmpty ? nil : canonicalKey
            ))
        }

        // BR-5: preference fallback (preference memories first, else gentle pool)
        let prefMemories = safeMemories.filter {
            $0.category.lowercased() == "preference"
                && !excludedThemeKeys.contains($0.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                && !excludedMemoryIDs.contains($0.id)
        }
        if !prefMemories.isEmpty {
            let idx = clampIndex(randomIndex(prefMemories.count), count: prefMemories.count)
            let chosen = prefMemories[idx]
            let canonicalKey = chosen.key.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            candidates.append(SongThemeCandidate(
                source: .preference,
                summary: chosen.content,
                memoryItemIDs: [chosen.id],
                themeKey: canonicalKey.isEmpty ? nil : canonicalKey
            ))
            allowedMemoryIDs.insert(chosen.id)
        } else {
            let availablePool = preferencePool.filter { theme in
                !excludedThemeKeys.contains(Self.preferenceThemeKey(for: theme))
            }
            let pool = availablePool.isEmpty ? preferencePool : availablePool
            let idx = clampIndex(randomIndex(pool.count), count: pool.count)
            let chosenTheme = pool[idx]
            let canonicalKey = Self.preferenceThemeKey(for: chosenTheme)
            candidates.append(SongThemeCandidate(
                source: .preference,
                summary: chosenTheme,
                themeKey: excludedThemeKeys.contains(canonicalKey) ? nil : canonicalKey
            ))
        }

        let requiredSource = candidates.first?.source ?? .preference

        // BR-9: detailPool (max 6, deduplicated; explicit unfiltered, turns & memories filtered)
        var detailPool: [String] = []
        var seenDetails = Set<String>()
        func appendDetail(_ raw: String, applyFilter: Bool) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, detailPool.count < 6 else { return }
            if applyFilter && filter.isSensitive(text: trimmed) { return }
            if seenDetails.insert(trimmed).inserted {
                detailPool.append(trimmed)
            }
        }

        if let explicitTheme {
            appendDetail(explicitTheme, applyFilter: false)
        }
        for turn in context.recentTurns.suffix(4) {
            appendDetail(turn.userText, applyFilter: true)
        }
        for (item, _) in scoredMemories {
            appendDetail(item.content, applyFilter: false) // already filtered
            allowedMemoryIDs.insert(item.id)
        }
        for summary in context.memorySummaries.prefix(2) {
            appendDetail(summary, applyFilter: true)
        }

        return SongBrief(
            requiredSource: requiredSource,
            candidates: candidates,
            moodDirection: moodDirection,
            detailPool: detailPool,
            allowedMemoryIDs: allowedMemoryIDs,
            excludedThemeKeys: excludedThemeKeys,
            recentSongTitles: recentExclusion.titles,
            forbiddenFragments: forbiddenFragments,
            ambient: ambientSignals,
            promptVersion: TextLLMSongComposer.promptVersion
        )
    }

    public static func preferenceThemeKey(for theme: String) -> String {
        "preference.\(theme.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    // MARK: - Helpers

    private func computeRecentExclusion(
        recentThemes: [SongRecentTheme],
        now: Date
    ) -> (themeKeys: Set<String>, memoryIDs: Set<UUID>, titles: [String]) {
        let sorted = recentThemes.sorted { $0.performedAt > $1.performedAt }
        var excludedKeys = Set<String>()
        var excludedMemoryIDs = Set<UUID>()
        var titles: [String] = []
        var seenTitles = Set<String>()
        for (index, item) in sorted.enumerated() {
            let withinRecentFive = index < 5
            let age = now.timeIntervalSince(item.performedAt)
            let withinSevenDays = age >= 0 && age <= 7.0 * 86_400.0
            if withinRecentFive || withinSevenDays {
                let key = item.themeKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if !key.isEmpty {
                    excludedKeys.insert(key)
                }
                for memID in item.usedMemoryIDs {
                    excludedMemoryIDs.insert(memID)
                }
                if let rawTitle = item.title?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawTitle.isEmpty,
                   seenTitles.insert(rawTitle).inserted
                {
                    titles.append(rawTitle)
                }
            }
        }
        return (excludedKeys, excludedMemoryIDs, titles)
    }

    private func buildAmbientSignals(now: Date, timeZone: TimeZone) -> [SongAmbientSignal] {
        var signals = holidays.signals(on: now, timeZone: timeZone)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: now)
        if hour >= 22 || hour < 5 {
            signals.append(SongAmbientSignal(key: "time.late-night", description: "现在已经是深夜了"))
        } else if hour >= 6 && hour < 9 {
            signals.append(SongAmbientSignal(key: "time.early-morning", description: "现在是清晨"))
        }
        return signals
    }

    private func extractForbiddenFragments(from transcript: String?) -> [String] {
        guard let transcript, !transcript.isEmpty else { return [] }
        var result: [String] = []
        var seen = Set<String>()

        func appendFragment(_ raw: String) {
            let cleaned = raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
            guard cleaned.count >= 2, cleaned.count <= 12 else { return }
            if seen.insert(cleaned).inserted {
                result.append(cleaned)
            }
        }

        // 1) 《...》 书名号内的歌名
        var searchStart = transcript.startIndex
        while let open = transcript[searchStart...].firstIndex(of: "《"),
              let close = transcript[transcript.index(after: open)...].firstIndex(of: "》") {
            let inner = String(transcript[transcript.index(after: open)..<close])
            appendFragment(inner)
            searchStart = transcript.index(after: close)
        }

        // 2) "来一首" / "唱一首" / "唱首" / "唱" 后紧跟的 2–12 字专名片段（排除常见通用描述）
        let genericPrefixes = ["歌", "首歌", "个歌", "关于", "加油", "开心", "放松", "哄我", "温柔", "轻快", "原创", "新的", "一首"]
        let triggers = ["来一首", "唱一首", "唱首", "唱"]
        for trigger in triggers {
            var cursor = transcript.startIndex
            while let range = transcript.range(of: trigger, range: cursor..<transcript.endIndex) {
                cursor = range.upperBound
                let tail = String(transcript[range.upperBound...])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !tail.isEmpty, !tail.hasPrefix("《") else { continue }
                let segment = tail.prefix { ch in
                    !"，。！？、,.!? \n\t的吧呀呢嘛啊吗".contains(ch)
                }
                let candidate = String(segment)
                if candidate.count >= 2,
                   candidate.count <= 12,
                   !genericPrefixes.contains(where: { candidate.hasPrefix($0) }) {
                    appendFragment(candidate)
                }
            }
        }

        return result
    }

    private func clampIndex(_ raw: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let mod = raw % count
        return mod >= 0 ? mod : mod + count
    }
}
