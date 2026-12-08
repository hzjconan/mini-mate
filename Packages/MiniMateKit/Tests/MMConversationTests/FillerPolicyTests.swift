import Foundation
import Testing
import MMConversation

@Suite("FillerPolicy 确定性单测")
struct FillerPolicyTests {

    @Test("首字未到达且已满 1200 ms、首次垫场返回 true")
    func playsWhenThresholdReachedFirstTime() {
        let policy = FillerPolicy()
        #expect(policy.threshold == .milliseconds(1200))
        #expect(policy.minTurnsBetween == 3)

        let shouldPlay = policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 101.2,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        )
        #expect(shouldPlay == true)
    }

    @Test("F-1 耗时精确边界：1199 ms 为 false，1200 ms 为 true")
    func thresholdExactBoundary() {
        let policy = FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 101.199,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 101.200,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == true)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 101.201,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == true)
    }

    @Test("F-1 间隔轮次精确边界：第 1 轮垫场后第 2、3 轮禁止，第 4 轮起允许")
    func minTurnsBetweenBoundary() {
        let policy = FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 102.0,
            firstTextArrived: false,
            currentTurn: 2,
            lastFillerTurn: 1
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 102.0,
            firstTextArrived: false,
            currentTurn: 3,
            lastFillerTurn: 1
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 102.0,
            firstTextArrived: false,
            currentTurn: 4,
            lastFillerTurn: 1
        ) == true)
    }

    @Test("F-1/F-2 首字已到达或同轮重复调用均严格返回 false")
    func firstTextArrivedOrSameTurnReturnsFalse() {
        let policy = FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 0)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 106.0,
            firstTextArrived: true,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        // 同轮即使 minTurnsBetween == 0 也严格禁止（每轮最多一次）
        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 105.0,
            firstTextArrived: false,
            currentTurn: 3,
            lastFillerTurn: 3
        ) == false)

        // 下一轮在 minTurnsBetween == 0（内部夹紧 >= 1）时允许
        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: 105.0,
            firstTextArrived: false,
            currentTurn: 4,
            lastFillerTurn: 3
        ) == true)
    }

    @Test("异常时间点（NaN / infinity / 倒退）严格返回 false 不崩溃")
    func nonFiniteAndNegativeElapsedReturnsFalse() {
        let policy = FillerPolicy(threshold: .milliseconds(1200), minTurnsBetween: 3)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: .nan,
            now: 105.0,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: .nan,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: .infinity,
            now: 105.0,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 100.0,
            now: .infinity,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)

        #expect(policy.shouldPlay(
            userSpeechEndedAt: 105.0,
            now: 100.0,
            firstTextArrived: false,
            currentTurn: 1,
            lastFillerTurn: nil
        ) == false)
    }
}
