import Foundation
import MMCore

/// Preserves the script's timing when spoken countdown audio is unavailable.
public actor SilentCountdownVoice: CountdownVoice {
    private let clock: any MMCore.Clock
    private var activeTurns: [UUID: Task<PlaybackResult, Never>] = [:]

    public init(clock: any MMCore.Clock = SystemClock()) {
        self.clock = clock
    }

    public func isReady() async -> Bool { true }

    public func play(_ phrase: PhotoPhrase, turnID: UUID, interruptible: Bool) async -> PlaybackResult {
        guard activeTurns[turnID] == nil, !Task.isCancelled else { return .stopped }

        let clock = clock
        let wait = Task<PlaybackResult, Never> {
            do {
                try Task.checkCancellation()
                try await clock.sleep(for: phrase.nominalDuration)
                try Task.checkCancellation()
                return .completed
            } catch {
                return .stopped
            }
        }
        activeTurns[turnID] = wait
        // Keep the ID registered until this call finishes, even after stop cancels the wait.
        defer { activeTurns.removeValue(forKey: turnID) }
        let result = await withTaskCancellationHandler {
            await wait.value
        } onCancel: {
            wait.cancel()
        }
        return Task.isCancelled || wait.isCancelled ? .stopped : result
    }

    public func stop(turnID: UUID) async {
        activeTurns[turnID]?.cancel()
    }
}
