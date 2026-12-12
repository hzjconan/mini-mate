import Foundation
import Testing
@testable import MMCore
@testable import MMConversation

private final class SongTestClock: MMCore.Clock, @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(now: Date = Date(timeIntervalSince1970: 1_776_000_000)) {
        self.current = now
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }

    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

private final class ScriptedSongTextLLM: TextLLMProvider, @unchecked Sendable {
    struct Call: Sendable {
        let system: String
        let user: String
        let responseSchema: TextLLMJSONSchema?
        let timeout: Duration
    }

    private let lock = NSLock()
    private var _calls: [Call] = []
    private let handler: @Sendable (Int, Call) async throws -> Data

    var calls: [Call] {
        lock.withLock { _calls }
    }

    init(handler: @escaping @Sendable (Int, Call) async throws -> Data) {
        self.handler = handler
    }

    func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
    }

    func completeJSON(
        system: String,
        user: String,
        responseSchema: TextLLMJSONSchema?,
        timeout: Duration
    ) async throws -> Data {
        let call = Call(system: system, user: user, responseSchema: responseSchema, timeout: timeout)
        let index: Int = lock.withLock {
            let i = _calls.count
            _calls.append(call)
            return i
        }
        return try await handler(index, call)
    }
}

private final class CapturingSongHTTPTransport: HTTPDataTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private let responseBody: Data

    var requests: [URLRequest] {
        lock.withLock { _requests }
    }

    init(responseBody: Data) {
        self.responseBody = responseBody
    }

    func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        lock.withLock { _requests.append(request) }
        return HTTPDataResponse(statusCode: 200, headers: [:], body: responseBody)
    }
}

@Suite("011 文本模型作曲器（TextLLMSongComposer）")
struct TextLLMSongComposerTests {
    private let allowedID = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
    private let now = Date(timeIntervalSince1970: 1_776_000_000)

    private func makeBrief(requiredSource: SongThemeSource = .memory) -> SongBrief {
        SongBrief(
            requiredSource: requiredSource,
            candidates: [SongThemeCandidate(source: requiredSource, summary: "周末羽毛球比赛", memoryItemIDs: [allowedID])],
            moodDirection: nil,
            detailPool: ["周末羽毛球比赛"],
            allowedMemoryIDs: [allowedID],
            excludedThemeKeys: ["event.old"],
            forbiddenFragments: ["孤勇者"]
        )
    }

    private func makeContext() -> SongCompositionContext {
        SongCompositionContext(
            request: SongRequest(
                kind: .newSong,
                sourceTurnID: UUID(),
                requestTranscript: "给我唱首歌",
                userEmotion: nil,
                receivedAt: now
            ),
            now: now,
            timeZone: TimeZone(identifier: "Asia/Shanghai")!
        )
    }

