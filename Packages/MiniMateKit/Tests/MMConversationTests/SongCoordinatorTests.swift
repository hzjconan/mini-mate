import Foundation
import MMAudio
import MMConversation
import MMCore
import Testing

@Suite("SongCoordinator Tests (T040)")
struct SongCoordinatorTests {

    // MARK: - Helpers

    private static func makeDraft(
        title: String = "窗边的风",
        emotion: EmotionTag = .happy,
        source: SongThemeSource = .explicit,
        themeKey: String = "explicit.wind",
        usedMemoryIDs: [UUID] = []
    ) -> SongDraft {
        SongDraft(
            title: title,
            lyrics: [
                "微风轻轻吹过窗台",
                "暖暖阳光照在肩头",
                "小瓜陪你慢慢往前",
                "今天也要开开心心",
            ],
            songEmotion: emotion,
            tempo: .lively,
            styleHint: "轻快童谣",
            introLine: "好啦，我给你写了一首《\(title)》，听我唱吧！",
            reasonLine: "你想听一首轻松的歌，我就给你写啦。",
            themeSource: source,
            themeKey: themeKey,
            usedMemoryIDs: usedMemoryIDs
        )
    }

    private actor FakeCoordinatorEngine: ConversationEngine {
        nonisolated let events: AsyncStream<ConversationEvent>
        private let eventContinuation: AsyncStream<ConversationEvent>.Continuation

        private let composingCallsBox = LockedBox<[Bool]>([])
        var composingCalls: [Bool] { composingCallsBox.get() }
        var performRequests: [SongPerformanceRequest] = []
        var notices: [SongNotice] = []
        var nextPerformResults: [SongPlaybackResult] = []
        var defaultPerformOutcome: SongPerformanceOutcome = .completed
        var waitContinuations: [UUID: CheckedContinuation<SongPerformanceOutcome?, Never>] = [:]
        var holdWaitForSongEnd = false
        private let clock: any MMCore.Clock

        init(clock: any MMCore.Clock = SystemClock()) {
            self.clock = clock
            var cont: AsyncStream<ConversationEvent>.Continuation!
            self.events = AsyncStream { cont = $0 }
            self.eventContinuation = cont
        }

        func start(context: SessionContext) async throws {}
        nonisolated func setGazeDecision(_ decision: GazeGateDecision) {}
        nonisolated func setMuted(_ muted: Bool) {}
        nonisolated func interrupt() {}
        nonisolated func holdReplies() {}
        nonisolated func releaseReplies(discardingTurnsStartedBefore t: TimeInterval) {}
        func stop() async {}

        nonisolated func setSongComposing(_ composing: Bool) {
            composingCallsBox.mutate { $0.append(composing) }
        }

        func enqueuePerformResults(_ results: [SongPlaybackResult]) {
            nextPerformResults.append(contentsOf: results)
        }

        func setHoldWaitForSongEnd(_ hold: Bool) {
            holdWaitForSongEnd = hold
        }

        func setDefaultPerformOutcome(_ outcome: SongPerformanceOutcome) {
            defaultPerformOutcome = outcome
        }

        func finishSong(_ songID: UUID, outcome: SongPerformanceOutcome) {
            if let cont = waitContinuations.removeValue(forKey: songID) {
                cont.resume(returning: outcome)
            }
        }

        func performSong(_ request: SongPerformanceRequest) async -> SongPlaybackResult {
            performRequests.append(request)
            if !nextPerformResults.isEmpty {
                return nextPerformResults.removeFirst()
            }
            return .started(songID: request.songID)
        }

        func waitForSongEnd(_ songID: UUID) async -> SongPerformanceOutcome? {
            if holdWaitForSongEnd {
                return await withCheckedContinuation { cont in
                    waitContinuations[songID] = cont
                }
            }
            return defaultPerformOutcome
        }

        func performSongNotice(_ notice: SongNotice) async -> SongPlaybackResult {
            notices.append(notice)
            return .started(songID: UUID())
        }
    }

    private static func waitUntil(
        timeout: Duration = .seconds(3),
        condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return await condition()
    }

    // MARK: - CO-9: Action Mapping

    @Test("CO-9 情绪到开场/收尾动作映射")
    func actionMapping() {
        #expect(SongCoordinator.actions(for: .happy) == (.wave, .heart))
        #expect(SongCoordinator.actions(for: .playful) == (.wave, .heart))
        #expect(SongCoordinator.actions(for: .gentle) == (.nod, .heart))
        #expect(SongCoordinator.actions(for: .concerned) == (.nod, .heart))
        #expect(SongCoordinator.actions(for: .neutral) == (.nod, .nod))
        #expect(SongCoordinator.actions(for: .surprised) == (.nod, .nod))
        #expect(SongCoordinator.actions(for: .shy) == (.nod, .nod))
    }

    // MARK: - SongCancelIntentMatcher

