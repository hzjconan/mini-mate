import Foundation

/// 预增益 PCM 音频块的离散时间包络（纯逻辑，跨平台可测）。
public struct OutputLevelEnvelope: Sendable, Equatable {
    public let hopDuration: TimeInterval
    public let levels: [Float]

    public static let defaultHopDuration: TimeInterval = 0.020
    public static let defaultNoiseFloorDB: Float = -42.0
    public static let defaultCeilingDB: Float = -10.0
    public static let empty = OutputLevelEnvelope(hopDuration: defaultHopDuration, levels: [])

    public init(hopDuration: TimeInterval = defaultHopDuration, levels: [Float]) {
        self.hopDuration = (hopDuration.isFinite && hopDuration > 0) ? hopDuration : Self.defaultHopDuration
        self.levels = levels.map { $0.isFinite ? min(1, max(0, $0)) : 0 }
    }

    public var isEmpty: Bool { levels.isEmpty }
    public var trailingLevel: Float { levels.last ?? 0 }

    /// 从 16-bit 单声道 PCM 样本构建预增益对数口型电平包络（每窗映射到 [0, 1]）。
    public static func build(
        samples: [Int16],
        sampleRate: Int,
        hopDuration: TimeInterval = defaultHopDuration,
        noiseFloorDB: Float = defaultNoiseFloorDB,
        ceilingDB: Float = defaultCeilingDB
    ) -> OutputLevelEnvelope {
        guard !samples.isEmpty, sampleRate > 0, hopDuration.isFinite, hopDuration > 0 else {
            return .empty
        }

        let safeNoiseFloor = noiseFloorDB.isFinite ? noiseFloorDB : defaultNoiseFloorDB
        let safeCeiling = (ceilingDB.isFinite && ceilingDB > safeNoiseFloor) ? ceilingDB : (safeNoiseFloor + 32.0)
        let spanDB = safeCeiling - safeNoiseFloor
        let hopSamples = max(1, Int((Double(sampleRate) * hopDuration).rounded()))

        var levels: [Float] = []
        levels.reserveCapacity((samples.count + hopSamples - 1) / hopSamples)

        var start = 0
        while start < samples.count {
            let end = min(start + hopSamples, samples.count)
            let count = end - start
            var sumSquares: Float = 0
            for index in start..<end {
                let norm = Float(samples[index]) / 32768.0
                sumSquares += norm * norm
            }
            let rms = sqrt(sumSquares / Float(count))
            let level: Float
            if rms <= 1e-6 {
                level = 0
            } else {
                let db = 20.0 * log10(rms)
                level = min(1, max(0, (db - safeNoiseFloor) / spanDB))
            }
            levels.append(level)
            start = end
        }

        return OutputLevelEnvelope(hopDuration: hopDuration, levels: levels)
    }

    public static func build(
        from chunk: AudioChunk,
        hopDuration: TimeInterval = defaultHopDuration,
        noiseFloorDB: Float = defaultNoiseFloorDB,
        ceilingDB: Float = defaultCeilingDB
    ) -> OutputLevelEnvelope {
        build(
            samples: chunk.samples,
            sampleRate: chunk.sampleRate,
            hopDuration: hopDuration,
            noiseFloorDB: noiseFloorDB,
            ceilingDB: ceilingDB
        )
    }

    /// 返回偏移时刻 `offset`（秒）对应的包络电平；越界夹紧至首/尾窗，空包络或非有限值返回 0。
    public func level(atOffset offset: TimeInterval) -> Float {
        guard !levels.isEmpty, offset.isFinite else { return 0 }
        if offset <= 0 {
            return levels[0]
        }
        let maxOffset = Double(levels.count) * hopDuration
        if offset >= maxOffset {
            return levels[levels.count - 1]
        }
        let index = min(levels.count - 1, max(0, Int(floor(offset / hopDuration))))
        return levels[index]
    }
}

/// 非对称快起、短停顿小口托底与柔落口型电平滤波器（40 Hz 下覆盖 100–350 ms 字间停顿防 ω ↔ O 硬切）。
public struct OutputLevelSmoother: Sendable, Equatable {
    public static let defaultSampleInterval: TimeInterval = 0.025
    public static let defaultHoldDuration: TimeInterval = 0.350

    public let attackAlpha: Float
    public let releaseAlpha: Float
    public let zeroSnapThreshold: Float
    public let holdFloor: Float
    public private(set) var holdFrames: Int
    public private(set) var current: Float = 0
    private var remainingHoldFrames: Int = 0

    /// 将停顿保持时长（秒）换算为对应采样帧数；非有限值或 `<= 0` 返回 `0`。
    public static func holdFrames(
        forDurationSeconds seconds: TimeInterval,
        sampleInterval: TimeInterval = defaultSampleInterval
    ) -> Int {
        guard seconds.isFinite, seconds > 0, sampleInterval.isFinite, sampleInterval > 0 else {
            return 0
        }
        let ratio = seconds / sampleInterval
        guard ratio.isFinite, ratio > 0 else { return 0 }
        let capped = min(ratio, Double(Int.max / 2))
        return max(0, Int(capped.rounded()))
    }

    public init(
        attackAlpha: Float = 0.65,
        releaseAlpha: Float = 0.30,
        zeroSnapThreshold: Float = 0.02,
        holdFloor: Float = 0.16,
        holdFrames: Int = 14
    ) {
        self.attackAlpha = attackAlpha.isFinite ? min(1, max(0, attackAlpha)) : 0.65
        self.releaseAlpha = releaseAlpha.isFinite ? min(1, max(0, releaseAlpha)) : 0.30
        self.zeroSnapThreshold = zeroSnapThreshold.isFinite ? min(1, max(0, zeroSnapThreshold)) : 0.02
        self.holdFloor = holdFloor.isFinite ? min(1, max(0, holdFloor)) : 0.16
        self.holdFrames = max(0, holdFrames)
    }

    /// 运行时热更新保持帧数，不重置当前输出电平 `current`。
    public mutating func setHoldFrames(_ frames: Int) {
        holdFrames = max(0, frames)
        remainingHoldFrames = min(remainingHoldFrames, holdFrames)
    }

    public mutating func process(_ target: Float) -> Float {
        let clamped = target.isFinite ? min(1, max(0, target)) : 0
        let alpha = (clamped >= current) ? attackAlpha : releaseAlpha
        var next = current + (clamped - current) * alpha

        let holdEnabled = holdFrames > 0 && holdFloor > 0
        var holdingActive = false
        if holdEnabled {
            if clamped >= holdFloor {
                if next >= holdFloor {
                    remainingHoldFrames = holdFrames
                }
            } else if remainingHoldFrames > 0 {
                remainingHoldFrames -= 1
                next = max(next, min(holdFloor, current))
                holdingActive = true
            }
        }

        if clamped == 0 && !holdingActive && next < zeroSnapThreshold {
            next = 0
        }
        current = next
        return current
    }

    public mutating func reset() {
        current = 0
        remainingHoldFrames = 0
    }
}
