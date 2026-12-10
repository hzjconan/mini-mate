import Foundation
import MMPerception
import Testing

@Suite("ARKitMouthMotionTracker")
struct ARKitMouthMotionTrackerTests {

    private func makeFeatures(
        timestamp: TimeInterval,
        isFaceTracked: Bool = true,
        isLookingAtScreen: Bool = true,
        jawOpen: Float? = 0,
        mouthClose: Float? = 0
    ) -> PerceptionFeatures {
        var shapes: [String: Float] = [:]
        if let jawOpen { shapes["jawOpen"] = jawOpen }
        if let mouthClose { shapes["mouthClose"] = mouthClose }
        return PerceptionFeatures(
            timestamp: timestamp,
            isFaceTracked: isFaceTracked,
            rawBlendShapes: shapes,
            isLookingAtScreen: isLookingAtScreen
        )
    }

    @Test("静止闭嘴或微弱抖动返回 false")
    func staticClosedMouthReturnsFalse() {
        var tracker = ARKitMouthMotionTracker()
        let values: [Float] = [0.01, 0.015, 0.012, 0.018, 0.014, 0.016]
        var last: Bool?
        for (idx, jaw) in values.enumerated() {
            last = tracker.ingest(makeFeatures(timestamp: Double(idx) * 0.05, jawOpen: jaw, mouthClose: 0))
        }
        #expect(last == false)
    }

    @Test("微笑但下颌与闭唇抵消（mouthClose 抵消 jawOpen）返回 false")
    func smileWithClosedLipsReturnsFalse() {
        var tracker = ARKitMouthMotionTracker()
        let pairs: [(Float, Float)] = [
            (0.05, 0.05), (0.14, 0.13), (0.20, 0.19), (0.12, 0.12), (0.18, 0.17), (0.06, 0.06),
        ]
        var last: Bool?
        for (idx, pair) in pairs.enumerated() {
            last = tracker.ingest(
                makeFeatures(timestamp: Double(idx) * 0.05, jawOpen: pair.0, mouthClose: pair.1)
            )
        }
        #expect(last == false)
    }

    @Test("说话口型明显起伏返回 true，停止张合超过窗口后回到 false")
    func speakingOscillationReturnsTrueThenDecaysToFalse() {
        var tracker = ARKitMouthMotionTracker()
        let speaking: [Float] = [0.02, 0.18, 0.05, 0.24, 0.04, 0.20]
        var last: Bool?
        for (idx, jaw) in speaking.enumerated() {
            last = tracker.ingest(makeFeatures(timestamp: Double(idx) * 0.05, jawOpen: jaw, mouthClose: 0.01))
        }
        #expect(last == true)

        // 超过 0.40s 窗口后持续闭嘴，应回落为 false
        for idx in 0..<6 {
            let t = 0.80 + Double(idx) * 0.05
            last = tracker.ingest(makeFeatures(timestamp: t, jawOpen: 0.01, mouthClose: 0.01))
        }
        #expect(last == false)
    }

    @Test("未注视、未追踪或缺失 jawOpen 返回 nil 并清空历史窗口")
    func notLookingOrUntrackedOrMissingBlendShapeReturnsNilAndResets() {
        var tracker = ARKitMouthMotionTracker()
        let speaking: [Float] = [0.02, 0.22, 0.04, 0.25]
        for (idx, jaw) in speaking.enumerated() {
            _ = tracker.ingest(makeFeatures(timestamp: Double(idx) * 0.05, jawOpen: jaw))
        }

        // 未注视 -> nil 且重置
        #expect(tracker.ingest(makeFeatures(timestamp: 0.25, isLookingAtScreen: false, jawOpen: 0.20)) == nil)
        // 立刻重新注视但只有 1 帧样本（< minSamples=4），说明历史已清空，不会残留 true
        #expect(tracker.ingest(makeFeatures(timestamp: 0.28, isLookingAtScreen: true, jawOpen: 0.02)) == false)

        // 未追踪 -> nil
        #expect(tracker.ingest(makeFeatures(timestamp: 0.30, isFaceTracked: false, jawOpen: 0.20)) == nil)

        // 缺失 jawOpen（如 Vision 降级源）-> nil
        #expect(tracker.ingest(makeFeatures(timestamp: 0.35, jawOpen: nil)) == nil)
    }
}