    @Test("明确喊停词匹配正负例：普通闲聊不误触取消")
    func cancelIntentMatcher() {
        // 正例
        #expect(SongCancelIntentMatcher.matches("别唱了"))
        #expect(SongCancelIntentMatcher.matches("小瓜，不唱了吧"))
        #expect(SongCancelIntentMatcher.matches("取消唱歌"))
        #expect(SongCancelIntentMatcher.matches("算了，不唱了！"))
        #expect(SongCancelIntentMatcher.matches("不要写了，先聊天"))
        #expect(SongCancelIntentMatcher.matches("停止写歌"))

        // 负例（普通聊天 / 催问 / 唱歌请求本身）
        #expect(!SongCancelIntentMatcher.matches("好呀"))
        #expect(!SongCancelIntentMatcher.matches("写好了吗？"))
        #expect(!SongCancelIntentMatcher.matches("你今天开心吗"))
        #expect(!SongCancelIntentMatcher.matches("给我唱首歌"))
        #expect(!SongCancelIntentMatcher.matches("我想听一首关于下雨的歌"))
        #expect(!SongCancelIntentMatcher.matches("停一下，我接个电话"))
    }

    // MARK: - CO-2 & CO-7 & CO-10: Happy Path, Transcript Wait, Persistence & Composing Cue Latency

    @Test("CO-2/CO-7/CO-10 等待最终转写、≤300ms 进入思考姿态、首块入队后落盘并在完成时标记 completedOnce")
    func happyPathWaitsForTranscriptAndPersists() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        await engine.setHoldWaitForSongEnd(true)
        let store = InMemorySongBookStore()

        let capturedContext = LockedBox<SongCompositionContext?>(nil)
        let composer = FakeSongComposer { _, context, _ in
            capturedContext.set(context)
            return Self.makeDraft(title: "雨后彩虹", emotion: .happy, source: .explicit)
        }
        let renderer = FakeSongRenderer(durationSeconds: 8.0, delay: .milliseconds(20))

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { request, turns in
                SongCompositionContext(request: request, recentTurns: turns, now: clock.now)
            },
            clock: clock,
            transcriptWait: .milliseconds(400),
            readyBreathDelay: .milliseconds(20),
            readyMaxWait: .seconds(5),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        // 先触发 <cmd:sing>，再延迟 40ms 送入最终转写（CO-2）
        await coordinator.feed(.userSpeechStarted)
        await coordinator.feed(.userEmotion(.happy))
        await coordinator.feed(.assistantCommand(.sing))

