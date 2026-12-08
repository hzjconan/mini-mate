import Foundation
import MMCore

/// 单轮关键时间点与分段耗时；全部纯逻辑、确定性计算。
public struct TurnMetrics: Sendable, Equatable {
    public static let feedbackMetricKey = "M_feedback"
    public static let answerMetricKey = "M_answer"
    public static let bargeInMetricKey = "M_bargein"
    public static let endpointMetricKey = "turn_endpoint"
    public static let manualCommitMetricKey = "turn_manual_commit"
    public static let firstTextMetricKey = "turn_first_text"
    public static let firstSentenceMetricKey = "turn_first_sentence"
    public static let ttsFirstChunkMetricKey = "turn_tts_first_chunk"
    public static let presetPlayMetricKey = "preset_play"
    public static let fillerHandoffMetricKey = "turn_filler_handoff"

    public let turnID: UUID
    public var estimatedSpeechEndAt: TimeInterval?
    public var userStoppedAt: TimeInterval?
    public var thinkingShownAt: TimeInterval?
    public var manualCommitStartedAt: TimeInterval?
    public var manualCommitFinishedAt: TimeInterval?
    public var serverSpeechEndAt: TimeInterval?
    public var firstTextAt: TimeInterval?
    public var firstSentenceAt: TimeInterval?
    public var firstAudioChunkAt: TimeInterval?
    public var firstAudioPlayedAt: TimeInterval?
    public var bargeInDetectedAt: TimeInterval?
    public var playbackStoppedAt: TimeInterval?
    public var fillerTriggeredAt: TimeInterval?
    public var fillerEndedAt: TimeInterval?
    public var substantialAnswerStartedAt: TimeInterval?
    public var driverID: String
    public var isPeakHour: Bool

    public init(turnID: UUID, driverID: String = "", isPeakHour: Bool = false) {
        self.turnID = turnID
        self.driverID = driverID
        self.isPeakHour = isPeakHour
    }

    public var mFeedback: TimeInterval? {
        duration(from: userStoppedAt, to: thinkingShownAt)
    }

    public var mAnswer: TimeInterval? {
        duration(from: estimatedSpeechEndAt ?? userStoppedAt, to: firstAudioPlayedAt)
    }

    public var endpointLatency: TimeInterval? {
        duration(from: estimatedSpeechEndAt, to: userStoppedAt)
    }

    public var manualCommitLatency: TimeInterval? {
        duration(from: manualCommitStartedAt, to: manualCommitFinishedAt)
    }

    public var firstTextLatency: TimeInterval? {
        duration(from: manualCommitStartedAt ?? serverSpeechEndAt ?? userStoppedAt, to: firstTextAt)
    }

    public var firstSentenceLatency: TimeInterval? {
        duration(from: firstTextAt, to: firstSentenceAt)
    }

    public var ttsFirstChunkLatency: TimeInterval? {
        duration(from: firstSentenceAt, to: firstAudioChunkAt)
    }

    public var mBargeIn: TimeInterval? {
        duration(from: bargeInDetectedAt, to: playbackStoppedAt)
    }

    public var fillerHandoffLatency: TimeInterval? {
        guard let fillerEndedAt,
              let substantialAnswerStartedAt,
              let firstSentenceAt,
              firstSentenceAt <= fillerEndedAt
        else { return nil }
        return duration(from: fillerEndedAt, to: substantialAnswerStartedAt)
    }

    /// 仅记录非 nil 且非负的有限耗时；`includeFeedback: false` 供 App 避免与 FeedbackLatencyTracker 重复记录。
    public func record(into recorder: inout LatencyRecorder, includeFeedback: Bool = true) {
        if includeFeedback, let value = valid(mFeedback) {
            recorder.record(value, metric: Self.feedbackMetricKey)
        }
        if let value = valid(mAnswer) {
            recorder.record(value, metric: Self.answerMetricKey)
        }
        if let value = valid(endpointLatency) {
            recorder.record(value, metric: Self.endpointMetricKey)
        }
        if let value = valid(manualCommitLatency) {
            recorder.record(value, metric: Self.manualCommitMetricKey)
        }
        if let value = valid(firstTextLatency) {
            recorder.record(value, metric: Self.firstTextMetricKey)
        }
        if let value = valid(firstSentenceLatency) {
            recorder.record(value, metric: Self.firstSentenceMetricKey)
        }
        if let value = valid(ttsFirstChunkLatency) {
            recorder.record(value, metric: Self.ttsFirstChunkMetricKey)
        }
        if let value = valid(mBargeIn) {
            recorder.record(value, metric: Self.bargeInMetricKey)
        }
        if let value = valid(fillerHandoffLatency) {
            recorder.record(value, metric: Self.fillerHandoffMetricKey)
        }
    }

    /// 本地时间晚间高峰 20:00–22:00（含 20:00，不含 22:00）。
    public static func isPeakHour(for date: Date, calendar: Calendar = .current) -> Bool {
        let hour = calendar.component(.hour, from: date)
        return hour >= 20 && hour < 22
    }

    private func duration(from start: TimeInterval?, to end: TimeInterval?) -> TimeInterval? {
        guard let start, let end, start.isFinite, end.isFinite else { return nil }
        let delta = end - start
        guard delta.isFinite, delta >= 0 else { return nil }
        return delta
    }

    private func valid(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value.isFinite, value >= 0 else { return nil }
        return value
    }
}
