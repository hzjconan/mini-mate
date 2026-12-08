import Foundation
import Testing
import MMCore

struct BrightnessTransitionCoordinatorTests {
    private static let eps = 1e-6

    @Test func dimAndRestoreRampsStepLinearlyAndEmitSingleFirstRestoreWrite() {
        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)

        let dimStart = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 10.0)
        #expect(dimStart != nil)
        #expect(abs((dimStart?.brightness ?? -1) - (0.50 - 0.30 / 90.0)) < Self.eps)
        #expect(dimStart?.isFinished == false)
        #expect(dimStart?.isFirstRestoreWrite == false)
        #expect(coordinator.hasUnrestoredDim == true)
        #expect(coordinator.isRampActive == true)

        let dimMid = coordinator.advanceRamp(at: 11.5)
        #expect(dimMid != nil)
        #expect(dimMid?.isFinished == false)
        #expect(dimMid?.isFirstRestoreWrite == false)

        let dimEnd = coordinator.advanceRamp(at: 13.0)
        #expect(dimEnd != nil)
        #expect(dimEnd?.brightness == 0.20)
        #expect(dimEnd?.isFinished == true)
        #expect(dimEnd?.isFirstRestoreWrite == false)
        #expect(coordinator.isRampActive == false)
        #expect(coordinator.hasUnrestoredDim == true)
        #expect(coordinator.advanceRamp(at: 13.1) == nil)

        let restoreStart = coordinator.setDimmed(false, currentScreenBrightness: 0.20, at: 20.0)
        #expect(restoreStart != nil)
        #expect(abs((restoreStart?.brightness ?? -1) - (0.20 + 0.30 / 9.0)) < Self.eps)
        #expect(restoreStart?.isFinished == false)
        #expect(restoreStart?.isFirstRestoreWrite == true)
        #expect(coordinator.isRampActive == true)

        let restoreMid = coordinator.advanceRamp(at: 20.1)
        #expect(restoreMid != nil)
        #expect(restoreMid?.isFinished == false)
        #expect(restoreMid?.isFirstRestoreWrite == false)

        let restoreEnd = coordinator.advanceRamp(at: 20.3)
        #expect(restoreEnd != nil)
        #expect(restoreEnd?.brightness == 0.50)
        #expect(restoreEnd?.isFinished == true)
        #expect(restoreEnd?.isFirstRestoreWrite == false)
        #expect(coordinator.isRampActive == false)
        #expect(coordinator.hasUnrestoredDim == false)
    }

    @Test func filtersLaggedSelfNotificationsDuring30HzRestoreRampAndGraceWindow() {
        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)
        _ = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 0.0)
        _ = coordinator.advanceRamp(at: 3.0)

        let start = coordinator.setDimmed(false, currentScreenBrightness: 0.20, at: 10.0)
        #expect(start != nil)

        // 模拟 30 Hz 9 步恢复（首步由 setDimmed 产出，随后 7 个中间步 + 第 9 步收尾）
        // 每步滞后约 0.0222（> 0.02 overrideTolerance）的系统通知均应被过滤
        for index in 1...7 {
            let now = 10.0 + Double(index) / 30.0
            let step = coordinator.advanceRamp(at: now)
            #expect(step != nil)
            #expect(step?.isFinished == false)
            let laggedValue = max(0.20, (step?.brightness ?? 0.20) - 0.0222)
            let accepted = coordinator.observeSystemBrightness(laggedValue, at: now + 0.007)
            #expect(accepted == false)
            #expect(coordinator.session.isSuspendedByUser == false)
            #expect(coordinator.session.userBrightness == 0.50)
            #expect(coordinator.isRampActive == true)
        }

        let finishAt = 10.0 + 8.0 / 30.0
        let finalStep = coordinator.advanceRamp(at: finishAt)
        #expect(finalStep?.brightness == 0.50)
        #expect(finalStep?.isFinished == true)
        #expect(coordinator.isRampActive == false)

        // 结束后 0.10 s（< 0.25 s 宽限窗）内的尾通知仍被过滤
        let trailingAccepted = coordinator.observeSystemBrightness(0.4778, at: finishAt + 0.10)
        #expect(trailingAccepted == false)
        #expect(coordinator.session.isSuspendedByUser == false)
        #expect(coordinator.session.userBrightness == 0.50)
    }

    @Test func willResignActiveRestoresAndControlCenterOverrideBlocksResumeUntilNextCycle() {
        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)
        _ = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 0.0)
        _ = coordinator.advanceRamp(at: 3.0)

        let restored = coordinator.restoreImmediately(currentScreenBrightness: 0.20, at: 10.0)
        #expect(restored == 0.50)
        #expect(coordinator.hasUnrestoredDim == false)
        #expect(coordinator.isRampActive == false)

        // 自触发恢复通知（7 ms 滞后）应被过滤
        let selfNotif = coordinator.observeSystemBrightness(0.50, at: 10.007)
        #expect(selfNotif == false)
        #expect(coordinator.session.isSuspendedByUser == false)

        // 控制中心拖到包络外 0.80，立即穿透为用户覆盖
        let userNotif = coordinator.observeSystemBrightness(0.80, at: 10.10)
        #expect(userNotif == true)
        #expect(coordinator.session.userBrightness == 0.80)
        #expect(coordinator.session.isSuspendedByUser == true)

        // didBecomeActive 不再压暗
        let resumed = coordinator.resumeAfterResignActive(currentScreenBrightness: 0.80, at: 11.0)
        #expect(resumed == nil)

        // 唤醒（离开无人档）不写亮度
        let wake = coordinator.setDimmed(false, currentScreenBrightness: 0.80, at: 12.0)
        #expect(wake == nil)

        // 新一轮无人档解除用户挂起并向 0.32 调暗
        let nextDim = coordinator.setDimmed(true, currentScreenBrightness: 0.80, at: 140.0)
        #expect(nextDim != nil)
        #expect(coordinator.session.isSuspendedByUser == false)
        let nextDimEnd = coordinator.advanceRamp(at: 143.0)
        #expect(abs((nextDimEnd?.brightness ?? -1) - 0.32) < Self.eps)
        #expect(nextDimEnd?.isFinished == true)
    }

    @Test func willResignActiveWithoutUserOverrideResumesDimmingOnBecomeActive() {
        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)
        _ = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 0.0)
        _ = coordinator.advanceRamp(at: 3.0)

        let restored = coordinator.restoreImmediately(currentScreenBrightness: 0.20, at: 10.0)
        #expect(restored == 0.50)
        #expect(coordinator.hasUnrestoredDim == false)

        let resumed = coordinator.resumeAfterResignActive(currentScreenBrightness: 0.50, at: 12.0)
        #expect(resumed != nil)
        #expect(coordinator.hasUnrestoredDim == true)
        #expect(coordinator.isRampActive == true)

        let end = coordinator.advanceRamp(at: 15.0)
        #expect(end?.brightness == 0.20)
        #expect(end?.isFinished == true)
    }

    @Test func handlesInEnvelopeOverrideAfterGraceWindowLowBrightnessAndMidRampReversal() {
        // 1. 超过 0.25 s 宽限窗后，包络内值 0.35 触发用户覆盖
        var graceCoordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)
        _ = graceCoordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 0.0)
        _ = graceCoordinator.advanceRamp(at: 3.0)
        _ = graceCoordinator.restoreImmediately(currentScreenBrightness: 0.20, at: 10.0)

        let afterGrace = graceCoordinator.observeSystemBrightness(0.35, at: 10.30)
        #expect(afterGrace == true)
        #expect(graceCoordinator.session.userBrightness == 0.35)
        #expect(graceCoordinator.session.isSuspendedByUser == true)

        // 2. 低亮度（0.05 < dimFloor 0.08）下完全不写亮度
        var lowCoordinator = BrightnessTransitionCoordinator(userBrightness: 0.05)
        #expect(lowCoordinator.setDimmed(true, currentScreenBrightness: 0.05, at: 0.0) == nil)
        #expect(lowCoordinator.hasUnrestoredDim == false)
        #expect(lowCoordinator.restoreImmediately(currentScreenBrightness: 0.05, at: 1.0) == nil)

        // 3. 调暗中途在 0.35 被反相打断：从 lastAppliedBrightness (0.35) 向上恢复，忽略滞后的屏幕读回值
        var reverseCoordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)
        _ = reverseCoordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 0.0)
        let midDim = reverseCoordinator.advanceRamp(at: 1.5 - 1.0 / 30.0)
        #expect(abs((midDim?.brightness ?? -1) - 0.35) < Self.eps)

        let reverseStart = reverseCoordinator.setDimmed(false, currentScreenBrightness: 0.38, at: 1.5)
        #expect(reverseStart != nil)
        #expect(reverseStart?.isFirstRestoreWrite == true)
        #expect(abs((reverseStart?.brightness ?? -1) - (0.35 + 0.15 / 9.0)) < Self.eps)
        let reverseEnd = reverseCoordinator.advanceRamp(at: 1.8)
        #expect(reverseEnd?.brightness == 0.50)
        #expect(reverseEnd?.isFinished == true)
    }

    @Test func sanitizesInvalidParamsAndIgnoresNonFiniteInputsAndUnneededRestores() {
        let invalidParams = BrightnessTransitionParams(
            dimDuration: .nan,
            restoreDuration: -2.0,
            stepHz: 120.0,
            notificationGraceDuration: .infinity
        )
        #expect(invalidParams.dimDuration == BrightnessTransitionParams.defaultDimDuration)
        #expect(invalidParams.restoreDuration == 0.0)
        #expect(invalidParams.stepHz == 30.0)
        #expect(invalidParams.notificationGraceDuration == BrightnessTransitionParams.defaultNotificationGraceDuration)

        let lowHzParams = BrightnessTransitionParams(stepHz: 0.1)
        #expect(lowHzParams.stepHz == 1.0)

        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.50)

        // 从未调暗时 restoreImmediately 返回 nil
        #expect(coordinator.restoreImmediately(currentScreenBrightness: 0.50, at: 0.0) == nil)

        // 非有限输入被忽略且不污染 userBrightness
        #expect(coordinator.setDimmed(true, currentScreenBrightness: .nan, at: 1.0) == nil)
        #expect(coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: .infinity) == nil)
        #expect(coordinator.observeSystemBrightness(.nan, at: 1.0) == false)
        #expect(coordinator.observeSystemBrightness(0.80, at: .nan) == false)
        #expect(coordinator.resumeAfterResignActive(currentScreenBrightness: .nan, at: 1.0) == nil)
        #expect(coordinator.session.userBrightness == 0.50)

        // 正常调暗并恢复完成后，再次 restoreImmediately 返回 nil
        _ = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 2.0)
        #expect(coordinator.advanceRamp(at: .nan) == nil)
        _ = coordinator.advanceRamp(at: 5.0)
        _ = coordinator.setDimmed(false, currentScreenBrightness: 0.20, at: 6.0)
        _ = coordinator.advanceRamp(at: 6.3)
        #expect(coordinator.restoreImmediately(currentScreenBrightness: 0.50, at: 7.0) == nil)

        // restoreImmediately 收到非有限 now 时取消活跃过渡并返回 nil
        _ = coordinator.setDimmed(true, currentScreenBrightness: 0.50, at: 10.0)
        #expect(coordinator.isRampActive == true)
        #expect(coordinator.restoreImmediately(currentScreenBrightness: 0.45, at: .nan) == nil)
        #expect(coordinator.isRampActive == false)
    }

    @Test func zeroDiffInterruptCapsGuardWindowGraceSoLaterOverridePenetrates() {
        // userBrightness 紧贴 dimFloor（0.0801 -> 0.08），首步后立即反相打断命中零差值早退
        var coordinator = BrightnessTransitionCoordinator(userBrightness: 0.0801)
        let firstDimStep = coordinator.setDimmed(true, currentScreenBrightness: 0.0801, at: 10.0)
        #expect(firstDimStep != nil)
        #expect(coordinator.isRampActive == true)

        let interruptRestore = coordinator.setDimmed(false, currentScreenBrightness: 0.0801, at: 10.01)
        #expect(interruptRestore == nil)
        #expect(coordinator.isRampActive == false)
        #expect(coordinator.hasUnrestoredDim == false)

        // 0.25 s 宽限窗内（10.10 <= 10.26）仍过滤包络内通知
        let withinGrace = coordinator.observeSystemBrightness(0.06005, at: 10.10)
        #expect(withinGrace == false)
        #expect(coordinator.session.isSuspendedByUser == false)

        // 宽限窗过期后（10.30 > 10.26）原包络内通知必须穿透并触发用户覆盖，不得被 .infinity 永久吞掉
        let afterGrace = coordinator.observeSystemBrightness(0.06005, at: 10.30)
        #expect(afterGrace == true)
        #expect(coordinator.session.userBrightness == 0.06005)
        #expect(coordinator.session.isSuspendedByUser == true)
    }
}
