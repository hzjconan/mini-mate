import MMConversation
import MMCore
import MMMemory
import MMSecurity
import SwiftUI

struct TreasureBoxView: View {
    private enum FilterOption: String, CaseIterable, Identifiable {
        case all = "全部"
        case joke = "笑话"
        case story = "短故事"
        case brainTeaser = "脑筋急转弯"
        case riddle = "谜语"
        case disabled = "已停用"

        var id: String { rawValue }
    }

    @Environment(AppComposition.self) private var composition

    @State private var snapshot: TreasureSnapshot?
    @State private var eventCount = 0
    @State private var selectedFilter: FilterOption = .all
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var isConfirmingClear = false

    private var canUseStore: Bool {
        composition.isMemoryStoreAvailable && loadError == nil
    }

    private var filteredItems: [TreasureItemSnapshot] {
        guard let items = snapshot?.items else { return [] }
        switch selectedFilter {
        case .all:
            return items
        case .joke:
            return items.filter { $0.kind == .joke }
        case .story:
            return items.filter { $0.kind == .story }
        case .brainTeaser:
            return items.filter { $0.kind == .brainTeaser }
        case .riddle:
            return items.filter { $0.kind == .riddle }
        case .disabled:
            return items.filter { $0.recallPolicy == .disabled }
        }
    }

    private var disabledFreshMarkers: [TreasureDeliverySnapshot] {
        (snapshot?.deliveries ?? []).filter(\.isDisabledMarker)
    }

    private var hasClearableTreasureData: Bool {
        guard let snapshot else { return false }
        return !snapshot.items.isEmpty
            || !snapshot.deliveries.isEmpty
            || !snapshot.preferences.isEmpty
            || snapshot.invitationState.pendingTreasureID != nil
            || snapshot.invitationState.lastSpokenAt != nil
    }

