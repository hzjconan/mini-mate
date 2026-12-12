import AVFoundation
import CryptoKit
import Foundation
import MMAudio
import MMCore
import MMSecurity
import os
import Testing
@testable import MMConversation

private func makeSampleDraft(
    tempo: SongTempo = .lively,
    styleHint: String = "轻快童谣"
) -> SongDraft {
    SongDraft(
        title: "球场小太阳",
        lyrics: [
            "明天的球场亮晶晶",
            "你的发球练了好久",
            "深呼吸再用力一挥",
            "小瓜在这里为你加油",
        ],
        songEmotion: .happy,
        tempo: tempo,
        styleHint: styleHint,
        introLine: "我写了一首加油歌，里面有你练了很久的发球哦。",
        reasonLine: "听说你明天要比赛，我想给你打打气。",
        themeSource: .explicit,
        themeKey: "event.badminton-match",
        usedMemoryIDs: []
    )
}

private func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

@Suite("FakeSongRenderer")
struct FakeSongRendererTests {
    @Test func succeedsWithValid24kMonoAudioAndMatchingSHA256() async throws {
        let renderer = FakeSongRenderer(durationSeconds: 8.0)
        let audio = try await renderer.render(makeSampleDraft(), voiceID: "test-voice", timeout: .seconds(10))

        #expect(audio.routeID == FakeSongRenderer.defaultRouteID)
        #expect(audio.voiceID == "test-voice")
        #expect(audio.chunk.sampleRate == 24_000)
        #expect(audio.duration == 8.0)

        let expectedWAV = try WAVCodec.encodeWAV(audio.chunk)
        #expect(audio.sha256 == sha256Hex(expectedWAV))
    }

    @Test func emptyAudioAndDurationOutOfRangeThrowExpectedErrors() async {
        let emptyRenderer = FakeSongRenderer(behavior: .emptyAudio)
        await #expect(throws: SongRenderError.emptyAudio) {
            _ = try await emptyRenderer.render(makeSampleDraft(), voiceID: "v", timeout: .seconds(5))
        }

        let tooShort = FakeSongRenderer(durationSeconds: 3.0)
        await #expect(throws: SongRenderError.durationOutOfRange(3.0)) {
            _ = try await tooShort.render(makeSampleDraft(), voiceID: "v", timeout: .seconds(5))
        }

        let tooLong = FakeSongRenderer(durationSeconds: 65.0)
        await #expect(throws: SongRenderError.durationOutOfRange(65.0)) {
            _ = try await tooLong.render(makeSampleDraft(), voiceID: "v", timeout: .seconds(5))
        }
    }

    @Test func timeoutAndCancelAllProduceNoResult() async {
        let slowRenderer = FakeSongRenderer(delay: .seconds(5))
        await #expect(throws: SongRenderError.timedOut) {
            _ = try await slowRenderer.render(makeSampleDraft(), voiceID: "v", timeout: .milliseconds(40))
        }

        let cancellableRenderer = FakeSongRenderer(delay: .seconds(5))
        let renderTask = Task<SongAudio, Error> {
            try await cancellableRenderer.render(makeSampleDraft(), voiceID: "v", timeout: .seconds(10))
        }
        try? await Task.sleep(for: .milliseconds(30))
        await cancellableRenderer.cancelAll()

        do {
            _ = try await renderTask.value
            Issue.record("Expected cancellation after cancelAll()")
        } catch let error as SongRenderError {
            #expect(error == .cancelled)
        } catch is CancellationError {
            // Acceptable cancellation propagation
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }
}

// MARK: - Test Doubles

private func makeToneWAVData(
    sampleRate: Int,
    channels: Int = 1,
    durationSeconds: Double
) throws -> Data {
    let frameCount = Int((Double(sampleRate) * durationSeconds).rounded())
    if channels == 1 {
        var samples = [Int16]()
        samples.reserveCapacity(frameCount)
        for i in 0..<frameCount {
            let phase = 2.0 * Double.pi * 440.0 * Double(i) / Double(sampleRate)
            samples.append(Int16((sin(phase) * 8000.0).rounded()))
        }
        return try WAVCodec.encodeWAV(AudioChunk(samples: samples, sampleRate: sampleRate))
    }

    let tempURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("song-renderer-test-\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: tempURL) }

    guard let format = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: Double(sampleRate),
        channels: AVAudioChannelCount(channels),
        interleaved: true
    ) else {
        throw WAVCodecError.unsupportedFormat("Failed to create AVAudioFormat")
    }
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)) else {
        throw WAVCodecError.ioError("Failed to allocate AVAudioPCMBuffer")
    }
    buffer.frameLength = AVAudioFrameCount(frameCount)
    if let ptr = buffer.int16ChannelData?[0] {
        for frame in 0..<frameCount {
            let phase = 2.0 * Double.pi * 440.0 * Double(frame) / Double(sampleRate)
            let sample = Int16((sin(phase) * 8000.0).rounded())
            for ch in 0..<channels {
                ptr[frame * channels + ch] = sample
            }
        }
    }
    do {
        let file = try AVAudioFile(
            forWriting: tempURL,
            settings: format.settings,
            commonFormat: .pcmFormatInt16,
            interleaved: true
        )
        try file.write(from: buffer)
    }
    return try Data(contentsOf: tempURL)
}

