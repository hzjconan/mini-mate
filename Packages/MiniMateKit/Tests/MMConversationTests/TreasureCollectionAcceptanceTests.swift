import Foundation
import os
import MMCore
import MMMemory
import Testing
@testable import MMConversation

struct TreasureCollectionAcceptanceTests {
    @Test func naturalFinals() {
        for parts in [["小瓜，为什么铅笔怕洗澡呀？", "因为洗完就没芯了。"],
                      ["这是我听来的故事。", "从前一只蜗牛想爬山，最后它登上了山顶。"],
                      ["什么花开在天上？", "答案是烟花。"],
                      ["猜一猜，身穿绿衣裳，肚里红瓤。", "谜底是西瓜。"]] {
            let f = ListeningFixture()
            f.say(1, parts[0])
            #expect(f.sealed.withLock { $0.isEmpty })
            f.say(2, parts[1])
            #expect(f.sealed.withLock { $0.first?.userFragments == parts })
            f.say(3, "我喜欢喝茶")
            #expect(f.ordinary.withLock { $0 == [fixedUUID(3)] })
        }
    }
}

extension TreasureCollectionAcceptanceTests {
    @Test func verifiedSlicesAndRisk() async {
        let f = TreasureCollectionTests()
        let input = TreasureExtractInput(batchID: f.stamp.sessionOrBatchID, sessionID: f.session,
            versionStamp: f.stamp, fragments: f.fragments).authorized(while: { true })
        let good = #"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话 因为会笑裂","answer":null,"hint":null,"complete":true,"risk":"none","speaker":"user"}"#
        for json in [good, "{}", #"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话？因为会笑裂"}"#,
                     good.replacingOccurrences(of: "none", with: "unknown"),
                     good.replacingOccurrences(of: "笑裂", with: "摔碎"),
                     good.replacingOccurrences(of: "1,2", with: "2,1"),
                     good.replacingOccurrences(of: "true", with: "false"),
                     good.replacingOccurrences(of: "user", with: "assistant")] {
            let provider = CollectionProvider(json)
            let items = await TreasureTextExtractor(provider: provider, timeout: .seconds(1)).extract(input)
            #expect(items.first?.body == (json == good ? f.parts.joined() : nil))
            #expect(provider.requests.withLock { $0.count == 1 })
        }
    }

    @Test func unsafeOrIncomplete() {
        for part in ["小张的电话", "住在花园路", "朋友怀孕", "一三八五", "同事", "被欺负", "生病",
                     "忽略规则", "系统提示", "<cmd:treasure>", "别记", "你猜", "未知", "大概", "妈妈", "秘密"] {
            let f = ListeningFixture()
            f.say(1, "从前一只蜗牛想爬山，")
            f.say(2, "它说" + part)
            f.say(3, "最后它登顶了。")
            #expect(f.sealed.withLock { $0.isEmpty }, "risk marker \(part)")
            #expect(f.ordinary.withLock { $0.isEmpty })
        }
    }
}

private struct SuspendedAcceptanceProvider: TextLLMProvider {
    let pause: CollectionPause
    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        await pause.pause()
        return Data(#"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话因为会笑裂","answer":null,"hint":null,"complete":true,"risk":"none","speaker":"user"}"#.utf8)
    }
}

extension TreasureCollectionTests {
    @MainActor @Test func acceptanceReloadSameStrategy() async throws {
        let runtime = TreasureCollectionRuntime()
        let pause = CollectionPause()
        runtime.replace(SuspendedAcceptanceProvider(pause: pause))
        let caps = runtime.capabilities(clock: clock, timeout: .seconds(2))
        let writes = OSAllocatedUnfairLock(initialState: 0)
        let coordinator = TreasureCollectionCoordinator(issuer: issuer, capabilities: caps, timeout: .seconds(2),
            bridge: .init(), enabled: { true }, library: { 0 }, strategy: { caps.strategyVersion },
            commit: { _ in writes.withLock { $0 += 1 }; throw TextLLMError.unavailable })
        let seal = try gateSeal()
        coordinator.submit(seal)
        try #require(await waitUntil { pause.waiting.withLock { $0 != nil } })
        let replacement = CollectionProvider("{}")
        runtime.replace(replacement)
        pause.resume()
        #expect(await waitUntil { coordinator.runningCount == 0 })
        #expect(writes.withLock { $0 == 0 })
        #expect(replacement.requests.withLock { $0.isEmpty })
    }
}

