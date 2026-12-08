import Foundation
import Testing
import MMPerception

struct FaceTrackingR2ProbeTests {
    private func makeFormat(
        id: Int,
        fps: Int,
        width: Int = 1280,
        height: Int = 720,
        deviceType: String = "AVCaptureDeviceTypeBuiltInTrueDepthCamera",
        hdr: Bool = false,
        highRes: Bool = false,
        isDefault: Bool = false
    ) -> FaceTrackingVideoFormatInfo {
        FaceTrackingVideoFormatInfo(
            id: id,
            framesPerSecond: fps,
            width: width,
            height: height,
            captureDeviceType: deviceType,
            isVideoHDRSupported: hdr,
            isRecommendedForHighResolutionFrameCapturing: highRes,
            isDefault: isDefault
        )
    }

    @Test func selectDefaultAndReducedFormatMatchesDeviceHDRAndClosestResolution() {
        let formats = [
            makeFormat(id: 0, fps: 60, width: 1280, height: 720, deviceType: "TrueDepth", hdr: true, isDefault: true),
            // 不同设备类型但分辨率相同：应排在设备一致之后
            makeFormat(id: 1, fps: 30, width: 1280, height: 720, deviceType: "WideAngle", hdr: true),
            // 设备一致但 HDR 不一致
            makeFormat(id: 2, fps: 30, width: 1280, height: 720, deviceType: "TrueDepth", hdr: false),
            // 设备一致、HDR 一致，分辨率差距较大 (1920x1080 -> area 2_073_600, diff 1_152_000)
            makeFormat(id: 3, fps: 30, width: 1920, height: 1080, deviceType: "TrueDepth", hdr: true),
            // 设备一致、HDR 一致，分辨率最接近 (1280x720 -> diff 0)
            makeFormat(id: 4, fps: 30, width: 1280, height: 720, deviceType: "TrueDepth", hdr: true),
            // 同条件 tie-breaker：id 更大应排在 id 4 之后
            makeFormat(id: 5, fps: 30, width: 1280, height: 720, deviceType: "TrueDepth", hdr: true),
        ]

        let defaultFormat = FaceTrackingVideoFormatSelector.selectDefaultFormat(from: formats)
        #expect(defaultFormat?.id == 0)

        let reduced = FaceTrackingVideoFormatSelector.selectReducedFormat(from: formats, targetFPS: 30)
        #expect(reduced?.id == 4)
        #expect(reduced?.pixelArea == 1280 * 720)
    }

    @Test func selectDefaultFormatFallsBackToFirstWhenNoneMarkedDefault() {
        let formats = [
            makeFormat(id: 10, fps: 60, isDefault: false),
            makeFormat(id: 11, fps: 30, isDefault: false),
        ]
        #expect(FaceTrackingVideoFormatSelector.selectDefaultFormat(from: formats)?.id == 10)
        #expect(FaceTrackingVideoFormatSelector.selectDefaultFormat(from: []) == nil)
    }

    @Test func selectReducedFormatReturnsNilAndReportFailsGateWhenNo30FPSExists() {
        #expect(FaceTrackingVideoFormatSelector.selectReducedFormat(from: []) == nil)

        let only60 = [
            makeFormat(id: 0, fps: 60, isDefault: true),
            makeFormat(id: 1, fps: 60, width: 1920, height: 1080),
        ]
        #expect(FaceTrackingVideoFormatSelector.selectReducedFormat(from: only60) == nil)

        let report = FaceTrackingSwitchBenchmarkReport.evaluate(
            supportedFormats: only60,
            samples: []
        )
        #expect(report.reducedFormat == nil)
        #expect(report.gatePassed == false)
        #expect(report.gateFailureReasons.contains("未发现 30 fps 支持格式"))
    }

