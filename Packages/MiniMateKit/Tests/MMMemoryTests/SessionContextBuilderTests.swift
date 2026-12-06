import Foundation
import MMCore
import MMConversation
import Testing
@testable import MMMemory

let fixtureDate = Date(timeIntervalSince1970: 100)
func fixtureFact(_ key: String = "pet", content: String = "猫叫团子", date: Date = fixtureDate,
                 category: String = "relationship", obsolete: Bool = false, id: UUID = UUID()) -> MemoryFactSnapshot {
    MemoryFactSnapshot(id: id, category: category, key: key, content: content, sourceSessionID: UUID(),
                       createdAt: fixtureDate, lastConfirmedAt: date, isObsolete: obsolete)
}
func fixtureTurn(_ n: Int, text: String? = nil) -> RecordedTurn {
    RecordedTurn(id: UUID(), startedAt: fixtureDate, endedAt: fixtureDate, userText: text ?? "问\(n)",
                 userEmotion: "calm", assistantText: "答\(n)", assistantEmotions: [], wasInterrupted: false, answerLatencyMs: nil)
}
struct SessionContextBuilderTests {
    @Test func personaIsDiagnosticOnlyAndEmptySectionsAreAbsent() throws {
        let persona = try Persona.loadBundled().makeInstructions()
        let built = try SessionContextBuilder().build(personaInstructions: persona, facts: [], summaries: [], currentSessionID: nil, moodTrend: nil)
        print("Bundled persona local estimate: \(TokenEstimator().estimate(persona)) (reference 800; diagnostic only)")
        #expect(built.estimatedTokens[.persona] == TokenEstimator().estimate(persona))
        #expect(built.estimatedTokens.count == 5)
        #expect(built.extraInstructions == nil)
        let long = String(repeating: "人格", count: 1200)
        #expect(try SessionContextBuilder().build(personaInstructions: long, facts: [], summaries: [], currentSessionID: nil, moodTrend: nil).estimatedTokens[.persona] == TokenEstimator().estimate(long))
        #expect(throws: ContextBuildError.invalidBudget) {
            try SessionContextBuilder(budget: ContextBudget(persona: -1)).build(personaInstructions: "", facts: [], summaries: [], currentSessionID: nil, moodTrend: nil)
        }
    }
    @Test func factsHaveStableOrderAndWholeSectionBudget() throws {
        let a = fixtureFact("a", content: "甲", category: "profile"), b = fixtureFact("b", content: "乙", category: "event")
        let ignored = fixtureFact("old", obsolete: true)
        let builder = SessionContextBuilder()
        let x = try builder.build(personaInstructions: "p", facts: [b, ignored, a], summaries: [], currentSessionID: nil, moodTrend: nil)
        let y = try builder.build(personaInstructions: "p", facts: [a, b, ignored], summaries: [], currentSessionID: nil, moodTrend: nil)
        #expect(x == y)
        #expect(x.extraInstructions == "【关于用户你已经知道的事】\n- 甲\n- 乙\n\n使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。")
        let cost = try #require(x.estimatedTokens[.facts])
        for delta in [0, -1] {
            let r = try SessionContextBuilder(budget: ContextBudget(facts: cost + delta)).build(personaInstructions: "", facts: [a,b], summaries: [], currentSessionID: nil, moodTrend: nil)
            #expect(r.estimatedTokens[.facts]! <= cost + delta)
            #expect(r.droppedFactIDs == (delta == 0 ? [] : [b.id]))
        }
        let huge = fixtureFact(content: String(repeating: "长", count: 1000), date: fixtureDate.addingTimeInterval(1))
        let r = try builder.build(personaInstructions: "", facts: [huge,a], summaries: [], currentSessionID: nil, moodTrend: nil)
        #expect(r.droppedFactIDs == [huge.id])
        #expect(r.extraInstructions?.contains("- 甲") == true)
    }
    @Test func summariesSelectCurrentRollingAndTwoDistinctFinals() throws {
        let current = UUID(), one = UUID(), two = UUID(), three = UUID()
        func s(_ session: UUID, _ kind: String, _ text: String, _ time: Double) -> SummarySnapshot {
            SummarySnapshot(id: UUID(), sessionID: session, kind: kind, text: text, firstTurn: 1, lastTurn: 1, createdAt: Date(timeIntervalSince1970: time))
        }
        let summaries = [s(current,"rolling","当前",0),s(current,"final","不取当前final",100),s(one,"final","旧版",1),s(one,"final","会话一",4),s(two,"final","会话二",3),s(three,"final","不取第三",2),s(one,"unknown","未知",99)]
        let b = try SessionContextBuilder().build(personaInstructions: "", facts: [], summaries: summaries, currentSessionID: current, moodTrend: nil)
        #expect(b.extraInstructions?.hasPrefix("【最近的对话回顾】\n当前\n会话一\n会话二") == true)
        #expect(!b.extraInstructions!.contains("不取"))
        #expect(try SessionContextBuilder().build(personaInstructions: "", facts: [], summaries: summaries.reversed(), currentSessionID: current, moodTrend: nil) == b)
    }
    @Test func recentTurnsUseOnlyLastFourAndSkipOversizeWholeTurns() throws {
        let turns = (1...6).map { fixtureTurn($0, text: $0 == 6 ? String(repeating:"长",count:500) : nil) }
        let b = try SessionContextBuilder().build(personaInstructions: "", facts: [], summaries: [], currentSessionID: nil, moodTrend: nil, recentTurns: turns)
        #expect(b.extraInstructions?.hasPrefix("【当前会话最近的对话】\n用户：问3 / 你：答3\n用户：问4 / 你：答4\n用户：问5 / 你：答5") == true)
        #expect(b.estimatedTokens[.recentTurns]! <= 300)
    }
}

