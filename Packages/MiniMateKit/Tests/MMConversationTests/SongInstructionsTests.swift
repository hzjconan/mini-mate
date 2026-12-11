import Foundation
import Testing
@testable import MMCore
@testable import MMConversation

@Suite("011 唱歌指令与固定文案快照（SongInstructions）")
struct SongInstructionsTests {
    @Test("CMD-1~CMD-4 SongInstructions.text 关键契约快照")
    func songInstructionsSnapshot() {
        let text = SongInstructions.text
        #expect(text.contains("<cmd:sing>"))
        #expect(text.contains("<cmd:singAgain>"))
        #expect(text.contains("不要自己把歌词说出来"))
        #expect(text.contains("绝对不要插入"))
        #expect(text.contains("只会唱自己写的歌"))
    }

    @Test("SN 三条固定说明文案与情绪映射")
    func songNoticeSpokenTextAndEmotion() {
        #expect(SongNotice.compositionFailed.spokenText == "哎呀，这首歌我还没写好，下次一定唱给你听。")
        #expect(SongNotice.compositionFailed.emotion == .playful)

        #expect(SongNotice.unavailable.spokenText == "我现在还唱不了歌呢，我们先聊聊天好不好？")
        #expect(SongNotice.unavailable.emotion == .gentle)

        #expect(SongNotice.songBookEmpty.spokenText == "我还没给你唱过歌呢，要不要我现在写一首？")
        #expect(SongNotice.songBookEmpty.emotion == .playful)
    }

    @Test("CX-S2 SongContextNote.instructionsSuffix() 模板拼接")
    func songContextNoteInstructionsSuffix() {
        let note = SongContextNote(
            songID: UUID(),
            title: "球场小风",
            lyricsPlainText: "清早球场风轻轻吹过，小瓜在桌边为你拍拍手",
            reasonLine: "听说你周末要去打羽毛球比赛，我想给你打打气",
            origin: .newSong
        )

        let expected = "【刚刚唱过的歌】小瓜刚刚给用户唱了一首自己写的原创歌《球场小风》，歌词是：“清早球场风轻轻吹过，小瓜在桌边为你拍拍手”。写这首歌的原因：听说你周末要去打羽毛球比赛，我想给你打打气。如果用户接着夸奖、追问歌名、歌词或为什么写这首歌，请结合这首歌自然回应；用户要求再唱一遍时输出 <cmd:singAgain>。"
        #expect(note.instructionsSuffix() == expected)
    }
}
