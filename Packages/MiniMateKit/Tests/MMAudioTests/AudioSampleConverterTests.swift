import Foundation
import Testing
@testable import MMAudio

@Suite("008 US3 Float→Int16 批量转换与按需输出电平定时器策略")
struct AudioSampleConverterTests {
    // MARK: - AudioSampleConverter

    @Test("1024 样本复合正弦波批量转换与标量偶舍入逐位一致")
    func compositeSine1024ExactMatch() {
        let count = 1024
        var input = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let t = Float(i) / Float(count)
            // 复合正弦波，包含轻微越界分量
            input[i] = 0.7 * sin(2 * .pi * 3 * t)
                + 0.35 * cos(2 * .pi * 17 * t)
                + 0.1 * sin(2 * .pi * 53 * t)
        }

        let actual = AudioSampleConverter.floatToInt16(input)
        #expect(actual.count == count)

        for i in 0..<count {
            let clamped = max(-1.0 as Float, min(1.0 as Float, input[i]))
            let expected = Int16((clamped * 32767.0).rounded(.toNearestOrEven))
            #expect(actual[i] == expected, "index \(i): actual=\(actual[i]) expected=\(expected)")
        }
    }

    @Test("精确半整数偶舍入、正负零、正负满幅与空数组边界")
    func halfIntegerRoundingAndBoundaries() {
        let halfInputs: [Float] = [
            -2.5 / 32767.0,
            -1.5 / 32767.0,
            -0.5 / 32767.0,
            -0.0,
            0.0,
            0.5 / 32767.0,
            1.5 / 32767.0,
            2.5 / 32767.0,
        ]
        let expectedHalf: [Int16] = [-2, -2, 0, 0, 0, 0, 2, 2]
        #expect(AudioSampleConverter.floatToInt16(halfInputs) == expectedHalf)

        let fullScale: [Float] = [-1.0, 1.0]
        #expect(AudioSampleConverter.floatToInt16(fullScale) == [-32767, 32767])

        let empty: [Float] = []
        #expect(AudioSampleConverter.floatToInt16(empty).isEmpty)

        // UnsafeBufferPointer 重载空指针边界
        let emptyPtrResult = AudioSampleConverter.floatToInt16(UnsafeBufferPointer<Float>(start: nil, count: 0))
        #expect(emptyPtrResult.isEmpty)
    }

    @Test("越界值、正负无穷与 NaN 安全夹紧与归零")
    func clampingInfinityAndNaN() {
        let edgeInputs: [Float] = [
            -2.5,
            3.0,
            -.infinity,
            .infinity,
            .nan,
            -.nan,
            .signalingNaN,
        ]
        let actual = AudioSampleConverter.floatToInt16(edgeInputs)
        #expect(actual == [-32767, 32767, -32767, 32767, 0, 0, 0])
    }

    // MARK: - OutputLevelTimerPolicy

    @Test("按需启停全生命周期：空闲停表 → 播放采样 → 播完归零一次 → 二次空闲不重复发 0")
    func timerPolicyFullLifecycle() {
        // 1. 启动但未播放：不应运行定时器
        #expect(OutputLevelTimerPolicy.shouldRunTimer(isStarted: true, isPlaying: false, isInterruptedPaused: false) == false)
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: false
        ) == false)

        // 2. 入队播放：应运行定时器并输出平滑正值
        #expect(OutputLevelTimerPolicy.shouldRunTimer(isStarted: true, isPlaying: true, isInterruptedPaused: false) == true)
        var smoother = OutputLevelSmoother()
        var didEmitActive = false

        let activeTick = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: true,
            isInterruptedPaused: false,
            rawLevel: { 0.8 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(activeTick.levelToEmit != nil)
        #expect((activeTick.levelToEmit ?? 0) > 0)
        #expect(activeTick.shouldStopTimer == false)
        #expect(didEmitActive == true)

        // 3. 播完后首次空闲 tick：发 0 电平收尾并请求停表
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: didEmitActive
        ) == true)

        let zeroTailTick = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            rawLevel: { 0.9 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(zeroTailTick == OutputLevelTimerPolicy.TickDecision(levelToEmit: 0, shouldStopTimer: true))
        #expect(didEmitActive == false)

        // 4. 二次空闲 tick：不再重复发 0，仍请求停表
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: didEmitActive
        ) == false)

        let secondIdleTick = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            rawLevel: { 0.0 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(secondIdleTick == OutputLevelTimerPolicy.TickDecision(levelToEmit: nil, shouldStopTimer: true))
        #expect(didEmitActive == false)
    }

    @Test("边界场景：短缓冲未 tick 结束、双 lane 仅 flush 可打断、中断暂停/恢复与并发再入队防误停")
    func timerPolicyEdgeCases() {
        // 1. 短缓冲在首次 tick 前即播完：未曾发射过活跃电平，空闲 tick 不发多余 0 且停表
        var smoother = OutputLevelSmoother()
        var didEmitActive = false
        let shortBufferIdleTick = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: false,
            isInterruptedPaused: false,
            rawLevel: { 0.0 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(shortBufferIdleTick == OutputLevelTimerPolicy.TickDecision(levelToEmit: nil, shouldStopTimer: true))

        // 2. 双 lane 仅 flush 可打断，不可打断 lane 仍在播：isPlaying 仍为 true → 保持定时器存活
        var tracker = PlaybackLaneTracker()
        let interruptibleTurn = UUID()
        let nonInterruptibleTurn = UUID()
        _ = tracker.enqueue(turnID: interruptibleTurn, lane: .interruptible, duration: 1.0, at: 0)
        _ = tracker.enqueue(turnID: nonInterruptibleTurn, lane: .nonInterruptible, duration: 1.0, at: 0)
        tracker.flushInterruptible()
        #expect(tracker.isPlaying == true)
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: true,
            isPlaying: tracker.isPlaying,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: false
        ) == true)

        // 3. 中断暂停：应停表并归零一次；恢复后重新满足运行条件
        _ = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: true,
            isInterruptedPaused: false,
            rawLevel: { 0.6 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(didEmitActive == true)
        #expect(OutputLevelTimerPolicy.shouldRunTimer(isStarted: true, isPlaying: true, isInterruptedPaused: true) == false)

        let pausedTick = OutputLevelTimerPolicy.evaluateTick(
            isStarted: true,
            isPlaying: true,
            isInterruptedPaused: true,
            rawLevel: { 0.6 },
            smoother: &smoother,
            didEmitActiveOutputLevel: &didEmitActive
        )
        #expect(pausedTick == OutputLevelTimerPolicy.TickDecision(levelToEmit: 0, shouldStopTimer: true))
        #expect(didEmitActive == false)

        // 恢复中断后仍处于播放状态：允许重新启动定时器
        #expect(OutputLevelTimerPolicy.shouldRunTimer(isStarted: true, isPlaying: true, isInterruptedPaused: false) == true)

        // 4. 并发再入队防误停：空闲停表复核时若已有新入队（isPlaying == true），shouldKeepTimerAlive 必须返回 true
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: true,
            isPlaying: true,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: false
        ) == true)

        // 5. 引擎未启动时无论如何都不运行也不保持存活
        #expect(OutputLevelTimerPolicy.shouldRunTimer(isStarted: false, isPlaying: true, isInterruptedPaused: false) == false)
        #expect(OutputLevelTimerPolicy.shouldKeepTimerAlive(
            isStarted: false,
            isPlaying: true,
            isInterruptedPaused: false,
            didEmitActiveOutputLevel: true
        ) == false)
    }
}
