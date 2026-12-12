import Foundation
import MMCore

public struct TextLLMSongComposer: SongComposer, Sendable {
    public static let promptVersion = "song-compose-v1"

    /// 单源创作 system prompt（已按 R1 豆包音乐 v5.0 决议将“清唱短歌”调整为“原创短歌”）。
    public static let systemPrompt: String = """
    你是小瓜（呆萌俏皮的桌面小伙伴），为用户即兴写一首原创短歌；只用普通话中文。
    要求：
    1. 只写全新的原创歌词；禁止复现、改写或拼贴任何现有歌曲的歌词、歌名或标志性旋律描述；用户提到的歌名只能作为“感觉”参考。
    2. 必须采用简报给出的 requiredSource 作为选题来源；themeSource 必须原样填写该值。
    3. 简报有可织入细节时，歌词至少自然地用上一个具体细节；不得编造简报中没有的用户经历。
    4. 歌词 4 到 8 句，每句去标点后不超过 14 个汉字，押韵或节奏整齐，口语、温暖、有画面感；title、lyrics、introLine、reasonLine 四个字段必须全部使用纯中文（仅允许汉字、阿拉伯数字与常见标点），严禁出现任何英文字母、拼音、外文、emoji、颜文字、括号动作描写或尖括号/方括号标签；若简报细节或记忆含英文词（如英文名、缩写、项目名），必须自然改写或意译为纯中文，严禁照抄英文字母。
    5. title 不超过 12 字；styleHint 不超过 20 字（如“轻快童谣”“温柔慢唱”）。
    6. introLine：唱前说的一句话，点出这首歌为你而写、里面藏了什么细节，不超过 40 字。
    7. reasonLine：用小瓜第一人称写作曲缘由，不超过 60 字（如“你那天说要去比赛，我想给你打打气”）。
    8. themeKey 使用小写点分格式（如 event.badminton-match）；若选中的候选带有【标准主题键】，themeKey 必须原样填写该标准主题键；且非 explicit 来源不得命中最近唱过的排除主题，也不要写与最近已唱歌曲题材雷同的歌词。
    9. usedMemoryIDs 只能填写简报中提供的记忆 UUID 字符串，未引用填 []。
    10. 严格输出符合 JSON Schema 的 JSON，不要输出 Markdown 代码块或额外解释。
    """

