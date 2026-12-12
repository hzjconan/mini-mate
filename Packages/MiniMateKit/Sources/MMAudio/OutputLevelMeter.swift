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

    /// 011 唱歌专用口型包络：
    /// 1) 250 Hz 一阶高通抑制低频伴奏/底鼓；
    /// 2) 基于全曲有效帧分位数自适应动态范围（拉开人声吐字峰值与间隙低谷差距）；
    /// 3) 尾奏低能量段平滑归零，避免伴奏/混响拖尾导致唱完后长时间张嘴。
    public static func buildForSinging(
        samples: [Int16],
        sampleRate: Int,
        hopDuration: TimeInterval = defaultHopDuration
    ) -> OutputLevelEnvelope {
        guard !samples.isEmpty, sampleRate > 0, hopDuration.isFinite, hopDuration > 0 else {
            return .empty
        }

        let hopSamples = max(1, Int((Double(sampleRate) * hopDuration).rounded()))
        let dt = 1.0 / Double(sampleRate)
        let rc = 1.0 / (2.0 * Double.pi * 250.0)
        let hpAlpha = Float(rc / (rc + dt))

        var frameDBs: [Float] = []
        frameDBs.reserveCapacity((samples.count + hopSamples - 1) / hopSamples)

        var prevX: Float = 0
        var prevY: Float = 0
        var start = 0
        while start < samples.count {
            let end = min(start + hopSamples, samples.count)
            let count = end - start
            var sumSquares: Float = 0
            for index in start..<end {
                let x = Float(samples[index]) / 32768.0
                let y = hpAlpha * (prevY + x - prevX)
                prevX = x
                prevY = y
                sumSquares += y * y
            }
            let rms = sqrt(sumSquares / Float(count))
            let db: Float = (rms <= 1e-6) ? -120.0 : (20.0 * log10(rms))
            frameDBs.append(db)
            start = end
        }

        let activeDBs = frameDBs.filter { $0 > -55.0 }.sorted()
        guard !activeDBs.isEmpty else {
            return OutputLevelEnvelope(hopDuration: hopDuration, levels: Array(repeating: 0, count: frameDBs.count))
        }

        let p22 = activeDBs[min(activeDBs.count - 1, max(0, Int(Float(activeDBs.count - 1) * 0.22)))]
        let p94 = activeDBs[min(activeDBs.count - 1, max(0, Int(Float(activeDBs.count - 1) * 0.94)))]
        let floorDB = max(-30.0, p22)
        let ceilingDB = max(floorDB + 12.0, p94)
        let spanDB = ceilingDB - floorDB

        // 006 嘴部模型在 jawOpen ∈ (0, ~0.16) 区间处于 ω 与 O 过渡区，易露出两侧 W 嘴黑线残影；
        // 因此活跃演唱帧统一映射到 [0.24, 1.00]（小 O ↔ 大 O，jawOpen ∈ [0.19, 0.80]），杜绝半开残影。
        let smallOFloor: Float = 0.24
        let activeCutoff: Float = 0.06
        var levels: [Float] = frameDBs.map { db in
            let norm = min(1.0, max(0.0, (db - floorDB) / spanDB))
            if norm <= activeCutoff { return 0 }
            let scaled = (norm - activeCutoff) / (1.0 - activeCutoff)
            return min(1.0, smallOFloor + (1.0 - smallOFloor) * pow(scaled, 1.35))
        }

        // 句内短气口/辅音间隙（<= 0.35 s）用小 O 托底，防止唱句中途频繁 ω ↔ O 切换；
        // 仅在真正的前奏、长间奏（> 0.35 s）与尾奏切回 0（ω 闭嘴）。
        let maxBridgeFrames = max(1, Int((0.35 / hopDuration).rounded()))
        var index = 0
        while index < levels.count {
            if levels[index] == 0 {
                let gapStart = index
                while index < levels.count && levels[index] == 0 {
                    index += 1
                }
                let gapEnd = index
                let hasLeftVocal = gapStart > 0 && levels[gapStart - 1] >= smallOFloor
                let hasRightVocal = gapEnd < levels.count && levels[gapEnd] >= smallOFloor
                if hasLeftVocal && hasRightVocal && (gapEnd - gapStart) <= maxBridgeFrames {
                    for fill in gapStart..<gapEnd {
                        levels[fill] = smallOFloor
                    }
                }
            } else {
                index += 1
            }
        }

        // 尾奏压制：最后一次明显人声（>= 0.42）之后 0.12 s 直接清零（避免在 (0, 0.24) 过渡区拖尾），
        // 交给 OutputLevelSmoother 与 assistantSpeechEnded 干脆闭嘴。
        if let lastVocalIndex = levels.lastIndex(where: { $0 >= 0.42 }) {
            let holdTailFrames = max(1, Int((0.12 / hopDuration).rounded()))
            let cutStart = lastVocalIndex + holdTailFrames
            if cutStart < levels.count {
                for tailIndex in cutStart..<levels.count {
                    levels[tailIndex] = 0
                }
            }
        }

        return OutputLevelEnvelope(hopDuration: hopDuration, levels: levels)
    }

    public static func buildForSinging(
        from chunk: AudioChunk,
        hopDuration: TimeInterval = defaultHopDuration
    ) -> OutputLevelEnvelope {
        buildForSinging(samples: chunk.samples, sampleRate: chunk.sampleRate, hopDuration: hopDuration)
    }

    /// 截取 `[startTime, startTime + duration)` 区间对应的子包络，供预计算整曲包络按块入队时使用。
    public func slice(fromTime startTime: TimeInterval, duration: TimeInterval) -> OutputLevelEnvelope {
        guard !levels.isEmpty,
              startTime.isFinite, duration.isFinite, duration > 0
        else { return .empty }
        let safeStart = max(0, startTime)
        let startIndex = min(levels.count - 1, max(0, Int(floor(safeStart / hopDuration))))
        let endTime = safeStart + duration
        let endIndex = min(levels.count, max(startIndex + 1, Int(ceil(endTime / hopDuration))))
        return OutputLevelEnvelope(hopDuration: hopDuration, levels: Array(levels[startIndex..<endIndex]))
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
