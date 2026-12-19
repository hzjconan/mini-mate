import SwiftUI
import MMCore
import MMAudio
import MMConversation
import MMMemory

/// M2 语音对话调试面板：只读隐私/连接诊断、闸门与回声现场调参、分段延迟指标和最近轮次明细。
struct ConversationDebugPanel: View {
    let scene: AvatarScene

    #if DEBUG
    @Environment(AppComposition.self) private var composition: AppComposition?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(MemoryBatchLimit.preferenceKey) private var batchLimit = MemoryBatchLimit.standard
    @State private var savedMemory: MemoryPreview?
    @State private var memoryTableCounts: MemoryTableCounts?
    @State private var memoryReadFailed = false
    @State private var restoreFeedback: String?
    @State private var memoryFacts: [MemoryFactSnapshot] = []
    @State private var memorySummaries: [SummarySnapshot] = []
    @AppStorage("debugPanel.conversation.memoryDetails") private var isMemoryDetailListExpanded = false
    #endif

    private static let metricKeys: [String] = [
        TurnMetrics.feedbackMetricKey,
        TurnMetrics.answerMetricKey,
        TurnMetrics.bargeInMetricKey,
        TurnMetrics.endpointMetricKey,
        TurnMetrics.manualCommitMetricKey,
        TurnMetrics.firstTextMetricKey,
        TurnMetrics.firstSentenceMetricKey,
        TurnMetrics.ttsFirstChunkMetricKey,
        TurnMetrics.presetPlayMetricKey,
        TurnMetrics.fillerHandoffMetricKey,
    ]