        let enteredComposing = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .composing
        }
        #expect(enteredComposing)
        let composingCalls = await engine.composingCalls
        #expect(composingCalls.first == true)

        try? await Task.sleep(for: .milliseconds(40))
        await coordinator.feed(.userTranscript("给我唱一首雨后彩虹的歌", isFinal: true))

        // 等待进入 performing 并检查首块后已入库且 completedOnce == false（CO-7）
        let enteredPerforming = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .performing
        }
        #expect(enteredPerforming)

        let reqs = await engine.performRequests
        #expect(reqs.count == 1)
        let songID = try #require(reqs.first?.songID)
        #expect(reqs.first?.openingAction == .wave)
        #expect(reqs.first?.closingAction == .heart)

        let recordsDuring = try store.list()
        #expect(recordsDuring.count == 1)
        #expect(recordsDuring.first?.id == songID)
        #expect(recordsDuring.first?.completedOnce == false)
        #expect(capturedContext.get()?.request.requestTranscript == "给我唱一首雨后彩虹的歌")
        #expect(await coordinator.currentDiagnostics().transcriptMissing == false)

        // 演唱自然完成 → completedOnce = true，回到 idle
        await engine.finishSong(songID, outcome: .completed)
        let backToIdle = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .idle
        }
        #expect(backToIdle)
        let recordsAfter = try store.list()
        #expect(recordsAfter.first?.completedOnce == true)
    }

    @Test("CO-2 转写等待超时后以 nil 继续并标记 transcriptMissing")
    func transcriptWaitTimeoutSetsFlagAndContinues() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()
        let composer = FakeSongComposer { brief, _, _ in
            Self.makeDraft(title: "午后热茶", emotion: .gentle, source: brief.requiredSource)
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { request, turns in
                SongCompositionContext(request: request, recentTurns: turns, now: clock.now)
            },
            clock: clock,
            transcriptWait: .milliseconds(60),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.userSpeechStarted)
        await coordinator.feed(.assistantCommand(.sing))

        let done = await Self.waitUntil {
            let count = await engine.performRequests.count
            let phase = await coordinator.currentDiagnostics().phase
            return count == 1 && phase == .idle
        }
        #expect(done)
        #expect(await coordinator.currentDiagnostics().transcriptMissing == true)
    }

    // MARK: - CO-4: Concurrency Ignore

    @Test("CO-4 进行中收到重复 sing 指令直接忽略，不并发启动第二首")
    func ignoresConcurrentSingWhileActive() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let composeCount = LockedBox(0)
        let composer = FakeSongComposer { _, _, _ in
            composeCount.mutate { $0 += 1 }
            try await Task.sleep(for: .milliseconds(120))
            return Self.makeDraft()
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: InMemorySongBookStore(),
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.userTranscript("给我唱首阳光的歌", isFinal: true))
        await coordinator.feed(.assistantCommand(.sing))
        let started = await Self.waitUntil { await coordinator.currentDiagnostics().phase == .composing }
        #expect(started)

        // 并发再次发 sing → 忽略
        await coordinator.feed(.assistantCommand(.sing))

        let finished = await Self.waitUntil {
            let performed = await engine.performRequests.count
            let phase = await coordinator.currentDiagnostics().phase
            return performed == 1 && phase == .idle
        }
        #expect(finished)
        #expect(composeCount.get() == 1)
    }

    // MARK: - CO-5 (High Tolerance): Normal Chat / Detach Does NOT Cancel; Explicit Cancel / Mute / Offline DOES Cancel

    @Test("CO-5 高宽容度：准备期普通聊天与离页解绑引擎不取消，写好后等待对话结束+换气停顿再开唱")
    func normalChatAndDetachDoNotCancelAndReadyWaitsForIdle() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine1 = FakeCoordinatorEngine(clock: clock)
        let engine2 = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()

        let composer = FakeSongComposer { _, _, _ in
            try await Task.sleep(for: .milliseconds(80))
            return Self.makeDraft(title: "星光晚安", emotion: .gentle)
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0, delay: .milliseconds(80))

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(50),
            readyMaxWait: .seconds(5),
            readyPollInterval: .milliseconds(15)
        )
        await coordinator.attachEngine(engine1)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.userTranscript("唱首星光晚安的歌", isFinal: true))
        await coordinator.feed(.assistantCommand(.sing))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .composing })

        // 1) 准备期间用户正常闲聊（userSpeechStarted + 普通转写）→ 不取消！
        await coordinator.feed(.userSpeechStarted)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: false))
        await coordinator.feed(.userTranscript("写好了吗小瓜？", isFinal: true))

        // 2) 模拟用户临时进入设置页（离页 + 解绑 engine1）→ 仍不取消！
        await coordinator.updateEngineReadiness(SongEngineReadiness(
            isEngineAttached: false,
            isAvatarScreenVisible: false,
            isTurnIdle: false
        ))
        await coordinator.detachEngine()

        // 等待后台写词+渲染完成进入 readyToPerform
        let reachedReady = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .readyToPerform
        }
        #expect(reachedReady)
        #expect(await engine1.performRequests.isEmpty)

        // 3) 用户回到形象页、新引擎 engine2 连上，但此时仍在回应用户（isTurnIdle = false）
        await coordinator.attachEngine(engine2)
        await coordinator.updateEngineReadiness(SongEngineReadiness(
            isEngineAttached: true,
            isAvatarScreenVisible: true,
            isTurnIdle: false
        ))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(await coordinator.currentDiagnostics().phase == .readyToPerform)
        #expect(await engine2.performRequests.isEmpty)

        // 4) 对话轮结束回到空闲 → 50ms 换气停顿后自动由 engine2 开唱
        await coordinator.updateEngineReadiness(SongEngineReadiness(
            isEngineAttached: true,
            isAvatarScreenVisible: true,
            isTurnIdle: true
        ))

        let performedOnEngine2 = await Self.waitUntil {
            let count = await engine2.performRequests.count
            let phase = await coordinator.currentDiagnostics().phase
            return count == 1 && phase == .idle
        }
        #expect(performedOnEngine2)
        #expect(try store.list().count == 1)
    }

    @Test("CO-5 明确喊停语音、静音或切离线时取消准备、不写歌本、不播说明")
    func explicitCancelMuteAndOfflineCancelCleanly() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()

        let composer = FakeSongComposer { _, _, _ in
            try await Task.sleep(for: .seconds(5))
            return Self.makeDraft()
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        // 场景 A：明确喊停语音
        await coordinator.feed(.userTranscript("给我唱首歌", isFinal: true))
        await coordinator.feed(.assistantCommand(.sing))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .composing })

        await coordinator.feed(.userTranscript("算了别唱了", isFinal: true))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .idle })
        #expect(await coordinator.currentDiagnostics().lastCancelReason == .userCancelled)
        #expect(try store.list().isEmpty)
        #expect(await engine.notices.isEmpty)

        // 场景 B：静音取消
        await coordinator.feed(.assistantCommand(.sing))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .composing })
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isMuted: true))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .idle })
        #expect(await coordinator.currentDiagnostics().lastCancelReason == .muted)
        #expect(await engine.notices.isEmpty)

        // 场景 C：切离线取消
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isMuted: false))
        await coordinator.feed(.assistantCommand(.sing))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .composing })
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isOffline: true))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .idle })
        #expect(await coordinator.currentDiagnostics().lastCancelReason == .offline)
        #expect(await engine.notices.isEmpty)
    }

    // MARK: - CO-6 & CMD-3: Failures & Unavailable

    @Test("CO-6 创作失败时空闲态播 compositionFailed；忙时静默不播")
    func compositionFailureNoticeAndSilentWhenBusy() async {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let composeCalls = LockedBox(0)
        let composer = FakeSongComposer { _, _, _ in
            composeCalls.mutate { $0 += 1 }
            throw SongCompositionError.validationFailed([.lineCount])
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: InMemorySongBookStore(),
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: true))

        await coordinator.feed(.assistantCommand(.sing))
        let done1 = await Self.waitUntil {
            let phase = await coordinator.currentDiagnostics().phase
            let notices = await engine.notices
            return phase == .idle && notices == [.compositionFailed]
        }
        #expect(done1)
        #expect(await coordinator.currentDiagnostics().lastViolations == [.lineCount])

        // 忙时失败静默
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: false))
        await coordinator.feed(.assistantCommand(.sing))
        let done2 = await Self.waitUntil {
            let phase = await coordinator.currentDiagnostics().phase
            return composeCalls.get() == 2 && phase == .idle
        }
        #expect(done2)
        await Task.yield()
        #expect(await engine.notices == [.compositionFailed]) // 仍是 1 次，没有新增
    }

    @Test("CMD-3 能力不可用时收到 sing 播 unavailable")
    func unavailableCapabilityPlaysNotice() async {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let coordinator = SongCoordinator(
            capability: .unavailable(.rendererUnavailable),
            composer: nil,
            renderer: nil,
            store: nil,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.assistantCommand(.sing))
        let played = await Self.waitUntil { await engine.notices == [.unavailable] }
        #expect(played)
    }

    @Test("readyToPerform 前台持续忙超时后静默退场且不写歌本不播失败说明")
    func readyToPerformTimeoutCancelsSilently() async throws {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()
        let composer = FakeSongComposer { _, _, _ in Self.makeDraft() }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(20),
            readyMaxWait: .milliseconds(120),
            readyPollInterval: .milliseconds(15)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: false))

        await coordinator.feed(.assistantCommand(.sing))
        let timedOut = await Self.waitUntil {
            await coordinator.currentDiagnostics().lastCancelReason == .readyTimeout
        }
        #expect(timedOut)
        #expect(await coordinator.currentDiagnostics().phase == .idle)
        #expect(try store.list().isEmpty)
        #expect(await engine.notices.isEmpty)
    }

    // MARK: - US2 (T047): Theme Selection via SongBook, Sensitive Filtering & Calm Fallback

    @Test("T047 recentThemes 由歌本自动提供并在无主题创作中排除已唱主题")
    func storeRecentThemesExcludePreviouslyPerformedTheme() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: now)
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()

        // 歌本中已有一首刚唱过的 pet.tuanzi
        let existingDraft = Self.makeDraft(
            title: "橘猫团子",
            emotion: .happy,
            source: .memory,
            themeKey: "pet.tuanzi"
        )
        let existingAudio = try await FakeSongRenderer(durationSeconds: 6.0).render(
            existingDraft,
            voiceID: "default",
            timeout: .seconds(5)
        )
        let existingRecord = SongRecord(
            id: UUID(),
            title: existingDraft.title,
            lyrics: existingDraft.lyrics,
            introLine: existingDraft.introLine,
            reasonLine: existingDraft.reasonLine,
            themeSource: .memory,
            themeKey: "pet.tuanzi",
            songEmotion: .happy,
            createdAt: now.addingTimeInterval(-3600),
            firstPerformedAt: now.addingTimeInterval(-3600),
            lastPerformedAt: now.addingTimeInterval(-3600),
            completedOnce: true,
            duration: existingAudio.duration,
            audioFileName: "existing.wav",
            provenance: SongProvenance(
                promptVersion: "song-compose-v1",
                composerModel: "test",
                rendererRouteID: existingAudio.routeID,
                voiceID: existingAudio.voiceID,
                audioSHA256: existingAudio.sha256,
                generatedAt: now.addingTimeInterval(-3600)
            )
        )
        try store.insert(existingRecord, audio: existingAudio.chunk)

        let catID = UUID()
        let badmintonID = UUID()
        let capturedBrief = LockedBox<SongBrief?>(nil)
        let composer = FakeSongComposer { brief, _, _ in
            capturedBrief.set(brief)
            return Self.makeDraft(
                title: "球场加油",
                emotion: .happy,
                source: brief.requiredSource,
                themeKey: "sport.badminton",
                usedMemoryIDs: [badmintonID]
            )
        }
        let renderer = FakeSongRenderer(durationSeconds: 6.0)

        // contextSource 故意不填 recentThemes，验证 SongCoordinator 自动从 store 补齐
        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: renderer,
            store: store,
            contextSource: { req, turns in
                SongCompositionContext(
                    request: req,
                    recentTurns: turns,
                    memoryItems: [
                        SongMemoryItem(id: catID, category: "event", key: "pet.tuanzi", content: "家里养了橘猫团子", lastConfirmedAt: now),
                        SongMemoryItem(id: badmintonID, category: "event", key: "sport.badminton", content: "周末去打羽毛球比赛", lastConfirmedAt: now.addingTimeInterval(-600)),
                    ],
                    recentThemes: [],
                    now: now
                )
            },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.userTranscript("给我唱首歌", isFinal: true))
        await coordinator.feed(.assistantCommand(.sing))

        let done = await Self.waitUntil {
            let performed = await engine.performRequests.count
            let phase = await coordinator.currentDiagnostics().phase
            return performed == 1 && phase == .idle
        }
        #expect(done)

        let brief = try #require(capturedBrief.get())
        #expect(brief.requiredSource == .memory)
        #expect(brief.excludedThemeKeys.contains("pet.tuanzi"))
        #expect(!brief.allowedMemoryIDs.contains(catID))
        #expect(brief.allowedMemoryIDs.contains(badmintonID))
        #expect(await coordinator.currentDiagnostics().lastDraftThemeKey == "sport.badminton")
    }

    @Test("T047 contextSource 转换后的敏感事实被过滤，仅普通记忆进入 brief 与 detailPool")
    func sensitiveFactsFromContextSourceAreFilteredOut() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: now)
        let sensitiveIDs = [UUID(), UUID(), UUID()]
        let safeCatID = UUID()
        let safeSportID = UUID()

        let capturedBrief = LockedBox<SongBrief?>(nil)
        let composer = FakeSongComposer { brief, _, _ in
            capturedBrief.set(brief)
            return Self.makeDraft(
                title: "团子晒太阳",
                emotion: .gentle,
                source: brief.requiredSource,
                themeKey: "pet.tuanzi",
                usedMemoryIDs: [safeCatID]
            )
        }

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: InMemorySongBookStore(),
            contextSource: { req, turns in
                SongCompositionContext(
                    request: req,
                    recentTurns: turns,
                    memoryItems: [
                        SongMemoryItem(id: sensitiveIDs[0], category: "event", key: "death.grandma", content: "外婆上周去世了", lastConfirmedAt: now),
                        SongMemoryItem(id: sensitiveIDs[1], category: "event", key: "health.surgery", content: "下周要做手术", lastConfirmedAt: now),
                        SongMemoryItem(id: sensitiveIDs[2], category: "relationship", key: "breakup.recent", content: "刚分手很难过", lastConfirmedAt: now),
                        SongMemoryItem(id: safeCatID, category: "relationship", key: "pet.tuanzi", content: "家里有橘猫团子", lastConfirmedAt: now),
                        SongMemoryItem(id: safeSportID, category: "event", key: "sport.badminton", content: "周末羽毛球比赛", lastConfirmedAt: now),
                    ],
                    now: now
                )
            },
            clock: clock
        )

        let result = await coordinator.previewComposeOnly(transcript: nil)
        guard case .success = result else {
            Issue.record("预期创作预览成功")
            return
        }

        let brief = try #require(capturedBrief.get())
        #expect(brief.requiredSource == .memory)
        for sid in sensitiveIDs {
            #expect(!brief.allowedMemoryIDs.contains(sid))
        }
        #expect(brief.allowedMemoryIDs.contains(safeCatID))
        #expect(brief.allowedMemoryIDs.contains(safeSportID))
        #expect(!brief.detailPool.contains { $0.contains("去世") || $0.contains("手术") || $0.contains("分手") })
        #expect(!brief.candidates.contains { $0.summary.contains("去世") || $0.summary.contains("手术") || $0.summary.contains("分手") })
    }

    @Test("T047 calm 情绪不抢占 mood，落到下一级 memory 并附带轻松温暖方向")
    func calmEmotionFallsThroughToNextSource() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: now)
        let safeMemID = UUID()
        let capturedBrief = LockedBox<SongBrief?>(nil)
        let composer = FakeSongComposer { brief, _, _ in
            capturedBrief.set(brief)
            return Self.makeDraft(
                title: "羽毛球加油",
                emotion: .gentle,
                source: brief.requiredSource,
                themeKey: "sport.badminton",
                usedMemoryIDs: [safeMemID]
            )
        }

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: InMemorySongBookStore(),
            contextSource: { req, turns in
                var effective = req
                effective.userEmotion = .calm
                return SongCompositionContext(
                    request: effective,
                    recentTurns: turns,
                    memoryItems: [
                        SongMemoryItem(id: safeMemID, category: "event", key: "sport.badminton", content: "周末参加羽毛球比赛", lastConfirmedAt: now),
                    ],
                    dominantMood: .calm,
                    now: now
                )
            },
            clock: clock
        )

        let result = await coordinator.previewComposeOnly(transcript: nil)
        guard case .success = result else {
            Issue.record("预期 calm 创作预览成功")
            return
        }

        let brief = try #require(capturedBrief.get())
        #expect(brief.requiredSource == .memory)
        #expect(brief.moodDirection?.userEmotion == .calm)
        #expect(brief.moodDirection?.songEmotion == .gentle)
        #expect(await coordinator.currentDiagnostics().lastRequiredSource == .memory)
    }

    @Test("T049 连续 3 次无主题点歌：即使模型自由编造 themeKey，协调器仍归一标准键并逐次切换不同题材")
    func consecutiveNoThemeSongsAdvanceCandidatesEvenWithFreeformThemeKeys() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: now)
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()
        let builder = SongBriefBuilder(randomIndex: { _ in 0 })

        let mem1 = SongMemoryItem(id: UUID(), category: "event", key: "sport.badminton", content: "周末羽毛球比赛", lastConfirmedAt: now)
        let mem2 = SongMemoryItem(id: UUID(), category: "relationship", key: "pet.tuanzi", content: "家里养了橘猫团子", lastConfirmedAt: now.addingTimeInterval(-600))

        let seenSummaries = LockedBox<[String]>([])
        let callIndex = LockedBox(0)
        let composer = FakeSongComposer { brief, _, _ in
            let idx = callIndex.get()
            callIndex.set(idx + 1)
            let topCandidate = brief.candidates.first!
            seenSummaries.mutate { $0.append(topCandidate.summary) }
            // 故意返回一个非标准的自由 themeKey，验证协调器将其归一到候选标准键
            return Self.makeDraft(
                title: "第\(idx + 1)首短歌",
                emotion: .happy,
                source: brief.requiredSource,
                themeKey: "freeform.random-\(idx + 1)",
                usedMemoryIDs: topCandidate.memoryItemIDs
            )
        }

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: store,
            briefBuilder: builder,
            contextSource: { req, turns in
                SongCompositionContext(
                    request: req,
                    recentTurns: turns,
                    memoryItems: [mem1, mem2],
                    now: clock.now,
                    timeZone: TimeZone(identifier: "Asia/Shanghai")!
                )
            },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        for i in 1...4 {
            clock.advance(by: 60)
            await coordinator.feed(.userSpeechStarted)
            await coordinator.feed(.userTranscript("给我唱首歌", isFinal: true))
            await coordinator.feed(.assistantCommand(.sing))
            let finished = await Self.waitUntil {
                let count = await engine.performRequests.count
                let phase = await coordinator.currentDiagnostics().phase
                return count == i && phase == .idle
            }
            #expect(finished)
        }

        // 4 次无主题点歌（1_700_000_000 在 Asia/Shanghai 为清晨 06:13）必须依次落到 4 个完全不同的候选
        let summaries = seenSummaries.get()
        #expect(summaries.count == 4)
        #expect(Set(summaries).count == 4)
        #expect(summaries[0] == "周末羽毛球比赛")
        #expect(summaries[1] == "家里养了橘猫团子")
        #expect(summaries[2] == "现在是清晨")
        #expect(summaries[3] == SongBriefBuilder.defaultPreferencePool[0])

        let savedKeys = try store.list().map(\.themeKey)
        #expect(Set(savedKeys) == Set([
            "sport.badminton",
            "pet.tuanzi",
            "time.early-morning",
            SongBriefBuilder.preferenceThemeKey(for: SongBriefBuilder.defaultPreferencePool[0]),
        ]))
    }

    @Test("T049 回归：第一次同情绪完整唱完后再次点歌，不会在构思歌词阶段因 excludedTheme 退出")
    func consecutiveSameNonCalmMoodSongsBothSucceed() async throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: now)
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()
        let validator = SongDraftValidator()

        let callIndex = LockedBox(0)
        let composer = FakeSongComposer { brief, _, _ in
            let idx = callIndex.get()
            callIndex.set(idx + 1)
            let draft = Self.makeDraft(
                title: idx == 0 ? "开心小步舞" : "午后好心情",
                emotion: .happy,
                source: brief.requiredSource,
                themeKey: idx == 0 ? "mood.happy-dance" : "mood.happy-afternoon"
            )
            let violations = validator.validate(draft, against: brief)
            if !violations.isEmpty {
                throw SongCompositionError.validationFailed(violations)
            }
            return draft
        }

        let coordinator = SongCoordinator(
            capability: .available,
            composer: composer,
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: store,
            contextSource: { req, turns in
                SongCompositionContext(request: req, recentTurns: turns, now: clock.now)
            },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        for i in 1...2 {
            clock.advance(by: 60)
            await coordinator.feed(.userSpeechStarted)
            await coordinator.feed(.userEmotion(.happy))
            await coordinator.feed(.userTranscript("给我唱首歌", isFinal: true))
            await coordinator.feed(.assistantCommand(.sing))
            let finished = await Self.waitUntil {
                let count = await engine.performRequests.count
                let phase = await coordinator.currentDiagnostics().phase
                return count == i && phase == .idle
            }
            #expect(finished)
            #expect(await coordinator.currentDiagnostics().lastViolations.isEmpty)
        }

        #expect(try store.list().count == 2)
    }

    // MARK: - US4 (T054): CO-8 Replay & Empty SongBook

    @Test("T054 CO-8 singAgain 重放最近一首：introLine 为 nil、started 后更新 lastPerformedAt、完成后置 completedOnce 且条目数不变")
    func singAgainReplaysMostRecentUpdatesTimestampsWithoutDuplicating() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(120)
        let t2 = t0.addingTimeInterval(300)
        let clock = FakeClock(now: t2)
        let engine = FakeCoordinatorEngine(clock: clock)
        await engine.setHoldWaitForSongEnd(true)
        let store = InMemorySongBookStore()

        let olderID = UUID()
        let newerID = UUID()
        let olderDraft = Self.makeDraft(title: "清晨的猫", emotion: .gentle, source: .memory, themeKey: "pet.cat")
        let newerDraft = Self.makeDraft(title: "午后小步舞", emotion: .happy, source: .explicit, themeKey: "explicit.dance")
        let renderer = FakeSongRenderer(durationSeconds: 6.0)
        let olderAudio = try await renderer.render(olderDraft, voiceID: "v1", timeout: .seconds(5))
        let newerAudio = try await renderer.render(newerDraft, voiceID: "v1", timeout: .seconds(5))

        try store.insert(
            SongRecord(
                id: olderID,
                title: olderDraft.title,
                lyrics: olderDraft.lyrics,
                introLine: olderDraft.introLine,
                reasonLine: olderDraft.reasonLine,
                themeSource: .memory,
                themeKey: olderDraft.themeKey,
                songEmotion: olderDraft.songEmotion,
                createdAt: t0,
                firstPerformedAt: t0,
                lastPerformedAt: t0,
                completedOnce: true,
                duration: olderAudio.duration,
                audioFileName: "\(olderID.uuidString).wav",
                provenance: SongProvenance(
                    promptVersion: "song-compose-v1",
                    composerModel: "test",
                    rendererRouteID: olderAudio.routeID,
                    voiceID: olderAudio.voiceID,
                    audioSHA256: olderAudio.sha256,
                    generatedAt: t0
                )
            ),
            audio: olderAudio.chunk
        )
        try store.insert(
            SongRecord(
                id: newerID,
                title: newerDraft.title,
                lyrics: newerDraft.lyrics,
                introLine: newerDraft.introLine,
                reasonLine: newerDraft.reasonLine,
                themeSource: .explicit,
                themeKey: newerDraft.themeKey,
                songEmotion: newerDraft.songEmotion,
                createdAt: t1,
                firstPerformedAt: t1,
                lastPerformedAt: t1,
                completedOnce: false,
                duration: newerAudio.duration,
                audioFileName: "\(newerID.uuidString).wav",
                provenance: SongProvenance(
                    promptVersion: "song-compose-v1",
                    composerModel: "test",
                    rendererRouteID: newerAudio.routeID,
                    voiceID: newerAudio.voiceID,
                    audioSHA256: newerAudio.sha256,
                    generatedAt: t1
                )
            ),
            audio: newerAudio.chunk
        )

        let coordinator = SongCoordinator(
            capability: .available,
            composer: FakeSongComposer { _, _, _ in Self.makeDraft() },
            renderer: renderer,
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.assistantCommand(.singAgain))

        let enteredPerforming = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .performing
        }
        #expect(enteredPerforming)

        let requests = await engine.performRequests
        #expect(requests.count == 1)
        let req = try #require(requests.first)
        #expect(req.songID == newerID)
        #expect(req.origin == .replay)
        #expect(req.introLine == nil)
        #expect(req.openingAction == .wave)
        #expect(req.closingAction == .heart)
        #expect(req.contextNote.origin == .replay)
        #expect(req.contextNote.title == "午后小步舞")
        #expect(req.contextNote.lyricsPlainText == newerDraft.lyrics.joined(separator: "\n"))

        // .started 后立即 markPerformed(at: t2, completed: false)，条目数仍为 2
        let midList = try store.list()
        #expect(midList.count == 2)
        #expect(midList.first?.id == newerID)
        #expect(midList.first?.lastPerformedAt == t2)
        #expect(midList.first?.completedOnce == false)

        // 自然完成 → completedOnce = true，条目数仍为 2
        clock.advance(by: 10)
        await engine.finishSong(newerID, outcome: .completed)
        let backToIdle = await Self.waitUntil {
            await coordinator.currentDiagnostics().phase == .idle
        }
        #expect(backToIdle)

        let afterList = try store.list()
        #expect(afterList.count == 2)
        #expect(afterList.first?.id == newerID)
        #expect(afterList.first?.completedOnce == true)
        #expect(afterList.first?.lastPerformedAt == t2.addingTimeInterval(10))
    }

    @Test("T054 CO-8 singAgain 中途打断时保持 completedOnce 为 false 且不新增条目")
    func singAgainInterruptedDoesNotMarkCompleted() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(60)
        let clock = FakeClock(now: t1)
        let engine = FakeCoordinatorEngine(clock: clock)
        await engine.setHoldWaitForSongEnd(true)
        let store = InMemorySongBookStore()

        let songID = UUID()
        let draft = Self.makeDraft(title: "未唱完的歌", emotion: .gentle)
        let audio = try await FakeSongRenderer(durationSeconds: 6.0).render(draft, voiceID: "v1", timeout: .seconds(5))
        try store.insert(
            SongRecord(
                id: songID,
                title: draft.title,
                lyrics: draft.lyrics,
                introLine: draft.introLine,
                reasonLine: draft.reasonLine,
                themeSource: .explicit,
                themeKey: draft.themeKey,
                songEmotion: draft.songEmotion,
                createdAt: t0,
                firstPerformedAt: t0,
                lastPerformedAt: t0,
                completedOnce: false,
                duration: audio.duration,
                audioFileName: "\(songID.uuidString).wav",
                provenance: SongProvenance(
                    promptVersion: "song-compose-v1",
                    composerModel: "test",
                    rendererRouteID: audio.routeID,
                    voiceID: audio.voiceID,
                    audioSHA256: audio.sha256,
                    generatedAt: t0
                )
            ),
            audio: audio.chunk
        )

        let coordinator = SongCoordinator(
            capability: .available,
            composer: FakeSongComposer { _, _, _ in Self.makeDraft() },
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.assistantCommand(.singAgain))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .performing })

        await engine.finishSong(songID, outcome: .interrupted(.stopPhrase))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .idle })

        let list = try store.list()
        #expect(list.count == 1)
        #expect(list.first?.lastPerformedAt == t1)
        #expect(list.first?.completedOnce == false)
    }

    @Test("T054 CO-8 空歌本收到 singAgain 时播放 songBookEmpty 说明")
    func singAgainWhenSongBookEmptyPlaysEmptyNotice() async {
        let clock = FakeClock(now: Date(timeIntervalSince1970: 1_700_000_000))
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()

        let coordinator = SongCoordinator(
            capability: .available,
            composer: FakeSongComposer { _, _, _ in Self.makeDraft() },
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(10),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true))

        await coordinator.feed(.assistantCommand(.singAgain))
        let played = await Self.waitUntil {
            let notices = await engine.notices
            let phase = await coordinator.currentDiagnostics().phase
            return notices == [.songBookEmpty] && phase == .idle
        }
        #expect(played)
        #expect(await engine.performRequests.isEmpty)
    }

    @Test("T054 CO-8 引擎正说完答应句时收到 singAgain，等待空闲后顺利重放不丢单")
    func singAgainWaitsForEngineIdleBeforeReplaying() async throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let clock = FakeClock(now: t0.addingTimeInterval(60))
        let engine = FakeCoordinatorEngine(clock: clock)
        let store = InMemorySongBookStore()

        let songID = UUID()
        let draft = Self.makeDraft(title: "晚风散步", emotion: .gentle)
        let audio = try await FakeSongRenderer(durationSeconds: 6.0).render(draft, voiceID: "v1", timeout: .seconds(5))
        try store.insert(
            SongRecord(
                id: songID,
                title: draft.title,
                lyrics: draft.lyrics,
                introLine: draft.introLine,
                reasonLine: draft.reasonLine,
                themeSource: .explicit,
                themeKey: draft.themeKey,
                songEmotion: draft.songEmotion,
                createdAt: t0,
                firstPerformedAt: t0,
                lastPerformedAt: t0,
                completedOnce: false,
                duration: audio.duration,
                audioFileName: "\(songID.uuidString).wav",
                provenance: SongProvenance(
                    promptVersion: "song-compose-v1",
                    composerModel: "test",
                    rendererRouteID: audio.routeID,
                    voiceID: audio.voiceID,
                    audioSHA256: audio.sha256,
                    generatedAt: t0
                )
            ),
            audio: audio.chunk
        )

        let coordinator = SongCoordinator(
            capability: .available,
            composer: FakeSongComposer { _, _, _ in Self.makeDraft() },
            renderer: FakeSongRenderer(durationSeconds: 6.0),
            store: store,
            contextSource: { req, turns in SongCompositionContext(request: req, recentTurns: turns, now: clock.now) },
            clock: clock,
            transcriptWait: .milliseconds(10),
            readyBreathDelay: .milliseconds(20),
            readyPollInterval: .milliseconds(10)
        )
        await coordinator.attachEngine(engine)
        // 模拟模型刚输出 <cmd:singAgain> 时还在说“好呀我再唱一遍”
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: false))

        await coordinator.feed(.assistantCommand(.singAgain))
        #expect(await Self.waitUntil { await coordinator.currentDiagnostics().phase == .readyToPerform })
        #expect(await engine.performRequests.isEmpty)

        // 答应句说完，恢复空闲 → 自动开唱
        await coordinator.updateEngineReadiness(SongEngineReadiness(isEngineAttached: true, isTurnIdle: true))
        let done = await Self.waitUntil {
            let count = await engine.performRequests.count
            let phase = await coordinator.currentDiagnostics().phase
            return count == 1 && phase == .idle
        }
        #expect(done)
        #expect(try store.list().first?.completedOnce == true)
    }
}

private final class FakeClock: MMCore.Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { current = current.addingTimeInterval(seconds) }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

private final class LockedBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T

    init(_ value: T) {
        self.value = value
    }

    func get() -> T {
        lock.withLock { value }
    }

    func set(_ newValue: T) {
        lock.withLock { value = newValue }
    }

    func mutate(_ body: (inout T) -> Void) {
        lock.withLock { body(&value) }
    }
}
