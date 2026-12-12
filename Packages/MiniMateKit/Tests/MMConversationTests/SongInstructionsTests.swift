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

    @Test("CX-S2 SongContextNote.instructionsSuffix() 模板拼接（单行与多行逐句编号）")
    func songContextNoteInstructionsSuffix() {
        let singleLineNote = SongContextNote(
            songID: UUID(),
            title: "球场小风",
            lyricsPlainText: "清早球场风轻轻吹过，小瓜在桌边为你拍拍手",
            reasonLine: "听说你周末要去打羽毛球比赛，我想给你打打气",
            origin: .newSong
        )

        let singleSuffix = singleLineNote.instructionsSuffix()
        #expect(singleSuffix.contains("【刚刚唱过的歌】"))
        #expect(singleSuffix.contains("《球场小风》"))
        #expect(singleSuffix.contains("清早球场风轻轻吹过，小瓜在桌边为你拍拍手"))
        #expect(singleSuffix.contains("听说你周末要去打羽毛球比赛，我想给你打打气"))
        #expect(singleSuffix.contains("不会出现在上面的对话历史里"))
        #expect(singleSuffix.contains("不受第 7 条“不要自己把歌词说出来”限制"))
        #expect(singleSuffix.contains("<cmd:singAgain>"))

        let multiLineNote = SongContextNote(
            songID: UUID(),
            title: "极速光影午后",
            lyricsPlainText: "引擎声唤醒午后晴空\n方向盘握紧追风的梦\n弯道漂移闪过金色光芒\n冲过终点一起欢呼拍掌",
            reasonLine: "记得你喜欢赛车游戏，想给你唱首燃一点的歌",
            origin: .newSong
        )
        let multiSuffix = multiLineNote.instructionsSuffix()
        #expect(multiSuffix.contains("第1句：引擎声唤醒午后晴空"))
        #expect(multiSuffix.contains("第2句：方向盘握紧追风的梦"))
        #expect(multiSuffix.contains("第4句：冲过终点一起欢呼拍掌"))
    }
}
