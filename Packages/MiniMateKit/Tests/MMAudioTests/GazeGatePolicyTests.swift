import Foundation
import Testing
@testable import MMAudio
@testable import MMCore

@Suite("GazeGatePolicy 视线软闸门策略测试")
struct GazeGatePolicyTests {

    @Test("四条规则完整状态流转与精确时间边界")
    func fourRulesStateTransitionsAndExactBoundaries() {
        var policy = GazeGatePolicy()
        #expect(policy.decision == .normal)

        // 规则 1：有人脸且注视屏幕 → .normal
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 0.0) == .normal)

        // 规则 2：有人脸但不看屏幕，2.99 s 仍 .normal，3.00 s 精确切 .raised
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 1.0) == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 3.99) == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 4.00) == .raised)

        // 看回屏幕 1 帧立即回 .normal
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 4.10) == .normal)

        // 再次不看屏幕 3.00 s 切 .raised
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 10.0) == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 13.0) == .raised)

        // 规则 3：无人脸 29.99 s 仍 .raised，30.00 s 精确切 .paused
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 20.0) == .raised)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 49.99) == .raised)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 50.00) == .paused)

        // 规则 4：paused 后出现人脸但不看屏幕持续 5 s 仍 .paused
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 51.0) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 56.0) == .paused)

        // 看回屏幕 0.19 s 仍 .paused，0.20 s 精确恢复 .normal
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 60.00) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 60.19) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 60.20) == .normal)
    }

    @Test("边界：.normal 直接丢脸防电视误触（3 s→raised，30 s→paused）与闪现人脸复位计时器")
    func directNoFaceProgressionAndTimerReset() {
        var policy = GazeGatePolicy()

        // 从 .normal 直接丢脸：3 s 切 .raised，30 s 切 .paused
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 0.0) == .normal)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 2.99) == .normal)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 3.00) == .raised)

        // 无人脸 20 s 时闪现有人脸（不看屏幕），重置无人脸计时器
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 20.0) == .raised)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 20.5) == .raised)

        // 再次丢脸须重新满 30 s 才切 .paused
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 21.0) == .raised)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 50.99) == .raised)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 51.00) == .paused)

        // paused 恢复注视中途转头清零 0.20 s 计时
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 52.00) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 52.15) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 52.16) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 52.20) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 52.39) == .paused)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: true, at: 52.40) == .normal)
    }

    @Test("异常反例：非法时间、倒退时间、非法参数与无脸但 isLooking=true")
    func invalidTimestampsParamsAndReset() {
        let sanitized = GazeGatePolicyParams(
            notLookingToRaisedDuration: -2.0,
            noFaceToPausedDuration: .nan,
            pausedRecoveryLookingDuration: -.infinity
        )
        #expect(sanitized.notLookingToRaisedDuration == 0.0)
        #expect(sanitized.noFaceToPausedDuration == 30.0)
        #expect(sanitized.pausedRecoveryLookingDuration == 0.20)

        var policy = GazeGatePolicy()
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 10.0) == .normal)
        // NaN / infinity / 倒退时间不改变状态也不破坏计时器
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: .nan) == .normal)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: .infinity) == .normal)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: false, at: 9.0) == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 13.0) == .raised)

        // isFaceTracked == false && isLookingAtScreen == true 视为未注视
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: true, at: 14.0) == .raised)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: true, at: 44.0) == .paused)
        #expect(policy.update(isFaceTracked: false, isLookingAtScreen: true, at: 45.0) == .paused)

        // reset 恢复 .normal 并清空 lastTimestamp
        policy.reset()
        #expect(policy.decision == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 1.0) == .normal)
        #expect(policy.update(isFaceTracked: true, isLookingAtScreen: false, at: 4.0) == .raised)
    }
}
