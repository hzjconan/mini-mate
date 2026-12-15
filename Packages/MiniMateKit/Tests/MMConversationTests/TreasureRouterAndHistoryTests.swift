import Foundation
import MMCore
import Testing
@testable import MMConversation

@Suite("014 C1 意图路由与 C2 轻量避重历史")
struct TreasureRouterAndHistoryTests {
    private let baseDate = Date(timeIntervalSince1970: 1_770_000_000)

    @Test func markerTitleUsesTheSetupAndSkipsSensitiveOrMissingContent() {
        #expect(TreasureMarkerTitle.make(from: "当然可以！来个笑话：小猫走进了一家咖啡店。它要了一杯热牛奶。") == "小猫走进了一家咖啡店")
        #expect(TreasureMarkerTitle.make(from: "好呀，那我给你讲个冷笑话，为什么鸡蛋怕听笑话？因为会笑裂。") == "为什么鸡蛋怕听笑话？")
        #expect(TreasureMarkerTitle.make(from: "我来考考你。什么东西越洗越脏？谜底是水。") == "什么东西越洗越脏？")
        #expect(TreasureMarkerTitle.make(from: "好呀，给你讲个笑话。") == nil)
        #expect(TreasureMarkerTitle.make(from: "手机号码是13800000000。再见。") == nil)
        #expect(TreasureMarkerTitle.make(from: "小兔住院了。医生来了。") == nil)
        #expect(TreasureMarkerTitle.make(from: "谜底是月亮。") == nil)
        let long = String(repeating: "小熊", count: 30)
        #expect(TreasureMarkerTitle.make(from: long) == String(long.prefix(23)) + "…")
        let short = "一只小鸭子在河边散步"
        let title = TreasureMarkerTitle.make(from: short)
        #expect(title?.hasPrefix("一只小鸭子") == true && title?.hasSuffix("…") == true)
        #expect(title?.contains(short) == false)
    }

    @Test func legacyMarkerShowsOnlyRecoverableClues() {
        #expect(TreasureMarkerTitle.displayTitle("好呀，给你讲个关于程序员的冷笑话。") == "程序员的冷笑话")
        #expect(TreasureMarkerTitle.displayTitle("好呀，那我给你讲个冷笑话。") == "未保留内容线索")
        #expect(TreasureMarkerTitle.displayTitle("为什么鸡蛋怕听笑话？") == "为什么鸡蛋怕听笑话？")
        #expect(TreasureMarkerTitle.displayTitle(nil) == "未保留内容线索")
    }

    @Test func stopTellingDistinguishesLastPlaybackFromTitlesAndFeedback() {
        func recognize(_ text: String) -> TreasureTurnIntent {
            DefaultTreasureIntentRecognizer.recognize(.init(finalTranscript: text, lastDeliveredKind: .joke))
        }
        for (phrase, kind) in [
            ("这个笑话讲过很多次了，以后别讲了", TreasureKind.joke),
            ("这个笑话以后别讲了", .joke),
            ("这个笑话，你已经讲过好几次了，以后不要再讲了。", .joke),
            ("小瓜，以后别讲刚才那个故事了", .story),
            ("这条谜语，以后不要讲了吧", .riddle),
            ("刚刚那个脑筋急转弯别再讲了", .brainTeaser)
        ] {
            #expect(recognize(phrase) == .control(.stopTellingLast(kind: kind)))
        }
        for phrase in ["这个以后别讲了", "以后别讲这个"] {
            #expect(recognize(phrase) == .control(.stopTelling(cue: nil)))
        }
        for title in ["小鸭子过河", "这个笑话的秘密"] {
            #expect(recognize(title + "以后别讲了") == .control(.stopTelling(cue: title)))
        }
        #expect(recognize("《这个笑话》以后别讲了") == .control(.stopTelling(cue: "这个笑话")))
        #expect(recognize("这个笑话讲过很多次了") == .none)
    }

    private func fixedUUID(_ n: UInt8) -> UUID {
        UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
    }

