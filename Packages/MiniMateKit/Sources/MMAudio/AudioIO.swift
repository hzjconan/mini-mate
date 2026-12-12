import Accelerate
import Foundation
import os
import MMCore
import MMAudioObjC

/// mach host time 换算纯逻辑；`mach_timebase_info` 的 numer/denominator 表示 1 host tick = numer/denominator 纳秒。
enum MachHostTimeMath {
    /// 将纳秒间隔换算为至少覆盖该间隔的 host ticks（向上取整，避免节流间隔短于请求值）。
    static func hostTicks(forNanoseconds nanoseconds: UInt64, numer: UInt32, denominator: UInt32) -> UInt64 {
        guard numer > 0, denominator > 0 else { return nanoseconds }
        let product = UInt128(nanoseconds) * UInt128(denominator)
        let divisor = UInt128(numer)
        let roundedUp = (product + divisor - 1) / divisor
        return roundedUp > UInt128(UInt64.max) ? UInt64.max : UInt64(roundedUp)
    }
}

/// 基于 mach host ticks 的固定间隔节流器；换算在初始化时完成，实时音频回调内只做整数比较。
struct MachHostTimeThrottle: Sendable, Equatable {
    let minimumIntervalHostTicks: UInt64
    private var lastHostTime: UInt64?

    init(minimumIntervalHostTicks: UInt64) {
        self.minimumIntervalHostTicks = minimumIntervalHostTicks
    }

    init(minimumIntervalNanoseconds: UInt64, numer: UInt32, denominator: UInt32) {
        self.init(minimumIntervalHostTicks: MachHostTimeMath.hostTicks(
            forNanoseconds: minimumIntervalNanoseconds,
            numer: numer,
            denominator: denominator
        ))
    }

    static func system(minimumIntervalNanoseconds: UInt64) -> Self {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Self(
            minimumIntervalNanoseconds: minimumIntervalNanoseconds,
            numer: timebase.numer,
            denominator: timebase.denom
        )
    }

    mutating func shouldEmit(atHostTime hostTime: UInt64) -> Bool {
        if let lastHostTime,
           hostTime >= lastHostTime,
           hostTime - lastHostTime < minimumIntervalHostTicks {
            return false
        }
        lastHostTime = hostTime
        return true
    }
}

/// 播放 lane 类型（可打断 / 不可打断）。
enum PlaybackLane: Sendable {
    case interruptible
    case nonInterruptible
}

/// 带 lane 代际号的播放队列追踪器；防止旧 turn 被 flush/cancel/stop 后异步 `.dataPlayedBack` 回调错扣新 turn 计数。
struct PlaybackLaneTracker: Sendable {
    private struct QueuedBuffer: Sendable {
        let turnID: UUID
        let duration: TimeInterval
        let envelope: OutputLevelEnvelope
    }

    private(set) var interruptibleGeneration: UInt64 = 0
    private(set) var nonInterruptibleGeneration: UInt64 = 0
    private var interruptibleOrder: [QueuedBuffer] = []
    private var nonInterruptibleOrder: [QueuedBuffer] = []
    private var interruptibleHeadStartedAt: TimeInterval?
    private var nonInterruptibleHeadStartedAt: TimeInterval?
    private var pausedAt: TimeInterval?
    private(set) var turnInFlight: [UUID: Int] = [:]

    var isPlaying: Bool { !turnInFlight.isEmpty }

    func inFlightCount(for turnID: UUID) -> Int {
        turnInFlight[turnID] ?? 0
    }

    func hasItems(in lane: PlaybackLane) -> Bool {
        switch lane {
        case .interruptible: !interruptibleOrder.isEmpty
        case .nonInterruptible: !nonInterruptibleOrder.isEmpty
        }
    }

    func lanesContaining(turnID: UUID) -> (interruptible: Bool, nonInterruptible: Bool) {
        (
            interruptibleOrder.contains { $0.turnID == turnID },
            nonInterruptibleOrder.contains { $0.turnID == turnID }
        )
    }

    mutating func enqueue(
        turnID: UUID,
        lane: PlaybackLane,
        duration: TimeInterval = 0,
        envelope: OutputLevelEnvelope = .empty,
        at now: TimeInterval = 0
    ) -> UInt64 {
        let safeDuration = duration.isFinite ? max(0, duration) : 0
        let safeNow = now.isFinite ? now : 0
        let generation: UInt64
        switch lane {
        case .interruptible:
            if interruptibleOrder.isEmpty {
                interruptibleHeadStartedAt = safeNow
            }
            interruptibleOrder.append(QueuedBuffer(turnID: turnID, duration: safeDuration, envelope: envelope))
            generation = interruptibleGeneration
        case .nonInterruptible:
            if nonInterruptibleOrder.isEmpty {
                nonInterruptibleHeadStartedAt = safeNow
            }
            nonInterruptibleOrder.append(QueuedBuffer(turnID: turnID, duration: safeDuration, envelope: envelope))
            generation = nonInterruptibleGeneration
        }
        turnInFlight[turnID, default: 0] += 1
        return generation
    }

    /// 收到 `.dataPlayedBack` 回调时校验代际；若代际已过期则忽略并返回 `false`。
    @discardableResult
    mutating func completeBuffer(
        in lane: PlaybackLane,
        generation: UInt64,
        at now: TimeInterval = 0
    ) -> Bool {
        let safeNow = now.isFinite ? now : 0
        let turnID: UUID?
        switch lane {
        case .interruptible:
            guard generation == interruptibleGeneration else { return false }
            turnID = interruptibleOrder.isEmpty ? nil : interruptibleOrder.removeFirst().turnID
            interruptibleHeadStartedAt = interruptibleOrder.isEmpty ? nil : safeNow
        case .nonInterruptible:
            guard generation == nonInterruptibleGeneration else { return false }
            turnID = nonInterruptibleOrder.isEmpty ? nil : nonInterruptibleOrder.removeFirst().turnID
            nonInterruptibleHeadStartedAt = nonInterruptibleOrder.isEmpty ? nil : safeNow
        }
        if let turnID {
            decrementTurn(turnID, by: 1)
        }
        return true
    }

    mutating func pause(at now: TimeInterval) {
        guard pausedAt == nil else { return }
        pausedAt = now.isFinite ? now : 0
    }

    mutating func resume(at now: TimeInterval) {
        guard let paused = pausedAt else { return }
        let safeNow = now.isFinite ? now : paused
        let delta = max(0, safeNow - paused)
        if let started = interruptibleHeadStartedAt {
            interruptibleHeadStartedAt = started + delta
        }
        if let started = nonInterruptibleHeadStartedAt {
            nonInterruptibleHeadStartedAt = started + delta
        }
        pausedAt = nil
    }

    /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒，>= 0）。
    func remainingInterruptibleDuration(at now: TimeInterval) -> TimeInterval {
        guard let head = interruptibleOrder.first else { return 0 }
        let effectiveNow = pausedAt ?? (now.isFinite ? now : (interruptibleHeadStartedAt ?? 0))
        let total = interruptibleOrder.reduce(0.0) { $0 + $1.duration }
        let startedAt = interruptibleHeadStartedAt ?? effectiveNow
        let elapsedInHead = min(head.duration, max(0, effectiveNow - startedAt))
        return max(0, total - elapsedInHead)
    }

    /// 求值双 lane 在 `now` 时刻的预增益包络电平最大值；中断暂停期返回 0。
    func rawOutputLevel(at now: TimeInterval, tailGraceDuration: TimeInterval = 0.040) -> Float {
        guard pausedAt == nil else { return 0 }
        let safeGrace = tailGraceDuration.isFinite ? max(0, tailGraceDuration) : 0
        let interruptibleLevel = Self.laneOutputLevel(
            order: interruptibleOrder,
            headStartedAt: interruptibleHeadStartedAt,
            at: now,
            tailGraceDuration: safeGrace
        )
        let nonInterruptibleLevel = Self.laneOutputLevel(
            order: nonInterruptibleOrder,
            headStartedAt: nonInterruptibleHeadStartedAt,
            at: now,
            tailGraceDuration: safeGrace
        )
        return max(interruptibleLevel, nonInterruptibleLevel)
    }

