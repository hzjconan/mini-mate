import Foundation
import Testing
@testable import MMAudio

private func synthSineSamples(
    dbfs: Double,
    duration: TimeInterval,
    sampleRate: Int = 24_000,
    frequency: Double = 400
) -> [Int16] {
    let count = Int((Double(sampleRate) * duration).rounded())
    let amplitude = ceil(32768.0 * pow(10.0, dbfs / 20.0) * sqrt(2.0))
    return (0..<count).map { index in
        let t = Double(index) / Double(sampleRate)
        let value = sin(2.0 * .pi * frequency * t) * amplitude
        return Int16(max(Double(Int16.min), min(Double(Int16.max), value.rounded())))
    }
}

private func synthSilenceSamples(duration: TimeInterval, sampleRate: Int = 24_000) -> [Int16] {
    [Int16](repeating: 0, count: Int((Double(sampleRate) * duration).rounded()))
}

@Suite("OutputLevelMeterTests")
struct OutputLevelMeterTests {

    @Test("24 kHz 合成 PCM 包络：静音、-30 dBFS 轻声、-20 dBFS 正常语音、-10 dBFS 强音")
    func envelopeLevelsAcrossDBFSRanges() {
        let silenceEnv = OutputLevelEnvelope.build(
            samples: synthSilenceSamples(duration: 0.06),
            sampleRate: 24_000
        )
        #expect(!silenceEnv.isEmpty)
        #expect(silenceEnv.levels.count == 3)
        for level in silenceEnv.levels {
            #expect(level == 0.0)
        }

        let gentleEnv = OutputLevelEnvelope.build(
            samples: synthSineSamples(dbfs: -30.0, duration: 0.06),
            sampleRate: 24_000
        )
        #expect(gentleEnv.levels.count == 3)
        for level in gentleEnv.levels {
            #expect(level >= 0.35 && level <= 0.40)
            let jawOpen = level * 0.80
            #expect(jawOpen >= 0.28)
            #expect(jawOpen > 0.14)
        }

        let normalEnv = OutputLevelEnvelope.build(
            samples: synthSineSamples(dbfs: -20.0, duration: 0.06),
            sampleRate: 24_000
        )
        #expect(normalEnv.levels.count == 3)
        for level in normalEnv.levels {
            #expect(level >= 0.66 && level <= 0.72)
        }

        let loudEnv = OutputLevelEnvelope.build(
            samples: synthSineSamples(dbfs: -10.0, duration: 0.06),
            sampleRate: 24_000
        )
        #expect(loudEnv.levels.count == 3)
        for level in loudEnv.levels {
            #expect(level == 1.0)
        }
    }

    @Test("前后半段语音 + 静音拼接包络与 AudioChunk 构造")
    func envelopeSplicedSpeechAndSilence() {
        let speech = synthSineSamples(dbfs: -20.0, duration: 0.06)
        let silence = synthSilenceSamples(duration: 0.06)
        let chunk = AudioChunk(samples: speech + silence, sampleRate: 24_000)

        let env = OutputLevelEnvelope.build(from: chunk)
        #expect(env.levels.count == 6)
        #expect(env.level(atOffset: 0.00) > 0.5)
        #expect(env.level(atOffset: 0.03) > 0.5)
        #expect(env.level(atOffset: 0.05) > 0.5)
        #expect(env.level(atOffset: 0.065) == 0.0)
        #expect(env.level(atOffset: 0.09) == 0.0)
        #expect(env.level(atOffset: 0.115) == 0.0)
        #expect(env.trailingLevel == 0.0)

        // 越界夹紧至首/尾窗
        #expect(env.level(atOffset: -1.0) == env.levels.first)
        #expect(env.level(atOffset: 10.0) == env.levels.last)
    }

