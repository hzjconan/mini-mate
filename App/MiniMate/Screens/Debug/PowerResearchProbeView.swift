import SwiftUI
import MMPerception

/// 008 US2 前置调研独立子页（T018 R2 + T019 R3）。
/// Debug 与 Release 均可用；未手动点击探测按钮时零运行副作用。
struct PowerResearchProbeView: View {
    let scene: AvatarScene

    private var probe: BrightnessR3Probe {
        scene.brightnessR3Probe
    }

    var body: some View {
        List {
            r2Section
            r3Section
        }
        .navigationTitle("US2 前置调研（R2 / R3）")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            scene.refreshR2VideoFormats()
            probe.refreshCurrentBrightness()
        }
    }

    // MARK: - R2：ARKit 人脸追踪降帧（T018）

    @ViewBuilder
    private var r2Section: some View {
        Section("R2：ARKit 人脸追踪降帧（T018）") {
            LabeledContent("人脸追踪状态", value: scene.isFaceTracked ? "已追踪" : "未追踪")
            LabeledContent(
                "当前人脸追踪帧率",
                value: scene.powerDiagnostics?.faceTrackingFPS.map { "\($0) fps" } ?? "—"
            )
            LabeledContent(
                "30 fps 候选格式",
                value: scene.r2SelectedReducedFormat?.summaryLine ?? "无（不支持 30 fps）"
            )

            Button("刷新支持视频格式") {
                scene.refreshR2VideoFormats()
            }
            .disabled(scene.isRunningR2SwitchBenchmark)

            if !scene.r2SupportedVideoFormats.isEmpty {
                DisclosureGroup("支持视频格式清单（\(scene.r2SupportedVideoFormats.count) 项）") {
                    ForEach(scene.r2SupportedVideoFormats) { format in
                        Text(format.summaryLine)
                            .font(.caption.monospaced())
                            .foregroundStyle(
                                format.id == scene.r2SelectedReducedFormat?.id ? .blue : .primary
                            )
                    }
                }
            }

            HStack {
                Button(scene.isRunningR2SwitchBenchmark ? "停止压测" : "开始 20 次格式切换压测") {
                    if scene.isRunningR2SwitchBenchmark {
                        scene.cancelR2SwitchBenchmark()
                    } else {
                        scene.startR2SwitchBenchmark()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(scene.isRunningR2SwitchBenchmark ? .red : .accentColor)
                .disabled(!scene.isRunningR2SwitchBenchmark && scene.r2SelectedReducedFormat == nil)

                Spacer()

                Text("\(scene.r2CompletedSwitches) / \(scene.r2TargetSwitches)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }

            if let status = scene.r2BenchmarkStatusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let report = scene.lastR2BenchmarkReport {
                HStack {
                    Text("T024 门禁判定")
                    Spacer()
                    Text(report.gatePassed ? "通过 (≤ 500 ms)" : "未通过")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (report.gatePassed ? Color.green : Color.red).opacity(0.18),
                            in: Capsule()
                        )
                        .foregroundStyle(report.gatePassed ? .green : .red)
                }

                if !report.gateFailureReasons.isEmpty {
                    Text(report.gateFailureReasons.joined(separator: "；"))
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                LabeledContent(
                    "切换中断 p50 / p90 / max",
                    value: "\(formatMillis(report.p50InterruptionSeconds)) / \(formatMillis(report.p90InterruptionSeconds)) / \(formatMillis(report.maxInterruptionSeconds))"
                )
                LabeledContent(
                    "实测帧率（30 / 默认）",
                    value: "\(formatFPS(report.avgMeasuredFPSReduced)) / \(formatFPS(report.avgMeasuredFPSDefault))"
                )
                LabeledContent(
                    "超时 / untracked / AR中断 / 离场",
                    value: "\(report.timedOutCount) / \(report.totalUntrackedFrameCount) / \(report.sessionInterruptionCount) / \(report.stateMachineLeaveCount)"
                )
            }

            Picker("手动格式（30 fps M_track 采样）", selection: Binding(
                get: { scene.r2ManualFormatMode },
                set: { scene.setR2ManualFormatMode($0) }
            )) {
                Text("默认格式").tag(AvatarScene.R2FormatOverrideMode.defaultFormat)
                Text("30 fps（R2 采样）").tag(AvatarScene.R2FormatOverrideMode.reduced30FPS)
            }
            .pickerStyle(.segmented)
            .disabled(scene.isRunningR2SwitchBenchmark || scene.r2SelectedReducedFormat == nil)

            let trackCount = scene.latencyRecorder.count(for: "M_track")
            LabeledContent(
                "当前 M_track（n / p50 / p90）",
                value: "\(trackCount) / \(formatMillis(scene.latencyRecorder.p50(for: "M_track"))) / \(formatMillis(scene.latencyRecorder.p90(for: "M_track")))"
            )
            Text("切至 30 fps 后点「清空指标」，退回主界面自然左右转头采集 ≥ 20 个 M_track 样本，再回本页导出报告并切回默认格式。")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("清空指标", role: .destructive) {
                scene.clearMetrics()
            }
            .disabled(trackCount == 0)

            ShareLink(item: scene.r2ReportMarkdown()) {
                Label("导出 R2 Markdown 报告", systemImage: "square.and.arrow.up")
            }
        }
    }

    // MARK: - R3：屏幕亮度 API 与生命周期（T019）

    @ViewBuilder
    private var r3Section: some View {
        Section("R3：屏幕亮度 API 与生命周期（T019）") {
            if let cp = probe.pendingForceKillCheckpoint {
                VStack(alignment: .leading, spacing: 6) {
                    Text("检测到 R3-4 强杀前检查点")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    let observed = probe.forceKillObservedBrightnessAtLaunch ?? probe.currentBrightness
                    Text(String(
                        format: "写入前原亮度：%.3f · 强杀前测试暗度：%.3f · 重启后： %@",
                        cp.originalBrightness,
                        cp.testDimBrightness,
                        observed.map { String(format: "%.3f", $0) } ?? "—"
                    ))
                    .font(.caption.monospaced())
                    Button("记录并清除检查点") {
                        probe.clearPendingCheckpoint()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.vertical, 4)
            }

            LabeledContent(
                "当前屏幕亮度",
                value: probe.currentBrightness.map { String(format: "%.3f", $0) } ?? "—"
            )

            if probe.isMonitoringLifecycle {
                LabeledContent(
                    "监测中（原 → 测试）",
                    value: String(
                        format: "%.3f → %.3f",
                        probe.monitoringOriginalBrightness ?? 0,
                        probe.monitoringTestDimBrightness ?? 0
                    )
                )
                HStack {
                    Text("影子 BrightnessSession")
                    Spacer()
                    Text(probe.shadowSessionSuspendedByUser ? "已判为用户手动覆盖" : "正常（容差内）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(probe.shadowSessionSuspendedByUser ? .orange : .green)
                }
            }

            if let status = probe.statusMessage {
                Text(status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Button(probe.isRunningAutomatedTest ? "R3-1 自动测试运行中…" : "运行 R3-1 自动测试") {
                Task {
                    await probe.runAutomatedReadWriteAndRampTest()
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(probe.isRunningAutomatedTest || probe.isMonitoringLifecycle)

            if let r = probe.lastAutomatedResult {
                LabeledContent(
                    "单步原/目标/立即/300ms",
                    value: String(
                        format: "%.2f → %.2f (%.2f / %.2f)",
                        r.originalBrightness,
                        r.targetBrightness,
                        r.immediateReadBack,
                        r.after300msReadBack
                    )
                )
                LabeledContent(
                    "单步误差 / 通知 / 同步",
                    value: String(
                        format: "%.4f / %d 次 / %@",
                        r.singleStepMaxReadError,
                        r.singleStepNotificationCount,
                        r.singleStepFiredSynchronously ? "含同步" : "否"
                    )
                )
                LabeledContent(
                    "30 Hz 过渡误差 / 通知 / 滞后",
                    value: String(
                        format: "%.4f / %d 次 / %@",
                        r.rampMaxReadError,
                        r.rampNotificationCount,
                        r.rampMaxNotificationLagDelta.map { String(format: "%.4f", $0) } ?? "—"
                    )
                )
                HStack {
                    Text("30 Hz 影子误判用户覆盖")
                    Spacer()
                    Text(r.rampTriggeredFalseUserOverrideInBrightnessSession ? "是（存在滞后风险）" : "否")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(
                            r.rampTriggeredFalseUserOverrideInBrightnessSession ? .red : .green
                        )
                }
            }

            Button(
                probe.isMonitoringLifecycle
                    ? "恢复原亮度并结束监测"
                    : "写入测试暗度并开始监测（不自动恢复）"
            ) {
                if probe.isMonitoringLifecycle {
                    probe.restoreOriginalBrightnessAndStop()
                } else {
                    probe.startLifecycleAndAutoBrightnessTest()
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(probe.isMonitoringLifecycle ? .red : .orange)
            .disabled(probe.isRunningAutomatedTest)

            Text("用于 R3-2（切后台）、R3-3（锁屏）、R3-4（强杀重开）与 R3-5（自动亮度 / 控制中心手动拖动）实测；切后台不自动恢复亮度。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !probe.events.isEmpty {
                DisclosureGroup("事件日志（\(probe.events.count) 条）") {
                    ForEach(probe.events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text("[\(event.category)] \(event.timestamp.formatted(date: .omitted, time: .standard))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                Spacer()
                                if let b = event.brightness {
                                    Text(String(format: "%.3f", b))
                                        .font(.caption2.monospaced())
                                }
                            }
                            Text(event.message)
                                .font(.caption)
                        }
                    }
                }

                Button("清空事件日志", role: .destructive) {
                    probe.clearEvents()
                }
            }

            ShareLink(item: probe.summaryMarkdown()) {
                Label("导出 R3 Markdown 报告", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func formatMillis(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        return String(format: "%.1f ms", seconds * 1000)
    }

    private func formatFPS(_ fps: Double?) -> String {
        guard let fps else { return "—" }
        return String(format: "%.1f fps", fps)
    }
}
