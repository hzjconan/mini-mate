import AVFoundation
import Foundation
import MMAudio
import MMCore
import MMPhoto

/// 快门音效适配器（AF-4 / CV-1）。
/// 从 Bundle 加载 `shutter.caf` 并解码为 24 kHz 单声道 PCM16，经共享 `AudioIO` 以 `interruptible: false` 播放。
actor AudioFeedbackAdapter: PhotoAudioFeedback {
    private static let targetSampleRate = 24_000

    private let audioIOProvider: @Sendable () async -> (any AudioIO)?
    private var cachedShutterChunk: AudioChunk?
    private var didAttemptLoad = false

    init(audioIOProvider: @escaping @Sendable () async -> (any AudioIO)?) {
        self.audioIOProvider = audioIOProvider
    }

    func playShutter() async {
        guard let audioIO = await audioIOProvider() else { return }
        if !didAttemptLoad {
            didAttemptLoad = true
            cachedShutterChunk = Self.loadBundledShutterChunk()
        }
        guard let chunk = cachedShutterChunk else { return }
        let turnID = UUID()
        await audioIO.enqueue(chunk, turnID: turnID, interruptible: false)
        _ = await audioIO.waitForTurnPlaybackResult(turnID)
    }

    private static func loadBundledShutterChunk() -> AudioChunk? {
        guard let url = Bundle.main.url(forResource: "shutter", withExtension: "caf"),
              let file = try? AVAudioFile(forReading: url)
        else {
            return nil
        }

        let sourceFormat = file.processingFormat
        let sourceFrameCount = AVAudioFrameCount(file.length)
        guard sourceFrameCount > 0,
              let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceFrameCount)
        else {
            return nil
        }
        do {
            try file.read(into: sourceBuffer)
        } catch {
            return nil
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Double(targetSampleRate),
            channels: 1,
            interleaved: false
        ),
        let converter = AVAudioConverter(from: sourceFormat, to: targetFormat)
        else {
            return nil
        }

        let ratio = Double(targetSampleRate) / max(1.0, sourceFormat.sampleRate)
        let targetCapacity = AVAudioFrameCount(ceil(Double(sourceBuffer.frameLength) * ratio)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: targetCapacity) else {
            return nil
        }

        var didProvideInput = false
        var conversionError: NSError?
        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            if didProvideInput {
                outStatus.pointee = .endOfStream
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return sourceBuffer
        }

        guard status != .error,
              conversionError == nil,
              outputBuffer.frameLength > 0,
              let channelData = outputBuffer.int16ChannelData
        else {
            return nil
        }

        let count = Int(outputBuffer.frameLength)
        let samples = Array(UnsafeBufferPointer(start: channelData[0], count: count))
        return AudioChunk(samples: samples, sampleRate: targetSampleRate, hostTime: 0)
    }
}