    @Test("OutputLevelEnvelope 边界与非法输入防护")
    func envelopeBoundaryAndInvalidInputs() {
        #expect(OutputLevelEnvelope.build(samples: [], sampleRate: 24_000) == .empty)
        #expect(OutputLevelEnvelope.build(samples: [1000], sampleRate: 0) == .empty)
        #expect(OutputLevelEnvelope.build(samples: [1000], sampleRate: -16_000) == .empty)
        #expect(OutputLevelEnvelope.build(samples: [1000], sampleRate: 24_000, hopDuration: 0) == .empty)
        #expect(OutputLevelEnvelope.build(samples: [1000], sampleRate: 24_000, hopDuration: .nan) == .empty)
        #expect(OutputLevelEnvelope.build(samples: [1000], sampleRate: 24_000, hopDuration: .infinity) == .empty)

        #expect(OutputLevelEnvelope.empty.level(atOffset: 0.0) == 0.0)
        #expect(OutputLevelEnvelope.empty.trailingLevel == 0.0)

        let validEnv = OutputLevelEnvelope.build(
            samples: synthSineSamples(dbfs: -20.0, duration: 0.04),
            sampleRate: 24_000,
            noiseFloorDB: .nan,
            ceilingDB: .infinity
        )
        #expect(!validEnv.isEmpty)
        for level in validEnv.levels {
            #expect(level.isFinite && level >= 0 && level <= 1)
        }
        #expect(validEnv.level(atOffset: .nan) == 0.0)
        #expect(validEnv.level(atOffset: .infinity) == 0.0)
        #expect(validEnv.level(atOffset: -.infinity) == 0.0)

        // 底噪以下信号（-50 dBFS < -42 dBFS）映射为 0.0
        let belowNoiseFloor = OutputLevelEnvelope.build(
            samples: synthSineSamples(dbfs: -50.0, duration: 0.04),
            sampleRate: 24_000
        )
        for level in belowNoiseFloor.levels {
            #expect(level == 0.0)
        }
    }

    @Test("OutputLevelSmoother 默认短停顿小口托底与长停顿柔落归零")
    func smootherShortPauseHoldAndLongPauseRelease() {
        var smoother = OutputLevelSmoother()
        #expect(smoother.current == 0.0)
        #expect(smoother.attackAlpha == 0.65)
        #expect(smoother.releaseAlpha == 0.30)
        #expect(smoother.zeroSnapThreshold == 0.02)
        #expect(smoother.holdFloor == 0.16)
        #expect(smoother.holdFrames == 14)

        // 0 -> 1 首帧精确 == 0.65
        let first = smoother.process(1.0)
        #expect(first == 0.65)
        #expect(smoother.current == 0.65)

        // 随后连续 14 帧（350 ms @ 40 Hz）0.0：全程 >= 0.16，且第 4–14 帧精确 == 0.16
        for frame in 1...14 {
            let next = smoother.process(0.0)
            #expect(next >= 0.16)
            if frame >= 4 {
                #expect(next == 0.16)
            }
        }

        // 第 15 帧解除托底按 0.70 柔落
        let frame15 = smoother.process(0.0)
        #expect(abs(frame15 - 0.16 * 0.70) < 1e-6)

        // 第 16–19 帧持续衰减，第 20 帧精确吸附 == 0.0
        for _ in 16...19 {
            let next = smoother.process(0.0)
            #expect(next > 0.0 && next < 0.16)
        }
        let frame20 = smoother.process(0.0)
        #expect(frame20 == 0.0)

        // 短停顿第 13 帧接下一字 0.70 首帧立即快起
        var resumeSmoother = OutputLevelSmoother()
        _ = resumeSmoother.process(1.0)
        for _ in 1...13 {
            _ = resumeSmoother.process(0.0)
        }
        #expect(resumeSmoother.current == 0.16)
        let resumed = resumeSmoother.process(0.70)
        #expect(abs(resumed - (0.16 + 0.54 * 0.65)) < 1e-6)
    }

