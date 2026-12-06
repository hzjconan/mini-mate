import MMConversation
import MMMemory
import MMSecurity
import SwiftUI

struct MemoryView: View {
    @Environment(AppComposition.self) private var composition

    @State private var snapshot: MemoryManagementSnapshot?
    @State private var loadError: String?
    @State private var actionError: String?
    @State private var isConfirmingClearAll = false

    var body: some View {
        List {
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
                        Text("最近 2 次会话摘要会参与新会话上下文；若删除某条事实后其来源会话摘要仍提及该内容，可在此单独左滑删除。")
                    }
                }
            }

            Section("数据与管理") {
                if let counts = snapshot?.tableCounts, composition.isMemoryStoreAvailable, loadError == nil {
                    LabeledContent(
                        "本地记录",
                        value: "会话 \(counts.sessions) · 轮次 \(counts.turns) · 摘要 \(counts.summaries) · 事实 \(counts.facts)"
                    )
                }
                Button("清空全部记忆与对话", role: .destructive) {
                    isConfirmingClearAll = true
                }
                .disabled(!composition.isMemoryStoreAvailable || loadError != nil || (snapshot?.tableCounts.isEmpty ?? true))
            }
        }
        .navigationTitle("记忆")
        .task(id: composition.memoryRevision) {
            reload()
        }
        .alert("清空全部记忆与对话？", isPresented: $isConfirmingClearAll) {
            Button("确认清空", role: .destructive) {
                clearAll()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除所有本地对话记录、会话摘要和长期事实，此操作不可撤销。")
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
