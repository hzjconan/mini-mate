import Foundation
import MMCore
import MMMemory
import os
import Testing
@testable import MMConversation

struct ListeningFixture: Sendable {
    let clock = TreasureTestClock()
    let session = fixedUUID(200)
    let listener = TreasureListening()
    let gate: TreasureRecordingGate
    let sealed = OSAllocatedUnfairLock(initialState: [SealedShareBatch]())
    let ordinary = OSAllocatedUnfairLock(initialState: [UUID]())

    init(diagnostics: TreasureCollectionDiagnostics? = nil, enabled: Bool = true) {
        gate = TreasureRecordingGate(clock: clock, isFeatureEnabled: { enabled }, currentLibraryVersion: { 0 },
            forwardToRecorder: { [ordinary] event in
                if case .turnFinished(_, let turn) = event { ordinary.withLock { $0.append(turn.id) } }
            }, onListeningProgress: { diagnostics?.record(session: $0, progress: $1) },
            onBatchSealed: { [sealed] batch in sealed.withLock { $0.append(batch) } })
        gate.handle(.sessionStarted(session, clock.now))
    }

    @discardableResult
    func say(_ n: UInt8, _ text: String, final: Bool = true, connection: UInt64 = 2,
             interrupted: Bool = false, exclusive: Bool = false) -> TreasureListeningDecision {
        let event = TreasureListeningEvent(sessionID: session, connection: connection, turnID: fixedUUID(n),
            generation: UInt64(n), time: clock.now, phase: .finished(text, final: final),
            interrupted: interrupted, exclusive: exclusive)
        let decision = listener.receive(event, previous: gate.listeningDraft(session))
        gate.stage(event, decision: decision)
        gate.handle(.turnFinished(session, RecordedTurn(id: event.turnID, startedAt: clock.now, endedAt: clock.now,
            userText: text, userEmotion: nil, assistantText: "猜错了，因为会摔破。", assistantEmotions: [],
            wasInterrupted: interrupted, answerLatencyMs: nil)))
        return decision
    }
}

struct TreasureListeningTests {
    @Test func untypedWithdrawalBlocksContinuationBeforeControlCallback() throws {
        // No control actor here. The recording gate must be safe even while
        // the asynchronous cancellation hook is still queued.
        for opening in ["这是我原创的", "听来的", "帮我收藏", "我给你讲个故事"] {
            let f = ListeningFixture()
            let id = try #require(f.say(1, opening).targetBatch)
            #expect(f.gate.currentDraft(for: f.session)?.batchID == id)
            f.say(2, "别记这个")
            #expect(f.gate.pendingDraftCount == 0)
            f.say(3, "嗯……")
            f.say(4, "从前有一只小兔迷路了，最后回家了")
            f.say(5, "它沿着小路找妈妈")
            #expect(f.sealed.withLock { $0.isEmpty })
            #expect(f.ordinary.withLock { $0.isEmpty })
            f.say(6, "换个话题，我喜欢跑步")
            f.say(7, "为什么鸡蛋不能听笑话？因为会笑裂")
            #expect(f.ordinary.withLock { $0 == [fixedUUID(6)] })
            #expect(f.sealed.withLock { $0.count == 1 && $0.first?.userTurnIDs == [fixedUUID(7)] })
        }
    }

    @Test func naturalJokeAndReverseDirection() {
        let f = ListeningFixture()
        f.say(1, "为什么鸡蛋不能听笑话？")
        #expect(f.sealed.withLock { $0.isEmpty })
        f.say(2, "因为会笑裂")
        f.say(2, "因为会笑裂")
        #expect(f.sealed.withLock { $0.count == 1 && $0[0].userTurnIDs == [fixedUUID(1), fixedUUID(2)] && $0[0].userFragments.joined() == "为什么鸡蛋不能听笑话？因为会笑裂" })
        #expect(f.say(3, "你给我讲个笑话") == .ordinary)
        #expect(TreasureInstructions.listening.contains("不替用户编结局"))
    }

    @Test func invalidSourcesAndPauses() {
        let f = ListeningFixture()
        f.say(1, "为什么鸡蛋不能听笑话？")
        f.say(2, "嗯……")
        f.say(3, "因为会笑裂", connection: 1)
        f.say(4, "因为会笑裂", final: false)
        f.say(5, "为什么鸡蛋不能听笑话？因为会笑裂", interrupted: true)
        f.say(6, "为什么鸡蛋不能听笑话？因为会笑裂", exclusive: true)
        f.say(7, "换个话题，我喜欢跑步")
        #expect(f.sealed.withLock { $0.isEmpty })
        #expect(f.ordinary.withLock { $0 == [fixedUUID(7)] })
    }