    @Test func windowTrackerDetectsRealStallPastSlippedOldFrameAndMeasuresSteadyFPS() {
        var tracker = FaceTrackingSwitchWindowTracker()
        // 切前最后一帧 tracked 在 t = 10.000
        tracker.observeFrame(at: 10.000, isFaceTracked: true)
        #expect(tracker.lastTrackedUptime == 10.000)
        #expect(tracker.isWindowActive == false)

        // t = 10.010 发起切换 (60 -> 30)
        tracker.beginSwitch(index: 1, fromFPS: 60, toFPS: 30, at: 10.010)
        #expect(tracker.isWindowActive == true)

        // 切换后 15 ms 旧流滑过 1 帧 tracked (t = 10.025, gap = 25 ms)
        tracker.observeFrame(at: 10.025, isFaceTracked: true)

        // 中间硬件停顿 280 ms，期间出现 2 帧 untracked
        tracker.observeFrame(at: 10.120, isFaceTracked: false)
        tracker.observeFrame(at: 10.220, isFaceTracked: false)

        // t = 10.305 恢复 tracked (gap = 10.305 - 10.025 = 0.280 s)
        tracker.observeFrame(at: 10.305, isFaceTracked: true)

        // 随后以精确 30 fps (1/30 s) 持续至 t = 11.505
        let dt = 1.0 / 30.0
        var t = 10.305 + dt
        while t <= 11.505 + 1e-9 {
            tracker.observeFrame(at: t, isFaceTracked: true)
            t += dt
        }

        let sample = tracker.finishSwitch(at: 11.510, sawStateMachineLeave: false)
        #expect(tracker.isWindowActive == false)
        #expect(sample != nil)
        guard let sample else { return }

        #expect(sample.id == 1)
        #expect(sample.fromFPS == 60)
        #expect(sample.toFPS == 30)
        #expect(abs(sample.maxTrackedGapSeconds - 0.280) < 1e-6)
        #expect(sample.untrackedFrameCount == 2)
        #expect(sample.timedOut == false)
        #expect(sample.sawSessionInterruption == false)
        #expect(sample.sawStateMachineLeave == false)
        #expect(sample.measuredPostSwitchFPS != nil)
        if let fps = sample.measuredPostSwitchFPS {
            #expect(fps >= 29.5 && fps <= 30.5)
        }
    }

    @Test func windowTrackerFlagsTrailingSilenceTimeoutAfterSlippedOldFrame() {
        var tracker = FaceTrackingSwitchWindowTracker()
        tracker.observeFrame(at: 20.000, isFaceTracked: true)
        tracker.beginSwitch(index: 2, fromFPS: 60, toFPS: 30, at: 20.010)
        // 仅滑过 1 帧旧流，之后全程静默 1.5 s
        tracker.observeFrame(at: 20.020, isFaceTracked: true)

        let sample = tracker.finishSwitch(at: 21.510, sawStateMachineLeave: true)
        #expect(sample != nil)
        guard let sample else { return }

        #expect(sample.timedOut == true)
        #expect(sample.maxTrackedGapSeconds >= 1.48)
        #expect(sample.measuredPostSwitchFPS == nil)
        #expect(sample.sawStateMachineLeave == true)
    }

    @Test func windowTrackerIgnoresBackwardAndNonFiniteTimestampsAndHandlesInactiveFinish() {
        var tracker = FaceTrackingSwitchWindowTracker()
        #expect(tracker.finishSwitch(at: 1.0) == nil)

        tracker.observeFrame(at: 5.0, isFaceTracked: true)
        tracker.observeFrame(at: .nan, isFaceTracked: true)
        tracker.observeFrame(at: .infinity, isFaceTracked: true)
        tracker.observeFrame(at: -.infinity, isFaceTracked: true)
        tracker.observeFrame(at: 4.5, isFaceTracked: true)
        #expect(tracker.lastTrackedUptime == 5.0)

        tracker.beginSwitch(index: 1, fromFPS: 60, toFPS: 30, at: 5.01)
        tracker.observeFrame(at: 5.10, isFaceTracked: true)
        tracker.observeFrame(at: .nan, isFaceTracked: false)
        tracker.observeFrame(at: .infinity, isFaceTracked: false)
        tracker.observeFrame(at: 4.90, isFaceTracked: false)
        tracker.observeFrame(at: 5.10 - 0.05, isFaceTracked: true)
        tracker.observeSessionInterruption()
        // 补足后半段帧避免超时
        tracker.observeFrame(at: 6.00, isFaceTracked: true)
        tracker.observeFrame(at: 6.10, isFaceTracked: true)

        let sample = tracker.finishSwitch(at: 6.51)
        #expect(sample != nil)
        guard let sample else { return }

        #expect(sample.untrackedFrameCount == 0)
        #expect(sample.sawSessionInterruption == true)
        #expect(abs(sample.maxTrackedGapSeconds - 0.90) < 1e-6)
        #expect(tracker.lastTrackedUptime == 6.10)
        #expect(tracker.finishSwitch(at: 6.60) == nil)
    }

