import Foundation
import Testing
@testable import MMConversation
import MMCore

@Suite("TurnMetrics 与 TurnCoordinator 确定性测试")
struct TurnMetricsTests {

    @Test("完整单轮时间点精确计算并写入 LatencyRecorder，includeFeedback=false 跳过 M_feedback")
    func completeMetricsAndRecorder() {
        let turnID = UUID()
        var metrics = TurnMetrics(turnID: turnID, driverID: "driver", isPeakHour: true)
        metrics.userStoppedAt = 100.0
        metrics.thinkingShownAt = 100.08
        metrics.serverSpeechEndAt = 100.20
        metrics.firstTextAt = 100.45
        metrics.firstSentenceAt = 100.60
        metrics.firstAudioChunkAt = 100.90
        metrics.firstAudioPlayedAt = 101.00
        metrics.bargeInDetectedAt = 101.20
        metrics.playbackStoppedAt = 101.35

        #expect(abs((metrics.mFeedback ?? -1) - 0.08) < 1e-9)
        #expect(abs((metrics.mAnswer ?? -1) - 1.0) < 1e-9)
        #expect(abs((metrics.endpointLatency ?? -1) - 0.2) < 1e-9)
        #expect(abs((metrics.firstTextLatency ?? -1) - 0.25) < 1e-9)
        #expect(abs((metrics.firstSentenceLatency ?? -1) - 0.15) < 1e-9)
        #expect(abs((metrics.ttsFirstChunkLatency ?? -1) - 0.3) < 1e-9)
        #expect(abs((metrics.mBargeIn ?? -1) - 0.15) < 1e-9)

        var recorder = LatencyRecorder()
        metrics.record(into: &recorder)
        #expect(recorder.count(for: TurnMetrics.feedbackMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.answerMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.endpointMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.firstTextMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.firstSentenceMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.ttsFirstChunkMetricKey) == 1)
        #expect(recorder.count(for: TurnMetrics.bargeInMetricKey) == 1)
        #expect(abs((recorder.p50(for: TurnMetrics.feedbackMetricKey) ?? -1) - 0.08) < 1e-9)
        #expect(abs((recorder.p90(for: TurnMetrics.answerMetricKey) ?? -1) - 1.0) < 1e-9)
        let csv = recorder.csv()
        #expect(csv.contains("M_feedback,80.0,80.0,1"))
        #expect(csv.contains("M_answer,1000.0,1000.0,1"))
        #expect(csv.contains("turn_tts_first_chunk,300.0,300.0,1"))

        var noFeedbackRecorder = LatencyRecorder()
        metrics.record(into: &noFeedbackRecorder, includeFeedback: false)
        #expect(noFeedbackRecorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        #expect(noFeedbackRecorder.count(for: TurnMetrics.answerMetricKey) == 1)
    }

    @Test("缺失字段与逆序时间戳返回 nil 且不会写入负值/NaN；高峰边界精确")
    func invalidTimestampsAndPeakHourBoundaries() {
        var metrics = TurnMetrics(turnID: UUID())
        metrics.userStoppedAt = 100.0
        metrics.thinkingShownAt = 99.0
        metrics.serverSpeechEndAt = 99.5
        metrics.firstTextAt = .nan
        metrics.firstSentenceAt = 98.0
        metrics.firstAudioChunkAt = 97.0
        metrics.firstAudioPlayedAt = 96.0
        metrics.bargeInDetectedAt = 101.0
        metrics.playbackStoppedAt = 100.0

        #expect(metrics.mFeedback == nil)
        #expect(metrics.mAnswer == nil)
        #expect(metrics.endpointLatency == nil)
        #expect(metrics.firstTextLatency == nil)
        #expect(metrics.firstSentenceLatency == nil)
        #expect(metrics.ttsFirstChunkLatency == nil)
        #expect(metrics.mBargeIn == nil)

        var recorder = LatencyRecorder()
        metrics.record(into: &recorder)
        #expect(recorder.count(for: TurnMetrics.feedbackMetricKey) == 0)
        #expect(recorder.count(for: TurnMetrics.answerMetricKey) == 0)
        #expect(recorder.csv() == "metric,p50_ms,p90_ms,count\n")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        func date(_ hour: Int, _ minute: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute)) ?? .distantPast
        }
        #expect(TurnMetrics.isPeakHour(for: date(19, 59), calendar: calendar) == false)
        #expect(TurnMetrics.isPeakHour(for: date(20, 0), calendar: calendar) == true)
        #expect(TurnMetrics.isPeakHour(for: date(21, 59), calendar: calendar) == true)
        #expect(TurnMetrics.isPeakHour(for: date(22, 0), calendar: calendar) == false)
    }

    @Test("TurnCoordinator 状态转换、E-1 去重、取消与抢占过滤")
    func turnCoordinatorTransitions() {
        var coordinator = TurnCoordinator()
        let first = coordinator.beginUserSpeech()
        #expect(first.isNewListeningTurn)
        #expect(first.supersededTurnID == nil)
        #expect(coordinator.phase == .listening)

        let firstEndEmitted = coordinator.markUserSpeechEnded(for: first.turnID)
        #expect(firstEndEmitted)
        let duplicateEndEmitted = coordinator.markUserSpeechEnded(for: first.turnID)
        #expect(duplicateEndEmitted == false)
        #expect(coordinator.phase == .thinking)

        let firstAssistantStartEmitted = coordinator.markAssistantSpeechStarted(for: first.turnID)
        #expect(firstAssistantStartEmitted)
        let duplicateAssistantStartEmitted = coordinator.markAssistantSpeechStarted(for: first.turnID)
        #expect(duplicateAssistantStartEmitted == false)
        #expect(coordinator.phase == .speaking)

        let secondID = UUID()
        let second = coordinator.beginUserSpeech(turnID: secondID)
        #expect(second.turnID == secondID)
        #expect(second.supersededTurnID == first.turnID)
        #expect(second.shouldEmitOldAssistantSpeechEnded)
        #expect(second.isNewListeningTurn)
        #expect(coordinator.isActive(first.turnID) == false)
        #expect(coordinator.isActive(secondID))

        let cancelled = coordinator.cancelActiveTurn()
        #expect(cancelled.cancelledTurnID == secondID)
        #expect(cancelled.shouldEmitAssistantSpeechEnded == false)
        #expect(coordinator.isActive(secondID) == false)
        #expect(coordinator.phase == .idle)

        let third = coordinator.beginUserSpeech()
        _ = coordinator.markUserSpeechEnded(for: third.turnID)
        let thirdAssistantStartEmitted = coordinator.markAssistantSpeechStarted(for: third.turnID)
        #expect(thirdAssistantStartEmitted)
        let thirdFinished = coordinator.finishTurn(third.turnID)
        #expect(thirdFinished)
        #expect(coordinator.phase == .idle)
        let duplicateFinish = coordinator.finishTurn(third.turnID)
        #expect(duplicateFinish == false)
    }
}