    private static func laneOutputLevel(
        order: [QueuedBuffer],
        headStartedAt: TimeInterval?,
        at now: TimeInterval,
        tailGraceDuration: TimeInterval
    ) -> Float {
        guard !order.isEmpty else { return 0 }
        let safeNow = now.isFinite ? now : (headStartedAt ?? 0)
        var remaining = max(0, safeNow - (headStartedAt ?? safeNow))
        for buffer in order {
            if buffer.duration > 0 {
                if remaining < buffer.duration {
                    return buffer.envelope.level(atOffset: remaining)
                }
                remaining -= buffer.duration
            }
        }
        if remaining <= tailGraceDuration {
            return order.last?.envelope.trailingLevel ?? 0
        }
        return 0
    }

    mutating func flushInterruptible() {
        clearLanes(interruptible: true, nonInterruptible: false)
    }

    mutating func clearLanes(interruptible: Bool, nonInterruptible: Bool) {
        if interruptible {
            interruptibleGeneration &+= 1
            let removed = interruptibleOrder.map(\.turnID)
            interruptibleOrder.removeAll()
            interruptibleHeadStartedAt = nil
            decrementBatch(removed)
        }
        if nonInterruptible {
            nonInterruptibleGeneration &+= 1
            let removed = nonInterruptibleOrder.map(\.turnID)
            nonInterruptibleOrder.removeAll()
            nonInterruptibleHeadStartedAt = nil
            decrementBatch(removed)
        }
    }

    mutating func resetAll() {
        interruptibleGeneration &+= 1
        nonInterruptibleGeneration &+= 1
        interruptibleOrder.removeAll()
        nonInterruptibleOrder.removeAll()
        interruptibleHeadStartedAt = nil
        nonInterruptibleHeadStartedAt = nil
        pausedAt = nil
        turnInFlight.removeAll()
    }

    private mutating func decrementBatch(_ turns: [UUID]) {
        var counts: [UUID: Int] = [:]
        for turnID in turns {
            counts[turnID, default: 0] += 1
        }
        for (turnID, count) in counts {
            decrementTurn(turnID, by: count)
        }
    }

    private mutating func decrementTurn(_ turnID: UUID, by count: Int) {
        guard count > 0 else { return }
        let remaining = max(0, (turnInFlight[turnID] ?? 0) - count)
        if remaining == 0 {
            turnInFlight.removeValue(forKey: turnID)
        } else {
            turnInFlight[turnID] = remaining
        }
    }
}

/// 音频输入输出抽象（contracts/audio-gating.md）。实现必须保证收音状态可观测，且播放与采集在同一音频引擎内以支持系统 AEC。
public protocol AudioIO: Sendable {
    var input: AsyncStream<AudioChunk> { get }
    func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async
    func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool, envelopeOverride: OutputLevelEnvelope?) async
    func flush() async
    func cancel(turnID: UUID) async
    var outputLevel: AsyncStream<Float> { get }
    var isPlaying: Bool { get async }
    func start() async throws
    func stop() async

    /// 系统音频中断与路由变更通知流（IO-3 / IO-4）。
    var sessionEvents: AsyncStream<AudioSessionEvent> { get }
    /// 挂起直至指定 turn 当前已入队的全部音频缓冲播放结束、被 flush/cancel 或引擎停止。
    func waitForTurnPlaybackEnd(_ turnID: UUID) async
    /// 挂起直至指定 turn 播放自然结束（`.completed`）或被 flush / cancel / stop 截断（`.stopped`）。
    func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult
    /// 动态调整 TTS 播放增益（0.0...1.0），用于 V8 回声调参。
    func setPlaybackGain(_ gain: Float) async
    /// 动态调整口型短停顿保持时长（秒，0.0...1.0）。
    func setOutputLevelHoldDuration(_ seconds: TimeInterval) async
    /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒）。
    var remainingInterruptiblePlaybackDuration: TimeInterval { get async }
    /// 创建一路独立的麦克风 PCM 只读旁路流（供拍照倒数端侧关键词识别等使用，不影响主 `input` 流）。
    func makeInputTap() -> AsyncStream<AudioChunk>
}

public extension AudioIO {
    /// AF-1：默认 `interruptible = true`。
    func enqueue(_ chunk: AudioChunk, turnID: UUID) async {
        await enqueue(chunk, turnID: turnID, interruptible: true)
    }

    func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool, envelopeOverride: OutputLevelEnvelope?) async {
        await enqueue(chunk, turnID: turnID, interruptible: interruptible)
    }

    var sessionEvents: AsyncStream<AudioSessionEvent> {
        AsyncStream { $0.finish() }
    }

    func waitForTurnPlaybackEnd(_ turnID: UUID) async {}
    func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult {
        await waitForTurnPlaybackEnd(turnID)
        return .completed
    }
    func setPlaybackGain(_ gain: Float) async {}
    func setOutputLevelHoldDuration(_ seconds: TimeInterval) async {}
    var remainingInterruptiblePlaybackDuration: TimeInterval {
        get async { 0 }
    }
    func makeInputTap() -> AsyncStream<AudioChunk> {
        AsyncStream { $0.finish() }
    }
}

/// 跨平台线程安全测试假实现；支持用注入时钟模拟播放耗时、flush/cancel 抢占与 waiters 唤醒。
public final class FakeAudioIO: AudioIO, @unchecked Sendable {
    private struct RecordedItem: Sendable {
        let chunk: AudioChunk
        let turnID: UUID
        let interruptible: Bool
        let enqueuedAt: TimeInterval
    }

    private struct PendingItem {
        let id: UUID
        let turnID: UUID
        let interruptible: Bool
        let duration: TimeInterval
        let enqueuedAt: TimeInterval
        var task: Task<Void, Never>?
    }

    private struct State {
        var inputContinuation: AsyncStream<AudioChunk>.Continuation?
        var inputTapContinuations: [UUID: AsyncStream<AudioChunk>.Continuation] = [:]
        var outputLevelContinuation: AsyncStream<Float>.Continuation?
        var sessionEventsContinuation: AsyncStream<AudioSessionEvent>.Continuation?
        var recordedItems: [RecordedItem] = []
        var pending: [UUID: PendingItem] = [:]
        var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
        var resultWaiters: [UUID: [CheckedContinuation<PlaybackResult, Never>]] = [:]
        var flushCount = 0
        var cancelledTurnIDs: [UUID] = []
        var startCount = 0
        var stopCount = 0
        var playbackGain: Float = 0.85
        var outputLevelHoldDuration: TimeInterval = OutputLevelSmoother.defaultHoldDuration
        var isStarted = false
        var remainingInterruptibleDurationOverride: TimeInterval?
    }

    private let simulatedPlaybackDelay: Duration
    private let clock: any MMCore.Clock
    private let state: OSAllocatedUnfairLock<State>

    public let input: AsyncStream<AudioChunk>
    public let outputLevel: AsyncStream<Float>
    public let sessionEvents: AsyncStream<AudioSessionEvent>

    public init(
        simulatedPlaybackDelay: Duration = .zero,
        clock: any MMCore.Clock = SystemClock()
    ) {
        self.simulatedPlaybackDelay = simulatedPlaybackDelay
        self.clock = clock

        let inputPair = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let outputPair = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let sessionPair = AsyncStream<AudioSessionEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.input = inputPair.0
        self.outputLevel = outputPair.0
        self.sessionEvents = sessionPair.0

        self.state = OSAllocatedUnfairLock(initialState: State(
            inputContinuation: inputPair.1,
            outputLevelContinuation: outputPair.1,
            sessionEventsContinuation: sessionPair.1
        ))
    }

    public var enqueuedItems: [(chunk: AudioChunk, turnID: UUID, interruptible: Bool, enqueuedAt: TimeInterval)] {
        state.withLock { s in
            s.recordedItems.map { ($0.chunk, $0.turnID, $0.interruptible, $0.enqueuedAt) }
        }
    }

    public var flushCount: Int { state.withLock { $0.flushCount } }
    public var cancelledTurnIDs: [UUID] { state.withLock { $0.cancelledTurnIDs } }
    public var startCount: Int { state.withLock { $0.startCount } }
    public var stopCount: Int { state.withLock { $0.stopCount } }
    public var playbackGain: Float { state.withLock { $0.playbackGain } }
    public var outputLevelHoldDuration: TimeInterval { state.withLock { $0.outputLevelHoldDuration } }
    /// 测试可观测性：当前阻塞在 `waitForTurnPlaybackEnd` / `waitForTurnPlaybackResult` 的 waiter 总数。
    public var playbackWaiterCount: Int {
        state.withLock { s in
            let voidCount = s.waiters.values.reduce(0) { $0 + $1.count }
            let resultCount = s.resultWaiters.values.reduce(0) { $0 + $1.count }
            return voidCount + resultCount
        }
    }

