import Foundation
import Testing
@testable import MMCore
@testable import MMConversation

@Suite("011 歌曲草稿校验器（SongDraftValidator）")
struct SongDraftValidatorTests {
    private let validator = SongDraftValidator()
    private let allowedID = UUID()

    private func makeBrief(
        requiredSource: SongThemeSource = .memory,
        excludedThemeKeys: Set<String> = ["event.recent"],
        forbiddenFragments: [String] = ["孤勇者"]
    ) -> SongBrief {
        SongBrief(
            requiredSource: requiredSource,
            candidates: [SongThemeCandidate(source: requiredSource, summary: "周末羽毛球比赛", memoryItemIDs: [allowedID])],
            moodDirection: nil,
            detailPool: ["周末羽毛球比赛"],
            allowedMemoryIDs: [allowedID],
            excludedThemeKeys: excludedThemeKeys,
            forbiddenFragments: forbiddenFragments
        )
    }

    private func makeValidDraft(
        themeSource: SongThemeSource = .memory,
        usedMemoryIDs: [UUID]? = nil
    ) -> SongDraft {
        SongDraft(
            title: "球场小风",
            lyrics: [
                "清早球场风轻轻吹过",
                "白色羽球在空中划弧线",
                "你握紧球拍眼里有光",
                "小瓜在桌边为你拍拍手",
            ],
            songEmotion: .happy,
            tempo: .lively,
            styleHint: "轻快童谣",
            introLine: "为你写了这首球场小风，藏着你周末的比赛呀",
            reasonLine: "听说你周末要去打羽毛球比赛，我想给你打打气",
            themeSource: themeSource,
            themeKey: "event.badminton-match",
            usedMemoryIDs: usedMemoryIDs ?? [allowedID]
        )
    }

    @Test("合规草稿零违规")
    func compliantDraftHasNoViolations() {
        let violations = validator.validate(makeValidDraft(), against: makeBrief())
        #expect(violations.isEmpty)
    }

    @Test("覆盖全部 15 类 SongDraftViolation")
    func allFifteenViolationCases() {
        let brief = makeBrief()

        // 1. emptyField
        var d1 = makeValidDraft()
        d1.title = "   "
        #expect(validator.validate(d1, against: brief).contains(.emptyField))

        // 2. lineCount (<4 和 >8)
        var d2a = makeValidDraft()
        d2a.lyrics = ["第一句歌词", "第二句歌词", "第三句歌词"]
        #expect(validator.validate(d2a, against: brief).contains(.lineCount))
        var d2b = makeValidDraft()
        d2b.lyrics = Array(repeating: "轻轻唱起温暖小歌", count: 9)
        #expect(validator.validate(d2b, against: brief).contains(.lineCount))

        // 3. lineLength (去标点超过 14 个汉字)
        var d3 = makeValidDraft()
        d3.lyrics[0] = "一二三四五六七八九十十一十二十三" // 16 字
        #expect(validator.validate(d3, against: brief).contains(.lineLength))

        // 4. titleLength (>12)
        var d4 = makeValidDraft()
        d4.title = "这是一首标题特别特别特别长的歌"
        #expect(validator.validate(d4, against: brief).contains(.titleLength))

        // 5. introLength (>40)
        var d5 = makeValidDraft()
        d5.introLine = String(repeating: "暖", count: 41)
        #expect(validator.validate(d5, against: brief).contains(.introLength))

        // 6. reasonLength (>60)
        var d6 = makeValidDraft()
        d6.reasonLine = String(repeating: "陪", count: 61)
        #expect(validator.validate(d6, against: brief).contains(.reasonLength))

        // 7. nonChinese (英文/日文)
        var d7 = makeValidDraft()
        d7.lyrics[1] = "今天一起说hello吧"
        #expect(validator.validate(d7, against: brief).contains(.nonChinese))

        // 8. emojiOrKaomoji
        var d8 = makeValidDraft()
        d8.lyrics[2] = "微风轻轻吹过🎵"
        #expect(validator.validate(d8, against: brief).contains(.emojiOrKaomoji))

        // 9. tagLike
        var d9 = makeValidDraft()
        d9.introLine = "<emo:happy>为你唱一首歌"
        #expect(validator.validate(d9, against: brief).contains(.tagLike))

        // 10. stageDirection
        var d10 = makeValidDraft()
        d10.lyrics[0] = "微风吹过（拍手）"
        #expect(validator.validate(d10, against: brief).contains(.stageDirection))

        // 11. unknownMemoryID
        var d11 = makeValidDraft()
        d11.usedMemoryIDs = [UUID()]
        #expect(validator.validate(d11, against: brief).contains(.unknownMemoryID))

        // 12. wrongThemeSource
        var d12 = makeValidDraft(themeSource: .preference)
        d12.usedMemoryIDs = []
        #expect(validator.validate(d12, against: brief).contains(.wrongThemeSource))

        // 13. excludedTheme (非 explicit 命中排除)
        var d13 = makeValidDraft()
        d13.themeKey = "event.recent"
        #expect(validator.validate(d13, against: brief).contains(.excludedTheme))

        // 14. forbiddenFragment (标题或歌词含禁止歌名)
        var d14 = makeValidDraft()
        d14.lyrics[3] = "像孤勇者一样向前走"
        #expect(validator.validate(d14, against: brief).contains(.forbiddenFragment))

        // 15. sensitiveContent (非 explicit 命中敏感词)
        var d15 = makeValidDraft()
        d15.lyrics[1] = "哪怕住院也要早日康复"
        #expect(validator.validate(d15, against: brief).contains(.sensitiveContent))
    }

    @Test("SF-4 / SF-5：explicit 来源放行敏感词与 excludedTheme")
    func explicitBypassesSensitiveAndExcludedChecks() {
        let explicitBrief = makeBrief(
            requiredSource: .explicit,
            excludedThemeKeys: ["explicit.breakup"],
            forbiddenFragments: []
        )
        var draft = makeValidDraft(themeSource: .explicit, usedMemoryIDs: [])
        draft.themeKey = "explicit.breakup"
        draft.lyrics[0] = "失恋之后风会吹散阴云"

        let violations = validator.validate(draft, against: explicitBrief)
        #expect(!violations.contains(.sensitiveContent))
        #expect(!violations.contains(.excludedTheme))
        #expect(violations.isEmpty)
    }
}
