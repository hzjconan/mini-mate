import Foundation
import MMCore

/// R2 临时探测：ARKit 人脸追踪支持视频格式的纯值类型描述（跨平台可单测）。
public struct FaceTrackingVideoFormatInfo: Sendable, Equatable, Identifiable {
    public let id: Int
    public let framesPerSecond: Int
    public let width: Int
    public let height: Int
    public let captureDeviceType: String
    public let isVideoHDRSupported: Bool
    public let isRecommendedForHighResolutionFrameCapturing: Bool
    public let isDefault: Bool

    public init(
        id: Int,
        framesPerSecond: Int,
        width: Int,
        height: Int,
        captureDeviceType: String,
        isVideoHDRSupported: Bool,
        isRecommendedForHighResolutionFrameCapturing: Bool,
        isDefault: Bool
    ) {
        self.id = id
        self.framesPerSecond = framesPerSecond
        self.width = width
        self.height = height
        self.captureDeviceType = captureDeviceType
        self.isVideoHDRSupported = isVideoHDRSupported
        self.isRecommendedForHighResolutionFrameCapturing = isRecommendedForHighResolutionFrameCapturing
        self.isDefault = isDefault
    }

    public var pixelArea: Int {
        max(0, width) * max(0, height)
    }

    public var summaryLine: String {
        var tags: [String] = []
        if isVideoHDRSupported {
            tags.append("HDR")
        }
        if isRecommendedForHighResolutionFrameCapturing {
            tags.append("HiRes")
        }
        if isDefault {
            tags.append("默认")
        }
        let suffix = tags.isEmpty ? "" : " [\(tags.joined(separator: ", "))]"
        return "#\(id) \(width)x\(height) @ \(framesPerSecond) fps · \(captureDeviceType)\(suffix)"
    }
}

/// R2 临时探测：确定性挑选默认格式与目标低帧率格式（默认 30 fps）。
public enum FaceTrackingVideoFormatSelector {
    /// 返回首个 `isDefault == true` 的格式；若均非默认则返回 `formats.first`。
    public static func selectDefaultFormat(
        from formats: [FaceTrackingVideoFormatInfo]
    ) -> FaceTrackingVideoFormatInfo? {
        formats.first(where: \.isDefault) ?? formats.first
    }

    /// 确定性挑选目标帧率（默认 30 fps）格式：
    /// 1. 仅保留 `framesPerSecond == targetFPS` 的候选；无则返回 `nil`。
    /// 2. 依次按：与默认格式 `captureDeviceType` 一致 > 与默认格式 `isVideoHDRSupported` 一致 >
    ///    `abs(pixelArea - defaultArea)` 更小 > `pixelArea` 更小 > `id` 更小 排序取首项。
    public static func selectReducedFormat(
        from formats: [FaceTrackingVideoFormatInfo],
        targetFPS: Int = 30
    ) -> FaceTrackingVideoFormatInfo? {
        let candidates = formats.filter { $0.framesPerSecond == targetFPS }
        guard !candidates.isEmpty else { return nil }

        let defaultFormat = selectDefaultFormat(from: formats)

        return candidates.sorted { lhs, rhs in
            if let def = defaultFormat {
                let lhsDeviceMatch = lhs.captureDeviceType == def.captureDeviceType
                let rhsDeviceMatch = rhs.captureDeviceType == def.captureDeviceType
                if lhsDeviceMatch != rhsDeviceMatch {
                    return lhsDeviceMatch
                }

                let lhsHDRMatch = lhs.isVideoHDRSupported == def.isVideoHDRSupported
                let rhsHDRMatch = rhs.isVideoHDRSupported == def.isVideoHDRSupported
                if lhsHDRMatch != rhsHDRMatch {
                    return lhsHDRMatch
                }

                let lhsAreaDiff = abs(lhs.pixelArea - def.pixelArea)
                let rhsAreaDiff = abs(rhs.pixelArea - def.pixelArea)
                if lhsAreaDiff != rhsAreaDiff {
                    return lhsAreaDiff < rhsAreaDiff
                }
            }

            if lhs.pixelArea != rhs.pixelArea {
                return lhs.pixelArea < rhs.pixelArea
            }
            return lhs.id < rhs.id
        }.first
    }
}

