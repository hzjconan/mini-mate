import SwiftUI
import MMCore
import MMAudio
import MMConversation

/// M2 语音对话调试面板：只读隐私/连接诊断、闸门与回声现场调参、分段延迟指标和最近轮次明细。
struct ConversationDebugPanel: View {
    let scene: AvatarScene

    private static let metricKeys: [String] = [
        TurnMetrics.feedbackMetricKey,
        TurnMetrics.answerMetricKey,
        TurnMetrics.endpointMetricKey,
        TurnMetrics.firstTextMetricKey,
        TurnMetrics.firstSentenceMetricKey,
        TurnMetrics.ttsFirstChunkMetricKey,
    ]

    var body: some View {
        List {
            Section("状态与隐私（SC-008）") {
                LabeledContent("连接状态", value: connectionLabel(scene.conversationDiagnostics.connectionState))
                LabeledContent("闸门状态", value: gateLabel(scene.conversationDiagnostics.gateState))
                LabeledContent("闸门模式", value: gateKindLabel(scene.conversationDiagnostics.gateKind))
                LabeledContent(
                    "实时输入电平",
                    value: String(format: "%.1f dBFS", scene.conversationDiagnostics.latestInputLevelDB)
                )
                LabeledContent("已上传音频", value: uploadedBytesLabel(scene.conversationDiagnostics.uploadedAudioBytes))
                if let error = scene.conversationDiagnostics.lastErrorMessage, !error.isEmpty {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                if let status = scene.conversationStatusMessage, !status.isEmpty {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Button(scene.isConversationRunning ? "停止" : "启动") {
                        Task {
                            if scene.isConversationRunning {
                                await scene.stopConversation()
                            } else {
                                await scene.startConversation()
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)

                    Button("立即重连") {
                        scene.reconnectConversation()
                    }
                    .buttonStyle(.bordered)
                    .disabled(!scene.isConversationRunning)

                    Button("重启对话") {
                        Task { await scene.restartConversation() }
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }

            #if DEBUG
            // DEBUG 临时诊断：TTS 网络探针；根因确认并修复后应移除。
            Section("TTS 网络探针（临时诊断）") {
                Button {
                    scene.runTTSNetworkProbe()
                } label: {
                    HStack(spacing: 8) {
                        if scene.isRunningTTSNetworkProbe {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(scene.isRunningTTSNetworkProbe ? "正在运行 TTS 网络探针…" : "运行 TTS 网络探针")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(scene.isRunningTTSNetworkProbe)

                Text("发送固定测试文本到当前 TTS 服务，用于诊断网络与首包耗时；日志不包含密钥。")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                if let status = scene.ttsNetworkProbeStatusMessage, !status.isEmpty {
                    if status.contains("失败") {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let summary = scene.ttsNetworkProbeSummaryText, !summary.isEmpty {
                    Text(summary)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }

                HStack(spacing: 10) {
                    if let fileURL = scene.ttsNetworkProbeExportFileURL {
                        ShareLink(item: fileURL) {
                            Label("导出 JSONL", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                    } else if let jsonl = scene.ttsNetworkProbeJSONL, !jsonl.isEmpty {
                        ShareLink(item: jsonl) {
                            Label("导出 JSONL 文本", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                    }

                    Button("清空日志", role: .destructive) {
                        scene.clearTTSNetworkProbeLogs()
                    }
                    .buttonStyle(.bordered)
                    .disabled(scene.isRunningTTSNetworkProbe || scene.ttsNetworkProbeJSONL == nil)
                }
                .controlSize(.small)
            }
            #endif

            Section("闸门与回声调参（V3 / V8）") {
                Picker(
                    "人声闸门",
                    selection: Binding(
                        get: { scene.conversationDiagnostics.gateKind },
                        set: { scene.setVoiceGateKind($0) }
                    )
                ) {
                    Text("Energy（本地能量+ZCR）").tag(VoiceGateKind.energy)
                    Text("SpeechDetector（系统）").tag(VoiceGateKind.speechDetector)
                }

                if scene.conversationDiagnostics.gateKind == .speechDetector {
                    LabeledContent(
                        "系统检测器",
                        value: scene.conversationDiagnostics.isSpeechDetectorActive ? "已激活" : "不可用（已回退 Energy）"
                    )
                    if !scene.conversationDiagnostics.isSpeechDetectorActive {
                        Text(
                            scene.conversationDiagnostics.speechDetectorUnavailableReason
                                ?? SpeechDetectorGate.standaloneUnavailableReason
                        )
                        .font(.caption2)
                        .foregroundStyle(.orange)
                    }
                }

                tuningSlider(
                    title: "播放增益 playbackGain",
                    value: Binding(
                        get: { Double(scene.conversationDiagnostics.playbackGain) },
                        set: { scene.setPlaybackGain(Float($0)) }
                    ),
                    range: 0.2...1.0,
                    format: "%.2f"
                )

                tuningSlider(
                    title: "基础门槛 baseThresholdDB",
                    value: gateParamBinding(\.baseThresholdDB),
                    range: -55.0 ... -20.0,
                    format: "%.1f dBFS"
                )

                tuningSlider(
                    title: "播放提升 playbackBoostDB",
                    value: gateParamBinding(\.playbackBoostDB),
                    range: 3.0...18.0,
                    format: "+%.1f dB"
                )

                tuningSlider(
                    title: "静音收尾 closeSilenceDuration",
                    value: gateParamBinding(\.closeSilenceDuration),
                    range: 0.5...1.5,
                    format: "%.2f s"
                )
            }

            Section("延迟指标（p50 / p90）") {
                ForEach(Self.metricKeys, id: \.self) { metric in
                    let recorder = scene.conversationDiagnostics.latencyRecorder
                    LabeledContent(metric) {
                        Text(metricSummary(recorder: recorder, metric: metric))
                            .font(.caption.monospaced())
                    }
                }

                HStack(spacing: 10) {
                    ShareLink(item: scene.conversationDiagnostics.latencyRecorder.csv()) {
                        Label("导出 CSV", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)

                    Button("清空指标与字节计数", role: .destructive) {
                        scene.resetConversationDiagnostics()
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }

            Section("最近对话轮次（最新在前）") {
                if scene.conversationDiagnostics.recentTurns.isEmpty {
                    Text("暂无对话轮次")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(scene.conversationDiagnostics.recentTurns) { turn in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 7) {
                                detailRow("用户转写", turn.userTranscript.isEmpty ? "—" : turn.userTranscript)
                                detailRow("用户情绪", turn.userEmotion?.rawValue ?? "—")
                                detailRow("助手文字", turn.assistantText.isEmpty ? "—" : turn.assistantText)
                                if !turn.rawAssistantText.isEmpty, turn.rawAssistantText != turn.assistantText {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("模型原文")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text(turn.rawAssistantText)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                if !turn.tagWarnings.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("标签警告")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                        Text(turn.tagWarnings.joined(separator: ", "))
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.orange)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }
                                detailRow("emo 标签", turn.emotionTags.map(\.rawValue).joined(separator: ", "), fallback: "—")
                                detailRow("act 标签", turn.actionTags.map(\.rawValue).joined(separator: ", "), fallback: "—")
                                detailRow("cmd 标签", turn.commandTags.map(\.rawValue).joined(separator: ", "), fallback: "—")
                                detailRow("跳过句数", "\(turn.skippedSentenceCount)")

                                Divider()
                                detailRow("端点耗时", milliseconds(turn.metrics.endpointLatency))
                                detailRow("首字耗时", milliseconds(turn.metrics.firstTextLatency))
                                detailRow("首句耗时", milliseconds(turn.metrics.firstSentenceLatency))
                                detailRow("TTS 首包", milliseconds(turn.metrics.ttsFirstChunkLatency))
                                detailRow("M_feedback", milliseconds(turn.metrics.mFeedback))
                                detailRow("M_answer", milliseconds(turn.metrics.mAnswer))
                            }
                            .padding(.vertical, 4)
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(turn.userTranscript.isEmpty ? "未转写轮次" : turn.userTranscript)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text(turnSubtitle(turn))
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("对话调试面板")
    }

    private func gateParamBinding(_ keyPath: WritableKeyPath<VoiceGateParams, Double>) -> Binding<Double> {
        Binding(
            get: { scene.conversationDiagnostics.voiceGateParams[keyPath: keyPath] },
            set: { newValue in
                var params = scene.conversationDiagnostics.voiceGateParams
                params[keyPath: keyPath] = newValue
                scene.updateVoiceGateParams(params)
            }
        )
    }

    private func tuningSlider(title: String, value: Binding<Double>, range: ClosedRange<Double>, format: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range)
        }
    }

    private func detailRow(_ title: String, _ value: String, fallback: String? = nil) -> some View {
        let displayValue = value.isEmpty ? (fallback ?? value) : value
        return VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
            Text(displayValue)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func connectionLabel(_ state: ConnectionState) -> String {
        switch state {
        case .connecting: return "连接中"
        case .connected: return "已连接"
        case .reconnecting(let attempt): return "重连中（第 \(attempt) 次）"
        case .lost: return "已断开"
        }
    }

    private func gateLabel(_ state: GateState) -> String {
        switch state {
        case .muted:
            return "已静音"
        case .paused:
            return "已暂停"
        case .closed(let threshold):
            return "关闭（\(threshold.rawValue)）"
        case .open(let threshold):
            return "打开上传中（\(threshold.rawValue)）"
        }
    }

    private func gateKindLabel(_ kind: VoiceGateKind) -> String {
        switch kind {
        case .energy: return "Energy"
        case .speechDetector: return "SpeechDetector"
        }
    }

    private func uploadedBytesLabel(_ bytes: Int64) -> String {
        let formatted = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary)
        return "\(formatted)（\(bytes) B）"
    }

    private func metricSummary(recorder: LatencyRecorder, metric: String) -> String {
        let count = recorder.count(for: metric)
        guard count > 0,
              let p50 = recorder.p50(for: metric),
              let p90 = recorder.p90(for: metric)
        else {
            return "0 样本"
        }
        return String(format: "%d 样本 · p50 %.1f ms · p90 %.1f ms", count, p50 * 1000, p90 * 1000)
    }

    private func milliseconds(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        return String(format: "%.1f ms", seconds * 1000)
    }

    private func turnSubtitle(_ turn: TurnDebugRecord) -> String {
        let emotions = turn.emotionTags.map(\.rawValue).joined(separator: "/")
        let emotionPart = emotions.isEmpty ? "no-emo" : emotions
        return "\(emotionPart) · skipped \(turn.skippedSentenceCount) · \(milliseconds(turn.metrics.mAnswer))"
    }
}
