import Foundation
import MMCore
import MMSecurity

public enum TextLLMCallFailureCategory: String, Error, Sendable, Equatable {
    case badRequest
    case authentication
    case permission
    case endpointOrModelNotFound
    case rateLimited
    case serverError
    case unexpectedHTTPStatus
    case transport
    case timeout
    case cancelled
    case invalidEnvelope
    case noContent
}

public struct TextLLMCallTelemetry: Sendable, Equatable {
    public let httpStatus: Int?
    public let elapsedMs: Double
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let totalTokens: Int?
    public let reasoningTokens: Int?
    public let hasReasoningContent: Bool
    public let localEstimatedTokens: Int?
    public let failureCategory: TextLLMCallFailureCategory?

    public init(
        httpStatus: Int? = nil,
        elapsedMs: Double,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        totalTokens: Int? = nil,
        reasoningTokens: Int? = nil,
        hasReasoningContent: Bool = false,
        localEstimatedTokens: Int? = nil,
        failureCategory: TextLLMCallFailureCategory? = nil
    ) {
        self.httpStatus = httpStatus
        self.elapsedMs = elapsedMs
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.totalTokens = totalTokens
        self.reasoningTokens = reasoningTokens
        self.hasReasoningContent = hasReasoningContent
        self.localEstimatedTokens = localEstimatedTokens
        self.failureCategory = failureCategory
    }
}

public enum BailianTextLLMConfigurationError: Error, Sendable, Equatable, LocalizedError {
    case invalidEndpoint(String)
    case invalidModelName
    case missingPrimarySecret

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let reason):
            return "Invalid Bailian text endpoint: \(reason)"
        case .invalidModelName:
            return "Invalid Bailian memory model name"
        case .missingPrimarySecret:
            return "Missing primary API key for Bailian text provider"
        }
    }
}

public enum BailianTextLLMProtocol {
    public static let compatibleChatCompletionsPath = "/compatible-mode/v1/chat/completions"
    public static let chatCompletionsPathSuffix = "/chat/completions"

    public struct ParsedEnvelope: Sendable, Equatable {
        public let content: String
        public let promptTokens: Int?
        public let completionTokens: Int?
        public let totalTokens: Int?
        public let reasoningTokens: Int?
        public let hasReasoningContent: Bool

        public init(
            content: String,
            promptTokens: Int?,
            completionTokens: Int?,
            totalTokens: Int?,
            reasoningTokens: Int?,
            hasReasoningContent: Bool
        ) {
            self.content = content
            self.promptTokens = promptTokens
            self.completionTokens = completionTokens
            self.totalTokens = totalTokens
            self.reasoningTokens = reasoningTokens
            self.hasReasoningContent = hasReasoningContent
        }
    }

