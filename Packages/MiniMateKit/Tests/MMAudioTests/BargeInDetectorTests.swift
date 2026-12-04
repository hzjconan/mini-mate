import AVFoundation
import Foundation
import Testing
@testable import MMAudio
import MMCore

private func bargeInAmplitudeForSineDBFS(_ dbfs: Double) -> Double {
    32768.0 * pow(10.0, dbfs / 20.0) * sqrt(2.0)
}

private func bargeInSineChunk(
    frequency: Double = 440,
    dbfs: Double,
    duration: TimeInterval = 0.02,
    sampleRate: Int = 16_000,
    hostTime: UInt64 = 0
) -> AudioChunk {
    let count = Int((Double(sampleRate) * duration).rounded())
    let amplitude = bargeInAmplitudeForSineDBFS(dbfs)
    let samples = (0..<count).map { index -> Int16 in
        let t = Double(index) / Double(sampleRate)
        let value = sin(2.0 * .pi * frequency * t) * amplitude
        return Int16(max(Double(Int16.min), min(Double(Int16.max), value.rounded())))
    }
    return AudioChunk(samples: samples, sampleRate: sampleRate, hostTime: hostTime)
}

private func bargeInSilenceChunk(
    duration: TimeInterval = 0.02,
    sampleRate: Int = 16_000,
    hostTime: UInt64 = 0
) -> AudioChunk {
    AudioChunk(
        samples: [Int16](repeating: 0, count: Int((Double(sampleRate) * duration).rounded())),
        sampleRate: sampleRate,
        hostTime: hostTime
    )
}

private func bargeInDCChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000) -> AudioChunk {
    AudioChunk(
        samples: [Int16](repeating: 20_000, count: Int((Double(sampleRate) * duration).rounded())),
        sampleRate: sampleRate
    )
}

private func bargeInAlternatingNoiseChunk(duration: TimeInterval = 0.02, sampleRate: Int = 16_000) -> AudioChunk {
    let count = Int((Double(sampleRate) * duration).rounded())
    let samples = (0..<count).map { Int16($0.isMultiple(of: 2) ? 20_000 : -20_000) }
    return AudioChunk(samples: samples, sampleRate: sampleRate)
}

private final class ManualAudioTestClock: MMCore.Clock, @unchecked Sendable {
    private var currentTime: TimeInterval

    init(startAt: TimeInterval = 1_000) {
        self.currentTime = startAt
    }

    var now: Date {
        Date(timeIntervalSince1970: currentTime)
    }