    var body: some View {
        List {
            if let bridge = composition.finalBridge {
                Section("自动收藏") {
                    if !canUseStore || !composition.finalCollectionReady {
                        Text(!canUseStore ? "记忆存储不可用" : "记忆整理未就绪")
                    } else {
                        TimelineView(.periodic(from: .now, by: 1)) { _ in
                            Text(bridge.status)
                        }
                    }
                    LabeledContent("有效经历关联", value: String(eventCount))
                    Text("新收藏的笑话和脑筋急转弯可能提炼出梗点。小瓜会把可自动使用的梗点发给实时模型，用于日常聊天。可在作品详情改为仅点名时讲或停用。")
                        .font(.footnote)
                    Text("新作品入库后，每件最多额外请求同一记忆模型一次。笑话发正文提取主体和梗点，故事发正文只提主体，脑筋急转弯发题面和谜底只提梗点，谜语不发。点名找回时每次可能另发问句一次，可能产生费用。已有收藏不补发。")
                        .font(.footnote)
                    #if DEBUG
                    Text("空闲 15 秒后自动整理。Debug 也可点设置齿轮提前触发。每批可能将获准的用户原话（含闲聊）再发给同一记忆模型一次，可能产生额外费用。「别记这个」「取消收藏」等指令也会交给同一模型判断，所指的合格作品保存为停用。重启时未完成整理的对话也可能补收，先前未保存的口头限制无法恢复，补收作品最多仅点名时讲。普通记忆和摘要备份不受影响。")
                        .font(.footnote)
                    #else
                    Text("空闲 15 秒后自动整理，重启时也会整理未完成的对话。每批可能将你的原话再发给同一记忆模型一次，可能产生额外费用。重启后无法恢复未保存的口头限制，补收的作品仅点名时讲。")
                        .font(.footnote)
                    #endif
                }
                #if DEBUG
                Section {
                    Picker("普通点播试用", selection: Binding(
                        get: { composition.treasureRecallTrial },
                        set: { composition.treasureRecallTrial = $0 }
                    )) {
                        Text("正常抽样").tag(TreasureRecallTrial.normal)
                        Text("随机抽样（跳过冷却）").tag(TreasureRecallTrial.skipCooldown)
                        Text("优先复述（跳过冷却）").tag(TreasureRecallTrial.preferReplay)
                    }
                    if let report = composition.treasureRecallReport {
                        let mode = switch report.mode {
                        case .normal: "正常抽样"
                        case .skipCooldown: "随机抽样（跳过冷却）"
                        case .preferReplay: "优先复述（跳过冷却）"
                        }
                        LabeledContent("上一会话实际档位", value: mode)
                        VStack(alignment: .leading, spacing: 5) {
                            Text("最近三轮 · 最新在前").foregroundStyle(.secondary)
                            let lines = report.lines
                            if lines.isEmpty { Text("没有可显示的在线轮次") }
                            ForEach(lines.indices, id: \.self) { index in
                                Text(lines[index])
                            }
                        }
                        .font(.footnote)
                    }
                } footer: {
                    Text("返回小瓜页面后生效，重启后恢复正常抽样。优先复述需要收到点播信号，仍会排除小瓜最近两次同类点播用过的作品。上次同类点播已复述时，这次会换新。")
                }
                #endif
            } else {
                Text("当前未开放自动收藏。")
            }
            Section {
                if canUseStore, let snapshot {
                    Toggle(
                        "允许小瓜主动邀请",
                        isOn: Binding(
                            get: { snapshot.invitationState.isAllowed },
                            set: { updateInvitationsAllowed($0) }
                        )
                    )
                }
            } header: {
                Text("功能控制")
            } footer: {
                Text("删除作品会解除经历关联，普通记录和摘要仍保留。作品及关联不随记忆备份导出或导入。本机删除不会影响已有的外部备份。")
            }

            if !composition.isMemoryStoreAvailable || loadError != nil {
                Section {
                    Label(
                        loadError ?? "百宝箱存储不可用",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            } else if snapshot != nil {
                Section {
                    Picker("分类筛选", selection: $selectedFilter) {
                        ForEach(FilterOption.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    .pickerStyle(.menu)
                }

                Section("收藏列表（\(filteredItems.count)）") {
                    if filteredItems.isEmpty {
                        Text("当前分类下还没有收藏")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(filteredItems) { item in
                            NavigationLink {
                                TreasureDetailView(
                                    itemID: item.id,
                                    initialItem: item,
                                    libraryVersion: snapshot?.libraryVersion ?? 0
                                )
                            } label: {
                                itemRow(item)
                            }
                        }
                        .onDelete(perform: deleteItems)
                    }
                }

                if !disabledFreshMarkers.isEmpty {
                    Section {
                        ForEach(disabledFreshMarkers) { marker in
                            disabledMarkerRow(marker)
                        }
                        .onDelete(perform: deleteDisabledMarkers)
                    } header: {
                        Text("已禁讲的新作（\(disabledFreshMarkers.count)）")
                    } footer: {
                        Text("仅保留已播内容的简短线索和禁讲标记，不保存全文。")
                    }
                }
            }

            Section {
                Button("清空百宝箱", role: .destructive) {
                    isConfirmingClear = true
                }
                .disabled(!canUseStore || !hasClearableTreasureData)
            } header: {
                Text("数据管理")
            } footer: {
                Text("仅清空百宝箱收藏、播放历史与禁讲标记，不影响普通对话与长期记忆，并保留关闭主动邀请的设置。")
            }
        }
        .navigationTitle("小瓜的百宝箱")
        .task(id: "\(composition.treasureRevision)-\(composition.memoryRevision)") {
            reload()
        }
        .alert("清空百宝箱？", isPresented: $isConfirmingClear) {
            Button("确认清空", role: .destructive) {
                clearTreasureBox()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除百宝箱中的全部收藏、播放历史和禁讲标记，不影响普通记忆，且保留关闭主动邀请的设置。此操作不可撤销。")
        }
        .alert("操作失败", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("刷新") {
                actionError = nil
                reload()
            }
            Button("好", role: .cancel) {
                actionError = nil
            }
        } message: {
            Text(actionError ?? "")
        }
    }

    private func itemRow(_ item: TreasureItemSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.title)
                    .font(.body)
                    .foregroundStyle(item.recallPolicy == .disabled ? .secondary : .primary)
                    .lineLimit(1)
                Spacer()
                policyBadge(item.recallPolicy)
            }
            HStack(spacing: 8) {
                Text(item.kind.displayName)
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12))
                    .foregroundStyle(Color.accentColor)
                    .clipShape(Capsule())
                Text(item.isExplicitlyUserOriginal ? "你原创的" : "你分享的")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func disabledMarkerRow(_ marker: TreasureDeliverySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(TreasureMarkerTitle.displayTitle(marker.safeShortTitle))
                .font(.body)
            HStack(spacing: 8) {
                Text(marker.kind.displayName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(marker.startedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func policyBadge(_ policy: RecallPolicy) -> some View {
        let (title, color): (String, Color) = switch policy {
        case .automatic: ("自动重温", .green)
        case .explicitOnly: ("仅点名时讲", .blue)
        case .disabled: ("已停用", .secondary)
        }
        return Text(title)
            .font(.caption2)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.14))
            .foregroundStyle(color)
            .clipShape(Capsule())
    }

    private func reload() {
        guard composition.isMemoryStoreAvailable else {
            snapshot = nil
            loadError = "百宝箱存储不可用"
            return
        }
        do {
            snapshot = try composition.treasureManagementSnapshot()
            if composition.finalBridge != nil { eventCount = try composition.treasureEventCount() }
            loadError = nil
        } catch {
            snapshot = nil
            loadError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func updateInvitationsAllowed(_ allowed: Bool) {
        do {
            try composition.setTreasureInvitationsAllowed(allowed)
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func deleteItems(at offsets: IndexSet) {
        guard let version = snapshot?.libraryVersion else { return }
        let targets = offsets.map { filteredItems[$0] }
        do {
            var currentVersion = version
            for item in targets {
                try composition.deleteTreasure(id: item.id, expectedLibraryVersion: currentVersion)
                currentVersion += 1
            }
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func deleteDisabledMarkers(at offsets: IndexSet) {
        guard let version = snapshot?.libraryVersion else { return }
        let targets = offsets.map { disabledFreshMarkers[$0] }
        do {
            var currentVersion = version
            for marker in targets {
                try composition.deleteTreasureDelivery(playID: marker.playID, expectedLibraryVersion: currentVersion)
                currentVersion += 1
            }
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func clearTreasureBox() {
        do {
            try composition.clearTreasureBox()
            reload()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }
}

private struct TreasureDetailView: View {
    @Environment(AppComposition.self) private var composition
    @Environment(\.dismiss) private var dismiss

    let itemID: UUID
    @State private var item: TreasureItemSnapshot
    @State private var libraryVersion: Int64
    @State private var isAnswerRevealed = false
    @State private var isConfirmingDelete = false
    @State private var actionError: String?

    init(itemID: UUID, initialItem: TreasureItemSnapshot, libraryVersion: Int64) {
        self.itemID = itemID
        self._item = State(initialValue: initialItem)
        self._libraryVersion = State(initialValue: libraryVersion)
    }

    private var restoreTargetDescription: String {
        if item.policyBeforeDisable == .automatic {
            return "自动重温"
        }
        return "仅点名时讲"
    }

    var body: some View {
        List {
            Section("基本信息") {
                LabeledContent("类型", value: item.kind.displayName)
                LabeledContent("来源", value: item.isExplicitlyUserOriginal ? "你原创的" : "你分享的")
                LabeledContent("记录时间", value: item.createdAt.formatted(date: .abbreviated, time: .shortened))
                if let lastUsedAt = item.lastUsedAt {
                    LabeledContent("最近重温", value: lastUsedAt.formatted(date: .abbreviated, time: .shortened))
                }
                if item.kind.requiresAnswer, let result = item.lastChallengeResult {
                    let who = result.challenger == .assistant ? "你" : "小瓜"
                    LabeledContent("最近挑战", value: who + (result.guessedCorrectly ? "猜对了" : "没猜中"))
                }
                LabeledContent("策略版本", value: item.assessmentStrategyVersion.isEmpty ? "待复评" : item.assessmentStrategyVersion)
            }

            Section("梗点") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("作品 ID（梗点 ID）").font(.caption).foregroundStyle(.secondary)
                    Text(item.id.uuidString).font(.footnote.monospaced()).textSelection(.enabled)
                }
                if let gag = item.gag {
                    if item.kind.requiresAnswer {
                        DisclosureGroup("查看梗点（含谜底）") { Text(gag) }
                    } else {
                        Text(gag)
                    }
                } else {
                    Text("这件作品没有提炼出的梗点。").foregroundStyle(.secondary)
                }
            }

            #if DEBUG
            Section("检索线索 K") {
                if item.kind.requiresAnswer {
                    Text("谜语和脑筋急转弯暂不生成检索线索。")
                        .foregroundStyle(.secondary)
                } else {
                    LabeledContent("主体", value: item.lookupSubject ?? "未记录")
                    LabeledContent("类型", value: item.kind.rawValue)
                    LabeledContent("首次收藏", value: item.createdAt.formatted(date: .numeric, time: .standard))
                }
            }
            #endif

            Section("内容") {
                Text(item.body)
                    .font(.body)

                if let hint = item.hint, !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    LabeledContent("提示", value: hint)
                }

                if item.kind.requiresAnswer, let answer = item.answer, !answer.isEmpty {
                    if isAnswerRevealed {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("答案")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(answer)
                                .font(.body)
                            Button("收起答案") {
                                isAnswerRevealed = false
                            }
                            .font(.caption)
                        }
                    } else {
                        Button("点击查看答案") {
                            isAnswerRevealed = true
                        }
                    }
                }
            }

            Section("使用范围") {
                if item.recallPolicy == .disabled {
                    Text("当前已停用，小瓜不会再主动或点名讲这条内容。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("恢复使用（恢复为「\(restoreTargetDescription)」）") {
                        restoreItem()
                    }
                } else {
                    if item.recallPolicy == .automatic, let hint = composition.suggestedGagLimit,
                       hint.key.id == item.id, hint.key.revision == item.revision {
                        Text(hint.policy == .disabled
                             ? "要停用这个梗和原作吗？可在下方选择停用，当前设置尚未改变。"
                             : "不喜欢这个梗？可在下方选择「仅点名时讲」，当前设置尚未改变。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Picker(
                        "重温范围",
                        selection: Binding(
                            get: { item.recallPolicy },
                            set: { updatePolicy($0) }
                        )
                    ) {
                        Text("自动重温").tag(RecallPolicy.automatic)
                        Text("仅点名时讲").tag(RecallPolicy.explicitOnly)
                    }
                    .pickerStyle(.segmented)

                    Button("以后别讲（停用）", role: .destructive) {
                        updatePolicy(.disabled)
                    }
                }
            }

            Section {
                Button("删除这条收藏", role: .destructive) {
                    isConfirmingDelete = true
                }
            }
        }
        .navigationTitle(item.title)
        .task(id: composition.treasureRevision) {
            refreshFromStore()
        }
        .alert("删除这条收藏？", isPresented: $isConfirmingDelete) {
            Button("确认删除", role: .destructive) {
                deleteItem()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后将同时清理这条收藏的关联播放记录，且不可撤销。")
        }
        .alert("操作失败", isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button("刷新") {
                actionError = nil
                refreshFromStore()
            }
            Button("好", role: .cancel) {
                actionError = nil
            }
        } message: {
            Text(actionError ?? "")
        }
    }

    private func refreshFromStore() {
        do {
            let snap = try composition.treasureManagementSnapshot()
            libraryVersion = snap.libraryVersion
            if let updated = snap.items.first(where: { $0.id == itemID }) {
                item = updated
            } else {
                dismiss()
            }
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func updatePolicy(_ policy: RecallPolicy) {
        do {
            try composition.updateTreasureRecallPolicy(
                id: itemID,
                policy: policy,
                expectedLibraryVersion: libraryVersion
            )
            refreshFromStore()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            refreshFromStore()
        }
    }

    private func restoreItem() {
        do {
            try composition.restoreTreasure(
                id: itemID,
                expectedLibraryVersion: libraryVersion
            )
            refreshFromStore()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            refreshFromStore()
        }
    }

    private func deleteItem() {
        do {
            try composition.deleteTreasure(
                id: itemID,
                expectedLibraryVersion: libraryVersion
            )
            dismiss()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            refreshFromStore()
        }
    }
}

#Preview {
    NavigationStack {
        TreasureBoxView()
            .environment(AppComposition(
                credentialStore: InMemoryCredentialStore(),
                profileStore: InMemoryProviderProfileStore(),
                providerRegistry: .makeDefault(),
                memoryStore: try? MemoryStore(inMemory: true),
                treasureSettingsStore: InMemoryTreasureSettingsStore(isEnabled: false)
            ))
    }
}
