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
