import Foundation
import MMCore
import MMSecurity
import Testing
import os
@testable import MMConversation

private final class ControlledClock: MMCore.Clock, @unchecked Sendable {
    private struct State {
        var now: Date
        var waiters: [CheckedContinuation<Void, Error>] = []
    }

    private let state: OSAllocatedUnfairLock<State>

    init(now: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.state = OSAllocatedUnfairLock(initialState: State(now: now))
    }

    var now: Date {
        state.withLock { $0.now }
    }

    func sleep(for duration: Duration) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                state.withLock { s in
                    s.waiters.append(continuation)
                }
            }
        } onCancel: {
            let pending = state.withLock { s -> [CheckedContinuation<Void, Error>] in
                let all = s.waiters
                s.waiters.removeAll()
                return all
            }
            for waiter in pending {
                waiter.resume(throwing: CancellationError())
            }
        }
    }

    func fireTimers(advancing seconds: TimeInterval = 30) {
        let pending = state.withLock { s -> [CheckedContinuation<Void, Error>] in
            s.now = s.now.addingTimeInterval(seconds)
            let all = s.waiters
            s.waiters.removeAll()
            return all
        }
        for waiter in pending {
            waiter.resume()
        }
    }

    var waiterCount: Int {
        state.withLock { $0.waiters.count }
    }
}

private final class StubHTTPDataTransport: HTTPDataTransport, @unchecked Sendable {
    private struct State {
        var requests: [URLRequest] = []
        var cancelledCount: Int = 0
        var handler: (@Sendable (URLRequest) async throws -> HTTPDataResponse)?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    init(handler: @escaping @Sendable (URLRequest) async throws -> HTTPDataResponse) {
        state.withLock { $0.handler = handler }
    }

    var capturedRequests: [URLRequest] {
        state.withLock { $0.requests }
    }

    var cancelledCount: Int {
        state.withLock { $0.cancelledCount }
    }

    func recordCancellation() {
        state.withLock { $0.cancelledCount += 1 }
    }

    func send(_ request: URLRequest) async throws -> HTTPDataResponse {
        let handler = state.withLock { s -> (@Sendable (URLRequest) async throws -> HTTPDataResponse)? in
            s.requests.append(request)
            return s.handler
        }
        guard let handler else {
            throw HTTPDataTransportError.invalidResponse
        }
        return try await withTaskCancellationHandler {
            try await handler(request)
        } onCancel: {
            self.recordCancellation()
        }
    }
}

private final class TelemetryRecorder: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: [TextLLMCallTelemetry]())

    func record(_ telemetry: TextLLMCallTelemetry) {
        state.withLock { $0.append(telemetry) }
    }

    var items: [TextLLMCallTelemetry] {
        state.withLock { $0 }
    }
}

@Suite("BailianTextLLMProvider")
struct BailianTextLLMProviderTests {
    private let testSecret = "sk-test-secret-do-not-leak-987654"

    @Test func endpointDerivationAndValidation() throws {
        let derived1 = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: "  wss://example.invalid/  ")
        #expect(derived1.absoluteString == "https://example.invalid/compatible-mode/v1/chat/completions")

