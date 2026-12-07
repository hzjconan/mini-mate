import Testing
import MMCore
@testable import MMConversation

@Suite("GreetingPlanner 固定脚本与随机问题")
struct GreetingPlannerTests {
    @Test("GS-1/GS-2/GS-3/GS-5 默认问题池、三句固定结构、情绪动作与版本")
    func fixedScriptStructure() {
        #expect(GreetingQuestion.defaultBank.count == 5)
        #expect(GreetingQuestion.defaultBank.map(\.id) == [
            "question.joke", "question.chat", "question.today", "question.riddle", "question.mood"
        ])
        #expect(GreetingQuestion.defaultBank.map(\.text) == [
            "我讲个笑话给你听，好不好呀？",
            "我们要不要先随便聊一会儿呀？",
            "你愿意跟我说说，今天过得怎么样吗？",
            "我出个脑筋急转弯给你猜，要不要呀？",
            "要不要猜猜，我现在是什么心情呀？"
        ])

        let script = GreetingPlanner().makeScript(selectionIndex: 0)
        #expect(script.catalogVersion == 1)
        #expect(script.lines.count == 3)
        #expect(script.lines[0].text == "你好呀，我是小瓜。")
        #expect(script.lines[0].emotion == .happy)
        #expect(script.lines[0].actions == [SentenceAction(action: .wave, charOffset: 0)])
        #expect(script.lines[1].text == "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。")
        #expect(script.lines[1].emotion == .gentle)
        #expect(script.lines[1].actions.isEmpty)
        #expect(script.lines[2].text == GreetingQuestion.defaultBank[0].text)
        #expect(script.lines[2].emotion == .playful)
        #expect(script.lines[2].actions.isEmpty)
        #expect(script.questionID == "question.joke")
    }

    @Test("GS-4 plainText 为三句单空格拼接且不含标签尖括号")
    func plainTextContract() {
        let script = GreetingPlanner().makeScript(selectionIndex: 1)
        #expect(script.plainText == script.lines.map(\.text).joined(separator: " "))
        #expect(!script.plainText.contains("<"))
        #expect(!script.plainText.contains(">"))
        #expect(script.lines.allSatisfy { !$0.text.isEmpty })
    }

    @Test("GP-1 无 last 时合法 selectionIndex 精确按原 bank 索引选择")
    func directSelectionWithoutLast() {
        let planner = GreetingPlanner()
        for index in GreetingQuestion.defaultBank.indices {
            let script = planner.makeScript(selectionIndex: index)
            #expect(script.questionID == GreetingQuestion.defaultBank[index].id)
            #expect(script.lines[2].text == GreetingQuestion.defaultBank[index].text)
        }
    }

    @Test("GP-2 排除 last 后按原顺序候选精确选择")
    func excludesLastAndPreservesOrder() {
        let planner = GreetingPlanner()
        let last = "question.chat"
        let expectedCandidates = GreetingQuestion.defaultBank.filter { $0.id != last }
        for index in expectedCandidates.indices {
            let script = planner.makeScript(lastQuestionID: last, selectionIndex: index)
            #expect(script.questionID == expectedCandidates[index].id)
            #expect(script.questionID != last)
        }
    }

    @Test("GP-3 单问题 bank 允许重复唯一问题")
    func singleQuestionMayRepeat() {
        let planner = GreetingPlanner(questionBank: [GreetingQuestion(id: "only", text: "唯一问题？")])
        let script = planner.makeScript(lastQuestionID: "only", selectionIndex: 0)
        #expect(script.questionID == "only")
    }

    @Test("GP-4 注入合法 selectionIndex 序列输出 deterministic")
    func deterministicInjectedSequence() {
        let planner = GreetingPlanner()
        let scripts = [0, 2, 4].map { planner.makeScript(selectionIndex: $0) }
        #expect(scripts.map(\.questionID) == ["question.joke", "question.today", "question.mood"])
    }

    @Test("GP-5 未注入 selectionIndex 时结果来自 bank 且不等于有效 last")
    func randomSelectionStillExcludesLast() {
        let planner = GreetingPlanner()
        for _ in 0..<10 {
            let script = planner.makeScript(lastQuestionID: "question.joke")
            #expect(GreetingQuestion.defaultBank.contains { $0.id == script.questionID })
            #expect(script.questionID != "question.joke")
        }
    }

    @Test("GP-7 跨启动恢复 lastQuestionID 时连续两次问题不同")
    func restoredLastQuestionIsNotRepeated() {
        let planner = GreetingPlanner()
        let first = planner.makeScript(selectionIndex: 0)
        let second = planner.makeScript(lastQuestionID: first.questionID, selectionIndex: 0)
        #expect(second.questionID != first.questionID)
    }

    @Test("US3 定向构造 joke/today 精确出题且固定三句结构不回归")
    func forcedQuestionBuildsExactScript() throws {
        let planner = GreetingPlanner()
        for questionID in ["question.joke", "question.today"] {
            let question = try #require(GreetingQuestion.defaultBank.first { $0.id == questionID })
            let script = try #require(planner.makeScript(forcingQuestionID: questionID))
            #expect(script.catalogVersion == 1)
            #expect(script.questionID == questionID)
            #expect(script.lines.count == 3)
            #expect(script.lines[0].text == "你好呀，我是小瓜。")
            #expect(script.lines[0].emotion == .happy)
            #expect(script.lines[0].actions == [SentenceAction(action: .wave, charOffset: 0)])
            #expect(script.lines[1].text == "我住在这台手机里，最想做的事情就是陪你聊聊天，一起发发呆，也会留意你的心情。")
            #expect(script.lines[1].emotion == .gentle)
            #expect(script.lines[2].text == question.text)
            #expect(script.lines[2].emotion == .playful)
            #expect(script.plainText == script.lines.map(\.text).joined(separator: " "))
        }
    }

    @Test("US3 定向构造显式允许重复 last，普通随机排除语义不变")
    func forcedQuestionMayRepeatLastWhileRandomSelectionDoesNot() throws {
        let planner = GreetingPlanner()
        let forced = try #require(planner.makeScript(forcingQuestionID: "question.joke"))
        #expect(forced.questionID == "question.joke")
        let normal = planner.makeScript(lastQuestionID: "question.joke", selectionIndex: 0)
        #expect(normal.questionID != "question.joke")
    }

    @Test("US3 非法或空定向 ID 返回 nil")
    func invalidForcedQuestionReturnsNil() {
        let planner = GreetingPlanner()
        #expect(planner.makeScript(forcingQuestionID: "question.unknown") == nil)
        #expect(planner.makeScript(forcingQuestionID: "") == nil)
    }
}