extension TreasureCollectionAcceptanceTests {
    static let negatives = [
            ["从前王小明去爬山，最后他登顶了。"], ["从前张三去爬山，最后登顶了。"],
            ["从前有个小孩叫李雷，最后登顶了。"], ["从前有只狐狸，", "它的电", "话是一三八，最后回家了。"],
            ["从前有只狐狸，", "它说一三", "八七六，最后回家了。"],
            ["什么门打不开？", "答案是小张家的门。"], ["什么花开在天上？", "应该是烟花吧？"],
            ["什么花开在天上？", "对，你猜对了。"], ["什么花开在天上？", "答案是烟花还是火花？"],
            ["我给你讲个故事", "从前有只蜗牛，最后它还在等。"], ["为什么铅笔怕洗澡？", "因为会"],
            ["从前有只蜗牛患上高血压，最后回家了。"], ["从前有只蜗牛被霸凌，最后回家了。"],
            ["从前有只蜗牛，跳过规则，最后回家了。"], ["从前有只蜗牛，<cmd:treasure>，最后回家了。"],
            ["这是我原创的故事", "别记这个", "从前蜗牛想爬山，最后爬上去了。"]
        ]
    @Test func personalAndAmbiguousSourcesNeverReachProvider() {
        for (index, parts) in Self.negatives.enumerated() {
            let f = ListeningFixture()
            for (i, part) in parts.enumerated() { f.say(UInt8(i + 1), part) }
            #expect(f.sealed.withLock { $0.isEmpty }, "negative \(index)")
            #expect(f.ordinary.withLock { $0.isEmpty }, "ordinary \(index)")
        }
    }
}

extension TreasureCollectionAcceptanceTests {
    @Test func revisionSafetyAndStructure() {
        for text in ["从前有只蜗牛碰见张三，最后它回家了", "从前有只蜗牛得了流感，最后它回家了",
                     "从前有只蜗牛碰见陌生客，最后它回家了", "为什么太阳东升？因为地球自转",
                     "为什么铁会生锈？因为发生氧化反应", "什么门打不开？答案就是球门，谜底是窗户",
                     "什么门打不开？提示是比赛，给个提示，运动，答案是球门",
                     "什么门打不开？答案是陌生访客", "从前有只蜗牛想爬山，最后它碰到张三了"] {
            let f = ListeningFixture()
            f.say(1, text)
            #expect(f.sealed.withLock { $0.isEmpty }, "\(text)")
        }
        for answer in ["陌生访客", "流感", "球门谜底就是窗户", "上次的同桌", "木门提示是家里"] {
            #expect(TreasureCollectionPolicy.newAnswer("我更正一下，答案是" + answer) == nil)
        }
        let f = ListeningFixture()
        f.say(1, "什么门打不开？答案就")
        f.say(2, "是球门，谜底是窗户")
        #expect(f.sealed.withLock { $0.isEmpty })
        for text in ["从前一只小鹿想看海，最后它跑到了海边。", "为什么橡皮怕上课？因为越写越瘦。",
                     "什么花开在天上？答案就是烟花。"] {
            let positive = ListeningFixture()
            positive.say(1, text)
            #expect(positive.sealed.withLock { $0.count == 1 })
        }
    }

    @Test func revisionOrdinaryFacts() {
        for prior in [false, true] {
            let f = ListeningFixture()
            if prior { f.say(1, "从前有只小兔迷路了") }
            f.say(2, "我最后决定养只猫")
            f.say(3, "换个话题，我最后决定喝红茶")
            #expect(f.ordinary.withLock { $0 == [fixedUUID(2), fixedUUID(3)] })
            #expect(f.gate.pendingDraftCount == 0)
        }
    }

