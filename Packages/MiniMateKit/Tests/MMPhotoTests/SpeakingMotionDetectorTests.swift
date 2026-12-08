import Foundation
import MMPerception
import MMPhoto
import Testing

struct SpeakingMotionDetectorTests {
    @Test func defaultParametersAreIndependent() {
        #expect(SpeakingMotionParams.arkitDefault
            == SpeakingMotionParams(window: 0.4, minSamples: 12, minStdDev: 0.04, minPeakToPeak: 0.12))
        #expect(SpeakingMotionParams.visionDefault
            == SpeakingMotionParams(window: 0.5, minSamples: 3, minStdDev: 0.03, minPeakToPeak: 0.10))
    }

    @Test(arguments: [MouthChannel.arkit, .vision])
    func requiresAlternationAcrossEnoughSamples(_ channel: MouthChannel) {
        let count = channel == .arkit ? 12 : 3
        for stable: Float in [0, 0.8] {
            var constant = SpeakingMotionDetector()
            for index in 0..<count {
                #expect(constant.ingest(frame(channel, Double(index) * 0.02, [(0, stable)])) == false)
            }
        }
        var alternating = SpeakingMotionDetector()
        for index in 0..<count {
            let openness: Float = index.isMultiple(of: 2) ? 0.25 : 0.75
            let result = alternating.ingest(frame(channel, Double(index) * 0.02, [(0, openness)]))
            #expect(result == (index == count - 1))
        }
    }

    @Test func keepsEightHertzWindowBoundaryButPrunesExpiredSamples() {
        let params = SpeakingMotionParams(window: 0.5, minSamples: 5, minStdDev: 0.03, minPeakToPeak: 0.10)
        var detector = SpeakingMotionDetector(vision: params)
        let start = 1_080_000_000.0
        for index in 0..<5 {
            let timestamp = start + Double(index) * 0.125
            let value: Float = index == 0 ? 0.7 : 0
            #expect(detector.ingest(frame(.vision, timestamp, [(1, value)])) == (index == 4))
        }
        #expect(detector.ingest(frame(.arkit, (start + 0.5).nextUp, [])) == false)
    }

    @Test func anyFaceCanSpeakButTracksAndChannelsDoNotShareSamples() {
        var detector = SpeakingMotionDetector()
        #expect(detector.ingest(frame(.vision, 0, [(0, 0), (2, 0)])) == false)
        #expect(detector.ingest(frame(.arkit, 0.02, [(0, 0.8)])) == false)
        #expect(detector.ingest(frame(.vision, 0.1, [(0, 0), (2, 0.8)])) == false)
        #expect(detector.ingest(frame(.vision, 0.2, [(0, 0), (2, 0)])) == true)
        #expect(detector.ingest(frame(.arkit, 0.22, [(0, 0)])) == true)
        #expect(detector.ingest(frame(.vision, 0.25, [(0, 0)])) == false)
        #expect(detector.ingest(frame(.vision, 0.3, [(2, 0.8), (0, 0)])) == false)
        #expect(detector.ingest(frame(.vision, 0.4, [(2, 0), (0, 0)])) == false)
        #expect(detector.ingest(frame(.vision, 0.5, [(2, 0.8), (0, 0)])) == true)
        #expect(detector.ingest(frame(.arkit, 1.01, [])) == false)
    }

    @Test func handlesOutOfOrderDuplicateInvalidAndReset() {
        var detector = SpeakingMotionDetector()
        #expect(detector.ingest(frame(.vision, 0.2, [(2, 0), (2, 1)])) == false)
        #expect(detector.ingest(frame(.vision, 0.2, [(2, 1)])) == false)
        #expect(detector.ingest(frame(.vision, 0.1, [(2, 1)])) == false)
        #expect(detector.ingest(frame(.vision, .nan, [(2, 1)])) == false)
        #expect(detector.ingest(frame(.vision, 0.3, [(2, .nan), (2, 0.8)])) == false)
        #expect(detector.ingest(frame(.vision, 0.4, [(2, 0)])) == true)
        detector.reset()
        #expect(detector.ingest(frame(.vision, 0, [(2, 0)])) == false)
        #expect(detector.ingest(frame(.vision, 0.1, [(2, 0.8)])) == false)
        #expect(detector.ingest(frame(.vision, 0.2, [(2, 0)])) == true)
        #expect(detector.ingest(frame(.vision, 0.3, [(2, 1.2)])) == false)
    }

    @Test func requiresBothThresholdsAndAcceptsExactEquality() {
        let exact = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.25, minPeakToPeak: 0.5)
        let moreStd = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.26, minPeakToPeak: 0.5)
        let morePeak = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.25, minPeakToPeak: 0.51)
        let disabled = SpeakingMotionParams(window: 1, minSamples: 0, minStdDev: 0, minPeakToPeak: 0)
        for (parameters, expected) in [(exact, true), (moreStd, false), (morePeak, false), (disabled, false)] {
            var detector = SpeakingMotionDetector(vision: parameters)
            #expect(detector.ingest(frame(.vision, 0, [(1, 0.25)])) == false)
            #expect(detector.ingest(frame(.vision, 0.1, [(1, 0.75)])) == expected)
        }
    }

    private func frame(_ channel: MouthChannel, _ time: TimeInterval, _ faces: [(Int, Float)]) -> MouthActivityFrame {
        MouthActivityFrame(
            timestamp: time,
            channel: channel,
            faces: faces.map { FaceMouthSample(trackID: $0.0, rect: nil, openness: $0.1) }
        )
    }
}
