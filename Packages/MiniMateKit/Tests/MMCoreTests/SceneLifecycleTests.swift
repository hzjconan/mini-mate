import Testing
import MMCore

private actor StopBarrier {
    private var waiter: CheckedContinuation<Void, Never>?
    private var observers: [CheckedContinuation<Void,Never>] = []
    func wait() async {
        await withCheckedContinuation { continuation in
            waiter = continuation
            let pending = observers; observers.removeAll()
            for observer in pending { observer.resume() }
        }
    }
    func waitForSuspension() async {
        if waiter == nil { await withCheckedContinuation { observers.append($0) } }
    }
    func release() { waiter?.resume(); waiter = nil }
}
@MainActor
private final class LifecycleHarness {
    var lifecycle = SceneLifecycle()
    var timersScheduled = 0
    var timersCancelled = 0
    func background(stop: StopBarrier) async {
        let token = lifecycle.enterBackground()
        await stop.wait()
        guard lifecycle.allowsBackgroundWork(generation:token) else { return }
        timersScheduled += 1
    }
    func foreground() { lifecycle.enterForeground(); timersCancelled += 1 }
}
@MainActor
struct SceneLifecycleTests {
    @Test func foregroundDuringSuspendedStopCannotScheduleBackgroundExpiry() async {
        let harness = LifecycleHarness(), barrier = StopBarrier()
        let background = Task { await harness.background(stop:barrier) }
        await barrier.waitForSuspension()
        harness.foreground()
        await barrier.release(); await background.value
        #expect(harness.lifecycle.isActive)
        #expect(harness.timersCancelled == 1)
        #expect(harness.timersScheduled == 0)
    }
    @Test func olderBackgroundCannotScheduleExpiryDuringLaterBackground() async {
        let harness = LifecycleHarness(), first = StopBarrier(), second = StopBarrier()
        let oldBackground = Task { await harness.background(stop:first) }
        await first.waitForSuspension()
        harness.foreground()
        let newBackground = Task { await harness.background(stop:second) }
        await second.waitForSuspension()
        await first.release(); await oldBackground.value
        #expect(!harness.lifecycle.isActive)
        #expect(harness.timersScheduled == 0)
        await second.release(); await newBackground.value
        #expect(harness.timersScheduled == 1)
    }
}
