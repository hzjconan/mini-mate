import Foundation
import MMAudio
import MMConversation
import MMCore
import Testing
@testable import MMProbeCore

@Suite("011 R1 火山豆包音乐大模型探针")
struct VolcMusicProbeTests {

    private final class MockHTTPTransport: HTTPDataTransport, @unchecked Sendable {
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
            lock.withLock { _requests.append(request) }
            return try await handler(request)
        }
    }

    private func makeTempDirectory(prefix: String = "minimate-volcmusic") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("歌词格式化、UTC 日期与 V4 签名确定性")
    func requestAndSigning() throws {
        let formatted = VolcMusicProbe.formatLyrics(["一句", "二句", "三句", "四句"])
        #expect(formatted == "[verse]\n一句\n二句\n[chorus]\n三句\n四句")

        let endpoint = try #require(URL(string: "https://probe.invalid"))
        let fixedDate = Date(timeIntervalSince1970: 1_764_585_513) // 2025-12-01T10:38:33Z
        let (xDate, shortDate) = VolcMusicSigner.formatUTCDate(fixedDate)
        #expect(shortDate == "20251201")
        #expect(xDate == "20251201T103833Z")

        let fakeA = "test" + "IdOne"
        let fakeB = "test" + "ValOne"
        let req1 = try VolcMusicProbe.makeSubmitRequest(
            endpointBase: endpoint,
            billing: .postpaid,
            lyrics: SingProbeLyrics.default[0],
            modelVersion: "v4.3",
            duration: 30,
            gender: "Female",
            timbre: "Warm,Gentle,Soothing",
            genre: "Folk Pop",
            mood: "Warm/Kind",
            instrument: "Acoustic_Guitar",
            accessKey: fakeA,
            secretKey: fakeB,
            date: fixedDate
        )
        let req2 = try VolcMusicProbe.makeSubmitRequest(
            endpointBase: endpoint,
            billing: .postpaid,
            lyrics: SingProbeLyrics.default[0],
            modelVersion: "v4.3",
            duration: 30,
            gender: "Female",
            timbre: "Warm,Gentle,Soothing",
            genre: "Folk Pop",
            mood: "Warm/Kind",
            instrument: "Acoustic_Guitar",
            accessKey: fakeA,
            secretKey: fakeB,
            date: fixedDate
        )

        #expect(req1.httpMethod == "POST")
        #expect(req1.url?.absoluteString == "https://probe.invalid/?Action=GenSongForTime&Version=2024-08-12")
        #expect(req1.value(forHTTPHeaderField: "Host") == "probe.invalid")
        #expect(req1.value(forHTTPHeaderField: "X-Date") == "20251201T103833Z")
        #expect(req1.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let auth = try #require(req1.value(forHTTPHeaderField: "Authorization"))
        #expect(auth.contains("/20251201/cn-beijing/imagination/request"))
        #expect(auth.contains("SignedHeaders=content-type;host;x-content-sha256;x-date"))
        #expect(auth == req2.value(forHTTPHeaderField: "Authorization"))

        let body = try #require(req1.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["ModelVersion"] as? String == "v4.3")
        #expect(json["Duration"] as? Int == 30)
        #expect(json["Lang"] as? String == "Chinese")
        #expect(json["VodFormat"] as? String == "wav")
        #expect(json["Gender"] as? String == "Female")
        #expect(json["Timbre"] as? String == "Warm,Gentle,Soothing")
    }

    @Test("提交与查询响应解析")
    func responseParsing() throws {
        let submitOK = Data("""
        {"Code":0,"Message":"success","Result":{"TaskID":"task-001","PredictedWaitTime":20}}
        """.utf8)
        let submitted = try VolcMusicProbe.parseSubmitResponse(submitOK)
        #expect(submitted == VolcMusicSubmitResult(taskID: "task-001", predictedWaitTime: 20))

        let queryPending = Data("""
        {"Code":0,"Message":"success","Result":{"TaskID":"task-001","Status":1,"Progress":45}}
        """.utf8)
        #expect(try VolcMusicProbe.parseQueryResponse(queryPending) == .pending(status: 1, progress: 45))

        let queryOK = Data("""
        {"Code":0,"Message":"success","Result":{"TaskID":"task-001","Status":2,"Progress":100,"SongDetail":{"AudioUrl":"https://probe.invalid/demo.wav","Duration":31.5}}}
        """.utf8)
        #expect(try VolcMusicProbe.parseQueryResponse(queryOK) == .succeeded(
            audioURL: try #require(URL(string: "https://probe.invalid/demo.wav")),
            durationSeconds: 31.5
        ))

        let queryFail = Data("""
        {"Code":0,"Message":"success","Result":{"TaskID":"task-001","Status":3,"FailureReason":{"Code":300061,"Msg":"InputLyricsPlagiarized"}}}
        """.utf8)
        #expect(try VolcMusicProbe.parseQueryResponse(queryFail) == .failed(code: 300061, message: "InputLyricsPlagiarized"))

        let topErr = Data("""
        {"Code":200020,"Message":"InvalidSign"}
        """.utf8)
        #expect(throws: SingProbeError.serviceError(code: 200020, message: "InvalidSign")) {
            _ = try VolcMusicProbe.parseSubmitResponse(topErr)
        }
    }

    @Test("CLI 解析 sing --route volc-music 默认值与冲突校验")
    func cliParsing() throws {
        let cmd = try ProbeArguments.parse([
            "sing", "--route", "volc-music", "--out", "out-dir", "--songs", "1,2",
            "--lang", "Cantonese", "--prompt", "温柔女声",
            "--scene", "Children,Bedtime", "--genre-extra", "Chinese Folk",
            "--music-key", "G", "--kmode", "Major", "--tempo", "Andante",
        ])
        guard case .sing(let opt) = cmd else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(opt.route == .volcMusic)
        #expect(opt.endpoint == "https://open.volcengineapi.com")
        #expect(opt.akEnv == "MM_VOLC_MUSIC_AK")
        #expect(opt.skEnv == "MM_VOLC_MUSIC_SK")
        #expect(opt.billing == .postpaid)
        #expect(opt.modelVersion == "v5.0")
        #expect(opt.durationSeconds == 30)
        #expect(opt.lang == "Cantonese")
        #expect(opt.prompt == "温柔女声")
        #expect(opt.gender == "Female")
        #expect(opt.timbre == "Warm,Gentle,Soothing")
        #expect(opt.scene == "Children,Bedtime")
        #expect(opt.genreExtra == "Chinese Folk")
        #expect(opt.key == "G")
        #expect(opt.kmode == "Major")
        #expect(opt.tempo == "Andante")
        #expect(opt.songIndices == [1, 2])

        let defaultCmd = try ProbeArguments.parse([
            "sing", "--route", "volc-music", "--out", "out-dir",
        ])
        guard case .sing(let defaultOpt) = defaultCmd else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(defaultOpt.modelVersion == "v5.0")
        #expect(defaultOpt.prompt == "音色：小女孩，可爱，中国戏腔，治愈的；曲风：轻柔慢唱；伴奏：极简原声钢琴伴奏")

        let clearedCmd = try ProbeArguments.parse([
            "sing", "--route", "volc-music", "--out", "out-dir",
            "--gender", "", "--timbre", "", "--kmode", "", "--prompt", "",
        ])
        guard case .sing(let cleared) = clearedCmd else {
            Issue.record("Expected .sing command")
            return
        }
        #expect(cleared.gender == nil)
        #expect(cleared.timbre == "")
        #expect(cleared.kmode == nil)
        #expect(cleared.prompt == "")

        #expect(throws: ProbeArgumentError.invalidValue(option: "--duration", value: "20", reason: "expected an integer in 30...240")) {
            _ = try ProbeArguments.parse(["sing", "--route", "volc-music", "--out", "out-dir", "--duration", "20"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--driver is not valid with --route volc-music.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "volc-music", "--out", "out-dir", "--driver", "mock-tts"])
        }
        #expect(throws: ProbeArgumentError.conflictingOptions("--duration is only valid with --route volc-music.")) {
            _ = try ProbeArguments.parse(["sing", "--route", "a", "--driver", "mock-tts", "--out", "out-dir", "--duration", "30"])
        }
    }

    @Test("Runner 异步提交、轮询、下载与脱敏")
    func runnerEndToEnd() async throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingRunner = ProbeRunner(registry: .makeDefault())
        let missingEnv = await missingRunner.run(
            arguments: ["sing", "--route", "volc-music", "--out", dir.path, "--songs", "1"],
            environment: [:]
        )
        #expect(missingEnv.exitCode == 2)
        #expect(missingEnv.stderr == "Missing required credential environment variable 'MM_VOLC_MUSIC_AK' for route volc-music.\n")

        let wavSamples: [Int16] = [100, -200, 300, -400]
        let wavBytes = try WAVCodec.encodeWAV(AudioChunk(samples: wavSamples, sampleRate: 24_000))

        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var queries = 0
        }
        let counter = Counter()

        let fakeID = "probe" + "Id12345"
        let fakeVal = "probe" + "Val67890"
        let transport = MockHTTPTransport { request in
            let url = request.url?.absoluteString ?? ""
            if url.contains("Action=GenSongForTime") {
                let body = Data(#"{"Code":0,"Message":"success","Result":{"TaskID":"t-42","PredictedWaitTime":1}}"#.utf8)
                return HTTPDataResponse(statusCode: 200, body: body)
            }
            if url.contains("Action=QuerySong") {
                let n = counter.lock.withLock {
                    counter.queries += 1
                    return counter.queries
                }
                if n == 1 {
                    let body = Data(#"{"Code":0,"Message":"success","Result":{"TaskID":"t-42","Status":1,"Progress":50}}"#.utf8)
                    return HTTPDataResponse(statusCode: 200, body: body)
                }
                let body = Data(#"{"Code":0,"Message":"success","Result":{"TaskID":"t-42","Status":2,"Progress":100,"SongDetail":{"AudioUrl":"https://probe.invalid/s1.wav","Duration":30.0}}}"#.utf8)
                return HTTPDataResponse(statusCode: 200, body: body)
            }
            if url == "https://probe.invalid/s1.wav" {
                return HTTPDataResponse(statusCode: 200, body: wavBytes)
            }
            return HTTPDataResponse(statusCode: 404, body: Data())
        }

        let runner = ProbeRunner(registry: .makeDefault(), singHTTPTransport: transport)
        let result = await runner.run(
            arguments: [
                "sing", "--route", "volc-music",
                "--out", dir.path,
                "--songs", "1",
                "--poll-interval-s", "0.01",
                "--timeout-s", "10",
            ],
            environment: [
                "MM_VOLC_MUSIC_AK": fakeID,
                "MM_VOLC_MUSIC_SK": fakeVal,
            ]
        )

        #expect(result.exitCode == 0)
        #expect(result.stdout.contains("route-volcmusic gen p50"))
        #expect(result.stdout.contains("**Failures**: 0"))
        #expect(!result.stdout.contains(fakeID))
        #expect(!result.stdout.contains(fakeVal))
        #expect(!result.stderr.contains(fakeID))
        #expect(!result.stderr.contains(fakeVal))
        #expect(transport.requests.count == 4)

        let savedURL = dir.appendingPathComponent("route-volcmusic-song1.wav")
        #expect(FileManager.default.fileExists(atPath: savedURL.path))
        let decoded = try WAVCodec.decodePCM16MonoWAV(Data(contentsOf: savedURL))
        #expect(decoded.samples == wavSamples)
    }
}