    private func makeItem(
        id: UUID,
        kind: TreasureKind = .joke,
        recallPolicy: RecallPolicy = .automatic,
        lastUsedAt: Date? = nil,
        hasSource: Bool = true
    ) -> TreasureItemSnapshot {
        TreasureItemSnapshot(
            id: id,
            revision: 1,
            kind: kind,
            origin: .userShared,
            isExplicitlyUserOriginal: false,
            title: "笑话-\(id.uuidString.prefix(4))",
            body: "从前有只小猫学游泳。",
            answer: nil,
            hint: nil,
            structureKey: "key-\(id.uuidString)",
            createdAt: baseDate.addingTimeInterval(-30 * 86_400),
            updatedAt: baseDate.addingTimeInterval(-30 * 86_400),
            lastUsedAt: lastUsedAt,
            recallPolicy: recallPolicy,
            policyBeforeDisable: nil,
            sourceSessionID: fixedUUID(200),
            sourceTurnIDs: hasSource ? [fixedUUID(201)] : [],
            sourceExcerpt: hasSource ? "用户分享的原文" : "",
            sourceVersion: 1,
            assessmentStrategyVersion: "phase3-v1",
            isUserLiked: false,
            isCherished: false,
            sharedReferenceCount: 0,
            sharedReferenceSessionIDs: [],
            lastSharedReferenceSessionID: nil,
            mutualJoyfulInteractionCount: 0,
            lastInteractionAt: nil,
            lastChallengeResult: nil
        )
    }

    private func makeDelivery(
        playID: UUID,
        kind: TreasureKind = .joke,
        source: TreasureDeliverySource,
        primaryTreasureID: UUID? = nil,
        sourceRefs: [TreasureSourceRef] = [],
        startedAt: Date,
        completed: Bool = true,
        isDisabledMarker: Bool = false
    ) -> TreasureDeliverySnapshot {
        TreasureDeliverySnapshot(
            id: playID,
            playID: playID,
            kind: kind,
            source: source,
            primaryTreasureID: primaryTreasureID,
            sourceRefs: sourceRefs,
            structureKey: "sk-\(playID.uuidString)",
            contentHash: "ch-\(playID.uuidString)",
            startedAt: startedAt,
            completed: completed,
            isDisabledMarker: isDisabledMarker,
            safeShortTitle: nil
        )
    }