/// 单次视频格式切换窗口的追踪中断与稳态帧率样本。
public struct FaceTrackingSwitchSample: Sendable, Equatable, Identifiable {
    public let id: Int
    public let fromFPS: Int
    public let toFPS: Int
    public let maxTrackedGapSeconds: TimeInterval
    public let untrackedFrameCount: Int
    public let postSwitchFrameCount: Int
    public let measuredPostSwitchFPS: Double?
    public let timedOut: Bool
    public let sawSessionInterruption: Bool
    public let sawStateMachineLeave: Bool

    public init(
        id: Int,
        fromFPS: Int,
        toFPS: Int,
        maxTrackedGapSeconds: TimeInterval,
        untrackedFrameCount: Int,
        postSwitchFrameCount: Int,
        measuredPostSwitchFPS: Double?,
        timedOut: Bool,
        sawSessionInterruption: Bool,
        sawStateMachineLeave: Bool
    ) {
        self.id = id
        self.fromFPS = fromFPS
        self.toFPS = toFPS
        self.maxTrackedGapSeconds = maxTrackedGapSeconds
        self.untrackedFrameCount = untrackedFrameCount
        self.postSwitchFrameCount = postSwitchFrameCount
        self.measuredPostSwitchFPS = measuredPostSwitchFPS
        self.timedOut = timedOut
        self.sawSessionInterruption = sawSessionInterruption
        self.sawStateMachineLeave = sawStateMachineLeave
    }
}

/// R2 临时探测：格式切换观测窗口状态机（防旧帧滑过遮蔽 + 防尾段静默假通过）。
public struct FaceTrackingSwitchWindowTracker: Sendable, Equatable {
    private struct ActiveWindow: Sendable, Equatable {
        let index: Int
        let fromFPS: Int
        let toFPS: Int
        let startedAt: TimeInterval
        var maxTrackedGapSeconds: TimeInterval = 0
        var untrackedFrameCount: Int = 0
        var postSwitchTrackedCount: Int = 0
        var postSwitchFrameTimes: [TimeInterval] = []
        var sawSessionInterruption: Bool = false
    }

    public private(set) var lastTrackedUptime: TimeInterval?
    private var lastObservedUptime: TimeInterval?
    private var activeWindow: ActiveWindow?

    public var isWindowActive: Bool {
        activeWindow != nil
    }

    public init() {}

    /// 喂入单调时间帧事件；忽略非有限时间或时间倒退（uptime < lastObservedUptime）。
    public mutating func observeFrame(at uptime: TimeInterval, isFaceTracked: Bool) {
        guard uptime.isFinite else { return }
        if let lastObserved = lastObservedUptime, uptime < lastObserved {
            return
        }
        lastObservedUptime = uptime

        guard var window = activeWindow else {
            if isFaceTracked {
                lastTrackedUptime = uptime
            }
            return
        }

        window.postSwitchFrameTimes.append(uptime)
        if isFaceTracked {
            let gap = lastTrackedUptime.map { max(0, uptime - $0) } ?? max(0, uptime - window.startedAt)
            window.maxTrackedGapSeconds = max(window.maxTrackedGapSeconds, gap)
            lastTrackedUptime = uptime
            window.postSwitchTrackedCount += 1
        } else {
            window.untrackedFrameCount += 1
        }
        activeWindow = window
    }

    /// 在活跃窗口内收到 ARSession 系统中断时打标。
    public mutating func observeSessionInterruption() {
        guard activeWindow != nil else { return }
        activeWindow?.sawSessionInterruption = true
    }