    private func validDraftJSON(themeSource: String = "memory", lineCount: Int = 4) -> Data {
        let lyrics = Array(repeating: "微风轻轻吹过羽毛球场", count: lineCount)
        let object: [String: Any] = [
            "title": "球场小风",
            "lyrics": lyrics,
            "songEmotion": "happy",
            "tempo": "lively",
            "styleHint": "轻快童谣",
            "introLine": "为你写了这首球场小风",
            "reasonLine": "听说你周末要去打羽毛球比赛，我想给你打打气",
            "themeSource": themeSource,
            "themeKey": "event.badminton-match",
            "usedMemoryIDs": [allowedID.uuidString],
        ]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test("CM-1 正常一次通过并传递严格 song_draft JSON Schema")
    func composeSuccessPassesStrictSchema() async throws {
        let validData = validDraftJSON()
        let llm = ScriptedSongTextLLM { _, _ in validData }
        let composer = TextLLMSongComposer(provider: llm, clock: SongTestClock(now: now))

        let draft = try await composer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
        #expect(draft.title == "球场小风")
        #expect(draft.themeSource == .memory)
        #expect(draft.usedMemoryIDs == [allowedID])
        #expect(llm.calls.count == 1)
        #expect(llm.calls[0].responseSchema?.name == "song_draft")
        #expect(llm.calls[0].responseSchema?.strict == true)
        #expect(llm.calls[0].system.contains("原创短歌"))
        #expect(!llm.calls[0].system.contains("清唱短歌"))
    }

    @Test("CM-2 首次非法 JSON 自动重试一次并成功")
    func invalidJSONRetriesOnceAndSucceeds() async throws {
        let validData = validDraftJSON()
        let llm = ScriptedSongTextLLM { attempt, _ in
            if attempt == 0 {
                return Data("not-valid-json".utf8)
            }
            return validData
        }
        let composer = TextLLMSongComposer(provider: llm, clock: SongTestClock(now: now))

        let draft = try await composer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
        #expect(draft.title == "球场小风")
        #expect(llm.calls.count == 2)
        #expect(llm.calls[1].user.contains("上次输出不合规"))
    }

    @Test("CM-2 首次校验不通过时将违规项附带到重试提示；两次均违规抛出 validationFailed")
    func validationViolationRetriesAndFailsAfterSecondViolation() async {
        let badData = validDraftJSON(lineCount: 2)
        let llm = ScriptedSongTextLLM { _, _ in badData }
        let composer = TextLLMSongComposer(provider: llm, clock: SongTestClock(now: now))

        do {
            _ = try await composer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
            Issue.record("预期抛出 validationFailed")
        } catch let error as SongCompositionError {
            if case .validationFailed(let violations) = error {
                #expect(violations.contains(.lineCount))
            } else {
                Issue.record("预期 validationFailed，实际 \(error)")
            }
        } catch {
            Issue.record("意外错误：\(error)")
        }
        #expect(llm.calls.count == 2)
        #expect(llm.calls[1].user.contains("lineCount"))
    }

    @Test("CM-3 共享 20 秒总预算：首次耗时 12 秒后重试仅剩约 8 秒")
    func sharedDeadlineBudgetAcrossRetry() async throws {
        let clock = SongTestClock(now: now)
        let badData = validDraftJSON(lineCount: 2)
        let goodData = validDraftJSON(lineCount: 4)
        let llm = ScriptedSongTextLLM { attempt, _ in
            if attempt == 0 {
                clock.advance(by: 12.0)
                return badData
            }
            return goodData
        }
        let composer = TextLLMSongComposer(provider: llm, clock: clock)

        _ = try await composer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
        #expect(llm.calls.count == 2)
        #expect(llm.calls[0].timeout == .seconds(20))
        let secondTimeoutSeconds = Double(llm.calls[1].timeout.components.seconds)
            + Double(llm.calls[1].timeout.components.attoseconds) / 1e18
        #expect(secondTimeoutSeconds >= 7.5 && secondTimeoutSeconds <= 8.5)
    }

    @Test("CM-3 超时与取消映射为对应 SongCompositionError")
    func timeoutAndCancellationMapping() async {
        let timeoutLLM = ScriptedSongTextLLM { _, _ in throw TextLLMError.timedOut }
        let timeoutComposer = TextLLMSongComposer(provider: timeoutLLM, clock: SongTestClock(now: now))
        do {
            _ = try await timeoutComposer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
            Issue.record("预期抛出 timedOut")
        } catch let error as SongCompositionError {
            #expect(error == .timedOut)
        } catch {
            Issue.record("意外错误：\(error)")
        }

        let cancelLLM = ScriptedSongTextLLM { _, _ in throw CancellationError() }
        let cancelComposer = TextLLMSongComposer(provider: cancelLLM, clock: SongTestClock(now: now))
        do {
            _ = try await cancelComposer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
            Issue.record("预期抛出 cancelled")
        } catch let error as SongCompositionError {
            #expect(error == .cancelled)
        } catch {
            Issue.record("意外错误：\(error)")
        }
    }

    @Test("BailianTextLLMProvider 透传自定义 responseSchema，缺省保持 memory_extraction 不变")
    func bailianProviderResponseSchemaPassthroughAndDefault() async throws {
        let envelope: [String: Any] = [
            "choices": [
                ["message": ["content": "{\"ok\":true}"]],
            ],
        ]
        let body = try JSONSerialization.data(withJSONObject: envelope)
        let transport = CapturingSongHTTPTransport(responseBody: body)
        let provider = BailianTextLLMProvider(
            endpointURL: URL(string: "https://example.invalid/compatible-mode/v1/chat/completions")!,
            modelName: "qwen3.8-flash",
            apiKey: "test-unit-token",
            transport: transport,
            clock: SongTestClock(now: now)
        )

        // 1. 缺省 3 参调用 -> memory_extraction
        _ = try await provider.completeJSON(system: "sys", user: "usr", timeout: .seconds(10))
        // 2. 自定义 responseSchema -> song_draft
        _ = try await provider.completeJSON(
            system: "sys",
            user: "usr",
            responseSchema: TextLLMSongComposer.responseSchema(),
            timeout: .seconds(10)
        )

        #expect(transport.requests.count == 2)
        let req0 = try JSONSerialization.jsonObject(with: transport.requests[0].httpBody!) as! [String: Any]
        let fmt0 = (req0["response_format"] as! [String: Any])["json_schema"] as! [String: Any]
        #expect(fmt0["name"] as? String == "memory_extraction")

        let req1 = try JSONSerialization.jsonObject(with: transport.requests[1].httpBody!) as! [String: Any]
        let fmt1 = (req1["response_format"] as! [String: Any])["json_schema"] as! [String: Any]
        #expect(fmt1["name"] as? String == "song_draft")
        #expect(fmt1["strict"] as? Bool == true)
    }

    @Test("T049 renderUserPrompt 展示候选标准主题键与近期已唱歌名")
    func renderUserPromptIncludesCanonicalThemeKeyAndRecentTitles() {
        let brief = SongBrief(
            requiredSource: .memory,
            candidates: [
                SongThemeCandidate(
                    source: .memory,
                    summary: "周末羽毛球比赛",
                    memoryItemIDs: [allowedID],
                    themeKey: "sport.badminton"
                ),
            ],
            detailPool: ["周末羽毛球比赛"],
            allowedMemoryIDs: [allowedID],
            excludedThemeKeys: ["pet.tuanzi"],
            recentSongTitles: ["橘猫团子", "窗边暖阳"]
        )
        let prompt = TextLLMSongComposer.renderUserPrompt(brief: brief, context: makeContext())
        #expect(prompt.contains("标准主题键：sport.badminton"))
        #expect(prompt.contains("橘猫团子、窗边暖阳"))
    }

    @Test("T049 nonChinese 重试提示明确指出具体含英文字段并引导纯中文改写")
    func nonChineseRetryPointsOutOffendingFieldsAndSucceeds() async throws {
        let badObject: [String: Any] = [
            "title": "球场小风",
            "lyrics": Array(repeating: "微风轻轻吹过羽毛球场", count: 4),
            "songEmotion": "happy",
            "tempo": "lively",
            "styleHint": "轻快童谣",
            "introLine": "为你写了这首 AI 小歌",
            "reasonLine": "看到你在做 Swift 项目，我想给你打打气",
            "themeSource": "memory",
            "themeKey": "event.badminton-match",
            "usedMemoryIDs": [allowedID.uuidString],
        ]
        let badData = try JSONSerialization.data(withJSONObject: badObject)
        let goodData = validDraftJSON()

        let llm = ScriptedSongTextLLM { attempt, _ in
            attempt == 0 ? badData : goodData
        }
        let composer = TextLLMSongComposer(provider: llm, clock: SongTestClock(now: now))

        let draft = try await composer.compose(makeBrief(), context: makeContext(), timeout: .seconds(20))
        #expect(draft.title == "球场小风")
        #expect(llm.calls.count == 2)
        #expect(llm.calls[0].system.contains("title、lyrics、introLine、reasonLine"))
        #expect(llm.calls[1].user.contains("nonChinese"))
        #expect(llm.calls[1].user.contains("introLine、reasonLine"))
    }
}
