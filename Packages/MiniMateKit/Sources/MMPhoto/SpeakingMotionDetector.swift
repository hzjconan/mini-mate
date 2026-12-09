import Foundation
import MMPerception

public struct SpeakingMotionParams: Sendable, Equatable {
    public let window: TimeInterval
    public let minSamples: Int
    public let minStdDev: Double
    public let minPeakToPeak: Double
    /// 窗口内要求的显著方向变化（reversal）次数下限；0 表示不做方向变化要求。
    public let minDirectionChanges: Int
    /// 小于等于该幅度的相邻样本变化视为抖动，不计方向。
    public let directionEpsilon: Double

    public init(
        window: TimeInterval,
        minSamples: Int,
        minStdDev: Double,
        minPeakToPeak: Double,
        minDirectionChanges: Int = 0,
        directionEpsilon: Double = 0.01
    ) {
        self.window = window
        self.minSamples = minSamples
        self.minStdDev = minStdDev
        self.minPeakToPeak = minPeakToPeak
        self.minDirectionChanges = minDirectionChanges
        self.directionEpsilon = directionEpsilon
    }

    public static let arkitDefault = Self(
        window: 0.4,
        minSamples: 12,
        minStdDev: 0.04,
        minPeakToPeak: 0.12,
        minDirectionChanges: 1,
        directionEpsilon: 0.01
    )
    public static let visionDefault = Self(
        window: 0.5,
        minSamples: 3,
        minStdDev: 0.15,
        minPeakToPeak: 0.35,
        minDirectionChanges: 1,
        directionEpsilon: 0.01
    )

    fileprivate var isValid: Bool {
        window.isFinite && window > 0 && minSamples > 0
            && minStdDev.isFinite && minStdDev >= 0
            && minPeakToPeak.isFinite && minPeakToPeak >= 0
            && minDirectionChanges >= 0
            && directionEpsilon.isFinite && directionEpsilon >= 0
    }
}

/// 显著方向变化次数：忽略幅度不超过 epsilon 的抖动，连续同向合并后统计相邻符号反转。
/// 纯函数、确定性，无 clock / network。
private func significantDirectionChanges(opennesses: [Double], epsilon: Double) -> Int {
    var mergedDirectionCount = 0
    var lastSign = 0
    for index in 1..<opennesses.count {
        let delta = opennesses[index] - opennesses[index - 1]
        guard abs(delta) > epsilon else { continue }
        let sign = delta > 0 ? 1 : -1
        if sign != lastSign {
            mergedDirectionCount += 1
            lastSign = sign
        }
    }
    // 合并后方向序列严格交替，反转次数即方向段数减一。
    return max(0, mergedDirectionCount - 1)
}

public struct SpeakingMotionDetector: Sendable {
    private struct Sample: Sendable {
        let timestamp: TimeInterval
        let openness: Double
    }

    private struct ChannelState: Sendable {
        let params: SpeakingMotionParams
        var lastTimestamp: TimeInterval?
        var tracks: [Int: [Sample]] = [:]

        mutating func ingest(_ frame: MouthActivityFrame) -> Bool {
            guard frame.timestamp.isFinite,
                  lastTimestamp.map({ frame.timestamp > $0 }) ?? true else { return false }
            lastTimestamp = frame.timestamp
            guard params.isValid else { return true }

            var present: [Int: [Sample]] = [:]
            for face in frame.faces {
                guard face.openness.isFinite, (0...1).contains(face.openness),
                      present[face.trackID] == nil else { continue }
                var samples = tracks.removeValue(forKey: face.trackID) ?? []
                samples.append(Sample(timestamp: frame.timestamp, openness: Double(face.openness)))
                present[face.trackID] = samples
            }
            tracks = present
            return true
        }

        mutating func prune(relativeTo timestamp: TimeInterval) {
            let cutoff = timestamp - params.window
            let ids = Array(tracks.keys)
            for id in ids {
                tracks[id]?.removeAll(where: { $0.timestamp < cutoff })
                if tracks[id]?.isEmpty == true {
                    tracks.removeValue(forKey: id)
                }
            }
        }

        var hasSpeakingFace: Bool {
            tracks.values.contains { samples in
                guard samples.count >= params.minSamples else { return false }

                var minimum = Double.infinity
                var maximum = -Double.infinity
                var total = 0.0
                for sample in samples {
                    minimum = min(minimum, sample.openness)
                    maximum = max(maximum, sample.openness)
                    total += sample.openness
                }
                // Float samples are promoted to Double; allow rounding at the thresholds.
                let tolerance = 1e-8
                guard maximum - minimum + tolerance >= params.minPeakToPeak else { return false }
                let count = Double(samples.count)
                let mean = total / count
                let squaredError = samples.reduce(0.0) { sum, sample in
                    let difference = sample.openness - mean
                    return sum + difference * difference
                }
                guard (squaredError / count).squareRoot() + tolerance >= params.minStdDev else { return false }
                guard params.minDirectionChanges > 0 else { return true }
                return significantDirectionChanges(
                    opennesses: samples.map(\.openness),
                    epsilon: params.directionEpsilon
                ) >= params.minDirectionChanges
            }
        }
    }

    private var arkit: ChannelState
    private var vision: ChannelState
    private var latestTimestamp: TimeInterval?
    private var anyoneSpeaking = false

    public init(arkit: SpeakingMotionParams = .arkitDefault, vision: SpeakingMotionParams = .visionDefault) {
        self.arkit = ChannelState(params: arkit)
        self.vision = ChannelState(params: vision)
    }

    public mutating func ingest(_ frame: MouthActivityFrame) -> Bool {
        let accepted = switch frame.channel {
        case .arkit: arkit.ingest(frame)
        case .vision: vision.ingest(frame)
        }
        guard accepted else { return anyoneSpeaking }

        // Read both channels against the same latest frame time so a stalled channel cannot stay active.
        let timestamp = max(latestTimestamp ?? frame.timestamp, frame.timestamp)
        latestTimestamp = timestamp
        arkit.prune(relativeTo: timestamp)
        vision.prune(relativeTo: timestamp)
        anyoneSpeaking = arkit.hasSpeakingFace || vision.hasSpeakingFace
        return anyoneSpeaking
    }

    public mutating func reset() {
        self = Self(arkit: arkit.params, vision: vision.params)
    }
}