    @Test("OutputLevelSmoother holdFrames(forDurationSeconds:) 换算与边界防御")
    func smootherHoldFramesDurationConversion() {
        #expect(OutputLevelSmoother.defaultSampleInterval == 0.025)
        #expect(OutputLevelSmoother.defaultHoldDuration == 0.350)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: OutputLevelSmoother.defaultHoldDuration) == 14)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.275) == 11)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.800) == 32)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.013) == 1)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.0) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: -0.25) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: .nan) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: .infinity) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: -.infinity) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.350, sampleInterval: 0.0) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.350, sampleInterval: -0.025) == 0)
        #expect(OutputLevelSmoother.holdFrames(forDurationSeconds: 0.350, sampleInterval: .nan) == 0)
    }

    @Test("OutputLevelSmoother setHoldFrames(_:) 运行时无闪烁热更新")
    func smootherSetHoldFramesHotUpdate() {
        var smoother = OutputLevelSmoother()
        _ = smoother.process(1.0)
        for _ in 1...4 {
            _ = smoother.process(0.0)
        }
        #expect(smoother.current == 0.16)

        // 缩短保持帧数至 2：不重置 current，仅收紧剩余保持帧数为 2
        smoother.setHoldFrames(2)
        #expect(smoother.holdFrames == 2)
        #expect(smoother.current == 0.16)
        #expect(smoother.process(0.0) == 0.16)
        #expect(smoother.process(0.0) == 0.16)
        let released = smoother.process(0.0)
        #expect(abs(released - 0.16 * 0.70) < 1e-6)

        // 设为 0（含负数夹紧）：不重置 current，下一静音帧立即解除托底
        smoother.setHoldFrames(14)
        _ = smoother.process(1.0)
        for _ in 1...5 {
            _ = smoother.process(0.0)
        }
        let beforeDisable = smoother.current
        #expect(beforeDisable == 0.16)
        smoother.setHoldFrames(-3)
        #expect(smoother.holdFrames == 0)
        #expect(smoother.current == beforeDisable)
        #expect(abs(smoother.process(0.0) - 0.16 * 0.70) < 1e-6)

        // 增大保持帧数至 16：下一有效语音帧按新帧数武装，且热更新本身不重置 current
        let beforeIncrease = smoother.current
        smoother.setHoldFrames(16)
        #expect(smoother.holdFrames == 16)
        #expect(smoother.current == beforeIncrease)
        _ = smoother.process(1.0)
        for _ in 1...16 {
            #expect(smoother.process(0.0) >= 0.16)
        }
        #expect(abs(smoother.process(0.0) - 0.16 * 0.70) < 1e-6)
    }

    @Test("OutputLevelSmoother 轻声（-30 dBFS → raw ≈ 0.37）慢说 250 ms 字间停顿稳住小圆嘴")
    func smootherGentleSpeechShortPauseHold() {
        var smoother = OutputLevelSmoother()
        let first = smoother.process(0.37)
        #expect(first >= 0.16)
        for _ in 1...10 {
            let next = smoother.process(0.0)
            #expect(next >= 0.16)
        }
    }

    @Test("OutputLevelSmoother 底噪不误武装、不锁死 hold、下降单调不增")
    func smootherNoiseDoesNotArmOrLockHold() {
        // 从 0 输入单帧 0.20（首帧 0.13 < 0.16）再输入 0.0，绝不反向跳升到 0.16
        var smoother = OutputLevelSmoother()
        let first = smoother.process(0.20)
        #expect(abs(first - 0.13) < 1e-6)
        let second = smoother.process(0.0)
        #expect(abs(second - 0.13 * 0.70) < 1e-6)
        #expect(second <= first)

        // 已托底 0.16 后连续输入 12 帧 0.10（低于 holdFloor）倒计时耗尽并平滑降至 < 0.16
        var holdSmoother = OutputLevelSmoother()
        _ = holdSmoother.process(1.0)
        for _ in 1...4 {
            _ = holdSmoother.process(0.0)
        }
        #expect(holdSmoother.current == 0.16)

        var prev = holdSmoother.current
        for _ in 1...12 {
            let next = holdSmoother.process(0.10)
            #expect(next <= prev)
            prev = next
        }
        #expect(holdSmoother.current < 0.16)
    }

