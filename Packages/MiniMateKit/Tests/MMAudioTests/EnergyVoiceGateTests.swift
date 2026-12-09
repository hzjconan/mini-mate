import AVFoundation
import Foundation
import Testing
@testable import MMAudio
import MMCore

private func amplitudeForSineDBFS(_ dbfs: Double) -> Double {
    32768.0 * pow(10.0, dbfs / 20.0) * sqrt(2.0)
}

private func sineChunk(
    frequency: Double = 440,
    dbfs: Double,
    duration: TimeInterval = 0.02,
    sampleRate: Int = 16_000,
    hostTime: UInt64 = 0
) -> AudioChunk {
    let count = Int((Double(sampleRate) * duration).rounded())
    let amplitude = amplitudeForSineDBFS(dbfs)
    let samples = (0..<count).map { index -> Int16 in
        let t = Double(index) / Double(sampleRate)
        let value = sin(2.0 * .pi * frequency * t) * amplitude
        return Int16(max(Double(Int16.min), min(Double(Int16.max), value.rounded())))
    }
    return AudioChunk(samples: samples, sampleRate: sampleRate, hostTime: hostTime)
}

private func silenceChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000, hostTime: UInt64 = 0) -> AudioChunk {
    AudioChunk(
        samples: [Int16](repeating: 0, count: Int((Double(sampleRate) * duration).rounded())),
        sampleRate: sampleRate,
        hostTime: hostTime
    )
}

private func dcChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000) -> AudioChunk {
    AudioChunk(
        samples: [Int16](repeating: 20_000, count: Int((Double(sampleRate) * duration).rounded())),
        sampleRate: sampleRate
    )
}

private func alternatingNoiseChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000) -> AudioChunk {
    let count = Int((Double(sampleRate) * duration).rounded())
    let samples = (0..<count).map { Int16($0.isMultiple(of: 2) ? 20_000 : -20_000) }
    return AudioChunk(samples: samples, sampleRate: sampleRate)
}

@Suite("EnergyVoiceGate 与 SpeechDetectorGate 策略确定性测试")
struct EnergyVoiceGateTests {

    @Test("G-1：连续 120 ms 人声打开并携带最近 400 ms 预缓冲，末块为触发块")
    func opensAfter120MillisecondsSpeechWithPreRoll() {
        var gate = EnergyVoiceGate()

        // 先送入 400 ms 静音
        for index in 0..<20 {
            let decision = gate.process(silenceChunk(hostTime: UInt64(index)), threshold: .normal)
            #expect(decision == .stayClosed)
        }

        // 前 100 ms 人声仍闭合；满 120 ms 恰好打开
        var openedPreRoll: [AudioChunk]?
        for speechIndex in 0..<6 {
            let decision = gate.process(
                sineChunk(dbfs: -20, hostTime: UInt64(100 + speechIndex)),
                threshold: .normal
            )
            if speechIndex < 5 {
                #expect(decision == .stayClosed)
            } else if case .open(let preRoll) = decision {
                openedPreRoll = preRoll
            } else {
                Issue.record("第 120 ms 人声块必须返回 .open，实际为 \(decision)")
            }
        }

        guard let preRoll = openedPreRoll else {
            Issue.record("未捕获预缓冲")
            return
        }
        #expect(abs(preRoll.reduce(0.0) { $0 + $1.duration } - 0.4) < 1e-9)
        #expect(preRoll.last?.hostTime == 105)
        #expect(preRoll.count == 20)

        #expect(gate.process(sineChunk(dbfs: -20, hostTime: 106), threshold: .normal) == .forward)
    }

