import Foundation
import Testing
import MMCore
import MMPerception

struct AdaptiveGestureRateTests {
    @Test func defaultsMatchLegacyTwelveHzWithoutHands() {
        let rate = AdaptiveGestureRate()
        #expect(rate.ceilingHz == 12)
        #expect(rate.scoutHz == 12)
        #expect(rate.effectiveRate(at: 0) == 12)
        #expect(rate.effectiveRate(at: 100) == 12)
    }

    @Test func boostsOnHandsAndFallsBackAfterHoldDuration() {
        var rate = AdaptiveGestureRate()
        rate.setRates(ceilingHz: 12, scoutHz: 3)
        #expect(rate.effectiveRate(at: 0) == 3)

        rate.observeHands(count: 1, at: 0)
        #expect(rate.effectiveRate(at: 1.0) == 12)
        #expect(rate.effectiveRate(at: 2.0) == 12)
        #expect(rate.effectiveRate(at: 2.01) == 3)
    }

    @Test func ignoresZeroHandsAndNonFiniteTimestamp() {
        var rate = AdaptiveGestureRate(ceilingHz: 12, scoutHz: 3)
        rate.observeHands(count: 0, at: 1.0)
        #expect(rate.effectiveRate(at: 1.0) == 3)

        rate.observeHands(count: 2, at: .nan)
        #expect(rate.effectiveRate(at: 1.0) == 3)

        rate.observeHands(count: 1, at: .infinity)
        #expect(rate.effectiveRate(at: 1.0) == 3)
    }

    @Test func clampsCeilingScoutAndBoostHoldDuration() {
        var rate = AdaptiveGestureRate()
        rate.setRates(ceilingHz: 20, scoutHz: 30)
        #expect(rate.ceilingHz == 15)
        #expect(rate.scoutHz == 15)

        rate.setRates(ceilingHz: .nan, scoutHz: 3)
        #expect(rate.ceilingHz == 0)
        #expect(rate.scoutHz == 0)

        rate.setRates(ceilingHz: 5, scoutHz: -1)
        #expect(rate.ceilingHz == 5)
        #expect(rate.scoutHz == 0)

        var params = AdaptiveGestureRateParams(boostHoldDuration: -1)
        #expect(params.boostHoldDuration == 0)
        params.boostHoldDuration = .nan
        #expect(params.boostHoldDuration == 2.0)
        params.boostHoldDuration = .infinity
        #expect(params.boostHoldDuration == 2.0)
    }

    @Test func zeroCeilingAlwaysReturnsZeroEvenWhenHandsSeen() {
        var rate = AdaptiveGestureRate(ceilingHz: 12, scoutHz: 3)
        rate.observeHands(count: 1, at: 10.0)
        rate.setRates(ceilingHz: 0, scoutHz: 0)
        #expect(rate.effectiveRate(at: 10.0) == 0)
        #expect(rate.effectiveRate(at: 10.5) == 0)
    }

    @Test func resetImmediatelyReturnsToScoutRate() {
        var rate = AdaptiveGestureRate(ceilingHz: 12, scoutHz: 3)
        rate.observeHands(count: 1, at: 5.0)
        #expect(rate.effectiveRate(at: 5.5) == 12)

        rate.reset()
        #expect(rate.ceilingHz == 12)
        #expect(rate.scoutHz == 3)
        #expect(rate.effectiveRate(at: 5.5) == 3)
    }

    @Test func powerProfileThermalTableMatchesThermalGesturePolicy() {
        let states: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
        for state in states {
            let resolved = PowerProfileResolver.resolve(
                PowerConditions(thermalState: state, configuredGestureHz: 15)
            ).gestureCeilingHz
            let expected = min(15, ThermalGesturePolicy.maxRate(for: state))
            #expect(resolved == expected)
        }
    }
}
