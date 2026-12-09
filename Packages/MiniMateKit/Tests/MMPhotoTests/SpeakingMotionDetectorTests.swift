import Foundation
import MMPerception
import MMPhoto
import Testing

struct SpeakingMotionDetectorTests {
    @Test func defaultParametersAreIndependent() {
        #expect(SpeakingMotionParams.arkitDefault
            == SpeakingMotionParams(
                window: 0.4,
                minSamples: 12,
                minStdDev: 0.04,
                minPeakToPeak: 0.12,
                minDirectionChanges: 1,
                directionEpsilon: 0.01
            ))
        #expect(SpeakingMotionParams.visionDefault
            == SpeakingMotionParams(
                window: 0.5,
                minSamples: 3,
                minStdDev: 0.15,
                minPeakToPeak: 0.35,
                minDirectionChanges: 1,
                directionEpsilon: 0.01
            ))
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
        let params = SpeakingMotionParams(window: 0.5, minSamples: 5, minStdDev: 0.03, minPeakToPeak: 0.10, minDirectionChanges: 0)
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
        let exact = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.25, minPeakToPeak: 0.5, minDirectionChanges: 0)
        let moreStd = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.26, minPeakToPeak: 0.5, minDirectionChanges: 0)
        let morePeak = SpeakingMotionParams(window: 1, minSamples: 2, minStdDev: 0.25, minPeakToPeak: 0.51, minDirectionChanges: 0)
        let disabled = SpeakingMotionParams(window: 1, minSamples: 0, minStdDev: 0, minPeakToPeak: 0)
        for (parameters, expected) in [(exact, true), (moreStd, false), (morePeak, false), (disabled, false)] {
            var detector = SpeakingMotionDetector(vision: parameters)
            #expect(detector.ingest(frame(.vision, 0, [(1, 0.25)])) == false)
            #expect(detector.ingest(frame(.vision, 0.1, [(1, 0.75)])) == expected)
        }
    }

    @Test func monotonicLargeSwingWithoutReversalIsNotSpeaking() {
        // 近似实测“笑”序列：单向闭合，std 与 peak-to-peak 均超过新阈值，但无显著方向反转。
        var monotonic = SpeakingMotionDetector()
        let closing: [Float] = [0.63, 0.57, 0.28, 0.09]
        for (index, value) in closing.enumerated() {
            #expect(monotonic.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])) == false)
        }

        // 交替开合序列仍有方向反转，判定为 speaking。
        var alternating = SpeakingMotionDetector()
        let alternation: [Float] = [0.1, 0.7, 0.1]
        var results: [Bool] = []
        for (index, value) in alternation.enumerated() {
            results.append(alternating.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])))
        }
        #expect(results == [false, false, true])
    }

    @Test func directionEpsilonIgnoresMicroJitter() {
        // 中间 -0.01 的微小回退：epsilon 0.01 下被忽略，方向合并为单一上升、无反转；
        // epsilon 0.005 下该回退构成真实反转。
        let values: [Float] = [0.1, 0.5, 0.49, 0.8]
        var ignoring = SpeakingMotionDetector(vision: SpeakingMotionParams(
            window: 1,
            minSamples: 4,
            minStdDev: 0.1,
            minPeakToPeak: 0.3,
            minDirectionChanges: 1,
            directionEpsilon: 0.01
        ))
        var sensitive = SpeakingMotionDetector(vision: SpeakingMotionParams(
            window: 1,
            minSamples: 4,
            minStdDev: 0.1,
            minPeakToPeak: 0.3,
            minDirectionChanges: 1,
            directionEpsilon: 0.005
        ))
        var ignoreResults: [Bool] = []
        var sensitiveResults: [Bool] = []
        for (index, value) in values.enumerated() {
            ignoreResults.append(ignoring.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])))
            sensitiveResults.append(sensitive.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])))
        }
        #expect(ignoreResults.last == false)
        #expect(sensitiveResults.last == true)
    }

    @Test func invalidDirectionParametersDisableChannel() {
        let invalidParameters = [
            SpeakingMotionParams(window: 1, minSamples: 3, minStdDev: 0.1, minPeakToPeak: 0.3, minDirectionChanges: -1),
            SpeakingMotionParams(window: 1, minSamples: 3, minStdDev: 0.1, minPeakToPeak: 0.3, minDirectionChanges: 1, directionEpsilon: -0.01),
            SpeakingMotionParams(window: 1, minSamples: 3, minStdDev: 0.1, minPeakToPeak: 0.3, minDirectionChanges: 1, directionEpsilon: .nan),
        ]
        for parameters in invalidParameters {
            var detector = SpeakingMotionDetector(vision: parameters)
            let alternation: [Float] = [0.1, 0.7, 0.1]
            for (index, value) in alternation.enumerated() {
                #expect(detector.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])) == false)
            }
        }
    }

    @Test func zeroMinDirectionChangesKeepsAmplitudeOnlyBehavior() {
        // minDirectionChanges 为 0 时保持原幅度判定：单调序列只靠 std / peak-to-peak 即可判定。
        var detector = SpeakingMotionDetector(vision: SpeakingMotionParams(
            window: 1,
            minSamples: 3,
            minStdDev: 0.1,
            minPeakToPeak: 0.3,
            minDirectionChanges: 0
        ))
        let closing: [Float] = [0.63, 0.57, 0.28]
        var results: [Bool] = []
        for (index, value) in closing.enumerated() {
            results.append(detector.ingest(frame(.vision, Double(index) * 0.1, [(0, value)])))
        }
        #expect(results == [false, false, true])
    }

    private func frame(_ channel: MouthChannel, _ time: TimeInterval, _ faces: [(Int, Float)]) -> MouthActivityFrame {
        MouthActivityFrame(
            timestamp: time,
            channel: channel,
            faces: faces.map { FaceMouthSample(trackID: $0.0, rect: nil, openness: $0.1) }
        )
    }
}
