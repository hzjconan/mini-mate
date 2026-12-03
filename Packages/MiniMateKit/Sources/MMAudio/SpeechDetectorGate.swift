import AVFoundation
import CoreMedia
import Foundation
import Speech
import os
import MMCore

/// 基于 iOS/macOS 26 `SpeechDetector` + `SpeechAnalyzer` 的人声闸门实现（T032 / V3）。
/// 复用 `VoiceGateStateMachine`；在 `.raised`/`.playback` 档位叠加 +6 dB 能量门槛；
/// 实测 macOS/iOS 26–27 `Speech.framework` 不支持纯 `SpeechDetector`-only worker（调用 `prepareToAnalyze` 会触发系统库 `SIGTRAP`），
/// 因此当前默认阻断纯 `SpeechDetector` worker 启动，安全保持 `EnergyVoiceGate` 降级路径并如实暴露不可用原因。
public final class SpeechDetectorGate: VoiceActivityGate, @unchecked Sendable {
    public static let standaloneUnavailableReason =
        "系统 SpeechDetector 不支持独立运行（需搭配端侧 Transcriber），已安全回退 Energy"

    private struct State {
        var machine: VoiceGateStateMachine
        var analyzerHealthy = false
        var analyzerStarted = false
        var analyzerStartInFlight = false
        var hasDetectionResult = false
        var latestSpeechDetected = false
        var unavailableReason: String?
        var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
        var resultTask: Task<Void, Never>?
        var analyzer: SpeechAnalyzer?
        var targetFormat: AVAudioFormat?
        var generation: UInt64 = 0
    }

    private let enableSystemAnalyzer: Bool
    private let sensitivity: SpeechDetector.SensitivityLevel
    private let state: OSAllocatedUnfairLock<State>

    public init(
        params: VoiceGateParams = VoiceGateParams(),
        sensitivity: SpeechDetector.SensitivityLevel = .medium,
        enableSystemAnalyzer: Bool = true
    ) {
        self.enableSystemAnalyzer = enableSystemAnalyzer
        self.sensitivity = sensitivity
        self.state = OSAllocatedUnfairLock(initialState: State(machine: VoiceGateStateMachine(params: params)))
    }

    /// 当前是否正使用系统 `SpeechDetector` 结果（`false` 表示处于待命/已降级能量模式）。
    public var isAnalyzerActive: Bool {
        state.withLock { $0.analyzerHealthy && $0.analyzerStarted }
    }

    /// 系统检测器不可用或降级原因（仅当已降级/受限时非空）。
    public var unavailableReason: String? {
        state.withLock { $0.unavailableReason }
    }

    public var params: VoiceGateParams {
        get { state.withLock { $0.machine.params } }
        set { state.withLock { $0.machine.params = newValue } }
    }

    public func start() async {
        guard enableSystemAnalyzer else { return }

        // 实测 macOS/iOS 26–27 `Speech.framework` 中：
        // 1) `SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [detector])` 返回无效的 `0 ch, 0 Hz`；
        // 2) `SpeechAnalyzer(modules: [detector]).prepareToAnalyze(in:)` 内部直接触发不可捕获的
        //    `Fatal error: Cannot create SpeechDetector-only worker; use with a transcriber module` (SIGTRAP)。
        // 在接入端侧 Transcriber 模块前，显式阻断纯 SpeechDetector-only worker 启动并安全保持 Energy 回退。
        state.withLock { s in
            s.generation &+= 1
            s.analyzerHealthy = false
            s.analyzerStarted = false
            s.analyzerStartInFlight = false
            s.hasDetectionResult = false
            s.latestSpeechDetected = false
            s.inputContinuation = nil
            s.resultTask = nil
            s.analyzer = nil
            s.targetFormat = nil
            s.unavailableReason = Self.standaloneUnavailableReason
        }
    }