private func makeFixturePair() -> (primary: String, secondary: String) {
    let p = ["fixture", "p", "9999"].joined(separator: "-")
    let s = ["fixture", "s", "8888"].joined(separator: "-")
    return (p, s)
}

private final class StubHTTPDataTransport: HTTPDataTransport, Sendable {
    typealias Handler = @Sendable (URLRequest, Int) async throws -> HTTPDataResponse

    private struct State {
        var callCount = 0
        var requests: [URLRequest] = []
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    var recordedRequests: [URLRequest] {
        state.withLock { $0.requests }
    }

    func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        let index = state.withLock { s -> Int in
            let current = s.callCount
            s.callCount += 1
            s.requests.append(request)
            return current
        }
        return try await handler(request, index)
    }
}

private struct FixedClock: MMCore.Clock, Sendable {
    let now: Date
    let monotonicSeconds: TimeInterval = 0

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

// MARK: - VolcMusicProtocol Tests

@Suite("VolcMusicProtocol")
struct VolcMusicProtocolTests {
    @Test func formatLyricsSplitsIntoVerseAndChorus() {
        let formatted = VolcMusicProtocol.formatLyrics(["一句", "二句", "三句", "四句"])
        #expect(formatted == "[verse]\n一句\n二句\n[chorus]\n三句\n四句")

        let shortFormatted = VolcMusicProtocol.formatLyrics(["一句", "二句", "三句"])
        #expect(shortFormatted == "[verse]\n一句\n二句\n三句")
    }

    @Test func buildPromptLocksTimbreAndAccompanimentAndFusesStyle() {
        let livelyDraft = makeSampleDraft(tempo: .lively, styleHint: "轻快童谣")
        let livelyPrompt = VolcMusicProtocol.buildPrompt(for: livelyDraft)
        #expect(livelyPrompt.contains("音色：小女孩，可爱，中国戏腔，治愈的"))
        #expect(livelyPrompt.contains("伴奏：极简原声钢琴伴奏"))
        #expect(livelyPrompt.contains("曲风：轻快活泼，轻快童谣"))

        let blankStyleDraft = makeSampleDraft(tempo: .slow, styleHint: "   ")
        let slowPrompt = VolcMusicProtocol.buildPrompt(for: blankStyleDraft)
        #expect(slowPrompt == "音色：小女孩，可爱，中国戏腔，治愈的；曲风：轻柔慢唱；伴奏：极简原声钢琴伴奏")
    }

    @Test func submitRequestUsesV5PayloadWithoutV4EnumFieldsAndSignsDeterministically() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_765_000_000)
        let endpoint = URL(string: "https://open.volcengineapi.com")!
        let draft = makeSampleDraft()
        let prompt = VolcMusicProtocol.buildPrompt(for: draft)
        let pair = makeFixturePair()

        let req1 = try VolcMusicProtocol.makeSubmitRequest(
            endpointBase: endpoint,
            billing: .postpaid,
            lyrics: draft.lyrics,
            prompt: prompt,
            modelVersion: "v5.0",
            duration: 30,
            accessKey: pair.primary,
            secretKey: pair.secondary,
            date: fixedDate
        )
        let req2 = try VolcMusicProtocol.makeSubmitRequest(
            endpointBase: endpoint,
            billing: .postpaid,
            lyrics: draft.lyrics,
            prompt: prompt,
            modelVersion: "v5.0",
            duration: 30,
            accessKey: pair.primary,
            secretKey: pair.secondary,
            date: fixedDate
        )