    @Test("G-2：打开后连续 800 ms 静音拖尾精确关闭，中途人声重置计时")
    func closesAfter800MillisecondsTrailingSilence() {
        var gate = EnergyVoiceGate()
        for _ in 0..<6 {
            _ = gate.process(sineChunk(dbfs: -20), threshold: .normal)
        }

        // 400 ms 静音后插入 40 ms 人声，静音计时归零不关闭
        for _ in 0..<20 {
            #expect(gate.process(silenceChunk(), threshold: .normal) == .forward)
        }
        #expect(gate.process(sineChunk(dbfs: -20), threshold: .normal) == .forward)
        #expect(gate.process(sineChunk(dbfs: -20), threshold: .normal) == .forward)
        for _ in 0..<39 {
            #expect(gate.process(silenceChunk(), threshold: .normal) == .forward)
        }
        #expect(gate.process(silenceChunk(), threshold: .normal) == .close)

        // 重新打开后不再插入人声，精确在第 40 个 20ms 静音块关闭
        for _ in 0..<6 {
            _ = gate.process(sineChunk(dbfs: -20), threshold: .normal)
        }
        for index in 0..<40 {
            let decision = gate.process(silenceChunk(), threshold: .normal)
            if index < 39 {
                #expect(decision == .forward)
            } else {
                #expect(decision == .close)
            }
        }
    }

    @Test("G-3：raised 与 playback 档位阈值提高 6 dB")
    func raisedAndPlaybackBoostThreshold() {
        var normalGate = EnergyVoiceGate()
        var normalOpened = false
        for _ in 0..<6 {
            if case .open = normalGate.process(sineChunk(dbfs: -35), threshold: .normal) {
                normalOpened = true
            }
        }
        #expect(normalOpened)

        for threshold in [GateThreshold.raised, .playback] {
            var gate = EnergyVoiceGate()
            for _ in 0..<15 {
                #expect(gate.process(sineChunk(dbfs: -35), threshold: threshold) == .stayClosed)
            }
        }

        var playbackGate = EnergyVoiceGate()
        var playbackOpened = false
        for _ in 0..<6 {
            if case .open = playbackGate.process(sineChunk(dbfs: -29), threshold: .playback) {
                playbackOpened = true
            }
        }
        #expect(playbackOpened)
    }

    @Test("静音、DC 与高频交替噪声不触发；440 Hz 在 16/48 kHz 测得一致等效过零频率")
    func rejectsSilenceDCAndHighFrequencyNoiseAcrossSampleRates() {
        var silenceGate = EnergyVoiceGate()
        for _ in 0..<30 {
            #expect(silenceGate.process(silenceChunk(), threshold: .normal) == .stayClosed)
        }

        var dcGate = EnergyVoiceGate()
        for _ in 0..<30 {
            #expect(dcGate.process(dcChunk(), threshold: .normal) == .stayClosed)
        }

        var highFrequencyGate = EnergyVoiceGate()
        for _ in 0..<30 {
            #expect(highFrequencyGate.process(alternatingNoiseChunk(), threshold: .normal) == .stayClosed)
        }

        for sampleRate in [16_000, 48_000] {
            let chunk = sineChunk(dbfs: -20, sampleRate: sampleRate)
            let measurement = EnergyVoiceGate.measureSignal(chunk)
            #expect(abs(measurement.zcrFrequencyHz - 440.0) <= 25.0)

            var gate = EnergyVoiceGate()
            var opened = false
            for _ in 0..<6 {
                if case .open = gate.process(sineChunk(dbfs: -20, sampleRate: sampleRate), threshold: .normal) {
                    opened = true
                }
            }
            #expect(opened)
        }
    }

    @Test("SpeechDetectorGate 组合门槛：normal 放行、playback 叠加 +6 dB，异常降级能量+ZCR")
    func speechDetectorCompositionAndFallback() {
        let normalGate = SpeechDetectorGate(enableSystemAnalyzer: false)
        normalGate.injectDetectionResult(true, isHealthy: true)
        var opened = false
        for _ in 0..<6 {
            if case .open = normalGate.process(sineChunk(dbfs: -60), threshold: .normal) {
                opened = true
            }
        }
        #expect(opened)

        let playbackGate = SpeechDetectorGate(enableSystemAnalyzer: false)
        playbackGate.injectDetectionResult(true, isHealthy: true)
        for _ in 0..<15 {
            #expect(playbackGate.process(sineChunk(dbfs: -35), threshold: .playback) == .stayClosed)
        }

        // 检测器异常后回退到能量+ZCR：440 Hz、-35 dBFS 在 normal 下仍可打开
        let fallbackGate = SpeechDetectorGate(enableSystemAnalyzer: false)
        fallbackGate.injectDetectionResult(false, isHealthy: false)
        var fallbackOpened = false
        for _ in 0..<6 {
            if case .open = fallbackGate.process(sineChunk(dbfs: -35), threshold: .normal) {
                fallbackOpened = true
            }
        }
        #expect(fallbackOpened)
    }