    public func makeInputTap() -> AsyncStream<AudioChunk> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(32))
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { s in
                _ = s.inputTapContinuations.removeValue(forKey: id)
            }
        }
        state.withLock { s in
            s.inputTapContinuations[id] = continuation
        }
        return stream
    }

    public func emitInput(_ chunk: AudioChunk) {
        let (inputCont, taps) = state.withLock { s -> (AsyncStream<AudioChunk>.Continuation?, [AsyncStream<AudioChunk>.Continuation]) in
            (s.inputContinuation, s.inputTapContinuations.isEmpty ? [] : Array(s.inputTapContinuations.values))
        }
        inputCont?.yield(chunk)
        for tap in taps {
            tap.yield(chunk)
        }
    }

    public func finishInput() {
        let (inputCont, taps) = state.withLock { s -> (AsyncStream<AudioChunk>.Continuation?, [AsyncStream<AudioChunk>.Continuation]) in
            let inputCont = s.inputContinuation
            let taps = Array(s.inputTapContinuations.values)
            s.inputTapContinuations.removeAll()
            return (inputCont, taps)
        }
        inputCont?.finish()
        for tap in taps {
            tap.finish()
        }
    }

    public func emitSessionEvent(_ event: AudioSessionEvent) {
        _ = state.withLock { $0.sessionEventsContinuation?.yield(event) }
    }

    public func emitOutputLevel(_ level: Float) {
        _ = state.withLock { $0.outputLevelContinuation?.yield(level) }
    }

    public func start() async throws {
        state.withLock { s in
            s.startCount += 1
            s.isStarted = true
        }
    }

    public func stop() async {
        let pendingTasks = state.withLock { s -> [Task<Void, Never>] in
            s.stopCount += 1
            s.isStarted = false
            let tasks = s.pending.values.compactMap(\.task)
            s.pending.removeAll()
            let waiters = s.waiters.values.flatMap { $0 }
            s.waiters.removeAll()
            for waiter in waiters { waiter.resume() }
            let resultWaiters = s.resultWaiters.values.flatMap { $0 }
            s.resultWaiters.removeAll()
            for waiter in resultWaiters { waiter.resume(returning: .stopped) }
            return tasks
        }
        for task in pendingTasks { task.cancel() }
    }

    public func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else { return }
        let enqueuedAt = clock.now.timeIntervalSince1970
        state.withLock { s in
            s.recordedItems.append(RecordedItem(
                chunk: chunk,
                turnID: turnID,
                interruptible: interruptible,
                enqueuedAt: enqueuedAt
            ))
        }

        guard simulatedPlaybackDelay > .zero else { return }

        let id = UUID()
        let itemTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await self.clock.sleep(for: self.simulatedPlaybackDelay)
            } catch {
                return
            }
            self.completePendingItem(id: id)
        }

        let shouldCancel = state.withLock { s -> Bool in
            guard s.isStarted else { return true }
            let safeDuration = chunk.duration.isFinite ? max(0, chunk.duration) : 0
            s.pending[id] = PendingItem(
                id: id,
                turnID: turnID,
                interruptible: interruptible,
                duration: safeDuration,
                enqueuedAt: enqueuedAt,
                task: itemTask
            )
            return false
        }
        if shouldCancel {
            itemTask.cancel()
        }
    }

    public func flush() async {
        let tasks = state.withLock { s -> [Task<Void, Never>] in
            s.flushCount += 1
            var tasks: [Task<Void, Never>] = []
            let removableIDs = s.pending.values.filter(\.interruptible).map(\.id)
            for id in removableIDs {
                if let item = s.pending.removeValue(forKey: id), let task = item.task {
                    tasks.append(task)
                }
            }
            resumeFinishedTurnWaitersLocked(&s, result: .stopped)
            return tasks
        }
        for task in tasks { task.cancel() }
    }

    public func cancel(turnID: UUID) async {
        let tasks = state.withLock { s -> [Task<Void, Never>] in
            s.cancelledTurnIDs.append(turnID)
            var tasks: [Task<Void, Never>] = []
            let removableIDs = s.pending.values.filter { $0.turnID == turnID }.map(\.id)
            for id in removableIDs {
                if let item = s.pending.removeValue(forKey: id), let task = item.task {
                    tasks.append(task)
                }
            }
            resumeFinishedTurnWaitersLocked(&s, result: .stopped)
            return tasks
        }
        for task in tasks { task.cancel() }
    }

    public var isPlaying: Bool {
        get async {
            state.withLock { !$0.pending.isEmpty }
        }
    }

    /// 测试专用：直接覆写可打断剩余播放时长（非 `nil` 时夹紧 `>= 0`）。
    public func setRemainingInterruptibleDurationOverride(_ seconds: TimeInterval?) {
        state.withLock { s in
            if let seconds {
                s.remainingInterruptibleDurationOverride = seconds.isFinite ? max(0, seconds) : 0
            } else {
                s.remainingInterruptibleDurationOverride = nil
            }
        }
    }

    public var remainingInterruptiblePlaybackDuration: TimeInterval {
        get async {
            let now = clock.now.timeIntervalSince1970
            return state.withLock { s in
                if let override = s.remainingInterruptibleDurationOverride {
                    return override
                }
                let interruptibleItems = s.pending.values.filter(\.interruptible)
                guard !interruptibleItems.isEmpty else { return 0 }
                let total = interruptibleItems.reduce(0.0) { $0 + $1.duration }
                let earliest = interruptibleItems.map(\.enqueuedAt).min() ?? now
                let elapsed = max(0, now - earliest)
                return max(0, total - elapsed)
            }
        }
    }

    public func waitForTurnPlaybackEnd(_ turnID: UUID) async {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = state.withLock { s -> Bool in
                if pendingCount(for: turnID, in: s) == 0 {
                    return true
                }
                s.waiters[turnID, default: []].append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    public func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = state.withLock { s -> Bool in
                if pendingCount(for: turnID, in: s) == 0 {
                    return true
                }
                s.resultWaiters[turnID, default: []].append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume(returning: .completed)
            }
        }
    }

    public func setPlaybackGain(_ gain: Float) async {
        state.withLock { s in
            s.playbackGain = min(1.0, max(0.0, gain))
        }
    }

    public func setOutputLevelHoldDuration(_ seconds: TimeInterval) async {
        let clamped = seconds.isFinite ? min(1.0, max(0.0, seconds)) : OutputLevelSmoother.defaultHoldDuration
        state.withLock { s in
            s.outputLevelHoldDuration = clamped
        }
    }

    private func completePendingItem(id: UUID) {
        state.withLock { s in
            guard s.pending.removeValue(forKey: id) != nil else { return }
            resumeFinishedTurnWaitersLocked(&s, result: .completed)
        }
    }

    private func pendingCount(for turnID: UUID, in state: State) -> Int {
        state.pending.values.reduce(0) { count, item in
            count + (item.turnID == turnID ? 1 : 0)
        }
    }

    private func resumeFinishedTurnWaitersLocked(_ state: inout State, result: PlaybackResult) {
        let finishedTurns = state.waiters.keys.filter { turnID in
            !state.pending.values.contains { $0.turnID == turnID }
        }
        for turnID in finishedTurns {
            let waiters = state.waiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
        let finishedResultTurns = state.resultWaiters.keys.filter { turnID in
            !state.pending.values.contains { $0.turnID == turnID }
        }
        for turnID in finishedResultTurns {
            let waiters = state.resultWaiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume(returning: result)
            }
        }
    }

    deinit {
        let cleanup = state.withLock { s -> (
            AsyncStream<AudioChunk>.Continuation?,
            [AsyncStream<AudioChunk>.Continuation],
            AsyncStream<Float>.Continuation?,
            AsyncStream<AudioSessionEvent>.Continuation?,
            [Task<Void, Never>],
            [CheckedContinuation<Void, Never>],
            [CheckedContinuation<PlaybackResult, Never>]
        ) in
            let inputCont = s.inputContinuation
            let taps = Array(s.inputTapContinuations.values)
            let outputCont = s.outputLevelContinuation
            let sessionCont = s.sessionEventsContinuation
            let tasks = s.pending.values.compactMap(\.task)
            let voidWaiters = s.waiters.values.flatMap { $0 }
            let resultWaiters = s.resultWaiters.values.flatMap { $0 }
            s.inputTapContinuations.removeAll()
            s.pending.removeAll()
            s.waiters.removeAll()
            s.resultWaiters.removeAll()
            return (inputCont, taps, outputCont, sessionCont, tasks, voidWaiters, resultWaiters)
        }
        cleanup.0?.finish()
        for tap in cleanup.1 { tap.finish() }
        cleanup.2?.finish()
        cleanup.3?.finish()
        for task in cleanup.4 { task.cancel() }
        for waiter in cleanup.5 { waiter.resume() }
        for waiter in cleanup.6 { waiter.resume(returning: .stopped) }
    }
}

