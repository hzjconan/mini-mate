import Foundation
import MMConversation
import MMCore
import MMPhoto

/// 拍照倒数语音适配器（005 Decision 2A + CV-1/CV-2/CV-3）。
/// 优先使用 004 `PresetPlayer` 经共享 `AudioIO` 播放（`emitsEmotion: false`，回声消除生效）；
/// 若预置缓存未就绪或当前不可播，则自动降级到 `SilentCountdownVoice` 保持节拍准确。
actor PresetCountdownVoice: CountdownVoice {
    private let presetPlayerProvider: @Sendable () async -> (any PresetPlayer)?
    private let silentFallback: SilentCountdownVoice
    private var activeBackendByTurn: [UUID: Backend] = [:]
    private var cancelledTurnIDs: Set<UUID> = []

    private enum Backend: Sendable {
        case preset(any PresetPlayer)
        case silent
    }

    init(
        clock: any MMCore.Clock = SystemClock(),
        presetPlayerProvider: @escaping @Sendable () async -> (any PresetPlayer)?
    ) {
        self.presetPlayerProvider = presetPlayerProvider
        self.silentFallback = SilentCountdownVoice(clock: clock)
    }

    func isReady() async -> Bool {
        guard let player = await presetPlayerProvider() else { return false }
        return await player.hasReadyPhrase(in: Self.category(for: .beat3))
    }

    func play(_ phrase: PhotoPhrase, turnID: UUID, interruptible: Bool) async -> PlaybackResult {
        defer {
            activeBackendByTurn.removeValue(forKey: turnID)
            cancelledTurnIDs.remove(turnID)
        }
        guard !Task.isCancelled, !cancelledTurnIDs.contains(turnID) else {
            return .stopped
        }

        let category = Self.category(for: phrase)
        if let player = await presetPlayerProvider() {
            guard !Task.isCancelled, !cancelledTurnIDs.contains(turnID) else {
                return .stopped
            }
            if await player.hasReadyPhrase(in: category) {
                guard !Task.isCancelled, !cancelledTurnIDs.contains(turnID) else {
                    return .stopped
                }
                activeBackendByTurn[turnID] = .preset(player)
                if let playback = await player.play(
                    category: category,
                    turnID: turnID,
                    interruptible: interruptible,
                    emitsEmotion: false
                ) {
                    return playback.result
                }
            }
        }

        guard !Task.isCancelled, !cancelledTurnIDs.contains(turnID) else {
            return .stopped
        }
        activeBackendByTurn[turnID] = .silent
        return await silentFallback.play(phrase, turnID: turnID, interruptible: interruptible)
    }

    func stop(turnID: UUID) async {
        cancelledTurnIDs.insert(turnID)
        guard let backend = activeBackendByTurn[turnID] else { return }
        switch backend {
        case .preset(let player):
            await player.stop(turnID: turnID)
        case .silent:
            await silentFallback.stop(turnID: turnID)
        }
    }

    private static func category(for phrase: PhotoPhrase) -> String {
        "photo.\(phrase.rawValue)"
    }
}