    @Test("OutputLevelSmoother 非法参数/输入防御与 reset 清 hold")
    func smootherInvalidParametersInputsAndResetClearsHold() {
        let sanitized = OutputLevelSmoother(
            attackAlpha: .nan,
            releaseAlpha: -1,
            zeroSnapThreshold: .infinity,
            holdFloor: .nan,
            holdFrames: -5
        )
        #expect(sanitized.attackAlpha == 0.65)
        #expect(sanitized.releaseAlpha == 0.0)
        #expect(sanitized.zeroSnapThreshold == 0.02)
        #expect(sanitized.holdFloor == 0.16)
        #expect(sanitized.holdFrames == 0)

        var smoother = OutputLevelSmoother()
        let over = smoother.process(1.8)
        #expect(over == 0.65)
        let afterNaN = smoother.process(.nan)
        #expect(afterNaN.isFinite && afterNaN >= 0 && afterNaN <= 1)
        let afterInf = smoother.process(.infinity)
        #expect(afterInf.isFinite && afterInf >= 0 && afterInf <= 1)
        let afterNeg = smoother.process(-0.3)
        #expect(afterNeg.isFinite && afterNeg >= 0 && afterNeg <= 1)

        // 武装 hold 后调用 reset() 再输入 0.0 立即返回 0.0（不得残留旧 hold 抬升）
        _ = smoother.process(1.0)
        smoother.reset()
        #expect(smoother.current == 0.0)
        #expect(smoother.process(0.0) == 0.0)
    }

    @Test("OutputLevelSmoother holdFrames=0 纯非对称 IIR 衰减兼容回归")
    func smootherPureDecayCompatibilityMode() {
        var smoother = OutputLevelSmoother(
            attackAlpha: 0.65,
            releaseAlpha: 0.45,
            zeroSnapThreshold: 0.02,
            holdFloor: 0,
            holdFrames: 0
        )
        let first = smoother.process(1.0)
        #expect(first == 0.65)

        var expected: Float = 0.65
        var snappedToZero = false
        for _ in 0..<20 {
            let next = smoother.process(0.0)
            expected = expected * (1.0 - 0.45)
            if expected < 0.02 {
                #expect(next == 0.0)
                snappedToZero = true
                break
            } else {
                #expect(abs(next - expected) < 1e-6)
            }
        }
        #expect(snappedToZero)
    }

