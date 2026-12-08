import Foundation
import os
import MMAudio
import MMCore

public struct PresetPlayback: Sendable, Equatable {
    public let phrase: PresetPhrase
    public let result: PlaybackResult

    public init(phrase: PresetPhrase, result: PlaybackResult) {
        self.phrase = phrase
        self.result = result
    }
}

public protocol PresetPlayer: Sendable {
    func play(category: String, turnID: UUID, interruptible: Bool, emitsEmotion: Bool) async -> PresetPlayback?
    func stop(turnID: UUID) async
    func preload() async
    func hasReadyPhrase(in category: String) async -> Bool
}

public extension PresetPlayer {
    func play(
        category: String,
        turnID: UUID = UUID(),
        interruptible: Bool = true,
        emitsEmotion: Bool = true
    ) async -> PresetPlayback? {
        await play(category: category, turnID: turnID, interruptible: interruptible, emitsEmotion: emitsEmotion)
    }

    func hasReadyPhrase(in category: String) async -> Bool { true }
}

public final class DefaultPresetPlayer: PresetPlayer, @unchecked Sendable {
    private let cacheStore: PresetCacheStore
    private let audioIO: any AudioIO
    private let identityProvider: @Sendable () async -> PresetCacheIdentity?
    private let clock: any MMCore.Clock
    private let onEvent: (@Sendable (ConversationEvent) -> Void)?
    private let onPlayLatency: (@Sendable (TimeInterval) -> Void)?
    private let randomIndex: (@Sendable (Int) -> Int)?
    private let stoppedTurnIDs = OSAllocatedUnfairLock<Set<UUID>>(initialState: [])

    public init(
        cacheStore: PresetCacheStore,
        audioIO: any AudioIO,
        identityProvider: @escaping @Sendable () async -> PresetCacheIdentity?,
        clock: any MMCore.Clock = SystemClock(),
        onEvent: (@Sendable (ConversationEvent) -> Void)? = nil,
        onPlayLatency: (@Sendable (TimeInterval) -> Void)? = nil,
        randomIndex: (@Sendable (Int) -> Int)? = nil
    ) {
        self.cacheStore = cacheStore
        self.audioIO = audioIO
        self.identityProvider = identityProvider
        self.clock = clock
        self.onEvent = onEvent
        self.onPlayLatency = onPlayLatency
        self.randomIndex = randomIndex
    }

    public func preload() async {
        let identity = await identityProvider()
        _ = await cacheStore.preload(expected: identity)
    }

    public func hasReadyPhrase(in category: String) async -> Bool {
        let identity = await identityProvider()
        return await cacheStore.hasReadyPhrase(in: category, expected: identity)
    }

    public func play(
        category: String,
        turnID: UUID,
        interruptible: Bool,
        emitsEmotion: Bool
    ) async -> PresetPlayback? {
        let monoStart = ContinuousClock.now
        _ = clock.now.timeIntervalSince1970

        guard let selected = await cacheStore.selectPhrase(
            in: category,
            requirePreloadedAudio: true,
            randomIndex: randomIndex
        ),
        let chunk = selected.audio
        else {
            return nil
        }

        _ = stoppedTurnIDs.withLock { $0.remove(turnID) }

        if emitsEmotion {
            onEvent?(.assistantEmotion(selected.phrase.emotion))
        }

        await audioIO.enqueue(chunk, turnID: turnID, interruptible: interruptible)
        let elapsedDuration = monoStart.duration(to: ContinuousClock.now)
        let elapsedSeconds = Double(elapsedDuration.components.seconds)
            + Double(elapsedDuration.components.attoseconds) / 1e18
        onPlayLatency?(max(0, elapsedSeconds))

        let audioResult = await withTaskCancellationHandler {
            await audioIO.waitForTurnPlaybackResult(turnID)
        } onCancel: {
            _ = self.stoppedTurnIDs.withLock { $0.insert(turnID) }
            Task { [weak self] in
                await self?.audioIO.cancel(turnID: turnID)
            }
        }

        let wasStopped = stoppedTurnIDs.withLock { $0.remove(turnID) != nil }
        let finalResult: PlaybackResult = (audioResult == .stopped || wasStopped || Task.isCancelled)
            ? .stopped
            : .completed
        return PresetPlayback(phrase: selected.phrase, result: finalResult)
    }

    public func stop(turnID: UUID) async {
        _ = stoppedTurnIDs.withLock { $0.insert(turnID) }
        await audioIO.cancel(turnID: turnID)
    }
}