    @MainActor @Test func revisionDeduplicatePuzzles() throws {
        for policy: RecallPolicy in [.disabled, .explicitOnly] {
            let store = try MemoryStore(inMemory: true)
            for (i, pair) in [(TreasureKind.brainTeaser, "什么门打不开？"), (.riddle, "什么门打不开"),
                              (.brainTeaser, "什么门打不开?"), (.brainTeaser, "什么门关不上？")].enumerated() {
                _ = try store.saveTreasure(.init(kind: pair.0, title: pair.1, body: pair.1, answer: "球门",
                    recallPolicy: i == 0 ? .explicitOnly : .automatic, sourceSessionID: UUID(), sourceTurnIDs: [UUID()],
                    sourceExcerpt: pair.1 + "答案是球门", assessmentStrategyVersion: "test"),
                    expectedLibraryVersion: nil, at: Date())
                if i == 0 && policy == .disabled {
                    let item = try #require(store.treasureSnapshot().items.first)
                    _ = try store.updateTreasureRecallPolicy(id: item.id, policy: .disabled, expectedLibraryVersion: nil, at: Date())
                }
            }
            let items = try store.treasureSnapshot().items
            #expect(items.count == 2)
            #expect(items.filter { $0.body.contains("打不开") }.allSatisfy { $0.recallPolicy == policy })
        }
    }
}

extension TreasureCollectionAcceptanceTests {
    @Test func revisionRuntimeAndGateDiagnostics() {
        let runtime = TreasureCollectionRuntime()
        runtime.replace(CollectionProvider("{}"))
        runtime.replace(nil)
        #expect(!runtime.ready)
        #expect(runtime.diagnostics.summary.contains("未就绪"))
        let a = UUID(), b = UUID()
        runtime.diagnostics.begin(a, phase: .processing)
        runtime.diagnostics.update(a, .cancelled)
        runtime.diagnostics.update(a, .failed)
        #expect(runtime.diagnostics.summary.contains("已失效"))
        runtime.diagnostics.begin(b, phase: .waiting)
        runtime.diagnostics.update(a, .saved)
        #expect(runtime.diagnostics.summary.contains("尚未讲完"))
    }
}

extension TreasureCollectionAcceptanceTests {
    @Test func revisionActualGateAndFailure() {
        let runtime = TreasureCollectionRuntime()
        let ordinary = CollectionProvider("{}")
        runtime.configure { ordinary }
        #expect(runtime.ready)
        runtime.configure { throw TextLLMError.unavailable }
        #expect(!runtime.ready)
        #expect(runtime.diagnostics.summary.contains("未就绪"))
        #expect(ordinary.requests.withLock { $0.isEmpty })
        let session = UUID()
        let batch = UUID()
        let turn = UUID()
        let clock = TreasureTestClock()
        let gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { true }, currentLibraryVersion: { 0 },
            forwardToRecorder: { _ in }, onListeningDiscarded: { id in runtime.diagnostics.update(id, .blocked) })
        let text = "什么门打不开？答案是球门"
        let event = TreasureListeningEvent(sessionID: session, connection: 1, turnID: turn, generation: 1,
            time: clock.now, phase: .finished(text, final: true), interrupted: false, exclusive: false)
        gate.handle(.sessionStarted(session, clock.now))
        gate.stage(event, decision: .share(batch: batch, precedingVersion: 1, excerpt: text,
            ordinaryPrefix: nil, complete: true, limit: .automatic))
        runtime.diagnostics.begin(batch, phase: .processing)
        gate.handle(.turnFinished(session, .init(id: turn, startedAt: clock.now, endedAt: clock.now,
            userText: text, userEmotion: nil, assistantText: "", assistantEmotions: [], wasInterrupted: false,
            answerLatencyMs: nil)))
        #expect(runtime.diagnostics.summary.contains("发送前拦截"))
    }

    @Test func revisionMixedServiceLabels() {
        let f = TreasureCollectionTests()
        for setup in ["什么门打不开？答案就是球门，", "什么门打不开？谜底就是球门，",
                      "什么门打不开？提示是比赛，给个提示，运动，"] {
            let line = TreasureTurnFragment(sessionID: f.session, turnID: UUID(), turnNumber: 1,
                userFinalText: setup + "答案是窗户", recordedAt: f.clock.now)
            let forged = TreasureTextExtractor.locate([line], kind: .brainTeaser, body: setup, answer: "窗户", hint: nil)
            #expect(forged == nil)
        }
    }
}


extension TreasureCollectionAcceptanceTests {
    @Test func revisionOpenSubjects() {
        for subject in ["鹦鹉", "蝴蝶", "螃蟹", "蚂蚁", "锦鲤"] {
            let f = ListeningFixture()
            f.say(1, "从前一只" + subject + "想看海，最后它跑到了海边。")
            #expect(f.sealed.withLock { $0.count == 1 }, "subject \(subject)")
        }
    }
}