    /// 开启一次切换观测窗口，保留切前 `lastTrackedUptime` 以便桥接跨切换间隔。
    public mutating func beginSwitch(index: Int, fromFPS: Int, toFPS: Int, at uptime: TimeInterval) {
        let safeStart = uptime.isFinite ? uptime : (lastObservedUptime ?? 0)
        activeWindow = ActiveWindow(
            index: index,
            fromFPS: fromFPS,
            toFPS: toFPS,
            startedAt: safeStart
        )
    }

    /// 结束当前切换观测窗口并产出样本；无活跃窗口时返回 nil。
    public mutating func finishSwitch(
        at endUptime: TimeInterval,
        sawStateMachineLeave: Bool = false
    ) -> FaceTrackingSwitchSample? {
        guard let window = activeWindow else { return nil }
        activeWindow = nil

        let rawEnd = endUptime.isFinite ? endUptime : window.startedAt
        let safeEnd = max(rawEnd, window.startedAt)
        let settleDuration = safeEnd - window.startedAt
        let halfPoint = window.startedAt + settleDuration * 0.5
        let trailingGap = max(0, safeEnd - (lastTrackedUptime ?? window.startedAt))

        let timedOut = (window.postSwitchTrackedCount == 0)
            || ((lastTrackedUptime ?? window.startedAt) < halfPoint && trailingGap > 0.5)
        let finalMaxGap = timedOut
            ? max(window.maxTrackedGapSeconds, trailingGap)
            : window.maxTrackedGapSeconds

        let tailTimes = window.postSwitchFrameTimes.filter { $0 >= halfPoint }
        let measuredPostSwitchFPS: Double?
        if tailTimes.count >= 2,
           let first = tailTimes.first,
           let last = tailTimes.last,
           last - first > 1e-6
        {
            measuredPostSwitchFPS = Double(tailTimes.count - 1) / (last - first)
        } else {
            measuredPostSwitchFPS = nil
        }

        return FaceTrackingSwitchSample(
            id: window.index,
            fromFPS: window.fromFPS,
            toFPS: window.toFPS,
            maxTrackedGapSeconds: finalMaxGap,
            untrackedFrameCount: window.untrackedFrameCount,
            postSwitchFrameCount: window.postSwitchFrameTimes.count,
            measuredPostSwitchFPS: measuredPostSwitchFPS,
            timedOut: timedOut,
            sawSessionInterruption: window.sawSessionInterruption,
            sawStateMachineLeave: sawStateMachineLeave
        )
    }
}

/// R2 临时探测：20 次格式切换汇总与 T024 门禁评估报告。
public struct FaceTrackingSwitchBenchmarkReport: Sendable, Equatable {
    private static let switchGapMetric = "R2_switch_gap"

    public let supportedFormats: [FaceTrackingVideoFormatInfo]
    public let defaultFormat: FaceTrackingVideoFormatInfo?
    public let reducedFormat: FaceTrackingVideoFormatInfo?
    public let samples: [FaceTrackingSwitchSample]
    public let maxAllowedInterruptionSeconds: TimeInterval
    public let requiredSwitchCount: Int
    public let p50InterruptionSeconds: TimeInterval?
    public let p90InterruptionSeconds: TimeInterval?
    public let maxInterruptionSeconds: TimeInterval?
    public let timedOutCount: Int
    public let totalUntrackedFrameCount: Int
    public let sessionInterruptionCount: Int
    public let stateMachineLeaveCount: Int
    public let avgMeasuredFPSReduced: Double?
    public let avgMeasuredFPSDefault: Double?
    public let gatePassed: Bool
    public let gateFailureReasons: [String]

