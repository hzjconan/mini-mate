import Foundation
import Testing
@testable import MMConversation

@Suite("011 ScriptedContextTracker 生命周期")
struct ScriptedContextTrackerTests {
    private func greetingScript(index: Int = 0) -> GreetingScript {
        GreetingPlanner().makeScript(selectionIndex: index)
    }

    private func songNote(
        title: String = "晚风里的橘子糖",
        lyrics: String = "晚风轻轻吹过窗台，橘子糖在口袋里发亮",
        reason: String = "听你说今天下班有点累，想给你唱首轻快的歌",
        origin: SongPerformanceOrigin = .newSong
    ) -> SongContextNote {
        SongContextNote(
            songID: UUID(),
            title: title,
            lyricsPlainText: lyrics,
            reasonLine: reason,
            origin: origin
        )
    }

    @Test("初始状态无活跃 note，suffix 为 nil")
    func emptyByDefault() {
        let tracker = ScriptedContextTracker()
        #expect(tracker.activeNote == nil)
        #expect(!tracker.isGreetingActive)
        #expect(!tracker.isSongActive)
        #expect(tracker.instructionsSuffix() == nil)
    }

    @Test("begin song 后生成符合 CX-S2 模板的 suffix 且标记 isSongActive")
    func songNoteSuffixMatchesCXS2Template() {
        var tracker = ScriptedContextTracker()
        let note = songNote()
        tracker.begin(songNote: note)

        #expect(tracker.activeNote == .song(note))
        #expect(tracker.isSongActive)
        #expect(!tracker.isGreetingActive)
        let suffix = tracker.instructionsSuffix()
        #expect(suffix == note.instructionsSuffix())
        #expect(suffix?.contains("【刚刚唱过的歌】") == true)
        #expect(suffix?.contains("《\(note.title)》") == true)
        #expect(suffix?.contains(note.lyricsPlainText) == true)
        #expect(suffix?.contains(note.reasonLine) == true)
        #expect(suffix?.contains("<cmd:singAgain>") == true)
    }

    @Test("begin greeting 与 begin song 互斥覆盖，仅保留最新一条")
    func greetingAndSongOverwriteEachOther() {
        var tracker = ScriptedContextTracker()
        let greeting = greetingScript(index: 1)
        let song = songNote(title: "星光小步舞")

        tracker.begin(script: greeting)
        #expect(tracker.isGreetingActive)
        #expect(!tracker.isSongActive)
        #expect(tracker.instructionsSuffix()?.contains("【固定问候上下文】") == true)

        tracker.begin(songNote: song)
        #expect(!tracker.isGreetingActive)
        #expect(tracker.isSongActive)
        #expect(tracker.instructionsSuffix()?.contains("【刚刚唱过的歌】") == true)
        #expect(tracker.instructionsSuffix()?.contains("《星光小步舞》") == true)
        #expect(tracker.instructionsSuffix()?.contains("【固定问候上下文】") == false)

        let secondGreeting = greetingScript(index: 3)
        tracker.begin(script: secondGreeting)
        #expect(tracker.isGreetingActive)
        #expect(!tracker.isSongActive)
        #expect(tracker.instructionsSuffix()?.contains(secondGreeting.questionID) == true)
        #expect(tracker.instructionsSuffix()?.contains("星光小步舞") == false)
    }

    @Test("discardActiveNote 清空歌曲 note（CX-S3 未播前中止丢弃）")
    func discardClearsSongNote() {
        var tracker = ScriptedContextTracker()
        tracker.begin(songNote: songNote())
        tracker.discardActiveNote()

        #expect(tracker.activeNote == nil)
        #expect(!tracker.isSongActive)
        #expect(tracker.instructionsSuffix() == nil)
    }

    @Test("completeFirstFollowupTurn 对问候 1 轮清空，对歌曲保留多轮追问后清空")
    func completeFirstFollowupTurnRetainsSongForMultipleTurnsAndClearsGreetingAfterOne() {
        var tracker = ScriptedContextTracker()

        tracker.begin(script: greetingScript(index: 0))
        #expect(tracker.remainingFollowupTurns == ScriptedContextTracker.defaultGreetingFollowupTurnLimit)
        tracker.completeFirstFollowupTurn()
        #expect(tracker.activeNote == nil)
        #expect(!tracker.isGreetingActive)

        tracker.begin(songNote: songNote())
        #expect(tracker.remainingFollowupTurns == ScriptedContextTracker.defaultSongFollowupTurnLimit)
        for turn in 1..<ScriptedContextTracker.defaultSongFollowupTurnLimit {
            tracker.completeFirstFollowupTurn()
            #expect(tracker.isSongActive, "第 \(turn) 轮追问后歌曲上下文应保持活跃")
            #expect(tracker.instructionsSuffix()?.contains("【刚刚唱过的歌】") == true)
        }
        tracker.completeFirstFollowupTurn()
        #expect(tracker.activeNote == nil)
        #expect(!tracker.isSongActive)
        #expect(tracker.instructionsSuffix() == nil)
    }
}