    public static func responseSchema() -> TextLLMJSONSchema {
        let schemaObject: [String: Any] = [
            "type": "object",
            "properties": [
                "title": ["type": "string", "minLength": 1, "maxLength": 12],
                "lyrics": [
                    "type": "array",
                    "minItems": 4,
                    "maxItems": 8,
                    "items": ["type": "string", "minLength": 1],
                ],
                "songEmotion": [
                    "type": "string",
                    "enum": EmotionTag.allCases.map(\.rawValue),
                ],
                "tempo": [
                    "type": "string",
                    "enum": SongTempo.allCases.map(\.rawValue),
                ],
                "styleHint": ["type": "string", "minLength": 1, "maxLength": 20],
                "introLine": ["type": "string", "minLength": 1, "maxLength": 40],
                "reasonLine": ["type": "string", "minLength": 1, "maxLength": 60],
                "themeSource": [
                    "type": "string",
                    "enum": SongThemeSource.allCases.map(\.rawValue),
                ],
                "themeKey": ["type": "string", "minLength": 1],
                "usedMemoryIDs": [
                    "type": "array",
                    "items": ["type": "string"],
                ],
            ],
            "required": [
                "title",
                "lyrics",
                "songEmotion",
                "tempo",
                "styleHint",
                "introLine",
                "reasonLine",
                "themeSource",
                "themeKey",
                "usedMemoryIDs",
            ],
            "additionalProperties": false,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: schemaObject, options: [.sortedKeys])) ?? Data()
        return TextLLMJSONSchema(name: "song_draft", strict: true, schemaJSONData: data)
    }

    public static func renderUserPrompt(
        brief: SongBrief,
        context: SongCompositionContext,
        retryViolations: [SongDraftViolation]? = nil,
        retryDetail: String? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("【必须采用的选题来源】\(brief.requiredSource.rawValue)")

        lines.append("【选题候选（按优先级）】")
        for (idx, candidate) in brief.candidates.enumerated() {
            var metaParts: [String] = []
            if let key = candidate.themeKey, !key.isEmpty {
                metaParts.append("标准主题键：\(key)")
            }
            if !candidate.memoryItemIDs.isEmpty {
                let ids = candidate.memoryItemIDs.map(\.uuidString).joined(separator: ", ")
                metaParts.append("可引用记忆：\(ids)")
            }
            let suffix = metaParts.isEmpty ? "" : "（\(metaParts.joined(separator: "；"))）"
            lines.append("\(idx + 1). [\(candidate.source.rawValue)] \(candidate.summary)\(suffix)")
        }

        let moodText = brief.moodDirection?.direction ?? "无"
        lines.append("【用户此刻的心情与歌曲方向】\(moodText)")

        lines.append("【可以织入的细节】")
        if brief.detailPool.isEmpty {
            lines.append("- 无")
        } else {
            for detail in brief.detailPool {
                lines.append("- \(detail)")
            }
        }

        let excludedText = brief.excludedThemeKeys.isEmpty
            ? "无"
            : brief.excludedThemeKeys.sorted().joined(separator: ", ")
        lines.append("【最近唱过、这次不要重复的主题】\(excludedText)")
        if !brief.recentSongTitles.isEmpty {
            lines.append("【最近唱过的歌名（请换全新题材与画面，避免内容雷同）】\(brief.recentSongTitles.joined(separator: "、"))")
        }

        let forbiddenText = brief.forbiddenFragments.isEmpty
            ? "无"
            : brief.forbiddenFragments.joined(separator: ", ")
        lines.append("【不得出现的文本】\(forbiddenText)")

        let envText = formatEnvironment(now: context.now, timeZone: context.timeZone, ambient: brief.ambient)
        lines.append("【环境】\(envText)")

        if let retryViolations {
            let summary = retryViolations.isEmpty
                ? "JSON 格式不合法，请严格输出纯 JSON"
                : retryViolations.map(Self.describeViolation).joined(separator: "；")
            if let retryDetail, !retryDetail.isEmpty {
                lines.append("【上次输出不合规，请修正】\(summary)（\(retryDetail)）")
            } else {
                lines.append("【上次输出不合规，请修正】\(summary)")
            }
        }

        return lines.joined(separator: "\n")
    }

    private let provider: any TextLLMProvider
    private let validator: SongDraftValidator
    private let clock: any MMCore.Clock

    public init(
        provider: any TextLLMProvider,
        validator: SongDraftValidator = .init(),
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.provider = provider
        self.validator = validator
        self.clock = clock
    }

    public func compose(
        _ brief: SongBrief,
        context: SongCompositionContext,
        timeout: Duration = .seconds(20)
    ) async throws -> SongDraft {
        try Task.checkCancellation()

        let totalSeconds = Self.seconds(from: timeout)
        guard timeout > .zero, totalSeconds.isFinite else {
            throw SongCompositionError.timedOut
        }

        let deadline = clock.now.addingTimeInterval(totalSeconds)
        let schema = Self.responseSchema()
        var retryViolations: [SongDraftViolation]? = nil
        var retryDetail: String? = nil

        for attempt in 0..<2 {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSince(clock.now)
            guard remaining > 0 else {
                throw SongCompositionError.timedOut
            }
            let attemptTimeout = Self.duration(from: remaining)
            let userPrompt = Self.renderUserPrompt(
                brief: brief,
                context: context,
                retryViolations: retryViolations,
                retryDetail: retryDetail
            )

            let rawData: Data
            do {
                rawData = try await provider.completeJSON(
                    system: Self.systemPrompt,
                    user: userPrompt,
                    responseSchema: schema,
                    timeout: attemptTimeout
                )
            } catch is CancellationError {
                throw SongCompositionError.cancelled
            } catch let error as TextLLMError {
                switch error {
                case .timedOut:
                    throw SongCompositionError.timedOut
                case .unavailable:
                    throw SongCompositionError.unavailable
                case .invalidResponse:
                    if attempt == 0 {
                        retryViolations = []
                        retryDetail = nil
                        continue
                    }
                    throw SongCompositionError.invalidResponse
                }
            } catch {
                throw SongCompositionError.unavailable
            }

            guard let draft = Self.decodeDraft(from: rawData) else {
                if attempt == 0 {
                    retryViolations = []
                    retryDetail = nil
                    continue
                }
                throw SongCompositionError.invalidResponse
            }

            let violations = validator.validate(draft, against: brief)
            if violations.isEmpty {
                return draft
            }
            if attempt == 0 {
                retryViolations = violations
                retryDetail = Self.buildRetryDetail(for: draft, violations: violations)
                continue
            }
            throw SongCompositionError.validationFailed(violations)
        }

        throw SongCompositionError.invalidResponse
    }

    // MARK: - Decoding & Helpers

    private struct RawSongDraftDTO: Decodable {
        let title: String
        let lyrics: [String]
        let songEmotion: String
        let tempo: String
        let styleHint: String
        let introLine: String
        let reasonLine: String
        let themeSource: String
        let themeKey: String
        let usedMemoryIDs: [String]
    }

    private static func decodeDraft(from data: Data) -> SongDraft? {
        guard let dto = try? JSONDecoder().decode(RawSongDraftDTO.self, from: data),
              let emotion = EmotionTag(rawValue: dto.songEmotion),
              let tempo = SongTempo(rawValue: dto.tempo),
              let source = SongThemeSource(rawValue: dto.themeSource)
        else {
            return nil
        }
        var uuids: [UUID] = []
        for rawID in dto.usedMemoryIDs {
            guard let id = UUID(uuidString: rawID) else {
                return nil
            }
            uuids.append(id)
        }
        return SongDraft(
            title: dto.title,
            lyrics: dto.lyrics,
            songEmotion: emotion,
            tempo: tempo,
            styleHint: dto.styleHint,
            introLine: dto.introLine,
            reasonLine: dto.reasonLine,
            themeSource: source,
            themeKey: dto.themeKey,
            usedMemoryIDs: uuids
        )
    }

    private static func describeViolation(_ violation: SongDraftViolation) -> String {
        switch violation {
        case .emptyField:
            return "emptyField（所有必填字段和每句歌词都不能为空）"
        case .lineCount:
            return "lineCount（歌词必须为 4 到 8 句）"
        case .lineLength:
            return "lineLength（每句歌词去标点后不能超过 14 个汉字）"
        case .titleLength:
            return "titleLength（title 不能超过 12 字）"
        case .introLength:
            return "introLength（introLine 不能超过 40 字）"
        case .reasonLength:
            return "reasonLength（reasonLine 不能超过 60 字）"
        case .nonChinese:
            return "nonChinese（title/lyrics/introLine/reasonLine 四个字段均不得含任何英文字母或外文，记忆中的英文词必须改写或意译为纯中文）"
        case .emojiOrKaomoji:
            return "emojiOrKaomoji（不得包含 emoji 或颜文字）"
        case .tagLike:
            return "tagLike（不得包含 < > [ ] # 等标签符号）"
        case .stageDirection:
            return "stageDirection（不得包含中英文括号或动作描写）"
        case .unknownMemoryID:
            return "unknownMemoryID（usedMemoryIDs 只能填简报提供的记忆 UUID，未引用填 []）"
        case .wrongThemeSource:
            return "wrongThemeSource（themeSource 必须原样填写 requiredSource）"
        case .excludedTheme:
            return "excludedTheme（themeKey 命中了最近唱过的排除主题，请换全新主题和 themeKey）"
        case .forbiddenFragment:
            return "forbiddenFragment（title 与 lyrics 不得出现禁止文本）"
        case .sensitiveContent:
            return "sensitiveContent（不得出现敏感内容）"
        }
    }

    private static func buildRetryDetail(for draft: SongDraft, violations: [SongDraftViolation]) -> String? {
        guard violations.contains(.nonChinese) else { return nil }
        var offendingFields: [String] = []
        if containsNonChineseLetters(draft.title) { offendingFields.append("title") }
        if draft.lyrics.contains(where: containsNonChineseLetters) { offendingFields.append("lyrics") }
        if containsNonChineseLetters(draft.introLine) { offendingFields.append("introLine") }
        if containsNonChineseLetters(draft.reasonLine) { offendingFields.append("reasonLine") }
        guard !offendingFields.isEmpty else { return nil }
        return "本次含英文/外文的字段：\(offendingFields.joined(separator: "、"))，请全部改写为纯中文"
    }

    private static func containsNonChineseLetters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            if (0x30...0x39).contains(scalar.value) { continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if CharacterSet.punctuationCharacters.contains(scalar) { continue }
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                continue
            }
            if CharacterSet.letters.contains(scalar) {
                return true
            }
        }
        return false
    }

    private static func formatEnvironment(now: Date, timeZone: TimeZone, ambient: [SongAmbientSignal]) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        var parts = [formatter.string(from: now)]
        for signal in ambient {
            parts.append(signal.description)
        }
        return parts.joined(separator: "；")
    }

    private static func seconds(from duration: Duration) -> TimeInterval {
        let c = duration.components
        return TimeInterval(c.seconds) + TimeInterval(c.attoseconds) / 1e18
    }

    private static func duration(from seconds: TimeInterval) -> Duration {
        let clamped = max(0.001, seconds)
        let whole = Int64(clamped)
        let nanos = Int64(((clamped - Double(whole)) * 1_000_000_000.0).rounded())
        return .seconds(whole) + .nanoseconds(nanos)
    }
}

/// 测试用可控假创作器。
public struct FakeSongComposer: SongComposer, Sendable {
    private let handler: @Sendable (SongBrief, SongCompositionContext, Duration) async throws -> SongDraft

    public init(handler: @escaping @Sendable (SongBrief, SongCompositionContext, Duration) async throws -> SongDraft) {
        self.handler = handler
    }

    public func compose(_ brief: SongBrief, context: SongCompositionContext, timeout: Duration) async throws -> SongDraft {
        try await handler(brief, context, timeout)
    }
}
