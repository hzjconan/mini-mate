import Foundation
import MMConversation
import MMCore
import SwiftUI

struct SongBookView: View {
    @Environment(AppComposition.self) private var composition

    @State private var songs: [SongRecord] = []
    @State private var totalBytes: Int64 = 0
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var isConfirmingClearAll = false
    @State private var auditionPlayer = AudioFileAuditionPlayer()

    private var storeAvailable: Bool {
        composition.songBookStore != nil
    }

    var body: some View {
        List {
            if !storeAvailable || loadError != nil {
                Section {
                    Label(loadError ?? "歌本存储不可用", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            } else if songs.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("还没有歌", systemImage: "music.note.list")
                    } description: {
                        Text("小瓜还没给你唱过歌，跟她说‘给我唱首歌’试试吧")
                    }
                    .padding(.vertical, 24)
                }
            } else {
                if let playbackError = auditionPlayer.lastErrorMessage, !playbackError.isEmpty {
                    Section {
                        Text(playbackError)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }

                Section {
                    ForEach(songs) { song in
                        songRow(song)
                    }
                    .onDelete(perform: deleteSongs)
                } footer: {
                    Text(storageFooterText)
                }

                Section {
                    Button("清空歌本", role: .destructive) {
                        isConfirmingClearAll = true
                    }
                }
            }
        }
        .navigationTitle("小瓜的歌本")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            auditionPlayer.onDidFinishPlaying = { finishedItemID in
                markPlaybackCompleted(itemID: finishedItemID)
            }
            reload()
        }
        .onDisappear {
            auditionPlayer.stop()
        }
        .alert("清空歌本？", isPresented: $isConfirmingClearAll) {
            Button("确认清空", role: .destructive) {
                clearAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("所有歌曲的录音与歌词都将永久删除，此操作不可撤销。小瓜的记忆不会受到影响。")
        }
        .alert("操作失败", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("好") { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    private func songRow(_ song: SongRecord) -> some View {
        let itemID = song.id.uuidString
        let isPlaying = auditionPlayer.playingItemID == itemID
        return HStack(spacing: 12) {
            NavigationLink {
                SongDetailView(song: song, auditionPlayer: auditionPlayer)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(song.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !song.completedOnce {
                            Text("没唱完")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(song.reasonLine)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(song.firstPerformedAt.formatted(date: .numeric, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 2)
            }

            Button {
                togglePlayback(for: song)
            } label: {
                Image(systemName: isPlaying ? "stop.circle.fill" : "play.circle")
                    .font(.title3)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(isPlaying ? "停止回听 \(song.title)" : "回听 \(song.title)")
        }
    }

    private var storageFooterText: String {
        let mb = Double(totalBytes) / (1024.0 * 1024.0)
        return String(format: "共 %d 首 · 占用 %.1f MB", songs.count, mb)
    }

    private func togglePlayback(for song: SongRecord) {
        let itemID = song.id.uuidString
        if auditionPlayer.playingItemID == itemID {
            auditionPlayer.stop()
            return
        }
        guard let store = composition.songBookStore else { return }
        do {
            let url = try store.audioURL(for: song.id)
            auditionPlayer.toggle(itemID: itemID, url: url)
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func markPlaybackCompleted(itemID: String) {
        guard let songID = UUID(uuidString: itemID),
              let store = composition.songBookStore
        else { return }
        do {
            try store.markPerformed(songID, at: composition.clock.now, completed: true)
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func reload() {
        guard let store = composition.songBookStore else {
            songs = []
            totalBytes = 0
            loadError = nil
            return
        }
        do {
            songs = try store.list()
            totalBytes = try store.totalBytes()
            loadError = nil
        } catch {
            songs = []
            totalBytes = 0
            loadError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func deleteSongs(at offsets: IndexSet) {
        guard let store = composition.songBookStore else { return }
        do {
            for index in offsets {
                let song = songs[index]
                if auditionPlayer.playingItemID == song.id.uuidString {
                    auditionPlayer.stop()
                }
                try store.delete(song.id)
            }
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func clearAll() {
        guard let store = composition.songBookStore else { return }
        auditionPlayer.stop()
        do {
            try store.deleteAll()
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }
}

private struct SongDetailView: View {
    @Environment(AppComposition.self) private var composition

    let auditionPlayer: AudioFileAuditionPlayer

    @State private var song: SongRecord
    @State private var existingMemoryIDs: Set<UUID> = []

    init(song: SongRecord, auditionPlayer: AudioFileAuditionPlayer) {
        self._song = State(initialValue: song)
        self.auditionPlayer = auditionPlayer
    }
    @State private var playbackError: String?
    #if DEBUG
    @State private var isProvenanceExpanded = false
    @State private var actualFileSHA256: String?
    #endif

    private var isPlaying: Bool {
        auditionPlayer.playingItemID == song.id.uuidString
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(song.title)
                            .font(.title3.weight(.semibold))
                        if !song.completedOnce {
                            Text("没唱完")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.16), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }

                    Button {
                        togglePlayback()
                    } label: {
                        Label(
                            isPlaying ? "停止回听" : "回听这首歌（\(formattedDuration(song.duration))）",
                            systemImage: isPlaying ? "stop.circle.fill" : "play.circle.fill"
                        )
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 2)

                    if let message = playbackError ?? auditionPlayer.lastErrorMessage, !message.isEmpty {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("首次演唱", value: formattedDate(song.firstPerformedAt))
                LabeledContent("最近演唱", value: formattedDate(song.lastPerformedAt))
                LabeledContent("灵感来源", value: sourceDescription(song.themeSource))
            }

            Section("歌词") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(song.lyrics.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.body)
                    }
                }
                .padding(.vertical, 4)
            }

            Section("写这首歌的原因") {
                Text(song.reasonLine)
                    .font(.body)
            }

            if !song.memoryReferences.isEmpty {
                Section("用到的记忆") {
                    ForEach(song.memoryReferences, id: \.memoryID) { ref in
                        if existingMemoryIDs.contains(ref.memoryID) {
                            Text(ref.contentSnapshot)
                                .font(.subheadline)
                        } else {
                            Text("相关记忆已删除")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            #if DEBUG
            Section {
                DisclosureGroup("技术溯源（DEBUG）", isExpanded: $isProvenanceExpanded) {
                    LabeledContent("创作模型", value: song.provenance.composerModel)
                    LabeledContent("提示词版本", value: song.provenance.promptVersion)
                    LabeledContent("歌声路线", value: song.provenance.rendererRouteID)
                    LabeledContent("音色", value: song.provenance.voiceID)
                    LabeledContent("主题键", value: song.themeKey)
                    LabeledContent("记录哈希") {
                        Text(song.provenance.audioSHA256)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                    if let actualFileSHA256 {
                        LabeledContent("文件实测哈希") {
                            Text(actualFileSHA256)
                                .font(.caption2.monospaced())
                                .foregroundStyle(actualFileSHA256 == song.provenance.audioSHA256 ? .green : .red)
                                .textSelection(.enabled)
                        }
                        LabeledContent(
                            "哈希校验",
                            value: actualFileSHA256 == song.provenance.audioSHA256 ? "一致" : "不一致"
                        )
                    }
                }
            }
            #endif
        }
        .navigationTitle(song.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            existingMemoryIDs = composition.existingMemoryFactIDs()
            #if DEBUG
            computeActualFileHash()
            #endif
        }
        .task(id: composition.memoryRevision) {
            existingMemoryIDs = composition.existingMemoryFactIDs()
        }
        .onChange(of: auditionPlayer.completionCount) {
            refreshSongFromStore()
        }
        .onDisappear {
            if isPlaying {
                auditionPlayer.stop()
            }
        }
    }

    private func togglePlayback() {
        playbackError = nil
        let itemID = song.id.uuidString
        if auditionPlayer.playingItemID == itemID {
            auditionPlayer.stop()
            return
        }
        guard let store = composition.songBookStore else { return }
        do {
            let url = try store.audioURL(for: song.id)
            auditionPlayer.toggle(itemID: itemID, url: url)
        } catch {
            playbackError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func refreshSongFromStore() {
        guard let store = composition.songBookStore,
              let updated = (try? store.list())?.first(where: { $0.id == song.id })
        else { return }
        song = updated
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }

    private func formattedDuration(_ duration: TimeInterval) -> String {
        let totalSeconds = max(0, Int(duration.rounded()))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        if minutes > 0 {
            return String(format: "%d:%02d", minutes, seconds)
        }
        return "\(seconds) 秒"
    }

    private func sourceDescription(_ source: SongThemeSource) -> String {
        switch source {
        case .explicit:
            return "你说想听"
        case .mood:
            return "照顾你那天的心情"
        case .memory:
            return "想起你说过的事"
        case .ambient:
            return "今天是特别的日子"
        case .preference:
            return "随手为你写的"
        }
    }

    #if DEBUG
    private func computeActualFileHash() {
        guard let store = composition.songBookStore,
              let url = try? store.audioURL(for: song.id),
              let data = try? Data(contentsOf: url)
        else {
            actualFileSHA256 = nil
            return
        }
        actualFileSHA256 = SongAudioHash.sha256Hex(of: data)
    }
    #endif
}