    @Test("C1 路由：无工具最终转写先到、首句先到迟到抑制、1秒工具超时与轮次校验、重复指令幂等")
    func c1SignalOrderingTimeoutAndDedup() {
        var router = TreasureTurnSignalRouter(
            toolTranscriptTimeout: 1.0,
            recognizer: DefaultTreasureIntentRecognizer.recognize
        )

        // 1. 无工具、无 <cmd:treasure>，仅 final transcript 先到即进入 .evaluateRecall
        let turn1 = fixedUUID(1)
        router.beginTurn(turnID: turn1, generation: 1)
        let action1 = router.receiveFinalTranscript("给我讲个笑话", at: baseDate, turnID: turn1, generation: 1)
        #expect(action1 == .evaluateRecall(.ordinary(kind: .joke, forceFresh: false), source: .finalTranscript))

        // 同轮重复 <cmd:treasure> 幂等忽略
        let dupTag1 = router.receiveCommandTag(at: baseDate.addingTimeInterval(0.1), turnID: turn1, generation: 1)
        #expect(dupTag1 == .ignore)

        // 2. 首句已占领 directStreaming，迟到娱乐返回 .discardLateEntertainment，迟到控制返回 .executeLateControl
        let turn2 = fixedUUID(2)
        router.beginTurn(turnID: turn2, generation: 2)
        #expect(router.claimDirectStreaming(turnID: turn2, generation: 2) == true)
        let lateEntertainment = router.receiveFinalTranscript("来个笑话", at: baseDate.addingTimeInterval(1), turnID: turn2, generation: 2)
        #expect(lateEntertainment == .discardLateEntertainment(source: .finalTranscript))
        let lateTag = router.receiveCommandTag(at: baseDate.addingTimeInterval(1.1), turnID: turn2, generation: 2)
        #expect(lateTag == .discardLateEntertainment(source: .commandTag))

        let turn2Ctrl = fixedUUID(3)
        router.beginTurn(turnID: turn2Ctrl, generation: 3)
        #expect(router.claimDirectStreaming(turnID: turn2Ctrl, generation: 3) == true)
        let lateControl = router.receiveFinalTranscript("以后别讲这个", at: baseDate.addingTimeInterval(2), turnID: turn2Ctrl, generation: 3)
        #expect(lateControl == .executeLateControl(.stopTelling(cue: nil), source: .finalTranscript))

        // 3. 仅工具信号无转写：挂起等待不执行；转写晚于工具 1.001s 超时丢弃
        let turn3 = fixedUUID(4)
        router.beginTurn(turnID: turn3, generation: 4)
        let toolWait = router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turn3,
                generation: 4,
                intent: .recall(.ordinary(kind: .joke, forceFresh: false)),
                receivedAt: baseDate
            )
        )
        #expect(toolWait == .ignore)
        let timedOutTranscript = router.receiveFinalTranscript(
            "嗯今天天气不错",
            at: baseDate.addingTimeInterval(1.001),
            turnID: turn3,
            generation: 4
        )
        #expect(timedOutTranscript == .ignore)

        // 4. 工具信号与转写在 1.0s 窗口内配对放行
        let turn4 = fixedUUID(5)
        router.beginTurn(turnID: turn4, generation: 5)
        #expect(router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turn4,
                generation: 5,
                intent: .recall(.ordinary(kind: .story, forceFresh: false)),
                receivedAt: baseDate
            )
        ) == .ignore)
        let paired = router.receiveFinalTranscript(
            "随便来点有意思的",
            at: baseDate.addingTimeInterval(0.95),
            turnID: turn4,
            generation: 5
        )
        #expect(paired == .evaluateRecall(.ordinary(kind: .story, forceFresh: false), source: .toolEvent))

        // 5. 同轮双 <cmd:treasure> 仅裁决一次
        let turn5 = fixedUUID(6)
        router.beginTurn(turnID: turn5, generation: 6)
        let firstTag = router.receiveCommandTag(at: baseDate, turnID: turn5, generation: 6)
        #expect(firstTag == .evaluateRecall(.ordinary(kind: .joke, forceFresh: false), source: .commandTag))
        let secondTag = router.receiveCommandTag(at: baseDate.addingTimeInterval(0.05), turnID: turn5, generation: 6)
        #expect(secondTag == .ignore)

        // 6. 跨轮 / 错代际迟到工具信号直接丢弃
        let staleTool = router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turn4,
                generation: 5,
                intent: .control(.doNotRemember),
                receivedAt: baseDate
            )
        )
        #expect(staleTool == .ignore)
        let wrongGenTool = router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turn5,
                generation: 99,
                intent: .control(.doNotRemember),
                receivedAt: baseDate
            )
        )
        #expect(wrongGenTool == .ignore)

        // 7. 用户分享起手、否定与日常"别记错了"不被误判
        #expect(DefaultTreasureIntentRecognizer.recognize(TreasureIntentSignalInput(finalTranscript: "我给你讲个笑话，今天公司发生件事")) == .none)
        #expect(DefaultTreasureIntentRecognizer.recognize(TreasureIntentSignalInput(finalTranscript: "别讲笑话了，我想安静会儿")) == .none)
        #expect(DefaultTreasureIntentRecognizer.recognize(TreasureIntentSignalInput(finalTranscript: "今天好开心")) == .none)
        #expect(DefaultTreasureIntentRecognizer.recognize(TreasureIntentSignalInput(finalTranscript: "你可别记错了时间")) == .none)
        #expect(DefaultTreasureIntentRecognizer.recognize(TreasureIntentSignalInput(finalTranscript: "别记这个")) == .control(.doNotRemember))

        // 8. 上一条是旧素材时，普通点播（非 forceFresh 措辞）自动置 forceFresh = true
        let nextContext = TreasureRouteContext(lastDeliveredKind: .joke, lastDeliveryUsedStoredSource: true)
        let turn6 = fixedUUID(7)
        router.beginTurn(turnID: turn6, generation: 7)
        let forcedFresh = router.receiveFinalTranscript("给我讲个笑话", at: baseDate, turnID: turn6, generation: 7, context: nextContext)
        #expect(forcedFresh == .evaluateRecall(.ordinary(kind: .joke, forceFresh: true), source: .finalTranscript))
    }

    @Test("C1 互斥：005/009/011 独占态优先且 SongCoordinator 静默忽略 .treasure")
    func c1MutualExclusionWith005_009_011() async {
        var router = TreasureTurnSignalRouter()
        let turnID = fixedUUID(20)
        router.beginTurn(turnID: turnID, generation: 1)

        // 收到拍照/唱歌等独占信号
        router.markExclusiveFlow(turnID: turnID, generation: 1)
        #expect(router.currentOwnership == .yieldedToExclusiveFlow)
        #expect(router.receiveFinalTranscript("讲个笑话", at: baseDate, turnID: turnID, generation: 1) == .ignore)
        #expect(router.receiveCommandTag(at: baseDate, turnID: turnID, generation: 1) == .ignore)
        #expect(router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turnID,
                generation: 1,
                intent: .recall(.ordinary(kind: .joke, forceFresh: false)),
                receivedAt: baseDate,
                requiresTranscriptMatch: false
            )
        ) == .ignore)

        // 初始即处于独占流程（如问候/唱歌/静音/holdReplies）
        let turn2 = fixedUUID(21)
        router.beginTurn(turnID: turn2, generation: 2, isExclusiveFlowActive: true)
        #expect(router.currentOwnership == .yieldedToExclusiveFlow)
        #expect(router.receiveFinalTranscript("再来一个", at: baseDate, turnID: turn2, generation: 2) == .ignore)

        // SongCoordinator 收到 .assistantCommand(.treasure) 零状态变化
        let now = baseDate
        let coordinator = SongCoordinator(
            capability: .available,
            composer: nil,
            renderer: nil,
            store: nil,
            contextSource: { req, _ in
                SongCompositionContext(
                    request: req,
                    recentTurns: [],
                    memoryItems: [],
                    memorySummaries: [],
                    dominantMood: nil,
                    recentThemes: [],
                    now: now,
                    timeZone: .current
                )
            },
            clock: SystemClock()
        )
        await coordinator.feed(.assistantCommand(.treasure))
        let diag = await coordinator.currentDiagnostics()
        #expect(diag.phase == .idle)
    }

    @Test("C2 轻量历史：跨会话近两次来源排除、新作占格、空箱、强制换新与点名重听例外")
    func c2RecentTwoExclusionAndExceptions() {
        let idA = fixedUUID(31)
        let idB = fixedUUID(32)
        let idC = fixedUUID(33)
        let idDisabled = fixedUUID(34)

        // 持久化交付：t0 用了 A+B（多源），t1 是新作（无来源但占 1 格），t2 用了 C
        let d0 = makeDelivery(
            playID: fixedUUID(41),
            kind: .joke,
            source: .adaptation,
            primaryTreasureID: idA,
            sourceRefs: [
                TreasureSourceRef(treasureID: idA, revision: 1),
                TreasureSourceRef(treasureID: idB, revision: 1),
            ],
            startedAt: baseDate.addingTimeInterval(10)
        )
        let d1Fresh = makeDelivery(
            playID: fixedUUID(42),
            kind: .joke,
            source: .fresh,
            primaryTreasureID: nil,
            sourceRefs: [],
            startedAt: baseDate.addingTimeInterval(20)
        )
        let d2 = makeDelivery(
            playID: fixedUUID(43),
            kind: .joke,
            source: .userRetell,
            primaryTreasureID: idC,
            sourceRefs: [TreasureSourceRef(treasureID: idC, revision: 1)],
            startedAt: baseDate.addingTimeInterval(30)
        )
        // 另一类型（story）不污染 joke 窗口
        let dStory = makeDelivery(
            playID: fixedUUID(44),
            kind: .story,
            source: .userRetell,
            primaryTreasureID: idA,
            sourceRefs: [TreasureSourceRef(treasureID: idA, revision: 1)],
            startedAt: baseDate.addingTimeInterval(40)
        )

        // 近两次 joke 交付是 [d2(C), d1Fresh(空)] → A/B 已被新作占格挤出，仅排除 C
        let excludedWithFresh = TreasureRecentHistory.excludedSourceIDs(
            in: [d0, d1Fresh, d2, dStory],
            kind: .joke,
            limit: 2
        )
        #expect(excludedWithFresh == [idC])
        #expect(TreasureRecentHistory.wasLastDeliveryStoredSource(in: [d0, d1Fresh, d2, dStory], kind: .joke) == true)
        #expect(TreasureRecentHistory.wasLastDeliveryStoredSource(in: [d0, d1Fresh], kind: .joke) == false)

        // 若只有 d0(A+B) 与 d2(C)，近两次多来源全部展开排除 {A, B, C}
        let excludedMulti = TreasureRecentHistory.excludedSourceIDs(in: [d0, d2], kind: .joke, limit: 2)
        #expect(excludedMulti == [idA, idB, idC])

        // 空箱允许集为空
        let emptyAllowed = TreasurePolicyHost.filterAllowedCandidates(
            request: .ordinary(kind: .joke, forceFresh: false),
            snapshot: .empty,
            strategyVersion: "phase3-v1",
            now: baseDate
        )
        #expect(emptyAllowed.isEmpty)

        // 强制换新返回空允许集
        let itemA = makeItem(id: idA, kind: .joke, recallPolicy: .automatic)
        let itemDisabled = makeItem(id: idDisabled, kind: .joke, recallPolicy: .disabled)
        let snap = TreasureSnapshot(
            libraryVersion: 5,
            items: [itemA, itemDisabled],
            deliveries: [d0, d1Fresh],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        let forcedEmpty = TreasurePolicyHost.filterAllowedCandidates(
            request: .ordinary(kind: .joke, forceFresh: true),
            snapshot: snap,
            strategyVersion: "phase3-v1",
            now: baseDate
        )
        #expect(forcedEmpty.isEmpty)

        // 点名/重听可越过冷却与近期窗，但 .disabled / 已删 / 本地抑制一律拒绝
        let recentItem = makeItem(id: idC, kind: .joke, recallPolicy: .explicitOnly, lastUsedAt: baseDate.addingTimeInterval(-60))
        let repeatSnap = TreasureSnapshot(
            libraryVersion: 6,
            items: [recentItem, itemDisabled],
            deliveries: [d2],
            preferences: [],
            invitationState: TreasureInvitationStateSnapshot()
        )
        #expect(TreasureRecentHistory.isItemAvailableForNamedRepeat(idC, in: repeatSnap, suppressedTreasureIDs: [])?.id == idC)
        #expect(TreasureRecentHistory.isItemAvailableForNamedRepeat(idC, in: repeatSnap, suppressedTreasureIDs: [idC]) == nil)
        #expect(TreasureRecentHistory.isItemAvailableForNamedRepeat(idDisabled, in: repeatSnap, suppressedTreasureIDs: []) == nil)
        #expect(TreasureRecentHistory.isItemAvailableForNamedRepeat(fixedUUID(99), in: repeatSnap, suppressedTreasureIDs: []) == nil)

        // 新作 "再讲一遍" 撤销与会话缓存失效
        var history = TreasureRecentHistory()
        let freshCache = TreasureCompletedFreshCache(
            playID: d1Fresh.playID,
            kind: .joke,
            text: "这是一则完整讲完的新笑话。",
            emotion: .playful,
            libraryVersionAtCompletion: 5
        )
        history.recordCompletedFresh(freshCache)
        #expect(history.lastCompletedFresh == freshCache)
        #expect(TreasureRecentHistory.isPlayIDDisabledOrMissing(d1Fresh.playID, in: snap, suppressedPlayIDs: []) == false)
        #expect(TreasureRecentHistory.isPlayIDDisabledOrMissing(d1Fresh.playID, in: snap, suppressedPlayIDs: [d1Fresh.playID]) == true)

        history.invalidate(treasureID: nil, playID: d1Fresh.playID)
        #expect(history.lastCompletedFresh == nil)
    }

    @Test("P1-3 回归：普通聊天防误触、<cmd:treasure> 先到转写后到升级、工具信号不可绕过 1 秒转写配对")
    func p13IntentTighteningProvisionalTagUpgradeAndMandatoryToolPairing() {
        // 1. 普通聊天反例：无娱乐上下文时绝不误触控制/换新/重听
        let ordinaryCounterExamples = [
            "我忘记带伞了",
            "忘记带伞了",
            "忘记关灯了",
            "我忘了带钥匙",
            "帮我换一个话题",
            "换个地方吃吧",
            "刚才那句话再说一遍",
            "我没听清再说一遍",
            "换一个方式试试",
            "再来一个苹果",
            "这个地方我听过了",
        ]
        for text in ordinaryCounterExamples {
            let intent = DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: text)
            )
            #expect(intent == .none, "普通聊天不应误触: \(text)")
        }

        // 即使有娱乐上下文，非娱乐换题与复述普通话语也不误触
        let ctxWithHistory = TreasureIntentSignalInput(
            finalTranscript: "帮我换一个话题",
            lastDeliveredKind: .joke,
            hasRepeatableTreasure: true
        )
        #expect(DefaultTreasureIntentRecognizer.recognize(ctxWithHistory) == .none)
        let ctxOrdinaryRepeat = TreasureIntentSignalInput(
            finalTranscript: "刚才那句话再说一遍",
            lastDeliveredKind: .joke,
            hasRepeatableTreasure: true
        )
        #expect(DefaultTreasureIntentRecognizer.recognize(ctxOrdinaryRepeat) == .none)

        // 有娱乐上下文时，泛指 "再来一个" / "再说一遍" 正常命中；明确 "忘掉这个" / "把刚才那个忘掉" / "再讲一遍" 正常命中
        #expect(
            DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: "再来一个", lastDeliveredKind: .story)
            ) == .recall(.ordinary(kind: .story, forceFresh: true))
        )
        #expect(
            DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: "再说一遍", hasRepeatableTreasure: true)
            ) == .repeatLast
        )
        #expect(
            DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: "再讲一遍")
            ) == .repeatLast
        )
        #expect(
            DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: "忘掉这个")
            ) == .control(.forget(cue: nil))
        )
        #expect(
            DefaultTreasureIntentRecognizer.recognize(
                TreasureIntentSignalInput(finalTranscript: "把刚才那个忘掉")
            ) == .control(.forget(cue: nil))
        )

        // 2. <cmd:treasure> 先到触发临时 recall 后，同轮明确 "再讲一遍" 最终转写后到必须升级为 .executeRepeatLast
        var router = TreasureTurnSignalRouter(toolTranscriptTimeout: 1.0)
        let turnUpgrade = fixedUUID(50)
        router.beginTurn(turnID: turnUpgrade, generation: 1)
        let provisional = router.receiveCommandTag(
            at: baseDate,
            turnID: turnUpgrade,
            generation: 1,
            context: TreasureRouteContext(lastDeliveredKind: .joke, hasRepeatableTreasure: true)
        )
        #expect(provisional == .evaluateRecall(.ordinary(kind: .joke, forceFresh: false), source: .commandTag))
        let upgraded = router.receiveFinalTranscript(
            "再讲一遍",
            at: baseDate.addingTimeInterval(0.2),
            turnID: turnUpgrade,
            generation: 1,
            context: TreasureRouteContext(lastDeliveredKind: .joke, hasRepeatableTreasure: true)
        )
        #expect(upgraded == .executeRepeatLast(source: .composite))

        // <cmd:treasure> 先到，后到同轮最终转写为用户分享（识别为 .none）→ 必须返回 .releaseProvisionalRecall
        let turnRelease = fixedUUID(51)
        router.beginTurn(turnID: turnRelease, generation: 2)
        let provisional2 = router.receiveCommandTag(at: baseDate, turnID: turnRelease, generation: 2)
        #expect(provisional2 == .evaluateRecall(.ordinary(kind: .joke, forceFresh: false), source: .commandTag))
        let released = router.receiveFinalTranscript(
            "我给你讲个笑话，今天路上看到只小狗",
            at: baseDate.addingTimeInterval(0.2),
            turnID: turnRelease,
            generation: 2
        )
        #expect(released == .releaseProvisionalRecall)

        // 3. requiresTranscriptMatch: false 绝不可绕过 C1 强制的 1 秒转写配对
        let turnToolBypass = fixedUUID(52)
        router.beginTurn(turnID: turnToolBypass, generation: 3)
        let withoutTranscript = router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turnToolBypass,
                generation: 3,
                intent: .recall(.ordinary(kind: .joke, forceFresh: false)),
                receivedAt: baseDate,
                requiresTranscriptMatch: false
            )
        )
        #expect(withoutTranscript == .ignore)

        // 转写晚于工具 1.05s 同样被拒绝
        let lateTranscript = router.receiveFinalTranscript(
            "嗯今天天气真好",
            at: baseDate.addingTimeInterval(1.05),
            turnID: turnToolBypass,
            generation: 3
        )
        #expect(lateTranscript == .ignore)

        // 转写在 1.0s 内到达才放行
        let turnToolPaired = fixedUUID(53)
        router.beginTurn(turnID: turnToolPaired, generation: 4)
        #expect(router.receiveToolSignal(
            TreasureToolSignal(
                turnID: turnToolPaired,
                generation: 4,
                intent: .recall(.ordinary(kind: .riddle, forceFresh: false)),
                receivedAt: baseDate,
                requiresTranscriptMatch: false
            )
        ) == .ignore)
        let pairedAction = router.receiveFinalTranscript(
            "猜点好玩的",
            at: baseDate.addingTimeInterval(0.5),
            turnID: turnToolPaired,
            generation: 4
        )
        #expect(pairedAction == .evaluateRecall(.ordinary(kind: .riddle, forceFresh: false), source: .toolEvent))
    }
}
