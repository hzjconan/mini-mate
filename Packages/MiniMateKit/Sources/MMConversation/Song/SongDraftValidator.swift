import Foundation
import MMCore

/// 纯逻辑歌曲草稿校验器（覆盖 contracts/song-composition.md 全部 15 类违规）。
public struct SongDraftValidator: Sendable {
    public let filter: SensitiveTopicFilter

    public init(filter: SensitiveTopicFilter = .init()) {
        self.filter = filter
    }

    public func validate(_ draft: SongDraft, against brief: SongBrief) -> [SongDraftViolation] {
        var violations: [SongDraftViolation] = []
        func record(_ v: SongDraftViolation) {
            if !violations.contains(v) {
                violations.append(v)
            }
        }

        // 1. emptyField
        let requiredStrings = [draft.title, draft.styleHint, draft.introLine, draft.reasonLine, draft.themeKey]
        if requiredStrings.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            || draft.lyrics.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            record(.emptyField)
        }

        // 2. lineCount (4...8)
        if !(4...8).contains(draft.lyrics.count) {
            record(.lineCount)
        }

        // 3. lineLength (去标点后汉字数 > 14)
        for line in draft.lyrics {
            let cjkCount = line.filter(ExplicitThemeDetector.isCJK).count
            if cjkCount > 14 {
                record(.lineLength)
                break
            }
        }

        // 4. title / intro / reason length
        if draft.title.count > 12 {
            record(.titleLength)
        }
        if draft.introLine.count > 40 {
            record(.introLength)
        }
        if draft.reasonLine.count > 60 {
            record(.reasonLength)
        }

        // 5. Text content checks across title, lyrics, introLine, reasonLine
        let proseFields = [draft.title, draft.introLine, draft.reasonLine] + draft.lyrics
        for text in proseFields {
            if containsTagLike(text) {
                record(.tagLike)
            }
            if containsStageDirection(text) {
                record(.stageDirection)
            }
            if containsEmojiOrKaomoji(text) {
                record(.emojiOrKaomoji)
            }
            if containsNonChineseLetters(text) {
                record(.nonChinese)
            }
        }

        // 6. unknownMemoryID
        if draft.usedMemoryIDs.contains(where: { !brief.allowedMemoryIDs.contains($0) }) {
            record(.unknownMemoryID)
        }

        // 7. wrongThemeSource
        if draft.themeSource != brief.requiredSource {
            record(.wrongThemeSource)
        }

        // 8. excludedTheme (non-explicit only)
        let normalizedThemeKey = draft.themeKey.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if brief.requiredSource != .explicit && brief.excludedThemeKeys.contains(normalizedThemeKey) {
            record(.excludedTheme)
        }

        // 9. forbiddenFragment (title + lyrics)
        let songTexts = [draft.title] + draft.lyrics
        for fragment in brief.forbiddenFragments where fragment.count >= 2 {
            if songTexts.contains(where: { $0.contains(fragment) }) {
                record(.forbiddenFragment)
                break
            }
        }

        // 10. sensitiveContent (SF-5: non-explicit only)
        if brief.requiredSource != .explicit {
            if proseFields.contains(where: { filter.isSensitive(text: $0) }) {
                record(.sensitiveContent)
            }
        }

        return violations
    }

    // MARK: - Character Predicates

    private func containsTagLike(_ text: String) -> Bool {
        text.contains("<") || text.contains(">") || text.contains("[") || text.contains("]") || text.contains("#")
    }

    private func containsStageDirection(_ text: String) -> Bool {
        text.contains("（") || text.contains("）") || text.contains("(") || text.contains(")")
    }

    private func containsEmojiOrKaomoji(_ text: String) -> Bool {
        let kaomojiChars: Set<Character> = [
            "^", "_", "≧", "≦", "▽", "∀", "ω", "╯", "╰", "╮", "╭",
            "ノ", "ヾ", "☆", "★", "♪", "♫", "♡", "♥", "✿", "ಥ", "╥",
        ]
        for ch in text {
            if kaomojiChars.contains(ch) { return true }
            for scalar in ch.unicodeScalars {
                if scalar.properties.isEmojiPresentation || scalar.value >= 0x1F300 {
                    return true
                }
            }
        }
        return false
    }

    private func containsNonChineseLetters(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            // Allow ASCII digits, whitespace, and punctuation/symbols
            if (0x30...0x39).contains(scalar.value) { continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) { continue }
            if CharacterSet.punctuationCharacters.contains(scalar) { continue }
            // Allow CJK Unified Ideographs + Extension A
            if (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value) {
                continue
            }
            // Reject Latin letters or any other script letters (Hiragana, Katakana, Hangul, Cyrillic, etc.)
            if CharacterSet.letters.contains(scalar) {
                return true
            }
        }
        return false
    }
}
