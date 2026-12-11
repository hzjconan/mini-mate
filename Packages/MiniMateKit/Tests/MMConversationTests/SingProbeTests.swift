import Foundation
import MMAudio
import MMConversation
import MMCore
import Testing
@testable import MMProbeCore

@Suite("011 R1 歌声路线探针")
struct SingProbeTests {

    private func makeSineAudio(
        frequency: Double = 440.0,
        durationSeconds: TimeInterval,
        sampleRate: Int = 24_000
    ) -> AudioChunk {
        let frameCount = Int((durationSeconds * Double(sampleRate)).rounded())
        var samples = [Int16]()
        samples.reserveCapacity(frameCount)
        for i in 0..<frameCount {
            let phase = 2.0 * Double.pi * frequency * Double(i) / Double(sampleRate)
            samples.append(Int16((sin(phase) * 12_000.0).rounded()))
        }
        return AudioChunk(samples: samples, sampleRate: sampleRate)
    }

    // MARK: - Lyrics & CJKText & SplitMix64

    @Test("默认歌词集满足 5 首 × 4 句 × 1...10 纯汉字规格")
    func defaultLyricsSpec() {
        #expect(SingProbeLyrics.default.count == 5)
        for song in SingProbeLyrics.default {
            #expect(song.count == 4)
            for line in song {
                let cjk = CJKText.cjkCharacters(line)
                #expect((1...10).contains(cjk.count))
                #expect(cjk.count == line.count)
            }
        }
    }

    @Test("CJKText 正确识别并提取汉字")
    func cjkTextFiltering() {
        #expect(CJKText.isCJK("小") == true)
        #expect(CJKText.isCJK("a") == false)
        #expect(CJKText.isCJK("，") == false)
        #expect(CJKText.isCJK("1") == false)
        #expect(CJKText.cjkCharacters("小瓜，hi!") == ["小", "瓜"])
    }

    @Test("SplitMix64(seed: 0) 精确匹配标准参考序列")
    func splitMix64Determinism() {
        var rng = SplitMix64(seed: 0)
        #expect(rng.next() == 0xE220A8397B1DCDAF)
        #expect(rng.next() == 0x6E789E6AA1B965F4)
        #expect(rng.next() == 0x06C45D188009454F)
    }

    // MARK: - MelodySketcher

    @Test("MelodySketcher 确定性与不同 seed 差异")
    func melodySketcherDeterminism() {
        let lyrics = SingProbeLyrics.default[0]
        let a = MelodySketcher.sketch(lyrics: lyrics, bpm: 96, seed: 11)
        let b = MelodySketcher.sketch(lyrics: lyrics, bpm: 96, seed: 11)
        let c = MelodySketcher.sketch(lyrics: lyrics, bpm: 96, seed: 12)
        #expect(a == b)
        #expect(a != c)
    }

    @Test("MelodySketcher 结构、音域、句尾主音与拍长")
    func melodySketcherStructure() {
        let lyrics = SingProbeLyrics.default[0]
        let sketch = MelodySketcher.sketch(lyrics: lyrics, bpm: 108, seed: 11)
        #expect(sketch.bpm == 108)
        #expect(sketch.lines.count == lyrics.count)

        let scaleSet = Set(MelodySketcher.scale)
        for (line, notes) in zip(lyrics, sketch.lines) {
            let expectedChars = CJKText.cjkCharacters(line)
            #expect(notes.count == expectedChars.count)
            for (index, note) in notes.enumerated() {
                #expect(note.syllable == expectedChars[index])
                #expect(scaleSet.contains(note.midiPitch))
                if index == notes.count - 1 {
                    #expect(note.midiPitch == 60 || note.midiPitch == 72)
                    #expect(note.beats == 2.0)
                } else {
                    #expect(note.beats == 1.0)
                }
            }
        }
    }

    @Test("MelodySketcher 空句、单字句与纯标点句边界")
    func melodySketcherEdgeLines() {
        let sketch = MelodySketcher.sketch(lyrics: ["", "，。！", "唱"], bpm: 96, seed: 7)
        #expect(sketch.lines.count == 3)
        #expect(sketch.lines[0].isEmpty)
        #expect(sketch.lines[1].isEmpty)
        #expect(sketch.lines[2].count == 1)
        let single = sketch.lines[2][0]
        #expect(single.syllable == "唱")
        #expect(single.midiPitch == 60 || single.midiPitch == 72)
        #expect(single.beats == 2.0)
    }

