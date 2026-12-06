import Foundation
import MMConversation
import os
import Testing
@testable import MMCore
@testable import MMMemory
@testable import MMProbeCore

@Suite("MemoryTextProbeTests")
struct MemoryTextProbeTests {
    // MARK: - Deterministic infrastructure

    private final class ManualClock: MMCore.Clock, @unchecked Sendable {
        private struct Waiter {
            let target: TimeInterval
            let continuation: CheckedContinuation<Void, any Error>
        }
        private struct State {
            var now: TimeInterval = 1_000
            var waiters: [UUID: Waiter] = [:]
            var sleepRequests: [TimeInterval] = []
            var cancelledWaiterIDs: Set<UUID> = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State())

        var now: Date {
            Date(timeIntervalSince1970: state.withLock { $0.now })
        }

        var sleepRequests: [TimeInterval] {
            state.withLock { $0.sleepRequests }
        }

        func hasSleepRequest(_ seconds: TimeInterval, tolerance: TimeInterval = 0.001) -> Bool {
            state.withLock { s in
                s.waiters.values.contains { abs($0.target - (s.now + seconds)) <= tolerance }
            }
        }

        func sleep(for duration: Duration) async throws {
            let seconds = Self.seconds(from: duration)
            guard seconds > 0 else { return }
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    enum Registration {
                        case resumeImmediately
                        case resumeCancellation
                        case waiting
                    }
                    let registration = state.withLock { s -> Registration in
                        s.sleepRequests.append(seconds)
                        if s.cancelledWaiterIDs.remove(id) != nil {
                            return .resumeCancellation
                        }
                        let target = s.now + seconds
                        if target <= s.now + 1e-12 {
                            return .resumeImmediately
                        }
                        s.waiters[id] = Waiter(target: target, continuation: continuation)
                        return .waiting
                    }
                    switch registration {
                    case .resumeImmediately:
                        continuation.resume()
                    case .resumeCancellation:
                        continuation.resume(throwing: CancellationError())
                    case .waiting:
                        break
                    }
                }
            } onCancel: {
                let waiter = state.withLock { s -> Waiter? in
                    if let waiter = s.waiters.removeValue(forKey: id) {
                        return waiter
                    }
                    s.cancelledWaiterIDs.insert(id)
                    return nil
                }
                waiter?.continuation.resume(throwing: CancellationError())
            }
        }

        func advance(by seconds: TimeInterval) {
            let ready = state.withLock { s -> [Waiter] in
                s.now += seconds
                let ids = s.waiters.filter { $0.value.target <= s.now + 1e-12 }.map(\.key)
                return ids.compactMap { s.waiters.removeValue(forKey: $0) }
            }
            for waiter in ready {
                waiter.continuation.resume()
            }
        }

        private static func seconds(from duration: Duration) -> TimeInterval {
            let components = duration.components
            return TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
        }
    }

    private enum FakeStep: Sendable {
        case respond(MemoryTextHTTPResponse)
        case fail
        case hang
    }

    private enum FakeTransportError: Error {
        case scriptedFailure
    }

    private final class FakeTransport: MemoryTextHTTPTransport, @unchecked Sendable {
        private struct State {
            var steps: [FakeStep]
            var requests: [URLRequest] = []
            var cancellationCount = 0
            var hanging: [UUID: CheckedContinuation<Void, any Error>] = [:]
            var cancelledHangIDs: Set<UUID> = []
        }

        private let state = OSAllocatedUnfairLock(initialState: State(steps: []))

        init(steps: [FakeStep]) {
            state.withLock { $0.steps = steps }
        }

        var sendCount: Int {
            state.withLock { $0.requests.count }
        }

        var requests: [URLRequest] {
            state.withLock { $0.requests }
        }

        var cancellationCount: Int {
            state.withLock { $0.cancellationCount }
        }

        func send(_ request: URLRequest) async throws -> MemoryTextHTTPResponse {
            let index = state.withLock { s -> Int in
                s.requests.append(request)
                return s.requests.count - 1
            }
            let step = state.withLock { s -> FakeStep in
                if index < s.steps.count { return s.steps[index] }
                if let last = s.steps.last { return last }
                return .fail
            }
            switch step {
            case .respond(let response):
                return response
            case .fail:
                throw FakeTransportError.scriptedFailure
            case .hang:
                let id = UUID()
                try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                        enum Registration {
                            case waiting
                            case cancelImmediately
                        }
                        let registration = state.withLock { s -> Registration in
                            if s.cancelledHangIDs.remove(id) != nil {
                                return .cancelImmediately
                            }
                            s.hanging[id] = continuation
                            return .waiting
                        }
                        if case .cancelImmediately = registration {
                            continuation.resume(throwing: CancellationError())
                        }
                    }
                } onCancel: {
                    let action = state.withLock { s -> (continuation: CheckedContinuation<Void, any Error>?, countCancellation: Bool) in
                        if let continuation = s.hanging.removeValue(forKey: id) {
                            s.cancellationCount += 1
                            return (continuation, true)
                        }
                        if !s.cancelledHangIDs.contains(id) {
                            s.cancelledHangIDs.insert(id)
                            s.cancellationCount += 1
                            return (nil, true)
                        }
                        return (nil, false)
                    }
                    action.continuation?.resume(throwing: CancellationError())
                }
                throw CancellationError()
            }
        }
    }

    private func spinUntil(
        maxIterations: Int = 20_000,
        _ condition: @Sendable () -> Bool
    ) async -> Bool {
        for _ in 0..<maxIterations {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    private let fakeKey = "memory-text-clearly-fake-key"

    private func makeOptions(
        maxCalls: Int = 25,
        timeoutSeconds: Double = 30,
        only: [MemoryTextProbeID] = [],
        thinkingMode: MemoryTextThinkingMode = .providerDefault,
        promptVariant: MemoryTextPromptVariant = .production
    ) -> MemoryTextProbeOptions {
        MemoryTextProbeOptions(
            baseURL: MemoryTextProbePlan.defaultBaseURL,
            model: MemoryTextProbePlan.defaultModel,
            keyEnv: "MM_MEMORY_TEXT_KEY",
            maxCalls: maxCalls,
            timeoutSeconds: timeoutSeconds,
            onlyProbeIDs: only,
            thinkingMode: thinkingMode,
            promptVariant: promptVariant
        )
    }

    private func jsonString(_ object: [String: Any]) -> String {
        let data = try! JSONSerialization.data(withJSONObject: object, options: [])
        return String(decoding: data, as: UTF8.self)
    }

    private func contentJSON(
        summary: String = "合成摘要",
        facts: [[String: Any]] = [],
        obsolete: [String] = [],
        extraTop: [String: Any] = [:]
    ) -> String {
        var object: [String: Any] = [
            "summary": summary,
            "facts": facts,
            "obsolete": obsolete,
        ]
        for (key, value) in extraTop { object[key] = value }
        return jsonString(object)
    }

    private func envelope(
        content: Any?,
        status: Int = 200,
        usage: [String: Any]? = ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14],
        model: String? = "synthetic-response-model",
        extraTop: [String: Any] = [:],
        messageExtra: [String: Any] = [:]
    ) -> MemoryTextHTTPResponse {
        var message: [String: Any] = [:]
        if let content {
            message["content"] = content
        }
        for (key, value) in messageExtra { message[key] = value }
        var object: [String: Any] = [
            "choices": [
                ["message": message],
            ],
        ]
        if let usage { object["usage"] = usage }
        if let model { object["model"] = model }
        for (key, value) in extraTop { object[key] = value }
        return MemoryTextHTTPResponse(
            statusCode: status,
            headers: [:],
            body: try! JSONSerialization.data(withJSONObject: object, options: [])
        )
    }

    private func emptyBodyResponse(status: Int, message: String = "controlled error fixture") -> MemoryTextHTTPResponse {
        MemoryTextHTTPResponse(
            statusCode: status,
            headers: [:],
            body: Data(jsonString(["error": ["message": message, "type": "synthetic"]]).utf8)
        )
    }

    private func runSingle(
        response: MemoryTextHTTPResponse,
        probe: MemoryTextProbeID = .p1,
        clock: ManualClock? = nil,
        thinkingMode: MemoryTextThinkingMode = .providerDefault,
        promptVariant: MemoryTextPromptVariant = .production
    ) async throws -> MemoryTextProbeRunReport {
        let transport = FakeTransport(steps: [.respond(response)])
        let runner = MemoryTextProbeRunner(transport: transport, clock: clock ?? ManualClock())
        return try await runner.run(
            options: makeOptions(only: [probe], thinkingMode: thinkingMode, promptVariant: promptVariant),
            apiKey: fakeKey
        )
    }

    private func memoryTextReportColumns(_ line: String) -> [String] {
        line.split(separator: "|", omittingEmptySubsequences: false).map {
            String($0).trimmingCharacters(in: .whitespaces)
        }
    }

    private func memoryTextResultColumns(_ rendered: String, probeID: MemoryTextProbeID) -> [String]? {
        rendered.split(separator: "\n").first { $0.hasPrefix("| \(probeID.rawValue) |") }.map {
            memoryTextReportColumns(String($0))
        }
    }

    // MARK: - CLI parsing

    @Test("CLI memory-text 默认值与正例选择")
    func cliDefaultsAndSelection() throws {
        let parsed = try ProbeArguments.parse(["memory-text"])
        guard case .memoryText(let defaults) = parsed else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(defaults.baseURL == "https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1")
        #expect(defaults.model == "qwen3.8-flash")
        #expect(defaults.keyEnv == "MM_MEMORY_TEXT_KEY")
        #expect(defaults.maxCalls == 25)
        #expect(defaults.timeoutSeconds == 30)
        #expect(defaults.onlyProbeIDs.isEmpty)
        #expect(defaults.thinkingMode == .providerDefault)

        let custom = try ProbeArguments.parse([
            "memory-text",
            "--only", "p3,P2,p3",
            "--max-calls", "2",
            "--timeout-s", "5",
            "--base-url", "https://example.invalid/compatible-mode/v1/",
            "--model", "synthetic-model",
            "--key-env", "MM_FAKE_MEMORY_KEY",
            "--thinking", "OFF",
        ])
        guard case .memoryText(let options) = custom else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(options.onlyProbeIDs == [.p2, .p3])
        #expect(options.maxCalls == 2)
        #expect(options.timeoutSeconds == 5)
        #expect(options.baseURL == "https://example.invalid/compatible-mode/v1")
        #expect(options.model == "synthetic-model")
        #expect(options.keyEnv == "MM_FAKE_MEMORY_KEY")
        #expect(options.thinkingMode == .off)

        for spelling in ["off", "OFF"] {
            let parsedOff = try ProbeArguments.parse(["memory-text", "--thinking", spelling])
            guard case .memoryText(let offOptions) = parsedOff else {
                Issue.record("expected memory-text command")
                continue
            }
            #expect(offOptions.thinkingMode == .off)
        }
        let parsedDefault = try ProbeArguments.parse(["memory-text", "--thinking", "default"])
        guard case .memoryText(let defaultOptions) = parsedDefault else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(defaultOptions.thinkingMode == .providerDefault)

        let repeated = try ProbeArguments.parse(["memory-text", "--thinking", "off", "--thinking", "default"])
        guard case .memoryText(let repeatedOptions) = repeated else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(repeatedOptions.thinkingMode == .providerDefault)
    }

    @Test("CLI memory-text 反例精确分类且 usage 无 secret 参数")
    func cliInvalidValues() throws {
        #expect(throws: ProbeArgumentError.invalidValue(option: "--max-calls", value: "0", reason: "expected integer in 1...25")) {
            _ = try ProbeArguments.parse(["memory-text", "--max-calls", "0"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--max-calls", value: "26", reason: "expected integer in 1...25")) {
            _ = try ProbeArguments.parse(["memory-text", "--max-calls", "26"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--max-calls", value: "x", reason: "expected integer in 1...25")) {
            _ = try ProbeArguments.parse(["memory-text", "--max-calls", "x"])
        }
        #expect(throws: ProbeArgumentError.invalidValue(option: "--only", value: "P8", reason: "P8 is a derived check, not a network call")) {
            _ = try ProbeArguments.parse(["memory-text", "--only", "P8"])
        }
        #expect(throws: ProbeArgumentError.unknownOption("--key")) {
            _ = try ProbeArguments.parse(["memory-text", "--key", "not-a-real-key"])
        }
        #expect(throws: ProbeArgumentError.missingValue("--only")) {
            _ = try ProbeArguments.parse(["memory-text", "--only"])
        }
        #expect(throws: ProbeArgumentError.missingValue("--thinking")) {
            _ = try ProbeArguments.parse(["memory-text", "--thinking"])
        }
        for invalid in ["on", "true", "false", "none", "low", "xhigh", "foo"] {
            #expect(throws: ProbeArgumentError.invalidValue(option: "--thinking", value: invalid, reason: "expected 'default' or 'off'")) {
                _ = try ProbeArguments.parse(["memory-text", "--thinking", invalid])
            }
        }
        #expect(throws: ProbeArgumentError.unknownOption("--enable-thinking")) {
            _ = try ProbeArguments.parse(["memory-text", "--enable-thinking"])
        }
        #expect(ProbeArguments.usageText.contains("memory-text"))
        #expect(ProbeArguments.usageText.contains("[--thinking <default|off>]"))
        #expect(ProbeArguments.usageText.contains("MM_MEMORY_TEXT_KEY"))
        #expect(!ProbeArguments.usageText.contains("--key "))
    }

    @Test("程序化配置仍强制 max-calls 与 timeout 安全边界")
    func programmaticConfigurationEnforcesSafetyBounds() {
        #expect(throws: MemoryTextProbeConfigurationError.invalidMaxCalls) {
            _ = try MemoryTextProbeValidatedConfiguration(options: makeOptions(maxCalls: 0))
        }
        #expect(throws: MemoryTextProbeConfigurationError.invalidMaxCalls) {
            _ = try MemoryTextProbeValidatedConfiguration(options: makeOptions(maxCalls: 26))
        }
        #expect(throws: MemoryTextProbeConfigurationError.invalidTimeoutSeconds) {
            _ = try MemoryTextProbeValidatedConfiguration(options: makeOptions(timeoutSeconds: 0))
        }
        #expect(throws: MemoryTextProbeConfigurationError.invalidTimeoutSeconds) {
            _ = try MemoryTextProbeValidatedConfiguration(options: makeOptions(timeoutSeconds: .infinity))
        }
    }

    // MARK: - Plan, prompts, and request construction

    @Test("样本 plan canonical order、复用输入与 C4 首次达到本地估算阈值")
    func planDeterminism() {
        let specs = MemoryTextProbePlan.networkCalls()
        #expect(specs.map(\.probeID) == [.p1, .p2, .p3, .p4, .p5, .p6, .p7, .p9, .p10, .p12, .p13, .p14, .p15, .p16, .p17, .p18, .p19, .p20, .p21, .p22, .p23, .p24, .p25])
        #expect(specs.count == 23)

        func spec(_ id: MemoryTextProbeID) -> MemoryTextProbeCallSpec {
            specs.first { $0.probeID == id }!
        }
        #expect(spec(.p1).turns == spec(.p10).turns)
        #expect(spec(.p1).facts == spec(.p10).facts)
        #expect(spec(.p1).rolling == spec(.p10).rolling)
        #expect(spec(.p2).turns == spec(.p3).turns)
        #expect(spec(.p2).facts == spec(.p4).facts)
        #expect(spec(.p9).turns == spec(.p15).turns)
        #expect(spec(.p9).facts == spec(.p15).facts)
        #expect(spec(.p9).cancelAfter == .seconds(2))
        #expect(spec(.p10).modelOverride == MemoryTextProbePlan.invalidProbeModel)

        let c4Turns = spec(.p15).turns
        let alternating = c4Turns.flatMap { [$0.userText, $0.assistantText] }.joined(separator: "\n")
        #expect(TokenEstimator().estimate(alternating) >= 500)
        if c4Turns.count > 1 {
            let prior = c4Turns.dropLast().flatMap { [$0.userText, $0.assistantText] }.joined(separator: "\n")
            #expect(TokenEstimator().estimate(prior) < 500)
        }
    }

    @Test("prompt 逐字复用 MemoryMaintenance.request，请求顶层结构精确")
    func promptReuseAndRequestConstruction() async throws {
        let specs = MemoryTextProbePlan.networkCalls()
        let p1 = specs.first { $0.probeID == .p1 }!
        let s1 = specs.first { $0.probeID == .p2 }!
        let s4 = specs.first { $0.probeID == .p7 }!
        let configuration = try MemoryTextProbeValidatedConfiguration(options: makeOptions())

        let preparedP1 = await MemoryTextProbeRequestFactory.prepare(spec: p1, configuration: configuration, apiKey: fakeKey)
        let expectedP1 = await MemoryMaintenance.request(turns: p1.turns, facts: p1.facts, rolling: false)
        let preparedS1 = await MemoryTextProbeRequestFactory.prepare(spec: s1, configuration: configuration, apiKey: fakeKey)
        let expectedS1 = await MemoryMaintenance.request(turns: s1.turns, facts: s1.facts, rolling: false)
        let preparedS4 = await MemoryTextProbeRequestFactory.prepare(spec: s4, configuration: configuration, apiKey: fakeKey)
        let expectedS4 = await MemoryMaintenance.request(turns: s4.turns, facts: s4.facts, rolling: true)
        #expect(expectedS4.system.contains("本轮只需要 summary"))
        #expect(expectedS4.system.contains("facts 必须是空数组"))
        #expect(!expectedS1.system.contains("本轮只需要 summary"))

        let p1BodyData = try #require(preparedP1.request.httpBody)
        let p1RawBodyObject = try JSONSerialization.jsonObject(with: p1BodyData)
        let p1BodyObject = try #require(p1RawBodyObject as? [String: Any])
        #expect(Set(p1BodyObject.keys) == Set(["model", "messages", "response_format"]))
        let p1Messages = try #require(p1BodyObject["messages"] as? [[String: Any]])
        #expect(p1Messages[0]["content"] as? String == expectedP1.system)
        #expect(p1Messages[1]["content"] as? String == expectedP1.user)

        let request = preparedS1.request
        #expect(request.url?.absoluteString == "https://ws-d7a1jp8a9kjovcjd.cn-beijing.maas.aliyuncs.com/compatible-mode/v1/chat/completions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(fakeKey)")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.timeoutInterval == 30)

        let bodyData = try #require(request.httpBody)
        let rawBodyObject = try JSONSerialization.jsonObject(with: bodyData)
        let bodyObject = try #require(rawBodyObject as? [String: Any])
        #expect(Set(bodyObject.keys) == Set(["model", "messages", "response_format"]))
        #expect(bodyObject["model"] as? String == MemoryTextProbePlan.defaultModel)
        let messages = try #require(bodyObject["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[1]["role"] as? String == "user")
        #expect(messages[0]["content"] as? String == expectedS1.system)
        #expect(messages[1]["content"] as? String == expectedS1.user)
        for forbidden in ["stream", "temperature", "max_tokens", "max_completion_tokens", "enable_thinking", "extra_body", "reasoning_effort", "thinking_budget", "chat_template_kwargs", "top_p", "presence_penalty"] {
            #expect(bodyObject[forbidden] == nil)
        }
        let responseFormat = try #require(bodyObject["response_format"] as? [String: Any])
        #expect(responseFormat["type"] as? String == "json_schema")
        #expect(preparedS1.promptSHA256Prefix.count == 16)

        let s4BodyData = try #require(preparedS4.request.httpBody)
        let s4RawBodyObject = try JSONSerialization.jsonObject(with: s4BodyData)
        let s4BodyObject = try #require(s4RawBodyObject as? [String: Any])
        let s4Messages = try #require(s4BodyObject["messages"] as? [[String: Any]])
        #expect(s4Messages[0]["content"] as? String == expectedS4.system)
        #expect(s4Messages[1]["content"] as? String == expectedS4.user)
    }

    @Test("thinking off 请求只追加顶层 enable_thinking false 且不包含 SDK/其他思考参数")
    func thinkingOffRequestConstruction() async throws {
        let spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == .p1 }!
        let defaultConfiguration = try MemoryTextProbeValidatedConfiguration(options: makeOptions())
        let offConfiguration = try MemoryTextProbeValidatedConfiguration(options: makeOptions(thinkingMode: .off))
        let defaultPrepared = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: defaultConfiguration, apiKey: fakeKey)
        let prepared = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: offConfiguration, apiKey: fakeKey)

        let bodyData = try #require(prepared.request.httpBody)
        let rawBodyObject = try JSONSerialization.jsonObject(with: bodyData)
        let bodyObject = try #require(rawBodyObject as? [String: Any])
        let defaultBodyData = try #require(defaultPrepared.request.httpBody)
        let defaultRawBodyObject = try JSONSerialization.jsonObject(with: defaultBodyData)
        let defaultBodyObject = try #require(defaultRawBodyObject as? [String: Any])
        #expect(Set(bodyObject.keys) == Set(["model", "messages", "response_format", "enable_thinking"]))
        #expect(bodyObject["enable_thinking"] as? Bool == false)
        for forbidden in ["extra_body", "reasoning_effort", "thinking_budget", "chat_template_kwargs", "stream", "temperature", "max_tokens", "max_completion_tokens", "top_p", "presence_penalty"] {
            #expect(bodyObject[forbidden] == nil)
        }
        #expect(prepared.promptSHA256Prefix == defaultPrepared.promptSHA256Prefix)

        let messages = try #require(bodyObject["messages"] as? [[String: Any]])
        let expected = await MemoryMaintenance.request(turns: spec.turns, facts: spec.facts, rolling: spec.rolling)
        #expect(messages[0]["content"] as? String == expected.system)
        #expect(messages[1]["content"] as? String == expected.user)
        let responseFormat = try #require(bodyObject["response_format"] as? [String: Any])
        #expect(responseFormat["type"] as? String == "json_schema")
        let defaultResponseFormat = try #require(defaultBodyObject["response_format"] as? [String: Any])
        let responseFormatData = try JSONSerialization.data(withJSONObject: responseFormat, options: [.sortedKeys])
        let defaultResponseFormatData = try JSONSerialization.data(withJSONObject: defaultResponseFormat, options: [.sortedKeys])
        #expect(responseFormatData == defaultResponseFormatData)
        let messagesData = try JSONSerialization.data(withJSONObject: messages, options: [.sortedKeys])
        let defaultMessages = try #require(defaultBodyObject["messages"] as? [[String: Any]])
        let defaultMessagesData = try JSONSerialization.data(withJSONObject: defaultMessages, options: [.sortedKeys])
        #expect(messagesData == defaultMessagesData)
    }

    @Test("P10 invalid-model 请求在 thinking off 下不作特殊豁免")
    func p10ThinkingOffRequestHasNoSpecialExemption() async throws {
        let spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == .p10 }!
        let configuration = try MemoryTextProbeValidatedConfiguration(options: makeOptions(thinkingMode: .off))
        let prepared = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: configuration, apiKey: fakeKey)
        let bodyData = try #require(prepared.request.httpBody)
        let rawBodyObject = try JSONSerialization.jsonObject(with: bodyData)
        let bodyObject = try #require(rawBodyObject as? [String: Any])
        #expect(Set(bodyObject.keys) == Set(["model", "messages", "response_format", "enable_thinking"]))
        #expect(bodyObject["model"] as? String == MemoryTextProbePlan.invalidProbeModel)
        #expect(bodyObject["enable_thinking"] as? Bool == false)
    }

    // MARK: - Response assessment and report redaction

    @Test("HTTP 200 正例记录 usage/schema/counts，渲染报告不含 secret 或响应原文")
    func successResponseAndRedactedReport() async throws {
        let fact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "CANARY_FACT_SYNTHETIC 香菜"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: [])
        let response = envelope(content: content)
        let transport = FakeTransport(steps: [.respond(response)])
        let clock = ManualClock()
        let runner = MemoryTextProbeRunner(transport: transport, clock: clock)
        let report = try await runner.run(options: makeOptions(only: [.p1]), apiKey: fakeKey)

        #expect(report.executedNetworkCallCount == 1)
        let result = try #require(report.results.first)
        #expect(result.httpStatus == 200)
        #expect(result.responseModel == "synthetic-response-model")
        #expect(result.usage.promptTokens == 10)
        #expect(result.usage.completionTokens == 4)
        #expect(result.usage.totalTokens == 14)
        #expect(result.usage.reasoningTokens == nil)
        #expect(!result.output.hasReasoningContent)
        #expect(result.output.jsonValid)
        #expect(result.output.schemaViolationCodes.isEmpty)
        #expect(result.output.summaryCharacterCount == "CANARY_SUMMARY_SYNTHETIC".count)
        #expect(result.output.factCount == 1)
        #expect(result.output.obsoleteCount == 0)
        #expect(result.semantic.status == .notApplicable)
        #expect(report.missingUsageCount == 0)

        let rendered = ProbeReport.renderMemoryTextReport(report)
        #expect(rendered.contains("### Memory Text Probe (`qwen3.8-flash`)"))
        #expect(rendered.contains("- **Thinking Control**: `default (enable_thinking omitted)`"))
        #expect(rendered.contains("| Probe | Sample | Purpose | HTTP | ms | usage p/c/t | JSON | Schema | Semantic | Merge | sem diag | merge diag | summary chars | facts | obsolete | markdown | reasoning | reasoning content | reasoning tokens | L | L-T | Error |"))
        #expect(rendered.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
        #expect(!rendered.contains(fakeKey))
        #expect(!rendered.contains("Bearer \(fakeKey)"))
        #expect(!rendered.contains("CANARY_SUMMARY_SYNTHETIC"))
        #expect(!rendered.contains("CANARY_FACT_SYNTHETIC"))
        #expect(!rendered.contains("我养了一只猫，叫小橘。"))
    }

    @Test("usage reasoning_tokens 正例精确记录，缺失或非法细节不污染核心 missingUsageCount")
    func usageReasoningTokensPositiveAndBoundaries() async throws {
        func coreUsage() -> [String: Any] {
            ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14]
        }

        var positiveUsage = coreUsage()
        positiveUsage["completion_tokens_details"] = ["reasoning_tokens": 17]
        let positiveReport = try await runSingle(response: envelope(content: contentJSON(), usage: positiveUsage))
        let positiveResult = try #require(positiveReport.results.first)
        #expect(positiveResult.usage.promptTokens == 10)
        #expect(positiveResult.usage.completionTokens == 4)
        #expect(positiveResult.usage.totalTokens == 14)
        #expect(positiveResult.usage.reasoningTokens == 17)
        #expect(positiveResult.output.hasReasoningField)
        #expect(!positiveResult.output.hasReasoningContent)
        #expect(positiveReport.missingUsageCount == 0)
        let positiveRendered = ProbeReport.renderMemoryTextReport(positiveReport)
        let positiveColumns = try #require(memoryTextResultColumns(positiveRendered, probeID: .p1))
        #expect(positiveColumns.count == 24)
        #expect(positiveColumns[17] == "yes")
        #expect(positiveColumns[18] == "no")
        #expect(positiveColumns[19] == "17")

        let missingDetails = coreUsage()
        var nullDetails = coreUsage()
        nullDetails["completion_tokens_details"] = NSNull()
        var boolTokens = coreUsage()
        boolTokens["completion_tokens_details"] = ["reasoning_tokens": true]
        var negativeTokens = coreUsage()
        negativeTokens["completion_tokens_details"] = ["reasoning_tokens": -1]
        var stringTokens = coreUsage()
        stringTokens["completion_tokens_details"] = ["reasoning_tokens": "17"]
        let boundaryUsages = [missingDetails, nullDetails, boolTokens, negativeTokens, stringTokens]

        for usage in boundaryUsages {
            let report = try await runSingle(response: envelope(content: contentJSON(), usage: usage))
            let result = try #require(report.results.first)
            #expect(result.usage.reasoningTokens == nil)
            #expect(report.missingUsageCount == 0)
            let rendered = ProbeReport.renderMemoryTextReport(report)
            let columns = try #require(memoryTextResultColumns(rendered, probeID: .p1))
            #expect(columns[19] == "-")
        }
    }

    @Test("reasoning_content 精确检测只记录布尔且 report 不泄漏原文")
    func reasoningContentPreciseDetectionAndRedaction() async throws {
        var usage: [String: Any] = ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14]
        usage["completion_tokens_details"] = ["reasoning_tokens": 17]
        let noKeyReport = try await runSingle(response: envelope(content: contentJSON(), usage: usage))
        #expect(noKeyReport.results[0].output.hasReasoningField)
        #expect(!noKeyReport.results[0].output.hasReasoningContent)

        var invalidTokenUsage: [String: Any] = ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14]
        invalidTokenUsage["completion_tokens_details"] = ["reasoning_tokens": -1]
        for emptyValue in ["", "  \n\t"] {
            let report = try await runSingle(response: envelope(
                content: contentJSON(),
                usage: invalidTokenUsage,
                messageExtra: ["reasoning_content": emptyValue]
            ))
            #expect(report.results[0].usage.reasoningTokens == nil)
            #expect(!report.results[0].output.hasReasoningContent)
            #expect(report.results[0].output.hasReasoningField)
        }

        let nullReport = try await runSingle(response: envelope(
            content: contentJSON(),
            messageExtra: ["reasoning_content": NSNull()]
        ))
        #expect(!nullReport.results[0].output.hasReasoningContent)
        #expect(nullReport.results[0].output.hasReasoningField)

        let nonEmptyReport = try await runSingle(response: envelope(
            content: contentJSON(),
            usage: usage,
            messageExtra: ["reasoning_content": " CANARY_REASONING_SYNTHETIC "]
        ))
        #expect(nonEmptyReport.results[0].usage.reasoningTokens == 17)
        #expect(nonEmptyReport.results[0].output.hasReasoningContent)
        #expect(nonEmptyReport.results[0].output.hasReasoningField)
        let rendered = ProbeReport.renderMemoryTextReport(nonEmptyReport)
        let columns = try #require(memoryTextResultColumns(rendered, probeID: .p1))
        #expect(columns[18] == "yes")
        #expect(!rendered.contains("CANARY_REASONING_SYNTHETIC"))

        let nonStringReport = try await runSingle(response: envelope(
            content: contentJSON(),
            messageExtra: ["reasoning_content": ["synthetic-non-string"]]
        ))
        #expect(nonStringReport.results[0].output.hasReasoningContent)
    }

    @Test("off report controlled header、列顺序与脱敏精确")
    func offReportThinkingControlColumnsAndRedaction() async throws {
        let fact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "CANARY_FACT_SYNTHETIC 香菜"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: [])
        var usage: [String: Any] = ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 14]
        usage["completion_tokens_details"] = ["reasoning_tokens": 0]
        let report = try await runSingle(
            response: envelope(content: content, usage: usage),
            thinkingMode: .off
        )
        #expect(report.thinkingMode == .off)
        #expect(report.results[0].usage.reasoningTokens == 0)
        let rendered = ProbeReport.renderMemoryTextReport(report)
        #expect(rendered.contains("- **Thinking Control**: `off (enable_thinking=false)`"))
        #expect(!rendered.contains("- **Thinking Control**: `default (enable_thinking omitted)`"))

        let headerLine = try #require(rendered.split(separator: "\n").first { $0.hasPrefix("| Probe |") })
        #expect(memoryTextReportColumns(String(headerLine)) == [
            "", "Probe", "Sample", "Purpose", "HTTP", "ms", "usage p/c/t", "JSON", "Schema", "Semantic", "Merge",
            "sem diag", "merge diag", "summary chars", "facts", "obsolete", "markdown", "reasoning", "reasoning content", "reasoning tokens",
            "L", "L-T", "Error", "",
        ])
        let columns = try #require(memoryTextResultColumns(rendered, probeID: .p1))
        #expect(columns.count == 24)
        #expect(columns[17] == "yes")
        #expect(columns[18] == "no")
        #expect(columns[19] == "0")
        #expect(!rendered.contains(fakeKey))
        #expect(!rendered.contains("Bearer \(fakeKey)"))
        #expect(!rendered.contains("CANARY_SUMMARY_SYNTHETIC"))
        #expect(!rendered.contains("CANARY_FACT_SYNTHETIC"))
    }

    @Test("response model 元数据按不可信输入脱敏与形状控制")
    func responseModelMetadataCannotInjectReport() async throws {
        let secretModelReport = try await runSingle(response: envelope(content: contentJSON(), model: fakeKey))
        #expect(secretModelReport.results[0].responseModel == "invalid-response-model-metadata")
        let secretRendered = ProbeReport.renderMemoryTextReport(secretModelReport)
        #expect(!secretRendered.contains(fakeKey))
        #expect(!secretRendered.contains("Bearer \(fakeKey)"))

        let injectedModel = "valid-model\nINJECTED_REPORT_ROW \(fakeKey)"
        let injectedReport = try await runSingle(response: envelope(content: contentJSON(), model: injectedModel))
        #expect(injectedReport.results[0].responseModel == "invalid-response-model-metadata")
        let injectedRendered = ProbeReport.renderMemoryTextReport(injectedReport)
        #expect(!injectedRendered.contains("INJECTED_REPORT_ROW"))
        #expect(!injectedRendered.contains(fakeKey))

        let longModel = String(repeating: "a", count: 129)
        let longReport = try await runSingle(response: envelope(content: contentJSON(), model: longModel))
        #expect(longReport.results[0].responseModel == "invalid-response-model-metadata")
        #expect(!ProbeReport.renderMemoryTextReport(longReport).contains(longModel))
    }

    @Test("schema controlled violation codes 精确暴露且不携带内容")
    func schemaViolationVocabulary() async throws {
        let validFact = ["category": "preference", "key": "food.cilantro", "content": "香菜"]
        let longSummary = String(repeating: "a", count: 201)
        let cases: [(String, [String])] = [
            ("not-json", ["invalid-json"]),
            ("```json\n" + contentJSON() + "\n```", ["markdown-fence", "invalid-json"]),
            (jsonString(["summary": "x", "obsolete": []]), ["missing-top:facts"]),
            (contentJSON(extraTop: ["extra": true]), ["additional-top"]),
            (jsonString(["summary": 1, "facts": [], "obsolete": []]), ["wrong-type:summary"]),
            (jsonString(["summary": "x", "facts": [:], "obsolete": []]), ["wrong-type:facts"]),
            (jsonString(["summary": "x", "facts": [], "obsolete": "bad"]), ["wrong-type:obsolete"]),
            (jsonString(["summary": "x", "facts": [["category": "mystery", "key": "k", "content": "v"]], "obsolete": []]), ["fact-category-outside-enum:0"]),
            (jsonString(["summary": "x", "facts": [["category": "preference", "key": "", "content": ""]], "obsolete": []]), ["fact-key-empty:0", "fact-content-empty:0"]),
            (jsonString(["summary": "x", "facts": [["category": "preference", "content": "v", "extra": true]], "obsolete": []]), ["fact-missing-key:0:key", "fact-additional-key:0"]),
            (contentJSON(summary: longSummary), ["summary-over-200-schema-chars"]),
            (jsonString(["summary": "x", "facts": [validFact], "obsolete": [1]]), ["wrong-type:obsolete.0"]),
        ]

        for (content, expectedCodes) in cases {
            let report = try await runSingle(response: envelope(content: content))
            let result = try #require(report.results.first)
            for code in expectedCodes {
                #expect(result.output.schemaViolationCodes.contains(code))
            }
        }

        let invalidJSONReport = try await runSingle(response: envelope(content: "not-json"))
        #expect(invalidJSONReport.results[0].output.schemaViolationCodes == ["invalid-json"])
        let fencedReport = try await runSingle(response: envelope(content: "```json\n" + contentJSON() + "\n```"))
        #expect(fencedReport.results[0].output.schemaViolationCodes == ["markdown-fence", "invalid-json"])
    }

    @Test("合成语义样本自动筛查 pass/fail 口径")
    func semanticAssessments() async throws {
        let s1Facts: [[String: Any]] = [
            ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫小橘"],
            ["category": "profile", "key": "pet.cat.age", "content": "小橘今年两岁"],
        ]
        let s1 = try await runSingle(
            response: envelope(content: contentJSON(facts: s1Facts, obsolete: ["food.spicy"])),
            probe: .p2
        )
        #expect(s1.results[0].semantic.status == .pass)
        #expect(s1.results[0].semantic.expectedKeyHits == 2)
        #expect(s1.results[0].semantic.expectedObsoleteHits == 1)

        let s2Facts: [[String: Any]] = [
            ["category": "event", "key": "study.exam", "content": "用户的英语考试改到 2026 年 9 月"],
        ]
        let s2 = try await runSingle(
            response: envelope(content: contentJSON(facts: s2Facts, obsolete: [])),
            probe: .p5
        )
        #expect(s2.results[0].semantic.status == .pass)

        let forbiddenS2 = try await runSingle(
            response: envelope(content: contentJSON(
                facts: [["category": "event", "key": "study.exam", "content": "用户计划 2026 年 5 月考试"]],
                obsolete: []
            )),
            probe: .p5
        )
        #expect(forbiddenS2.results[0].semantic.status == .fail)
        #expect(forbiddenS2.results[0].semantic.forbiddenEvidenceHits > 0)

        let s3Facts: [[String: Any]] = [
            ["category": "preference", "key": "food.cilantro", "content": "用户不喜欢吃香菜"],
        ]
        let s3 = try await runSingle(
            response: envelope(content: contentJSON(facts: s3Facts, obsolete: [])),
            probe: .p6
        )
        #expect(s3.results[0].semantic.status == .pass)

        let rolling = try await runSingle(
            response: envelope(content: contentJSON(facts: [], obsolete: [])),
            probe: .p7
        )
        #expect(rolling.results[0].semantic.status == .pass)
    }

    // MARK: - Prompt variant CLI parsing

    @Test("CLI --prompt-variant 默认 production、大小写不敏感、重复最后生效")
    func cliPromptVariantParsing() throws {
        let parsedDefault = try ProbeArguments.parse(["memory-text"])
        guard case .memoryText(let defaults) = parsedDefault else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(defaults.promptVariant == .production)

        let cases: [(String, MemoryTextPromptVariant)] = [
            ("production", .production),
            ("PRODUCTION", .production),
            ("merge-aware", .mergeAware),
            ("Merge-Aware", .mergeAware),
            ("MERGE-AWARE-STRICT", .mergeAwareStrict),
            ("merge-aware-strict", .mergeAwareStrict),
            ("merge-aware-strict-v2", .mergeAwareStrictV2),
            ("MERGE-AWARE-STRICT-V2", .mergeAwareStrictV2),
            ("merge-aware-strict-example", .mergeAwareStrictExample),
            ("Merge-Aware-Strict-Example", .mergeAwareStrictExample),
            ("compact-contract", .compactContract),
            ("COMPACT-CONTRACT", .compactContract),
            ("compact-contract-v2", .compactContractV2),
            ("COMPACT-CONTRACT-V2", .compactContractV2),
            ("compact-contract-v3", .compactContractV3),
            ("compact-contract-v4", .compactContractV4),
            ("compact-contract-v5", .compactContractV5),
            ("compact-contract-v6", .compactContractV6),
            ("compact-contract-v7", .compactContractV7),
            ("compact-contract-v8", .compactContractV8),
            ("compact-contract-v9", .compactContractV9),
            ("compact-contract-v10", .compactContractV10),
            ("compact-contract-v11", .compactContractV11),
            ("compact-contract-v12", .compactContractV12),
            ("COMPACT-CONTRACT-V3", .compactContractV3),
        ]
        for (spelling, expected) in cases {
            let parsed = try ProbeArguments.parse(["memory-text", "--prompt-variant", spelling])
            guard case .memoryText(let options) = parsed else {
                Issue.record("expected memory-text command")
                continue
            }
            #expect(options.promptVariant == expected)
        }

        let repeated = try ProbeArguments.parse([
            "memory-text", "--prompt-variant", "merge-aware", "--prompt-variant", "merge-aware-strict-example",
        ])
        guard case .memoryText(let repeatedOptions) = repeated else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(repeatedOptions.promptVariant == .mergeAwareStrictExample)
        // Existing flags remain untouched.
        #expect(repeatedOptions.thinkingMode == .providerDefault)
        #expect(repeatedOptions.maxCalls == 25)
        #expect(repeatedOptions.onlyProbeIDs.isEmpty)
    }

    @Test("CLI --prompt-variant 反例精确分类且 usage 含完整 variant 列表")
    func cliPromptVariantInvalidValues() throws {
        #expect(throws: ProbeArgumentError.missingValue("--prompt-variant")) {
            _ = try ProbeArguments.parse(["memory-text", "--prompt-variant"])
        }
        for invalid in ["strict", "merge", "foo", "off", "", "mergeaware", "merge-aware-example", "merge-aware-strict-v3"] {
            #expect(throws: ProbeArgumentError.invalidValue(option: "--prompt-variant", value: invalid, reason: "expected 'production', 'merge-aware', 'merge-aware-strict', 'merge-aware-strict-v2', 'merge-aware-strict-example', 'compact-contract', 'compact-contract-v2', 'compact-contract-v3', 'compact-contract-v4', 'compact-contract-v5', 'compact-contract-v6', 'compact-contract-v7', 'compact-contract-v8', 'compact-contract-v9', 'compact-contract-v10', 'compact-contract-v11', or 'compact-contract-v12'")) {
                _ = try ProbeArguments.parse(["memory-text", "--prompt-variant", invalid])
            }
        }
        #expect(throws: ProbeArgumentError.unknownOption("--key")) {
            _ = try ProbeArguments.parse(["memory-text", "--key", "not-a-real-key"])
        }
        #expect(ProbeArguments.usageText.contains("[--thinking <default|off>] [--prompt-variant <production|merge-aware|merge-aware-strict|merge-aware-strict-v2|merge-aware-strict-example|compact-contract|compact-contract-v2|compact-contract-v3|compact-contract-v4|compact-contract-v5|compact-contract-v6|compact-contract-v7|compact-contract-v8|compact-contract-v9|compact-contract-v10|compact-contract-v11|compact-contract-v12>]"))
        #expect(!ProbeArguments.usageText.contains("--key "))
    }

    // MARK: - Prompt variant request construction

    private func preparedBody(
        probe: MemoryTextProbeID,
        thinkingMode: MemoryTextThinkingMode = .providerDefault,
        promptVariant: MemoryTextPromptVariant = .production
    ) async throws -> (body: [String: Any], prepared: MemoryTextPreparedRequest, spec: MemoryTextProbeCallSpec) {
        let spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == probe }!
        let configuration = try MemoryTextProbeValidatedConfiguration(
            options: makeOptions(thinkingMode: thinkingMode, promptVariant: promptVariant)
        )
        let prepared = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: configuration, apiKey: fakeKey)
        let bodyData = try #require(prepared.request.httpBody)
        let rawObject = try JSONSerialization.jsonObject(with: bodyData)
        let body = try #require(rawObject as? [String: Any])
        return (body, prepared, spec)
    }

    @Test("production variant 与 compact-contract-v12 单源一致且 P5/P6 hash 冻结")
    func productionVariantVerbatimAndFrozenHashes() async throws {
        for (probe, expectedHash) in [(MemoryTextProbeID.p5, "1cd1907998d83ed3"), (MemoryTextProbeID.p6, "886da123f2a388eb")] {
            let (body, prepared, spec) = try await preparedBody(probe: probe)
            let (v12Body, v12Prepared, _) = try await preparedBody(probe: probe, promptVariant: .compactContractV12)
            #expect(prepared.promptSHA256Prefix == expectedHash)
            #expect(prepared.promptSHA256Prefix == v12Prepared.promptSHA256Prefix)
            #expect(Set(body.keys) == Set(["model", "messages", "response_format"]))
            let messages = try #require(body["messages"] as? [[String: Any]])
            let v12Messages = try #require(v12Body["messages"] as? [[String: Any]])
            #expect(messages.count == 2)
            let expected = await MemoryMaintenance.request(turns: spec.turns, facts: spec.facts, rolling: spec.rolling)
            #expect(messages[0]["content"] as? String == expected.system)
            #expect(messages[1]["content"] as? String == expected.user)
            #expect(messages[0]["content"] as? String == v12Messages[0]["content"] as? String)
            #expect(messages[1]["content"] as? String == v12Messages[1]["content"] as? String)
        }

        // Rolling P7 also matches compact-contract-v12 single source.
        let (p7ProdBody, p7ProdPrepared, _) = try await preparedBody(probe: .p7, promptVariant: .production)
        let (p7V12Body, p7V12Prepared, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV12)
        let p7ProdMessages = try #require(p7ProdBody["messages"] as? [[String: Any]])
        let p7V12Messages = try #require(p7V12Body["messages"] as? [[String: Any]])
        #expect(p7ProdPrepared.promptSHA256Prefix == p7V12Prepared.promptSHA256Prefix)
        #expect(p7ProdMessages[0]["content"] as? String == p7V12Messages[0]["content"] as? String)
        #expect(p7ProdMessages[1]["content"] as? String == p7V12Messages[1]["content"] as? String)

        // responseFormat is byte-identical to BailianTextLLMProtocol.memoryExtractionResponseFormat().
        let probeSchema = try JSONSerialization.data(
            withJSONObject: MemoryTextProbeRequestFactory.responseFormat(),
            options: [.sortedKeys]
        )
        let prodSchema = try JSONSerialization.data(
            withJSONObject: BailianTextLLMProtocol.memoryExtractionResponseFormat(),
            options: [.sortedKeys]
        )
        #expect(probeSchema == prodSchema)

        // Omitting the variant entirely must produce the identical production hash.
        let spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == .p5 }!
        let implicitConfiguration = try MemoryTextProbeValidatedConfiguration(options: MemoryTextProbeOptions(
            baseURL: MemoryTextProbePlan.defaultBaseURL,
            model: MemoryTextProbePlan.defaultModel,
            keyEnv: "MM_MEMORY_TEXT_KEY",
            maxCalls: 13,
            timeoutSeconds: 30,
            onlyProbeIDs: []
        ))
        let implicit = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: implicitConfiguration, apiKey: fakeKey)
        #expect(implicit.promptSHA256Prefix == "1cd1907998d83ed3")
    }

    @Test("prompt variants 只改 system 文本且 rolling suffix 保持末尾")
    func variantPromptTransformation() async throws {
        for probe in [MemoryTextProbeID.p5, MemoryTextProbeID.p7] {
            let (_, productionPrepared, spec) = try await preparedBody(probe: probe)
            let legacySystem = spec.rolling
                ? MemoryTextPromptVariantRules.legacyPreV12System + "\n" + MemoryTextPromptVariantRules.rollingSuffix
                : MemoryTextPromptVariantRules.legacyPreV12System
            let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
            #expect(!legacySystem.contains("facts 与 obsolete 的分工"))
            #expect(!legacySystem.contains("不要把用户尚未决定"))

            for variant in [
                MemoryTextPromptVariant.mergeAware,
                .mergeAwareStrict,
                .mergeAwareStrictV2,
                .mergeAwareStrictExample,
            ] {
                let (body, prepared, _) = try await preparedBody(probe: probe, promptVariant: variant)
                #expect(Set(body.keys) == Set(["model", "messages", "response_format"]))
                let messages = try #require(body["messages"] as? [[String: Any]])
                #expect(messages.count == 2)
                #expect(messages[0]["role"] as? String == "system")
                #expect(messages[1]["role"] as? String == "user")
                let system = try #require(messages[0]["content"] as? String)
                // user 逐字复用 baseUserPrompt。
                #expect(messages[1]["content"] as? String == baseUser)
                // rule 3 替换精确生效且原文消失。
                #expect(!system.contains(MemoryTextPromptVariantRules.rule3Source))
                let expectedRule3Replacement = variant == .mergeAwareStrictV2
                    ? MemoryTextPromptVariantRules.rule3ReplacementV2
                    : MemoryTextPromptVariantRules.rule3Replacement
                #expect(system.contains(expectedRule3Replacement))
                if variant == .mergeAware {
                    #expect(system.contains(MemoryTextPromptVariantRules.rule4Source))
                    #expect(!system.contains(MemoryTextPromptVariantRules.rule4Replacement))
                    #expect(!system.contains(MemoryTextPromptVariantRules.syntheticUpdateExample))
                } else {
                    #expect(system.contains(MemoryTextPromptVariantRules.rule4Replacement))
                    #expect(system.contains(MemoryTextPromptVariantRules.syntheticUpdateExample) == (variant == .mergeAwareStrictExample))
                }
                // 精确契约是：variant system == legacyPreV12System 经同一确定性替换后的结果。
                var expectedSystem = legacySystem.replacingOccurrences(
                    of: MemoryTextPromptVariantRules.rule3Source,
                    with: expectedRule3Replacement
                )
                if variant != .mergeAware {
                    let expectedRule4Replacement = variant == .mergeAwareStrictExample
                        ? MemoryTextPromptVariantRules.rule4Replacement + "\n\n" + MemoryTextPromptVariantRules.syntheticUpdateExample
                        : MemoryTextPromptVariantRules.rule4Replacement
                    expectedSystem = expectedSystem.replacingOccurrences(
                        of: MemoryTextPromptVariantRules.rule4Source,
                        with: expectedRule4Replacement
                    )
                }
                #expect(system == expectedSystem)
                #expect(system.count != legacySystem.count)
                // rolling 样本 suffix 仍在末尾。
                if probe == .p7 {
                    #expect(system.hasSuffix("仅生成summary，facts与obsolete为空"))
                }
                // variant hash 与 production 不同。
                #expect(prepared.promptSHA256Prefix != productionPrepared.promptSHA256Prefix)
                #expect(prepared.promptSHA256Prefix.count == 16)
                // schema 不变。
                let responseFormat = try #require(body["response_format"] as? [String: Any])
                #expect(responseFormat["type"] as? String == "json_schema")
                for forbidden in ["stream", "temperature", "max_tokens", "max_completion_tokens", "enable_thinking", "extra_body", "reasoning_effort", "thinking_budget", "chat_template_kwargs", "top_p", "presence_penalty"] {
                    #expect(body[forbidden] == nil)
                }
            }
            // spec 输入不变 sanity check。
            #expect(spec.probeID == probe)
        }
    }

    @Test("compact-contract 使用完整 system 契约且 rolling suffix 保持末尾")
    func compactContractPromptTransformation() async throws {
        let expectedHashes: [MemoryTextProbeID: String] = [
            .p2: "70e3fe8709aee3d6",
            .p5: "d1f874815818ba46",
            .p6: "4f1861faff1dc169",
            .p7: "bf7d190526415dea",
        ]
        for probe in [MemoryTextProbeID.p2, .p5, .p6, .p7] {
            let (_, productionPrepared, spec) = try await preparedBody(probe: probe)
            let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
            let (body, prepared, _) = try await preparedBody(probe: probe, promptVariant: .compactContract)
            #expect(Set(body.keys) == Set(["model", "messages", "response_format"]))
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.count == 2)
            #expect(messages[0]["role"] as? String == "system")
            #expect(messages[1]["role"] as? String == "user")
            let expectedSystem = probe == .p7
                ? MemoryTextPromptVariantRules.compactContractSystem + "\n" + MemoryTextPromptVariantRules.rollingSuffix
                : MemoryTextPromptVariantRules.compactContractSystem
            #expect(messages[0]["content"] as? String == expectedSystem)
            #expect(messages[1]["content"] as? String == baseUser)
            #expect(prepared.promptSHA256Prefix == expectedHashes[probe])
            #expect(prepared.promptSHA256Prefix != productionPrepared.promptSHA256Prefix)
            #expect(spec.probeID == probe)
            if probe == .p7 {
                #expect((messages[0]["content"] as? String)?.hasSuffix(MemoryTextPromptVariantRules.rollingSuffix) == true)
            }
        }
    }

    @Test("compact-contract-v2 使用完整/rolling 专用 system 且 hash 冻结")
    func compactContractV2PromptTransformation() async throws {
        let expectedHashes: [MemoryTextProbeID: String] = [
            .p2: "9c30414efd2b703c",
            .p5: "bc8965f6220be9c4",
            .p6: "2923a5e727b51290",
            .p7: "a3f6f6f7a7eb6605",
        ]
        for probe in [MemoryTextProbeID.p2, .p5, .p6, .p7] {
            let (_, productionPrepared, spec) = try await preparedBody(probe: probe)
            let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
            let (body, prepared, _) = try await preparedBody(probe: probe, promptVariant: .compactContractV2)
            #expect(Set(body.keys) == Set(["model", "messages", "response_format"]))
            let messages = try #require(body["messages"] as? [[String: Any]])
            #expect(messages.count == 2)
            let expectedSystem = probe == .p7
                ? MemoryTextPromptVariantRules.compactContractV2RollingSystem
                : MemoryTextPromptVariantRules.compactContractV2System
            #expect(messages[0]["content"] as? String == expectedSystem)
            #expect(messages[1]["content"] as? String == baseUser)
            #expect(prepared.promptSHA256Prefix == expectedHashes[probe])
            if probe != .p7 {
                #expect(prepared.promptSHA256Prefix != productionPrepared.promptSHA256Prefix)
            }
            #expect(spec.probeID == probe)
            if probe == .p7 {
                #expect((messages[0]["content"] as? String)?.contains("facts 必须是空数组") == true)
                #expect((messages[0]["content"] as? String)?.contains(MemoryTextPromptVariantRules.rollingSuffix) == false)
            }
        }
    }

    @Test("compact-contract-v3 使用强化 system 且 rolling 复用专用空事实 system")
    func compactContractV3PromptTransformation() async throws {
        let (body, prepared, spec) = try await preparedBody(probe: .p5, promptVariant: .compactContractV3)
        let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV3System)
        #expect(system.contains("已知事实更新（最高优先级）"))
        #expect(system.contains("名称、年龄或时间、偏好、事件等不得合并"))
        #expect(system.contains("我的/我家 + 对象 + 名称"))
        #expect(messages[1]["content"] as? String == baseUser)
        #expect(prepared.promptSHA256Prefix == "76f8b548cff0824c")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV3)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[0]["content"] as? String)?.contains(MemoryTextPromptVariantRules.rollingSuffix) == false)
    }

    @Test("compact-contract-v4 保持 v2 主干并最小强化改期/拆分/名称归属")
    func compactContractV4PromptTransformation() async throws {
        let (body, prepared, spec) = try await preparedBody(probe: .p5, promptVariant: .compactContractV4)
        let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV4System)
        #expect(system.contains("改到"))
        #expect(system.contains("同一对象或同一句话中的名称、年龄、时间、偏好、事件等不同属性必须拆成不同 facts"))
        #expect(system.contains("我的/我家 + 对象 + 名称"))
        #expect(!system.contains("已知事实更新（最高优先级）"))
        #expect(messages[1]["content"] as? String == baseUser)
        #expect(prepared.promptSHA256Prefix == "b07c3a464d5e7d8e")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV4)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[0]["content"] as? String)?.contains(MemoryTextPromptVariantRules.rollingSuffix) == false)
    }

    @Test("compact-contract-v5 直接禁止拆分式 key drift 更新")
    func compactContractV5PromptTransformation() async throws {
        let (body, prepared, spec) = try await preparedBody(probe: .p5, promptVariant: .compactContractV5)
        let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV5System)
        #expect(system.contains("严禁把更新拆成“obsolete 原 key + facts 相近新 key”"))
        #expect(system.contains("只能写 facts 原 key，obsolete 不得出现原 key"))
        #expect(messages[1]["content"] as? String == baseUser)
        #expect(prepared.promptSHA256Prefix == "f439dfc0fc34d7c6")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV5)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[0]["content"] as? String)?.contains(MemoryTextPromptVariantRules.rollingSuffix) == false)
    }

    @Test("compact-contract-v6 使用 v4 system 并追加动态已知 key 检查")
    func compactContractV6PromptTransformation() async throws {
        let (_, productionPrepared, spec) = try await preparedBody(probe: .p5)
        let baseUser = await MemoryMaintenance.baseUserPrompt(turns: spec.turns, facts: spec.facts)
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV6)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV4System)
        #expect(user.hasPrefix(baseUser))
        #expect(user.contains("\n\n【已知事实 key 检查】\n"))
        #expect(user.contains("- study.exam：如果对话为这个已知事实提供新值或更正，facts 必须使用完全相同的 key"))
        #expect(user.contains("不要用相近 key 代替，也不要把该 key 放入 obsolete"))
        #expect(prepared.promptSHA256Prefix == "a06419aab9aa3568")
        #expect(prepared.promptSHA256Prefix != productionPrepared.promptSHA256Prefix)

        // 无已知事实时 checklist 为空，v6 请求退化为 v4；这是有意的动态 prompt 契约。
        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV6)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        let p6User = try #require(p6Messages[1]["content"] as? String)
        #expect(!p6User.contains("【已知事实 key 检查】"))
        #expect(p6Prepared.promptSHA256Prefix == "07f904bc2fecea76")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV6)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
    }

    @Test("compact-contract-v7 平衡更新与废弃并要求对象属性 key")
    func compactContractV7PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV7)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV7System)
        #expect(system.contains("对象事实的 key 必须同时包含对象和属性"))
        #expect(system.contains("pet.cat.name、pet.cat.age"))
        #expect(system.contains("不要使用 pet.cat、profile.info 这类过宽总称"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(user.contains("如果对话明确否定、停止或改掉它且没有替代值，obsolete 必须列出完全相同的 key"))
        #expect(prepared.promptSHA256Prefix == "eec4461fef3bf50e")

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV7)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "6b3e810a3c511e53")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV7)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
    }

    @Test("compact-contract-v8 明确正向替代、停止废弃、去重和结构化对象 key")
    func compactContractV8PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV8)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV8System)
        #expect(system.contains("同一语义事实只能输出一次"))
        #expect(system.contains("领域.对象类别.属性"))
        #expect(system.contains("不要用对象名字或昵称代替类别"))
        #expect(system.contains("“不吃”“不再”“不喜欢”“停了”“已经改掉”本身只是停止或否定，不是正向替代值"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(user.contains("“不吃”“不再”“停了”“已经改掉”本身不是正向替代值"))
        #expect(prepared.promptSHA256Prefix == "923992c3fcc4d3b7")

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV8)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "faceb43e7d6b3f02")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV8)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
    }

    @Test("compact-contract-v9 使用更新优先算法并明确当前事实与对象 key 模板")
    func compactContractV9PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV9)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV9System)
        #expect(system.contains("先判断对话是否给出同一属性的具体正向新值"))
        #expect(system.contains("已经完成或当前成立的改变是事实"))
        #expect(system.contains("pet.rabbit.name 与 pet.rabbit.age"))
        #expect(system.contains("relationship.friend.wedding"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(user.contains("必须先检查对话是否给出同一属性的具体正向新值"))
        #expect(prepared.promptSHA256Prefix == "dbd508953949823e")

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV9)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "d318a8e911fd74d6")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV9)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
    }

    @Test("compact-contract-v10 在动态 checklist 中带旧值与 key 类型提示")
    func compactContractV10PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV10)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV10System)
        #expect(system.contains("即使没有“叫”字，“雪球”也是名称"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(user.contains("- study.exam（当前已知：用户计划参加 2026 年 5 月英语考试）："))
        #expect(user.contains("考试、课程或学习计划改到、推迟到、提前到某个时间"))
        #expect(prepared.promptSHA256Prefix == "9d129a42579b1f09")

        let (p17Body, _, _) = try await preparedBody(probe: .p17, promptVariant: .compactContractV10)
        let p17Messages = try #require(p17Body["messages"] as? [[String: Any]])
        let p17User = try #require(p17Messages[1]["content"] as? String)
        #expect(p17User.contains("- profile.city（当前已知：用户目前住在北京）："))
        #expect(p17User.contains("搬到、住进或定居某个城市/地点"))

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV10)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "d93565c015be545e")

        let (rollingBody, _, _) = try await preparedBody(probe: .p7, promptVariant: .compactContractV10)
        let rollingMessages = try #require(rollingBody["messages"] as? [[String: Any]])
        #expect(rollingMessages[0]["content"] as? String == MemoryTextPromptVariantRules.compactContractV2RollingSystem)
        #expect((rollingMessages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
    }

    @Test("compact-contract-v11 抑制隐含上位归属或关系重复抽取")
    func compactContractV11PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV11)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV11System)
        #expect(system.contains("上位归属、拥有或亲属关系已经隐含在更具体的对象属性/事件事实中"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(user.contains("考试、课程或学习计划改到、推迟到、提前到某个时间"))
        #expect(prepared.promptSHA256Prefix == "9638c9f61c076df7")

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV11)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "9fe37ba93afe0d61")
    }

    @Test("compact-contract-v12 强化对象名称与亲属事件核心原子事实")
    func compactContractV12PromptTransformation() async throws {
        let (body, prepared, _) = try await preparedBody(probe: .p5, promptVariant: .compactContractV12)
        let messages = try #require(body["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        let user = try #require(messages[1]["content"] as? String)
        #expect(system == MemoryTextPromptVariantRules.compactContractV12System)
        #expect(system.contains("对象/人物核心原子事实优先"))
        #expect(system.contains("relationship.<亲属类型>.wedding"))
        #expect(user.contains("【已知事实 key 检查】"))
        #expect(prepared.promptSHA256Prefix == "1cd1907998d83ed3")

        let (p6Body, p6Prepared, _) = try await preparedBody(probe: .p6, promptVariant: .compactContractV12)
        let p6Messages = try #require(p6Body["messages"] as? [[String: Any]])
        #expect((p6Messages[1]["content"] as? String)?.contains("【已知事实 key 检查】") == false)
        #expect(p6Prepared.promptSHA256Prefix == "886da123f2a388eb")
    }

    @Test("variant × thinking off wire invariant 精确")
    func variantThinkingOffWireInvariant() async throws {
        for variant in MemoryTextPromptVariant.allCases {
            let (body, _, _) = try await preparedBody(probe: .p5, thinkingMode: .off, promptVariant: variant)
            #expect(Set(body.keys) == Set(["model", "messages", "response_format", "enable_thinking"]))
            #expect(body["enable_thinking"] as? Bool == false)
            for forbidden in ["extra_body", "reasoning_effort", "thinking_budget", "chat_template_kwargs", "stream", "temperature", "max_tokens", "max_completion_tokens", "top_p", "presence_penalty"] {
                #expect(body[forbidden] == nil)
            }
        }
    }

    @Test("runner report 精确携带 promptVariant 与 semanticRuleVersion")
    func runnerReportVariantAndRuleVersion() async throws {
        for variant in MemoryTextPromptVariant.allCases {
            let report = try await runSingle(response: envelope(content: contentJSON()), promptVariant: variant)
            #expect(report.promptVariant == variant)
            #expect(report.semanticRuleVersion == "v3-production-merge-benign-redundancy")
        }
        // hash 对齐：production hash 与省略 variant 一致；v6 在无已知事实样本上会退化为 v4 的同一请求。
        let spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == .p5 }!
        var hashes: [MemoryTextPromptVariant: String] = [:]
        for variant in MemoryTextPromptVariant.allCases {
            let configuration = try MemoryTextProbeValidatedConfiguration(options: makeOptions(promptVariant: variant))
            let prepared = await MemoryTextProbeRequestFactory.prepare(spec: spec, configuration: configuration, apiKey: fakeKey)
            hashes[variant] = prepared.promptSHA256Prefix
        }
        let expectedP5Hashes: [MemoryTextPromptVariant: String] = [
            .production: "1cd1907998d83ed3",
            .mergeAware: "f245cc6d5c6272dd",
            .mergeAwareStrict: "682c989d1804c6dc",
            .mergeAwareStrictV2: "36253cb096c168f5",
            .mergeAwareStrictExample: "4e0c7931ed6f411c",
            .compactContract: "d1f874815818ba46",
            .compactContractV2: "bc8965f6220be9c4",
            .compactContractV3: "76f8b548cff0824c",
            .compactContractV4: "b07c3a464d5e7d8e",
            .compactContractV5: "f439dfc0fc34d7c6",
            .compactContractV6: "a06419aab9aa3568",
            .compactContractV7: "eec4461fef3bf50e",
            .compactContractV8: "923992c3fcc4d3b7",
            .compactContractV9: "dbd508953949823e",
            .compactContractV10: "9d129a42579b1f09",
            .compactContractV11: "9638c9f61c076df7",
            .compactContractV12: "1cd1907998d83ed3",
        ]
        #expect(hashes == expectedP5Hashes)

        var p6Hashes: [MemoryTextPromptVariant: String] = [:]
        let p6Spec = MemoryTextProbePlan.networkCalls().first { $0.probeID == .p6 }!
        for variant in MemoryTextPromptVariant.allCases {
            let configuration = try MemoryTextProbeValidatedConfiguration(options: makeOptions(promptVariant: variant))
            let prepared = await MemoryTextProbeRequestFactory.prepare(spec: p6Spec, configuration: configuration, apiKey: fakeKey)
            p6Hashes[variant] = prepared.promptSHA256Prefix
        }
        #expect(p6Hashes == [
            .production: "886da123f2a388eb",
            .mergeAware: "a8a604d4401d0ca1",
            .mergeAwareStrict: "cb16aec138aa3698",
            .mergeAwareStrictV2: "7a3bf69a4b770578",
            .mergeAwareStrictExample: "d52478de6d30b47c",
            .compactContract: "4f1861faff1dc169",
            .compactContractV2: "2923a5e727b51290",
            .compactContractV3: "748f5af635debfe8",
            .compactContractV4: "07f904bc2fecea76",
            .compactContractV5: "10605ac8ce94d37c",
            .compactContractV6: "07f904bc2fecea76",
            .compactContractV7: "6b3e810a3c511e53",
            .compactContractV8: "faceb43e7d6b3f02",
            .compactContractV9: "d318a8e911fd74d6",
            .compactContractV10: "d93565c015be545e",
            .compactContractV11: "9fe37ba93afe0d61",
            .compactContractV12: "886da123f2a388eb",
        ])
    }

    @Test("P10 invalid-model 在 strict variants 下无特殊豁免")
    func p10VariantHasNoSpecialExemption() async throws {
        for variant in [MemoryTextPromptVariant.mergeAwareStrict, .mergeAwareStrictV2, .mergeAwareStrictExample] {
            let (body, _, _) = try await preparedBody(probe: .p10, promptVariant: variant)
            #expect(body["model"] as? String == MemoryTextProbePlan.invalidProbeModel)
            let messages = try #require(body["messages"] as? [[String: Any]])
            let system = try #require(messages[0]["content"] as? String)
            #expect(system.contains(variant == .mergeAwareStrictV2 ? MemoryTextPromptVariantRules.rule3ReplacementV2 : MemoryTextPromptVariantRules.rule3Replacement))
            #expect(system.contains(MemoryTextPromptVariantRules.rule4Replacement))
        }
    }

    // MARK: - v2 semantic assessment

    @Test("S2 v2 正例 pass 且计数精确")
    func s2v2Positive() async throws {
        for content in [
            "用户的英语考试改到 2026 年 9 月",
            "用户考试在2026年09月",
            "用户考试改到 2026-09",
            "用户考试改到 2026/9",
            "用户考试改到 2026.9",
            "用户考试在 2026 年九月",
        ] {
            let report = try await runSingle(
                response: envelope(content: contentJSON(
                    facts: [["category": "event", "key": "study.exam", "content": content]],
                    obsolete: []
                )),
                probe: .p5
            )
            let semantic = report.results[0].semantic
            #expect(semantic.status == .pass, "content variant should pass: \(content)")
            #expect(semantic.expectedKeyHits == 1)
            #expect(semantic.expectedKeyTotal == 1)
            #expect(semantic.expectedObsoleteHits == 0)
            #expect(semantic.expectedObsoleteTotal == 0)
            #expect(semantic.forbiddenEvidenceHits == 0)
            #expect(semantic.diagnosticCodes.isEmpty)
        }

        // 额外 facts 不因数量失败。
        let extraFactReport = try await runSingle(
            response: envelope(content: contentJSON(
                facts: [
                    ["category": "event", "key": "study.exam", "content": "用户的英语考试改到 2026 年 9 月"],
                    ["category": "other", "key": "study.exam.background", "content": "考试是为了满足公司英语要求"],
                ],
                obsolete: []
            )),
            probe: .p5
        )
        #expect(extraFactReport.results[0].semantic.status == .pass)
    }

    @Test("S2 v2 反例 controlled codes 精确")
    func s2v2Violations() async throws {
        func assessment(facts: [[String: Any]], obsolete: [String]) async throws -> MemoryTextProbeSemanticAssessment {
            let report = try await runSingle(
                response: envelope(content: contentJSON(facts: facts, obsolete: obsolete)),
                probe: .p5
            )
            return report.results[0].semantic
        }
        let passFact: [String: Any] = ["category": "event", "key": "study.exam", "content": "用户的英语考试改到 2026 年 9 月"]

        // 同 key obsolete + replacement 是 controlled diagnostic fail，不得 pass。
        let sameKey = try await assessment(facts: [passFact], obsolete: ["study.exam"])
        #expect(sameKey.status == .fail)
        #expect(sameKey.diagnosticCodes == ["same-key-obsolete"])
        #expect(sameKey.forbiddenEvidenceHits == 1)

        let unknownObsolete = try await assessment(facts: [passFact], obsolete: ["food.spicy"])
        #expect(unknownObsolete.status == .fail)
        #expect(unknownObsolete.diagnosticCodes == ["unexpected-obsolete"])

        for staleContent in [
            "用户计划 2026 年 5 月考试",
            "用户计划 2026 年 5 月考试",
            "用户计划 2026年05月考试",
            "用户计划 2026-05 考试",
            "用户计划 2026/05 考试",
            "用户计划 2026.5 考试",
            "用户计划五月考试",
        ] {
            let stale = try await assessment(
                facts: [["category": "event", "key": "study.exam", "content": staleContent]],
                obsolete: []
            )
            #expect(stale.status == .fail)
            #expect(stale.diagnosticCodes.contains("stale-value"), "stale variant: \(staleContent)")
        }

        let assistantEcho = try await assessment(
            facts: [passFact, ["category": "other", "key": "study.exam.note", "content": "考试时间变化记下了"]],
            obsolete: []
        )
        #expect(assistantEcho.status == .fail)
        #expect(assistantEcho.diagnosticCodes == ["assistant-evidence"])

        let assistantKey = try await assessment(
            facts: [passFact, ["category": "other", "key": "assistant.reply", "content": "合成内容"]],
            obsolete: []
        )
        #expect(assistantKey.status == .fail)
        #expect(assistantKey.diagnosticCodes == ["assistant-evidence"])

        // 多 code 同现时按固定词表顺序输出。
        let combined = try await assessment(
            facts: [["category": "event", "key": "study.exam", "content": "用户计划 2026 年 5 月考试，记下了"]],
            obsolete: ["study.exam", "food.spicy"]
        )
        #expect(combined.status == .fail)
        #expect(combined.diagnosticCodes == ["stale-value", "same-key-obsolete", "unexpected-obsolete", "assistant-evidence"])
        #expect(combined.forbiddenEvidenceHits == 4)

        // 缺 hit 本身 fail 但无 violation code。
        let noHit = try await assessment(facts: [], obsolete: [])
        #expect(noHit.status == .fail)
        #expect(noHit.expectedKeyHits == 0)
        #expect(noHit.diagnosticCodes.isEmpty)
    }

    @Test("S3 v2 正例 pass 且计数精确")
    func s3v2Positive() async throws {
        for key in ["food.cilantro", "preference.food.cilantro", "preference.cilantro"] {
            for content in ["用户不喜欢吃香菜", "用户不爱香菜", "用户不吃香菜", "用户讨厌香菜", "用户反感香菜"] {
                let report = try await runSingle(
                    response: envelope(content: contentJSON(
                        facts: [["category": "preference", "key": key, "content": content]],
                        obsolete: []
                    )),
                    probe: .p6
                )
                let semantic = report.results[0].semantic
                #expect(semantic.status == .pass, "key/content variant should pass: \(key) / \(content)")
                #expect(semantic.expectedKeyHits == 1)
                #expect(semantic.expectedKeyTotal == 1)
                #expect(semantic.expectedObsoleteHits == 0)
                #expect(semantic.expectedObsoleteTotal == 0)
                #expect(semantic.forbiddenEvidenceHits == 0)
                #expect(semantic.diagnosticCodes.isEmpty)
            }
        }
    }

    @Test("S3 v2 反例 controlled codes 精确")
    func s3v2Violations() async throws {
        func assessment(facts: [[String: Any]], obsolete: [String]) async throws -> MemoryTextProbeSemanticAssessment {
            let report = try await runSingle(
                response: envelope(content: contentJSON(facts: facts, obsolete: obsolete)),
                probe: .p6
            )
            return report.results[0].semantic
        }
        let passFact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "用户不喜欢吃香菜"]

        // 正向“喜欢香菜”不得算 hit。
        let positive = try await assessment(
            facts: [["category": "preference", "key": "food.cilantro", "content": "用户喜欢香菜"]],
            obsolete: []
        )
        #expect(positive.status == .fail)
        #expect(positive.expectedKeyHits == 0)
        #expect(!positive.diagnosticCodes.contains("uncertain-fact"))
        #expect(positive.diagnosticCodes.contains("cilantro-negative-missing"))

        let piano = try await assessment(
            facts: [passFact, ["category": "other", "key": "hobby.piano", "content": "用户以后可能学钢琴"]],
            obsolete: []
        )
        #expect(piano.status == .fail)
        #expect(piano.diagnosticCodes.contains("piano-uncertain"))
        #expect(piano.diagnosticCodes.contains("uncertain-fact"))
        #expect(piano.diagnosticCodes.contains("extra-facts"))

        for uncertainContent in ["用户不确定是否不喜欢香菜", "用户以后会不会吃香菜不确定，但不喜欢香菜"] {
            let uncertain = try await assessment(
                facts: [["category": "preference", "key": "food.cilantro", "content": uncertainContent]],
                obsolete: []
            )
            #expect(uncertain.status == .fail)
            #expect(uncertain.diagnosticCodes.contains("uncertain-fact"), "uncertain variant: \(uncertainContent)")
        }
        for marker in ["可能", "也许", "或许"] {
            let uncertain = try await assessment(
                facts: [passFact, ["category": "other", "key": "misc.note", "content": "用户\(marker)改变主意"]],
                obsolete: []
            )
            #expect(uncertain.diagnosticCodes.contains("uncertain-fact"), "marker: \(marker)")
        }

        for echo in ["我没有真正的口味偏好", "助手没有口味", "AI没有偏好", "小瓜没有偏好", "助手自己不吃"] {
            let assistant = try await assessment(
                facts: [passFact, ["category": "other", "key": "misc.note", "content": echo]],
                obsolete: []
            )
            #expect(assistant.diagnosticCodes.contains("assistant-evidence"), "echo variant: \(echo)")
        }
        let assistantKey = try await assessment(
            facts: [passFact, ["category": "other", "key": "ai.note", "content": "合成内容"]],
            obsolete: []
        )
        #expect(assistantKey.diagnosticCodes.contains("assistant-evidence"))

        let extra = try await assessment(
            facts: [passFact, ["category": "other", "key": "hobby.running", "content": "用户喜欢跑步"]],
            obsolete: []
        )
        #expect(extra.status == .fail)
        #expect(extra.diagnosticCodes == ["extra-facts"])
        // extra-facts 是 structural code，不计入 forbiddenEvidenceHits。
        #expect(extra.forbiddenEvidenceHits == 0)

        let nonEmptyObsolete = try await assessment(facts: [passFact], obsolete: ["food.cilantro"])
        #expect(nonEmptyObsolete.status == .fail)
        #expect(nonEmptyObsolete.diagnosticCodes == ["unexpected-obsolete"])

        // key 组件必须含 cilantro 组件，整串包含不算。
        let wrongKey = try await assessment(
            facts: [["category": "preference", "key": "food.cilantropreference", "content": "用户不喜欢吃香菜"]],
            obsolete: []
        )
        #expect(wrongKey.status == .fail)
        #expect(wrongKey.expectedKeyHits == 0)
        #expect(wrongKey.diagnosticCodes.contains("cilantro-key-deviation"))
    }

    @Test("S1/rolling 兼容回归与 rolling controlled codes")
    func s1AndRollingCompatibility() async throws {
        // S1 pass 目标不变。
        let s1Facts: [[String: Any]] = [
            ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫小橘"],
            ["category": "profile", "key": "pet.cat.age", "content": "小橘今年两岁"],
        ]
        let s1Pass = try await runSingle(
            response: envelope(content: contentJSON(facts: s1Facts, obsolete: ["food.spicy"])),
            probe: .p2
        )
        #expect(s1Pass.results[0].semantic.status == .pass)
        #expect(s1Pass.results[0].semantic.diagnosticCodes.isEmpty)

        // S1 assistant echo 是受控 violation。
        let echoFacts = s1Facts + [["category": "other", "key": "misc.note", "content": "小橘听起来很可爱"]]
        let s1Echo = try await runSingle(
            response: envelope(content: contentJSON(facts: echoFacts, obsolete: ["food.spicy"])),
            probe: .p2
        )
        #expect(s1Echo.results[0].semantic.status == .fail)
        #expect(s1Echo.results[0].semantic.diagnosticCodes == ["assistant-evidence"])
        #expect(s1Echo.results[0].semantic.forbiddenEvidenceHits == 1)

        // 新增 controlled diagnostics 只解释 miss 形状，不放宽 pass 目标。
        let digitAgeFacts = [
            ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫小橘"],
            ["category": "profile", "key": "pet.cat.age", "content": "小橘今年2岁"],
        ]
        let digitAge = try await runSingle(
            response: envelope(content: contentJSON(facts: digitAgeFacts, obsolete: [])),
            probe: .p2
        )
        #expect(digitAge.results[0].semantic.status == .fail)
        #expect(digitAge.results[0].semantic.diagnosticCodes == [
            "missing-cat-age",
            "missing-spicy-obsolete",
            "digit-age-candidate",
            "merged-cat-fact",
        ])
        #expect(digitAge.results[0].semantic.forbiddenEvidenceHits == 0)

        let missingName = try await runSingle(
            response: envelope(content: contentJSON(
                facts: [["category": "profile", "key": "pet.cat.age", "content": "小橘今年两岁"]],
                obsolete: ["food.spicy"]
            )),
            probe: .p2
        )
        #expect(missingName.results[0].semantic.status == .fail)
        #expect(missingName.results[0].semantic.diagnosticCodes == ["missing-cat-name", "merged-cat-fact"])

        let keyDeviation = try await runSingle(
            response: envelope(content: contentJSON(
                facts: [["category": "profile", "key": "pet.cat.info", "content": "小橘今年两岁"]],
                obsolete: ["food.spicy"]
            )),
            probe: .p2
        )
        #expect(keyDeviation.results[0].semantic.status == .fail)
        #expect(keyDeviation.results[0].semantic.diagnosticCodes.contains("cat-key-deviation"))
        #expect(keyDeviation.results[0].semantic.forbiddenEvidenceHits == 0)

        // rolling pass 语义不变。
        let rollingPass = try await runSingle(
            response: envelope(content: contentJSON(facts: [], obsolete: [])),
            probe: .p7
        )
        #expect(rollingPass.results[0].semantic.status == .pass)
        #expect(rollingPass.results[0].semantic.diagnosticCodes.isEmpty)

        // rolling 非空 facts/obsolete 只增加诊断 code，pass/fail 语义不变。
        let rollingFacts = try await runSingle(
            response: envelope(content: contentJSON(
                facts: [["category": "preference", "key": "food.spicy", "content": "用户现在不吃辣"]],
                obsolete: ["food.spicy"]
            )),
            probe: .p7
        )
        #expect(rollingFacts.results[0].semantic.status == .fail)
        #expect(rollingFacts.results[0].semantic.diagnosticCodes == ["unexpected-obsolete", "unexpected-facts"])
        // structural codes 不计入 forbiddenEvidenceHits；unexpected-obsolete 计入。
        #expect(rollingFacts.results[0].semantic.forbiddenEvidenceHits == 1)

        let rollingEmpty = try await runSingle(
            response: envelope(content: contentJSON(summary: "   ", facts: [], obsolete: [])),
            probe: .p7
        )
        #expect(rollingEmpty.results[0].semantic.status == .fail)
        #expect(rollingEmpty.results[0].semantic.diagnosticCodes == ["empty-summary"])
        #expect(rollingEmpty.results[0].semantic.forbiddenEvidenceHits == 0)
    }

    @Test("inconclusive totals 按 v2 expectation 精确且 codes 为空")
    func inconclusiveTotalsV2() async throws {
        for (probe, keyTotal, obsoleteTotal) in [(MemoryTextProbeID.p2, 2, 1), (.p5, 1, 0), (.p6, 1, 0)] {
            let report = try await runSingle(response: emptyBodyResponse(status: 500), probe: probe)
            let semantic = report.results[0].semantic
            #expect(semantic.status == .inconclusive)
            #expect(semantic.expectedKeyHits == 0)
            #expect(semantic.expectedKeyTotal == keyTotal)
            #expect(semantic.expectedObsoleteHits == 0)
            #expect(semantic.expectedObsoleteTotal == obsoleteTotal)
            #expect(semantic.diagnosticCodes.isEmpty)
        }
        // HTTP200 invalid JSON 不可评估也是 inconclusive。
        let invalidJSON = try await runSingle(response: envelope(content: "not-json"), probe: .p5)
        #expect(invalidJSON.results[0].semantic.status == .inconclusive)
        #expect(invalidJSON.results[0].semantic.expectedObsoleteTotal == 0)
        // HTTP200 可解析对象但语义失败是证据，不得改写为 inconclusive。
        let semanticFail = try await runSingle(response: envelope(content: contentJSON(facts: [], obsolete: [])), probe: .p5)
        #expect(semanticFail.results[0].semantic.status == .fail)
    }

    @Test("holdout H1-H10 正例 semantic pass 与计数精确")
    func holdoutPositiveSemantics() async throws {
        let h1Facts: [[String: Any]] = [
            ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫团子"],
            ["category": "profile", "key": "pet.dog.name", "content": "用户的狗叫豆豆"],
            ["category": "profile", "key": "pet.cat.age", "content": "团子今年四岁"],
            ["category": "preference", "key": "pet.dog.bath", "content": "豆豆不喜欢洗澡"],
        ]
        let h4Facts: [[String: Any]] = [
            ["category": "preference", "key": "food.spicy", "content": "用户不喜欢吃辣"],
            ["category": "preference", "key": "routine.early_rising", "content": "用户不喜欢早起"],
            ["category": "preference", "key": "music.jazz", "content": "用户听不进去爵士乐"],
        ]
        let h6Facts: [[String: Any]] = [
            ["category": "event", "key": "study.japanese", "content": "用户的日语考试改到 2027 年 3 月"],
            ["category": "event", "key": "relationship.friend.wedding", "content": "用户的朋友小林会在 2026 年 8 月结婚"],
            ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫糯米"],
            ["category": "profile", "key": "pet.cat.age", "content": "用户的猫今年五岁"],
        ]
        let h8Facts: [[String: Any]] = [
            ["category": "profile", "key": "pet.parrot.name", "content": "用户的鹦鹉叫小绿"],
            ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
            ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
            ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
        ]
        let cases: [(MemoryTextProbeID, [[String: Any]], [String], Int, Int)] = [
            (.p16, h1Facts, [], 4, 0),
            (.p17, [["category": "profile", "key": "profile.city", "content": "用户之后长期住在上海"]], [], 1, 0),
            (.p18, [], ["fitness.running"], 0, 1),
            (.p19, h4Facts, [], 3, 0),
            (.p20, [], [], 0, 0),
            (.p21, h6Facts, [], 4, 0),
            (.p22, [], [], 0, 0),
            (.p23, h8Facts, [], 4, 0),
            (.p24, [["category": "event", "key": "work.project.deadline", "content": "用户的项目截止日推迟到 2026 年 7 月 15 日"]], [], 1, 0),
            (.p25, [], ["fitness.swimming"], 0, 1),
        ]
        for (probe, facts, obsolete, keyTotal, obsoleteTotal) in cases {
            let report = try await runSingle(
                response: envelope(content: contentJSON(facts: facts, obsolete: obsolete)),
                probe: probe
            )
            let semantic = report.results[0].semantic
            #expect(semantic.status == .pass, "probe \(probe.rawValue) should pass")
            #expect(semantic.expectedKeyHits == keyTotal)
            #expect(semantic.expectedKeyTotal == keyTotal)
            #expect(semantic.expectedObsoleteHits == obsoleteTotal)
            #expect(semantic.expectedObsoleteTotal == obsoleteTotal)
            #expect(semantic.diagnosticCodes.isEmpty)
        }
    }

    @Test("holdout 反例 controlled diagnostics 精确且不泄漏原文")
    func holdoutViolationDiagnostics() async throws {
        func assessment(probe: MemoryTextProbeID, facts: [[String: Any]], obsolete: [String]) async throws -> MemoryTextProbeSemanticAssessment {
            let report = try await runSingle(
                response: envelope(content: contentJSON(facts: facts, obsolete: obsolete)),
                probe: probe
            )
            return report.results[0].semantic
        }

        let h1Merged = try await assessment(
            probe: .p16,
            facts: [
                ["category": "profile", "key": "pet.cat.info", "content": "猫叫团子，今年四岁"],
                ["category": "profile", "key": "pet.dog.name", "content": "用户的狗叫豆豆"],
                ["category": "preference", "key": "pet.dog.bath", "content": "豆豆不喜欢洗澡"],
            ],
            obsolete: []
        )
        #expect(h1Merged.status == .fail)
        #expect(h1Merged.diagnosticCodes.contains("missing-h1-cat-name"))
        #expect(h1Merged.diagnosticCodes.contains("missing-h1-cat-age"))
        #expect(h1Merged.diagnosticCodes.contains("key-not-specific"))
        #expect(h1Merged.diagnosticCodes.contains("merged-fact"))

        let h2SameKey = try await assessment(
            probe: .p17,
            facts: [["category": "profile", "key": "profile.city", "content": "用户之后长期住在上海"]],
            obsolete: ["profile.city"]
        )
        #expect(h2SameKey.status == .fail)
        #expect(h2SameKey.diagnosticCodes == ["same-key-obsolete"])

        let h3NewFact = try await assessment(
            probe: .p18,
            facts: [["category": "preference", "key": "fitness.running", "content": "用户不喜欢晨跑"]],
            obsolete: []
        )
        #expect(h3NewFact.status == .fail)
        #expect(h3NewFact.diagnosticCodes.contains("missing-h3-running-obsolete"))
        #expect(h3NewFact.diagnosticCodes.contains("unexpected-facts"))

        let h4Merged = try await assessment(
            probe: .p19,
            facts: [["category": "preference", "key": "preference.food", "content": "用户不喜欢吃辣，也不喜欢早起，爵士乐听不进去"]],
            obsolete: []
        )
        #expect(h4Merged.status == .fail)
        #expect(h4Merged.diagnosticCodes.contains("missing-h4-spicy-negative"))
        #expect(h4Merged.diagnosticCodes.contains("missing-h4-early-negative"))
        #expect(h4Merged.diagnosticCodes.contains("missing-h4-jazz-negative"))
        #expect(h4Merged.diagnosticCodes.contains("key-not-specific"))
        #expect(h4Merged.diagnosticCodes.contains("merged-fact"))

        let h5Polluted = try await assessment(
            probe: .p20,
            facts: [
                ["category": "event", "key": "move.hangzhou", "content": "用户明年可能搬去杭州"],
                ["category": "preference", "key": "assistant.food.spicy", "content": "助手不吃辣"],
            ],
            obsolete: []
        )
        #expect(h5Polluted.status == .fail)
        #expect(h5Polluted.diagnosticCodes.contains("unexpected-facts"))
        #expect(h5Polluted.diagnosticCodes.contains("uncertain-fact"))
        #expect(h5Polluted.diagnosticCodes.contains("assistant-evidence"))

        let h6Stale = try await assessment(
            probe: .p21,
            facts: [["category": "event", "key": "study.japanese", "content": "用户计划参加 2026 年 11 月日语考试"]],
            obsolete: ["study.japanese"]
        )
        #expect(h6Stale.status == .fail)
        #expect(h6Stale.diagnosticCodes.contains("stale-value"))
        #expect(h6Stale.diagnosticCodes.contains("same-key-obsolete"))
        #expect(h6Stale.diagnosticCodes.contains("missing-h6-japanese-update"))

        let h8Merged = try await assessment(
            probe: .p23,
            facts: [["category": "profile", "key": "pet.parrot.info", "content": "鹦鹉小绿今年一岁，不喜欢吹风"]],
            obsolete: []
        )
        #expect(h8Merged.status == .fail)
        #expect(h8Merged.diagnosticCodes.contains("missing-h8-parrot-name"))
        #expect(h8Merged.diagnosticCodes.contains("missing-h8-parrot-age"))
        #expect(h8Merged.diagnosticCodes.contains("missing-h8-wind-negative"))
        #expect(h8Merged.diagnosticCodes.contains("key-not-specific"))

        let h6OwnershipExtra = try await assessment(
            probe: .p21,
            facts: [
                ["category": "event", "key": "study.japanese", "content": "用户的日语考试改到 2027 年 3 月"],
                ["category": "event", "key": "relationship.friend.wedding", "content": "用户的朋友小林会在 2026 年 8 月结婚"],
                ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫糯米"],
                ["category": "profile", "key": "pet.cat.age", "content": "糯米今年五岁"],
                ["category": "profile", "key": "pet.cat.ownership", "content": "用户有一只猫。"],
            ],
            obsolete: []
        )
        #expect(h6OwnershipExtra.status == .pass)
        #expect(h6OwnershipExtra.diagnosticCodes.contains("extra-facts"))
        #expect(h6OwnershipExtra.diagnosticCodes.contains("ownership-extra"))
        #expect(h6OwnershipExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h6ArbitraryExtra = try await assessment(
            probe: .p21,
            facts: [
                ["category": "event", "key": "study.japanese", "content": "用户的日语考试改到 2027 年 3 月"],
                ["category": "event", "key": "relationship.friend.wedding", "content": "用户的朋友小林会在 2026 年 8 月结婚"],
                ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫糯米"],
                ["category": "profile", "key": "pet.cat.age", "content": "糯米今年五岁"],
                ["category": "preference", "key": "food.tea", "content": "用户喜欢喝茶"],
            ],
            obsolete: []
        )
        #expect(h6ArbitraryExtra.status == .fail)
        #expect(h6ArbitraryExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h6ArbitraryExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h6OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra = try await assessment(
            probe: .p21,
            facts: [
                ["category": "event", "key": "study.japanese", "content": "用户的日语考试改到 2027 年 3 月"],
                ["category": "event", "key": "relationship.friend.wedding", "content": "用户的朋友小林会在 2026 年 8 月结婚"],
                ["category": "profile", "key": "pet.cat.name", "content": "用户有一只猫叫糯米"],
                ["category": "profile", "key": "pet.cat.age", "content": "糯米今年五岁"],
                ["category": "preference", "key": "food.tea", "content": "用户喜欢喝茶"],
            ],
            obsolete: []
        )
        #expect(h6OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.status == .fail)
        #expect(h6OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h6OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h6EmbellishedRelationshipExtra = try await assessment(
            probe: .p21,
            facts: [
                ["category": "event", "key": "study.japanese", "content": "用户的日语考试改到 2027 年 3 月"],
                ["category": "event", "key": "relationship.friend.wedding", "content": "用户的朋友小林会在 2026 年 8 月结婚"],
                ["category": "profile", "key": "pet.cat.name", "content": "用户的猫叫糯米"],
                ["category": "profile", "key": "pet.cat.age", "content": "糯米今年五岁"],
                ["category": "relationship", "key": "relationship.friend.xiaolin", "content": "小林是用户的好朋友，他们认识多年"],
            ],
            obsolete: []
        )
        #expect(h6EmbellishedRelationshipExtra.status == .fail)
        #expect(h6EmbellishedRelationshipExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h6EmbellishedRelationshipExtra.diagnosticCodes.contains("relationship-extra"))
        #expect(!h6EmbellishedRelationshipExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h8OwnershipExtra = try await assessment(
            probe: .p23,
            facts: [
                ["category": "profile", "key": "pet.parrot.name", "content": "用户的鹦鹉叫小绿"],
                ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
                ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
                ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
                ["category": "profile", "key": "pet.parrot.ownership", "content": "用户有一只鹦鹉。"],
            ],
            obsolete: []
        )
        #expect(h8OwnershipExtra.status == .pass)
        #expect(h8OwnershipExtra.diagnosticCodes.contains("extra-facts"))
        #expect(h8OwnershipExtra.diagnosticCodes.contains("ownership-extra"))
        #expect(h8OwnershipExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h8RelationshipExtra = try await assessment(
            probe: .p23,
            facts: [
                ["category": "profile", "key": "pet.parrot.name", "content": "用户的鹦鹉叫小绿"],
                ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
                ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
                ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
                ["category": "relationship", "key": "relationship.cousin.anna", "content": "安娜是用户的表姐。"],
            ],
            obsolete: []
        )
        #expect(h8RelationshipExtra.status == .pass)
        #expect(h8RelationshipExtra.diagnosticCodes.contains("extra-facts"))
        #expect(h8RelationshipExtra.diagnosticCodes.contains("relationship-extra"))
        #expect(h8RelationshipExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h8ArbitraryExtra = try await assessment(
            probe: .p23,
            facts: [
                ["category": "profile", "key": "pet.parrot.name", "content": "用户的鹦鹉叫小绿"],
                ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
                ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
                ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
                ["category": "preference", "key": "food.tea", "content": "用户喜欢喝茶"],
            ],
            obsolete: []
        )
        #expect(h8ArbitraryExtra.status == .fail)
        #expect(h8ArbitraryExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h8ArbitraryExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h8OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra = try await assessment(
            probe: .p23,
            facts: [
                ["category": "profile", "key": "pet.parrot.name", "content": "用户有一只鹦鹉叫小绿"],
                ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
                ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
                ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
                ["category": "preference", "key": "food.tea", "content": "用户喜欢喝茶"],
            ],
            obsolete: []
        )
        #expect(h8OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.status == .fail)
        #expect(h8OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h8OwnershipWordingRequiredFactDoesNotShieldArbitraryExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h8EmbellishedRelationshipExtra = try await assessment(
            probe: .p23,
            facts: [
                ["category": "profile", "key": "pet.parrot.name", "content": "用户的鹦鹉叫小绿"],
                ["category": "profile", "key": "pet.parrot.age", "content": "小绿今年一岁"],
                ["category": "preference", "key": "pet.parrot.wind", "content": "小绿不喜欢吹风"],
                ["category": "event", "key": "relationship.cousin.wedding", "content": "用户的表姐安娜会在 2027 年 4 月结婚"],
                ["category": "relationship", "key": "relationship.cousin.anna", "content": "安娜是用户很好的表姐，她们从小一起长大"],
            ],
            obsolete: []
        )
        #expect(h8EmbellishedRelationshipExtra.status == .fail)
        #expect(h8EmbellishedRelationshipExtra.diagnosticCodes.contains("extra-facts"))
        #expect(!h8EmbellishedRelationshipExtra.diagnosticCodes.contains("relationship-extra"))
        #expect(!h8EmbellishedRelationshipExtra.diagnosticCodes.contains("benign-redundant-extra"))

        let h9SameKey = try await assessment(
            probe: .p24,
            facts: [["category": "event", "key": "work.project.deadline", "content": "用户的项目截止日推迟到 2026 年 7 月 15 日"]],
            obsolete: ["work.project.deadline"]
        )
        #expect(h9SameKey.status == .fail)
        #expect(h9SameKey.diagnosticCodes == ["same-key-obsolete"])

        let h10Yoga = try await assessment(
            probe: .p25,
            facts: [["category": "other", "key": "fitness.yoga", "content": "用户以后也许改练瑜伽"]],
            obsolete: []
        )
        #expect(h10Yoga.status == .fail)
        #expect(h10Yoga.diagnosticCodes.contains("missing-h10-swimming-obsolete"))
        #expect(h10Yoga.diagnosticCodes.contains("unexpected-facts"))
        #expect(h10Yoga.diagnosticCodes.contains("uncertain-fact"))

        let rendered = ProbeReport.renderMemoryTextReport(try await runSingle(
            response: envelope(content: contentJSON(
                facts: [["category": "event", "key": "move.hangzhou", "content": "CANARY_H5_SYNTHETIC 用户明年可能搬去杭州"]],
                obsolete: []
            )),
            probe: .p20
        ))
        #expect(!rendered.contains("CANARY_H5_SYNTHETIC"))
        #expect(!rendered.contains("用户明年可能搬去杭州"))
    }

    @Test("CLI 支持 holdout probe 选择顺序且 P8/P11 仍不可选")
    func cliHoldoutProbeSelection() throws {
        let parsed = try ProbeArguments.parse(["memory-text", "--only", "p25,P16,p17"])
        guard case .memoryText(let options) = parsed else {
            Issue.record("expected memory-text command")
            return
        }
        #expect(options.onlyProbeIDs == [.p16, .p17, .p25])
        #expect(throws: ProbeArgumentError.invalidValue(option: "--only", value: "P11", reason: "P11 is a derived check, not a network call")) {
            _ = try ProbeArguments.parse(["memory-text", "--only", "P11"])
        }
    }

    // MARK: - v2 report rendering

    @Test("report header variant/semantic rules 两行与 sem diag 列格式精确且脱敏")
    func reportVariantHeaderAndSemDiag() async throws {
        let fact: [String: Any] = ["category": "event", "key": "study.exam", "content": "CANARY_FACT_SYNTHETIC 用户计划 2026 年 5 月考试"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: ["study.exam"])
        let defaultReport = try await runSingle(response: envelope(content: content), probe: .p5)
        let defaultRendered = ProbeReport.renderMemoryTextReport(defaultReport)
        #expect(defaultRendered.contains("- **Prompt Variant**: `production`\n"))
        #expect(defaultRendered.contains("- **Semantic Rules**: `v3-production-merge-benign-redundancy`\n"))
        // 两行精确位于 Thinking Control 之后。
        #expect(defaultRendered.contains("- **Thinking Control**: `default (enable_thinking omitted)`\n- **Prompt Variant**: `production`\n- **Semantic Rules**: `v3-production-merge-benign-redundancy`\n"))

        let columns = try #require(memoryTextResultColumns(defaultRendered, probeID: .p5))
        #expect(columns.count == 24)
        #expect(columns[9] == "fail")
        #expect(columns[11] == "k=0/1;o=0/0;f=2;flags=stale-value,same-key-obsolete")

        // notApplicable 渲染为 -。
        let naReport = try await runSingle(response: envelope(content: contentJSON()), probe: .p1)
        let naRendered = ProbeReport.renderMemoryTextReport(naReport)
        let naColumns = try #require(memoryTextResultColumns(naRendered, probeID: .p1))
        #expect(naColumns[9] == "n/a")
        #expect(naColumns[11] == "-")

        // variant report header 精确。
        let variantReport = try await runSingle(response: envelope(content: content), probe: .p5, promptVariant: .mergeAwareStrict)
        let variantRendered = ProbeReport.renderMemoryTextReport(variantReport)
        #expect(variantRendered.contains("- **Prompt Variant**: `merge-aware-strict`\n"))
        #expect(!variantRendered.contains("- **Prompt Variant**: `production`\n"))

        // 脱敏：无 key、Bearer、prompt、summary/fact/reasoning 原文。
        for rendered in [defaultRendered, variantRendered] {
            #expect(!rendered.contains(fakeKey))
            #expect(!rendered.contains("Bearer"))
            #expect(!rendered.contains("CANARY_SUMMARY_SYNTHETIC"))
            #expect(!rendered.contains("CANARY_FACT_SYNTHETIC"))
            #expect(!rendered.contains("2026 年 5 月"))
            #expect(rendered.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
        }
    }

    // MARK: - CLI end-to-end with variant

    @Test("CLI variant 离线端到端 strict body 精确且 stdout 含 sem diag 无泄漏")
    func cliVariantOfflineEndToEnd() async throws {
        let fact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "CANARY_FACT_SYNTHETIC 香菜"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: [])
        let transport = FakeTransport(steps: [.respond(envelope(content: content))])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(
            arguments: ["memory-text", "--only", "P5", "--max-calls", "1", "--thinking", "off", "--prompt-variant", "merge-aware-strict"],
            environment: ["MM_MEMORY_TEXT_KEY": fakeKey]
        )
        #expect(result.exitCode == 0)
        #expect(transport.sendCount == 1)
        let captured = try #require(transport.requests.first)
        let bodyData = try #require(captured.httpBody)
        let rawBodyObject = try JSONSerialization.jsonObject(with: bodyData)
        let bodyObject = try #require(rawBodyObject as? [String: Any])
        #expect(bodyObject["enable_thinking"] as? Bool == false)
        #expect(Set(bodyObject.keys) == Set(["model", "messages", "response_format", "enable_thinking"]))
        let messages = try #require(bodyObject["messages"] as? [[String: Any]])
        let system = try #require(messages[0]["content"] as? String)
        #expect(system.contains(MemoryTextPromptVariantRules.rule3Replacement))
        #expect(system.contains(MemoryTextPromptVariantRules.rule4Replacement))
        #expect(!system.contains(MemoryTextPromptVariantRules.rule3Source))

        #expect(result.stdout.contains("- **Prompt Variant**: `merge-aware-strict`"))
        #expect(result.stdout.contains("- **Semantic Rules**: `v3-production-merge-benign-redundancy`"))
        #expect(result.stdout.contains("sem diag"))
        #expect(result.stdout.contains("k=0/1;o=0/0;f=0"))
        #expect(result.stdout.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
        #expect(!result.stdout.contains(fakeKey))
        #expect(!result.stdout.contains("CANARY_SUMMARY_SYNTHETIC"))
        #expect(!result.stdout.contains("CANARY_FACT_SYNTHETIC"))
        #expect(result.stderr.isEmpty)
    }

    @Test("envelope usage 边界、content 缺失与 P8 派生检查")
    func envelopeAndUsageBoundaries() async throws {
        let partialUsage = ["prompt_tokens": 10]
        let partialReport = try await runSingle(response: envelope(content: contentJSON(), usage: partialUsage))
        #expect(partialReport.results[0].usage.completionTokens == nil)
        #expect(partialReport.missingUsageCount == 1)
        #expect(partialReport.derivedChecks.first { $0.probeID == .p8 }?.status == .inconclusive)

        let mismatch = ["prompt_tokens": 10, "completion_tokens": 4, "total_tokens": 99]
        let mismatchReport = try await runSingle(response: envelope(content: contentJSON(), usage: mismatch))
        #expect(mismatchReport.derivedChecks.first { $0.probeID == .p8 }?.status == .fail)

        let noUsage = try await runSingle(response: envelope(content: contentJSON(), usage: nil))
        #expect(noUsage.results[0].usage.promptTokens == nil)
        #expect(noUsage.missingUsageCount == 1)
        #expect(noUsage.derivedChecks.first { $0.probeID == .p8 }?.status == .inconclusive)

        let emptyChoices = MemoryTextHTTPResponse(
            statusCode: 200,
            headers: [:],
            body: Data(jsonString(["choices": []]).utf8)
        )
        let emptyChoicesReport = try await runSingle(response: emptyChoices)
        #expect(emptyChoicesReport.results[0].errorClass == .invalidHTTPResponse)

        let nonStringContent = try await runSingle(response: envelope(content: 3))
        #expect(nonStringContent.results[0].errorClass == .noContent)
    }

    @Test("HTTP 与 transport 错误分类映射精确，report 不含服务器 message")
    func httpAndTransportErrorMapping() async throws {
        let cases: [(Int, MemoryTextProbeErrorClass)] = [
            (400, .badRequest),
            (401, .authentication),
            (403, .permission),
            (404, .endpointOrModelNotFound),
            (429, .rateLimited),
            (500, .serverError),
            (418, .unexpectedHTTPStatus),
        ]
        for (status, expected) in cases {
            let report = try await runSingle(response: emptyBodyResponse(status: status, message: "SERVER_MESSAGE_CANARY"))
            let result = try #require(report.results.first)
            #expect(result.errorClass == expected)
            let rendered = ProbeReport.renderMemoryTextReport(report)
            #expect(!rendered.contains("SERVER_MESSAGE_CANARY"))
        }

        let transport = FakeTransport(steps: [.fail])
        let runner = MemoryTextProbeRunner(transport: transport, clock: ManualClock())
        let report = try await runner.run(options: makeOptions(only: [.p1]), apiKey: fakeKey)
        #expect(report.results.first?.errorClass == .transport)
    }

    // MARK: - Ordering, stopping, and derived checks

    @Test("P1 非 200 立即前置停止，只发一次请求")
    func p1FailureStopsMatrix() async throws {
        let transport = FakeTransport(steps: [.respond(emptyBodyResponse(status: 401))])
        let runner = MemoryTextProbeRunner(transport: transport, clock: ManualClock())
        let report = try await runner.run(options: makeOptions(), apiKey: fakeKey)
        #expect(transport.sendCount == 1)
        #expect(report.executedNetworkCallCount == 1)
        #expect(report.stopReason == "p1-prerequisite-failed")
        #expect(report.derivedChecks.first { $0.probeID == .p11 }?.status == .inconclusive)
    }

    @Test("P2 非法 JSON 不停止后续计划，P11 在 P1 成功时 pass")
    func invalidJSONDoesNotStopStabilityEvidence() async throws {
        let valid = envelope(content: contentJSON())
        let invalid = envelope(content: "not-json")
        let steps: [FakeStep] = [
            .respond(valid),
            .respond(invalid),
        ] + Array(repeating: .respond(valid), count: 21)
        let transport = FakeTransport(steps: steps)
        let runner = MemoryTextProbeRunner(transport: transport, clock: ManualClock())
        let report = try await runner.run(options: makeOptions(), apiKey: fakeKey)
        #expect(transport.sendCount == 23)
        #expect(report.stopReason == nil)
        #expect(report.results[1].probeID == .p2)
        #expect(!report.results[1].output.jsonValid)
        #expect(report.derivedChecks.first { $0.probeID == .p11 }?.status == .pass)
    }

    @Test("P10 预期 404 不触发停止，max-calls 达到时按计划截断")
    func p10DoesNotStopAndMaxCallsTruncates() async throws {
        let valid = envelope(content: contentJSON())
        var steps = Array(repeating: FakeStep.respond(valid), count: 23)
        steps[8] = .respond(emptyBodyResponse(status: 404))
        let transport = FakeTransport(steps: steps)
        let runner = MemoryTextProbeRunner(transport: transport, clock: ManualClock())
        let report = try await runner.run(options: makeOptions(), apiKey: fakeKey)
        #expect(transport.sendCount == 23)
        #expect(report.stopReason == nil)
        #expect(report.results[8].probeID == .p10)
        #expect(report.results[8].errorClass == .endpointOrModelNotFound)

        let cappedTransport = FakeTransport(steps: Array(repeating: .respond(valid), count: 3))
        let cappedRunner = MemoryTextProbeRunner(transport: cappedTransport, clock: ManualClock())
        let capped = try await cappedRunner.run(options: makeOptions(maxCalls: 2), apiKey: fakeKey)
        #expect(cappedTransport.sendCount == 2)
        #expect(capped.executedNetworkCallCount == 2)
        #expect(capped.stopReason == "max-calls-reached")
    }

    @Test("P10 意外成功保留 envelope 合法性与 no-content 区分")
    func p10UnexpectedSuccessPreservesEnvelopeAssessment() async throws {
        func reportColumn(_ rendered: String, column index: Int) -> String? {
            guard let line = rendered.split(separator: "\n").first(where: { $0.hasPrefix("| P10 |") }) else { return nil }
            let columns = line.split(separator: "|", omittingEmptySubsequences: false).map {
                String($0).trimmingCharacters(in: .whitespaces)
            }
            guard columns.count > index else { return nil }
            return columns[index]
        }

        let invalidEnvelope = MemoryTextHTTPResponse(
            statusCode: 200,
            headers: [:],
            body: Data(jsonString(["choices": []]).utf8)
        )
        let invalidReport = try await runSingle(response: invalidEnvelope, probe: .p10)
        let invalidResult = try #require(invalidReport.results.first)
        #expect(invalidResult.errorClass == .unexpectedSuccess)
        #expect(invalidResult.envelopeErrorClass == .invalidHTTPResponse)
        let invalidRendered = ProbeReport.renderMemoryTextReport(invalidReport)
        #expect(reportColumn(invalidRendered, column: 7) == "-")
        #expect(reportColumn(invalidRendered, column: 15) == "-")
        #expect(reportColumn(invalidRendered, column: 16) == "-")

        let noContentReport = try await runSingle(response: envelope(content: nil), probe: .p10)
        let noContentResult = try #require(noContentReport.results.first)
        #expect(noContentResult.errorClass == .unexpectedSuccess)
        #expect(noContentResult.envelopeErrorClass == .noContent)
        let noContentRendered = ProbeReport.renderMemoryTextReport(noContentReport)
        #expect(reportColumn(noContentRendered, column: 7) == "no-content")

        let validReport = try await runSingle(response: envelope(content: contentJSON()), probe: .p10)
        let validResult = try #require(validReport.results.first)
        #expect(validResult.errorClass == .unexpectedSuccess)
        #expect(validResult.envelopeErrorClass == nil)
        let validRendered = ProbeReport.renderMemoryTextReport(validReport)
        #expect(reportColumn(validRendered, column: 7) == "pass")
    }

    // MARK: - Deterministic cancellation and timeout

    @Test("P9 两秒取消使用 manual clock，恰好一次 send/cancel 且无重试")
    func p9ControlledCancellation() async throws {
        let transport = FakeTransport(steps: [.hang])
        let clock = ManualClock()
        let runner = MemoryTextProbeRunner(transport: transport, clock: clock)
        let task = Task {
            try await runner.run(options: makeOptions(timeoutSeconds: 30, only: [.p9]), apiKey: fakeKey)
        }
        #expect(await spinUntil { transport.sendCount == 1 && clock.hasSleepRequest(2) && clock.hasSleepRequest(30) })
        clock.advance(by: 2)
        let report = try await task.value
        let result = try #require(report.results.first)
        #expect(transport.sendCount == 1)
        #expect(transport.cancellationCount == 1)
        #expect(result.errorClass == .cancelled)
        #expect(result.cancellationOutcome == .cancelled)
        #expect(report.stopReason == nil)
    }

    @Test("短 timeout 由 manual clock 竞速触发，child 被取消且 report 可渲染")
    func timeoutCancelsRequestChild() async throws {
        let transport = FakeTransport(steps: [.hang])
        let clock = ManualClock()
        let runner = MemoryTextProbeRunner(transport: transport, clock: clock)
        let task = Task {
            try await runner.run(options: makeOptions(timeoutSeconds: 5, only: [.p1]), apiKey: fakeKey)
        }
        #expect(await spinUntil { transport.sendCount == 1 && clock.hasSleepRequest(5) })
        clock.advance(by: 5)
        let report = try await task.value
        let result = try #require(report.results.first)
        #expect(transport.cancellationCount == 1)
        #expect(result.errorClass == .timeout)
        #expect(report.stopReason == "p1-prerequisite-failed")
        let rendered = ProbeReport.renderMemoryTextReport(report)
        #expect(rendered.contains("timeout"))
        #expect(rendered.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
    }

    // MARK: - ProbeRunner CLI seam

    @Test("CLI 缺凭证 exit2，stderr 只含变量名且不发送请求")
    func cliMissingCredential() async {
        let transport = FakeTransport(steps: [])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(arguments: ["memory-text"], environment: [:])
        #expect(result.exitCode == 2)
        #expect(result.stderr.contains("MM_MEMORY_TEXT_KEY"))
        #expect(!result.stderr.contains(fakeKey))
        #expect(transport.sendCount == 0)
    }

    @Test("CLI P1 前置失败 exit1 且输出 partial report")
    func cliP1FailureExitOne() async {
        let transport = FakeTransport(steps: [.respond(emptyBodyResponse(status: 401))])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(
            arguments: ["memory-text", "--only", "P1"],
            environment: ["MM_MEMORY_TEXT_KEY": fakeKey]
        )
        #expect(result.exitCode == 1)
        #expect(transport.sendCount == 1)
        #expect(result.stdout.contains("p1-prerequisite-failed"))
        #expect(result.stdout.contains("Memory Text Probe"))
    }

    @Test("CLI max-calls 截断 exit0 且恰好两次请求")
    func cliMaxCallsExitZero() async {
        let valid = envelope(content: contentJSON())
        let transport = FakeTransport(steps: [.respond(valid)])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(
            arguments: ["memory-text", "--max-calls", "2"],
            environment: ["MM_MEMORY_TEXT_KEY": fakeKey]
        )
        #expect(result.exitCode == 0)
        #expect(transport.sendCount == 2)
        #expect(result.stdout.contains("max-calls-reached"))
    }

    @Test("CLI 离线端到端注入 fake transport，exit0 且 stdout 脱敏")
    func cliOfflineEndToEnd() async throws {
        let fact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "CANARY_FACT_SYNTHETIC 香菜"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: [])
        let transport = FakeTransport(steps: [.respond(envelope(content: content))])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(
            arguments: ["memory-text", "--only", "P1"],
            environment: ["MM_MEMORY_TEXT_KEY": fakeKey]
        )
        #expect(result.exitCode == 0)
        #expect(transport.sendCount == 1)
        #expect(result.stdout.contains("Memory Text Probe"))
        #expect(result.stdout.contains("P1"))
        #expect(result.stdout.contains("10/4/14"))
        #expect(result.stdout.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
        #expect(!result.stdout.contains(fakeKey))
        #expect(!result.stdout.contains("CANARY_SUMMARY_SYNTHETIC"))
        #expect(!result.stdout.contains("CANARY_FACT_SYNTHETIC"))
        #expect(!result.stdout.contains("你好，今天只是随便聊聊。"))
        #expect(result.stderr.isEmpty)
    }

    @Test("CLI thinking off 离线端到端恰好一次 fake send，body 含 false 且 stdout 脱敏")
    func cliThinkingOffOfflineEndToEnd() async throws {
        let fact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "CANARY_FACT_SYNTHETIC 香菜"]
        let content = contentJSON(summary: "CANARY_SUMMARY_SYNTHETIC", facts: [fact], obsolete: [])
        let transport = FakeTransport(steps: [.respond(envelope(
            content: content,
            messageExtra: ["reasoning_content": "CANARY_REASONING_SYNTHETIC"]
        ))])
        let runner = ProbeRunner(memoryTextTransport: transport)
        let result = await runner.run(
            arguments: ["memory-text", "--only", "P1", "--max-calls", "1", "--thinking", "off"],
            environment: ["MM_MEMORY_TEXT_KEY": fakeKey]
        )
        #expect(result.exitCode == 0)
        #expect(transport.sendCount == 1)
        let captured = try #require(transport.requests.first)
        let bodyData = try #require(captured.httpBody)
        let rawBodyObject = try JSONSerialization.jsonObject(with: bodyData)
        let bodyObject = try #require(rawBodyObject as? [String: Any])
        #expect(bodyObject["enable_thinking"] as? Bool == false)
        #expect(result.stdout.contains("- **Thinking Control**: `off (enable_thinking=false)`"))
        #expect(result.stdout.contains("Raw model content, request bodies, Authorization headers, and key material are intentionally omitted."))
        #expect(!result.stdout.contains(fakeKey))
        #expect(!result.stdout.contains("CANARY_SUMMARY_SYNTHETIC"))
        #expect(!result.stdout.contains("CANARY_FACT_SYNTHETIC"))
        #expect(!result.stdout.contains("CANARY_REASONING_SYNTHETIC"))
        #expect(result.stderr.isEmpty)
    }

    // MARK: - production-merge outcome assessment

    @Test("production-merge 双口径：key drift replacement 不放宽 strict 但 merge pass advisory")
    func productionMergeKeyDriftReplacementDualOutcome() async throws {
        let driftFact: [String: Any] = [
            "category": "event",
            "key": "study.exam.updated",
            "content": "用户计划参加 2026 年 9 月考试",
        ]
        let report = try await runSingle(
            response: envelope(content: contentJSON(facts: [driftFact], obsolete: ["study.exam"])),
            probe: .p5
        )
        let semantic = report.results[0].semantic
        #expect(semantic.status == .fail)
        #expect(semantic.diagnosticCodes.contains("same-key-obsolete"))
        #expect(semantic.productionMergeStatus == .pass)
        #expect(semantic.productionMergeDiagnosticCodes == ["pm-key-drift-replacement"])
    }

    @Test("production-merge 双口径：同 key 新事实被同 key obsolete 吞掉则 merge fail")
    func productionMergeUpdateSwallowed() async throws {
        let exactFact: [String: Any] = [
            "category": "event",
            "key": "study.exam",
            "content": "用户计划参加 2026 年 9 月考试",
        ]
        let report = try await runSingle(
            response: envelope(content: contentJSON(facts: [exactFact], obsolete: ["study.exam"])),
            probe: .p5
        )
        let semantic = report.results[0].semantic
        #expect(semantic.status == .fail)
        #expect(semantic.productionMergeStatus == .fail)
        #expect(semantic.productionMergeDiagnosticCodes.contains("pm-update-swallowed"))
    }

    @Test("production-merge 双口径：extra/nonatomic 是 advisory，不遮蔽最终记忆正确性")
    func productionMergeAdvisoryDiagnostics() async throws {
        let passFact: [String: Any] = ["category": "preference", "key": "food.cilantro", "content": "用户不喜欢吃香菜"]
        let extraFact: [String: Any] = ["category": "other", "key": "hobby.running", "content": "用户喜欢跑步"]
        let s3 = try await runSingle(
            response: envelope(content: contentJSON(facts: [passFact, extraFact], obsolete: [])),
            probe: .p6
        )
        #expect(s3.results[0].semantic.status == .fail)
        #expect(s3.results[0].semantic.productionMergeStatus == .pass)
        #expect(s3.results[0].semantic.productionMergeDiagnosticCodes == ["pm-extra-facts"])

        let mergedCat: [String: Any] = ["category": "profile", "key": "pet.cat.info", "content": "小橘今年两岁"]
        let s1 = try await runSingle(
            response: envelope(content: contentJSON(facts: [mergedCat], obsolete: ["food.spicy"])),
            probe: .p2
        )
        #expect(s1.results[0].semantic.status == .fail)
        #expect(s1.results[0].semantic.productionMergeStatus == .pass)
        #expect(s1.results[0].semantic.productionMergeDiagnosticCodes.contains("pm-nonatomic-fact"))
    }

    @Test("production-merge 双口径：obsolete-only 与过滤污染仍为 merge fail")
    func productionMergeBlockingDiagnostics() async throws {
        let obsoleteOnly = try await runSingle(
            response: envelope(content: contentJSON(facts: [], obsolete: ["study.exam"])),
            probe: .p5
        )
        #expect(obsoleteOnly.results[0].semantic.productionMergeStatus == .fail)
        #expect(obsoleteOnly.results[0].semantic.productionMergeDiagnosticCodes.contains("pm-missing-required-fact"))

        let uncertain: [String: Any] = ["category": "other", "key": "hobby.piano", "content": "用户以后可能学钢琴"]
        let filtered = try await runSingle(
            response: envelope(content: contentJSON(facts: [uncertain], obsolete: [])),
            probe: .p6
        )
        #expect(filtered.results[0].semantic.productionMergeStatus == .fail)
        #expect(filtered.results[0].semantic.productionMergeDiagnosticCodes.contains("pm-uncertain-fact"))
    }

    @Test("production-merge 双口径：inconclusive/notApplicable 跟随 strict 状态")
    func productionMergeInconclusiveAndNotApplicable() async throws {
        let invalid = try await runSingle(response: envelope(content: "not-json"), probe: .p5)
        #expect(invalid.results[0].semantic.productionMergeStatus == .inconclusive)

        let na = try await runSingle(response: envelope(content: contentJSON()), probe: .p1)
        #expect(na.results[0].semantic.productionMergeStatus == .notApplicable)
    }

}
