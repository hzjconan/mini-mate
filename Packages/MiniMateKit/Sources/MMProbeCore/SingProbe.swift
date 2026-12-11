import AVFoundation
import Foundation
import MMAudio
import MMConversation
import MMCore

public enum SingProbeLyrics {
    /// 原创歌词，单源维护；每首 4 句、每句 ≤ 10 个汉字、不含标点。
    public static let `default`: [[String]] = [
        ["明天的球场亮晶晶", "你的发球练了好久", "深呼吸再用力一挥", "小瓜在这里为你加油"],
        ["月亮挂在窗户边", "星星眨着小眼睛", "今天辛苦啦闭上眼", "我陪你慢慢睡着"],
        ["不开心也没关系", "先把难过放一放", "我会一直在这里", "陪你等太阳出来"],
        ["今天是特别的日子", "蛋糕上点满小蜡烛", "许一个大大的愿望", "祝你天天都快乐"],
        ["窗边的阳光暖洋洋", "我们一起发发呆", "你说一句我笑一下", "这样的午后真好"],
    ]
}

enum SingProbeError: Error, Sendable, Equatable, CustomStringConvertible {
    case emptyAudio(String)
    case unsupportedSampleRate(Int)
    case renderFailed(String)
    case httpStatus(Int)
    case serviceError(code: Int, message: String)
    case invalidResponse

    var description: String {
        switch self {
        case .emptyAudio(let route):
            "\(route) produced empty audio"
        case .unsupportedSampleRate(let rate):
            "unsupported sample rate: \(rate) Hz (expected \(LocalPitchSinger.sampleRate) Hz)"
        case .renderFailed(let reason):
            "offline render failed: \(reason)"
        case .httpStatus(let code):
            "HTTP status \(code)"
        case .serviceError(let code, let message):
            message.isEmpty ? "service error \(code)" : "service error \(code): \(message)"
        case .invalidResponse:
            "invalid response payload"
        }
    }
}

enum CJKText {
    /// U+4E00...U+9FFF 或 U+3400...U+4DBF 视为汉字。
    static func isCJK(_ character: Character) -> Bool {
        character.unicodeScalars.contains { scalar in
            (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
        }
    }

    static func cjkCharacters(_ text: String) -> [Character] {
        text.filter(isCJK)
    }
}

struct SplitMix64: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

enum SingRouteA {
    static func instruction(for variant: SingProbeVariant) -> String {
        switch variant {
        case .a1:
            "请把这段歌词当成一首轻快的儿歌唱出来：有清楚的旋律起伏、拖长的尾音和稳定的节奏，像在唱歌而不是朗读。"
        case .a2:
            "请用轻声哼唱的方式把这段歌词唱出来：温柔、慢一点，每句结尾自然拖长，带一点旋律感，不要像说话。"
        }
    }

    static func mapping(driverID: String, variant: SingProbeVariant) -> TTSEmotionMapping {
        TTSEmotionMapping(
            driverID: driverID,
            map: [
                .neutral: EmotionParameterSet(["instructions": .string(instruction(for: variant))]),
            ]
        )
    }

    static func text(for lyrics: [String]) -> String {
        lyrics.joined(separator: "，") + "。"
    }
}

struct MelodyNote: Sendable, Equatable {
    let syllable: Character
    let midiPitch: Int
    let beats: Double
}

struct MelodySketch: Sendable, Equatable {
    let bpm: Int
    let lines: [[MelodyNote]]
}

enum MelodySketcher {
    static let scale: [Int] = [60, 62, 64, 67, 69, 72, 74, 76]

    static func sketch(lyrics: [String], bpm: Int, seed: UInt64) -> MelodySketch {
        var rng = SplitMix64(seed: seed)
        let steps = [-2, -1, -1, 0, 1, 1, 2]
        var renderedLines: [[MelodyNote]] = []
        renderedLines.reserveCapacity(lyrics.count)

        for line in lyrics {
            let chars = CJKText.cjkCharacters(line)
            guard !chars.isEmpty else {
                renderedLines.append([])
                continue
            }

            var index = 2 + Int(rng.next() % 4)
            var notes: [MelodyNote] = []
            notes.reserveCapacity(chars.count)

            for (pos, char) in chars.enumerated() {
                if pos == chars.count - 1 {
                    index = index >= 3 ? 5 : 0
                    notes.append(MelodyNote(syllable: char, midiPitch: scale[index], beats: 2.0))
                } else {
                    notes.append(MelodyNote(syllable: char, midiPitch: scale[index], beats: 1.0))
                    let step = steps[Int(rng.next() % 7)]
                    index = min(7, max(0, index + step))
                }
            }
            renderedLines.append(notes)
        }

        return MelodySketch(bpm: bpm, lines: renderedLines)
    }
}

struct CharSegment: Sendable, Equatable {
    let start: TimeInterval
    let end: TimeInterval
}

enum LocalPitchSinger {
    static let sampleRate = 24_000
    static let fadeSeconds = 0.008

