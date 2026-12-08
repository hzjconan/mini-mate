import AVFoundation
import MMConversation
import MMCore
import SwiftUI

/// 设置页轻量只播试听播放器：严禁启动 VPIO / `AVAudioEngineIO` 或请求麦克风权限。
@MainActor
@Observable
private final class PresetAuditionPlayer: NSObject {
    private(set) var playingPhraseID: String?
    private(set) var lastErrorMessage: String?

    #if os(iOS)
    @ObservationIgnored private var player: AVAudioPlayer?
    #endif

    func toggle(phraseID: String, url: URL) {
        if playingPhraseID == phraseID {
            stop()
            return
        }
        play(phraseID: phraseID, url: url)
    }

    func play(phraseID: String, url: URL) {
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
                self.playingPhraseID = phraseID
            } else {
                self.lastErrorMessage = "无法开始试听音频。"
            }
        } catch {
            self.lastErrorMessage = SecretRedactor.sanitizedErrorMessage(error)
        }
        #else
        playingPhraseID = nil
        #endif
    }

    func stop() {
        #if os(iOS)
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        #endif
        playingPhraseID = nil
    }
}

#if os(iOS)
extension PresetAuditionPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finishedID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.player, ObjectIdentifier(current) == finishedID else { return }
            self.stop()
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

struct PresetPhrasesView: View {
    @Environment(AppComposition.self) private var composition
    @State private var auditionPlayer = PresetAuditionPlayer()
    @State private var durationsByID: [String: TimeInterval] = [:]
    @State private var auditionLoadTask: Task<Void, Never>?
    @State private var isDisappeared = false

    private var catalog: PresetCatalog {
        composition.presetCacheStore.catalog
    }