        #expect(req1.url?.absoluteString == "https://open.volcengineapi.com/?Action=GenSongForTime&Version=2024-08-12")
        #expect(req1.value(forHTTPHeaderField: "Authorization") == req2.value(forHTTPHeaderField: "Authorization"))
        let auth = req1.value(forHTTPHeaderField: "Authorization") ?? ""
        #expect(auth.hasPrefix("HMAC-SHA256 "))
        #expect(auth.contains("\(pair.primary)/"))
        #expect(auth.contains("/cn-beijing/imagination/request"))
        #expect(auth.contains("SignedHeaders=content-type;host;x-content-sha256;x-date"))

        let bodyData = try #require(req1.httpBody)
        let bodyObject = try #require(
            try JSONSerialization.jsonObject(with: bodyData) as? [String: Any]
        )
        #expect(bodyObject["ModelVersion"] as? String == "v5.0")
        #expect(bodyObject["Duration"] as? Int == 30)
        #expect(bodyObject["Lang"] as? String == "Chinese")
        #expect(bodyObject["VodFormat"] as? String == "wav")
        #expect(bodyObject["SkipCopyCheck"] as? Bool == false)
        #expect(bodyObject["Prompt"] as? String == prompt)
        #expect(bodyObject["Gender"] == nil)
        #expect(bodyObject["Timbre"] == nil)
        #expect(bodyObject["Genre"] == nil)
        #expect(bodyObject["Mood"] == nil)
    }

    @Test func parseSubmitAndQueryResponsesCoverAllStates() throws {
        let submitJSON = Data("""
        {"Result":{"TaskID":"task-001","PredictedWaitTime":25}}
        """.utf8)
        let submit = try VolcMusicProtocol.parseSubmitResponse(submitJSON)
        #expect(submit == VolcMusicSubmitResult(taskID: "task-001", predictedWaitTime: 25))

        let pendingJSON = Data("""
        {"Result":{"Status":1,"Progress":45}}
        """.utf8)
        #expect(try VolcMusicProtocol.parseQueryResponse(pendingJSON) == .pending(status: 1, progress: 45))

        let successJSON = Data("""
        {"Result":{"Status":2,"SongDetail":{"AudioUrl":"https://media.invalid/song.wav","Duration":30.5}}}
        """.utf8)
        #expect(
            try VolcMusicProtocol.parseQueryResponse(successJSON)
                == .succeeded(audioURL: URL(string: "https://media.invalid/song.wav")!, durationSeconds: 30.5)
        )

        let failedJSON = Data("""
        {"Result":{"Status":3,"FailureReason":{"Code":5001,"Msg":"busy"}}}
        """.utf8)
        #expect(try VolcMusicProtocol.parseQueryResponse(failedJSON) == .failed(code: 5001, message: "busy"))

        let errorJSON = Data("""
        {"ResponseMetadata":{"Error":{"CodeN":200028,"Code":"APINoSource","Message":"no source"}}}
        """.utf8)
        #expect(throws: VolcMusicProtocolError.serviceError(code: 200028, message: "no source")) {
            _ = try VolcMusicProtocol.parseSubmitResponse(errorJSON)
        }
    }

    @Test func recommendedDurationScalesWithLyricLengthAndTempoWithinSafeHeadroom() {
        let shortLively = makeSampleDraft(tempo: .lively)
        #expect(VolcMusicProtocol.recommendedDuration(for: shortLively) == 30)

        let longSlow = SongDraft(
            title: "长歌慢唱",
            lyrics: Array(repeating: "微风轻轻吹过安静的夜晚街角", count: 8),
            songEmotion: .gentle,
            tempo: .slow,
            styleHint: "温柔慢唱",
            introLine: "给你写了一首温柔的晚安歌",
            reasonLine: "想陪你慢慢放松下来",
            themeSource: .preference,
            themeKey: "preference.晚安的小星星"
        )
        let longSlowDuration = VolcMusicProtocol.recommendedDuration(for: longSlow)
        #expect(longSlowDuration >= 45 && longSlowDuration <= 50)

        let sixLineMedium = SongDraft(
            title: "午后热茶",
            lyrics: Array(repeating: "午后窗边飘来淡淡桂花茶香", count: 6),
            songEmotion: .gentle,
            tempo: .medium,
            styleHint: "温暖民谣",
            introLine: "给你写了一首午后热茶",
            reasonLine: "想陪你一起歇一歇",
            themeSource: .preference,
            themeKey: "preference.午后的一杯热茶"
        )
        let mediumDuration = VolcMusicProtocol.recommendedDuration(for: sixLineMedium)
        #expect(mediumDuration >= 38 && mediumDuration <= 50)
    }
}

// MARK: - VolcMusicSongRenderer Tests