    /// Derives `https://<host[:port]>/compatible-mode/v1/chat/completions` from a bare `wss://` Bailian realtime service base.
    public static func makeChatCompletionsURL(fromRealtimeServiceBase serviceBase: String) throws -> URL {
        let trimmed = serviceBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("empty service base")
        }
        guard !containsWhitespaceOrControl(trimmed) else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("contains whitespace or control characters")
        }
        guard !trimmed.contains("?"), !trimmed.contains("#") else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain query or fragment")
        }
        guard var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "wss",
              let host = components.host,
              !host.isEmpty
        else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must be a valid wss service base URL")
        }
        guard components.user == nil, components.password == nil else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain userinfo")
        }
        guard components.query == nil, components.fragment == nil else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain query or fragment")
        }
        guard components.path.isEmpty || components.path == "/" else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain a protocol path")
        }

        components.scheme = "https"
        components.path = compatibleChatCompletionsPath
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("failed to construct URL")
        }
        return url
    }

    /// Appends `/chat/completions` to an explicit `https://` OpenAI-compatible base URL.
    public static func makeChatCompletionsURL(baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("empty base URL")
        }
        guard !containsWhitespaceOrControl(trimmed) else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("contains whitespace or control characters")
        }
        guard !trimmed.contains("?"), !trimmed.contains("#") else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain query or fragment")
        }
        guard var components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.host,
              !host.isEmpty
        else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must be a valid https base URL")
        }
        guard components.user == nil, components.password == nil else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain userinfo")
        }
        guard components.query == nil, components.fragment == nil else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("must not contain query or fragment")
        }

        var normalizedPath = components.path
        while normalizedPath.hasSuffix("/") {
            normalizedPath.removeLast()
        }
        guard !normalizedPath.lowercased().hasSuffix(chatCompletionsPathSuffix) else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("base URL must not already include /chat/completions")
        }

        components.path = normalizedPath + chatCompletionsPathSuffix
        components.query = nil
        components.fragment = nil
        guard let url = components.url else {
            throw BailianTextLLMConfigurationError.invalidEndpoint("failed to construct URL")
        }
        return url
    }

    public static func normalizedModelName(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !containsWhitespaceOrControl(trimmed) else {
            throw BailianTextLLMConfigurationError.invalidModelName
        }
        return trimmed
    }

    public static func memoryExtractionResponseFormat() -> [String: Any] {
        [
            "type": "json_schema",
            "json_schema": [
                "name": "memory_extraction",
                "strict": true,
                "schema": [
                    "type": "object",
                    "properties": [
                        "summary": ["type": "string", "minLength": 1, "maxLength": 200],
                        "facts": [
                            "type": "array",
                            "items": [
                                "type": "object",
                                "properties": [
                                    "category": ["type": "string", "enum": ["profile", "preference", "relationship", "event", "other"]],
                                    "key": ["type": "string", "minLength": 1],
                                    "content": ["type": "string", "minLength": 1],
                                ],
                                "required": ["category", "key", "content"],
                                "additionalProperties": false,
                            ],
                        ],
                        "obsolete": ["type": "array", "items": ["type": "string"]],
                    ],
                    "required": ["summary", "facts", "obsolete"],
                    "additionalProperties": false,
                ],
            ],
        ]
    }

    public static func responseFormat(from schema: TextLLMJSONSchema) throws -> [String: Any] {
        let trimmedName = schema.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty, !containsWhitespaceOrControl(trimmedName) else {
            throw TextLLMError.invalidResponse
        }
        guard let rawObject = try JSONSerialization.jsonObject(with: schema.schemaJSONData, options: []) as? [String: Any] else {
            throw TextLLMError.invalidResponse
        }
        return [
            "type": "json_schema",
            "json_schema": [
                "name": trimmedName,
                "strict": schema.strict,
                "schema": rawObject,
            ],
        ]
    }

    public static func makeRequest(
        endpointURL: URL,
        modelName: String,
        apiKey: String,
        system: String,
        user: String,
        timeout: Duration,
        responseFormat: [String: Any]? = nil
    ) throws -> URLRequest {
        let normalizedModel = try normalizedModelName(modelName)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw BailianTextLLMConfigurationError.missingPrimarySecret
        }

        let body: [String: Any] = [
            "model": normalizedModel,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
            "response_format": responseFormat ?? memoryExtractionResponseFormat(),
            "enable_thinking": false,
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [])

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        let seconds = durationSeconds(timeout)
        request.timeoutInterval = max(1.0, seconds.isFinite ? seconds : 1.0)
        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = bodyData
        return request
    }

    #if DEBUG
    /// Only retain model output and numerical usage. Server errors may echo headers,
    /// internal URLs or arbitrary diagnostic text, even in otherwise valid JSON.
    package static func previewEnvelope(_ body: Data, status: Int) -> Data? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        var safe: [String: Any] = [:]
        if let usage = object["usage"] as? [String: Any] {
            var counts: [String: Int] = [:]
            for key in ["prompt_tokens", "completion_tokens", "total_tokens"] {
                counts[key] = nonNegativeInt(usage[key])
            }
            if !counts.isEmpty { safe["usage"] = counts }
        }
        if status == 200, case .success(let parsed) = parseEnvelope(body) {
            safe["choices"] = [["message": ["content": parsed.content]]]
        }
        guard !safe.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: safe)
    }
    #endif

    public static func parseEnvelope(_ body: Data) -> Result<ParsedEnvelope, TextLLMCallFailureCategory> {
        guard let root = try? JSONSerialization.jsonObject(with: body, options: []),
              let object = root as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let message = firstChoice["message"] as? [String: Any]
        else {
            return .failure(.invalidEnvelope)
        }

        guard let content = message["content"] as? String else {
            return .failure(.noContent)
        }

        let usage = object["usage"] as? [String: Any]
        let details = usage?["completion_tokens_details"] as? [String: Any]

        return .success(ParsedEnvelope(
            content: content,
            promptTokens: nonNegativeInt(usage?["prompt_tokens"]),
            completionTokens: nonNegativeInt(usage?["completion_tokens"]),
            totalTokens: nonNegativeInt(usage?["total_tokens"]),
            reasoningTokens: nonNegativeInt(details?["reasoning_tokens"]),
            hasReasoningContent: hasNonEmptyReasoningContent(in: message)
        ))
    }

    private static func containsWhitespaceOrControl(_ value: String) -> Bool {
        value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func nonNegativeInt(_ value: Any?) -> Int? {
        guard let value, !isBooleanNumber(value), let intValue = value as? Int, intValue >= 0 else {
            return nil
        }
        return intValue
    }

    private static func isBooleanNumber(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return value is Bool }
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
    }

    private static func hasNonEmptyReasoningContent(in message: [String: Any]) -> Bool {
        guard let value = message["reasoning_content"], !(value is NSNull) else { return false }
        if let text = value as? String {
            return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return true
    }

    fileprivate static func durationSeconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) + Double(components.attoseconds) / 1_000_000_000_000_000_000.0
    }
}

