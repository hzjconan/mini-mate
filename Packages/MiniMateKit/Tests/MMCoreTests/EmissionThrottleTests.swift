import Foundation
import Testing
import MMCore

struct EmissionThrottleTests {
    @Test func emitsAtMinimumInterval() {
        var throttle = EmissionThrottle(minimumInterval: 0.1)
        #expect(throttle.minimumInterval == 0.1)
        #expect(throttle.shouldEmit(at: 0.0) == true)
        #expect(throttle.shouldEmit(at: 0.05) == false)
        #expect(throttle.shouldEmit(at: 0.1) == true)
        #expect(throttle.shouldEmit(at: 0.15) == false)
        #expect(throttle.shouldEmit(at: 0.2) == true)
    }

    @Test func forceAlwaysEmitsAndResetsTimer() {
        var throttle = EmissionThrottle(minimumInterval: 0.1)
        #expect(throttle.shouldEmit(at: 0.0) == true)
        #expect(throttle.shouldEmit(at: 0.01, force: true) == true)
        #expect(throttle.shouldEmit(at: 0.05) == false)
        #expect(throttle.shouldEmit(at: 0.10) == false)
        #expect(throttle.shouldEmit(at: 0.11) == true)
    }

    @Test func backwardsTimeEmitsAndNonFiniteTimeDoesNotMutateState() {
        var throttle = EmissionThrottle(minimumInterval: 0.6)
        #expect(throttle.shouldEmit(at: 1.0) == true)
        // 时间倒退：放行并把 lastEmittedAt 更新为 0.5
        #expect(throttle.shouldEmit(at: 0.5) == true)
        // 非有限时间：返回 force，不更新状态
        #expect(throttle.shouldEmit(at: .nan) == false)
        #expect(throttle.shouldEmit(at: .nan, force: true) == true)
        #expect(throttle.shouldEmit(at: .infinity) == false)
        #expect(throttle.shouldEmit(at: -.infinity, force: true) == true)
        // 之后 t = 1.05 仍基于 lastEmittedAt = 0.5 判定（1.05 - 0.5 = 0.55 < 0.6）
        #expect(throttle.shouldEmit(at: 1.05) == false)
        #expect(throttle.shouldEmit(at: 1.1) == true)
    }

    @Test func negativeOrNonFiniteIntervalClampsToZero() {
        var negative = EmissionThrottle(minimumInterval: -1.0)
        #expect(negative.minimumInterval == 0)
        #expect(negative.shouldEmit(at: 1.0) == true)
        #expect(negative.shouldEmit(at: 1.0) == true)

        var nan = EmissionThrottle(minimumInterval: .nan)
        #expect(nan.minimumInterval == 0)
        #expect(nan.shouldEmit(at: 2.0) == true)
        #expect(nan.shouldEmit(at: 2.0) == true)

        var inf = EmissionThrottle(minimumInterval: .infinity)
        #expect(inf.minimumInterval == 0)
        #expect(inf.shouldEmit(at: 3.0) == true)
        #expect(inf.shouldEmit(at: 3.0) == true)
    }

    @Test func resetClearsLastEmittedTimestamp() {
        var throttle = EmissionThrottle(minimumInterval: 1.0)
        #expect(throttle.shouldEmit(at: 10.0) == true)
        #expect(throttle.shouldEmit(at: 10.2) == false)
        throttle.reset()
        #expect(throttle.shouldEmit(at: 10.2) == true)
    }
}
