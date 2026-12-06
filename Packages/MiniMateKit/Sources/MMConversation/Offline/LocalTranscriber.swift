import Foundation
import MMAudio

protocol LocalTranscriber: Sendable {
    func isAvailable() async -> Bool
    func transcribe(_ chunks: [AudioChunk]) async throws -> String?
}

enum LocalTranscriptionError: Error {
    case unavailable
    case invalidAudio
    case timedOut
}

#if os(iOS)
import AVFoundation
import Speech
import CoreMedia

struct SystemLocalTranscriber: LocalTranscriber {
    static var canPrepareStopPhraseWithoutPrompt: Bool {
        SFSpeechRecognizer.authorizationStatus() != .notDetermined
    }

    // The older on-device recognizer remains gated until its flight-mode validation succeeds.
    private static let enablesLegacyFallback = false

    func isAvailable() async -> Bool {
        if await Self.installedTranscriber() != nil { return true }
        return Self.enablesLegacyFallback && Self.legacyRecognizer() != nil
    }

    func transcribe(_ chunks: [AudioChunk]) async throws -> String? {
        try Task.checkCancellation()
        guard !chunks.isEmpty else { return nil }
        if let (transcriber, format) = await Self.installedTranscriber() {
            return try await Self.analyze(chunks, transcriber: transcriber, format: format)
        }
        guard Self.enablesLegacyFallback, let recognizer = Self.legacyRecognizer() else {
            throw LocalTranscriptionError.unavailable
        }
        return try await Self.recognize(chunks, with: recognizer)
    }

    private static func installedTranscriber() async -> (SpeechTranscriber, AVAudioFormat)? {
        let authorization = SFSpeechRecognizer.authorizationStatus()
        guard authorization != .denied, authorization != .restricted,
              let locale = await SpeechTranscriber.installedLocales.first(where: { locale in
                  let id = locale.identifier.replacingOccurrences(of: "_", with: "-").lowercased()
                  return id.hasPrefix("zh-") && (id.contains("hans") || id == "zh-cn" || id == "zh-sg")
              })
        else { return nil }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            return nil
        }
        return (transcriber, format)
    }

    private static func analyze(
        _ chunks: [AudioChunk], transcriber: SpeechTranscriber, format: AVAudioFormat
    ) async throws -> String? {
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let input = AsyncStream<AnalyzerInput>.makeStream()
        let buffer = try makeBuffer(chunks, format: format)
        input.continuation.yield(AnalyzerInput(buffer: buffer))
        input.continuation.finish()

        return try await withTaskCancellationHandler {
            async let transcript = finalText(from: transcriber)
            do {
                try await analyzer.prepareToAnalyze(in: format)
                if let end = try await analyzer.analyzeSequence(input.stream) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                return try await transcript
            } catch {
                await analyzer.cancelAndFinishNow()
                if !(error is CancellationError), await installedTranscriber() == nil {
                    throw LocalTranscriptionError.unavailable
                }
                throw error
            }
        } onCancel: {
            input.continuation.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    private static func finalText(from transcriber: SpeechTranscriber) async throws -> String? {
        var phrases: [(CMTime, String)] = []
        for try await result in transcriber.results {
            guard result.isFinal else { continue }
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { phrases.append((result.range.start, text)) }
        }
        let text = phrases.sorted { CMTimeCompare($0.0, $1.0) < 0 }.map(\.1).joined()
        return text.isEmpty ? nil : text
    }

    private static func legacyRecognizer() -> SFSpeechRecognizer? {
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")),
              recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else { return nil }
        return recognizer
    }

    private static func recognize(_ chunks: [AudioChunk], with recognizer: SFSpeechRecognizer) async throws -> String? {
        let format = try monoInt16(sampleRate: 16_000)
        let input = try makeBuffer(chunks, format: format)
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        let results = AsyncThrowingStream<String, Error>.makeStream()
        let task = recognizer.recognitionTask(with: request) { result, error in
            if let result, result.isFinal {
                results.continuation.yield(result.bestTranscription.formattedString)
                results.continuation.finish()
            } else if let error {
                results.continuation.finish(throwing: error)
            }
        }
        defer { task.cancel() }
        request.append(input)
        request.endAudio()
        var iterator = results.stream.makeAsyncIterator()
        return try await withTaskCancellationHandler {
            try await iterator.next()
        } onCancel: {
            results.continuation.finish(throwing: CancellationError())
        }
    }

    private static func monoInt16(sampleRate: Double) throws -> AVAudioFormat {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true) else {
            throw LocalTranscriptionError.invalidAudio
        }
        return format
    }

    private static func makeBuffer(_ chunks: [AudioChunk], format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let rate = Int(format.sampleRate.rounded())
        let converter = try PCMConverter(targetSampleRate: rate)
        var samples: [Int16] = []
        for chunk in chunks {
            try Task.checkCancellation()
            samples.append(contentsOf: try converter.convert(chunk).samples)
        }
        if let tail = try converter.flush() {
            samples.append(contentsOf: tail.samples)
        }
        let pcmFormat = try monoInt16(sampleRate: Double(rate))
        guard !samples.isEmpty,
              let input = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let destination = input.int16ChannelData?[0] else {
            throw LocalTranscriptionError.invalidAudio
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { destination.update(from: base, count: source.count) }
        }
        guard format != pcmFormat else { return input }
        guard let formatConverter = AVAudioConverter(from: pcmFormat, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: input.frameCapacity + 512) else {
            throw LocalTranscriptionError.invalidAudio
        }
        var provided = false
        var error: NSError?
        let status = formatConverter.convert(to: output, error: &error) { _, status in
            if provided {
                status.pointee = .endOfStream
                return nil
            }
            provided = true
            status.pointee = .haveData
            return input
        }
        guard status != .error, output.frameLength > 0 else { throw LocalTranscriptionError.invalidAudio }
        return output
    }
}
#else
struct SystemLocalTranscriber: LocalTranscriber {
    static let canPrepareStopPhraseWithoutPrompt = true
    func isAvailable() async -> Bool { false }
    func transcribe(_ chunks: [AudioChunk]) async throws -> String? { throw LocalTranscriptionError.unavailable }
}
#endif