    @Test func evaluatePassesGateAndComputesExactNearestRankPercentilesAndAverages() {
        let formats = [
            makeFormat(id: 0, fps: 60, isDefault: true),
            makeFormat(id: 1, fps: 30),
        ]

        // 20 个样本，gap 从 0.050s 到 0.240s（步长 0.010s）
        // 排序后第 10 个 (⌈0.5*20⌉=10) 为 0.140s；第 18 个 (⌈0.9*20⌉=18) 为 0.220s；max = 0.240s
        var samples: [FaceTrackingSwitchSample] = []
        for i in 1...20 {
            let toReduced = (i % 2 == 1)
            let gap = 0.040 + Double(i) * 0.010
            samples.append(
                FaceTrackingSwitchSample(
                    id: i,
                    fromFPS: toReduced ? 60 : 30,
                    toFPS: toReduced ? 30 : 60,
                    maxTrackedGapSeconds: gap,
                    untrackedFrameCount: i % 3 == 0 ? 1 : 0,
                    postSwitchFrameCount: toReduced ? 45 : 90,
                    measuredPostSwitchFPS: toReduced ? 30.0 : 60.0,
                    timedOut: false,
                    sawSessionInterruption: false,
                    sawStateMachineLeave: false
                )
            )
        }

        let report = FaceTrackingSwitchBenchmarkReport.evaluate(
            supportedFormats: formats,
            samples: samples
        )

        #expect(report.gatePassed == true)
        #expect(report.gateFailureReasons.isEmpty)
        #expect(report.p50InterruptionSeconds != nil)
        #expect(report.p90InterruptionSeconds != nil)
        #expect(report.maxInterruptionSeconds != nil)
        #expect(abs((report.p50InterruptionSeconds ?? -1) - 0.140) < 1e-9)
        #expect(abs((report.p90InterruptionSeconds ?? -1) - 0.220) < 1e-9)
        #expect(abs((report.maxInterruptionSeconds ?? -1) - 0.240) < 1e-9)
        #expect(report.timedOutCount == 0)
        #expect(report.totalUntrackedFrameCount == 6)
        #expect(report.sessionInterruptionCount == 0)
        #expect(report.stateMachineLeaveCount == 0)
        #expect(abs((report.avgMeasuredFPSReduced ?? -1) - 30.0) < 1e-9)
        #expect(abs((report.avgMeasuredFPSDefault ?? -1) - 60.0) < 1e-9)
    }

    @Test func evaluateFailsGateOnGapExceededSessionInterruptionTimeoutOrInsufficientSamples() {
        let formats = [
            makeFormat(id: 0, fps: 60, isDefault: true),
            makeFormat(id: 1, fps: 30),
        ]

        func makePassingSamples(count: Int) -> [FaceTrackingSwitchSample] {
            (1...count).map { i in
                FaceTrackingSwitchSample(
                    id: i,
                    fromFPS: i % 2 == 1 ? 60 : 30,
                    toFPS: i % 2 == 1 ? 30 : 60,
                    maxTrackedGapSeconds: 0.120,
                    untrackedFrameCount: 0,
                    postSwitchFrameCount: 45,
                    measuredPostSwitchFPS: i % 2 == 1 ? 30.0 : 60.0,
                    timedOut: false,
                    sawSessionInterruption: false,
                    sawStateMachineLeave: false
                )
            }
        }

        // 1. 第 19 次中断 520 ms 超门禁
        var overGap = makePassingSamples(count: 20)
        overGap[18] = FaceTrackingSwitchSample(
            id: 19,
            fromFPS: 60,
            toFPS: 30,
            maxTrackedGapSeconds: 0.520,
            untrackedFrameCount: 3,
            postSwitchFrameCount: 30,
            measuredPostSwitchFPS: 30.0,
            timedOut: false,
            sawSessionInterruption: false,
            sawStateMachineLeave: false
        )
        let overGapReport = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: formats, samples: overGap)
        #expect(overGapReport.gatePassed == false)
        #expect(overGapReport.gateFailureReasons.contains("最大追踪中断 520.0 ms 超过 500 ms 门禁"))

