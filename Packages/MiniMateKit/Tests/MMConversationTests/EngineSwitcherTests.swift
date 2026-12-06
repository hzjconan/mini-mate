import Foundation
import MMAudio
import MMCore
import os
import Testing
@testable import MMConversation

struct EngineSwitcherTests {
    @Test func pathLossTriggersOneNoticeAndChangedNetworkInterruptsRetry() {
        var machine = EngineSwitcher()
        let wifi = ConversationNetworkPath(reachable: true, interfaces: ["wifi"])
        let cellular = ConversationNetworkPath(reachable: true, interfaces: ["cellular"])

        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.path(.unavailable)) == .enterOffline(retry: false))
        #expect(machine.receive(.path(.unavailable)) == .none)
        #expect(machine.receive(.path(wifi)) == .startProbe)
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.probeFailed(retryable: true)) == .retryLater)
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.path(cellular)) == .startProbe)
        #expect(machine.receive(.probeSucceeded) == .enterOnline)
        #expect(machine.state == .online)
    }

    @Test func changedReachableInterfaceReplacesCandidateAndPausedLossIsRemembered() {
        var machine = EngineSwitcher()
        let wifi = ConversationNetworkPath(reachable: true, interfaces: ["wifi"])
        let cellular = ConversationNetworkPath(reachable: true, interfaces: ["cellular"])
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.pause) == .cancelProbe)
        #expect(machine.receive(.path(.unavailable)) == .enterOffline(retry: false))
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.resume) == .startProbe)
        #expect(machine.receive(.path(cellular)) == .startProbe)
        #expect(machine.receive(.path(cellular)) == .none)
    }

    @Test func terminalFailureSchedulesRetryWhilePauseAndProbeLossCancelWork() {
        var machine = EngineSwitcher()
        let wifi = ConversationNetworkPath(reachable: true, interfaces: ["wifi"])
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.lost(retryable: true)) == .enterOffline(retry: true))
        #expect(machine.receive(.retryDue) == .startProbe)
        #expect(machine.receive(.path(.unavailable)) == .cancelProbe)
        #expect(machine.receive(.probeSucceeded) == .none)
        #expect(machine.receive(.pause) == .cancelProbe)
        #expect(machine.receive(.path(wifi)) == .none)
        #expect(machine.receive(.resume) == .startProbe)
        #expect(machine.receive(.probeFailed(retryable: false)) == .none)
        #expect(machine.receive(.retryDue) == .none)
        #expect(machine.receive(.manualRetry) == .startProbe)
        #expect(machine.receive(.pause) == .cancelProbe)
        #expect(machine.receive(.probeFailed(retryable: true)) == .none)
        #expect(machine.receive(.resume) == .none)
    }
}

private final class SwitchTestClock: MMCore.Clock {
    private struct State {
        var seconds: TimeInterval = 100
        var requests: [Duration] = []
        var timers: [UUID: (TimeInterval, CheckedContinuation<Void, Error>)] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    var now: Date { Date(timeIntervalSince1970: state.withLock { $0.seconds }) }
    var requests: [Duration] { state.withLock { $0.requests } }

    func sleep(for duration: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let registered = state.withLock { state in
                    guard !Task.isCancelled else { return false }
                    state.requests.append(duration)
                    let components = duration.components
                    let seconds = Double(components.seconds) + Double(components.attoseconds) / 1e18
                    state.timers[id] = (state.seconds + seconds, continuation)
                    return true
                }
                if !registered { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let timer = state.withLock { $0.timers.removeValue(forKey: id) }
            timer?.1.resume(throwing: CancellationError())
        }
    }