public struct BailianTextLLMProvider: TreasureFinalProvider, Sendable {
    private struct SendableURLRequest: @unchecked Sendable {
        let value: URLRequest
    }

    private enum RaceEvent: Sendable {
        case response(HTTPDataResponse)
        case transportFailure
        case transportTimedOut
        case invalidTransportResponse
        case cancelled
        case timeoutElapsed
        case timerCancelled
    }

    private let endpointURL: URL
    private let modelName: String
    private let apiKey: String
    private let transport: any HTTPDataTransport
    private let clock: any MMCore.Clock
    private let onTelemetry: (@Sendable (TextLLMCallTelemetry) -> Void)?
    private let estimateLocalTokens: (@Sendable (String) -> Int)?

    public init(
        endpointURL: URL,
        modelName: String,
        apiKey: String,
        transport: any HTTPDataTransport = URLSessionHTTPDataTransport(),
        clock: any MMCore.Clock = SystemClock(),
        onTelemetry: (@Sendable (TextLLMCallTelemetry) -> Void)? = nil,
        estimateLocalTokens: (@Sendable (String) -> Int)? = nil
    ) {
        self.endpointURL = endpointURL
        self.modelName = modelName
        self.apiKey = apiKey
        self.transport = transport
        self.clock = clock
        self.onTelemetry = onTelemetry
        self.estimateLocalTokens = estimateLocalTokens
    }

    public func completeJSON(system: String, user: String, timeout: Duration) async throws -> Data {
        try await completeJSON(system: system, user: user, responseSchema: nil, timeout: timeout)
    }