enum ObjCExceptionBridge {
    static let errorDomain: String = MMObjCExceptionErrorDomain

    static func catching<T>(_ body: () throws -> T) throws -> T {
        var outcome: Result<T, any Error>?
        try MMObjCExceptionCatcher.perform {
            do {
                outcome = .success(try body())
            } catch {
                outcome = .failure(error)
            }
        }
        guard let outcome else {
            throw AudioIOError.engineStartFailed("Unexpected empty ObjC bridge outcome")
        }
        return try outcome.get()
    }

    /// 逐条独立隔离执行清理步骤：任一步抛出 Swift `Error` 或 Objective-C `NSException` 时，
    /// 仅捕获该步异常并继续执行后续所有清理步骤，防止半清理泄漏。
    static func performIsolatedSteps(_ steps: [() throws -> Void]) {
        for step in steps {
            _ = try? catching(step)
        }
    }
}

enum AudioEngineFormatValidation {
    static func isValid(sampleRate: Double, channelCount: UInt32) -> Bool {
        sampleRate.isFinite && sampleRate > 0 && channelCount > 0
    }
}

/// 跨平台启动编排器：强制固定构图顺序（会话激活 → 启用 VPIO → 校验硬件格式 → 连接播放图 → 安装输入 tap → 启动引擎），
/// 任一步失败时由编排器驱动回滚，并在可恢复瞬态错误下执行至多 1 次退避重试（退避期响应取消与 stop）。
struct AudioEngineStartOrchestrator: Sendable {
    struct AttemptSteps {
        let activateSession: () throws -> Void
        let enableVPIO: () throws -> Void
        let validateFormats: () throws -> Void
        let buildPlaybackGraph: () throws -> Void
        let installTap: () throws -> Void
        let startEngine: () throws -> Void
        let rollback: () -> Void
    }

    static let defaultMaxAttempts = 2
    static let defaultRetryBackoff: Duration = .milliseconds(120)

    let maxAttempts: Int
    let retryBackoff: Duration

    init(
        maxAttempts: Int = defaultMaxAttempts,
        retryBackoff: Duration = defaultRetryBackoff
    ) {
        self.maxAttempts = max(1, maxAttempts)
        self.retryBackoff = retryBackoff
    }

    static func isRetryable(_ error: any Error) -> Bool {
        if let audioError = error as? AudioIOError {
            switch audioError {
            case .microphonePermissionDenied:
                return false
            case .invalidInputFormat, .audioSessionConfigurationFailed, .engineStartFailed:
                return true
            }
        }
        return true
    }

    static func mapError(_ error: any Error) -> AudioIOError {
        if let audioError = error as? AudioIOError {
            return audioError
        }
        return .engineStartFailed(error.localizedDescription)
    }

    /// 强制固定构图顺序执行单次尝试；任一步抛错时立即短路并由编排器驱动 `rollback`。
    func runOrderedAttempt(_ steps: AttemptSteps) throws {
        do {
            try steps.activateSession()
            try steps.enableVPIO()
            try steps.validateFormats()
            try steps.buildPlaybackGraph()
            try steps.installTap()
            try steps.startEngine()
        } catch {
            steps.rollback()
            throw error
        }
    }

    /// 执行一次完整启动（含至多 `maxAttempts - 1` 次退避重试）。
    /// - `shouldContinue`: 每次尝试前与退避唤醒后检查是否仍允许继续（未取消且未被 `stop()`）。
    /// - `withAttempt`: 在调用方锁上下文内构造单次尝试环境，并调用传入的 `runOrderedSteps` 执行严格 6 步构图与失败回滚；
    ///   返回 `false` 表示锁内检测到已中止/取消而不启动。
    /// - `sleep`: 锁外退避函数（生产传 `Task.sleep(for:)`，测试注入可控假睡眠）。
    /// - 返回：`true` 表示成功启动；`false` 表示因中途 `stop()` 或取消而安全中止（不抛错）。
    func execute(
        shouldContinue: @Sendable () -> Bool,
        withAttempt: @Sendable (@Sendable (AttemptSteps) throws -> Void) throws -> Bool,
        sleep: @Sendable (Duration) async throws -> Void
    ) async throws -> Bool {
        var lastError: AudioIOError?
        for attempt in 1...maxAttempts {
            if Task.isCancelled || !shouldContinue() {
                return false
            }
            do {
                return try withAttempt { steps in
                    try self.runOrderedAttempt(steps)
                }
            } catch {
                let mapped = Self.mapError(error)
                lastError = mapped
                guard attempt < maxAttempts,
                      Self.isRetryable(mapped),
                      !Task.isCancelled,
                      shouldContinue()
                else {
                    throw mapped
                }
                do {
                    try await sleep(retryBackoff)
                } catch {
                    return false
                }
            }
        }
        throw lastError ?? .engineStartFailed("Audio engine start failed")
    }
}

/// 跨平台 Float32 [-1, 1] → Int16 PCM 批量转换（基于 Apple Accelerate/vDSP，零中间堆分配）。
/// 越界夹紧至 `[-32767, +32767]`，`vDSP_vfixr16` 采用 IEEE 754 偶舍入，且 `NaN` 安全归 `0`。
enum AudioSampleConverter {
    static func floatToInt16(_ source: UnsafeBufferPointer<Float>) -> [Int16] {
        let count = source.count
        guard count > 0, let base = source.baseAddress else { return [] }
        return [Int16](unsafeUninitializedCapacity: count) { dest, initializedCount in
            withUnsafeTemporaryAllocation(of: Float.self, capacity: count) { scratch in
                guard let scratchBase = scratch.baseAddress,
                      let destBase = dest.baseAddress
                else {
                    initializedCount = 0
                    return
                }
                var low: Float = -1.0
                var high: Float = 1.0
                var scale: Float = 32767.0
                let n = vDSP_Length(count)
                vDSP_vclip(base, 1, &low, &high, scratchBase, 1, n)
                vDSP_vsmul(scratchBase, 1, &scale, scratchBase, 1, n)
                vDSP_vfixr16(scratchBase, 1, destBase, 1, n)
                initializedCount = count
            }
        }
    }

    static func floatToInt16(_ samples: [Float]) -> [Int16] {
        samples.withUnsafeBufferPointer(floatToInt16)
    }
}

/// 按播放启停 40 Hz 输出电平采样定时器的纯逻辑策略。
enum OutputLevelTimerPolicy {
    struct TickDecision: Sendable, Equatable {
        let levelToEmit: Float?
        let shouldStopTimer: Bool
    }

    /// 是否需要运行 40 Hz 输出电平采样定时器。
    static func shouldRunTimer(isStarted: Bool, isPlaying: Bool, isInterruptedPaused: Bool) -> Bool {
        isStarted && isPlaying && !isInterruptedPaused
    }

    /// 定时器周期回调或空闲停表复核：仍需保持运行时返回 `true`（含尚未发完最后一次 0 电平收尾的窗口）。
    static func shouldKeepTimerAlive(
        isStarted: Bool,
        isPlaying: Bool,
        isInterruptedPaused: Bool,
        didEmitActiveOutputLevel: Bool
    ) -> Bool {
        guard isStarted else { return false }
        return (isPlaying && !isInterruptedPaused) || didEmitActiveOutputLevel
    }

