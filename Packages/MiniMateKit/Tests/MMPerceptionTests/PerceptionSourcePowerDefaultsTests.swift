import Foundation
import os
import Testing
import MMCore
import MMPerception

private final class RecordingPerceptionSource: PerceptionSource, @unchecked Sendable {
    private let recordedRates = OSAllocatedUnfairLock(initialState: [Double]())

    var features: AsyncStream<PerceptionFeatures> {
        AsyncStream { $0.finish() }
    }

    func start() async throws {}
    func stop() {}

    func setGestureRate(_ hz: Double) {
        recordedRates.withLock { $0.append(hz) }
    }

    var gestureRateHistory: [Double] {
        recordedRates.withLock { $0 }
    }
}

struct PerceptionSourcePowerDefaultsTests {
    @Test func defaultImplementationsForwardGestureRatesAndIgnoreFaceTrackingRate() {
        let stub = RecordingPerceptionSource()
        stub.setGestureRates(ceilingHz: 7, scoutHz: 2)
        #expect(stub.gestureRateHistory == [7])

        stub.setFaceTrackingRate(.reduced)
        stub.setFaceTrackingRate(.full)
        #expect(stub.gestureRateHistory == [7])
    }

    @Test func scriptedPerceptionSourceInheritsDefaultPowerMethodsSafely() {
        let source = ScriptedPerceptionSource(frames: [])
        source.setGestureRates(ceilingHz: 7, scoutHz: 2)
        source.setFaceTrackingRate(.reduced)
        source.setFaceTrackingRate(.full)
    }
}
