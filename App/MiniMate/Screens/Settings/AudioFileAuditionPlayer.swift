import AVFoundation
import MMConversation
import MMCore
import Observation
import Foundation

/// 设置页轻量只播试听播放器：严禁启动 VPIO / `AVAudioEngineIO` 或请求麦克风权限。
/// 由预合成短句（PresetPhrasesView）与小瓜的歌本（SongBookView）共享。
@MainActor
@Observable
final class AudioFileAuditionPlayer: NSObject {
    private(set) var playingItemID: String?
    private(set) var lastErrorMessage: String?
    private(set) var completionCount: UInt64 = 0
    @ObservationIgnored var onDidFinishPlaying: (@MainActor (String) -> Void)?

    #if os(iOS)
    @ObservationIgnored private var player: AVAudioPlayer?
    #endif

    func toggle(itemID: String, url: URL) {
        if playingItemID == itemID {
            stop()
            return
        }
        play(itemID: itemID, url: url)
    }

    func play(itemID: String, url: URL) {
        stop()
        lastErrorMessage = nil
        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [])
            try session.setActive(true)
            let audioPlayer = try AVAudioPlayer(contentsOf: url)
            audioPlayer.delegate = self
            audioPlayer.prepareToPlay()
            if audioPlayer.play() {
                self.player = audioPlayer
                self.playingItemID = itemID
            } else {
                self.lastErrorMessage = "无法开始播放音频。"
            }
        } catch {
            self.lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
        }
        #else
        playingItemID = nil
        #endif
    }

    func stop() {
        #if os(iOS)
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        playingItemID = nil
    }
}

#if os(iOS)
extension AudioFileAuditionPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finishedID else { return }
            let finishedItemID = self.playingItemID
            self.stop()
            if flag, let finishedItemID {
                self.onDidFinishPlaying?(finishedItemID)
                self.completionCount &+= 1
            }
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let failedID = ObjectIdentifier(player)
        let message = error.map { SecretRedactor.sanitizedErrorMessage($0) } ?? "音频解码失败。"
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == failedID else { return }
            self.lastErrorMessage = message
            self.stop()
        }
    }
}
#endif