    @MainActor @Test func boundsAndExpiry() async throws {
        for extra in [0, 1] {
            let f = ListeningFixture()
            f.say(1, "为什么鸡蛋不能听笑话？")
            for i in 2...(11 + extra) { f.say(UInt8(i), "它在等") }
            f.say(UInt8(12 + extra), "因为会笑裂")
            #expect(f.sealed.withLock { $0.count == 1 - extra })
            let g = ListeningFixture()
            let start = "为什么鸡蛋不能听笑话？"
            let end = "因为会笑裂"
            g.say(1, start + String(repeating: "等", count: 3000 - start.count - end.count + extra) + end)
            #expect(g.sealed.withLock { $0.count == 1 - extra })
        }
        let f = ListeningFixture()
        f.say(1, "为什么鸡蛋不能听笑话？")
        try #require(await waitUntil { f.clock.hasSleeper(after: 300) })
        f.clock.advance(by: 299)
        #expect(f.gate.currentDraft(for: f.session) != nil)
        f.say(2, "它在等")
        try #require(await waitUntil { f.clock.hasSleeper(after: 300) })
        f.clock.advance(by: 1)
        #expect(f.gate.currentDraft(for: f.session) != nil)
        f.clock.advance(by: 299)
        #expect(await waitUntil { f.gate.pendingDraftCount == 0 })
        f.say(3, "因为会笑裂")
        #expect(f.sealed.withLock { $0.isEmpty })
    }
}

extension TreasureListeningTests {
    @Test func finalReplacementAndShutdownBetweenTranscriptAndRecording() {
        for invalidate in [true, false] {
            let f = ListeningFixture()
            for part in ["为什么鸡蛋", "为什么鸡蛋不能听笑话？", "为什么鸡蛋不能听笑话？因为会笑裂"] {
                let event = TreasureListeningEvent(sessionID: f.session, connection: 2, turnID: fixedUUID(1),
                    generation: 1, time: f.clock.now, phase: .transcript(part, final: true),
                    interrupted: false, exclusive: false)
                let decision = f.listener.receive(event, previous: f.gate.listeningDraft(f.session))
                f.gate.stage(event, decision: decision)
            }
            #expect(f.gate.pendingDraftCount == 0)
            if invalidate { f.gate.invalidateAll(reason: "off") }
            f.say(1, "为什么鸡蛋不能听笑话？因为会笑裂")
            #expect(f.sealed.withLock { $0.count == (invalidate ? 0 : 1) })
            #expect(f.sealed.withLock { $0.allSatisfy { $0.userTurnIDs.count == 1 } })
        }
    }

    @Test func refusedOrSplitSensitiveMaterialCannotResumeAsOrdinary() {
        let f = ListeningFixture()
        f.say(1, "别记这个")
        f.say(2, "为什么鸡蛋不能听笑话？因为会笑裂")
        f.say(3, "换个话题，我喜欢跑步")
        f.say(4, "从前有一只小兔迷路了")
        f.say(5, "同事住在花园路")
        f.say(6, "话是一三八")
        f.say(7, "最后找到了家")
        f.say(8, "我现在喜欢喝茶")
        f.say(9, "从前有一只小兔迷路了")
        f.say(10, "它的电")
        f.say(11, "话是一三八")
        #expect(f.sealed.withLock { $0.isEmpty })
        #expect(f.ordinary.withLock { $0 == [fixedUUID(3), fixedUUID(8)] })
    }
}

extension TreasureListeningTests {
    @Test func reviewUnfinishedSwitchAndSensitiveAnswer() {
        for text in ["为什么鸡蛋不能听笑话？因为会", "脑筋急转弯：什么门打不开？答案是你猜",
                     "从前有一只小兔迷路了，最后它在等", "什么门打不开？答案是同事小张家的门"] {
            let f = ListeningFixture()
            f.say(1, text)
            #expect(f.sealed.withLock { $0.isEmpty })
            #expect(f.ordinary.withLock { $0.isEmpty })
        }
        let f = ListeningFixture()
        f.say(1, "为什么鸡蛋不能听笑话？")
        f.say(2, "从前有一只小兔迷路了，最后回家了")
        #expect(f.sealed.withLock { $0.count == 1 && $0.first?.userTurnIDs == [fixedUUID(2)] })
        f.say(3, "更正谜语：白天躲起来，晚上出来？谜底是太阳")
        #expect(f.sealed.withLock { $0.count == 2 && $0.last?.userTurnIDs == [fixedUUID(3)] })
        f.say(4, "别记这个")
        f.say(5, "下周准备去爬山")
        #expect(f.ordinary.withLock { $0 == [fixedUUID(5)] })
    }