    // MARK: - LocalPitchSinger

    @Test("LocalPitchSinger.segments 每字一 mark 精确切分")
    func segmentsPerCharMark() {
        let marks = [
            AudioTimeMark(text: "小", offsetSeconds: 0.0),
            AudioTimeMark(text: "瓜", offsetSeconds: 0.1),
            AudioTimeMark(text: "唱", offsetSeconds: 0.2),
        ]
        let segs = LocalPitchSinger.segments(marks: marks, totalDuration: 0.3, charCount: 3)
        #expect(segs.count == 3)
        #expect(abs(segs[0].start - 0.0) < 1e-9 && abs(segs[0].end - 0.1) < 1e-9)
        #expect(abs(segs[1].start - 0.1) < 1e-9 && abs(segs[1].end - 0.2) < 1e-9)
        #expect(abs(segs[2].start - 0.2) < 1e-9 && abs(segs[2].end - 0.3) < 1e-9)
    }

    @Test("LocalPitchSinger.segments 多字 mark 等分")
    func segmentsMultiCharMark() {
        let marks = [AudioTimeMark(text: "小瓜", offsetSeconds: 0.0)]
        let segs = LocalPitchSinger.segments(marks: marks, totalDuration: 0.4, charCount: 2)
        #expect(segs.count == 2)
        #expect(abs(segs[0].start - 0.0) < 1e-9 && abs(segs[0].end - 0.2) < 1e-9)
        #expect(abs(segs[1].start - 0.2) < 1e-9 && abs(segs[1].end - 0.4) < 1e-9)
    }

    @Test("LocalPitchSinger.segments 段数不符或空 marks 时回退等分")
    func segmentsFallbackEvenSplit() {
        let mismatchMarks = [
            AudioTimeMark(text: "小", offsetSeconds: 0.0),
            AudioTimeMark(text: "瓜", offsetSeconds: 0.45),
        ]
        let segs1 = LocalPitchSinger.segments(marks: mismatchMarks, totalDuration: 0.9, charCount: 3)
        #expect(segs1.count == 3)
        #expect(abs(segs1[0].start - 0.0) < 1e-9 && abs(segs1[0].end - 0.3) < 1e-9)
        #expect(abs(segs1[1].start - 0.3) < 1e-9 && abs(segs1[1].end - 0.6) < 1e-9)
        #expect(abs(segs1[2].start - 0.6) < 1e-9 && abs(segs1[2].end - 0.9) < 1e-9)

        let segs2 = LocalPitchSinger.segments(marks: [], totalDuration: 0.9, charCount: 3)
        #expect(segs2.count == 3)
        #expect(abs(segs2[0].start - 0.0) < 1e-9 && abs(segs2[2].end - 0.9) < 1e-9)
    }

    @Test("LocalPitchSinger.segments 过滤无汉字 mark")
    func segmentsFiltersNonCJKMarks() {
        let marks = [
            AudioTimeMark(text: "小", offsetSeconds: 0.0),
            AudioTimeMark(text: "，", offsetSeconds: 0.15),
            AudioTimeMark(text: "瓜", offsetSeconds: 0.2),
        ]
        let segs = LocalPitchSinger.segments(marks: marks, totalDuration: 0.4, charCount: 2)
        #expect(segs.count == 2)
        #expect(abs(segs[0].start - 0.0) < 1e-9 && abs(segs[0].end - 0.2) < 1e-9)
        #expect(abs(segs[1].start - 0.2) < 1e-9 && abs(segs[1].end - 0.4) < 1e-9)
    }

    @Test("LocalPitchSinger.expectedFrameCount 精确匹配拍长公式")
    func expectedFrameCountFormula() {
        let sketch = MelodySketcher.sketch(lyrics: ["小瓜", "唱歌"], bpm: 96, seed: 11)
        #expect(LocalPitchSinger.expectedFrameCount(sketch: sketch) == 120_000)
    }

