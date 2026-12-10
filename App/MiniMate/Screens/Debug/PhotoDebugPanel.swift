import CoreGraphics
import Foundation
import Observation
import SwiftUI
import MMCore
import MMAvatar
import MMPerception
import MMPhoto

private struct PhotoCaptureProbeRecord: Identifiable {
    let id = UUID()
    let method: String
    let width: Int
    let height: Int
    let faceCount: Int
    let durationMilliseconds: Double
    let error: String?
}

private struct AvatarSnapshotProbeRecord: Identifiable {
    let id = UUID()
    let durationMilliseconds: Double
    let outputWidth: Int
    let outputHeight: Int
    let synchronizedEntityCount: Int
    let copiedSkeletalPoseCount: Int
    let copiedBlendShapeCount: Int
    let includedHeartEffect: Bool
    let error: String?
}

private struct MouthCurvePoint {
    let timestamp: TimeInterval
    let openness: Double
}

/// 口型数值样本：单帧内所有 face 的 trackID 与 openness，不含任何图像数据。
private struct MouthFrameSampleRecord {
    let timestamp: TimeInterval
    let channel: MouthChannel
    let faces: [(trackID: Int, openness: Double)]
}

private struct SpeakingTransitionRecord {
    let timestamp: TimeInterval
    let isSpeaking: Bool
    /// 单调递增序号：ARKit/Vision 同 timestamp 时按因果到达顺序排序。
    let sequence: Int
}

private let mouthSampleRetentionSeconds: TimeInterval = 12

/// 拍照技术探针页面模型。图像引用只用于屏幕显示；导出仅包含数值、分辨率、耗时与错误文本。
@MainActor
@Observable
private final class PhotoDebugPanelModel {
    let scene: AvatarScene

    var captureMethodText = "—"
    var videoFormats: [CaptureVideoFormatSummary] = []
    var isCapturing = false
    var latestPhotoImage: CGImage?
    var latestPhotoSummary = "—"
    var captureError: String?
    var captureRecords: [PhotoCaptureProbeRecord] = []

    var isPreviewEnabled = false
    var previewFPS: Double = 15
    var latestPreviewImage: CGImage?
    var previewMeasuredFPS = 0
    var previewInputCount = 0
    var previewOutputCount = 0
    var previewDroppedConversionCount = 0

    var isSnapshotting = false
    var latestSnapshotImage: CGImage?
    var latestSnapshotSummary = "—"
    var snapshotError: String?
    var snapshotRecords: [AvatarSnapshotProbeRecord] = []

    var isMouthEnabled = false
    var arkitMeasuredFPS = 0
    var visionMeasuredFPS = 0
    var latestARKitFaceCount = 0
    var latestVisionFaceCount = 0
    var maxVisionFaceCount = 0
    var isAnyoneSpeaking = false
    var arkitMouthPoints: [MouthCurvePoint] = []
    var visionMouthPoints: [MouthCurvePoint] = []
    @ObservationIgnored private var mouthFrameSamples: [MouthFrameSampleRecord] = []
    @ObservationIgnored private var speakingTransitions: [SpeakingTransitionRecord] = []
    /// 至今见过的最大样本时间戳；Vision 样本异步乱序返回，prune 必须用它而非当前帧时间。
    @ObservationIgnored private var maxMouthSampleTimestamp: TimeInterval?
    @ObservationIgnored private var speakingTransitionSequence = 0
    private(set) var mouthSampleARKitCount = 0
    private(set) var mouthSampleVisionCount = 0

    var isFaceCurrentlyTracked = false
    var trackedToLostCount = 0
    var accumulatedLostSeconds: TimeInterval = 0
    var longestLostSeconds: TimeInterval = 0
    var renderFPS: Double = 0
    var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    var faceTrackingFPS: Int?

    var hasARKitSource: Bool {
        #if os(iOS)
        return scene.debugARKitPerceptionSource != nil
        #else
        return false
        #endif
    }

    @ObservationIgnored private var captureTask: Task<Void, Never>?
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var snapshotTask: Task<Void, Never>?
    @ObservationIgnored private var mouthTask: Task<Void, Never>?
    @ObservationIgnored private var featuresTask: Task<Void, Never>?
    @ObservationIgnored private var statsTask: Task<Void, Never>?
    @ObservationIgnored private var speakingDetector = SpeakingMotionDetector()
    @ObservationIgnored private var previewFrameTimes: [TimeInterval] = []
    @ObservationIgnored private var arkitFrameTimes: [TimeInterval] = []
    @ObservationIgnored private var visionFrameTimes: [TimeInterval] = []
    @ObservationIgnored private var previousFeatureTracked: Bool?
    @ObservationIgnored private var previousFeatureTimestamp: TimeInterval?
    @ObservationIgnored private var currentLossStartedAt: TimeInterval?