    @Test func reviewScopeCommandsAreNotTitles() {
        for phrase in ["只在我点名时讲", "只在点名时讲"] {
            let result = DefaultTreasureIntentRecognizer.recognize(.init(finalTranscript: phrase))
            #expect(result == .control(.explicitOnly(cue: nil)))
        }
    }
}

extension TreasureListeningTests {
    @Test func secondReviewPreambleIdentityAndContext() {
        let f = ListeningFixture()
        let opening = f.say(1, "我给你讲个故事")
        f.say(2, "只在我点名时讲")
        let completed = f.say(3, "从前有一只小兔迷路了，最后回家了")
        #expect(opening.targetBatch != nil && opening.targetBatch == completed.targetBatch)
        #expect(f.sealed.withLock { $0.first?.userTurnIDs == [fixedUUID(1), fixedUUID(3)] })
        f.say(4, "从前有一只小兔迷路了")
        f.say(5, "小兔得癌症了")
        f.say(6, "下周准备去爬山")
        f.say(7, "从前有一只小熊迷路了")
        f.say(8, "小熊被带走了")
        f.say(9, "我最近改喝红茶了")
        #expect(f.ordinary.withLock { $0 == [fixedUUID(6), fixedUUID(9)] })
        #expect(f.sealed.withLock { $0.count == 1 })
    }

    @Test func secondReviewEmbeddedRefusal() {
        for phrase in ["别记", "别存", "不要保存", "不许记", "不要记", "别收藏"] {
            let f = ListeningFixture()
            let saved = f.say(1, "为什么鸡蛋不能听笑话？因为会笑裂")
            let refused = f.say(2, "我给你讲个故事，" + phrase)
            #expect(refused.targetBatch != nil && refused.targetBatch != saved.targetBatch)
            let alternate = f.say(3, "我要讲一个故事，" + phrase)
            #expect(alternate.targetBatch != nil && alternate.targetBatch != refused.targetBatch)
            #expect(f.say(4, "别记这个").targetBatch == nil)
            #expect(f.say(5, "刚才那个故事别记").targetBatch == nil)
            #expect(f.sealed.withLock { $0.count == 1 })
        }
    }
}

extension TreasureListeningTests {
    @Test func withdrawalDirectionUsesWholeResidual() {
        for control in ["别记这个", "别存", "不要保存"] {
            for delimiter in ["，", "  ", "。"] {
                for work in ["为什么鸡蛋不能听笑话？", "什么门打不开？", "什么东西有脚却不能走？", "这是我原创的故事"] {
                    for phrase in [work + delimiter + control, control + delimiter + work] {
                        let f = ListeningFixture()
                        #expect(DefaultTreasureIntentRecognizer.withdrawalTarget(phrase) == .incoming)
                        #expect(f.say(1, phrase).targetBatch != nil)
                    }
                }
                let references: [(String, TreasureKind?)] = [
                    ("刚才我讲的故事", .story), ("我刚才说的那个笑话", .joke), ("刚才那个", nil),
                    ("我讲过的谜语", .riddle), ("刚才我给你讲过的故事", .story), ("那个我跟你说的谜语", .riddle),
                    ("我刚刚说的脑筋急转弯", .brainTeaser)
                ]
                for uncertain in ["上次还是这次那个", "刚才我讲的故事还是笑话", "刚才那个和这条"] {
                    for phrase in [uncertain + delimiter + control, control + delimiter + uncertain] {
                        #expect(DefaultTreasureIntentRecognizer.withdrawalTarget(phrase) == .ambiguous)
                    }
                }
                for (reference, kind) in references {
                    for phrase in [reference + delimiter + control, control + delimiter + reference] {
                        let f = ListeningFixture()
                        #expect(DefaultTreasureIntentRecognizer.withdrawalTarget(phrase) == .previous(kind))
                        #expect(f.say(1, phrase).targetBatch == nil)
                    }
                }
            }
        }
    }