    @Test("LocalPitchSinger.render 输出帧数精确且句尾为静音")
    func localPitchSingerRenderExactFrames() throws {
        let sketch = MelodySketcher.sketch(lyrics: ["小瓜", "唱歌"], bpm: 96, seed: 11)
        let line1Audio = makeSineAudio(frequency: 330, durationSeconds: 0.4)
        let line1Marks = [
            AudioTimeMark(text: "小", offsetSeconds: 0.0),
            AudioTimeMark(text: "瓜", offsetSeconds: 0.2),
        ]
        let line2Audio = makeSineAudio(frequency: 440, durationSeconds: 0.4)
        let line2Marks = [
            AudioTimeMark(text: "唱", offsetSeconds: 0.0),
            AudioTimeMark(text: "歌", offsetSeconds: 0.2),
        ]

        let rendered = try LocalPitchSinger.render(
            lines: [(line1Audio, line1Marks), (line2Audio, line2Marks)],
            sketch: sketch
        )
        #expect(rendered.sampleRate == 24_000)
        #expect(rendered.samples.count == LocalPitchSinger.expectedFrameCount(sketch: sketch))

        let firstTailSilence = rendered.samples[45_000..<60_000]
        let secondTailSilence = rendered.samples[105_000..<120_000]
        #expect(firstTailSilence.allSatisfy { $0 == 0 })
        #expect(secondTailSilence.allSatisfy { $0 == 0 })
    }

    @Test("LocalPitchSinger.render 空片段输出静音且总帧数精确")
    func localPitchSingerRenderEmptySegment() throws {
        let sketch = MelodySketcher.sketch(lyrics: ["小瓜"], bpm: 96, seed: 11)
        let audio = makeSineAudio(frequency: 440, durationSeconds: 0.2)
        let marks = [
            AudioTimeMark(text: "小", offsetSeconds: 0.0),
            AudioTimeMark(text: "瓜", offsetSeconds: 0.0),
        ]
        let rendered = try LocalPitchSinger.render(lines: [(audio, marks)], sketch: sketch)
        #expect(rendered.samples.count == LocalPitchSinger.expectedFrameCount(sketch: sketch))
        let firstCharFrames = rendered.samples[0..<15_000]
        #expect(firstCharFrames.allSatisfy { $0 == 0 })
    }

