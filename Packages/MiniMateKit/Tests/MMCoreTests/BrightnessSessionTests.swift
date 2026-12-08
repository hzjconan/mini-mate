import Foundation
import Testing
import MMCore

struct BrightnessSessionTests {
    private static let eps = 1e-9

    @Test func computesDimmedTargetWithFloorAndNeverBrightensUserSetting() {
        let s1 = BrightnessSession(userBrightness: 0.5)
        #expect(abs((s1.target(dimmed: true) ?? -1) - 0.2) < Self.eps)

        let s2 = BrightnessSession(userBrightness: 0.1)
        #expect(abs((s2.target(dimmed: true) ?? -1) - 0.08) < Self.eps)

        let s3 = BrightnessSession(userBrightness: 0.05)
        #expect(abs((s3.target(dimmed: true) ?? -1) - 0.05) < Self.eps)
    }

    @Test func undimmedTargetIsNilBeforeApplyAndRestoresUserBrightnessAfterApply() {
        var session = BrightnessSession(userBrightness: 0.5)
        #expect(session.target(dimmed: false) == nil)
        #expect(session.restoreValue() == nil)

        session.didApply(0.2)
        #expect(session.lastAppliedBrightness == 0.2)
        #expect(abs((session.target(dimmed: false) ?? -1) - 0.5) < Self.eps)
        #expect(abs((session.restoreValue() ?? -1) - 0.5) < Self.eps)
    }

    @Test func ignoresSystemBrightnessChangesWithinTolerance() {
        var session = BrightnessSession(userBrightness: 0.5)
        session.didApply(0.2)
        session.observeSystemBrightness(0.21)

        #expect(session.userBrightness == 0.5)
        #expect(session.isSuspendedByUser == false)
        #expect(session.lastAppliedBrightness == 0.2)
    }

    @Test func userManualOverrideSuspendsSessionUntilNextDimCycle() {
        var session = BrightnessSession(userBrightness: 0.5)
        session.didApply(0.2)
        session.observeSystemBrightness(0.8)

        #expect(session.userBrightness == 0.8)
        #expect(session.isSuspendedByUser == true)
        #expect(session.lastAppliedBrightness == nil)
        #expect(session.target(dimmed: true) == nil)
        #expect(session.target(dimmed: false) == nil)
        #expect(session.restoreValue() == nil)

        session.beginDimCycle()
        #expect(session.isSuspendedByUser == false)
        #expect(abs((session.target(dimmed: true) ?? -1) - 0.32) < Self.eps)
    }

    @Test func tracksUserBrightnessBeforeAnyApplyWithoutSuspending() {
        var session = BrightnessSession(userBrightness: 0.5)
        session.observeSystemBrightness(0.7)

        #expect(session.userBrightness == 0.7)
        #expect(session.isSuspendedByUser == false)
        #expect(session.lastAppliedBrightness == nil)
    }

    @Test func clampsInvalidInputsAndParams() {
        let nanSession = BrightnessSession(userBrightness: .nan)
        #expect(nanSession.userBrightness == 0.5)

        var overSession = BrightnessSession(
            userBrightness: 1.5,
            params: BrightnessSessionParams(dimRatio: 2.0, dimFloor: -0.5, overrideTolerance: -1.0)
        )
        #expect(overSession.userBrightness == 1.0)
        #expect(overSession.params.dimRatio == 1.0)
        #expect(overSession.params.dimFloor == 0.0)
        #expect(overSession.params.overrideTolerance == 0.0)

        overSession.didApply(.nan)
        #expect(overSession.lastAppliedBrightness == nil)

        overSession.observeSystemBrightness(-1.0)
        #expect(overSession.userBrightness == 0.0)

        let nanParams = BrightnessSessionParams(dimRatio: .nan, dimFloor: .infinity, overrideTolerance: .nan)
        #expect(nanParams.dimRatio == 0.4)
        #expect(nanParams.dimFloor == 0.08)
        #expect(nanParams.overrideTolerance == 0.02)
    }
}
