import Foundation
import Testing
@testable import MMCore
@testable import MMConversation
@testable import MMProbeCore

private final class FakeSongComposeHTTPTransport: HTTPDataTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requestCount = 0

    var requestCount: Int {
        lock.withLock { _requestCount }
    }

    func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        lock.withLock { _requestCount += 1 }
        let bodyData = request.httpBody ?? Data()
        let bodyObj = (try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any]) ?? [:]
        let messages = (bodyObj["messages"] as? [[String: Any]]) ?? []
        let userPrompt = messages.last?["content"] as? String ?? ""

        let requiredSource: String = {
            if userPrompt.contains("【必须采用的选题来源】explicit") { return "explicit" }
            if userPrompt.contains("【必须采用的选题来源】mood") { return "mood" }
            if userPrompt.contains("【必须采用的选题来源】memory") { return "memory" }
            if userPrompt.contains("【必须采用的选题来源】ambient") { return "ambient" }
            return "preference"
        }()

        let draft: [String: Any] = [
            "title": "小瓜暖歌",
            "lyrics": [
                "雨声落在火锅热气里",
                "桂花茶香飘过深夜灯火",
                "微风轻轻吹散所有疲惫",
                "小瓜一直陪在你的桌边",
            ],
            "songEmotion": "gentle",
            "tempo": "slow",
            "styleHint": "温柔慢唱",
            "introLine": "为你写了这首温暖小歌",
            "reasonLine": "想用这首歌轻轻陪着你",
            "themeSource": requiredSource,
            "themeKey": "probe.\(requiredSource).sample",
            "usedMemoryIDs": [],
        ]
        let draftString = String(data: try JSONSerialization.data(withJSONObject: draft), encoding: .utf8)!
        let envelope: [String: Any] = [
            "choices": [
                ["message": ["content": draftString]],
            ],
        ]
        let envelopeData = try JSONSerialization.data(withJSONObject: envelope)
        return HTTPDataResponse(statusCode: 200, headers: [:], body: envelopeData)
    }
}

@Suite("011 R4 作曲探针（mm-probe song-compose）")
struct SongComposeProbeTests {
    @Test("CLI 参数解析默认值与自定义过滤参数")
    func parseSongComposeOptions() throws {
        let defaultCmd = try ProbeArguments.parse(["song-compose"])
        guard case .songCompose(let defaults) = defaultCmd else {
            Issue.record("预期 .songCompose")
            return
        }
        #expect(defaults.keyEnv == "MM_MEMORY_TEXT_KEY")
        #expect(defaults.maxCalls == 20)
        #expect(defaults.timeoutSeconds == 20.0)
        #expect(defaults.onlyCaseIDs.isEmpty)
        #expect(SongComposeProbeFixtures.allCases.count == 20)

        let customCmd = try ProbeArguments.parse([
            "song-compose",
            "--only", "sc05,SC01",
            "--max-calls", "5",
            "--timeout-s", "15",
            "--key-env", "CUSTOM_SONG_KEY",
        ])
        guard case .songCompose(let custom) = customCmd else {
            Issue.record("预期 .songCompose")
            return
        }
        #expect(custom.onlyCaseIDs == ["SC01", "SC05"])
        #expect(custom.maxCalls == 5)
        #expect(custom.timeoutSeconds == 15.0)
        #expect(custom.keyEnv == "CUSTOM_SONG_KEY")

        // usageText 必须包含 song-compose 且不能包含 --key 标志
        #expect(ProbeArguments.usageText.contains("song-compose"))
        #expect(!ProbeArguments.usageText.contains("--key "))
    }

    @Test("缺少凭据环境变量返回退出码 2")
    func missingCredentialEnvReturnsExit2() async {
        let runner = ProbeRunner(songComposeTransport: FakeSongComposeHTTPTransport())
        let result = await runner.run(arguments: ["song-compose", "--only", "SC01"], environment: [:])
        #expect(result.exitCode == 2)
        #expect(result.stderr.contains("MM_MEMORY_TEXT_KEY"))
    }

    @Test("离线端到端运行子集并输出合规率、细节命中率与脱敏报告")
    func offlineEndToEndReportAndRedaction() async {
        let transport = FakeSongComposeHTTPTransport()
        let runner = ProbeRunner(songComposeTransport: transport)
        let secretValue = "probe-unit-redaction-secret-999"

        let result = await runner.run(
            arguments: ["song-compose", "--only", "SC01,SC05,SC14"],
            environment: ["MM_MEMORY_TEXT_KEY": secretValue]
        )

        #expect(result.exitCode == 0)
        #expect(transport.requestCount == 3)
        #expect(result.stdout.contains("### Song Compose Probe"))
        #expect(result.stdout.contains("SC01"))
        #expect(result.stdout.contains("SC05"))
        #expect(result.stdout.contains("SC14"))
        #expect(result.stdout.contains("Compliance Rate**: 3/3 (100.0%)"))
        #expect(result.stdout.contains("Required Source Match**: 3/3 (100.0%)"))
        // 严禁泄露密钥或原始歌词内容
        #expect(!result.stdout.contains(secretValue))
        #expect(!result.stderr.contains(secretValue))
        #expect(!result.stdout.contains("雨声落在火锅热气里"))
    }
}