    @Test("B-1：SpeechDetectorGate 默认启动不崩溃，安全保持 Energy 回退并校验无效音频格式")
    func speechDetectorStartSafelyFallsBackWithoutCrashAndValidatesFormat() async {
        let gate = SpeechDetectorGate(enableSystemAnalyzer: true)
        await gate.start()
        #expect(!gate.isAnalyzerActive)
        #expect(gate.unavailableReason == SpeechDetectorGate.standaloneUnavailableReason)

        // 降级后仍能通过 Energy+ZCR 正常打开
        var opened = false
        for _ in 0..<6 {
            if case .open = gate.process(sineChunk(dbfs: -25), threshold: .normal) {
                opened = true
            }
        }
        #expect(opened)
        await gate.stop()

        // 无效 0 ch / 0 Hz 格式回退到 16 kHz / 1 ch / Float32
        var invalidStreamDesc = AudioStreamBasicDescription()
        let invalidFormat = AVAudioFormat(streamDescription: &invalidStreamDesc)
        let resolved = SpeechDetectorGate.resolveValidAudioFormat(invalidFormat)
        #expect(resolved != nil)
        #expect(resolved?.sampleRate == 16_000)
        #expect(resolved?.channelCount == 1)
        #expect(resolved?.commonFormat == .pcmFormatFloat32)

        // makePCMBuffer 对非法格式返回 nil，对 Int16/Float32 合法格式正确生成
        let chunk = sineChunk(dbfs: -20, sampleRate: 16_000)
        if let invalidFormat {
            #expect(SpeechDetectorGate.makePCMBuffer(from: chunk, targetFormat: invalidFormat) == nil)
        }
        if let floatFormat = resolved {
            let buffer = SpeechDetectorGate.makePCMBuffer(from: chunk, targetFormat: floatFormat)
            #expect(buffer != nil)
            #expect(buffer?.frameLength == AVAudioFrameCount(chunk.samples.count))
        }
        if let int16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 8_000, channels: 1, interleaved: false) {
            let buffer = SpeechDetectorGate.makePCMBuffer(from: chunk, targetFormat: int16Format)
            #expect(buffer != nil)
            #expect(buffer?.frameLength == AVAudioFrameCount(chunk.samples.count / 2))
        }
    }

    @Test("热调参仅在 preRollDuration 改变时才重置 PreRollBuffer")
    func hotTuningPreservesPreRollWhenDurationUnchanged() {
        var gate = EnergyVoiceGate()
        for index in 0..<10 {
            _ = gate.process(silenceChunk(hostTime: UInt64(index)), threshold: .normal)
        }

        // 修改阈值（不改 preRollDuration）不应清空已累积的 200 ms 预缓冲
        var tuned = gate.params
        tuned.baseThresholdDB = -40.0
        gate.params = tuned

        var openedPreRoll: [AudioChunk]?
        for speechIndex in 0..<6 {
            if case .open(let preRoll) = gate.process(sineChunk(dbfs: -20, hostTime: UInt64(100 + speechIndex)), threshold: .normal) {
                openedPreRoll = preRoll
            }
        }
        #expect(openedPreRoll?.count == 16)
        #expect(openedPreRoll?.first?.hostTime == 0)

        // 修改 preRollDuration 才会重建 PreRollBuffer
        gate.reset()
        for index in 0..<10 {
            _ = gate.process(silenceChunk(hostTime: UInt64(index)), threshold: .normal)
        }
        var changedDuration = gate.params
        changedDuration.preRollDuration = 0.20
        gate.params = changedDuration

        var reopenedPreRoll: [AudioChunk]?
        for speechIndex in 0..<6 {
            if case .open(let preRoll) = gate.process(sineChunk(dbfs: -20, hostTime: UInt64(200 + speechIndex)), threshold: .normal) {
                reopenedPreRoll = preRoll
            }
        }
        #expect(reopenedPreRoll?.count == 6)
        #expect(reopenedPreRoll?.first?.hostTime == 200)
    }

    @Test("IO outputLevel 25 ms 节流：Apple Silicon timebase 下 21 ms 抑制、25 ms 放行")
    func outputLevelThrottleUsesMachTimebaseCorrectly() {
        // Apple Silicon 实测 timebase：1 tick = 125/3 ns，因此 25 ms 正好是 600_000 ticks。
        #expect(MachHostTimeMath.hostTicks(forNanoseconds: 25_000_000, numer: 125, denominator: 3) == 600_000)
        #expect(MachHostTimeMath.hostTicks(forNanoseconds: 21_000_000, numer: 125, denominator: 3) == 504_000)

        var throttle = MachHostTimeThrottle(
            minimumIntervalNanoseconds: 25_000_000,
            numer: 125,
            denominator: 3
        )
        #expect(throttle.minimumIntervalHostTicks == 600_000)

        let start: UInt64 = 10_000_000
        let firstEmission = throttle.shouldEmit(atHostTime: start)
        #expect(firstEmission)

        let twentyOneMillisecondsLater = start + MachHostTimeMath.hostTicks(
            forNanoseconds: 21_000_000,
            numer: 125,
            denominator: 3
        )
        let twentyOneMillisecondEmission = throttle.shouldEmit(atHostTime: twentyOneMillisecondsLater)
        #expect(!twentyOneMillisecondEmission)

        let twentyFiveMillisecondsLater = start + 600_000
        let twentyFiveMillisecondEmission = throttle.shouldEmit(atHostTime: twentyFiveMillisecondsLater)
        #expect(twentyFiveMillisecondEmission)

        // 时基倒退（例如异常回调时间戳）视为新窗口，避免永久卡住 outputLevel。
        let backwardsTimeEmission = throttle.shouldEmit(atHostTime: start - 1)
        #expect(backwardsTimeEmission)
    }

    @Test("B-2：PlaybackLaneTracker 代际校验丢弃 flush/cancel/stop 后的过期回调，不误扣新 turn")
    func playbackLaneTrackerDropsStaleGenerationCallbacks() {
        var tracker = PlaybackLaneTracker()
        let turnA = UUID()
        let turnB = UUID()
        let nonInterruptibleTurn = UUID()

        let genA = tracker.enqueue(turnID: turnA, lane: .interruptible)
        let genNonInt = tracker.enqueue(turnID: nonInterruptibleTurn, lane: .nonInterruptible)
        #expect(tracker.inFlightCount(for: turnA) == 1)
        #expect(tracker.inFlightCount(for: nonInterruptibleTurn) == 1)
        #expect(tracker.isPlaying)

        // flush 仅清理 interruptible lane 并递增其代际，不干扰 nonInterruptible
        tracker.flushInterruptible()
        #expect(tracker.inFlightCount(for: turnA) == 0)
        #expect(tracker.inFlightCount(for: nonInterruptibleTurn) == 1)
        #expect(tracker.interruptibleGeneration == genA + 1)
        #expect(tracker.nonInterruptibleGeneration == genNonInt)

        // 新 turnB 入队后，旧 turnA 的延迟回调落地必须被丢弃，不得误扣 turnB
        let genB = tracker.enqueue(turnID: turnB, lane: .interruptible)
        #expect(genB == genA + 1)
        let staleApplied = tracker.completeBuffer(in: .interruptible, generation: genA)
        #expect(!staleApplied)
        #expect(tracker.inFlightCount(for: turnB) == 1)
        #expect(tracker.isPlaying)

        // nonInterruptible 正常完成
        let nonIntApplied = tracker.completeBuffer(in: .nonInterruptible, generation: genNonInt)
        #expect(nonIntApplied)
        #expect(tracker.inFlightCount(for: nonInterruptibleTurn) == 0)

        // cancel(turnB) 路径递增代际并清队列，旧 genB 回调到达时同样被忽略
        let turnC = UUID()
        let lanes = tracker.lanesContaining(turnID: turnB)
        #expect(lanes.interruptible && !lanes.nonInterruptible)
        tracker.clearLanes(interruptible: lanes.interruptible, nonInterruptible: lanes.nonInterruptible)
        let genC = tracker.enqueue(turnID: turnC, lane: .interruptible)
        let staleBApplied = tracker.completeBuffer(in: .interruptible, generation: genB)
        #expect(!staleBApplied)
        #expect(tracker.inFlightCount(for: turnC) == 1)

        // stop() 路径 resetAll 后旧 genC 回调也被忽略
        tracker.resetAll()
        #expect(!tracker.isPlaying)
        let staleCApplied = tracker.completeBuffer(in: .interruptible, generation: genC)
        #expect(!staleCApplied)
    }

    // MARK: - 005 AF-1 / AF-2 / AF-3：FakeAudioIO 双轨道语义

    @Test("AF-1: enqueue 默认写入 interruptible 轨道且显式可切到 nonInterruptible")
    func fakeAudioIOEnqueueDefaultsToInterruptible() async {
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(40))
        let turnA = UUID()
        let turnB = UUID()
        let pcm = sineChunk(dbfs: -20)

        await audioIO.enqueue(pcm, turnID: turnA)
        await audioIO.enqueue(pcm, turnID: turnB, interruptible: false)

        let items = audioIO.enqueuedItems
        #expect(items.count == 2)
        #expect(items[0].turnID == turnA && items[0].interruptible == true)
        #expect(items[1].turnID == turnB && items[1].interruptible == false)
    }

    @Test("AF-2: flush 仅清空 interruptible 轨道，不中断 nonInterruptible 轨道")
    func fakeAudioIOFlushPreservesNonInterruptible() async throws {
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(120))
        try await audioIO.start()
        let interruptibleTurn = UUID()
        let nonInterruptibleTurn = UUID()
        let pcm = sineChunk(dbfs: -20)

        await audioIO.enqueue(pcm, turnID: interruptibleTurn, interruptible: true)
        await audioIO.enqueue(pcm, turnID: nonInterruptibleTurn, interruptible: false)

        let waitInt = Task { await audioIO.waitForTurnPlaybackResult(interruptibleTurn) }
        let waitNonInt = Task { await audioIO.waitForTurnPlaybackResult(nonInterruptibleTurn) }
        await Task.yield()

        await audioIO.flush()

        #expect(await waitInt.value == PlaybackResult.stopped)
        let stillPlaying = await audioIO.isPlaying
        #expect(stillPlaying)
        #expect(await waitNonInt.value == PlaybackResult.completed)
        await audioIO.stop()
    }

    @Test("AF-3: cancel(turnID:) 按 turnID 精确取消任意轨道且不影响其他 turn")
    func fakeAudioIOCancelByTurnIDIsSelective() async throws {
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .milliseconds(120))
        try await audioIO.start()
        let turnNonIntA = UUID()
        let turnNonIntB = UUID()
        let pcm = sineChunk(dbfs: -20)

        await audioIO.enqueue(pcm, turnID: turnNonIntA, interruptible: false)
        await audioIO.enqueue(pcm, turnID: turnNonIntB, interruptible: false)

        let waitA = Task { await audioIO.waitForTurnPlaybackResult(turnNonIntA) }
        let waitB = Task { await audioIO.waitForTurnPlaybackResult(turnNonIntB) }
        await Task.yield()

        await audioIO.cancel(turnID: turnNonIntA)

        #expect(await waitA.value == PlaybackResult.stopped)
        #expect(audioIO.cancelledTurnIDs == [turnNonIntA])
        #expect(await waitB.value == PlaybackResult.completed)
        await audioIO.stop()
    }
}