    static func segments(marks: [AudioTimeMark], totalDuration: TimeInterval, charCount: Int) -> [CharSegment] {
        guard charCount > 0 else { return [] }
        let safeTotal = max(0, totalDuration)

        let cjkMarks = marks
            .enumerated()
            .compactMap { index, mark -> (index: Int, offset: TimeInterval, cjkCount: Int)? in
                let count = CJKText.cjkCharacters(mark.text).count
                guard count > 0 else { return nil }
                return (index, max(0, mark.offsetSeconds), count)
            }
            .sorted { lhs, rhs in
                if lhs.offset == rhs.offset {
                    return lhs.index < rhs.index
                }
                return lhs.offset < rhs.offset
            }

        var result: [CharSegment] = []
        result.reserveCapacity(charCount)
        for i in 0..<cjkMarks.count {
            let start = min(safeTotal, cjkMarks[i].offset)
            let nextOffset = (i + 1 < cjkMarks.count) ? cjkMarks[i + 1].offset : safeTotal
            let end = min(safeTotal, max(start, nextOffset))
            let k = cjkMarks[i].cjkCount
            let step = (end - start) / Double(k)
            for j in 0..<k {
                let segStart = start + Double(j) * step
                let segEnd = (j == k - 1) ? end : (start + Double(j + 1) * step)
                result.append(CharSegment(start: segStart, end: segEnd))
            }
        }

        if result.count == charCount {
            return result
        }

        let step = safeTotal / Double(charCount)
        return (0..<charCount).map { i in
            let segStart = Double(i) * step
            let segEnd = (i == charCount - 1) ? safeTotal : (Double(i + 1) * step)
            return CharSegment(start: segStart, end: segEnd)
        }
    }

    static func expectedFrameCount(sketch: MelodySketch) -> Int {
        let linePauseFrames = Int((60.0 / Double(sketch.bpm) * Double(sampleRate)).rounded())
        var total = 0
        for notes in sketch.lines {
            for note in notes {
                total += Int((note.beats * 60.0 / Double(sketch.bpm) * Double(sampleRate)).rounded())
            }
            total += linePauseFrames
        }
        return total
    }

    static func render(lines: [(audio: AudioChunk, marks: [AudioTimeMark])], sketch: MelodySketch) throws -> AudioChunk {
        guard lines.count == sketch.lines.count else {
            throw SingProbeError.renderFailed("line count mismatch: \(lines.count) vs \(sketch.lines.count)")
        }
        for line in lines {
            guard line.audio.sampleRate == sampleRate else {
                throw SingProbeError.unsupportedSampleRate(line.audio.sampleRate)
            }
        }

        let allPitches = sketch.lines.flatMap { $0.map(\.midiPitch) }.sorted()
        let referenceMidi = allPitches.isEmpty ? 60 : allPitches[(allPitches.count - 1) / 2]
        let linePauseFrames = Int((60.0 / Double(sketch.bpm) * Double(sampleRate)).rounded())

        var output: [Int16] = []
        output.reserveCapacity(expectedFrameCount(sketch: sketch))

        for (source, notes) in zip(lines, sketch.lines) {
            let segs = segments(marks: source.marks, totalDuration: source.audio.duration, charCount: notes.count)
            for (note, seg) in zip(notes, segs) {
                let targetFrames = max(0, Int((note.beats * 60.0 / Double(sketch.bpm) * Double(sampleRate)).rounded()))
                guard targetFrames > 0 else { continue }

                let startIdx = max(0, min(source.audio.samples.count, Int(seg.start * Double(sampleRate))))
                let endIdx = max(startIdx, min(source.audio.samples.count, Int(seg.end * Double(sampleRate))))

                guard startIdx < endIdx else {
                    output.append(contentsOf: repeatElement(Int16(0), count: targetFrames))
                    continue
                }

                let slice = Array(source.audio.samples[startIdx..<endIdx])
                let segmentDuration = Double(slice.count) / Double(sampleRate)
                let targetDuration = Double(targetFrames) / Double(sampleRate)
                let cents = Float(min(1200, max(-1200, (note.midiPitch - referenceMidi) * 100)))
                let rate = Float(min(8.0, max(0.125, segmentDuration / targetDuration)))

                let rendered = try renderSegmentOffline(
                    samples: slice,
                    targetFrames: targetFrames,
                    pitchCents: cents,
                    rate: rate
                )
                output.append(contentsOf: rendered)
            }

            if linePauseFrames > 0 {
                output.append(contentsOf: repeatElement(Int16(0), count: linePauseFrames))
            }
        }

        return AudioChunk(samples: output, sampleRate: sampleRate)
    }