    init(scene: AvatarScene) {
        self.scene = scene
    }

    func start() {
        refreshStaticInfo()
        startFeaturesProbeIfNeeded()
        startStatsPollingIfNeeded()
    }

    func stop() {
        setMouthEnabled(false)
        setPreviewEnabled(false)
        captureTask?.cancel()
        captureTask = nil
        isCapturing = false
        snapshotTask?.cancel()
        snapshotTask = nil
        isSnapshotting = false
        previewTask?.cancel()
        previewTask = nil
        featuresTask?.cancel()
        featuresTask = nil
        statsTask?.cancel()
        statsTask = nil
        scene.setPhotoProbeGestureSuspended(false)
    }

    func refreshStaticInfo() {
        #if os(iOS)
        if let source = scene.debugARKitPerceptionSource {
            captureMethodText = source.captureMethod.rawValue
            videoFormats = source.captureVideoFormats
        } else {
            captureMethodText = "ARKit 源不可用"
            videoFormats = []
        }
        #endif
    }

    func runCapture() {
        guard !isCapturing else { return }
        #if os(iOS)
        guard let source = scene.debugARKitPerceptionSource else {
            captureError = "ARKit 感知源不可用"
            return
        }
        isCapturing = true
        captureError = nil
        captureTask?.cancel()
        captureTask = Task { [weak self] in
            guard let self else { return }
            let startedAt = ProcessInfo.processInfo.systemUptime
            do {
                let photo = try await source.capture()
                guard !Task.isCancelled else { return }
                let duration = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
                self.latestPhotoImage = photo.image
                self.latestPhotoSummary = "\(photo.image.width)×\(photo.image.height) · \(photo.method.rawValue) · faces \(photo.faceRects.count) · \(formatMilliseconds(duration))"
                self.captureRecords.insert(PhotoCaptureProbeRecord(
                    method: photo.method.rawValue,
                    width: photo.image.width,
                    height: photo.image.height,
                    faceCount: photo.faceRects.count,
                    durationMilliseconds: duration,
                    error: nil
                ), at: 0)
                self.captureRecords = Array(self.captureRecords.prefix(20))
            } catch {
                guard !Task.isCancelled else { return }
                let duration = (ProcessInfo.processInfo.systemUptime - startedAt) * 1000
                self.captureError = String(describing: error)
                self.captureRecords.insert(PhotoCaptureProbeRecord(
                    method: "—",
                    width: 0,
                    height: 0,
                    faceCount: 0,
                    durationMilliseconds: duration,
                    error: String(describing: error)
                ), at: 0)
                self.captureRecords = Array(self.captureRecords.prefix(20))
            }
            self.isCapturing = false
        }
        #endif
    }

    func setPreviewEnabled(_ enabled: Bool) {
        guard isPreviewEnabled != enabled else { return }
        isPreviewEnabled = enabled
        previewTask?.cancel()
        previewTask = nil
        latestPreviewImage = nil
        previewFrameTimes.removeAll()
        previewMeasuredFPS = 0
        guard enabled else { return }
        startPreviewStream()
    }

    func setPreviewFPS(_ fps: Double) {
        guard previewFPS != fps else { return }
        previewFPS = fps
        if isPreviewEnabled {
            previewTask?.cancel()
            previewTask = nil
            latestPreviewImage = nil
            previewFrameTimes.removeAll()
            previewMeasuredFPS = 0
            startPreviewStream()
        }
    }

    private func startPreviewStream() {
        #if os(iOS)
        guard let source = scene.debugARKitPerceptionSource else { return }
        let fps = previewFPS
        previewTask = Task { [weak self] in
            guard let self else { return }
            for await frame in source.previewFrames(maxFPS: fps) {
                if Task.isCancelled { break }
                self.latestPreviewImage = frame.image
                self.previewFrameTimes.append(frame.timestamp)
                self.previewFrameTimes.removeAll { frame.timestamp - $0 > 1.0 }
                self.previewMeasuredFPS = self.previewFrameTimes.count
                self.refreshPreviewDiagnostics()
            }
        }
        #endif
    }

    private func refreshPreviewDiagnostics() {
        #if os(iOS)
        if let diagnostics = scene.debugARKitPerceptionSource?.photoPreviewPipelineDiagnostics {
            previewInputCount = diagnostics.inputFrameCount
            previewOutputCount = diagnostics.outputFrameCount
            previewDroppedConversionCount = diagnostics.droppedConversionCount
        }
        #endif
    }

