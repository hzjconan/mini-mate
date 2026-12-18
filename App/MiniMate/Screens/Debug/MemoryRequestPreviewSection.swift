#if DEBUG
import SwiftUI
import MMCore

struct MemoryRequestPreviewSection: View {
    let preview: MemoryRequestPreview
    @Environment(\.scenePhase) private var scenePhase
    @State private var recording = false

    var body: some View {
        Section {
            Toggle("记录整理请求和响应", isOn: Binding(
                get: { recording },
                set: { recording = $0; preview.setEnabled($0) }
            ))
            .onAppear { recording = preview.enabled }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { recording = preview.enabled }
            }
            if recording && scenePhase == .active {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let batches = preview.batches
                    VStack(alignment: .leading, spacing: 12) {
                        if batches.isEmpty {
                            Text("等待下一次整理").foregroundStyle(.secondary)
                        }
                        ForEach(batches) { batch in
                            let id = batch.id
                            NavigationLink {
                                MemoryBatchPreview(preview: preview, id: id)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(batch.kind == "rolling" ? "滚动整理" : "最终整理")
                                        Text(batch.started, style: .time)
                                        Spacer()
                                        Text("\(batch.steps.count) 次请求")
                                    }
                                    Text(batch.result).font(.footnote).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .buttonStyle(.plain)
                            if id != batches.last?.id { Divider() }
                        }
                    }
                    .privacySensitive()
                }
                Button("清空整理预览", role: .destructive) { preview.clear() }
            }
        } header: {
            Text("整理链路")
        } footer: {
            Text("仅记录开启后的整理，可能包含已知事实、对话、作品和谜底。最近 10 批保留在本机内存中。关闭或退到后台即清空，不写入日志或导出。")
        }
    }
}

private struct MemoryBatchPreview: View {
    let preview: MemoryRequestPreview
    let id: UUID
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        // 按 ID 取当前快照，避免导航栈保留清空前的请求原文。
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            if scenePhase != .active {
                Text("预览已隐藏")
            } else if let batch = preview.batches.first(where: { $0.id == id }) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        Text(batch.result).font(.headline)
                        Text("\(batch.started.formatted(date: .numeric, time: .standard)) · 会话 \(batch.session.uuidString.prefix(6))")
                            .font(.footnote).foregroundStyle(.secondary)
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
        .navigationTitle("整理详情")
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