    func advance(by seconds: TimeInterval) {
        currentTime += seconds
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@Suite("BargeInDetector / GazeTracker / StopPhraseMatcher / PlaybackDuration 纯逻辑测试")
struct BargeInDetectorTests {

    @Test("B-1/B-2：非播放期不触发；播放期仅超过 playback 门槛且连续满 250 ms 才触发")
    func playbackThresholdAndConsecutiveSpeechDuration() {
        var detector = BargeInDetector()
        let params = VoiceGateParams() // playback 门槛 = -38 + 6 = -32 dBFS

        // B-1：isPlaying == false 时 500 ms 强人声永不触发
        for _ in 0..<25 {
            let decision = detector.process(
                bargeInSineChunk(dbfs: -20),
                isPlaying: false,
                voiceGateParams: params
            )
            #expect(decision == .none)
        }
        #expect(detector.accumulatedSpeechDuration == 0)
        #expect(detector.hasTriggeredForCurrentPlayback == false)

        // 播放期 -35 dBFS（低于 -32 dBFS playback 门槛）500 ms 仍不触发
        for _ in 0..<25 {
            let decision = detector.process(
                bargeInSineChunk(dbfs: -35),
                isPlaying: true,
                voiceGateParams: params
            )
            #expect(decision == .none)
        }
        #expect(detector.accumulatedSpeechDuration == 0)

        // 空 chunk 不推进累计时长
        let empty = AudioChunk(samples: [], sampleRate: 16_000)
        #expect(detector.process(empty, isPlaying: true, voiceGateParams: params) == .none)
        #expect(detector.accumulatedSpeechDuration == 0)

        // -28 dBFS 440 Hz 喂 240 ms (12 × 20 ms) 均返回 .none
        for _ in 0..<12 {
            let decision = detector.process(
                bargeInSineChunk(dbfs: -28),
                isPlaying: true,
                voiceGateParams: params
            )
            #expect(decision == .none)
        }
        #expect(abs(detector.accumulatedSpeechDuration - 0.24) < 1e-9)

        // 第 13 块（260 ms >= 250 ms）精确触发 .localVoice
        let trigger = detector.process(
            bargeInSineChunk(dbfs: -28),
            isPlaying: true,
            voiceGateParams: params
        )
        #expect(trigger == .triggered(source: .localVoice))
        #expect(detector.hasTriggeredForCurrentPlayback == true)
    }

    @Test("B-3：本地检测与服务端 speechStarted 先到者触发且同一播放期仅触发一次")
    func firstTriggerWinsAndLatchesUntilResetOrPlaybackEnds() {
        var detector = BargeInDetector()
        let params = VoiceGateParams()

        // 1) 非播放期服务端事件不触发
        #expect(detector.processServerSpeechStarted(isPlaying: false) == .none)

        // 2) 服务端先到触发，随后 300 ms 强人声不再重复触发
        #expect(detector.processServerSpeechStarted(isPlaying: true) == .triggered(source: .serverEvent))
        #expect(detector.hasTriggeredForCurrentPlayback == true)
        for _ in 0..<15 {
            #expect(
                detector.process(bargeInSineChunk(dbfs: -20), isPlaying: true, voiceGateParams: params)
                    == .none
            )
        }
        #expect(detector.processServerSpeechStarted(isPlaying: true) == .none)

        // 3) reset() 后本地先触发，再收服务端事件返回 .none
        detector.reset()
        #expect(detector.hasTriggeredForCurrentPlayback == false)
        for _ in 0..<12 {
            #expect(
                detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params)
                    == .none
            )
        }
        #expect(
            detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params)
                == .triggered(source: .localVoice)
        )
        #expect(detector.processServerSpeechStarted(isPlaying: true) == .none)

        // 4) isPlaying == false 清除锁存，下一轮播放可再次触发
        #expect(
            detector.process(bargeInSilenceChunk(), isPlaying: false, voiceGateParams: params)
                == .none
        )
        #expect(detector.hasTriggeredForCurrentPlayback == false)
        #expect(detector.processServerSpeechStarted(isPlaying: true) == .triggered(source: .serverEvent))
    }

    @Test("边界：中途静音、DC 偏移或高频交替噪声均打断连续累计")
    func nonVoiceChunksResetAccumulatedSpeechDuration() {
        var detector = BargeInDetector()
        let params = VoiceGateParams()

        // 累计 200 ms 后插入静音
        for _ in 0..<10 {
            #expect(detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params) == .none)
        }
        #expect(detector.process(bargeInSilenceChunk(), isPlaying: true, voiceGateParams: params) == .none)
        #expect(detector.accumulatedSpeechDuration == 0)

        // 累计 200 ms 后插入 DC 偏移
        for _ in 0..<10 {
            #expect(detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params) == .none)
        }
        #expect(detector.process(bargeInDCChunk(), isPlaying: true, voiceGateParams: params) == .none)
        #expect(detector.accumulatedSpeechDuration == 0)

        // 累计 200 ms 后插入高频交替噪声
        for _ in 0..<10 {
            #expect(detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params) == .none)
        }
        #expect(detector.process(bargeInAlternatingNoiseChunk(), isPlaying: true, voiceGateParams: params) == .none)
        #expect(detector.accumulatedSpeechDuration == 0)

        // 之后必须重新累计满 260 ms（240 ms 仍为 .none）
        for _ in 0..<12 {
            #expect(detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params) == .none)
        }
        #expect(
            detector.process(bargeInSineChunk(dbfs: -24), isPlaying: true, voiceGateParams: params)
                == .triggered(source: .localVoice)
        )
    }

    @Test("BargeInGazeTracker：1.0 s 宽限边界、恢复注视与 nil 回退语义")
    func gazeTrackerGracePeriodAndFallback() {
        var tracker = BargeInGazeTracker(fallbackWhenUnavailable: true)
        #expect(tracker.rawIsLooking == nil)
        #expect(tracker.isEffectivelyLooking(at: 0, graceDuration: 1.0) == true)

        let strictTracker = BargeInGazeTracker(fallbackWhenUnavailable: false)
        #expect(strictTracker.isEffectivelyLooking(at: 0, graceDuration: 1.0) == false)

        // 注视 -> 移开于 t = 10.0
        tracker.update(isLooking: true, at: 5.0)
        #expect(tracker.isEffectivelyLooking(at: 9.0, graceDuration: 1.0) == true)

        tracker.update(isLooking: false, at: 10.0)
        #expect(tracker.lastLookingAt == 10.0)
        #expect(tracker.isEffectivelyLooking(at: 10.99, graceDuration: 1.0) == true)
        #expect(tracker.isEffectivelyLooking(at: 11.00, graceDuration: 1.0) == true)
        #expect(tracker.isEffectivelyLooking(at: 11.01, graceDuration: 1.0) == false)

        // 再次注视立即恢复
        tracker.update(isLooking: true, at: 12.0)
        #expect(tracker.isEffectivelyLooking(at: 12.0, graceDuration: 1.0) == true)

        // 感知停止（nil）恢复回退语义
        tracker.update(isLooking: false, at: 13.0)
        #expect(tracker.isEffectivelyLooking(at: 15.0, graceDuration: 1.0) == false)
        tracker.update(isLooking: nil, at: 15.5)
        #expect(tracker.rawIsLooking == nil)
        #expect(tracker.lastLookingAt == nil)
        #expect(tracker.isEffectivelyLooking(at: 15.5, graceDuration: 1.0) == true)

        // 非有限时间与负宽限安全防御
        tracker.update(isLooking: false, at: .nan)
        #expect(tracker.isEffectivelyLooking(at: .infinity, graceDuration: -1.0) == false)
    }

    @Test("StopPhraseMatcher：14 条默认纯停播词全命中与标点空白规范化（4A 分流）")
    func stopPhraseMatcherDefaultsAndNormalization() {
        let matcher = StopPhraseMatcher()
        #expect(StopPhraseMatcher.defaultStopPhrases.count == 14)

        for phrase in StopPhraseMatcher.defaultStopPhrases {
            #expect(matcher.match(in: phrase) == phrase)
        }
        for added in ["别说", "不要说", "停一停", "停吧", "先停下"] {
            #expect(StopPhraseMatcher.defaultStopPhrases.contains(added))
            #expect(matcher.match(in: added) == added)
        }
        for movedToMute in ["安静", "安静点", "闭嘴", "住嘴"] {
            #expect(!StopPhraseMatcher.defaultStopPhrases.contains(movedToMute))
        }

        #expect(matcher.match(in: "好了，好了！") == "好了好了")
        #expect(matcher.match(in: "停 一下") == "停一下")
        #expect(matcher.match(in: "先别说啦") == "先别说")
        #expect(matcher.match(in: "哎呀，你别说了行不行") == "别说了")

        #expect(matcher.match(in: "") == nil)
        #expect(matcher.match(in: "  ，。！？\n ") == nil)
        #expect(matcher.match(in: "今天天气不错") == nil)
    }

    @Test("PlaybackLaneTracker 精确剩余时长与 FakeAudioIO 覆盖/计算")
    func playbackLaneTrackerAndFakeAudioIORemainingDuration() async throws {
        var tracker = PlaybackLaneTracker()
        let turnID = UUID()

        #expect(tracker.remainingInterruptibleDuration(at: 0) == 0)

        let gen0 = tracker.enqueue(turnID: turnID, lane: .interruptible, duration: 0.8, at: 0.0)
        let gen1 = tracker.enqueue(turnID: turnID, lane: .interruptible, duration: 1.2, at: 0.0)
        #expect(gen0 == gen1)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 0.0) - 2.0) < 1e-9)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 0.5) - 1.5) < 1e-9)

        #expect(tracker.completeBuffer(in: .interruptible, generation: gen0, at: 0.8) == true)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 0.8) - 1.2) < 1e-9)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 1.5) - 0.5) < 1e-9)

        tracker.flushInterruptible()
        #expect(tracker.remainingInterruptibleDuration(at: 1.5) == 0)

        // FakeAudioIO 剩余时长（含 override）
        let clock = ManualAudioTestClock(startAt: 100.0)
        let audioIO = FakeAudioIO(simulatedPlaybackDelay: .seconds(5), clock: clock)
        try await audioIO.start()
        let chunk = bargeInSilenceChunk(duration: 2.0, sampleRate: 24_000)
        await audioIO.enqueue(chunk, turnID: turnID, interruptible: true)

        #expect(abs(await audioIO.remainingInterruptiblePlaybackDuration - 2.0) < 1e-9)
        clock.advance(by: 0.5)
        #expect(abs(await audioIO.remainingInterruptiblePlaybackDuration - 1.5) < 1e-9)

        audioIO.setRemainingInterruptibleDurationOverride(1.99)
        #expect(abs(await audioIO.remainingInterruptiblePlaybackDuration - 1.99) < 1e-9)
        audioIO.setRemainingInterruptibleDurationOverride(nil)
        #expect(abs(await audioIO.remainingInterruptiblePlaybackDuration - 1.5) < 1e-9)

        await audioIO.flush()
        #expect(await audioIO.remainingInterruptiblePlaybackDuration == 0)
        await audioIO.stop()
    }

    @Test("VoiceGate.forceOpen()：EnergyVoiceGate 与 SpeechDetectorGate 强开后 780 ms 续传、800 ms 精确关闭")
    func voiceGateForceOpenTrailingSilenceBehavior() {
        var energyGate = EnergyVoiceGate()
        energyGate.forceOpen()
        for _ in 0..<39 {
            #expect(energyGate.process(bargeInSilenceChunk(), threshold: .normal) == .forward)
        }
        #expect(energyGate.process(bargeInSilenceChunk(), threshold: .normal) == .close)

        let speechGate = SpeechDetectorGate(enableSystemAnalyzer: false)
        speechGate.forceOpen()
        for _ in 0..<39 {
            #expect(speechGate.process(bargeInSilenceChunk(), threshold: .normal) == .forward)
        }
        #expect(speechGate.process(bargeInSilenceChunk(), threshold: .normal) == .close)
    }

    @Test("回归 #1：交错 Int16/Float32 格式经 resolveValidAudioFormat + makePCMBuffer 产出非空有效样本")
    func resolveValidAudioFormatAndMakePCMBufferHandlesInterleavedFormats() throws {
        let inputChunk = bargeInSineChunk(frequency: 440, dbfs: -18, duration: 0.02, sampleRate: 48_000)

        // 1) 模拟 SFSpeechAudioBufferRecognitionRequest.nativeAudioFormat（16 kHz 单声道 Int16 interleaved）
        let nativeInt16Interleaved = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        ))
        let resolvedInt16 = try #require(SpeechDetectorGate.resolveValidAudioFormat(nativeInt16Interleaved))
        #expect(resolvedInt16.isInterleaved == false)
        #expect(resolvedInt16.commonFormat == .pcmFormatInt16)
        #expect(resolvedInt16.sampleRate == 16_000)
        #expect(resolvedInt16.channelCount == 1)

        let int16Buffer = try #require(SpeechDetectorGate.makePCMBuffer(from: inputChunk, targetFormat: resolvedInt16))
        #expect(int16Buffer.frameLength == 320)
        let int16Data = try #require(int16Buffer.int16ChannelData?[0])
        let maxAbsInt16 = (0..<Int(int16Buffer.frameLength)).reduce(0) { max($0, abs(Int(int16Data[$1]))) }
        #expect(maxAbsInt16 > 500)

        // 2) 交错 Float32 双声道格式同样降为非交错并成功产出两声道有效样本
        let float32Interleaved = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 24_000,
            channels: 2,
            interleaved: true
        ))
        let resolvedFloat32 = try #require(SpeechDetectorGate.resolveValidAudioFormat(float32Interleaved))
        #expect(resolvedFloat32.isInterleaved == false)
        #expect(resolvedFloat32.commonFormat == .pcmFormatFloat32)
        #expect(resolvedFloat32.sampleRate == 24_000)
        #expect(resolvedFloat32.channelCount == 2)

        let float32Buffer = try #require(SpeechDetectorGate.makePCMBuffer(from: inputChunk, targetFormat: resolvedFloat32))
        #expect(float32Buffer.frameLength == 480)
        let ch0 = try #require(float32Buffer.floatChannelData?[0])
        let ch1 = try #require(float32Buffer.floatChannelData?[1])
        let maxAbsCh0 = (0..<Int(float32Buffer.frameLength)).reduce(Float(0)) { max($0, abs(ch0[$1])) }
        let maxAbsCh1 = (0..<Int(float32Buffer.frameLength)).reduce(Float(0)) { max($0, abs(ch1[$1])) }
        #expect(maxAbsCh0 > 0.05)
        #expect(abs(maxAbsCh0 - maxAbsCh1) < 1e-5)
    }

    @Test("StopPhraseMatcher.isStopPhraseOnly：纯停播词/重复/语气词判定为 true，静音词/混合新话题/空串/普通句判定为 false")
    func stopPhraseOnlyClassification() {
        // 纯停播词、重复停播词、带标点与语气助词
        #expect(StopPhraseMatcher.isStopPhraseOnly("停下停下") == true)
        #expect(StopPhraseMatcher.isStopPhraseOnly("好了好了别说了") == true)
        #expect(StopPhraseMatcher.isStopPhraseOnly("嗯，先停下吧") == true)
        #expect(StopPhraseMatcher.isStopPhraseOnly("停一停") == true)
        #expect(StopPhraseMatcher.isStopPhraseOnly("停一下，别说了。") == true)

        // 归入 4A 静音词表的词条不再作为纯停播词
        #expect(StopPhraseMatcher.isStopPhraseOnly("安静，安静") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("安静，安静。") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("安静点啦") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("安静吧，别说了呀！") == false)

        // 停口令 + 新话题混合
        #expect(StopPhraseMatcher.isStopPhraseOnly("安静一下，我问你个事") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("停下，换个笑话") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("别说了，你听我讲") == false)

        // 空串、纯标点、纯语气词、普通句子
        #expect(StopPhraseMatcher.isStopPhraseOnly("") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("  ，。！？\n ") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("嗯嗯啊啊") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("换个笑话吧") == false)
        #expect(StopPhraseMatcher.isStopPhraseOnly("今天天气真不错") == false)
    }

    @Test("StopPhraseAudioGain：弱远场人声动态放大且不削波，纯静音与超低底噪不放大")
    func stopPhraseAudioGainAmplifiesWeakSpeechWithoutClippingAndPreservesSilence() {
        // 1) 纯静音保持原样
        let silence = bargeInSilenceChunk()
        let silenceOut = StopPhraseAudioGain.apply(to: silence)
        #expect(silenceOut.samples == silence.samples)

        // 2) 超低底噪（-65 dBFS < -58 dBFS）不放大
        let lowNoise = bargeInSineChunk(dbfs: -65)
        let lowNoiseOut = StopPhraseAudioGain.apply(to: lowNoise)
        #expect(lowNoiseOut.samples == lowNoise.samples)

        // 3) 弱人声（-40 dBFS）放大约 +18 dB（受 maxGainDB 限制），无削波
        let weakSpeech = bargeInSineChunk(dbfs: -40)
        let weakOut = StopPhraseAudioGain.apply(to: weakSpeech)
        let inLevel = EnergyVoiceGate.measureSignal(weakSpeech).dbfs
        let outLevel = EnergyVoiceGate.measureSignal(weakOut).dbfs
        #expect(outLevel - inLevel > 15.0)
        #expect(outLevel - inLevel <= 18.5)
        let weakPeak = weakOut.samples.reduce(0) { max($0, abs(Int($1))) }
        #expect(weakPeak < Int(Int16.max))

        // 4) 中弱人声（-30 dBFS）放大至接近 -18 dBFS
        let medSpeech = bargeInSineChunk(dbfs: -30)
        let medOut = StopPhraseAudioGain.apply(to: medSpeech)
        let medOutDB = EnergyVoiceGate.measureSignal(medOut).dbfs
        #expect(abs(medOutDB - (-18.0)) < 1.5)

        // 5) 已足够响亮（-10 dBFS > -18 dBFS）不改动
        let loudSpeech = bargeInSineChunk(dbfs: -10)
        let loudOut = StopPhraseAudioGain.apply(to: loudSpeech)
        #expect(loudOut.samples == loudSpeech.samples)

        // 6) 低 RMS 帧含偶发尖峰经 tanh 软限幅不回绕削波
        var spikeSamples = bargeInSineChunk(dbfs: -34).samples
        spikeSamples[0] = 30_000
        spikeSamples[1] = -30_000
        let spikeChunk = AudioChunk(samples: spikeSamples, sampleRate: 16_000)
        let spikeOut = StopPhraseAudioGain.apply(to: spikeChunk)
        #expect(spikeOut.samples[0] > 28_000)
        #expect(spikeOut.samples[0] <= Int16.max)
        #expect(spikeOut.samples[1] < -28_000)
        #expect(spikeOut.samples[1] >= Int16.min)
    }

    @Test("PreRollBuffer.snapshot()：只读快照保持 FIFO 顺序且不清空原缓冲")
    func preRollSnapshotIsReadOnly() {
        var preRoll = PreRollBuffer(maxDuration: 0.1)
        let c1 = bargeInSineChunk(dbfs: -20, duration: 0.02, hostTime: 1)
        let c2 = bargeInSineChunk(dbfs: -20, duration: 0.02, hostTime: 2)
        preRoll.append(c1)
        preRoll.append(c2)

        let snap = preRoll.snapshot()
        #expect(snap.map(\.hostTime) == [1, 2])
        #expect(preRoll.chunkCount == 2)
        let drained = preRoll.drain()
        #expect(drained.map(\.hostTime) == [1, 2])
        #expect(preRoll.isEmpty)
    }
}