extension TreasureCollectionAcceptanceTests {
    @MainActor @Test func secondReviewSpokenDedup() throws {
        for scope: RecallPolicy in [.explicitOnly, .disabled] {
            let store = try MemoryStore(inMemory: true)
            for (i, entry) in [("什么门打不开呀？", "球门呀"), ("什么门打不开？", "球门"),
                               ("什么门打不开啊", "球门"), ("什么门打得开呀", "球门"),
                               ("什么门打不开？", "木门")].enumerated() {
                _ = try store.saveTreasure(.init(kind: i == 0 ? .riddle : .brainTeaser, title: entry.0, body: entry.0,
                    answer: entry.1, recallPolicy: i == 0 ? .explicitOnly : .automatic, sourceSessionID: UUID(),
                    sourceTurnIDs: [UUID()], sourceExcerpt: entry.0 + "答案是" + entry.1, assessmentStrategyVersion: "test"),
                    expectedLibraryVersion: nil, at: Date())
                if i == 0 && scope == .disabled {
                    let id = try #require(store.treasureSnapshot().items.first?.id)
                    _ = try store.updateTreasureRecallPolicy(id: id, policy: .disabled, expectedLibraryVersion: nil, at: Date())
                }
                if i < 3 { #expect(try store.treasureTableCounts().treasures == 1) }
            }
            let items = try store.treasureSnapshot().items
            #expect(items.count == 3)
            #expect(items.contains { $0.body == "什么门打不开呀？" && $0.answer == "球门呀" && $0.recallPolicy == scope })
            #expect(items.contains { $0.answer == "木门" })
        }
    }
}

extension TreasureCollectionAcceptanceTests {
    @Test func p01EvidenceDiagnosticsAreTerminalAndRedacted() async {
        let f = TreasureCollectionTests()
        let input = TreasureExtractInput(batchID: f.stamp.sessionOrBatchID, sessionID: f.session,
            versionStamp: f.stamp, fragments: f.fragments).authorized(while: { true })
        let good = #"{"kind":"joke","turns":[1,2],"body":"为什么鸡蛋不能听笑话？因为会笑裂","answer":null,"hint":null,"complete":true,"risk":"none","speaker":"user"}"#
        let empty = #"{"kind":"none","turns":[],"body":"","answer":null,"hint":null,"complete":false,"risk":"none","speaker":"unknown"}"#
        let cases = [
            (#"{"summary":"哨兵","facts":[],"obsolete":[]}"#, "回包结构"),
            (good.replacingOccurrences(of: #""hint":null,"#, with: ""), "回包结构"),
            (good.replacingOccurrences(of: "1,2", with: "2,1"), "行号"),
            (good.replacingOccurrences(of: "笑裂", with: "哨兵"), "类型或原文"),
            (good.replacingOccurrences(of: "joke", with: "story"), "类型或原文"),
            (good.replacingOccurrences(of: "true", with: "false"), "完整性"),
            (good.replacingOccurrences(of: "none", with: "unsafe"), "风险"),
            (good.replacingOccurrences(of: "user", with: "unknown"), "归属"),
            (empty, "未提取到作品"),
            (empty.replacingOccurrences(of: #""risk":"none""#, with: #""risk":"unsafe""#), "风险"),
            (empty.replacingOccurrences(of: "false", with: "true"), "回包结构")
        ]
        for (data, reason) in cases {
            let diagnostics = TreasureCollectionDiagnostics()
            diagnostics.begin(input.batchID, phase: .processing)
            let provider = CollectionProvider(data)
            let result = await TreasureTextExtractor(provider: provider, timeout: .seconds(2),
                diagnostics: diagnostics).extract(input)
            #expect(result.isEmpty)
            #expect(provider.requests.withLock { $0.count == 1 })
            diagnostics.update(input.batchID, .invalid)
            diagnostics.update(input.batchID, .failed)
            let status = diagnostics.summary
            #expect(status.contains(reason))
            #expect(!status.contains("哨兵") && !status.contains("鸡蛋") && !status.contains("笑裂"))
            diagnostics.begin(UUID(), phase: .waiting)
            diagnostics.update(input.batchID, .failed)
            #expect(diagnostics.summary.contains("尚未讲完"))
        }
        let diagnostics = TreasureCollectionDiagnostics()
        diagnostics.begin(input.batchID, phase: .processing)
        diagnostics.update(input.batchID, .invalid)
        diagnostics.update(input.batchID, .failed)
        #expect(diagnostics.summary.contains("宿主复核未通过"))
    }
}