    var body: some View {
        List {
            statusSection
            phraseSections
        }
        .navigationTitle("预合成短句")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isDisappeared = false
            composition.refreshPresetCacheStatus(preloadIfReady: true)
        }
        .task(id: composition.presetCacheRevision) {
            await loadDurations()
        }
        .onDisappear {
            isDisappeared = true
            auditionLoadTask?.cancel()
            auditionLoadTask = nil
            auditionPlayer.stop()
        }
    }

    private var statusSection: some View {
        Section("缓存状态") {
            LabeledContent("当前状态") {
                HStack(spacing: 6) {
                    Image(systemName: statusIcon)
                        .foregroundStyle(statusColor)
                    Text(statusTitle)
                        .foregroundStyle(statusColor)
                }
            }

            LabeledContent("当前声音配置", value: composition.activeTTSProfileSummary())
            LabeledContent("短句总数", value: "\(catalog.phrases.count) 条")

            if composition.presetCacheStatus == .ready {
                LabeledContent("已预加载内存", value: "\(composition.preloadedPresetCount) / \(catalog.phrases.count)")
            }

            if composition.isSynthesizingPresets, let progress = composition.presetSynthesisProgress {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(
                        value: Double(progress.completed),
                        total: Double(max(1, progress.total))
                    )
                    HStack {
                        Text("正在生成 \(progress.completed) / \(progress.total)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let text = progress.currentPhraseText, !text.isEmpty {
                            Text(text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            if let detail = statusDetailText {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let error = composition.presetSynthesisError, !error.isEmpty {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }

            if let auditionError = auditionPlayer.lastErrorMessage, !auditionError.isEmpty {
                Text(auditionError)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }

            if composition.isSynthesizingPresets {
                Button(role: .destructive) {
                    composition.cancelPresetSynthesis()
                } label: {
                    Label("取消生成", systemImage: "xmark.circle")
                }
            } else {
                Button {
                    auditionPlayer.stop()
                    composition.startPresetSynthesis()
                } label: {
                    Label(primaryActionTitle, systemImage: "waveform.badge.plus")
                }
                .disabled(composition.currentPresetCacheIdentity() == nil)
            }
        }
    }

    private var phraseSections: some View {
        ForEach(catalog.orderedCategories, id: \.self) { category in
            let phrases = catalog.phrases(in: category)
            Section(categoryDisplayName(category)) {
                ForEach(phrases) { phrase in
                    phraseRow(phrase)
                }
            }
        }
    }

    private func phraseRow(_ phrase: PresetPhrase) -> some View {
        let isPlaying = auditionPlayer.playingPhraseID == phrase.id
        let isReady = composition.presetCacheStatus == .ready
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(phrase.text)
                    .font(.body)
                HStack(spacing: 8) {
                    Text(phrase.emotion.rawValue)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.14), in: Capsule())
                    if let duration = durationsByID[phrase.id], duration.isFinite, duration > 0 {
                        Text(String(format: "%.2fs", duration))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(phrase.id)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Button {
                auditionLoadTask?.cancel()
                if isPlaying {
                    auditionPlayer.stop()
                } else {
                    auditionLoadTask = Task { @MainActor in
                        guard let url = await composition.presetAudioFileURL(for: phrase.id),
                              !Task.isCancelled,
                              !isDisappeared
                        else { return }
                        auditionPlayer.toggle(phraseID: phrase.id, url: url)
                    }
                }
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .disabled(!isReady || composition.isSynthesizingPresets)
            .accessibilityLabel(isPlaying ? "停止试听" : "试听 \(phrase.text)")
        }
        .padding(.vertical, 2)
    }

    private func loadDurations() async {
        guard composition.presetCacheStatus == .ready else {
            durationsByID = [:]
            return
        }
        var next: [String: TimeInterval] = [:]
        for phrase in catalog.phrases {
            if let duration = await composition.presetDuration(for: phrase.id) {
                next[phrase.id] = duration
            }
        }
        durationsByID = next
    }

    private var primaryActionTitle: String {
        switch composition.presetCacheStatus {
        case .missing:
            return "生成预合成短句"
        case .ready, .stale, .partial:
            return "重新生成"
        }
    }

    private var statusTitle: String {
        switch composition.presetCacheStatus {
        case .ready:
            return "已就绪"
        case .missing:
            return "尚未生成"
        case .partial(let done, let total):
            return "部分完成（\(done)/\(total)）"
        case .stale(let reason):
            switch reason {
            case .vendorChanged: return "已过期（语音服务已切换）"
            case .voiceChanged: return "已过期（音色已变更）"
            case .catalogVersionChanged: return "已过期（短句清单已更新）"
            case .profileUnavailable: return "已过期（未启用语音配置）"
            case .corrupted: return "缓存损坏，需重新生成"
            }
        }
    }

    private var statusDetailText: String? {
        switch composition.presetCacheStatus {
        case .ready:
            return "在线响应较慢时会自动用同音色垫场，断网离线时也会直接复用这些本地短句。"
        case .missing:
            return "一次性用当前情感语音生成全部 \(catalog.phrases.count) 条本地短句，用于首字垫场与离线回应。"
        case .stale:
            return "当前声音配置或短句清单已变化，重新生成前将自动跳过过期音频，避免音色不一致。"
        case .partial:
            return "部分音频尚未就绪，可重新生成以补全全部短句。"
        }
    }

    private var statusIcon: String {
        switch composition.presetCacheStatus {
        case .ready: return "checkmark.circle.fill"
        case .missing: return "circle.dashed"
        case .partial: return "arrow.triangle.2.circlepath.circle"
        case .stale: return "exclamationmark.triangle.fill"
        }
    }

    private var statusColor: Color {
        switch composition.presetCacheStatus {
        case .ready: return .green
        case .missing: return .secondary
        case .partial: return .blue
        case .stale: return .orange
        }
    }

    private func categoryDisplayName(_ category: String) -> String {
        switch category {
        case "greet": return "问候（greet）"
        case "bye": return "道别（bye）"
        case "backchannel": return "附和（backchannel）"
        case "filler": return "思考垫场（filler）"
        case "praise": return "夸奖回应（praise）"
        case "offlineNotice": return "断网提示（offlineNotice）"
        case "offlineFallback": return "离线兜底（offlineFallback）"
        case "reconnected": return "恢复联网（reconnected）"
        case "action.smile": return "动作 · 微笑（action.smile）"
        case "action.spin": return "动作 · 转圈（action.spin）"
        case "action.nod": return "动作 · 点头（action.nod）"
        case "action.wave": return "动作 · 挥手（action.wave）"
        case "action.heart": return "动作 · 比心（action.heart）"
        case "action.shyCover": return "动作 · 害羞捂脸（action.shyCover）"
        case "action.leanBack": return "动作 · 后仰惊讶（action.leanBack）"
        case "action.lookAround": return "动作 · 环顾（action.lookAround）"
        case "action.notice": return "动作 · 注意（action.notice）"
        case "action.thinking": return "动作 · 思考（action.thinking）"
        default: return category
        }
    }
}