    var body: some View {
        List {
            DebugCollapsibleSection(
                "运行状态",
                summary: runningStatusSummary,
                systemImage: "antenna.radiowaves.left.and.right",
                storageKey: "debugPanel.conversation.status",
                defaultExpanded: true
            ) {
                DebugSubsectionHeader("状态与隐私（SC-008）")
                statusPrivacyRows

                #if DEBUG
                Divider()
                DebugSubsectionHeader("自我介绍问候（009）")
                greetingRows

                Divider()
                DebugSubsectionHeader("小瓜唱歌（011）")
                songRows

                Divider()
                DebugSubsectionHeader("对话保存")
                savedTurnsRows
                #endif
            }

            DebugCollapsibleSection(
                "调参与闸门",
                summary: tuningSummary,
                systemImage: "slider.horizontal.3",
                storageKey: "debugPanel.conversation.tuning"
            ) {
                DebugSubsectionHeader("闸门与回声调参（V3 / V8）")
                gateEchoRows

                Divider()
                DebugSubsectionHeader("打断与停口令（US4 / SC-006）")
                bargeInRows

                Divider()
                DebugSubsectionHeader("视线软闸门与静音（US5 / SC-007）")
                gazeMuteRows

                Divider()
                DebugSubsectionHeader("预置短句与垫场（US3）")
                presetFillerRows
            }

            DebugCollapsibleSection(
                "指标与轮次",
                summary: metricsSummary,
                systemImage: "chart.xyaxis.line",
                storageKey: "debugPanel.conversation.metrics",
                defaultExpanded: true
            ) {
                DebugSubsectionHeader("延迟指标（p50 / p90）")
                latencyMetricsRows

                Divider()
                #if DEBUG
                if let composition {
                    DebugSubsectionHeader("主动邀请")
                    Toggle("跳过邀请概率和每日上限", isOn: Binding(
                        get: { composition.invitationBypass }, set: { composition.invitationBypass = $0 }
                    ))
                    Toggle("意愿生成后只等 1 秒", isOn: Binding(
                        get: { composition.invitationShorten }, set: { composition.invitationShorten = $0 }
                    ))
                    LatestInvitationPreview(preview: composition.invitationRequestPreview)
                    Text("调试开关重启后复原。仍需自然空闲 15 秒、在场、未静音和同步成功。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Divider()
                    Toggle("梗点软冷却（7 天）", isOn: Binding(
                        get: { composition.gagCooldownEnabled },
                        set: { composition.gagCooldownEnabled = $0 }
                    ))
                    Text("关闭后仍记录用梗时间，只跳过梗点的冷却筛选。空闲时更新，重启后恢复开启。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                #endif
                DebugSubsectionHeader("最近对话轮次（最新在前）")
                #if DEBUG
                recentTurnsRows.disclosureGroupStyle(TurnDisclosureStyle())
                #else
                recentTurnsRows
                #endif
                #if DEBUG
                if let previous = composition?.treasureRecallReport?.previousLines, !previous.isEmpty {
                    Divider()
                    DebugSubsectionHeader("上次有记录的会话 · 仅点播诊断")
                    ForEach(previous.indices, id: \.self) { index in
                        Text(previous[index]).font(.footnote)
                    }
                }
                #endif
            }

            #if DEBUG
            if let composition {
                MemoryRequestPreviewSection(preview: composition.invitationRequestPreview, invitation: true)
                MemoryRequestPreviewSection(preview: composition.memoryRequestPreview)
            }
            DebugCollapsibleSection(
                "临时诊断",
                summary: "TTS 网络探针",
                systemImage: "network.badge.shield.half.filled",
                storageKey: "debugPanel.conversation.temporary"
            ) {
                ttsProbeRows
            }
            #endif
        }
        #if DEBUG
        .task(id: scene.savedMemoryRevision) {
            do {
                savedMemory = try scene.savedMemoryPreview()
                memoryTableCounts = try scene.memoryTableCounts()
                let snapshot = try scene.memoryDebugSnapshot()
                memoryFacts = snapshot.facts
                memorySummaries = snapshot.summaries
                memoryReadFailed = savedMemory == nil
            } catch {
                savedMemory = nil
                memoryTableCounts = nil
                memoryReadFailed = true
            }
        }
        #endif
        .navigationTitle("对话调试面板")
    }

    private var runningStatusSummary: String {
        "\(connectionLabel(scene.conversationDiagnostics.connectionState)) · \(gateLabel(scene.conversationDiagnostics.gateState))"
    }

    private var tuningSummary: String {
        "\(gateKindLabel(scene.conversationDiagnostics.gateKind)) · \(listeningModeLabel(scene.conversationDiagnostics.onDeviceListeningMode))"
    }

    private var metricsSummary: String {
        "\(scene.conversationDiagnostics.recentTurns.count) 轮记录"
    }


    #if DEBUG
    private func savedTurn(_ turn: SavedTurnPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("你").font(.caption).foregroundStyle(.secondary)
            Text(turn.userText.isEmpty ? "未收到转写" : turn.userText)
            Text("小瓜").font(.caption).foregroundStyle(.secondary)
            Text(turn.assistantText.isEmpty ? "无答复文本" : turn.assistantText)
        }
    }
    #endif

    @ViewBuilder
    private var statusPrivacyRows: some View {
        LabeledContent("连接状态", value: connectionLabel(scene.conversationDiagnostics.connectionState))
        LabeledContent("闸门状态", value: gateLabel(scene.conversationDiagnostics.gateState))
        if scene.conversationDiagnostics.offlineStatus != .inactive {
            let voiceAvailable = scene.conversationDiagnostics.offlineStatus == .voice
            LabeledContent("离线能力", value: voiceAvailable ? "端侧语音" : "仅感知")
        }
        if let recovery = scene.conversationDiagnostics.offlineRecoveryMilliseconds {
            LabeledContent("最近回网耗时", value: String(format: "%.0f ms", recovery))
        }
        LabeledContent("闸门模式", value: gateKindLabel(scene.conversationDiagnostics.gateKind))
        LabeledContent(
            "实时输入电平",
            value: String(format: "%.1f dBFS", scene.conversationDiagnostics.latestInputLevelDB)
        )
        LabeledContent(
            "实时输出电平",
            value: String(format: "%.2f", scene.conversationDiagnostics.latestOutputLevel)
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

    @ViewBuilder
    private var greetingRows: some View {
        LabeledContent("轮次阶段", value: turnPhaseLabel(scene.conversationDiagnostics.turnPhase))
        LabeledContent("最近触发", value: scene.conversationDiagnostics.lastGreetingTrigger?.rawValue ?? "—")
        LabeledContent("最近问题 ID", value: scene.conversationDiagnostics.lastGreetingQuestionID ?? "—")
        LabeledContent("上下文同步", value: greetingSyncLabel(scene.conversationDiagnostics.greetingContextSyncStatus))
        LabeledContent(
            "问候上下文 note",
            value: scene.conversationDiagnostics.isGreetingContextNoteActive ? "活跃（重连会携带）" : "不携带"
        )
        LabeledContent("主动拦截", value: scene.conversationDiagnostics.greetingInterceptionStatus.rawValue)
        LabeledContent("点播结果", value: scene.greetingDebugPreviewStatusMessage ?? "—")
        LabeledContent(
            "首块延迟",
            value: scene.conversationDiagnostics.lastGreetingFirstAudioLatencyMs.map { String(format: "%.0f ms", $0) } ?? "—"
        )
        HStack(spacing: 10) {
            Button("播放自我介绍") {
                scene.playGreetingDebugPreview()
            }
            .buttonStyle(.borderedProminent)
            .disabled(!scene.isConversationRunning)

            Button("重置首次问候", role: .destructive) {
                scene.resetFirstGreetingForDebug()
            }
            .buttonStyle(.bordered)
        }
        .controlSize(.small)

        HStack(spacing: 10) {
            Button("定向：笑话题") {
                scene.playGreetingDebugPreview(questionID: "question.joke")
            }
            .buttonStyle(.bordered)
            .disabled(!scene.isConversationRunning)

            Button("定向：今天题") {
                scene.playGreetingDebugPreview(questionID: "question.today")
            }
            .buttonStyle(.bordered)
            .disabled(!scene.isConversationRunning)
        }
        .controlSize(.small)
        Text("预览不消费首次机会，但会记录本次预览问题 ID；定向题仅用于 SC-006 诊断验收；重置用于真机重新验收 AT-1…AT-7。")
            .font(.caption2)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var songRows: some View {
        let diag = scene.songDiagnostics
        LabeledContent("能力状态", value: songCapabilityLabel(diag.capability))
        LabeledContent("当前阶段", value: songPhaseLabel(diag.phase))
        LabeledContent("最近来源 / 歌名", value: "\(diag.lastRequiredSource?.rawValue ?? "—") · \(diag.lastDraftTitle ?? "—")")
        LabeledContent("最近主题键", value: diag.lastDraftThemeKey ?? "—")
        LabeledContent(
            "分段耗时",
            value: "写词 \(formatSongMs(diag.lastComposeMs)) · 生成 \(formatSongMs(diag.lastRenderMs)) · 首音 \(formatSongMs(diag.lastCommandToFirstAudioMs))"
        )
        LabeledContent("上下文同步", value: greetingSyncLabel(scene.conversationDiagnostics.songContextSyncStatus))
        LabeledContent(
            "唱歌上下文 note",
            value: scene.conversationDiagnostics.isSongContextNoteActive ? "活跃（重连会携带）" : "不携带"
        )
        if !diag.lastViolations.isEmpty {
            LabeledContent("最近违规", value: diag.lastViolations.map(\.rawValue).joined(separator: ", "))
        }
        if let cancelReason = diag.lastCancelReason {
            LabeledContent("最近取消原因", value: cancelReason.rawValue)
        }
        if let saveError = diag.lastSaveError, !saveError.isEmpty {
            Text("歌本保存失败：\(saveError)")
                .font(.caption)
                .foregroundStyle(.orange)
        }
        if let previewStatus = scene.debugSongPreviewStatusMessage, !previewStatus.isEmpty {
            Text(previewStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        if let draft = scene.debugSongLastPreviewDraft {
            VStack(alignment: .leading, spacing: 4) {
                Text("《\(draft.title)》 · \(draft.themeSource.rawValue) · \(draft.themeKey) · \(draft.songEmotion.rawValue)")
                    .font(.caption.weight(.semibold))
                Text("曲风：\(draft.styleHint) · 节奏：\(draft.tempo.rawValue) · 引用记忆：\(draft.usedMemoryIDs.count) 条")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text("唱前一句：\(draft.introLine)")
                    .font(.caption2)
                Text("缘由：\(draft.reasonLine)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(draft.lyrics.joined(separator: "\n"))
                    .font(.caption)
                    .padding(.top, 2)
            }
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        Picker(
            "注入情绪（仅内存态）",
            selection: Binding<UserEmotion?>(
                get: { scene.debugSongInjectedEmotion },
                set: { scene.setDebugSongInjectedEmotion($0) }
            )
        ) {
            Text("跟随真实情绪").tag(Optional<UserEmotion>.none)
            Text("happy（开心）").tag(Optional(UserEmotion.happy))
            Text("sad（难过）").tag(Optional(UserEmotion.sad))
            Text("tired（疲惫）").tag(Optional(UserEmotion.tired))
            Text("angry（生气）").tag(Optional(UserEmotion.angry))
            Text("anxious（焦虑）").tag(Optional(UserEmotion.anxious))
            Text("calm（平静 → 落下一级）").tag(Optional(UserEmotion.calm))
        }

        Toggle(
            "注入夹具记忆（3敏感+2普通，不写库）",
            isOn: Binding(
                get: { scene.debugSongFixtureMemoriesEnabled },
                set: { scene.setDebugSongFixtureMemoriesEnabled($0) }
            )
        )

        Toggle(
            "模拟创作失败（仅内存态）",
            isOn: Binding(
                get: { scene.debugSimulateSongComposeFailure },
                set: { scene.setDebugSimulateSongComposeFailure($0) }
            )
        )

        HStack(spacing: 10) {
            Button("创作预览（无主题）") {
                scene.triggerDebugSongComposeOnly()
            }
            .buttonStyle(.bordered)
            .disabled(diag.capability != .available)

            Button("唱歌预览") {
                scene.triggerDebugSongPreview()
            }
            .buttonStyle(.borderedProminent)
            .disabled(!scene.isConversationRunning || diag.capability != .available || diag.phase != .idle)

            if diag.phase == .composing || diag.phase == .rendering || diag.phase == .readyToPerform {
                Button("取消准备", role: .destructive) {
                    scene.cancelSongPreparation()
                }
                .buttonStyle(.bordered)
            }
        }
        .controlSize(.small)

        Picker(
            "主屏动效预览",
            selection: Binding<SongCoordinatorPhase?>(
                get: { scene.debugSongOverlayPhaseOverride },
                set: { scene.debugSongOverlayPhaseOverride = $0 }
            )
        ) {
            Text("跟随真实状态").tag(Optional<SongCoordinatorPhase>.none)
            Text("等待：构思歌词").tag(Optional(SongCoordinatorPhase.composing))
            Text("等待：谱曲录音").tag(Optional(SongCoordinatorPhase.rendering))
            Text("等待：马上开唱").tag(Optional(SongCoordinatorPhase.readyToPerform))
            Text("演唱：音符飘动").tag(Optional(SongCoordinatorPhase.performing))
        }
    }

    private func songCapabilityLabel(_ capability: SongCapability) -> String {
        switch capability {
        case .available: return "可用"
        case .unavailable(let reason): return "不可用（\(reason.rawValue)）"
        }
    }

    private func songPhaseLabel(_ phase: SongCoordinatorPhase) -> String {
        switch phase {
        case .idle: return "空闲"
        case .composing: return "构思歌词中"
        case .rendering: return "谱曲录音中"
        case .readyToPerform: return "写好待开唱"
        case .performing: return "演唱中"
        }
    }

    private func formatSongMs(_ ms: Double?) -> String {
        guard let ms else { return "—" }
        if ms >= 1000 {
            return String(format: "%.1fs", ms / 1000.0)
        }
        return String(format: "%.0fms", ms)
    }
    #endif
    #if DEBUG

    @ViewBuilder
    private var ttsProbeRows: some View {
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

    @ViewBuilder
    private var gateEchoRows: some View {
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
            title: "口型短停顿保持",
            value: Binding(
                get: { min(800.0, max(0.0, scene.conversationDiagnostics.outputLevelHoldDuration * 1000.0)) },
                set: { scene.setOutputLevelHoldDuration($0 / 1000.0) }
            ),
            range: 0.0...800.0,
            step: 25.0,
            format: "%.0f ms"
        )

        tuningSlider(
            title: "基础门槛 baseThresholdDB",
            value: gateParamBinding(\.baseThresholdDB),
            range: -55.0 ... -20.0,
            format: "%.1f dBFS"
        )

        tuningSlider(
            title: "不看屏幕提升 raisedBoostDB",
            value: gateParamBinding(\.raisedBoostDB),
            range: 3.0...18.0,
            format: "+%.1f dB"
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

    @ViewBuilder
    private var bargeInRows: some View {
        LabeledContent("注视状态（含 1 s 宽限）", value: lookingStatusLabel(scene.conversationDiagnostics.isUserEffectivelyLooking))
        LabeledContent(
            "剩余待播估算",
            value: remainingPlaybackLabel(
                remaining: scene.conversationDiagnostics.estimatedRemainingPlaybackDuration,
                isStreaming: scene.conversationDiagnostics.isResponseTextStreaming
            )
        )
        LabeledContent("端侧停口令状态", value: stopPhraseStatusLabel(scene.conversationDiagnostics.stopPhraseStatus))
        if let transcript = scene.conversationDiagnostics.lastStopPhraseTranscript, !transcript.isEmpty {
            LabeledContent("最近识别文本", value: transcript)
        }
        if let matched = scene.conversationDiagnostics.lastMatchedStopPhrase, !matched.isEmpty {
            LabeledContent("最近命中停口令", value: matched)
        }

        tuningSlider(
            title: "最小剩余播放时长",
            value: bargeInParamBinding(\.minRemainingPlaybackDuration),
            range: 0.0...5.0,
            format: "%.2f s"
        )

        tuningSlider(
            title: "被打断嘟嘴时长",
            value: Binding(
                get: { scene.poutDurationSeconds },
                set: { scene.setPoutDuration($0) }
            ),
            range: 0.0...5.0,
            format: "%.2f s"
        )

        Button("模拟被打断嘟嘴") {
            scene.triggerDebugPout()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    @ViewBuilder
    private var gazeMuteRows: some View {
        LabeledContent("视线软闸门决策", value: gazeDecisionLabel(scene.currentGazeDecision))
        LabeledContent("端侧监听模式", value: listeningModeLabel(scene.conversationDiagnostics.onDeviceListeningMode))
        LabeledContent("云端拾音状态", value: scene.conversationDiagnostics.isCloudVoiceSuspended ? "已暂挂（拍照倒数独占）" : "正常")
        LabeledContent("ARKit 口型状态", value: mouthSpeakingLabel(scene.conversationDiagnostics.isUserMouthSpeaking))
        Toggle(
            "注视期口型门控（防电视人声）",
            isOn: Binding(
                get: { scene.conversationDiagnostics.isMouthVoiceGateEnabled },
                set: { scene.setMouthVoiceGateEnabled($0) }
            )
        )
        LabeledContent("最近命中静音词", value: scene.conversationDiagnostics.lastMatchedMutePhrase ?? "—")
        LabeledContent("最近命中唤醒词", value: scene.conversationDiagnostics.lastMatchedWakeWord ?? "—")
        LabeledContent("唤醒连说补发", value: scene.conversationDiagnostics.isWakeTurnReplaying ? "补发中" : "空闲")
        Toggle(
            "静音（调试开关）",
            isOn: Binding(
                get: { scene.conversationDiagnostics.gateState == .muted },
                set: { scene.setConversationMuted($0) }
            )
        )
        .disabled(!scene.isConversationRunning)
    }

    @ViewBuilder
    private var presetFillerRows: some View {
        LabeledContent("缓存状态", value: presetCacheStatusLabel(scene.presetCacheStatus))
        LabeledContent("已预加载内存", value: "\(scene.preloadedPresetCount) / \(scene.totalPresetPhraseCount)")
        let policy = scene.conversationDiagnostics.fillerPolicy
        let policyMs = Int((Double(policy.threshold.components.seconds) * 1000
            + Double(policy.threshold.components.attoseconds) / 1e15).rounded())
        LabeledContent("垫场策略", value: "\(policyMs) ms · 间隔 \(policy.minTurnsBetween) 轮")

        Button {
            scene.playDebugPreset(category: "filler")
        } label: {
            Label("试播预置短句（测 < 50 ms）", systemImage: "play.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!scene.isConversationRunning)

        if let resultMessage = scene.lastDebugPresetResultMessage, !resultMessage.isEmpty {
            Text(resultMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        #if DEBUG
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("DEBUG 垫场阈值（仅内存态）")
                Spacer()
                Text("\(scene.fillerThresholdMs) ms")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(
                value: Binding(
                    get: { Double(scene.fillerThresholdMs) },
                    set: { scene.updateFillerThresholdMs(Int($0.rounded())) }
                ),
                in: 200...2000,
                step: 100
            )
        }
        #endif
    }

    @ViewBuilder
    private var latencyMetricsRows: some View {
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

    #if DEBUG
    /// Each header owns just its button. Expanded text and child headers are sibling views.
    private struct TurnDisclosureStyle: DisclosureGroupStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    configuration.isExpanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        configuration.label
                            .font(.subheadline.weight(.medium))
                            .multilineTextAlignment(.leading)
                            .foregroundStyle(.primary)
                        Spacer(minLength: 6)
                        Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .textSelection(.disabled)
                .accessibilityValue(configuration.isExpanded ? "已展开" : "已折叠")
                .accessibilityHint(configuration.isExpanded ? "轻点两下收起" : "轻点两下展开")

                if configuration.isExpanded {
                    configuration.content
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func gagMarkerText(_ marker: ConversationTurnPreview.GagMarker) -> String {
        switch marker {
        case .none: "未收到接梗标记"
        case .rejected(.conflict): "标记重复或冲突，未登记冷却。"
        case .rejected(.invalidFormat): "标记格式不合规，未登记冷却。"
        case .matched(let number): String(format: "<gag:G%02d> · 匹配本轮梗点清单", number)
        case .unresolved(let number): String(format: "<gag:G%02d> · 无法归属本轮清单", number)
        }
    }

    private func preview(for turn: TurnDebugRecord) -> ConversationTurnPreview.Presentation? {
        guard let composition, composition.finalBridge != nil else { return nil }
        return ConversationTurnPreview.presentation(
            for: turn.id, preview: composition.turnPreview,
            active: scenePhase == .active && scene.isConversationRunning
        )
    }

    @ViewBuilder
    private func instructionsPreview(_ turn: ConversationTurnPreview.Turn) -> some View {
        DisclosureGroup("实时模型上下文") {
            VStack(alignment: .leading, spacing: 8) {
                Text("轮次开始时最近确认成功的完整指令，不含服务端历史。")
                    .foregroundStyle(.secondary)
                if turn.unconfirmed {
                    Text("有更新未确认，以下保留上一次已确认内容。").foregroundStyle(.orange)
                }
                if let context = turn.context {
                    DisclosureGroup("系统提示词") { Text(context.system) }
                    let extra = TreasureInstructions.previewSections(context.extra)
                    DisclosureGroup("附加记忆") { Text(extra.memory.isEmpty ? "未附加" : extra.memory) }
                    DisclosureGroup("唱歌指令") { Text(extra.song.isEmpty ? "未附加" : extra.song) }
                    DisclosureGroup("百宝箱指令") { Text(extra.treasure.isEmpty ? "未附加" : extra.treasure) }
                    DisclosureGroup("接梗规则") { Text(context.rules.isEmpty ? "未注入" : context.rules) }
                    DisclosureGroup("梗点清单（\(context.gags.count)）") {
                        if context.gags.isEmpty {
                            Text("未注入")
                        } else {
                            Text("作品 ID 仅供本机对照，不发送给模型。").foregroundStyle(.secondary)
                            ForEach(context.gags, id: \.id) { gag in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(gag.number)  \(gag.cue)")
                                    Text(gag.id.uuidString).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                    DisclosureGroup("问候与唱歌动态上下文") { Text(context.dynamic.isEmpty ? "未附加" : context.dynamic) }
                } else {
                    Text("本轮没有可查看的已确认指令。").foregroundStyle(.secondary)
                }
            }
            .font(.footnote.monospaced())
            .lineLimit(nil)
            .textSelection(.enabled)
            .disclosureGroupStyle(TurnDisclosureStyle())
        }
        .disclosureGroupStyle(TurnDisclosureStyle())
    }

    @ViewBuilder
    private func turnTextRows(_ turn: TurnDebugRecord, preview: ConversationTurnPreview.Presentation?) -> some View {
        if let local = preview?.local {
            Group {
                detailRow(local.isFinal ? "用户转写" : "用户转写（临时）", local.transcript, fallback: "—")
                detailRow("模型原文", local.modelOutput, fallback: "尚未收到文字分片")
                detailRow("接梗标记", gagMarkerText(local.gagMarker))
                Text("标记由模型返回，不能单凭它判断是否接了梗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .privacySensitive()
            instructionsPreview(local).privacySensitive()
            detailRow("cmd 标签", local.commands.map(\.rawValue).joined(separator: ", "), fallback: "—")
            detailRow("点播标记", local.commands.first(where: \.isTreasure).map { "已收到 <cmd:\($0.rawValue)>" } ?? "未收到")
        } else if preview != nil {
            Text("原文仅在当前会话进行时可查看。停止或清理后只保留脱敏信息。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } else {
            snapshotTextRows(turn)
        }
        if let outcome = composition?.treasureRecallReport?.result(for: turn.id) {
            detailRow("点播处理", outcome)
        }
    }
    #endif

    @ViewBuilder
    private func snapshotTextRows(_ turn: TurnDebugRecord) -> some View {
        detailRow("用户转写", turn.userTranscript, fallback: "—")
        detailRow("助手文字", turn.assistantText, fallback: "—")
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
        detailRow("cmd 标签", turn.commandTags.map(\.rawValue).joined(separator: ", "), fallback: "—")
    }

    @ViewBuilder
    private var recentTurnsRows: some View {
        if scene.conversationDiagnostics.recentTurns.isEmpty {
            #if DEBUG
            Text("当前会话暂无对话轮次")
                .foregroundStyle(.secondary)
            #else
            Text("暂无对话轮次")
                .foregroundStyle(.secondary)
            #endif
        } else {
            ForEach(scene.conversationDiagnostics.recentTurns) { turn in
                let fallback = turn.userTranscript.isEmpty ? "未转写轮次" : turn.userTranscript
                #if DEBUG
                let presentation = preview(for: turn)
                let title = presentation?.title ?? fallback
                #else
                let title = fallback
                #endif
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 7) {
                        #if DEBUG
                        turnTextRows(turn, preview: presentation)
                        #else
                        snapshotTextRows(turn)
                        #endif
                        detailRow("用户情绪", turn.userEmotion?.rawValue ?? "—")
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
                        detailRow("跳过句数", "\(turn.skippedSentenceCount)")
                        if let fillerID = turn.fillerPhraseID {
                            detailRow("垫场短句", fillerID)
                        }
                        if turn.fillerPhraseID != nil || turn.metrics.fillerHandoffLatency != nil {
                            detailRow("垫场衔接", milliseconds(turn.metrics.fillerHandoffLatency))
                        }

                        Divider()
                        detailRow("端点拖尾/提交前", milliseconds(turn.metrics.endpointLatency))
                        detailRow("Manual commit", milliseconds(turn.metrics.manualCommitLatency))
                        detailRow("首字耗时", milliseconds(turn.metrics.firstTextLatency))
                        detailRow("首句耗时", milliseconds(turn.metrics.firstSentenceLatency))
                        detailRow("TTS 首包", milliseconds(turn.metrics.ttsFirstChunkLatency))
                        detailRow("M_feedback", milliseconds(turn.metrics.mFeedback))
                        detailRow("M_answer", milliseconds(turn.metrics.mAnswer))
                        if turn.metrics.mBargeIn != nil || turn.bargeInTrigger != nil {
                            detailRow("M_bargein", milliseconds(turn.metrics.mBargeIn))
                            detailRow("打断来源", bargeInTriggerLabel(turn.bargeInTrigger))
                        }
                    }
                    .padding(.vertical, 4)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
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
    #if DEBUG

    @ViewBuilder
    private var savedTurnsRows: some View {
        tuningSlider(
            title: "每批用户原话上限",
            value: Binding(get: { Double(MemoryBatchLimit.normalized(batchLimit)) },
                           set: { batchLimit = MemoryBatchLimit.normalized(Int($0)) }),
            range: Double(MemoryBatchLimit.range.lowerBound)...Double(MemoryBatchLimit.range.upperBound),
            step: Double(MemoryBatchLimit.step),
            format: "%.0f 字"
        )
        Text("普通记忆和百宝箱共用。达到上限后在本轮结束时整理，超出部分只保留在本地，不转入下一批。")
            .font(.caption).foregroundStyle(.secondary)
        LabeledContent("情绪段本地预算", value: scene.memoryMoodBudget.formatted())
        Slider(value: Binding(
            get: { Double(scene.memoryMoodBudget) },
            set: { scene.setMemoryMoodBudget($0) }
        ), in: 100...500, step: 10)
        Text("下次上下文组装生效；重启复位150。").font(.caption).foregroundStyle(.secondary)
        LabeledContent("记忆模型", value: scene.memoryProviderSummary)
        Text(scene.memoryMaintenanceStatus)
        if !scene.memoryPersonaDiagnostic.isEmpty { Text(scene.memoryPersonaDiagnostic).font(.caption) }
        if !scene.memoryContextDiagnostic.isEmpty { Text(scene.memoryContextDiagnostic).font(.caption) }
        if !scene.memoryLastCallDiagnostic.isEmpty { Text(scene.memoryLastCallDiagnostic).font(.caption.monospaced()) }
        if scene.hasMemoryWriteFailure {
            Text("保存失败").foregroundStyle(.orange)
        }
        if memoryReadFailed {
            Text("读取失败").foregroundStyle(.orange)
        } else if let savedMemory {
            if let composition, composition.isMemoryStoreAvailable {
                Button {
                    do {
                        let result = try composition.restoreObsoleteFacts()
                        restoreFeedback = "已恢复 \(result.restored) 条，因同一键跳过 \(result.skipped) 条。"
                    } catch {
                        restoreFeedback = "恢复失败，未保存更改。"
                    }
                } label: {
                    Label("一键恢复过时的长期事实", systemImage: "arrow.uturn.backward.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .disabled(!memoryFacts.contains(where: \.isObsolete))
                Text("同一键保留已有有效记录，否则只恢复最近确认的一条。恢复后可用于后续对话和导出。")
                    .font(.caption).foregroundStyle(.secondary)
                if let restoreFeedback { Text(restoreFeedback).font(.callout) }
            }
            DisclosureGroup(isExpanded: $isMemoryDetailListExpanded) {
                ForEach(memoryFacts, id: \.id) { fact in
                    Text("\(fact.isObsolete ? "[过时] " : "")\(fact.key)：\(fact.content)")
                        .font(.caption).foregroundStyle(fact.isObsolete ? .secondary : .primary)
                }
                ForEach(memorySummaries.sorted { $0.createdAt < $1.createdAt }, id: \.id) { summary in
                    Text("[\(summary.kind)] \(summary.text)").font(.caption)
                }
                if let counts = memoryTableCounts {
                    LabeledContent(
                        "各表记录数",
                        value: "会话 \(counts.sessions) · 轮次 \(counts.turns) · 摘要 \(counts.summaries) · 事实 \(counts.facts)"
                    )
                }
                LabeledContent("已保存轮次", value: savedMemory.count.formatted())
                if savedMemory.count == 0 {
                    Text("暂无已保存轮次").foregroundStyle(.secondary)
                }
                if let first = savedMemory.first {
                    Text("第一轮").font(.headline)
                    savedTurn(first)
                }
                if !savedMemory.recent.isEmpty {
                    Text("最近两轮").font(.headline)
                    ForEach(savedMemory.recent) { turn in
                        savedTurn(turn)
                    }
                }
            } label: {
                Text("记忆明细（事实 \(memoryFacts.count) · 摘要 \(memorySummaries.count) · 轮次 \(savedMemory.count)）")
                    .font(.subheadline.weight(.semibold))
            }
        }
    }
    #endif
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

    private func bargeInParamBinding(_ keyPath: WritableKeyPath<BargeInParams, Double>) -> Binding<Double> {
        Binding(
            get: { scene.conversationDiagnostics.bargeInParams[keyPath: keyPath] },
            set: { newValue in
                var params = scene.conversationDiagnostics.bargeInParams
                params[keyPath: keyPath] = newValue
                scene.updateBargeInParams(params)
            }
        )
    }

    private func lookingStatusLabel(_ looking: Bool?) -> String {
        switch looking {
        case .some(true): return "注视中（1a 声学打断）"
        case .some(false): return "未注视（1b 停口令）"
        case .none: return "无感知信号（回退允许 1a）"
        }
    }

    private func remainingPlaybackLabel(remaining: TimeInterval?, isStreaming: Bool) -> String {
        if isStreaming {
            return "流式输出中（允许打断）"
        }
        guard let remaining else { return "—" }
        return String(format: "%.2f s", remaining)
    }

    private func stopPhraseStatusLabel(_ status: StopPhraseRecognizerStatus) -> String {
        switch status {
        case .idle: return "休眠"
        case .requestingPermission: return "请求权限中"
        case .listening: return "监听中"
        case .permissionDenied: return "无权限（已降级仅 1a）"
        case .unavailable(let reason): return "不可用（\(reason)）"
        }
    }

    private func bargeInTriggerLabel(_ trigger: BargeInTriggerKind?) -> String {
        switch trigger {
        case .userAcoustic: return "1a 注视插话"
        case .serverEvent: return "1a 服务端打断"
        case .stopPhrase(let phrase): return "1b 停口令（\(phrase)）"
        case .none: return "—"
        }
    }

    private func tuningSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double? = nil,
        format: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(title)
                    .font(.caption)
                Spacer()
                Text(String(format: format, value.wrappedValue))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            if let step {
                Slider(value: value, in: range, step: step)
            } else {
                Slider(value: value, in: range)
            }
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

    private func turnPhaseLabel(_ phase: TurnPhase) -> String {
        switch phase {
        case .idle: return "空闲"
        case .listening: return "聆听中"
        case .thinking: return "思考中"
        case .speaking: return "播放中"
        }
    }

    private func greetingSyncLabel(_ status: GreetingContextSyncStatus) -> String {
        switch status {
        case .notNeeded: return "无需同步"
        case .pending: return "同步中"
        case .synced: return "已同步"
        case .failed(let message): return "失败：\(message)"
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
            let activity = scene.conversationDiagnostics.offlineStatus == .inactive ? "打开上传中" : "打开本地收音中"
            return "\(activity)（\(threshold.rawValue)）"
        }
    }

    private func gazeDecisionLabel(_ decision: GazeGateDecision) -> String {
        switch decision {
        case .normal: return "正常（normal）"
        case .raised: return "提高门槛（raised）"
        case .paused: return "已暂停（paused）"
        }
    }

    private func mouthSpeakingLabel(_ speaking: Bool?) -> String {
        switch speaking {
        case .some(true): return "开口说话中（放行）"
        case .some(false): return "静止（拦截旁人声）"
        case .none: return "未启用（回退声学）"
        }
    }

    private func listeningModeLabel(_ mode: OnDeviceListeningMode) -> String {
        switch mode {
        case .inactive: return "休眠"
        case .playbackStopPhrase: return "1b 播放停口令"
        case .lookingCommandCheck: return "注视指令检测"
        case .mutedWakeWord: return "静音唤醒（小瓜）"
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
        let fillerSuffix = turn.fillerPhraseID != nil ? " · 垫场" : ""
        return "\(emotionPart) · skipped \(turn.skippedSentenceCount) · \(milliseconds(turn.metrics.mAnswer))\(fillerSuffix)"
    }

    private func presetCacheStatusLabel(_ status: PresetCacheStatus) -> String {
        switch status {
        case .ready: return "已就绪"
        case .missing: return "未生成"
        case .partial(let done, let total): return "部分完成（\(done)/\(total)）"
        case .stale(let reason): return "已过期（\(reason.rawValue)）"
        }
    }
}