    public static func evaluate(
        supportedFormats: [FaceTrackingVideoFormatInfo],
        samples: [FaceTrackingSwitchSample],
        maxAllowedInterruptionSeconds: TimeInterval = 0.5,
        requiredSwitchCount: Int = 20
    ) -> FaceTrackingSwitchBenchmarkReport {
        let defaultFormat = FaceTrackingVideoFormatSelector.selectDefaultFormat(from: supportedFormats)
        let reducedFormat = FaceTrackingVideoFormatSelector.selectReducedFormat(from: supportedFormats, targetFPS: 30)

        var recorder = LatencyRecorder()
        for sample in samples {
            recorder.record(sample.maxTrackedGapSeconds, metric: switchGapMetric)
        }

        let p50 = recorder.p50(for: switchGapMetric)
        let p90 = recorder.p90(for: switchGapMetric)
        let maxGap = samples.map(\.maxTrackedGapSeconds).max()
        let timedOutCount = samples.filter(\.timedOut).count
        let totalUntracked = samples.reduce(0) { $0 + $1.untrackedFrameCount }
        let sessionInterruptions = samples.filter(\.sawSessionInterruption).count
        let stateMachineLeaves = samples.filter(\.sawStateMachineLeave).count

        let reducedTargetFPS = reducedFormat?.framesPerSecond ?? 30
        let reducedFPSValues = samples
            .filter { $0.toFPS == reducedTargetFPS }
            .compactMap(\.measuredPostSwitchFPS)
        let avgMeasuredFPSReduced = reducedFPSValues.isEmpty
            ? nil
            : reducedFPSValues.reduce(0, +) / Double(reducedFPSValues.count)

        let defaultFPSValues: [Double]
        if let defaultFPS = defaultFormat?.framesPerSecond, defaultFPS != reducedTargetFPS {
            defaultFPSValues = samples
                .filter { $0.toFPS == defaultFPS }
                .compactMap(\.measuredPostSwitchFPS)
        } else {
            defaultFPSValues = samples
                .filter { $0.toFPS != reducedTargetFPS }
                .compactMap(\.measuredPostSwitchFPS)
        }
        let avgMeasuredFPSDefault = defaultFPSValues.isEmpty
            ? nil
            : defaultFPSValues.reduce(0, +) / Double(defaultFPSValues.count)

        var failureReasons: [String] = []
        if reducedFormat == nil {
            failureReasons.append("未发现 30 fps 支持格式")
        }
        if samples.count < requiredSwitchCount {
            failureReasons.append("有效切换样本不足（\(samples.count)/\(requiredSwitchCount)）")
        }
        if timedOutCount > 0 {
            failureReasons.append("存在 \(timedOutCount) 次切换追踪超时未恢复")
        }
        if sessionInterruptions > 0 {
            failureReasons.append("切换触发了 \(sessionInterruptions) 次 ARSession 中断")
        }
        if let maxGap {
            if maxGap > maxAllowedInterruptionSeconds + 1e-9 {
                failureReasons.append(
                    String(
                        format: "最大追踪中断 %.1f ms 超过 %.0f ms 门禁",
                        maxGap * 1000,
                        maxAllowedInterruptionSeconds * 1000
                    )
                )
            }
        } else if requiredSwitchCount == 0 {
            failureReasons.append("无有效切换样本")
        }

        return FaceTrackingSwitchBenchmarkReport(
            supportedFormats: supportedFormats,
            defaultFormat: defaultFormat,
            reducedFormat: reducedFormat,
            samples: samples,
            maxAllowedInterruptionSeconds: maxAllowedInterruptionSeconds,
            requiredSwitchCount: requiredSwitchCount,
            p50InterruptionSeconds: p50,
            p90InterruptionSeconds: p90,
            maxInterruptionSeconds: maxGap,
            timedOutCount: timedOutCount,
            totalUntrackedFrameCount: totalUntracked,
            sessionInterruptionCount: sessionInterruptions,
            stateMachineLeaveCount: stateMachineLeaves,
            avgMeasuredFPSReduced: avgMeasuredFPSReduced,
            avgMeasuredFPSDefault: avgMeasuredFPSDefault,
            gatePassed: failureReasons.isEmpty,
            gateFailureReasons: failureReasons
        )
    }