        // 2. 触发 1 次 ARSession 中断
        var interrupted = makePassingSamples(count: 20)
        interrupted[5] = FaceTrackingSwitchSample(
            id: 6,
            fromFPS: 30,
            toFPS: 60,
            maxTrackedGapSeconds: 0.200,
            untrackedFrameCount: 0,
            postSwitchFrameCount: 60,
            measuredPostSwitchFPS: 60.0,
            timedOut: false,
            sawSessionInterruption: true,
            sawStateMachineLeave: false
        )
        let interruptedReport = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: formats, samples: interrupted)
        #expect(interruptedReport.gatePassed == false)
        #expect(interruptedReport.gateFailureReasons.contains("切换触发了 1 次 ARSession 中断"))

        // 3. 1 次超时
        var timedOut = makePassingSamples(count: 20)
        timedOut[0] = FaceTrackingSwitchSample(
            id: 1,
            fromFPS: 60,
            toFPS: 30,
            maxTrackedGapSeconds: 0.450,
            untrackedFrameCount: 0,
            postSwitchFrameCount: 0,
            measuredPostSwitchFPS: nil,
            timedOut: true,
            sawSessionInterruption: false,
            sawStateMachineLeave: false
        )
        let timedOutReport = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: formats, samples: timedOut)
        #expect(timedOutReport.gatePassed == false)
        #expect(timedOutReport.gateFailureReasons.contains("存在 1 次切换追踪超时未恢复"))

        // 4. 样本不足 (19/20)
        let insufficient = makePassingSamples(count: 19)
        let insufficientReport = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: formats, samples: insufficient)
        #expect(insufficientReport.gatePassed == false)
        #expect(insufficientReport.gateFailureReasons.contains("有效切换样本不足（19/20）"))
    }

    @Test func summaryMarkdownContainsFormatsVerdictPercentilesAndTrackSection() {
        let formats = [
            makeFormat(id: 0, fps: 60, width: 1280, height: 720, deviceType: "TrueDepth", hdr: true, isDefault: true),
            makeFormat(id: 1, fps: 30, width: 1280, height: 720, deviceType: "TrueDepth", hdr: true),
        ]
        let samples = (1...20).map { i in
            FaceTrackingSwitchSample(
                id: i,
                fromFPS: i % 2 == 1 ? 60 : 30,
                toFPS: i % 2 == 1 ? 30 : 60,
                maxTrackedGapSeconds: 0.150,
                untrackedFrameCount: 0,
                postSwitchFrameCount: 45,
                measuredPostSwitchFPS: i % 2 == 1 ? 30.0 : 60.0,
                timedOut: false,
                sawSessionInterruption: false,
                sawStateMachineLeave: false
            )
        }
        let report = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: formats, samples: samples)
        let markdown = report.summaryMarkdown(
            trackLatencyCount: 25,
            trackP50Seconds: 0.042,
            trackP90Seconds: 0.068
        )

        #expect(markdown.contains("1280x720"))
        #expect(markdown.contains("60 fps"))
        #expect(markdown.contains("30 fps"))
        #expect(markdown.contains("通过"))
        #expect(markdown.contains("150.0 ms"))
        #expect(markdown.contains("M_track"))
        #expect(markdown.contains("25"))
        #expect(markdown.contains("42.0 ms"))
        #expect(markdown.contains("68.0 ms"))

        let failedReport = FaceTrackingSwitchBenchmarkReport.evaluate(supportedFormats: [formats[0]], samples: [])
        let failedMarkdown = failedReport.summaryMarkdown()
        #expect(failedMarkdown.contains("未通过"))
        #expect(failedMarkdown.contains("未发现 30 fps 支持格式"))
    }
}