    public func stop() async {
        let resources = state.withLock { s -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            Task<Void, Never>?,
            SpeechAnalyzer?
        ) in
            s.generation &+= 1
            let continuation = s.inputContinuation
            let task = s.resultTask
            let analyzer = s.analyzer
            s.inputContinuation = nil
            s.resultTask = nil
            s.analyzer = nil
            s.targetFormat = nil
            s.analyzerHealthy = false
            s.analyzerStarted = false
            s.analyzerStartInFlight = false
            s.hasDetectionResult = false
            s.latestSpeechDetected = false
            return (continuation, task, analyzer)
        }

        resources.0?.finish()
        resources.1?.cancel()
        if let analyzer = resources.2 {
            await analyzer.cancelAndFinishNow()
        }
    }

    public func process(_ chunk: AudioChunk, threshold: GateThreshold) -> GateDecision {
        let measurement = EnergyVoiceGate.measureSignal(chunk)

        let snapshot = state.withLock { s -> (
            healthyAndStarted: Bool,
            hasResult: Bool,
            latest: Bool,
            continuation: AsyncStream<AnalyzerInput>.Continuation?,
            targetFormat: AVAudioFormat?,
            machine: VoiceGateStateMachine
        ) in
            (
                s.analyzerHealthy && s.analyzerStarted,
                s.hasDetectionResult,
                s.latestSpeechDetected,
                s.inputContinuation,
                s.targetFormat,
                s.machine
            )
        }

        if snapshot.healthyAndStarted,
           let continuation = snapshot.continuation,
           let targetFormat = snapshot.targetFormat,
           let buffer = Self.makePCMBuffer(from: chunk, targetFormat: targetFormat)
        {
            continuation.yield(AnalyzerInput(buffer: buffer))
        }

        let isVoice: Bool
        if snapshot.healthyAndStarted && snapshot.hasResult {
            switch threshold {
            case .normal:
                isVoice = snapshot.latest
            case .raised, .playback:
                isVoice = snapshot.latest
                    && measurement.dbfs >= snapshot.machine.params.effectiveThresholdDB(for: threshold)
            }
        } else {
            isVoice = measurement.dbfs >= snapshot.machine.params.effectiveThresholdDB(for: threshold)
                && measurement.zcrFrequencyHz >= snapshot.machine.params.minZCRFrequencyHz
                && measurement.zcrFrequencyHz <= snapshot.machine.params.maxZCRFrequencyHz
        }

        return state.withLock { s in
            s.machine.step(chunk: chunk, isVoice: isVoice)
        }
    }

    public func reset() {
        state.withLock { s in
            s.machine.reset()
            s.latestSpeechDetected = false
            s.hasDetectionResult = false
        }
    }

    public func forceOpen() {
        state.withLock { s in
            s.machine.forceOpen()
        }
    }

    /// 纯逻辑可测入口：允许测试直接注入模拟检测器布尔值，验证组合门槛与降级逻辑。
    internal func injectDetectionResult(_ speechDetected: Bool, isHealthy: Bool) {
        state.withLock { s in
            s.latestSpeechDetected = speechDetected
            s.hasDetectionResult = isHealthy
            s.analyzerHealthy = isHealthy
            s.analyzerStarted = isHealthy
            if isHealthy {
                s.unavailableReason = nil
            } else {
                s.hasDetectionResult = false
            }
        }
    }

    /// 校验候选音频格式是否有效（`sampleRate > 0`、`channelCount > 0` 且为 Float32/Int16）；
    /// 若为交错格式（如 `SFSpeechAudioBufferRecognitionRequest.nativeAudioFormat` 的 16 kHz Int16 interleaved），
    /// 转为同采样率同声道的非交错格式以匹配 `makePCMBuffer`；无效时回退到 16 kHz 单声道非交错 Float32 PCM。
    internal static func resolveValidAudioFormat(_ preferred: AVAudioFormat?) -> AVAudioFormat? {
        if let preferred,
           preferred.sampleRate.isFinite,
           preferred.sampleRate > 0,
           preferred.channelCount > 0,
           preferred.commonFormat == .pcmFormatFloat32 || preferred.commonFormat == .pcmFormatInt16
        {
            if !preferred.isInterleaved {
                return preferred
            }
            if let deinterleaved = AVAudioFormat(
                commonFormat: preferred.commonFormat,
                sampleRate: preferred.sampleRate,
                channels: preferred.channelCount,
                interleaved: false
            ) {
                return deinterleaved
            }
        }
        return AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16_000,
            channels: 1,
            interleaved: false
        )
    }

    /// 将 Int16 单声道块转换为匹配 `targetFormat` 的 PCM 缓冲；使用线性重采样保持本地零依赖。
    internal static func makePCMBuffer(from chunk: AudioChunk, targetFormat: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard !chunk.samples.isEmpty,
              chunk.sampleRate > 0,
              targetFormat.sampleRate.isFinite,
              targetFormat.sampleRate > 0,
              targetFormat.channelCount > 0
        else { return nil }

        let targetSampleRate = targetFormat.sampleRate
        let sourceRate = Double(chunk.sampleRate)
        let targetCount: Int
        if abs(sourceRate - targetSampleRate) < 0.5 {
            targetCount = chunk.samples.count
        } else {
            targetCount = max(1, Int((Double(chunk.samples.count) * targetSampleRate / sourceRate).rounded()))
        }

        guard let buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: AVAudioFrameCount(targetCount)) else {
            return nil
        }

        let channels = Int(targetFormat.channelCount)
        let ratio = targetCount > 1 ? Double(chunk.samples.count - 1) / Double(targetCount - 1) : 0.0
        let needsResample = abs(sourceRate - targetSampleRate) >= 0.5 && chunk.samples.count > 1 && targetCount > 1

        func resampledNormalized(_ index: Int) -> Double {
            if !needsResample {
                let sourceIndex = min(index, chunk.samples.count - 1)
                return Double(chunk.samples[sourceIndex]) / 32768.0
            }
            let sourcePosition = Double(index) * ratio
            let left = min(Int(sourcePosition), chunk.samples.count - 1)
            let right = min(left + 1, chunk.samples.count - 1)
            let fraction = sourcePosition - Double(left)
            let lhs = Double(chunk.samples[left]) / 32768.0
            let rhs = Double(chunk.samples[right]) / 32768.0
            return lhs + (rhs - lhs) * fraction
        }

        switch targetFormat.commonFormat {
        case .pcmFormatFloat32:
            guard !targetFormat.isInterleaved, let channelData = buffer.floatChannelData else { return nil }
            buffer.frameLength = AVAudioFrameCount(targetCount)
            for index in 0..<targetCount {
                let value = Float(resampledNormalized(index))
                for ch in 0..<channels {
                    channelData[ch][index] = value
                }
            }
            return buffer

        case .pcmFormatInt16:
            guard !targetFormat.isInterleaved, let channelData = buffer.int16ChannelData else { return nil }
            buffer.frameLength = AVAudioFrameCount(targetCount)
            for index in 0..<targetCount {
                let scaled = (resampledNormalized(index) * 32768.0).rounded()
                let clamped = Int16(max(Double(Int16.min), min(Double(Int16.max), scaled)))
                for ch in 0..<channels {
                    channelData[ch][index] = clamped
                }
            }
            return buffer

        default:
            return nil
        }
    }

    deinit {
        let resources = state.withLock { s -> (
            AsyncStream<AnalyzerInput>.Continuation?,
            Task<Void, Never>?,
            SpeechAnalyzer?
        ) in
            let continuation = s.inputContinuation
            let task = s.resultTask
            let analyzer = s.analyzer
            s.inputContinuation = nil
            s.resultTask = nil
            s.analyzer = nil
            return (continuation, task, analyzer)
        }
        resources.0?.finish()
        resources.1?.cancel()
        if let analyzer = resources.2 {
            Task { await analyzer.cancelAndFinishNow() }
        }
    }
}
