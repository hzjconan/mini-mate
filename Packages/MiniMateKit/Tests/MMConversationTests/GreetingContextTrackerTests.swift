import Testing
@testable import MMConversation

@Suite("GreetingContextTracker 上下文 note 生命周期")
struct GreetingContextTrackerTests {
    private func script(index: Int = 0) -> GreetingScript {
        GreetingPlanner().makeScript(selectionIndex: index)
    }

    @Test("未 begin 时 suffix 为 nil")
    func emptyByDefault() {
        #expect(GreetingContextTracker().instructionsSuffix() == nil)
    }

    @Test("begin 后 suffix 含三句固定脚本与问题 ID，且不含用户文本")
    func suffixContainsScriptAndQuestionID() {
        var tracker = GreetingContextTracker()
        let script = script(index: 2)
        tracker.begin(script: script)
        let suffix = tracker.instructionsSuffix()
        #expect(suffix != nil)
        for line in script.lines {
            #expect(suffix?.contains(line.text) == true)
        }
        #expect(suffix?.contains(script.questionID) == true)
        #expect(suffix?.contains("用户语音") == false)
        #expect(suffix?.contains("转写") == false)
    }

    @Test("suffix 明确肯定短答必须直接承接末尾提议，避免只泛泛确认")
    func suffixDirectsAffirmativeFollowup() {
        var tracker = GreetingContextTracker()
        tracker.begin(script: script(index: 0))
        let suffix = tracker.instructionsSuffix()
        #expect(suffix?.contains("“好的”") == true)
        #expect(suffix?.contains("直接顺着该问题继续互动") == true)
        #expect(suffix?.contains("不要只泛泛确认") == true)
        #expect(suffix?.contains("知道啦") == true)
        #expect(suffix?.contains("如果末尾问题是在提议讲笑话、讲故事或编内容") == true)
        #expect(suffix?.contains("视同用户明确要求该内容") == true)
        #expect(suffix?.contains("必须一次性完整讲完") == true)
        #expect(suffix?.contains("不受日常闲聊 1–3 句限制") == true)
        #expect(suffix?.contains("表示否定") == true)
    }

    @Test("discard 后 suffix 清空")
    func discardClearsSuffix() {
        var tracker = GreetingContextTracker()
        tracker.begin(script: script())
        tracker.discardActiveNote()
        #expect(tracker.activeNote == nil)
        #expect(tracker.instructionsSuffix() == nil)
    }

    @Test("completeFirstFollowupTurn 后 suffix 清空")
    func completeClearsSuffix() {
        var tracker = GreetingContextTracker()
        tracker.begin(script: script())
        tracker.completeFirstFollowupTurn()
        #expect(tracker.activeNote == nil)
        #expect(tracker.instructionsSuffix() == nil)
    }

    @Test("重复 begin 覆盖旧 note")
    func repeatedBeginOverwrites() {
        var tracker = GreetingContextTracker()
        let first = script(index: 0)
        let second = script(index: 1)
        tracker.begin(script: first)
        tracker.begin(script: second)
        #expect(tracker.activeNote?.questionID == second.questionID)
        #expect(tracker.instructionsSuffix()?.contains(second.plainText) == true)
        #expect(tracker.instructionsSuffix()?.contains(first.questionID) == false)
    }
}