    /// 单次 40 Hz 定时器采样决策（同步更新 smoother 与 active 标志）。
    static func evaluateTick(
        isStarted: Bool,
        isPlaying: Bool,
        isInterruptedPaused: Bool,
        rawLevel: () -> Float,
        smoother: inout OutputLevelSmoother,
        didEmitActiveOutputLevel: inout Bool
    ) -> TickDecision {
        if shouldRunTimer(isStarted: isStarted, isPlaying: isPlaying, isInterruptedPaused: isInterruptedPaused) {
            let smoothed = smoother.process(rawLevel())
            didEmitActiveOutputLevel = true
            return TickDecision(levelToEmit: smoothed, shouldStopTimer: false)
        }
        if didEmitActiveOutputLevel {
            smoother.reset()
            didEmitActiveOutputLevel = false
            return TickDecision(levelToEmit: 0, shouldStopTimer: true)
        }
        return TickDecision(levelToEmit: nil, shouldStopTimer: true)
    }
}

#if os(iOS)
import AVFoundation

/// iOS 单引擎采集/播放实现：输入启用系统 voice processing（AEC），播放经双 `AVAudioPlayerNode` 汇入同一引擎（IO-2 / AF-2 / AF-3）。
public final class AVAudioEngineIO: AudioIO, @unchecked Sendable {
    private struct EngineGraph {
        let engine: AVAudioEngine
        let interruptiblePlayerNode: AVAudioPlayerNode
        let nonInterruptiblePlayerNode: AVAudioPlayerNode
        let playbackMixerNode: AVAudioMixerNode
    }

    private struct PlaybackState {
        var tracker = PlaybackLaneTracker()
        var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
        var resultWaiters: [UUID: [CheckedContinuation<PlaybackResult, Never>]] = [:]
        var playbackGain: Float = 0.85
        var outputLevelHoldDuration: TimeInterval = OutputLevelSmoother.defaultHoldDuration
        var isStarted = false
        var startGeneration: UInt64 = 0
        var outputLevelSmoother = OutputLevelSmoother()
        var didEmitActiveOutputLevel = false
        var isInterruptedPaused = false
    }

    /// 进程级音频硬件启停互斥锁；固定锁序：`hardwareLock -> lifecycleLock -> (playbackState | leaseCoordinator)`。
    private static let hardwareLock = OSAllocatedUnfairLock(initialState: ())

    private var graph: EngineGraph?
    private let playbackFormat: AVAudioFormat
    private let sessionController: AudioSessionController
    private let pcmConverter = try? PCMConverter(targetSampleRate: 24_000)
    private let playbackState = OSAllocatedUnfairLock(initialState: PlaybackState())

    private let inputContinuation: AsyncStream<AudioChunk>.Continuation
    private let inputTapContinuations = OSAllocatedUnfairLock(initialState: [UUID: AsyncStream<AudioChunk>.Continuation]())
    private let outputLevelContinuation: AsyncStream<Float>.Continuation
    private let sessionEventsContinuation: AsyncStream<AudioSessionEvent>.Continuation

    private let outputLevelQueue = DispatchQueue(label: "com.minimate.audioio.output-level", qos: .userInteractive)
    private let recoveryQueue = DispatchQueue(label: "com.minimate.audioio.recovery", qos: .userInitiated)
    private var outputLevelTimer: DispatchSourceTimer?
    private var configurationObserver: NSObjectProtocol?
    private var eventForwardingTask: Task<Void, Never>?
    /// 实例级生命周期锁，串行保护 `graph`、tap、启停、中断/路由重配置与 player 启停。
    private let lifecycleLock = OSAllocatedUnfairLock(initialState: ())

    public let input: AsyncStream<AudioChunk>
    public let outputLevel: AsyncStream<Float>
    public let sessionEvents: AsyncStream<AudioSessionEvent>

    public init(sessionController: AudioSessionController = AudioSessionController()) {
        self.sessionController = sessionController
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1) else {
            preconditionFailure("无法创建固定 24 kHz 单声道播放格式")
        }
        self.playbackFormat = format

