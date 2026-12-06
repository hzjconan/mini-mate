import Foundation
import Testing
import MMCore

private actor AsyncBarrier {
    private var isReleased = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var enterObservers: [CheckedContinuation<Void, Never>] = []
    private var enterCount = 0

    func wait() async {
        enterCount += 1
        let observers = enterObservers
        enterObservers.removeAll()
        for observer in observers {
            observer.resume()
        }
        if isReleased {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if enterCount > 0 {
            return
        }
        await withCheckedContinuation { continuation in
            enterObservers.append(continuation)
        }
    }

    func release() {
        isReleased = true
        let pending = waiters
        waiters.removeAll()
        for waiter in pending {
            waiter.resume()
        }
    }
}

@MainActor
private final class EphemeralSceneOwner {
    let ownerID = UUID()
    private let coordinator: ConversationLifecycleCoordinator

    init(coordinator: ConversationLifecycleCoordinator) {
        self.coordinator = coordinator
    }

    func start(teardown: @escaping @MainActor () async -> Void) async -> ConversationLifecycleCoordinator.Lease? {
        guard let lease = await coordinator.acquireLease(for: ownerID) else {
            return nil
        }
        let attached = coordinator.attachTeardown(for: lease, teardown: teardown)
        precondition(attached)
        return lease
    }

    func disappear() {
        _ = coordinator.beginStop(for: ownerID)
    }
}

@MainActor
struct ConversationLifecycleCoordinatorTests {
    @Test func rapidPageSwitchSerializesTeardownBeforeNextLease() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let owner2 = UUID()
        let barrier = AsyncBarrier()
        var events: [String] = []

        let lease1 = await coordinator.acquireLease(for: owner1)
        #expect(lease1 != nil)
        #expect(coordinator.activeOwnerID == owner1)
        #expect(coordinator.attachTeardown(for: lease1!) {
            events.append("stop1-begin")
            await barrier.wait()
            events.append("stop1-end")
        })

        _ = coordinator.beginStop(for: owner1)
        await barrier.waitUntilEntered()
        #expect(coordinator.hasPendingTeardown)

        var scene2Started = false
        let acquire2Task = Task { @MainActor in
            let lease2 = await coordinator.acquireLease(for: owner2)
            if lease2 != nil {
                scene2Started = true
                events.append("lease2-acquired")
            }
            return lease2
        }

        await Task.yield()
        #expect(!scene2Started)
        #expect(events == ["stop1-begin"])

        await barrier.release()
        let lease2 = await acquire2Task.value

        #expect(lease2 != nil)
        #expect(scene2Started)
        #expect(events == ["stop1-begin", "stop1-end", "lease2-acquired"])
        #expect(coordinator.activeOwnerID == owner2)
        #expect(!coordinator.hasPendingTeardown)
    }

    @Test func synchronousBeginStopSurvivesImmediateCallerDeinit() async {
        let coordinator = ConversationLifecycleCoordinator()
        let barrier = AsyncBarrier()
        var teardownCount = 0

        var owner: EphemeralSceneOwner? = EphemeralSceneOwner(coordinator: coordinator)
        weak let weakOwner = owner
        let ownerID = owner!.ownerID

        let lease = await owner!.start {
            await barrier.wait()
            teardownCount += 1
        }
        #expect(lease != nil)

        owner!.disappear()
        owner = nil
        #expect(weakOwner == nil)

        await barrier.waitUntilEntered()
        await barrier.release()
        await coordinator.stop(for: ownerID)

        #expect(teardownCount == 1)
        #expect(coordinator.activeOwnerID == nil)
        #expect(!coordinator.hasPendingTeardown)
    }

    @Test func overlappingTransitionEvictsPreviousOwnerAndIgnoresLateStop() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let owner2 = UUID()
        let barrier = AsyncBarrier()
        var events: [String] = []

        let lease1 = await coordinator.acquireLease(for: owner1)!
        #expect(coordinator.attachTeardown(for: lease1) {
            events.append("stop1-begin")
            await barrier.wait()
            events.append("stop1-end")
        })

        let acquire2Task = Task { @MainActor in
            let lease2 = await coordinator.acquireLease(for: owner2)
            if lease2 != nil {
                events.append("lease2-acquired")
            }
            return lease2
        }

        await barrier.waitUntilEntered()
        await barrier.release()
        let lease2 = await acquire2Task.value

        #expect(lease2 != nil)
        #expect(events == ["stop1-begin", "stop1-end", "lease2-acquired"])
        #expect(coordinator.activeOwnerID == owner2)

        let lateStopTask = coordinator.beginStop(for: owner1)
        #expect(lateStopTask == nil)
        #expect(coordinator.activeOwnerID == owner2)
        #expect(coordinator.isCurrent(lease2!))
    }

    @Test func concurrentWaitersGrantLeaseOnlyToLatestRequester() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let owner2 = UUID()
        let owner3 = UUID()
        let barrier = AsyncBarrier()

        let lease1 = await coordinator.acquireLease(for: owner1)!
        #expect(coordinator.attachTeardown(for: lease1) {
            await barrier.wait()
        })

        _ = coordinator.beginStop(for: owner1)
        await barrier.waitUntilEntered()

        let task2 = Task { @MainActor in
            await coordinator.acquireLease(for: owner2)
        }
        await Task.yield()

        let task3 = Task { @MainActor in
            await coordinator.acquireLease(for: owner3)
        }
        await Task.yield()

        await barrier.release()
        let lease2 = await task2.value
        let lease3 = await task3.value

        #expect(lease2 == nil)
        #expect(lease3 != nil)
        #expect(coordinator.activeOwnerID == owner3)
        #expect(!coordinator.hasPendingTeardown)
    }

    @Test func cancellingPendingAcquireOrEvictingBeforeAttachFailsCleanly() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let owner2 = UUID()
        let owner3 = UUID()
        let barrier = AsyncBarrier()

        // Case 1: pending acquire stopped via beginStop(for: owner2)
        let lease1 = await coordinator.acquireLease(for: owner1)!
        #expect(coordinator.attachTeardown(for: lease1) {
            await barrier.wait()
        })
        _ = coordinator.beginStop(for: owner1)
        await barrier.waitUntilEntered()

        let stoppedWaiter = Task { @MainActor in
            await coordinator.acquireLease(for: owner2)
        }
        await Task.yield()
        _ = coordinator.beginStop(for: owner2)
        await barrier.release()

        let stoppedLease = await stoppedWaiter.value
        #expect(stoppedLease == nil)
        #expect(coordinator.activeOwnerID == nil)

        // Case 2: pending acquire cancelled via Task.cancel()
        let barrier2 = AsyncBarrier()
        let leaseA = await coordinator.acquireLease(for: owner1)!
        #expect(coordinator.attachTeardown(for: leaseA) {
            await barrier2.wait()
        })
        _ = coordinator.beginStop(for: owner1)
        await barrier2.waitUntilEntered()

        let cancelledWaiter = Task { @MainActor in
            await coordinator.acquireLease(for: owner2)
        }
        await Task.yield()
        cancelledWaiter.cancel()
        await barrier2.release()

        let cancelledLease = await cancelledWaiter.value
        #expect(cancelledLease == nil)
        #expect(coordinator.activeOwnerID == nil)

        // Case 3: evicted before attachTeardown -> attachTeardown returns false
        let oldLease = await coordinator.acquireLease(for: owner2)!
        let newLease = await coordinator.acquireLease(for: owner3)!
        #expect(!coordinator.isCurrent(oldLease))
        #expect(coordinator.isCurrent(newLease))
        var attachedTeardownRan = false
        let attachResult = coordinator.attachTeardown(for: oldLease) {
            attachedTeardownRan = true
        }
        #expect(!attachResult)
        #expect(!attachedTeardownRan)
    }

    @Test func releaseWithTeardownPreventsDoubleStopAndBlocksNextAcquire() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let owner2 = UUID()
        let barrier = AsyncBarrier()
        var teardownCount = 0

        let lease1 = await coordinator.acquireLease(for: owner1)!
        let releaseTask = coordinator.release(lease: lease1) {
            await barrier.wait()
            teardownCount += 1
        }
        #expect(releaseTask != nil)

        // Duplicate release and beginStop must not enqueue a second teardown
        let duplicateRelease = coordinator.release(lease: lease1) {
            teardownCount += 100
        }
        #expect(duplicateRelease == nil)
        let beginStopTask = coordinator.beginStop(for: owner1)
        #expect(beginStopTask != nil)

        await barrier.waitUntilEntered()

        var owner2Acquired = false
        let acquire2 = Task { @MainActor in
            let lease = await coordinator.acquireLease(for: owner2)
            owner2Acquired = (lease != nil)
            return lease
        }
        await Task.yield()
        #expect(!owner2Acquired)

        await barrier.release()
        let lease2 = await acquire2.value
        #expect(lease2 != nil)
        #expect(owner2Acquired)
        #expect(teardownCount == 1)
        #expect(coordinator.activeOwnerID == owner2)
    }

    @Test func beginStopFollowedByAsyncStopSharesSingleTeardown() async {
        let coordinator = ConversationLifecycleCoordinator()
        let owner1 = UUID()
        let barrier = AsyncBarrier()
        var teardownCount = 0

        let lease1 = await coordinator.acquireLease(for: owner1)!
        #expect(coordinator.attachTeardown(for: lease1) {
            await barrier.wait()
            teardownCount += 1
        })

        let firstTask = coordinator.beginStop(for: owner1)
        #expect(firstTask != nil)
        await barrier.waitUntilEntered()

        let secondStop = Task { @MainActor in
            await coordinator.stop(for: owner1)
        }
        await Task.yield()
        #expect(teardownCount == 0)

        await barrier.release()
        await secondStop.value

        #expect(teardownCount == 1)
        #expect(!coordinator.hasPendingTeardown)
        #expect(coordinator.activeOwnerID == nil)
    }
}
