import Foundation
import os
import MMCore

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
    }

    private(set) var interruptibleGeneration: UInt64 = 0
    private(set) var nonInterruptibleGeneration: UInt64 = 0
    private var interruptibleOrder: [QueuedBuffer] = []
    private var nonInterruptibleOrder: [UUID] = []
    private var interruptibleHeadStartedAt: TimeInterval?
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
            nonInterruptibleOrder.contains(turnID)
        )
    }

    mutating func enqueue(
        turnID: UUID,
        lane: PlaybackLane,
        duration: TimeInterval = 0,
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
            interruptibleOrder.append(QueuedBuffer(turnID: turnID, duration: safeDuration))
            generation = interruptibleGeneration
        case .nonInterruptible:
            nonInterruptibleOrder.append(turnID)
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
            turnID = nonInterruptibleOrder.isEmpty ? nil : nonInterruptibleOrder.removeFirst()
        }
        if let turnID {
            decrementTurn(turnID, by: 1)
        }
        return true
    }

    /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒，>= 0）。
    func remainingInterruptibleDuration(at now: TimeInterval) -> TimeInterval {
        guard let head = interruptibleOrder.first else { return 0 }
        let safeNow = now.isFinite ? now : (interruptibleHeadStartedAt ?? 0)
        let total = interruptibleOrder.reduce(0.0) { $0 + $1.duration }
        let startedAt = interruptibleHeadStartedAt ?? safeNow
        let elapsedInHead = min(head.duration, max(0, safeNow - startedAt))
        return max(0, total - elapsedInHead)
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
            let removed = nonInterruptibleOrder
            nonInterruptibleOrder.removeAll()
            decrementBatch(removed)
        }
    }

    mutating func resetAll() {
        interruptibleGeneration &+= 1
        nonInterruptibleGeneration &+= 1
        interruptibleOrder.removeAll()
        nonInterruptibleOrder.removeAll()
        interruptibleHeadStartedAt = nil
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
    /// 动态调整 TTS 播放增益（0.0...1.0），用于 V8 回声调参。
    func setPlaybackGain(_ gain: Float) async
    /// 当前可打断 lane 已入队待播音频的精确剩余时长（秒）。
    var remainingInterruptiblePlaybackDuration: TimeInterval { get async }
}

public extension AudioIO {
    /// AF-1：默认 `interruptible = true`。
    func enqueue(_ chunk: AudioChunk, turnID: UUID) async {
        await enqueue(chunk, turnID: turnID, interruptible: true)
    }

    var sessionEvents: AsyncStream<AudioSessionEvent> {
        AsyncStream { $0.finish() }
    }

    func waitForTurnPlaybackEnd(_ turnID: UUID) async {}
    func setPlaybackGain(_ gain: Float) async {}
    var remainingInterruptiblePlaybackDuration: TimeInterval {
        get async { 0 }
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
        var outputLevelContinuation: AsyncStream<Float>.Continuation?
        var sessionEventsContinuation: AsyncStream<AudioSessionEvent>.Continuation?
        var recordedItems: [RecordedItem] = []
        var pending: [UUID: PendingItem] = [:]
        var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
        var flushCount = 0
        var cancelledTurnIDs: [UUID] = []
        var startCount = 0
        var stopCount = 0
        var playbackGain: Float = 0.85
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
    /// 测试可观测性：当前阻塞在 `waitForTurnPlaybackEnd` 的 waiter 总数。
    public var playbackWaiterCount: Int {
        state.withLock { s in
            s.waiters.values.reduce(0) { $0 + $1.count }
        }
    }

    public func emitInput(_ chunk: AudioChunk) {
        _ = state.withLock { $0.inputContinuation?.yield(chunk) }
    }

    public func finishInput() {
        state.withLock { $0.inputContinuation?.finish() }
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
            resumeFinishedTurnWaitersLocked(&s)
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
            resumeFinishedTurnWaitersLocked(&s)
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

    public func setPlaybackGain(_ gain: Float) async {
        state.withLock { s in
            s.playbackGain = min(1.0, max(0.0, gain))
        }
    }

    private func completePendingItem(id: UUID) {
        state.withLock { s in
            guard s.pending.removeValue(forKey: id) != nil else { return }
            resumeFinishedTurnWaitersLocked(&s)
        }
    }

    private func pendingCount(for turnID: UUID, in state: State) -> Int {
        state.pending.values.reduce(0) { count, item in
            count + (item.turnID == turnID ? 1 : 0)
        }
    }

    private func resumeFinishedTurnWaitersLocked(_ state: inout State) {
        let finishedTurns = state.waiters.keys.filter { turnID in
            !state.pending.values.contains { $0.turnID == turnID }
        }
        for turnID in finishedTurns {
            let waiters = state.waiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume()
            }
        }
    }

    deinit {
        state.withLock { s in
            s.inputContinuation?.finish()
            s.outputLevelContinuation?.finish()
            s.sessionEventsContinuation?.finish()
            for item in s.pending.values {
                item.task?.cancel()
            }
            for waiters in s.waiters.values {
                for waiter in waiters { waiter.resume() }
            }
            s.pending.removeAll()
            s.waiters.removeAll()
        }
    }
}

#if os(iOS)
import AVFoundation

/// iOS 单引擎采集/播放实现：输入启用系统 voice processing（AEC），播放经双 `AVAudioPlayerNode` 汇入同一引擎（IO-2 / AF-2 / AF-3）。
public final class AVAudioEngineIO: AudioIO, @unchecked Sendable {
    private struct PlaybackState {
        var tracker = PlaybackLaneTracker()
        var waiters: [UUID: [CheckedContinuation<Void, Never>]] = [:]
        var playbackGain: Float = 0.85
        var isStarted = false
        var outputLevelThrottle = MachHostTimeThrottle.system(minimumIntervalNanoseconds: 25_000_000)
    }

