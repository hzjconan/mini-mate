import Foundation
import Testing
import MMCore

struct PresenceTierPolicyTests {
    @Test func entersAwayAfterDefaultTimeoutWhenNoFace() {
        var policy = PresenceTierPolicy()
        #expect(policy.tier == .present)
        #expect(policy.lastPresentAt == nil)

        for second in 0...119 {
            let tier = policy.update(PresenceInputs(), at: Double(second))
            #expect(tier == .present)
        }
        #expect(policy.tier == .present)
        #expect(policy.remainingUntilAway(at: 119) == 1)

        let awayTier = policy.update(PresenceInputs(), at: 120)
        #expect(awayTier == .away)
        #expect(policy.tier == .away)
        #expect(policy.remainingUntilAway(at: 120) == nil)
    }

    @Test func trackedFaceKeepsPresentAndResetsTimer() {
        var policy = PresenceTierPolicy()
        for second in 0...100 {
            #expect(policy.update(PresenceInputs(isFaceTracked: true), at: Double(second)) == .present)
        }
        #expect(policy.lastPresentAt == 100)

        #expect(policy.update(PresenceInputs(), at: 219) == .present)
        #expect(policy.remainingUntilAway(at: 219) == 1)
        #expect(policy.update(PresenceInputs(), at: 220) == .away)
    }

    @Test func holdSignalFreezesCountdownUntilCleared() {
        var policy = PresenceTierPolicy()
        for second in stride(from: 0, through: 500, by: 50) {
            #expect(
                policy.update(PresenceInputs(isAssistantSpeaking: true), at: Double(second)) == .present
            )
        }
        #expect(policy.tier == .present)
        #expect(policy.remainingUntilAway(at: 500) == nil)

        #expect(policy.update(PresenceInputs(), at: 501) == .present)
        #expect(policy.remainingUntilAway(at: 501) == 119)
        #expect(policy.update(PresenceInputs(), at: 619) == .present)
        #expect(policy.update(PresenceInputs(), at: 620) == .away)
    }

    @Test func transientEventsWakeFromAwayImmediately() {
        let events: [PresenceEvent] = [.touch, .gesture, .userSpeechStarted]
        for (index, event) in events.enumerated() {
            var policy = PresenceTierPolicy()
            let base = Double(index) * 1000
            _ = policy.update(PresenceInputs(), at: base)
            #expect(policy.update(PresenceInputs(), at: base + 120) == .away)

            let eventTime = base + 150
            #expect(policy.record(event, at: eventTime) == .present)
            #expect(policy.tier == .present)
            #expect(policy.lastPresentAt == eventTime)
        }
    }

    @Test func awayRequiresSustainedFaceForConfirmDuration() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 120) == .away)

        let a = 200.0
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a + 0.05) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a + 0.10) == .present)
        #expect(policy.lastPresentAt == a + 0.10)
    }

    @Test func faceLossDuringConfirmResetsConfirmWindow() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 120) == .away)

        let a = 200.0
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: false), at: a + 0.05) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a + 0.12) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a + 0.20) == .away)
        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: a + 0.22) == .present)
    }

    @Test func debugPanelHoldSignalWakesFromAwayImmediately() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 120) == .away)

        #expect(policy.update(PresenceInputs(isDebugPanelPresented: true), at: 130) == .present)
        #expect(policy.lastPresentAt == 130)
        #expect(policy.remainingUntilAway(at: 130) == nil)
    }

    @Test func ignoresBackwardsAndNonFiniteTimestamps() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 120) == .away)
        let savedLastPresentAt = policy.lastPresentAt

        #expect(policy.update(PresenceInputs(isFaceTracked: true), at: 5) == .away)
        #expect(policy.record(.touch, at: 5) == .away)
        #expect(policy.update(PresenceInputs(isDebugPanelPresented: true), at: .nan) == .away)
        #expect(policy.record(.gesture, at: .infinity) == .away)
        #expect(policy.record(.userSpeechStarted, at: -.infinity) == .away)
        #expect(policy.tier == .away)
        #expect(policy.lastPresentAt == savedLastPresentAt)
        #expect(policy.remainingUntilAway(at: .nan) == nil)
    }

    @Test func awayAfterChangeTakesEffectImmediatelyWithoutWakingFromAway() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 60) == .present)

        policy.params.awayAfter = 30
        #expect(policy.update(PresenceInputs(), at: 61) == .away)

        policy.params.awayAfter = 600
        #expect(policy.update(PresenceInputs(), at: 62) == .away)
    }

    @Test func clampsParametersInInitAndSetter() {
        var params = PresenceTierPolicyParams(awayAfter: 5, faceConfirmDuration: -1)
        #expect(params.awayAfter == 10)
        #expect(params.faceConfirmDuration == 0)

        params.awayAfter = 1000
        #expect(params.awayAfter == 600)
        params.awayAfter = .nan
        #expect(params.awayAfter == 120)

        params.faceConfirmDuration = .infinity
        #expect(params.faceConfirmDuration == 0.10)
        params.faceConfirmDuration = -0.5
        #expect(params.faceConfirmDuration == 0)
    }

    @Test func resetReturnsToPresentAndIgnoresNonFiniteTime() {
        var policy = PresenceTierPolicy()
        _ = policy.update(PresenceInputs(), at: 0)
        #expect(policy.update(PresenceInputs(), at: 120) == .away)

        policy.reset(at: .nan)
        #expect(policy.tier == .away)

        policy.reset(at: 500)
        #expect(policy.tier == .present)
        #expect(policy.lastPresentAt == 500)
        #expect(policy.remainingUntilAway(at: 500) == 120)
    }
}