    public func summaryMarkdown(
        trackLatencyCount: Int = 0,
        trackP50Seconds: TimeInterval? = nil,
        trackP90Seconds: TimeInterval? = nil
    ) -> String {
        var lines: [String] = []
        lines.append("# 008 R2 ARKit 人脸追踪降帧实测报告（T018）")
        lines.append("")
        lines.append("- **T024 门禁结论**：\(gatePassed ? "通过" : "未通过")（阈值 ≤ \(Int((maxAllowedInterruptionSeconds * 1000).rounded())) ms，样本 \(samples.count)/\(requiredSwitchCount)）")
        if !gateFailureReasons.isEmpty {
            lines.append("- **未通过原因**：\(gateFailureReasons.joined(separator: "；"))")
        }
        if let defaultFormat {
            lines.append("- **默认格式**：\(defaultFormat.summaryLine)")
        } else {
            lines.append("- **默认格式**：无")
        }
        if let reducedFormat {
            lines.append("- **30 fps 候选格式**：\(reducedFormat.summaryLine)")
        } else {
            lines.append("- **30 fps 候选格式**：无")
        }
        lines.append("")

        lines.append("## 支持视频格式列表（\(supportedFormats.count) 项）")
        if supportedFormats.isEmpty {
            lines.append("- （空）")
        } else {
            for format in supportedFormats {
                lines.append("- \(format.summaryLine)")
            }
        }
        lines.append("")

        lines.append("## 切换追踪中断统计")
        lines.append("- p50 中断：\(Self.formatMillis(p50InterruptionSeconds))")
        lines.append("- p90 中断：\(Self.formatMillis(p90InterruptionSeconds))")
        lines.append("- 最大中断：\(Self.formatMillis(maxInterruptionSeconds))")
        lines.append("- 超时次数：\(timedOutCount)")
        lines.append("- 累计 untracked 帧数：\(totalUntrackedFrameCount)")
        lines.append("- ARSession 中断次数：\(sessionInterruptionCount)")
        lines.append("- 状态机离场次数：\(stateMachineLeaveCount)")
        lines.append("- 降帧后实测均帧率：\(Self.formatFPS(avgMeasuredFPSReduced))")
        lines.append("- 切回默认后实测均帧率：\(Self.formatFPS(avgMeasuredFPSDefault))")
        lines.append("")

        lines.append("## M_track 采样（当前指标快照）")
        lines.append("- M_track 样本数：\(trackLatencyCount)")
        lines.append("- M_track p50：\(Self.formatMillis(trackP50Seconds))")
        lines.append("- M_track p90：\(Self.formatMillis(trackP90Seconds))")

        if !samples.isEmpty {
            lines.append("")
            lines.append("## 逐次切换明细")
            lines.append("| # | 方向 | 最大中断 | 实测帧率 | untracked | 超时 | AR中断 | 离场 |")
            lines.append("| :-: | :-: | :-: | :-: | :-: | :-: | :-: | :-: |")
            for s in samples {
                let dir = "\(s.fromFPS)→\(s.toFPS)"
                let gap = Self.formatMillis(s.maxTrackedGapSeconds)
                let fps = Self.formatFPS(s.measuredPostSwitchFPS)
                lines.append(
                    "| \(s.id) | \(dir) | \(gap) | \(fps) | \(s.untrackedFrameCount) | \(s.timedOut ? "是" : "否") | \(s.sawSessionInterruption ? "是" : "否") | \(s.sawStateMachineLeave ? "是" : "否") |"
                )
            }
        }

        return lines.joined(separator: "\n") + "\n"
    }

    private static func formatMillis(_ seconds: TimeInterval?) -> String {
        guard let seconds else { return "—" }
        return String(format: "%.1f ms", seconds * 1000)
    }

    private static func formatFPS(_ fps: Double?) -> String {
        guard let fps else { return "—" }
        return String(format: "%.1f fps", fps)
    }
}