    private let engine = AVAudioEngine()
    private let interruptiblePlayerNode = AVAudioPlayerNode()
    private let nonInterruptiblePlayerNode = AVAudioPlayerNode()
    private let playbackMixerNode = AVAudioMixerNode()
    private let playbackFormat: AVAudioFormat
    private let sessionController: AudioSessionController
    private let pcmConverter = try? PCMConverter(targetSampleRate: 24_000)
    private let playbackState = OSAllocatedUnfairLock(initialState: PlaybackState())

    private let inputContinuation: AsyncStream<AudioChunk>.Continuation
    private let outputLevelContinuation: AsyncStream<Float>.Continuation
    private let sessionEventsContinuation: AsyncStream<AudioSessionEvent>.Continuation

    private var configurationObserver: NSObjectProtocol?
    private var eventForwardingTask: Task<Void, Never>?
    /// 串行保护 `AVAudioEngine` 图、tap、启停、中断/路由重配置与 player 启停；锁序恒为 `lifecycleLock -> playbackState`。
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

        engine.attach(interruptiblePlayerNode)
        engine.attach(nonInterruptiblePlayerNode)
        engine.attach(playbackMixerNode)
        engine.connect(interruptiblePlayerNode, to: playbackMixerNode, format: format)
        engine.connect(nonInterruptiblePlayerNode, to: playbackMixerNode, format: format)
        engine.connect(playbackMixerNode, to: engine.mainMixerNode, format: nil)
        playbackMixerNode.outputVolume = playbackState.withLock { $0.playbackGain }
    }

    public func start() async throws {
        let alreadyStarted = playbackState.withLock { s -> Bool in
            if s.isStarted { return true }
            s.isStarted = true
            return false
        }
        guard !alreadyStarted else { return }

        guard await sessionController.requestMicrophonePermission() else {
            playbackState.withLock { $0.isStarted = false }
            throw AudioIOError.microphonePermissionDenied
        }

        try lifecycleLock.withLock {
            guard playbackState.withLock({ $0.isStarted }) else { return }
            var sessionActivated = false
            do {
                try sessionController.configureAndActivate()
                sessionActivated = true
                try engine.inputNode.setVoiceProcessingEnabled(true)
                try installInputTap()
                try installOutputLevelTap()
                engine.prepare()
                try engine.start()
                sessionController.startObserving()
                startEventForwardingLocked()
                startObservingConfigurationChangesLocked()
            } catch let error as AudioIOError {
                rollbackStartLocked(sessionActivated: sessionActivated)
                throw error
            } catch {
                rollbackStartLocked(sessionActivated: sessionActivated)
                throw AudioIOError.engineStartFailed(error.localizedDescription)
            }
        }
    }