    private static func renderSegmentOffline(
        samples: [Int16],
        targetFrames: Int,
        pitchCents: Float,
        rate: Float
    ) throws -> [Int16] {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1) else {
            throw SingProbeError.renderFailed("failed to create 24 kHz mono format")
        }

        let inputFrameCount = AVAudioFrameCount(samples.count)
        guard let inputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: inputFrameCount) else {
            throw SingProbeError.renderFailed("failed to allocate input PCM buffer")
        }
        inputBuffer.frameLength = inputFrameCount
        if let channelData = inputBuffer.floatChannelData?[0] {
            for i in 0..<samples.count {
                channelData[i] = Float(samples[i]) / 32768.0
            }
        }

        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        timePitch.pitch = pitchCents
        timePitch.rate = rate

        engine.attach(player)
        engine.attach(timePitch)
        engine.connect(player, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)

        let maxFrames: AVAudioFrameCount = 4096
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: maxFrames)
            try engine.start()
        } catch {
            throw SingProbeError.renderFailed(error.localizedDescription)
        }
        defer {
            player.stop()
            engine.stop()
        }

        player.scheduleBuffer(inputBuffer, at: nil, options: [], completionHandler: nil)
        player.play()

        guard let renderBuffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: maxFrames) else {
            throw SingProbeError.renderFailed("failed to allocate render PCM buffer")
        }

        var floatSamples: [Float] = []
        floatSamples.reserveCapacity(targetFrames)
        var consecutiveEmpty = 0

        while floatSamples.count < targetFrames && consecutiveEmpty < 64 {
            let remaining = targetFrames - floatSamples.count
            let framesToRender = AVAudioFrameCount(min(Int(maxFrames), remaining))
            let status: AVAudioEngineManualRenderingStatus
            do {
                status = try engine.renderOffline(framesToRender, to: renderBuffer)
            } catch {
                throw SingProbeError.renderFailed(error.localizedDescription)
            }

            switch status {
            case .success:
                let count = Int(renderBuffer.frameLength)
                if count > 0, let ptr = renderBuffer.floatChannelData?[0] {
                    floatSamples.append(contentsOf: UnsafeBufferPointer(start: ptr, count: count))
                    consecutiveEmpty = 0
                } else {
                    consecutiveEmpty += 1
                }
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                consecutiveEmpty += 1
            case .error:
                throw SingProbeError.renderFailed("renderOffline returned .error")
            @unknown default:
                throw SingProbeError.renderFailed("renderOffline returned unknown status")
            }
        }

        if floatSamples.count > targetFrames {
            floatSamples.removeLast(floatSamples.count - targetFrames)
        } else if floatSamples.count < targetFrames {
            floatSamples.append(contentsOf: repeatElement(Float(0), count: targetFrames - floatSamples.count))
        }

        let fadeFrames = min(Int((fadeSeconds * Double(sampleRate)).rounded()), targetFrames / 2)
        if fadeFrames > 0 {
            for i in 0..<fadeFrames {
                let gain = Float(i) / Float(fadeFrames)
                floatSamples[i] *= gain
                floatSamples[targetFrames - 1 - i] *= gain
            }
        }

        var pcm = [Int16]()
        pcm.reserveCapacity(targetFrames)
        for sample in floatSamples {
            let clamped = max(-1.0, min(1.0, sample))
            pcm.append(Int16((clamped * 32767.0).rounded()))
        }
        return pcm
    }
}

enum SingBlindShuffler {
    static func shuffled(_ names: [String], seed: UInt64) -> [String] {
        var result = names.sorted()
        guard result.count > 1 else { return result }
        var rng = SplitMix64(seed: seed)
        for i in stride(from: result.count - 1, to: 0, by: -1) {
            let j = Int(rng.next() % UInt64(i + 1))
            result.swapAt(i, j)
        }
        return result
    }

    static func sampleName(_ index: Int) -> String {
        String(format: "sample-%02d.wav", index)
    }
}