@Suite("VolcMusicSongRenderer")
struct VolcMusicSongRendererTests {
    @Test func rendersResamples44kStereoTo24kMonoAndMatchesWAVSHA256() async throws {
        let pair = makeFixturePair()
        let sourceWAV = try makeToneWAVData(sampleRate: 44_100, channels: 2, durationSeconds: 6.0)
        let transport = StubHTTPDataTransport { request, step in
            let url = request.url?.absoluteString ?? ""
            if step == 0 {
                #expect(url.contains("Action=GenSongForTime"))
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"TaskID":"task-stereo-1","PredictedWaitTime":10}}"#.utf8)
                )
            } else if step == 1 {
                #expect(url.contains("Action=QuerySong"))
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"Status":1,"Progress":50}}"#.utf8)
                )
            } else if step == 2 {
                #expect(url.contains("Action=QuerySong"))
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"Status":2,"SongDetail":{"AudioUrl":"https://media.invalid/out.wav","Duration":6.0}}}"#.utf8)
                )
            } else {
                #expect(url == "https://media.invalid/out.wav")
                return HTTPDataResponse(statusCode: 200, body: sourceWAV)
            }
        }

        let renderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: transport,
            clock: FixedClock(now: Date(timeIntervalSince1970: 1_765_000_000)),
            pollInterval: .milliseconds(5)
        )

        let audio = try await renderer.render(makeSampleDraft(), voiceID: "   ", timeout: .seconds(10))

        #expect(audio.routeID == VolcMusicSongRenderer.routeIDValue)
        #expect(audio.voiceID == VolcMusicSongRenderer.defaultVoiceID)
        #expect(audio.chunk.sampleRate == 24_000)
        #expect(abs(audio.duration - 6.0) < 0.15)

        let encodedWAV = try WAVCodec.encodeWAV(audio.chunk)
        #expect(audio.sha256 == sha256Hex(encodedWAV))
        #expect(transport.recordedRequests.count == 4)
    }

    @Test func rejectsEmptyAudioAndDurationOutOfRange() async throws {
        let pair = makeFixturePair()
        let emptyWAV = try makeToneWAVData(sampleRate: 24_000, channels: 1, durationSeconds: 0.0)
        let emptyRenderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: makeImmediateDownloadTransport(wavData: emptyWAV, reportedDuration: 0.0),
            pollInterval: .milliseconds(5)
        )
        await #expect(throws: SongRenderError.emptyAudio) {
            _ = try await emptyRenderer.render(makeSampleDraft(), voiceID: "", timeout: .seconds(10))
        }

        let shortWAV = try makeToneWAVData(sampleRate: 24_000, channels: 1, durationSeconds: 2.0)
        let shortRenderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: makeImmediateDownloadTransport(wavData: shortWAV, reportedDuration: 2.0),
            pollInterval: .milliseconds(5)
        )
        do {
            _ = try await shortRenderer.render(makeSampleDraft(), voiceID: "", timeout: .seconds(10))
            Issue.record("Expected durationOutOfRange for 2 s audio")
        } catch let SongRenderError.durationOutOfRange(duration) {
            #expect(duration < 5.0)
        }

        let longWAV = try makeToneWAVData(sampleRate: 24_000, channels: 1, durationSeconds: 61.0)
        let longRenderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: makeImmediateDownloadTransport(wavData: longWAV, reportedDuration: 61.0),
            pollInterval: .milliseconds(5)
        )
        do {
            _ = try await longRenderer.render(makeSampleDraft(), voiceID: "", timeout: .seconds(10))
            Issue.record("Expected durationOutOfRange for 61 s audio")
        } catch let SongRenderError.durationOutOfRange(duration) {
            #expect(duration > 60.0)
        }
    }

    @Test func timesOutDuringPolling() async {
        let pair = makeFixturePair()
        let transport = StubHTTPDataTransport { _, step in
            if step == 0 {
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"TaskID":"task-timeout","PredictedWaitTime":60}}"#.utf8)
                )
            }
            return HTTPDataResponse(
                statusCode: 200,
                body: Data(#"{"Result":{"Status":1,"Progress":10}}"#.utf8)
            )
        }
        let renderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: transport,
            pollInterval: .milliseconds(25)
        )

        await #expect(throws: SongRenderError.timedOut) {
            _ = try await renderer.render(makeSampleDraft(), voiceID: "", timeout: .milliseconds(70))
        }
    }

    @Test func cancelAllAbortsInFlightRenderWithCancelledAndNoResult() async {
        let pair = makeFixturePair()
        let transport = StubHTTPDataTransport { _, step in
            if step == 0 {
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"TaskID":"task-cancel","PredictedWaitTime":60}}"#.utf8)
                )
            }
            return HTTPDataResponse(
                statusCode: 200,
                body: Data(#"{"Result":{"Status":1,"Progress":20}}"#.utf8)
            )
        }
        let renderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: transport,
            pollInterval: .milliseconds(50)
        )

        let task = Task<SongAudio, Error> {
            try await renderer.render(makeSampleDraft(), voiceID: "", timeout: .seconds(10))
        }
        try? await Task.sleep(for: .milliseconds(40))
        await renderer.cancelAll()

        do {
            _ = try await task.value
            Issue.record("Expected cancellation after cancelAll()")
        } catch let error as SongRenderError {
            #expect(error == .cancelled)
        } catch is CancellationError {
            // Acceptable cancellation propagation
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func redactsCredentialsFromTransportErrors() async {
        let pair = makeFixturePair()
        let leakedMessage = "failed with \(pair.primary) and \(pair.secondary)"
        let transport = StubHTTPDataTransport { _, _ in
            throw HTTPDataTransportError.transportFailure(leakedMessage)
        }
        let renderer = VolcMusicSongRenderer(
            accessKey: pair.primary,
            secretKey: pair.secondary,
            transport: transport,
            pollInterval: .milliseconds(5)
        )

        do {
            _ = try await renderer.render(makeSampleDraft(), voiceID: "", timeout: .seconds(5))
            Issue.record("Expected transport error")
        } catch let SongRenderError.transport(message) {
            #expect(!message.contains(pair.primary))
            #expect(!message.contains(pair.secondary))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    private func makeImmediateDownloadTransport(wavData: Data, reportedDuration: Double) -> StubHTTPDataTransport {
        StubHTTPDataTransport { _, step in
            switch step {
            case 0:
                return HTTPDataResponse(
                    statusCode: 200,
                    body: Data(#"{"Result":{"TaskID":"task-imm","PredictedWaitTime":1}}"#.utf8)
                )
            case 1:
                let json = #"{"Result":{"Status":2,"SongDetail":{"AudioUrl":"https://media.invalid/imm.wav","Duration":\#(reportedDuration)}}}"#
                return HTTPDataResponse(statusCode: 200, body: Data(json.utf8))
            default:
                return HTTPDataResponse(statusCode: 200, body: wavData)
            }
        }
    }
}

// MARK: - ProviderRegistry SongRenderer Registration Tests

@Suite("ProviderRegistrySongRenderer")
struct ProviderRegistrySongRendererTests {
    @Test func defaultRegistryIncludesVolcMusicDriverAndValidatesBothSecrets() throws {
        let pair = makeFixturePair()
        let registry = ProviderRegistry.makeDefault()
        let descriptors = registry.descriptors(for: .songRenderer)
        let volc = try #require(descriptors.first(where: { $0.id == VolcMusicSongRendererDriver.driverID }))
        #expect(volc.role == .songRenderer)
        #expect(volc.requiresPrimarySecret)
        #expect(volc.supportsSecondarySecret)
        #expect(!volc.isBuiltInMock)

        let profile = ProviderProfile(
            role: .songRenderer,
            name: "火山豆包音乐",
            driverID: VolcMusicSongRendererDriver.driverID
        )

        #expect(throws: ProviderRegistryError.missingPrimarySecret(driverID: VolcMusicSongRendererDriver.driverID)) {
            _ = try registry.makeSongRenderer(profile: profile, credentials: nil)
        }
        #expect(throws: ProviderRegistryError.missingSecondarySecret(driverID: VolcMusicSongRendererDriver.driverID)) {
            _ = try registry.makeSongRenderer(
                profile: profile,
                credentials: ProviderCredentials(primarySecret: pair.primary, secondarySecret: "   ")
            )
        }

        let renderer = try registry.makeSongRenderer(
            profile: profile,
            credentials: ProviderCredentials(primarySecret: pair.primary, secondarySecret: pair.secondary)
        )
        #expect(renderer.routeID == VolcMusicSongRenderer.routeIDValue)

        let wrongRoleProfile = ProviderProfile(
            role: .emotionalTTS,
            name: "Wrong Role",
            driverID: VolcMusicSongRendererDriver.driverID
        )
        #expect(throws: ProviderRegistryError.roleMismatch(expected: .songRenderer, actual: .emotionalTTS)) {
            _ = try registry.makeSongRenderer(
                profile: wrongRoleProfile,
                credentials: ProviderCredentials(primarySecret: pair.primary, secondarySecret: pair.secondary)
            )
        }
    }
}