    public func stop() async {
        lifecycleLock.withLock {
            eventForwardingTask?.cancel()
            eventForwardingTask = nil
            if let observer = configurationObserver {
                NotificationCenter.default.removeObserver(observer)
                configurationObserver = nil
            }

            interruptiblePlayerNode.stop()
            nonInterruptiblePlayerNode.stop()
            engine.inputNode.removeTap(onBus: 0)
            playbackMixerNode.removeTap(onBus: 0)
            engine.stop()
            sessionController.stopObserving()
            sessionController.deactivate()

            playbackState.withLock { s in
                s.isStarted = false
                s.tracker.resetAll()
                let waiters = s.waiters.values.flatMap { $0 }
                s.waiters.removeAll()
                for waiter in waiters { waiter.resume() }
            }
        }
    }

    public func enqueue(_ chunk: AudioChunk, turnID: UUID, interruptible: Bool) async {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else { return }

        let lane: PlaybackLane = interruptible ? .interruptible : .nonInterruptible

        lifecycleLock.withLock {
            guard let buffer = makePlaybackBuffer(from: chunk) else { return }
            let player = interruptible ? interruptiblePlayerNode : nonInterruptiblePlayerNode
            let now = ProcessInfo.processInfo.systemUptime
            let generation = playbackState.withLock { s in
                s.tracker.enqueue(turnID: turnID, lane: lane, duration: chunk.duration, at: now)
            }
            player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                self?.playbackBufferDidComplete(in: lane, generation: generation)
            }
            if engine.isRunning, !player.isPlaying {
                player.play()
            }
        }
    }

    /// IO-5 / AF-2：仅清除可打断 lane；不可打断 lane 继续播放。
    public func flush() async {
        lifecycleLock.withLock {
            interruptiblePlayerNode.stop()
            playbackState.withLock { s in
                s.tracker.flushInterruptible()
                resumeFinishedWaitersLocked(&s)
            }
            if engine.isRunning,
               playbackState.withLock({ $0.tracker.hasItems(in: .interruptible) }),
               !interruptiblePlayerNode.isPlaying
            {
                interruptiblePlayerNode.play()
            }
        }
    }

    /// IO-5 / AF-3：先停止包含该 turn 的 lane，再递增代际并清理队列与唤醒等待者。
    public func cancel(turnID: UUID) async {
        lifecycleLock.withLock {
            let lanes = playbackState.withLock { s in
                s.tracker.lanesContaining(turnID: turnID)
            }
            if lanes.interruptible { interruptiblePlayerNode.stop() }
            if lanes.nonInterruptible { nonInterruptiblePlayerNode.stop() }

            playbackState.withLock { s in
                s.tracker.clearLanes(
                    interruptible: lanes.interruptible,
                    nonInterruptible: lanes.nonInterruptible
                )
                resumeFinishedWaitersLocked(&s)
            }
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

    public func setPlaybackGain(_ gain: Float) async {
        let clamped = min(1.0, max(0.0, gain))
        playbackState.withLock { s in
            s.playbackGain = clamped
        }
        playbackMixerNode.outputVolume = clamped
    }

    private func rollbackStartLocked(sessionActivated: Bool) {
        eventForwardingTask?.cancel()
        eventForwardingTask = nil
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
            configurationObserver = nil
        }
        interruptiblePlayerNode.stop()
        nonInterruptiblePlayerNode.stop()
        engine.inputNode.removeTap(onBus: 0)
        playbackMixerNode.removeTap(onBus: 0)
        if engine.isRunning {
            engine.stop()
        }
        sessionController.stopObserving()
        if sessionActivated {
            sessionController.deactivate()
        }
        playbackState.withLock { s in
            s.isStarted = false
            s.tracker.resetAll()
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

    private func installInputTap() throws {
        let inputNode = engine.inputNode
        inputNode.removeTap(onBus: 0)
        let hardwareFormat = inputNode.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw AudioIOError.invalidInputFormat
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, time in
            guard let self else { return }
            let sampleRate = Int(buffer.format.sampleRate.rounded())
            guard sampleRate > 0, buffer.frameLength > 0 else { return }
            let count = Int(buffer.frameLength)
            var samples = [Int16]()
            samples.reserveCapacity(count)

            if let floatChannels = buffer.floatChannelData {
                let channel = floatChannels[0]
                for index in 0..<count {
                    let value = max(-1.0, min(1.0, channel[index]))
                    samples.append(Int16((value * 32767.0).rounded()))
                }
            } else if let intChannels = buffer.int16ChannelData {
                let channel = intChannels[0]
                for index in 0..<count {
                    samples.append(channel[index])
                }
            } else {
                return
            }

            self.inputContinuation.yield(AudioChunk(
                samples: samples,
                sampleRate: sampleRate,
                hostTime: time.hostTime
            ))
        }
    }

    private func installOutputLevelTap() throws {
        playbackMixerNode.removeTap(onBus: 0)
        playbackMixerNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, time in
            guard let self, buffer.frameLength > 0 else { return }

            var sumSquares: Float = 0
            let count = Int(buffer.frameLength)
            if let floatChannels = buffer.floatChannelData {
                let channel = floatChannels[0]
                for index in 0..<count {
                    let value = channel[index]
                    sumSquares += value * value
                }
            } else if let intChannels = buffer.int16ChannelData {
                let channel = intChannels[0]
                for index in 0..<count {
                    let value = Float(channel[index]) / 32768.0
                    sumSquares += value * value
                }
            }

            let playing = self.playbackState.withLock { $0.tracker.isPlaying }
            let rms = playing ? sqrt(sumSquares / Float(max(1, count))) : 0
            let level = max(0, min(1, rms * 2.0))

            // mach host time 的单位由 mach_timebase_info 给定；这里比较的是已正确换算的 25 ms host-tick 阈值。
            let shouldEmit = self.playbackState.withLock { s -> Bool in
                s.outputLevelThrottle.shouldEmit(atHostTime: time.hostTime)
            }
            if shouldEmit {
                self.outputLevelContinuation.yield(level)
            }
        }
    }

    private func playbackBufferDidComplete(in lane: PlaybackLane, generation: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        playbackState.withLock { s in
            guard s.tracker.completeBuffer(in: lane, generation: generation, at: now) else { return }
            resumeFinishedWaitersLocked(&s)
        }
    }

    private func resumeFinishedWaitersLocked(_ state: inout PlaybackState) {
        let finished = state.waiters.keys.filter { state.tracker.inFlightCount(for: $0) == 0 }
        for turnID in finished {
            let waiters = state.waiters.removeValue(forKey: turnID) ?? []
            for waiter in waiters {
                waiter.resume()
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
                    self.lifecycleLock.withLock {
                        guard self.playbackState.withLock({ $0.isStarted }) else { return }
                        self.engine.pause()
                    }
                case .interruptionEnded(let shouldResume):
                    if shouldResume {
                        self.recoverEngineAfterRouteOrInterruption()
                    }
                case .routeChanged:
                    self.recoverEngineAfterRouteOrInterruption()
                }
            }
        }
    }

    private func startObservingConfigurationChangesLocked() {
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
            self.recoverEngineAfterRouteOrInterruption()
        }
    }

    private func recoverEngineAfterRouteOrInterruption() {
        lifecycleLock.withLock {
            let started = playbackState.withLock { $0.isStarted }
            guard started else { return }
            do {
                try installInputTap()
                if !engine.isRunning {
                    engine.prepare()
                    try engine.start()
                }
                guard engine.isRunning else { return }
                if playbackState.withLock({ $0.tracker.hasItems(in: .interruptible) }),
                   !interruptiblePlayerNode.isPlaying
                {
                    interruptiblePlayerNode.play()
                }
                if playbackState.withLock({ $0.tracker.hasItems(in: .nonInterruptible) }),
                   !nonInterruptiblePlayerNode.isPlaying
                {
                    nonInterruptiblePlayerNode.play()
                }
            } catch {
                // 路由切换瞬间格式可能暂不可用；下一次 route/configuration 通知会再次恢复。
            }
        }
    }

    deinit {
        eventForwardingTask?.cancel()
        if let observer = configurationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        interruptiblePlayerNode.stop()
        nonInterruptiblePlayerNode.stop()
        engine.stop()
        inputContinuation.finish()
        outputLevelContinuation.finish()
        sessionEventsContinuation.finish()
    }
}
#endif