    func advance(_ seconds: TimeInterval) {
        let ready = state.withLock { state in
            state.seconds += seconds
            let ids = state.timers.filter { $0.value.0 <= state.seconds + 1e-9 }.map(\.key)
            return ids.compactMap { state.timers.removeValue(forKey: $0)?.1 }
        }
        for continuation in ready { continuation.resume() }
    }
}

private actor SwitchTestSession: RealtimeTextSession {
    enum Behavior: Sendable { case connect, fail, stalled }
    let behavior: Behavior
    nonisolated let output: AsyncThrowingStream<RealtimeOutput, Error>
    private let emitter: AsyncThrowingStream<RealtimeOutput, Error>.Continuation
    private var waiting: CheckedContinuation<Void, Never>?
    private(set) var connects = 0
    private(set) var closes = 0
    private(set) var sends = 0
    private(set) var commits = 0

    init(_ behavior: Behavior) {
        self.behavior = behavior
        (output, emitter) = AsyncThrowingStream.makeStream()
    }

    func connect(instructions: String) async throws {
        connects += 1
        switch behavior {
        case .connect: break
        case .fail: throw RealtimeError.network(underlying: "test")
        case .stalled:
            // Deliberately returns success from a late callback after close.
            // The actor's generation, not the driver's result, must decide install.
            await withCheckedContinuation { waiting = $0 }
        }
    }

    func send(_ audio: AudioChunk) async throws { sends += 1 }
    func finishUserTurn() async throws { commits += 1 }
    func cancelResponse() async {}
    func clearInputBuffer() async {}
    func close() async {
        closes += 1
        waiting?.resume()
        waiting = nil
        emitter.finish()
    }

    func disconnect() {
        emitter.finish(throwing: RealtimeError.network(underlying: "test"))
    }
}

private struct SwitchTestUnavailable: LocalTranscriber {
    func isAvailable() async -> Bool { false }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? { nil }
}

private final class AdaptiveSwitchFixture: Sendable {
    let audio = FakeAudioIO()
    let clock = SwitchTestClock()
    let factoryCount = OSAllocatedUnfairLock(initialState: 0)
    let paths = AsyncStream<ConversationNetworkPath>.makeStream()
    let events = OSAllocatedUnfairLock(initialState: [ConversationEvent]())
    let engine: OfflineConversationEngine

    init(_ sessions: [SwitchTestSession]) {
        engine = OfflineConversationEngine(
            audioIO: audio,
            sessionFactory: { [factoryCount] in
                let index = factoryCount.withLock { count in
                    defer { count += 1 }
                    return count
                }
                guard sessions.indices.contains(index) else { throw RealtimeError.network(underlying: "test exhausted") }
                return sessions[index]
            },
            ttsProvider: FakeTTSProvider(),
            clock: clock,
            offline: OfflineConversationDependencies(
                transcriber: SwitchTestUnavailable(), tts: SwitchSilentTTS(), paths: { [paths] in paths.stream }
            )
        )
    }

    func start() async throws -> Task<Void, Never> {
        let task = Task { [engine, events] in
            for await event in engine.events { events.withLock { $0.append(event) } }
        }
        do {
            try await engine.start(context: SessionContext(persona: Persona(
                name: "测试", description: "温柔", addressUserAs: "朋友", rules: []
            )))
            return task
        } catch {
            task.cancel()
            throw error
        }
    }

    func wait(_ condition: @Sendable () async -> Bool) async -> Bool {
        for _ in 0..<25_000 {
            if await condition() { return true }
            await Task.yield()
        }
        return await condition()
    }
}

private struct SwitchSilentTTS: TTSProvider {
    let outputFormat = AudioFormatDescription(sampleRate: 24_000)
    func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { $0.finish() }
    }
    func cancelAll() async {}
}

