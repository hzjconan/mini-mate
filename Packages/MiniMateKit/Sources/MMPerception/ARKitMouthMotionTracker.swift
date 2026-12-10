import Foundation

/// 基于 ARKit `jawOpen` / `mouthClose` 原始系数的轻量级说话口型运动检测器。
/// 仅在用户正对屏幕且 ARKit 人脸追踪活跃时产出 `Bool`；未注视、无追踪或无 ARKit 系数时返回 `nil`，
/// 让上游回退纯声学闸门，不产生任何 Vision 计算开销。
public struct ARKitMouthMotionTracker: Sendable, Equatable {
    private struct Sample: Sendable, Equatable {
        let timestamp: TimeInterval
        let openness: Double
    }

    public let window: TimeInterval
    public let minSamples: Int
    public let minPeakToPeak: Double
    public let minStdDev: Double

    private var samples: [Sample] = []
    private var lastTimestamp: TimeInterval?

    public init(
        window: TimeInterval = 0.40,
        minSamples: Int = 4,
        minPeakToPeak: Double = 0.07,
        minStdDev: Double = 0.022
    ) {
        self.window = window
        self.minSamples = minSamples
        self.minPeakToPeak = minPeakToPeak
        self.minStdDev = minStdDev
    }

    /// 喂入单帧感知特征：
    /// - 返回 `nil`：未追踪、未注视或缺少 ARKit `jawOpen` 系数（调用方应回退纯声学闸门）
    /// - 返回 `true`：窗口内检测到明显说话口型起伏
    /// - 返回 `false`：注视且追踪正常，但口型静止或微弱抖动
    public mutating func ingest(_ features: PerceptionFeatures) -> Bool? {
        guard features.isFaceTracked,
              features.isLookingAtScreen,
              let jawOpen = features.rawBlendShapes["jawOpen"],
              jawOpen.isFinite
        else {
            reset()
            return nil
        }
        let rawClose = features.rawBlendShapes["mouthClose"] ?? 0
        let mouthClose = rawClose.isFinite ? rawClose : 0
        let openness = min(max(jawOpen - mouthClose, 0), 1)
        return ingest(openness: openness, at: features.timestamp)
    }

    public mutating func ingest(openness: Float, at timestamp: TimeInterval) -> Bool {
        guard timestamp.isFinite, openness.isFinite else { return isMouthMoving }
        if let lastTimestamp, timestamp < lastTimestamp {
            reset()
        }
        lastTimestamp = timestamp
        let clamped = Double(min(max(openness, 0), 1))
        samples.append(Sample(timestamp: timestamp, openness: clamped))
        let cutoff = timestamp - window
        samples.removeAll { $0.timestamp < cutoff }
        return isMouthMoving
    }

    public mutating func reset() {
        samples.removeAll(keepingCapacity: true)
        lastTimestamp = nil
    }

    private var isMouthMoving: Bool {
        guard samples.count >= max(minSamples, 1) else { return false }
        var minimum = Double.infinity
        var maximum = -Double.infinity
        var total = 0.0
        for sample in samples {
            minimum = min(minimum, sample.openness)
            maximum = max(maximum, sample.openness)
            total += sample.openness
        }
        let tolerance = 1e-8
        guard maximum - minimum + tolerance >= minPeakToPeak else { return false }
        let count = Double(samples.count)
        let mean = total / count
        let variance = samples.reduce(0.0) { partial, sample in
            let diff = sample.openness - mean
            return partial + diff * diff
        } / count
        return variance.squareRoot() + tolerance >= minStdDev
    }
}