    func runSnapshot() {
        guard !isSnapshotting else { return }
        isSnapshotting = true
        snapshotError = nil
        snapshotTask?.cancel()
        snapshotTask = Task { [weak self] in
            guard let self else { return }
            var usedSnapshotter: AvatarOffscreenSnapshotter?
            do {
                let snapshotter = try self.scene.makePhotoSnapshotterForDebug()
                usedSnapshotter = snapshotter
                let image = try await snapshotter.snapshot(pixelHeight: 768)
                guard !Task.isCancelled else { return }
                let diagnostics = snapshotter.lastDiagnostics
                self.latestSnapshotImage = image
                if let diagnostics {
                    self.latestSnapshotSummary = "\(diagnostics.outputPixelWidth)×\(diagnostics.outputPixelHeight) · \(formatMilliseconds(diagnostics.durationMilliseconds)) · entities \(diagnostics.synchronizedEntityCount)"
                    self.snapshotRecords.insert(AvatarSnapshotProbeRecord(
                        durationMilliseconds: diagnostics.durationMilliseconds,
                        outputWidth: diagnostics.outputPixelWidth,
                        outputHeight: diagnostics.outputPixelHeight,
                        synchronizedEntityCount: diagnostics.synchronizedEntityCount,
                        copiedSkeletalPoseCount: diagnostics.copiedSkeletalPoseCount,
                        copiedBlendShapeCount: diagnostics.copiedBlendShapeCount,
                        includedHeartEffect: diagnostics.includedHeartEffect,
                        error: nil
                    ), at: 0)
                } else {
                    self.latestSnapshotSummary = "\(image.width)×\(image.height)"
                }
                self.snapshotRecords = Array(self.snapshotRecords.prefix(10))
            } catch {
                guard !Task.isCancelled else { return }
                let diagnostics = usedSnapshotter?.lastDiagnostics
                self.snapshotError = String(describing: error)
                self.snapshotRecords.insert(AvatarSnapshotProbeRecord(
                    durationMilliseconds: diagnostics?.durationMilliseconds ?? 0,
                    outputWidth: diagnostics?.outputPixelWidth ?? 0,
                    outputHeight: diagnostics?.outputPixelHeight ?? 0,
                    synchronizedEntityCount: diagnostics?.synchronizedEntityCount ?? 0,
                    copiedSkeletalPoseCount: diagnostics?.copiedSkeletalPoseCount ?? 0,
                    copiedBlendShapeCount: diagnostics?.copiedBlendShapeCount ?? 0,
                    includedHeartEffect: diagnostics?.includedHeartEffect ?? false,
                    error: String(describing: error)
                ), at: 0)
                self.snapshotRecords = Array(self.snapshotRecords.prefix(10))
            }
            self.isSnapshotting = false
        }
    }

    func setMouthEnabled(_ enabled: Bool) {
        guard isMouthEnabled != enabled else { return }
        isMouthEnabled = enabled
        scene.setPhotoProbeGestureSuspended(enabled)
        mouthTask?.cancel()
        mouthTask = nil
        guard enabled else { return }

        // 重新开启时清空上一段采样，避免 12 秒保留窗口内的旧样本污染新一段。
        clearMouthSamples()
        arkitMouthPoints.removeAll()
        visionMouthPoints.removeAll()
        arkitFrameTimes.removeAll()
        visionFrameTimes.removeAll()
        maxVisionFaceCount = 0

        #if os(iOS)
        guard let source = scene.debugARKitPerceptionSource else {
            isMouthEnabled = false
            scene.setPhotoProbeGestureSuspended(false)
            return
        }
        mouthTask = Task { [weak self] in
            guard let self else { return }
            for await frame in source.mouthActivity() {
                if Task.isCancelled { break }
                self.ingestMouthFrame(frame)
            }
        }
        #endif
    }

    /// 只清空数值样本与说话状态，不中断订阅，也不改变手势检测让出状态。
    func clearMouthSamples() {
        mouthFrameSamples.removeAll()
        speakingTransitions.removeAll()
        maxMouthSampleTimestamp = nil
        speakingTransitionSequence = 0
        mouthSampleARKitCount = 0
        mouthSampleVisionCount = 0
        speakingDetector.reset()
        isAnyoneSpeaking = false
    }

