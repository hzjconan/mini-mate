import CoreGraphics
import Foundation
import MMCore
import MMPhoto
import Testing

private struct ControlledCountdownClock: MMCore.Clock {
    struct Wait: Sendable {
        let duration: Duration
        let continuation: AsyncStream<Void>.Continuation

        func complete() { continuation.finish() }
    }

    let waits = AsyncStream<Wait>.makeStream()
    var now: Date { Date(timeIntervalSinceReferenceDate: 0) }

    func sleep(for duration: Duration) async throws {
        let pending = AsyncStream<Void>.makeStream()
        waits.continuation.yield(Wait(duration: duration, continuation: pending.continuation))
        var iterator = pending.stream.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }
}

private enum FixtureError: Error {
    case forcedFailure
}

struct PhotoFoundationSupportTests {
    @Test func defaultCountdownMatchesSpecification() {
        let script = CountdownScript.default
        #expect(script.beatInterval == 1)
        #expect(script.faceWaitTimeout == 10)
        #expect(script.faceLostTolerance == 0.5)
        #expect(script.reaskInterval == 5)
        #expect(script.maxAsks == 5)
        #expect(script.replyWaitTimeout == 8)
        #expect(script.replyEndTimeout == 8)
        #expect(script.preSpeechMouthWindow == 0.3)
        #expect(script.thumbnailDuration == 4)
        #expect(script.askCue == AvatarCue(emotion: .playful, action: .lookAround, hold: true))
        #expect(script.beatCues == [
            .three: AvatarCue(emotion: .happy, action: .notice, hold: true),
            .two: AvatarCue(emotion: .happy, action: .nod, hold: true),
            .one: AvatarCue(emotion: .happy, action: .nod, hold: true),
            .cheese: AvatarCue(emotion: .happy, action: .heart, hold: true),
        ])
        #expect(script.doneCue == AvatarCue(emotion: .happy, action: .spin, hold: false))
    }

    @Test func allPhraseDurationsAreDefined() {
        let expected: [PhotoPhrase: Duration] = [
            .askReady: .milliseconds(1500),
            .beat3: .milliseconds(500),
            .beat2: .milliseconds(500),
            .beat1: .milliseconds(500),
            .cheese: .milliseconds(800),
            .whereAreYou: .milliseconds(1500),
            .giveUp: .milliseconds(1200),
            .noPermission: .milliseconds(2500),
            .saveFailed: .milliseconds(1200),
        ]
        #expect(Dictionary(uniqueKeysWithValues: PhotoPhrase.allCases.map { ($0, $0.nominalDuration) }) == expected)
    }

    @Test func silentVoiceWaitsForTimeAndOnlyStopsMatchingTurn() async throws {
        let clock = ControlledCountdownClock()
        let voice = SilentCountdownVoice(clock: clock)
        var waits = clock.waits.stream.makeAsyncIterator()
        let firstID = UUID()
        let secondID = UUID()
        let first = Task { await voice.play(.askReady, turnID: firstID, interruptible: true) }
        let firstWait = try #require(await waits.next())
        #expect(firstWait.duration == .milliseconds(1500))
        #expect(await voice.isReady())
        #expect(await voice.play(.cheese, turnID: firstID, interruptible: false) == .stopped)

        let second = Task { await voice.play(.beat1, turnID: secondID, interruptible: false) }
        let secondWait = try #require(await waits.next())
        #expect(secondWait.duration == .milliseconds(500))
        await voice.stop(turnID: firstID)
        #expect(await first.value == .stopped)
        secondWait.complete()
        #expect(await second.value == .completed)
    }

    @Test func silentVoicePropagatesCallerCancellationAndAllowsReuse() async throws {
        let clock = ControlledCountdownClock()
        let voice = SilentCountdownVoice(clock: clock)
        var waits = clock.waits.stream.makeAsyncIterator()
        let id = UUID()
        let first = Task { await voice.play(.cheese, turnID: id, interruptible: false) }
        let wait = try #require(await waits.next())
        #expect(wait.duration == .milliseconds(800))
        first.cancel()
        #expect(await first.value == .stopped)

        let second = Task { await voice.play(.beat3, turnID: id, interruptible: false) }
        let reattempt = try #require(await waits.next())
        reattempt.complete()
        #expect(await second.value == .completed)
    }

    @Test func libraryFakeRecordsOnlySuccessfulAtomicWrites() async throws {
        let library = InMemoryLibraryWriter(authorization: .notDetermined, requestedAuthorization: .authorized)
        let original = EncodedImage(data: Data([1]), uti: .heic)
        let composite = EncodedImage(data: Data([2]), uti: .jpeg)
        let date = Date(timeIntervalSinceReferenceDate: 12)
        #expect(library.authorizationStatus() == .notDetermined)
        await #expect(throws: InMemoryLibraryWriter.WriteError.unauthorized) {
            try await library.save(original: original, composite: composite, creationDate: date)
        }
        #expect(library.writes.isEmpty)
        #expect(await library.requestAuthorization() == .authorized)
        #expect(library.authorizationStatus() == .authorized)
        try await library.save(original: original, composite: composite, creationDate: date)
        let transaction = try #require(library.writes.first)
        #expect(library.writes.count == 1)
        #expect(transaction.original == original)
        #expect(transaction.composite == composite)
        #expect(transaction.creationDate == date)

        let failing = InMemoryLibraryWriter(saveError: FixtureError.forcedFailure)
        await #expect(throws: FixtureError.forcedFailure) {
            try await failing.save(original: original, composite: nil, creationDate: date)
        }
        #expect(failing.writes.isEmpty)
    }

    @Test func remainingFakesRecordEffectsAndPreserveInputs() async throws {
        let snapshotter = FakeAvatarSnapshotter()
        let snapshot = try await snapshotter.snapshot(pixelHeight: 250)
        #expect(await snapshotter.requestedPixelHeights == [250])
        #expect(snapshot.image.alphaInfo == .premultipliedLast)
        #expect(snapshot.isLivePose)
        let failing = FakeAvatarSnapshotter(result: .failure(FixtureError.forcedFailure))
        await #expect(throws: FixtureError.forcedFailure) { try await failing.snapshot(pixelHeight: 100) }
        #expect(await failing.requestedPixelHeights == [100])

        let feedback = FakeAudioFeedback()
        await feedback.playShutter()
        await feedback.playShutter()
        #expect(await feedback.playCount == 2)

        let gestures = FakeGestureSuspending()
        gestures.suspend()
        gestures.resume()
        gestures.suspend()
        #expect(gestures.events == [.suspend, .resume, .suspend])

        let replies = FakeReplyHolding()
        replies.hold()
        replies.release(discardingTurnsStartedBefore: 9)
        replies.hold()
        replies.release(discardingTurnsStartedBefore: .infinity)
        #expect(replies.events == [.hold, .release(9), .hold, .release(.infinity)])
    }
}