extension SessionContextBuilderTests {
    @Test func tailAppearsOnceAtEndAndEachSegmentIncludesItsSeparators() throws {
        let session = UUID(), fact = fixtureFact(content:"事实")
        let summary = SummarySnapshot(id:UUID(),sessionID:session,kind:"final",text:"摘要",firstTurn:1,lastTurn:1,createdAt:fixtureDate)
        let mood = MoodTrend(sessions:1,distribution:[.tired:1],dominant:.tired)
        let builder = SessionContextBuilder(budget:ContextBudget(mood:200))
        let built = try builder.build(personaInstructions:"",facts:[fact],summaries:[summary],currentSessionID:nil,moodTrend:mood,recentTurns:[fixtureTurn(1)])
        let tail = "使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。"
        let factText = "【关于用户你已经知道的事】\n- 事实"
        let summaryText = "\n\n【最近的对话回顾】\n摘要"
        let moodText = "\n\n【用户最近的状态】\n最近几次聊天中，用户的情绪多为疲惫。开场时自然地关心一下，不要直接点破。"
        let recentText = "\n\n【当前会话最近的对话】\n用户：问1 / 你：答1"
        #expect(built.extraInstructions == factText + summaryText + moodText + recentText + "\n\n" + tail)
        let e = TokenEstimator()
        #expect(built.estimatedTokens[.facts] == e.estimate(factText + "\n\n" + tail))
        #expect(built.estimatedTokens[.summaries] == e.estimate(summaryText))
        #expect(built.estimatedTokens[.mood] == e.estimate(moodText))
        #expect(built.estimatedTokens[.recentTurns] == e.estimate(recentText))
        print("Mood segment local estimate with preceding separator: \(e.estimate(moodText)); default reference budget \(ContextBudget().mood)")
        for delta in [0,-1] {
            let budget = ContextBudget(mood:e.estimate(moodText)+delta)
            let result = try SessionContextBuilder(budget:budget).build(personaInstructions:"",facts:[fact],summaries:[],currentSessionID:nil,moodTrend:mood)
            #expect(result.estimatedTokens[.mood] == (delta == 0 ? e.estimate(moodText) : 0))
        }
    }
    @Test func recentOnlyNAndNMinusOneIncludeTailAndNeverTruncate() throws {
        let turn = fixtureTurn(1)
        let initial = try SessionContextBuilder().build(personaInstructions:"",facts:[],summaries:[],currentSessionID:nil,moodTrend:nil,recentTurns:[turn])
        let n = try #require(initial.estimatedTokens[.recentTurns])
        for delta in [0,-1] {
            let result = try SessionContextBuilder(budget:ContextBudget(recentTurns:n+delta)).build(personaInstructions:"",facts:[],summaries:[],currentSessionID:nil,moodTrend:nil,recentTurns:[turn])
            #expect(result.extraInstructions == (delta == 0 ? initial.extraInstructions : nil))
        }
    }
}

