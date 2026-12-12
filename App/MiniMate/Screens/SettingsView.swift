import Foundation
import MMConversation
import MMSecurity
import SwiftUI

struct SettingsView: View {
    @Environment(AppComposition.self) private var composition

    private let debugScene: AvatarScene?

    @State private var profilesByRole: [ProviderRole: [ProviderProfile]] = [:]
    @State private var activeIDByRole: [ProviderRole: UUID] = [:]
    @State private var statusesByID: [UUID: CredentialStatus] = [:]
    @State private var editorContext: EditorContext?
    @State private var errorMessage: String?
    @State private var memorySummaryText = "暂无"
    @State private var songBookSummaryText = "暂无"
    @State private var isShowingHiddenDebugPanel = false

    init(debugScene: AvatarScene? = nil) {
        self.debugScene = debugScene
    }

    private struct EditorContext: Identifiable {
        let id = UUID()
        let role: ProviderRole
        let existing: ProviderProfile?
    }

    var body: some View {
        List {
            if let loadError = composition.profileStoreLoadError {
                Section {
                    Label("配置读取异常，已暂用临时内存模式：\(loadError)", systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            ForEach(ProviderRole.allCases) { role in
                roleSection(for: role)
            }

            Section("记忆") {
                NavigationLink {
                    MemoryView()
                } label: {
                    LabeledContent("记忆", value: memorySummaryText)
                }
            }

            Section("预合成短句") {
                NavigationLink {
                    PresetPhrasesView()
                } label: {
                    LabeledContent("预合成短句", value: presetCacheSummaryText)
                }
            }

            Section("小瓜的歌本") {
                NavigationLink {
                    SongBookView()
                } label: {
                    LabeledContent("小瓜的歌本", value: songBookSummaryText)
                }
            }

            Section("关于") {
                LabeledContent("版本", value: appVersionText)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 3) {
                        guard debugScene != nil else { return }
                        isShowingHiddenDebugPanel = true
                    }
            }
        }
        .navigationTitle("设置")
        .onAppear(perform: refresh)
        .task(id: composition.memoryRevision) {
            refreshMemorySummary()
        }
        .sheet(item: $editorContext) { context in
            ProviderProfileEditorSheet(
                role: context.role,
                existing: context.existing,
                onSaved: {
                    let previousActiveTTSID = activeIDByRole[.emotionalTTS]
                    refresh()
                    if context.role == .realtimeBrain {
                        composition.reloadMemoryProvider()
                        composition.recoverMemory()
                    } else if context.role == .emotionalTTS {
                        let newActiveTTSID = activeIDByRole[.emotionalTTS]
                        let activeChangedOrEdited = (newActiveTTSID != previousActiveTTSID)
                            || (context.existing != nil && context.existing?.id == newActiveTTSID)
                        if activeChangedOrEdited {
                            composition.refreshPresetCacheStatus(
                                preloadIfReady: true,
                                autoSynthesizeIfNeeded: true,
                                resetAutoAttempt: true
                            )
                        }
                    } else if context.role == .songRenderer {
                        composition.reloadSongProvider()
                    }
                }
            )
            .environment(composition)
        }
        .fullScreenCover(isPresented: $isShowingHiddenDebugPanel) {
            if let debugScene {
                NavigationStack {
                    AvatarDebugPanel(scene: debugScene)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("关闭") {
                                    isShowingHiddenDebugPanel = false
                                }
                            }
                        }
                }
                .environment(composition)
                .task {
                    await debugScene.startPerception()
                    await debugScene.startConversation()
                }
                .onDisappear {
                    debugScene.stopPerception()
                    Task {
                        await debugScene.stopConversation()
                    }
                }
            }
        }
        .onChange(of: isShowingHiddenDebugPanel) { _, presented in
            debugScene?.setDebugPanelPresented(presented)
        }
        .alert("操作失败", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    @ViewBuilder
    private func roleSection(for role: ProviderRole) -> some View {
        let profiles = profilesByRole[role] ?? []
        let activeID = activeIDByRole[role]

        Section {
            if profiles.isEmpty {
                Text("尚未添加配置")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(profiles) { profile in
                    ProfileRow(
                        profile: profile,
                        driverName: driverDisplayName(for: profile.driverID),
                        credentialStatus: statusesByID[profile.id],
                        isActive: activeID == profile.id,
                        onSelect: { setActive(profile) },
                        onEdit: { editorContext = EditorContext(role: role, existing: profile) }
                    )
                }
                .onDelete { offsets in
                    deleteProfiles(at: offsets, in: profiles)
                }
            }

            Button {
                editorContext = EditorContext(role: role, existing: nil)
            } label: {
                Label(addButtonTitle(for: role), systemImage: "plus.circle")
            }
        } header: {
            Text(role.displayTitle)
        } footer: {
            Text(role.purposeDescription)
        }
    }

    private func addButtonTitle(for role: ProviderRole) -> String {
        switch role {
        case .realtimeBrain:
            "添加对话大脑配置"
        case .emotionalTTS:
            "添加声音合成配置"
        case .songRenderer:
            "添加歌声生成配置"
        }
    }

    private func driverDisplayName(for driverID: String) -> String {
        composition.providerRegistry.descriptor(id: driverID)?.displayName ?? driverID
    }

    private var presetCacheSummaryText: String {
        switch composition.presetCacheStatus {
        case .ready:
            return "已就绪"
        case .missing:
            return "未生成"
        case .partial(let done, let total):
            return "\(done)/\(total)"
        case .stale:
            return "已过期"
        }
    }

    private var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(version) (\(build))"
    }

    private func setActive(_ profile: ProviderProfile) {
        let previousActiveID = activeIDByRole[profile.role]
        do {
            try composition.profileStore.setActive(id: profile.id, for: profile.role)
            refresh()
            if profile.role == .realtimeBrain {
                composition.reloadMemoryProvider()
                composition.recoverMemory()
            } else if profile.role == .emotionalTTS, profile.id != previousActiveID {
                composition.refreshPresetCacheStatus(
                    preloadIfReady: true,
                    autoSynthesizeIfNeeded: true,
                    resetAutoAttempt: true
                )
            } else if profile.role == .songRenderer {
                composition.reloadSongProvider()
            }
        } catch {
            errorMessage = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func deleteProfiles(at offsets: IndexSet, in profiles: [ProviderProfile]) {
        let previousActiveTTSID = activeIDByRole[.emotionalTTS]
        var affectedRealtimeBrain = false
        var affectedSongRenderer = false
        var deletedActiveEmotionalTTS = false
        defer {
            refresh()
            if affectedRealtimeBrain {
                composition.reloadMemoryProvider()
            } else if affectedSongRenderer {
                composition.reloadSongProvider()
            }
            let newActiveTTSID = activeIDByRole[.emotionalTTS]
            if deletedActiveEmotionalTTS || newActiveTTSID != previousActiveTTSID {
                composition.refreshPresetCacheStatus(
                    preloadIfReady: true,
                    autoSynthesizeIfNeeded: true,
                    resetAutoAttempt: true
                )
            }
        }
        do {
            for index in offsets {
                let profile = profiles[index]
                if profile.role == .realtimeBrain {
                    affectedRealtimeBrain = true
                } else if profile.role == .songRenderer {
                    affectedSongRenderer = true
                } else if profile.role == .emotionalTTS, profile.id == previousActiveTTSID {
                    deletedActiveEmotionalTTS = true
                }
                // Delete Keychain credentials first so no orphaned secrets remain.
                try composition.credentialStore.delete(for: profile.id)
                try composition.profileStore.delete(id: profile.id)
            }
        } catch {
            errorMessage = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func refresh() {
        var nextProfiles: [ProviderRole: [ProviderProfile]] = [:]
        var nextActive: [ProviderRole: UUID] = [:]
        var nextStatuses: [UUID: CredentialStatus] = [:]

        for role in ProviderRole.allCases {
            let list = composition.profileStore.profiles(for: role)
            nextProfiles[role] = list
            if let active = composition.profileStore.activeProfileID(for: role) {
                nextActive[role] = active
            }
            for profile in list {
                nextStatuses[profile.id] = composition.credentialStore.status(for: profile.id)
            }
        }

        profilesByRole = nextProfiles
        activeIDByRole = nextActive
        statusesByID = nextStatuses
        refreshMemorySummary()
        refreshSongBookSummary()
    }

    private func refreshSongBookSummary() {
        guard let store = composition.songBookStore else {
            songBookSummaryText = "不可用"
            return
        }
        do {
            let count = try store.list().count
            songBookSummaryText = count > 0 ? "\(count) 首" : "暂无"
        } catch {
            songBookSummaryText = "不可用"
        }
    }

    private func refreshMemorySummary() {
        guard composition.isMemoryStoreAvailable else {
            memorySummaryText = "不可用"
            return
        }
        do {
            let counts = try composition.memoryTableCounts()
            if counts.facts > 0 {
                memorySummaryText = "\(counts.facts) 条事实"
            } else if !counts.isEmpty {
                memorySummaryText = "\(counts.turns) 轮对话"
            } else {
                memorySummaryText = "暂无"
            }
        } catch {
            memorySummaryText = "不可用"
        }
    }
}

private struct ProfileRow: View {
    let profile: ProviderProfile
    let driverName: String
    let credentialStatus: CredentialStatus?
    let isActive: Bool
    let onSelect: () -> Void
    let onEdit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: isActive ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(profile.name)
                                .font(.body)
                                .foregroundStyle(.primary)
                            if isActive {
                                Text("当前启用")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.15))
                                    .foregroundStyle(Color.accentColor)
                                    .clipShape(Capsule())
                            }
                        }
                        Text("\(driverName) · \(credentialStatus?.description ?? "未配置")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if profile.role == .realtimeBrain, let memoryModel = profile.memoryModelName {
                            Text("记忆模型：\(memoryModel)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button("编辑", action: onEdit)
                .font(.subheadline)
                .buttonStyle(.borderless)
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
            .environment(AppComposition(
                credentialStore: InMemoryCredentialStore(),
                profileStore: InMemoryProviderProfileStore(),
                providerRegistry: .makeDefault()
            ))
    }
}