    private func ingestMouthFrame(_ frame: MouthActivityFrame) {
        let wasSpeaking = isAnyoneSpeaking
        isAnyoneSpeaking = speakingDetector.ingest(frame)
        if isAnyoneSpeaking != wasSpeaking {
            speakingTransitionSequence += 1
            speakingTransitions.append(SpeakingTransitionRecord(
                timestamp: frame.timestamp,
                isSpeaking: isAnyoneSpeaking,
                sequence: speakingTransitionSequence
            ))
        }

        // 数值采样：按帧保存全部 face；Vision 样本异步乱序返回，prune 用至今见过的最大时间戳。
        mouthFrameSamples.append(MouthFrameSampleRecord(
            timestamp: frame.timestamp,
            channel: frame.channel,
            faces: frame.faces.map { (trackID: $0.trackID, openness: Double($0.openness)) }
        ))
        let newestTimestamp = max(maxMouthSampleTimestamp ?? frame.timestamp, frame.timestamp)
        maxMouthSampleTimestamp = newestTimestamp
        mouthFrameSamples.removeAll { newestTimestamp - $0.timestamp > mouthSampleRetentionSeconds }
        // 变化记录按同一保留窗口裁剪，避免长时间开启后无界增长或出现负相对时间。
        speakingTransitions.removeAll { newestTimestamp - $0.timestamp > mouthSampleRetentionSeconds }
        mouthSampleARKitCount = mouthFrameSamples.reduce(0) { $0 + ($1.channel == .arkit ? 1 : 0) }
        mouthSampleVisionCount = mouthFrameSamples.count - mouthSampleARKitCount

        let openness = frame.faces.map(\.openness).max().map { Double($0) }
        switch frame.channel {
        case .arkit:
            latestARKitFaceCount = frame.faces.count
            arkitFrameTimes.append(frame.timestamp)
            arkitFrameTimes.removeAll { frame.timestamp - $0 > 1.0 }
            arkitMeasuredFPS = arkitFrameTimes.count
            if let openness {
                arkitMouthPoints.append(MouthCurvePoint(timestamp: frame.timestamp, openness: openness))
            }
            arkitMouthPoints.removeAll { frame.timestamp - $0.timestamp > 3.0 }
        case .vision:
            latestVisionFaceCount = frame.faces.count
            maxVisionFaceCount = max(maxVisionFaceCount, frame.faces.count)
            visionFrameTimes.append(frame.timestamp)
            visionFrameTimes.removeAll { frame.timestamp - $0 > 1.0 }
            visionMeasuredFPS = visionFrameTimes.count
            if let openness {
                visionMouthPoints.append(MouthCurvePoint(timestamp: frame.timestamp, openness: openness))
            }
            visionMouthPoints.removeAll { frame.timestamp - $0.timestamp > 3.0 }
        }
    }

    private func startFeaturesProbeIfNeeded() {
        guard featuresTask == nil else { return }
        #if os(iOS)
        guard let source = scene.debugARKitPerceptionSource else { return }
        featuresTask = Task { [weak self] in
            guard let self else { return }
            for await features in source.features {
                if Task.isCancelled { break }
                self.ingestFeatureFrame(features)
            }
        }
        #endif
    }

    private func ingestFeatureFrame(_ features: PerceptionFeatures) {
        let tracked = features.isFaceTracked
        if previousFeatureTracked == true, !tracked {
            trackedToLostCount += 1
            currentLossStartedAt = features.timestamp
        } else if previousFeatureTracked == false, tracked {
            if let started = currentLossStartedAt {
                longestLostSeconds = max(longestLostSeconds, max(0, features.timestamp - started))
            }
            currentLossStartedAt = nil
        }
        // 丢失期间按帧间隔增量累计，恢复帧的最后一个间隔也计入，避免低估总时长。
        if previousFeatureTracked == false,
           let previousTimestamp = previousFeatureTimestamp,
           features.timestamp > previousTimestamp
        {
            accumulatedLostSeconds += features.timestamp - previousTimestamp
        }
        if !tracked, let started = currentLossStartedAt {
            longestLostSeconds = max(longestLostSeconds, max(0, features.timestamp - started))
        }
        previousFeatureTracked = tracked
        previousFeatureTimestamp = features.timestamp
        isFaceCurrentlyTracked = tracked
    }

