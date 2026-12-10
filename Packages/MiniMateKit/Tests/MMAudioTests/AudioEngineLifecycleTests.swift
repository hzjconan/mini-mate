import Foundation
import os
import Testing
@testable import MMAudio

private struct SampleTestError: Error, Equatable {}

struct AudioEngineLifecycleTests {
    @Test func objCExceptionBridgeCatchesRealNSExceptionAsNSError() {
        do {
            _ = try ObjCExceptionBridge.catching {
                NSException(
                    name: .internalInconsistencyException,
                    reason: "AVAE _Connect invalid format",
                    userInfo: nil
                ).raise()
                return 0
            }
            Issue.record("Expected NSException to be bridged as NSError")
        } catch {
            let nsError = error as NSError
            #expect(nsError.domain == ObjCExceptionBridge.errorDomain)
            #expect(nsError.code == -1)
            #expect(nsError.localizedDescription.contains("AVAE _Connect invalid format"))
        }
    }

    @Test func objCExceptionBridgeReturnsValueAndPreservesSwiftError() throws {
        let value = try ObjCExceptionBridge.catching {
            42
        }
        #expect(value == 42)

        do {
            _ = try ObjCExceptionBridge.catching { () -> Int in
                throw AudioIOError.invalidInputFormat
            }
            Issue.record("Expected AudioIOError.invalidInputFormat to be rethrown")
        } catch let error as AudioIOError {
            #expect(error == .invalidInputFormat)
        }
    }

