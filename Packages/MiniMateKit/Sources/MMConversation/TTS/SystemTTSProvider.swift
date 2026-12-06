import AVFoundation
import Foundation
import MMAudio
import MMCore
import os

public final class SystemTTSProvider: TTSProvider {
    public let outputFormat = AudioFormatDescription(sampleRate: 24_000)

    private let generation = OSAllocatedUnfairLock(initialState: UInt64(0))
    private let synthesizers = Synthesizers()

    public init() {}

    public func synthesize(_ sentence: String, emotion: EmotionTag) -> AsyncThrowingStream<AudioChunk, Error> {
        let output = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let id = UUID()
        let attempt = generation.withLock { $0 }
        let start = Task { @MainActor [self] in
            guard !Task.isCancelled, generation.withLock({ $0 }) == attempt else {
                output.continuation.finish(throwing: TTSError.cancelled)
                return
            }
            synthesizers.begin(id: id, generation: attempt, sentence: sentence,
                               sampleRate: outputFormat.sampleRate, output: output.continuation)
        }
        output.continuation.onTermination = { [synthesizers] termination in
            start.cancel()
            let cancelled = switch termination {
            case .cancelled: true
            case .finished(let error): error != nil
            @unknown default: true
            }
            Task { @MainActor in synthesizers.finish(id, stopping: cancelled) }
        }
        return output.stream
    }

    public func cancelAll() async {
        let cutoff = generation.withLock { generation in
            generation &+= 1
            return generation
        }
        await synthesizers.cancel(before: cutoff)
    }

    @MainActor
    private final class Synthesizers {
        private struct Operation {
            let generation: UInt64
            let synthesizer: AVSpeechSynthesizer
            let output: AsyncThrowingStream<AudioChunk, Error>.Continuation
            let timeout: Task<Void, Never>
        }

        private var active: [UUID: Operation] = [:]

        nonisolated init() {}

        func begin(
            id: UUID, generation: UInt64, sentence: String, sampleRate: Int,
            output: AsyncThrowingStream<AudioChunk, Error>.Continuation
        ) {
            guard !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                output.finish()
                return
            }
            guard let voice = AVSpeechSynthesisVoice(language: "zh-CN"),
                  let converter = try? PCMConverter(targetSampleRate: sampleRate) else {
                output.finish(throwing: TTSError.synthesisFailed("系统简体中文语音不可用"))
                return
            }
            let utterance = AVSpeechUtterance(string: sentence)
            utterance.voice = voice

            let synthesizer = AVSpeechSynthesizer()
            let timeout = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                output.finish(throwing: TTSError.synthesisFailed("系统语音合成超时"))
                self?.finish(id, stopping: true)
            }
            active[id] = Operation(generation: generation, synthesizer: synthesizer, output: output, timeout: timeout)
            synthesizer.write(utterance, toBufferCallback: Self.callback(converter: converter, output: output))
        }

        func finish(_ id: UUID, stopping: Bool) {
            guard let operation = active.removeValue(forKey: id) else { return }
            operation.timeout.cancel()
            if stopping { operation.synthesizer.stopSpeaking(at: .immediate) }
        }

        func cancel(before generation: UInt64) {
            for (id, operation) in active.filter({ $0.value.generation < generation }) {
                operation.output.finish(throwing: TTSError.cancelled)
                finish(id, stopping: true)
            }
        }

        nonisolated private static func callback(
            converter: PCMConverter, output: AsyncThrowingStream<AudioChunk, Error>.Continuation
        ) -> AVSpeechSynthesizer.BufferCallback {
            { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else {
                    output.finish(throwing: TTSError.synthesisFailed("系统语音未输出 PCM"))
                    return
                }
                do {
                    if pcm.frameLength == 0 {
                        if let tail = try converter.flush() { output.yield(tail) }
                        output.finish()
                    } else {
                        let chunk = try converter.convert(pcm)
                        if !chunk.samples.isEmpty { output.yield(chunk) }
                    }
                } catch {
                    output.finish(throwing: TTSError.synthesisFailed("无法转换系统语音 PCM"))
                }
            }
        }
    }
}
