import Foundation
import Testing
import MMCore

struct PowerProfileResolverTests {
    @Test func resolvesDefaultPresentAndAwayProfiles() {
        let present = PowerProfileResolver.resolve(PowerConditions(tier: .present))
        #expect(present.gestureCeilingHz == 12)
        #expect(present.gestureScoutHz == 3)
        #expect(present.faceTrackingRate == .full)
        #expect(present.renderRate == .full)
        #expect(present.isDisplayDimmed == false)
        #expect(present.usesAwayBackground == false)

        let away = PowerProfileResolver.resolve(PowerConditions(tier: .away))
        #expect(away.gestureCeilingHz == 2)
        #expect(away.gestureScoutHz == 2)
        #expect(away.faceTrackingRate == .full)
        #expect(away.renderRate == .full)
        #expect(away.isDisplayDimmed == true)
        #expect(away.usesAwayBackground == true)
    }

    @Test func capsGestureRatesUnderSeriousAndCriticalThermalStates() {
        let serious = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, thermalState: .serious)
        )
        #expect(serious.gestureCeilingHz == 5)
        #expect(serious.gestureScoutHz == 3)

        let critical = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, thermalState: .critical)
        )
        #expect(critical.gestureCeilingHz == 0)
        #expect(critical.gestureScoutHz == 0)
    }

    @Test func capsGestureRatesUnderFairThermalAndCombinedConditions() {
        let fairPresent = PowerProfileResolver.resolve(
            PowerConditions(
                tier: .present,
                thermalState: .fair,
                supportsReducedFaceTrackingRate: true
            )
        )
        #expect(fairPresent.gestureCeilingHz == 8)
        #expect(fairPresent.gestureScoutHz == 3)
        #expect(fairPresent.faceTrackingRate == .full)

        let fairAway = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, thermalState: .fair)
        )
        #expect(fairAway.gestureCeilingHz == 2)
        #expect(fairAway.gestureScoutHz == 2)

        let fairLowPower = PowerProfileResolver.resolve(
            PowerConditions(
                tier: .present,
                thermalState: .fair,
                isLowPowerModeEnabled: true
            )
        )
        #expect(fairLowPower.gestureCeilingHz == 5)
        #expect(fairLowPower.gestureScoutHz == 2)

        let criticalLowPower = PowerProfileResolver.resolve(
            PowerConditions(
                tier: .present,
                thermalState: .critical,
                isLowPowerModeEnabled: true
            )
        )
        #expect(criticalLowPower.gestureCeilingHz == 0)
        #expect(criticalLowPower.gestureScoutHz == 0)
    }

    @Test func capsGestureRatesInLowPowerMode() {
        let lowPower = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, isLowPowerModeEnabled: true)
        )
        #expect(lowPower.gestureCeilingHz == 5)
        #expect(lowPower.gestureScoutHz == 2)
    }

    @Test func clampsConfiguredGestureRateAndBoundsScoutByCeiling() {
        let high = PowerProfileResolver.resolve(PowerConditions(configuredGestureHz: 20))
        #expect(high.gestureCeilingHz == 15)
        #expect(high.gestureScoutHz == 3)

        let negative = PowerProfileResolver.resolve(PowerConditions(configuredGestureHz: -1))
        #expect(negative.gestureCeilingHz == 0)
        #expect(negative.gestureScoutHz == 0)

        let nan = PowerProfileResolver.resolve(PowerConditions(configuredGestureHz: .nan))
        #expect(nan.gestureCeilingHz == 0)
        #expect(nan.gestureScoutHz == 0)

        let low = PowerProfileResolver.resolve(PowerConditions(configuredGestureHz: 1))
        #expect(low.gestureCeilingHz == 1)
        #expect(low.gestureScoutHz == 1)
    }

    @Test func selectsFaceTrackingRateByCapabilityAndConditions() {
        let nominal = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, thermalState: .nominal, supportsReducedFaceTrackingRate: true)
        )
        #expect(nominal.faceTrackingRate == .full)

        let away = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, supportsReducedFaceTrackingRate: true)
        )
        #expect(away.faceTrackingRate == .reduced)

        let serious = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, thermalState: .serious, supportsReducedFaceTrackingRate: true)
        )
        #expect(serious.faceTrackingRate == .reduced)

        let lowPower = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, isLowPowerModeEnabled: true, supportsReducedFaceTrackingRate: true)
        )
        #expect(lowPower.faceTrackingRate == .reduced)

        let photoLocked = PowerProfileResolver.resolve(
            PowerConditions(
                tier: .away,
                thermalState: .serious,
                isLowPowerModeEnabled: true,
                isPhotoFlowLocked: true,
                supportsReducedFaceTrackingRate: true
            )
        )
        #expect(photoLocked.faceTrackingRate == .full)

        let unsupported = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, supportsReducedFaceTrackingRate: false)
        )
        #expect(unsupported.faceTrackingRate == .full)
    }

    @Test func photoFlowLockForcesPresentBehavior() {
        let locked = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, isPhotoFlowLocked: true, supportsReducedRenderRate: true)
        )
        #expect(locked.gestureCeilingHz == 12)
        #expect(locked.gestureScoutHz == 3)
        #expect(locked.isDisplayDimmed == false)
        #expect(locked.usesAwayBackground == false)
        #expect(locked.renderRate == .full)
    }

    @Test func selectsRenderRateByCapabilityAndTier() {
        let present = PowerProfileResolver.resolve(
            PowerConditions(tier: .present, supportsReducedRenderRate: true)
        )
        #expect(present.renderRate == .full)

        let away = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, supportsReducedRenderRate: true)
        )
        #expect(away.renderRate == .reduced)

        let unsupportedAway = PowerProfileResolver.resolve(
            PowerConditions(tier: .away, supportsReducedRenderRate: false)
        )
        #expect(unsupportedAway.renderRate == .full)
    }
}
