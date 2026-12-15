import MMConversation
import MMMemory
import MMSecurity
import SwiftUI
import UniformTypeIdentifiers

struct MemoryView: View {
    @Environment(AppComposition.self) private var composition

    @State private var snapshot: MemoryManagementSnapshot?
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var noticeTitle: String?
    @State private var noticeMessage: String?
    @State private var isConfirmingClearAll = false
    @State private var isConfirmingExport = false
    @State private var isPresentingExporter = false
    @State private var exportDocument: MemoryArchiveDocument?
    @State private var exportFilename = "MiniMate-Memory.json"
    @State private var isPresentingImporter = false
    @State private var pendingImportArchive: MemoryArchive?

    private var canUseStore: Bool {
        composition.isMemoryStoreAvailable && loadError == nil
    }

    private var canExport: Bool {
        canUseStore && (snapshot?.hasExportableMemory ?? false)
    }

    var body: some View {
        List {
            if composition.isAcceptanceLibrary {
                Label("验收库 · 仅使用合成素材", systemImage: "testtube.2")
            }
            Section {
                NavigationLink {
                    TreasureBoxView()
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("小瓜的百宝箱")
                        Text(treasureSummarySubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if !composition.isMemoryStoreAvailable || loadError != nil {
                Section {
                    Label(
                        loadError ?? "记忆存储不可用",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.footnote)
                    .foregroundStyle(.orange)
                }
            } else if let snapshot {
                if snapshot.factGroups.isEmpty {
                    Section("长期事实") {
                        Text("还没有记住任何长期事实")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ForEach(snapshot.factGroups) { group in
                        Section("\(group.category.displayTitle)（\(group.facts.count)）") {
                            ForEach(group.facts) { fact in
                                factRow(fact)
                            }
                            .onDelete { offsets in
                                deleteFacts(at: offsets, in: group.facts)
                            }
                        }
                    }
                }

                if !snapshot.summaries.isEmpty {
                    Section {
                        ForEach(snapshot.summaries) { summary in
                            summaryRow(summary)
                        }
                        .onDelete { offsets in
                            deleteSummaries(at: offsets, in: snapshot.summaries)
                        }
                    } header: {
                        Text("近期会话摘要")
                    } footer: {
                        Text("只保留最近 2 次会话摘要，用于新会话衔接；若删除某条事实后摘要仍提及该内容，可在此单独左滑删除。")
                    }
                }
            }

            Section {
                if let counts = snapshot?.tableCounts, canUseStore {
                    LabeledContent(
                        "本地记录",
                        value: "会话 \(counts.sessions) · 轮次 \(counts.turns) · 摘要 \(counts.summaries) · 事实 \(counts.facts)"
                    )
                }
                VStack(alignment: .leading, spacing: 2) {
                    Button("导出记忆") {
                        isConfirmingExport = true
                    }
                    .disabled(!canExport)
                    if canUseStore && snapshot != nil && !canExport {
                        Text("暂无可导出的记忆")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Button("导入记忆") {
                    isPresentingImporter = true
                }
                .disabled(!canUseStore)
                Button("清空全部记忆与对话", role: .destructive) {
                    isConfirmingClearAll = true
                }
                .disabled(!canUseStore || !(snapshot?.hasAnyStoredData ?? false))
            } header: {
                Text("数据与管理")
            } footer: {
                Text("记忆备份仅包含长期事实与近期摘要，不包含小瓜的百宝箱；本机删除不影响既有外部备份文件。")
            }
        }
        .navigationTitle("记忆")
        .task(id: "\(composition.memoryRevision)-\(composition.treasureRevision)") {
            reload()
        }
        .alert("导出记忆", isPresented: $isConfirmingExport) {
            Button("继续导出") {
                prepareExport()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("导出的文件是明文，包含小瓜记住的个人信息。请妥善保管，不要发给他人。")
        }
        .fileExporter(
            isPresented: $isPresentingExporter,
            document: exportDocument,
            contentType: .json,
            defaultFilename: exportFilename
        ) { result in
            exportDocument = nil
            switch result {
            case .success:
                noticeTitle = "导出成功"
                noticeMessage = "已保存记忆备份文件。"
            case .failure(let error):
                if !isUserCancelledError(error) {
                    actionError = SecretRedactor.sanitizedErrorMessage(error)
                }
            }
        }
        .fileImporter(
            isPresented: $isPresentingImporter,
            allowedContentTypes: [.json]
        ) { result in
            switch result {
            case .success(let url):
                handleImportSelection(url)
            case .failure(let error):
                if !isUserCancelledError(error) {
                    actionError = SecretRedactor.sanitizedErrorMessage(error)
                }
            }
        }
        .alert(
            "导入记忆",
            isPresented: Binding(
                get: { pendingImportArchive != nil },
                set: { if !$0 { pendingImportArchive = nil } }
            ),
            presenting: pendingImportArchive
        ) { archive in
            Button("确认导入") {
                pendingImportArchive = nil
                confirmImport(archive)
            }
            Button("取消", role: .cancel) {
                pendingImportArchive = nil
            }
        } message: { archive in
            Text("文件包含 \(archive.facts.count) 条记忆事实、\(archive.summaries.count) 条会话摘要，将与现有记忆合并。")
        }
        .alert(
            noticeTitle ?? "",
            isPresented: Binding(
                get: { noticeMessage != nil },
                set: {
                    if !$0 {
                        noticeTitle = nil
                        noticeMessage = nil
                    }
                }
            )
        ) {
            Button("好") {
                noticeTitle = nil
                noticeMessage = nil
            }
        } message: {
            Text(noticeMessage ?? "")
        }
        .alert("清空全部记忆与对话？", isPresented: $isConfirmingClearAll) {
            Button("确认清空", role: .destructive) {
                clearAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将同时删除所有本地对话记录、会话摘要、长期事实以及小瓜的百宝箱（保留关闭主动邀请的设置），此操作不可撤销。")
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

    private var treasureSummarySubtitle: String {
        let status = composition.isTreasureBoxEnabled ? "已开启" : "已关闭"
        if let count = snapshot?.treasureCounts.treasures {
            return "\(status) · \(count) 条收藏"
        }
        return status
    }

    private func factRow(_ fact: MemoryFactSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(fact.content)
                    .font(.body)
                    .foregroundStyle(fact.isObsolete ? .secondary : .primary)
                if fact.isObsolete {
                    Text("已过时")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.15))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                }
            }
            Text(sourceTimeText(for: fact))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private func summaryRow(_ summary: SummarySnapshot) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(summaryKindTitle(summary.kind))
                    .font(.caption2)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15))
                    .foregroundStyle(.secondary)
                    .clipShape(Capsule())
                Text(formattedDate(summary.createdAt))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(summary.text)
                .font(.subheadline)
                .foregroundStyle(.primary)
        }
        .padding(.vertical, 2)
    }

    private func sourceTimeText(for fact: MemoryFactSnapshot) -> String {
        var text = "来源：\(formattedDate(fact.createdAt))"
        if fact.lastConfirmedAt.timeIntervalSince(fact.createdAt) >= 60 {
            text += " · 最近确认：\(formattedDate(fact.lastConfirmedAt))"
        }
        return text
    }

    private func summaryKindTitle(_ kind: String) -> String {
        switch kind {
        case "final":
            "会话摘要"
        case "rolling":
            "阶段摘要"
        default:
            kind
        }
    }

    private func formattedDate(_ date: Date) -> String {
        date.formatted(date: .numeric, time: .shortened)
    }

    private func reload() {
        guard composition.isMemoryStoreAvailable else {
            snapshot = nil
            loadError = nil
            return
        }
        do {
            snapshot = try composition.memoryManagementSnapshot()
            loadError = nil
        } catch {
            snapshot = nil
            loadError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func prepareExport() {
        do {
            let exported = try composition.exportMemoryArchive()
            exportDocument = MemoryArchiveDocument(data: exported.data)
            exportFilename = exported.filename
            isPresentingExporter = true
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
        }
    }

    private func handleImportSelection(_ url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let fileSize = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           fileSize > MemoryArchiveCodec.maxBytes
        {
            actionError = MemoryManagementError.archive(.tooLarge).localizedDescription
            return
        }
        do {
            let data = try Data(contentsOf: url)
            let archive = try MemoryArchiveCodec.decode(data, now: composition.clock.now)
            pendingImportArchive = archive
        } catch let archiveError as MemoryArchiveError {
            actionError = MemoryManagementError.archive(archiveError).localizedDescription
        } catch {
            actionError = MemoryManagementError.archive(.malformed).localizedDescription
        }
    }

    private func confirmImport(_ archive: MemoryArchive) {
        do {
            let result = try composition.importMemoryArchive(archive)
            var message = "新增 \(result.factsInserted) 条、更新 \(result.factsUpdated) 条、跳过 \(result.factsSkipped) 条事实；摘要新增 \(result.summariesInserted) 条"
            if result.summariesNotRetained > 0 {
                message += "，\(result.summariesNotRetained) 条较旧的摘要因只保留最近 2 条未保存"
            }
            noticeTitle = "导入完成"
            noticeMessage = message
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func isUserCancelledError(_ error: any Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError
    }

    private func deleteFacts(at offsets: IndexSet, in facts: [MemoryFactSnapshot]) {
        do {
            for index in offsets {
                try composition.deleteMemoryFact(id: facts[index].id)
            }
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func deleteSummaries(at offsets: IndexSet, in summaries: [SummarySnapshot]) {
        do {
            for index in offsets {
                try composition.deleteMemorySummary(id: summaries[index].id)
            }
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }

    private func clearAll() {
        do {
            try composition.clearAllMemory()
        } catch {
            actionError = SecretRedactor.sanitizedErrorMessage(error)
            reload()
        }
    }
}

#Preview {
    NavigationStack {
        MemoryView()
            .environment(AppComposition(
                credentialStore: InMemoryCredentialStore(),
                profileStore: InMemoryProviderProfileStore(),
                providerRegistry: .makeDefault(),
                memoryStore: try? MemoryStore(inMemory: true)
            ))
    }
}