        let inputPair = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let outputPair = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(8))
        let sessionPair = AsyncStream<AudioSessionEvent>.makeStream(bufferingPolicy: .bufferingNewest(16))
        self.input = inputPair.0
        self.inputContinuation = inputPair.1
        self.outputLevel = outputPair.0
        self.outputLevelContinuation = outputPair.1
        self.sessionEvents = sessionPair.0
        self.sessionEventsContinuation = sessionPair.1
    }

    public func start() async throws {
        let startGeneration: UInt64? = playbackState.withLock { s in
            if s.isStarted { return nil }
            s.isStarted = true
            s.startGeneration &+= 1
            return s.startGeneration
        }
        guard let generation = startGeneration else { return }

        guard await sessionController.requestMicrophonePermission() else {
            playbackState.withLock { s in
                if s.startGeneration == generation {
                    s.isStarted = false
                }
            }
            throw AudioIOError.microphonePermissionDenied
        }

        if Task.isCancelled || !playbackState.withLock({ $0.isStarted && $0.startGeneration == generation }) {
            playbackState.withLock { s in
                if s.startGeneration == generation {
                    s.isStarted = false
                }
            }
            return
        }

        do {
            let started = try await AudioEngineStartOrchestrator().execute(
                shouldContinue: { [weak self] in
                    guard let self else { return false }
                    return !Task.isCancelled && self.playbackState.withLock {
                        $0.isStarted && $0.startGeneration == generation
                    }
                },
                withAttempt: { [weak self] runOrderedSteps in
                    guard let self else { return false }
                    return try Self.hardwareLock.withLock {
                        try self.lifecycleLock.withLock {
                            guard !Task.isCancelled,
                                  self.playbackState.withLock({ $0.isStarted && $0.startGeneration == generation })
                            else {
                                self.playbackState.withLock { s in
                                    if s.startGeneration == generation {
                                        s.isStarted = false
                                    }
                                }
                                return false
                            }

                            var sessionActivated = false
                            var candidateEngine: AVAudioEngine?
                            var candidateInterruptible: AVAudioPlayerNode?
                            var candidateNonInterruptible: AVAudioPlayerNode?
                            var candidateMixer: AVAudioMixerNode?
                            var tapInstalled = false

                            try runOrderedSteps(.init(
                                activateSession: {
                                    try self.sessionController.configureAndActivate()
                                    sessionActivated = true
                                },
                                enableVPIO: {
                                    let engine = AVAudioEngine()
                                    candidateEngine = engine
                                    // 启用 VPIO（严禁在此前访问 mainMixerNode）
                                    try ObjCExceptionBridge.catching {
                                        try engine.inputNode.setVoiceProcessingEnabled(true)
                                    }
                                },
                                validateFormats: {
                                    guard let engine = candidateEngine else {
                                        throw AudioIOError.engineStartFailed("Missing candidate AVAudioEngine")
                                    }
                                    let inputFormat = try ObjCExceptionBridge.catching {
                                        engine.inputNode.outputFormat(forBus: 0)
                                    }
                                    let outputFormat = try ObjCExceptionBridge.catching {
                                        engine.outputNode.outputFormat(forBus: 0)
                                    }
                                    guard AudioEngineFormatValidation.isValid(
                                        sampleRate: inputFormat.sampleRate,
                                        channelCount: inputFormat.channelCount
                                    ),
                                    AudioEngineFormatValidation.isValid(
                                        sampleRate: outputFormat.sampleRate,
                                        channelCount: outputFormat.channelCount
                                    ) else {
                                        throw AudioIOError.invalidInputFormat
                                    }
                                },
                                buildPlaybackGraph: {
                                    guard let engine = candidateEngine else {
                                        throw AudioIOError.engineStartFailed("Missing candidate AVAudioEngine")
                                    }
                                    let interruptibleNode = AVAudioPlayerNode()
                                    let nonInterruptibleNode = AVAudioPlayerNode()
                                    let mixerNode = AVAudioMixerNode()
                                    candidateInterruptible = interruptibleNode
                                    candidateNonInterruptible = nonInterruptibleNode
                                    candidateMixer = mixerNode
                                    let gain = self.playbackState.withLock { $0.playbackGain }

                                    try ObjCExceptionBridge.catching {
                                        engine.attach(interruptibleNode)
                                        engine.attach(nonInterruptibleNode)
                                        engine.attach(mixerNode)
                                        engine.connect(interruptibleNode, to: mixerNode, format: self.playbackFormat)
                                        engine.connect(nonInterruptibleNode, to: mixerNode, format: self.playbackFormat)
                                        engine.connect(mixerNode, to: engine.mainMixerNode, format: nil)
                                        mixerNode.outputVolume = gain
                                    }
                                },
                                installTap: {
                                    guard let engine = candidateEngine else {
                                        throw AudioIOError.engineStartFailed("Missing candidate AVAudioEngine")
                                    }
                                    try self.installInputTap(on: engine)
                                    tapInstalled = true
                                },
                                startEngine: {
                                    guard let engine = candidateEngine else {
                                        throw AudioIOError.engineStartFailed("Missing candidate AVAudioEngine")
                                    }
                                    try ObjCExceptionBridge.catching {
                                        engine.prepare()
                                        try engine.start()
                                    }
                                },
                                rollback: {
                                    self.rollbackAttemptLocked(
                                        engine: candidateEngine,
                                        interruptiblePlayerNode: candidateInterruptible,
                                        nonInterruptiblePlayerNode: candidateNonInterruptible,
                                        tapInstalled: tapInstalled,
                                        sessionActivated: sessionActivated
                                    )
                                }
                            ))

                            guard let engine = candidateEngine,
                                  let interruptibleNode = candidateInterruptible,
                                  let nonInterruptibleNode = candidateNonInterruptible,
                                  let mixerNode = candidateMixer
                            else {
                                throw AudioIOError.engineStartFailed("Incomplete audio engine graph")
                            }

                            // 提交活跃图并启动通知观察（输出电平定时器按播放按需启停）
                            self.graph = EngineGraph(
                                engine: engine,
                                interruptiblePlayerNode: interruptibleNode,
                                nonInterruptiblePlayerNode: nonInterruptibleNode,
                                playbackMixerNode: mixerNode
                            )
                            self.sessionController.startObserving()
                            self.startEventForwardingLocked()
                            self.startObservingConfigurationChangesLocked(for: engine)
                            return true
                        }
                    }
                },
                sleep: { duration in
                    try await Task.sleep(for: duration)
                }
            )
            if !started {
                resetPlaybackStateIfCurrent(generation: generation)
            }
        } catch {
            resetPlaybackStateIfCurrent(generation: generation)
            throw AudioEngineStartOrchestrator.mapError(error)
        }
    }

    public func stop() async {
        let shouldEmitZero: Bool = Self.hardwareLock.withLock {
            lifecycleLock.withLock {
                stopOutputLevelTimerLocked()
                eventForwardingTask?.cancel()
                eventForwardingTask = nil
                if let observer = configurationObserver {
                    NotificationCenter.default.removeObserver(observer)
                    configurationObserver = nil
                }

                let activeGraph = graph
                graph = nil
                if let activeGraph {
                    Self.teardownEngineSafely(
                        engine: activeGraph.engine,
                        interruptiblePlayerNode: activeGraph.interruptiblePlayerNode,
                        nonInterruptiblePlayerNode: activeGraph.nonInterruptiblePlayerNode,
                        removeInputTap: true
                    )
                }
                sessionController.stopObserving()
                sessionController.deactivate()

                return playbackState.withLock { s in
                    s.isStarted = false
                    s.startGeneration &+= 1
                    s.isInterruptedPaused = false
                    s.tracker.resetAll()
                    s.outputLevelSmoother.reset()
                    let emitZero = s.didEmitActiveOutputLevel
                    s.didEmitActiveOutputLevel = false
                    let waiters = s.waiters.values.flatMap { $0 }
                    s.waiters.removeAll()
                    for waiter in waiters { waiter.resume() }
                    let resultWaiters = s.resultWaiters.values.flatMap { $0 }
                    s.resultWaiters.removeAll()
                    for waiter in resultWaiters { waiter.resume(returning: .stopped) }
                    return emitZero
                }
            }
        }
        if shouldEmitZero {
            scheduleZeroOutputLevelEmission()
        }
    }

    public func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async {
        await enqueue(chunk, turnID: turnID, interruptible: interruptible, envelopeOverride: nil)
    }

    public func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool, envelopeOverride: OutputLevelEnvelope?) async {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else { return }

        let lane: PlaybackLane = interruptible ? .interruptible : .nonInterruptible
        let envelope = envelopeOverride ?? OutputLevelEnvelope.build(from: chunk)

        lifecycleLock.withLock {
            guard let g = graph, let buffer = makePlaybackBuffer(from: chunk) else { return }
            let player = interruptible ? g.interruptiblePlayerNode : g.nonInterruptiblePlayerNode
            let now = ProcessInfo.processInfo.systemUptime
            let generation = playbackState.withLock { s in
                s.tracker.enqueue(
                    turnID: turnID,
                    lane: lane,
                    duration: chunk.duration,
                    envelope: envelope,
                    at: now
                )
            }
            do {
                try ObjCExceptionBridge.catching {
                    player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                        self?.playbackBufferDidComplete(in: lane, generation: generation)
                    }
                }
            } catch {
                playbackState.withLock { s in
                    _ = s.tracker.completeBuffer(in: lane, generation: generation, at: now)
                    resumeFinishedWaitersLocked(&s, result: .stopped)
                }
                return
            }
            _ = try? ObjCExceptionBridge.catching {
                if g.engine.isRunning, !player.isPlaying {
                    player.play()
                }
            }
            ensureOutputLevelTimerRunningLocked()
        }
    }

    /// IO-5 / AF-2：仅清除可打断 lane；不可打断 lane 继续播放。
    public func flush() async {
        let shouldEmitZero: Bool = lifecycleLock.withLock {
            _ = try? ObjCExceptionBridge.catching {
                graph?.interruptiblePlayerNode.stop()
            }
            let (emitZero, keepAlive) = playbackState.withLock { s -> (Bool, Bool) in
                s.tracker.flushInterruptible()
                resumeFinishedWaitersLocked(&s, result: .stopped)
                let emitZero: Bool
                if !s.tracker.isPlaying, s.didEmitActiveOutputLevel {
                    s.outputLevelSmoother.reset()
                    s.didEmitActiveOutputLevel = false
                    emitZero = true
                } else {
                    emitZero = false
                }
                let keepAlive = OutputLevelTimerPolicy.shouldKeepTimerAlive(
                    isStarted: s.isStarted,
                    isPlaying: s.tracker.isPlaying,
                    isInterruptedPaused: s.isInterruptedPaused,
                    didEmitActiveOutputLevel: s.didEmitActiveOutputLevel
                )
                return (emitZero, keepAlive)
            }
            if !keepAlive {
                stopOutputLevelTimerLocked()
            }
            if let g = graph,
               playbackState.withLock({ $0.tracker.hasItems(in: .interruptible) })
            {
                _ = try? ObjCExceptionBridge.catching {
                    if g.engine.isRunning, !g.interruptiblePlayerNode.isPlaying {
                        g.interruptiblePlayerNode.play()
                    }
                }
            }
            return emitZero
        }
        if shouldEmitZero {
            scheduleZeroOutputLevelEmission()
        }
    }

    /// IO-5 / AF-3：先停止包含该 turn 的 lane，再递增代际并清理队列与唤醒等待者。
    public func cancel(turnID: UUID) async {
        let shouldEmitZero: Bool = lifecycleLock.withLock {
            let lanes = playbackState.withLock { s in
                s.tracker.lanesContaining(turnID: turnID)
            }
            if lanes.interruptible {
                _ = try? ObjCExceptionBridge.catching {
                    graph?.interruptiblePlayerNode.stop()
                }
            }
            if lanes.nonInterruptible {
                _ = try? ObjCExceptionBridge.catching {
                    graph?.nonInterruptiblePlayerNode.stop()
                }
            }

            let (emitZero, keepAlive) = playbackState.withLock { s -> (Bool, Bool) in
                s.tracker.clearLanes(
                    interruptible: lanes.interruptible,
                    nonInterruptible: lanes.nonInterruptible
                )
                resumeFinishedWaitersLocked(&s, result: .stopped)
                let emitZero: Bool
                if !s.tracker.isPlaying, s.didEmitActiveOutputLevel {
                    s.outputLevelSmoother.reset()
                    s.didEmitActiveOutputLevel = false
                    emitZero = true
                } else {
                    emitZero = false
                }
                let keepAlive = OutputLevelTimerPolicy.shouldKeepTimerAlive(
                    isStarted: s.isStarted,
                    isPlaying: s.tracker.isPlaying,
                    isInterruptedPaused: s.isInterruptedPaused,
                    didEmitActiveOutputLevel: s.didEmitActiveOutputLevel
                )
                return (emitZero, keepAlive)
            }
            if !keepAlive {
                stopOutputLevelTimerLocked()
            }
            return emitZero
        }
        if shouldEmitZero {
            scheduleZeroOutputLevelEmission()
        }
    }

    public var isPlaying: Bool {
        get async {
            playbackState.withLock { $0.tracker.isPlaying }
        }
    }

    public var remainingInterruptiblePlaybackDuration: TimeInterval {
        get async {
            playbackState.withLock {
                $0.tracker.remainingInterruptibleDuration(at: ProcessInfo.processInfo.systemUptime)
            }
        }
    }

    public func waitForTurnPlaybackEnd(_ turnID: UUID) async {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = playbackState.withLock { s -> Bool in
                if s.tracker.inFlightCount(for: turnID) == 0 {
                    return true
                }
                s.waiters[turnID, default: []].append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    public func waitForTurnPlaybackResult(_ turnID: UUID) async -> PlaybackResult {
        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = playbackState.withLock { s -> Bool in
                if s.tracker.inFlightCount(for: turnID) == 0 {
                    return true
                }
                s.resultWaiters[turnID, default: []].append(continuation)
                return false
            }
            if shouldResumeImmediately {
                continuation.resume(returning: .completed)
            }
        }
    }

    public func setPlaybackGain(_ gain: Float) async {
        let clamped = min(1.0, max(0.0, gain))
        lifecycleLock.withLock {
            playbackState.withLock { s in
                s.playbackGain = clamped
            }
            graph?.playbackMixerNode.outputVolume = clamped
        }
    }

    public func setOutputLevelHoldDuration(_ seconds: TimeInterval) async {
        let clamped = seconds.isFinite ? min(1.0, max(0.0, seconds)) : OutputLevelSmoother.defaultHoldDuration
        let frames = OutputLevelSmoother.holdFrames(forDurationSeconds: clamped)
        playbackState.withLock { s in
            s.outputLevelHoldDuration = clamped
            s.outputLevelSmoother.setHoldFrames(frames)
        }
    }

    private func resetPlaybackStateIfCurrent(generation: UInt64) {
        playbackState.withLock { s in
            guard s.startGeneration == generation else { return }
            s.isStarted = false
            s.isInterruptedPaused = false
            s.tracker.resetAll()
            s.outputLevelSmoother.reset()
            s.didEmitActiveOutputLevel = false
        }
    }

    private static func teardownEngineSafely(
        engine: AVAudioEngine?,
        interruptiblePlayerNode: AVAudioPlayerNode?,
        nonInterruptiblePlayerNode: AVAudioPlayerNode?,
        removeInputTap: Bool
    ) {
        ObjCExceptionBridge.performIsolatedSteps([
            { interruptiblePlayerNode?.stop() },
            { nonInterruptiblePlayerNode?.stop() },
            {
                if removeInputTap {
                    engine?.inputNode.removeTap(onBus: 0)
                }
            },
            { engine?.stop() },
            { engine?.reset() },
        ])
    }

    private func rollbackAttemptLocked(
        engine: AVAudioEngine?,
        interruptiblePlayerNode: AVAudioPlayerNode?,
        nonInterruptiblePlayerNode: AVAudioPlayerNode?,
        tapInstalled: Bool,
        sessionActivated: Bool
    ) {
        stopOutputLevelTimerLocked()
        eventForwardingTask?.cancel()
        eventForwardingTask = nil
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        graph = nil
        Self.teardownEngineSafely(
            engine: engine,
            interruptiblePlayerNode: interruptiblePlayerNode,
            nonInterruptiblePlayerNode: nonInterruptiblePlayerNode,
            removeInputTap: tapInstalled
        )
        sessionController.stopObserving()
        if sessionActivated {
            sessionController.deactivate()
        }
    }

    private func makePlaybackBuffer(from chunk: AudioChunk) -> AVAudioPCMBuffer? {
        var converted = chunk
        if chunk.sampleRate != 24_000 {
            guard let converter = pcmConverter,
                  let convertedChunk = try? converter.convert(chunk)
            else { return nil }
            converted = convertedChunk
        }

        let frameCount = AVAudioFrameCount(converted.samples.count)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: playbackFormat, frameCapacity: frameCount),
              let destination = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = frameCount
        for (index, sample) in converted.samples.enumerated() {
            destination[index] = Float(sample) / 32768.0
        }
        return buffer
    }

    private func installInputTap(on engine: AVAudioEngine) throws {
        try ObjCExceptionBridge.catching {
            let inputNode = engine.inputNode
            inputNode.removeTap(onBus: 0)
            let hardwareFormat = inputNode.outputFormat(forBus: 0)
            guard AudioEngineFormatValidation.isValid(
                sampleRate: hardwareFormat.sampleRate,
                channelCount: hardwareFormat.channelCount
            ) else {
                throw AudioIOError.invalidInputFormat
            }

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, time in
                guard let self else { return }
                let sampleRate = Int(buffer.format.sampleRate.rounded())
                guard sampleRate > 0, buffer.frameLength > 0 else { return }
                let count = Int(buffer.frameLength)
                let samples: [Int16]

                if let floatChannels = buffer.floatChannelData {
                    samples = AudioSampleConverter.floatToInt16(
                        UnsafeBufferPointer(start: floatChannels[0], count: count)
                    )
                } else if let intChannels = buffer.int16ChannelData {
                    samples = Array(UnsafeBufferPointer(start: intChannels[0], count: count))
                } else {
                    return
                }

                let chunk = AudioChunk(
                    samples: samples,
                    sampleRate: sampleRate,
                    hostTime: time.hostTime
                )
                self.inputContinuation.yield(chunk)
                let taps = self.inputTapContinuations.withLock { $0.isEmpty ? [] : Array($0.values) }
                for tap in taps {
                    tap.yield(chunk)
                }
            }
        }
    }

    public func makeInputTap() -> AsyncStream<AudioChunk> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<AudioChunk>.makeStream(bufferingPolicy: .bufferingNewest(32))
        continuation.onTermination = { [weak self] _ in
            self?.inputTapContinuations.withLock { taps in
                _ = taps.removeValue(forKey: id)
            }
        }
        inputTapContinuations.withLock { taps in
            taps[id] = continuation
        }
        return stream
    }

    private func ensureOutputLevelTimerRunningLocked() {
        guard outputLevelTimer == nil else { return }
        let shouldRun = playbackState.withLock {
            OutputLevelTimerPolicy.shouldRunTimer(
                isStarted: $0.isStarted,
                isPlaying: $0.tracker.isPlaying,
                isInterruptedPaused: $0.isInterruptedPaused
            )
        }
        guard shouldRun else { return }
        startOutputLevelTimerLocked()
    }

    private func startOutputLevelTimerLocked() {
        stopOutputLevelTimerLocked()
        let timer = DispatchSource.makeTimerSource(queue: outputLevelQueue)
        timer.schedule(deadline: .now() + .milliseconds(25), repeating: .milliseconds(25), leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.sampleAndEmitOutputLevel()
        }
        outputLevelTimer = timer
        timer.resume()
    }

    private func stopOutputLevelTimerLocked() {
        outputLevelTimer?.setEventHandler {}
        outputLevelTimer?.cancel()
        outputLevelTimer = nil
    }

    /// 仅从串行 `outputLevelQueue` 调用；严格遵守 `lifecycleLock -> playbackState` 锁序并二次核验空闲后再停表。
    private func stopOutputLevelTimerIfIdle() {
        lifecycleLock.withLock {
            let keepAlive = playbackState.withLock {
                OutputLevelTimerPolicy.shouldKeepTimerAlive(
                    isStarted: $0.isStarted,
                    isPlaying: $0.tracker.isPlaying,
                    isInterruptedPaused: $0.isInterruptedPaused,
                    didEmitActiveOutputLevel: $0.didEmitActiveOutputLevel
                )
            }
            if !keepAlive {
                stopOutputLevelTimerLocked()
            }
        }
    }

    private func sampleAndEmitOutputLevel() {
        let now = ProcessInfo.processInfo.systemUptime
        let decision = playbackState.withLock { s in
            OutputLevelTimerPolicy.evaluateTick(
                isStarted: s.isStarted,
                isPlaying: s.tracker.isPlaying,
                isInterruptedPaused: s.isInterruptedPaused,
                rawLevel: { s.tracker.rawOutputLevel(at: now) },
                smoother: &s.outputLevelSmoother,
                didEmitActiveOutputLevel: &s.didEmitActiveOutputLevel
            )
        }
        if let levelToEmit = decision.levelToEmit {
            outputLevelContinuation.yield(levelToEmit)
        }
        if decision.shouldStopTimer {
            stopOutputLevelTimerIfIdle()
        }
    }

    private func scheduleZeroOutputLevelEmission() {
        outputLevelQueue.async { [weak self] in
            guard let self else { return }
            let shouldYieldZero = self.playbackState.withLock { s -> Bool in
                !OutputLevelTimerPolicy.shouldRunTimer(
                    isStarted: s.isStarted,
                    isPlaying: s.tracker.isPlaying,
                    isInterruptedPaused: s.isInterruptedPaused
                )
            }
            if shouldYieldZero {
                self.outputLevelContinuation.yield(0)
            }
        }
    }

    private func scheduleZeroAndStopTimerIfIdle(emitZero: Bool) {
        outputLevelQueue.async { [weak self] in
            guard let self else { return }
            if emitZero {
                let shouldYieldZero = self.playbackState.withLock { s -> Bool in
                    !OutputLevelTimerPolicy.shouldRunTimer(
                        isStarted: s.isStarted,
                        isPlaying: s.tracker.isPlaying,
                        isInterruptedPaused: s.isInterruptedPaused
                    )
                }
                if shouldYieldZero {
                    self.outputLevelContinuation.yield(0)
                }
            }
            self.stopOutputLevelTimerIfIdle()
        }
    }

    private func playbackBufferDidComplete(in lane: PlaybackLane, generation: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        let (shouldEmitZero, shouldStopTimer) = playbackState.withLock { s -> (Bool, Bool) in
            guard s.tracker.completeBuffer(in: lane, generation: generation, at: now) else {
                return (false, false)
            }
            resumeFinishedWaitersLocked(&s, result: .completed)
            let stopTimer = !s.tracker.isPlaying
            if stopTimer, s.didEmitActiveOutputLevel {
                s.outputLevelSmoother.reset()
                s.didEmitActiveOutputLevel = false
                return (true, true)
            }
            return (false, stopTimer)
        }
        if shouldEmitZero || shouldStopTimer {
            scheduleZeroAndStopTimerIfIdle(emitZero: shouldEmitZero)
        }
    }

    private func resumeFinishedWaitersLocked(_ state: inout PlaybackState, result: PlaybackResult) {
        let finished = state.waiters.keys.filter { state.tracker.inFlightCount(for: $0) == 0 }
        for turnID in finished {
            let waiters = state.waiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
        let finishedResults = state.resultWaiters.keys.filter { state.tracker.inFlightCount(for: $0) == 0 }
        for turnID in finishedResults {
            let waiters = state.resultWaiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume(returning: result)
            }
        }
    }

    private func startEventForwardingLocked() {
        eventForwardingTask?.cancel()
        eventForwardingTask = Task { [weak self] in
            guard let self else { return }
            for await event in self.sessionController.events {
                if Task.isCancelled { break }
                self.sessionEventsContinuation.yield(event)
                switch event {
                case .interruptionBegan:
                    let shouldEmitZero: Bool = self.lifecycleLock.withLock {
                        guard self.playbackState.withLock({ $0.isStarted }),
                              let g = self.graph
                        else { return false }
                        _ = try? ObjCExceptionBridge.catching {
                            g.engine.pause()
                        }
                        let now = ProcessInfo.processInfo.systemUptime
                        let (emitZero, keepAlive) = self.playbackState.withLock { s -> (Bool, Bool) in
                            s.isInterruptedPaused = true
                            s.tracker.pause(at: now)
                            let emitZero: Bool
                            if s.didEmitActiveOutputLevel {
                                s.outputLevelSmoother.reset()
                                s.didEmitActiveOutputLevel = false
                                emitZero = true
                            } else {
                                emitZero = false
                            }
                            let keepAlive = OutputLevelTimerPolicy.shouldKeepTimerAlive(
                                isStarted: s.isStarted,
                                isPlaying: s.tracker.isPlaying,
                                isInterruptedPaused: s.isInterruptedPaused,
                                didEmitActiveOutputLevel: s.didEmitActiveOutputLevel
                            )
                            return (emitZero, keepAlive)
                        }
                        if !keepAlive {
                            self.stopOutputLevelTimerLocked()
                        }
                        return emitZero
                    }
                    if shouldEmitZero {
                        self.scheduleZeroOutputLevelEmission()
                    }
                case .interruptionEnded(let shouldResume):
                    if shouldResume {
                        self.recoveryQueue.async { [weak self] in
                            self?.recoverEngineAfterRouteOrInterruption()
                        }
                    }
                case .routeChanged:
                    self.recoveryQueue.async { [weak self] in
                        self?.recoverEngineAfterRouteOrInterruption()
                    }
                }
            }
        }
    }

    private func startObservingConfigurationChangesLocked(for engine: AVAudioEngine) {
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        configurationObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            self.sessionEventsContinuation.yield(.routeChanged(reason: "configurationChange"))
            self.recoveryQueue.async { [weak self] in
                self?.recoverEngineAfterRouteOrInterruption()
            }
        }
    }

    private func recoverEngineAfterRouteOrInterruption() {
        Self.hardwareLock.withLock {
            lifecycleLock.withLock {
                let started = playbackState.withLock { $0.isStarted }
                guard started, let g = graph else { return }
                do {
                    try ObjCExceptionBridge.catching {
                        let inputFormat = g.engine.inputNode.outputFormat(forBus: 0)
                        let outputFormat = g.engine.outputNode.outputFormat(forBus: 0)
                        guard AudioEngineFormatValidation.isValid(
                            sampleRate: inputFormat.sampleRate,
                            channelCount: inputFormat.channelCount
                        ),
                        AudioEngineFormatValidation.isValid(
                            sampleRate: outputFormat.sampleRate,
                            channelCount: outputFormat.channelCount
                        ) else {
                            throw AudioIOError.invalidInputFormat
                        }
                        try installInputTap(on: g.engine)
                        if !g.engine.isRunning {
                            g.engine.prepare()
                            try g.engine.start()
                        }
                    }
                    guard g.engine.isRunning else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    playbackState.withLock { s in
                        s.isInterruptedPaused = false
                        s.tracker.resume(at: now)
                    }
                    if playbackState.withLock({ $0.tracker.hasItems(in: .interruptible) }) {
                        _ = try? ObjCExceptionBridge.catching {
                            if g.engine.isRunning, !g.interruptiblePlayerNode.isPlaying {
                                g.interruptiblePlayerNode.play()
                            }
                        }
                    }
                    if playbackState.withLock({ $0.tracker.hasItems(in: .nonInterruptible) }) {
                        _ = try? ObjCExceptionBridge.catching {
                            if g.engine.isRunning, !g.nonInterruptiblePlayerNode.isPlaying {
                                g.nonInterruptiblePlayerNode.play()
                            }
                        }
                    }
                    ensureOutputLevelTimerRunningLocked()
                } catch {
                    // 路由切换瞬间格式可能暂不可用或发生瞬态异常；下一次 route/configuration 通知会再次恢复。
                }
            }
        }
    }

    deinit {
        outputLevelTimer?.setEventHandler {}
        outputLevelTimer?.cancel()
        outputLevelTimer = nil
        eventForwardingTask?.cancel()
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let g = graph {
            Self.teardownEngineSafely(
                engine: g.engine,
                interruptiblePlayerNode: g.interruptiblePlayerNode,
                nonInterruptiblePlayerNode: g.nonInterruptiblePlayerNode,
                removeInputTap: true
            )
        }
        sessionController.stopObserving()
        sessionController.deactivate()
        playbackState.withLock { s in
            for waiters in s.waiters.values {
                for waiter in waiters { waiter.resume() }
            }
            for waiters in s.resultWaiters.values {
                for waiter in waiters { waiter.resume(returning: .stopped) }
            }
            s.waiters.removeAll()
            s.resultWaiters.removeAll()
        }
        inputContinuation.finish()
        let taps = inputTapContinuations.withLock { dict -> [AsyncStream<AudioChunk>.Continuation] in
            let values = Array(dict.values)
            dict.removeAll()
            return values
        }
        for tap in taps {
            tap.finish()
        }
        outputLevelContinuation.finish()
        sessionEventsContinuation.finish()
    }
}
#endif