extension SessionContextBuilderTests {
    @Test func summaryBudgetNAndNMinusOneCountHeaderAndTail() throws {
        let session = UUID()
        let rolling = SummarySnapshot(id:UUID(),sessionID:session,kind:"rolling",text:"本会话",firstTurn:1,lastTurn:20,createdAt:fixtureDate)
        let final = SummarySnapshot(id:UUID(),sessionID:UUID(),kind:"final",text:"其他会话",firstTurn:1,lastTurn:1,createdAt:fixtureDate)
        let full = try SessionContextBuilder().build(personaInstructions:"",facts:[],summaries:[final,rolling],currentSessionID:session,moodTrend:nil)
        let n = try #require(full.estimatedTokens[.summaries])
        let tail = "使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。"
        #expect(full.extraInstructions == "【最近的对话回顾】\n本会话\n其他会话\n\n" + tail)
        #expect(n == TokenEstimator().estimate(full.extraInstructions!))
        let exact = try SessionContextBuilder(budget:ContextBudget(summaries:n)).build(personaInstructions:"",facts:[],summaries:[rolling,final],currentSessionID:session,moodTrend:nil)
        #expect(exact == full)
        let below = try SessionContextBuilder(budget:ContextBudget(summaries:n-1)).build(personaInstructions:"",facts:[],summaries:[rolling,final],currentSessionID:session,moodTrend:nil)
        #expect(below.extraInstructions == "【最近的对话回顾】\n本会话\n\n" + tail)
        #expect(below.estimatedTokens[.summaries] == TokenEstimator().estimate(below.extraInstructions!))
        #expect(below.estimatedTokens[.summaries]! < n)
    }
    @Test func oversizeRollingAndFirstFinalSkipToSecondFinalWithoutThirdSessionReplacement() throws {
        let current = UUID()
        func summary(_ session:UUID, _ kind:String, _ text:String, _ seconds:Double) -> SummarySnapshot {
            SummarySnapshot(id:UUID(),sessionID:session,kind:kind,text:text,firstTurn:1,lastTurn:1,createdAt:fixtureDate.addingTimeInterval(seconds))
        }
        let short = summary(UUID(),"final","短摘要",2)
        let candidates = [summary(current,"rolling",String(repeating:"滚动很长",count:300),4),
                          summary(UUID(),"final",String(repeating:"最终很长",count:300),3),short,
                          summary(UUID(),"final","不能补位",1)]
        let standalone = try SessionContextBuilder().build(personaInstructions:"",facts:[],summaries:[short],currentSessionID:current,moodTrend:nil)
        let n = try #require(standalone.estimatedTokens[.summaries])
        for delta in [0,-1] {
            let result = try SessionContextBuilder(budget:ContextBudget(summaries:n+delta)).build(personaInstructions:"",facts:[],summaries:candidates.reversed(),currentSessionID:current,moodTrend:nil)
            #expect(result.extraInstructions == (delta == 0 ? standalone.extraInstructions : nil))
            #expect(result.estimatedTokens[.summaries] == (delta == 0 ? n : 0))
            #expect(result.droppedFactIDs.isEmpty)
        }
    }
}