    @Test func objCExceptionBridgeIsolatedStepsContinuesAfterNSExceptionAndSwiftError() {
        var executed: [String] = []

        ObjCExceptionBridge.performIsolatedSteps([
            {
                executed.append("stopInterruptible")
                NSException(
                    name: .internalInconsistencyException,
                    reason: "player stop NSException",
                    userInfo: nil
                ).raise()
            },
            {
                executed.append("stopNonInterruptible")
            },
            {
                executed.append("removeTap")
                NSException(
                    name: .internalInconsistencyException,
                    reason: "removeTap NSException",
                    userInfo: nil
                ).raise()
            },
            {
                executed.append("engineStop")
                throw SampleTestError()
            },
            {
                executed.append("engineReset")
            },
        ])

        #expect(executed == [
            "stopInterruptible",
            "stopNonInterruptible",
            "removeTap",
            "engineStop",
            "engineReset",
        ])
    }

    @Test func sessionLeaseCoordinatorPreventsStaleInstanceFromDeactivatingNewOwner() {
        let coordinator = AudioSessionLeaseCoordinator()
        var activateCount = 0
        var deactivateCount = 0

        let tokenA = coordinator.activate { activateCount += 1 }
        let tokenB = coordinator.activate { activateCount += 1 }
        #expect(activateCount == 2)
        #expect(coordinator.hasActiveLease)

        let staleDeactivated = coordinator.deactivate(token: tokenA) { deactivateCount += 1 }
        #expect(!staleDeactivated)
        #expect(deactivateCount == 0)
        #expect(coordinator.hasActiveLease)

        let activeDeactivated = coordinator.deactivate(token: tokenB) { deactivateCount += 1 }
        #expect(activeDeactivated)
        #expect(deactivateCount == 1)
        #expect(!coordinator.hasActiveLease)
    }

    @Test func sessionLeaseCoordinatorPreservesExistingLeaseWhenActivateThrows() {
        let coordinator = AudioSessionLeaseCoordinator()
        var deactivateCount = 0

        let tokenA = coordinator.activate {}
        #expect(coordinator.hasActiveLease)

        #expect(throws: SampleTestError.self) {
            _ = try coordinator.activate {
                throw SampleTestError()
            }
        }
        #expect(coordinator.hasActiveLease)

        let deactivated = coordinator.deactivate(token: tokenA) { deactivateCount += 1 }
        #expect(deactivated)
        #expect(deactivateCount == 1)
        #expect(!coordinator.hasActiveLease)
    }

    @Test func startOrchestratorRunsStrictGraphOrderOnSingleSuccess() async throws {
        let orchestrator = AudioEngineStartOrchestrator()
        let recorded = OSAllocatedUnfairLock(initialState: (
            steps: [String](),
            rollbackCount: 0,
            sleepCalls: 0
        ))

        let started = try await orchestrator.execute(
            shouldContinue: { true },
            withAttempt: { runOrderedSteps in
                try runOrderedSteps(.init(
                    activateSession: { recorded.withLock { $0.steps.append("activateSession") } },
                    enableVPIO: { recorded.withLock { $0.steps.append("enableVPIO") } },
                    validateFormats: { recorded.withLock { $0.steps.append("validateFormats") } },
                    buildPlaybackGraph: { recorded.withLock { $0.steps.append("buildPlaybackGraph") } },
                    installTap: { recorded.withLock { $0.steps.append("installTap") } },
                    startEngine: { recorded.withLock { $0.steps.append("startEngine") } },
                    rollback: { recorded.withLock { $0.rollbackCount += 1 } }
                ))
                return true
            },
            sleep: { _ in
                recorded.withLock { $0.sleepCalls += 1 }
            }
        )

        let snapshot = recorded.withLock { $0 }
        #expect(started)
        #expect(snapshot.steps == [
            "activateSession",
            "enableVPIO",
            "validateFormats",
            "buildPlaybackGraph",
            "installTap",
            "startEngine",
        ])
        #expect(snapshot.rollbackCount == 0)
        #expect(snapshot.sleepCalls == 0)
    }

    @Test func startOrchestratorShortCircuitsRollsBackAndRetriesOnceAfterTransientFailure() async throws {
        let orchestrator = AudioEngineStartOrchestrator()

        // Subcase 1: transient NSException in enableVPIO on attempt 1 -> short-circuit -> rollback -> 120ms backoff -> attempt 2 succeeds
        let nsState = OSAllocatedUnfairLock(initialState: (
            attemptCount: 0,
            rollbackCount: 0,
            trace: [String](),
            sleepDurations: [Duration]()
        ))
        let nsStarted = try await orchestrator.execute(
            shouldContinue: { true },
            withAttempt: { runOrderedSteps in
                let attempt = nsState.withLock { s -> Int in
                    s.attemptCount += 1
                    return s.attemptCount
                }
                try runOrderedSteps(.init(
                    activateSession: { nsState.withLock { $0.trace.append("a\(attempt):activateSession") } },
                    enableVPIO: {
                        nsState.withLock { $0.trace.append("a\(attempt):enableVPIO") }
                        if attempt == 1 {
                            try ObjCExceptionBridge.catching {
                                NSException(
                                    name: .internalInconsistencyException,
                                    reason: "transient VPIO failure",
                                    userInfo: nil
                                ).raise()
                            }
                        }
                    },
                    validateFormats: { nsState.withLock { $0.trace.append("a\(attempt):validateFormats") } },
                    buildPlaybackGraph: { nsState.withLock { $0.trace.append("a\(attempt):buildPlaybackGraph") } },
                    installTap: { nsState.withLock { $0.trace.append("a\(attempt):installTap") } },
                    startEngine: { nsState.withLock { $0.trace.append("a\(attempt):startEngine") } },
                    rollback: {
                        nsState.withLock {
                            $0.rollbackCount += 1
                            $0.trace.append("a\(attempt):rollback")
                        }
                    }
                ))
                return true
            },
            sleep: { duration in
                nsState.withLock { $0.sleepDurations.append(duration) }
            }
        )
        let nsSnapshot = nsState.withLock { $0 }
        #expect(nsStarted)
        #expect(nsSnapshot.attemptCount == 2)
        #expect(nsSnapshot.rollbackCount == 1)
        #expect(nsSnapshot.sleepDurations == [.milliseconds(120)])
        #expect(nsSnapshot.trace == [
            "a1:activateSession",
            "a1:enableVPIO",
            "a1:rollback",
            "a2:activateSession",
            "a2:enableVPIO",
            "a2:validateFormats",
            "a2:buildPlaybackGraph",
            "a2:installTap",
            "a2:startEngine",
        ])

        // Subcase 2: transient invalidInputFormat in validateFormats on attempt 1 -> short-circuit -> rollback -> retry succeeds
        let formatState = OSAllocatedUnfairLock(initialState: (
            attemptCount: 0,
            rollbackCount: 0,
            sleepDurations: [Duration]()
        ))
        let formatStarted = try await orchestrator.execute(
            shouldContinue: { true },
            withAttempt: { runOrderedSteps in
                let attempt = formatState.withLock { s -> Int in
                    s.attemptCount += 1
                    return s.attemptCount
                }
                try runOrderedSteps(.init(
                    activateSession: {},
                    enableVPIO: {},
                    validateFormats: {
                        if attempt == 1 {
                            throw AudioIOError.invalidInputFormat
                        }
                    },
                    buildPlaybackGraph: {},
                    installTap: {},
                    startEngine: {},
                    rollback: { formatState.withLock { $0.rollbackCount += 1 } }
                ))
                return true
            },
            sleep: { duration in
                formatState.withLock { $0.sleepDurations.append(duration) }
            }
        )
        let formatSnapshot = formatState.withLock { $0 }
        #expect(formatStarted)
        #expect(formatSnapshot.attemptCount == 2)
        #expect(formatSnapshot.rollbackCount == 1)
        #expect(formatSnapshot.sleepDurations == [.milliseconds(120)])
    }

    @Test func startOrchestratorRollsBackBothAttemptsAndThrowsMappedError() async {
        let orchestrator = AudioEngineStartOrchestrator()

        // Subcase 1: NSException on both attempts -> AudioIOError.engineStartFailed + 2 orchestrator-driven rollbacks
        let nsState = OSAllocatedUnfairLock(initialState: (attemptCount: 0, rollbackCount: 0))
        do {
            _ = try await orchestrator.execute(
                shouldContinue: { true },
                withAttempt: { runOrderedSteps in
                    nsState.withLock { $0.attemptCount += 1 }
                    try runOrderedSteps(.init(
                        activateSession: {},
                        enableVPIO: {
                            try ObjCExceptionBridge.catching {
                                NSException(
                                    name: .internalInconsistencyException,
                                    reason: "persistent VPIO failure",
                                    userInfo: nil
                                ).raise()
                            }
                        },
                        validateFormats: {},
                        buildPlaybackGraph: {},
                        installTap: {},
                        startEngine: {},
                        rollback: { nsState.withLock { $0.rollbackCount += 1 } }
                    ))
                    return true
                },
                sleep: { _ in }
            )
            Issue.record("Expected engineStartFailed after two NSException failures")
        } catch let error as AudioIOError {
            if case .engineStartFailed(let message) = error {
                #expect(message.contains("persistent VPIO failure"))
            } else {
                Issue.record("Unexpected AudioIOError case: \(error)")
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
        let nsSnapshot = nsState.withLock { $0 }
        #expect(nsSnapshot.attemptCount == 2)
        #expect(nsSnapshot.rollbackCount == 2)

        // Subcase 2: invalidInputFormat on both attempts -> AudioIOError.invalidInputFormat + 2 rollbacks
        let formatState = OSAllocatedUnfairLock(initialState: (attemptCount: 0, rollbackCount: 0))
        do {
            _ = try await orchestrator.execute(
                shouldContinue: { true },
                withAttempt: { runOrderedSteps in
                    formatState.withLock { $0.attemptCount += 1 }
                    try runOrderedSteps(.init(
                        activateSession: {},
                        enableVPIO: {},
                        validateFormats: { throw AudioIOError.invalidInputFormat },
                        buildPlaybackGraph: {},
                        installTap: {},
                        startEngine: {},
                        rollback: { formatState.withLock { $0.rollbackCount += 1 } }
                    ))
                    return true
                },
                sleep: { _ in }
            )
            Issue.record("Expected invalidInputFormat after two format failures")
        } catch let error as AudioIOError {
            #expect(error == .invalidInputFormat)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
        let formatSnapshot = formatState.withLock { $0 }
        #expect(formatSnapshot.attemptCount == 2)
        #expect(formatSnapshot.rollbackCount == 2)
    }

    @Test func startOrchestratorNeverRetriesMicrophonePermissionDenied() async {
        let orchestrator = AudioEngineStartOrchestrator()
        let state = OSAllocatedUnfairLock(initialState: (attemptCount: 0, rollbackCount: 0, sleepCalls: 0))

        do {
            _ = try await orchestrator.execute(
                shouldContinue: { true },
                withAttempt: { runOrderedSteps in
                    state.withLock { $0.attemptCount += 1 }
                    try runOrderedSteps(.init(
                        activateSession: { throw AudioIOError.microphonePermissionDenied },
                        enableVPIO: {},
                        validateFormats: {},
                        buildPlaybackGraph: {},
                        installTap: {},
                        startEngine: {},
                        rollback: { state.withLock { $0.rollbackCount += 1 } }
                    ))
                    return true
                },
                sleep: { _ in
                    state.withLock { $0.sleepCalls += 1 }
                }
            )
            Issue.record("Expected microphonePermissionDenied")
        } catch let error as AudioIOError {
            #expect(error == .microphonePermissionDenied)
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }

        let snapshot = state.withLock { $0 }
        #expect(snapshot.attemptCount == 1)
        #expect(snapshot.rollbackCount == 1)
        #expect(snapshot.sleepCalls == 0)
    }

    @Test func startOrchestratorAbortsWithoutSecondAttemptWhenStoppedOrCancelledDuringBackoff() async throws {
        let orchestrator = AudioEngineStartOrchestrator()

        // Subcase 1: shouldContinue flips to false during backoff
        let stopState = OSAllocatedUnfairLock(initialState: (attemptCount: 0, rollbackCount: 0, allowContinue: true))
        let stoppedResult = try await orchestrator.execute(
            shouldContinue: {
                stopState.withLock { $0.allowContinue }
            },
            withAttempt: { runOrderedSteps in
                stopState.withLock { $0.attemptCount += 1 }
                try runOrderedSteps(.init(
                    activateSession: {},
                    enableVPIO: {},
                    validateFormats: { throw AudioIOError.invalidInputFormat },
                    buildPlaybackGraph: {},
                    installTap: {},
                    startEngine: {},
                    rollback: { stopState.withLock { $0.rollbackCount += 1 } }
                ))
                return true
            },
            sleep: { _ in
                stopState.withLock { $0.allowContinue = false }
            }
        )
        let stopSnapshot = stopState.withLock { $0 }
        #expect(!stoppedResult)
        #expect(stopSnapshot.attemptCount == 1)
        #expect(stopSnapshot.rollbackCount == 1)

        // Subcase 2: Task.cancel() during backoff
        let cancelState = OSAllocatedUnfairLock(initialState: (attemptCount: 0, rollbackCount: 0))
        let task = Task<Bool, any Error> {
            try await orchestrator.execute(
                shouldContinue: { true },
                withAttempt: { runOrderedSteps in
                    cancelState.withLock { $0.attemptCount += 1 }
                    try runOrderedSteps(.init(
                        activateSession: {},
                        enableVPIO: {},
                        validateFormats: { throw AudioIOError.invalidInputFormat },
                        buildPlaybackGraph: {},
                        installTap: {},
                        startEngine: {},
                        rollback: { cancelState.withLock { $0.rollbackCount += 1 } }
                    ))
                    return true
                },
                sleep: { _ in
                    throw CancellationError()
                }
            )
        }
        let cancelledResult = try await task.value
        let cancelSnapshot = cancelState.withLock { $0 }
        #expect(!cancelledResult)
        #expect(cancelSnapshot.attemptCount == 1)
        #expect(cancelSnapshot.rollbackCount == 1)
    }

    @Test func formatValidationRejectsInvalidRatesAndChannels() {
        #expect(AudioEngineFormatValidation.isValid(sampleRate: 48_000, channelCount: 1))
        #expect(!AudioEngineFormatValidation.isValid(sampleRate: 0, channelCount: 1))
        #expect(!AudioEngineFormatValidation.isValid(sampleRate: 48_000, channelCount: 0))
        #expect(!AudioEngineFormatValidation.isValid(sampleRate: .nan, channelCount: 1))
        #expect(!AudioEngineFormatValidation.isValid(sampleRate: .infinity, channelCount: 1))
        #expect(!AudioEngineFormatValidation.isValid(sampleRate: -16_000, channelCount: 1))
    }

    @Test func fakeAudioIOInputTapMirrorsInputAndCleansUpOnTermination() async {
        let io = FakeAudioIO()
        let tap1 = io.makeInputTap()
        let tap2 = io.makeInputTap()

        let chunk1 = AudioChunk(pcmData: Data([1, 2, 3, 4]), sampleRate: 16_000)
        let chunk2 = AudioChunk(pcmData: Data([5, 6, 7, 8]), sampleRate: 16_000)

        let tap1Task = Task<[AudioChunk], Never> {
            var received: [AudioChunk] = []
            for await chunk in tap1 {
                received.append(chunk)
                if received.count == 1 { break }
            }
            return received
        }
        let tap2Task = Task<[AudioChunk], Never> {
            var received: [AudioChunk] = []
            for await chunk in tap2 {
                received.append(chunk)
                if received.count == 2 { break }
            }
            return received
        }

        io.emitInput(chunk1)
        let received1 = await tap1Task.value
        #expect(received1.map(\.pcmData) == [chunk1.pcmData])

        // tap1 终止后不影响 tap2 继续收帧
        io.emitInput(chunk2)
        let received2 = await tap2Task.value
        #expect(received2.map(\.pcmData) == [chunk1.pcmData, chunk2.pcmData])
    }

    @Test func fakeAudioIOInputTapFinishAndDeinitDoNotDeadlock() async {
        // finishInput() 在持有多路活跃 tap 时不触发锁重入死锁
        let io1 = FakeAudioIO()
        let t1 = io1.makeInputTap()
        let t2 = io1.makeInputTap()
        io1.finishInput()
        var c1 = 0
        for await _ in t1 { c1 += 1 }
        var c2 = 0
        for await _ in t2 { c2 += 1 }
        #expect(c1 == 0 && c2 == 0)

        // deinit 在持有多路活跃 tap 时同样安全完成且不死锁
        var t3: AsyncStream<AudioChunk>?
        do {
            let io2 = FakeAudioIO()
            t3 = io2.makeInputTap()
            _ = io2.makeInputTap()
        }
        var c3 = 0
        if let stream = t3 {
            for await _ in stream { c3 += 1 }
        }
        #expect(c3 == 0)
    }
}
