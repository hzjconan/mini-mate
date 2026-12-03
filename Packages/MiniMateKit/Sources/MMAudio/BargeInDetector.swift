import Foundation
import MMCore

/// 播放期 1a 打断检测的触发来源（contracts/audio-gating.md B-3）。
public enum BargeInSource: String, Codable, Sendable, Equatable {
    case localVoice
    case serverEvent
}

/// 播放期 1a 打断检测单步决策。
public enum BargeInDecision: Sendable, Equatable {
    case none
    case triggered(source: BargeInSource)
}

/// 003 US4 打断与端侧停口令可调参数。
public struct BargeInParams: Sendable, Equatable {
    /// 允许打断所需的最小剩余待播时长（秒，默认 2.0；<= 0 表示关闭保护）。
    public var minRemainingPlaybackDuration: TimeInterval
    /// 1a 播放期间判定打断所需连续人声时长（秒，B-2 默认 0.25）。
    public var consecutiveSpeechDuration: TimeInterval
    /// 视线从“注视”离开后的宽限时长（秒，默认 1.0，防瞬时眨眼/扫视）。
    public var gazeGraceDuration: TimeInterval
    /// 1b 停口令命中停播后的尾音抑制时长（秒，默认 0.8）。
    public var postStopPhraseSuppressionDuration: TimeInterval
    /// 待合成文本语速估算系数（秒/可播字符，默认 0.22 ≈ 4.5 字/秒）。
    public var estimatedSecondsPerCharacter: TimeInterval
    /// 1b 端侧停口令词表（默认 18 条中文停口令）。
    public var stopPhrases: [String]

    public init(
        minRemainingPlaybackDuration: TimeInterval = 2.0,
        consecutiveSpeechDuration: TimeInterval = 0.25,
        gazeGraceDuration: TimeInterval = 1.0,
        postStopPhraseSuppressionDuration: TimeInterval = 0.8,
        estimatedSecondsPerCharacter: TimeInterval = 0.22,
        stopPhrases: [String] = StopPhraseMatcher.defaultStopPhrases
    ) {
        self.minRemainingPlaybackDuration = minRemainingPlaybackDuration
        self.consecutiveSpeechDuration = consecutiveSpeechDuration
        self.gazeGraceDuration = gazeGraceDuration
        self.postStopPhraseSuppressionDuration = postStopPhraseSuppressionDuration
        self.estimatedSecondsPerCharacter = estimatedSecondsPerCharacter
        self.stopPhrases = stopPhrases
    }
}

/// 纯逻辑注视宽限追踪器（支持 1.0 s 宽限与无摄像头传感器回退）。
public struct BargeInGazeTracker: Sendable, Equatable {
    public let fallbackWhenUnavailable: Bool
    public private(set) var rawIsLooking: Bool?
    public private(set) var lastLookingAt: TimeInterval?

    public init(fallbackWhenUnavailable: Bool = true) {
        self.fallbackWhenUnavailable = fallbackWhenUnavailable
    }

    public mutating func update(isLooking: Bool?, at now: TimeInterval) {
        guard let isLooking else {
            rawIsLooking = nil
            lastLookingAt = nil
            return
        }
        if isLooking {
            rawIsLooking = true
            if now.isFinite {
                lastLookingAt = now
            }
        } else {
            if rawIsLooking == true, now.isFinite {
                lastLookingAt = now
            }
            rawIsLooking = false
        }
    }

    /// 返回在 `now` 时刻是否视作正在注视小瓜；`rawIsLooking == nil` 时返回 `fallbackWhenUnavailable`。
    public func isEffectivelyLooking(at now: TimeInterval, graceDuration: TimeInterval) -> Bool {
        guard let rawIsLooking else {
            return fallbackWhenUnavailable
        }
        if rawIsLooking {
            return true
        }
        guard now.isFinite, graceDuration.isFinite, let lastLookingAt, lastLookingAt.isFinite else {
            return false
        }
        let safeGrace = max(0, graceDuration)
        let elapsed = max(0, now - lastLookingAt)
        return elapsed <= safeGrace + 1e-9
    }

    public mutating func reset() {
        rawIsLooking = nil
        lastLookingAt = nil
    }
}

/// 播放期纯逻辑声学/服务端双源打断检测器（contracts/audio-gating.md B-1–B-3）。
public struct BargeInDetector: Sendable, Equatable {
    public var consecutiveSpeechDuration: TimeInterval
    public private(set) var accumulatedSpeechDuration: TimeInterval = 0
    public private(set) var hasTriggeredForCurrentPlayback: Bool = false

    public init(consecutiveSpeechDuration: TimeInterval = 0.25) {
        self.consecutiveSpeechDuration = consecutiveSpeechDuration
    }

    /// B-1 / B-2：仅 `isPlaying == true` 时累积人声；复用 `EnergyVoiceGate.measureSignal` 与 `.playback` 门槛 + ZCR 区间。
    public mutating func process(
        _ chunk: AudioChunk,
        isPlaying: Bool,
        voiceGateParams: VoiceGateParams
    ) -> BargeInDecision {
        guard isPlaying else {
            reset()
            return .none
        }
        guard !hasTriggeredForCurrentPlayback else {
            return .none
        }
        guard !chunk.samples.isEmpty,
              chunk.sampleRate > 0,
              chunk.duration.isFinite,
              chunk.duration > 0
        else {
            return .none
        }

        let measurement = EnergyVoiceGate.measureSignal(chunk)
        let isVoice = measurement.dbfs >= voiceGateParams.effectiveThresholdDB(for: .playback)
            && measurement.zcrFrequencyHz >= voiceGateParams.minZCRFrequencyHz
            && measurement.zcrFrequencyHz <= voiceGateParams.maxZCRFrequencyHz

        if isVoice {
            accumulatedSpeechDuration += chunk.duration
            let required = consecutiveSpeechDuration.isFinite ? max(0, consecutiveSpeechDuration) : 0.25
            if accumulatedSpeechDuration + 1e-9 >= required {
                hasTriggeredForCurrentPlayback = true
                return .triggered(source: .localVoice)
            }
        } else {
            accumulatedSpeechDuration = 0
        }
        return .none
    }

    /// B-3：服务端 `speechStarted` 在播放期间先到即触发；同一播放期仅触发一次。
    public mutating func processServerSpeechStarted(isPlaying: Bool) -> BargeInDecision {
        guard isPlaying else {
            reset()
            return .none
        }
        guard !hasTriggeredForCurrentPlayback else {
            return .none
        }
        hasTriggeredForCurrentPlayback = true
        return .triggered(source: .serverEvent)
    }

    public mutating func reset() {
        accumulatedSpeechDuration = 0
        hasTriggeredForCurrentPlayback = false
    }
}
