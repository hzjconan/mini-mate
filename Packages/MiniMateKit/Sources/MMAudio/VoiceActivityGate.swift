import Foundation
import MMCore

/// 人声闸门实现种类。
public enum VoiceGateKind: String, CaseIterable, Codable, Sendable {
    case energy
    case speechDetector
}

/// 人声闸门可调参数（G-1 / G-2 / G-3）。
public struct VoiceGateParams: Sendable, Equatable {
    public var preRollDuration: TimeInterval
    public var openSpeechDuration: TimeInterval
    public var closeSilenceDuration: TimeInterval
    public var baseThresholdDB: Double
    public var raisedBoostDB: Double
    public var playbackBoostDB: Double
    public var minZCRFrequencyHz: Double
    public var maxZCRFrequencyHz: Double

    public init(
        preRollDuration: TimeInterval = 0.40,
        openSpeechDuration: TimeInterval = 0.12,
        closeSilenceDuration: TimeInterval = 0.80,
        baseThresholdDB: Double = -38.0,
        raisedBoostDB: Double = 6.0,
        playbackBoostDB: Double = 6.0,
        minZCRFrequencyHz: Double = 60.0,
        maxZCRFrequencyHz: Double = 4_500.0
    ) {
        self.preRollDuration = preRollDuration
        self.openSpeechDuration = openSpeechDuration
        self.closeSilenceDuration = closeSilenceDuration
        self.baseThresholdDB = baseThresholdDB
        self.raisedBoostDB = raisedBoostDB
        self.playbackBoostDB = playbackBoostDB
        self.minZCRFrequencyHz = minZCRFrequencyHz
        self.maxZCRFrequencyHz = maxZCRFrequencyHz
    }

    /// 按当前阈值档位应用 raised / playback 增益。
    public func effectiveThresholdDB(for threshold: GateThreshold) -> Double {
        switch threshold {
        case .normal:
            return baseThresholdDB
        case .raised:
            return baseThresholdDB + raisedBoostDB
        case .playback:
            return baseThresholdDB + playbackBoostDB
        }
    }
}

/// 人声闸门对单个输入音频块的决策。
public enum GateDecision: Sendable, Equatable {
    case stayClosed
    case open(preRoll: [AudioChunk])
    case forward
    case close
}

/// 本地人声闸门抽象；实现必须纯本地计算，禁止直接上传音频。
public protocol VoiceActivityGate: Sendable {
    mutating func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision
    mutating func reset()
    mutating func forceOpen()
}

public extension VoiceActivityGate {
    mutating func forceOpen() {}
}

/// 供 EnergyVoiceGate 与 SpeechDetectorGate 共用的纯逻辑定时/预缓冲状态机。
public struct VoiceGateStateMachine: Sendable {
    public var params: VoiceGateParams {
        didSet {
            if params.preRollDuration != oldValue.preRollDuration {
                preRoll = PreRollBuffer(maxDuration: params.preRollDuration)
            }
        }
    }
    public private(set) var isOpen: Bool = false

    private var preRoll: PreRollBuffer
    private var consecutiveSpeech: TimeInterval = 0
    private var trailingSilence: TimeInterval = 0

    public init(params: VoiceGateParams = VoiceGateParams()) {
        self.params = params
        self.preRoll = PreRollBuffer(maxDuration: params.preRollDuration)
    }

    public mutating func step(chunk: AudioChunk, isVoice: Bool) -> GateDecision {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else {
            return isOpen ? .forward : .stayClosed
        }

        if isOpen {
            if isVoice {
                trailingSilence = 0
                return .forward
            }

            trailingSilence += chunk.duration
            if trailingSilence + 1e-9 >= params.closeSilenceDuration {
                isOpen = false
                trailingSilence = 0
                consecutiveSpeech = 0
                preRoll.clear()
                return .close
            }
            return .forward
        }

        preRoll.append(chunk)
        if isVoice {
            consecutiveSpeech += chunk.duration
            if consecutiveSpeech + 1e-9 >= params.openSpeechDuration {
                isOpen = true
                consecutiveSpeech = 0
                trailingSilence = 0
                return .open(preRoll: preRoll.drain())
            }
        } else {
            consecutiveSpeech = 0
        }
        return .stayClosed
    }

    public mutating func reset() {
        isOpen = false
        consecutiveSpeech = 0
        trailingSilence = 0
        preRoll.clear()
    }

    /// 供 1a 声学打断后无缝进入开启态续传用户新话，随后按正常静音拖尾时长关闭。
    public mutating func forceOpen() {
        isOpen = true
        consecutiveSpeech = 0
        trailingSilence = 0
        preRoll.clear()
    }
}

/// 能量（RMS dBFS）+ 采样率无关过零率的确定性人声闸门。
public struct EnergyVoiceGate: VoiceActivityGate, Sendable {
    public var params: VoiceGateParams {
        get { stateMachine.params }
        set { stateMachine.params = newValue }
    }
    public private(set) var lastMeasuredDBFS: Double = -120.0
    public private(set) var lastEstimatedZCRHz: Double = 0.0

    private var stateMachine: VoiceGateStateMachine

    public init(params: VoiceGateParams = VoiceGateParams()) {
        self.stateMachine = VoiceGateStateMachine(params: params)
    }

    public mutating func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision {
        let measurement = Self.measureSignal(chunk)
        lastMeasuredDBFS = measurement.dbfs
        lastEstimatedZCRHz = measurement.zcrFrequencyHz

        let isVoice = measurement.dbfs >= params.effectiveThresholdDB(for: threshold)
            && measurement.zcrFrequencyHz >= params.minZCRFrequencyHz
            && measurement.zcrFrequencyHz <= params.maxZCRFrequencyHz
        return stateMachine.step(chunk: chunk, isVoice: isVoice)
    }

    public mutating func reset() {
        stateMachine.reset()
        lastMeasuredDBFS = -120.0
        lastEstimatedZCRHz = 0.0
    }

    public mutating func forceOpen() {
        stateMachine.forceOpen()
    }

    /// 计算块 RMS 电平（dBFS，静音返 -120.0）与等效过零频率（Hz）。
    public static func measureSignal(_ chunk: AudioChunk) -> (dbfs: Double, zcrFrequencyHz: Double) {
        guard !chunk.samples.isEmpty, chunk.sampleRate > 0 else {
            return (-120.0, 0.0)
        }

        var sumSquares = 0.0
        for sample in chunk.samples {
            let normalized = Double(sample) / 32768.0
            sumSquares += normalized * normalized
        }
        let rms = sqrt(sumSquares / Double(chunk.samples.count))
        let dbfs = rms <= 1e-6 ? -120.0 : 20.0 * log10(rms)

        let duration = chunk.duration
        guard duration.isFinite, duration > 0 else {
            return (dbfs, 0.0)
        }

        var crossings = 0
        var previousIsNonNegative = chunk.samples[0] >= 0
        for sample in chunk.samples.dropFirst() {
            let isNonNegative = sample >= 0
            if isNonNegative != previousIsNonNegative {
                crossings += 1
            }
            previousIsNonNegative = isNonNegative
        }
        let zcrFrequencyHz = Double(crossings) / (2.0 * duration)
        return (dbfs, zcrFrequencyHz)
    }
}
