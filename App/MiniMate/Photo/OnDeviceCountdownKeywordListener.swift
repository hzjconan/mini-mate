import Foundation
import MMAudio
import MMCore
import MMPhoto
import os

/// 拍照倒数阶段专用纯端侧关键词监听器：
/// 复用 `AudioIO.makeInputTap()` 旁路 PCM 与 `OnDeviceStopPhraseRecognizer` 流式识别，
/// 仅识别「等一下 / 停一下 / 还没好」等暂停词与「不拍了 / 取消 / 算了」等取消词，不干扰主对话链路。
/// - 并发安全：每次 `startListening()` 先等待旧会话彻底 `stopListening()` 释放底层识别任务后再启动，避免重叠冲突；
/// - 单一续听路径：命中关键词后仅设置冷却截止时间并 `stopListening()`，由音频喂入任务在冷却结束后统一重新 `startListening()`，避免并发重启与逐帧空转。
final class OnDeviceCountdownKeywordListener: CountdownKeywordListening, @unchecked Sendable {
    private struct State {
        var activeSessionID: UUID?
        var sessionTask: Task<Void, Never>?
        var continuation: AsyncStream<CountdownVoiceIntent>.Continuation?
    }

    private let clock: any MMCore.Clock
    private let audioIOProvider: @Sendable () async -> (any AudioIO)?
    private let onCloudVoiceSuspendedChanged: (@Sendable (Bool) async -> Void)?
    private let postMatchCooldown: Duration
    private let retryBackoff: Duration
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(
        clock: any MMCore.Clock = SystemClock(),
        postMatchCooldown: Duration = .milliseconds(350),
        retryBackoff: Duration = .milliseconds(500),
        onCloudVoiceSuspendedChanged: (@Sendable (Bool) async -> Void)? = nil,
        audioIOProvider: @escaping @Sendable () async -> (any AudioIO)?
    ) {
        self.clock = clock
        self.postMatchCooldown = postMatchCooldown
        self.retryBackoff = retryBackoff
        self.onCloudVoiceSuspendedChanged = onCloudVoiceSuspendedChanged
        self.audioIOProvider = audioIOProvider
    }

    func startListening() -> AsyncStream<CountdownVoiceIntent> {
        let sessionID = UUID()
        let (stream, continuation) = AsyncStream<CountdownVoiceIntent>.makeStream(bufferingPolicy: .bufferingNewest(8))

        let previous = state.withLock { s -> (Task<Void, Never>?, AsyncStream<CountdownVoiceIntent>.Continuation?) in
            let prevTask = s.sessionTask
            let prevCont = s.continuation
            s.activeSessionID = sessionID
            s.sessionTask = nil
            s.continuation = continuation
            return (prevTask, prevCont)
        }
        previous.0?.cancel()
        previous.1?.finish()

        continuation.onTermination = { [weak self] _ in
            self?.cancelSessionIfMatching(sessionID)
        }

        #if os(iOS)
        let clock = clock
        let audioIOProvider = audioIOProvider
        let onCloudVoiceSuspendedChanged = onCloudVoiceSuspendedChanged
        let cooldown = postMatchCooldown
        let retryBackoff = retryBackoff
        let previousTask = previous.0

        let task = Task {
            // 串行等待前一次识别会话彻底 stopListening() 与云端拾音恢复完成，避免重叠冲突。
            if let previousTask {
                await previousTask.value
            }
            guard !Task.isCancelled else {
                continuation.finish()
                return
            }

            // 先彻底暂挂主对话引擎的云端拾音与端侧识别窗口，再启动倒数专用识别器，避免双 SFSpeechRecognitionTask 冲突。
            await onCloudVoiceSuspendedChanged?(true)
            if !Task.isCancelled {
                await Self.runListeningSession(
                    clock: clock,
                    audioIOProvider: audioIOProvider,
                    cooldown: cooldown,
                    retryBackoff: retryBackoff,
                    continuation: continuation
                )
            }
            // 无论正常退出、取消还是端侧识别不可用，均自动恢复主对话引擎拾音。
            await onCloudVoiceSuspendedChanged?(false)
            continuation.finish()
        }

        let shouldCancelImmediately = state.withLock { s -> Bool in
            guard s.activeSessionID == sessionID else { return true }
            s.sessionTask = task
            return false
        }
        if shouldCancelImmediately {
            task.cancel()
        }
        #else
        continuation.finish()
        #endif

        return stream
    }

