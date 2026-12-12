import MMAudio

#if os(macOS)
    import AVFoundation
    import os
#endif

enum TreasureSpeech {
    static func synthesize(_ input: String) async throws -> [AudioChunk] {
        #if os(macOS)
            return try await render(input)
        #else
            throw TreasureBlock.speech
        #endif
    }

    #if os(macOS)
        @MainActor private static func render(_ input: String) async throws -> [AudioChunk] {
            guard
                let voice = AVSpeechSynthesisVoice.speechVoices().first(where: { $0.language == "zh-CN" })
            else {
                throw TreasureBlock.speech
            }
            let synthesizer = AVSpeechSynthesizer()
            let utterance = AVSpeechUtterance(string: input)
            utterance.voice = voice
            let (stream, continuation) = AsyncThrowingStream<[Int16], Error>.makeStream()
            let receive: @Sendable (AVAudioBuffer) -> Void = { buffer in
                guard let input = buffer as? AVAudioPCMBuffer else {
                    continuation.finish(throwing: TreasureBlock.speech)
                    return
                }
                guard input.frameLength > 0 else {
                    continuation.finish()
                    return
                }
                do { continuation.yield(try convert(input)) } catch {
                    continuation.finish(throwing: TreasureBlock.speech)
                }
            }
            synthesizer.write(utterance, toBufferCallback: receive)
            defer { synthesizer.stopSpeaking(at: .immediate) }
            var samples = [Int16]()
            for try await part in stream { samples += part }
            try Task.checkCancellation()
            guard samples.contains(where: { $0 != 0 }) else { throw TreasureBlock.speech }
            samples += Array(repeating: 0, count: 4800)
            return stride(from: 0, to: samples.count, by: 320).map { index in
                AudioChunk(
                    samples: Array(samples[index..<min(index + 320, samples.count)]), sampleRate: 16000)
            }
        }

        private static func convert(_ input: AVAudioPCMBuffer) throws -> [Int16] {
            let capacity =
                AVAudioFrameCount(Double(input.frameLength) * 16000 / input.format.sampleRate) + 256
            guard
                let format = AVAudioFormat(
                    commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: false),
                let converter = AVAudioConverter(from: input.format, to: format),
                let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
            else { throw TreasureBlock.speech }
            var error: NSError?
            let sent = OSAllocatedUnfairLock(initialState: false)
            let status = converter.convert(to: output, error: &error) { _, status in
                guard
                    sent.withLock({ sent in
                        defer { sent = true }
                        return !sent
                    })
                else {
                    status.pointee = .endOfStream
                    return nil
                }
                status.pointee = .haveData
                return input
            }
            guard status != .error, let channel = output.int16ChannelData else {
                throw TreasureBlock.speech
            }
            return Array(UnsafeBufferPointer(start: channel[0], count: Int(output.frameLength)))
        }
    #endif
}