        let derivedWithPort = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: "wss://example.invalid:8443")
        #expect(derivedWithPort.absoluteString == "https://example.invalid:8443/compatible-mode/v1/chat/completions")

        let explicitBase = try BailianTextLLMProtocol.makeChatCompletionsURL(baseURL: "https://example.invalid/compatible-mode/v1/")
        #expect(explicitBase.absoluteString == "https://example.invalid/compatible-mode/v1/chat/completions")

        let invalidRealtimeBases = [
            "",
            "   ",
            "http://example.invalid",
            "https://example.invalid",
            "wss://example.invalid/api-ws/v1/realtime",
            "wss://example.invalid?foo=bar",
            "wss://example.invalid#frag",
            "wss://user:pass@example.invalid",
            "wss://example .invalid",
            "wss://example\ninvalid",
            "wss://example.invalid\u{0007}",
            "wss://",
        ]
        for invalid in invalidRealtimeBases {
            #expect(throws: BailianTextLLMConfigurationError.self) {
                _ = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: invalid)
            }
        }

        let invalidExplicitBases = [
            "",
            "http://example.invalid/v1",
            "wss://example.invalid/v1",
            "https://example.invalid/v1/chat/completions",
            "https://example.invalid/v1/CHAT/COMPLETIONS/",
            "https://example.invalid/v1?x=1",
            "https://example.invalid/v1#frag",
            "https://user@example.invalid/v1",
            "https://example.invalid/v 1",
        ]
        for invalid in invalidExplicitBases {
            #expect(throws: BailianTextLLMConfigurationError.self) {
                _ = try BailianTextLLMProtocol.makeChatCompletionsURL(baseURL: invalid)
            }
        }

        #expect(try BailianTextLLMProtocol.normalizedModelName("  qwen3.8-flash  ") == "qwen3.8-flash")
        for invalidModel in ["", "   ", "qwen 3.8", "qwen\n3.8", "qwen\t3.8"] {
            #expect(throws: BailianTextLLMConfigurationError.invalidModelName) {
                _ = try BailianTextLLMProtocol.normalizedModelName(invalidModel)
            }
        }

        let err1 = BailianTextLLMConfigurationError.invalidEndpoint("bad")
        let err2 = BailianTextLLMConfigurationError.invalidModelName
        let err3 = BailianTextLLMConfigurationError.missingPrimarySecret
        for err in [err1, err2, err3] {
            let desc = err.errorDescription ?? ""
            #expect(!desc.isEmpty)
            #expect(!desc.contains(testSecret))
        }

        // Empty / whitespace primary secret throws missingPrimarySecret from makeRequest and BailianRealtimeDriver.
        #expect(throws: BailianTextLLMConfigurationError.missingPrimarySecret) {
            _ = try BailianTextLLMProtocol.makeRequest(
                endpointURL: derived1,
                modelName: "qwen3.8-flash",
                apiKey: "   ",
                system: "s",
                user: "u",
                timeout: .seconds(10)
            )
        }
        let driver = BailianRealtimeDriver()
        let profile = ProviderProfile(
            role: .realtimeBrain,
            name: "百炼",
            driverID: BailianRealtimeDriver.driverID,
            customEndpoint: "wss://example.invalid",
            modelName: "realtime-v1",
            memoryModelName: "qwen3.8-flash"
        )
        #expect(throws: BailianTextLLMConfigurationError.missingPrimarySecret) {
            _ = try driver.makeTextLLMProvider(
                profile: profile,
                credentials: ProviderCredentials(primarySecret: "   "),
                context: DriverBuildContext()
            )
        }
        #expect(throws: BailianTextLLMConfigurationError.missingPrimarySecret) {
            _ = try driver.makeTextLLMProvider(
                profile: profile,
                credentials: nil,
                context: DriverBuildContext()
            )
        }
    }

    #if DEBUG
    @Test(arguments: ["broken", "error", "nonEnvelope"])
    func requestPreviewUnsafeBodies(_ scenario: String) async throws {
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let ticket = preview.begin(session: UUID(), kind: "final", redact: { SecretRedactor.redact($0) })
        let handle = try #require(ticket)
        let raw = switch scenario {
        case "broken": #"{"choices":[{"message":{"reasoning_content":"PRIVATE_THOUGHT""#
        case "error": #"{"error":{"message":"PRIVATE_DETAIL"},"headers":{"extra":"PRIVATE_HEADER"},"url":"PRIVATE_ADDRESS","choices":[{"message":{"content":"PRIVATE_SERVER_BODY"}}]}"#
        default: #"{"choices":[],"other":"PRIVATE_BODY"}"#
        }
        let status = scenario == "error" ? 429 : 200
        let transport = StubHTTPDataTransport { _ in HTTPDataResponse(statusCode: status, body: Data(raw.utf8)) }
        let provider = BailianTextLLMProvider(endpointURL: URL(string: "https://example.invalid")!,
            modelName: "fixture", apiKey: testSecret, transport: transport)
        let result = try? await handle.provider(provider).completeJSON(system: "系统", user: "测试", timeout: .seconds(3))
        #expect(result == nil)
        let step = try #require(preview.batches.first?.steps.first)
        #expect(step.statusCode == status)
        #expect(step.content == nil)
        #expect(step.responseBody?.contains("PRIVATE_") != true)
        #expect(step.status != "等待响应")
    }

    @Test(arguments: [200, 429])
    func requestPreviewWire(_ status: Int) async throws {
        let preview = MemoryRequestPreview()
        preview.setEnabled(true)
        let secret = testSecret
        let handleTicket = preview.begin(session: UUID(), kind: "final", redact: {
            SecretRedactor.redact($0, secrets: [secret])
        })
        let handle = try #require(handleTicket)
        let content = #"{"share":null}"#
        let payload: [String: Any] = ["choices": [["message": ["content": content, "reasoning_content": "隐藏推理内容"]]],
                                     "echo": secret, "usage": ["total_tokens": 42]]
        let response = try JSONSerialization.data(withJSONObject: payload)
        let transport = StubHTTPDataTransport { _ in HTTPDataResponse(statusCode: status, body: response) }
        let provider = BailianTextLLMProvider(endpointURL: URL(string: "https://example.invalid/test")!,
            modelName: "fixture", apiKey: secret, transport: transport)
        let data = try? await handle.provider(provider).completeJSON(system: "系统", user: "这是一次测试", timeout: .seconds(3))
        #expect(data == (status == 200 ? Data(content.utf8) : nil))
        let step = try #require(preview.batches.first?.steps.first)
        #expect(step.statusCode == status)
        let body = try #require(step.requestBody)
        let reply = try #require(step.responseBody)
        #expect(body.contains("这是一次测试") && body.contains("response_format"))
        #expect(reply.contains("total_tokens"))
        #expect(!reply.contains("隐藏推理内容") && !reply.contains(secret))
        #expect(!body.contains("Authorization") && !body.contains("example.invalid") && !body.contains(secret))
        #expect(transport.capturedRequests.count == 1)
    }
    #endif

    @Test func requestWireContractAndHTTP200ParsingWithTelemetry() async throws {
        let innerJSON = #"{"summary":"用户今天状态不错","facts":[],"obsolete":[]}"#
        let envelope: [String: Any] = [
            "id": "chatcmpl-test",
            "choices": [
                [
                    "index": 0,
                    "message": [
                        "role": "assistant",
                        "content": innerJSON,
                        "reasoning_content": "",
                    ],
                ],
            ],
            "usage": [
                "prompt_tokens": 780,
                "completion_tokens": 142,
                "total_tokens": 922,
                "completion_tokens_details": [
                    "reasoning_tokens": 0,
                ],
            ],
        ]
        let responseBody = try JSONSerialization.data(withJSONObject: envelope)
        let transport = StubHTTPDataTransport { _ in
            HTTPDataResponse(statusCode: 200, body: responseBody)
        }
        let clock = ControlledClock()
        let telemetry = TelemetryRecorder()
        let endpoint = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: "wss://example.invalid")

        let provider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: transport,
            clock: clock,
            onTelemetry: { telemetry.record($0) },
            estimateLocalTokens: { text in text.count }
        )

        let data = try await provider.completeJSON(
            system: "sys-prompt",
            user: "user-prompt",
            timeout: .seconds(30)
        )
        #expect(data == Data(innerJSON.utf8))

        let req = try #require(transport.capturedRequests.first)
        #expect(req.httpMethod == "POST")
        #expect(req.url == endpoint)
        #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer \(testSecret)")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(req.value(forHTTPHeaderField: "Accept") == "application/json")

        let bodyData = try #require(req.httpBody)
        let bodyObj = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(Set(bodyObj.keys) == Set(["model", "messages", "response_format", "enable_thinking"]))
        #expect(bodyObj["model"] as? String == "qwen3.8-flash")
        let enableThinking = try #require(bodyObj["enable_thinking"] as? NSNumber)
        #expect(enableThinking.boolValue == false)
        let messages = try #require(bodyObj["messages"] as? [[String: String]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] == "system")
        #expect(messages[0]["content"] == "sys-prompt")
        #expect(messages[1]["role"] == "user")
        #expect(messages[1]["content"] == "user-prompt")

        let recorded = try #require(telemetry.items.first)
        #expect(recorded.httpStatus == 200)
        #expect(recorded.promptTokens == 780)
        #expect(recorded.completionTokens == 142)
        #expect(recorded.totalTokens == 922)
        #expect(recorded.reasoningTokens == 0)
        #expect(recorded.hasReasoningContent == false)
        #expect(recorded.localEstimatedTokens == ("sys-prompt\nuser-prompt").count)
        #expect(recorded.failureCategory == nil)
    }

    @Test func usageExcludesBooleansAndNegativesAndDetectsReasoningContent() throws {
        let envelopeJSON = """
        {
          "choices": [
            {
              "message": {
                "role": "assistant",
                "content": "{}",
                "reasoning_content": "thinking step"
              }
            }
          ],
          "usage": {
            "prompt_tokens": true,
            "completion_tokens": -5,
            "total_tokens": 100,
            "completion_tokens_details": {
              "reasoning_tokens": false
            }
          }
        }
        """
        let result = BailianTextLLMProtocol.parseEnvelope(Data(envelopeJSON.utf8))
        guard case let .success(parsed) = result else {
            Issue.record("Expected success parsing envelope")
            return
        }
        #expect(parsed.content == "{}")
        #expect(parsed.promptTokens == nil)
        #expect(parsed.completionTokens == nil)
        #expect(parsed.totalTokens == 100)
        #expect(parsed.reasoningTokens == nil)
        #expect(parsed.hasReasoningContent == true)
    }

    @Test func non200StatusesAndInvalidEnvelopesMapErrorsWithoutLeakingBodyOrSecrets() async throws {
        let endpoint = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: "wss://example.invalid")
        let sentinel = "SENSITIVE_SERVER_ERROR_BODY_XYZ"

        let statusCases: [(Int, TextLLMCallFailureCategory)] = [
            (400, .badRequest),
            (401, .authentication),
            (403, .permission),
            (404, .endpointOrModelNotFound),
            (429, .rateLimited),
            (500, .serverError),
            (503, .serverError),
            (418, .unexpectedHTTPStatus),
        ]

        for (code, expectedCategory) in statusCases {
            let telemetry = TelemetryRecorder()
            let transport = StubHTTPDataTransport { _ in
                HTTPDataResponse(statusCode: code, body: Data("\(sentinel) \(self.testSecret)".utf8))
            }
            let provider = BailianTextLLMProvider(
                endpointURL: endpoint,
                modelName: "qwen3.8-flash",
                apiKey: testSecret,
                transport: transport,
                clock: ControlledClock(),
                onTelemetry: { telemetry.record($0) }
            )
            do {
                _ = try await provider.completeJSON(system: "s", user: "u", timeout: .seconds(10))
                Issue.record("Expected error for HTTP \(code)")
            } catch let err as TextLLMError {
                #expect(err == .unavailable)
                let desc = String(describing: err)
                #expect(!desc.contains(sentinel))
                #expect(!desc.contains(testSecret))
            }
            let item = try #require(telemetry.items.first)
            #expect(item.httpStatus == code)
            #expect(item.failureCategory == expectedCategory)
        }

        // Invalid envelope cases
        let badEnvelopes: [(String, TextLLMCallFailureCategory)] = [
            ("not json", .invalidEnvelope),
            (#"{"choices":[]}"#, .invalidEnvelope),
            (#"{"choices":[{"message":{"role":"assistant"}}]}"#, .noContent),
            (#"{"choices":[{"message":{"role":"assistant","content":123}}]}"#, .noContent),
        ]
        for (payload, expectedCategory) in badEnvelopes {
            let telemetry = TelemetryRecorder()
            let transport = StubHTTPDataTransport { _ in
                HTTPDataResponse(statusCode: 200, body: Data(payload.utf8))
            }
            let provider = BailianTextLLMProvider(
                endpointURL: endpoint,
                modelName: "qwen3.8-flash",
                apiKey: testSecret,
                transport: transport,
                clock: ControlledClock(),
                onTelemetry: { telemetry.record($0) }
            )
            await #expect(throws: TextLLMError.invalidResponse) {
                _ = try await provider.completeJSON(system: "s", user: "u", timeout: .seconds(10))
            }
            let item = try #require(telemetry.items.first)
            #expect(item.httpStatus == 200)
            #expect(item.failureCategory == expectedCategory)
        }

        // Transport failure
        let transportTelemetry = TelemetryRecorder()
        let failingTransport = StubHTTPDataTransport { _ in
            throw HTTPDataTransportError.transportFailure("network down")
        }
        let failingProvider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: failingTransport,
            clock: ControlledClock(),
            onTelemetry: { transportTelemetry.record($0) }
        )
        await #expect(throws: TextLLMError.unavailable) {
            _ = try await failingProvider.completeJSON(system: "s", user: "u", timeout: .seconds(10))
        }
        #expect(transportTelemetry.items.first?.failureCategory == .transport)

        // Transport timedOut -> TextLLMError.timedOut & .timeout telemetry
        let transportTimeoutTelemetry = TelemetryRecorder()
        let timeoutTransport = StubHTTPDataTransport { _ in
            throw HTTPDataTransportError.timedOut
        }
        let transportTimeoutProvider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: timeoutTransport,
            clock: ControlledClock(),
            onTelemetry: { transportTimeoutTelemetry.record($0) }
        )
        await #expect(throws: TextLLMError.timedOut) {
            _ = try await transportTimeoutProvider.completeJSON(system: "s", user: "u", timeout: .seconds(10))
        }
        #expect(transportTimeoutTelemetry.items.first?.failureCategory == .timeout)

        // Transport invalidResponse -> TextLLMError.invalidResponse & .invalidEnvelope telemetry
        let transportInvalidTelemetry = TelemetryRecorder()
        let invalidRespTransport = StubHTTPDataTransport { _ in
            throw HTTPDataTransportError.invalidResponse
        }
        let transportInvalidProvider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: invalidRespTransport,
            clock: ControlledClock(),
            onTelemetry: { transportInvalidTelemetry.record($0) }
        )
        await #expect(throws: TextLLMError.invalidResponse) {
            _ = try await transportInvalidProvider.completeJSON(system: "s", user: "u", timeout: .seconds(10))
        }
        #expect(transportInvalidTelemetry.items.first?.failureCategory == .invalidEnvelope)

        // Non-positive timeout -> immediate TextLLMError.timedOut without calling transport
        for invalidTimeout in [Duration.zero, Duration.seconds(-1)] {
            let zeroTelemetry = TelemetryRecorder()
            let unusedTransport = StubHTTPDataTransport { _ in
                HTTPDataResponse(statusCode: 200, body: Data())
            }
            let zeroProvider = BailianTextLLMProvider(
                endpointURL: endpoint,
                modelName: "qwen3.8-flash",
                apiKey: testSecret,
                transport: unusedTransport,
                clock: ControlledClock(),
                onTelemetry: { zeroTelemetry.record($0) }
            )
            await #expect(throws: TextLLMError.timedOut) {
                _ = try await zeroProvider.completeJSON(system: "s", user: "u", timeout: invalidTimeout)
            }
            #expect(unusedTransport.capturedRequests.isEmpty)
            #expect(zeroTelemetry.items.first?.failureCategory == .timeout)
        }
    }

    @Test func manualClockTimeoutCancelsTransportAndExternalCancelPropagates() async throws {
        let endpoint = try BailianTextLLMProtocol.makeChatCompletionsURL(fromRealtimeServiceBase: "wss://example.invalid")

        // 1. Timeout via manual clock
        let clock = ControlledClock()
        let timeoutTelemetry = TelemetryRecorder()
        let hangingTransport = StubHTTPDataTransport { _ in
            try await Task.sleep(for: .seconds(600))
            return HTTPDataResponse(statusCode: 200, body: Data())
        }
        let provider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: hangingTransport,
            clock: clock,
            onTelemetry: { timeoutTelemetry.record($0) }
        )

        let timeoutTask = Task {
            try await provider.completeJSON(system: "s", user: "u", timeout: .seconds(30))
        }
        while clock.waiterCount == 0 {
            await Task.yield()
        }
        clock.fireTimers(advancing: 30)

        await #expect(throws: TextLLMError.timedOut) {
            _ = try await timeoutTask.value
        }
        #expect(hangingTransport.cancelledCount == 1)
        #expect(timeoutTelemetry.items.first?.failureCategory == .timeout)

        // 2. External Task cancellation
        let cancelClock = ControlledClock()
        let cancelTelemetry = TelemetryRecorder()
        let cancelTransport = StubHTTPDataTransport { _ in
            try await Task.sleep(for: .seconds(600))
            return HTTPDataResponse(statusCode: 200, body: Data())
        }
        let cancelProvider = BailianTextLLMProvider(
            endpointURL: endpoint,
            modelName: "qwen3.8-flash",
            apiKey: testSecret,
            transport: cancelTransport,
            clock: cancelClock,
            onTelemetry: { cancelTelemetry.record($0) }
        )
        let cancelTask = Task {
            try await cancelProvider.completeJSON(system: "s", user: "u", timeout: .seconds(30))
        }
        while cancelClock.waiterCount == 0 {
            await Task.yield()
        }
        cancelTask.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }
        #expect(cancelTransport.cancelledCount == 1)
        #expect(cancelTelemetry.items.first?.failureCategory == .cancelled)
    }

    @Test func providerRegistryMakeTextLLMProviderPaths() throws {
        let registry = ProviderRegistry.makeDefault()
        let creds = ProviderCredentials(primarySecret: testSecret)

        // 1. bailian-realtime + valid memoryModelName + secret -> returns BailianTextLLMProvider
        let validProfile = ProviderProfile(
            role: .realtimeBrain,
            name: "百炼实时",
            driverID: BailianRealtimeDriver.driverID,
            customEndpoint: "wss://example.invalid",
            modelName: "realtime-v1",
            memoryModelName: "qwen3.8-flash"
        )
        let provider = try registry.makeTextLLMProvider(profile: validProfile, credentials: creds)
        #expect(provider is BailianTextLLMProvider)

        // 2. memoryModelName nil or whitespace -> returns nil without error
        let noModelProfile = ProviderProfile(
            role: .realtimeBrain,
            name: "百炼无记忆模型",
            driverID: BailianRealtimeDriver.driverID,
            customEndpoint: "wss://example.invalid",
            modelName: "realtime-v1",
            memoryModelName: nil
        )
        #expect(try registry.makeTextLLMProvider(profile: noModelProfile, credentials: creds) == nil)

        let blankModelProfile = ProviderProfile(
            role: .realtimeBrain,
            name: "百炼空白记忆模型",
            driverID: BailianRealtimeDriver.driverID,
            customEndpoint: "wss://example.invalid",
            modelName: "realtime-v1",
            memoryModelName: "   "
        )
        #expect(try registry.makeTextLLMProvider(profile: blankModelProfile, credentials: creds) == nil)

        // 3. mock-realtime (not RealtimeTextLLMCapableDriver) -> returns nil even with memoryModelName
        let mockProfile = ProviderProfile(
            role: .realtimeBrain,
            name: "离线模拟",
            driverID: MockRealtimeDriver.driverID,
            memoryModelName: "qwen3.8-flash"
        )
        #expect(try registry.makeTextLLMProvider(profile: mockProfile, credentials: nil) == nil)

        // 4. bailian-realtime + non-empty memoryModelName + missing primary secret -> throws missingPrimarySecret
        #expect(throws: ProviderRegistryError.missingPrimarySecret(driverID: BailianRealtimeDriver.driverID)) {
            _ = try registry.makeTextLLMProvider(profile: validProfile, credentials: nil)
        }

        // 5. wrong role (.emotionalTTS) -> throws roleMismatch
        let ttsProfile = ProviderProfile(
            role: .emotionalTTS,
            name: "音色",
            driverID: MockTTSDriver.driverID,
            memoryModelName: "qwen3.8-flash"
        )
        #expect(throws: ProviderRegistryError.roleMismatch(expected: .realtimeBrain, actual: .emotionalTTS)) {
            _ = try registry.makeTextLLMProvider(profile: ttsProfile, credentials: creds)
        }

        // 6. unknown driver -> throws driverNotFound
        let unknownProfile = ProviderProfile(
            role: .realtimeBrain,
            name: "未知",
            driverID: "nonexistent-driver",
            memoryModelName: "qwen3.8-flash"
        )
        #expect(throws: ProviderRegistryError.driverNotFound("nonexistent-driver")) {
            _ = try registry.makeTextLLMProvider(profile: unknownProfile, credentials: creds)
        }
    }
}
