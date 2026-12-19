#if DEBUG
import SwiftUI
import MMCore

struct LatestInvitationPreview: View {
    let preview: MemoryRequestPreview
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if scenePhase == .active, let id = preview.latestID, let batch = preview.batch(id: id) {
                NavigationLink {
                    MemoryBatchPreview(preview: preview, id: id, invitation: true)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("邀请链路 · " + batch.result)
                        if let message = batch.invitationMessage {
                            Text(verbatim: "最近意愿 · " + message).foregroundStyle(.secondary)
                        }
                    }
                }
                .privacySensitive()
            } else {
                Text("等待自然空闲").foregroundStyle(.secondary)
            }
        }
    }
}

struct MemoryRequestPreviewSection: View {
    let preview: MemoryRequestPreview
    var invitation = false
    @Environment(\.scenePhase) private var scenePhase
    // Each link must be a separate List row. A TimelineView around the entire
    // stack of links made a single tap activate the wrong batch in SwiftUI.
    @State private var rows: [Row] = []

    private struct Row: Identifiable, Equatable {
        let id: UUID
        let kind: String
        let started: Date
        let count: Int
        let result: String
    }

    var body: some View {
        Section {
            if scenePhase == .active {
                if rows.isEmpty {
                    Text(invitation ? "等待下一次自然空闲" : "等待下一次整理").foregroundStyle(.secondary)
                }
                ForEach(rows) { row in
                    NavigationLink {
                        MemoryBatchPreview(preview: preview, id: row.id, invitation: invitation)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(invitation ? "主动邀请" : row.kind == "rolling" ? "滚动整理" : "最终整理")
                                Text(row.started, style: .time)
                                Spacer()
                                Text("\(row.count) 次请求")
                            }
                            Text(row.result).font(.footnote).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .privacySensitive()
                }
                Button(invitation ? "清空邀请预览" : "清空整理预览", role: .destructive) {
                    preview.clear()
                    rows = []
                }
            }
        } header: {
            Text(invitation ? "邀请链路" : "整理链路")
        } footer: {
            Text(invitation
                 ? "仅前台保留最近 10 次评估，可能含对话原文。离开形象页会撤销待播邀请，清空预览不影响邀请。退后台即清空，不写入日志或导出。"
                 : "前台自动记录整理请求和响应，可能包含已知事实、对话、作品和谜底。最近 10 批保留在本机内存中。退到后台即清空，不写入日志或导出。")
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { rows = []; return }
            while !Task.isCancelled {
                // Never retain request or response bodies in view state.
                let next = preview.batches.map {
                    Row(id: $0.id, kind: $0.kind, started: $0.started, count: $0.steps.count,
                        result: $0.invitationMessage == nil ? $0.result : "已生成 · " + $0.result)
                }
                if rows != next { rows = next }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }
}

struct MemoryBatchPreview: View {
    let preview: MemoryRequestPreview
    let id: UUID
    var invitation = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // 按 ID 取当前快照，避免导航栈保留清空前的请求原文。
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if scenePhase != .active {
                Text("预览已隐藏")
            } else if let batch = preview.batch(id: id) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Text(batch.result).font(.headline)
                        Text("\(batch.started.formatted(date: .numeric, time: .standard)) · 会话 \(batch.session.uuidString.prefix(6))")
                            .font(.footnote).foregroundStyle(.secondary)
                        if invitation {
                            if let message = batch.invitationMessage {
                                Text(verbatim: message).textSelection(.enabled)
                            }
                            Text(batch.events.joined(separator: " → ")).font(.subheadline)
                            if batch.steps.isEmpty { Text("尚无模型请求").foregroundStyle(.secondary) }
                        }
                        ForEach(Array(batch.steps.enumerated()), id: \.element.id) { index, step in
                            GroupBox {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text(step.status)
                                        if let code = step.statusCode { Text("HTTP \(code)") }
                                        Spacer()
                                        if let seconds = step.elapsed {
                                            Text("\(Int(seconds * 1000)) ms")
                                        }
                                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    field("用户输入", step.user)
                                    field("模型原文", step.content)
                                    field("系统提示词", step.system)
                                    field("响应格式约束", step.schema)
                                    field("请求体 JSON", step.requestBody)
                                    field("响应体 · 模型内容与用量", step.responseBody)
                                }
                                .padding(.top, 6)
                            } label: {
                                Text("\(index + 1) · \(step.title)")
                            }
                        }
                        Text("正文已做密钥脱敏。不采集请求头、地址或推理过程。模型原文保留返回格式，外层协议错误仅显示状态和可用的用量。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.padding()
                }
                .privacySensitive()
            } else {
                ContentUnavailableView("该批预览已清除", systemImage: "doc")
            }
        }
        .navigationTitle(invitation ? "邀请详情" : "整理详情")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private func field(_ label: String, _ text: String?) -> some View {
        if let text {
            DisclosureGroup(label) {
                Text(verbatim: text.isEmpty ? "（空）" : text)
                    .font(.footnote.monospaced())
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .padding(.vertical, 5)
            }
        }
    }
}
#endif