    @Test("PlaybackLaneTracker 多块跨边界推进、双 lane 取 max、中断 pause/resume 与尾宽限归零")
    func playbackLaneTrackerEnvelopeTracking() {
        var tracker = PlaybackLaneTracker()
        let turn1 = UUID()
        let turn2 = UUID()

        let env1 = OutputLevelEnvelope(hopDuration: 0.02, levels: [0.3, 0.4, 0.5])
        let env2 = OutputLevelEnvelope(hopDuration: 0.02, levels: [0.8, 0.9])
        let cueEnv = OutputLevelEnvelope(hopDuration: 0.02, levels: [0.95, 0.2])

        _ = tracker.enqueue(turnID: turn1, lane: .interruptible, duration: 0.06, envelope: env1, at: 10.0)
        _ = tracker.enqueue(turnID: turn1, lane: .interruptible, duration: 0.04, envelope: env2, at: 10.01)

        // 块 0 内
        #expect(tracker.rawOutputLevel(at: 10.00) == 0.3)
        #expect(tracker.rawOutputLevel(at: 10.025) == 0.4)
        #expect(tracker.rawOutputLevel(at: 10.045) == 0.5)

        // 跨块 0 -> 块 1 边界（即使 .dataPlayedBack 尚未到达，也无缝读到块 1 首窗）
        #expect(tracker.rawOutputLevel(at: 10.065) == 0.8)
        #expect(tracker.rawOutputLevel(at: 10.085) == 0.9)

        // 尾缓冲宽限内（<= 0.04 s）保持末窗电平，超出宽限归 0
        #expect(tracker.rawOutputLevel(at: 10.12) == 0.9)
        #expect(tracker.rawOutputLevel(at: 10.145) == 0.0)

        // 双 lane 同时在播取精确最大值
        _ = tracker.enqueue(turnID: turn2, lane: .nonInterruptible, duration: 0.04, envelope: cueEnv, at: 10.0)
        #expect(tracker.rawOutputLevel(at: 10.005) == 0.95)
        #expect(tracker.rawOutputLevel(at: 10.025) == 0.4)

        // pause 期间 rawOutputLevel == 0 且 remainingInterruptibleDuration 冻结
        let remainingBeforePause = tracker.remainingInterruptibleDuration(at: 10.03)
        tracker.pause(at: 10.03)
        #expect(tracker.rawOutputLevel(at: 10.03) == 0.0)
        #expect(tracker.rawOutputLevel(at: 10.50) == 0.0)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 10.50) - remainingBeforePause) < 1e-9)

        // resume 后时间基精确前移（暂停了 1.0 秒，11.03 对应原 10.03）
        tracker.resume(at: 11.03)
        #expect(abs(tracker.remainingInterruptibleDuration(at: 11.03) - remainingBeforePause) < 1e-9)
        #expect(tracker.rawOutputLevel(at: 11.065) == 0.8)

        // flushInterruptible 仅清可打断 lane，保留不可打断 lane；不可打断 lane 超尾宽限后归 0
        tracker.flushInterruptible()
        #expect(tracker.rawOutputLevel(at: 11.025) == 0.2)
        #expect(tracker.rawOutputLevel(at: 11.085) == 0.0)

        // 再次入队后 flushInterruptible 立刻归 0
        _ = tracker.enqueue(turnID: turn1, lane: .interruptible, duration: 0.06, envelope: env1, at: 20.0)
        #expect(tracker.rawOutputLevel(at: 20.01) == 0.3)
        tracker.flushInterruptible()
        #expect(tracker.rawOutputLevel(at: 20.01) == 0.0)
    }

    @Test("011 buildForSinging 拉开小O↔大O张合动态、无过渡残影区并压制尾奏")
    func singingEnvelopeContrastAndOutroSuppression() {
        // 构造：高声人声（-12 dBFS @ 600 Hz）+ 句内短气口（0.25s, -26 dBFS @ 600 Hz）+ 高声人声 + 1 秒轻伴奏尾奏（-26 dBFS @ 180 Hz）
        let vocal1 = synthSineSamples(dbfs: -12.0, duration: 0.4, frequency: 600)
        let dip = synthSineSamples(dbfs: -26.0, duration: 0.25, frequency: 600)
        let vocal2 = synthSineSamples(dbfs: -12.0, duration: 0.4, frequency: 600)
        let outro = synthSineSamples(dbfs: -26.0, duration: 1.0, frequency: 180)
        let combined = vocal1 + dip + vocal2 + outro

        let env = OutputLevelEnvelope.buildForSinging(samples: combined, sampleRate: 24_000)
        #expect(!env.isEmpty)

        // 全曲绝不落在 (0, 0.24) 的 ω+O 残影过渡区
        for level in env.levels {
            #expect(level == 0.0 || level >= 0.24)
        }

        // 人声峰值大 O（>= 0.78），句内短气口保持小 O 托底（≈ 0.24）不掉回 ω 嘴
        #expect(env.level(atOffset: 0.20) >= 0.78)
        #expect(env.level(atOffset: 0.52) >= 0.24 && env.level(atOffset: 0.52) <= 0.30)
        #expect(env.level(atOffset: 0.85) >= 0.78)

        // 尾奏后半段干脆归零，避免唱完后长时间张嘴
        #expect(env.level(atOffset: 1.50) == 0.0)
        #expect(env.trailingLevel == 0.0)

        // slice 切片与整曲包络一致
        let sliced = env.slice(fromTime: 0.75, duration: 0.20)
        #expect(!sliced.isEmpty)
        #expect(sliced.level(atOffset: 0.10) >= 0.78)
    }
}