    @Test func compatiblePreamblesShareParsedEvidence() throws {
        for modifier in ["这是我原创的", "不是我原创的", "听来的", "我讲个", "我给你讲个", "帮我收藏",
                         "帮我收藏，这是我原创的", "这是我原创的，帮我收藏", "只在点名时讲，我讲个",
                         "听来的，只有我点名时讲，我讲个", "只在我点名时讲，这是我原创的"] {
            for (noun, body) in [("故事", "从前有一只小兔迷路了，最后回家了"),
                                 ("笑话", "为什么鸡蛋不能听笑话？因为会笑裂"),
                                 ("谜语", "白天躲起来，晚上出来？谜底是月亮"),
                                 ("脑筋急转弯", "什么门打不开？答案是球门")] {
                let f = ListeningFixture()
                let first = f.say(1, modifier + noun)
                f.say(2, "只在我点名时讲")
                let last = f.say(3, body)
                #expect(first.targetBatch != nil && first.targetBatch == last.targetBatch)
                let fragments = [modifier + noun, body].enumerated().map { offset, part in
                    TreasureTurnFragment(sessionID: f.session, turnID: fixedUUID(UInt8(1 + offset * 2)),
                        turnNumber: offset + 1, userFinalText: part, recordedAt: f.clock.now)
                }
                let rebuilt = TreasureTextExtractor.reconstruct(fragments)
                let valid = rebuilt.map {
                    $0.isExplicitlyUserOriginal == modifier.contains("这是我原创的") &&
                        body.hasPrefix($0.body) && TreasurePolicyHost.validateCandidate($0, against: fragments)
                } ?? false
                #expect(valid)
                if modifier.contains("点名") {
                    #expect(f.sealed.withLock { $0.first?.recallLimit == .explicitOnly })
                }
                #expect(f.sealed.withLock { $0.first?.userTurnIDs == [fixedUUID(1), fixedUUID(3)] })
            }
        }
    }
}

extension TreasureListeningTests {
    @Test func incompatiblePreamblesFailClosed() {
        for (lead, next) in [
            ("这是我原创的故事", "听来的故事：从前有一只小兔迷路了，最后回家了"),
            ("不是我原创的故事", "这是我原创的故事：从前有一只小兔迷路了，最后回家了"),
            ("我讲个谜语", "从前有一只小兔迷路了，最后回家了"),
            ("这是我原创的故事", "为什么鸡蛋不能听笑话？因为会笑裂")
        ] {
            let f = ListeningFixture()
            f.say(1, lead)
            f.say(2, "只在我点名时讲")
            f.say(3, next)
            #expect(f.sealed.withLock { $0.isEmpty })
            #expect(f.ordinary.withLock { $0.isEmpty })
        }
    }
}

extension TreasureListeningTests {
    @Test func bodyModifiersCannotBecomeEvidence() {
        let scopes = ["只在我点名时讲", "只在点名时讲", "只有我点名时讲", "只在我点名时",
                      "只有我点名时", "点名时再讲", "我点名再讲", "点名的时候再讲"]
        let setup = "我给你讲个故事，从前有一只小兔迷路了，"
        let end = "最后回家了"
        for scope in scopes {
            let mixed = setup + scope + "，" + end
            let intent = DefaultTreasureIntentRecognizer.recognize(.init(finalTranscript: mixed))
            let routed: Bool
            if case .control = intent { routed = true } else { routed = false }
            #expect(!routed)
            let standalone = DefaultTreasureIntentRecognizer.recognize(.init(finalTranscript: scope))
            #expect(standalone == .control(.explicitOnly(cue: nil)))
        }
        for marker in scopes + ["帮我收藏", "这是我原创的", "不是我原创的", "听来的", "更正", "我讲个", "我给你讲个"] {
            for parts in [[setup + marker + "，" + end], [setup + marker, end],
                          [setup, marker + "，" + end], [setup + end + "，" + marker]] {
                let f = ListeningFixture()
                for (i, part) in parts.enumerated() { f.say(UInt8(i + 1), part) }
                #expect(f.sealed.withLock { $0.isEmpty })
                #expect(f.ordinary.withLock { $0.isEmpty })
                let lines = parts.enumerated().map { i, part in
                    TreasureTurnFragment(sessionID: f.session, turnID: fixedUUID(UInt8(i + 1)), turnNumber: i + 1,
                        userFinalText: part, recordedAt: f.clock.now)
                }
                let refused = TreasureTextExtractor.reconstruct(lines) == nil
                #expect(refused)
            }
        }
    }
}