extension EngineSwitcherTests {
    @Test func reconnectAttemptsThenThirtySecondProbeAndEightSecondDeadline() async throws {
        let initial = SwitchTestSession(.connect)
        let one = SwitchTestSession(.fail)
        let two = SwitchTestSession(.fail)
        let three = SwitchTestSession(.fail)
        let stalled = SwitchTestSession(.stalled)
        let recovery = SwitchTestSession(.connect)
        let fixture = AdaptiveSwitchFixture([initial, one, two, three, stalled, recovery])
        fixture.paths.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        let events = try await fixture.start()
        defer { events.cancel() }
        await initial.disconnect()

        for (delay, session): (Double, SwitchTestSession) in [(0.5, one), (1, two), (2, three)] {
            try #require(await fixture.wait { fixture.clock.requests.contains(.seconds(delay)) })
            fixture.clock.advance(delay)
            try #require(await fixture.wait { await session.connects == 1 })
        }
        try #require(await fixture.wait {
            fixture.clock.requests.contains(.seconds(30))
                && fixture.events.withLock { $0.contains(.assistantCueEnded) }
        })
        try #require(fixture.factoryCount.withLock { $0 } == 4)
        fixture.clock.advance(29.999)
        #expect(await stalled.connects == 0)
        fixture.clock.advance(0.001)
        try #require(await fixture.wait { await stalled.connects == 1 })
        try #require(await fixture.wait { fixture.clock.requests.contains(.seconds(8)) })
        fixture.clock.advance(8)
        try #require(await fixture.wait { await stalled.closes == 1 })
        try #require(await fixture.wait {
            fixture.clock.requests.count { $0 == .seconds(30) } == 2
        })
        #expect(await fixture.engine.currentDiagnostics().connectionState == .lost)
        fixture.paths.continuation.yield(.init(reachable: true, interfaces: ["cellular"]))
        try #require(await fixture.wait {
            await fixture.engine.currentDiagnostics().connectionState == .connected
        })
        #expect(await recovery.connects == 1)
        #expect(await stalled.sends == 0)
        #expect(await stalled.commits == 0)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.audio.stopCount == 0)
        await fixture.engine.stop()
        #expect(fixture.audio.stopCount == 1)
    }

    @Test func pathChangeReplacesInFlightProbeWithoutRestartingAudio() async throws {
        let initial = SwitchTestSession(.connect)
        let priorRoute = SwitchTestSession(.stalled)
        let newRoute = SwitchTestSession(.connect)
        let fixture = AdaptiveSwitchFixture([initial, priorRoute, newRoute])
        let wifi = ConversationNetworkPath(reachable: true, interfaces: ["wifi"])
        let cellular = ConversationNetworkPath(reachable: true, interfaces: ["cellular"])
        fixture.paths.continuation.yield(wifi)
        let events = try await fixture.start()
        defer { events.cancel() }

        fixture.paths.continuation.yield(.unavailable)
        try #require(await fixture.wait {
            fixture.events.withLock { $0.contains(.assistantCueEnded) }
        })
        fixture.paths.continuation.yield(wifi)
        try #require(await fixture.wait { await priorRoute.connects == 1 })
        fixture.paths.continuation.yield(wifi)
        fixture.paths.continuation.yield(cellular)
        try #require(await fixture.wait {
            await fixture.engine.currentDiagnostics().connectionState == .connected
        })
        #expect(await priorRoute.closes == 1)
        #expect(await newRoute.connects == 1)
        #expect(await priorRoute.sends == 0)
        #expect(fixture.factoryCount.withLock { $0 } == 3)
        #expect(fixture.audio.startCount == 1)
        #expect(fixture.audio.stopCount == 0)
        await fixture.engine.stop()
        #expect(fixture.audio.stopCount == 1)
    }

    @Test func pauseDoesNotSwitchOfflineAndStopPreventsScheduledProbe() async throws {
        let initial = SwitchTestSession(.connect)
        let fixture = AdaptiveSwitchFixture([initial])
        fixture.paths.continuation.yield(.init(reachable: true, interfaces: ["wifi"]))
        let events = try await fixture.start()
        defer { events.cancel() }

        fixture.engine.setMuted(true)
        try #require(await fixture.wait { await fixture.engine.currentDiagnostics().connectionState == .lost })
        #expect(await fixture.engine.currentDiagnostics().offlineStatus == .inactive)
        fixture.paths.continuation.yield(.unavailable)
        try #require(await fixture.wait { await fixture.engine.currentDiagnostics().offlineStatus == .perceptionOnly })
        #expect(!fixture.events.withLock { log in
            log.contains { if case .assistantCue = $0 { true } else { false } }
        })
        await fixture.engine.stop()
        fixture.paths.continuation.yield(.init(reachable: true, interfaces: ["cellular"]))
        fixture.clock.advance(60)
        #expect(fixture.factoryCount.withLock { $0 } == 1)
    }
}