    @Test("LocalPitchSinger.render 非 24kHz 源抛出 unsupportedSampleRate")
    func localPitchSingerRejectsNon24k() {
        let sketch = MelodySketcher.sketch(lyrics: ["小瓜"], bpm: 96, seed: 11)
        let audio16k = makeSineAudio(frequency: 440, durationSeconds: 0.4, sampleRate: 16_000)
        #expect(throws: SingProbeError.unsupportedSampleRate(16_000)) {
            _ = try LocalPitchSinger.render(lines: [(audio16k, [])], sketch: sketch)
        }
    }

    // MARK: - SingRouteA & SingBlindShuffler

    @Test("SingRouteA 指令、映射与歌词拼接")
    func singRouteAContract() {
        let expectedA1 = "请把这段歌词当成一首轻快的儿歌唱出来：有清楚的旋律起伏、拖长的尾音和稳定的节奏，像在唱歌而不是朗读。"
        let expectedA2 = "请用轻声哼唱的方式把这段歌词唱出来：温柔、慢一点，每句结尾自然拖长，带一点旋律感，不要像说话。"
        #expect(SingRouteA.instruction(for: .a1) == expectedA1)
        #expect(SingRouteA.instruction(for: .a2) == expectedA2)
        #expect(SingRouteA.mapping(driverID: "mock-tts", variant: .a1).params(for: .neutral).string("instructions") == expectedA1)
        #expect(SingRouteA.mapping(driverID: "mock-tts", variant: .a2).params(for: .neutral).string("instructions") == expectedA2)
        #expect(SingRouteA.text(for: ["一", "二"]) == "一，二。")
    }

    @Test("SingBlindShuffler 确定性、顺序无关与命名补零")
    func singBlindShufflerContract() {
        let inputA = ["route-c-song1.wav", "route-a1-song1.wav", "route-a2-song2.wav", "route-b-song3.wav"]
        let inputB = ["route-b-song3.wav", "route-a2-song2.wav", "route-c-song1.wav", "route-a1-song1.wav"]
        let s1 = SingBlindShuffler.shuffled(inputA, seed: 2026)
        let s2 = SingBlindShuffler.shuffled(inputA, seed: 2026)
        let s3 = SingBlindShuffler.shuffled(inputB, seed: 2026)

        #expect(s1 == s2)
        #expect(s1 == s3)
        #expect(s1.count == inputA.count)
        #expect(Set(s1) == Set(inputA))
        #expect(SingBlindShuffler.sampleName(1) == "sample-01.wav")
        #expect(SingBlindShuffler.sampleName(12) == "sample-12.wav")
    }

    // MARK: - DoubaoSingModeProbe

    private final class RecordingHTTPDataTransport: HTTPDataTransport, @unchecked Sendable {
        private let lock = NSLock()
        private var _requests: [URLRequest] = []
        private let handler: @Sendable (URLRequest) async throws -> HTTPDataResponse

        init(handler: @escaping @Sendable (URLRequest) async throws -> HTTPDataResponse) {
            self.handler = handler
        }

        var requests: [URLRequest] {
            lock.withLock { _requests }
        }

        func send(_ request: URLRequest) async throws -> HTTPDataResponse {
            lock.withLock {
                _requests.append(request)
            }
            return try await handler(request)
        }
    }

    private func makeTempDirectory(prefix: String = "minimate-sing-probe") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("DoubaoSingModeProbe.makeRequest 请求头、超时与 body 结构")
    func doubaoSingModeMakeRequest() throws {
        let endpoint = try #require(URL(string: "https://probe.invalid/api/v3/tts/unidirectional"))
        let requestID = UUID()
        let request = try DoubaoSingModeProbe.makeRequest(
            endpoint: endpoint,
            apiKey: "unit-val-1",
            resourceID: "seed-tts-2.0",
            speaker: "zh_female_test",
            text: "一，二。",
            bpm: 96,
            singMode: "auto",
            requestID: requestID
        )

        #expect(request.httpMethod == "POST")
        #expect(request.timeoutInterval == 60)
        #expect(request.value(forHTTPHeaderField: "X-Api-Key") == "unit-val-1")
        #expect(request.value(forHTTPHeaderField: "X-Api-Resource-Id") == "seed-tts-2.0")
        #expect(request.value(forHTTPHeaderField: "X-Api-Request-Id") == requestID.uuidString)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let body = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        let user = try #require(json["user"] as? [String: Any])
        #expect(user["uid"] as? String == "minimate-probe")
        let reqParams = try #require(json["req_params"] as? [String: Any])
        #expect(reqParams["text"] as? String == "一，二。")
        #expect(reqParams["speaker"] as? String == "zh_female_test")
        #expect(reqParams["additions"] as? String == "{\"bpm\":96,\"sing_mode\":\"auto\"}")
        let audioParams = try #require(reqParams["audio_params"] as? [String: Any])
        #expect(audioParams["format"] as? String == "pcm")
        #expect(audioParams["sample_rate"] as? Int == 24_000)
        #expect(audioParams["emotion"] as? String == "sing")
        #expect(audioParams["enable_emotion"] as? Bool == true)
    }

    @Test("DoubaoSingModeProbe.parseChunkedBody 正常分块、SSE data: 前缀与奇数字节")
    func doubaoSingModeParseChunkedBodySuccess() throws {
        let b64 = Data([0x01, 0x02, 0x03, 0x04]).base64EncodedString()
        let body = Data("{\"code\":0,\"data\":\"\(b64)\"}\n{\"code\":20000000}\n".utf8)
        let samples = try DoubaoSingModeProbe.parseChunkedBody(body)
        #expect(samples == [Int16(bitPattern: 0x0201), Int16(bitPattern: 0x0403)])

        let sseBody = Data("data: {\"code\":0,\"data\":\"\(b64)\"}\n\ndata: {\"code\":20000000}\n".utf8)
        let sseSamples = try DoubaoSingModeProbe.parseChunkedBody(sseBody)
        #expect(sseSamples == samples)

        let oddB64 = Data([0x01, 0x02, 0xFF]).base64EncodedString()
        let oddBody = Data("{\"code\":0,\"data\":\"\(oddB64)\"}\n{\"code\":20000000}\n".utf8)
        let oddSamples = try DoubaoSingModeProbe.parseChunkedBody(oddBody)
        #expect(oddSamples == [Int16(bitPattern: 0x0201)])
    }

    @Test("DoubaoSingModeProbe.parseChunkedBody 各类异常反例")
    func doubaoSingModeParseChunkedBodyErrors() {
        let serviceErrBody = Data("{\"code\":45000001,\"message\":\"quota exceeded\"}\n".utf8)
        #expect(throws: SingProbeError.serviceError(code: 45000001, message: "quota exceeded")) {
            _ = try DoubaoSingModeProbe.parseChunkedBody(serviceErrBody)
        }

        let invalidJSON = Data("not json\n".utf8)
        #expect(throws: SingProbeError.invalidResponse) {
            _ = try DoubaoSingModeProbe.parseChunkedBody(invalidJSON)
        }

        let emptyAudio = Data("{\"code\":20000000}\n".utf8)
        #expect(throws: SingProbeError.emptyAudio("route b")) {
            _ = try DoubaoSingModeProbe.parseChunkedBody(emptyAudio)
        }

        let badBase64 = Data("{\"code\":0,\"data\":\"!!!not-base64!!!\"}\n".utf8)
        #expect(throws: SingProbeError.invalidResponse) {
            _ = try DoubaoSingModeProbe.parseChunkedBody(badBase64)
        }
    }

    // MARK: - CLI Argument Parsing

    @Test("ProbeArguments 解析 sing 默认值与 --songs 去重排序")
    func parseSingDefaultsAndSongs() throws {
        let cmdC = try ProbeArguments.parse(["sing", "--route", "c", "--driver", "mock-tts", "--out", "out-dir"])
        guard case .sing(let optC) = cmdC else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(optC.route == .c)
        #expect(optC.songIndices == [1, 2, 3, 4, 5])
        #expect(optC.bpm == 96)
        #expect(optC.seed == 11)
        #expect(optC.keyEnv == "MM_TTS_KEY")
        #expect(optC.secondaryEnv == "MM_TTS_SECONDARY_SECRET")
        #expect(optC.variants == [])

        let cmdA = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--songs", "3,1,3"])
        guard case .sing(let optA) = cmdA else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(optA.variants == [.a1, .a2])
        #expect(optA.songIndices == [1, 3])

        let cmdB = try ProbeArguments.parse([
            "sing", "--route", "b",
            "--endpoint", "https://probe.invalid/sing",
            "--speaker", "spk_1",
            "--out", "out-dir",
        ])
        guard case .sing(let optB) = cmdB else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(optB.keyEnv == "MM_SING_KEY")
        #expect(optB.secondaryEnv == nil)
        #expect(optB.resourceID == "seed-tts-2.0")
        #expect(optB.singMode == "auto")
        #expect(optB.variants == [])
    }

    @Test("ProbeArguments 解析 sing 报错与路线冲突")
    func parseSingErrorsAndConflicts() {
        #expect(throws: ProbeArgumentError.missingRequiredOption("--route")) {
            _ = try ProbeArguments.parse(["sing", "--out", "out-dir"])
        }
        #expect(throws: ProbeArgumentError.missingRequiredOption("--out")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts"])
        }
        #expect(throws: ProbeArgumentError.missingRequiredOption("--driver")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--out", "out-dir"])
        }
        #expect(throws: ProbeArgumentError.missingRequiredOption("--endpoint")) {
            _ = try ProbeArguments.parse(["sing", "--route", "b", "--speaker", "s", "--out", "out-dir"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--endpoint", value: "http://probe.invalid", reason: "route b requires an https URL")) {
            _ = try ProbeArguments.parse(["sing", "--route", "b", "--endpoint", "http://probe.invalid", "--speaker", "s", "--out", "out-dir"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--songs", value: "0,6", reason: "expected comma-separated song numbers in 1...5")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--songs", "0,6"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--bpm", value: "30", reason: "expected an integer in 40...200")) {
            _ = try ProbeArguments.parse(["sing", "--route", "c", "--driver", "mock-tts", "--out", "out-dir", "--bpm", "30"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--seed", value: "-1", reason: "expected an unsigned 64-bit integer")) {
            _ = try ProbeArguments.parse(["sing", "--route", "c", "--driver", "mock-tts", "--out", "out-dir", "--seed", "-1"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--variant", value: "a3", reason: "expected a1, a2 or all")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--variant", "a3"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--sing-mode", value: "manual", reason: "only auto is supported by this probe")) {
            _ = try ProbeArguments.parse(["sing", "--route", "b", "--endpoint", "https://probe.invalid", "--speaker", "s", "--out", "out-dir", "--sing-mode", "manual"])
        }
        #expect(throws: ProbeArgumentError.unknownOption("--bogus")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--bogus"])
        }

        // Route conflicts
        #expect(throws: ProbeArgumentError.conflictingOptions("--variant is only valid with --route a.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "c", "--driver", "mock-tts", "--out", "out-dir", "--variant", "a1"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--seed is only valid with --route c.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--seed", "1"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--bpm is only valid with --route b or c.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--bpm", "90"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--speaker is only valid with --route b.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "c", "--driver", "mock-tts", "--out", "out-dir", "--speaker", "x"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--driver is not valid with --route b.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "b", "--driver", "mock-tts", "--endpoint", "https://probe.invalid", "--speaker", "s", "--out", "out-dir"])
        }
    }

    // MARK: - Runner End-to-End

    @Test("Runner 离线 route a 输出 WAV 与报告")
    func runnerOfflineRouteA() async throws {
        let dir = try makeTempDirectory(prefix: "sing-route-a")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runner = ProbeRunner(registry: .makeDefault())
        let result = await runner.run(
            arguments: ["sing", "--route", "a", "--driver", "mock-tts", "--out", dir.path, "--songs", "1,2"],
            environment: [:]
        )

        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("### Sing Probe"))
        #expect(result.stdout.contains("route-a1 gen p50"))
        #expect(result.stdout.contains("route-a2 gen p50"))
        #expect(result.stdout.contains("**Failures**: 0"))

        for name in ["route-a1-song1.wav", "route-a1-song2.wav", "route-a2-song1.wav", "route-a2-song2.wav"] {
            let fileURL = dir.appendingPathComponent(name)
            #expect(FileManager.default.fileExists(atPath: fileURL.path))
            let decoded = try WAVCodec.decodePCM16MonoWAV(Data(contentsOf: fileURL))
            #expect(!decoded.samples.isEmpty)
        }
    }

    @Test("Runner 离线 route c 输出精确帧数 WAV")
    func runnerOfflineRouteC() async throws {
        let dir = try makeTempDirectory(prefix: "sing-route-c")
        defer { try? FileManager.default.removeItem(at: dir) }

        let runner = ProbeRunner(registry: .makeDefault())
        let result = await runner.run(
            arguments: ["sing", "--route", "c", "--driver", "mock-tts", "--out", dir.path, "--songs", "1"],
            environment: [:]
        )

        #expect(result.exitCode == 0)
        let fileURL = dir.appendingPathComponent("route-c-song1.wav")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        let decoded = try WAVCodec.decodePCM16MonoWAV(Data(contentsOf: fileURL))
        let expected = LocalPitchSinger.expectedFrameCount(
            sketch: MelodySketcher.sketch(lyrics: SingProbeLyrics.default[0], bpm: 96, seed: 11)
        )
        #expect(decoded.sampleRate == 24_000)
        #expect(decoded.samples.count == expected)
    }

    @Test("Runner route b 成功路径与密钥脱敏")
    func runnerRouteBSuccessAndRedaction() async throws {
        let dir = try makeTempDirectory(prefix: "sing-route-b")
        defer { try? FileManager.default.removeItem(at: dir) }

        let pcmSamples: [Int16] = [100, -200, 300, -400]
        let chunk = AudioChunk(samples: pcmSamples, sampleRate: 24_000)
        let b64 = chunk.pcmData.base64EncodedString()
        let responseBody = Data("{\"code\":0,\"data\":\"\(b64)\"}\n{\"code\":20000000}\n".utf8)

        let transport = RecordingHTTPDataTransport { _ in
            HTTPDataResponse(statusCode: 200, body: responseBody)
        }
        let sampleVal = "unit-probe-val-987654"
        let runner = ProbeRunner(registry: .makeDefault(), singHTTPTransport: transport)
        let result = await runner.run(
            arguments: [
                "sing", "--route", "b",
                "--endpoint", "https://probe.invalid/sing",
                "--speaker", "spk_demo",
                "--out", dir.path,
                "--songs", "1",
            ],
            environment: ["MM_SING_KEY": sampleVal]
        )

        #expect(result.exitCode == 0)
        #expect(!result.stdout.contains(sampleVal))
        #expect(!result.stderr.contains(sampleVal))
        #expect(transport.requests.count == 1)
        #expect(transport.requests[0].value(forHTTPHeaderField: "X-Api-Key") == sampleVal)

        let decoded = try WAVCodec.decodePCM16MonoWAV(Data(contentsOf: dir.appendingPathComponent("route-b-song1.wav")))
        #expect(decoded.samples == pcmSamples)
    }

    @Test("Runner route b 缺失环境变量、HTTP 500 与 serviceError 失败处理")
    func runnerRouteBFailures() async throws {
        let dir = try makeTempDirectory(prefix: "sing-route-b-err")
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingEnvRunner = ProbeRunner(registry: .makeDefault())
        let missingRes = await missingEnvRunner.run(
            arguments: [
                "sing", "--route", "b",
                "--endpoint", "https://probe.invalid/sing",
                "--speaker", "spk_demo",
                "--out", dir.path,
                "--songs", "1",
            ],
            environment: [:]
        )
        #expect(missingRes.exitCode == 2)
        #expect(missingRes.stderr == "Missing required credential environment variable 'MM_SING_KEY' for route b.\n")

        let sampleVal = "unit-sing-val-555"
        let status500Transport = RecordingHTTPDataTransport { _ in
            HTTPDataResponse(statusCode: 500, body: Data("boom \(sampleVal)".utf8))
        }
        let status500Runner = ProbeRunner(registry: .makeDefault(), singHTTPTransport: status500Transport)
        let res500 = await status500Runner.run(
            arguments: [
                "sing", "--route", "b",
                "--endpoint", "https://probe.invalid/sing",
                "--speaker", "spk_demo",
                "--out", dir.path,
                "--songs", "1",
            ],
            environment: ["MM_SING_KEY": sampleVal]
        )
        #expect(res500.exitCode == 1)
        #expect(res500.stderr.contains("route-b-song1:"))
        #expect(!res500.stderr.contains(sampleVal))

        let serviceErrTransport = RecordingHTTPDataTransport { _ in
            HTTPDataResponse(
                statusCode: 200,
                body: Data("{\"code\":45000001,\"message\":\"rejected \(sampleVal)\"}\n".utf8)
            )
        }
        let serviceErrRunner = ProbeRunner(registry: .makeDefault(), singHTTPTransport: serviceErrTransport)
        let resSvc = await serviceErrRunner.run(
            arguments: [
                "sing", "--route", "b",
                "--endpoint", "https://probe.invalid/sing",
                "--speaker", "spk_demo",
                "--out", dir.path,
                "--songs", "1",
            ],
            environment: ["MM_SING_KEY": sampleVal]
        )
        #expect(resSvc.exitCode == 1)
        #expect(resSvc.stderr.contains("route-b-song1:"))
        #expect(!resSvc.stderr.contains(sampleVal))
    }

    @Test("Runner 未知驱动返回退出码 2 与精确报错")
    func runnerUnknownDriver() async {
        let runner = ProbeRunner(registry: .makeDefault())
        let result = await runner.run(
            arguments: ["sing", "--route", "a", "--driver", "nope", "--out", "sing-nope"],
            environment: [:]
        )
        #expect(result.exitCode == 2)
        #expect(result.stderr == "Unknown TTS driver 'nope'. Run `mm-probe list-drivers --role tts`.\n")
    }

    @Test("Runner sing-blind 打乱复制、映射表与评分表")
    func runnerSingBlindSuccess() async throws {
        let root = try makeTempDirectory(prefix: "sing-blind")
        defer { try? FileManager.default.removeItem(at: root) }
        let rawDir = root.appendingPathComponent("raw", isDirectory: true)
        let blindDir = root.appendingPathComponent("blind", isDirectory: true)
        try FileManager.default.createDirectory(at: rawDir, withIntermediateDirectories: true)

        let sources: [(String, Data)] = [
            ("route-a1-song1.wav", Data([1, 2, 3, 4])),
            ("route-a2-song1.wav", Data([5, 6, 7, 8])),
            ("route-c-song1.wav", Data([9, 10, 11, 12])),
        ]
        for (name, data) in sources {
            try data.write(to: rawDir.appendingPathComponent(name))
        }
        try Data("ignore".utf8).write(to: rawDir.appendingPathComponent("notes.txt"))

        let runner = ProbeRunner(registry: .makeDefault())
        let result = await runner.run(
            arguments: ["sing-blind", "--in", rawDir.path, "--out", blindDir.path],
            environment: [:]
        )
        #expect(result.exitCode == 0)

        let blindFiles = Set(try FileManager.default.contentsOfDirectory(atPath: blindDir.path))
        #expect(blindFiles == Set(["sample-01.wav", "sample-02.wav", "sample-03.wav", "score-sheet.csv"]))
        #expect(!blindFiles.contains("blind-key.csv"))

        let keyCSV = try String(contentsOf: rawDir.appendingPathComponent("blind-key.csv"), encoding: .utf8)
        let keyLines = keyCSV.split(separator: "\n").map(String.init)
        #expect(keyLines.count == 4)
        #expect(keyLines[0] == "sample,source")

        let expectedOrder = SingBlindShuffler.shuffled(sources.map(\.0), seed: 2026)
        let sourceDataByName = Dictionary(uniqueKeysWithValues: sources)
        for (idx, expectedSource) in expectedOrder.enumerated() {
            let sampleFile = SingBlindShuffler.sampleName(idx + 1)
            #expect(keyLines[idx + 1] == "\(sampleFile),\(expectedSource)")
            let copied = try Data(contentsOf: blindDir.appendingPathComponent(sampleFile))
            #expect(copied == sourceDataByName[expectedSource])
        }

        let scoreCSV = try String(contentsOf: blindDir.appendingPathComponent("score-sheet.csv"), encoding: .utf8)
        let scoreLines = scoreCSV.split(separator: "\n").map(String.init)
        #expect(scoreLines.count == 4)
        #expect(scoreLines[0] == "sample,singing_1to5,sounds_like_xiaogua_1to5,intelligible_1to5")
    }

    @Test("Runner sing-blind 无样本与输出目录非空返回退出码 2")
    func runnerSingBlindErrors() async throws {
        let root = try makeTempDirectory(prefix: "sing-blind-err")
        defer { try? FileManager.default.removeItem(at: root) }
        let emptyRaw = root.appendingPathComponent("empty-raw", isDirectory: true)
        let blindOut = root.appendingPathComponent("blind-out", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyRaw, withIntermediateDirectories: true)

        let runner = ProbeRunner(registry: .makeDefault())
        let emptyRes = await runner.run(
            arguments: ["sing-blind", "--in", emptyRaw.path, "--out", blindOut.path],
            environment: [:]
        )
        #expect(emptyRes.exitCode == 2)
        #expect(emptyRes.stderr == "No route-*.wav samples found in \(emptyRaw.path).\n")

        try Data([1, 2]).write(to: emptyRaw.appendingPathComponent("route-a1-song1.wav"))
        try FileManager.default.createDirectory(at: blindOut, withIntermediateDirectories: true)
        try Data("existing".utf8).write(to: blindOut.appendingPathComponent("keep.txt"))

        let nonEmptyRes = await runner.run(
            arguments: ["sing-blind", "--in", emptyRaw.path, "--out", blindOut.path],
            environment: [:]
        )
        #expect(nonEmptyRes.exitCode == 2)
        #expect(nonEmptyRes.stderr == "Output directory must be empty: \(blindOut.path).\n")
        #expect(!FileManager.default.fileExists(atPath: blindOut.appendingPathComponent("sample-01.wav").path))
    }
}