extension SessionContextBuilderTests {
    @Test func moodBudgetDefaultsAndSliderNormalization() {
        #expect(ContextBudget().mood == 150)
        let examples: [(Double,Int)] = [(100,100),(150,150),(500,500),(-100,100),(0,100),(999,500),
            (104.9,100),(105,110),(145,150),(154.9,150),(155,160),(495,500),
            (.nan,150),(.infinity,500),(-.infinity,100),
            (.greatestFiniteMagnitude,500),(-.greatestFiniteMagnitude,100)]
        for (input,expected) in examples {
            #expect(ContextBudget.normalizedMoodBudget(input) == expected)
        }
    }
    @Test(arguments:UserEmotion.allCases)
    func allMoodTemplatesFitDefaultAndMinimumInEachLayout(emotion: UserEmotion) throws {
        let names: [UserEmotion:String] = [.happy:"开心",.calm:"平静",.sad:"低落",.tired:"疲惫",.angry:"生气",.anxious:"焦虑"]
        let text = "【用户最近的状态】\n最近几次聊天中，用户的情绪多为\(names[emotion]!)。开场时自然地关心一下，不要直接点破。"
        let tail = "使用这些信息时要自然，像老朋友一样提起；不要一次性复述，不要编造没有的信息。"
        let trend = MoodTrend(sessions:1,distribution:[emotion:1],dominant:emotion)
        let fact = fixtureFact(content:"事实")
        let summary = SummarySnapshot(id:UUID(),sessionID:UUID(),kind:"final",text:"摘要",firstTurn:1,lastTurn:1,createdAt:fixtureDate)
        for budget in [ContextBudget(),ContextBudget(mood:100)] {
            for layout in 0..<3 {
                let result = try SessionContextBuilder(budget:budget).build(personaInstructions:"",facts:layout == 1 ? [fact] : [],
                    summaries:layout == 2 ? [summary] : [],currentSessionID:nil,moodTrend:trend)
                let expected: String
                if layout == 0 { expected = text + "\n\n" + tail }
                else if layout == 1 { expected = "【关于用户你已经知道的事】\n- 事实\n\n" + text + "\n\n" + tail }
                else { expected = "【最近的对话回顾】\n摘要\n\n" + text + "\n\n" + tail }
                #expect(result.extraInstructions == expected)
                let segment = layout == 0 ? text + "\n\n" + tail : "\n\n" + text
                #expect(result.estimatedTokens[.mood] == TokenEstimator().estimate(segment))
                #expect(result.estimatedTokens[.mood]! > 0 && result.estimatedTokens[.mood]! <= budget.mood)
            }
        }
        print("Mood \(emotion.rawValue) complete first segment estimate: \(TokenEstimator().estimate(text + "\n\n" + tail)); minimum 100")
    }

    @Test func bundledPersonaWithFullContextRespectsBudgetsAcrossMoodTiersDeterministically() throws {
        let persona = try Persona.loadBundled().makeInstructions()
        let currentSession = UUID()
        let facts = (1...40).map { idx in
            fixtureFact(
                "fact.key.\(idx)",
                content: "用户第\(idx)条比较详细的日常偏好和背景事实记录",
                date: fixtureDate.addingTimeInterval(Double(idx)),
                category: "profile"
            )
        }
        let summaries = [
            SummarySnapshot(id: UUID(), sessionID: currentSession, kind: "rolling", text: String(repeating: "本次对话讨论了工作与休息安排。", count: 8), firstTurn: 1, lastTurn: 20, createdAt: fixtureDate.addingTimeInterval(50)),
            SummarySnapshot(id: UUID(), sessionID: UUID(), kind: "final", text: String(repeating: "上次聊天聊到养猫与周末计划。", count: 8), firstTurn: 1, lastTurn: 12, createdAt: fixtureDate.addingTimeInterval(40)),
            SummarySnapshot(id: UUID(), sessionID: UUID(), kind: "final", text: String(repeating: "更早一次聊天谈到学习进度。", count: 8), firstTurn: 1, lastTurn: 10, createdAt: fixtureDate.addingTimeInterval(30)),
        ]
        let recentTurns = (1...6).map { idx in
            fixtureTurn(idx, text: "最近第\(idx)轮对话内容，包含一些日常细节和心情分享。")
        }
        let moodTrend = MoodTrend(sessions: 3, distribution: [.tired: 2, .calm: 1], dominant: .tired)

        for moodBudget in [100, 150, 500] {
            let budget = ContextBudget(mood: moodBudget)
            let builder = SessionContextBuilder(budget: budget)
            let first = try builder.build(
                personaInstructions: persona,
                facts: facts,
                summaries: summaries,
                currentSessionID: currentSession,
                moodTrend: moodTrend,
                recentTurns: recentTurns
            )
            let second = try builder.build(
                personaInstructions: persona,
                facts: facts,
                summaries: summaries,
                currentSessionID: currentSession,
                moodTrend: moodTrend,
                recentTurns: recentTurns
            )
            #expect(first == second)
            #expect(first.estimatedTokens[.persona] == TokenEstimator().estimate(persona))
            #expect(try #require(first.estimatedTokens[.facts]) <= 500)
            #expect(try #require(first.estimatedTokens[.summaries]) <= 500)
            let moodTokens = try #require(first.estimatedTokens[.mood])
            #expect(moodTokens > 0 && moodTokens <= moodBudget)
            #expect(try #require(first.estimatedTokens[.recentTurns]) <= 300)
        }
    }
}