    private func startStatsPollingIfNeeded() {
        guard statsTask == nil else { return }
        statsTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                self.refreshStats()
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    private func refreshStats() {
        renderFPS = scene.measuredRenderFPS()
        thermalState = scene.thermalState
        #if os(iOS)
        let fps = scene.debugARKitPerceptionSource?.currentFaceTrackingFramesPerSecond ?? 0
        faceTrackingFPS = fps > 0 ? fps : nil
        #endif
        refreshPreviewDiagnostics()
    }

    func exportMarkdown() -> String {
        var lines: [String] = [
            "# 005 US1 拍照技术探针导出",
            "",
            "## 视频格式",
            "| index | 分辨率 | fps | 推荐高分辨率 | HDR | 当前 |",
            "|---:|---:|---:|---|---|---|",
        ]
        for (index, format) in videoFormats.enumerated() {
            lines.append("| \(index) | \(format.width)×\(format.height) | \(format.framesPerSecond) | \(format.isRecommendedForHighResolutionFrameCapturing) | \(format.isVideoHDRSupported) | \(format.isCurrent) |")
        }
        lines += [
            "",
            "## 拍照记录（最多 20 条，不含图像）",
            "| # | method | 分辨率 | faces | 耗时 ms | 错误 |",
            "|---:|---|---:|---:|---:|---|",
        ]
        for (index, record) in captureRecords.enumerated() {
            lines.append("| \(index + 1) | \(record.method) | \(record.width)×\(record.height) | \(record.faceCount) | \(formatMilliseconds(record.durationMilliseconds)) | \(record.error ?? "—") |")
        }
        lines += [
            "",
            "## 预览统计",
            "- 输入帧：\(previewInputCount)",
            "- 输出帧：\(previewOutputCount)",
            "- 丢弃转换：\(previewDroppedConversionCount)",
            "- 实测 fps：\(previewMeasuredFPS)",
            "",
            "## 形象快照记录（最多 10 条，不含图像）",
            "| # | 输出 | 耗时 ms | entities | skeletal | blendShapes | heart | 错误 |",
            "|---:|---:|---:|---:|---:|---:|---|---|",
        ]
        for (index, record) in snapshotRecords.enumerated() {
            lines.append("| \(index + 1) | \(record.outputWidth)×\(record.outputHeight) | \(formatMilliseconds(record.durationMilliseconds)) | \(record.synchronizedEntityCount) | \(record.copiedSkeletalPoseCount) | \(record.copiedBlendShapeCount) | \(record.includedHeartEffect) | \(record.error ?? "—") |")
        }
        lines += [
            "",
            "## 口型统计",
            "- ARKit fps：\(arkitMeasuredFPS)，最近 face count：\(latestARKitFaceCount)",
            "- Vision fps：\(visionMeasuredFPS)，最近 face count：\(latestVisionFaceCount)，max face count：\(maxVisionFaceCount)",
            "- isAnyoneSpeaking：\(isAnyoneSpeaking)",
        ]
        lines += exportMouthSampleLines()
        lines += [
            "",
            "## 人脸丢失统计",
            "- tracked→lost 次数：\(trackedToLostCount)",
            "- 当前是否追踪：\(isFaceCurrentlyTracked)",
            "- 累计丢失时长：\(formatSeconds(accumulatedLostSeconds))",
            "- 最长连续丢失：\(formatSeconds(longestLostSeconds))",
            "- 当前渲染 fps：\(String(format: "%.1f", renderFPS))",
            "- 感知帧率：\(faceTrackingFPS.map(String.init) ?? "—")",
        ]
        lines += exportPhotoAttemptLines()
        return lines.joined(separator: "\n")
    }

    /// 拍照流程指标导出（US2 / US3 / US4，严守 RN-7 零图像数据）。
    private func exportPhotoAttemptLines() -> [String] {
        let attempts = scene.photoFlowCoordinator.recentAttempts
        var lines: [String] = [
            "",
            "## 拍照流程指标（PhotoAttempt，最多 20 条，不含图像）",
            "- 口型监听开关：\(scene.photoFlowCoordinator.isMouthListeningEnabled ? "已开启" : "已关闭")",
            "- 合影版开关：\(scene.photoFlowCoordinator.isCompositeEnabled ? "已开启" : "已关闭")",
        ]
        guard !attempts.isEmpty else {
            lines.append("- 暂无拍照流程记录")
            return lines
        }
        lines += [
            "",
            "| # | outcome | composite | asks | confirm | stops | stopLatency(R7) | ambientIgnored | photoStart | shutter |",
            "|---:|---|---|---:|---:|---:|---|---:|---:|---:|",
        ]
        for (index, attempt) in attempts.enumerated() {
            let outcome = PhotoAttemptMetricsFormatter.outcomeLabel(attempt.outcome)
            let compositeText = compositeLabel(attempt.compositeOK)
            let confirmText = PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.confirmDuration)
            let stopLatencies = PhotoAttemptMetricsFormatter.formatStopLatencies(attempt.stopLatency)
            let photoStartText = PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.photoStart)
            let shutterText = PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.shutterAbs)
            lines.append("| \(index + 1) | \(outcome) | \(compositeText) | \(attempt.asks) | \(confirmText) | \(attempt.countdownStops) | \(stopLatencies) | \(attempt.ambientVoiceIgnored) | \(photoStartText) | \(shutterText) |")
        }
        return lines
    }

    /// 紧凑数值导出：阈值默认值、保留窗口、样本数、speaking 变化与逐帧数值表；不含任何图像数据。
    private func exportMouthSampleLines() -> [String] {
        let arkitParams = SpeakingMotionParams.arkitDefault
        let visionParams = SpeakingMotionParams.visionDefault
        var lines: [String] = [
            "",
            "## 口型数值样本（仅数值，不含图像）",
            "- ARKit SpeakingMotionParams 默认值：window \(arkitParams.window) s，minSamples \(arkitParams.minSamples)，minStdDev \(arkitParams.minStdDev)，minPeakToPeak \(arkitParams.minPeakToPeak)，minDirectionChanges \(arkitParams.minDirectionChanges)，directionEpsilon \(arkitParams.directionEpsilon)",
            "- Vision SpeakingMotionParams 默认值：window \(visionParams.window) s，minSamples \(visionParams.minSamples)，minStdDev \(visionParams.minStdDev)，minPeakToPeak \(visionParams.minPeakToPeak)，minDirectionChanges \(visionParams.minDirectionChanges)，directionEpsilon \(visionParams.directionEpsilon)",
            "- 样本保留窗口：\(Int(mouthSampleRetentionSeconds)) s",
            "- 样本数：ARKit \(mouthSampleARKitCount)，Vision \(mouthSampleVisionCount)",
        ]
        // Vision 样本可能乱序追加，导出统一按时间排序，保证表格单调可解析。
        let sortedSamples = mouthFrameSamples.sorted { $0.timestamp < $1.timestamp }
        let baseTimestamp = sortedSamples.first?.timestamp
        lines.append("- isAnyoneSpeaking 变化（t 为相对首个样本秒数）：")
        if speakingTransitions.isEmpty {
            lines.append("  - 无变化记录")
        } else {
            // Vision 延迟帧会造成到达顺序与时间戳不一致；按 timestamp 排序，同 timestamp 用 sequence 保持因果顺序。
            let sortedTransitions = speakingTransitions.sorted {
                ($0.timestamp, $0.sequence) < ($1.timestamp, $1.sequence)
            }
            for transition in sortedTransitions {
                let t = transition.timestamp - (baseTimestamp ?? transition.timestamp)
                lines.append("  - t \(String(format: "%.3f", t)) → \(transition.isSpeaking)")
            }
        }
        lines += [
            "",
            "| t s | channel | faces |",
            "|---:|---|---|",
        ]
        for sample in sortedSamples {
            let t = sample.timestamp - (baseTimestamp ?? sample.timestamp)
            let faces: String
            if sample.faces.isEmpty {
                faces = "-"
            } else {
                faces = sample.faces
                    .map { "\($0.trackID):\(String(format: "%.4f", $0.openness))" }
                    .joined(separator: ",")
            }
            lines.append("| \(String(format: "%.3f", t)) | \(sample.channel.rawValue) | \(faces) |")
        }
        return lines
    }
}