    public func completeJSON(
        system: String,
        user: String,
        responseSchema: TextLLMJSONSchema?,
        timeout: Duration
    ) async throws -> Data {
        try Task.checkCancellation()
        let clock = self.clock
        let transport = self.transport
        let startedAt = clock.now
        let localEstimatedTokens = estimateLocalTokens?(system + "\n" + user)

        func elapsedMs() -> Double {
            max(0, clock.now.timeIntervalSince(startedAt) * 1000.0)
        }

        let timeoutSeconds = BailianTextLLMProtocol.durationSeconds(timeout)
        guard timeout > .zero, timeoutSeconds.isFinite else {
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .timeout
            ))
            throw TextLLMError.timedOut
        }

        let request: URLRequest
        do {
            let customFormat = try responseSchema.map { try BailianTextLLMProtocol.responseFormat(from: $0) }
            request = try BailianTextLLMProtocol.makeRequest(
                endpointURL: endpointURL,
                modelName: modelName,
                apiKey: apiKey,
                system: system,
                user: user,
                timeout: timeout,
                responseFormat: customFormat
            )
        } catch {
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .transport
            ))
            throw TextLLMError.unavailable
        }

        #if DEBUG
        if let call = MemoryRequestPreview.current, let body = request.httpBody { call.request(body) }
        #endif
        let sendableRequest = SendableURLRequest(value: request)

        let winningEvent: RaceEvent = await withTaskGroup(of: RaceEvent.self) { group in
            group.addTask {
                do {
                    let response = try await transport.send(sendableRequest.value)
                    return .response(response)
                } catch is CancellationError {
                    return .cancelled
                } catch HTTPDataTransportError.timedOut {
                    return .transportTimedOut
                } catch HTTPDataTransportError.invalidResponse {
                    return .invalidTransportResponse
                } catch {
                    return .transportFailure
                }
            }
            group.addTask {
                do {
                    try await clock.sleep(for: timeout)
                    return .timeoutElapsed
                } catch {
                    return .timerCancelled
                }
            }

            var resolved: RaceEvent?
            while let event = await group.next() {
                if case .timerCancelled = event {
                    if Task.isCancelled {
                        resolved = .cancelled
                        group.cancelAll()
                        break
                    }
                    continue
                }
                resolved = event
                group.cancelAll()
                break
            }
            return resolved ?? .cancelled
        }

        switch winningEvent {
        case .timeoutElapsed, .transportTimedOut:
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .timeout
            ))
            throw TextLLMError.timedOut

        case .cancelled, .timerCancelled:
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .cancelled
            ))
            throw CancellationError()

        case .invalidTransportResponse:
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .invalidEnvelope
            ))
            throw TextLLMError.invalidResponse

        case .transportFailure:
            onTelemetry?(TextLLMCallTelemetry(
                elapsedMs: elapsedMs(),
                localEstimatedTokens: localEstimatedTokens,
                failureCategory: .transport
            ))
            throw TextLLMError.unavailable

        case .response(let response):
            #if DEBUG
            if let call = MemoryRequestPreview.current {
                call.response(BailianTextLLMProtocol.previewEnvelope(response.body, status: response.statusCode),
                              status: response.statusCode)
            }
            #endif
            guard response.statusCode == 200 else {
                let category = Self.failureCategory(forHTTPStatus: response.statusCode)
                onTelemetry?(TextLLMCallTelemetry(
                    httpStatus: response.statusCode,
                    elapsedMs: elapsedMs(),
                    localEstimatedTokens: localEstimatedTokens,
                    failureCategory: category
                ))
                throw TextLLMError.unavailable
            }

            switch BailianTextLLMProtocol.parseEnvelope(response.body) {
            case .failure(let category):
                onTelemetry?(TextLLMCallTelemetry(
                    httpStatus: response.statusCode,
                    elapsedMs: elapsedMs(),
                    localEstimatedTokens: localEstimatedTokens,
                    failureCategory: category
                ))
                throw TextLLMError.invalidResponse

            case .success(let parsed):
                onTelemetry?(TextLLMCallTelemetry(
                    httpStatus: response.statusCode,
                    elapsedMs: elapsedMs(),
                    promptTokens: parsed.promptTokens,
                    completionTokens: parsed.completionTokens,
                    totalTokens: parsed.totalTokens,
                    reasoningTokens: parsed.reasoningTokens,
                    hasReasoningContent: parsed.hasReasoningContent,
                    localEstimatedTokens: localEstimatedTokens,
                    failureCategory: nil
                ))
                return Data(parsed.content.utf8)
            }
        }
    }

    private static func failureCategory(forHTTPStatus statusCode: Int) -> TextLLMCallFailureCategory {
        switch statusCode {
        case 400: return .badRequest
        case 401: return .authentication
        case 403: return .permission
        case 404: return .endpointOrModelNotFound
        case 429: return .rateLimited
        case 500...599: return .serverError
        default: return .unexpectedHTTPStatus
        }
    }
}

extension BailianRealtimeDriver: RealtimeTextLLMCapableDriver {
    public func makeTextLLMProvider(
        profile: ProviderProfile,
        credentials: ProviderCredentials?,
        context: DriverBuildContext
    ) throws -> (any TextLLMProvider)? {
        guard let rawModel = profile.memoryModelName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawModel.isEmpty
        else {
            return nil
        }

        let modelName = try BailianTextLLMProtocol.normalizedModelName(rawModel)
        let endpointURL = try BailianTextLLMProtocol.makeChatCompletionsURL(
            fromRealtimeServiceBase: profile.customEndpoint ?? ""
        )
        guard let secret = credentials?.primarySecret.trimmingCharacters(in: .whitespacesAndNewlines),
              !secret.isEmpty
        else {
            throw BailianTextLLMConfigurationError.missingPrimarySecret
        }

        return BailianTextLLMProvider(
            endpointURL: endpointURL,
            modelName: modelName,
            apiKey: secret,
            transport: context.httpDataTransport,
            clock: context.clock,
            onTelemetry: context.textLLMTelemetryHandler,
            estimateLocalTokens: context.textLLMLocalTokenEstimator
        )
    }
}