extension TreasureListeningTests {
    @Test func p01DraftTerminationAndInFlightIsolation() throws {
        let question = "为什么鸡蛋不能听笑话？"
        for mode in 0...4 {
            let diagnostics = TreasureCollectionDiagnostics()
            let f = ListeningFixture(diagnostics: diagnostics)
            let id = try #require(f.say(1, question).targetBatch)
            #expect(diagnostics.summary.contains("已接收 1 轮"))
            switch mode {
            case 0: f.say(2, "因为会笑裂", interrupted: true)
            case 1: f.gate.invalidateAll(reason: "clear")
            case 2: f.gate.cancelPendingCollection(for: f.session, batchID: id)
            case 3: f.gate.handle(.sessionEnded(f.session, f.clock.now))
            default: f.say(2, "换个话题，我喜欢喝茶")
            }
            let status = diagnostics.summary
            if mode == 0 { #expect(status.contains("发言被打断")) }
            #expect(status.contains("草稿已结束") && !status.contains("等待续句"), "mode \(mode)")
            #expect(status.contains("已接收 1 轮") && !status.contains("ms"))
            diagnostics.update(id, .failed)
            #expect(diagnostics.summary == status)
            #expect(f.gate.pendingDraftCount == 0)
            #expect(f.sealed.withLock { $0.isEmpty })
        }
        let diagnostics = TreasureCollectionDiagnostics()
        let f = ListeningFixture(diagnostics: diagnostics)
        let id = try #require(f.say(1, question + "因为会笑裂。").targetBatch)
        diagnostics.update(id, .sent)
        f.gate.handle(.sessionEnded(f.session, f.clock.now))
        #expect(diagnostics.summary.contains("已请求") && !diagnostics.summary.contains("草稿已结束"))
        diagnostics.update(id, .saved)
        #expect(diagnostics.summary.contains("已收藏"))
        let next = UUID()
        diagnostics.record(session: next, progress: .sessionStarted)
        diagnostics.record(session: next, progress: .accepted(batch: UUID(), turns: 1, sealed: false))
        diagnostics.record(session: f.session, progress: .sessionEnded)
        diagnostics.update(id, .failed)
        #expect(diagnostics.summary.contains("等待续句"))
        #expect(!diagnostics.summary.contains("ms"))
    }

    @Test func p01DisabledDoesNotAdmitOrCount() {
        let diagnostics = TreasureCollectionDiagnostics()
        let f = ListeningFixture(diagnostics: diagnostics, enabled: false)
        f.say(1, "为什么鸡蛋不能听笑话？")
        f.say(2, "因为会笑裂啊。")
        #expect(f.gate.pendingDraftCount == 0)
        #expect(f.sealed.withLock { $0.isEmpty })
        #expect(f.ordinary.withLock { $0.isEmpty })
        #expect(!diagnostics.summary.contains("已接收"))
        #expect(diagnostics.summary.contains("累计请求 0 次"))
    }
}

extension TreasureListeningTests {
    @MainActor @Test func p01DraftTimerOnlyEndsUnsealedWork() async throws {
        for seal in [false, true] {
            let diagnostics = TreasureCollectionDiagnostics()
            let f = ListeningFixture(diagnostics: diagnostics)
            let batch = try #require(f.say(1, "为什么鸡蛋不能听笑话？").targetBatch)
            try #require(await waitUntil { f.clock.hasSleeper(after: 300) })
            if seal {
                f.say(2, "因为会笑裂。")
                diagnostics.update(batch, .sent)
                f.gate.handle(.sessionEnded(f.session, f.clock.now))
            }
            f.clock.advance(by: 301)
            if seal {
                // Even a timer callback that had already left the Gate
                // cannot turn an in-flight request into a closed draft.
                diagnostics.record(session: f.session, progress: .ended(batch: batch))
                #expect(diagnostics.summary.contains("已请求"))
                diagnostics.update(batch, .saved)
                #expect(diagnostics.summary.contains("已收藏"))
                #expect(diagnostics.summary.contains("已接收 2 轮"))
                #expect(!diagnostics.summary.contains("草稿已结束"))
            } else {
                #expect(await waitUntil { diagnostics.summary.contains("草稿已结束") })
                #expect(!diagnostics.summary.contains("等待续句"))
                #expect(!diagnostics.summary.contains("ms"))
            }
        }
    }
}