private func formatMilliseconds(_ value: Double) -> String {
    String(format: "%.1f", value)
}

private func formatSeconds(_ value: TimeInterval) -> String {
    String(format: "%.2f s", value)
}

private func compositeLabel(_ value: Bool?) -> String {
    switch value {
    case true: return "ok"
    case false: return "no"
    case nil: return "—"
    }
}

private func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
    switch state {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

struct PhotoDebugPanel: View {
    let scene: AvatarScene
    @State private var model: PhotoDebugPanelModel
    @State private var generatedExportMarkdown: String?

    init(scene: AvatarScene) {
        self.scene = scene
        _model = State(initialValue: PhotoDebugPanelModel(scene: scene))
    }

    var body: some View {
        List {
            Section("语音拍照流程（US2 / US3 / US4）") {
                LabeledContent("流程活跃", value: scene.photoFlowCoordinator.isPhotoFlowActive ? "是" : "否")
                LabeledContent("口型监听", value: scene.photoFlowCoordinator.isMouthListeningEnabled ? "已开启" : "已关闭")
                LabeledContent("合影版", value: scene.photoFlowCoordinator.isCompositeEnabled ? "已开启" : "已关闭")
                LabeledContent("当前提示", value: scene.photoFlowCoordinator.promptText ?? "—")
                LabeledContent("预览浮窗", value: scene.photoFlowCoordinator.isPreviewVisible ? "显示" : "隐藏")

                HStack(spacing: 8) {
                    Button("<cmd:photo>") {
                        scene.photoFlowCoordinator.simulateCommand(.photo)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)

                    Button("<cmd:photoReady>") {
                        scene.photoFlowCoordinator.simulateCommand(.photoReady)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("<cmd:photoCancel>") {
                        scene.photoFlowCoordinator.simulateCommand(.photoCancel)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                }

                if !scene.photoFlowCoordinator.recentAttempts.isEmpty {
                    DisclosureGroup("PhotoAttempt 指标（\(scene.photoFlowCoordinator.recentAttempts.count)）") {
                        ForEach(scene.photoFlowCoordinator.recentAttempts, id: \.id) { attempt in
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(PhotoAttemptMetricsFormatter.outcomeLabel(attempt.outcome)) · composite \(compositeLabel(attempt.compositeOK)) · asks \(attempt.asks) · stops \(attempt.countdownStops) · ambient \(attempt.ambientVoiceIgnored)")
                                    .font(.caption.monospaced())
                                Text("confirm \(PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.confirmDuration)) · photoStart \(PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.photoStart)) · shutter \(PhotoAttemptMetricsFormatter.formatMilliseconds(attempt.shutterAbs))")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                if !attempt.stopLatency.isEmpty {
                                    Text("stopLatency(R7) \(PhotoAttemptMetricsFormatter.formatStopLatencies(attempt.stopLatency))")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }

            Section("取帧与格式") {
                LabeledContent("captureMethod", value: model.captureMethodText)
                if let current = model.videoFormats.first(where: { $0.isCurrent }) {
                    LabeledContent("当前格式", value: "\(current.width)×\(current.height) @ \(current.framesPerSecond) fps")
                } else {
                    LabeledContent("当前格式", value: "未运行 / 未匹配")
                }
                DisclosureGroup("全部格式（\(model.videoFormats.count)）") {
                    ForEach(Array(model.videoFormats.enumerated()), id: \.offset) { pair in
                        let format = pair.element
                        Text(verbatim: "\(pair.offset): \(format.width)×\(format.height) @ \(format.framesPerSecond) fps · hires \(format.isRecommendedForHighResolutionFrameCapturing) · HDR \(format.isVideoHDRSupported) · current \(format.isCurrent)")
                            .font(.caption.monospaced())
                    }
                }

                Button(model.isCapturing ? "拍照中…" : "测试拍照") {
                    model.runCapture()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isCapturing || !model.hasARKitSource)

                if let image = model.latestPhotoImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 180)
                    Text(model.latestPhotoSummary)
                        .font(.caption.monospaced())
                }
                if let error = model.captureError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if !model.captureRecords.isEmpty {
                    DisclosureGroup("拍照记录（\(model.captureRecords.count)）") {
                        ForEach(model.captureRecords) { record in
                            Text("\(record.method) · \(record.width)×\(record.height) · faces \(record.faceCount) · \(formatMilliseconds(record.durationMilliseconds)) ms\(record.error.map { " · \($0)" } ?? "")")
                                .font(.caption.monospaced())
                        }
                    }
                }
            }

            Section("取景预览") {
                Toggle("启用预览", isOn: Binding(
                    get: { model.isPreviewEnabled },
                    set: { model.setPreviewEnabled($0) }
                ))
                Picker("预览 fps", selection: Binding(
                    get: { model.previewFPS },
                    set: { model.setPreviewFPS($0) }
                )) {
                    Text("5").tag(5.0)
                    Text("10").tag(10.0)
                    Text("15").tag(15.0)
                }
                .pickerStyle(.segmented)

                if let image = model.latestPreviewImage {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 220)
                } else {
                    Text("预览关闭或暂无帧").font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("实测 fps", value: "\(model.previewMeasuredFPS)")
                LabeledContent("输入 / 输出 / 丢弃转换", value: "\(model.previewInputCount) / \(model.previewOutputCount) / \(model.previewDroppedConversionCount)")
            }

            Section("形象快照") {
                Button(model.isSnapshotting ? "快照中…" : "测试形象快照") {
                    model.runSnapshot()
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.isSnapshotting)

                if let image = model.latestSnapshotImage {
                    CheckerboardBackground()
                        .frame(height: 180)
                        .overlay {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .scaledToFit()
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Text(model.latestSnapshotSummary)
                        .font(.caption.monospaced())
                }
                if let error = model.snapshotError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                if !model.snapshotRecords.isEmpty {
                    DisclosureGroup("快照记录（\(model.snapshotRecords.count)）") {
                        ForEach(model.snapshotRecords) { record in
                            Text(verbatim: "\(record.outputWidth)×\(record.outputHeight) · \(formatMilliseconds(record.durationMilliseconds)) ms · entities \(record.synchronizedEntityCount) · skel \(record.copiedSkeletalPoseCount) · blend \(record.copiedBlendShapeCount) · heart \(record.includedHeartEffect)\(record.error.map { " · \($0)" } ?? "")")
                                .font(.caption.monospaced())
                        }
                    }
                }
            }

            Section("口型检测") {
                Toggle("启用口型检测（手势检测临时降为 0）", isOn: Binding(
                    get: { model.isMouthEnabled },
                    set: { model.setMouthEnabled($0) }
                ))
                MouthOpennessChart(
                    arkitPoints: model.arkitMouthPoints,
                    visionPoints: model.visionMouthPoints
                )
                .frame(height: 110)
                LabeledContent("ARKit fps / faces", value: "\(model.arkitMeasuredFPS) / \(model.latestARKitFaceCount)")
                LabeledContent("Vision fps / faces / max", value: "\(model.visionMeasuredFPS) / \(model.latestVisionFaceCount) / \(model.maxVisionFaceCount)")
                LabeledContent("isAnyoneSpeaking", value: model.isAnyoneSpeaking ? "true" : "false")
                LabeledContent("数值样本 ARKit / Vision", value: "\(model.mouthSampleARKitCount) / \(model.mouthSampleVisionCount)")
                Button("清除口型样本") {
                    model.clearMouthSamples()
                }
                .disabled(model.mouthSampleARKitCount == 0 && model.mouthSampleVisionCount == 0 && !model.isAnyoneSpeaking)
            }

            Section("人脸追踪与负载") {
                LabeledContent("当前追踪", value: model.isFaceCurrentlyTracked ? "是" : "否")
                LabeledContent("tracked→lost", value: "\(model.trackedToLostCount)")
                LabeledContent("累计丢失 / 最长", value: "\(formatSeconds(model.accumulatedLostSeconds)) / \(formatSeconds(model.longestLostSeconds))")
                LabeledContent("渲染 fps", value: String(format: "%.1f", model.renderFPS))
                LabeledContent("热状态", value: thermalLabel(model.thermalState))
                LabeledContent("感知帧率", value: model.faceTrackingFPS.map { "\($0) fps" } ?? "—")
                Text("CPU 占用请按 quickstart 使用 Xcode gauge 人工记录。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("导出") {
                Button("生成导出 Markdown") {
                    generatedExportMarkdown = model.exportMarkdown()
                }
                if let generatedExportMarkdown {
                    ShareLink(item: generatedExportMarkdown) {
                        Label("分享已生成导出（不含图像）", systemImage: "square.and.arrow.up")
                    }
                }
                Text("生成后再分享，避免实时构建大文本；重新采样后需重新生成。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("拍照技术探针")
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }
}

private struct MouthOpennessChart: View {
    let arkitPoints: [MouthCurvePoint]
    let visionPoints: [MouthCurvePoint]

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            context.fill(Path(rect), with: .color(Color.primary.opacity(0.05)))
            let end = max(
                Date().timeIntervalSinceReferenceDate,
                max(arkitPoints.map(\.timestamp).max() ?? 0, visionPoints.map(\.timestamp).max() ?? 0)
            )
            context.stroke(seriesPath(points: arkitPoints, end: end, in: rect), with: .color(.blue), lineWidth: 2)
            context.stroke(seriesPath(points: visionPoints, end: end, in: rect), with: .color(.orange), lineWidth: 2)
        }
        .overlay(alignment: .topLeading) {
            Text("蓝 ARKit · 橙 Vision · 最近 3 s")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .padding(4)
        }
    }

    private func seriesPath(points: [MouthCurvePoint], end: TimeInterval, in rect: CGRect) -> Path {
        let start = end - 3
        let visible = points.filter { $0.timestamp >= start && $0.timestamp <= end }
        guard !visible.isEmpty else { return Path() }
        func position(for point: MouthCurvePoint) -> CGPoint {
            let x = rect.minX + CGFloat((point.timestamp - start) / 3) * rect.width
            let y = rect.maxY - CGFloat(min(max(point.openness, 0), 1)) * rect.height
            return CGPoint(x: x, y: y)
        }
        if visible.count == 1, let first = visible.first {
            let center = position(for: first)
            return Path(ellipseIn: CGRect(x: center.x - 2, y: center.y - 2, width: 4, height: 4))
        }
        var path = Path()
        for (index, point) in visible.enumerated() {
            let position = position(for: point)
            if index == 0 {
                path.move(to: position)
            } else {
                path.addLine(to: position)
            }
        }
        return path
    }
}

private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let tile: CGFloat = 10
            let columns = Int(ceil(size.width / tile))
            let rows = Int(ceil(size.height / tile))
            for row in 0..<rows {
                for column in 0..<columns {
                    let rect = CGRect(x: CGFloat(column) * tile, y: CGFloat(row) * tile, width: tile, height: tile)
                    let light = (row + column).isMultiple(of: 2)
                    context.fill(Path(rect), with: .color(light ? Color.white : Color.gray.opacity(0.35)))
                }
            }
        }
    }
}
