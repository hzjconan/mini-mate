import Foundation
import Testing
import MMCore

struct WakeLatencyTrackerTests {
    private static let eps = 1e-9

    @Test func armsOnFirstAwayFaceFrameKeepsFirstTimestampAndExportsMWakeCSV() {
        var tracker = WakeLatencyTracker()
        let t0: TimeInterval = 100.0

        for i in 0..<6 {
            tracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: t0 + Double(i) * 0.016)
        }
        #expect(tracker.pendingStartedAt == t0)

        let sample = tracker.observeFirstRestoreWrite(at: t0 + 0.118)
        #expect(sample != nil)
        #expect(abs((sample ?? -1) - 0.118) < Self.eps)
        #expect(tracker.pendingStartedAt == nil)

        // 消费后再次调用返回 nil
        #expect(tracker.observeFirstRestoreWrite(at: t0 + 0.150) == nil)

        var recorder = LatencyRecorder()
        if let sample {
            recorder.record(sample, metric: "M_wake")
        }
        #expect(recorder.count(for: "M_wake") == 1)
        #expect(recorder.csv().contains("M_wake,118.0,118.0,1"))
    }

    @Test func resetsOnFaceLossDuringAwayAndIgnoresFaceFramesWhilePresent() {
        var tracker = WakeLatencyTracker()
        tracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 10.0)
        #expect(tracker.pendingStartedAt == 10.0)

        // 中途丢脸（PT-5）清空武装
        tracker.observeFaceFrame(isFaceTracked: false, tier: .away, at: 10.05)
        #expect(tracker.pendingStartedAt == nil)

        // 重新出现人脸，以新时间戳 t2 重新武装
        tracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 12.0)
        #expect(tracker.pendingStartedAt == 12.0)

        let sample = tracker.observeFirstRestoreWrite(at: 12.140)
        #expect(abs((sample ?? -1) - 0.140) < Self.eps)
        #expect(tracker.pendingStartedAt == nil)

        // present 态收到人脸帧不武装
        tracker.observeFaceFrame(isFaceTracked: true, tier: .present, at: 20.0)
        #expect(tracker.pendingStartedAt == nil)
    }

    @Test func rejectsResetTimeoutNegativeDeltaAndPreservesArmingOnNonFiniteTimestamps() {
        // 1. 参数消毒
        #expect(WakeLatencyTracker(timeout: .nan).timeout == 3.0)
        #expect(WakeLatencyTracker(timeout: 0.01).timeout == 0.1)

        // 2. 非人脸事件调用 reset()
        var resetTracker = WakeLatencyTracker()
        resetTracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 50.0)
        resetTracker.reset()
        #expect(resetTracker.pendingStartedAt == nil)
        #expect(resetTracker.observeFirstRestoreWrite(at: 50.1) == nil)

        // 3. 超时 >= 3.0 s 返回 nil 并清零
        var timeoutTracker = WakeLatencyTracker(timeout: 3.0)
        timeoutTracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 50.0)
        #expect(timeoutTracker.observeFirstRestoreWrite(at: 53.0) == nil)
        #expect(timeoutTracker.pendingStartedAt == nil)

        // 4. 时钟倒退 < 0 返回 nil 并清零
        var backwardTracker = WakeLatencyTracker()
        backwardTracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 50.0)
        #expect(backwardTracker.observeFirstRestoreWrite(at: 49.99) == nil)
        #expect(backwardTracker.pendingStartedAt == nil)

        // 5. 非有限时间戳忽略，不破坏已有武装
        var nonFiniteTracker = WakeLatencyTracker()
        nonFiniteTracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: .nan)
        #expect(nonFiniteTracker.pendingStartedAt == nil)

        nonFiniteTracker.observeFaceFrame(isFaceTracked: true, tier: .away, at: 60.0)
        nonFiniteTracker.observeFaceFrame(isFaceTracked: false, tier: .away, at: .infinity)
        #expect(nonFiniteTracker.pendingStartedAt == 60.0)
        #expect(nonFiniteTracker.observeFirstRestoreWrite(at: .nan) == nil)
        #expect(nonFiniteTracker.pendingStartedAt == 60.0)

        let validSample = nonFiniteTracker.observeFirstRestoreWrite(at: 60.095)
        #expect(abs((validSample ?? -1) - 0.095) < Self.eps)
        #expect(nonFiniteTracker.pendingStartedAt == nil)
    }
}