    #if os(iOS)
    private static func runListeningSession(
        clock: any MMCore.Clock,
        audioIOProvider: @Sendable () async -> (any AudioIO)?,
        cooldown: Duration,
        retryBackoff: Duration,
        continuation: AsyncStream<CountdownVoiceIntent>.Continuation
    ) async {
        guard !Task.isCancelled else { return }

        let recognizer = OnDeviceStopPhraseRecognizer(clock: clock)
        await recognizer.prepare()
        guard !Task.isCancelled else { return }

        switch await recognizer.status {
        case .permissionDenied, .unavailable:
            return
        default:
            break
        }

        let phrases = CountdownKeywordCatalog.allPhrases
        await recognizer.startListening(phrases: phrases, contextualStrings: phrases)
        guard !Task.isCancelled else {
            await recognizer.stopListening()
            return
        }

        guard let audioIO = await audioIOProvider(), !Task.isCancelled else {
            await recognizer.stopListening()
            return
        }

        let rearmAfter = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
        let tapStream = audioIO.makeInputTap()

        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for await chunk in tapStream {
                    guard !Task.isCancelled else { break }
                    let now = ContinuousClock.now
                    if let deadline = rearmAfter.withLock({ $0 }), now < deadline {
                        continue
                    }

                    switch await recognizer.status {
                    case .permissionDenied, .unavailable:
                        return
                    case .idle:
                        await recognizer.startListening(phrases: phrases, contextualStrings: phrases)
                        guard !Task.isCancelled else { return }
                        if await recognizer.status == .idle {
                            rearmAfter.withLock { $0 = ContinuousClock.now + retryBackoff }
                            continue
                        } else {
                            rearmAfter.withLock { if let d = $0, d <= now { $0 = nil } }
                        }
                    case .listening:
                        rearmAfter.withLock { if let d = $0, d <= now { $0 = nil } }
                    case .requestingPermission:
                        continue
                    }

                    await recognizer.append(chunk)
                }
            }
            group.addTask {
                for await match in recognizer.matches {
                    guard !Task.isCancelled else { break }
                    guard let intent = CountdownKeywordCatalog.intent(forMatchedPhrase: match.matchedPhrase) else {
                        continue
                    }
                    // 先设定冷却窗口再停听并上报意图，确保音频喂入任务不会在冷却期内抢先重启识别。
                    rearmAfter.withLock { $0 = ContinuousClock.now + cooldown }
                    await recognizer.stopListening()
                    continuation.yield(intent)
                }
            }
            _ = await group.next()
            group.cancelAll()
        }

        await recognizer.stopListening()
    }
    #endif

    func stopListening() {
        let toCancel = state.withLock { s -> (Task<Void, Never>?, AsyncStream<CountdownVoiceIntent>.Continuation?) in
            let task = s.sessionTask
            let cont = s.continuation
            // 保留 s.sessionTask 供下一次 startListening() 串行等待其清理与恢复完成，防止新旧会话竞态。
            s.activeSessionID = nil
            s.continuation = nil
            return (task, cont)
        }
        toCancel.0?.cancel()
        toCancel.1?.finish()
    }

    private func cancelSessionIfMatching(_ sessionID: UUID) {
        let taskToCancel = state.withLock { s -> Task<Void, Never>? in
            guard s.activeSessionID == sessionID else { return nil }
            let task = s.sessionTask
            s.activeSessionID = nil
            s.continuation = nil
            return task
        }
        taskToCancel?.cancel()
    }

    deinit {
        stopListening()
    }
}
